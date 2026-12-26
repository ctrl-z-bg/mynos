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
 * fontd: the font service (registered as "font", protocol font/1, module
 * Fontd on the OCaml side; doc/decisions/fontd.md). A program sends a
 * font's bytes (TrueType, OpenType with TrueType or CFF outlines, WOFF,
 * WOFF2); fontd keeps it as a face and answers what measuring text needs
 * (units per em, ascent, descent, line gap, the character map, the
 * advances, the kerning pairs), then draws glyphs at a size on request,
 * in batches. stb_truetype reads and draws; zlib inflates WOFF's tables,
 * Brotli's decoder WOFF2's stream (whose glyf/loca and hmtx transforms
 * are rebuilt here: a port of ariadne/woff2.ml). In C, a process of its
 * own: a web font is untrusted data, and stb_truetype is not hardened
 * against hostile fonts; a bad one stops fontd, not the browser.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "zlib.h"
#include <brotli/decode.h>
#define STB_TRUETYPE_IMPLEMENTATION
#define STBTT_STATIC
#include "stb_truetype.h"

#define SERVICE  "font"
#define PROTOCOL "font/1"
#define MAX_FACES 24
#define MAX_FONT (32 * 1024 * 1024)

/* ---- bytes ---- */

typedef struct { unsigned char * b; size_t len, cap; int err; } buf;

static void put(buf * o, const void * s, size_t n)
{
  if (o->err) return;
  if (o->len + n > o->cap) {
    size_t c = o->cap ? o->cap : 4096;
    unsigned char * nb;
    while (c < o->len + n) c *= 2;
    nb = realloc(o->b, c);
    if (!nb) { o->err = 1; return; }
    o->b = nb; o->cap = c;
  }
  memcpy(o->b + o->len, s, n);
  o->len += n;
}
static void put8(buf * o, int v) { unsigned char c = (unsigned char)v; put(o, &c, 1); }
static void put16(buf * o, int v) { put8(o, v >> 8); put8(o, v); }
static void put32(buf * o, unsigned long v) { put16(o, (int)((v >> 16) & 0xffff)); put16(o, (int)(v & 0xffff)); }

typedef struct { const unsigned char * d; size_t p, lim; int err; } cur;

static int need(cur * c, size_t n) { if (c->p + n > c->lim) { c->err = 1; return 0; } return 1; }
static int g8(cur * c) { if (!need(c, 1)) return 0; return c->d[c->p++]; }
static int g16(cur * c) { int a = g8(c); return (a << 8) | g8(c); }
static int s16(cur * c) { int v = g16(c); return v >= 0x8000 ? v - 0x10000 : v; }
static unsigned long g32(cur * c) { unsigned long a = (unsigned long)g16(c); return (a << 16) | (unsigned long)g16(c); }
static unsigned long base128(cur * c)
{
  unsigned long v = 0;
  int k;
  for (k = 0; k < 5; k++) {
    int b = g8(c);
    if (k == 0 && b == 0x80) { c->err = 1; return 0; }
    if (v & 0xFE000000UL) { c->err = 1; return 0; }
    v = (v << 7) | (unsigned long)(b & 0x7f);
    if (!(b & 0x80)) return v;
  }
  c->err = 1;
  return 0;
}
static int u255(cur * c)
{
  int b = g8(c);
  if (b == 253) return g16(c);
  if (b == 255) return g8(c) + 253;
  if (b == 254) return g8(c) + 506;
  return b;
}
static int rd16(const unsigned char * d, size_t o) { return (d[o] << 8) | d[o + 1]; }

/* an sfnt from its tables, in tag order, padded */
typedef struct { char tag[4]; unsigned char * data; size_t len; int own; } table;

static int tag_cmp(const void * a, const void * b) { return memcmp(((const table *)a)->tag, ((const table *)b)->tag, 4); }

static unsigned char * sfnt_of(unsigned long flavor, table * t, int n, size_t * out_len)
{
  buf o = { 0 };
  int i, sel = 0;
  size_t off;
  qsort(t, (size_t)n, sizeof *t, tag_cmp);
  while ((2 << sel) <= n) sel++;
  put32(&o, flavor); put16(&o, n); put16(&o, 16 << sel); put16(&o, sel); put16(&o, n * 16 - (16 << sel));
  off = 12 + 16 * (size_t)n;
  for (i = 0; i < n; i++) {
    unsigned long sum = 0;
    size_t k;
    for (k = 0; k < t[i].len; k += 4) {
      unsigned long w = 0;
      int j;
      for (j = 0; j < 4; j++) w = (w << 8) | (k + j < t[i].len ? t[i].data[k + j] : 0);
      sum = (sum + w) & 0xffffffffUL;
    }
    put(&o, t[i].tag, 4); put32(&o, sum); put32(&o, off); put32(&o, t[i].len);
    off += (t[i].len + 3) & ~(size_t)3;
  }
  for (i = 0; i < n; i++) {
    static const unsigned char zero[4] = { 0, 0, 0, 0 };
    put(&o, t[i].data, t[i].len);
    put(&o, zero, ((t[i].len + 3) & ~(size_t)3) - t[i].len);
  }
  if (o.err) { free(o.b); return NULL; }
  *out_len = o.len;
  return o.b;
}

/* ---- WOFF 1.0: its tables inflated ---- */

