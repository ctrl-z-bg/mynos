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
 * H.264 goes to a hardware decoder when a driver offers one (decode/1,
 * decode1.h: a Raspberry Pi's VideoCore through vchiqd, a Radeon's UVD
 * through gpud's UVD module; in MyNOS only, not the host's mediatool) and it
 * takes the stream (its size, profile and level): the same Annex B
 * packets, the pictures in a ring of slots shared with the driver, I420
 * or NV12 (its chroma made two planes here). openh264 otherwise, and from
 * the moment the driver fails, mid-stream too: an error, a request not
 * answered in 2 s, no picture for 48 packets, the driver gone. The packets
 * since the last IDR are kept (up to 300, 16 MB) and decoded again by
 * openh264, the pictures already shown left out: the video goes on where
 * it was; past the bound, from the next key frame (MEDIA_HW=0, or
 * vcodec_hw(0): openh264 always). HEVC the same way under its own name
 * (decode-hevc/1: a Raspberry Pi 4's and 5's block, through hevcd), but
 * without a decoder of ours after it: not played where no driver is. MEDIA_PATENTED=0 leaves it all out
 * (choice 9).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <stdint.h>
#include <unistd.h>
#include <time.h>
#include <pthread.h>
#include "media.h"
#include "vcodec.h"
#include "vpx/vpx_decoder.h"
#include "vpx/vp8dx.h"
#include "dav1d/dav1d.h"
#if MEDIA_PATENTED
#include <stdbool.h>
#include "codec_api.h"
#endif
#if MEDIA_PATENTED && defined(MEDIA_MYNOS)
#define MEDIA_HW 1
#include <mynos.h>
#include <mynos_registry.h>
#include <mynos_wire.h>
#include "decode1.h"
#else
#define MEDIA_HW 0
#endif

struct vdec {
  int codec, threads;
  void * cookie;                /* the caller's, for its buffers (vcodec_buffers) */
  int rw, rh;                   /* (raw: the pictures' size) */
  const unsigned char * raw;    /* (raw: the packet given, until received) */
  vpx_codec_ctx_t vpx;
  vpx_codec_iter_t iter;
  long long pts;                /* the last packet's */
  Dav1dContext * dav1d;
  Dav1dPicture pic;             /* the last given out (held until the next) */
  int held;
  Dav1dPicture q[16];           /* (frame threads) pictures taken out to send more, not given out yet */
  int qn;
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
#if MEDIA_PATENTED
  long long skip_upto;          /* (after a hardware decoder failed: its pictures up to this time shown already) */
  int skipping;
  /* openh264's pictures while the packets since the IDR were decoded
     again (one send after another): copies, given out first */
  struct { unsigned char * b; struct vpicture pic; } st[8];
  int st_n, st_out;             /* kept; given out (the last one's buffer held until the next receive) */
#endif
#if MEDIA_HW
  int hw, hw_ch;                /* a driver's decoder (decode/1), its channel */
  unsigned char * hw_mem, * hw_ring;
  size_t hw_slot;               /* a slot's bytes */
  int hw_layout, hw_slots;      /* its pictures' layout (D1_I420, D1_NV12), the ring's slots */
  long long hw_pts, hw_step;    /* the last picture's time, the step between two */
  int hw_quiet;                 /* packets sent since its last picture */
  long long hw_since;           /* the first of them sent (ms) */
  unsigned char * hw_uv;        /* (NV12: the chroma as two planes) */
  size_t hw_uv_cap;
  char hw_name[48];             /* its name (the open's reply; vchiqd's: the VideoCore) */
  char hw_err[200];
  /* the packets since the last IDR, as given (for openh264 if it fails) */
  struct { unsigned char * p; size_t n; long long pts; } * gop;
  int gop_n, gop_cap, gop_lost;
  size_t gop_bytes;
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
  case VCODEC_HEVC: return "hevc";
  case VCODEC_RAW: return "raw";
  default: return "none";
  }
}

/* ---- the decoders' frame buffers from the caller (vcodec_buffers) ---- */

static const struct vbuf_ops * buf_ops;

void vcodec_buffers(const struct vbuf_ops * ops) { buf_ops = ops; }
void vdec_set_cookie(struct vdec * d, void * cookie) { if (d) d->cookie = cookie; }

/* libvpx's (VP9): the caller's buffer, else calloc's, its handle the
   address tagged (bit 0). Never a NULL priv: libvpx gives back only the
   buffers whose priv is set (vp9_decoder.h's decrease_ref_count; a NULL
   one it takes for its own), and calloc's were never freed: 1.6 MB a
   720p picture, gigabytes in minutes of a VP9 without a layer
   (mynos-s3ui) */
static int vpx_get(void * priv, size_t min_size, vpx_codec_frame_buffer_t * fb)
{
  struct vdec * d = priv;
  void * h = NULL, * p = buf_ops ? buf_ops->get(d->cookie, min_size, &h) : NULL;
  if (!p) {
    if (!(p = calloc(1, min_size))) return -1;
    h = (void *)((uintptr_t)p | 1);
  }
  fb->data = p;
  fb->size = min_size;
  fb->priv = h;
  return 0;
}

static int vpx_put(void * priv, vpx_codec_frame_buffer_t * fb)
{
  struct vdec * d = priv;
  if (!fb->priv) return 0;
  if ((uintptr_t)fb->priv & 1) free((void *)((uintptr_t)fb->priv & ~(uintptr_t)1));
  else buf_ops->put(d->cookie, fb->priv);
  fb->priv = NULL;
  return 0;
}

/* dav1d's (AV1): as its own allocator lays a picture out (picture.c's
   dav1d_default_picture_alloc); the caller's buffer at 8 bits 4:2:0, else
   posix_memalign's (its handle tagged: bit 0) */
static int dav_alloc(Dav1dPicture * p, void * cookie)
{
  struct vdec * d = cookie;
  int hbd = p->p.bpc > 8, aw = (p->p.w + 127) & ~127, ah = (p->p.h + 127) & ~127;
  int chroma = p->p.layout != DAV1D_PIXEL_LAYOUT_I400, sv = p->p.layout == DAV1D_PIXEL_LAYOUT_I420,
      sh = p->p.layout != DAV1D_PIXEL_LAYOUT_I444;
  ptrdiff_t ys = (ptrdiff_t)aw << hbd, uvs = chroma ? ys >> sh : 0;
  size_t ysz, uvsz, total;
  void * h = NULL, * buf = NULL;
  if (!(ys & 1023)) ys += DAV1D_PICTURE_ALIGNMENT;
  if (chroma && !(uvs & 1023)) uvs += DAV1D_PICTURE_ALIGNMENT;
  ysz = (size_t)ys * (size_t)ah;
  uvsz = (size_t)uvs * (size_t)(ah >> sv);
  total = ysz + 2 * uvsz + DAV1D_PICTURE_ALIGNMENT;
  if (buf_ops && !hbd && p->p.layout == DAV1D_PIXEL_LAYOUT_I420) buf = buf_ops->get(d->cookie, total, &h);
  if (!buf) {
    if (posix_memalign(&buf, DAV1D_PICTURE_ALIGNMENT, total) != 0) return DAV1D_ERR(ENOMEM);
    h = (void *)((uintptr_t)buf | 1);
  }
  p->stride[0] = ys;
  p->stride[1] = uvs;
  p->allocator_data = h;
  p->data[0] = buf;
  p->data[1] = chroma ? (unsigned char *)buf + ysz : NULL;
  p->data[2] = chroma ? (unsigned char *)buf + ysz + uvsz : NULL;
  return 0;
}

static void dav_release(Dav1dPicture * p, void * cookie)
{
  struct vdec * d = cookie;
  uintptr_t h = (uintptr_t)p->allocator_data;
  if (h & 1) free((void *)(h & ~(uintptr_t)1));
  else if (h) buf_ops->put(d->cookie, (void *)h);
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
  /* (VP9: its frame buffers the caller's, if it gives them; VP8 cannot) */
  if (buf_ops && d->codec == VCODEC_VP9)
    vpx_codec_set_frame_buffer_functions(&d->vpx, vpx_get, vpx_put, d);
  d->iter = NULL;
  return 0;
}

static int dav1d_start(struct vdec * d, const char ** err)
{
  Dav1dSettings s;
  dav1d_default_settings(&s);
  s.n_threads = d->threads;
  /* one thread: a picture out for each packet in; more: frames decoded
     in parallel (dav1d's own delay, about the threads' square root), the
     pictures it hands back meanwhile kept in order (q) */
  s.max_frame_delay = d->threads > 1 ? 0 : 1;
  s.logger.callback = NULL;
  if (buf_ops) {                                /* (its pictures in the caller's buffers) */
    s.allocator.cookie = d;
    s.allocator.alloc_picture_callback = dav_alloc;
    s.allocator.release_picture_callback = dav_release;
  }
  if (dav1d_open(&d->dav1d, &s) < 0) { *err = "dav1d refused the decoder"; return -1; }
  return 0;
}

static void dav1d_release(struct vdec * d)
{
  if (d->held) { dav1d_picture_unref(&d->pic); d->held = 0; }
}

