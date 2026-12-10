/*
 * MyNOS on x86-64: the clocks where the PIT does not count (mynos-gx3x.1).
 *
 * Everything about time was measured by the 8254 (the PIT): the delay
 * loop by its interrupts, the TSC's speed by its channel 2 (pcclock.h),
 * processor 0's tick its interrupt, the other processors' local APIC
 * timers by the delay loop. On some PCs it does not count at all: the
 * firmware gates its clock to save power (Intel's Gemini Lake, the BMAX
 * Y11's: the boot stopped at "Calibrating delay loop"). Here, before the
 * delay loop's calibration: whether it counts (channel 2, read twice a
 * millisecond apart); the TSC's speed, by the HPET (ACPI's table: its
 * counter's period is exact), else by the ACPI PM timer (FADT's port,
 * 3.579545 MHz), else as the processor says it (CPUID 0x15:
 * the crystal and the ratio, Gemini Lake's crystal 19.2 MHz; 0x16: the
 * base speed). Where the PIT does not count, delay.c calibrates by the TSC,
 * pcclock.h takes its speed from here, and processor 0's tick comes from
 * its local APIC (smp.c), on the PIT's vector. Where it counts, nothing
 * changes. "nopit" on the kernel's command line takes it for one that
 * does not (QEMU: this way tried).
 */

#include "global.h"
#include "paging.h"
#include "io.h"
#include "video.h"
#include "kutils.h"
#include "clock.h"

int clock_pit_dead;
uint64_t clock_tsc_hz;

static void cpuid(uint32_t leaf, uint32_t * a, uint32_t * b, uint32_t * c, uint32_t * d)
{
  __asm__ volatile ("cpuid" : "=a"(*a), "=b"(*b), "=c"(*c), "=d"(*d) : "0"(leaf), "2"(0));
}

/* channel 2's count, latched */
static uint32_t channel2(void)
{
  uint32_t v;
  outportb(0x43, 0x80);
  v = inportb(0x42);
  v |= (uint32_t)inportb(0x42) << 8;
  return v;
}

/* the PIT counts: channel 2 (the speaker's, silent) started, read twice
   some millions of cycles apart (a millisecond or more) */
static int pit_counts(void)
{
  uint32_t port = inportb(0x61), c0, c1;
  uint64_t t0;
  outportb(0x61, (port & ~2u) | 1);         /* channel 2 counts, the speaker off */
  outportb(0x43, 0xB0);                     /* mode 0: it counts down */
  outportb(0x42, 0xFF);
  outportb(0x42, 0xFF);
  c0 = channel2();
  t0 = clock_tsc();
  while (clock_tsc() - t0 < 4000000) ;
  c1 = channel2();
  outportb(0x61, port);
  return c0 != c1;
}

/* the TSC's speed by the HPET: 0 if there is none */
static uint64_t by_hpet(void)
{
  const uint8_t * t = acpi_table("HPET");
  volatile uint64_t * h;
  uint64_t base, period, ticks, c0, c1, t0, t1, ns;
  if (!t) return 0;
  base = *(const uint64_t *)(t + 44);       /* its address (a GAS: 40..51) */
  if (!base || base >= (4ULL << 30)) return 0;
  h = PHYS_TO_VIRT(base);
  period = h[0] >> 32;                      /* femtoseconds a tick */
  if (period == 0 || period > 100000000) return 0;
  h[2] |= 1;                                /* the main counter on */
  ticks = 10000000000000ULL / period;       /* 10 ms */
  c0 = h[30];
  t0 = clock_tsc();
  do c1 = h[30]; while (c1 - c0 < ticks && c1 >= c0);
  t1 = clock_tsc();
  if (c1 < c0) return 0;
  /* the time in ns: (c1 - c0) * period fs, 1e13 at most (no overflow) */
  ns = (c1 - c0) * period / 1000000;
  return ns ? (t1 - t0) * 1000000000ULL / ns : 0;
}

/* the ACPI PM timer's count (its port, FADT's PM_TMR_BLK) */
static uint32_t pm_read(uint16_t port)
{
  uint32_t v;
  __asm__ volatile ("inl %1, %0" : "=a"(v) : "Nd"(port));
  return v;
}

/* the TSC's speed by the ACPI PM timer (3.579545 MHz, on every ACPI PC):
   0 if there is none */
static uint64_t by_pm_timer(void)
{
  const uint8_t * f = acpi_table("FACP");
  uint32_t port, mask, c0, c1, gone = 0;
  uint64_t t0, t1;
  if (!f) return 0;
  port = *(const uint32_t *)(f + 76);       /* PM_TMR_BLK */
  if (!port || port > 0xFFFF) return 0;
  mask = (*(const uint32_t *)(f + 112) & (1 << 8)) ? 0xFFFFFFFF : 0xFFFFFF;   /* TMR_VAL_EXT */
  c0 = pm_read(port) & mask;
  t0 = clock_tsc();
  while (gone < 35795) {                    /* 10 ms */
    c1 = pm_read(port) & mask;
    gone = (c1 - c0) & mask;
    if (clock_tsc() - t0 > 1000000000ULL) return 0;   /* (it does not count) */
  }
  t1 = clock_tsc();
  return (t1 - t0) * 3579545ULL / gone;
}

/* the TSC's speed as the processor says it: 0 if it does not */
static uint64_t by_cpuid(void)
{
  uint32_t a, b, c, d, max, family, model;
  cpuid(0, &max, &b, &c, &d);
  if (max >= 0x15) {
    cpuid(0x15, &a, &b, &c, &d);            /* a: denominator, b: numerator, c: crystal */
    if (a && b) {
      if (!c) {
        cpuid(1, &a, &b, &c, &d);
        family = (a >> 8) & 0xF;
        model = ((a >> 4) & 0xF) | ((a >> 12) & 0xF0);
        cpuid(0x15, &a, &b, &c, &d);
        if (family == 6 && (model == 0x5C || model == 0x7A)) c = 19200000;   /* Apollo, Gemini Lake */
      }
      if (c) return (uint64_t)c * b / a;
    }
  }
  if (max >= 0x16) {
    cpuid(0x16, &a, &b, &c, &d);            /* a: the base speed, MHz */
    if (a) return (uint64_t)a * 1000000;
  }
  return 0;
}

/* the TSC's speed without the PIT, said; why: the message's start */
static void without_pit(const char * why)
{
  const char * how = "";
  clock_pit_dead = 1;
  if ((clock_tsc_hz = by_hpet())) how = "HPET";
  else if ((clock_tsc_hz = by_pm_timer())) how = "ACPI PM timer";
  else if ((clock_tsc_hz = by_cpuid())) how = "CPUID";
  printk((char *)why);
  printk(": the TSC at ");
  print_uint((uint32_t)(clock_tsc_hz / 1000000));
  printk(" MHz (");
  printk((char *)how);
  printk("), the local APIC's timer ");
  if (!clock_tsc_hz) KPANIC("no clock to measure time by: no PIT, HPET, ACPI PM timer or CPUID's speed");
}

void clock_init(void)
{
  static int done;
  if (done) return;
  done = 1;
  if (x86_option_nopit) without_pit("PIT not used (nopit)");
  else if (!pit_counts()) without_pit("PIT not counting");
}

/* the PIT counts, but its interrupt did not come (delay.c) */
void clock_pit_no_interrupt(void)
{
  without_pit("no interrupt from the PIT");
}