static unsigned char * from_woff(const unsigned char * d, size_t n, size_t * out_len, const char ** err)
{
  cur c = { d, 0, n, 0 };
  unsigned long flavor;
  int num, i;
  table * t;
  unsigned char * r;
  c.p = 4; flavor = g32(&c); g32(&c); num = g16(&c);
  if (c.err || num <= 0 || num > 200 || 44 + 20 * (size_t)num > n) { *err = "woff: a bad header"; return NULL; }
  t = calloc((size_t)num, sizeof *t);
  if (!t) { *err = "fontd: out of memory"; return NULL; }
  for (i = 0; i < num; i++) {
    cur e = { d, 44 + 20 * (size_t)i, n, 0 };
    unsigned long off, comp, orig;
    memcpy(t[i].tag, d + e.p, 4); e.p += 4;
    off = g32(&e); comp = g32(&e); orig = g32(&e);
    if (e.err || off + comp > n || orig > MAX_FONT) { *err = "woff: a table past the file"; goto fail; }
    if (comp < orig) {
      uLongf len = orig;
      t[i].data = malloc(orig ? orig : 1);
      if (!t[i].data) { *err = "fontd: out of memory"; goto fail; }
      t[i].own = 1;
      if (uncompress(t[i].data, &len, d + off, comp) != Z_OK || len != orig) { *err = "woff: a table does not inflate"; goto fail; }
      t[i].len = orig;
    } else { t[i].data = (unsigned char *)(d + off); t[i].len = comp; }
  }
  r = sfnt_of(flavor, t, num, out_len);
  if (!r) *err = "fontd: out of memory";
  for (i = 0; i < num; i++) if (t[i].own) free(t[i].data);
  free(t);
  return r;
fail:
  for (i = 0; i < num; i++) if (t[i].own) free(t[i].data);
  free(t);
  return NULL;
}

/* ---- WOFF 2.0 (ariadne/woff2.ml's algorithm) ---- */

static const char * known_tags[63] = {
  "cmap", "head", "hhea", "hmtx", "maxp", "name", "OS/2", "post", "cvt ", "fpgm", "glyf", "loca", "prep", "CFF ",
  "VORG", "EBDT", "EBLC", "gasp", "hdmx", "kern", "LTSH", "PCLT", "VDMX", "vhea", "vmtx", "BASE", "GDEF", "GPOS",
  "GSUB", "EBSC", "JSTF", "MATH", "CBDT", "CBLC", "COLR", "CPAL", "SVG ", "sbix", "acnt", "avar", "bdat", "bloc",
  "bsln", "cvar", "fdsc", "feat", "fmtx", "fvar", "gvar", "hsty", "just", "lcar", "mort", "morx", "opbd", "prop",
  "trak", "Zapf", "Silf", "Glat", "Gloc", "Feat", "Sill" };

static int with_sign(int f, int v) { return (f & 1) ? v : -v; }

/* a point's delta from its flag and the glyph stream */
static void triplet(int flag, cur * c, int * dx, int * dy)
{
  int f = flag & 0x7f;
  if (f < 10) { *dx = 0; *dy = with_sign(f, ((f & 14) << 7) + g8(c)); }
  else if (f < 20) { *dx = with_sign(f, (((f - 10) & 14) << 7) + g8(c)); *dy = 0; }
  else if (f < 84) {
    int b0 = f - 20, b1 = g8(c);
    *dx = with_sign(f, 1 + (b0 & 0x30) + (b1 >> 4));
    *dy = with_sign(f >> 1, 1 + ((b0 & 0x0c) << 2) + (b1 & 0x0f));
  } else if (f < 120) {
    int b0 = f - 84, a = g8(c), b = g8(c);
    *dx = with_sign(f, 1 + ((b0 / 12) << 8) + a);
    *dy = with_sign(f >> 1, 1 + (((b0 % 12) >> 2) << 8) + b);
  } else if (f < 124) {
    int a = g8(c), b2 = g8(c), e = g8(c);
    *dx = with_sign(f, (a << 4) + (b2 >> 4));
    *dy = with_sign(f >> 1, ((b2 & 0x0f) << 8) + e);
  } else {
    int a = g8(c), b = g8(c), e = g8(c), g = g8(c);
    *dx = with_sign(f, (a << 8) + b);
    *dy = with_sign(f >> 1, (e << 8) + g);
  }
}

