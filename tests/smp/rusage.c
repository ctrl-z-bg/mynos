/* rusage: getrusage(RUSAGE_THREAD) in a process with a large address space
   (mynos-5xe5). Wine's NtYieldExecution asks for it twice at each
   sched_yield, and libmynos answered with procstat's count of the pages in
   memory, all the page tables walked under the kernel's lock: wined3d's
   thread yielding in a loop kept every other processor waiting.
     1. its cost with 2048 page tables as without them (3 times at most;
        before, it grew with them: hundreds of times)
     2. another thread's system calls beside a thread asking for it in a
        loop: each waits 20 us more at most, as in rss.c (before, it waited
        for milliseconds). Some of it is the kernel's one lock going from a
        processor to another: 0.1 us where they share a cache, 0.8 between
        the far ones of a host with two chips, whatever the kernel does
     3. the calling thread's own time: a thread that computes 400 ms has
        most of it, one that sleeps meanwhile next to none
     4. RUSAGE_SELF still the process's: its time and its pages
   Booted on its own (tools/run-tests.sh, lane a). */
#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/resource.h>

static int failures;
static void check(const char * what, int ok)
{
  printf("%s %s\n", ok ? "ok  " : "FAIL", what);
  if (!ok) failures++;
}

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static double ms(struct timeval t) { return t.tv_sec * 1e3 + t.tv_usec / 1e3; }

/* n getrusage(RUSAGE_THREAD): the seconds */
static double asks(int n)
{
  struct rusage ru;
  double t0 = now();
  int k;
  for (k = 0; k < n; k++) getrusage(RUSAGE_THREAD, &ru);
  return now() - t0;
}

static double calls(int n)
{
  double t0 = now();
  int k;
  for (k = 0; k < n; k++) getppid();
  return now() - t0;
}

static volatile int stop;
static void * asker(void * v)
{
  struct rusage ru;
  (void)v;
  while (!stop) getrusage(RUSAGE_THREAD, &ru);
  return NULL;
}

static volatile double spun;
static void spin(double secs)
{
  double t0 = now(), x = 1;
  while (now() - t0 < secs) x = x * 1.0000001 + 1e-9;
  spun = x;
}

static double own_ms;
static void * sleeper(void * v)
{
  struct rusage a, b;
  (void)v;
  getrusage(RUSAGE_THREAD, &a);
  usleep(400000);
  getrusage(RUSAGE_THREAD, &b);
  own_ms = ms(b.ru_utime) - ms(a.ru_utime);
  return NULL;
}

int main(void)
{
  struct rusage a, b;
  pthread_t t;
  double small, big, alone, beside;
  char * space;
  long i;
  setvbuf(stdout, NULL, _IOLBF, 0);

  /* 1 */
  asks(100);
  small = asks(2000);
  space = mmap(NULL, 4UL << 30, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
  if (space == MAP_FAILED) { printf("FAIL 4 GB reserved\n"); return 1; }
  for (i = 0; i < 2048; i++) space[i << 21] = 1;   /* a page table every 2 MB */
  big = asks(2000);
  printf("rusage: 2000 asks %.1f ms, with 2048 page tables %.1f ms\n", small * 1e3, big * 1e3);
  check("getrusage(RUSAGE_THREAD) with 2048 page tables as fast", big < 3 * small + 0.005);

  /* 2 */
  calls(2000);
  alone = calls(20000);
  stop = 0;
  pthread_create(&t, NULL, asker, NULL);
  usleep(20000);
  /* (the least of five: on a host with other work a virtual processor is taken
     away now and then, with the kernel's lock; what the kernel costs is in all) */
  for (beside = calls(20000), i = 0; i < 4; i++) { double b = calls(20000); if (b < beside) beside = b; }
  stop = 1;
  pthread_join(t, NULL);
  printf("rusage: 20000 calls %.1f ms alone, %.1f ms beside a thread asking\n", alone * 1e3, beside * 1e3);
  check("others' calls beside a thread asking in a loop: 20 us more at most", (beside - alone) / 20000 < 20e-6);

  /* 3 */
  pthread_create(&t, NULL, sleeper, NULL);
  getrusage(RUSAGE_THREAD, &a);
  spin(0.4);
  getrusage(RUSAGE_THREAD, &b);
  pthread_join(t, NULL);
  printf("rusage: computing 400 ms: %.0f ms its own; sleeping meanwhile: %.0f ms\n", ms(b.ru_utime) - ms(a.ru_utime), own_ms);
  check("a thread's own time: computing", ms(b.ru_utime) - ms(a.ru_utime) >= 200);
  check("a thread's own time: not the others'", own_ms < 100);

  /* 4 */
  getrusage(RUSAGE_SELF, &a);
  check("RUSAGE_SELF: the process's time", ms(a.ru_utime) >= ms(b.ru_utime));
  check("RUSAGE_SELF: its pages", a.ru_maxrss >= 2048 * 4);
  munmap(space, 4UL << 30);

  printf(failures ? "rusage: %d checks failed\n" : "rusage: all checks passed\n", failures);
  return failures != 0;
}
