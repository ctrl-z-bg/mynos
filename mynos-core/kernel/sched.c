/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#include "sched.h"
#include "tss.h"
#include "mem/mem.h"
#include "kutils.h"
#include "process.h"
#include "sem.h"
#include "softtaskswitch.h"
#include "video.h"
#include "kstat.h"

static process_queue_t readyQueue;
static process_queue_t timerQueue;

/* the processors but this one: one idles */
static int another_idles(void) {
  uint32_t i;
  for (i = 0; i < ncpus; i++)
    if (&cpus[i] != arch_cpu() && cpus[i].thread == cpus[i].idle) return 1;
  return 0;
}

void readyQueueInsert(tss_t * t) {
  struct cpu * c = arch_cpu();
  pqInsert(&readyQueue, t);
  kstat.wakes++;
  t->ks_ready = kstat_now();
  t->ks_waker = c->id;
  t->ks_kind = kstat.cpu[c->id].kind;
  /* a message to a receiver that waits, whose sender waits next for the
     answer (sync_wake: a send's, ipc.c): it runs here when its sender
     blocks, as on one processor, instead of on another processor that
     idles and an IPI to wake it, at each message (an IPC round trip
     twice as slow on four processors: mynos-ccl7). If the sender goes
     on running, the next tick (1 ms) gives it to an idle processor. On
     one processor too: left at the queue's end, the receiver waited for
     the turn, 10 ms, of each thread that only computes, and the answer
     as much again: 98 ms a request beside four, now 3 (mynos-5c35) */
  if (c->sync_wake && c->thread != c->idle && !c->wakee) {
    c->wakee = t;
    c->wakee_idle = 1;
    return;
  }
  arch_smp_kick();                /* a processor that idles: woken */
}

/* the thread runs on another processor now */
static int running_elsewhere(tss_t * t) {
  struct cpu * me = arch_cpu();
  uint32_t i;
  for (i = 0; i < ncpus; i++)
    if (&cpus[i] != me && cpus[i].thread == t) return 1;
  return 0;
}

tss_t * readyQueueNext() {
  return pqShiftQueue(&readyQueue);
}

tss_t * readyQueueExtractThread(tss_t * t) {
  return pqExtractThread(&readyQueue, t);
}

uint32_t readyQueueNElem() {
  return pqNElem(&readyQueue);
}

/* its process is stopped (signal, native 46): ready, it waits in the queue
   until the process is continued */
static int stopped(tss_t * t) {
  process_descriptor_t * p = proc(t->pid);
  return p && p->stopped;
}

/* the thread is in the ready queue (a comparison of pointers: a thread
   that ended may have been freed) */
static int in_ready_queue(tss_t * t) {
  list_elem_t * e;
  for (e = readyQueue.head; e; e = e->next)
    if (e->elem == t) return 1;
  return 0;
}

/* a thread just woken (a futex's waiter) runs soon: next, when its waker
   blocks (sched() takes it first), or at the next tick (1 ms) if its
   waker goes on running. Linux's wake-up preemption, in short, with
   CFS's granularity: OCaml 5's domains wake each other at every
   stop-the-world section and then spin waiting for the one they woke,
   and a woken thread that waited for the time slice's end (10 ms) made
   them 13 times slower on one processor (mynos-c6a). Run at once, before
   its waker, it made every thread switch three (mynos-ofy3): a woken
   waiter of a condition finds the mutex, and OCaml's runtime lock,
   still held by its waker, and sleeps again. Nothing to do if another
   processor idles: it takes the thread. */
void sched_wake_soon(tss_t * t) {
  if (another_idles() || t == currThread) return;
  arch_cpu()->wakee = t;
  arch_cpu()->wakee_idle = 0;
}

/* another processor's wakee, not running yet: that processor runs it when
   its thread blocks (sched_wake_soon, a send's sync_wake) */
static int wakee_elsewhere(tss_t * t) {
  struct cpu * me = arch_cpu();
  uint32_t i;
  for (i = 0; i < ncpus; i++)
    if (&cpus[i] != me && __atomic_load_n(&cpus[i].wakee, __ATOMIC_RELAXED) == t) return 1;
  return 0;
}