static void dav1d_drop_queue(struct vdec * d)
{
  while (d->qn > 0) dav1d_picture_unref(&d->q[--d->qn]);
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

/* hvcC (ISO/IEC 14496-15, 8.3.3.1): the length fields' size, the VPS, SPS
   and PPS as Annex B: 0, -1 with *err */
static int hvcc(struct vdec * d, const unsigned char * c, size_t n, const char ** err)
{
  size_t at = 23, cap = n * 2 + 16;
  int i, k, arrays;
  d->nal_len = 4;
  if (!c || n < 23) return 0;                   /* (none: they are in its packets) */
  if ((c[16] & 3) != 1 || (c[17] & 7) > 2 || (c[18] & 7) > 2) { *err = "HEVC other than 4:2:0 at 8 or 10 bits"; return -1; }
  d->nal_len = (c[21] & 3) + 1;
  if (!(d->ps = malloc(cap))) { *err = "mediad: out of memory"; return -1; }
  for (arrays = c[22], k = 0; k < arrays && at + 3 <= n; k++) {
    int count = c[at + 1] << 8 | c[at + 2];
    at += 3;
    for (i = 0; i < count && at + 2 <= n; i++) {
      size_t l = (size_t)c[at] << 8 | c[at + 1];
      at += 2;
      if (l > n - at || d->ps_len + 4 + l > cap) return 0;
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

/* a packet made Annex B's in d->annexb (avcC's SPS and PPS before the
   first): its bytes, or -1 */
static long h264_annexb(struct vdec * d, const unsigned char * p, size_t n, const char ** err)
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
  if (d->nal_len == 0) {                        /* (vdec_annexb: already Annex B) */
    memcpy(d->annexb + out, p, n);
    return (long)(out + n);
  }
  /* each NAL unit after a start code (its length's place) */
  while (at + (size_t)d->nal_len <= n) {
    size_t l = 0;
    int i;
    for (i = 0; i < d->nal_len; i++) l = l << 8 | p[at + i];
    at += (size_t)d->nal_len;
    if (l > n - at) { *err = "a packet's NAL unit cut short"; return -1; }
    memcpy(d->annexb + out, "\0\0\0\1", 4);
    memcpy(d->annexb + out + 4, p + at, l);
    out += 4 + l;
    at += l;
  }
  return (long)out;
}

static int h264_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err)
{
  long out = h264_annexb(d, p, n, err);
  if (out < 0) return -1;
  memset(&d->info, 0, sizeof d->info);
  d->info.uiInBsTimeStamp = (unsigned long long)pts;
  d->dst[0] = d->dst[1] = d->dst[2] = NULL;
  {
    int rv;
    if (!d->h264) { *err = "openh264: no decoder"; return -1; }
    rv = (*d->h264)->DecodeFrameNoDelay(d->h264, d->annexb, (int)out, d->dst, &d->info);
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

static int hw_mode = 1;                        /* vcodec_hw: 0 never, 1 if offered, 2 only */
void vcodec_hw(int mode) { hw_mode = mode; }
#if !MEDIA_HW
int vcodec_hevc(void) { return 0; }
int vcodec_hw_video(struct vcodec_hwcaps * out, int max) { (void)out; (void)max; return 0; }
#endif

#if MEDIA_HW
int vcodec_hevc(void)
{
  const char * e = getenv("MEDIA_HW");
  return hw_mode != 0 && !(e && !strcmp(e, "0")) && mynos_registryLookUp(D1_SERVICE_HEVC) >= 0;
}

/* a driver's caps (decode/1's caps, at its port): its codecs into out,
   up to max; their number (a driver without caps, or silent: none) */
static int hw_ask_caps(int port, struct vcodec_hwcaps * out, int max)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m = NULL;
  char name[64], codecs[64], * p, * save = NULL;
  long long mw, mh, prof, rate = 0;
  int ch, n = 0;
  if ((ch = mynos_connectToPort(port)) < 0) return 0;
  wire_writer_init(&w);
  wire_put_cstring(&w, D1_SERVICE);
  wire_put_int(&w, D1_CAPS);
  if (w.error || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &m, 0, 1000) < 0) {
    wire_writer_free(&w);
    mynos_freeChannel(ch);
    return 0;
  }
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  wire_reader_init(&r, m->start, m->size);
  if (wire_get_int(&r) != 0) { mynos_freeMsg(&m); return 0; }
  wire_get_cstring(&r, name, sizeof name);
  wire_get_cstring(&r, codecs, sizeof codecs);
  mw = wire_get_int(&r);
  mh = wire_get_int(&r);
  prof = wire_get_int(&r);
  (void)wire_get_int(&r);                       /* (its layouts) */
  if (!r.error && !wire_at_end(&r)) rate = wire_get_int(&r);      /* (a driver older than the rate: none) */
  mynos_freeMsg(&m);
  if (r.error) return 0;
  for (p = strtok_r(codecs, ", ", &save); p && n < max; p = strtok_r(NULL, ", ", &save)) {
    struct vcodec_hwcaps * c = &out[n++];
    snprintf(c->codec, sizeof c->codec, "%s", p);
    c->width = (int)mw;
    c->height = (int)mh;
    c->profiles = (int)prof;
    c->rate = rate < 0 ? 0 : rate;
  }
  return n;
}

int vcodec_hw_video(struct vcodec_hwcaps * out, int max)
{
  static const char * const names[2] = { D1_SERVICE, D1_SERVICE_HEVC };
  const char * e = getenv("MEDIA_HW");
  int i, n = 0;
  if (hw_mode == 0 || (e && !strcmp(e, "0"))) return 0;
  for (i = 0; i < 2 && n < max; i++) {
    int port = mynos_registryLookUp(names[i]);
    if (port >= 0) n += hw_ask_caps(port, out + n, max - n);
  }
  return n;
}

/* ---- H.264 and HEVC on a driver's decoder: decode/1 (decode1.h) ---- */

#define HW_WAIT_MS   2000                       /* a request's answer, at most */
#define HW_QUIET_MAX 48                         /* packets without a picture, */
#define HW_QUIET_MS  1500                       /* and this long: it failed */
#define GOP_MAX      300                        /* packets kept since the last IDR */
#define GOP_BYTES    (16u << 20)

static long long hw_now(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

/* a request (its kind, then a's arguments), its reply read into r (*m:
   the caller frees it): 0; -1 with *err (its error); -2 (no answer: the
   driver gone or hung); with ring, that memory shared after the request */
static int hw_call(struct vdec * d, int kind, wire_writer * a, wire_reader * r, mynos_msg_t ** m,
                   const void * ring, size_t ring_len, int wait_ms, const char ** err)
{
  wire_writer w;
  int bad;
  *m = NULL;
  wire_writer_init(&w);
  wire_put_cstring(&w, D1_SERVICE);
  wire_put_int(&w, kind);
  if (a && a->len) {
    if (w.len + a->len > w.cap) {
      char * b = realloc(w.buf, w.len + a->len);
      if (!b) w.error = 1; else { w.buf = b; w.cap = w.len + a->len; }
    }
    if (!w.error) { memcpy(w.buf + w.len, a->buf, a->len); w.len += a->len; }
  }
  bad = w.error || (a && a->error);
  if (!bad && (mynos_send(d->hw_ch, w.buf, w.len, 0) < 0 ||
               (ring && mynos_send(d->hw_ch, (void *)ring, (unsigned int)ring_len, MYNOS_IPC_SHARED) < 0) ||
               mynos_recv(d->hw_ch, m, 0, (unsigned int)wait_ms) < 0)) {
    wire_writer_free(&w);
    *m = NULL;
    snprintf(d->hw_err, sizeof d->hw_err, "%s: no answer in %d ms", d->hw_name, wait_ms);
    *err = d->hw_err;
    return -2;
  }
  wire_writer_free(&w);
  if (bad) { *err = "mediad: out of memory"; return -1; }
  wire_reader_init(r, (*m)->start, (*m)->size);
  if (wire_get_int(r) != 0) {
    wire_get_cstring(r, d->hw_err, sizeof d->hw_err);
    *err = d->hw_err;
    mynos_freeMsg(m);
    return -1;
  }
  return 0;
}

static void gop_clear(struct vdec * d)
{
  int i;
  for (i = 0; i < d->gop_n; i++) free(d->gop[i].p);
  d->gop_n = 0;
  d->gop_bytes = 0;
}

/* the driver's session let go: its channel, the ring (a request of
   close first, if it still answers) */
static void hw_drop(struct vdec * d, int say_close)
{
  wire_reader r;
  mynos_msg_t * m;
  const char * err;
  if (!d->hw) return;
  if (say_close && hw_call(d, D1_CLOSE, NULL, &r, &m, NULL, 0, HW_WAIT_MS, &err) == 0) mynos_freeMsg(&m);
  mynos_freeChannel(d->hw_ch);
  free(d->hw_mem);
  d->hw = 0;
  d->hw_mem = d->hw_ring = NULL;
}

static void hw_close(struct vdec * d)
{
  hw_drop(d, 1);
  gop_clear(d);
  free(d->gop);
  d->gop = NULL;
  d->gop_cap = 0;
  free(d->hw_uv);
  d->hw_uv = NULL;
  d->hw_uv_cap = 0;
}

/* a driver's decoder for this stream, if one is registered and takes it:
   0, or -1 (H.264: openh264 then; HEVC: not played, *why) */
static int hw_open(struct vdec * d, int whom, int w, int h, const unsigned char * config, size_t len, const char ** why)
{
  const char * e = getenv("MEDIA_HW"), * err;
  const int hevc = d->codec == VCODEC_HEVC;
  const char * name = hevc ? "HEVC" : "H.264", * without = hevc ? "not played" : "in software";
  static char said[240];
  wire_writer a;
  wire_reader r;
  mynos_msg_t * m;
  long long slot;
  size_t ring_len;
  int port, rc, profile = 0, level = 0;
  if (hw_mode == 0 || (e && !strcmp(e, "0")) || w <= 0 || h <= 0) return -1;
  if ((port = mynos_registryLookUp(hevc ? D1_SERVICE_HEVC : D1_SERVICE)) < 0) return -1;     /* (no driver offers one) */
  if ((d->hw_ch = mynos_connectToPort(port)) < 0) return -1;
  d->hw = 1;
  snprintf(d->hw_name, sizeof d->hw_name, "the hardware decoder");
  if (hevc) { if (config && len >= 23) { profile = config[1] & 31; level = config[12]; } }
  else if (config && len >= 4 && config[0] == 1) { profile = config[1]; level = config[3]; }
  wire_writer_init(&a);
  wire_put_int(&a, w);
  wire_put_int(&a, h);
  wire_put_cstring(&a, hevc ? "hevc" : "h264");
  wire_put_int(&a, profile);
  wire_put_int(&a, level);
  wire_put_int(&a, 1 << D1_I420 | 1 << D1_NV12);
  wire_put_int(&a, whom);
  rc = hw_call(d, D1_OPEN, &a, &r, &m, NULL, 0, 5000, &err);
  wire_writer_free(&a);
  if (rc < 0) {
    mynos_log("mediad: %s %dx%d %s: %s\n", name, w, h, without, err);
    snprintf(said, sizeof said, "%s: %s", name, err);
    *why = said;
    mynos_freeChannel(d->hw_ch);
    d->hw = 0;
    return -1;
  }
  slot = wire_get_int(&r);
  /* (vchiqd's reply ends there: I420, 4 slots, the VideoCore) */
  d->hw_layout = D1_I420;
  d->hw_slots = 4;
  snprintf(d->hw_name, sizeof d->hw_name, "the VideoCore");
  if (!wire_at_end(&r)) {
    int layout = (int)wire_get_int(&r), slots = (int)wire_get_int(&r);
    char name[48];
    wire_get_cstring(&r, name, sizeof name);
    if (!r.error) {
      d->hw_layout = layout;
      d->hw_slots = slots < 2 ? 2 : slots > D1_SLOTS_MAX ? D1_SLOTS_MAX : slots;
      snprintf(d->hw_name, sizeof d->hw_name, "%s", name);
    }
  }
  mynos_freeMsg(&m);
  if (slot <= 0 || slot > (64 << 20) || (d->hw_layout != D1_I420 && d->hw_layout != D1_NV12)) { hw_close(d); return -1; }
  /* the ring: whole pages of its own (the pages are what is shared) */
  d->hw_slot = (size_t)slot;
  ring_len = ((size_t)d->hw_slots * d->hw_slot + 4095) & ~(size_t)4095;
  if (!(d->hw_mem = malloc(ring_len + 4096))) { hw_close(d); return -1; }
  d->hw_ring = (unsigned char *)(((unsigned long)d->hw_mem + 4095) & ~4095UL);
  wire_writer_init(&a);
  wire_put_int(&a, d->hw_slots);
  rc = hw_call(d, D1_RING, &a, &r, &m, d->hw_ring, ring_len, HW_WAIT_MS, &err);
  wire_writer_free(&a);
  if (rc < 0) { mynos_log("mediad: %s %s: %s\n", name, without, err); hw_close(d); return -1; }
  mynos_freeMsg(&m);
  d->hw_pts = -1;
  d->hw_step = 33333;
  d->hw_quiet = 0;
  d->gop_lost = 1;                              /* (until the first IDR) */
  mynos_log("mediad: %s %dx%d on %s (%s pictures, %d slots)\n", name, w, h, d->hw_name,
            d->hw_layout == D1_NV12 ? "NV12" : "I420", d->hw_slots);
  return 0;
}

/* a packet's NAL units (as given: lengths before them, or Annex B): 1 if
   one is an IDR's slice */
static int has_idr(const struct vdec * d, const unsigned char * p, size_t n)
{
  size_t at = 0;
  if (d->nal_len == 0) {                        /* (Annex B) */
    for (at = 0; at + 3 < n; at++)
      if (p[at] == 0 && p[at + 1] == 0 && p[at + 2] == 1 && (p[at + 3] & 31) == 5) return 1;
    return 0;
  }
  while (at + (size_t)d->nal_len < n) {
    size_t l = 0;
    int i;
    for (i = 0; i < d->nal_len; i++) l = l << 8 | p[at + i];
    at += (size_t)d->nal_len;
    if (l > n - at || l == 0) return 0;
    if ((p[at] & 31) == 5) return 1;
    at += l;
  }
  return 0;
}

/* a packet kept for openh264, in case the driver fails before the next IDR */
static void gop_keep(struct vdec * d, const unsigned char * p, size_t n, long long pts)
{
  if (has_idr(d, p, n)) { gop_clear(d); d->gop_lost = 0; }
  if (d->gop_lost) return;
  if (d->gop_n == GOP_MAX || d->gop_bytes + n > GOP_BYTES) { gop_clear(d); d->gop_lost = 1; return; }
  if (d->gop_n == d->gop_cap) {
    int cap = d->gop_cap ? d->gop_cap * 2 : 32;
    void * g = realloc(d->gop, (size_t)cap * sizeof *d->gop);
    if (!g) { gop_clear(d); d->gop_lost = 1; return; }
    d->gop = g;
    d->gop_cap = cap;
  }
  if (!(d->gop[d->gop_n].p = malloc(n))) { gop_clear(d); d->gop_lost = 1; return; }
  memcpy(d->gop[d->gop_n].p, p, n);
  d->gop[d->gop_n].n = n;
  d->gop[d->gop_n].pts = pts;
  d->gop_n++;
  d->gop_bytes += n;
}

/* a copy of a picture of openh264's, given out before its next ones */
static void stash(struct vdec * d, const struct vpicture * pic)
{
  int cw = (pic->width + 1) / 2, ch = (pic->height + 1) / 2, y;
  unsigned char * b, * o;
  if (d->st_n == (int)(sizeof d->st / sizeof d->st[0])) return;
  if (!(b = malloc((size_t)pic->width * pic->height + 2 * (size_t)cw * ch))) return;
  o = b;
  for (y = 0; y < pic->height; y++, o += pic->width) memcpy(o, pic->plane[0] + (size_t)y * pic->stride[0], (size_t)pic->width);
  for (y = 0; y < ch; y++, o += cw) memcpy(o, pic->plane[1] + (size_t)y * pic->stride[1], (size_t)cw);
  for (y = 0; y < ch; y++, o += cw) memcpy(o, pic->plane[2] + (size_t)y * pic->stride[2], (size_t)cw);
  d->st[d->st_n].b = b;
  d->st[d->st_n].pic = *pic;
  d->st[d->st_n].pic.plane[0] = b;
  d->st[d->st_n].pic.plane[1] = b + (size_t)pic->width * pic->height;
  d->st[d->st_n].pic.plane[2] = d->st[d->st_n].pic.plane[1] + (size_t)cw * ch;
  d->st[d->st_n].pic.stride[0] = pic->width;
  d->st[d->st_n].pic.stride[1] = d->st[d->st_n].pic.stride[2] = cw;
  d->st_n++;
}

/* the driver failed: openh264 from here, the packets since the IDR
   decoded again (their pictures already shown left out): 0; -1 if they
   were not kept (openh264 from the next key frame) */
static int hw_fail(struct vdec * d, const char * why, int answered)
{
  const char * err;
  int i, n = d->gop_n, kept = !d->gop_lost, flushing = d->flushing;
  if (d->codec == VCODEC_HEVC) {                /* (nothing of ours decodes it) */
    mynos_log("mediad: %s failed (%s): HEVC no longer played\n", d->hw_name, why);
    hw_drop(d, answered);
    d->flushing = 0;
    return -1;
  }
  mynos_log("mediad: %s failed (%s): H.264 in software from here%s\n", d->hw_name, why,
            kept ? ", the packets since the key frame again" : ", from the next key frame");
  hw_drop(d, answered);
  d->ps_sent = 0;
  d->flushing = 0;
  if (h264_start(d, &err) < 0) { d->h264 = NULL; gop_clear(d); return -1; }
  d->skip_upto = d->hw_pts;                     /* (shown already) */
  d->skipping = d->hw_pts >= 0;
  if (!kept) { gop_clear(d); return -1; }
  for (i = 0; i < n; i++) {
    const char * e2;
    struct vpicture pic;
    if (h264_send(d, d->gop[i].p, d->gop[i].n, d->gop[i].pts, &e2) < 0) continue;
    /* (a picture not shown yet: kept, the next send would write over it) */
    if (i + 1 < n && h264_receive(d, &pic) && pic.pts > d->skip_upto) stash(d, &pic);
  }
  gop_clear(d);
  d->flushing = flushing;                       /* (the stream's end: openh264's last ones too) */
  return 0;
}

static int hw_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err)
{
  long out;
  wire_writer a;
  wire_reader r;
  mynos_msg_t * m;
  int rc;
  if (d->codec == VCODEC_H264) gop_keep(d, p, n, pts);
  if ((out = h264_annexb(d, p, n, err)) < 0) return -1;
  wire_writer_init(&a);
  wire_put_int(&a, pts);
  wire_put_string(&a, d->annexb, (unsigned int)out);
  rc = hw_call(d, D1_SEND, &a, &r, &m, NULL, 0, HW_WAIT_MS, err);
  wire_writer_free(&a);
  if (rc == 0) {
    mynos_freeMsg(&m);
    if (d->codec == VCODEC_HEVC) return 0;
    /* (a client may send faster than any decoder decodes: the packets
       count only once time has passed too, and the sends slow down) */
    if (d->hw_quiet++ == 0) d->hw_since = hw_now();
    if (d->hw_quiet <= HW_QUIET_MAX) return 0;
    if (hw_now() - d->hw_since < HW_QUIET_MS) { mynos_sleep(50000); return 0; }
    *err = "no picture for 48 packets";
    rc = -1;
  }
  /* (the packet failed is the last one kept: decoded again with the others) */
  if (hw_fail(d, *err, rc == -1) == 0) return 0;
  *err = d->codec == VCODEC_HEVC ? "the hardware decoder failed" : "the hardware decoder failed: from the next key frame in software";
  return -1;
}

/* NV12's chroma (interleaved) as two planes, into hw_uv */
static int nv12_split(struct vdec * d, const unsigned char * uv, int pitch, int w, int h, struct vpicture * pic)
{
  int cw = (w + 1) / 2, ch = (h + 1) / 2, x, y;
  size_t need = (size_t)cw * ch * 2;
  unsigned char * u, * v;
  if (need > d->hw_uv_cap) {
    unsigned char * b = realloc(d->hw_uv, need);
    if (!b) return -1;
    d->hw_uv = b;
    d->hw_uv_cap = need;
  }
  u = d->hw_uv;
  v = d->hw_uv + (size_t)cw * ch;
  for (y = 0; y < ch; y++) {
    const unsigned char * s = uv + (size_t)y * pitch;
    unsigned char * du = u + (size_t)y * cw, * dv = v + (size_t)y * cw;
    for (x = 0; x < cw; x++) { du[x] = s[2 * x]; dv[x] = s[2 * x + 1]; }
  }
  pic->plane[1] = u;
  pic->plane[2] = v;
  pic->stride[1] = pic->stride[2] = cw;
  return 0;
}

static int h264_receive_after(struct vdec * d, struct vpicture * pic);

static int hw_receive(struct vdec * d, struct vpicture * pic)
{
  wire_writer a;
  wire_reader r;
  mynos_msg_t * m;
  const char * err;
  long long v[10];
  int rc, i;
  wire_writer_init(&a);
  wire_put_bool(&a, d->flushing);
  rc = hw_call(d, D1_RECEIVE, &a, &r, &m, NULL, 0, HW_WAIT_MS, &err);
  wire_writer_free(&a);
  if (rc < 0) {
    if (hw_fail(d, err, rc == -1) == 0) return h264_receive_after(d, pic);
    return 0;
  }
  if (!wire_get_bool(&r)) {
    mynos_freeMsg(&m);
    /* (the end, and still none for all those packets: it failed) */
    if (d->flushing && d->hw_quiet > HW_QUIET_MAX && hw_fail(d, "no picture for 48 packets", 1) == 0)
      return h264_receive_after(d, pic);
    d->flushing = 0;                            /* (flushing: all out) */
    return 0;
  }
  for (i = 0; i < 10; i++) v[i] = wire_get_int(&r);
  mynos_freeMsg(&m);
  if (r.error || v[0] < 0 || v[0] >= d->hw_slots || v[2] <= 0 || v[3] <= 0) return 0;
  for (i = 4; i < 7; i++) if (v[i] < 0 || (size_t)v[i] >= d->hw_slot) return 0;
  d->hw_quiet = 0;
  pic->plane[0] = d->hw_ring + (size_t)v[0] * d->hw_slot + v[4];
  pic->stride[0] = (int)v[7];
  pic->width = (int)v[2];
  pic->height = (int)v[3];
  if (d->hw_layout == D1_NV12) {
    if (nv12_split(d, d->hw_ring + (size_t)v[0] * d->hw_slot + v[5], (int)v[8], pic->width, pic->height, pic) < 0) return 0;
  } else {
    pic->plane[1] = d->hw_ring + (size_t)v[0] * d->hw_slot + v[5];
    pic->plane[2] = d->hw_ring + (size_t)v[0] * d->hw_slot + v[6];
    pic->stride[1] = (int)v[8];
    pic->stride[2] = (int)v[9];
  }
  pic->xs = pic->ys = 1;
  pic->bt709 = pic->height >= 720;
  pic->full_range = 0;
  /* (a picture without a time, the decoder's: a step after the last) */
  if (v[1] == (long long)(1ULL << 63)) v[1] = d->hw_pts >= 0 ? d->hw_pts + d->hw_step : 0;
  else if (d->hw_pts >= 0 && v[1] > d->hw_pts && v[1] - d->hw_pts < 1000000) d->hw_step = v[1] - d->hw_pts;
  d->hw_pts = v[1];
  pic->pts = v[1];
  return 1;
}

/* 0: done; -1: it failed (openh264 now) */
static int hw_simple(struct vdec * d, int kind)
{
  wire_reader r;
  mynos_msg_t * m;
  const char * err;
  int rc = hw_call(d, kind, NULL, &r, &m, NULL, 0, HW_WAIT_MS, &err);
  if (rc == 0) { mynos_freeMsg(&m); return 0; }
  hw_fail(d, err, rc == -1);
  return -1;
}
#endif

#if MEDIA_PATENTED
static void stash_clear(struct vdec * d)
{
  int i;
  for (i = 0; i < d->st_n; i++) free(d->st[i].b);
  d->st_n = d->st_out = 0;
}

/* openh264's next picture, those a failed driver showed already left out,
   those kept while its packets were decoded again first */
static int h264_receive_after(struct vdec * d, struct vpicture * pic)
{
  if (d->st_n) {
    if (d->st_out < d->st_n) { *pic = d->st[d->st_out++].pic; d->skip_upto = pic->pts; return 1; }
    stash_clear(d);                             /* (all given out: the last one's buffer no longer read) */
  }
  while (d->h264 && h264_receive(d, pic)) {
    if (d->skipping && pic->pts <= d->skip_upto) continue;
    d->skipping = 0;
    return 1;
  }
  return 0;
}
#endif

struct vdec * vdec_open(int codec, const unsigned char * config, size_t len, int width, int height, int threads,
                        int whom, const char ** err)
{
  struct vdec * d;
  const char * why = NULL;                      /* (why no driver's decoder) */
  int r;
  /* (VP8, VP9: no configuration; AV1's sequence header comes again in
     its key frames) */
  (void)whom;                                   /* (no hardware in this build) */
  if (codec == VCODEC_RAW) {                    /* (a camera's: pictures as they are) */
    if (width < 2 || height < 2 || (width | height) & 1) { *err = "raw video: an odd size"; return NULL; }
    if (!(d = calloc(1, sizeof *d))) { *err = "mediad: out of memory"; return NULL; }
    d->codec = codec; d->rw = width; d->rh = height; d->threads = 1;
    return d;
  }
  if (codec != VCODEC_VP8 && codec != VCODEC_VP9 && codec != VCODEC_AV1 &&
      ((codec != VCODEC_H264 && codec != VCODEC_HEVC) || !MEDIA_PATENTED)) {
    *err = codec == VCODEC_H264 ? "H.264 is left out of this mediad (MEDIA_PATENTED=0)" : "a video codec mediad does not decode";
    return NULL;
  }
  if (!(d = calloc(1, sizeof *d))) { *err = "mediad: out of memory"; return NULL; }
  d->codec = codec;
  d->threads = threads < 1 ? 1 : threads;
  if (codec == VCODEC_AV1) r = dav1d_start(d, err);
#if MEDIA_PATENTED
  else if (codec == VCODEC_H264) {
    if (avcc(d, config, len) < 0) { *err = "mediad: out of memory"; r = -1; }
#if MEDIA_HW
    else if (hw_open(d, whom, width, height, config, len, &why) == 0) r = 0;
#endif
    else if (hw_mode == 2) { *err = "no hardware decoder takes this stream (vcodec_hw(2))"; r = -1; }
    else r = h264_start(d, err);
  }
  else if (codec == VCODEC_HEVC) {
    why = "HEVC: no decoder for it on this machine";
    r = hvcc(d, config, len, err);
#if MEDIA_HW
    if (r == 0 && hw_open(d, whom, width, height, config, len, &why) < 0) { *err = why; r = -1; }
#else
    if (r == 0) { *err = why; r = -1; }
#endif
  }
#endif
  else r = vpx_start(d, err);
  (void)config; (void)len; (void)width; (void)height;
  (void)why;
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
  /* (all of it taken: a picture the decoder must hand back first is kept
     for vdec_receive, in its order; only beyond the queue's room is one
     not shown) */
  while (data.sz > 0) {
    r = dav1d_send_data(d->dav1d, &data);
    if (r == DAV1D_ERR(EAGAIN)) {
      Dav1dPicture pic;
      memset(&pic, 0, sizeof pic);
      if (dav1d_get_picture(d->dav1d, &pic) == 0) {
        if (d->qn < (int)(sizeof d->q / sizeof d->q[0])) d->q[d->qn++] = pic;
        else dav1d_picture_unref(&pic);
      }
      continue;
    }
    if (r < 0) { dav1d_data_unref(&data); *err = "dav1d: a corrupt packet"; return -1; }
  }
  return 0;
}

int vdec_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err)
{
  if (!d) { *err = "no decoder"; return -1; }
  if (d->codec == VCODEC_RAW) {
    if (n < (size_t)d->rw * d->rh * 3 / 2) { *err = "raw video: a short picture"; return -1; }
    d->raw = p;
    d->pts = pts;
    return 0;
  }
  if (d->codec == VCODEC_AV1) return av1_send(d, p, n, pts, err);
#if MEDIA_PATENTED
#if MEDIA_HW
  if (d->hw) return hw_send(d, p, n, pts, err);
#endif
  if (d->codec == VCODEC_HEVC) { *err = "the hardware decoder failed"; return -1; }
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
  if (d->qn > 0) {                              /* (the pictures kept while sending: first) */
    d->pic = d->q[0];
    memmove(d->q, d->q + 1, (size_t)--d->qn * sizeof d->q[0]);
  }
  else if (dav1d_get_picture(d->dav1d, &d->pic) < 0) return 0;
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
  if (!d) return 0;
  if (d->codec == VCODEC_RAW) {
    if (!d->raw) return 0;
    pic->plane[0] = d->raw;
    pic->plane[1] = d->raw + d->rw * d->rh;
    pic->plane[2] = pic->plane[1] + (d->rw / 2) * (d->rh / 2);
    pic->stride[0] = d->rw;
    pic->stride[1] = pic->stride[2] = d->rw / 2;
    pic->width = d->rw;
    pic->height = d->rh;
    pic->xs = pic->ys = 1;
    pic->bt709 = 0;
    pic->full_range = 0;
    pic->pts = d->pts;
    d->raw = NULL;
    return 1;
  }
  if (d->codec == VCODEC_AV1) return av1_receive(d, pic);
#if MEDIA_HW
  if (d->hw) return hw_receive(d, pic);
#endif
#if MEDIA_PATENTED
  if (d->codec == VCODEC_HEVC) return 0;
  if (d->codec == VCODEC_H264) return h264_receive_after(d, pic);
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
  if (!d) return;
#if MEDIA_HW
  if (d->hw) { hw_simple(d, D1_FLUSH); d->flushing = 1; return; }
#endif
#if MEDIA_PATENTED
  if (d->codec == VCODEC_H264 && d->h264) d->flushing = 1;
#endif
  (void)d;
}

void vdec_reset(struct vdec * d)
{
  const char * err;
  if (!d) return;
  if (d->codec == VCODEC_RAW) { d->raw = NULL; return; }
  if (d->codec == VCODEC_AV1) { dav1d_release(d); dav1d_drop_queue(d); dav1d_flush(d->dav1d); return; }
#if MEDIA_HW
  if (d->hw) {
    d->flushing = 0; d->ps_sent = 0; d->hw_pts = -1; d->hw_quiet = 0;
    gop_clear(d);
    d->gop_lost = 1;
    if (hw_simple(d, D1_RESET) == 0) return;
    /* (it failed: openh264 from the key frame the seek goes to) */
  }
#endif
#if MEDIA_PATENTED
  if (d->codec == VCODEC_HEVC) return;
  d->skipping = 0;
  if (d->codec == VCODEC_H264) stash_clear(d);
#endif
#if MEDIA_PATENTED
  if (d->codec == VCODEC_H264) { h264_stop(d); if (h264_start(d, &err) < 0) d->h264 = NULL; return; }
#endif
  vpx_codec_destroy(&d->vpx);
  if (vpx_start(d, &err) < 0) memset(&d->vpx, 0, sizeof d->vpx);
}

void vdec_annexb(struct vdec * d)
{
#if MEDIA_PATENTED
  if (d && d->codec == VCODEC_H264) d->nal_len = 0;
#else
  (void)d;
#endif
}

const char * vdec_name(const struct vdec * d)
{
#if MEDIA_HW
  if (d && d->hw) {
    static char n[64];                          /* (one at a time is said: the logs') */
    snprintf(n, sizeof n, "%s (%s)", vcodec_name(d->codec), d->hw_name);
    return n;
  }
#endif
  return d ? vcodec_name(d->codec) : "";
}

void vdec_close(struct vdec * d)
{
  if (!d) return;
  if (d->codec == VCODEC_RAW) ;
  else if (d->codec == VCODEC_AV1) { dav1d_release(d); dav1d_drop_queue(d); if (d->dav1d) dav1d_close(&d->dav1d); }
#if MEDIA_PATENTED
  else if (d->codec == VCODEC_H264 || d->codec == VCODEC_HEVC) {
#if MEDIA_HW
    hw_close(d);
#endif
    h264_stop(d);
    stash_clear(d);
    free(d->ps);
    free(d->annexb);
  }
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

/* the plain C (a processor without SSE2 or NEON) */
static void rgb_c(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch, int j0, int j1)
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
    for (j = j0; j < j1; j++) {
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

/* (V3) the same sums in SIMD where the processor has it (SSE2, AVX2,
   NEON), each output picture bit-exact with rgb_c()'s (a test bench
   compared them: 19440 pictures, sizes and scales, 4:2:0, 4:2:2, 4:4:4,
   both matrices and ranges).

   Per picture: each column's places (its luma and chroma sample at the
   left) and weights (256 - a, a: two 16-bit halves of a word). Per row:
   the two source rows blended into 16-bit sums (at most 255 * 256), one
   more at the end, a copy of the last (the right neighbour of the last
   sample is itself, as sample()'s); then per pixel one 32-bit load gives
   a sample and its right neighbour, and the matrix.

   With AVX2 (mynos-gyzz.19), those loads, the most of the time, become
   per block of 8 columns two loads and two permutes: where the block's
   samples lie within 16 (any scale down to about a half), a table per
   picture says where each column's pair is. Measured, a picture to
   1280x720: 1.71 -> 1.21 ms (a Ryzen 7 5800X; SSE2 -> AVX2). */

#include <stdint.h>

#if defined(__x86_64__) || defined(__i386__)
#include <immintrin.h>
#include <cpuid.h>
#define CONV_SSE2 1
#endif
#if defined(__aarch64__)
#include <arm_neon.h>
#define CONV_NEON 1
#endif

#if CONV_SSE2 || CONV_NEON
struct conv {
  int w, ky, kr, kgu, kgv, kb, y0;
  const int * x0, * cx0;          /* each column's left samples */
  const uint32_t * wl, * wc;      /* their weights: (256 - a) | a << 16 */
  uint16_t * vl, * vu, * vv;      /* the row's blended samples */
  /* (AVX2) per block of 8 columns, its samples within a window of 16:
     where the window starts, each column's pair (a dword) in it, which
     of the two loads (the window, or one sample on) has it */
  const int * lbase, * cbase;
  const int32_t * lperm, * cperm, * lodd, * codd;
  /* (SSSE3) per block of 4 columns: where its window of 8 samples starts,
     the bytes of each column's pair in it (pshufb's masks) */
  const int * sbase, * scbase;
  const unsigned char * smask, * scmask;
};

static inline uint32_t pair(const uint16_t * p) { uint32_t v; memcpy(&v, p, 4); return v; }

static inline unsigned int px_c(const struct conv * c, int i, int flip)
{
  uint32_t l = pair(c->vl + c->x0[i]) ^ (uint32_t)(flip | flip << 16);
  uint32_t u = pair(c->vu + c->cx0[i]) ^ (uint32_t)(flip | flip << 16);
  uint32_t v = pair(c->vv + c->cx0[i]) ^ (uint32_t)(flip | flip << 16);
  uint32_t wl = c->wl[i], wc = c->wc[i];
  int ys = ((int)(l & 0xffff) * (int)(wl & 0xffff) + (int)(l >> 16) * (int)(wl >> 16) + 32768) >> 16;
  int U = (((int)(u & 0xffff) * (int)(wc & 0xffff) + (int)(u >> 16) * (int)(wc >> 16) + 32768) >> 16) - 128;
  int V = (((int)(v & 0xffff) * (int)(wc & 0xffff) + (int)(v >> 16) * (int)(wc >> 16) + 32768) >> 16) - 128;
  int Y = (ys - c->y0) * c->ky;
  int r = (Y + c->kr * V + 32768) >> 16, g = (Y + c->kgu * U + c->kgv * V + 32768) >> 16, b = (Y + c->kb * U + 32768) >> 16;
  r = r < 0 ? 0 : r > 255 ? 255 : r;
  g = g < 0 ? 0 : g > 255 ? 255 : g;
  b = b < 0 ? 0 : b > 255 ? 255 : b;
  return (unsigned int)(r << 16 | g << 8 | b);
}

#if CONV_SSE2
#if defined(__i386__)
#define SSE2_FN __attribute__((target("sse2")))
#else
#define SSE2_FN
#endif

SSE2_FN static void blend_sse2(uint16_t * d, const unsigned char * a, const unsigned char * b, int n, int k)
{
  __m128i ka = _mm_set1_epi16((short)(256 - k)), kb = _mm_set1_epi16((short)k), z = _mm_setzero_si128();
  __m128i flip = _mm_set1_epi16((short)0x8000);
  int i = 0;
  for (; i + 16 <= n; i += 16) {
    __m128i x = _mm_loadu_si128((const __m128i *)(a + i)), y = _mm_loadu_si128((const __m128i *)(b + i));
    __m128i lo = _mm_add_epi16(_mm_mullo_epi16(_mm_unpacklo_epi8(x, z), ka), _mm_mullo_epi16(_mm_unpacklo_epi8(y, z), kb));
    __m128i hi = _mm_add_epi16(_mm_mullo_epi16(_mm_unpackhi_epi8(x, z), ka), _mm_mullo_epi16(_mm_unpackhi_epi8(y, z), kb));
    _mm_storeu_si128((__m128i *)(d + i), _mm_xor_si128(lo, flip));
    _mm_storeu_si128((__m128i *)(d + i + 8), _mm_xor_si128(hi, flip));
  }
  for (; i < n; i++) d[i] = (uint16_t)((a[i] * (256 - k) + b[i] * k) ^ 0x8000);
  d[n] = d[n - 1];
}

/* a 32-bit coefficient as two 16-bit halves: k = h * 32768 + l, l in
   0..32767: a product's sum exact in 32 bits from two multiply-adds */
#define KL(k) ((short)((k) & 0x7fff))
#define KH(k) ((short)((k) >> 15))

SSE2_FN static inline __m128i gather4(const uint16_t * p, const int * x)
{
  return _mm_set_epi32((int)pair(p + x[3]), (int)pair(p + x[2]), (int)pair(p + x[1]), (int)pair(p + x[0]));
}

/* (lo + hi * 32768 + 32768) >> 16 */
SSE2_FN static inline __m128i fix(__m128i lo, __m128i hi)
{
  return _mm_srai_epi32(_mm_add_epi32(_mm_add_epi32(lo, _mm_slli_epi32(hi, 15)), _mm_set1_epi32(32768)), 16);
}

SSE2_FN static void row_sse2_from(const struct conv * c, unsigned int * o, int i)
{
  const __m128i off = _mm_set1_epi32(8388608 + 32768), c128 = _mm_set1_epi32(128), y0 = _mm_set1_epi32(c->y0);
  const __m128i z = _mm_setzero_si128();
  const __m128i kr_l = _mm_set_epi16(KL(c->kr), KL(c->ky), KL(c->kr), KL(c->ky), KL(c->kr), KL(c->ky), KL(c->kr), KL(c->ky));
  const __m128i kr_h = _mm_set_epi16(KH(c->kr), KH(c->ky), KH(c->kr), KH(c->ky), KH(c->kr), KH(c->ky), KH(c->kr), KH(c->ky));
  const __m128i kb_l = _mm_set_epi16(KL(c->kb), KL(c->ky), KL(c->kb), KL(c->ky), KL(c->kb), KL(c->ky), KL(c->kb), KL(c->ky));
  const __m128i kb_h = _mm_set_epi16(KH(c->kb), KH(c->ky), KH(c->kb), KH(c->ky), KH(c->kb), KH(c->ky), KH(c->kb), KH(c->ky));
  const __m128i kg_l = _mm_set_epi16(KL(c->kgu), KL(c->ky), KL(c->kgu), KL(c->ky), KL(c->kgu), KL(c->ky), KL(c->kgu), KL(c->ky));
  const __m128i kg_h = _mm_set_epi16(KH(c->kgu), KH(c->ky), KH(c->kgu), KH(c->ky), KH(c->kgu), KH(c->ky), KH(c->kgu), KH(c->ky));
  const __m128i kv_l = _mm_set_epi16(0, KL(c->kgv), 0, KL(c->kgv), 0, KL(c->kgv), 0, KL(c->kgv));
  const __m128i kv_h = _mm_set_epi16(0, KH(c->kgv), 0, KH(c->kgv), 0, KH(c->kgv), 0, KH(c->kgv));
  for (; i + 8 <= c->w; i += 8) {
    __m128i ys[2], us[2], vs[2], Y16, U16, V16, r[2], g[2], b[2], R, G, B, bg, rz;
    int h;
    for (h = 0; h < 2; h++) {
      const int * x0 = c->x0 + i + 4 * h, * cx0 = c->cx0 + i + 4 * h;
      __m128i wl = _mm_loadu_si128((const __m128i *)(c->wl + i + 4 * h));
      __m128i wc = _mm_loadu_si128((const __m128i *)(c->wc + i + 4 * h));
      ys[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(gather4(c->vl, x0), wl), off), 16), y0);
      us[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(gather4(c->vu, cx0), wc), off), 16), c128);
      vs[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(gather4(c->vv, cx0), wc), off), 16), c128);
    }
    Y16 = _mm_packs_epi32(ys[0], ys[1]);
    U16 = _mm_packs_epi32(us[0], us[1]);
    V16 = _mm_packs_epi32(vs[0], vs[1]);
    {
      __m128i yv[2] = { _mm_unpacklo_epi16(Y16, V16), _mm_unpackhi_epi16(Y16, V16) };
      __m128i yu[2] = { _mm_unpacklo_epi16(Y16, U16), _mm_unpackhi_epi16(Y16, U16) };
      __m128i v0[2] = { _mm_unpacklo_epi16(V16, z), _mm_unpackhi_epi16(V16, z) };
      for (h = 0; h < 2; h++) {
        r[h] = fix(_mm_madd_epi16(yv[h], kr_l), _mm_madd_epi16(yv[h], kr_h));
        b[h] = fix(_mm_madd_epi16(yu[h], kb_l), _mm_madd_epi16(yu[h], kb_h));
        g[h] = fix(_mm_add_epi32(_mm_madd_epi16(yu[h], kg_l), _mm_madd_epi16(v0[h], kv_l)),
                   _mm_add_epi32(_mm_madd_epi16(yu[h], kg_h), _mm_madd_epi16(v0[h], kv_h)));
      }
    }
    /* clamped to 0..255 by the saturating packs, then B G R 0 */
    R = _mm_packus_epi16(_mm_packs_epi32(r[0], r[1]), z);
    G = _mm_packus_epi16(_mm_packs_epi32(g[0], g[1]), z);
    B = _mm_packus_epi16(_mm_packs_epi32(b[0], b[1]), z);
    bg = _mm_unpacklo_epi8(B, G);
    rz = _mm_unpacklo_epi8(R, z);
    _mm_storeu_si128((__m128i *)(o + i), _mm_unpacklo_epi16(bg, rz));
    _mm_storeu_si128((__m128i *)(o + i + 4), _mm_unpackhi_epi16(bg, rz));
  }
  for (; i < c->w; i++) o[i] = px_c(c, i, 0x8000);
}

