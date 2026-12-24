/* fan N WORK_US: N workers wait each at its pipe; at each round all are told,
   each computes WORK_US, and answers on one pipe: the time of a round */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <time.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
static volatile unsigned sink;
static void work(long n) { unsigned x = 1; while (n--) x = x * 31 + 7; sink = x; }
int main(int argc, char ** argv) {
  int n = atoi(argv[1]), us = atoi(argv[2]), rounds = 300, p[8][2], back[2], i, r;
  double t = now(), per; char c = 'x';
  work(20000000); per = 20000000 / (now() - t);
  if (pipe(back) < 0) return 1;
  for (i = 0; i < n; i++) {
    if (pipe(p[i]) < 0) return 1;
    if (fork() == 0) { int k; for (k = 0; k <= i; k++) close(p[k][1]); while (read(p[i][0], &c, 1) == 1) { work((long)(per * us)); write(back[1], &c, 1); } _exit(0); }
    close(p[i][0]);
  }
  t = now();
  for (r = 0; r < rounds; r++) {
    for (i = 0; i < n; i++) write(p[i][1], &c, 1);
    for (i = 0; i < n; i++) read(back[0], &c, 1);
  }
  t = (now() - t) / rounds;
  printf("pipes: fan-%d-%dus %.3f s\n", n, us, t / 1000);
  fflush(stdout);
  return 0;
}
