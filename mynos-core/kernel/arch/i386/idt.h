/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#ifndef __IDT_H__
#define __IDT_H__

#include "global.h"
#include "kutils.h"

#define ISR_WRAPPER(NAME) \
  void NAME##_ISR();\
  __asm__ (".pushsection .text\n" \
   ".globl "#NAME"_ISR     \n"\
   #NAME"_ISR:             \n"\
   "   cld                 \n"     /* the C code below needs DF = 0 */\
   "   pushal              \n"\
   "   call "#NAME"_handler\n"     /* call the ISR handler */\
   "   movb $0x20, %al     \n"     /* send the EOI to master PIC */\
   "   outb %al, $0x20     \n"\
   "   popal               \n"\
   "   jmp i386_return_user\n"\
".popsection\n")

#define TRAP_WRAPPER(NAME) \
  void NAME##_TRAP();\
  __asm__ (".pushsection .text\n" \
   ".globl "#NAME"_TRAP    \n"\
   #NAME"_TRAP:            \n"\
   "   cld                 \n"     /* the C code below needs DF = 0 */\
   "   pushal              \n"\
   "   call "#NAME"_handler\n"     /* call the TRAP handler */\
   "   popal               \n"\
   "   jmp i386_return_user\n"\
".popsection\n");

void set_vector(void *handler, unsigned char interrupt, unsigned short control_major);

/* what an exception leaves on the thread's kernel stack, and the call that
   puts a program's registers back (entry.c) */
struct frame {
  uint32_t edi, esi, ebp, esp0, ebx, edx, ecx, eax;     /* pushal's */
  uint32_t error;
  uint32_t eip, cs, eflags, esp, ss;                    /* the processor's */
};

/* faults handed to the program (fault.c): there, the record in eax; and a
   record's registers put back, of the flags what a program may set */
#define FRAME_RED_ZONE 0
/* every way back to a process looks for signals sent to the thread (entry.c's
   i386_return_user: fault.c's fault_divert, mynos-m3mx.12); the program's
   stack pointer as the call came in (entry.c, tss.h's userSp); a thread's
   pointer, its TLS segment's base (MYNOS_FAULTS_KILL) */
#define ARCH_FAULT_DIVERT 1
#define arch_user_sp() (currThread->userSp)
#define ARCH_THREAD_POINTER(t) ((t)->tls_base)
#define FRAME_SP(f) ((f)->esp)
#define FRAME_PC(f) ((f)->eip)
#define FRAME_RESULT(f) ((f)->eax)
#define FRAME_USER_FLAGS 0x240DD5
static inline void arch_fault_enter(struct frame * f, uint32_t entry, uint32_t sp)
{
  f->eip = entry;
  f->esp = f->eax = sp;
  f->eflags &= ~0x500;                         /* DF, TF */
}
static inline void arch_fault_resume(struct frame * f, const struct frame * r)
{
  uint32_t cs = f->cs, ss = f->ss, flags = f->eflags;
  kmemcpy(f, r, sizeof *f);
  f->cs = cs;
  f->ss = ss;
  f->eflags = (flags & ~FRAME_USER_FLAGS) | (r->eflags & FRAME_USER_FLAGS);
}
void init_idt();

void int_null();

void _int2();
void _int7();
void _int8();
void _int9();
void _int14(uint32_t addr, uint32_t errcode);
extern void _page_fault_handler(vaddr_t addr, uint32_t errcode, unsigned long * frame);
void _int15();

#endif
