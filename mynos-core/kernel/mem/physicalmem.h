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

#ifndef __PHYSICALMEM_H__
#define __PHYSICALMEM_H__

#include "global.h"

/* FLAGS for physical pages */
#define PMEM_SWAPABLE    0x1

/* Physical Page Descriptor Type */
typedef struct {
  /* a page table's frame: how many of its entries hold a user frame
     (each architecture's pte_set keeps it; __OS_residentPages sums them, mynos-1ryo);
     0 when the frame is taken (pmem_set) */
  ushort16_t used;
  ushort16_t countref;
} ppagedes_t;

typedef struct {
  void       * bitmap;
  ppagedes_t * page;
} pmemdes_t;

//extern pmemdes_t pmemdes;

/* this function creates a physical memory manager. See .c for commments */
void pmem_createPhyMemManager();

uint32_t pmem_findAFreePhysicalPage();
/* one that the devices reach (ARCH_DMA_LIMIT_PAGE), where it is defined: 0 if none */
uint32_t pmem_findALowPage(void);

/* allocates page. if allocated then increments the countref*/
void pmem_set(uint32_t page);

/* it decrements the countref, if zero, deallocates page */
void pmem_unset(uint32_t page);

/* returns the current countref of the page */
ushort16_t pmem_countref(uint32_t page);
/* a page table's count of entries with a user frame (ppagedes_t's used):
   changed by d, read */
void pmem_usedAdd(uint32_t page, int d);
uint32_t pmem_used(uint32_t page);

#endif
