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
 * jsd: the JavaScript service (registered as "js", protocol js/1, module
 * Js on the OCaml side; doc/decisions/browser.md, M6), QuickJS-ng
 * (third_party/quickjs-ng). A program makes a context (a page's), runs
 * code in it, and gets the value or the exception, and what console
 * printed. Each context is a runtime of its own: its memory limited, its
 * stack limited, a run stopped after RUN_MS. In C, a process of its own:
 * a page's scripts are untrusted, and a fault here does not take the
 * browser down. The DOM comes next: handles to the browser's nodes.
 * Each page's runtime has a thread (mynos-3a9g.89.3.5, as jsd-v8's), so
 * that pages' scripts run side by side: the front thread receives the
 * requests and queues each to its runtime's thread, which serves them in
 * order. [lk] guards what they share: the contexts' table, the queues,
 * the DOM's services; a runtime is touched by its own thread alone.
 *
 * JSD_OCAML (the 64-bit builds: doc/decisions/libdom.md, mynos-cizl):
 * OCaml's runtime in jsd, with Ariadne's core (its DOM) linked in
 * (jsdom.ml); each page's runtime's thread is then an OCaml domain's, so
 * that the pages' calls into OCaml do not wait on one another's lock.
 */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE            /* (pthread_getattr_np: the stack a thread has) */
#endif
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/random.h>
#include <unistd.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "../../third_party/quickjs-ng/quickjs.h"
#include "webcrypto.h"
#include "jscache.h"
#ifdef JSD_OCAML
#define CAML_NAME_SPACE
#include <caml/alloc.h>
#include <caml/callback.h>
#include <caml/mlvalues.h>
#include <caml/threads.h>
#endif

#define SERVICE  "js"
#define PROTOCOL "js/1"
#define MAXCTX 256   /* contexts, all pages' (a page of ad iframes passes 32) */
#define MEMORY (512 * 1024 * 1024)      /* a page's heap, at most (an SPA's passes 64 MB in QuickJS) */
/* JavaScript's recursion: the service runs on a stack of its own, BIG
   (QuickJS's interpreter takes about 1 KB of C stack a call: browsers
   allow some 10000 calls), JavaScript given all but a megabyte of it;
   without it, on the process's 1 MB stack (USER_STACK_NPAGES), 768 KB */
#define BIG (16 * 1024 * 1024)
static const size_t stack_limit = BIG - 1024 * 1024;   /* (a runtime's thread's stack: BIG) */
#define RUN_MS 20000                     /* a run's script's time, then an exception */
#define JOB_MS 5000                      /* each of its promise jobs' at least */
#define RUN_CAP_MS 60000                 /* a run's whole, its jobs too (one page's
                                            runaway would hold jsd's others) */
#define CONSOLE_MAX (256 * 1024)         /* what console keeps of a run */

/* a runtime's state, shared by its contexts (a page's, and its same-origin
   frames' realms): the run's deadline, the context whose run it is */
/* a run's reads of the page (dcache): a request's bytes, its reply's */
struct dentry { char * key; unsigned int klen; char * val; unsigned int vlen; };
#define DCACHE 2048                      /* entries (a power of 2); full: emptied */

/* a request for a runtime's thread; m NULL: its program has ended, its
   contexts to free (mynos-3a9g.89.3.5: jsd-v8's design, jsd-v8.cc) */
struct job { int ch, caller; mynos_msg_t * m; struct job * next; };

/* a page's runtime, and its thread: [lk] guards the contexts' table, the
   queues, the DOM's services; a runtime is touched by its own thread alone */
struct rtstate {
  struct job * jobs, * last;             /* its requests (under lk) */
  pthread_cond_t cv;
  JSRuntime * rt;                        /* made by its thread (NULL: not yet, or freed) */
  int dom_ch;                            /* its session with its DOM's service, -1: none */
  long deadline;                         /* ms, while running */
  int copy_gen;                          /* JSD_OCAML: one more at each run's start and each call that may
                                            change a tree: a copy synced at another is synced again */
  int copy_live;                         /* a copy synced once: calls that may change a tree go as "~op",
                                            their answers bring what changed */
  char * batch;                          /* writes made on the copy, kept back for Ariadne (setAttr,
                                            removeAttr): its fields, sent before the next call */
  size_t batch_len, batch_cap;
  int batch_n;
  char batch_sid[32];                    /* the session they are for */
  struct context * running;
  /* what a freed context's functions find in its place (a page keeps a
     removed frame's): this runtime, no page, no number; not its entry in
     ctxs[], another page's by then */
  struct context * gone;
  int users;
  struct dentry * dcache;                /* DCACHE entries, or NULL */
  int dcache_n;
  /* __private's names: one private symbol a name, the same in every
     context of the runtime (a page's realms pass objects between them) */
  struct pname { char * name; JSValue sym; } * pnames;
  int pnames_n, pnames_cap;
};

struct context {
  int taken;                             /* its place (under lk): made, or being made or freed */
  int used, id, owner;                   /* used: found by its number (under lk) */
  int doomed;                            /* its program has ended: to be freed */
  JSRuntime * rt;
  struct rtstate * rs;
  JSContext * cx;
  char * out;                            /* console's text in this run */
  size_t out_len, out_cap;
  char dom[64];                          /* the DOM's service (the browser's), or "" */
  int dom_svc;                           /* ... its entry in doms[] (-1: none) */
  int audio;                             /* it called __audio (mediad's
                                            objects to forget with it) */
  int mse;                               /* it called __mse (likewise) */
  int rtc;                               /* it called __rtc (its calls, rtcd's) */
  /* promises rejected with no handler yet (the HTML Standard's "about to
     be notified rejected promises"): told after the run's jobs */
  JSValue unhandled[32][2];              /* the promise, the reason */
  int n_unhandled;
  /* a realm a script made (__realm): that script's context, until its owner
     speaks to this one for the first time. The owner is told its number by
     the script, once the realm is ready: a page closed meanwhile never tells
     it, and nobody would free it, nor the page's whole runtime with it
     (mynos-lqqb): it goes with its maker */
  int maker;
};

static struct context ctxs[MAXCTX];
static int next_id = 1;
static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;
#define LOCK() pthread_mutex_lock(&lk)
#define UNLOCK() pthread_mutex_unlock(&lk)

static long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000L;
}

static long long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

/* ---- a run's reads of the page, remembered until it writes: each call
   is a round trip to the browser (Repubblica's timers make 17 000 a run,
   6 000 of them getComputedStyle's, 9 000 body, documentElement,
   ownerDocument), and within a run (its jobs too) the page changes only
   by the run's own writes. Per runtime (a page and its same-origin
   frames' realms: one's write empties it for all); emptied at each run's
   start (the browser's changes, the user's, come between runs) and at any
   call not in [reads]: only operations that answer from the tree, its
   styles and its layout, with no effect. Also the tree's version (only
   the run's own writes change it, and they empty this) and CSS's parsers
   (their answer is their text's): the prelude's document.styleSheets
   asks for the version at each length and item, so each access emptied
   this, and its querySelectorAll("style, link") walked the whole tree
   again (Google's ads on radio24: 5600 walks, 19 s in one timer;
   mynos-3a9g.81) ---- */
static const char * const reads[] = {
  "body", "documentElement", "head", "ownerDocument", "parent", "root", "children", "ends", "next", "prev",
  "computed", "box", "boxes", "viewport", "pageHeight", "offsetParent", "getAttr", "getAttrNS", "attrNames",
  "query", "queryAll", "closest", "matches", "byTag", "byClass", "byId", "shadowRootOf",
  "getAttrNode", "attrList", "content", "queryAllDeep", "isValue",
  "domVersion", "cssParseDecls", "cssParseValue", "cssParseSheet", "cssParseRule", "cssMediaList", NULL
};
static int is_read(const char * op, size_t n)
{
  int i;
  for (i = 0; reads[i]; i++) if (strlen(reads[i]) == n && !memcmp(reads[i], op, n)) return 1;
  return 0;
}
static unsigned int dhash(const char * k, unsigned int n)
{
  unsigned int h = 2166136261u, i;
  for (i = 0; i < n; i++) h = (h ^ (unsigned char)k[i]) * 16777619u;
  return h;
}
static void dcache_clear(struct rtstate * rs)
{
  int i;
  if (!rs->dcache || rs->dcache_n == 0) return;
  for (i = 0; i < DCACHE; i++)
    if (rs->dcache[i].key) { free(rs->dcache[i].key); free(rs->dcache[i].val); rs->dcache[i].key = NULL; }
  rs->dcache_n = 0;
}
static struct dentry * dcache_find(struct rtstate * rs, const char * k, unsigned int n)
{
  unsigned int i, j;
  if (!rs->dcache) return NULL;
  for (j = 0, i = dhash(k, n) & (DCACHE - 1); j < DCACHE && rs->dcache[i].key; j++, i = (i + 1) & (DCACHE - 1))
    if (rs->dcache[i].klen == n && !memcmp(rs->dcache[i].key, k, n)) return &rs->dcache[i];
  return NULL;
}
static void dcache_add(struct rtstate * rs, const char * k, unsigned int n, const char * v, unsigned int vn)
{
  unsigned int i;
  char * kc, * vc;
  if (!rs->dcache && !(rs->dcache = calloc(DCACHE, sizeof *rs->dcache))) return;
  if (rs->dcache_n >= DCACHE / 2) dcache_clear(rs);
  kc = malloc(n); vc = malloc(vn ? vn : 1);
  if (!kc || !vc) { free(kc); free(vc); return; }
  memcpy(kc, k, n); memcpy(vc, v, vn);
  for (i = dhash(k, n) & (DCACHE - 1); rs->dcache[i].key; i = (i + 1) & (DCACHE - 1)) ;
  rs->dcache[i].key = kc; rs->dcache[i].klen = n; rs->dcache[i].val = vc; rs->dcache[i].vlen = vn;
  rs->dcache_n++;
}
static __thread long dom_cached;          /* (a thread's run's, as the two below) */
/* JSD_NO_DCACHE (set at build): no reads remembered (to compare) */
#ifdef JSD_NO_DCACHE
static const int dcache_on = 0;
#else
static const int dcache_on = 1;
#endif

/* a run's calls to the DOM's service: how many, the time waited for them,
   that of the registry's lookups among it (a slow run logs them) */
static __thread long dom_calls, dom_lookups;
static __thread long copy_answered, copy_syncs, copy_entries, copy_piggy, copy_batched;   /* a run's, JSD_OCAML */
static __thread long long copy_sync_us, copy_apply_us, copy_ariadne_us;
/* all runs' (all pages'), for /disk/jsd-totals: a line every 10 s while
   they move (the measures of doc/decisions/libdom.md) */
static long long tot_run_us, tot_dom_us, tot_sync_us, tot_apply_us, tot_ariadne_us;
static long tot_runs, tot_calls, tot_answered, tot_syncs, tot_entries, tot_piggy, tot_batched;
static __thread long long dom_us, lookup_us;
/* the DOM's services (a browser's each: the contexts of its pages share
   it): the port, looked up once (again if it no longer answers), and a
   session on it (doc/decisions/typed-ipc.md, "Sessions"; mynos-85zk.4):
   one channel for all the calls, a runtime's own (its thread's calls never
   overlap on it; the runtimes' run side by side), kept while it lives. JSD_NO_SESSION (set at build): a channel per call, as before
   (to compare) */
#define DOM_PROTOCOL "dom/1"
#define DOM_WAIT_MS 30000                /* a fetch through the DOM's service may take a while */
#define MAXDOM 16
struct domsvc {
  char name[64];
  int users;                             /* contexts with this DOM (0: a free entry) */
  int port;                              /* -1: not looked up */
};                                       /* (under lk) */
static struct domsvc doms[MAXDOM];
#ifdef JSD_NO_SESSION
static const int session_on = 0;
#else
static const int session_on = 1;
#endif

/* the entry for a DOM's service, one more user: -1 if the table is full */
static int dom_use(const char * name)
{
  int i, free_i = -1;
  LOCK();
  for (i = 0; i < MAXDOM; i++) {
    if (doms[i].users > 0 && strcmp(doms[i].name, name) == 0) { doms[i].users++; UNLOCK(); return i; }
    if (doms[i].users == 0 && free_i < 0) free_i = i;
  }
  if (free_i >= 0) {
    snprintf(doms[free_i].name, sizeof doms[free_i].name, "%s", name);
    doms[free_i].users = 1;
    doms[free_i].port = -1;
  }
  UNLOCK();
  return free_i;
}

static void dom_close(struct rtstate * rs)
{
  if (rs->dom_ch >= 0) { mynos_freeChannel(rs->dom_ch); rs->dom_ch = -1; }
}

/* a context gone (its runtime's session closes with the runtime: the
   browser's session thread then ends) */
static void dom_release(int i)
{
  if (i < 0 || i >= MAXDOM) return;
  LOCK();
  if (doms[i].users > 0 && --doms[i].users == 0) doms[i].name[0] = 0;
  UNLOCK();
}

/* a channel to the service: its port looked up if not yet, or again if it
   no longer answers (the browser restarted its service); < 0 if none */
static int dom_connect(int svc)
{
  int ch = -1, port;
  char name[64];
  LOCK(); port = doms[svc].port; memcpy(name, doms[svc].name, sizeof name); UNLOCK();
  if (port >= 0) ch = mynos_connectToPort(port);
  if (ch < 0) {
    long long l0 = now_us();
    port = mynos_registryLookUp(name);
    lookup_us += now_us() - l0; dom_lookups++;
    if (port < 0 || (ch = mynos_connectToPort(port)) < 0) port = ch = -1;
    LOCK();
    if (doms[svc].users > 0 && strcmp(doms[svc].name, name) == 0) doms[svc].port = port;
    UNLOCK();
  }
  return ch;
}

/* a request to the service and its reply (0), or < 0: the channel freed
   then, so that a late reply is never read as the next call's. A request
   is never sent twice: only one the kernel refused (the session's other
   end already gone: not delivered) goes again, once, on a new channel */
static int dom_exchange(struct rtstate * rs, int svc, const char * buf, unsigned int len, mynos_msg_t ** msg)
{
  int r;
  if (!session_on) {
    int ch = dom_connect(svc);
    if (ch < 0) return -1;
    mynos_send(ch, (void *)buf, len, 0);
    r = mynos_recv(ch, msg, 0, DOM_WAIT_MS);
    mynos_freeChannel(ch);
    return r < 0 ? -2 : 0;
  }
  if (rs->dom_ch < 0 && (rs->dom_ch = dom_connect(svc)) < 0) return -1;
  r = mynos_send(rs->dom_ch, (void *)buf, len, 0);
  if (r == MYNOS_ERR_BROKEN) {
    dom_close(rs);
    if ((rs->dom_ch = dom_connect(svc)) < 0) return -1;
    r = mynos_send(rs->dom_ch, (void *)buf, len, 0);
  }
  if (r < 0) { dom_close(rs); return -1; }
  if (mynos_recv(rs->dom_ch, msg, 0, DOM_WAIT_MS) < 0) { dom_close(rs); return -2; }
  return 0;
}

