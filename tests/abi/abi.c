/* Checks for the system call fixes made while porting to gcc 14.
   Run it as a MyNOS module (see tools/run-tests.sh). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <time.h>
#include <mynos.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <sys/utsname.h>
#include <sys/auxv.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sched.h>
#include <signal.h>
#include <sys/syscall.h>

static int failures = 0;

/* a new thread's TLS starts as the program's image says: zeros here. The
   kernel's auxiliary vector was empty, musl found no PT_TLS and took the
   TLS block as empty: a new thread's TLS lay on its stack's top, where
   pthread_create writes (Gfx's clip, read as on, drew nothing) */
static __thread long tls_zeros[16];
#ifdef __aarch64__
/* what AT_HWCAP tells must run here: each told group used once, its result
   known (one told wrongly is an illegal instruction) (mynos-3709) */
static int features_work(void)
{
  unsigned long cap = getauxval(AT_HWCAP);
  int ok = (cap & 3) == 3;                              /* FP, ASIMD: always */
  if (cap & (1ul << 3)) {                               /* AES: SubBytes(0) */
    unsigned long v;
    __asm__ (".arch_extension crypto\n movi v0.16b, #0\n movi v1.16b, #0\n"
             "aese v0.16b, v1.16b\n mov %0, v0.d[0]" : "=r"(v) : : "v0", "v1");
    ok = ok && v == 0x6363636363636363ul;
  }
  if (cap & (1ul << 4)) {                               /* PMULL: 3 x 3, no carries */
    unsigned long v;
    __asm__ (".arch_extension crypto\n movi v0.2d, #0\n mov v0.d[0], %1\n"
             "pmull v0.1q, v0.1d, v0.1d\n mov %0, v0.d[0]" : "=r"(v) : "r"(3ul) : "v0");
    ok = ok && v == 5;
  }
  if (cap & (1ul << 6)) {                               /* SHA-256: the schedule of zeros */
    unsigned long v;
    __asm__ (".arch_extension crypto\n movi v0.16b, #0\n movi v1.16b, #0\n"
             "sha256su0 v0.4s, v1.4s\n mov %0, v0.d[0]" : "=r"(v) : : "v0", "v1");
    ok = ok && v == 0;
  }
  if (cap & (1ul << 7)) {                               /* CRC32 of a 0 byte from ~0 */
    unsigned int v;
    __asm__ (".arch_extension crc\n crc32b %w0, %w1, wzr" : "=r"(v) : "r"(~0u));
    ok = ok && v == 0x2DFD1072u;
  }
  if (cap & (1ul << 8)) {                               /* LSE */
    unsigned long m = 40, was;
    __asm__ (".arch_extension lse\n ldaddal %2, %0, %1" : "=&r"(was), "+Q"(m) : "r"(2ul) : "memory");
    ok = ok && was == 40 && m == 42;
  }
  if (cap & (1ul << 20)) {                              /* the dot product: 4 of 2 x 3 */
    unsigned int v;
    __asm__ (".arch_extension dotprod\n movi v0.4s, #0\n movi v1.16b, #2\n movi v2.16b, #3\n"
             "udot v0.4s, v1.16b, v2.16b\n mov %w0, v0.s[0]" : "=r"(v) : : "v0", "v1", "v2");
    ok = ok && v == 24;
  }
  printf("abi: AT_HWCAP %lx, AT_HWCAP2 %lx\n", cap, getauxval(AT_HWCAP2));
  return ok;
}
#endif

static void * tls_reader(void * unused) {
  long n = 0;
  int i;
  for (i = 0; i < 16; i++) if (tls_zeros[i]) n++;
  return (void *)n;
}