SSE2_FN static void row_sse2(const struct conv * c, unsigned int * o) { row_sse2_from(c, o, 0); }

/* (SSSE3: an Atom's, whose in-order core spent most of its time in
   gather4's scalar loads, mynos-048l) a block's 4 pairs from one load of
   its 8-sample window and one byte shuffle; the rest as row_sse2's */
#define SSSE3_FN __attribute__((target("ssse3")))
SSSE3_FN static inline __m128i pairs4(const uint16_t * p, int base, const unsigned char * mask)
{
  return _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(p + base)), _mm_loadu_si128((const __m128i *)mask));
}

SSSE3_FN static void row_ssse3p(const struct conv * c, unsigned int * o)
{
  const __m128i off = _mm_set1_epi32(8388608 + 32768), c128 = _mm_set1_epi32(128), y0 = _mm_set1_epi32(c->y0);
  const __m128i z = _mm_setzero_si128();
  const __m128i kr_l = _mm_set_epi16(KL(c->kr), KL(c->ky), KL(c->kr), KL(c->ky), KL(c->kr), KL(c->ky), KL(c->kr), KL(c->ky));
  const __m128i kr_h = _mm_set_epi16(KH(c->kr), KH(c->ky), KH(c->kr), KH(c->ky), KH(c->kr), KH(c->ky), KH(c->kr), KH(c->ky));
  const __m128i kb_l = _mm_set_epi16(KL(c->kb), KL(c->ky), KL(c->kb), KL(c->ky), KL(c->kb), KL(c->ky), KL(c->kb), KL(c->ky));
  const __m128i kb_h = _mm_set_epi16(KH(c->kb), KH(c->ky), KH(c->kb), KH(c->ky), KH(c->kb), KH(c->ky), KH(c->kb), KH(c->ky));
  const __m128i kg_l = _mm_set_epi16(KL(c->kgu), KL(c->ky), KL(c->kgu), KL(c->ky), KL(c->kgu), KL(c->ky), KL(c->kgu), KL(c->ky));
  const __m128i kg_h = _mm_set_epi16(KH(c->kgu), KH(c->ky), KH(c->kgu), KH(c->ky), KH(c->kgu), KH(c->ky), KH(c->kgu), KH(c->ky));
  const __m128i kv_l = _mm_set_epi16(0, KL(c->kgv), 0, KL(c->kgv), 0, KL(c->kgv), 0, KL(c->kgv));
  const __m128i kv_h = _mm_set_epi16(0, KH(c->kgv), 0, KH(c->kgv), 0, KH(c->kgv), 0, KH(c->kgv));
  int i = 0;
  for (; i + 8 <= c->w; i += 8) {
    __m128i ys[2], us[2], vs[2], Y16, U16, V16, r[2], g[2], b[2], R, G, B, bg, rz;
    int h;
    for (h = 0; h < 2; h++) {
      int bk = i / 4 + h;
      __m128i wl = _mm_loadu_si128((const __m128i *)(c->wl + i + 4 * h));
      __m128i wc = _mm_loadu_si128((const __m128i *)(c->wc + i + 4 * h));
      ys[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(pairs4(c->vl, c->sbase[bk], c->smask + 16 * bk), wl), off), 16), y0);
      us[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(pairs4(c->vu, c->scbase[bk], c->scmask + 16 * bk), wc), off), 16), c128);
      vs[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(pairs4(c->vv, c->scbase[bk], c->scmask + 16 * bk), wc), off), 16), c128);
    }
    Y16 = _mm_packs_epi32(ys[0], ys[1]);
    U16 = _mm_packs_epi32(us[0], us[1]);
    V16 = _mm_packs_epi32(vs[0], vs[1]);
    {
      __m128i yv[2] = { _mm_unpacklo_epi16(Y16, V16), _mm_unpackhi_epi16(Y16, V16) };
      __m128i yu[2] = { _mm_unpacklo_epi16(Y16, U16), _mm_unpackhi_epi16(Y16, U16) };
      __m128i v0[2] = { _mm_unpacklo_epi16(V16, z), _mm_unpackhi_epi16(V16, z) };
      for (h = 0; h < 2; h++) {
        r[h] = fix(_mm_madd_epi16(yv[h], kr_l), _mm_madd_epi16(yv[h], kr_h));
        b[h] = fix(_mm_madd_epi16(yu[h], kb_l), _mm_madd_epi16(yu[h], kb_h));
        g[h] = fix(_mm_add_epi32(_mm_madd_epi16(yu[h], kg_l), _mm_madd_epi16(v0[h], kv_l)),
                   _mm_add_epi32(_mm_madd_epi16(yu[h], kg_h), _mm_madd_epi16(v0[h], kv_h)));
      }
    }
    R = _mm_packus_epi16(_mm_packs_epi32(r[0], r[1]), z);
    G = _mm_packus_epi16(_mm_packs_epi32(g[0], g[1]), z);
    B = _mm_packus_epi16(_mm_packs_epi32(b[0], b[1]), z);
    bg = _mm_unpacklo_epi8(B, G);
    rz = _mm_unpacklo_epi8(R, z);
    _mm_storeu_si128((__m128i *)(o + i), _mm_unpacklo_epi16(bg, rz));
    _mm_storeu_si128((__m128i *)(o + i + 4), _mm_unpackhi_epi16(bg, rz));
  }
  for (; i < c->w; i++) o[i] = px_c(c, i, 0x8000);
}

