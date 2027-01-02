/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * The other processors (doc/decisions/smp.md): found in ACPI's MADT,
 * started with INIT and STARTUP through the local APIC, from the
 * trampoline of ap.asm copied below 1 MB; each prepares itself in
 * ap_main (GS, its TSS, the IDT, syscall, the FPU, its local APIC).
 */

#include "global.h"
#include "paging.h"
#include "process.h"
#include "gdt.h"
#include "video.h"
#include "kutils.h"
#include "mem/mem.h"
#include "delay.h"
#include "arch.h"
#include "layout.h"
#include "boot.h"
#include "io.h"
#include "pic.h"
#include "clock.h"
#include "idt.h"
#include "mem/dynalloc.h"
#include "kstat.h"
#include "speed.h"

extern paddr_t kernel_pml4;
extern void ipi_entry(void), lapic_timer_entry(void);
void set_vector(void * handler, unsigned char n, unsigned short control);
void sched(void);
void idt_load(void);
void arch_init_calls(void);
void fpu_init(void);
void arch_cpu_set(struct cpu * c);

/* ---- the local APIC ---- */

#define LAPIC_ID       0x020
#define LAPIC_TPR      0x080
#define LAPIC_EOI      0x0B0
#define LAPIC_SVR      0x0F0
#define LAPIC_ICR_LO   0x300
#define LAPIC_ICR_HI   0x310
#define LAPIC_TIMER    0x320
#define LAPIC_LINT0    0x350
#define LAPIC_LINT1    0x360
#define LAPIC_TIMER_INIT 0x380
#define LAPIC_TIMER_CUR  0x390
#define LAPIC_TIMER_DIV  0x3E0

#define VEC_IPI   0xF0                  /* a thread to run, a TLB to flush */
#define VEC_TIMER 0xF1                  /* the local APIC's timer */

static volatile uint32_t * lapic;

/* the local APIC's counts in 10 ms (a time slice, as the PIT's
   SCHED_TICKS), measured by processor 0 before starting the others */
static uint32_t lapic_10ms;

static uint32_t lapic_read(uint32_t r) { return lapic[r / 4]; }
static void lapic_write(uint32_t r, uint32_t v) { lapic[r / 4] = v; }

static uint64_t rdmsr(uint32_t msr)
{
  uint32_t lo, hi;
  __asm__ volatile ("rdmsr" : "=a"(lo), "=d"(hi) : "c"(msr));
  return ((uint64_t)hi << 32) | lo;
}

/* this processor's local APIC: on (its spurious vector 0xFF), nothing
   masked by priority */
static void lapic_enable(void)
{
  lapic_write(LAPIC_SVR, 0x100 | 0xFF);
  lapic_write(LAPIC_TPR, 0);
}

uint32_t lapic_id(void) { return lapic_read(LAPIC_ID) >> 24; }

/* an inter-processor interrupt: INIT, STARTUP, or a vector */
static void lapic_ipi(uint32_t apic, uint32_t low)
{
  lapic_write(LAPIC_ICR_HI, apic << 24);
  lapic_write(LAPIC_ICR_LO, low);
  while (lapic_read(LAPIC_ICR_LO) & (1 << 12)) ;   /* delivered */
}

static void lapic_eoi(void) { lapic_write(LAPIC_EOI, 0); }

/* ---- processor 0's tick from its local APIC, where the PIT does not
   count (clock.c: a PC whose firmware gates the 8254's clock, Gemini
   Lake's) ---- */

/* the end of the tick's interrupt (pit.c), the APIC's as well as the
   8259's: 1 if the APIC gives the tick */
static int lapic_ticks;
void x86_tick_eoi(void)
{
  outportb(0x20, 0x20);
  if (lapic_ticks) lapic_eoi();
}

/* processor 0's local APIC timer, periodic, hz a second on the PIT's
   vector (pit_ISR), measured against the TSC (tsc_hz, a second's cycles) */
