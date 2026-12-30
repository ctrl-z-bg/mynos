/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The ways into the kernel on AArch64 (entry.S): every exception, from
   EL0 or EL1, leaves a struct frame on the thread's kernel stack (SP_EL1)
   and calls arm_trap (idt.c). The PC's vector numbers stay as names:
   set_vector keeps a handler per number, which the GIC's dispatch calls
   for MyNOS's lines (M_VEC + line). */

#ifndef __IDT_H__
#define __IDT_H__

#include "global.h"
#include "kutils.h"

struct frame {
  uint64_t x[31];                       /* x0-x30: 0..240 */
  uint64_t sp;                          /* 248: SP_EL0, the process's stack */
  uint64_t pc;                          /* 256: ELR_EL1 (ARCH_FRAME_IP: 32) */
  uint64_t pstate;                      /* 264: SPSR_EL1 */
  uint64_t esr, far;                    /* 272, 280 */
  uint64_t vector, pad;                 /* 288: the vector table's entry */
};

/* faults handed to the program (fault.c): there, the record in x0; and a
   record's registers put back, of the flags N, Z, C and V */
#define FRAME_RED_ZONE 0
/* the way back to a process looks for signals sent to the thread (entry.S's
   trap_return: fault.c's fault_divert, mynos-m3mx.12) */
#define ARCH_FAULT_DIVERT 1
/* (as x86-64's) */
extern struct frame * current_frame;
#define arch_user_sp() (current_frame ? FRAME_SP(current_frame) : 0)
#define ARCH_THREAD_POINTER(t) ((t)->fs_base)
#define FRAME_SP(f) ((f)->sp)
#define FRAME_PC(f) ((f)->pc)
#define FRAME_RESULT(f) ((f)->x[0])
#define FRAME_USER_FLAGS 0xF0000000UL
static inline void arch_fault_enter(struct frame * f, uint64_t entry, uint64_t sp)
{
  f->pc = entry;
  f->sp = f->x[0] = sp;
  f->pstate &= FRAME_USER_FLAGS;               /* (no step, no branch's mark) */
}
static inline void arch_fault_resume(struct frame * f, const struct frame * r)
{
  uint64_t vector = f->vector;
  kmemcpy(f, r, sizeof *f);
  f->vector = vector;                          /* (arm_trap looks at it) */
  f->pstate = r->pstate & FRAME_USER_FLAGS;
}

/* an interrupt's handler, called from the GIC's dispatch (the kernel
   entered already, by entry.S) */
#define TRAP_WRAPPER(NAME) \
  void NAME##_handler(); \
  void NAME##_TRAP(void) { NAME##_handler(); }

void set_vector(void * handler, unsigned char interrupt, unsigned short control_major);
void init_idt(void);

extern void _page_fault_handler(vaddr_t addr, uint32_t errcode, unsigned long * frame);

#endif
