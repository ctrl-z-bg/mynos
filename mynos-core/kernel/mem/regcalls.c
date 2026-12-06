/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

/*
 * The calls on a process's regions (doc/decisions/address-space-regions.md):
 * reserve, commit, decommit, protect, discard, release; MyNOS's own (the
 * native call 43) and Linux's (mmap, mprotect, madvise, munmap, mremap:
 * linux_syscalls.c) on them. The current process's regions, always.
 *
 * The map says what each page is; these calls change the map first
 * (what can fail, a region split without memory for it, fails before
 * anything changed), then the page-table entries: those of pages whose
 * contents go are dropped, their frames' references with them.
 *
 * A protection is kept in the map; until protections are enforced (the
 * decision's step 3) every committed page is read-write, as before.
 * Regions marked RG_KERNEL (the kernel's in the process's space) are
 * not the process's to change; those marked RG_MAPPED (given frames: a
 * device's, DMA, the pager's) keep their contents: no decommit, no
 * discard.
 */

#include "mem.h"
#include "physicalmem.h"
#include "regions.h"
#include "regcalls.h"
#include "externalmem.h"
#include "../process.h"
#include "mynos.h"

#define MAP (&processTable[currProcess]->regions)

/* the entries of npages pages from first dropped: each frame's
   reference let go after every processor has forgotten the entry (a
   thread of the process on another processor writes no more into a
   frame that may be another's next). A missing page table: its pages
   skipped at once (a reservation of gigabytes has none). keepShared:
   the pages shared with other processes left as they are (a discard of
   shared memory keeps its contents, as Linux's) */
static void dropEntries(uint32_t first, uint32_t npages, int keepShared)
{
  uint32_t page = first, end = first + npages;
  while (page < end) {
    vaddr_t addr = (vaddr_t)page << 12;
    pte_t * pte = arch_pte(addr), e;
    if (pte == NULL) {
      page = (page / PAGES_PER_TABLE + 1) * PAGES_PER_TABLE;
      continue;
    }
    e = *pte;
    if (e != 0 && !(keepShared && (e & PF_PRESENT) && (e & PF_SHARED))) {
      pte_set(pte, 0);
      INVALIDATE_THE_CACHE(addr);
      if (e & PF_PRESENT) pmem_unset(PTE_FRAME(e) >> 12);
    }
    page++;
  }
}

/* a range of the process's memory: addr on a page, size not 0 (rounded
   up to pages), all of it between USER_AREA_START and USER_AREA_END.
   0, or -EINVAL (not on a page, no size), -ENOMEM (outside) */
static long userRange(vaddr_t addr, vaddr_t size, uint32_t * first, uint32_t * npages)
{
  vaddr_t len;
  if (size == 0 || (addr & (PAGE_SIZE - 1))) return RC_EINVAL;
  len = (size + PAGE_SIZE - 1) & ~(vaddr_t)(PAGE_SIZE - 1);
  if (len < size || addr < USER_AREA_START || addr > USER_AREA_END ||
      len > USER_AREA_END - addr)
    return RC_ENOMEM;
  *first = (uint32_t)(addr >> 12);
  *npages = (uint32_t)(len >> 12);
  return 0;
}

long region_reserve(vaddr_t hint, vaddr_t size, int how, int state, int prot)
{
  uint32_t first, npages, flags;
  long r;
  if (size == 0) return RC_EINVAL;
  if (how != RC_ANYWHERE) {
    if ((r = userRange(hint, size, &first, &npages)) < 0) return r;
    if (how == RC_REPLACE) {
      /* what is there released first (Linux's MAP_FIXED): not the
         kernel's. (Without memory for the new region the range stays
         free: as Linux, a MAP_FIXED that fails may have unmapped.) */
      rg_covered(*MAP, first, npages, &flags, NULL);
      if (flags & RG_KERNEL) return RC_ENOMEM;
      if (rg_cut(MAP, first, npages) < 0) return RC_ENOMEM;
      dropEntries(first, npages, 0);
    }
    if (rg_insert(MAP, first, npages, state, prot, 0) < 0)
      return how == RC_FIXED ? RC_EEXIST : RC_ENOMEM;
    return (long)((vaddr_t)first << 12);
  }
  /* a hint: there if it is free, else anywhere */
  hint &= ~(vaddr_t)(PAGE_SIZE - 1);
  if (hint && userRange(hint, size, &first, &npages) == 0 &&
      rg_insert(MAP, first, npages, state, prot, 0) == 0)
    return (long)((vaddr_t)first << 12);
  if (size > ((vaddr_t)USERMAXPAGE << 12)) return RC_ENOMEM;
  npages = (uint32_t)((size + PAGE_SIZE - 1) >> 12);
  first = rg_alloc(MAP, npages, state, prot, 0);
  if (first < USERMINPAGE) return RC_ENOMEM;
  return (long)((vaddr_t)first << 12);
}