/* (mynos-048l) the matrix in 16 bits, the default where there is no AVX2
   (the owner's word, 2026-12-18): Y scaled by pmulhw in Q14 (its value
   << 6), Cb and Cr in Q13 (their values << 7), R G B in 16ths, rounded;
   within a level of the exact paths (4% of the values 1 off on a
   gradient clip), not bit-exact. On the Samsung N510's Atom N270, 1800
   VP9 pictures to 718x404: 13.3 s, against SSSE3's exact 17.5 and
   SSE2's 19.3. The samples as row_sse2's (gather4) or row_ssse3p's
   (pairs4) */
#define FAST_BODY(PAIRS_L, PAIRS_C)                                                                     \
  const __m128i off = _mm_set1_epi32(8388608 + 32768), c128 = _mm_set1_epi32(128), y0 = _mm_set1_epi32(c->y0); \
  const __m128i z = _mm_setzero_si128(), eight = _mm_set1_epi16(8);                                    \
  const __m128i ky = _mm_set1_epi16((short)((c->ky + 2) >> 2)), kr = _mm_set1_epi16((short)((c->kr + 4) >> 3)); \
  const __m128i kb = _mm_set1_epi16((short)((c->kb + 4) >> 3)), kgu = _mm_set1_epi16((short)((c->kgu - 4) / 8)); \
  const __m128i kgv = _mm_set1_epi16((short)((c->kgv - 4) / 8));                                       \
  int i = 0;                                                                                            \
  for (; i + 8 <= c->w; i += 8) {                                                                       \
    __m128i ys[2], us[2], vs[2], Y16, U16, V16, Yt, R, G, B, bg, rz;                                     \
    int h;                                                                                              \
    for (h = 0; h < 2; h++) {                                                                           \
      __m128i wl = _mm_loadu_si128((const __m128i *)(c->wl + i + 4 * h));                               \
      __m128i wc = _mm_loadu_si128((const __m128i *)(c->wc + i + 4 * h));                               \
      ys[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(PAIRS_L, wl), off), 16), y0);    \
      us[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(PAIRS_C(c->vu), wc), off), 16), c128); \
      vs[h] = _mm_sub_epi32(_mm_srai_epi32(_mm_add_epi32(_mm_madd_epi16(PAIRS_C(c->vv), wc), off), 16), c128); \
    }                                                                                                   \
    Y16 = _mm_packs_epi32(ys[0], ys[1]);                                                                \
    U16 = _mm_slli_epi16(_mm_packs_epi32(us[0], us[1]), 7);                                             \
    V16 = _mm_slli_epi16(_mm_packs_epi32(vs[0], vs[1]), 7);                                             \
    Yt = _mm_add_epi16(_mm_mulhi_epi16(_mm_slli_epi16(Y16, 6), ky), eight);                             \
    R = _mm_srai_epi16(_mm_add_epi16(Yt, _mm_mulhi_epi16(V16, kr)), 4);                                 \
    G = _mm_srai_epi16(_mm_add_epi16(Yt, _mm_add_epi16(_mm_mulhi_epi16(U16, kgu), _mm_mulhi_epi16(V16, kgv))), 4); \
    B = _mm_srai_epi16(_mm_add_epi16(Yt, _mm_mulhi_epi16(U16, kb)), 4);                                 \
    R = _mm_packus_epi16(R, z); G = _mm_packus_epi16(G, z); B = _mm_packus_epi16(B, z);                 \
    bg = _mm_unpacklo_epi8(B, G);                                                                       \
    rz = _mm_unpacklo_epi8(R, z);                                                                       \
    _mm_storeu_si128((__m128i *)(o + i), _mm_unpacklo_epi16(bg, rz));                                   \
    _mm_storeu_si128((__m128i *)(o + i + 4), _mm_unpackhi_epi16(bg, rz));                               \
  }                                                                                                     \
  for (; i < c->w; i++) o[i] = px_c(c, i, 0x8000);

