/* Two threads handing work to each other (mynos-5xe5): how long a round
   trip A -> B -> A takes, each way for a second or so, with 0 and 2
   threads that only compute beside them.

   handoff
     spin    both spin on a word (pause): what two processors cost
     yield   the waiter calls sched_yield until the word changes
     futex   the waiter sleeps on the word (FUTEX_WAIT), woken by FUTEX_WAKE
     csmt    wined3d's command thread (dlls/wined3d/cs.c): A spins 200
             pauses, then yields, till B is done; B spins 2000 pauses for
             work, then sleeps on the futex, and A wakes it
     pipe    a byte to B and back, by two pipes
     relay   A's byte to a process that passes it on to B (wineserver
             setting an event), B's answer straight back by a pipe
     calls   B does work in the kernel (20 stats of /tmp, tmpfs's
             requests) while A sleeps on a futex for the answer
     ycalls  the same while A calls sched_yield till the answer comes, as
             wined3d's waiting thread does: what a thread entering the
             kernel flat out costs the others
     mem     B maps 256 KB, touches its pages and unmaps it, A asleep
     ymem    the same, A yielding
     sys     B makes 2000 system calls (getppid), A asleep
     ysys    the same, A yielding

   Then the same beside one thread calling sched_yield flat out (wined3d's
   waiting thread): "handoff: yielder 1 ...".

   Lines "handoff: busy N  WHAT  X us each, worst Y ms"; "handoff: over". */
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>

#define FUTEX_WAIT_PRIVATE 128
#define FUTEX_WAKE_PRIVATE 129
#define MOST 2

static struct { volatile unsigned long n; char pad[120]; } counts[MOST];
static volatile int stop, quit;
static volatile int work, done, asleep;     /* the words handed over */
static int mode, toB[2], toA[2], toRelay[2];

static void * yspin(void * v)
{
  (void)v;
  while (!stop) sched_yield();
  return NULL;
}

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

#if defined __x86_64__ || defined __i386__
static void pause_(void) { __asm__ volatile ("pause"); }
#else
static void pause_(void) { __asm__ volatile ("yield"); }
#endif
static void fwait(volatile int * w, int v) { syscall(SYS_futex, w, FUTEX_WAIT_PRIVATE, v, NULL, NULL, 0); }
static void fwake(volatile int * w) { syscall(SYS_futex, w, FUTEX_WAKE_PRIVATE, 1, NULL, NULL, 0); }

enum { SPIN, YIELD, FUTEX, CSMT, PIPE, RELAY, CALLS, YCALLS, MEM, YMEM, SYS, YSYS, MODES };
static const char * names[MODES] = { "spin", "yield", "futex", "csmt", "pipe", "relay", "calls", "ycalls", "mem", "ymem", "sys", "ysys" };

static void sys_work(void)
{
  int k;
  for (k = 0; k < 2000; k++) getppid();
}

