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
#include "vcodec.h"

/* ---- the bytes (choice 13: a few stretches, the readers' window) ---- */

const unsigned char * source_at(const struct source * s, size_t off, size_t n)
{
  int i;
  /* (the readers' place, for a live stream's window: the source is the
     media's own, const here only for the readers' sake) */
  if (s->live && off > s->hi) ((struct source *)s)->hi = off;
  for (i = 0; i < s->nx; i++) {
    const struct extent * e = &s->x[i];
    if (off >= e->base && off - e->base <= e->len && e->len - (off - e->base) >= n) return e->buf + (off - e->base);
  }
  return NULL;
}

size_t source_avail(const struct source * s, size_t off)
{
  size_t best = 0;
  int i;
  for (i = 0; i < s->nx; i++) {
    const struct extent * e = &s->x[i];
    if (off >= e->base && off - e->base <= e->len && e->len - (off - e->base) > best) best = e->len - (off - e->base);
  }
  return best;
}

size_t source_room(const struct source * s);

int source_needs(const struct source * s, size_t off)
{
  int i;
  if (off == s->next || (s->ended && off >= s->next)) return 0;
  /* (a little past what is fed, and room for the bytes up to it: on its
     way, fed in order) */
  if (s->jumps && off > s->next && off - s->next < SOURCE_AHEAD / 2 && off - s->next < source_room(s)) return 0;
  for (i = 0; i < s->nx; i++)
    if (off >= s->x[i].base && off - s->x[i].base < s->x[i].len) return 0;
  return 1;
}

size_t source_held(const struct source * s)
{
  size_t t = 0;
  int i;
  for (i = 0; i < s->nx; i++) t += s->x[i].len;
  return t;
}

/* the lowest offset the readers still need (SIZE_MAX: none says) */
static size_t keep_lo(const struct source * s)
{
  size_t lo = (size_t)-1;
  int r;
  for (r = 0; r < SOURCE_READERS; r++) if ((s->kept >> r & 1) && s->keep[r] < lo) lo = s->keep[r];
  return lo;
}

static void drop_extent(struct source * s, int i)
{
  free(s->x[i].buf);
  memmove(&s->x[i], &s->x[i + 1], (size_t)(s->nx - i - 1) * sizeof s->x[0]);
  s->nx--;
  if (s->cur > i) s->cur--;
  else if (s->cur == i) s->cur = s->nx ? 0 : 0;
}

/* the fed stretch's bytes well behind the readers, dropped (once they
   make a MB: a move of what is left) */
static void trim(struct source * s)
{
  struct extent * e;
  size_t lo, drop;
  if (!s->jumps || !s->kept || s->live || !s->nx) return;
  lo = keep_lo(s);
  e = &s->x[s->cur];
  if (lo == (size_t)-1 || lo < e->base + SOURCE_BEHIND) return;
  drop = lo - SOURCE_BEHIND - e->base;
  if (drop > e->len) drop = e->len;
  if (drop < (1u << 20)) return;
  memmove(e->buf, e->buf + drop, e->len - drop);
  e->base += drop;
  e->len -= drop;
}

/* room for n more: the other stretches dropped, those farthest from the
   readers first (none a reader needs: what they copied they keep) */
static int make_room(struct source * s, size_t n)
{
  size_t lo = keep_lo(s);
  while (source_held(s) + n > MEDIA_MAX_BYTES && s->nx > 1) {
    int i, far = -1;
    size_t d = 0;
    for (i = 0; i < s->nx; i++) {
      size_t dist;
      if (i == s->cur) continue;
      dist = lo == (size_t)-1 ? (size_t)-1 - s->x[i].base
           : s->x[i].base > lo ? s->x[i].base - lo : lo - s->x[i].base;
      if (far < 0 || dist >= d) { far = i; d = dist; }
    }
    if (far < 0) break;
    drop_extent(s, far);
  }
  return source_held(s) + n > MEDIA_MAX_BYTES ? -1 : 0;
}

/* a live stream's bytes the readers are done with, dropped (once they
   make a MB, a move of what is left a minute or so of radio apart) */