/* ---- replies ---- */

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "jsd: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(ch, &w);
}

static void reply_unit(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(ch, &w);
}

/* ---- console ---- */

static void out_add(struct context * c, const char * s, size_t n)
{
  if (c->out_len + n > CONSOLE_MAX) n = CONSOLE_MAX > c->out_len ? CONSOLE_MAX - c->out_len : 0;
  if (n == 0) return;
  if (c->out_len + n + 1 > c->out_cap) {
    size_t cap = (c->out_len + n + 1) * 2;
    char * b = realloc(c->out, cap);
    if (!b) return;
    c->out = b; c->out_cap = cap;
  }
  memcpy(c->out + c->out_len, s, n);
  c->out_len += n;
}

/* console.log, .info, .warn, .error, .debug: the arguments as strings,
   separated by spaces, a line each call (warn and error marked) */
static JSValue console_print(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv, int magic)
{
  /* a realm's console: the running run's (its reply carries it) */
  struct context * c = JS_GetContextOpaque(cx);
  int i;
  if (c->rs && c->rs->running) c = c->rs->running;
  (void)this;
  if (magic == 1) out_add(c, "warning: ", 9);
  if (magic == 2) out_add(c, "error: ", 7);
  for (i = 0; i < argc; i++) {
    size_t n;
    const char * s = JS_ToCStringLen(cx, &n, argv[i]);
    if (i > 0) out_add(c, " ", 1);
    if (s) { out_add(c, s, n); JS_FreeCString(cx, s); }
    else { JS_FreeValue(cx, JS_GetException(cx)); out_add(c, "?", 1); }
  }
  out_add(c, "\n", 1);
  return JS_UNDEFINED;
}

/* ---- the profiler (mynos-3a9g.89): while /disk/jsd-profile exists, at
   each interrupt poll (every 10 000 steps of the interpreter) the time
   since the last one, less what the DOM's calls waited, goes to the
   function running (self) and to each one on the stack (inclusive);
   the runs by kind (their label: timers, loads, a script's URL...) with
   their DOM calls and the collector's runs (its time is no function's:
   it runs at whatever allocation passes its threshold). Every 10 s the
   most of each, in the kernel's log ---- */
#define PROF_FUNCS 4096
#define PROF_KINDS 32
#define PROF_DEPTH 48
struct pfunc { void * key; char name[120]; long long self_us, incl_us; long samples; char file[48]; int ours; };
/* (the time by script file: the frame on top's (a native function's
   time its JavaScript caller's), and any frame's; ours: the prelude's
   files, the rest the page's. A page's callback the prelude calls is the
   page's; a prelude getter a page calls, ours) */
#define PROF_FILES 64
struct pfile { char file[48]; long long top_us, any_us; };
static struct pfile pfiles[PROF_FILES];
static long long prof_ours_top, prof_ours_any, prof_all_us;
/* (ours on top, by the entry the page called: the outermost of the
   prelude's frames over a page's, named by the first named one inside it) */
#define PROF_ENTRIES 128
struct pentry { char name[120]; long long us; long samples; };
static struct pentry pentries[PROF_ENTRIES];
static struct pfunc * pfuncs;
static int prof_on = 0;
static __thread long long prof_last, prof_dom_last, prof_gc_last;
static long long prof_told;
/* (every runtime's samples in the same tables) */
static pthread_mutex_t prof_lk = PTHREAD_MUTEX_INITIALIZER;
struct pkind { char label[48]; long runs, dom_calls, cached, gc_runs; long long us, dom_us, gc_us; };
static struct pkind pkinds[PROF_KINDS];
/* the DOM's calls by operation and by where (the three script frames
   under the call: function, its line now), remembered ones too */
#define PROF_SITES 2048
struct psite { unsigned long h; char op[24]; char where[232]; long calls, cached; long long us; };
static struct psite * psites;

/* the collector's time so far in this runtime, in us (and its runs) */
static long long gc_us_of(JSRuntime * rt, long * runs)
{
  uint64_t ns;
  long r;
  JS_GetGCStats(rt, &r, &ns);
  if (runs) *runs = r;
  return (long long)(ns / 1000);
}

static struct pfunc * prof_func(JSContext * cx, void * key, JSAtom name, JSAtom file, int line)
{
  unsigned int i = ((unsigned long)key >> 4) & (PROF_FUNCS - 1), j;
  for (j = 0; j < PROF_FUNCS; j++, i = (i + 1) & (PROF_FUNCS - 1)) {
    if (pfuncs[i].key == key) return &pfuncs[i];
    if (!pfuncs[i].key) {
      const char * n = name != JS_ATOM_NULL ? JS_AtomToCString(cx, name) : NULL;
      const char * f = file != JS_ATOM_NULL ? JS_AtomToCString(cx, file) : NULL;
      const char * fb = f ? strrchr(f, '/') : NULL;
      snprintf(pfuncs[i].name, sizeof pfuncs[i].name, "%s %s:%d", n && *n ? n : "(anonymous)",
               fb ? fb + 1 : (f ? f : "?"), line);
      snprintf(pfuncs[i].file, sizeof pfuncs[i].file, "%s", fb ? fb + 1 : (f && *f ? f : "(no name)"));
      pfuncs[i].ours = !strcmp(pfuncs[i].file, "prelude.js") || !strcmp(pfuncs[i].file, "url.js");
      if (n) JS_FreeCString(cx, n);
      if (f) JS_FreeCString(cx, f);
      pfuncs[i].key = key;
      return &pfuncs[i];
    }
  }
  return NULL;
}

/* a DOM call (op, n bytes) from here: its entry (NULL: the table full) */
static struct psite * prof_site(JSContext * cx, const char * op, size_t n)
{
  void * keys[3];
  JSAtom names[3], files[3];
  int lines[3], at[3], k, i, j;
  unsigned long h = 5381;
  if (!psites) return NULL;
  for (i = 0; i < (int)n; i++) h = h * 33 + (unsigned char)op[i];
  k = JS_StackFunctions(cx, keys, names, files, lines, 3);
  JS_StackPcLines(cx, at, k);
  for (i = 0; i < k; i++) h = (h * 33 + (unsigned long)keys[i]) * 33 + (unsigned long)at[i];
  if (!h) h = 1;
  for (j = 0, i = (int)(h & (PROF_SITES - 1)); j < PROF_SITES; j++, i = (i + 1) & (PROF_SITES - 1)) {
    struct psite * p = &psites[i];
    if (p->h == h) return p;
    if (!p->h) {
      int o = 0, f;
      p->h = h;
      snprintf(p->op, sizeof p->op, "%.*s", (int)n, op);
      for (f = 0; f < k && o < (int)sizeof p->where - 1; f++) {
        const char * nm = names[f] != JS_ATOM_NULL ? JS_AtomToCString(cx, names[f]) : NULL;
        const char * fl = files[f] != JS_ATOM_NULL ? JS_AtomToCString(cx, files[f]) : NULL;
        const char * fb = fl ? strrchr(fl, '/') : NULL;
        o += snprintf(p->where + o, sizeof p->where - o, "%s%s %s:%d@%d", f ? " < " : "", nm && *nm ? nm : "(anon)",
                      fb ? fb + 1 : (fl ? fl : "?"), lines[f], at[f]);
        if (nm) JS_FreeCString(cx, nm);
        if (fl) JS_FreeCString(cx, fl);
      }
      return p;
    }
  }
  return NULL;
}

static int site_by_calls(const void * a, const void * b)
{
  const struct psite * x = a, * y = b;
  return (y->calls + y->cached > x->calls + x->cached) - (y->calls + y->cached < x->calls + x->cached);
}

static void prof_sample_(JSContext * cx, long long d)
{
  void * keys[PROF_DEPTH];
  JSAtom names[PROF_DEPTH], files[PROF_DEPTH];
  int lines[PROF_DEPTH], n, i, k;
  n = JS_StackFunctions(cx, keys, names, files, lines, PROF_DEPTH);
  /* a sample this long: some native work with no interrupt meanwhile (a
     compile, a big regular expression or JSON text...): its stack told */
  if (d > 100000) {
    char line[400];
    int o = 0, at[PROF_DEPTH];
    JS_StackPcLines(cx, at, PROF_DEPTH);
    for (i = 0; i < n && i < 6 && o < (int)sizeof line - 1; i++) {
      const char * nm = names[i] != JS_ATOM_NULL ? JS_AtomToCString(cx, names[i]) : NULL;
      const char * fl = files[i] != JS_ATOM_NULL ? JS_AtomToCString(cx, files[i]) : NULL;
      const char * fb = fl ? strrchr(fl, '/') : NULL;
      o += snprintf(line + o, sizeof line - o, "%s%s %s:%d (at %d)", i ? " < " : "", nm && *nm ? nm : "(anonymous)",
                    fb ? fb + 1 : (fl ? fl : "?"), lines[i], at[i]);
      if (nm) JS_FreeCString(cx, nm);
      if (fl) JS_FreeCString(cx, fl);
    }
    mynos_log("jsd profile: a sample of %lld ms: %s\n", d / 1000, n ? line : "(no stack)");
  }
  for (i = 0; i < n; i++) {
    struct pfunc * p;
    for (k = 0; k < i && keys[k] != keys[i]; k++) ;
    if (k < i) continue;                 /* (recursion: once) */
    if (!(p = prof_func(cx, keys[i], names[i], files[i], lines[i]))) continue;
    p->incl_us += d;
    if (i == 0) { p->self_us += d; p->samples++; }
  }
  /* by file */
  {
    const char * seen[PROF_DEPTH];
    int ns = 0, ours_any = 0, j, f;
    prof_all_us += d;
    for (i = 0; i < n; i++) {
      struct pfunc * p = prof_func(cx, keys[i], names[i], files[i], lines[i]);
      if (!p) continue;
      if (p->ours) ours_any = 1;
      if (i == 0 && p->ours) prof_ours_top += d;
      for (j = 0; j < ns && strcmp(seen[j], p->file); j++) ;
      if (j < ns && i > 0) continue;
      if (j == ns) seen[ns++] = p->file;
      for (f = 0; f < PROF_FILES && pfiles[f].file[0] && strcmp(pfiles[f].file, p->file); f++) ;
      if (f == PROF_FILES) continue;
      if (!pfiles[f].file[0]) snprintf(pfiles[f].file, sizeof pfiles[f].file, "%s", p->file);
      if (i == 0) pfiles[f].top_us += d;
      pfiles[f].any_us += d;
    }
    if (ours_any) prof_ours_any += d;
  }
  /* by entry */
  if (n > 0) {
    struct pfunc * p0 = prof_func(cx, keys[0], names[0], files[0], lines[0]);
    if (p0 && p0->ours) {
      int b = 0, k, e;
      struct pfunc * pb;
      const char * nm = NULL;
      while (b + 1 < n) {
        struct pfunc * q = prof_func(cx, keys[b + 1], names[b + 1], files[b + 1], lines[b + 1]);
        if (!q || !q->ours) break;
        b++;
      }
      /* (the chain of ours from the outermost inward, three frames at
         most, each its line: a brand check's wrapper, another, then the
         getter or method itself; named apart, mapped to the prelude's
         source by hand) */
      {
        static char chain[120];
        int o = 0;
        for (k = b; k >= 0 && k > b - 3 && o < (int)sizeof chain - 1; k--) {
          pb = prof_func(cx, keys[k], names[k], files[k], lines[k]);
          if (!pb) break;
          const char * colon = strrchr(pb->name, ':');
          const char * sp = strchr(pb->name, ' ');
          o += snprintf(chain + o, sizeof chain - o, "%s%.*s%s", o ? ">" : "",
                        (sp && strncmp(pb->name, "(anonymous)", 11)) ? (int)(sp - pb->name) : 0, pb->name, colon ? colon : "");
        }
        nm = chain;
      }
      for (e = 0; e < PROF_ENTRIES && pentries[e].name[0] && strcmp(pentries[e].name, nm); e++) ;
      if (e < PROF_ENTRIES) {
        if (!pentries[e].name[0]) snprintf(pentries[e].name, sizeof pentries[e].name, "%s%s", nm, b + 1 >= n ? " (no page frame under)" : "");
        pentries[e].us += d; pentries[e].samples++;
      }
    }
  }
}
static int pentry_by_us(const void * a, const void * b)
{
  long long x = ((const struct pentry *)a)->us, y = ((const struct pentry *)b)->us;
  return x < y ? 1 : x > y ? -1 : 0;
}
static int pfile_by_top(const void * a, const void * b)
{
  long long x = ((const struct pfile *)a)->top_us, y = ((const struct pfile *)b)->top_us;
  return x < y ? 1 : x > y ? -1 : 0;
}

/* a sample: the time since the last, but the DOM's and the collector's */
static void prof_sample(JSContext * cx)
{
  long long t = now_us(), gc = gc_us_of(JS_GetRuntime(cx), NULL);
  long long d = (t - prof_last) - (dom_us - prof_dom_last) - (gc - prof_gc_last);
  prof_last = t; prof_dom_last = dom_us; prof_gc_last = gc;
  if (d <= 0) return;
  pthread_mutex_lock(&prof_lk);
  prof_sample_(cx, d);
  pthread_mutex_unlock(&prof_lk);
}

static void prof_run_(const char * fname, long long us, long gc_runs, long long gc_us)
{
  const char * label = (!strncmp(fname, "http", 4) || !strncmp(fname, "file", 4) || !strncmp(fname, "data", 4))
                       ? "(a script's URL)" : fname;
  int i;
  for (i = 0; i < PROF_KINDS; i++)
    if (!pkinds[i].label[0] || !strcmp(pkinds[i].label, label)) break;
  if (i == PROF_KINDS) i = PROF_KINDS - 1;
  if (!pkinds[i].label[0]) snprintf(pkinds[i].label, sizeof pkinds[i].label, "%s", label);
  pkinds[i].runs++; pkinds[i].us += us; pkinds[i].dom_calls += dom_calls; pkinds[i].dom_us += dom_us;
  pkinds[i].cached += dom_cached; pkinds[i].gc_runs += gc_runs; pkinds[i].gc_us += gc_us;
}
static void prof_run(const char * fname, long long us, long gc_runs, long long gc_us)
{
  pthread_mutex_lock(&prof_lk);
  prof_run_(fname, us, gc_runs, gc_us);
  pthread_mutex_unlock(&prof_lk);
}