/* sched_yield: gives the processor to a ready thread waiting for one, if
   any; not to another processor's wakee (mynos-5xe5). With one ready queue
   for all, a thread yielding in a loop (wined3d waiting for its command
   thread) took the thread just woken by an answer, which its waker's
   processor was to run next, and the two swapped processors at every
   message: Direct3D's command thread got 0-1 frames a second done in
   Wine, against 81 from the program's own thread. Linux's yield, too,
   stays within its processor's queue. */
static int yielding;

void sched_yield_turn(void) {
  yielding = 1;                 /* (sched reads it and clears it: it may
                                   switch to another thread first) */
  sched();
}

/* ... and with nothing to yield to, answered before the big lock
   (x86-64's syscall_entry): 1 if every ready thread runs already or is
   another processor's wakee, so that the call would only pick its own
   thread again. A yield in a loop otherwise entered the kernel flat out,
   and on several processors every other one found the lock taken at
   most of its own ways in. Read without the lock: a thread made ready
   meanwhile is run by its waker's kick or the next tick, as if the yield
   came before. Running threads stay in the ready queue; the idle ones
   never are. */
int sched_yield_idle(void) {
  struct cpu * c = arch_cpu();
  uint32_t i, j, spoken = 0;
  if (c->wakee || c->flush || c->thread == c->idle) return 0;
  for (i = 0; i < ncpus; i++) {
    tss_t * t = __atomic_load_n(&cpus[i].thread, __ATOMIC_RELAXED);
    tss_t * w = __atomic_load_n(&cpus[i].wakee, __ATOMIC_RELAXED);
    if (t && t != cpus[i].idle) spoken++;
    if (w && &cpus[i] != c) {
      for (j = 0; j < ncpus && __atomic_load_n(&cpus[j].thread, __ATOMIC_RELAXED) != w; j++) ;
      if (j == ncpus) spoken++;
    }
  }
  return __atomic_load_n(&readyQueue.nelem, __ATOMIC_RELAXED) <= spoken;
}

/* at processor 0's tick (1 ms): a wake-up left pending since the last
   one runs now: a message's on a processor that idles, if one does (an
   IPI); else on its own processor: 1 if this one's, which then
   schedules; another's is asked of it (its own timer ticks every 10 ms
   only) */
int sched_tick_wakee(void) {
  uint32_t i;
  int mine = 0;
  for (i = 0; i < ncpus; i++) {
    struct cpu * c = &cpus[i];
    if (!c->wakee) continue;
    if (c->wakee_idle && another_idles()) {
      c->wakee = NULL;
      arch_smp_kick();
    } else if (c == arch_cpu()) mine = 1;
    else arch_smp_kick_cpu(i);
  }
  return mine;
}

#if 0
void prova() {
  tss_t * a;
  tss_t * b;
  tss_t * c;
  list_elem_t * el;
  timerTicks = 120;
  a = kmalloc(sizeof(tss_t));
  b = kmalloc(sizeof(tss_t));
  c = kmalloc(sizeof(tss_t));
  timerQueueInsert(a, 2000);
  timerQueueInsert(b, 5000);
  timerQueueInsert(c, 3000);
  el = timerQueue.head;
  printk("\n--");
  print_ulong(timerTicks);
  while (el != NULL) {
    tss_t * t = (tss_t*)el->elem;
    printk("\n----");
    print_ulong(t->timeToWake);
    el = el->next;
  }
  while(1);
}
#endif

void initScheduler() {
  pqInit(&timerQueue);
  pqInit(&readyQueue);
}

void timerQueueInsert(tss_t * t, uint32_t msec) {
  pqInsertOrderByTime(&timerQueue, t, msec);
}

tss_t * timerQueueNext() {
  return pqShiftQueue(&timerQueue);
}

tss_t * timerQueueExtractThread(tss_t * t) {
  return pqExtractThread(&timerQueue, t);
}

uint32_t timerQueueNElem() {
  return pqNElem(&timerQueue);
}

/* a sleeper to wake at this tick */
int timerQueueDue() {
  return !pqEmpty(&timerQueue) &&
    ((tss_t *)(timerQueue.head->elem))->timeToWake < timerTicks;
}

tss_t * timerQueueExtractExpired() {
  tss_t * ret;
  if (pqEmpty(&timerQueue))
    return NULL;
  
  ret = (tss_t*)(timerQueue.head->elem);
  if (ret->timeToWake < timerTicks) {
    // remove the first element...
    pqExtract(&timerQueue);
    // ... and return it
    return ret;
  }
  return NULL;
}

