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
 * Pictures decoded: JPEG (baseline and progressive), PNG, GIF (its first
 * frame) and BMP by stb_image, ICO and CUR (their PNG or BMP entries), SVG by NanoSVG, WebP (lossy, lossless, with
 * alpha; not an animation's frames) by libwebp's decoder (third_party/stb,
 * third_party/nanosvg, third_party/libwebp); scaled to the size asked for (an SVG drawn at it,
 * sharp). The pixels come out as Gfx's buffers hold theirs: 4 bytes a
 * pixel, blue, green, red, alpha (255: opaque), not premultiplied.
 * No MyNOS here: imaged (the service) and picture (the host's tool) use it.
 */

#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "picture.h"

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_JPEG
#define STBI_ONLY_PNG
#define STBI_ONLY_GIF
#define STBI_ONLY_BMP
#define STBI_NO_STDIO
#define STBI_MAX_DIMENSIONS 16384
/* its JPEG decoder's SIMD (mynos-gyzz.19): SSE2 on x86-64, NEON on
   AArch64; on i386 (no SSE2 by default) jpeg_sse2.c's, where the
   processor has it. Measured bit-exact with its plain C: 71 JPEGs,
   4:4:4, 4:2:2, 4:2:0, progressive, grey; 1.6 times faster */
#if defined(__aarch64__)
#define STBI_NEON
#endif
#include "../../third_party/stb/stb_image.h"

#if defined(__i386__) && !defined(__SSE2__) && !defined(PICTURE_TOOL)
unsigned char * jpeg_sse2_load(const unsigned char * data, int len, int * w, int * h);

static int has_sse2(void)
{
  static int known = -1;
  if (known < 0) {
    unsigned int a, b, c, d;
    __asm__ volatile ("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "a"(1));
    known = (d >> 26) & 1;
  }
  return known;
}
#define JPEG_SSE2 1
#endif

#include "src/webp/decode.h"

#define NANOSVG_IMPLEMENTATION
#include "../../third_party/nanosvg/nanosvg.h"
#define NANOSVGRAST_IMPLEMENTATION
#include "../../third_party/nanosvg/nanosvgrast.h"

/* the most pixels a picture may have, decoded or asked for: 16 M (64 MB) */
#define MAX_PIXELS (16 * 1024 * 1024)

/* a WebP file: RIFF, its size, WEBP */
static int is_webp(const unsigned char * d, int n)
{
  return n >= 12 && !memcmp(d, "RIFF", 4) && !memcmp(d + 8, "WEBP", 4);
}

/* an SVG file: its text starts (after a BOM, spaces, an XML declaration,
   comments) with an svg element within its first 4 KB */
static int is_svg(const unsigned char * d, int n)
{
  int i, lim = n < 4096 ? n : 4096;
  for (i = 0; i < lim && (d[i] == ' ' || d[i] == '\t' || d[i] == '\r' || d[i] == '\n' || d[i] >= 0xEF); i++)
    ;
  if (i >= lim || d[i] != '<') return 0;
  for (; i + 4 <= lim; i++)
    if (!memcmp(d + i, "<svg", 4)) return 1;
  return 0;
}


/* ICO and CUR (Microsoft's icon resources, a site's favicon.ico): a
   directory (ICONDIR: reserved 0, type 1 or 2, count; 16-byte entries),
   each entry a PNG or a BMP without its file header (a DIB: its height
   twice the picture's, the colours then a 1-bit AND mask, rows bottom up).
   The largest entry is the picture (scaled to the size asked for). */
static unsigned le16(const unsigned char * p) { return p[0] | p[1] << 8; }
static unsigned long le32(const unsigned char * p) { return p[0] | p[1] << 8 | p[2] << 16 | (unsigned long)p[3] << 24; }

static int is_ico(const unsigned char * d, int n)
{
  return n >= 22 && le16(d) == 0 && (le16(d + 2) == 1 || le16(d + 2) == 2) && le16(d + 4) > 0
         && 6 + 16 * (long)le16(d + 4) <= n;
}

/* the largest entry (then the most bits a pixel): its data, or NULL */
static const unsigned char * ico_entry(const unsigned char * d, int n, int * len)
{
  int i, count = le16(d + 4), best = -1;
  long best_px = -1; unsigned best_bpp = 0;
  for (i = 0; i < count; i++) {
    const unsigned char * e = d + 6 + 16 * i;
    long w = e[0] ? e[0] : 256, h = e[1] ? e[1] : 256;
    unsigned long size = le32(e + 8), off = le32(e + 12);
    unsigned bpp = le16(e + 6);
    if (off >= (unsigned long)n || size > (unsigned long)n - off || size < 8) continue;
    if (w * h > best_px || (w * h == best_px && bpp > best_bpp)) { best = i; best_px = w * h; best_bpp = bpp; }
  }
  if (best < 0) return NULL;
  *len = (int)le32(d + 6 + 16 * best + 8);
  return d + le32(d + 6 + 16 * best + 12);
}

static int is_png(const unsigned char * d, int n) { return n >= 8 && !memcmp(d, "\x89PNG", 4); }

/* a DIB entry's size: 0, or -1 */
static int dib_size(const unsigned char * d, int n, int * w, int * h)
{
  long sw, sh;
  if (n < 40 || le32(d) < 40 || le32(d) > (unsigned long)n) return -1;
  sw = (long)le32(d + 4); sh = (long)(int)le32(d + 8);
  if (sh < 0) sh = -sh;
  if (sw <= 0 || sw > 1024 || sh / 2 <= 0 || sh / 2 > 1024) return -1;
  *w = (int)sw; *h = (int)(sh / 2);
  return 0;
}

/* a DIB entry decoded: RGBA (malloc'd), or NULL and *err says why */
static unsigned char * dib_decode(const unsigned char * d, int n, int * w, int * h, const char ** err)
{
  unsigned long hsize = le32(d), comp = le32(d + 16), ncol = le32(d + 32);
  unsigned bpp = le16(d + 14);
  int up = (int)le32(d + 8) > 0, x, y, any_alpha = 0;
  long stride, astride, need;
  const unsigned char * pal, * px, * mask;
  unsigned char * rgba;
  if (dib_size(d, n, w, h) < 0) { *err = "an icon's bitmap that is not one"; return NULL; }
  if (bpp != 1 && bpp != 4 && bpp != 8 && bpp != 24 && bpp != 32) { *err = "an icon's bitmap of bits a pixel unknown"; return NULL; }
  if (comp != 0 && !(comp == 3 && bpp == 32)) { *err = "a compressed icon bitmap"; return NULL; }
  if (bpp <= 8 && ncol == 0) ncol = 1u << bpp;
  if (bpp > 8) ncol = 0;
  if (comp == 3) hsize += 12;                  /* the bit fields' masks (the usual BGRA's) */
  if (ncol > 256) { *err = "an icon's palette too long"; return NULL; }
  pal = d + hsize;
  px = pal + 4 * ncol;
  stride = ((long)*w * bpp + 31) / 32 * 4;
  astride = ((long)*w + 31) / 32 * 4;
  need = (long)(px - d) + stride * *h;
  if (need > n) { *err = "an icon's bitmap cut short"; return NULL; }
  mask = need + astride * *h <= n ? px + stride * *h : NULL;      /* (a 32-bit one may have none) */
  rgba = malloc((size_t)*w * *h * 4);
  if (!rgba) { *err = "out of memory"; return NULL; }
  for (y = 0; y < *h; y++) {
    int r = up ? *h - 1 - y : y;
    const unsigned char * row = px + stride * r;
    for (x = 0; x < *w; x++) {
      unsigned char * o = rgba + ((size_t)y * *w + x) * 4;
      const unsigned char * c;
      unsigned i;
      switch (bpp) {
      case 32: c = row + 4 * x; o[0] = c[2]; o[1] = c[1]; o[2] = c[0]; o[3] = c[3]; if (c[3]) any_alpha = 1; continue;
      case 24: c = row + 3 * x; o[0] = c[2]; o[1] = c[1]; o[2] = c[0]; o[3] = 255; continue;
      case 8: i = row[x]; break;
      case 4: i = (row[x / 2] >> (x % 2 ? 0 : 4)) & 15; break;
      default: i = (row[x / 8] >> (7 - x % 8)) & 1; break;
      }
      if (i >= ncol) i = 0;
      c = pal + 4 * i; o[0] = c[2]; o[1] = c[1]; o[2] = c[0]; o[3] = 255;
    }
  }
  /* the AND mask: a set bit, a transparent pixel (a 32-bit icon's alpha
     its own, unless all of it is 0) */
  if (mask && !(bpp == 32 && any_alpha))
    for (y = 0; y < *h; y++) {
      const unsigned char * row = mask + astride * (up ? *h - 1 - y : y);
      for (x = 0; x < *w; x++)
        rgba[((size_t)y * *w + x) * 4 + 3] = (row[x / 8] >> (7 - x % 8)) & 1 ? 0 : 255;
    }
  else if (bpp == 32 && !any_alpha)
    for (x = 0; x < *w * *h; x++) rgba[x * 4 + 3] = 255;
  return rgba;
}

/* RGBA, w x h, to tw x th: the average of the source pixels each covers
   (weighted by their alpha) when smaller, the nearest when larger */
static unsigned char * scale(const unsigned char * src, int w, int h, int tw, int th)
{
  unsigned char * dst = malloc((size_t)tw * th * 4);
  int x, y;
  if (!dst) return NULL;
  for (y = 0; y < th; y++) {
    int y0 = (int)((long long)y * h / th), y1 = (int)((long long)(y + 1) * h / th);
    if (y1 <= y0) y1 = y0 + 1;
    if (y1 > h) y1 = h;
    for (x = 0; x < tw; x++) {
      int x0 = (int)((long long)x * w / tw), x1 = (int)((long long)(x + 1) * w / tw), sx, sy;
      unsigned long r = 0, g = 0, b = 0, a = 0, k = 0;
      unsigned char * o = dst + ((size_t)y * tw + x) * 4;
      if (x1 <= x0) x1 = x0 + 1;
      if (x1 > w) x1 = w;
      for (sy = y0; sy < y1; sy++)
        for (sx = x0; sx < x1; sx++) {
          const unsigned char * p = src + ((size_t)sy * w + sx) * 4;
          r += p[0] * p[3]; g += p[1] * p[3]; b += p[2] * p[3]; a += p[3]; k++;
        }
      if (a) { o[0] = r / a; o[1] = g / a; o[2] = b / a; o[3] = a / k; }
      else o[0] = o[1] = o[2] = o[3] = 0;
    }
  }
  return dst;
}

int picture_decode(const unsigned char * data, int len, int want_w, int want_h, struct picture * out,
                   const char ** err)
{
  unsigned char * rgba = NULL;
  int tw, th, i;
  memset(out, 0, sizeof *out);
  if (want_w < 0 || want_h < 0) { *err = "a negative size"; return -1; }
  if (is_svg(data, len)) {
    NSVGimage * img;
    NSVGrasterizer * r;
    float w, h, s, sx, sy;
    char * text = malloc((size_t)len + 1);
    if (!text) { *err = "out of memory"; return -1; }
    memcpy(text, data, len);
    text[len] = 0;
    img = nsvgParse(text, "px", 96.0f);        /* it writes into the text */
    free(text);
    if (!img) { *err = "not an SVG picture NanoSVG reads"; return -1; }
    w = img->width; h = img->height;
    if (w <= 0 || h <= 0) { w = 300; h = 150; }
    out->natural_width = (int)ceilf(w); out->natural_height = (int)ceilf(h);
    tw = want_w > 0 ? want_w : out->natural_width;
    th = want_h > 0 ? want_h : out->natural_height;
    if ((long long)tw * th > MAX_PIXELS) { nsvgDelete(img); *err = "too many pixels"; return -1; }
    /* scaled to fit, centred (SVG's xMidYMid meet) */
    sx = tw / w; sy = th / h;
    s = sx < sy ? sx : sy;
    rgba = calloc((size_t)tw * th, 4);
    r = nsvgCreateRasterizer();
    if (!rgba || !r) { free(rgba); nsvgDelete(img); *err = "out of memory"; return -1; }
    nsvgRasterize(r, img, (tw - w * s) / 2, (th - h * s) / 2, s, rgba, tw, th, tw * 4);
    nsvgDeleteRasterizer(r);
    nsvgDelete(img);
  } else {
    int w, h, n;
    int webp, dib = 0;
    if (is_ico(data, len)) {
      /* an icon: its largest entry's PNG (or BMP: decoded here) */
      data = ico_entry(data, len, &len);
      if (!data) { *err = "an icon without a picture"; return -1; }
      dib = !is_png(data, len);
    }
    webp = !dib && is_webp(data, len);
    if (dib ? dib_size(data, len, &w, &h) < 0
        : webp ? !WebPGetInfo(data, (size_t)len, &w, &h) : !stbi_info_from_memory(data, len, &w, &h, &n)) {
      if (dib) { *err = "an icon's bitmap that is not one"; return -1; }
      *err = webp ? "not a WebP picture libwebp reads" : stbi_failure_reason() ? stbi_failure_reason() : "not a picture";
      return -1;
    }
    if ((long long)w * h > MAX_PIXELS) { *err = "too many pixels"; return -1; }
    if (dib) {
      rgba = dib_decode(data, len, &w, &h, err);
      if (!rgba) return -1;
    } else if (webp) {
      /* libwebp's buffer (WebPFree's): a copy in ours */
      unsigned char * d = WebPDecodeRGBA(data, (size_t)len, &w, &h);
      if (!d) { *err = "a WebP picture libwebp cannot decode (an animation?)"; return -1; }
      rgba = malloc((size_t)w * h * 4);
      if (rgba) memcpy(rgba, d, (size_t)w * h * 4);
      WebPFree(d);
      if (!rgba) { *err = "out of memory"; return -1; }
    } else {
#if JPEG_SSE2
      if (len >= 3 && data[0] == 0xFF && data[1] == 0xD8 && data[2] == 0xFF && has_sse2())
        rgba = jpeg_sse2_load(data, len, &w, &h);
      if (!rgba)                       /* (its failure's reason: the plain one's) */
#endif
      rgba = stbi_load_from_memory(data, len, &w, &h, &n, 4);
    }
    if (!rgba) { *err = stbi_failure_reason() ? stbi_failure_reason() : "not a picture"; return -1; }
    out->natural_width = w; out->natural_height = h;
    tw = want_w > 0 ? want_w : w;
    th = want_h > 0 ? want_h : h;
    if ((long long)tw * th > MAX_PIXELS) { stbi_image_free(rgba); *err = "too many pixels"; return -1; }
    if (tw != w || th != h) {
      unsigned char * s2 = scale(rgba, w, h, tw, th);
      stbi_image_free(rgba);
      if (!s2) { *err = "out of memory"; return -1; }
      rgba = s2;
    } else {
      /* stb's buffer, ours to free with free() from now on: a copy */
      unsigned char * c = malloc((size_t)w * h * 4);
      if (!c) { stbi_image_free(rgba); *err = "out of memory"; return -1; }
      memcpy(c, rgba, (size_t)w * h * 4);
      stbi_image_free(rgba);
      rgba = c;
    }
  }
  /* RGBA to BGRA */
  for (i = 0; i < tw * th; i++) {
    unsigned char t = rgba[i * 4];
    rgba[i * 4] = rgba[i * 4 + 2];
    rgba[i * 4 + 2] = t;
  }
  out->width = tw; out->height = th; out->pixels = rgba;
  return 0;
}

int picture_size(const unsigned char * data, int len, int * w, int * h, const char ** err)
{
  int n;
  if (is_svg(data, len)) {
    NSVGimage * img;
    char * text = malloc((size_t)len + 1);
    if (!text) { *err = "out of memory"; return -1; }
    memcpy(text, data, len);
    text[len] = 0;
    img = nsvgParse(text, "px", 96.0f);
    free(text);
    if (!img) { *err = "not an SVG picture NanoSVG reads"; return -1; }
    if (img->width > 0 && img->height > 0) { *w = (int)ceilf(img->width); *h = (int)ceilf(img->height); }
    else { *w = 300; *h = 150; }
    nsvgDelete(img);
    return 0;
  }
  if (is_ico(data, len)) {
    data = ico_entry(data, len, &len);
    if (!data) { *err = "an icon without a picture"; return -1; }
    if (!is_png(data, len)) {
      if (dib_size(data, len, w, h) < 0) { *err = "an icon's bitmap that is not one"; return -1; }
      return 0;
    }
  }
  if (is_webp(data, len)) {
    if (!WebPGetInfo(data, (size_t)len, w, h)) { *err = "not a WebP picture libwebp reads"; return -1; }
    return 0;
  }
  if (!stbi_info_from_memory(data, len, w, h, &n)) {
    *err = stbi_failure_reason() ? stbi_failure_reason() : "not a picture";
    return -1;
  }
  return 0;
}
