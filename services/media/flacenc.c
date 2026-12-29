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
 * flacenc.c: FLAC encoded (mynos-dchy.65, for encode.c): blocks of 4096
 * frames, each channel by the best of FLAC's fixed predictors (orders 0
 * to 4) or verbatim, its residual Rice coded in up to 64 partitions, each
 * its own parameter; stereo as left and right, left and side, side and
 * right, or mid and side, whichever costs least. 16 bits from 16-bit
 * samples, 24 from floats. The file's head is fLaC, its STREAMINFO (the
 * length not known yet: the end gives it again, to be written back) and
 * its Vorbis comments (the tags). Its MD5 left as zeros: "not known", as
 * the format allows.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "flacenc.h"

#define BLOCK 4096

struct flacenc {
  int rate, channels, bps, floats;
  int32_t * buf[2];            /* a block's samples, by channel */
  int n;                       /* frames in it */
  uint64_t frame_no, total;
  uint32_t min_frame, max_frame;
};

/* ---- a growing buffer of bits ---- */
typedef struct { unsigned char * b; size_t n, cap; uint64_t acc; int nbits; int err; } bw;

static void bw_byte(bw * w, unsigned char c)
{
  if (w->n == w->cap) {
    size_t cap = w->cap ? 2 * w->cap : 65536;
    unsigned char * b = realloc(w->b, cap);
    if (!b) { w->err = 1; return; }
    w->b = b; w->cap = cap;
  }
  w->b[w->n++] = c;
}

static void bw_bits(bw * w, uint32_t v, int n)
{
  if (n == 0) return;
  w->acc = (w->acc << n) | (n == 32 ? v : (v & ((1u << n) - 1)));
  w->nbits += n;
  while (w->nbits >= 8) { w->nbits -= 8; bw_byte(w, (unsigned char)(w->acc >> w->nbits)); }
}

static void bw_signed(bw * w, int32_t v, int n) { bw_bits(w, (uint32_t)v, n); }
static void bw_align(bw * w) { if (w->nbits) bw_bits(w, 0, 8 - w->nbits); }
static void bw_zeros(bw * w, uint32_t n) { while (n >= 32) { bw_bits(w, 0, 32); n -= 32; } bw_bits(w, 0, (int)n); }

/* ---- the checks ---- */
static unsigned char crc8(const unsigned char * p, size_t n)
{
  unsigned c = 0;
  while (n--) { c ^= *p++; for (int k = 0; k < 8; k++) c = (c & 0x80) ? ((c << 1) ^ 0x07) & 0xFF : (c << 1) & 0xFF; }
  return (unsigned char)c;
}

static unsigned crc16(const unsigned char * p, size_t n)
{
  unsigned c = 0;
  while (n--) { c ^= (unsigned)*p++ << 8; for (int k = 0; k < 8; k++) c = (c & 0x8000) ? ((c << 1) ^ 0x8005) & 0xFFFF : (c << 1) & 0xFFFF; }
  return c;
}

/* ---- a channel ---- */

/* the residual of the fixed predictor of [order] (n - order of them) */
static void residual(const int32_t * x, int n, int order, int32_t * r)
{
  for (int i = order; i < n; i++) {
    int64_t p;
    switch (order) {
    case 0: p = 0; break;
    case 1: p = x[i - 1]; break;
    case 2: p = 2 * (int64_t)x[i - 1] - x[i - 2]; break;
    case 3: p = 3 * (int64_t)x[i - 1] - 3 * (int64_t)x[i - 2] + x[i - 3]; break;
    default: p = 4 * (int64_t)x[i - 1] - 6 * (int64_t)x[i - 2] + 4 * (int64_t)x[i - 3] - x[i - 4]; break;
    }
    r[i - order] = (int32_t)(x[i] - p);
  }
}

static uint32_t zig(int32_t v) { return ((uint32_t)v << 1) ^ (uint32_t)(v >> 31); }

/* the Rice parameter for a sum of [m] values whose zigzags add to [sum] */
static int rice_k(uint64_t sum, uint32_t m)
{
  int k = 0;
  if (m == 0) return 0;
  while (k < 14 && ((uint64_t)m << (k + 1)) < sum) k++;
  return k;
}