/* raw Linux system call with no arguments */
#if defined(__aarch64__)
static long linux_syscall0(long n) {
  register long x8 __asm__("x8") = n;
  register long x0 __asm__("x0");
  __asm__ volatile ("svc #0" : "=r"(x0) : "r"(x8) : "memory");
  return x0;
}
/* raw Linux system call with three arguments */
static long linux_syscall3(long n, long a, long b, long c) {
  register long x8 __asm__("x8") = n;
  register long x0 __asm__("x0") = a;
  register long x1 __asm__("x1") = b;
  register long x2 __asm__("x2") = c;
  __asm__ volatile ("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2) : "memory");
  return x0;
}
#define NR_gettid 178
#define NR_uname 160
#elif defined(__x86_64__)
static long linux_syscall0(long n) {
  long ret;
  __asm__ volatile ("syscall" : "=a"(ret) : "a"(n) : "rcx", "r11", "memory");
  return ret;
}
#define NR_gettid 186
#define NR_uname 63
#else
static long linux_syscall0(long n) {
  long ret = n;
  __asm__ volatile ("int $0x80" : "+a"(ret) : : "memory");
  return ret;
}
#define NR_gettid 224
#define NR_uname 122
#endif

static void check(const char * what, int ok) {
  printf("abi: %-40s %s\n", what, ok ? "ok" : "FAIL");
  if (!ok) failures++;
}

/* a long message's pages are copy-on-write in the sender and the
   receiver: a write by the kernel into the sender's buffer (a system call
   that returns a value there) must not reach the message (mynos-bvz) */
static char cow_buf[8192] __attribute__((aligned(4096)));
static int cow_port, cow_sem, cow_ok = -1;

/* a message larger than the receiver's free linear space is refused, not
   mapped into the kernel's memory (mynos-py9); the i386 only, below */
#if !defined(__x86_64__) && !defined(__aarch64__)
static int big_port, big_sem;

static void * big_listener(void * unused) {
  int ch = mynos_listenPort(big_port);
  mynos_P(big_sem);
  if (ch >= 0) mynos_freeChannel(ch);
  return NULL;
}
#endif

/* a thread waiting in recv is woken when the other end is freed
   (mynos-3bb) */
static int wake_port, wake_result = 1, wake_done;

static void * wake_waiter(void * unused) {
  mynos_msg_t * msg;
  int ch = mynos_listenPort(wake_port);
  wake_result = mynos_recv(ch, &msg, 0, 0);      /* no timeout */
  mynos_freeChannel(ch);
  wake_done = 1;
  return NULL;
}

/* a live connector, after one that ended in the queue (mynos-blv); it
   keeps its end until the listener has looked at the channel (on several
   processors it would free it at once) */
static int queue_port, queue_sem;

static void * queue_connector(void * unused) {
  int ch = mynos_connectToPort(queue_port);
  mynos_P(queue_sem);
  if (ch >= 0) mynos_freeChannel(ch);
  return NULL;
}

static void * cow_receiver(void * unused) {
  mynos_msg_t * msg;
  int ch = mynos_listenPort(cow_port), i;
  if (ch < 0 || mynos_recv(ch, &msg, 0, 0) < 0) return NULL;
  mynos_P(cow_sem);                       /* the sender has written */
  cow_ok = msg->size == sizeof cow_buf;
  for (i = 0; i < (int)sizeof cow_buf; i++)
    if (((char *)msg->start)[i] != 'x') cow_ok = 0;
  mynos_freeMsg(&msg);
  mynos_freeChannel(ch);
  return NULL;
}


/* the external pager (mynos-vzp): this program is its own pager, in a
   thread; the pages it gives hold their token in the first word, and a
   letter of it in the rest */
#define FAIL_TOKEN 500          /* answered with no page */
#define SLOW_TOKEN 300          /* answered after 200 ms */
static volatile int pager_stop, pager_served;
static int pager_sem;
/* a page taken back (evicted), given again as it was */
static unsigned char saved_page[4096];
static volatile unsigned saved_token = 0xFFFFFFFF;

static void * pager_thread(void * unused) {
  char * page = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  mynos_pager_fault_t f;
  while (1) {
    mynos_P(pager_sem);
    if (pager_stop) break;
    while (mynos_pagerNext(&f) == 1) {
      pager_served++;
      if (f.token == FAIL_TOKEN) { mynos_pagerSupply(f.pid, (void *)f.addr, NULL); continue; }
      if (f.token == saved_token) {
        memcpy(page, saved_page, 4096);
        mynos_pagerSupply(f.pid, (void *)f.addr, page);
        continue;
      }
      if (f.token == SLOW_TOKEN) mynos_sleep(200000);
      memset(page, 'A' + f.token % 26, 4096);
      *(unsigned *)page = f.token;
      mynos_pagerSupply(f.pid, (void *)f.addr, page);
    }
  }
  return NULL;
}

static volatile unsigned slow_seen[2];
static char * slow_region;
static void * slow_reader(void * i) {
  slow_seen[(long)i] = *(volatile unsigned *)slow_region;
  return NULL;
}

/* a page's first word, read in a child: its exit status, 255 if killed */
static int child_reads(volatile unsigned * at, unsigned * value) {
  int st = 0;
  pid_t pid = fork();
  if (pid == 0) _exit(*at == *value ? 0 : 1);
  waitpid(pid, &st, 0);
  return WIFEXITED(st) ? WEXITSTATUS(st) : 255;
}

static void pager_checks(void) {
  char * r, * w;
  pthread_t t, s1, s2;
  int st, served;
  unsigned v;

  /* the pager ends while a process waits for its page: that process ends
     (C waits for a page of a region that P, the pager, gives it) */
  {
    int port1 = mynos_allocPort(), port2 = mynos_allocPort(), ch1, ch2;
    pid_t c, p;
    mynos_msg_t * m;
    if ((c = fork()) == 0) {
      int ch = mynos_connectToPort(port2);
      volatile char * at;
      if (mynos_recv(ch, &m, 0, 0) < 0) _exit(2);
      at = *(char **)m->start;
      (void)*at;                        /* waits; the pager never answers */
      _exit(0);
    }
    if ((p = fork()) == 0) {
      int ch = mynos_connectToPort(port1);
      char * at;
      if (mynos_pagerRegister() < 0) _exit(2);
      at = mynos_pagerRegion(c, 1, 900, 0);
      mynos_send(ch, &at, sizeof at, 0);
      mynos_sleep(300000);              /* C is waiting by now */
      _exit(at ? 0 : 3);
    }
    ch1 = mynos_listenPort(port1);
    ch2 = mynos_listenPort(port2);
    if (mynos_recv(ch1, &m, 0, 0) >= 0) {
      mynos_send(ch2, m->start, m->size, 0);
      mynos_freeMsg(&m);
    }
    waitpid(c, &st, 0);
    check("pager: its end ends who waits for it", WIFSIGNALED(st));
    waitpid(p, &st, 0);
    check("pager: a region of another process", WIFEXITED(st) && WEXITSTATUS(st) == 0);
    mynos_freeChannel(ch1); mynos_freeChannel(ch2);
    mynos_freePort(port1); mynos_freePort(port2);
  }

  pager_sem = mynos_pagerRegister();
  check("pager: register", pager_sem >= 0);
  if (pager_sem < 0) return;
  pthread_create(&t, NULL, pager_thread, NULL);

  r = mynos_pagerRegion(getpid(), 4, 100, 0);
  check("pager: a region", r != NULL);
  if (r == NULL) return;
  v = *(volatile unsigned *)(r + 2 * 4096);
  check("pager: a page given at its first use",
        v == 102 && r[2 * 4096 + 100] == 'A' + 102 % 26 && pager_served == 1);
  v = *(volatile unsigned *)(r + 2 * 4096 + 8);
  check("pager: once given, no more faults", pager_served == 1);
  v = 103;
  check("pager: a child asks too (fork keeps the region)",
        child_reads((volatile unsigned *)(r + 3 * 4096), &v) == 0 && pager_served == 2);
  {
    pid_t pid = fork();
    if (pid == 0) { r[0] = 1; _exit(0); }          /* read-only */
    waitpid(pid, &st, 0);
    check("pager: a write to a read-only region ends the process",
          WIFSIGNALED(st) && pager_served == 2);
  }
  {
    char * f = mynos_pagerRegion(getpid(), 1, FAIL_TOKEN, 0);
    v = FAIL_TOKEN;
    check("pager: no page given ends the process",
          f && child_reads((volatile unsigned *)f, &v) == 255);
  }
  w = mynos_pagerRegion(getpid(), 2, 200, 1);
  if (w) w[4096 + 5] = 'z';
  check("pager: a writable region", w && *(unsigned *)(w + 4096) == 201 &&
        w[4096 + 5] == 'z' && w[4096 + 6] == 'A' + 201 % 26);
  slow_region = mynos_pagerRegion(getpid(), 1, SLOW_TOKEN, 0);
  served = pager_served;
  pthread_create(&s1, NULL, slow_reader, (void *)0);
  pthread_create(&s2, NULL, slow_reader, (void *)1);
  pthread_join(s1, NULL); pthread_join(s2, NULL);
  check("pager: two threads, one page asked once",
        slow_seen[0] == SLOW_TOKEN && slow_seen[1] == SLOW_TOKEN && pager_served == served + 1);
  {
    pid_t pid = fork();
    if (pid == 0) _exit(mynos_pagerRegister() == MYNOS_ERR_BUSY ? 0 : 1);
    waitpid(pid, &st, 0);
    check("pager: one at a time", WIFEXITED(st) && WEXITSTATUS(st) == 0);
  }
  check("pager: munmap a region", munmap(r, 4 * 4096) == 0);

  /* a page used, written, seen (query), copied, taken back (evict) and
     given again as it was: a child's, since the pager does not look at
     its own pages */
  {
    int port = mynos_allocPort(), ch, q1, q2, q3, q4, cp, ev;
    pid_t c;
    mynos_msg_t * m;
    char * at;
    char * b1 = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    char * b2 = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if ((c = fork()) == 0) {
      int k = mynos_connectToPort(port);
      char * p;
      if (mynos_recv(k, &m, 0, 0) < 0) _exit(2);
      p = *(char **)m->start;
      mynos_freeMsg(&m);
      strcpy(p + 10, "written");            /* a fault, the page given, written */
      mynos_send(k, "w", 1, 0);
      if (mynos_recv(k, &m, 0, 0) < 0) _exit(3);   /* taken back meanwhile */
      mynos_freeMsg(&m);
      _exit(strcmp(p + 10, "written") == 0 && *(unsigned *)p == 700 ? 0 : 1);
    }
    ch = mynos_listenPort(port);
    at = mynos_pagerRegion(c, 1, 700, 1);
    mynos_send(ch, &at, sizeof at, 0);
    if (mynos_recv(ch, &m, 0, 0) >= 0) mynos_freeMsg(&m);
    q1 = mynos_pagerQuery(c, at);
    q2 = mynos_pagerQuery(c, at);
    cp = mynos_pagerCopy(c, at, b1);
    q3 = mynos_pagerQuery(c, at);
    memcpy(saved_page, b1, 4096);
    saved_token = 700;
    ev = mynos_pagerEvict(c, at, b2, 700, 1);
    q4 = mynos_pagerQuery(c, at);
    check("pager: query: there, used, written", q1 == 7);
    check("pager: query again: its use forgotten", q2 == 5);
    check("pager: copy: the page, its writes forgotten",
          cp == 0 && strcmp(b1 + 10, "written") == 0 && q3 == 1);
    check("pager: evict: taken back, the frame ours",
          ev == 0 && strcmp(b2 + 10, "written") == 0 && q4 == 0);
    mynos_send(ch, "g", 1, 0);
    waitpid(c, &st, 0);
    check("pager: given again as it was", WIFEXITED(st) && WEXITSTATUS(st) == 0);
    check("pager: not its own pages", mynos_pagerQuery(getpid(), b1) == 0);
    mynos_freeChannel(ch);
    mynos_freePort(port);
  }
  pager_stop = 1;
  mynos_V(pager_sem);
  pthread_join(t, NULL);
}


/* ---- regions (doc/decisions/address-space-regions.md, step 2): a
   process's memory reserved, committed, decommitted, protected,
   discarded, released; Linux's mmap, mprotect, madvise, munmap on them ---- */

#ifndef MAP_FIXED_NOREPLACE
#define MAP_FIXED_NOREPLACE 0x100000
#endif
#define PG 4096UL
int pthread_getattr_np(pthread_t, pthread_attr_t *);   /* (_GNU_SOURCE's) */
void * mremap(void *, size_t, size_t, int, ...);

/* the process's pages in memory */
static unsigned resident(void) {
  unsigned int st[6];
  return mynos_procstat(getpid(), st) == 0 ? st[3] : 0;
}

/* a child reads (or writes) at p: whether that ended it (SIGSEGV) */
static int access_ends(volatile char * p, int write) {
  int st = 0;
  pid_t c = fork();
  if (c == 0) {
    if (write) *p = 1; else (void)*p;
    _exit(0);
  }
  return c > 0 && waitpid(c, &st, 0) == c && WIFSIGNALED(st) && WTERMSIG(st) == 11;
}

static int all_zero(const char * p, unsigned long n) {
  unsigned long i;
  for (i = 0; i < n; i++) if (p[i]) return 0;
  return 1;
}

static void region_checks(void) {
#if defined(__x86_64__) || defined(__aarch64__)
  const unsigned long big = 8UL << 30;      /* V8's 8 GB, trimmed to 4 */
#else
  const unsigned long big = 256UL << 20;    /* (the i386: 3 GB in all) */
#endif
  const int anon = MAP_PRIVATE | MAP_ANONYMOUS;
  char * r, * p, * q;
  unsigned before, after;
  int i;

  /* a reservation: addresses only, no memory, no access */
  before = resident();
  r = mmap(NULL, big, PROT_NONE, anon | MAP_NORESERVE, -1, 0);
  after = resident();
  check("regions: a reservation (mmap PROT_NONE)", r != MAP_FAILED);
  if (r == MAP_FAILED) return;
  check("regions: and no memory for it", after <= before + 2);
  check("regions: a reserved page: no access", access_ends(r + (big >> 1), 0));

  /* commit (mprotect): zeros, writable, memory as touched */
  p = r + (big >> 1);
  before = resident();
  check("regions: mprotect commits a reservation",
        mprotect(p, 64 * PG, PROT_READ | PROT_WRITE) == 0);
  check("regions: committing takes no memory", resident() <= before + 2);
  check("regions: committed pages read zeros", all_zero(p, 64 * PG));
  for (i = 0; i < 64; i++) p[i * PG] = (char)(i + 1);
  after = resident();
  check("regions: and take memory as touched", after >= before + 64);
  check("regions: what was written is there", p[0] == 1 && p[63 * PG] == 64);
  check("regions: the pages around stay reserved",
        access_ends(p - PG, 0) && access_ends(p + 64 * PG, 0));

  /* decommit as V8 does: mmap(MAP_FIXED, PROT_NONE) on them, the same
     address back, the memory freed */
  before = resident();
  q = mmap(p, 64 * PG, PROT_NONE, anon | MAP_FIXED | MAP_NORESERVE, -1, 0);
  after = resident();
  check("regions: decommit (MAP_FIXED PROT_NONE): the same address", q == p);
  check("regions: its memory freed", after + 64 <= before);
  check("regions: no access after", access_ends(p, 0));
  check("regions: committed again: zeros",
        mprotect(p, 64 * PG, PROT_READ | PROT_WRITE) == 0 && all_zero(p, 64 * PG));

  /* discard (madvise): contents gone, the pages still usable */
  for (i = 0; i < 16; i++) p[i * PG] = 7;
  before = resident();
  check("regions: madvise(MADV_DONTNEED)", madvise(p, 16 * PG, MADV_DONTNEED) == 0);
  after = resident();
  check("regions: its memory freed, zeros next", after + 16 <= before && all_zero(p, 16 * PG));
  p[0] = 3;
  check("regions: madvise(MADV_FREE)", madvise(p, PG, MADV_FREE) == 0 && p[0] == 0);
  check("regions: madvise, a hint (MADV_WILLNEED)", madvise(p, PG, MADV_WILLNEED) == 0);

  /* mprotect PROT_NONE on committed pages keeps them */
  p[PG] = 9;
  check("regions: mprotect PROT_NONE, then back: contents kept",
        mprotect(p, 2 * PG, PROT_NONE) == 0 &&
        mprotect(p, 2 * PG, PROT_READ | PROT_WRITE) == 0 && p[PG] == 9);

  /* an aligned piece, as V8 takes one: the head and the tail given back */
  {
    unsigned long align = 1UL << 20, size = 1UL << 20;
    char * raw = mmap(NULL, size + align, PROT_NONE, anon | MAP_NORESERVE, -1, 0);
    char * al = (char *)(((unsigned long)raw + align - 1) & ~(align - 1));
    int okHead = al == raw || munmap(raw, al - raw) == 0;
    int okTail = al + size == raw + size + align ||
      munmap(al + size, raw + size + align - (al + size)) == 0;
    check("regions: an aligned piece, head and tail unmapped",
          raw != MAP_FAILED && okHead && okTail &&
          mprotect(al, size, PROT_READ | PROT_WRITE) == 0 && all_zero(al, PG));
    check("regions: the head free again (a hint taken)",
          al == raw || mmap(raw, PG, PROT_READ, anon, -1, 0) == raw);
    check("regions: MAP_FIXED_NOREPLACE on taken pages: EEXIST",
          mmap(al, PG, PROT_READ, anon | MAP_FIXED_NOREPLACE, -1, 0) == MAP_FAILED &&
          errno == EEXIST);
    if (al != raw) munmap(raw, PG);
    munmap(al, size);
  }

  /* munmap of the middle of a mapping: both ends stay */
  q = mmap(NULL, 3 * PG, PROT_READ | PROT_WRITE, anon, -1, 0);
  if (q != MAP_FAILED) { q[0] = 1; q[PG] = 2; q[2 * PG] = 3; }
  check("regions: munmap of a mapping's middle",
        q != MAP_FAILED && munmap(q + PG, PG) == 0);
  check("regions: its ends stay, the middle is gone",
        q != MAP_FAILED && q[0] == 1 && q[2 * PG] == 3 && access_ends(q + PG, 0));
  check("regions: munmap of free pages too (as Linux)",
        q != MAP_FAILED && munmap(q, 3 * PG) == 0);
  check("regions: mprotect of free pages: ENOMEM",
        mprotect(q, PG, PROT_READ) == -1 && errno == ENOMEM);
  check("regions: madvise of free pages: ENOMEM",
        madvise(q, PG, MADV_DONTNEED) == -1 && errno == ENOMEM);

  /* MADV_DONTFORK: a child has none of it; the parent's stays writable */
  q = mmap(NULL, 2 * PG, PROT_READ | PROT_WRITE, anon, -1, 0);
  if (q != MAP_FAILED) q[0] = 5;
  check("regions: madvise(MADV_DONTFORK)",
        q != MAP_FAILED && madvise(q, PG, MADV_DONTFORK) == 0);
  check("regions: the child has none of it", q != MAP_FAILED && access_ends(q, 0));
  check("regions: and the rest", q != MAP_FAILED && !access_ends(q + PG, 0));
  if (q != MAP_FAILED) q[0] = 6;
  check("regions: the parent's page, still its own", q != MAP_FAILED && q[0] == 6);
  if (q != MAP_FAILED) munmap(q, 2 * PG);

  /* mremap: never grows (musl copies); EFAULT where nothing is mapped */
  {
    long a = (long)mremap(p, PG, 2 * PG, 0);
    int e1 = errno;
    long b = (long)mremap(q, PG, 2 * PG, 0);
    int e2 = errno;
    check("regions: mremap: ENOMEM, EFAULT on free pages",
          a == -1 && e1 == ENOMEM && b == -1 && e2 == EFAULT);
  }
  /* (which musl's pthread_getattr_np walks the main stack with: it
     looped for ever on ENOMEM) */
  {
    int st = 0, n;
    pid_t c = fork();
    if (c == 0) {
      pthread_attr_t at;
      size_t sz = 0;
      void * base;
      if (pthread_getattr_np(pthread_self(), &at) != 0) _exit(1);
      pthread_attr_getstack(&at, &base, &sz);
      _exit(sz >= (1UL << 20) ? 0 : 2);
    }
    for (n = 0; n < 50 && waitpid(c, &st, WNOHANG) == 0; n++) mynos_sleep(100000);
    if (n == 50) { mynos_kill(c); waitpid(c, &st, 0); }
    check("regions: pthread_getattr_np on the main thread ends",
          n < 50 && WIFEXITED(st) && WEXITSTATUS(st) == 0);
  }

  /* not the kernel's: the RAM disk (mapped above), its pages at the top */
  {
    char * rd = mynos_ramdisk(NULL);
    check("regions: the RAM disk: no munmap, no mprotect",
          rd != NULL && munmap(rd, PG) == -1 && errno == EINVAL &&
          mprotect(rd, PG, PROT_READ | PROT_WRITE) == -1 && rd[0] == '.');
  }

  check("regions: the reservation given back", munmap(r, big) == 0);

  /* MyNOS's own calls (native 43) */
  {
    char * n = mynos_regionReserve(NULL, 1UL << 20, 0), * m;
    check("regions: native reserve", n != NULL);
    if (n == NULL) return;
    check("regions: native reserve FIXED on taken pages: busy",
          mynos_regionReserve(n, PG, MYNOS_REGION_FIXED) == NULL);
    check("regions: native protect of reserved pages: refused",
          mynos_regionProtect(n, PG, MYNOS_PROT_READ) == MYNOS_ERR_INVALID);
    check("regions: native commit",
          mynos_regionCommit(n, 16 * PG, MYNOS_PROT_READ | MYNOS_PROT_WRITE) == 0 &&
          all_zero(n, 16 * PG));
    n[0] = 4; n[PG] = 4;
    check("regions: native discard: zeros",
          mynos_regionDiscard(n, PG) == 0 && n[0] == 0 && n[PG] == 4);
    check("regions: native protect", mynos_regionProtect(n, 16 * PG, MYNOS_PROT_READ) == 0);
    check("regions: native decommit: no access",
          mynos_regionDecommit(n, 16 * PG) == 0 && access_ends(n + PG, 0));
    check("regions: native release of a part",
          mynos_regionRelease(n + 16 * PG, 16 * PG, 0) == 0);
    check("regions: native release of free pages: refused",
          mynos_regionRelease(n + 8 * PG, 16 * PG, 0) == MYNOS_ERR_INVALID);
    m = mynos_regionReserve(n + 16 * PG, 16 * PG, MYNOS_REGION_FIXED);
    check("regions: native reserve FIXED where it was released", m == n + 16 * PG);
    check("regions: native release", mynos_regionRelease(n, 1UL << 20, 0) == 0);
    n = mynos_regionReserve(NULL, 4 * PG, MYNOS_REGION_COMMITTED(MYNOS_PROT_READ | MYNOS_PROT_WRITE));
    check("regions: native reserve COMMITTED: usable at once",
          n != NULL && all_zero(n, 4 * PG) && (n[PG] = 5) == 5);
    m = mynos_regionReserve(n + PG, PG, MYNOS_REGION_REPLACE | MYNOS_REGION_COMMITTED(MYNOS_PROT_READ));
    check("regions: native reserve REPLACE and COMMITTED: zeros, its protection",
          m == n + PG && m[0] == 0 && access_ends(m, 1));
    check("regions: native reserve: flags it does not know refused",
          mynos_regionReserve(NULL, PG, 1 << 7) == NULL);
    mynos_regionRelease(n, 4 * PG, 0);
  }
}

/* ---- protections (doc/decisions/address-space-regions.md, step 3):
   read-only pages not written, pages with no access not touched (their
   contents kept), code not written, data never run (x86-64, AArch64:
   the i386 cannot tell); writable and executable at once if asked, as
   Linux allows ---- */

/* a child calls the code at p: whether that ended it (SIGSEGV) */
static int call_ends(void * p) {
  int st = 0;
  pid_t c = fork();
  if (c == 0) {
    ((void (*)(void))p)();
    _exit(0);
  }
  return c > 0 && waitpid(c, &st, 0) == c && WIFSIGNALED(st) && WTERMSIG(st) == 11;
}

/* a return, the machine's: what a JIT writes, at its smallest */
static void put_ret(char * p) {
#if defined(__aarch64__)
  static const unsigned char ret[4] = { 0xc0, 0x03, 0x5f, 0xd6 };   /* ret */
#else
  static const unsigned char ret[1] = { 0xc3 };                     /* ret */
#endif
  memcpy(p, ret, sizeof ret);
}

static void protection_checks(void) {
  const int anon = MAP_PRIVATE | MAP_ANONYMOUS;
  char * p, * q;
  int st = 0;
  pid_t c;

  /* read-only */
  p = mmap(NULL, 2 * PG, PROT_READ, anon, -1, 0);
  check("protections: a read-only mapping reads zeros",
        p != MAP_FAILED && all_zero(p, 2 * PG));
  if (p == MAP_FAILED) return;
  check("protections: a write there ends the process", access_ends(p + PG, 1));
  munmap(p, 2 * PG);

  p = mmap(NULL, 2 * PG, PROT_READ | PROT_WRITE, anon, -1, 0);
  if (p == MAP_FAILED) return;
  p[0] = 42; p[PG] = 43;
  check("protections: mprotect PROT_READ: contents kept",
        mprotect(p, 2 * PG, PROT_READ) == 0 && p[0] == 42 && p[PG] == 43);
  check("protections: read-only: read, not written",
        !access_ends(p, 0) && access_ends(p, 1));
  check("protections: writable again",
        mprotect(p, 2 * PG, PROT_READ | PROT_WRITE) == 0 && (p[0] = 44) == 44 &&
        !access_ends(p, 1));

  /* no access: contents kept, nothing read */
  check("protections: PROT_NONE on written pages",
        mprotect(p, 2 * PG, PROT_NONE) == 0);
  check("protections: no access: a read ends the process", access_ends(p + PG, 0));
  check("protections: access back: contents kept",
        mprotect(p, 2 * PG, PROT_READ) == 0 && p[0] == 44 && p[PG] == 43);

  /* fork: a read-only page made writable by the child is the child's
     copy (the parent's frame is shared, never written through) */
  c = fork();
  if (c == 0) {
    if (mprotect(p, PG, PROT_READ | PROT_WRITE) != 0) _exit(1);
    p[0] = 77;
    _exit(p[0] == 77 ? 0 : 2);
  }
  check("protections: fork: the child makes a read-only page writable",
        c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) && WEXITSTATUS(st) == 0);
  check("protections: and the parent's page is untouched", p[0] == 44);
  /* the same, from a page with no access */
  mprotect(p, PG, PROT_NONE);
  c = fork();
  if (c == 0) {
    if (mprotect(p, PG, PROT_READ | PROT_WRITE) != 0 || p[0] != 44) _exit(1);
    p[0] = 78;
    _exit(0);
  }
  check("protections: fork: a page with no access, the child's to open",
        c > 0 && waitpid(c, &st, 0) == c && WIFEXITED(st) && WEXITSTATUS(st) == 0);
  check("protections: and the parent's still its own",
        mprotect(p, PG, PROT_READ | PROT_WRITE) == 0 && p[0] == 44);
  munmap(p, 2 * PG);

  /* the program's code and constants: read-only */
  check("protections: the program's code is not written",
        access_ends((volatile char *)(void *)check, 1));
  check("protections: its constants neither",
        access_ends((volatile char *)"protections", 1));

  /* writable and executable at once, as Linux allows (a JIT's old way,
     DOSBox's dynamic core's) */
  q = mmap(NULL, PG, PROT_READ | PROT_WRITE | PROT_EXEC, anon, -1, 0);
  if (q != MAP_FAILED) put_ret(q);
  check("protections: mmap writable and executable: written, run",
        q != MAP_FAILED && !call_ends(q));
  if (q != MAP_FAILED) munmap(q, PG);
  q = mmap(NULL, 2 * PG, PROT_READ | PROT_WRITE, anon, -1, 0);
  if (q == MAP_FAILED) return;
  put_ret(q + 128);
  check("protections: mprotect writable and executable: run",
        mprotect(q, PG, PROT_READ | PROT_WRITE | PROT_EXEC) == 0 && !call_ends(q + 128) &&
        mprotect(q, PG, PROT_READ | PROT_WRITE) == 0);
  {
    char * n = mynos_regionReserve(NULL, PG, 0);
    check("protections: native commit writable and executable",
          n != NULL && mynos_regionCommit(n, PG, MYNOS_PROT_READ | MYNOS_PROT_WRITE |
                                          MYNOS_PROT_EXEC) == 0);
    if (n) mynos_regionRelease(n, PG, 0);
  }

  /* code written, then run, as a JIT: written read-write, run
     read-execute, written again after a flip back */
  put_ret(q);
  check("protections: mprotect PROT_READ | PROT_EXEC",
        mprotect(q, PG, PROT_READ | PROT_EXEC) == 0);
  check("protections: the code runs", !call_ends(q));
  check("protections: and is not written", access_ends(q, 1));
  check("protections: written again after PROT_READ | PROT_WRITE",
        mprotect(q, PG, PROT_READ | PROT_WRITE) == 0 && (put_ret(q + 64), 1) &&
        mprotect(q, PG, PROT_READ | PROT_EXEC) == 0 && !call_ends(q + 64));
#if defined(__x86_64__) || defined(__aarch64__)
  /* data never run (the i386's paging cannot tell: it runs) */
  {
    char stackcode[16];
    char * heap = malloc(64);
    put_ret(q + PG);
    put_ret(stackcode);
    if (heap) put_ret(heap);
    check("protections: a read-write page is not run", call_ends(q + PG));
    check("protections: nor the stack", call_ends(stackcode));
    check("protections: nor the heap", heap && call_ends(heap));
    free(heap);
  }
#else
  printf("abi: (the i386: no execute protection, data runs)\n");
#endif
  munmap(q, 2 * PG);
}