void x86_lapic_tick_start(uint32_t hz, uint64_t tsc_hz)
{
  uint64_t t0;
  uint32_t counts;
  lapic = PHYS_TO_VIRT(rdmsr(0x1B) & 0xFFFFF000);
  lapic_enable();
  lapic_write(LAPIC_TIMER_DIV, 0x3);              /* divided by 16 */
  lapic_write(LAPIC_TIMER, 1 << 16);              /* masked, one shot */
  lapic_write(LAPIC_TIMER_INIT, 0xFFFFFFFF);
  t0 = clock_tsc();
  while (clock_tsc() - t0 < tsc_hz / 100) ;       /* 10 ms */
  counts = 0xFFFFFFFF - lapic_read(LAPIC_TIMER_CUR);
  lapic_10ms = counts;
  lapic_write(LAPIC_TIMER, (1 << 17) | M_VEC);    /* periodic, the PIT's vector */
  lapic_write(LAPIC_TIMER_INIT, counts / 10 * 1000 / hz);
  lapic_ticks = 1;
}

/* ---- the big kernel lock ----
   Taken at every way into the kernel (entry.asm, idt.h, pit.c), left at
   the way out (trap_return), unless nested (a fault inside a call): the
   kernel stays one at a time, as on one processor, and processes run in
   parallel. A processor waiting for it flushes its TLB when asked, so
   that the one holding it can wait for that (smp_tlb_shootdown). */

static volatile int big_lock;

/* (the request taken, then the TLB flushed: a request made meanwhile,
   for an entry changed after this flush began, stays set and is served
   by the next one; cleared after, it was lost, and its requester went on
   while this processor held the old entry: mynos-m1hr) */
static void flush_tlb(struct cpu * c)
{
  uint64_t cr3;
  __atomic_store_n(&c->flush, 0, __ATOMIC_SEQ_CST);
  __asm__ volatile ("movq %%cr3, %0; movq %0, %%cr3" : "=r"(cr3) : : "memory");
}

/* DEBUG (mynos-1ryo, not to merge): how long the lock is held, by what
   came in: 1 + a Linux call's number, 1000 + a native call's, 2000 + a
   trap's vector, 0 an interrupt; every 10 s on the serial line, the 10
   that held it longest in all, in thousands of cycles, and the waits
   over 100 us by what the holder came in for */
#define HOLD_KINDS 3000
static uint64_t hold_t0[8], hold_tot[HOLD_KINDS], hold_max[HOLD_KINDS], hold_last, lw_tot[HOLD_KINDS], wait_all;
static uint32_t hold_n[HOLD_KINDS], lw_n[HOLD_KINDS];
static volatile uint32_t big_owner;
uint32_t hold_what[8];
static void hold_report(uint64_t now)
{
  int k, j, best;
  uint64_t all = 0;
  for (k = 0; k < HOLD_KINDS; k++) all += hold_tot[k];
  printk("hold: all "); print_ulong((ulong32_t)(all / 1000));
  printk(" waits "); print_ulong((ulong32_t)(wait_all / 1000)); printk("\n");
  for (j = 0; j < 10; j++) {
    best = -1;
    for (k = 0; k < HOLD_KINDS; k++) if (hold_tot[k] && (best < 0 || hold_tot[k] > hold_tot[best])) best = k;
    if (best < 0) break;
    printk("hold: "); print_ulong(best); printk(" n "); print_ulong(hold_n[best]);
    printk(" kc "); print_ulong((ulong32_t)(hold_tot[best] / 1000));
    printk(" max "); print_ulong((ulong32_t)(hold_max[best] / 1000)); printk("\n");
    hold_tot[best] = 0;
  }
  for (j = 0; j < 8; j++) {
    best = -1;
    for (k = 0; k < HOLD_KINDS; k++) if (hold_max[k] && (best < 0 || hold_max[k] > hold_max[best])) best = k;
    if (best < 0) break;
    printk("holdmax: "); print_ulong(best); printk(" max "); print_ulong((ulong32_t)(hold_max[best] / 1000)); printk("\n");
    hold_max[best] = 0;
  }
  for (j = 0; j < 6; j++) {
    best = -1;
    for (k = 0; k < HOLD_KINDS; k++) if (lw_tot[k] && (best < 0 || lw_tot[k] > lw_tot[best])) best = k;
    if (best < 0) break;
    printk("longwait: holder "); print_ulong(best); printk(" n "); print_ulong(lw_n[best]);
    printk(" kc "); print_ulong((ulong32_t)(lw_tot[best] / 1000)); printk("\n");
    lw_tot[best] = 0;
  }
  for (k = 0; k < HOLD_KINDS; k++) hold_tot[k] = hold_max[k] = lw_tot[k] = 0, hold_n[k] = lw_n[k] = 0;
  wait_all = 0;
  hold_last = now;
}

