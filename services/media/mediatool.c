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
 * mediatool: a media decoded on the host as mediad decodes it (media.c),
 * to a WAV file (stereo, 16-bit, at the media's rate), its bytes given a
 * piece at a time as a stream's arrive, with the MIME type its extension
 * says:
 *
 *   mediatool FILE [OUT.wav [PIECE [SEEK_MS [AFTER_MS]]]]
 *   (MEDIATOOL_LIVE set: fed as a live stream, its window's bytes told)
 *
 * With SEEK_MS, once AFTER_MS of the media have been decoded (0: at the
 * start), a seek to SEEK_MS (media_seek, as mediad's seek): the WAV holds
 * what follows it, and the place of its first frame is printed. A seek
 * past the bytes fed restarts the feeding where it says, as a client's
 * Range request would.
 *
 * prints the format, codec, rate, channels, duration, the frames decoded
 * and the tone heard (the left channel's zero crossings: the test files
 * are tones). A video's track is decoded after (vcodec.c): its codec, its
 * size, the pictures decoded, and the colours they show (the test videos'
 * are solid colours: each run of one, its first picture's time); with
 * MEDIATOOL_FRAME=N:FILE.ppm the Nth picture written as a PPM.
 * MEDIATOOL_THREADS=N the video decoder's threads, and the conversion's
 *   bands (mediad's: the processors, vcodec_cpus()).
 * MEDIATOOL_CHECK=1: H.264 decoded twice at once, by a hardware decoder
 *   (decode/1, vcodec_hw(2)) and by openh264, each picture's planes
 *   compared (the same time's): "check: ..." lines, the pictures alike,
 *   the largest difference, each one's time a picture (mynos-rawl: the
 *   UVD's against software; vdectest's in the lanes).
 *   "check: the hardware's pictures together: SUM": FFmpeg's of the same
 *   file with tests/media/h264-sums.sh FILE (openh264 is not always right,
 *   mynos-dfgr).
 * MEDIATOOL_SUMS=1, with it: each picture's checksum too, the hardware's
 *   and openh264's (tests/media/h264-sums.sh compares them with FFmpeg's).
 * mediatool --annexb FILE.264 WIDTH HEIGHT: a raw stream by the hardware
 *   decoder, each picture's checksum.
 * For mediad's tests (tests/media) and fuzzing, on the host,
 * and in MyNOS (obj/mediatool), where its decoding is mediad's on each
 * architecture, sound card or not (tools/run-tests.sh, lane g).
 */

#include <math.h>
#include <stdio.h>
#include <time.h>
#include <stdlib.h>
#include <string.h>
#include "media.h"
#include "mse.h"
#include "vcodec.h"

static void put32(unsigned char * p, unsigned int v)
{
  p[0] = (unsigned char)v; p[1] = (unsigned char)(v >> 8); p[2] = (unsigned char)(v >> 16); p[3] = (unsigned char)(v >> 24);
}

static void wav_header(FILE * f, int rate, unsigned int bytes)
{
  unsigned char h[44];
  memcpy(h, "RIFF", 4); put32(h + 4, 36 + bytes); memcpy(h + 8, "WAVEfmt ", 8);
  put32(h + 16, 16); h[20] = 1; h[21] = 0; h[22] = 2; h[23] = 0;
  put32(h + 24, (unsigned int)rate); put32(h + 28, (unsigned int)rate * 4); h[32] = 4; h[33] = 0; h[34] = 16; h[35] = 0;
  memcpy(h + 36, "data", 4); put32(h + 40, bytes);
  fseek(f, 0, SEEK_SET);
  fwrite(h, 1, 44, f);
}

/* the MIME type a file's extension says, as play gives it to mediad */
static const char * hint(const char * name)
{
  static const char * types[][2] = {
    { ".mp3", "audio/mpeg" }, { ".ogg", "audio/ogg" }, { ".oga", "audio/ogg" }, { ".opus", "audio/ogg" },
    { ".flac", "audio/flac" }, { ".m4a", "audio/mp4" }, { ".mp4", "video/mp4" }, { ".aac", "audio/aac" },
    { ".webm", "video/webm" }, { ".mka", "audio/x-matroska" }, { ".mkv", "video/x-matroska" }, { ".wav", "audio/wav" },
  };
  const char * dot = strrchr(name, '.');
  size_t i;
  for (i = 0; dot && i < sizeof types / sizeof types[0]; i++)
    if (!strcmp(dot, types[i][0])) return types[i][1];
  return "";
}

static long long tool_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

/* the colour's name, of the test videos' */
static const char * colour(unsigned int c)
{
  static const struct { unsigned int rgb; const char * name; } k[] = {
    { 0xFF0000, "red" }, { 0x00FF00, "green" }, { 0x0000FF, "blue" }, { 0xFFFFFF, "white" },
    { 0x000000, "black" }, { 0xFFFF00, "yellow" }, { 0x00FFFF, "cyan" }, { 0xFF00FF, "magenta" },
  };
  int i, best = 0, bd = 1 << 30;
  for (i = 0; i < (int)(sizeof k / sizeof k[0]); i++) {
    int dr = (int)(c >> 16) - (int)(k[i].rgb >> 16), dg = (int)(c >> 8 & 255) - (int)(k[i].rgb >> 8 & 255),
        db = (int)(c & 255) - (int)(k[i].rgb & 255), d = dr * dr + dg * dg + db * db;
    if (d < bd) { bd = d; best = i; }
  }
  return bd < 40 * 40 * 3 ? k[best].name : "other";
}

/* the next piece fed, as a client of mediad's does (choice 13): from
   where the source wants it (a jump: the file read from there), as much
   as it takes; the end told at the file's end. 0, 1 (full: none fed),
   -1 (refused) */
static size_t most_held;
static int feed_more(struct source * src, const unsigned char * file, long size, long * fed, long piece)
{
  size_t room = source_room(src), n;
  if (src->ended) return 0;
  if (!src->live && (long)src->next != *fed) *fed = (long)src->next;
  n = (size_t)(size - *fed < piece ? size - *fed : piece);
  if (n > room) n = room;
  if (n == 0) {
    if (*fed >= size) { source_end(src); return 0; }
    return 1;
  }
  if (source_feed(src, file + *fed, n) < 0) return -1;
  *fed += (long)n;
  if (*fed >= size) source_end(src);
  if (source_held(src) > most_held) most_held = source_held(src);
  return 0;
}

/* ---- MEDIATOOL_CHECK: a hardware decoder against openh264 ---- */

struct kept { long long pts; int w, h; unsigned char * yuv; };   /* (I420, unpadded) */

static unsigned char * plain(const struct vpicture * p)
{
  int cw = (p->width + 1) / 2, ch = (p->height + 1) / 2, y;
  unsigned char * b = malloc((size_t)p->width * p->height + 2 * (size_t)cw * ch), * o = b;
  if (!b || p->xs != 1 || p->ys != 1) { free(b); return NULL; }
  for (y = 0; y < p->height; y++, o += p->width) memcpy(o, p->plane[0] + (size_t)y * p->stride[0], (size_t)p->width);
  for (y = 0; y < ch; y++, o += cw) memcpy(o, p->plane[1] + (size_t)y * p->stride[1], (size_t)cw);
  for (y = 0; y < ch; y++, o += cw) memcpy(o, p->plane[2] + (size_t)y * p->stride[2], (size_t)cw);
  return b;
}

/* a picture's checksum: FNV-1a, 64 bits, over its I420 bytes (hevcd
   --test's; tests/media/h264-sums.sh: FFmpeg's to compare with) */
static unsigned long long sum_of(const unsigned char * b, size_t n)
{
  unsigned long long f = 0xcbf29ce484222325ull;
  while (n--) f = (f ^ *b++) * 0x100000001b3ull;
  return f;
}

static int check_video(struct media * m, struct source * src, const unsigned char * file, long size, long * fed)
{
  struct vdec * hw, * sw;
  struct vpacket p;
  struct vpicture pic;
  const char * err = NULL;
  struct kept q[32];
  int qn = 0, r, i, bad = 0;
  long long hw_us = 0, sw_us = 0, t0, hw_n = 0, sw_n = 0, same = 0, differ = 0, unmatched = 0, packets = 0;
  int worst = 0;
  long long worst_pts = -1;
  long long off[2] = { 0, 0 }, far[2] = { 0, 0 }, all[2] = { 0, 0 };   /* luma, chroma: the samples that differ, by more than 1, all */
  unsigned long long whole = 0xcbf29ce484222325ull;   /* (the pictures' checksums, FNV-1a by 64-bit words) */
  char hw_name[64], where[48] = "";
  if (m->vcodec != VCODEC_H264) { printf("check: %s: not H.264\n", vcodec_name(m->vcodec)); return 1; }
  vcodec_hw(2);
  hw = vdec_open(m->vcodec, m->vconfig, m->vconfig_len, m->vwidth, m->vheight, 1, 0, &err);
  vcodec_hw(0);
  if (!hw) { printf("check: h264 %dx%d: no hardware decoder: %s\n", m->vwidth, m->vheight, err ? err : "?"); return 1; }
  snprintf(hw_name, sizeof hw_name, "%s", vdec_name(hw));
  if (!(sw = vdec_open(m->vcodec, m->vconfig, m->vconfig_len, m->vwidth, m->vheight, 1, 0, &err))) {
    printf("check: openh264: %s\n", err ? err : "?");
    vdec_close(hw);
    return 1;
  }
  for (;;) {
    int end;
    r = m->fmt->video(m, &p);
    if (r == MEDIA_MORE) {
      int f = src->ended ? 0 : feed_more(src, file, size, fed, 1 << 20);
      if (f != 0) { bad = 1; break; }
      continue;
    }
    end = r != MEDIA_OK;
    if (end) { vdec_flush(sw); vdec_flush(hw); }
    else {
      packets++;
      t0 = tool_us();
      if (vdec_send(sw, p.data, p.len, p.pts, &err) < 0) printf("check: openh264: %s\n", err);
      sw_us += tool_us() - t0;
      t0 = tool_us();
      if (vdec_send(hw, p.data, p.len, p.pts, &err) < 0) printf("check: %s: %s\n", hw_name, err);
      hw_us += tool_us() - t0;
    }
    /* (openh264's pictures kept until the hardware's of the same time come) */
    for (;;) {
      unsigned char * b;
      t0 = tool_us();
      if (!vdec_receive(sw, &pic)) { sw_us += tool_us() - t0; break; }
      sw_us += tool_us() - t0;
      sw_n++;
      if (qn == (int)(sizeof q / sizeof q[0])) { free(q[0].yuv); memmove(q, q + 1, (size_t)--qn * sizeof q[0]); unmatched++; }
      if (!(b = plain(&pic))) continue;
      q[qn].pts = pic.pts; q[qn].w = pic.width; q[qn].h = pic.height; q[qn].yuv = b;
      qn++;
    }
    for (;;) {
      unsigned char * b;
      t0 = tool_us();
      if (!vdec_receive(hw, &pic)) { hw_us += tool_us() - t0; break; }
      hw_us += tool_us() - t0;
      hw_n++;
      b = plain(&pic);
      for (i = 0; i < qn && q[i].pts != pic.pts; i++) ;
      if (!b || i == qn) {
        printf("check: the hardware's picture %lld, at %lld us: none of openh264's then%s%lld us\n", hw_n - 1, pic.pts, qn ? ", its next at " : ": ", qn ? q[0].pts : -1LL);
        free(b); unmatched++; continue;
      }
      if (q[i].w != pic.width || q[i].h != pic.height) differ++;
      else {
        size_t k, n = (size_t)pic.width * pic.height + 2 * (size_t)((pic.width + 1) / 2) * ((pic.height + 1) / 2);
        size_t luma = (size_t)pic.width * pic.height, at = 0;
        int most = 0;
        for (k = 0; k < n; k++) {
          int dd = b[k] > q[i].yuv[k] ? b[k] - q[i].yuv[k] : q[i].yuv[k] - b[k];
          if (dd) { off[k >= luma]++; if (dd > 1) far[k >= luma]++; }
          if (dd > most) { most = dd; at = k; }
        }
        all[0] += (long long)luma; all[1] += (long long)(n - luma);
        if (most > worst) {
          int cw = (pic.width + 1) / 2;
          size_t c = at < luma ? at : (at - luma) % ((size_t)cw * ((pic.height + 1) / 2));
          snprintf(where, sizeof where, "%s at %d,%d", at < luma ? "luma" : "chroma",
                   (int)(c % (size_t)(at < luma ? pic.width : cw)), (int)(c / (size_t)(at < luma ? pic.width : cw)));
        }
        whole = (whole ^ sum_of(b, n)) * 0x100000001b3ull;
        if (getenv("MEDIATOOL_SUMS")) printf("sum: %lld %016llx %016llx\n", hw_n - 1, sum_of(b, n), sum_of(q[i].yuv, n));
        if (most == 0) same++;
        else {
          if (!differ) printf("check: the first picture that differs: %lld ms, by up to %d\n", pic.pts / 1000, most);
          differ++;
          if (most > worst) { worst = most; worst_pts = pic.pts; }
        }
      }
      free(b);
      /* (that one, and openh264's before it, done with) */
      for (; i >= 0; i--) { free(q[0].yuv); memmove(q, q + 1, (size_t)--qn * sizeof q[0]); }
    }
    if (end) break;
  }
  printf("check: h264 %dx%d: %lld packets; %s: %lld pictures, openh264: %lld; %lld the same, %lld differ%s",
         m->vwidth, m->vheight, packets, hw_name, hw_n, sw_n, same, differ, unmatched ? "" : "\n");
  if (unmatched) printf(", %lld without the other's\n", unmatched);
  if (worst) printf("check: the largest difference %d, at %lld ms, %s\n", worst, worst_pts / 1000, where);
  for (i = 0; i < 2 && all[i]; i++)
    printf("check: %s: %.3f%% of the samples differ, %.4f%% by more than 1\n", i ? "chroma" : "luma",
           100.0 * (double)off[i] / (double)all[i], 100.0 * (double)far[i] / (double)all[i]);
  printf("check: the hardware's pictures together: %016llx\n", whole);
  printf("check: time a picture: %s %.2f ms, openh264 %.2f ms (by the end: %s)\n", hw_name,
         hw_n ? hw_us / 1000.0 / (double)hw_n : 0.0, sw_n ? sw_us / 1000.0 / (double)sw_n : 0.0, vdec_name(hw));
  if (same == hw_n && hw_n == sw_n && hw_n > 0) printf("check: all %lld pictures the same as openh264's\n", hw_n);
  for (i = 0; i < qn; i++) free(q[i].yuv);
  vdec_close(hw);
  vdec_close(sw);
  return bad || differ || unmatched || hw_n != sw_n;
}

/* ---- --annexb FILE WIDTH HEIGHT: a raw H.264 stream (the JVT's
   conformance streams) by the hardware decoder: "sum: N CHECKSUM" for each
   picture, in its order ---- */

static int sums_out(struct vdec * d, int * n)
{
  struct vpicture pic;
  while (vdec_receive(d, &pic)) {
    unsigned char * b = plain(&pic);
    if (!b) return -1;
    printf("sum: %d %016llx\n", (*n)++, sum_of(b, (size_t)pic.width * pic.height + 2 * (size_t)((pic.width + 1) / 2) * ((pic.height + 1) / 2)));
    free(b);
  }
  return 0;
}

static int annexb_mode(int argc, char ** argv)
{
  FILE * in;
  unsigned char * f;
  size_t n, i, from = 0;
  const char * err = NULL;
  struct vdec * d;
  int pictures = 0, vcl = 0, units = 0;
  if (argc < 5 || !(in = fopen(argv[2], "rb"))) { fprintf(stderr, "usage: mediatool --annexb FILE.264 WIDTH HEIGHT\n"); return 2; }
  fseek(in, 0, SEEK_END); n = (size_t)ftell(in); rewind(in);
  if (!(f = malloc(n + 1)) || fread(f, 1, n, in) != n) { perror(argv[2]); return 1; }
  fclose(in);
  vcodec_hw(2);
  if (!(d = vdec_open(VCODEC_H264, NULL, 0, atoi(argv[3]), atoi(argv[4]), 1, 0, &err))) { printf("annexb: no hardware decoder: %s\n", err ? err : "?"); return 1; }
  vdec_annexb(d);
  for (i = 0; i <= n; i++) {
    int end = i + 4 >= n, t;
    if (!end && (f[i] || f[i + 1] || f[i + 2] != 1)) continue;
    t = end ? 9 : f[i + 3] & 31;
    if (vcl && (end || (t >= 6 && t <= 9) || ((t == 1 || t == 5) && (f[i + 4] & 0x80)))) {
      size_t to = end ? n : i;
      if (vdec_send(d, f + from, to - from, units++, &err) < 0) { printf("annexb: unit %d: %s\n", units - 1, err ? err : "?"); break; }
      if (sums_out(d, &pictures) < 0) break;
      from = to;
      vcl = 0;
    }
    if (end) break;
    if (t == 1 || t == 5) vcl = 1;
  }
  vdec_flush(d);
  sums_out(d, &pictures);
  printf("annexb: %d units, %d pictures (%s)\n", units, pictures, vdec_name(d));
  vdec_close(d);
  free(f);
  return 0;
}

/* the media's video decoded (all its bytes fed by then, or fed here):
   0, or 1 on an error */
static int video(struct media * m, struct source * src, const unsigned char * file, long size, long * fed)
{
  struct vdec * d;
  struct vpacket p;
  struct vpicture pic;
  const char * err = NULL, * run = NULL, * want = getenv("MEDIATOOL_FRAME");
  long long pictures = 0, packets = 0, keys = 0, last_pts = -1;
  int r, w = 0, h = 0, runs = 0, bad = 0;
  long frame_n = want ? atol(want) : -1;
  /* MEDIATOOL_TIME=WxH: the decoding timed, and each picture converted
     to WxH as mediad does for a window (V3's measures) */
  const char * tm = getenv("MEDIATOOL_TIME");
  int tw = 0, th = 0;
  long long dec_us = 0, conv_us = 0, t0;
  unsigned long long sum = 0;
  unsigned int * tbuf = NULL;
  if (tm && sscanf(tm, "%dx%d", &tw, &th) == 2 && tw > 0 && th > 0) tbuf = malloc((size_t)tw * th * 4);
  /* MEDIATOOL_THREADS=N: the decoder's threads (1 by default) */
  const char * nt = getenv("MEDIATOOL_THREADS");
  int threads = nt && atoi(nt) > 0 ? atoi(nt) : 1;
  if (!(d = vdec_open(m->vcodec, m->vconfig, m->vconfig_len, m->vwidth, m->vheight, threads, 0, &err))) {
    printf("video: %s: %s\n", vcodec_name(m->vcodec), err);
    return 1;
  }
  printf("video: %s %dx%d:", vcodec_name(m->vcodec), m->vwidth, m->vheight);
  for (;;) {
    r = m->fmt->video(m, &p);
    if (r == MEDIA_MORE) {
      int f = src->ended ? 0 : feed_more(src, file, size, fed, 1 << 20);
      if (f < 0) { bad = 1; break; }
      if (f > 0) { printf(" [full, the video waiting]"); bad = 1; break; }
      continue;
    }
    if (r != MEDIA_OK) {
      if (r == MEDIA_ERROR) bad = 1;
      vdec_flush(d);                             /* (the last pictures held back) */
      p.data = NULL;
    }
    else packets++;
    if (r != MEDIA_OK) goto out;
    keys += p.key;
    t0 = tool_us();
    if (vdec_send(d, p.data, p.len, p.pts, &err) < 0) { printf(" [%s]", err); bad = 1; continue; }
    dec_us += tool_us() - t0;
  out:
    for (;;) {
      t0 = tool_us();
      if (!vdec_receive(d, &pic)) { dec_us += tool_us() - t0; break; }
      dec_us += tool_us() - t0;
      if (tbuf) {
        int k;
        t0 = tool_us(); vpicture_rgb_par(&pic, tbuf, tw, th, tw, threads); conv_us += tool_us() - t0;
        for (k = 0; k < tw * th; k++) sum = sum * 31 + tbuf[k];   /* (the pictures' checksum) */
      }
      if (pic.pts < last_pts) bad = 1;           /* (in their order, H.264's reordered) */
      last_pts = pic.pts;
      unsigned int px[16 * 16];
      const char * c;
      vpicture_rgb(&pic, px, 16, 16, 16);
      c = colour(px[8 * 16 + 8]);
      if (c != run) { printf(" %s@%lldms", c, pic.pts / 1000); run = c; runs++; }
      w = pic.width; h = pic.height;
      if (pictures == frame_n && strchr(want, ':')) {
        FILE * f = fopen(strchr(want, ':') + 1, "wb");
        unsigned int * rgb = malloc((size_t)w * h * 4);
        if (f && rgb) {
          int i;
          vpicture_rgb(&pic, rgb, w, h, w);
          fprintf(f, "P6\n%d %d\n255\n", w, h);
          for (i = 0; i < w * h; i++) { fputc((int)(rgb[i] >> 16), f); fputc((int)(rgb[i] >> 8 & 255), f); fputc((int)(rgb[i] & 255), f); }
        }
        if (f) fclose(f);
        free(rgb);
      }
      pictures++;
    }
    if (r != MEDIA_OK) break;
  }
  printf("\nvideo: %lld packets (%lld key), %lld pictures %dx%d, %d runs%s%s\n", packets, keys, pictures, w, h, runs,
         m->error ? ": " : "", m->error ? m->error : "");
  if (tbuf && pictures > 0)
    printf("time: %s %dx%d: decoded in %lld ms (%.1f a second), converted to %dx%d in %lld ms (%.2f ms a picture), sum %016llx\n",
           vdec_name(d), w, h, dec_us / 1000, pictures * 1e6 / (dec_us ? dec_us : 1), tw, th, conv_us / 1000,
           conv_us / 1000.0 / pictures, sum);
  free(tbuf);
  vdec_close(d);
  return bad || r == MEDIA_ERROR;
}

/* --mse TYPE FILE ...: each file appended to a SourceBuffer of its type
   (mse.c, as a page's MediaSource would), in pieces; then removed from
   its middle on: each one's tracks, buffered ranges, frames */
static void out_free(struct wa_out * o)
{
  int i;
  for (i = 0; i < o->nb; i++) free(o->b[i]);
  o->nb = 0;
}

static void ranges_print(const struct wa_out * o, int blob)
{
  const double * d = (const double *)o->b[blob];
  unsigned int i, k = o->blen[blob] / (2 * sizeof *d);
  if (!k) printf(" (none)");
  for (i = 0; i < k; i++) printf(" %.3f-%.3f", d[2 * i], d[2 * i + 1]);
}

static int mse_mode(int argc, char ** argv)
{
  struct wa_args a;
  struct wa_out o;
  double nums[8];
  const char * blobs[1];
  unsigned int blen[1];
  int ms, i, bad = 0, sbs[8], nsb = 0;
  long piece = 65536, fed = 0;
  static struct media m;
  const char * err = NULL;
  memset(&o, 0, sizeof o);
  a.n = nums; a.b = blobs; a.blen = blen;
  a.nn = 0; a.nb = 0;
  if (mse_call(1, 1, "msNew", &a, &o) < 0) { printf("mse: %s\n", o.error); return 1; }
  ms = (int)o.n[0];
  for (i = 2; i + 1 < argc && nsb < 8; i += 2) {
    FILE * f = fopen(argv[i + 1], "rb");
    const char * name = strrchr(argv[i + 1], '/') ? strrchr(argv[i + 1], '/') + 1 : argv[i + 1];
    unsigned char * file;
    long size, at;
    int sb, j;
    if (!f) { perror(argv[i + 1]); return 1; }
    fseek(f, 0, SEEK_END); size = ftell(f); fseek(f, 0, SEEK_SET);
    file = malloc((size_t)size + 1);
    if (!file || fread(file, 1, (size_t)size, f) != (size_t)size) { perror(argv[i + 1]); return 1; }
    fclose(f);
    nums[0] = ms; a.nn = 1;
    blobs[0] = argv[i]; blen[0] = (unsigned int)strlen(argv[i]); a.nb = 1;
    if (mse_call(1, 1, "sbAdd", &a, &o) < 0) { printf("mse: %s: %s\n", name, o.error); bad = 1; free(file); continue; }
    sb = sbs[nsb++] = (int)o.n[0];
    for (at = 0; at < size; at += piece) {
      nums[0] = sb; nums[1] = 0; nums[2] = 0; nums[3] = HUGE_VAL; nums[4] = 0; a.nn = 5;
      blobs[0] = (const char *)file + at; blen[0] = (unsigned int)(size - at < piece ? size - at : piece); a.nb = 1;
      out_free(&o);
      if (mse_call(1, 1, "sbAppend", &a, &o) < 0) { printf("mse: %s\n", o.error); return 1; }
      if (!o.n[0]) { printf("mse: %s: %.*s\n", name, (int)o.blen[1], o.b[1]); bad = 1; break; }
    }
    printf("mse: %s: tracks %.*s; buffered", name, (int)o.blen[1], o.b[1]);
    ranges_print(&o, 0);
    out_free(&o);
    nums[0] = sb; a.nn = 1; a.nb = 0;
    mse_call(1, 1, "sbStats", &a, &o);
    for (j = 0; j + 3 < o.nn; j += 4) printf("; %c %d frames (%d key)", (int)o.n[j], (int)o.n[j + 1], (int)o.n[j + 2]);
    printf("\n");
    free(file);
  }
  /* played from its track buffers (as a session attached plays it): the
     sound's frames, the video's colours */
  nums[0] = ms; nums[1] = 1; a.nn = 2; a.nb = 0;
  mse_call(1, 1, "msEnded", &a, &o);
  mse_call(1, 1, "msReady", &a, &o);
  if (mse_attach(&m, ms, &err) < 0 || media_open(&m, "") != MEDIA_OK) {
    printf("mse: not played: %s\n", err ? err : m.error ? m.error : "?");
    return 1;
  }
  if (m.codec) {
    long long frames = 0;
    int r;
    while ((r = media_decode(&m)) == MEDIA_OK) { frames += m.pcm_len - m.pcm_at; m.pcm_at = m.pcm_len; }
    printf("mse: sound: %s %d Hz, %lld ms%s%s\n", m.codec, m.rate, frames * 1000 / m.rate,
           r == MEDIA_ERROR ? ": " : "", r == MEDIA_ERROR ? m.error : "");
    if (r == MEDIA_ERROR) bad = 1;
  }
  if (m.vcodec) bad |= video(&m, m.src, NULL, 0, &fed);
  media_close(&m);
  /* each one removed from 0.5 s on */
  for (i = 0; i < nsb; i++) {
    out_free(&o);
    nums[0] = sbs[i]; nums[1] = 0.5; nums[2] = HUGE_VAL; a.nn = 3; a.nb = 0;
    if (mse_call(1, 1, "sbRemoveRange", &a, &o) == 0) {
      printf("mse: SourceBuffer %d, removed from 0.5 s on:", i + 1);
      ranges_print(&o, 0);
      printf("\n");
    }
  }
  /* played again, each one removed meanwhile: the sound and the video end
     (mediad read the removed tracks at the next seek); a new session's */
  memset(&m, 0, sizeof m);
  if (mse_attach(&m, ms, &err) == 0 && media_open(&m, "") == MEDIA_OK) {
    struct vpacket pk;
    size_t need;
    int ra, rv;
    for (i = 0; i < nsb; i++) {
      out_free(&o);
      nums[0] = sbs[i]; a.nn = 1; a.nb = 0;
      mse_call(1, 1, "sbRemove", &a, &o);
    }
    media_seek(&m, 0, 1, &need);
    ra = m.codec ? media_decode(&m) : MEDIA_END;
    memset(&pk, 0, sizeof pk);
    rv = m.fmt->video ? m.fmt->video(&m, &pk) : MEDIA_END;
    printf("mse: SourceBuffers removed while played: sound %s, video %s\n",
           ra == MEDIA_END ? "ended" : "not ended", rv == MEDIA_END ? "ended" : "not ended");
    if (ra != MEDIA_END || rv != MEDIA_END) bad = 1;
    media_close(&m);
  }
  out_free(&o);
  return bad;
}

int main(int argc, char ** argv)
{
  static struct media m;
  struct source src;
  FILE * in, * out = NULL;
  unsigned char * file;
  long size, fed = 0, piece = argc > 3 ? atol(argv[3]) : 4096;
  unsigned int bytes = 0;
  long long crossings = 0, seek_ms = argc > 4 ? atoll(argv[4]) : -1, after_ms = argc > 5 ? atoll(argv[5]) : 0;
  long long first = -1;
  size_t most = 0;
  int r, last = 0, seeking = seek_ms >= 0;
  if (argc > 1 && !strcmp(argv[1], "--mse")) return mse_mode(argc, argv);
  if (argc > 1 && !strcmp(argv[1], "--annexb")) return annexb_mode(argc, argv);
  if (argc < 2 || piece < 1) {
    fprintf(stderr, "usage: mediatool FILE [OUT.wav [PIECE [SEEK_MS [AFTER_MS]]]]\n");
    return 2;
  }
  if (!(in = fopen(argv[1], "rb"))) { perror(argv[1]); return 1; }
  fseek(in, 0, SEEK_END);
  size = ftell(in);
  fseek(in, 0, SEEK_SET);
  file = malloc(size ? (size_t)size : 1);
  if (!file || fread(file, 1, (size_t)size, in) != (size_t)size) { perror(argv[1]); return 1; }
  fclose(in);
  memset(&src, 0, sizeof src);
  m.src = &src;
  /* MEDIATOOL_LIVE set: fed as a live stream (mediad's live request):
     its window, and the most bytes it held, said at the end */
  src.live = getenv("MEDIATOOL_LIVE") != NULL;
  /* (a client that follows the source, as play and Orpheus are: its
     window, its jumps; a live stream's own) */
  if (!src.live) { src.jumps = 1; source_length(&src, (size_t)size); }
  if (argc > 2) {
    if (!(out = fopen(argv[2], "wb"))) { perror(argv[2]); return 1; }
    wav_header(out, 0, 0);
  }
  for (;;) {
    r = m.opened ? MEDIA_OK : media_open(&m, hint(argv[1]));
    if (r == MEDIA_OK && seeking && m.opened && m.decoded >= after_ms * m.rate / 1000) seeking = 2;
    if (r == MEDIA_OK && seeking == 2) {     /* (asked: again until done) */
      size_t need;
      r = media_seek(&m, seek_ms * m.rate / 1000, 1, &need);
      if (r == MEDIA_OK) {
        seeking = 0;
        if (need != (size_t)-1) {
          printf("seek: fed from byte %zu\n", need);
          fed = (long)need;
        }
      }
      else if (r == MEDIA_ERROR) break;
    }
    if (r == MEDIA_OK) {
      if (m.pcm_len - m.pcm_at >= MEDIA_PCM_FRAMES / 2) r = MEDIA_OK;
      else r = media_decode(&m);
      if (seek_ms >= 0 && seeking) m.pcm_at = m.pcm_len;   /* before the seek: not kept */
      if (m.pcm_len > m.pcm_at && first < 0 && seek_ms >= 0) {
        first = m.decoded - (m.pcm_len - m.pcm_at);
        printf("seek: to %lld, from frame %lld\n", seek_ms * m.rate / 1000, first);
      }
      if (m.pcm_len > m.pcm_at) {
        long long i;
        if (out) fwrite(m.pcm + 2 * m.pcm_at, 4, (size_t)(m.pcm_len - m.pcm_at), out);
        for (i = m.pcm_at; i < m.pcm_len; i++) {
          int v = m.pcm[2 * i];
          if (v && last && (v < 0) != (last < 0)) crossings++;
          if (v) last = v;
        }
        bytes += (unsigned int)(m.pcm_len - m.pcm_at) * 4;
        m.pcm_at = m.pcm_len;
      }
    }
    if (r == MEDIA_END || r == MEDIA_ERROR) break;
    if (r == MEDIA_MORE) {
      int f = feed_more(&src, file, size, &fed, piece);
      if (f < 0) { fprintf(stderr, "mediatool: too large\n"); return 1; }
      if (f > 0) { fprintf(stderr, "mediatool: full, and the decoder waiting\n"); return 1; }
      if (source_held(&src) > most) most = source_held(&src);
    }
  }
  if (src.live) printf("live: at most %zu KB held, %llu KB skipped\n", most >> 10, src.skipped >> 10);
  /* MEDIATOOL_HELD set: the most bytes held (a long media's window) */
  if (getenv("MEDIATOOL_HELD")) printf("held: at most %zu MB\n", (most > most_held ? most : most_held) >> 20);
  if (out) { wav_header(out, m.rate, bytes); fclose(out); }
  if (m.opened && m.vcodec && m.fmt->video &&
      (getenv("MEDIATOOL_CHECK") ? check_video(&m, &src, file, size, &fed) : video(&m, &src, file, size, &fed)))
    r = MEDIA_ERROR;
  /* its tags, if it has some (Orpheus 2) */
  if (m.tag[0] || m.tag[1] || m.tag[2])
    printf("tags: %s: %s / %s / %s\n", m.fmt ? m.fmt->name : "-", m.tag[0] ? m.tag[0] : "-", m.tag[1] ? m.tag[1] : "-", m.tag[2] ? m.tag[2] : "-");
  printf("%s %s %d Hz %d ch, duration %lld, decoded %lld, tone %lld Hz%s%s\n", m.fmt ? m.fmt->name : "-",
         m.codec ? m.codec : "-", m.rate, m.channels, m.duration, m.decoded,
         bytes ? (crossings * m.rate / 2 + bytes / 8) / (bytes / 4) : 0LL,
         m.error ? ": " : "", m.error ? m.error : "");
  media_close(&m);
  source_free(&src);
  free(file);
  return r == MEDIA_ERROR ? 1 : 0;
}
