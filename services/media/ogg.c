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
};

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

/* once all the bytes are in: the last page of the stream, whose granule
   position counts its frames (Opus's with the pre-skip) */
static void length(struct media * m, struct ogg * g)
{
  size_t len = source_avail(m->src, 0), at;
  const unsigned char * b = source_at(m->src, 0, len);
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
  if (ogg_page_eos(og) && g->kind) {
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
  if (m->src->ended) length(m, g);
  return MEDIA_OK;
}

static int ogg_decode(struct media * m)
{
  struct ogg * g = m->st;
  ogg_page og;
  ogg_packet op;
  int r;
  if (!g->lengthed && m->src->ended) length(m, g);
  for (;;) {
    r = ogg_stream_packetout(&g->os, &op);
    if (r > 0) return g->c.decode(m, &g->c, op.packet, (size_t)op.bytes);
    if (r < 0) continue;                        /* a gap */
    if (ogg_stream_eos(&g->os)) return MEDIA_END;
    r = page(m, g, &og);
    if (r != MEDIA_OK) return r;
    page_in(m, g, &og);
  }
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

const struct format format_ogg = { "ogg", ogg_open, ogg_decode, ogg_close };
