/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* hevcparse.h's. The numbers in brackets are H.265's sections. */

#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include <stdarg.h>
#include "hevcparse.h"

/* ---- bits: over the NAL unit as it is, the emulation prevention bytes
   (00 00 03) stepped over, so that a place in it stays the stream's ---- */

struct bits {
  const uint8_t * p;
  size_t n, at;                     /* bytes; the byte read now */
  int bit, zeros, error;            /* its next bit; the zero bytes before it */
  long read;                        /* the bits read */
};

static void b_init(struct bits * b, const uint8_t * p, size_t n) { memset(b, 0, sizeof *b); b->p = p; b->n = n; }

static unsigned u1(struct bits * b)
{
  unsigned v;
  if (b->at >= b->n) { b->error = 1; return 0; }
  v = (b->p[b->at] >> (7 - b->bit)) & 1;
  b->read++;
  if (++b->bit == 8) {
    b->bit = 0;
    b->zeros = b->p[b->at] == 0 ? b->zeros + 1 : 0;
    b->at++;
    if (b->zeros >= 2 && b->at < b->n && b->p[b->at] == 3) { b->at++; b->zeros = 0; }
  }
  return v;
}

static unsigned un(struct bits * b, int n) { unsigned v = 0; while (n-- > 0) v = v << 1 | u1(b); return v; }
static void skip(struct bits * b, int n) { while (n-- > 0 && !b->error) u1(b); }

static unsigned ue(struct bits * b)
{
  int z = 0;
  while (!u1(b)) if (b->error || ++z > 31) { b->error = 1; return 0; }
  return z == 0 ? 0 : (unsigned)((1ull << z) - 1 + un(b, z));
}

static int se(struct bits * b) { unsigned k = ue(b); return k & 1 ? (int)((k + 1) / 2) : -(int)(k / 2); }

/* a ue(v) of at most max: else the stream is refused */
static int uem(struct bits * b, unsigned max) { unsigned v = ue(b); if (v > max) { b->error = 1; return 0; } return (int)v; }
static int sem(struct bits * b, int lo, int hi) { int v = se(b); if (v < lo || v > hi) { b->error = 1; return 0; } return v; }

static int fail(struct hevc_parser * p, const char * fmt, ...) __attribute__((format(printf, 2, 3)));
static int fail(struct hevc_parser * p, const char * fmt, ...)
{
  va_list a;
  va_start(a, fmt);
  vsnprintf(p->error, sizeof p->error, fmt, a);
  va_end(a);
  return -1;
}

static int clog2(unsigned v) { int n = 0; while ((1u << n) < v) n++; return n; }   /* Ceil(Log2(v)) */

/* ---- scaling lists (7.3.4, 7.4.5) ---- */

static uint8_t diag4[16], diag8[64];        /* 6.5.3: the up-right diagonal scan's places, raster */

static void diag(uint8_t * d, int n)
{
  int i = 0, x = 0, y = 0;
  while (i < n * n) {
    while (y >= 0) {
      if (x < n && y < n) d[i++] = (uint8_t)(y * n + x);
      y--; x++;
    }
    y = x; x = 0;
  }
}

/* Tables 7-6, in the scan's order */
static const uint8_t def_intra[64] = {
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 16, 17, 16, 17, 18, 17, 18, 18, 17, 18, 21, 19, 20, 21, 20, 19, 21, 24, 22, 22, 24,
  24, 22, 22, 24, 25, 25, 27, 30, 27, 25, 25, 29, 31, 35, 35, 31, 29, 36, 41, 44, 41, 36, 47, 54, 54, 47, 65, 70, 65, 88, 88, 115 };
static const uint8_t def_inter[64] = {
  16, 16, 16, 16, 16, 16, 16, 16, 16, 16, 17, 17, 17, 17, 17, 18, 18, 18, 18, 18, 18, 20, 20, 20, 20, 20, 20, 20, 24, 24, 24, 24,
  24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 28, 28, 28, 28, 28, 28, 33, 33, 33, 33, 33, 41, 41, 41, 41, 54, 54, 54, 71, 71, 91 };

static uint8_t * sl_list(struct hevc_scaling * s, int size, int m)
{
  return size == 0 ? s->l4[m] : size == 1 ? s->l8[m] : size == 2 ? s->l16[m] : s->l32[m];
}

static void sl_default(struct hevc_scaling * s, int size, int m)
{
  int i, inter = size == 3 ? m == 1 : m >= 3;
  if (size == 0) { memset(s->l4[m], 16, 16); return; }
  for (i = 0; i < 64; i++) sl_list(s, size, m)[diag8[i]] = (inter ? def_inter : def_intra)[i];
  if (size == 2) s->dc16[m] = 16;
  if (size == 3) s->dc32[m] = 16;
}

static void sl_defaults(struct hevc_scaling * s)
{
  int size, m;
  for (size = 0; size < 4; size++) for (m = 0; m < (size == 3 ? 2 : 6); m++) sl_default(s, size, m);
}

