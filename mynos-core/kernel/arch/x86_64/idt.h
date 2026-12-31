/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* x86-64's interrupts: 16-byte gates; the stubs of entry.asm save every
   general register on the kernel stack (struct frame), call C, and go
   back with iretq. */

#ifndef __IDT_H__
#define __IDT_H__

#include "global.h"
#include "kutils.h"

/* what an entry into the kernel leaves on its stack, from rsp upwards */
struct frame {
  uint64_t r15, r14, r13, r12, r11, r10, r9, r8;
  uint64_t rbp, rdi, rsi, rdx, rcx, rbx, rax;
  uint64_t vector, error;
  uint64_t rip, cs, rflags, rsp, ss;           /* the processor's */
};

/* faults handed to the program (fault.c): the bytes under its stack pointer
   that are its own; there, the record in rdi; and a record's registers put
   back, of the flags what a program may set */
#define FRAME_RED_ZONE 128
/* the way back to a process looks for signals sent to the thread (entry.asm's
   trap_return: fault.c's fault_divert) */
#define ARCH_FAULT_DIVERT 1
/* the program's stack pointer at the call being served (lthreads.c, ipc.c:
   a wait's, for fault_handling); a thread's pointer (MYNOS_FAULTS_KILL) */
extern struct frame * current_frame;
#define arch_user_sp() (current_frame ? FRAME_SP(current_frame) : 0)
#define ARCH_THREAD_POINTER(t) ((t)->fs_base)
#define FRAME_SP(f) ((f)->rsp)
#define FRAME_PC(f) ((f)->rip)
#define FRAME_RESULT(f) ((f)->rax)
#define FRAME_USER_FLAGS 0x240DD5UL
static inline void arch_fault_enter(struct frame * f, uint64_t entry, uint64_t sp)
{
  f->rip = entry;
  f->rsp = f->rdi = sp;
  f->rflags &= ~0x500UL;                       /* DF, TF */
}
static inline void arch_fault_resume(struct frame * f, const struct frame * r)
{
  uint64_t cs = f->cs, ss = f->ss, flags = f->rflags;
  kmemcpy(f, r, sizeof *f);
  f->cs = cs;
  f->ss = ss;
  f->rflags = (flags & ~FRAME_USER_FLAGS) | (r->rflags & FRAME_USER_FLAGS);
}

/* a handler of an external interrupt, called from a stub NAME_TRAP that
   saves the registers (as the i386's TRAP_WRAPPER) */
#define TRAP_WRAPPER(NAME) \
  void NAME##_TRAP(); \
  __asm__ (".pushsection .text\n" \
   ".globl "#NAME"_TRAP\n" \
   #NAME"_TRAP:\n" \
   "   pushq $0\n" \
   "   pushq $0\n" \
   "   jmp interrupt_common_"#NAME"\n" \
   "interrupt_common_"#NAME":\n" \
   "   cld\n" \
   "   pushq %rax; pushq %rbx; pushq %rcx; pushq %rdx; pushq %rsi; pushq %rdi; pushq %rbp\n" \
   "   pushq %r8; pushq %r9; pushq %r10; pushq %r11; pushq %r12; pushq %r13; pushq %r14; pushq %r15\n" \
   "   testb $3, 144(%rsp)\n" \
   "   jz 1f\n" \
   "   swapgs\n" \
   "1: call kernel_enter\n" \
   "   call "#NAME"_handler\n" \
   "   jmp trap_return\n" \
   ".popsection\n")

void set_vector(void * handler, unsigned char interrupt, unsigned short control_major);
void init_idt(void);

extern void _page_fault_handler(vaddr_t addr, uint32_t errcode, unsigned long * frame);

#endif
