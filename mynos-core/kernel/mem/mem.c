/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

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

#define NEWMEM

#include "mem.h"
#include "video.h"
#include "kutils.h"
#include "process.h"
#include "sched.h"
#include "physicalmem.h"
#include "fault.h"

byte_t * __memory_bitmap;
uint32_t __memory_bitmap_size;
uint32_t __number_of_free_physical_pages;
uint32_t __total_phy_pages;

static void __cowManager(pte_t * pte, vaddr_t addr);
static void __allocateOnUse(pte_t * pte, vaddr_t addr);


/* Physical ranges already in use at boot outside the first 4MB (the
   multiboot modules), registered by mynos_main before init_memory so that
   no allocation can reuse them. */
#define MAX_BOOT_RESERVED 32
static paddr_t boot_reserved_start[MAX_BOOT_RESERVED];
static uint32_t boot_reserved_len[MAX_BOOT_RESERVED];
static uint32_t n_boot_reserved = 0;

void mem_reserveAtBoot(paddr_t start, uint32_t len) {
  if (n_boot_reserved < MAX_BOOT_RESERVED && len > 0) {
    boot_reserved_start[n_boot_reserved] = start;
    boot_reserved_len[n_boot_reserved] = len;
    n_boot_reserved++;
  }
}

/* The DMA area (mynos-7jn): 64 KB of RAM below 16 MB on a 64 KB
   boundary, as ISA DMA needs (a sound card's: the 8237 reaches 16 MB, and
   a transfer does not cross 64 KB), chosen at boot where nothing was
   loaded, kept for ever, mapped for drivers by mapDmaArea. 0: none. */
uint32_t __dma_area = 0;

static int overlaps_boot_reserved(uint32_t start, uint32_t len) {
  uint32_t i;
  for (i = 0; i < n_boot_reserved; i++)
    if (start < boot_reserved_start[i] + boot_reserved_len[i] &&
	boot_reserved_start[i] < start + len)
      return 1;
  return 0;
}

/* Where: first between the kernel's page directory (1 MB to 0x105000)
   and its image (2 MB), a part of the first 4 MB that the kernel keeps
   but does not use (a bootloader may have put a small module there:
   GRUB does); else above 4 MB, below 16 MB, in pages still free (the
   modules are marked by then). */
static void reserve_dma_area(void) {
  uint32_t a, k, page;
#ifdef ARCH_NO_ISA_DMA
  return;                 /* no ISA bus, no RAM below 16 MB to give it */
#endif
  for (a = 0x110000; a + DMA_AREA_SIZE <= 0x1000000; a += DMA_AREA_SIZE) {
    if (a >= 0x200000 && a < 0x400000) continue;   /* the kernel, its stack */
    if (overlaps_boot_reserved(a, DMA_AREA_SIZE)) continue;
    if (a >= 0x400000) {
      for (k = 0; k < DMA_AREA_SIZE / PAGE_SIZE; k++) {
	page = (a >> 12) + k;
	if (__memory_bitmap[page / 8] & (1 << (page % 8))) break;
      }
      if (k < DMA_AREA_SIZE / PAGE_SIZE) continue;
      for (k = 0; k < DMA_AREA_SIZE / PAGE_SIZE; k++) pmem_set((a >> 12) + k);
    }
    __dma_area = a;
    return;
  }
}

void init_memory() {
  uint32_t i;
  uint32_t first_free_phy_page = (_asm_first_free_physical_page_address>>12);

  __total_phy_pages = (_asm_global_mem_size*256);

  __memory_bitmap = (byte_t*)BOOT_VA(__MEMORY_BITMAP_PHY_ADDRESS);
  __memory_bitmap_size = __total_phy_pages / 8;

  __number_of_free_physical_pages = __total_phy_pages;

  /* let the memory bitmap be coerent with the actual physical memory
     allocation (from 0 to _asm_first_free_physical_page_address - 1) */
  for (i = 0; i < __memory_bitmap_size; i++)  /* reset the bitmap */
    __memory_bitmap[i] = 0x0;
  for (i = 0; i < first_free_phy_page; i++)   /* set bitmap for pages already
						 allocated */
    pmem_set(i);
#ifdef ARCH_RESERVE_HOLES
  ARCH_RESERVE_HOLES();                       /* RAM's holes: never free */
#endif
  /* and for the multiboot modules (they may extend past the first 4MB) */
  for (i = 0; i < n_boot_reserved; i++) {
    uint32_t page = boot_reserved_start[i] >> 12;
    uint32_t last = (boot_reserved_start[i] + boot_reserved_len[i] - 1) >> 12;
    for (; page <= last && page < __total_phy_pages; page++)
      if (!(__memory_bitmap[page / 8] & (1 << (page % 8))))
	pmem_set(page);
  }
  //__SET_MEMORY_BITMAP_PAGE_BIT(i);
  reserve_dma_area();
#ifndef ARCH_NO_ISA_DMA
  printk("DMA area (64 KB, ISA): ");
  if (__dma_area) print_uint_hex(__dma_area); else printk("none");
  printk("\n");
#endif

  /* the kernel's own space: the architecture's (arch/ARCH/mm.c) */
  arch_init_kernel_space(first_free_phy_page, boot_reserved_start,
			 boot_reserved_len, n_boot_reserved);

  /* create the real physical memory manager*/
  pmem_createPhyMemManager();
}