static void scaling_list_data(struct bits * b, struct hevc_scaling * s)
{
  int size, m, i;
  for (size = 0; size < 4; size++)
    for (m = 0; m < (size == 3 ? 2 : 6); m++) {
      uint8_t * l = sl_list(s, size, m);
      int n = size == 0 ? 16 : 64;
      if (!u1(b)) {                         /* scaling_list_pred_mode_flag */
        int delta = uem(b, (unsigned)m);
        if (delta == 0) sl_default(s, size, m);
        else {
          memcpy(l, sl_list(s, size, m - delta), (size_t)n);
          if (size == 2) s->dc16[m] = s->dc16[m - delta];
          if (size == 3) s->dc32[m] = s->dc32[m - delta];
        }
      } else {
        int next = 8;
        if (size > 1) {
          next = sem(b, -7, 247) + 8;
          if (size == 2) s->dc16[m] = (uint8_t)next; else s->dc32[m] = (uint8_t)next;
        }
        for (i = 0; i < n; i++) {
          next = (next + sem(b, -128, 127) + 256) & 255;
          l[size == 0 ? diag4[i] : diag8[i]] = (uint8_t)next;
        }
      }
    }
}

/* ---- parameter sets (7.3.2) ---- */

/* profile_tier_level(1, max_sub_layers - 1): general_profile_idc, or the
   least of Main, Main 10 and Main Still that the stream is compatible with */
static int profile_tier_level(struct bits * b, int subs, int * level)
{
  int i, profile, present[8][2];
  unsigned compat;
  skip(b, 3);
  profile = (int)un(b, 5);
  compat = un(b, 32);
  for (i = 1; i <= 3; i++) if (profile > 3 && (compat >> (31 - i) & 1)) profile = i;
  skip(b, 48);
  *level = (int)un(b, 8);
  for (i = 0; i < subs - 1; i++) { present[i][0] = (int)u1(b); present[i][1] = (int)u1(b); }
  if (subs > 1) for (i = subs - 1; i < 8; i++) skip(b, 2);
  for (i = 0; i < subs - 1; i++) { if (present[i][0]) skip(b, 88); if (present[i][1]) skip(b, 8); }
  return profile;
}

/* st_ref_pic_set(idx) of num (7.3.7, 7.4.8); in a slice's header idx = num */
static void st_ref_pic_set(struct bits * b, struct hevc_rps * all, int idx, int num, struct hevc_rps * r)
{
  int i, j;
  struct hevc_rps o;
  memset(&o, 0, sizeof o);
  if (idx && u1(b)) {                       /* inter_ref_pic_set_prediction_flag */
    int back = idx == num ? uem(b, (unsigned)(idx - 1)) + 1 : 1, sign, d, total;
    const struct hevc_rps * f = &all[idx - back];
    uint8_t used[33], use_delta[33];
    sign = (int)u1(b);
    d = (1 - 2 * sign) * (uem(b, 32767) + 1);
    total = f->nneg + f->npos;
    for (j = 0; j <= total; j++) {
      used[j] = (uint8_t)u1(b);
      use_delta[j] = used[j] ? 1 : (uint8_t)u1(b);
    }
#define ADD(s, n, dp, u) do { if (o.n < 16) { o.delta[s][o.n] = dp; o.used[s][o.n++] = u; } else b->error = 1; } while (0)
    for (i = f->npos - 1; i >= 0; i--) { int dp = f->delta[1][i] + d; if (dp < 0 && use_delta[f->nneg + i]) ADD(0, nneg, dp, used[f->nneg + i]); }
    if (d < 0 && use_delta[total]) ADD(0, nneg, d, used[total]);
    for (i = 0; i < f->nneg; i++) { int dp = f->delta[0][i] + d; if (dp < 0 && use_delta[i]) ADD(0, nneg, dp, used[i]); }
    for (i = f->nneg - 1; i >= 0; i--) { int dp = f->delta[0][i] + d; if (dp > 0 && use_delta[i]) ADD(1, npos, dp, used[i]); }
    if (d > 0 && use_delta[total]) ADD(1, npos, d, used[total]);
    for (i = 0; i < f->npos; i++) { int dp = f->delta[1][i] + d; if (dp > 0 && use_delta[f->nneg + i]) ADD(1, npos, dp, used[f->nneg + i]); }
#undef ADD
  } else {
    int at = 0;
    o.nneg = uem(b, 16);
    o.npos = uem(b, 16);
    for (i = 0; i < o.nneg; i++) { at -= uem(b, 32767) + 1; o.delta[0][i] = at; o.used[0][i] = (uint8_t)u1(b); }
    at = 0;
    for (i = 0; i < o.npos; i++) { at += uem(b, 32767) + 1; o.delta[1][i] = at; o.used[1][i] = (uint8_t)u1(b); }
  }
  if (o.nneg + o.npos > 16) b->error = 1;
  if (b->error) memset(&o, 0, sizeof o);
  *r = o;
}

