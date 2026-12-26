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

/* The event recorder's system call (native 32): see mynos.h. */

#include <unistd.h>
#include <stdlib.h>
#include <mynos.h>
#include "syscall.h"

int mynos_trace(int op, void * arg1, unsigned int arg2) {
  return __mynos_syscall(32, op, (long)arg1, (long)arg2, 0, 0);
}

/* processes (native 33) */
int mynos_processes(mynos_process_t * buf, int max) {
  return __mynos_syscall(33, (long)buf, max, 0, 0, 0);
}

int mynos_isSibling(int pid) {
  mynos_process_t * ps = malloc(1000 * sizeof *ps);
  int n, i, ours = -1, its = -2, self = (int)getpid();
  if (!ps) return 0;
  n = mynos_processes(ps, 1000);
  for (i = 0; i < n; i++) {
    if (ps[i].pid == self) ours = ps[i].ppid;
    if (ps[i].pid == pid) its = ps[i].ppid;
  }
  free(ps);
  return ours == its;
}

/* kill (native 34) */
int mynos_kill(int pid) {
  return __mynos_syscall(34, pid, 0, 0, 0, 0);
}

int mynos_signal(int pid, int sig) {
  return __mynos_syscall(46, pid, sig, 0, 0, 0);
}

/* namespace (native 47) */
int mynos_namespace(int op, int a, int b) {
  return __mynos_syscall(47, op, a, b, 0, 0);
}

int mynos_fromSystem(int channel) {
  struct mynos_identity id;
  /* (nor a user's program, an administrator's neither: sudo) */
  return mynos_user(MYNOS_USER_CALLER, channel, &id) == 0 && id.user == 0 &&
         mynos_namespace(MYNOS_NS_OF, id.pid, 0) == 0;
}

/* the parents before their children: a script ended or stopped does not go
   on to its next command. The list is read first: a process that ends
   leaves its children to nobody */
int mynos_signalTree(int pid, int sig) {
  mynos_process_t ps[256];
  int tree[256], n = 1, k, i, r, np = mynos_processes(ps, 256);
  if (pid < 0) {
    int self = 0, me = getpid();
    if (pid == -MYNOS_GROUP_SYSTEM) return MYNOS_ERR_DENY;
    r = MYNOS_ERR_INVALID;
    for (i = 0; i < np; i++) {
      if (mynos_group(MYNOS_GROUP_OF, ps[i].pid, 0) != -pid) continue;
      if (ps[i].pid == me) { self = 1; continue; }
      k = mynos_signal(ps[i].pid, sig);
      if (r != 0) r = k;
    }
    if (self) r = mynos_signal(me, sig);         /* (it may end us) */
    return r;
  }
  tree[0] = pid;
  for (k = 0; k < n; k++)
    for (i = 0; i < np && n < 256; i++)
      if (ps[i].ppid == tree[k] && ps[i].pid != tree[k]) tree[n++] = ps[i].pid;
  r = mynos_signal(pid, sig);
  for (k = 1; k < n; k++) mynos_signal(tree[k], sig);
  return r;
}

/* the kernel's log (native 35) */
int mynos_klog(unsigned int from, char * buf, unsigned int max) {
  return __mynos_syscall(35, (long)from, (long)buf, (long)max, 0, 0);
}

/* the kernel console's answers (native 44) */
int mynos_answers(char * buf, unsigned int max) {
  return __mynos_syscall(44, (long)buf, (long)max, 0, 0, 0);
}

/* the page faults resolved (native 36) */
int mynos_faults(int pid, unsigned int out[2]) {
  return __mynos_syscall(36, pid, (long)out, 0, 0, 0);
}

/* the external pager (native 37) */
/* the pager itself: its reads and writes of files are not sent to the pager */
int __mynos_is_pager;

int mynos_pagerRegister(void) {
  int r = __mynos_syscall(37, MYNOS_PAGER_REGISTER, 0, 0, 0, 0);
  if (r >= 0) __mynos_is_pager = 1;
  return r;
}

void * mynos_pagerRegion(int pid, unsigned int npages, unsigned int token, int writable) {
  int page = __mynos_syscall(37, MYNOS_PAGER_REGION, pid, (long)npages, (long)token, writable);
  return page <= 0 ? (void *)0 : (void *)((unsigned long)page << 12);
}

long mynos_pagerRegionAt(int pid, unsigned int npages, unsigned int token, unsigned long how) {
  return __mynos_syscall(37, MYNOS_PAGER_REGION, pid, (long)npages, (long)token, (long)how);
}

/* (the kernel tells the page's number, 32 bits as the rest: its address
   may be above 4 GB, mynos-ydxe) */
