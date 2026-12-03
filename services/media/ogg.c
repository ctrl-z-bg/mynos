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
 * ogg.c: Ogg (RFC 3533) with libogg: the first Opus (RFC 7845) or Vorbis
 * logical stream is played, the others are skipped; FLAC in Ogg goes to
 * dr_flac, which reads Ogg itself. The last page's granule position gives
 * the exact length (RFC 7845, 4.4), so the encoder's padding at the end
 * is not played: read as that page arrives, and looked for at the file's
 * end when all its bytes are there before (for the duration).
 *
 * A live stream (internet radio, Icecast) is a chain of them (RFC 3533,
 * 4): each song a logical stream of its own, its headers again; at the
 * end of one the next is read on, at the same rate and channels.
 */

#include <stdlib.h>
#include <string.h>
#include <ogg/ogg.h>
#include "media.h"

#define FEED 65536

struct ogg {
  ogg_sync_state oy;
  ogg_stream_state os;
  int stream;                  /* os in use */
  int serial;
  struct codec c;
  int kind;                    /* CODEC_OPUS, CODEC_VORBIS, 0 not yet */
  int headers;                 /* header packets read */
  size_t at;                   /* bytes given to libogg */
  int lengthed;                /* the last granule looked for */
  /* a seek: the decoder primed with a page's packets, their frames
     dropped; the next page's say where they are (the primed page's
     granule) */
  int seeking;
  long long prev_gran;
  int relinking;               /* a live chain's next link: its headers */
  /* a long file (choice 13): its length read at its end, the reading
     resumed after (probing); a seek's search, by its pages' granules
     (seek_frame, the range [lo, hi), the place tried) */
  int probing;
  size_t resume;
  long long seek_frame;
  size_t lo, hi, try_at;
  int tries;
};

/* a page's header at b: its stream, its granule position (-1: no packet
   ends in it) */
static int serial_of(const unsigned char * b)
{
  return (int)((unsigned int)b[14] | b[15] << 8 | b[16] << 16 | (unsigned int)b[17] << 24);
}

static long long granule_of(const unsigned char * b)
{
  long long g = 0;
  int i;
  for (i = 7; i >= 0; i--) g = g << 8 | b[6 + i];
  return g;
}

/* more bytes for libogg: 1, or 0 (none yet) */
static int feed(struct media * m, struct ogg * g)
{
  size_t n = source_avail(m->src, g->at);
  char * b;
  if (n == 0) return 0;
  if (n > FEED) n = FEED;
  b = ogg_sync_buffer(&g->oy, (long)n);
  if (!b) return 0;
  memcpy(b, source_at(m->src, g->at, n), n);
  ogg_sync_wrote(&g->oy, (long)n);
  g->at += n;
  return 1;
}

/* the next page: MEDIA_OK, or MEDIA_MORE, or MEDIA_END */
static int page(struct media * m, struct ogg * g, ogg_page * og)
{
  for (;;) {
    int r = ogg_sync_pageout(&g->oy, og);
    if (r == 1) return MEDIA_OK;
    if (r < 0) continue;                        /* lost sync: skipped */
    if (!feed(m, g)) return m->src->ended ? MEDIA_END : MEDIA_MORE;
  }
}

/* the bytes held that end at the file's end (its length known, or all
   fed): at most 1 MB of them */
static const unsigned char * tail(const struct source * src, size_t * n)
{
  size_t end = src->eof_known ? src->eof : src->next, k;
  const unsigned char * b;
  for (k = end < (1u << 20) ? end : (1u << 20); k >= 27; k /= 2)
    if ((b = source_at(src, end - k, k)) != NULL) { *n = k; return b; }
  return NULL;
}

/* the last page of the stream, once the file's end is held: its granule
   position counts its frames (Opus's with the pre-skip) */