static int parse_sps(struct hevc_parser * p, const uint8_t * nal, size_t n)
{
  struct bits b;
  struct hevc_sps * s = calloc(1, sizeof *s);
  int i, all, chroma, l = 0, r = 0, t = 0, bo = 0, rv = -1;
  if (!s) return fail(p, "out of memory");
  b_init(&b, nal + 2, n - 2);
  skip(&b, 4);
  s->max_sub_layers = (int)un(&b, 3) + 1;
  s->temporal_id_nesting = (int)u1(&b);
  if (s->max_sub_layers > 7) { fail(p, "SPS: 8 sub-layers"); goto out; }
  s->profile = profile_tier_level(&b, s->max_sub_layers, &s->level);
  s->id = uem(&b, 15);
  chroma = uem(&b, 3);
  if (b.error) { fail(p, "SPS: corrupt"); goto out; }
  if (chroma != 1) { fail(p, "SPS: chroma format %d (4:2:0 only)", chroma); goto out; }
  if (s->profile > 3) { fail(p, "SPS: profile %d (Main and Main 10 only)", s->profile); goto out; }
  s->width = uem(&b, 16384);
  s->height = uem(&b, 16384);
  if (u1(&b)) { l = 2 * uem(&b, 8192); r = 2 * uem(&b, 8192); t = 2 * uem(&b, 8192); bo = 2 * uem(&b, 8192); }
  s->crop_x = l; s->crop_y = t; s->crop_w = s->width - l - r; s->crop_h = s->height - t - bo;
  s->bit_depth = uem(&b, 8) + 8;
  i = uem(&b, 8) + 8;
  if (!b.error && (i != s->bit_depth || (i != 8 && i != 10))) { fail(p, "SPS: %d and %d bits (8 or 10 only)", s->bit_depth, i); goto out; }
  s->log2_max_poc_lsb = uem(&b, 12) + 4;
  all = (int)u1(&b);
  for (i = all ? 0 : s->max_sub_layers - 1; i < s->max_sub_layers; i++) {   /* (the last: the highest sub-layer's) */
    s->max_dec_pic_buffering = uem(&b, 15) + 1;
    s->max_num_reorder = uem(&b, 15);
    s->max_latency_increase = (int)(ue(&b) - 1);
  }
  s->log2_min_cb = uem(&b, 3) + 3;
  s->log2_ctb = s->log2_min_cb + uem(&b, 3);
  s->log2_min_tb = uem(&b, 3) + 2;
  s->log2_max_tb = s->log2_min_tb + uem(&b, 3);
  s->max_tr_depth_inter = uem(&b, 4);
  s->max_tr_depth_intra = uem(&b, 4);
  if ((s->scaling_enabled = (int)u1(&b))) {
    sl_defaults(&s->sl);
    if (u1(&b)) scaling_list_data(&b, &s->sl);
  }
  s->amp = (int)u1(&b);
  s->sao = (int)u1(&b);
  if ((s->pcm = (int)u1(&b))) {
    s->pcm_depth_luma = (int)un(&b, 4) + 1;
    s->pcm_depth_chroma = (int)un(&b, 4) + 1;
    s->log2_min_pcm = uem(&b, 2) + 3;
    s->log2_max_pcm = s->log2_min_pcm + uem(&b, 2);
    s->pcm_loop_filter_disabled = (int)u1(&b);
  }
  s->nrps = uem(&b, 64);
  for (i = 0; i < s->nrps && !b.error; i++) st_ref_pic_set(&b, s->rps, i, s->nrps, &s->rps[i]);
  if ((s->long_term_present = (int)u1(&b))) {
    s->nlt = uem(&b, 32);
    for (i = 0; i < s->nlt; i++) { s->lt_poc_lsb[i] = (int)un(&b, s->log2_max_poc_lsb); s->lt_used[i] = (uint8_t)u1(&b); }
  }
  s->temporal_mvp = (int)u1(&b);
  s->strong_intra = (int)u1(&b);
  s->matrix_coeffs = s->transfer = 2;
  if (u1(&b)) {                             /* the VUI (E.2.1), as far as the colours */
    if (u1(&b) && un(&b, 8) == 255) skip(&b, 32);
    if (u1(&b)) u1(&b);
    if (u1(&b)) {
      skip(&b, 3);
      s->full_range = (int)u1(&b);
      if (u1(&b)) { skip(&b, 8); s->transfer = (int)un(&b, 8); s->matrix_coeffs = (int)un(&b, 8); }
    }
  }
  if (b.error || s->log2_ctb < 4 || s->log2_ctb > 6 || s->log2_max_tb > 5 || s->log2_max_tb > s->log2_ctb || s->log2_min_tb >= s->log2_min_cb ||
      s->width < 8 || s->height < 8 || s->crop_w <= 0 || s->crop_h <= 0 || (s->width | s->height) & ((1 << s->log2_min_cb) - 1) ||
      s->max_dec_pic_buffering > 16 || s->max_num_reorder >= s->max_dec_pic_buffering) {
    fail(p, "SPS: corrupt");
    goto out;
  }
  s->valid = 1;
  p->sps[s->id] = *s;
  rv = 0;
out:
  free(s);
  return rv;
}