#define G4_L gather4(c->vl, c->x0 + i + 4 * h)
#define G4_C(p) gather4(p, c->cx0 + i + 4 * h)
SSE2_FN static void row_sse2f(const struct conv * c, unsigned int * o) { FAST_BODY(G4_L, G4_C) }
#define P4_L pairs4(c->vl, c->sbase[i / 4 + h], c->smask + 16 * (i / 4 + h))
#define P4_C(p) pairs4(p, c->scbase[i / 4 + h], c->scmask + 16 * (i / 4 + h))
SSSE3_FN static void row_ssse3f(const struct conv * c, unsigned int * o) { FAST_BODY(P4_L, P4_C) }

static int has_ssse3(void)
{
  static int known = -1;
  if (known < 0) {
    unsigned int a, b, cc, d;
    __cpuid(1, a, b, cc, d);
    known = (cc >> 9) & 1;
  }
  return known;
}

/* VCODEC_SIMD=c, sse2, ssse3 (an exact converter forced), fast (the
   16-bit one), exact (the best exact one), for comparing them:
   mediatool's checksum, MEDIATOOL_TIME; else the best there (AVX2's
   exact, or the 16-bit one without it) */
static int simd_cap(void)
{
  static int cap = -1;
  if (cap < 0) {
    const char * e = getenv("VCODEC_SIMD");
    cap = !e ? 9 : !strcmp(e, "c") ? 0 : !strcmp(e, "sse2") ? 1 : !strcmp(e, "ssse3") ? 2 : !strcmp(e, "fast") ? 3
        : !strcmp(e, "exact") ? 8 : 9;
  }
  return cap;
}

