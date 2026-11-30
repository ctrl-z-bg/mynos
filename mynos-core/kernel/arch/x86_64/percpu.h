/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The processor running this code (process.h's struct cpu), on x86-64:
   in the kernel GS's base is its struct cpu, whose first field points to
   itself; in a process GS's base is the process's (0), and swapgs, at
   every way in from a process and out to one (entry.asm, idt.h, pit.c),
   exchanges the two (doc/decisions/smp.md). */

#ifndef __PERCPU_H__
#define __PERCPU_H__

static inline struct cpu * arch_cpu(void)
{
  struct cpu * c;
  __asm__ volatile ("movq %%gs:0, %0" : "=r"(c));
  return c;
}

/* the boot processor's GS, first thing in mynos_main (gdt.c) */
void arch_cpu_boot(void);
/* the other processors started, before the first process (smp.c) */
void arch_smp_start(void);
/* the big lock (smp.c); the boot's work after arch_smp_start under it */
void kernel_enter(void);
void kernel_exit(void);
static inline void arch_boot_lock(void) { kernel_enter(); }
static inline void arch_boot_unlock(void) { kernel_exit(); }
/* a thread became ready: an idle processor woken to run it */
void arch_smp_kick(void);
/* a process ended: the processors running its threads leave them */
void arch_smp_kick_process(pid_t pid);
/* processor i to schedule again (an IPI) */
void arch_smp_kick_cpu(uint32_t i);
/* this processor's thread is of a process ended meanwhile (by another
   processor, while this one waited for the big lock): it leaves it */
void smp_leave_if_dead(void);

#endif
