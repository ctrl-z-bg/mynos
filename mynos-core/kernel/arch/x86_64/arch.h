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
 * arch.h for x86-64 (doc/decisions/arch.md, x86-64.md): the same names as
 * the i386's, with 64-bit instructions.
 */

#ifndef __ARCH_H__
#define __ARCH_H__

/* a process's LDT (ldt.c: 32-bit code, mynos-m3mx.31) */
#define ARCH_HAS_LDT 1

/* the machine, as uname says it */
#define ARCH_MACHINE "x86_64"
/* the memory map's holes (boot.c: under UEFI, the RAM to its end) */
void x86_64_reserve_holes(void);
#define ARCH_RESERVE_HOLES() x86_64_reserve_holes()
/* the pages' bitmap at boot: where boot.c puts it, low (global.h's place)
   or, for more RAM than fits there, in the RAM the map gives */
extern unsigned int x86_boot_bitmap;
#define ARCH_MEMORY_BITMAP_PHY_ADDRESS x86_boot_bitmap
/* 4 GB, what many devices reach (a Realtek's Ethernet, Atheros's Wi-Fi,
   USB 2's controllers): DMA memory from below it, and, when there is none
   left, from anywhere (the drivers that cannot say so); ordinary pages
   from above it first (physicalmem.c, as a Pi's: mynos-cdeq) */
#define ARCH_DMA_LIMIT_PAGE 0x100000UL
#define ARCH_DMA_THEN_ANYWHERE
/* the text console: VGA's, or on the firmware's framebuffer under UEFI
   (fbcon.c: the cells in RAM, drawn after each change) */
#define ARCH_TEXT_ON_FB
#define ARCH_TEXT_CELLS_MOVE
/* the clocks where the PIT does not count (clock.c) */
#define ARCH_CLOCK_WITHOUT_PIT
/* write-combining by the PAT (gdt.c, mem.h's PF_WC) */
#define ARCH_PAT_WC
/* the devices' memory a driver may map: not RAM by the memory map
   (boot.c) */
int x86_64_device_phys_ok(unsigned long phys, unsigned int npages);
#define ARCH_DEVICE_PHYS_OK(P, N) x86_64_device_phys_ok((P), (N))

/* the boot's pages in the kernel's gigabyte, at the top (global.h's
   BOOT_VA; layout.h's KERNEL_VBASE) */
#define ARCH_KERNEL_IMAGE_BASE 0xFFFFFFFF80000000UL

/* ---- interrupts ---- */

static inline void arch_irq_disable(void) { __asm__ volatile ("cli" ::: "memory"); }
static inline void arch_irq_enable(void)  { __asm__ volatile ("sti" ::: "memory"); }

static inline unsigned long arch_irq_save(void) {
  unsigned long flags;
  __asm__ volatile ("pushfq; popq %0; cli" : "=r"(flags) : : "memory");
  return flags;
}
static inline void arch_irq_restore(unsigned long flags) {
  __asm__ volatile ("pushq %0; popfq" : : "r"(flags) : "memory", "cc");
}

void x86_idle(void);                   /* speed.c: HLT, or deeper */
static inline void arch_wait_interrupt(void) { x86_idle(); }

static inline void arch_halt_forever(void) {
  __asm__ volatile ("cli");
  for (;;) __asm__ volatile ("hlt");
}

/* ---- time and randomness ---- */

static inline void arch_cycles(unsigned int * lo, unsigned int * hi) {
  __asm__ volatile ("rdtsc" : "=a"(*lo), "=d"(*hi));
}

static inline void arch_cpuid(unsigned int leaf, unsigned int * b, unsigned int * c) {
  unsigned int a = leaf, d;
  __asm__ volatile ("cpuid" : "+a"(a), "=b"(*b), "=c"(*c), "=d"(d) : "c"(0));
}

