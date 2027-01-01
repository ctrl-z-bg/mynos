/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * render.c: render/1's server (render.h). The client: ports/mesa's
 * mynos_drm.c, in the place of Linux's libdrm.
 *
 * Memory: arenas of physical memory in one piece, mapped uncached (a GPU
 * that sees the caches will want otherwise: a backend's word, then), cut
 * by pages. A program may keep a buffer mapped after it gave it back, and
 * nothing here can take it from it: so its pages go to no other program
 * while it lives.
 *
 * Jobs: one queue, one thread that runs them, in order.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <errno.h>
#include <pthread.h>
#include <sys/mman.h>
#include <sys/random.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include "render.h"
#include "usage.h"

#define SERVICE  "render"
#define PROTOCOL "render/1"

#define say(...) mynos_log("gpud: render: " __VA_ARGS__)

static const struct render_backend * be;
static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;      /* all below */
static pthread_mutex_t hw = PTHREAD_MUTEX_INITIALIZER;      /* the engine (before lk) */
static pthread_cond_t work = PTHREAD_COND_INITIALIZER, news = PTHREAD_COND_INITIALIZER;

/* ---- memory ---- */

/* Arenas, taken as needed. The buffers': scattered pages (the GPU's own page
   tables put them in order; a machine hours up has no large pieces left,
   mynos-9t3u), given back once no program is left and the engine is off: no
   cache of the GPU's then holds a write to them. An address space's table
   that must be one physical piece: an arena of its own, kept for the next one. */
#define ARENAS 128
#define ARENA_PAGES 1024                      /* (more for a buffer that needs more) */
#define TOTAL_PAGES (384L << 8)               /* 384 MB */
#define BUFFER_BYTES (64L << 20)              /* (the kernel's most in one call) */
#define RETIRED 2048
struct piece { int a, first, pages; };                       /* pages 0: none */
static struct { unsigned char * p, * used; unsigned long * phys; int pages, whole; } arena[ARENAS];   /* (p NULL: none) */
static long total, loose;                     /* pages in them; in the buffers' */
static struct { struct piece m; int pid; } retired[RETIRED];
static int nretired;

static unsigned char * piece_cpu(struct piece m) { return arena[m.a].p + (size_t)m.first * 4096; }
static const unsigned long * piece_pages(struct piece m) { return arena[m.a].phys + m.first; }
static unsigned long piece_phys(struct piece m) { return *piece_pages(m); }      /* (the first page's) */

static void piece_mark(struct piece m, int v) { memset(arena[m.a].used + m.first, v, (size_t)m.pages); }

static int arena_new(int a, int pages, int whole)
{
  int i;
  if (total + pages > TOTAL_PAGES) return -1;
  arena[a].used = calloc(1, (size_t)pages);
  arena[a].phys = calloc((size_t)pages, sizeof *arena[a].phys);
  if (arena[a].used && arena[a].phys)
    arena[a].p = mynos_dmaAlloc(pages | MYNOS_DMA_UNCACHED | (whole ? 0 : MYNOS_DMA_SCATTERED), arena[a].phys);
  if (!arena[a].p) { free(arena[a].used); free(arena[a].phys); return -1; }
  if (whole) for (i = 1; i < pages; i++) arena[a].phys[i] = arena[a].phys[0] + (unsigned long)i * 4096;
  arena[a].pages = pages; arena[a].whole = whole;
  total += pages;
  if (!whole) loose += pages;
  return 0;
}

/* (hw and lk held, no session, the engine off) the buffers' arenas given
   back. A page a program still has mapped is that program's until it ends:
   the kernel counts */
static void arenas_back(void)
{
  int a, i, n = 0;
  for (a = 0; a < ARENAS; a++) {
    if (!arena[a].p || arena[a].whole) continue;
    munmap(arena[a].p, (size_t)arena[a].pages * 4096);
    free(arena[a].used); free(arena[a].phys);
    arena[a].p = NULL;
    total -= arena[a].pages;
    loose -= arena[a].pages;
  }
  for (i = 0; i < nretired; i++) if (arena[retired[i].m.a].p) retired[n++] = retired[i];
  nretired = n;
}

static void reap(void)
{
  int i, n = 0;
  for (i = 0; i < nretired; i++)
    if (mynos_processInfo(retired[i].pid) >= 0) retired[n++] = retired[i];
    else piece_mark(retired[i].m, 0);
  nretired = n;
}

/* (lk held) pages for process pid, zeroed; whole: in one physical piece */
static int piece_get(int pages, int whole, int pid, struct piece * m)
{
  int a, i, run, none = -1;
  m->pages = 0;
  if (pages <= 0) return -1;
  if (!whole) for (i = 0; i < nretired; i++)
    if (retired[i].pid == pid && retired[i].m.pages == pages) {
      *m = retired[i].m;
      retired[i] = retired[--nretired];
      goto have;
    }
  reap();
  for (a = 0; a < ARENAS; a++) {
    if (!arena[a].p) { if (none < 0) none = a; continue; }
    if (arena[a].whole != whole) continue;
    for (i = run = 0; i < arena[a].pages; i++) {
      run = arena[a].used[i] ? 0 : run + 1;
      if (run == pages) { m->a = a; m->first = i + 1 - pages; m->pages = pages; piece_mark(*m, 1); goto have; }
    }
  }
  if (none < 0) return -1;
  if ((whole || pages >= ARENA_PAGES || arena_new(none, ARENA_PAGES, 0) < 0) && arena_new(none, pages, whole) < 0) return -1;
  m->a = none; m->first = 0; m->pages = pages;
  piece_mark(*m, 1);
  return 0;                                   /* (the kernel's pages come zeroed) */
have:
  memset(piece_cpu(*m), 0, (size_t)pages * 4096);
  __sync_synchronize();
  return 0;
}

/* (lk held) given back; shown: the program saw it */
static void piece_put(struct piece * m, int pid, int shown)
{
  if (!m->pages) return;
  if (!shown) piece_mark(*m, 0);
  else {
    if (nretired == RETIRED) reap();
    if (nretired < RETIRED) { retired[nretired].m = *m; retired[nretired++].pid = pid; }
    /* (else its pages are lost until gpud's end: never another's) */
  }
  m->pages = 0;
}

/* ---- sessions ---- */

#define SESSIONS 16
#define BUFFERS 4096
#define SESSION_BYTES (256L << 20)
#define MORE 32                               /* a job's extra memory: 256 KB each */
struct buffer { struct piece m; unsigned long long gpu; long long fence; int used, closing, shown; };
struct page { volatile long long done, lost; };            /* what the program sees without asking */
static struct session {
  int used, pid, dirty;
  long long token, last, done, lost, busy;      /* (busy: its jobs' time in the engine, us) */
  unsigned long bytes;
  unsigned long long next;
  struct piece table, page;
  struct buffer * b;                          /* (BUFFERS, then MORE of the jobs') */
} sessions[SESSIONS];

static struct job { struct session * s; int engine, n; long long fence; unsigned int w[RENDER_WORDS]; } queue[256];
static unsigned int qin, qout;
static int nsessions, held, engine_up;
static long long njobs, nlost;
static long long busy_us, run_since;          /* the engine's time at work; the job in it began (0: none) */
static struct session * run_of;

/* a free range of the session's addresses, a page free after it (what runs
   past a buffer's end is caught): or 0 */
static unsigned long long room(struct session * s, unsigned long long at, unsigned long bytes)
{
  int i, asked = at != 0, turns = 0;
  if (!asked) at = s->next;
  for (;;) {
    if (at + bytes + 4096 > be->space) { if (asked || turns++) return 0; at = 1 << 20; }
    for (i = 0; i < BUFFERS + MORE; i++)
      if (s->b[i].used && at < s->b[i].gpu + (unsigned long)s->b[i].m.pages * 4096 + 4096 && s->b[i].gpu < at + bytes + 4096) break;
    if (i == BUFFERS + MORE) break;
    if (asked) return 0;
    at = s->b[i].gpu + (unsigned long)s->b[i].m.pages * 4096 + 4096;
  }
  if (!asked) s->next = at + bytes + 4096;
  return at;
}

/* (lk held) buffer k made: 0, or -1 */
static int buffer_new(struct session * s, int k, unsigned long bytes, unsigned long long at)
{
  struct buffer * b = &s->b[k];
  unsigned long long gpu;
  bytes = (bytes + 4095) & ~4095ul;
  if (s->bytes + bytes > SESSION_BYTES || !(gpu = room(s, at, bytes))) return -1;
  if (piece_get((int)(bytes / 4096), 0, s->pid, &b->m) < 0) return -1;
  b->gpu = gpu; b->fence = 0; b->closing = b->shown = 0; b->used = 1;
  s->bytes += bytes;
  be->map(piece_cpu(s->table), gpu, piece_pages(b->m), (unsigned int)(bytes / 4096));
  s->dirty = 1;
  return 0;
}

/* (lk held) the closed buffers no job uses any more */
static void buffers_sweep(struct session * s, int all)
{
  int k;
  for (k = 0; k < BUFFERS + MORE; k++) {
    struct buffer * b = &s->b[k];
    if (!b->used || !(all || (b->closing && b->fence <= s->done))) continue;
    be->map(piece_cpu(s->table), b->gpu, NULL, (unsigned int)b->m.pages);
    s->dirty = 1;
    s->bytes -= (unsigned long)b->m.pages * 4096;
    piece_put(&b->m, s->pid, b->shown);
    b->used = 0;
  }
}

static unsigned int more(void * session, int k, unsigned int * bytes)
{
  struct session * s = session;
  unsigned int at = 0;
  if (k >= MORE) return 0;
  pthread_mutex_lock(&lk);
  *bytes = 256 << 10;
  if (s->b[BUFFERS + k].used || buffer_new(s, BUFFERS + k, *bytes, 0) == 0) at = (unsigned int)s->b[BUFFERS + k].gpu;
  pthread_mutex_unlock(&lk);
  return at;
}

/* ---- the engine's thread ---- */

static int engine_ready(void)                 /* (hw held) */
{
  if (!engine_up && be->up() == 0) engine_up = 1;
  return engine_up ? 0 : -1;
}

static void * engine_thread(void * arg)
{
  (void)arg;
  pthread_mutex_lock(&lk);
  for (;;) {
    struct job j;
    struct page * p;
    int r, dirty;
    while (qin == qout || held) {
      if (!nsessions && (engine_up || loose) && !held) {          /* (nobody: no clock, no heat, no memory) */
        pthread_mutex_unlock(&lk);
        pthread_mutex_lock(&hw);
        pthread_mutex_lock(&lk);
        r = !nsessions && !held;
        { int on = r && engine_up;
          if (on) engine_up = 0;
          pthread_mutex_unlock(&lk);
          if (on) be->down(); }
        pthread_mutex_lock(&lk);
        if (r && !nsessions && !engine_up) arenas_back();
        pthread_mutex_unlock(&hw);
        continue;
      }
      pthread_cond_wait(&work, &lk);
    }
    j = queue[qout % 256];
    dirty = j.s->dirty; j.s->dirty = 0;
    pthread_mutex_unlock(&lk);
    pthread_mutex_lock(&hw);
    r = engine_ready();
    pthread_mutex_lock(&lk);
    run_of = j.s; run_since = usage_now();
    pthread_mutex_unlock(&lk);
    r = r < 0 ? -1 : be->run(piece_phys(j.s->table), dirty, j.engine, j.w, j.n, more, j.s);
    pthread_mutex_unlock(&hw);
    pthread_mutex_lock(&lk);
    { long long us = usage_now() - run_since;
      busy_us += us; j.s->busy += us;
      run_since = 0; run_of = NULL; }
    qout++;
    njobs++;
    p = (struct page *)piece_cpu(j.s->page);
    if (r < 0) {
      if (nlost++ < 20) say("pid %d's job %lld lost\n", j.s->pid, j.fence);
      p->lost = ++j.s->lost;
    }
    j.s->done = j.fence;
    __sync_synchronize();
    p->done = j.fence;
    buffers_sweep(j.s, 0);
    pthread_cond_broadcast(&news);
  }
  return NULL;
}

/* (lk held) news, or ms gone by */
static int news_wait(int ms)
{
  struct timespec t;
  clock_gettime(CLOCK_REALTIME, &t);
  t.tv_sec += ms / 1000; t.tv_nsec += ms % 1000 * 1000000L;
  if (t.tv_nsec >= 1000000000L) { t.tv_sec++; t.tv_nsec -= 1000000000L; }
  return pthread_cond_timedwait(&news, &lk, &t);
}

/* ---- requests ---- */

static void refuse(wire_writer * w, int pid, const char * why)
{
  usage_refused(pid, 0, why);
  wire_reply_error(w, why);
}

static struct session * session_open(int pid, wire_writer * w)
{
  static unsigned int id[32];
  static int nid;
  struct session * s = NULL;
  int i, ready;
  pthread_mutex_lock(&hw);
  ready = engine_ready() == 0;                /* (each time: it may be turned off since) */
  if (ready && !nid) nid = be->identity(id, 32);
  pthread_mutex_unlock(&hw);
  pthread_mutex_lock(&lk);
  for (i = 0; i < SESSIONS && !s; i++) if (!sessions[i].used) s = &sessions[i];
  if (!ready || !nid) { s = NULL; refuse(w, pid, "open: the GPU is off, or does not start (gpud status, the kernel's log)"); }
  else if (!s) refuse(w, pid, "open: too many programs use the GPU");
  else {
    memset(s, 0, sizeof *s);
    s->pid = pid;
    s->b = calloc(BUFFERS + MORE, sizeof *s->b);
    if (!s->b || piece_get((int)(be->table_bytes / 4096), !be->loose, pid, &s->table) < 0 || piece_get(1, 0, pid, &s->page) < 0 ||
        (be->made && be->made(piece_cpu(s->table), piece_pages(s->table)) < 0)) {
      piece_put(&s->table, pid, 0);
      piece_put(&s->page, pid, 0);
      free(s->b);
      s = NULL;
      refuse(w, pid, "open: no memory");
    } else {
      s->used = 1;
      s->next = 1 << 20;
      if (getrandom(&s->token, sizeof s->token, 0) != sizeof s->token) s->token = (long long)(size_t)s->b * 2654435761ll + nsessions;
      s->token &= 0x3FFFFFFFFFFFFFFFll;
      nsessions++;
      wire_reply_ok(w);
      wire_put_int(w, s->token);
      wire_put_cstring(w, be->device);
      wire_put_int(w, nid);
      for (i = 0; i < nid; i++) wire_put_int(w, id[i]);
      wire_put_int(w, (long long)be->space);
    }
  }
  pthread_cond_signal(&work);                 /* (refused, and nobody else: down again) */
  pthread_mutex_unlock(&lk);
  return s;
}

static void session_close(struct session * s)
{
  pthread_mutex_lock(&lk);
  while (s->done < s->last) news_wait(1000);
  buffers_sweep(s, 1);
  if (be->gone) be->gone(piece_phys(s->table));
  piece_put(&s->table, s->pid, 0);
  piece_put(&s->page, s->pid, 1);
  free(s->b);
  s->used = 0;
  nsessions--;
  pthread_cond_signal(&work);
  pthread_cond_broadcast(&news);
  pthread_mutex_unlock(&lk);
}

static struct buffer * buffer_of(struct session * s, long long h)
{
  return h >= 1 && h < BUFFERS && s->b[h].used && !s->b[h].closing ? &s->b[h] : NULL;
}

/* a request of session s (NULL: none open yet): the memory to send after
   the answer in *mem, *bytes */
static void request(struct session ** ps, int pid, wire_reader * r, wire_writer * w, void ** mem, unsigned int * bytes)
{
  struct session * s = *ps;
  long long n = wire_get_int(r);
  *mem = NULL;
  if (r->error || (!s && n != 0 && n != 5) || (s && n == 0)) { wire_reply_error(w, "a request out of its place"); return; }
  switch (n) {
  case 0:
    if (!wire_at_end(r)) { wire_reply_error(w, "open: no arguments"); return; }
    if ((*ps = s = session_open(pid, w))) { *mem = piece_cpu(s->page); *bytes = 4096; }
    return;
  case 1: {                                   /* create (bytes, address or 0): handle, address */
    long long size = wire_get_int(r), at = wire_get_int(r);
    int k;
    if (r->error || !wire_at_end(r) || size <= 0 || size > BUFFER_BYTES || at < 0 || (at & 4095) ||
        (at && at < (1 << 20)) || (unsigned long long)at >= be->space) {
      wire_reply_error(w, "create: (bytes up to 64 MB, an address on a page or 0)"); return;
    }
    pthread_mutex_lock(&lk);
    for (k = 1; k < BUFFERS && s->b[k].used; k++) ;
    if (k == BUFFERS || buffer_new(s, k, (unsigned long)size, (unsigned long long)at) < 0) {
      if (at) wire_reply_error(w, "create: no memory, or no room there");
      else refuse(w, pid, "create: no memory for a buffer");
    }
    else { wire_reply_ok(w); wire_put_int(w, k); wire_put_int(w, (long long)s->b[k].gpu); }
    pthread_mutex_unlock(&lk);
    return;
  }
  case 2: case 3: {                           /* map (handle), close (handle) */
    long long h = wire_get_int(r);
    struct buffer * b;
    pthread_mutex_lock(&lk);
    if (r->error || !wire_at_end(r) || !(b = buffer_of(s, h))) wire_reply_error(w, "no such buffer");
    else {
      wire_reply_ok(w);
      if (n == 2) { b->shown = 1; *mem = piece_cpu(b->m); *bytes = (unsigned int)b->m.pages * 4096; }
      else { b->closing = 1; b->fence = s->last; buffers_sweep(s, 0); }
    }
    pthread_mutex_unlock(&lk);
    return;
  }
  case 4: {                                   /* submit (engine, fences to wait for, words): fence */
    struct job j;
    long long e = wire_get_int(r), k, i, bad = 0;
    memset(&j, 0, sizeof j);
    k = wire_get_int(r);
    if (r->error || k < 0 || k > 64) bad = 1;
    else for (i = 0; i < k; i++) if (wire_get_int(r) > s->last) bad = 1;   /* (one queue: those before are done first) */
    k = bad ? 0 : wire_get_int(r);
    if (r->error || bad || e < 0 || e >= be->engines || k < 1 || k > RENDER_WORDS) { wire_reply_error(w, "submit: (engine, earlier fences, up to 16 words)"); return; }
    for (i = 0; i < k; i++) j.w[i] = (unsigned int)wire_get_int(r);
    if (r->error || !wire_at_end(r)) { wire_reply_error(w, "submit: its words"); return; }
    pthread_mutex_lock(&lk);
    while (qin - qout >= 256) news_wait(1000);
    j.s = s; j.engine = (int)e; j.n = (int)k; j.fence = ++s->last;
    queue[qin++ % 256] = j;
    pthread_cond_signal(&work);
    pthread_mutex_unlock(&lk);
    wire_reply_ok(w);
    wire_put_int(w, j.fence);
    return;
  }
  case 5: {                                   /* wait (token, fence, ms): done?, jobs lost so far */
    long long token = wire_get_int(r), fence = wire_get_int(r), ms = wire_get_int(r);
    struct timespec t0, t;
    int i;
    if (r->error || !wire_at_end(r) || ms < 0 || ms > 2000) { wire_reply_error(w, "wait: (token, fence, up to 2000 ms)"); return; }
    clock_gettime(CLOCK_MONOTONIC, &t0);
    pthread_mutex_lock(&lk);
    for (;;) {
      long long left;
      for (i = 0; i < SESSIONS && !(sessions[i].used && sessions[i].token == token); i++) ;
      if (i == SESSIONS) { wire_reply_error(w, "wait: no such session"); break; }
      clock_gettime(CLOCK_MONOTONIC, &t);
      left = ms - (t.tv_sec - t0.tv_sec) * 1000 - (t.tv_nsec - t0.tv_nsec) / 1000000;
      if (sessions[i].done >= fence || left <= 0) {
        wire_reply_ok(w);
        wire_put_bool(w, sessions[i].done >= fence);
        wire_put_int(w, sessions[i].lost);
        break;
      }
      news_wait((int)left);
    }
    pthread_mutex_unlock(&lk);
    return;
  }
  }
  wire_reply_error(w, "render/1 has no such request");
}

static void * connection(void * arg)
{
  int ch = (int)(long)arg, pid = mynos_channelPeer(ch), describe = 0;
  struct session * s = NULL;
  mynos_msg_t * m;
  while (!describe && mynos_recv(ch, &m, 0, s ? 0 : 2000) >= 0) {
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int len, bytes = 0;
    void * mem = NULL;
    int bad;
    wire_writer_init(&w);
    wire_reader_init(&r, m->start, m->size);
    id = wire_get_string(&r, &len);
    if (!r.error && len == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, len) && !s) {
      describe = 1;
      wire_reply_description(&w, PROTOCOL, "A GPU's 3D engine for programs (gpud): a session is a connection; see doc/decisions/gpu.md.",
                             NULL, 0);
    } else if (r.error || len != strlen(PROTOCOL) || memcmp(id, PROTOCOL, len)) wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    else request(&s, pid, &r, &w, &mem, &bytes);
    mynos_freeMsg(&m);
    bad = w.error || mynos_send(ch, w.buf, w.len, 0) < 0 || (mem && mynos_send(ch, mem, bytes, MYNOS_IPC_SHARED | MYNOS_IPC_UNCACHED) < 0);
    wire_writer_free(&w);
    if (bad || !s) break;
  }
  if (s) session_close(s);
  mynos_freeChannel(ch);
  return NULL;
}

