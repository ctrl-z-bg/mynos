/* thtop: which threads had the processors, every half second (mynos-5xe5):
   a line per thread that ran meanwhile, its milliseconds (the timer's
   ticks that found it running), and the idle time.
     thtop SECONDS
   Lines "thtop T PID NAME TID THREADNAME MS"; "thtop T idle MS".
   Built like the services (musl, libmynos, 0x40000000). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "mynos.h"

#define MOST 4096
static struct { int pid, tid; unsigned int ms; } seen[MOST];
static int nseen;

static unsigned int before(int pid, int tid, unsigned int ms)
{
  int i;
  for (i = 0; i < nseen; i++)
    if (seen[i].pid == pid && seen[i].tid == tid) {
      unsigned int d = ms - seen[i].ms;
      seen[i].ms = ms;
      return d;
    }
  if (nseen < MOST) { seen[nseen].pid = pid; seen[nseen].tid = tid; seen[nseen].ms = ms; nseen++; }
  return 0;
}

int main(int argc, char ** argv)
{
  static mynos_process_t ps[512];
  static mynos_thread_t th[256];
  int secs = argc > 1 ? atoi(argv[1]) : 10, round, n, i, j, m;
  unsigned int st[6], idle0 = 0;
  struct timespec t0, t;
  setvbuf(stdout, NULL, _IOLBF, 0);
  clock_gettime(CLOCK_MONOTONIC, &t0);
  for (round = 0; round <= secs * 2; round++) {
    clock_gettime(CLOCK_MONOTONIC, &t);
    double now = t.tv_sec - t0.tv_sec + (t.tv_nsec - t0.tv_nsec) / 1e9;
    n = mynos_processes(ps, 512);
    for (i = 0; i < n; i++) {
      m = mynos_threads(ps[i].pid, th, 256);
      for (j = 0; j < m; j++) {
        unsigned int d = before(ps[i].pid, th[j].tid, th[j].ms);
        if (round && d) printf("thtop %.1f %d %.16s %d %.16s %u\n", now, ps[i].pid, ps[i].name, th[j].tid, th[j].name, d);
      }
    }
    if (mynos_procstat(0, st) == 0) {
      if (round) printf("thtop %.1f idle %u\n", now, (st[0] - idle0) * 10);
      idle0 = st[0];
    }
    usleep(500000);
  }
  return 0;
}