static int by_self(const void * a, const void * b)
{
  long long x = ((const struct pfunc *)a)->self_us, y = ((const struct pfunc *)b)->self_us;
  return x < y ? 1 : x > y ? -1 : 0;
}
static int by_incl(const void * a, const void * b)
{
  long long x = ((const struct pfunc *)a)->incl_us, y = ((const struct pfunc *)b)->incl_us;
  return x < y ? 1 : x > y ? -1 : 0;
}

/* every 10 s: told (if on), emptied; on or off as /disk/jsd-profile is */
static void prof_tick_(void)
{
  long long t = now_us();
  int i;
  if (t - prof_told < 10000000LL) return;
  prof_told = t;
  if (prof_on && pfuncs) {
    long long all = 0, dom = 0, gc = 0;
    long gcs = 0;
    for (i = 0; i < PROF_KINDS && pkinds[i].label[0]; i++) {
      all += pkinds[i].us; dom += pkinds[i].dom_us; gc += pkinds[i].gc_us; gcs += pkinds[i].gc_runs;
    }
    mynos_log("jsd profile: %lld ms in runs over 10 s: %lld ms waiting for the DOM, %lld ms collecting (%ld times), %lld ms the rest\n",
              all / 1000, dom / 1000, gc / 1000, gcs, (all - dom - gc) / 1000);
    for (i = 0; i < PROF_KINDS && pkinds[i].label[0]; i++)
      mynos_log("jsd profile: runs %s: %ld, %lld ms; %ld DOM calls, %lld ms waited, %ld remembered; %ld collections, %lld ms\n", pkinds[i].label,
                pkinds[i].runs, pkinds[i].us / 1000, pkinds[i].dom_calls, pkinds[i].dom_us / 1000, pkinds[i].cached,
                pkinds[i].gc_runs, pkinds[i].gc_us / 1000);
    if (psites) {
      /* by operation (the sites' sums), then the busiest sites */
      static struct psite ops[256];
      int nops = 0, j;
      memset(ops, 0, sizeof ops);
      for (i = 0; i < PROF_SITES; i++) {
        if (!psites[i].h) continue;
        for (j = 0; j < nops && strcmp(ops[j].op, psites[i].op); j++) ;
        if (j == nops) { if (nops == 256) continue; memcpy(ops[j].op, psites[i].op, sizeof ops[j].op); ops[j].h = 1; nops++; }
        ops[j].calls += psites[i].calls; ops[j].cached += psites[i].cached; ops[j].us += psites[i].us;
      }
      qsort(ops, nops, sizeof *ops, site_by_calls);
      for (j = 0; j < nops && j < 20; j++)
        mynos_log("jsd profile: op %s: %ld calls, %lld ms; %ld remembered\n", ops[j].op, ops[j].calls, ops[j].us / 1000, ops[j].cached);
      qsort(psites, PROF_SITES, sizeof *psites, site_by_calls);
      for (j = 0; j < 30 && psites[j].h; j++)
        mynos_log("jsd profile: site %s %ld+%ld, %lld ms: %s\n", psites[j].op, psites[j].calls, psites[j].cached,
                  psites[j].us / 1000, psites[j].where);
    }
    /* by file: the prelude's (ours) and the page's */
    mynos_log("jsd profile: sampled %lld ms of JavaScript: ours (the prelude's files on top) %lld ms, on the stack %lld ms; the page's on top %lld ms\n",
              prof_all_us / 1000, prof_ours_top / 1000, prof_ours_any / 1000, (prof_all_us - prof_ours_top) / 1000);
    qsort(pentries, PROF_ENTRIES, sizeof *pentries, pentry_by_us);
    for (i = 0; i < 15 && pentries[i].name[0]; i++)
      mynos_log("jsd profile: ours by entry %lld ms (%ld): %.100s\n", pentries[i].us / 1000, pentries[i].samples, pentries[i].name);
    qsort(pfiles, PROF_FILES, sizeof *pfiles, pfile_by_top);
    for (i = 0; i < 10 && pfiles[i].file[0]; i++)
      mynos_log("jsd profile: file %.40s: on top %lld ms, on the stack %lld ms\n", pfiles[i].file, pfiles[i].top_us / 1000, pfiles[i].any_us / 1000);
    qsort(pfuncs, PROF_FUNCS, sizeof *pfuncs, by_self);
    for (i = 0; i < 15 && pfuncs[i].self_us > 0; i++)
      mynos_log("jsd profile: self %lld ms (%ld): %s\n", pfuncs[i].self_us / 1000, pfuncs[i].samples, pfuncs[i].name);
    qsort(pfuncs, PROF_FUNCS, sizeof *pfuncs, by_incl);
    for (i = 0; i < 15 && pfuncs[i].incl_us > 0; i++)
      mynos_log("jsd profile: inclusive %lld ms: %s\n", pfuncs[i].incl_us / 1000, pfuncs[i].name);
  }
  if (pfuncs) memset(pfuncs, 0, PROF_FUNCS * sizeof *pfuncs);
  if (psites) memset(psites, 0, PROF_SITES * sizeof *psites);
  memset(pfiles, 0, sizeof pfiles); memset(pentries, 0, sizeof pentries); prof_ours_top = prof_ours_any = prof_all_us = 0;
  memset(pkinds, 0, sizeof pkinds);
  prof_on = access("/disk/jsd-profile", F_OK) == 0;
  if (prof_on && !pfuncs) pfuncs = calloc(PROF_FUNCS, sizeof *pfuncs);
  if (prof_on && !psites) psites = calloc(PROF_SITES, sizeof *psites);
  if (!pfuncs) prof_on = 0;
}
static void prof_tick(void)
{
  pthread_mutex_lock(&prof_lk);
  prof_tick_();
  pthread_mutex_unlock(&prof_lk);
}

static int interrupt(JSContext * cx, void * opaque)
{
  struct rtstate * rs = opaque;
  if (prof_on) prof_sample(cx);
  return rs->deadline > 0 && now_ms() > rs->deadline;
}

/* a promise rejected without a handler, or one given a handler later */
static void rejection(JSContext * cx, JSValueConst promise, JSValueConst reason, bool is_handled, void * opaque)
{
  struct context * c = JS_GetContextOpaque(cx);
  (void)opaque;
  int i;
  if (c == c->rs->gone) return;
  if (!is_handled) {
    if (c->n_unhandled < 32) {
      c->unhandled[c->n_unhandled][0] = JS_DupValue(cx, promise);
      c->unhandled[c->n_unhandled][1] = JS_DupValue(cx, reason);
      c->n_unhandled++;
    }
    return;
  }
  for (i = 0; i < c->n_unhandled; i++)
    if (JS_VALUE_GET_PTR(c->unhandled[i][0]) == JS_VALUE_GET_PTR(promise)) {
      JS_FreeValue(cx, c->unhandled[i][0]);
      JS_FreeValue(cx, c->unhandled[i][1]);
      c->unhandled[i][0] = c->unhandled[c->n_unhandled - 1][0];
      c->unhandled[i][1] = c->unhandled[c->n_unhandled - 1][1];
      c->n_unhandled--;
      return;
    }
}

static JSValue get_private(JSContext * cx, struct rtstate * rs, JSValueConst o, const char * name);

/* the rejections left unhandled: __unhandledRejection(promise, reason)
   (the browser's: the unhandledrejection event), else the console */
static void tell_rejections(struct context * c)
{
  JSValue global = JS_GetGlobalObject(c->cx);
  JSValue hook = get_private(c->cx, c->rs, global, "__unhandledRejection");
  int i, n = c->n_unhandled;
  c->n_unhandled = 0;
  for (i = 0; i < n; i++) {
    if (JS_IsFunction(c->cx, hook)) {
      JSValue r = JS_Call(c->cx, hook, global, 2, c->unhandled[i]);
      if (JS_IsException(r)) JS_FreeValue(c->cx, JS_GetException(c->cx));
      JS_FreeValue(c->cx, r);
    } else {
      const char * m = JS_ToCString(c->cx, c->unhandled[i][1]);
      out_add(c, "error: Uncaught (in promise) ", 29);
      if (m) { out_add(c, m, strlen(m)); JS_FreeCString(c->cx, m); }
      out_add(c, "\n", 1);
    }
    JS_FreeValue(c->cx, c->unhandled[i][0]);
    JS_FreeValue(c->cx, c->unhandled[i][1]);
  }
  JS_FreeValue(c->cx, hook);
  JS_FreeValue(c->cx, global);
}

/* __microtaskCheckpoint(): the jobs queued (promises' callbacks), run now:
   HTML's microtask checkpoint, which "clean up after running script" does
   once a callback has returned to an empty stack (an IndexedDB request's
   listeners: their promises' callbacks while the transaction is active).
   The caller says the stack is otherwise its own; not within itself */
static __thread int checkpointing;     /* (a thread is a runtime) */
static JSValue microtask_checkpoint(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv) {
  struct context * c = JS_GetContextOpaque(cx);
  JSContext * jc;
  int k;
  (void)this_val; (void)argc; (void)argv;
  if (checkpointing) return JS_UNDEFINED;
  checkpointing = 1;
  while ((k = JS_ExecutePendingJob(JS_GetRuntime(cx), &jc)) != 0) {
    if (k < 0) {
      JSValue e = JS_GetException(jc);
      const char * m = JS_ToCString(jc, e);
      out_add(c, "error: (in a promise) ", 22);
      if (m) { out_add(c, m, strlen(m)); JS_FreeCString(jc, m); }
      out_add(c, "\n", 1);
      JS_FreeValue(jc, e);
    }
  }
  checkpointing = 0;
  return JS_UNDEFINED;
}

/* __random(n): n random bytes (at most 65536), the kernel's (getrandom),
   as an ArrayBuffer: crypto.getRandomValues's source */
/* __htmlDDA(obj): obj given the [[IsHTMLDDA]] internal slot (ECMAScript's
   Annex B: typeof "undefined", falsy, == null): the HTML Standard's
   document.all, which the prelude makes */
static JSValue html_dda(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv) {
  (void)this_val;
  if (argc < 1 || !JS_IsObject(argv[0])) return JS_ThrowTypeError(cx, "__htmlDDA: an object");
  JS_SetIsHTMLDDA(cx, argv[0]);
  return JS_DupValue(cx, argv[0]);
}

/* __private(name): the runtime's private symbol for [name] (QuickJS's
   private names, those of a class's #fields): a key no script can list or
   reach without the symbol (Object.keys, getOwnPropertyNames, ownKeys, for
   in, assign and spread pass it over), for the fields Ariadne's prelude
   keeps on the objects it makes (WebIDL: a platform object has no own
   properties but its unforgeable ones), as an engine keeps its own */
/* the runtime's private symbol for [name] (a new value), made if [make]
   and it has none (JS_UNDEFINED if not; JS_EXCEPTION: no memory) */
static JSValue pname(JSContext * cx, struct rtstate * rs, const char * name, int make)
{
  int i;
  JSValue sym;
  for (i = 0; i < rs->pnames_n; i++)
    if (strcmp(rs->pnames[i].name, name) == 0) return JS_DupValue(cx, rs->pnames[i].sym);
  if (!make) return JS_UNDEFINED;
  if (rs->pnames_n == rs->pnames_cap) {
    int cap = rs->pnames_cap ? 2 * rs->pnames_cap : 512;
    struct pname * t = realloc(rs->pnames, cap * sizeof *t);
    if (!t) return JS_ThrowOutOfMemory(cx);
    rs->pnames = t; rs->pnames_cap = cap;
  }
  sym = JS_NewPrivateSymbol(cx, name);
  if (JS_IsException(sym)) return sym;
  if (!(rs->pnames[rs->pnames_n].name = strdup(name))) { JS_FreeValue(cx, sym); return JS_ThrowOutOfMemory(cx); }
  rs->pnames[rs->pnames_n++].sym = JS_DupValue(cx, sym);
  return sym;
}

static JSValue private_name(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv)
{
  struct rtstate * rs = ((struct context *)JS_GetContextOpaque(cx))->rs;
  const char * name;
  JSValue sym;
  (void)this_val;
  if (argc < 1 || !(name = JS_ToCString(cx, argv[0]))) return JS_EXCEPTION;
  sym = pname(cx, rs, name, 1);
  JS_FreeCString(cx, name);
  return sym;
}

/* o[the private name [name]] = v (v given); 0, or -1 */
static int set_private(JSContext * cx, struct rtstate * rs, JSValueConst o, const char * name, JSValue v)
{
  JSValue sym = pname(cx, rs, name, 1);
  JSAtom a;
  int r;
  if (JS_IsException(sym)) { JS_FreeValue(cx, v); return -1; }
  a = JS_ValueToAtom(cx, sym);
  JS_FreeValue(cx, sym);
  r = JS_SetProperty(cx, o, a, v);
  JS_FreeAtom(cx, a);
  return r < 0 ? -1 : 0;
}

/* o[the private name [name]] (a new value; undefined if there is none) */
static JSValue get_private(JSContext * cx, struct rtstate * rs, JSValueConst o, const char * name)
{
  JSValue sym = pname(cx, rs, name, 0), v;
  JSAtom a;
  if (JS_IsUndefined(sym) || JS_IsException(sym)) return sym;
  a = JS_ValueToAtom(cx, sym);
  JS_FreeValue(cx, sym);
  v = JS_GetProperty(cx, o, a);
  JS_FreeAtom(cx, a);
  return v;
}

/* __privateKeys(o): o's own properties keyed by __private's names (for the
   prelude's assign and defineProperties, which carry them over) */
static JSValue private_keys(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv)
{
  struct rtstate * rs = ((struct context *)JS_GetContextOpaque(cx))->rs;
  JSPropertyEnum * tab;
  uint32_t len, i, n = 0;
  int j;
  JSValue a;
  (void)this_val;
  if (argc < 1 || !JS_IsObject(argv[0])) return JS_NewArray(cx);
  if (JS_GetOwnPropertyNames(cx, &tab, &len, argv[0], JS_GPN_PRIVATE_MASK)) return JS_EXCEPTION;
  a = JS_NewArray(cx);
  for (i = 0; i < len; i++) {
    JSValue k = JS_AtomToValue(cx, tab[i].atom);
    for (j = 0; j < rs->pnames_n; j++)
      if (JS_VALUE_GET_PTR(rs->pnames[j].sym) == JS_VALUE_GET_PTR(k)) break;
    if (j < rs->pnames_n) JS_SetPropertyUint32(cx, a, n++, k); else JS_FreeValue(cx, k);
  }
  JS_FreePropertyEnum(cx, tab, len);
  return a;
}

