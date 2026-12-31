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
 * mp4.c: MP4 (ISO/IEC 14496-12 and -14), mediad's own reader (media.md,
 * choice 2): the moov box's first sound track that is AAC, MP3 or Opus,
 * its samples from the sample table (a plain file, moov before or after
 * mdat) or from the movie fragments (moof, as Media Source Extensions and
 * DASH send them). The edit list's start and length drop the encoder's
 * priming and padding. The first video track that is H.264, AV1, VP9 or
 * VP8 is read by a walk of its own sample table (V1: its samples' times
 * from stts and ctts, less its edit list's start; its key frames from
 * stss), a plain file's; not yet a fragmented one's.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "media.h"
#include "mse.h"

static unsigned int u16(const unsigned char * p) { return p[0] << 8 | p[1]; }
static unsigned int u32(const unsigned char * p) { return (unsigned int)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }
static unsigned long long u64(const unsigned char * p) { return (unsigned long long)u32(p) << 32 | u32(p + 4); }

#define T(a, b, c, d) ((unsigned int)(a) << 24 | (b) << 16 | (c) << 8 | (d))

/* a fragment's samples, read at once */
#define FRAG_SAMPLES 4096

struct mp4 {
  size_t at;                   /* the next top-level box */
  unsigned char * moov;        /* a copy, which the tables point into */
  unsigned int track_id;
  unsigned int movie_scale, scale;
  struct codec c;
  int fragmented;
  /* the sample table (a plain file) */
  const unsigned char * stsz, * stz2, * stco, * stsc, * stts;
  int co64, stz2_bits;
  unsigned int samples, fixed_size, chunks, stsc_n, stts_n;
  size_t frag_start;           /* the first fragment's place (a seek's
                                  start, fragments having no index here) */
  unsigned int sample, chunk, in_chunk, chunk_samples, stsc_i;
  unsigned long long chunk_at;
  /* a fragment's samples */
  unsigned int trex_size;
  unsigned long long frag_at[FRAG_SAMPLES];
  unsigned int frag_size[FRAG_SAMPLES];
  int frag_n, frag_i;
  /* a video track's (V1): its composition offsets, its sync samples, the
     edit list's start (its ticks); the video's walk (its own struct, the
     same moov) */
  const unsigned char * ctts, * stss;
  unsigned int ctts_n, stss_n, ctts_v1;
  long long edit_start, duration_us;
  struct mp4 * v;
};

/* a box in [b, b + n): 1 (*type, *body its contents, *len their bytes,
   *next past it), or 0 */
static int box(const unsigned char * b, unsigned long long n, unsigned int * type,
               const unsigned char ** body, unsigned long long * len)
{
  unsigned long long size;
  unsigned int h = 8;
  if (n < 8) return 0;
  size = u32(b);
  *type = u32(b + 4);
  if (size == 1) {
    if (n < 16) return 0;
    size = u64(b + 8);
    h = 16;
  }
  else if (size == 0) size = n;
  if (size < h || size > n) return 0;
  *body = b + h;
  *len = size - h;
  return 1;
}

/* the child of type t in [b, b + n) (skip: bytes before the children):
   its contents, or NULL */
static const unsigned char * child(const unsigned char * b, unsigned long long n, unsigned int t,
                                   unsigned long long * len)
{
  while (n >= 8) {
    unsigned int type;
    const unsigned char * body;
    unsigned long long l;
    if (!box(b, n, &type, &body, &l)) return NULL;
    if (type == t) { *len = l; return body; }
    n -= (unsigned long long)(body - b) + l;
    b = body + l;
  }
  return NULL;
}

/* a descriptor's (ISO/IEC 14496-1) tag at *p and its length */
static int descriptor(const unsigned char ** p, const unsigned char * end, unsigned int * len)
{
  int tag, i;
  if (*p >= end) return -1;
  tag = *(*p)++;
  *len = 0;
  for (i = 0; i < 4; i++) {
    if (*p >= end) return -1;
    *len = *len << 7 | (**p & 0x7F);
    if (!(*(*p)++ & 0x80)) break;
  }
  if (*len > (unsigned int)(end - *p)) return -1;
  return tag;
}

/* esds: the codec (its object type) and its decoder specific info */
static int esds(struct media * m, struct mp4 * f, const unsigned char * b, unsigned long long n, int rate, int channels)
{
  const unsigned char * p = b + 4, * end = b + n, * dsi = NULL;
  unsigned int len, dsi_len = 0, flags;
  int oti;
  if (n < 4 || descriptor(&p, end, &len) != 3 || len < 3) return media_fail(m, "an MP4 esds without its ES descriptor");
  end = p + len;
  flags = p[2];
  p += 3;
  if (flags & 0x80) p += 2;
  if (flags & 0x40) { if (p >= end) return media_fail(m, "an MP4 esds cut short"); p += 1 + *p; }
  if (flags & 0x20) p += 2;
  if (p >= end || descriptor(&p, end, &len) != 4 || len < 13) return media_fail(m, "an MP4 esds without its decoder configuration");
  oti = p[0];
  end = p + len;
  p += 13;
  if (p < end && descriptor(&p, end, &dsi_len) == 5) dsi = p;
  if (oti == 0x40 || oti == 0x66 || oti == 0x67 || oti == 0x68) {
    if (!dsi) return media_fail(m, "MP4 AAC without its AudioSpecificConfig");
    return codec_open(m, &f->c, CODEC_AAC, dsi, dsi_len, rate, channels);
  }
  if (oti == 0x69 || oti == 0x6B) return codec_open(m, &f->c, CODEC_MP3, NULL, 0, rate, channels);
  return media_fail(m, "an MP4 audio codec mediad does not play");
}

