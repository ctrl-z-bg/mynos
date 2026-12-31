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
 * mse.c: Media Source Extensions' byte streams and track buffers
 * (W3C Media Source Extensions, 3.5; the WebM and ISO BMFF byte stream
 * formats), mediad's (doc/decisions/media.md, choice 7).
 *
 * A MediaSource (struct msrc) has SourceBuffers (struct sbuf). Bytes
 * appended to one go to its input buffer; the segment parser loop takes
 * initialization segments (WebM: the EBML header, the Segment's Info and
 * Tracks; ISO BMFF: ftyp and moov) and media segments (a Cluster; a moof
 * and its mdat) out of it as they are whole, and their coded frames go
 * through the coded frame processing into the track buffers (one for
 * each audio and video track): times in microseconds (a frame's start
 * and end from its container's ticks, so that frames next to each other
 * meet), the timestamp offset, the append window, the random access
 * points, the frames they overlap removed with those that depend on
 * them. A track buffer keeps its frames in decode order.
 *
 * WebM's blocks have no duration: a frame's is the next frame's start
 * (of its track) less its own; the last of a cluster gets its track's
 * DefaultDuration, an Opus packet's own, or the longest seen.
 */

#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include "mse.h"
#include "vcodec.h"

#ifndef MEDIA_PATENTED
#define MEDIA_PATENTED 1
#endif

#define UNSET LLONG_MIN                  /* a time not set */
#define INF   LLONG_MAX                  /* +Infinity */
#define MAX_TRACKS 4
#define MAX_SB 8
#define MAX_MS 64
#define MAX_CONFIGS 16                   /* a track's configurations kept */

/* a track's configuration (its codec's, as an initialization segment
   says it): those of later initialization segments kept too, each frame
   naming the one it was coded with */
struct mconfig {
  int codec;                             /* CODEC_* (audio), VCODEC_* (video) */
  unsigned char * data;
  size_t len;
  int rate, channels, width, height;
};

struct mframe {
  long long pts, dts, dur;               /* microseconds */
  unsigned char * data;
  unsigned int len;
  unsigned char key, cfg;                /* a random access point; its configuration */
};

struct mtrack {                          /* a track as initialization segments say */
  int id;                                /* WebM's TrackNumber, ISO BMFF's track_ID */
  int kind;                              /* 'a', 'v' */
  char lang[8];                          /* its language (ISO 639-2), "" none said */
  long long scale;                       /* ISO BMFF: its ticks a second */
  long long default_dur;                 /* WebM: DefaultDuration (µs), 0 */
  unsigned int trex_dur, trex_size, trex_flags;   /* ISO BMFF's defaults */
  long long next_dts;                    /* ISO BMFF: the next fragment's decode time (ticks) without tfdt */
  long long edit;                        /* ISO BMFF: a video's edit list start (ticks): taken off its times */
  long long shift;                       /* ISO BMFF: leading empty edits (µs): added to them */
  struct mconfig cfg[MAX_CONFIGS];
  int ncfg;
};

struct tbuf {                            /* a track buffer */
  struct mtrack t;
  struct mframe * f;                     /* decode order */
  int n, cap;
  long long last_dts, last_dur, highest_end;
  int need_rap;
  size_t bytes;
  /* WebM: a frame held until the next of its track gives its duration */
  struct mframe pend;
  int has_pend;
  long long max_dur;
};

enum { WAITING, PARSING_INIT, PARSING_MEDIA };

struct sbuf {
  int id;
  struct msrc * ms;
  int webm;                              /* else ISO BMFF, or raw's */
  /* MPEG audio ('m') or ADTS ('a') frames (their byte stream formats):
     no timestamps (the generate timestamps flag), metadata skipped */
  int raw;
  unsigned long long skip_left;          /* (a metadata frame's bytes still to come) */
  int audio_only;
  unsigned char * in;                    /* the input buffer */
  size_t in_len, in_cap;
  unsigned long long consumed;           /* bytes taken from its start, ever (ISO BMFF's offsets) */
  int state;
  int first_init;
  struct tbuf tb[MAX_TRACKS];
  int ntb;
  /* every track number of the last WebM initialization segment (its
     subtitles' too: their blocks skipped, another's an error) */
  int ids[16], nids;
  long long ts_offset, win_start, win_end;
  int sequence, offset_changed;
  long long group_start, group_end;
  size_t quota, bytes;
  int inits;                             /* initialization segments in this append */
  char tracks_desc[256];                 /* the last one's tracks, for the page */
  long long init_duration;               /* its duration: UNSET none, INF unknown */
  char err[120];
  /* WebM */
  long long tc_scale;                    /* TimecodeScale, ns */
  double info_duration;                  /* in its ticks, < 0 none */
  int in_cluster;
  long long cluster_left;                /* bytes of the cluster still to come, -1 unknown */
  long long cluster_tc;
  /* ISO BMFF: a moof waiting for its mdat */
  unsigned char * moof;
  size_t moof_len;
  unsigned long long moof_at;            /* its offset in the stream */
  unsigned int movie_scale;
  unsigned long long movie_dur;
};

struct msrc {
  int id, owner, group;
  long long duration;                    /* UNSET (NaN), INF, or µs */
  int ended;
  int ready;                             /* the page's element at HAVE_METADATA: its tracks chosen then */
  struct sbuf * sb[MAX_SB];
  int nsb;
  struct media * playing;                /* a session's media attached (format_mse) */
};

static struct msrc * sources[MAX_MS];
static int next_id = 1;

/* ---- bytes ---- */

static unsigned int u16(const unsigned char * p) { return p[0] << 8 | p[1]; }
static unsigned int u32(const unsigned char * p) { return (unsigned int)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }
static unsigned long long u64(const unsigned char * p) { return (unsigned long long)u32(p) << 32 | u32(p + 4); }
#define T(a, b, c, d) ((unsigned int)(a) << 24 | (b) << 16 | (c) << 8 | (d))

static int sb_fail(struct sbuf * s, const char * why)
{
  snprintf(s->err, sizeof s->err, "decode: %s", why);
  return -1;
}

/* ticks of a timescale to microseconds */
static long long us_of(long long t, long long scale)
{
  if (scale <= 0) return 0;
  if (t >= 0) return (long long)(((unsigned long long)t * 1000000ull + (unsigned long long)scale / 2) / (unsigned long long)scale);
  return -us_of(-t, scale);
}

/* ---- the track buffers ---- */

static void frame_free(struct mframe * f) { free(f->data); f->data = NULL; }

static struct tbuf * track(struct sbuf * s, int id)
{
  int i;
  for (i = 0; i < s->ntb; i++) if (s->tb[i].t.id == id) return &s->tb[i];
  return NULL;
}

/* the frames of a track buffer marked (dur < 0 after mark) removed */
static void sweep(struct sbuf * s, struct tbuf * b)
{
  int i, j = 0;
  for (i = 0; i < b->n; i++) {
    if (b->f[i].dur == -1) { b->bytes -= b->f[i].len; s->bytes -= b->f[i].len; frame_free(&b->f[i]); continue; }
    b->f[j++] = b->f[i];
  }
  b->n = j;
}

/* the frames marked, and those decoded after them up to the next random
   access point (their decoding dependencies), removed */
static void remove_marked(struct sbuf * s, struct tbuf * b)
{
  int i, gone = 0;
  for (i = 0; i < b->n; i++) {
    if (b->f[i].dur == -1) { gone = 1; continue; }
    if (b->f[i].key) gone = 0;
    else if (gone) b->f[i].dur = -1;
  }
  sweep(s, b);
}

/* a frame into its track buffer, in decode order (after those of the
   same decode time) */
static int insert(struct sbuf * s, struct tbuf * b, struct mframe * f)
{
  int lo = 0, hi = b->n;
  if (b->n == b->cap) {
    int cap = b->cap ? b->cap * 2 : 256;
    struct mframe * n = realloc(b->f, (size_t)cap * sizeof *n);
    if (!n) return -1;
    b->f = n;
    b->cap = cap;
  }
  while (lo < hi) {
    int mid = (lo + hi) / 2;
    if (b->f[mid].dts <= f->dts) lo = mid + 1; else hi = mid;
  }
  memmove(b->f + lo + 1, b->f + lo, (size_t)(b->n - lo) * sizeof *f);
  b->f[lo] = *f;
  b->n++;
  b->bytes += f->len;
  s->bytes += f->len;
  return 0;
}

/* the coded frame processing (MSE 3.5.8) of one frame of track b; f's
   data is taken (freed if the frame is dropped) */
static int coded_frame(struct sbuf * s, struct tbuf * b, struct mframe * f)
{
  long long pts, dts, end;
  int i;
  for (;;) {
    pts = f->pts; dts = f->dts;
    /* sequence mode: a coded frame group's start where it is told */
    if (s->sequence && s->group_start != UNSET) {
      s->ts_offset = s->group_start - pts;
      s->offset_changed = 1;
      s->group_end = s->group_start;
      for (i = 0; i < s->ntb; i++) s->tb[i].need_rap = 1;
      s->group_start = UNSET;
    }
    if (s->ts_offset) { pts += s->ts_offset; dts += s->ts_offset; }
    /* a discontinuity: decoding backwards, or a gap of two frames */
    if (b->last_dts != UNSET && (dts < b->last_dts || dts - b->last_dts > 2 * b->last_dur)) {
      if (!s->sequence) s->group_end = pts;
      else s->group_start = s->group_end;
      for (i = 0; i < s->ntb; i++) {
        s->tb[i].last_dts = UNSET;
        s->tb[i].last_dur = UNSET;
        s->tb[i].highest_end = UNSET;
        s->tb[i].need_rap = 1;
      }
      continue;
    }
    break;
  }
  end = pts + f->dur;
  /* the append window; a random access point needed */
  if (pts < s->win_start || (s->win_end != INF && end > s->win_end)) { b->need_rap = 1; frame_free(f); return 0; }
  if (b->need_rap) {
    if (!f->key) { frame_free(f); return 0; }
    b->need_rap = 0;
  }
  /* a frame overlapped at the start of a coded frame group: the one
     starting where this one does */
  if (b->last_dts == UNSET)
    for (i = 0; i < b->n; i++)
      if (b->f[i].pts <= pts && pts < b->f[i].pts + b->f[i].dur && b->t.kind == 'v' && pts < b->f[i].pts + 1)
        b->f[i].dur = -1;
  /* the frames this one's interval covers */
  for (i = 0; i < b->n; i++) {
    struct mframe * x = &b->f[i];
    if (x->dur == -1) continue;
    if (b->highest_end == UNSET) { if (x->pts >= pts && x->pts < end) x->dur = -1; }
    else if (b->highest_end <= pts) { if (x->pts >= b->highest_end && x->pts < end) x->dur = -1; }
  }
  remove_marked(s, b);
  f->pts = pts;
  f->dts = dts;
  if (insert(s, b, f) < 0) { frame_free(f); return sb_fail(s, "out of memory"); }
  b->last_dts = dts;
  b->last_dur = f->dur;
  if (b->highest_end == UNSET || end > b->highest_end) b->highest_end = end;
  if (s->group_end == UNSET || end > s->group_end) s->group_end = end;
  /* (the generate timestamps flag: the next frame after this one) */
  if (s->raw) { s->ts_offset = end; s->offset_changed = 1; }
  return 0;
}

/* ---- ranges ---- */

struct span { long long a, b; };

static int span_cmp(const void * x, const void * y)
{
  const struct span * p = x, * q = y;
  return p->a < q->a ? -1 : p->a > q->a;
}

/* a track buffer's ranges: frames apart by less than twice its longest
   frame one range (as browsers merge them: a WebM cluster's last frame's
   estimated duration a little short of the next one's start), their
   count, *out malloc'd */
static int track_ranges(const struct tbuf * b, struct span ** out)
{
  struct span * v;
  long long fudge = 1;
  int i, n = 0;
  *out = NULL;
  if (!b->n) return 0;
  if (!(v = malloc((size_t)b->n * sizeof *v))) return 0;
  for (i = 0; i < b->n; i++) {
    v[i].a = b->f[i].pts; v[i].b = b->f[i].pts + b->f[i].dur;
    if (2 * b->f[i].dur > fudge) fudge = 2 * b->f[i].dur;
  }
  if (fudge > 500000) fudge = 500000;
  qsort(v, (size_t)b->n, sizeof *v, span_cmp);
  for (i = 0; i < b->n; i++) {
    if (n && v[i].a <= v[n - 1].b + fudge) { if (v[i].b > v[n - 1].b) v[n - 1].b = v[i].b; }
    else v[n++] = v[i];
  }
  *out = v;
  return n;
}

/* the intersection of a and b, into a (its count) */
static int intersect(struct span * a, int na, const struct span * b, int nb)
{
  struct span * r = malloc((size_t)(na + nb + 1) * sizeof *r);
  int i = 0, j = 0, n = 0;
  if (!r) return 0;
  while (i < na && j < nb) {
    long long lo = a[i].a > b[j].a ? a[i].a : b[j].a, hi = a[i].b < b[j].b ? a[i].b : b[j].b;
    if (lo < hi) { r[n].a = lo; r[n].b = hi; n++; }
    if (a[i].b < b[j].b) i++; else j++;
  }
  memcpy(a, r, (size_t)n * sizeof *r);
  free(r);
  return n;
}

/* a SourceBuffer's buffered ranges (3.1: its track buffers' intersection;
   ended, each one's last range as far as the highest end): their count */
