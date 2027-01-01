/*
  MyNOS
  Copyright (C) 2027
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * The processors' speed (mynos-sx86). An Intel processor from Skylake on
 * chooses its clock by itself (HWP, "Speed Shift"; Intel's manual, volume
 * 3, "Hardware-controlled performance states"), once a system turns it on
 * and says between which levels, and how much it cares for energy: until
 * then each stays as the firmware left it. Every processor of the PC: the
 * whole range, speed preferred (0). The preference in the middle (0x80,
 * Linux's balance_performance) took processor 0 of the ASUS TUF Dash F15
 * (i7-12650H) from 4.6 GHz, as its firmware left it, to 3.8.
 *
 * Each says its true clock as it starts, working for 10 ms: APERF counts
 * at the clock it has, MPERF at the TSC's. "nohwp" on the kernel's line:
 * measured, left as it is.
 *
 * How much turbo is left to those that work depends on how many cores are
 * awake, and one in HLT (C1) counts as awake: there 4.6 GHz with one, 4.4
 * with three, 4.1 with five or more. So a processor idle for longer than
 * a turn of its timer (10 ms) sleeps in C6 (MWAIT), where its core counts
 * no more; until then in HLT, which it leaves in 2 us and not in 170.
 * Processor 0, the devices' interrupts and the clock, never does.
 * "nodeep" on the kernel's line: HLT only.
 */

#include "global.h"
#include "arch.h"
#include "clock.h"
#include "video.h"
#include "process.h"
#include "kstat.h"
#include "speed.h"

#define MPERF 0xE7
#define APERF 0xE8
#define PM_ENABLE        0x770
#define HWP_CAPABILITIES 0x771
#define HWP_REQUEST      0x774

#define TURBO_RATIO_LIMIT 0x1AD

int x86_option_nohwp, x86_option_nodeep, x86_option_clocklog;
static int deep;                       /* C6 by MWAIT: there, and wanted */

static struct { uint32_t left, full, levels, kind; } speed[MAXCPUS];

static uint64_t rdmsr(uint32_t msr)
{
  uint32_t lo, hi;
  __asm__ volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
  return (uint64_t)hi << 32 | lo;
}

static void wrmsr(uint32_t msr, uint64_t v)
{
  __asm__ volatile ("wrmsr" : : "c"(msr), "a"((uint32_t)v), "d"((uint32_t)(v >> 32)));
}

static void cpuid(uint32_t leaf, uint32_t * a, uint32_t * b, uint32_t * c, uint32_t * d)
{
  __asm__ volatile ("cpuid" : "=a"(*a), "=b"(*b), "=c"(*c), "=d"(*d) : "0"(leaf), "2"(0));
}

/* this processor busy for [ms] */
static void busy(int ms)
{
  uint64_t end = clock_tsc() + clock_tsc_hz / 1000 * ms;
  while (clock_tsc() < end) ;
}

/* its clock in MHz, working for 10 ms (APERF, MPERF there, the TSC's speed known) */
static uint32_t measure(void)
{
  uint64_t a, m;
  unsigned long flags = arch_irq_save();
  a = rdmsr(APERF); m = rdmsr(MPERF);
  busy(10);
  a = rdmsr(APERF) - a; m = rdmsr(MPERF) - m;
  arch_irq_restore(flags);
  return m ? (uint32_t)(a * (clock_tsc_hz / 1000000) / m) : 0;
}

/* MONITOR and MWAIT, C6's hint (0x20, by its number of sub-states), and an
   APIC timer that goes on there (CPUID 6, EAX 2) */
static int c6_there(void)
{
  uint32_t a, b, c, d;
  cpuid(6, &a, &b, &c, &d);
  if (!(a & 4)) return 0;
  cpuid(1, &a, &b, &c, &d);
  if (!(c & 8)) return 0;
  cpuid(5, &a, &b, &c, &d);
  return (c & 1) && (d >> 12 & 15);
}

