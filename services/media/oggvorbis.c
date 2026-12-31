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
 * oggvorbis.c: Vorbis in Ogg encoded (mynos-dchy.66, for encode.c):
 * libvorbis's encoder (vorbisenc: its VBR quality, or an average bit
 * rate), libogg's pages. The head is the three header packets, flushed so
 * that the audio begins on a page of its own; the samples go through
 * vorbis_analysis, each packet to the stream as libvorbis gives it; the
 * end tells the encoder the stream ended and flushes the last page.
 */

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <vorbis/vorbisenc.h>
#include <ogg/ogg.h>
#include "oggvorbis.h"

struct oggvorbis {
  vorbis_info vi;
  vorbis_comment vc;
  vorbis_dsp_state vd;
  vorbis_block vb;
  ogg_stream_state os;
  int channels, floats, started;
};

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

static void pages(struct oggvorbis * e, buf_t * o, int flush)
{
  ogg_page pg;
  while (flush ? ogg_stream_flush(&e->os, &pg) : ogg_stream_pageout(&e->os, &pg)) {
    put(o, pg.header, (size_t)pg.header_len);
    put(o, pg.body, (size_t)pg.body_len);
  }
}

static int give(buf_t * o, unsigned char ** out, size_t * n)
{
  if (o->err) { free(o->b); *out = NULL; *n = 0; return -1; }
  *out = o->b; *n = o->n;
  return 0;
}

struct oggvorbis * oggvorbis_new(int rate, int channels, int floats, int kbits, int quality)
{
  struct oggvorbis * e = calloc(1, sizeof *e);
  int r;
  if (!e) return NULL;
  e->channels = channels; e->floats = floats;
  vorbis_info_init(&e->vi);
  if (kbits > 0) r = vorbis_encode_init(&e->vi, channels, rate, -1, (long)kbits * 1000, -1);
  else {
    if (quality < 0) quality = 0;
    if (quality > 9) quality = 9;
    r = vorbis_encode_init_vbr(&e->vi, channels, rate, (float)(10 - quality) / 10.f);
  }
  if (r != 0) { vorbis_info_clear(&e->vi); free(e); return NULL; }
  vorbis_comment_init(&e->vc);
  if (vorbis_analysis_init(&e->vd, &e->vi) != 0) { vorbis_comment_clear(&e->vc); vorbis_info_clear(&e->vi); free(e); return NULL; }
  vorbis_block_init(&e->vd, &e->vb);
  ogg_stream_init(&e->os, (int)(((uintptr_t)e >> 4) ^ 0x5652424fu));
  e->started = 1;
  return e;
}

void oggvorbis_free(struct oggvorbis * e)
{
  if (!e) return;
  ogg_stream_clear(&e->os);
  vorbis_block_clear(&e->vb);
  vorbis_dsp_clear(&e->vd);
  vorbis_comment_clear(&e->vc);
  vorbis_info_clear(&e->vi);
  free(e);
}

int oggvorbis_head(struct oggvorbis * e, int ntags, const char * const * keys, const char * const * values,
                   const unsigned * lens, unsigned char ** out, size_t * n)
{
  buf_t o = { 0 };
  ogg_packet h, hc, hcode;
  for (int i = 0; i < ntags; i++) {
    char * v = malloc(lens[i] + 1);
    if (!v) { o.err = 1; break; }
    memcpy(v, values[i], lens[i]);
    v[lens[i]] = 0;
    vorbis_comment_add_tag(&e->vc, keys[i], v);
    free(v);
  }
  if (vorbis_analysis_headerout(&e->vd, &e->vc, &h, &hc, &hcode) != 0) o.err = 1;
  else {
    ogg_stream_packetin(&e->os, &h);
    ogg_stream_packetin(&e->os, &hc);
    ogg_stream_packetin(&e->os, &hcode);
    pages(e, &o, 1);                 /* (the audio on a page of its own) */
  }
  return give(&o, out, n);
}

/* the blocks ready: analysed, their packets to the stream, its full pages out */
static void drain(struct oggvorbis * e, buf_t * o)
{
  ogg_packet op;
  while (vorbis_analysis_blockout(&e->vd, &e->vb) == 1) {
    vorbis_analysis(&e->vb, NULL);
    vorbis_bitrate_addblock(&e->vb);
    while (vorbis_bitrate_flushpacket(&e->vd, &op)) {
      ogg_stream_packetin(&e->os, &op);
      pages(e, o, 0);
    }
  }
}

int oggvorbis_samples(struct oggvorbis * e, const void * pcm, int frames, unsigned char ** out, size_t * n)
{
  buf_t o = { 0 };
  if (frames > 0) {
    float ** b = vorbis_analysis_buffer(&e->vd, frames);
    for (int c = 0; c < e->channels; c++)
      for (int f = 0; f < frames; f++)
        b[c][f] = e->floats ? ((const float *)pcm)[f * e->channels + c]
                            : ((const int16_t *)pcm)[f * e->channels + c] / 32768.f;
    vorbis_analysis_wrote(&e->vd, frames);
    drain(e, &o);
  }
  return give(&o, out, n);
}

int oggvorbis_end(struct oggvorbis * e, unsigned char ** out, size_t * n)
{
  buf_t o = { 0 };
  vorbis_analysis_wrote(&e->vd, 0);
  drain(e, &o);
  pages(e, &o, 1);
  return give(&o, out, n);
}
