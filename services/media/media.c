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
 * media.c: a media's bytes, its format found (the MIME Sniffing
 * Standard's rules for audio and video), canPlayType's answer, and the
 * decoders' frames mixed down to stereo 16-bit.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <ctype.h>
#include "media.h"

/* ---- the bytes ---- */

const unsigned char * source_at(const struct source * s, size_t off, size_t n)
{
  /* (the readers' place, for a live stream's window: the source is the
     media's own, const here only for the readers' sake) */
  if (s->live && off > s->hi) ((struct source *)s)->hi = off;
  if (off < s->base || off - s->base > s->len || s->len - (off - s->base) < n) return NULL;
  return s->buf + (off - s->base);
}

size_t source_avail(const struct source * s, size_t off)
{
  if (off < s->base || off - s->base > s->len) return 0;
  return s->len - (off - s->base);
}

/* a live stream's bytes the readers are done with, dropped (once they
   make a MB, a move of what is left a minute or so of radio apart) */
static void live_window(struct source * s)
{
  size_t keep_from = s->hi > LIVE_KEEP ? s->hi - LIVE_KEEP : 0, drop;
  if (keep_from <= s->base) return;
  drop = keep_from - s->base;
  if (drop > s->len) drop = s->len;
  if (drop < (1u << 20)) return;
  memmove(s->buf, s->buf + drop, s->len - drop);
  s->base += drop;
  s->len -= drop;
}

int source_feed(struct source * s, const void * p, size_t n)
{
  if (s->live) {
    size_t read_to;
    live_window(s);
    read_to = s->hi > s->base ? s->hi - s->base : 0;
    if (read_to > s->len) read_to = s->len;
    if (s->len - read_to + n > LIVE_AHEAD) { s->skipped += n; return 0; }
  }
  if (n > MEDIA_MAX_BYTES - s->len) return -1;
  if (s->len + n > s->cap) {
    size_t cap = s->cap ? s->cap : 65536;
    unsigned char * b;
    while (cap < s->len + n) cap *= 2;
    if (cap > MEDIA_MAX_BYTES) cap = MEDIA_MAX_BYTES;
    b = realloc(s->buf, cap);
    if (!b) return -1;
    s->buf = b;
    s->cap = cap;
  }
  memcpy(s->buf + s->len, p, n);
  s->len += n;
  return 0;
}

void source_restart(struct source * s, size_t off)
{
  s->hi = off;
  s->base = off;
  s->len = 0;
  s->ended = 0;
}

void source_free(struct source * s)
{
  free(s->buf);
  memset(s, 0, sizeof *s);
}

/* ---- the format: the MIME Sniffing Standard, 6.2 ---- */

static int matches(const unsigned char * b, size_t len, const char * pat, const char * mask, size_t n)
{
  size_t i;
  if (len < n) return 0;
  for (i = 0; i < n; i++)
    if ((b[i] & (unsigned char)mask[i]) != (unsigned char)pat[i]) return 0;
  return 1;
}

