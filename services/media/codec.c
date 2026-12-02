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
 * codec.c: the codecs that decode a container's packets (Ogg's, WebM's,
 * MP4's), each with its reference library, unchanged (media.md, choice
 * 2): MP3 with minimp3, AAC with FAAD2, Vorbis with libvorbis, Opus with
 * libopus. MEDIA_PATENTED=0 leaves AAC out (choice 9).
 */

#include <stdlib.h>
#include <string.h>
#include "media.h"
#include "minimp3.h"
#include <vorbis/codec.h>
#include <opus_multistream.h>
#if MEDIA_PATENTED
#include <neaacdec.h>
#endif

/* ---- MP3 ---- */

static int mp3_decode(struct media * m, struct codec * c, const unsigned char * p, size_t n)
{
  short pcm[MINIMP3_MAX_SAMPLES_PER_FRAME];
  mp3dec_frame_info_t info;
  int frames = mp3dec_decode_frame(c->st, p, (int)n, pcm, &info);
  if (frames > 0) media_emit_s16(m, pcm, frames, info.channels, ORDER_WAV);
  return MEDIA_OK;                              /* a bad frame: skipped */
}

static void mp3_close(struct codec * c)
{
  free(c->st);
}

static void mp3_reset(struct codec * c)
{
  mp3dec_init(c->st);
}

/* ---- AAC ---- */

#if MEDIA_PATENTED
static int aac_decode(struct media * m, struct codec * c, const unsigned char * p, size_t n)
{
  NeAACDecFrameInfo info;
  short * pcm = NeAACDecDecode(c->st, &info, (unsigned char *)p, (unsigned long)n);
  if (info.error) return MEDIA_OK;              /* a bad frame: skipped */
  /* FAAD2 keeps the first frame's output back (decoder.c): a frame of the
     encoder's priming that the container's start (MP4's edit list) need
     not drop again */
  if (info.samples == 0) {
    int len = 1024 << (info.sbr ? 1 : 0);
    if (c->packets == 0) {
      m->skip = m->skip > len ? m->skip - len : 0;
      c->lag = len;
    }
    /* after a seek's reset too: its frame is on the timeline */
    if (m->target >= 0 && m->at_known) m->at += len;
  }
  c->packets++;
  if (pcm && info.samples && info.channels) {
    /* HE-AAC's SBR may double the rate the configuration said */
    if (m->decoded == 0 && info.samplerate && (int)info.samplerate != m->rate)
      m->rate = c->rate = (int)info.samplerate;
    media_emit_s16(m, pcm, (int)(info.samples / info.channels), info.channels, ORDER_WAV);
  }
  return MEDIA_OK;
}

static void aac_reset(struct codec * c)
{
  NeAACDecPostSeekReset(c->st, 0);              /* (its first frame kept back again) */
}

static void aac_close(struct codec * c)
{
  NeAACDecClose(c->st);
}

static int aac_open(struct media * m, struct codec * c, const unsigned char * asc, size_t len)
{
  NeAACDecHandle h = NeAACDecOpen();
  NeAACDecConfigurationPtr cfg;
  unsigned long rate;
  unsigned char ch;
  if (!h) return media_fail(m, "mediad: out of memory");
  cfg = NeAACDecGetCurrentConfiguration(h);
  cfg->outputFormat = FAAD_FMT_16BIT;
  cfg->downMatrix = 1;                          /* 5.1 to stereo */
  NeAACDecSetConfiguration(h, cfg);
  if (NeAACDecInit2(h, (unsigned char *)asc, (unsigned long)len, &rate, &ch) < 0) {
    NeAACDecClose(h);
    return media_fail(m, "an AAC configuration FAAD2 does not read");
  }
  c->st = h;
  c->name = "aac";
  c->decode = aac_decode;
  c->close = aac_close;
  c->lag = 1024;
  c->reset = aac_reset;
  c->rate = (int)rate;
  c->channels = ch;
  return MEDIA_OK;
}
#endif

/* ---- Vorbis ---- */

struct vorbis {
  vorbis_info vi;
  vorbis_comment vc;
  vorbis_dsp_state vd;
  vorbis_block vb;
  int headers, ready;
  long long packetno;
};