void * __OS_askPages(unsigned int npages, int alloc_now, pte_t flags) {
  uint32_t page_addr;
  uint32_t last_page;
  uint32_t not_used;

#ifndef NEWMEM
  if ((flags & PF_USER) || (flags & PF_SUPERVISOR_IN_USER_SPACE)) {
    page_addr = ARCH_USER_FIRST_PAGE;
    last_page = __LAST_LINEAR_PAGE;
    flags &= (~PF_SUPERVISOR_IN_USER_SPACE); // remove, if present
  } else {
    page_addr = ARCH_KERNEL_FIRST_PAGE;
    last_page = ARCH_KERNEL_LAST_PAGE;
  }
#else
  // TO TEST THE LINEAR SPACE MAP!!!
  if ((flags & PF_USER) || (flags & PF_SUPERVISOR_IN_USER_SPACE)) {
    uint32_t start = rg_alloc(&(processTable[currProcess]->regions),
			      npages, RG_COMMITTED, RG_READ | RG_WRITE,
			      /* (the i386's thread stacks: the kernel's) */
			      (flags & PF_SUPERVISOR_IN_USER_SPACE) ? RG_KERNEL : 0);
    void * ret;
    if (start < USERMINPAGE) return NULL;   /* no room */
    flags &= (~PF_SUPERVISOR_IN_USER_SPACE); // remove, if present
    if (flags & PF_USER) flags |= PF_NX;   /* (data, never run) */
    /* the program's memory, not wanted at once: the region alone, its
       pages' entries made at their first touch (the fault handler reads
       the region: doc/decisions/address-space-regions.md) */
    if (!alloc_now && (flags & PF_USER)) return (void *)(LP_ADDR(start));
    //printk("====   "); print_uint_hex(start);
    ret = __OS_askPagesFrom((void *)(LP_ADDR(start)), npages, alloc_now, flags);
    if (ret == NULL)   /* give the linear area back */
      rg_remove(&(processTable[currProcess]->regions), start, npages);
    return ret;
  }
#endif

  /* the kernel's pages: below its last page directory entry, which stays
     empty (init_memory) */
  page_addr = ARCH_KERNEL_FIRST_PAGE;
  last_page = ARCH_KERNEL_LAST_PAGE;
  for (; page_addr + npages - 1 <= last_page; page_addr++) {
    if (__pg_free_pages_from_page(page_addr, npages, &not_used) == npages)
      return __OS_askPagesFrom((void *)(LP_ADDR(page_addr)), npages, alloc_now,
			       flags);
  }

  page_addr = 0x0;

  return (void*)0;
}

/* physical memory that is not RAM (a device's: a frame buffer), mapped
   into the current process: its address, or NULL. The pages are shared
   (PF_SHARED: a fork keeps them as they are) and never counted as RAM. */
/* the end of the RAM, all of it (main.c, from multiboot's memory map): 0
   if not told */
paddr_t mem_ram_top;

static void * map_physical(paddr_t phys, uint32_t npages, pte_t type);
void * __OS_mapPhysical(paddr_t phys, uint32_t npages) {
  return map_physical(phys, npages, PF_DEVICE);
}
void * __OS_mapPhysicalWC(paddr_t phys, uint32_t npages) {
  return map_physical(phys, npages, PF_DEVICE | PF_WC);
}
static void * map_physical(paddr_t phys, uint32_t npages, pte_t type) {
  uint32_t start, i;
  if (npages == 0 || (phys & 0xFFF))
    return NULL;
#ifdef ARCH_DEVICE_PHYS_OK
  /* the architecture's devices' addresses (aarch64: real ones, which
     RAM's numbering does not share) */
  if (!ARCH_DEVICE_PHYS_OK(phys, npages)) return NULL;
#else
  /* not RAM: below 4 GB, or (64-bit) above every RAM's end: with 4 GB and
     more, a PC's devices may have their windows up there (QEMU's 64-bit
     BARs: mynos-9bjv) */
  if ((phys >> 12) < __total_phy_pages) return NULL;
  if ((phys >> 12) + npages > 0x100000) {
    if (sizeof(paddr_t) < 8 || (phys >> 12) < 0x100000 || phys < mem_ram_top) return NULL;
  }
#endif
  start = rg_alloc(&(processTable[currProcess]->regions), npages, RG_COMMITTED, RG_READ | RG_WRITE,
                   RG_MAPPED);
  if (start < USERMINPAGE) return NULL;
  if (__OS_askPagesFrom((void *)(LP_ADDR(start)), npages, 0, PF_USER | PF_READWRITE) == NULL) {
    rg_remove(&(processTable[currProcess]->regions), start, npages);
    return NULL;
  }
  for (i = 0; i < npages; i++) {
    uint32_t page = start + i;
    pte_t * pte = arch_pte(LP_ADDR(page));
    pte_set(pte, (phys + ((paddr_t)i << 12)) | PF_USER | PF_READWRITE | PF_PRESENT | PF_SHARED |
            type | PF_NX);
    INVALIDATE_THE_CACHE(LP_ADDR(page));
  }
  return (void *)(LP_ADDR(start));
}

