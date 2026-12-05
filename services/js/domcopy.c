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
 * jsd's copy of a browser's tree: see domcopy.h. Two tables, open
 * addressing, growing: the nodes' states by handle; the nodes given to
 * each page (its session and the handle, a key). The answers are
 * Ariadne's (Dom_api's operations, ariadne/dom_api.ml), made from the
 * states: check mode (ARIADNE_DOM_COPY=check) compares them.
 */

#include <stdlib.h>
#include <string.h>
#include "domcopy.h"

struct str { const char * s; unsigned int n; };

/* a node's state (Dom_api.copy_record): after "n", 15 strings (handle,
   type, name, nodeType, parent, previous, next, first child, last child,
   shadow root, node document, lower-case attribute names, elementNs's
   three), the attributes' count, then 4 strings each (name, namespace,
   local name, value). Its strings in one block */
#define FIXED 15
struct rec {
  long id, parent, prev, next, first, last, shadow, owner;   /* 0: none */
  struct str sid, tag, name, ntype, ns, prefix, local;
  int lower, nattrs;
  struct str * attrs;
  char * blob;
};

#define MAX_RECS (1 << 20)               /* states kept, at most (then all forgotten) */

struct domcopy {
  struct rec ** recs;                    /* by handle */
  int recs_cap, recs_n;
  unsigned long long * given;            /* page << 40 | handle, + 1 (0: empty) */
  int given_cap, given_n;
};

static const char * const node_ops[] = {
  "parent", "next", "prev", "children", "elements", "getAttr", "getAttrNS", "attrNames",
  "ownerDocument", "shadowRootOf", "info", "elementNs", NULL
};

int domcopy_node_op(const char * op, size_t n)
{
  int i;
  for (i = 0; node_ops[i]; i++) if (strlen(node_ops[i]) == n && !memcmp(node_ops[i], op, n)) return 1;
  return 0;
}

static unsigned int mix(unsigned long long x)
{
  x *= 0x9e3779b97f4a7c15ull;
  return (unsigned int)(x >> 32);
}

struct domcopy * domcopy_new(void)
{
  struct domcopy * d = calloc(1, sizeof *d);
  if (!d) return NULL;
  d->recs_cap = 4096; d->given_cap = 4096;
  d->recs = calloc(d->recs_cap, sizeof *d->recs);
  d->given = calloc(d->given_cap, sizeof *d->given);
  if (!d->recs || !d->given) { free(d->recs); free(d->given); free(d); return NULL; }
  return d;
}

static void rec_free(struct rec * r)
{
  if (!r) return;
  free(r->attrs); free(r->blob); free(r);
}

void domcopy_reset(struct domcopy * d)
{
  int i;
  if (!d) return;
  for (i = 0; i < d->recs_cap; i++) if (d->recs[i]) { rec_free(d->recs[i]); d->recs[i] = NULL; }
  d->recs_n = 0;
}

void domcopy_free(struct domcopy * d)
{
  if (!d) return;
  domcopy_reset(d);
  free(d->recs); free(d->given); free(d);
}

int domcopy_size(const struct domcopy * d) { return d ? d->recs_n : 0; }
int domcopy_given_count(const struct domcopy * d) { return d ? d->given_n : 0; }

/* ---- the states, by handle ---- */

static struct rec * get(struct domcopy * d, long id)
{
  unsigned int m = d->recs_cap - 1, i;
  for (i = mix(id) & m; d->recs[i]; i = (i + 1) & m)
    if (d->recs[i]->id == id) return d->recs[i];
  return NULL;
}

static void put_rec(struct domcopy * d, struct rec * r)
{
  unsigned int m, i;
  if (d->recs_n + 1 > d->recs_cap / 2) {
    /* (grown: the table twice as big, the states put again) */
    struct rec ** old = d->recs;
    int cap = d->recs_cap, j;
    if (d->recs_n >= MAX_RECS) { domcopy_reset(d); }
    else {
      struct rec ** t = calloc(cap * 2, sizeof *t);
      if (!t) { rec_free(r); return; }
      d->recs = t; d->recs_cap = cap * 2;
      m = d->recs_cap - 1;
      for (j = 0; j < cap; j++)
        if (old[j]) { for (i = mix(old[j]->id) & m; d->recs[i]; i = (i + 1) & m) ; d->recs[i] = old[j]; }
      free(old);
    }
  }
  m = d->recs_cap - 1;
  for (i = mix(r->id) & m; d->recs[i]; i = (i + 1) & m)
    if (d->recs[i]->id == r->id) { rec_free(d->recs[i]); d->recs[i] = r; return; }
  d->recs[i] = r;
  d->recs_n++;
}