static void * listener(void * arg)
{
  int port = (int)(long)arg;
  pthread_attr_t a;
  pthread_attr_init(&a);
  pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
  for (;;) {
    pthread_t t;
    int ch = mynos_listenPort(port);
    if (ch >= 0 && pthread_create(&t, &a, connection, (void *)(long)ch) != 0) mynos_freeChannel(ch);
  }
  return NULL;
}

int render_serve(const struct render_backend * b)
{
  static int port = -1;
  pthread_t t;
  if (port >= 0) return 0;
  be = b;
  if ((port = mynos_registryRegister(SERVICE)) < 0) { say("cannot register %s (%d)\n", SERVICE, port); return -1; }
  if (pthread_create(&t, NULL, engine_thread, NULL) || pthread_create(&t, NULL, listener, (void *)(long)port)) { say("no thread\n"); return -1; }
  say("3D for programs (" PROTOCOL "): %s\n", b->device);
  return 0;
}

void render_hold(void)
{
  int was;
  pthread_mutex_lock(&hw);
  pthread_mutex_lock(&lk);
  held = 1;
  was = engine_up; engine_up = 0;
  pthread_mutex_unlock(&lk);
  if (was) be->down();
}

void render_free(void)
{
  pthread_mutex_lock(&lk);
  held = 0;
  pthread_cond_signal(&work);
  pthread_mutex_unlock(&lk);
  pthread_mutex_unlock(&hw);
}