/* the transformed glyf: glyf and loca rebuilt; offsets kept for hmtx */
static int rebuild_glyf(const unsigned char * d, size_t n, buf * glyf, buf * loca, int * num_glyphs_out,
                        unsigned long ** offsets_out, const char ** err)
{
  cur c = { d, 0, n, 0 };
  int options, num_glyphs, index_format, i, g;
  unsigned long sizes[7];
  cur s[7];
  size_t start, bitmap_len;
  const unsigned char * bitmap;
  unsigned long * offs;
  int * xs = NULL, * ys = NULL, * ends = NULL;
  unsigned char * on = NULL;
  g16(&c); options = g16(&c); num_glyphs = g16(&c); index_format = g16(&c);
  for (i = 0; i < 7; i++) sizes[i] = g32(&c);
  if (c.err) { *err = "woff2: a bad glyf header"; return -1; }
  start = c.p;
  for (i = 0; i < 7; i++) {
    if (sizes[i] > n || start + sizes[i] > n) { *err = "woff2: a glyf stream past the table"; return -1; }
    s[i].d = d; s[i].p = start; s[i].lim = start + sizes[i]; s[i].err = 0;
    start += sizes[i];
  }
  (void)options;
  /* nContour 0, nPoints 1, flag 2, glyph 3, composite 4, bbox 5, instruction 6 */
  bitmap_len = 4 * (((size_t)num_glyphs + 31) / 32);
  if (!need(&s[5], bitmap_len)) { *err = "woff2: no bounding box bitmap"; return -1; }
  bitmap = d + s[5].p; s[5].p += bitmap_len;
  offs = calloc((size_t)num_glyphs + 1, sizeof *offs);
  if (!offs) { *err = "fontd: out of memory"; return -1; }
  for (g = 0; g < num_glyphs; g++) {
    int nc = s16(&s[0]);
    int has_bbox = (bitmap[g >> 3] & (0x80 >> (g & 7))) != 0;
    offs[g] = (unsigned long)glyf->len;
    if (s[0].err) { *err = "woff2: contours past their stream"; goto fail; }
    if (nc == 0) {
      if (has_bbox) { *err = "woff2: an empty glyph with a bounding box"; goto fail; }
    } else if (nc > 0) {
      int np = 0, k, x = 0, y = 0, ilen, xmin, ymin, xmax, ymax, px = 0, py = 0;
      ends = malloc(sizeof(int) * (size_t)nc);
      if (!ends) { *err = "fontd: out of memory"; goto fail; }
      for (k = 0; k < nc; k++) { np += u255(&s[1]); ends[k] = np - 1; }
      if (s[1].err || np > 65535) { *err = "woff2: points past their stream"; goto fail; }
      xs = malloc(sizeof(int) * (size_t)(np + 1)); ys = malloc(sizeof(int) * (size_t)(np + 1)); on = malloc((size_t)np + 1);
      if (!xs || !ys || !on) { *err = "fontd: out of memory"; goto fail; }
      for (k = 0; k < np; k++) {
        int f = g8(&s[2]), dx, dy;
        triplet(f, &s[3], &dx, &dy);
        x += dx; y += dy; xs[k] = x; ys[k] = y; on[k] = !(f & 0x80);
      }
      ilen = u255(&s[3]);
      if (s[2].err || s[3].err || !need(&s[6], (size_t)ilen)) { *err = "woff2: a glyph past its streams"; goto fail; }
      if (has_bbox) { xmin = s16(&s[5]); ymin = s16(&s[5]); xmax = s16(&s[5]); ymax = s16(&s[5]); }
      else if (np == 0) { xmin = ymin = xmax = ymax = 0; }
      else {
        xmin = xmax = xs[0]; ymin = ymax = ys[0];
        for (k = 1; k < np; k++) {
          if (xs[k] < xmin) xmin = xs[k];
          if (xs[k] > xmax) xmax = xs[k];
          if (ys[k] < ymin) ymin = ys[k];
          if (ys[k] > ymax) ymax = ys[k];
        }
      }
      put16(glyf, nc); put16(glyf, xmin); put16(glyf, ymin); put16(glyf, xmax); put16(glyf, ymax);
      for (k = 0; k < nc; k++) put16(glyf, ends[k]);
      put16(glyf, ilen); put(glyf, d + s[6].p, (size_t)ilen); s[6].p += (size_t)ilen;
      /* flags, then x and y: short forms where they fit */
      for (k = 0; k < np; k++) {
        int dx = xs[k] - (k ? xs[k - 1] : 0), dy = ys[k] - (k ? ys[k - 1] : 0), f = on[k] ? 1 : 0;
        if (dx == 0) f |= 0x10; else if (abs(dx) < 256) f |= 0x02 | (dx > 0 ? 0x10 : 0);
        if (dy == 0) f |= 0x20; else if (abs(dy) < 256) f |= 0x04 | (dy > 0 ? 0x20 : 0);
        put8(glyf, f);
      }
      for (k = 0; k < np; k++) {
        int dx = xs[k] - px;
        px = xs[k];
        if (dx) { if (abs(dx) < 256) put8(glyf, abs(dx)); else put16(glyf, dx); }
      }
      for (k = 0; k < np; k++) {
        int dy = ys[k] - py;
        py = ys[k];
        if (dy) { if (abs(dy) < 256) put8(glyf, abs(dy)); else put16(glyf, dy); }
      }
      free(ends); free(xs); free(ys); free(on); ends = xs = ys = NULL; on = NULL;
    } else {
      /* a composite: its components as they are, its instructions if asked */
      int more = 1, instr = 0, a, b, cc, dd;
      size_t from;
      if (!has_bbox) { *err = "woff2: a composite without its bounding box"; goto fail; }
      a = s16(&s[5]); b = s16(&s[5]); cc = s16(&s[5]); dd = s16(&s[5]);
      put16(glyf, -1); put16(glyf, a); put16(glyf, b); put16(glyf, cc); put16(glyf, dd);
      from = s[4].p;
      while (more) {
        int f = g16(&s[4]);
        size_t argsize = (f & 1) ? 4 : 2, tsize = (f & 8) ? 2 : (f & 0x40) ? 4 : (f & 0x80) ? 8 : 0;
        g16(&s[4]);
        if (!need(&s[4], argsize + tsize)) break;
        s[4].p += argsize + tsize;
        if (f & 0x100) instr = 1;
        more = (f & 0x20) != 0;
      }
      if (s[4].err) { *err = "woff2: a composite past its stream"; goto fail; }
      put(glyf, d + from, s[4].p - from);
      if (instr) {
        int ilen = u255(&s[3]);
        if (s[3].err || !need(&s[6], (size_t)ilen)) { *err = "woff2: instructions past their stream"; goto fail; }
        put16(glyf, ilen); put(glyf, d + s[6].p, (size_t)ilen); s[6].p += (size_t)ilen;
      }
    }
    while (glyf->len & 3) put8(glyf, 0);
    if (glyf->err) { *err = "fontd: out of memory"; goto fail; }
  }
  offs[num_glyphs] = (unsigned long)glyf->len;
  for (g = 0; g <= num_glyphs; g++) {
    if (index_format == 0) put16(loca, (int)(offs[g] / 2)); else put32(loca, offs[g]);
  }
  *num_glyphs_out = num_glyphs;
  *offsets_out = offs;
  return 0;
fail:
  free(ends); free(xs); free(ys); free(on); free(offs);
  return -1;
}

