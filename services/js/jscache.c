/* jsd's compiled-script cache: a classic script's QuickJS bytecode, kept
   in jsd's memory (a service: it outlives pages and Ariadne's runs) by
   its source (two 64-bit hashes and its length: content-addressed, so a
   changed script never meets stale bytecode), at most CACHE_MAX bytes,
   the least recently used dropped first. A script met again is read
   (JS_ReadObject), not parsed and compiled: a big SPA's bundle (YouTube's
   9.7 MB) on a reload, another page of its site. Every page's thread's
   (jsd.c): under [lk]; an entry read meanwhile (refs) is freed by its last
   reader. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "quickjs.h"
#include "jscache.h"

#define CACHE_MAX (96u * 1024 * 1024)    /* the bytecode kept, in all */
#define CACHE_MIN 4096                   /* a script smaller: compiled each time */

struct entry {
  uint64_t h1, h2;
  size_t len;                            /* the source's */
  uint8_t * code;                        /* its bytecode */
  size_t size;
  struct entry * prev, * next;           /* most recently used first */
  int refs;                              /* threads reading its bytecode */
  int dropped;                           /* out of the list: freed with its last reader */
};
static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;
static struct entry * head, * tail;
static size_t total;
static unsigned long hits, misses;

static void hash(const char * s, size_t n, uint64_t * a, uint64_t * b) {
  uint64_t h = 1469598103934665603ULL, g = 0x9E3779B97F4A7C15ULL;
  size_t i;
  for (i = 0; i < n; i++) {
    h = (h ^ (uint8_t)s[i]) * 1099511628211ULL;                 /* FNV-1a */
    g = (g ^ (uint8_t)s[i]) * 0xff51afd7ed558ccdULL; g ^= g >> 29;   /* another mix */
  }
  *a = h; *b = g;
}
static void unlink_e(struct entry * e) {
  if (e->prev) e->prev->next = e->next; else head = e->next;
  if (e->next) e->next->prev = e->prev; else tail = e->prev;
  e->prev = e->next = NULL;
}
static void push_front(struct entry * e) {
  e->prev = NULL; e->next = head;
  if (head) head->prev = e; else tail = e;
  head = e;
}
static struct entry * find(uint64_t h1, uint64_t h2, size_t len) {
  struct entry * e;
  for (e = head; e; e = e->next)
    if (e->h1 == h1 && e->h2 == h2 && e->len == len) { unlink_e(e); push_front(e); e->refs++; return e; }
  return NULL;
}
static void drop(struct entry * e) { free(e->code); free(e); }
static void done(struct entry * e) {
  pthread_mutex_lock(&lk);
  if (--e->refs == 0 && e->dropped) drop(e);
  pthread_mutex_unlock(&lk);
}
static void keep(uint64_t h1, uint64_t h2, size_t len, uint8_t * code, size_t size) {
  struct entry * e;
  if (size > CACHE_MAX / 2) { free(code); return; }
  e = malloc(sizeof *e);
  if (!e) { free(code); return; }
  e->h1 = h1; e->h2 = h2; e->len = len; e->code = code; e->size = size; e->prev = e->next = NULL;
  e->refs = 0; e->dropped = 0;
  pthread_mutex_lock(&lk);
  {
    struct entry * x;                    /* (another thread compiled it meanwhile) */
    for (x = head; x; x = x->next)
      if (x->h1 == h1 && x->h2 == h2 && x->len == len) { pthread_mutex_unlock(&lk); drop(e); return; }
  }
  push_front(e);
  total += size;
  while (total > CACHE_MAX && tail && tail != e) {
    struct entry * old = tail;
    unlink_e(old);
    total -= old->size;
    if (old->refs) old->dropped = 1; else drop(old);
  }
  pthread_mutex_unlock(&lk);
}

JSValue jscache_eval(JSContext * cx, const char * src, size_t len, const char * name) {
  uint64_t h1, h2;
  struct entry * e;
  JSValue fn;
  if (len < CACHE_MIN) return JS_Eval(cx, src, len, name, JS_EVAL_TYPE_GLOBAL);
  hash(src, len, &h1, &h2);
  pthread_mutex_lock(&lk);
  e = find(h1, h2, len);
  pthread_mutex_unlock(&lk);
  if (e) {
    size_t size = e->size;
    fn = JS_ReadObject(cx, e->code, size, JS_READ_OBJ_BYTECODE);
    done(e);
    if (!JS_IsException(fn)) {
      __atomic_add_fetch(&hits, 1, __ATOMIC_RELAXED);
      if (len > 256 * 1024) mynos_log("jsd: %s from the cache (%zu KB of source, %zu KB of bytecode)\n", name, len / 1024, size / 1024);
      return JS_EvalFunction(cx, fn);
    }
    JS_FreeValue(cx, JS_GetException(cx));
  }
  __atomic_add_fetch(&misses, 1, __ATOMIC_RELAXED);
  fn = JS_Eval(cx, src, len, name, JS_EVAL_TYPE_GLOBAL | JS_EVAL_FLAG_COMPILE_ONLY);
  if (JS_IsException(fn)) return fn;
  {
    size_t size = 0;
    uint8_t * bc = JS_WriteObject(cx, &size, fn, JS_WRITE_OBJ_BYTECODE);
    if (bc) {
      /* (a copy of our own: the context's allocator is not ours to keep) */
      uint8_t * mine = malloc(size);
      if (mine) { memcpy(mine, bc, size); keep(h1, h2, len, mine, size); }
      js_free(cx, bc);
    }
  }
  return JS_EvalFunction(cx, fn);
}

/* __evalScript(code, name): a classic script run as one (its global
   declarations the realm's), through the cache */
JSValue jscache_eval_js(JSContext * cx, JSValueConst this_val, int argc, JSValueConst * argv) {
  size_t len;
  const char * src, * name;
  JSValue r;
  (void)this_val;
  if (argc < 1) return JS_ThrowTypeError(cx, "__evalScript: code, name");
  src = JS_ToCStringLen(cx, &len, argv[0]);
  if (!src) return JS_EXCEPTION;
  name = argc > 1 ? JS_ToCString(cx, argv[1]) : NULL;
  r = jscache_eval(cx, src, len, name ? name : "<script>");
  JS_FreeCString(cx, src);
  if (name) JS_FreeCString(cx, name);
  return r;
}

void jscache_stats(unsigned long * h, unsigned long * m, size_t * bytes) {
  pthread_mutex_lock(&lk);
  *h = hits; *m = misses; *bytes = total;
  pthread_mutex_unlock(&lk);
}
