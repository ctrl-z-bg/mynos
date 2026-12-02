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
 * mkv.c: WebM and Matroska (RFC 8794, EBML; RFC 9559, Matroska), mediad's
 * own reader (media.md, choice 2): the Segment's Info and Tracks, then
 * its Clusters' blocks, read in order as the bytes arrive (a live stream's
 * Segment and Clusters may have no size). The first audio track that is
 * Opus, Vorbis, AAC or MP3 is played.
 */

#include <stdlib.h>
#include <string.h>
#include "media.h"

#define ID_EBML          0x1A45DFA3
#define ID_DOCTYPE       0x4282
#define ID_SEGMENT       0x18538067
#define ID_INFO          0x1549A966
#define ID_TIMESCALE     0x2AD7B1
#define ID_DURATION      0x4489
#define ID_TRACKS        0x1654AE6B
#define ID_TRACKENTRY    0xAE
#define ID_TRACKNUMBER   0xD7
#define ID_TRACKTYPE     0x83
#define ID_CODECID       0x86
#define ID_CODECPRIVATE  0x63A2
#define ID_ENCODINGS     0x6D80
#define ID_AUDIO         0xE1
#define ID_FREQUENCY     0xB5
#define ID_CHANNELS      0x9F
#define ID_CLUSTER       0x1F43B675
#define ID_SIMPLEBLOCK   0xA3
#define ID_BLOCKGROUP    0xA0
#define ID_BLOCK         0xA1
#define ID_DISCARD       0x75A2

#define UNKNOWN ((unsigned long long)-1)
#define LACES 256

struct mkv {
  size_t at;                   /* the next element's */
  unsigned long long timescale;/* ns a tick */
  double duration;             /* ticks, 0 unknown */
  int track;                   /* the one played (0: not chosen yet) */
  struct codec c;
  int kind;
  /* the block being read: its frames */
  size_t lace_at[LACES], lace_len[LACES];
  int laces, lace;
  long long discard;           /* ns to drop at its end (Opus's padding) */
};

/* a vint at b (n bytes there): its value (the marker kept for an ID),
   *len its bytes; 0 bytes: not all there, -1: not a vint */
static int vint(const unsigned char * b, size_t n, int keep, unsigned long long * v, int * len)
{
  int i, size = 1;
  unsigned int mask = 0x80;
  if (n == 0) return 0;
  while (size <= 8 && !(b[0] & mask)) { mask >>= 1; size++; }
  if (size > 8) return -1;
  if ((size_t)size > n) return 0;
  *v = keep ? b[0] : b[0] & (mask - 1);
  for (i = 1; i < size; i++) *v = *v << 8 | b[i];
  *len = size;
  /* all ones: an unknown size */
  if (!keep && *v == (1ull << (7 * size)) - 1) *v = UNKNOWN;
  return 1;
}

/* an element's head at off: 1 (*id, *size, *data where its data starts),
   0 (not all there), -1 (bad) */
static int head(struct media * m, size_t off, unsigned long long * id, unsigned long long * size, size_t * data)
{
  size_t n = source_avail(m->src, off);
  const unsigned char * b = source_at(m->src, off, n > 12 ? 12 : n);
  int a, c, r;
  if (!b) return 0;
  if ((r = vint(b, n, 1, id, &a)) <= 0) return r;
  if (a > 4) return -1;
  if ((r = vint(b + a, n - a, 0, size, &c)) <= 0) return r;
  *data = off + (size_t)a + (size_t)c;
  return 1;
}

static unsigned long long uint_of(const unsigned char * b, unsigned long long n)
{
  unsigned long long v = 0;
  while (n--) v = v << 8 | *b++;
  return v;
}

static double float_of(const unsigned char * b, unsigned long long n)
{
  unsigned long long v = uint_of(b, n);
  if (n == 4) { unsigned int u = (unsigned int)v; float f; memcpy(&f, &u, 4); return f; }
  if (n == 8) { double d; memcpy(&d, &v, 8); return d; }
  return 0;
}

/* the children of a whole element [b, b + n): for each, f */
typedef int (*child_fn)(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n);
static int children(struct media * m, void * u, const unsigned char * b, unsigned long long n, child_fn f)
{
  unsigned long long at = 0;
  while (at < n) {
    unsigned long long id, size;
    int a, c;
    if (vint(b + at, n - at, 1, &id, &a) <= 0 || vint(b + at + a, n - at - a, 0, &size, &c) <= 0 ||
        size == UNKNOWN || size > n - at - a - c)
      return media_fail(m, "a Matroska element cut short");
    if (f(m, u, id, b + at + a + c, size) != MEDIA_OK) return MEDIA_ERROR;
    at += (unsigned long long)a + c + size;
  }
  return MEDIA_OK;
}

