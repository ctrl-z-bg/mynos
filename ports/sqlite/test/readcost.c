#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
int main(int argc, char ** argv)
{
  static char b[16384]; char c[64]; int i, k, n = 20000; struct stat st; double t;
  int fd = open(argv[1], O_RDWR | O_CREAT | O_TRUNC, 0600);
  for (i = 0; i < 16; i++) write(fd, b, sizeof b);
  close(fd);
  for (k = 0; k < 2; k++) {
    fd = open(argv[1], k ? O_RDWR : O_RDONLY);
    t = now(); for (i = 0; i < n; i++) { lseek(fd, (i * 40) % 16000, SEEK_SET); read(fd, c, 64); }
    printf("cost: %s %s: kept block %.2f us", argv[1], k ? "rw" : "ro", (now() - t) / n);
    t = now(); for (i = 0; i < n / 4; i++) fstat(fd, &st);
    printf(", a request (fstat) %.2f us", (now() - t) / (n / 4));
    t = now(); for (i = 0; i < 2000; i++) { lseek(fd, (i % 14) * 16384 + 16384, SEEK_SET); if (k) { read(fd, b, 16384); } else read(fd, b, 16384); }
    printf(", 16 KB %.2f us\n", (now() - t) / 2000);
    close(fd);
  }
  /* while it is mapped by who shares it: by the pager */
  {
    fd = open(argv[1], O_RDWR);
    volatile char * m = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (m == MAP_FAILED) { perror("mmap"); return 1; }
    for (i = 0; i < 65536; i += 4096) k += m[i];
    t = now(); for (i = 0; i < 1000; i++) { lseek(fd, (i * 40) % 16000, SEEK_SET); read(fd, c, 64); }
    printf("cost: %s mapped: read of 64 %.1f us", argv[1], (now() - t) / 1000);
    t = now(); for (i = 0; i < 1000; i++) { lseek(fd, (i * 40) % 16000, SEEK_SET); write(fd, c, 64); }
    printf(", write %.1f us", (now() - t) / 1000);
    t = now(); for (i = 0; i < 1000; i++) { lseek(fd, (i % 3) * 16384, SEEK_SET); read(fd, b, 16384); }
    printf(", 16 KB %.1f us", (now() - t) / 1000);
    munmap((void *)m, 65536);
    t = now(); for (i = 0; i < 1000; i++) { lseek(fd, (i * 40) % 16000, SEEK_SET); write(fd, c, 64); }
    printf("; not mapped: write %.1f us\n", (now() - t) / 1000);
  }
  return 0;
}