static uint64_t rice_bits(const int32_t * r, uint32_t m, int k)
{
  uint64_t b = (uint64_t)m * (k + 1);
  for (uint32_t i = 0; i < m; i++) b += zig(r[i]) >> k;
  return b;
}

/* the best partition order (0 to 6) for the residuals of a block of
   [block] frames, the first partition [order] shorter: its bits, its
   parameters in ks */
static uint64_t partitions(const int32_t * r, int block, int order, int * best_p, int ks[64])
{
  uint64_t best = UINT64_MAX;
  int kk[64];
  for (int p = 0; p <= 6; p++) {
    int parts = 1 << p, psize = block >> p;
    if ((block & (parts - 1)) || psize <= order) break;
    uint64_t bits = 4 * (uint64_t)parts;                  /* (a parameter each) */
    const int32_t * q = r;
    for (int j = 0; j < parts; j++) {
      uint32_t m = (uint32_t)(j == 0 ? psize - order : psize);
      uint64_t s = 0;
      for (uint32_t i = 0; i < m; i++) s += zig(q[i]);
      kk[j] = rice_k(s, m);
      bits += rice_bits(q, m, kk[j]);
      q += m;
    }
    if (bits < best) { best = bits; *best_p = p; memcpy(ks, kk, sizeof kk); }
  }
  return best;
}

/* a channel's subframe: the cheapest of the fixed orders and verbatim */
static void subframe(bw * w, const int32_t * x, int n, int bps, int32_t * r)
{
  int best_order = -1, best_p = 0, ks[64], kbest[64];
  uint64_t best = (uint64_t)n * bps;                    /* (verbatim) */
  for (int order = 0; order <= 4 && order < n; order++) {
    int p = 0;
    residual(x, n, order, r);
    uint64_t bits = (uint64_t)order * bps + 2 + 4 + partitions(r, n, order, &p, ks);
    if (bits < best) { best = bits; best_order = order; best_p = p; memcpy(kbest, ks, sizeof ks); }
  }
  if (best_order < 0) {
    bw_bits(w, 0x02, 8);                                /* 0 000001 0: verbatim */
    for (int i = 0; i < n; i++) bw_signed(w, x[i], bps);
    return;
  }
  bw_bits(w, (uint32_t)(0x08 | best_order) << 1, 8);    /* 0 001xxx 0: fixed */
  for (int i = 0; i < best_order; i++) bw_signed(w, x[i], bps);
  residual(x, n, best_order, r);
  bw_bits(w, 0, 2);                                     /* Rice, 4-bit parameters */
  bw_bits(w, (uint32_t)best_p, 4);
  const int32_t * q = r;
  int parts = 1 << best_p, psize = n >> best_p;
  for (int j = 0; j < parts; j++) {
    uint32_t m = (uint32_t)(j == 0 ? psize - best_order : psize);
    int k = kbest[j];
    bw_bits(w, (uint32_t)k, 4);
    for (uint32_t i = 0; i < m; i++) {
      uint32_t u = zig(q[i]);
      bw_zeros(w, u >> k);
      bw_bits(w, 1, 1);
      bw_bits(w, u & ((1u << k) - 1), k);
    }
    q += m;
  }
}

/* a channel's cost as its best fixed order guesses it (the stereo's choice) */
static uint64_t guess(const int32_t * x, int n, int32_t * r)
{
  uint64_t best = UINT64_MAX;
  for (int order = 0; order <= 4 && order < n; order++) {
    uint64_t s = 0;
    residual(x, n, order, r);
    for (int i = 0; i < n - order; i++) s += zig(r[i]);
    if (s < best) best = s;
  }
  return best;
}