/* musl's two raw memory calls, libmynos's (mynos-lib/src/linux.c): the
   main thread's TLS when it is big (__init_tls: pages of a region, not the
   static buffer), and a detached thread's stack given back as it ends
   (__unmapself: the native release, then the thread's exit) */
static __thread char big_tls[16384] = { 1 };
static void * volatile ended_stack;
static void * record_stack(void * unused) {
  pthread_attr_t at;
  void * base = NULL;
  size_t sz = 0;
  if (pthread_getattr_np(pthread_self(), &at) == 0) pthread_attr_getstack(&at, &base, &sz);
  ended_stack = base;
  return NULL;
}
static void raw_memory_checks(void) {
  pthread_t t;
  pthread_attr_t at;
  int n;
  check("libmynos: a big TLS (16 KB): its image, writable",
        big_tls[0] == 1 && big_tls[16383] == 0 && (big_tls[16383] = 7) == 7);
  pthread_attr_init(&at);
  pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
  ended_stack = NULL;
  check("libmynos: a detached thread", pthread_create(&t, &at, record_stack, NULL) == 0);
  for (n = 0; n < 50 && ended_stack == NULL; n++) mynos_sleep(20000);
  mynos_sleep(200000);                       /* (its end: the stack released) */
  check("libmynos: its stack given back as it ended",
        ended_stack != NULL && mynos_regionMapped(ended_stack, PG) == 0);
}