/* "matches the signature for MP4" */
static int sniff_mp4(const unsigned char * b, size_t len)
{
  size_t box, at;
  if (len < 12) return 0;
  box = (size_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
  if (len < box || box % 4 != 0) return 0;
  if (memcmp(b + 4, "ftyp", 4)) return 0;
  if (!memcmp(b + 8, "mp4", 3)) return 1;
  for (at = 16; at < box; at += 4)
    if (!memcmp(b + at, "mp4", 3)) return 1;
  return 0;
}

/* "parse a vint" */
static size_t vint_size(const unsigned char * b, size_t len, size_t at)
{
  unsigned int mask = 128, n = 1;
  if (at >= len) return 1;
  while (n < 9 && !(b[at] & mask)) { mask >>= 1; n++; }
  return n;
}

/* "matches the signature for WebM" */
static int sniff_webm(const unsigned char * b, size_t len)
{
  size_t iter = 4;
  if (len < 4 || memcmp(b, "\x1A\x45\xDF\xA3", 4)) return 0;
  while (iter < len && iter < 38) {
    if (iter + 1 < len && b[iter] == 0x42 && b[iter + 1] == 0x82) {
      iter += 2;
      if (iter >= len) break;
      iter += vint_size(b, len, iter);
      if (iter + 4 > len) break;
      if (!memcmp(b + iter, "webm", 4)) return 1;
    }
    iter++;
  }
  return 0;
}

/* an MPEG audio frame's header at b: its frame's bytes, or 0 */
size_t media_mp3_frame(const unsigned char * b, size_t len)
{
  static const int rates[3] = { 44100, 48000, 32000 };
  static const int kbps[2][3][16] = {
    { { 0, 32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352, 384, 416, 448 },     /* MPEG-1 L1 */
      { 0, 32, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384 },        /* L2 */
      { 0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320 } },       /* L3 */
    { { 0, 32, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192, 224, 256 },        /* MPEG-2 L1 */
      { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 },
      { 0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160 } },
  };
  int version, layer, br, sr, pad, rate, bitrate;
  if (len < 4 || b[0] != 0xFF || (b[1] & 0xE0) != 0xE0) return 0;
  version = (b[1] >> 3) & 3;                  /* 3: MPEG-1, 2: MPEG-2, 0: 2.5 */
  layer = (b[1] >> 1) & 3;                    /* 3: L1, 2: L2, 1: L3 */
  br = b[2] >> 4;
  sr = (b[2] >> 2) & 3;
  pad = (b[2] >> 1) & 1;
  if (version == 1 || layer == 0 || br == 0 || br == 15 || sr == 3) return 0;
  rate = rates[sr] >> (version == 3 ? 0 : version == 2 ? 1 : 2);
  bitrate = kbps[version == 3 ? 0 : 1][3 - layer][br] * 1000;
  if (layer == 3) return (size_t)(12 * bitrate / rate + pad) * 4;
  if (layer == 1 && version != 3) return (size_t)(72 * bitrate / rate + pad);
  return (size_t)(144 * bitrate / rate + pad);
}

/* "matches the signature for MP3 without ID3": two frames in a row */
static int sniff_mp3(const unsigned char * b, size_t len)
{
  size_t n = media_mp3_frame(b, len);
  return n && n < len && media_mp3_frame(b + n, len - n);
}

/* the type the bytes say (the standard's table, then its three
   algorithms), with two of mediad's own after them: FLAC and ADTS AAC,
   which the standard does not sniff; NULL if none */
static const char * sniffed(const unsigned char * b, size_t len)
{
  if (matches(b, len, "FORM\0\0\0\0AIFF", "\xFF\xFF\xFF\xFF\0\0\0\0\xFF\xFF\xFF\xFF", 12)) return "audio/aiff";
  if (matches(b, len, "ID3", "\xFF\xFF\xFF", 3)) return "audio/mpeg";
  if (matches(b, len, "OggS\0", "\xFF\xFF\xFF\xFF\xFF", 5)) return "application/ogg";
  if (matches(b, len, "MThd\0\0\0\6", "\xFF\xFF\xFF\xFF\xFF\xFF\xFF\xFF", 8)) return "audio/midi";
  if (matches(b, len, "RIFF\0\0\0\0AVI ", "\xFF\xFF\xFF\xFF\0\0\0\0\xFF\xFF\xFF\xFF", 12)) return "video/avi";
  if (matches(b, len, "RIFF\0\0\0\0WAVE", "\xFF\xFF\xFF\xFF\0\0\0\0\xFF\xFF\xFF\xFF", 12)) return "audio/wave";
  if (sniff_mp4(b, len)) return "video/mp4";
  if (sniff_webm(b, len)) return "video/webm";
  if (sniff_mp3(b, len)) return "audio/mpeg";
  if (matches(b, len, "fLaC", "\xFF\xFF\xFF\xFF", 4)) return "audio/flac";
  if (len >= 7 && b[0] == 0xFF && (b[1] & 0xF6) == 0xF0) return "audio/aac";
  return NULL;
}

/* a MIME type's essence, lower case, in buf */
static const char * essence(const char * type, char * buf, size_t size)
{
  size_t i = 0;
  while (*type == ' ' || *type == '\t') type++;
  while (*type && *type != ';' && *type != ' ' && *type != '\t' && i + 1 < size)
    buf[i++] = (char)tolower((unsigned char)*type++);
  buf[i] = 0;
  return buf;
}

static const struct { const char * type; const struct format * fmt; } types[] = {
  { "audio/mpeg", &format_mp3 }, { "audio/mp3", &format_mp3 }, { "audio/x-mpeg", &format_mp3 },
  { "application/ogg", &format_ogg }, { "audio/ogg", &format_ogg }, { "video/ogg", &format_ogg },
  { "audio/opus", &format_ogg },
  { "audio/wave", &format_wav }, { "audio/wav", &format_wav }, { "audio/x-wav", &format_wav },
  { "audio/vnd.wave", &format_wav },
  { "audio/flac", &format_flac }, { "audio/x-flac", &format_flac },
  { "audio/aac", &format_adts }, { "audio/x-aac", &format_adts },
  { "video/mp4", &format_mp4 }, { "audio/mp4", &format_mp4 }, { "audio/x-m4a", &format_mp4 },
  { "video/webm", &format_mkv }, { "audio/webm", &format_mkv },
  { "video/x-matroska", &format_mkv }, { "audio/x-matroska", &format_mkv },
};

static const struct format * by_type(const char * type)
{
  char e[64];
  size_t i;
  essence(type, e, sizeof e);
  for (i = 0; i < sizeof types / sizeof types[0]; i++)
    if (!strcmp(e, types[i].type)) return types[i].fmt;
  return NULL;
}

const struct format * media_sniff(const struct source * s, const char * hint, int * more)
{
  size_t len = source_avail(s, 0);
  const unsigned char * b = source_at(s, 0, len);
  const char * t;
  *more = 0;
  /* the standard's patterns need at most a few frames of MP3; with fewer
     bytes, wait for them unless there are no more */
  if (len < 4096 && !s->ended) { *more = 1; return NULL; }
  t = b ? sniffed(b, len) : NULL;
  /* the sniffed type, else the supplied one (an XML type stays as it is,
     and is no media) */
  return t ? by_type(t) : by_type(hint);
}

/* ---- canPlayType ---- */

/* a video codec (RFC 6381's strings, the codecs' own: WebM's and ISO
   BMFF's) vcodec.c decodes: VP8, VP9 (profiles 0 and 1, 8-bit), AV1
   (Main, 8-bit), H.264 in MP4 (MEDIA_PATENTED) */
static int video_known(const char * c, int mp4)
{
  int prof = -1, level = 0, depth = 8, n;
  char tier[8];
  if (!strcmp(c, "vp8") || !strcmp(c, "vp8.0") || !strcmp(c, "vp9") || !strcmp(c, "vp9.0")) return 1;
  if (!strncmp(c, "vp08.", 5)) return 1;
  if (!strncmp(c, "vp09.", 5)) {
    n = sscanf(c + 5, "%d.%d.%d", &prof, &level, &depth);
    return n >= 3 && (prof == 0 || prof == 1) && depth == 8;
  }
  if (!strncmp(c, "av01.", 5)) {
    n = sscanf(c + 5, "%d.%7[^.].%d", &prof, tier, &depth);
    return n >= 2 && prof == 0 && depth == 8;
  }
#if MEDIA_PATENTED
  if (mp4 && (!strncmp(c, "avc1.", 5) || !strncmp(c, "avc3.", 5) || !strcmp(c, "avc1") || !strcmp(c, "avc3"))) return 1;
#endif
  (void)mp4;
  return 0;
}

static int codec_known(const struct format * f, const char * c, size_t n, int video)
{
  char buf[32];
  if (n == 0 || n >= sizeof buf) return 0;
  memcpy(buf, c, n);
  buf[n] = 0;
  /* (a video type's video codecs: WebM's and MP4's) */
  if (video && (f == &format_mp4 || f == &format_mkv) && video_known(buf, f == &format_mp4)) return 1;
  if (f == &format_mp4)
    return !strcasecmp(buf, "mp4a.40.2") || !strcasecmp(buf, "mp4a.40.5") ||
      !strcasecmp(buf, "mp4a.40.29") || !strcasecmp(buf, "mp4a.40.1") || !strcasecmp(buf, "mp4a.40") ||
      !strcasecmp(buf, "mp4a.69") || !strcasecmp(buf, "mp4a.6B") || !strcasecmp(buf, "mp4a.40.34") ||
      !strcasecmp(buf, "mp4a.66") || !strcasecmp(buf, "mp4a.67") || !strcasecmp(buf, "mp4a.68") ||
      !strcmp(buf, "mp3") || !strcmp(buf, "opus") || !strcasecmp(buf, "Opus");
  if (f == &format_mkv) return !strcmp(buf, "opus") || !strcmp(buf, "vorbis");
  if (f == &format_ogg) return !strcmp(buf, "opus") || !strcmp(buf, "vorbis") || !strcmp(buf, "flac");
  if (f == &format_mp3) return !strcmp(buf, "mp3");
  if (f == &format_wav) return !strcmp(buf, "1");
  if (f == &format_flac) return !strcmp(buf, "flac");
  if (f == &format_adts) return !strcasecmp(buf, "mp4a.40.2") || !strcasecmp(buf, "mp4a.40.5") ||
      !strcasecmp(buf, "mp4a.40.29");
  return 0;
}

const char * media_can_play(const char * type)
{
  const struct format * f = by_type(type);
  const char * p;
  if (!f) return "";
  /* the codecs parameter: each codec known, or nothing */
  for (p = strchr(type, ';'); p; p = strchr(p + 1, ';')) {
    const char * q = p + 1, * end;
    while (*q == ' ' || *q == '\t') q++;
    if (strncasecmp(q, "codecs=", 7)) continue;
    q += 7;
    if (*q == '"') { q++; end = strchr(q, '"'); if (!end) return ""; }
    else end = q + strcspn(q, ";");
    /* (codecs= naming none: as if it were not there) */
    if (q == end) return "maybe";
    while (q < end) {
      size_t n = strcspn(q, ",\"");
      const char * c = q;
      if (c + n > end) n = (size_t)(end - c);
      while (n && (*c == ' ' || *c == '\t')) { c++; n--; }
      while (n && (c[n - 1] == ' ' || c[n - 1] == '\t')) n--;
      if (!codec_known(f, c, n, !strncasecmp(type, "video/", 6))) return "";
      q += strcspn(q, ",\"");
      if (*q == ',') q++;
      else break;
    }
    return "probably";
  }
  return "maybe";
}

/* ---- frames out ---- */

/* each channel's share of left and right, by role */
enum { R_L, R_R, R_C, R_LFE, R_BL, R_BR, R_SL, R_SR, R_BC };
static const float share[][2] = {
  { 1, 0 }, { 0, 1 }, { 0.7071f, 0.7071f }, { 0, 0 },
  { 0.7071f, 0 }, { 0, 0.7071f }, { 0.7071f, 0 }, { 0, 0.7071f }, { 0.5f, 0.5f },
};
/* the roles of WAV's (and FLAC's) channels, then Vorbis's (and Opus's),
   for 3 to 8 channels */
static const unsigned char roles[2][9][8] = {
  { {0}, {0}, {0}, { R_L, R_R, R_C }, { R_L, R_R, R_BL, R_BR }, { R_L, R_R, R_C, R_BL, R_BR },
    { R_L, R_R, R_C, R_LFE, R_BL, R_BR }, { R_L, R_R, R_C, R_LFE, R_BC, R_SL, R_SR },
    { R_L, R_R, R_C, R_LFE, R_BL, R_BR, R_SL, R_SR } },
  { {0}, {0}, {0}, { R_L, R_C, R_R }, { R_L, R_R, R_BL, R_BR }, { R_L, R_C, R_R, R_BL, R_BR },
    { R_L, R_C, R_R, R_BL, R_BR, R_LFE }, { R_L, R_C, R_R, R_SL, R_SR, R_BC, R_LFE },
    { R_L, R_C, R_R, R_SL, R_SR, R_BL, R_BR, R_LFE } },
};

static short clip(float x)
{
  x *= 32768.0f;
  if (x >= 32767.0f) return 32767;
  if (x <= -32768.0f) return -32768;
  return (short)(x < 0 ? x - 0.5f : x + 0.5f);
}

int media_room(const struct media * m)
{
  return MEDIA_PCM_FRAMES - m->pcm_len;
}

/* the frames to drop at the start (*frames less them: how many), or
   before a seek's target, and those past the limit */
static int take_skip(struct media * m, int * frames)
{
  int drop;
  if (m->target >= 0) {
    if (!m->at_known) drop = *frames;           /* a decoder primed */
    else {
      long long d = m->target - m->at;
      drop = d <= 0 ? 0 : d >= *frames ? *frames : (int)d;
      if (drop < *frames) {                     /* there: the frames from it */
        m->decoded = m->at + drop;
        m->target = -1;
      }
      m->at += drop;
    }
  }
  else {
    drop = m->skip < *frames ? m->skip : *frames;
    m->skip -= drop;
  }
  *frames -= drop;
  /* (a live stream has no end: a length its first headers say, an MP3's
     Xing frame count, is not its) */
  if (m->limit >= 0 && !m->src->live && m->decoded + *frames > m->limit)
    *frames = m->decoded >= m->limit ? 0 : (int)(m->limit - m->decoded);
  return drop;
}

/* the frames to the tap, in WAV's order */
static void tap(struct media * m, const float * f, int frames, int channels, int order)
{
  float buf[256 * 8];
  int map[8], i, j, c, done;
  if (order == 0 || channels < 3 || channels > 8) { m->tap(m->tap_arg, f, frames, channels); return; }
  for (j = 0; j < channels; j++)               /* WAV's place j: the order's channel */
    for (map[j] = j, c = 0; c < channels; c++)
      if (roles[order][channels][c] == roles[0][channels][j]) { map[j] = c; break; }
  for (done = 0; done < frames; done += 256) {
    int n = frames - done < 256 ? frames - done : 256;
    for (i = 0; i < n; i++)
      for (j = 0; j < channels; j++) buf[i * channels + j] = f[(size_t)(done + i) * channels + map[j]];
    m->tap(m->tap_arg, buf, n, channels);
  }
}

void media_emit_float(struct media * m, const float * f, int frames, int channels, int order)
{
  int i, c, drop;
  short * out;
  drop = take_skip(m, &frames);
  f += (size_t)drop * channels;
  if (frames > media_room(m)) frames = media_room(m);
  if (m->tap) tap(m, f, frames, channels, order);
  out = m->pcm + 2 * m->pcm_len;
  for (i = 0; i < frames; i++, f += channels) {
    float l = 0, r = 0;
    if (channels == 1) l = r = f[0];
    else if (channels == 2 || channels > 8) { l = f[0]; r = f[1]; }
    else
      for (c = 0; c < channels; c++) {
        const float * s = share[roles[order][channels][c]];
        l += s[0] * f[c];
        r += s[1] * f[c];
      }
    out[2 * i] = clip(l);
    out[2 * i + 1] = clip(r);
  }
  m->pcm_len += frames;
  m->decoded += frames;
}

void media_emit_s16(struct media * m, const short * s, int frames, int channels, int order)
{
  float buf[512 * 8];
  int drop = take_skip(m, &frames), done = 0;
  s += (size_t)drop * channels;
  if (channels == 2 && !m->tap) {           /* (the tap: through the floats) */
    if (frames > media_room(m)) frames = media_room(m);
    memcpy(m->pcm + 2 * m->pcm_len, s, (size_t)frames * 4);
    m->pcm_len += frames;
    m->decoded += frames;
    return;
  }
  while (done < frames && channels <= 8) {
    int n = frames - done < 512 ? frames - done : 512, i;
    for (i = 0; i < n * channels; i++) buf[i] = s[(size_t)done * channels + i] / 32768.0f;
    media_emit_float(m, buf, n, channels, order);
    done += n;
  }
}

int media_fail(struct media * m, const char * why)
{
  if (!m->error) m->error = why;
  return MEDIA_ERROR;
}

/* ---- a media ---- */

int media_open(struct media * m, const char * hint)
{
  int more, r;
  if (m->opened) return MEDIA_OK;
  if (!m->fmt) {
    m->fmt = media_sniff(m->src, hint, &more);
    if (!m->fmt) return more ? MEDIA_MORE : media_fail(m, "not a media type mediad plays");
    m->duration = -1;
    m->limit = -1;
    m->target = -1;
  }
  r = m->fmt->open(m);
  if (r == MEDIA_OK) {
    m->opened = 1;
    m->skip0 = m->skip;
    if (m->codec && (m->rate < 1 || m->channels < 1)) return media_fail(m, "a track without a rate or channels");
    if (!m->codec && !m->vcodec) return media_fail(m, "no track mediad plays");
  }
  else if (r == MEDIA_MORE && m->src->ended) return media_fail(m, "the media ends in its headers");
  return r;
}

int media_decode(struct media * m)
{
  int r = MEDIA_OK, before;
  if (m->pcm_at) {
    memmove(m->pcm, m->pcm + 2 * m->pcm_at, (size_t)(m->pcm_len - m->pcm_at) * 4);
    m->pcm_len -= m->pcm_at;
    m->pcm_at = 0;
  }
  before = m->pcm_len;
  while (m->pcm_len == before) {
    r = m->fmt->decode(m);
    if (r != MEDIA_OK) break;
  }
  if (r == MEDIA_MORE && m->src->ended) r = MEDIA_END;   /* cut short: what there is */
  if (m->pcm_len > before && r != MEDIA_ERROR) return MEDIA_OK;
  return r;
}

void media_at(struct media * m, long long at)
{
  if (m->target < 0) return;
  m->at = at;
  m->at_known = 1;
}

int media_seek(struct media * m, long long frame, int jump, size_t * need)
{
  int r;
  *need = (size_t)-1;
  if (!m->opened || !m->fmt->seek) return media_fail(m, "this media does not seek");
  if (frame < 0) frame = 0;
  if (m->duration >= 0 && frame > m->duration) frame = m->duration;
  m->pcm_len = m->pcm_at = 0;
  m->skip = 0;
  m->target = frame;
  m->at_known = 0;
  m->decoded = frame;                           /* until the frames come */
  r = m->fmt->seek(m, frame, need);
  if (r == MEDIA_OK && *need != (size_t)-1) {
    if (!jump) { *need = (size_t)-1; return MEDIA_MORE; }
    source_restart(m->src, *need);
  }
  return r;
}

void media_close(struct media * m)
{
  if (m->fmt && m->fmt->close) m->fmt->close(m);
  m->fmt = NULL;
  m->st = NULL;
}
