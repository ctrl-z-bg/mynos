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
 * hevc-fuzz: the HEVC parser (services/media/hevcparse.c) and the
 * Raspberry Pi's command lists (services/vc/pihevc.c) on damaged streams,
 * on a PC, with the address and undefined sanitizers:
 *
 *   cc -g -O1 -fsanitize=address,undefined -fno-sanitize-recover=all \
 *     -o hevc-fuzz tests/media/hevc-fuzz.c services/media/hevcparse.c services/vc/pihevc.c
 *   ./hevc-fuzz ROUNDS SEED FILE.bit ...
 *
 * Each round a stream with some bytes changed (more often in its first
 * ones and after start codes: the sets and the slices' headers), bits
 * flipped, pieces cut out or doubled. What a picture says is checked as
 * hevcd relies on it: its surfaces, its sizes, its slices within the
 * packet. As many pictures laid out in the decoder's columns and read back. It ends at the first fault. No part of MyNOS.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../../services/vc/pihevc.h"

static struct hevc_parser P;
static struct pihevc_cmd cmds[65536];
static long pictures, refused, built;
static unsigned long long rs;
static unsigned rnd(void) { rs ^= rs << 13; rs ^= rs >> 7; rs ^= rs << 17; return (unsigned)(rs >> 11); }
#define MUST(c) do { if (!(c)) { fprintf(stderr, "hevc-fuzz: %s (line %d)\n", #c, __LINE__); abort(); } } while (0)

static void unit(const uint8_t * au, size_t n)
{
  struct hevc_picture pic;
  struct hevc_shown o;
  uint8_t * b = malloc(n ? n : 1);          /* (its own size: a read past it seen) */
  memcpy(b, au, n);
  if (hevc_parse_au(&P, b, n, 0, &pic) > 0) {
    struct pihevc_job j;
    struct pihevc_layout l;
    const char * e = NULL;
    int i, k, r;
    pictures++;
    MUST(pic.surface >= 0 && pic.surface < HEVC_SURFACES && pic.nrefs >= 0 && pic.nrefs <= 16 && pic.nslices > 0);
    MUST(pic.sps->width > 0 && pic.sps->height > 0 && (pic.sps->bit_depth == 8 || pic.sps->bit_depth == 10));
    for (i = 0; i < pic.nrefs; i++) MUST(pic.refs[i].surface >= 0 && pic.refs[i].surface < HEVC_SURFACES && pic.refs[i].surface != pic.surface);
    for (i = 0; i < pic.nslices; i++) {
      const struct hevc_slice * h = &pic.slices[i];
      MUST(h->nal <= n && h->nal_len <= n - h->nal && h->data <= h->nal_len);
      for (k = 0; k < 2; k++) { MUST(h->nref[k] >= 0 && h->nref[k] <= 16); for (r = 0; r < h->nref[k]; r++) MUST(h->ref[k][r] < pic.nrefs); }
    }
    memset(&j, 0, sizeof j);
    j.cmd = cmds; j.cap = 65536;
    if (pihevc_build(&j, &pic, 0x1000000, &e) < 0) { MUST(e); refused++; }
    else { built++; MUST(j.n > 0 && j.n <= j.cap && j.rows > 0 && j.col < pic.nrefs); }
    pihevc_layout(pic.sps, &l);
    MUST(l.columns > 0 && l.bytes > 0);
  }
  free(b);
  while (hevc_next(&P, &o)) {
    MUST(o.surface >= 0 && o.surface < HEVC_SURFACES && o.x >= 0 && o.y >= 0 && o.w > 0 && o.h > 0);
    hevc_release(&P, o.surface);
  }
}

static void stream(const uint8_t * b, size_t n)
{
  size_t i, start = 0;
  int seen = 0;
  hevc_parser_init(&P);
  for (i = 0; i + 5 < n; i++) if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1) {
    int type = b[i + 3] >> 1 & 63;
    if (seen && ((type <= 31 && b[i + 5] & 0x80) || (type >= 32 && type <= 35) || type == 39)) { unit(b + start, i - start); start = i; seen = 0; }
    if (type <= 31) seen = 1;
    i += 2;
  }
  unit(b + start, n - start);
  hevc_flush(&P);
  unit(b, 0);
  hevc_parser_free(&P);
}

/* pihevc_i420: a picture of random samples laid out in columns by the
   layout's own words, any part of it read back */
