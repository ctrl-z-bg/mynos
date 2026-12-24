/* Functions of the C library's that make other calls, in a program that makes
   none of those itself: each must reach libmynos's, not Linux's, which
   nobody answers (mynos-hrgj, mynos-lib/src/linux.c). So nothing is added
   here that opens a socket, reads a link or a file's facts by itself.
   alone DIR: a folder to write in; init.ml runs it. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#include <net/if.h>
#include <glob.h>
#include <limits.h>

static int failed;

static void check(const char * what, int ok)
{
  printf("alone: %s: %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) { printf("alone: (errno %d, %s)\n", errno, strerror(errno)); failed++; }
}

/* a zone of one kind of time, an hour and a half east, "ABC" (RFC 8536,
   version 1, then 2 with its footer) */
static size_t zone(unsigned char * b)
{
  static const unsigned char head[44] = { 'T', 'Z', 'i', 'f', '2', [39] = 1, [43] = 4 };
  static const unsigned char body[10] = { 0, 0, 0x15, 0x18, 0, 0, 'A', 'B', 'C', 0 };
  size_t n = 0;
  for (int i = 0; i < 2; i++) {
    memcpy(b + n, head, 44); n += 44;
    memcpy(b + n, body, 10); n += 10;
  }
  memcpy(b + n, "\nABC-1:30\n", 10);
  return n + 10;
}

int main(int argc, char ** argv)
{
  const char * dir = argc > 1 ? argv[1] : "/tmp";
  char path[PATH_MAX], real[PATH_MAX], tz[PATH_MAX + 1];
  unsigned char b[256];
  size_t n = zone(b);
  FILE * f;
  time_t t = 0;
  struct tm * tm;
  glob_t g;
  int e;

  snprintf(path, sizeof path, "%s/alone.tz", dir);
  f = fopen(path, "w");
  check("a file written", f && fwrite(b, 1, n, f) == n && fclose(f) == 0);

  snprintf(tz, sizeof tz, "%s/./alone.tz", dir);
  check("realpath", realpath(tz, real) && strcmp(real, path) == 0);
  errno = 0;
  check("realpath, no such file", realpath("/tmp/no-such", real) == NULL && errno == ENOENT);

  snprintf(tz, sizeof tz, ":%s", path);
  setenv("TZ", tz, 1);
  tm = localtime(&t);
  check("a time zone's file", tm && tm->tm_hour == 1 && tm->tm_min == 30 && strcmp(tm->tm_zone, "ABC") == 0);

  /* (a socket; nobody here has interfaces to number) */
  errno = 0;
  e = if_nametoindex("no-such0");
  check("if_nametoindex", e == 0 && errno != ENOSYS);

  snprintf(tz, sizeof tz, "%s/al*.tz", dir);
  check("glob", glob(tz, 0, NULL, &g) == 0 && g.gl_pathc == 1 && strcmp(g.gl_pathv[0], path) == 0);

  remove(path);
  if (!failed) printf("alone: all checks passed\n");
  return failed != 0;
}