static JSValue random_bytes(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv) {
  unsigned char buf[65536];            /* (a runtime's thread: its stack is big) */
  int32_t n = 0;
  size_t got = 0;
  (void)this_val;
  if (argc < 1 || JS_ToInt32(cx, &n, argv[0]) < 0) return JS_EXCEPTION;
  if (n < 0 || n > (int32_t)sizeof buf) return JS_ThrowRangeError(cx, "__random: 0 to 65536 bytes");
  while (got < (size_t)n) {
    ssize_t r = getrandom(buf + got, (size_t)n - got, 0);
    if (r <= 0) return JS_ThrowInternalError(cx, "__random: no randomness from the kernel");
    got += (size_t)r;
  }
  return JS_NewArrayBufferCopy(cx, buf, (size_t)n);
}

/* __latin1Bytes(s): a string of code units 0-255 (a body as the DOM's wire
   gives it, a byte a code unit) as a Uint8Array; undefined for any other
   string (the caller's own loop then). The prelude's loop a code unit at a
   time: a video's segments, a second of jsd's time a minute (mynos-3a9g.89) */
static JSValue latin1_bytes(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv) {
  size_t n, i, k = 0;
  const char * s;
  uint8_t * b;
  JSValue r;
  (void)this_val;
  if (argc < 1 || !JS_IsString(argv[0])) return JS_UNDEFINED;
  s = JS_ToCStringLen(cx, &n, argv[0]);
  if (!s) return JS_EXCEPTION;
  b = malloc(n ? n : 1);
  if (!b) { JS_FreeCString(cx, s); return JS_ThrowOutOfMemory(cx); }
  /* (UTF-8 from QuickJS: U+0080 to U+00FF are two bytes, C2 or C3 first) */
  for (i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c < 0x80) b[k++] = c;
    else if ((c == 0xC2 || c == 0xC3) && i + 1 < n && ((unsigned char)s[i + 1] & 0xC0) == 0x80) {
      b[k++] = (uint8_t)(((c & 0x1F) << 6) | ((unsigned char)s[i + 1] & 0x3F));
      i++;
    } else { free(b); JS_FreeCString(cx, s); return JS_UNDEFINED; }
  }
  r = JS_NewUint8ArrayCopy(cx, b, k);
  free(b);
  JS_FreeCString(cx, s);
  return r;
}

/* __audio(op, numbers, blobs): the Web Audio API's graph, at mediad
   (protocol webaudio/1: one request, call (op:S, group:I, numbers:L<F>,
   blobs:L<S>) -> (numbers:L<F>, blobs:L<S>); doc/decisions/media.md,
   choice 8), its group the context's id (its objects forgotten with it). The blobs: ArrayBuffers or typed arrays, their bytes as they
   are (Float32 samples); the answer [numbers, blobs], its blobs
   ArrayBuffers; an Error thrown (a plain one: QuickJS-ng's InternalError
   is uncatchable). The time waited does not count against the run's, as
   the DOM's */

#define AUDIO_WAIT_MS 120000
static int media_port = -1;             /* (mediad's port, once looked up) */

static JSValue objects_call(JSContext * cx, int argc, JSValueConst * argv, const char * protocol);

static JSValue audio_call(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  (void)this;
  return objects_call(cx, argc, argv, "webaudio/1");
}

/* __mse(op, numbers, blobs): Media Source Extensions' objects at mediad
   (protocol mse/1, as webaudio/1: a MediaSource, its SourceBuffers, the
   bytes appended as they are) */
static JSValue mse_call(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  (void)this;
  return objects_call(cx, argc, argv, "mse/1");
}

/* __rtc(op, numbers, blobs): the page's calls (RTCPeerConnection's), at
   rtcd (protocol rtc/1, as webaudio/1; doc/decisions/webrtc.md), its
   group the context's id (its calls closed with it) */
static int rtc_port = -1;
static JSValue rtc_call(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  (void)this;
  return objects_call(cx, argc, argv, "rtc/1");
}

static JSValue objects_call(JSContext * cx, int argc, JSValueConst * argv, const char * protocol)
{
  struct context * c = JS_GetContextOpaque(cx);
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg = NULL;
  const char * op;
  uint32_t i, nn = 0, nb = 0;
  int ch = -1;
  long t0;
  JSValue res, nums, blobs;
  if (argc < 3) return JS_ThrowTypeError(cx, "__audio: op, numbers, blobs");
  if (c == c->rs->gone) return JS_ThrowInternalError(cx, "jsd: a context that is gone");
  if (!(op = JS_ToCString(cx, argv[0]))) return JS_EXCEPTION;
  wire_writer_init(&w);
  wire_put_cstring(&w, protocol);
  wire_put_int(&w, 0);
  wire_put_cstring(&w, op);
  JS_FreeCString(cx, op);
  wire_put_int(&w, c->id);
  if (protocol[0] == 'w') c->audio = 1; else if (protocol[0] == 'r') c->rtc = 1; else c->mse = 1;
  {
    JSValue len = JS_GetPropertyStr(cx, argv[1], "length");
    JS_ToUint32(cx, &nn, len);
    JS_FreeValue(cx, len);
    len = JS_GetPropertyStr(cx, argv[2], "length");
    JS_ToUint32(cx, &nb, len);
    JS_FreeValue(cx, len);
  }
  wire_put_int(&w, nn);
  for (i = 0; i < nn; i++) {
    double d = 0;
    JSValue v = JS_GetPropertyUint32(cx, argv[1], i);
    if (JS_ToFloat64(cx, &d, v) < 0) { JS_FreeValue(cx, v); wire_writer_free(&w); return JS_EXCEPTION; }
    JS_FreeValue(cx, v);
    wire_put_float(&w, d);
  }
  wire_put_int(&w, nb);
  for (i = 0; i < nb; i++) {
    JSValue v = JS_GetPropertyUint32(cx, argv[2], i);
    size_t off = 0, len = 0, size = 0, bpe = 0;
    uint8_t * p = JS_GetArrayBuffer(cx, &size, v);
    if (p) len = size;
    else {
      JSValue buf;
      JS_FreeValue(cx, JS_GetException(cx));     /* (not an ArrayBuffer: a view?) */
      buf = JS_GetTypedArrayBuffer(cx, v, &off, &len, &bpe);
      if (JS_IsException(buf)) { JS_FreeValue(cx, v); wire_writer_free(&w); return JS_EXCEPTION; }
      p = JS_GetArrayBuffer(cx, &size, buf);
      JS_FreeValue(cx, buf);
      if (!p) { JS_FreeValue(cx, v); wire_writer_free(&w); return JS_EXCEPTION; }
      p += off;
    }
    wire_put_string(&w, p, (unsigned int)len);
    JS_FreeValue(cx, v);
  }
  if (w.error) { wire_writer_free(&w); return JS_ThrowPlainError(cx, "__audio: out of memory"); }
  t0 = now_ms();
  {
    int * port = protocol[0] == 'r' ? &rtc_port : &media_port;
    if (*port >= 0) ch = mynos_connectToPort(*port);
    if (ch < 0) {
      *port = mynos_registryLookUp(protocol[0] == 'r' ? "rtc" : "media");
      if (*port < 0 || (ch = mynos_connectToPort(*port)) < 0) {
        *port = -1;
        wire_writer_free(&w);
        return JS_ThrowPlainError(cx, protocol[0] == 'r' ? "no call service" : "no media service");
      }
    }
  }
  i = mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &msg, 0, AUDIO_WAIT_MS) < 0;
  mynos_freeChannel(ch);
  wire_writer_free(&w);
  if (c->rs && c->rs->deadline > 0) c->rs->deadline += now_ms() - t0;
  if (i) return JS_ThrowPlainError(cx, protocol[0] == 'r' ? "the call service did not answer" : "the media service did not answer");
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) != 0) {
    unsigned int n;
    const char * m = wire_get_string(&r, &n);
    JSValue e = r.error ? JS_ThrowPlainError(cx, "the media service failed")
                        : JS_ThrowPlainError(cx, "%.*s", (int)n, m);
    mynos_freeMsg(&msg);
    return e;
  }
  res = JS_NewArray(cx);
  nums = JS_NewArray(cx);
  blobs = JS_NewArray(cx);
  nn = (uint32_t)wire_get_int(&r);
  for (i = 0; i < nn && !r.error; i++) JS_SetPropertyUint32(cx, nums, i, JS_NewFloat64(cx, wire_get_float(&r)));
  nb = (uint32_t)wire_get_int(&r);
  for (i = 0; i < nb && !r.error; i++) {
    unsigned int n;
    const char * b = wire_get_string(&r, &n);
    if (r.error) break;
    JS_SetPropertyUint32(cx, blobs, i, JS_NewArrayBufferCopy(cx, (const uint8_t *)b, n));
  }
  mynos_freeMsg(&msg);
  JS_SetPropertyUint32(cx, res, 0, nums);
  JS_SetPropertyUint32(cx, res, 1, blobs);
  return res;
}

/* __dom(op, ...args): the DOM's operation [op], at the browser's service
   (protocol dom/1: one request, call (op:S, args:L<S>) -> L<S>); the
   answer as an array of strings, an error thrown. The arguments are made
   strings; the DOM's API over it is JavaScript (Ariadne's prelude) */

static JSValue dom_reply(JSContext * cx, const char * bytes, unsigned int size, mynos_msg_t * msg);

#ifdef JSD_OCAML
/* ---- the copies of the trees (doc/decisions/libdom.md, mynos-cizl) ----
   A read that looks at the tree alone (Dom_api.copy_reads) is answered by
   jsdom.ml from a copy of the session's trees, which Ariadne keeps up to
   date ("sync": at the first read after a run's start or after a call
   that may change a tree); anything else, or a node the copy lacks, goes
   to Ariadne as before. /disk/jsd-copy: "0", no copies; "check", each
   read answered both ways, a difference logged (the copies' test) */
static int copy_mode(void)
{
  static long next;
  static int mode = 1;
  long t = now_ms();
  if (t >= next) {
    char b[8] = "";
    FILE * f = fopen("/disk/jsd-copy", "r");
    next = t + 2000;
    if (f) { if (!fgets(b, sizeof b, f)) b[0] = 0; fclose(f); }
    /* (0 off, 1 reads answered and writes kept back, 2 check, 3
       "reads": reads answered, every write Ariadne's at once, for a
       comparison) */
    mode = !f ? 1 : b[0] == '0' ? 0 : !strncmp(b, "check", 5) ? 2 : !strncmp(b, "reads", 5) ? 3 : 1;
  }
  return mode;
}
static const char * const copy_ops[] = {
  "parent", "next", "prev", "children", "ends", "root", "ownerDocument", "documentElement",
  "body", "head", "getAttr", "getAttrNS", "attrNames", "getAttrNode", "attrList", "content",
  "byId", "byTag", "byClass", "matches", "closest", "query", "queryAll", "queryAllDeep", NULL
};
static char copy_digest[64];
static const char * const batch_ops[] = { "setAttr", "removeAttr", "create", "createText", "insert", "removeChild", "remove", NULL };
/* (those that make a node: the copy's id in the batch, Ariadne making it
   under the same: "made", the id, then the call) */
static int makes_node(const char * op, size_t n)
{
  return (n == 6 && !memcmp(op, "create", 6)) || (n == 10 && !memcmp(op, "createText", 10));
}

/* "LEN:" and the bytes, at the end of [*b] */
static int put_field(char ** b, size_t * len, size_t * cap, const char * s, size_t n)
{
  char head[24];
  int h = snprintf(head, sizeof head, "%zu:", n);
  if (*len + h + n > *cap) {
    size_t c = (*cap ? *cap * 2 : 4096);
    char * nb;
    while (c < *len + h + n) c *= 2;
    if (!(nb = realloc(*b, c))) return 0;
    *b = nb; *cap = c;
  }
  memcpy(*b + *len, head, h); memcpy(*b + *len + h, s, n);
  *len += h + n;
  return 1;
}

/* the op to send: the runtime's batch in front ("&LEN:BATCH" then the op),
   which is then empty; malloc'd, its length in [*n] */
static char * with_batch(struct rtstate * rs, const char * op, size_t opn, size_t * n)
{
  char * o;
  char head[24];
  int h = rs->batch_n ? snprintf(head, sizeof head, "&%zu:", rs->batch_len) : 0;
  size_t len = h + (rs->batch_n ? rs->batch_len : 0) + opn;
  if (!(o = malloc(len + 1))) return NULL;
  if (h) { memcpy(o, head, h); memcpy(o + h, rs->batch, rs->batch_len); }
  memcpy(o + len - opn, op, opn);
  *n = len;
  rs->batch_len = 0; rs->batch_n = 0;
  return o;
}
static long copy_mismatches;

/* [count] strings read from [r] ("ok" and a sync's entries) given to the
   session's copy: whether it took them */
static int copy_take(struct context * c, const char * sid, size_t sidn, wire_reader * r, long long count)
{
  static const value * apply;
  long long k;
  int ok = 0;
  const char ** ss = count > 0 ? malloc(count * sizeof *ss) : NULL;
  unsigned int * ns = count > 0 ? malloc(count * sizeof *ns) : NULL;
  if (count <= 0 || !ss || !ns) { free(ss); free(ns); return 0; }
  for (k = 0; k < count && !r->error; k++) ss[k] = wire_get_string(r, &ns[k]);
  if (!r->error) {
    long long a0 = now_us();
    if (ns[0] > 3 && ns[0] < 24 && !memcmp(ss[0], "ok ", 3)) {
      char b[24];
      memcpy(b, ss[0] + 3, ns[0] - 3);
      b[ns[0] - 3] = 0;
      copy_ariadne_us += atoll(b);
    }
    caml_acquire_runtime_system();
    {
      CAMLparam0();
      CAMLlocal3(list, cell, sv);
      list = Val_emptylist;
      /* (built from its end: a cell's tail is the list so far) */
      for (k = count - 1; k >= 0; k--) {
        sv = caml_alloc_initialized_string(ns[k], ss[k]);
        cell = caml_alloc_small(2, 0);
        Field(cell, 0) = sv;
        Field(cell, 1) = list;
        list = cell;
      }
      if (!apply) apply = caml_named_value("jsd_copy_apply");
      sv = caml_alloc_initialized_string(sidn, sid);
      ok = Bool_val(caml_callback3(*apply, Val_int(c->rs->copy_gen), sv, list));
      CAMLdrop;
    }
    caml_release_runtime_system();
    copy_entries += count - 1;
    copy_apply_us += now_us() - a0;
  }
  free(ss);
  free(ns);
  if (ok) c->rs->copy_live = 1;
  else mynos_log("jsd: session %.*s: its copy of the trees off (Ariadne answers all its reads)\n", (int)sidn, sid);
  return ok;
}

/* a sync: Ariadne's answer (its entries) given to the session's copy */
static void batch_flush(struct context * c);

