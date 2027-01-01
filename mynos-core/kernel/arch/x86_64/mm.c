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
 * x86-64's page tables, as generic memory code asks for them (paging.h;
 * doc/decisions/x86-64.md, choice 4). Every table is reached through the
 * direct map. The kernel's gigabyte (KERNEL_VBASE, at the top:
 * doc/decisions/higher-half.md) has one page directory, whose 511 page
 * tables are made at boot, in one PDPT (entry 510) that every address
 * space points at (PML4[511]), so the kernel's mappings are the same in
 * all of them; a process's PML4[0] is all its own.
 */

#include "mem/mem.h"
#include "gdt.h"
#include "video.h"
#include "kutils.h"

paddr_t kernel_pml4, kernel_pd, kernel_pdpt;

static paddr_t new_table(void)
{
  paddr_t p = (paddr_t)pmem_findAFreePhysicalPage() << 12;
  if (p == 0) return 0;                   /* none free (page 0 is never) */
  pmem_set(p >> 12);
  kbzero(PHYS_TO_VIRT(p), PAGE_SIZE);
  return p;
}

/* the entry of [va] in the space [top], the tables on the way made;
   NULL if a table could not be (no free frame) */
pte_t * arch_pte_make_in(paddr_t top, vaddr_t va)
{
  pte_t * t = PHYS_TO_VIRT(top & ~0xFFFUL);
  int shift;
  for (shift = 39; shift > 12; shift -= 9) {
    pte_t * e = &t[(va >> shift) & 511];
    if (!(*e & PF_PRESENT)) {
      paddr_t n = new_table();
      if (n == 0) return NULL;            /* out of memory */
      *e = n | PF_PRESENT | PF_READWRITE | PF_USER;
    }
    t = PHYS_TO_VIRT(PTE_FRAME(*e));
  }
  return &t[(va >> 12) & 511];
}

pte_t * arch_pte_make(vaddr_t va)
{
  return arch_pte_make_in(arch_cr3(), va);
}

void x86_pat_init(void);                       /* gdt.c */

/* the kernel's space at boot: its page directory and all its page
   tables, the boot's pages and the modules mapped in its gigabyte at
   their physical address plus KERNEL_VBASE (BOOT_VA), the direct map kept
   (start.asm's), and the switch to these tables: nothing of the low half
   is mapped any more (start.asm's identity map of the first gigabyte, the
   boot's, gone) */
void arch_init_kernel_space(uint32_t first_free_phy_page, const paddr_t * start,
			    const uint32_t * len, int n)
{
  paddr_t pdpt, page;
  extern char boot_pml4[];                       /* start.asm's */
  pte_t * pd, * pml4, * boot = PHYS_TO_VIRT((paddr_t)((vaddr_t)boot_pml4 - KERNEL_VBASE));
  int i;

  kernel_pml4 = new_table();
  pdpt = kernel_pdpt = new_table();
  kernel_pd = new_table();
  pml4 = PHYS_TO_VIRT(kernel_pml4);
  pml4[511] = pdpt | PF_PRESENT | PF_READWRITE | PF_USER;
  pml4[256] = boot[256];                         /* the direct map */
  /* the direct map past start.asm's first 4 GB, to the RAM's end (boot.c:
     a PC's memory map, mynos-gx3x.1): a page directory of 2 MB pages for
     each gigabyte more, in the PDPT every space shares; made before any
     frame up there is given (the allocator gives the lowest first) */
  {
    pte_t * dpdpt = PHYS_TO_VIRT(boot[256] & ~0xFFFUL);
    paddr_t gb, last = (((paddr_t)__total_phy_pages << 12) + (1UL << 30) - 1) >> 30;
    for (gb = 4; gb < last && gb < 512; gb++) {
      paddr_t t;
      pte_t * d;
      int k;
      if (dpdpt[gb] & PF_PRESENT) continue;      /* (the framebuffer's: fbcon.c) */
      t = new_table();
      if (!t) KPANIC("no frame for the direct map");
      d = PHYS_TO_VIRT(t);
      for (k = 0; k < 512; k++)
        d[k] = ((gb << 30) + ((paddr_t)k << 21)) | PF_PRESENT | PF_READWRITE | 0x80;   /* 2 MB */
      dpdpt[gb] = t | PF_PRESENT | PF_READWRITE;
    }
  }
  ((pte_t *)PHYS_TO_VIRT(pdpt))[(KERNEL_VBASE >> 30) & 511] = kernel_pd | PF_PRESENT | PF_READWRITE | PF_USER;
  pd = PHYS_TO_VIRT(kernel_pd);
  printk("Allocating the kernel's 511 page tables...");
  for (i = 0; i < 511; i++)                      /* the last: unused */
    pd[i] = new_table() | PF_PRESENT | PF_READWRITE;
  printk(" done\n");

  /* the boot's pages, at BOOT_VA (page 0 too: the BIOS's data, the
     processors' trampoline; read through the direct map, but kept where
     they were); the kernel's pages at those addresses are taken */
  for (page = 0; page < first_free_phy_page; page++)
    *arch_pte_make_in(kernel_pml4, BOOT_VA(page << 12)) = (page << 12) | PF_PRESENT | PF_READWRITE;
  for (i = 0; i < n; i++)
    for (page = start[i] >> 12; page <= (start[i] + len[i] - 1) >> 12; page++)
      *arch_pte_make_in(kernel_pml4, BOOT_VA(page << 12)) = (page << 12) | PF_PRESENT | PF_READWRITE;

  __asm__ volatile ("movq %0, %%cr3" : : "r"(kernel_pml4) : "memory");
  _init_gdt();
  x86_pat_init();                                /* PF_WC: gdt.c */
}

/* a fresh frame, reached through the direct map: no window needed */
void * arch_cow_window(paddr_t * phys)
{
  *phys = (paddr_t)pmem_findAFreePhysicalPage() << 12;
  if (*phys == 0) return NULL;            /* none free (page 0 is never) */
  pmem_set(*phys >> 12);
  return PHYS_TO_VIRT(*phys);
}
