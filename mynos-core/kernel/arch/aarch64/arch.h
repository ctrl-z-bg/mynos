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
 * arch.h for AArch64 (doc/decisions/aarch64.md): the names of the i386's
 * and x86-64's, with ARM's instructions.
 */

#ifndef __ARCH_H__
#define __ARCH_H__

/* the machine, as uname says it */
#define ARCH_MACHINE "aarch64"
/* the boot's messages: what plays the PC's 8259 and 8253 */
#ifdef MYNOS_RASPI
/* no text mode: the console drawn on the framebuffer (fbcon.c) */
#define ARCH_TEXT_ON_FB
#define ARCH_PIC_NAME   "a Raspberry Pi's interrupt controllers"
#else
/* (GICv2, or GICv3 when the machine has one: pic.c) */
#define ARCH_PIC_NAME   gic_pic_name()
#endif
#define ARCH_TIMER_NAME "the generic timer (virtual, 1000 Hz)"

/* page table entries with ARM's bits (ptebits.h, paging.h's pte_set) */
#define ARCH_PTE_BITS
/* no ISA bus: no DMA area below 16 MB (mem.c) */
#define ARCH_NO_ISA_DMA
/* a device's view of RAM (DMA, mem.c's allocDma): the real address */
#define ARCH_BUS_ADDR(P) ((P) + ARCH_RAM_BASE)

/* the boot's pages in the kernel's gigabyte, at the top (global.h's
   BOOT_VA; layout.h's KERNEL_VBASE) */
#define ARCH_KERNEL_IMAGE_BASE 0xFFFFFFFF80000000UL
/* mapPhysical's devices: real addresses, outside the real RAM, where
   the platform has its devices, so that a driver looking for another
   platform's (PCI on a Pi) is told no rather than faulting (mem.c).
   QEMU virt: its devices, its PCI window and ports (0x08000000 to
   0x3F000000), PCI's configuration space (ECAM). A Pi: the VideoCore's
   memory (its framebuffer), the peripherals, the local ones */
#ifdef MYNOS_RASPI
int raspi_device_ok(unsigned long p, unsigned long n);
#define ARCH_DEVICE_PHYS_OK(P, N) raspi_device_ok((P), (N))
/* a Pi's RAM is several regions (a Pi 4's past its first GB, btq.13):
   a page in a hole between them (the VideoCore's memory, its
   framebuffer) is a device's, never allocated nor freed (physicalmem.c);
   the holes are marked at boot (mem.c); RAM for DMA comes from the first
   GB, all that the Pi 4's legacy DMA and its PCIe's window reach */
int raspi_page_is_ram(unsigned int page);
void raspi_reserve_holes(void);
#define ARCH_PAGE_IS_RAM(P) raspi_page_is_ram(P)
#define ARCH_RESERVE_HOLES() raspi_reserve_holes()
#define ARCH_DMA_LIMIT_PAGE 0x40000UL
/* the pages' bitmap at boot: at 1 MB, 512 KB of room (16 GB of pages),
   below the kernel at 2 MB. Not global.h's 0x32000: a Pi 5's firmware
   keeps its secure monitor (BL31) in RAM's first 512 KB (its device
   tree's /reserved-memory/atf@0), and 8 GB's bitmap is 256 KB */
#define ARCH_MEMORY_BITMAP_PHY_ADDRESS (0x100000)
#else
#define ARCH_DEVICE_PHYS_OK(P, N) \
  ((((P) >= 0x08000000UL && (P) + ((unsigned long)(N) << 12) <= 0x3F000000UL) || \
    ((P) >= 0x4010000000UL && (P) + ((unsigned long)(N) << 12) <= 0x4020000000UL)))
#endif

/* ---- interrupts (IRQ: PSTATE.I) ---- */

static inline void arch_irq_disable(void) { __asm__ volatile ("msr daifset, #2" ::: "memory"); }
static inline void arch_irq_enable(void)  { __asm__ volatile ("msr daifclr, #2" ::: "memory"); }

