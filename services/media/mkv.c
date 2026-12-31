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
 * Opus, Vorbis, AAC or MP3 is played; the first video track that is VP8,
 * VP9, AV1 or H.264 is read by a reader of its own (V1: the same steps,
 * its own place in the file), its blocks the video's packets.
 */

#include <stdlib.h>
#include <string.h>
#include "media.h"

#define ID_EBML          0x1A45DFA3
#define ID_DOCTYPE       0x4282
#define ID_SEGMENT       0x18538067
#define ID_INFO          0x1549A966
#define ID_TITLE         0x7BA9
#define ID_TAGS          0x1254C367
#define ID_TAG           0x7373
#define ID_SIMPLETAG     0x67C8
#define ID_TAGNAME       0x45A3
#define ID_TAGSTRING     0x4487
#define ID_TIMESCALE     0x2AD7B1
#define ID_DURATION      0x4489
#define ID_TRACKS        0x1654AE6B
#define ID_TRACKENTRY    0xAE
#define ID_TRACKNUMBER   0xD7
#define ID_TRACKTYPE     0x83
#define ID_CODECID       0x86
#define ID_CODECPRIVATE  0x63A2
#define ID_ENCODINGS     0x6D80
#define ID_CODECDELAY    0x56AA
#define ID_AUDIO         0xE1
#define ID_FREQUENCY     0xB5
#define ID_CHANNELS      0x9F
#define ID_CLUSTER       0x1F43B675
#define ID_TIMESTAMP     0xE7
#define ID_SIMPLEBLOCK   0xA3
#define ID_BLOCKGROUP    0xA0
#define ID_BLOCK         0xA1
#define ID_DISCARD       0x75A2
#define ID_REFERENCE     0xFB
#define ID_VIDEO         0xE0
#define ID_PIXELWIDTH    0xB0
#define ID_PIXELHEIGHT   0xBA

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
  size_t first_cluster;        /* where the first Cluster is (0: not yet) */
  const unsigned char * group; /* a BlockGroup read: its bytes, and where they are */
  size_t group_at;
  unsigned long long cluster_ts;/* the Cluster's time, in ticks */
  long long block_ts;          /* the block's */
  unsigned long long delay;    /* the track's CodecDelay, ns: the time
                                  its blocks' timestamps count before 0 */
  int key;                     /* the block is a key frame */
  int ref;                     /* its BlockGroup has a ReferenceBlock */
  int tracks_read;             /* Tracks has been read */
  /* the video track (0: none), its reader (its own struct mkv: its place,
     its blocks), its CodecPrivate (a copy) */
  int vtrack;
  struct mkv * v;
  unsigned char * vpriv;
  /* a long file's seek (choice 13): its Clusters searched by halves of
     the range [lo, hi), by their times */
  long long seek_frame;
  size_t lo, hi, try_at;
  int tries;
};

/* where a reader still needs bytes from: its block's frames, else its next element */
static size_t reader_place(const struct mkv * k)
{
  return k->lace < k->laces ? k->lace_at[k->lace] : k->at;
}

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
  else if (id == ID_TITLE) media_tag(m, TAG_TITLE, (const char *)b, (size_t)n);
  return MEDIA_OK;
}

/* Tags (Orpheus 2): each SimpleTag's name and string; TITLE, ARTIST, ALBUM */
struct simple { const unsigned char * name, * value; unsigned long long nlen, vlen; };

static int simple_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct simple * t = u;
  (void)m;
  if (id == ID_TAGNAME) { t->name = b; t->nlen = n; }
  else if (id == ID_TAGSTRING) { t->value = b; t->vlen = n; }
  return MEDIA_OK;
}

static int tag_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct simple t;
  if (id == ID_TAG) return children(m, u, b, n, tag_child);
  if (id != ID_SIMPLETAG) return MEDIA_OK;
  memset(&t, 0, sizeof t);
  if (children(m, &t, b, n, simple_child) != MEDIA_OK || !t.name || !t.value) return MEDIA_OK;
  if (t.nlen == 5 && !memcmp(t.name, "TITLE", 5)) media_tag(m, TAG_TITLE, (const char *)t.value, (size_t)t.vlen);
  else if (t.nlen == 6 && !memcmp(t.name, "ARTIST", 6)) media_tag(m, TAG_ARTIST, (const char *)t.value, (size_t)t.vlen);
  else if (t.nlen == 5 && !memcmp(t.name, "ALBUM", 5)) media_tag(m, TAG_ALBUM, (const char *)t.value, (size_t)t.vlen);
  return MEDIA_OK;
}