int mynos_pagerNext(mynos_pager_fault_t * f) {
  unsigned int e[4];
  int r = __mynos_syscall(37, MYNOS_PAGER_NEXT, (long)e, 0, 0, 0);
  if (r == 1) { f->pid = (int)e[0]; f->addr = (unsigned long)e[1] << 12; f->token = e[2]; f->write = (int)e[3]; }
  return r;
}

int mynos_pagerSupply(int pid, void * addr, void * src) {
  return __mynos_syscall(37, MYNOS_PAGER_SUPPLY, pid, (long)addr, (long)src, 0);
}

/* regions (native 43) */
void * mynos_regionReserve(void * hint, unsigned long size, int flags) {
  long page = __mynos_syscall(43, MYNOS_REGION_RESERVE, (long)hint, (long)size, flags, 0);
  return page <= 0 ? (void *)0 : (void *)((unsigned long)page << 12);
}

int mynos_regionCommit(void * addr, unsigned long size, int prot) {
  return __mynos_syscall(43, MYNOS_REGION_COMMIT, (long)addr, (long)size, prot, 0);
}

int mynos_regionDecommit(void * addr, unsigned long size) {
  return __mynos_syscall(43, MYNOS_REGION_DECOMMIT, (long)addr, (long)size, 0, 0);
}

int mynos_regionProtect(void * addr, unsigned long size, int prot) {
  return __mynos_syscall(43, MYNOS_REGION_PROTECT, (long)addr, (long)size, prot, 0);
}

int mynos_regionDiscard(void * addr, unsigned long size) {
  return __mynos_syscall(43, MYNOS_REGION_DISCARD, (long)addr, (long)size, 0, 0);
}

int mynos_regionRelease(void * addr, unsigned long size, int flags) {
  return __mynos_syscall(43, MYNOS_REGION_RELEASE, (long)addr, (long)size, flags, 0);
}

int mynos_regionInherit(void * addr, unsigned long size, int inherit) {
  return __mynos_syscall(43, MYNOS_REGION_INHERIT, (long)addr, (long)size, inherit != 0, 0);
}

int mynos_regionMapped(void * addr, unsigned long size) {
  long r = __mynos_syscall(43, MYNOS_REGION_QUERY, (long)addr, (long)size, 0, 0);
  return r == 0 ? 1 : r == MYNOS_ERR_FULL ? 0 : (int)r;
}

/* a process's statistics (native 38) */
int mynos_procstat(int pid, unsigned int out[6]) {
  return __mynos_syscall(38, pid, (long)out, 0, 0, 0);
}

/* a process's threads (native 41) */
int mynos_threads(int pid, mynos_thread_t * buf, int max) {
  return __mynos_syscall(41, pid, (long)buf, max, 0, 0);
}

/* the calling thread's name (native 42) */
int mynos_setTime(unsigned int sec, unsigned int nsec) {
  return (int)__mynos_syscall(45, (long)sec, (long)nsec, 0, 0, 0);
}

int mynos_threadName(const char * name) {
  unsigned int n = 0;
  while (name[n] && n < 15) n++;
  return __mynos_syscall(42, (long)name, n, 0, 0, 0);
}

int mynos_pagerQuery(int pid, void * addr) {
  return __mynos_syscall(37, MYNOS_PAGER_QUERY, pid, (long)addr, 0, 0);
}

int mynos_pagerEvict(int pid, void * addr, void * dst, unsigned int token, int writable) {
  return __mynos_syscall(37, MYNOS_PAGER_EVICT, pid, (long)addr, (long)dst,
                         (int)((token << 1) | (writable ? 1 : 0)));
}

int mynos_pagerCopy(int pid, void * addr, void * dst) {
  return __mynos_syscall(37, MYNOS_PAGER_COPY, pid, (long)addr, (long)dst, 0);
}

int mynos_pagerShare(const mynos_pager_share_t * s) {
  return __mynos_syscall(37, MYNOS_PAGER_SHARE, (long)s, 0, 0, 0);
}

int mynos_pagerSeen(int pid, void * addr, void * src) {
  return __mynos_syscall(37, MYNOS_PAGER_SEEN, pid, (long)addr, (long)src, 0);
}

int mynos_pagerRevoke(int pid, void * addr, void * src, unsigned int token) {
  return __mynos_syscall(37, MYNOS_PAGER_REVOKE, pid, (long)addr, (long)src, (long)token);
}

int mynos_pagerRefs(void * src) {
  return __mynos_syscall(37, MYNOS_PAGER_REFS, (long)src, 0, 0, 0);
}

