/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * libmynos's own condition variables (inside.h puts them in place of
 * musl's in its files). The same, but for one thing: a signal sent to the
 * waiting thread ends the wait (the kernel's futex returns EINTR,
 * lthreads.c), which musl's waits on through. The wait then returns 0, as
 * a spurious wake-up does, the mutex taken again; the loop around it sees
 * the signal due (__mynos_thread_due) and ends its call with EINTR, so the
 * handler runs once the thread is out of libmynos, as on Linux after its
 * call: never inside one half done (doc/decisions/signals.md, "Waits").
 *
 * A sequence number and futex: a waiter reads it, gives the mutex up and
 * sleeps while it is unchanged; signal and broadcast move it and wake one
 * or all, if any waits. Kept in a pthread_cond_t: zeros are one with
 * CLOCK_REALTIME (PTHREAD_COND_INITIALIZER).
 */

#define MYNOS_INSIDE_RAW                /* musl's mutexes, uncounted: the
                                           count stays as its caller's */
#include <errno.h>
#include <limits.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/syscall.h>
#include "inside.h"

#define FUTEX_WAIT          0
#define FUTEX_WAKE          1
#define FUTEX_WAIT_BITSET   9
#define FUTEX_PRIVATE       128
#define FUTEX_CLOCK_REALTIME 256

/* a timeout's call: on i386 musl's time_t has 64 bits, futex (240) takes 32 */
#ifdef SYS_futex_time64
#define SYS_FUTEX_TIMED SYS_futex_time64
#else
#define SYS_FUTEX_TIMED SYS_futex
#endif

struct mcond {
  volatile int seq;
  volatile int waiters;
  int clock;
  int shared;                /* between processes: its futex not private (mynos-7wqy.54);
                                0 in PTHREAD_COND_INITIALIZER's */
};

#define PRIVATE_IF(m) ((m)->shared ? 0 : FUTEX_PRIVATE)

__thread volatile int __mynos_held_new;               /* inside.h */
__thread volatile int * volatile __mynos_waits_on;

_Static_assert(sizeof(struct mcond) <= sizeof(pthread_cond_t), "a pthread_cond_t holds it");

int __mynos_cond_init(pthread_cond_t * c, const pthread_condattr_t * a)
{
  struct mcond * m = (struct mcond *)c;
  clockid_t k = CLOCK_REALTIME;
  int shared = PTHREAD_PROCESS_PRIVATE;
  memset(c, 0, sizeof *c);
  if (a) { pthread_condattr_getclock(a, &k); pthread_condattr_getpshared(a, &shared); }
  m->clock = (int)k;
  m->shared = shared == PTHREAD_PROCESS_SHARED;
  return 0;
}

int __mynos_cond_destroy(pthread_cond_t * c)
{
  (void)c;
  return 0;
}

static int wake(pthread_cond_t * c, int n)
{
  struct mcond * m = (struct mcond *)c;
  __atomic_fetch_add(&m->seq, 1, __ATOMIC_SEQ_CST);
  if (__atomic_load_n(&m->waiters, __ATOMIC_SEQ_CST))
    syscall(SYS_futex, &m->seq, FUTEX_WAKE | PRIVATE_IF(m), n, 0, 0, 0);
  return 0;
}

int __mynos_cond_signal(pthread_cond_t * c) { return wake(c, 1); }
int __mynos_cond_broadcast(pthread_cond_t * c) { return wake(c, INT_MAX); }

/* (a waiter counted before it reads seq, and the waker reads the count
   after moving seq, both in one order: either it is woken, or it sees seq
   moved and does not sleep) */
int __mynos_cond_timedwait(pthread_cond_t * restrict c, pthread_mutex_t * restrict mx,
                           const struct timespec * restrict at)
{
  struct mcond * m = (struct mcond *)c;
  int s, r = 0, e = errno;
  if (at && (at->tv_nsec < 0 || at->tv_nsec >= 1000000000)) return EINVAL;
  __atomic_fetch_add(&m->waiters, 1, __ATOMIC_SEQ_CST);
  /* (a signal handed to this thread after its caller looked for one: before
     the next line, held_new says it, and the caller looks again; after, it
     moves seq, and the futex does not sleep) */
  __mynos_waits_on = &m->seq;
  s = __atomic_load_n(&m->seq, __ATOMIC_SEQ_CST);
  if (__mynos_held_new) {
    __mynos_held_new = 0;
    __mynos_waits_on = NULL;
    __atomic_fetch_sub(&m->waiters, 1, __ATOMIC_SEQ_CST);
    return 0;
  }
  pthread_mutex_unlock(mx);
  if (at) {
    if (syscall(SYS_FUTEX_TIMED, &m->seq,
                FUTEX_WAIT_BITSET | PRIVATE_IF(m) |
                (m->clock == CLOCK_REALTIME ? FUTEX_CLOCK_REALTIME : 0),
                s, at, 0, -1) < 0 && errno == ETIMEDOUT)
      r = ETIMEDOUT;
  } else
    syscall(SYS_futex, &m->seq, FUTEX_WAIT | PRIVATE_IF(m), s, 0, 0, 0);
  __mynos_waits_on = NULL;
  __atomic_fetch_sub(&m->waiters, 1, __ATOMIC_SEQ_CST);
  pthread_mutex_lock(mx);
  errno = e;
  return r;
}

int __mynos_cond_wait(pthread_cond_t * restrict c, pthread_mutex_t * restrict mx)
{
  return __mynos_cond_timedwait(c, mx, NULL);
}
