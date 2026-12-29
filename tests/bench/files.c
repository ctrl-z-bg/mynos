/* What tmpfs's requests on names cost (mynos-wkfo): each case N times on
   /tmp/w, a folder of 20 files, and the time of one, in microseconds.
   files fill COUNT     COUNT more files elsewhere in /tmp (100 a folder)
   files CASE [N]       a case: fstat stat statdir missing list open
                        create mkdir rename pipe space
   Run by tests/bench/filesinit.ml (tools/bench-files.sh), with few files in
   /tmp and with many: a request on one folder is to cost the same. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <time.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

static double now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e6 + t.tv_nsec / 1e3;
}

static void bad(const char * what) { perror(what); exit(1); }

static void make(const char * name) {
  int fd = open(name, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0 || write(fd, "x", 1) != 1 || close(fd) < 0) bad(name);
}

int main(int argc, char ** argv) {
  const char * k = argc > 1 ? argv[1] : "stat";
  int n = argc > 2 ? atoi(argv[2]) : 2000, i, fd, m;
  char name[64];
  struct stat s;
  double t;

  if (!strcmp(k, "fill")) {
    if (mkdir("/tmp/bg", 0755) < 0) bad("mkdir /tmp/bg");
    for (i = 0; i < n; i++) {
      if (i % 100 == 0) {
        snprintf(name, sizeof name, "/tmp/bg/d%d", i / 100);
        if (mkdir(name, 0755) < 0) bad(name);
      }
      snprintf(name, sizeof name, "/tmp/bg/d%d/f%d", i / 100, i);
      make(name);
    }
    printf("files: %d more files in /tmp\n", n);
    return 0;
  }
  if (stat("/tmp/w", &s) < 0) {
    if (mkdir("/tmp/w", 0755) < 0) bad("mkdir /tmp/w");
    for (i = 0; i < 20; i++) { snprintf(name, sizeof name, "/tmp/w/f%d", i); make(name); }
  }
  if ((fd = open("/tmp/w/f5", O_RDONLY)) < 0) bad("open");
  t = now();
  for (i = 0; i < n; i++) {
    if (!strcmp(k, "fstat")) { if (fstat(fd, &s) < 0) bad(k); }
    else if (!strcmp(k, "stat")) { if (stat("/tmp/w/f5", &s) < 0) bad(k); }
    else if (!strcmp(k, "statdir")) { if (stat("/tmp/w", &s) < 0 || s.st_nlink != 2) bad(k); }
    else if (!strcmp(k, "missing")) { if (stat("/tmp/w/nothing", &s) == 0) bad(k); }
    else if (!strcmp(k, "list")) {
      DIR * d = opendir("/tmp/w");
      struct dirent * e;
      if (!d) bad(k);
      for (m = 0; (e = readdir(d)); m++) {}
      closedir(d);
      if (m < 20) { fprintf(stderr, "list: %d entries\n", m); exit(1); }
    }
    else if (!strcmp(k, "open")) {
      int f = open("/tmp/w/f5", O_RDONLY);
      if (f < 0 || close(f) < 0) bad(k);
    }
    else if (!strcmp(k, "create")) { make("/tmp/w/new"); if (unlink("/tmp/w/new") < 0) bad(k); }
    else if (!strcmp(k, "mkdir")) { if (mkdir("/tmp/w/sub", 0755) < 0 || rmdir("/tmp/w/sub") < 0) bad(k); }
    else if (!strcmp(k, "pipe")) {
      int p[2];
      if (pipe(p) < 0 || close(p[0]) < 0 || close(p[1]) < 0) bad(k);
    }
    else if (!strcmp(k, "space")) { struct statvfs v; if (statvfs("/tmp", &v) < 0) bad(k); }
    else if (!strcmp(k, "rename")) {
      if (rename("/tmp/w/f6", "/tmp/w/g6") < 0 || rename("/tmp/w/g6", "/tmp/w/f6") < 0) bad(k);
    }
    else { fprintf(stderr, "files: no case %s\n", k); return 2; }
  }
  t = now() - t;
  close(fd);
  printf("files: %-8s %7.1f us\n", k, t / n);
  return 0;
}
