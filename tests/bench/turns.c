/* What waits for whom beside threads that only compute (mynos-5c35): each
   measure repeated for a second or so with 0, 1, 2, 4 and 8 of them, in
   this process; and how much of the processors is left to them.

   turns SMP      (how many processors the machine has, for the shares)
     call        a request to a service and its answer (tmpfs: a stat)
     map         a file mapped at a fixed address over another (pagerd's,
                 tests/dyn's fixed_race)
     fault       a page of a mapped file touched the first time
     pipe        a byte to a child and back, by two pipes
     sleep       a sleep of 1 ms
     share       what the busy threads counted meanwhile, against what as
                 many count with nobody else: 100 is all of it */
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <mynos.h>

#define MOST 8
static struct { volatile unsigned long n; char pad[120]; } counts[MOST];
static volatile int stop;

static void * busy(void * v)
{
  int i = (int)(long)v;
  while (!stop) { int k; for (k = 0; k < 1000; k++) __asm__ volatile (""); counts[i].n++; }
  return NULL;
}

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static unsigned long counted(void)
{
  unsigned long s = 0;
  int i;
  for (i = 0; i < MOST; i++) s += counts[i].n;
  return s;
}

static int lib = -1, to[2], back[2];
static char * at, * file;
static size_t page_n;

static void do_call(void) { struct stat st; if (stat("/tmp/turns", &st) < 0) { printf("turns: stat failed\n"); exit(1); } }
static void do_map(void)
{
  static int i;
  if (mmap(at, 65536, PROT_READ, MAP_PRIVATE | MAP_FIXED, lib, (i++ & 1) * 4096) != at) { printf("turns: map failed\n"); exit(1); }
}
static void do_fault(void)
{
  static volatile char sink;
  if (page_n % 180 == 0) {
    if (file) munmap(file, 180 * 4096);
    file = mmap(NULL, 180 * 4096, PROT_READ, MAP_PRIVATE, lib, 0);
    if (file == MAP_FAILED) { printf("turns: map failed\n"); exit(1); }
  }
  sink = file[(page_n++ % 180) * 4096];
  (void)sink;
}
static void do_pipe(void) { char c = 1; if (write(to[1], &c, 1) != 1 || read(back[0], &c, 1) != 1) { printf("turns: pipe failed\n"); exit(1); } }
static void do_sleep(void) { struct timespec t = { 0, 1000000 }; nanosleep(&t, NULL); }

static const struct { const char * name; void (*f)(void); } what[] = {
  { "call", do_call }, { "map", do_map }, { "fault", do_fault }, { "pipe", do_pipe }, { "sleep", do_sleep },
};

int main(int argc, char ** argv)
{
  static const int with[] = { 0, 1, 2, 4, 8 };
  double alone[5] = { 0 };
  unsigned int w, k;
  int i;
  pid_t pid;
  setvbuf(stdout, NULL, _IOLBF, 0);
  close(open("/tmp/turns", O_CREAT | O_WRONLY, 0644));
  lib = open("/lib.so", O_RDONLY);
  at = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (lib < 0 || at == MAP_FAILED || pipe(to) < 0 || pipe(back) < 0) { printf("turns: cannot begin\n"); return 1; }
  if ((pid = fork()) == 0) { char c; while (read(to[0], &c, 1) == 1 && write(back[1], &c, 1) == 1) ; _exit(0); }
  printf("turns: %ld processors\n", sysconf(_SC_NPROCESSORS_ONLN));
  for (w = 0; w < sizeof with / sizeof with[0]; w++) {
    pthread_t t[MOST];
    stop = 0;
    for (i = 0; i < with[w]; i++) pthread_create(&t[i], NULL, busy, (void *)(long)i);
    if (with[w]) {                      /* nobody else: the main thread asleep */
      unsigned long c0; double t0;
      sleep(1); c0 = counted(); t0 = now(); sleep(1);
      alone[w] = (counted() - c0) / (now() - t0);
    }
    for (k = 0; k < sizeof what / sizeof what[0]; k++) {
      double t0 = now(), t1, worst = 0, last = t0;
      unsigned long c0 = counted();
      long n = 0;
      do {
        what[k].f(); n++;
        t1 = now();
        if (t1 - last > worst) worst = t1 - last;
        last = t1;
      } while (t1 - t0 < 1.0);
      printf("turns: busy %d  %-6s %9.3f ms each, worst %6.0f ms", with[w], what[k].name, (t1 - t0) * 1000 / n, worst * 1000);
      if (with[w]) printf(", share %3.0f", 100 * ((counted() - c0) / (t1 - t0)) / alone[w]);
      printf("\n");
    }
    stop = 1;
    for (i = 0; i < with[w]; i++) pthread_join(t[i], NULL);
  }
  close(to[1]);
  waitpid(pid, NULL, 0);
  printf("turns: over\n");
  return 0;
}
