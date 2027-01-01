/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* dmapages: dmaAlloc's two kinds of memory, in one piece and scattered
   (MYNOS_DMA_SCATTERED, mynos-9t3u), on a machine whose memory is broken
   up: nearly all of it taken, then every other page let go. There a large
   piece is refused and as many scattered pages are given, each one's
   address its own, all zeros. What is given back is free again, to the
   page; what is refused costs nothing, addresses neither. */

#include <mynos.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/mman.h>

#define PAGE 4096ul
#define BIG 16384

static unsigned long phys[BIG];
static int bad;

static void check(int ok, const char * what) { if (!ok) { bad++; printf("dmapages: FAIL %s\n", what); } }
static long avail(void) { mynos_stats_t s; mynos_stats(&s); return (long)s.freeppages; }
static double ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static int order(const void * a, const void * b)
{
  unsigned long x = *(const unsigned long *)a, y = *(const unsigned long *)b;
  return x < y ? -1 : x > y;
}

/* n scattered pages: taken, seen whole, written, given back */
static void scattered(int n, int flags, const char * what)
{
  double t = ms();
  unsigned long * p = mynos_dmaAlloc(n | MYNOS_DMA_SCATTERED | flags, phys);
  unsigned long i, words = (unsigned long)n * PAGE / sizeof *p, runs = 1, wrong = 0;
  t = ms() - t;
  if (!p) { check(0, what); return; }
  for (i = 0; i < words; i++) wrong += p[i] != 0;
  check(wrong == 0, "scattered pages not zeros");
  for (i = 0; i < (unsigned long)n; i++) p[i * PAGE / sizeof *p] = phys[i];
  for (i = 0; i < (unsigned long)n; i++) wrong += p[i * PAGE / sizeof *p] != phys[i] || (phys[i] & (PAGE - 1)) || !phys[i];
  check(wrong == 0, "a page that is another's too");
  for (i = 1; i < (unsigned long)n; i++) runs += phys[i] != phys[i - 1] + PAGE;
  qsort(phys, (size_t)n, sizeof *phys, order);
  for (i = 1; i < (unsigned long)n; i++) wrong += phys[i] == phys[i - 1];
  check(wrong == 0, "an address given twice");
  printf("dmapages: %s: %d pages in %lu pieces, %.1f ms\n", what, n, runs, t);
  check(munmap(p, (size_t)n * PAGE) == 0, "munmap");
}

int main(void)
{
  long before, after, i, n;
  unsigned char * all;
  unsigned long one;
  void * p;
  scattered(1, 0, "one page");                  /* (the tables made: what follows costs none) */
  scattered(4096, 0, "16 MB");
  scattered(4096, MYNOS_DMA_UNCACHED, "16 MB uncached");
  before = avail();
  if (before > BIG + 4096) { scattered(BIG, MYNOS_DMA_UNCACHED, "64 MB uncached"); before = avail(); }
  for (i = 0; i < 100; i++) {
    p = mynos_dmaAlloc(256 | MYNOS_DMA_SCATTERED, phys);
    if (!p || munmap(p, 256 * PAGE) < 0) { check(0, "256 pages, a hundred times"); break; }
  }
  after = avail();
  if (after < before - 8) printf("dmapages: %ld pages free, then %ld\n", before, after);
  check(after >= before - 8, "pages lost");
  /* wrong requests */
  check(!mynos_dmaAlloc(BIG + 1 | MYNOS_DMA_SCATTERED, phys), "more than 64 MB given");
  check(!mynos_dmaAlloc(4097, &one), "a piece past 16 MB given");
  check(!mynos_dmaAlloc(16 | MYNOS_DMA_SCATTERED, (unsigned long *)4096), "addresses written where nothing is");
  check(!mynos_dmaAlloc(16 | MYNOS_DMA_SCATTERED, NULL), "scattered pages with nowhere for their addresses");
  check(avail() >= after - 8, "a wrong request costs pages");
  /* memory broken up */
  n = avail() - 1500;
  all = mmap(NULL, (size_t)n * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (all == MAP_FAILED) { check(0, "mmap"); return 1; }
  for (i = 0; i < n && avail() > 1000; i++) all[(unsigned long)i * PAGE] = 1;
  n = i;
  check(!mynos_dmaAlloc(4096 | MYNOS_DMA_SCATTERED, phys), "more pages than are free given");
  for (i = 0; i < n; i += 2) madvise(all + (unsigned long)i * PAGE, PAGE, MADV_DONTNEED);
  before = avail();
  /* (each refusal once cost 16 MB of addresses: 300 would be all an i386
     program has) */
  for (i = 0; i < 300; i++) if (mynos_dmaAlloc(4096, &one)) { check(0, "memory not broken up: nothing proved"); break; }
  check(avail() >= before - 8, "a refusal costs pages");
  scattered(4096, MYNOS_DMA_UNCACHED, "16 MB, every other page taken");
  for (i = 1; i < n; i += 2) if (all[(unsigned long)i * PAGE] != 1) { check(0, "another's page written"); break; }
  check(avail() >= before - 24, "pages lost at the end");
  munmap(all, (size_t)n * PAGE);
  printf(bad ? "dmapages: %d failed\n" : "dmapages: all checks passed\n", bad);
  return bad != 0;
}
