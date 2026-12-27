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
 * A thread's fault handed to its process (doc/decisions/signals.md): the
 * registers as they were in a record on the thread's stack, the thread gone
 * on at the address the process gave (native 51), the record's in its first
 * argument; and the registers of a record put back. What is made of it, a
 * signal or something else, is the process's own business: libmynos's
 * faults.c. The floating point registers are left as they are.
 */

#include "global.h"
#include "process.h"
#include "sched.h"
#include "fault.h"
#include "mem/mem.h"
#include "mynos.h"
#include "kutils.h"

/* 1: handed, the thread goes on there; 0: the process did not ask, or its
   stack has no room */
int fault_hand(struct frame * f, uint32_t what, uint32_t number, uint32_t error, vaddr_t addr)
{
  vaddr_t entry = processTable[currProcess]->faultEntry;
  vaddr_t sp = FRAME_SP(f), base = currThread->faultStack, top = base + currThread->faultStackSize;
  struct fault_record r;
  if (!entry) return 0;
  /* the stack for these, if it has one and is not on it already */
  if (base && !(sp > base && sp <= top)) sp = top;
  else sp -= FRAME_RED_ZONE;
  sp = (sp - sizeof r) & ~(vaddr_t)63;
  kbzero(&r, sizeof r);
  r.what = what;
  r.number = number;
  r.error = error;
  r.addr = addr;
  kmemcpy(&r.regs, f, sizeof r.regs);
  if (copy_to_user((void *)sp, &r, sizeof r) < 0) return 0;
  arch_fault_enter(f, entry, sp);
  return 1;
}

/* ---- a signal to a thread (doc/decisions/signals.md, "A signal to a
   given thread", mynos-m3mx.9) ---- */

extern int signalAllowed(process_descriptor_t * p);
extern int _mynos_syscall_signal(pid_t pid, int sig);
extern void arch_smp_kick_thread(tss_t * t);
extern int futexInterrupt(tss_t * t);

/* tgkill: the signal goes in that thread's set, and is handed to it as a
   fault record (what FAULT_SIGNAL) when it next goes back to its program,
   from wherever it is in the kernel; nothing there is cut short. A thread
   that runs on another processor is made to go in and out at once. A
   process that did not ask (native 51's set), SIGKILL and SIGSTOP, and an
   architecture without the way back's look (ARCH_FAULT_DIVERT): the
   process's signal, as kill's */
long fault_signal_thread(pid_t pid, pid_t tid, int sig)
{
  process_descriptor_t * p = proc(pid);
  tss_t * t;
  int r;
  if (p == NULL || !p->isAlive || p->pid != pid) return -3;        /* ESRCH */
  for (t = p->tss; t && t->tid != tid; t = t->next) ;
  if (t == NULL) return -3;
  if (!signalAllowed(p)) return -1;                                /* EPERM */
  if (sig == 0) return 0;
  if (sig < 1 || sig >= NSIGNALS) return -22;                      /* EINVAL */
#ifdef ARCH_FAULT_DIVERT
  if (p->sigByThread && p->faultEntry && sig != SIGKILL && sig != SIGSTOP) {
    t->sigDivert |= 1u << sig;
    t->sigDivertFrom = CURRPID;
    /* waiting on a futex: woken (-EINTR); running elsewhere: made to go in
       and out; waiting for a service's answer: given it when that comes */
    if (t != currThread && !futexInterrupt(t)) arch_smp_kick_thread(t);
    return 0;
  }
#endif
  r = _mynos_syscall_signal(pid, sig);
  return r == MYNOS_ERR_DENY ? -1 : r < 0 ? -22 : 0;
}

/* the way back to the program: the first signal of the thread's set handed
   to it (one at a time: the next at the following way back, the end of the
   handler's resume at the latest). One whose record cannot be written goes
   to the process, as kill's */
void fault_divert(struct frame * f)
{
  tss_t * t = currThread;
  uint32_t m = t->sigDivert;
  int sig;
  if (!m) return;
  for (sig = 1; sig < NSIGNALS && !(m & (1u << sig)); sig++) ;
  t->sigDivert &= ~(1u << sig);
  if (processTable[currProcess]->sigByThread &&
      fault_hand(f, FAULT_SIGNAL, (uint32_t)sig, (uint32_t)t->sigDivertFrom, 0))
    return;
  _mynos_syscall_signal(CURRPID, sig);
}

/* native 51: MYNOS_FAULTS_SET, the process's address (0: none);
   MYNOS_FAULTS_STACK, the calling thread's stack for them, and its size (0,
   0: its own); MYNOS_FAULTS_RESUME, the registers of the record at a. f:
   the caller's */
long fault_call(struct frame * f, uint32_t op, vaddr_t a, vaddr_t b)
{
  struct fault_record r;
  switch (op) {
  case 0:
    if (a && !__mem_userArea((void *)a, 1)) return MYNOS_ERR_INVALID;
    processTable[currProcess]->faultEntry = a;
    /* b's bit 0: signals sent to a thread go to it (MYNOS_FAULTS_THREADS) */
    processTable[currProcess]->sigByThread = a && (b & 1);
    return 0;
  case 1:
    if (a && (a + b < a || !__mem_userArea((void *)a, 1))) return MYNOS_ERR_INVALID;
    currThread->faultStack = a;
    currThread->faultStackSize = a ? b : 0;
    return 0;
  case 2:
    if (copy_from_user(&r, (void *)a, sizeof r) < 0) return MYNOS_ERR_INVALID;
    /* (an address no program has would fault on the way out, in the kernel) */
    if (FRAME_PC(&r.regs) < USER_AREA_START || FRAME_PC(&r.regs) >= USER_AREA_END) return MYNOS_ERR_INVALID;
    arch_fault_resume(f, &r.regs);
    return FRAME_RESULT(f);
#ifdef ARCH_FAULT_DIVERT
  case 3: {
    /* MYNOS_FAULTS_KILL: the caller's thread whose thread pointer is a,
       signal b (pthread_kill: musl's pthread_t is where the thread's
       pointer is, not its tid) */
    tss_t * t;
    for (t = processTable[currProcess]->tss; t && t->fs_base != a; t = t->next) ;
    if (t == NULL || !processTable[currProcess]->sigByThread) return MYNOS_ERR_INVALID;
    return fault_signal_thread(CURRPID, t->tid, (int)b) < 0 ? MYNOS_ERR_INVALID : 0;
  }
#endif
  }
  return MYNOS_ERR_INVALID;
}