static int info_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct mkv * k = u;
  (void)m;
  if (id == ID_TIMESCALE && n >= 1 && n <= 8) k->timescale = uint_of(b, n);
  else if (id == ID_DURATION) k->duration = float_of(b, n);
  return MEDIA_OK;
}

struct entry {
  int number, type, rate, channels, encoded;
  char codec[32];
  const unsigned char * priv;
  unsigned long long priv_len;
};

static int audio_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct entry * e = u;
  (void)m;
  if (id == ID_FREQUENCY) e->rate = (int)(float_of(b, n) + 0.5);
  else if (id == ID_CHANNELS && n <= 8) e->channels = (int)uint_of(b, n);
  return MEDIA_OK;
}

static int entry_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct entry * e = u;
  if (id == ID_TRACKNUMBER && n <= 8) e->number = (int)uint_of(b, n);
  else if (id == ID_TRACKTYPE && n <= 8) e->type = (int)uint_of(b, n);
  else if (id == ID_CODECID) {
    size_t l = n < sizeof e->codec - 1 ? (size_t)n : sizeof e->codec - 1;
    memcpy(e->codec, b, l);
    e->codec[l] = 0;
  }
  else if (id == ID_CODECPRIVATE) { e->priv = b; e->priv_len = n; }
  else if (id == ID_ENCODINGS) e->encoded = 1;
  else if (id == ID_AUDIO) return children(m, e, b, n, audio_child);
  return MEDIA_OK;
}

static int tracks_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct mkv * k = u;
  struct entry e;
  int kind;
  if (id != ID_TRACKENTRY || k->track) return MEDIA_OK;
  memset(&e, 0, sizeof e);
  e.channels = 1;
  e.rate = 8000;
  if (children(m, &e, b, n, entry_child) != MEDIA_OK) return MEDIA_ERROR;
  if (e.type != 2 || e.number < 1) return MEDIA_OK;     /* not audio */
  if (!strcmp(e.codec, "A_OPUS")) kind = CODEC_OPUS;
  else if (!strcmp(e.codec, "A_VORBIS")) kind = CODEC_VORBIS;
  else if (!strcmp(e.codec, "A_AAC") || !strncmp(e.codec, "A_AAC/", 6)) kind = CODEC_AAC;
  else if (!strcmp(e.codec, "A_MPEG/L3")) kind = CODEC_MP3;
  else return MEDIA_OK;                         /* one we do not play: the next */
  if (e.encoded) return media_fail(m, "a Matroska track whose frames are compressed or encrypted");
  if (codec_open(m, &k->c, kind, e.priv, (size_t)e.priv_len, e.rate, e.channels) != MEDIA_OK) return MEDIA_ERROR;
  k->track = e.number;
  k->kind = kind;
  return MEDIA_OK;
}

/* a block's frames, in k's laces: MEDIA_OK (none if not our track's) */
static int block(struct media * m, struct mkv * k, size_t off, unsigned long long n)
{
  const unsigned char * b = source_at(m->src, off, (size_t)n);
  unsigned long long track;
  int a, lacing, count, i;
  size_t at, total;
  if (vint(b, (size_t)n, 0, &track, &a) <= 0 || n < (unsigned long long)a + 3) return media_fail(m, "a Matroska block cut short");
  k->laces = k->lace = 0;
  if ((int)track != k->track) return MEDIA_OK;
  lacing = (b[a + 2] >> 1) & 3;
  at = (size_t)a + 3;
  if (lacing == 0) {
    k->lace_at[0] = off + at;
    k->lace_len[0] = (size_t)n - at;
    k->laces = 1;
    return MEDIA_OK;
  }
  if (at >= n) return media_fail(m, "a Matroska block cut short");
  count = b[at++] + 1;
  total = 0;
  for (i = 0; i < count - 1; i++) {
    if (lacing == 1) {                          /* Xiph */
      size_t s = 0;
      while (at < n && b[at] == 255) { s += 255; at++; }
      if (at >= n) return media_fail(m, "a Matroska block's lacing cut short");
      k->lace_len[i] = s + b[at++];
    }
    else if (lacing == 3) {                     /* EBML: the first, then differences */
      unsigned long long v;
      int c;
      if (vint(b + at, (size_t)(n - at), 0, &v, &c) <= 0) return media_fail(m, "a Matroska block's lacing cut short");
      at += (size_t)c;
      if (i == 0) k->lace_len[0] = (size_t)v;
      else {
        long long d = (long long)v - ((1ll << (7 * c - 1)) - 1);
        if ((long long)k->lace_len[i - 1] + d < 0) return media_fail(m, "a Matroska block's lacing is wrong");
        k->lace_len[i] = (size_t)((long long)k->lace_len[i - 1] + d);
      }
    }
    total += k->lace_len[i];
  }
  if (total > n - at) return media_fail(m, "a Matroska block's lacing is wrong");
  if (lacing == 2) {                            /* fixed */
    if ((n - at) % (unsigned long long)count) return media_fail(m, "a Matroska block's lacing is wrong");
    for (i = 0; i < count; i++) k->lace_len[i] = (size_t)((n - at) / (unsigned long long)count);
  }
  else k->lace_len[count - 1] = (size_t)(n - at) - total;
  for (i = 0; i < count; i++) {
    k->lace_at[i] = off + at;
    at += k->lace_len[i];
  }
  k->laces = count;
  return MEDIA_OK;
}

