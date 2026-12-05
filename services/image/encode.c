/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* Pictures encoded (encode.h): PNG and JPEG, with stb_image_write
   (third_party/stb), into memory. For what a program sends elsewhere: a
   screenshot or a camera's picture to a language model (mynos-hhmr.3). */

#include <stdlib.h>
#include <string.h>
#include "encode.h"

#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBI_WRITE_NO_STDIO
#include "../../third_party/stb/stb_image_write.h"

struct out {
  unsigned char * p;
  unsigned int len, cap;
  int error;
};

static void put(void * ctx, void * data, int size)
{
  struct out * o = ctx;
  if (o->error || size <= 0) return;
  if (o->len + (unsigned int)size > o->cap) {
    unsigned int cap = o->cap ? o->cap : 65536;
    unsigned char * p;
    while (cap < o->len + (unsigned int)size) cap *= 2;
    p = realloc(o->p, cap);
    if (!p) { o->error = 1; return; }
    o->p = p;
    o->cap = cap;
  }
  memcpy(o->p + o->len, data, (size_t)size);
  o->len += (unsigned int)size;
}

int picture_encode(const unsigned char * bgra, int w, int h, const char * format, int quality,
                   unsigned char ** data, unsigned int * len, const char ** err)
{
  int png = !strcmp(format, "png"), jpeg = !strcmp(format, "jpeg");
  int opaque = 1, comp, i, ok;
  unsigned char * px;
  struct out o = { 0, 0, 0, 0 };

  if (!png && !jpeg) { *err = "encode: the format is png or jpeg"; return -1; }
  if (w <= 0 || h <= 0 || w > 16384 || h > 16384 || (long long)w * h > 32 * 1024 * 1024) {
    *err = "encode: a size from 1 x 1 to 16384 x 16384, 32 million pixels at most";
    return -1;
  }
  if (quality == 0) quality = 85;
  if (quality < 1 || quality > 100) { *err = "encode: a quality from 1 to 100 (0: 85)"; return -1; }
  for (i = 0; i < w * h && opaque; i++) if (bgra[i * 4 + 3] != 255) opaque = 0;
  /* RGB when nothing is transparent (a smaller PNG; JPEG has no alpha:
     there, a transparent pixel is laid on white) */
  comp = (png && !opaque) ? 4 : 3;
  px = malloc((size_t)w * h * comp);
  if (!px) { *err = "encode: out of memory"; return -1; }
  for (i = 0; i < w * h; i++) {
    const unsigned char * s = bgra + i * 4;
    unsigned char * d = px + i * comp;
    if (comp == 4) { d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; d[3] = s[3]; }
    else if (s[3] == 255) { d[0] = s[2]; d[1] = s[1]; d[2] = s[0]; }
    else {
      int a = s[3];
      d[0] = (unsigned char)((s[2] * a + 255 * (255 - a)) / 255);
      d[1] = (unsigned char)((s[1] * a + 255 * (255 - a)) / 255);
      d[2] = (unsigned char)((s[0] * a + 255 * (255 - a)) / 255);
    }
  }
  if (png) {
    stbi_write_png_compression_level = 9;
    ok = stbi_write_png_to_func(put, &o, w, h, comp, px, w * comp);
  } else
    ok = stbi_write_jpg_to_func(put, &o, w, h, comp, px, quality);
  free(px);
  if (!ok || o.error) {
    free(o.p);
    *err = "encode: out of memory";
    return -1;
  }
  *data = o.p;
  *len = o.len;
  return 0;
}
