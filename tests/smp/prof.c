/* prof: the timer ticks' samples of one process's threads (PROF, DEBUG,
   branch prof, mynos-5xe5: not to merge; x86-64 kernels of that branch).
     prof PID|NAME SECONDS OUT
   NAME: waits for the busiest process whose name contains it ("-": any),
   samples it until it ends, then the next, until SECONDS are over: OUT.1,
   OUT.2... The samples, 16 bytes each (tid, cpu, user, source, 0, rip 64);
   OUT.N.maps: its regions ("first last state prot", pages, hex);
   OUT.N.threads: "tid name ticks enters faults lockus faultus";
   both rewritten every second while it lives.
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
static mynos_thread_t th[1024];
static mynos_process_t ps[512];

/* the process whose name contains name ("-": any), but this one, that used
   the most processor time over 0.3 s, at least 0.15 s of it: 0 if none */
static unsigned int busy(int pid)
{
  int m = mynos_threads(pid, th, 1024), j;
  unsigned int ms = 0;
  for (j = 0; j < m; j++) ms += th[j].ms;
  return ms;
}
static int find(const char * name)
{
  static unsigned int ms0[512];
  static int pid0[512];
  int n = mynos_processes(ps, 512), i, best = 0;
  unsigned int most = 150;
  for (i = 0; i < n; i++) { pid0[i] = ps[i].pid; ms0[i] = busy(ps[i].pid); }
  usleep(300000);
  for (i = 0; i < n; i++) {
    int d;
    if (pid0[i] == getpid() || (strcmp(name, "-") && !strstr(ps[i].name, name))) continue;
    /* (less than before: a thread ended meanwhile, or it is not ours) */
    d = (int)(busy(pid0[i]) - ms0[i]);
    if (d >= (int)most) { most = d; best = pid0[i]; }
  }
  for (i = 0; i < n; i++) if (ps[i].pid == best) printf("prof: %.16s %d used %u ms of 300\n", ps[i].name, best, most);
  return best;
}

/* OUT.maps and OUT.threads: 0, or -1 if the process is gone */
static int dump(const char * out, int pid, double khz)
{
  char name[512];
  FILE * f;
  int n, m, i, j;
  n = mynos_trace(PROF_MAPS, maps, sizeof maps);
  if (n <= 0) return -1;
  snprintf(name, sizeof name, "%s.maps", out);
  if ((f = fopen(name, "w"))) {
    for (i = 0; i < n; i++)
      fprintf(f, "%x %x %u %u\n", maps[3 * i], maps[3 * i + 1], maps[3 * i + 2] & 0xffff, maps[3 * i + 2] >> 16);
    fclose(f);
  }
  n = mynos_trace(PROF_THREADS, ths, sizeof ths);
  if (n <= 0) return -1;
  m = mynos_threads(pid, th, 1024);
  snprintf(name, sizeof name, "%s.threads", out);
  if ((f = fopen(name, "w"))) {
    for (i = 0; i < n; i++) {
      unsigned int * e = &ths[10 * i];
      unsigned long long lc, fc;
      const char * nm = "";
      memcpy(&lc, &e[4], 8);
      memcpy(&fc, &e[6], 8);
      for (j = 0; j < m; j++) if (th[j].tid == (int)e[0]) nm = th[j].name;
      fprintf(f, "%u %.16s %u %u %u %.0f %.0f\n", e[0], nm[0] ? nm : "-", e[1], e[2], e[3],
              lc / khz * 1000, fc / khz * 1000);
    }
    fclose(f);
  }
  return 0;
}

int main(int argc, char ** argv)
{
  int pid, secs, n, total, ticks, run = 0, last = 0;
  double khz;
  unsigned int info[10];
  char path[512];
  FILE * out;
  struct timespec t0, t, ts;
  if (argc < 4) { fprintf(stderr, "prof PID|NAME SECONDS OUT\n"); return 2; }
  secs = atoi(argv[2]);
  memset(info, 0, sizeof info);
  mynos_trace(3, info, 10);             /* TRACE_INFO: the cycles' kHz */
  khz = info[9] ? info[9] : 1e6;
  setvbuf(stdout, NULL, _IOLBF, 0);
  clock_gettime(CLOCK_MONOTONIC, &ts);
  /* by NAME: each such process in turn, OUT.1, OUT.2... */
  for (;;) {
    pid = atoi(argv[1]);
    if (pid == 0)
      for (;;) {
        clock_gettime(CLOCK_MONOTONIC, &t);
        if (t.tv_sec - ts.tv_sec >= secs) return 0;
        if ((pid = find(argv[1])) && pid != last) break;
        usleep(50000);
      }
    last = pid;
    snprintf(path, sizeof path, "%s.%d", argv[3], ++run);
    out = fopen(path, "wb");
    if (!out) { perror(path); return 1; }
    if ((n = mynos_trace(PROF_START, 0, pid)) < 0) { fprintf(stderr, "prof: start %d\n", n); return 1; }
    printf("prof: %s pid %d, %.0f kHz\n", path, pid, khz);
    clock_gettime(CLOCK_MONOTONIC, &t0);
    total = ticks = 0;
    for (;;) {
      usleep(100000);
      n = mynos_trace(PROF_READ, buf, sizeof buf);
      if (n > 0) { fwrite(buf, 16, n, out); fflush(out); total += n; }
      if (++ticks % 10 == 0 && dump(path, pid, khz) < 0) break;
      clock_gettime(CLOCK_MONOTONIC, &t);
      if (t.tv_sec - ts.tv_sec >= secs) { dump(path, pid, khz); break; }
    }
    fclose(out);
    mynos_trace(PROF_START, 0, 0);
    printf("prof: %s %d samples in %ld s\n", path, total, (long)(t.tv_sec - t0.tv_sec));
    if (atoi(argv[1]) || t.tv_sec - ts.tv_sec >= secs) return 0;
  }
}
