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
 * A protection is kept in the map, and the pages' entries follow it
 * (the decision's step 3): read-only pages are not written, pages never
 * executed are not run (PF_NX: not on the i386, whose paging cannot
 * tell), and pages with no access keep their frames in entries not
 * present (PF_NOACCESS), their contents back with access. Linux's
 * rules, so that what runs there runs here: a page may be writable and
 * executable at once, if asked for (the owner's choice, 2026-12-07:
 * no strict W^X). A page shared copy-on-write (fork, IPC) is writable
 * only in a writable region: a protection taken away drops its
 * copy-on-write mark, one given back sets it again where the frame is
 * not this page's alone.
 *
 * Regions marked RG_KERNEL (the kernel's in the process's space) are
 * not the process's to change; those marked RG_MAPPED (given frames: a
 * device's, DMA, the pager's) keep their contents: no decommit, no
 * discard; those marked RG_NOWRITE (a file opened read-only) are never
 * made writable (-EACCES, as Linux).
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
   frame that may be another's next). In batches: up to DROP_BATCH
   entries cleared, one flush of the TLBs for their range (one IPI round
   on SMP, not one a page: mynos-ju9p; V8 decommits and discards 64
   pages and more at a time, often), then their frames let go. A
   missing page table: its pages skipped at once (a reservation of
   gigabytes has none). keepShared: the pages shared with other
   processes left as they are (a discard of shared memory keeps its
   contents, as Linux's) */
#define DROP_BATCH 128
static void dropEntries(uint32_t first, uint32_t npages, int keepShared)
{
  uint32_t page = first, end = first + npages, low = 0, high = 0, n = 0, nframes = 0, i;
  paddr_t frames[DROP_BATCH];
  while (page < end) {
    vaddr_t addr = (vaddr_t)page << 12;
    pte_t * pte = arch_pte(addr), e;
    if (pte == NULL) {
      page = (page / PAGES_PER_TABLE + 1) * PAGES_PER_TABLE;
      continue;
    }
    e = *pte;
    if (e != 0 && !(keepShared && HAS_FRAME(e) && (e & PF_SHARED))) {
      pte_set(pte, 0);
      if (!n++) low = page;
      high = page;
      if (HAS_FRAME(e)) frames[nframes++] = PTE_FRAME(e);
    }
    page++;
    /* (a batch full, or the last page: flushed, then its frames freed) */
    if (n && (nframes == DROP_BATCH || page >= end)) {
      arch_flush_range((vaddr_t)low << 12, high - low + 1);
      for (i = 0; i < nframes; i++) pmem_unset(frames[i] >> 12);
      n = nframes = 0;
    }
  }
  if (n) {                              /* (the end after a missing table) */
    arch_flush_range((vaddr_t)low << 12, high - low + 1);
    for (i = 0; i < nframes; i++) pmem_unset(frames[i] >> 12);
  }
}

/* the entries of npages pages from first made as the protection prot
   (their regions' new one) says: a page not touched yet gets its new
   bits (none: no entry, nothing to keep); one with a frame keeps it,
   present with access, PF_NOACCESS without. Writable: a frame that is
   not this page's alone (fork, IPC) copy-on-write, shared memory
   writable; not writable: neither (no copy at a write: the write is
   refused). Made executable on AArch64: the frame's code seen by the
   instruction fetches (what the process wrote, cleaned from the data
   cache). Then every processor's translations of the pages changed
   forgotten, at once (arch_flush_range) */
static void applyProtection(uint32_t first, uint32_t npages, int prot)
{
  uint32_t page = first, end = first + npages, low = 0, high = 0, changed = 0;
  pte_t flags = prot ? mem_protFlags(prot) : 0;
  /* what an entry with a frame keeps: shared, a device's, uncached, used
     and written (the pager writes a written page back) */
  const pte_t keep = PF_SHARED | PF_DEVICE | PF_UNCACHED | PF_ACCESSED | PF_DIRTY;
  while (page < end) {
    vaddr_t addr = (vaddr_t)page << 12;
    pte_t * pte = arch_pte(addr), e, n;
    if (pte == NULL) {
      page = (page / PAGES_PER_TABLE + 1) * PAGES_PER_TABLE;
      continue;
    }
    e = *pte;
    /* (nothing there; the kernel's) */
    if (e == 0 || !(e & PF_USER)) {
      page++;
      continue;
    }
    if (IS_PAGER_ENTRY(e))              /* the pager's, not given yet: */
      n = (e & ~(pte_t)PF_READWRITE) |  /* its token's writable bit */
        ((prot & RG_WRITE) ? PF_READWRITE : 0);
    else if (!HAS_FRAME(e))             /* not touched yet */
      n = prot ? flags | PF_LOGICAL_PRESENT : 0;
    else if (!prot)                     /* no access: the frame kept */
      n = IS_NOACCESS_ENTRY(e) ? e
        : PTE_FRAME(e) | PF_USER | (e & keep) | PF_NOACCESS;
    else {
      paddr_t f = PTE_FRAME(e);
      n = f | PF_PRESENT | (flags & ~(pte_t)PF_READWRITE) | (e & keep);
      if (prot & RG_WRITE) {
        if ((e & PF_SHARED) || pmem_countref(f >> 12) == 1) n |= PF_READWRITE;
        else n |= PF_COW;
      }
      if ((prot & RG_EXEC) && !((e & PF_PRESENT) && !(e & PF_NX)))
        arch_sync_icache_frame(f);
    }
    if (n != e) {
      pte_set(pte, n);
      if (!changed++) low = page;
      high = page;
    }
    page++;
  }
  if (changed) arch_flush_range((vaddr_t)low << 12, high - low + 1);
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
      rg_covered(MAP, first, npages, &flags, NULL);
      if (flags & RG_KERNEL) return RC_ENOMEM;
      if (rg_cut(MAP, first, npages) < 0) return RC_ENOMEM;
      dropEntries(first, npages, 0);
    }
    if (rg_insert(MAP, first, npages, state, prot, 0) < 0)
      return how == RC_FIXED ? RC_EEXIST : RC_ENOMEM;
    return (long)first;
  }
  /* a hint: there if it is free, else anywhere */
  hint &= ~(vaddr_t)(PAGE_SIZE - 1);
  if (hint && userRange(hint, size, &first, &npages) == 0 &&
      rg_insert(MAP, first, npages, state, prot, 0) == 0)
    return (long)first;
  if (size > ((vaddr_t)USERMAXPAGE << 12)) return RC_ENOMEM;
  npages = (uint32_t)((size + PAGE_SIZE - 1) >> 12);
  first = rg_alloc(MAP, npages, state, prot, 0);
  if (first < USERMINPAGE) return RC_ENOMEM;
  return (long)first;
}

