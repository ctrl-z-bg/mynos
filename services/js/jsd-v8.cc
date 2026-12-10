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
 * jsd on V8 (mynos-85zk.7; doc/decisions/jsd-v8.md): the JavaScript
 * service of jsd.c (registered as "js", protocol js/1, the same requests
 * and replies, the same JavaScript entries for Ariadne's prelude) with
 * V8 13.6 (ports/v8) in place of QuickJS-ng. jsd.c stays, QuickJS's, and
 * the only one on the i386.
 *
 * QuickJS's runtime is V8's isolate: a page and its same-origin frames'
 * realms share one (their objects pass between them), each a context of
 * its own. Each isolate has a thread (mynos-3a9g.89.3), so that pages'
 * scripts run side by side: the front thread receives the requests and
 * queues each to its isolate's thread, which serves them in order. [lk]
 * guards what they share: the contexts' table, the isolates, their queues,
 * the DOM's services; an isolate is touched by its own thread alone (but
 * for V8's calls made for other threads: TerminateExecution,
 * RequestInterrupt).
 * * V8's own helper threads: one, its collector's marking alone (no
 * compiler threads, no other collector's; mynos-6sl9, mynos-85zk.12). A
 * thread, the watchdog, ends a run past
 * its deadline (TerminateExecution), where QuickJS polled an interrupt
 * handler. A page's private fields are V8's private symbols, as
 * QuickJS's (V8's internal factory: the public API cannot give one to
 * JavaScript).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <pthread.h>
#include <sys/random.h>
#include <atomic>
#include <deque>
#include <memory>
#include <chrono>
#include <algorithm>
#include <string>
#include <vector>
#include <unordered_map>
extern "C" {
#include <mynos.h>
#include <mynos_wire.h>
}
#include "v8.h"
#include "libplatform/libplatform.h"
#include "unicode/udata.h"
/* ICU's data, English's and the root's (node's "small" ICU: linked beside
   an empty one, and given to ICU by the program: v8_start) */
extern "C" const char icusmdt78_dat[];
/* (a private symbol as a JavaScript value: V8's own %CreatePrivateSymbol's
   way, runtime-symbol.cc) */
#include "src/api/api-inl.h"
#include "src/execution/frames-inl.h"
#include "src/execution/isolate.h"
#include "src/heap/factory.h"
#include "src/heap/heap-inl.h"
#include "src/objects/objects-inl.h"

using v8::Local;
using v8::Value;

#define SERVICE  "js"
#define PROTOCOL "js/1"
#define MAXCTX 256                       /* contexts, all pages' */
#define MEMORY (512UL * 1024 * 1024)     /* an isolate's heap, at most */
#define BIG (16 * 1024 * 1024)           /* the service thread's stack */
#define RUN_MS 20000                     /* a run's script's time */
#define JOB_MS 5000                      /* its promise jobs' at least */
#define RUN_CAP_MS 60000                 /* a run's whole, its jobs too */
#define CONSOLE_MAX (256 * 1024)         /* what console keeps of a run */
#define SLOT 1                           /* a V8 context's embedder slot: its Context */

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

/* ---- isolates (QuickJS's runtimes) and contexts ---- */

/* (a key's and a value's bytes: at their offsets in the runtime's arena) */
struct dentry { unsigned int koff, klen, voff, vlen; bool used; };
#define DCACHE 2048

struct Context;

static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;
struct Lock {
  pthread_mutex_t * m;
  Lock(pthread_mutex_t * m = &lk) : m(m) { pthread_mutex_lock(m); }
  ~Lock() { pthread_mutex_unlock(m); }
};

/* a request for an isolate's thread; m NULL: its program has ended, all its
   contexts to free */
struct Job { int ch, caller; mynos_msg_t * m; };

struct Runtime {
  /* its thread's: (under lk) */
  std::deque<Job> jobs;
  pthread_cond_t cv;
  int dom_ch;                            /* its session with its DOM's service, -1: none */
  std::atomic<int> prof_asked;
  std::unordered_map<int, std::string> meta_urls;   /* inline modules' import.meta.url */
  v8::Isolate * iso;
  v8::ArrayBuffer::Allocator * alloc;
  std::atomic<long> deadline;            /* ms, while running (0: none) */
  std::atomic<int> terminated;           /* the watchdog ended the run */
  std::atomic<int> oom;                  /* the heap's limit ended it */
  Context * running;
  /* what a freed context's functions find in its place (a page keeps a
     removed frame's): this isolate, no page, no number */
  Context * gone;
  int users;
  struct dentry * dcache;                /* a run's reads of the page */
  int dcache_n;
  std::vector<char> darena;              /* their keys' and values' bytes (kept: no memory asked a read) */
  std::vector<unsigned short> dused;     /* the slots taken, to clear those alone */
  /* __private's names: one private symbol a name, the same in every
     context of the isolate */
  std::vector<std::pair<std::string, v8::Global<v8::Symbol>>> pnames;
  v8::Global<Value> token;               /* its contexts' security token */
  v8::Global<v8::ObjectTemplate> dda;    /* __htmlDDA's objects */
};

struct Context {
  int taken;                             /* its place in ctxs (under lk): made, or being made or freed */
  int used, id, owner;                   /* used: found by its number (under lk) */
  int doomed;                            /* its program has ended: to be freed */
  Runtime * rs;
  v8::Global<v8::Context> cx;
  std::string out;                       /* console's text in this run */
  char dom[64];
  int dom_svc;
  int audio, mse;
  /* a realm a script made (__realm): that script's context, until its owner
     speaks to this one for the first time. The owner is told its number by
     the script, once the realm is ready: a page closed meanwhile never tells
     it, and nobody would free it, nor the page's whole runtime with it
     (mynos-lqqb): it goes with its maker */
  int maker;
  bool wasm_blocked;                     /* by its page's Content Security Policy */
  /* promises rejected with no handler yet */
  std::vector<std::pair<v8::Global<v8::Promise>, v8::Global<Value>>> unhandled;
  /* its module map: each module once, by its URL */
  std::vector<std::pair<std::string, v8::Global<v8::Module>>> modules;
  void reset() {
    used = id = owner = 0; rs = nullptr; cx.Reset(); out.clear(); dom[0] = 0; dom_svc = -1;
    audio = mse = maker = doomed = 0; wasm_blocked = false;
    for (auto & u : unhandled) { u.first.Reset(); u.second.Reset(); }
    unhandled.clear();
    for (auto & m : modules) m.second.Reset();
    modules.clear();
  }
};

static Context ctxs[MAXCTX];
static int next_id = 1;
static std::unique_ptr<v8::Platform> platform;
static std::vector<Runtime *> agents;    /* every isolate with a thread (under lk) */
static thread_local Runtime * self;      /* this thread's */
static thread_local uintptr_t stack_floor;   /* this thread's stack limit, for scripts */
static thread_local uintptr_t stack_low;     /* its lowest address */

static Context * of(Local<v8::Context> cx)
{
  return static_cast<Context *>(cx->GetAlignedPointerFromEmbedderData(SLOT));
}
static Context * current(v8::Isolate * iso) { return of(iso->GetCurrentContext()); }

/* UTF-8 with lone surrogates (half a character: a page's strings may have
   them, and QuickJS's jsd passes them so): 3 bytes, 0xED then 0xA0 or more,
   which V8's reader takes for errors */
static bool has_surrogates(const char * s, size_t n)
{
  const char * e = s + n;
  while (s < e && (s = (const char *)memchr(s, 0xED, e - s)) != NULL) {
    if (e - s >= 3 && (unsigned char)s[1] >= 0xA0 && (unsigned char)s[1] <= 0xBF) return true;
    s++;
  }
  return false;
}
static Local<v8::String> str_surrogates(v8::Isolate * iso, const char * p, size_t n)
{
  const unsigned char * s = (const unsigned char *)p;
  std::vector<uint16_t> u;
  Local<v8::String> r;
  u.reserve(n);
  for (size_t i = 0; i < n; ) {
    unsigned int c = s[i], k = c < 0x80 ? 0 : c >= 0xC2 && c < 0xE0 ? 1 : c >= 0xE0 && c < 0xF0 ? 2 : c >= 0xF0 && c < 0xF5 ? 3 : 9, j;
    if (k == 9) { u.push_back(0xFFFD); i++; continue; }
    if (k) c &= 0x3F >> k;
    for (j = 1; j <= k && i + j < n && (s[i + j] & 0xC0) == 0x80; j++) c = c << 6 | (s[i + j] & 0x3F);
    if (j <= k) { u.push_back(0xFFFD); i += j; continue; }
    i += k + 1;
    if (c >= 0x110000 || (k == 2 && c < 0x800) || (k == 3 && c < 0x10000)) u.push_back(0xFFFD);
    else if (c >= 0x10000) { u.push_back((uint16_t)(0xD7C0 + (c >> 10))); u.push_back((uint16_t)(0xDC00 + (c & 0x3FF))); }
    else u.push_back((uint16_t)c);
  }
  return v8::String::NewFromTwoByte(iso, u.data(), v8::NewStringType::kNormal, (int)u.size()).ToLocal(&r) ? r : v8::String::Empty(iso);
}

/* a JavaScript string from bytes (UTF-8); ASCII, most of the DOM's answers,
   made as it is */
static Local<v8::String> str(v8::Isolate * iso, const char * s, int n = -1)
{
  Local<v8::String> r;
  size_t len = n < 0 ? strlen(s) : (size_t)n, i;
  for (i = 0; i < len && !((unsigned char)s[i] & 0x80); i++) ;
  if (i == len) {
    if (!v8::String::NewFromOneByte(iso, (const uint8_t *)s, v8::NewStringType::kNormal, (int)len).ToLocal(&r))
      r = v8::String::Empty(iso);
    return r;
  }
  if (has_surrogates(s, len)) return str_surrogates(iso, s, len);
  if (!v8::String::NewFromUtf8(iso, s, v8::NewStringType::kNormal, n).ToLocal(&r))
    r = v8::String::Empty(iso);
  return r;
}

/* a value's text (UTF-8), as String(v) */
static std::string text(v8::Isolate * iso, Local<Value> v)
{
  v8::String::Utf8Value u(iso, v, v8::String::NO_OPTIONS);     /* (lone surrogates kept) */
  return *u ? std::string(*u, u.length()) : std::string("?");
}

static void throw_error(v8::Isolate * iso, const char * m)
{
  iso->ThrowException(v8::Exception::Error(str(iso, m)));
}
static void throw_type(v8::Isolate * iso, const char * m)
{
  iso->ThrowException(v8::Exception::TypeError(str(iso, m)));
}

/* ---- a run's reads of the page (jsd.c's dcache, the same rules) ---- */
static const char * const reads[] = {
  "body", "documentElement", "head", "ownerDocument", "parent", "root", "children", "ends", "next", "prev",
  "computed", "box", "boxes", "viewport", "pageHeight", "offsetParent", "getAttr", "getAttrNS", "attrNames",
  "query", "queryAll", "closest", "matches", "byTag", "byClass", "byId", "shadowRootOf",
  "domVersion", "cssParseDecls", "cssParseValue", "cssParseSheet", "cssParseRule", "cssMediaList", NULL
};
static int is_read(const char * op, size_t n)
{
  for (int i = 0; reads[i]; i++) if (reads[i][0] == op[0] && strlen(reads[i]) == n && !memcmp(reads[i], op, n)) return 1;
  return 0;
}
static unsigned int dhash(const char * k, unsigned int n)
{
  unsigned int h = 2166136261u;
  for (unsigned int i = 0; i < n; i++) h = (h ^ (unsigned char)k[i]) * 16777619u;
  return h;
}
/* (each write clears it: its slots taken alone, not all 2048 looked at
   and two blocks of memory freed for each; its bytes in one arena, kept) */