void kernel_enter(void)
{
  struct cpu * c = arch_cpu();
  if (c->depth++ == 0) {
    struct kstat_cpu * k = &kstat.cpu[c->id];
    k->lock_enter++;
    if (__atomic_exchange_n(&big_lock, 1, __ATOMIC_ACQUIRE)) {
      uint64_t t0 = kstat_now(), dt;
      uint32_t holder = hold_what[big_owner & 7];
      k->lock_wait++;
      do
        while (big_lock) {
          if (c->flush) flush_tlb(c);
          __asm__ volatile ("pause");
        }
      while (__atomic_exchange_n(&big_lock, 1, __ATOMIC_ACQUIRE));
      dt = kstat_now() - t0;
      k->lock_cycles += dt;
      wait_all += dt;
      if (dt > 300000) {   /* 100 us at 3 GHz */
        if (holder >= HOLD_KINDS) holder = HOLD_KINDS - 1;
        lw_n[holder]++; lw_tot[holder] += dt;
      }
    }
    if (c->flush) flush_tlb(c);
    big_owner = c->id;
    hold_t0[c->id & 7] = kstat_now();
    hold_what[c->id & 7] = 0;
  }
}

void kernel_exit(void)
{
  struct cpu * c = arch_cpu();
  if (c->depth == 1) {
    uint64_t now = kstat_now(), h = now - hold_t0[c->id & 7];
    uint32_t w = hold_what[c->id & 7];
    if (w >= HOLD_KINDS) w = HOLD_KINDS - 1;
    hold_tot[w] += h; hold_n[w]++;
    if (h > hold_max[w]) hold_max[w] = h;
    if (c->id == 0 && now - hold_last > 10ULL * 1000000 * 3000) hold_report(now);
  }
  if (--c->depth == 0) __atomic_store_n(&big_lock, 0, __ATOMIC_RELEASE);
}

/* A process ended by another processor while this one ran its thread
   (or waited for the big lock to enter the kernel for it): the thread
   does not go on, neither into a call nor back to the process. sched
   never comes back to it: it is not ready any more. Interrupts' handlers
   run first (their EOI), this is checked at a call's start and at the
   way back to a process (entry.asm). */
void smp_leave_if_dead(void)
{
  struct cpu * c = arch_cpu();
  process_descriptor_t * p;
  if (ncpus < 2 || c->thread == c->idle || c->thread->pid == 0) return;
  p = proc(c->thread->pid);
  if (p && p->isAlive) return;
  sched();
}

/* ---- the other processors told ---- */

/* a page's translation changed: the processors that may hold it in their
   TLB (any, for the kernel's half; those running this address space, for
   a process's) flush theirs; the caller holds the big lock, and waits */
void smp_tlb_shootdown(unsigned long laddr)
{
  uint64_t cr3;
  __asm__ volatile ("movq %%cr3, %0" : "=r"(cr3));
  smp_tlb_shootdown_space(cr3, laddr);
}

/* ... a page of the address space [cr3], which may not be this
   processor's: the processors running a thread of it flush theirs (the
   pager changing a process's entries, mynos-m1hr); this one holds none of
   another space (no PCID: a switch of CR3 flushes its TLB) */
void smp_tlb_shootdown_space(unsigned long cr3, unsigned long laddr)
{
  struct cpu * me = arch_cpu();
  uint32_t i, asked = 0, kernel_half;
  uint64_t t0;
  if (!lapic) return;
  /* the kernel's half (below the processes', and the direct map) is in
     every address space */
  kernel_half = laddr < USER_AREA_START || laddr >= USER_SPACE_TOP;
  for (i = 0; i < ncpus; i++) {
    struct cpu * c = &cpus[i];
    if (c == me) continue;
    if (kernel_half || (c->thread && c->thread->cr3 == cr3)) {
      c->flush = 1;
      asked |= 1 << i;
      lapic_ipi(c->apic_id, VEC_IPI);
      kstat.cpu[me->id].ipi_tlb++;
    }
  }
  if (!asked) return;
  if (kernel_half) kstat.shoot_kernel++; else kstat.shoot_user++;
  t0 = kstat_now();
  for (i = 0; i < ncpus; i++)
    if (asked & (1 << i))
      while (cpus[i].flush) __asm__ volatile ("pause");
  kstat.shoot_cycles += kstat_now() - t0;
}