/* dOps (Opus in ISO BMFF, 4.3.2), as the OpusHead libopus's setup reads */
static int dops(struct media * m, struct mp4 * f, const unsigned char * b, unsigned long long n)
{
  unsigned char head[19 + 2 + 8];
  int channels, family;
  size_t len = 19;
  if (n < 11 || b[0] != 0) return media_fail(m, "an MP4 dOps box mediad does not read");
  channels = b[1];
  family = b[10];
  memcpy(head, "OpusHead", 8);
  head[8] = 1;
  head[9] = (unsigned char)channels;
  head[10] = b[3]; head[11] = b[2];                         /* pre-skip */
  head[12] = b[7]; head[13] = b[6]; head[14] = b[5]; head[15] = b[4];
  head[16] = b[9]; head[17] = b[8];                         /* gain */
  head[18] = (unsigned char)family;
  if (family != 0) {
    if (channels > 8 || n < 13u + (unsigned)channels) return media_fail(m, "an MP4 dOps box cut short");
    memcpy(head + 19, b + 11, 2 + (size_t)channels);
    len += 2 + (size_t)channels;
  }
  return codec_open(m, &f->c, CODEC_OPUS, head, len, 48000, channels);
}

/* a trak: chosen if it is sound that we play (1), else 0 */
static int trak(struct media * m, struct mp4 * f, const unsigned char * b, unsigned long long n)
{
  const unsigned char * mdia, * minf, * stbl, * p, * e, * entry;
  unsigned long long l, ml, sl, el, len;
  unsigned int type, version, skip;
  int rate, channels, r;
  if (!(p = child(b, n, T('t','k','h','d'), &l)) || l < 24) return 0;
  f->track_id = u32(p + (p[0] == 1 ? 20 : 12));
  if (!(mdia = child(b, n, T('m','d','i','a'), &ml))) return 0;
  if (!(p = child(mdia, ml, T('h','d','l','r'), &l)) || l < 12 || u32(p + 8) != T('s','o','u','n')) return 0;
  if (!(p = child(mdia, ml, T('m','d','h','d'), &l)) || l < 24) return 0;
  f->scale = u32(p + (p[0] == 1 ? 20 : 12));
  if (p[0] == 1 ? l >= 32 : 1) {
    unsigned long long d = p[0] == 1 ? u64(p + 24) : u32(p + 16);
    if (f->scale && d && d != (p[0] == 1 ? ~0ull : 0xFFFFFFFFull)) m->duration = (long long)d;
  }
  if (!(minf = child(mdia, ml, T('m','i','n','f'), &l))) return 0;
  if (!(stbl = child(minf, l, T('s','t','b','l'), &sl))) return 0;
  if (!(p = child(stbl, sl, T('s','t','s','d'), &l)) || l < 8 || u32(p + 4) < 1) return 0;
  if (!box(p + 8, l - 8, &type, &entry, &el) || el < 28) return 0;
  /* the AudioSampleEntry; QuickTime's versions 1 and 2 are longer */
  version = u16(entry + 8);
  channels = (int)u16(entry + 16);
  rate = (int)(u32(entry + 24) >> 16);
  skip = version == 1 ? 28 + 16 : version == 2 ? 28 + 36 : 28;
  if (el < skip) return 0;
  e = entry + skip;
  el -= skip;
  if (type == T('m','p','4','a')) {
    if (!(p = child(e, el, T('e','s','d','s'), &len))) return 0;
    r = esds(m, f, p, len, rate, channels);
  }
  else if (type == T('O','p','u','s')) {
    if (!(p = child(e, el, T('d','O','p','s'), &len))) return 0;
    r = dops(m, f, p, len);
  }
  else if (type == T('.','m','p','3')) r = codec_open(m, &f->c, CODEC_MP3, NULL, 0, rate, channels);
  else return 0;
  if (r != MEDIA_OK) return -1;
  /* the sample table */
  if ((p = child(stbl, sl, T('s','t','s','z'), &l)) && l >= 12) {
    f->fixed_size = u32(p + 4);
    f->samples = u32(p + 8);
    if (!f->fixed_size && (l - 12) / 4 < f->samples) return media_fail(m, "an MP4 stsz cut short"), -1;
    f->stsz = p + 12;
  }
  else if ((p = child(stbl, sl, T('s','t','z','2'), &l)) && l >= 12) {
    f->stz2_bits = p[7];
    f->samples = u32(p + 8);
    if ((f->stz2_bits != 4 && f->stz2_bits != 8 && f->stz2_bits != 16) ||
        (l - 12) * 8 / (unsigned)f->stz2_bits < f->samples)
      return media_fail(m, "an MP4 stz2 mediad does not read"), -1;
    f->stz2 = p + 12;
  }
  if ((p = child(stbl, sl, T('s','t','c','o'), &l)) && l >= 8) {
    f->chunks = u32(p + 4);
    if ((l - 8) / 4 < f->chunks) return media_fail(m, "an MP4 stco cut short"), -1;
    f->stco = p + 8;
  }
  else if ((p = child(stbl, sl, T('c','o','6','4'), &l)) && l >= 8) {
    f->chunks = u32(p + 4);
    if ((l - 8) / 8 < f->chunks) return media_fail(m, "an MP4 co64 cut short"), -1;
    f->stco = p + 8;
    f->co64 = 1;
  }
  if ((p = child(stbl, sl, T('s','t','t','s'), &l)) && l >= 8) {
    f->stts_n = u32(p + 4);
    if ((l - 8) / 8 < f->stts_n) return media_fail(m, "an MP4 stts cut short"), -1;
    f->stts = p + 8;
  }
  if ((p = child(stbl, sl, T('s','t','s','c'), &l)) && l >= 8) {
    f->stsc_n = u32(p + 4);
    if ((l - 8) / 12 < f->stsc_n) return media_fail(m, "an MP4 stsc cut short"), -1;
    f->stsc = p + 8;
  }
  /* the edit list: the start in the media (the priming), and the length */
  if ((p = child(b, n, T('e','d','t','s'), &l)) && (p = child(p, l, T('e','l','s','t'), &len)) && len >= 8) {
    unsigned int count = u32(p + 4), i, w = p[0] == 1 ? 8 : 4;
    const unsigned char * q = p + 8;
    for (i = 0; i < count && (unsigned long long)(q - p) + 2 * w + 4 <= len; i++, q += 2 * w + 4) {
      long long dur = w == 8 ? (long long)u64(q) : u32(q);
      long long start = w == 8 ? (long long)u64(q + 8) : (int)u32(q + 4);
      if (start < 0) continue;                  /* an empty edit */
      if (f->scale) m->skip = (int)(start * f->c.rate / f->scale);
      if (dur > 0 && f->movie_scale) m->limit = dur * f->c.rate / f->movie_scale;
      break;
    }
  }
  return 1;
}