#define DARENA (1u << 20)
static void dcache_clear(Runtime * rs)
{
  if (!rs->dcache || rs->dcache_n == 0) return;
  for (unsigned short i : rs->dused) rs->dcache[i].used = false;
  rs->dused.clear(); rs->darena.clear();
  rs->dcache_n = 0;
}
static struct dentry * dcache_find(Runtime * rs, const char * k, unsigned int n)
{
  unsigned int i, j;
  if (!rs->dcache) return NULL;
  for (j = 0, i = dhash(k, n) & (DCACHE - 1); j < DCACHE && rs->dcache[i].used; j++, i = (i + 1) & (DCACHE - 1))
    if (rs->dcache[i].klen == n && !memcmp(rs->darena.data() + rs->dcache[i].koff, k, n)) return &rs->dcache[i];
  return NULL;
}
static void dcache_add(Runtime * rs, const char * k, unsigned int n, const char * v, unsigned int vn)
{
  unsigned int i;
  if (!rs->dcache && !(rs->dcache = (struct dentry *)calloc(DCACHE, sizeof *rs->dcache))) return;
  if (rs->dcache_n >= DCACHE / 2 || rs->darena.size() + n + vn > DARENA) dcache_clear(rs);
  if ((size_t)n + vn > DARENA) return;
  if (rs->darena.capacity() == 0) rs->darena.reserve(64 << 10);
  unsigned int koff = (unsigned int)rs->darena.size();
  rs->darena.insert(rs->darena.end(), k, k + n);
  rs->darena.insert(rs->darena.end(), v, v + vn);
  for (i = dhash(k, n) & (DCACHE - 1); rs->dcache[i].used; i = (i + 1) & (DCACHE - 1)) ;
  rs->dcache[i] = { koff, n, koff + n, vn, true };
  rs->dused.push_back((unsigned short)i);
  rs->dcache_n++;
}
static thread_local long dom_calls, dom_lookups, dom_cached;   /* (the thread's run's) */
static thread_local long long dom_us, lookup_us;

/* ---- the DOM's services: a session each (jsd.c's), for each isolate: its
   thread's calls never overlap on it, and the isolates' run side by side ---- */
#define DOM_PROTOCOL "dom/1"
#define DOM_WAIT_MS 30000
#define MAXDOM 16
struct domsvc { char name[64]; int users, port; };     /* (under lk) */
static struct domsvc doms[MAXDOM];

