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
 * encode.c: sound encoded (doc/decisions/media.md, "Encoding"): MP3, by
 * LAME; FLAC (flacenc.c) and Opus in Ogg (opusenc.c, libopus), mynos-dchy.65; Vorbis in Ogg (oggvorbis.c, libvorbis), mynos-dchy.66. A program opens an encoding (format, rate, channels, quality,
 * tags), sends its samples in pieces, each answered with the bytes that
 * came out, and writes its file itself; the end's answer has the last
 * bytes, and those to write again near the file's start (MP3's Info
 * frame: the length, for players and for a playback without gaps).
 *
 * The main thread only finds the encoding a request is for; its thread
 * does the work and answers. An encoding goes with its program.
 */

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos_wire.h>
#include <lame.h>
#include "encode.h"
#include "flacenc.h"
#include "opusenc.h"
#include "oggvorbis.h"

#define PROTOCOL "media/1"
#define MAXENC   16
#define MAXPIECE (1u << 20)      /* bytes of samples a request */
#define MAXTAG   (4u << 20)      /* a tag's (a cover is one) */

struct encoding {
  int used;                      /* its thread is to be joined */
  int over;                      /* its thread has ended (under mx) */
  int id, owner;
  pthread_t thread;
  int kind, ch;                  /* the request to do, its message NULL: none */
  mynos_msg_t * msg;
  /* (its thread's alone) */
  lame_t gf;                     /* MP3's */
  struct flacenc * fl;           /* FLAC's */
  struct opusenc * op;           /* Opus's */
  struct oggvorbis * vo;         /* Vorbis's (mynos-dchy.66) */
  int channels, floats;          /* floats: 32-bit, else 16-bit integers */
  size_t head;                   /* the ID3v2 tag's size: the Info frame's place */
};

static struct encoding encs[MAXENC];
static pthread_mutex_t mx = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t work = PTHREAD_COND_INITIALIZER;
static int next_id = 1;

/* ---- replies ---- */

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "mediad: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(ch, &w);
}

/* a request's reader, after the protocol and the kind */
static void arguments(wire_reader * r, mynos_msg_t * m)
{
  unsigned int n;
  wire_reader_init(r, m->start, m->size);
  wire_get_string(r, &n);
  wire_get_int(r);
}

/* ---- MP3 ---- */

static void quiet(const char * format, va_list ap) { (void)format; (void)ap; }

static int is(const char * s, unsigned int n, const char * what)
{
  return n == strlen(what) && !memcmp(s, what, n);
}

/* a tag, in UTF-8: NULL, or why not */
static const char * set_tag(lame_t gf, const char * name, unsigned int nn, const char * v, unsigned int nv)
{
  static const struct { const char * name, * frame; } frames[] = {
    { "title", "TIT2" }, { "artist", "TPE1" }, { "album", "TALB" }, { "album_artist", "TPE2" },
    { "track", "TRCK" }, { "date", "TYER" }, { "genre", "TCON" }, { "composer", "TCOM" },
  };
  char * text;
  int bad = 1;
  size_t i;
  if (nv == 0) return NULL;
  if (nv > MAXTAG) return "encode: a tag over 4 MB";
  if (is(name, nn, "cover"))
    return id3tag_set_albumart(gf, v, nv) ? "encode: the cover is not a JPEG, PNG or GIF picture" : NULL;
  if (memchr(v, 0, nv)) return "encode: a tag with a zero byte";
  if (!(text = malloc(nv + 1))) return "mediad: out of memory";
  memcpy(text, v, nv);
  text[nv] = 0;
  if (is(name, nn, "comment")) bad = id3tag_set_comment_utf8(gf, "XXX", "", text);
  for (i = 0; i < sizeof frames / sizeof frames[0]; i++)
    if (is(name, nn, frames[i].name)) bad = id3tag_set_textinfo_utf8(gf, frames[i].frame, text);
  free(text);
  return bad ? "encode: a tag not known, or not UTF-8 (title, artist, album, album_artist, track, "
               "date, genre, composer, comment, cover)" : NULL;
}

static int one_of(const int * l, int v)
{
  for (; *l; l++) if (*l == v) return 1;
  return 0;
}