/* the DMA area, mapped into the current process (one reference to each
   of its pages, dropped when the process ends: the area itself keeps
   the first): its address, or NULL */
void * __OS_mapDmaArea(void) {
  uint32_t start, i, npages = DMA_AREA_SIZE / PAGE_SIZE;
  if (__dma_area == 0) return NULL;
  start = rg_alloc(&(processTable[currProcess]->regions), npages, RG_COMMITTED, RG_READ | RG_WRITE,
                   RG_MAPPED);
  if (start < USERMINPAGE) return NULL;
  if (__OS_askPagesFrom((void *)(LP_ADDR(start)), npages, 0, PF_USER | PF_READWRITE) == NULL) {
    rg_remove(&(processTable[currProcess]->regions), start, npages);
    return NULL;
  }
  for (i = 0; i < npages; i++) {
    uint32_t page = start + i;
    pte_t * pte = arch_pte(LP_ADDR(page));
    pmem_set((__dma_area >> 12) + i);
    pte_set(pte, (__dma_area + ((paddr_t)i << 12)) | PF_USER | PF_READWRITE | PF_PRESENT | PF_SHARED |
            PF_NX);
    INVALIDATE_THE_CACHE(LP_ADDR(page));
  }
  return (void *)(LP_ADDR(start));
}

#ifndef ARCH_DMA_LIMIT_PAGE
#define ARCH_DMA_LIMIT_PAGE 0xFFFFFFFFUL
#endif

/* the first of npages free pages in one piece, above 16 MB (ISA DMA keeps
   the memory below) and within the devices' reach (a Pi's first GB); 0 if
   there is none: said, with the largest free piece there, the first few
   times (mynos-9tjt: how memory is broken up) */
static uint32_t dmaPiece(uint32_t npages) {
  static int said;
  uint32_t page, run = 0, best = 0;
  for (page = 0x1000; page < __total_phy_pages && page < ARCH_DMA_LIMIT_PAGE; page++) {
    if (__memory_bitmap[page / 8] & (1 << (page % 8))) { run = 0; continue; }
    if (++run == npages) return page + 1 - npages;
    if (run > best) best = run;
  }
#ifdef ARCH_DMA_THEN_ANYWHERE
  /* (a PC's: none below 4 GB; past it, for the devices that reach there) */
  for (run = 0; page < __total_phy_pages; page++) {
    if (__memory_bitmap[page / 8] & (1 << (page % 8))) { run = 0; continue; }
    if (++run == npages) return page + 1 - npages;
    if (run > best) best = run;
  }
#endif
  if (said < 8) {
    said++;
    printk("dmaAlloc: no free piece of "); print_uint(npages);
    printk(" pages; the largest the devices reach: "); print_uint(best);
    printk(" pages ("); print_uint(__number_of_free_physical_pages); printk(" free in all)\n");
  }
  return 0;
}

/* npages of RAM for a device, mapped into the current process and zeroed:
   their address; NULL if there are none. In one physical piece; or
   scattered: any free pages, for a device with page tables of its own.
   The mapping holds the pages' only reference (pmem_set once each): the
   process's end frees them. */
void * __OS_allocDma(uint32_t npages, int uncached, int scattered) {
  uint32_t first = 0, start, i;
  /* the linear pages first: their page tables, if new, take physical
     pages, which must not be in the piece chosen next (2026-11-24: one
     was, and zeroing the piece zeroed its own page table) */
  start = rg_alloc(&(processTable[currProcess]->regions), npages, RG_COMMITTED, RG_READ | RG_WRITE,
                   RG_MAPPED);
  if (start < USERMINPAGE) return NULL;
  if (__OS_askPagesFrom((void *)(LP_ADDR(start)), npages, 0, PF_USER | PF_READWRITE) == NULL) {
    rg_remove(&(processTable[currProcess]->regions), start, npages);
    return NULL;
  }
  /* (all the pages or none: nothing else takes any meanwhile) */
  if (scattered ? npages >= __number_of_free_physical_pages : (first = dmaPiece(npages)) == 0) {
    __OS_releasePages((void *)(LP_ADDR(start)), npages, 1, 0);    /* (no frames yet: the addresses) */
    return NULL;
  }
  for (i = 0; i < npages; i++) {
    pte_t * pte = arch_pte(LP_ADDR(start + i));
    uint32_t page = scattered ? pmem_findAFreePhysicalPage() : first + i;
    if (uncached) arch_dma_uncached((paddr_t)page << 12, PAGE_SIZE);
    pmem_set(page);
    pte_set(pte, ((paddr_t)page << 12) | PF_USER | PF_READWRITE | PF_PRESENT | PF_SHARED |
                 PF_NX | (uncached ? PF_UNCACHED : 0));
    INVALIDATE_THE_CACHE(LP_ADDR(start + i));
  }
  kbzero((void *)(LP_ADDR(start)), npages * PAGE_SIZE);
  return (void *)(LP_ADDR(start));
}

