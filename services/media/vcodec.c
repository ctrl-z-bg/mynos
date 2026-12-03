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
 * vcodec.c: the video decoders behind vcodec.h. VP8 and VP9: libvpx
 * (third_party/libvpx, its plain C code), each packet a frame (a VP9
 * superframe's hidden frames give no picture), pictures in the order of
 * the packets: a picture's time is its packet's. 8-bit 4:2:0, 4:2:2,
 * 4:4:0 and 4:4:4 (VP9's profiles 0 and 1); not the high bit depths.
 * AV1: dav1d (third_party/dav1d, its plain C code, 8-bit pictures), a
 * frame's delay of one: each packet's picture out after it, in order; a
 * picture's time is its packet's (dav1d carries it).
 */

#include <stdlib.h>
#include <string.h>
#include "media.h"
#include "vcodec.h"
#include "vpx/vpx_decoder.h"
#include "vpx/vp8dx.h"
#include "dav1d/dav1d.h"

struct vdec {
  int codec, threads;
  vpx_codec_ctx_t vpx;
  vpx_codec_iter_t iter;
  long long pts;                /* the last packet's */
  Dav1dContext * dav1d;
  Dav1dPicture pic;             /* the last given out (held until the next) */
  int held;
};

static const unsigned char grey[1] = { 128 };

const char * vcodec_name(int codec)
{
  switch (codec) {
  case VCODEC_VP8: return "vp8";
  case VCODEC_VP9: return "vp9";
  case VCODEC_AV1: return "av1";
  case VCODEC_H264: return "h264";
  default: return "none";
  }
}

static int vpx_start(struct vdec * d, const char ** err)
{
  vpx_codec_dec_cfg_t cfg;
  memset(&cfg, 0, sizeof cfg);
  cfg.threads = (unsigned int)d->threads;
  if (vpx_codec_dec_init(&d->vpx, d->codec == VCODEC_VP8 ? vpx_codec_vp8_dx() : vpx_codec_vp9_dx(), &cfg, 0) != VPX_CODEC_OK) {
    *err = "libvpx refused the decoder";
    return -1;
  }
  d->iter = NULL;
  return 0;
}

static int dav1d_start(struct vdec * d, const char ** err)
{
  Dav1dSettings s;
  dav1d_default_settings(&s);
  s.n_threads = d->threads;
  s.max_frame_delay = 1;                        /* (a picture out for each packet in) */
  s.logger.callback = NULL;
  if (dav1d_open(&d->dav1d, &s) < 0) { *err = "dav1d refused the decoder"; return -1; }
  return 0;
}

static void dav1d_release(struct vdec * d)
{
  if (d->held) { dav1d_picture_unref(&d->pic); d->held = 0; }
}

struct vdec * vdec_open(int codec, const unsigned char * config, size_t len, int threads, const char ** err)
{
  struct vdec * d;
  (void)config; (void)len;                      /* (VP8, VP9: none; AV1's sequence header
                                                   comes again in its key frames) */
  if (codec != VCODEC_VP8 && codec != VCODEC_VP9 && codec != VCODEC_AV1) {
    *err = "a video codec mediad does not decode yet";
    return NULL;
  }
  if (!(d = calloc(1, sizeof *d))) { *err = "mediad: out of memory"; return NULL; }
  d->codec = codec;
  d->threads = threads < 1 ? 1 : threads;
  if ((codec == VCODEC_AV1 ? dav1d_start(d, err) : vpx_start(d, err)) < 0) { free(d); return NULL; }
  return d;
}

static int av1_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err)
{
  Dav1dData data;
  unsigned char * b;
  int r;
  memset(&data, 0, sizeof data);
  if (!(b = dav1d_data_create(&data, n))) { *err = "mediad: out of memory"; return -1; }
  memcpy(b, p, n);
  data.m.timestamp = pts;
  /* (all of it taken: with a frame's delay of one, the decoder's pictures
     are ours to take between) */
  while (data.sz > 0) {
    r = dav1d_send_data(d->dav1d, &data);
    if (r == DAV1D_ERR(EAGAIN)) {
      Dav1dPicture pic;
      memset(&pic, 0, sizeof pic);
      if (dav1d_get_picture(d->dav1d, &pic) == 0) dav1d_picture_unref(&pic);   /* (not shown: late) */
      continue;
    }
    if (r < 0) { dav1d_data_unref(&data); *err = "dav1d: a corrupt packet"; return -1; }
  }
  return 0;
}

int vdec_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err)
{
  if (d->codec == VCODEC_AV1) return av1_send(d, p, n, pts, err);
  d->iter = NULL;
  d->pts = pts;
  if (vpx_codec_decode(&d->vpx, p, (unsigned int)n, NULL, 0) != VPX_CODEC_OK) {
    const char * e = vpx_codec_error_detail(&d->vpx);
    *err = e ? e : vpx_codec_error(&d->vpx);
    return -1;
  }
  return 0;
}

