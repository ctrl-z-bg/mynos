/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A GICv2, in the 8259's place (pic.h): QEMU virt's, and a Raspberry
   Pi 4's (the GIC-400, at its own addresses: gicv2_bases, raspi.c,
   which also translates its interrupts' numbers). The gicv2_ functions
   drive one; on virt the names pic.h gives are theirs, on a Pi raspi.c
   chooses between this and the Pi 3's controllers. */

#include "global.h"
#include "pic.h"
#include "process.h"

static unsigned long gicd = 0x08000000UL;   /* the distributor (virt's) */
static unsigned long gicc = 0x08010000UL;   /* this processor's interface */

#define D(OFF) (*(volatile uint32_t *)DEVICE(gicd + (OFF)))
#define C(OFF) (*(volatile uint32_t *)DEVICE(gicc + (OFF)))

#define GICD_CTLR       0x000
#define GICD_IGROUPR    0x080
#define GICD_ISENABLER  0x100
#define GICD_ICENABLER  0x180
#define GICD_IPRIORITYR 0x400
#define GICD_ITARGETSR  0x800
#define GICD_ICFGR      0xC00
#define GICD_SGIR       0xF00
#define GICD_IROUTER    0x6000
#define GICD_CTLR_RWP   0x80000000u
#define GICR_CTLR       0x000
#define GICR_WAKER      0x014
#define GICR_IGROUPR0   0x080
#define GICR_ISENABLER0 0x100
#define GICR_ICENABLER0 0x180
#define GICR_IPRIORITYR 0x400
#define GICR_TYPER      0x008
#define GICR_WAKER_ProcessorSleep 2u
#define GICR_WAKER_ChildrenAsleep 4u
#define GICR_CTLR_RWP   8u
#define GICC_CTLR       0x000
#define GICC_PMR        0x004
#define GICC_IAR        0x00C
#define GICC_EOIR       0x010

#define GICV3_DIST_BASE    0x08000000UL
#define GICV3_REDIST_BASE  0x080A0000UL
#define GICV3_REDIST_STRIDE 0x20000UL

void gicv2_bases(unsigned long dist, unsigned long cpuif)
{
  gicd = dist;
  gicc = cpuif;
}

void gicv2_enable(uint32_t intid)
{
  D(GICD_ISENABLER + 4 * (intid / 32)) = 1u << (intid % 32);
}

void gicv2_disable(uint32_t intid)
{
  D(GICD_ICENABLER + 4 * (intid / 32)) = 1u << (intid % 32);
}

/* the distributor and this processor's interface on, every shared
   interrupt off, to processor 0, its priority the same for all */
void gicv2_init(void)
{
  int i;
  D(GICD_CTLR) = 0;
  for (i = 32; i < 1020; i += 32) D(GICD_ICENABLER + i / 8) = 0xFFFFFFFF;
  for (i = 0; i < 1020; i += 4) D(GICD_IPRIORITYR + i) = 0xA0A0A0A0;
  for (i = 32; i < 1020; i += 4) D(GICD_ITARGETSR + i) = 0x01010101;
  D(GICD_CTLR) = 1;
  C(GICC_PMR) = 0xF0;
  C(GICC_CTLR) = 1;
}

/* a processor's own part of the GIC (the distributor's registers of
   interrupts 0-31 are banked: each processor has its own): the software
   interrupts (0-15, the IPIs) and its timer on, their priority, its
   interface on. Processor 0 and the others (smp.c) */
void gicv2_cpu_init(void)
{
  int i;
  for (i = 0; i < 32; i += 4) D(GICD_IPRIORITYR + i) = 0xA0A0A0A0;
  D(GICD_ISENABLER) = 0xFFFFu | (1u << GIC_TIMER);
  C(GICC_PMR) = 0xF0;
  C(GICC_CTLR) = 1;
}

/* a software interrupt to one processor (its GIC interface's number:
   QEMU virt's and a Pi 4's processors are numbered as their interfaces) */
void gicv2_sgi(uint32_t cpu, uint32_t sgi)
{
  __asm__ volatile ("dsb ishst" : : : "memory");
  D(GICD_SGIR) = (1u << (16 + cpu)) | (sgi & 15);
}

