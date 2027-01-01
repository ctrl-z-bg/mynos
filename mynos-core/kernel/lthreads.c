/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * Linux threads (mynos-l9h): what a C library's pthreads need, and through
 * them OCaml 5's domains.
 *   - clone (120), with CLONE_VM | CLONE_THREAD: a new MyNOS thread in the
 *     calling process, which returns from the system call with eax = 0 on
 *     the stack it was given, all other registers as the caller's (musl's
 *     __clone keeps the function to call in ebp), and its own TLS;
 *   - exit (1) ends the calling thread; exit_group (252) the process;
 *   - futex (240, and 422 with a 64-bit timeout): wait, wake, requeue;
 *   - gettid (224), set_tid_address (258), sched_yield (158).
 * The threads share one CPU: they run in turn, not in parallel.
 */

#include "global.h"
#include "video.h"
#include "mem/mem.h"
#include "mem/externalmem.h"
#include "gdt.h"
#include "tss.h"
#include "process.h"
#include "kstat.h"
#include "threads.h"
#include "sched.h"
#include "sem.h"
#include "kutils.h"
#include "linux_syscalls.h"
#include "time.h"
#include "fault.h"

#ifdef ARCH_FAULT_DIVERT
int fault_handling(tss_t * t, vaddr_t sp);     /* fault.c: one record at a time */
#endif

#define CLONE_VM             0x00000100
#define CLONE_THREAD         0x00010000
#define CLONE_SETTLS         0x00080000
#define CLONE_PARENT_SETTID  0x00100000
#define CLONE_CHILD_CLEARTID 0x00200000
#define CLONE_CHILD_SETTID   0x01000000

#define ENOSYS    38
#define EAGAIN    11
#define EINVAL    22
#define EFAULT    14
#define ETIMEDOUT 110
#define ENOMEM    12
#define EINTR     4

/* ---- futex ---- */

#define FUTEX_WAIT         0
#define FUTEX_WAKE         1
#define FUTEX_REQUEUE      3
#define FUTEX_CMP_REQUEUE  4
#define FUTEX_WAIT_BITSET  9
#define FUTEX_WAKE_BITSET  10
#define FUTEX_CMD_MASK     0x7F   /* without PRIVATE (128), CLOCK_REALTIME */
#define FUTEX_PRIVATE      128
#define FUTEX_CLOCK_REALTIME 256

/* threads waiting on a futex word: (process, address), and, for a word in
   memory shared between processes waited for without FUTEX_PRIVATE, where it
   is in the machine's memory: a wake from another process finds it by that
   (a semaphore of sem_open, a process-shared lock; mynos-7wqy.54). Only a
   shared page has it: a private one is copied after a fork, and the frame
   the parent's waiter had would be its child's */
#define MAXFUTEXWAITERS 256
static struct {
  tss_t * thread;          /* NULL: free entry */
  pid_t pid;
  int32_t * addr;
  paddr_t phys;            /* 0: none (private) */
  int timed;               /* waiting with a timeout */
} waiters[MAXFUTEXWAITERS];
static int waitersTop;         /* the used ones are before it: a wake looks no further */

#define SHARED_THERE (PF_PRESENT | PF_SHARED)

/* where the word at addr, the running process's, is in the machine's memory,
   if its page is there and shared with others; else 0. (Its entry read, not
   arch_virt_to_phys: one that is not there holds the pager's token) */
static paddr_t sharedWord(int32_t * addr) {
  pte_t * e = arch_pte((vaddr_t)addr);
  if (e == NULL || (*e & SHARED_THERE) != SHARED_THERE) return 0;
  return PTE_FRAME(*e) | ((vaddr_t)addr & 0xFFF);
}

/* is waiter i one of the running process's at addr, or, given phys, anybody's
   at that place? (Its process may have unmapped the page since, and the frame
   be somebody else's: then it is not) */
static __attribute__((noinline)) int waitsThere(int i, paddr_t phys) {
  pte_t * e;
  e = __mem_externalPTE(waiters[i].pid, (vaddr_t)waiters[i].addr);
  return e != NULL && (*e & SHARED_THERE) == SHARED_THERE &&
         PTE_FRAME(*e) == (phys & ~(paddr_t)0xFFF);
}

static inline int waitsAt(int i, int32_t * addr, paddr_t phys) {
  if (!waiters[i].thread) return 0;
  if (waiters[i].addr == addr && waiters[i].pid == CURRPID) return 1;
  return phys != 0 && waiters[i].phys == phys && waitsThere(i, phys);
}

static tss_t * firstWoken;      /* futexWake's first, for the handoff */

/* waiter i waits no more, and runs */
static void rouse(int i) {
  tss_t * t = waiters[i].thread;
  waiters[i].thread = NULL;
  /* a waiter whose timeout expired was woken by the timer already:
     waking it twice would leave its private semaphore at 1 */
  if (!waiters[i].timed || timerQueueExtractThread(t) != NULL) {
    KSTAT_WAKE(KSTAT_FUTEX, privV(t));
    if (!firstWoken) firstWoken = t;
  }
}