/* ---- a frame: the block in the buffer ---- */
static int frame(struct flacenc * e, bw * w)
{
  int n = e->n, bps = e->bps;
  size_t start = w->n;
  int32_t * r = malloc(sizeof(int32_t) * BLOCK), * m = NULL, * s = NULL;
  int assign = e->channels - 1;                         /* (mono 0, stereo 1: left and right) */
  if (!r) return -1;
  if (e->channels == 2) {
    m = malloc(sizeof(int32_t) * BLOCK);
    s = malloc(sizeof(int32_t) * BLOCK);
    if (!m || !s) { free(r); free(m); free(s); return -1; }
    for (int i = 0; i < n; i++) {
      int32_t a = e->buf[0][i], b = e->buf[1][i];
      s[i] = a - b;
      m[i] = (int32_t)(((int64_t)a + b) >> 1);
    }
    uint64_t cl = guess(e->buf[0], n, r), cr = guess(e->buf[1], n, r), cm = guess(m, n, r), cs = guess(s, n, r);
    uint64_t lr = cl + cr, ls = cl + cs, rs = cs + cr, ms = cm + cs;
    if (ms <= lr && ms <= ls && ms <= rs) assign = 10;
    else if (ls <= lr && ls <= rs) assign = 8;
    else if (rs < lr) assign = 9;
  }
  /* the header */
  bw_bits(w, 0x3FFE, 14); bw_bits(w, 0, 1); bw_bits(w, 0, 1);   /* sync, reserved, a fixed block size */
  bw_bits(w, n == BLOCK ? 12 : 7, 4);                  /* 4096, or its size at the header's end */
  bw_bits(w, 0, 4);                                    /* the rate: STREAMINFO's */
  bw_bits(w, (uint32_t)assign, 4);
  bw_bits(w, bps == 16 ? 4 : 6, 3);
  bw_bits(w, 0, 1);
  {                                                    /* its number, as UTF-8 codes */
    uint64_t v = e->frame_no;
    if (v < 0x80) bw_bits(w, (uint32_t)v, 8);
    else {
      int len = v < 0x800 ? 2 : v < 0x10000 ? 3 : v < 0x200000 ? 4 : v < 0x4000000 ? 5 : 6;
      bw_bits(w, (uint32_t)((0xFF00 >> len) & 0xFF) | (uint32_t)(v >> (6 * (len - 1))), 8);
      for (int k = len - 2; k >= 0; k--) bw_bits(w, 0x80 | (uint32_t)((v >> (6 * k)) & 0x3F), 8);
    }
  }
  if (n != BLOCK) bw_bits(w, (uint32_t)(n - 1), 16);
  bw_byte(w, crc8(w->b + start, w->n - start));
  /* the subframes */
  switch (assign) {
  case 8: subframe(w, e->buf[0], n, bps, r); subframe(w, s, n, bps + 1, r); break;
  case 9: subframe(w, s, n, bps + 1, r); subframe(w, e->buf[1], n, bps, r); break;
  case 10: subframe(w, m, n, bps, r); subframe(w, s, n, bps + 1, r); break;
  default: for (int c = 0; c < e->channels; c++) subframe(w, e->buf[c], n, bps, r);
  }
  bw_align(w);
  {
    unsigned c = crc16(w->b + start, w->n - start);
    bw_byte(w, (unsigned char)(c >> 8)); bw_byte(w, (unsigned char)c);
  }
  free(r); free(m); free(s);
  uint32_t size = (uint32_t)(w->n - start);
  if (e->frame_no == 0 || size < e->min_frame) e->min_frame = size;
  if (size > e->max_frame) e->max_frame = size;
  e->frame_no++;
  e->total += (uint64_t)n;
  e->n = 0;
  return w->err ? -1 : 0;
}

/* ---- the interface ---- */

struct flacenc * flacenc_new(int rate, int channels, int floats)
{
  struct flacenc * e;
  if (rate < 1 || rate > 655350 || channels < 1 || channels > 2) return NULL;
  if (!(e = calloc(1, sizeof *e))) return NULL;
  e->rate = rate; e->channels = channels; e->floats = floats; e->bps = floats ? 24 : 16;
  for (int c = 0; c < channels; c++)
    if (!(e->buf[c] = malloc(sizeof(int32_t) * BLOCK))) { flacenc_free(e); return NULL; }
  return e;
}

void flacenc_free(struct flacenc * e)
{
  if (!e) return;
  free(e->buf[0]); free(e->buf[1]); free(e);
}