static int dom_use(const char * name)
{
  int i, free_i = -1;
  Lock l;
  for (i = 0; i < MAXDOM; i++) {
    if (doms[i].users > 0 && strcmp(doms[i].name, name) == 0) { doms[i].users++; return i; }
    if (doms[i].users == 0 && free_i < 0) free_i = i;
  }
  if (free_i < 0) return -1;
  snprintf(doms[free_i].name, sizeof doms[free_i].name, "%s", name);
  doms[free_i].users = 1;
  doms[free_i].port = -1;
  return free_i;
}
static void dom_close(Runtime * rs)
{
  if (rs->dom_ch >= 0) { mynos_freeChannel(rs->dom_ch); rs->dom_ch = -1; }
}
static void dom_release(int i)
{
  if (i < 0 || i >= MAXDOM) return;
  Lock l;
  if (doms[i].users > 0 && --doms[i].users == 0) doms[i].name[0] = 0;
}
static int dom_connect(int svc)
{
  int ch = -1, port;
  char name[64];
  { Lock l; port = doms[svc].port; memcpy(name, doms[svc].name, sizeof name); }
  if (port >= 0) ch = mynos_connectToPort(port);
  if (ch < 0) {
    long long l0 = now_us();
    port = mynos_registryLookUp(name);
    lookup_us += now_us() - l0; dom_lookups++;
    if (port < 0 || (ch = mynos_connectToPort(port)) < 0) port = ch = -1;
    Lock l;
    if (doms[svc].users > 0 && strcmp(doms[svc].name, name) == 0) doms[svc].port = port;
  }
  return ch;
}
static int dom_exchange(Runtime * rs, int svc, const char * buf, unsigned int len, mynos_msg_t ** msg)
{
  int r;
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

static void out_add(Context * c, const char * s, size_t n)
{
  if (c->out.size() + n > CONSOLE_MAX) n = CONSOLE_MAX > c->out.size() ? CONSOLE_MAX - c->out.size() : 0;
  if (n) c->out.append(s, n);
}

/* console.log, .info, .debug (0), .warn (1), .error (2) */
static void console_print(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Context * c = current(iso);
  int kind = a.Data()->Int32Value(iso->GetCurrentContext()).FromMaybe(0);
  /* a realm's console: the running run's (its reply carries it) */
  if (c->rs && c->rs->running) c = c->rs->running;
  if (kind == 1) out_add(c, "warning: ", 9);
  if (kind == 2) out_add(c, "error: ", 7);
  for (int i = 0; i < a.Length(); i++) {
    v8::TryCatch tc(iso);
    if (i > 0) out_add(c, " ", 1);
    std::string s;
    Local<v8::String> sv;
    if (a[i]->ToString(iso->GetCurrentContext()).ToLocal(&sv)) s = text(iso, sv); else s = "?";
    out_add(c, s.data(), s.size());
  }
  out_add(c, "\n", 1);
}

/* the runs' time every 10 s, in the kernel's log while /disk/jsd-totals
   exists: waiting for the DOM, collecting, the rest (JavaScript and the
   engine). No sampling: the same few additions in both jsds (QuickJS's,
   V8's), to compare them (mynos-85zk.8) */
static void totals_add(long long run_us, long long d_us, long calls, long cached, long long gc_us)
{
  static long long t0, runs_us, doms_us, gcs_us;
  static long n, dn, cn;
  static pthread_mutex_t m = PTHREAD_MUTEX_INITIALIZER;
  Lock l(&m);                            /* (every isolate's runs together) */
  long long t = now_us();
  if (t0 == 0) t0 = t - run_us;
  runs_us += run_us; doms_us += d_us; gcs_us += gc_us; n++; dn += calls; cn += cached;
  if (t - t0 < 10000000LL) return;
  if (access("/disk/jsd-totals", F_OK) == 0)
    mynos_log("jsd totals: %lld ms passed, %ld runs %lld ms: DOM %lld ms (%ld calls, %ld remembered), collecting %lld ms, the rest %lld ms\n",
              (t - t0) / 1000, n, runs_us / 1000, doms_us / 1000, dn, cn, gcs_us / 1000, (runs_us - doms_us - gcs_us) / 1000);
  t0 = t; runs_us = doms_us = gcs_us = 0; n = dn = cn = 0;
}

/* ---- the profiler, while /disk/jsd-profile exists (jsd.c's, V8's way:
   its own needs signals). A thread asks for an interrupt each millisecond;
   V8 serves it at the next call or loop of the script: the time since the
   last one, less what the DOM's calls waited, to the function there (self)
   and to those on the stack (inclusive). Beside it, timed: scripts
   compiled whole, and jsd's own work in the DOM's calls (text made and
   read, arrays built). Every 10 s the most of each, in the kernel's log ---- */
static std::atomic<int> prof_on;
static thread_local long long prof_last, prof_dom;
static std::atomic<long long> conv_us, compile_us;
static pthread_mutex_t prof_lk = PTHREAD_MUTEX_INITIALIZER;   /* what follows: every isolate's together */
static long long prof_told, prelude_us, page_us;
static long prof_samples;
struct pfunc { long long self, incl; };
static std::unordered_map<std::string, pfunc> pfuncs;

static void prof_sample(v8::Isolate * iso, void *)
{
  long long t = now_us(), d = (t - prof_last) - (dom_us - prof_dom);
  prof_last = t; prof_dom = dom_us; self->prof_asked = 0;
  if (d <= 0) return;
  v8::HandleScope hs(iso);
  Local<v8::StackTrace> st = v8::StackTrace::CurrentStackTrace(iso, 24, v8::StackTrace::kDetailed);
  std::vector<std::string> seen;
  Lock l(&prof_lk);
  prof_samples++;
  for (int i = 0; i < st->GetFrameCount(); i++) {
    Local<v8::StackFrame> f = st->GetFrame(iso, i);
    Local<v8::String> fn = f->GetFunctionName(), sn = f->GetScriptName();
    std::string script = sn.IsEmpty() ? "?" : text(iso, sn), name = fn.IsEmpty() || !fn->Length() ? "(anonymous)" : text(iso, fn);
    bool prelude = script == "prelude.js" || script == "url.js" || script == "webaudio.js";
    if (i == 0) (prelude ? prelude_us : page_us) += d;
    size_t sl = script.rfind('/', script.size() > 1 ? script.size() - 2 : 0);
    if (sl != std::string::npos) script = script.substr(sl + 1, 40);
    /* (an anonymous function's line, or all of a file's are one) */
    std::string k = name + " " + script + (name == "(anonymous)" ? ":" + std::to_string(f->GetLineNumber()) : "");
    if (i == 0) pfuncs[k].self += d;
    bool again = false;
    for (auto & x : seen) if (x == k) again = true;
    if (!again) { pfuncs[k].incl += d; seen.push_back(k); }
  }
}

static void * prof_thread(void *)
{
  for (;;) {
    if (!prof_on) { mynos_sleep(500000); continue; }
    mynos_sleep(1000);
    Lock l;
    for (Runtime * rs : agents)
      if (rs->deadline > 0 && !rs->prof_asked.exchange(1)) rs->iso->RequestInterrupt(prof_sample, NULL);
  }
  return NULL;
}

static void prof_tick(void)
{
  Lock l(&prof_lk);
  long long t = now_us();
  if (t - prof_told < 10000000LL) return;
  prof_told = t;
  if (prof_on && prof_samples) {
    std::vector<std::pair<std::string, pfunc>> v(pfuncs.begin(), pfuncs.end());
    mynos_log("jsd profile: %ld samples: the prelude's functions %lld ms, the pages' %lld ms; timed: compiling whole scripts %lld ms, jsd's work in DOM calls %lld ms\n",
              prof_samples, prelude_us / 1000, page_us / 1000, compile_us.load() / 1000, conv_us.load() / 1000);
    for (int by = 0; by < 2; by++) {
      std::sort(v.begin(), v.end(), [by](auto & a, auto & b) { return by ? a.second.incl > b.second.incl : a.second.self > b.second.self; });
      for (size_t i = 0; i < v.size() && i < 22; i++)
        mynos_log("jsd profile: %s %lld ms: %s\n", by ? "inclusive" : "self", (by ? v[i].second.incl : v[i].second.self) / 1000, v[i].first.c_str());
    }
  }
  pfuncs.clear(); prof_samples = 0; conv_us = 0; compile_us = 0; prelude_us = page_us = 0;
  prof_on = access("/disk/jsd-profile", F_OK) == 0;
}

/* the collector's time (its callbacks before and after) */
static thread_local long long gc_total_us, gc_began;
/* (not now_us: a replay, services/js/replay, gives jsd's clock reads back
   in order, and collections do not come at the same points each time) */
static long long gc_now(void)
{
  return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
static void gc_before(v8::Isolate *, v8::GCType, v8::GCCallbackFlags) { gc_began = gc_now(); }
static void gc_after(v8::Isolate *, v8::GCType type, v8::GCCallbackFlags)
{
  long long us = gc_began ? gc_now() - gc_began : 0;
  gc_total_us += us;
  gc_began = 0;
  if (us >= 50000)
    mynos_log("jsd: a collection of %lld ms (%s)\n", us / 1000,
              type == v8::kGCTypeScavenge ? "young" : type == v8::kGCTypeMarkSweepCompact ? "full" : "other");
}

/* ---- the watchdog: a run past its deadline ended ---- */

static void * watchdog(void *)
{
  for (;;) {
    mynos_sleep(20000);
    Lock l;                              /* (an isolate leaves agents before it is freed) */
    for (Runtime * rs : agents) {
      long d = rs->deadline.load();
      if (d > 0 && now_ms() > d && !rs->terminated.load()) {
        rs->terminated = 1;
        rs->iso->TerminateExecution();
      }
    }
  }
  return NULL;
}

/* the heap near its limit: the run ended, a little room to unwind */
static size_t near_heap_limit(void * data, size_t current_limit, size_t)
{
  Runtime * rs = static_cast<Runtime *>(data);
  rs->oom = 1;
  rs->iso->TerminateExecution();
  return current_limit + 64 * 1024 * 1024;
}

/* ---- promises: rejections with no handler (the HTML Standard's "about to
   be notified rejected promises"), told after the run's jobs ---- */

static void rejection(v8::PromiseRejectMessage m)
{
  Local<v8::Promise> p = m.GetPromise();
  v8::Isolate * iso = v8::Isolate::GetCurrent();
  Local<v8::Context> cx;
  if (!p->GetCreationContext(iso).ToLocal(&cx)) cx = iso->GetCurrentContext();
  Context * c = of(cx);
  if (!c || c == c->rs->gone) return;
  if (m.GetEvent() == v8::kPromiseRejectWithNoHandler) {
    if (c->unhandled.size() < 32)
      c->unhandled.emplace_back(v8::Global<v8::Promise>(iso, p), v8::Global<Value>(iso, m.GetValue()));
    return;
  }
  if (m.GetEvent() == v8::kPromiseHandlerAddedAfterReject)
    for (size_t i = 0; i < c->unhandled.size(); i++)
      if (c->unhandled[i].first.Get(iso) == p) {
        c->unhandled[i].first.Reset(); c->unhandled[i].second.Reset();
        c->unhandled.erase(c->unhandled.begin() + i);
        return;
      }
}

/* ---- __private: private symbols ---- */

/* a name's symbol: an unlisted one (ports/v8/patches/unlisted-symbols.patch):
   looked up as any symbol is, on the prototypes and through a Proxy too,
   where the prelude keeps its fields and methods (V8's own private symbols
   are an object's own only), and in no list of keys nor copy of an object */
static Local<v8::Symbol> private_symbol(v8::Isolate * iso, Local<v8::String> name)
{
  Local<v8::Symbol> s = v8::Symbol::New(iso, name);
  v8::Utils::OpenDirectHandle(*s)->set_is_unlisted(true);
  return s;
}

/* the isolate's private symbol for [name], made if [make] (empty if not) */
static Local<v8::Symbol> pname(v8::Isolate * iso, Runtime * rs, const std::string & name, bool make)
{
  for (auto & p : rs->pnames)
    if (p.first == name) return p.second.Get(iso);
  if (!make) return Local<v8::Symbol>();
  Local<v8::Symbol> s = private_symbol(iso, str(iso, name.data(), (int)name.size()));
  rs->pnames.emplace_back(name, v8::Global<v8::Symbol>(iso, s));
  return s;
}

static void set_private(Local<v8::Context> cx, Runtime * rs, Local<v8::Object> o, const char * name, Local<Value> v)
{
  (void)o->Set(cx, pname(cx->GetIsolate(), rs, name, true), v);
}

static Local<Value> get_private(Local<v8::Context> cx, Runtime * rs, Local<v8::Object> o, const char * name)
{
  Local<v8::Symbol> s = pname(cx->GetIsolate(), rs, name, false);
  Local<Value> v;
  if (s.IsEmpty() || !o->Get(cx, s).ToLocal(&v)) return v8::Undefined(cx->GetIsolate());
  return v;
}

/* __private(name) */
static void private_name(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  if (a.Length() < 1) { throw_type(iso, "__private: a name"); return; }
  a.GetReturnValue().Set(pname(iso, current(iso)->rs, text(iso, a[0]), true));
}

/* __privateKeys(o): o's own properties keyed by __private's names */
static void private_keys(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Local<v8::Context> cx = iso->GetCurrentContext();
  Runtime * rs = current(iso)->rs;
  v8::LocalVector<Value> r(iso);
  if (a.Length() >= 1 && a[0]->IsObject()) {
    Local<v8::Object> o = a[0].As<v8::Object>();
    for (auto & p : rs->pnames) {
      Local<v8::Symbol> s = p.second.Get(iso);
      if (o->HasOwnProperty(cx, s).FromMaybe(false)) r.push_back(s);
    }
  }
  /* (arrays are made whole, here and below: Set calls a setter a page put
     on Object.prototype) */
  a.GetReturnValue().Set(v8::Array::New(iso, r.data(), r.size()));
}

/* ---- __htmlDDA(obj): an object with [[IsHTMLDDA]] (typeof "undefined",
   falsy, == null: the HTML Standard's document.all). V8 marks objects of
   a template, not one made: the answer is a new object of such a
   template that does what obj does (obj: the prelude's Proxy), its
   properties, its prototype, its call; the prelude keeps the answer ---- */

static Local<v8::Object> dda_target(const v8::PropertyCallbackInfo<Value> & info)
{
  return info.HolderV2()->GetInternalField(0).As<Value>().As<v8::Object>();
}
static v8::Intercepted dda_get(Local<v8::Name> k, const v8::PropertyCallbackInfo<Value> & info)
{
  Local<v8::Context> cx = info.GetIsolate()->GetCurrentContext();
  Local<Value> v;
  if (!dda_target(info)->Get(cx, k).ToLocal(&v)) return v8::Intercepted::kYes;
  info.GetReturnValue().Set(v);
  return v8::Intercepted::kYes;
}
static v8::Intercepted dda_iget(uint32_t i, const v8::PropertyCallbackInfo<Value> & info)
{
  Local<v8::Context> cx = info.GetIsolate()->GetCurrentContext();
  Local<Value> v;
  if (!dda_target(info)->Get(cx, i).ToLocal(&v)) return v8::Intercepted::kYes;
  info.GetReturnValue().Set(v);
  return v8::Intercepted::kYes;
}
static v8::Intercepted dda_query(Local<v8::Name> k, const v8::PropertyCallbackInfo<v8::Integer> & info)
{
  Local<v8::Context> cx = info.GetIsolate()->GetCurrentContext();
  Local<v8::Object> t = info.HolderV2()->GetInternalField(0).As<Value>().As<v8::Object>();
  if (t->Has(cx, k).FromMaybe(false)) { info.GetReturnValue().Set(v8::None); return v8::Intercepted::kYes; }
  return v8::Intercepted::kNo;
}
static v8::Intercepted dda_iquery(uint32_t i, const v8::PropertyCallbackInfo<v8::Integer> & info)
{
  Local<v8::Context> cx = info.GetIsolate()->GetCurrentContext();
  Local<v8::Object> t = info.HolderV2()->GetInternalField(0).As<Value>().As<v8::Object>();
  if (t->Has(cx, i).FromMaybe(false)) { info.GetReturnValue().Set(v8::None); return v8::Intercepted::kYes; }
  return v8::Intercepted::kNo;
}
static void dda_enum(const v8::PropertyCallbackInfo<v8::Array> & info)
{
  Local<v8::Context> cx = info.GetIsolate()->GetCurrentContext();
  Local<v8::Object> t = info.HolderV2()->GetInternalField(0).As<Value>().As<v8::Object>();
  Local<v8::Array> keys;
  if (t->GetOwnPropertyNames(cx).ToLocal(&keys)) info.GetReturnValue().Set(keys);
}
static void dda_call(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Local<v8::Context> cx = iso->GetCurrentContext();
  Local<v8::Object> t = a.This()->GetInternalField(0).As<Value>().As<v8::Object>();
  std::vector<Local<Value>> args;
  for (int i = 0; i < a.Length(); i++) args.push_back(a[i]);
  Local<Value> r;
  if (t->CallAsFunction(cx, a.This(), (int)args.size(), args.data()).ToLocal(&r)) a.GetReturnValue().Set(r);
}
static void html_dda(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Local<v8::Context> cx = iso->GetCurrentContext();
  Runtime * rs = current(iso)->rs;
  if (a.Length() < 1 || !a[0]->IsObject()) { throw_type(iso, "__htmlDDA: an object"); return; }
  if (rs->dda.IsEmpty()) {
    Local<v8::ObjectTemplate> t = v8::ObjectTemplate::New(iso);
    t->SetInternalFieldCount(1);
    t->MarkAsUndetectable();
    t->SetCallAsFunctionHandler(dda_call);
    t->SetHandler(v8::NamedPropertyHandlerConfiguration(dda_get, nullptr, dda_query, nullptr, dda_enum));
    t->SetHandler(v8::IndexedPropertyHandlerConfiguration(dda_iget, nullptr, dda_iquery, nullptr, dda_enum));
    rs->dda.Reset(iso, t);
  }
  Local<v8::Object> o;
  if (!rs->dda.Get(iso)->NewInstance(cx).ToLocal(&o)) return;
  o->SetInternalField(0, a[0]);
  /* (a Proxy's prototype: its target's) */
  {
    Local<Value> t = a[0];
    while (t->IsProxy()) t = t.As<v8::Proxy>()->GetTarget();
    if (t->IsObject()) (void)o->SetPrototypeV2(cx, t.As<v8::Object>()->GetPrototypeV2());
  }
  a.GetReturnValue().Set(o);
}

/* __microtaskCheckpoint(): the jobs queued, run now */
static void microtask_checkpoint(const v8::FunctionCallbackInfo<Value> & a)
{
  a.GetIsolate()->PerformMicrotaskCheckpoint();
}

/* what QuickJS-ng gives every context and V8 leaves to its embedder:
   performance (now(), in ms since the context was made; timeOrigin) and
   queueMicrotask; the prelude uses them as it starts, then puts its own in
   their place */
static void performance_now(const v8::FunctionCallbackInfo<Value> & a)
{
  double t0 = a.Data()->NumberValue(a.GetIsolate()->GetCurrentContext()).FromMaybe(0);
  a.GetReturnValue().Set(((double)now_us() - t0) / 1000.0);
}
static void queue_microtask(const v8::FunctionCallbackInfo<Value> & a)
{
  if (a.Length() < 1 || !a[0]->IsFunction()) { throw_type(a.GetIsolate(), "queueMicrotask: a function"); return; }
  a.GetIsolate()->EnqueueMicrotask(a[0].As<v8::Function>());
}

/* __random(n): n random bytes (at most 65536), as an ArrayBuffer */
static void random_bytes(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  int32_t n = a.Length() > 0 ? a[0]->Int32Value(iso->GetCurrentContext()).FromMaybe(-1) : -1;
  if (n < 0 || n > 65536) { iso->ThrowException(v8::Exception::RangeError(str(iso, "__random: 0 to 65536 bytes"))); return; }
  Local<v8::ArrayBuffer> b = v8::ArrayBuffer::New(iso, (size_t)n);
  unsigned char * p = (unsigned char *)b->Data();
  size_t got = 0;
  while (got < (size_t)n) {
    ssize_t r = getrandom(p + got, (size_t)n - got, 0);
    if (r <= 0) { throw_error(iso, "__random: no randomness from the kernel"); return; }
    got += (size_t)r;
  }
  a.GetReturnValue().Set(b);
}

/* __latin1Bytes(s): a string of code units 0-255 as a Uint8Array;
   undefined for any other string */
static void latin1_bytes(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  if (a.Length() < 1 || !a[0]->IsString()) return;
  Local<v8::String> s = a[0].As<v8::String>();
  if (!s->ContainsOnlyOneByte()) return;
  int n = s->Length();
  Local<v8::ArrayBuffer> b = v8::ArrayBuffer::New(iso, (size_t)n);
  s->WriteOneByteV2(iso, 0, (uint32_t)n, (uint8_t *)b->Data());
  a.GetReturnValue().Set(v8::Uint8Array::New(b, 0, (size_t)n));
}

/* ---- __audio, __mse: Web Audio's and MSE's objects at mediad (jsd.c's) ---- */

#define AUDIO_WAIT_MS 120000
static std::atomic<int> media_port(-1);

void webcrypto_v8(const v8::FunctionCallbackInfo<Value> & a);

/* bytes of an ArrayBuffer or a view: false if neither */
static bool bytes_of(Local<Value> v, const uint8_t ** p, size_t * n)
{
  if (v->IsArrayBuffer()) {
    Local<v8::ArrayBuffer> b = v.As<v8::ArrayBuffer>();
    *p = (const uint8_t *)b->Data(); *n = b->ByteLength();
    return true;
  }
  if (v->IsArrayBufferView()) {
    Local<v8::ArrayBufferView> w = v.As<v8::ArrayBufferView>();
    *p = (const uint8_t *)w->Buffer()->Data() + w->ByteOffset(); *n = w->ByteLength();
    return true;
  }
  return false;
}

static void objects_call(const v8::FunctionCallbackInfo<Value> & a, const char * protocol)
{
  v8::Isolate * iso = a.GetIsolate();
  Local<v8::Context> cx = iso->GetCurrentContext();
  Context * c = current(iso);
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg = NULL;
  int ch = -1, failed;
  if (c == c->rs->gone) { throw_error(iso, "jsd: a context that is gone"); return; }
  if (a.Length() < 3 || !a[1]->IsObject() || !a[2]->IsObject()) { throw_type(iso, "__audio: op, numbers, blobs"); return; }
  Local<v8::Object> nums = a[1].As<v8::Object>(), blobs = a[2].As<v8::Object>();
  uint32_t nn = nums->Get(cx, str(iso, "length")).ToLocalChecked()->Uint32Value(cx).FromMaybe(0);
  uint32_t nb = blobs->Get(cx, str(iso, "length")).ToLocalChecked()->Uint32Value(cx).FromMaybe(0);
  std::string op = text(iso, a[0]);
  wire_writer_init(&w);
  wire_put_cstring(&w, protocol);
  wire_put_int(&w, 0);
  wire_put_cstring(&w, op.c_str());
  wire_put_int(&w, c->id);
  if (protocol[0] == 'w') c->audio = 1; else c->mse = 1;
  wire_put_int(&w, nn);
  for (uint32_t i = 0; i < nn; i++) {
    Local<Value> v;
    double d = 0;
    if (!nums->Get(cx, i).ToLocal(&v) || !v->NumberValue(cx).To(&d)) { wire_writer_free(&w); return; }
    wire_put_float(&w, d);
  }
  wire_put_int(&w, nb);
  for (uint32_t i = 0; i < nb; i++) {
    Local<Value> v;
    const uint8_t * p = NULL;
    size_t n = 0;
    if (!blobs->Get(cx, i).ToLocal(&v)) { wire_writer_free(&w); return; }
    if (!bytes_of(v, &p, &n)) { wire_writer_free(&w); throw_type(iso, "__audio: an ArrayBuffer or a view"); return; }
    wire_put_string(&w, p, (unsigned int)n);
  }
  if (w.error) { wire_writer_free(&w); throw_error(iso, "__audio: out of memory"); return; }
  long t0 = now_ms();
  if (media_port >= 0) ch = mynos_connectToPort(media_port);
  if (ch < 0) {
    media_port = mynos_registryLookUp("media");
    if (media_port < 0 || (ch = mynos_connectToPort(media_port)) < 0) {
      media_port = -1;
      wire_writer_free(&w);
      throw_error(iso, "no media service");
      return;
    }
  }
  failed = mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &msg, 0, AUDIO_WAIT_MS) < 0;
  mynos_freeChannel(ch);
  wire_writer_free(&w);
  if (c->rs && c->rs->deadline > 0) c->rs->deadline += now_ms() - t0;
  if (failed) { throw_error(iso, "the media service did not answer"); return; }
  wire_reader_init(&r, msg->start, msg->size);
  if (wire_get_int(&r) != 0) {
    unsigned int n;
    const char * m = wire_get_string(&r, &n);
    std::string e = r.error ? std::string("the media service failed") : std::string(m, n);
    mynos_freeMsg(&msg);
    throw_error(iso, e.c_str());
    return;
  }
  v8::LocalVector<Value> rn(iso), rb(iso);
  nn = (uint32_t)wire_get_int(&r);
  for (uint32_t i = 0; i < nn && !r.error; i++) rn.push_back(v8::Number::New(iso, wire_get_float(&r)));
  nb = (uint32_t)wire_get_int(&r);
  for (uint32_t i = 0; i < nb && !r.error; i++) {
    unsigned int n;
    const char * b = wire_get_string(&r, &n);
    if (r.error) break;
    Local<v8::ArrayBuffer> ab = v8::ArrayBuffer::New(iso, n);
    memcpy(ab->Data(), b, n);
    rb.push_back(ab);
  }
  mynos_freeMsg(&msg);
  Local<Value> res[2] = { v8::Array::New(iso, rn.data(), rn.size()), v8::Array::New(iso, rb.data(), rb.size()) };
  a.GetReturnValue().Set(v8::Array::New(iso, res, 2));
}
static void audio_call(const v8::FunctionCallbackInfo<Value> & a) { objects_call(a, "webaudio/1"); }
static void mse_call(const v8::FunctionCallbackInfo<Value> & a) { objects_call(a, "mse/1"); }

/* ---- __dom(op, ...args): the DOM's operation at the browser's service ---- */

static void dom_reply(v8::Isolate * iso, const v8::FunctionCallbackInfo<Value> & a, const char * bytes,
                      unsigned int size, mynos_msg_t * msg)
{
  wire_reader r;
  wire_reader_init(&r, bytes, size);
  if (wire_get_int(&r) != 0) {
    unsigned int n;
    const char * m = wire_get_string(&r, &n);
    std::string e = r.error ? std::string("the DOM's service failed") : std::string(m, n);
    if (msg) mynos_freeMsg(&msg);
    throw_error(iso, e.c_str());
    return;
  }
  long long count = wire_get_int(&r);
  /* (most replies have a few strings: no memory asked for them) */
  Local<Value> few[8];
  v8::LocalVector<Value> many(iso);
  size_t got = 0;
  if (count > 8 && count < 1000000) many.reserve((size_t)count);
  for (long long k = 0; k < count && !r.error; k++) {
    unsigned int n;
    const char * s = wire_get_string(&r, &n);
    if (r.error) break;
    if (count <= 8) few[got] = str(iso, s, (int)n);
    else many.push_back(str(iso, s, (int)n));
    got++;
  }
  if (msg) mynos_freeMsg(&msg);
  a.GetReturnValue().Set(v8::Array::New(iso, count <= 8 ? few : many.data(), got));
}

/* a thread's request, written (kept from call to call: no memory asked
   for one; each argument's UTF-8 written in it from the string itself,
   not copied twice on the way: jsd's part of a call was 13 us on a Pi's
   processor, 6 of them the request's; mynos-skr1) */
static thread_local std::vector<char> rq;
static inline void rq_int(unsigned long long v)     /* (wire_put_int's, of v >= 0) */
{
  unsigned long long z = v << 1;
  while (z >= 0x80) { rq.push_back((char)((z & 0x7F) | 0x80)); z >>= 7; }
  rq.push_back((char)z);
}
static inline void rq_bytes(const char * s, size_t n) { rq_int(n); rq.insert(rq.end(), s, s + n); }
/* (as Utf8Value's: lone surrogates kept, 3 bytes) */
static inline size_t rq_string(v8::Isolate * iso, Local<v8::String> s)
{
  size_t n = s->Utf8LengthV2(iso);
  rq_int(n);
  size_t at = rq.size();
  rq.resize(at + n);
  if (n) s->WriteUtf8V2(iso, rq.data() + at, n);
  return n;
}

static void dom_call_(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Context * c = current(iso);
  mynos_msg_t * msg;
  if (c->dom[0] == 0) { iso->ThrowException(v8::Exception::ReferenceError(str(iso, "no DOM in this context"))); return; }
  if (a.Length() < 1) { throw_type(iso, "__dom: no operation"); return; }
  /* (the arguments' strings first: a ToString may run the page's code,
     which may call the DOM, and the request is the thread's) */
  Local<v8::String> few[8];
  v8::LocalVector<v8::String> many(iso);
  int argc = a.Length();
  Local<v8::Context> cx = iso->GetCurrentContext();
  if (argc > 8) many.resize(argc);
  Local<v8::String> * strs = argc > 8 ? many.data() : few;
  for (int i = 0; i < argc; i++) {
    if (a[i]->IsString()) strs[i] = a[i].As<v8::String>();
    else if (!a[i]->ToString(cx).ToLocal(&strs[i])) return;
  }
  if (rq.capacity() == 0) rq.reserve(4096);
  rq.clear();
  rq_bytes(DOM_PROTOCOL, sizeof DOM_PROTOCOL - 1);
  rq_int(0);
  size_t op_at = 0, op_len = 0;
  for (int i = 0; i < argc; i++) {
    if (i == 1) rq_int(argc - 1);
    size_t n = rq_string(iso, strs[i]);
    if (i == 0) { op_len = n; op_at = rq.size() - n; }
  }
  if (argc == 1) rq_int(0);
  int read = op_len > 0 && is_read(rq.data() + op_at, op_len);
  if (!read) dcache_clear(c->rs);
  else {
    struct dentry * e = dcache_find(c->rs, rq.data(), (unsigned int)rq.size());
    if (e) { dom_cached++; dom_reply(iso, a, c->rs->darena.data() + e->voff, e->vlen, NULL); return; }
  }
  if (c->dom_svc < 0) { throw_error(iso, "the DOM's service is not there"); return; }
  long long u0 = now_us();
  switch (dom_exchange(c->rs, c->dom_svc, rq.data(), (unsigned int)rq.size(), &msg)) {
  case 0: break;
  case -1: throw_error(iso, "the DOM's service is not there"); return;
  default: throw_error(iso, "the DOM's service did not answer"); return;
  }
  long long du = now_us() - u0;
  /* (the watchdog's deadline moved by the wait, in ms: the rest kept) */
  static thread_local long long wait_rest;
  if (c->rs->deadline > 0) { wait_rest += du; c->rs->deadline += wait_rest / 1000; wait_rest %= 1000; }
  dom_calls++; dom_us += du;
  /* the page gone (a navigation unloaded it): its run ends at once; a
     read answered: remembered until the next write */
  {
    wire_reader q;
    wire_reader_init(&q, msg->start, msg->size);
    if (wire_get_int(&q) != 0) {
      unsigned int n;
      const char * m = wire_get_string(&q, &n);
      if (!q.error && n == 12 && memcmp(m, "no such page", 12) == 0 && c->rs->deadline > 0) {
        c->rs->terminated = 1;
        iso->TerminateExecution();
      }
    } else if (read && !q.error)
      dcache_add(c->rs, rq.data(), (unsigned int)rq.size(), (const char *)msg->start, msg->size);
  }
  dom_reply(iso, a, (const char *)msg->start, msg->size, msg);
}

static void dom_call(const v8::FunctionCallbackInfo<Value> & a)
{
  if (!prof_on) { dom_call_(a); return; }
  long long t = now_us(), w = dom_us;
  dom_call_(a);
  conv_us += (now_us() - t) - (dom_us - w);
}

/* ---- classic scripts, through a cache of V8's code (jscache.c's: by the
   source's hashes and length, in jsd's memory, the least recently used
   dropped first) ---- */

#define CACHE_MAX (96u * 1024 * 1024)
#define CACHE_MIN 4096
struct centry { uint64_t h1, h2; size_t len; std::shared_ptr<std::vector<uint8_t>> code; };
/* (every isolate's: under cache_lk; an entry's bytes live while a thread
   compiles from them) */
static pthread_mutex_t cache_lk = PTHREAD_MUTEX_INITIALIZER;
static std::vector<centry> ccache;       /* most recently used last */
static size_t ccache_total;

static void chash(const char * s, size_t n, uint64_t * a, uint64_t * b)
{
  uint64_t h = 1469598103934665603ULL, g = 0x9E3779B97F4A7C15ULL;
  for (size_t i = 0; i < n; i++) {
    h = (h ^ (uint8_t)s[i]) * 1099511628211ULL;
    g = (g ^ (uint8_t)s[i]) * 0xff51afd7ed558ccdULL; g ^= g >> 29;
  }
  *a = h; *b = g;
}

/* a classic script compiled and run in the current context (name: its
   URL, for stacks): its value, empty on an exception */
static v8::MaybeLocal<Value> run_script(v8::Isolate * iso, Local<v8::String> code, Local<Value> name)
{
  Local<v8::Context> cx = iso->GetCurrentContext();
  v8::ScriptOrigin origin(name);
  long long c0 = now_us();
  int len = code->Utf8LengthV2(iso);
  if (len < CACHE_MIN) {
    v8::ScriptCompiler::Source src(code, origin);
    Local<v8::Script> s;
    if (!v8::ScriptCompiler::Compile(cx, &src).ToLocal(&s)) return v8::MaybeLocal<Value>();
    compile_us += now_us() - c0;
    return s->Run(cx);
  }
  std::string bytes = text(iso, code);
  uint64_t h1, h2;
  chash(bytes.data(), bytes.size(), &h1, &h2);
  std::shared_ptr<std::vector<uint8_t>> kept;
  {
    Lock l(&cache_lk);
    for (size_t i = 0; i < ccache.size(); i++) {
      if (ccache[i].h1 != h1 || ccache[i].h2 != h2 || ccache[i].len != bytes.size()) continue;
      centry hit = ccache[i];
      ccache.erase(ccache.begin() + i);
      ccache.push_back(hit);
      kept = hit.code;
      break;
    }
  }
  if (kept) {
    auto * cd = new v8::ScriptCompiler::CachedData(kept->data(), (int)kept->size());
    v8::ScriptCompiler::Source src(code, origin, cd);
    Local<v8::Script> s;
    if (!v8::ScriptCompiler::Compile(cx, &src, v8::ScriptCompiler::kConsumeCodeCache).ToLocal(&s))
      return v8::MaybeLocal<Value>();
    compile_us += now_us() - c0;
    return s->Run(cx);
  }
  v8::ScriptCompiler::Source src(code, origin);
  Local<v8::Script> s;
  if (!v8::ScriptCompiler::Compile(cx, &src).ToLocal(&s)) return v8::MaybeLocal<Value>();
  compile_us += now_us() - c0;
  v8::MaybeLocal<Value> r = s->Run(cx);
  c0 = now_us();
  /* (its code after the run: what ran compiled too, lazily) */
  v8::ScriptCompiler::CachedData * cd = v8::ScriptCompiler::CreateCodeCache(s->GetUnboundScript());
  if (cd && cd->length > 0 && (size_t)cd->length < CACHE_MAX / 2) {
    centry e = { h1, h2, bytes.size(), std::make_shared<std::vector<uint8_t>>(cd->data, cd->data + cd->length) };
    Lock l(&cache_lk);
    bool there = false;                  /* (another thread ran the same script meanwhile) */
    for (auto & x : ccache) if (x.h1 == h1 && x.h2 == h2 && x.len == e.len) there = true;
    if (!there) {
      ccache.push_back(e);
      ccache_total += e.code->size();
      while (ccache_total > CACHE_MAX && ccache.size() > 1) {
        ccache_total -= ccache.front().code->size();
        ccache.erase(ccache.begin());
      }
    }
  }
  delete cd;
  compile_us += now_us() - c0;        /* (its code kept) */
  return r;
}

/* __evalScript(code, name) */
static void eval_script(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Local<v8::String> code;
  if (a.Length() < 1 || !a[0]->ToString(iso->GetCurrentContext()).ToLocal(&code)) {
    if (a.Length() < 1) throw_type(iso, "__evalScript: code, name");
    return;
  }
  Local<Value> name = a.Length() > 1 ? a[1] : Local<Value>(str(iso, "<script>"));
  Local<Value> r;
  if (run_script(iso, code, name).ToLocal(&r)) a.GetReturnValue().Set(r);
}

/* ---- module scripts (the HTML Standard's): specifiers resolved and
   modules fetched by the prelude (__resolveModule, __fetchModule),
   import.meta made by it (__importMeta); each module once a context ---- */

/* the context's entry [fn] (its global's property of the private name
   fn), called */
static v8::MaybeLocal<Value> call_global(Local<v8::Context> cx, const char * fn, int argc, Local<Value> * argv)
{
  v8::Isolate * iso = cx->GetIsolate();
  Local<v8::Object> g = cx->Global();
  Local<Value> f = get_private(cx, of(cx)->rs, g, fn);
  if (!f->IsFunction()) {
    std::string m = std::string(fn) + " is not defined";
    iso->ThrowException(v8::Exception::ReferenceError(str(iso, m.c_str())));
    return v8::MaybeLocal<Value>();
  }
  return f.As<v8::Function>()->Call(cx, g, argc, argv);
}

static std::string module_url(Context * c, v8::Isolate * iso, Local<v8::Module> m)
{
  for (auto & e : c->modules) if (e.second.Get(iso) == m) return e.first;
  return std::string();
}

/* a module's code compiled, its name its URL; [meta]: import.meta.url
   (an inline module's is its document's) */
static v8::MaybeLocal<v8::Module> compile_module(Local<v8::Context> cx, Local<v8::String> code,
                                                 const std::string & name)
{
  v8::Isolate * iso = cx->GetIsolate();
  Context * c = of(cx);
  v8::ScriptOrigin origin(str(iso, name.data(), (int)name.size()), 0, 0, false, -1, Local<Value>(),
                          false, false, true);
  v8::ScriptCompiler::Source src(code, origin);
  Local<v8::Module> m;
  if (!v8::ScriptCompiler::CompileModule(iso, &src).ToLocal(&m)) return v8::MaybeLocal<v8::Module>();
  c->modules.emplace_back(name, v8::Global<v8::Module>(iso, m));
  return m;
}

/* a module by its URL: from the map, or fetched and compiled */
static v8::MaybeLocal<v8::Module> load_module(Local<v8::Context> cx, const std::string & url)
{
  v8::Isolate * iso = cx->GetIsolate();
  Context * c = of(cx);
  for (auto & e : c->modules) if (e.first == url) return e.second.Get(iso);
  Local<Value> a = str(iso, url.data(), (int)url.size()), code;
  Local<v8::String> s;
  if (!call_global(cx, "__fetchModule", 1, &a).ToLocal(&code) || !code->ToString(cx).ToLocal(&s))
    return v8::MaybeLocal<v8::Module>();
  return compile_module(cx, s, url);
}

/* a specifier, from the referrer's URL, resolved (the prelude's import
   maps and URL parser) */
static bool resolve_url(Local<v8::Context> cx, Local<v8::String> spec, const std::string & base, std::string * url)
{
  v8::Isolate * iso = cx->GetIsolate();
  Local<Value> a[2] = { spec, str(iso, base.data(), (int)base.size()) }, r;
  if (!call_global(cx, "__resolveModule", 2, a).ToLocal(&r)) return false;
  *url = text(iso, r);
  return true;
}

static v8::MaybeLocal<v8::Module> resolve_module(Local<v8::Context> cx, Local<v8::String> spec,
                                                 Local<v8::FixedArray>, Local<v8::Module> referrer)
{
  std::string url;
  if (!resolve_url(cx, spec, module_url(of(cx), cx->GetIsolate(), referrer), &url))
    return v8::MaybeLocal<v8::Module>();
  return load_module(cx, url);
}

/* a module linked and run: its evaluation's promise */
static v8::MaybeLocal<Value> evaluate_module(Local<v8::Context> cx, Local<v8::Module> m)
{
  if (m->GetStatus() < v8::Module::kInstantiated && !m->InstantiateModule(cx, resolve_module).FromMaybe(false))
    return v8::MaybeLocal<Value>();
  return m->Evaluate(cx);
}

/* import.meta: the prelude's __importMeta(meta, url) fills it */
static void import_meta(Local<v8::Context> cx, Local<v8::Module> m, Local<v8::Object> meta)
{
  v8::Isolate * iso = cx->GetIsolate();
  std::string url = module_url(of(cx), iso, m);
  auto it = self->meta_urls.find(m->GetIdentityHash());
  if (it != self->meta_urls.end()) url = it->second;
  Local<Value> a[2] = { meta, str(iso, url.data(), (int)url.size()) };
  v8::TryCatch tc(iso);
  (void)call_global(cx, "__importMeta", 2, a);
}

/* import(): the module loaded, linked, run; a promise of its namespace */
static v8::MaybeLocal<v8::Promise> import_dynamic(Local<v8::Context> cx, Local<v8::Data>, Local<Value> resource,
                                                  Local<v8::String> spec, Local<v8::FixedArray>)
{
  v8::Isolate * iso = cx->GetIsolate();
  Local<v8::Promise::Resolver> res;
  if (!v8::Promise::Resolver::New(cx).ToLocal(&res)) return v8::MaybeLocal<v8::Promise>();
  v8::TryCatch tc(iso);
  std::string url;
  Local<v8::Module> m;
  Local<Value> done;
  if (resolve_url(cx, spec, text(iso, resource), &url) && load_module(cx, url).ToLocal(&m) &&
      evaluate_module(cx, m).ToLocal(&done)) {
    if (done->IsPromise()) {
      /* (its namespace once its evaluation settles; its rejection as it is) */
      Local<v8::Function> ns;
      Local<v8::Promise> chained;
      if (v8::Function::New(cx, [](const v8::FunctionCallbackInfo<Value> & i) { i.GetReturnValue().Set(i.Data()); },
                            m->GetModuleNamespace()).ToLocal(&ns) &&
          done.As<v8::Promise>()->Then(cx, ns).ToLocal(&chained))
        (void)res->Resolve(cx, chained);
    } else (void)res->Resolve(cx, m->GetModuleNamespace());
  } else if (tc.HasCaught() && !tc.HasTerminated()) {
    (void)res->Reject(cx, tc.Exception());
  }
  return res->GetPromise();
}

/* __runModule(code, name, url): a module script run: its evaluation's
   promise */
static void run_module(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Local<v8::Context> cx = iso->GetCurrentContext();
  Local<v8::String> code;
  if (a.Length() < 3) { throw_type(iso, "__runModule: code, name, url"); return; }
  if (!a[0]->ToString(cx).ToLocal(&code)) return;
  std::string name = text(iso, a[1]);
  Local<v8::Module> m;
  if (!compile_module(cx, code, name).ToLocal(&m)) return;
  self->meta_urls[m->GetIdentityHash()] = text(iso, a[2]);
  Local<Value> r;
  if (evaluate_module(cx, m).ToLocal(&r)) a.GetReturnValue().Set(r);
}

/* ---- realms ---- */

static int new_context(int owner, const char * dom, unsigned int dom_len, Context * share);

/* this thread's isolate's contexts (only this thread makes or frees them) */
static std::vector<Context *> mine(void)
{
  std::vector<Context *> v;
  Lock l;
  for (int i = 0; i < MAXCTX; i++) if (ctxs[i].used && ctxs[i].rs == self) v.push_back(&ctxs[i]);
  return v;
}

/* __realmGlobal(id): the global of context [id], a realm of this isolate */
static void realm_global(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Context * me = current(iso);
  int id = a.Length() > 0 ? a[0]->Int32Value(iso->GetCurrentContext()).FromMaybe(-1) : -1;
  if (me->rs != self) return;
  for (Context * c : mine())
    if (c->id == id) { a.GetReturnValue().Set(c->cx.Get(iso)->Global()); return; }
}

/* __callerCtx(n): the context of the [n]th JavaScript function up the
   stack (0: the one that calls this; the engine's own functions not
   counted), -1 if there is none: JS_GetCallerRealm's, for the HTML
   Standard's incumbent (postMessage's source and origin). V8's own
   GetIncumbentContext is the innermost function's, always the prelude's:
   of two frames of one origin, one agent, the second's messages came from
   the first (CryptPad's secure frame, never answered, asked for ever,
   mynos-85zk.11) */
static void caller_ctx(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  i::Isolate * isolate = reinterpret_cast<i::Isolate *>(iso);
  int n = a.Length() > 0 ? a[0]->Int32Value(iso->GetCurrentContext()).FromMaybe(1) : 1;
  a.GetReturnValue().Set(-1);
  for (i::JavaScriptStackFrameIterator it(isolate); !it.done(); it.Advance()) {
    /* (a frame of optimized code: the functions inlined in it, the
       outermost first) */
    i::FrameSummaries f = it.frame()->Summarize();
    for (size_t k = f.frames.size(); k-- > 0; ) {
      if (!f.frames[k].IsJavaScript()) continue;
      i::Handle<i::JSFunction> fun = f.frames[k].AsJavaScript().function();
      if (!fun->shared()->IsUserJavaScript() || n-- > 0) continue;
      i::Handle<i::NativeContext> nc(fun->native_context(), isolate);
      Context * c = of(v8::Utils::ToLocal(nc));
      if (c) a.GetReturnValue().Set(c->id);
      return;
    }
  }
}

/* __realm(): a new context in this isolate: its global (with __ctxId) */
static void wasm_block(const v8::FunctionCallbackInfo<Value> & a)
{
  Local<v8::Context> cx = a.GetIsolate()->GetCurrentContext();
  of(cx)->wasm_blocked = true;
  cx->SetErrorMessageForWasmCodeGeneration(str(a.GetIsolate(),
    "Refused to compile a WebAssembly module: neither 'wasm-unsafe-eval' nor 'unsafe-eval' is an allowed source of script in the Content Security Policy"));
}

static void new_realm(const v8::FunctionCallbackInfo<Value> & a)
{
  v8::Isolate * iso = a.GetIsolate();
  Context * parent = current(iso);
  if (parent == parent->rs->gone) { throw_error(iso, "jsd: a context that is gone"); return; }
  int i = new_context(parent->owner, parent->dom, (unsigned int)strlen(parent->dom), parent);
  if (i < 0) { throw_error(iso, "jsd: no more contexts"); return; }
  ctxs[i].maker = current(iso)->id;
  a.GetReturnValue().Set(ctxs[i].cx.Get(iso)->Global());
}

/* ---- contexts ---- */

static void fn(Local<v8::Context> cx, Local<v8::Object> o, const char * name, v8::FunctionCallback f,
               Runtime * rs, bool priv, int data = 0)
{
  v8::Isolate * iso = cx->GetIsolate();
  Local<v8::Function> func = v8::Function::New(cx, f, v8::Integer::New(iso, data)).ToLocalChecked();
  func->SetName(str(iso, name));
  if (priv) set_private(cx, rs, o, name, func);
  else (void)o->Set(cx, str(iso, name), func);
}

/* WebAssembly refused to a page by its Content Security Policy
   (script-src without 'wasm-unsafe-eval' nor 'unsafe-eval'): the prelude,
   which reads the policy, says so with __wasmBlock(); V8 then throws a
   CompileError wherever a module would be compiled */
static bool wasm_allowed(Local<v8::Context> cx, Local<v8::String>) { return !of(cx)->wasm_blocked; }

/* the isolate of this thread (its Runtime made by the front thread) */
static bool make_isolate(Runtime * rs)
{
  v8::Isolate::CreateParams p;
  rs->alloc = v8::ArrayBuffer::Allocator::NewDefaultAllocator();
  p.array_buffer_allocator = rs->alloc;
  p.constraints.ConfigureDefaultsFromHeapSize(0, MEMORY);
  /* how far the heap grows before the first full collection: V8's own
     choice is small, and a heavy page was collected whole again and again
     as it was used (mynos-85zk.12: a quarter of the collecting less with
     256 MB, and hardly a long pause). An eighth of the free memory, from
     64 to 256 MB; while the page is idle V8 gives the memory back
     (tasks_run) */
  {
    mynos_stats_t st;
    mynos_stats(&st);
    size_t n = (size_t)st.freeppages * 4096 / 8;
    p.constraints.set_initial_old_generation_size_in_bytes(std::clamp(n, (size_t)64 << 20, (size_t)256 << 20));
  }
  rs->iso = v8::Isolate::New(p);
  if (!rs->iso) { delete rs->alloc; rs->alloc = NULL; return false; }
  rs->gone = new Context(); rs->gone->reset(); rs->gone->rs = rs; rs->gone->id = -1;
  rs->deadline = 0; rs->terminated = 0; rs->oom = 0;
  rs->running = NULL; rs->users = 0; rs->dcache = NULL; rs->dcache_n = 0;
  v8::Isolate * iso = rs->iso;
  v8::Isolate::Scope is(iso);
  v8::HandleScope hs(iso);
  if (stack_floor) iso->SetStackLimit(stack_floor);
  iso->SetMicrotasksPolicy(v8::MicrotasksPolicy::kExplicit);
  iso->SetPromiseRejectCallback(rejection);
  iso->SetHostImportModuleDynamicallyCallback(import_dynamic);
  iso->SetHostInitializeImportMetaObjectCallback(import_meta);
  iso->SetAllowWasmCodeGenerationCallback(wasm_allowed);
  iso->AddNearHeapLimitCallback(near_heap_limit, rs);
  iso->AddGCPrologueCallback(gc_before);
  iso->AddGCEpilogueCallback(gc_after);
  return true;
}

static void free_isolate(Runtime * rs)
{
  for (auto & p : rs->pnames) p.second.Reset();
  rs->pnames.clear();
  rs->token.Reset();
  rs->dda.Reset();
  rs->gone->reset();
  delete rs->gone;
  dcache_clear(rs);
  free(rs->dcache);
  /* (its queue of tasks too: another isolate may come at its address) */
  v8::platform::NotifyIsolateShutdown(platform.get(), rs->iso);
  rs->iso->Dispose();
  rs->iso = NULL;
  delete rs->alloc;
  dom_close(rs);
}

/* a context: an isolate of its own, or [share]'s (a realm of the same
   page: its objects pass between them, as a same-origin frame's) */
static int new_context(int owner, const char * dom, unsigned int dom_len, Context * share)
{
  int i;
  if (!self->iso && !make_isolate(self)) return -1;
  {
    Lock l;
    for (i = 0; i < MAXCTX && ctxs[i].taken; i++) ;
    if (i == MAXCTX) return -1;          /* (an isolate with no context: its thread ends) */
    ctxs[i].reset();
    ctxs[i].taken = 1;
    ctxs[i].rs = self;
  }
  Context * c = &ctxs[i];
  Runtime * rs = self;
  (void)share;
  v8::Isolate * iso = rs->iso;
  v8::Isolate::Scope is(iso);
  v8::HandleScope hs(iso);
  Local<v8::Context> cx = v8::Context::New(iso);
  if (cx.IsEmpty()) { Lock l; c->rs = NULL; c->taken = 0; return -1; }
  v8::Context::Scope cs(cx);
  cx->SetAlignedPointerInEmbedderData(SLOT, c);
  /* (one token for the isolate's contexts: made with its first, an
     object needs a context) */
  if (rs->token.IsEmpty()) rs->token.Reset(iso, v8::Object::New(iso));
  cx->SetSecurityToken(rs->token.Get(iso));
  c->cx.Reset(iso, cx);
  rs->users++;
  Local<v8::Object> g = cx->Global();
  Local<v8::Object> console = v8::Object::New(iso);
  fn(cx, console, "log", console_print, rs, false, 0);
  fn(cx, console, "info", console_print, rs, false, 0);
  fn(cx, console, "debug", console_print, rs, false, 0);
  fn(cx, console, "warn", console_print, rs, false, 1);
  fn(cx, console, "error", console_print, rs, false, 2);
  (void)g->Set(cx, str(iso, "console"), console);
  {
    struct timespec w;
    Local<v8::Object> perf = v8::Object::New(iso);
    Local<v8::Function> now = v8::Function::New(cx, performance_now, v8::Number::New(iso, (double)now_us())).ToLocalChecked();
    clock_gettime(CLOCK_REALTIME, &w);
    now->SetName(str(iso, "now"));
    (void)perf->Set(cx, str(iso, "now"), now);
    (void)perf->Set(cx, str(iso, "timeOrigin"), v8::Number::New(iso, w.tv_sec * 1000.0 + w.tv_nsec / 1e6));
    (void)g->DefineOwnProperty(cx, str(iso, "performance"), perf, v8::DontEnum);
    fn(cx, g, "queueMicrotask", queue_microtask, rs, false);
  }
  fn(cx, g, "__random", random_bytes, rs, true);
  fn(cx, g, "__crypto", webcrypto_v8, rs, true);      /* (v8/webcrypto-v8.cc) */
  fn(cx, g, "__latin1Bytes", latin1_bytes, rs, true);
  fn(cx, g, "__private", private_name, rs, false);
  fn(cx, g, "__privateKeys", private_keys, rs, false);
  fn(cx, g, "__htmlDDA", html_dda, rs, true);
  fn(cx, g, "__audio", audio_call, rs, true);
  fn(cx, g, "__mse", mse_call, rs, true);
  fn(cx, g, "__evalScript", eval_script, rs, true);
  fn(cx, g, "__microtaskCheckpoint", microtask_checkpoint, rs, true);
  if (dom_len > 0 && dom_len < sizeof c->dom) {
    memcpy(c->dom, dom, dom_len);
    c->dom[dom_len] = 0;
    fn(cx, g, "__dom", dom_call, rs, true);
    fn(cx, g, "__realm", new_realm, rs, true);
    fn(cx, g, "__wasmBlock", wasm_block, rs, true);
    fn(cx, g, "__realmGlobal", realm_global, rs, true);
    fn(cx, g, "__callerCtx", caller_ctx, rs, true);
    fn(cx, g, "__runModule", run_module, rs, true);
  }
  c->dom_svc = c->dom[0] ? dom_use(c->dom) : -1;
  {
    Lock l;
    c->id = next_id++;
    c->owner = owner;
    c->used = 1;
  }
  set_private(cx, rs, g, "__ctxId", v8::Integer::New(iso, c->id));
  return i;
}

static void audio_forget(int id, const char * protocol)
{
  wire_writer w;
  mynos_msg_t * msg = NULL;
  int ch = media_port >= 0 ? mynos_connectToPort(media_port) : -1;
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

/* (by its isolate's thread, which frees the isolate with its last one) */
static void free_context(Context * c)
{
  Runtime * rs = c->rs;
  int id = c->id;
  { Lock l; c->used = 0; }               /* (no request finds it any more) */
  if (rs->running == c) rs->running = NULL;
  if (c->dom[0]) dom_release(c->dom_svc);
  if (c->audio) audio_forget(id, "webaudio/1");
  if (c->mse) audio_forget(id, "mse/1");
  {
    v8::Isolate::Scope is(rs->iso);
    v8::HandleScope hs(rs->iso);
    if (!c->cx.IsEmpty()) c->cx.Get(rs->iso)->SetAlignedPointerInEmbedderData(SLOT, rs->gone);
    Lock l;
    c->reset();
    c->taken = 0;
  }
  rs->users--;
  for (bool again = true; again; ) {     /* (one freed may have freed others) */
    again = false;
    for (Context * k : mine()) if (k->maker == id) { free_context(k); again = true; break; }
  }
}

/* context [id], the caller's, of this thread's isolate */
static Context * owned(int ch, int id, int caller)
{
  for (Context * c : mine())
    if (c->id == id) {
      if (c->owner != caller) { reply_error(ch, "not your context"); return NULL; }
      c->maker = 0;
      return c;
    }
  reply_error(ch, "no such context");
  return NULL;
}

/* a value as text: a string as it is, else JSON if it has a form there,
   else String(value) */
static void put_value(wire_writer * w, Local<v8::Context> cx, Local<Value> v)
{
  v8::Isolate * iso = cx->GetIsolate();
  v8::TryCatch tc(iso);
  Local<v8::String> j;
  if (v->IsObject() && !v->IsFunction() && v8::JSON::Stringify(cx, v).ToLocal(&j)) {
    std::string s = text(iso, j);
    if (s != "undefined") { wire_put_string(w, s.data(), (unsigned int)s.size()); return; }
  }
  Local<v8::String> s;
  if (v->ToString(cx).ToLocal(&s)) {
    std::string t = text(iso, s);
    wire_put_string(w, t.data(), (unsigned int)t.size());
  } else wire_put_cstring(w, "?");
}

/* an exception: its text, and its stack if it has one (V8's stack begins
   with the text: QuickJS's did not, and Ariadne shows both) */
static void put_exception(wire_writer * w, Local<v8::Context> cx, Local<Value> e)
{
  v8::Isolate * iso = cx->GetIsolate();
  v8::TryCatch tc(iso);
  std::string s = text(iso, e), st;
  Local<Value> stack;
  if (e->IsObject() && e.As<v8::Object>()->Get(cx, str(iso, "stack")).ToLocal(&stack) && stack->IsString()) {
    st = text(iso, stack);
    /* (V8's first line is the message: the frames only) */
    size_t nl = st.find('\n');
    st = nl == std::string::npos ? std::string() : st.substr(nl + 1);
  }
  std::string b = s + (st.empty() ? "" : "\n") + st;
  wire_put_string(w, b.data(), (unsigned int)b.size());
}

/* (as jsd.c's: [force], the sweep request's, at once) */
static void owner_checks(int force)      /* (the front thread) */
{
  static long last = 0;
  std::vector<int> owners;
  if (!force && now_ms() - last < 1000) return;
  last = now_ms();
  {
    Lock l;
    for (int i = 0; i < MAXCTX; i++)
      if (ctxs[i].used && !ctxs[i].doomed && std::find(owners.begin(), owners.end(), ctxs[i].owner) == owners.end())
        owners.push_back(ctxs[i].owner);
  }
  for (int owner : owners) {
    int info = mynos_processInfo(owner), n = 0;
    if (info >= 0 && (info & MYNOS_PROC_ALIVE)) continue;
    Lock l;
    for (int i = 0; i < MAXCTX; i++) {
      if (!ctxs[i].used || ctxs[i].doomed || ctxs[i].owner != owner) continue;
      ctxs[i].doomed = 1; n++;
      ctxs[i].rs->jobs.push_back({ -1, owner, NULL });
      pthread_cond_signal(&ctxs[i].rs->cv);
    }
    mynos_log("jsd: program %d ended: its %d contexts freed\n", owner, n);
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
    "JavaScript (jsd, in C++: V8): contexts of their own, code run in them, console; "
    "for Ariadne and any program.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

/* the context's entry [entry] called with the arguments the array
   literal [args] makes */
static v8::MaybeLocal<Value> call_entry(Local<v8::Context> cx, Context * c, const char * entry,
                                        Local<v8::String> args, const char * fname)
{
  v8::Isolate * iso = cx->GetIsolate();
  Local<v8::Object> g = cx->Global();
  Local<Value> f = get_private(cx, c->rs, g, entry), a;
  if (!f->IsFunction()) {
    std::string m = std::string(entry) + " is not defined";
    iso->ThrowException(v8::Exception::ReferenceError(str(iso, m.c_str())));
    return v8::MaybeLocal<Value>();
  }
  v8::ScriptOrigin origin(str(iso, fname));
  v8::ScriptCompiler::Source src(args, origin);
  Local<v8::Script> s;
  if (!v8::ScriptCompiler::Compile(cx, &src).ToLocal(&s) || !s->Run(cx).ToLocal(&a))
    return v8::MaybeLocal<Value>();
  if (!a->IsArray() || a.As<v8::Array>()->Length() > 16) {
    std::string m = std::string("jsd: call ") + entry + ": its arguments, an array of 16 at most";
    throw_type(iso, m.c_str());
    return v8::MaybeLocal<Value>();
  }
  Local<v8::Array> arr = a.As<v8::Array>();
  Local<Value> argv[16];
  uint32_t n = arr->Length();
  for (uint32_t i = 0; i < n; i++) if (!arr->Get(cx, i).ToLocal(&argv[i])) return v8::MaybeLocal<Value>();
  return f.As<v8::Function>()->Call(cx, g, (int)n, argv);
}

/* V8's own tasks (its platform's foreground queue: V8 posts them, and
   runs none by itself). The steps of a full collection's marking are tasks,
   each posting the next: left there, the marking went on only as the page
   allocated, and ended in one long pause in the middle of a run
   (mynos-85zk.12). Each isolate's thread runs its own here, while it has no
   request waiting (looked at between two of them).
   A task may also run a page's code, a FinalizationRegistry's callbacks:
   only in a run of that page's (registries_clean), where its calls to the
   DOM are answered and the watchdog looks on. */

static bool registries_dirty(v8::Isolate * iso)
{
  return reinterpret_cast<v8::internal::Isolate *>(iso)->heap()->HasDirtyJSFinalizationRegistries();
}

static bool tasks_run(void)              /* whether there was one */
{
  bool some = false;
  v8::Isolate::Scope is(self->iso);
  v8::HandleScope hs(self->iso);
  for (;;) {
    { Lock l; if (!self->jobs.empty()) return true; }
    if (registries_dirty(self->iso) || !v8::platform::PumpMessageLoop(platform.get(), self->iso)) return some;
    some = true;
  }
}

/* at the end of a run, its microtasks done: the callbacks of the registries
   whose objects were collected, each task's then its microtasks (HTML) */
static void registry_error(Local<v8::Message>, Local<Value> error)
{
  v8::Isolate * iso = v8::Isolate::GetCurrent();
  Local<v8::Context> cx = iso->GetCurrentContext();
  Local<Value> hook = get_private(cx, current(iso)->rs, cx->Global(), "__reportError");
  v8::TryCatch tc(iso);
  if (hook->IsFunction()) (void)hook.As<v8::Function>()->Call(cx, cx->Global(), 1, &error);
}

static void registries_clean(v8::Isolate * iso)
{
  if (!registries_dirty(iso)) return;
  iso->AddMessageListener(registry_error);
  for (int n = 0; n < 1000 && registries_dirty(iso) && !iso->IsExecutionTerminating(); n++) {
    if (!v8::platform::PumpMessageLoop(platform.get(), iso)) break;
    iso->PerformMicrotaskCheckpoint();
  }
  iso->RemoveMessageListeners(registry_error);
}

/* a run: [code] evaluated, or the context's entry called; its jobs, its
   rejections; its result and console replied */
static void run_request(int ch, Context * c, const char * code, unsigned int clen, const char * entry,
                        const char * name, unsigned int nlen)
{
  Runtime * rs = c->rs;
  v8::Isolate * iso = rs->iso;
  v8::Isolate::Scope is(iso);
  v8::HandleScope hs(iso);
  Local<v8::Context> cx = c->cx.Get(iso);
  v8::Context::Scope cs(cx);
  char fname[128];
  if (nlen >= sizeof fname) nlen = sizeof fname - 1;
  memcpy(fname, name, nlen);
  fname[nlen] = 0;
  c->out.clear();
  long long run0 = now_us(), gc0 = gc_total_us;
  dom_calls = dom_lookups = dom_cached = 0; dom_us = lookup_us = 0;
  dcache_clear(rs);
  prof_tick();
  prof_last = run0; prof_dom = 0;
  rs->terminated = 0; rs->oom = 0;
  rs->running = c;
  rs->deadline = now_ms() + RUN_MS;
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  {
    v8::TryCatch tc(iso);
    Local<v8::String> src = str(iso, code, (int)clen);
    Local<Value> v;
    bool ok = entry ? call_entry(cx, c, entry, src, nlen ? fname : "<call>").ToLocal(&v)
                    : run_script(iso, src, str(iso, nlen ? fname : "<eval>")).ToLocal(&v);
    /* then the jobs it queued (a run as a whole bounded) */
    if (!tc.HasTerminated()) {
      long t = now_ms(), cap = run0 / 1000 + RUN_CAP_MS, d = rs->deadline;
      if (d > 0 && d < t + JOB_MS) rs->deadline = t + JOB_MS < cap ? t + JOB_MS : cap;
      v8::TryCatch jobs(iso);
      iso->PerformMicrotaskCheckpoint();
      /* then the rejections no handler took, in this isolate's realms:
         __unhandledRejection(promise, reason) (the browser's event), else
         the console */
      if (!jobs.HasTerminated()) {
        bool told = false;
        for (Context * r : mine()) {
          if (r->unhandled.empty()) continue;
          auto list = std::move(r->unhandled);
          r->unhandled.clear();
          Local<v8::Context> rcx = r->cx.Get(iso);
          v8::Context::Scope rcs(rcx);
          Local<Value> hook = get_private(rcx, rs, rcx->Global(), "__unhandledRejection");
          for (auto & u : list) {
            Local<Value> args[2] = { u.first.Get(iso), u.second.Get(iso) };
            if (hook->IsFunction()) {
              v8::TryCatch htc(iso);
              (void)hook.As<v8::Function>()->Call(rcx, rcx->Global(), 2, args);
            } else {
              std::string m = text(iso, args[1]);
              out_add(r, "error: Uncaught (in promise) ", 29);
              out_add(r, m.data(), m.size());
              out_add(r, "\n", 1);
            }
            u.first.Reset(); u.second.Reset();
            told = true;
          }
        }
        if (told) iso->PerformMicrotaskCheckpoint();
        registries_clean(iso);
      }
    }
    rs->deadline = 0;
    rs->running = NULL;
    if (tc.HasTerminated() || rs->terminated || rs->oom) {
      iso->CancelTerminateExecution();
      wire_put_bool(&w, 0);
      wire_put_cstring(&w, rs->oom ? "InternalError: out of memory" : "InternalError: interrupted");
    } else if (!ok) {
      wire_put_bool(&w, 0);
      put_exception(&w, cx, tc.HasCaught() ? tc.Exception() : Local<Value>(v8::Undefined(iso)));
    } else {
      wire_put_bool(&w, 1);
      put_value(&w, cx, v);
    }
  }
  {
    long long run = now_us() - run0;
    totals_add(run, dom_us, dom_calls, dom_cached, gc_total_us - gc0);
    if (run > 1000000) {
      mynos_log("jsd: a run of %lld ms (%s): %ld DOM calls, %lld ms waiting for them (%ld lookups, %lld ms); %ld reads remembered\n",
                run / 1000, fname, dom_calls, dom_us / 1000, dom_lookups, lookup_us / 1000, dom_cached);
      /* (measuring: V8's runtime call statistics of the run, with
         --runtime-call-stats in /disk/jsd-v8.flags, printed while
         /disk/jsd-v8.stats exists) */
      if (access("/disk/jsd-v8.stats", F_OK) == 0) iso->DumpAndResetStats();
    }
  }
  wire_put_string(&w, c->out.data(), (unsigned int)c->out.size());
  send_reply(ch, &w);
}

/* V8 started: at the first request, not at jsd's own start (/disk, where
   the measuring flags are, is not mounted that early) */
static void v8_start(void)
{
  static int started;
  if (started) return;
  started = 1;
  /* V8 with one helper thread, for marking alone: the collector marks the
     heap beside the page's runs (a long run's allocations filled the heap
     before marking was done, and the rest was marked in one pause: 100-250
     ms on Bluesky; none of 50 ms with the helper, mynos-85zk.12). V8's
     other helpers stay off (mynos-6sl9: they cost more than they give on
     MyNOS's processors for now); (NB: --no-parallel-marking would turn
     concurrent marking off too.) (measuring: more of V8's flags, one line,
     from /disk/jsd-v8.flags: its tiers, its statistics; --single-threaded:
     no helper at all, as before) */
  char line[512] = "";
  {
    FILE * f = fopen("/disk/jsd-v8.flags", "r");
    if (f) {
      if (!fgets(line, sizeof line, f)) line[0] = 0;
      line[strcspn(line, "\n")] = 0;
      fclose(f);
    }
  }
  bool marker = strstr(line, "--single-threaded") == NULL;
  if (marker)
    v8::V8::SetFlagsFromString("--no-concurrent-sparkplug --wasm-num-compilation-tasks=0 --no-wasm-async-compilation --no-wasm-tier-up "
                               "--no-concurrent-recompilation --no-concurrent-builtin-generation --no-lazy-compile-dispatcher "
                               "--no-parallel-compile-tasks-for-eager-toplevel --no-parallel-compile-tasks-for-lazy "
                               "--no-maglev-deopt-data-on-background --no-maglev-build-code-on-background "
                               "--no-concurrent-sweeping --no-parallel-compaction --no-parallel-pointer-update "
                               "--no-parallel-weak-ref-clearing --no-parallel-scavenge --no-concurrent-array-buffer-sweeping "
                               "--no-cppheap-concurrent-marking");
  else
    v8::V8::SetFlagsFromString("--single-threaded");
  if (line[0]) {
    v8::V8::SetFlagsFromString(line);
    mynos_log("jsd: V8's flags from /disk/jsd-v8.flags: %s\n", line);
  }
  {
    UErrorCode e = U_ZERO_ERROR;
    udata_setCommonData(icusmdt78_dat, &e);
    if (U_FAILURE(e)) mynos_log("jsd: ICU's data refused: %s\n", u_errorName(e));
  }
  platform = marker ? v8::platform::NewDefaultPlatform(1) : v8::platform::NewSingleThreadedDefaultPlatform();
  v8::V8::InitializePlatform(platform.get());
  v8::V8::Initialize();
}

#define END() if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return; }

/* a request served by its isolate's thread (the front one read its head) */
static void handle(int ch, int caller, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  Context * c;
  wire_reader_init(&r, msg, len);
  wire_get_string(&r, &n);
  switch (wire_get_int(&r)) {
  case 0: {                                        /* create */
    unsigned int dlen;
    const char * dom = wire_get_string(&r, &dlen);
    int i;
    END();
    if ((i = new_context(caller, dom, dlen, NULL)) < 0) { reply_error(ch, "jsd: no more contexts"); return; }
    wire_writer w;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, ctxs[i].id);
    send_reply(ch, &w);
    break;
  }
  case 1: {                                        /* eval */
    int cid = (int)wire_get_int(&r);
    unsigned int clen, nlen;
    const char * code = wire_get_string(&r, &clen);
    const char * name = wire_get_string(&r, &nlen);
    END();
    if (!(c = owned(ch, cid, caller))) return;
    run_request(ch, c, code, clen, NULL, name, nlen);
    break;
  }
  case 4: {                                        /* call */
    int cid = (int)wire_get_int(&r);
    unsigned int elen, alen;
    const char * e = wire_get_string(&r, &elen);
    const char * args = wire_get_string(&r, &alen);
    char entry[64];
    END();
    if (!(c = owned(ch, cid, caller))) return;
    if (elen >= sizeof entry) { reply_error(ch, "jsd: call: an entry's name too long"); return; }
    memcpy(entry, e, elen);
    entry[elen] = 0;
    run_request(ch, c, args, alen, entry, entry, elen);
    break;
  }
  case 3: {                                        /* realm */
    int cid = (int)wire_get_int(&r), i;
    END();
    if (!(c = owned(ch, cid, caller))) return;
    if ((i = new_context(caller, c->dom, (unsigned int)strlen(c->dom), c)) < 0) { reply_error(ch, "jsd: no more contexts"); return; }
    wire_writer w;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, ctxs[i].id);
    send_reply(ch, &w);
    break;
  }
  case 2: {                                        /* destroy */
    int cid = (int)wire_get_int(&r);
    END();
    if (!(c = owned(ch, cid, caller))) return;
    free_context(c);
    reply_unit(ch);
    break;
  }
  default:
    reply_error(ch, "unknown request");
  }
}

/* the pages of this thread's stack well below where it is now: given
   back (zeros if touched again), at most once a second */
/* (madvise's, not <sys/mman.h>: its MAP_TYPE is one of V8's instance
   types) */
extern "C" int madvise(void * addr, size_t len, int advice);
#define JSD_MADV_DONTNEED 4

static void stack_trim(void)
{
  static thread_local long last;
  char here;
  uintptr_t lo = (stack_low + 4095) & ~(uintptr_t)4095, hi = ((uintptr_t)&here - 256 * 1024) & ~(uintptr_t)4095;
  if (!stack_low || hi <= lo || now_ms() - last < 1000) return;
  last = now_ms();
  madvise((void *)lo, hi - lo, JSD_MADV_DONTNEED);
}

/* an isolate's thread: its requests in order; V8's tasks while there is
   none; its end with its last context */
static void * agent(void * arg)
{
  int idle = 0;
  self = (Runtime *)arg;
  /* (JavaScript's recursion: all of this stack but a megabyte) */
  {
    pthread_attr_t at;
    void * base;
    size_t size;
    if (pthread_getattr_np(pthread_self(), &at) == 0 && pthread_attr_getstack(&at, &base, &size) == 0 && size > 4 * 1024 * 1024)
      { stack_floor = (uintptr_t)base + 1024 * 1024; stack_low = (uintptr_t)base; }
  }
  for (;;) {
    Job j = { -1, 0, NULL };
    bool got = false;
    pthread_mutex_lock(&lk);
    if (!self->jobs.empty()) { j = self->jobs.front(); self->jobs.pop_front(); got = true; }
    else if (self->users == 0) {         /* (nobody finds it any more) */
      agents.erase(std::find(agents.begin(), agents.end(), self));
      pthread_mutex_unlock(&lk);
      break;
    }
    pthread_mutex_unlock(&lk);
    if (got) {
      idle = 0;
      if (j.m) {
        handle(j.ch, j.caller, (const char *)j.m->start, j.m->size);
        mynos_freeMsg(&j.m);
      } else
        for (bool again = true; again; ) {       /* its program has ended */
          again = false;
          for (Context * c : mine()) if (c->doomed) { free_context(c); again = true; break; }
        }
      continue;
    }
    if (tasks_run()) { idle = 0; continue; }
    /* nothing to do: the stack's pages a deep run touched given back (a
       big script's compile: megabytes, each isolate's thread its own);
       then V8 may have put off a task (giving an idle page's memory back):
       looked for each second, for half a minute */
    if (idle == 0) stack_trim();
    pthread_mutex_lock(&lk);
    if (self->jobs.empty()) {
      if (idle++ < 30) {
        struct timespec t;
        clock_gettime(CLOCK_REALTIME, &t);
        t.tv_sec++;
        pthread_cond_timedwait(&self->cv, &lk, &t);
      } else pthread_cond_wait(&self->cv, &lk);
    }
    pthread_mutex_unlock(&lk);
  }
  if (self->iso) free_isolate(self);
  pthread_cond_destroy(&self->cv);
  delete self;
  return NULL;
}

/* a new page's isolate and its thread, with its first request (create).
   (pthreads, not mynos_threadCreate's on a stack of ours (jsd.c's): V8
   keeps its state in thread-local storage, each thread's own, and its
   collector scans the stack up to where pthread_getattr_np says it starts
   (with the other, past its end: jsd killed)) */
static bool new_agent(Job j)
{
  Runtime * rs = new Runtime();
  pthread_attr_t at;
  pthread_t t;
  bool ok;
  rs->iso = NULL; rs->alloc = NULL; rs->gone = NULL;
  rs->deadline = 0; rs->terminated = 0; rs->oom = 0; rs->prof_asked = 0;
  rs->running = NULL; rs->users = 0; rs->dcache = NULL; rs->dcache_n = 0; rs->dom_ch = -1;
  pthread_cond_init(&rs->cv, NULL);
  rs->jobs.push_back(j);
  { Lock l; agents.push_back(rs); }
  pthread_attr_init(&at);
  pthread_attr_setdetachstate(&at, PTHREAD_CREATE_DETACHED);
  ok = pthread_attr_setstacksize(&at, BIG) == 0 && pthread_create(&t, &at, agent, rs) == 0;
  pthread_attr_destroy(&at);
  if (ok) return true;
  { Lock l; agents.erase(std::find(agents.begin(), agents.end(), rs)); }
  delete rs;
  return false;
}

/* the front thread: a request's head read; given to its context's isolate,
   or answered here. Whether the message was taken */
static bool route(int ch, int caller, mynos_msg_t * m)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  long long what;
  wire_reader_init(&r, (const char *)m->start, m->size);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    describe(ch);
    return false;
  }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: jsd speaks " PROTOCOL);
    return false;
  }
  what = wire_get_int(&r);
  if (r.error) { reply_error(ch, "malformed request"); return false; }
  if (what == 0) {                                 /* create */
    v8_start();
    if (new_agent({ ch, caller, m })) return true;
    reply_error(ch, "jsd: no more contexts");
    return false;
  }
  if (what >= 1 && what <= 4) {                    /* a context's */
    long long cid = wire_get_int(&r);
    if (!r.error) {
      Lock l;
      for (int i = 0; i < MAXCTX; i++)
        if (ctxs[i].used && ctxs[i].id == cid) {
          ctxs[i].rs->jobs.push_back({ ch, caller, m });
          pthread_cond_signal(&ctxs[i].rs->cv);
          return true;
        }
    }
    reply_error(ch, r.error ? "malformed request" : "no such context");
    return false;
  }
  if (what != 5 && what != 6) { reply_error(ch, "unknown request"); return false; }
  if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return false; }
  owner_checks(1);
  if (what == 5) reply_unit(ch);                   /* sweep */
  else {                                           /* contexts */
    int open = 0;
    { Lock l; for (int i = 0; i < MAXCTX; i++) if (ctxs[i].used && !ctxs[i].doomed) open++; }
    wire_writer w;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, open);
    send_reply(ch, &w);
  }
  return false;
}

static void * serve(void * arg)
{
  int port = (int)(long)arg;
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
   not the program): the service asked to sweep (the contexts are its
   thread's; only read here) */
static void watch_owners(int port)
{
  for (;;) {
    int i, gone = 0;
    mynos_sleep(1000UL * 1000);
    for (i = 0; i < MAXCTX && !gone; i++) {
      int info, owner = 0;
      { Lock l; if (ctxs[i].used && !ctxs[i].doomed) owner = ctxs[i].owner; }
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

int main(int argc, char ** argv)
{
  int port;
  for (int i = 0; i < MAXCTX; i++) { ctxs[i].reset(); ctxs[i].taken = 0; }
  port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("jsd: cannot register (%d)\n", port);
    return 1;
  }
  mynos_log("jsd: V8 %s, service %s\n", v8::V8::GetVersion(), SERVICE);
  {
    pthread_t t;
    pthread_create(&t, NULL, watchdog, NULL);
    pthread_create(&t, NULL, prof_thread, NULL);
    if (pthread_create(&t, NULL, serve, (void *)(long)port) == 0)
      watch_owners(port);
  }
  serve((void *)(long)port);
  return 0;
}
