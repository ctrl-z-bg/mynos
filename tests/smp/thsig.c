/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* thsig: signals sent to threads, under load, on four processors
   (mynos-m3mx.9; x86-64, and AArch64: mynos-m3mx.12). For the given seconds (default 10):
   - 8 workers do, at random, what programs do: compute (twice, compared:
     registers a handler would have spoilt), allocate and check blocks,
     sleep, wait on a condition, take contended mutexes, read and write an
     eventfd, sem_post and sem_wait, block SIGUSR1 a while, sigtimedwait
     for SIGUSR2, compute in a sigsetjmp that a handler may jump out of,
     write bytes to a pipe of their own and read them back (a read a signal
     cuts short: mynos-m3mx.13);
   - a spawner makes short threads, one after the other, which do the same
     and end, so that signals go to threads that are ending, or gone;
   - 3 senders send SIGUSR1 and SIGUSR2 to any of them (tgkill, or
     pthread_kill to a worker), in bursts; a child process sends too;
   - the handlers allocate, write an eventfd, and SIGUSR2's sometimes jumps.
   "thsig SECS kill": every send is the process's (the kernel's signal,
   as kill from another process), for libmynos's signal thread: a flood of
   them while its handler runs.
   Then: no thread stuck (each moves at least every 2 s) nor left (all
   end), every worker's handler ran, no computation, block or errno wrong,
   every handler's eventfd write counted, the child's sends taken. */

#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <semaphore.h>
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/eventfd.h>
#include <sys/wait.h>
#include <mynos.h>

#if defined(__x86_64__) || defined(__aarch64__)
#define NW 8                            /* workers */
#define NC 2                            /* the spawner's threads at once */
#define NS 3                            /* senders */
#define NSLOT (NW + NC)