static void length(struct media * m, struct ogg * g)
{
  size_t len = 0, at;
  const unsigned char * b = tail(m->src, &len);
  g->lengthed = 1;
  if (!b || len < 27) return;
  for (at = len - 27 + 1; at-- > 0; ) {
    long long granule = 0;
    int i;
    if (memcmp(b + at, "OggS", 4) || b[at + 4] != 0) continue;
    if ((int)((unsigned int)b[at + 14] | b[at + 15] << 8 | b[at + 16] << 16 | (unsigned int)b[at + 17] << 24) != g->serial)
      continue;
    for (i = 7; i >= 0; i--) granule = granule << 8 | b[at + 6 + i];
    if (granule < 0) continue;                  /* a page where no packet ends */
    if (g->kind == CODEC_OPUS) granule -= g->c.preskip;
    if (granule < 0) granule = 0;
    m->duration = m->limit = granule;
    return;
  }
}

/* a page of the stream, in: the last one says the length */
static void page_in(struct media * m, struct ogg * g, ogg_page * og)
{
  if (ogg_stream_pagein(&g->os, og) < 0) return;  /* another stream's */
  if (ogg_page_eos(og) && g->kind && !m->src->live) {
    long long granule = ogg_page_granulepos(og);
    if (g->kind == CODEC_OPUS) granule -= g->c.preskip;
    if (granule >= 0) m->duration = m->limit = granule;
    g->lengthed = 1;
  }
}

static int ogg_open(struct media * m)
{
  struct ogg * g = m->st;
  ogg_page og;
  ogg_packet op;
  int r;
  if (!g) {
    g = m->st = calloc(1, sizeof *g);
    if (!g) return media_fail(m, "mediad: out of memory");
    ogg_sync_init(&g->oy);
  }
  for (;;) {
    /* the chosen stream's header packets */
    while (g->stream && (r = ogg_stream_packetout(&g->os, &op)) != 0) {
      if (r < 0) continue;
      if (!g->kind) {
        if (op.bytes >= 19 && !memcmp(op.packet, "OpusHead", 8)) {
          if (codec_open(m, &g->c, CODEC_OPUS, op.packet, (size_t)op.bytes, 0, 0) != MEDIA_OK) return MEDIA_ERROR;
          g->kind = CODEC_OPUS;
        }
        else if (op.bytes >= 7 && !memcmp(op.packet, "\x01vorbis", 7)) {
          if (codec_vorbis_header(m, &g->c, op.packet, (size_t)op.bytes, 0) != MEDIA_OK) return MEDIA_ERROR;
          g->kind = CODEC_VORBIS;
        }
        else if (op.bytes >= 5 && !memcmp(op.packet, "\x7F" "FLAC", 5)) {
          /* dr_flac reads FLAC's Ogg mapping itself, from the start */
          ogg_stream_clear(&g->os);
          ogg_sync_clear(&g->oy);
          free(g);
          m->st = NULL;
          m->fmt = &format_flac;
          return m->fmt->open(m);
        }
        else {                                  /* not one we play: the next */
          ogg_stream_clear(&g->os);
          g->stream = 0;
          break;
        }
        g->headers = 1;
        continue;
      }
      /* (the comment header: its tags) */
      if (g->kind == CODEC_VORBIS && op.bytes > 7 && !memcmp(op.packet, "\x03vorbis", 7))
        media_tag_comments(m, op.packet + 7, (size_t)op.bytes - 7);
      else if (g->kind == CODEC_OPUS && op.bytes > 8 && !memcmp(op.packet, "OpusTags", 8))
        media_tag_comments(m, op.packet + 8, (size_t)op.bytes - 8);
      if (g->kind == CODEC_VORBIS) {
        if (codec_vorbis_header(m, &g->c, op.packet, (size_t)op.bytes, g->headers == 2) != MEDIA_OK) return MEDIA_ERROR;
        if (++g->headers == 3) goto ready;
      }
      else if (++g->headers == 2) goto ready;   /* OpusTags */
    }
    r = page(m, g, &og);
    if (r != MEDIA_OK) return r == MEDIA_END ? media_fail(m, "no Opus or Vorbis stream in the Ogg file") : r;
    if (!g->stream) {
      if (!ogg_page_bos(&og)) continue;
      ogg_stream_init(&g->os, ogg_page_serialno(&og));
      g->serial = ogg_page_serialno(&og);
      g->stream = 1;
    }
    page_in(m, g, &og);
  }
ready:
  m->rate = g->c.rate;
  m->channels = g->c.channels;
  m->codec = g->c.name;
  m->skip = g->c.preskip;
  if (m->src->ended && !m->src->live) length(m, g);
  g->seek_frame = -1;
  return MEDIA_OK;
}

