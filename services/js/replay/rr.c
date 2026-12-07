/* jsd recorded, and replayed (a diagnostic, mynos-85zk.8): linked into
   either jsd, its source as it is: the names its objects call are changed
   to rr_NAME's (objcopy), libmynos's own stay (its files' messages).

   Recording (in MyNOS): each request to jsd and its answer, each DOM call
   and its reply, each clock jsd's thread reads, in memory; after SECONDS
   from the first request, all in /disk/jsd.rec. Random bytes are a fixed
   sequence, here and in the replay (never for real use).

   Replaying (-DREPLAY; in MyNOS or on Linux: no message is sent): the
   requests again, one after the other, the DOM's calls answered from the
   recording. How long jsd itself took, beside what it took live: the same
   work, so what differs is the system under it. */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdarg.h>
#include <time.h>
#include <unistd.h>
#include <fcntl.h>
#include <pthread.h>
#include <mynos.h>

#ifndef SECONDS
#define SECONDS 25
#endif


#ifdef V8ENGINE
int rr_engine_clock(clockid_t id, struct timespec * t);
int __real_clock_gettime(clockid_t id, struct timespec * t);
int __wrap_clock_gettime(clockid_t id, struct timespec * t) { return rr_engine_clock(id, t); }
#define clock_gettime __real_clock_gettime
#endif

static int64_t real_ns(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000000LL + t.tv_nsec;
}

/* an event: its type, a length, a time, then its bytes
   Q a request, A jsd's answer, S sent elsewhere (the DOM), D its reply,
   C a clock read (time: what it said; length: which clock, no bytes) */
struct ev { int32_t type; uint32_t len; int64_t t; };

static pthread_t serving;
static int serving_set;
static int mine(void) { return serving_set && pthread_equal(pthread_self(), serving); }

ssize_t rr_getrandom(void * p, size_t n, unsigned int flags)
{
  static uint64_t x = 88172645463325252ULL;
  for (size_t i = 0; i < n; i++) { x ^= x << 13; x ^= x >> 7; x ^= x << 17; ((uint8_t *)p)[i] = (uint8_t)(x >> 24); }
  (void)flags;
  return (ssize_t)n;
}

#include <sys/time.h>
int rr_clock_gettime(clockid_t id, struct timespec * t);
int rr_gettimeofday(struct timeval * v, void * z)
{
  struct timespec t;
  (void)z;
  rr_clock_gettime(CLOCK_REALTIME, &t);
  v->tv_sec = t.tv_sec; v->tv_usec = t.tv_nsec / 1000;
  return 0;
}


#ifndef REPLAY


#define CHUNK (8u << 20)
struct chunk { struct chunk * next; size_t used, size; char b[]; };
static struct chunk * first, * last;
static int on = 1, reqch = -1;
static int64_t began;

static void put(int type, const void * b, uint32_t len, int64_t t, int bytes)
{
  struct ev e = { type, len, t };
  size_t n = sizeof e + (bytes ? (len + 7u) & ~7u : 0);
  if (!last || last->used + n > last->size) {
    size_t size = n > CHUNK ? n : CHUNK;
    struct chunk * c = malloc(sizeof *c + size);
    if (!c) { on = 0; return; }
    c->next = NULL; c->used = 0; c->size = size;
    if (last) last->next = c; else first = c;
    last = c;
  }
  memcpy(last->b + last->used, &e, sizeof e);
  if (bytes && len) memcpy(last->b + last->used + sizeof e, b, len);
  last->used += n;
}

static void dump(void)
{
  size_t all = 0;
  int fd;
  on = 0;
  fd = open("/disk/jsd.rec", O_WRONLY | O_CREAT | O_TRUNC, 0644);
  for (struct chunk * c = first; c && fd >= 0; c = c->next) {
    size_t at = 0;
    while (at < c->used) {
      ssize_t r = write(fd, c->b + at, c->used - at > 65536 ? 65536 : c->used - at);
      if (r <= 0) { mynos_log("jsd recording: write failed\n"); break; }
      at += (size_t)r;
    }
    all += at;
  }
  if (fd >= 0) close(fd);
  mynos_log("jsd recording: %lu KB in /disk/jsd.rec\n", (unsigned long)(all >> 10));
}