/* a thread became ready: one processor that idles, woken */
void arch_smp_kick(void)
{
  struct cpu * me = arch_cpu();
  uint32_t i;
  if (ncpus < 2 || !lapic) return;
  for (i = 0; i < ncpus; i++)
    if (&cpus[i] != me && cpus[i].thread == cpus[i].idle) {
      lapic_ipi(cpus[i].apic_id, VEC_IPI);
      kstat.cpu[me->id].ipi_sent++;
      return;
    }
}

/* a signal sent to t (fault.c): the processor running it, if another, made
   to go into the kernel, whose way back hands it */
void arch_smp_kick_thread(tss_t * t)
{
  struct cpu * me = arch_cpu();
  uint32_t i;
  if (ncpus < 2 || !lapic) return;
  for (i = 0; i < ncpus; i++)
    if (&cpus[i] != me && cpus[i].thread == t) {
      lapic_ipi(cpus[i].apic_id, VEC_IPI);
      kstat.cpu[me->id].ipi_sent++;
      return;
    }
}

void arch_smp_kick_cpu(uint32_t i)
{
  if (i < ncpus && lapic) {
    lapic_ipi(cpus[i].apic_id, VEC_IPI);
    kstat.cpu[arch_cpu()->id].ipi_sent++;
  }
}

/* a process ended: the processors running its threads leave them */
void arch_smp_kick_process(pid_t pid)
{
  struct cpu * me = arch_cpu();
  uint32_t i;
  if (ncpus < 2 || !lapic) return;
  for (i = 0; i < ncpus; i++)
    if (&cpus[i] != me && cpus[i].thread && cpus[i].thread->pid == pid) {
      lapic_ipi(cpus[i].apic_id, VEC_IPI);
      kstat.cpu[me->id].ipi_sent++;
    }
}


/* another processor's interrupts: an IPI (the TLB was flushed by
   kernel_enter; a thread may be ready) or its timer: a new round */
void smp_interrupt(uint64_t vector)
{
  struct cpu * c = arch_cpu();
  lapic_eoi();
  if (vector == VEC_IPI) kstat.cpu[c->id].ipi_recv++;
  if (vector == VEC_TIMER && processTable[c->process])
    processTable[c->process]->cpuTicks += 10;     /* PIT ticks: 1 ms */
  if (vector == VEC_TIMER && c->thread)
    c->thread->cpuTicks += 10;                    /* and its thread's */
  sched();
}

/* ---- ACPI: the processors, from the MADT ---- */

static int checksum(const uint8_t * p, uint32_t n)
{
  uint8_t s = 0;
  while (n--) s += *p++;
  return s == 0;
}

static const uint8_t * rsdp_in(paddr_t from, paddr_t to)
{
  paddr_t a;
  for (a = from; a + 20 <= to; a += 16) {
    const uint8_t * p = PHYS_TO_VIRT(a);
    if (!kmemcmp((char *)p, "RSD PTR ", 8) && checksum(p, 20)) return p;
  }
  return NULL;
}

/* ACPI's root pointer: Multiboot2's copy (UEFI has no BIOS areas); else
   the BIOS's places; NULL if none */
const uint8_t * acpi_rsdp(void)
{
  const uint8_t * rsdp = x86_boot_rsdp;
  paddr_t ebda = (paddr_t)*(uint16_t *)PHYS_TO_VIRT(0x40E) << 4;
  if (!rsdp) rsdp = ebda ? rsdp_in(ebda, ebda + 1024) : NULL;
  if (!rsdp) rsdp = rsdp_in(0xE0000, 0x100000);
  return rsdp;
}

