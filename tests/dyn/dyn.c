/* A dynamic program's checks (doc/decisions/loader.md): dyn checks; the
   same file, static, is "plain". With an argument it is a child:
     quit           ends at once (the start's cost)
     child ...      says what it was given */
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <mynos.h>

extern char ** environ;
int program_value = 42;
static int failed;
static __thread int mine = 7;
static volatile sig_atomic_t usr1;
static void on_usr1(int sig) { (void)sig; usr1++; }

static void check(const char * what, int ok)
{
  printf("dyn: %-52s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failed++;
}

static int child(int argc, char ** argv)
{
  char b[16] = "";
  int ok = argc == 4 && !strcmp(argv[2], "a b") && !strcmp(argv[3], "") && !getenv("MYNOS_EXEC") &&
    !getenv("LD_PRELOAD") && !getenv("LD_LIBRARY_PATH") && getenv("DYN") && !strcmp(getenv("DYN"), "yes");
  if (read(0, b, 5) != 5 || strcmp(b, "given")) ok = 0;
  return ok ? 33 : 34;
}

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

/* the middle of 15 starts, in ms */
static double start_cost(const char * path)
{
  double t[15];
  int i, j, st;
  for (i = 0; i < 15; i++) {
    char * argv[] = { (char *)path, "quit", NULL };
    double from = now();
    int pid = mynos_spawn(path, argv, NULL);
    if (pid < 0 || waitpid(pid, &st, 0) != pid || !WIFEXITED(st) || WEXITSTATUS(st) != 3) return -1;
    t[i] = now() - from;
    for (j = i; j > 0 && t[j] < t[j - 1]; j--) { double x = t[j]; t[j] = t[j - 1]; t[j - 1] = x; }
  }
  return t[7];
}

/* execve, n times over: a dynamic program and a static one in turn, each
   with a file mapped, its pages read and written; 33 at the end */
/* a program just started: fork, then a read of a pipe that waits for the
   child, and calls to services. 0 if all went well */
static int forked_status = 7;         /* (the program's data: a page of the file) */
static int fork_then_wait(void)
{
  int q[2], i, bad = 0;
  pid_t pid;
  struct stat sb;
  char c = 0;
  if (pipe(q) != 0) return 2;
  if ((pid = fork()) == 0) { usleep(300000); _exit(write(q[1], "w", 1) == 1 ? 0 : 1); }
  close(q[1]);
  if (read(q[0], &c, 1) != 1 || c != 'w') { printf("dyn: (the read after a fork: %s)\n", strerror(errno)); bad |= 4; }
  for (i = 0; i < 20; i++) if (stat("/tmp", &sb) != 0) { if (!(bad & 8)) printf("dyn: (a stat after a fork: %s)\n", strerror(errno)); bad |= 8; }
  if (waitpid(pid, &forked_status, 0) != pid) { printf("dyn: (waitpid into the program's data, after a fork: %s)\n", strerror(errno)); bad |= 16; }
  return bad;
}

static int again(int n, const char * me)
{
  const char * next = n & 1 ? "/plain" : "/dyn/dyn";
  char left[12], pid[12], * argv[] = { (char *)next, "again", left, pid, NULL };
  int fd = open("/lib/libc.mynos.2.so", O_RDONLY), i;
  char * m = mmap(NULL, 64 * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0), b[4];
  if (me && atoi(me) != getpid()) return 35;
  if (m == MAP_FAILED) return 36;
  for (i = 0; i < 64; i++) {
    if (pread(fd, b, 4, i * 4096L) != 4 || memcmp(m + i * 4096, b, 4)) return 37;
    if (i & 1) m[i * 4096] ^= 0x55;
  }
  for (i = 1; i < 64; i += 2)
    if (pread(fd, b, 1, i * 4096L) != 1 || m[i * 4096] != (b[0] ^ 0x55)) return 38;
  close(fd);
  if (n == 0) return 33;
  sprintf(left, "%d", n - 1);
  sprintf(pid, "%d", getpid());
  execv(next, argv);
  printf("dyn: (%d left: %s: %s)\n", n, next, strerror(errno));
  fflush(stdout);
  return 39;
}

#ifndef PLAIN
extern int greet_ready;

/* a thread that runs while a library with thread-local data is loaded, then
   calls into it */
static int (* volatile more_calls)(void);
static volatile int up, leave;
static void * waiting(void * arg)
{
  int n = 0;
  up = 1;
  while (!more_calls && !leave) usleep(1000);
  if (more_calls) { more_calls(); n = more_calls(); }
  return (void *)(long)n;
}
extern __thread int greet_count;
extern int greet_calls;
int greet(const char *, char *, int);

static void * thread(void * a)
{
  char b[40];
  (void)a;
  mine++;
  greet("t", b, sizeof b);
  return (void *)(long)(mine == 8 && greet_count == 6);
}

/* the libc's own thread-local data in another thread (mynos-7wqy.39): a
   file opened through the link, 1 if read */
static int through_link(void)
{
  char b[4] = { 0 };
  int fd = open("/tmp/dyn-link", O_RDONLY), ok = fd >= 0 && read(fd, b, 4) == 4 && b[1] == 'E';
  if (fd >= 0) close(fd);
  return ok;
}
static volatile int link_go;
static void * link_later(void * a) { (void)a; while (!link_go) usleep(1000); return (void *)(long)through_link(); }
static void * link_and_more(void * c) { return (void *)(long)(through_link() && ((int (*)(void))c)() == 101); }

/* fixed_race's threads: memory of their own, written, looked at, left */
static volatile int race_over, race_bad;
static void * own_memory(void * v)
{
  unsigned char tag = (unsigned char)(long)v;
  while (!race_over) {
    unsigned char * m = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    int i;
    if (m == MAP_FAILED) { race_bad = 2; break; }
    memset(m, tag, 65536);
    for (i = 0; i < 65536; i += 4096) if (m[i] != tag || m[i + 4095] != tag) race_bad = 3;
    munmap(m, 65536);
  }
  return NULL;
}

static int fixed_race(void)
{
  pthread_t t[4];
  char * at = mmap(NULL, 65536, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  int fd = open("/lib/libc.mynos.2.so", O_RDONLY), i;
  time_t end = time(NULL) + 4;
  if (at == MAP_FAILED || fd < 0) return 4;
  for (i = 0; i < 4; i++) pthread_create(&t[i], NULL, own_memory, (void *)(long)(i + 1));
  /* (four seconds at most: on one processor each mapping waits for the four
     threads' turns at every message to pagerd, 0.7 s, and the first shows it) */
  for (i = 0; i < 400 && !race_bad && time(NULL) < end; i++) {
    char * m = mmap(at, 65536, PROT_READ, MAP_PRIVATE | MAP_FIXED, fd, (i & 1) * 4096);
    if (m != at || (!(i & 1) && memcmp(m, "\177ELF", 4))) { race_bad = 5; break; }
  }
  race_over = 1;
  for (i = 0; i < 4; i++) pthread_join(t[i], NULL);
  return race_bad;
}

int main(int argc, char ** argv)
{
  char b[64];
  void * r = NULL, * h;
  pthread_t t;
  int fd, st, p[2], pid;
  if (argc > 1 && !strcmp(argv[1], "quit")) return 3;
  if (argc > 1 && !strcmp(argv[1], "child")) return child(argc, argv);
  if (argc > 1 && !strcmp(argv[1], "forkwait")) return fork_then_wait();
  if (argc > 3 && !strcmp(argv[1], "again")) return again(atoi(argv[2]), argv[3]);

  check("it runs, by its own name", argc == 1 && strstr(argv[0], "dyn") != NULL);
  check("a library's constructor ran", greet_ready == 1);
  check("a call into it, and its view of our data", greet("you", b, sizeof b) == 12 && !strcmp(b, "hello you 42"));
  check("its atomic operations", greet_calls == 1);
  check("thread-local data, ours and its", mine == 7 && greet_count == 6);
  check("a thread, with its own", pthread_create(&t, NULL, thread, NULL) == 0 && pthread_join(t, &r) == 0 && r != NULL && mine == 7);
  { char * m = malloc(3 << 20); check("malloc", m != NULL); if (m) { memset(m, 1, 3 << 20); free(m); } }

  /* (the thread sets up: its 1 is not to be written over with the call's 0) */
  if (pthread_create(&t, NULL, waiting, NULL) != 0) up = 1;
  while (!up) usleep(1000);
  h = dlopen("libmore.so", RTLD_NOW);
  if (!h) printf("dyn: %s\n", dlerror());
  { int (*f)(int) = h ? (int (*)(int))dlsym(h, "more") : NULL; if (f && f(20) != 41) printf("dyn: more(20) is %d\n", f(20)); check("dlopen, dlsym", f && f(20) == 41); }
  { int (*c)(void) = h ? (int (*)(void))dlsym(h, "more_calls") : NULL;
    int first = c ? c() : 0;
    more_calls = c; leave = 1;
    check("its thread-local data, in a thread older than it", pthread_join(t, &r) == 0 && first == 101 && (long)r == 102); }
  check("dlclose", h && dlclose(h) == 0);
  check("dlopen of what is not there", dlopen("libnothing.so", RTLD_NOW) == NULL && dlerror() != NULL);

  { /* mmap at an address: a piece of a mapping replaced */
    int i, ok = 0; char * m;
    fd = open("/tmp/dyn-map", O_RDWR | O_CREAT | O_TRUNC, 0600);
    for (i = 0; i < 3; i++) { char page[4096]; memset(page, 'a' + i, sizeof page); if (write(fd, page, sizeof page) != sizeof page) break; }
    m = mmap(NULL, 3 * 4096, PROT_READ, MAP_PRIVATE, fd, 0);
    if (m != MAP_FAILED && m[4096] == 'b' &&
        mmap(m + 4096, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_FIXED, fd, 2 * 4096) == m + 4096) {
      m[4097] = 'z';
      ok = m[0] == 'a' && m[4096] == 'c' && m[4097] == 'z' && m[8192] == 'c' && m[8193] == 'c';
    }
    if (!ok && m != MAP_FAILED) printf("dyn: %d: %c %c %c %c %c\n", errno, m[0], m[4096], m[4097], m[8192], m[8193]);
    check("mmap of a file over a piece of a mapping", ok);
    check("munmap", m != MAP_FAILED && munmap(m, 3 * 4096) == 0);
    close(fd); unlink("/tmp/dyn-map");
  }

  { /* a fork's child that outlives its parent at once, its program's pages
       the parent's mappings (orphan.c, mynos-m3mx.3) */
    char * av[] = { "/dyn/orphan", NULL }, got[64] = "";
    int i, n = -1, wrong = -1;
    unlink("/tmp/orphan.txt");
    if (posix_spawn(&pid, av[0], NULL, NULL, av, environ) == 0) waitpid(pid, &st, 0);
    for (i = 0; i < 300 && (fd = open("/tmp/orphan.txt", O_RDONLY)) < 0; i++) usleep(50000);
    if (fd >= 0) { if (read(fd, got, sizeof got - 1) > 0) sscanf(got, "pages %d wrong %d", &n, &wrong); close(fd); }
    if (wrong != 0) printf("dyn: (orphan: %s)\n", fd >= 0 ? got : "no answer");
    check("a fork's child alone: its program's pages", n > 10 && wrong == 0);
    unlink("/tmp/orphan.txt");
  }

  pid = fork();
  if (pid == 0) _exit(greet("x", b, sizeof b) == 10 && greet_count == 7 ? 21 : 22);
  check("fork", pid > 0 && waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 21);

  /* calls to services right after a fork, one waiting for long, in a
     program just started: the kernel writes their answers after the
     wait, into libmynos's records, which were in the pages of the loaded
     objects (malloc had the rest of their last page) that the fork made
     the pager's to copy: the kernel's copy failed, and the call with it,
     EIO (Wine's first process, mynos-m3mx.18) */
  {
    int i, fails = 0;
    for (i = 0; i < 5; i++) {
      char * av[] = { argv[0], "forkwait", NULL };
      if ((pid = fork()) == 0) { execv(argv[0], av); _exit(30); }
      if (pid < 0 || waitpid(pid, &st, 0) != pid || !WIFEXITED(st) || WEXITSTATUS(st) != 0) {
        fails++;
        printf("dyn: (forkwait: %d)\n", pid > 0 && WIFEXITED(st) ? WEXITSTATUS(st) : -1);
      }
    }
    check("a program just started: a fork, a read that waits, calls to services (5 times)", fails == 0);
  }

  if (pipe(p) == 0) {
    posix_spawn_file_actions_t fa;
    char * av[] = { argv[0], "child", "a b", "", NULL };
    char * ev[] = { "DYN=yes", "LD_PRELOAD=/tmp/evil.so", "LD_LIBRARY_PATH=/tmp", NULL };
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_adddup2(&fa, p[0], 0);
    st = posix_spawn(&pid, argv[0], &fa, NULL, av, ev);
    if (write(p[1], "given", 5) != 5) st = -1;
    check("a dynamic child: arguments, variables, its input", st == 0 && waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 33);
    close(p[0]); close(p[1]);
  }
  {
    /* (where the time goes: the parts of a start, each alone) */
    double t0 = now(), t1, t2; int i; char * m;
    for (i = 0; i < 20; i++) close(open("/lib/libc.mynos.2.so", O_RDONLY));
    t1 = now();
    fd = open("/lib/libc.mynos.2.so", O_RDONLY);
    for (i = 0; i < 20; i++) { m = mmap(NULL, 64 * 4096, PROT_READ, MAP_PRIVATE, fd, 0); munmap(m, 64 * 4096); }
    t2 = now();
    printf("dyn: open and close %.2f ms, mmap and munmap %.2f ms\n", (t1 - t0) / 20, (t2 - t1) / 20);
    m = mmap(NULL, 64 * 4096, PROT_READ, MAP_PRIVATE, fd, 0);
    t0 = now(); for (i = 0; i < 64; i++) st += m[i * 4096]; t1 = now();
    printf("dyn: 64 pages read, one after the other %.2f ms\n", t1 - t0);
    munmap(m, 64 * 4096);
    m = mmap(NULL, 64 * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0);
    t0 = now(); for (i = 0; i < 64; i += 4) m[i * 4096] = 1; t1 = now();
    printf("dyn: 16 pages written %.2f ms\n", t1 - t0);
    munmap(m, 64 * 4096); close(fd);
    if ((i = fork()) == 0) _exit(again(40, NULL));
    waitpid(i, &st, 0);
    check("execve: static and dynamic in turn, 40 times", WIFEXITED(st) && WEXITSTATUS(st) == 33);
    if (!WIFEXITED(st) || WEXITSTATUS(st) != 33) printf("dyn: (its status: %x)\n", st);
    double plain = start_cost("/plain"), dyn = start_cost(argv[0]);
    printf("dyn: a start, with its end: static %.2f ms, dynamic %.2f ms\n", plain, dyn);
    check("started 15 times", plain >= 0 && dyn >= 0);     /* (0: under the clock's millisecond, with KVM) */
  }
  {
    /* libc.mynos.2.so's own thread-local data, libmynos's __thread (a link
       met on a path, a thread's signal mask, its alternate stack), which
       musl's loader gave no room before mynos-7wqy.39 */
    static char alt[16384];
    stack_t ss = { .ss_sp = alt, .ss_size = sizeof alt }, was;
    char b[4] = { 0 };
    double end;
    int sfd, pid, st2;
    pthread_t before, after;
    void * rb = NULL, * ra = NULL, * h2;
    symlink("/lib/libc.mynos.2.so", "/tmp/dyn-link");
    sfd = open("/tmp/dyn-link", O_RDONLY);
    check("open through a symbolic link", sfd >= 0 && read(sfd, b, 4) == 4 && b[1] == 'E');
    if (sfd >= 0) close(sfd);
    /* a thread made before a dlopen of a library with TLS of its own, one
       made after it (its module after the libc's), a fork's child, and a
       program with no TLS of its own */
    if (pthread_create(&before, NULL, link_later, NULL) != 0) link_go = 1;
    h2 = dlopen("libmore.so", RTLD_NOW);
    link_go = 1;
    if (h2 && pthread_create(&after, NULL, link_and_more, dlsym(h2, "more_calls")) == 0) pthread_join(after, &ra);
    pthread_join(before, &rb);
    check("the libc's TLS in a thread before a dlopen, and in one after", rb == (void *)1 && ra == (void *)1);
    if (h2) dlclose(h2);
    if ((pid = fork()) == 0) _exit(through_link() ? 0 : 1);
    check("in a fork's child", pid > 0 && waitpid(pid, &st2, 0) == pid && WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
    {
      char * av[] = { "/dyn/notls", "/tmp/dyn-link", NULL };
      st2 = -1;
      if (posix_spawn(&pid, av[0], NULL, NULL, av, NULL) == 0) waitpid(pid, &st2, 0);
      check("a program with no TLS of its own: a link, a handler, sigaltstack", WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
      if (!WIFEXITED(st2) || WEXITSTATUS(st2) != 0) printf("dyn: (notls: %x)\n", st2);
    }
    {
      /* the same built for fixed addresses (ET_EXEC at 0x400000): mapped
         there by ld-mynos where the low half is the programs' (x86-64:
         doc/decisions/higher-half.md), refused cleanly where it is the
         kernel's (mynos-n1kt.1) */
      char * av[] = { "/dyn/fixed", "/tmp/dyn-link", NULL };
#if defined(__x86_64__)
      int want = 0;
#else
      int want = 127;
#endif
      st2 = -1;
      if (posix_spawn(&pid, av[0], NULL, NULL, av, NULL) == 0) waitpid(pid, &st2, 0);
      check(want ? "a fixed-address program (ET_EXEC): refused, its addresses the kernel's"
                 : "a fixed-address program (ET_EXEC at 0x400000): a link, a handler, sigaltstack",
            WIFEXITED(st2) && WEXITSTATUS(st2) == want);
      if (!WIFEXITED(st2) || WEXITSTATUS(st2) != want) printf("dyn: (fixed: %x)\n", st2);
    }
    unlink("/tmp/dyn-link");
    {
      char * av[] = { "/dyn/bigtls", NULL };
      st2 = -1;
      mkdir("/tmp/dyn-lib", 0755);
      symlink("/dyn/libgreet.so", "/tmp/dyn-lib/libgreet.so");
      if (posix_spawn(&pid, av[0], NULL, NULL, av, NULL) == 0) waitpid(pid, &st2, 0);
      check("a program with much TLS of its own, its library a link", WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
      if (!WIFEXITED(st2) || WEXITSTATUS(st2) != 0) printf("dyn: (bigtls: %x)\n", st2);
      unlink("/tmp/dyn-lib/libgreet.so"); rmdir("/tmp/dyn-lib");
    }
    signal(SIGUSR1, on_usr1);
    if ((pid = fork()) == 0) { usleep(50000); kill(getppid(), SIGUSR1); _exit(0); }
    for (end = now() + 3000; !usr1 && now() < end; ) ;
    waitpid(pid, &st2, 0);
    check("a handler in the signal thread", usr1 == 1);
    check("sigaltstack", sigaltstack(&ss, NULL) == 0 && sigaltstack(NULL, &was) == 0 && was.ss_sp == alt);
  }
  {
    /* signals sent to a thread in a dynamic program (thdyn.c), and under
       load (tests/smp/thsig.c built dynamically, 8 s): mynos-m3mx.9, x86-64;
       AArch64 and thdyn on the i386 too, mynos-m3mx.12 (where one does not
       run it says so and passes) */
    char * a1[] = { "/dyn/thdyn", NULL }, * a2[] = { "/dyn/thsig", "8", NULL };
    int pid, st2 = -1;
    if (posix_spawn(&pid, a1[0], NULL, NULL, a1, NULL) == 0) waitpid(pid, &st2, 0);
    check("signals sent to a thread (thdyn)", WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
    st2 = -1;
    if (posix_spawn(&pid, a2[0], NULL, NULL, a2, NULL) == 0) waitpid(pid, &st2, 0);
    check("the same under load, 8 s (thsig)", WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
    /* a flood of the process's own signals, through the kernel, for the
       signal thread (mynos-ao2r: its handlers nested until its stack ended) */
    {
      char * a3[] = { "/dyn/thsig", "8", "kill", NULL };
      st2 = -1;
      if (posix_spawn(&pid, a3[0], NULL, NULL, a3, NULL) == 0) waitpid(pid, &st2, 0);
      check("the process's signals, a flood, 8 s (thsig kill)", WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
    }
  }
  {
    /* a file mapped where something is (MAP_FIXED: a library's segments),
       while other threads take and leave memory: nobody is given that range
       for a moment (mynos-7wqy.51: Perl's threads loading IO.so together). In
       a child: before, it was killed */
    int st2 = -1, pid;
    if ((pid = fork()) == 0) _exit(fixed_race());
    waitpid(pid, &st2, 0);
    check("a file mapped in place, other threads' memory whole", WIFEXITED(st2) && WEXITSTATUS(st2) == 0);
  }
  printf(failed ? "dyn: %d checks FAILED\n" : "dyn: all checks passed\n", failed);
  return failed != 0;
}
#else
int main(int argc, char ** argv) { (void)start_cost; (void)check; (void)on_usr1; (void)fork_then_wait; return argc > 1 && !strcmp(argv[1], "quit") ? 3 :
    argc > 3 && !strcmp(argv[1], "again") ? again(atoi(argv[2]), argv[3]) : child(argc, argv); }
#endif
