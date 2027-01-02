/* POSIX in libmynos (doc/decisions/posix.md, mynos-otuj.2): dup2 on any
   number, dup3, remove, tmpfile, pipe (with fork, poll, O_NONBLOCK),
   ftruncate, files after a fork; its files in the directory given (/tmp;
   the suite's second time a FAT disk's). One line for each check; exits 0 if all
   passed. */
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <pthread.h>
#include <semaphore.h>
#include <grp.h>
#include <time.h>
#include <sys/wait.h>
#include <spawn.h>
#include <sys/eventfd.h>
#include <sys/epoll.h>
#include <sys/timerfd.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <netinet/in.h>
#include <netdb.h>
#include <stddef.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/xattr.h>
#include <sys/file.h>
#include <ucontext.h>
#include <sys/mman.h>
#include <sys/ipc.h>
#include <sys/shm.h>
#include <sys/select.h>
#include <sys/resource.h>
#include <sys/sendfile.h>
#include <sys/statvfs.h>
#include <utime.h>
#include <limits.h>
#include <fenv.h>
#include <dirent.h>
#include <sys/sysmacros.h>
#include <setjmp.h>
#include <signal.h>
#include <sys/signalfd.h>
#include <sys/time.h>
#include <pty.h>
#include <sys/ioctl.h>
#include <sys/uio.h>
#include <termios.h>
#include <utmp.h>
#include <net/if.h>
#include <ifaddrs.h>
#include <mynos.h>
#include <mynos_wire.h>

static int job_shell(void);
static int sem_partner(void);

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
  check("  its number is free, the file still the second's", d == a && write(b, "?", 1) == 1);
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

/* every kind takes the lowest number free */
static void numbers(void)
{
  int f[12], n = 0, i, first, ok = 1, p[2], m, saved, st;
  char b[32];
  struct sockaddr_un u = { AF_UNIX, "/tmp/numbers" };
  fd_set r;
  pid_t pid;
  first = dup(0); close(first);
  f[n++] = open("/dev/null", O_RDONLY);
  f[n++] = socket(AF_INET, SOCK_DGRAM, 0);
  f[n++] = eventfd(1, 0);
  pipe(f + n); n += 2;
  f[n++] = file(F("n"));
  socketpair(AF_UNIX, SOCK_STREAM, 0, f + n); n += 2;
  f[n++] = posix_openpt(O_RDWR);
  f[n++] = epoll_create1(0);
  f[n++] = dup(f[1]);
  for (i = 0; i < n; i++) ok = ok && f[i] == first + i;
  check("numbers: the lowest free, whatever is opened", ok);
  close(f[3]); close(f[1]);
  check("  one closed is given again", (i = file(F("m"))) == f[1] && (m = socket(AF_UNIX, SOCK_STREAM, 0)) == f[3]);
  check("  F_DUPFD: from a number on", (i = fcntl(f[5], F_DUPFD, 40)) == 40 && fcntl(f[5], F_DUPFD, 40) == 41
        && close(40) == 0 && close(41) == 0 && fcntl(f[5], F_DUPFD, 5000) == -1 && errno == EINVAL);
  check("  one of libmynos's names is none of ours", (errno = 0, write(f[n - 1] + 1, "x", 1)) == -1 && errno == EBADF);
  FD_ZERO(&r); FD_SET(f[2], &r);
  check("  select on an eventfd", select(f[2] + 1, &r, NULL, NULL, NULL) == 1 && FD_ISSET(f[2], &r));
  /* the pair's own pipes are not ours to close */
  if ((pid = fork()) == 0) {
    for (i = 3; i < 700; i++) if (i != f[6]) close(i);
    _exit(write(f[6], "still", 5) == 5 && read(f[6], b, 9) == 3 && dup(f[6]) == 3 ? 7 : 1);
  }
  write(f[7], "yes", 3);
  check("  all but a socket closed, in a fork: it works", read(f[7], b, 9) == 5 && waitpid(pid, &st, 0) == pid
        && WIFEXITED(st) && WEXITSTATUS(st) == 7);
  unlink(u.sun_path);
  check("  accept's", bind(m, (void *)&u, sizeof u) == 0 && listen(m, 2) == 0
        && (i = socket(AF_UNIX, SOCK_STREAM, 0)) >= 0 && connect(i, (void *)&u, sizeof u) == 0
        && (p[0] = accept(m, NULL, NULL)) == i + 1 && close(p[0]) == 0 && close(i) == 0);
  for (i = 0; i < n; i++) close(f[i]);
  check("  all closed: the first again", (i = dup(0)) == first && close(i) == 0);
  for (i = 0; i < 400; i++) if ((p[0] = eventfd(0, 0)) != first || close(p[0])) break;
  check("  400 times", i == 400);
  /* the service's numbers go round below a pipe's (they begin 200 below the
     end: mynos-7wqy.51): each a file still, that seeks */
  i = open(F("round"), O_WRONLY | O_CREAT | O_TRUNC, 0644);
  ok = write(i, "0123456789", 10) == 10 && close(i) == 0;
  for (i = 0; i < 400; i++) {
    char at[4] = "";
    int r = open(F("round"), O_RDONLY);
    if (r < 0 || pread(r, at, 3, 5) != 3 || memcmp(at, "567", 3) || lseek(r, 0, SEEK_END) != 10) { if (r >= 0) close(r); break; }
    close(r);
  }
  unlink(F("round"));
  check("  a file opened 400 times: it seeks each time", ok && i == 400);
  for (n = 0; (i = dup(0)) >= 0; n++) ;
  check("  as many as there are, then EMFILE", errno == EMFILE && n == 1024 - first);
  for (i = first; i < 1024; i++) close(i);

  /* 0 to 2: closed is closed, and the next opened takes it */
  file(F("o")); close(first);
  fflush(stdout);
  saved = dup(1);
  close(1);
  ok = write(1, "lost", 4) == -1 && errno == EBADF;
  i = open(F("o"), O_WRONLY);
  if (i == 1) { printf("to it\n"); fflush(stdout); }
  dup2(saved, 1); close(saved);
  check("numbers: 1 closed, a file opened: it is 1", ok && i == 1 && holds(F("o"), "to it\n"));
  if ((pid = fork()) == 0) {
    close(0);
    pipe(p);
    _exit(p[0] == 0 && p[1] == first && write(p[1], "a", 1) == 1 && read(0, b, 1) == 1 ? 7 : 1);
  }
  check("  and 0, a pipe's", waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 7);
}

/* an empty path names nothing: ENOENT, never the current directory (rmdir("")
   and what removes trees took it away; mynos-7wqy.51) */
static void empty_path(void)
{
  struct stat st;
  struct timespec now[2] = { { 0, UTIME_NOW }, { 0, UTIME_NOW } };
  char was[PATH_MAX], b[8];
  DIR * d;
  int fd;
  getcwd(was, sizeof was);
  mkdir(F("empty"), 0755); mkdir(F("empty/in"), 0755);
  check("an empty path: in a folder", chdir(F("empty/in")) == 0);
#define NONE(E) (errno = 0, (E) == -1 && errno == ENOENT)
  check("  rmdir, unlink: ENOENT", NONE(rmdir("")) && NONE(unlink("")) && NONE(remove("")));
  check("  rename, link, symlink: ENOENT", NONE(rename("", "x")) && NONE(rename("../in", "")) && NONE(link("", "x")) && NONE(symlink("x", "")));
  check("  stat, lstat, access, readlink: ENOENT", NONE(stat("", &st)) && NONE(lstat("", &st)) && NONE(access("", F_OK)) && NONE(readlink("", b, sizeof b)));
  check("  open, mkdir, chdir: ENOENT", NONE(open("", O_RDONLY)) && NONE(open("", O_CREAT | O_WRONLY, 0644)) && NONE(mkdir("", 0755)) && NONE(chdir("")));
  check("  chmod, chown, truncate, utimensat: ENOENT", NONE(chmod("", 0755)) && NONE(chown("", getuid(), getgid())) && NONE(truncate("", 0)) && NONE(utimensat(AT_FDCWD, "", now, 0)));
  errno = 0; d = opendir("");
  check("  opendir: ENOENT", !d && errno == ENOENT);
  check("  the folder is still there", stat(".", &st) == 0 && S_ISDIR(st.st_mode));
  fd = open(".", O_RDONLY);
  check("  AT_EMPTY_PATH: the descriptor's own", fd >= 0 && fstatat(fd, "", &st, AT_EMPTY_PATH) == 0 && S_ISDIR(st.st_mode) && close(fd) == 0);
  /* what Linux's /proc/self/fd/N says: the path it was opened by (Bun's
     realpath opens with O_PATH, then reads it: mynos-n1kt.5) */
  {
    char cwd[PATH_MAX], in[64], got[PATH_MAX], rp[PATH_MAX];
    ssize_t n;
    int pf, ff;
    getcwd(cwd, sizeof cwd);
    pf = open(".", O_PATH | O_CLOEXEC);
    snprintf(in, sizeof in, "/proc/self/fd/%d", pf);
    n = readlink(in, got, sizeof got - 1);
    check("  /proc/self/fd/N: a folder's path (O_PATH)", pf >= 0 && n == (ssize_t)strlen(cwd) && !memcmp(got, cwd, n) && close(pf) == 0);
    ff = open("f", O_CREAT | O_WRONLY, 0644);
    snprintf(in, sizeof in, "/proc/%d/fd/%d", (int)getpid(), ff);
    n = readlink(in, got, sizeof got - 1);
    got[n < 0 ? 0 : n] = 0;
    check("  /proc/PID/fd/N: a file's", ff >= 0 && n > 0 && !strncmp(got, cwd, strlen(cwd)) && !strcmp(got + strlen(cwd), "/f")
          && close(ff) == 0 && unlink("f") == 0);
    check("  realpath of the folder", realpath(".", rp) && !strcmp(rp, cwd));
    pf = open(".", O_PATH | O_DIRECTORY | O_CLOEXEC);
    snprintf(in, sizeof in, "/proc/self/fd/%d/sub", pf);
    check("  a path through /proc/self/fd/N: mkdir in the folder (Bun's)", pf >= 0 && mkdir(in, 0700) == 0
          && stat("sub", &st) == 0 && S_ISDIR(st.st_mode) && rmdir("sub") == 0 && close(pf) == 0);
  }
  check("  back", chdir(was) == 0 && rmdir(F("empty/in")) == 0 && rmdir(F("empty")) == 0);
}

/* a client that connects, writes and ends before accept: a connection all the
   same, its bytes, then its end (accept waited for ever; mynos-7wqy.51); and
   the options said back */
static void gone_client(void)
{
  struct sockaddr_un u = { AF_UNIX, "" };
  char b[16];
  int l = socket(AF_UNIX, SOCK_STREAM, 0), c, st, i, v = 0, ok = 1;
  socklen_t n = sizeof v;
  pid_t pid;
  snprintf(u.sun_path, sizeof u.sun_path, "/tmp/px-gone-%d", (int)getpid());
  check("a client gone before accept: a socket", bind(l, (void *)&u, sizeof u) == 0 && listen(l, 4) == 0);
  for (i = 0; i < 2; i++) {
    if ((pid = fork()) == 0) {
      c = socket(AF_UNIX, SOCK_STREAM, 0);
      _exit(connect(c, (void *)&u, sizeof u) == 0 && write(c, "bye", 3) == 3 ? 0 : 1);
    }
    ok &= waitpid(pid, &st, 0) == pid && st == 0;
    if (i) mynos_sleep(1500000);          /* (looked for among the gone meanwhile) */
    c = accept(l, NULL, NULL);
    check(i ? "  and a while after" : "  accepted: its bytes, then its end", ok && c >= 0 && read(c, b, sizeof b) == 3 && !memcmp(b, "bye", 3)
          && read(c, b, sizeof b) == 0);
    close(c);
  }
  check("  SO_ACCEPTCONN, SO_DOMAIN, SO_PROTOCOL, SO_TYPE", getsockopt(l, SOL_SOCKET, SO_ACCEPTCONN, &v, &n) == 0 && v == 1
        && getsockopt(l, SOL_SOCKET, SO_DOMAIN, &v, &n) == 0 && v == AF_UNIX
        && getsockopt(l, SOL_SOCKET, SO_PROTOCOL, &v, &n) == 0 && v == 0
        && getsockopt(l, SOL_SOCKET, SO_TYPE, &v, &n) == 0 && v == SOCK_STREAM);
  check("  SO_REUSEADDR as it was set", getsockopt(l, SOL_SOCKET, SO_REUSEADDR, &v, &n) == 0 && v == 0
        && (v = 1, setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &v, sizeof v)) == 0
        && (v = 0, getsockopt(l, SOL_SOCKET, SO_REUSEADDR, &v, &n)) == 0 && v == 1);
  close(l); unlink(u.sun_path);
}

/* what Perl's own tests found (mynos-7wqy.51): dirfd; a file opened to append
   cut and made longer; an orphan's parent; a TCP port nobody chose */
static void small_ones(void)
{
  struct sockaddr_in in = { AF_INET, 0, { htonl(INADDR_LOOPBACK) }, { 0 } };
  socklen_t n = sizeof in;
  struct stat st, here;
  char was[PATH_MAX];
  int fd, p[2], s, c, parent = -1;
  DIR * d;
  {
    struct timespec t = { 1, 0 };
    check("clock_getres: a tick, each clock's; no such clock: EINVAL", clock_getres(CLOCK_MONOTONIC, &t) == 0 && t.tv_sec == 0
          && t.tv_nsec > 0 && t.tv_nsec <= 10000000 && clock_getres(CLOCK_REALTIME, &t) == 0 && clock_getres(CLOCK_THREAD_CPUTIME_ID, NULL) == 0
          && clock_getres(99, &t) == -1 && errno == EINVAL);
  }
  {
    /* the wall clock's other names are the wall clock (_COARSE was since
       boot: Wine's system time 1970, its windows gone, mynos-m3mx.30) */
    struct timespec r, c, a, tai, m;
    check("clock_gettime: REALTIME_COARSE, _ALARM, TAI the wall clock; MONOTONIC_COARSE the monotonic",
          clock_gettime(CLOCK_REALTIME, &r) == 0 && clock_gettime(CLOCK_REALTIME_COARSE, &c) == 0
          && clock_gettime(CLOCK_REALTIME_ALARM, &a) == 0 && clock_gettime(CLOCK_TAI, &tai) == 0
          && clock_gettime(CLOCK_MONOTONIC_COARSE, &m) == 0
          && r.tv_sec > 1700000000 && c.tv_sec - r.tv_sec <= 1 && r.tv_sec - c.tv_sec <= 1
          && a.tv_sec - r.tv_sec <= 1 && r.tv_sec - a.tv_sec <= 1 && tai.tv_sec - r.tv_sec <= 1 && r.tv_sec - tai.tv_sec <= 1
          && m.tv_sec < 1000000000);
  }
  {
    int q[2], on = 1, off = 0;
    char b[4];
    check("ioctl FIONBIO on a pipe: O_NONBLOCK, and not", pipe(q) == 0 && ioctl(q[0], FIONBIO, &on) == 0 && (fcntl(q[0], F_GETFL) & O_NONBLOCK)
          && read(q[0], b, 1) == -1 && errno == EAGAIN && ioctl(q[0], FIONBIO, &off) == 0 && !(fcntl(q[0], F_GETFL) & O_NONBLOCK)
          && ioctl(9999, FIONBIO, &on) == -1 && errno == EBADF);
    close(q[0]); close(q[1]);
  }
  {
    int q[2]; char b[4];
    check("syscall(2): a pipe made, written and closed by number", syscall(SYS_pipe2, q, O_CLOEXEC) == 0 && syscall(SYS_write, q[1], "ab", 2L) == 2
          && syscall(SYS_close, q[1]) == 0 && syscall(SYS_read, q[0], b, 4L) == 2 && b[1] == 'b' && read(q[0], b, 4) == 0
          && close(q[0]) == 0 && syscall(SYS_close, q[0]) == -1 && errno == EBADF);
    check("  the kernel's own, and none", syscall(SYS_getpid) == getpid() && syscall(100000L) == -1 && errno == ENOSYS);
  }
  {
    char b[16];
    fd = open(F("noattr"), O_RDWR | O_CREAT, 0600);
    check("extended attributes: ENOTSUP; no such file: ENOENT", fd >= 0 && listxattr(F("noattr"), b, sizeof b) == -1 && errno == ENOTSUP
          && fgetxattr(fd, "user.a", b, sizeof b) == -1 && errno == ENOTSUP && setxattr(F("noattr"), "user.a", "b", 1, 0) == -1 && errno == ENOTSUP
          && listxattr(F("nothing"), b, sizeof b) == -1 && errno == ENOENT && flistxattr(-1, b, sizeof b) == -1 && errno == EBADF);
    close(fd); unlink(F("noattr"));
  }
  getcwd(was, sizeof was);
  mkdir(F("dfd"), 0755);
  d = opendir(F("dfd"));
  check("dirfd: a folder's descriptor", d && (fd = dirfd(d)) >= 0 && dirfd(d) == fd && fstat(fd, &st) == 0 && S_ISDIR(st.st_mode));
  check("  fchdir to it, and back", d && chdir("/") == 0 && fchdir(dirfd(d)) == 0 && stat(".", &here) == 0 && stat(F("dfd"), &st) == 0 && here.st_ino == st.st_ino && chdir(was) == 0);
  check("  closedir closes it", d && closedir(d) == 0 && fstat(fd, &st) == -1 && errno == EBADF && rmdir(F("dfd")) == 0);
  fd = open(F("app"), O_WRONLY | O_CREAT | O_TRUNC | O_APPEND, 0644);
  write(fd, "0123456789", 10);
  check("ftruncate of a file opened to append", ftruncate(fd, 4) == 0 && fstat(fd, &st) == 0 && st.st_size == 4
        && write(fd, "ab", 2) == 2 && holds(F("app"), "0123ab") && ftruncate(fd, 5000) == 0 && fstat(fd, &st) == 0 && st.st_size == 5000);
  close(fd); unlink(F("app"));
  pipe(p);
  if (fork() == 0) {
    if (fork() == 0) { mynos_sleep(400000); parent = getppid(); write(p[1], &parent, sizeof parent); _exit(0); }
    _exit(0);
  }
  wait(NULL);
  check("an orphan's parent is 1", read(p[0], &parent, sizeof parent) == sizeof parent && parent == 1);
  close(p[0]); close(p[1]);
  s = socket(AF_INET, SOCK_STREAM, 0);
  if (bind(s, (void *)&in, sizeof in) == 0 && listen(s, 2) == 0) {     /* (without netd: not here) */
    check("listen with port 0: a port of its own", getsockname(s, (void *)&in, &n) == 0 && ntohs(in.sin_port) >= 49152);
    in.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    c = socket(AF_INET, SOCK_STREAM, 0);
    check("  reached there", connect(c, (void *)&in, sizeof in) == 0);
    close(c);
  }
  close(s);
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

/* poll on many pipes (mynos-m3mx.26): libmynos asked tmpfs about each
   pipe, one request each, at each look, and napped up to 8 ms between
   looks; wineserver, waiting on a pipe of each client thread, took 0.9 ms
   a request. Now one request for all, which waits in tmpfs. The medians
   of 21 tries, in microseconds (MyNOS's clock moves by milliseconds: the
   looks timed 20 at a time) */
static long us_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}
static int long_cmp(const void * a, const void * b)
{
  long x = *(const long *)a, y = *(const long *)b;
  return x < y ? -1 : x > y;
}
static int ps_fd;
static volatile long ps_written;
static void * ps_writer(void * a)
{
  usleep((useconds_t)(long)a);
  ps_written = us_now();
  if (write(ps_fd, "w", 1) != 1) ps_written = -1;
  return NULL;
}
/* (compared, not timed against a limit: a loaded machine slows both sides) */
static long ps_looks(struct pollfd * f, int n)    /* a look with no wait, 20 at a time: us */
{
  long t0 = us_now();
  int bad = 0, j;
  for (j = 0; j < 20; j++) bad |= poll(f, n, 0) != 0;
  return bad ? 1000000 : (us_now() - t0) / 20;
}
static long ps_wake(int rfd, int wfd, struct pollfd * f, int n, int delay)  /* -1 poll: a read */
{
  pthread_t t;
  long woke;
  char c;
  int r;
  ps_fd = wfd; ps_written = 0;
  pthread_create(&t, NULL, ps_writer, (void *)(long)delay);
  if (f) r = poll(f, n, 3000) == 1 && (f[n - 1].revents & POLLIN);
  else r = read(rfd, &c, 1) == 1;
  woke = us_now();
  pthread_join(t, NULL);
  if (f && read(rfd, &c, 1) != 1) r = 0;
  return r && ps_written > 0 ? woke - ps_written : 1000000;
}
static void poll_speed(void)
{
  enum { NP = 64, TRIES = 21 };
  int p[NP][2], i, k, made = 0;
  struct pollfd f[NP];
  long look1[TRIES], look[TRIES], wake[TRIES], rwake[TRIES], l1, lk, w, rw;
  for (i = 0; i < NP && pipe(p[i]) == 0; i++) made++;
  if (made < NP) { for (i = 0; i < made; i++) { close(p[i][0]); close(p[i][1]); } check("poll of 64 pipes: made", 0); return; }
  for (i = 0; i < NP; i++) { f[i].fd = p[i][0]; f[i].events = POLLIN; }
  for (k = 0; k < TRIES; k++) {
    look1[k] = ps_looks(f + NP - 1, 1);   /* one pipe */
    look[k] = ps_looks(f, NP);            /* 64 */
    wake[k] = ps_wake(p[NP - 1][0], p[NP - 1][1], f, NP, 20000 + 1000 * k);
    rwake[k] = ps_wake(p[NP - 1][0], p[NP - 1][1], NULL, 0, 20000 + 1000 * k);
  }
  for (i = 0; i < NP; i++) { close(p[i][0]); close(p[i][1]); }
  qsort(look1, TRIES, sizeof look1[0], long_cmp); qsort(look, TRIES, sizeof look[0], long_cmp);
  qsort(wake, TRIES, sizeof wake[0], long_cmp); qsort(rwake, TRIES, sizeof rwake[0], long_cmp);
  l1 = look1[TRIES / 2]; lk = look[TRIES / 2]; w = wake[TRIES / 2]; rw = rwake[TRIES / 2];
  printf("posix: (poll's look: one pipe %ld us, 64 pipes %ld us; a write seen by poll after %ld us, "
         "by a read after %ld us; medians of %d)\n", l1, lk, w, rw, TRIES);
  /* (64 requests were 13 times one, unloaded, and more on a loaded machine;
     one request for 64 is about 2 times one for one, 4 under load) */
  check("poll of 64 pipes: one request, not one each (as long as of one pipe, 8 times at most)",
        lk <= 8 * (l1 > 50 ? l1 : 50));
  check("  a write to one seen as soon as by a read (2 ms more at most)", w <= rw + 2000);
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
  /* (from before the thread: a check's line takes 25 ms to the serial port,
     of the 100 that it waits; mynos-iz33) */
  t0 = ms_now();
  pthread_create(&t, NULL, late, NULL);
  /* (with another thread: musl's own would tell it by a signal, and end us) */
  check("  seteuid, setgroups: the one user is 0", seteuid(0) == 0 && setuid(getuid()) == 0
        && setgroups(0, NULL) == 0 && setegid(7) == 0 && setegid(0) == 0 && seteuid(7) == -1 && errno == EINVAL);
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

  /* writev into a pipe, up to PIPE_BUF, is one write: two writers' pieces
     never mix (musl's stdio writes its buffer and the new bytes with one
     writev; libmynos sent one request for each piece) */
  {
    enum { PIECE = 40, TIMES = 200 };
    pid_t w[2];
    int k, mixed = 0, total = 0, got = 0;
    char rec[3 * PIECE];
    pipe(p);
    for (k = 0; k < 2; k++)
      if ((w[k] = fork()) == 0) {
        char a[PIECE], c[PIECE], d[PIECE];
        struct iovec v[3] = { { a, PIECE }, { c, PIECE }, { d, PIECE } };
        memset(a, 'A' + k, PIECE); memset(c, 'A' + k, PIECE); memset(d, 'A' + k, PIECE);
        close(p[0]);
        for (i = 0; i < TIMES; i++)
          if (writev(p[1], v, 3) != 3 * PIECE) _exit(1);
        _exit(0);
      }
    close(p[1]);
    while ((n = (int)read(p[0], b, sizeof b)) > 0)
      for (i = 0; i < n; i++) {
        rec[got++] = b[i]; total++;
        if (got == 3 * PIECE) {
          for (k = 1; k < 3 * PIECE; k++) if (rec[k] != rec[0]) { mixed++; break; }
          got = 0;
        }
      }
    close(p[0]);
    check("writev into a pipe: one write, the writers' pieces not mixed",
          total == 2 * TIMES * 3 * PIECE && !mixed
          && status_of(w[0]) == 0 && status_of(w[1]) == 0);
  }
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

/* a directory, open: SQLite syncs it after a file is removed */
static void directories(void)
{
  struct stat st;
  struct dirent * e;
  DIR * d;
  char was[512], b[4];
  int dir, fd, n = 0;
  mkdir(F("dir"), 0755);
  dir = open(F("dir"), O_RDONLY | O_DIRECTORY);
  check("a directory: open, fstat, fsync", dir >= 0 && fstat(dir, &st) == 0 && S_ISDIR(st.st_mode) && fsync(dir) == 0);
  check("  not to write, not to read", open(F("dir"), O_RDWR) == -1 && errno == EISDIR && read(dir, b, 1) == -1 && errno == EISDIR);
  check("  openat, fstatat, renameat in it", (fd = openat(dir, "one", O_RDWR | O_CREAT, 0600)) >= 0 && write(fd, "1", 1) == 1
        && close(fd) == 0 && fstatat(dir, "one", &st, 0) == 0 && st.st_size == 1 && renameat(dir, "one", dir, "two") == 0
        && faccessat(dir, "one", F_OK, 0) == -1 && errno == ENOENT);
  check("  O_PATH: the directory, a file in it, its fstat (Emacs's file-attributes)",
        (fd = openat(dir, ".", O_PATH | O_NOFOLLOW | O_CLOEXEC)) >= 0 && fstat(fd, &st) == 0 && S_ISDIR(st.st_mode) && close(fd) == 0
        && (fd = openat(dir, "two", O_PATH | O_NOFOLLOW)) >= 0 && fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size == 1
        && close(fd) == 0 && open(F("dir/three"), O_PATH) == -1 && errno == ENOENT);
  getcwd(was, sizeof was);
  check("  fchdir", fchdir(dir) == 0 && access("two", F_OK) == 0 && chdir(was) == 0);
  check("  O_DIRECTORY on a file, a file as a directory: ENOTDIR", openat(dir, "two", O_RDONLY | O_DIRECTORY) == -1 && errno == ENOTDIR
        && (fd = openat(dir, "two", O_RDONLY)) >= 0 && openat(fd, "x", O_RDONLY) == -1 && errno == ENOTDIR && close(fd) == 0);
  d = fdopendir(dir);
  while (d && (e = readdir(d))) n += !strcmp(e->d_name, "two");
  check("  fdopendir", d && n == 1 && closedir(d) == 0);
  dir = open(F("dir"), O_RDONLY);
  check("  unlinkat, and it is empty", unlinkat(dir, "two", 0) == 0 && close(dir) == 0 && rmdir(F("dir")) == 0);
  check("  one that is not there: ENOENT", open(F("dir"), O_RDONLY) == -1 && errno == ENOENT);
}

/* a file mapped and written at once: one thing (mynos-pfix). Another process
   writes with write and in a mapping of its own, told by a pipe when */
static void one_file(void)
{
  char b[16] = "", c;
  int fd = file(F("one")), ro, ap, go[2], done[2], i;
  volatile char * p, * q;
  struct stat st;
  pid_t pid;
  for (i = 0; i < 3; i++) { char z[4096]; memset(z, 'a' + i, sizeof z); write(fd, z, sizeof z); }
  if (pipe(go) || pipe(done)) return check("one file: pipes", 0);
  if ((pid = fork()) == 0) {
    int f = open(F("one"), O_RDWR);
    volatile char * m;
    read(go[0], &c, 1);
    pwrite(f, "child", 5, 100);                   /* seen in the parent's mapping */
    write(done[1], "1", 1); read(go[0], &c, 1);
    m = mmap(NULL, 3 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, f, 0);
    if (m == MAP_FAILED || m[4096 + 7] != 'P') _exit(1);
    m[8192 + 9] = 'M';                            /* seen by the parent's read */
    if (pread(f, b, 1, 4096 + 7) != 1 || b[0] != 'P') _exit(2);
    write(done[1], "2", 1); read(go[0], &c, 1);
    _exit(0);
  }
  close(fd);
  fd = open(F("one"), O_RDWR);
  ro = open(F("one"), O_RDONLY);
  ap = open(F("one"), O_WRONLY | O_APPEND);
  pread(ro, b, 5, 100);                           /* (a block kept) */
  p = mmap(NULL, 3 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  q = mmap(NULL, 3 * 4096, PROT_READ, MAP_SHARED, ro, 0);
  check("one file: mapped to write, and to read", p != MAP_FAILED && q != MAP_FAILED && p[100] == 'a' && q[100] == 'a' && q[8192] == 'c');
  pwrite(fd, "own", 3, 50);
  check("  written with write, seen in both", p[50] == 'o' && q[52] == 'n');
  p[60] = 'Z';
  check("  written in the mapping, seen by a read at once", pread(ro, b, 2, 60) == 2 && b[0] == 'Z' && b[1] == 'a'
        && lseek(fd, 59, SEEK_SET) == 59 && read(fd, b, 3) == 3 && !memcmp(b, "aZa", 3) && lseek(fd, 0, SEEK_CUR) == 62);
  write(go[1], "g", 1); read(done[0], &c, 1);
  check("  another process writes: seen", !memcmp((char *)p + 100, "child", 5) && pread(ro, b, 5, 100) == 5 && !memcmp(b, "child", 5));
  p[4096 + 7] = 'P';
  write(go[1], "g", 1); read(done[0], &c, 1);
  check("  another process's mapping: seen, both ways", p[8192 + 9] == 'M' && pread(ro, b, 1, 8192 + 9) == 1 && b[0] == 'M');
  write(go[1], "g", 1);
  check("  the other ended well", status_of(pid) == 0);
  check("  across two pages", pwrite(fd, "0123456789", 10, 4091) == 10 && !memcmp((char *)p + 4091, "0123456789", 10)
        && pread(ro, b, 10, 4091) == 10 && !memcmp(b, "0123456789", 10));
  check("  at its end, O_APPEND", write(ap, "tail", 4) == 4 && fstat(fd, &st) == 0 && st.st_size == 3 * 4096 + 4
        && pread(ro, b, 8, 3 * 4096) == 4 && !memcmp(b, "tail", 4));
  check("  cut", ftruncate(fd, 5000) == 0 && fstat(ro, &st) == 0 && st.st_size == 5000 && pread(ro, b, 8, 4996) == 4
        && ftruncate(fd, 3 * 4096) == 0 && pread(ro, b, 1, 8192 + 9) == 1 && b[0] == 0 && p[8192 + 9] == 0 && p[4096] == '5');
  i = open(F("one"), O_RDWR | O_TRUNC);
  check("  emptied by an open", i >= 0 && fstat(fd, &st) == 0 && st.st_size == 0 && pwrite(i, "new", 3, 0) == 3 && p[0] == 'n' && p[50] == 0);
  close(i);
  check("  a file open to read is not mapped to write: EACCES", mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, ro, 0) == MAP_FAILED
        && errno == EACCES);
  p[1] = 'E';
  munmap((void *)p, 3 * 4096); munmap((void *)q, 3 * 4096);
  check("  mapped no more: the file has all", pread(ro, b, 3, 0) == 3 && !memcmp(b, "nEw", 3) && pwrite(fd, "X", 1, 0) == 1
        && pread(ro, b, 3, 0) == 3 && !memcmp(b, "XEw", 3));
  close(fd); close(ro); close(ap); close(go[0]); close(go[1]); close(done[0]); close(done[1]);
}

/* threads that open, write, read again and close files of their own, at once:
   more than the requests that can wait at a service (10). 40 rounds each, or
   what 10 s allow, 8 at least: on ext2 on QEMU's IDE disk a round takes 50 ms
   (a write there 6.5 ms, most of it the words' way to the port; on virtio a
   round takes 3 ms), and the 40 took 47 s: the run, cut off at its limit,
   looked like a hang (mynos-c40r) */
#define OPENERS 24
static long openers_from;
static void * opener(void * name)
{
  char b[64];
  int i, fd;
  for (i = 0; i < 40 && (i < 8 || ms_now() - openers_from < 10000); i++) {
    int n = snprintf(b, sizeof b, "%s %d", (char *)name, i);
    if ((fd = open(name, O_RDWR | O_CREAT | O_TRUNC, 0600)) < 0) return "open";
    if (write(fd, b, n + 1) != n + 1) return "write";
    memset(b, 0, sizeof b);
    if (pread(fd, b, sizeof b, 0) != n + 1 || strncmp(b, name, strlen(name)) || atoi(b + strlen(name)) != i) return "read";
    if (close(fd)) return "close";
  }
  return NULL;
}

static void open_at_once(void)
{
  static char names[OPENERS][100];
  pthread_t t[OPENERS];
  void * r, * bad = NULL;
  int i;
  openers_from = ms_now();
  for (i = 0; i < OPENERS; i++) {
    snprintf(names[i], sizeof names[i], "%s-%d", F("th"), i);
    pthread_create(&t[i], NULL, opener, names[i]);
  }
  for (i = 0; i < OPENERS; i++) { pthread_join(t[i], &r); if (r) { bad = r; printf("posix: thread %d: %s\n", i, (char *)r); } unlink(names[i]); }
  check("open and close: 24 threads at once", !bad);
}

/* what another writes is seen by who has the file open, and has read there.
   (The other starts first: a file open across a fork keeps nothing here) */
static void seen(void)
{
  int fd = file(F("seen")), ro, rw, go[2], done[2];
  char b[8] = "";
  pid_t pid;
  pwrite(fd, "old", 3, 100);
  close(fd);
  if (pipe(go) || pipe(done)) return check("read: pipes", 0);
  if ((pid = fork()) == 0) {
    if (read(go[0], b, 1) != 1) _exit(1);
    fd = open(F("seen"), O_RDWR);
    if (pwrite(fd, "new", 3, 100) != 3 || pwrite(fd, "end", 3, 5000) != 3) _exit(2);
    write(done[1], "d", 1);
    _exit(0);
  }
  fd = open(F("seen"), O_RDWR);
  ro = open(F("seen"), O_RDONLY);
  rw = open(F("seen"), O_RDWR);
  check("read: before another writes", pread(ro, b, 3, 100) == 3 && !memcmp(b, "old", 3)
        && lseek(rw, 100, SEEK_SET) == 100 && read(rw, b, 3) == 3 && !memcmp(b, "old", 3)
        && pread(ro, b, 3, 5000) == 0);
  check("  another process writes", write(go[1], "g", 1) == 1 && read(done[0], b, 1) == 1);
  check("  seen, open to write", lseek(rw, 100, SEEK_SET) == 100 && read(rw, b, 3) == 3 && !memcmp(b, "new", 3));
  check("  seen, open to read", pread(ro, b, 3, 100) == 3 && !memcmp(b, "new", 3));
  check("  and the file longer", pread(ro, b, 3, 5000) == 3 && !memcmp(b, "end", 3));
  check("  the process itself, through another open", pwrite(fd, "own", 3, 100) == 3
        && pread(ro, b, 3, 100) == 3 && !memcmp(b, "own", 3));
  check("  the other ended well", status_of(pid) == 0);
  close(fd); close(ro); close(rw); close(go[0]); close(go[1]); close(done[0]); close(done[1]);
}

static void locks(void)
{
  struct flock l = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
  struct stat st;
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
  /* (they are the library's opens, not the program's: SQLite's databases
     were corrupted) */
  check("  stat, access and truncate of its path leave them", lk(a, F_SETLK, F_WRLCK, 0, 0) == 0
        && stat(F("a"), &st) == 0 && access(F("a"), R_OK | W_OK) == 0 && truncate(F("a"), st.st_size) == 0
        && in_child(all_free, F("a")) == EAGAIN);
  lk(a, F_SETLK, F_UNLCK, 0, 0);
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
  a = open("/dev/null", O_RDWR);          /* (QEMU asks it whether there are locks) */
  check("locks: on /dev/null, given and nobody's", lk(a, F_OFD_SETLK, F_WRLCK, 0, 0) == 0
        && fcntl(a, F_OFD_GETLK, &l) == 0 && l.l_type == F_UNLCK);
  close(a);
}

static int un(struct sockaddr_un * u, const char * path)
{
  memset(u, 0, sizeof *u);
  u->sun_family = AF_UNIX;
  strcpy(u->sun_path, path);
  return offsetof(struct sockaddr_un, sun_path) + strlen(path) + 1;
}

static int local_client(const char * path)
{
  struct sockaddr_un u;
  int s = socket(AF_UNIX, SOCK_STREAM, 0), n = un(&u, path);
  if (connect(s, (struct sockaddr *)&u, n) == 0) return s;
  n = errno;
  close(s);
  errno = n;
  return -1;
}

static void locals(void)
{
  int p[2], s, c, i, n, ok;
  char b[64];
  struct sockaddr_un u;
  struct pollfd f;
  struct ucred who;
  socklen_t len;
  pid_t pid;
  struct stat st;
  static char big[5000];

  check("socketpair", socketpair(AF_UNIX, SOCK_STREAM, 0, p) == 0);
  check("  both ways", write(p[0], "there", 5) == 5 && write(p[1], "back", 4) == 4
        && read(p[1], b, sizeof b) == 5 && read(p[0], b, sizeof b) == 4 && !memcmp(b, "back", 4));
  f.fd = p[0]; f.events = POLLIN | POLLOUT;
  check("  poll: room to write, nothing to read", poll(&f, 1, 0) == 1 && f.revents == POLLOUT);
  check("  MSG_DONTWAIT: EAGAIN; MSG_PEEK", recv(p[0], b, 1, MSG_DONTWAIT) == -1 && errno == EAGAIN
        && send(p[1], "peek", 4, 0) == 4 && recv(p[0], b, 2, MSG_PEEK) == 2
        && recv(p[0], b, sizeof b, 0) == 4 && !memcmp(b, "peek", 4));
  check("  shutdown: the end there, not here", shutdown(p[0], SHUT_WR) == 0 && read(p[1], b, 1) == 0
        && write(p[1], "yes", 3) == 3 && read(p[0], b, sizeof b) == 3);
  close(p[1]);
  check("  the other closed: the end, POLLHUP", read(p[0], b, 1) == 0
        && poll(&f, 1, 0) == 1 && (f.revents & POLLHUP));
  close(p[0]);
  socketpair(AF_UNIX, SOCK_STREAM, 0, p);
  if ((pid = fork()) == 0) {
    close(p[0]);
    for (i = 0; (n = (int)read(p[1], big, sizeof big)) > 0; i += n) ;
    write(p[1], &i, sizeof i);
    _exit(0);
  }
  close(p[1]);
  for (i = 0; i < 20; i++) write(p[0], big, sizeof big);
  shutdown(p[0], SHUT_WR);
  check("  with a child: 100000 bytes, its answer", read(p[0], &i, sizeof i) == sizeof i
        && i == 100000 && status_of(pid) == 0);
  close(p[0]);
  check("socketpair of datagrams: each its own", socketpair(AF_UNIX, SOCK_DGRAM, 0, p) == 0
        && send(p[0], "one", 3, 0) == 3 && send(p[0], "second", 6, 0) == 6
        && recv(p[1], b, sizeof b, 0) == 3 && recv(p[1], b, 3, 0) == 3 && !memcmp(b, "sec", 3)
        && recv(p[1], b, 1, MSG_DONTWAIT) == -1 && errno == EAGAIN);
  close(p[0]); close(p[1]);

  /* a server and its clients */
  check("AF_UNIX: nobody there: ENOENT", local_client("/tmp/px-sock") == -1 && errno == ENOENT);
  s = socket(AF_UNIX, SOCK_STREAM, 0);
  check("  bind, listen", bind(s, (struct sockaddr *)&u, un(&u, "/tmp/px-sock")) == 0
        && listen(s, 5) == 0);
  c = socket(AF_UNIX, SOCK_STREAM, 0);
  check("  the name taken: EADDRINUSE", bind(c, (struct sockaddr *)&u, un(&u, "/tmp/px-sock")) == -1
        && errno == EADDRINUSE);
  close(c);
  f.fd = s; f.events = POLLIN;
  check("  poll: nobody yet", poll(&f, 1, 0) == 0);
  c = local_client("/tmp/px-sock");         /* before accept, in one thread */
  check("  connect returns before accept, and may write", c >= 0 && write(c, "early", 5) == 5);
  check("  poll: one to accept", poll(&f, 1, 1000) == 1 && (f.revents & POLLIN));
  f.fd = c;
  check("  the client: nothing to read yet", poll(&f, 1, 0) == 0);
  i = accept(s, NULL, NULL);
  len = sizeof who;
  check("  accept; what came early; an answer", i >= 0 && read(i, b, sizeof b) == 5
        && write(i, "answer", 6) == 6 && read(c, b, sizeof b) == 6 && !memcmp(b, "answer", 6));
  check("  SO_PEERCRED", getsockopt(c, SOL_SOCKET, SO_PEERCRED, &who, &len) == 0 && who.pid == getpid());
  close(i);
  check("  the server closes: the end", read(c, b, 1) == 0);
  close(c);
  if ((pid = fork()) == 0) {                /* a process for each */
    for (i = 0; i < 5; i++) {
      c = accept(s, NULL, NULL);
      if (fork() == 0) { n = (int)read(c, b, sizeof b); write(c, b, n); _exit(0); }
      close(c);
    }
    while (waitpid(-1, NULL, 0) > 0) ;
    _exit(0);
  }
  close(s);
  for (ok = 1, i = 0; i < 5; i++) {
    c = local_client("/tmp/px-sock");
    ok = ok && c >= 0 && write(c, "hello", 5) == 5 && read(c, b, sizeof b) == 5 && read(c, b, 1) == 0;
    close(c);
  }
  check("  a server of a process for each connection", ok && status_of(pid) == 0);
  check("  the server gone: refused, its name free", local_client("/tmp/px-sock") == -1
        && (errno == ECONNREFUSED || errno == ENOENT)
        && (s = socket(AF_UNIX, SOCK_STREAM, 0)) >= 0
        && bind(s, (struct sockaddr *)&u, un(&u, "/tmp/px-sock")) == 0);
  close(s);
  s = socket(AF_UNIX, SOCK_STREAM, 0);
  check("  a name outside /tmp", bind(s, (struct sockaddr *)&u, un(&u, "/run/px.sock")) == 0
        && listen(s, 1) == 0 && (c = local_client("/run/px.sock")) >= 0);
  close(c); close(s);
  check("mkfifo", mkfifo("/tmp/px-fifo", 0600) == 0 && (pid = fork()) >= 0);
  if (pid == 0) { i = open("/tmp/px-fifo", O_WRONLY); write(i, "fifo", 4); usleep(300000); _exit(0); }
  usleep(100000);
  i = open("/tmp/px-fifo", O_RDONLY);
  check("  read by its name", i >= 0 && read(i, b, sizeof b) == 4 && status_of(pid) == 0);
  close(i);
  unlink("/tmp/px-fifo");
  /* (as POSIX: there until removed, listed, its mode; BusyBox's diff and
     ls, mynos-7wqy.1) */
  /* (open both ways it is its own other end: Unix's never waits there) */
  {
    char b[4];
    int both = mkfifo("/tmp/px-fifo3", 0600) == 0 ? open("/tmp/px-fifo3", O_RDWR) : -1;
    check("  open to read and write: at once", both >= 0 && write(both, "abc", 3) == 3 && read(both, b, 3) == 3 && !memcmp(b, "abc", 3));
    close(both); unlink("/tmp/px-fifo3");
  }
  if ((pid = fork()) == 0) _exit(mkfifo("/tmp/px-fifo2", 0660) == 0 ? 0 : 1);
  check("  one whose maker ended: still there", status_of(pid) == 0 && pipe(p) == 0 && close(p[0]) == 0 && close(p[1]) == 0
        && stat("/tmp/px-fifo2", &st) == 0 && st.st_mode == (S_IFIFO | 0640));
  {
    DIR * d = opendir("/tmp");
    struct dirent * e;
    int n = 0;
    while (d && (e = readdir(d))) n += !strcmp(e->d_name, "px-fifo2");
    if (d) closedir(d);
    check("  listed in its folder", n == 1);
  }
  check("  gone when removed", unlink("/tmp/px-fifo2") == 0 && stat("/tmp/px-fifo2", &st) == -1 && errno == ENOENT);
  check("mknod: a pipe, not a device", mknod("/tmp/px-fifo3", S_IFIFO | 0600, 0) == 0 && unlink("/tmp/px-fifo3") == 0
        && mknod("/tmp/px-dev", S_IFCHR | 0600, makedev(1, 3)) == -1 && errno == EPERM);
  /* a parent that ends as soon as it has forked: the child keeps the pipe */
  pipe(p);
  if ((pid = fork()) == 0) {
    if (fork() == 0) { usleep(200000); _exit(write(p[1], "alive", 5) == 5 ? 0 : 1); }
    _exit(0);
  }
  close(p[1]);
  status_of(pid);
  check("a daemon: its parent ended at once, its pipe open", read(p[0], b, sizeof b) == 5
        && read(p[0], b, 1) == 0);
  close(p[0]);
}

/* descriptors passed in a local socket (SCM_RIGHTS): to a forked child, a
   pipe and a file whose position the two share; and over a connection */
static int send_fds(int sock, const char * data, int n, const int * fds, int nfds)
{
  struct msghdr m = { 0 };
  struct iovec v = { (void *)data, n };
  union { struct cmsghdr h; char b[CMSG_SPACE(8 * sizeof(int))]; } u;
  struct cmsghdr * c;
  memset(&u, 0, sizeof u);
  m.msg_iov = &v; m.msg_iovlen = 1;
  m.msg_control = u.b; m.msg_controllen = CMSG_SPACE(nfds * sizeof(int));
  c = CMSG_FIRSTHDR(&m);
  c->cmsg_level = SOL_SOCKET; c->cmsg_type = SCM_RIGHTS; c->cmsg_len = CMSG_LEN(nfds * sizeof(int));
  memcpy(CMSG_DATA(c), fds, nfds * sizeof(int));
  return (int)sendmsg(sock, &m, 0);
}

static int recv_fds(int sock, char * data, int n, int * fds, int * nfds)
{
  struct msghdr m = { 0 };
  struct iovec v = { data, n };
  union { struct cmsghdr h; char b[CMSG_SPACE(8 * sizeof(int))]; } u;
  struct cmsghdr * c;
  int r;
  m.msg_iov = &v; m.msg_iovlen = 1;
  m.msg_control = u.b; m.msg_controllen = sizeof u.b;
  r = (int)recvmsg(sock, &m, 0);
  *nfds = 0;
  for (c = CMSG_FIRSTHDR(&m); r >= 0 && c; c = CMSG_NXTHDR(&m, c))
    if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) {
      int k = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
      memcpy(fds + *nfds, CMSG_DATA(c), k * sizeof(int));
      *nfds += k;
    }
  return r;
}