static unsigned char * from_woff2(const unsigned char * d, size_t n, size_t * out_len, const char ** err)
{
  cur c = { d, 4, n, 0 };
  unsigned long flavor, total_compressed;
  int num, i;
  struct { char tag[4]; int tr; unsigned long orig, len; size_t at; } dir[256];
  unsigned char * stream = NULL;
  size_t stream_len = 0;
  table t[256];
  int nt = 0;
  buf glyf = { 0 }, loca = { 0 }, hmtx = { 0 };
  unsigned long * offs = NULL;
  int num_glyphs = 0, have_glyf = 0;
  unsigned char * r = NULL;
  flavor = g32(&c);
  if (flavor == 0x74746366UL) { *err = "woff2: a font collection"; return NULL; }
  g32(&c); num = g16(&c); g16(&c); g32(&c);
  total_compressed = g32(&c);
  c.p = 48;
  if (c.err || num <= 0 || num > 256) { *err = "woff2: a bad header"; return NULL; }
  for (i = 0; i < num; i++) {
    int flags = g8(&c), version = flags >> 6;
    if ((flags & 0x3f) == 63) { if (!need(&c, 4)) break; memcpy(dir[i].tag, d + c.p, 4); c.p += 4; }
    else memcpy(dir[i].tag, known_tags[flags & 0x3f], 4);
    dir[i].orig = base128(&c);
    if (!memcmp(dir[i].tag, "glyf", 4) || !memcmp(dir[i].tag, "loca", 4)) dir[i].tr = version == 0;
    else dir[i].tr = version != 0;
    dir[i].len = dir[i].tr ? base128(&c) : dir[i].orig;
  }
  if (c.err || c.p + total_compressed > n) { *err = "woff2: a bad table directory"; return NULL; }
  /* the tables' stream */
  {
    BrotliDecoderState * st = BrotliDecoderCreateInstance(NULL, NULL, NULL);
    size_t cap = 0, avail_in = total_compressed;
    const uint8_t * next_in = d + c.p;
    BrotliDecoderResult res;
    if (!st) { *err = "fontd: out of memory"; return NULL; }
    for (i = 0; i < num; i++) cap += dir[i].len;
    if (cap > MAX_FONT) { BrotliDecoderDestroyInstance(st); *err = "woff2: too large"; return NULL; }
    stream = malloc(cap + 1);
    if (!stream) { BrotliDecoderDestroyInstance(st); *err = "fontd: out of memory"; return NULL; }
    {
      size_t avail_out = cap;
      uint8_t * next_out = stream;
      res = BrotliDecoderDecompressStream(st, &avail_in, &next_in, &avail_out, &next_out, NULL);
      stream_len = cap - avail_out;
    }
    BrotliDecoderDestroyInstance(st);
    if (res != BROTLI_DECODER_RESULT_SUCCESS) { free(stream); *err = "woff2: the tables' stream does not decode"; return NULL; }
  }
  {
    size_t at = 0;
    for (i = 0; i < num; i++) {
      if (at + dir[i].len > stream_len) { free(stream); *err = "woff2: a table past the stream"; return NULL; }
      dir[i].at = at; at += dir[i].len;
    }
  }
  /* glyf and loca, rebuilt */
  for (i = 0; i < num; i++)
    if (!memcmp(dir[i].tag, "glyf", 4) && dir[i].tr) {
      if (rebuild_glyf(stream + dir[i].at, dir[i].len, &glyf, &loca, &num_glyphs, &offs, err) < 0) goto done;
      have_glyf = 1;
    }
  for (i = 0; i < num; i++) {
    memcpy(t[nt].tag, dir[i].tag, 4); t[nt].own = 0;
    if (!memcmp(dir[i].tag, "glyf", 4) && dir[i].tr) { t[nt].data = glyf.b; t[nt].len = glyf.len; }
    else if (!memcmp(dir[i].tag, "loca", 4) && dir[i].tr) { t[nt].data = loca.b; t[nt].len = loca.len; }
    else if (!memcmp(dir[i].tag, "hmtx", 4) && dir[i].tr) {
      /* advances, and the left side bearings given or the glyphs' xMin */
      int nh = -1, ng = -1, k;
      cur h = { stream + dir[i].at, 0, dir[i].len, 0 };
      int flags;
      for (k = 0; k < num; k++) {
        if (!memcmp(dir[k].tag, "hhea", 4) && dir[k].len >= 36) nh = rd16(stream + dir[k].at, 34);
        if (!memcmp(dir[k].tag, "maxp", 4) && dir[k].len >= 6) ng = rd16(stream + dir[k].at, 4);
      }
      if (nh < 0 || ng < 0 || nh > ng || !have_glyf) { *err = "woff2: hmtx's transform without hhea, maxp or glyf"; goto done; }
      flags = g8(&h);
      {
        int * adv = malloc(sizeof(int) * (size_t)(nh + 1));
        if (!adv) { *err = "fontd: out of memory"; goto done; }
        for (k = 0; k < nh; k++) adv[k] = g16(&h);
        for (k = 0; k < ng; k++) {
          int lsb;
          if ((k < nh && !(flags & 1)) || (k >= nh && !(flags & 2))) lsb = s16(&h);
          else lsb = (k < num_glyphs && offs[k + 1] > offs[k]) ? (short)rd16(glyf.b, offs[k] + 2) : 0;
          if (k < nh) put16(&hmtx, adv[k]);
          put16(&hmtx, lsb);
        }
        free(adv);
      }
      if (h.err) { *err = "woff2: hmtx's transform past its table"; goto done; }
      t[nt].data = hmtx.b; t[nt].len = hmtx.len;
    }
    else if (dir[i].tr) { *err = "woff2: an unknown transform"; goto done; }
    else { t[nt].data = stream + dir[i].at; t[nt].len = dir[i].len; }
    nt++;
  }
  if (glyf.err || loca.err || hmtx.err) { *err = "fontd: out of memory"; goto done; }
  r = sfnt_of(flavor, t, nt, out_len);
  if (!r) *err = "fontd: out of memory";
done:
  free(stream); free(glyf.b); free(loca.b); free(hmtx.b); free(offs);
  return r;
}