static int av1_receive(struct vdec * d, struct vpicture * pic)
{
  const Dav1dSequenceHeader * seq;
  dav1d_release(d);
  memset(&d->pic, 0, sizeof d->pic);
  if (dav1d_get_picture(d->dav1d, &d->pic) < 0) return 0;
  d->held = 1;
  if (d->pic.p.bpc != 8) return 0;              /* (built for 8 bits only) */
  seq = d->pic.seq_hdr;
  pic->plane[0] = d->pic.data[0];
  pic->stride[0] = (int)d->pic.stride[0];
  pic->width = d->pic.p.w;
  pic->height = d->pic.p.h;
  if (d->pic.p.layout == DAV1D_PIXEL_LAYOUT_I400) {   /* (monochrome: grey chroma) */
    pic->plane[1] = pic->plane[2] = grey;
    pic->stride[1] = pic->stride[2] = 0;
    pic->xs = pic->ys = 15;
  }
  else {
    pic->plane[1] = d->pic.data[1];
    pic->plane[2] = d->pic.data[2];
    pic->stride[1] = pic->stride[2] = (int)d->pic.stride[1];
    pic->xs = d->pic.p.layout != DAV1D_PIXEL_LAYOUT_I444;
    pic->ys = d->pic.p.layout == DAV1D_PIXEL_LAYOUT_I420;
  }
  pic->bt709 = seq && seq->mtrx == DAV1D_MC_BT709;
  pic->full_range = seq && seq->color_range;
  pic->pts = d->pic.m.timestamp;
  return 1;
}

int vdec_receive(struct vdec * d, struct vpicture * pic)
{
  vpx_image_t * img;
  if (d->codec == VCODEC_AV1) return av1_receive(d, pic);
  img = vpx_codec_get_frame(&d->vpx, &d->iter);
  if (!img) return 0;
  if (img->fmt & VPX_IMG_FMT_HIGHBITDEPTH) return 0;   /* (not built with them) */
  pic->plane[0] = img->planes[VPX_PLANE_Y];
  pic->plane[1] = img->planes[VPX_PLANE_U];
  pic->plane[2] = img->planes[VPX_PLANE_V];
  pic->stride[0] = img->stride[VPX_PLANE_Y];
  pic->stride[1] = img->stride[VPX_PLANE_U];
  pic->stride[2] = img->stride[VPX_PLANE_V];
  pic->width = (int)img->d_w;
  pic->height = (int)img->d_h;
  pic->xs = (int)img->x_chroma_shift;
  pic->ys = (int)img->y_chroma_shift;
  pic->bt709 = img->cs == VPX_CS_BT_709;
  pic->full_range = img->range == VPX_CR_FULL_RANGE;
  pic->pts = d->pts;
  return 1;
}