uint32_t gicv2_ack(void) { return C(GICC_IAR); }
void gicv2_eoi(uint32_t iar) { C(GICC_EOIR) = iar; }

#ifndef MYNOS_RASPI   /* a Pi's: raspi.c */

int gicv3;

char *gic_pic_name(void)
{
  return gicv3 ? "the GICv3 interrupt controller"
               : "the GICv2 interrupt controller";
}

/* {1 A GICv3 (QEMU virt with HVF, or gic-version=3)} */

#define D3(OFF)  (*(volatile uint32_t *)DEVICE(GICV3_DIST_BASE + (OFF)))
#define D3_64(OFF) (*(volatile uint64_t *)DEVICE(GICV3_DIST_BASE + (OFF)))
#define RD(cpu, OFF) \
  (*(volatile uint32_t *)DEVICE(GICV3_REDIST_BASE + (unsigned long)(cpu) * GICV3_REDIST_STRIDE + (OFF)))
#define RS(cpu, OFF) \
  (*(volatile uint32_t *)DEVICE(GICV3_REDIST_BASE + (unsigned long)(cpu) * GICV3_REDIST_STRIDE + 0x10000UL + (OFF)))

/* this processor's number, as MyNOS numbered it (cpus[n].id) */
static unsigned int gicv3_cpu_num(void)
{
  return arch_cpu()->id;
}

static void gicv3_dist_wait_rwp(void)
{
  unsigned long i;
  for (i = 0; i < 1000000 && (D3(GICD_CTLR) & GICD_CTLR_RWP); i++)
    __asm__ volatile ("isb");
}

static void gicv3_redist_wait_rwp(unsigned int cpu)
{
  unsigned long i;
  for (i = 0; i < 1000000 && (RD(cpu, GICR_CTLR) & GICR_CTLR_RWP); i++)
    __asm__ volatile ("isb");
}

static void gicv3_wake(unsigned int cpu)
{
  uint32_t v;
  unsigned long i;

  v = RD(cpu, GICR_WAKER);
  if (v & GICR_WAKER_ProcessorSleep) {
    RD(cpu, GICR_WAKER) = v & ~GICR_WAKER_ProcessorSleep;
    __asm__ volatile ("dsb sy" : : : "memory");
    for (i = 0; i < 1000000 &&
         (RD(cpu, GICR_WAKER) & GICR_WAKER_ChildrenAsleep); i++)
      __asm__ volatile ("isb");
  }
}

#define GICV3_MRS(NAME) \
  uint64_t v; __asm__ volatile ("mrs %0, " NAME : "=r"(v)); return v;

static inline uint64_t gicv3_read_sre(void) { GICV3_MRS("icc_sre_el1") }
static inline uint64_t gicv3_read_iar1(void) { GICV3_MRS("icc_iar1_el1") }

static void gicv3_cpu_sys_init(void)
{
  uint64_t v;
  uint64_t sre;

  sre = gicv3_read_sre();
  if (!(sre & 1)) {
    sre |= 1;
    __asm__ volatile ("msr icc_sre_el1, %0; isb" : : "r"(sre) : "memory");
    sre = gicv3_read_sre();
  }
  if (!(sre & 1)) return;             /* (no system-register interface) */
  v = 0xF0;                           /* ICC_PMR_EL1 */
  __asm__ volatile ("msr icc_pmr_el1, %0" : : "r"(v) : "memory");
  v = 0;                              /* ICC_BPR1_EL1 */
  __asm__ volatile ("msr icc_bpr1_el1, %0" : : "r"(v) : "memory");
  v = 0;                              /* ICC_CTLR_EL1: EOImode 0 */
  __asm__ volatile ("msr icc_ctlr_el1, %0" : : "r"(v) : "memory");
  v = 1;                              /* ICC_IGRPEN1_EL1: Group 1 on */
  __asm__ volatile ("msr icc_igrpen1_el1, %0; isb" : : "r"(v) : "memory");
}

static void gicv3_cpu_init(void);