/* ACPI's table of this signature (4 letters), or NULL */
const uint8_t * acpi_table(const char * sig)
{
  const uint8_t * rsdp, * sdt;
  uint32_t n, i, entry_size;

  rsdp = acpi_rsdp();
  if (!rsdp) return NULL;
  /* ACPI 2: the XSDT (64-bit entries); else the RSDT */
  if (rsdp[15] >= 2 && *(uint64_t *)(rsdp + 24)) {
    sdt = PHYS_TO_VIRT(*(uint64_t *)(rsdp + 24));
    entry_size = 8;
  } else {
    sdt = PHYS_TO_VIRT((paddr_t)*(uint32_t *)(rsdp + 16));
    entry_size = 4;
  }
  n = (*(uint32_t *)(sdt + 4) - 36) / entry_size;
  for (i = 0; i < n; i++) {
    paddr_t t = entry_size == 8 ? *(uint64_t *)(sdt + 36 + 8 * i)
                                : *(uint32_t *)(sdt + 36 + 4 * i);
    const uint8_t * table = PHYS_TO_VIRT(t);
    if (!kmemcmp((char *)table, (char *)sig, 4)) return table;
  }
  return NULL;
}

/* ACPI's table number i, in the XSDT's (or RSDT's) order; -1: the DSDT
   (the FADT names it, not the XSDT); NULL past the last */
const uint8_t * acpi_table_at(long i)
{
  const uint8_t * rsdp, * sdt;
  uint32_t n, entry_size;

  if (i == -1) {
    const uint8_t * f = acpi_table("FACP");
    paddr_t d;
    if (!f) return NULL;
    d = *(const uint32_t *)(f + 4) >= 148 && *(const uint64_t *)(f + 140)
      ? *(const uint64_t *)(f + 140) : *(const uint32_t *)(f + 40);
    return d ? PHYS_TO_VIRT(d) : NULL;
  }
  rsdp = acpi_rsdp();
  if (!rsdp || i < 0) return NULL;
  if (rsdp[15] >= 2 && *(uint64_t *)(rsdp + 24)) {
    sdt = PHYS_TO_VIRT(*(uint64_t *)(rsdp + 24));
    entry_size = 8;
  } else {
    sdt = PHYS_TO_VIRT((paddr_t)*(uint32_t *)(rsdp + 16));
    entry_size = 4;
  }
  n = (*(uint32_t *)(sdt + 4) - 36) / entry_size;
  if ((uint32_t)i >= n) return NULL;
  return PHYS_TO_VIRT(entry_size == 8 ? *(uint64_t *)(sdt + 36 + 8 * i)
                                      : (paddr_t)*(uint32_t *)(sdt + 36 + 4 * i));
}

/* the enabled processors' local APIC ids, in ids; their number */
static int madt_cpus(uint32_t * ids, int max)
{
  const uint8_t * rsdp, * sdt;
  paddr_t ebda = (paddr_t)*(uint16_t *)PHYS_TO_VIRT(0x40E) << 4;
  uint32_t n, i, entry_size;
  int found = 0;

  /* Multiboot2's copy (UEFI has no BIOS areas); else the BIOS's places */
  rsdp = x86_boot_rsdp;
  if (!rsdp) rsdp = ebda ? rsdp_in(ebda, ebda + 1024) : NULL;
  if (!rsdp) rsdp = rsdp_in(0xE0000, 0x100000);
  if (!rsdp) return 0;
  /* ACPI 2: the XSDT (64-bit entries); else the RSDT */
  if (rsdp[15] >= 2 && *(uint64_t *)(rsdp + 24)) {
    sdt = PHYS_TO_VIRT(*(uint64_t *)(rsdp + 24));
    entry_size = 8;
  } else {
    sdt = PHYS_TO_VIRT((paddr_t)*(uint32_t *)(rsdp + 16));
    entry_size = 4;
  }
  n = (*(uint32_t *)(sdt + 4) - 36) / entry_size;
  for (i = 0; i < n; i++) {
    paddr_t t = entry_size == 8 ? *(uint64_t *)(sdt + 36 + 8 * i)
                                : *(uint32_t *)(sdt + 36 + 4 * i);
    const uint8_t * madt = PHYS_TO_VIRT(t), * e, * end;
    if (kmemcmp((char *)madt, "APIC", 4)) continue;
    end = madt + *(uint32_t *)(madt + 4);
    for (e = madt + 44; e + 2 <= end && e[1] >= 2; e += e[1])
      /* a processor's local APIC, enabled (flags bit 0) */
      if (e[0] == 0 && (*(uint32_t *)(e + 4) & 1) && found < max)
        ids[found++] = e[3];
    break;
  }
  return found;
}

