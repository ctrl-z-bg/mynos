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
 * raw.c: the formats that are their codec's own stream: WAV (mediad's
 * code: PCM, IEEE float, A-law, mu-law), MP3 (minimp3, with the Xing and
 * LAME headers' length and gaps), ADTS AAC (FAAD2) and FLAC, native or in
 * Ogg (dr_flac).
 */

#include <stdlib.h>
#include <string.h>
#include "media.h"
#include "minimp3.h"
#if MEDIA_PATENTED
#include <neaacdec.h>
#endif
#include "dr_flac.h"

static unsigned int le16(const unsigned char * p) { return p[0] | p[1] << 8; }
static unsigned int le32(const unsigned char * p) { return p[0] | p[1] << 8 | p[2] << 16 | (unsigned int)p[3] << 24; }
static unsigned int be32(const unsigned char * p) { return (unsigned int)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }

/* an ID3v2 tag's bytes at off (header, footer), or 0 */
static size_t id3_size(const unsigned char * b)
{
  if (memcmp(b, "ID3", 3) || (b[6] | b[7] | b[8] | b[9]) & 0x80) return 0;
  return 10 + ((size_t)b[6] << 21 | b[7] << 14 | b[8] << 7 | b[9]) + (b[5] & 0x10 ? 10 : 0);
}

/* past the ID3v2 tags at *off: MEDIA_OK, or MEDIA_MORE */
static int skip_id3(struct media * m, size_t * off)
{
  for (;;) {
    const unsigned char * b = source_at(m->src, *off, 10);
    size_t n;
    if (!b) return m->src->ended ? MEDIA_OK : MEDIA_MORE;
    n = id3_size(b);
    if (!n) return MEDIA_OK;
    *off += n;
  }
}

/* ---- WAV ---- */

#define WAVE_PCM    1
#define WAVE_FLOAT  3
#define WAVE_ALAW   6
#define WAVE_MULAW  7

struct wav {
  size_t at, end;              /* the data's bytes left: [at, end) */
  size_t start;                /* the data's first */
  int tag, bits, align;
  float buf[1024 * 8];
};

static int wav_open(struct media * m)
{
  struct wav * w = m->st;
  const unsigned char * b;
  size_t off = 12;
  if (!w) {
    if (!(b = source_at(m->src, 0, 12))) return MEDIA_MORE;
    if (memcmp(b, "RIFF", 4) || memcmp(b + 8, "WAVE", 4)) return media_fail(m, "not a WAVE file");
    w = m->st = calloc(1, sizeof *w);
    if (!w) return media_fail(m, "mediad: out of memory");
  }
  for (;;) {
    unsigned int size;
    if (!(b = source_at(m->src, off, 8))) return MEDIA_MORE;
    size = le32(b + 4);
    if (!memcmp(b, "fmt ", 4)) {
      if (size < 16) return media_fail(m, "a WAVE fmt chunk cut short");
      if (!(b = source_at(m->src, off + 8, size))) return MEDIA_MORE;
      w->tag = (int)le16(b);
      m->channels = (int)le16(b + 2);
      m->rate = (int)le32(b + 4);
      w->align = (int)le16(b + 12);
      w->bits = (int)le16(b + 14);
      if (w->tag == 0xFFFE && size >= 40) w->tag = (int)le16(b + 24);   /* WAVE_FORMAT_EXTENSIBLE */
    }
    else if (!memcmp(b, "data", 4)) {
      if (!w->tag) return media_fail(m, "a WAVE file whose data comes before its fmt");
      w->at = w->start = off + 8;
      /* a stream's size may be unknown (0 or all ones): to the end */
      w->end = size == 0 || size == 0xFFFFFFFF ? (size_t)-1 : w->at + size;
      break;
    }
    off += 8 + size + (size & 1);
  }
  if (m->channels < 1 || m->channels > 8 || w->align < m->channels ||
      !((w->tag == WAVE_PCM && (w->bits == 8 || w->bits == 16 || w->bits == 24 || w->bits == 32)) ||
        (w->tag == WAVE_FLOAT && (w->bits == 32 || w->bits == 64)) ||
        ((w->tag == WAVE_ALAW || w->tag == WAVE_MULAW) && w->bits == 8)) ||
      w->align < m->channels * w->bits / 8)
    return media_fail(m, "a WAVE encoding mediad does not play");
  m->codec = w->tag == WAVE_FLOAT ? "float" : w->tag == WAVE_ALAW ? "alaw" : w->tag == WAVE_MULAW ? "mulaw" : "pcm";
  if (w->end != (size_t)-1) m->duration = (long long)((w->end - w->at) / (size_t)w->align);
  return MEDIA_OK;
}

static float alaw(unsigned char a)
{
  int t, seg;
  a ^= 0x55;
  t = (a & 0xF) << 4;
  seg = (a & 0x70) >> 4;
  if (seg == 0) t += 8;
  else t = (t + 0x108) << (seg - 1);
  return (a & 0x80 ? t : -t) / 32768.0f;
}

static float mulaw(unsigned char u)
{
  int t;
  u = ~u;
  t = ((u & 0xF) << 3) + 0x84;
  t <<= (u & 0x70) >> 4;
  return (u & 0x80 ? 0x84 - t : t - 0x84) / 32768.0f;
}

static int wav_decode(struct media * m)
{
  struct wav * w = m->st;
  size_t avail = source_avail(m->src, w->at), frames, i;
  const unsigned char * b;
  int c, bytes = w->bits / 8;
  if (w->end != (size_t)-1 && avail > w->end - w->at) avail = w->end - w->at;
  frames = avail / (size_t)w->align;
  if (frames > 1024) frames = 1024;
  if (frames == 0) {
    if (w->at >= w->end || m->src->ended) return MEDIA_END;
    return MEDIA_MORE;
  }
  b = source_at(m->src, w->at, frames * (size_t)w->align);
  for (i = 0; i < frames; i++, b += w->align)
    for (c = 0; c < m->channels; c++) {
      const unsigned char * s = b + c * bytes;
      float * f = &w->buf[i * (size_t)m->channels + c];
      if (w->tag == WAVE_ALAW) *f = alaw(*s);
      else if (w->tag == WAVE_MULAW) *f = mulaw(*s);
      else if (w->tag == WAVE_FLOAT && bytes == 4) { float x; memcpy(&x, s, 4); *f = x; }
      else if (w->tag == WAVE_FLOAT) { double x; memcpy(&x, s, 8); *f = (float)x; }
      else if (bytes == 1) *f = (s[0] - 128) / 128.0f;
      else if (bytes == 2) *f = (short)le16(s) / 32768.0f;
      else if (bytes == 3) *f = (int)((unsigned int)s[0] << 8 | s[1] << 16 | (unsigned int)s[2] << 24) / 2147483648.0f;
      else *f = (int)le32(s) / 2147483648.0f;
    }
  media_emit_float(m, w->buf, (int)frames, m->channels, ORDER_WAV);
  w->at += frames * (size_t)w->align;
  return MEDIA_OK;
}

/* a place's bytes: past or before those held (and not past the end):
   the client fetches from it */
static int needs(const struct media * m, size_t off)
{
  return off < m->src->base || (off > m->src->base + m->src->len && !m->src->ended);
}

static int wav_seek(struct media * m, long long frame, size_t * need)
{
  struct wav * w = m->st;
  size_t off = w->start + (size_t)frame * (size_t)w->align;
  if (w->end != (size_t)-1 && off > w->end) off = w->end;
  w->at = off;
  if (needs(m, off)) *need = off;
  media_at(m, frame);
  return MEDIA_OK;
}

static void wav_close(struct media * m)
{
  free(m->st);
}

const struct format format_wav = { "wav", wav_open, wav_decode, wav_close, wav_seek };

/* ---- MP3 ---- */

/* minimp3 finds a frame's start in what it is given; this much ahead
   lets it find it, unless the stream has ended */
#define MP3_AHEAD 16384

struct mp3 {
  mp3dec_t dec;
  size_t at;
  int found;
  size_t first;                /* the first frame of sound (after Xing's) */
  long long index;             /* the frame at `at`: its number */
  int samples;                 /* a frame's */
  unsigned char toc[100];      /* Xing's table of contents (toc_bytes: the
                                  file's bytes it counts), for a seek past
                                  the bytes held; an Info header's bytes
                                  and frames (cbr) say it exactly */
  unsigned long long toc_bytes;
  long long frames_total;      /* the Xing or Info header's count */
  int cbr;                     /* an Info header: a constant bitrate */
  short pcm[MINIMP3_MAX_SAMPLES_PER_FRAME];
};

/* the first frame: its rate and channels; a Xing (or Info) header in it
   says how many frames, and LAME's tag after it the encoder's delay and
   padding */
static int mp3_open(struct media * m)
{
  struct mp3 * s = m->st;
  const unsigned char * b;
  size_t n, side, at;
  int version, mono, samples;
  if (!s) {
    s = m->st = calloc(1, sizeof *s);
    if (!s) return media_fail(m, "mediad: out of memory");
    mp3dec_init(&s->dec);
  }
  if (skip_id3(m, &s->at) == MEDIA_MORE) return MEDIA_MORE;
  /* the first frame's header */
  for (;;) {
    b = source_at(m->src, s->at, 4);
    if (!b) return m->src->ended ? media_fail(m, "no MP3 frame") : MEDIA_MORE;
    if ((n = media_mp3_frame(b, 4)) != 0) break;
    s->at++;
  }
  if (!(b = source_at(m->src, s->at, n))) {
    if (!m->src->ended) return MEDIA_MORE;
    n = source_avail(m->src, s->at);
    b = source_at(m->src, s->at, n);
  }
  version = (b[1] >> 3) & 3;
  mono = (b[3] >> 6) == 3;
  m->rate = (int)((const int[]){ 44100, 48000, 32000 })[(b[2] >> 2) & 3] >> (version == 3 ? 0 : version == 2 ? 1 : 2);
  m->channels = mono ? 1 : 2;
  samples = ((b[1] >> 1) & 3) == 3 ? 384 : ((b[1] >> 1) & 3) == 2 || version == 3 ? 1152 : 576;
  side = version == 3 ? (mono ? 17 : 32) : (mono ? 9 : 17);
  at = 4 + side;
  if (n >= at + 8 && (!memcmp(b + at, "Xing", 4) || !memcmp(b + at, "Info", 4))) {
    unsigned int flags = be32(b + at + 4), frames = 0;
    size_t p = at + 8;
    long long delay = 0, padding = 0;
    s->cbr = !memcmp(b + at, "Info", 4);
    if ((flags & 1) && n >= p + 4) { frames = be32(b + p); p += 4; s->frames_total = frames; }
    if ((flags & 2) && n >= p + 4) { s->toc_bytes = be32(b + p); p += 4; }
    if ((flags & 4) && n >= p + 100) memcpy(s->toc, b + p, 100);
    else s->toc_bytes = 0;
    if (flags & 4) p += 100;
    if (flags & 8) p += 4;
    /* LAME's tag; FFmpeg's encoders write the same, named Lavf or Lavc */
    if (n >= p + 24 && (!memcmp(b + p, "LAME", 4) || !memcmp(b + p, "Lavf", 4) || !memcmp(b + p, "Lavc", 4))) {
      delay = b[p + 21] << 4 | b[p + 22] >> 4;
      padding = (b[p + 22] & 0xF) << 8 | b[p + 23];
    }
    /* minimp3 delays by 529 frames (the decoder's own delay, which LAME's
       delay counts) */
    if (delay) m->skip = (int)delay + 529;
    if (frames) {
      m->duration = (long long)frames * samples - delay - padding;
      if (m->duration < 0) m->duration = 0;
      m->limit = m->duration;
    }
    s->at += n;                                 /* a header, not sound */
  }
  s->first = s->at;
  s->samples = samples;
  m->codec = "mp3";
  return MEDIA_OK;
}

static int mp3_decode(struct media * m)
{
  struct mp3 * s = m->st;
  size_t avail = source_avail(m->src, s->at);
  mp3dec_frame_info_t info;
  int frames;
  if (avail < MP3_AHEAD && !m->src->ended) return MEDIA_MORE;
  if (avail == 0) return MEDIA_END;
  if (avail > 1 << 20) avail = 1 << 20;
  /* (a seek's frames: each where its number says, as minimp3 gives none
     for the first ones, their bit reservoir gone) */
  media_at(m, s->index * s->samples - m->skip0);
  frames = mp3dec_decode_frame(&s->dec, source_at(m->src, s->at, avail), (int)avail, s->pcm, &info);
  if (info.frame_bytes == 0) return m->src->ended ? MEDIA_END : MEDIA_MORE;
  s->at += (size_t)info.frame_bytes;
  s->index++;
  if (frames > 0) media_emit_s16(m, s->pcm, frames, info.channels, ORDER_WAV);
  return MEDIA_OK;
}

/* frames decoded before a seek's (their bit reservoir) */
#define MP3_PRIME 3
/* a place past the bytes held but this near: waited for, not fetched */
#define NEAR (256 << 10)

static void mp3_place(struct mp3 * s, size_t at, long long index)
{
  s->at = at;
  s->index = index;
  mp3dec_init(&s->dec);
}

/* exact through the bytes held (the frames' headers counted from the
   first); past them, estimated (Xing's table of contents, else the first
   frame's size: a constant bitrate) and fetched from there */
static int mp3_seek(struct media * m, long long frame, size_t * need)
{
  struct mp3 * s = m->st;
  long long k = (frame + m->skip0) / s->samples - MP3_PRIME, i = 0;
  size_t at = s->first, held = m->src->base + m->src->len, est;
  const unsigned char * b;
  if (k < 0) k = 0;
  if (at >= m->src->base) {
    while (i < k && (b = source_at(m->src, at, 4)) != NULL) {
      size_t n = media_mp3_frame(b, 4);
      if (n) { at += n; i++; }
      else at++;                                /* not a frame: past it */
    }
    if (i == k || m->src->ended) { mp3_place(s, at, i); return MEDIA_OK; }
  }
  if (s->cbr && s->toc_bytes && s->frames_total > 0)    /* the bytes a frame, on average */
    est = s->first + (size_t)((double)k * (double)s->toc_bytes / (double)s->frames_total);
  else if (s->toc_bytes && m->duration > 0) {
    double pct = 100.0 * (double)(k * s->samples) / (double)m->duration, a, z;
    int j = pct < 0 ? 0 : pct > 99 ? 99 : (int)pct;
    a = s->toc[j];
    z = j < 99 ? s->toc[j + 1] : 256;
    est = s->first + (size_t)((a + (z - a) * (pct - j)) * (double)s->toc_bytes / 256.0);
  }
  else if ((b = source_at(m->src, s->first, 4)) != NULL && media_mp3_frame(b, 4))
    est = s->first + (size_t)k * media_mp3_frame(b, 4);
  else return MEDIA_MORE;
  if (est >= m->src->base && est <= held) { mp3_place(s, est, k); return MEDIA_OK; }
  if (est > held && est - held < NEAR && s->first >= m->src->base) return MEDIA_MORE;
  mp3_place(s, est, k);
  *need = est;
  return MEDIA_OK;
}

static void mp3_close(struct media * m)
{
  free(m->st);
}

const struct format format_mp3 = { "mp3", mp3_open, mp3_decode, mp3_close, mp3_seek };

/* ---- ADTS AAC ---- */

#if MEDIA_PATENTED
struct adts {
  NeAACDecHandle h;
  size_t at;
  size_t first;                /* the first frame */
  long long pos;               /* the frame at `at`: its first sample's place */
};

/* an ADTS frame's bytes, from its header, or 0 */
static size_t adts_frame(const unsigned char * b)
{
  if (b[0] != 0xFF || (b[1] & 0xF6) != 0xF0) return 0;
  return (size_t)(b[3] & 3) << 11 | b[4] << 3 | b[5] >> 5;
}

/* an ADTS frame's frames at the rate played (its raw blocks of 1024 at
   its own rate: SBR's doubles) */
static long long adts_samples(const struct media * m, const unsigned char * b)
{
  static const int rates[] = { 96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350 };
  int idx = (b[2] >> 2) & 15;
  long long n = 1024LL * ((b[6] & 3) + 1);
  if (idx < 13 && m->rate > rates[idx]) n = n * m->rate / rates[idx];
  return n;
}

static int adts_open(struct media * m)
{
  struct adts * s = m->st;
  NeAACDecConfigurationPtr cfg;
  const unsigned char * b;
  unsigned long rate;
  unsigned char ch;
  size_t n;
  long used;
  if (!s) {
    s = m->st = calloc(1, sizeof *s);
    if (!s) return media_fail(m, "mediad: out of memory");
  }
  if (skip_id3(m, &s->at) == MEDIA_MORE) return MEDIA_MORE;
  s->first = s->at;
  if (!(b = source_at(m->src, s->at, 7))) return m->src->ended ? media_fail(m, "no ADTS frame") : MEDIA_MORE;
  if (!(n = adts_frame(b)) || n < 7) return media_fail(m, "not an ADTS stream");
  if (!(b = source_at(m->src, s->at, n))) return m->src->ended ? media_fail(m, "an ADTS frame cut short") : MEDIA_MORE;
  s->h = NeAACDecOpen();
  if (!s->h) return media_fail(m, "mediad: out of memory");
  cfg = NeAACDecGetCurrentConfiguration(s->h);
  cfg->outputFormat = FAAD_FMT_16BIT;
  cfg->downMatrix = 1;
  NeAACDecSetConfiguration(s->h, cfg);
  used = NeAACDecInit(s->h, (unsigned char *)b, (unsigned long)n, &rate, &ch);
  if (used < 0) return media_fail(m, "an ADTS header FAAD2 does not read");
  s->at += (size_t)used;
  m->rate = (int)rate;
  m->channels = ch;
  m->codec = "aac";
  return MEDIA_OK;
}

static int adts_decode(struct media * m)
{
  struct adts * s = m->st;
  NeAACDecFrameInfo info;
  const unsigned char * b = source_at(m->src, s->at, 7);
  short * pcm;
  size_t n;
  if (!b) return m->src->ended ? MEDIA_END : MEDIA_MORE;
  if (!(n = adts_frame(b)) || n < 7) {
    s->at++;                                    /* lost: find the next frame */
    return MEDIA_OK;
  }
  if (!(b = source_at(m->src, s->at, n))) return m->src->ended ? MEDIA_END : MEDIA_MORE;
  media_at(m, s->pos - adts_samples(m, b));     /* (FAAD2 keeps the first frame back) */
  pcm = NeAACDecDecode(s->h, &info, (unsigned char *)b, (unsigned long)n);
  s->at += n;
  s->pos += adts_samples(m, b);
  if (!info.error && pcm && info.samples && info.channels) {
    if (m->decoded == 0 && info.samplerate) m->rate = (int)info.samplerate;
    media_emit_s16(m, pcm, (int)(info.samples / info.channels), info.channels, ORDER_WAV);
  }
  return MEDIA_OK;
}

/* through the bytes held: the frames' headers counted from the first;
   past them, once they have come (no index says where) */
static int adts_seek(struct media * m, long long frame, size_t * need)
{
  struct adts * s = m->st;
  size_t at = s->first, n;
  long long pos = 0;
  const unsigned char * b;
  (void)need;
  /* two frames before: FAAD2 keeps the first back, the second overlaps */
  while ((b = source_at(m->src, at, 7)) != NULL) {
    long long len;
    if (!(n = adts_frame(b)) || n < 7) { at++; continue; }
    len = adts_samples(m, b);
    if (pos + 3 * len > frame) break;
    pos += len;
    at += n;
  }
  if (!b && !m->src->ended) return MEDIA_MORE;
  s->at = at;
  s->pos = pos;
  NeAACDecPostSeekReset(s->h, 0);
  return MEDIA_OK;
}

static void adts_close(struct media * m)
{
  struct adts * s = m->st;
  if (!s) return;
  if (s->h) NeAACDecClose(s->h);
  free(s);
}
#else
static int adts_open(struct media * m) { return media_fail(m, "AAC is left out of this mediad (MEDIA_PATENTED=0)"); }
static int adts_decode(struct media * m) { (void)m; return MEDIA_END; }
static void adts_close(struct media * m) { (void)m; }
#define adts_seek NULL
#endif

const struct format format_adts = { "adts", adts_open, adts_decode, adts_close, adts_seek };

/* ---- FLAC (native, or in Ogg) ---- */

/* dr_flac reads as it needs: this much ahead of it, unless the stream
   has ended (a FLAC frame is far smaller) */
#define FLAC_AHEAD (256 << 10)

struct flac {
  drflac * d;
  struct source * src;
  size_t at;                   /* dr_flac's read position */
  float buf[4096 * 8];
};

static size_t flac_read(void * u, void * out, size_t n)
{
  struct flac * f = u;
  size_t avail = source_avail(f->src, f->at);
  if (n > avail) n = avail;
  memcpy(out, source_at(f->src, f->at, n), n);
  f->at += n;
  return n;
}

static drflac_bool32 flac_seek(void * u, int offset, drflac_seek_origin origin)
{
  struct flac * f = u;
  long long to = origin == DRFLAC_SEEK_SET ? offset : origin == DRFLAC_SEEK_CUR ? (long long)f->at + offset : -1;
  if (to < 0 || (size_t)to > f->src->base + f->src->len) return DRFLAC_FALSE;
  f->at = (size_t)to;
  return DRFLAC_TRUE;
}

static drflac_bool32 flac_tell(void * u, drflac_int64 * cursor)
{
  *cursor = (drflac_int64)((struct flac *)u)->at;
  return DRFLAC_TRUE;
}

static int flac_open(struct media * m)
{
  struct flac * f = m->st;
  if (!f) {
    f = m->st = calloc(1, sizeof *f);
    if (!f) return media_fail(m, "mediad: out of memory");
    f->src = m->src;
  }
  if (source_avail(m->src, 0) < FLAC_AHEAD && !m->src->ended) return MEDIA_MORE;
  f->at = 0;
  f->d = drflac_open(flac_read, flac_seek, flac_tell, f, NULL);
  if (!f->d) return media_fail(m, "a FLAC stream dr_flac does not read");
  if (f->d->channels < 1 || f->d->channels > 8) return media_fail(m, "FLAC with more than 8 channels");
  m->rate = (int)f->d->sampleRate;
  m->channels = f->d->channels;
  m->codec = "flac";
  if (f->d->totalPCMFrameCount) m->duration = (long long)f->d->totalPCMFrameCount;
  return MEDIA_OK;
}

static int flac_decode(struct media * m)
{
  struct flac * f = m->st;
  drflac_uint64 n;
  if (source_avail(m->src, f->at) < FLAC_AHEAD && !m->src->ended) return MEDIA_MORE;
  n = drflac_read_pcm_frames_f32(f->d, 4096, f->buf);
  if (n == 0) return MEDIA_END;
  media_emit_float(m, f->buf, (int)n, m->channels, ORDER_WAV);
  return MEDIA_OK;
}

/* dr_flac's own seek (its seek table, else its search), which reads
   anywhere in the file: once all of it has come */
static int flac_seek_to(struct media * m, long long frame, size_t * need)
{
  struct flac * f = m->st;
  (void)need;
  if (!m->src->ended) return MEDIA_MORE;
  if (!drflac_seek_to_pcm_frame(f->d, (drflac_uint64)frame)) return media_fail(m, "a FLAC seek dr_flac could not do");
  media_at(m, frame);
  return MEDIA_OK;
}

static void flac_close(struct media * m)
{
  struct flac * f = m->st;
  if (!f) return;
  if (f->d) drflac_close(f->d);
  free(f);
}

const struct format format_flac = { "flac", flac_open, flac_decode, flac_close, flac_seek_to };
