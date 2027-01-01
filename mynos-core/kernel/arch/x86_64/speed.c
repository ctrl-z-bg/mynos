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
 * and says between which levels: until then it stays as the firmware left
 * it. Every processor of the PC: the whole range, its preference in the
 * middle between speed and energy (0x80, as Linux's balance_performance).
 *
 * The true speed is measured while processor 0 works for 10 ms: APERF
 * counts at the clock it has, MPERF at the TSC's. Said at boot three
 * times: as the firmware left it; with HWP; with the other processors
 * started and idle (how deep they sleep decides how much turbo is left).
 *
 * "deepidle" on the kernel's line: an idle processor waits in MWAIT's C6,
 * not in HLT (C1). A trial: C6 takes longer to wake from.
 */

#include "global.h"
#include "arch.h"
#include "clock.h"
#include "video.h"
#include "delay.h"
#include "speed.h"

#define MPERF 0xE7
#define APERF 0xE8
#define PM_ENABLE        0x770
#define HWP_CAPABILITIES 0x771
#define HWP_REQUEST      0x774

int x86_option_deepidle;
int x86_deep;                          /* MWAIT's C6 usable, and asked for */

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

/* CPUID 6's EAX (bit 2: the APIC's timer goes on in deep sleep; 7: HWP;
   10: its preference) and ECX (bit 0: APERF, MPERF); 0 without the leaf */
static uint32_t power(uint32_t * ecx)
{
  uint32_t a, b, c, d;
  *ecx = 0;
  cpuid(0, &a, &b, &c, &d);
  if (a < 6) return 0;
  cpuid(6, &a, &b, &c, &d);
  *ecx = c;
  return a;
}

/* this processor's clock in MHz while it works for 10 ms; 0: not known */
uint32_t x86_speed_mhz(void)
{
  uint32_t ecx;
  uint64_t a, m, end;
  unsigned long flags;
  power(&ecx);
  if (!(ecx & 1) || !clock_tsc_hz) return 0;
  flags = arch_irq_save();
  a = rdmsr(APERF); m = rdmsr(MPERF);
  for (end = clock_tsc() + clock_tsc_hz / 100; clock_tsc() < end; ) ;
  a = rdmsr(APERF) - a; m = rdmsr(MPERF) - m;
  arch_irq_restore(flags);
  return m ? (uint32_t)(a * (clock_tsc_hz / 1000000) / m) : 0;
}

void x86_speed_say(const char * when, uint32_t mhz)
{
  if (!mhz) return;
  printk("Processor 0's clock, ");
  printk((char *)when);
  printk(": ");
  print_uint(mhz);
  printk(" MHz\n");
}

void x86_speed_init(int first)
{
  uint32_t ecx, eax = power(&ecx), a, b, c, d;
  uint64_t caps;
  if (first) {
    x86_speed_say("as the firmware left it", x86_speed_mhz());
    cpuid(0, &a, &b, &c, &d);
    if (x86_option_deepidle && a >= 5 && (eax & 4)) {
      cpuid(1, &a, &b, &c, &d);
      if (c & 8) {                     /* MONITOR, MWAIT; then C6's hint, 0x20, by its sub-states */
        cpuid(5, &a, &b, &c, &d);
        x86_deep = (c & 1) && (d >> 12 & 15);
      }
      printk(x86_deep ? "deepidle: an idle processor waits in C6\n" : "deepidle: no C6 by MWAIT here\n");
    }
  }
  if (!(eax & 1 << 7)) return;
  wrmsr(PM_ENABLE, 1);                 /* (until the next reset) */
  caps = rdmsr(HWP_CAPABILITIES);      /* highest 7:0, lowest 31:24 */
  wrmsr(HWP_REQUEST, (caps >> 24 & 0xFF) | (caps & 0xFF) << 8 | (eax & 1 << 10 ? 0x80ULL << 24 : 0));
  if (first) {
    printk("HWP on: levels ");
    print_uint(caps >> 24 & 0xFF); printk(" to "); print_uint(caps & 0xFF);
    printk(", before "); print_uint(caps >> 8 & 0xFF); printk(" guaranteed\n");
    delay(20);
    x86_speed_say("with HWP", x86_speed_mhz());
  }
}

/* the next interrupt waited for, interrupts on (sti's effect begins after
   the instruction that follows it: none is lost between the two) */
void x86_idle(void)
{
  static uint64_t watched[8] __attribute__((aligned(64)));   /* (nobody writes it) */
  if (!x86_deep) { __asm__ volatile ("sti; hlt"); return; }
  __asm__ volatile ("monitor" : : "a"(watched), "c"(0), "d"(0));
  __asm__ volatile ("sti; mwait" : : "a"(0x20), "c"(0));
}