/* a handle ("": none, 0) */
static long num(struct str s)
{
  long v = 0;
  unsigned int i;
  for (i = 0; i < s.n; i++) {
    if (s.s[i] < '0' || s.s[i] > '9') return -1;
    v = v * 10 + (s.s[i] - '0');
  }
  return v;
}

int domcopy_record(struct domcopy * d, wire_reader * r)
{
  struct str f[FIXED], * a = NULL;
  long long count, k;
  size_t total = 0;
  struct rec * x;
  char * p;
  int i;
  for (i = 0; i < FIXED; i++) {
    f[i].s = wire_get_string(r, &f[i].n);
    if (r->error) return -1;
    total += f[i].n;
  }
  {
    struct str c;
    c.s = wire_get_string(r, &c.n);
    if (r->error || (count = num(c)) < 0 || count > 100000) return -1;
  }
  if (count > 0 && !(a = malloc(4 * count * sizeof *a))) return -1;
  for (k = 0; k < 4 * count; k++) {
    a[k].s = wire_get_string(r, &a[k].n);
    if (r->error) { free(a); return -1; }
    total += a[k].n;
  }
  if (!d) { free(a); return FIXED + 1 + 4 * (int)count; }
  if (!(x = calloc(1, sizeof *x)) || !(x->blob = malloc(total ? total : 1))) { free(x); free(a); return -1; }
  /* (the strings copied into the block, pointing there) */
  p = x->blob;
  for (i = 0; i < FIXED; i++) { memcpy(p, f[i].s, f[i].n); f[i].s = p; p += f[i].n; }
  for (k = 0; k < 4 * count; k++) { memcpy(p, a[k].s, a[k].n); a[k].s = p; p += a[k].n; }
  x->sid = f[0]; x->tag = f[1]; x->name = f[2]; x->ntype = f[3];
  x->id = num(f[0]); x->parent = num(f[4]); x->prev = num(f[5]); x->next = num(f[6]);
  x->first = num(f[7]); x->last = num(f[8]); x->shadow = num(f[9]); x->owner = num(f[10]);
  x->lower = f[11].n == 1 && f[11].s[0] == '1';
  x->ns = f[12]; x->prefix = f[13]; x->local = f[14];
  x->nattrs = (int)count; x->attrs = a;
  if (x->id <= 0 || x->parent < 0 || x->prev < 0 || x->next < 0 || x->first < 0 || x->last < 0
      || x->shadow < 0 || x->owner < 0) { rec_free(x); return -1; }
  put_rec(d, x);
  return FIXED + 1 + 4 * (int)count;
}

/* ---- the nodes given to each page ---- */

static unsigned long long gkey(long page, long node)
{
  return ((unsigned long long)page << 40 | (unsigned long long)node) + 1;
}

static int given(struct domcopy * d, long page, long node)
{
  unsigned long long k = gkey(page, node);
  unsigned int m = d->given_cap - 1, i;
  for (i = mix(k) & m; d->given[i]; i = (i + 1) & m) if (d->given[i] == k) return 1;
  return 0;
}

void domcopy_given(struct domcopy * d, long page, long node)
{
  unsigned long long k;
  unsigned int m, i;
  if (!d || page < 0 || node <= 0) return;
  k = gkey(page, node);
  if (d->given_n + 1 > d->given_cap / 2) {
    unsigned long long * old = d->given, * t;
    int cap = d->given_cap, j;
    if (!(t = calloc(cap * 2, sizeof *t))) return;   /* (not noted: answered by the browser) */
    d->given = t; d->given_cap = cap * 2;
    m = d->given_cap - 1;
    for (j = 0; j < cap; j++)
      if (old[j]) { for (i = mix(old[j]) & m; d->given[i]; i = (i + 1) & m) ; d->given[i] = old[j]; }
    free(old);
  }
  m = d->given_cap - 1;
  for (i = mix(k) & m; d->given[i]; i = (i + 1) & m) if (d->given[i] == k) return;
  d->given[i] = k;
  d->given_n++;
}

/* ---- answers ---- */

struct out { struct str * v; int n, cap, failed; };

