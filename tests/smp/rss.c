/* rss: a process's pages in memory, as procstat says them (native 38:
   ps, sysinfo, getrusage(RUSAGE_SELF), the OOM killer), on the three
   architectures (mynos-1ryo).
   The kernel kept no count: each call read every entry of every page
   table, under the big lock, about 2 ms in Wine's space, while every other
   processor waited. Now each page table keeps its count (pte_set).
     1. procstat with 2048 page tables in 100 us at most (it reads a word
        for each table now: about 10; before, every entry: 2.4 ms); on
        the i386, 256 tables of 1024 entries (4 MB each, a 1 GB space)
     2. another thread's system calls beside a thread calling it in a loop:
        each waits 20 us more at most, as beside any short call (the big
        lock); before, 1.2 ms
     3. the count as the pages come and go: 1000 touched, +1000; unmapped,
        -1000; made inaccessible (their frames kept), the same; read-only
        pages never touched, nothing
     4. after fork: the child's count as the parent's, and the same after
        it writes 500 pages (copied, each replacing a shared one); the
        parent's unchanged when the child has ended
   The kernel checks each page table's count as a process ends and says
   "rss: a page table" if one was wrong (tools/run-tests.sh rejects it).
   Booted on its own (tools/run-tests.sh, lane a). */
#define _GNU_SOURCE
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include "mynos.h"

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

static long rss(void)
{
  unsigned int st[6];
  return mynos_procstat(getpid(), st) == 0 ? (long)st[3] : -1;
}

static double asks(int n)
{
  double t0 = now();
  int k;
  for (k = 0; k < n; k++) rss();
  return now() - t0;
}

static double calls(int n)
{
  double t0 = now();
  int k;
  for (k = 0; k < n; k++) getppid();
  return now() - t0;
}

/* the page tables made for check 1: one every TABLE_SPAN bytes */
#if defined(__i386__)
#define TABLES 256
#define TABLE_SPAN (4UL << 20)
#else
#define TABLES 2048
#define TABLE_SPAN (2UL << 20)
#endif
#define SPACE ((unsigned long)TABLES * TABLE_SPAN)

static volatile int stop;
static void * asker(void * v)
{
  (void)v;
  while (!stop) rss();
  return NULL;
}

/* within a few pages of what is expected: the program's own stdio,
   stacks and heap may take some meanwhile */
static int near(long got, long want) { return got >= want - 8 && got <= want + 8; }

int main(void)
{
  pthread_t t;
  double small, big, alone, beside;
  char * space, * p;
  long r0, r1, i;
  pid_t pid;
  setvbuf(stdout, NULL, _IOLBF, 0);

  /* 1 */
  asks(100);
  small = asks(2000);
  space = mmap(NULL, SPACE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
  if (space == MAP_FAILED) { printf("FAIL %lu MB reserved\n", SPACE >> 20); return 1; }
  r0 = rss();
  for (i = 0; i < TABLES; i++) space[i * TABLE_SPAN] = 1;   /* a page in each table */
  r1 = rss();
  big = asks(2000);
  printf("rss: 2000 procstats %.1f ms, with %d page tables %.1f ms\n", small * 1e3, TABLES, big * 1e3);
  check("procstat with many page tables: 100 us at most", big / 2000 < 100e-6);
  printf("rss: %ld pages, %ld with %d touched\n", r0, r1, TABLES);
  check("a page touched in each table: one more each", near(r1 - r0, TABLES));

  /* 2 */
  calls(2000);
  alone = calls(20000);
  stop = 0;
  pthread_create(&t, NULL, asker, NULL);
  usleep(20000);
  /* (the least of five: a host with other work takes a virtual processor away
     now and then, with the kernel's lock; what the kernel costs is in all) */
  for (beside = calls(20000), i = 0; i < 4; i++) { double b = calls(20000); if (b < beside) beside = b; }
  stop = 1;
  pthread_join(t, NULL);
  printf("rss: 20000 calls %.1f ms alone, %.1f ms beside a thread asking\n", alone * 1e3, beside * 1e3);
  /* (AArch64: 200, as it is emulated in the suite, where each call takes 12
     times as long; the fault this looks for was 3900 us on a Pi 4) */
#ifdef __aarch64__
  check("others' calls beside a thread calling procstat: 200 us more at most", (beside - alone) / 20000 < 200e-6);
#else
  check("others' calls beside a thread calling procstat: 20 us more at most", (beside - alone) / 20000 < 20e-6);
#endif
  munmap(space, SPACE);
  check("unmapped: those pages gone", near(rss(), r0));

  /* 3 */
  p = mmap(NULL, 1000 * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  r0 = rss();
  check("1000 pages mapped, not touched: none", near(rss(), r0));
  for (i = 0; i < 1000; i++) p[i * 4096] = 1;
  r1 = rss();
  check("1000 pages touched: +1000", near(r1 - r0, 1000));
  mprotect(p, 1000 * 4096, PROT_NONE);
  check("made inaccessible, their frames kept: the same", near(rss(), r1));
  mprotect(p, 1000 * 4096, PROT_READ | PROT_WRITE);
  munmap(p, 500 * 4096);
  check("500 of them unmapped: -500", near(rss(), r1 - 500));
  munmap(p + 500 * 4096, 500 * 4096);
  check("all unmapped: back", near(rss(), r0));
  p = mmap(NULL, 300 * 4096, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  check("300 read-only pages, never read: none", near(rss(), r0));
  munmap(p, 300 * 4096);

  /* 4 */
  p = mmap(NULL, 1000 * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  for (i = 0; i < 1000; i++) p[i * 4096] = 1;
  r1 = rss();
  /* (booted alone: no pipes; the child says by its exit status) */
  pid = fork();
  if (pid == 0) {
    long c0 = rss(), c1;
    for (i = 0; i < 500; i++) p[i * 4096] = 2;   /* copied, one by one */
    c1 = rss();
    printf("rss: parent %ld; child %ld at its start, %ld after 500 written\n", r1, c0, c1);
    _exit((c0 > r1 - 64 && c0 < r1 + 64 ? 0 : 1) | (near(c1, c0) ? 0 : 2));
  }
  {
    int st = -1;
    waitpid(pid, &st, 0);
    check("fork: the child's count as the parent's", WIFEXITED(st) && !(WEXITSTATUS(st) & 1));
    check("fork: 500 pages copied in the child, its count the same", WIFEXITED(st) && !(WEXITSTATUS(st) & 2));
    check("fork: the parent's unchanged after the child ended", near(rss(), r1));
  }
  munmap(p, 1000 * 4096);

  printf(failures ? "rss: %d checks failed\n" : "rss: all checks passed\n", failures);
  return failures != 0;
}