/* a program built for MyNOS 1.0 (before the regions) made Linux's memory
   calls of the kernel: they are libmynos's since, and the kernel ends one
   that still makes them, with SIGSYS, which init and sh put into words
   (mynos-skyl); here a raw mmap, as such a program's musl did */
static void older_generation_check(void) {
  int st = 0;
  pid_t c = fork();
  if (c == 0) {
    syscall(SYS_mmap, 0, 4096, 3, 0x22, -1, 0);   /* (PROT_READ|WRITE, PRIVATE|ANONYMOUS) */
    _exit(0);
  }
  check("kernel: a raw Linux mmap (a MyNOS 1.0 program's) ends it with SIGSYS",
        c > 0 && waitpid(c, &st, 0) == c && WIFSIGNALED(st) && WTERMSIG(st) == SIGSYS);
}

/* Linux's calls a C++ runtime with threads makes (V8's, abseil's), libmynos's
   functions (mynos-lib/src/linux.c, not the kernel's): the
   memory's size, a thread's name, priorities, the scheduling policy */
static void misc_linux_checks(void) {
  char name[16] = { 0 };
  struct sched_param sp = { 99 };
  int policy = -1;
  long pages = sysconf(_SC_PHYS_PAGES), avail = sysconf(_SC_AVPHYS_PAGES);
  check("linux: sysconf(_SC_PHYS_PAGES), _SC_AVPHYS_PAGES (sysinfo)",
        pages > 1000 && avail > 0 && avail <= pages);
  check("linux: prctl(PR_SET_NAME), then PR_GET_NAME",
        prctl(PR_SET_NAME, "abi-named") == 0 && prctl(PR_GET_NAME, name) == 0 &&
        strcmp(name, "abi-named") == 0);
  check("linux: a name of more than 15 bytes is cut",
        prctl(PR_SET_NAME, "abcdefghijklmnopqrst") == 0 && prctl(PR_GET_NAME, name) == 0 &&
        strcmp(name, "abcdefghijklmno") == 0);
  prctl(PR_SET_NAME, "abi");
  errno = 0;
  check("linux: getpriority: nice 0", getpriority(PRIO_PROCESS, 0) == 0 && errno == 0);
  check("linux: setpriority (no nice levels: accepted)",
        setpriority(PRIO_PROCESS, 0, 5) == 0);
  check("linux: pthread_getschedparam: SCHED_OTHER, priority 0",
        pthread_getschedparam(pthread_self(), &policy, &sp) == 0 &&
        policy == SCHED_OTHER && sp.sched_priority == 0);
}