static int failed;
static void check(const char * what, int ok)
{
  printf("thsig: %-56s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failed++;
}

static long ms_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

#if defined(__x86_64__)
static long raw(long n, long a, long b, long c)
{
  long r;
  __asm__ volatile ("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c) : "rcx", "r11", "memory");
  return r;
}
#define tgkill(p, t, s) raw(234, (p), (t), (s))
#else
static long raw(long n, long a, long b, long c)
{
  register long x8 __asm__("x8") = n, x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c;
  __asm__ volatile ("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
  return x0;
}
#define tgkill(p, t, s) raw(131, (p), (t), (s))  /* (AArch64's number, mynos-m3mx.12) */
#endif

static volatile int stop, spawn_stop;
static int to_process;                  /* ("kill": every send the process's, the kernel's) */
static volatile int tids[NSLOT];
static void * volatile stack_at[NSLOT]; /* a place high in each one's stack */
static pthread_t workers[NW];
static volatile long progress[NSLOT], handled[NSLOT], taken[NSLOT], jumps[NSLOT], ended_w;
static volatile long wrong_calc, wrong_mem, wrong_errno, wrong_code, sent, esrch, other_err, created;
static volatile long h_written;
static volatile unsigned long sink;   /* (computations kept) */
static int h_efd;
static pthread_mutex_t M[4] = { PTHREAD_MUTEX_INITIALIZER, PTHREAD_MUTEX_INITIALIZER,
                                PTHREAD_MUTEX_INITIALIZER, PTHREAD_MUTEX_INITIALIZER };
static pthread_cond_t C[4] = { PTHREAD_COND_INITIALIZER, PTHREAD_COND_INITIALIZER,
                               PTHREAD_COND_INITIALIZER, PTHREAD_COND_INITIALIZER };
static sem_t S;

static volatile long w_got;             /* lost_ones' */
static __thread int me = -1;
static __thread volatile int may_jump;
static __thread sigjmp_buf jb;
static __thread unsigned long seed;
static __thread int wp[2], has_pipe;    /* the worker's own pipe */

static unsigned long rnd(void)
{
  seed = seed * 6364136223846793005UL + 1442695040888963407UL;
  return seed >> 33;
}

static void add(volatile long * p, long n) { __atomic_fetch_add(p, n, __ATOMIC_RELAXED); }

static unsigned long calc(unsigned long x, int n)
{
  int i;
  for (i = 0; i < n; i++) x = x * 2862933555777941757UL + 3037000493UL + (x >> 31);
  return x;
}

static void handler(int sig, siginfo_t * si, void * ctx)
{
  (void)ctx;
  if (me >= 0) add(&handled[me], 1);
  if (me == -2) add(&w_got, 1);
  if (si->si_code != (to_process ? SI_USER : SI_TKILL)) add(&wrong_code, 1);
  if (sig == SIGUSR2) {
    unsigned char * p = malloc(100);
    uint64_t one = 1;
    int i, bad = 0;
    if (p) {
      for (i = 0; i < 100; i++) p[i] = (unsigned char)(i ^ 0x5a);
      for (i = 0; i < 100; i++) bad |= p[i] != (unsigned char)(i ^ 0x5a);
      free(p);
      if (bad) add(&wrong_mem, 1);
    }
    if (write(h_efd, &one, sizeof one) == sizeof one) add(&h_written, 1);
    else add(&wrong_errno, 1);
    if (may_jump && me >= 0 && (rnd() & 3) == 0) { may_jump = 0; add(&jumps[me], 1); siglongjmp(jb, 1); }
  }
}

/* one thing a program does, at random */
static void one(int efd)
{
  int k = (int)(rnd() % 4), i, r;
  switch (rnd() % 12) {
  case 0: case 1: {
    unsigned long s = rnd(), a = calc(s, 20000), b = calc(s, 20000);
    if (a != b) add(&wrong_calc, 1);
    break;
  }
  case 2: {
    unsigned char * p[16];
    size_t n[16];
    int bad = 0;
    size_t j;
    for (i = 0; i < 16; i++) {
      n[i] = 16 + rnd() % 4000;
      if ((p[i] = malloc(n[i])) == NULL) { add(&wrong_mem, 1); n[i] = 0; continue; }
      memset(p[i], (me * 16 + i) & 0xff, n[i]);
    }
    for (i = 0; i < 16; i++) {
      for (j = 0; j < n[i]; j++) bad |= p[i][j] != (unsigned char)((me * 16 + i) & 0xff);
      free(p[i]);
    }
    if (bad) add(&wrong_mem, 1);
    break;
  }
  case 3:
    if (usleep(rnd() % 2000) < 0 && errno != EINTR) add(&wrong_errno, 1);
    break;
  case 4: {
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    t.tv_nsec += 1000000 + rnd() % 2000000;
    if (t.tv_nsec >= 1000000000) { t.tv_nsec -= 1000000000; t.tv_sec++; }
    pthread_mutex_lock(&M[k]);
    if (rnd() & 1) pthread_cond_broadcast(&C[k]);
    else if ((r = pthread_cond_timedwait(&C[k], &M[k], &t)) != 0 && r != ETIMEDOUT) add(&wrong_errno, 1);
    pthread_mutex_unlock(&M[k]);
    break;
  }
  case 5:
    pthread_mutex_lock(&M[k]);
    sink += calc(rnd(), 2000);
    pthread_mutex_unlock(&M[k]);
    break;
  case 6: {
    uint64_t v = 1;
    if (write(efd, &v, sizeof v) != sizeof v) { add(&wrong_errno, 1); break; }
    while ((r = (int)read(efd, &v, sizeof v)) < 0 && errno == EINTR) ;
    if (r != sizeof v || v != 1) add(&wrong_errno, 1);
    break;
  }
  case 7:
    sem_post(&S);
    while ((r = sem_wait(&S)) < 0 && errno == EINTR) ;
    if (r) add(&wrong_errno, 1);
    break;
  case 8: {
    sigset_t m;
    sigemptyset(&m); sigaddset(&m, SIGUSR1);
    pthread_sigmask(SIG_BLOCK, &m, NULL);
    sink += calc(rnd(), 5000);
    pthread_sigmask(SIG_UNBLOCK, &m, NULL);
    break;
  }
  case 9: {
    sigset_t m;
    struct timespec t = { 0, 2000000 };
    sigemptyset(&m); sigaddset(&m, SIGUSR2);
    pthread_sigmask(SIG_BLOCK, &m, NULL);
    r = sigtimedwait(&m, NULL, &t);
    if (r == SIGUSR2 && me >= 0) add(&taken[me], 1);
    else if (r < 0 && errno != EAGAIN && errno != EINTR) add(&wrong_errno, 1);
    pthread_sigmask(SIG_UNBLOCK, &m, NULL);
    break;
  }
  case 10:
    if (sigsetjmp(jb, 1) == 0) {
      may_jump = 1;
      sink += calc(rnd(), 20000);
      may_jump = 0;
    }
    break;
  case 11: {                            /* bytes through its pipe: each back, in order */
    unsigned char b[32], c[32];
    int n = 1 + (int)(rnd() % 32), got = 0;
    if (!has_pipe) break;
    for (i = 0; i < n; i++) b[i] = (unsigned char)rnd();
    while ((r = (int)write(wp[1], b, n)) < 0 && errno == EINTR) ;
    if (r != n) { add(&wrong_errno, 1); break; }
    while (got < n) {
      if ((r = (int)read(wp[0], c + got, n - got)) < 0 && errno == EINTR) continue;
      if (r <= 0) { add(&wrong_errno, 1); break; }
      got += r;
    }
    if (got == n && memcmp(b, c, n)) add(&wrong_mem, 1);
    break;
  }
  }
}

static void * worker(void * a)
{
  int efd = eventfd(0, 0);
  me = (int)(long)a;
  seed = 0x1234567u + me * 7919u;
  stack_at[me] = &efd;
  tids[me] = gettid();
  has_pipe = pipe(wp) == 0;
  while (!stop) { one(efd); add(&progress[me], 1); }
  if (has_pipe) { close(wp[0]); close(wp[1]); }
  close(efd);
  add(&ended_w, 1);
  return NULL;
}

/* a short thread: a few things, and its end */
static void * brief(void * a)
{
  int efd = eventfd(0, 0), n = 1 + (int)(rnd() % 8), i;
  me = (int)(long)a;
  seed ^= (unsigned long)gettid() * 2654435761u;
  tids[me] = gettid();
  for (i = 0; i < n && !stop; i++) one(efd);
  tids[me] = 0;
  close(efd);
  return NULL;
}

static void * spawner(void * a)
{
  pthread_t t[NC];
  int i;
  (void)a;
  while (!spawn_stop) {
    for (i = 0; i < NC; i++) pthread_create(&t[i], NULL, brief, (void *)(long)(NW + i));
    for (i = 0; i < NC; i++) pthread_join(t[i], NULL);
    add(&created, NC);
    add(&progress[NW], 1);
  }
  return NULL;
}

static void * sender(void * a)
{
  long n = 0;
  seed = 0xabcdefu + (unsigned long)(long)a * 31u;
  while (!stop) {
    int slot = (int)(rnd() % NSLOT), sig = rnd() & 1 ? SIGUSR1 : SIGUSR2, tid = tids[slot];
    long r;
    if (!tid) continue;
    if (to_process) r = mynos_signal(getpid(), sig) < 0 ? -EPERM : 0;   /* (the kernel's: libmynos's kill of oneself runs it here) */
    else if (slot < NW && (rnd() & 3) == 0) r = -pthread_kill(workers[slot], sig);
    else r = tgkill(getpid(), tid, sig);
    if (r == 0) add(&sent, 1);
    else if (r == -ESRCH) add(&esrch, 1);
    else add(&other_err, 1);
    if (++n % 64 == 0) usleep(rnd() % 500);
  }
  return NULL;
}

/* One signal at a time to a thread that does nothing but wait, without a
   timeout, in sigwait (kind 0), in an eventfd's read (kind 1: its handler
   runs, the read ends with EINTR) or in a pipe's read (kind 2: the same, a
   request to tmpfs given up, mynos-m3mx.13): each sent a moment after the one before
   was taken, so that many arrive while the thread goes from its last look at
   the held signals to its sleep. None may stay held while it sleeps: a
   signal not taken in half a second is one lost (another is sent then, to
   go on) */
static volatile int w_end, w_tid;
static int w_pipe[2] = { -1, -1 };      /* kind 2's */

static void * waits(void * a)
{
  int kind = (int)(long)a, sig, efd = eventfd(0, 0), * p = w_pipe;
  uint64_t v;
  char c;
  sigset_t m;
  sigemptyset(&m); sigaddset(&m, SIGUSR1);
  if (kind == 0) pthread_sigmask(SIG_BLOCK, &m, NULL);
  me = -2;
  w_tid = gettid();
  while (!w_end)
    if (kind == 0) { if (sigwait(&m, &sig) == 0 && sig == SIGUSR1) add(&w_got, 1); }
    else if (kind == 2) { if (read(p[0], &c, 1) == 1) break; }
    else if (read(efd, &v, sizeof v) == sizeof v) break;
  close(efd);
  return NULL;
}

static void lost_ones(int kind, const char * what, int secs)
{
  pthread_t t;
  long n = 0, lost = 0, end = ms_now() + secs * 1000L, got, until;
  w_end = w_tid = 0; w_got = 0; seed = 4242 + kind;
  if (kind == 2 && pipe(w_pipe) < 0) {   /* (the SMP lane: no tmpfs, no pipes; dyn's has them) */
    printf("thsig: %s: no pipes here, not tried\n", what);
    return;
  }
  pthread_create(&t, NULL, waits, (void *)(long)kind);
  while (!w_tid) usleep(1000);
  while (ms_now() < end && lost < 8) {
    int i;
    for (i = 0; i < 64; i++) {
      sink += calc(n, (int)(rnd() % 6000));
      got = w_got; n++;
      tgkill(getpid(), w_tid, SIGUSR1);
      for (until = 0; w_got == got; )
        if (++until % 4096 == 0 && until > 4096 * 16) {
          long from = ms_now();
          while (w_got == got && ms_now() - from < 500) ;
          break;
        }
      if (w_got == got) { lost++; tgkill(getpid(), w_tid, SIGUSR1); usleep(100000); break; }
    }
  }
  w_end = 1;
  tgkill(getpid(), w_tid, SIGUSR1);
  usleep(100000);
  if (w_got >= 0) tgkill(getpid(), w_tid, SIGUSR1);
  if (kind == 2 && write(w_pipe[1], "e", 1) < 0) ;   /* (a read that no signal ends: ended so) */
  pthread_join(t, NULL);
  if (kind == 2) { close(w_pipe[0]); close(w_pipe[1]); }
  printf("thsig: %s: %ld sent one at a time, %ld lost\n", what, n, lost);
  check(what, lost == 0);
}

static int part;                        /* 'w': the waits alone, 'l': the load alone, 'k' ("kill"): the load,
                                           every send the process's; 0: the waits and the load */
static int run(int secs);

/* (the first program is pid 1, which no process may signal: the test is
   its child's) */
int main(int argc, char ** argv)
{
  int secs = argc > 1 ? atoi(argv[1]) : 10, st;
  to_process = argc > 2 && !strcmp(argv[2], "kill");
  pid_t c;
  if (secs <= 0) secs = 10;
  if (argc > 2) part = argv[2][0];
  fflush(stdout);
  if ((c = fork()) == 0) { st = run(secs); fflush(stdout); _exit(st); }
  if (c < 0 || waitpid(c, &st, 0) != c || !WIFEXITED(st)) {
    printf("thsig: the test's process ended badly (%d)\n", c < 0 ? -1 : st);
    printf("thsig: 1 checks FAILED\n");
    return 1;
  }
  return WEXITSTATUS(st);
}

static int run(int secs)
{
  int i, st, all;
  struct sigaction sa;
  pthread_t sp, se[NS];
  long last[NSLOT], at[NSLOT], stall = 0, end, now, child_sent = -1, total = 0;
  uint64_t v = 0;
  pid_t child, parent = getpid();

  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = handler;
  sa.sa_flags = SA_SIGINFO;
  sigaction(SIGUSR1, &sa, NULL);
  sigaction(SIGUSR2, &sa, NULL);
  h_efd = eventfd(0, EFD_NONBLOCK);
  sem_init(&S, 0, 0);
  if (part != 'l' && part != 'k') {   /* (the waits' are sent to a thread) */
    lost_ones(0, "none lost on the way into sigwait", 5);
    lost_ones(1, "none lost on the way into an eventfd's read", 5);
    lost_ones(2, "none lost on the way into a pipe's read", 5);
    if (part == 'w') return failed != 0;
  }

  for (i = 0; i < NW; i++) pthread_create(&workers[i], NULL, worker, (void *)(long)i);
  for (i = 0; i < NW; i++) while (!tids[i]) usleep(1000);
  if (part == 'l') for (i = 0; i < NW; i++) printf("thsig: worker %d's stack: from %p down\n", i, stack_at[i]);
  pthread_create(&sp, NULL, spawner, NULL);
  for (i = 0; i < NS; i++) pthread_create(&se[i], NULL, sender, (void *)(long)i);

  /* a process that sends to the workers too (wineserver's way); raw calls
     only, its parent's threads are not its own */
  if ((child = fork()) == 0) {
    long n = 0, stop_at = ms_now() + secs * 1000L - 500, first = 0, r;
    unsigned long x = 99;
    struct timespec t = { 0, 300000 };
    while (ms_now() < stop_at) {
      x = x * 6364136223846793005UL + 1;
      if ((r = to_process ? (mynos_signal(parent, SIGUSR1) < 0 ? -1 : 0) : tgkill(parent, tids[(x >> 33) % NW], SIGUSR1)) == 0) n++;
      else if (!first) first = r;
      raw(35, (long)&t, 0, 0);          /* nanosleep */
    }
    _exit(n > 0 ? 0 : 10 + (int)(-first & 63));
  }

  end = ms_now() + secs * 1000L;
  for (i = 0; i < NSLOT; i++) { last[i] = progress[i]; at[i] = ms_now(); }
  while ((now = ms_now()) < end) {
    usleep(100000);
    now = ms_now();
    for (i = 0; i <= NW; i++) {
      if (progress[i] != last[i]) { last[i] = progress[i]; at[i] = now; }
      else if (now - at[i] > stall) stall = now - at[i];
    }
  }
  spawn_stop = 1;
  stop = 1;
  { long until = ms_now() + 10000; while (ended_w < NW && ms_now() < until) usleep(10000); }
  all = ended_w == NW;
  if (all) {
    for (i = 0; i < NW; i++) pthread_join(workers[i], NULL);
    pthread_join(sp, NULL);
    for (i = 0; i < NS; i++) pthread_join(se[i], NULL);
  } else
    for (i = 0; i < NW; i++) printf("thsig: worker %d: progress %ld, handled %ld\n", i, progress[i], handled[i]);
  if (waitpid(child, &st, 0) == child) child_sent = WIFEXITED(st) ? WEXITSTATUS(st) : 1000 + WTERMSIG(st);
  if (child_sent) printf("thsig: (the child: %ld; 10 + errno: its first refusal; 1000 + a signal)\n", child_sent);
  usleep(100000);                       /* (a handler's last write) */
  if (read(h_efd, &v, sizeof v) != sizeof v) v = 0;

  for (i = 0; i < NSLOT; i++) total += handled[i];
  printf("thsig: %d s: %ld sent (%ld to threads gone, %ld errors), %ld handled, %ld taken by sigtimedwait, "
         "%ld jumps, %ld short threads, longest stall %ld ms\n",
         secs, sent, esrch, other_err, total, taken[0] + taken[1] + taken[2] + taken[3] + taken[4] + taken[5] + taken[6] + taken[7],
         jumps[0] + jumps[1] + jumps[2] + jumps[3] + jumps[4] + jumps[5] + jumps[6] + jumps[7], created, stall);
  check("every thread ended (no thread waits for good)", all);
  check("no worker stuck 2 s or more", stall < 2000);
  {
    int each = 1;
    for (i = 0; i < NW; i++) each &= handled[i] > 0;
    if (!to_process) check("each worker's handler ran", each);   /* ("kill": the signal thread's) */
  }
  check("thousands sent", sent > 1000);
  check("short threads made and ended, signalled meanwhile", created > 50);
  check("computations the same twice (registers kept)", wrong_calc == 0);
  check("blocks as written (memory kept)", wrong_mem == 0);
  check("no call failed but with EINTR", wrong_errno == 0);
  check(to_process ? "si_code SI_USER in every handler" : "si_code SI_TKILL in every handler", wrong_code == 0);
  check("sends refused only for threads gone (ESRCH)", other_err == 0);
  check("every handler's eventfd write there", h_written > 0 && v == (uint64_t)h_written);
  check(to_process ? "a child process's sends (kill) taken" : "a child process's sends (tgkill) taken", child_sent == 0);
  printf(failed ? "thsig: %d checks FAILED\n" : "thsig: all checks passed\n", failed);
  return failed != 0;
}
#else
int main(void) { printf("thsig: x86-64 and AArch64 only\n"); return 0; }
#endif
