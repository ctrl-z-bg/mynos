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
#include "pcclock.h"
#include "clock.h"

void init_pit(int freq, unsigned char channel) {
  unsigned int temp;

  /* (the kernel's tick, not the delay loop's measure) */
  if (freq == PIT_FREQ) pcclock_init();
  /* a PIT that does not count (clock.c): the tick from processor 0's
     local APIC instead, on the same vector */
  if (freq == PIT_FREQ && channel == 0 && clock_pit_dead && clock_tsc_hz) {
    x86_lapic_tick_start(PIT_FREQ, clock_tsc_hz);
    return;
  }
  temp = PIT_INPUT_Hz/freq;
  outportb(PIT_CONTROL_WORD, (channel*0x40) + PIT_CW_RW_BOTH + PIT_CW_MODE3);
  outportb((0x40+channel), (unsigned char)temp);
  outportb((0x40+channel), (unsigned char)(temp>>8));
  //outportb(0x40, 0x9c);     /* 1193182 / 100  (low word). */
  //outportb(0x40, 0x2e);     /* 1193182 / 100  (high word). */
}

/* we can't use ISR_WRAPPER(pit) because it send EOI to pic, but we have to
   do it inside pit_handler, so we write a special (minimal) pit_ISR.
   An interrupt without a tick leaves at once, the big lock not waited for:
   KVM makes up for those this processor took late, many together, and a
   wait for each kept the thread it ran from running (mynos-rver) */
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
	 "1: movq %rsp, %rdi\n"
	 "   call pit_due\n"
	 "   testl %eax, %eax\n"
	 "   jz trap_restore\n"
	 "   call kernel_enter\n"
	 "   call pit_handler\n"
	 "   jmp trap_return\n"
	 ".popsection\n");


/* (without the lock: only processor 0's interrupt reads and moves tsc_last) */
void prof_sample(uint64_t rip, uint64_t cs, int src);
int pit_due(struct frame * f) {
  prof_sample(f->rip, f->cs, 0);
  if (pcclock_due()) return 1;
  x86_tick_eoi();
  return 0;
}

uint32_t timerTicks = 0;

/* the ticks now: timerTicks, and those gone by that processor 0 has not
   counted yet (it waits to enter the kernel). Never less than before */
uint32_t timer_now(void) {
  static uint32_t latest;
  uint32_t t = timerTicks + pcclock_ahead();
  if ((int32_t)(t - latest) > 0) latest = t;
  return latest;
}

/* the cycle counter's counts in a tick, measured at boot; 0: not known */
uint32_t timer_cycles(void) {
  return (uint32_t)tsc_tick;
}

void pit_handler() {
  static uint32_t round;                /* the last one, in SCHED_TICKS */
  uint32_t n = pcclock_ticks();         /* the time gone by, not one a tick */
  int new_round;
  if (n == 0) { x86_tick_eoi(); return; }
  timerTicks += n;
  /* the CPU time of the process this tick found running; slot 0's (the
     kernel's idle thread) is the idle time, which sysmonitor shows */
  if (processTable[currProcess])
    processTable[currProcess]->cpuTicks += n;
  if (currThread) currThread->cpuTicks += n;    /* and its thread's */
  random_event(0);

  x86_tick_eoi();
  /* no thread yet: a tick of the boot's, counted, nothing to schedule.
     The local APIC's tick (a PIT that does not count: the BMAX Y11's)
     comes from init_pit on, before the first process; sched() read
     currThread->pid through NULL, which page 0 hid until the kernel left
     the low half (mynos-m3mx.10): a kernel page fault at 0x28 at boot */
  if (!currThread) return;

  /* a new round every SCHED_TICKS; in between, only to wake a thread
     whose sleep is over, or when the idle thread runs (a round's first
     tick may be jumped over) */
  new_round = timerTicks / SCHED_TICKS != round;
  round = timerTicks / SCHED_TICKS;
  if (new_round || currThread->pid == 0 || timerQueueDue() || sched_tick_wakee())
    sched();
}
