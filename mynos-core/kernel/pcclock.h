/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The PC's time (mynos-rver), for the pit.c of the i386 and x86-64: the
   ticks gone by at the PIT's interrupt, by the processor's cycle counter
   (TSC), not one for each interrupt. The PIT's line is up once however
   many periods go by while the kernel runs with interrupts masked, or
   waits for the big lock: the ticks after the first were lost (40% of the
   time on four emulated processors mapping memory).

   The TSC counts time where the processor says so (invariant: at one
   speed whatever the processor's own) or in a virtual machine (QEMU with
   KVM or without: the host's). Elsewhere, or if its speed could not be
   measured, each interrupt is a tick, as before. Its speed: the cycles in
   45 ms of the PIT's channel 2 (the speaker's, silent), measured at boot
   until two measures agree within 1/5000.

   No 64-bit divisions: the i386 kernel does not link libgcc. */

#ifndef __PCCLOCK_H__
#define __PCCLOCK_H__

#include "global.h"
#include "io.h"
#include "pit.h"
#include "video.h"
#include "kutils.h"
#ifdef ARCH_CLOCK_WITHOUT_PIT
#include "clock.h"      /* (x86-64: a PIT that does not count) */
#endif

static uint64_t tsc_tick;               /* the cycles in a tick; 0: not used */
static uint64_t tsc_last;               /* when timerTicks last moved */

static uint64_t tsc_now(void) {
  uint32_t lo, hi;
  __asm__ volatile ("rdtsc" : "=a"(lo), "=d"(hi));
  return ((uint64_t)hi << 32) | lo;
}

static void pcclock_cpuid(uint32_t leaf, uint32_t * a, uint32_t * c, uint32_t * d) {
  uint32_t b;
  __asm__ volatile ("cpuid" : "=a"(*a), "=b"(b), "=c"(*c), "=d"(*d) : "0"(leaf), "2"(0));
}

/* the TSC is there, and counts time */
static int tsc_steady(void) {
  uint32_t a, c, d;
  pcclock_cpuid(1, &a, &c, &d);
  if (!(d & (1u << 4))) return 0;
  if (c & (1u << 31)) return 1;                 /* a virtual machine */
  pcclock_cpuid(0x80000000, &a, &c, &d);
  if (a < 0x80000007 || a > 0x8000FFFF) return 0;
  pcclock_cpuid(0x80000007, &a, &c, &d);
  return (d >> 8) & 1;                          /* invariant */
}

/* a * b / d: the quotient must fit 32 bits */
static uint32_t muldiv(uint32_t a, uint32_t b, uint32_t d) {
  __asm__ ("mull %1; divl %2" : "+a"(a) : "r"(b), "r"(d) : "edx", "cc");
  return a;
}

/* channel 2's count, and the TSC when it was read: of eight readings, the
   one that took the least (no interrupt, no other machine in between) */
static uint32_t channel2(uint64_t * when) {
  uint64_t t0, t1, best = ~0ULL;
  uint32_t i, v, count = 0;
  for (i = 0; i < 8; i++) {
    t0 = tsc_now();
    outportb(PIT_CONTROL_WORD, 0x80);           /* latched */
    t1 = tsc_now();
    v = inportb(0x42);
    v |= (uint32_t)inportb(0x42) << 8;
    if (t1 - t0 < best) {
      best = t1 - t0;
      count = v;
      *when = t0 + best / 2;
    }
  }
  return count;
}

/* the cycles in a tick, by 45 ms of channel 2; 0: not a good measure */
static uint32_t tsc_measure(void) {
  uint64_t t0, t1;
  uint32_t c0, c1;
  outportb(PIT_CONTROL_WORD, 0xB0);             /* channel 2, mode 0: it counts down */
  outportb(0x42, 0xFF);
  outportb(0x42, 0xFF);
  c0 = channel2(&t0);
  do {
    c1 = channel2(&t1);
    if (c1 > c0) return 0;                      /* past its end: held up */
  } while (c0 - c1 < PIT_INPUT_Hz / 1000 * 45);
  if ((t1 - t0) >> 32) return 0;
  return muldiv((uint32_t)(t1 - t0), PIT_INPUT_Hz, (c0 - c1) * PIT_FREQ);
}

/* before the PIT's first tick */
static void pcclock_init(void) {
  uint32_t i, a = 0, b, port;
  if (!tsc_steady()) return;
#ifdef ARCH_CLOCK_WITHOUT_PIT
  /* a PIT that does not count (x86-64's clock.c): the TSC's speed as
     measured there, by the HPET or said by the processor */
  if (clock_pit_dead) {
    if (clock_tsc_hz) {
      tsc_tick = clock_tsc_hz / PIT_FREQ;
      printk("(by the cycle counter, ");
      print_uint((uint32_t)(clock_tsc_hz / 1000000));
      printk(" MHz) ");
    }
    tsc_last = tsc_now();
    return;
  }
#endif
  port = inportb(0x61);
  outportb(0x61, (port & ~2u) | 1);             /* channel 2 counts, the speaker off */
  for (i = 0; i < 10 && !tsc_tick; i++) {
    b = tsc_measure();
    if (a && b && (a > b ? a - b : b - a) <= b / 5000) tsc_tick = (a + b) / 2;
    a = b;
  }
  outportb(0x61, port);
  if (tsc_tick) {
    printk("(by the cycle counter, ");
    print_uint(muldiv((uint32_t)tsc_tick, PIT_FREQ, 1000000));
    printk(" MHz) ");
  }
  tsc_last = tsc_now();
}

/* a tick has gone by, at least */
static inline int pcclock_due(void) {
  return !tsc_tick || tsc_now() - tsc_last >= tsc_tick;
}

/* the whole ticks gone by since timerTicks moved: processor 0 may be late
   to its interrupt (any processor, in the kernel: the TSCs run together
   where they count time) */
static inline uint32_t pcclock_ahead(void) {
  uint64_t gone;
  uint32_t n = 0;
  if (!tsc_tick) return 0;
  gone = tsc_now() - tsc_last;
  if (gone >> 63) return 0;
  for (; gone >= tsc_tick; gone -= tsc_tick) n++;
  return n;
}

/* at the PIT's interrupt: the whole ticks since the last time (what is
   left over counts in the next); none, if this interrupt comes early or is
   one QEMU makes up for */
static uint32_t pcclock_ticks(void) {
  uint64_t now, gone;
  uint32_t n = 0;
  if (!tsc_tick) return 1;
  now = tsc_now();
  gone = now - tsc_last;
  if (gone >> 63) {                             /* it went back: set to 0 */
    tsc_last = now;
    return 1;
  }
  while (gone >= tsc_tick) {
    gone -= tsc_tick;
    n++;
  }
  tsc_last = now - gone;
  return n;
}

#endif
