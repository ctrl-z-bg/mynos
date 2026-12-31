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

/* a live stream's window: the bytes kept behind the readers' place, and
   the most held ahead of it (a paused stream's: those fed past it are
   dropped, the stream skipping there when it plays again) */
#define LIVE_KEEP  (256u << 10)
#define LIVE_AHEAD (8u << 20)

/* a media's bytes (doc/decisions/media.md, choice 13): a few stretches
   of the whole, each contiguous ("extents"), one of them fed: the bytes
   from `next` on come there. Once its readers say where they are
   (source_keep), the bytes well behind them are dropped and at most
   SOURCE_AHEAD are fed ahead of them (source_room); a reader wanting
   bytes elsewhere (a seek back, an index at the end) jumps there
   (source_want): the client feeds from `next` again. Without readers
   that say where they are, everything fed is held (MEDIA_MAX_BYTES at
   most), as before. */
#define SOURCE_EXTENTS 4
#define SOURCE_READERS 2       /* a media's sound and its video */
#define SOURCE_AHEAD  (32u << 20)
#define SOURCE_BEHIND (4u << 20)       /* kept behind the readers: a short seek back */

struct extent {
  unsigned char * buf;
  size_t base, len, cap;       /* [base, base + len) of the whole */
};

struct source {
  struct extent x[SOURCE_EXTENTS];
  int nx;                      /* extents in use */
  int cur;                     /* the one fed */
  size_t next;                 /* the offset of the next byte to be fed */
  int ended;                   /* fed to its end: no more bytes come (until a jump) */
  int eof_known;
  size_t eof;                  /* its length, once its end was told */
  /* the client follows the source (media/1's room and feed_at): only
     then are bytes dropped behind the readers, and may they jump */
  int jumps;
  unsigned int kept;           /* the readers that say where they are (a bit each) */
  size_t keep[SOURCE_READERS]; /* the lowest offset each still needs */
  /* live (a stream that does not seek: internet radio): the bytes more
     than LIVE_KEEP before `hi`, the furthest place a reader has read
     from, dropped as more come; `skipped`: the bytes dropped unread */
  int live;
  size_t hi;
  unsigned long long skipped;
};

/* the bytes [off, off + n), or NULL if they have not all arrived (or
   are gone) */
const unsigned char * source_at(const struct source * s, size_t off, size_t n);
/* bytes from off on that have arrived (contiguous) */
size_t source_avail(const struct source * s, size_t off);
/* whether a reader at off has to have its bytes fed from elsewhere: not
   held, nor coming next (nor past an end told) */
int source_needs(const struct source * s, size_t off);
/* the bytes held, in all */
size_t source_held(const struct source * s);
/* bytes appended at `next`: 0, or -1 (over MEDIA_MAX_BYTES, no memory) */
int source_feed(struct source * s, const void * p, size_t n);
/* how many bytes the source takes now, from `next` (0: full, or ended) */
size_t source_room(const struct source * s);
/* the media's end is reached: all its bytes fed (its length `next`) */
void source_end(struct source * s);
/* its length, as the client knows it (a file's, Content-Length) */
void source_length(struct source * s, size_t len);
/* the next bytes fed are those from off (a seek's, past or before what
   is held: the client fetches from there, with Range); what is held is
   kept (a stretch holding off: fed on from its end) */
void source_restart(struct source * s, size_t off);
/* reader r (0 the sound's, 1 the video's) still needs the bytes from
   off on; source_unkeep: it needs none any more */
void source_keep(struct source * s, int r, size_t off);
void source_unkeep(struct source * s, int r);
/* a reader needs the bytes at off: a jump there unless they are held or
   come next (1: a jump) */
int source_want(struct source * s, size_t off);
/* the bytes [off, off + n): their first one not held wanted */
int source_want_range(struct source * s, size_t off, size_t n);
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
  /* its state forgotten, for a seek: the next packet decoded is not the
     one after the last */
  void (*reset)(struct codec * c);
  int rate, channels;
  int preskip;                 /* frames to drop at the start (Opus) */
  int lag;                     /* frames the decoder keeps back at its
                                  start (FAAD2's first): before the
                                  timeline's 0 when the container says
                                  fewer */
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

/* a video track's packets (V1), read by the format's own reader for them,
   apart from the sound's: a packet's bytes (the source's: valid until
   more are fed or the next packet is read), its presentation time in
   microseconds of the media's timeline, whether it is a key frame */
#define VCODEC_VP8  1
#define VCODEC_VP9  2
#define VCODEC_AV1  3
#define VCODEC_H264 4
#define VCODEC_HEVC 6          /* (only where a driver decodes it: vcodec_hevc) */
#define VCODEC_RAW  5          /* (a camera's pictures: I420, vwidth x vheight,
                                  rows unpadded, as mynos_camera.h's) */