/* the sample table of a track's stbl into f (its sizes, chunks, times):
   0, or -1 (failed) */
static int sample_table(struct media * m, struct mp4 * f, const unsigned char * stbl, unsigned long long sl)
{
  const unsigned char * p;
  unsigned long long l;
  if ((p = child(stbl, sl, T('s','t','s','z'), &l)) && l >= 12) {
    f->fixed_size = u32(p + 4);
    f->samples = u32(p + 8);
    if (!f->fixed_size && (l - 12) / 4 < f->samples) return media_fail(m, "an MP4 stsz cut short"), -1;
    f->stsz = p + 12;
  }
  else if ((p = child(stbl, sl, T('s','t','z','2'), &l)) && l >= 12) {
    f->stz2_bits = p[7];
    f->samples = u32(p + 8);
    if ((f->stz2_bits != 4 && f->stz2_bits != 8 && f->stz2_bits != 16) ||
        (l - 12) * 8 / (unsigned)f->stz2_bits < f->samples)
      return media_fail(m, "an MP4 stz2 mediad does not read"), -1;
    f->stz2 = p + 12;
  }
  if ((p = child(stbl, sl, T('s','t','c','o'), &l)) && l >= 8) {
    f->chunks = u32(p + 4);
    if ((l - 8) / 4 < f->chunks) return media_fail(m, "an MP4 stco cut short"), -1;
    f->stco = p + 8;
  }
  else if ((p = child(stbl, sl, T('c','o','6','4'), &l)) && l >= 8) {
    f->chunks = u32(p + 4);
    if ((l - 8) / 8 < f->chunks) return media_fail(m, "an MP4 co64 cut short"), -1;
    f->stco = p + 8;
    f->co64 = 1;
  }
  if ((p = child(stbl, sl, T('s','t','t','s'), &l)) && l >= 8) {
    f->stts_n = u32(p + 4);
    if ((l - 8) / 8 < f->stts_n) return media_fail(m, "an MP4 stts cut short"), -1;
    f->stts = p + 8;
  }
  if ((p = child(stbl, sl, T('s','t','s','c'), &l)) && l >= 8) {
    f->stsc_n = u32(p + 4);
    if ((l - 8) / 12 < f->stsc_n) return media_fail(m, "an MP4 stsc cut short"), -1;
    f->stsc = p + 8;
  }
  return 0;
}

/* a video track (V1): the first that is H.264, HEVC, AV1, VP9 or VP8, its
   walk in f->v. 1 (taken), 0 (not one), -1 (failed) */
