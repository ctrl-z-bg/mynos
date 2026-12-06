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

#include "regions.h"
#include "dynalloc.h"

static region_t * newRegion(uint32_t bgn, uint32_t end, int state, int prot, uint32_t flags)
{
  region_t * r = (region_t *)kmalloc(sizeof(region_t));
  if (r == NULL) return NULL;
  r->bgn = bgn;
  r->end = end;
  r->state = (uint16_t)state;
  r->prot = (uint16_t)prot;
  r->flags = flags;
  r->next = r->prev = NULL;
  return r;
}

/* r linked before next (NULL: at the end, after last) */
static void linkBefore(region_t ** map, region_t * r, region_t * next, region_t * last)
{
  r->next = next;
  r->prev = next ? next->prev : last;
  if (r->prev) r->prev->next = r; else *map = r;
  if (next) next->prev = r;
}

static void unlinkRegion(region_t ** map, region_t * r)
{
  if (r->prev) r->prev->next = r->next; else *map = r->next;
  if (r->next) r->next->prev = r->prev;
}

uint32_t rg_alloc(region_t ** map, uint32_t npages, int state, int prot)
{
  uint32_t from = USERMINPAGE;
  region_t * run, * last = NULL, * r;
  if (npages == 0 || npages > USERMAXPAGE - USERMINPAGE + 1) return RG_NOROOM;
  /* first fit: the first gap between regions that holds npages */
  for (run = *map; run; last = run, run = run->next) {
    if (run->bgn > from && run->bgn - from >= npages) break;
    from = run->end + 1;
  }
  if (!run && (from > USERMAXPAGE || USERMAXPAGE - from + 1 < npages)) return RG_NOROOM;
  if ((r = newRegion(from, from + npages - 1, state, prot, 0)) == NULL) return RG_NOROOM;
  linkBefore(map, r, run, last);
  return from;
}

int rg_insert(region_t ** map, uint32_t first, uint32_t npages, int state, int prot)
{
  uint32_t end = first + npages - 1;
  region_t * run, * last = NULL, * r;
  if (npages == 0 || first < USERMINPAGE || end < first || end > USERMAXPAGE) return -1;
  for (run = *map; run && run->end < first; last = run, run = run->next) ;
  if (run && run->bgn <= end) return -1;          /* taken */
  if ((r = newRegion(first, end, state, prot, 0)) == NULL) return -1;
  linkBefore(map, r, run, last);
  return 0;
}

int rg_remove(region_t ** map, uint32_t first, uint32_t npages)
{
  uint32_t end = first + npages - 1, next_page = first;
  region_t * run, * start;
  if (npages == 0) return 0;
  if (end < first) return -1;
  /* every page of the range in a region (they may be several) */
  for (start = *map; start && start->end < first; start = start->next) ;
  for (run = start; run && run->bgn <= end; run = run->next) {
    if (run->bgn > next_page) return -1;           /* a free page */
    next_page = run->end + 1;
    if (run->end >= end) break;
  }
  if (!run || run->bgn > end || next_page <= end) return -1;
  /* then each cut: a region inside the range goes, one across its ends
     is trimmed, one around it is split */
  for (run = start; run && run->bgn <= end; ) {
    region_t * next = run->next;
    if (run->bgn >= first && run->end <= end) {
      unlinkRegion(map, run);
      kfree(run);
    } else if (run->bgn < first && run->end > end) {
      region_t * tail = newRegion(end + 1, run->end, run->state, run->prot, run->flags);
      if (tail == NULL) return -1;                 /* (nothing changed yet) */
      run->end = first - 1;
      linkBefore(map, tail, run->next, run);
    } else if (run->bgn < first) run->end = first - 1;
    else run->bgn = end + 1;
    run = next;
  }
  return 0;
}

region_t * rg_find(region_t * map, uint32_t page)
{
  for (; map && map->bgn <= page; map = map->next)
    if (page <= map->end) return map;
  return NULL;
}

region_t * rg_copy(region_t * map)
{
  region_t * ret = NULL, * last = NULL, * r;
  for (; map; map = map->next) {
    if (map->flags & RG_DONTFORK) continue;
    if ((r = newRegion(map->bgn, map->end, map->state, map->prot, map->flags)) == NULL) {
      rg_freeAll(&ret);
      return NULL;
    }
    r->prev = last;
    if (last) last->next = r; else ret = r;
    last = r;
  }
  return ret;
}

void rg_freeAll(region_t ** map)
{
  region_t * run = *map;
  while (run) {
    region_t * next = run->next;
    kfree(run);
    run = next;
  }
  *map = NULL;
}