/* two threads, each waiting for a child of its own: the end of one child
   must wake its thread, whoever waits longer (a Studio's agent waited for
   a program that asked Studio for a build, whose service thread waited
   for ocamlc: a lost wakeup, both for ever) */
static pid_t long_child;
static void * wait_long(void * unused) {
  int st;
  waitpid(long_child, &st, 0);
  return NULL;
}

static void wait_checks(void) {
  pthread_t t;
  pid_t quick;
  int st;
  struct timespec a, b;
  long ms;
  if ((long_child = fork()) == 0) { mynos_sleep(1500000); _exit(0); }
  pthread_create(&t, NULL, wait_long, NULL);
  mynos_sleep(100000);                    /* that thread waits first */
  if ((quick = fork()) == 0) { mynos_sleep(100000); _exit(0); }
  clock_gettime(CLOCK_MONOTONIC, &a);
  waitpid(quick, &st, 0);
  clock_gettime(CLOCK_MONOTONIC, &b);
  ms = (b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000;
  printf("abi: the quick child waited for %ld ms\n", ms);
  check("two threads waiting for two children: each is woken", ms < 1000);
  pthread_join(t, NULL);
}

/* The direction flag (2026-11-24): a program may set DF (std) and be
   interrupted, or call the kernel, with it set; the kernel's string copies
   (rep movs) need it clear. Before every entry did cld, the timer's switch
   copied a TLS descriptor backwards over the user data segment's, and the
   next process to load 0x23 faulted in the kernel (NetSurf on Slashdot). */
#if defined(__i386__) || defined(__x86_64__)
static volatile int df_stop;

/* spin with DF set, in assembly only (C code may not run with DF = 1) */
static void df_spin(void) {
  __asm__ volatile("std");
  while (!df_stop) __asm__ volatile("pause");
  __asm__ volatile("cld");
}

static void * df_spinner(void * a) { (void)a; df_spin(); return NULL; }

static void direction_flag_checks(void) {
  struct utsname u1, u2;
  struct timespec t0, t1;
  pthread_t t;
  int r;
  uname(&u1);
  memset(&u2, 0, sizeof u2);
  /* the system call itself with DF set: the kernel copies the names */
#ifdef __x86_64__
  __asm__ volatile("std\n\tsyscall\n\tcld" : "=a"(r) : "a"(NR_uname), "D"(&u2) : "rcx", "r11", "memory");
#else
  __asm__ volatile("std\n\tint $0x80\n\tcld" : "=a"(r) : "a"(NR_uname), "b"(&u2) : "memory");
#endif
  check("DF set: a system call's copies go forward",
        r == 0 && strcmp(u1.sysname, u2.sysname) == 0 && strcmp(u1.release, u2.release) == 0);
  /* two threads switched by the timer with DF set, for 300 ms */
  df_stop = 0;
  pthread_create(&t, NULL, df_spinner, NULL);
  clock_gettime(CLOCK_MONOTONIC, &t0);
  for (;;) {
    clock_gettime(CLOCK_MONOTONIC, &t1);
    if ((t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000 > 300) break;
    __asm__ volatile("std\n\tpause\n\tpause\n\tcld");
  }
  df_stop = 1;
  pthread_join(t, NULL);
  /* a corrupt user data descriptor faults the next load of 0x23: fork
     and wait, which switch through other processes and back */
  r = fork();
  if (r == 0) _exit(7);
  {
    int st = 0;
    waitpid(r, &st, 0);
    check("DF set across timer switches: the system goes on",
          WIFEXITED(st) && WEXITSTATUS(st) == 7);
  }
}

#endif

/* thread ids (2026-11-24): mynos_threadSelf is gettid, in the first
   thread (the pid) and in another; fork's child has one thread, the
   caller's copy, however many the parent has */
static int tid_sem;
static volatile int tid_seen, tid_gettid;
static void * tid_thread(void * a) {
  (void)a;
  tid_seen = mynos_threadSelf();
  tid_gettid = (int)linux_syscall0(NR_gettid);
  mynos_P(tid_sem);                       /* alive while the parent forks */
  return NULL;
}

/* fork from a thread other than the first (mynos-gyzz.21): the child
   runs, has one thread, the caller's copy, and makes threads of its own
   (on the i386 the caller's kernel stack is in the process's space,
   copied with it) */
static void * noop_thread(void * a) { return a; }
static void * fork_thread(void * a) {
  pid_t c;
  int st = 0;
  (void)a;
  if ((c = fork()) == 0) {
    unsigned int ps[6];
    pthread_t t2;
    void * r = NULL;
    int n = mynos_procstat(getpid(), ps) == 0 ? (int)ps[4] : -1;
    int ok = n == 1 && mynos_threadSelf() == getpid() &&
             (int)linux_syscall0(NR_gettid) == getpid();
    ok = ok && pthread_create(&t2, NULL, noop_thread, (void *)7) == 0 &&
         pthread_join(t2, &r) == 0 && r == (void *)7;
    _exit(ok ? 0 : 1);
  }
  if (c < 0 || waitpid(c, &st, 0) != c) return NULL;
  return WIFEXITED(st) && WEXITSTATUS(st) == 0 ? (void *)1 : NULL;
}

static void thread_id_checks(void) {
  pthread_t t;
  unsigned int ps[6];
  int st = 0;
  pid_t c;
  check("threadSelf: the first thread's is the pid",
        mynos_threadSelf() == getpid() &&
        mynos_threadSelf() == (int)linux_syscall0(NR_gettid));
  tid_sem = mynos_initSem(0);
  pthread_create(&t, NULL, tid_thread, NULL);
  while (!tid_gettid) mynos_sleep(10000);   /* (the second it writes) */
  check("threadSelf: another thread's is its gettid",
        tid_seen == tid_gettid && tid_seen != getpid());
  if ((c = fork()) == 0) {
    /* procstat's fifth word: the threads of the process */
    int n = mynos_procstat(getpid(), ps) == 0 ? (int)ps[4] : -1;
    _exit(n == 1 && mynos_threadSelf() == getpid() ? 0 : 1);
  }
  waitpid(c, &st, 0);
  check("fork: the child has one thread, the caller's",
        WIFEXITED(st) && WEXITSTATUS(st) == 0);
  {
    pthread_t f;
    void * r = NULL;
    check("fork from another thread: the child runs, alone, and makes threads",
          pthread_create(&f, NULL, fork_thread, NULL) == 0 &&
          pthread_join(f, &r) == 0 && r != NULL);
  }
  mynos_V(tid_sem);
  pthread_join(t, NULL);
  mynos_freeSem(tid_sem);
}

/* a deep stack: n frames of 64 KB each */
__attribute__((noinline)) static int deep(int n) {
  volatile char buf[65536];
  buf[0] = (char)n;
  buf[sizeof buf - 1] = 1;
  return n == 0 ? buf[0] : deep(n - 1) + buf[0];
}

/* a stack without end: it must meet the guard page (on purpose: the
   compiler's warning silenced here) */
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Winfinite-recursion"
__attribute__((noinline, unused)) static int bottomless(int n) {
  volatile char buf[65536];
  buf[0] = (char)n;
  return bottomless(n + 1) + buf[0];
}
#pragma GCC diagnostic pop

/* 8 MB of bss: abi's image is larger than the 4 MB a program had on the
   i386 until 2026-11-30 (doc/decisions/program-memory.md, step 2) */
static char abi_big[8 << 20];

/* each thread's processor time and name (mynos-85zk.5): a thread that
   spins owns its time (its CLOCK_THREAD_CPUTIME_ID, call 41's entry); the
   main thread, waiting for it meanwhile, little of it */
static long ms_of(const struct timespec * t) { return t->tv_sec * 1000L + t->tv_nsec / 1000000L; }
static long spin_ms = -1, listed_spin_ms = -1, listed_main_ms = -1;
static int listed_names = 0;
static void * spinner(void * arg) {
  struct timespec c, w0, w;
  (void)arg;
  mynos_threadName("abi-spinner");
  clock_gettime(CLOCK_MONOTONIC, &w0);
  do {
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &c);
    clock_gettime(CLOCK_MONOTONIC, &w);
  } while (ms_of(&c) < 300 && ms_of(&w) - ms_of(&w0) < 3000);
  spin_ms = ms_of(&c);
  {
    mynos_thread_t ts[16];
    int n = mynos_threads(getpid(), ts, 16), i;
    for (i = 0; i < n; i++) {
      if (strcmp(ts[i].name, "abi-spinner") == 0) { listed_spin_ms = ts[i].ms; listed_names |= 1; }
      if (strcmp(ts[i].name, "abi-main") == 0) { listed_main_ms = ts[i].ms; listed_names |= 2; }
    }
  }
  return NULL;
}
static void thread_time_checks(void) {
  pthread_t t;
  struct timespec a, b;
  mynos_threadName("abi-main");
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &a);
  pthread_create(&t, NULL, spinner, NULL);
  pthread_join(t, NULL);
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &b);
  check("a spinning thread's own CPU clock: 300 ms", spin_ms >= 300);
  check("the waiting thread's own CPU clock: little", ms_of(&b) - ms_of(&a) < 100);
  check("threads (41): both, by the names they gave", listed_names == 3);
  /* (listed between the main thread's two readings, after the spinner's
     last: the same ticks as the clocks) */
  check("threads (41): each one's time, as its clock",
        listed_spin_ms >= spin_ms && listed_spin_ms < spin_ms + 50 &&
        listed_main_ms >= ms_of(&a) && listed_main_ms <= ms_of(&b));
}