void * __OS_askPagesFrom(void * pageaddr, unsigned int npages,
			 int alloc_now, pte_t flags) {
  uint32_t page;
  uint32_t first_page = (uint32_t)(((vaddr_t)pageaddr) >> 12);
  uint32_t last_page  = (first_page + npages -1);
  uint32_t new_pts_required = 0;     /* how many new page tables are
					required */
  uint32_t free_pages;

  if (npages < 1)
    return NULL;

  /* the kernel's own pages are writable (with CR0.WP its writes respect
     the R/W bit too) */
  if (!(flags & PF_USER)) flags |= PF_READWRITE;

  /* I don't check the last_page because the last linear page is already
     allocated */

  free_pages = __pg_free_pages_from_page(first_page, npages,
					 &new_pts_required);

  /* are there npages free pages? */
  if (free_pages != npages)
    return NULL;

  /* TO BE CHANGED WHEN SWAPPING WILL BE ADDED!!! */
  if (alloc_now &&
      ((npages+new_pts_required) > __number_of_free_physical_pages))
  return NULL;

  /* ok, now we're going to serve the request */
  for (page = first_page; page <= last_page; page++) {
    /* its page table made if there is none */
    pte_t * pte = arch_pte_make(LP_ADDR(page));

    if (alloc_now) {
      paddr_t frame = (paddr_t)pmem_findAFreePhysicalPage() << 12;
      pte_set(pte, frame | flags | PF_PRESENT);
      pmem_set(frame >> 12);
      /* a fresh frame reads as zeros: after a reset (shutdown -r) memory
	 holds the previous run's data, and it must not leak between
	 processes either */
      INVALIDATE_THE_CACHE(LP_ADDR(page));
      kbzero((void *)(LP_ADDR(page)), PAGE_SIZE);
    } else
      pte_set(pte, flags | PF_LOGICAL_PRESENT);
  }

  return pageaddr;
}

void * __OS_releasePages(void *pageaddr, unsigned int npages,
			 int free, int check) {
  vaddr_t addr = (vaddr_t)pageaddr;
  pte_t * pte;
  paddr_t phyaddr;
  uint32_t i;

#ifdef NEWMEM
  if (LP_OF(addr) >= USERMINPAGE && !LP_IS_KERNEL(LP_OF(addr))) { /* a program's page */
    /* (checked: every page in a region, or nothing done) */
    if (rg_remove(&(processTable[currProcess]->regions),
		  (addr >> 12), npages) != 0) {
      if (check) return NULL;
      /* part of the area is free already */
      printk("Problems releasing pages at ");
      print_uint_hex(addr);
      printk(", ");
      print_uint(npages);
      printk(" pages\n");
    }
    /* the regions said they are the process's: pages never touched have
       no entry, and need none to go */
    check = 0;
  }
#endif

  for (i = 0; i < npages; i++) {
    /* the page table entry (no table: nothing to release) */
    pte = arch_pte(addr);
    if (pte == NULL) {
      if (check) return NULL;
      addr += PAGE_SIZE;
      continue;
    }

    /* check if the page is an allocated user page */
    if (check &&
	(!((*pte & (PF_PRESENT | PF_LOGICAL_PRESENT)) || IS_PAGER_ENTRY(*pte)) ||
	 !(*pte & PF_USER)))
      return NULL;

#ifdef DEBUG
    printk(__FUNCTION__);
    printk("(process ");
    print_uint(CURRPID);
    printk("): releasing page ");
    print_uint_hex(addr);
#endif
    /* free the physical page only if the page is really allocated */
    if (free && HAS_FRAME(*pte)) {
      phyaddr = PTE_FRAME(*pte);
      pmem_unset(phyaddr>>12);
      //__RESET_MEMORY_BITMAP_PAGE_BIT(phyaddr>>12);
#ifdef DEBUG
      printk(" (phy: ");
      print_uint_hex(phyaddr);
      print_char(')');
#endif
    }
#ifdef DEBUG
    print_char('\n');
#endif

    /* let's zero the page table entry */
    pte_set(pte, 0);

    /* invalidate the cache */
    INVALIDATE_THE_CACHE(addr);
    addr += PAGE_SIZE;
  }

  return pageaddr;
}





