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
 * pihevc-check: services/vc/pihevc.c's command lists against the Linux
 * driver's own code (hevc_d_h265.c's functions, taken out of its source
 * by pihevc-check.py into linux_part.h, with stand-ins here for the
 * kernel's types), on a PC: every word of every picture of a raw HEVC
 * stream. No part of MyNOS.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdbool.h>
#include <stdint.h>
#include <linux/types.h>
#include <linux/videodev2.h>
#include <linux/v4l2-controls.h>
#include "../../services/vc/pihevc.h"

typedef uint8_t u8; typedef uint16_t u16; typedef uint32_t u32; typedef int32_t s32; typedef uint64_t dma_addr_t;
#undef __packed
#define __packed __attribute__((packed))
#define BIT(n) (1u << (n))
#define ALIGN(x, a) (((x) + (a) - 1) & ~((size_t)(a) - 1))
#define GFP_KERNEL 0
#define ENOMEM 12
#define kfree free
#define krealloc(p, n, f) realloc(p, n)
#define kmalloc_array(n, s, f) malloc((n) * (s))
#define v4l2_err(d, ...) fprintf(stderr, __VA_ARGS__)
#define v4l2_info(d, ...) ((void)0)
#define v4l2_warn v4l2_err
static unsigned roundup_pow_of_two(unsigned v) { unsigned n = 1; while (n < v) n <<= 1; return n; }
struct hevc_d_dev { int v4l2_dev; };
struct hevc_d_ctx { struct hevc_d_dev * dev; };
struct hevc_d_gptr { int x; };
struct hevc_d_hw_irq_ent { int x; };
struct vb2_v4l2_buffer; struct media_request;
enum hevc_slice_type { HEVC_SLICE_B, HEVC_SLICE_P, HEVC_SLICE_I };
enum hevc_layer { L0, L1 };
struct hevc_d_run { struct { const struct v4l2_ctrl_hevc_scaling_matrix * scaling_matrix; } h265; };
#include "registers_part.h"
#include "linux_part.h"

static struct v4l2_ctrl_hevc_sps vs;
static struct v4l2_ctrl_hevc_pps vp;
static struct v4l2_ctrl_hevc_scaling_matrix vm;
static struct v4l2_ctrl_hevc_decode_params vd;

