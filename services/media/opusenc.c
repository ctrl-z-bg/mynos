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
 * opusenc.c: Opus in Ogg encoded (mynos-dchy.65, for encode.c; RFC 7845):
 * libopus' encoder at 48000 Hz, packets of 20 ms, libogg's pages. The
 * head is the OpusHead page and the OpusTags page (the tags); the end
 * pads the last packet with silence, ends the stream, and its last
 * granule position trims the padding (the pre-skip counted).
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <opus.h>
#include <ogg/ogg.h>
#include "opusenc.h"

#define FRAME 960                /* 20 ms at 48000 Hz */
#define MAXPACKET 4000

struct opusenc {
  OpusEncoder * enc;
  ogg_stream_state os;
  int channels, floats, preskip;
  float * buf;                   /* a packet's samples, interleaved */
  int n;                         /* frames in it */
  int64_t packets, in_frames;
};

/* ---- bytes out ---- */
typedef struct { unsigned char * b; size_t n, cap; int err; } buf_t;

static void put(buf_t * o, const unsigned char * p, size_t n)
{
  if (o->n + n > o->cap) {
    size_t cap = o->cap ? o->cap : 16384;
    while (cap < o->n + n) cap *= 2;
    unsigned char * b = realloc(o->b, cap);
    if (!b) { o->err = 1; return; }
    o->b = b; o->cap = cap;
  }
  memcpy(o->b + o->n, p, n);
  o->n += n;
}

static void pages(struct opusenc * e, buf_t * o, int flush)
{
  ogg_page pg;
  while (flush ? ogg_stream_flush(&e->os, &pg) : ogg_stream_pageout(&e->os, &pg)) {
    put(o, pg.header, (size_t)pg.header_len);
    put(o, pg.body, (size_t)pg.body_len);
  }
}

static int packet(struct opusenc * e, buf_t * o, int last)
{
  unsigned char data[MAXPACKET];
  int len = opus_encode_float(e->enc, e->buf, FRAME, data, MAXPACKET);
  ogg_packet op;
  if (len < 0) return -1;
  e->packets++;
  memset(&op, 0, sizeof op);
  op.packet = data;
  op.bytes = len;
  op.e_o_s = last;
  /* (its granule: the samples decoded through it, the pre-skip's among
     them; the last one's: just the input's, the padding trimmed) */
  op.granulepos = last ? e->preskip + e->in_frames : e->packets * FRAME;
  op.packetno = 2 + e->packets;
  ogg_stream_packetin(&e->os, &op);
  pages(e, o, last);
  e->n = 0;
  return o->err ? -1 : 0;
}

/* ---- the interface ---- */

struct opusenc * opusenc_new(int channels, int floats, int kbits)
{
  struct opusenc * e;
  int err;
  if (channels < 1 || channels > 2) return NULL;
  if (!(e = calloc(1, sizeof *e))) return NULL;
  e->channels = channels; e->floats = floats;
  e->enc = opus_encoder_create(48000, channels, OPUS_APPLICATION_AUDIO, &err);
  e->buf = malloc(sizeof(float) * FRAME * channels);
  if (err != OPUS_OK || !e->enc || !e->buf) { opusenc_free(e); return NULL; }
  if (kbits > 0) opus_encoder_ctl(e->enc, OPUS_SET_BITRATE(kbits * 1000));
  opus_encoder_ctl(e->enc, OPUS_SET_COMPLEXITY(10));
  opus_encoder_ctl(e->enc, OPUS_GET_LOOKAHEAD(&e->preskip));
  ogg_stream_init(&e->os, (int)(rand() & 0x7FFFFFFF));
  return e;
}

void opusenc_free(struct opusenc * e)
{
  if (!e) return;
  if (e->enc) { opus_encoder_destroy(e->enc); ogg_stream_clear(&e->os); }
  free(e->buf);
  free(e);
}

static void le16(unsigned char * p, unsigned v) { p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8); }
static void le32(unsigned char * p, uint32_t v) { for (int k = 0; k < 4; k++) p[k] = (unsigned char)(v >> (8 * k)); }

int opusenc_head(struct opusenc * e, int ntags, const char * const * keys, const char * const * values,
                 const unsigned * lens, unsigned char ** out, size_t * n)
{
  buf_t o = { 0 };
  unsigned char head[19];
  ogg_packet op;
  static const char vendor[] = "MyNOS mediad (libopus)";
  size_t tlen = 8 + 4 + strlen(vendor) + 4;
  unsigned char * tags;
  size_t at;
  memcpy(head, "OpusHead", 8);
  head[8] = 1;
  head[9] = (unsigned char)e->channels;
  le16(head + 10, (unsigned)e->preskip);
  le32(head + 12, 48000);
  le16(head + 16, 0);
  head[18] = 0;
  memset(&op, 0, sizeof op);
  op.packet = head; op.bytes = 19; op.b_o_s = 1; op.packetno = 0;
  ogg_stream_packetin(&e->os, &op);
  pages(e, &o, 1);
  for (int i = 0; i < ntags; i++) tlen += 4 + strlen(keys[i]) + 1 + lens[i];
  if (!(tags = malloc(tlen))) { free(o.b); return -1; }
  memcpy(tags, "OpusTags", 8);
  le32(tags + 8, (uint32_t)strlen(vendor));
  memcpy(tags + 12, vendor, strlen(vendor));
  at = 12 + strlen(vendor);
  le32(tags + at, (uint32_t)ntags); at += 4;
  for (int i = 0; i < ntags; i++) {
    size_t kl = strlen(keys[i]);
    le32(tags + at, (uint32_t)(kl + 1 + lens[i])); at += 4;
    memcpy(tags + at, keys[i], kl); at += kl;
    tags[at++] = '=';
    memcpy(tags + at, values[i], lens[i]); at += lens[i];
  }
  memset(&op, 0, sizeof op);
  op.packet = tags; op.bytes = (long)tlen; op.packetno = 1;
  ogg_stream_packetin(&e->os, &op);
  pages(e, &o, 1);
  free(tags);
  if (o.err) { free(o.b); return -1; }
  *out = o.b; *n = o.n;
  return 0;
}

int opusenc_samples(struct opusenc * e, const void * pcm, int frames, unsigned char ** out, size_t * n)
{
  buf_t o = { 0 };
  const int16_t * s16 = pcm;
  const float * f32 = pcm;
  for (int i = 0; i < frames; i++) {
    for (int c = 0; c < e->channels; c++) {
      float x = e->floats ? f32[i * e->channels + c] : s16[i * e->channels + c] / 32768.f;
      e->buf[e->n * e->channels + c] = x == x ? x : 0.f;
    }
    e->in_frames++;
    if (++e->n == FRAME && packet(e, &o, 0) < 0) { free(o.b); return -1; }
  }
  *out = o.b; *n = o.n;
  return 0;
}

int opusenc_end(struct opusenc * e, unsigned char ** out, size_t * n)
{
  buf_t o = { 0 };
  /* (silence after the input, until the decoded samples reach the
     pre-skip and the input: the last granule may not pass the packets') */
  do {
    for (int i = e->n * e->channels; i < FRAME * e->channels; i++) e->buf[i] = 0.f;
    int last = (e->packets + 1) * FRAME >= e->preskip + e->in_frames;
    if (packet(e, &o, last) < 0) { free(o.b); return -1; }
    if (last) break;
  } while (1);
  *out = o.b; *n = o.n;
  return 0;
}