uint32_t __pg_free_pages_from_page(uint32_t first_page, uint32_t npages,
				   uint32_t * new_pts_required) {
  uint32_t page;
  uint32_t last_page;
  uint32_t last_pt_required = 12345; /* an invalid value :) */
  uint32_t new_pts = 0;     /* how many new page tables are required */

  if (npages != 0)
    last_page = (first_page + npages -1);
  else
    last_page = __LAST_LINEAR_PAGE;

  for (page = first_page; page <= last_page; page++) {
    pte_t * pte = arch_pte(LP_ADDR(page));
    if (pte == NULL) {
      if (last_pt_required != page / PAGES_PER_TABLE) {  /* did I have already
							    added this pt? */
	last_pt_required = page / PAGES_PER_TABLE;
	new_pts++;
      }
    } else
      if ((*pte & (PF_LOGICAL_PRESENT | PF_PRESENT | PF_PAGER)) || HAS_FRAME(*pte)) { /* page is not free */
	*new_pts_required = new_pts;
	return (page - first_page);
      }
  }

  *new_pts_required = new_pts;
  return (page - first_page);
}



extern void _page_fault_handler_TRAP();
/* the entry: arch/i386/entry.c */


/* exported functions for special cases (cow, alloc-on-write) */

void __mem_cowManager(vaddr_t addr) {
  pte_t * pte = arch_pte(addr);
  __cowManager(pte, addr);
}

void __mem_allocateOnUse(vaddr_t addr) {
  pte_t * pte = arch_pte(addr);
  __allocateOnUse(pte, addr);
}

/* a process's page's bits for a region's protection (RG_READ, RG_WRITE,
   RG_EXEC; not none): writable with RG_WRITE, never executed without
   RG_EXEC (where the processor can tell: PF_NX is 0 on the i386).
   doc/decisions/address-space-regions.md, step 3 */
pte_t mem_protFlags(int prot) {
  return PF_USER | ((prot & RG_WRITE) ? PF_READWRITE : 0) | ((prot & RG_EXEC) ? 0 : PF_NX);
}

/* the entry of a committed region's page not touched yet: a frame at
   its first touch, with the region's protection; none (0) in a region
   with no access, whose pages are never touched */
static inline pte_t committedEntry(region_t * r) {
  return r->prot ? mem_protFlags(r->prot) | PF_LOGICAL_PRESENT : 0;
}

pte_t * __mem_userPage(vaddr_t addr) {
  pte_t * pte = arch_pte(addr);
  if ((pte == NULL || *pte == 0) && addr >= USER_AREA_START && addr < USER_AREA_END) {
    region_t * r = rg_find(&processTable[currProcess]->regions, (uint32_t)(addr >> 12));
    if (r && r->state == RG_COMMITTED && r->prot) {
      if (pte == NULL) pte = arch_pte_make(addr);
      if (pte != NULL)
	pte_set(pte, committedEntry(r));
    }
  }
  return pte;
}


/* may the current process send its page [page] (IPC's long messages:
   __OS_mapPagesTo)? One of a committed region of its own with access
   (not the kernel's); shared, a writable one's: the receiver writes in
   it (a read-only page's frame may be a forked child's too) */
int __mem_sendablePage(uint32_t page, int shared) {
  region_t * r = rg_find(&processTable[currProcess]->regions, page);
  return r && r->state == RG_COMMITTED && r->prot && !(r->flags & RG_KERNEL) &&
    (!shared || (r->prot & RG_WRITE));
}

paddr_t __mem_copyPageToCOWSpace(vaddr_t addr) {
    paddr_t frame;
    /* a new frame, in the architecture's window */
    void * dest = arch_cow_window(&frame);
    if (dest == NULL) __mem_outOfMemory(addr);
    kmemcpy(dest, (void *)(addr & ~(vaddr_t)(PAGE_SIZE - 1)), PAGE_SIZE);
    /* the page may hold code (a program's last page of it, beside its
       data): seen by the instruction fetches (mynos-npau; ARM) */
    arch_sync_icache(dest, PAGE_SIZE);
    return frame;
}


/* the copy-on-write code */
static void __cowManager(pte_t * pte, vaddr_t addr) {
#ifdef DEBUG
  printk("There are ");
  print_ulong(pmem_countref((*pte)>>12));
  printk(" references\n");
#endif

  /* if I'm the last referencing process then the page is mine! */
  if (pmem_countref(PTE_FRAME(*pte) >> 12) == 1) {
#ifdef DEBUG
    printk("So now it's mine!\n");
#endif
    pte_set(pte, (*pte & ~PF_COW) | PF_READWRITE);
    INVALIDATE_THE_CACHE(addr);
  } else { // else...
    /* the copy, from the old frame: read-only for every processor, it
       does not change meanwhile */
    paddr_t paddr = __mem_copyPageToCOWSpace(addr);
    paddr_t old = PTE_FRAME(*pte);
    pte_t flags = PTE_FLAGS(*pte);

    /* break before make (Linux's copy-on-write since "mm: fix a race
       condition under SMC + COW", 2006): the entry cleared and every
       processor's translation of it flushed, then the new one set. Set
       first and flushed after, processors raced in between: one without
       a translation walked to the new frame and wrote there while one
       still holding the old read-only translation read the old frame,
       stale by then; musl's malloc in that thread acted on its slots'
       state from before, and the heap was corrupted (mynos-m1hr: at once
       on four processors of a Ryzen 5800X; tests/smp/heap). A processor
       touching the page meanwhile faults, waits for the big lock, and
       finds the new entry */
    pte_set(pte, 0);
    INVALIDATE_THE_CACHE(addr);
    pmem_unset(old >> 12);
    pte_set(pte, ((paddr | flags) & ~PF_COW) | PF_READWRITE);
    /* (it was not present: no other processor holds it) */
    arch_flush_page_local(addr);
  }
}