static int group_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct mkv * k = u;
  if (id == ID_BLOCK) return block(m, k, (size_t)(b - m->src->buf) + m->src->base, n);
  if (id == ID_DISCARD && n >= 1 && n <= 8) {
    long long v = (long long)uint_of(b, n);
    if (n < 8 && (v >> (8 * n - 1)) & 1) v -= 1ll << (8 * n);   /* signed */
    k->discard = v;
  }
  return MEDIA_OK;
}

/* the next element: entered (Segment, Cluster), read whole (Info, Tracks,
   blocks), or skipped. MEDIA_OK, MEDIA_MORE, MEDIA_END, MEDIA_ERROR */
static int step(struct media * m, struct mkv * k)
{
  unsigned long long id, size;
  size_t data;
  const unsigned char * b;
  int r = head(m, k->at, &id, &size, &data);
  if (r == 0) return m->src->ended && source_avail(m->src, k->at) < 12 ? MEDIA_END : MEDIA_MORE;
  if (r < 0) return media_fail(m, "not a Matroska element");
  if (id == ID_SEGMENT || id == ID_CLUSTER) { k->at = data; return MEDIA_OK; }
  if (size == UNKNOWN) return media_fail(m, "a Matroska element of unknown size that mediad cannot skip");
  if (size > MEDIA_MAX_BYTES) return media_fail(m, "a Matroska element too large");
  if (id == ID_INFO || id == ID_TRACKS || id == ID_SIMPLEBLOCK || id == ID_BLOCKGROUP || id == ID_EBML) {
    if (!(b = source_at(m->src, data, (size_t)size))) return m->src->ended ? MEDIA_END : MEDIA_MORE;
    if (id == ID_INFO) r = children(m, k, b, size, info_child);
    else if (id == ID_TRACKS) r = children(m, k, b, size, tracks_child);
    else if (id == ID_SIMPLEBLOCK) r = k->track ? block(m, k, data, size) : MEDIA_OK;
    else if (id == ID_BLOCKGROUP) { k->discard = 0; r = k->track ? children(m, k, b, size, group_child) : MEDIA_OK; }
    else r = MEDIA_OK;
    if (r != MEDIA_OK) return r;
  }
  k->at = data + (size_t)size;
  return MEDIA_OK;
}

static int mkv_open(struct media * m)
{
  struct mkv * k = m->st;
  int r;
  if (!k) {
    const unsigned char * b = source_at(m->src, 0, 4);
    if (!b) return MEDIA_MORE;
    if (memcmp(b, "\x1A\x45\xDF\xA3", 4)) return media_fail(m, "not a Matroska file");
    k = m->st = calloc(1, sizeof *k);
    if (!k) return media_fail(m, "mediad: out of memory");
    k->timescale = 1000000;
  }
  while (!k->track) {
    if ((r = step(m, k)) == MEDIA_END) return media_fail(m, "no Opus, Vorbis, AAC or MP3 track in the Matroska file");
    if (r != MEDIA_OK) return r;
    if (k->laces) k->laces = 0;                 /* before Tracks: no track's */
  }
  m->rate = k->c.rate;
  m->channels = k->c.channels;
  m->codec = k->c.name;
  m->skip = k->c.preskip;
  if (k->duration > 0)
    m->duration = (long long)(k->duration * (double)k->timescale * m->rate / 1e9 + 0.5);
  return MEDIA_OK;
}

static int mkv_decode(struct media * m)
{
  struct mkv * k = m->st;
  int r, before;
  while (k->lace >= k->laces) {
    if ((r = step(m, k)) != MEDIA_OK) return r;
  }
  before = m->pcm_len;
  r = k->c.decode(m, &k->c, source_at(m->src, k->lace_at[k->lace], k->lace_len[k->lace]), k->lace_len[k->lace]);
  if (++k->lace == k->laces && k->discard > 0) {
    /* the block's last frames are padding (DiscardPadding) */
    long long d = k->discard * m->rate / 1000000000;
    if (d > m->pcm_len - before) d = m->pcm_len - before;
    m->pcm_len -= (int)d;
    m->decoded -= d;
    k->discard = 0;
  }
  return r;
}

static void mkv_close(struct media * m)
{
  struct mkv * k = m->st;
  if (!k) return;
  if (k->c.close) k->c.close(&k->c);
  free(k);
}

const struct format format_mkv = { "webm", mkv_open, mkv_decode, mkv_close };
