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

/* the record's address: handed, the thread goes on there; 0: the process did
   not ask, or its stack has no room. (Not a signal's: sigRecordAt is not set,
   no signal waits for it: a foreign call's record, answered by a call that
   may wait, must not hold them: doc/decisions/foreign-calls.md) */
vaddr_t fault_hand(struct frame * f, uint32_t what, uint32_t number, uint32_t error, vaddr_t addr)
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
#ifdef ARCH_FAULT_RECORD
  ARCH_FAULT_RECORD(&r.regs);                  /* (x86-64: the 32-bit FS, ldt.c) */
#endif
  if (copy_to_user((void *)sp, &r, sizeof r) < 0) return 0;
  arch_fault_enter(f, entry, sp);
  return sp;
}

/* One signal record at a time (mynos-m3mx.9): the kernel does not know a
   thread's mask, so it would hand a record at every way back to the
   program, also while libmynos is still in the last one (even one it only
   notes, blocked), and under a flood records piled up until the stack ran
   out. The last one is being handled while the thread's stack pointer sp is
   under it, on its stack: within the alternate stack if it is there, else
   within 1 MB below it. It ends by itself: the resume, or a jump out, takes
   sp back above it. libmynos ends it sooner (MYNOS_FAULTS_ACCEPT) as a
   handler starts, so that another signal may come in a long handler */
int fault_handling(tss_t * t, vaddr_t sp)
{
  vaddr_t at = t->sigRecordAt, base = t->faultStack, top = base + t->faultStackSize;
  if (!at) return 0;
  /* (at the record itself too: the processor takes an interrupt that waits
     before the first instruction there, the stack pointer still the
     record's; under a flood of IPIs every record went on top of the last,
     384 bytes lower each, before running any) */
  if (base && at > base && at <= top) return sp > base && sp <= at;
  return sp <= at && at - sp < (1UL << 20);
}

/* ---- a signal to a thread (doc/decisions/signals.md, "A signal to a
   given thread", mynos-m3mx.9) ---- */

extern int signalAllowed(process_descriptor_t * p);
extern int _mynos_syscall_signal(pid_t pid, int sig);
extern void arch_smp_kick_thread(tss_t * t);
extern int futexInterrupt(tss_t * t);
extern int ipcInterrupt(tss_t * t);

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
    /* already there, not handed yet: one of each kind waits (POSIX), the
       first sender's, as Linux's. With no record in hand the thread has not
       been back to its program since that one came (fault_divert would
       have handed it), and was kicked or woken then: nothing more. Kicked
       again at each send, a thread flooded by others went in and out of
       the kernel for their IPIs and ran no handler at all (mynos-m3mx.11).
       In a record it may have jumped out of it since (siglongjmp) and
       compute without a call: kicked again, so that its next way back
       looks (without, thsig's workers waited seconds for their handlers) */
    if (t->sigDivert & (1u << sig)) {
      if (!t->sigRecordAt) return 0;
    } else {
      t->sigDivert |= 1u << sig;
      t->sigDivertFrom = CURRPID;
    }
    /* waiting on a futex: woken (-EINTR); in a receive that a signal may
       end (MYNOS_IPC_INTR): woken, the request abandoned (ipc.c); running
       elsewhere: made to go in and out; waiting for a service's answer
       otherwise: given it when that comes */
    if (t != currThread && !futexInterrupt(t) && !ipcInterrupt(t))
      arch_smp_kick_thread(t);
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
  vaddr_t at;
  int sig;
  if (!m) return;
  if (t->sigRecordAt) {
    if (fault_handling(t, FRAME_SP(f))) return;      /* (the next one waits) */
    t->sigRecordAt = 0;
  }
  for (sig = 1; sig < NSIGNALS && !(m & (1u << sig)); sig++) ;
  t->sigDivert &= ~(1u << sig);
  if (processTable[currProcess]->sigByThread &&
      (at = fault_hand(f, FAULT_SIGNAL, (uint32_t)sig, (uint32_t)t->sigDivertFrom, 0)) != 0) {
    t->sigRecordAt = at;
    return;
  }
  _mynos_syscall_signal(CURRPID, sig);
}

/* native 51: MYNOS_FAULTS_SET, the process's address (0: none);
   MYNOS_FAULTS_STACK, the calling thread's stack for them, and its size (0,
   0: its own); MYNOS_FAULTS_RESUME, the registers of the record at a;
   MYNOS_FAULTS_FOREIGN, the code between a and b that may make foreign
   calls itself (0, 0: none). f: the caller's */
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
#ifdef ARCH_FAULT_CHECK
    /* (x86-64: its segments, a program's LDT's too, which an iretq would
       fault on in the kernel, ldt.c) */
    if (!ARCH_FAULT_CHECK(&r.regs)) return MYNOS_ERR_INVALID;
#endif
    /* the last signal record handed, resumed: handled. Left set, a thread
       that took it without a handler (sigwait: no MYNOS_FAULTS_ACCEPT)
       and later slept a little deeper on its stack seemed still in it to
       fault_handling: its futex was not woken for the next signal, nor for
       any after, and it slept for good (thsig on AArch64, whose records lie
       right under the stack pointer: no red zone; mynos-m3mx.12) */
    if (a == currThread->sigRecordAt) currThread->sigRecordAt = 0;
    arch_fault_resume(f, &r.regs);
    return FRAME_RESULT(f);
  case 6:
    /* MYNOS_FAULTS_FOREIGN (doc/decisions/foreign-calls.md): what the calls
       are is not the kernel's to know, only where they came from. Addresses
       only, compared with an instruction's: in the program's part of the
       space, not necessarily there yet (a library's code mapped through
       pagerd comes page by page: __mem_userArea refused it) */
    if ((a || b) && (a >= b || a < USER_AREA_START || b > USER_AREA_END)) return MYNOS_ERR_INVALID;
    processTable[currProcess]->foreignLo = a;
    processTable[currProcess]->foreignHi = b;
    return 0;
#ifdef ARCH_FAULT_DIVERT
  case 3: {
    /* MYNOS_FAULTS_KILL: the caller's thread whose thread pointer is a,
       signal b (pthread_kill: musl's pthread_t is where the thread's
       pointer is, not its tid). No such thread (one that has ended):
       MYNOS_ERR_BROKEN, for libmynos to say ESRCH and not to send it to the
       process, where another thread would run its handler (mynos-m3mx.27) */
    tss_t * t;
    if (!processTable[currProcess]->sigByThread) return MYNOS_ERR_INVALID;
    for (t = processTable[currProcess]->tss; t && ARCH_THREAD_POINTER(t) != a; t = t->next) ;
    if (t == NULL) return MYNOS_ERR_BROKEN;
    return fault_signal_thread(CURRPID, t->tid, (int)b) < 0 ? MYNOS_ERR_INVALID : 0;
  }
  case 4:
    /* MYNOS_FAULTS_ACCEPT: the caller's handler starts, its mask set by
       libmynos: another signal record may come on top from now on */
    currThread->sigRecordAt = 0;
    return 0;
  case 5:
    /* MYNOS_FAULTS_HELD: libmynos holds one sent to this thread, which came
       on its way to a receive a signal may end: that receive ends at once
       (ipc.c) */
    currThread->sigHeld = 1;
    return 0;
#endif
  }
  return MYNOS_ERR_INVALID;
}
