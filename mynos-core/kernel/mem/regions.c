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

/* ---- the tree: each node's height and its subtree's largest gap ---- */

static inline uint32_t height(region_t * r) { return r ? r->height : 0; }
static inline uint32_t maxgap(region_t * r) { return r ? r->maxgap : 0; }

static void pull(region_t * r)
{
  uint32_t a = height(r->left), b = height(r->right), g = r->gap;
  r->height = (a > b ? a : b) + 1;
  if (maxgap(r->left) > g) g = r->left->maxgap;
  if (maxgap(r->right) > g) g = r->right->maxgap;
  r->maxgap = g;
}

/* new (or NULL) where old is under its parent */
static void replace(rgmap_t * map, region_t * old, region_t * new)
{
  if (!old->parent) map->root = new;
  else if (old->parent->left == old) old->parent->left = new;
  else old->parent->right = new;
  if (new) new->parent = old->parent;
}

static region_t * rotateLeft(rgmap_t * map, region_t * x)
{
  region_t * y = x->right;
  replace(map, x, y);
  if ((x->right = y->left) != NULL) x->right->parent = x;
  y->left = x;
  x->parent = y;
  pull(x);
  pull(y);
  return y;
}

static region_t * rotateRight(rgmap_t * map, region_t * x)
{
  region_t * y = x->left;
  replace(map, x, y);
  if ((x->left = y->right) != NULL) x->left->parent = x;
  y->right = x;
  x->parent = y;
  pull(x);
  pull(y);
  return y;
}

/* after a change at r (its gap, a child), and maybe at upto, above it: it
   and those above it made right again, until one is as it was (past upto) */
static void rise(rgmap_t * map, region_t * r, region_t * upto)
{
  while (r) {
    uint32_t h = r->height, g = r->maxgap;
    if (r == upto) upto = NULL;
    pull(r);
    if (height(r->left) > height(r->right) + 1) {
      if (height(r->left->left) < height(r->left->right)) rotateLeft(map, r->left);
      r = rotateRight(map, r);
    } else if (height(r->right) > height(r->left) + 1) {
      if (height(r->right->right) < height(r->right->left)) rotateRight(map, r->right);
      r = rotateLeft(map, r);
    }
    if (r->height == h && r->maxgap == g && !upto) return;
    r = r->parent;
  }
}

/* the room before r that rg_alloc may give: only its part at or above
   USER_DEFAULT_PAGE (regions.h) */
static inline uint32_t gapOf(region_t * r)
{
  uint32_t lo = r->prev ? r->prev->end + 1 : USER_DEFAULT_PAGE;
  if (lo < USER_DEFAULT_PAGE) lo = USER_DEFAULT_PAGE;
  return r->bgn > lo ? r->bgn - lo : 0;
}

/* r's gap again, its start or the end of the one before it moved (r NULL:
   the room after the last one, in no region's gap) */
static void setGap(rgmap_t * map, region_t * r)
{
  if (!r || r->gap == gapOf(r)) return;
  r->gap = gapOf(r);
  rise(map, r, NULL);
}

/* ---- regions made, linked and taken away ---- */

static region_t * newRegion(rgmap_t * map, uint32_t bgn, uint32_t end, int state, int prot,
                            uint32_t flags)
{
  region_t * r = map->spare;
  if (r) {
    map->spare = r->next;
    map->spares--;
  } else if ((r = (region_t *)kmalloc(sizeof(region_t))) == NULL) return NULL;
  r->bgn = bgn;
  r->end = end;
  r->state = (uint16_t)state;
  r->prot = (uint16_t)prot;
  r->flags = flags;
  r->next = r->prev = r->left = r->right = r->parent = NULL;
  r->gap = r->maxgap = 0;
  r->height = 1;
  return r;
}

/* r, in no map any more: kept for the next one, or freed */
static void freeRegion(rgmap_t * map, region_t * r)
{
  if (map->spares >= RG_SPARES) { kfree(r); return; }
  r->next = map->spare;
  map->spare = r;
  map->spares++;
}