static void __allocateOnUse(pte_t * pte, vaddr_t addr) {
  paddr_t new_phy_page;
  pte_t flags;

  void * fresh;

  flags = PTE_FLAGS(*pte) & ~PF_LOGICAL_PRESENT; /* the page's flags, but
						    not PF_LOGICAL_PRESENT */
  /* fresh memory must read as zeros (as on Linux: libcs rely on it), and
     must not leak what the frame held for its previous owner. Zeroed
     before it is mapped: once mapped, a thread of the process on another
     processor may write into it at once, and a zeroing after would erase
     that (doc/decisions/smp.md) */
  fresh = arch_cow_window(&new_phy_page);
  if (fresh == NULL) __mem_outOfMemory(addr);
  kbzero(fresh, PAGE_SIZE);
  pte_set(pte, new_phy_page | flags | PF_PRESENT);
  /* the entry was not present: no other processor holds it */
  arch_flush_page_local(addr);
#ifdef DEBUG
  printk("new allocated page: ");
  print_ulong_hex(new_phy_page);
  print_char('\n');
  print_char('\n');
#endif
}

//#define DEBUG
/* __mem_userArea's page that is not there: one that comes at its touch? No
   entry yet: a committed region's, with access; else by its entry */
static __attribute__((noinline)) int userPageToCome(pte_t pte, uint32_t page) {
  if (pte == 0) {
    region_t * r = rg_find(&processTable[currProcess]->regions, page);
    return r && r->state == RG_COMMITTED && r->prot;
  }
  if (!(pte & PF_USER)) return 0;        /* a kernel stack of a thread */
  if (IS_NOACCESS_ENTRY(pte)) return 0;  /* a page with no access */
  return (pte & (PF_LOGICAL_PRESENT | PF_COW)) != 0;
}

/* an invalid access from user mode terminates the process (SIGSEGV) */
int __mem_userArea(const void * start, uint32_t size) {
  vaddr_t a = (vaddr_t)start, end, page;
  if (size == 0) return 1;
  end = a + size;
  if (end < a || a < USER_AREA_START || end > USER_AREA_END) return 0;
  for (page = a >> 12; page <= (end - 1) >> 12; page++) {
    pte_t * e = arch_pte(LP_ADDR(page));
    /* (almost always: a page of the process's, there) */
    if (e && (*e & (PF_USER | PF_PRESENT)) == (PF_USER | PF_PRESENT)) continue;
    if (!userPageToCome(e ? *e : 0, (uint32_t)page)) return 0;
  }
  return 1;
}

int __mem_userString(const char * s, uint32_t max) {
  uint32_t i;
  for (i = 0; i < max; i++) {
    /* a page at a time */
    if ((i == 0 || (((vaddr_t)(s + i)) & 0xFFF) == 0) &&
	!__mem_userArea(s + i, 1))
      return -1;
    if (s[i] == 0) return i;
  }
  return -1;
}

/*
 * Copies between the kernel and a process's memory that may fault
 * (doc/decisions/identity-and-permissions.md): a page fault in the kernel
 * at copy_user_insn resumes at copy_user_fault, and copy_user returns -1,
 * instead of ending the process halfway through a system call. Needed
 * where a call writes into the process after blocking (recv, wait4):
 * meanwhile another thread may have unmapped that memory.
 */
int copy_user(void * to, const void * from, uint32_t n);
extern char copy_user_insn[], copy_user_fault[];
/* copy_user itself: arch/i386/entry.c */


int copy_to_user(void * user, const void * kernel, uint32_t n) {
  if (!__mem_userArea(user, n)) return -1;
  return copy_user(user, kernel, n);
}

int copy_from_user(void * kernel, const void * user, uint32_t n) {
  if (!__mem_userArea(user, n)) return -1;
  return copy_user(kernel, user, n);
}

/* a fault in copy_user: resume at its fix-up (frame: pushal's registers,
   the error code, then eip) */
static int copy_user_fixup(unsigned long * frame) {
  if (frame[ARCH_FRAME_IP] != (unsigned long)copy_user_insn) return 0;
  frame[ARCH_FRAME_IP] = (unsigned long)copy_user_fault;
  return 1;
}

/* the instruction of the fault being handled, for the message */
static unsigned long fault_ip;
#ifdef __aarch64__
/* and, a process's (AArch64), its callers: the link register and the
   frame chain (x29: the caller's frame, then the return address), so
   that a fault inside the C library (free, on a heap overwritten:
   mynos-s3ui) says who called it */