static int sb_ranges(const struct sbuf * s, struct span ** out)
{
  struct span * acc = NULL;
  long long highest = UNSET;
  int i, n = 0;
  *out = NULL;
  for (i = 0; i < s->ntb; i++) {
    struct span * r;
    int k = track_ranges(&s->tb[i], &r);
    if (k && r[k - 1].b > highest) highest = r[k - 1].b;
    if (i == 0) { acc = r; n = k; continue; }
    if (!acc) { free(r); continue; }
    acc = realloc(acc, (size_t)(n + k + 1) * sizeof *acc);
    if (!acc) { free(r); return 0; }
    n = intersect(acc, n, r, k);
    free(r);
  }
  if (s->ms->ended && s->ntb > 1 && highest != UNSET) {
    /* ended: the intersection of each track's ranges with its last one
       carried to the highest end */
    struct span * all = NULL;
    int na = 0;
    for (i = 0; i < s->ntb; i++) {
      struct span * r;
      int k = track_ranges(&s->tb[i], &r);
      if (k) r[k - 1].b = highest;
      if (i == 0) { all = r; na = k; continue; }
      if (!all) { free(r); continue; }
      all = realloc(all, (size_t)(na + k + 1) * sizeof *all);
      if (!all) { free(r); break; }
      na = intersect(all, na, r, k);
      free(r);
    }
    free(acc);
    acc = all;
    n = na;
  }
  *out = acc;
  return n;
}

/* ranges as an answer's blob: doubles (seconds), start and end each */
static int put_ranges(struct wa_out * o, const struct span * r, int n)
{
  double * d = malloc((size_t)(2 * n + 1) * sizeof *d);
  int i;
  if (!d) return -1;
  for (i = 0; i < n; i++) {
    d[2 * i] = r[i].a / 1e6;
    d[2 * i + 1] = r[i].b == INF ? HUGE_VAL : r[i].b / 1e6;
  }
  o->b[o->nb] = (char *)d;
  o->blen[o->nb] = (unsigned int)(2 * n * sizeof *d);
  o->nb++;
  return 0;
}

/* ---- the initialization segment received (3.5.7) ---- */

/* its tracks, as parsed (tracks: count, each's id, kind, configuration):
   the first: the track buffers made; later: the same tracks, their
   configurations kept (each frame after it coded with the new one) */
static int init_received(struct sbuf * s, struct mtrack * t, int n, long long duration)
{
  int i, j, audio = 0, video = 0;
  char * d = s->tracks_desc;
  for (i = 0; i < n; i++) {
    if (t[i].kind == 'a') audio++;
    else if (t[i].kind == 'v') video++;
  }
  if (!audio && !video) return sb_fail(s, "an initialization segment without audio or video");
  if (s->audio_only && video) return sb_fail(s, "video in a SourceBuffer made for audio");
  s->init_duration = duration;
  s->inits++;
  d[0] = 0;
  if (!s->first_init) {
    for (i = 0; i < n && s->ntb < MAX_TRACKS; i++) {
      struct tbuf * b;
      if (t[i].kind != 'a' && t[i].kind != 'v') continue;
      b = &s->tb[s->ntb++];
      memset(b, 0, sizeof *b);
      b->t = t[i];
      b->last_dts = b->last_dur = b->highest_end = UNSET;
      b->need_rap = 1;
    }
    s->first_init = 1;
  } else {
    int na = 0, nv = 0;
    for (i = 0; i < s->ntb; i++) { if (s->tb[i].t.kind == 'a') na++; else nv++; }
    if (na != audio || nv != video) return sb_fail(s, "an initialization segment with other tracks than the first");
    for (i = 0; i < n; i++) {
      struct tbuf * b = NULL;
      if (t[i].kind != 'a' && t[i].kind != 'v') continue;
      /* (one of a kind: matched by kind; else by its id) */
      for (j = 0; j < s->ntb; j++)
        if (s->tb[j].t.kind == t[i].kind && ((t[i].kind == 'a' ? audio : video) == 1 || s->tb[j].t.id == t[i].id)) { b = &s->tb[j]; break; }
      if (!b) return sb_fail(s, "an initialization segment's track not in the first");
      /* its new configuration, kept (the frames' own) */
      if (b->t.ncfg < MAX_CONFIGS && t[i].ncfg) {
        b->t.cfg[b->t.ncfg++] = t[i].cfg[0];
        t[i].cfg[0].data = NULL;
      }
      b->t.id = t[i].id;
      b->t.scale = t[i].scale;
      b->t.default_dur = t[i].default_dur;
      b->t.trex_dur = t[i].trex_dur; b->t.trex_size = t[i].trex_size; b->t.trex_flags = t[i].trex_flags;
      b->t.edit = t[i].edit;
      b->t.shift = t[i].shift;
      b->need_rap = 1;
    }
    for (i = 0; i < n; i++) free(t[i].cfg[0].data);
  }
  /* the tracks, for the page's audioTracks and videoTracks:
     kind,id,language,width,height;... */
  for (i = 0; i < s->ntb; i++) {
    size_t l = strlen(d);
    const struct mconfig * c = &s->tb[i].t.cfg[s->tb[i].t.ncfg ? s->tb[i].t.ncfg - 1 : 0];
    snprintf(d + l, sizeof s->tracks_desc - l, "%s%c,%d,%s,%d,%d", l ? ";" : "", s->tb[i].t.kind, s->tb[i].t.id,
             s->tb[i].t.lang[0] ? s->tb[i].t.lang : "und", s->tb[i].t.kind == 'v' ? c->width : 0,
             s->tb[i].t.kind == 'v' ? c->height : 0);
  }
  return 0;
}

/* ---- WebM (the WebM byte stream format) ---- */

#define ID_EBML          0x1A45DFA3u
#define ID_DOCTYPE       0x4282u
#define ID_SEGMENT       0x18538067u
#define ID_SEEKHEAD      0x114D9B74u
#define ID_INFO          0x1549A966u
#define ID_TIMESCALE     0x2AD7B1u
#define ID_DURATION      0x4489u
#define ID_TRACKS        0x1654AE6Bu
#define ID_TRACKENTRY    0xAEu
#define ID_TRACKNUMBER   0xD7u
#define ID_TRACKTYPE     0x83u
#define ID_CODECID       0x86u
#define ID_CODECPRIVATE  0x63A2u
#define ID_ENCODINGS     0x6D80u
#define ID_DEFAULTDUR    0x23E383u
#define ID_LANGUAGE      0x22B59Cu
#define ID_AUDIO         0xE1u
#define ID_FREQUENCY     0xB5u
#define ID_CHANNELS      0x9Fu
#define ID_VIDEO         0xE0u
#define ID_PIXELWIDTH    0xB0u
#define ID_PIXELHEIGHT   0xBAu
#define ID_CLUSTER       0x1F43B675u
#define ID_TIMECODE      0xE7u
#define ID_SIMPLEBLOCK   0xA3u
#define ID_BLOCKGROUP    0xA0u
#define ID_BLOCK         0xA1u
#define ID_BLOCKDURATION 0x9Bu
#define ID_REFERENCE     0xFBu
#define ID_CUES          0x1C53BB6Bu
#define ID_TAGS          0x1254C367u
#define ID_CHAPTERS      0x1043A770u
#define ID_ATTACHMENTS   0x1941A469u
#define ID_VOID          0xECu
#define ID_CRC32         0xBFu
#define UNKNOWN_SIZE     (~0ull)

/* an EBML variable-size integer: its length, 0 (not all there), -1 (bad) */
static int vint(const unsigned char * b, size_t n, int keep, unsigned long long * v)
{
  int i, size = 1;
  unsigned int mask = 0x80;
  if (n == 0) return 0;
  while (size <= 8 && !(b[0] & mask)) { mask >>= 1; size++; }
  if (size > 8) return -1;
  if ((size_t)size > n) return 0;
  *v = keep ? b[0] : b[0] & (mask - 1);
  for (i = 1; i < size; i++) *v = *v << 8 | b[i];
  if (!keep && *v == (1ull << (7 * size)) - 1) *v = UNKNOWN_SIZE;
  return size;
}

/* an element's head at b: its length (*id, *size), 0, -1 */
static int ehead(const unsigned char * b, size_t n, unsigned long long * id, unsigned long long * size)
{
  int a, c;
  if ((a = vint(b, n, 1, id)) <= 0) return a;
  if (a > 4) return -1;
  if ((c = vint(b + a, n - a, 0, size)) <= 0) return c;
  return a + c;
}

static unsigned long long euint(const unsigned char * b, unsigned long long n)
{
  unsigned long long v = 0;
  while (n--) v = v << 8 | *b++;
  return v;
}

static double efloat(const unsigned char * b, unsigned long long n)
{
  unsigned long long v = euint(b, n);
  if (n == 4) { unsigned int u = (unsigned int)v; float f; memcpy(&f, &u, 4); return f; }
  if (n == 8) { double d; memcpy(&d, &v, 8); return d; }
  return 0;
}

/* each child of a whole element [b, b + n) to f; -1 if malformed */
typedef int (*echild)(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n);
static int each(struct sbuf * s, void * u, const unsigned char * b, unsigned long long n, echild f)
{
  unsigned long long at = 0, id, size;
  int h;
  while (at < n) {
    if ((h = ehead(b + at, (size_t)(n - at), &id, &size)) <= 0 || size == UNKNOWN_SIZE || size > n - at - (unsigned)h)
      return sb_fail(s, "a WebM element cut short");
    if (f(s, u, id, b + at + h, size) < 0) return -1;
    at += (unsigned)h + size;
  }
  return 0;
}

struct wtrack { struct mtrack t; int type; char codec[32]; const unsigned char * priv; unsigned long long priv_len; int encoded; };

static int w_audio(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct wtrack * w = u;
  (void)s;
  if (id == ID_FREQUENCY) w->t.cfg[0].rate = (int)(efloat(b, n) + 0.5);
  else if (id == ID_CHANNELS && n <= 8) w->t.cfg[0].channels = (int)euint(b, n);
  return 0;
}

static int w_video(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct wtrack * w = u;
  (void)s;
  if (id == ID_PIXELWIDTH && n <= 8) w->t.cfg[0].width = (int)euint(b, n);
  else if (id == ID_PIXELHEIGHT && n <= 8) w->t.cfg[0].height = (int)euint(b, n);
  return 0;
}

static int w_entry(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct wtrack * w = u;
  if (id == ID_TRACKNUMBER && n <= 8) w->t.id = (int)euint(b, n);
  else if (id == ID_TRACKTYPE && n <= 8) w->type = (int)euint(b, n);
  else if (id == ID_CODECID) {
    size_t l = n < sizeof w->codec - 1 ? (size_t)n : sizeof w->codec - 1;
    memcpy(w->codec, b, l);
    w->codec[l] = 0;
  }
  else if (id == ID_CODECPRIVATE) { w->priv = b; w->priv_len = n; }
  else if (id == ID_ENCODINGS) w->encoded = 1;
  else if (id == ID_LANGUAGE) {
    size_t l = n < sizeof w->t.lang - 1 ? (size_t)n : sizeof w->t.lang - 1;
    memcpy(w->t.lang, b, l);
    w->t.lang[l] = 0;
  }
  else if (id == ID_DEFAULTDUR && n <= 8) w->t.default_dur = (long long)(euint(b, n) / 1000);
  else if (id == ID_AUDIO) return each(s, w, b, n, w_audio);
  else if (id == ID_VIDEO) return each(s, w, b, n, w_video);
  return 0;
}

struct wtracks { struct mtrack t[MAX_TRACKS]; int n; };

static int w_tracks(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct wtracks * ts = u;
  struct wtrack w;
  int codec = 0, kind = 0;
  if (id != ID_TRACKENTRY) return 0;
  memset(&w, 0, sizeof w);
  strcpy(w.t.lang, "eng");                      /* (Matroska's default) */
  w.t.cfg[0].channels = 1;
  w.t.cfg[0].rate = 8000;
  if (each(s, &w, b, n, w_entry) < 0) return -1;
  if (s->nids < (int)(sizeof s->ids / sizeof s->ids[0])) s->ids[s->nids++] = w.t.id;
  if (w.type == 2) {
    kind = 'a';
    if (!strcmp(w.codec, "A_OPUS")) codec = CODEC_OPUS;
    else if (!strcmp(w.codec, "A_VORBIS")) codec = CODEC_VORBIS;
  } else if (w.type == 1) {
    kind = 'v';
    if (!strcmp(w.codec, "V_VP8")) codec = VCODEC_VP8;
    else if (!strcmp(w.codec, "V_VP9")) codec = VCODEC_VP9;
    else if (!strcmp(w.codec, "V_AV1")) codec = VCODEC_AV1;
  } else return 0;                               /* (subtitles, ...: not here) */
  if (!codec) return sb_fail(s, "a WebM track's codec mediad does not play in Media Source Extensions");
  if (w.encoded) return sb_fail(s, "a WebM track compressed or encrypted");
  if (ts->n == MAX_TRACKS) return 0;
  w.t.kind = kind;
  w.t.scale = 1000000;
  w.t.cfg[0].codec = codec;
  if (w.priv_len) {
    if (w.priv_len > (1u << 20) || !(w.t.cfg[0].data = malloc((size_t)w.priv_len))) return sb_fail(s, "a WebM CodecPrivate too large");
    memcpy(w.t.cfg[0].data, w.priv, (size_t)w.priv_len);
    w.t.cfg[0].len = (size_t)w.priv_len;
  }
  w.t.ncfg = 1;
  ts->t[ts->n++] = w.t;
  return 0;
}

static int w_info(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  (void)u;
  if (id == ID_TIMESCALE && n <= 8) s->tc_scale = (long long)euint(b, n);
  else if (id == ID_DURATION) s->info_duration = efloat(b, n);
  return 0;
}