static void live_window(struct source * s)
{
  struct extent * e = &s->x[s->cur];
  size_t keep_from = s->hi > LIVE_KEEP ? s->hi - LIVE_KEEP : 0, drop;
  if (keep_from <= e->base) return;
  drop = keep_from - e->base;
  if (drop > e->len) drop = e->len;
  if (drop < (1u << 20)) return;
  memmove(e->buf, e->buf + drop, e->len - drop);
  e->base += drop;
  e->len -= drop;
}

int source_feed(struct source * s, const void * p, size_t n)
{
  struct extent * e;
  int i;
  if (!s->nx) {                                  /* (the first bytes: a stretch from next) */
    memset(&s->x[0], 0, sizeof s->x[0]);
    s->x[0].base = s->next;
    s->nx = 1;
    s->cur = 0;
  }
  e = &s->x[s->cur];
  if (s->live) {
    size_t read_to;
    live_window(s);
    read_to = s->hi > e->base ? s->hi - e->base : 0;
    if (read_to > e->len) read_to = e->len;
    if (e->len - read_to + n > LIVE_AHEAD) { s->skipped += n; return 0; }
  }
  else {
    trim(s);
    if (make_room(s, n) < 0) return -1;
    e = &s->x[s->cur];
  }
  if (e->len + n > e->cap) {
    size_t cap = e->cap ? e->cap : 65536;
    unsigned char * b;
    while (cap < e->len + n) cap *= 2;
    if (cap > MEDIA_MAX_BYTES) cap = MEDIA_MAX_BYTES;
    if (cap < e->len + n) return -1;
    b = realloc(e->buf, cap);
    if (!b) return -1;
    e->buf = b;
    e->cap = cap;
  }
  memcpy(e->buf + e->len, p, n);
  e->len += n;
  s->next += n;
  /* (reaching a stretch held after it: the two one, fed on from its end) */
  for (i = 0; i < s->nx; i++) {
    struct extent * o = &s->x[i];
    if (i == s->cur || o->base > s->next || o->base < e->base || o->base + o->len <= s->next) continue;
    {
      size_t more = o->base + o->len - s->next;
      if (e->len + more > e->cap) {
        unsigned char * b = realloc(e->buf, e->len + more);
        if (!b) break;
        e->buf = b;
        e->cap = e->len + more;
      }
      memcpy(e->buf + e->len, o->buf + (s->next - o->base), more);
      e->len += more;
      s->next += more;
      drop_extent(s, i);
      e = &s->x[s->cur];
      if (s->eof_known && s->next >= s->eof) s->ended = 1;
      break;
    }
  }
  return 0;
}

size_t source_room(const struct source * s)
{
  size_t lim, other = 0, ahead;
  int i;
  if (s->ended) return 0;
  if (s->live) return LIVE_AHEAD;
  for (i = 0; i < s->nx; i++) if (i != s->cur) other += s->x[i].len;
  /* (the other stretches go when room is wanted) */
  lim = source_held(s) - other;
  lim = lim < MEDIA_MAX_BYTES ? MEDIA_MAX_BYTES - lim : 0;
  if (s->jumps && s->kept && s->nx) {
    const struct extent * e = &s->x[s->cur];
    size_t lo = keep_lo(s);
    ahead = lo != (size_t)-1 && lo >= e->base && lo <= s->next ? s->next - lo : lo > s->next ? 0 : e->len;
    ahead = ahead < SOURCE_AHEAD ? SOURCE_AHEAD - ahead : 0;
    if (ahead < lim) lim = ahead;
  }
  return lim;
}

void source_end(struct source * s)
{
  s->ended = 1;
  s->eof_known = 1;
  s->eof = s->next;
}

void source_length(struct source * s, size_t len)
{
  s->eof_known = 1;
  s->eof = len;
  if (s->next >= len) s->ended = 1;
}

void source_restart(struct source * s, size_t off)
{
  int i;
  s->hi = off;
  for (i = 0; i < s->nx; i++)
    if (off >= s->x[i].base && off - s->x[i].base <= s->x[i].len) {
      s->cur = i;
      s->next = s->x[i].base + s->x[i].len;
      s->ended = s->eof_known && s->next >= s->eof;
      return;
    }
  if (s->nx == SOURCE_EXTENTS) {                 /* (the stretch farthest from off goes) */
    int far = 0;
    size_t d = 0;
    for (i = 0; i < s->nx; i++) {
      size_t dist = s->x[i].base > off ? s->x[i].base - off : off - s->x[i].base;
      if (dist >= d) { far = i; d = dist; }
    }
    drop_extent(s, far);
  }
  memset(&s->x[s->nx], 0, sizeof s->x[0]);
  s->x[s->nx].base = off;
  s->cur = s->nx++;
  s->next = off;
  s->ended = s->eof_known && off >= s->eof;
}

