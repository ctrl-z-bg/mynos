/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* venc.c: VP8 encoded for a call (libvpx 1.17.0's encoder, real-time only:
   third_party/libvpx's vp8enc-*.txt). As browsers set it for WebRTC: no
   frames held back (lag 0), constant bit rate with a small buffer, a key
   frame only when asked (the first, PLI, FIR), one token partition, the
   real-time speed (cpu-used -6) */

#include <stdlib.h>
#include <string.h>
#include "vpx/vpx_encoder.h"
#include "vpx/vp8cx.h"
#include "venc.h"

struct venc {
  vpx_codec_ctx_t ctx;
  vpx_codec_enc_cfg_t cfg;
  vpx_image_t img;
  int w, h, fps, started;
  long long first_us;
};

struct venc * venc_new(int w, int h, int fps, int kbps)
{
  struct venc * v = calloc(1, sizeof *v);
  if (!v || w < 16 || h < 16 || (w | h) & 1 || fps < 1) { free(v); return NULL; }
  if (vpx_codec_enc_config_default(vpx_codec_vp8_cx(), &v->cfg, 0) != VPX_CODEC_OK) { free(v); return NULL; }
  v->w = w; v->h = h; v->fps = fps;
  v->cfg.g_w = (unsigned)w;
  v->cfg.g_h = (unsigned)h;
  v->cfg.g_timebase.num = 1;
  v->cfg.g_timebase.den = 90000;             /* (RTP's clock) */
  v->cfg.g_threads = 1;
  v->cfg.g_lag_in_frames = 0;
  v->cfg.g_error_resilient = 0;
  v->cfg.rc_end_usage = VPX_CBR;
  v->cfg.rc_target_bitrate = (unsigned)kbps;
  v->cfg.rc_dropframe_thresh = 30;
  v->cfg.rc_resize_allowed = 0;
  v->cfg.rc_min_quantizer = 2;
  v->cfg.rc_max_quantizer = 56;
  v->cfg.rc_undershoot_pct = 100;
  v->cfg.rc_overshoot_pct = 15;
  v->cfg.rc_buf_initial_sz = 500;
  v->cfg.rc_buf_optimal_sz = 600;
  v->cfg.rc_buf_sz = 1000;
  v->cfg.kf_mode = VPX_KF_DISABLED;          /* (key frames when asked) */
  if (vpx_codec_enc_init(&v->ctx, vpx_codec_vp8_cx(), &v->cfg, 0) != VPX_CODEC_OK) { free(v); return NULL; }
  vpx_codec_control(&v->ctx, VP8E_SET_CPUUSED, -6);
  vpx_codec_control(&v->ctx, VP8E_SET_NOISE_SENSITIVITY, 0);
  vpx_codec_control(&v->ctx, VP8E_SET_STATIC_THRESHOLD, 1);
  vpx_codec_control(&v->ctx, VP8E_SET_TOKEN_PARTITIONS, VP8_ONE_TOKENPARTITION);
  vpx_codec_control(&v->ctx, VP8E_SET_MAX_INTRA_BITRATE_PCT, 900);
  vpx_img_wrap(&v->img, VPX_IMG_FMT_I420, (unsigned)w, (unsigned)h, 1, NULL);
  return v;
}

int venc_encode(struct venc * v, const uint8_t * i420, long long us, int key, uint8_t * out, int cap, int * key_out)
{
  const vpx_codec_cx_pkt_t * pkt;
  vpx_codec_iter_t iter = NULL;
  int n = 0;
  long long pts;
  if (!v->started) { v->first_us = us; v->started = 1; key = 1; }
  pts = (us - v->first_us) * 9 / 100;
  v->img.planes[VPX_PLANE_Y] = (unsigned char *)i420;
  v->img.planes[VPX_PLANE_U] = (unsigned char *)i420 + v->w * v->h;
  v->img.planes[VPX_PLANE_V] = (unsigned char *)i420 + v->w * v->h + (v->w / 2) * (v->h / 2);
  v->img.stride[VPX_PLANE_Y] = v->w;
  v->img.stride[VPX_PLANE_U] = v->img.stride[VPX_PLANE_V] = v->w / 2;
  if (vpx_codec_encode(&v->ctx, &v->img, pts, (unsigned long)(90000 / v->fps), key ? VPX_EFLAG_FORCE_KF : 0,
                       VPX_DL_REALTIME) != VPX_CODEC_OK) return -1;
  *key_out = 0;
  while ((pkt = vpx_codec_get_cx_data(&v->ctx, &iter)))
    if (pkt->kind == VPX_CODEC_CX_FRAME_PKT) {
      if (n + (int)pkt->data.frame.sz > cap) return -1;
      memcpy(out + n, pkt->data.frame.buf, pkt->data.frame.sz);
      n += (int)pkt->data.frame.sz;
      if (pkt->data.frame.flags & VPX_FRAME_IS_KEY) *key_out = 1;
    }
  return n;
}

void venc_rate(struct venc * v, int kbps)
{
  if (kbps < 30) kbps = 30;
  v->cfg.rc_target_bitrate = (unsigned)kbps;
  vpx_codec_enc_config_set(&v->ctx, &v->cfg);
}

void venc_free(struct venc * v)
{
  if (!v) return;
  vpx_codec_destroy(&v->ctx);
  free(v);
}