static int parse_pps(struct hevc_parser * p, const uint8_t * nal, size_t n)
{
  struct bits b;
  struct hevc_pps s;
  int i;
  memset(&s, 0, sizeof s);
  b_init(&b, nal + 2, n - 2);
  s.id = uem(&b, 63);
  s.sps_id = uem(&b, 15);
  s.dependent_slices = (int)u1(&b);
  s.output_flag_present = (int)u1(&b);
  s.extra_slice_bits = (int)un(&b, 3);
  s.sign_hiding = (int)u1(&b);
  s.cabac_init_present = (int)u1(&b);
  s.l0_default = uem(&b, 14) + 1;
  s.l1_default = uem(&b, 14) + 1;
  s.init_qp = 26 + sem(&b, -38, 25);
  s.constrained_intra = (int)u1(&b);
  s.transform_skip = (int)u1(&b);
  if ((s.cu_qp_delta = (int)u1(&b))) s.cu_qp_delta_depth = uem(&b, 3);
  s.cb_qp_offset = sem(&b, -12, 12);
  s.cr_qp_offset = sem(&b, -12, 12);
  s.slice_chroma_qp_present = (int)u1(&b);
  s.weighted_pred = (int)u1(&b);
  s.weighted_bipred = (int)u1(&b);
  s.transquant_bypass = (int)u1(&b);
  s.tiles = (int)u1(&b);
  s.wpp = (int)u1(&b);
  s.tile_cols = s.tile_rows = s.uniform = 1;
  s.loop_filter_across_tiles = 1;
  if (s.tiles) {
    s.tile_cols = uem(&b, 19) + 1;
    s.tile_rows = uem(&b, 21) + 1;
    s.uniform = (int)u1(&b);
    if (!s.uniform) {
      for (i = 0; i < s.tile_cols - 1; i++) s.col_w[i] = uem(&b, 1100) + 1;
      for (i = 0; i < s.tile_rows - 1; i++) s.row_h[i] = uem(&b, 1100) + 1;
    }
    s.loop_filter_across_tiles = (int)u1(&b);
  }
  s.loop_filter_across_slices = (int)u1(&b);
  if (u1(&b)) {
    s.deblocking_override = (int)u1(&b);
    s.deblocking_disabled = (int)u1(&b);
    if (!s.deblocking_disabled) { s.beta_div2 = sem(&b, -6, 6); s.tc_div2 = sem(&b, -6, 6); }
  }
  if ((s.scaling_present = (int)u1(&b))) { sl_defaults(&s.sl); scaling_list_data(&b, &s.sl); }
  s.lists_modification = (int)u1(&b);
  s.log2_par_mrg = uem(&b, 4) + 2;
  s.slice_ext = (int)u1(&b);
  if (b.error) return fail(p, "PPS: corrupt");
  s.valid = 1;
  p->pps[s.id] = s;
  return 0;
}

void hevc_tiles(const struct hevc_sps * s, const struct hevc_pps * p, int * col, int * row)
{
  int i, w = (s->width + (1 << s->log2_ctb) - 1) >> s->log2_ctb, h = (s->height + (1 << s->log2_ctb) - 1) >> s->log2_ctb;
  col[0] = row[0] = 0;
  for (i = 0; i < p->tile_cols; i++)
    col[i + 1] = i == p->tile_cols - 1 ? w : p->uniform ? (i + 1) * w / p->tile_cols : col[i] + p->col_w[i];
  for (i = 0; i < p->tile_rows; i++)
    row[i + 1] = i == p->tile_rows - 1 ? h : p->uniform ? (i + 1) * h / p->tile_rows : row[i] + p->row_h[i];
}

/* ---- a slice segment's header (7.3.6) ---- */

/* what the first slice says of the reference pictures (8.3.2) */
struct refset {
  struct hevc_rps st;
  int nlt, lt_poc[33], lt_msb[33];
  uint8_t lt_used[33];
};

static void pred_weights(struct bits * b, struct hevc_slice * s)
{
  struct hevc_weights * w = &s->w;
  int l, i, k;
  w->luma_denom = uem(b, 7);
  w->chroma_denom = w->luma_denom + sem(b, -7, 7);
  if (w->chroma_denom < 0 || w->chroma_denom > 7) { b->error = 1; return; }
  for (l = 0; l < (s->type == HEVC_B ? 2 : 1); l++) {
    uint8_t lf[16], cf[16];
    /* (a flag is left out only for a reference to the picture itself, or
       of another layer: neither here) */
    for (i = 0; i < s->nref[l]; i++) lf[i] = (uint8_t)u1(b);
    for (i = 0; i < s->nref[l]; i++) cf[i] = (uint8_t)u1(b);
    for (i = 0; i < s->nref[l]; i++) {
      w->luma[l][i] = (int16_t)(1 << w->luma_denom);
      w->luma_off[l][i] = 0;
      if (lf[i]) { w->luma[l][i] = (int16_t)(w->luma[l][i] + sem(b, -128, 127)); w->luma_off[l][i] = (int16_t)sem(b, -128, 127); }
      for (k = 0; k < 2; k++) {
        w->chroma[l][i][k] = (int16_t)(1 << w->chroma_denom);
        w->chroma_off[l][i][k] = 0;
        if (cf[i]) {
          int o;
          w->chroma[l][i][k] = (int16_t)(w->chroma[l][i][k] + sem(b, -128, 127));
          o = 128 + sem(b, -512, 511) - ((128 * w->chroma[l][i][k]) >> w->chroma_denom);
          w->chroma_off[l][i][k] = (int16_t)(o < -128 ? -128 : o > 127 ? 127 : o);
        }
      }
    }
  }
}