#if defined(__i386__)
static int has_sse2(void)
{
  static int known = -1;
  if (known < 0) {
    unsigned int a, b, cc, d;
    __asm__ volatile ("cpuid" : "=a"(a), "=b"(b), "=c"(cc), "=d"(d) : "a"(1));
    known = (d >> 26) & 1;
  }
  return known;
}
#else
static int has_sse2(void) { return 1; }
#endif

/* AVX2: the processor's, and the kernel's XSAVE keeping it (OSXSAVE,
   XCR0's SSE and AVX) */
static int has_avx2(void)
{
  static int known = -1;
  if (known < 0) {
    unsigned int a, b, cc, d, x;
    known = 0;
    if (has_sse2() && __get_cpuid_max(0, 0) >= 7) {
      __cpuid(1, a, b, cc, d);
      if (((cc >> 27) & 1) && ((cc >> 28) & 1)) {
        __asm__ volatile ("xgetbv" : "=a"(x), "=d"(d) : "c"(0));
        __cpuid_count(7, 0, a, b, cc, d);
        known = (x & 6) == 6 && ((b >> 5) & 1);
      }
    }
  }
  return known;
}
#define AVX2_FN __attribute__((target("avx2")))

AVX2_FN static void blend_avx2(uint16_t * d, const unsigned char * a, const unsigned char * b, int n, int k)
{
  __m256i ka = _mm256_set1_epi16((short)(256 - k)), kb = _mm256_set1_epi16((short)k);
  __m256i flip = _mm256_set1_epi16((short)0x8000);
  int i = 0;
  for (; i + 16 <= n; i += 16) {
    __m256i x = _mm256_cvtepu8_epi16(_mm_loadu_si128((const __m128i *)(a + i)));
    __m256i y = _mm256_cvtepu8_epi16(_mm_loadu_si128((const __m128i *)(b + i)));
    __m256i s = _mm256_add_epi16(_mm256_mullo_epi16(x, ka), _mm256_mullo_epi16(y, kb));
    _mm256_storeu_si256((__m256i *)(d + i), _mm256_xor_si256(s, flip));
  }
  for (; i < n; i++) d[i] = (uint16_t)((a[i] * (256 - k) + b[i] * k) ^ 0x8000);
  d[n] = d[n - 1];
}

AVX2_FN static inline __m256i gather8(const uint16_t * p, const int * x)
{
  return _mm256_set_epi32((int)pair(p + x[7]), (int)pair(p + x[6]), (int)pair(p + x[5]), (int)pair(p + x[4]),
                          (int)pair(p + x[3]), (int)pair(p + x[2]), (int)pair(p + x[1]), (int)pair(p + x[0]));
}

AVX2_FN static inline __m256i fix8(__m256i lo, __m256i hi)
{
  return _mm256_srai_epi32(_mm256_add_epi32(_mm256_add_epi32(lo, _mm256_slli_epi32(hi, 15)), _mm256_set1_epi32(32768)), 16);
}

/* a block's 8 pairs: the window and the window one sample on, each
   column's dword taken from the one where its pair is aligned */
AVX2_FN static inline __m256i pairs8(const uint16_t * p, int base, const int32_t * perm, const int32_t * odd)
{
  __m256i ix = _mm256_loadu_si256((const __m256i *)perm);
  __m256i a = _mm256_permutevar8x32_epi32(_mm256_loadu_si256((const __m256i *)(p + base)), ix);
  __m256i b = _mm256_permutevar8x32_epi32(_mm256_loadu_si256((const __m256i *)(p + base + 1)), ix);
  return _mm256_blendv_epi8(a, b, _mm256_loadu_si256((const __m256i *)odd));
}

#define K2(a, b) _mm256_set_epi16(a, b, a, b, a, b, a, b, a, b, a, b, a, b, a, b)

/* 16 pixels a step: the SSE2 row's sums on both halves; its packs and
   unpacks, lane by lane, leave pixels 0-7 in one store, 8-15 in the next */