static void sets(const struct hevc_picture * pic)
{
  const struct hevc_sps * s = pic->sps;
  const struct hevc_pps * p = pic->pps;
  int i, col[24], row[24];
  memset(&vs, 0, sizeof vs);
  vs.pic_width_in_luma_samples = (u16)s->width; vs.pic_height_in_luma_samples = (u16)s->height;
  vs.bit_depth_luma_minus8 = vs.bit_depth_chroma_minus8 = (u8)(s->bit_depth - 8);
  vs.sps_max_sub_layers_minus1 = (u8)(s->max_sub_layers - 1);
  vs.log2_min_luma_coding_block_size_minus3 = (u8)(s->log2_min_cb - 3);
  vs.log2_diff_max_min_luma_coding_block_size = (u8)(s->log2_ctb - s->log2_min_cb);
  vs.log2_min_luma_transform_block_size_minus2 = (u8)(s->log2_min_tb - 2);
  vs.log2_diff_max_min_luma_transform_block_size = (u8)(s->log2_max_tb - s->log2_min_tb);
  vs.max_transform_hierarchy_depth_inter = (u8)s->max_tr_depth_inter;
  vs.max_transform_hierarchy_depth_intra = (u8)s->max_tr_depth_intra;
  vs.chroma_format_idc = 1;
  if (s->pcm) {
    vs.pcm_sample_bit_depth_luma_minus1 = (u8)(s->pcm_depth_luma - 1); vs.pcm_sample_bit_depth_chroma_minus1 = (u8)(s->pcm_depth_chroma - 1);
    vs.log2_min_pcm_luma_coding_block_size_minus3 = (u8)(s->log2_min_pcm - 3);
    vs.log2_diff_max_min_pcm_luma_coding_block_size = (u8)(s->log2_max_pcm - s->log2_min_pcm);
  }
#define F(c, f) ((c) ? V4L2_HEVC_##f : 0)
  vs.flags = F(s->scaling_enabled, SPS_FLAG_SCALING_LIST_ENABLED) | F(s->amp, SPS_FLAG_AMP_ENABLED) | F(s->pcm, SPS_FLAG_PCM_ENABLED) |
    F(s->pcm_loop_filter_disabled, SPS_FLAG_PCM_LOOP_FILTER_DISABLED) | F(s->temporal_mvp, SPS_FLAG_SPS_TEMPORAL_MVP_ENABLED) |
    F(s->strong_intra, SPS_FLAG_STRONG_INTRA_SMOOTHING_ENABLED);
  memset(&vp, 0, sizeof vp);
  vp.init_qp_minus26 = (__s8)(p->init_qp - 26); vp.diff_cu_qp_delta_depth = (u8)p->cu_qp_delta_depth;
  vp.pps_cb_qp_offset = (__s8)p->cb_qp_offset; vp.pps_cr_qp_offset = (__s8)p->cr_qp_offset;
  vp.log2_parallel_merge_level_minus2 = (u8)(p->log2_par_mrg - 2);
  hevc_tiles(s, p, col, row);
  if (p->tiles) {
    vp.num_tile_columns_minus1 = (u8)(p->tile_cols - 1); vp.num_tile_rows_minus1 = (u8)(p->tile_rows - 1);
    for (i = 0; i < p->tile_cols; i++) vp.column_width_minus1[i] = (u8)(col[i + 1] - col[i] - 1);
    for (i = 0; i < p->tile_rows; i++) vp.row_height_minus1[i] = (u8)(row[i + 1] - row[i] - 1);
  }
  vp.flags = F(p->sign_hiding, PPS_FLAG_SIGN_DATA_HIDING_ENABLED) | F(p->constrained_intra, PPS_FLAG_CONSTRAINED_INTRA_PRED) |
    F(p->transform_skip, PPS_FLAG_TRANSFORM_SKIP_ENABLED) | F(p->cu_qp_delta, PPS_FLAG_CU_QP_DELTA_ENABLED) |
    F(p->weighted_pred, PPS_FLAG_WEIGHTED_PRED) | F(p->weighted_bipred, PPS_FLAG_WEIGHTED_BIPRED) |
    F(p->transquant_bypass, PPS_FLAG_TRANSQUANT_BYPASS_ENABLED) | F(p->tiles, PPS_FLAG_TILES_ENABLED) |
    F(p->wpp, PPS_FLAG_ENTROPY_CODING_SYNC_ENABLED) | F(p->loop_filter_across_tiles, PPS_FLAG_LOOP_FILTER_ACROSS_TILES_ENABLED);
  if (pic->scaling) {
    memcpy(vm.scaling_list_4x4, pic->scaling->l4, 96); memcpy(vm.scaling_list_8x8, pic->scaling->l8, 384);
    memcpy(vm.scaling_list_16x16, pic->scaling->l16, 384); memcpy(vm.scaling_list_32x32, pic->scaling->l32, 128);
    memcpy(vm.scaling_list_dc_coef_16x16, pic->scaling->dc16, 6); memcpy(vm.scaling_list_dc_coef_32x32, pic->scaling->dc32, 2);
  }
  memset(&vd, 0, sizeof vd);
  for (i = 0; i < pic->nrefs; i++) { vd.dpb[i].pic_order_cnt_val = pic->refs[i].poc; vd.dpb[i].flags = pic->refs[i].long_term ? V4L2_HEVC_DPB_ENTRY_LONG_TERM_REFERENCE : 0; }
}