static void copy_sync(struct context * c, const char * sid, size_t sidn)
{
  wire_writer w;
  if (c->rs->batch_n && (strlen(c->rs->batch_sid) != sidn || memcmp(c->rs->batch_sid, sid, sidn))) batch_flush(c);
  mynos_msg_t * msg = NULL;
  long long u0 = now_us();
  long t0 = now_ms();
  wire_writer_init(&w);
  wire_put_cstring(&w, DOM_PROTOCOL);
  wire_put_int(&w, 0);
  {
    size_t on;
    char * o = with_batch(c->rs, "sync", 4, &on);
    if (o) { wire_put_string(&w, o, (unsigned int)on); free(o); } else wire_put_cstring(&w, "sync");
  }
  wire_put_int(&w, 2);
  wire_put_string(&w, sid, (unsigned int)sidn);
  wire_put_cstring(&w, copy_digest);
  if (!w.error && dom_exchange(c->rs, c->dom_svc, w.buf, w.len, &msg) == 0) {
    wire_reader r;
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) copy_take(c, sid, sidn, &r, wire_get_int(&r));
    else mynos_log("jsd: session %.*s: no copy of the trees (Ariadne answers all its reads)\n", (int)sidn, sid);
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  copy_syncs++;
  copy_sync_us += now_us() - u0;
  if (c->rs->deadline > 0) c->rs->deadline += now_ms() - t0;
}

/* a "~op"'s answer: [its length; its answer...; "ok"; the entries...]:
   the answer as an array, the entries given to the copy (its generation
   already the call's) */
static JSValue copy_piggy_reply(JSContext * cx, struct context * c, JSValueConst sidv, mynos_msg_t * msg)
{
  wire_reader r;
  long long count, k, n = -1;
  JSValue arr;
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) != 0) return dom_reply(cx, msg->start, msg->size, msg);
  count = wire_get_int(&r);
  if (count >= 1) {
    unsigned int l;
    const char * s = wire_get_string(&r, &l);
    char b[24];
    if (!r.error && l < sizeof b) { memcpy(b, s, l); b[l] = 0; n = atoll(b); }
  }
  if (r.error || n < 0 || n > count - 1) { mynos_freeMsg(&msg); return JS_ThrowInternalError(cx, "the DOM's service: a call's answer malformed"); }
  arr = JS_NewArray(cx);
  for (k = 0; k < n && !r.error; k++) {
    unsigned int l;
    const char * s = wire_get_string(&r, &l);
    if (!r.error) JS_SetPropertyUint32(cx, arr, (uint32_t)k, JS_NewStringLen(cx, s, l));
  }
  if (!r.error && count - 1 - n > 0) {
    size_t sidn;
    const char * sid = JS_ToCStringLen(cx, &sidn, sidv);
    if (sid) {
      if (copy_take(c, sid, sidn, &r, count - 1 - n)) copy_piggy++;
      JS_FreeCString(cx, sid);
    }
  }
  mynos_freeMsg(&msg);
  return arr;
}

/* the batch sent now, on a call of its own ("nop"): at a run's end, or
   before another session's write */
static void batch_flush(struct context * c)
{
  struct rtstate * rs = c->rs;
  wire_writer w;
  mynos_msg_t * msg = NULL;
  size_t on, sidn = strlen(rs->batch_sid);
  char * o;
  if (!rs->batch_n || c->dom_svc < 0) { rs->batch_n = 0; rs->batch_len = 0; return; }
  if (!(o = with_batch(rs, "nop", 3, &on))) return;
  wire_writer_init(&w);
  wire_put_cstring(&w, DOM_PROTOCOL);
  wire_put_int(&w, 0);
  wire_put_string(&w, o, (unsigned int)on);
  wire_put_int(&w, 1);
  wire_put_string(&w, rs->batch_sid, (unsigned int)sidn);
  free(o);
  if (!w.error && dom_exchange(rs, c->dom_svc, w.buf, w.len, &msg) == 0) mynos_freeMsg(&msg);
  wire_writer_free(&w);
}

/* a read answered by the session's copy: 1 and [out], or 0 (Ariadne's) */
static int copy_answer(JSContext * cx, struct context * c, int argc, JSValueConst * argv, JSValue * out)
{
  static const value * read;
  const char * s[16];
  size_t n[16];
  int i, k, code = 2, tries;
  char made_id[512];
  int skip = 0;
  made_id[0] = 0;
  if (argc < 2 || argc > 16 || c->dom_svc < 0) return 0;
  for (i = 0; i < argc; i++)
    if (!(s[i] = JS_ToCStringLen(cx, &n[i], argv[i]))) { while (--i >= 0) JS_FreeCString(cx, s[i]); return 0; }
  int write = 0;
  for (k = 0; copy_ops[k]; k++) if (strlen(copy_ops[k]) == n[0] && !memcmp(copy_ops[k], s[0], n[0])) break;
  if (!copy_ops[k] && c->rs->copy_live && copy_mode() == 1)
    for (i = 0; batch_ops[i]; i++) if (strlen(batch_ops[i]) == n[0] && !memcmp(batch_ops[i], s[0], n[0])) write = 1;
  if (write && n[1] >= sizeof c->rs->batch_sid) write = 0;
  for (tries = 0; (copy_ops[k] || write) && tries < 2; tries++) {
    caml_acquire_runtime_system();
    {
      CAMLparam0();
      CAMLlocal3(list, cell, r);
      if (!read) read = caml_named_value("jsd_copy_read");
      list = Val_emptylist;
      for (i = argc - 1; i >= 0; i--) {
        r = caml_alloc_initialized_string(n[i], s[i]);
        cell = caml_alloc_small(2, 0);
        Field(cell, 0) = r;
        Field(cell, 1) = list;
        list = cell;
      }
      r = caml_callback2(*read, Val_int(c->rs->copy_gen), list);
      code = Int_val(Field(r, 0));
      /* (a node made: its ids, and those of the nodes made with it, first) */
      if (code == 4) {
        value l = Field(r, 1);
        made_id[0] = 0;
        if (l != Val_emptylist && caml_string_length(Field(l, 0)) < sizeof made_id) {
          memcpy(made_id, String_val(Field(l, 0)), caml_string_length(Field(l, 0)));
          made_id[caml_string_length(Field(l, 0))] = 0;
          skip = 1;
          code = 0;
        } else code = 2;
      }
      if (code == 3) {
        value m = Field(Field(r, 1), 0);
        *out = JS_ThrowPlainError(cx, "%.*s", (int)caml_string_length(m), String_val(m));
      }
      if (code == 0) {
        JSValue a = JS_NewArray(cx);
        uint32_t j = 0;
        value l = Field(r, 1);
        if (skip && l != Val_emptylist) l = Field(l, 1);
        for (; l != Val_emptylist; l = Field(l, 1)) {
          JS_SetPropertyUint32(cx, a, j++, JS_NewStringLen(cx, String_val(Field(l, 0)), caml_string_length(Field(l, 0))));
        }
        *out = a;
      }
      CAMLdrop;
    }
    caml_release_runtime_system();
    if (code != 1) break;
    copy_sync(c, s[1], n[1]);
  }
  /* a write made on the copy: kept back for Ariadne, in the runtime's
     batch (one session's: another's first sends it) */
  if (write && code == 0) {
    struct rtstate * rs = c->rs;
    dcache_clear(rs);   /* (a read remembered may be one this write changes) */
    if (rs->batch_n && (strlen(rs->batch_sid) != n[1] || memcmp(rs->batch_sid, s[1], n[1]))) batch_flush(c);
    if (!rs->batch_n) { memcpy(rs->batch_sid, s[1], n[1]); rs->batch_sid[n[1]] = 0; }
    {
      char * item = NULL;
      size_t il = 0, ic = 0;
      int ok = 1;
      if (makes_node(s[0], n[0]))
        ok = made_id[0] && put_field(&item, &il, &ic, "made", 4) && put_field(&item, &il, &ic, made_id, strlen(made_id));
      ok = ok && put_field(&item, &il, &ic, s[0], n[0]);
      for (i = 2; i < argc && ok; i++) ok = put_field(&item, &il, &ic, s[i], n[i]);
      if (ok && put_field(&rs->batch, &rs->batch_len, &rs->batch_cap, item, il)) { rs->batch_n++; copy_batched++; }
      else code = 2;   /* (out of memory: Ariadne's, now; the copy has it already, the same) */
      free(item);
    }
  }
  for (i = 0; i < argc; i++) JS_FreeCString(cx, s[i]);
  if (code == 0 && !write) copy_answered++;
  return code == 0 || code == 3;
}

/* the check: the copy's answer against Ariadne's (both arrays of strings) */
static void copy_compare(JSContext * cx, int argc, JSValueConst * argv, JSValueConst mine, JSValueConst theirs)
{
  int64_t a = -1, b = -1, i;
  int same;
  if (JS_IsException(theirs)) return;
  JS_GetLength(cx, mine, &a);
  JS_GetLength(cx, theirs, &b);
  same = a == b;
  for (i = 0; same && i < a; i++) {
    JSValue x = JS_GetPropertyUint32(cx, mine, (uint32_t)i), y = JS_GetPropertyUint32(cx, theirs, (uint32_t)i);
    const char * xs = JS_ToCString(cx, x), * ys = JS_ToCString(cx, y);
    same = xs && ys && !strcmp(xs, ys);
    if (xs) JS_FreeCString(cx, xs);
    if (ys) JS_FreeCString(cx, ys);
    JS_FreeValue(cx, x);
    JS_FreeValue(cx, y);
  }
  if (!same && copy_mismatches++ < 200) {
    const char * op = JS_ToCString(cx, argv[0]), * a1 = argc > 2 ? JS_ToCString(cx, argv[2]) : NULL, * a2 = argc > 3 ? JS_ToCString(cx, argv[3]) : NULL;
    JSValue j1 = JS_JSONStringify(cx, mine, JS_UNDEFINED, JS_UNDEFINED), j2 = JS_JSONStringify(cx, theirs, JS_UNDEFINED, JS_UNDEFINED);
    const char * m = JS_ToCString(cx, j1), * t = JS_ToCString(cx, j2);
    mynos_log("jsd: copy differs: %s(%s, %s): copy %.200s, Ariadne %.200s\n", op ? op : "?", a1 ? a1 : "", a2 ? a2 : "",
              m ? m : "?", t ? t : "?");
    if (op) JS_FreeCString(cx, op);
    if (a1) JS_FreeCString(cx, a1);
    if (a2) JS_FreeCString(cx, a2);
    if (m) JS_FreeCString(cx, m);
    if (t) JS_FreeCString(cx, t);
    JS_FreeValue(cx, j1);
    JS_FreeValue(cx, j2);
  }
}
#endif

/* jsd's own time in the DOM's calls, the waits for Ariadne apart: its C,
   the copy's OCaml (reads answered, writes applied, replies taken in); and
   the calls made, those answered here with them (jsd totals) */
static long long tot_native_us;
static long tot_native_calls;
static JSValue dom_call_(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv);
static JSValue dom_call(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  long long t0 = now_us(), w0 = dom_us;
  JSValue r = dom_call_(cx, this, argc, argv);
  __atomic_fetch_add(&tot_native_us, (now_us() - t0) - (dom_us - w0), __ATOMIC_RELAXED);
  __atomic_fetch_add(&tot_native_calls, 1, __ATOMIC_RELAXED);
  return r;
}
static JSValue dom_call_(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  struct context * c = JS_GetContextOpaque(cx);
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int i;
  (void)this;
  if (c->dom[0] == 0) return JS_ThrowReferenceError(cx, "no DOM in this context");
  if (argc < 1) return JS_ThrowTypeError(cx, "__dom: no operation");
#ifdef JSD_OCAML
  JSValue mine = JS_UNDEFINED;
  int have_mine = 0, mode = copy_mode();
  if (mode && copy_answer(cx, c, argc, argv, &mine)) {
    if (mode == 1 || mode == 3) return mine;
    have_mine = 1;
  }
#endif
  wire_writer_init(&w);
  wire_put_cstring(&w, DOM_PROTOCOL);
  wire_put_int(&w, 0);
#ifdef JSD_OCAML
  int piggy = 0;
#endif
  for (i = 0; i < argc; i++) {
    size_t n;
    const char * s = JS_ToCStringLen(cx, &n, argv[i]);
    if (!s) { wire_writer_free(&w); return JS_EXCEPTION; }
    if (i == 1) wire_put_int(&w, argc - 1);          /* the arguments: a list */
#ifdef JSD_OCAML
    if (i == 0 && argc >= 2 && (c->rs->batch_n || (c->rs->copy_live && mode && !is_read(s, n)))) {
      int tilde = c->rs->copy_live && mode && !is_read(s, n);
      char * t = malloc(n + 1), * o;
      size_t on;
      /* (the batch: this session's only; another's sent first) */
      if (c->rs->batch_n) {
        size_t sn;
        const char * sid = JS_ToCStringLen(cx, &sn, argv[1]);
        if (sid && (strlen(c->rs->batch_sid) != sn || memcmp(c->rs->batch_sid, sid, sn))) batch_flush(c);
        if (sid) JS_FreeCString(cx, sid);
      }
      if (t) {
        t[0] = '~';
        memcpy(t + 1, s, n);
        o = with_batch(c->rs, tilde ? t : t + 1, tilde ? n + 1 : n, &on);
        free(t);
        if (o) {
          wire_put_string(&w, o, (unsigned int)on);
          free(o);
          piggy = tilde;
          JS_FreeCString(cx, s);
          continue;
        }
      }
    }
#endif
    wire_put_string(&w, s, (unsigned int)n);
    JS_FreeCString(cx, s);
  }
  if (argc == 1) wire_put_int(&w, 0);
  /* a read remembered in this run: answered from there; any other call
     forgets them */
  int read;
  struct psite * site = NULL;
  {
    size_t n;
    const char * op = JS_ToCStringLen(cx, &n, argv[0]);
    read = dcache_on && op && is_read(op, n);
#ifdef JSD_OCAML
    if (!op || !is_read(op, n)) c->rs->copy_gen++;
#endif
    if (prof_on && op) { pthread_mutex_lock(&prof_lk); site = prof_site(cx, op, n); pthread_mutex_unlock(&prof_lk); }
    if (op) JS_FreeCString(cx, op);
  }
  if (!w.error) {
    if (!read) dcache_clear(c->rs);
    else {
      struct dentry * e = dcache_find(c->rs, w.buf, w.len);
      if (e) {
        wire_writer_free(&w);
        dom_cached++;
        if (site) { pthread_mutex_lock(&prof_lk); site->cached++; pthread_mutex_unlock(&prof_lk); }
        return dom_reply(cx, e->val, e->vlen, NULL);
      }
    }
  }
  /* the time waited for the browser does not count against the run's */
  long t0 = now_ms();
  long long u0 = now_us();
  /* the service's session: the request, its reply */
  if (w.error || c->dom_svc < 0) {
    wire_writer_free(&w);
    return JS_ThrowInternalError(cx, "the DOM's service is not there");
  }
  switch (dom_exchange(c->rs, c->dom_svc, w.buf, w.len, &msg)) {
  case 0: break;
  case -1:
    wire_writer_free(&w);
    return JS_ThrowInternalError(cx, "the DOM's service is not there");
  default:
    wire_writer_free(&w);
    return JS_ThrowInternalError(cx, "the DOM's service did not answer");
  }
  if (c->rs->deadline > 0) c->rs->deadline += now_ms() - t0;
  dom_calls++; dom_us += now_us() - u0;
  if (site) { pthread_mutex_lock(&prof_lk); site->calls++; site->us += now_us() - u0; pthread_mutex_unlock(&prof_lk); }
  /* the page is gone (Ariadne closed its session: a navigation unloaded
     it): its run ends at once (the interrupt handler's deadline passed),
     whatever the script catches */
  {
    wire_reader q;
    wire_reader_init(&q, msg->start, msg->size);
    if (wire_get_int(&q) != 0) {
      unsigned int n;
      const char * m = wire_get_string(&q, &n);
      if (!q.error && n == 12 && memcmp(m, "no such page", 12) == 0 && c->rs->deadline > 0) c->rs->deadline = 1;
    }
  }
  if (read && !w.error) {
    /* (the request's bytes: its key; the reply kept if not an error) */
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) dcache_add(c->rs, w.buf, w.len, msg->start, msg->size);
  }
  wire_writer_free(&w);