/* an Opus packet's duration in µs (RFC 6716, 3.1), 0 if not known */
static long long opus_us(const unsigned char * p, size_t n)
{
  static const int ms10[32] = {   /* each configuration's frame, in tenths of a ms */
    100, 200, 400, 600, 100, 200, 400, 600, 100, 200, 400, 600, 100, 200, 100, 200,
    25, 50, 100, 200, 25, 50, 100, 200, 25, 50, 100, 200, 25, 50, 100, 200 };
  int frames;
  if (n < 1) return 0;
  switch (p[0] & 3) {
  case 0: frames = 1; break;
  case 1: case 2: frames = 2; break;
  default: if (n < 2) return 0; frames = p[1] & 63; break;
  }
  return (long long)ms10[p[0] >> 3] * frames * 100;
}

/* a WebM frame of track b: its duration known (the next's start, its
   BlockDuration), or held for it */
static int w_frame(struct sbuf * s, struct tbuf * b, struct mframe * f, long long dur)
{
  if (b->has_pend) {
    struct mframe p = b->pend;
    b->has_pend = 0;
    p.dur = f->pts - p.pts;
    if (p.dur <= 0) p.dur = b->max_dur ? b->max_dur : 1;
    if (p.dur > b->max_dur) b->max_dur = p.dur;
    if (coded_frame(s, b, &p) < 0) { frame_free(f); return -1; }
  }
  if (dur > 0) {
    f->dur = dur;
    if (dur > b->max_dur) b->max_dur = dur;
    return coded_frame(s, b, f);
  }
  b->pend = *f;
  b->has_pend = 1;
  return 0;
}

/* the cluster's end: its frames held given their estimated durations */
static int w_flush(struct sbuf * s)
{
  int i;
  for (i = 0; i < s->ntb; i++) {
    struct tbuf * b = &s->tb[i];
    struct mframe p;
    if (!b->has_pend) continue;
    p = b->pend;
    b->has_pend = 0;
    p.dur = b->t.default_dur;
    if (!p.dur && b->t.cfg[b->t.ncfg - 1].codec == CODEC_OPUS && b->t.kind == 'a') p.dur = opus_us(p.data, p.len);
    if (!p.dur) p.dur = b->max_dur ? b->max_dur : b->t.kind == 'a' ? 23000 : 33333;
    if (coded_frame(s, b, &p) < 0) return -1;
  }
  return 0;
}

/* a block (SimpleBlock's, or a BlockGroup's Block: key, its
   BlockDuration in ticks or -1) */
static int w_block(struct sbuf * s, const unsigned char * b, unsigned long long n, int simple, int key, long long bdur)
{
  unsigned long long tn;
  int a, flags;
  struct tbuf * tb;
  struct mframe f;
  long long ticks;
  if ((a = vint(b, (size_t)n, 0, &tn)) <= 0 || n < (unsigned long long)a + 3) return sb_fail(s, "a WebM block cut short");
  if (s->cluster_tc == UNSET) return sb_fail(s, "a WebM cluster without its Timecode before its blocks");
  if (!(tb = track(s, (int)tn))) {
    /* (a track not ours: skipped; one the initialization segment has
       not: the tracks not identified, an error (the byte stream
       formats, 3)) */
    int i;
    for (i = 0; i < s->nids; i++) if (s->ids[i] == (int)tn) return 0;
    return sb_fail(s, "a WebM block of a track the initialization segment does not have");
  }
  ticks = s->cluster_tc + (short)u16(b + a);
  flags = b[a + 2];
  if (flags & 0x06) return sb_fail(s, "laced WebM blocks (not yet)");
  memset(&f, 0, sizeof f);
  f.pts = f.dts = ticks * s->tc_scale / 1000;
  f.key = (unsigned char)(simple ? (flags & 0x80) != 0 : key);
  if (tb->t.kind == 'a') f.key = 1;
  f.cfg = (unsigned char)(tb->t.ncfg - 1);
  f.len = (unsigned int)(n - (unsigned)a - 3);
  if (!(f.data = malloc(f.len ? f.len : 1))) return sb_fail(s, "out of memory");
  memcpy(f.data, b + a + 3, f.len);
  return w_frame(s, tb, &f, bdur >= 0 ? bdur * s->tc_scale / 1000 : 0);
}

struct wgroup { const unsigned char * block; unsigned long long len; int ref; long long dur; };

static int w_group(struct sbuf * s, void * u, unsigned long long id, const unsigned char * b, unsigned long long n)
{
  struct wgroup * g = u;
  (void)s;
  if (id == ID_BLOCK) { g->block = b; g->len = n; }
  else if (id == ID_REFERENCE) g->ref = 1;
  else if (id == ID_BLOCKDURATION && n <= 8) g->dur = (long long)euint(b, n);
  return 0;
}

static int w_end_cluster(struct sbuf * s)
{
  s->in_cluster = 0;
  s->state = WAITING;
  return w_flush(s);
}

/* the segment parser loop over the input buffer (WebM): bytes taken, or
   -1 (an append error) */
static long long webm_parse(struct sbuf * s)
{
  size_t at = 0, n = s->in_len;
  const unsigned char * in = s->in;
  for (;;) {
    unsigned long long id, size;
    int h;
    if (s->in_cluster && s->cluster_left == 0) { if (w_end_cluster(s) < 0) return -1; continue; }
    if (at >= n) break;
    if ((h = ehead(in + at, n - at, &id, &size)) < 0) return sb_fail(s, "not WebM");
    if (h == 0) break;
    if (s->in_cluster) {
      if (id == ID_TIMECODE || id == ID_SIMPLEBLOCK || id == ID_BLOCKGROUP || id == 0xA7 || id == 0xAB
          || id == ID_VOID || id == ID_CRC32 || id == 0x5854 || id == 0xAF) {
        if (size == UNKNOWN_SIZE) return sb_fail(s, "a WebM cluster's element of unknown size");
        if (n - at - (size_t)h < size) break;
        if (id == ID_TIMECODE && size <= 8) s->cluster_tc = (long long)euint(in + at + h, size);
        else if (id == ID_SIMPLEBLOCK) { if (w_block(s, in + at + h, size, 1, 0, -1) < 0) return -1; }
        else if (id == ID_BLOCKGROUP) {
          struct wgroup g;
          memset(&g, 0, sizeof g);
          g.dur = -1;
          if (each(s, &g, in + at + h, size, w_group) < 0) return -1;
          if (g.block && w_block(s, g.block, g.len, 0, !g.ref, g.dur) < 0) return -1;
        }
        at += (size_t)h + (size_t)size;
        if (s->cluster_left > 0) {
          if ((unsigned long long)s->cluster_left < (unsigned long long)h + size) return sb_fail(s, "a WebM cluster's child past its end");
          s->cluster_left -= (long long)((unsigned long long)h + size);
        }
        continue;
      }
      /* (a cluster of unknown size: over at the next element not its own) */
      if (w_end_cluster(s) < 0) return -1;
    }
    switch (id) {
    case ID_EBML: {
      const unsigned char * b = in + at + h;
      unsigned long long sub, l;
      size_t k = 0;
      int hh, webm = 0;
      if (size == UNKNOWN_SIZE) return sb_fail(s, "an EBML header of unknown size");
      if (n - at - (size_t)h < size) return at;
      s->state = PARSING_INIT;
      while (k < size && (hh = ehead(b + k, (size_t)(size - k), &sub, &l)) > 0 && l <= size - k - (unsigned)hh) {
        if (sub == ID_DOCTYPE && l == 4 && !memcmp(b + k + hh, "webm", 4)) webm = 1;
        k += (size_t)hh + (size_t)l;
      }
      if (!webm) return sb_fail(s, "not a WebM file (its DocType)");
      at += (size_t)h + (size_t)size;
      break;
    }
    case ID_SEGMENT:
      s->state = PARSING_INIT;
      s->tc_scale = 1000000;
      s->info_duration = -1;
      at += (size_t)h;                           /* (its children, one by one) */
      break;
    case ID_INFO:
      if (size == UNKNOWN_SIZE) return sb_fail(s, "a WebM Info of unknown size");
      if (n - at - (size_t)h < size) return at;
      if (each(s, NULL, in + at + h, size, w_info) < 0) return -1;
      if (s->tc_scale <= 0) return sb_fail(s, "a WebM TimecodeScale of 0");
      at += (size_t)h + (size_t)size;
      break;
    case ID_TRACKS: {
      struct wtracks ts;
      long long dur;
      if (size == UNKNOWN_SIZE) return sb_fail(s, "WebM Tracks of unknown size");
      if (n - at - (size_t)h < size) return at;
      memset(&ts, 0, sizeof ts);
      s->nids = 0;
      if (each(s, &ts, in + at + h, size, w_tracks) < 0) return -1;
      dur = s->info_duration > 0 ? (long long)(s->info_duration * (double)s->tc_scale / 1000.) : INF;
      if (init_received(s, ts.t, ts.n, dur) < 0) return -1;
      s->state = WAITING;
      at += (size_t)h + (size_t)size;
      break;
    }
    case ID_CLUSTER:
      if (!s->first_init) return sb_fail(s, "a WebM cluster before an initialization segment");
      s->state = PARSING_MEDIA;
      s->in_cluster = 1;
      s->cluster_left = size == UNKNOWN_SIZE ? -1 : (long long)size;
      s->cluster_tc = UNSET;
      at += (size_t)h;
      break;
    case ID_SEEKHEAD: case ID_VOID: case ID_CUES: case ID_TAGS: case ID_CHAPTERS: case ID_ATTACHMENTS: case ID_CRC32:
      if (size == UNKNOWN_SIZE) return sb_fail(s, "a WebM element of unknown size");
      if (n - at - (size_t)h < size) return at;
      at += (size_t)h + (size_t)size;
      break;
    default:
      return sb_fail(s, "a WebM element not of a byte stream");
    }
  }
  return (long long)at;
}

/* ---- ISO BMFF (the ISO BMFF byte stream format) ---- */

/* a box in [b, b + n): 1 (*type, *body, *len), 0 */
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

static const unsigned char * child(const unsigned char * b, unsigned long long n, unsigned int t, unsigned long long * len)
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

static int keep_config(struct sbuf * s, struct mconfig * c, const unsigned char * p, size_t n)
{
  if (!(c->data = malloc(n ? n : 1))) return sb_fail(s, "out of memory");
  memcpy(c->data, p, n);
  c->len = n;
  return 0;
}

/* an audio sample entry's codec and configuration */
static int m_audio(struct sbuf * s, struct mtrack * t, unsigned int type, const unsigned char * entry, unsigned long long el)
{
  struct mconfig * c = &t->cfg[0];
  const unsigned char * e, * p;
  unsigned long long len;
  unsigned int version, skip;
  if (el < 28) return sb_fail(s, "an MP4 audio sample entry cut short");
  version = u16(entry + 8);
  c->channels = (int)u16(entry + 16);
  c->rate = (int)(u32(entry + 24) >> 16);
  skip = version == 1 ? 28 + 16 : version == 2 ? 28 + 36 : 28;
  if (el < skip) return sb_fail(s, "an MP4 audio sample entry cut short");
  e = entry + skip;
  el -= skip;
  if (type == T('m','p','4','a')) {
    const unsigned char * q, * end;
    unsigned int dl, flags;
    int oti;
    if (!(p = child(e, el, T('e','s','d','s'), &len)) || len < 4) return sb_fail(s, "MP4 audio without its esds");
    q = p + 4; end = p + len;
    if (descriptor(&q, end, &dl) != 3 || dl < 3) return sb_fail(s, "an MP4 esds without its ES descriptor");
    end = q + dl;
    flags = q[2];
    q += 3;
    if (flags & 0x80) q += 2;
    if (flags & 0x40) { if (q >= end) return sb_fail(s, "an MP4 esds cut short"); q += 1 + *q; }
    if (flags & 0x20) q += 2;
    if (q >= end || descriptor(&q, end, &dl) != 4 || dl < 13) return sb_fail(s, "an MP4 esds without its decoder configuration");
    oti = q[0];
    end = q + dl;
    q += 13;
    if (oti == 0x40 || oti == 0x66 || oti == 0x67 || oti == 0x68) {
      if (q >= end || descriptor(&q, end, &dl) != 5) return sb_fail(s, "MP4 AAC without its AudioSpecificConfig");
      c->codec = CODEC_AAC;
      return keep_config(s, c, q, dl);
    }
    if (oti == 0x69 || oti == 0x6B) { c->codec = CODEC_MP3; return 0; }
    return sb_fail(s, "an MP4 audio codec mediad does not play");
  }
  if (type == T('O','p','u','s')) {
    unsigned char head[19 + 2 + 8];
    size_t hl = 19;
    int channels, family;
    if (!(p = child(e, el, T('d','O','p','s'), &len)) || len < 11 || p[0] != 0) return sb_fail(s, "MP4 Opus without its dOps");
    channels = p[1];
    family = p[10];
    memcpy(head, "OpusHead", 8);
    head[8] = 1;
    head[9] = (unsigned char)channels;
    head[10] = p[3]; head[11] = p[2];
    head[12] = p[7]; head[13] = p[6]; head[14] = p[5]; head[15] = p[4];
    head[16] = p[9]; head[17] = p[8];
    head[18] = (unsigned char)family;
    if (family != 0) {
      if (channels > 8 || len < 13u + (unsigned)channels) return sb_fail(s, "an MP4 dOps box cut short");
      memcpy(head + 19, p + 11, 2 + (size_t)channels);
      hl += 2 + (size_t)channels;
    }
    c->codec = CODEC_OPUS;
    c->rate = 48000;
    c->channels = channels;
    return keep_config(s, c, head, hl);
  }
  if (type == T('.','m','p','3')) { c->codec = CODEC_MP3; return 0; }
  if (type == T('e','n','c','a')) return sb_fail(s, "encrypted MP4 audio (Encrypted Media Extensions: not here)");
  return sb_fail(s, "an MP4 audio codec mediad does not play");
}