static void add(struct out * o, struct str s)
{
  if (o->failed) return;
  if (o->n == o->cap) {
    int cap = o->cap ? 2 * o->cap : 16;
    struct str * t = realloc(o->v, cap * sizeof *t);
    if (!t) { o->failed = 1; return; }
    o->v = t; o->cap = cap;
  }
  o->v[o->n++] = s;
}

/* a node as Ariadne's answers have it (handle, type, name), if the copy
   has it and the page was given it */
static int add_node(struct domcopy * d, struct out * o, long page, long id)
{
  struct rec * x = get(d, id);
  if (!x || !given(d, page, id)) return 0;
  add(o, x->sid); add(o, x->tag); add(o, x->name);
  return 1;
}

static int eq(struct str a, const char * s, size_t n) { return a.n == n && !memcmp(a.s, s, n); }
static int is_element(const struct rec * x) { return x->ntype.n == 1 && x->ntype.s[0] == '1'; }

int domcopy_answer(struct domcopy * d, long page, const char * op, size_t opn,
                   int argc, const char * const * args, const size_t * argl, wire_writer * w)
{
  struct out o = { NULL, 0, 0, 0 };
  struct rec * x;
  long id;
  int ok = 1, i;
  struct str s0 = { args && argc > 0 ? args[0] : "", argc > 0 ? (unsigned int)argl[0] : 0 };
#define OP(name) (opn == sizeof name - 1 && !memcmp(op, name, opn))
  if (!d || argc < 1 || (id = num(s0)) <= 0 || !(x = get(d, id)) || !given(d, page, id)) return 0;
  if ((OP("parent") || OP("next") || OP("prev")) && argc == 1) {
    long l = OP("parent") ? x->parent : OP("next") ? x->next : x->prev;
    ok = l == 0 || add_node(d, &o, page, l);
  } else if ((OP("children") || OP("elements")) && argc == 1) {
    long c = x->first;
    int els = OP("elements"), steps = 0;
    while (ok && c) {
      struct rec * y = get(d, c);
      /* (a child not known, or not this node's as the copy has it: the browser's) */
      if (!y || y->parent != id || !given(d, page, c) || ++steps > 1000000) { ok = 0; break; }
      if (!els || is_element(y)) { add(&o, y->sid); add(&o, y->tag); add(&o, y->name); }
      c = y->next;
    }
  } else if (OP("getAttr") && argc == 2) {
    /* (an HTML element's in an HTML document: its name in lower case) */
    char small[64], * q = argl[1] <= sizeof small ? small : malloc(argl[1] ? argl[1] : 1);
    size_t n = argl[1];
    if (!q) return 0;
    memcpy(q, args[1], n);
    if (x->lower) for (i = 0; i < (int)n; i++) if (q[i] >= 'A' && q[i] <= 'Z') q[i] += 'a' - 'A';
    for (i = 0; i < x->nattrs; i++)
      if (eq(x->attrs[4 * i], q, n)) { add(&o, x->attrs[4 * i + 3]); break; }
    if (q != small) free(q);
  } else if (OP("getAttrNS") && argc == 3) {
    for (i = 0; i < x->nattrs; i++)
      if (eq(x->attrs[4 * i + 1], args[1], argl[1]) && eq(x->attrs[4 * i + 2], args[2], argl[2])) {
        add(&o, x->attrs[4 * i + 3]); break;
      }
  } else if (OP("attrNames") && argc == 1) {
    for (i = 0; i < x->nattrs; i++) add(&o, x->attrs[4 * i]);
  } else if (OP("ownerDocument") && argc == 1) {
    /* (a document's: none; a node without one: the page's document, the browser's) */
    if (!eq(x->ntype, "9", 1)) ok = x->owner != 0 && add_node(d, &o, page, x->owner);
  } else if (OP("shadowRootOf") && argc == 1) {
    ok = x->shadow == 0 || add_node(d, &o, page, x->shadow);
  } else if (OP("info") && argc == 1) {
    add(&o, x->ntype); add(&o, x->name);
  } else if (OP("elementNs") && argc == 1) {
    if (is_element(x)) { add(&o, x->ns); add(&o, x->prefix); add(&o, x->local); }
  } else ok = 0;
#undef OP
  if (ok && !o.failed) {
    wire_reply_ok(w);
    wire_put_int(w, o.n);
    for (i = 0; i < o.n; i++) wire_put_string(w, o.v[i].s, o.v[i].n);
  }
  free(o.v);
  return ok && !o.failed && !w->error;
}
