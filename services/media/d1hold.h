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
 * d1hold.h: a decode/1 backend's pictures held for their turn: a hardware
 * decoder gives them in decoding order, decode/1's client takes them in
 * display order. Each held one is in a slot of the client's, or (more of
 * them than the ring has room for: a deep reorder) a copy in memory, put
 * into a slot when it goes out. Included by the backend's file.
 */
#ifndef D1HOLD_H
#define D1HOLD_H

#include <stdlib.h>
#include <string.h>
#include "decode1.h"

#define D1H_MAX 18
struct d1_held { int slot; unsigned char * ram; size_t bytes; long long key; struct d1_picture pic; };
struct d1_hold {
  struct d1_held h[D1H_MAX];
  int n, in_slots, flushing;
  int reorder;                             /* a picture goes out when more than this many are held */
  long long seq;                           /* the sequence (from an IDR on) */
};

/* held picture k out: 0; -1 (no free slot now) */
static int d1h_out(struct d1_hold * H, int k)
{
  struct d1_held * h = &H->h[k];
  if (h->slot < 0) {
    unsigned char * m;
    int slot = d1_take(&m);
    if (slot < 0) return -1;
    memcpy(m, h->ram, h->bytes);
    free(h->ram);
    h->pic.slot = slot;
  } else H->in_slots--;
  d1_out(&h->pic);
  memmove(h, h + 1, (size_t)(H->n - k - 1) * sizeof *h);
  H->n--;
  return 0;
}

/* the first in display order out: 0, or -1 (none, or no slot) */
static int d1h_bump(struct d1_hold * H)
{
  int k, best = 0;
  if (!H->n) return -1;
  for (k = 1; k < H->n; k++) if (H->h[k].key < H->h[best].key) best = k;
  return d1h_out(H, best);
}

/* those due out: beyond the reorder, or all (the stream's end) */
static void d1h_due(struct d1_hold * H) { while ((H->flushing || H->n > H->reorder) && d1h_bump(H) == 0) ; }

/* a picture's memory (slots left free for the client: 3), before
   d1h_put; NULL: none */
static unsigned char * d1h_take(struct d1_hold * H, size_t bytes)
{
  struct d1_held * h;
  unsigned char * m;
  if (H->n == D1H_MAX && d1h_bump(H) < 0) return NULL;
  h = &H->h[H->n];
  memset(h, 0, sizeof *h);
  h->bytes = bytes;
  h->slot = H->in_slots < D1_SLOTS_MAX - 3 ? d1_take(&m) : -1;
  if (h->slot < 0) m = h->ram = malloc(bytes);
  return m;
}

/* the picture taken last, filled: where it comes by its order count.
   first: the sequence's first (an IDR, an mmco5): all before it are out
   before it */
static void d1h_put(struct d1_hold * H, const struct d1_picture * pic, int order, int first)
{
  struct d1_held * h = &H->h[H->n++];
  if (first) H->seq++;
  h->pic = *pic;
  h->pic.slot = h->slot;
  if (h->slot >= 0) H->in_slots++;
  h->key = H->seq << 32 | (unsigned int)(order + 0x40000000);
  d1h_due(H);
}

static void d1h_drop(struct d1_hold * H)
{
  int k;
  for (k = 0; k < H->n; k++) if (H->h[k].slot >= 0) d1_put(H->h[k].slot); else free(H->h[k].ram);
  H->n = H->in_slots = H->flushing = 0;
}

#endif