/* a video sample entry's codec and configuration */
static int m_video(struct sbuf * s, struct mtrack * t, unsigned int type, const unsigned char * entry, unsigned long long el)
{
  struct mconfig * c = &t->cfg[0];
  const unsigned char * p;
  unsigned long long len;
  if (el < 78) return sb_fail(s, "an MP4 video sample entry cut short");
  c->width = (int)u16(entry + 24);
  c->height = (int)u16(entry + 26);
  if (type == T('a','v','c','1') || type == T('a','v','c','3')) {
    if (!MEDIA_PATENTED) return sb_fail(s, "H.264 is left out of this mediad");
    c->codec = VCODEC_H264;
    if ((p = child(entry + 78, el - 78, T('a','v','c','C'), &len))) return keep_config(s, c, p, (size_t)len);
    return 0;
  }
  if (type == T('h','v','c','1') || type == T('h','e','v','1')) {
    if (!vcodec_hevc()) return sb_fail(s, "HEVC: no decoder for it on this machine");
    c->codec = VCODEC_HEVC;
    if ((p = child(entry + 78, el - 78, T('h','v','c','C'), &len))) return keep_config(s, c, p, (size_t)len);
    return 0;
  }
  if (type == T('v','p','0','9')) { c->codec = VCODEC_VP9; return 0; }
  if (type == T('v','p','0','8')) { c->codec = VCODEC_VP8; return 0; }
  if (type == T('a','v','0','1')) { c->codec = VCODEC_AV1; return 0; }
  if (type == T('e','n','c','v')) return sb_fail(s, "encrypted MP4 video (Encrypted Media Extensions: not here)");
  return sb_fail(s, "an MP4 video codec mediad does not play");
}

/* a trak: its track (1), not audio or video (0), -1 */
static int m_trak(struct sbuf * s, struct mtrack * t, const unsigned char * b, unsigned long long n)
{
  const unsigned char * mdia, * minf, * stbl, * p, * entry;
  unsigned long long l, ml, sl, el;
  unsigned int handler, type;
  memset(t, 0, sizeof *t);
  if (!(p = child(b, n, T('t','k','h','d'), &l)) || l < 24) return sb_fail(s, "an MP4 trak without its tkhd");
  t->id = (int)u32(p + (p[0] == 1 ? 20 : 12));
  if (!(mdia = child(b, n, T('m','d','i','a'), &ml))) return sb_fail(s, "an MP4 trak without its mdia");
  if (!(p = child(mdia, ml, T('h','d','l','r'), &l)) || l < 12) return sb_fail(s, "an MP4 mdia without its hdlr");
  handler = u32(p + 8);
  if (handler != T('s','o','u','n') && handler != T('v','i','d','e')) return 0;
  if (!(p = child(mdia, ml, T('m','d','h','d'), &l)) || l < 24) return sb_fail(s, "an MP4 mdia without its mdhd");
  t->scale = u32(p + (p[0] == 1 ? 20 : 12));
  if (t->scale <= 0) return sb_fail(s, "an MP4 track of timescale 0");
  {
    /* (its language: three letters of 5 bits each, after the duration) */
    unsigned long long at = p[0] == 1 ? 32 : 20;
    if (l >= at + 2) {
      unsigned int code = u16(p + at);
      t->lang[0] = (char)(((code >> 10) & 31) + 0x60);
      t->lang[1] = (char)(((code >> 5) & 31) + 0x60);
      t->lang[2] = (char)((code & 31) + 0x60);
      t->lang[3] = 0;
      if (code == 0 || !strcmp(t->lang, "und")) t->lang[0] = 0;
    }
  }
  if (!(minf = child(mdia, ml, T('m','i','n','f'), &l)) || !(stbl = child(minf, l, T('s','t','b','l'), &sl))
      || !(p = child(stbl, sl, T('s','t','s','d'), &l)) || l < 8 || u32(p + 4) < 1
      || !box(p + 8, l - 8, &type, &entry, &el))
    return sb_fail(s, "an MP4 track without its sample description");
  t->kind = handler == T('s','o','u','n') ? 'a' : 'v';
  t->ncfg = 1;
  /* (the edit list: its leading empty edits' durations (the movie's
     timescale) put the track that much later; then a video's first
     edit's start in its media (the reordering's delay) taken off its
     times; a sound's priming kept, as browsers do) */
  {
    unsigned long long xl;
    if ((p = child(b, n, T('e','d','t','s'), &l)) && (p = child(p, l, T('e','l','s','t'), &xl)) && xl >= 8) {
      unsigned int count = u32(p + 4), i, w = p[0] == 1 ? 8 : 4;
      const unsigned char * q = p + 8;
      long long empty = 0;
      for (i = 0; i < count && (unsigned long long)(q - p) + 2 * w + 4 <= xl; i++, q += 2 * w + 4) {
        long long dur = w == 8 ? (long long)u64(q) : (long long)u32(q);
        long long start = w == 8 ? (long long)u64(q + 8) : (int)u32(q + 4);
        if (start < 0) { if (s->movie_scale) empty += us_of(dur, s->movie_scale); continue; }
        if (t->kind == 'v') t->edit = start;
        break;
      }
      t->shift = empty;
    }
  }
  if ((t->kind == 'a' ? m_audio : m_video)(s, t, type, entry, el) < 0) return -1;
  return 1;
}

static void m_free_tracks(struct mtrack * t, int n)
{
  int i;
  for (i = 0; i < n; i++) free(t[i].cfg[0].data);
}

/* moov: the initialization segment */
static int m_moov(struct sbuf * s, const unsigned char * b, unsigned long long n)
{
  struct mtrack t[MAX_TRACKS];
  int nt = 0, r, i;
  unsigned long long at = 0, l;
  const unsigned char * p, * mvex;
  long long duration = INF;
  if ((p = child(b, n, T('m','v','h','d'), &l)) && l >= 20) {
    unsigned long long d;
    s->movie_scale = u32(p + (p[0] == 1 ? 20 : 12));
    d = p[0] == 1 ? (l >= 32 ? u64(p + 24) : 0) : u32(p + 16);
    if (s->movie_scale && d && d != (p[0] == 1 ? ~0ull : 0xFFFFFFFFull)) duration = us_of((long long)d, s->movie_scale);
  }
  while (at + 8 <= n && nt < MAX_TRACKS) {
    unsigned int type;
    const unsigned char * body;
    if (!box(b + at, n - at, &type, &body, &l)) break;
    if (type == T('t','r','a','k')) {
      if ((r = m_trak(s, &t[nt], body, l)) < 0) { m_free_tracks(t, nt); return -1; }
      if (r) nt++;
    }
    at = (unsigned long long)(body - b) + l;
  }
  /* mvex: each track's fragment defaults (trex); mehd's duration */
  if ((mvex = child(b, n, T('m','v','e','x'), &l))) {
    unsigned long long xa = 0, xl;
    while (xa + 8 <= l) {
      unsigned int type;
      const unsigned char * x;
      if (!box(mvex + xa, l - xa, &type, &x, &xl)) break;
      if (type == T('t','r','e','x') && xl >= 24)
        for (i = 0; i < nt; i++)
          if (t[i].id == (int)u32(x + 4)) { t[i].trex_dur = u32(x + 12); t[i].trex_size = u32(x + 16); t[i].trex_flags = u32(x + 20); }
      if (type == T('m','e','h','d') && xl >= 8 && s->movie_scale && duration == INF) {
        unsigned long long d = x[0] == 1 ? (xl >= 12 ? u64(x + 4) : 0) : u32(x + 4);
        if (d) duration = us_of((long long)d, s->movie_scale);
      }
      xa = (unsigned long long)(x - mvex) + xl;
    }
  } else { m_free_tracks(t, nt); return sb_fail(s, "an MP4 initialization segment without mvex (not fragmented)"); }
  if (init_received(s, t, nt, duration) < 0) { if (!s->first_init || s->inits == 0) m_free_tracks(t, nt); return -1; }
  return 0;
}

/* a moof's samples, their data in the mdat [mdat, mdat + mlen) at
   stream offset mdat_at */
/* a fragment's coded frames, all its tracks', given to the coded frame
   processing in decode order (as browsers do: sequence mode's offset is
   the earliest's) */
struct mpend { struct tbuf * b; struct mframe f; int i; };
struct mpends { struct mpend * p; int n, cap; };

static int pend_add(struct mpends * q, struct tbuf * b, const struct mframe * f)
{
  if (q->n == q->cap) {
    int cap = q->cap ? q->cap * 2 : 64;
    struct mpend * p = realloc(q->p, (size_t)cap * sizeof *p);
    if (!p) return -1;
    q->p = p; q->cap = cap;
  }
  q->p[q->n].b = b; q->p[q->n].f = *f; q->p[q->n].i = q->n;
  q->n++;
  return 0;
}

static int pend_order(const void * a, const void * b)
{
  const struct mpend * x = a, * y = b;
  if (x->f.dts != y->f.dts) return x->f.dts < y->f.dts ? -1 : 1;
  return x->i - y->i;
}

static int m_fragment_frames(struct sbuf * s, struct mpends * pq, const unsigned char * moof, unsigned long long n, unsigned long long moof_at,
                             const unsigned char * mdat, unsigned long long mlen, unsigned long long mdat_at);

static int m_fragment(struct sbuf * s, const unsigned char * moof, unsigned long long n, unsigned long long moof_at,
                      const unsigned char * mdat, unsigned long long mlen, unsigned long long mdat_at)
{
  struct mpends q = { NULL, 0, 0 };
  int i, r = m_fragment_frames(s, &q, moof, n, moof_at, mdat, mlen, mdat_at);
  if (r == 0) qsort(q.p, (size_t)q.n, sizeof *q.p, pend_order);
  /* (first, of the tracks' first frames, the earliest presented: sequence
     mode's offset its, as browsers have it) */
  if (r == 0 && q.n > 1) {
    int t, k = 0;
    for (t = 0; t < s->ntb; t++)
      for (i = 0; i < q.n; i++)
        if (q.p[i].b == &s->tb[t]) { if (q.p[i].f.pts < q.p[k].f.pts) k = i; break; }
    if (k > 0) {
      struct mpend first = q.p[k];
      memmove(q.p + 1, q.p, (size_t)k * sizeof *q.p);
      q.p[0] = first;
    }
  }
  for (i = 0; i < q.n; i++) {
    if (r == 0 && coded_frame(s, q.p[i].b, &q.p[i].f) < 0) r = -1;
    else if (r < 0) frame_free(&q.p[i].f);
  }
  free(q.p);
  return r;
}

static int m_fragment_frames(struct sbuf * s, struct mpends * pq, const unsigned char * moof, unsigned long long n, unsigned long long moof_at,
                             const unsigned char * mdat, unsigned long long mlen, unsigned long long mdat_at)
{
  unsigned long long at = 0, l;
  while (at + 8 <= n) {
    unsigned int type;
    const unsigned char * traf, * p;
    if (!box(moof + at, n - at, &type, &traf, &l)) break;
    at = (unsigned long long)(traf - moof) + l;
    if (type != T('t','r','a','f')) continue;
    {
      unsigned long long tl = l, ta = 0, tfl, base;
      unsigned int flags, def_dur, def_size, def_flags, id;
      long long dts;
      struct tbuf * b;
      int have_tfdt = 0;
      if (!(p = child(traf, tl, T('t','f','h','d'), &tfl)) || tfl < 8) return sb_fail(s, "an MP4 traf without its tfhd");
      flags = u32(p) & 0xFFFFFF;
      id = u32(p + 4);
      if (!(b = track(s, (int)id))) continue;    /* (a track not ours) */
      def_dur = b->t.trex_dur; def_size = b->t.trex_size; def_flags = b->t.trex_flags;
      {
        const unsigned char * q = p + 8, * e = p + tfl;
        base = moof_at;
        if (flags & 0x01) { if (q + 8 > e) return sb_fail(s, "an MP4 tfhd cut short"); base = u64(q); q += 8; }
        if (flags & 0x02) q += 4;
        if (flags & 0x08) { if (q + 4 > e) return sb_fail(s, "an MP4 tfhd cut short"); def_dur = u32(q); q += 4; }
        if (flags & 0x10) { if (q + 4 > e) return sb_fail(s, "an MP4 tfhd cut short"); def_size = u32(q); q += 4; }
        if (flags & 0x20) { if (q + 4 > e) return sb_fail(s, "an MP4 tfhd cut short"); def_flags = u32(q); q += 4; }
      }
      dts = b->t.next_dts;
      if ((p = child(traf, tl, T('t','f','d','t'), &tfl)) && tfl >= 8) {
        dts = p[0] == 1 && tfl >= 12 ? (long long)u64(p + 4) : (long long)u32(p + 4);
        have_tfdt = 1;
      }
      (void)have_tfdt;
      {
        unsigned long long data_at = base;
        while (ta + 8 <= tl) {
          unsigned int tt, tflags, count, i, fsf = 0, version;
          const unsigned char * r, * q, * e;
          if (!box(traf + ta, tl - ta, &tt, &r, &tfl)) break;
          ta = (unsigned long long)(r - traf) + tfl;
          if (tt != T('t','r','u','n') || tfl < 8) continue;
          version = r[0];
          tflags = u32(r) & 0xFFFFFF;
          count = u32(r + 4);
          q = r + 8; e = r + tfl;
          if (tflags & 0x01) { if (q + 4 > e) return sb_fail(s, "an MP4 trun cut short"); data_at = base + (unsigned long long)(long long)(int)u32(q); q += 4; }
          if (tflags & 0x04) { if (q + 4 > e) return sb_fail(s, "an MP4 trun cut short"); fsf = u32(q); q += 4; }
          for (i = 0; i < count; i++) {
            unsigned int dur = def_dur, size = def_size, sflags = i == 0 && (tflags & 0x04) ? fsf : def_flags;
            long long cto = 0;
            struct mframe f;
            if (tflags & 0x100) { if (q + 4 > e) return sb_fail(s, "an MP4 trun cut short"); dur = u32(q); q += 4; }
            if (tflags & 0x200) { if (q + 4 > e) return sb_fail(s, "an MP4 trun cut short"); size = u32(q); q += 4; }
            if (tflags & 0x400) { if (q + 4 > e) return sb_fail(s, "an MP4 trun cut short"); sflags = u32(q); q += 4; if (i == 0 && (tflags & 0x04)) sflags = fsf; }
            if (tflags & 0x800) { if (q + 4 > e) return sb_fail(s, "an MP4 trun cut short"); cto = version ? (long long)(int)u32(q) : (long long)u32(q); q += 4; }
            if (data_at < mdat_at || data_at + size > mdat_at + mlen) return sb_fail(s, "an MP4 sample outside its mdat");
            memset(&f, 0, sizeof f);
            f.dts = us_of(dts - b->t.edit, b->t.scale) + b->t.shift;
            f.pts = us_of(dts + cto - b->t.edit, b->t.scale) + b->t.shift;
            f.dur = us_of(dts + cto + dur - b->t.edit, b->t.scale) + b->t.shift - f.pts;
            f.key = (unsigned char)(b->t.kind == 'a' || !((sflags >> 16) & 1));
            f.cfg = (unsigned char)(b->t.ncfg - 1);
            f.len = size;
            if (!(f.data = malloc(size ? size : 1))) return sb_fail(s, "out of memory");
            memcpy(f.data, mdat + (data_at - mdat_at), size);
            if (pend_add(pq, b, &f) < 0) { frame_free(&f); return sb_fail(s, "out of memory"); }
            data_at += size;
            dts += dur;
          }
        }
      }
      b->t.next_dts = dts;
    }
  }
  return 0;
}