int rr_mynos_listenPort(int port)
{
  if (!serving_set) { serving = pthread_self(); serving_set = 1; }
  if (on && began && real_ns() - began > SECONDS * 1000000000LL) dump();
  return reqch = mynos_listenPort(port);
}
int rr_mynos_recv(int ch, mynos_msg_t ** m, unsigned int flags, unsigned int timeout)
{
  int r = mynos_recv(ch, m, flags, timeout);
  if (on && mine() && r >= 0 && m && *m) {
    int64_t t = real_ns();
    if (!began) began = t;
    put(ch == reqch ? 'Q' : 'D', (*m)->start, (*m)->size, t, 1);
  }
  return r;
}
int rr_mynos_send(int ch, void * buf, unsigned int len, unsigned int flags)
{
  if (on && mine()) put(ch == reqch ? 'A' : 'S', buf, len, real_ns(), 1);
  return mynos_send(ch, buf, len, flags);
}
static int clock_of(int k, clockid_t id, struct timespec * t)
{
  int r = clock_gettime(id, t);
  if (on && began && r == 0 && mine()) put('C', NULL, (uint32_t)k, t->tv_sec * 1000000000LL + t->tv_nsec, 0);
  return r;
}
int rr_clock_gettime(clockid_t id, struct timespec * t) { return clock_of((int)id & 7, id, t); }
/* (V8's own readings, Date.now's among them, apart from jsd's) */
int rr_engine_clock(clockid_t id, struct timespec * t) { return clock_of(((int)id & 7) | 8, id, t); }

#else /* REPLAY */

struct rec { struct ev e; const char * b; uint32_t h; int next, used; };
static struct rec * ev;
static int nev, pos = -1, curq = -1;
#define HN 65536
static int heads[HN];
static int64_t last_clock[16], stub_ns, q_began, q_stub;
static long calls, exact, near_, again, missed, answers, same;
static long long work, live;
struct qt { int i; long long live, now; };
static struct qt * qts;
static int nqt;

#ifdef PROF          /* (build/replay's quickjs-prof.c, or prof-v8.cc: a sampler, on Linux) */
void js_prof_start(void);
extern int js_prof_on;        /* (a request of JSD_OVER ms or more, live: sampled) */
void js_prof_dump(const char * name);
#ifdef V8ENGINE
extern int js_prof_request;
#else
void js_prof_rt(void * rt);
void * JS_NewRuntime(void);
void * rr_JS_NewRuntime(void) { void * rt = JS_NewRuntime(); js_prof_rt(rt); return rt; }
#endif
#endif

/* JSD_TRACE: a file with each request, DOM call and clock read, to compare
   two replays that should be the same */
static FILE * tracef;
static void trace(const char * k, long long a, const char * b, uint32_t n)
{
  if (!tracef) return;
  fprintf(tracef, "%s %lld ", k, a);
  for (uint32_t i = 0; i < n && i < 200; i++) fputc(b[i] >= 32 && b[i] < 127 ? b[i] : '.', tracef);
  fputc('\n', tracef);
}

static uint32_t hash(const char * b, uint32_t n)
{
  uint32_t h = 2166136261u;
  for (uint32_t i = 0; i < n; i++) h = (h ^ (uint8_t)b[i]) * 16777619u;
  return h;
}

static void load(void)
{
  const char * name = getenv("JSD_REC");
  int fd = open(name ? name : "/disk/jsd.rec", O_RDONLY), cap = 0;
  size_t size = 0, room = 0, at = 0;
  char * d = NULL;
  ssize_t r;
  if (fd < 0) { printf("no recording\n"); exit(1); }
  do {
    if (size == room) { room = room ? room * 2 : 64u << 20; d = realloc(d, room); if (!d) { printf("no memory\n"); exit(1); } }
    r = read(fd, d + size, room - size > 1048576 ? 1048576 : room - size);
    if (r > 0) size += (size_t)r;
  } while (r > 0);
  close(fd);
  while (at + sizeof(struct ev) <= size) {
    struct ev e;
    memcpy(&e, d + at, sizeof e);
    if (nev == cap) { cap = cap ? cap * 2 : 1 << 20; ev = realloc(ev, (size_t)cap * sizeof *ev); if (!ev) { printf("no memory\n"); exit(1); } }
    at += sizeof e;
    ev[nev] = (struct rec){ e, d + at, 0, -1, 0 };
    if (e.type != 'C') at += (e.len + 7u) & ~7u;
    if (at > size) break;
    nev++;
  }
  memset(heads, -1, sizeof heads);
  for (int i = nev - 1; i >= 0; i--)
    if (ev[i].e.type == 'S') { ev[i].h = hash(ev[i].b, ev[i].e.len); ev[i].next = heads[ev[i].h % HN]; heads[ev[i].h % HN] = i; }
  qts = calloc((size_t)nev + 1, sizeof *qts);
  setvbuf(stdout, NULL, _IOLBF, 0);
  if (getenv("JSD_TRACE")) tracef = fopen(getenv("JSD_TRACE"), "w");
  printf("%d events, %lu KB\n", nev, (unsigned long)(size >> 10));
}

