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
 * x86-64's page tables (doc/decisions/x86-64.md, choice 4): four levels
 * (PML4, PDPT, PD, PT) of 512 entries, 4 KB pages; the kernel reaches any
 * of them through the direct map, never through a recursive entry.
 */

#ifndef __PAGING_H__
#define __PAGING_H__

typedef uint64_t pte_t;
#define PTE_FRAME(E)     ((paddr_t)((E) & 0x000FFFFFFFFFF000ULL))
#define PTE_FLAGS(E)     ((E) & (0xFFFULL | (1ULL << 63)))
/* never executed: bit 63 (NX), once start.asm turned EFER.NXE on; 0 on a
   processor without it (arch_pte_nx: arch_init_nx, from EFER) */
extern pte_t arch_pte_nx;
#define PF_NX            arch_pte_nx
#define PAGES_PER_TABLE  512

#define PHYS_TO_VIRT(P)  ((void *)((paddr_t)(P) + DIRECT_MAP))

/* the kernel's pages: its gigabyte but the last 2 MB (the windows'),
   numbered from the top of the 32-bit range (LP_ADDR sign-extends them
   into KERNEL_VBASE's gigabyte: mem/mem.h); the processes' from 64 KB */
#define ARCH_KERNEL_FIRST_PAGE 0xFFF80000UL
#define ARCH_KERNEL_LAST_PAGE  (ARCH_KERNEL_FIRST_PAGE + \
                                ((0x40000000UL - 0x200000UL - 0x1000UL) >> 12))
#define ARCH_USER_FIRST_PAGE   USERMINPAGE

static inline paddr_t arch_cr3(void)
{
  paddr_t v;
  __asm__ volatile ("movq %%cr3, %0" : "=r"(v));
  return v;
}

/* the entry of [va] in the address space whose top table is [top]; NULL
   if a table on the way does not exist */
static inline pte_t * arch_pte_in(paddr_t top, vaddr_t va)
{
  /* (level by level, not a loop: several walks in each message and fault) */
  pte_t * t = PHYS_TO_VIRT(top & ~0xFFFUL), e;
  if (!((e = t[(va >> 39) & 511]) & 1)) return NULL;
  t = PHYS_TO_VIRT(PTE_FRAME(e));
  if (!((e = t[(va >> 30) & 511]) & 1)) return NULL;
  t = PHYS_TO_VIRT(PTE_FRAME(e));
  if (!((e = t[(va >> 21) & 511]) & 1)) return NULL;
  t = PHYS_TO_VIRT(PTE_FRAME(e));
  return &t[(va >> 12) & 511];
}

static inline pte_t * arch_pte(vaddr_t va)
{
  return arch_pte_in(arch_cr3(), va);
}

static inline paddr_t arch_virt_to_phys(vaddr_t va)
{
  pte_t * e = arch_pte(va);
  return e ? PTE_FRAME(*e) | (va & 0xFFF) : 0;
}

/* arch/x86_64/mm.c */
pte_t * arch_pte_make(vaddr_t va);
pte_t * arch_pte_make_in(paddr_t top, vaddr_t va);
void arch_init_kernel_space(uint32_t first_free_phy_page, const paddr_t * start,
			    const uint32_t * len, int n);
void * arch_cow_window(paddr_t * phys);


/* an entry written (mem/, the pager, the loader, fork, IPC's pages): a
   store, and its page table's count of entries with a user frame kept
   (ppagedes_t's used, space.c): what __OS_residentPages sums, instead
   of reading every entry of every table under the big lock (~2 ms in
   Wine's space, at each getrusage and ps: mynos-1ryo). Every write of a
   process's entry goes through here; an architecture whose entries carry
   more than MyNOS's bits sets them in its own (aarch64) */
void pte_set(pte_t * p, pte_t v);
/* the pager's clock: the page's use, its writes, forgotten */
/* (atomically: another processor's walk may set the other bit meanwhile) */
static inline void pte_mark_old(pte_t * p) { __atomic_fetch_and(p, ~(pte_t)0x20, __ATOMIC_SEQ_CST); }    /* accessed */
static inline void pte_mark_clean(pte_t * p) { __atomic_fetch_and(p, ~(pte_t)0x40, __ATOMIC_SEQ_CST); }  /* dirty */
/* a fault on an entry that allows the access: the hardware keeps these
   bits itself, nothing to do (AArch64 keeps them by faults) */
static inline void pte_fault_fixup(pte_t * p, int write) { (void)p; (void)write; }

#endif