/* FLAC and Opus: their tags as Vorbis comments (a cover left out) */
static const char * comment_key(const char * name, unsigned nn)
{
  static const struct { const char * name, * key; } keys[] = {
    { "title", "TITLE" }, { "artist", "ARTIST" }, { "album", "ALBUM" }, { "album_artist", "ALBUMARTIST" },
    { "track", "TRACKNUMBER" }, { "date", "DATE" }, { "genre", "GENRE" }, { "composer", "COMPOSER" },
    { "comment", "COMMENT" },
  };
  for (size_t i = 0; i < sizeof keys / sizeof keys[0]; i++) if (is(name, nn, keys[i].name)) return keys[i].key;
  return NULL;
}

static void answer_head(struct encoding * e, int ch, unsigned char * head, size_t n)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, e->id);
  wire_put_string(&w, head ? (const char *)head : "", (unsigned int)n);
  send_reply(ch, &w);
}

/* fmt: 0 FLAC, 1 Opus, 2 Vorbis */
static int open_other(struct encoding * e, int ch, wire_reader * r, int fmt, const char * sample, unsigned ns,
                      long long rate, long long channels, long long bitrate, long long quality, long long ntags)
{
  const char * keys[64], * values[64];
  unsigned lens[64], nn, nv;
  int k = 0;
  unsigned char * head = NULL;
  size_t nhead = 0;
  const char * err = NULL;
  if (!is(sample, ns, "s16") && !is(sample, ns, "f32")) err = "encode: samples: s16, f32";
  else if (channels != 1 && channels != 2) err = "encode: 1 or 2 channels";
  else if (fmt == 0 && (rate < 1 || rate > 655350)) err = "encode: FLAC's rates: 1 to 655350";
  else if (fmt == 1 && rate != 48000) err = "encode: Opus at 48000 Hz";
  else if (fmt == 1 && bitrate != 0 && (bitrate < 6 || bitrate > 510)) err = "encode: Opus from 6 to 510 kbit/s";
  else if (fmt == 2 && (rate < 8000 || rate > 192000)) err = "encode: Vorbis's rates: 8000 to 192000";
  else if (fmt == 2 && (bitrate < 0 || bitrate > 500)) err = "encode: Vorbis up to 500 kbit/s";
  else if (fmt == 2 && (quality < 0 || quality > 9)) err = "encode: quality: 0 (the best) to 9";
  for (; ntags > 0 && !err; ntags--) {
    const char * name = wire_get_string(r, &nn), * v = wire_get_string(r, &nv);
    const char * key = r->error ? NULL : comment_key(name, nn);
    if (r->error) err = "malformed request";
    else if (nv > MAXTAG) err = "encode: a tag over 4 MB";
    else if (key && nv > 0 && !memchr(v, 0, nv)) { keys[k] = key; values[k] = v; lens[k] = nv; k++; }
  }
  if (!err && !wire_at_end(r)) err = "malformed request";
  if (err) { reply_error(ch, err); return -1; }
  e->channels = (int)channels;
  e->floats = is(sample, ns, "f32");
  if (fmt == 0) {
    if (!(e->fl = flacenc_new((int)rate, e->channels, e->floats)) || flacenc_head(e->fl, k, keys, values, lens, &head, &nhead) < 0)
      err = "mediad: out of memory";
  } else if (fmt == 1) {
    if (!(e->op = opusenc_new(e->channels, e->floats, (int)bitrate)) || opusenc_head(e->op, k, keys, values, lens, &head, &nhead) < 0)
      err = "encode: the Opus encoder refuses these settings";
  } else {
    if (!(e->vo = oggvorbis_new((int)rate, e->channels, e->floats, (int)bitrate, (int)quality))
        || oggvorbis_head(e->vo, k, keys, values, lens, &head, &nhead) < 0)
      err = "encode: the Vorbis encoder refuses these settings (its rate and bit rate)";
  }
  if (err) { free(head); reply_error(ch, err); return -1; }
  answer_head(e, ch, head, nhead);
  free(head);
  return 0;
}

/* the encoder made, and its answer (the encoding's number, the file's
   first bytes): 0, or -1 (answered) */