long region_change(int op, vaddr_t addr, vaddr_t size, int prot)
{
  uint32_t first, npages, flags, states;
  long r;
  if ((r = userRange(addr, size, &first, &npages)) < 0) return r;
  /* every page in a region (Linux: -ENOMEM, as for an address not
     mapped), none the kernel's */
  if (!rg_covered(MAP, first, npages, &flags, &states) || (flags & RG_KERNEL))
    return RC_ENOMEM;
  /* (a file opened read-only: never writable) */
  if ((op == RC_COMMIT || op == RC_PROTECT || op == RC_MPROTECT) &&
      (prot & RG_WRITE) && (flags & RG_NOWRITE))
    return RC_EACCES;
  switch (op) {
  case RC_COMMIT:                       /* its pages usable, with prot */
    if (rg_change(MAP, first, npages, RG_COMMITTED, prot, 0, 0) < 0) return RC_ENOMEM;
    if (states & (1u << RG_COMMITTED)) applyProtection(first, npages, prot);
    return 0;
  case RC_DECOMMIT:                     /* back to reserved, frames freed */
    if (flags & RG_MAPPED) return RC_EINVAL;
    if (rg_change(MAP, first, npages, RG_RESERVED, 0, 0, 0) < 0) return RC_ENOMEM;
    dropEntries(first, npages, 0);
    return 0;
  case RC_PROTECT:                      /* committed pages, a protection */
    if (states != (1u << RG_COMMITTED)) return RC_EINVAL;
    if (rg_change(MAP, first, npages, RG_KEEP, prot, 0, 0) < 0) return RC_ENOMEM;
    applyProtection(first, npages, prot);
    return 0;
  case RC_MPROTECT:
    /* Linux's mprotect: a protection, and with access the pages
       committed (a reservation, PROT_NONE, made usable); PROT_NONE on
       committed pages keeps them, and their contents */
    if (rg_change(MAP, first, npages, prot ? RG_COMMITTED : RG_KEEP, prot, 0, 0) < 0)
      return RC_ENOMEM;
    if (states & (1u << RG_COMMITTED)) applyProtection(first, npages, prot);
    return 0;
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
  if (!rg_covered(MAP, first, npages, &flags, NULL) && strict) return RC_EINVAL;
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
  for (r = processTable[currProcess]->regions.first; r; r = r->next) {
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
      if (HAS_FRAME(e)) pmem_unset(PTE_FRAME(e) >> 12);
    }
  }
}