static int vtrak(struct media * m, struct mp4 * f, const unsigned char * b, unsigned long long n)
{
  const unsigned char * mdia, * minf, * stbl, * p, * entry, * cfg = NULL;
  unsigned long long l, ml, sl, el, cl = 0;
  unsigned int type;
  int kind;
  struct mp4 * v;
  if (!(mdia = child(b, n, T('m','d','i','a'), &ml))) return 0;
  if (!(p = child(mdia, ml, T('h','d','l','r'), &l)) || l < 12 || u32(p + 8) != T('v','i','d','e')) return 0;
  if (!(minf = child(mdia, ml, T('m','i','n','f'), &l))) return 0;
  if (!(stbl = child(minf, l, T('s','t','b','l'), &sl))) return 0;
  if (!(p = child(stbl, sl, T('s','t','s','d'), &l)) || l < 8 || u32(p + 4) < 1) return 0;
  if (!box(p + 8, l - 8, &type, &entry, &el) || el < 78) return 0;
  /* the VisualSampleEntry (78 bytes), then its boxes */
  if (type == T('a','v','c','1') || type == T('a','v','c','3')) { kind = VCODEC_H264; cfg = child(entry + 78, el - 78, T('a','v','c','C'), &cl); }
  else if (type == T('h','v','c','1') || type == T('h','e','v','1')) { kind = VCODEC_HEVC; cfg = child(entry + 78, el - 78, T('h','v','c','C'), &cl); }
  else if (type == T('a','v','0','1')) { kind = VCODEC_AV1; cfg = child(entry + 78, el - 78, T('a','v','1','C'), &cl); }
  else if (type == T('v','p','0','9')) kind = VCODEC_VP9;
  else if (type == T('v','p','0','8')) kind = VCODEC_VP8;
  else return 0;
  if (kind == VCODEC_H264 && !cfg) return media_fail(m, "an MP4 H.264 track without its avcC"), -1;
  if (kind == VCODEC_HEVC && !cfg) return media_fail(m, "an MP4 HEVC track without its hvcC"), -1;
  if (!(v = f->v = calloc(1, sizeof *v))) return media_fail(m, "mediad: out of memory"), -1;
  if ((p = child(b, n, T('t','k','h','d'), &l)) && l >= 24) v->track_id = u32(p + (p[0] == 1 ? 20 : 12));
  if ((p = child(mdia, ml, T('m','d','h','d'), &l)) && l >= 24) v->scale = u32(p + (p[0] == 1 ? 20 : 12));
  if ((p = child(mdia, ml, T('m','d','h','d'), &l)) && l >= 24 && v->scale) {
    unsigned long long d = p[0] == 1 && l >= 32 ? u64(p + 24) : u32(p + 16);
    if (d && d != (p[0] == 1 ? ~0ull : 0xFFFFFFFFull)) v->edit_start = -(long long)d;   /* (its duration: below) */
  }
  if (sample_table(m, v, stbl, sl) < 0) return -1;
  if ((p = child(stbl, sl, T('c','t','t','s'), &l)) && l >= 8) {
    v->ctts_n = u32(p + 4);
    v->ctts_v1 = p[0] == 1;
    if ((l - 8) / 8 < v->ctts_n) v->ctts_n = (unsigned int)((l - 8) / 8);
    v->ctts = p + 8;
  }
  if ((p = child(stbl, sl, T('s','t','s','s'), &l)) && l >= 8) {
    v->stss_n = u32(p + 4);
    if ((l - 8) / 4 < v->stss_n) v->stss_n = (unsigned int)((l - 8) / 4);
    v->stss = p + 8;
  }
  /* (the media's duration, for a video without sound: kept as a
     negative edit_start until the edit list says the start) */
  {
    long long dur = -v->edit_start;
    v->edit_start = 0;
    unsigned long long xl;
    if ((p = child(b, n, T('e','d','t','s'), &l)) && (p = child(p, l, T('e','l','s','t'), &xl)) && xl >= 8) {
      unsigned int count = u32(p + 4), i, w = p[0] == 1 ? 8 : 4;
      const unsigned char * q = p + 8;
      for (i = 0; i < count && (unsigned long long)(q - p) + 2 * w + 4 <= xl; i++, q += 2 * w + 4) {
        long long start = w == 8 ? (long long)u64(q + 8) : (int)u32(q + 4);
        if (start < 0) continue;
        v->edit_start = start;
        break;
      }
    }
    m->vcodec = kind;
    m->vwidth = (int)u16(entry + 24);
    m->vheight = (int)u16(entry + 26);
    /* (the configuration: avcC's, av1C's, after their box's header) */
    m->vconfig = cfg;
    m->vconfig_len = (size_t)cl;
    if (kind != VCODEC_H264 && kind != VCODEC_HEVC && kind != VCODEC_AV1) { m->vconfig = NULL; m->vconfig_len = 0; }
    v->duration_us = dur > 0 && v->scale ? dur * 1000000 / v->scale : -1;
  }
  v->sample = v->in_chunk = v->chunk_samples = 0;
  v->chunk = (unsigned int)-1;
  return 1;
}

