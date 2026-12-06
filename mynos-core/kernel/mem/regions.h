/*
  MyNOS
  Copyright (C) 2002, 2026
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

/* A process's regions (doc/decisions/address-space-regions.md): the
   ranges of its linear space in use, in address order, each with its
   state and its protection; what is not in a region is free. Page
   numbers, both ends included, from USERMINPAGE to USERMAXPAGE. (Until
   2026 the map held the free areas, and nothing about the used ones:
   lmemtrack.c, 2002.) */

#ifndef __REGIONS_H__
#define __REGIONS_H__

#include "global.h"

/* a region's state */
#define RG_RESERVED   0   /* addresses taken: no access, no memory */
#define RG_COMMITTED  1   /* usable: its pages' memory there, or on first touch */
/* its protection */
#define RG_READ       1
#define RG_WRITE      2
#define RG_EXEC       4
#define RG_RWX        (RG_READ | RG_WRITE | RG_EXEC)
/* its flags */
#define RG_DONTFORK   1   /* not in a child (madvise's MADV_DONTFORK) */

typedef struct region {
  uint32_t bgn, end;            /* pages, both included */
  uint16_t state, prot;
  uint32_t flags;
  struct region * next, * prev;
} region_t;

/* failures (page numbers start at USERMINPAGE: 1 cannot be one) */
#define RG_NOROOM 1

/* npages somewhere free (first fit), a region of them: its first page,
   or RG_NOROOM */
uint32_t rg_alloc(region_t ** map, uint32_t npages, int state, int prot);
/* pages [first, first + npages) a region, where they are free: 0, or -1
   if any is taken or outside the user space */
int rg_insert(region_t ** map, uint32_t first, uint32_t npages, int state, int prot);
/* pages [first, first + npages) taken out of their regions (any part of
   one, several): 0, or -1 if any was free (then nothing changes) */
int rg_remove(region_t ** map, uint32_t first, uint32_t npages);
/* the region holding page, or NULL */
region_t * rg_find(region_t * map, uint32_t page);
/* a copy for a child (fork): the regions marked RG_DONTFORK left out */
region_t * rg_copy(region_t * map);
/* all freed (a process that ended) */
void rg_freeAll(region_t ** map);

#endif
