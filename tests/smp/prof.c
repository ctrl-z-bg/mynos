/* prof: the timer ticks' samples of one process's threads (PROF, DEBUG,
   branch prof, mynos-5xe5: not to merge; x86-64 kernels of that branch).
     prof PID SECONDS OUT
   OUT: the samples, 16 bytes each (tid, cpu, user, source, 0, rip 64);
   OUT.maps: its regions ("first last state prot", pages, hex) at the end;
   OUT.threads: "tid name ticks enters faults lockus faultus" at the end.
   Built like the services (musl, libmynos, 0x40000000). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "mynos.h"

#define PROF_START 7
#define PROF_READ 8
#define PROF_MAPS 9
#define PROF_THREADS 10

static unsigned char buf[131072 * 16];
static unsigned int maps[65536 * 3];
static unsigned int ths[1024 * 10];

int main(int argc, char ** argv)
{
  static mynos_thread_t th[1024];
  char name[512];
  int pid, secs, n, i, j, m, total = 0;
  unsigned int st[6];
  double khz;
  FILE * out, * f;
  struct timespec t0, t;
  if (argc < 4) { fprintf(stderr, "prof PID SECONDS OUT\n"); return 2; }
  pid = atoi(argv[1]);
  secs = atoi(argv[2]);
  out = fopen(argv[3], "wb");
  if (!out) { perror(argv[3]); return 1; }
  if ((n = mynos_trace(PROF_START, 0, pid)) < 0) { fprintf(stderr, "prof: start %d\n", n); return 1; }
  clock_gettime(CLOCK_MONOTONIC, &t0);
  for (;;) {
    usleep(100000);
    n = mynos_trace(PROF_READ, buf, sizeof buf);
    if (n > 0) { fwrite(buf, 16, n, out); total += n; }
    clock_gettime(CLOCK_MONOTONIC, &t);
    if (t.tv_sec - t0.tv_sec >= secs) break;
  }
  fclose(out);
  snprintf(name, sizeof name, "%s.maps", argv[3]);
  f = fopen(name, "w");
  n = mynos_trace(PROF_MAPS, maps, sizeof maps);
  for (i = 0; f && i < n; i++)
    fprintf(f, "%x %x %u %u\n", maps[3 * i], maps[3 * i + 1], maps[3 * i + 2] & 0xffff, maps[3 * i + 2] >> 16);
  if (f) fclose(f);
  /* the cycle counter's rate: TRACE_INFO's tenth word (kHz) */
  {
    unsigned int info[10];
    memset(info, 0, sizeof info);
    mynos_trace(3, info, 10);
    khz = info[9] ? info[9] : 1e6;
  }
  snprintf(name, sizeof name, "%s.threads", argv[3]);
  f = fopen(name, "w");
  n = mynos_trace(PROF_THREADS, ths, sizeof ths);
  m = mynos_threads(pid, th, 1024);
  for (i = 0; f && i < n; i++) {
    unsigned int * e = &ths[10 * i];
    unsigned long long lc, fc;
    const char * nm = "";
    memcpy(&lc, &e[4], 8);
    memcpy(&fc, &e[6], 8);
    for (j = 0; j < m; j++) if (th[j].tid == (int)e[0]) nm = th[j].name;
    fprintf(f, "%u %.16s %u %u %u %.0f %.0f\n", e[0], nm[0] ? nm : "-", e[1], e[2], e[3],
            lc / khz * 1000, fc / khz * 1000);
  }
  if (f) fclose(f);
  mynos_trace(PROF_START, 0, 0);
  (void)st;
  printf("prof: %d samples\n", total);
  return 0;
}