/* ---- a channel freed while a thread waits in recv on it (mynos-85zk.2.5):
   another thread of its process closes that end, then the other side its
   own, which wakes the thread and frees the channel. recv went on with the
   freed block: it wrote in what had it by then (here a process's map of
   its memory), or took a message that was another channel's ---- */
#define FC_ROUNDS 150
#define FC_PAGES 24
static int fc_chan, fc_result;
/* the main thread looks for this thread in recv (the channel then busy,
   below), and while it looks the channel is busy for this thread: it
   tries again */
static void * fc_wait(void * arg) {
  mynos_msg_t * m = NULL;
  while ((fc_result = mynos_recv(fc_chan, &m, 0, 0)) == MYNOS_ERR_BUSY)
    mynos_sleep(1000);
  if (m) mynos_freeMsg(&m);
  return arg;
}
/* the thread is in recv when the channel is locked: a recv with a short
   timeout then says busy. Until mynos-pzu8 a fixed 300 microseconds
   stood for this: under load the thread came later, its recv found the
   channel gone (invalid, not broken) and the check failed */
static int fc_waiting(void) {
  int r, tries;
  for (tries = 0; tries < 5000; tries++) {
    mynos_msg_t * m = NULL;
    r = mynos_recv(fc_chan, &m, 0, 1);
    if (m) mynos_freeMsg(&m);
    if (r == MYNOS_ERR_BUSY) return 1;
    if (r != MYNOS_ERR_EXPIRED) return 0;
    mynos_sleep(1000);
  }
  return 0;
}
static int fc_hear(int c) {
  mynos_msg_t * m = NULL;
  int r = mynos_recv(c, &m, 0, 0);
  if (m) mynos_freeMsg(&m);
  return r;
}

