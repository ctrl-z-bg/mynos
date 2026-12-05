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
 * addressing, never an entry removed (a full one is emptied): the answers
 * by their request's bytes, each with its node and the node's generation
 * when it came; the nodes' generations, one more each time the browser
 * says a node changed. An answer is good while its node's generation is
 * the one it came with: a change costs one increment, whatever the
 * answers about the node.
 */

#include <stdlib.h>
#include <string.h>
#include "domcopy.h"

#define ANSWERS 16384                    /* entries (a power of 2); half full: emptied */
#define GENS 65536                       /* likewise (emptied: the answers too) */

struct answer { char * key; unsigned int klen; char * val; unsigned int vlen; long node; unsigned int gen; };
struct gen { long node; unsigned int gen; int used; };

struct domcopy {
  struct answer * answers;
  int answers_n;
  struct gen * gens;
  int gens_n;
};

/* the operations whose answer is one node's: its links (parent, siblings,
   children; the nodes in an answer are handle, type, name: a name changes
   only with the node document, which tells the node), its attributes, its
   node document, its shadow root; its type and name. Their first argument
   is the node */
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

static unsigned int hash(const char * k, unsigned int n)
{
  unsigned int h = 2166136261u, i;
  for (i = 0; i < n; i++) h = (h ^ (unsigned char)k[i]) * 16777619u;
  return h;
}

static unsigned int nhash(long node)
{
  unsigned long x = (unsigned long)node * 0x9e3779b97f4a7c15ul;
  return (unsigned int)(x >> 32);
}

struct domcopy * domcopy_new(void)
{
  struct domcopy * d = calloc(1, sizeof *d);
  if (!d) return NULL;
  d->answers = calloc(ANSWERS, sizeof *d->answers);
  d->gens = calloc(GENS, sizeof *d->gens);
  if (!d->answers || !d->gens) { free(d->answers); free(d->gens); free(d); return NULL; }
  return d;
}

static void answers_clear(struct domcopy * d)
{
  int i;
  if (d->answers_n == 0) return;
  for (i = 0; i < ANSWERS; i++)
    if (d->answers[i].key) { free(d->answers[i].key); free(d->answers[i].val); d->answers[i].key = NULL; }
  d->answers_n = 0;
}

void domcopy_reset(struct domcopy * d)
{
  if (!d) return;
  answers_clear(d);
  if (d->gens_n) { memset(d->gens, 0, GENS * sizeof *d->gens); d->gens_n = 0; }
}

void domcopy_free(struct domcopy * d)
{
  if (!d) return;
  answers_clear(d);
  free(d->answers); free(d->gens); free(d);
}

int domcopy_size(const struct domcopy * d) { return d ? d->answers_n : 0; }

/* the node's generation (0: never changed) */
static unsigned int gen_of(struct domcopy * d, long node)
{
  unsigned int i, j;
  for (j = 0, i = nhash(node) & (GENS - 1); j < GENS && d->gens[i].used; j++, i = (i + 1) & (GENS - 1))
    if (d->gens[i].node == node) return d->gens[i].gen;
  return 0;
}

void domcopy_changed(struct domcopy * d, long node)
{
  unsigned int i;
  if (!d) return;
  for (i = nhash(node) & (GENS - 1); d->gens[i].used; i = (i + 1) & (GENS - 1))
    if (d->gens[i].node == node) { d->gens[i].gen++; return; }
  /* a node not changed before: generation 1 (its answers, with 0, stale);
     the table half full: everything forgotten (no stale answer kept) */
  if (d->gens_n >= GENS / 2) { domcopy_reset(d); return; }
  d->gens[i].used = 1; d->gens[i].node = node; d->gens[i].gen = 1;
  d->gens_n++;
}

static struct answer * find(struct domcopy * d, const char * key, unsigned int klen)
{
  unsigned int i, j;
  for (j = 0, i = hash(key, klen) & (ANSWERS - 1); j < ANSWERS && d->answers[i].key; j++, i = (i + 1) & (ANSWERS - 1))
    if (d->answers[i].klen == klen && !memcmp(d->answers[i].key, key, klen)) return &d->answers[i];
  return NULL;
}

int domcopy_find(struct domcopy * d, const char * key, unsigned int klen, long node,
                 const char ** val, unsigned int * vlen)
{
  struct answer * a;
  if (!d || !(a = find(d, key, klen)) || a->node != node || a->gen != gen_of(d, node)) return 0;
  *val = a->val; *vlen = a->vlen;
  return 1;
}

void domcopy_add(struct domcopy * d, const char * key, unsigned int klen, long node,
                 const char * val, unsigned int vlen)
{
  struct answer * a;
  char * v;
  unsigned int i;
  if (!d) return;
  if (!(v = malloc(vlen ? vlen : 1))) return;
  memcpy(v, val, vlen);
  /* (the same request again, its answer stale: replaced) */
  if ((a = find(d, key, klen))) {
    free(a->val);
    a->val = v; a->vlen = vlen; a->node = node; a->gen = gen_of(d, node);
    return;
  }
  if (d->answers_n >= ANSWERS / 2) answers_clear(d);
  {
    char * k = malloc(klen);
    if (!k) { free(v); return; }
    memcpy(k, key, klen);
    for (i = hash(key, klen) & (ANSWERS - 1); d->answers[i].key; i = (i + 1) & (ANSWERS - 1)) ;
    d->answers[i].key = k; d->answers[i].klen = klen; d->answers[i].val = v; d->answers[i].vlen = vlen;
    d->answers[i].node = node; d->answers[i].gen = gen_of(d, node);
    d->answers_n++;
  }
}
