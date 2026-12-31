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

#ifndef __MEM_H__
#define __MEM_H__

#include "global.h"
#include "physicalmem.h"

#define PAGE_SIZE          0x1000
#define FOURMB             0x400000

/* an entry's bits: x86's (the i386's and x86-64's); an architecture
   whose entries differ defines ARCH_PTE_BITS and its own, with the same
   names (arch/aarch64/ptebits.h) */
#ifdef ARCH_PTE_BITS
#include "ptebits.h"
#else
#define PF_USER            (1<<2)
#define PF_SUPERVISOR      0x0
#define PF_READWRITE       (1<<1)
#define PF_LOGICAL_PRESENT 0x800    /* one of the available bits */
#define PF_COW             0x400    /* one of the available bits */
#define PF_SHARED          0x200    /* one of the available bits */
/* the same bit in an entry that is not present (the processor ignores
   every other bit of those): a page of a region given to the external
   pager (pager.c, mynos-vzp), its token in bits 12-31; PF_READWRITE says
   whether the region may be written */
#define PF_PAGER           PF_SHARED
#define IS_PAGER_ENTRY(E) \
  (((E) & (PF_PRESENT | PF_PAGER | PF_LOGICAL_PRESENT | PF_COW | PF_NOACCESS)) == PF_PAGER)
/* an entry not present that keeps its frame: a page of a region with no
   access (PROT_NONE), its contents kept until access comes back. The
   processor ignores a non-present entry's other bits: bit 8 (global, in
   a present one; never set in a process's) marks it */
#define PF_NOACCESS        0x100
#define PF_PRESENT         0x1
#define PF_ACCESSED        0x20     /* set by the processor at a use */
#define PF_DIRTY           0x40     /* set by the processor at a write */
#define PF_NOTPRESENT      0x0
/* x86's entries carry no device or memory type for mapPhysical, nor an
   uncached RAM's (its DMA is coherent) */
#define PF_DEVICE          0x0
#define PF_UNCACHED        0x0
/* write-combining, for a framebuffer (mapPhysical's flag): x86-64's PAT
   entry 1, which gdt.c makes WC, chosen by PWT; the i386 has none */
#ifdef ARCH_PAT_WC
#define PF_WC              (1<<3)
#else
#define PF_WC              0x0
#endif
#endif

/* a page with no access that keeps its frame (PF_NOACCESS), and an
   entry that holds a frame (present, or such a page): what frees, copies
   and counts a process's frames looks for */
#define IS_NOACCESS_ENTRY(E) (((E) & (PF_PRESENT | PF_NOACCESS)) == PF_NOACCESS)
#define HAS_FRAME(E)       (((E) & PF_PRESENT) || IS_NOACCESS_ENTRY(E))

/* this is used to allocate kernel pages in user space */
#define PF_SUPERVISOR_IN_USER_SPACE 0x1000

/* the page tables' shape: the architecture's (arch/ARCH/paging.h) */
#include "paging.h"

/* Linear page numbers (doc/decisions/higher-half.md): an address shifted
   right by 12, in 32 bits, for the kernel's pages and a process's alike.
   A number's address is LP_ADDR: the number sign-extended from 32 bits,
   then shifted, so that on a 64-bit architecture whose kernel lives at
   the top of the address space its pages (numbers with the top bit set)
   land there, and a program's (below 0x80000000) where they are. Where
   the kernel's pages are numbered from 0 (the i386; the 64-bit ones
   until the kernel moves) LP_ADDR is the plain shift. LP_OF is the
   other way. ARCH_KERNEL_FIRST_PAGE: the kernel's first page number. */
#define LP_ADDR(P)  ((vaddr_t)(long)(int32_t)(uint32_t)(P) << 12)
#define LP_PTR(P)   ((void *)LP_ADDR(P))
#define LP_OF(A)    ((uint32_t)((vaddr_t)(A) >> 12))
#ifndef ARCH_KERNEL_FIRST_PAGE
#define ARCH_KERNEL_FIRST_PAGE 0
#endif
/* a page number of the kernel's own pages (its gigabyte but the window
   at its end): a test by number, not by "below the programs' first
   page", which stops holding once programs may live low */
#define LP_IS_KERNEL(P) \
  ((uint32_t)(P) - (uint32_t)ARCH_KERNEL_FIRST_PAGE <= \
   (uint32_t)ARCH_KERNEL_LAST_PAGE - (uint32_t)ARCH_KERNEL_FIRST_PAGE)

/* the address a device uses for a page of RAM (DMA): the physical one,
   unless the architecture numbers RAM from its own base (aarch64) */
#ifndef ARCH_BUS_ADDR
#define ARCH_BUS_ADDR(P) (P)
#endif

/* a page's translation forgotten, after its entry changed */
#define INVALIDATE_THE_CACHE(LADDR) arch_flush_page((vaddr_t)(LADDR))