static int by_diff(const void * a, const void * b)
{
  const struct qt * x = a, * y = b;
  long long dx = x->now > x->live ? x->now : x->live, dy = y->now > y->live ? y->now : y->live;
  return dx < dy ? 1 : dx > dy ? -1 : 0;
}

static void report(void)
{
#ifdef PROF
  js_prof_dump(getenv("JSD_PROF"));
#endif
  printf("requests %d: jsd's own work live %lld ms, replayed %lld ms\n", nqt, live / 1000000, work / 1000000);
  printf("answers the same %ld of %ld; DOM calls %ld: as recorded %ld, found elsewhere %ld, answered again %ld, not found %ld\n",
         same, answers, calls, exact, near_, again, missed);
  qsort(qts, (size_t)nqt, sizeof *qts, by_diff);
  for (int i = 0; i < nqt && i < 25; i++) {
    const char * b = ev[qts[i].i].b;
    uint32_t n = ev[qts[i].i].e.len;
    char t[71];
    uint32_t k = 0;
    for (uint32_t j = 0; j < n && k < 70; j++) if (b[j] >= 32 && b[j] < 127) t[k++] = b[j];
    t[k] = 0;
    printf("%6d live %6lld ms, replayed %6lld ms, %8u bytes: %s\n", qts[i].i, qts[i].live / 1000000, qts[i].now / 1000000, n, t);
  }
  fflush(stdout);
  _exit(0);
}

int rr_mynos_registryRegister(char * name) { (void)name; load(); return 3; }
int rr_mynos_registryLookUp(char * name) { (void)name; return 5; }
int rr_mynos_connectToPort(int port) { (void)port; return 2; }
int rr_mynos_channelPeer(int ch) { (void)ch; return 7; }
int rr_mynos_processInfo(int pid) { (void)pid; return MYNOS_PROC_ALIVE; }
int rr_mynos_freeChannel(int ch) { (void)ch; return 0; }
int rr_mynos_freeMsg(mynos_msg_t ** m) { if (*m) { free((*m)->start); free(*m); *m = NULL; } return 0; }
void rr_mynos_sleep(unsigned long us)
{
  struct timespec t = { (time_t)(us / 1000000), (long)(us % 1000000) * 1000 };
  nanosleep(&t, NULL);
}
int rr_mynos_log(const char * f, ...)
{
  va_list a;
  va_start(a, f); vprintf(f, a); va_end(a);
  return 0;
}
int rr_mynos_threadCreate(void * (*f)(void *), void * arg, void * stack, int flags)
{
  pthread_t t;
  pthread_attr_t at;
  (void)stack; (void)flags;
  pthread_attr_init(&at);
  pthread_attr_setstacksize(&at, 256u << 20);
  return pthread_create(&t, &at, f, arg) == 0 ? 1 : -1;
}

/* (jsd-v8's flags, /disk/jsd-v8.flags: on Linux in the folder JSD_DISK) */
FILE * rr_fopen(const char * name, const char * mode)
{
  const char * d = getenv("JSD_DISK");
  char b[512];
  if (d && strncmp(name, "/disk/", 6) == 0) { snprintf(b, sizeof b, "%s/%s", d, name + 6); name = b; }
  return fopen(name, mode);
}

static void end_request(void)
{
  if (curq >= 0) {
    long long l = 0;
    int64_t s = 0, now = real_ns() - q_began - (stub_ns - q_stub);
    for (int i = curq + 1; i < nev && ev[i].e.type != 'Q'; i++) {
      if (ev[i].e.type == 'S') s = ev[i].e.t;
      if (ev[i].e.type == 'D' && s) { l -= ev[i].e.t - s; s = 0; }
      if (ev[i].e.type == 'A') { l += ev[i].e.t - ev[curq].e.t; break; }
    }
    qts[nqt++] = (struct qt){ curq, l, now };
    live += l; work += now;
    curq = -1;
  }
}

int rr_mynos_listenPort(int port)
{
  (void)port;
  if (!serving_set) {
    serving = pthread_self(); serving_set = 1;
#ifdef PROF
    js_prof_start();
#endif
  }
  end_request();
  do pos++; while (pos < nev && ev[pos].e.type != 'Q');
  if (pos >= nev) report();
  return 1;
}

static int give(mynos_msg_t ** m, int i)
{
  *m = malloc(sizeof **m);
  (*m)->start = malloc(ev[i].e.len + 1);
  memcpy((*m)->start, ev[i].b, ev[i].e.len);
  (*m)->size = ev[i].e.len;
  (*m)->isShort = 1;
  return 0;
}

