/*
  pairs: N pairs of processes exchanging messages at once, each pair on
  its own channel (mynos-mg23, doc/decisions/ipc-locks.md, step 0). With
  the big kernel lock every send and receive takes turns with every
  other pair's: two pairs on four processors did less in all than one
  (smp.md, mynos-cdeq). The figure each later step is measured by.

  The ways of a round trip (a client's request, its server's answer):
    sync    empty messages (mynos_send of nothing, a receive)
    short   8 bytes each way (copied into the kernel's record)
    mapped  100 bytes each way (a typed request's size: its pages mapped
            into the receiver, unmapped by mynos_freeMsg)
    conn    a connection for each request: connect, 8 bytes each way,
            both ends freed (as a client that connects for every request)
  For each way and N = 1, 2, 4, 8 pairs: round trips a second in all,
  over SECONDS, and the kernel's counters meanwhile (kstat.h): entries
  into it and the waits for the big lock, per round trip.

    pairs [SECONDS [WAYS...]]     (default 2, all four ways)

  Prints "pairs: WAY N ROUND-TRIPS/s ..." lines, then "pairs: over".
  Not in the suite: a measure (tools/bench-pairs.sh boots it).
  Built like the services (musl, libmynos, 0x40000000).
*/
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>
#include <mynos.h>

#define CPUS 16
struct kstat_cpu {             /* as the kernel's kstat.h */
  uint64_t lock_enter, lock_wait, lock_cycles;
  uint64_t ipi_sent, ipi_tlb, ipi_recv;
  uint64_t switches, to_idle, idle_cycles, migrated, wakee, idle_since, kind;
};
#define KINDS 5
struct kstat {
  uint64_t size, ncpus, cycles, ticks;
  uint64_t wakes, wake_local, wake_local_cycles, wake_remote, wake_remote_cycles;
  uint64_t shoot_kernel, shoot_user, shoot_cycles;
  struct kstat_cpu cpu[CPUS];
  uint64_t kind_local[KINDS], kind_remote[KINDS], kind_remote_cycles[KINDS];
};

enum { SYNC, SHORT, MAPPED, CONN, WAYS };
static const char * way_name[WAYS] = { "sync", "short", "mapped", "conn" };
static const unsigned way_size[WAYS] = { 0, 8, 100, 8 };

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

/* asleep until [t]: a spin would take a processor from the processes
   still being made */
static void until(double t)
{
  double d = t - now();
  if (d > 0) {
    struct timespec ts = { (time_t)d, (long)((d - (time_t)d) * 1e9) };
    nanosleep(&ts, NULL);
  }
  while (now() < t) ;
}

static void say(const char * s) { fputs(s, stdout); fflush(stdout); }