static int vorbis_decode(struct media * m, struct codec * c, const unsigned char * p, size_t n)
{
  struct vorbis * v = c->st;
  ogg_packet op;
  float ** pcm, buf[512 * 8];
  int frames;
  memset(&op, 0, sizeof op);
  op.packet = (unsigned char *)p;
  op.bytes = (long)n;
  op.packetno = v->packetno++;
  if (vorbis_synthesis(&v->vb, &op) == 0) vorbis_synthesis_blockin(&v->vd, &v->vb);
  while ((frames = vorbis_synthesis_pcmout(&v->vd, &pcm)) > 0) {
    int i, ch, done = frames > 512 ? 512 : frames;
    if (done > media_room(m)) done = media_room(m);
    if (done <= 0) break;
    for (i = 0; i < done; i++)
      for (ch = 0; ch < v->vi.channels && ch < 8; ch++) buf[i * v->vi.channels + ch] = pcm[ch][i];
    media_emit_float(m, buf, done, v->vi.channels, ORDER_VORBIS);
    vorbis_synthesis_read(&v->vd, done);
  }
  return MEDIA_OK;
}

static void vorbis_reset(struct codec * c)
{
  struct vorbis * v = c->st;
  if (v->ready) vorbis_synthesis_restart(&v->vd);
}

static void vorbis_close(struct codec * c)
{
  struct vorbis * v = c->st;
  if (!v) return;
  if (v->ready) {
    vorbis_block_clear(&v->vb);
    vorbis_dsp_clear(&v->vd);
  }
  vorbis_comment_clear(&v->vc);
  vorbis_info_clear(&v->vi);
  free(v);
}

int codec_vorbis_header(struct media * m, struct codec * c, const unsigned char * p, size_t n, int last)
{
  struct vorbis * v = c->st;
  ogg_packet op;
  (void)last;
  if (!v) {
    v = calloc(1, sizeof *v);
    if (!v) return media_fail(m, "mediad: out of memory");
    vorbis_info_init(&v->vi);
    vorbis_comment_init(&v->vc);
    c->st = v;
    c->name = "vorbis";
    c->decode = vorbis_decode;
    c->close = vorbis_close;
    c->reset = vorbis_reset;
  }
  memset(&op, 0, sizeof op);
  op.packet = (unsigned char *)p;
  op.bytes = (long)n;
  op.b_o_s = v->headers == 0;
  op.packetno = v->headers;
  if (vorbis_synthesis_headerin(&v->vi, &v->vc, &op) < 0) return media_fail(m, "a Vorbis header libvorbis does not read");
  if (++v->headers == 3) {
    if (v->vi.channels < 1 || v->vi.channels > 8) return media_fail(m, "Vorbis with more than 8 channels");
    if (vorbis_synthesis_init(&v->vd, &v->vi) || vorbis_block_init(&v->vd, &v->vb))
      return media_fail(m, "mediad: out of memory");
    v->ready = 1;
    v->packetno = 3;
    c->rate = (int)v->vi.rate;
    c->channels = v->vi.channels;
  }
  return MEDIA_OK;
}

/* Matroska's CodecPrivate: the three headers, Xiph-laced */
static int vorbis_private(struct media * m, struct codec * c, const unsigned char * p, size_t len)
{
  size_t at = 1, size[2], i;
  if (len < 3 || p[0] != 2) return media_fail(m, "a Vorbis CodecPrivate that is not three headers");
  for (i = 0; i < 2; i++) {
    size[i] = 0;
    while (at < len && p[at] == 255) { size[i] += 255; at++; }
    if (at >= len) return media_fail(m, "a Vorbis CodecPrivate cut short");
    size[i] += p[at++];
  }
  if (size[0] > len - at || size[1] > len - at - size[0]) return media_fail(m, "a Vorbis CodecPrivate cut short");
  if (codec_vorbis_header(m, c, p + at, size[0], 0) != MEDIA_OK ||
      codec_vorbis_header(m, c, p + at + size[0], size[1], 0) != MEDIA_OK ||
      codec_vorbis_header(m, c, p + at + size[0] + size[1], len - at - size[0] - size[1], 1) != MEDIA_OK)
    return MEDIA_ERROR;
  return MEDIA_OK;
}

