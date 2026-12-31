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
   lmemtrack.c, 2002.)

   A balanced tree (AVL), its regions linked in address order too: a page's
   region, and the first room for some pages, in a few steps however many
   there are (each page first touched is looked for; a list took 16 us with
   10 000 of them, mynos-85zk.2.4). Used under the kernel's lock, as all
   of a process's descriptor. */

#ifndef __REGIONS_H__
#define __REGIONS_H__

#include "global.h"

/* where a region nobody placed goes (rg_alloc's first fit): at or above
   USER_DEFAULT_PAGE, always, though a process may place one lower, down to
   USERMINPAGE (a hint, MAP_FIXED, a fixed-address program): the room
   below stays the process's to place, as Linux's top-down placement
   keeps unasked mappings high (Wine reserves its low areas as it goes: a
   malloc in a low gap would take one). The same page but where the
   architecture's processes may live below their default (x86-64's, from
   64 KB: doc/decisions/higher-half.md). */
#ifndef USER_DEFAULT_PAGE
#define USER_DEFAULT_PAGE USERMINPAGE
#endif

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
#define RG_KERNEL     2   /* the kernel's, in the process's space (the
                             i386's thread stacks, the RAM disk, the
                             kernel's pages at the top): no call of the
                             process changes it */
#define RG_MAPPED     4   /* given frames, not memory on touch (a device's,
                             the DMA area, the pager's pages): their
                             contents are not dropped (decommit, discard) */
#define RG_NOWRITE    8   /* never made writable: a file's pages opened
                             read-only (the pager's), as Linux refuses
                             PROT_WRITE on them (-EACCES) */
/* rg_change: the state or the protection left as it is */
#define RG_KEEP       0xFFFF

typedef struct region {
  uint32_t bgn, end;            /* pages, both included */
  uint16_t state, prot;
  uint32_t flags;
  struct region * next, * prev;             /* in address order */
  struct region * left, * right, * parent;  /* the tree */
  uint32_t gap;                 /* the free pages between prev and this one */
  uint32_t maxgap;              /* the largest gap of this one's subtree */
  uint32_t height;
} region_t;

typedef struct rgmap {
  region_t * root, * first, * last;
  region_t * hint;              /* the last one found, looked at first */
  /* the region the last rg_alloc made, until anything else changes; gone:
     its pages given back since, the region still in its place for the next
     rg_alloc of as many pages, whose first fit it is (a message's page
     received and freed, over and over: nothing to look for) */
  region_t * fresh;
  int gone;
  /* regions taken away, kept for the next ones (at most RG_SPARES, linked
     by next) */
  region_t * spare;
  uint32_t spares;
} rgmap_t;
#define RG_SPARES 8

static inline void rg_init(rgmap_t * map)
{
  map->root = map->first = map->last = map->hint = map->fresh = map->spare = NULL;
  map->gone = 0;
  map->spares = 0;
}

/* failures (page numbers start at USERMINPAGE: 1 cannot be one) */
#define RG_NOROOM 1

/* npages somewhere free (first fit), in a region: their first page, or
   RG_NOROOM. (Here and in rg_insert: joined to the neighbours that are
   alike, but for the kernel's and those given frames) */
uint32_t rg_alloc(rgmap_t * map, uint32_t npages, int state, int prot, uint32_t flags);
/* pages [first, first + npages) a region, where they are free: 0, or -1
   if any is taken or outside the user space */
int rg_insert(rgmap_t * map, uint32_t first, uint32_t npages, int state, int prot,
              uint32_t flags);
/* pages [first, first + npages) taken out of their regions (any part of
   one, several): 0, or -1 if any was free (then nothing changes) */
int rg_remove(rgmap_t * map, uint32_t first, uint32_t npages);
/* the same, the free pages among them let be (munmap's way): 0, or -1
   without memory for a split (then nothing changes) */
int rg_cut(rgmap_t * map, uint32_t first, uint32_t npages);
/* whether every page of [first, first + npages) is in a region (1) or
   not (0); *flags (if not NULL) the flags of those regions, together,
   and *states which states they are in (1 << state, together) */
int rg_covered(rgmap_t * map, uint32_t first, uint32_t npages, uint32_t * flags,
               uint32_t * states);
/* pages [first, first + npages), all in regions, given a state and a
   protection (RG_KEEP: each its own) and flags set and cleared; regions
   split where the range cuts them, neighbours alike merged. 0, or -1 if
   a page was free or without memory for a split (then nothing changes) */
int rg_change(rgmap_t * map, uint32_t first, uint32_t npages, int state, int prot,
              uint32_t set, uint32_t clear);
/* the region holding page, or NULL */
region_t * rg_find(rgmap_t * map, uint32_t page);
/* to (whatever it held: not freed) made a copy of from, for a child (fork):
   the regions marked RG_DONTFORK left out. 0, or -1 without memory (then
   to is empty) */
int rg_copy(rgmap_t * to, rgmap_t * from);
/* all freed (a process that ended) */
void rg_freeAll(rgmap_t * map);

#endif
