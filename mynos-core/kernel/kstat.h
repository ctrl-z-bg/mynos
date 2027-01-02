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
 * The kernel's counters, for the measurements of SMP (mynos-23lz): where
 * a processor's time goes besides the programs' work. Read whole with
 * mynos_trace(MYNOS_TRACE_COUNTERS, buffer, size) (trace.c), by
 * tests/cpu/kcount.c around a command. Cycles are the TSC's (x86) or the
 * generic timer's counter (AArch64). Updated under the big lock, but a
 * processor's lock_* fields, which only it writes, before it has it.
 */

#ifndef __KSTAT_H__
#define __KSTAT_H__

#include "global.h"
#include "arch.h"

#define KSTAT_CPUS 16                   /* MAXCPUS at most (process.h); its readers
                                           have the number too: mynos-runtime/
                                           mynos_stubs.c, tests/smp */

struct kstat_cpu {
  uint64_t lock_enter;      /* its ways into the kernel (the outermost) */
  uint64_t lock_wait;       /* of which found the big lock taken */
  uint64_t lock_cycles;     /* and waited for it so long */
  uint64_t ipi_sent;        /* IPIs it sent: a thread to run, a process ended */
  uint64_t ipi_tlb;         /* IPIs it sent: a TLB to flush (x86-64) */
  uint64_t ipi_recv;        /* IPIs it received (x86-64) */
  uint64_t switches;        /* thread switches on it */
  uint64_t to_idle;         /* of which to its idle thread */
  uint64_t idle_cycles;     /* time in its idle thread */
  uint64_t migrated;        /* threads it ran that ran last on another processor */
  uint64_t wakee;           /* threads it ran as the one its thread woke (sched.c) */
  uint64_t idle_since;      /* (when it began to idle) */
  uint64_t kind;            /* (what wakes threads now: KSTAT_*) */
};

/* who woke a thread: the kernel's path to readyQueueInsert */
enum { KSTAT_OTHER, KSTAT_SEND, KSTAT_RECV, KSTAT_FUTEX, KSTAT_PORT, KSTAT_KINDS };

struct kstat {
  uint64_t size;            /* sizeof (struct kstat) */
  uint64_t ncpus;
  uint64_t cycles;          /* since the kernel's start (at the read) */
  uint64_t ticks;           /* the timer's ticks now: ms */
  uint64_t wakes;           /* threads made ready (readyQueueInsert) */
  uint64_t wake_local;      /* of which first run on the processor that woke them */
  uint64_t wake_local_cycles;   /* the time from ready to running, theirs */
  uint64_t wake_remote;     /* on another processor */
  uint64_t wake_remote_cycles;
  uint64_t shoot_kernel;    /* TLB shootdowns of the kernel's half (x86-64) */
  uint64_t shoot_user;      /* of a process's half */
  uint64_t shoot_cycles;    /* waiting for the other processors' flushes */
  struct kstat_cpu cpu[KSTAT_CPUS];
  /* the wakes by who woke them (KSTAT_*): first run on the processor that
     woke them, on another, and the time from ready to running there */
  uint64_t kind_local[KSTAT_KINDS], kind_remote[KSTAT_KINDS], kind_remote_cycles[KSTAT_KINDS];
};

extern struct kstat kstat;
extern uint64_t kstat_start;   /* kstat_now() at the kernel's start: a PC's TSC counts from power-on */

/* the wakes in [stmt] were [who]'s (needs process.h's arch_cpu) */
#define KSTAT_WAKE(who, stmt) do { \
    kstat.cpu[arch_cpu()->id].kind = (who); stmt; \
    kstat.cpu[arch_cpu()->id].kind = KSTAT_OTHER; } while (0)

static inline uint64_t kstat_now(void) {
  unsigned int lo, hi;
  arch_cycles(&lo, &hi);
  return ((uint64_t)hi << 32) | lo;
}

#endif
