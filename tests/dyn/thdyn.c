/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* thdyn: signals sent to a thread, in a dynamic program (libc.mynos.2.so;
   mynos-m3mx.9, x86-64; Wine is one). The handler runs on that thread,
   with SI_TKILL and its registers; during the program's own wait on a
   condition; a libmynos wait (usleep) ends with EINTR; sigwait takes one;
   from another process too. Each check ends in time if the signal goes
   elsewhere (the process's, as before), so that it fails, not hangs. */

#define _GNU_SOURCE
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <ucontext.h>
#include <sys/wait.h>

#ifdef __x86_64__
static int failed;
static void check(const char * what, int ok)
{
  printf("thdyn: %-56s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failed++;
}

static long ms_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static volatile int phase, hits, on_target, done, ready, go, tid, r, err;
static volatile long hit_ms, result;
static pthread_t target;
static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t c = PTHREAD_COND_INITIALIZER;

static void handler(int sig, siginfo_t * si, void * ctx)
{
  ucontext_t * u = ctx;
  (void)sig;
  hit_ms = ms_now();                    /* (before the count, which is waited for) */
  if (pthread_equal(pthread_self(), target) && si->si_code == SI_TKILL) on_target++;
  if (phase == 2) u->uc_mcontext.gregs[REG_R12] = 42;
  hits++;
}

static void * computes(void * a)
{
  (void)a;
  tid = gettid();
  ready = 1;
  while (!done) ;
  return NULL;
}

/* r12 cleared, then looked at until it is not 0 or a long while has gone */
static void * looks_at_r12(void * a)
{
  long r12;
  (void)a;
  ready = 1;
  __asm__ volatile ("xor %%r12d, %%r12d\n mov $3000000000, %%rcx\n"
                    "1: test %%r12, %%r12\n jnz 2f\n dec %%rcx\n jnz 1b\n2: mov %%r12, %0"
                    : "=r"(r12) : : "r12", "rcx");
  result = r12;
  done = 1;
  return NULL;
}

static void * in_cond(void * a)
{
  (void)a;
  pthread_mutex_lock(&m);
  ready = 1;
  while (!go) pthread_cond_wait(&c, &m);
  pthread_mutex_unlock(&m);
  done = 1;
  return NULL;
}

static void * in_usleep(void * a)
{
  long t0;
  (void)a;
  ready = 1;
  t0 = ms_now();
  r = usleep(3000000);
  err = errno;
  result = ms_now() - t0;
  done = 1;
  return NULL;
}

static void * in_sigwait(void * a)
{
  sigset_t s;
  int sig = 0;
  (void)a;
  sigemptyset(&s); sigaddset(&s, SIGUSR1);
  pthread_sigmask(SIG_BLOCK, &s, NULL);
  ready = 1;
  r = sigwait(&s, &sig) == 0 ? sig : -1;
  done = 1;
  return NULL;
}

static void start(void * (*f)(void *))
{
  ready = done = go = 0;
  hits = on_target = 0;
  hit_ms = result = 0;
  pthread_create(&target, NULL, f, NULL);
  while (!ready) ;
}

static int waited(volatile int * v, int ms)
{
  long end = ms_now() + ms;
  while (!*v && ms_now() < end) usleep(1000);
  return *v;
}

int main(void)
{
  struct sigaction a;
  long sent;
  int st, i;
  pid_t child, parent = getpid();

  memset(&a, 0, sizeof a);
  a.sa_sigaction = handler;
  a.sa_flags = SA_SIGINFO;
  sigaction(SIGUSR1, &a, NULL);

  phase = 1;
  start(computes);
  pthread_kill(target, SIGUSR1);
  waited(&hits, 1500);
  done = 1;
  pthread_join(target, NULL);
  check("pthread_kill: the handler on that thread, SI_TKILL", hits == 1 && on_target == 1);

  phase = 2;
  start(looks_at_r12);
  usleep(20000);
  pthread_kill(target, SIGUSR1);
  pthread_join(target, NULL);
  check("a register the handler changed, the thread has it", result == 42);

  phase = 3;
  start(in_cond);
  usleep(50000);
  sent = ms_now();
  pthread_kill(target, SIGUSR1);
  waited(&hits, 1500);
  usleep(100000);
  i = done;
  pthread_mutex_lock(&m); go = 1; pthread_cond_broadcast(&c); pthread_mutex_unlock(&m);
  pthread_join(target, NULL);
  check("in pthread_cond_wait: the handler during it, it goes on",
        on_target == 1 && hit_ms - sent < 300 && !i && done);

  phase = 4;
  start(in_usleep);
  usleep(50000);
  sent = ms_now();
  pthread_kill(target, SIGUSR1);
  pthread_join(target, NULL);
  check("in usleep: the handler at once, EINTR",
        on_target == 1 && hit_ms - sent < 300 && r == -1 && err == EINTR && result < 1000);

  phase = 5;
  start(in_sigwait);
  usleep(50000);
  pthread_kill(target, SIGUSR1);
  waited(&done, 1500);
  if (!done) kill(getpid(), SIGUSR1);   /* (not taken: the process's one ends it) */
  pthread_join(target, NULL);
  check("sigwait takes one sent to its thread, no handler", r == SIGUSR1 && hits == 0 && !on_target);

  phase = 6;
  start(computes);
  if ((child = fork()) == 0) {
    long k;
    __asm__ volatile ("syscall" : "=a"(k) : "a"(234L), "D"((long)parent), "S"((long)tid), "d"((long)SIGUSR1)
                      : "rcx", "r11", "memory");
    _exit(k == 0 ? 0 : 1);
  }
  waitpid(child, &st, 0);
  waited(&hits, 1500);
  done = 1;
  pthread_join(target, NULL);
  check("tgkill from another process, on that thread",
        WIFEXITED(st) && WEXITSTATUS(st) == 0 && hits == 1 && on_target == 1);

  printf(failed ? "thdyn: %d checks FAILED\n" : "thdyn: all checks passed\n", failed);
  return failed != 0;
}
#else
int main(void) { printf("thdyn: x86-64 only\n"); return 0; }
#endif