static unsigned long fault_lr, fault_fp;
#endif

void __mem_userSegfault(vaddr_t addr) {
  printk("process ");
  print_ulong(CURRPID);
  printk(" killed: invalid memory access at ");
  print_ulong_hex(addr);
  if (fault_ip) {
    printk(" (instruction at ");
    print_ulong_hex(fault_ip);
    print_char(')');
  }
#ifdef __aarch64__
  if (fault_lr) {
    unsigned long fp = fault_fp, link[2];
    int i;
    /* (the link register: the last call's return, its caller's if the
       function called nothing yet; then the frames' return addresses) */
    printk(", lr ");
    print_ulong_hex(fault_lr);
    printk(", callers");
    for (i = 0; i < 3 && fp && !(fp & 15) && copy_from_user(link, (void *)fp, sizeof link) == 0 && link[1]; i++) {
      printk(" ");
      print_ulong_hex(link[1]);
      if (link[0] <= fp) break;                 /* (the chain only goes up the stack) */
      fp = link[0];
    }
  }
#endif
  print_char('\n');
  killProcess(SIGNAL_STATUS(SIGSEGV));
  sched();         /* switches to another process, never returns */
}

void __mem_outOfMemory(vaddr_t addr) {
  printk("process ");
  print_ulong(CURRPID);
  printk(" killed: out of memory (a page at ");
  print_ulong_hex(addr);
  printk(")\n");
  killProcess(SIGNAL_STATUS(SIGKILL));
  sched();         /* switches to another process, never returns */
}

/* the faults resolved since boot, by kind (mynos-0ho) */
uint32_t mem_faultsAlloc, mem_faultsCow;

/* a fault's error code (x86's; AArch64's idt.c makes the same): the page
   was present, a write, from user mode, an instruction fetch */
#define FAULT_PRESENT  1
#define FAULT_WRITE    2
#define FAULT_USER     4
#define FAULT_EXEC     0x10

/* an access the page does not allow (none there, a write on a read-only
   page, a fetch from one never executed, a page with no access): from
   user mode the process ends; in copy_user the copy fails (returns, its
   fix-up made: the caller returns too); in a system call on the
   process's memory the process ends; anywhere else the kernel stops */
static void deniedAccess(vaddr_t addr, uint32_t errcode, unsigned long * frame, pte_t * pte)
{
  if (errcode & FAULT_USER) {
    unsigned long ip = fault_ip;         /* (the record's pages may come at a fault) */
    int there = addr >= USER_AREA_START && addr < USER_AREA_END &&
      rg_find(&processTable[currProcess]->regions, (uint32_t)(addr >> 12)) != NULL;
    if (fault_hand((struct frame *)frame, there ? FAULT_NOT_ALLOWED : FAULT_NOTHING_THERE,
                   14, errcode, addr)) return;
    fault_ip = ip;
    __mem_userSegfault(addr);
  }
  if (pte && (errcode & (FAULT_PRESENT | FAULT_WRITE)) == (FAULT_PRESENT | FAULT_WRITE)) {
    /* the kernel wrote on a read-only page */
    printk("kernel write to a read-only page at ");
    print_ulong_hex(addr);
    printk(", pte ");
    print_ulong_hex(*pte);
    printk(", eip ");
    print_ulong_hex(frame[ARCH_FRAME_IP]);
    print_char('\n');
  }
  if (copy_user_fixup(frame)) return;
  /* the kernel, in a system call, on a bad pointer of the process: end
     the process, not the system */
  if (addr >= USER_AREA_START && addr < USER_AREA_END) __mem_userSegfault(addr);
  kernel_on_screen = 1;
  printk("kernel page fault at ");
  print_ulong_hex(addr);
  printk(", process ");
  /* (none yet at boot: CURRPID read through NULL, a fault in this report,
     the report again, for ever, the first one scrolled away) */
  print_ulong(processTable[currProcess] ? CURRPID : 0);
  print_char('\n');
  KPANIC(pte ? "page fault" : "page fault (?)");
}