/* STREAMINFO's 34 bytes */
static void streaminfo(struct flacenc * e, unsigned char * p)
{
  uint64_t t = e->total;
  memset(p, 0, 34);
  p[0] = BLOCK >> 8; p[1] = BLOCK & 0xFF;              /* the least block (the last may be less) */
  p[2] = BLOCK >> 8; p[3] = BLOCK & 0xFF;
  p[4] = (unsigned char)(e->min_frame >> 16); p[5] = (unsigned char)(e->min_frame >> 8); p[6] = (unsigned char)e->min_frame;
  p[7] = (unsigned char)(e->max_frame >> 16); p[8] = (unsigned char)(e->max_frame >> 8); p[9] = (unsigned char)e->max_frame;
  p[10] = (unsigned char)(e->rate >> 12); p[11] = (unsigned char)(e->rate >> 4);
  p[12] = (unsigned char)(((e->rate & 0xF) << 4) | ((e->channels - 1) << 1) | ((e->bps - 1) >> 4));
  p[13] = (unsigned char)((((e->bps - 1) & 0xF) << 4) | (unsigned)((t >> 32) & 0xF));
  p[14] = (unsigned char)(t >> 24); p[15] = (unsigned char)(t >> 16); p[16] = (unsigned char)(t >> 8); p[17] = (unsigned char)t;
  /* (18 .. 33: the MD5, zeros: not known) */
}

static void le32(bw * w, uint32_t v) { for (int k = 0; k < 4; k++) bw_byte(w, (unsigned char)(v >> (8 * k))); }

int flacenc_head(struct flacenc * e, int ntags, const char * const * keys, const char * const * values,
                 const unsigned * lens, unsigned char ** out, size_t * n)
{
  bw w = { 0 };
  unsigned char si[34];
  static const char vendor[] = "MyNOS mediad";
  size_t clen = 4 + strlen(vendor) + 4;
  for (int i = 0; i < ntags; i++) clen += 4 + strlen(keys[i]) + 1 + lens[i];
  if (clen >= (1u << 24)) return -1;
  bw_byte(&w, 'f'); bw_byte(&w, 'L'); bw_byte(&w, 'a'); bw_byte(&w, 'C');
  bw_bits(&w, 0, 8); bw_bits(&w, 34, 24);              /* STREAMINFO, not the last */
  streaminfo(e, si);
  for (int i = 0; i < 34; i++) bw_byte(&w, si[i]);
  bw_bits(&w, 0x84, 8); bw_bits(&w, (uint32_t)clen, 24);   /* VORBIS_COMMENT, the last */
  le32(&w, (uint32_t)strlen(vendor));
  for (const char * c = vendor; *c; c++) bw_byte(&w, (unsigned char)*c);
  le32(&w, (uint32_t)ntags);
  for (int i = 0; i < ntags; i++) {
    le32(&w, (uint32_t)(strlen(keys[i]) + 1 + lens[i]));
    for (const char * c = keys[i]; *c; c++) bw_byte(&w, (unsigned char)*c);
    bw_byte(&w, '=');
    for (unsigned k = 0; k < lens[i]; k++) bw_byte(&w, (unsigned char)values[i][k]);
  }
  if (w.err) { free(w.b); return -1; }
  *out = w.b; *n = w.n;
  return 0;
}

int flacenc_samples(struct flacenc * e, const void * pcm, int frames, unsigned char ** out, size_t * n)
{
  bw w = { 0 };
  const int16_t * s16 = pcm;
  const float * f32 = pcm;
  for (int i = 0; i < frames; i++) {
    for (int c = 0; c < e->channels; c++) {
      int32_t v;
      if (e->floats) {
        float x = f32[i * e->channels + c];
        if (!(x == x)) x = 0;                          /* (not a number: silence) */
        x = x > 1.f ? 1.f : x < -1.f ? -1.f : x;
        long q = lrintf(x * 8388608.f);
        v = (int32_t)(q > 8388607 ? 8388607 : q < -8388608 ? -8388608 : q);
      } else v = s16[i * e->channels + c];
      e->buf[c][e->n] = v;
    }
    if (++e->n == BLOCK && frame(e, &w) < 0) { free(w.b); return -1; }
  }
  *out = w.b; *n = w.n;
  return 0;
}

int flacenc_end(struct flacenc * e, unsigned char ** out, size_t * n, unsigned char info[34], size_t * offset)
{
  bw w = { 0 };
  if (e->n > 0 && frame(e, &w) < 0) { free(w.b); return -1; }
  streaminfo(e, info);
  *offset = 8;                                         /* (after fLaC and its block's header) */
  *out = w.b; *n = w.n;
  return 0;
}
