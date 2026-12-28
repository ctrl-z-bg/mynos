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
 * "Inside libmynos" (doc/decisions/signals.md, "A signal to a given thread",
 * Cesare's addition; mynos-m3mx.9). On Linux read, write and poll are in the
 * kernel, whole for a handler; here they are in libmynos, under its mutexes.
 * A signal sent to a thread that holds one of them is held for that thread
 * (signals.c) and run when it holds none: so a handler never waits for a lock
 * its own thread has, nor jumps out of one half done. Each of libmynos's
 * files that has mutexes includes this after <pthread.h>: their lock and
 * unlock count, for the thread, how many it holds.
 */

#ifndef MYNOS_INSIDE_H
#define MYNOS_INSIDE_H

#include <pthread.h>

/* 1 once the program takes signals by thread (its first handler of a signal
   other than the five faults: faults.c), never 0 again. Until then nothing
   is counted: no thread-local data touched, which a dynamic program's
   loader does not have yet when it first allocates */
extern volatile int __mynos_thread_signals;
extern __thread volatile int __mynos_inside;          /* locks of libmynos held */
extern __thread volatile unsigned int __mynos_thread_held;   /* signals held for this thread */
void __mynos_thread_signals_run(void);
int __mynos_thread_due_slow(void);

/* a signal held for this thread since its last wait on a condition (cond.c)
   looked; and the sequence number it is about to sleep on, or sleeps on:
   holding one moves it, so that the thread does not go to sleep over it */
extern __thread volatile int __mynos_held_new;
extern __thread volatile int * volatile __mynos_waits_on;

/* a signal sent to this thread that it does not block, held: libmynos's
   waits end their call (EINTR) when one is, so that it runs, out of the
   call (cond.c) */
static inline int __mynos_thread_due(void)
{
  return __mynos_thread_signals && __mynos_thread_held && __mynos_thread_due_slow();
}

/* (a count left at 0 by a begin before the program asked is not taken below
   0 by its end) */
static inline void __mynos_inside_begin(void)
{
  if (__mynos_thread_signals) __mynos_inside++;
  __atomic_signal_fence(__ATOMIC_SEQ_CST);
}

static inline void __mynos_inside_end(void)
{
  __atomic_signal_fence(__ATOMIC_SEQ_CST);
  if (__mynos_thread_signals && __mynos_inside > 0 &&
      --__mynos_inside == 0 && __mynos_thread_held) __mynos_thread_signals_run();
}

static inline int __mynos_mutex_lock(pthread_mutex_t * m)
{
  __mynos_inside_begin();               /* (a signal while it waits for it: held too) */
  return pthread_mutex_lock(m);
}

static inline int __mynos_mutex_trylock(pthread_mutex_t * m)
{
  int r;
  __mynos_inside_begin();
  if ((r = pthread_mutex_trylock(m)) != 0) __mynos_inside_end();
  return r;
}

static inline int __mynos_mutex_unlock(pthread_mutex_t * m)
{
  int r = pthread_mutex_unlock(m);
  __mynos_inside_end();
  return r;
}

/* __mynos_inside_begin, __mynos_inside_end (above) also go around a request
   to a service, from the connection to its end: the kernel's state for it
   is the thread's (its semaphore, its last channel), which a handler's own
   request in between would take */

/* a request a signal may cut short (doc/decisions/signals.md, "A thread
   waiting for a service", mynos-m3mx.13): set by the caller (a pipe's read)
   for the next request, to its own count of __mynos_inside; that request's
   wait for its answer then ends when a signal comes to the thread (the
   kernel's MYNOS_IPC_INTR), the request abandoned, unless more of libmynos
   is held than the caller's own (the count is not that one). While
   such a request is on its way (__mynos_intr_window: opened by the caller
   before its count is raised, closed at the wait's end), a signal held for
   the thread is told to the kernel, so the wait does not begin over it */
extern __thread volatile int __mynos_intr_next, __mynos_intr_window;
/* 1 until a handler without SA_RESTART runs on this thread (act_in): a call
   cut short starts again while it stays 1 */
extern __thread volatile int __mynos_restart;

/* libmynos's condition variables (cond.c): a signal sent to the waiting
   thread ends their wait */
int __mynos_cond_init(pthread_cond_t * c, const pthread_condattr_t * a);
int __mynos_cond_destroy(pthread_cond_t * c);
int __mynos_cond_signal(pthread_cond_t * c);
int __mynos_cond_broadcast(pthread_cond_t * c);
int __mynos_cond_wait(pthread_cond_t * restrict c, pthread_mutex_t * restrict m);
int __mynos_cond_timedwait(pthread_cond_t * restrict c, pthread_mutex_t * restrict m,
                           const struct timespec * restrict at);

#ifndef MYNOS_INSIDE_RAW
#define pthread_mutex_lock __mynos_mutex_lock
#define pthread_mutex_trylock __mynos_mutex_trylock
#define pthread_mutex_unlock __mynos_mutex_unlock
#define pthread_cond_init __mynos_cond_init
#define pthread_cond_destroy __mynos_cond_destroy
#define pthread_cond_signal __mynos_cond_signal
#define pthread_cond_broadcast __mynos_cond_broadcast
#define pthread_cond_wait __mynos_cond_wait
#define pthread_cond_timedwait __mynos_cond_timedwait
#endif

#endif
