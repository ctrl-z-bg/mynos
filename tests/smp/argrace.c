/*
  argrace: what spawn is given changes while the kernel reads it (several
  processors). One thread starts programs; another, meanwhile, puts in their
  arguments and variables the address of the kernel's own code, strings
  longer than they were, no end to the vector. Each child says whether it
  got one of the strings it may have: never the kernel's memory. The kernel
  used to check the pointers, then read them again.

  Run by tools/run-tests.sh (sec_smp): "argrace: ok".
*/
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>
#include <mynos.h>
#include "argchild.h"            /* argchild_elf, argchild_len: argchild.c, built */

/* its code, on the three architectures: here and there in it */
#define KERNEL(N) ((char *)0x200800 + (N) * 61 % 30000)

static char * volatile argv[4] = { "argchild", "good", "good", NULL };
static char * volatile envp[3] = { "A=good", "B=good", NULL };
static volatile int stop;
static char grows[60000] = "g";

static void * change(void * arg)
{
  unsigned n = 0;
  (void)arg;
  while (!stop) {
    argv[1 + (n & 1)] = KERNEL(n);
    envp[n & 1] = KERNEL(n + 7);
    __sync_synchronize();
    argv[1 + (n & 1)] = "good";
    envp[n & 1] = "A=good";
    if ((n & 63) == 0) {                    /* a string that grows, and back */
      argv[0] = grows;
      memset(grows, 'g', sizeof grows - 1);
      argv[0] = "argchild";
      memset(grows + 1, 0, sizeof grows - 2);
    }
    n++;
  }
  return NULL;
}

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

int main(int argc, char ** av)
{
  double end = now() + (argc > 1 ? atoi(av[1]) : 8);
  int started = 0, refused = 0, bad = 0;
  pthread_t t;
  pthread_create(&t, NULL, change, NULL);
  while (now() < end) {
    int st, pid = mynos_spawnImage(argchild_elf, sizeof argchild_elf, (char **)argv, (char **)envp);
    if (pid < 0) { refused++; continue; }
    started++;
    waitpid(pid, &st, 0);
    if (!WIFEXITED(st) || WEXITSTATUS(st) != 0) bad++;
  }
  stop = 1;
  pthread_join(t, NULL);
  printf("argrace: %d started, %d refused, %d with what was not theirs\n", started, refused, bad);
  printf(bad == 0 && started > 100 ? "argrace: ok\n" : "argrace: FAIL\n");
  fflush(stdout);
  for (;;) pause();
}
