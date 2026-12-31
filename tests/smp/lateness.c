/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* lateness: how late a sleeping thread runs again (mynos-m3mx.36). THREADS
   threads (default 1) each sleep MS milliseconds (default 10) in a loop,
   for SECONDS (default 600), and print each wake-up later than LIMIT ms
   (default 30), with the time since boot (CLOCK_MONOTONIC, ms):
     lateness: T ms: thread N slept S ms (asked MS)
   then a summary: wake-ups, the worst, how many over LIMIT. Beside another
   program, it tells a stall of the scheduler (everyone late) from one of
   that program's own. Usage: lateness [MS [LIMIT [SECONDS [THREADS]]]] */

#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <pthread.h>

static int ms = 10, limit = 30, seconds = 600;
static pthread_mutex_t out = PTHREAD_MUTEX_INITIALIZER;

static long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}

static void * run(void * arg)
{
  long n = (long)arg, end = now_ms() + seconds * 1000L, wakes = 0, over = 0, worst = 0;
  struct timespec d = { ms / 1000, (ms % 1000) * 1000000L };
  while (now_ms() < end) {
    long t0 = now_ms(), slept;
    nanosleep(&d, NULL);
    slept = now_ms() - t0;
    wakes++;
    if (slept > worst) worst = slept;
    if (slept - ms > limit) {
      over++;
      pthread_mutex_lock(&out);
      printf("lateness: %ld ms: thread %ld slept %ld ms (asked %d)\n", now_ms(), n, slept, ms);
      fflush(stdout);
      pthread_mutex_unlock(&out);
    }
  }
  pthread_mutex_lock(&out);
  printf("lateness: thread %ld: %ld wake-ups, the worst %ld ms, %ld over %d ms late\n", n, wakes, worst, over, limit);
  fflush(stdout);
  pthread_mutex_unlock(&out);
  return NULL;
}

int main(int argc, char ** argv)
{
  int threads = 1, i;
  pthread_t t[16];
  if (argc > 1) ms = atoi(argv[1]);
  if (argc > 2) limit = atoi(argv[2]);
  if (argc > 3) seconds = atoi(argv[3]);
  if (argc > 4) threads = atoi(argv[4]);
  if (threads < 1) threads = 1;
  if (threads > 16) threads = 16;
  printf("lateness: from %ld ms, %d thread(s), %d ms sleeps\n", now_ms(), threads, ms);
  fflush(stdout);
  for (i = 0; i < threads; i++) pthread_create(&t[i], NULL, run, (void *)(long)i);
  for (i = 0; i < threads; i++) pthread_join(t[i], NULL);
  return 0;
}
