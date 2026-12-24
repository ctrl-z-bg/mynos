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

/* an idle processor polls a moment before it halts (mynos-er6r): a thread
   made ready meanwhile starts there with no IPI and no way out of the halt,
   which under KVM are the host's work and cost more than a message. Once
   each time it goes idle, not after each tick of an idle machine.
   cycles_us: set where the other processors start (arch smp.c) */
uint64_t cycles_us;

/* under the big lock: processor c, which idles, is told that a thread is
   ready. 1: it polls and will see; 0: it needs an IPI. (The one writes
   kicked and reads polling, the other clears polling and reads kicked:
   in this order, one of the two sees the other's) */
int idle_told(struct cpu * c) {
  __atomic_store_n(&c->kicked, 1, __ATOMIC_SEQ_CST);
  return __atomic_load_n(&c->polling, __ATOMIC_SEQ_CST);
}

/* the processor to give a ready thread to: one that idles, better if no
   other thread was given to it since it last looked; NULL: none idles */
struct cpu * idle_choose(void) {
  struct cpu * me = arch_cpu(), * told = NULL;
  uint32_t i;
  for (i = 0; i < ncpus; i++) {
    struct cpu * c = &cpus[i];
    if (c == me || c->thread != c->idle) continue;
    if (!c->kicked) return c;
    if (!told) told = c;
  }
  return told;
}

/* the idle threads' body, for ever: until an interrupt, or a thread ready */
void idle_wait(void) {
  struct cpu * c = arch_cpu();
  arch_irq_enable();
  if (c->went_idle && ncpus > 1 && cycles_us) {
    uint64_t t0 = kstat_now();
    c->went_idle = 0;
    __atomic_store_n(&c->polling, 1, __ATOMIC_SEQ_CST);
    while (!c->kicked && kstat_now() - t0 < cycles_us * IDLE_POLL_US) arch_pause();
    __atomic_store_n(&c->polling, 0, __ATOMIC_SEQ_CST);
    if (__atomic_load_n(&c->kicked, __ATOMIC_SEQ_CST)) {
      arch_irq_disable();
      arch_boot_lock();
      sched();
      arch_cpu()->went_idle = 1;        /* (back here: idle again) */
      arch_boot_unlock();
      return;
    }
  }
  arch_wait_interrupt();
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
     on running, the next tick (1 ms) gives it to an idle processor */
  if (c->sync_wake && ncpus > 1 && c->thread != c->idle && !c->wakee) {
    c->wakee = t;
    c->wakee_idle = 1;
    return;
  }
#ifndef WAKE_REMOTE
  /* a second one (a service that answers two: a pipe's writer and its
     reader): if its turns are short (it reads a byte, and waits again), in
     the queue, for this processor when it blocks, or for an idle one at the
     next tick: to wake that one costs more than the turn. One that works at
     each message goes to an idle processor at once: four such, told
     together, took twice the time kept here */
  if (c->sync_wake && ncpus > 1 && c->thread != c->idle && t->turn < cycles_us * SHORT_TURN_US) return;
#endif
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

#ifndef WAKE_REMOTE
/* a thread is ready and no processor runs it */
static int one_waits(void) {
  list_elem_t * e;
  uint32_t i;
  for (e = readyQueue.head; e; e = e->next) {
    tss_t * t = e->elem;
    if (t->pid == 0 || stopped(t)) continue;
    for (i = 0; i < ncpus && cpus[i].thread != t; i++) ;
    if (i == ncpus) return 1;
  }
  return 0;
}
#endif

/* at processor 0's tick (1 ms): a wake-up left pending since the last
   one runs now: a message's on a processor that idles, if one does (an
   IPI); else on its own processor: 1 if this one's, which then
   schedules; another's is asked of it (its own timer ticks every 10 ms
   only) */
int sched_tick_wakee(void) {
  uint32_t i;
  int mine = 0;
#ifndef WAKE_REMOTE
  if (one_waits() && another_idles()) arch_smp_kick();
#endif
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
  /* a thread's turn: from when it runs to when it waits, the times it was
     put aside for another left out */
  old->ks_ran += now - old->ks_start;
  if (old->queue != &readyQueue) {
    /* the longest of late, forgotten slowly: one that works, then asks a
       service for something, waits some six times in between, a moment */
    if (old->ks_ran >= old->turn) old->turn = old->ks_ran;
    else old->turn -= old->turn / TURN_FORGET;
    old->ks_ran = 0;
  }
  new->ks_start = now;
  if (old == c->idle && k->idle_since) k->idle_cycles += now - k->idle_since;
  if (new == c->idle) {
    c->went_idle = 1;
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

  arch_cpu()->kicked = 0;               /* (what is ready is looked at now) */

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
    tss_t * next = NULL, * w = arch_cpu()->wakee;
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