void vdec_reset(struct vdec * d)
{
  const char * err;
  if (d->codec == VCODEC_AV1) { dav1d_release(d); dav1d_flush(d->dav1d); return; }
  vpx_codec_destroy(&d->vpx);
  if (vpx_start(d, &err) < 0) memset(&d->vpx, 0, sizeof d->vpx);
}

void vdec_close(struct vdec * d)
{
  if (!d) return;
  if (d->codec == VCODEC_AV1) { dav1d_release(d); dav1d_close(&d->dav1d); }
  else vpx_codec_destroy(&d->vpx);
  free(d);
}

/* ---- YUV to RGB, scaled ---- */

/* a plane's sample at (x, y) in 16.16 fixed point, bilinear; the
   plane's w x h */
static inline int sample(const unsigned char * p, int stride, int w, int h, int fx, int fy)
{
  int x = fx >> 16, y = fy >> 16, ax = (fx >> 8) & 255, ay = (fy >> 8) & 255;
  int x1 = x + 1 < w ? x + 1 : w - 1, y1 = y + 1 < h ? y + 1 : h - 1;
  const unsigned char * r0 = p + (size_t)y * stride, * r1 = p + (size_t)y1 * stride;
  int top = r0[x] * (256 - ax) + r0[x1] * ax, bot = r1[x] * (256 - ax) + r1[x1] * ax;
  return (top * (256 - ay) + bot * ay + 32768) >> 16;
}

static inline unsigned int clamp8(int v) { return v < 0 ? 0 : v > 255 ? 255 : (unsigned int)v; }

void vpicture_rgb(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch)
{
  /* the matrix (ITU-R BT.601 or BT.709), in 16.16, for Y' 16-235 and
     Cb Cr 16-240 (the studio's range) or 0-255 (full) */
  int ky, kr, kgu, kgv, kb, y0;
  int cw = (pic->width + (1 << pic->xs) - 1) >> pic->xs, ch = (pic->height + (1 << pic->ys) - 1) >> pic->ys;
  int sx, sy, i, j;
  if (w < 1 || h < 1 || pic->width < 1 || pic->height < 1) return;
  if (pic->full_range) {
    ky = 65536; y0 = 0;
    if (pic->bt709) { kr = 103206; kgu = -12276; kgv = -30679; kb = 121609; }
    else { kr = 91881; kgu = -22554; kgv = -46802; kb = 116130; }
  }
  else {
    ky = 76309; y0 = 16;
    if (pic->bt709) { kr = 117489; kgu = -13975; kgv = -34925; kb = 138438; }
    else { kr = 104597; kgu = -25675; kgv = -53279; kb = 132201; }
  }
  /* (each output pixel's centre mapped into the picture) */
  sx = (int)(((long long)pic->width << 16) / w);
  sy = (int)(((long long)pic->height << 16) / h);
  for (j = 0; j < h; j++) {
    int fy = (j * sy) + sy / 2 - 32768, cfy;
    unsigned int * o = out + (size_t)j * pitch;
    if (fy < 0) fy = 0;
    cfy = ((fy + 32768) >> pic->ys) - 32768;
    if (cfy < 0) cfy = 0;
    for (i = 0; i < w; i++) {
      int fx = (i * sx) + sx / 2 - 32768, cfx, Y, U, V;
      if (fx < 0) fx = 0;
      cfx = ((fx + 32768) >> pic->xs) - 32768;
      if (cfx < 0) cfx = 0;
      Y = (sample(pic->plane[0], pic->stride[0], pic->width, pic->height, fx, fy) - y0) * ky;
      U = sample(pic->plane[1], pic->stride[1], cw, ch, cfx, cfy) - 128;
      V = sample(pic->plane[2], pic->stride[2], cw, ch, cfx, cfy) - 128;
      o[i] = clamp8((Y + kr * V + 32768) >> 16) << 16 | clamp8((Y + kgu * U + kgv * V + 32768) >> 16) << 8
             | clamp8((Y + kb * U + 32768) >> 16);
    }
  }
}