static int moov(struct media * m, struct mp4 * f, const unsigned char * b, unsigned long long n)
{
  const unsigned char * p = b, * body;
  unsigned long long left = n, l;
  unsigned int type;
  if ((body = child(b, n, T('m','v','h','d'), &l)) && l >= 20)
    f->movie_scale = u32(body + (body[0] == 1 ? 20 : 12));
  f->fragmented = child(b, n, T('m','v','e','x'), &l) != NULL;
  /* (the video's first: the sound's track ends the walk) */
  {
    const unsigned char * q = b, * qb;
    unsigned long long ql = n, tl;
    unsigned int t;
    while (!f->fragmented && box(q, ql, &t, &qb, &tl)) {
      if (t == T('t','r','a','k')) {
        int r = vtrak(m, f, qb, tl);
        if (r < 0) return MEDIA_ERROR;
        if (r > 0) break;
      }
      ql -= (unsigned long long)(qb - q) + tl;
      q = qb + tl;
    }
  }
  while (box(p, left, &type, &body, &l)) {
    if (type == T('t','r','a','k')) {
      int r;
      m->skip = 0;
      m->limit = m->duration = -1;
      r = trak(m, f, body, l);
      if (r < 0) return MEDIA_ERROR;
      if (r > 0) {
        /* the defaults of its fragments' samples */
        const unsigned char * mvex = child(b, n, T('m','v','e','x'), &l), * x;
        unsigned long long xl = l, tl;
        unsigned int t;
        while (mvex && box(mvex, xl, &t, &x, &tl)) {
          if (t == T('t','r','e','x') && tl >= 24 && u32(x + 4) == f->track_id) f->trex_size = u32(x + 16);
          xl -= (unsigned long long)(x - mvex) + tl;
          mvex = x + tl;
        }
        if (m->duration >= 0 && f->scale) m->duration = m->duration * f->c.rate / f->scale;
        if (m->limit >= 0) m->duration = m->limit;  /* the edit list's */
        return MEDIA_OK;
      }
      if (f->c.close) { f->c.close(&f->c); memset(&f->c, 0, sizeof f->c); }
    }
    left -= (unsigned long long)(body - p) + l;
    p = body + l;
  }
  m->skip = 0;
  m->limit = m->duration = -1;
  if (f->v) return MEDIA_OK;                     /* (a video without sound) */
  return media_fail(m, "no AAC, MP3 or Opus track, nor H.264, HEVC, AV1, VP9 or VP8, in the MP4 file");
}

/* a moof's samples of our track, at moof (its offset in the file) */
static int moof(struct media * m, struct mp4 * f, const unsigned char * b, unsigned long long n, size_t at)
{
  const unsigned char * p = b, * body;
  unsigned long long left = n, l;
  unsigned int type;
  f->frag_n = f->frag_i = 0;
  while (box(p, left, &type, &body, &l)) {
    if (type == T('t','r','a','f')) {
      const unsigned char * tf, * q, * tb;
      unsigned long long tl, ql, tbl;
      unsigned int tflags, dsize, t;
      unsigned long long base, next;
      if (!(tf = child(body, l, T('t','f','h','d'), &tl)) || tl < 8 || u32(tf + 4) != f->track_id) goto next;
      tflags = u32(tf) & 0xFFFFFF;
      q = tf + 8;
      base = at;                                /* the moof's start (default-base-is-moof) */
      if (tflags & 0x1) { if (tl < 16) goto next; base = u64(q); q += 8; }
      if (tflags & 0x2) q += 4;
      if (tflags & 0x8) q += 4;
      dsize = f->trex_size;
      if (tflags & 0x10) { if ((unsigned long long)(q - tf) + 4 > tl) goto next; dsize = u32(q); }
      next = base;
      /* each trun's samples */
      q = body;
      ql = l;
      while (box(q, ql, &t, &tb, &tbl)) {
        if (t == T('t','r','u','n') && tbl >= 8) {
          unsigned int rflags = u32(tb) & 0xFFFFFF, count = u32(tb + 4), i, each = 0;
          const unsigned char * s = tb + 8;
          unsigned long long off = next;
          if (rflags & 0x1) { off = base + (unsigned long long)(long long)(int)u32(s); s += 4; }
          if (rflags & 0x4) s += 4;
          each = (rflags & 0x100 ? 4 : 0) + (rflags & 0x200 ? 4 : 0) + (rflags & 0x400 ? 4 : 0) + (rflags & 0x800 ? 4 : 0);
          for (i = 0; i < count && f->frag_n < FRAG_SAMPLES; i++) {
            unsigned int size = dsize;
            if ((unsigned long long)(s - tb) + each > tbl) break;
            if (rflags & 0x200) size = u32(s + (rflags & 0x100 ? 4 : 0));
            f->frag_at[f->frag_n] = off;
            f->frag_size[f->frag_n++] = size;
            off += size;
            s += each;
          }
          next = off;
        }
        ql -= (unsigned long long)(tb - q) + tbl;
        q = tb + tbl;
      }
    }
  next:
    left -= (unsigned long long)(body - p) + l;
    p = body + l;
  }
  return MEDIA_OK;
}

/* the next top-level box: *type, its contents [*data, *data + *len) when
   whole (else only its head was needed: skipped), the position after
   it. MEDIA_OK, MEDIA_MORE, MEDIA_END, MEDIA_ERROR */