static int do_open(struct encoding * e, int ch, wire_reader * r)
{
  static const int rates[] = { 8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000, 0 };
  static const int mpeg1[] = { 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0 };
  static const int mpeg2[] = { 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 0 };
  static const int mpeg25[] = { 8, 16, 24, 32, 40, 48, 56, 64, 0 };
  unsigned int nf, ns, nn, nv;
  const char * format = wire_get_string(r, &nf), * sample = wire_get_string(r, &ns);
  long long rate = wire_get_int(r), channels = wire_get_int(r);
  long long bitrate = wire_get_int(r), quality = wire_get_int(r), ntags = wire_get_int(r);
  const char * err = NULL;
  unsigned char * head = NULL;
  wire_writer w;
  if (r->error || ntags < 0 || ntags > 64) { reply_error(ch, "malformed request"); return -1; }
  if (is(format, nf, "flac") || is(format, nf, "opus") || is(format, nf, "vorbis"))
    return open_other(e, ch, r, is(format, nf, "flac") ? 0 : is(format, nf, "opus") ? 1 : 2, sample, ns, rate, channels,
                      bitrate, quality, ntags);
  if (!is(format, nf, "mp3")) err = "encode: formats: mp3, flac, opus, vorbis";
  else if (!is(sample, ns, "s16") && !is(sample, ns, "f32")) err = "encode: samples: s16, f32";
  else if (channels != 1 && channels != 2) err = "encode: 1 or 2 channels";
  else if (rate < 1 || rate > 48000 || !one_of(rates, (int)rate))
    err = "encode: MP3's rates: 8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000";
  else if (bitrate < 0 || bitrate > 320 ||
           (bitrate && !one_of(rate >= 32000 ? mpeg1 : rate >= 16000 ? mpeg2 : mpeg25, (int)bitrate)))
    err = "encode: not one of MP3's bit rates at this rate";
  else if (quality < 0 || quality > 9) err = "encode: quality: 0 (the best) to 9";
  if (err) { reply_error(ch, err); return -1; }
  if (!(e->gf = lame_init())) { reply_error(ch, "mediad: out of memory"); return -1; }
  e->channels = (int)channels;
  e->floats = is(sample, ns, "f32");
  lame_set_errorf(e->gf, quiet);
  lame_set_debugf(e->gf, quiet);
  lame_set_msgf(e->gf, quiet);
  lame_set_num_channels(e->gf, e->channels);
  lame_set_in_samplerate(e->gf, (int)rate);
  lame_set_out_samplerate(e->gf, (int)rate);     /* (never resampled here) */
  lame_set_mode(e->gf, channels == 1 ? MONO : JOINT_STEREO);
  if (bitrate) {
    lame_set_VBR(e->gf, vbr_off);
    lame_set_brate(e->gf, (int)bitrate);
  } else {
    lame_set_VBR(e->gf, vbr_default);
    lame_set_VBR_q(e->gf, (int)quality);
  }
  lame_set_bWriteVbrTag(e->gf, 1);
  id3tag_init(e->gf);
  id3tag_v2_only(e->gf);
  lame_set_write_id3tag_automatic(e->gf, 0);
  for (; ntags > 0 && !err; ntags--) {
    const char * name = wire_get_string(r, &nn), * v = wire_get_string(r, &nv);
    err = r->error ? "malformed request" : set_tag(e->gf, name, nn, v, nv);
  }
  if (!err && !wire_at_end(r)) err = "malformed request";
  if (!err && lame_init_params(e->gf) < 0) err = "encode: LAME refuses these settings";
  if (!err) {
    e->head = lame_get_id3v2_tag(e->gf, NULL, 0);
    if (e->head && !(head = malloc(e->head))) err = "mediad: out of memory";
    else if (e->head && lame_get_id3v2_tag(e->gf, head, e->head) != e->head) err = "encode: the tags failed";
  }
  if (err) { free(head); reply_error(ch, err); return -1; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, e->id);
  wire_put_string(&w, head ? (const char *)head : "", (unsigned int)e->head);
  free(head);
  send_reply(ch, &w);
  return 0;
}

