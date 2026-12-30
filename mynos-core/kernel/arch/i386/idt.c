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

#include "pic.h"
#include "macro_gdt.h"
#include "gdt.h"
#include "idt.h"
#include "video.h"
#include "io.h"
#include "irq.h"

#include "process.h"
#include "sched.h"
#include "fault.h"

extern void int_null();

desc_table(IDT, 256)
{
};

struct {
    unsigned short limit __attribute__ ((packed));
    union DT_entry *idt __attribute__ ((packed));
} loadidt = {
(256 * sizeof(union DT_entry) - 1), IDT};

/* coprocessor not available */
TRAP_WRAPPER(int7);
void int7_handler() {
  __asm__ volatile ("clts");
}

extern void _page_fault_handler_TRAP();   /* see mem.c */
extern void _linux_syscalls_trap_TRAP();  /* see linux_syscalls.c */
extern void _mynos_syscalls_trap_TRAP();  /* see linux_syscalls.c */

/*
 * CPU exceptions: a stub for each leaves a struct frame (idt.h), as the page
 * fault's. One raised in user mode (cs & 3) is handed to the process, if it
 * asked for it (fault.c), or ends it, as a fatal signal would on Unix. An
 * exception in the kernel stops the system.
 */
#define EXCEPTION(N, ERROR) \
  void exception_##N##_TRAP(void); \
  __asm__ (".pushsection .text\n" \
   "exception_"#N"_TRAP: \n" \
   "   cld               \n" \
   ERROR \
   "   pushal            \n" \
   "   movl %esp, %eax   \n" \
   "   pushl %eax        \n" \
   "   pushl $"#N"       \n" \
   "   call exception    \n" \
   "   addl $8, %esp     \n" \
   "   popal             \n" \
   "   addl $4, %esp     \n" \
   "   jmp i386_return_user\n" \
   ".popsection\n")
#define NO_ERROR "   pushl $0          \n"
EXCEPTION(0, NO_ERROR);
EXCEPTION(1, NO_ERROR);
EXCEPTION(3, NO_ERROR);
EXCEPTION(4, NO_ERROR);
EXCEPTION(5, NO_ERROR);
EXCEPTION(6, NO_ERROR);
EXCEPTION(10, "");
EXCEPTION(11, "");
EXCEPTION(12, "");
EXCEPTION(13, "");
EXCEPTION(16, NO_ERROR);
EXCEPTION(19, NO_ERROR);

void init_idt() {
  int count = 0;

  for (count = 16; count < 256; count++)
    set_vector(int_null, count, D_PRESENT + D_INT);
  
  set_vector(exception_0_TRAP, 0, D_PRESENT + D_INT);
  set_vector(exception_1_TRAP, 1, D_PRESENT + D_INT);
  set_vector(_int2, 2, D_PRESENT + D_INT);
  set_vector(exception_3_TRAP, 3, D_PRESENT + D_INT + D_DPL3);
  set_vector(exception_4_TRAP, 4, D_PRESENT + D_INT);
  set_vector(exception_5_TRAP, 5, D_PRESENT + D_INT);
  set_vector(exception_6_TRAP, 6, D_PRESENT + D_INT);
  set_vector(int7_TRAP, 7, D_PRESENT + D_INT);
  set_vector(_int8, 8, D_PRESENT + D_INT);
  set_vector(_int9, 9, D_PRESENT + D_INT);
  set_vector(exception_10_TRAP, 10, D_PRESENT + D_INT);
  set_vector(exception_11_TRAP, 11, D_PRESENT + D_INT);  /* until 2026-12: none, so a
                                       #NP became a double fault (mynos-sz9z) */
  set_vector(exception_12_TRAP, 12, D_PRESENT + D_INT);
  set_vector(exception_13_TRAP, 13, D_PRESENT + D_INT);
  set_vector(_page_fault_handler_TRAP, 14, D_PRESENT + D_INT);
  set_vector(_int15, 15, D_PRESENT + D_INT);
  set_vector(exception_16_TRAP, 16, D_PRESENT + D_INT);
  /* the SSE exceptions, which fpu_init enables (CR4.OSXMMEXCPT): until
     2026-12 vector 19 was int_null's iret, and the faulting instruction
     ran again for ever (mynos-sz9z) */
  set_vector(exception_19_TRAP, 19, D_PRESENT + D_INT);

  set_vector(_linux_syscalls_trap_TRAP, 0x80, D_PRESENT + D_INT + D_DPL3);

  set_vector(_mynos_syscalls_trap_TRAP, 0x90, D_PRESENT + D_INT + D_DPL3);

  /* this is for the external driver */
  __OS_initExternalIRQs();

  asm("lidt (%0)                 \n"	/* Load the IDT                */
      "pushfl                    \n"	/* Clear the NT flag           */
      "andl $0xffffbfff,(%%esp)  \n" "popfl                     \n":
      :	"r"((char *) &loadidt)
      );
  asm("sti");
}

void set_vector(void *handler, unsigned char interrupt,
		unsigned short control_major) {
  unsigned short codesegment = GDT_OS_CODE_SEL;
  asm volatile ("movw %%cs,%0":"=g" (codesegment));
  
  IDT[interrupt].gate.offset_low =
    (unsigned short) (((unsigned long) handler) & 0xffff);
  IDT[interrupt].gate.selector = codesegment;
  IDT[interrupt].gate.access = control_major;
  IDT[interrupt].gate.offset_high =
    (unsigned short) (((unsigned long) handler) >> 16);
}

asm(".pushsection .text\n" ".globl int_null        \n" 
    "int_null:              \n" 
    "   iret                \n"	/* Exit interrupt                   */
    ".popsection\n");

__attribute__((used)) void exception(uint32_t n, struct frame * f) {
  static const char * const names[20] = {
    "int0: Divide Error", "int1: Debug exception", 0, "int3: Breakpoint", "int4: Overflow",
    "int5: Bounds check", "int6: Invalid opcode", 0, 0, 0, "int10: Invalid TSS",
    "int11: Segment not present", "int12: Stack exception", "int13: General Protection", 0, 0,
    "int16: Coprocessor error", 0, 0, "int19: SIMD floating-point exception"
  };
  if ((f->cs & 3) == 3) {
    if (fault_hand(f, n == 0 || n == 16 || n == 19 ? FAULT_ARITHMETIC : n == 1 || n == 3 ? FAULT_TRAP :
                   n == 6 ? FAULT_INSTRUCTION : FAULT_PROTECTION, n, f->error, 0)) return;
    printk("process ");
    print_ulong(CURRPID);
    printk(" killed: ");
    printk((char *)names[n]);
    printk(" at ");
    print_ulong_hex(f->eip);
    print_char('\n');
    killProcess(SIGNAL_STATUS(SIGSEGV));
    sched();         /* switches to another process, never returns */
  }
  kernel_on_screen = 1;
  printk((char *)names[n]);
  printk(" in the kernel at ");
  print_ulong_hex(f->eip);
  printk(" (process ");
  print_ulong(CURRPID);
  printk(")\n");
  while (1);
}

void _int2() {
  printk("int2: unknown error\n");
  while (1);
}

void _int8() {
  printk("int8: Double fault\n");
  while (1);
}

void _int9() {
  printk("int9: Coprocessor Segment overrun\n");
  while (1);
}

void _int15() {
  printk("in15: Unknown error\n");
  while (1);
}

/* native 51 (entry.c): its arguments in ebx, ecx and edx, as the others' */
__attribute__((used)) void i386_faults(struct frame * f) {
  f->eax = fault_call(f, f->ebx, f->ecx, f->edx);
}
