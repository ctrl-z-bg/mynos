/* sigflood: one thread that computes, SENDERS threads sending it SIGUSR1
   flat out (pthread_kill) for SECS seconds (mynos-m3mx.11): how many
   handlers it ran, how many were sent, and each processor's ways into the
   kernel, waits for the big lock and IPIs meanwhile (kstat.h).
     sigflood [SENDERS [SECS]]     (3, 2)
   Built like the services (musl, libmynos, 0x40000000); run alone, as the
   first program, on four processors. */

#define _GNU_SOURCE
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <unistd.h>
#include "mynos.h"

#define CPUS 16
struct kstat_cpu {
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

static void counters(struct kstat * k)
{
  int n = mynos_trace(MYNOS_TRACE_COUNTERS, k, sizeof *k);
  if (n != (int)sizeof *k) { printf("sigflood: the kernel's counters: %d bytes, not %d\n", n, (int)sizeof *k); exit(1); }
}

static volatile int stop, started;
static volatile unsigned long handled, elsewhere, spins;
static unsigned long sent[16];
static pthread_t target;

static long ms_now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static void on_usr1(int sig) { (void)sig; if (pthread_equal(pthread_self(), target)) handled++; else elsewhere++; }
static void * spin(void * a) { (void)a; started = 1; while (!stop) spins++; return NULL; }
static void * send(void * a)
{
  unsigned long * n = a;
  while (!stop) if (pthread_kill(target, SIGUSR1) == 0) (*n)++;
  return NULL;
}

int main(int argc, char ** argv)
{
  int senders = argc > 1 ? atoi(argv[1]) : 3, secs = argc > 2 ? atoi(argv[2]) : 2, i;
  static struct kstat a, b;
  pthread_t s[16];
  struct sigaction act;
  unsigned long total = 0, h0, early = 0;
  long t0, t1, end;
  double per_us;
  if (senders < 1 || senders > 16) senders = 3;
  memset(&act, 0, sizeof act);
  act.sa_handler = on_usr1;
  sigaction(SIGUSR1, &act, NULL);
  pthread_create(&target, NULL, spin, NULL);
  while (!started) ;
  for (i = 0; i < senders; i++) pthread_create(&s[i], NULL, send, &sent[i]);
  usleep(100000);                                /* (all running) */
  h0 = handled;
  for (i = 0; i < senders; i++) sent[i] = 0;
  counters(&a);
  t0 = ms_now();
  for (end = t0 + secs * 1000L; ms_now() < end; )
    if (usleep(10000) < 0) early++;            /* (the main thread's sleeps: none cut short) */
  counters(&b);
  t1 = ms_now();
  h0 = handled - h0;
  for (i = 0; i < senders; i++) total += sent[i];
  stop = 1;
  for (i = 0; i < senders; i++) pthread_join(s[i], NULL);
  pthread_join(target, NULL);
  per_us = b.ticks > a.ticks ? (double)(b.cycles - a.cycles) / ((double)(b.ticks - a.ticks) * 1000.) : 1.;
  printf("sigflood: %d senders, %ld ms: %lu handled, %lu sent, %lu handled a second; on other threads %lu, sleeps cut short %lu\n",
         senders, t1 - t0, h0, total, t1 > t0 ? h0 * 1000 / (unsigned long)(t1 - t0) : 0, elsewhere, early);
  for (i = 0; i < (int)b.ncpus && i < CPUS; i++)
#define D(f) (b.cpu[i].f - a.cpu[i].f)
    printf("sigflood: cpu %d: entries %llu, lock waits %llu (%.0f us), IPIs sent %llu, received %llu, switches %llu, idle %.0f us\n",
           i, (unsigned long long)D(lock_enter), (unsigned long long)D(lock_wait), (double)D(lock_cycles) / per_us,
           (unsigned long long)D(ipi_sent), (unsigned long long)D(ipi_recv), (unsigned long long)D(switches),
           (double)D(idle_cycles) / per_us);
  printf("sigflood: done\n");
  return 0;
}
