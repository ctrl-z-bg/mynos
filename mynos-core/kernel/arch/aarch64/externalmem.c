/*
  MyNOS
  Copyright (C) 2002-2004, 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * Another process's memory on AArch64, as on x86-64 (doc/decisions/
 * x86-64.md): its page tables through the direct map, no window. __OS_mapPagesTo is the
 * i386's logic (arch/i386/externalmem.c): pages of the caller given to
 * another process, copy-on-write or shared (IPC's long messages).
 */

#include "global.h"
#include "mem/mem.h"
#include "mem/externalmem.h"
#include "mem/regions.h"
#include "process.h"
#include "tss.h"
#include "mynos.h"

static paddr_t space_of(pid_t pid)
{
  return THREAD_SPACE(proc(pid)->tss);
}

static void setExternal(pid_t pid, vaddr_t va, paddr_t frame, pte_t flags)
{
  pte_set(arch_pte_make_in(space_of(pid), va), frame | flags);
}

/* the sender's page given to the receiver [pid], into its new region
   (read-write, never executed): its frame copy-on-write on both sides
   (a read-only page of the sender's stays so: a write there is refused,
   a copy-on-write mark is a writable region's), a copy of a shared page,
   a page not touched yet as one; or (MYNOS_IPC_SHARED) the frame shared,
   writable on both sides, cached for the receiver unless the sender asks
   for its own (MYNOS_IPC_UNCACHED) */
static int32_t mapPageTo(pid_t pid, vaddr_t sender, vaddr_t receiver, uint32_t mode)
{
  pte_t * pte = arch_pte(sender);
  pte_t rw = mem_protFlags(RG_READ | RG_WRITE);
  paddr_t frame;
  if (!(mode & MYNOS_IPC_SHARED)) {
    if (*pte & PF_SHARED) {
      setExternal(pid, receiver, __mem_copyPageToCOWSpace(sender), rw | PF_PRESENT);
      return 0;
    }
    if (*pte & PF_LOGICAL_PRESENT) {
      setExternal(pid, receiver, 0, rw | PF_LOGICAL_PRESENT);
      return 0;
    }
    if (*pte & PF_READWRITE) {
      pte_set(pte, (*pte | PF_COW) & ~(pte_t)PF_READWRITE);
      INVALIDATE_THE_CACHE(sender);
    }
    frame = PTE_FRAME(*pte);
    pmem_set(frame >> 12);
    setExternal(pid, receiver, frame, (rw & ~(pte_t)PF_READWRITE) | PF_COW | PF_PRESENT);
  } else {
    if (*pte & PF_LOGICAL_PRESENT) __mem_allocateOnUse(sender);
    if (*pte & PF_COW) __mem_cowManager(sender);
    pte = arch_pte(sender);
    if (!(*pte & PF_SHARED)) {
      pte_set(pte, *pte | PF_SHARED);
      INVALIDATE_THE_CACHE(sender);
    }
    frame = PTE_FRAME(*pte);
    pmem_set(frame >> 12);
    if (mode & MYNOS_IPC_UNCACHED) rw |= *pte & PF_UNCACHED;
    setExternal(pid, receiver, frame, rw | PF_SHARED | PF_PRESENT);
  }
  return 0;
}

int32_t __OS_mapPagesTo(pid_t pid, uint32_t lpage, uint32_t npages, uint32_t mode)
{
  uint32_t newLPage, i;
  for (i = 0; i < npages; i++) {
    pte_t * e;
    /* (the process's own, with access; shared, writable) */
    if (!__mem_sendablePage(lpage + i, (mode & MYNOS_IPC_SHARED) != 0))
      return MYNOS_ERR_INVALID;
    /* (a committed page never touched: its entry made first) */
    e = __mem_userPage(LP_ADDR(lpage + i));
    if (e == NULL || *e == 0 || IS_PAGER_ENTRY(*e)) return MYNOS_ERR_INVALID;
  }
  newLPage = rg_alloc(&(proc(pid)->regions), npages, RG_COMMITTED, RG_READ | RG_WRITE, 0);
  if (newLPage < USERMINPAGE) return MYNOS_ERR_FULL;
  for (i = 0; i < npages; i++)
    mapPageTo(pid, LP_ADDR(lpage + i), LP_ADDR(newLPage + i), mode);
  return newLPage;
}

uint32_t * __mem_mapFrame(uint32_t phyPage, uint32_t * saved)
{
  return PHYS_TO_VIRT((paddr_t)phyPage << 12);
}

void __mem_unmapFrame(uint32_t saved) { }

pte_t * __mem_externalPTE(pid_t pid, vaddr_t laddr)
{
  return arch_pte_in(space_of(pid), laddr);
}

void __mem_setExternalPTE(pid_t pid, vaddr_t laddr, pte_t entry)
{
  pte_set(arch_pte_make_in(space_of(pid), laddr), entry);
}
