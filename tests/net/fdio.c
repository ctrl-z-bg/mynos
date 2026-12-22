/* Descriptors in libmynos beyond read and write (mynos-2hbb): eventfd with
   poll and threads, pread and pwrite by several threads on one file,
   preadv, pwritev, ftruncate, fsync, fcntl. Run by the network test
   (net_test.ml) with a file on tmpfs; by hand on any other (fdio
   /home/user/x). Prints one line per check; exits 0 if all passed. */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <unistd.h>
#include <pthread.h>
#include <poll.h>
#include <fcntl.h>
#include <time.h>
#include <stdint.h>
#include <sys/eventfd.h>
#include <sys/stat.h>
#include <sys/uio.h>

static int failures;

static void check(const char * what, int ok)
{
  printf("fdio: %-47s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failures++;
}

static long us_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

static void ms_sleep(int ms)
{
  struct timespec t = { ms / 1000, ms % 1000 * 1000000L };
  nanosleep(&t, NULL);
}

static int ev;
static long written_at;

static void * writer(void * arg)
{
  uint64_t v = 7;
  ms_sleep(100);
  written_at = us_now();
  write(ev, &v, 8);
  return arg;
}

#define THREADS 4
#define BLOCK   3000                      /* (not the service's blocks) */
#define BLOCKS  40
static int file;

/* one thread's blocks, every THREADS-th: written, read back, many times */
static void * blocks(void * arg)
{
  int me = (int)(long)arg, i, k, pass;
  char out[BLOCK], in[BLOCK];
  for (pass = 0; pass < 3; pass++)
    for (i = me; i < BLOCKS; i += THREADS) {
      for (k = 0; k < BLOCK; k++) out[k] = (char)(i * 31 + k * 7 + pass);
      if (pwrite(file, out, BLOCK, (off_t)i * BLOCK) != BLOCK) return "pwrite";
      if (pread(file, in, BLOCK, (off_t)i * BLOCK) != BLOCK) return "pread";
      if (memcmp(in, out, BLOCK)) return "not what was written";
    }
  return NULL;
}

int main(int argc, char ** argv)
{
  const char * path = argc > 1 ? argv[1] : "/tmp/fdio.tmp";
  struct pollfd p[2];
  pthread_t t[THREADS];
  uint64_t v = 0;
  struct stat st;
  char buf[64];
  long t0, dt;
  int i, r, ok;

  /* eventfd */
  ev = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
  check("eventfd", ev >= 0);
  check("empty: EAGAIN", read(ev, &v, 8) < 0 && errno == EAGAIN);
  v = 2; write(ev, &v, 8); v = 3; write(ev, &v, 8);
  check("2 and 3 written: 5 read", read(ev, &v, 8) == 8 && v == 5);
  p[0].fd = ev; p[0].events = POLLIN;
  t0 = us_now();
  r = poll(p, 1, 150);
  dt = us_now() - t0;
  check("poll: nothing within 150 ms", r == 0 && dt >= 145000 && dt < 400000);
  pthread_create(&t[0], NULL, writer, NULL);
  r = poll(p, 1, 5000);
  dt = us_now() - written_at;
  pthread_join(t[0], NULL);
  check("poll: woken by another thread's write", r == 1 && p[0].revents == POLLIN);
  printf("fdio: woken after %ld us\n", dt);
  check("within 20 ms", dt < 20000);
  read(ev, &v, 8);
  pthread_create(&t[0], NULL, writer, NULL);
  r = poll(p, 1, -1);
  pthread_join(t[0], NULL);
  check("poll without a limit: woken", r == 1 && read(ev, &v, 8) == 8 && v == 7);
  fcntl(ev, F_SETFL, fcntl(ev, F_GETFL) & ~O_NONBLOCK);
  pthread_create(&t[0], NULL, writer, NULL);
  check("a read that waits", read(ev, &v, 8) == 8 && v == 7);
  pthread_join(t[0], NULL);
  check("close", close(ev) == 0);
  check("a closed one: POLLNVAL, EBADF",
        poll(p, 1, 0) == 1 && write(ev, &v, 8) < 0 && errno == EBADF);
  ev = eventfd(2, EFD_SEMAPHORE);
  check("EFD_SEMAPHORE: one at a time",
        read(ev, &v, 8) == 8 && v == 1 && read(ev, &v, 8) == 8 && v == 1);
  close(ev);

  /* dup */
  {
    int d, d2;
    ev = eventfd(3, 0);
    d = dup(ev);
    d2 = fcntl(d, F_DUPFD_CLOEXEC, 0);
    check("dup, F_DUPFD_CLOEXEC", d >= 0 && d2 >= 0 && d != ev && d2 != d);
    check("the original closed: open still", close(ev) == 0 && read(d, &v, 8) == 8 && v == 3);
    v = 4; write(d, &v, 8);
    check("one closed: the other reads", close(d) == 0 && write(d, &v, 8) < 0 && read(d2, &v, 8) == 8 && v == 4);
    check("the last closed: gone", close(d2) == 0 && write(ev, &v, 8) < 0 && errno == EBADF);
    d = dup(1);
    check("dup of stdout", d >= 0 && write(d, "fdio: written on it\n", 20) == 20 && close(d) == 0);
    check("dup of nothing: EBADF", dup(200) < 0 && errno == EBADF);
  }

  /* a file at places of it */
  file = open(path, O_RDWR | O_CREAT | O_TRUNC, 0644);
  check("open", file >= 0);
  check("F_GETFL: O_RDWR", (fcntl(file, F_GETFL) & O_ACCMODE) == O_RDWR);
  {
    struct flock l = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
    check("no locks: EINVAL", fcntl(file, F_SETLK, &l) < 0 && errno == EINVAL);
  }
  check("write, pwrite", write(file, "0123456789", 10) == 10 && pwrite(file, "ab", 2, 4) == 2);
  check("the position unmoved", lseek(file, 0, SEEK_CUR) == 10);
  lseek(file, 1, SEEK_SET);
  check("pread", pread(file, buf, 5, 3) == 5 && !memcmp(buf, "3ab67", 5));
  check("and read, from its own position", read(file, buf, 3) == 3 && !memcmp(buf, "123", 3));
  check("pread at the end: 0", pread(file, buf, 5, 10) == 0);
  {
    char a[3], b[4];
    struct iovec w[2] = { { "XY", 2 }, { "Z", 1 } }, g[2] = { { a, 3 }, { b, 4 } };
    check("pwritev, preadv", pwritev(file, w, 2, 0) == 3 && preadv(file, g, 2, 0) == 7 &&
          !memcmp(a, "XYZ", 3) && !memcmp(b, "3ab6", 4));
  }
  {
    char a[2], b[3];
    struct iovec g[2] = { { a, 2 }, { b, 3 } }, w[2] = { { "fdio: from ", 11 }, { "writev\n", 7 } };
    lseek(file, 0, SEEK_SET);
    check("readv", readv(file, g, 2) == 5 && !memcmp(a, "XY", 2) && !memcmp(b, "Z3a", 3));
    check("writev", writev(1, w, 2) == 18);
  }
  check("ftruncate: longer", ftruncate(file, 20000) == 0 && fstat(file, &st) == 0 && st.st_size == 20000);
  memset(buf, 1, sizeof buf);
  ok = pread(file, buf, 64, 19936) == 64;
  for (i = 0; i < 64; i++) ok = ok && buf[i] == 0;
  check("zeros there", ok && pread(file, buf, 4, 10) == 4 && !memcmp(buf, "\0\0\0\0", 4));
  check("fsync, fdatasync", fsync(file) == 0 && fdatasync(file) == 0);
  check("lseek: no SEEK_DATA (EINVAL)", lseek(file, 0, 3) < 0 && errno == EINVAL);
  for (i = 0; i < THREADS; i++) pthread_create(&t[i], NULL, blocks, (void *)(long)i);
  ok = 1;
  for (i = 0; i < THREADS; i++) {
    void * why;
    pthread_join(t[i], &why);
    if (why) { printf("fdio: thread %d: %s\n", i, (char *)why); ok = 0; }
  }
  check("four threads on one file", ok && fstat(file, &st) == 0 && st.st_size == BLOCK * BLOCKS);
  close(file);
  file = open(path, O_RDONLY);
  check("read only: pwrite EBADF", pwrite(file, "x", 1, 0) < 0 && errno == EBADF);
  check("pread", pread(file, buf, 2, 1) == 2 && buf[1] == (char)(2 * 7 + 2));
  close(file);
  unlink(path);

  printf(failures ? "fdio: FAIL\n" : "fdio: all checks passed\n");
  return failures ? 1 : 0;
}