struct entry {
  int number, type, rate, channels, encoded, width, height;
  unsigned long long delay;    /* CodecDelay, ns */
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

static int video_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct entry * e = u;
  (void)m;
  if (id == ID_PIXELWIDTH && n <= 8) e->width = (int)uint_of(b, n);
  else if (id == ID_PIXELHEIGHT && n <= 8) e->height = (int)uint_of(b, n);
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
  else if (id == ID_CODECDELAY && n <= 8) e->delay = uint_of(b, n);
  else if (id == ID_AUDIO) return children(m, e, b, n, audio_child);
  else if (id == ID_VIDEO) return children(m, e, b, n, video_child);
  return MEDIA_OK;
}

/* a video track (V1): the first that is VP8, VP9, AV1, H.264 or HEVC */
static int video_track(struct media * m, struct mkv * k, const struct entry * e)
{
  int kind;
  if (!strcmp(e->codec, "V_VP8")) kind = VCODEC_VP8;
  else if (!strcmp(e->codec, "V_VP9")) kind = VCODEC_VP9;
  else if (!strcmp(e->codec, "V_AV1")) kind = VCODEC_AV1;
  else if (!strcmp(e->codec, "V_MPEG4/ISO/AVC")) kind = VCODEC_H264;
  else if (!strcmp(e->codec, "V_MPEGH/ISO/HEVC")) kind = VCODEC_HEVC;
  else return MEDIA_OK;                         /* one we do not play: the next */
  if (e->encoded) return MEDIA_OK;
  if (e->priv_len > (1u << 20)) return media_fail(m, "a Matroska video track's CodecPrivate is too large");
  if (e->priv_len) {
    if (!(k->vpriv = malloc((size_t)e->priv_len))) return media_fail(m, "mediad: out of memory");
    memcpy(k->vpriv, e->priv, (size_t)e->priv_len);
  }
  k->vtrack = e->number;
  m->vcodec = kind;
  m->vwidth = e->width;
  m->vheight = e->height;
  m->vconfig = k->vpriv;
  m->vconfig_len = (size_t)e->priv_len;
  return MEDIA_OK;
}

static int tracks_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct mkv * k = u;
  struct entry e;
  int kind;
  if (id != ID_TRACKENTRY || (k->track && k->vtrack)) return MEDIA_OK;
  memset(&e, 0, sizeof e);
  e.channels = 1;
  e.rate = 8000;
  if (children(m, &e, b, n, entry_child) != MEDIA_OK) return MEDIA_ERROR;
  if (e.number < 1) return MEDIA_OK;
  if (e.type == 1) return k->vtrack ? MEDIA_OK : video_track(m, k, &e);
  if (e.type != 2 || k->track) return MEDIA_OK;         /* not audio */
  if (!strcmp(e.codec, "A_OPUS")) kind = CODEC_OPUS;
  else if (!strcmp(e.codec, "A_VORBIS")) kind = CODEC_VORBIS;
  else if (!strcmp(e.codec, "A_AAC") || !strncmp(e.codec, "A_AAC/", 6)) kind = CODEC_AAC;
  else if (!strcmp(e.codec, "A_MPEG/L3")) kind = CODEC_MP3;
  else return MEDIA_OK;                         /* one we do not play: the next */
  if (e.encoded) return media_fail(m, "a Matroska track whose frames are compressed or encrypted");
  if (codec_open(m, &k->c, kind, e.priv, (size_t)e.priv_len, e.rate, e.channels) != MEDIA_OK) return MEDIA_ERROR;
  k->track = e.number;
  k->kind = kind;
  k->delay = e.delay;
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
  k->block_ts = (long long)k->cluster_ts + (short)(b[a] << 8 | b[a + 1]);
  k->key = (b[a + 2] & 0x80) != 0;             /* (a SimpleBlock's flag) */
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
  if (id == ID_BLOCK) {
    int r = block(m, k, k->group_at + (size_t)(b - k->group), n);
    k->key = !k->ref;                           /* (a Block: one without references) */
    return r;
  }

  if (id == ID_DISCARD && n >= 1 && n <= 8) {
    long long v = (long long)uint_of(b, n);
    if (n < 8 && (v >> (8 * n - 1)) & 1) v -= 1ll << (8 * n);   /* signed */
    k->discard = v;
  }
  return MEDIA_OK;
}