static void columns(void)
{
  struct hevc_sps s;
  struct pihevc_layout l;
  int depth = rnd() % 2 ? 10 : 8, px = depth > 8 ? 96 : 128, x, y, w, h, cw, ch, i, k;
  uint16_t * v;
  uint8_t * pic, * out;
  memset(&s, 0, sizeof s);
  s.width = 8 * (1 + (int)(rnd() % 60)); s.height = 8 * (1 + (int)(rnd() % 20)); s.bit_depth = depth;
  pihevc_layout(&s, &l);
  pic = calloc(1, l.bytes);
  v = malloc((size_t)s.width * (size_t)s.height * 3);
  for (k = 0; k < 2; k++) for (y = 0; y < (k ? s.height / 2 : s.height); y++) for (i = 0; i < s.width; i++) {
    unsigned q = rnd() & (depth > 8 ? 1023 : 255);
    uint8_t * r = pic + (size_t)(i / px) * (size_t)l.col_rows * PIHEVC_COL + (k ? l.chroma : 0) + (size_t)y * PIHEVC_COL;
    v[(k ? s.width * s.height : 0) + y * s.width + i] = (uint16_t)q;
    if (depth == 8) r[i % px] = (uint8_t)q;
    else { uint32_t o; memcpy(&o, r + i % px / 3 * 4, 4); o |= q << (i % px % 3 * 10); memcpy(r + i % px / 3 * 4, &o, 4); }
  }
  x = 2 * (int)(rnd() % (unsigned)(s.width / 2)); y = 2 * (int)(rnd() % (unsigned)(s.height / 2));
  w = 1 + (int)(rnd() % (unsigned)(s.width - x)); h = 1 + (int)(rnd() % (unsigned)(s.height - y));
  cw = (w + 1) / 2; ch = (h + 1) / 2;
  out = malloc((size_t)w * (size_t)h + 2 * (size_t)cw * (size_t)ch);
  pihevc_i420(&l, pic, depth, x, y, w, h, out, w, out + w * h, out + w * h + cw * ch, cw);
  for (k = 0; k < h; k++) for (i = 0; i < w; i++) MUST(out[k * w + i] == v[(y + k) * s.width + x + i] >> (depth - 8));
  for (k = 0; k < ch; k++) for (i = 0; i < cw; i++) {
    const uint16_t * c = v + s.width * s.height + (y / 2 + k) * s.width + x + 2 * i;
    MUST(out[w * h + k * cw + i] == c[0] >> (depth - 8) && out[w * h + cw * ch + k * cw + i] == c[1] >> (depth - 8));
  }
  free(pic); free(v); free(out);
}

int main(int argc, char ** argv)
{
  long rounds = argc > 3 ? atol(argv[1]) : 0, r;
  static uint8_t in[400000], b[800000];
  rs = argc > 3 ? strtoull(argv[2], NULL, 10) * 0x9E3779B97F4A7C15ull + 1 : 1;
  for (r = 0; r < rounds; r++) columns();
  for (r = 0; r < rounds; r++) {
    FILE * f = fopen(argv[3 + rnd() % (unsigned)(argc - 3)], "rb");
    size_t n, i;
    int k, hits = 1 + (int)(rnd() % 12);
    if (!f) return 2;
    n = fread(in, 1, sizeof in >> (rnd() % 5), f);
    fclose(f);
    if (n < 64) continue;
    memcpy(b, in, n);
    for (k = 0; k < hits; k++) {
      size_t at = rnd() % n;
      if (rnd() % 3) {                      /* (near a start code) */
        for (i = 0; i < 20000 && at + 4 < n && !(b[at] == 0 && b[at + 1] == 0 && b[at + 2] == 1); i++) at++;
        at += 3 + rnd() % 24;
      } else if (rnd() % 2) at = rnd() % 200;
      if (at >= n) at = n - 1;
      switch (rnd() % 5) {
      case 0: b[at] = (uint8_t)rnd(); break;
      case 1: case 2: b[at] ^= (uint8_t)(1u << rnd() % 8); break;
      case 3: { size_t c = rnd() % 2000; if (c > n - at) c = n - at; if (n - c < 64) break; memmove(b + at, b + at + c, n - at - c); n -= c; break; }
      default: { size_t c = rnd() % 2000; if (c > n - at) c = n - at; if (n + c > sizeof b) break; memmove(b + at + c, b + at, n - at); n += c; }
      }
    }
    stream(b, n);
  }
  printf("hevc-fuzz: %ld rounds, %ld pictures, %ld lists, %ld refused: no fault\n", rounds, pictures, built, refused);
  return 0;
}