/* a descriptor received (SCM_RIGHTS) and mapped, as Wine's client maps
   what wineserver sends (mynos-m3mx.4): a memfd and a file, shared both
   ways, at a fixed address too, and privately */
static int mapped_child(int sock)
{
  int fds[8], n, k = 0, i;
  char b[8];
  char * m, * fx, * pr, * want;
  for (i = 0; i < 2; i++) {
    if (recv_fds(sock, b, sizeof b, fds, &n) < 1 || n != 1) return 1 << (i * 4);
    want = i == 0 ? "memfd" : "file";
    m = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, fds[0], 0);
    if (m == MAP_FAILED) { k |= 2 << (i * 4); close(fds[0]); write(sock, "n", 1); continue; }   /* (an answer all the same) */
    if (memcmp(m, want, strlen(want)) || m[4096] != 'B') k |= 4 << (i * 4);
    /* at an address of its own choosing, over what it reserved there */
    fx = mmap(NULL, 3 * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (fx == MAP_FAILED || mmap(fx + 4096, 4096, PROT_READ, MAP_SHARED | MAP_FIXED, fds[0], 0) != fx + 4096 ||
        memcmp(fx + 4096, want, strlen(want)))
      k |= 8 << (i * 4);
    pr = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE, fds[0], 0);
    if (pr == MAP_FAILED || memcmp(pr, want, strlen(want))) k |= 8 << (i * 4);
    else pr[0] = 'p';                                   /* (its own) */
    m[100] = 'c';                                       /* the parent sees it */
    msync(m, 8192, MS_SYNC);
    write(sock, "w", 1);
    close(fds[0]);
  }
  return k;
}

static void passed_mapped(void)
{
  int p[2], mf, ff, st;
  char * pm, * fm, b[4];
  pid_t pid;
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, p) != 0) { check("SCM_RIGHTS, mapped: a socket pair", 0); return; }
  mf = memfd_create("px-mapped", 0);
  ff = open(F("mapped"), O_RDWR | O_CREAT | O_TRUNC, 0644);
  if (mf < 0 || ff < 0 || ftruncate(mf, 8192) < 0 || ftruncate(ff, 8192) < 0) { check("SCM_RIGHTS, mapped: the two files", 0); return; }
  pm = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, mf, 0);
  fm = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, ff, 0);
  if (pm == MAP_FAILED || fm == MAP_FAILED) { check("SCM_RIGHTS, mapped: the parent's mappings", 0); return; }
  memcpy(pm, "memfd", 5); pm[4096] = 'B';
  memcpy(fm, "file", 4); fm[4096] = 'B';
  msync(pm, 8192, MS_SYNC); msync(fm, 8192, MS_SYNC);
  if ((pid = fork()) == 0) {
    close(p[0]); close(mf); close(ff);          /* (only what it is sent) */
    _exit(mapped_child(p[1]));
  }
  close(p[1]);
  send_fds(p[0], "m", 1, &mf, 1);
  st = read(p[0], b, 1) == 1 && pm[100] == 'c';
  send_fds(p[0], "f", 1, &ff, 1);
  st = (read(p[0], b, 1) == 1 && fm[100] == 'c') * 2 + st;
  {
    int n = status_of(pid);
    if (n) printf("posix: (SCM_RIGHTS, mapped: the child's %x: by fours, memfd then file: 1 none, 2 mmap, 4 its bytes, 8 fixed or private)\n", n);
    check("SCM_RIGHTS, mapped: a memfd and a file, shared, fixed, private", n == 0);
  }
  check("  what the child wrote there, the parent sees", st == 3);
  check("  the parent's own, not the child's private write", pm[0] == 'm' && fm[0] == 'f');
  munmap(pm, 8192); munmap(fm, 8192);
  close(mf); close(ff); close(p[0]); unlink(F("mapped"));
}

/* a socket passed in a local socket (SCM_RIGHTS), as Wine's
   NtCreateUserProcess passes a new process's to wineserver, and one kept
   across exec: each talks, and passes descriptors still (mynos-m3mx.14) */
/* a read that waits 2 s at most (a check fails, it does not hang) */
static ssize_t read_soon(int fd, void * b, size_t n)
{
  struct pollfd pf = { fd, POLLIN, 0 };
  return poll(&pf, 1, 2000) == 1 ? read(fd, b, n) : -1;
}

static int sock_child(int ctl)
{
  int fds[8], n, q[2], k = 0;
  char b[8];
  if (recv_fds(ctl, b, sizeof b, fds, &n) < 1 || n != 1) return 1;
  {
    /* (its other end open: nothing to read, not hung up, through poll and
       epoll, as wineserver looks at a new process's socket) */
    struct pollfd pf = { fds[0], POLLIN, 0 };
    struct epoll_event ev, got;
    int ep = epoll_create1(0);
    if (poll(&pf, 1, 0) != 0 || pf.revents) k |= 32;
    memset(&ev, 0, sizeof ev);
    ev.events = EPOLLIN;
    ev.data.fd = fds[0];
    if (ep < 0 || epoll_ctl(ep, EPOLL_CTL_ADD, fds[0], &ev) < 0 || epoll_wait(ep, &got, 1, 0) != 0) k |= 64;
    if (ep >= 0) close(ep);
  }
  if (write(fds[0], "hello", 5) != 5) k |= 2;
  if (pipe(q) == 0) {
    if (send_fds(fds[0], "q", 1, &q[1], 1) != 1) k |= 4;
    close(q[1]);
    if (read(q[0], b, 4) != 4 || memcmp(b, "back", 4)) k |= 8;
    close(q[0]);
  } else k |= 16;
  {
    /* (and receives one through it: wineserver does, the new process's pipes) */
    int got[8], m = 0;
    if (recv_fds(fds[0], b, sizeof b, got, &m) < 1 || m != 1) k |= 128;
    else { if (write(got[0], "took", 4) != 4) k |= 128; close(got[0]); }
  }
  close(fds[0]);
  return k;
}

static void passed_socket(void)
{
  int p[2], s[2], fds[8], n = 0, st, k;
  char b[16];
  pid_t pid;
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, p) || socketpair(AF_UNIX, SOCK_STREAM, 0, s)) {
    check("SCM_RIGHTS: a socket passed: two socket pairs", 0);
    return;
  }
  if ((pid = fork()) == 0) { close(p[0]); close(s[0]); close(s[1]); _exit(sock_child(p[1])); }
  close(p[1]);
  st = send_fds(p[0], "s", 1, &s[1], 1) == 1;
  if (!st) printf("posix: (a socket passed: sendmsg: %s)\n", strerror(errno));
  close(s[1]);                                  /* (the sender's own gone, as Wine's) */
  close(p[0]);
  check("SCM_RIGHTS: a socket passed", st);
  check("  the child talks through it", read(s[0], b, 5) == 5 && !memcmp(b, "hello", 5));
  if (recv_fds(s[0], b, sizeof b, fds, &n) >= 1 && n == 1) {
    if (write(fds[0], "back", 4) != 4) n = -1;
    close(fds[0]);
  }
  check("  and passes a descriptor back over it", n == 1);
  {
    int q[2];
    st = 0;
    if (pipe(q) == 0) {
      st = send_fds(s[0], "r", 1, &q[1], 1) == 1;
      close(q[1]);
      st = st && read_soon(q[0], b, 4) == 4 && !memcmp(b, "took", 4);
      close(q[0]);
    }
    check("  and is passed one through it", st);
  }
  k = status_of(pid);
  if (k) printf("posix: (the child of the socket passed: %d: 1 none, 2 write, 4 sendmsg, 8 the pipe back, 32 poll, 64 epoll, 128 one received)\n", k);
  check("  the child's side as it should be", k == 0);
  close(s[0]);
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0) {
    char num[16];
    snprintf(num, sizeof num, "%d", s[1]);
    fflush(stdout);
    if ((pid = fork()) == 0) { close(s[0]); execl("/posix", "posix", "--sock", num, (char *)NULL); _exit(30); }
    close(s[1]);
    n = 0;
    if (recv_fds(s[0], b, sizeof b, fds, &n) >= 1 && n == 1) {
      if (write(fds[0], "x", 1) != 1) n = -1;
      close(fds[0]);
    }
    k = status_of(pid);
    if (k != 9) printf("posix: (the program after exec: %d: 3 its sendmsg, 4 the byte)\n", k);
    check("  a socket kept across exec passes descriptors still", n == 1 && k == 9);
    close(s[0]);
  }
  /* to another program over a connection, its sender's own closed at once:
     not hung up there while this end is open (Wine: wineserver kills a new
     process whose socket polls closed) */
  {
    struct sockaddr_un u;
    int l = socket(AF_UNIX, SOCK_STREAM, 0), c = -1;
    unlink("/tmp/px-sockpass");
    if (l >= 0 && bind(l, (struct sockaddr *)&u, un(&u, "/tmp/px-sockpass")) == 0 && listen(l, 1) == 0 &&
        socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0) {
      fflush(stdout);
      if ((pid = fork()) == 0) { close(s[0]); close(s[1]); close(l); execl("/posix", "posix", "--sockrecv", "/tmp/px-sockpass", (char *)NULL); _exit(30); }
      c = accept(l, NULL, NULL);
      n = c >= 0 && send_fds(c, "p", 1, &s[1], 1) == 1;
      close(s[1]);
      st = n && read_soon(s[0], b, 2) == 2 && !memcmp(b, "ok", 2);
      {
        int q[2];
        if (st && pipe(q) == 0) {
          st = send_fds(s[0], "t", 1, &q[1], 1) == 1;
          close(q[1]);
          st = st && read_soon(q[0], b, 2) == 2 && !memcmp(b, "in", 2);
          close(q[0]);
        } else st = 0;
      }
      k = status_of(pid);
      if (k != 9) printf("posix: (the other program: %d: 2 connect, 3 none, 5 epoll_ctl, 6 epoll saw it, 7 write, 8 none through it, 10 its write)\n", k);
      check("  to another program over a connection: not closed there, talks, is passed one", st && k == 9);
      close(s[0]);
    } else check("  to another program over a connection: a listening socket", 0);
    if (c >= 0) close(c);
    if (l >= 0) close(l);
    unlink("/tmp/px-sockpass");
  }
}

/* every directory a stat finds has a file number, not 0 with device 0:
   Wine takes a missing drive for (0, 0), and made /usr its drive A:
   (mynos-m3mx.16); two of them are not the same file */
static void numbered_dirs(void)
{
  static const char * const dirs[] = { "/", "/usr", "/usr/local", "/tmp", "/home", "/home/user", "/bin", "/lib", "/etc", "/dev", "/svc", "/proc" };
  struct stat st, sa[12];
  int i, j, n = 0, zero = 0, same = 0;
  for (i = 0; i < (int)(sizeof dirs / sizeof dirs[0]); i++) {
    if (stat(dirs[i], &st) != 0 || !S_ISDIR(st.st_mode)) continue;
    if (st.st_ino == 0) { zero++; printf("posix: (%s: device %lu, file number 0)\n", dirs[i], (unsigned long)st.st_dev); }
    for (j = 0; j < n; j++)
      if (sa[j].st_dev == st.st_dev && sa[j].st_ino == st.st_ino) {
        same++;
        printf("posix: (%s: the same device %lu and number %lu as one before)\n", dirs[i], (unsigned long)st.st_dev, (unsigned long)st.st_ino);
      }
    sa[n++] = st;
  }
  check("directories: each a file number of its own, none 0", n > 3 && zero == 0 && same == 0);
}

/* a directory passed (SCM_RIGHTS), as wineserver passes its client the
   folder it lists: fchdir to it, a file of it found by name and by readdir
   (mynos-m3mx.17) */
/* more than 256 files open (mynos-m3mx.18: wineserver keeps one for each
   file its clients map, and ran out at 253): those past the first 256 have
   names after the sockets' and eventfds', and go through fork, exec and a
   socket's pipes kept across exec as the others do */
/* a PE image as Wine maps one (mynos-m3mx.19): room reserved, the file's
   sections mapped over it private, the pointers in them made right for
   where it is (relocations), then read only, executable or written; a fork,
   one more and an exec, as Wine starts a process: every page as written,
   in the parent and the child. rpcrt4's table of functions was found as in
   the file in explorer, its call went to where the DLL would have been */
#define IMG_PAGES 48
static int img_lost(char * at, long delta)
{
  int i, k, lost = 0;
  static const int where[] = { 0, 8, 0xF50, 0xFF8 };
  for (i = 0; i < IMG_PAGES; i++)
    for (k = 0; k < 4; k++) {
      uint64_t want = 0x180000000ull + i * 4096 + where[k] + delta;
      if (*(uint64_t *)(at + i * 4096 + where[k]) != want) lost++;
    }
  return lost;
}
static void image_like(void)
{
  static const int sec[4] = { 0, 16, 40, IMG_PAGES };       /* text, rdata, data */
  static const int prot[3] = { PROT_READ | PROT_EXEC, PROT_READ, PROT_READ | PROT_WRITE };
  static uint64_t page[512];
  char * at;
  long delta;
  int fd, i, k, ok = 1, before, after, st = -1;
  pid_t pid;
  fd = file(F("img"));
  for (i = 0; i < IMG_PAGES; i++) {
    for (k = 0; k < 512; k++) page[k] = 0x180000000ull + i * 4096 + k * 8;
    if (write(fd, page, sizeof page) != sizeof page) ok = 0;
  }
  at = mmap(NULL, (IMG_PAGES + 16) * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  for (i = 0; i < 3; i++)
    if (mmap(at + sec[i] * 4096, (sec[i + 1] - sec[i]) * 4096, PROT_READ | PROT_WRITE,
             MAP_PRIVATE | MAP_FIXED, fd, sec[i] * 4096) != at + sec[i] * 4096) ok = 0;
  check("an image's sections mapped private over room kept for them", ok && at != MAP_FAILED
        && img_lost(at, 0) == 0);
  delta = (long)((uintptr_t)at - 0x180000000ull);
  for (i = 0; i < IMG_PAGES; i++)
    for (k = 0; k < 4; k++) {
      static const int where[] = { 0, 8, 0xF50, 0xFF8 };
      *(uint64_t *)(at + i * 4096 + where[k]) += delta;
    }
  before = img_lost(at, delta);
  for (i = 0; i < 3; i++) if (mprotect(at + sec[i] * 4096, (sec[i + 1] - sec[i]) * 4096, prot[i])) ok = 0;
  after = img_lost(at, delta);
  if (before || after) printf("posix: image: %d lost before mprotect, %d after\n", before, after);
  check("  relocated, then read only and executable: every page as written", ok && !before && !after);
  fflush(stdout);
  if ((pid = fork()) == 0) {
    int lost = img_lost(at, delta), g, gst = -1;
    if ((g = fork()) == 0) { execl("/posix", "posix", "--five", (char *)NULL); _exit(30); }
    waitpid(g, &gst, 0);
    at[sec[2] * 4096 + 100] = 1;          /* (the data's page, written in the child) */
    lost += img_lost(at, delta);
    _exit(lost ? (lost > 100 ? 100 : lost) : 0);
  }
  waitpid(pid, &st, 0);
  after = img_lost(at, delta);
  at[sec[2] * 4096 + 200] = 2;
  if (!WIFEXITED(st) || WEXITSTATUS(st) || after)
    printf("posix: image: the child lost %d, the parent %d after the fork\n", WIFEXITED(st) ? WEXITSTATUS(st) : -1, after);
  check("  a fork, one more and an exec: the same in both", WIFEXITED(st) && WEXITSTATUS(st) == 0 && after == 0
        && img_lost(at, delta) == 0 && at[sec[2] * 4096 + 100] == 1);   /* (the child's write not here) */
  munmap(at, (IMG_PAGES + 16) * 4096);
  close(fd);
  remove(F("img"));
}

/* a view given up as Wine does it (unmap_area: anonymous PROT_NONE over it,
   the room kept), the file mapped there again and written anew */
#define AGAIN_PAGES 32
static int again_lost(volatile uint64_t * at, int from, int to, uint64_t mark)
{
  int i, lost = 0;
  for (i = from; i < to; i++) if (at[i * 512] != mark + i || at[i * 512 + 300] != mark + i) lost++;
  return lost;
}
static int again_file(void)
{
  static uint64_t page[512];
  int fd = open("/tmp/px-again", O_RDWR | O_CREAT | O_TRUNC, 0644), i;
  for (i = 0; i < AGAIN_PAGES; i++) {
    memset(page, 0, sizeof page);
    page[0] = page[300] = 0xF11E + i;
    if (write(fd, page, sizeof page) != sizeof page) { close(fd); return -1; }
  }
  return fd;
}
/* pagerd's budget (pages): n > 0 sets it, else only asked; the budget
   before, or -1 (no pagerd) */
static long pager_budget(long n)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  long b = -1, port = mynos_registryLookUp("pager"), c, i;
  if (port < 0 || (c = mynos_connectToPort((int)port)) < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, "pager/1");
  wire_put_int(&w, 2);                          /* Stats: 0, then regions, given, refused, resident, budget... */
  if (!w.error && mynos_send((int)c, w.buf, w.len, 0) >= 0 && mynos_recv((int)c, &msg, 0, 5000) >= 0) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) { for (i = 0; i < 4; i++) wire_get_int(&r); b = (long)wire_get_int(&r); }
    if (r.error) b = -1;
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel((int)c);
  if (b < 0 || n <= 0) return b;
  if ((c = mynos_connectToPort((int)port)) < 0) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, "pager/1");
  wire_put_int(&w, 5);                          /* Budget n */
  wire_put_int(&w, n);
  if (w.error || mynos_send((int)c, w.buf, w.len, 0) < 0 || mynos_recv((int)c, &msg, 0, 5000) < 0) b = -1;
  else mynos_freeMsg(&msg);
  wire_writer_free(&w);
  mynos_freeChannel((int)c);
  return b;
}