/* the segment parser loop over the input buffer (ISO BMFF): bytes taken,
   or -1 */
static long long mp4_parse(struct sbuf * s)
{
  size_t at = 0, n = s->in_len;
  const unsigned char * in = s->in;
  while (at + 8 <= n) {
    unsigned long long size = u32(in + at);
    unsigned int type = u32(in + at + 4), h = 8;
    if (size == 1) {
      if (at + 16 > n) break;
      size = u64(in + at + 8);
      h = 16;
    }
    /* (a top-level box ISO BMFF's byte stream does not have: the bytes
       are not a byte stream's, an error, as browsers find) */
    switch (type) {
    case T('f','t','y','p'): case T('m','o','o','v'): case T('m','o','o','f'): case T('m','d','a','t'):
    case T('s','t','y','p'): case T('s','i','d','x'): case T('s','s','i','x'): case T('e','m','s','g'):
    case T('p','r','f','t'): case T('f','r','e','e'): case T('s','k','i','p'): case T('u','u','i','d'):
    case T('m','e','t','a'): case T('m','e','c','o'): case T('p','d','i','n'): case T('b','l','o','c'):
    case T('m','f','r','a'): case T('u','d','t','a'): case T('w','i','d','e'):
      break;
    default:
      return sb_fail(s, "an MP4 box not of a byte stream");
    }
    if (size == 0) return sb_fail(s, "an MP4 box to the end of the stream");
    if (size < h) return sb_fail(s, "an MP4 box smaller than its header");
    if (size > n - at) break;                  /* (not all there yet) */
    switch (type) {
    case T('f','t','y','p'):
      s->state = PARSING_INIT;
      break;
    case T('m','o','o','v'):
      if (m_moov(s, in + at + h, size - h) < 0) return -1;
      s->state = WAITING;
      break;
    case T('m','o','o','f'):
      if (!s->first_init) return sb_fail(s, "an MP4 moof before an initialization segment");
      s->state = PARSING_MEDIA;
      free(s->moof);
      if (!(s->moof = malloc((size_t)size))) return sb_fail(s, "out of memory");
      memcpy(s->moof, in + at, (size_t)size);
      s->moof_len = (size_t)size;
      s->moof_at = s->consumed + at;
      break;
    case T('m','d','a','t'):
      if (s->moof) {
        int r = m_fragment(s, s->moof + 8, s->moof_len - 8, s->moof_at, in + at + h, size - h, s->consumed + at + h);
        free(s->moof);
        s->moof = NULL;
        if (r < 0) return -1;
      }
      s->state = WAITING;
      break;
    default:                                   /* styp, sidx, emsg, free, ...: not ours */
      break;
    }
    at += (size_t)size;
  }
  return (long long)at;
}

/* ---- MPEG audio and ADTS byte streams ---- */

/* an MPEG audio frame's header: its length, or 0 not one */
static int mpa_header(const unsigned char * h, int * rate, int * channels, int * samples)
{
  static const short kbps[2][3][15] = {
    { { 0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448 },
      { 0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384 },
      { 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 } },
    { { 0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256 },
      { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 },
      { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 } } };
  static const int rates[3] = { 44100, 48000, 32000 };
  int version, layer, bi, si, pad, mpeg1, br, sr;
  if (h[0] != 0xFF || (h[1] & 0xE0) != 0xE0) return 0;
  version = (h[1] >> 3) & 3;                 /* 0 MPEG 2.5, 2 MPEG 2, 3 MPEG 1 */
  layer = 4 - ((h[1] >> 1) & 3);             /* (1, 2, 3; 4 reserved) */
  bi = h[2] >> 4; si = (h[2] >> 2) & 3; pad = (h[2] >> 1) & 1;
  if (version == 1 || layer == 4 || bi == 0 || bi == 15 || si == 3) return 0;
  mpeg1 = version == 3;
  br = kbps[!mpeg1][layer - 1][bi] * 1000;
  sr = rates[si] >> (version == 3 ? 0 : version == 2 ? 1 : 2);
  *rate = sr;
  *channels = (h[3] >> 6) == 3 ? 1 : 2;
  if (layer == 1) { *samples = 384; return (12 * br / sr + pad) * 4; }
  *samples = layer == 3 && !mpeg1 ? 576 : 1152;
  return (layer == 3 && !mpeg1 ? 72 : 144) * br / sr + pad;
}

/* an ADTS frame's header: its length, or 0 not one; its
   AudioSpecificConfig in asc (2 bytes), its header's length */
static int adts_header(const unsigned char * h, int * rate, int * channels, int * samples,
                       unsigned char * asc, int * hlen)
{
  static const int rates[13] = { 96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350 };
  int si, ch, aot, len;
  if (h[0] != 0xFF || (h[1] & 0xF6) != 0xF0) return 0;
  aot = (h[2] >> 6) + 1;
  si = (h[2] >> 2) & 15;
  ch = ((h[2] & 1) << 2) | (h[3] >> 6);
  len = ((h[3] & 3) << 11) | (h[4] << 3) | (h[5] >> 5);
  *hlen = (h[1] & 1) ? 7 : 9;
  if (si > 12 || len <= *hlen) return 0;
  *rate = rates[si];
  *channels = ch ? (ch == 7 ? 8 : ch) : 2;
  *samples = 1024 * ((h[6] & 3) + 1);
  asc[0] = (unsigned char)(aot << 3 | si >> 1);
  asc[1] = (unsigned char)((si & 1) << 7 | ch << 3);
  return len;
}

/* the segment parser loop over MPEG audio or ADTS frames: an ID3 tag
   (v2, v1), an Icecast header skipped, even in part (the metadata
   frames); a frame's header its initialization segment when it is the
   first or its format changed; each frame a coded frame (decode and
   presentation timestamps 0: the generate timestamps flag) */
static long long raw_parse(struct sbuf * s)
{
  size_t at = 0, n = s->in_len;
  const unsigned char * in = s->in;
  while (at < n) {
    const unsigned char * p = in + at;
    size_t left = n - at;
    int len, rate, channels, samples, hlen = 0, codec;
    unsigned char asc[2];
    struct mframe f;
    if (s->skip_left) {
      size_t k = left < s->skip_left ? left : (size_t)s->skip_left;
      s->skip_left -= k;
      at += k;
      continue;
    }
    /* (the start of a tag or a header, its rest to come) */
    if (left < 10 && (!memcmp(p, "ID3", left < 3 ? left : 3) || !memcmp(p, "TAG", left < 3 ? left : 3)
                      || !memcmp(p, "ICY ", left < 4 ? left : 4)))
      break;
    if (!memcmp(p, "ID3", 3)) {
      s->skip_left = 10 + (((unsigned long long)p[6] & 0x7F) << 21 | (p[7] & 0x7F) << 14 | (p[8] & 0x7F) << 7 | (p[9] & 0x7F))
                     + ((p[5] & 0x10) ? 10 : 0);
      continue;
    }
    if (!memcmp(p, "TAG", 3)) { s->skip_left = 128; continue; }
    if (!memcmp(p, "ICY ", 4)) {
      size_t i;
      for (i = 4; i + 4 <= left; i++) if (!memcmp(p + i, "\r\n\r\n", 4)) break;
      if (i + 4 > left) { if (left > 16384) return sb_fail(s, "an Icecast header too long"); break; }
      at += i + 4;
      continue;
    }
    if (left < 9) { if (p[0] == 0xFF) s->state = PARSING_MEDIA; break; }
    if (s->raw == 'm') { len = mpa_header(p, &rate, &channels, &samples); codec = CODEC_MP3; }
    else { len = adts_header(p, &rate, &channels, &samples, asc, &hlen); codec = CODEC_AAC; }
    if (!len) return sb_fail(s, s->raw == 'm' ? "not an MPEG audio frame" : "not an ADTS frame");
    if (left < (size_t)len) { s->state = PARSING_MEDIA; break; }
    /* its format: an initialization segment when it is new */
    {
      const struct mconfig * c = s->ntb ? &s->tb[0].t.cfg[s->tb[0].t.ncfg - 1] : NULL;
      if (!c || c->codec != codec || c->rate != rate || c->channels != channels) {
        struct mtrack t;
        memset(&t, 0, sizeof t);
        t.id = 1; t.kind = 'a'; t.scale = 1000000; t.ncfg = 1;
        t.cfg[0].codec = codec; t.cfg[0].rate = rate; t.cfg[0].channels = channels;
        if (codec == CODEC_AAC) {
          if (!(t.cfg[0].data = malloc(2))) return sb_fail(s, "out of memory");
          memcpy(t.cfg[0].data, asc, 2);
          t.cfg[0].len = 2;
        }
        if (init_received(s, &t, 1, UNSET) < 0) { if (!s->first_init) free(t.cfg[0].data); return -1; }
      }
    }
    memset(&f, 0, sizeof f);
    f.dur = (long long)samples * 1000000 / rate;
    f.key = 1;
    f.cfg = (unsigned char)(s->tb[0].t.ncfg - 1);
    f.len = (size_t)(len - hlen);
    if (!(f.data = malloc(f.len ? f.len : 1))) return sb_fail(s, "out of memory");
    memcpy(f.data, p + hlen, f.len);
    s->state = PARSING_MEDIA;
    if (coded_frame(s, &s->tb[0], &f) < 0) return -1;
    s->state = WAITING;
    at += (size_t)len;
  }
  return (long long)at;
}

/* ---- the segment parser loop, removal, eviction ---- */

/* the input buffer's bytes parsed: 0, or -1 (s->err) */
static int parse(struct sbuf * s)
{
  long long took = s->raw ? raw_parse(s) : s->webm ? webm_parse(s) : mp4_parse(s);
  if (took < 0) return -1;
  if (took > 0) {
    memmove(s->in, s->in + took, s->in_len - (size_t)took);
    s->in_len -= (size_t)took;
    s->consumed += (unsigned long long)took;
  }
  return 0;
}

/* the reset parser state algorithm (3.5.2) */
static void reset_parser(struct sbuf * s)
{
  int i;
  if (s->state == PARSING_MEDIA && s->webm) w_flush(s);
  for (i = 0; i < s->ntb; i++) {
    s->tb[i].last_dts = s->tb[i].last_dur = s->tb[i].highest_end = UNSET;
    s->tb[i].need_rap = 1;
    if (s->tb[i].has_pend) { frame_free(&s->tb[i].pend); s->tb[i].has_pend = 0; }
  }
  if (s->sequence) s->group_start = s->group_end;
  s->in_len = 0;
  free(s->moof);
  s->moof = NULL;
  s->in_cluster = 0;
  s->skip_left = 0;
  s->state = WAITING;
}

/* the coded frame removal (3.5.9) of [start, end) */
static void remove_range(struct sbuf * s, long long start, long long end)
{
  int i, j;
  for (i = 0; i < s->ntb; i++) {
    struct tbuf * b = &s->tb[i];
    long long rend = end;
    /* (as far as the next random access point at or after end) */
    long long rap = INF;
    for (j = 0; j < b->n; j++) if (b->f[j].key && b->f[j].pts >= end && b->f[j].pts < rap) rap = b->f[j].pts;
    if (rap != INF) rend = rap;
    else if (b->n) rend = INF;
    for (j = 0; j < b->n; j++) if (b->f[j].pts >= start && b->f[j].pts < rend) b->f[j].dur = -1;
    remove_marked(s, b);
  }
}

/* the coded frame eviction (3.5.10): room for `more` bytes, the frames
   around `now` (µs) kept: 1 (room made, or there was), 0 (the buffer
   full) */
