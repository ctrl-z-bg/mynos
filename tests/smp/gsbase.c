/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* gsbase: GS's base for each thread on x86-64 (arch_prctl's ARCH_SET_GS and
   ARCH_GET_GS, mynos-m3mx.5: 64-bit Windows code finds its thread's block
   at %gs, Wine). More threads than processors, each with a block of its
   own at GS, read through %gs again and again while they are switched,
   yield and enter the kernel; a new thread and a fork's child have their
   parent's; an address outside a program's space is refused (EPERM), for
   FS too, and the kernel goes on. Not on the other processors. */

#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/wait.h>

#ifdef __x86_64__
#define ARCH_SET_GS 0x1001
#define ARCH_SET_FS 0x1002
#define ARCH_GET_FS 0x1003
#define ARCH_GET_GS 0x1004
#define THREADS 12
#define ROUNDS 300000

struct block { struct block * self; long id; };

static int failed;

static void check(const char * what, int ok)
{
  printf("gsbase: %-52s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failed++;
}

/* the kernel's, not libmynos's: arch_prctl straight (-errno back) */
static long prctl(long code, long addr)
{
  long r;
  __asm__ volatile ("syscall" : "=a"(r) : "a"(158L), "D"(code), "S"(addr) : "rcx", "r11", "memory");
  return r;
}

static long gs_id(void)
{
  long v;
  __asm__ volatile ("movq %%gs:8, %0" : "=r"(v));
  return v;
}

static struct block * gs_self(void)
{
  struct block * v;
  __asm__ volatile ("movq %%gs:0, %0" : "=r"(v));
  return v;
}

static struct block main_block = { &main_block, 1000 };
static long bad[THREADS], inherited[THREADS];

static void * thread(void * a)
{
  long i = (long)a, n;
  struct block * b = malloc(sizeof *b);
  unsigned long got = 0;
  inherited[i] = gs_id() == main_block.id;
  b->self = b;
  b->id = i;
  if (prctl(ARCH_SET_GS, (long)b) != 0 || prctl(ARCH_GET_GS, (long)&got) != 0 || got != (unsigned long)b)
    bad[i]++;
  for (n = 0; n < ROUNDS; n++) {
    if (gs_id() != i || gs_self() != b) bad[i]++;
    if (n % 512 == 0) sched_yield();
    else if (n % 128 == 0) getpid();        /* (into the kernel and out) */
  }
  return NULL;
}

int main(void)
{
  pthread_t t[THREADS];
  unsigned long got = 1;
  long i, sum = 0, inh = 0;
  int st, pid;

  check("GS's base 0 at the start", prctl(ARCH_GET_GS, (long)&got) == 0 && got == 0);
  check("ARCH_SET_GS, ARCH_GET_GS", prctl(ARCH_SET_GS, (long)&main_block) == 0 &&
        prctl(ARCH_GET_GS, (long)&got) == 0 && got == (unsigned long)&main_block && gs_id() == 1000);
  /* outside a program's space: refused, the kernel unharmed (a value not
     canonical in the register would have been the kernel's fault) */
  check("a kernel address refused", prctl(ARCH_SET_GS, (long)0xffff800000000000UL) == -EPERM);
  check("an address not canonical refused", prctl(ARCH_SET_GS, (long)0x8000000000000000UL) == -EPERM);
  check("past the user's half refused", prctl(ARCH_SET_GS, (long)0x0000800000000000UL) == -EPERM);
  check("FS: the same refused", prctl(ARCH_SET_FS, (long)0x8000000000000000UL) == -EPERM);
  check("GS as it was after them", gs_id() == 1000 && gs_self() == &main_block);

  for (i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, thread, (void *)i);
  for (i = 0; i < THREADS; i++) { pthread_join(t[i], NULL); sum += bad[i]; inh += inherited[i]; }
  printf("gsbase: %d threads, %d rounds each, %ld reads wrong\n", THREADS, ROUNDS, sum);
  check("each thread its own, switched on all processors", sum == 0);
  check("a new thread has its creator's", inh == THREADS);
  check("the main thread's as it was", gs_id() == 1000 && gs_self() == &main_block);

  pid = fork();
  if (pid == 0) _exit(gs_id() == 1000 && gs_self() == &main_block ? 7 : 8);
  check("a fork's child has its parent's", pid > 0 && waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 7);
  check("0 again", prctl(ARCH_SET_GS, 0) == 0 && prctl(ARCH_GET_GS, (long)&got) == 0 && got == 0);

  printf(failed ? "gsbase: %d checks FAILED\n" : "gsbase: all checks passed\n", failed);
  return failed != 0;
}
#else
int main(void) { printf("gsbase: x86-64 only\n"); return 0; }
#endif
