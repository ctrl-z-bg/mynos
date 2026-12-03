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
 * picture's time is its packet's (dav1d carries it). H.264: openh264's
 * decoder (third_party/openh264, C++ without a C++ library: cxxrt.cpp),
 * its packets length-prefixed NAL units (avcC's) made Annex B's, the
 * SPS and PPS of avcC first; its pictures in their display order (it
 * reorders), each with its packet's time. Its colours as browsers take
 * them when a stream does not say: BT.709 from 720 lines up, else BT.601.
 * MEDIA_PATENTED=0 leaves it out (choice 9).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "media.h"
#include "vcodec.h"
#include "vpx/vpx_decoder.h"
#include "vpx/vp8dx.h"
#include "dav1d/dav1d.h"
#if MEDIA_PATENTED
#include <stdbool.h>
#include "codec_api.h"
#endif

struct vdec {
  int codec, threads;
  vpx_codec_ctx_t vpx;
  vpx_codec_iter_t iter;
  long long pts;                /* the last packet's */
  Dav1dContext * dav1d;
  Dav1dPicture pic;             /* the last given out (held until the next) */
  int held;
#if MEDIA_PATENTED
  ISVCDecoder * h264;
  unsigned char * ps;           /* avcC's SPS and PPS, as Annex B */
  size_t ps_len;
  int ps_sent, nal_len;         /* sent since the start; a length's bytes */
  unsigned char * annexb;       /* a packet made Annex B's */
  size_t annexb_cap;
  unsigned char * dst[3];       /* the picture decoded, if have */
  SBufferInfo info;
  int have, flushing;
#endif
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

#if MEDIA_PATENTED
/* avcC (ISO/IEC 14496-15, 5.3.3.1): the length fields' size, the SPS
   and PPS, as Annex B (each after a start code) */
static int avcc(struct vdec * d, const unsigned char * c, size_t n)
{
  size_t at = 6, cap = n * 2 + 16;
  int i, k, count;
  d->nal_len = 4;
  if (!c || n < 7) return 0;                    /* (none: Annex B in its packets, avc3) */
  d->nal_len = (c[4] & 3) + 1;
  if (!(d->ps = malloc(cap))) return -1;
  for (k = 0; k < 2; k++) {                     /* the SPSs, then the PPSs */
    if (at >= n) break;
    count = k == 0 ? c[5] & 31 : c[at++];
    for (i = 0; i < count && at + 2 <= n; i++) {
      size_t l = (size_t)c[at] << 8 | c[at + 1];
      at += 2;
      if (at + l > n || d->ps_len + 4 + l > cap) return 0;
      memcpy(d->ps + d->ps_len, "\0\0\0\1", 4);
      memcpy(d->ps + d->ps_len + 4, c + at, l);
      d->ps_len += 4 + l;
      at += l;
    }
  }
  return 0;
}

static int h264_start(struct vdec * d, const char ** err)
{
  SDecodingParam p;
  if (WelsCreateDecoder(&d->h264) != 0 || !d->h264) { *err = "openh264 refused the decoder"; return -1; }
  memset(&p, 0, sizeof p);
  p.sVideoProperty.eVideoBsType = VIDEO_BITSTREAM_AVC;
  p.eEcActiveIdc = ERROR_CON_DISABLE;          /* (a picture with a part missing: none) */
  if ((*d->h264)->Initialize(d->h264, &p) != 0) {
    WelsDestroyDecoder(d->h264);
    d->h264 = NULL;
    *err = "openh264 refused the decoder";
    return -1;
  }
  d->ps_sent = 0;
  d->have = 0;
  return 0;
}

static void h264_stop(struct vdec * d)
{
  if (!d->h264) return;
  (*d->h264)->Uninitialize(d->h264);
  WelsDestroyDecoder(d->h264);
  d->h264 = NULL;
}

static int h264_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err)
{
  size_t at = 0, out = 0, need = n + 4 * (n / 2 + 1) + (d->ps_sent ? 0 : d->ps_len);
  if (need > d->annexb_cap) {
    unsigned char * b = realloc(d->annexb, need);
    if (!b) { *err = "mediad: out of memory"; return -1; }
    d->annexb = b;
    d->annexb_cap = need;
  }
  if (!d->ps_sent && d->ps_len) { memcpy(d->annexb, d->ps, d->ps_len); out = d->ps_len; }
  d->ps_sent = 1;
  /* each NAL unit after a start code (its length's place) */
  while (at + (size_t)d->nal_len <= n) {
    size_t l = 0;
    int i;
    for (i = 0; i < d->nal_len; i++) l = l << 8 | p[at + i];
    at += (size_t)d->nal_len;
    if (l > n - at) { *err = "an H.264 packet's NAL unit cut short"; return -1; }
    memcpy(d->annexb + out, "\0\0\0\1", 4);
    memcpy(d->annexb + out + 4, p + at, l);
    out += 4 + l;
    at += l;
  }
  memset(&d->info, 0, sizeof d->info);
  d->info.uiInBsTimeStamp = (unsigned long long)pts;
  d->dst[0] = d->dst[1] = d->dst[2] = NULL;
  {
    int rv = (*d->h264)->DecodeFrameNoDelay(d->h264, d->annexb, (int)out, d->dst, &d->info);
    if (rv != 0 && d->info.iBufferStatus != 1) {
      *err = "openh264: a packet not decoded";
      return -1;
    }
  }
  d->have = d->info.iBufferStatus == 1;
  return 0;
}

static int h264_receive(struct vdec * d, struct vpicture * pic)
{
  if (!d->have && d->flushing) {                /* (the pictures it holds back to reorder) */
    memset(&d->info, 0, sizeof d->info);
    d->dst[0] = d->dst[1] = d->dst[2] = NULL;
    (*d->h264)->FlushFrame(d->h264, d->dst, &d->info);
    d->have = d->info.iBufferStatus == 1;
    if (!d->have) d->flushing = 0;
  }
  if (!d->have) return 0;
  d->have = 0;
  pic->plane[0] = d->dst[0];
  pic->plane[1] = d->dst[1];
  pic->plane[2] = d->dst[2];
  pic->stride[0] = d->info.UsrData.sSystemBuffer.iStride[0];
  pic->stride[1] = pic->stride[2] = d->info.UsrData.sSystemBuffer.iStride[1];
  pic->width = d->info.UsrData.sSystemBuffer.iWidth;
  pic->height = d->info.UsrData.sSystemBuffer.iHeight;
  pic->xs = pic->ys = 1;                        /* (4:2:0: openh264's only) */
  pic->bt709 = pic->height >= 720;
  pic->full_range = 0;
  pic->pts = (long long)d->info.uiOutYuvTimeStamp;
  return pic->plane[0] && pic->plane[1] && pic->plane[2];
}
#endif

struct vdec * vdec_open(int codec, const unsigned char * config, size_t len, int threads, const char ** err)
{
  struct vdec * d;
  int r;
  /* (VP8, VP9: no configuration; AV1's sequence header comes again in
     its key frames) */
  if (codec != VCODEC_VP8 && codec != VCODEC_VP9 && codec != VCODEC_AV1 && (codec != VCODEC_H264 || !MEDIA_PATENTED)) {
    *err = codec == VCODEC_H264 ? "H.264 is left out of this mediad (MEDIA_PATENTED=0)" : "a video codec mediad does not decode";
    return NULL;
  }
  if (!(d = calloc(1, sizeof *d))) { *err = "mediad: out of memory"; return NULL; }
  d->codec = codec;
  d->threads = threads < 1 ? 1 : threads;
  if (codec == VCODEC_AV1) r = dav1d_start(d, err);
#if MEDIA_PATENTED
  else if (codec == VCODEC_H264) r = avcc(d, config, len) < 0 ? (*err = "mediad: out of memory", -1) : h264_start(d, err);
#endif
  else r = vpx_start(d, err);
  (void)config; (void)len;
  if (r < 0) { vdec_close(d); return NULL; }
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
#if MEDIA_PATENTED
  if (d->codec == VCODEC_H264) return h264_send(d, p, n, pts, err);
#endif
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
#if MEDIA_PATENTED
  if (d->codec == VCODEC_H264) return h264_receive(d, pic);
#endif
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

void vdec_flush(struct vdec * d)
{
#if MEDIA_PATENTED
  if (d->codec == VCODEC_H264 && d->h264) d->flushing = 1;
#endif
  (void)d;
}

void vdec_reset(struct vdec * d)
{
  const char * err;
  if (d->codec == VCODEC_AV1) { dav1d_release(d); dav1d_flush(d->dav1d); return; }
#if MEDIA_PATENTED
  if (d->codec == VCODEC_H264) { h264_stop(d); if (h264_start(d, &err) < 0) d->h264 = NULL; return; }
#endif
  vpx_codec_destroy(&d->vpx);
  if (vpx_start(d, &err) < 0) memset(&d->vpx, 0, sizeof d->vpx);
}

void vdec_close(struct vdec * d)
{
  if (!d) return;
  if (d->codec == VCODEC_AV1) { dav1d_release(d); if (d->dav1d) dav1d_close(&d->dav1d); }
#if MEDIA_PATENTED
  else if (d->codec == VCODEC_H264) { h264_stop(d); free(d->ps); free(d->annexb); }
#endif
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

/* (V3) the same arithmetic as sample()'s, its places and weights found
   once: each column's (luma's and chroma's) for the picture, each row's
   for the row; the loop reads arrays, no bounds to check */
struct col { int x0, x1, ax, cx0, cx1, cax; };

void vpicture_rgb(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch)
{
  /* the matrix (ITU-R BT.601 or BT.709), in 16.16, for Y' 16-235 and
     Cb Cr 16-240 (the studio's range) or 0-255 (full) */
  int ky, kr, kgu, kgv, kb, y0;
  int cw = (pic->width + (1 << pic->xs) - 1) >> pic->xs, ch = (pic->height + (1 << pic->ys) - 1) >> pic->ys;
  int sx, sy, i, j;
  struct col * cols;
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
  /* (each row's work in passes over arrays, which compilers vectorize:
     the two source rows blended (vl, vu, vv: whole rows), then each
     column's blend (ys, us, vs), then the matrix) */
  {
    size_t nw = (size_t)w, need = nw * sizeof *cols + (size_t)(pic->width + 2 * cw) * sizeof(int) + 3 * nw * sizeof(int);
    char * mem = malloc(need);
    int * vl, * vu, * vv, * ys, * us, * vs;
    if (!mem) return;
    cols = (struct col *)mem;
    vl = (int *)(cols + w); vu = vl + pic->width; vv = vu + cw;
    ys = vv + cw; us = ys + w; vs = us + w;
    for (i = 0; i < w; i++) {
      int fx = (i * sx) + sx / 2 - 32768, cfx;
      if (fx < 0) fx = 0;
      cfx = ((fx + 32768) >> pic->xs) - 32768;
      if (cfx < 0) cfx = 0;
      cols[i].x0 = fx >> 16;
      cols[i].ax = (fx >> 8) & 255;
      cols[i].x1 = cols[i].x0 + 1 < pic->width ? cols[i].x0 + 1 : pic->width - 1;
      cols[i].cx0 = cfx >> 16;
      cols[i].cax = (cfx >> 8) & 255;
      cols[i].cx1 = cols[i].cx0 + 1 < cw ? cols[i].cx0 + 1 : cw - 1;
    }
    for (j = 0; j < h; j++) {
      int fy = (j * sy) + sy / 2 - 32768, cfy, ly, lay, lby, cy, cay, cby;
      const unsigned char * l0, * l1, * u0, * u1, * v0, * v1;
      unsigned int * o = out + (size_t)j * pitch;
      if (fy < 0) fy = 0;
      cfy = ((fy + 32768) >> pic->ys) - 32768;
      if (cfy < 0) cfy = 0;
      ly = fy >> 16; lay = (fy >> 8) & 255; lby = 256 - lay;
      cy = cfy >> 16; cay = (cfy >> 8) & 255; cby = 256 - cay;
      l0 = pic->plane[0] + (size_t)ly * pic->stride[0];
      l1 = pic->plane[0] + (size_t)(ly + 1 < pic->height ? ly + 1 : pic->height - 1) * pic->stride[0];
      u0 = pic->plane[1] + (size_t)cy * pic->stride[1];
      u1 = pic->plane[1] + (size_t)(cy + 1 < ch ? cy + 1 : ch - 1) * pic->stride[1];
      v0 = pic->plane[2] + (size_t)cy * pic->stride[2];
      v1 = pic->plane[2] + (size_t)(cy + 1 < ch ? cy + 1 : ch - 1) * pic->stride[2];
      /* the rows blended (the same sums as sample()'s, regrouped) */
      for (i = 0; i < pic->width; i++) vl[i] = l0[i] * lby + l1[i] * lay;
      for (i = 0; i < cw; i++) { vu[i] = u0[i] * cby + u1[i] * cay; vv[i] = v0[i] * cby + v1[i] * cay; }
      /* each column's */
      for (i = 0; i < w; i++) {
        const struct col * c = &cols[i];
        int ax = c->ax, bx = 256 - ax, cax = c->cax, cbx = 256 - cax;
        ys[i] = (vl[c->x0] * bx + vl[c->x1] * ax + 32768) >> 16;
        us[i] = ((vu[c->cx0] * cbx + vu[c->cx1] * cax + 32768) >> 16) - 128;
        vs[i] = ((vv[c->cx0] * cbx + vv[c->cx1] * cax + 32768) >> 16) - 128;
      }
      /* the matrix */
      for (i = 0; i < w; i++) {
        int Y = (ys[i] - y0) * ky, U = us[i], V = vs[i];
        int r = (Y + kr * V + 32768) >> 16, g = (Y + kgu * U + kgv * V + 32768) >> 16, b = (Y + kb * U + 32768) >> 16;
        r = r < 0 ? 0 : r > 255 ? 255 : r;
        g = g < 0 ? 0 : g > 255 ? 255 : g;
        b = b < 0 ? 0 : b > 255 ? 255 : b;
        o[i] = (unsigned int)(r << 16 | g << 8 | b);
      }
    }
    free(mem);
  }
}
