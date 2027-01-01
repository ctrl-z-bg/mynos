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
 * The context switch on x86-64 (doc/decisions/x86-64.md, choice 5): each
 * thread has its own kernel stack; switching is saving the callee-saved
 * registers on the outgoing one's, and taking the incoming one's
 * (switch_stacks, entry.asm), with its address space, its TLS base (FS)
 * and its floating-point state. The interrupted registers of a process
 * are on its kernel stack already, in the frame of its entry.
 */

#include "global.h"
#include "process.h"
#include "tss.h"
#include "gdt.h"
#include "softtaskswitch.h"
#include "mem/mem.h"
#include "kutils.h"

#define FPU_AREA(a) ((void *)(((unsigned long)(a) + 63) & ~63UL))

static ubyte_t fpu_clean[FPU_AREA_SIZE + 64];
static int fpu_clean_done;

/* ---- XSAVE (mynos-gyzz.18) ----
   Where the processor has XSAVE, the kernel turns it on (CR4.OSXSAVE) and
   enables in XCR0 the state it can keep: x87 and SSE, AVX's upper halves,
   AVX-512's (its mask registers and the upper and higher ZMM) when the
   whole of it fits in a thread's area; programs see them (CPUID's
   OSXSAVE, XGETBV) and use AVX, AVX2, AVX-512. Each processor sets its
   own CR4 and XCR0 (fpu_init on each); the first records the clean
   state. XSAVE writes only XSTATE_BV of its area's header, XRSTOR wants
   the rest zero: a thread's first save zeroes it. */

static int fpu_xsave;                          /* XSAVE in use */
static uint64_t fpu_xcr0;

static void cpuid2(uint32_t leaf, uint32_t sub, uint32_t * a, uint32_t * b, uint32_t * c, uint32_t * d)
{
  uint32_t ea = leaf, ec = sub, eb, ed;
  __asm__ volatile ("cpuid" : "+a"(ea), "=b"(eb), "+c"(ec), "=d"(ed));
  *a = ea; *b = eb; *c = ec; *d = ed;
}

static void xsetbv0(uint64_t v)
{
  __asm__ volatile ("xsetbv" : : "c"(0), "a"((uint32_t)v), "d"((uint32_t)(v >> 32)));
}

/* XCR0 on this processor, CR4.OSXSAVE already on: the first time chosen
   (every processor has the same features) */
static void xsave_enable(void)
{
  uint32_t a, b, c, d, max;
  if (!fpu_xcr0) {
    uint64_t can, want = 3;                    /* x87, SSE */
    cpuid2(0, 0, &max, &b, &c, &d);
    cpuid2(0xD, 0, &a, &b, &c, &d);
    can = (uint64_t)d << 32 | a;
    cpuid2(1, 0, &a, &b, &c, &d);
    if (((c >> 28) & 1) && (can & 4)) {
      want |= 4;                               /* AVX */
      if (max >= 7) {
        cpuid2(7, 0, &a, &b, &c, &d);
        if (((b >> 16) & 1) && (can & 0xE0) == 0xE0) want |= 0xE0;   /* AVX-512 */
      }
    }
    xsetbv0(want);
    cpuid2(0xD, 0, &a, &b, &c, &d);            /* the area XCR0's state needs */
    if (b > FPU_AREA_SIZE) { want &= 7; xsetbv0(want); }
    fpu_xcr0 = want;
  }
  else xsetbv0(fpu_xcr0);
}

static void xsave_store(void * area)
{
  __asm__ volatile ("xsave (%0)" : : "r"(area), "a"(0xFFFFFFFFu), "d"(0xFFFFFFFFu) : "memory");
}

static void xsave_load(const void * area)
{
  __asm__ volatile ("xrstor (%0)" : : "r"(area), "a"(0xFFFFFFFFu), "d"(0xFFFFFFFFu) : "memory");
}

static void fpu_store(void * area)
{
  if (fpu_xsave) xsave_store(area);
  else __asm__ volatile ("fxsave (%0)" : : "r"(area) : "memory");
}

static void fpu_load(const void * area)
{
  if (fpu_xsave) xsave_load(area);
  else __asm__ volatile ("fxrstor (%0)" : : "r"(area) : "memory");
}

/* on each processor: SSE (x86-64 has it), XSAVE where there is */
void fpu_init(void)
{
  unsigned long cr4;
  uint32_t mxcsr = 0x1F80, a, b, c, d;
  cpuid2(1, 0, &a, &b, &c, &d);
  __asm__ volatile ("movq %%cr4, %0" : "=r"(cr4));
  cr4 |= (1 << 9) | (1 << 10);          /* OSFXSR, OSXMMEXCPT: x86-64 has SSE */
  if ((c >> 26) & 1) cr4 |= 1 << 18;    /* OSXSAVE */
  __asm__ volatile ("movq %0, %%cr4" : : "r"(cr4));
  if ((c >> 26) & 1) { xsave_enable(); fpu_xsave = 1; }
  __asm__ volatile ("fninit");
  __asm__ volatile ("ldmxcsr %0" : : "m"(mxcsr));
  if (!fpu_clean_done) { fpu_store(FPU_AREA(fpu_clean)); fpu_clean_done = 1; }
}

void fpu_save(tss_t * t)
{
  if (!t->fpu_valid) kbzero((char *)FPU_AREA(t->fpu_area) + 512, 64);   /* the XSAVE header */
  fpu_store(FPU_AREA(t->fpu_area));
  t->fpu_valid = 1;
}

static void wrmsr(uint32_t msr, uint64_t v)
{
  __asm__ volatile ("wrmsr" : : "c"(msr), "a"((uint32_t)v), "d"((uint32_t)(v >> 32)));
}

extern void switch_stacks(uint64_t * old_rsp, uint64_t new_rsp);

void switchTo(tss_t * old, tss_t * new)
{
  struct cpu * c = arch_cpu();
  if (old == new) return;
  /* the big lock's depth is the thread's: it goes on where it left */
  old->kdepth = c->depth;
  c->depth = new->kdepth;
  fpu_save(old);
  fpu_load(new->fpu_valid ? FPU_AREA(new->fpu_area) : FPU_AREA(fpu_clean));
  gdt_set_rsp0(new->rsp0);
  /* FS (its base: the thread's TLS), DS, ES, and the LDT of its process:
     32-bit code's (ldt.c, mynos-m3mx.31) */
  arch_segs_switch(old, new);
  /* GS's for user mode (in MSR_KERNEL_GS_BASE until swapgs on the way
     out), which has the old thread's: written only when the two differ,
     so nothing more for programs that never set it (all but Wine's) */
  if (old->gs_base != new->gs_base) wrmsr(0xC0000102, new->gs_base);
  if (old->cr3 != new->cr3)
    __asm__ volatile ("movq %0, %%cr3" : : "r"(new->cr3) : "memory");
  switch_stacks(&old->rsp, new->rsp);
}