/* ---- an sfnt's structure checked before stb_truetype reads it (it is
   not hardened: a table past the file is read past it) ---- */

static size_t table_len(const unsigned char * d, size_t len, const char * tag, size_t * off)
{
  int n = rd16(d, 4), i;
  for (i = 0; i < n; i++) {
    size_t r = 12 + 16 * (size_t)i;
    if (!memcmp(d + r, tag, 4)) {
      size_t o = ((size_t)rd16(d, r + 8) << 16) | (size_t)rd16(d, r + 10);
      size_t l = ((size_t)rd16(d, r + 12) << 16) | (size_t)rd16(d, r + 14);
      if (o > len || l > len - o) return 0;
      *off = o;
      return l;
    }
  }
  return 0;
}

static const char * sfnt_check(const unsigned char * d, size_t len)
{
  int n, i, glyphs, hmetrics, long_loca;
  size_t off, head, hhea, maxp, hmtx, loca, glyf, cff, cmap;
  size_t lhead, lhhea, lmaxp, lhmtx, lloca;
  if (len < 12) return "fontd: not a font";
  n = rd16(d, 4);
  if (n == 0 || 12 + 16 * (size_t)n > len) return "fontd: not a font (its table directory)";
  for (i = 0; i < n; i++) {
    size_t r = 12 + 16 * (size_t)i;
    size_t o = ((size_t)rd16(d, r + 8) << 16) | (size_t)rd16(d, r + 10);
    size_t l = ((size_t)rd16(d, r + 12) << 16) | (size_t)rd16(d, r + 14);
    if (o > len || l > len - o) return "fontd: a table past the font";
  }
  if ((lhead = table_len(d, len, "head", &head)) < 54 || (lhhea = table_len(d, len, "hhea", &hhea)) < 36
      || (lmaxp = table_len(d, len, "maxp", &maxp)) < 6 || (lhmtx = table_len(d, len, "hmtx", &hmtx)) < 4
      || table_len(d, len, "cmap", &cmap) < 4)
    return "fontd: a table missing or too short (head, hhea, maxp, hmtx, cmap)";
  glyphs = rd16(d, maxp + 4);
  hmetrics = rd16(d, hhea + 34);
  long_loca = rd16(d, head + 50);
  if (glyphs == 0 || hmetrics == 0 || hmetrics > glyphs) return "fontd: bad glyph counts";
  if (lhmtx < 4 * (size_t)hmetrics + 2 * (size_t)(glyphs - hmetrics)) return "fontd: hmtx too short";
  lloca = table_len(d, len, "loca", &loca);
  if (table_len(d, len, "glyf", &glyf) > 0) {
    size_t i_, last = 0, glen = table_len(d, len, "glyf", &glyf);
    if (lloca < (size_t)(glyphs + 1) * (long_loca ? 4 : 2)) return "fontd: loca too short";
    /* every glyph inside glyf */
    for (i_ = 0; i_ <= (size_t)glyphs; i_++) {
      size_t v = long_loca ? (((size_t)rd16(d, loca + 4 * i_) << 16) | (size_t)rd16(d, loca + 4 * i_ + 2))
                           : 2 * (size_t)rd16(d, loca + 2 * i_);
      if (v > glen || v < last) return "fontd: a glyph past glyf";
      last = v;
    }
  } else if (table_len(d, len, "CFF ", &cff) == 0) return "fontd: neither glyf nor CFF outlines";
  (void)off; (void)lhead; (void)lhhea; (void)lmaxp;
  return NULL;
}

/* ---- faces ---- */

typedef struct {
  int used;
  unsigned long id;          /* a hash of the font's bytes */
  unsigned char * data;      /* the sfnt */
  size_t len;
  stbtt_fontinfo info;
  unsigned long last;        /* when last asked for */
} face;

static face faces[MAX_FACES];
static unsigned long tick;

static unsigned long hash(const unsigned char * d, size_t n)
{
  unsigned long h = 2166136261UL;
  size_t i;
  for (i = 0; i < n; i++) h = ((h ^ d[i]) * 16777619UL) & 0xffffffffUL;
  return (h & 0x3fffffffUL) | 1;       /* (30 bits: an OCaml int on the i386; with 31 half the fonts
                                          were refused there, "int out of range") */
}

static face * find(unsigned long id)
{
  int i;
  for (i = 0; i < MAX_FACES; i++) if (faces[i].used && faces[i].id == id) { faces[i].last = ++tick; return &faces[i]; }
  return NULL;
}

/* ---- the character map: runs of code points to glyphs (start, count,
   first glyph), from the subtable stb_truetype chose ---- */

typedef struct { unsigned long start, count, glyph; } run;
typedef struct { run * r; int n, cap; } runs;

static void add_map(runs * rs, unsigned long cp, unsigned long g)
{
  if (g == 0) return;
  if (rs->n > 0) {
    run * l = &rs->r[rs->n - 1];
    if (l->start + l->count == cp && l->glyph + l->count == g) { l->count++; return; }
  }
  if (rs->n == rs->cap) {
    int c = rs->cap ? rs->cap * 2 : 256;
    run * nr = realloc(rs->r, sizeof(run) * (size_t)c);
    if (!nr) return;
    rs->r = nr; rs->cap = c;
  }
  rs->r[rs->n].start = cp; rs->r[rs->n].count = 1; rs->r[rs->n].glyph = g;
  rs->n++;
}