/* ---- Opus ---- */

/* a decoder, and room for a packet's frames: 120 ms, 8 channels (not
   on the stack: a thread's is small) */
struct opus {
  OpusMSDecoder * d;
  float pcm[5760 * 8];
};

static int opus_decode_packet(struct media * m, struct codec * c, const unsigned char * p, size_t n)
{
  struct opus * o = c->st;
  int frames = opus_multistream_decode_float(o->d, p, (opus_int32)n, o->pcm, 5760, 0);
  if (frames > 0) media_emit_float(m, o->pcm, frames, c->channels, ORDER_VORBIS);
  return MEDIA_OK;                              /* a bad packet: skipped */
}

static void opus_reset(struct codec * c)
{
  opus_multistream_decoder_ctl(((struct opus *)c->st)->d, OPUS_RESET_STATE);
}

static void opus_close(struct codec * c)
{
  struct opus * o = c->st;
  opus_multistream_decoder_destroy(o->d);
  free(o);
}

/* the OpusHead packet (RFC 7845, 5.1): Ogg's first, Matroska's
   CodecPrivate; the MP4 reader makes one from dOps */
static int opus_open(struct media * m, struct codec * c, const unsigned char * h, size_t len)
{
  unsigned char mapping[8] = { 0, 1 };
  int channels, family, streams = 1, coupled, err;
  struct opus * o;
  if (len < 19 || memcmp(h, "OpusHead", 8) || (h[8] & 0xF0)) return media_fail(m, "not an OpusHead");
  channels = h[9];
  family = h[18];
  if (channels < 1 || channels > 8) return media_fail(m, "Opus with more than 8 channels");
  coupled = channels == 2;
  if (family == 0) {
    if (channels > 2) return media_fail(m, "Opus mapping family 0 with more than 2 channels");
  }
  else if (family == 1) {
    if (len < 21u + (size_t)channels) return media_fail(m, "an OpusHead cut short");
    streams = h[19];
    coupled = h[20];
    memcpy(mapping, h + 21, (size_t)channels);
  }
  else return media_fail(m, "an Opus channel mapping family mediad does not play");
  o = malloc(sizeof *o);
  if (!o) return media_fail(m, "mediad: out of memory");
  o->d = opus_multistream_decoder_create(48000, channels, streams, coupled, mapping, &err);
  if (!o->d || err != OPUS_OK) { free(o); return media_fail(m, "an Opus configuration libopus refuses"); }
  opus_multistream_decoder_ctl(o->d, OPUS_SET_GAIN((opus_int16)(h[16] | h[17] << 8)));
  c->st = o;
  c->name = "opus";
  c->decode = opus_decode_packet;
  c->close = opus_close;
  c->reset = opus_reset;
  c->rate = 48000;
  c->channels = channels;
  c->preskip = h[10] | h[11] << 8;
  return MEDIA_OK;
}

/* ---- any ---- */

int codec_open(struct media * m, struct codec * c, int which, const unsigned char * config,
               size_t len, int rate, int channels)
{
  int r;
  memset(c, 0, sizeof *c);
  c->rate = rate;
  c->channels = channels;
  switch (which) {
  case CODEC_MP3:
    c->st = malloc(sizeof(mp3dec_t));
    if (!c->st) return media_fail(m, "mediad: out of memory");
    mp3dec_init(c->st);
    c->name = "mp3";
    c->decode = mp3_decode;
    c->close = mp3_close;
    c->reset = mp3_reset;
    return MEDIA_OK;
  case CODEC_AAC:
#if MEDIA_PATENTED
    return aac_open(m, c, config, len);
#else
    return media_fail(m, "AAC is left out of this mediad (MEDIA_PATENTED=0)");
#endif
  case CODEC_VORBIS:
    r = vorbis_private(m, c, config, len);
    return r;
  case CODEC_OPUS:
    return opus_open(m, c, config, len);
  }
  return media_fail(m, "a codec mediad does not play");
}