static int ogg_decode(struct media * m)
{
  struct ogg * g = m->st;
  ogg_page og;
  ogg_packet op;
  int r;
  if (!g->lengthed && !m->src->live) {
    size_t n;
    if (m->src->ended && !g->probing) length(m, g);
    /* (a file whose end is not in: read there first, then on from here) */
    else if (m->src->jumps && m->src->eof_known) {
      if (!g->probing) {
        g->probing = 1;
        g->resume = g->at;
        source_want(m->src, m->src->eof > 65536 ? m->src->eof - 65536 : 0);
      }
      if (!tail(m->src, &n) || n < (m->src->eof < 65536 ? m->src->eof : 65536)) return MEDIA_MORE;
      length(m, g);
      g->probing = 0;
      source_want(m->src, g->resume);
    }
  }
  source_keep(m->src, 0, g->at);
  if (g->relinking) {
    int rate = m->rate, channels = m->channels;
    if ((r = ogg_open(m)) != MEDIA_OK) return r;
    g->relinking = 0;
    if (m->rate != rate || m->channels != channels)
      return media_fail(m, "a live Ogg stream changed its rate or channels");
  }
  for (;;) {
    r = ogg_stream_packetout(&g->os, &op);
    if (r > 0) return g->c.decode(m, &g->c, op.packet, (size_t)op.bytes);
    if (r < 0) continue;                        /* a gap */
    if (ogg_stream_eos(&g->os)) {
      if (!m->src->live) return MEDIA_END;
      /* (its bytes ended there, none in libogg's either: the end) */
      if (m->src->ended && source_avail(m->src, g->at) == 0 && g->oy.fill == g->oy.returned) return MEDIA_END;
      /* the chain's next link: its headers read as for the first */
      if (g->c.close) g->c.close(&g->c);
      memset(&g->c, 0, sizeof g->c);
      ogg_stream_clear(&g->os);
      g->stream = 0;
      g->kind = 0;
      g->headers = 0;
      g->relinking = 1;
      return ogg_decode(m);
    }
    r = page(m, g, &og);
    if (r != MEDIA_OK) return r;
    if (g->seeking && ogg_page_serialno(&og) == g->serial) {
      if (g->prev_gran >= 0) {
        media_at(m, g->prev_gran - (g->kind == CODEC_OPUS ? g->c.preskip : 0));
        g->seeking = 0;
      }
      else if (ogg_page_granulepos(&og) >= 0) g->prev_gran = ogg_page_granulepos(&og);
    }
    page_in(m, g, &og);
  }
}

/* the pages held from start: the first of the stream with a granule
   (*data), the last that ends before want less roll (*found); *past: one
   past want seen. Its end: where the bytes held stop */
static size_t scan(struct media * m, struct ogg * g, size_t start, long long want, long long roll,
                   size_t * found, size_t * data, int * past)
{
  size_t len = source_avail(m->src, start), at = 0;
  const unsigned char * b = source_at(m->src, start, len);
  while (b && at + 27 <= len) {
    size_t n;
    int segs, i;
    long long gran;
    if (memcmp(b + at, "OggS", 4)) { at++; continue; }
    segs = b[at + 26];
    if (at + 27 + (size_t)segs > len) break;
    for (n = 27 + (size_t)segs, i = 0; i < segs; i++) n += b[at + 27 + i];
    if (at + n > len) break;
    if (serial_of(b + at) == g->serial && (gran = granule_of(b + at)) != 0) {
      if (*data == (size_t)-1) *data = start + at;
      if (gran > want) { *past = 1; break; }
      if (gran > 0 && gran <= want - roll) *found = start + at;
    }
    at += n;
  }
  return start + at;
}