#ifdef JSD_OCAML
  if (piggy) return copy_piggy_reply(cx, c, argv[1], msg);
  if (have_mine) {
    JSValue theirs = dom_reply(cx, msg->start, msg->size, msg);
    copy_compare(cx, argc, argv, mine, theirs);
    JS_FreeValue(cx, mine);
    return theirs;
  }
#endif
  return dom_reply(cx, msg->start, msg->size, msg);
}

/* a DOM reply (its bytes; [msg], freed after, if it is a message): an
   array of strings, or the error thrown */
static JSValue dom_reply(JSContext * cx, const char * bytes, unsigned int size, mynos_msg_t * msg)
{
  wire_reader r;
  wire_reader_init(&r, bytes, size);
  if (wire_get_int(&r) != 0) {
    unsigned int n;
    const char * m = wire_get_string(&r, &n);
    JSValue e = r.error ? JS_ThrowPlainError(cx, "the DOM's service failed")
                        : JS_ThrowPlainError(cx, "%.*s", (int)n, m);
    if (msg) mynos_freeMsg(&msg);
    return e;
  } else {
    long long count = wire_get_int(&r), k;
    JSValue arr = JS_NewArray(cx);
    for (k = 0; k < count && !r.error; k++) {
      unsigned int n;
      const char * s = wire_get_string(&r, &n);
      if (r.error) break;
      JS_SetPropertyUint32(cx, arr, (uint32_t)k, JS_NewStringLen(cx, s, n));
    }
    if (msg) mynos_freeMsg(&msg);
    return arr;
  }
}

static JSValue new_realm(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv);
static JSValue realm_global(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv);
static JSValue caller_ctx(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv);

/* ---- module scripts (the HTML Standard's): a specifier resolved and a
   module fetched by the context's own JavaScript (Ariadne's prelude:
   __resolveModule, its import maps and the URL Standard's parser;
   __fetchModule, through the DOM's service); QuickJS links and runs them,
   each module once a context (its module map) ---- */

/* the context's entry [fn] (its global's property of the private name
   fn: the prelude's, which no page sees), called */
static JSValue call_global(JSContext * cx, const char * fn, int argc, JSValueConst * argv)
{
  struct rtstate * rs = ((struct context *)JS_GetContextOpaque(cx))->rs;
  JSValue global = JS_GetGlobalObject(cx), f = get_private(cx, rs, global, fn), r;
  if (!JS_IsFunction(cx, f)) r = JS_ThrowReferenceError(cx, "%s is not defined", fn);
  else r = JS_Call(cx, f, global, argc, argv);
  JS_FreeValue(cx, f);
  JS_FreeValue(cx, global);
  return r;
}

static char * module_normalize(JSContext * cx, const char * base, const char * name, void * opaque)
{
  JSValue a[2], r;
  const char * u;
  char * out;
  (void)opaque;
  a[0] = JS_NewString(cx, name);
  a[1] = JS_NewString(cx, base);
  r = call_global(cx, "__resolveModule", 2, a);
  JS_FreeValue(cx, a[0]);
  JS_FreeValue(cx, a[1]);
  if (JS_IsException(r)) return NULL;
  u = JS_ToCString(cx, r);
  JS_FreeValue(cx, r);
  if (!u) return NULL;
  out = js_strdup(cx, u);
  JS_FreeCString(cx, u);
  return out;
}

/* a module's code compiled (its name its URL; import.meta made by the
   prelude's __importMeta): the module, or NULL (an exception) */
static JSValue compile_module(JSContext * cx, const char * src, size_t len, const char * name, JSValueConst meta_url)
{
  char * buf = malloc(len + 1);
  JSValue f, meta;
  if (!buf) return JS_ThrowOutOfMemory(cx);
  memcpy(buf, src, len);
  buf[len] = 0;
  f = JS_Eval(cx, buf, len, name, JS_EVAL_TYPE_MODULE | JS_EVAL_FLAG_COMPILE_ONLY);
  free(buf);
  if (JS_IsException(f)) return f;
  meta = JS_GetImportMeta(cx, JS_VALUE_GET_PTR(f));
  if (!JS_IsException(meta)) {
    JSValue a[2];
    a[0] = meta;
    a[1] = JS_IsUndefined(meta_url) ? JS_NewString(cx, name) : JS_DupValue(cx, meta_url);
    JS_FreeValue(cx, call_global(cx, "__importMeta", 2, a));
    JS_FreeValue(cx, a[1]);
  }
  JS_FreeValue(cx, meta);
  return f;
}

static JSModuleDef * module_load(JSContext * cx, const char * url, void * opaque)
{
  JSValue a, r, f;
  const char * code;
  size_t n;
  JSModuleDef * m;
  (void)opaque;
  a = JS_NewString(cx, url);
  r = call_global(cx, "__fetchModule", 1, &a);
  JS_FreeValue(cx, a);
  if (JS_IsException(r)) return NULL;
  code = JS_ToCStringLen(cx, &n, r);
  JS_FreeValue(cx, r);
  if (!code) return NULL;
  f = compile_module(cx, code, n, url, JS_UNDEFINED);
  JS_FreeCString(cx, code);
  if (JS_IsException(f)) return NULL;
  m = JS_VALUE_GET_PTR(f);
  JS_FreeValue(cx, f);
  return m;
}

/* __runModule(code, name, url): a module script run (its imports fetched,
   linked, then its body): its evaluation's promise */
static JSValue run_module(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  const char * code, * name;
  size_t n;
  JSValue f;
  (void)this;
  if (argc < 3) return JS_ThrowTypeError(cx, "__runModule: code, name, url");
  code = JS_ToCStringLen(cx, &n, argv[0]);
  if (!code) return JS_EXCEPTION;
  name = JS_ToCString(cx, argv[1]);
  if (!name) { JS_FreeCString(cx, code); return JS_EXCEPTION; }
  f = compile_module(cx, code, n, name, argv[2]);
  JS_FreeCString(cx, code);
  JS_FreeCString(cx, name);
  if (JS_IsException(f)) return f;
  return JS_EvalFunction(cx, f);
}

/* a page's runtime, made by its thread (QuickJS takes the stack's top
   there): 0 if there is no room */
static int make_runtime(struct rtstate * rs)
{
  if (!(rs->rt = JS_NewRuntime())) return 0;
  if (!(rs->gone = calloc(1, sizeof *rs->gone))) { JS_FreeRuntime(rs->rt); rs->rt = NULL; return 0; }
  rs->gone->rt = rs->rt; rs->gone->rs = rs; rs->gone->id = -1; rs->gone->dom_svc = -1;
  JS_SetMemoryLimit(rs->rt, MEMORY);
  /* (the stack this thread really has, less a quarter of a megabyte for
     the C below QuickJS's checks: the limit assumed BIG, a thread with
     less (an OCaml domain's, its stack not the default asked for) overran
     it in deep recursion, jsd killed for an invalid memory access in
     QuickJS's allocator: Reddit's page, twice) */
  {
    size_t limit = stack_limit, size = 0;
    void * base = NULL;
    pthread_attr_t a;
    if (pthread_getattr_np(pthread_self(), &a) == 0) {
      if (pthread_attr_getstack(&a, &base, &size) == 0 && base) {
        char here;
        size_t left = (size_t)(&here - (char *)base);
        if (left > 512 * 1024 && left - 256 * 1024 < limit) limit = left - 256 * 1024;
        else if (left <= 512 * 1024) limit = left / 2;
      }
      pthread_attr_destroy(&a);
    }
    static int told;
    if (!told) { told = 1; mynos_log("jsd: a runtime's thread: a stack of %zu KB, JavaScript given %zu KB\n", size / 1024, limit / 1024); }
    JS_SetMaxStackSize(rs->rt, limit);
  }
  JS_SetInterruptHandler(rs->rt, interrupt, rs);
  JS_SetHostPromiseRejectionTracker(rs->rt, rejection, NULL);
  JS_SetModuleLoaderFunc(rs->rt, module_normalize, module_load, NULL);
  return 1;
}

/* ... and freed with its last context (its thread then ends) */
static void free_runtime(struct rtstate * rs)
{
  int i;
  for (i = 0; i < rs->pnames_n; i++) { JS_FreeValueRT(rs->rt, rs->pnames[i].sym); free(rs->pnames[i].name); }
  free(rs->pnames); rs->pnames = NULL; rs->pnames_n = rs->pnames_cap = 0;
  JS_FreeRuntime(rs->rt); rs->rt = NULL;
  dcache_clear(rs); free(rs->dcache); rs->dcache = NULL; rs->dcache_n = 0;
  free(rs->gone->out); free(rs->gone); rs->gone = NULL;
  dom_close(rs);
}

/* a context in [rs], the runtime of the calling thread (made with its
   first): another realm of the same page's has its objects pass between
   them, as a same-origin frame's in a browser */
static int new_context(int owner, const char * dom, unsigned int dom_len, struct rtstate * rs)
{
  int i;
  struct context * c;
  JSValue global, console;
  if (!rs->rt && !make_runtime(rs)) return -1;
  LOCK();
  for (i = 0; i < MAXCTX && ctxs[i].taken; i++) ;
  if (i == MAXCTX) { UNLOCK(); return -1; }   /* (a runtime with no context: its thread ends) */
  c = &ctxs[i];
  memset(c, 0, sizeof *c);
  c->taken = 1;
  UNLOCK();
  c->rt = rs->rt;
  c->rs = rs;
  c->n_unhandled = 0;
  c->cx = JS_NewContext(c->rt);
  if (!c->cx) { LOCK(); memset(c, 0, sizeof *c); UNLOCK(); return -1; }
  c->rs->users++;
  JS_SetContextOpaque(c->cx, c);
  global = JS_GetGlobalObject(c->cx);
  /* DOMException in every context: QuickJS-ng adds it only to a runtime's
     first (JS_AddIntrinsicAToB adds it while its class is not registered,
     and a class is the runtime's); this one makes the context's own */
  {
    JSValue de = JS_GetPropertyStr(c->cx, global, "DOMException");
    if (JS_IsUndefined(de)) JS_AddIntrinsicDOMException(c->cx);
    JS_FreeValue(c->cx, de);
  }
  console = JS_NewObject(c->cx);
  JS_SetPropertyStr(c->cx, console, "log", JS_NewCFunctionMagic(c->cx, console_print, "log", 1, JS_CFUNC_generic_magic, 0));
  JS_SetPropertyStr(c->cx, console, "info", JS_NewCFunctionMagic(c->cx, console_print, "info", 1, JS_CFUNC_generic_magic, 0));
  JS_SetPropertyStr(c->cx, console, "debug", JS_NewCFunctionMagic(c->cx, console_print, "debug", 1, JS_CFUNC_generic_magic, 0));
  JS_SetPropertyStr(c->cx, console, "warn", JS_NewCFunctionMagic(c->cx, console_print, "warn", 1, JS_CFUNC_generic_magic, 1));
  JS_SetPropertyStr(c->cx, console, "error", JS_NewCFunctionMagic(c->cx, console_print, "error", 1, JS_CFUNC_generic_magic, 2));
  JS_SetPropertyStr(c->cx, global, "console", console);
  set_private(c->cx, c->rs, global, "__random", JS_NewCFunction(c->cx, random_bytes, "__random", 1));
  set_private(c->cx, c->rs, global, "__latin1Bytes", JS_NewCFunction(c->cx, latin1_bytes, "__latin1Bytes", 1));
  JS_SetPropertyStr(c->cx, global, "__private", JS_NewCFunction(c->cx, private_name, "__private", 1));
  JS_SetPropertyStr(c->cx, global, "__privateKeys", JS_NewCFunction(c->cx, private_keys, "__privateKeys", 1));
  set_private(c->cx, c->rs, global, "__htmlDDA", JS_NewCFunction(c->cx, html_dda, "__htmlDDA", 1));
  set_private(c->cx, c->rs, global, "__crypto", JS_NewCFunction(c->cx, webcrypto_call, "__crypto", 1));
  set_private(c->cx, c->rs, global, "__audio", JS_NewCFunction(c->cx, audio_call, "__audio", 3));
  set_private(c->cx, c->rs, global, "__mse", JS_NewCFunction(c->cx, mse_call, "__mse", 3));
  set_private(c->cx, c->rs, global, "__rtc", JS_NewCFunction(c->cx, rtc_call, "__rtc", 3));
  set_private(c->cx, c->rs, global, "__evalScript", JS_NewCFunction(c->cx, jscache_eval_js, "__evalScript", 2));
  set_private(c->cx, c->rs, global, "__microtaskCheckpoint", JS_NewCFunction(c->cx, microtask_checkpoint, "__microtaskCheckpoint", 0));
  if (dom_len > 0 && dom_len < sizeof c->dom) {
    memcpy(c->dom, dom, dom_len);
    c->dom[dom_len] = 0;
    set_private(c->cx, c->rs, global, "__dom", JS_NewCFunction(c->cx, dom_call, "__dom", 1));
    set_private(c->cx, c->rs, global, "__realm", JS_NewCFunction(c->cx, new_realm, "__realm", 0));
    set_private(c->cx, c->rs, global, "__realmGlobal", JS_NewCFunction(c->cx, realm_global, "__realmGlobal", 1));
    set_private(c->cx, c->rs, global, "__callerCtx", JS_NewCFunction(c->cx, caller_ctx, "__callerCtx", 1));
    set_private(c->cx, c->rs, global, "__runModule", JS_NewCFunction(c->cx, run_module, "__runModule", 3));
  }
  /* its DOM's service, shared with the other contexts of that browser
     (no entry left: __dom says the service is not there) */
  c->dom_svc = c->dom[0] ? dom_use(c->dom) : -1;
  LOCK();
  c->id = next_id++;
  c->owner = owner;
  c->used = 1;
  UNLOCK();
  set_private(c->cx, c->rs, global, "__ctxId", JS_NewInt32(c->cx, c->id));
  JS_FreeValue(c->cx, global);
  return i;
}