static inline int arch_rdrand(unsigned int * v) {
  unsigned int x; unsigned char ok;
  __asm__ volatile ("rdrand %0; setc %1" : "=r"(x), "=q"(ok) : : "cc");
  *v = x;
  return ok;
}
static inline int arch_rdseed(unsigned int * v) {
  unsigned int x; unsigned char ok;
  __asm__ volatile ("rdseed %0; setc %1" : "=r"(x), "=q"(ok) : : "cc");
  *v = x;
  return ok;
}

/* ---- atomic bits (the semaphores' locks) ---- */

static inline int arch_test_and_set(unsigned int * m) {
  unsigned int result;
  __asm__ volatile ("btsl $1, %1; sbbl %0, %0"
                    : "=r"(result) : "m"(*m) : "memory");
  return result;
}
static inline void arch_clear(unsigned int * m) {
  __asm__ volatile ("lock btrl $1, %0" : : "m"(*m) : "memory");
}

/* ---- memory ---- */

/* a page's translation out of this processor's TLB, and out of the
   others' that may hold it (smp.c) */
extern unsigned int ncpus;
void smp_tlb_shootdown(unsigned long laddr);
void smp_tlb_shootdown_space(unsigned long cr3, unsigned long laddr);
static inline void arch_flush_page(unsigned long laddr) {
  __asm__ volatile ("invlpg (%0)" : : "r"(laddr) : "memory");
  if (ncpus > 1) smp_tlb_shootdown(laddr);
}
/* a page of another address space [space] (a process's, changed by the
   pager): the processors running it flush it; this one holds none of it */
static inline void arch_flush_page_in(unsigned long space, unsigned long laddr) {
  if (ncpus > 1) smp_tlb_shootdown_space(space, laddr);
}
/* an entry that was not present: no processor holds it, this one's TLB
   may hold that it was not */
static inline void arch_flush_page_local(unsigned long laddr) {
  __asm__ volatile ("invlpg (%0)" : : "r"(laddr) : "memory");
}
/* npages pages from laddr of the current space changed (a protection,
   regcalls.c): this processor's translations of them forgotten (page by
   page if they are few, else all of the process's: CR3 again), and the
   other processors running the space told once, not once a page */
static inline void arch_flush_range(unsigned long laddr, unsigned long npages) {
  unsigned long i;
  if (npages <= 32)
    for (i = 0; i < npages; i++)
      __asm__ volatile ("invlpg (%0)" : : "r"(laddr + (i << 12)) : "memory");
  else {
    unsigned long cr3;
    __asm__ volatile ("movq %%cr3, %0; movq %0, %%cr3" : "=r"(cr3) : : "memory");
  }
  if (ncpus > 1) smp_tlb_shootdown(laddr);
}

/* code the kernel wrote into a page (a program loaded, a copy-on-write
   copy), seen by the instruction fetches: x86's caches are coherent */
static inline void arch_sync_icache(void * kva, unsigned long len) { (void)kva; (void)len; }
/* (a frame made executable: regcalls.c; nothing to do on x86) */
#define arch_sync_icache_frame(F) ((void)(F))
/* (x86's DMA is coherent: nothing to clean before an uncached mapping) */
static inline void arch_dma_uncached(unsigned long phys, unsigned long len) { (void)phys; (void)len; }

static inline void arch_write_protect_kernel(void) {
  unsigned long cr0;
  __asm__ volatile ("movq %%cr0, %0" : "=r"(cr0));
  __asm__ volatile ("movq %0, %%cr0" : : "r"(cr0 | 0x10000));
}

static inline void arch_load_task_register(unsigned short selector) {
  __asm__ volatile ("ltr %0" : : "r"(selector));
}

/* an entry's saved registers, as the page fault handler gets them: where
   the interrupted instruction's address is, in words */
#define ARCH_FRAME_IP 17

/* ---- fork (linux_syscalls.c) ----
   The child's first thread starts by returning from fork with 0, through
   a copy of the parent's entry frame (arch/x86_64/space.c): nothing to
   do in fork's own frame */
#define ARCH_FORK_SAVE_REGISTERS(t) arch_fork_child(t)
void arch_fork_child(void * t);

/* ---- the FPU ---- */

static inline void arch_fpu_reset(void) { __asm__ volatile ("fninit"); }

#endif