long region_change(int op, vaddr_t addr, vaddr_t size, int prot)
{
  uint32_t first, npages, flags, states;
  long r;
  if ((r = userRange(addr, size, &first, &npages)) < 0) return r;
  /* every page in a region (Linux: -ENOMEM, as for an address not
     mapped), none the kernel's */
  if (!rg_covered(*MAP, first, npages, &flags, &states) || (flags & RG_KERNEL))
    return RC_ENOMEM;
  switch (op) {
  case RC_COMMIT:                       /* its pages usable, with prot */
    return rg_change(MAP, first, npages, RG_COMMITTED, prot, 0, 0) < 0 ? RC_ENOMEM : 0;
  case RC_DECOMMIT:                     /* back to reserved, frames freed */
    if (flags & RG_MAPPED) return RC_EINVAL;
    if (rg_change(MAP, first, npages, RG_RESERVED, 0, 0, 0) < 0) return RC_ENOMEM;
    dropEntries(first, npages, 0);
    return 0;
  case RC_PROTECT:                      /* committed pages, a protection */
    if (states != (1u << RG_COMMITTED)) return RC_EINVAL;
    return rg_change(MAP, first, npages, RG_KEEP, prot, 0, 0) < 0 ? RC_ENOMEM : 0;
  case RC_MPROTECT:
    /* Linux's mprotect: a protection, and with access the pages
       committed (a reservation, PROT_NONE, made usable); PROT_NONE on
       committed pages keeps them, and their contents */
    return rg_change(MAP, first, npages, prot ? RG_COMMITTED : RG_KEEP, prot, 0, 0) < 0
      ? RC_ENOMEM : 0;
  case RC_DISCARD:                      /* contents dropped: zeros next */
    if (flags & RG_MAPPED) return RC_EINVAL;
    dropEntries(first, npages, 1);
    return 0;
  case RC_DONTFORK:
    return rg_change(MAP, first, npages, RG_KEEP, RG_KEEP, RG_DONTFORK, 0) < 0 ? RC_ENOMEM : 0;
  case RC_DOFORK:
    return rg_change(MAP, first, npages, RG_KEEP, RG_KEEP, 0, RG_DONTFORK) < 0 ? RC_ENOMEM : 0;
  case RC_CHECK:                        /* (madvise's hints: mapped?) */
    return 0;
  }
  return RC_EINVAL;
}

long region_release(vaddr_t addr, vaddr_t size, int strict)
{
  uint32_t first, npages, flags;
  long r;
  if ((r = userRange(addr, size, &first, &npages)) < 0) return RC_EINVAL;
  /* strict (MyNOS's call): every page in a region; else (munmap) the
     free ones let be */
  if (!rg_covered(*MAP, first, npages, &flags, NULL) && strict) return RC_EINVAL;
  if (flags & RG_KERNEL) return RC_EINVAL;
  if (rg_cut(MAP, first, npages) < 0) return RC_ENOMEM;
  dropEntries(first, npages, 0);
  return 0;
}

/* a child's entries of the pages its regions do not have (the parent's
   marked RG_DONTFORK, which fork copied with the rest): dropped, their
   frames' references with them. The parent's pages, made copy-on-write
   by the fork, become writable again at their next write (one reference
   left). */
void region_forkDrop(pid_t child)
{
  region_t * r;
  for (r = processTable[currProcess]->regions; r; r = r->next) {
    uint32_t page;
    if (!(r->flags & RG_DONTFORK)) continue;
    for (page = r->bgn; page <= r->end; page++) {
      pte_t * pte = __mem_externalPTE(child, (vaddr_t)page << 12), e;
      if (pte == NULL) {                /* no table: its pages skipped */
        page = (page / PAGES_PER_TABLE + 1) * PAGES_PER_TABLE - 1;
        continue;
      }
      if ((e = *pte) == 0) continue;
      __mem_setExternalPTE(child, (vaddr_t)page << 12, 0);
      if (e & PF_PRESENT) pmem_unset(PTE_FRAME(e) >> 12);
    }
  }
}

/* the native call 43: MyNOS's own (mynos.h's MYNOS_REGION_*): reserve
   returns the first page's number; the others 0. Errors: MYNOS_ERR_* */
long _mynos_syscall_region(uint32_t op, unsigned long a, unsigned long b, unsigned long c)
{
  long r;
  if (op != MYNOS_REGION_RESERVE && op != MYNOS_REGION_DECOMMIT &&
      op != MYNOS_REGION_DISCARD && op != MYNOS_REGION_RELEASE &&
      (c & ~(unsigned long)(MYNOS_PROT_READ | MYNOS_PROT_WRITE | MYNOS_PROT_EXEC)))
    return MYNOS_ERR_INVALID;
  switch (op) {
  case MYNOS_REGION_RESERVE:
    if (c & ~(unsigned long)MYNOS_REGION_FIXED) return MYNOS_ERR_INVALID;
    r = region_reserve(a, b, (c & MYNOS_REGION_FIXED) ? RC_FIXED : RC_ANYWHERE,
                       RG_RESERVED, 0);
    if (r > 0) return (long)((vaddr_t)r >> 12);
    break;
  case MYNOS_REGION_COMMIT:   r = region_change(RC_COMMIT, a, b, (int)c); break;
  case MYNOS_REGION_DECOMMIT: r = region_change(RC_DECOMMIT, a, b, 0); break;
  case MYNOS_REGION_PROTECT:  r = region_change(RC_PROTECT, a, b, (int)c); break;
  case MYNOS_REGION_DISCARD:  r = region_change(RC_DISCARD, a, b, 0); break;
  case MYNOS_REGION_RELEASE:  r = region_release(a, b, 1); break;
  default: return MYNOS_ERR_INVALID;
  }
  if (r == RC_ENOMEM) return MYNOS_ERR_FULL;
  if (r == RC_EEXIST) return MYNOS_ERR_BUSY;
  if (r < 0) return MYNOS_ERR_INVALID;
  return 0;
}