/* a message of the way's size, the answer awaited; 0 when it went */
static int exchange(int ch, int way, char * buf)
{
  mynos_msg_t * m = NULL;
  if (mynos_send(ch, way == SYNC ? NULL : buf, way_size[way], 0) < 0) return -1;
  if (mynos_recv(ch, &m, 0, 0) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* a server: each message answered with one of the same size, until its
   client goes (the channel broken); for conn, a connection at a time,
   until a message of one byte */
static void server(int port, int way)
{
  static char buf[4096];
  if (way == CONN) {
    for (;;) {
      mynos_msg_t * m = NULL;
      int ch = mynos_listenPort(port), last;
      if (ch < 0 || mynos_recv(ch, &m, 0, 0) < 0) _exit(1);
      last = m->size == 1;
      mynos_freeMsg(&m);
      mynos_send(ch, buf, way_size[way], 0);
      mynos_freeChannel(ch);
      if (last) _exit(0);
    }
  } else {
    int ch = mynos_listenPort(port);
    if (ch < 0) _exit(1);
    for (;;) {
      mynos_msg_t * m = NULL;
      if (mynos_recv(ch, &m, 0, 0) < 0) _exit(0);
      mynos_freeMsg(&m);
      if (mynos_send(ch, way == SYNC ? NULL : buf, way_size[way], 0) < 0) _exit(0);
    }
  }
}

/* a client: round trips from [start] to [end], their number sent to the
   main process's port [report] */
static void client(int port, int way, int report, double start, double end)
{
  static char buf[4096];
  unsigned long n = 0;
  int ch = -1, rc;
  memset(buf, 7, sizeof buf);
  if (way != CONN && (ch = mynos_connectToPort(port)) < 0) _exit(1);
  until(start);
  while (now() < end) {
    if (way == CONN) {
      int c = mynos_connectToPort(port);
      if (c < 0 || exchange(c, way, buf) < 0) _exit(1);
      mynos_freeChannel(c);
    } else if (exchange(ch, way, buf) < 0) _exit(1);
    n++;
  }
  if (way == CONN) {                  /* the server told to end */
    int c = mynos_connectToPort(port);
    mynos_msg_t * m = NULL;
    if (c >= 0 && mynos_send(c, buf, 1, 0) >= 0 && mynos_recv(c, &m, 0, 0) >= 0) mynos_freeMsg(&m);
    if (c >= 0) mynos_freeChannel(c);
  } else
    mynos_freeChannel(ch);
  rc = mynos_connectToPort(report);
  if (rc >= 0) { mynos_send(rc, &n, sizeof n, 0); mynos_freeChannel(rc); }
  _exit(0);
}

static void counters(struct kstat * k)
{
  if (mynos_trace(MYNOS_TRACE_COUNTERS, k, sizeof *k) != (int)sizeof *k) memset(k, 0, sizeof *k);
}

static void cell(int way, int pairs, double seconds, int report)
{
  static struct kstat a, b;
  unsigned long total = 0;
  uint64_t enter = 0, waits = 0, wait_cycles = 0, idle = 0, mig = 0;
  double start, hz, rt;
  int i, got, ok = 1;
  char line[256];
  start = now() + 0.3 + 0.02 * pairs;      /* every process made by then */
  for (i = 0; i < pairs; i++)
    if (fork() == 0) {                /* the server: its port's owner listens */
      int port = mynos_allocPort();
      if (port < 0) { say("pairs: FAIL: no port\n"); _exit(1); }
      if (fork() == 0) client(port, way, report, start, start + seconds);
      server(port, way);
    }
  until(start);
  counters(&a);
  for (got = 0; got < pairs; got++) {
    mynos_msg_t * m = NULL;
    int ch = mynos_listenPort(report);
    if (ch < 0 || mynos_recv(ch, &m, 0, (unsigned)(seconds * 1000) + 10000) < 0) { ok = 0; break; }
    if (got == 0) counters(&b);       /* (the first client's end: the window's) */
    if (m->size == sizeof total) { unsigned long n; memcpy(&n, m->start, sizeof n); total += n; }
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  while (waitpid(-1, NULL, 0) > 0) ;
  if (!ok) { snprintf(line, sizeof line, "pairs: FAIL: %s %d: %d of the clients answered\n", way_name[way], pairs, got); say(line); return; }
  for (i = 0; i < (int)b.ncpus && i < CPUS; i++) {
    enter += b.cpu[i].lock_enter - a.cpu[i].lock_enter;
    waits += b.cpu[i].lock_wait - a.cpu[i].lock_wait;
    wait_cycles += b.cpu[i].lock_cycles - a.cpu[i].lock_cycles;
    idle += b.cpu[i].idle_cycles - a.cpu[i].idle_cycles;
    mig += b.cpu[i].migrated - a.cpu[i].migrated;
  }
  hz = b.ticks > a.ticks ? (double)(b.cycles - a.cycles) / ((b.ticks - a.ticks) / 1000.0) : 0;
  rt = total ? (double)total : 1;
  snprintf(line, sizeof line,
           "pairs: %-6s %d %8.0f/s  per round trip: %.1f entries, %.2f waits, %.2f us waiting, %.2f migrations; idle %.0f%%\n",
           way_name[way], pairs, total / seconds, enter / rt, waits / rt,
           hz ? wait_cycles / hz * 1e6 / rt : 0, mig / rt,
           hz && b.ncpus ? 100.0 * idle / (hz * seconds * b.ncpus) : 0);
  say(line);
}

int main(int argc, char ** argv)
{
  static const int counts[] = { 1, 2, 4, 8 };
  double seconds = argc > 1 ? atof(argv[1]) : 2;
  int report = mynos_allocPort(), w, c, i;
  int use[WAYS] = { 1, 1, 1, 1 };
  char line[128];
  if (seconds <= 0) seconds = 2;
  if (argc > 2) {
    for (w = 0; w < WAYS; w++) use[w] = 0;
    for (i = 2; i < argc; i++)
      for (w = 0; w < WAYS; w++) if (!strcmp(argv[i], way_name[w])) use[w] = 1;
  }
  snprintf(line, sizeof line, "pairs: %ld processors, %.1f s a measure\n", sysconf(_SC_NPROCESSORS_ONLN), seconds);
  say(line);
  for (w = 0; w < WAYS; w++)
    if (use[w])
      for (c = 0; c < (int)(sizeof counts / sizeof *counts); c++) cell(w, counts[c], seconds, report);
  say("pairs: over\n");
  for (;;) pause();
}