static void do_samples(struct encoding * e, int ch, wire_reader * r)
{
  unsigned int n, frame = e->channels * (e->floats ? 4 : 2);
  const char * b;
  void * pcm;                              /* (aligned: a message's bytes are not) */
  unsigned char * out;
  int frames, size, got;
  wire_get_int(r);
  b = wire_get_string(r, &n);
  if (r->error || !wire_at_end(r)) { reply_error(ch, "malformed request"); return; }
  if (n > MAXPIECE || n % frame) {
    reply_error(ch, n > MAXPIECE ? "encode: 1 MB of samples at a time at most" : "encode: not whole frames");
    return;
  }
  frames = n / frame;
  if (e->fl || e->op || e->vo) {           /* (FLAC, Opus, Vorbis: their own) */
    unsigned char * bytes = NULL;
    size_t nb = 0;
    void * al = malloc(n ? n : 1);
    int bad = !al;
    if (al) {
      memcpy(al, b, n);
      bad = (e->fl ? flacenc_samples(e->fl, al, frames, &bytes, &nb)
             : e->op ? opusenc_samples(e->op, al, frames, &bytes, &nb)
             : oggvorbis_samples(e->vo, al, frames, &bytes, &nb)) < 0;
      free(al);
    }
    if (bad) reply_error(ch, "encode: the encoder failed, or out of memory");
    else {
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_string(&w, bytes ? (const char *)bytes : "", (unsigned int)nb);
      send_reply(ch, &w);
    }
    free(bytes);
    return;
  }
  size = frames + frames / 4 + 7200;       /* (lame.h's worst case) */
  pcm = malloc(n ? n : 1);
  out = malloc(size);
  if (!pcm || !out) { free(pcm); free(out); reply_error(ch, "mediad: out of memory"); return; }
  memcpy(pcm, b, n);
  if (frames == 0) got = 0;
  else if (e->floats)
    got = e->channels == 2 ? lame_encode_buffer_interleaved_ieee_float(e->gf, pcm, frames, out, size)
                           : lame_encode_buffer_ieee_float(e->gf, pcm, pcm, frames, out, size);
  else
    got = e->channels == 2 ? lame_encode_buffer_interleaved(e->gf, pcm, frames, out, size)
                           : lame_encode_buffer(e->gf, pcm, pcm, frames, out, size);
  if (got < 0) reply_error(ch, "encode: samples that are not numbers, or LAME failed");
  else {
    wire_writer w;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, (const char *)out, got);
    send_reply(ch, &w);
  }
  free(pcm);
  free(out);
}

static void do_end(struct encoding * e, int ch)
{
  /* (the samples still inside, less than two frames of them, and the bit
     reservoir; the Info frame: a frame at most, 2880 bytes) */
  static const int size = 16384;
  unsigned char * out = malloc(size), * info = malloc(size);
  int got;
  size_t ninfo;
  wire_writer w;
  if (!out || !info) { free(out); free(info); reply_error(ch, "mediad: out of memory"); return; }
  if (e->fl || e->op || e->vo) {           /* (FLAC: its STREAMINFO again at 8; Opus, Vorbis: nothing) */
    unsigned char * bytes = NULL, si[34];
    size_t nb = 0, at = 0;
    int bad = e->fl ? flacenc_end(e->fl, &bytes, &nb, si, &at) < 0
              : e->op ? opusenc_end(e->op, &bytes, &nb) < 0
              : oggvorbis_end(e->vo, &bytes, &nb) < 0;
    if (bad) reply_error(ch, "encode: the encoder failed at the end");
    else {
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_string(&w, bytes ? (const char *)bytes : "", (unsigned int)nb);
      wire_put_int(&w, (long long)at);
      wire_put_string(&w, e->fl ? (const char *)si : "", e->fl ? 34u : 0u);
      send_reply(ch, &w);
    }
    free(bytes); free(out); free(info);
    return;
  }
  got = lame_encode_flush(e->gf, out, size);
  if (got < 0) reply_error(ch, "encode: LAME failed at the end");
  else {
    ninfo = lame_get_lametag_frame(e->gf, info, size);
    if (ninfo > (size_t)size) ninfo = 0;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, (const char *)out, got);
    wire_put_int(&w, (long long)e->head);
    wire_put_string(&w, (const char *)info, (unsigned int)ninfo);
    send_reply(ch, &w);
  }
  free(out);
  free(info);
}