static int slice_header(struct hevc_parser * p, const uint8_t * nal, size_t n, struct hevc_slice * s, struct refset * rs, int is_first)
{
  struct bits b;
  const struct hevc_pps * pps;
  const struct hevc_sps * sps;
  int i, k, ctbs, id, type = nal[0] >> 1 & 63, first, noout = 0, dependent = 0, address = 0, total;
  b_init(&b, nal + 2, n - 2);
  first = (int)u1(&b);
  if (type >= 16 && type <= 23) noout = (int)u1(&b);
  id = uem(&b, 63);
  if (first != is_first) return fail(p, first ? "a second picture in the access unit" : "a picture without its first slice");
  if (first) {                              /* the parameter sets it uses, from here on */
    if (b.error || !p->pps[id].valid || !p->sps[p->pps[id].sps_id].valid) return fail(p, "a slice without its parameter sets");
    p->active_pps = p->pps[id];
    p->active = p->sps[p->active_pps.sps_id];
  } else if (id != p->active_pps.id) {
    if (b.error || !p->pps[id].valid || p->pps[id].sps_id != p->active_pps.sps_id) return fail(p, "a slice without its parameter sets");
    /* (a picture's slices may name different PPSs: a decoder driven a
       picture at a time takes one) */
    return fail(p, "slices with different PPSs");
  }
  pps = &p->active_pps;
  sps = &p->active;
  ctbs = ((sps->width + (1 << sps->log2_ctb) - 1) >> sps->log2_ctb) * ((sps->height + (1 << sps->log2_ctb) - 1) >> sps->log2_ctb);
  if (!first) {
    if (pps->dependent_slices) dependent = (int)u1(&b);
    address = (int)un(&b, clog2((unsigned)ctbs));
    if (address <= 0 || address >= ctbs) return fail(p, "a slice's address past the picture");
  }
  if (dependent) *s = p->slices[p->nslices - 1];   /* (the header of the slice it goes on) */
  else memset(s, 0, sizeof *s);
  s->nal_type = type;
  s->temporal_id = (nal[1] & 7) - 1;
  s->first = first; s->no_output_of_prior = noout; s->pps_id = id; s->dependent = dependent; s->address = address;
  s->entry_points = 0;
  if (!dependent) {
    memset(rs, 0, sizeof *rs);
    skip(&b, pps->extra_slice_bits);
    s->type = uem(&b, 2);
    s->output = pps->output_flag_present ? (int)u1(&b) : 1;
    if (type != 19 && type != 20) {
      s->poc_lsb = (int)un(&b, sps->log2_max_poc_lsb);
      if (!u1(&b)) {
        long from = b.read;
        st_ref_pic_set(&b, (struct hevc_rps *)sps->rps, sps->nrps, sps->nrps, &rs->st);
        s->st_rps_bits = (int)(b.read - from);
      }
      else if (sps->nrps == 0) return fail(p, "a slice's reference picture set: none in the SPS");
      else {
        i = sps->nrps > 1 ? (int)un(&b, clog2((unsigned)sps->nrps)) : 0;
        if (i >= sps->nrps) return fail(p, "a slice's reference picture set: %d of %d", i, sps->nrps);
        rs->st = sps->rps[i];
      }
      if (sps->long_term_present) {
        int nsps = sps->nlt > 0 ? uem(&b, (unsigned)sps->nlt) : 0, cycle = 0;
        rs->nlt = nsps + uem(&b, 16);
        if (rs->nlt > 16) return fail(p, "%d long-term reference pictures", rs->nlt);
        for (i = 0; i < rs->nlt; i++) {
          if (i < nsps) {
            k = sps->nlt > 1 ? (int)un(&b, clog2((unsigned)sps->nlt)) : 0;
            if (k >= sps->nlt) return fail(p, "a long-term reference picture: %d of %d", k, sps->nlt);
            rs->lt_poc[i] = sps->lt_poc_lsb[k];
            rs->lt_used[i] = sps->lt_used[k];
          } else { rs->lt_poc[i] = (int)un(&b, sps->log2_max_poc_lsb); rs->lt_used[i] = (uint8_t)u1(&b); }
          if (i == 0 || i == nsps) cycle = 0;
          if ((rs->lt_msb[i] = (int)u1(&b))) cycle += (int)ue(&b);
          /* (the picture's POC less its LSBs, added by the caller) */
          if (rs->lt_msb[i]) rs->lt_poc[i] -= s->poc_lsb + (int)((unsigned)cycle << sps->log2_max_poc_lsb);
        }
      }
      if (sps->temporal_mvp) s->temporal_mvp = (int)u1(&b);
    }
    if (sps->sao) { s->sao_luma = (int)u1(&b); s->sao_chroma = (int)u1(&b); }
    s->collocated_l0 = 1;
    if (s->type != HEVC_I) {
      s->nref[0] = pps->l0_default;
      s->nref[1] = s->type == HEVC_B ? pps->l1_default : 0;
      if (u1(&b)) { s->nref[0] = uem(&b, 14) + 1; if (s->type == HEVC_B) s->nref[1] = uem(&b, 14) + 1; }
      for (total = 0, i = 0; i < rs->st.nneg; i++) total += rs->st.used[0][i];
      for (i = 0; i < rs->st.npos; i++) total += rs->st.used[1][i];
      for (i = 0; i < rs->nlt; i++) total += rs->lt_used[i];
      if (total == 0) return fail(p, "a P or B slice without a reference picture");
      if (pps->lists_modification && total > 1)
        for (k = 0; k < (s->type == HEVC_B ? 2 : 1); k++)
          if ((s->modification[k] = (int)u1(&b)))
            for (i = 0; i < s->nref[k]; i++) if ((s->list_entry[k][i] = (uint8_t)un(&b, clog2((unsigned)total))) >= total) b.error = 1;
      if (s->type == HEVC_B) s->mvd_l1_zero = (int)u1(&b);
      if (pps->cabac_init_present) s->cabac_init = (int)u1(&b);
      if (s->temporal_mvp) {
        if (s->type == HEVC_B) s->collocated_l0 = (int)u1(&b);
        i = s->nref[s->collocated_l0 ? 0 : 1];
        if (i > 1) s->collocated_ref = uem(&b, (unsigned)i - 1);
      }
      if ((pps->weighted_pred && s->type == HEVC_P) || (pps->weighted_bipred && s->type == HEVC_B)) pred_weights(&b, s);
      s->merge_cand = 5 - uem(&b, 4);
    }
    s->qp = pps->init_qp + se(&b);
    if (pps->slice_chroma_qp_present) { s->cb_qp_offset = sem(&b, -12, 12); s->cr_qp_offset = sem(&b, -12, 12); }
    i = pps->deblocking_override ? (int)u1(&b) : 0;
    s->deblocking_disabled = pps->deblocking_disabled;
    s->beta_div2 = pps->beta_div2;
    s->tc_div2 = pps->tc_div2;
    if (i) {
      s->deblocking_disabled = (int)u1(&b);
      if (!s->deblocking_disabled) { s->beta_div2 = sem(&b, -6, 6); s->tc_div2 = sem(&b, -6, 6); }
    }
    s->loop_filter_across = pps->loop_filter_across_slices;
    if (pps->loop_filter_across_slices && (s->sao_luma || s->sao_chroma || !s->deblocking_disabled)) s->loop_filter_across = (int)u1(&b);
  }
  if (pps->tiles || pps->wpp) {
    int points = uem(&b, 440 * 22), bits;
    s->entry_points = points;
    if (points > 0) {
      bits = uem(&b, 31) + 1;
      for (i = 0; i < points && !b.error; i++) skip(&b, bits);
    }
  }
  if (pps->slice_ext) { i = uem(&b, 256); skip(&b, 8 * i); }
  if (!u1(&b)) b.error = 1;                 /* byte_alignment(): a 1, then zeros */
  while (b.bit && !b.error) u1(&b);
  if (b.error || b.at >= b.n) return fail(p, "a slice's header: corrupt");
  s->data = b.at + 2;
  return 0;
}