static void slice(const struct hevc_picture * pic, const struct hevc_slice * h, struct v4l2_ctrl_hevc_slice_params * v)
{
  int i, k;
  memset(v, 0, sizeof *v);
  v->bit_size = (u32)(h->nal + h->nal_len) * 8;
  v->data_byte_offset = (u32)(h->nal + h->data);
  v->nal_unit_type = (u8)h->nal_type; v->nuh_temporal_id_plus1 = (u8)(h->temporal_id + 1);
  v->slice_type = (u8)h->type; v->slice_pic_order_cnt = pic->poc;
  if (h->nref[0]) v->num_ref_idx_l0_active_minus1 = (u8)(h->nref[0] - 1);
  if (h->nref[1]) v->num_ref_idx_l1_active_minus1 = (u8)(h->nref[1] - 1);
  v->collocated_ref_idx = (u8)h->collocated_ref; v->five_minus_max_num_merge_cand = (u8)(5 - h->merge_cand);
  v->slice_qp_delta = (__s8)(h->qp - pic->pps->init_qp);
  v->slice_cb_qp_offset = (__s8)h->cb_qp_offset; v->slice_cr_qp_offset = (__s8)h->cr_qp_offset;
  v->slice_beta_offset_div2 = (__s8)h->beta_div2; v->slice_tc_offset_div2 = (__s8)h->tc_div2;
  v->slice_segment_addr = (u32)h->address;
  memcpy(v->ref_idx_l0, h->ref[0], 16); memcpy(v->ref_idx_l1, h->ref[1], 16);
  v->pred_weight_table.luma_log2_weight_denom = (u8)h->w.luma_denom;
  v->pred_weight_table.delta_chroma_log2_weight_denom = (__s8)(h->w.chroma_denom - h->w.luma_denom);
#define W(l, n) for (i = 0; i < h->nref[n]; i++) { \
    v->pred_weight_table.delta_luma_weight_##l[i] = (__s8)(h->w.luma[n][i] - (1 << h->w.luma_denom)); v->pred_weight_table.luma_offset_##l[i] = (__s8)h->w.luma_off[n][i]; \
    for (k = 0; k < 2; k++) { v->pred_weight_table.delta_chroma_weight_##l[i][k] = (__s8)(h->w.chroma[n][i][k] - (1 << h->w.chroma_denom)); v->pred_weight_table.chroma_offset_##l[i][k] = (__s8)h->w.chroma_off[n][i][k]; } }
  W(l0, 0) W(l1, 1)
#define G(c, f) ((c) ? V4L2_HEVC_SLICE_PARAMS_FLAG_##f : 0)
  v->flags = G(h->sao_luma, SLICE_SAO_LUMA) | G(h->sao_chroma, SLICE_SAO_CHROMA) | G(h->temporal_mvp, SLICE_TEMPORAL_MVP_ENABLED) |
    G(h->mvd_l1_zero, MVD_L1_ZERO) | G(h->cabac_init, CABAC_INIT) | G(h->collocated_l0, COLLOCATED_FROM_L0) |
    G(h->deblocking_disabled, SLICE_DEBLOCKING_FILTER_DISABLED) | G(h->loop_filter_across, SLICE_LOOP_FILTER_ACROSS_SLICES_ENABLED) |
    G(h->dependent, DEPENDENT_SLICE_SEGMENT);
}

static struct hevc_parser P;
static struct hevc_d_dec_env de;
static struct hevc_d_dec_state st;
static struct pihevc_cmd mine[1 << 20];
static long pictures, words, bad;

/* (hevc_d_h265_setup's part without buffers) */
static void compare(const struct hevc_picture * pic, uint64_t base)
{
  struct pihevc_job j;
  const char * err = NULL;
  static struct hevc_d_dev dev;
  static struct hevc_d_ctx ctx;
  struct v4l2_ctrl_hevc_slice_params * v = calloc((size_t)pic->nslices, sizeof *v);
  struct hevc_d_run run = { { &vm } };
  unsigned i, prev;
  u32 c2;
  memset(&j, 0, sizeof j);
  j.cmd = mine; j.cap = 1 << 20;
  if (pihevc_build(&j, pic, base, &err) < 0) { printf("refused: %s\n", err); bad++; free(v); return; }
  sets(pic);
  ctx.dev = &dev; de.ctx = &ctx;
  st.sps = vs; st.pps = vp; st.dec = &vd;
  updated_ps(&st);
  de.pic_width_in_ctbs_y = st.ctb_width; de.pic_height_in_ctbs_y = st.ctb_height;
  de.cmd_len = 0; de.dpbno_col = ~0U;
  st.src_addr = base;
  for (i = 0; i < (unsigned)pic->nslices; i++) slice(pic, &pic->slices[i], &v[i]);
  st.slice_temporal_mvp = (v[0].flags & V4L2_HEVC_SLICE_PARAMS_FLAG_SLICE_TEMPORAL_MVP_ENABLED) != 0;
  st.use_aux = (st.sps.flags & V4L2_HEVC_SPS_FLAG_SPS_TEMPORAL_MVP_ENABLED) != 0;
  st.mk_aux = st.use_aux && (st.sps.sps_max_sub_layers_minus1 >= v[0].nuh_temporal_id_plus1 || is_ref_unit_type(v[0].nal_unit_type));
  c2 = mk_config2(&st);
  st.slice_idx = 0;
  for (i = 0; i < (unsigned)pic->nslices; i++) {
    const struct v4l2_ctrl_hevc_slice_params * sh = &v[i];
    const bool last = i + 1 == (unsigned)pic->nslices;
    st.sh = sh;
    st.slice_qp = 26 + st.pps.init_qp_minus26 + sh->slice_qp_delta;
    st.max_num_merge_cand = sh->slice_type == HEVC_SLICE_I ? 0 : 5 - sh->five_minus_max_num_merge_cand;
    st.dependent_slice_segment_flag = (sh->flags & V4L2_HEVC_SLICE_PARAMS_FLAG_DEPENDENT_SLICE_SEGMENT) != 0;
    st.nb_refs[0] = sh->slice_type == HEVC_SLICE_I ? 0 : sh->num_ref_idx_l0_active_minus1 + 1;
    st.nb_refs[1] = sh->slice_type != HEVC_SLICE_B ? 0 : sh->num_ref_idx_l1_active_minus1 + 1;
    if (st.sps.flags & V4L2_HEVC_SPS_FLAG_SCALING_LIST_ENABLED) populate_scaling_factors(&run, &de, &st);
    st.start_ts = (unsigned)st.ctb_addr_rs_to_ts[sh->slice_segment_addr];
    st.start_ctb_x = sh->slice_segment_addr % de.pic_width_in_ctbs_y;
    st.start_ctb_y = sh->slice_segment_addr / de.pic_width_in_ctbs_y;
    prev = !st.start_ts ? 0 : (unsigned)st.ctb_addr_ts_to_rs[st.start_ts - 1];
    st.prev_ctb_x = prev % de.pic_width_in_ctbs_y;
    st.prev_ctb_y = prev / de.pic_width_in_ctbs_y;
    if (st.pps.flags & V4L2_HEVC_PPS_FLAG_ENTROPY_CODING_SYNC_ENABLED) wpp_decode_slice(&de, &st, last);
    else decode_slice(&de, &st, last);
    ++st.slice_idx;
  }
  pictures++;
  words += de.cmd_len;
  for (i = 0; i < de.cmd_len && i < j.n; i++) if (de.cmd_fifo[i].addr != j.cmd[i].addr || de.cmd_fifo[i].data != j.cmd[i].data) break;
  if (i < de.cmd_len || i < j.n || c2 != j.config2 || (de.dpbno_col == ~0U ? -1 : (int)de.dpbno_col) != j.col || j.write_mv != st.mk_aux) {
    if (bad++ < 3) printf("picture %ld: word %u of %u (mine %u): Linux %x=%08x mine %x=%08x; config2 %08x %08x, col %d %d\n", pictures, i, de.cmd_len, j.n,
      i < de.cmd_len ? de.cmd_fifo[i].addr : 0, i < de.cmd_len ? de.cmd_fifo[i].data : 0, j.cmd[i].addr, j.cmd[i].data, c2, j.config2, (int)de.dpbno_col, j.col);
  }
  free(v);
}

static void unit(const uint8_t * au, size_t n)
{
  struct hevc_picture pic;
  struct hevc_shown o;
  if (hevc_parse_au(&P, au, n, 0, &pic) > 0) compare(&pic, 0x12345640u + (uint64_t)pictures);
  while (hevc_next(&P, &o)) hevc_release(&P, o.surface);
}

int main(int argc, char ** argv)
{
  FILE * f = argc > 1 ? fopen(argv[1], "rb") : NULL;
  uint8_t * b;
  size_t n, i, start = 0;
  int seen = 0;
  if (!f) return 2;
  fseek(f, 0, SEEK_END); n = (size_t)ftell(f); rewind(f);
  b = malloc(n + 8);
  if (fread(b, 1, n, f) != n) return 2;
  hevc_parser_init(&P);
  for (i = 0; i + 5 < n; i++) if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1) {
    int type = b[i + 3] >> 1 & 63, layer = (b[i + 3] & 1) << 5 | b[i + 4] >> 3;
    if (layer == 0 && seen && ((type <= 31 && b[i + 5] & 0x80) || (type >= 32 && type <= 35) || type == 39)) { unit(b + start, i - start); start = i; seen = 0; }
    if (layer == 0 && type <= 31) seen = 1;
    i += 2;
  }
  unit(b + start, n - start);
  printf("%s %s: %ld pictures, %ld commands, %ld different\n", bad ? "DIFF" : "ok  ", argv[1], pictures, words, bad);
  return bad != 0;
}