/* ---- an encoding's thread ---- */

static int owner_alive(int pid)
{
  int info = mynos_processInfo(pid);
  return info >= 0 && (info & MYNOS_PROC_ALIVE);
}

static void * encoder(void * arg)
{
  struct encoding * e = arg;
  int going = 1;
  mynos_threadName("encoder");
  pthread_mutex_lock(&mx);
  while (going) {
    struct timespec until;
    mynos_msg_t * m;
    wire_reader r;
    int kind, ch;
    if (!e->msg) {
      clock_gettime(CLOCK_REALTIME, &until);
      until.tv_sec++;
      if (pthread_cond_timedwait(&work, &mx, &until) == ETIMEDOUT && !e->msg && !owner_alive(e->owner))
        going = 0;
      continue;
    }
    m = e->msg; kind = e->kind; ch = e->ch;
    e->msg = NULL;               /* (its next one may come as soon as this is answered) */
    pthread_mutex_unlock(&mx);
    arguments(&r, m);
    switch (kind - ENCODE_FIRST) {
    case 0: going = do_open(e, ch, &r) == 0; break;
    case 1: do_samples(e, ch, &r); break;
    case 2: do_end(e, ch); going = 0; break;
    default: {
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      send_reply(ch, &w);
      going = 0;
    } }
    mynos_freeMsg(&m);
    pthread_mutex_lock(&mx);
  }
  if (e->msg) {                  /* (one sent after the end) */
    reply_error(e->ch, "encode: no such encoding");
    mynos_freeMsg(&e->msg);
    e->msg = NULL;
  }
  if (e->gf) lame_close(e->gf);
  e->gf = NULL;
  flacenc_free(e->fl); e->fl = NULL;
  opusenc_free(e->op); e->op = NULL;
  oggvorbis_free(e->vo); e->vo = NULL;
  e->over = 1;
  pthread_mutex_unlock(&mx);
  return NULL;
}

/* ---- requests (mediad's main thread) ---- */

void encode_request(int kind, int ch, mynos_msg_t * m, int caller)
{
  struct encoding * e = NULL;
  const char * err = NULL;
  int i;
  pthread_mutex_lock(&mx);
  if (kind == ENCODE_FIRST) {
    pthread_attr_t attr;
    for (i = 0; i < MAXENC && !e; i++) {
      if (encs[i].used && encs[i].over) {        /* (it has let go of mx for good) */
        pthread_t t = encs[i].thread;
        pthread_mutex_unlock(&mx);
        pthread_join(t, NULL);
        pthread_mutex_lock(&mx);
        encs[i].used = 0;
      }
      if (!encs[i].used) e = &encs[i];
    }
    if (!e) err = "encode: too many encodings";
    else {
      memset(e, 0, sizeof *e);
      e->id = next_id++;
      e->owner = caller;
      pthread_attr_init(&attr);
      pthread_attr_setstacksize(&attr, 1 << 20);
      if (pthread_create(&e->thread, &attr, encoder, e)) err = "mediad: no thread for the encoding";
      else e->used = 1;
      pthread_attr_destroy(&attr);
    }
  } else {
    wire_reader r;
    long long id;
    arguments(&r, m);
    id = wire_get_int(&r);
    if (r.error || (kind != ENCODE_FIRST + 1 && !wire_at_end(&r))) err = "malformed request";
    for (i = 0; i < MAXENC && !err && !e; i++)
      if (encs[i].used && !encs[i].over && encs[i].id == id) e = &encs[i];
    if (!err && !e) err = "encode: no such encoding";
    else if (!err && e->owner != caller) err = "encode: not your encoding";
    else if (!err && e->msg) err = "encode: its last request is not answered yet";
  }
  if (!err) {
    e->kind = kind;
    e->ch = ch;
    e->msg = m;
    pthread_cond_broadcast(&work);
  }
  pthread_mutex_unlock(&mx);
  if (err) { reply_error(ch, err); mynos_freeMsg(&m); }
}