static void mapped_again(void)
{
  volatile uint64_t * at, * other;
  volatile char * big;
  size_t big_size = 3 << 20;
  int fd, i, ok = 1, lost, rounds = 1;
  long sum = 0, budget;
  fd = again_file();
  at = mmap(NULL, AGAIN_PAGES * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (fd < 0 || mmap((void *)at, AGAIN_PAGES * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, fd, 0) != (void *)at) ok = 0;
  for (i = 0; i < AGAIN_PAGES; i++) at[i * 512] = at[i * 512 + 300] = 0x1000 + i;       /* written first */
  if (mmap((void *)at, AGAIN_PAGES * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) != (void *)at) ok = 0;
  if (mmap((void *)at, AGAIN_PAGES * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, fd, 0) != (void *)at) ok = 0;
  for (i = 0; i < AGAIN_PAGES; i++) at[i * 512] = at[i * 512 + 300] = 0x2000 + i;       /* and again */
  check("a file mapped where its view was given up: written anew", ok && again_lost(at, 0, AGAIN_PAGES, 0x2000) == 0);
  munmap((void *)at, AGAIN_PAGES * 4096);
  close(fd);
  /* pages of a private mapping written first (pagerd gives them: its own),
     taken back to the swap, pagerd short of room; the file's pages read
     again elsewhere; then a page before them read: pagerd maps it with
     those after it it has, and the written ones must not be the file's
     again (mynos-m3mx.19: explorer's rpcrt4 found as in the file, its call
     to where the DLL would have been) */
  /* (pagerd short of room soon: its budget 256 pages a moment, 3 MB written
     enough; without the budget's request, 12 MB twice, 80 s a disk) */
  if ((budget = pager_budget(256)) <= 0) { big_size = 12 << 20; rounds = 2; }
  fd = again_file();
  at = mmap(NULL, AGAIN_PAGES * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
  for (i = 8; i < 16 && at != MAP_FAILED; i++) at[i * 512] = at[i * 512 + 300] = 0x3000 + i;
  if (fd < 0) ok = 0; else close(fd);
  fd = open("/tmp/px-big", O_RDWR | O_CREAT | O_TRUNC, 0644);
  if (fd < 0 || ftruncate(fd, big_size) < 0) ok = 0;
  big = mmap(NULL, big_size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
  for (i = 0; big != MAP_FAILED && i < rounds; i++) {
    size_t k;
    for (k = 0; k < big_size; k += 4096) big[k] = (char)i;      /* (written first: pagerd's own) */
  }
  if (big != MAP_FAILED) munmap((void *)big, big_size);
  close(fd);
  remove("/tmp/px-big");
  fd = open("/tmp/px-again", O_RDONLY);
  other = mmap(NULL, AGAIN_PAGES * 4096, PROT_READ, MAP_PRIVATE, fd, 0);
  for (i = 0; other != MAP_FAILED && i < AGAIN_PAGES; i++) sum += (long)(other[i * 512] - (0xF11E + i));
  for (i = 0; i < 8; i++) sum += (long)(at[i * 512] - (0xF11E + i));      /* (read: those after it too) */
  lost = again_lost(at, 8, 16, 0x3000);
  if (budget > 0) pager_budget(budget);
  if (lost) printf("posix: mapped again: %d of 8 written pages lost (the first %lx)\n", lost, (unsigned long)at[8 * 512]);
  check("  written, to the swap; one before read: the written as written", ok && at != MAP_FAILED
        && other != MAP_FAILED && sum == 0 && lost == 0);
  munmap((void *)at, AGAIN_PAGES * 4096);
  if (other != MAP_FAILED) munmap((void *)other, AGAIN_PAGES * 4096);
  close(fd);
  remove("/tmp/px-again");
}

#define MANY 600
static void many_files(void)
{
  static int r[MANY];
  struct rlimit rl;
  int i, opened = 0, w = -1, s[2], k, n, fds[1];
  char c = 0, b[4], num[16];
  pid_t pid;
  check("files: getrlimit says 1000 and more may be open", getrlimit(RLIMIT_NOFILE, &rl) == 0 && rl.rlim_cur >= 1000);
  k = file(F("many"));
  write(k, "m", 1);
  close(k);
  for (i = 0; i < MANY; i++) if ((r[i] = open(F("many"), O_RDONLY)) >= 0) opened++; else break;
  check("  600 open at once", opened == MANY);
  if (opened == MANY) {
    check("  the last read", read(r[MANY - 1], &c, 1) == 1 && c == 'm');
    w = open(F("manyw"), O_WRONLY | O_CREAT | O_TRUNC, 0644);
    fflush(stdout);
    if (w >= 0 && (pid = fork()) == 0) {
      c = 0;
      if (lseek(r[MANY - 2], 0, SEEK_SET) != 0 || read(r[MANY - 2], &c, 1) != 1 || c != 'm') _exit(2);
      if (write(w, "a", 1) != 1) _exit(3);
      if (dup2(w, 5) != 5) _exit(4);
      execl("/posix", "posix", "--five", (char *)NULL);
      _exit(6);
    }
    k = w >= 0 ? status_of(pid) : -1;
    if (k != 5) printf("posix: (the child with 600 files: %d: 2 a read, 3 a write, 4 dup2, 6 exec)\n", k);
    check("  a child has them, and the program it runs one of them", k == 5 && holds(F("manyw"), "afive"));
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, s) == 0) {
      snprintf(num, sizeof num, "%d", s[1]);
      fflush(stdout);
      if ((pid = fork()) == 0) { close(s[0]); execl("/posix", "posix", "--sock", num, (char *)NULL); _exit(30); }
      close(s[1]);
      n = 0;
      if (recv_fds(s[0], b, sizeof b, fds, &n) >= 1 && n == 1) {
        if (write(fds[0], "x", 1) != 1) n = -1;
        close(fds[0]);
      }
      k = status_of(pid);
      if (k != 9) printf("posix: (the program after exec, 600 files open: %d: 3 its sendmsg, 4 the byte)\n", k);
      check("  a socket made then, kept across exec, passes descriptors", n == 1 && k == 9);
      close(s[0]);
    } else check("  a socket made then", 0);
  }
  for (i = 0; i < opened; i++) close(r[i]);
  if (w >= 0) close(w);
  k = open(F("many"), O_RDONLY);
  check("  all closed, a file opens again", k >= 0 && k < 64);
  if (k >= 0) close(k);
  unlink(F("many"));
  unlink(F("manyw"));
}

static void passed_dir(void)
{
  int p[2], d, f, st = -1;
  pid_t pid;
  char here[256];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, p) != 0 || !getcwd(here, sizeof here)) { check("SCM_RIGHTS: a directory: a socket pair", 0); return; }
  if ((f = open(F("dirpass"), O_WRONLY | O_CREAT | O_TRUNC, 0644)) >= 0) close(f);
  d = open(dir, O_RDONLY | O_DIRECTORY);
  if ((pid = fork()) == 0) {
    int fds[8], n = 0, k = 0;
    char b[4];
    DIR * dd;
    struct dirent * e;
    close(p[0]);
    if (d >= 0) close(d);
    if (recv_fds(p[1], b, sizeof b, fds, &n) < 1 || n != 1) _exit(1);
    if (chdir("/") != 0 || fchdir(fds[0]) != 0) _exit(2);
    if (access("px-dirpass", F_OK) != 0) {
      char at[256];
      k |= 4;
      fprintf(stderr, "posix: (the child of the directory passed: in %s)\n", getcwd(at, sizeof at) ? at : "?");
    }
    if ((dd = opendir("."))) {
      int found = 0;
      while ((e = readdir(dd))) if (!strcmp(e->d_name, "px-dirpass")) found = 1;
      closedir(dd);
      if (!found) k |= 8;
    } else k |= 8;
    _exit(k);
  }
  close(p[1]);
  if (d < 0 || send_fds(p[0], "d", 1, &d, 1) != 1) printf("posix: (a directory passed: open %d, sendmsg: %s)\n", d, strerror(errno));
  if (d >= 0) close(d);
  st = status_of(pid);
  if (st) printf("posix: (the child of the directory passed: %d: 1 none, 2 fchdir, 4 by name, 8 by readdir)\n", st);
  check("SCM_RIGHTS: a directory passed: fchdir to it, its files there", st == 0);
  close(p[0]);
  unlink(F("dirpass"));
  if (chdir(here) != 0) printf("posix: (back to %s: %s)\n", here, strerror(errno));
}

static void passed(void)
{
  int p[2], q[2], f, fds[8], n, s, c, a;
  char b[64];
  pid_t pid;
  struct sockaddr_un u;
  socketpair(AF_UNIX, SOCK_STREAM, 0, p);
  pipe(q);
  f = open(F("passed"), O_RDWR | O_CREAT | O_TRUNC, 0644);
  write(f, "A", 1);
  if ((pid = fork()) == 0) {
    int r1, r2, k = 0;
    close(p[0]); close(q[0]); close(q[1]); close(f);
    r1 = recv_fds(p[1], b, sizeof b, fds, &n);          /* "abc": up to the record */
    k |= (r1 == 3 && n == 0) ? 0 : 1;
    r2 = recv_fds(p[1], b, sizeof b, fds, &n);          /* "x", its two */
    k |= (r2 >= 1 && b[0] == 'x' && n == 2) ? 0 : 2;
    if (n == 2) {
      k |= write(fds[0], "via pipe", 8) == 8 ? 0 : 4;
      k |= write(fds[1], "shared", 6) == 6 ? 0 : 8;
      close(fds[0]); close(fds[1]);
    }
    _exit(k);
  }
  close(p[1]);
  check("SCM_RIGHTS: a pipe and a file to a forked child", write(p[0], "abc", 3) == 3
        && send_fds(p[0], "x", 1, (int []){ q[1], f }, 2) == 1 && close(q[1]) == 0);
  n = status_of(pid);
  check("  the child had them where the bytes said, and used them", n == 0);
  if (n) printf("posix: SCM_RIGHTS child status %d\n", n);
  check("  what it wrote in the pipe", read(q[0], b, sizeof b) == 8 && !memcmp(b, "via pipe", 8)
        && read(q[0], b, 1) == 0);
  check("  the file's position one for both", write(f, "B", 1) == 1 && lseek(f, 0, SEEK_SET) == 0
        && read(f, b, sizeof b) == 8 && !memcmp(b, "AsharedB", 8));
  close(q[0]); close(f); close(p[0]); unlink(F("passed"));
  /* over a connection, in one process */
  s = socket(AF_UNIX, SOCK_STREAM, 0);
  bind(s, (struct sockaddr *)&u, un(&u, "/tmp/px-pass"));
  listen(s, 1);
  c = local_client("/tmp/px-pass");
  a = accept(s, NULL, NULL);
  pipe(q);
  check("  over a connection: sent", send_fds(c, "y", 1, &q[0], 1) == 1);
  check("  received, the pipe read by it", recv_fds(a, b, sizeof b, fds, &n) == 1 && n == 1
        && write(q[1], "z", 1) == 1 && read(fds[0], b, 1) == 1 && b[0] == 'z');
  if (n == 1) close(fds[0]);
  close(q[0]); close(q[1]); close(a); close(c); close(s); unlink("/tmp/px-pass");
}

static int add(int ep, int fd, uint32_t events)
{
  struct epoll_event e = { .events = events, .data.fd = fd };
  return epoll_ctl(ep, EPOLL_CTL_ADD, fd, &e);
}

static void waits(void)
{
  struct itimerspec it = { .it_value = { 0, 100000000 } }, left;
  struct epoll_event e[4];
  struct pollfd f;
  uint64_t v = 0;
  pthread_t t;
  int tm = timerfd_create(CLOCK_MONOTONIC, 0), ep, p[2], q[2], n, i;
  char b[16];
  long t0 = ms_now();

  check("timerfd", tm >= 0 && timerfd_settime(tm, 0, &it, NULL) == 0
        && timerfd_gettime(tm, &left) == 0 && left.it_value.tv_nsec > 0 && left.it_value.tv_nsec <= 100000000);
  f.fd = tm; f.events = POLLIN;
  check("  poll: not yet, then after 100 ms", poll(&f, 1, 0) == 0 && poll(&f, 1, 3000) == 1
        && ms_now() - t0 >= 99 && ms_now() - t0 < 1000 && read(tm, &v, 8) == 8 && v == 1);
  it.it_value.tv_nsec = it.it_interval.tv_nsec = 20000000;
  timerfd_settime(tm, 0, &it, NULL);
  usleep(110000);
  check("  every 20 ms: the ends counted", read(tm, &v, 8) == 8 && v >= 4 && read(tm, &v, 8) == 8 && v >= 1);
  memset(&it, 0, sizeof it);
  check("  stopped; O_NONBLOCK: EAGAIN", timerfd_settime(tm, 0, &it, NULL) == 0
        && fcntl(tm, F_SETFL, O_NONBLOCK) == 0 && read(tm, &v, 8) == -1 && errno == EAGAIN);

  ep = epoll_create1(0);
  pipe2(p, O_NONBLOCK); pipe2(q, O_NONBLOCK);
  check("epoll: add; twice: EEXIST; nothing yet", ep >= 0 && add(ep, p[0], EPOLLIN) == 0
        && add(ep, p[0], EPOLLIN) == -1 && errno == EEXIST && add(ep, tm, EPOLLIN) == 0
        && epoll_wait(ep, e, 4, 0) == 0);
  write(p[1], "abc", 3);
  check("  a pipe with something, as long as it has", epoll_wait(ep, e, 4, 1000) == 1
        && e[0].data.fd == p[0] && e[0].events == EPOLLIN && epoll_wait(ep, e, 4, 0) == 1
        && read(p[0], b, 8) == 3 && epoll_wait(ep, e, 4, 0) == 0);
  it.it_value.tv_nsec = 50000000;
  timerfd_settime(tm, 0, &it, NULL);
  check("  a timer", epoll_wait(ep, e, 4, 2000) == 1 && e[0].data.fd == tm && read(tm, &v, 8) == 8);
  wfd = p[1];
  pthread_create(&t, NULL, late, NULL);
  check("  another thread's write", epoll_wait(ep, e, 4, -1) == 1 && e[0].data.fd == p[0]);
  pthread_join(t, NULL);
  read(p[0], b, sizeof b);
  add(ep, q[0], EPOLLIN | EPOLLET);
  add(ep, q[1], EPOLLOUT | EPOLLET);
  n = epoll_wait(ep, e, 4, 0);
  check("  EPOLLET: room to write told once", n == 1 && e[0].data.fd == q[1] && epoll_wait(ep, e, 4, 0) == 0);
  write(q[1], "xy", 2);
  n = epoll_wait(ep, e, 4, 0);
  check("  something to read told once, and again after the end of it", n == 1 && e[0].data.fd == q[0]
        && epoll_wait(ep, e, 4, 0) == 0 && read(q[0], b, 1) == 1 && read(q[0], b, 8) == 1
        && (i = write(q[1], "z", 1)) == 1 && epoll_wait(ep, e, 4, 0) == 1 && read(q[0], b, 8) == 1);
  e[0].events = EPOLLIN | EPOLLONESHOT; e[0].data.fd = p[0];
  epoll_ctl(ep, EPOLL_CTL_MOD, p[0], e);
  write(p[1], "1", 1);
  check("  EPOLLONESHOT", epoll_wait(ep, e, 4, 0) == 1 && epoll_wait(ep, e, 4, 0) == 0);
  close(p[0]);
  check("  a closed one forgotten", epoll_ctl(ep, EPOLL_CTL_DEL, p[0], e) == -1
        && close(p[1]) == 0 && epoll_wait(ep, e, 4, 0) == 0);
  close(q[0]); close(q[1]); close(tm); close(ep);
}

/* a NULL path: EFAULT, as Linux gives (BusyBox's vi calls open(NULL) when
   it has no file, and took the crash for its own: mynos-7wqy) */