void x86_speed_init(int n)
{
  uint32_t a, b, c, d, max, can;
  uint64_t caps, range;
  cpuid(0, &max, &b, &c, &d);
  if (max < 6) return;
  if (n == 0) deep = !x86_option_nodeep && c6_there();
  if (max >= 0x1A) { cpuid(0x1A, &a, &b, &c, &d); speed[n].kind = a >> 24; }
  cpuid(6, &a, &b, &c, &d);            /* EAX 7: HWP, 10: its preference; ECX 0: APERF, MPERF */
  can = (c & 1) && clock_tsc_hz;
  if (can) speed[n].left = measure();
  if (!(a & 1 << 7) || x86_option_nohwp) return;
  wrmsr(PM_ENABLE, 1);                 /* (until the next reset) */
  caps = rdmsr(HWP_CAPABILITIES);      /* highest 7:0, lowest 31:24 */
  speed[n].levels = caps & 0xFF;
  range = (caps >> 24 & 0xFF) | (caps & 0xFF) << 8;
  wrmsr(HWP_REQUEST, range);
  if (can) { busy(20); speed[n].full = measure(); }
}

void x86_speed_say(int n)
{
  if (!speed[n].left) return;
  printk(speed[n].kind == 0x20 ? ", an E-core: " : speed[n].kind == 0x40 ? ", a P-core: " : ": ");
  print_uint(speed[n].left); printk(" MHz as the firmware left it");
  if (!speed[n].levels) return;
  printk("; HWP, level "); print_uint(speed[n].levels);
  printk(" at most: ");
  print_uint(speed[n].full);
}

/* the turbo's levels by how many cores are awake (the trial) */
void x86_speed_turbo(void)
{
  uint64_t r;
  int i;
  if (speed[0].levels) {
    r = rdmsr(TURBO_RATIO_LIMIT);
    printk("Turbo, by the cores awake:");
    for (i = 0; i < 8; i++, r >>= 8) { printk(" "); print_uint(r & 0xFF); }
    printk("\n");
  }
  printk(deep ? "Idle processors: C6\n" : "Idle processors: HLT\n");
}

/* processor n's idle loop, one turn: interrupts on, the next one waited
   for (sti's effect begins after the instruction that follows it: none is
   lost between the two). Deep once a whole wait brought it no thread. */
void x86_idle(int n)
{
  static uint64_t watched[8] __attribute__((aligned(64)));   /* (nobody writes it) */
  static uint64_t was[MAXCPUS];
  uint64_t now = n < KSTAT_CPUS ? kstat.cpu[n].to_idle : 0;
  if (!deep || now != was[n]) {
    was[n] = now;
    __asm__ volatile ("sti; hlt; cli");
    return;
  }
  __asm__ volatile ("monitor" : : "a"(watched), "c"(0), "d"(0));
  __asm__ volatile ("sti; mwait; cli" : : "a"(0x20), "c"(0));
}

/* "clocklog": every 5 s, the clock of a processor that worked for more
   than a tenth of them (at its timer's interrupt; the trial) */
void x86_speed_tick(int n)
{
  static struct { uint64_t a, m, t; uint32_t n; } last[MAXCPUS];
  uint64_t a, m, t;
  if (!x86_option_clocklog || !speed[n].left || ++last[n].n % 500) return;
  a = rdmsr(APERF); m = rdmsr(MPERF); t = clock_tsc();
  if (last[n].t && (m - last[n].m) * 10 > t - last[n].t) {
    printk("clock: processor "); print_uint(n); printk(": ");
    print_uint((uint32_t)((a - last[n].a) * (clock_tsc_hz / 1000000) / (m - last[n].m)));
    printk(" MHz, awake ");
    print_uint((uint32_t)((m - last[n].m) * 100 / (t - last[n].t))); printk("%\n");
  }
  last[n].a = a; last[n].m = m; last[n].t = t;
}