static int ref_child(struct media * m, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  (void)m; (void)b; (void)n;
  if (id == ID_REFERENCE) ((struct mkv *)u)->ref = 1;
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
  /* (its bytes gone, or elsewhere: wanted there) */
  if (r == 0 && source_want_range(m->src, k->at, 12)) return MEDIA_MORE;
  if (r == 0) return m->src->ended && source_avail(m->src, k->at) < 12 ? MEDIA_END : MEDIA_MORE;
  if (r < 0) return media_fail(m, "not a Matroska element");
  if (id == ID_CLUSTER && !k->first_cluster) k->first_cluster = k->at;
  if (id == ID_SEGMENT || id == ID_CLUSTER) { k->at = data; return MEDIA_OK; }
  if (size == UNKNOWN) return media_fail(m, "a Matroska element of unknown size that mediad cannot skip");
  if (size > MEDIA_MAX_BYTES) return media_fail(m, "a Matroska element too large");
  if (id == ID_INFO || id == ID_TRACKS || id == ID_SIMPLEBLOCK || id == ID_BLOCKGROUP || id == ID_EBML || id == ID_TAGS ||
      id == ID_TIMESTAMP) {
    if (!(b = source_at(m->src, data, (size_t)size))) {
      if (source_want_range(m->src, k->at, data - k->at + (size_t)size)) return MEDIA_MORE;
      return m->src->ended ? MEDIA_END : MEDIA_MORE;
    }
    r = MEDIA_OK;
    if (id == ID_TIMESTAMP) { if (size >= 1 && size <= 8) k->cluster_ts = uint_of(b, size); }
    else if (id == ID_INFO) r = children(m, k, b, size, info_child);
    else if (id == ID_TAGS) r = children(m, k, b, size, tag_child);
    else if (id == ID_TRACKS) { r = children(m, k, b, size, tracks_child); k->tracks_read = 1; }
    else if (id == ID_SIMPLEBLOCK) r = k->track ? block(m, k, data, size) : MEDIA_OK;
    else if (id == ID_BLOCKGROUP) {
      k->discard = 0;
      /* (a ReferenceBlock may follow the Block: a group is read twice,
         its references first) */
      k->ref = 0;
      if (k->track) r = children(m, k, b, size, ref_child);
      k->group = b;
      k->group_at = data;
      if (r == MEDIA_OK && k->track) r = children(m, k, b, size, group_child);
    }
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
    k->seek_frame = -1;
  }
  while (!k->tracks_read) {
    if ((r = step(m, k)) == MEDIA_END) break;
    if (r != MEDIA_OK) return r;
    if (k->laces) k->laces = 0;                 /* before Tracks: no track's */
  }
  if (!k->track && !k->vtrack) return media_fail(m, "no Opus, Vorbis, AAC or MP3 track, nor VP8, VP9, AV1, H.264 or HEVC, in the Matroska file");
  if (k->vtrack) {                              /* the video's reader: from here */
    if (!(k->v = calloc(1, sizeof *k->v))) return media_fail(m, "mediad: out of memory");
    k->v->at = k->at;
    k->v->timescale = k->timescale;
    k->v->track = k->vtrack;
    k->v->tracks_read = 1;
    k->v->vtrack = -1;
  }
  if (!k->track) {                              /* (a video without sound: its
                                                   timeline in ms, a "frame" each) */
    m->rate = 1000;
    if (k->duration > 0) m->duration = (long long)(k->duration * (double)k->timescale / 1e6 + 0.5);
    return MEDIA_OK;
  }
  m->rate = k->c.rate;
  m->channels = k->c.channels;
  m->codec = k->c.name;
  m->skip = k->c.preskip;
  if (k->duration > 0)
    m->duration = (long long)(k->duration * (double)k->timescale * m->rate / 1e9 + 0.5);
  return MEDIA_OK;
}

