/* What a small write costs (mynos-fv2x): each case N operations of one
   byte, and the time of one. Its requests go to tmpfs: tests/bench/pipesinit.ml
   runs each case by itself and says who used the processor.
   pipes CASE [N] */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <time.h>
#include <sys/stat.h>
#include <sys/wait.h>

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

static void bad(const char * what) { perror(what); exit(1); }

int main(int argc, char ** argv) {
  const char * k = argc > 1 ? argv[1] : "write";
  int n = argc > 2 ? atoi(argv[2]) : 20000, i, st, p[2], fd = -1;
  long total = 0;
  char b[4096] = "x";
  struct stat s;
  double t;

  if (!strcmp(k, "write") || !strcmp(k, "read") || !strcmp(k, "fstat")) {
    if ((fd = open("/tmp/pipes.bench", O_RDWR | O_CREAT | O_TRUNC, 0644)) < 0) bad("open");
    if (k[0] == 'r') {
      for (i = 0; i < n; i += sizeof b) if (write(fd, b, sizeof b) < 0) bad("write");
      lseek(fd, 0, SEEK_SET);
    }
    t = now();
    for (i = 0; i < n; i++)
      if ((k[0] == 'w' ? write(fd, b, 1) : k[0] == 'r' ? read(fd, b, 1) : fstat(fd, &s)) < 0) bad(k);
    t = now() - t;
  } else if (!strcmp(k, "self")) {            /* nobody waits: written, then read */
    if (pipe(p) < 0) bad("pipe");
    t = now();
    for (i = 0; i < n; i++)
      if (write(p[1], b, 1) != 1 || read(p[0], b, 1) != 1) bad("self");
    t = now() - t;
  } else {                                    /* pipe, pipe+FDS, pipe3: a reader waits */
    int more = k[4] == '+' ? atoi(k + 5) : 0, three = !strcmp(k, "pipe3"), q[2];
    for (i = 0; i < more; i++) if (open("/tmp/pipes.bench", O_RDWR | O_CREAT, 0644) < 0) bad("open");
    if (pipe(p) < 0) bad("pipe");
    t = now();
    if (fork() == 0) {
      /* (it says nothing: a first word to the console, where there is
         none, waits a second for it) */
      ssize_t r;
      close(p[1]);
      if (three) {                            /* a | b | c: b passes it on */
        if (pipe(q) < 0) _exit(2);
        if (fork() == 0) { close(p[0]); close(q[1]); p[0] = q[0]; three = 0; }
        else close(q[0]);
      }
      while ((r = read(p[0], b, sizeof b)) > 0) {
        total += r;
        if (three && write(q[1], b, r) != r) _exit(3);
      }
      if (three) { close(q[1]); wait(&st); if (st) _exit(4); }
      _exit(total != n ? 1 : 0);
    }
    close(p[0]);
    for (i = 0; i < n; i++) if (write(p[1], b, 1) != 1) bad("pipe");
    close(p[1]);
    wait(&st);
    t = now() - t;
    if (st) printf("pipes: FAIL the reader: %x\n", st);
  }
  printf("pipes: %-8s %7.1f us\n", k, t / n);
  return 0;
}