AVX2_FN static void row_avx2(const struct conv * c, unsigned int * o)
{
  const __m256i off = _mm256_set1_epi32(8388608 + 32768), c128 = _mm256_set1_epi32(128), y0 = _mm256_set1_epi32(c->y0);
  const __m256i z = _mm256_setzero_si256();
  const __m256i kr_l = K2(KL(c->kr), KL(c->ky)), kr_h = K2(KH(c->kr), KH(c->ky));
  const __m256i kb_l = K2(KL(c->kb), KL(c->ky)), kb_h = K2(KH(c->kb), KH(c->ky));
  const __m256i kg_l = K2(KL(c->kgu), KL(c->ky)), kg_h = K2(KH(c->kgu), KH(c->ky));
  const __m256i kv_l = K2(0, KL(c->kgv)), kv_h = K2(0, KH(c->kgv));
  int i = 0;
  for (; i + 16 <= c->w; i += 16) {
    __m256i ys[2], us[2], vs[2], Y16, U16, V16, r[2], g[2], b[2], R, G, B, bg, rz;
    int h;
    for (h = 0; h < 2; h++) {
      const int * x0 = c->x0 + i + 8 * h, * cx0 = c->cx0 + i + 8 * h;
      __m256i wl = _mm256_loadu_si256((const __m256i *)(c->wl + i + 8 * h));
      __m256i wc = _mm256_loadu_si256((const __m256i *)(c->wc + i + 8 * h));
      ys[h] = _mm256_sub_epi32(_mm256_srai_epi32(_mm256_add_epi32(_mm256_madd_epi16(gather8(c->vl, x0), wl), off), 16), y0);
      us[h] = _mm256_sub_epi32(_mm256_srai_epi32(_mm256_add_epi32(_mm256_madd_epi16(gather8(c->vu, cx0), wc), off), 16), c128);
      vs[h] = _mm256_sub_epi32(_mm256_srai_epi32(_mm256_add_epi32(_mm256_madd_epi16(gather8(c->vv, cx0), wc), off), 16), c128);
    }
    Y16 = _mm256_packs_epi32(ys[0], ys[1]);
    U16 = _mm256_packs_epi32(us[0], us[1]);
    V16 = _mm256_packs_epi32(vs[0], vs[1]);
    {
      __m256i yv[2] = { _mm256_unpacklo_epi16(Y16, V16), _mm256_unpackhi_epi16(Y16, V16) };
      __m256i yu[2] = { _mm256_unpacklo_epi16(Y16, U16), _mm256_unpackhi_epi16(Y16, U16) };
      __m256i v0[2] = { _mm256_unpacklo_epi16(V16, z), _mm256_unpackhi_epi16(V16, z) };
      for (h = 0; h < 2; h++) {
        r[h] = fix8(_mm256_madd_epi16(yv[h], kr_l), _mm256_madd_epi16(yv[h], kr_h));
        b[h] = fix8(_mm256_madd_epi16(yu[h], kb_l), _mm256_madd_epi16(yu[h], kb_h));
        g[h] = fix8(_mm256_add_epi32(_mm256_madd_epi16(yu[h], kg_l), _mm256_madd_epi16(v0[h], kv_l)),
                    _mm256_add_epi32(_mm256_madd_epi16(yu[h], kg_h), _mm256_madd_epi16(v0[h], kv_h)));
      }
    }
    R = _mm256_packus_epi16(_mm256_packs_epi32(r[0], r[1]), z);
    G = _mm256_packus_epi16(_mm256_packs_epi32(g[0], g[1]), z);
    B = _mm256_packus_epi16(_mm256_packs_epi32(b[0], b[1]), z);
    bg = _mm256_unpacklo_epi8(B, G);
    rz = _mm256_unpacklo_epi8(R, z);
    _mm256_storeu_si256((__m256i *)(o + i), _mm256_unpacklo_epi16(bg, rz));
    _mm256_storeu_si256((__m256i *)(o + i + 8), _mm256_unpackhi_epi16(bg, rz));
  }
  if (i < c->w) row_sse2_from(c, o, i);
}

AVX2_FN static void row_avx2p(const struct conv * c, unsigned int * o)
{
  const __m256i off = _mm256_set1_epi32(8388608 + 32768), c128 = _mm256_set1_epi32(128), y0 = _mm256_set1_epi32(c->y0);
  const __m256i z = _mm256_setzero_si256();
  const __m256i kr_l = K2(KL(c->kr), KL(c->ky)), kr_h = K2(KH(c->kr), KH(c->ky));
  const __m256i kb_l = K2(KL(c->kb), KL(c->ky)), kb_h = K2(KH(c->kb), KH(c->ky));
  const __m256i kg_l = K2(KL(c->kgu), KL(c->ky)), kg_h = K2(KH(c->kgu), KH(c->ky));
  const __m256i kv_l = K2(0, KL(c->kgv)), kv_h = K2(0, KH(c->kgv));
  int i = 0;
  for (; i + 16 <= c->w; i += 16) {
    __m256i ys[2], us[2], vs[2], Y16, U16, V16, r[2], g[2], b[2], R, G, B, bg, rz;
    int h;
    for (h = 0; h < 2; h++) {
      int blk = i / 8 + h;
      __m256i wl = _mm256_loadu_si256((const __m256i *)(c->wl + i + 8 * h));
      __m256i wc = _mm256_loadu_si256((const __m256i *)(c->wc + i + 8 * h));
      ys[h] = _mm256_sub_epi32(_mm256_srai_epi32(_mm256_add_epi32(_mm256_madd_epi16(pairs8(c->vl, c->lbase[blk], c->lperm + 8 * blk, c->lodd + 8 * blk), wl), off), 16), y0);
      us[h] = _mm256_sub_epi32(_mm256_srai_epi32(_mm256_add_epi32(_mm256_madd_epi16(pairs8(c->vu, c->cbase[blk], c->cperm + 8 * blk, c->codd + 8 * blk), wc), off), 16), c128);
      vs[h] = _mm256_sub_epi32(_mm256_srai_epi32(_mm256_add_epi32(_mm256_madd_epi16(pairs8(c->vv, c->cbase[blk], c->cperm + 8 * blk, c->codd + 8 * blk), wc), off), 16), c128);
    }
    Y16 = _mm256_packs_epi32(ys[0], ys[1]);
    U16 = _mm256_packs_epi32(us[0], us[1]);
    V16 = _mm256_packs_epi32(vs[0], vs[1]);
    {
      __m256i yv[2] = { _mm256_unpacklo_epi16(Y16, V16), _mm256_unpackhi_epi16(Y16, V16) };
      __m256i yu[2] = { _mm256_unpacklo_epi16(Y16, U16), _mm256_unpackhi_epi16(Y16, U16) };
      __m256i v0[2] = { _mm256_unpacklo_epi16(V16, z), _mm256_unpackhi_epi16(V16, z) };
      for (h = 0; h < 2; h++) {
        r[h] = fix8(_mm256_madd_epi16(yv[h], kr_l), _mm256_madd_epi16(yv[h], kr_h));
        b[h] = fix8(_mm256_madd_epi16(yu[h], kb_l), _mm256_madd_epi16(yu[h], kb_h));
        g[h] = fix8(_mm256_add_epi32(_mm256_madd_epi16(yu[h], kg_l), _mm256_madd_epi16(v0[h], kv_l)),
                    _mm256_add_epi32(_mm256_madd_epi16(yu[h], kg_h), _mm256_madd_epi16(v0[h], kv_h)));
      }
    }
    R = _mm256_packus_epi16(_mm256_packs_epi32(r[0], r[1]), z);
    G = _mm256_packus_epi16(_mm256_packs_epi32(g[0], g[1]), z);
    B = _mm256_packus_epi16(_mm256_packs_epi32(b[0], b[1]), z);
    bg = _mm256_unpacklo_epi8(B, G);
    rz = _mm256_unpacklo_epi8(R, z);
    _mm256_storeu_si256((__m256i *)(o + i), _mm256_unpacklo_epi16(bg, rz));
    _mm256_storeu_si256((__m256i *)(o + i + 8), _mm256_unpackhi_epi16(bg, rz));
  }
  if (i < c->w) row_sse2_from(c, o, i);
}
#endif

#if CONV_NEON
static void blend_neon(uint16_t * d, const unsigned char * a, const unsigned char * b, int n, int k)
{
  /* (256 - k) may be 256: the products in 16 bits from the 16-bit weights */
  int i = 0;
  uint16x8_t wa = vdupq_n_u16((uint16_t)(256 - k)), wb = vdupq_n_u16((uint16_t)k);
  for (; i + 16 <= n; i += 16) {
    uint8x16_t x = vld1q_u8(a + i), y = vld1q_u8(b + i);
    uint16x8_t lo = vmlaq_u16(vmulq_u16(vmovl_u8(vget_low_u8(x)), wa), vmovl_u8(vget_low_u8(y)), wb);
    uint16x8_t hi = vmlaq_u16(vmulq_u16(vmovl_u8(vget_high_u8(x)), wa), vmovl_u8(vget_high_u8(y)), wb);
    vst1q_u16(d + i, lo);
    vst1q_u16(d + i + 8, hi);
  }
  for (; i < n; i++) d[i] = (uint16_t)(a[i] * (256 - k) + b[i] * k);
  d[n] = d[n - 1];
}

static inline uint16x4x2_t gather4n(const uint16_t * p, const int * x)
{
  uint32x4_t v = vdupq_n_u32(0);
  v = vsetq_lane_u32(pair(p + x[0]), v, 0);
  v = vsetq_lane_u32(pair(p + x[1]), v, 1);
  v = vsetq_lane_u32(pair(p + x[2]), v, 2);
  v = vsetq_lane_u32(pair(p + x[3]), v, 3);
  {
    uint16x8_t h = vreinterpretq_u16_u32(v);
    uint16x4x2_t r = vuzp_u16(vget_low_u16(h), vget_high_u16(h));
    return r;   /* val[0]: the samples, val[1]: their right neighbours */
  }
}

static inline int32x4_t hblend(uint16x4x2_t s, uint16x4x2_t w)
{
  uint32x4_t t = vmlal_u16(vmull_u16(s.val[0], w.val[0]), s.val[1], w.val[1]);
  return vreinterpretq_s32_u32(vshrq_n_u32(vaddq_u32(t, vdupq_n_u32(32768)), 16));
}

static void row_neon(const struct conv * c, unsigned int * o)
{
  const int32x4_t y0 = vdupq_n_s32(c->y0), c128 = vdupq_n_s32(128), half = vdupq_n_s32(32768);
  int i = 0;
  for (; i + 8 <= c->w; i += 8) {
    int16x4_t R4[2], G4[2], B4[2];
    uint8x8x4_t px;
    int h;
    for (h = 0; h < 2; h++) {
      const int * x0 = c->x0 + i + 4 * h, * cx0 = c->cx0 + i + 4 * h;
      uint16x8_t wl8 = vreinterpretq_u16_u32(vld1q_u32(c->wl + i + 4 * h));
      uint16x8_t wc8 = vreinterpretq_u16_u32(vld1q_u32(c->wc + i + 4 * h));
      uint16x4x2_t wl = vuzp_u16(vget_low_u16(wl8), vget_high_u16(wl8));
      uint16x4x2_t wc = vuzp_u16(vget_low_u16(wc8), vget_high_u16(wc8));
      int32x4_t Y = vmulq_n_s32(vsubq_s32(hblend(gather4n(c->vl, x0), wl), y0), c->ky);
      int32x4_t U = vsubq_s32(hblend(gather4n(c->vu, cx0), wc), c128);
      int32x4_t V = vsubq_s32(hblend(gather4n(c->vv, cx0), wc), c128);
      int32x4_t r = vshrq_n_s32(vaddq_s32(vmlaq_n_s32(Y, V, c->kr), half), 16);
      int32x4_t g = vshrq_n_s32(vaddq_s32(vmlaq_n_s32(vmlaq_n_s32(Y, U, c->kgu), V, c->kgv), half), 16);
      int32x4_t b = vshrq_n_s32(vaddq_s32(vmlaq_n_s32(Y, U, c->kb), half), 16);
      R4[h] = vqmovn_s32(r); G4[h] = vqmovn_s32(g); B4[h] = vqmovn_s32(b);
    }
    px.val[0] = vqmovun_s16(vcombine_s16(B4[0], B4[1]));
    px.val[1] = vqmovun_s16(vcombine_s16(G4[0], G4[1]));
    px.val[2] = vqmovun_s16(vcombine_s16(R4[0], R4[1]));
    px.val[3] = vdup_n_u8(0);
    vst4_u8((uint8_t *)(o + i), px);
  }
  for (; i < c->w; i++) o[i] = px_c(c, i, 0);
}
#endif