extern byte_t * __memory_bitmap;
extern uint32_t __memory_bitmap_size;
extern uint32_t __number_of_free_physical_pages;
extern uint32_t __total_phy_pages;
/* a page of RAM (else a device's, beyond RAM or in a hole of it) */
#ifndef ARCH_PAGE_IS_RAM
#define ARCH_PAGE_IS_RAM(P) ((P) < __total_phy_pages)
#endif

/* to call in mynos_main() */
void init_memory();
void mem_reserveAtBoot(paddr_t start, uint32_t len);

/* return value:
   'pageaddr' on success
   'NULL'     if some problem occours
*/
void * __OS_mapPhysical(paddr_t phys, uint32_t npages);
/* the same, write-combining where the processor has it (a framebuffer) */
void * __OS_mapPhysicalWC(paddr_t phys, uint32_t npages);
#define DMA_AREA_SIZE 0x10000
extern uint32_t __dma_area;
void * __OS_mapDmaArea(void);
void * __OS_allocDma(uint32_t npages, paddr_t * phys, int uncached);
void * __OS_askPagesFrom(void * pageaddr, unsigned int npages,
			 int alloc_now, pte_t flags);

void * __OS_askPages(unsigned int npages, int alloc_now, pte_t flags);
/* if free is false the physical page is left allocated 
   if check is false no check is made on the page permissions */
void * __OS_releasePages(void *pageaddr, unsigned int npages, 
			 int free, int check);

/* return the id of a free physical page */
uint32_t __pg_find_a_free_physical_page();

/* - if 'npages' is 0 then the number of free linear pages, starting, 
     from 'first_page', is returned.
   - if 'npages' is not 0 then the search is stopped after 'npages'.
   'new_pt_required' is filled with the number of new page tables required.
*/
uint32_t __pg_free_pages_from_page(uint32_t first_page, uint32_t npages,
	 			   uint32_t * new_pts_required);

/* segments stuff */
/******************/
void SEG_createStandardDescriptor(uint32_t * address,
				  uint32_t base, uint32_t limit, 
				  ushort16_t control);

/* PAGE FAULT STUFF!!! */
void _page_fault_handler_TRAP();  /* the wrapper... */
void _page_fault_handler(vaddr_t addr, uint32_t errcode, unsigned long * frame); /* ... and the 
							      real handler */
/* special cases */
// it returns the new copy physical address
paddr_t __mem_copyPageToCOWSpace(vaddr_t addr);
void __mem_cowManager(vaddr_t addr);
void __mem_allocateOnUse(vaddr_t addr);
/* the entry of the current process's page at addr, made (to be allocated
   on use) if the page is a committed region's with none yet: for the
   kernel's own uses of a process's pages, without a touch (IPC's page
   transfer, the pager); NULL if the page is none of the process's */
pte_t * __mem_userPage(vaddr_t addr);
/* a process's page's bits for a region's protection (RG_READ, RG_WRITE,
   RG_EXEC, not none): PF_USER, PF_READWRITE, PF_NX */
pte_t mem_protFlags(int prot);
/* may the current process send its page (IPC), shared or not? */
int __mem_sendablePage(uint32_t page, int shared);

/* Pointers from processes. The user part of a process's linear space runs
   from USERMINPAGE to the bottom of its kernel stack (process.c: the
   process info pages and the kernel stack sit above the user stack, under
   the page table mirrors). */
/* USER_AREA_START, USER_AREA_END: arch/ARCH/layout.h */

/* is [start, start + size) memory of the current process the kernel may
   read or write for it? user pages, allocated or to be allocated on use;
   no wrap around; never the kernel's */
int __mem_userArea(const void * start, uint32_t size);
/* end the current process for an invalid access at addr */
void __mem_userSegfault(vaddr_t addr);
/* no free frame for the current process's page at addr: it ends (SIGKILL,
   as Linux's OOM killer), the system goes on; never returns */
void __mem_outOfMemory(vaddr_t addr);
/* pager.c: a user thread's fault on a page given to the external pager
   (entry: its page table entry); returns once the page is there */
void __pager_fault(pte_t entry, vaddr_t addr, uint32_t errcode);
/* pager.c: a process has ended (the pager itself, or one that waited) */
void __pager_processEnded(pid_t pid);

/* copies to and from a process's memory: 0, or -1 if the address is not
   the process's or faults (the process goes on) */
int copy_to_user(void * user, const void * kernel, uint32_t n);
int copy_from_user(void * kernel, const void * user, uint32_t n);
/* the length of the string at s if all of it (and its final 0) is user
   memory and it is shorter than max, else -1 */
int __mem_userString(const char * s, uint32_t max);

extern paddr_t mem_ram_top;           /* the end of all the RAM (main.c) */

#endif
