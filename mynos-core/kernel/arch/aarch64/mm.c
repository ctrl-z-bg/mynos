/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The kernel's space on AArch64 (doc/decisions/aarch64.md, choice 4), as
   x86-64's mm.c: its top table, the gigabyte's level-1 and level-2
   tables shared by every process, the boot's pages and the modules at
   linear == MyNOS's physical. TTBR1 (the direct map, the devices) stays
   start.S's. */

#include "global.h"
#include "mem/mem.h"
#include "video.h"
#include "kutils.h"

/* the kernel's TTBR0 table (empty: the low half is the processes'), its
   page directory (TTBR1's, at KERNEL_VBASE) */
paddr_t kernel_pml4, kernel_pd;

/* a table entry: the next table's real address, valid, a table */
pte_t arch_table_entry(paddr_t table)
{
  return table | ARCH_RAM_BIT | PTE_VALID | PTE_PAGE;
}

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
  pte_t * t = PHYS_TO_VIRT(((va >> 63) ? ARCH_KERNEL_TOP : top) & ~0xFFFUL);   /* (TTBR1's: paging.h) */
  int shift;
  for (shift = 39; shift > 12; shift -= 9) {
    pte_t * e = &t[(va >> shift) & 511];
    if (!(*e & PTE_VALID)) {
      paddr_t n = new_table();
      if (n == 0) return NULL;            /* out of memory */
      /* (its zeros seen by every processor's walks before the entry
         that leads to it, as pte_set's contents: mynos-xp1a) */
      __asm__ volatile ("dsb ishst" : : : "memory");
      *e = arch_table_entry(n);
    }
    t = PHYS_TO_VIRT(PTE_FRAME(*e));
  }
  return &t[(va >> 12) & 511];
}

pte_t * arch_pte_make(vaddr_t va)
{
  return arch_pte_make_in(arch_cr3(), va);
}

void arch_switch_space(paddr_t top)
{
  __asm__ volatile ("dsb ish; msr ttbr0_el1, %0; isb; tlbi vmalle1; dsb nsh; isb"
                    : : "r"(top | ARCH_RAM_BIT) : "memory");
}

/* a boot page at BOOT_VA in the kernel's page directory [pd] (whose 511
   page tables exist), written through the directory itself: TTBR1's
   entry for the kernel's gigabyte still leads to start.S's 2 MB blocks */
static void map_boot_page(pte_t * pd, paddr_t page)
{
  vaddr_t va = BOOT_VA(page << 12);
  pte_t * pt;
  if (((va >> 21) & 511) >= 511) return;           /* (past the kernel's pages: none) */
  pt = PHYS_TO_VIRT(PTE_FRAME(pd[(va >> 21) & 511]));
  pte_set(&pt[(va >> 12) & 511], (page << 12) | PF_PRESENT | PF_READWRITE);
}

/* the kernel's space at boot (doc/decisions/higher-half.md): its page
   directory and all its page tables, the boot's pages and the modules
   mapped at BOOT_VA; then TTBR1's entry for the kernel's gigabyte
   (pt_l1_dev's 510) given to it, and TTBR0 an empty table of the
   kernel's own: nothing of the low half mapped (start.S's identity map,
   pt_l0_lo, kept for the other processors' first instructions) */
void arch_init_kernel_space(uint32_t first_free_phy_page, const paddr_t * start,
			    const uint32_t * len, int n)
{
  extern pte_t pt_l1_dev[];
  paddr_t page;
  pte_t * pd, entry;
  int i;
  kernel_pml4 = new_table();
  kernel_pd = new_table();
  pd = PHYS_TO_VIRT(kernel_pd);
  printk("Allocating the kernel's 511 page tables...");
  for (i = 0; i < 511; i++)                      /* the last: unused */
    pd[i] = arch_table_entry(new_table());
  printk(" done\n");
  for (page = 0; page < first_free_phy_page; page++) map_boot_page(pd, page);
  for (i = 0; i < n; i++)
    for (page = start[i] >> 12; page <= (start[i] + len[i] - 1) >> 12; page++)
      map_boot_page(pd, page);
  /* the same pages, now by 4 KB: the entry and the TLB's forgetting in one
     sequence, as the switch of TTBR0 just below (and before this move) */
  entry = arch_table_entry(kernel_pd);
  __asm__ volatile ("dsb ishst; str %0, [%1]; dsb ish; tlbi vmalle1; dsb ish; isb"
                    : : "r"(entry), "r"(&pt_l1_dev[(KERNEL_VBASE >> 30) & 511]) : "memory");
  arch_switch_space(kernel_pml4);
}

/* a fresh frame, reached through the direct map */
void * arch_cow_window(paddr_t * phys)
{
  *phys = (paddr_t)pmem_findAFreePhysicalPage() << 12;
  if (*phys == 0) return NULL;            /* none free (page 0 is never) */
  pmem_set(*phys >> 12);
  return PHYS_TO_VIRT(*phys);
}
