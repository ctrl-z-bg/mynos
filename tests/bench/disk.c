/* The disk's file service measured from a program (tools/bench-disk.py):
 *   disk write DIR    a large file, many small ones, a folder copied over
 *   disk read DIR     the same read (after a restart: nothing in memory)
 *   disk remove DIR
 * One line each: "disk: WHAT MS". */
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MB 24
#define SMALL 400
static char buf[65536], path[512];
static const char *dir;
static double t0;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static void start(void) { t0 = now(); }
static void end(const char *what) { printf("disk: %s %.0f\n", what, now() - t0); fflush(stdout); }
static void die(const char *what) { printf("disk: FAIL "); fflush(stdout); perror(what); exit(1); }
static const char *in(const char *fmt, int i) { int n = snprintf(path, sizeof path, "%s/", dir); snprintf(path + n, sizeof path - n, fmt, i); return path; }

static void put(const char *p, long size, int sync) {
    int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) die(p);
    for (long n = 0; n < size; ) { long k = size - n < (long)sizeof buf ? size - n : (long)sizeof buf; if (write(fd, buf, k) != k) die(p); n += k; }
    if (sync && fsync(fd)) die("fsync");
    if (close(fd)) die(p);
}
static long get(const char *p) {
    int fd = open(p, O_RDONLY); long n = 0, k;
    if (fd < 0) die(p);
    while ((k = read(fd, buf, sizeof buf)) > 0) n += k;
    if (k < 0) die(p);
    close(fd); return n;
}

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: disk write|read|remove DIR\n"); return 2; }
    dir = argv[2];
    for (size_t i = 0; i < sizeof buf; i++) buf[i] = i * 7;
    struct stat st;
    if (!strcmp(argv[1], "write")) {
        mkdir(dir, 0755); mkdir(in("small", 0), 0755);
        start(); put(in("large", 0), MB << 20, 1); end("write-large");
        start(); for (int i = 0; i < SMALL; i++) put(in("small/file-%d.txt", i), 3000, 0);
        { int fd = open(in("small/file-0.txt", 0), O_WRONLY); if (fd < 0 || fsync(fd)) die("fsync"); close(fd); } end("write-small");
        start(); for (int i = 0; i < 40; i++) put(in("synced-%d", i), 3000, 1); end("write-synced");
    } else if (!strcmp(argv[1], "read")) {
        start(); if (get(in("large", 0)) != MB << 20) die("large"); end("read-large");
        start(); DIR *d = opendir(in("small", 0)); int n = 0; if (!d) die("small"); while (readdir(d)) n++; closedir(d); if (n < SMALL) die("readdir"); end("list");
        start(); for (int i = 0; i < SMALL; i++) if (stat(in("small/file-%d.txt", i), &st)) die(path); end("stat");
        start(); for (int i = 0; i < SMALL; i++) if (get(in("small/file-%d.txt", i)) != 3000) die(path); end("read-small");
        start(); if (get(in("large", 0)) != MB << 20) die("large"); end("read-large-again");
    } else {
        start(); for (int i = 0; i < SMALL; i++) if (unlink(in("small/file-%d.txt", i))) die(path);
        if (unlink(in("large", 0))) die(path);
        { int fd = open(in("synced-0", 0), O_WRONLY); if (fd < 0 || fsync(fd)) die("fsync"); close(fd); } end("remove");
    }
    printf("disk: done\n"); return 0;
}