static int futexWake(int32_t * addr, paddr_t phys, int n) {
  int i, woken = 0;
  firstWoken = NULL;
  while (waitersTop > 0 && !waiters[waitersTop - 1].thread) waitersTop--;
  for (i = 0; i < waitersTop && woken < n; i++)
    if (waitsAt(i, addr, phys)) {
      rouse(i);
      woken++;
    }
  return woken;
}

/* the pager took a shared page away from a process (pagerRevoke): who waits
   there by its place is woken, since the page may come back elsewhere; it
   looks at the word again, and waits again */
void futexPageGone(pid_t pid, vaddr_t addr) {
  int i;
  for (i = 0; i < waitersTop; i++)
    if (waiters[i].thread && waiters[i].phys && waiters[i].pid == pid &&
	(vaddr_t)waiters[i].addr >> 12 == addr >> 12)
      rouse(i);
  firstWoken = NULL;
}

/* forget the waiters of a process that ended */
void futexForget(pid_t pid) {
  int i;
  for (i = 0; i < MAXFUTEXWAITERS; i++)
    if (waiters[i].thread && waiters[i].pid == pid)
      waiters[i].thread = NULL;
}

/* timeout in milliseconds, rounded up; -1 for none */
static int32_t futexWait(int32_t * addr, paddr_t phys, int32_t val, int32_t ms) {
  int i;
  if (*addr != val) return -EAGAIN;
  if (ms == 0) return -ETIMEDOUT;
  /* a signal sent to this thread, not handed to it yet (sent while it came
     in here): back to the program first, which runs it (fault.c) */
#ifdef ARCH_FAULT_DIVERT
  currThread->futexUserSp = arch_user_sp();
  if (currThread->sigDivert && processTable[currProcess]->sigByThread &&
      !fault_handling(currThread, currThread->futexUserSp)) return -EINTR;
#endif
  for (i = 0; i < MAXFUTEXWAITERS && waiters[i].thread; i++) ;
  if (i == MAXFUTEXWAITERS) return -ENOMEM;
  if (i >= waitersTop) waitersTop = i + 1;
  waiters[i].thread = currThread;
  waiters[i].pid = CURRPID;
  waiters[i].addr = addr;
  waiters[i].phys = phys;
  waiters[i].timed = ms > 0;
  if (ms > 0) timerQueueInsert(currThread, ms);
  privP();
  if (currThread->futexIntr) {             /* a signal for it (futexInterrupt) */
    currThread->futexIntr = 0;
    return -EINTR;
  }
  if (waiters[i].thread == currThread) {   /* still waiting: timed out */
    waiters[i].thread = NULL;
    return -ETIMEDOUT;
  }
  return 0;
}

/* fault.c, a signal sent to thread t: if t waits on a futex, it stops
   waiting, its call returns -EINTR, and on its way back to the program the
   signal is handed to it, as Linux runs a handler during futex's wait (a
   pthread_cond_wait, sem_wait, a lock waited for, pthread_join). 1 if so.
   One whose timeout has expired is woken by the timer already: left alone,
   as futexWake leaves it */
int futexInterrupt(tss_t * t) {
  int i;
  for (i = 0; i < MAXFUTEXWAITERS; i++)
    if (waiters[i].thread == t) {
#ifdef ARCH_FAULT_DIVERT
      /* (waiting in a record's handling: the signal waits, the futex too;
         its stack pointer is the wait's, so only for one that waits) */
      if (fault_handling(t, t->futexUserSp)) return 1;
#endif
      if (waiters[i].timed && timerQueueExtractThread(t) == NULL) return 1;
      waiters[i].thread = NULL;
      t->futexIntr = 1;
      KSTAT_WAKE(KSTAT_FUTEX, privV(t));
      sched_wake_soon(t);
      return 1;
    }
  return 0;
}

static int32_t futexRequeue(int32_t * addr, paddr_t phys, int n, int nmove,
			    int32_t * addr2, paddr_t phys2) {
  int i, woken = futexWake(addr, phys, n), moved = 0;
  tss_t * first = firstWoken;
  for (i = 0; i < waitersTop && moved < nmove; i++)
    if (waitsAt(i, addr, phys)) {
      if (waiters[i].pid == CURRPID) {
	waiters[i].addr = addr2;
	waiters[i].phys = phys2;
      }
      else rouse(i);     /* where addr2 is in its process, we do not know: it looks again */
      moved++;
    }
  firstWoken = first;
  return woken + moved;
}

/* the word's page is the pager's now, not in memory: it went between the
   program's look and its call */