void _page_fault_handler(vaddr_t addr, uint32_t errcode, unsigned long * frame) {
  pte_t * pte;
  fault_ip = frame[ARCH_FRAME_IP];
#ifdef __aarch64__
  /* (a process's fault: EL0 in SPSR's M[3:0]) */
  fault_lr = (frame[33] & 15) == 0 ? frame[30] : 0;
  fault_fp = fault_lr ? frame[29] : 0;
#endif

#ifdef DEBUG
  print_char('\n');
  print_char('\n');
  printk("Process ");
  print_uint(CURRPID);
  printk(" thread ");
  print_uint(currThread->tid);
  printk(" tried to access the linear address ");
  print_uint_hex(addr);
  print_char('\n');
  printk("and you got the errorcode ");
  print_uint_hex(errcode & 7);
  print_char('\n');
  printk("It means ");
  if (errcode & 1)
    printk("page present ");
  else
    printk("not present ");

  if (errcode & 2)
    printk("on a write ");
  else
    printk("on a read ");

  if (errcode & 4)
    printk("in user mode\n");
  else
    printk("in superuser mode\n");
#endif

  /* check if the page table is allocated */
  pte = arch_pte(addr);
  /* a page of a committed region with no entry yet: its entry made now,
     to be allocated on use below (the regions are the authority, the
     entries come at the first touch: doc/decisions/address-space-regions.md) */
  if ((pte == NULL || *pte == 0) && addr >= USER_AREA_START && addr < USER_AREA_END) {
    region_t * r = rg_find(&processTable[currProcess]->regions, (uint32_t)(addr >> 12));
    if (r && r->state == RG_COMMITTED) {
      if (pte == NULL) pte = arch_pte_make(addr);
      if (pte == NULL) __mem_outOfMemory(addr);
      pte_set(pte, committedEntry(r));
    }
  }
  if (pte == NULL) {
    deniedAccess(addr, errcode, frame, NULL);
    return;
  }

  /* the access is allowed now: another processor resolved the same fault
     (a thread of this process, before it in the big lock: the page
     allocated, the copy made) between the fault and this handler. This
     processor's TLB may hold the old entry: forgotten, and the access is
     tried again (doc/decisions/smp.md) */
  if ((*pte & PF_PRESENT) && (!(errcode & FAULT_WRITE) || (*pte & PF_READWRITE)) &&
      (!(errcode & FAULT_USER) || (*pte & PF_USER)) &&
      (!(errcode & FAULT_EXEC) || !(*pte & PF_NX))) {
    /* (or, on AArch64, the first access since the pager forgot the
       page's use, or the first write since it wrote the page back: the
       accessed and dirty bits kept by these faults) */
    pte_fault_fixup(pte, errcode & 2);
    arch_flush_page_local(addr);
    return;
  }

#ifdef DEBUG
  if ((*pte) & PF_LOGICAL_PRESENT)
    printk("but the page is tagged as allocated\n");
  if ((*pte) & PF_COW)
    printk("but the page is tagged as COPY-ON_WRITE\n");
#endif

  /* a page of a region given to the external pager: the thread waits
     for it (pager.c). A system call's access to one ends below, as an
     invalid one (copy_user fails): the kernel does not wait in a call. */
  if (IS_PAGER_ENTRY(*pte) && (errcode & 4)) {
    /* (not one whose region has no access now: mprotect PROT_NONE) */
    region_t * r = rg_find(&processTable[currProcess]->regions, (uint32_t)(addr >> 12));
    if (r && r->prot) {
      __pager_fault(*pte, addr, errcode);
      return;
    }
    deniedAccess(addr, errcode, frame, pte);
    return;
  }

  /* what the page's region does not allow (its protection is the
     entry's: doc/decisions/address-space-regions.md, step 3): a page
     with no access; a fetch from a page never executed; a write on a
     read-only page, present or not touched yet (a copy-on-write page is
     always one of a writable region: the copy is due) */
  if (IS_NOACCESS_ENTRY(*pte) ||
      ((errcode & FAULT_EXEC) && (*pte & PF_NX)) ||
      ((errcode & FAULT_WRITE) && !(*pte & (PF_READWRITE | PF_COW)) &&
       (*pte & (PF_PRESENT | PF_LOGICAL_PRESENT))) ||
      (!((*pte) & PF_LOGICAL_PRESENT) && !((*pte) & PF_COW))) {
    deniedAccess(addr, errcode, frame, pte);
    return;
  }
  /* no frame left: the process whose page it is ends, not the system
     (doc/decisions/program-memory.md, step 4) */
  if (__number_of_free_physical_pages == 0) {
    if (addr >= USER_AREA_START && addr < USER_AREA_END) {
      /* from user mode (no kernel lock held, as at a timer's preemption):
         first the memory of processes that ended and are not freed yet
         (it is on its way: wait for it); then the largest process ends,
         if it is another, and this thread waits for its frames. Then the
         access again (mynos-dbrv.5) */
      if (errcode & 4) {
	int tries;
	for (tries = 0; tries < 100 && __number_of_free_physical_pages == 0 &&
	       zombiesPending(); tries++)
	  sched();
	if (__number_of_free_physical_pages > 0) return;
	if (oomKillLargest()) {
	  for (tries = 0; tries < 100 && __number_of_free_physical_pages == 0; tries++)
	    sched();
	  if (__number_of_free_physical_pages > 0) return;
	}
      }
      __mem_outOfMemory(addr);
    }
    KPANIC("full memory!");
  }

  if ((*pte) & PF_LOGICAL_PRESENT) { /* ALLOCATE ON USE */
    __allocateOnUse(pte, addr);
    mem_faultsAlloc++;
    processTable[currProcess]->faultsAlloc++;
  } else if ((*pte) & PF_COW) {      /* COPY ON WRITE */
    __cowManager(pte, addr);
    mem_faultsCow++;
    processTable[currProcess]->faultsCow++;
  } else KPANIC("MEMORY ERROR: NOT COW OR LOGICAL");
}