static void gicv3_init(void)
{
  unsigned int i;

  D3(GICD_CTLR) = 0;
  gicv3_dist_wait_rwp();
  for (i = 32; i < 1024; i += 32)
    D3(GICD_ICENABLER + i / 8) = 0xFFFFFFFFu;
  for (i = 32; i < 1024; i += 32)
    D3(GICD_IGROUPR + i / 8) = 0xFFFFFFFFu;       /* Group 1 */
  for (i = 32; i < 1024; i += 4)
    D3(GICD_IPRIORITYR + i) = 0xA0A0A0A0u;
  D3(GICD_CTLR) = (1u << 4) | (1u << 1) | (1u << 0);  /* ARE, Grp1A, Grp1 */
  gicv3_dist_wait_rwp();
  for (i = 32; i < 1024; i++)                     /* SPIs to processor 0 */
    D3_64(GICD_IROUTER + 8 * i) = 0;
  gicv3_cpu_init();
}

static void gicv3_cpu_init(void)
{
  unsigned int cpu = gicv3_cpu_num();
  unsigned int i;

  gicv3_wake(cpu);
  RS(cpu, GICR_IGROUPR0) = 0xFFFFFFFFu;           /* SGIs/PPIs: Group 1 */
  for (i = 0; i < 32; i += 4)
    RS(cpu, GICR_IPRIORITYR + i) = 0xA0A0A0A0u;
  RS(cpu, GICR_ISENABLER0) = 0xFFFFu | (1u << GIC_TIMER);
  gicv3_redist_wait_rwp(cpu);
  gicv3_cpu_sys_init();
}

static void gicv3_enable(uint32_t intid)
{
  if (intid < 32)
    RS(gicv3_cpu_num(), GICR_ISENABLER0) = 1u << (intid & 31);
  else
    D3(GICD_ISENABLER + 4 * (intid / 32)) = 1u << (intid & 31);
}

static void gicv3_disable(uint32_t intid)
{
  if (intid < 32)
    RS(gicv3_cpu_num(), GICR_ICENABLER0) = 1u << (intid & 31);
  else
    D3(GICD_ICENABLER + 4 * (intid / 32)) = 1u << (intid & 31);
}

static void gicv3_sgi(uint32_t cpu, uint32_t sgi)
{
  uint64_t v = ((uint64_t)(sgi & 15) << 24) | ((uint64_t)1 << (cpu & 15));
  __asm__ volatile ("dsb ishst" : : : "memory");
  __asm__ volatile ("msr icc_sgi1r_el1, %0; isb" : : "r"(v) : "memory");
}

/* ICC_IAR1_EL1's INTID (the source CPU for an SGI is in the high bits;
   MyNOS only uses the 10-bit interrupt number) */
static uint32_t gicv3_ack(void)
{
  return (uint32_t)(gicv3_read_iar1() & 0x3FF);
}

static void gicv3_eoi(uint32_t iar)
{
  uint64_t v = iar;
  __asm__ volatile ("msr icc_eoir1_el1, %0; isb" : : "r"(v) : "memory");
}

void init_pics() { if (gicv3) gicv3_init(); else gicv2_init(); }
void gic_cpu_init(void) { if (gicv3) gicv3_cpu_init(); else gicv2_cpu_init(); }
void gic_enable(uint32_t intid) { if (gicv3) gicv3_enable(intid); else gicv2_enable(intid); }
void gic_sgi(uint32_t cpu, uint32_t sgi) { if (gicv3) gicv3_sgi(cpu, sgi); else gicv2_sgi(cpu, sgi); }
uint32_t gic_ack(void) { return gicv3 ? gicv3_ack() : gicv2_ack(); }
void gic_eoi(uint32_t iar) { if (gicv3) gicv3_eoi(iar); else gicv2_eoi(iar); }

void enable_irq(ushort16_t irq_no)  { if (gicv3) gicv3_enable(GIC_SPI_BASE + irq_no); else gicv2_enable(GIC_SPI_BASE + irq_no); }
void disable_irq(ushort16_t irq_no) { if (gicv3) gicv3_disable(GIC_SPI_BASE + irq_no); else gicv2_disable(GIC_SPI_BASE + irq_no); }

void enable_all_irqs()
{
  int i;
  for (i = 0; i < 16; i++) enable_irq(i);
}

void disable_all_irqs()
{
  int i;
  for (i = 0; i < 16; i++) disable_irq(i);
}

#endif
