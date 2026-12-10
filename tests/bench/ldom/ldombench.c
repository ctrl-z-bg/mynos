/* libdom's first step (mynos-cizl): is a DOM call from a script cheap when
 * the DOM is OCaml in the script's own process?
 *
 * A C main, as jsd's; OCaml's runtime started by it (caml_startup) with
 * ldom.ml and Ariadne's tree (dom.ml, nodes.ml); QuickJS runtimes on
 * threads of their own, as jsd's pages. A script's call takes OCaml's
 * runtime lock only for the call: the scripts run outside it.
 *
 * Prints "ldom: NAME us-per-call" lines and "ldom: end". */

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include "quickjs.h"
#define CAML_NAME_SPACE
#include <caml/alloc.h>
#include <caml/callback.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/threads.h>

static const value *cb_spawn, *cb_body, *cb_first, *cb_next, *cb_get, *cb_set;

static double now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec + t.tv_nsec / 1e9;
}

static JSValue js_noop(JSContext *cx, JSValueConst this, int argc, JSValueConst *argv)
{
  int32_t n;
  JS_ToInt32(cx, &n, argv[0]);
  return JS_NewInt32(cx, n);
}

/* held: the script's thread keeps OCaml's runtime lock while it runs
   (the "lock held" loops), its calls do not take it */
static __thread int held;

/* the runtime lock taken and given back, nothing called */
static JSValue js_lock(JSContext *cx, JSValueConst this, int argc, JSValueConst *argv)
{
  caml_acquire_runtime_system();
  caml_release_runtime_system();
  return JS_NewInt32(cx, 1);
}

/* an int -> int operation: first child, next sibling */
static JSValue int_op(JSContext *cx, const value *f, JSValueConst a)
{
  int32_t n;
  value r;
  JS_ToInt32(cx, &n, a);
  if (!held) caml_acquire_runtime_system();
  r = caml_callback(*f, Val_int(n));
  if (!held) caml_release_runtime_system();
  return JS_NewInt32(cx, Int_val(r));
}

static JSValue js_first(JSContext *cx, JSValueConst this, int argc, JSValueConst *argv) { return int_op(cx, cb_first, argv[0]); }
static JSValue js_next(JSContext *cx, JSValueConst this, int argc, JSValueConst *argv) { return int_op(cx, cb_next, argv[0]); }

/* getAttribute: the name in, the value (or null) out, copied while the
   lock is held */
static JSValue js_get(JSContext *cx, JSValueConst this, int argc, JSValueConst *argv)
{
  int32_t n;
  size_t len;
  const char *k;
  JSValue res = JS_NULL;
  JS_ToInt32(cx, &n, argv[0]);
  if (!(k = JS_ToCStringLen(cx, &len, argv[1]))) return JS_EXCEPTION;
  caml_acquire_runtime_system();
  {
    CAMLparam0();
    CAMLlocal2(kv, r);
    kv = caml_alloc_initialized_string(len, k);
    r = caml_callback2(*cb_get, Val_int(n), kv);
    if (Is_block(r)) res = JS_NewStringLen(cx, String_val(Field(r, 0)), caml_string_length(Field(r, 0)));
    CAMLdrop;
  }
  caml_release_runtime_system();
  JS_FreeCString(cx, k);
  return res;
}

static JSValue js_set(JSContext *cx, JSValueConst this, int argc, JSValueConst *argv)
{
  int32_t n;
  size_t kl, vl;
  const char *k, *v;
  JS_ToInt32(cx, &n, argv[0]);
  if (!(k = JS_ToCStringLen(cx, &kl, argv[1]))) return JS_EXCEPTION;
  if (!(v = JS_ToCStringLen(cx, &vl, argv[2]))) { JS_FreeCString(cx, k); return JS_EXCEPTION; }
  caml_acquire_runtime_system();
  {
    CAMLparam0();
    CAMLlocal2(kv, vv);
    kv = caml_alloc_initialized_string(kl, k);
    vv = caml_alloc_initialized_string(vl, v);
    caml_callback3(*cb_set, Val_int(n), kv, vv);
    CAMLdrop;
  }
  caml_release_runtime_system();
  JS_FreeCString(cx, k);
  JS_FreeCString(cx, v);
  return JS_UNDEFINED;
}

static int body_id;

/* the scripts: each loop's time per iteration, printed by the thread */
static const char *loops[][2] = {
  { "empty loop", "let s = 0; for (let i = 0; i < N; i++) s += i; s" },
  { "C function (no OCaml)", "let s = 0; for (let i = 0; i < N; i++) s += noop(i); s" },
  { "firstChild", "let s = 0; for (let i = 0; i < N; i++) s += first(B); s" },
  { "nextSibling walk", "let s = 0, n = first(B); for (let i = 0; i < N; i++) { n = next(n); if (n < 0) n = first(B); s += n } s" },
  { "getAttribute", "let s = 0, n = first(B); for (let i = 0; i < N; i++) { n = next(n); if (n < 0) n = first(B); s += get(n, 'class').length } s" },
  { "setAttribute", "let n = first(B); for (let i = 0; i < N; i++) { n = next(n); if (n < 0) n = first(B); set(n, 'data-x', 'v' + (i & 15)) } 0" },
  { "lock pair only", "let s = 0; for (let i = 0; i < N; i++) s += lock(i); s" },
  { "firstChild, lock held", "let s = 0; for (let i = 0; i < N; i++) s += first(B); s" },
};
#define HELD 7   /* loops[HELD]: run with the lock held */