/* ---- the decoded picture buffer ---- */

void hevc_parser_init(struct hevc_parser * p)
{
  memset(p, 0, sizeof *p);
  diag(diag4, 4);
  diag(diag8, 8);
  p->eos = 1;
}

void hevc_parser_free(struct hevc_parser * p) { free(p->slices); p->slices = NULL; p->cap = p->nslices = 0; }

void hevc_parser_reset(struct hevc_parser * p)
{
  int i;
  /* (a surface the caller holds stays its until hevc_release) */
  for (i = 0; i < p->nqueue; i++) p->dpb[p->queue[i]].queued = 0;
  p->nqueue = 0;
  for (i = 0; i < HEVC_SURFACES; i++) p->dpb[i].used = p->dpb[i].ref = p->dpb[i].output = 0;
  p->started = 0;
  p->eos = 1;
}

/* the picture first in output order chosen to be shown: 1, or 0 */
static int bump(struct hevc_parser * p)
{
  int i, k = -1;
  for (i = 0; i < HEVC_SURFACES; i++)
    if (p->dpb[i].used && p->dpb[i].output && (k < 0 || p->dpb[i].poc < p->dpb[k].poc)) k = i;
  if (k < 0) return 0;
  p->dpb[k].output = 0;
  p->dpb[k].queued = 1;
  p->queue[p->nqueue++] = k;
  return 1;
}

/* the pictures neither to be shown nor referred to out of the DPB */
static void clean(struct hevc_parser * p)
{
  int i;
  for (i = 0; i < HEVC_SURFACES; i++) if (p->dpb[i].used && !p->dpb[i].output && !p->dpb[i].ref) p->dpb[i].used = 0;
}

static int waiting(const struct hevc_parser * p, int * latency)
{
  int i, n = 0;
  *latency = 0;
  for (i = 0; i < HEVC_SURFACES; i++) if (p->dpb[i].used && p->dpb[i].output) { n++; if (p->dpb[i].latency > *latency) *latency = p->dpb[i].latency; }
  return n;
}

static int over(const struct hevc_parser * p)
{
  const struct hevc_sps * s = &p->active;
  int latency, n = waiting(p, &latency);
  return n > s->max_num_reorder || (n && s->max_latency_increase >= 0 && latency >= s->max_num_reorder + s->max_latency_increase);
}

int hevc_next(struct hevc_parser * p, struct hevc_shown * o)
{
  struct hevc_frame * f;
  if (p->nqueue == 0) return 0;
  o->surface = p->queue[0];
  memmove(p->queue, p->queue + 1, (size_t)--p->nqueue * sizeof p->queue[0]);
  f = &p->dpb[o->surface];
  o->poc = f->poc; o->pts = f->pts;
  o->x = f->cx; o->y = f->cy; o->w = f->cw; o->h = f->ch;
  o->depth = f->depth; o->full_range = f->full_range; o->matrix = f->matrix;
  return 1;
}