/* r linked after prev (NULL: the first) */
static void linkAfter(rgmap_t * map, region_t * r, region_t * prev)
{
  region_t * next = prev ? prev->next : map->first;
  r->prev = prev;
  r->next = next;
  if (prev) prev->next = r; else map->first = r;
  if (next) next->prev = r; else map->last = r;
  /* in the tree: prev's right child (next is above it), or (it has one)
     the left child of next, which then has none */
  if (prev && !prev->right) { prev->right = r; r->parent = prev; }
  else if (next) { next->left = r; r->parent = next; }
  else map->root = r;
  r->gap = r->maxgap = gapOf(r);
  if (next) next->gap = gapOf(next);
  rise(map, r->parent, next);
}

/* r out of the map */
static void dropRegion(rgmap_t * map, region_t * r)
{
  region_t * next = r->next, * from;
  if (r->prev) r->prev->next = next; else map->first = next;
  if (next) next->prev = r->prev; else map->last = r->prev;
  if (next) next->gap = gapOf(next);
  if (r->left && r->right) {
    /* next (in its right subtree, with no left child) in its place, as r
       was seen from above */
    from = next->parent == r ? next : next->parent;
    if (from != next) {
      replace(map, next, next->right);
      next->right = r->right;
      next->right->parent = next;
    }
    replace(map, r, next);
    next->left = r->left;
    next->left->parent = next;
    next->height = r->height;
    next->maxgap = r->maxgap;
  } else {
    /* (next: its right child, alone there, or above it) */
    from = r->right ? r->right : r->parent;
    replace(map, r, r->left ? r->left : r->right);
  }
  rise(map, from, next);
  if (map->hint == r) map->hint = NULL;
  freeRegion(map, r);
}

/* the first region that ends at page or after it, or NULL */
static region_t * locate(rgmap_t * map, uint32_t page)
{
  region_t * r = map->hint, * found = NULL;
  if (r && r->bgn <= page && page <= r->end) return r;
  for (r = map->root; r; )
    if (r->end >= page) { found = r; r = r->left; }
    else r = r->right;
  if (found) map->hint = found;
  return found;
}

/* ---- joining ---- */

/* regions that are never joined: the kernel's, and those given frames
   (each stays as it was made) */
#define RG_APART (RG_KERNEL | RG_MAPPED)

static int alike(region_t * r, int state, int prot, uint32_t flags)
{
  return r && r->state == state && r->prot == prot && r->flags == flags && !(flags & RG_APART);
}

/* the free pages [first, end], between prev and next, in a region: one of
   those two made larger if alike, both one if they meet. 0, or -1 */
static int place(rgmap_t * map, region_t * prev, region_t * next, uint32_t first, uint32_t end,
                 int state, int prot, uint32_t flags)
{
  int before = prev && prev->end + 1 == first && alike(prev, state, prot, flags);
  int after = next && end + 1 == next->bgn && alike(next, state, prot, flags);
  region_t * r;
  if (before) {
    if (after) {
      end = next->end;
      dropRegion(map, next);
    }
    prev->end = end;
    setGap(map, prev->next);
    map->hint = prev;
    return 0;
  }
  if (after) {
    next->bgn = first;
    setGap(map, next);
    map->hint = next;
    return 0;
  }
  if ((r = newRegion(map, first, end, state, prot, flags)) == NULL) return -1;
  linkAfter(map, r, prev);
  map->hint = r;
  return 0;
}

/* run and the region after it one, if they meet and are alike */
static int join(rgmap_t * map, region_t * run)
{
  region_t * next = run->next;
  uint32_t end;
  if (!next || run->end + 1 != next->bgn || !alike(run, next->state, next->prot, next->flags))
    return 0;
  end = next->end;
  dropRegion(map, next);
  run->end = end;
  setGap(map, run->next);
  return 1;
}

/* the region left as rg_alloc made it, before anything else changes: taken
   away if its pages were given back, else joined to its neighbours */
static void settle(rgmap_t * map)
{
  region_t * r = map->fresh;
  if (!r) return;
  map->fresh = NULL;
  if (map->gone) {
    map->gone = 0;
    dropRegion(map, r);
    return;
  }
  join(map, r);
  if (r->prev) join(map, r->prev);
}