static int pageAway(int32_t * addr) {
  pte_t * e = arch_pte((vaddr_t)addr);
  return e != NULL && (*e & PF_USER) && IS_PAGER_ENTRY(*e);
}

static int32_t futex(int32_t * addr, int op, int32_t val, vaddr_t arg4,
		     int32_t * addr2, int32_t val3, int ts64) {
  int32_t ms = -1;
  int cmd = op & FUTEX_CMD_MASK;
  paddr_t phys;

  if (!__mem_userArea(addr, sizeof *addr)) {
    if (((vaddr_t)addr & 3) || !pageAway(addr)) return -EFAULT;
    /* (who waited there was woken when it went; who comes to wait looks
       again, and the page comes back) */
    return cmd == FUTEX_WAKE || cmd == FUTEX_WAKE_BITSET ? 0 : -EAGAIN;
  }
  phys = (op & FUTEX_PRIVATE) ? 0 : sharedWord(addr);
  if (addr2 && (cmd == FUTEX_REQUEUE || cmd == FUTEX_CMP_REQUEUE) &&
      !__mem_userArea(addr2, sizeof *addr2))
    return -EFAULT;
  switch (cmd) {
  case FUTEX_WAIT:
  case FUTEX_WAIT_BITSET:
    if (arg4) {
      if (!__mem_userArea((void *)arg4, ts64 ? 16 : 8)) return -EFAULT;
      /* a struct timespec (time_t of 32 or 64 bits): the low 32 bits of
	 the seconds are enough for a timeout */
      int32_t sec = ((int32_t *)arg4)[0];
      int32_t nsec = ((int32_t *)arg4)[ts64 ? 2 : 1];
      if (cmd == FUTEX_WAIT_BITSET) {     /* an absolute time */
	uint32_t now_s, now_ns;
	time_now((op & FUTEX_CLOCK_REALTIME) ? CLOCK_REALTIME
					     : CLOCK_MONOTONIC,
		 &now_s, &now_ns);
	sec -= (int32_t)now_s;
	nsec -= (int32_t)now_ns;
	while (nsec < 0) { nsec += 1000000000; sec--; }
	if (sec < 0) sec = nsec = 0;
      }
      if (sec < 0 || nsec < 0) return -EINVAL;
      ms = sec > 1000000 ? 1000000000 : sec * 1000 + (nsec + 999999) / 1000000;
    }
    return futexWait(addr, phys, val, ms);
  case FUTEX_WAKE:
  case FUTEX_WAKE_BITSET: {
    /* the woken thread runs next, or at the next tick if its waker goes
       on running, if no other processor takes it (sched_wake_soon:
       mynos-c6a, mynos-ofy3) */
    int n = futexWake(addr, phys, val);
    if (firstWoken) sched_wake_soon(firstWoken);
    return n;
  }
  case FUTEX_CMP_REQUEUE:
    if (*addr != val3) return -EAGAIN;
    /* fall through */
  case FUTEX_REQUEUE:
    return futexRequeue(addr, phys, val, (int)arg4, addr2,
			(op & FUTEX_PRIVATE) || !addr2 ? 0 : sharedWord(addr2));
  default:
    return -ENOSYS;
  }
}

int32_t _linux_syscall_futex(int32_t * addr, int op, int32_t val,
			     vaddr_t arg4, int32_t * addr2, int32_t val3) {
  return futex(addr, op, val, arg4, addr2, val3, 0);
}

int32_t _linux_syscall_futex_time64(int32_t * addr, int op, int32_t val,
				    vaddr_t arg4, int32_t * addr2,
				    int32_t val3) {
  return futex(addr, op, val, arg4, addr2, val3, 1);
}

/* ---- clone, exit, thread ids ---- */

extern void _linux_syscall_exit(int status);

/* exit (1): the calling thread ends; the process with its last thread */
void _linux_syscall_exit_thread(int status) {
  if (processTable[currProcess]->numThreads <= 1) {
    _linux_syscall_exit(status);
    return;
  }
  if (currThread->clearTid &&          /* pthread_join waits on it */
      __mem_userArea(currThread->clearTid, sizeof(int32_t))) {
    *currThread->clearTid = 0;
    futexWake(currThread->clearTid, 0, 0x7FFFFFFF);
  }
  __OS_threadExit((void *)(long)status);
}

int32_t _linux_syscall_gettid(void) {
  return currThread->tid;
}

int32_t _linux_syscall_set_tid_address(int32_t * tidptr) {
  if (tidptr && !__mem_userArea(tidptr, sizeof *tidptr)) return -EFAULT;
  currThread->clearTid = tidptr;
  return currThread->tid;
}

/* another thread's turn, not another processor's wakee (sched.c); on
   x86-64 not even here when there is none: syscall_entry answers,
   without the big lock (sched_yield_idle) */
int32_t _linux_syscall_sched_yield(void) {
  sched_yield_turn();
  return 0;
}