static int top(struct media * m, struct mp4 * f, unsigned int * type, size_t * data, unsigned long long * len)
{
  const unsigned char * b = source_at(m->src, f->at, 16);
  unsigned long long size;
  size_t h = 8;
  /* (past an mdat to a moov after it, choice 13: the moov's bytes fed
     next, the mdat's later) */
  if (!b && source_want(m->src, f->at)) return MEDIA_MORE;
  if (!b) {
    size_t a = source_avail(m->src, f->at);
    if (!m->src->ended) return MEDIA_MORE;
    if (a < 8) return MEDIA_END;
    b = source_at(m->src, f->at, a);
  }
  size = u32(b);
  *type = u32(b + 4);
  if (size == 1) { size = u64(b + 8); h = 16; }
  else if (size == 0) {
    if (!m->src->ended) {
      if (*type != T('m','d','a','t')) return MEDIA_MORE;
      *data = f->at + 8;                        /* to the end, not known yet */
      *len = UINT64_MAX;
      return MEDIA_OK;
    }
    size = source_avail(m->src, f->at);
  }
  if (size < h) return media_fail(m, "an MP4 box of a wrong size");
  *data = f->at + h;
  *len = size - h;
  return MEDIA_OK;
}

static void mp4_close(struct media * m);

/* its tags (Orpheus 2): moov's udta's meta's ilst, ©nam, ©ART, ©alb
   (each a data box: its type, its locale, its UTF-8 text) */
static void ilst_tags(struct media * m, const unsigned char * moov, unsigned long long n)
{
  const unsigned char * udta, * meta, * ilst, * p, * body;
  unsigned long long l, ml, il, left, bl;
  unsigned int type;
  if (!(udta = child(moov, n, T('u','d','t','a'), &l)) || !(meta = child(udta, l, T('m','e','t','a'), &ml)) || ml < 4) return;
  if (!(ilst = child(meta + 4, ml - 4, T('i','l','s','t'), &il))) return;
  for (p = ilst, left = il; box(p, left, &type, &body, &bl); left -= (unsigned long long)(body - p) + bl, p = body + bl) {
    int which = type == T(0xA9,'n','a','m') ? TAG_TITLE : type == T(0xA9,'A','R','T') ? TAG_ARTIST
              : type == T(0xA9,'a','l','b') ? TAG_ALBUM : -1;
    const unsigned char * d;
    unsigned long long dl;
    if (which >= 0 && (d = child(body, bl, T('d','a','t','a'), &dl)) && dl > 8)
      media_tag(m, which, (const char *)d + 8, (size_t)(dl - 8));
  }
}

static int mp4_open(struct media * m)
{
  struct mp4 * f = m->st;
  unsigned int type;
  size_t data;
  unsigned long long len;
  int r;
  if (!f) {
    f = m->st = calloc(1, sizeof *f);
    if (!f) return media_fail(m, "mediad: out of memory");
  }
  for (;;) {
    if ((r = top(m, f, &type, &data, &len)) != MEDIA_OK) return r == MEDIA_END ? media_fail(m, "an MP4 file without its moov") : r;
    if (type == T('m','o','o','v')) {
      const unsigned char * b;
      if (len > MEDIA_MAX_BYTES) return media_fail(m, "an MP4 moov too large");
      if (!(b = source_at(m->src, data, (size_t)len))) return m->src->ended ? media_fail(m, "an MP4 moov cut short") : MEDIA_MORE;
      f->moov = malloc((size_t)len ? (size_t)len : 1);
      if (!f->moov) return media_fail(m, "mediad: out of memory");
      memcpy(f->moov, b, (size_t)len);
      ilst_tags(m, f->moov, len);
      /* (fragmented: played through mse.c, whose fragments' reader has
         every track's times, key frames and configurations; from the
         file's first byte) */
      {
        unsigned long long xl;
        const char * err = NULL;
        if (child(f->moov, len, T('m','v','e','x'), &xl)) {
          mp4_close(m);
          if (mse_file(m, &err) < 0) return media_fail(m, err);
          return m->fmt->open(m);
        }
      }
      if ((r = moov(m, f, f->moov, len)) != MEDIA_OK) return r;
      break;
    }
    if (len == UINT64_MAX) return media_fail(m, "an MP4 file whose mdat runs to an end not reached, before its moov");
    f->at = data + (size_t)len;
  }
  if (!f->c.decode) {                            /* (a video without sound: its
                                                   timeline in ms, a "frame" each) */
    m->rate = 1000;
    if (f->v && f->v->duration_us > 0) m->duration = f->v->duration_us / 1000;
    if (f->fragmented) f->at = f->frag_start = data + (size_t)len;
    return MEDIA_OK;
  }
  m->rate = f->c.rate;
  m->channels = f->c.channels;
  m->codec = f->c.name;
  if (m->skip == 0) m->skip = f->c.preskip;
  if (f->fragmented) f->at = f->frag_start = data + (size_t)len;  /* the fragments follow */
  else {
    f->sample = f->in_chunk = f->chunk_samples = 0;
    f->chunk = (unsigned int)-1;
  }
  return MEDIA_OK;
}

/* the frames before the timeline's 0: the edit list's, or the decoder's
   lag if more */
static long long lead(const struct media * m, const struct mp4 * f)
{
  return m->skip0 > f->c.lag ? m->skip0 : f->c.lag;
}

/* sample i's bytes */
static unsigned int sample_size(const struct mp4 * f, unsigned int i)
{
  if (f->fixed_size) return f->fixed_size;
  if (f->stsz) return u32(f->stsz + 4 * i);
  if (f->stz2_bits == 16) return u16(f->stz2 + 2 * i);
  if (f->stz2_bits == 8) return f->stz2[i];
  return (f->stz2[i / 2] >> (i & 1 ? 0 : 4)) & 0xF;
}