/* ---- the map's operations ---- */

uint32_t rg_alloc(rgmap_t * map, uint32_t npages, int state, int prot, uint32_t flags)
{
  region_t * next = NULL, * prev, * r = map->fresh;
  uint32_t first;
  if (npages == 0 || npages > USERMAXPAGE - USERMINPAGE + 1) return RG_NOROOM;
  if (map->gone && r->end - r->bgn + 1 == npages) {
    map->gone = 0;
    r->state = (uint16_t)state;
    r->prot = (uint16_t)prot;
    r->flags = flags;
    map->hint = r;
    return r->bgn;
  }
  settle(map);
  /* first fit: the first gap that holds npages, else after the last one */
  if (maxgap(map->root) >= npages) {
    next = map->root;
    while (maxgap(next->left) >= npages || next->gap < npages)
      next = maxgap(next->left) >= npages ? next->left : next->right;
  }
  prev = next ? next->prev : map->last;
  first = prev ? prev->end + 1 : USER_DEFAULT_PAGE;
  if (first < USER_DEFAULT_PAGE) first = USER_DEFAULT_PAGE;    /* (never in a low gap) */
  if (!next && (first > USERMAXPAGE || USERMAXPAGE - first + 1 < npages)) return RG_NOROOM;
  if ((r = newRegion(map, first, first + npages - 1, state, prot, flags)) == NULL) return RG_NOROOM;
  linkAfter(map, r, prev);
  map->hint = map->fresh = r;
  return first;
}

int rg_insert(rgmap_t * map, uint32_t first, uint32_t npages, int state, int prot,
              uint32_t flags)
{
  uint32_t end = first + npages - 1;
  region_t * next;
  if (npages == 0 || first < USERMINPAGE || end < first || end > USERMAXPAGE) return -1;
  settle(map);
  next = locate(map, first);
  if (next && next->bgn <= end) return -1;          /* taken */
  return place(map, next ? next->prev : map->last, next, first, end, state, prot, flags);
}

int rg_covered(rgmap_t * map, uint32_t first, uint32_t npages, uint32_t * flags,
               uint32_t * states)
{
  uint32_t end = first + npages - 1, next_page = first, f = 0, st = 0;
  region_t * run;
  int all = 1;
  if (flags) *flags = 0;
  if (states) *states = 0;
  if (npages == 0 || end < first) return 0;
  if (map->gone) settle(map);
  run = locate(map, first);
  if (run && run->bgn <= first && run->end >= end) {         /* all in one */
    if (flags) *flags = run->flags;
    if (states) *states = 1u << run->state;
    return 1;
  }
  for (; run && run->bgn <= end; run = run->next) {
    if (run->bgn > next_page) all = 0;             /* a free page before it */
    f |= run->flags;
    st |= 1u << run->state;
    next_page = run->end + 1;
    if (run->end >= end) break;
  }
  if (!run || run->bgn > end || next_page <= end) all = 0;
  if (flags) *flags = f;
  if (states) *states = st;
  return all;
}

int rg_cut(rgmap_t * map, uint32_t first, uint32_t npages)
{
  uint32_t end = first + npages - 1;
  region_t * run, * tail = NULL;
  if (npages == 0) return 0;
  if (end < first) return -1;
  run = map->fresh;
  if (run && !map->gone && run->bgn == first && run->end == end) {
    map->gone = 1;
    return 0;
  }
  settle(map);
  run = locate(map, first);
  /* one region around the range: split, its tail a new region (made
     first: nothing changes without it) */
  if (run && run->bgn < first && run->end > end) {
    if ((tail = newRegion(map, end + 1, run->end, run->state, run->prot, run->flags)) == NULL)
      return -1;
    run->end = first - 1;
    linkAfter(map, tail, run);
    return 0;
  }
  /* else each cut: a region inside the range goes, one across one of its
     ends is trimmed */
  while (run && run->bgn <= end) {
    region_t * next = run->next;
    if (run->bgn >= first && run->end <= end) dropRegion(map, run);
    else if (run->bgn < first) {
      run->end = first - 1;
      setGap(map, next);
    } else {
      run->bgn = end + 1;
      setGap(map, run);
    }
    run = next;
  }
  return 0;
}

