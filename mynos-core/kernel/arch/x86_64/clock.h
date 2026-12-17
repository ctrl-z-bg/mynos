/* MyNOS on x86-64: the clocks without the PIT (clock.c; mynos-gx3x.1) */
#ifndef X86_64_CLOCK_H
#define X86_64_CLOCK_H

#include "global.h"

extern int clock_pit_dead;        /* the PIT does not count */
extern uint64_t clock_tsc_hz;     /* the TSC's cycles in a second; 0: not known */

/* the PIT checked, the TSC's speed measured (once) */
void clock_init(void);
/* the PIT's interrupt did not come: the same way as without it */
void clock_pit_no_interrupt(void);

static inline uint64_t clock_tsc(void)
{
  uint32_t lo, hi;
  __asm__ volatile ("rdtsc" : "=a"(lo), "=d"(hi));
  return ((uint64_t)hi << 32) | lo;
}

/* smp.c: processor 0's tick from its local APIC; the tick's end */
void x86_lapic_tick_start(uint32_t hz, uint64_t tsc_hz);
void x86_tick_eoi(void);

/* smp.c: ACPI's table of a signature, or NULL */
const uint8_t * acpi_table(const char * sig);
/* ACPI's table number i (-1: the DSDT), or NULL */
const uint8_t * acpi_table_at(long i);
const uint8_t * acpi_rsdp(void);           /* the root pointer, NULL if none */

/* boot.c: "nopit" on the command line */
extern int x86_option_nopit;

#endif