void render_status(char * out, int n)
{
  long pages = 0;
  int a, i;
  *out = 0;
  if (!be) return;
  pthread_mutex_lock(&lk);
  for (a = 0; a < ARENAS; a++) for (i = 0; arena[a].p && i < arena[a].pages; i++) pages += arena[a].used[i];
  snprintf(out, (size_t)n, "render/1: %d programs, %lld jobs, %lld lost; memory %ld KB in %ld KB; the engine %s\n", nsessions,
           njobs, nlost, pages * 4, total * 4, engine_up ? "on" : "off");
  pthread_mutex_unlock(&lk);
}

/* ---- for gpu/1's usage ---- */

long long render_busy(void)
{
  long long us;
  pthread_mutex_lock(&lk);
  us = busy_us + (run_since ? usage_now() - run_since : 0);
  pthread_mutex_unlock(&lk);
  return us;
}

/* (the number and the users in one turn of the lock: a count, then as many) */
void render_users(wire_writer * w, int k, int extra)
{
  int i;
  pthread_mutex_lock(&lk);
  for (i = 0; i < SESSIONS; i++) extra += sessions[i].used != 0;
  wire_put_int(w, extra);
  for (i = 0; i < SESSIONS; i++) {
    struct session * s = &sessions[i];
    if (s->used) usage_user(w, s->pid, 0, k, "3D", s->busy + (run_of == s ? usage_now() - run_since : 0), s->done, s->lost, (long long)s->bytes);
  }
  pthread_mutex_unlock(&lk);
}

void render_refusals(wire_writer * w) { usage_refusals(w); }