static void cmap_runs(face * f, runs * rs)
{
  const unsigned char * d = f->data;
  size_t m = (size_t)f->info.index_map, len = f->len;
  int format;
  if (m == 0 || m + 4 > len) return;
  format = rd16(d, m);
  if (format == 4 && m + 14 <= len) {
    int segx2 = rd16(d, m + 6), seg;
    size_t ends = m + 14, starts = ends + (size_t)segx2 + 2, deltas = starts + (size_t)segx2, ranges = deltas + (size_t)segx2;
    if (ranges + (size_t)segx2 > len) return;
    for (seg = 0; seg < segx2 / 2; seg++) {
      unsigned long e = (unsigned long)rd16(d, ends + 2 * (size_t)seg), s = (unsigned long)rd16(d, starts + 2 * (size_t)seg), cp;
      int delta = rd16(d, deltas + 2 * (size_t)seg), ro = rd16(d, ranges + 2 * (size_t)seg);
      if (s > e) continue;
      for (cp = s; cp <= e && cp != 0xffff; cp++) {
        unsigned long g;
        if (ro == 0) g = (cp + (unsigned long)delta) & 0xffff;
        else {
          size_t at = ranges + 2 * (size_t)seg + (size_t)ro + 2 * (cp - s);
          if (at + 2 > len) break;
          g = (unsigned long)rd16(d, at);
          if (g) g = (g + (unsigned long)delta) & 0xffff;
        }
        if (g < (unsigned long)f->info.numGlyphs) add_map(rs, cp, g);
      }
    }
  } else if (format == 12 && m + 16 <= len) {
    cur c = { d, m + 12, len, 0 };
    unsigned long ng = g32(&c), k;
    for (k = 0; k < ng && !c.err; k++) {
      unsigned long s = g32(&c), e = g32(&c), g = g32(&c);
      if (c.err || e < s || e - s > 0x10ffff || g + (e - s) >= (unsigned long)f->info.numGlyphs) continue;
      if (rs->n == rs->cap) {
        int cap = rs->cap ? rs->cap * 2 : 256;
        run * nr = realloc(rs->r, sizeof(run) * (size_t)cap);
        if (!nr) return;
        rs->r = nr; rs->cap = cap;
      }
      if (g == 0) { if (e == s) continue; s++; g = 1; }
      rs->r[rs->n].start = s; rs->r[rs->n].count = e - s + 1; rs->r[rs->n].glyph = g;
      rs->n++;
    }
  } else {
    /* another format: asked of stb_truetype, the Basic Multilingual Plane */
    unsigned long cp;
    for (cp = 0; cp < 0x10000; cp++) add_map(rs, cp, (unsigned long)stbtt_FindGlyphIndex(&f->info, (int)cp));
  }
}

/* ---- the service ---- */

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "fontd: out of memory");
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