/* the Web Audio (or MSE) objects of context id, at mediad, freed (it
   goes) */
static void audio_forget(int id, const char * protocol)
{
  wire_writer w;
  mynos_msg_t * msg = NULL;
  int port = protocol[0] == 'r' ? rtc_port : media_port;
  int ch = port >= 0 ? mynos_connectToPort(port) : -1;
  if (ch < 0) return;
  wire_writer_init(&w);
  wire_put_cstring(&w, protocol);
  wire_put_int(&w, 0);
  wire_put_cstring(&w, "forget");
  wire_put_int(&w, id);
  wire_put_int(&w, 0);
  wire_put_int(&w, 0);
  if (!w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 5000) >= 0) mynos_freeMsg(&msg);
  mynos_freeChannel(ch);
  wire_writer_free(&w);
}

/* (by its runtime's thread) */
static void free_context(struct context * c)
{
  struct rtstate * rs = c->rs;
  int id = c->id;
  LOCK(); c->used = 0; UNLOCK();          /* (no request finds it any more) */
  { int i; for (i = 0; i < c->n_unhandled; i++) { JS_FreeValue(c->cx, c->unhandled[i][0]); JS_FreeValue(c->cx, c->unhandled[i][1]); } }
  c->n_unhandled = 0;
  if (rs->running == c) rs->running = NULL;
  if (c->dom[0]) dom_release(c->dom_svc);
  if (c->audio) audio_forget(id, "webaudio/1");
  if (c->mse) audio_forget(id, "mse/1");
  if (c->rtc) audio_forget(id, "rtc/1");
  JS_SetContextOpaque(c->cx, rs->gone);
  JS_FreeContext(c->cx);
  /* the runtime with its last context */
  if (--rs->users == 0) free_runtime(rs);
  free(c->out);
  LOCK(); memset(c, 0, sizeof *c); UNLOCK();
  /* the realms it made, with it (one freed may free others) */
  for (;;) {
    struct context * k = NULL;
    int j;
    LOCK();
    for (j = 0; j < MAXCTX && !k; j++)
      if (ctxs[j].used && ctxs[j].rs == rs && ctxs[j].maker == id) k = &ctxs[j];
    UNLOCK();
    if (!k) break;
    free_context(k);
  }
}

/* __realmGlobal(id): the global object of context [id], if it is a realm
   of this one's runtime (the same agent's: a same-origin frame's); else
   undefined */
static JSValue realm_global(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  struct context * me = JS_GetContextOpaque(cx);
  int id, i;
  (void)this;
  struct context * c = NULL;
  if (argc < 1 || JS_ToInt32(cx, &id, argv[0])) return JS_UNDEFINED;
  LOCK();
  for (i = 0; i < MAXCTX && !c; i++)
    if (ctxs[i].used && ctxs[i].id == id && ctxs[i].rs == me->rs) c = &ctxs[i];
  UNLOCK();
  return c ? JS_GetGlobalObject(c->cx) : JS_UNDEFINED;   /* (ours: only this thread frees it) */
}

/* __callerCtx(n): the number of the context whose script called, n
   JavaScript functions up (0: the function calling __callerCtx; 1: its
   caller): the HTML Standard's incumbent global, for postMessage's
   source and origin; -1 if none */
static JSValue caller_ctx(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  int n = 1;
  JSContext * realm;
  struct context * c;
  (void)this;
  if (argc >= 1 && JS_ToInt32(cx, &n, argv[0])) return JS_EXCEPTION;
  realm = JS_GetCallerRealm(cx, n);
  c = realm ? JS_GetContextOpaque(realm) : NULL;
  return JS_NewInt32(cx, c ? c->id : -1);
}

/* __realm(): a new context in this one's runtime (a same-origin frame's
   global, for Ariadne): its global object, which has __ctxId, its number */
static JSValue new_realm(JSContext * cx, JSValueConst this, int argc, JSValueConst * argv)
{
  struct context * parent = JS_GetContextOpaque(cx);
  int i;
  JSValue g;
  (void)this; (void)argc; (void)argv;
  if (parent == parent->rs->gone) return JS_ThrowInternalError(cx, "jsd: a context that is gone");
  i = new_context(parent->owner, parent->dom, (unsigned int)strlen(parent->dom), parent->rs);
  if (i < 0) return JS_ThrowInternalError(cx, "jsd: no more contexts");
  ctxs[i].maker = parent->id;
  g = JS_GetGlobalObject(ctxs[i].cx);
  set_private(ctxs[i].cx, ctxs[i].rs, g, "__ctxId", JS_NewInt32(ctxs[i].cx, ctxs[i].id));
  return g;
}

/* context [id], the caller's, of the runtime [rs] (this thread's) */
static struct context * owned(struct rtstate * rs, int ch, int id, int caller)
{
  int i;
  struct context * c = NULL;
  LOCK();
  for (i = 0; i < MAXCTX && !c; i++)
    if (ctxs[i].used && ctxs[i].id == id && ctxs[i].rs == rs) c = &ctxs[i];
  UNLOCK();
  if (!c) { reply_error(ch, "no such context"); return NULL; }
  if (c->owner != caller) { reply_error(ch, "not your context"); return NULL; }
  c->maker = 0;
  return c;
}

/* a request queued for [rs]'s thread (under lk): 0 if there is no memory */
static int push_job(struct rtstate * rs, int ch, int caller, mynos_msg_t * m)
{
  struct job * j = malloc(sizeof *j);
  if (!j) return 0;
  j->ch = ch; j->caller = caller; j->m = m; j->next = NULL;
  if (rs->last) rs->last->next = j; else rs->jobs = j;
  rs->last = j;
  pthread_cond_signal(&rs->cv);
  return 1;
}

/* a value as text: a string as it is, else JSON if it has a form there,
   else String(value) */
static void put_value(wire_writer * w, JSContext * cx, JSValueConst v)
{
  size_t n;
  const char * s;
  JSValue j = JS_UNDEFINED;
  if (JS_IsObject(v) && !JS_IsFunction(cx, v)) {
    j = JS_JSONStringify(cx, v, JS_UNDEFINED, JS_UNDEFINED);
    if (JS_IsException(j)) { JS_FreeValue(cx, JS_GetException(cx)); j = JS_UNDEFINED; }
  }
  s = JS_ToCStringLen(cx, &n, JS_IsString(j) ? j : v);
  if (s) { wire_put_string(w, s, n); JS_FreeCString(cx, s); }
  else { JS_FreeValue(cx, JS_GetException(cx)); wire_put_cstring(w, "?"); }
  JS_FreeValue(cx, j);
}

/* an exception: its text, and its stack if it has one */
static void put_exception(wire_writer * w, JSContext * cx, JSValueConst e)
{
  const char * s = JS_ToCString(cx, e);
  JSValue stack = JS_IsObject(e) ? JS_GetPropertyStr(cx, e, "stack") : JS_UNDEFINED;
  const char * st = JS_IsString(stack) ? JS_ToCString(cx, stack) : NULL;
  char * b;
  size_t n = (s ? strlen(s) : 1) + (st ? strlen(st) + 1 : 0) + 1;
  b = malloc(n);
  if (b) {
    snprintf(b, n, "%s%s%s", s ? s : "?", st && *st ? "\n" : "", st ? st : "");
    wire_put_cstring(w, b);
    free(b);
  } else wire_put_cstring(w, "?");
  if (s) JS_FreeCString(cx, s);
  if (st) JS_FreeCString(cx, st);
  JS_FreeValue(cx, stack);
}

/* the contexts of programs that have ended: freed, each by its runtime's
   thread (checked at most once a second, before a request; at once when
   [force]: the sweep request, which jsd's main thread sends when it sees a
   context's program gone, so that a page's sound stops with Ariadne even
   when no other request comes). (The front thread's) */
static void owner_checks(int force)
{
  static long last = 0;
  int owners[MAXCTX], n_owners = 0, i, j;
  if (!force && now_ms() - last < 1000) return;
  last = now_ms();
  LOCK();
  for (i = 0; i < MAXCTX; i++) {
    if (!ctxs[i].used || ctxs[i].doomed) continue;
    for (j = 0; j < n_owners && owners[j] != ctxs[i].owner; j++) ;
    if (j == n_owners) owners[n_owners++] = ctxs[i].owner;
  }
  UNLOCK();
  for (j = 0; j < n_owners; j++) {
    int info = mynos_processInfo(owners[j]), n = 0;
    if (info >= 0 && (info & MYNOS_PROC_ALIVE)) continue;
    LOCK();
    for (i = 0; i < MAXCTX; i++) {
      if (!ctxs[i].used || ctxs[i].doomed || ctxs[i].owner != owners[j]) continue;
      ctxs[i].doomed = 1; n++;
      push_job(ctxs[i].rs, -1, owners[j], NULL);
    }
    UNLOCK();
    mynos_log("jsd: program %d ended: its %d contexts freed\n", owners[j], n);
  }
}

/* ---- requests ---- */