static int evict(struct sbuf * s, long long now, size_t more)
{
  int i;
  if (s->bytes + more <= s->quota) return 1;
  /* from the start, a random access point's group at a time, up to the
     group playing now */
  for (;;) {
    long long cut = INF;
    struct tbuf * b = NULL;
    for (i = 0; i < s->ntb; i++) {
      int j;
      long long first = INF, next = INF;
      for (j = 0; j < s->tb[i].n; j++) if (s->tb[i].f[j].pts < first) first = s->tb[i].f[j].pts;
      if (first == INF) continue;
      for (j = 0; j < s->tb[i].n; j++)
        if (s->tb[i].f[j].key && s->tb[i].f[j].pts > first && s->tb[i].f[j].pts < next) next = s->tb[i].f[j].pts;
      if (next != INF && next <= now && next < cut) { cut = next; b = &s->tb[i]; }
    }
    if (!b) break;
    remove_range(s, 0, cut);
    if (s->bytes + more <= s->quota) return 1;
  }
  /* then from the end, back to a few seconds after now */
  for (;;) {
    long long from = UNSET;
    for (i = 0; i < s->ntb; i++) {
      int j;
      long long last = UNSET;
      for (j = 0; j < s->tb[i].n; j++)
        if (s->tb[i].f[j].key && s->tb[i].f[j].pts > now + 10000000 && s->tb[i].f[j].pts > last) last = s->tb[i].f[j].pts;
      if (last > from) from = last;
    }
    if (from == UNSET) break;
    remove_range(s, from, INF);
    if (s->bytes + more <= s->quota) return 1;
  }
  return 0;
}

/* ---- the objects ---- */

static void mse_forget(struct media * m, const struct sbuf * s);

static struct msrc * find_ms(int id)
{
  int i;
  for (i = 0; i < MAX_MS; i++) if (sources[i] && sources[i]->id == id) return sources[i];
  return NULL;
}

static struct sbuf * find_sb(int id, struct msrc ** ms)
{
  int i, j;
  for (i = 0; i < MAX_MS; i++)
    if (sources[i])
      for (j = 0; j < sources[i]->nsb; j++)
        if (sources[i]->sb[j]->id == id) { if (ms) *ms = sources[i]; return sources[i]->sb[j]; }
  return NULL;
}

static void sb_free(struct sbuf * s)
{
  int i, j, k;
  for (i = 0; i < s->ntb; i++) {
    struct tbuf * b = &s->tb[i];
    for (j = 0; j < b->n; j++) frame_free(&b->f[j]);
    free(b->f);
    if (b->has_pend) frame_free(&b->pend);
    for (k = 0; k < b->t.ncfg; k++) free(b->t.cfg[k].data);
  }
  free(s->in);
  free(s->moof);
  free(s);
}

static void ms_free(struct msrc * ms)
{
  int i;
  for (i = 0; i < ms->nsb; i++) sb_free(ms->sb[i]);
  for (i = 0; i < MAX_MS; i++) if (sources[i] == ms) sources[i] = NULL;
  free(ms);
}

static int out_err(struct wa_out * o, const char * m)
{
  snprintf(o->errbuf, sizeof o->errbuf, "%s", m);
  o->error = o->errbuf;
  return -1;
}

/* the type addSourceBuffer was given: WebM or ISO BMFF; audio only */
static int sb_type(const char * type, int * webm, int * raw, int * audio_only)
{
  *raw = 0;
  if (!strncasecmp(type, "video/webm", 10) || !strncasecmp(type, "audio/webm", 10)) *webm = 1;
  else if (!strncasecmp(type, "video/mp4", 9) || !strncasecmp(type, "audio/mp4", 9)) *webm = 0;
  else if (!strncasecmp(type, "audio/mpeg", 10) && (!type[10] || type[10] == ';' || type[10] == ' ')) { *webm = 0; *raw = 'm'; }
  else if (!strncasecmp(type, "audio/aac", 9) && (!type[9] || type[9] == ';' || type[9] == ' ')) { *webm = 0; *raw = 'a'; }
  else return -1;
  *audio_only = !strncasecmp(type, "audio/", 6);
  return 0;
}

static long long time_us(double v)
{
  if (v != v) return UNSET;
  if (v >= 1e18) return INF;
  if (v <= -1e18) return -INF;
  return (long long)(v * 1e6 + (v < 0 ? -0.5 : 0.5));
}

/* mse/1's operations: see mse.h. Times in seconds, ranges as a blob of
   doubles */
int mse_call(int owner, int group, const char * op, const struct wa_args * a, struct wa_out * o)
{
  const double * n = a->n;
  int i;
  o->nn = o->nb = 0;
  o->error = NULL;
  if (!strcmp(op, "forget")) {
    for (i = 0; i < MAX_MS; i++)
      if (sources[i] && sources[i]->owner == owner && sources[i]->group == group) {
        if (!sources[i]->playing) ms_free(sources[i]);
        else sources[i]->owner = -1;            /* (freed when its session ends, as msFree's) */
      }
    return 0;
  }
  if (!strcmp(op, "msNew")) {
    struct msrc * ms;
    for (i = 0; i < MAX_MS && sources[i]; i++) {}
    if (i == MAX_MS) return out_err(o, "QuotaExceededError: too many MediaSources");
    if (!(ms = calloc(1, sizeof *ms))) return out_err(o, "mse: out of memory");
    ms->id = next_id++;
    ms->owner = owner;
    ms->group = group;
    ms->duration = UNSET;
    sources[i] = ms;
    o->n[o->nn++] = ms->id;
    return 0;
  }
  if (!strcmp(op, "msFree")) {
    struct msrc * ms;
    if (a->nn < 1 || !(ms = find_ms((int)n[0])) || ms->owner != owner) return out_err(o, "mse: no such MediaSource");
    if (!ms->playing) ms_free(ms);
    else ms->owner = -1;                        /* (freed when its session ends) */
    return 0;
  }
  if (!strcmp(op, "msReady")) {                  /* [ms]: the element has its metadata */
    struct msrc * ms;
    if (a->nn < 1 || !(ms = find_ms((int)n[0])) || ms->owner != owner) return out_err(o, "mse: no such MediaSource");
    ms->ready = 1;
    return 0;
  }
  if (!strcmp(op, "msDuration") || !strcmp(op, "msEnded")) {
    struct msrc * ms;
    if (a->nn < 2 || !(ms = find_ms((int)n[0])) || ms->owner != owner) return out_err(o, "mse: no such MediaSource");
    if (op[2] == 'D') {
      ms->duration = time_us(n[1]);
      if (ms->playing && ms->playing->opened && ms->playing->rate)
        ms->playing->duration = ms->duration == UNSET || ms->duration == INF ? -1 : ms->duration * ms->playing->rate / 1000000;
    } else {
      ms->ended = n[1] != 0;
      if (ms->playing) ms->playing->src->ended = ms->ended;
    }
    return 0;
  }
  if (!strcmp(op, "sbAdd")) {
    struct msrc * ms;
    struct sbuf * s;
    char type[160];
    int webm, raw, audio_only;
    if (a->nn < 1 || a->nb < 1 || !(ms = find_ms((int)n[0])) || ms->owner != owner) return out_err(o, "mse: no such MediaSource");
    snprintf(type, sizeof type, "%.*s", (int)(a->blen[0] < sizeof type - 1 ? a->blen[0] : sizeof type - 1), a->b[0]);
    if (sb_type(type, &webm, &raw, &audio_only) < 0 || !*media_can_play(type))
      return out_err(o, "NotSupportedError: a type mediad does not play from a MediaSource");
    if (ms->nsb == MAX_SB) return out_err(o, "QuotaExceededError: too many SourceBuffers");
    if (!(s = calloc(1, sizeof *s))) return out_err(o, "mse: out of memory");
    s->id = next_id++;
    s->ms = ms;
    s->webm = webm;
    s->raw = raw;
    s->sequence = raw != 0;               /* (generating timestamps: sequence mode) */
    s->audio_only = audio_only;
    s->win_end = INF;
    s->group_start = UNSET;
    s->group_end = 0;                     /* (the specification's initial value) */
    s->quota = audio_only ? (12u << 20) : (48u << 20);
    s->tc_scale = 1000000;
    s->info_duration = -1;
    ms->sb[ms->nsb++] = s;
    o->n[o->nn++] = s->id;
    return 0;
  }
  {
    struct msrc * ms;
    struct sbuf * s;
    struct span * r;
    int k;
    if (a->nn < 1 || !(s = find_sb((int)n[0], &ms)) || ms->owner != owner) return out_err(o, "mse: no such SourceBuffer");
    if (!strcmp(op, "sbRemove")) {
      if (ms->playing) mse_forget(ms->playing, s);
      for (i = 0; i < ms->nsb; i++)
        if (ms->sb[i] == s) { memmove(ms->sb + i, ms->sb + i + 1, (size_t)(ms->nsb - i - 1) * sizeof s); ms->nsb--; break; }
      sb_free(s);
      return 0;
    }
    if (!strcmp(op, "sbAppend")) {
      /* [sb, timestampOffset, appendWindowStart, appendWindowEnd,
         sequence] [bytes] -> [1 (0: an append error), the offset changed,
         timestampOffset, initialization segments, their duration, the
         group's end, the highest end] [ranges, the last initialization
         segment's tracks (or the error)] */
      int ok;
      if (a->nn < 5 || a->nb < 1) return out_err(o, "mse: sbAppend's arguments");
      s->ts_offset = time_us(n[1]);
      if (s->ts_offset == UNSET) s->ts_offset = 0;
      s->win_start = time_us(n[2]);
      s->win_end = time_us(n[3]);
      s->sequence = n[4] != 0;
      s->offset_changed = 0;
      s->inits = 0;
      s->err[0] = 0;
      if (s->in_len + a->blen[0] > s->in_cap) {
        size_t cap = s->in_len + a->blen[0] + 65536;
        unsigned char * b = realloc(s->in, cap);
        if (!b) return out_err(o, "QuotaExceededError: no memory for the bytes");
        s->in = b;
        s->in_cap = cap;
      }
      memcpy(s->in + s->in_len, a->b[0], a->blen[0]);
      s->in_len += a->blen[0];
      ok = parse(s) == 0;
      if (!ok) reset_parser(s);
      o->n[o->nn++] = ok;
      o->n[o->nn++] = s->offset_changed;
      o->n[o->nn++] = s->ts_offset / 1e6;
      o->n[o->nn++] = s->inits;
      o->n[o->nn++] = s->init_duration == UNSET ? NAN : s->init_duration == INF ? HUGE_VAL : s->init_duration / 1e6;
      o->n[o->nn++] = s->group_end == UNSET ? NAN : s->group_end / 1e6;
      {
        long long hi = UNSET;
        for (i = 0; i < s->ntb; i++) if (s->tb[i].highest_end != UNSET && s->tb[i].highest_end > hi) hi = s->tb[i].highest_end;
        for (i = 0; i < s->ntb; i++) {
          int j;
          for (j = 0; j < s->tb[i].n; j++) if (s->tb[i].f[j].pts + s->tb[i].f[j].dur > hi) hi = s->tb[i].f[j].pts + s->tb[i].f[j].dur;
        }
        o->n[o->nn++] = hi == UNSET ? NAN : hi / 1e6;
      }
      o->n[o->nn++] = s->state == PARSING_MEDIA;
      k = sb_ranges(s, &r);
      if (put_ranges(o, r, k) < 0) { free(r); return out_err(o, "mse: out of memory"); }
      free(r);
      {
        const char * d = ok ? s->tracks_desc : s->err;
        o->b[o->nb] = strdup(d);
        o->blen[o->nb] = o->b[o->nb] ? (unsigned int)strlen(d) : 0;
        o->nb++;
      }
      return 0;
    }
    if (!strcmp(op, "sbStats")) {                 /* [sb] -> [each track: kind, frames, keys, bytes] */
      for (i = 0; i < s->ntb && o->nn + 4 <= 64; i++) {
        int j, keys = 0;
        for (j = 0; j < s->tb[i].n; j++) keys += s->tb[i].f[j].key;
        o->n[o->nn++] = s->tb[i].t.kind;
        o->n[o->nn++] = s->tb[i].n;
        o->n[o->nn++] = keys;
        o->n[o->nn++] = (double)s->tb[i].bytes;
      }
      return 0;
    }
    if (!strcmp(op, "sbHighest")) {               /* [sb] -> [the highest frame start, s; NaN none] */
      long long hi = UNSET;
      for (i = 0; i < s->ntb; i++) {
        int j;
        for (j = 0; j < s->tb[i].n; j++) if (s->tb[i].f[j].pts > hi) hi = s->tb[i].f[j].pts;
      }
      o->n[o->nn++] = hi == UNSET ? NAN : hi / 1e6;
      return 0;
    }
    if (!strcmp(op, "sbEnd")) {                   /* [sb] -> [its track buffers' highest end, s; NaN none] */
      long long hi = UNSET;
      for (i = 0; i < s->ntb; i++) {
        int j;
        for (j = 0; j < s->tb[i].n; j++) if (s->tb[i].f[j].pts + s->tb[i].f[j].dur > hi) hi = s->tb[i].f[j].pts + s->tb[i].f[j].dur;
      }
      o->n[o->nn++] = hi == UNSET ? NAN : hi / 1e6;
      return 0;
    }
    if (!strcmp(op, "sbBuffered")) {
      k = sb_ranges(s, &r);
      if (put_ranges(o, r, k) < 0) { free(r); return out_err(o, "mse: out of memory"); }
      free(r);
      return 0;
    }
    if (!strcmp(op, "sbRemoveRange")) {           /* [sb, start, end] -> [ranges] */
      if (a->nn < 3) return out_err(o, "mse: sbRemoveRange's arguments");
      remove_range(s, time_us(n[1]), time_us(n[2]));
      k = sb_ranges(s, &r);
      if (put_ranges(o, r, k) < 0) { free(r); return out_err(o, "mse: out of memory"); }
      free(r);
      return 0;
    }
    if (!strcmp(op, "sbMode")) {                  /* [sb, sequence, timestampOffset (NaN: as it is)] */
      if (a->nn < 3) return out_err(o, "mse: sbMode's arguments");
      /* (sequence: a new coded frame group from the group's end, or from
         the timestampOffset set) */
      if (n[1] != 0 && !s->sequence) s->group_start = s->group_end;
      s->sequence = n[1] != 0;
      if (s->sequence && n[2] == n[2]) s->group_start = time_us(n[2]);
      return 0;
    }
    if (!strcmp(op, "sbAbort")) {                 /* [sb, sequence] */
      s->sequence = a->nn > 1 && n[1] != 0;
      reset_parser(s);
      return 0;
    }
    if (!strcmp(op, "sbEvict")) {                 /* [sb, currentTime, bytes] -> [room] */
      if (a->nn < 3) return out_err(o, "mse: sbEvict's arguments");
      o->n[o->nn++] = evict(s, time_us(n[1]), (size_t)n[2]);
      return 0;
    }
    if (!strcmp(op, "sbChangeType")) {            /* [sb] [type] */
      char type[160];
      int webm, raw, audio_only;
      if (a->nb < 1) return out_err(o, "mse: sbChangeType's arguments");
      snprintf(type, sizeof type, "%.*s", (int)(a->blen[0] < sizeof type - 1 ? a->blen[0] : sizeof type - 1), a->b[0]);
      if (sb_type(type, &webm, &raw, &audio_only) < 0 || !*media_can_play(type)) return out_err(o, "NotSupportedError: a type mediad does not play from a MediaSource");
      s->webm = webm;
      if (raw && !s->sequence) { s->sequence = 1; s->group_start = s->group_end; }
      s->raw = raw;
      s->audio_only = audio_only && s->audio_only;
      reset_parser(s);
      return 0;
    }
  }
  return out_err(o, "mse: no such operation");
}