static const wire_request_doc requests[] = {
  { 1, "load", "data:S",
    "(face:I,((upem:I,ascent:I,descent:I),(line_gap:I,glyphs:I)),(cmap:S,advances:S,kerning:S))",
    "A font (TrueType, OpenType, WOFF, WOFF2) kept as a face: its sizes in font units; its character map "
    "as runs (start, count, first glyph: 3 x 4 bytes each), its glyphs' advances (2 bytes each), its "
    "kerning pairs (left, right, adjustment: 2 bytes each), big-endian." },
  { 1, "glyphs", "(face:I,size:I,ids:S)", "bitmaps:S",
    "Glyphs (2 bytes each) drawn at size pixels to the em: for each, left, top (from the baseline up), "
    "width, height (2 bytes each, signed) and width x height bytes, 0 full ink, 255 none." },
  { 1, "unload", "face:I", "U", "A face no longer needed." },
  { 1, "ligatures", "face:I", "ligatures:S",
    "A face's ligatures (OpenType GSUB's ligature substitutions, for liga, clig and rlig), 2 bytes ea"
    "ch, big-endian: the lookup's rank, the first glyph, the component count, the other components, the ligature; the lookups in their order." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "Fonts (fontd, in C, with stb_truetype, zlib and Brotli's decoder): TrueType, OpenType, WOFF and "
    "WOFF2 kept as faces, their metrics given, their glyphs drawn, for Ariadne and any program.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

static void load(int ch, wire_reader * r)
{
  unsigned int n;
  const unsigned char * d = (const unsigned char *)wire_get_string(r, &n);
  const char * err = NULL;
  unsigned char * sfnt;
  size_t len = 0;
  unsigned long id;
  face * f;
  int i, upem, ascent, descent, gap;
  buf cmap = { 0 }, adv = { 0 }, kern = { 0 };
  runs rs = { 0 };
  wire_writer w;
  if (!wire_at_end(r) || r->error) { reply_error(ch, "malformed request"); return; }
  if (n < 12 || n > MAX_FONT) { reply_error(ch, "fontd: not a font"); return; }
  id = hash(d, n);
  f = find(id);
  if (!f) {
    if (!memcmp(d, "wOFF", 4)) sfnt = from_woff(d, n, &len, &err);
    else if (!memcmp(d, "wOF2", 4)) sfnt = from_woff2(d, n, &len, &err);
    else {
      sfnt = malloc(n);
      if (sfnt) { memcpy(sfnt, d, n); len = n; } else err = "fontd: out of memory";
    }
    if (!sfnt) { reply_error(ch, err ? err : "fontd: not a font"); return; }
    if ((err = sfnt_check(sfnt, len))) { free(sfnt); reply_error(ch, err); return; }
    /* a free slot, else the least used one */
    f = &faces[0];
    for (i = 0; i < MAX_FACES; i++) {
      if (!faces[i].used) { f = &faces[i]; break; }
      if (faces[i].last < f->last) f = &faces[i];
    }
    if (f->used) free(f->data);
    memset(f, 0, sizeof *f);
    f->data = sfnt; f->len = len; f->id = id; f->last = ++tick;
    if (stbtt_GetNumberOfFonts(sfnt) > 1 || !stbtt_InitFont(&f->info, sfnt, stbtt_GetFontOffsetForIndex(sfnt, 0))
        || f->info.head == 0 || f->info.hhea == 0 || f->info.hmtx == 0 || f->info.numGlyphs <= 0) {
      free(sfnt); memset(f, 0, sizeof *f);
      reply_error(ch, "fontd: not a font this reader knows");
      return;
    }
    f->used = 1;
  }
  upem = rd16(f->data, (size_t)f->info.head + 18);
  if (upem <= 0) upem = 1000;
  stbtt_GetFontVMetrics(&f->info, &ascent, &descent, &gap);
  cmap_runs(f, &rs);
  for (i = 0; i < rs.n; i++) { put32(&cmap, rs.r[i].start); put32(&cmap, rs.r[i].count); put32(&cmap, rs.r[i].glyph); }
  free(rs.r);
  for (i = 0; i < f->info.numGlyphs; i++) { int a, lsb; stbtt_GetGlyphHMetrics(&f->info, i, &a, &lsb); put16(&adv, a); }
  {
    int k = stbtt_GetKerningTableLength(&f->info);
    if (k > 0) {
      stbtt_kerningentry * e = malloc(sizeof *e * (size_t)k);
      if (e) {
        k = stbtt_GetKerningTable(&f->info, e, k);
        for (i = 0; i < k; i++) { put16(&kern, e[i].glyph1); put16(&kern, e[i].glyph2); put16(&kern, e[i].advance); }
        free(e);
      }
    }
  }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, (long long)f->id);
  wire_put_int(&w, upem); wire_put_int(&w, ascent); wire_put_int(&w, descent); wire_put_int(&w, gap);
  wire_put_int(&w, f->info.numGlyphs);
  wire_put_string(&w, cmap.b ? (const char *)cmap.b : "", (unsigned int)cmap.len);
  wire_put_string(&w, adv.b ? (const char *)adv.b : "", (unsigned int)adv.len);
  wire_put_string(&w, kern.b ? (const char *)kern.b : "", (unsigned int)kern.len);
  free(cmap.b); free(adv.b); free(kern.b);
  if (cmap.err || adv.err || kern.err) { wire_writer_free(&w); reply_error(ch, "fontd: out of memory"); return; }
  send_reply(ch, &w);
}

static void glyphs(int ch, wire_reader * r)
{
  long long id = wire_get_int(r), size = wire_get_int(r);
  unsigned int n, k;
  const unsigned char * ids = (const unsigned char *)wire_get_string(r, &n);
  face * f;
  buf o = { 0 };
  float scale;
  wire_writer w;
  if (!wire_at_end(r) || r->error) { reply_error(ch, "malformed request"); return; }
  if (!(f = find((unsigned long)id))) { reply_error(ch, "fontd: no such face"); return; }
  if (size < 1 || size > 1000) { reply_error(ch, "fontd: a size of 1 to 1000 pixels"); return; }
  scale = stbtt_ScaleForMappingEmToPixels(&f->info, (float)size);
  for (k = 0; k + 1 < n; k += 2) {
    int g = rd16(ids, k), bw = 0, bh = 0, xo = 0, yo = 0, i;
    unsigned char * bm = NULL;
    if (g < f->info.numGlyphs) bm = stbtt_GetGlyphBitmap(&f->info, scale, scale, g, &bw, &bh, &xo, &yo);
    if (!bm || bw <= 0 || bh <= 0 || bw > 4096 || bh > 4096) { bw = bh = xo = yo = 0; }
    put16(&o, xo); put16(&o, -yo); put16(&o, bw); put16(&o, bh);
    /* coverage turned round: 0 full ink, 255 none (Gfx.draw_mask's) */
    for (i = 0; i < bw * bh; i++) put8(&o, 255 - bm[i]);
    if (bm) stbtt_FreeBitmap(bm, NULL);
  }
  if (o.err) { free(o.b); reply_error(ch, "fontd: out of memory"); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, o.b ? (const char *)o.b : "", (unsigned int)o.len);
  free(o.b);
  send_reply(ch, &w);
}

/* ---- GSUB's ligatures (OpenType's ligature substitution, lookup type
   4, and type 7 extensions of it), for the features CSS's
   font-variant-ligatures normal asks for: liga, clig, rlig. Out: entries
   of 2-byte numbers, the lookup's rank, the first glyph, the component
   count, the other components, the ligature; the lookups in their order.
   A font's icons are such ligatures (Material Symbols: "expand_more" one
   glyph). Every offset checked: a web font is anyone's ---- */

#define MAX_LIGATURES 50000
typedef struct { const unsigned char * d; size_t base, len; int bad; } gs;

static int gs16(gs * g, size_t o)
{
  if (o + 2 > g->len) { g->bad = 1; return 0; }
  return rd16(g->d, g->base + o);
}

static unsigned long gs32(gs * g, size_t o) { return ((unsigned long)gs16(g, o) << 16) | (unsigned long)gs16(g, o + 2); }

/* the glyphs a coverage table lists, by coverage index: call f for each */
static void coverage_each(gs * g, size_t o, void (*f)(gs *, int, int, void *), void * arg)
{
  int fmt = gs16(g, o), n = gs16(g, o + 2), i, k;
  if (fmt == 1) for (i = 0; i < n && !g->bad; i++) f(g, gs16(g, o + 4 + 2 * (size_t)i), i, arg);
  else if (fmt == 2)
    for (i = 0; i < n && !g->bad; i++) {
      size_t r = o + 4 + 6 * (size_t)i;
      int a = gs16(g, r), b = gs16(g, r + 2), ci = gs16(g, r + 4);
      for (k = a; k <= b && k - a < 65536 && !g->bad; k++) f(g, k, ci + k - a, arg);
    }
}

struct ligsub { size_t sub; int rank, count; buf * o; };

static void lig_set(gs * g, int first, int ci, void * arg)
{
  struct ligsub * l = arg;
  size_t set;
  int n, i, k;
  if (ci < 0 || ci >= gs16(g, l->sub + 4)) return;
  set = l->sub + (size_t)gs16(g, l->sub + 6 + 2 * (size_t)ci);
  n = gs16(g, set);
  for (i = 0; i < n && !g->bad && l->count < MAX_LIGATURES; i++) {
    size_t lig = set + (size_t)gs16(g, set + 2 + 2 * (size_t)i);
    int glyph = gs16(g, lig), comps = gs16(g, lig + 2);
    if (comps < 1 || comps > 64 || g->bad) continue;
    put16(l->o, l->rank); put16(l->o, first); put16(l->o, comps);
    for (k = 1; k < comps; k++) put16(l->o, gs16(g, lig + 4 + 2 * (size_t)(k - 1)));
    put16(l->o, glyph);
    l->count++;
  }
}

static void gsub_ligatures(face * f, buf * o)
{
  size_t off, len = table_len(f->data, f->len, "GSUB", &off);
  gs g = { f->data, off, len, 0 };
  int nfeat, nlook, i, k, rank = 0, count = 0;
  size_t features, lookups;
  unsigned char want[8192];
  if (len < 10) return;
  features = (size_t)gs16(&g, 6);
  lookups = (size_t)gs16(&g, 8);
  memset(want, 0, sizeof want);
  /* (the lookups of liga, clig, rlig, whatever the script) */
  nfeat = gs16(&g, features);
  for (i = 0; i < nfeat && !g.bad; i++) {
    size_t rec = features + 2 + 6 * (size_t)i, feat;
    const unsigned char * tag;
    if (g.bad || rec + 6 > len) break;
    tag = g.d + g.base + rec;
    if (memcmp(tag, "liga", 4) && memcmp(tag, "clig", 4) && memcmp(tag, "rlig", 4)) continue;
    feat = features + (size_t)gs16(&g, rec + 4);
    for (k = 0; k < gs16(&g, feat + 2) && !g.bad; k++) {
      int li = gs16(&g, feat + 4 + 2 * (size_t)k);
      if (li < 65536) want[li >> 3] |= (unsigned char)(1 << (li & 7));
    }
  }
  nlook = gs16(&g, lookups);
  for (i = 0; i < nlook && !g.bad && count < MAX_LIGATURES; i++) {
    size_t lk;
    int type, nsub;
    if (!(want[i >> 3] & (1 << (i & 7)))) continue;
    lk = lookups + (size_t)gs16(&g, lookups + 2 + 2 * (size_t)i);
    type = gs16(&g, lk); nsub = gs16(&g, lk + 4);
    for (k = 0; k < nsub && !g.bad; k++) {
      size_t sub = lk + (size_t)gs16(&g, lk + 6 + 2 * (size_t)k);
      int t = type;
      struct ligsub l;
      if (t == 7) { t = gs16(&g, sub + 2); sub += gs32(&g, sub + 4); }
      if (t != 4 || gs16(&g, sub) != 1 || g.bad) continue;
      l.sub = sub; l.rank = rank; l.count = count; l.o = o;
      coverage_each(&g, sub + (size_t)gs16(&g, sub + 2), lig_set, &l);
      count = l.count;
    }
    rank++;
  }
}

static void ligatures(int ch, wire_reader * r)
{
  long long id = wire_get_int(r);
  face * f;
  buf o = { 0 };
  wire_writer w;
  if (!wire_at_end(r) || r->error) { reply_error(ch, "malformed request"); return; }
  if (!(f = find((unsigned long)id))) { reply_error(ch, "fontd: no such face"); return; }
  gsub_ligatures(f, &o);
  if (o.err) { free(o.b); reply_error(ch, "fontd: out of memory"); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, o.b ? (const char *)o.b : "", (unsigned int)o.len);
  free(o.b);
  send_reply(ch, &w);
}

static void unload(int ch, wire_reader * r)
{
  long long id = wire_get_int(r);
  face * f;
  wire_writer w;
  if (!wire_at_end(r) || r->error) { reply_error(ch, "malformed request"); return; }
  if ((f = find((unsigned long)id))) { free(f->data); memset(f, 0, sizeof *f); }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(ch, &w);
}

static void handle(int ch, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  long long kind;
  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    describe(ch);
    return;
  }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: fontd speaks " PROTOCOL);
    return;
  }
  kind = wire_get_int(&r);
  if (kind == 0) load(ch, &r);
  else if (kind == 1) glyphs(ch, &r);
  else if (kind == 2) unload(ch, &r);
  else if (kind == 3) ligatures(ch, &r);
  else reply_error(ch, "fontd: unknown request");
}

int main(void)
{
  int port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("fontd: cannot register (%d)\n", port);
    return 1;
  }
  mynos_log("fontd: TrueType, OpenType, WOFF, WOFF2; service %s\n", SERVICE);
  for (;;) {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    handle(ch, m->start, m->size);
    mynos_freeMsg(&m);
  }
  return 0;
}
