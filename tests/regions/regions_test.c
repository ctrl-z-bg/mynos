/* The kernel's map of regions (mynos-core/kernel/mem/regions.c) checked on
   the host: random operations on a small space, each compared with a plain
   table of its pages (what each is, first fit by looking at them all), the
   tree's rules checked after each; kmalloc failing now and then (then
   nothing may change). regions_test [OPERATIONS [SEED]] */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>

/* the kernel's headers, as far as regions.c needs them */
#define __GLOBAL_H__
#define __DYNALLOC_H__
#define USERMINPAGE 0x40000U
#define USERMAXPAGE (USERMINPAGE + PAGES - 1)
#define PAGES 600
static int live, failing;
static void * kmalloc(unsigned n) { if (failing && rand() % 4 == 0) return NULL; live++; return malloc(n); }
static void kfree(void * p) { live--; free(p); }
#include "../../mynos-core/kernel/mem/regions.c"

/* (made: for the regions never joined, the kernel's and those given
   frames, the operation that made them) */
typedef struct { int used, state, prot; uint32_t flags; long made; } page_t;
static page_t pg[PAGES];
static long op;

static void fail(const char * what) { printf("regions: FAIL at operation %ld: %s\n", op, what); exit(1); }

static uint32_t nodes;
static void tree(region_t * r, region_t * parent)
{
  uint32_t a, b, g;
  if (!r) return;
  nodes++;
  if (r->parent != parent) fail("a parent");
  tree(r->left, r);
  tree(r->right, r);
  a = height(r->left); b = height(r->right);
  if (r->height != (a > b ? a : b) + 1 || a > b + 1 || b > a + 1) fail("not balanced");
  g = r->gap;
  if (maxgap(r->left) > g) g = r->left->maxgap;
  if (maxgap(r->right) > g) g = r->right->maxgap;
  if (g != r->maxgap) fail("a largest gap");
  if (r->left && r->left->end >= r->bgn) fail("the left child's order");
  if (r->right && r->right->bgn <= r->end) fail("the right child's order");
}

static void check(rgmap_t * map, page_t * t)
{
  region_t * r, * prev = NULL;
  uint32_t n = 0, p = USERMINPAGE;
  int hint = map->hint == NULL, fresh = map->fresh == NULL;
  if (map->gone && !map->fresh) fail("a region given back, and none");
  for (r = map->first; r; prev = r, r = r->next) {
    n++;
    if (r == map->hint) hint = 1;
    if (r == map->fresh) fresh = 1;
    if (r->prev != prev || r->bgn > r->end || (prev && prev->end >= r->bgn)) fail("the list");
    if (r->gap != r->bgn - (prev ? prev->end + 1 : USERMINPAGE)) fail("a gap");
    for (; p < r->bgn; p++) if (t[p - USERMINPAGE].used) fail("a page missing");
    /* (given back, kept for the next of as many pages) */
    if (map->gone && r == map->fresh) {
      for (; p <= r->end; p++) if (t[p - USERMINPAGE].used) fail("a page of a region given back");
      continue;
    }
    for (; p <= r->end; p++) {
      page_t * q = &t[p - USERMINPAGE];
      if (q->made != t[r->bgn - USERMINPAGE].made) fail("two regions to keep apart, joined");
      if (!q->used || q->state != r->state || q->prot != r->prot || q->flags != r->flags) fail("a page");
    }
  }
  for (; p <= USERMAXPAGE; p++) if (t[p - USERMINPAGE].used) fail("a page missing at the end");
  if (map->last != prev) fail("the last");
  if (!hint || !fresh) fail("a hint to a region that is gone");
  nodes = 0;
  tree(map->root, NULL);
  if (nodes != n) fail("the tree's regions and the list's");
}

static uint32_t firstFit(uint32_t n)
{
  uint32_t i, run = 0;
  for (i = 0; i < PAGES; i++) {
    run = pg[i].used ? 0 : run + 1;
    if (run == n) return USERMINPAGE + i - n + 1;
  }
  return RG_NOROOM;
}