/* the decoder primed from the page at found (none: the first of sound,
   at data, as at the start) */
static int place(struct media * m, struct ogg * g, size_t found, size_t data, long long pre)
{
  ogg_sync_reset(&g->oy);
  ogg_stream_reset(&g->os);
  if (g->c.reset) g->c.reset(&g->c);
  g->prev_gran = -1;
  g->seek_frame = -1;
  if (found != (size_t)-1) { g->at = found; g->seeking = 1; }
  else {
    g->at = data;
    g->seeking = 0;
    media_at(m, -pre);
  }
  source_want(m->src, g->at);
  return MEDIA_OK;
}

/* the pages held, from the start: the last of the stream that ends
   before the frame (Opus: its pre-roll too, RFC 7845 4.6) primes the
   decoder; none, the first page of sound. Once the bytes past the
   frame have come. A long file, its start gone (choice 13): its pages
   searched by halves of the range, by their granules, then from the
   range's start as above */
static int ogg_seek(struct media * m, long long frame, size_t * need)
{
  struct ogg * g = m->st;
  struct source * src = m->src;
  long long pre = g->kind == CODEC_OPUS ? g->c.preskip : 0;
  long long want = frame + pre, roll = g->kind == CODEC_OPUS ? 3840 : 0;
  size_t found = (size_t)-1, data = (size_t)-1, avail;
  int past = 0;
  (void)need;
  if (!src->jumps || !src->eof_known || source_at(src, 0, src->eof)) {
    scan(m, g, 0, want, roll, &found, &data, &past);
    if (!past && !src->ended) return MEDIA_MORE;
    if (data == (size_t)-1) return src->ended ? MEDIA_OK : MEDIA_MORE;
    return place(m, g, found, data, pre);
  }
  g->probing = 0;
  if (g->seek_frame != frame) {
    g->seek_frame = frame;
    g->lo = 0;
    g->hi = src->eof;
    g->tries = 0;
    g->try_at = m->duration > 0 ? (size_t)((double)src->eof * ((double)frame / (double)m->duration)) : src->eof / 2;
  }
  /* (near enough: from the range's start, its pages read in order) */
  if (g->hi - g->lo <= (512u << 10) || g->tries >= 16) {
    source_want(src, g->lo);
    avail = source_avail(src, g->lo);
    if (avail < g->hi - g->lo + 65536 && g->lo + avail < src->eof) return MEDIA_MORE;
    scan(m, g, g->lo, want, roll, &found, &data, &past);
    if (found == (size_t)-1 && data == (size_t)-1) found = g->lo;
    return place(m, g, found, data, pre);
  }
  /* (a page there: its granule halves the range) */
  if (g->try_at <= g->lo || g->try_at >= g->hi) g->try_at = g->lo + (g->hi - g->lo) / 2;
  source_want(src, g->try_at);
  avail = source_avail(src, g->try_at);
  if (avail < 65536 && g->try_at + avail < src->eof) return MEDIA_MORE;
  {
    const unsigned char * b = source_at(src, g->try_at, avail);
    size_t at;
    long long gran = -1;
    for (at = 0; b && at + 27 <= avail; at++) {
      if (memcmp(b + at, "OggS", 4) || b[at + 4] != 0 || serial_of(b + at) != g->serial) continue;
      if ((gran = granule_of(b + at)) > 0) break;
    }
    g->tries++;
    if (gran <= 0) g->hi = g->try_at;              /* (none past it: the end) */
    else if (gran > want - roll) g->hi = g->try_at;
    else g->lo = g->try_at;
    g->try_at = g->lo + (g->hi - g->lo) / 2;
  }
  return MEDIA_MORE;
}

static void ogg_close(struct media * m)
{
  struct ogg * g = m->st;
  if (!g) return;
  if (g->c.close) g->c.close(&g->c);
  if (g->stream) ogg_stream_clear(&g->os);
  ogg_sync_clear(&g->oy);
  free(g);
}

const struct format format_ogg = { "ogg", ogg_open, ogg_decode, ogg_close, ogg_seek };