static inline unsigned long arch_irq_save(void) {
  unsigned long flags;
  __asm__ volatile ("mrs %0, daif; msr daifset, #2" : "=r"(flags) : : "memory");
  return flags;
}
static inline void arch_irq_restore(unsigned long flags) {
  __asm__ volatile ("msr daif, %0" : : "r"(flags) : "memory");
}

static inline void arch_wait_interrupt(void) { __asm__ volatile ("wfi"); }

static inline void arch_halt_forever(void) {
  __asm__ volatile ("msr daifset, #2");
  for (;;) __asm__ volatile ("wfi");
}

/* ---- time and randomness ---- */

/* the generic timer's counter, in place of the TSC */
static inline void arch_cycles(unsigned int * lo, unsigned int * hi) {
  unsigned long v;
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(v));
  *lo = (unsigned int)v;
  *hi = (unsigned int)(v >> 32);
}

/* what the processor has, in Linux's bits, for a new program (hwcap.c) */
unsigned long arch_hwcap(unsigned long * hwcap2);

/* no CPUID: nothing to report */
static inline void arch_cpuid(unsigned int leaf, unsigned int * b, unsigned int * c) {
  (void)leaf; *b = 0; *c = 0;
}

/* ARMv8.5's RNDR is not on a Cortex-A72: none (random.c mixes the
   timer's jitter) */
static inline int arch_rdrand(unsigned int * v) { *v = 0; return 0; }
static inline int arch_rdseed(unsigned int * v) { *v = 0; return 0; }

/* ---- atomic bits (the semaphores' locks) ---- */

static inline int arch_test_and_set(unsigned int * m) {
  return (__atomic_fetch_or(m, 2u, __ATOMIC_ACQUIRE) & 2u) ? -1 : 0;
}
static inline void arch_clear(unsigned int * m) {
  __atomic_fetch_and(m, ~2u, __ATOMIC_RELEASE);
}

/* ---- memory ---- */

/* the end of every TLBI that reaches the other processors: they have
   forgotten the translations, and their writes made by them are done, so
   that a frame can be freed. On a Cortex-A76 (a Pi 5) and later cores the
   DSB may end before those writes (Arm's erratum 4193800, CVE-2025-10263):
   there, as in Linux, one more TLBI, of any page (0: nothing is there),
   and one more DSB (mynos-5p8k). tlbi_again: dtb.c, from the processor */
extern int tlbi_again;
static inline void arch_tlbi_done(void) {
  __asm__ volatile ("dsb ish" : : : "memory");
  if (tlbi_again) __asm__ volatile ("tlbi vale1is, xzr; dsb ish" : : : "memory");
  __asm__ volatile ("isb" : : : "memory");
}
/* a page's translation out of the TLBs: TLBI VAAE1IS reaches every
   processor in the inner shareable domain (no IPI, unlike x86) */
extern unsigned int ncpus;
static inline void arch_flush_page(unsigned long laddr) {
  __asm__ volatile ("dsb ishst; tlbi vaae1is, %0" : : "r"(laddr >> 12) : "memory");
  arch_tlbi_done();
}
/* every translation, out of every processor's */
static inline void arch_flush_all(void) {
  __asm__ volatile ("dsb ishst; tlbi vmalle1is" : : : "memory");
  arch_tlbi_done();
}
/* a page of another address space (the pager changing a process's
   entries): tlbi vaae1is reaches every processor and every ASID */
static inline void arch_flush_page_in(unsigned long space, unsigned long laddr) {
  (void)space;
  arch_flush_page(laddr);
}
/* npages pages from laddr of the current space changed (a protection,
   regcalls.c): every processor's translations of them forgotten, the
   barriers once (page by page if they are few, else every translation:
   vmalle1is) */