int main(int argc, char ** argv)
{
  long n = argc > 1 ? atol(argv[1]) : 300000;
  unsigned most = 0;
  uint32_t got_at = 0, got_n = 0;
  rgmap_t map, child;
  srand(argc > 2 ? atoi(argv[2]) : 1);
  rg_init(&map);
  for (op = 0; op < n; op++) {
    uint32_t a = rand() % PAGES, len = 1 + (rand() % 8 ? rand() % 4 : rand() % 60), i, f = 0, s = 0, want_f = 0, want_s = 0;
    int state = rand() % 2, prot = state ? rand() % 3 : 0, all = 1, any = 0, r;
    uint32_t flags = rand() % 5 ? 0 : 1u << rand() % 4, first = USERMINPAGE + a, got, want, set, clear;
    int what = rand() % 10;
    long made = flags & (RG_KERNEL | RG_MAPPED) ? op + 1 : 0;
    page_t was[PAGES];
    if (a + len > PAGES) len = PAGES - a;
    for (i = a; i < a + len; i++) {
      if (pg[i].used) { any = 1; want_f |= pg[i].flags; want_s |= 1u << pg[i].state; } else all = 0;
    }
    failing = rand() % 10 == 0;
    memcpy(was, pg, sizeof pg);
    /* (often the last pages had, given back, then as many again) */
    if (got_n && rand() % 3 == 0) {
      a = got_at - USERMINPAGE; len = got_n; first = got_at;
      for (i = a, all = 1, any = 0, want_f = want_s = 0; i < a + len; i++)
        if (pg[i].used) { any = 1; want_f |= pg[i].flags; want_s |= 1u << pg[i].state; } else all = 0;
      what = all ? 4 + rand() % 2 : 0;
    }
    switch (what) {
    case 0: case 1:
      want = firstFit(len);
      got = rg_alloc(&map, len, state, prot, flags);
      if (got == RG_NOROOM) { if (!failing && want != RG_NOROOM) fail("no room found"); break; }
      if (got != want) fail("not the first room");
      got_at = got; got_n = len;
      for (i = 0; i < len; i++) pg[got - USERMINPAGE + i] = (page_t){ 1, state, prot, flags, made };
      break;
    case 2:
      r = rg_insert(&map, first, len, state, prot, flags);
      if (r == 0 && any) fail("inserted over a region");
      if (r < 0 && !any && !failing) fail("not inserted");
      if (r == 0) for (i = a; i < a + len; i++) pg[i] = (page_t){ 1, state, prot, flags, made };
      break;
    case 3: case 4:
      r = rg_cut(&map, first, len);
      if (r < 0 && !failing) fail("not cut");
      if (r == 0) for (i = a; i < a + len; i++) memset(&pg[i], 0, sizeof pg[i]);
      break;
    case 5:
      r = rg_remove(&map, first, len);
      if (r == 0 && !all) fail("free pages removed");
      if (r < 0 && all && !failing) fail("not removed");
      if (r == 0) for (i = a; i < a + len; i++) memset(&pg[i], 0, sizeof pg[i]);
      break;
    case 6:
      set = rand() % 4 ? 0 : RG_DONTFORK;
      clear = set || rand() % 4 ? 0 : RG_DONTFORK;
      if (rand() % 4 == 0) state = RG_KEEP;
      if (rand() % 4 == 0) prot = RG_KEEP;
      r = rg_change(&map, first, len, state, prot, set, clear);
      if (r == 0 && !all) fail("free pages changed");
      if (r < 0 && all && !failing) fail("not changed");
      if (r == 0) for (i = a; i < a + len; i++) {
        if (state != RG_KEEP) pg[i].state = state;
        if (prot != RG_KEEP) pg[i].prot = prot;
        pg[i].flags = (pg[i].flags | set) & ~clear;
      }
      break;
    case 7:
      if (rg_covered(&map, first, len, &f, &s) != all) fail("covered");
      if (f != want_f || s != want_s) fail("the flags or states of a range");
      break;
    case 8:
      {
        region_t * x = rg_find(&map, first);
        if ((x != NULL) != pg[a].used || (x && (first < x->bgn || first > x->end))) fail("find");
      }
      break;
    case 9:
      if (rand() % 8 == 0) {            /* a child's: the pages not inherited left out */
        if (rg_copy(&child, &map) == 0) {
          for (i = 0; i < PAGES; i++) if (pg[i].flags & RG_DONTFORK) memset(&was[i], 0, sizeof was[i]);
          check(&child, was);
        } else if (!failing) fail("not copied");
        rg_freeAll(&child);
      }
      break;
    }
    failing = 0;
    check(&map, pg);
    if (nodes > most) most = nodes;
    if (rand() % 20000 == 0) { rg_freeAll(&map); memset(pg, 0, sizeof pg); if (live) fail("regions not freed"); }
  }
  rg_freeAll(&map);
  if (live) fail("regions not freed");
  printf("regions: %ld operations, at most %u regions: all checks passed\n", n, most);
  return 0;
}