static const wire_request_doc requests[] = {
  { 0, "create", "dom:S", "context:I",
    "A JavaScript context of its own (a page's): its globals, console; its memory and run time limited. "
    "dom: the service (dom/1) its __dom(op, ...args) calls, or \"\": none." },
  { 0, "eval", "(context:I,code:S,name:S)", "(ok:B,value:S,console:S)",
    "Run code (a script; name: its file, for the stack) in the context: whether it ended without an "
    "exception, its value (or the exception, with the stack), and what console printed." },
  { 0, "destroy", "context:I", "U", "Free a context." },
  { 0, "realm", "context:I", "context:I",
    "A context in another's runtime (a realm of the same agent: a same-origin frame's, for Ariadne): "
    "their objects pass between them (__realmGlobal(id), in each). Its number." },
  { 0, "call", "(context:I,entry:S,args:S)", "(ok:B,value:S,console:S)",
    "Call the context's entry (its global's property of the private name entry, __private's: one no "
    "script of a page sees) with the arguments the array literal args makes; replied as eval." },
  { 0, "sweep", "U", "U",
    "Free the contexts of programs that have ended, and their media at mediad, now (jsd's own main "
    "thread asks it once it sees one gone; any request does it at most once a second)." },
  { 1, "contexts", "U", "I",
    "How many contexts are open, once those of programs that have ended are freed (0: nobody uses "
    "the service: init may put another provider in its place)." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "JavaScript (jsd, in C: QuickJS-ng): contexts of their own, code run in them, console; "
    "for Ariadne and any program.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

/* the context's entry [entry] (the private name the prelude gives it)
   called with the arguments the array literal [args] makes (Ariadne's
   calls into the page's scripts: __event, __runTimers...; no name a page
   sees) */
static JSValue call_entry(struct context * c, const char * entry, const char * args, unsigned int alen, const char * fname)
{
  JSContext * cx = c->cx;
  JSValue global = JS_GetGlobalObject(cx), f = get_private(cx, c->rs, global, entry), a, r;
  JSValue argv[16];
  int64_t n = 0, i;
  if (JS_IsException(f)) { JS_FreeValue(cx, global); return f; }
  if (!JS_IsFunction(cx, f)) {
    JS_FreeValue(cx, f); JS_FreeValue(cx, global);
    return JS_ThrowReferenceError(cx, "%s is not defined", entry);
  }
  a = JS_Eval(cx, args, alen, fname, JS_EVAL_TYPE_GLOBAL);
  if (!JS_IsException(a) && (!JS_IsArray(a) || JS_GetLength(cx, a, &n) < 0 || n > 16)) {
    JS_FreeValue(cx, a);
    a = JS_ThrowTypeError(cx, "jsd: call %s: its arguments, an array of 16 at most", entry);
  }
  if (JS_IsException(a)) { JS_FreeValue(cx, f); JS_FreeValue(cx, global); return a; }
  for (i = 0; i < n; i++) argv[i] = JS_GetPropertyInt64(cx, a, i);
  r = JS_Call(cx, f, global, (int)n, argv);
  for (i = 0; i < n; i++) JS_FreeValue(cx, argv[i]);
  JS_FreeValue(cx, a); JS_FreeValue(cx, f); JS_FreeValue(cx, global);
  return r;
}

/* a run: [code] (a script) evaluated, or the context's entry [entry]
   (call_entry) called with the arguments [code] gives; its jobs, its
   rejections; its result and console replied */
static void run_request(int ch, struct context * c, const char * code, unsigned int clen, const char * entry,
                        const char * name, unsigned int nlen)
{
  char * src, fname[128];
  JSValue v;
  wire_writer w;
  /* JS_Eval wants the source ended by a 0 */
  src = malloc(clen + 1);
  if (!src) { reply_error(ch, "jsd: out of memory"); return; }
  memcpy(src, code, clen);
  src[clen] = 0;
  if (nlen >= sizeof fname) nlen = sizeof fname - 1;
  memcpy(fname, name, nlen);
  fname[nlen] = 0;
  c->out_len = 0;
  c->rs->deadline = now_ms() + RUN_MS;
  c->rs->running = c;
  c->rs->copy_gen++;
  copy_answered = copy_syncs = copy_entries = copy_piggy = copy_batched = 0; copy_sync_us = copy_apply_us = copy_ariadne_us = 0;
  long long run0 = now_us();
  long gc_runs0;
  long long gc_us0 = gc_us_of(c->rt, &gc_runs0);
  dom_calls = dom_lookups = dom_cached = 0; dom_us = lookup_us = 0;
  prof_tick();
  prof_last = run0; prof_dom_last = 0; prof_gc_last = gc_us0;
  dcache_clear(c->rs);
  /* (a big script's bytecode from the cache, or kept there) */
  v = entry ? call_entry(c, entry, src, clen, nlen ? fname : "<call>") : jscache_eval(c->cx, src, clen, nlen ? fname : "<eval>");
  /* then the jobs it queued: promises' callbacks, async functions (their
     exceptions go to the console) */
  {
    JSContext * jc;
    int k;
    for (;;) {
      /* (a long chain of jobs, a real app's start under QEMU: each its
         time, the run as a whole bounded) */
      long t = now_ms(), cap = run0 / 1000 + RUN_CAP_MS;
      if (c->rs->deadline > 0 && c->rs->deadline < t + JOB_MS) c->rs->deadline = t + JOB_MS < cap ? t + JOB_MS : cap;
      if ((k = JS_ExecutePendingJob(c->rt, &jc)) == 0) break;
      if (k < 0) {
        JSValue e = JS_GetException(jc);
        const char * m = JS_ToCString(jc, e);
        out_add(c, "error: (in a promise) ", 22);
        if (m) { out_add(c, m, strlen(m)); JS_FreeCString(jc, m); }
        out_add(c, "\n", 1);
        JS_FreeValue(jc, e);
      }
    }
    /* then the rejections no handler took, in this runtime's realms (their
       event may queue jobs) */
    {
      struct context * rj[MAXCTX];
      int j, nr = 0, told = 0;
      LOCK();
      for (j = 0; j < MAXCTX; j++)
        if (ctxs[j].used && ctxs[j].rs == c->rs && ctxs[j].n_unhandled > 0) rj[nr++] = &ctxs[j];
      UNLOCK();
      for (j = 0; j < nr; j++) { tell_rejections(rj[j]); told = 1; }
      if (told) {
        while ((k = JS_ExecutePendingJob(c->rt, &jc)) > 0) ;
        if (k < 0) JS_FreeValue(jc, JS_GetException(jc));
      }
    }
  }
#ifdef JSD_OCAML
  batch_flush(c);
#endif
  c->rs->deadline = 0;
  c->rs->running = NULL;
  {
    long long run = now_us() - run0;
    long gc_runs;
    long long gc_us = gc_us_of(c->rt, &gc_runs) - gc_us0;
    gc_runs -= gc_runs0;
    if (prof_on) prof_run(fname, run, gc_runs, gc_us);
    __atomic_fetch_add(&tot_run_us, run, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_dom_us, dom_us, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_sync_us, copy_sync_us, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_runs, 1, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_calls, dom_calls, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_answered, copy_answered, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_syncs, copy_syncs, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_entries, copy_entries, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_piggy, copy_piggy, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_batched, copy_batched, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_apply_us, copy_apply_us, __ATOMIC_RELAXED);
    __atomic_fetch_add(&tot_ariadne_us, copy_ariadne_us, __ATOMIC_RELAXED);
    if (run > 1000000)
      mynos_log("jsd: a run of %lld ms (%s): %ld DOM calls, %lld ms waiting for them (%ld lookups, %lld ms); %ld reads remembered; %ld collections, %lld ms; "
                "%ld reads answered by the copy, %ld syncs (%ld nodes, %lld ms)\n",
                run / 1000, fname, dom_calls, dom_us / 1000, dom_lookups, lookup_us / 1000, dom_cached, gc_runs, gc_us / 1000,
                copy_answered, copy_syncs, copy_entries, copy_sync_us / 1000);
  }
  free(src);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  if (JS_IsException(v)) {
    JSValue e = JS_GetException(c->cx);
    wire_put_bool(&w, 0);
    put_exception(&w, c->cx, e);
    JS_FreeValue(c->cx, e);
  } else {
    wire_put_bool(&w, 1);
    put_value(&w, c->cx, v);
  }
  JS_FreeValue(c->cx, v);
  wire_put_string(&w, c->out ? c->out : "", (unsigned int)c->out_len);
  send_reply(ch, &w);
}

/* a request served by its runtime's thread (the front one read its head) */
static void handle(struct rtstate * rs, int ch, int caller, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  int kind;
  struct context * c;

  wire_reader_init(&r, msg, len);
  wire_get_string(&r, &n);
#define END() if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return; }
  kind = wire_get_int(&r);
  switch (kind) {
  case 0: {                                        /* create */
    int i;
    unsigned int dlen;
    const char * dom = wire_get_string(&r, &dlen);
    wire_writer w;
    END();
    if ((i = new_context(caller, dom, dlen, rs)) < 0) { reply_error(ch, "jsd: no more contexts"); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, ctxs[i].id);
    send_reply(ch, &w);
    break;
  }
  case 1: {                                        /* eval */
    int cid = wire_get_int(&r);
    unsigned int clen, nlen;
    const char * code = wire_get_string(&r, &clen);
    const char * name = wire_get_string(&r, &nlen);
    END();
    if (!(c = owned(rs, ch, cid, caller))) return;
    run_request(ch, c, code, clen, NULL, name, nlen);
    break;
  }
  case 4: {                                        /* call */
    int cid = wire_get_int(&r);
    unsigned int elen, alen;
    const char * e = wire_get_string(&r, &elen);
    const char * args = wire_get_string(&r, &alen);
    char entry[64];
    END();
    if (!(c = owned(rs, ch, cid, caller))) return;
    if (elen >= sizeof entry) { reply_error(ch, "jsd: call: an entry's name too long"); return; }
    memcpy(entry, e, elen);
    entry[elen] = 0;
    run_request(ch, c, args, alen, entry, entry, elen);
    break;
  }
  case 3: {                                        /* realm */
    int cid = wire_get_int(&r), i;
    wire_writer w;
    END();
    if (!(c = owned(rs, ch, cid, caller))) return;
    if ((i = new_context(caller, c->dom, (unsigned int)strlen(c->dom), rs)) < 0) { reply_error(ch, "jsd: no more contexts"); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, ctxs[i].id);
    send_reply(ch, &w);
    break;
  }
  case 2: {                                        /* destroy */
    int cid = wire_get_int(&r);
    END();
    if (!(c = owned(rs, ch, cid, caller))) return;
    free_context(c);
    reply_unit(ch);
    break;
  }
  default:
    reply_error(ch, "unknown request");
  }
}

/* a runtime's thread: its requests in order; its end with its last
   context */
static void * agent(void * arg)
{
  struct rtstate * rs = arg;
  for (;;) {
    struct job * j;
    LOCK();
    while (!rs->jobs && rs->users > 0) pthread_cond_wait(&rs->cv, &lk);
    if (!(j = rs->jobs)) { UNLOCK(); break; }  /* (no context: nobody finds it any more) */
    if (!(rs->jobs = j->next)) rs->last = NULL;
    UNLOCK();
    if (j->m) {
      handle(rs, j->ch, j->caller, j->m->start, j->m->size);
      mynos_freeMsg(&j->m);
    } else
      for (;;) {                         /* its program has ended */
        struct context * c = NULL;
        int i;
        LOCK();
        for (i = 0; i < MAXCTX && !c; i++) if (ctxs[i].used && ctxs[i].doomed && ctxs[i].rs == rs) c = &ctxs[i];
        UNLOCK();
        if (!c) break;
        free_context(c);
      }
    free(j);
  }
  if (rs->rt) free_runtime(rs);
  pthread_cond_destroy(&rs->cv);
  free(rs);
  return NULL;
}

#ifdef JSD_OCAML
/* a page's runtime's thread, a domain's (jsdom.ml's spawn): OCaml's lock
   given back while the page's scripts run */
value jsd_agent_main(value p)
{
  caml_release_runtime_system();
  agent((void *)Nativeint_val(p));
  caml_acquire_runtime_system();
  return Val_unit;
}

/* the domain made, its thread with the stack QuickJS needs (BIG: a
   domain's thread is made with the default attributes); called by the
   front thread alone */
static int spawn_domain(struct rtstate * rs)
{
  static const value * spawn;
  pthread_attr_t at, old;
  int ok, set;
  set = pthread_getattr_default_np(&old) == 0;
  pthread_attr_init(&at);
  if (set) set = pthread_attr_setstacksize(&at, BIG) == 0 && pthread_setattr_default_np(&at) == 0;
  pthread_attr_destroy(&at);
  if (!set) return 0;
  caml_acquire_runtime_system();
  if (!spawn) spawn = caml_named_value("jsd_spawn");
  ok = spawn && Bool_val(caml_callback(*spawn, caml_copy_nativeint((intnat)rs)));
  caml_release_runtime_system();
  pthread_setattr_default_np(&old);
  pthread_attr_destroy(&old);
  return ok;
}
#endif

/* a new page's runtime and its thread, with its first request (create):
   0 if there is no room */
static int new_agent(int ch, int caller, mynos_msg_t * m)
{
  struct rtstate * rs = calloc(1, sizeof *rs);
  pthread_attr_t at;
  pthread_t t;
  int ok;
  if (!rs) return 0;
  rs->dom_ch = -1;
  pthread_cond_init(&rs->cv, NULL);
  if (!push_job(rs, ch, caller, m)) { pthread_cond_destroy(&rs->cv); free(rs); return 0; }
#ifdef JSD_OCAML
  (void)at; (void)t;
  ok = spawn_domain(rs);
#else
  pthread_attr_init(&at);
  pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
  ok = pthread_attr_setstacksize(&at, BIG) == 0 && pthread_create(&t, &at, agent, rs) == 0;
  pthread_attr_destroy(&at);
#endif
  if (ok) return 1;
  free(rs->jobs);
  pthread_cond_destroy(&rs->cv);
  free(rs);
  return 0;
}

/* the front thread: a request's head read; given to its context's
   runtime, or answered here. Whether the message was taken */
static int route(int ch, int caller, mynos_msg_t * m)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  long long what;
  wire_reader_init(&r, m->start, m->size);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    describe(ch);
    return 0;
  }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: jsd speaks " PROTOCOL);
    return 0;
  }
  what = wire_get_int(&r);
  if (r.error) { reply_error(ch, "malformed request"); return 0; }
  if (what == 0) {                                 /* create */
    if (new_agent(ch, caller, m)) return 1;
    reply_error(ch, "jsd: no more contexts");
    return 0;
  }
  if (what >= 1 && what <= 4) {                    /* a context's */
    long long cid = wire_get_int(&r);
    if (!r.error) {
      int i, taken = -1;
      LOCK();
      for (i = 0; i < MAXCTX && taken < 0; i++)
        if (ctxs[i].used && ctxs[i].id == cid) taken = push_job(ctxs[i].rs, ch, caller, m);
      UNLOCK();
      if (taken > 0) return 1;
      if (taken == 0) { reply_error(ch, "jsd: out of memory"); return 0; }
    }
    reply_error(ch, r.error ? "malformed request" : "no such context");
    return 0;
  }
  if (what != 5 && what != 6) { reply_error(ch, "unknown request"); return 0; }
  if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return 0; }
  owner_checks(1);
  if (what == 5) reply_unit(ch);                   /* sweep */
  else {                                           /* contexts */
    int i, open = 0;
    wire_writer w;
    LOCK();
    for (i = 0; i < MAXCTX; i++) if (ctxs[i].used && !ctxs[i].doomed) open++;
    UNLOCK();
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, open);
    send_reply(ch, &w);
  }
  return 0;
}

static void * serve(void * arg)
{
  int port = (int)(long)arg;
#ifdef JSD_OCAML
  if (!caml_c_thread_register()) mynos_log("jsd: the front thread not registered with OCaml's runtime\n");
#endif
  for (;;) {
    mynos_msg_t * m;
    int caller;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    caller = mynos_channelPeer(ch);
    owner_checks(0);
    if (!route(ch, caller, m)) mynos_freeMsg(&m);
  }
  return NULL;
}

/* the main thread, once the service's runs: each second, a context whose
   program has ended (its sound may still play at mediad, which sees jsd,
   not the program): the service asked to sweep (the contexts are their
   runtimes' threads'; only read here, under lk) */
static void watch_owners(int port)
{
  long tick = 0, last_runs = -1;
  for (;;) {
    int i, gone = 0;
    mynos_sleep(1000UL * 1000);
    if (++tick % 10 == 0 && access("/disk/jsd-totals", F_OK) == 0 && tot_runs != last_runs) {
      last_runs = tot_runs;
      mynos_log("jsd totals: %ld runs %lld ms: DOM %lld ms (%ld calls to the browser); the copy: %ld reads answered, %ld syncs (%lld ms), %ld changes with a call's answer, %ld nodes; Ariadne's work on them %lld ms, jsd's %lld ms; %ld writes kept back; in the calls, jsd's own %lld ms (%ld calls)\n",
                tot_runs, tot_run_us / 1000, tot_dom_us / 1000, tot_calls, tot_answered, tot_syncs, tot_sync_us / 1000, tot_piggy, tot_entries,
                tot_ariadne_us / 1000, tot_apply_us / 1000, tot_batched, tot_native_us / 1000, tot_native_calls);
    }
    for (i = 0; i < MAXCTX && !gone; i++) {
      int info, owner = 0;
      LOCK(); if (ctxs[i].used && !ctxs[i].doomed) owner = ctxs[i].owner; UNLOCK();
      if (!owner) continue;
      info = mynos_processInfo(owner);
      gone = info < 0 || !(info & MYNOS_PROC_ALIVE);
    }
    if (gone) {
      wire_writer w;
      mynos_msg_t * msg = NULL;
      int ch = mynos_connectToPort(port);
      if (ch < 0) continue;
      wire_writer_init(&w);
      wire_put_cstring(&w, PROTOCOL);
      wire_put_int(&w, 5);
      if (!w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 30000) >= 0)
        mynos_freeMsg(&msg);
      mynos_freeChannel(ch);
      wire_writer_free(&w);
    }
  }
}

int main(void)
{
  int port;
#ifdef JSD_OCAML
  {
    char * args[] = { "jsd", NULL };
    struct timespec a, b;
    clock_gettime(CLOCK_MONOTONIC, &a);
    /* each domain's (each page's) minor heap: 32k words (256 KB), not
       OCaml's 256k (2 MB a page); the environment's, if set, first */
    setenv("OCAMLRUNPARAM", "s=32k", 0);
    caml_startup(args);
    snprintf(copy_digest, sizeof copy_digest, "%s", String_val(*caml_named_value("jsd_copy_digest")));
    caml_release_runtime_system();   /* this thread runs no OCaml after */
    clock_gettime(CLOCK_MONOTONIC, &b);
    mynos_log("jsd: OCaml's runtime and Ariadne's core started in %ld ms\n",
              (long)((b.tv_sec - a.tv_sec) * 1000 + (b.tv_nsec - a.tv_nsec) / 1000000));
  }
#endif
  port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("jsd: cannot register (%d)\n", port);
    return 1;
  }
  mynos_log("jsd: QuickJS-ng %s, service %s\n", JS_GetVersion(), SERVICE);
  /* the front thread; each page's runtime has a thread of its own
     (agent: QuickJS takes its stack's top there) */
  {
    pthread_t t;
    pthread_attr_t at;
    int ok;
    pthread_attr_init(&at);
    pthread_attr_setstacksize(&at, 1024 * 1024);
    ok = pthread_create(&t, &at, serve, (void *)(long)port) == 0;
    pthread_attr_destroy(&at);
    if (ok) watch_owners(port);
  }
  serve((void *)(long)port);
  return 0;
}