void source_keep(struct source * s, int r, size_t off)
{
  if (r < 0 || r >= SOURCE_READERS) return;
  s->kept |= 1u << r;
  s->keep[r] = off;
}

void source_unkeep(struct source * s, int r)
{
  if (r >= 0 && r < SOURCE_READERS) s->keep[r] = (size_t)-1;
}

int source_want(struct source * s, size_t off)
{
  if (!s->jumps || !source_needs(s, off)) return 0;
  source_restart(s, off);
  return 1;
}

int source_want_range(struct source * s, size_t off, size_t n)
{
  if (source_at(s, off, n)) return 0;
  return source_want(s, off + source_avail(s, off));
}

void source_free(struct source * s)
{
  int i;
  for (i = 0; i < s->nx; i++) free(s->x[i].buf);
  memset(s, 0, sizeof *s);
}

/* ---- tags (Orpheus 2) ---- */

void media_tag(struct media * m, int which, const char * s, size_t n)
{
  char * t;
  if (which < 0 || which > 2 || m->tag[which]) return;
  while (n && (s[n - 1] == 0 || s[n - 1] == ' ')) n--;   /* (a terminator, padding) */
  if (!n || n > 1024) return;
  if (!(t = malloc(n + 1))) return;
  memcpy(t, s, n);
  t[n] = 0;
  m->tag[which] = t;
}

/* a code point's UTF-8 into o (its length) */
static size_t utf8(unsigned int c, char * o)
{
  if (c < 0x80) { o[0] = (char)c; return 1; }
  if (c < 0x800) { o[0] = (char)(0xC0 | c >> 6); o[1] = (char)(0x80 | (c & 63)); return 2; }
  if (c < 0x10000) { o[0] = (char)(0xE0 | c >> 12); o[1] = (char)(0x80 | (c >> 6 & 63)); o[2] = (char)(0x80 | (c & 63)); return 3; }
  o[0] = (char)(0xF0 | c >> 18); o[1] = (char)(0x80 | (c >> 12 & 63)); o[2] = (char)(0x80 | (c >> 6 & 63)); o[3] = (char)(0x80 | (c & 63));
  return 4;
}

void media_tag_id3(struct media * m, int which, const unsigned char * b, size_t n)
{
  char out[1024 * 4];
  size_t o = 0, i;
  int enc, be = 1;
  if (n < 2) return;
  enc = b[0]; b++; n--;
  if (enc == 3 || enc > 3) { media_tag(m, which, (const char *)b, n); return; }
  if (enc == 0) {                               /* Latin-1 */
    for (i = 0; i < n && b[i] && o + 4 < sizeof out; i++) o += utf8(b[i], out + o);
  } else {                                      /* UTF-16, its BOM (1), or big-endian (2) */
    i = 0;
    if (enc == 1 && n >= 2) {
      if (b[0] == 0xFF && b[1] == 0xFE) { be = 0; i = 2; }
      else if (b[0] == 0xFE && b[1] == 0xFF) i = 2;
    }
    for (; i + 1 < n && o + 4 < sizeof out; i += 2) {
      unsigned int c = be ? (unsigned)b[i] << 8 | b[i + 1] : (unsigned)b[i + 1] << 8 | b[i];
      if (c == 0) break;
      if (c >= 0xD800 && c < 0xDC00 && i + 3 < n) {
        unsigned int d = be ? (unsigned)b[i + 2] << 8 | b[i + 3] : (unsigned)b[i + 3] << 8 | b[i + 2];
        if (d >= 0xDC00 && d < 0xE000) { c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00); i += 2; }
      }
      o += utf8(c, out + o);
    }
  }
  media_tag(m, which, out, o);
}