/* ---- playback: a session's media from a MediaSource (format_mse) ---- */

struct mplay {
  struct msrc * ms;
  struct tbuf * at, * vt;                /* its audio and video track buffers */
  struct codec c;
  int c_open, acfg, vcfg;
  long long apos;                        /* the sound's next frame: its start (µs), UNSET the first there is */
  long long vdts;                        /* the video's next frame: the first decoded at or after */
  int vneedkey;
  struct source src;                     /* (none fed: its `ended`, the MediaSource's) */
};

/* a SourceBuffer [s] removed while its MediaSource plays [m]: its tracks
   gone with it, the sound's decoder too (opened on their configuration);
   what was played from them ends, as MSE's removeSourceBuffer has it (they
   were read freed: mediad killed at the next seek, on Bluesky) */
static void mse_forget(struct media * m, const struct sbuf * s)
{
  struct mplay * p = m->st;
  if (!p) return;
  if (p->at >= s->tb && p->at < s->tb + s->ntb) {
    if (p->c_open && p->c.close) p->c.close(&p->c);
    p->c_open = 0;
    p->at = NULL;
  }
  if (p->vt >= s->tb && p->vt < s->tb + s->ntb) p->vt = NULL;
}

/* the first frame of b (decode order) at or after decode time t */
static int at_or_after(const struct tbuf * b, long long t)
{
  int lo = 0, hi = b->n;
  while (lo < hi) {
    int mid = (lo + hi) / 2;
    if (b->f[mid].dts < t) lo = mid + 1; else hi = mid;
  }
  return lo;
}

static int open_audio(struct media * m, struct mplay * p, int cfg)
{
  const struct mconfig * c = &p->at->t.cfg[cfg];
  if (p->c_open && p->c.close) p->c.close(&p->c);
  p->c_open = 0;
  memset(&p->c, 0, sizeof p->c);
  if (codec_open(m, &p->c, c->codec, c->data, c->len, c->rate, c->channels) != MEDIA_OK) return MEDIA_ERROR;
  p->c_open = 1;
  p->acfg = cfg;
  return MEDIA_OK;
}

/* the tracks once every SourceBuffer has had its first initialization
   segment: the first audio and video tracks, their configurations */
static int mse_open(struct media * m)
{
  struct mplay * p = m->st;
  struct msrc * ms = p->ms;
  int i, j;
  if (!ms->nsb || !ms->ready) return MEDIA_MORE;
  for (i = 0; i < ms->nsb; i++) if (!ms->sb[i]->first_init) return MEDIA_MORE;
  for (i = 0; i < ms->nsb; i++)
    for (j = 0; j < ms->sb[i]->ntb; j++) {
      struct tbuf * b = &ms->sb[i]->tb[j];
      if (b->t.kind == 'a' && !p->at) p->at = b;
      if (b->t.kind == 'v' && !p->vt) p->vt = b;
    }
  if (p->at) {
    if (open_audio(m, p, 0) != MEDIA_OK) return MEDIA_ERROR;
    m->rate = p->c.rate;
    m->channels = p->c.channels;
    m->codec = p->c.name;
  } else {
    m->codec = NULL;                      /* (video alone: a timeline of milliseconds) */
    m->rate = 1000;
    m->channels = 2;
  }
  if (p->vt) {
    const struct mconfig * c = &p->vt->t.cfg[0];
    m->vcodec = c->codec;
    m->vwidth = c->width;
    m->vheight = c->height;
    m->vconfig = c->data;
    m->vconfig_len = c->len;
    p->vcfg = 0;
  }
  m->duration = ms->duration == UNSET || ms->duration == INF ? -1 : ms->duration * m->rate / 1000000;
  p->apos = UNSET;
  p->vdts = LLONG_MIN;
  p->vneedkey = 1;
  return MEDIA_OK;
}

/* the sound's next frame decoded; a gap of half a second at most played
   as silence (the clock right); a longer one waited for */
static int mse_decode(struct media * m)
{
  struct mplay * p = m->st;
  struct tbuf * b = p->at;
  struct mframe * f;
  int i;
  if (!b) return MEDIA_END;
  if (p->apos == UNSET) {
    long long first = INF;
    for (i = 0; i < b->n; i++) if (b->f[i].pts < first) first = b->f[i].pts;
    if (first == INF) return p->ms->ended ? MEDIA_END : MEDIA_MORE;
    p->apos = first;
    media_at(m, first * m->rate / 1000000);
  }
  i = at_or_after(b, p->apos - 1000);
  if (i >= b->n) return p->ms->ended ? MEDIA_END : MEDIA_MORE;
  f = &b->f[i];
  if (f->pts > p->apos + 1000) {
    long long gap = f->pts - p->apos;
    int frames, room;
    if (gap > 500000 && !p->ms->ended) return MEDIA_MORE;
    if (m->target >= 0 && !m->at_known) { p->apos = f->pts; media_at(m, f->pts * m->rate / 1000000); }
    else {
      static const short zeros[2 * 1024];
      frames = (int)(gap * m->rate / 1000000);
      room = media_room(m);
      if (frames > room) frames = room;
      if (frames > 1024) frames = 1024;
      if (frames > 0) {
        media_emit_s16(m, zeros, frames, 2, ORDER_WAV);
        p->apos += (long long)frames * 1000000 / m->rate;
        return MEDIA_OK;
      }
      p->apos = f->pts;
    }
  }
  if (f->cfg != p->acfg && open_audio(m, p, f->cfg) != MEDIA_OK) return MEDIA_ERROR;
  if (m->target >= 0) media_at(m, f->pts * m->rate / 1000000);
  p->apos = f->pts + f->dur;
  return p->c.decode(m, &p->c, f->data, f->len);
}

/* the video's next frame (decode order) */
static int mse_video(struct media * m, struct vpacket * pk)
{
  struct mplay * p = m->st;
  struct tbuf * b = p->vt;
  int i;
  if (!b) return MEDIA_END;
  for (i = at_or_after(b, p->vdts); i < b->n; i++) {
    struct mframe * f = &b->f[i];
    p->vdts = f->dts + 1;
    if (p->vneedkey && !f->key) continue;
    p->vneedkey = 0;
    if (f->cfg != p->vcfg) {
      const struct mconfig * c = &b->t.cfg[f->cfg];
      m->vcodec = c->codec;
      m->vconfig = c->data;
      m->vconfig_len = c->len;
      p->vcfg = f->cfg;
      pk->reconfig = 1;
    }
    pk->data = f->data;
    pk->len = f->len;
    pk->pts = f->pts;
    pk->key = f->key;
    return MEDIA_OK;
  }
  return p->ms->ended ? MEDIA_END : MEDIA_MORE;
}

/* a seek: the sound from the frame its place is in, the video from the
   random access point before it */
static int mse_seek(struct media * m, long long frame, size_t * need)
{
  struct mplay * p = m->st;
  long long t = frame * 1000000 / (m->rate ? m->rate : 1);
  int i;
  *need = (size_t)-1;
  if (p->at) {
    long long best = UNSET;
    for (i = 0; i < p->at->n; i++) if (p->at->f[i].pts <= t && p->at->f[i].pts > best) best = p->at->f[i].pts;
    p->apos = best != UNSET && best + 500000 > t ? best : t;
    if (p->c_open && p->c.reset) p->c.reset(&p->c);
    media_at(m, p->apos * m->rate / 1000000);
  }
  if (p->vt) {
    long long best = UNSET, dts = 0;
    for (i = 0; i < p->vt->n; i++)
      if (p->vt->f[i].key && p->vt->f[i].pts <= t && p->vt->f[i].pts > best) { best = p->vt->f[i].pts; dts = p->vt->f[i].dts; }
    p->vdts = best != UNSET ? dts : t;
    p->vneedkey = 1;
  }
  return MEDIA_OK;
}

static void mse_close(struct media * m)
{
  struct mplay * p = m->st;
  if (!p) return;
  if (p->c_open && p->c.close) p->c.close(&p->c);
  p->ms->playing = NULL;
  if (p->ms->owner == -1) ms_free(p->ms);        /* (the page let it go meanwhile) */
  free(p);
  m->st = NULL;
}

const struct format format_mse = { "mse", mse_open, mse_decode, mse_close, mse_seek, mse_video };

int mse_attach(struct media * m, int id, const char ** err)
{
  struct msrc * ms = find_ms(id);
  struct mplay * p;
  if (!ms) { *err = "no such MediaSource"; return -1; }
  if (ms->playing) { *err = "the MediaSource is attached to another media element"; return -1; }
  if (!(p = calloc(1, sizeof *p))) { *err = "mediad: out of memory"; return -1; }
  p->ms = ms;
  p->src.ended = ms->ended;
  ms->playing = m;
  m->src = &p->src;
  m->st = p;
  m->fmt = &format_mse;
  m->duration = -1;
  m->limit = -1;
  m->target = -1;
  return 0;
}

/* ---- a fragmented MP4 file (mp4.c's, choice 12's leftover from V2):
   played through a MediaSource of its own, not a page's, its bytes
   appended to its one SourceBuffer as they arrive; ended once all of
   them are in, its duration then the highest end time ---- */

struct fplay {
  struct mplay p;                        /* (first: format_mse's calls take it) */
  struct sbuf * sb;
  size_t fed;                            /* the file's next byte to append */
  /* a long file's (choice 13): its fragments' index (each one's time and
     place: sidx's, or mfra's tfra), read once (idx_read); the mfra's
     search at the file's end (probe); a seek's search (seek_t, its
     tries); a place estimated: the next moof found there (resync) */
  struct { long long t; size_t at; } * idx;
  int nidx, idx_read, probe, resync, tries;
  size_t mfra_at, mfra_len;
  long long seek_t;
};

#define F_AHEAD  (20 * 1000000LL)       /* parsed ahead of the playing, at most */
#define F_BEHIND (10 * 1000000LL)       /* kept behind it */
#define F_PIECE  (256u << 10)           /* appended at a time */

static int idx_add(struct fplay * fp, long long t, size_t at)
{
  void * n = realloc(fp->idx, (size_t)(fp->nidx + 1) * sizeof fp->idx[0]);
  if (!n) return -1;
  fp->idx = n;
  fp->idx[fp->nidx].t = t;
  fp->idx[fp->nidx].at = at;
  fp->nidx++;
  return 0;
}

/* a sidx box (ISO 14496-12, 8.16.3) at off, its body b: each
   subsegment's time and place, and the media's duration */
static void read_sidx(struct fplay * fp, const unsigned char * b, unsigned long long n, size_t end)
{
  unsigned int scale, count, i, v;
  unsigned long long t, first;
  const unsigned char * q;
  size_t at;
  if (n < 24) return;
  v = b[0];
  scale = u32(b + 8);
  if (!scale) return;
  if (v == 0) { t = u32(b + 12); first = u32(b + 16); q = b + 20; }
  else { if (n < 32) return; t = u64(b + 12); first = u64(b + 20); q = b + 28; }
  count = u16(q + 2);
  q += 4;
  at = end + (size_t)first;
  for (i = 0; i < count && (unsigned long long)(q - b) + 12 <= n; i++, q += 12) {
    unsigned int size = u32(q) & 0x7FFFFFFF, d = u32(q + 4);
    if (u32(q) >> 31) return;                    /* (a reference to another sidx: not followed) */
    if (idx_add(fp, (long long)(t * 1000000 / scale), at) < 0) return;
    at += size;
    t += d;
  }
  fp->p.ms->duration = (long long)(t * 1000000 / scale);
}

/* an mfra's tfra (8.8.10) of the first track: each fragment's time and
   moof's place; the duration: the last's time and a fragment more */
