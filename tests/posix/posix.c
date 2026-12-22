/* POSIX in libmynos (doc/decisions/posix.md, mynos-otuj.2): dup2 on any
   number, dup3, remove, tmpfile, pipe (with fork, poll, O_NONBLOCK),
   ftruncate, files after a fork; its files in the directory given (/tmp;
   the suite's second time a FAT disk's). One line for each check; exits 0 if all
   passed. */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <pthread.h>
#include <time.h>
#include <sys/wait.h>
#include <sys/eventfd.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <ucontext.h>
#include <fenv.h>
#include <mynos.h>

static int failures;
static const char * dir = "/tmp";

/* a file of ours: its path */
static const char * F(const char * name)
{
  static char b[8][128];
  static int k;
  k = (k + 1) % 8;
  snprintf(b[k], sizeof b[k], "%s/px-%s", dir, name);
  return b[k];
}

static void check(const char * what, int ok)
{
  fprintf(stderr, "posix: %-52s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failures++;
}

/* a file's contents are s */
static int holds(const char * path, const char * s)
{
  char b[256];
  int fd = open(path, O_RDONLY), n = fd < 0 ? -1 : (int)read(fd, b, sizeof b);
  if (fd >= 0) close(fd);
  return n == (int)strlen(s) && !memcmp(b, s, n);
}

static int file(const char * path)
{
  return open(path, O_RDWR | O_CREAT | O_TRUNC, 0644);
}

static void dups(void)
{
  int a = file(F("a")), b = file(F("b")), d, s, e, saved;
  struct stat st;
  uint64_t v = 3;

  check("dup2 on an open number closes what it was", dup2(a, b) == b);
  check("  and both write one file, one position",
        write(a, "one ", 4) == 4 && write(b, "two", 3) == 3 && holds(F("a"), "one two"));
  check("  the other file is left as it was", holds(F("b"), ""));
  check("close of the first leaves the second", close(a) == 0 && write(b, "!", 1) == 1);
  check("  the first is closed", write(a, "x", 1) == -1 && errno == EBADF && close(a) == -1);
  d = file(F("c"));
  check("  its number is not given while the file is open", d >= 0 && d != a);
  check("  the last close closes the file", close(b) == 0 && write(b, "x", 1) == -1 && errno == EBADF);
  close(d);
  a = file(F("a"));
  check("dup2 on a number never opened", dup2(a, 7) == 7 && write(7, "seven", 5) == 5
        && holds(F("a"), "seven") && close(7) == 0 && write(a, "8", 1) == 1);
  check("dup2 on itself", dup2(a, a) == a && write(a, "9", 1) == 1);
  check("dup2 of a closed one, or out of range: EBADF",
        dup2(b, 9) == -1 && errno == EBADF && dup2(a, -1) == -1 && errno == EBADF
        && dup2(a, 100000) == -1 && errno == EBADF);
  check("dup3 on itself: EINVAL", dup3(a, a, 0) == -1 && errno == EINVAL);
  check("dup3 with O_CLOEXEC", dup3(a, 9, O_CLOEXEC) == 9 && close(9) == 0);

  /* a program's output sent to a file, and back */
  fflush(stdout);
  saved = dup(1);
  b = file(F("b"));
  check("dup2 on 1", saved >= 0 && dup2(b, 1) == 1 && close(b) == 0);
  printf("to the file\n");
  fflush(stdout);
  check("  dup2 of the one kept gives 1 back", dup2(saved, 1) == 1 && close(saved) == 0);
  printf("posix: (this line on the console)\n");
  fflush(stdout);
  check("  printf went to the file, then no more", holds(F("b"), "to the file\n"));

  /* the same with a socket and an eventfd: kept, their number another's */
  s = socket(AF_INET, SOCK_DGRAM, 0);
  d = dup(s);
  check("dup2 on a socket's number", s >= 0 && d >= 0 && dup2(a, s) == s
        && fstat(s, &st) == 0 && S_ISREG(st.st_mode));
  check("  the socket's dup is still a socket", fstat(d, &st) == 0 && S_ISSOCK(st.st_mode)
        && fcntl(d, F_SETFL, O_NONBLOCK) == 0 && (fcntl(d, F_GETFL) & O_NONBLOCK));
  close(s); close(d);
  e = eventfd(0, 0);
  d = dup(e);
  check("dup2 on an eventfd's number", dup2(a, e) == e && write(d, &v, 8) == 8
        && (v = 0, read(d, &v, 8) == 8) && v == 3);
  close(e); close(d); close(a);
}

static void names(void)
{
  struct stat st;
  FILE * f, * g;
  char b[32] = "";
  close(file(F("r")));
  check("remove of a file", remove(F("r")) == 0 && stat(F("r"), &st) == -1);
  mkdir(F("d"), 0755);
  check("remove of a directory", remove(F("d")) == 0 && stat(F("d"), &st) == -1);
  check("remove of what is not there: ENOENT", remove(F("no")) == -1 && errno == ENOENT);
  f = tmpfile(); g = tmpfile();
  check("tmpfile, two of them", f && g);
  if (f && g) {
    fputs("kept", f); fputs("other", g);
    rewind(f);
    check("  written, read back", fgets(b, sizeof b, f) && !strcmp(b, "kept"));
  }
  if (f) fclose(f);
  if (g) fclose(g);
}

static long ms_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int wfd;

static void * late(void * arg)
{
  usleep(100000);
  write(wfd, "late", 4);
  return arg;
}

static int status_of(pid_t pid)
{
  int st = -1;
  return waitpid(pid, &st, 0) == pid && WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static void pipes(void)
{
  int p[2], q[2], i, n;
  char b[64];
  struct pollfd f;
  pthread_t t;
  pid_t pid;
  long t0;
  static char big[5000];

  check("pipe", pipe(p) == 0 && p[0] != p[1]);
  check("  written, read", write(p[1], "hello", 5) == 5 && read(p[0], b, sizeof b) == 5
        && !memcmp(b, "hello", 5));
  check("  the wrong ends: EBADF", write(p[0], "x", 1) == -1 && errno == EBADF
        && read(p[1], b, 1) == -1 && errno == EBADF);
  check("  no lseek: ESPIPE", lseek(p[0], 0, SEEK_CUR) == -1 && errno == ESPIPE);
  f.fd = p[0]; f.events = POLLIN;
  check("  poll: nothing to read", poll(&f, 1, 0) == 0);
  wfd = p[1];
  pthread_create(&t, NULL, late, NULL);
  t0 = ms_now();
  n = poll(&f, 1, 3000);
  check("  poll waits for another thread's write", n == 1 && (f.revents & POLLIN)
        && ms_now() - t0 >= 80 && ms_now() - t0 < 1000);
  pthread_join(t, NULL);
  check("  and it is read", read(p[0], b, sizeof b) == 4);
  check("  O_NONBLOCK: EAGAIN", fcntl(p[0], F_SETFL, O_NONBLOCK) == 0
        && (fcntl(p[0], F_GETFL) & O_NONBLOCK)
        && read(p[0], b, 1) == -1 && errno == EAGAIN);
  write(p[1], "end", 3);
  close(p[1]);
  check("  the writer closed: what is left, then the end",
        read(p[0], b, sizeof b) == 3 && read(p[0], b, sizeof b) == 0);
  check("  poll: POLLHUP", poll(&f, 1, 0) == 1 && (f.revents & POLLHUP));
  close(p[0]);

  pipe2(p, O_NONBLOCK);
  for (n = i = 0; i < 100 && (n = (int)write(p[1], big, sizeof big)) == sizeof big; i++) ;
  check("pipe2 O_NONBLOCK: full, EAGAIN", n == -1 && errno == EAGAIN && i > 5 && i < 50);
  close(p[0]);
  check("  nobody reads: EPIPE", write(p[1], "x", 1) == -1 && errno == EPIPE);
  close(p[1]);

  /* a child writes, its parent reads until the end */
  pipe(p);
  if ((pid = fork()) == 0) {
    close(p[0]);
    for (i = 0; i < 40; i++) if (write(p[1], big, sizeof big) != sizeof big) _exit(1);
    _exit(0);
  }
  close(p[1]);
  for (i = 0; (n = (int)read(p[0], big, sizeof big)) > 0; i += n) ;
  check("fork: a child's 200000 bytes, then the end", n == 0 && i == 200000);
  check("  the child ended well", status_of(pid) == 0);
  close(p[0]);

  /* a program's input and output, as a shell's $(... | ...) */
  pipe(p); pipe(q);
  if ((pid = fork()) == 0) {
    dup2(p[0], 0); dup2(q[1], 1);
    close(p[0]); close(p[1]); close(q[0]); close(q[1]);
    while ((n = (int)read(0, b, sizeof b)) > 0) {
      for (i = 0; i < n; i++) if (b[i] >= 'a' && b[i] <= 'z') b[i] -= 32;
      write(1, b, n);
    }
    _exit(n == 0 ? 7 : 1);
  }
  close(p[0]); close(q[1]);
  write(p[1], "make it loud", 12);
  close(p[1]);
  for (i = 0; (n = (int)read(q[0], b + i, sizeof b - i)) > 0; i += n) ;
  check("fork: dup2 of pipes on 0 and 1", i == 12 && !memcmp(b, "MAKE IT LOUD", 12)
        && status_of(pid) == 7);
  close(q[0]);

  /* a child killed with the pipe open: nobody closes it */
  pipe(p);
  if ((pid = fork()) == 0) { for (;;) sleep(1); }
  close(p[1]);
  t0 = ms_now();
  if (fork() == 0) { usleep(200000); mynos_kill(pid); _exit(0); }
  check("a writer killed: the end", read(p[0], b, 1) == 0 && ms_now() - t0 < 5000);
  waitpid(-1, NULL, 0); waitpid(-1, NULL, 0);
  close(p[0]);
}

static void files(void)
{
  int a = file(F("a")), i, ok = 1;
  char b[16];
  pid_t pid;
  struct stat st;
  check("ftruncate: a file cut", write(a, "0123456789", 10) == 10 && ftruncate(a, 4) == 0
        && fstat(a, &st) == 0 && st.st_size == 4 && holds(F("a"), "0123"));
  check("  the position stays, zeros before it", write(a, "x", 1) == 1
        && pread(a, b, sizeof b, 0) == 11 && !memcmp(b, "0123\0\0\0\0\0\0x", 11));
  check("  cut and made longer: zeros", ftruncate(a, 2) == 0 && ftruncate(a, 6) == 0
        && pread(a, b, sizeof b, 0) == 6 && !memcmp(b, "01\0\0\0\0", 6));
  check("  to nothing", ftruncate(a, 0) == 0 && fstat(a, &st) == 0 && st.st_size == 0);
  close(a);

  a = file(F("a"));
  write(a, "parent ", 7);
  if ((pid = fork()) == 0) _exit(write(a, "child", 5) == 5 ? 0 : 1);
  check("fork: the child writes the parent's file", status_of(pid) == 0
        && holds(F("a"), "parent child"));
  check("  the parent goes on after it", write(a, " parent", 7) == 7
        && holds(F("a"), "parent child parent"));
  check("  lseek, fstat, pread: as before", lseek(a, 0, SEEK_CUR) == 19
        && fstat(a, &st) == 0 && st.st_size == 19 && pread(a, b, 5, 7) == 5
        && !memcmp(b, "child", 5) && pwrite(a, "P", 1, 0) == 1 && lseek(a, 0, SEEK_CUR) == 19);
  if ((pid = fork()) == 0) _exit(lseek(a, 7, SEEK_SET) == 7 ? 0 : 1);
  check("  a seek of a second child moves both", status_of(pid) == 0
        && read(a, b, 5) == 5 && !memcmp(b, "child", 5));
  check("  ftruncate", ftruncate(a, 6) == 0 && holds(F("a"), "Parent"));
  close(a);
  a = open("/init.byte", O_RDONLY);          /* the RAM disk's */
  read(a, b, 4);
  if ((pid = fork()) == 0) _exit(read(a, b, 4) == 4 ? 0 : 1);
  check("  and reads a file of the RAM disk", a >= 0 && status_of(pid) == 0);
  check("  the parent goes on after it", lseek(a, 0, SEEK_CUR) == 8);
  close(a);
  /* a hole: zeros, whatever was on the disk where it is */
  {
    static char z[70000];
    int bad = 0;
    a = file(F("old"));
    memset(z, 'Z', sizeof z);
    write(a, z, sizeof z);
    close(a);
    remove(F("old"));
    a = file(F("a"));
    write(a, "0123456789", 10);
    check("a hole", pwrite(a, "end", 3, 60000) == 3 && pread(a, z, sizeof z, 0) == 60003);
    for (i = 10; i < 60000; i++) bad += z[i] != 0;
    check("  is of zeros", !bad && !memcmp(z, "0123456789", 10) && !memcmp(z + 60000, "end", 3));
    check("  cut in its middle", ftruncate(a, 30000) == 0 && ftruncate(a, 60000) == 0
          && pread(a, z, sizeof z, 0) == 60000 && z[29999] == 0 && z[59999] == 0);
    close(a);
  }
  /* none left behind: many pipes, one after the other */
  for (i = 0; i < 300 && ok; i++) {
    int p[2];
    ok = pipe(p) == 0 && close(p[0]) == 0 && close(p[1]) == 0;
  }
  check("300 pipes made and closed", ok);
}

/* fcntl's lock on len bytes from start: 0, or errno */
static int lk(int fd, int cmd, int type, long start, long len)
{
  struct flock l = { .l_type = type, .l_whence = SEEK_SET, .l_start = start, .l_len = len };
  return fcntl(fd, cmd, &l) < 0 ? errno : 0;
}

/* what a child says of a file of its own opening: its exit status */
static int in_child(int (*f)(int), const char * path)
{
  pid_t pid = fork();
  if (pid == 0) _exit(f(open(path, O_RDWR)));
  return status_of(pid);
}
static int others_seen(int fd)            /* bytes 10-19 taken, the rest free */
{
  struct flock l = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_start = 0, .l_len = 0 };
  if (lk(fd, F_SETLK, F_WRLCK, 12, 1) != EAGAIN) return 1;
  if (lk(fd, F_SETLK, F_RDLCK, 0, 10) || lk(fd, F_SETLK, F_WRLCK, 20, 0)) return 2;
  if (fcntl(fd, F_GETLK, &l) < 0 || l.l_type != F_WRLCK || l.l_start != 10 || l.l_len != 10
      || l.l_pid != getppid()) return 3;
  return 0;
}
static int all_free(int fd) { return lk(fd, F_SETLK, F_WRLCK, 0, 0); }
static int ofd_taken(int fd) { return lk(fd, F_OFD_SETLK, F_WRLCK, 100, 1) == EAGAIN ? 0 : 1; }
static int flocked(int fd) { return flock(fd, LOCK_EX | LOCK_NB) == -1 && errno == EWOULDBLOCK ? 0 : 1; }

static void locks(void)
{
  int a = file(F("a")), b, c;
  pid_t pid;
  long t0;
  check("locks: F_SETLK", lk(a, F_SETLK, F_WRLCK, 0, 30) == 0
        && lk(a, F_SETLK, F_UNLCK, 0, 10) == 0 && lk(a, F_SETLK, F_UNLCK, 20, 10) == 0);
  check("  another process: what is left of it", in_child(others_seen, F("a")) == 0);
  check("  the same process: its own", (b = open(F("a"), O_RDWR)) >= 0
        && lk(b, F_SETLK, F_WRLCK, 0, 0) == 0);
  close(b);
  check("  closing any descriptor of the file drops them", in_child(all_free, F("a")) == 0);
  check("  a process ended: its locks gone", lk(a, F_SETLK, F_WRLCK, 0, 0) == 0
        && lk(a, F_SETLK, F_UNLCK, 0, 0) == 0);
  check("  two readers, no writer", lk(a, F_SETLK, F_RDLCK, 0, 0) == 0
        && in_child(all_free, F("a")) == EAGAIN);
  lk(a, F_SETLK, F_UNLCK, 0, 0);
  c = open(F("a"), O_RDONLY);
  check("  writing on a file open to read: EBADF", lk(c, F_SETLK, F_WRLCK, 0, 1) == EBADF);
  close(c);
  /* waited for */
  if ((pid = fork()) == 0) {
    b = open(F("a"), O_RDWR);
    lk(b, F_SETLK, F_WRLCK, 0, 0);
    usleep(400000);
    _exit(0);
  }
  usleep(200000);
  t0 = ms_now();
  check("  F_SETLKW waits", lk(a, F_SETLK, F_WRLCK, 0, 0) == EAGAIN
        && lk(a, F_SETLKW, F_WRLCK, 0, 0) == 0 && ms_now() - t0 > 50 && ms_now() - t0 < 5000);
  status_of(pid);
  lk(a, F_SETLK, F_UNLCK, 0, 0);
  /* an open file's: QEMU's way */
  b = open(F("a"), O_RDWR);
  check("locks: F_OFD_SETLK, two opens of one process", lk(a, F_OFD_SETLK, F_WRLCK, 100, 1) == 0
        && lk(b, F_OFD_SETLK, F_WRLCK, 100, 1) == EAGAIN && in_child(ofd_taken, F("a")) == 0);
  c = dup(a);
  close(a);
  check("  kept until its last descriptor is closed", lk(b, F_OFD_SETLK, F_WRLCK, 100, 1) == EAGAIN
        && close(c) == 0 && lk(b, F_OFD_SETLK, F_WRLCK, 100, 1) == 0);
  check("locks: flock, a world of its own", flock(b, LOCK_EX) == 0 && in_child(flocked, F("a")) == 0
        && (a = open(F("a"), O_RDWR)) >= 0 && flock(a, LOCK_SH | LOCK_NB) == -1
        && flock(b, LOCK_UN) == 0 && flock(a, LOCK_SH | LOCK_NB) == 0);
  close(a); close(b);
}

/* two contexts that take turns, their registers and rounding each its own */
static ucontext_t uc_main, uc_a, uc_b, uc_over;
static char stack_a[65536], stack_b[65536];
static long turns, sum_a, sum_b;
static int args_ok, round_ok = 1, linked;

static void co_a(int a, int b, int c, int d, int e, int f, int g, int h, int i, int j)
{
  double x = 1.5;
  long k;
  args_ok = a == 1 && b == 2 && c == 3 && d == 4 && e == 5 && f == 6 && g == 7 && h == 8
    && i == 9 && j == 10 && ((uintptr_t)__builtin_frame_address(0) & 7) == 0;
  fesetround(FE_UPWARD);
  for (k = 0; k < 100000; k++) {
    turns++;
    sum_a += k;
    x += 0.5;
    swapcontext(&uc_a, &uc_b);
    if (fegetround() != FE_UPWARD) round_ok = 0;
  }
  if (x != 50001.5) round_ok = 0;
}

static void co_b(void)
{
  long k;
  for (k = 0; ; k++) {
    turns++;
    sum_b += k;
    if (fegetround() != FE_TONEAREST) round_ok = 0;
    swapcontext(&uc_b, &uc_a);
  }
}

static void co_over(void) { linked = 1; }

static void contexts(void)
{
  volatile int again = 0;
  getcontext(&uc_main);
  again++;
  if (again < 3) setcontext(&uc_main);
  check("getcontext, setcontext: back there", again == 3);
  getcontext(&uc_a); getcontext(&uc_b); getcontext(&uc_over);
  uc_a.uc_stack.ss_sp = stack_a; uc_a.uc_stack.ss_size = sizeof stack_a;
  uc_b.uc_stack.ss_sp = stack_b; uc_b.uc_stack.ss_size = sizeof stack_b;
  uc_a.uc_link = &uc_main; uc_b.uc_link = NULL;
  makecontext(&uc_a, (void (*)(void))co_a, 10, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10);
  makecontext(&uc_b, co_b, 0);
  check("swapcontext: 200000 turns, then uc_link", swapcontext(&uc_main, &uc_a) == 0
        && turns == 200000 && sum_a == sum_b && sum_a == (long)(100000LL * 99999 / 2));
  check("  makecontext's ten arguments", args_ok);
  check("  the rounding and the registers each its own", round_ok && fegetround() == FE_TONEAREST);
  uc_over.uc_stack.ss_sp = stack_a; uc_over.uc_stack.ss_size = sizeof stack_a;
  uc_over.uc_link = NULL;
  makecontext(&uc_over, co_over, 0);
  {
    pid_t pid = fork();
    if (pid == 0) { setcontext(&uc_over); _exit(9); }
    check("  no uc_link: the program ends, 0", status_of(pid) == 0);
  }
}

int main(int argc, char ** argv)
{
  if (argc > 1) dir = argv[1];
  dups();
  names();
  pipes();
  files();
  locks();
  contexts();
  remove(F("a")); remove(F("b")); remove(F("c"));
  fprintf(stderr, failures ? "posix: SOME CHECKS FAILED (%s)\n" : "posix: all checks passed (%s)\n", dir);
  return failures != 0;
}