static void memory_work(void)
{
  char * p = mmap(NULL, 256 * 1024, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  int k;
  if (p == MAP_FAILED) { printf("handoff: mmap failed\n"); exit(1); }
  for (k = 0; k < 64; k++) p[k * 4096] = 1;
  munmap(p, 256 * 1024);
}

static void kernel_work(void)
{
  struct stat st;
  int k;
  for (k = 0; k < 20; k++) stat("/tmp", &st);
}

/* B: waits for work (the word's new value), answers done = that value */
static void * thread_b(void * v)
{
  int seen = 0;
  char c;
  (void)v;
  for (;;) {
    int m = mode;
    if (m == PIPE || m == RELAY) {
      if (read(toB[0], &c, 1) != 1) return NULL;
      if (c == 0) return NULL;
      if (write(toA[1], &c, 1) != 1) return NULL;
      continue;
    }
    switch (m) {
    case SPIN: while (work == seen && !quit) pause_(); break;
    case YIELD: while (work == seen && !quit) sched_yield(); break;
    case FUTEX: case CALLS: case YCALLS: case MEM: case YMEM: case SYS: case YSYS: while (work == seen && !quit) fwait(&work, seen); break;
    case CSMT: {
      int k;
      for (k = 0; k < 2000 && work == seen; k++) pause_();
      while (work == seen && !quit) {
        asleep = 1;
        __sync_synchronize();
        if (work == seen) fwait(&asleep, 1);
        asleep = 0;
      }
      break;
    }
    }
    if (quit) return NULL;
    seen = work;
    if (m == CALLS || m == YCALLS) kernel_work();
    if (m == MEM || m == YMEM) memory_work();
    if (m == SYS || m == YSYS) sys_work();
    done = seen;
    if (m == FUTEX || m == CALLS || m == MEM || m == SYS) fwake(&done);
  }
}

static void round_trip(int i)
{
  char c = 1;
  switch (mode) {
  case SPIN: work = i; while (done != i) pause_(); break;
  case YIELD: work = i; while (done != i) sched_yield(); break;
  case FUTEX: {
    int d;
    work = i; fwake(&work);
    while ((d = done) != i) fwait(&done, d);
    break;
  }
  case CALLS: case MEM: case SYS: {
    int d;
    work = i; fwake(&work);
    while ((d = done) != i) fwait(&done, d);
    break;
  }
  case YCALLS: case YMEM: case YSYS:
    work = i; fwake(&work);
    while (done != i) sched_yield();
    break;
  case CSMT: {
    int k;
    work = i;
    __sync_synchronize();
    if (asleep) { asleep = 0; fwake(&asleep); }
    for (;;) {
      for (k = 0; k < 200 && done != i; k++) pause_();
      if (done == i) break;
      sched_yield();
    }
    break;
  }
  case PIPE:
    if (write(toB[1], &c, 1) != 1 || read(toA[0], &c, 1) != 1) { printf("handoff: pipe failed\n"); exit(1); }
    break;
  case RELAY:
    if (write(toRelay[1], &c, 1) != 1 || read(toA[0], &c, 1) != 1) { printf("handoff: relay failed\n"); exit(1); }
    break;
  }
}

int main(void)
{
  static const int with[] = { 0, 2, -1 };     /* -1: one thread yielding flat out */
  pthread_t b;
  pid_t relay;
  unsigned int w;
  int i, m, n = 0;
  setvbuf(stdout, NULL, _IOLBF, 0);
  if (pipe(toB) < 0 || pipe(toA) < 0 || pipe(toRelay) < 0) { printf("handoff: cannot begin\n"); return 1; }
  if ((relay = fork()) == 0) {
    char c;
    while (read(toRelay[0], &c, 1) == 1 && write(toB[1], &c, 1) == 1) ;
    _exit(0);
  }
  printf("handoff: %ld processors\n", sysconf(_SC_NPROCESSORS_ONLN));
  for (w = 0; w < sizeof with / sizeof with[0]; w++) {
    pthread_t t[MOST];
    stop = 0;
    for (i = 0; i < with[w]; i++) pthread_create(&t[i], NULL, busy, (void *)(long)i);
    if (with[w] < 0) pthread_create(&t[0], NULL, yspin, NULL);
    for (m = 0; m < MODES; m++) {
      double t0, t1, worst = 0, last;
      long k = 0;
      mode = m; quit = 0; work = done = n; asleep = 0;
      pthread_create(&b, NULL, thread_b, NULL);
      usleep(20000);
      t0 = last = now();
      do {
        round_trip(++n); k++;
        t1 = now();
        if (t1 - last > worst) worst = t1 - last;
        last = t1;
      } while (t1 - t0 < 1.0);
      quit = 1;
      if (m == PIPE || m == RELAY) { char z = 0; if (write(toB[1], &z, 1) != 1) return 1; }
      else { work = ++n; fwake(&work); fwake(&asleep); }
      pthread_join(b, NULL);
      printf("handoff: %s %d  %-6s %9.1f us each, worst %6.1f ms\n", with[w] < 0 ? "yielder" : "busy", with[w] < 0 ? 1 : with[w], names[m], (t1 - t0) * 1e6 / k, worst * 1000);
    }
    stop = 1;
    for (i = 0; i < with[w]; i++) pthread_join(t[i], NULL);
    if (with[w] < 0) pthread_join(t[0], NULL);
  }
  close(toRelay[1]);
  waitpid(relay, NULL, 0);
  printf("handoff: over\n");
  return 0;
}