#if 0
void sched1() {
  tss_t * oldThread = currThread;

  do {
    if (currThread->next != NULL)
      currThread = currThread->next;
    else {
      currProcess = (currProcess + 1) % numProcess;
      if (processTable[currProcess]) 
	currThread = processTable[currProcess]->tss;
      else
	currThread = NULL;
    }
    if (currThread && 
	(currThread->timeToWake) && (timerTicks >= currThread->timeToWake)) {
      // SEND A SIGNAL... TODO
      currThread->timeToWake = 0;
      if (currThread->isWaitingOnP != -1)
	__OS_sem_V(currThread->privSem);
    }
  } while ((!processTable[currProcess]) || 
	   (!processTable[currProcess]->isAlive) ||
	   (currThread->isWaitingOnP != -1));

  if (currThread != oldThread)
    switchTo(oldThread, currThread);
}
#endif

/* the counters of a thread switch on this processor (kstat.h): its idle
   time, threads that changed processor, how long a woken one waited */
static void count_switch(tss_t * old, tss_t * new) {
  struct cpu * c = arch_cpu();
  struct kstat_cpu * k = &kstat.cpu[c->id];
  uint64_t now = kstat_now();
  k->switches++;
  if (old == c->idle && k->idle_since) k->idle_cycles += now - k->idle_since;
  if (new == c->idle) {
    k->to_idle++;
    k->idle_since = now;
    return;
  }
  if (new->ks_last_cpu && new->ks_last_cpu != c->id + 1) k->migrated++;
  new->ks_last_cpu = c->id + 1;
  if (new->ks_ready) {
    uint32_t kind = new->ks_kind < KSTAT_KINDS ? new->ks_kind : KSTAT_OTHER;
    if (new->ks_waker == c->id) {
      kstat.wake_local++;
      kstat.wake_local_cycles += now - new->ks_ready;
      kstat.kind_local[kind]++;
    } else {
      kstat.wake_remote++;
      kstat.wake_remote_cycles += now - new->ks_ready;
      kstat.kind_remote[kind]++;
      kstat.kind_remote_cycles[kind] += now - new->ks_ready;
    }
    new->ks_ready = 0;
  }
}

void sched() {
  tss_t * oldThread = currThread;
  tss_t * awaken;
  
  // wake the timeout expired processes
  /* the first of them runs now, here: its time is up. Left to its turn in
     the round robin, a sleep of 10 ms lasted 35 on four busy processors
     (mynos-rver: it was less only while the timer's surplus interrupts
     made the turns shorter) */
  while ((awaken = timerQueueExtractExpired()) != NULL) {
    privV(awaken);
    if (!arch_cpu()->wakee) {
      arch_cpu()->wakee = awaken;
      arch_cpu()->wakee_idle = 0;
    }
  }

  // free the memory of the processes that ended
  reapZombies();

  /* the next ready thread in the round robin that no other processor
     runs; the idle threads (process 0, one per processor) only when no
     other thread is ready: an idle thread keeps the processor until the
     next timer tick, and every IPC exchange that reached it in the round
     robin waited up to a tick (doc/decisions/smp.md) */
  {
    uint32_t n = readyQueueNElem(), k;
    int y = yielding;
    tss_t * next = NULL, * w = arch_cpu()->wakee;
    yielding = 0;
    arch_cpu()->wakee = NULL;
    /* the thread its thread woke first, if still ready and free
       (sched_wake_soon) */
    if (w && w != oldThread && in_ready_queue(w) && !running_elsewhere(w) && !stopped(w)) {
      next = w, n = 0;
      kstat.cpu[arch_cpu()->id].wakee++;
    }
    for (k = 0; k < n; k++) {
      tss_t * t = readyQueueNext();
      if (t->pid == 0 || stopped(t)) continue;
      if (t != oldThread && running_elsewhere(t)) continue;
      if (y && t != oldThread && wakee_elsewhere(t)) continue;
      next = t;
      break;
    }
    if (next == NULL) next = arch_cpu()->idle ? arch_cpu()->idle : oldThread;
    currThread = next;
  }
  currProcess = PSLOT(currThread->pid);

  if (currThread != oldThread) {
    count_switch(oldThread, currThread);
    switchTo(oldThread, currThread);
  }
}

