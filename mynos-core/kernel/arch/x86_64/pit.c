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

#include "pit.h"
#include "random.h"
#include "idt.h"
#include "io.h"
#include "video.h"
#include "kutils.h"
#include "sched.h"
#include "process.h"

void init_pit(int freq, unsigned char channel) {
  unsigned int temp;

  temp = PIT_INPUT_Hz/freq;
  outportb(PIT_CONTROL_WORD, (channel*0x40) + PIT_CW_RW_BOTH + PIT_CW_MODE3);
  outportb((0x40+channel), (unsigned char)temp);
  outportb((0x40+channel), (unsigned char)(temp>>8));
  //outportb(0x40, 0x9c);     /* 1193182 / 100  (low word). */
  //outportb(0x40, 0x2e);     /* 1193182 / 100  (high word). */
}

/* we can't use ISR_WRAPPER(pit) because it send EOI to pic, but we have to
   do it inside pit_handler, so we write a special (minimal) pit_ISR */
void pit_ISR();
__asm__ (".pushsection .text\n"
	 ".globl pit_ISR\n"
	 "pit_ISR:\n"
	 "   pushq $0\n"
	 "   pushq $32\n"
	 "   cld\n"
	 "   pushq %rax; pushq %rbx; pushq %rcx; pushq %rdx; pushq %rsi; pushq %rdi; pushq %rbp\n"
	 "   pushq %r8; pushq %r9; pushq %r10; pushq %r11; pushq %r12; pushq %r13; pushq %r14; pushq %r15\n"
	 "   testb $3, 144(%rsp)\n"
	 "   jz 1f\n"
	 "   swapgs\n"
	 "1: call kernel_enter\n"
	 "   call pit_handler\n"
	 "   jmp trap_return\n"
	 ".popsection\n");


uint32_t timerTicks = 0;
void pit_handler() {
  timerTicks++;
  /* the CPU time of the process this tick found running; slot 0's (the
     kernel's idle thread) is the idle time, which sysmonitor shows */
  if (processTable[currProcess])
    processTable[currProcess]->cpuTicks++;
  if (currThread) currThread->cpuTicks++;      /* and its thread's */
  random_event(0);

  outportb(0x20, 0x20);

  /* a new round every SCHED_TICKS; in between, only to wake a thread
     whose sleep is over, or when the idle thread runs */
  if (timerTicks % SCHED_TICKS == 0 || currThread->pid == 0 || timerQueueDue() ||
      sched_tick_wakee())
    sched();
}