/* ---- starting them ---- */

#define TRAMP 0x7000
extern char ap_trampoline[], ap_trampoline_end[];
extern uint64_t ap_cr3, ap_efer, ap_stack, ap_entry, ap_arg;
static volatile int ap_started;

/* the address of one of the trampoline's data, in its copy */
#define AP_DATA(x) ((uint64_t *)PHYS_TO_VIRT(TRAMP + ((char *)&(x) - ap_trampoline)))

void ap_main(uint64_t n);

/* the trampoline's tables (doc/decisions/higher-half.md): the kernel's
   top half, and the first 2 MB at their own address, where the trampoline
   (TRAMP) runs when paging comes on; ap_main leaves them at once for the
   kernel's own, where nothing of the low half is mapped. Below 4 GB: the
   trampoline loads its CR3 in 32 bits. */
static paddr_t ap_cr3_tables;
static paddr_t ap_tables(void)
{
  paddr_t t[3];
  pte_t * top, * k = PHYS_TO_VIRT(kernel_pml4);
  int i;
  for (i = 0; i < 3; i++) {
    t[i] = (paddr_t)pmem_findALowPage() << 12;
    if (t[i] == 0 || t[i] >= 0x100000000ULL) return 0;
    pmem_set(t[i] >> 12);
    kbzero(PHYS_TO_VIRT(t[i]), PAGE_SIZE);
  }
  top = PHYS_TO_VIRT(t[0]);
  for (i = 256; i < 512; i++) top[i] = k[i];
  top[0] = t[1] | PF_PRESENT | PF_READWRITE;
  ((pte_t *)PHYS_TO_VIRT(t[1]))[0] = t[2] | PF_PRESENT | PF_READWRITE;
  ((pte_t *)PHYS_TO_VIRT(t[2]))[0] = 0 | PF_PRESENT | PF_READWRITE | 0x80;   /* 2 MB */
  return t[0];
}

/* the big lock for processor 0 while it starts the others, its interrupts
   on: masked as long as it holds it, as at every way into the kernel.
   kernel_exit says "not in the kernel" (depth 0), then frees the lock: the
   timer's interrupt between the two waited for ever for the lock its own
   processor held, and the others with it (AArch64: 7 boots in 40 on a Pi
   4's processors, under KVM: mynos-6uqk) */
static void boot_enter(void) { arch_irq_disable(); kernel_enter(); }
static void boot_exit(void)  { kernel_exit(); arch_irq_enable(); }

