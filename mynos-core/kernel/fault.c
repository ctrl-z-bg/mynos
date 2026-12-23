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
  }
  return MYNOS_ERR_INVALID;
}
