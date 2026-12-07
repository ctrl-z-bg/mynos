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
 * Linux's calls as library functions (man 3, not man 2): MyNOS is a
 * microkernel, its kernel the mechanism only; what a Linux program asks
 * of a Linux kernel and MyNOS's can answer with what it already offers is
 * answered here, in the program, over MyNOS's native calls (mynos-85zk.2.2).
 *
 * These replace musl's functions of the same names at link time, as
 * stdio.c's do: the programs' link names __mynos_linux_calls with -u
 * (mynos.mk), so the linker takes this object from libmynos, which comes
 * before the C library, and musl's own (which would make the Linux call)
 * are never linked. musl itself is unchanged.
 */

#define _GNU_SOURCE
#include <stdarg.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <pthread.h>
#include <sched.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/sysinfo.h>
#include <mynos.h>

/* (the symbol the programs' link names: this object, whole) */
int __mynos_linux_calls;

/* ---- sysinfo: the memory, the processes, the time since boot ---- */

#define MAXPROC 256

/* the RAM's pages (the kernel's statistics, pid 0), those the processes
   hold (each one's in memory), the processes, the seconds since boot.
   Free memory is the RAM less the processes' pages: the kernel's own (its
   heap, the page tables) are not counted, so it is a little more than the
   kernel would say. No load averages, no swap (the external pager's disk
   is a file's, not swap), no high memory; mem_unit: a page. musl's
   sysconf reads it (_SC_PHYS_PAGES, _SC_AVPHYS_PAGES) through __lsysinfo */
int __lsysinfo(struct sysinfo * info)
{
  static mynos_process_t procs[MAXPROC];
  unsigned int st[6], used = 0;
  int n, i;
  if (mynos_procstat(0, st) < 0) { errno = EINVAL; return -1; }
  n = mynos_processes(procs, MAXPROC);
  if (n < 0) n = 0;
  for (i = 0; i < n; i++) {
    unsigned int p[6];
    if (procs[i].pid > 0 && mynos_procstat(procs[i].pid, p) == 0) used += p[3];
  }
  memset(info, 0, sizeof *info);
  info->uptime = st[5] / 100;            /* (ticks of 10 ms) */
  info->totalram = st[3];
  info->freeram = used < st[3] ? st[3] - used : 0;
  info->procs = (unsigned short)n;
  info->mem_unit = 4096;
  return 0;
}

int sysinfo(struct sysinfo * info)
{
  return __lsysinfo(info);
}

/* ---- prctl: a thread's name (MyNOS's, native 42's: what threads and ps
   show; 15 bytes); any other option EINVAL ---- */

int prctl(int option, ...)
{
  va_list ap;
  unsigned long arg2;
  va_start(ap, option);
  arg2 = va_arg(ap, unsigned long);
  va_end(ap);
  if (option == PR_SET_NAME) {
    if (mynos_threadName((const char *)arg2) < 0) { errno = EFAULT; return -1; }
    return 0;
  }
  if (option == PR_GET_NAME) {
    static mynos_thread_t ts[256];
    int n = mynos_threads(getpid(), ts, 256), i, me = gettid();
    for (i = 0; i < n; i++)
      if (ts[i].tid == me) {
        memcpy((char *)arg2, ts[i].name, 16);
        ((char *)arg2)[15] = 0;
        return 0;
      }
    ((char *)arg2)[0] = 0;
    return 0;
  }
  errno = EINVAL;
  return -1;
}

/* ---- priorities and scheduling: MyNOS has no nice levels and one
   policy; every thread runs alike ---- */

/* setpriority: accepted, nothing changes (Linux lets a process lower its
   own priority, which is what programs ask: V8's background threads) */
int setpriority(int which, id_t who, int prio)
{
  (void)who; (void)prio;
  if (which != PRIO_PROCESS && which != PRIO_PGRP && which != PRIO_USER) { errno = EINVAL; return -1; }
  return 0;
}

/* getpriority: nice 0 */
int getpriority(int which, id_t who)
{
  (void)who;
  if (which != PRIO_PROCESS && which != PRIO_PGRP && which != PRIO_USER) { errno = EINVAL; return -1; }
  return 0;
}

/* sched_getscheduler, sched_getparam: SCHED_OTHER, priority 0 */
int sched_getscheduler(pid_t pid)
{
  if (pid < 0) { errno = EINVAL; return -1; }
  return SCHED_OTHER;
}

int sched_getparam(pid_t pid, struct sched_param * param)
{
  if (pid < 0) { errno = EINVAL; return -1; }
  memset(param, 0, sizeof *param);
  return 0;
}

/* pthread_getschedparam (musl's makes the Linux calls itself; abseil's
   mutexes ask): the same answer */
int pthread_getschedparam(pthread_t t, int * policy, struct sched_param * param)
{
  (void)t;
  *policy = SCHED_OTHER;
  memset(param, 0, sizeof *param);
  return 0;
}