static long long ticks_frames(const struct media * m, const struct mkv * k, long long t)
{
  return (long long)((double)t * (double)k->timescale * m->rate / 1e9 + 0.5);
}

/* the frames the blocks' timestamps count before the timeline's 0: the
   track's CodecDelay (Opus's pre-skip, Vorbis's, AAC's priming) if it
   says, else the pre-skip; FAAD2's lag if more. (Timestamps are in
   ticks, a millisecond as muxers write them: a seek is that exact) */
static long long lead(const struct media * m, const struct mkv * k)
{
  long long d = k->delay ? (long long)((double)k->delay * m->rate / 1e9 + 0.5) : m->skip0;
  return d > k->c.lag ? d : k->c.lag;
}

/* a Cluster's time, from its Timestamp (its first child, as muxers write
   it): 1, 0 (not here yet), -1 (none) */
static int cluster_time(struct media * m, size_t data, unsigned long long * ts)
{
  unsigned long long id, size;
  size_t at;
  const unsigned char * b;
  int r = head(m, data, &id, &size, &at);
  if (r <= 0) return r;
  if (id != ID_TIMESTAMP || size < 1 || size > 8) return -1;
  if (!(b = source_at(m->src, at, (size_t)size))) return 0;
  *ts = uint_of(b, size);
  return 1;
}

/* the Clusters held, from the first: the last that starts before the
   frame, less a pre-roll, is read from; once the bytes past the frame
   have come */
/* the Clusters from at (a Cluster's start, or the first), walked: the
   last that starts before the frame less roll (*found); 1 once one past
   it is seen */
static int walk(struct media * m, struct mkv * k, size_t at, long long frame, long long roll, size_t * found)
{
  int past = 0;
  for (;;) {
    unsigned long long id, size, ts = 0;
    size_t data;
    int r = head(m, at, &id, &size, &data);
    if (r <= 0) break;
    if (id == ID_CLUSTER) {
      if ((r = cluster_time(m, data, &ts)) == 0) break;
      if (r > 0 && ticks_frames(m, k, (long long)ts) - lead(m, k) > frame - roll) {
        if (*found == (size_t)-1) *found = at;  /* the first: from it */
        past = 1;
        break;
      }
      *found = at;
    }
    else if (id == ID_SEGMENT) { at = data; continue; }
    if (size == UNKNOWN) {                      /* a live Cluster: its children */
      size_t c = data;
      unsigned long long cid, csize;
      size_t cdata;
      while (head(m, c, &cid, &csize, &cdata) == 1 && cid != ID_CLUSTER && csize != UNKNOWN) c = cdata + (size_t)csize;
      if (c == data) break;
      at = c;
    }
    else at = data + (size_t)size;
  }
  return past;
}

/* the readers from a Cluster's start */
static int mkv_place(struct media * m, struct mkv * k, size_t found)
{
  k->at = found;
  k->laces = k->lace = 0;
  k->seek_frame = -1;
  if (k->c.reset) k->c.reset(&k->c);
  if (k->v) { k->v->at = found; k->v->laces = k->v->lace = 0; }   /* (the video from there too) */
  source_want(m->src, found);
  return MEDIA_OK;
}