static int null_failed;
#define NUL(call) do { errno = 0; if (!((call) == -1 && errno == EFAULT)) { null_failed++; \
      printf("posix:   NULL path, not EFAULT: %s\n", #call); } } while (0)
/* Linux's small calls that musl made to the kernel, which has none of
   them: libmynos answers them (mynos-7wqy.8) */
static void small_calls(void)
{
  gid_t g[4];
  struct rusage ru;
  struct rlimit rl, more;
  int fd, in, st, i;
  volatile unsigned long spin = 0;
  char b[32];
  off_t at = 2;
  pid_t pid;
  FILE * f;
  check("getgroups: the user's group alone, 0", getgroups(0, NULL) == 1 && getgroups(4, g) == 1 && g[0] == 0);
  /* sendfile: from the file's position, and from an offset left as it was */
  fd = open("/tmp/sf-in", O_CREAT | O_TRUNC | O_RDWR, 0644);
  write(fd, "sendfile!", 9);
  close(fd);
  in = open("/tmp/sf-in", O_RDONLY);
  fd = open("/tmp/sf-out", O_CREAT | O_TRUNC | O_RDWR, 0644);
  i = (int)sendfile(fd, in, &at, 4);
  check("sendfile: 4 bytes from an offset, which moves", i == 4 && at == 6 && lseek(in, 0, SEEK_CUR) == 0);
  check("sendfile: the rest from the file's position", sendfile(fd, in, NULL, 100) == 9);
  close(in);
  lseek(fd, 0, SEEK_SET);
  memset(b, 0, sizeof b);
  read(fd, b, sizeof b - 1);
  close(fd);
  check("sendfile: what was sent", !strcmp(b, "ndfisendfile!"));
  for (i = 0; i < 30000000; i++) spin += i;
  check("getrusage: its own processor time", getrusage(RUSAGE_SELF, &ru) == 0 &&
        ru.ru_utime.tv_sec * 1000000 + ru.ru_utime.tv_usec > 0);
  check("setrlimit: the limit it has, taken", getrlimit(RLIMIT_NOFILE, &rl) == 0 && setrlimit(RLIMIT_NOFILE, &rl) == 0);
  more = rl;
  more.rlim_max = more.rlim_cur = rl.rlim_max + 100;
  check("  more than it has, refused", rl.rlim_max == RLIM_INFINITY || (setrlimit(RLIMIT_NOFILE, &more) < 0 && errno == EPERM));
  more = rl;
  more.rlim_cur = 64;
  check("  lowered, getrlimit says so (kept, not enforced)", setrlimit(RLIMIT_NOFILE, &more) == 0 &&
        getrlimit(RLIMIT_NOFILE, &more) == 0 && more.rlim_cur == 64 && more.rlim_max == rl.rlim_max);
  setrlimit(RLIMIT_NOFILE, &rl);
  /* fopen's "e" and "a": close-on-exec and appending, libmynos's (musl's
     fdopen asked the kernel's fcntl) */
  f = fopen("/tmp/sf-out", "ae");
  check("fopen(\"ae\"): close-on-exec set", f && (fcntl(fileno(f), F_GETFD) & FD_CLOEXEC));
  if (f) { fputs("+", f); fclose(f); }
  fd = open("/tmp/sf-out", O_RDONLY);
  memset(b, 0, sizeof b);
  read(fd, b, sizeof b - 1);
  close(fd);
  check("  and appended", !strcmp(b, "ndfisendfile!+"));
  /* wait4: no garbage for the child's use */
  memset(&ru, 0x55, sizeof ru);
  if ((pid = fork()) == 0) _exit(3);
  check("wait4: the child's status, its use 0", wait4(pid, &st, 0, &ru) == pid && WEXITSTATUS(st) == 3 &&
        ru.ru_utime.tv_sec == 0 && ru.ru_stime.tv_sec == 0);
}

static void null_paths(void)
{
  const char * volatile none = NULL;
  struct stat st;
  struct statvfs v;
  char b[16];
  NUL(open(none, O_RDONLY)); NUL(openat(AT_FDCWD, none, O_RDONLY)); NUL(stat(none, &st));
  NUL(lstat(none, &st)); NUL(fstatat(AT_FDCWD, none, &st, 0)); NUL(access(none, F_OK));
  NUL(chdir(none)); NUL(mkdir(none, 0700)); NUL(rmdir(none)); NUL(unlink(none));
  NUL(unlinkat(AT_FDCWD, none, 0)); NUL(rename(none, "x")); NUL(rename("x", none));
  NUL(link(none, "x")); NUL(symlink("x", none)); NUL(readlink(none, b, sizeof b));
  NUL(chmod(none, 0600)); NUL(chown(none, 0, 0)); NUL(truncate(none, 0));
  NUL(utime(none, NULL)); NUL(statvfs(none, &v)); NUL(mkfifo(none, 0600));
  errno = 0;
  if (!(opendir(none) == NULL && errno == EFAULT)) { null_failed++; printf("posix:   NULL path: opendir\n"); }
  errno = 0;
  if (!(fopen(none, "r") == NULL && errno == EFAULT)) { null_failed++; printf("posix:   NULL path: fopen\n"); }
  check("a NULL path: EFAULT, every call that takes one", null_failed == 0);
}

/* posix_fadvise and posix_fallocate: libmynos's, Linux's calls not in the
   kernel (ENOSYS before: Wine's wineserver and SetFileValidData,
   mynos-m3mx.6). On each file system: ext2's file has holes */
static void allocated(void)
{
  struct stat st;
  int fd = open(F("alloc"), O_CREAT | O_TRUNC | O_RDWR, 0644), ro, p[2], e;
  char b[4];
  e = fd >= 0 && pipe(p) == 0;
  errno = EDOM;
  check("posix_fadvise: taken, and its errors", e && posix_fadvise(fd, 0, 0, POSIX_FADV_SEQUENTIAL) == 0
        && posix_fadvise(fd, 0, 0, POSIX_FADV_RANDOM) == 0 && posix_fadvise(fd, 0, 0, 99) == EINVAL
        && posix_fadvise(fd, 0, -1, POSIX_FADV_NORMAL) == EINVAL && posix_fadvise(p[0], 0, 0, POSIX_FADV_NORMAL) == ESPIPE
        && posix_fadvise(-1, 0, 0, POSIX_FADV_NORMAL) == EBADF && errno == EDOM);
  /* "abc" at 0, "xyz" at 20000, holes between and up to 40000 */
  e = e && pwrite(fd, "abc", 3, 0) == 3 && ftruncate(fd, 40000) == 0 && pwrite(fd, "xyz", 3, 20000) == 3;
  errno = EDOM;
  check("posix_fallocate: past the end, the file made longer", e && posix_fallocate(fd, 0, 70000) == 0
        && errno == EDOM && fstat(fd, &st) == 0 && st.st_size == 70000);
  check("  what was there kept, zeros elsewhere", pread(fd, b, 3, 0) == 3 && !memcmp(b, "abc", 3)
        && pread(fd, b, 3, 20000) == 3 && !memcmp(b, "xyz", 3) && pread(fd, b, 4, 4096) == 4 && !memcmp(b, "\0\0\0\0", 4)
        && pread(fd, b, 1, 39999) == 1 && !b[0] && pread(fd, b, 1, 69999) == 1 && !b[0]);
  check("  inside, the size as it was", posix_fallocate(fd, 100, 50000) == 0 && fstat(fd, &st) == 0
        && st.st_size == 70000 && pread(fd, b, 3, 20000) == 3 && !memcmp(b, "xyz", 3));
  ro = open(F("alloc"), O_RDONLY);
  check("  errors: a length 0, read only, a pipe, no descriptor", posix_fallocate(fd, 0, 0) == EINVAL
        && posix_fallocate(fd, -1, 10) == EINVAL && posix_fallocate(ro, 0, 10) == EBADF
        && posix_fallocate(p[1], 0, 10) == ESPIPE && posix_fallocate(-1, 0, 10) == EBADF);
  check("fallocate: mode 0, the same; keeping the size, EOPNOTSUPP", fallocate(fd, 0, 0, 80000) == 0
        && fstat(fd, &st) == 0 && st.st_size == 80000
        && fallocate(fd, FALLOC_FL_KEEP_SIZE, 0, 90000) == -1 && errno == EOPNOTSUPP);
  close(ro); close(fd); close(p[0]); close(p[1]);
  unlink(F("alloc"));
}

static void others(void)
{
  struct stat st;
  struct statvfs v;
  char b[PATH_MAX], c[16];
  null_paths();
  small_calls();
  allocated();
  int n = open("/dev/null", O_RDWR), z = open("/dev/zero", O_RDONLY), r = open("/dev/urandom", O_RDONLY), t, a, saved;
  FILE * f;
  check("/dev/null, /dev/zero", write(n, "x", 1) == 1 && read(n, b, 1) == 0 && (b[0] = 1, read(z, b, 8) == 8) && b[0] == 0
        && fstat(n, &st) == 0 && S_ISCHR(st.st_mode) && stat("/dev/null", &st) == 0 && S_ISCHR(st.st_mode));
  check("  /dev/urandom, /dev/full", read(r, b, 16) == 16 && read(r, c, 16) == 16 && memcmp(b, c, 16)
        && (a = open("/dev/full", O_WRONLY)) >= 0 && write(a, "x", 1) == -1 && errno == ENOSPC && close(a) == 0);
  {                                     /* (musl's has no %z: mynos-7wqy.10) */
    struct tm tm;
    const char * e;
    memset(&tm, 0, sizeof tm);
    e = strptime("1999-1-2 3:4:5Z", "%Y-%m-%d %T%z", &tm);
    check("strptime: %z, Z", e && !*e && tm.tm_year == 99 && tm.tm_mday == 2 && tm.tm_sec == 5 && tm.tm_gmtoff == 0);
    tm.tm_gmtoff = 1;
    check("  +0130, -01:30, +02", (e = strptime("+0130", "%z", &tm)) && !*e && tm.tm_gmtoff == 5400
          && (e = strptime("-01:30", "%z", &tm)) && !*e && tm.tm_gmtoff == -5400
          && (e = strptime("+02", "%z", &tm)) && !*e && tm.tm_gmtoff == 7200
          && !strptime("x", "%z", &tm) && (e = strptime("12 Mar", "%d %b", &tm)) && !*e && tm.tm_mon == 2);
  }
  check("  /dev/tty, /dev/fd/N", (t = open("/dev/tty", O_RDWR)) >= 0 && isatty(t) && close(t) == 0
        && (snprintf(b, sizeof b, "/dev/fd/%d", z), t = open(b, O_RDONLY)) >= 0 && read(t, b, 4) == 4 && close(t) == 0);
  close(n); close(z); close(r);
  close(file(F("a")));
  check("truncate; statvfs", truncate(F("a"), 1000) == 0 && stat(F("a"), &st) == 0 && st.st_size == 1000
        && statvfs(F("a"), &v) == 0 && v.f_blocks > 0 && v.f_bfree > 0 && v.f_bfree <= v.f_blocks);
  close(file(F("c")));
  { struct stat s1, s2, s3, d;
    check("a file's number: its own, one by name and open", stat(F("a"), &s1) == 0 && stat(F("c"), &s2) == 0
          && (a = open(F("a"), O_RDONLY)) >= 0 && fstat(a, &s3) == 0 && close(a) == 0 && stat(dir, &d) == 0
          && s1.st_ino && s1.st_ino != s2.st_ino && s1.st_ino == s3.st_ino && s1.st_dev == s3.st_dev
          && s1.st_dev == d.st_dev && d.st_ino && d.st_ino != s1.st_ino); }
  check("realpath", chdir(dir) == 0 && realpath("./px-a", b) && !strcmp(b, F("a"))
        && realpath("px-none", b) == NULL && errno == ENOENT);
  check("openat, fstatat, unlinkat here", (a = openat(AT_FDCWD, "px-c", O_RDWR | O_CREAT, 0644)) >= 0
        && fstatat(AT_FDCWD, "px-c", &st, 0) == 0 && close(a) == 0 && unlinkat(AT_FDCWD, "px-c", 0) == 0
        && fstatat(AT_FDCWD, "px-c", &st, 0) == -1 && errno == ENOENT);
  check("chmod, utime: nothing, if it is there", chmod(F("a"), 0600) == 0 && utime(F("a"), NULL) == 0
        && chmod(F("none"), 0600) == -1 && errno == ENOENT && umask(077) == 022 && umask(022) == 077);
  fflush(stdout);
  saved = dup(1);
  f = freopen(F("b"), "w", stdout);
  printf("reopened");
  fflush(stdout);
  dup2(saved, 1);
  close(saved);
  check("freopen of stdout", f == stdout && holds(F("b"), "reopened"));
  chdir("/");
}

/* memory shared between processes, through pagerd */
/* process groups and sessions (doc/decisions/groups.md) */
static int wait_byte(int fd) { char c = 0; return read(fd, &c, 1) == 1 ? c : -1; }

static void groups(void)
{
  int p[2], q[2], st, i;
  pid_t a, b, pid, old = getpgrp();
  check("groups: ours is our parent's", old > 0 && old == getpgid(0) && getsid(0) > 0 && getpgid(getpid()) == old);
  check("groups: the system's takes no signal", old != 1 || (killpg(1, SIGTERM) == -1 && errno == EPERM));
  check("groups: of nobody: ESRCH", getpgid(999999) == -1 && errno == ESRCH && kill(-999999, 0) == -1 && errno == ESRCH);
  /* a job of two, a child of the first's too, which outlives its parent */
  pipe(p); pipe(q);
  if ((a = fork()) == 0) {
    setpgid(0, 0);
    if ((pid = fork()) == 0) {
      if (fork() == 0) { write(p[1], getpgrp() == getppid() ? "x" : "o", 1); for (;;) sleep(10); }
      _exit(0);
    }
    waitpid(pid, NULL, 0);
    write(p[1], "a", 1);
    for (;;) sleep(10);
  }
  check("groups: a child's set by its parent", setpgid(a, a) == 0 && getpgid(a) == a && getpgrp() == old);
  wait_byte(p[0]); wait_byte(p[0]);
  if ((b = fork()) == 0) { for (;;) sleep(10); }
  check("groups: a second one in it", setpgid(b, a) == 0 && getpgid(b) == a && kill(-a, 0) == 0);
  check("groups: into one that is not there: EPERM", setpgid(b, 999999) == -1 && errno == EPERM);
  check("groups: waitpid of one with none ended", waitpid(-a, &st, WNOHANG) == 0 && waitpid(-999999, &st, WNOHANG) == -1 && errno == ECHILD);
  check("groups: stopped together", kill(-a, SIGSTOP) == 0 && waitpid(-a, &st, WUNTRACED) > 0 && WIFSTOPPED(st)
        && waitpid(-a, &st, WUNTRACED) > 0 && WIFSTOPPED(st));
  kill(-a, SIGCONT);
  check("groups: ended together, whose parent had ended too", killpg(a, SIGTERM) == 0
        && waitpid(-a, &st, 0) > 0 && WTERMSIG(st) == SIGTERM && waitpid(-a, &st, 0) > 0
        && waitpid(-a, &st, 0) == -1 && errno == ECHILD);
  for (i = 0; i < 100 && kill(-a, 0) == 0; i++) usleep(20000);
  check("groups:   none left", kill(-a, 0) == -1 && errno == ESRCH);
  close(p[0]); close(p[1]); close(q[0]); close(q[1]);
  if ((pid = fork()) == 0) {
    int ok = setsid() == getpid() && getsid(0) == getpid() && getpgrp() == getpid();
    ok = ok && setsid() == -1 && errno == EPERM && setpgid(0, 0) == -1 && errno == EPERM;
    if (fork() == 0) _exit(getsid(0) == getppid() ? 0 : 1);
    wait(&st);
    _exit(ok && st == 0 ? 7 : 1);
  }
  check("groups: a session of its own, its child's too", status_of(pid) == 7);
  {
    posix_spawnattr_t at;
    char * av[] = { "posix", "--group", NULL };
    posix_spawnattr_init(&at);
    posix_spawnattr_setflags(&at, POSIX_SPAWN_SETPGROUP);
    posix_spawnattr_setpgroup(&at, 0);
    check("groups: posix_spawn's", posix_spawn(&pid, "/posix", NULL, &at, av, environ) == 0
          && getpgid(pid) == pid && status_of(pid) == 0);
  }
}

/* the files of memfd_create in /tmp: n within three seconds */
static int memfds(int n)
{
  int i, k = -1;
  for (i = 0; i < 60 && k != n; i++) {
    DIR * d = opendir("/tmp");
    struct dirent * e;
    if (i) usleep(50000);
    for (k = 0; d && (e = readdir(d)); ) k += !strncmp(e->d_name, ".memfd-", 7);
    if (d) closedir(d);
  }
  return k == n;
}

/* 1 MB of it, mapped or not */
static volatile int * memfd(int * fd, int map)
{
  volatile int * v;
  *fd = memfd_create("px", 0);
  if (*fd < 0 || ftruncate(*fd, 1 << 20) < 0) return NULL;
  if (!map) return (volatile int *)fd;
  v = mmap(NULL, 1 << 20, PROT_READ | PROT_WRITE, MAP_SHARED, *fd, 0);
  if (v == MAP_FAILED) return NULL;
  v[1000] = 1;
  return v;
}

/* however a program ends, its memfds' memory is free again (mynos-wqxt) */
static void memfds_left(void)
{
  int fd, p[2], how;
  static const char * const what[] = {
    "memfd: ended with it open", "memfd: ended with it mapped",
    "memfd: killed with it open", "memfd: killed with it mapped" };
  volatile int * v;
  pid_t pid;
  check("memfd: none left so far", memfds(0));
  for (how = 0; how < 4; how++) {
    pipe(p);
    if ((pid = fork()) == 0) {
      char c = memfd(&fd, how & 1) ? 'y' : 'n';
      write(p[1], &c, 1);
      if (how >= 2) for (;;) sleep(10);
      _exit(0);
    }
    {
      char c = 0;
      int st, there;
      close(p[1]);
      read(p[0], &c, 1);
      close(p[0]);
      there = how < 2 || memfds(1);
      if (how >= 2) kill(pid, SIGKILL);
      check(what[how], waitpid(pid, &st, 0) == pid && c == 'y' && there && memfds(0));
    }
  }
  v = memfd(&fd, 1);
  pipe(p);
  if ((pid = fork()) == 0) {
    char c;
    close(p[1]);
    read(p[0], &c, 1);                  /* (closed by our parent) */
    munmap((void *)v, 1 << 20);
    v = mmap(NULL, 1 << 20, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    _exit(v != MAP_FAILED && v[1000] == 1 ? 6 : 1);
  }
  close(p[0]);
  close(fd);
  munmap((void *)v, 1 << 20);
  close(p[1]);
  check("memfd: closed by the parent, mapped by the child", status_of(pid) == 6 && memfds(0));
}

static void shared(void)
{
  static char z[3 * 4096];
  char * p, * q, b[16];
  int fd, i, ok;
  pid_t pid;
  volatile int * v;

  /* a file's pages, one for all who map it */
  fd = file(F("a"));
  memset(z, 'f', sizeof z);
  write(fd, z, sizeof z);
  p = mmap(NULL, sizeof z, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if ((pid = fork()) == 0) {
    q = mmap(NULL, sizeof z, PROT_READ | PROT_WRITE, MAP_SHARED, open(F("a"), O_RDWR), 0);
    if (q == MAP_FAILED || q[5000] != 'f') _exit(1);
    q[5000] = 'C';
    p[9000] = 'P';                          /* (its parent's mapping, by the fork) */
    _exit(0);
  }
  check("MAP_SHARED: another's mapping, a child's writes seen", p != MAP_FAILED && status_of(pid) == 0
        && p[5000] == 'C' && p[9000] == 'P' && p[0] == 'f');
  p[1] = 'M';
  check("  msync: in the file", msync(p, sizeof z, MS_SYNC) == 0 && pread(fd, b, 2, 0) == 2 && b[1] == 'M'
        && pread(fd, b, 1, 5000) == 1 && b[0] == 'C' && pread(fd, b, 1, 9000) == 1 && b[0] == 'P');
  munmap(p, sizeof z);
  close(fd);
  /* a file made longer while it is mapped, and mapped further: SQLite's */
  fd = file(F("a"));
  write(fd, z, 5000);
  p = mmap(NULL, 4 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  ok = p != MAP_FAILED && p[4999] == 'f' && p[5001] == 0;
  p[4998] = 'L';
  pwrite(fd, "tail", 4, 6000);
  pwrite(fd, "", 1, 4 * 4096 - 1);
  q = mmap(NULL, 2 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 2 * 4096);
  check("MAP_SHARED: a file made longer, its new part mapped", ok && q != MAP_FAILED && (memset(q, 'n', 2 * 4096), q[8191] == 'n'));
  check("  seen in the first mapping, past its old end", p[3 * 4096] == 'n' && !memcmp(p + 6000, "tail", 4));
  check("  and in the file, nothing lost", msync(p, 4 * 4096, MS_SYNC) == 0 && msync(q, 2 * 4096, MS_SYNC) == 0
        && pread(fd, b, 4, 6000) == 4 && !memcmp(b, "tail", 4) && pread(fd, b, 1, 4998) == 1 && b[0] == 'L'
        && pread(fd, b, 1, 4 * 4096 - 1) == 1 && b[0] == 'n');
  munmap(p, 4 * 4096); munmap(q, 2 * 4096);
  close(fd);
  fd = file(F("a"));
  memset(z, 'f', sizeof z);
  write(fd, z, sizeof z);
  pwrite(fd, "M", 1, 1);
  close(fd);
  one_file();
  /* private: a page copied at the first write, the others' as it was */
  fd = open(F("a"), O_RDWR);
  p = mmap(NULL, sizeof z, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
  q = mmap(NULL, sizeof z, PROT_READ, MAP_PRIVATE, fd, 0);
  ok = p[1] == 'M' && q[1] == 'M';
  p[1] = 'x';
  p[8192] = 'y';                            /* (never read before) */
  check("MAP_PRIVATE: read, then written; written at once", ok && p[1] == 'x' && q[1] == 'M' && p[2] == 'f'
        && p[8192] == 'y' && p[8193] == 'f' && q[8192] == 'f'
        && pread(fd, b, 1, 1) == 1 && b[0] == 'M');
  munmap(p, sizeof z); munmap(q, sizeof z);
  /* the file changed and mapped again: as it is now, not as it was kept */
  pwrite(fd, "NEW", 3, 0);
  p = mmap(NULL, sizeof z, PROT_READ, MAP_PRIVATE, fd, 0);
  check("a file written, mapped again: as it is", !memcmp(p, "NEWf", 4));
  munmap(p, sizeof z);
  close(fd);
  remove(F("a"));
  fd = file(F("a"));
  write(fd, "another", 7);
  p = mmap(NULL, 7, PROT_READ, MAP_PRIVATE, fd, 0);
  check("  another file under its name", !memcmp(p, "another", 7));
  munmap(p, 7);
  check("  closed and unmapped: it can be removed", close(fd) == 0 && remove(F("a")) == 0);

  v = mmap(NULL, 5 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  v[0] = 1;                                 /* (there at the fork; v[2048] not) */
  if ((pid = fork()) == 0) {
    v[0]++;
    v[2048] = 77;
    while (v[4096] != 5) usleep(1000);
    if (fork() == 0) { v[3] = 33; _exit(0); }
    waitpid(-1, NULL, 0);
    _exit(3);
  }
  while (v[2048] != 77) usleep(1000);
  v[4096] = 5;
  check("MAP_SHARED | MAP_ANONYMOUS: one for the family", status_of(pid) == 3 && v[0] == 2 && v[3] == 33);
  munmap((void *)v, 5 * 4096);

  shm_unlink("/px-shm");
  fd = shm_open("/px-shm", O_RDWR | O_CREAT | O_EXCL, 0600);
  ftruncate(fd, 8192);
  v = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if ((pid = fork()) == 0) {
    int g = shm_open("/px-shm", O_RDWR, 0);
    volatile int * u = mmap(NULL, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, g, 0);
    u[1500] = 15;
    while (u[1] != 9) usleep(1000);
    _exit(4);
  }
  for (i = 0; i < 3000 && v[1500] != 15; i++) usleep(1000);
  v[1] = 9;
  check("shm_open, by its name in two processes", fd >= 0 && v[1500] == 15 && status_of(pid) == 4
        && shm_unlink("/px-shm") == 0 && shm_open("/px-shm", O_RDWR, 0) == -1 && errno == ENOENT);
  munmap((void *)v, 8192); close(fd);
  fd = memfd_create("px", 0);
  ftruncate(fd, 4096);
  v = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  close(fd);
  if ((pid = fork()) == 0) { v[7] = 70; _exit(0); }
  check("memfd_create, closed, still mapped", status_of(pid) == 0 && v[7] == 70);
  munmap((void *)v, 4096);
}

static volatile sig_atomic_t came, whose, chld;
static void on(int sig) { came = sig; }
static void on_info(int sig, siginfo_t * si, void * uc) { came = sig; whose = si->si_pid; (void)uc; }
static void on_child(int sig) { (void)sig; chld++; }
static volatile int called;
static void on_timer(union sigval v) { called = v.sival_int; }

static int arrived(int sig)               /* within a second */
{
  int i;
  for (i = 0; i < 100 && came != sig; i++) mynos_sleep(10000);
  i = came == sig;
  came = 0;
  return i;
}

/* a handler that sets its timer again */
static volatile int again_n;
static void again(int sig)
{
  struct itimerval it = { { 0, 0 }, { 0, 5000 } };
  if (++again_n < 20) setitimer(ITIMER_REAL, &it, NULL);
}

/* a handler that jumps out of a wait, as a shell's at its prompt */
static sigjmp_buf out_of;
static void jump(int sig) { siglongjmp(out_of, sig); }

static void jumps(void)
{
  struct itimerval it = { { 0, 0 }, { 0, 20000 } };
  struct timespec ts = { 5, 0 };
  struct sigaction a, old;
  static volatile int i, how, n;
  static int p[2];
  static struct pollfd f;
  long long t0 = ms_now();
  memset(&a, 0, sizeof a);
  a.sa_handler = jump;
  sigaction(SIGALRM, &a, &old);
  pipe(p);
  f.fd = p[0]; f.events = POLLIN;
  n = 0;
  for (how = 0; how < 3; how++)
    for (i = 0; i < 10; i++)
      if (sigsetjmp(out_of, 1) == 0) {
        setitimer(ITIMER_REAL, &it, NULL);
        if (how == 0) nanosleep(&ts, NULL);
        else if (how == 1) poll(&f, 1, 5000);
        else pause();
      } else n++;
  check("  a handler that jumps out of nanosleep, poll, pause", n == 30);
  if (n != 30) fprintf(stderr, "posix: (%d of 30)\n", n);
  check("    each soon", ms_now() - t0 < 6000);
  close(p[0]); close(p[1]);
  a.sa_handler = again;
  sigaction(SIGALRM, &a, NULL);
  setitimer(ITIMER_REAL, &it, NULL);
  for (i = 0; i < 100 && again_n < 20; i++) { ts.tv_sec = 0; ts.tv_nsec = 30000000; nanosleep(&ts, NULL); }
  check("  a handler that sets its timer again, 20 times", again_n == 20);
  sigaction(SIGALRM, &old, NULL);
}

/* ---- what a thread does wrong, handled ---- */

static char * page;
static volatile int faults, fault_code;
static void * volatile fault_at;
static sigjmp_buf out;

static void give(int sig, siginfo_t * si, void * u)
{
  faults++;
  fault_code = si->si_code;
  fault_at = si->si_addr;
  mprotect(page, 4096, PROT_READ | PROT_WRITE);
}
static void leave_it(int sig, siginfo_t * si, void * u)
{
  faults++;
  fault_code = si->si_code;
  fault_at = si->si_addr;
  siglongjmp(out, sig);
}
/* the instruction passed over: its length is known (below) */
#if defined(__x86_64__)
#define PASS(u, n) ((ucontext_t *)(u))->uc_mcontext.gregs[REG_RIP] += (n)
#elif defined(__i386__)
#define PASS(u, n) ((ucontext_t *)(u))->uc_mcontext.gregs[REG_EIP] += (n)
#else
#define PASS(u, n) ((ucontext_t *)(u))->uc_mcontext.pc += (n)
#endif
static volatile int pass_by;
/* the segments a handler's context has, and the processor's (Wine tells
   64-bit code by ss, mynos-m3mx.19) */
#if defined(__x86_64__)
#define SEGS(u) (((ucontext_t *)(u))->uc_mcontext.gregs[REG_CSGSFS] & 0xFFFF00000000FFFFull)
#elif defined(__i386__)
#define SEGS(u) ((unsigned long long)((ucontext_t *)(u))->uc_mcontext.gregs[REG_SS] << 48 | \
                 (((ucontext_t *)(u))->uc_mcontext.gregs[REG_CS] & 0xFFFF))
#endif
#if defined(__x86_64__) || defined(__i386__)
static volatile unsigned long long segs_got;
static unsigned long long segs_now(void)
{
  unsigned short cs, ss;
  __asm__ ("movw %%cs, %0\n movw %%ss, %1" : "=r"(cs), "=r"(ss));
  return (unsigned long long)ss << 48 | cs;
}
static void segs(int sig, siginfo_t * si, void * u) { (void)sig; (void)si; segs_got = SEGS(u); }
static void pass(int sig, siginfo_t * si, void * u) { faults++; fault_code = si->si_code; segs_got = SEGS(u); PASS(u, pass_by); }
#else
static void pass(int sig, siginfo_t * si, void * u) { faults++; fault_code = si->si_code; PASS(u, pass_by); }
#endif

static void on_fault(int sig, void (*f)(int, siginfo_t *, void *), int flags)
{
  struct sigaction a;
  memset(&a, 0, sizeof a);
  if (f) { a.sa_sigaction = f; a.sa_flags = SA_SIGINFO | flags; }
  sigaction(sig, &a, NULL);
}

/* every register the same after a fault: r[] written, a fault, read back */
static int registers(void)
{
#if defined(__x86_64__)
  uint64_t in[14], got[14], x[4] = { 1, 2, 3, 4 }, y[4] = { 0 };
  int i;
  for (i = 0; i < 14; i++) in[i] = 0x0123456789ABCDEFull * (i + 3);
  mprotect(page, 4096, PROT_NONE);
  {
  void * a = in, * c = got, * d = x, * S = y, * D = page;
  __asm__ volatile (
    "pushq %%rbp\n pushq %1\n pushq %3\n"
    "movups (%2), %%xmm3\n movups 16(%2), %%xmm14\n"
    "movq %4, %%rbp\n movq %0, %%rax\n"
    "movq 0(%%rax), %%rbx\n movq 8(%%rax), %%rcx\n movq 16(%%rax), %%rdx\n movq 24(%%rax), %%rsi\n"
    "movq 40(%%rax), %%r8\n movq 48(%%rax), %%r9\n movq 56(%%rax), %%r10\n movq 64(%%rax), %%r11\n"
    "movq 72(%%rax), %%r12\n movq 80(%%rax), %%r13\n movq 88(%%rax), %%r14\n movq 96(%%rax), %%r15\n"
    "movq 32(%%rax), %%rdi\n movq 104(%%rax), %%rax\n"
    "stc\n movb $7, (%%rbp)\n jnc 1f\n"       /* the fault; the flags too */
    "pushq %%rax\n movq 16(%%rsp), %%rax\n"
    "movq %%rbx, 0(%%rax)\n movq %%rcx, 8(%%rax)\n movq %%rdx, 16(%%rax)\n movq %%rsi, 24(%%rax)\n"
    "movq %%rdi, 32(%%rax)\n movq %%r8, 40(%%rax)\n movq %%r9, 48(%%rax)\n movq %%r10, 56(%%rax)\n"
    "movq %%r11, 64(%%rax)\n movq %%r12, 72(%%rax)\n movq %%r13, 80(%%rax)\n movq %%r14, 88(%%rax)\n"
    "movq %%r15, 96(%%rax)\n popq %%rbx\n movq %%rbx, 104(%%rax)\n"
    "1: popq %%rax\n movups %%xmm3, (%%rax)\n movups %%xmm14, 16(%%rax)\n popq %%rax\n popq %%rbp\n"
    : "+a"(a), "+c"(c), "+d"(d), "+S"(S), "+D"(D) :
    : "rbx", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15", "xmm3", "xmm14", "memory", "cc");
  }
  return !memcmp(in, got, sizeof in) && !memcmp(x, y, sizeof x);
#elif defined(__aarch64__)
  uint64_t in[26], got[26], x[4] = { 1, 2, 3, 4 }, y[4] = { 0 };
  int i;
  for (i = 0; i < 26; i++) in[i] = 0x0123456789ABCDEFull * (i + 3), got[i] = 0;
  mprotect(page, 4096, PROT_NONE);
  {
    register uint64_t * a __asm__("x0") = in, * b __asm__("x1") = got, * c __asm__("x2") = x, * d __asm__("x3") = y;
    register char * p __asm__("x4") = page;
    __asm__ volatile (
      "stp x29, x30, [sp, #-32]!\n str x18, [sp, #16]\n"
      "ldp q3, q17, [x2]\n"
      "ldp x5, x6, [x0]\n ldp x7, x8, [x0, #16]\n ldp x9, x10, [x0, #32]\n ldp x11, x12, [x0, #48]\n"
      "ldp x13, x14, [x0, #64]\n ldp x15, x16, [x0, #80]\n ldp x17, x18, [x0, #96]\n ldp x19, x20, [x0, #112]\n"
      "ldp x21, x22, [x0, #128]\n ldp x23, x24, [x0, #144]\n ldp x25, x26, [x0, #160]\n ldp x27, x28, [x0, #176]\n"
      "ldp x29, x30, [x0, #192]\n"
      "cmp x0, x0\n strb w0, [x4]\n b.ne 1f\n"
      "stp x5, x6, [x1]\n stp x7, x8, [x1, #16]\n stp x9, x10, [x1, #32]\n stp x11, x12, [x1, #48]\n"
      "stp x13, x14, [x1, #64]\n stp x15, x16, [x1, #80]\n stp x17, x18, [x1, #96]\n stp x19, x20, [x1, #112]\n"
      "stp x21, x22, [x1, #128]\n stp x23, x24, [x1, #144]\n stp x25, x26, [x1, #160]\n stp x27, x28, [x1, #176]\n"
      "stp x29, x30, [x1, #192]\n"
      "1: stp q3, q17, [x3]\n ldr x18, [sp, #16]\n ldp x29, x30, [sp], #32\n"
      : "+r"(a), "+r"(b), "+r"(c), "+r"(d), "+r"(p) :
      : "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x19", "x20",
        "x21", "x22", "x23", "x24", "x25", "x26", "x27", "x28", "v3", "v17", "memory", "cc");
  }
  return !memcmp(in, got, sizeof in) && !memcmp(x, y, sizeof x);
#else
  static uint32_t in[7], got[7];
  static double half[2] = { 0.5, 0 };         /* there, and back */
  int i;
  for (i = 0; i < 7; i++) in[i] = 0x01234567u * (i + 3), got[i] = 0;
  in[6] = (uint32_t)page;
  half[1] = 0;
  mprotect(page, 4096, PROT_NONE);
  __asm__ volatile (
    "pushal\n pushl %%ecx\n fldl (%%edx)\n"
    "movl 0(%%eax), %%ebx\n movl 4(%%eax), %%ecx\n movl 8(%%eax), %%edx\n movl 12(%%eax), %%esi\n"
    "movl 16(%%eax), %%edi\n movl 24(%%eax), %%ebp\n movl 20(%%eax), %%eax\n"
    "stc\n movb $7, (%%ebp)\n jnc 1f\n"
    "pushl %%eax\n movl 4(%%esp), %%eax\n"
    "movl %%ebx, 0(%%eax)\n movl %%ecx, 4(%%eax)\n movl %%edx, 8(%%eax)\n movl %%esi, 12(%%eax)\n"
    "movl %%edi, 16(%%eax)\n movl %%ebp, 24(%%eax)\n popl %%ebx\n movl %%ebx, 20(%%eax)\n"
    "1: popl %%eax\n popal\n fstpl 8(%%edx)\n"
    : : "a"(in), "c"(got), "d"(half) : "memory", "cc");
  return !memcmp(in, got, sizeof in) && half[1] == 0.5;
#endif
}

static volatile int depth;
static char * volatile nowhere = (char *)8;
static __attribute__((noinline)) int deeper(int n)
{
  volatile char room[1024];
  room[n & 1023] = (char)n;
  depth = n;
  return deeper(n + 1) + room[n & 511];
}

static __thread sigjmp_buf * own_out;
static void * thread_faults(void * arg)
{
  sigjmp_buf j;
  long * ok = arg;
  volatile int i;
  own_out = &j;
  for (i = 0; i < 200; i++) if (sigsetjmp(j, 1) == 0) *(volatile char *)(nowhere + 8 * i) = 1; else ++*ok;
  return NULL;
}
static void own(int sig, siginfo_t * si, void * u) { siglongjmp(*own_out, 1); }

static void again_wrong(int sig, siginfo_t * si, void * u) { *(volatile char *)nowhere = 1; }
static void unhandled(int sig) { _exit(9); }

static int child_ends(int kind)
{
  int st;
  pid_t pid;
  fflush(stdout);
  if ((pid = fork()) == 0) {
    if (kind == 0) on_fault(SIGSEGV, NULL, 0);
    if (kind == 1) on_fault(SIGSEGV, again_wrong, 0);
    if (kind == 2) signal(SIGSEGV, SIG_IGN);
    if (kind == 3) {
      sigset_t s;
      sigemptyset(&s); sigaddset(&s, SIGSEGV);
      signal(SIGSEGV, unhandled);
      sigprocmask(SIG_BLOCK, &s, NULL);
    }
    if (kind == 4) signal(SIGSEGV, unhandled);
    *(volatile char *)nowhere = 1;
    _exit(1);
  }
  waitpid(pid, &st, 0);
  return WIFSIGNALED(st) ? 100 + WTERMSIG(st) : WEXITSTATUS(st);
}

static void wrong(void)
{
  static char other[65536];
  stack_t s, was;
  pthread_t t[4];
  long ok[4] = { 0 };
  volatile int i;
  page = mmap(NULL, 8192, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  on_fault(SIGSEGV, give, 0);
  *(volatile char *)(page + 5) = 'x';
  if (fault_code != SEGV_ACCERR || fault_at != page + 5)
    printf("posix: faults: code %d at %p, not at %p\n", fault_code, fault_at, page + 5);
  check("faults: a page given at its use, the write goes on", faults == 1 && page[5] == 'x'
        && fault_at == page + 5 && fault_code == SEGV_ACCERR);
  check("  every register as it was", registers() && faults == 2);
  for (i = 0; i < 1000; i++) { mprotect(page, 4096, PROT_READ); *(volatile char *)(page + i) = 1; }
  check("  a thousand, on a page read only", faults == 1002);
  on_fault(SIGSEGV, leave_it, 0);
  for (faults = i = 0; i < 100; i++) if (sigsetjmp(out, 1) == 0) *(volatile char *)64 = 1;
  check("  a handler that jumps out, 100 times", faults == 100 && fault_at == (void *)64 && fault_code == SEGV_MAPERR);
  {
    sigset_t m;
    sigprocmask(SIG_BLOCK, NULL, &m);
    check("  and the mask is back", !sigismember(&m, SIGSEGV));
  }
  if (sigsetjmp(out, 1) == 0) ((void (*)(void))16)();
  check("  a jump to nothing", faults == 101 && fault_at == (void *)16);
  faults = 0;
#if defined(__x86_64__) || defined(__i386__)
  pass_by = 2;
  on_fault(SIGILL, pass, 0);
  __asm__ volatile ("ud2");
  check("  SIGILL, the instruction passed over", faults == 1);
  if (segs_got != segs_now()) printf("posix: the context's segments %llx, not %llx\n", segs_got, segs_now());
  check("  its context's cs and ss, the processor's", segs_got == segs_now());
  segs_got = 0;
  on_fault(SIGUSR2, segs, 0);
  kill(getpid(), SIGUSR2);
  check("  a signal sent to the process: cs and ss too", segs_got == segs_now());
  on_fault(SIGUSR2, NULL, 0);
  on_fault(SIGTRAP, pass, 0);
  pass_by = 0;
  __asm__ volatile ("int3");
  check("  SIGTRAP: int3", faults == 2);
  on_fault(SIGFPE, pass, 0);
  pass_by = 2;
  __asm__ volatile ("xorl %%ecx, %%ecx\n movl $1, %%eax\n cltd\n .byte 0xF7, 0xF9" : : : "eax", "ecx", "edx");
  check("  SIGFPE: a division by zero", faults == 3 && fault_code == FPE_INTDIV);
#else
  pass_by = 4;
  on_fault(SIGILL, pass, 0);
  __asm__ volatile (".inst 0");
  check("  SIGILL, the instruction passed over", faults == 1);
  on_fault(SIGTRAP, pass, 0);
  __asm__ volatile ("brk #1");
  check("  SIGTRAP: brk", faults == 2);
#endif
  s.ss_sp = other; s.ss_size = sizeof other; s.ss_flags = 0;
  check("  sigaltstack", sigaltstack(&s, &was) == 0 && (was.ss_flags & SS_DISABLE)
        && sigaltstack(NULL, &was) == 0 && was.ss_sp == other && was.ss_flags == 0);
  was = s; was.ss_sp = (void *)16;
  check("  one that is not ours: EFAULT, the one before kept", sigaltstack(&was, NULL) == -1 && errno == EFAULT
        && sigaltstack(NULL, &was) == 0 && was.ss_sp == other);
  on_fault(SIGSEGV, leave_it, SA_ONSTACK);
  for (faults = i = 0; i < 3; i++) if (sigsetjmp(out, 1) == 0) deeper(0);
  check("  the stack's overflow, handled on another, 3 times", faults == 3 && depth > 1000);
  s.ss_flags = SS_DISABLE;
  sigaltstack(&s, NULL);
  on_fault(SIGSEGV, own, 0);
  for (i = 0; i < 4; i++) pthread_create(&t[i], NULL, thread_faults, &ok[i]);
  for (i = 0; i < 4; i++) pthread_join(t[i], NULL);
  check("  four threads at once, 200 each", ok[0] == 200 && ok[1] == 200 && ok[2] == 200 && ok[3] == 200);
  check("  no handler: the program ends", child_ends(0) == 100 + SIGSEGV);
  check("  a fault in the handler: it ends", child_ends(1) == 100 + SIGSEGV);
  check("  ignored, blocked: it ends", child_ends(2) == 100 + SIGSEGV && child_ends(3) == 100 + SIGSEGV);
  check("  a fork's child has the handler", child_ends(4) == 9);
  on_fault(SIGSEGV, NULL, 0); on_fault(SIGILL, NULL, 0); on_fault(SIGTRAP, NULL, 0); on_fault(SIGFPE, NULL, 0);
  munmap(page, 8192);
}

/* ppoll, pselect and epoll_pwait wait with the mask they are given: one
   blocked but there ends the wait, waiting already or come later (GNU
   make's SIGCHLD: make -j waited for ever, mynos-7wqy.49) */
static int masked_wait(int how, int fd, int ep, const sigset_t * mask)
{
  struct timespec ts = { 3, 0 };
  struct pollfd f = { fd, POLLIN, 0 };
  struct epoll_event e;
  fd_set r;
  FD_ZERO(&r); FD_SET(fd, &r);
  return how == 0 ? ppoll(&f, 1, &ts, mask) : how == 1 ? pselect(fd + 1, &r, NULL, NULL, &ts, mask)
       : epoll_pwait(ep, &e, 1, 3000, mask);
}

static void masked_waits(void)
{
  static const char * names[] = { "ppoll", "pselect", "epoll_pwait" };
  struct sigaction a, was_chld, was_usr;
  struct epoll_event e = { EPOLLIN, { 0 } };
  sigset_t set, was, now, none;
  int p[2], ep = epoll_create1(0), how, r, st;
  char what[80], b[1];
  long t0;
  pid_t pid;
  memset(&a, 0, sizeof a);
  a.sa_handler = on_child; sigaction(SIGCHLD, &a, &was_chld);
  a.sa_sigaction = on_info; a.sa_flags = SA_SIGINFO; sigaction(SIGUSR1, &a, &was_usr);
  sigemptyset(&none); sigemptyset(&set); sigaddset(&set, SIGCHLD); sigaddset(&set, SIGUSR1);
  sigprocmask(SIG_BLOCK, &set, &was);
  if (pipe(p) < 0 || epoll_ctl(ep, EPOLL_CTL_ADD, p[0], &e) < 0) { check("masked waits: a pipe", 0); return; }
  for (how = 0; how < 3; how++) {
    came = 0; raise(SIGUSR1); t0 = ms_now();
    r = came == 0 ? masked_wait(how, p[0], ep, &none) : 9;
    snprintf(what, sizeof what, "%s: a blocked signal that waits ends it", names[how]);
    check(what, r == -1 && errno == EINTR && came == SIGUSR1 && ms_now() - t0 < 1000);
    chld = 0; t0 = ms_now();
    if ((pid = fork()) == 0) { mynos_sleep(200000); _exit(0); }
    r = masked_wait(how, p[0], ep, &none);
    snprintf(what, sizeof what, "  %s: a child's end, blocked but there", names[how]);
    check(what, r == -1 && errno == EINTR && chld == 1 && ms_now() - t0 < 2000);
    waitpid(pid, &st, 0);
    sigprocmask(SIG_SETMASK, NULL, &now);
    snprintf(what, sizeof what, "  %s: the mask back after it, and ready is ready", names[how]);
    r = sigismember(&now, SIGCHLD) && sigismember(&now, SIGUSR1) && write(p[1], "x", 1) == 1;
    check(what, r && masked_wait(how, p[0], ep, &none) == 1 && read(p[0], b, 1) == 1);
  }
  close(p[0]); close(p[1]); close(ep);
  sigprocmask(SIG_SETMASK, &was, NULL);
  sigaction(SIGCHLD, &was_chld, NULL); sigaction(SIGUSR1, &was_usr, NULL);
}

static void signals(void)
{
  struct sigaction a, old;
  struct itimerval it = { { 0, 0 }, { 0, 100000 } };
  struct timespec ts = { 5, 0 }, left;
  struct sigevent ev;
  struct itimerspec is = { { 0, 0 }, { 0, 50000000 } };
  struct signalfd_siginfo si;
  struct pollfd f;
  sigset_t set, was;
  timer_t t;
  int p[2], st, sig, fd, n;
  char b[8];
  long t0;
  pid_t pid;

  memset(&a, 0, sizeof a);
  a.sa_sigaction = on_info; a.sa_flags = SA_SIGINFO;
  check("signals: sigaction", sigaction(SIGUSR1, &a, NULL) == 0 && sigaction(SIGUSR1, NULL, &old) == 0
        && old.sa_sigaction == on_info && sigaction(SIGKILL, &a, NULL) == -1 && errno == EINVAL);
  came = 0;
  check("  raise: the handler has run when it returns", raise(SIGUSR1) == 0 && came == SIGUSR1);
  came = 0;
  if ((pid = fork()) == 0) _exit(kill(getppid(), SIGUSR1) == 0 ? 0 : 1);
  check("  from another process, which one", arrived(SIGUSR1) && whose == pid && status_of(pid) == 0);
  check("  signal gives the old one", signal(SIGUSR2, on) == SIG_DFL && signal(SIGUSR2, on) == on);
  check("  kill 0: alive, or ESRCH", kill(getpid(), 0) == 0 && kill(pid, 0) == -1 && errno == ESRCH);

  /* to a child: the default, a handler, ignored */
  if ((pid = fork()) == 0) { signal(SIGUSR2, SIG_DFL); for (;;) pause(); }
  usleep(100000);
  kill(pid, SIGWINCH);
  check("  a child without a handler: ended by it", kill(pid, SIGUSR2) == 0
        && waitpid(pid, &st, 0) == pid && WIFSIGNALED(st) && WTERMSIG(st) == SIGUSR2);
  pipe(p);
  if ((pid = fork()) == 0) {
    signal(SIGTERM, on); signal(SIGHUP, SIG_IGN);
    write(p[1], "r", 1);
    came = 0;
    while (came != SIGTERM) pause();
    write(p[1], "t", 1);
    _exit(6);
  }
  read(p[0], b, 1);
  kill(pid, SIGHUP);
  usleep(50000);
  kill(pid, SIGTERM);
  check("  one that handles SIGTERM, ignores SIGHUP: its own end", read(p[0], b, 1) == 1 && *b == 't'
        && status_of(pid) == 6);
  if ((pid = fork()) == 0) { signal(SIGTERM, on); for (;;) pause(); }
  usleep(100000);
  check("  SIGKILL is never handled", kill(pid, SIGKILL) == 0 && waitpid(pid, &st, 0) == pid
        && WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL);
  if ((pid = fork()) == 0) { for (;;) usleep(10000); }
  usleep(50000);
  check("  SIGSTOP, SIGCONT", kill(pid, SIGSTOP) == 0 && waitpid(pid, &st, WUNTRACED) == pid && WIFSTOPPED(st)
        && kill(pid, SIGCONT) == 0 && kill(pid, SIGTERM) == 0 && waitpid(pid, &st, 0) == pid
        && WIFSIGNALED(st) && WTERMSIG(st) == SIGTERM);
  signal(SIGCHLD, on_child);
  chld = 0;
  if ((pid = fork()) == 0) _exit(0);
  for (n = 0; n < 100 && !chld; n++) mynos_sleep(10000);
  check("  SIGCHLD", chld == 1 && status_of(pid) == 0);
  signal(SIGCHLD, SIG_DFL);

  /* blocked, waited for */
  sigemptyset(&set); sigaddset(&set, SIGUSR1); sigaddset(&set, SIGTERM);
  sigprocmask(SIG_BLOCK, &set, &was);
  came = 0;
  raise(SIGUSR1);
  kill(getpid(), SIGTERM);                  /* (no handler: it would end us) */
  check("  blocked: held", came == 0 && sigpending(&old.sa_mask) == 0
        && sigismember(&old.sa_mask, SIGUSR1) == 1 && sigismember(&old.sa_mask, SIGTERM) == 1);
  sigemptyset(&set); sigaddset(&set, SIGTERM);
  check("  sigwait takes one", sigwait(&set, &sig) == 0 && sig == SIGTERM);
  ts.tv_sec = 0; ts.tv_nsec = 50000000;
  check("  sigtimedwait: none, EAGAIN", sigtimedwait(&set, NULL, &ts) == -1 && errno == EAGAIN);
  sigprocmask(SIG_SETMASK, &was, NULL);
  check("  unblocked: the other's handler", came == SIGUSR1);
  sigprocmask(SIG_BLOCK, &set, NULL);
  fd = signalfd(-1, &set, SFD_NONBLOCK);
  f.fd = fd; f.events = POLLIN;
  check("  signalfd: nothing", fd >= 0 && poll(&f, 1, 0) == 0 && read(fd, &si, sizeof si) == -1 && errno == EAGAIN);
  if ((pid = fork()) == 0) { usleep(100000); _exit(kill(getppid(), SIGTERM) != 0); }
  check("  poll waits for one, read tells it", poll(&f, 1, 3000) == 1 && read(fd, &si, sizeof si) == sizeof si
        && si.ssi_signo == SIGTERM && si.ssi_pid == (uint32_t)pid && status_of(pid) == 0);
  close(fd);
  sigprocmask(SIG_SETMASK, &was, NULL);

  /* waits that a handler ends; timers */
  signal(SIGALRM, on);
  came = 0;
  t0 = ms_now();
  setitimer(ITIMER_REAL, &it, NULL);
  ts.tv_sec = 5; ts.tv_nsec = 0;
  check("  setitimer; nanosleep ends: EINTR", nanosleep(&ts, &left) == -1 && errno == EINTR && came == SIGALRM
        && left.tv_sec == 4 && ms_now() - t0 >= 99 && ms_now() - t0 < 1500);
  setitimer(ITIMER_REAL, &it, NULL);
  pipe(p);
  f.fd = p[0];
  check("  poll: EINTR", poll(&f, 1, 5000) == -1 && errno == EINTR);
  close(p[0]); close(p[1]);
  jumps();
  check("  alarm: what was left", alarm(10) == 0 && alarm(0) == 10);
  memset(&ev, 0, sizeof ev);
  ev.sigev_notify = SIGEV_THREAD; ev.sigev_notify_function = on_timer; ev.sigev_value.sival_int = 77;
  check("  timer_create, SIGEV_THREAD", timer_create(CLOCK_MONOTONIC, &ev, &t) == 0
        && timer_settime(t, 0, &is, NULL) == 0);
  for (n = 0; n < 100 && !called; n++) mynos_sleep(10000);
  check("  its function called", called == 77 && timer_delete(t) == 0);
  signal(SIGALRM, SIG_DFL); signal(SIGUSR1, SIG_DFL); signal(SIGUSR2, SIG_DFL);
}

/* a handler's mask, the handler in the signal thread (a signal from
   another process, the main thread busy, not waiting): its signal held
   while it runs, the main thread's mask not touched (mynos-7wqy.34) */
static volatile sig_atomic_t inside, most, slow_runs;
static void on_slow(int sig)
{
  (void)sig;
  if (++inside > most) most = inside;
  mynos_sleep(50000);
  slow_runs++;
  inside--;
}

/* until *v is n, the main thread busy (no wait in which a handler would be
   offered to it); whether it came in 3 s */
static int spin_for(volatile sig_atomic_t * v, int n)
{
  long end = ms_now() + 3000;
  while (*v != n && ms_now() < end) ;
  return *v == n;
}

static void send_later(int sig, int ms, int times)
{
  if (fork() == 0) {
    int i;
    for (i = 0; i < times; i++) { usleep(ms * 1000); kill(getppid(), sig); }
    _exit(0);
  }
}

static void handler_masks(void)
{
  struct sigaction a;
  sigset_t chld, usr2, old, now;
  int st;

  memset(&a, 0, sizeof a);
  a.sa_handler = on_slow;
  sigaction(SIGUSR1, &a, NULL);
  signal(SIGUSR2, on);
  sigemptyset(&chld); sigaddset(&chld, SIGCHLD);
  sigemptyset(&usr2); sigaddset(&usr2, SIGUSR2);
  inside = most = slow_runs = 0;

  /* the main thread saves and puts back its mask while the handler runs */
  send_later(SIGUSR1, 50, 1);
  spin_for(&inside, 1);
  sigprocmask(SIG_BLOCK, &chld, &old);
  spin_for(&inside, 0);
  sigprocmask(SIG_SETMASK, &old, NULL);
  sigprocmask(SIG_SETMASK, NULL, &now);
  while (waitpid(-1, &st, WNOHANG) > 0) ;
  check("signals: a handler in the signal thread ran", slow_runs == 1);
  check("  the main thread's mask had not its signal", sigismember(&old, SIGUSR1) == 0
        && sigismember(&now, SIGUSR1) == 0);
  send_later(SIGUSR1, 20, 1);
  check("  and it comes again after", spin_for(&slow_runs, 2));
  while (waitpid(-1, &st, 0) > 0) ;

  /* a block the main thread makes meanwhile stays */
  send_later(SIGUSR1, 50, 1);
  spin_for(&inside, 1);
  sigprocmask(SIG_BLOCK, &usr2, NULL);
  spin_for(&inside, 0);
  sigprocmask(SIG_SETMASK, NULL, &now);
  check("  a block made meanwhile stays", sigismember(&now, SIGUSR2) == 1);
  sigprocmask(SIG_UNBLOCK, &usr2, NULL);
  while (waitpid(-1, &st, 0) > 0) ;

  /* a second one while it runs: held, run after it, never inside it */
  slow_runs = most = 0;
  send_later(SIGUSR1, 30, 2);
  check("  a second one meanwhile: after it, not inside", spin_for(&slow_runs, 2) && most == 1);
  while (waitpid(-1, &st, 0) > 0) ;

  /* two handlers at once: the signal thread's, one in the main thread */
  slow_runs = 0;
  send_later(SIGUSR1, 50, 1);
  spin_for(&inside, 1);
  came = 0;
  raise(SIGUSR2);
  spin_for(&inside, 0);
  sigprocmask(SIG_SETMASK, NULL, &now);
  check("  two at once, in two threads: none left blocked", came == SIGUSR2
        && sigismember(&now, SIGUSR1) == 0 && sigismember(&now, SIGUSR2) == 0);
  send_later(SIGUSR1, 20, 1);
  came = 0;
  check("  both come again", spin_for(&slow_runs, 2) && raise(SIGUSR2) == 0 && came == SIGUSR2);
  while (waitpid(-1, &st, 0) > 0) ;
  signal(SIGUSR1, SIG_DFL); signal(SIGUSR2, SIG_DFL);
}

/* a process that stops itself (mynos-7wqy.42): raise(SIGSTOP), SIGTSTP by
   default, with a second thread at work, and 200 times against a parent
   that sends SIGCONT all the while */
static volatile long * spun_shared;
static void * spin_shared(void * x)
{
  (void)x;
  for (;;) (*spun_shared)++;
  return NULL;
}

static int stopped_by(pid_t pid, int sig)
{
  int st;
  return waitpid(pid, &st, WUNTRACED) == pid && WIFSTOPPED(st) && WSTOPSIG(st) == sig;
}

static void self_stops(void)
{
  pthread_t t;
  pid_t pid;
  long a, b, end;
  int st, i;

  if ((pid = fork()) == 0) { raise(SIGSTOP); _exit(7); }
  check("signals: raise(SIGSTOP): stopped, the parent sees it", stopped_by(pid, SIGSTOP));
  check("  SIGCONT: it goes on, raise answered 0", kill(pid, SIGCONT) == 0 && status_of(pid) == 7);
  if ((pid = fork()) == 0) { signal(SIGTSTP, SIG_DFL); _exit(raise(SIGTSTP) == 0 ? 8 : 9); }
  check("  SIGTSTP by default, the same", stopped_by(pid, SIGTSTP) && kill(pid, SIGCONT) == 0
        && status_of(pid) == 8);

  spun_shared = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  *spun_shared = 0;
  if ((pid = fork()) == 0) {
    pthread_create(&t, NULL, spin_shared, NULL);
    while (*spun_shared < 1000) ;
    raise(SIGSTOP);
    /* (not before the other thread has had its turn: mynos-vgq4) */
    b = *spun_shared;
    for (end = ms_now() + 2000; *spun_shared == b && ms_now() < end; ) ;
    _exit(*spun_shared != b ? 10 : 13);
  }
  i = stopped_by(pid, SIGSTOP);
  a = *spun_shared; usleep(100000); b = *spun_shared;
  check("  with a second thread at work: it stops too", i && a == b && a >= 1000);
  kill(pid, SIGCONT);
  check("  and goes on after SIGCONT", status_of(pid) == 10 && *spun_shared > b);
  munmap((void *)spun_shared, 4096);

  if ((pid = fork()) == 0) { for (i = 0; i < 200; i++) raise(SIGSTOP); _exit(11); }
  end = ms_now() + 20000;
  while (waitpid(pid, &st, WNOHANG) == 0 && ms_now() < end) kill(pid, SIGCONT);
  if (ms_now() >= end) { kill(pid, SIGKILL); waitpid(pid, &st, 0); st = -1; }
  check("  200 times, SIGCONT sent all the while: none lost", st >= 0 && WIFEXITED(st)
        && WEXITSTATUS(st) == 11);
  if ((pid = fork()) == 0) { raise(SIGSTOP); _exit(12); }
  check("  SIGKILL while it is stopped ends it", stopped_by(pid, SIGSTOP) && kill(pid, SIGKILL) == 0
        && waitpid(pid, &st, 0) == pid && WIFSIGNALED(st) && WTERMSIG(st) == SIGKILL);
}

/* this program started again, as a small one of another's: argv[1] says */
/* what execve (execs, below) made of a child: 7, all as it was to be */
static void * spin(void * arg) { for (;;) ; return arg; }
static void * nap(void * arg) { for (;;) sleep(1); return arg; }
static void * reader(void * arg) { char c; read(*(int *)arg, &c, 1); return arg; }

/* a program on a pseudo-terminal (ptys, below) */
static int on_a_tty(const char * what, char ** argv)
{
  struct winsize w;
  char b[128];
  ssize_t n;
  int i;
  if (!strcmp(what, "")) {              /* what it sees, then a line read */
    if (ioctl(0, TIOCGWINSZ, &w) < 0) return 2;
    printf("%d%d%d %s %dx%d\n", isatty(0), isatty(1), isatty(2), ttyname(0), w.ws_col, w.ws_row);
    if (!fgets(b, sizeof b, stdin)) return 3;
    printf("read %s", b);
    return 7;
  }
  if (!strcmp(what, "wait")) { write(1, "ready", 5); n = read(0, b, 1); return n == 0 ? 7 : 4; }
  if (!strcmp(what, "nowait")) {        /* O_NONBLOCK: a program's keys, as editors look for them */
    struct termios t;
    int tty = open("/dev/tty", O_RDWR);
    tcgetattr(0, &t); cfmakeraw(&t); tcsetattr(0, TCSANOW, &t);
    if (fcntl(0, F_GETFL) & O_NONBLOCK) return 2;
    if (fcntl(tty, F_SETFL, O_NONBLOCK) < 0 || !(fcntl(0, F_GETFL) & O_NONBLOCK)) return 3;
    if (read(0, b, 1) != -1 || errno != EAGAIN) return 4;
    write(1, "ready", 5);
    for (i = 0; (n = read(0, b, 1)) == -1 && errno == EAGAIN && i < 500; i++) usleep(10000);
    if (n != 1 || b[0] != 'k') return 5;
    if ((i = fork()) == 0) { execl("/posix", "posix", "--x-ttywaits", (char *)NULL); _exit(1); }
    { int st; if (waitpid(i, &st, 0) != i || !WIFEXITED(st) || WEXITSTATUS(st) != 7) return 6; }
    if (fcntl(0, F_SETFL, 0) < 0 || (fcntl(0, F_GETFL) & O_NONBLOCK)) return 8;
    write(1, "again", 5);
    return read(0, b, 1) == 1 && b[0] == 'l' ? 7 : 9;   /* (waits) */
  }
  if (!strcmp(what, "waits")) return fcntl(0, F_GETFL) & O_NONBLOCK ? 1 : 7;
  if (!strcmp(what, "much")) { memset(b, 'y', 100); for (i = 0; i < 3000; i++) if (write(1, b, 100) != 100) return 5; return 7; }
  if (!strcmp(what, "opens")) {         /* another's, by its path */
    i = open(argv[2], O_RDWR);
    return i >= 0 && isatty(i) && write(i, "by its path", 11) == 11 ? 7 : 6;
  }
  return 1;
}

static int became(char ** argv)
{
  const char * what = argv[1] + 4;
  char b[64], * av[5] = { "posix", argv[1], b, argv[2], NULL };
  int n[5], i, st, fd[2];
  struct sigaction sa;
  pthread_t t;
  for (i = 0; i < 5; i++) n[i] = -1;
  for (i = 0; i < 5 && argv[i + 2]; i++) n[i] = atoi(argv[i + 2]);
  if (!strcmp(what, "is"))
    return getpid() == n[0] && getenv("HERE") && !strcmp(getenv("HERE"), "yes") && !getenv("PATH") && !argv[3] &&
      mynos_execs(getpid()) == 1 && mynos_execs(1) == 0 && mynos_execs(0x3ffffff0) < 0 ? 7 : 1;
  if (!strcmp(what, "console"))         /* the console its parent's, unsaid by who started it */
    return getenv("HERE") && getenv("MYNOS_CONSOLE") && !strcmp(getenv("MYNOS_CONSOLE"), "console") ? 7 : 1;
  if (!strcmp(what, "has")) {           /* a file and a dup of it; not one; a pipe's end */
    if (write(n[0], "two ", 4) != 4 || close(n[0]) < 0) return 2;
    if (write(n[1], "three", 5) != 5) return 3;
    if (fcntl(n[2], F_GETFD) != -1 || errno != EBADF) return 4;
    if (fcntl(n[3], F_GETFD) != 0 || write(n[3], "hi", 2) != 2) return 5;
    return (fcntl(n[4], F_GETFL) & O_NONBLOCK) && read(n[4], b, 1) == -1 && errno == EAGAIN ? 7 : 6;
  }
  /* a secret of llmd's, as whoever we are (init.ml): there is none, or not for us */
  if (!strcmp(what, "secret")) return open("/etc/secrets/llm.env", O_RDONLY) >= 0 ? 6 : errno == ENOENT ? 7 : errno == EACCES ? 8 : 9;
  if (!strcmp(what, "steal")) { execl("/posix", "llmd", "--x-secret", (char *)NULL); return 5; }
  if (!strncmp(what, "tty", 3)) return on_a_tty(what + 3, argv);
  if (!strcmp(what, "stays")) { usleep(1000 * n[0]); return 7; }
  if (!strcmp(what, "waits")) return waitpid(n[0], &st, 0) == n[0] && WIFEXITED(st) && WEXITSTATUS(st) == 9
    && waitpid(-1, &st, 0) == -1 && errno == ECHILD ? 7 : 1;
  if (!strcmp(what, "signals")) {
    if (sigaction(SIGTERM, NULL, &sa) < 0 || sa.sa_handler != SIG_IGN) return 2;
    if (sigaction(SIGUSR1, NULL, &sa) < 0 || sa.sa_handler != SIG_DFL) return 3;
    kill(getpid(), SIGTERM);
    return 7;
  }
  if (!strcmp(what, "bare"))
    return argv[2] && !strcmp(argv[2], "one") && argv[3] && !strcmp(argv[3], "two")
      && argv[4] && !strcmp(argv[4], "arg") && !argv[5] ? 7 : 1;
  if (!strcmp(what, "script")) return argv[2] && argv[3] && !argv[4] && strstr(argv[2], "px-s") && !strcmp(argv[3], "arg") ? 7 : 1;
  if (!strcmp(what, "pair")) return write(n[0], "over", 4) == 4 && read(n[0], b, 9) == 4 && !memcmp(b, "back", 4) ? 7 : 1;
  if (!strcmp(what, "again")) {         /* itself, n times, with threads at work */
    if (n[1] >= 0 && getpid() != n[1]) return 2;
    if (n[0] == 0) return 7;
    snprintf(b, sizeof b, "%d", n[0] - 1);
    if (n[1] < 0) { static char me[16]; snprintf(me, sizeof me, "%d", (int)getpid()); av[3] = me; }
    else av[3] = argv[3];
    if (pipe(fd) < 0) return 3;
    /* (one that spins, now and then: on one processor each message takes a
       turn of its) */
    if (n[0] % 10 == 5) pthread_create(&t, NULL, spin, NULL);
    else pthread_create(&t, NULL, nap, NULL);
    pthread_create(&t, NULL, nap, NULL);
    pthread_create(&t, NULL, reader, &fd[0]);
    if (n[0] % 2) usleep(2000);         /* (started, or not yet) */
    fcntl(fd[0], F_SETFD, FD_CLOEXEC); fcntl(fd[1], F_SETFD, FD_CLOEXEC);
    execv("/posix", av);
    return 4;
  }
  return 98;
}

#if defined(__x86_64__)
static long foreign_raw(long n);                  /* (foreign_calls') */
#endif
static int as_child(char ** argv)
{
  char b[256];
  int n, i;
  if (!strcmp(argv[1], "--loud")) {         /* 0 to 1, in capitals */
    while ((n = (int)read(0, b, sizeof b)) > 0) {
      for (i = 0; i < n; i++) if (b[i] >= 'a' && b[i] <= 'z') b[i] -= 32;
      write(1, b, n);
    }
    return 4;
  }
  if (!strcmp(argv[1], "--five")) return write(5, "five", 4) == 4 && write(6, "x", 1) == -1 ? 5 : 1;
#if defined(__x86_64__)
  if (!strcmp(argv[1], "--foreign")) return foreign_raw(999) == 4242 ? 1 : 7;   /* (a new program: none) */
#endif
  if (!strcmp(argv[1], "--x-shell")) return job_shell();   /* (at the end) */
  if (!strncmp(argv[1], "--x-", 4)) return became(argv);
  if (!strcmp(argv[1], "--group")) {        /* (soon after it starts) */
    for (i = 0; i < 100 && getpgrp() != getpid(); i++) usleep(10000);
    return getpgrp() != getpid();
  }
  if (!strcmp(argv[1], "--umask")) return (int)umask(0);
  if (!strcmp(argv[1], "--sem")) return sem_partner();
  if (!strcmp(argv[1], "--args-cmd")) return argv[2] && !strcmp(argv[2], "one") && argv[3] && !strcmp(argv[3], "/tmp/px-cmd") && !argv[4] ? 7 : 1;
  if (!strcmp(argv[1], "--args-is")) return argv[2] && !strcmp(argv[2], "/posix") ? 7 : 1;
  if (!strcmp(argv[1], "--args-of")) return argv[2] && !strcmp(argv[2], "./px-s") ? 7 : 1;
  /* (a socket kept across exec, its number given: a pipe passed over it, a
     byte back through that pipe: passed_socket) */
  /* (another program, as wineserver: connects to the path given, takes a
     socket from it, makes it non-blocking, waits on it with epoll, and
     answers through it if it did not look closed: passed_socket) */
  if (!strcmp(argv[1], "--sockrecv") && argv[2]) {
    int c = local_client(argv[2]), fds[8], n = 0, ep, k;
    char b[8];
    struct epoll_event ev, got;
    if (c < 0) return 2;
    if (recv_fds(c, b, sizeof b, fds, &n) < 1 || n != 1) return 3;
    fcntl(fds[0], F_SETFL, O_NONBLOCK);
    if ((ep = epoll_create1(0)) < 0) return 4;
    memset(&ev, 0, sizeof ev);
    ev.events = EPOLLIN;
    ev.data.fd = fds[0];
    if (epoll_ctl(ep, EPOLL_CTL_ADD, fds[0], &ev) < 0) return 5;
    k = epoll_wait(ep, &got, 1, 200);
    if (k != 0) { printf("posix: (--sockrecv: epoll: %d, events %x)\n", k, k > 0 ? got.events : 0); return 6; }
    if (write(fds[0], "ok", 2) != 2) return 7;
    {
      int more[8], m = 0;
      fcntl(fds[0], F_SETFL, 0);
      if (recv_fds(fds[0], b, sizeof b, more, &m) < 1 || m != 1) return 8;
      return write(more[0], "in", 2) == 2 ? 9 : 10;
    }
  }
  if (!strcmp(argv[1], "--sock") && argv[2]) {
    int sock = atoi(argv[2]), q[2];
    char c;
    if (pipe(q)) return 2;
    if (send_fds(sock, "e", 1, &q[1], 1) != 1) { printf("posix: (--sock: sendmsg: %s)\n", strerror(errno)); return 3; }
    close(q[1]);
    return read(q[0], &c, 1) == 1 && c == 'x' ? 9 : 4;
  }
  /* (its folder, after its environment is emptied: BusyBox's env -i) */
  if (!strcmp(argv[1], "--cwd")) {
    char here[256];
    clearenv();
    return getcwd(here, sizeof here) && !strcmp(here, "/tmp") ? 7 : 1;
  }
  /* its environment emptied, it runs itself again (env -i: execve with
     environ NULL, mynos-7wqy.9) */
  if (!strcmp(argv[1], "--bare")) {
    clearenv();
    execl("/posix", "posix", "--self", (char *)NULL);
    return 1;
  }
  /* a static program knows its own file (/proc/self/exe: spawn says it,
     MYNOS_SELF, which it does not keep) */
  if (!strcmp(argv[1], "--self")) {
    char exe[64];
    ssize_t n = readlink("/proc/self/exe", exe, sizeof exe);
    return n == 6 && !memcmp(exe, "/posix", 6) && !getenv("MYNOS_SELF") ? 8 : 1;
  }
  /* its arguments in /proc (the kernel's copy: procfs, MYNOS_EXEC_ARGS) */
  if (!strcmp(argv[1], "--args")) {
    static const char want[] = "posix\0--args\0x y";
    char got[64], stat[64], start[32];
    int fd = open("/proc/self/cmdline", O_RDONLY), n = fd < 0 ? -1 : read(fd, got, sizeof got);
    if (fd >= 0) close(fd);
    if (n != sizeof want || memcmp(got, want, n)) return 1;
    fd = open("/proc/self/stat", O_RDONLY);
    n = fd < 0 ? -1 : read(fd, stat, sizeof stat - 1);
    if (fd >= 0) close(fd);
    snprintf(start, sizeof start, "%d (posix) ", (int)getpid());
    if (n <= 0 || strncmp(stat, start, strlen(start))) return 2;
    /* the kernel's call into a buffer the program may not write: an
       error, and the program goes on (MYNOS_EXEC_ARGS's copy_to_user) */
    {
      char * ro = mmap(NULL, 4096, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
      char one[1];
      if (ro == MAP_FAILED || ro[0] != 0) return 3;
      if (mynos_args(getpid(), ro, 64) >= 0) return 4;
      if (mynos_args(getpid(), one, 1) != (int)sizeof want || one[0] != 'p') return 5;
    }
    return 9;
  }
  if (!strcmp(argv[1], "--where")) { printf("%s %s", getcwd(b, sizeof b), argv[2]); return 0; }
  return 99;
}

static int started(const posix_spawn_file_actions_t * fa, const char * how, const char * more, pid_t * pid)
{
  char * argv[] = { "posix", (char *)how, (char *)more, NULL };
  return posix_spawn(pid, "/posix", fa, NULL, argv, NULL);
}

static int said(FILE * f, const char * what)
{
  char b[256];
  size_t n = f ? fread(b, 1, sizeof b, f) : 0;
  return n == strlen(what) && !memcmp(b, what, n);
}

static void spawns(void)
{
  posix_spawn_file_actions_t fa;
  int p[2], q[2], n, i, a, saved, st;
  char b[128];
  pid_t pid;
  FILE * f;
  char * none[] = { "none", NULL };

  pipe(p); pipe(q);
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, p[0], 0);
  posix_spawn_file_actions_adddup2(&fa, q[1], 1);
  posix_spawn_file_actions_addclose(&fa, p[1]);
  check("posix_spawn", started(&fa, "--loud", NULL, &pid) == 0);
  posix_spawn_file_actions_destroy(&fa);
  close(p[0]); close(q[1]);
  write(p[1], "make it loud", 12);          /* (before it has started, perhaps) */
  close(p[1]);
  for (i = 0; (n = (int)read(q[0], b + i, sizeof b - i)) > 0; i += n) ;
  check("  pipes on its 0 and 1", i == 12 && !memcmp(b, "MAKE IT LOUD", 12) && status_of(pid) == 4);
  close(q[0]);

  a = file(F("b"));
  write(a, "before ", 7);
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, a, 5);
  check("  a file on its 5, ours not on its 6", started(&fa, "--five", NULL, &pid) == 0
        && status_of(pid) == 5 && write(a, " after", 6) == 6 && holds(F("b"), "before five after"));
  posix_spawn_file_actions_destroy(&fa);
  close(a);
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addopen(&fa, 1, F("b"), O_WRONLY | O_CREAT | O_TRUNC, 0644);
  posix_spawn_file_actions_addchdir_np(&fa, "/tmp");
  check("  a file opened for it, another directory", started(&fa, "--where", "here", &pid) == 0
        && status_of(pid) == 0 && holds(F("b"), "/tmp here"));
  posix_spawn_file_actions_destroy(&fa);
  check("  no such program: ENOENT", posix_spawn(&pid, "/none", NULL, NULL, none, NULL) == ENOENT);
  /* (umask 0, then a program: BusyBox's uuencode, mynos-7wqy.1) */
  umask(027);
  check("  its starter's umask", started(NULL, "--umask", NULL, &pid) == 0 && status_of(pid) == 027);
  if ((pid = fork()) == 0) { execl("/posix", "posix", "--umask", (char *)NULL); _exit(1); }
  check("  execve: the same", status_of(pid) == 027);
  umask(022);
  check("  022: none told", started(NULL, "--umask", NULL, &pid) == 0 && status_of(pid) == 022);
  /* the folder a program starts in, kept when it empties its environment */
  {
    char back[256];
    if (getcwd(back, sizeof back) && chdir("/tmp") == 0) {
      check("a program's folder, its environment emptied",
            started(NULL, "--cwd", NULL, &pid) == 0 && status_of(pid) == 7);
      chdir(back);
    }
  }
  check("a static program's own file (/proc/self/exe)",
        started(NULL, "--self", NULL, &pid) == 0 && status_of(pid) == 8);
  check("  after an exec, its environment emptied (env -i)",
        started(NULL, "--bare", NULL, &pid) == 0 && status_of(pid) == 8);
  if (access("/proc/self", F_OK) == 0)
    check("its arguments and stat in /proc",
          started(NULL, "--args", "x y", &pid) == 0 && status_of(pid) == 9);

  f = popen("echo one; echo two | cat", "r");
  check("popen: a command's output, and its children's", said(f, "one\ntwo\n"));
  check("  pclose: its status", f && pclose(f) == 0
        && (f = popen("exit 3", "r")) && (st = pclose(f), WIFEXITED(st) && WEXITSTATUS(st) == 3));
  snprintf(b, sizeof b, "cat > %s", F("b"));
  f = popen(b, "w");
  check("popen: a command's input", f && fputs("written to it\n", f) >= 0 && pclose(f) == 0
        && holds(F("b"), "written to it\n"));
  fflush(stdout);
  saved = dup(1);
  a = file(F("b"));
  dup2(a, 1);
  close(a);
  printf("first ");
  st = system("echo second");
  printf("third");
  fflush(stdout);
  dup2(saved, 1);
  close(saved);
  check("system: its output where ours goes, in order", st == 0 && holds(F("b"), "first second\nthird"));
}

static int free_pages(void)
{
  struct statvfs v;                     /* (/tmp's: the system's memory) */
  return statvfs("/tmp", &v) < 0 ? 0 : (int)(v.f_bfree * (v.f_frsize / 1024) / 4);
}

static void on_usr1(int sig) { (void)sig; }

/* execve: the program another, the process the same */
static void execs(void)
{
  char b[64], n[5][12], * const none[] = { NULL }, * av[8] = { "posix", NULL };
  char * const here[] = { "HERE=yes", NULL };
  int p[2], q[2], a, d, c, i, k, st, before, e = 0;
  pid_t pid, kid;
  struct timespec t0, t1;
  for (i = 0; i < 5; i++) av[i + 2] = n[i];

#define BECOME(HOW, N) (av[1] = "--x-" HOW, av[2 + (N)] = NULL, execve("/posix", av, environ), _exit(50 + errno % 50))
#define SEVEN(PID) ((st = status_of(PID)) == 7 || (fprintf(stderr, "posix: (its status: %d)\n", st), 0))
  if ((pid = fork()) == 0) {
    snprintf(n[0], sizeof n[0], "%d", (int)getpid());
    av[1] = "--x-is"; av[3] = NULL;
    execve("/posix", av, here);
    _exit(1);
  }
  check("execve: its pid, arguments, variables, status", SEVEN(pid));
  /* (consoled's own name: the output goes where it went) */
  av[1] = "--x-console"; av[2] = NULL;
  setenv("MYNOS_CONSOLE", "console", 1);
  if ((pid = fork()) == 0) { execve("/posix", av, here); _exit(1); }
  check("  its console kept, an environment of its own", SEVEN(pid));
  if (posix_spawn(&pid, "/posix", NULL, NULL, av, here)) pid = -1;
  check("  posix_spawn's too", pid > 0 && SEVEN(pid));
  unsetenv("MYNOS_CONSOLE");
  av[2] = n[0];

  a = file(F("x")); d = dup(a); c = open(F("x"), O_RDONLY | O_CLOEXEC);
  pipe(p); pipe2(q, O_NONBLOCK);
  write(a, "one ", 4);
  if ((pid = fork()) == 0) {
    int f[5] = { a, d, c, p[1], q[0] };
    for (i = 0; i < 5; i++) snprintf(n[i], sizeof n[i], "%d", f[i]);
    BECOME("has", 5);
  }
  close(p[1]);
  check("  its descriptors; not one closed on exec", SEVEN(pid) && read(p[0], b, 9) == 2 && read(p[0], b, 9) == 0
        && holds(F("x"), "one two three"));
  close(a); close(d); close(c); close(p[0]); close(q[0]); close(q[1]);

  pipe2(p, O_CLOEXEC);
  check("  FD_CLOEXEC said, set, not a dup's", fcntl(p[1], F_GETFD) == FD_CLOEXEC && (d = dup(p[1])) >= 0
        && fcntl(d, F_GETFD) == 0 && fcntl(d, F_SETFD, FD_CLOEXEC) == 0 && fcntl(d, F_GETFD) == FD_CLOEXEC
        && close(d) == 0 && (d = fcntl(p[1], F_DUPFD_CLOEXEC, 0)) >= 0 && fcntl(d, F_GETFD) == FD_CLOEXEC && close(d) == 0);
  if ((pid = fork()) == 0) { strcpy(n[0], "1500"); BECOME("stays", 1); }
  close(p[1]);
  clock_gettime(CLOCK_MONOTONIC, &t0);
  i = (int)read(p[0], b, 1);
  clock_gettime(CLOCK_MONOTONIC, &t1);
  check("  a pipe closed by it tells who waits", i == 0
        && (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000 < 1200 && SEVEN(pid));
  close(p[0]);
  pipe2(p, O_CLOEXEC);
  if ((pid = fork()) == 0) {
    execve("/none", none, none);
    e = errno;
    write(p[1], &e, sizeof e);
    _exit(3);
  }
  close(p[1]);
  check("  no such program: it goes on, and says so", read(p[0], &e, sizeof e) == sizeof e && e == ENOENT
        && read(p[0], &e, 1) == 0 && status_of(pid) == 3);
  close(p[0]);

  pipe(p);
  if ((pid = fork()) == 0) {
    dup2(p[1], 1); close(p[0]); close(p[1]);
    chdir("/tmp");
    execl("/posix", "posix", "--where", "there", (char *)NULL);
    _exit(1);
  }
  close(p[1]);
  for (i = 0; (k = (int)read(p[0], b + i, sizeof b - i)) > 0; i += k) ;
  check("  a pipe on its 1, its directory", i == 10 && !memcmp(b, "/tmp there", 10) && status_of(pid) == 0);
  close(p[0]);

  if ((pid = fork()) == 0) {
    if ((kid = fork()) == 0) { usleep(200000); _exit(9); }
    snprintf(n[0], sizeof n[0], "%d", (int)kid);
    BECOME("waits", 1);
  }
  check("  its children still its own", SEVEN(pid));
  if ((pid = fork()) == 0) {
    signal(SIGTERM, SIG_IGN); signal(SIGUSR1, on_usr1);
    BECOME("signals", 0);
  }
  check("  signals ignored stay so, those handled do not", SEVEN(pid));
  if ((pid = fork()) == 0) {
    int s[2];
    socketpair(AF_UNIX, SOCK_STREAM, 0, s);
    if (fork() == 0) {
      close(s[0]);
      _exit(read(s[1], b, 9) == 4 && !memcmp(b, "over", 4) && write(s[1], "back", 4) == 4 ? 0 : 1);
    }
    close(s[1]);
    snprintf(n[0], sizeof n[0], "%d", s[0]);
    BECOME("pair", 1);
  }
  check("  an AF_UNIX socket", SEVEN(pid));

  a = file(F("s")); write(a, "#!/posix --x-script\n", 20); close(a);
  if ((pid = fork()) == 0) { execl(F("s"), "s", "arg", (char *)NULL); _exit(1); }
  check("  a script, by its interpreter", SEVEN(pid));
  a = file(F("s")); write(a, "#!!/posix --x-bare one two\n", 27); close(a);
  if ((pid = fork()) == 0) { execl(F("s"), "s", "arg", (char *)NULL); _exit(1); }
  check("  a package's command (#!!): its arguments, not its path", SEVEN(pid));
  { char * sv[] = { (char *)"s", (char *)"arg", NULL };
    check("  and by posix_spawn", posix_spawn(&pid, F("s"), NULL, NULL, sv, environ) == 0 && SEVEN(pid)); }
  a = file(F("s")); write(a, "no program", 10); close(a);
  check("  not a program: ENOEXEC", execve(F("s"), none, none) == -1 && errno == ENOEXEC);
  {
    static char big[300 * 1024];
    char * many[] = { big, NULL };
    memset(big, 'x', sizeof big - 1);
    check("  too many arguments: E2BIG", execve("/posix", many, none) == -1 && errno == E2BIG);
  }
  unlink(F("s")); unlink(F("x"));
  if ((pid = fork()) == 0) {
    setenv("PATH", "/nowhere:/", 1);
    snprintf(n[0], sizeof n[0], "0");
    execlp("posix", "posix", "--x-stays", n[0], (char *)NULL);
    _exit(1);
  }
  check("  execlp: found in PATH", SEVEN(pid));

  for (i = 0; i < 2; i++) {             /* (the first: what is allocated once) */
    before = free_pages();
    clock_gettime(CLOCK_MONOTONIC, &t0);
    if ((pid = fork()) == 0) { strcpy(n[0], "40"); BECOME("again", 1); }
    st = status_of(pid);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    usleep(300000);
  }
  if (st != 7) fprintf(stderr, "posix: (its status: %d)\n", st);
  check("  40 times over, three threads at work in each", st == 7);
  i = before - free_pages();
  fprintf(stderr, "posix: (%d pages fewer after 40; %ld us each)\n", i,
          (long)((t1.tv_sec - t0.tv_sec) * 1000000 + (t1.tv_nsec - t0.tv_nsec) / 1000) / 40);
  check("  the memory of each given back", i < 60);
}

/* what the master says until want has come, or its end, at most ms: into b */
static int hear(int m, char * b, int size, const char * want, int ms)
{
  struct pollfd p = { m, POLLIN, 0 };
  int n = 0, r, t;
  b[0] = 0;
  for (t = 0; t < ms && n < size - 1; ) {
    p.revents = 0;
    if (poll(&p, 1, 100) == 0) { t += 100; continue; }
    if ((r = read(m, b + n, size - 1 - n)) <= 0) break;
    b[n += r] = 0;
    if (want && strstr(b, want)) break;
  }
  return n;
}

/* pseudo-terminals (libmynos's pty.c, pts.c) */
static void ptys(void)
{
  char b[4096], name[64], want[128], * av[5] = { "posix", "--x-tty", NULL };
  char * const old[] = { "MYNOS_CONSOLE=console", "PATH=/bin", NULL };
  struct winsize w = { 30, 100, 0, 0 }, v;
  struct termios t;
  posix_spawn_file_actions_t fa;
  int m, s, n, st, total;
  pid_t pid;

  check("openpty", openpty(&m, &s, name, NULL, &w) == 0 && !strncmp(name, "/dev/pts/", 9));
  check("  its names, terminals both", isatty(m) && isatty(s) && !strcmp(ttyname(s), name) && !strcmp(ptsname(m), name));
  check("  its size", ioctl(s, TIOCGWINSZ, &v) == 0 && v.ws_col == 100 && v.ws_row == 30);
  write(s, "a\nb", 3);
  check("  out: a line's end is CR LF", hear(m, b, sizeof b, "b", 2000) == 4 && !strcmp(b, "a\r\nb"));
  fcntl(s, F_SETFL, O_NONBLOCK);
  write(m, "hx\177i", 4);
  n = read(s, b, sizeof b);
  check("  in: nothing before the line's end", n == -1 && errno == EAGAIN);
  write(m, "\r", 1);
  n = read(s, b, sizeof b);
  check("  the line, edited", n == 3 && !memcmp(b, "hi\n", 3));
  hear(m, b, sizeof b, "\n", 2000);
  check("  its echo", !strcmp(b, "hx\b \bi\r\n"));
  tcgetattr(s, &t); cfmakeraw(&t); tcsetattr(s, TCSANOW, &t);
  write(m, "\003z", 2);
  n = read(s, b, sizeof b);
  check("  raw: each key, Ctrl-C too, no echo", n == 2 && b[0] == 3 && b[1] == 'z' && hear(m, b, sizeof b, NULL, 200) == 0);
  write(s, "\n", 1);
  check("  raw: a line's end as it is", hear(m, b, sizeof b, "\n", 2000) == 1);
  if ((pid = fork()) == 0) { execl("/posix", "posix", "--x-ttyopens", name, (char *)NULL); _exit(1); }
  hear(m, b, sizeof b, "path", 5000);
  check("  opened by its path, by another program", SEVEN(pid) && !strcmp(b, "by its path"));
  close(s); close(m);

  if ((pid = forkpty(&m, name, NULL, &w)) == 0) { execv("/posix", av); _exit(1); }
  snprintf(want, sizeof want, "111 %s 100x30\r\n", name);
  hear(m, b, sizeof b, "\n", 5000);
  check("forkpty, execv: its terminal", pid > 0 && !strcmp(b, want));
  if (strcmp(b, want)) fprintf(stderr, "posix: (it said: %s)\n", b);
  write(m, "word\n", 5);
  hear(m, b, sizeof b, NULL, 5000);
  check("  a line, its echo, its answer, then the end", !strcmp(b, "word\r\nread word\r\n") && read(m, b, 1) == -1 && errno == EIO);
  check("  its status", SEVEN(pid));
  close(m);

  if ((pid = forkpty(&m, NULL, NULL, NULL)) == 0) { execve("/posix", av, old); _exit(1); }
  hear(m, b, sizeof b, "\n", 5000);
  check("  another console named in its environment: this one", !strncmp(b, "111 /dev/pts/", 13));
  write(m, "\n", 1); hear(m, b, sizeof b, NULL, 5000); waitpid(pid, &st, 0); close(m);

  av[1] = "--x-ttywait";
  if ((pid = forkpty(&m, NULL, NULL, NULL)) == 0) { execv("/posix", av); _exit(1); }
  hear(m, b, sizeof b, "ready", 5000);
  write(m, "\003", 1);
  waitpid(pid, &st, 0);
  check("  Ctrl-C ends it", WIFSIGNALED(st) && WTERMSIG(st) == SIGINT);
  close(m);
  if ((pid = forkpty(&m, NULL, NULL, NULL)) == 0) { signal(SIGHUP, SIG_IGN); execv("/posix", av); _exit(1); }
  hear(m, b, sizeof b, "ready", 5000);
  close(m);
  check("  the master closed: its read ends", SEVEN(pid));

  av[1] = "--x-ttynowait";
  if ((pid = forkpty(&m, NULL, NULL, NULL)) == 0) { execv("/posix", av); _exit(1); }
  hear(m, b, sizeof b, "ready", 5000);
  usleep(50000);
  write(m, "k", 1);
  hear(m, b, sizeof b, "again", 5000);
  usleep(100000);
  write(m, "l", 1);
  waitpid(pid, &st, 0);
  check("  O_NONBLOCK on it: EAGAIN, a key, not kept by an exec; then it waits again", WIFEXITED(st) && WEXITSTATUS(st) == 7);
  if (WIFEXITED(st) && WEXITSTATUS(st) != 7) fprintf(stderr, "posix: (nowait: %d)\n", WEXITSTATUS(st));
  close(m);

  av[1] = "--x-ttymuch";
  if ((pid = forkpty(&m, NULL, NULL, NULL)) == 0) { execv("/posix", av); _exit(1); }
  for (total = 0; (n = read(m, b, sizeof b)) > 0; total += n) if (total < 8192) usleep(20000);
  check("  300000 bytes, slower read than written", total == 300000 && SEVEN(pid));
  close(m);

  av[1] = "--x-tty";
  openpty(&m, &s, name, NULL, &w);
  posix_spawn_file_actions_init(&fa);
  for (n = 0; n <= 2; n++) posix_spawn_file_actions_adddup2(&fa, s, n);
  if (posix_spawn(&pid, "/posix", &fa, NULL, av, environ)) pid = -1;
  posix_spawn_file_actions_destroy(&fa);
  close(s);
  snprintf(want, sizeof want, "111 %s 100x30\r\n", name);
  hear(m, b, sizeof b, "\n", 5000);
  check("  posix_spawn on a slave", pid > 0 && !strcmp(b, want));
  write(m, "\004", 1);
  st = status_of(pid);
  check("  Ctrl-D: the end of its input", st == 3);
  close(m);

  {
    static const char * const typed[] = { "hello\r", "\032", "\003", "\003", "\003", "ab\003", "\003" };
    char q[8];
    av[1] = "--x-shell";
    if ((pid = forkpty(&m, NULL, NULL, NULL)) == 0) { execv("/posix", av); _exit(1); }
    for (n = 0; n < 7; n++) {
      snprintf(q, sizeof q, "key %d?", n + 1);
      hear(m, b, sizeof b, q, 8000);
      fputs(b, stderr);
      usleep(200000);
      write(m, typed[n], strlen(typed[n]));
    }
    hear(m, b, sizeof b, "shell: ended", 8000);
    fputs(b, stderr);
    fputs("\n", stderr);
    if (!strstr(b, "shell: ended")) kill(pid, SIGKILL);
    check("  a shell's job control in one", waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 0);
    close(m);
  }

  if ((pid = forkpty(&m, NULL, NULL, &w)) == 0) { execl("/bin/sh", "sh", (char *)NULL); _exit(1); }
  usleep(500000);
  write(m, "echo $((40 + 2))-tty\r", 21);
  hear(m, b, sizeof b, "42-tty", 15000);
  check("  the shell in one", strstr(b, "42-tty") != NULL);
  if (!strstr(b, "42-tty")) fprintf(stderr, "posix: (it said: %s)\n", b);
  write(m, "exit\r", 5);
  hear(m, b, sizeof b, NULL, 5000);
  check("  and its end", waitpid(pid, &st, 0) == pid && read(m, b, 1) == -1);
  close(m);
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

/* a file whose name goes while it is open: who has it goes on with it, the
   name is free, and its room comes back at the last close. The last child
   holds one open while the machine is turned off: the disk's check, after
   (tools/run-tests.sh), must find nothing lost */
static int has(int fd, char first, int size)
{
  char c = 0;
  struct stat st;
  return pread(fd, &c, 1, 0) == 1 && c == first && fstat(fd, &st) == 0 && st.st_size == size;
}
static int filled(const char * path, char with, int pages)
{
  static char block[4096];
  int fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0600), i, ok = fd >= 0;
  memset(block, with, sizeof block);
  for (i = 0; ok && i < pages; i++) ok = write(fd, block, sizeof block) == sizeof block;
  return ok ? fd : -1;
}
static int tmpfs(void) { return !strcmp(dir, "/tmp"); }

/* a folder's entries, sorted, between commas: ",a,x," */
static const char * listed(const char * path)
{
  static char out[256];
  char names[16][64];
  int n = 0, i, j;
  struct dirent * e;
  DIR * d = opendir(path);
  if (!d) return "none";
  while ((e = readdir(d)) && n < 16)
    if (strcmp(e->d_name, ".") && strcmp(e->d_name, "..")) snprintf(names[n++], 64, "%s", e->d_name);
  closedir(d);
  for (i = 0; i < n; i++)
    for (j = i + 1; j < n; j++)
      if (strcmp(names[j], names[i]) < 0) { char t[64]; memcpy(t, names[i], 64); memcpy(names[i], names[j], 64); memcpy(names[j], t, 64); }
  strcpy(out, ",");
  for (i = 0; i < n; i++) { strcat(out, names[i]); strcat(out, ","); }
  return out;
}

/* a folder's entries where a tree was renamed, made, removed: tmpfs keeps
   each folder's (mynos-wkfo), and its link count (2 and its folders) */
/* the interfaces without netd (no network card): a list all the same,
   empty; never NULL, which Wine's nsiproxy.so read through (mynos-m3mx.22) */
static void interfaces(void)
{
  struct if_nameindex * l = if_nameindex(), * p;
  struct ifaddrs * all = (struct ifaddrs *)1;
  int n = 0, r, netd = mynos_registryLookUp((char *)"net") >= 0;
  for (p = l; p && p->if_index; p++) n++;
  check("if_nameindex: a list (empty without netd)", l != NULL && (netd || n == 0));
  if (l) if_freenameindex(l);
  r = getifaddrs(&all);
  check("getifaddrs: 0 (none without netd)", r == 0 && (netd || all == NULL));
  if (r == 0 && all) freeifaddrs(all);
  check("if_nametoindex of none: 0", if_nametoindex("nosuch0") == 0);
}

/* past 256 (mynos-m3mx.20): poll, epoll and select of 300 descriptors (an
   empty pipe's ends, each a number 149 times, and one with something to
   read: pipes made one by one took seconds without KVM); a file's views
   given up by an anonymous MAP_FIXED, or replaced by another, as Wine
   does, 300 times (each kept an entry of libmynos's and pagerd's region:
   the 257th refused); 300 mappings at once. Once, on /tmp (nothing here
   is of the folder tested) */
#define MANY_PIPES 150
#define MANY_MAPS 300
static void many(void)
{
  static int p[MANY_PIPES][2];
  static char * kept[MANY_MAPS];
  struct pollfd * f = calloc(2 * MANY_PIPES, sizeof *f);
  struct epoll_event * out = calloc(2 * MANY_PIPES, sizeof *out);
  fd_set rd;
  struct timeval tv;
  int n, i, r, ok, ep, top = 0, found = 0, fd, empty[2], full[2];
  if (pipe(empty) < 0) return;
  if (pipe(full) < 0) { close(empty[0]); close(empty[1]); return; }
  for (n = 0; n < MANY_PIPES - 1 && (p[n][0] = dup(empty[0])) >= 0; n++)
    if ((p[n][1] = dup(empty[1])) < 0) { close(p[n][0]); break; }
  if (n == MANY_PIPES - 1) { p[n][0] = full[0]; p[n][1] = full[1]; n++; }
  ok = n == MANY_PIPES && f && out;
  if (ok) {
    if (write(full[1], "x", 1) != 1) ok = 0;
    for (i = 0; i < n; i++) {
      f[2 * i].fd = p[i][0]; f[2 * i].events = POLLIN;
      f[2 * i + 1].fd = p[i][1]; f[2 * i + 1].events = POLLOUT;
      if (p[i][0] > top) top = p[i][0];
      if (p[i][1] > top) top = p[i][1];
    }
    r = poll(f, 2 * n, 2000);
    check("poll of 300 descriptors: the one readable, the writable ends",
          r == n + 1 && (f[2 * (n - 1)].revents & POLLIN) && !(f[0].revents & POLLIN) && (f[1].revents & POLLOUT));
    ep = epoll_create1(0);
    for (i = 0; i < 2 * n && ep >= 0; i++) {
      struct epoll_event e = { .events = (uint32_t)(i % 2 ? EPOLLOUT : EPOLLIN), .data.u32 = (uint32_t)i };
      if (epoll_ctl(ep, EPOLL_CTL_ADD, f[i].fd, &e) < 0) break;
    }
    r = i == 2 * n ? epoll_wait(ep, out, 2 * n, 2000) : -1;
    for (i = 0; i < r; i++) if (out[i].data.u32 == (uint32_t)(2 * (n - 1)) && (out[i].events & EPOLLIN)) found = 1;
    check("epoll of 300 descriptors: the one readable, the writable ends", r == n + 1 && found);
    if (ep >= 0) close(ep);
    FD_ZERO(&rd);                           /* (300 asked: 256 were the most) */
    for (i = 0; i < n; i++) { FD_SET(p[i][0], &rd); FD_SET(p[i][1], &rd); }
    tv.tv_sec = 2; tv.tv_usec = 0;
    r = select(top + 1, &rd, NULL, NULL, &tv);
    check("select of 300, past descriptor 256: the one readable", top > 256 && r == 1 && FD_ISSET(p[n - 1][0], &rd));
  } else check("300 descriptors of two pipes", 0);
  for (i = 0; i < n && i < MANY_PIPES - 1; i++) { close(p[i][0]); close(p[i][1]); }
  close(empty[0]); close(empty[1]); close(full[0]); close(full[1]);
  free(f); free(out);

  fd = again_file();
  ok = fd >= 0;
  for (i = 0; ok && i < MANY_MAPS; i++) {
    char * at = mmap(NULL, 4 * 4096, PROT_READ, MAP_PRIVATE, fd, 0);
    if (at == MAP_FAILED || *(volatile uint64_t *)at != 0xF11E) { ok = 0; break; }
    if (mmap(at, 4 * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0) != at) ok = 0;
    kept[i] = at;                         /* (kept reserved, as Wine's) */
  }
  if (!ok) printf("posix: (a view given up: refused at %d, errno %d)\n", i, errno);
  check("a file's view given up by an anonymous MAP_FIXED, 300 times", ok);
  while (i > 0) munmap(kept[--i], 4 * 4096);
  {
    char * at = fd >= 0 ? mmap(NULL, 4 * 4096, PROT_READ, MAP_PRIVATE, fd, 0) : MAP_FAILED;
    for (i = 0; at != MAP_FAILED && i < MANY_MAPS; i++) {
      long page = i % 2 ? 4 : 8;            /* (another part each time: not the same view) */
      if (mmap(at, 4 * 4096, PROT_READ, MAP_PRIVATE | MAP_FIXED, fd, page * 4096) != at ||
          *(volatile uint64_t *)at != (uint64_t)(0xF11E + page)) break;
    }
    if (i < MANY_MAPS) printf("posix: (a view replaced: refused at %d, errno %d)\n", i, errno);
    check("a file's view replaced by another (MAP_FIXED), 300 times", at != MAP_FAILED && i == MANY_MAPS);
    if (at != MAP_FAILED) munmap(at, 4 * 4096);
  }
  for (i = 0; fd >= 0 && i < MANY_MAPS; i++)
    if ((kept[i] = mmap(NULL, 4096, PROT_READ, MAP_PRIVATE, fd, (i % 8) * 4096)) == MAP_FAILED ||
        *(volatile uint64_t *)kept[i] != (uint64_t)(0xF11E + i % 8)) break;
  check("300 mappings of a file at once", fd >= 0 && i == MANY_MAPS);
  while (i > 0) { --i; if (kept[i] != MAP_FAILED) munmap(kept[i], 4096); }
  if (fd >= 0) close(fd);
}

static void folders(void)
{
  struct stat st;
  struct statvfs v0, v1;
  int fd;
  char top[128];
  mkdir(F("t"), 0755); mkdir(F("t/a"), 0755); mkdir(F("t/a/b"), 0755);
  close(open(F("t/x"), O_CREAT | O_WRONLY, 0644));
  close(open(F("t/a/y"), O_CREAT | O_WRONLY, 0644));
  close(open(F("t/a/b/z"), O_CREAT | O_WRONLY, 0644));
  check("folders: a tree renamed", rename(F("t"), F("t2")) == 0 && stat(F("t"), &st) < 0 && errno == ENOENT
        && !strcmp(listed(F("t2")), ",a,x,") && !strcmp(listed(F("t2/a")), ",b,y,") && !strcmp(listed(F("t2/a/b")), ",z,"));
  check("  its folders' links", !tmpfs() || (stat(F("t2"), &st) == 0 && st.st_nlink == 3
        && stat(F("t2/a"), &st) == 0 && st.st_nlink == 3 && stat(F("t2/a/b"), &st) == 0 && st.st_nlink == 2));
  check("  one of its old name is empty", mkdir(F("t"), 0755) == 0 && !strcmp(listed(F("t")), ",")
        && mkdir(F("t/a"), 0755) == 0 && !strcmp(listed(F("t/a")), ",") && rmdir(F("t/a")) == 0 && rmdir(F("t")) == 0);
  check("  a file of its old name", (fd = open(F("t"), O_CREAT | O_WRONLY, 0644)) >= 0 && close(fd) == 0
        && stat(F("t"), &st) == 0 && S_ISREG(st.st_mode) && unlink(F("t")) == 0);
  snprintf(top, sizeof top, "%s", F("ta"));
  check("  a folder of it moved out", rename(F("t2/a"), top) == 0 && !strcmp(listed(F("t2")), ",x,")
        && !strcmp(listed(top), ",b,y,") && (!tmpfs() || (stat(F("t2"), &st) == 0 && st.st_nlink == 2)));
  check("  not removed with something in it", rmdir(F("t2")) < 0 && errno == ENOTEMPTY && rmdir(F("ta/b")) < 0 && errno == ENOTEMPTY);
  check("  emptied, removed", unlink(F("t2/x")) == 0 && rmdir(F("t2")) == 0 && unlink(F("ta/b/z")) == 0 && rmdir(F("ta/b")) == 0
        && unlink(F("ta/y")) == 0 && rmdir(F("ta")) == 0 && stat(F("ta"), &st) < 0 && errno == ENOENT);
  check("  made again where it was: empty", mkdir(F("ta"), 0755) == 0 && !strcmp(listed(F("ta")), ",")
        && (!tmpfs() || (stat(F("ta"), &st) == 0 && st.st_nlink == 2)) && rmdir(F("ta")) == 0);
  /* (tmpfs counts its files' room again after a change) */
  statvfs(dir, &v0); statvfs(dir, &v0);
  close(filled(F("room"), 'r', 32));
  check("  statvfs: a file written counts", statvfs(dir, &v1) == 0
        && (!tmpfs() || (v1.f_blocks - v1.f_bfree) * v1.f_frsize >= (v0.f_blocks - v0.f_bfree) * v0.f_frsize + 32 * 4096));
  unlink(F("room"));
}
static void nameless(void)
{
  struct statvfs v0, v1, v2;
  struct stat st, s2;
  int a, b, c = -1, pid, status;
  char block[4096];
  close(filled(F("n1"), 'x', 1)); remove(F("n1"));     /* (the folder's own room taken) */
  statvfs(dir, &v0);
  a = filled(F("n1"), 'o', 32);
  /* (a disk's free space, which fatfs counts once and then keeps: mynos-m3mx.26) */
  check("statvfs: a file's room taken from the free space", tmpfs() || (statvfs(dir, &v1) == 0
        && v1.f_bfree + 32 * 4096 / v1.f_frsize <= v0.f_bfree));
  check("a file removed while open: gone by name", a >= 0 && unlink(F("n1")) == 0
        && stat(F("n1"), &st) == -1 && errno == ENOENT);
  check("  and there for who has it", has(a, 'o', 32 * 4096));
  b = filled(F("n1"), 'n', 32);
  check("  another of its name is another", b >= 0 && has(b, 'n', 32 * 4096) && has(a, 'o', 32 * 4096)
        && fstat(a, &st) == 0 && fstat(b, &s2) == 0);
  memset(block, 'O', sizeof block);
  check("  written, longer, without a name", pwrite(a, block, 4096, 40 * 4096) == 4096
        && has(a, 'o', 41 * 4096) && pread(a, block, 1, 36 * 4096) == 1 && block[0] == 0
        && has(b, 'n', 32 * 4096));
  check("  truncated", ftruncate(a, 5000) == 0 && has(a, 'o', 5000));
  close(filled(F("n2"), 'r', 8));
  {
    /* a folder in the place of an empty one; of one that is not; of a file; a file of a folder */
    struct stat s1, s2;
    int fd;
    mkdir(F("rd1"), 0755); mkdir(F("rd2"), 0755); mkdir(F("rd3"), 0755);
    close(open(F("rd1/in"), O_CREAT | O_WRONLY, 0644));
    check("rename: a folder over an empty one", rename(F("rd1"), F("rd2")) == 0 && stat(F("rd1"), &s1) < 0 && errno == ENOENT
          && stat(F("rd2/in"), &s2) == 0 && S_ISREG(s2.st_mode));
    check("  over one with something in it: ENOTEMPTY", rename(F("rd3"), F("rd2")) < 0 && (errno == ENOTEMPTY || errno == EEXIST));
    check("  a folder over a file, a file over a folder", rename(F("rd3"), F("rd2/in")) < 0 && errno == ENOTDIR
          && (fd = open(F("rf"), O_CREAT | O_WRONLY, 0644)) >= 0 && close(fd) == 0 && rename(F("rf"), F("rd3")) < 0 && errno == EISDIR);
    check("  within another", mkdir(F("rd2/sub"), 0755) == 0 && rename(F("rd3"), F("rd2/sub")) == 0 && stat(F("rd3"), &s1) < 0
          && rmdir(F("rd2/sub")) == 0 && unlink(F("rd2/in")) == 0 && rmdir(F("rd2")) == 0 && unlink(F("rf")) == 0);
  }
  check("rename onto an open file", rename(F("n2"), F("n1")) == 0 && has(b, 'n', 32 * 4096)
        && (c = open(F("n1"), O_RDONLY)) >= 0 && has(c, 'r', 8 * 4096));
  check("rename of an open file", rename(F("n1"), F("n3")) == 0 && has(c, 'r', 8 * 4096)
        && stat(F("n3"), &st) == 0 && st.st_size == 8 * 4096);
  close(c);
  if ((pid = fork()) == 0) _exit(has(b, 'n', 32 * 4096) ? 5 : 6);
  check("  a child has it too", waitpid(pid, &status, 0) == pid && WIFEXITED(status) && WEXITSTATUS(status) == 5
        && has(b, 'n', 32 * 4096));
  close(a); close(b); unlink(F("n3"));
  statvfs(dir, &v2);
  /* (a disk's: /tmp's is the whole system's free memory, never still) */
  check("  closed, their room is back", tmpfs() || v2.f_bfree == v0.f_bfree);
  a = filled(F("n4"), 'k', 32);
  unlink(F("n4"));
  statvfs(dir, &v1);
  if ((pid = fork()) == 0) { sleep(30); _exit(has(a, 'k', 32 * 4096) ? 0 : 1); }
  close(a);
  check("  held by a child when the machine stops", pid > 0 && (tmpfs() || v1.f_bfree < v0.f_bfree));
}

/* --x-shell: what a Unix shell does with its terminal, whichever it is: the
   keys are typed by who started it, each after its question (in ptys here,
   on the text console in tools/run-tests.sh) */
static void caught(int sig) { (void)sig; }

static int job(int kids, int reads)     /* in a group of its own, behind */
{
  int pid = fork();
  char b[64];
  if (pid) { setpgid(pid, pid); return pid; }
  setpgid(0, 0);
  if (reads) { int n = read(0, b, sizeof b); _exit(n == 6 && !memcmp(b, "hello\n", 6) ? 7 : 1); }
  if (kids) fork();
  for (;;) sleep(10);
}

static int job_shell(void)
{
  int me, a, st, bad = 0;
  char b[64];
  struct sigaction sa;
#define STEP(WHAT, OK) do { int ok_ = (OK); if (!ok_) bad = 1; printf("shell: %-36s %s\n", WHAT, ok_ ? "ok" : "FAIL"); fflush(stdout); } while (0)
#define ASK(N) do { printf("key %d?\n", N); fflush(stdout); } while (0)
#define FRONT(G) (tcsetpgrp(0, G) == 0 && tcgetpgrp(0) == (G))
  setpgid(0, 0);
  me = getpgrp();
  STEP("itself in front", me == getpid() && FRONT(me));
  STEP("a group that is not there", tcsetpgrp(0, 9999) == -1 && errno == EPERM && tcgetpgrp(0) == me);
  a = job(0, 1);
  STEP("one behind reads: SIGTTIN", waitpid(a, &st, WUNTRACED) == a && WIFSTOPPED(st) && WSTOPSIG(st) == SIGTTIN);
  STEP("  in front", FRONT(a) && killpg(a, SIGCONT) == 0);
  ASK(1);                               /* hello */
  STEP("  its read has the line", waitpid(a, &st, 0) == a && WIFEXITED(st) && WEXITSTATUS(st) == 7);
  a = job(1, 0);
  STEP("two in a group, in front", FRONT(a));
  usleep(200000);
  ASK(2);                               /* Ctrl-Z */
  STEP("  Ctrl-Z stops them", waitpid(a, &st, WUNTRACED) == a && WIFSTOPPED(st) && WSTOPSIG(st) == SIGTSTP);
  STEP("  itself again, and they once more", FRONT(me) && FRONT(a) && killpg(a, SIGCONT) == 0);
  ASK(3);                               /* Ctrl-C */
  STEP("  Ctrl-C ends them", waitpid(a, &st, 0) == a && WIFSIGNALED(st) && WTERMSIG(st) == SIGINT);
  for (st = 0; st < 40 && killpg(a, 0) == 0; st++) usleep(50000);
  STEP("  both", killpg(a, 0) == -1 && errno == ESRCH && FRONT(me));
  memset(&sa, 0, sizeof sa);
  sa.sa_handler = caught;
  sigaction(SIGINT, &sa, NULL);
  ASK(4);                               /* Ctrl-C */
  st = read(0, b, sizeof b);
  STEP("Ctrl-C at its own prompt: EINTR", st == -1 && errno == EINTR);
  {
    static volatile int k;
    for (k = 5; k <= 7; k++) {          /* as dash does: back to its loop */
      sa.sa_handler = jump;
      sigaction(SIGINT, &sa, NULL);
      if (sigsetjmp(out_of, 1) == 0) { ASK(k); st = read(0, b, sizeof b); STEP("  its handler jumps out", 0); }
    }
    STEP("  its handler jumps out, three times", k == 8);
  }
  printf("shell: ended %s\n", bad ? "badly" : "well");
  return bad;
}

/* ---- signals sent to a thread (doc/decisions/signals.md, "A signal to a
   given thread", mynos-m3mx.9): run on that thread, with its registers.
   x86-64 for now ---- */
#if defined(__x86_64__) || defined(__aarch64__) || defined(__i386__)
/* (a register the handler changes, the context's stack pointer: mynos-m3mx.12
   brought these to AArch64 and the i386) */
#if defined(__x86_64__)
#define TS_SET_REG(u, v) ((u)->uc_mcontext.gregs[REG_R12] = (v))
#define TS_SP(u) ((char *)(u)->uc_mcontext.gregs[REG_RSP])
#elif defined(__i386__)
#define TS_SET_REG(u, v) ((u)->uc_mcontext.gregs[REG_ESI] = (v))
#define TS_SP(u) ((char *)(u)->uc_mcontext.gregs[REG_ESP])
#else
#define TS_SET_REG(u, v) ((u)->uc_mcontext.regs[19] = (v))
#define TS_SP(u) ((char *)(u)->uc_mcontext.sp)
#endif
#include <sys/ioctl.h>
#include <semaphore.h>
static volatile sig_atomic_t ts_hits, ts_on_target, ts_phase, ts_suspended, ts_resume, ts_hw;
static volatile int ts_from;
static pthread_t ts_target;
static sigjmp_buf ts_jump;
static volatile sig_atomic_t ts_in2, ts_nested, ts_on_alt;
static volatile long ts_hit_ms;
static volatile int ts_forked;
static char * ts_alt;
static int ts_pipe[2];
static volatile int ts_nest_in, ts_nest_c;
static void ts_start(void * (*f)(void *), void * arg);
static int ts_wait(int ms);
static volatile sig_atomic_t ts_go;

static void ts_handler(int sig, siginfo_t * si, void * ctx)
{
  ucontext_t * u = ctx;
  (void)sig;
  if (ts_phase == 9) ts_hit_ms = ms_now();       /* (before the count, which tw_run waits for) */
  ts_hits++;
  if (pthread_equal(pthread_self(), ts_target) && si->si_code == SI_TKILL) ts_on_target++;
  ts_from = si->si_pid;
  switch (ts_phase) {
  case 2:                                                         /* a register changed */
    TS_SET_REG(u, 42);
#if defined(__x86_64__)
    segs_got = SEGS(u);
#endif
    break;
  case 3: ts_suspended = 1; while (!ts_resume) ; ts_suspended = 0; break;   /* SuspendThread's way */
  case 4: case 8: siglongjmp(ts_jump, 1);
  case 7: if (write(ts_pipe[1], "y", 1) == 1) ts_hw++; break;     /* the same descriptor */
  case 16: {                            /* Wine's SIGUSR1 in a call: a CONTEXT below the stack pointer */
    char here;
    char * sp = TS_SP(u);
    ts_on_alt = &here >= ts_alt && &here < ts_alt + 65536 ? 1 : 2;
    if (ts_on_alt == 1 && sp) memset(sp - 128 - 4096, 0xAA, 4096);
    break;
  }
  case 13: {                            /* Wine's: the handler reads the pipe its thread waited at */
    char c = 0;
    ts_nest_in = 1;
    ts_nest_c = read(ts_pipe[0], &c, 1) == 1 ? c : -1;
    break;
  }
  case 10: {                                                      /* a fork in the handler */
    pid_t c = fork();
    int st = 0;
    if (c == 0) _exit(7);
    ts_forked = c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    break;
  }
  }
}

/* another signal while a handler runs (SIGUSR2's, which does not block
   SIGUSR1): the second runs inside the first */
static void ts_handler2(int sig, siginfo_t * si, void * ctx)
{
  char here;
  long end = ms_now() + 2000;
  (void)sig; (void)si; (void)ctx;
  if (ts_phase == 11) {
    ts_in2 = 1;
    while (!ts_hits && ms_now() < end) ;
    ts_nested = ts_hits;
    ts_in2 = 2;
  } else if (ts_phase == 12) {                                    /* on the alternate stack? */
    ts_on_alt = &here >= ts_alt && &here < ts_alt + 65536 ? 1 : 2;
  }
}

static unsigned long ts_sum(unsigned long n)
{
  unsigned long x = 1, i;
  for (i = 0; i < n; i++) x = x * 6364136223846793005UL + 1442695040888963407UL + (x >> 29);
  return x;
}

static volatile unsigned long ts_result, ts_counter;
static volatile int ts_done, ts_ready, ts_tid;

static void * ts_compute(void * a) { ts_tid = gettid(); ts_ready = 1; ts_result = ts_sum((unsigned long)a); ts_done = 1; return NULL; }

static void * ts_register(void * a)
{
  long r12;
  (void)a;
  ts_ready = 1;
#if defined(__x86_64__)
  __asm__ volatile ("xor %%r12d, %%r12d\n1: test %%r12, %%r12\n jz 1b\n mov %%r12, %0" : "=r"(r12) : : "r12");
#elif defined(__i386__)
  __asm__ volatile ("xorl %%esi, %%esi\n1: testl %%esi, %%esi\n jz 1b\n movl %%esi, %0" : "=r"(r12) : : "esi");
#else
  __asm__ volatile ("mov x19, xzr\n1: cbz x19, 1b\n mov %0, x19" : "=r"(r12) : : "x19");
#endif
  ts_result = (unsigned long)r12;
  return NULL;
}

static void * ts_count(void * a) { (void)a; ts_tid = gettid(); ts_ready = 1; while (!ts_done) ts_counter++; return NULL; }

static void * ts_alt_thread(void * a)
{
  stack_t st;
  (void)a;
  st.ss_sp = ts_alt; st.ss_size = 65536; st.ss_flags = 0;
  sigaltstack(&st, NULL);
  ts_ready = 1;
  while (!ts_done) ts_counter++;
  st.ss_flags = SS_DISABLE;
  sigaltstack(&st, NULL);
  return NULL;
}

static void * ts_jumped(void * a)
{
  (void)a;
  if (sigsetjmp(ts_jump, 1) == 0) { ts_ready = 1; for (;;) ts_counter++; }
  ts_result = 77;
  return NULL;
}

static void * ts_blocked(void * a)
{
  sigset_t m;
  int before;
  (void)a;
  sigemptyset(&m); sigaddset(&m, SIGUSR1);
  pthread_sigmask(SIG_BLOCK, &m, NULL);
  ts_ready = 1;
  while (!ts_done) ;                    /* (sent meanwhile) */
  usleep(50000);
  before = ts_hits;
  pthread_sigmask(SIG_UNBLOCK, &m, NULL);
  ts_result = before * 10 + ts_hits;    /* 1: not before, run at the unblock */
  return NULL;
}

/* a thread in a pipe's read (mynos-m3mx.13): its first read's end (1 a
   byte, 2 EINTR, 3 else), the byte it got (the second read's, after an
   EINTR); with a (1), SIGUSR1 blocked in it, and ts_result the handlers run
   once it unblocks */
static volatile int ts_rd1, ts_rd2, ts_rdone;
static void * ts_reader(void * a)
{
  char c = 0;
  ssize_t r;
  sigset_t m;
  sigemptyset(&m); sigaddset(&m, SIGUSR1);
  if (a) pthread_sigmask(SIG_BLOCK, &m, NULL);
  ts_ready = 1;
  r = read(ts_pipe[0], &c, 1);
  ts_rd1 = r == 1 ? 1 : r < 0 && errno == EINTR ? 2 : 3;
  if (r != 1) r = read(ts_pipe[0], &c, 1);
  ts_rd2 = r == 1 ? c : -1;
  if (a) { pthread_sigmask(SIG_UNBLOCK, &m, NULL); ts_result = ts_hits; }
  ts_rdone = 1;
  return NULL;
}

/* a thread on its alternate stack's watch, in a pipe's read (SA_RESTART) or
   with SIGUSR1 blocked: 1 if its own variables are as they were after the
   handler ran (ts_phase 16: Wine's handler, which writes below the stack
   pointer of its context, mynos-m3mx.21) */
static void * ts_alt_reader(void * a)
{
  volatile unsigned long canary[64];
  stack_t st;
  sigset_t m;
  char c = 0;
  int i, ok = 1;
  ssize_t r = 1;
  st.ss_sp = ts_alt; st.ss_size = 65536; st.ss_flags = 0;
  sigaltstack(&st, NULL);
  for (i = 0; i < 64; i++) canary[i] = 0x5a5a0000UL + i;
  sigemptyset(&m); sigaddset(&m, SIGUSR1);
  if (a) pthread_sigmask(SIG_BLOCK, &m, NULL);
  ts_ready = 1;
  if (a) { while (!ts_go) ; pthread_sigmask(SIG_UNBLOCK, &m, NULL); }   /* (run here, held) */
  else r = read(ts_pipe[0], &c, 1);
  for (i = 0; i < 64; i++) ok &= canary[i] == 0x5a5a0000UL + i;
  st.ss_flags = SS_DISABLE;
  sigaltstack(&st, NULL);
  ts_result = ok && r == 1;
  ts_done = 1;
  return NULL;
}

/* in a forked child: what ts_alt_reader found, how (0: well, 1: not on its
   alternate stack, 2: its variables changed, 3: no handler) */
static int ts_alt_child(int blocked)
{
  if ((ts_alt = malloc(65536)) == NULL) return 6;        /* (the child's own) */
  ts_on_alt = 0; ts_go = 0;
  ts_start(ts_alt_reader, blocked ? (void *)1 : NULL);
  usleep(20000);
  pthread_kill(ts_target, SIGUSR1);
  usleep(20000);
  if (blocked) ts_go = 1;
  else if (write(ts_pipe[1], "s", 1) != 1) return 4;
  if (!ts_wait(3000)) return 5;
  pthread_join(ts_target, NULL);
  return !ts_on_alt ? 3 : ts_on_alt != 1 ? 1 : ts_result != 1 ? 2 : 0;
}

/* (a reader that may not have ended: bytes enough to end it, then joined) */
static void ts_reader_end(void)
{
  long end = ms_now() + 2000;
  while (!ts_rdone && ms_now() < end) usleep(1000);
  if (!ts_rdone && write(ts_pipe[1], "!!", 2) < 0) ;
  pthread_join(ts_target, NULL);
}

/* a pipe read as a stream under a flood of signals (ts_phase 15): every
   byte there, in order; the reads a handler cut short counted (EINTR) */
#define TS_STREAM 200000
static volatile int ts_flood_stop;
static volatile long ts_stream_bad, ts_stream_eintr;
static void * ts_stream_reader(void * a)
{
  unsigned char b[64];
  long got = 0;
  unsigned long k = 1;
  (void)a;
  ts_ready = 1;
  while (got < TS_STREAM) {
    ssize_t r, i;
    k = k * 1103515245 + 12345;
    r = read(ts_pipe[0], b, 1 + ((k >> 16) & 63));
    if (r < 0 && errno == EINTR) { ts_stream_eintr++; continue; }
    if (r <= 0) { ts_stream_bad = -1000 - (r == 0 ? 999 : errno); break; }
    for (i = 0; i < r; i++, got++)
      if (b[i] != (unsigned char)(got * 7)) { if (!ts_stream_bad) ts_stream_bad = got + 1; }
  }
  ts_result = (unsigned long)got;
  ts_done = 1;
  return NULL;
}

static void * ts_flooder(void * a)
{
  (void)a;
  while (!ts_flood_stop) { pthread_kill(ts_target, SIGUSR1); usleep(30); }
  return NULL;
}

/* one every 2 ms or so, till ts_flood_stop (mynos-m3mx.11) */
static void * ts_pacer(void * a)
{
  (void)a;
  while (!ts_flood_stop) { pthread_kill(ts_target, SIGUSR1); usleep(2000); }
  return NULL;
}

/* the stream written in pieces of 1 to 100 bytes while the reader is
   flooded: 1 if every byte came, in order, within 60 s */
static int ts_stream(void)
{
  unsigned char b[100];
  long put = 0, t0 = ms_now();
  unsigned long k = 7;                  /* (unsigned: a piece of 1 to 100, never below) */
  pthread_t fl;
  ts_stream_bad = ts_stream_eintr = 0;
  ts_flood_stop = 0;
  ts_start(ts_stream_reader, NULL);
  pthread_create(&fl, NULL, ts_flooder, NULL);
  while (put < TS_STREAM) {
    long n, i;
    k = k * 1103515245 + 12345;
    n = 1 + ((k >> 16) % 100);
    if (n > TS_STREAM - put) n = TS_STREAM - put;
    for (i = 0; i < n; i++) b[i] = (unsigned char)((put + i) * 7);
    if (write(ts_pipe[1], b, n) != n) { if (errno == EINTR) continue; break; }
    put += n;
  }
  ts_wait(60000);
  ts_flood_stop = 1;
  pthread_join(fl, NULL);
  if (!ts_done && write(ts_pipe[1], b, sizeof b) < 0) ;
  pthread_join(ts_target, NULL);
  fprintf(stderr, "posix: (a pipe's stream, flooded: %lu of %d read, %ld cut short, %d handlers, bad %ld, %ld ms)\n",
          (unsigned long)ts_result, TS_STREAM, (long)ts_stream_eintr, (int)ts_hits, (long)ts_stream_bad, ms_now() - t0);
  return ts_result == TS_STREAM && ts_stream_bad == 0;
}

static volatile int ts_eintr, ts_errno;
static void * ts_loop(void * a)
{
  char c;
  long i, n = (long)a;
  ssize_t r;
  ts_ready = 1;
  /* (a call a handler interrupted without SA_RESTART: EINTR, as POSIX has
     it; again) */
  for (i = 0; i < n; i++) {
    while ((r = write(ts_pipe[1], "x", 1)) < 0 && errno == EINTR) ts_eintr++;
    if (r != 1) { ts_errno = 1000 + errno; break; }
    while ((r = read(ts_pipe[0], &c, 1)) < 0 && errno == EINTR) ts_eintr++;
    if (r != 1) { ts_errno = 2000 + (r == 0 ? 999 : errno); break; }
  }
  ts_result = (unsigned long)i;
  ts_done = 1;
  return NULL;
}

static void * ts_read_jump(void * a)
{
  char c = 0;
  ssize_t r;
  (void)a;
  if (sigsetjmp(ts_jump, 1) == 0) {
    ts_ready = 1;
    while ((r = read(ts_pipe[0], &c, 1)) < 0 && errno == EINTR) ;
    for (;;) ;                          /* (the handler jumps from the read's end, or from here) */
  }
  ts_phase = 0;
  ts_ready = 2;
  while ((r = read(ts_pipe[0], &c, 1)) < 0 && errno == EINTR) ;
  ts_errno = r < 0 ? errno : c;
  /* the same descriptor again: the read jumped out of took nothing, so this
     one has its byte (mynos-m3mx.13: the handler runs during the read) */
  ts_result = r == 1 && c == 'a' ? 88 : 89;
  return NULL;
}

/* a flood of signals to one thread (fl_*): each handler run where the last
   one left the stack, not on top of it (the kernel hands one record at a
   time); the deepest the handler found, in a forked child, which a stack
   run out ends */
static char * volatile fl_top;   /* (the pointer volatile, not what it points to) */
static volatile unsigned long fl_deepest, fl_runs, fl_else;
static volatile int fl_stop;
static pthread_t fl_target;
static void fl_handler(int sig)
{
  char here;
  (void)sig;
  /* (on another thread: a sender's last one as the target ended went to
     the process, whose signal thread ran it, mynos-m3mx.27) */
  if (!pthread_equal(pthread_self(), fl_target)) { fl_else++; return; }
  fl_runs++;
  if (fl_top && (unsigned long)(fl_top - &here) > fl_deepest) fl_deepest = fl_top - &here;
}
static void * fl_spin(void * a) { char top; (void)a; fl_top = &top; while (!fl_stop) ; return NULL; }
static void * fl_send(void * a) { (void)a; while (!fl_stop) pthread_kill(fl_target, rand() & 1 ? SIGUSR1 : SIGUSR2); return NULL; }
/* pthread_kill to a thread that has ended, not yet joined: no handler
   anywhere (mynos-m3mx.27) */
static volatile int gone_runs, gone_ended;
static void gone_handler(int sig) { (void)sig; gone_runs++; }
static void * gone_thread(void * a) { (void)a; gone_ended = 1; return NULL; }
static int gone_child(void)
{
  struct sigaction b;
  pthread_t t;
  int r;
  memset(&b, 0, sizeof b);
  b.sa_handler = gone_handler;
  sigaction(SIGUSR1, &b, NULL);
  if (pthread_create(&t, NULL, gone_thread, NULL) != 0) return 2;
  while (!gone_ended) ;
  usleep(200000);                       /* (ended by now) */
  r = pthread_kill(t, SIGUSR1);
  usleep(200000);
  pthread_join(t, NULL);
  if (gone_runs || (r != 0 && r != ESRCH)) printf("posix: (pthread_kill to an ended thread: %d, handler run %d times)\n", r, gone_runs);
  return gone_runs || (r != 0 && r != ESRCH);
}
static int fl_child(void)
{
  struct sigaction b;
  pthread_t s[3];
  int i;
  long end;
  memset(&b, 0, sizeof b);
  b.sa_handler = fl_handler;
  sigaction(SIGUSR1, &b, NULL);
  sigaction(SIGUSR2, &b, NULL);
  pthread_create(&fl_target, NULL, fl_spin, NULL);
  while (!fl_top) ;
  for (i = 0; i < 3; i++) pthread_create(&s[i], NULL, fl_send, NULL);
  for (end = ms_now() + 3000; ms_now() < end; ) usleep(10000);
  fl_stop = 1;
  for (i = 0; i < 3; i++) pthread_join(s[i], NULL);
  pthread_join(fl_target, NULL);
  printf("posix: (a flood to one thread: %lu handled, the deepest %lu bytes, %lu on another thread)\n", fl_runs, fl_deepest, fl_else);
  fflush(stdout);
  /* (how many: three threads sending flat out starve the target of the
     big lock, a matter of throughput, mynos-m3mx.11; the stack is the check) */
  return fl_runs > 0 && fl_deepest < 65536 && fl_else == 0 ? 0 : 1;
}

/* a thread waiting, in kind's way (tw_run): a signal sent to it either
   ends the call, libmynos's waits, with EINTR as Linux's do, its handler
   run first; or runs while the program's own wait (a futex) goes on */
static int tw_kind, tw_efd, tw_pipe[2];
static volatile int tw_r, tw_errno, tw_go;
static volatile long tw_ms;
static pthread_mutex_t tw_m = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t tw_c = PTHREAD_COND_INITIALIZER;
static sem_t tw_sem;
static pthread_t tw_other;

static void * tw_spin(void * a) { (void)a; while (!tw_go) ; return NULL; }

static void * tw_wait(void * a)
{
  struct pollfd p;
  uint64_t v;
  sigset_t m;
  int sig = 0;
  long t0;
  (void)a;
  sigemptyset(&m); sigaddset(&m, SIGUSR1);
  if (tw_kind == 6) pthread_sigmask(SIG_BLOCK, &m, NULL);
  ts_tid = gettid();
  ts_ready = 1;
  t0 = ms_now();
  errno = 0;
  switch (tw_kind) {
  case 1: tw_r = usleep(3000000); break;
  case 2: p.fd = tw_pipe[0]; p.events = POLLIN; tw_r = poll(&p, 1, 3000); break;
  case 3: tw_r = (int)read(tw_efd, &v, sizeof v); break;
  case 4:
    pthread_mutex_lock(&tw_m);
    while (!tw_go) pthread_cond_wait(&tw_c, &tw_m);
    pthread_mutex_unlock(&tw_m);
    tw_r = 0;
    break;
  case 5: tw_r = pthread_mutex_lock(&tw_m); pthread_mutex_unlock(&tw_m); break;
  case 6: tw_r = sigwait(&m, &sig) == 0 ? sig : -1; break;
  case 7: while ((tw_r = sem_wait(&tw_sem)) < 0 && errno == EINTR) ; break;
  case 8: tw_r = pthread_join(tw_other, NULL); break;
  case 9: tw_r = pause(); break;
  case 10: { char c; tw_r = (int)read(tw_pipe[0], &c, 1); break; }   /* (mynos-m3mx.13) */
  }
  tw_errno = errno;
  tw_ms = ms_now() - t0;
  if (tw_kind == 6) pthread_sigmask(SIG_UNBLOCK, &m, NULL);
  ts_done = 1;
  return NULL;
}

/* a signal held for the thread (it blocks it), run at the unblock by a handler
   that jumps out; again and again: the next one must be run too */
static void * ts_held_jump(void * a)
{
  static volatile int n;
  sigset_t s;
  (void)a;
  n = 0;
  sigemptyset(&s);
  sigaddset(&s, SIGUSR1);
  pthread_sigmask(SIG_BLOCK, &s, NULL);
  if (sigsetjmp(ts_jump, 1) != 0) n++;          /* (blocked again: the mask of here) */
  if (n < 3) {
    ts_ready = n + 1;
    while (ts_go != n + 1) ;
    pthread_sigmask(SIG_UNBLOCK, &s, NULL);     /* (the handler jumps from here) */
  }
  ts_result = n;
  ts_done = 1;
  return NULL;
}

/* a check of tw_run's, and its figures when it fails */
static void tw_check(const char * what, long ms, int ok)
{
  if (!ok) fprintf(stderr, "posix: (%s: handler after %ld ms, on target %d, result %d, errno %d, the call %ld ms)\n",
                   what, ms, (int)ts_on_target, (int)tw_r, (int)tw_errno, (long)tw_ms);
  check(what, ok);
}

/* the thread made to wait, the signal sent; ms from it to the handler (-1:
   none in 1.5 s) */
static long tw_run(int kind)
{
  long sent, end;
  tw_kind = kind;
  tw_r = tw_errno = -77;
  tw_go = 0;
  ts_phase = 9; ts_hits = ts_on_target = 0; ts_hit_ms = 0;
  ts_start(tw_wait, NULL);
  usleep(50000);                        /* (in its wait) */
  sent = ms_now();
  pthread_kill(ts_target, SIGUSR1);
  end = sent + 1500;
  while (!ts_hits && !(kind == 6 && ts_done) && ms_now() < end) usleep(1000);
  return ts_hits ? ts_hit_ms - sent : -1;
}

static void ts_start(void * (*f)(void *), void * arg)
{
  ts_ready = ts_done = 0;
  ts_result = 0;
  pthread_create(&ts_target, NULL, f, arg);
  while (!ts_ready) ;
}

static int ts_wait(int ms) { long end = ms_now() + ms; while (!ts_done && ms_now() < end) usleep(1000); return ts_done; }

static void thread_signals(void)
{
  struct sigaction a, old;
  unsigned long want;
  int i, sent, st, avail = -1;
  pid_t child;
  memset(&a, 0, sizeof a);
  a.sa_sigaction = ts_handler;
  a.sa_flags = SA_SIGINFO;
  sigaction(SIGUSR1, &a, &old);

  /* a thread that computes, interrupted again and again on its processor */
  ts_phase = 1; ts_hits = ts_on_target = 0;
  want = ts_sum(200000000);
  ts_start(ts_compute, (void *)200000000UL);
  for (sent = 0; !ts_done && sent < 20000; sent++) { pthread_kill(ts_target, SIGUSR1); usleep(100); }
  pthread_join(ts_target, NULL);
  fprintf(stderr, "posix: (thread signals: %d sent, %d run there)\n", sent, (int)ts_on_target);
  check("thread signals: a computing thread, its result right", ts_result == want);
  check("  run on that thread, each", ts_hits > 50 && ts_on_target == ts_hits);

  /* what the handler changes in the context, the thread has */
  ts_phase = 2;
  ts_start(ts_register, NULL);
  usleep(10000);
  pthread_kill(ts_target, SIGUSR1);
  pthread_join(ts_target, NULL);
  check("  a register changed by the handler", ts_result == 42);
#if defined(__x86_64__)
  check("  its context's cs and ss, the processor's", segs_got == segs_now());
#endif

  /* SuspendThread's way: the handler waits, the thread is stopped */
  ts_phase = 3; ts_suspended = ts_resume = 0; ts_counter = 0; ts_hits = ts_on_target = 0;
  ts_start(ts_count, NULL);
  usleep(10000);
  pthread_kill(ts_target, SIGUSR1);
  { long end = ms_now() + 3000; while (!ts_suspended && ms_now() < end) ; }
  { unsigned long c1 = ts_counter, c2; usleep(50000); c2 = ts_counter;
    ts_resume = 1;
    { long end = ms_now() + 2000; while (ts_counter == c2 && ms_now() < end) usleep(1000); }
    ts_done = 1; pthread_join(ts_target, NULL);
    if (!(c1 == c2 && ts_counter > c2)) fprintf(stderr, "posix: (suspended %d, hits %d on it %d, %lu %lu %lu)\n",
        (int)ts_suspended, (int)ts_hits, (int)ts_on_target, c1, c2, (unsigned long)ts_counter);
    check("  stopped in its handler, going on after", c1 == c2 && ts_counter > c2); }

  /* jumped out of: the thread goes on after its sigsetjmp */
  ts_phase = 4;
  ts_start(ts_jumped, NULL);
  usleep(10000);
  pthread_kill(ts_target, SIGUSR1);
  pthread_join(ts_target, NULL);
  check("  siglongjmp out of a computing thread", ts_result == 77);

  /* blocked in that thread: run when it unblocks, not before */
  ts_phase = 5; ts_hits = 0;
  ts_start(ts_blocked, NULL);
  pthread_kill(ts_target, SIGUSR1);
  ts_done = 1;
  pthread_join(ts_target, NULL);
  check("  blocked in the thread: run at its unblock", ts_result == 1);

  /* held ones whose handler jumps out: three times, each run */
  ts_phase = 4; ts_go = 0;
  ts_start(ts_held_jump, NULL);
  for (i = 1; i <= 3 && !ts_done; i++) {
    { long end = ms_now() + 3000; while (ts_ready != i && !ts_done && ms_now() < end) usleep(1000); }
    pthread_kill(ts_target, SIGUSR1);
    usleep(10000);
    ts_go = i;
  }
  ts_wait(3000);
  pthread_join(ts_target, NULL);
  if (ts_result != 3) fprintf(stderr, "posix: (jumped out of %lu held signals of 3)\n", (unsigned long)ts_result);
  check("  siglongjmp out of a held one's handler, three times", ts_result == 3);

  /* a thread in a pipe's read (mynos-m3mx.13; mynos-m3mx.9 gave it the
     signal only when the read returned): cut short as on Linux, the handler
     during the wait, nothing taken from the pipe */
  ts_phase = 6; ts_hits = 0;
  if (pipe(ts_pipe) == 0) {
    ts_rd1 = ts_rd2 = ts_rdone = 0;
    ts_start(ts_reader, NULL);
    usleep(20000);
    pthread_kill(ts_target, SIGUSR1);
    { long end = ms_now() + 2000; while (!ts_rd1 && ms_now() < end) usleep(1000); }
    i = ts_hits;
    if (write(ts_pipe[1], "a", 1) != 1) i = -1;
    ts_reader_end();
    if (!(i == 1 && ts_rd1 == 2 && ts_rd2 == 'a'))
      fprintf(stderr, "posix: (a pipe's read: handlers %d before the byte, the read %d, then %d)\n", i, (int)ts_rd1, (int)ts_rd2);
    check("  in a pipe's read: cut short (EINTR), the handler during it", i == 1 && ts_rd1 == 2);
    check("  nothing taken from the pipe: the next read has the byte", ts_rd2 == 'a');

    /* with SA_RESTART the read goes on after the handler */
    a.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGUSR1, &a, NULL);
    ts_hits = 0; ts_rd1 = ts_rd2 = ts_rdone = 0;
    ts_start(ts_reader, NULL);
    usleep(20000);
    pthread_kill(ts_target, SIGUSR1);
    { long end = ms_now() + 2000; while (!ts_hits && ms_now() < end) usleep(1000); }
    usleep(20000);
    i = ts_hits * 10 + ts_rd1;          /* (10: handled, the read still waiting) */
    if (write(ts_pipe[1], "b", 1) != 1) i = -1;
    ts_reader_end();
    if (!(i == 10 && ts_rd1 == 1 && ts_rd2 == 'b'))
      fprintf(stderr, "posix: (SA_RESTART: %d, the read %d, %d)\n", i, (int)ts_rd1, (int)ts_rd2);
    check("  with SA_RESTART: the handler during it, the read going on", i == 10 && ts_rd1 == 1 && ts_rd2 == 'b');

    /* the handler reads the same pipe (Wine's SuspendThread: its handler
       waits at the pipe its thread was waiting at): it gets the byte that
       comes, the read it interrupted the next */
    ts_phase = 13; ts_hits = 0; ts_nest_in = 0; ts_nest_c = 0;
    ts_rd1 = ts_rd2 = ts_rdone = 0;
    ts_start(ts_reader, NULL);
    usleep(20000);
    pthread_kill(ts_target, SIGUSR1);
    { long end = ms_now() + 2000; while (!ts_nest_in && ms_now() < end) usleep(1000); }
    usleep(20000);
    i = ts_nest_in;
    if (write(ts_pipe[1], "n", 1) != 1) i = -1;
    { long end = ms_now() + 2000; while (!ts_nest_c && ms_now() < end) usleep(1000); }
    if (write(ts_pipe[1], "o", 1) != 1) i = -1;
    ts_reader_end();
    if (!(i == 1 && ts_nest_c == 'n' && ts_rd1 == 1 && ts_rd2 == 'o'))
      fprintf(stderr, "posix: (a read in the handler: in it %d, it got %d, the thread's read %d, %d)\n",
              i, (int)ts_nest_c, (int)ts_rd1, (int)ts_rd2);
    check("  the handler reading the same pipe: its byte, then the thread's", i == 1 && ts_nest_c == 'n' &&
          ts_rd1 == 1 && ts_rd2 == 'o');

    /* a held one's handler (after the read cut short; at an unblock) on the
       thread's sigaltstack, as a record's; nothing of the thread's below the
       stack pointer its context gives (Wine's SIGUSR1 in a call keeps its
       CONTEXT there: mynos-m3mx.21). In a child: a stack written over ends it */
    ts_phase = 16;
    a.sa_flags = SA_SIGINFO | SA_RESTART | SA_ONSTACK;
    sigaction(SIGUSR1, &a, NULL);
    for (i = 0; i < 2; i++) {
      pid_t c = fork();
      int cs = -1;
      if (c == 0) _exit(ts_alt_child(i));
      if (c > 0) waitpid(c, &cs, 0);
      if (cs) fprintf(stderr, "posix: (a held one on the sigaltstack, %s: %x)\n", i ? "at an unblock" : "after a read", cs);
      check(i ? "  held, run at its unblock: on the sigaltstack, the thread's stack whole"
              : "  held, run after a read: on the sigaltstack, the thread's stack whole", cs == 0);
    }
    a.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGUSR1, &a, NULL);

    /* blocked in the thread: the read not cut short, the handler at the
       unblock */
    ts_phase = 6; ts_hits = 0; ts_rd1 = ts_rd2 = ts_rdone = 0;
    ts_start(ts_reader, (void *)1);
    usleep(20000);
    pthread_kill(ts_target, SIGUSR1);
    usleep(100000);
    i = ts_hits * 10 + ts_rd1;
    if (write(ts_pipe[1], "c", 1) != 1) i = -1;
    ts_reader_end();
    check("  blocked in the thread: the read not cut short, run at its unblock", i == 0 && ts_rd1 == 1 &&
          ts_rd2 == 'c' && ts_result == 1);

    /* a stream under a flood: whether the answer or the signal came first,
       no byte lost or doubled */
    ts_phase = 15; ts_hits = 0;
    a.sa_flags = SA_SIGINFO;
    sigaction(SIGUSR1, &a, NULL);
    check("  a pipe's stream under a flood of signals: every byte, in order", ts_stream() && ts_stream_eintr > 0);
    a.sa_flags = SA_SIGINFO | SA_RESTART;
    sigaction(SIGUSR1, &a, NULL);
    /* (on one processor a signal a millisecond or so, and a fast machine is
       through in 100 ms: 83 to 94 seen on the i386) */
    check("  the same with SA_RESTART: no read cut short", ts_stream() && ts_stream_eintr == 0 && ts_hits > 20);
    a.sa_flags = SA_SIGINFO;
    sigaction(SIGUSR1, &a, NULL);

    /* (Cesare's) one descriptor read and written in a loop, the handler
       writing to it too, thousands of times: no lock waited for by its own
       thread, every byte there */
    ts_phase = 0; ts_errno = 0;
    ts_start(ts_loop, (void *)2000L);
    ts_wait(20000);
    pthread_join(ts_target, NULL);
    if (ts_result != 2000) fprintf(stderr, "posix: (the loop alone: %lu, %d)\n", (unsigned long)ts_result, (int)ts_errno);
    check("  (the loop alone, without signals)", ts_result == 2000);
    ts_phase = 7; ts_hw = 0; ts_errno = 0;
    ts_start(ts_loop, (void *)20000L);
    for (sent = 0; !ts_done && sent < 1000; sent++) { pthread_kill(ts_target, SIGUSR1); usleep(50); }   /* (fewer than a pipe holds) */
    /* (60 s: a loaded machine took more than 20, every loop done, mynos-m3mx.26) */
    check("  the same descriptor in the handler: no wait for itself", ts_wait(60000) && ts_result == 20000);
    pthread_join(ts_target, NULL);
    { char drop[4096]; int n, fl = fcntl(ts_pipe[0], F_GETFL);
      fcntl(ts_pipe[0], F_SETFL, fl | O_NONBLOCK);
      for (avail = 0; (n = read(ts_pipe[0], drop, sizeof drop)) > 0; ) avail += n;
      fcntl(ts_pipe[0], F_SETFL, fl); }
    fprintf(stderr, "posix: (thread signals: %d sent, %d written by the handler, %d left, %d EINTR, loop %lu, errno %d)\n",
            sent, (int)ts_hw, avail, (int)ts_eintr, (unsigned long)ts_result, (int)ts_errno);
    check("  and what it wrote is there", avail == ts_hw && ts_hw > 0);

    /* (Cesare's) jumped out of a handler that came during a read; the same
       descriptor read again */
    ts_phase = 8;
    ts_start(ts_read_jump, NULL);
    usleep(20000);
    pthread_kill(ts_target, SIGUSR1);
    usleep(20000);
    if (write(ts_pipe[1], "a", 1) != 1) ts_result = 2;
    { long end = ms_now() + 3000; while (ts_ready != 2 && ms_now() < end) usleep(1000); }
    if (write(ts_pipe[1], "b", 1) != 1) ts_result = 2;
    pthread_join(ts_target, NULL);
    if (ts_result != 88) fprintf(stderr, "posix: (the second read: %lu, %d, phase %d)\n", (unsigned long)ts_result, (int)ts_errno, (int)ts_ready);
    check("  siglongjmp out of one during a read, then a read again: nothing lost", ts_result == 88);
    close(ts_pipe[0]); close(ts_pipe[1]);
  }

  /* from another process: tgkill, as wineserver's */
  ts_phase = 1; ts_hits = ts_on_target = 0; ts_from = 0;
  ts_start(ts_count, NULL);
  if ((child = fork()) == 0) {
    long r;
#if defined(__x86_64__)
    __asm__ volatile ("syscall" : "=a"(r) : "a"(234L), "D"((long)getppid()), "S"((long)ts_tid), "d"((long)SIGUSR1) : "rcx", "r11", "memory");
#elif defined(__i386__)
    __asm__ volatile ("int $0x80" : "=a"(r) : "a"(270L), "b"((long)getppid()), "c"((long)ts_tid), "d"((long)SIGUSR1) : "memory");
#else
    long pp = getppid(), tid = ts_tid;      /* (first: a call may change x8) */
    register long x8 __asm__("x8") = 131, x0 __asm__("x0") = pp, x1 __asm__("x1") = tid, x2 __asm__("x2") = SIGUSR1;
    __asm__ volatile ("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
    r = x0;
#endif
    _exit(r == 0 ? 0 : 1);
  }
  waitpid(child, &st, 0);
  { long end = ms_now() + 3000; while (!ts_hits && ms_now() < end) usleep(1000); }
  ts_done = 1;
  pthread_join(ts_target, NULL);
  check("  from another process (tgkill), on that thread", WIFEXITED(st) && WEXITSTATUS(st) == 0 &&
        ts_hits == 1 && ts_on_target == 1 && ts_from == child);

  {
    pid_t c;
    fflush(stdout);
    if ((c = fork()) == 0) _exit(gone_child());
    check("  pthread_kill to a thread that has ended: no handler runs", status_of(c) == 0);
  }
  /* a flood to one thread: the stack stays shallow (mynos-m3mx.9) */
  {
    pid_t c;
    fflush(stdout);
    if ((c = fork()) == 0) _exit(fl_child());
    st = status_of(c);
    check("  a flood to one thread: the handlers one after the other, the stack shallow", st == 0);
    if (st) printf("posix: (the flood's child: %x)\n", st);
  }

  /* waiting threads (mynos-m3mx.9's second round). libmynos's waits end
     with EINTR, the handler run first, at once */
  {
    long ms;
    ms = tw_run(1);
    pthread_join(ts_target, NULL);
    tw_check("  in usleep: handler at once, EINTR", ms, ms >= 0 && ms < 300 && ts_on_target == 1 &&
          tw_r == -1 && tw_errno == EINTR && tw_ms < 1000);
    if (pipe(tw_pipe) == 0) {
      ms = tw_run(2);
      pthread_join(ts_target, NULL);
      tw_check("  in poll: handler at once, EINTR", ms, ms >= 0 && ms < 300 && tw_r == -1 && tw_errno == EINTR && tw_ms < 1000);
      /* a pipe's read: a request to tmpfs, given up (mynos-m3mx.13) */
      ms = tw_run(10);
      { long end = ms_now() + 1500; while (!ts_done && ms_now() < end) usleep(1000); }
      if (!ts_done && write(tw_pipe[1], "z", 1) < 0) ;          /* (not ended: let it go) */
      pthread_join(ts_target, NULL);
      tw_check("  in a pipe's read: handler at once, EINTR", ms, ms >= 0 && ms < 300 && ts_on_target == 1 &&
            tw_r == -1 && tw_errno == EINTR && tw_ms < 1000);
      close(tw_pipe[0]); close(tw_pipe[1]);
    }
    if ((tw_efd = eventfd(0, 0)) >= 0) {
      uint64_t one = 1;
      ms = tw_run(3);
      if (!ts_done && write(tw_efd, &one, sizeof one) < 0) ;   /* (not ended: let it go) */
      pthread_join(ts_target, NULL);
      tw_check("  in an eventfd's read: handler at once, EINTR", ms, ms >= 0 && ms < 300 && tw_r == -1 &&
            tw_errno == EINTR && tw_ms < 1000);
      close(tw_efd);
    }
    ms = tw_run(6);
    { long end = ms_now() + 1500; while (!ts_done && ms_now() < end) usleep(1000); }
    if (!ts_done) kill(getpid(), SIGUSR1);   /* (not ended: the process's one it takes) */
    pthread_join(ts_target, NULL);
    tw_check("  sigwait takes one sent to its thread, no handler", ms, tw_r == SIGUSR1 && ts_hits == 0 && tw_ms < 1000);
    ms = tw_run(9);
    { long end = ms_now() + 500; while (!ts_done && ms_now() < end) usleep(1000); }
    if (!ts_done) kill(getpid(), SIGUSR1);   /* (not ended: any handler ends it) */
    pthread_join(ts_target, NULL);
    tw_check("  in pause: handler at once, EINTR", ms, ms >= 0 && ms < 300 && tw_r == -1 && tw_errno == EINTR);

    /* the program's own waits (futexes): the handler during them; they go on */
    ms = tw_run(4);
    usleep(100000);
    i = ts_done;
    pthread_mutex_lock(&tw_m); tw_go = 1; pthread_cond_broadcast(&tw_c); pthread_mutex_unlock(&tw_m);
    pthread_join(ts_target, NULL);
    tw_check("  in pthread_cond_wait: handler during it, it goes on", ms, ms >= 0 && ms < 300 && !i && tw_r == 0);
    pthread_mutex_lock(&tw_m);
    ms = tw_run(5);
    usleep(100000);
    i = ts_done;
    pthread_mutex_unlock(&tw_m);
    pthread_join(ts_target, NULL);
    tw_check("  waiting for a mutex: handler during it, then the mutex", ms, ms >= 0 && ms < 300 && !i && tw_r == 0);
    if (sem_init(&tw_sem, 0, 0) == 0) {
      ms = tw_run(7);
      usleep(100000);
      i = ts_done;
      sem_post(&tw_sem);
      pthread_join(ts_target, NULL);
      tw_check("  in sem_wait: handler during it, then the post", ms, ms >= 0 && ms < 300 && !i && tw_r == 0);
      sem_destroy(&tw_sem);
    }
    tw_go = 0;
    pthread_create(&tw_other, NULL, tw_spin, NULL);
    ms = tw_run(8);
    usleep(100000);
    i = ts_done;
    tw_go = 1;
    pthread_join(ts_target, NULL);
    tw_check("  in pthread_join: handler during it, then the join", ms, ms >= 0 && ms < 300 && !i && tw_r == 0);
  }

  /* a handler that forks: the child ends, the thread goes on */
  ts_phase = 10; ts_hits = 0; ts_forked = 0;
  ts_start(ts_count, NULL);
  pthread_kill(ts_target, SIGUSR1);
  { long end = ms_now() + 3000; while (!ts_forked && ms_now() < end) usleep(1000); }
  want = ts_counter; usleep(20000);
  i = ts_counter != want;
  ts_done = 1;
  pthread_join(ts_target, NULL);
  check("  fork in a handler: the child's status, the thread goes on", ts_forked == 7 && i);

  /* another thread's handlers end no wait here (mynos-m3mx.11): signals
     sent to a computing thread, its handlers run there, while this thread
     sleeps, polls and sleeps again; on Linux none of these is cut short */
  {
    pthread_t snd;
    struct pollfd p;
    struct timespec t = { 0, 200000000 };
    int pf[2], u, pl, ns;
    long t0, t1, t2, t3;
    ts_phase = 1; ts_hits = ts_on_target = 0; ts_flood_stop = 0;
    ts_start(ts_count, NULL);
    pthread_create(&snd, NULL, ts_pacer, NULL);
    i = pipe(pf);
    p.fd = pf[0]; p.events = POLLIN;
    t0 = ms_now();
    u = usleep(400000);
    t1 = ms_now();
    pl = poll(&p, 1, 300);
    t2 = ms_now();
    ns = nanosleep(&t, NULL);
    t3 = ms_now();
    ts_flood_stop = 1;
    pthread_join(snd, NULL);
    ts_done = 1;
    pthread_join(ts_target, NULL);
    if (i == 0) { close(pf[0]); close(pf[1]); }
    if (!(u == 0 && pl == 0 && ns == 0 && ts_on_target > 10))
      fprintf(stderr, "posix: (others' handlers: usleep %d in %ld ms, poll %d in %ld ms, nanosleep %d in %ld ms, %d run there)\n",
              u, t1 - t0, pl, t2 - t1, ns, t3 - t2, (int)ts_on_target);
    check("  another thread's handlers cut no usleep, poll, nanosleep here",
          i == 0 && u == 0 && t1 - t0 >= 390 && pl == 0 && t2 - t1 >= 290 && ns == 0 && t3 - t2 >= 190 &&
          ts_on_target > 10);
  }

  /* one while another's handler runs, on the same thread */
  {
    struct sigaction b, old2;
    memset(&b, 0, sizeof b);
    b.sa_sigaction = ts_handler2;
    b.sa_flags = SA_SIGINFO;
    sigaction(SIGUSR2, &b, &old2);
    ts_phase = 11; ts_hits = 0; ts_in2 = ts_nested = 0;
    ts_start(ts_count, NULL);
    pthread_kill(ts_target, SIGUSR2);
    { long end = ms_now() + 1500; while (!ts_in2 && ms_now() < end) usleep(1000); }
    pthread_kill(ts_target, SIGUSR1);
    { long end = ms_now() + 3000; while (ts_in2 != 2 && ms_now() < end) usleep(1000); }
    ts_done = 1;
    pthread_join(ts_target, NULL);
    check("  another during a handler: run inside it", ts_nested == 1 && ts_in2 == 2);

    /* on the thread's alternate stack (SA_ONSTACK: Wine's) */
    ts_alt = malloc(65536);
    b.sa_flags = SA_SIGINFO | SA_ONSTACK;
    sigaction(SIGUSR2, &b, NULL);
    ts_phase = 12; ts_on_alt = 0;
    ts_start(ts_alt_thread, NULL);
    pthread_kill(ts_target, SIGUSR2);
    { long end = ms_now() + 1500; while (!ts_on_alt && ms_now() < end) usleep(1000); }
    ts_done = 1;
    pthread_join(ts_target, NULL);
    check("  SA_ONSTACK: on the thread's sigaltstack", ts_on_alt == 1);
    free(ts_alt);
    sigaction(SIGUSR2, &old2, NULL);
  }

  sigaction(SIGUSR1, &old, NULL);
}
#else
static void thread_signals(void) { }
#endif

/* ---- semaphores, locks and conditions between processes (mynos-7wqy.54) ---- */

/* pid's status if it ends within ms, else -1, and it is no more */
static int ends_in(pid_t pid, int ms)
{
  int st;
  for (; ms > 0; ms -= 5) {
    if (waitpid(pid, &st, WNOHANG) == pid) return WIFEXITED(st) ? WEXITSTATUS(st) : 256;
    usleep(5000);
  }
  kill(pid, SIGKILL);
  waitpid(pid, &st, 0);
  return -1;
}

/* System V's shared memory (mynos-7wqy.60): X's MIT-SHM is made of it */
static void test_sysvshm(void)
{
  key_t key = 0x4D790000 + (getpid() & 0xFFFF);
  struct shmid_ds ds;
  int id, id2, i, st;
  char * p, * q;
  pid_t pid;
  id = shmget(IPC_PRIVATE, 10000, IPC_CREAT | 0600);
  p = id < 0 ? (void *)-1 : shmat(id, NULL, 0);
  check("shmget, shmat: a private segment, zeroed", id >= 0 && p != (void *)-1 && p[0] == 0 && p[9999] == 0);
  if (p == (void *)-1) return;
  check("  IPC_STAT: its size as asked, one attached, its mode, its maker",
        shmctl(id, IPC_STAT, &ds) == 0 && ds.shm_segsz == 10000 && ds.shm_nattch == 1 &&
        (ds.shm_perm.mode & 0777) == 0600 && ds.shm_cpid == getpid() && ds.shm_perm.uid == geteuid());
  if ((pid = fork()) == 0) {               /* by its id, as X's server does */
    char * c = shmat(id, NULL, 0), * r = shmat(id, NULL, SHM_RDONLY);
    if (c == (void *)-1 || r == (void *)-1) _exit(1);
    for (i = 0; i < 10000; i++) c[i] = (char)(i * 7);
    if (r[9999] != (char)(9999 * 7) || shmctl(id, IPC_STAT, &ds) || ds.shm_nattch != 3) _exit(2);
    _exit(shmdt(c) || shmdt(r) ? 3 : 7);
  }
  waitpid(pid, &st, 0);
  for (i = 0; i < 10000 && p[i] == (char)(i * 7); i++) ;
  check("  what another process writes in it is here", WIFEXITED(st) && WEXITSTATUS(st) == 7 && i == 10000);
  check("  IPC_RMID with it attached: still here, and nobody attaches it again",
        shmctl(id, IPC_RMID, NULL) == 0 && p[5000] == (char)(5000 * 7) && (p[1] = 3) == 3 &&
        shmat(id, NULL, 0) == (void *)-1 && errno == EINVAL && shmctl(id, IPC_STAT, &ds) < 0 && errno == EINVAL);
  check("  shmdt, and twice: EINVAL", shmdt(p) == 0 && shmdt(p) < 0 && errno == EINVAL);
  check("shmget by key: not there, ENOENT", shmget(key, 100, 0) < 0 && errno == ENOENT);
  id = shmget(key, 100, IPC_CREAT | IPC_EXCL | 0600);
  id2 = shmget(key, 100, IPC_CREAT | 0600);
  check("  made, then found: one id", id >= 0 && id2 == id && shmget(key, 0, 0) == id);
  check("  IPC_EXCL, there already: EEXIST; larger than it is: EINVAL",
        shmget(key, 100, IPC_CREAT | IPC_EXCL) < 0 && errno == EEXIST && shmget(key, 101, 0) < 0 && errno == EINVAL);
  p = shmat(id, NULL, 0); q = shmat(id2, NULL, 0);
  check("  attached twice: two places, one memory", p != (void *)-1 && q != (void *)-1 && p != q && (p[7] = 42) && q[7] == 42);
  shmdt(p); shmdt(q);
  check("  taken away, the key too", shmctl(id, IPC_RMID, NULL) == 0 && shmget(key, 100, 0) < 0 && errno == ENOENT);
  check("  size 0, no such id, an odd address: EINVAL", shmget(IPC_PRIVATE, 0, IPC_CREAT) < 0 && errno == EINVAL &&
        shmat(-1, NULL, 0) == (void *)-1 && errno == EINVAL && shmctl(0x7FFFFFFF, IPC_STAT, &ds) < 0 && errno == EINVAL);
}

/* posix --sem: another program, which knows only the names */
static int sem_partner(void)
{
  sem_t * a = sem_open("/px-a", 0), * b = sem_open("px-b", 0);
  int i;
  if (a == SEM_FAILED || b == SEM_FAILED) return 1;
  for (i = 0; i < 200; i++) if (sem_wait(a) || sem_post(b)) return 2;
  return sem_close(a) || sem_close(b) ? 3 : 7;
}

struct both { pthread_mutex_t m; pthread_cond_t c; sem_t s, t; volatile int turn, asleep; };

static void * wait_word(void * p)
{
  volatile int * w = p;
  syscall(SYS_futex, w, 0 /* FUTEX_WAIT */, 0, NULL, NULL, 0);
  return NULL;
}

static void between_processes(void)
{
  struct both * p;
  pthread_mutexattr_t ma;
  pthread_condattr_t ca;
  sem_t * a, * b;
  pthread_t th;
  pid_t pid, k[2];
  int i, ok, fd, st;
  long budget;
  char * big;

  /* by name */
  sem_unlink("/px-a"); sem_unlink("/px-b");
  check("sem_open: a name that is not there: ENOENT", sem_open("/px-a", 0) == SEM_FAILED && errno == ENOENT);
  a = sem_open("/px-a", O_CREAT | O_EXCL, 0600, 0);
  b = sem_open("/px-b", O_CREAT, 0600, 0);
  check("  made", a != SEM_FAILED && b != SEM_FAILED);
  if (a == SEM_FAILED || b == SEM_FAILED) return;
  check("  O_EXCL, there already: EEXIST", sem_open("/px-a", O_CREAT | O_EXCL, 0600, 0) == SEM_FAILED && errno == EEXIST);
  check("  opened again: the same", sem_open("/px-a", O_CREAT, 0600, 5) == a && sem_getvalue(a, &i) == 0 && i == 0
        && sem_close(a) == 0);
  if ((pid = fork()) == 0) {
    for (i = 0; i < 200; i++) if (sem_wait(a) || sem_post(b)) _exit(1);
    _exit(7);
  }
  for (i = 0; i < 200; i++) { sem_post(a); sem_wait(b); }
  check("  200 turns with a fork's child", ends_in(pid, 5000) == 7);
  if (started(NULL, "--sem", NULL, &pid) == 0) {
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    t.tv_sec += 10;
    for (i = 0; i < 200; i++) { sem_post(a); if (sem_timedwait(b, &t)) break; }
    st = ends_in(pid, 2000);
    check("  200 turns with another program", i == 200 && st == 7);
  } else check("  200 turns with another program", 0);
  check("  sem_unlink: the name gone, the semaphore not", sem_unlink("/px-a") == 0 && sem_unlink("/px-a") == -1 && errno == ENOENT
        && sem_post(a) == 0 && sem_wait(a) == 0);
  check("  sem_close, twice: EINVAL", sem_close(a) == 0 && sem_close(a) == -1 && errno == EINVAL);
  sem_close(b); sem_unlink("/px-b");

  /* in memory a fork leaves to both: a lock and a condition */
  p = mmap(NULL, sizeof *p, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
  pthread_mutexattr_init(&ma); pthread_mutexattr_setpshared(&ma, PTHREAD_PROCESS_SHARED);
  pthread_condattr_init(&ca); pthread_condattr_setpshared(&ca, PTHREAD_PROCESS_SHARED);
  pthread_mutex_init(&p->m, &ma); pthread_cond_init(&p->c, &ca);
  if ((pid = fork()) == 0) {
    for (i = 0; i < 100; i++) {
      pthread_mutex_lock(&p->m);
      while (p->turn != 1) pthread_cond_wait(&p->c, &p->m);
      p->turn = 0;
      pthread_cond_signal(&p->c);
      pthread_mutex_unlock(&p->m);
    }
    _exit(7);
  }
  for (i = 0; i < 100; i++) {
    pthread_mutex_lock(&p->m);
    p->turn = 1;
    pthread_cond_signal(&p->c);
    while (p->turn != 0) {
      struct timespec t;
      clock_gettime(CLOCK_REALTIME, &t);
      t.tv_sec += 5;
      if (pthread_cond_timedwait(&p->c, &p->m, &t)) break;
    }
    pthread_mutex_unlock(&p->m);
    if (p->turn) break;
  }
  check("a process-shared mutex and condition: 100 turns", i == 100 && ends_in(pid, 2000) == 7);

  /* private memory: a wake in a child is not for its parent's thread, though
     they have one copy of the page until one writes it (st 0); nor when the
     parent has written, and the child kept the page the parent's thread
     waited on (st 1) */
  for (st = 0; st < 2; st++) {
    static volatile int word[2][1024] __attribute__((aligned(4096)));
    volatile int * w = word[st];
    w[0] = 0;
    pthread_create(&th, NULL, wait_word, (void *)w);
    usleep(50000);
    if ((pid = fork()) == 0) {
      pthread_t mine;
      usleep(100000);                        /* (the parent has written) */
      pthread_create(&mine, NULL, wait_word, (void *)w);
      usleep(50000);
      ok = syscall(SYS_futex, w, 1 /* FUTEX_WAKE */, 1, NULL, NULL, 0) == 1;
      ok = pthread_join(mine, NULL) == 0 && ok;
      _exit(ok ? 7 : 1);
    }
    if (st) w[1] = 1;
    check(st ? "  written by the parent" : "futex, not private, on a private page: each its own", ends_in(pid, 3000) == 7);
    ok = syscall(SYS_futex, w, 1, 1, NULL, NULL, 0) == 1;
    pthread_join(th, NULL);
    check("  the parent's thread waited on", ok);
  }

  /* the page of a file that waits: taken back by pagerd, and come again
     somewhere else, with a process asleep on it in each of two */
  fd = file(F("a"));
  ftruncate(fd, 64 * 4096);
  big = mmap(NULL, 64 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  p = (struct both *)(big + 4096);          /* (its second page) */
  sem_init(&p->s, 1, 0); sem_init(&p->t, 1, 0);
  for (i = 0; i < 2; i++)
    if ((k[i] = fork()) == 0) {
      sem_post(&p->t);
      _exit(sem_wait(&p->s) ? 1 : 7);
    }
  sem_wait(&p->t); sem_wait(&p->t);
  usleep(50000);
  budget = pager_budget(4);
  for (st = 0; st < 6; st++) for (i = 2; i < 64; i++) big[i * 4096] = (char)(st + i);
  sem_post(&p->s); sem_post(&p->s);
  i = ends_in(k[0], 3000); st = ends_in(k[1], 3000);
  check("sem_wait on a file's page that pagerd took away", budget > 0 && i == 7 && st == 7);
  if (budget > 0) pager_budget(budget);
  munmap(big, 64 * 4096);
  close(fd);
}

/* a handler ends waitpid, or not (mynos-7wqy.58) */
static volatile int rung;
static void ring(int s) { (void)s; rung++; }
static int took(struct timespec * t)
{
  struct timespec n;
  clock_gettime(CLOCK_MONOTONIC, &n);
  return (int)((n.tv_sec - t->tv_sec) * 1000 + (n.tv_nsec - t->tv_nsec) / 1000000);
}
static void waits_cut(void)
{
  struct sigaction a = { 0 }, old, oldc;
  struct itimerval in = { { 0, 0 }, { 0, 200000 } };
  struct timespec t;
  int st, r, i, ms, e;
  pid_t pid, k[8];
  a.sa_handler = ring;
  sigaction(SIGALRM, &a, &old);
  if ((pid = fork()) == 0) { usleep(800000); _exit(5); }
  rung = 0; clock_gettime(CLOCK_MONOTONIC, &t); setitimer(ITIMER_REAL, &in, NULL);
  r = waitpid(pid, &st, 0); e = errno; ms = took(&t);
  check("waitpid: a handler ends it, EINTR", r == -1 && e == EINTR && rung == 1 && ms >= 150 && ms < 700);
  check("  then the child, as ever", waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 5);
  a.sa_flags = SA_RESTART; sigaction(SIGALRM, &a, NULL);
  if ((pid = fork()) == 0) { usleep(500000); _exit(6); }
  rung = 0; setitimer(ITIMER_REAL, &in, NULL);
  check("  with SA_RESTART it goes on", waitpid(pid, &st, 0) == pid && WEXITSTATUS(st) == 6 && rung == 1);
  /* a program with handlers waits for many, none lost */
  for (i = 0; i < 8; i++) if ((k[i] = fork()) == 0) { usleep(1000 * (i % 3)); _exit(10 + i); }
  for (r = 1, i = 7; i >= 0; i--) if (waitpid(k[i], &st, 0) != k[i] || WEXITSTATUS(st) != 10 + i) r = 0;
  check("  eight children, each with its status", r);
  clock_gettime(CLOCK_MONOTONIC, &t);
  for (r = 1, i = 0; i < 200; i++) { if ((pid = fork()) == 0) _exit(3); if (waitpid(pid, &st, 0) != pid || WEXITSTATUS(st) != 3) r = 0; }
  fprintf(stderr, "posix:   (200 forks and waits with a handler: %d ms)\n", took(&t));
  check("  two hundred, one after the other", r);
  /* and SIGCHLD's own handler, that takes the child: ECHILD */
  a.sa_flags = 0; sigaction(SIGCHLD, &a, &oldc);
  if ((pid = fork()) == 0) { usleep(100000); _exit(4); }
  rung = 0;
  check("  a handler of SIGCHLD: the child all the same", waitpid(pid, &st, 0) == pid && WEXITSTATUS(st) == 4);
  sigaction(SIGCHLD, &oldc, NULL);
  /* two handlers in one wait, the last with SA_RESTART: cut all the same */
  a.sa_flags = 0; sigaction(SIGALRM, &a, NULL);
  a.sa_flags = SA_RESTART; sigaction(SIGUSR1, &a, NULL);
  if ((pid = fork()) == 0) { usleep(100000); kill(getppid(), SIGALRM); usleep(1000); kill(getppid(), SIGUSR1); usleep(400000); _exit(0); }
  r = waitpid(pid, &st, 0); e = errno;
  check("  two handlers, one of them without SA_RESTART: EINTR", r == -1 && e == EINTR);
  while (waitpid(pid, &st, 0) == -1 && errno == EINTR) ;
  signal(SIGUSR1, SIG_DFL);
  /* a child's end, with no handler of SIGCHLD, cuts nothing */
  {
    struct timespec z = { 0, 400000000 };
    char c = 0;
    int p[2];
    pipe(p);
    if ((k[0] = fork()) == 0) { usleep(100000); _exit(0); }
    if ((k[1] = fork()) == 0) { usleep(300000); write(p[1], "x", 1); _exit(0); }
    r = (int)read(p[0], &c, 1);
    check("a child's end, SIGCHLD not handled: a read goes on", r == 1 && c == 'x');
    close(p[0]); close(p[1]);
    if ((k[2] = fork()) == 0) { usleep(100000); _exit(0); }
    clock_gettime(CLOCK_MONOTONIC, &t);
    r = nanosleep(&z, NULL); ms = took(&t);
    check("  and nanosleep, to its end", r == 0 && ms >= 390);
    for (i = 0; i < 3; i++) waitpid(k[i], &st, 0);
  }
  sigaction(SIGALRM, &old, NULL);
}

/* what Perl's own tests found (mynos-7wqy.52), /tmp's */
static void perls(void)
{
  int fds[24], i, k, ok, st;
  char b[300], here[300];
  struct sockaddr_in at = { 0 };
  pid_t pid;
  FILE * f;

  for (i = 0; i < 24; i++) fds[i] = dup(1);
  getservbyname("http", "tcp");
  at.sin_family = AF_INET; at.sin_port = htons(80); at.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  getnameinfo((void *)&at, sizeof at, b, sizeof b, here, sizeof here, 0);
  for (ok = 1, i = 0; i < 24; i++) if (fcntl(fds[i], F_GETFD) < 0) ok = 0; else close(fds[i]);
  check("getservbyname, getnameinfo: no file of ours closed", ok);

  getcwd(here, sizeof here);
  mkdir("/tmp/px-real", 0755); mkdir("/tmp/px-real/in", 0755); unlink("/tmp/px-way");
  symlink("/tmp/px-real/in", "/tmp/px-way");
  check("chdir through a link: getcwd, ..", chdir("/tmp/px-way") == 0 && getcwd(b, sizeof b) && !strcmp(b, "/tmp/px-real/in")
        && chdir("..") == 0 && getcwd(b, sizeof b) && !strcmp(b, "/tmp/px-real"));
  chdir("/tmp/px-real/in"); rmdir("/tmp/px-real/in"); errno = 0;
  check("getcwd of a folder removed: ENOENT", getcwd(b, sizeof b) == NULL && errno == ENOENT);
  chdir(here); unlink("/tmp/px-way"); rmdir("/tmp/px-real");

  close(file(F("a"))); errno = 0;
  f = fopen(F("a"), "r");
  check("fopen of a file: errno as it was", f && errno == 0);
  if (f) fclose(f);

  /* a script by a relative path: its $0 as given */
  k = file(F("s"));
  dprintf(k, "#!/posix --args-of\n"); close(k); chmod(F("s"), 0755);
  if ((pid = fork()) == 0) {
    char * av[] = { "px-s", NULL };
    chdir("/tmp");
    execv("./px-s", av);
    _exit(1);
  }
  check("execv of ./script: its path as given", status_of(pid) == 7);
  remove(F("s"));

  /* and a program's argument that is its own whole path stays so */
  if ((pid = fork()) == 0) {
    char * av[] = { "posix", "--args-is", "/posix", NULL };
    chdir("/");
    execv("./posix", av);
    _exit(1);
  }
  check("  a program's own path as its argument: as it was", status_of(pid) == 7);
  /* the same of a native package's command ("#!!PROGRAM ARGS"), and of the
     shell with no file: the caller's strings are the caller's, and their
     addresses too (static ones, not malloc's) */
  {
    static char cmd[] = "/tmp/px-cmd", sh[] = "/bin/sh";
    char * av[] = { cmd, cmd, NULL }, * sv[] = { sh, sh, NULL }, out[64] = "";
    posix_spawn_file_actions_t fa;
    int p[2];
    k = open(cmd, O_CREAT | O_TRUNC | O_WRONLY, 0755);
    dprintf(k, "#!!/posix --args-cmd one\n"); close(k); chmod(cmd, 0755);
    ok = posix_spawn(&pid, cmd, NULL, NULL, av, environ) == 0 && status_of(pid) == 7;
    check("  a package's command given its own path: as it was", ok && av[1] == cmd && !strcmp(cmd, "/tmp/px-cmd"));
    if ((pid = fork()) == 0) { execv(cmd, av); _exit(1); }
    check("  the same through execv", status_of(pid) == 7);
    remove(cmd);
    /* sh, told to read a file called /bin/sh: whatever it answers, it ends */
    pipe(p); posix_spawn_file_actions_init(&fa); posix_spawn_file_actions_adddup2(&fa, p[1], 1); posix_spawn_file_actions_adddup2(&fa, p[1], 2);
    ok = posix_spawn(&pid, sh, &fa, NULL, sv, environ) == 0; close(p[1]);
    while (ok && read(p[0], out, sizeof out) > 0) ;
    close(p[0]); if (ok) waitpid(pid, &st, 0);
    check("  sh given /bin/sh: our string as it was", ok && sv[1] == sh && !strcmp(sh, "/bin/sh"));
    { char * m = malloc(40), * q = malloc(40); ok = m && q && m != q; free(q); free(m); }
    check("  and malloc's lists whole", ok);
  }

  /* no terminal at all */
  if ((pid = fork()) == 0) {
    k = open("/dev/null", O_RDWR);
    dup2(k, 0); dup2(k, 1); dup2(k, 2);
    _exit(open("/dev/tty", O_RDWR) == -1 && errno == ENXIO ? 7 : 1);
  }
  st = status_of(pid);
  check("/dev/tty with no terminal: ENXIO", st == 7);

  /* a session's leader opens one: it is its /dev/tty, before it is on 0, 1
     or 2 (xterm's child, started with its output to a file: mynos-7wqy.58) */
  if ((pid = fork()) == 0) {
    int m = posix_openpt(O_RDWR | O_NOCTTY), t, u;
    char name[32];
    k = open("/dev/null", O_RDWR);
    dup2(k, 0); dup2(k, 1); dup2(k, 2);
    if (m < 0 || grantpt(m) || unlockpt(m) || !ptsname(m)) _exit(1);
    strcpy(name, ptsname(m));
    if (setsid() != getpid()) _exit(2);
    if ((t = open(name, O_RDWR | O_NOCTTY)) < 0 || open("/dev/tty", O_RDWR) != -1 || errno != ENXIO) _exit(3);
    if ((u = open(name, O_RDWR)) < 0 || (k = open("/dev/tty", O_RDWR)) < 0) _exit(4);
    if (!isatty(k) || !ttyname(k) || strcmp(ttyname(k), name)) _exit(5);
    if ((pid = fork()) == 0) {             /* a child's too, until a session of its own */
      if (open("/dev/tty", O_RDWR) < 0) _exit(1);
      _exit(setsid() == getpid() && open("/dev/tty", O_RDWR) == -1 && errno == ENXIO ? 7 : 2);
    }
    _exit(status_of(pid) == 7 ? 7 : 6);
  }
  st = status_of(pid);
  check("  a terminal opened by a session's leader is its /dev/tty", st == 7);
  if (st != 7) printf("posix: (%d: 3 O_NOCTTY, 4 /dev/tty not opened, 5 another, 6 a child's)\n", st);
}

/* foreign calls (doc/decisions/foreign-calls.md, mynos-n1kt.2): a process
   that asks gets its syscall instructions from outside its range back as
   records, which it answers and resumes; the kernel does not read them.
   Each check in a forked child, whose fault handler is its own (not
   libmynos's signals) */
#if defined(__x86_64__)
static long native51(long op, long a, long b)
{
  long r = 51;
  __asm__ volatile ("int $0x90" : "+a"(r), "+D"(op), "+S"(a), "+d"(b) : : "rcx", "r11", "r8", "r9", "r10", "memory");
  return r;
}
/* a raw Linux call, as Bun makes them: number n, no arguments; in a
   section of its own, outside the program's text (where libmynos is: the
   range a child sets), as Bun's code is outside our libc */
__attribute__((noinline, section("fc_text"))) static long foreign_raw(long n)
{
  long r;
  __asm__ volatile ("syscall" : "=a"(r) : "a"(n) : "rcx", "r11", "memory");
  return r;
}
/* the same, a second copy, in the text: inside the range */
__attribute__((noinline)) static long foreign_raw_in(long n)
{
  long r;
  __asm__ volatile ("syscall" : "=a"(r) : "a"(n) : "rcx", "r11", "memory");
  return r;
}
static volatile unsigned long fc_what, fc_number, fc_rax, fc_addr;
static void fc_handler(struct mynos_fault * r)
{
  fc_what = r->what; fc_number = r->number; fc_rax = r->rax; fc_addr = r->addr;
  r->rax = 4242;                                    /* the answer */
  native51(MYNOS_FAULTS_RESUME, (long)r, 0);
}
/* the child's own: its handler, its range (the program's text, libmynos's
   calls with it, up to fc_text, which the linker puts right after it: etext
   comes after fc_text too); then ends without a foreign call of its own */
extern char __executable_start[];
static void fc_ask(void)
{
  native51(MYNOS_FAULTS_SET, (long)fc_handler, 0);
  native51(MYNOS_FAULTS_FOREIGN, (long)__executable_start, (long)foreign_raw);
}
static void _Noreturn fc_end(int code)
{
  native51(MYNOS_FAULTS_FOREIGN, 0, 0);
  _exit(code);
}
static int fc_child(int (*test)(void))
{
  int st;
  pid_t c = fork();
  if (c == 0) { fc_ask(); fc_end(test()); }
  return c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
static int fc_handed(void)
{
  long r = foreign_raw(999);
  return r == 4242 && fc_what == MYNOS_FAULT_FOREIGN_CALL && fc_number == MYNOS_FOREIGN_SYSCALL &&
         fc_rax == 999 && fc_addr > (unsigned long)foreign_raw && fc_addr < (unsigned long)foreign_raw + 64 ? 7 : 1;
}
static int fc_inside(void)
{
  fc_what = 0;
  return foreign_raw_in(999) != 4242 && fc_what == 0 ? 7 : 1;
}
static int fc_forked(void)
{
  int st;
  pid_t c = fork();
  if (c == 0) fc_end(foreign_raw(999) == 4242 ? 7 : 1);
  return c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) ? WEXITSTATUS(st) : 1;
}
static int fc_spawned(void)
{
  char * av[] = { "/posix", "--foreign", NULL };
  int st;
  pid_t c;
  if (posix_spawn(&c, "/posix", NULL, NULL, av, environ) != 0) return 1;
  return waitpid(c, &st, 0) == c && WIFEXITED(st) ? WEXITSTATUS(st) : 1;
}
/* libmynos's own emulator (MYNOS_FOREIGN=linux's), on a thread: a call,
   then one from a thread-local destructor that runs after the emulator's
   stack was freed (the key made after its key: run after it). The freed
   stack was switched to and the call faulted at its top (mynos-n1kt.5:
   Claude Code, Bun's thread-local destructors) */
void __mynos_foreign_on(void);                    /* faults.c */
static volatile long fc_late = -1;
static pthread_key_t fc_key;
static void fc_late_call(void * v) { (void)v; fc_late = foreign_raw(SYS_getpid); }
static void * fc_thread(void * x)
{
  long a = foreign_raw(SYS_getpid);
  (void)x;
  pthread_key_create(&fc_key, fc_late_call);
  pthread_setspecific(fc_key, (void *)1);
  return (void *)a;
}
static int fc_emulated(void)
{
  pthread_t t;
  void * a = NULL;
  __mynos_foreign_on();
  native51(MYNOS_FAULTS_FOREIGN, (long)__executable_start, (long)foreign_raw);
  if (pthread_create(&t, NULL, fc_thread, NULL) != 0) return 2;
  pthread_join(t, &a);
  return (long)a == getpid() && fc_late == getpid() ? 7 : 1;
}
static int fc_emulated_child(void)
{
  int st;
  pid_t c = fork();
  if (c == 0) fc_end(fc_emulated());
  return c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}
#endif

static void foreign_calls(void)
{
#if defined(__x86_64__)
  check("foreign: one that did not ask: a syscall as before (not handed)", foreign_raw(999) != 4242);
  check("foreign: from outside the range: a record (number, registers), answered", fc_child(fc_handed) == 7);
  check("foreign: from inside the range: run as before", fc_child(fc_inside) == 7);
  check("foreign: a fork keeps the range", fc_child(fc_forked) == 7);
  check("foreign: a spawned program starts without", fc_child(fc_spawned) == 7);
  check("foreign: libmynos's emulator on a thread, a call after its stack was freed (a thread-local destructor's)",
        fc_emulated_child() == 7);
  check("foreign: a range not the caller's refused",
        native51(MYNOS_FAULTS_FOREIGN, 0x10, 0x8) != 0 && native51(MYNOS_FAULTS_FOREIGN, 0, 0) == 0);
#endif
}

/* the bottom of the address space (doc/decisions/higher-half.md): NULL
   and the first 64 KB never mapped, everywhere; on x86-64 (the kernel at
   the top) a program's own from 64 KB, where it asks: MAP_FIXED, a hint,
   kept by fork; unasked, memory still from 1 GB */
static int faults_at(unsigned long a)
{
  int st;
  pid_t c = fork();
  if (c == 0) { volatile char x = *(volatile char *)a; (void)x; _exit(0); }
  return c > 0 && waitpid(c, &st, 0) == c && WIFSIGNALED(st) && WTERMSIG(st) == SIGSEGV;
}

static void low_memory(void)
{
  check("low: a read of NULL faults (SIGSEGV)", faults_at(0));
  check("low: a read at 0xFFF0 faults", faults_at(0xFFF0));
#if defined(__x86_64__)
  {
    void * at = mmap((void *)0x10000, 4096, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    void * below = mmap((void *)0x8000, 4096, PROT_READ | PROT_WRITE,
                        MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    char * img = mmap((void *)0x400000, 16 * 4096, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    void * hinted = mmap((void *)0x800000, 4096, PROT_READ | PROT_WRITE,
                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    void * any = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    int st, i, kept = 1;
    pid_t c;
    check("low: MAP_FIXED at 64 KB, written and read",
          at == (void *)0x10000 && (*(volatile int *)at = 0x5a5a, *(volatile int *)at == 0x5a5a));
    check("low: MAP_FIXED below 64 KB refused", below == MAP_FAILED);
    check("low: MAP_FIXED at 0x400000 (a 32-bit image's place)", img == (char *)0x400000);
    check("low: a hint below 1 GB kept", hinted == (void *)0x800000);
    check("low: unasked memory still from 1 GB",
          any != MAP_FAILED && (unsigned long)any >= 0x40000000UL);
    if (img == (char *)0x400000) {
      for (i = 0; i < 16; i++) img[i * 4096] = (char)(i + 1);
      c = fork();
      if (c == 0) {
        for (i = 0; i < 16; i++) if (img[i * 4096] != (char)(i + 1)) _exit(3);
        img[0] = 99;                          /* its own copy */
        _exit(7);
      }
      for (i = 0; i < 16; i++) if (img[i * 4096] != (char)(i + 1)) kept = 0;
      check("low: fork: the child sees 0x400000's pages, its writes its own",
            c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) && WEXITSTATUS(st) == 7 && kept);
      munmap(img, 16 * 4096);
    }
    if (at != MAP_FAILED) munmap(at, 4096);
    if (hinted != MAP_FAILED) munmap(hinted, 4096);
    if (any != MAP_FAILED) munmap(any, 4096);
    if (below != MAP_FAILED) munmap(below, 4096);
  }
#endif
}

int main(int argc, char ** argv)
{
  if (argc > 1 && argv[1][0] == '-') return as_child(argv);
  if (argc > 1) dir = argv[1];
  dups();
  low_memory();
  foreign_calls();
  numbers();
  names();
  empty_path();
  gone_client();
  small_ones();
  pipes();
  poll_speed();
  files();
  seen();
  open_at_once();
  directories();
  locks();
  contexts();
  locals();
  numbered_dirs();
  passed();
  passed_mapped();
  passed_socket();
  passed_dir();
  many_files();
  image_like();
  mapped_again();
  spawns();
  execs();
  ptys();
  waits();
  others();
  signals();
  masked_waits();
  handler_masks();
  thread_signals();
  self_stops();
  wrong();
  groups();
  shared();
  memfds_left();
  if (tmpfs()) between_processes();
  if (tmpfs()) test_sysvshm();
  if (tmpfs()) perls();
  if (tmpfs()) waits_cut();
  nameless();
  folders();
  interfaces();
  if (tmpfs()) many();
  remove(F("a")); remove(F("b")); remove(F("c"));
  fprintf(stderr, failures ? "posix: SOME CHECKS FAILED (%s)\n" : "posix: all checks passed (%s)\n", dir);
  return failures != 0;
}