static void read_mfra(struct fplay * fp, const unsigned char * b, unsigned long long n)
{
  struct sbuf * s = fp->sb;
  unsigned long long at = 0, l;
  unsigned int type;
  const unsigned char * body;
  while (at + 8 <= n && box(b + at, n - at, &type, &body, &l)) {
    at = (unsigned long long)(body - b) + l;
    if (type == T('t','f','r','a') && l >= 16 && s->ntb > 0) {
      unsigned int v = body[0], id = u32(body + 4), sizes = u32(body + 8), count = u32(body + 12), i;
      unsigned int skip = ((sizes >> 4) & 3) + ((sizes >> 2) & 3) + (sizes & 3) + 3;
      const unsigned char * q = body + 16;
      struct tbuf * t = track(s, (int)id);
      if (!t || !t->t.scale || fp->nidx) continue;
      for (i = 0; i < count; i++) {
        unsigned long long tm, off;
        if (v == 1) { if ((unsigned long long)(q - body) + 16 + skip > l) break; tm = u64(q); off = u64(q + 8); q += 16; }
        else { if ((unsigned long long)(q - body) + 8 + skip > l) break; tm = u32(q); off = u32(q + 4); q += 8; }
        q += skip;
        if (idx_add(fp, us_of((long long)tm - t->t.edit, t->t.scale) + t->t.shift, (size_t)off) < 0) break;
      }
      if (fp->nidx > 1)
        fp->p.ms->duration = fp->idx[fp->nidx - 1].t + (fp->idx[fp->nidx - 1].t - fp->idx[0].t) / (fp->nidx - 1);
    }
  }
}

/* the index, once: a sidx among the first boxes; else the mfra the file's
   last 16 bytes (its mfro) point to, read there and the reading resumed:
   MEDIA_OK, or MEDIA_MORE (its bytes awaited) */
static int f_index(struct media * m, struct fplay * fp)
{
  struct source * src = m->src;
  const unsigned char * b;
  if (fp->idx_read || !src->jumps || !src->eof_known || !fp->sb->first_init) return MEDIA_OK;
  if (fp->probe == 0) {
    size_t at = 0;
    unsigned long long l;
    unsigned int type;
    const unsigned char * body;
    while ((b = source_at(src, at, 16)) != NULL) {
      unsigned long long size = u32(b);
      if (size == 1) size = u64(b + 8);
      type = u32(b + 4);
      if (type == T('m','o','o','f') || type == T('m','d','a','t') || size < 8) break;
      if (type == T('s','i','d','x') && (b = source_at(src, at, (size_t)size)) && box(b, size, &type, &body, &l)) {
        read_sidx(fp, body, l, at + (size_t)size);
        fp->idx_read = 1;
        if (m->opened && m->rate > 0 && fp->p.ms->duration != UNSET) m->duration = fp->p.ms->duration * m->rate / 1000000;
        return MEDIA_OK;
      }
      at += (size_t)size;
    }
    if (src->eof < 16) { fp->idx_read = 1; return MEDIA_OK; }
    fp->probe = 1;
  }
  if (fp->probe == 1) {                          /* the mfro */
    source_want_range(src, src->eof - 16, 16);
    if (!(b = source_at(src, src->eof - 16, 16))) return MEDIA_MORE;
    if (u32(b + 4) != T('m','f','r','o') || u32(b + 12) < 16 || u32(b + 12) > src->eof || u32(b + 12) > (16u << 20)) {
      fp->idx_read = 1; fp->probe = 0; source_want(src, fp->fed); return MEDIA_OK;
    }
    fp->mfra_len = u32(b + 12);
    fp->mfra_at = src->eof - fp->mfra_len;
    fp->probe = 2;
  }
  source_want_range(src, fp->mfra_at, fp->mfra_len);
  if (!(b = source_at(src, fp->mfra_at, fp->mfra_len))) return MEDIA_MORE;
  {
    unsigned long long l;
    unsigned int type;
    const unsigned char * body;
    if (box(b, fp->mfra_len, &type, &body, &l) && type == T('m','f','r','a')) read_mfra(fp, body, l);
  }
  fp->idx_read = 1;
  fp->probe = 0;
  if (m->opened && m->rate > 0 && fp->p.ms->duration != UNSET) m->duration = fp->p.ms->duration * m->rate / 1000000;
  source_want(src, fp->fed);                     /* (back where the reading was) */
  return MEDIA_OK;
}

/* the playing's place (µs): the slower of the sound's and the video's
   (UNSET: one of them not started) */
static long long f_pos(const struct fplay * fp)
{
  long long a = fp->p.at ? fp->p.apos : INF, v = fp->p.vt ? fp->p.vdts : INF;
  if (a == UNSET || v == LLONG_MIN) return UNSET;
  if (a == INF && v == INF) return UNSET;
  return a < v ? a : v;
}

/* the highest end of the frames buffered */
static long long f_high(const struct sbuf * s)
{
  long long hi = UNSET;
  int i, j;
  for (i = 0; i < s->ntb; i++)
    for (j = 0; j < s->tb[i].n; j++) if (s->tb[i].f[j].pts + s->tb[i].f[j].dur > hi) hi = s->tb[i].f[j].pts + s->tb[i].f[j].dur;
  return hi;
}

/* the bytes arrived since, appended and parsed (a long file's: as far as
   F_AHEAD past the playing; the frames F_BEHIND before it evicted) */
static int f_pump(struct media * m)
{
  struct fplay * fp = m->st;
  struct sbuf * s = fp->sb;
  struct msrc * ms = fp->p.ms;
  long long pos = f_pos(fp);
  int windowed = m->src->jumps && m->src->eof_known;
  int r = f_index(m, fp);
  if (r != MEDIA_OK) return r;
  for (;;) {
    size_t n = source_avail(m->src, fp->fed);
    const unsigned char * b;
    if (windowed && pos != UNSET && s->first_init) {
      long long hi = f_high(s);
      if (hi != UNSET && hi - pos > F_AHEAD) break;
    }
    if (n == 0) { if (windowed && !ms->ended) source_want(m->src, fp->fed); break; }
    if (windowed && n > F_PIECE) n = F_PIECE;
    if (!(b = source_at(m->src, fp->fed, n))) return media_fail(m, "mediad: a fragmented MP4 file's bytes gone");
    if (fp->resync) {                            /* (an estimated place: from the next moof) */
      size_t i;
      for (i = 4; i + 4 <= n; i++)
        if (!memcmp(b + i, "moof", 4) && u32(b + i - 4) >= 16 && u32(b + i - 4) < (64u << 20)) break;
      if (i + 4 > n) { fp->fed += n > 8 ? n - 8 : n; continue; }
      fp->fed += i - 4;
      fp->resync = 0;
      continue;
    }
    if (s->in_len + n > s->in_cap) {
      size_t cap = s->in_len + n + 65536;
      unsigned char * nb = realloc(s->in, cap);
      if (!nb) return media_fail(m, "mediad: out of memory");
      s->in = nb;
      s->in_cap = cap;
    }
    memcpy(s->in + s->in_len, b, n);
    s->in_len += n;
    fp->fed += n;
    s->err[0] = 0;
    if (parse(s) < 0) return media_fail(m, "a fragmented MP4 file that does not parse");
    if (ms->duration == UNSET && s->first_init && s->init_duration != UNSET && s->init_duration != INF && s->init_duration > 0)
      ms->duration = s->init_duration;
    if (!windowed) continue;
    if (!fp->idx_read && s->first_init) { if ((r = f_index(m, fp)) != MEDIA_OK) return r; }
  }
  if (windowed) {
    source_keep(m->src, 0, fp->fed - (s->in_len < fp->fed ? s->in_len : 0));
    /* the frames well behind the playing: up to its last random access
       point before then, the earliest track's */
    if (pos != UNSET && pos > F_BEHIND) {
      long long cut = INF;
      int i, j;
      for (i = 0; i < s->ntb; i++) {
        long long k = UNSET;
        for (j = 0; j < s->tb[i].n; j++)
          if (s->tb[i].f[j].key && s->tb[i].f[j].pts <= pos - F_BEHIND && s->tb[i].f[j].pts > k) k = s->tb[i].f[j].pts;
        if (k != UNSET && k < cut) cut = k;
      }
      if (cut != INF && cut > 0) remove_range(s, -INF, cut);
    }
  }
  if (m->src->ended && !ms->ended && source_avail(m->src, fp->fed) == 0
      && (!m->src->eof_known || fp->fed >= m->src->eof)) {
    long long hi = f_high(s);
    ms->ended = 1;
    if (hi != UNSET) ms->duration = hi;            /* (exact now: an index's was a fragment out) */
  }
  if (m->opened && m->rate > 0 && ms->duration != UNSET && ms->duration != INF) m->duration = ms->duration * m->rate / 1000000;
  return MEDIA_OK;
}

static int f_open(struct media * m)
{
  int r = f_pump(m);
  if (r == MEDIA_ERROR) return MEDIA_ERROR;
  return mse_open(m);
}

static int f_decode(struct media * m)
{
  struct fplay * fp = m->st;
  int r = f_pump(m);
  if (r == MEDIA_ERROR) return MEDIA_ERROR;
  if (r == MEDIA_MORE && fp->probe) return MEDIA_MORE;
  return mse_decode(m);
}

static int f_video(struct media * m, struct vpacket * pk)
{
  struct fplay * fp = m->st;
  int r = f_pump(m);
  if (r == MEDIA_ERROR) return MEDIA_ERROR;
  if (r == MEDIA_MORE && fp->probe) return MEDIA_MORE;
  return mse_video(m, pk);
}

/* whether the frames at t are buffered: each track's from a random
   access point at or before t, to past it */
static int f_has(const struct sbuf * s, long long t)
{
  int i, j, any = 0;
  for (i = 0; i < s->ntb; i++) {
    int key = 0, past = 0;
    if (!s->tb[i].n) return 0;
    for (j = 0; j < s->tb[i].n; j++) {
      const struct mframe * f = &s->tb[i].f[j];
      if (f->key && f->pts <= t + 1000) key = 1;
      if (f->pts + f->dur > t) past = 1;
    }
    if (!key || !past) return 0;
    any = 1;
  }
  return any;
}

/* a seek: within the frames buffered, format_mse's; else the parser put
   at the fragment before the place (the index's, else a place estimated
   and refined), the frames there awaited */
static int ms_duration_known(const struct msrc * ms) { return ms->duration != UNSET && ms->duration != INF && ms->duration > 0; }

static int f_seek(struct media * m, long long frame, size_t * need)
{
  struct fplay * fp = m->st;
  struct sbuf * s = fp->sb;
  struct source * src = m->src;
  long long t = frame * 1000000 / (m->rate ? m->rate : 1);
  int r;
  if (!src->jumps || !src->eof_known || f_has(s, t)) { fp->seek_t = UNSET; return mse_seek(m, frame, need); }
  if (fp->seek_t != t) {
    size_t at = 0;
    long long hi = f_high(s);
    int i;
    fp->seek_t = t;
    fp->tries = 0;
    for (i = 0; i < fp->nidx; i++) if (fp->idx[i].t <= t) at = fp->idx[i].at;
    if (!fp->nidx) {
      long long d = s->ntb && ms_duration_known(fp->p.ms) ? fp->p.ms->duration : (hi > 0 ? hi * (long long)(src->eof / (fp->fed ? fp->fed : 1)) : 0);
      at = d > 0 ? (size_t)((double)src->eof * ((double)t / (double)d)) : 0;
      fp->resync = 1;
    }
    else fp->resync = 0;
    reset_parser(s);
    remove_range(s, -INF, INF);
    fp->fed = at;
    source_want(src, at);
  }
  r = f_pump(m);
  if (r == MEDIA_ERROR) return MEDIA_ERROR;
  if (f_has(s, t)) { fp->seek_t = UNSET; return mse_seek(m, frame, need); }
  /* (an estimate past the place: back, a few times) */
  {
    long long lo = INF;
    int i, j;
    for (i = 0; i < s->ntb; i++) for (j = 0; j < s->tb[i].n; j++) if (s->tb[i].f[j].pts < lo) lo = s->tb[i].f[j].pts;
    if (lo != INF && lo > t && fp->tries < 6) {
      long long hi = f_high(s);
      double rate = hi > lo ? (double)fp->fed / (double)hi : 0;
      size_t back = (size_t)((double)(lo - t) * (rate > 0 ? rate : 0)) + (1u << 20);
      fp->tries++;
      reset_parser(s);
      remove_range(s, -INF, INF);
      fp->fed = fp->fed > back + (4u << 20) ? fp->fed - back - (4u << 20) : 0;
      fp->resync = 1;
      source_want(src, fp->fed);
    }
  }
  if (src->ended && source_avail(src, fp->fed) == 0) return mse_seek(m, frame, need);
  return MEDIA_MORE;
}

static void f_close(struct media * m)
{
  struct fplay * fp = m->st;
  if (!fp) return;
  if (fp->p.c_open && fp->p.c.close) fp->p.c.close(&fp->p.c);
  ms_free(fp->p.ms);
  free(fp->idx);
  free(fp);
  m->st = NULL;
}

static const struct format format_fmp4 = { "mp4", f_open, f_decode, f_close, f_seek, f_video };

int mse_file(struct media * m, const char ** err)
{
  struct fplay * fp = calloc(1, sizeof *fp);
  struct msrc * ms = calloc(1, sizeof *ms);
  struct sbuf * s = calloc(1, sizeof *s);
  if (!fp || !ms || !s) { free(fp); free(ms); free(s); *err = "mediad: out of memory"; return -1; }
  ms->id = 0;                            /* (no page's: not among sources) */
  ms->owner = -2;
  ms->duration = UNSET;
  ms->ready = 1;
  ms->sb[0] = s;
  ms->nsb = 1;
  ms->playing = m;
  s->id = next_id++;
  s->ms = ms;
  s->win_end = INF;
  s->group_start = UNSET;
  s->group_end = 0;
  s->quota = MEDIA_MAX_BYTES;
  s->tc_scale = 1000000;
  s->info_duration = -1;
  fp->p.ms = ms;
  fp->sb = s;
  fp->seek_t = UNSET;
  m->st = fp;
  m->fmt = &format_fmp4;
  return 0;
}