static char * asked;
static uint32_t asked_len;

int rr_mynos_send(int ch, void * buf, unsigned int len, unsigned int flags)
{
  (void)flags;
  if (ch == 1) {
    end_request();
    answers++;
    for (int i = pos; i < nev && (i == pos || ev[i].e.type != 'Q'); i++)
      if (ev[i].e.type == 'A') { same += ev[i].e.len == len && !memcmp(ev[i].b, buf, len); pos = i; break; }
    return 0;
  }
  int64_t t = real_ns();
  asked = realloc(asked, len + 1);
  memcpy(asked, buf, len);
  asked_len = len;
  stub_ns += real_ns() - t;
  return 0;
}

static int is(int i, uint32_t h) { return ev[i].h == h && ev[i].e.len == asked_len && !memcmp(ev[i].b, asked, asked_len); }
static int reply_of(int i) { for (i++; i < nev && ev[i].e.type != 'Q' && ev[i].e.type != 'S'; i++) if (ev[i].e.type == 'D') return i; return -1; }

int rr_mynos_recv(int ch, mynos_msg_t ** m, unsigned int flags, unsigned int timeout)
{
  (void)flags; (void)timeout;
  if (ch == 1) {
    give(m, pos);
    curq = pos; q_stub = stub_ns;
    trace("Q", pos, ev[pos].b, ev[pos].e.len);
#ifdef PROF
    {
      const char * o = getenv("JSD_OVER");
      int i = curq + 1;
#ifdef V8ENGINE
      js_prof_request = curq;
#endif
      while (i < nev && ev[i].e.type != 'A' && ev[i].e.type != 'Q') i++;
      js_prof_on = i < nev && ev[i].e.t - ev[curq].e.t >= (o ? atol(o) : 0) * 1000000LL;
    }
#endif
    q_began = real_ns();
    return 0;
  }
  int64_t t = real_ns();
  uint32_t h = hash(asked, asked_len);
  trace("S", pos, asked, asked_len);
  int i, at = -1, old = -1, r;
  calls++;
  for (i = pos + 1; i < nev && ev[i].e.type == 'C'; i++) ;
  if (i < nev && ev[i].e.type == 'S' && !ev[i].used && is(i, h)) { at = i; exact++; }
  else {
    for (i = heads[h % HN]; i >= 0; i = ev[i].next) {
      if (!is(i, h)) continue;
      if (!ev[i].used && i > pos) { at = i; break; }
      old = i;
    }
    if (at >= 0) near_++;
    else if (old >= 0) { at = old; again++; }
  }
  if (at < 0 || (r = reply_of(at)) < 0) {
    if (missed++ < 12) {
      printf("not found: ");
      for (uint32_t j = 0; j < asked_len && j < 120; j++) if (asked[j] >= 32 && asked[j] < 127) putchar(asked[j]);
      putchar('\n');
    }
    stub_ns += real_ns() - t;
    return -1;
  }
  ev[at].used = 1;
  /* (the place moves on within this request alone) */
  if (at > pos) {
    for (i = pos + 1; i < at && ev[i].e.type != 'Q'; i++) ;
    if (i == at) pos = r;
  }
  give(m, r);
  stub_ns += real_ns() - t;
  return 0;
}

static int clock_at[16];         /* the last reading given, by stream */
static int clock_of(int k, struct timespec * t)
{
  if (!nev) return clock_gettime(k & 7, t);
  if (mine()) {
    int i;
    last_clock[k] += 1000;
    for (i = (clock_at[k] > pos ? clock_at[k] : pos) + 1; i < nev && ev[i].e.type == 'C'; i++)
      if ((int)ev[i].e.len == k) { last_clock[k] = ev[i].e.t; clock_at[k] = i; break; }
  }
  if (last_clock[k] <= 1000000)
    for (int i = 0; i < nev; i++) if (ev[i].e.type == 'C' && (int)ev[i].e.len == k) { last_clock[k] = ev[i].e.t; break; }
  t->tv_sec = last_clock[k] / 1000000000LL; t->tv_nsec = last_clock[k] % 1000000000LL;
  if (mine()) { char c[4] = { 'C', (char)(k < 10 ? '0' + k : 'a' + k - 10), 0 }; trace(c, last_clock[k], "", 0); }
  return 0;
}
int rr_clock_gettime(clockid_t id, struct timespec * t) { return clock_of((int)id & 7, t); }
int rr_engine_clock(clockid_t id, struct timespec * t) { return clock_of(((int)id & 7) | 8, t); }

#endif