/* sample i's time, in the track's ticks (stts; without one, AAC's 1024
   a sample) */
static long long sample_time(const struct mp4 * f, unsigned int i)
{
  long long t = 0;
  unsigned int e;
  for (e = 0; e < f->stts_n; e++) {
    unsigned int count = u32(f->stts + 8 * e), delta = u32(f->stts + 8 * e + 4);
    if (i < count) return t + (long long)i * delta;
    t += (long long)count * delta;
    i -= count;
  }
  return t + (long long)i * 1024;
}

/* the sample table's walk put at sample i (its chunk, its place in it) */
static void place(struct mp4 * f, unsigned int i)
{
  unsigned int e, first = 0;
  for (e = 0; e < f->stsc_n; e++) {
    unsigned int from = u32(f->stsc + 12 * e) - 1, per = u32(f->stsc + 12 * e + 4);
    unsigned int to = e + 1 < f->stsc_n ? u32(f->stsc + 12 * (e + 1)) - 1 : f->chunks;
    unsigned long long run = (unsigned long long)(to - from) * per;
    if (per && i - first < run) {
      unsigned int c = from + (i - first) / per, in = (i - first) % per, j;
      f->chunk = c;
      f->in_chunk = in;
      f->chunk_samples = per;
      f->stsc_i = e;
      f->chunk_at = f->co64 ? u64(f->stco + 8 * c) : u32(f->stco + 4 * c);
      for (j = i - in; j < i; j++) f->chunk_at += sample_size(f, j);
      f->sample = i;
      return;
    }
    first += (unsigned int)run;
  }
  f->sample = f->samples;                       /* past the end */
}

/* where a plain file's walk reads next (its next chunk's start, past
   its chunk's end), for the source's window */
static size_t next_at(const struct mp4 * f)
{
  unsigned int c = f->chunk + 1;
  if (f->in_chunk < f->chunk_samples || !f->stco || c >= f->chunks) return (size_t)f->chunk_at;
  return (size_t)(f->co64 ? u64(f->stco + 8 * c) : u32(f->stco + 4 * c));
}

/* a plain file's next sample: its place, or 0 (none left) */
static int next_sample(struct mp4 * f, unsigned long long * at, unsigned int * size)
{
  if (f->sample >= f->samples || !f->stco || !f->stsc) return 0;
  while (f->in_chunk >= f->chunk_samples) {     /* the next chunk */
    f->chunk++;                                 /* from -1: the first */
    if (f->chunk >= f->chunks) return 0;
    while (f->stsc_i + 1 < f->stsc_n && u32(f->stsc + 12 * (f->stsc_i + 1)) <= f->chunk + 1) f->stsc_i++;
    f->chunk_samples = u32(f->stsc + 12 * f->stsc_i + 4);
    f->chunk_at = f->co64 ? u64(f->stco + 8 * f->chunk) : u32(f->stco + 4 * f->chunk);
    f->in_chunk = 0;
    if (f->chunk_samples == 0) continue;
  }
  *size = sample_size(f, f->sample);
  *at = f->chunk_at;
  f->chunk_at += *size;
  f->in_chunk++;
  f->sample++;
  return 1;
}

static int mp4_decode(struct media * m)
{
  struct mp4 * f = m->st;
  unsigned long long at;
  unsigned int size;
  const unsigned char * b;
  if (!f->c.decode) return MEDIA_END;           /* (no sound) */
  if (!f->fragmented) {
    unsigned int s = f->sample, c = f->chunk, i = f->in_chunk, cs = f->chunk_samples, si = f->stsc_i;
    unsigned long long ca = f->chunk_at;
    source_keep(m->src, 0, next_at(f));
    if (!next_sample(f, &at, &size)) { source_unkeep(m->src, 0); return MEDIA_END; }
    if (!(b = source_at(m->src, (size_t)at, size))) {
      int jumped = source_want_range(m->src, (size_t)at, size);  /* (elsewhere: fed from there) */
      if (m->src->ended && !jumped) return MEDIA_END;
      /* not there yet: the same sample next time */
      f->sample = s; f->chunk = c; f->in_chunk = i; f->chunk_samples = cs; f->stsc_i = si; f->chunk_at = ca;
      return MEDIA_MORE;
    }
    /* (a seek's samples: each where its time says, as a decoder reset
       gives none for its first) */
    if (m->target >= 0 && f->scale) media_at(m, sample_time(f, s) * m->rate / f->scale - lead(m, f));
    return f->c.decode(m, &f->c, b, size);
  }
  while (f->frag_i >= f->frag_n) {              /* the next moof */
    unsigned int type;
    size_t data;
    unsigned long long len;
    int r = top(m, f, &type, &data, &len);
    if (r != MEDIA_OK) return r;
    if (type == T('m','o','o','f')) {
      if (len > MEDIA_MAX_BYTES) return media_fail(m, "an MP4 moof too large");
      if (!(b = source_at(m->src, data, (size_t)len))) return m->src->ended ? MEDIA_END : MEDIA_MORE;
      if ((r = moof(m, f, b, len, f->at)) != MEDIA_OK) return r;
    }
    if (len == UINT64_MAX) return MEDIA_END;
    f->at = data + (size_t)len;
  }
  if (!(b = source_at(m->src, (size_t)f->frag_at[f->frag_i], f->frag_size[f->frag_i])))
    return m->src->ended ? MEDIA_END : MEDIA_MORE;
  size = f->frag_size[f->frag_i++];
  return f->c.decode(m, &f->c, b, size);
}