int rg_remove(rgmap_t * map, uint32_t first, uint32_t npages)
{
  if (npages == 0) return 0;
  if (!rg_covered(map, first, npages, NULL, NULL)) return -1;
  return rg_cut(map, first, npages);
}

int rg_change(rgmap_t * map, uint32_t first, uint32_t npages, int state, int prot,
              uint32_t set, uint32_t clear)
{
  uint32_t end = first + npages - 1;
  region_t * start, * last, * run, * head = NULL, * tail = NULL;
  settle(map);
  if (!rg_covered(map, first, npages, NULL, NULL)) return -1;
  start = locate(map, first);
  for (last = start; last->end < end; last = last->next) ;
  /* (one region, as it is to be already: nothing to split or join) */
  if (start == last && (state == RG_KEEP || start->state == state) &&
      (prot == RG_KEEP || start->prot == prot) && ((start->flags | set) & ~clear) == start->flags)
    return 0;
  /* the splits' regions first: nothing changes without them */
  if (start->bgn < first &&
      (head = newRegion(map, first, start->end, start->state, start->prot, start->flags)) == NULL)
    return -1;
  if (last->end > end &&
      (tail = newRegion(map, end + 1, last->end, last->state, last->prot, last->flags)) == NULL) {
    if (head) freeRegion(map, head);
    return -1;
  }
  if (head) {                       /* [start->bgn, first) stays as it was */
    start->end = first - 1;
    linkAfter(map, head, start);
    if (last == start) last = head;
    start = head;
  }
  if (tail) {                       /* (end, last->end] stays as it was */
    last->end = end;
    linkAfter(map, tail, last);
  }
  for (run = start; ; run = run->next) {
    if (state != RG_KEEP) run->state = (uint16_t)state;
    if (prot != RG_KEEP) run->prot = (uint16_t)prot;
    run->flags = (run->flags | set) & ~clear;
    if (run == last) break;
  }
  /* neighbours alike joined, from the one before the range to the one
     after it */
  run = start->prev ? start->prev : start;
  last = last->next;
  while (run && run != last) {
    region_t * next = run->next, * after = next ? next->next : NULL;
    if (join(map, run)) {
      if (next == last) last = after;
    } else run = next;
  }
  return 0;
}

region_t * rg_find(rgmap_t * map, uint32_t page)
{
  region_t * r = locate(map, page);
  return r && r->bgn <= page && !(map->gone && r == map->fresh) ? r : NULL;
}

/* a tree of the n regions from *run on, as they are linked: its root */
static region_t * grow(region_t ** run, uint32_t n, region_t * parent)
{
  region_t * left, * r;
  if (n == 0) return NULL;
  left = grow(run, n / 2, NULL);
  r = *run;
  *run = r->next;
  r->parent = parent;
  if ((r->left = left) != NULL) left->parent = r;
  r->right = grow(run, n - n / 2 - 1, r);
  pull(r);
  return r;
}

int rg_copy(rgmap_t * to, rgmap_t * source)
{
  region_t * run, * r;
  uint32_t n = 0;
  rg_init(to);
  settle(source);
  for (run = source->first; run; run = run->next) {
    if (run->flags & RG_DONTFORK) continue;
    if ((r = newRegion(to, run->bgn, run->end, run->state, run->prot, run->flags)) == NULL) {
      rg_freeAll(to);
      return -1;
    }
    r->prev = to->last;
    r->gap = gapOf(r);
    if (to->last) to->last->next = r; else to->first = r;
    to->last = r;
    n++;
  }
  run = to->first;
  to->root = grow(&run, n, NULL);
  return 0;
}

void rg_freeAll(rgmap_t * map)
{
  region_t * run, * next;
  for (run = map->first; run; run = next) { next = run->next; kfree(run); }
  for (run = map->spare; run; run = next) { next = run->next; kfree(run); }
  rg_init(map);
}