struct vpacket {
  const unsigned char * data;
  size_t len;
  long long pts;
  int key;
  int reconfig;                /* (MSE) the codec's configuration changed
                                  (m->vcodec, m->vconfig): a new decoder
                                  from this packet, a key frame. The
                                  callers zero it */
};

struct format {
  const char * name;           /* the container: "wav", "mp3", "ogg", ... */
  /* the headers: MEDIA_OK once known (m->rate, m->channels, m->codec),
     MEDIA_MORE, MEDIA_ERROR */
  int (*open)(struct media * m);
  /* the next packet decoded into m->pcm: MEDIA_OK, MEDIA_MORE, MEDIA_END,
     MEDIA_ERROR */
  int (*decode)(struct media * m);
  void (*close)(struct media * m);
  /* the decoding moved to frame `frame` of the media (media_seek, which
     has set m->target): its reader placed before it, its codec reset, and
     m->at set once the next frame's place is known (or at each packet,
     while m->target waits). MEDIA_OK; MEDIA_MORE when the bytes that say
     where have not arrived (called again after more); *need set to the
     byte offset to be fed from when the place is past or before the bytes
     held (the source restarted there by media_seek) */
  int (*seek)(struct media * m, long long frame, size_t * need);
  /* the video track's next packet (NULL: the format has no video):
     MEDIA_OK (*p), MEDIA_MORE, MEDIA_END, MEDIA_ERROR */
  int (*video)(struct media * m, struct vpacket * p);
};

struct media {
  struct source * src;
  const struct format * fmt;
  void * st;                   /* the format's */
  int opened;
  int rate, channels;          /* the track's (the frames' rate) */
  const char * codec;          /* its codec's name (NULL: no sound, a
                                  video's) */
  /* its video track, if it has one (V1): its codec (VCODEC_*; 0 none),
     the picture's size as the container says it, the codec's
     configuration (CodecPrivate, avcC: the format's copy) */
  int vcodec, vwidth, vheight;
  int live;                    /* (a call's video: each picture shown once
                                  decoded, none dropped as late) */
  const unsigned char * vconfig;
  size_t vconfig_len;
  long long duration;          /* in frames, -1 unknown */
  long long decoded;           /* frames decoded so far */
  long long limit;             /* the frames there are, when a format knows
                                  them exactly (an encoder's padding after
                                  them): -1 */
  /* decoded frames, stereo, 16-bit; those before pcm_at taken */
  short pcm[MEDIA_PCM_FRAMES * 2];
  int pcm_len, pcm_at;
  /* decodeAudioData's (webaudio.c): every channel's frames as floats,
     in WAV's order (Web Audio's), besides the stereo in pcm: NULL */
  void (*tap)(void * arg, const float * f, int frames, int channels);
  void * tap_arg;
  int skip;                    /* frames still to drop (Opus's pre-skip) */
  int skip0;                   /* the skip at the start: the frames before
                                  the media's time 0 (the readers' timeline
                                  counts them) */
  /* a seek: the frame decoding goes to (-1: none), and the timeline's
     place of the next frame the decoder gives (at_known: once a reader
     knows it). Frames before target are dropped; all while at is not
     known (a decoder primed) */
  long long target, at;
  int at_known;
  const char * error;
  char errbuf[96];
  /* its tags (Orpheus 2), as its headers say them: title, artist,
     album, in UTF-8 (NULL: none) */
  char * tag[3];
};

#define TAG_TITLE  0
#define TAG_ARTIST 1
#define TAG_ALBUM  2

/* a tag set (the first one said is kept): its bytes in UTF-8 */
void media_tag(struct media * m, int which, const char * s, size_t n);
/* an ID3v2 text frame's (its encoding byte first: Latin-1, UTF-16 with
   its BOM, UTF-16BE, UTF-8) */
void media_tag_id3(struct media * m, int which, const unsigned char * b, size_t n);
/* Vorbis comments (Vorbis's, Opus's, FLAC's): the vendor, then
   KEY=value each, little-endian lengths; TITLE, ARTIST, ALBUM taken */
void media_tag_comments(struct media * m, const unsigned char * b, size_t n);
/* an ID3v2 tag at b (ID3v2.2, 2.3, 2.4): its title, artist, album */
void media_tag_id3v2(struct media * m, const unsigned char * b, size_t n);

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
/* the decoding moved to frame `frame` (clamped to the duration), its
   frames not taken dropped: MEDIA_OK (*need: the byte offset the client
   feeds from next, the source restarted there; or (size_t)-1, the bytes
   as they come), MEDIA_MORE (the place is in bytes not yet fed: called
   again once more are), MEDIA_ERROR (the format does not seek). Without
   `jump` (no client to tell), the place is waited for in the bytes as
   they come, never restarted from */
int media_seek(struct media * m, long long frame, int jump, size_t * need);
/* the timeline's place of the next frame of a packet, while a seek waits
   for it (the readers, before each packet whose start they know) */
void media_at(struct media * m, long long at);
void media_close(struct media * m);

#endif