void media_tag_id3v2(struct media * m, const unsigned char * b, size_t n)
{
  int v;
  size_t size, at = 10;
  if (n < 10 || memcmp(b, "ID3", 3)) return;
  v = b[3];
  size = (size_t)(b[6] & 0x7F) << 21 | (size_t)(b[7] & 0x7F) << 14 | (size_t)(b[8] & 0x7F) << 7 | (b[9] & 0x7F);
  if (size + 10 < n) n = size + 10;
  if ((b[5] & 0x40) && v >= 3 && n > 14) {      /* (an extended header: past it) */
    size_t x = v == 4 ? ((size_t)(b[10] & 0x7F) << 21 | (size_t)(b[11] & 0x7F) << 14 | (size_t)(b[12] & 0x7F) << 7 | (b[13] & 0x7F))
                      : ((size_t)b[10] << 24 | (size_t)b[11] << 16 | (size_t)b[12] << 8 | b[13]) + 4;
    at += x;
  }
  while (at + (v == 2 ? 6 : 10) <= n) {
    const unsigned char * f = b + at;
    size_t fs, h = v == 2 ? 6 : 10;
    int which = -1;
    if (f[0] == 0) break;                       /* (the padding) */
    if (v == 2) fs = (size_t)f[3] << 16 | (size_t)f[4] << 8 | f[5];
    else if (v == 4) fs = (size_t)(f[4] & 0x7F) << 21 | (size_t)(f[5] & 0x7F) << 14 | (size_t)(f[6] & 0x7F) << 7 | (f[7] & 0x7F);
    else fs = (size_t)f[4] << 24 | (size_t)f[5] << 16 | (size_t)f[6] << 8 | f[7];
    if (fs > n - at - h) break;
    if (v == 2) {
      if (!memcmp(f, "TT2", 3)) which = TAG_TITLE;
      else if (!memcmp(f, "TP1", 3)) which = TAG_ARTIST;
      else if (!memcmp(f, "TAL", 3)) which = TAG_ALBUM;
    } else {
      if (!memcmp(f, "TIT2", 4)) which = TAG_TITLE;
      else if (!memcmp(f, "TPE1", 4)) which = TAG_ARTIST;
      else if (!memcmp(f, "TALB", 4)) which = TAG_ALBUM;
    }
    if (which >= 0) media_tag_id3(m, which, f + h, fs);
    at += h + fs;
  }
}

static unsigned int tag_le32(const unsigned char * p) { return (unsigned)p[0] | (unsigned)p[1] << 8 | (unsigned)p[2] << 16 | (unsigned)p[3] << 24; }

void media_tag_comments(struct media * m, const unsigned char * b, size_t n)
{
  size_t at, len;
  unsigned int count, i;
  if (n < 8) return;
  len = tag_le32(b);
  if (len > n - 8) return;
  at = 4 + len;
  count = tag_le32(b + at);
  at += 4;
  for (i = 0; i < count && at + 4 <= n; i++) {
    const char * c;
    len = tag_le32(b + at);
    at += 4;
    if (len > n - at) return;
    c = (const char *)b + at;
    if (len > 6 && !strncasecmp(c, "TITLE=", 6)) media_tag(m, TAG_TITLE, c + 6, len - 6);
    else if (len > 7 && !strncasecmp(c, "ARTIST=", 7)) media_tag(m, TAG_ARTIST, c + 7, len - 7);
    else if (len > 6 && !strncasecmp(c, "ALBUM=", 6)) media_tag(m, TAG_ALBUM, c + 6, len - 6);
    at += len;
  }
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
   (Main, 8-bit), H.264 in MP4 (MEDIA_PATENTED), HEVC where a driver does */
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
  /* (HEVC, Main and Main 10 (and the still pictures' profile), where a
     driver decodes it) */
  if (mp4 && (!strncmp(c, "hvc1.", 5) || !strncmp(c, "hev1.", 5)))
    return c[5] >= '1' && c[5] <= '3' && c[6] == '.' && vcodec_hevc();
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
  int i;
  if (m->fmt && m->fmt->close) m->fmt->close(m);
  m->fmt = NULL;
  m->st = NULL;
  for (i = 0; i < 3; i++) { free(m->tag[i]); m->tag[i] = NULL; }
}
