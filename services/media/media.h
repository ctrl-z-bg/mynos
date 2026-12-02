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
 * media.h: mediad's decoding (doc/decisions/media.md, choices 2 and 9),
 * apart from the service, so that the host's tool (mediatool.c) decodes
 * with the same code.
 *
 * A media's bytes arrive in order (struct source); a format (a container
 * and its codec) reads its headers from them, then decodes them a packet
 * at a time into stereo 16-bit frames (struct media's pcm). Each step
 * answers MEDIA_MORE when the bytes it needs have not arrived yet: it is
 * called again once more have, and continues from where it stopped.
 */

#ifndef MEDIA_H
#define MEDIA_H

#include <stddef.h>

#define MEDIA_MORE   1         /* the bytes needed have not arrived yet */
#define MEDIA_OK     0
#define MEDIA_END   -1         /* nothing more to decode */
#define MEDIA_ERROR -2         /* a decode error: m->error says which */

/* the most bytes a media may hold (a session's cap) */
#define MEDIA_MAX_BYTES (64u << 20)
/* the most decoded frames waiting to go out */
#define MEDIA_PCM_FRAMES 16384

/* a media's bytes, as fed: [base, base + len) of the whole */
struct source {
  unsigned char * buf;
  size_t base, len, cap;
  int ended;                   /* all its bytes have been fed */
};

/* the bytes [off, off + n), or NULL if they have not all arrived (or
   are gone) */
const unsigned char * source_at(const struct source * s, size_t off, size_t n);
/* bytes after off that have arrived */
size_t source_avail(const struct source * s, size_t off);
/* bytes appended: 0, or -1 (over MEDIA_MAX_BYTES, no memory) */
int source_feed(struct source * s, const void * p, size_t n);
void source_free(struct source * s);

/* channel orders of the decoders' output */
#define ORDER_WAV    0         /* FL FR FC LFE BL BR SL SR (WAV, FLAC, AAC's
                                  stereo) */
#define ORDER_VORBIS 1         /* Vorbis's and Opus's: 3 ch L C R; 5 ch
                                  L C R BL BR; 6 ch L C R BL BR LFE ... */

struct media;

/* a codec decoding packets, for the containers (Ogg, WebM, MP4) */
struct codec {
  const char * name;           /* "opus", "vorbis", "aac", "mp3" */
  void * st;
  int (*decode)(struct media * m, struct codec * c, const unsigned char * p, size_t n);
  void (*close)(struct codec * c);
  int rate, channels;
  int preskip;                 /* frames to drop at the start (Opus) */
  long long packets;           /* decoded so far */
};

/* a codec for a track: its name as the containers say it (CODEC_*),
   its configuration (CodecPrivate, esds's decoder specific info, Ogg's
   header packets: as each codec wants them), its rate and channels:
   0, or MEDIA_ERROR */
#define CODEC_MP3    1
#define CODEC_AAC    2
#define CODEC_VORBIS 3
#define CODEC_OPUS   4
int codec_open(struct media * m, struct codec * c, int which, const unsigned char * config,
               size_t len, int rate, int channels);
/* Vorbis's three header packets, apart (Ogg gives them one at a time) */
int codec_vorbis_header(struct media * m, struct codec * c, const unsigned char * p, size_t n, int last);

struct format {
  const char * name;           /* the container: "wav", "mp3", "ogg", ... */
  /* the headers: MEDIA_OK once known (m->rate, m->channels, m->codec),
     MEDIA_MORE, MEDIA_ERROR */
  int (*open)(struct media * m);
  /* the next packet decoded into m->pcm: MEDIA_OK, MEDIA_MORE, MEDIA_END,
     MEDIA_ERROR */
  int (*decode)(struct media * m);
  void (*close)(struct media * m);
};

struct media {
  struct source * src;
  const struct format * fmt;
  void * st;                   /* the format's */
  int opened;
  int rate, channels;          /* the track's (the frames' rate) */
  const char * codec;          /* its codec's name */
  long long duration;          /* in frames, -1 unknown */
  long long decoded;           /* frames decoded so far */
  long long limit;             /* the frames there are, when a format knows
                                  them exactly (an encoder's padding after
                                  them): -1 */
  /* decoded frames, stereo, 16-bit; those before pcm_at taken */
  short pcm[MEDIA_PCM_FRAMES * 2];
  int pcm_len, pcm_at;
  int skip;                    /* frames still to drop (Opus's pre-skip) */
  const char * error;
  char errbuf[96];
};

/* the format of a media from its first bytes and a MIME type hint (""
   to sniff): NULL if not known (yet: *more set when more bytes would
   tell) */
const struct format * media_sniff(const struct source * s, const char * hint, int * more);
/* "probably", "maybe" or "" for a MIME type with its codecs parameter
   (canPlayType's answer) */
const char * media_can_play(const char * type);

/* frames out of a decoder (interleaved floats, channels in order): to
   stereo 16-bit in m->pcm, as many as fit (the rest dropped, which the
   decoders avoid by asking for room first) */
void media_emit_float(struct media * m, const float * f, int frames, int channels, int order);
void media_emit_s16(struct media * m, const short * s, int frames, int channels, int order);
/* room left in m->pcm, in frames */
int media_room(const struct media * m);
int media_fail(struct media * m, const char * why);
/* an MPEG audio frame's header at b: the frame's bytes, or 0 */
size_t media_mp3_frame(const unsigned char * b, size_t len);

extern const struct format format_wav, format_mp3, format_adts, format_flac, format_ogg,
  format_mkv, format_mp4;

/* a media: its format found from its bytes, or from the MIME type hint
   ("" for none), and its headers read: MEDIA_OK, MEDIA_MORE, or
   MEDIA_ERROR */
int media_open(struct media * m, const char * hint);
/* decode until m->pcm holds more frames, or the end: MEDIA_OK,
   MEDIA_MORE, MEDIA_END, MEDIA_ERROR. Called only while m->pcm holds
   fewer than MEDIA_PCM_FRAMES / 2 frames not taken: a packet always fits
   (the frames taken, before pcm_at, are dropped first) */
int media_decode(struct media * m);
void media_close(struct media * m);

#endif