void hevc_release(struct hevc_parser * p, int surface)
{
  if (surface >= 0 && surface < HEVC_SURFACES) p->dpb[surface].queued = 0;
}

void hevc_flush(struct hevc_parser * p)
{
  int i;
  while (bump(p)) ;
  for (i = 0; i < HEVC_SURFACES; i++) p->dpb[i].ref = 0;
  clean(p);
  p->eos = 1;                               /* (what follows starts a sequence) */
}

/* the picture of that POC (msb: all of it; else its LSBs) kept for reference */
static int find(const struct hevc_parser * p, int poc, int msb)
{
  int i, mask = (1 << p->active.log2_max_poc_lsb) - 1;
  for (i = 0; i < HEVC_SURFACES; i++)
    if (p->dpb[i].used && p->dpb[i].ref && (msb ? p->dpb[i].poc == poc : (p->dpb[i].poc & mask) == poc)) return i;
  return -1;
}

/* the slices' lists (8.3.4) from the current picture's sets, each a list
   of indices into its refs */
static void lists(struct hevc_slice * s, const uint8_t set[3][16], const int * n)
{
  static const uint8_t order[2][3] = { { 0, 1, 2 }, { 1, 0, 2 } };
  int k, i, j, total = n[0] + n[1] + n[2];
  for (k = 0; k < 2 && total; k++) {
    uint8_t t[48];
    int m = 0, want = s->nref[k] > total ? s->nref[k] : total;
    while (m < want)
      for (j = 0; j < 3; j++) for (i = 0; i < n[order[k][j]] && m < want; i++) t[m++] = set[order[k][j]][i];
    for (i = 0; i < s->nref[k]; i++) s->ref[k][i] = s->modification[k] ? t[s->list_entry[k][i]] : t[i];
  }
}

/* the picture of the slices parsed: its POC, its references, its surface */
static int picture(struct hevc_parser * p, const struct refset * rs, long long pts, struct hevc_picture * pic)
{
  const struct hevc_sps * sps = &p->active;
  struct hevc_slice * s = &p->slices[0];
  int irap = s->nal_type >= 16 && s->nal_type <= 23, idr = s->nal_type == 19 || s->nal_type == 20;
  int rasl = s->nal_type == 8 || s->nal_type == 9, radl = s->nal_type == 6 || s->nal_type == 7;
  int max = 1 << sps->log2_max_poc_lsb, msb = 0, poc, i, k, missing = 0, keep[HEVC_SURFACES], n[3] = { 0, 0, 0 }, surface;
  uint8_t set[3][16];
  if (irap) p->no_rasl = idr || s->nal_type <= 18 || p->eos || !p->started;
  else if (!p->started) { p->dropped++; return 0; }
  if (irap) { p->started = 1; p->eos = 0; }
  if (rasl && p->no_rasl) return 0;         /* (its references are before the stream's entry) */
  /* 8.3.1 */
  if (!(irap && p->no_rasl)) {
    int plsb = p->prev_tid0_poc & (max - 1), pmsb = p->prev_tid0_poc - plsb;
    msb = s->poc_lsb < plsb && plsb - s->poc_lsb >= max / 2 ? pmsb + max : s->poc_lsb > plsb && s->poc_lsb - plsb > max / 2 ? pmsb - max : pmsb;
  }
  poc = msb + s->poc_lsb;
  if (s->temporal_id == 0 && !rasl && !radl && !(s->nal_type <= 14 && !(s->nal_type & 1))) p->prev_tid0_poc = poc;
  pic->poc = poc;
  /* 8.3.2: the pictures kept; the others no longer references */
  memset(keep, 0, sizeof keep);
  pic->nrefs = 0;
  if (!(irap && p->no_rasl)) {
#define REF(f, l) (pic->refs[pic->nrefs].surface = (f), pic->refs[pic->nrefs].poc = p->dpb[f].poc, pic->refs[pic->nrefs].long_term = (l), pic->nrefs++)
    for (i = 0; i < rs->nlt; i++) {
      int f = find(p, rs->lt_msb[i] ? poc + rs->lt_poc[i] : rs->lt_poc[i], rs->lt_msb[i]);
      if (f < 0) { missing |= rs->lt_used[i]; continue; }
      if (!keep[f] && pic->nrefs < HEVC_MAX_REFS) { keep[f] = 2; if (rs->lt_used[i]) set[2][n[2]++] = (uint8_t)pic->nrefs; REF(f, 1); }
    }
    for (k = 0; k < 2; k++)
      for (i = 0; i < (k ? rs->st.npos : rs->st.nneg); i++) {
        int f = find(p, poc + rs->st.delta[k][i], 1);
        if (f < 0 || p->dpb[f].ref != 1) { missing |= rs->st.used[k][i]; continue; }
        if (!keep[f] && pic->nrefs < HEVC_MAX_REFS) { keep[f] = 1; if (rs->st.used[k][i]) set[k][n[k]++] = (uint8_t)pic->nrefs; REF(f, 0); }
      }
#undef REF
  }
  for (i = 0; i < HEVC_SURFACES; i++) if (p->dpb[i].used) p->dpb[i].ref = keep[i];
  /* C.5.2.2: room for it (an IRAP that starts a sequence: those before it
     not shown if it says so, or if it is a CRA picture; else all shown) */
  if (irap && p->no_rasl) {
    if (s->no_output_of_prior || s->nal_type == 21) for (i = 0; i < HEVC_SURFACES; i++) p->dpb[i].output = 0;
    while (bump(p)) ;
  }
  clean(p);
  for (;;) {
    int full = 0;
    for (i = 0; i < HEVC_SURFACES; i++) full += p->dpb[i].used;
    if (!(over(p) || full >= sps->max_dec_pic_buffering) || !bump(p)) break;
    clean(p);
  }
  if (missing) { p->dropped++; return 0; }
  for (surface = 0; surface < HEVC_SURFACES && (p->dpb[surface].used || p->dpb[surface].queued); surface++) ;
  if (surface == HEVC_SURFACES) return fail(p, "no surface free");
  for (i = 0; i < p->nslices; i++) if (p->slices[i].type != HEVC_I) {
    if (n[0] + n[1] + n[2] == 0) return fail(p, "a P or B slice without a reference picture");
    for (k = 0; k < 2; k++) {
      int j;
      for (j = 0; j < p->slices[i].nref[k]; j++) if (p->slices[i].modification[k] && p->slices[i].list_entry[k][j] >= n[0] + n[1] + n[2]) return fail(p, "a reference list past its pictures");
    }
    lists(&p->slices[i], (const uint8_t (*)[16])set, n);
  }
  /* C.5.2.3: it is in the DPB (its own references first told) */
  for (i = 0; i < HEVC_SURFACES; i++) if (p->dpb[i].used && p->dpb[i].output) p->dpb[i].latency++;
  {
    struct hevc_frame * f = &p->dpb[surface];
    memset(f, 0, sizeof *f);
    f->used = 1; f->ref = 1; f->poc = poc; f->pts = pts;
    f->output = s->output;                  /* (a RASL left out above) */
    f->cx = sps->crop_x; f->cy = sps->crop_y; f->cw = sps->crop_w; f->ch = sps->crop_h;
    f->depth = sps->bit_depth; f->full_range = sps->full_range; f->matrix = sps->matrix_coeffs;
  }
  while (over(p) && bump(p)) ;
  pic->sps = sps;
  pic->pps = &p->active_pps;
  pic->scaling = !sps->scaling_enabled ? NULL : p->active_pps.scaling_present ? &p->active_pps.sl : &sps->sl;
  pic->surface = surface;
  pic->irap = irap; pic->idr = idr;
  pic->reference = !(s->nal_type <= 14 && !(s->nal_type & 1));
  pic->temporal_id = s->temporal_id;
  pic->nslices = p->nslices;
  pic->slices = p->slices;
  return 1;
}

