/* Measures for memory shared through the pager (mynos-otuj.3): what a file
   mapped costs as pagerd is, before its pages are shared, and after. For
   the dynamic loader: a library of LIB_KB mapped whole by each program.

   maps FILE...   for each file, in microseconds, the median of 5 runs:
     fault       a page of the kernel's own, touched
     read        the file read whole, 16 KB at a time
     map         mmap and munmap, no page touched
     first       each page touched once, in order, the first time (nothing
                 kept): for a page, and whole
     touch       the same, the median
     again       the same just after, the file mapped a second time
     together    1, 2, 4 and 8 processes that map and touch it at once:
                 until the last has done
     memory      the pages that 8 processes take, all mapping it */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <mynos.h>

#define PAGE 4096
#define RUNS 5

/* the processor's counter, its rate measured against the clock (which goes
   by milliseconds) */
static unsigned long long counter(void)
{
#if defined(__aarch64__)
  unsigned long long v;
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(v));
  return v;
#else
  unsigned int lo, hi;
  __asm__ volatile ("lfence; rdtsc" : "=a"(lo), "=d"(hi));
  return (unsigned long long)hi << 32 | lo;
#endif
}

static double rate;                       /* counts in a microsecond */

static double clock_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

static void calibrate(void)
{
  double t0 = clock_us(), t;
  unsigned long long c;
  while ((t = clock_us()) == t0) ;
  c = counter();
  while (clock_us() - t < 200000) ;
  rate = (counter() - c) / 200000.0;
}

static double now(void) { return counter() / rate; }

static int by_value(const void * a, const void * b)
{
  double x = *(const double *)a, y = *(const double *)b;
  return x < y ? -1 : x > y;
}

static double median(double * v)
{
  qsort(v, RUNS, sizeof *v, by_value);
  return v[RUNS / 2];
}

static unsigned int free_pages(void)
{
  mynos_stats_t s;
  mynos_stats(&s);
  return s.freeppages;
}

static volatile unsigned int sum;

static void touch(const volatile char * p, size_t size)
{
  size_t i;
  for (i = 0; i < size; i += PAGE) sum += p[i];
}

static double faults(void)
{
  double v[RUNS];
  int i;
  for (i = 0; i < RUNS; i++) {
    char * p = mmap(NULL, 256 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    int k;
    double t = now();
    for (k = 0; k < 256; k++) p[k * PAGE] = 1;
    v[i] = (now() - t) / 256;
    munmap(p, 256 * PAGE);
  }
  return median(v);
}

static double reading(const char * path)
{
  static char buf[16384];
  double v[RUNS];
  int i;
  for (i = 0; i < RUNS; i++) {
    double t = now();
    int fd = open(path, O_RDONLY);
    while (read(fd, buf, sizeof buf) > 0) ;
    close(fd);
    v[i] = now() - t;
  }
  return median(v);
}

static char * map(const char * path, size_t size)
{
  int fd = open(path, O_RDONLY);
  char * p = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
  close(fd);
  if (p == MAP_FAILED) { perror("maps: mmap"); exit(1); }
  return p;
}

static double together(const char * path, size_t size, int n, unsigned int * pages)
{
  int go[2], done[2], stay[2], i;
  unsigned int before = free_pages();
  char c;
  double t;
  pipe(go); pipe(done); pipe(stay);
  for (i = 0; i < n; i++)
    if (fork() == 0) {
      char * p;
      close(go[1]); close(stay[1]);
      read(go[0], &c, 1);
      p = map(path, size);
      touch(p, size);
      write(done[1], "d", 1);
      read(stay[0], &c, 1);                /* (until everyone is counted) */
      _exit(0);
    }
  mynos_sleep(200000);
  before = free_pages();
  t = now();
  for (i = 0; i < n; i++) write(go[1], "g", 1);
  for (i = 0; i < n; i++) read(done[0], &c, 1);
  t = now() - t;
  *pages = before > free_pages() ? before - free_pages() : 0;
  close(go[0]); close(go[1]); close(done[0]); close(done[1]); close(stay[0]); close(stay[1]);
  while (waitpid(-1, NULL, 0) > 0) ;
  return t;
}

int main(int argc, char ** argv)
{
  int a, i;
  calibrate();
  printf("maps: fault, the kernel's: %.2f us\n", faults());
  for (a = 1; a < argc; a++) {
    struct stat st;
    double m[RUNS], t1[RUNS], t2[RUNS];
    unsigned int pages = 0;
    int n;
    if (stat(argv[a], &st) < 0) { perror(argv[a]); continue; }
    n = (int)((st.st_size + PAGE - 1) / PAGE);
    printf("maps: %s: %ld bytes, %d pages\n", argv[a], (long)st.st_size, n);
    printf("maps:   read whole: %.0f us\n", reading(argv[a]));
    for (i = 0; i < RUNS; i++) {
      double t = now();
      char * p = map(argv[a], st.st_size), * q;
      munmap(p, st.st_size);
      m[i] = now() - t;
      p = map(argv[a], st.st_size);
      t = now();
      touch(p, st.st_size);
      t1[i] = now() - t;
      q = map(argv[a], st.st_size);
      t = now();
      touch(q, st.st_size);
      t2[i] = now() - t;
      munmap(p, st.st_size);
      munmap(q, st.st_size);
    }
    printf("maps:   map and unmap: %.0f us\n", median(m));
    printf("maps:   the first time: %.1f us a page, %.0f whole\n", t1[0] / n, t1[0]);
    printf("maps:   touch each page: %.1f us a page, %.0f whole\n", median(t1) / n, median(t1));
    printf("maps:   again, mapped twice: %.1f us a page, %.0f whole\n", median(t2) / n, median(t2));
    for (i = 1; i <= 8; i *= 2) {
      double t = together(argv[a], st.st_size, i, &pages);
      printf("maps:   %d at once: %.0f us, %u pages\n", i, t, pages);
    }
    fflush(stdout);
  }
  printf("maps: over\n");
  return 0;
}