struct run { int which, n, body; double us; };

static void script_body(struct run *r)
{
  JSRuntime *rt = JS_NewRuntime();
  JSContext *cx = JS_NewContext(rt);
  JSValue g = JS_GetGlobalObject(cx), v;
  char src[512];
  double t;
  JS_SetPropertyStr(cx, g, "lock", JS_NewCFunction(cx, js_lock, "lock", 1));
  JS_SetPropertyStr(cx, g, "noop", JS_NewCFunction(cx, js_noop, "noop", 1));
  JS_SetPropertyStr(cx, g, "first", JS_NewCFunction(cx, js_first, "first", 1));
  JS_SetPropertyStr(cx, g, "next", JS_NewCFunction(cx, js_next, "next", 1));
  JS_SetPropertyStr(cx, g, "get", JS_NewCFunction(cx, js_get, "get", 2));
  JS_SetPropertyStr(cx, g, "set", JS_NewCFunction(cx, js_set, "set", 3));
  JS_SetPropertyStr(cx, g, "B", JS_NewInt32(cx, r->body));
  JS_SetPropertyStr(cx, g, "N", JS_NewInt32(cx, r->n));
  JS_FreeValue(cx, g);
  snprintf(src, sizeof src, "(() => { %s })()", loops[r->which][1]);
  if ((held = r->which == HELD)) caml_acquire_runtime_system();
  t = now();
  v = JS_Eval(cx, src, strlen(src), "<ldom>", JS_EVAL_TYPE_GLOBAL);
  r->us = (now() - t) * 1e6 / r->n;
  if (held) caml_release_runtime_system();
  held = 0;
  if (JS_IsException(v)) { JSValue e = JS_GetException(cx); const char *m = JS_ToCString(cx, e); fprintf(stderr, "ldom: %s\n", m); r->us = -1; }
  JS_FreeValue(cx, v);
  JS_FreeContext(cx);
  JS_FreeRuntime(rt);
}

/* a C thread registered with OCaml's runtime: domain 0's, one lock for
   all such threads */
static void *script(void *p)
{
  if (!caml_c_thread_register()) { fprintf(stderr, "ldom: no thread registered\n"); ((struct run *)p)->us = -1; return 0; }
  script_body(p);
  caml_c_thread_unregister();
  return 0;
}

/* a domain's thread (Domain.spawn in ldom.ml): its own runtime lock */
static struct run druns[8];

value ldom_script_main(value which, value n, value slot, value body)
{
  struct run *r = &druns[Int_val(slot)];
  *r = (struct run){ Int_val(which), Int_val(n), Int_val(body), 0 };
  caml_release_runtime_system();
  script_body(r);
  caml_acquire_runtime_system();
  return Val_unit;
}

/* THREADS scripts at once, each its own runtime on its own thread */
static double run(int which, int threads, int n)
{
  pthread_t t[8];
  pthread_attr_t at;
  struct run r[8];
  double us = 0;
  pthread_attr_init(&at);
  pthread_attr_setstacksize(&at, 8 << 20);
  for (int i = 0; i < threads; i++) { r[i] = (struct run){ which, n, body_id, 0 }; pthread_create(&t[i], &at, script, &r[i]); }
  for (int i = 0; i < threads; i++) { pthread_join(t[i], 0); us += r[i].us; }
  return us / threads;
}

/* THREADS scripts at once, each on a domain of its own */
static double run_domains(int which, int threads, int n)
{
  double us = 0;
  caml_acquire_runtime_system();
  caml_callback3(*cb_spawn, Val_int(which), Val_int(threads), Val_int(n));
  caml_release_runtime_system();
  for (int i = 0; i < threads; i++) us += druns[i].us;
  return us / threads;
}

int main(int argc, char **argv)
{
  int n = 200000;
  char *args[] = { "ldombench", 0 };
  caml_startup(args);
  cb_spawn = caml_named_value("ldom_spawn");
  cb_body = caml_named_value("ldom_body");
  cb_first = caml_named_value("ldom_first_child");
  cb_next = caml_named_value("ldom_next");
  cb_get = caml_named_value("ldom_get_attr");
  cb_set = caml_named_value("ldom_set_attr");
  body_id = Int_val(caml_callback(*cb_body, Val_unit));
  caml_release_runtime_system();   /* the main thread no longer runs OCaml */
  for (int round = 0; round < 3; round++)
    for (int w = 0; w < (int)(sizeof loops / sizeof *loops); w++) {
      printf("ldom: %-24s 1 thread  %8.3f us\n", loops[w][0], run(w, 1, n));
      fflush(stdout);
    }
  for (int round = 0; round < 2; round++)
    for (int w = 1; w < (int)(sizeof loops / sizeof *loops); w++) {
      printf("ldom: %-24s 1 domain  %8.3f us\n", loops[w][0], run_domains(w, 1, n));
      if (w == HELD) continue;
      printf("ldom: %-24s 4 threads %8.3f us\n", loops[w][0], run(w, 4, n / 10));
      printf("ldom: %-24s 4 domains %8.3f us\n", loops[w][0], run_domains(w, 4, n));
      fflush(stdout);
    }
  printf("ldom: end\n");
  fflush(stdout);
  for (;;) sleep(100);
}