/* the native call 43: MyNOS's own (mynos.h's MYNOS_REGION_*), the
   regions' mechanism; Linux's memory calls are libmynos's functions over
   it (mynos-lib/src/linux.c), never the kernel's. op, and its arguments:
     RESERVE  hint, size, flags (FIXED: there or not at all; REPLACE: there,
              what was there released, in the same call; COMMITTED(prot):
              committed too, with prot: mmap in one call): the first page's
              number
     COMMIT   addr, size, prot: reserved or committed pages usable
     DECOMMIT addr, size: back to reserved, their frames freed
     PROTECT  addr, size, prot: committed pages given prot; reserved ones
              only none (they stay reserved)
     DISCARD  addr, size: contents dropped, zeros at the next touch
     RELEASE  addr, size, flags (ANY: the free pages among them let be)
     INHERIT  addr, size, inherit: whether a child gets them (fork)
     QUERY    addr, size: 0 if every page is in a region, else FULL
   0 (RESERVE: the page), or MYNOS_ERR_*: FULL (no room, or pages not
   mapped), BUSY (FIXED on taken pages), DENY (a file's pages opened
   read-only made writable), INVALID (anything else) */
long _mynos_syscall_region(uint32_t op, unsigned long a, unsigned long b, unsigned long c)
{
  const unsigned long prots = MYNOS_PROT_READ | MYNOS_PROT_WRITE | MYNOS_PROT_EXEC;
  long r;
  switch (op) {
  case MYNOS_REGION_RESERVE:
    if (c & ~(MYNOS_REGION_FIXED | MYNOS_REGION_REPLACE | MYNOS_REGION_COMMITTED(prots)) ||
        (c & MYNOS_REGION_FIXED && c & MYNOS_REGION_REPLACE))
      return MYNOS_ERR_INVALID;
    r = region_reserve(a, b, (c & MYNOS_REGION_FIXED) ? RC_FIXED :
                       (c & MYNOS_REGION_REPLACE) ? RC_REPLACE : RC_ANYWHERE,
                       (c & MYNOS_REGION_COMMITTED(prots)) ? RG_COMMITTED : RG_RESERVED,
                       (int)((c & MYNOS_REGION_COMMITTED(prots)) / MYNOS_REGION_COMMITTED(1)));
    if (r > 0) return r;                /* (its first page) */
    break;
  case MYNOS_REGION_COMMIT:
    if (c & ~prots) return MYNOS_ERR_INVALID;
    r = region_change(RC_COMMIT, a, b, (int)c);
    break;
  case MYNOS_REGION_DECOMMIT: r = region_change(RC_DECOMMIT, a, b, 0); break;
  case MYNOS_REGION_PROTECT:
    if (c & ~prots) return MYNOS_ERR_INVALID;
    /* (none: reserved pages may be among them, and stay so) */
    r = region_change(c ? RC_PROTECT : RC_MPROTECT, a, b, (int)c);
    break;
  case MYNOS_REGION_DISCARD:  r = region_change(RC_DISCARD, a, b, 0); break;
  case MYNOS_REGION_RELEASE:
    if (c & ~(unsigned long)MYNOS_REGION_ANY) return MYNOS_ERR_INVALID;
    r = region_release(a, b, !(c & MYNOS_REGION_ANY));
    break;
  case MYNOS_REGION_INHERIT:  r = region_change(c ? RC_DOFORK : RC_DONTFORK, a, b, 0); break;
  case MYNOS_REGION_QUERY:    r = region_change(RC_CHECK, a, b, 0); break;
  default: return MYNOS_ERR_INVALID;
  }
  if (r == RC_ENOMEM) return MYNOS_ERR_FULL;
  if (r == RC_EEXIST) return MYNOS_ERR_BUSY;
  if (r == RC_EACCES) return MYNOS_ERR_DENY;
  if (r < 0) return MYNOS_ERR_INVALID;
  return 0;
}