static void freed_channel_checks(void) {
  int ctl = mynos_allocPort(), port = mynos_allocPort(), i, k, cc, broken = 0, st = -1;
  int late = 0, other = 0, last = 0;
  pid_t child = fork();
  if (child == 0) {
    cc = mynos_connectToPort(ctl);
    for (i = 0; i < FC_ROUNDS; i++) {
      volatile char * p[FC_PAGES];
      int c = mynos_connectToPort(port);
      mynos_send(c, "x", 1, 0);
      fc_hear(cc);                          /* (closed there, its thread waiting) */
      mynos_freeChannel(c);
      /* neighbours not alike: each takes a block of the kernel's */
      for (k = 0; k < FC_PAGES; k++)
        p[k] = mmap(NULL, 4096, k & 1 ? PROT_READ : PROT_READ | PROT_WRITE,
                    MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
      mynos_sleep(300);
      for (k = 0; k < FC_PAGES; k++) {
        if (p[k] == MAP_FAILED) _exit(2);
        if (!(k & 1)) p[k][0] = k + 1;
        if (p[k][0] != (k & 1 ? 0 : k + 1)) _exit(3);
      }
      for (k = 0; k < FC_PAGES; k++) if (munmap((void *)p[k], 4096) < 0) _exit(4);
      mynos_send(cc, "x", 1, 0);
    }
    _exit(0);
  }
  cc = mynos_listenPort(ctl);
  for (i = 0; i < FC_ROUNDS; i++) {
    pthread_t t;
    if ((fc_chan = mynos_listenPort(port)) < 0 || fc_hear(fc_chan) < 0) break;
    fc_result = 1;
    pthread_create(&t, NULL, fc_wait, NULL);
    if (!fc_waiting()) late++;
    mynos_freeChannel(fc_chan);
    mynos_send(cc, "x", 1, 0);
    pthread_join(t, NULL);
    if (fc_result == MYNOS_ERR_BROKEN) broken++;
    else { other++; last = fc_result; }
    if (fc_hear(cc) < 0) break;
  }
  waitpid(child, &st, 0);
  mynos_freeChannel(cc);
  mynos_freePort(port);
  mynos_freePort(ctl);
  if (i != FC_ROUNDS || broken != FC_ROUNDS || late || st != 0)
    printf("abi: freed channel: %d rounds, %d broken, %d other (last %d), "
           "%d not seen waiting, child %d\n", i, broken, other, last, late, st);
  check("a channel freed while a thread waits on it: told, nothing else touched",
        i == FC_ROUNDS && broken == FC_ROUNDS && !late && st == 0);
}

#if defined(__i386__) || defined(__x86_64__)
/* A SIMD floating-point exception (vector 19): a program that unmasks
   one in MXCSR and divides by zero ends, as on x86-64. Until mynos-sz9z
   vector 19 led to int_null, an iret: the processor ran the faulting
   instruction again, for ever: the program never ended. In assembly
   only: the C code is not compiled for SSE. */
static void simd_exception_checks(void) {
  unsigned a = 1, b, c, d;
  int st = 0, i;
  pid_t pid;
  __asm__ volatile("cpuid" : "+a"(a), "=b"(b), "=c"(c), "=d"(d));
  if (!((d >> 25) & 1)) {
    printf("abi: no SSE here, the SIMD exception not checked\n");
    return;
  }
  pid = fork();
  if (pid == 0) {
    unsigned mxcsr = 0x1F80 & ~(1u << 9);   /* divide by zero unmasked */
    float x = 1.0f, z = 0.0f;
    __asm__ volatile("ldmxcsr %0" : : "m"(mxcsr));
    __asm__ volatile("movss %0, %%xmm0\n\tdivss %1, %%xmm0" : : "m"(x), "m"(z));
    _exit(0);
  }
  for (i = 0; i < 40 && waitpid(pid, &st, WNOHANG) == 0; i++)
    mynos_sleep(50000);
  if (i == 40) { kill(pid, SIGKILL); waitpid(pid, &st, 0); }
  /* QEMU's emulation (TCG, the suite's) raises no SIMD exception: the
     division only sets MXCSR's flag, and the child exits. The check is
     real with a real processor (KVM=1, or a PC) */
  if (i < 40 && WIFEXITED(st) && WEXITSTATUS(st) == 0)
    printf("abi: this processor raised no SIMD exception (QEMU's emulation?)\n");
  check("a SIMD exception (divide by zero unmasked) ends the program",
        i < 40 && (WIFSIGNALED(st) || (WIFEXITED(st) && WEXITSTATUS(st) == 0)));
}
#endif

#if __SIZEOF_POINTER__ == 8
/* an address of 16 hexadecimal digits: the kernel's line that says it had
   room for 10, and the kernel went on with a broken stack */
static void wild_address_checks(void) {
  check("memory: a kernel's address: SIGSEGV",
        access_ends((volatile char *)0xFFFFFFFF12345678UL, 0));
  /* (not through rbp, as the compiler had it: a real processor then says a
     stack fault, not a general protection; QEMU's emulation does not tell
     them apart. How the kernel ends a program for the others: mynos-uvlq) */
#if defined(__x86_64__)
  {
    int st = 0, pid = fork();
    if (pid == 0) {
      __asm__ volatile("movb (%0), %%al" : : "c"(0x40E86A3000000150UL) : "al");
      _exit(0);
    }
    check("memory: an address no table has: SIGSEGV",
          waitpid(pid, &st, 0) == pid && WIFSIGNALED(st) && WTERMSIG(st) == SIGSEGV);
  }
#else
  check("memory: an address no table has: SIGSEGV",
        access_ends((volatile char *)0x40E86A3000000150UL, 0));
#endif
}
#endif

int main(int argc, char ** argv) {
  long r;
  int sem;

  /* initial stack */
  /* the module's command line (tools/run-tests.sh: "tests/abi/abi one
     two") is its argv */
  check("argc/argv from the kernel",
        argc == 3 && argv[0] != NULL && !strcmp(argv[1], "one") &&
        !strcmp(argv[2], "two") && argv[3] == NULL);

  /* unknown Linux syscall: -ENOSYS, not a kernel panic */
  r = linux_syscall0(400);
  check("unknown Linux syscall gives -ENOSYS", r == -ENOSYS);

  /* a program larger than 4 MB: its bss, zero, written at both ends */
  abi_big[0] = 1; abi_big[sizeof abi_big - 1] = 2;
  check("an image of more than 4 MB (an 8 MB bss)",
        abi_big[0] == 1 && abi_big[sizeof abi_big - 1] == 2 && abi_big[4 << 20] == 0);
  /* the main thread's stack: 8 MB (it was 1 MB), so 1.5 MB deep is fine;
     past its end the guard page: SIGSEGV, never a neighbour's memory
     (program-memory.md, mynos-dbrv.6) */
  check("the main thread's stack: 1.5 MB deep", deep(24) == 24 * 25 / 2);
#if defined(__x86_64__) || defined(__aarch64__)
  /* (not on the i386, whose suite machines have 32 MB: 8 MB of stack
     would be a good part of them) */
  {
    int st = 0;
    pid_t c = fork();
    if (c == 0) _exit(bottomless(0) == 42);
    check("past the stack's end, the guard page: SIGSEGV",
          c > 0 && waitpid(c, &st, 0) == c && WIFSIGNALED(st) && WTERMSIG(st) == 11);
  }
#endif
  /* and its bss on first use (program-memory.md, step 3): two of its
     2,048 pages touched, so the whole process is under 4 MB in memory */
  {
    unsigned int st[6];
    check("the bss on first use: an 8 MB bss, under 4 MB in memory",
          mynos_procstat(getpid(), st) == 0 && st[3] < 1024);
  }

  /* the RAM disk is mapped only in who asks, a driver (memrofsd; abi is
     a boot module, which has the io privilege): its magic at the start;
     asked again, the same mapping (doc/decisions/program-memory.md).
     Early: abi fills its address space further down */
  {
    unsigned long len = 0;
    char * rd = mynos_ramdisk(&len), * again = mynos_ramdisk(NULL);
    check("the RAM disk, mapped on request: its magic, the same twice",
          rd != NULL && len > 8 && memcmp(rd, ".RAMDISK", 8) == 0 && again == rd);
  }

  {
    pthread_t t;
    void * nonzero = (void *)-1;
    int i;
    for (i = 0; i < 16; i++) tls_zeros[i] = 0x5A5A;
    check("the auxiliary vector: the program's headers, random bytes",
          getauxval(AT_PHDR) != 0 && getauxval(AT_PHNUM) != 0 && getauxval(AT_RANDOM) != 0);
#ifdef __aarch64__
    check("the processor's features are told (AT_HWCAP), and those told work", features_work());
#endif
    if (pthread_create(&t, NULL, tls_reader, NULL) == 0) pthread_join(t, &nonzero);
    check("a new thread's TLS starts at zero", nonzero == NULL);
  }

  /* TLS: errno lives in thread-local storage */
  errno = 1234;
  check("errno (TLS) is writable", errno == 1234);

  /* semaphores: freeSem has its own syscall number */
  sem = mynos_initSem(1);
  check("initSem", sem >= 0);
  check("freeSem", mynos_freeSem(sem) == 0);

  /* clocks and sleeping */
  {
    struct timespec t0, t1, rt, d = { 0, 200000000 };
    long ms;
    clock_gettime(CLOCK_REALTIME, &rt);
    check("realtime clock is after 2020", rt.tv_sec > 1577836800);
    clock_gettime(CLOCK_MONOTONIC, &t0);
    nanosleep(&d, NULL);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    ms = (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000;
    printf("abi: nanosleep(200ms) took %ld ms\n", ms);
    check("nanosleep(200ms) sleeps 200..400 ms", ms >= 200 && ms < 400);
    clock_gettime(CLOCK_MONOTONIC, &t0);
    mynos_sleep(100000);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    ms = (t1.tv_sec - t0.tv_sec) * 1000 + (t1.tv_nsec - t0.tv_nsec) / 1000000;
    check("mynos_sleep(100ms) sleeps 100..300 ms", ms >= 100 && ms < 300);
  }

  /* pointers into the kernel are refused (-EFAULT), never followed
     (mynos-3po): the kernel is linked at 2 MB */
  {
    void * kernel = (void *)0x200000;
    long r;
#if defined(__aarch64__)
    r = linux_syscall3(101 /* nanosleep */, (long)kernel, 0, 0);
    check("nanosleep refuses a request in the kernel", r == -14);
    r = linux_syscall3(115 /* clock_nanosleep */, CLOCK_MONOTONIC, 0, (long)kernel);
    check("clock_nanosleep refuses a request in the kernel", r == -14);
#elif defined(__x86_64__)
    asm volatile("syscall" : "=a"(r)
                 : "a"(35 /* nanosleep */), "D"(kernel), "S"(0) : "rcx", "r11", "memory");
    check("nanosleep refuses a request in the kernel", r == -14);
    asm volatile("syscall" : "=a"(r)
                 : "a"(230 /* clock_nanosleep */), "D"(CLOCK_MONOTONIC), "S"(0), "d"(kernel)
                 : "rcx", "r11", "memory");
    check("clock_nanosleep refuses a request in the kernel", r == -14);
#else
    asm volatile("int $0x80" : "=a"(r)
                 : "a"(140), "b"(0), "c"(0), "d"(0), "S"(kernel), "D"(0) : "memory");
    check("_llseek refuses a result pointer into the kernel", r == -14);
    asm volatile("int $0x80" : "=a"(r)
                 : "a"(267), "b"(CLOCK_MONOTONIC), "c"(0), "d"(kernel), "S"(0) : "memory");
    check("clock_nanosleep refuses a request in the kernel", r == -14);
    asm volatile("int $0x80" : "=a"(r)
                 : "a"(407), "b"(CLOCK_MONOTONIC), "c"(0), "d"(kernel), "S"(0) : "memory");
    check("clock_nanosleep (time64) refuses a request in the kernel", r == -14);
#endif
  }

  {
    pthread_t t;
    int ch;
    memset(cow_buf, 'x', sizeof cow_buf);
    cow_port = mynos_allocPort();
    cow_sem = mynos_initSem(0);
    pthread_create(&t, NULL, cow_receiver, NULL);
    ch = mynos_connectToPort(cow_port);
    mynos_send(ch, cow_buf, sizeof cow_buf, 0);
    clock_gettime(CLOCK_REALTIME, (struct timespec *)cow_buf);  /* the kernel writes */
    mynos_V(cow_sem);
    pthread_join(t, NULL);
    check("a kernel write keeps a sent message intact", cow_ok == 1);
    check("and reaches the sender's own copy", cow_buf[0] != 'x' || cow_buf[1] != 'x');
    mynos_freeChannel(ch);
  }

#if !defined(__x86_64__) && !defined(__aarch64__)
  /* (the i386 only: its 3 GB of user space are filled with 64 MB
     reservations; x86-64's 512 GB are not, and the page tables of a
     try would fill a small machine's memory) */
  {
    enum { CHUNK = 64 << 20, MAXCHUNKS = 64 };
    void * chunk[MAXCHUNKS];
    int n = 0, ch, r, i;
    pthread_t t;
    big_port = mynos_allocPort();
    big_sem = mynos_initSem(0);
    pthread_create(&t, NULL, big_listener, NULL);
    ch = mynos_connectToPort(big_port);
    /* reserve the whole linear space (pages are taken on use: this costs
       only page tables), then give 64 MB back */
    while (n < MAXCHUNKS) {
      void * p = mmap(NULL, CHUNK, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
      if (p == MAP_FAILED) break;
      chunk[n++] = p;
    }
    munmap(chunk[--n], CHUNK);
    r = mynos_send(ch, chunk[0], 2 * CHUNK, MYNOS_IPC_NONBLOCK);
    check("a message larger than the free space is refused", n > 2 && r < 0);
    mynos_V(big_sem);
    pthread_join(t, NULL);
    for (i = 0; i < n; i++) munmap(chunk[i], CHUNK);
    mynos_freeChannel(ch);
    check("and the system goes on", getpid() > 0);
  }
#endif

  /* the last page directory entry of the kernel's gigabyte (0x3FC00000)
     is empty: it used to point at physical page 0 with the user bit, and
     the page fault handler saves EAX there, so a program could map any
     frame for itself (mynos-vm8). A child tries; it must be ended. */
  {
    int st = 0;
    pid_t pid = fork();
    if (pid == 0) {
      volatile char * fresh = mmap(NULL, 4096, PROT_READ | PROT_WRITE,
                                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
      /* EAX = 7 (frame 0, present, writable, user) at a page fault the
         kernel resolves (a fresh page, allocated on use) */
#if defined(__i386__) || defined(__x86_64__)
      asm volatile("movl $7, %%eax\n\tmovb $1, (%0)" :: "r"(fresh) : "eax", "memory");
#else
      *fresh = 1;
#endif
      (void)*(volatile int *)0x3FC00000;
      _exit(0);
    }
    waitpid(pid, &st, 0);
    check("no user mapping below 1 GB", pid > 0 && WIFSIGNALED(st));
  }

  {
    pthread_t t;
    int ch, i;
    wake_port = mynos_allocPort();
    pthread_create(&t, NULL, wake_waiter, NULL);
    ch = mynos_connectToPort(wake_port);
    mynos_sleep(100000);                 /* the waiter is in recv */
    mynos_freeChannel(ch);
    for (i = 0; i < 20 && !wake_done; i++) mynos_sleep(100000);
    check("recv is woken when the other end is freed",
          wake_done && wake_result == MYNOS_ERR_BROKEN);
    if (wake_done) pthread_join(t, NULL);
  }

  {
    pthread_t t;
    int st, ch;
    pid_t child;
    queue_port = mynos_allocPort();
    queue_sem = mynos_initSem(0);
    child = fork();
    if (child == 0) {                    /* queued, never listened to */
      mynos_connectToPort(queue_port);
      _exit(0);
    }
    mynos_sleep(200000);
    mynos_kill(child);
    waitpid(child, &st, 0);
    pthread_create(&t, NULL, queue_connector, NULL);
    ch = mynos_listenPort(queue_port);
    check("listen skips a connector that has ended",
          ch >= 0 && mynos_channelPeer(ch) == getpid());
    mynos_V(queue_sem);
    if (ch >= 0) mynos_freeChannel(ch);
    pthread_join(t, NULL);
    mynos_freeSem(queue_sem);
  }

  /* one recording at a time, its starter's (mynos-kwe) */
  {
    unsigned w[10];
    char ev[MYNOS_TRACE_EVENT_SIZE];
    int st = 0;
    pid_t child;
    mynos_trace(MYNOS_TRACE_FREE, NULL, 0);          /* none left over */
    check("start a recording", mynos_trace(MYNOS_TRACE_START, NULL, 0) == 0);
    if ((child = fork()) == 0) {
      int bits = 0;
      if (mynos_trace(MYNOS_TRACE_START, NULL, 0) == MYNOS_ERR_BUSY) bits |= 1;
      if (mynos_trace(MYNOS_TRACE_STOP, NULL, 0) == MYNOS_ERR_DENY) bits |= 2;
      if (mynos_trace(MYNOS_TRACE_READ, ev, 1) == MYNOS_ERR_DENY) bits |= 4;
      if (mynos_trace(MYNOS_TRACE_FREE, NULL, 0) == MYNOS_ERR_DENY) bits |= 8;
      _exit(bits);
    }
    waitpid(child, &st, 0);
    check("another process may not start, stop, read or free it",
          WIFEXITED(st) && WEXITSTATUS(st) == 15);
    check("and the recording goes on",
          mynos_trace(MYNOS_TRACE_INFO, w, 0) == 0 && w[0] == 1);
    w[9] = 77;
    check("its state: nine words to who asks for no more",
          mynos_trace(MYNOS_TRACE_INFO, w, 0) == 0 && w[9] == 77);
    check("the tenth, the cycle counter's rate in kHz",
          mynos_trace(MYNOS_TRACE_INFO, w, 10) == 0 && w[9] != 77 && w[9] > 1000);
    mynos_trace(MYNOS_TRACE_STOP, NULL, 0);
    mynos_trace(MYNOS_TRACE_FREE, NULL, 0);
    if ((child = fork()) == 0) {                      /* starts, never frees */
      mynos_trace(MYNOS_TRACE_START, NULL, 0);
      _exit(0);
    }
    waitpid(child, &st, 0);
    check("a recording whose owner ended is free to take",
          mynos_trace(MYNOS_TRACE_START, NULL, 0) == 0);
    mynos_trace(MYNOS_TRACE_STOP, NULL, 0);
    mynos_trace(MYNOS_TRACE_FREE, NULL, 0);
  }

  wait_checks();
  freed_channel_checks();
  pager_checks();
  region_checks();
  protection_checks();
  misc_linux_checks();
  raw_memory_checks();
#if __SIZEOF_POINTER__ == 8
  wild_address_checks();
#endif
  older_generation_check();
#if defined(__i386__) || defined(__x86_64__)
  direction_flag_checks();             /* x86's direction flag */
  simd_exception_checks();             /* x86's SIMD exception, vector 19 */
#endif
  thread_id_checks();
  thread_time_checks();

  printf("abi: %s\n", failures ? "SOME CHECKS FAILED" : "all checks passed");
  return failures;
}
