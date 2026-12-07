/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* clock: does the kernel's clock keep the time while the kernel is busy
   (mynos-rver: it counted the timer's interrupts, and those taken late
   were lost: a Pi 400 counted 194 s in 259)? For a while the machine is
   idle, then threads map, touch and unmap memory, on every processor
   (system calls and page faults, the interrupts masked, the big lock
   taken); meanwhile CLOCK_MONOTONIC, the kernel's ticks, is compared with
   the processor's counter, which nothing stops: AArch64's CNTVCT, whose
   frequency it says; x86's TSC, whose frequency is measured while idle.
   And a thread sleeps 10 ms again and again: how long it really slept.
     clock [SECONDS [THREADS [MB]]]   (10 4 8)
   More than 0.1% lost (or gained), or a sleep shorter than asked, is a
   failure. */

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>

static volatile int stop;
static size_t bytes = 8 << 20;
static long rounds[16];
static long early;                 /* sleeps shorter than asked */
static double shortest;

static uint64_t counter(void)
{
#ifdef __aarch64__
  uint64_t t;
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(t));
  return t;
#else
  uint32_t lo, hi;
  __asm__ volatile ("rdtsc" : "=a"(lo), "=d"(hi));
  return ((uint64_t)hi << 32) | lo;
#endif
}

static double mono(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

/* the clock at the moment a tick begins, and the counter then: read close
   together, or (another thread ran in between) tried again */
static double edge(uint64_t * c)
{
  static uint64_t close;                 /* the cost of a reading, undisturbed */
  uint64_t c0, c1;
  double a, b;
  int i;
  if (!close)
    for (close = ~0ULL, i = 0; i < 200; i++) {
      c0 = counter(); mono(); c1 = counter();
      if (c1 - c0 < close) close = c1 - c0;
    }
  for (;;) {
    a = mono();
    do { c0 = counter(); b = mono(); c1 = counter(); } while (b == a);
    if (b - a < 0.0015 && c1 - c0 < 20 * close) { *c = c1; return b; }
  }
}

static void * load(void * arg)
{
  long n = (long)arg;
  while (!stop) {
    size_t i;
    char * p = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) { printf("clock: FAIL no memory\n"); exit(1); }
    for (i = 0; i < bytes; i += 4096) p[i] = 1;
    munmap(p, bytes);
    rounds[n]++;
  }
  return NULL;
}

/* [seconds] of the counter, sleeping 10 ms at a time: what the clock
   counted, what the counter did (in its units), the longest sleep */
static void run(double seconds, double hz, double * clock, double * counts, double * longest, long * sleeps)
{
  struct timespec ms10 = { 0, 10000000 };
  uint64_t c0, c1, s0, s1;
  double t0 = edge(&c0), t1;
  *longest = 0; *sleeps = 0; early = 0; shortest = 1e30;
  do {
    s0 = counter();
    nanosleep(&ms10, NULL);
    s1 = counter();
    if ((double)(s1 - s0) > *longest) *longest = s1 - s0;
    if ((double)(s1 - s0) < shortest) shortest = s1 - s0;
    if ((double)(s1 - s0) < 0.0099 * hz) early++;
    (*sleeps)++;
  } while ((double)(s1 - c0) < seconds * hz);
  t1 = edge(&c1);
  *clock = t1 - t0;
  *counts = c1 - c0;
}

int main(int argc, char ** argv)
{
  double seconds = argc > 1 ? atof(argv[1]) : 10;
  int i, threads = argc > 2 ? atoi(argv[2]) : 4;
  pthread_t t[16];
  double clock, counts, longest, hz = 0, lost;
  long sleeps, total = 0;
  if (argc > 3) bytes = (size_t)atoi(argv[3]) << 20;
  if (threads > 16) threads = 16;
#ifdef __aarch64__
  { uint64_t f; __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(f)); hz = f; }
#else
  { /* five idle seconds of the clock (its edges are seen to 1 ms) */
    uint64_t c0, c1;
    struct timespec s5 = { 5, 0 };
    double a = edge(&c0), b;
    nanosleep(&s5, NULL);
    b = edge(&c1);
    hz = (c1 - c0) / (b - a);
  }
#endif
  printf("clock: the counter at %.3f MHz\n", hz / 1e6);
  run(2, hz, &clock, &counts, &longest, &sleeps);
  printf("clock: idle: %.3f s counted in %.3f, %.2f%% lost; %ld sleeps of 10 ms, %.1f ms each, %.1f to %.1f, %ld too short\n",
         clock, counts / hz, 100 * (1 - clock / (counts / hz)), sleeps, 1e3 * counts / hz / sleeps, 1e3 * shortest / hz, 1e3 * longest / hz, early);
  for (i = 0; i < threads; i++) pthread_create(&t[i], NULL, load, (void *)(long)i);
  run(seconds, hz, &clock, &counts, &longest, &sleeps);
  stop = 1;
  for (i = 0; i < threads; i++) { pthread_join(t[i], NULL); total += rounds[i]; }
  lost = 100 * (1 - clock / (counts / hz));
  printf("clock: busy (%d threads, %ld rounds of %d MB): %.3f s counted in %.3f, %.2f%% lost; "
         "%ld sleeps of 10 ms, %.1f ms each, %.1f to %.1f, %ld too short\n",
         threads, total, (int)(bytes >> 20), clock, counts / hz, lost, sleeps,
         1e3 * counts / hz / sleeps, 1e3 * shortest / hz, 1e3 * longest / hz, early);
  if (lost > 0.1 || lost < -0.1) { printf("clock: FAIL time lost\n"); return 1; }
  if (early) { printf("clock: FAIL sleeps too short\n"); return 1; }
  printf("clock: all checks passed\n");
  return 0;
}