/* Annex B: the next NAL unit from *at (its start, its length without the
   zeros after it): 1, or 0 */
static int next_nal(const uint8_t * b, size_t n, size_t * at, size_t * start, size_t * len)
{
  size_t i = *at, e;
  while (i + 3 <= n && !(b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1)) i++;
  if (i + 3 > n) return 0;
  *start = i += 3;
  while (i + 3 <= n && !(b[i] == 0 && b[i + 1] == 0 && b[i + 2] <= 1)) i++;
  e = i + 3 > n ? n : i;
  *at = e;
  while (e > *start && b[e - 1] == 0) e--;
  *len = e - *start;
  return 1;
}

int hevc_parse_au(struct hevc_parser * p, const uint8_t * au, size_t n, long long pts, struct hevc_picture * pic)
{
  size_t at = 0, st, len;
  struct refset rs, one;
  int eos = 0;
  p->nslices = 0;
  p->error[0] = 0;
  memset(&rs, 0, sizeof rs);
  while (next_nal(au, n, &at, &st, &len)) {
    const uint8_t * nal = au + st;
    int type;
    if (len < 3) { if (len == 2 && ((nal[0] >> 1 & 63) == 36 || (nal[0] >> 1 & 63) == 37)) eos = 1; continue; }
    type = nal[0] >> 1 & 63;
    if (((nal[0] & 1) << 5 | nal[1] >> 3) != 0 || !(nal[1] & 7)) continue;   /* (another layer's) */
    if (type == 33) { if (parse_sps(p, nal, len) < 0) return -1; }
    else if (type == 34) { if (parse_pps(p, nal, len) < 0) return -1; }
    else if (type == 36 || type == 37) eos = 1;
    else if (type <= 9 || (type >= 16 && type <= 21)) {
      if (p->nslices == p->cap) {
        int cap = p->cap ? p->cap * 2 : 16;
        struct hevc_slice * s = cap > 1024 ? NULL : realloc(p->slices, (size_t)cap * sizeof *s);
        if (!s) return fail(p, "too many slices");
        p->slices = s;
        p->cap = cap;
      }
      /* (the reference picture set is the same in all its slices) */
      if (slice_header(p, nal, len, &p->slices[p->nslices], p->nslices ? &one : &rs, p->nslices == 0) < 0) return -1;
      p->slices[p->nslices].nal = st;
      p->slices[p->nslices].nal_len = len;
      p->nslices++;
    }
  }
  if (p->nslices) {
    int r = picture(p, &rs, pts, pic);
    if (eos) p->eos = 1;
    return r;
  }
  if (eos) p->eos = 1;
  return 0;
}