static void rgb_simd(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch, int j0, int j1)
{
  int cw = (pic->width + (1 << pic->xs) - 1) >> pic->xs, ch = (pic->height + (1 << pic->ys) - 1) >> pic->ys;
  int sx, sy, i, j, flip = 0;
  struct conv c;
  int * x0, * cx0;
  uint32_t * wl, * wc;
  char * mem, * tab = NULL;
#if CONV_SSE2
  int fast = simd_cap() == 3 || (simd_cap() == 9 && !has_avx2());
  int avx2 = !fast && simd_cap() > 2 && has_avx2(), ssse3 = !avx2 && simd_cap() > 1 && has_ssse3();
  void (*row)(const struct conv *, unsigned int *) = avx2 ? row_avx2 : fast ? row_sse2f : row_sse2;
  flip = 0x8000;
#else
  void (*row)(const struct conv *, unsigned int *) = row_neon;
#endif
  (void)flip;
  c.w = w;
  if (pic->full_range) {
    c.ky = 65536; c.y0 = 0;
    if (pic->bt709) { c.kr = 103206; c.kgu = -12276; c.kgv = -30679; c.kb = 121609; }
    else { c.kr = 91881; c.kgu = -22554; c.kgv = -46802; c.kb = 116130; }
  }
  else {
    c.ky = 76309; c.y0 = 16;
    if (pic->bt709) { c.kr = 117489; c.kgu = -13975; c.kgv = -34925; c.kb = 138438; }
    else { c.kr = 104597; c.kgu = -25675; c.kgv = -53279; c.kb = 132201; }
  }
  sx = (int)(((long long)pic->width << 16) / w);
  sy = (int)(((long long)pic->height << 16) / h);
  {
    size_t nw = (size_t)w;
    size_t need = nw * (2 * sizeof(int) + 2 * sizeof(uint32_t)) + ((size_t)pic->width + 2 * (size_t)cw + 3) * sizeof(uint16_t) + 64;
    mem = malloc(need);
    if (!mem) return;
    wl = (uint32_t *)mem; wc = wl + w;
    x0 = (int *)(wc + w); cx0 = x0 + w;
    c.vl = (uint16_t *)(cx0 + w); c.vu = c.vl + pic->width + 1; c.vv = c.vu + cw + 1;
  }
  for (i = 0; i < w; i++) {
    int fx = (i * sx) + sx / 2 - 32768, cfx, ax, cax;
    if (fx < 0) fx = 0;
    cfx = ((fx + 32768) >> pic->xs) - 32768;
    if (cfx < 0) cfx = 0;
    x0[i] = fx >> 16; ax = (fx >> 8) & 255;
    cx0[i] = cfx >> 16; cax = (cfx >> 8) & 255;
    wl[i] = (uint32_t)(256 - ax) | (uint32_t)ax << 16;
    wc[i] = (uint32_t)(256 - cax) | (uint32_t)cax << 16;
  }
  c.x0 = x0; c.cx0 = cx0; c.wl = wl; c.wc = wc;
#if CONV_SSE2
  /* (AVX2) the blocks' tables; a block whose samples spread wider than
     16 (a picture shrunk to less than about a half): the loads */
  if (avx2 && (tab = malloc((size_t)(w / 8 + 1) * 2 * (1 + 16) * sizeof(int32_t)))) {
    int nb = w / 8, bk, ok = 1;
    int * lb = (int *)tab, * cb = lb + nb + 1;
    int32_t * lp = (int32_t *)(cb + nb + 1), * lo = lp + 8 * nb, * cp = lo + 8 * nb, * co = cp + 8 * nb;
    for (bk = 0; bk < nb && ok; bk++) {
      int q;
      lb[bk] = x0[8 * bk]; cb[bk] = cx0[8 * bk];
      for (q = 0; q < 8; q++) {
        int ol = x0[8 * bk + q] - lb[bk], oc = cx0[8 * bk + q] - cb[bk];
        if (ol > 15 || oc > 15) { ok = 0; break; }
        lp[8 * bk + q] = ol >> 1; lo[8 * bk + q] = ol & 1 ? -1 : 0;
        cp[8 * bk + q] = oc >> 1; co[8 * bk + q] = oc & 1 ? -1 : 0;
      }
    }
    if (ok) {
      c.lbase = lb; c.cbase = cb; c.lperm = lp; c.lodd = lo; c.cperm = cp; c.codd = co;
      row = row_avx2p;
    }
  }
  /* (SSSE3) the blocks of 4: each column's pair within 8 samples of the
     block's first (a picture shrunk to about a half at most); else the
     loads */
  if (ssse3 && (tab = malloc((size_t)(w / 4 + 1) * 2 * (sizeof(int) + 16)))) {
    int nb = w / 4, bk, ok = 1;
    int * sb = (int *)tab, * scb = sb + nb + 1;
    unsigned char * sm = (unsigned char *)(scb + nb + 1), * scm = sm + 16 * nb;
    for (bk = 0; bk < nb && ok; bk++) {
      int q, t;
      sb[bk] = x0[4 * bk]; scb[bk] = cx0[4 * bk];
      for (q = 0; q < 4; q++) {
        int ol = x0[4 * bk + q] - sb[bk], oc = cx0[4 * bk + q] - scb[bk];
        if (ol > 6 || oc > 6 || ol < 0 || oc < 0) { ok = 0; break; }
        for (t = 0; t < 4; t++) { sm[16 * bk + 4 * q + t] = (unsigned char)(2 * ol + t); scm[16 * bk + 4 * q + t] = (unsigned char)(2 * oc + t); }
      }
    }
    if (ok) {
      c.sbase = sb; c.scbase = scb; c.smask = sm; c.scmask = scm;
      row = fast ? row_ssse3f : row_ssse3p;
    }
  }
#endif
  for (j = j0; j < j1; j++) {
    int fy = (j * sy) + sy / 2 - 32768, cfy, ly, lay, cy, cay;
    const unsigned char * l0, * l1, * u0, * u1, * v0, * v1;
    if (fy < 0) fy = 0;
    cfy = ((fy + 32768) >> pic->ys) - 32768;
    if (cfy < 0) cfy = 0;
    ly = fy >> 16; lay = (fy >> 8) & 255;
    cy = cfy >> 16; cay = (cfy >> 8) & 255;
    l0 = pic->plane[0] + (size_t)ly * pic->stride[0];
    l1 = pic->plane[0] + (size_t)(ly + 1 < pic->height ? ly + 1 : pic->height - 1) * pic->stride[0];
    u0 = pic->plane[1] + (size_t)cy * pic->stride[1];
    u1 = pic->plane[1] + (size_t)(cy + 1 < ch ? cy + 1 : ch - 1) * pic->stride[1];
    v0 = pic->plane[2] + (size_t)cy * pic->stride[2];
    v1 = pic->plane[2] + (size_t)(cy + 1 < ch ? cy + 1 : ch - 1) * pic->stride[2];
#if CONV_SSE2
    if (avx2) {
      blend_avx2(c.vl, l0, l1, pic->width, lay);
      blend_avx2(c.vu, u0, u1, cw, cay);
      blend_avx2(c.vv, v0, v1, cw, cay);
    } else {
      blend_sse2(c.vl, l0, l1, pic->width, lay);
      blend_sse2(c.vu, u0, u1, cw, cay);
      blend_sse2(c.vv, v0, v1, cw, cay);
    }
#else
    blend_neon(c.vl, l0, l1, pic->width, lay);
    blend_neon(c.vu, u0, u1, cw, cay);
    blend_neon(c.vv, v0, v1, cw, cay);
#endif
    row(&c, out + (size_t)j * pitch);
  }
  free(tab);
  free(mem);
}
#endif

/* the converter rgb_rows uses, named (mediad's end line: which one a
   round's machine ran, the N510's 2026-12-22) */
const char * vcodec_converter(void)
{
#if CONV_SSE2
  int fast, avx2, ssse3;
  if (!(has_sse2() && simd_cap() > 0)) return "C";
  fast = simd_cap() == 3 || (simd_cap() == 9 && !has_avx2());
  avx2 = !fast && simd_cap() > 2 && has_avx2();
  ssse3 = !avx2 && simd_cap() > 1 && has_ssse3();
  return avx2 ? "AVX2" : fast ? (ssse3 ? "SSSE3, 16-bit" : "SSE2, 16-bit") : ssse3 ? "SSSE3" : "SSE2";
#elif CONV_NEON
  return "NEON";
#else
  return "C";
#endif
}

/* the rows j0 to j1 (excluded) of the picture converted to w x h */
static void rgb_rows(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch, int j0, int j1)
{
  if (w < 1 || h < 1 || pic->width < 1 || pic->height < 1 || j0 >= j1) return;
#if CONV_SSE2
  if (has_sse2() && simd_cap() > 0) { rgb_simd(pic, out, w, h, pitch, j0, j1); return; }
#elif CONV_NEON
  rgb_simd(pic, out, w, h, pitch, j0, j1); return;
#endif
  rgb_c(pic, out, w, h, pitch, j0, j1);
}

void vpicture_rgb(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch)
{
  rgb_rows(pic, out, w, h, pitch, 0, h);
}

/* the processors (the decoders' threads, the conversion's bands): 1 to 8 */
int vcodec_cpus(void)
{
  static int n;
  if (!n) {
    long c = sysconf(_SC_NPROCESSORS_ONLN);
    n = c < 1 ? 1 : c > 8 ? 8 : (int)c;
  }
  return n;
}

/* the conversion in bands of rows, one a thread (mynos-gyzz: a Short's
   1080x1920 to a window took 13 ms of the 33 a picture has, on a Pi):
   the caller converts the first band, workers (started once, kept) the
   others; the same pixels as vpicture_rgb's */
static struct {
  pthread_mutex_t m;
  pthread_cond_t go, done;
  int workers, gen, left, bands;
  const struct vpicture * pic;
  unsigned int * out;
  int w, h, pitch;
} pool = { PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER, PTHREAD_COND_INITIALIZER, 0, 0, 0, 0, NULL, NULL, 0, 0, 0 };

static void * band_worker(void * a)
{
  int me = (int)(long)a, seen = 0;
  pthread_mutex_lock(&pool.m);
  for (;;) {
    while (pool.gen == seen) pthread_cond_wait(&pool.go, &pool.m);
    seen = pool.gen;
    if (me < pool.bands) {
      const struct vpicture * pic = pool.pic;
      unsigned int * out = pool.out;
      int w = pool.w, h = pool.h, pitch = pool.pitch, b = pool.bands;
      pthread_mutex_unlock(&pool.m);
      rgb_rows(pic, out, w, h, pitch, (int)((long long)h * me / b), (int)((long long)h * (me + 1) / b));
      pthread_mutex_lock(&pool.m);
      if (--pool.left == 0) pthread_cond_signal(&pool.done);
    }
  }
  return NULL;
}

void vpicture_rgb_par(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch, int threads)
{
  static pthread_mutex_t one = PTHREAD_MUTEX_INITIALIZER;   /* (one picture at a time in the pool) */
  int bands = threads, gen;
  if (bands > h / 16) bands = h / 16;           /* (a small window: not worth it) */
  if (bands > 8) bands = 8;
  if (bands < 2) { vpicture_rgb(pic, out, w, h, pitch); return; }
  pthread_mutex_lock(&one);
  pthread_mutex_lock(&pool.m);
  while (pool.workers < bands - 1) {
    pthread_t t;
    if (pthread_create(&t, NULL, band_worker, (void *)(long)(pool.workers + 1)) != 0) break;
    pthread_detach(t);
    pool.workers++;
  }
  if (bands > pool.workers + 1) bands = pool.workers + 1;
  pool.pic = pic; pool.out = out; pool.w = w; pool.h = h; pool.pitch = pitch;
  pool.bands = bands;
  pool.left = bands - 1;
  gen = ++pool.gen;
  (void)gen;
  pthread_cond_broadcast(&pool.go);
  pthread_mutex_unlock(&pool.m);
  rgb_rows(pic, out, w, h, pitch, 0, (int)((long long)h / bands));
  pthread_mutex_lock(&pool.m);
  while (pool.left > 0) pthread_cond_wait(&pool.done, &pool.m);
  pthread_mutex_unlock(&pool.m);
  pthread_mutex_unlock(&one);
}
