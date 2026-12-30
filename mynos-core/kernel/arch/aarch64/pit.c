/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The clock's tick on AArch64: the generic timer's virtual timer, at
   PIT_FREQ (1000 Hz) as the PIT on the PC; pit_handler as x86-64's.

   The time is the timer's counter (CNTVCT), not the number of its
   interrupts (mynos-rver): an interrupt taken late (the kernel runs with
   interrupts masked, and waits for the big lock) counts every tick gone
   by meanwhile; one taken twice counts none the second time. A Pi 400
   that counted interrupts lost a quarter of the time while a page loaded;
   a Pi 4 gained a tenth under another load: the GIC was told of the
   interrupt's end before the timer was armed again, its line still up,
   and gave it again (timer_rearm comes first now: idt.c). */

#include "pit.h"
#include "pic.h"
#include "random.h"
#include "video.h"
#include "kutils.h"
#include "sched.h"
#include "process.h"

static uint64_t tick_counts;            /* the counter's counts in a tick */

static uint64_t counter(void)
{
  uint64_t t;
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(t));
  return t;
}

/* this processor's timer: an interrupt when the counter reaches [at] (at
   once if it has already) */
static void timer_at(uint64_t at)
{
  __asm__ volatile ("msr cntv_cval_el0, %0; msr cntv_ctl_el0, %1; isb"
                    : : "r"(at), "r"(1UL));
}

/* the whole periods gone by since [*last], a moment of the counter, which
   moves on by as many (what is left over is not lost: it counts in the
   next); the timer set for the end of the next one */
static uint32_t periods(uint64_t * last, uint64_t period)
{
  uint64_t gone = counter() - *last, n = gone < period ? 0 : gone / period;
  *last += n * period;
  timer_at(*last + period);
  return (uint32_t)n;
}

static uint64_t last_tick;              /* when timerTicks last moved */

void init_pit(int freq, unsigned char channel)
{
  uint64_t f;
  (void)channel;
  __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(f));
  tick_counts = f / freq;
  /* programs may read the virtual counter (CNTVCT_EL0, as x86's rdtsc:
     tests/bench), not the timers */
  __asm__ volatile ("msr cntkctl_el1, %0" : : "r"(1UL << 1));
  last_tick = counter();
  timer_at(last_tick + tick_counts);
  gic_enable(GIC_TIMER);
}

/* main.c sets it as the PIT's vector: the GIC's dispatch (idt.c) calls
   pit_handler itself */
void pit_ISR() { }

uint32_t timerTicks = 0;

/* the counter's counts in a tick (the processor says its rate) */
uint32_t timer_cycles(void) {
  return (uint32_t)tick_counts;
}

/* the ticks now: timerTicks, and those gone by that processor 0 has not
   counted yet (it waits to enter the kernel). Never less than before */
uint32_t timer_now(void) {
  static uint32_t latest;
  uint32_t t = timerTicks + (uint32_t)((counter() - last_tick) / tick_counts);
  if ((int32_t)(t - latest) > 0) latest = t;
  return latest;
}

/* the other processors' timers (smp.c): a time slice, 10 ms, as
   x86-64's LAPIC timers: the CPU time of the process found running, a
   new round. Processor 0's timer keeps the time (pit_handler) */
static uint64_t last_slice[MAXCPUS];   /* each one's, by its counter */

void ap_timer_start(void)
{
  /* programs may read the virtual counter here too (init_pit's) */
  __asm__ volatile ("msr cntkctl_el1, %0" : : "r"(1UL << 1));
  last_slice[arch_cpu()->id] = counter();
  timer_at(last_slice[arch_cpu()->id] + tick_counts * SCHED_TICKS);
}

/* this processor's timer, at its interrupt, before the GIC is told of its
   end: set for the next; the ticks gone by (processor 0) or the slices */
uint32_t timer_rearm(void)
{
  uint32_t id = arch_cpu()->id;
  return id == 0 ? periods(&last_tick, tick_counts)
                 : periods(&last_slice[id], tick_counts * SCHED_TICKS);
}

void ap_timer_handler(uint32_t n)
{
  if (n == 0) return;                   /* none yet */
  if (processTable[currProcess])
    processTable[currProcess]->cpuTicks += n * SCHED_TICKS;
  if (currThread) currThread->cpuTicks += n * SCHED_TICKS;   /* and its thread's */
  sched();
}

void pit_handler(uint32_t n) {
  static uint32_t round;                /* the last one, in SCHED_TICKS */
  int new_round;
  if (n == 0) return;                   /* none yet */
  timerTicks += n;
  if (processTable[currProcess])
    processTable[currProcess]->cpuTicks += n;
  if (currThread) currThread->cpuTicks += n;   /* and its thread's */
  random_event(0);
  /* (a round's first tick may be jumped over) */
  new_round = timerTicks / SCHED_TICKS != round;
  round = timerTicks / SCHED_TICKS;
  /* the boot's ticks, before the first thread: nothing to schedule (this
     read NULL's page, mapped while the kernel's gigabyte was the bottom of
     the address space: doc/decisions/higher-half.md) */
  if (!currThread) return;
  if (new_round || currThread->pid == 0 || timerQueueDue() || sched_tick_wakee())
    sched();
}