/* a plain file: the sample before the frame (its pre-roll: Opus's 80
   ms, two of AAC's, three of MP3's) from the sample table; its bytes
   fetched if not held. Fragments: from the first, as at the start */
static void vseek(struct media * m, struct mp4 * v, long long frame);

static int mp4_seek(struct media * m, long long frame, size_t * need)
{
  struct mp4 * f = m->st;
  if (f->v) vseek(m, f->v, frame);
  if (!f->c.decode) return MEDIA_OK;
  if (f->c.reset) f->c.reset(&f->c);
  if (f->fragmented) {
    f->at = f->frag_start;
    f->frag_n = f->frag_i = 0;
    media_at(m, -lead(m, f));
    return MEDIA_OK;
  }
  if (!f->scale) return media_fail(m, "an MP4 track without a timescale");
  {
    long long want = (frame + lead(m, f)) * f->scale / m->rate;
    unsigned int lo = 0, hi = f->samples, s, back;
    if (!strcmp(f->c.name, "opus")) want -= 3840LL * f->scale / 48000;
    while (lo + 1 < hi) {                       /* the last sample at or before want */
      unsigned int mid = lo + (hi - lo) / 2;
      if (sample_time(f, mid) <= want) lo = mid; else hi = mid;
    }
    back = !strcmp(f->c.name, "mp3") ? 3 : !strcmp(f->c.name, "aac") ? 2 : 0;
    s = lo > back ? lo - back : 0;
    place(f, s);
    if (f->sample < f->samples) {
      size_t off = (size_t)f->chunk_at;
      if (source_needs(m->src, off)) *need = off;
    }
  }
  return MEDIA_OK;
}

/* ---- the video's walk (V1) ---- */

/* sample i's composition offset (ctts), in ticks */
static long long comp_offset(const struct mp4 * v, unsigned int i)
{
  unsigned int e;
  for (e = 0; e < v->ctts_n; e++) {
    unsigned int count = u32(v->ctts + 8 * e);
    if (i < count) return v->ctts_v1 ? (long long)(int)u32(v->ctts + 8 * e + 4) : (long long)u32(v->ctts + 8 * e + 4);
    i -= count;
  }
  return 0;
}

/* whether sample i (from 0) is a sync sample (no stss: all are) */
static int sync_sample(const struct mp4 * v, unsigned int i)
{
  unsigned int lo = 0, hi = v->stss_n;
  if (!v->stss) return 1;
  while (lo < hi) {
    unsigned int mid = lo + (hi - lo) / 2, x = u32(v->stss + 4 * mid) - 1;
    if (x == i) return 1;
    if (x < i) lo = mid + 1; else hi = mid;
  }
  return 0;
}

/* the walk placed at the sync sample at or before the frame's time */
static void vseek(struct media * m, struct mp4 * v, long long frame)
{
  long long want;
  unsigned int lo = 0, hi = v->samples, s;
  if (!v->scale || !v->samples || !m->rate) return;
  want = frame * v->scale / m->rate + v->edit_start;
  while (lo + 1 < hi) {
    unsigned int mid = lo + (hi - lo) / 2;
    if (sample_time(v, mid) <= want) lo = mid; else hi = mid;
  }
  for (s = lo; s > 0 && !sync_sample(v, s); s--) ;
  place(v, s);
}

static int mp4_video(struct media * m, struct vpacket * pk)
{
  struct mp4 * f = m->st, * v = f ? f->v : NULL;
  unsigned long long at;
  unsigned int size, s, c, i, cs, si;
  unsigned long long ca;
  if (!v || f->fragmented) return MEDIA_END;    /* (a fragmented file's: mse.c's) */
  s = v->sample; c = v->chunk; i = v->in_chunk; cs = v->chunk_samples; si = v->stsc_i; ca = v->chunk_at;
  source_keep(m->src, 1, next_at(v));
  if (!next_sample(v, &at, &size)) { source_unkeep(m->src, 1); return MEDIA_END; }
  if (!(pk->data = source_at(m->src, (size_t)at, size))) {
    int jumped = source_want_range(m->src, (size_t)at, size);
    if (m->src->ended && !jumped) return MEDIA_END;
    v->sample = s; v->chunk = c; v->in_chunk = i; v->chunk_samples = cs; v->stsc_i = si; v->chunk_at = ca;
    return MEDIA_MORE;
  }
  pk->len = size;
  pk->pts = v->scale ? (sample_time(v, s) + comp_offset(v, s) - v->edit_start) * 1000000 / (long long)v->scale : 0;
  pk->key = sync_sample(v, s);
  return MEDIA_OK;
}

static void mp4_close(struct media * m)
{
  struct mp4 * f = m->st;
  if (!f) return;
  if (f->c.close) f->c.close(&f->c);
  free(f->v);
  free(f->moov);
  free(f);
}

const struct format format_mp4 = { "mp4", mp4_open, mp4_decode, mp4_close, mp4_seek, mp4_video };