static int mkv_seek(struct media * m, long long frame, size_t * need)
{
  struct mkv * k = m->st;
  struct source * src = m->src;
  size_t at = k->first_cluster ? k->first_cluster : k->at, found = (size_t)-1, avail;
  /* the pre-roll: Opus's 80 ms; for the others a block or two, which a
     decoder reset primes itself with (Vorbis, FAAD2: none out) */
  long long roll = (k->kind == CODEC_OPUS ? 80 : 100) * (long long)m->rate / 1000;
  int past;
  (void)need;
  /* (the Clusters held from the first: walked) */
  if (!src->jumps || !src->eof_known || at >= src->eof || source_at(src, at, src->eof - at)) {
    past = walk(m, k, at, frame, roll, &found);
    if (!past && !src->ended) return MEDIA_MORE;
    if (found == (size_t)-1) return MEDIA_OK;   /* no Cluster: nothing to play */
    return mkv_place(m, k, found);
  }
  /* a long file's, its Clusters not all held: by halves of the range,
     by the times of the Clusters found, then walked from the range's start */
  if (k->seek_frame != frame) {
    k->seek_frame = frame;
    k->lo = at;
    k->hi = src->eof;
    k->tries = 0;
    k->try_at = m->duration > 0 ? at + (size_t)((double)(src->eof - at) * ((double)frame / (double)m->duration)) : at;
  }
  if (k->hi - k->lo <= (1u << 20) || k->tries >= 16) {
    source_want(src, k->lo);
    avail = source_avail(src, k->lo);
    if (avail < k->hi - k->lo + (256u << 10) && k->lo + avail < src->eof) return MEDIA_MORE;
    walk(m, k, k->lo, frame, roll, &found);
    return mkv_place(m, k, found != (size_t)-1 ? found : k->lo);
  }
  if (k->try_at <= k->lo || k->try_at >= k->hi) k->try_at = k->lo + (k->hi - k->lo) / 2;
  source_want(src, k->try_at);
  avail = source_avail(src, k->try_at);
  if (avail < (256u << 10) && k->try_at + avail < src->eof) return MEDIA_MORE;
  {
    const unsigned char * b = source_at(src, k->try_at, avail);
    size_t i;
    long long t = -1;
    k->tries++;
    for (i = 0; b && i + 4 <= avail; i++) {
      unsigned long long id, size, ts;
      size_t data;
      if (b[i] != 0x1F || b[i + 1] != 0x43 || b[i + 2] != 0xB6 || b[i + 3] != 0x75) continue;
      if (head(m, k->try_at + i, &id, &size, &data) != 1 || id != ID_CLUSTER) continue;
      if (cluster_time(m, data, &ts) != 1) continue;
      t = ticks_frames(m, k, (long long)ts) - lead(m, k);
      if (t > frame - roll) k->hi = k->try_at;
      else k->lo = k->try_at + i;              /* (a Cluster's start) */
      break;
    }
    if (t < 0) k->hi = k->try_at;               /* (none found: before it) */
    k->try_at = k->lo + (k->hi - k->lo) / 2;
  }
  return MEDIA_MORE;
}

static int mkv_decode(struct media * m)
{
  struct mkv * k = m->st;
  int r, before;
  if (!k->track) return MEDIA_END;              /* (no sound) */
  source_keep(m->src, 0, reader_place(k));
  while (k->lace >= k->laces) {
    if ((r = step(m, k)) != MEDIA_OK) return r;
  }
  before = m->pcm_len;
  /* (a seek's blocks: each where its time says, as a decoder reset gives
     none for its first) */
  if (k->lace == 0 && m->target >= 0) media_at(m, ticks_frames(m, k, k->block_ts) - lead(m, k));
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

/* the video's next packet: its reader's next block of the video track
   (a lace each) */
static int mkv_video(struct media * m, struct vpacket * p)
{
  struct mkv * k = m->st, * v = k ? k->v : NULL;
  int r;
  if (!v) return MEDIA_END;
  source_keep(m->src, 1, reader_place(v));
  while (v->lace >= v->laces) {
    if ((r = step(m, v)) != MEDIA_OK) {
      if (r == MEDIA_MORE && m->src->ended) return MEDIA_END;
      return r;
    }
  }
  p->len = v->lace_len[v->lace];
  if (!(p->data = source_at(m->src, v->lace_at[v->lace], p->len))) return media_fail(m, "a Matroska block gone");
  p->pts = (long long)((double)v->block_ts * (double)k->timescale / 1000.0);
  p->key = v->key && v->lace == 0;
  v->lace++;
  return MEDIA_OK;
}

static void mkv_close(struct media * m)
{
  struct mkv * k = m->st;
  if (!k) return;
  if (k->c.close) k->c.close(&k->c);
  free(k->v);
  free(k->vpriv);
  free(k);
}

const struct format format_mkv = { "webm", mkv_open, mkv_decode, mkv_close, mkv_seek, mkv_video };