static inline void arch_flush_range(unsigned long laddr, unsigned long npages) {
  unsigned long i;
  __asm__ volatile ("dsb ishst" : : : "memory");
  if (npages <= 64)
    for (i = 0; i < npages; i++)
      __asm__ volatile ("tlbi vaae1is, %0" : : "r"((laddr >> 12) + i) : "memory");
  else
    __asm__ volatile ("tlbi vmalle1is" : : : "memory");
  arch_tlbi_done();
}
static inline void arch_flush_page_local(unsigned long laddr) {
  __asm__ volatile ("dsb nshst; tlbi vaae1, %0; dsb nsh; isb"
                    : : "r"(laddr >> 12) : "memory");
}

/* code the kernel wrote into a page (a program loaded, a copy-on-write
   copy), seen by the instruction fetches (mynos-npau). ARM's instruction
   cache is not coherent with the data writes (a Cortex-A72's): the data
   cleaned to the point of unification, then the instruction cache's
   lines of the page invalidated, else a processor may run what the frame
   held before (zeros: "undefined instruction"). As Linux's
   caches_clean_inval_pou: CTR_EL0's IDC and DIC say when either is not
   needed; an instruction cache not PIPT (L1Ip) is invalidated whole,
   since a line may be cached under another address of the frame */
/* RAM about to be mapped uncached (dmaAlloc's MYNOS_DMA_UNCACHED): its
   lines in the caches, through the kernel's own cached view of it, cleaned
   and invalidated (a dirty one written back later would overwrite what the
   device wrote), as Linux does before such a mapping */
static inline void arch_dma_uncached_va(void * kva, unsigned long len) {
  unsigned long a, start = (unsigned long)kva, end = start + len;
  __asm__ volatile ("dsb sy" : : : "memory");
  for (a = start & ~63UL; a < end; a += 64) __asm__ volatile ("dc civac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
}

/* (the kernel's view of physical P: paging.h's, where it is used) */
#define arch_dma_uncached(P, N) arch_dma_uncached_va(PHYS_TO_VIRT(P), (N))
/* a frame of a process's made executable (regcalls.c): what the process
   wrote in it seen by the instruction fetches */
#define arch_sync_icache_frame(F) arch_sync_icache(PHYS_TO_VIRT(F), PAGE_SIZE)

static inline void arch_sync_icache(void * kva, unsigned long len) {
  unsigned long ctr, a, line, start = (unsigned long)kva, end = start + len;
  __asm__ volatile ("mrs %0, ctr_el0" : "=r"(ctr));
  if (!((ctr >> 28) & 1)) {                    /* IDC 0: clean to PoU */
    line = 4UL << ((ctr >> 16) & 15);
    for (a = start & ~(line - 1); a < end; a += line)
      __asm__ volatile ("dc cvau, %0" : : "r"(a) : "memory");
  }
  __asm__ volatile ("dsb ish" : : : "memory");
  if (!((ctr >> 29) & 1)) {                    /* DIC 0: invalidate */
    if (((ctr >> 14) & 3) == 3) {              /* PIPT: by address */
      line = 4UL << (ctr & 15);
      for (a = start & ~(line - 1); a < end; a += line)
        __asm__ volatile ("ic ivau, %0" : : "r"(a) : "memory");
    } else
      __asm__ volatile ("ic ialluis" : : : "memory");
    __asm__ volatile ("dsb ish" : : : "memory");
  }
  __asm__ volatile ("isb" : : : "memory");
}

/* the kernel's writes respect read-only pages always on ARM (AP[2]
   applies at EL1 too) */
static inline void arch_write_protect_kernel(void) { }

static inline void arch_load_task_register(unsigned short selector) { (void)selector; }

/* an entry's saved registers, as the page fault handler gets them: where
   the interrupted instruction's address is, in words (idt.h's frame) */
#define ARCH_FRAME_IP 32

/* ---- fork (linux_syscalls.c), as on x86-64 ---- */
#define ARCH_FORK_SAVE_REGISTERS(t) arch_fork_child(t)
void arch_fork_child(void * t);

/* ---- the FPU: nothing to reset (fpu_init keeps a clean state) ---- */

static inline void arch_fpu_reset(void) { }

#endif