void arch_smp_start(void)
{
  uint32_t ids[MAXCPUS], me;
  int count, i, k, t;

  x86_speed_init(0);
  boot_enter();
  printk("Processor 0");
  x86_speed_say(0);
  printk("\n");
  x86_idle_say();
  boot_exit();
  lapic = PHYS_TO_VIRT(rdmsr(0x1B) & 0xFFFFF000);
  lapic_enable();
  me = lapic_id();
  cpus[0].apic_id = me;
  count = madt_cpus(ids, MAXCPUS);
  if (count <= 1) {
    if (!lapic_ticks) lapic = NULL;               /* (processor 0's tick: kept) */
    return;
  }

  /* the local APIC timer's speed: counts in 10 ms, divided by 16 (where
     it gives processor 0's tick, measured then and running) */
  if (!lapic_ticks) {
    lapic_write(LAPIC_TIMER_DIV, 0x3);
    lapic_write(LAPIC_TIMER, 1 << 16);            /* masked, one shot */
    lapic_write(LAPIC_TIMER_INIT, 0xFFFFFFFF);
    delay(10);
    lapic_10ms = 0xFFFFFFFF - lapic_read(LAPIC_TIMER_CUR);
    lapic_write(LAPIC_TIMER_INIT, 0);
  }
  set_vector(ipi_entry, VEC_IPI, D_INT + D_PRESENT);
  set_vector(lapic_timer_entry, VEC_TIMER, D_INT + D_PRESENT);

  kmemcpy(PHYS_TO_VIRT(TRAMP), ap_trampoline, ap_trampoline_end - ap_trampoline);
  if ((ap_cr3_tables = ap_tables()) == 0) {
    printk("smp: no frame below 4 GB for the trampoline's tables: one processor\n");
    return;
  }
  for (k = 0; k < count; k++) {
    void * stack;
    if (ids[k] == me) continue;
    i = ncpus;
    if (i >= MAXCPUS) break;
    /* the processors already started run threads: the kernel's data
       under the big lock */
    boot_enter();
    stack = __OS_askPages(KERNEL_STACK_NPAGES, 1, 0);
    boot_exit();
    if (!stack) break;
    cpus[i].id = i;
    cpus[i].apic_id = ids[k];
    *AP_DATA(ap_cr3) = ap_cr3_tables;
    /* EFER without LMA (bit 10, long mode active): the processor sets it
       itself when paging comes on. Written by the trampoline with paging
       off, Intel's ignore it; the ASUS X501U's AMD E-series faulted there
       and, nothing to catch it yet, reset the machine right after "RAMDISK
       found" (2026-12-22). Linux clears it too (trampoline_header->efer) */
    *AP_DATA(ap_efer) = rdmsr(0xC0000080) & 0xFFFFFFFF & ~(1UL << 10);
    *AP_DATA(ap_stack) = (uint64_t)stack + KERNEL_STACK_NPAGES * PAGE_SIZE;
    *AP_DATA(ap_entry) = (uint64_t)ap_main;
    *AP_DATA(ap_arg) = i;
    ap_started = 0;
    lapic_ipi(ids[k], 0x00004500);                     /* INIT */
    delay(10);
    lapic_ipi(ids[k], 0x00004600 | (TRAMP >> 12));     /* STARTUP */
    delay(1);
    if (!ap_started) lapic_ipi(ids[k], 0x00004600 | (TRAMP >> 12));
    for (t = 0; t < 1000 && !ap_started; t++) delay(1);
    if (ap_started) ncpus++;
    else {
      boot_enter();
      printk("processor (APIC ");
      print_uint(ids[k]);
      printk(") did not start\n");
      boot_exit();
    }
  }
  boot_enter();
  printk("Processors: ");
  print_uint(ncpus);
  printk("\n");
  boot_exit();
}

/* another processor's first C: its struct cpu, tables and devices */
void x86_pat_init(void);
void ap_main(uint64_t n)
{
  struct cpu * c = &cpus[n];
  /* the kernel's tables, the trampoline's left (ap_tables) */
  __asm__ volatile ("movq %0, %%cr3" : : "r"(kernel_pml4) : "memory");
  arch_cpu_set(c);
  gdt_load_ap(n);
  x86_pat_init();                            /* as processor 0's (gdt.c) */
  idt_load();
  arch_init_calls();
  fpu_init();
  x86_speed_init((int)n);
  arch_write_protect_kernel();
  lapic_enable();
  lapic_write(LAPIC_LINT0, 1 << 16);         /* the 8259's interrupts: processor 0's */
  lapic_write(LAPIC_LINT1, 1 << 16);

  /* its idle thread: process 0's, the kernel's tables; never in the ready
     queue (sched takes it when nothing else is ready) */
  c->depth = 0;
  kernel_enter();
  {
    tss_t * idle = kmalloc(sizeof(tss_t));
    kbzero(idle, sizeof *idle);
    idle->cr3 = kernel_pml4;
    idle->tid = -1 - (int32_t)n;
    c->idle = c->thread = idle;
    c->process = 0;
  }
  printk("Processor ");
  print_uint(n);
  printk(" started (APIC ");
  print_uint(c->apic_id);
  printk(")");
  x86_speed_say((int)n);
  printk("\n");
  kernel_exit();

  /* its time slices: the timer, periodic, every 10 ms */
  lapic_write(LAPIC_TIMER_DIV, 0x3);
  lapic_write(LAPIC_TIMER, VEC_TIMER | (1 << 17));
  lapic_write(LAPIC_TIMER_INIT, lapic_10ms ? lapic_10ms : 100000);
  ap_started = 1;

  /* the idle loop: interrupts (its timer, an IPI) bring threads */
  for (;;) x86_idle((int)n);
}
