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
 * h264parse.c: see h264parse.h. From ITU-T H.264 (08/2021): 7.3.2.1.1
 * (the SPS), 7.3.2.2 (the PPS), 7.3.3 (the slice header), 7.4.2.1.1.1
 * (the scaling lists' fall-back rules), 8.2.1 (picture order counts),
 * 8.2.5 (reference marking: 8.2.5.2 the gaps in frame_num, 8.2.5.3 the
 * sliding window, 8.2.5.4 memory_management_control_operation). The
 * syntax elements are named as the standard (and FFmpeg's cbs, whose
 * trace_headers h264parse-test compares with) names them.
 */

#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include "h264parse.h"

/* ---- bits ---- */

struct bits {
  const uint8_t * p;
  size_t n, pos;                    /* bytes; the next bit */
  int error;
};

static unsigned u1(struct bits * b)
{
  unsigned v;
  if (b->pos >= b->n * 8) { b->error = 1; return 0; }
  v = (b->p[b->pos >> 3] >> (7 - (b->pos & 7))) & 1;
  b->pos++;
  return v;
}

static unsigned un(struct bits * b, int n)
{
  unsigned v = 0;
  while (n-- > 0) v = v << 1 | u1(b);
  return v;
}

static unsigned ue(struct bits * b)
{
  int z = 0;
  while (!u1(b)) {
    if (b->error || ++z > 31) { b->error = 1; return 0; }
  }
  if (z == 0) return 0;
  return (unsigned)((1ull << z) - 1 + un(b, z));
}

static int se(struct bits * b)
{
  unsigned k = ue(b);
  return k & 1 ? (int)((k + 1) / 2) : -(int)(k / 2);
}

/* more_rbsp_data(): data before the trailing bits (the last 1 bit) */
static int more_rbsp_data(const struct bits * b)
{
  size_t last = b->n;
  while (last > 0 && b->p[last - 1] == 0) last--;
  if (last == 0) return 0;
  {
    int bit = 0;
    uint8_t c = b->p[last - 1];
    while (!(c & 1)) { c >>= 1; bit++; }
    return b->pos < (last - 1) * 8 + (size_t)(7 - bit);
  }
}

/* the RBSP of a NAL unit's payload (its emulation prevention bytes out),
   at most cap bytes of it */
static size_t rbsp(const uint8_t * s, size_t n, uint8_t * out, size_t cap)
{
  size_t i, o = 0;
  int zeros = 0;
  for (i = 0; i < n && o < cap; i++) {
    if (zeros >= 2 && s[i] == 3) { zeros = 0; continue; }
    zeros = s[i] == 0 ? zeros + 1 : 0;
    out[o++] = s[i];
  }
  return o;
}

static void trace(struct h264_parser * p, const char * name, long long v)
{
  if (p->trace) p->trace(p->trace_cookie, name, v);
}
#define T(name, v) trace(p, name, (long long)(v))

static int fail(struct h264_parser * p, const char * fmt, ...) __attribute__((format(printf, 2, 3)));
static int fail(struct h264_parser * p, const char * fmt, ...)
{
  va_list a;
  va_start(a, fmt);
  vsnprintf(p->error, sizeof p->error, fmt, a);
  va_end(a);
  return -1;
}

/* ---- scaling lists (7.3.2.1.1.1, 7.4.2.1.1.1) ---- */

/* the zig-zag scans' positions (frame scan, 8.5.6 and 8.5.7) */
static const uint8_t zz4[16] = { 0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15 };
static const uint8_t zz8[64] = {
  0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
  35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63 };

/* Table 7-3 and 7-4, in zig-zag order */
static const uint8_t def4_intra[16] = { 6, 13, 13, 20, 20, 20, 28, 28, 28, 28, 32, 32, 32, 37, 37, 42 };
static const uint8_t def4_inter[16] = { 10, 14, 14, 20, 20, 20, 24, 24, 24, 24, 27, 27, 27, 30, 30, 34 };
static const uint8_t def8_intra[64] = {
  6, 10, 10, 13, 11, 13, 16, 16, 16, 16, 18, 18, 18, 18, 18, 23, 23, 23, 23, 23, 23, 25, 25, 25, 25, 25, 25, 25, 27, 27, 27, 27,
  27, 27, 27, 27, 29, 29, 29, 29, 29, 29, 29, 31, 31, 31, 31, 31, 31, 33, 33, 33, 33, 33, 36, 36, 36, 36, 38, 38, 38, 40, 40, 42 };
static const uint8_t def8_inter[64] = {
  9, 13, 13, 15, 13, 15, 17, 17, 17, 17, 19, 19, 19, 19, 19, 21, 21, 21, 21, 21, 21, 22, 22, 22, 22, 22, 22, 22, 24, 24, 24, 24,
  24, 24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 27, 27, 27, 27, 27, 27, 28, 28, 28, 28, 28, 30, 30, 30, 30, 32, 32, 32, 33, 33, 35 };

static void def_list(int i, uint8_t * out)
{
  int j;
  if (i < 6) for (j = 0; j < 16; j++) out[zz4[j]] = (i < 3 ? def4_intra : def4_inter)[j];
  else for (j = 0; j < 64; j++) out[zz8[j]] = ((i - 6) % 2 == 0 ? def8_intra : def8_inter)[j];
}

static uint8_t * list_of(uint8_t (*l4)[16], uint8_t (*l8)[64], int i) { return i < 6 ? l4[i] : l8[i - 6]; }

/* scaling_list(): into out (raster); 1 if useDefaultScalingMatrixFlag */
static int scaling_list(struct bits * b, uint8_t * out, int size)
{
  int last = 8, next = 8, j;
  const uint8_t * zz = size == 16 ? zz4 : zz8;
  for (j = 0; j < size; j++) {
    if (next != 0) {
      int delta = se(b);
      next = (last + delta + 256) % 256;
      if (j == 0 && next == 0) return 1;
    }
    out[zz[j]] = (uint8_t)(next == 0 ? last : next);
    last = out[zz[j]];
  }
  return 0;
}

/* the lists of a parameter set: present[i] 0 (absent), 1 (read), 2
   (useDefaultScalingMatrixFlag) */
static void read_lists(struct bits * b, int n, int * present, uint8_t (*l4)[16], uint8_t (*l8)[64])
{
  int i;
  for (i = 0; i < 12; i++) present[i] = 0;
  for (i = 0; i < n; i++) {
    if (!u1(b)) continue;
    present[i] = 1;
    if (scaling_list(b, list_of(l4, l8, i), i < 6 ? 16 : 64)) {
      present[i] = 2;
      def_list(i, list_of(l4, l8, i));
    }
  }
}

/* fall-back rule A (fallback NULL) or B (fallback: the SPS's lists),
   for the lists not present */
static void fall_back(int * present, uint8_t (*l4)[16], uint8_t (*l8)[64],
                      uint8_t (*f4)[16], uint8_t (*f8)[64])
{
  int i;
  for (i = 0; i < 12; i++) {
    uint8_t * d = list_of(l4, l8, i);
    int size = i < 6 ? 16 : 64;
    if (present[i]) continue;
    if (i == 0 || i == 3 || i == 6 || i == 7) {
      if (f4) memcpy(d, list_of(f4, f8, i), (size_t)size);
      else def_list(i, d);
    } else memcpy(d, list_of(l4, l8, i < 6 ? i - 1 : i - 2), (size_t)size);
  }
}

static void flat(uint8_t (*l4)[16], uint8_t (*l8)[64])
{
  memset(l4, 16, 6 * 16);
  memset(l8, 16, 6 * 64);
}

/* ---- the SPS ---- */

static void hrd(struct bits * b)
{
  int i, n = (int)ue(b) + 1;                     /* cpb_cnt_minus1 */
  un(b, 4); un(b, 4);                            /* bit_rate_scale, cpb_size_scale */
  for (i = 0; i < n && i < 32 && !b->error; i++) { ue(b); ue(b); u1(b); }
  un(b, 5); un(b, 5); un(b, 5); un(b, 5);
}

static void vui(struct bits * b, struct h264_sps * s)
{
  if (u1(b)) {                                   /* aspect_ratio_info_present_flag */
    if (un(b, 8) == 255) { un(b, 16); un(b, 16); }
  }
  if (u1(b)) u1(b);                              /* overscan */
  if (u1(b)) {                                   /* video_signal_type_present_flag */
    un(b, 3);
    s->video_full_range = (int)u1(b);
    if ((s->colour_description = (int)u1(b))) { un(b, 8); un(b, 8); s->matrix_coefficients = (int)un(b, 8); }
  }
  if (u1(b)) { ue(b); ue(b); }                   /* chroma_loc_info */
  if (u1(b)) { un(b, 16); un(b, 16); un(b, 16); un(b, 16); u1(b); }   /* timing_info */
  {
    int nal = (int)u1(b), vcl;
    if (nal) hrd(b);
    vcl = (int)u1(b);
    if (vcl) hrd(b);
    if (nal || vcl) u1(b);                       /* low_delay_hrd_flag */
  }
  u1(b);                                         /* pic_struct_present_flag */
  if ((s->bitstream_restriction = (int)u1(b))) {
    u1(b); ue(b); ue(b); ue(b); ue(b);
    s->max_num_reorder_frames = (int)ue(b);
    s->max_dec_frame_buffering = (int)ue(b);
  }
}

static int parse_sps(struct h264_parser * p, struct bits * b)
{
  struct h264_sps s;
  unsigned id;
  int i, high;
  memset(&s, 0, sizeof s);
  s.max_num_reorder_frames = s.max_dec_frame_buffering = -1;
  s.profile_idc = (int)un(b, 8); T("profile_idc", s.profile_idc);
  s.constraint_flags = (int)un(b, 8);
  for (i = 0; i < 6; i++) {
    static const char * const nm[6] = { "constraint_set0_flag", "constraint_set1_flag", "constraint_set2_flag",
                                        "constraint_set3_flag", "constraint_set4_flag", "constraint_set5_flag" };
    T(nm[i], (s.constraint_flags >> (7 - i)) & 1);
  }
  s.level_idc = (int)un(b, 8); T("level_idc", s.level_idc);
  id = ue(b); T("seq_parameter_set_id", id);
  if (id > 31) return fail(p, "an SPS's id %u", id);
  s.id = (int)id;
  s.chroma_format_idc = 1;
  high = s.profile_idc == 100 || s.profile_idc == 110 || s.profile_idc == 122 || s.profile_idc == 244 ||
         s.profile_idc == 44 || s.profile_idc == 83 || s.profile_idc == 86 || s.profile_idc == 118 ||
         s.profile_idc == 128 || s.profile_idc == 138 || s.profile_idc == 139 || s.profile_idc == 134 ||
         s.profile_idc == 135;
  if (high) {
    s.chroma_format_idc = (int)ue(b); T("chroma_format_idc", s.chroma_format_idc);
    if (s.chroma_format_idc > 3) return fail(p, "an SPS's chroma_format_idc %d", s.chroma_format_idc);
    if (s.chroma_format_idc == 3) { s.separate_colour_plane = (int)u1(b); T("separate_colour_plane_flag", s.separate_colour_plane); }
    s.bit_depth_luma = (int)ue(b) + 8; T("bit_depth_luma_minus8", s.bit_depth_luma - 8);
    s.bit_depth_chroma = (int)ue(b) + 8; T("bit_depth_chroma_minus8", s.bit_depth_chroma - 8);
    s.transform_bypass = (int)u1(b); T("qpprime_y_zero_transform_bypass_flag", s.transform_bypass);
    s.scaling_present = (int)u1(b); T("seq_scaling_matrix_present_flag", s.scaling_present);
  } else s.bit_depth_luma = s.bit_depth_chroma = 8;
  if (s.scaling_present) {
    read_lists(b, s.chroma_format_idc != 3 ? 8 : 12, s.scaling_list_present, s.sl4, s.sl8);
    fall_back(s.scaling_list_present, s.sl4, s.sl8, NULL, NULL);
  } else flat(s.sl4, s.sl8);
  s.log2_max_frame_num = (int)ue(b) + 4; T("log2_max_frame_num_minus4", s.log2_max_frame_num - 4);
  if (s.log2_max_frame_num > 16) return fail(p, "an SPS's log2_max_frame_num %d", s.log2_max_frame_num);
  s.poc_type = (int)ue(b); T("pic_order_cnt_type", s.poc_type);
  if (s.poc_type == 0) {
    s.log2_max_poc_lsb = (int)ue(b) + 4; T("log2_max_pic_order_cnt_lsb_minus4", s.log2_max_poc_lsb - 4);
    if (s.log2_max_poc_lsb > 16) return fail(p, "an SPS's log2_max_pic_order_cnt_lsb %d", s.log2_max_poc_lsb);
  } else if (s.poc_type == 1) {
    s.delta_pic_order_always_zero = (int)u1(b); T("delta_pic_order_always_zero_flag", s.delta_pic_order_always_zero);
    s.offset_for_non_ref_pic = se(b); T("offset_for_non_ref_pic", s.offset_for_non_ref_pic);
    s.offset_for_top_to_bottom_field = se(b); T("offset_for_top_to_bottom_field", s.offset_for_top_to_bottom_field);
    s.num_ref_frames_in_poc_cycle = (int)ue(b); T("num_ref_frames_in_pic_order_cnt_cycle", s.num_ref_frames_in_poc_cycle);
    if (s.num_ref_frames_in_poc_cycle > 255) return fail(p, "an SPS's POC cycle of %d", s.num_ref_frames_in_poc_cycle);
    for (i = 0; i < s.num_ref_frames_in_poc_cycle; i++) { s.offset_for_ref_frame[i] = se(b); T("offset_for_ref_frame", s.offset_for_ref_frame[i]); }
  } else if (s.poc_type != 2) return fail(p, "an SPS's pic_order_cnt_type %d", s.poc_type);
  s.max_num_ref_frames = (int)ue(b); T("max_num_ref_frames", s.max_num_ref_frames);
  if (s.max_num_ref_frames > H264_MAX_REFS) return fail(p, "an SPS's max_num_ref_frames %d", s.max_num_ref_frames);
  s.gaps_allowed = (int)u1(b); T("gaps_in_frame_num_allowed_flag", s.gaps_allowed);
  s.width_mbs = (int)ue(b) + 1; T("pic_width_in_mbs_minus1", s.width_mbs - 1);
  s.height_map_units = (int)ue(b) + 1; T("pic_height_in_map_units_minus1", s.height_map_units - 1);
  s.frame_mbs_only = (int)u1(b); T("frame_mbs_only_flag", s.frame_mbs_only);
  if (!s.frame_mbs_only) { s.mbaff = (int)u1(b); T("mb_adaptive_frame_field_flag", s.mbaff); }
  s.direct_8x8_inference = (int)u1(b); T("direct_8x8_inference_flag", s.direct_8x8_inference);
  s.crop = (int)u1(b); T("frame_cropping_flag", s.crop);
  if (s.crop) {
    s.crop_left = (int)ue(b); T("frame_crop_left_offset", s.crop_left);
    s.crop_right = (int)ue(b); T("frame_crop_right_offset", s.crop_right);
    s.crop_top = (int)ue(b); T("frame_crop_top_offset", s.crop_top);
    s.crop_bottom = (int)ue(b); T("frame_crop_bottom_offset", s.crop_bottom);
  }
  s.vui = (int)u1(b); T("vui_parameters_present_flag", s.vui);
  if (s.vui) vui(b, &s);
  if (b->error) return fail(p, "an SPS cut short");
  if (s.width_mbs > 512 || s.height_map_units > 512) return fail(p, "an SPS of %dx%d macroblocks", s.width_mbs, s.height_map_units);
  s.width = s.width_mbs * 16;
  s.height = s.height_map_units * 16 * (2 - s.frame_mbs_only);
  {
    /* (7-19 to 7-22: CropUnitX, CropUnitY) */
    int cat = s.separate_colour_plane ? 0 : s.chroma_format_idc;
    int ux = cat == 0 ? 1 : (cat == 3 ? 1 : 2), uy = (cat == 0 ? 1 : (cat == 1 ? 2 : 1)) * (2 - s.frame_mbs_only);
    s.crop_x = s.crop_left * ux;
    s.crop_y = s.crop_top * uy;
    s.crop_w = s.width - (s.crop_left + s.crop_right) * ux;
    s.crop_h = s.height - (s.crop_top + s.crop_bottom) * uy;
    if (s.crop_w <= 0 || s.crop_h <= 0) return fail(p, "an SPS's cropping past its picture");
  }
  s.valid = 1;
  p->sps[s.id] = s;
  return 0;
}

/* ---- the PPS ---- */

static int parse_pps(struct h264_parser * p, struct bits * b)
{
  struct h264_pps q;
  const struct h264_sps * s;
  unsigned id, sid;
  int i;
  memset(&q, 0, sizeof q);
  id = ue(b); T("pic_parameter_set_id", id);
  sid = ue(b); T("seq_parameter_set_id", sid);
  if (id > 255 || sid > 31) return fail(p, "a PPS's ids %u, %u", id, sid);
  s = &p->sps[sid];
  if (!s->valid) return fail(p, "a PPS (%u) before its SPS (%u)", id, sid);
  q.id = (int)id;
  q.sps_id = (int)sid;
  q.entropy_coding_mode = (int)u1(b); T("entropy_coding_mode_flag", q.entropy_coding_mode);
  q.bottom_field_pic_order_in_frame_present = (int)u1(b);
  T("bottom_field_pic_order_in_frame_present_flag", q.bottom_field_pic_order_in_frame_present);
  q.num_slice_groups_minus1 = (int)ue(b); T("num_slice_groups_minus1", q.num_slice_groups_minus1);
  if (q.num_slice_groups_minus1 > 7) return fail(p, "a PPS of %d slice groups", q.num_slice_groups_minus1 + 1);
  if (q.num_slice_groups_minus1 > 0) {
    q.slice_group_map_type = (int)ue(b); T("slice_group_map_type", q.slice_group_map_type);
    if (q.slice_group_map_type == 0) {
      for (i = 0; i <= q.num_slice_groups_minus1; i++) T("run_length_minus1", ue(b));
    } else if (q.slice_group_map_type == 2) {
      for (i = 0; i < q.num_slice_groups_minus1; i++) { T("top_left", ue(b)); T("bottom_right", ue(b)); }
    } else if (q.slice_group_map_type >= 3 && q.slice_group_map_type <= 5) {
      T("slice_group_change_direction_flag", u1(b));
      q.slice_group_change_rate_minus1 = (int)ue(b); T("slice_group_change_rate_minus1", q.slice_group_change_rate_minus1);
    } else if (q.slice_group_map_type == 6) {
      unsigned n = ue(b) + 1, k;
      int bitsn = 0;
      while ((1 << bitsn) < q.num_slice_groups_minus1 + 1) bitsn++;
      T("pic_size_in_map_units_minus1", n - 1);
      for (k = 0; k < n && !b->error; k++) un(b, bitsn);
    }
  }
  q.num_ref_idx_l0_default_active_minus1 = (int)ue(b); T("num_ref_idx_l0_default_active_minus1", q.num_ref_idx_l0_default_active_minus1);
  q.num_ref_idx_l1_default_active_minus1 = (int)ue(b); T("num_ref_idx_l1_default_active_minus1", q.num_ref_idx_l1_default_active_minus1);
  if (q.num_ref_idx_l0_default_active_minus1 > 31 || q.num_ref_idx_l1_default_active_minus1 > 31)
    return fail(p, "a PPS's num_ref_idx_default_active");
  q.weighted_pred = (int)u1(b); T("weighted_pred_flag", q.weighted_pred);
  q.weighted_bipred_idc = (int)un(b, 2); T("weighted_bipred_idc", q.weighted_bipred_idc);
  q.pic_init_qp_minus26 = se(b); T("pic_init_qp_minus26", q.pic_init_qp_minus26);
  q.pic_init_qs_minus26 = se(b); T("pic_init_qs_minus26", q.pic_init_qs_minus26);
  q.chroma_qp_index_offset = se(b); T("chroma_qp_index_offset", q.chroma_qp_index_offset);
  q.deblocking_filter_control_present = (int)u1(b); T("deblocking_filter_control_present_flag", q.deblocking_filter_control_present);
  q.constrained_intra_pred = (int)u1(b); T("constrained_intra_pred_flag", q.constrained_intra_pred);
  q.redundant_pic_cnt_present = (int)u1(b); T("redundant_pic_cnt_present_flag", q.redundant_pic_cnt_present);
  q.second_chroma_qp_index_offset = q.chroma_qp_index_offset;
  if (!b->error && more_rbsp_data(b)) {
    q.transform_8x8_mode = (int)u1(b); T("transform_8x8_mode_flag", q.transform_8x8_mode);
    q.scaling_present = (int)u1(b); T("pic_scaling_matrix_present_flag", q.scaling_present);
    if (q.scaling_present)
      read_lists(b, 6 + (s->chroma_format_idc != 3 ? 2 : 6) * q.transform_8x8_mode, q.scaling_list_present, q.sl4, q.sl8);
    q.second_chroma_qp_index_offset = se(b); T("second_chroma_qp_index_offset", q.second_chroma_qp_index_offset);
  }
  if (b->error) return fail(p, "a PPS cut short");
  q.valid = 1;
  p->pps[q.id] = q;
  return 0;
}

/* ---- the slice header ---- */

static void ref_list_mod(struct h264_parser * p, struct bits * b, const char * flag, int l)
{
  if (!u1(b)) { T(flag, 0); return; }
  T(flag, 1);
  for (;;) {
    unsigned idc = ue(b), v;
    T("modification_of_pic_nums_idc", idc);
    if (b->error || idc == 3) break;
    if (idc > 2) { b->error = 1; break; }
    v = ue(b);
    T(idc == 2 ? "long_term_pic_num" : "abs_diff_pic_num_minus1", v);
    if (p->want) {
      struct h264_slice_data * d = p->want;
      if (d->nmods[l] == H264_MODS_MAX) { b->error = 1; break; }
      d->mods[l][d->nmods[l]].idc = (unsigned char)idc;
      d->mods[l][d->nmods[l]++].v = (int)v;
    }
  }
}

static void pred_weight_table(struct h264_parser * p, struct bits * b, const struct h264_sps * s, const struct h264_slice * h)
{
  int cat = s->separate_colour_plane ? 0 : s->chroma_format_idc, l, i, j, v;
  unsigned ld = ue(b), cd = 0;
  struct h264_slice_data * d = p->want;
  T("luma_log2_weight_denom", ld);
  if (cat != 0) { cd = ue(b); T("chroma_log2_weight_denom", cd); }
  if (ld > 7 || cd > 7) { b->error = 1; return; }
  if (d) {
    d->luma_log2_denom = (int)ld;
    d->chroma_log2_denom = (int)cd;
    for (l = 0; l < 2; l++)
      for (i = 0; i < 32; i++) {
        d->w[l][i][0] = (short)(1 << ld);
        d->w[l][i][2] = d->w[l][i][4] = (short)(1 << cd);
        d->w[l][i][1] = d->w[l][i][3] = d->w[l][i][5] = 0;
      }
  }
  for (l = 0; l < (h->slice_type % 5 == 1 ? 2 : 1); l++) {
    int n = l == 0 ? h->num_ref_idx_l0_active_minus1 : h->num_ref_idx_l1_active_minus1;
    for (i = 0; i <= n && !b->error; i++) {
      unsigned f = u1(b);
      T(l ? "luma_weight_l1_flag" : "luma_weight_l0_flag", f);
      if (f) {
        v = se(b); T(l ? "luma_weight_l1" : "luma_weight_l0", v); if (d) d->w[l][i][0] = (short)v;
        v = se(b); T(l ? "luma_offset_l1" : "luma_offset_l0", v); if (d) d->w[l][i][1] = (short)v;
      }
      if (cat != 0) {
        f = u1(b);
        T(l ? "chroma_weight_l1_flag" : "chroma_weight_l0_flag", f);
        if (f)
          for (j = 0; j < 2; j++) {
            v = se(b); T(l ? "chroma_weight_l1" : "chroma_weight_l0", v); if (d) d->w[l][i][2 + j * 2] = (short)v;
            v = se(b); T(l ? "chroma_offset_l1" : "chroma_offset_l0", v); if (d) d->w[l][i][3 + j * 2] = (short)v;
          }
      }
    }
  }
}

static int parse_slice(struct h264_parser * p, struct bits * b, int nal_ref_idc, int nal_type, struct h264_slice * h)
{
  const struct h264_sps * s;
  const struct h264_pps * q;
  unsigned v;
  memset(h, 0, sizeof *h);
  h->nal_ref_idc = nal_ref_idc;
  h->nal_unit_type = nal_type;
  h->idr = nal_type == 5;
  h->first_mb = (int)ue(b); T("first_mb_in_slice", h->first_mb);
  v = ue(b); T("slice_type", v);
  if (v > 9) return fail(p, "a slice_type %u", v);
  h->slice_type = (int)v;
  v = ue(b); T("pic_parameter_set_id", v);
  if (v > 255 || !p->pps[v].valid) return fail(p, "a slice of PPS %u, not seen", v);
  h->pps_id = (int)v;
  q = &p->pps[v];
  s = &p->sps[q->sps_id];
  if (!s->valid) return fail(p, "a slice of SPS %d, not seen", q->sps_id);
  if (s->separate_colour_plane) { h->colour_plane_id = (int)un(b, 2); T("colour_plane_id", h->colour_plane_id); }
  h->frame_num = (int)un(b, s->log2_max_frame_num); T("frame_num", h->frame_num);
  if (!s->frame_mbs_only) {
    h->field_pic = (int)u1(b); T("field_pic_flag", h->field_pic);
    if (h->field_pic) { h->bottom_field = (int)u1(b); T("bottom_field_flag", h->bottom_field); }
  }
  if (h->idr) { h->idr_pic_id = (int)ue(b); T("idr_pic_id", h->idr_pic_id); }
  if (s->poc_type == 0) {
    h->poc_lsb = (int)un(b, s->log2_max_poc_lsb); T("pic_order_cnt_lsb", h->poc_lsb);
    if (q->bottom_field_pic_order_in_frame_present && !h->field_pic) { h->delta_poc_bottom = se(b); T("delta_pic_order_cnt_bottom", h->delta_poc_bottom); }
  }
  if (s->poc_type == 1 && !s->delta_pic_order_always_zero) {
    h->delta_poc[0] = se(b); T("delta_pic_order_cnt", h->delta_poc[0]);
    if (q->bottom_field_pic_order_in_frame_present && !h->field_pic) { h->delta_poc[1] = se(b); T("delta_pic_order_cnt", h->delta_poc[1]); }
  }
  if (q->redundant_pic_cnt_present) { h->redundant_pic_cnt = (int)ue(b); T("redundant_pic_cnt", h->redundant_pic_cnt); }
  if (h->slice_type % 5 == 1) { h->direct_spatial_mv_pred = (int)u1(b); T("direct_spatial_mv_pred_flag", h->direct_spatial_mv_pred); }
  h->num_ref_idx_l0_active_minus1 = q->num_ref_idx_l0_default_active_minus1;
  h->num_ref_idx_l1_active_minus1 = q->num_ref_idx_l1_default_active_minus1;
  if (h->slice_type % 5 == 0 || h->slice_type % 5 == 1 || h->slice_type % 5 == 3) {
    h->num_ref_idx_override = (int)u1(b); T("num_ref_idx_active_override_flag", h->num_ref_idx_override);
    if (h->num_ref_idx_override) {
      h->num_ref_idx_l0_active_minus1 = (int)ue(b); T("num_ref_idx_l0_active_minus1", h->num_ref_idx_l0_active_minus1);
      if (h->slice_type % 5 == 1) { h->num_ref_idx_l1_active_minus1 = (int)ue(b); T("num_ref_idx_l1_active_minus1", h->num_ref_idx_l1_active_minus1); }
    }
  }
  if (h->num_ref_idx_l0_active_minus1 > 31 || h->num_ref_idx_l1_active_minus1 > 31) return fail(p, "a slice's num_ref_idx_active");
  if (nal_type == 20 || nal_type == 21) return fail(p, "an MVC slice");
  if (h->slice_type % 5 != 2 && h->slice_type % 5 != 4) ref_list_mod(p, b, "ref_pic_list_modification_flag_l0", 0);
  if (h->slice_type % 5 == 1) ref_list_mod(p, b, "ref_pic_list_modification_flag_l1", 1);
  if ((q->weighted_pred && (h->slice_type % 5 == 0 || h->slice_type % 5 == 3)) ||
      (q->weighted_bipred_idc == 1 && h->slice_type % 5 == 1))
    pred_weight_table(p, b, s, h);
  if (nal_ref_idc != 0) {
    if (h->idr) {
      h->no_output_of_prior_pics = (int)u1(b); T("no_output_of_prior_pics_flag", h->no_output_of_prior_pics);
      h->long_term_reference_flag = (int)u1(b); T("long_term_reference_flag", h->long_term_reference_flag);
    } else {
      h->adaptive_ref_pic_marking = (int)u1(b); T("adaptive_ref_pic_marking_mode_flag", h->adaptive_ref_pic_marking);
      if (h->adaptive_ref_pic_marking)
        for (;;) {
          unsigned op = ue(b);
          T("memory_management_control_operation", op);
          if (b->error || op == 0) break;
          if (op > 6 || h->n_mmco == H264_MMCO_MAX) { b->error = 1; break; }
          h->mmco[h->n_mmco].op = (int)op;
          h->mmco[h->n_mmco].a = h->mmco[h->n_mmco].b = 0;
          if (op == 1 || op == 3) { h->mmco[h->n_mmco].a = (int)ue(b); T("difference_of_pic_nums_minus1", h->mmco[h->n_mmco].a); }
          if (op == 2) { h->mmco[h->n_mmco].a = (int)ue(b); T("long_term_pic_num", h->mmco[h->n_mmco].a); }
          if (op == 3 || op == 6) { h->mmco[h->n_mmco].b = (int)ue(b); T("long_term_frame_idx", h->mmco[h->n_mmco].b); }
          if (op == 4) { h->mmco[h->n_mmco].b = (int)ue(b); T("max_long_term_frame_idx_plus1", h->mmco[h->n_mmco].b); }
          h->n_mmco++;
        }
    }
  }
  if (q->entropy_coding_mode && h->slice_type % 5 != 2 && h->slice_type % 5 != 4) { h->cabac_init_idc = (int)ue(b); T("cabac_init_idc", h->cabac_init_idc); }
  h->slice_qp_delta = se(b); T("slice_qp_delta", h->slice_qp_delta);
  if (h->slice_type % 5 == 3 || h->slice_type % 5 == 4) {
    if (h->slice_type % 5 == 3) { h->sp_for_switch = (int)u1(b); T("sp_for_switch_flag", h->sp_for_switch); }
    h->slice_qs_delta = se(b); T("slice_qs_delta", h->slice_qs_delta);
  }
  if (q->deblocking_filter_control_present) {
    h->disable_deblocking_filter_idc = (int)ue(b); T("disable_deblocking_filter_idc", h->disable_deblocking_filter_idc);
    if (h->disable_deblocking_filter_idc != 1) {
      h->slice_alpha_c0_offset_div2 = se(b); T("slice_alpha_c0_offset_div2", h->slice_alpha_c0_offset_div2);
      h->slice_beta_offset_div2 = se(b); T("slice_beta_offset_div2", h->slice_beta_offset_div2);
    }
  }
  if (q->num_slice_groups_minus1 > 0 && q->slice_group_map_type >= 3 && q->slice_group_map_type <= 5) {
    int units = s->width_mbs * s->height_map_units, rate = q->slice_group_change_rate_minus1 + 1, n = 0;
    while ((1 << n) < units / rate + 1) n++;
    T("slice_group_change_cycle", un(b, n));
  }
  if (b->error) return fail(p, "a slice header cut short");
  h->header_bits = (int)b->pos;
  return 0;
}

/* ---- picture order counts (8.2.1), frames ---- */

static void poc(struct h264_parser * p, const struct h264_sps * s, const struct h264_slice * h, struct h264_picture * pic,
                int * msb_out, int * fno_out)
{
  int max_fn = 1 << s->log2_max_frame_num, fno = 0;
  *msb_out = 0;
  if (s->poc_type == 0) {
    /* (after an mmco5 the previous reference picture's are 0 and its
       TopFieldOrderCnt as reset: kept so at its marking) */
    int prev_msb, prev_lsb, max_lsb = 1 << s->log2_max_poc_lsb, msb;
    if (h->idr) prev_msb = prev_lsb = 0;
    else { prev_msb = p->prev_poc_msb; prev_lsb = p->prev_poc_lsb; }
    if (h->poc_lsb < prev_lsb && prev_lsb - h->poc_lsb >= max_lsb / 2) msb = prev_msb + max_lsb;
    else if (h->poc_lsb > prev_lsb && h->poc_lsb - prev_lsb > max_lsb / 2) msb = prev_msb - max_lsb;
    else msb = prev_msb;
    pic->poc_top = msb + h->poc_lsb;
    pic->poc_bottom = pic->poc_top + h->delta_poc_bottom;
    *msb_out = msb;
  } else {
    int prev_fno = p->prev_mmco5 ? 0 : p->prev_frame_num_offset;
    if (h->idr) fno = 0;
    else if (p->prev_frame_num > h->frame_num) fno = prev_fno + max_fn;
    else fno = prev_fno;
    if (s->poc_type == 1) {
      int abs_fn = s->num_ref_frames_in_poc_cycle ? fno + h->frame_num : 0, expected = 0, i;
      if (h->nal_ref_idc == 0 && abs_fn > 0) abs_fn--;
      if (abs_fn > 0) {
        int cycle = (abs_fn - 1) / s->num_ref_frames_in_poc_cycle, in_cycle = (abs_fn - 1) % s->num_ref_frames_in_poc_cycle;
        int per_cycle = 0;
        for (i = 0; i < s->num_ref_frames_in_poc_cycle; i++) per_cycle += s->offset_for_ref_frame[i];
        expected = cycle * per_cycle;
        for (i = 0; i <= in_cycle; i++) expected += s->offset_for_ref_frame[i];
      }
      if (h->nal_ref_idc == 0) expected += s->offset_for_non_ref_pic;
      pic->poc_top = expected + h->delta_poc[0];
      pic->poc_bottom = pic->poc_top + s->offset_for_top_to_bottom_field + h->delta_poc[1];
    } else {
      int t = h->idr ? 0 : h->nal_ref_idc == 0 ? 2 * (fno + h->frame_num) - 1 : 2 * (fno + h->frame_num);
      pic->poc_top = pic->poc_bottom = t;
    }
  }
  *fno_out = fno;
  pic->poc = pic->poc_top < pic->poc_bottom ? pic->poc_top : pic->poc_bottom;
}

/* ---- reference marking (8.2.5), frames ---- */

static int frame_num_wrap(const struct h264_dpb_frame * f, int cur, int max_fn)
{
  return f->frame_num > cur ? f->frame_num - max_fn : f->frame_num;
}

static int count_refs(const struct h264_parser * p, int * shorts)
{
  int i, n = 0, s = 0;
  for (i = 0; i <= H264_MAX_REFS; i++)
    if (p->dpb[i].used) { n++; if (!p->dpb[i].long_term) s++; }
  if (shorts) *shorts = s;
  return n;
}

/* the sliding window (8.2.5.3): the oldest short-term frame let go if
   the DPB's references are full */
static void sliding_window(struct h264_parser * p, int cur_frame_num, int max_fn, int max_refs)
{
  int shorts;
  while (count_refs(p, &shorts) >= (max_refs > 0 ? max_refs : 1) && shorts > 0) {
    int i, oldest = -1, w = 0;
    for (i = 0; i <= H264_MAX_REFS; i++) {
      const struct h264_dpb_frame * f = &p->dpb[i];
      if (!f->used || f->long_term) continue;
      if (oldest < 0 || frame_num_wrap(f, cur_frame_num, max_fn) < w) { oldest = i; w = frame_num_wrap(f, cur_frame_num, max_fn); }
    }
    p->dpb[oldest].used = 0;
  }
}

static struct h264_dpb_frame * free_frame(struct h264_parser * p)
{
  int i;
  for (i = 0; i <= H264_MAX_REFS; i++) if (!p->dpb[i].used) return &p->dpb[i];
  return NULL;
}

static void unmark_long_idx(struct h264_parser * p, int idx, const struct h264_dpb_frame * except)
{
  int i;
  for (i = 0; i <= H264_MAX_REFS; i++)
    if (p->dpb[i].used && p->dpb[i].long_term && p->dpb[i].long_term_frame_idx == idx && &p->dpb[i] != except)
      p->dpb[i].used = 0;
}

/* memory_management_control_operation (8.2.5.4): 1 if the current
   picture was marked long-term (op 6), 2 if op 5 came */
static int mmco(struct h264_parser * p, const struct h264_slice * h, int max_fn, struct h264_dpb_frame * cur)
{
  int k, i, r = 0;
  for (k = 0; k < h->n_mmco; k++) {
    int op = h->mmco[k].op, pic_num_x = h->frame_num - (h->mmco[k].a + 1);
    switch (op) {
    case 1:
    case 3:
      for (i = 0; i <= H264_MAX_REFS; i++) {
        struct h264_dpb_frame * f = &p->dpb[i];
        if (!f->used || f->long_term || frame_num_wrap(f, h->frame_num, max_fn) != pic_num_x) continue;
        if (op == 1) f->used = 0;
        else {
          unmark_long_idx(p, h->mmco[k].b, f);
          f->long_term = 1;
          f->long_term_frame_idx = h->mmco[k].b;
        }
        break;
      }
      break;
    case 2:
      for (i = 0; i <= H264_MAX_REFS; i++)
        if (p->dpb[i].used && p->dpb[i].long_term && p->dpb[i].long_term_frame_idx == h->mmco[k].a) p->dpb[i].used = 0;
      break;
    case 4:
      p->max_long_term_frame_idx = h->mmco[k].b - 1;
      for (i = 0; i <= H264_MAX_REFS; i++)
        if (p->dpb[i].used && p->dpb[i].long_term && p->dpb[i].long_term_frame_idx > p->max_long_term_frame_idx)
          p->dpb[i].used = 0;
      break;
    case 5:
      for (i = 0; i <= H264_MAX_REFS; i++) p->dpb[i].used = 0;
      p->max_long_term_frame_idx = -1;
      r |= 2;
      break;
    case 6:
      unmark_long_idx(p, h->mmco[k].b, NULL);
      cur->long_term = 1;
      cur->long_term_frame_idx = h->mmco[k].b;
      r |= 1;
      break;
    }
  }
  return r;
}

int h264_references(const struct h264_parser * p, struct h264_ref * refs);

/* the references as a driver is told of them: short-term newest first,
   then long-term by index */
static void snapshot(const struct h264_parser * p, struct h264_picture * pic)
{
  pic->nrefs = h264_references(p, pic->refs);
}

int h264_references(const struct h264_parser * p, struct h264_ref * refs)
{
  int i, j, n = 0;
  int idx[H264_MAX_REFS + 1];
  for (i = 0; i <= H264_MAX_REFS; i++) if (p->dpb[i].used && !p->dpb[i].long_term) idx[n++] = i;
  for (i = 1; i < n; i++)                         /* (newest first) */
    for (j = i; j > 0 && p->dpb[idx[j]].order > p->dpb[idx[j - 1]].order; j--) { int t = idx[j]; idx[j] = idx[j - 1]; idx[j - 1] = t; }
  {
    int m = n;
    for (i = 0; i <= H264_MAX_REFS; i++) if (p->dpb[i].used && p->dpb[i].long_term) idx[m++] = i;
    for (i = n + 1; i < m; i++)
      for (j = i; j > n && p->dpb[idx[j]].long_term_frame_idx < p->dpb[idx[j - 1]].long_term_frame_idx; j--) {
        int t = idx[j]; idx[j] = idx[j - 1]; idx[j - 1] = t;
      }
    n = m;
  }
  if (n > H264_MAX_REFS) n = H264_MAX_REFS;
  for (i = 0; i < n; i++) {
    const struct h264_dpb_frame * f = &p->dpb[idx[i]];
    refs[i].long_term = f->long_term;
    refs[i].non_existing = f->non_existing;
    refs[i].frame_idx = f->long_term ? f->long_term_frame_idx : f->frame_num;
    refs[i].poc_top = f->poc_top;
    refs[i].poc_bottom = f->poc_bottom;
    refs[i].id = f->order;
  }
  return n;
}

/* the VUI's word, or the DPB's size (MaxDpbMbs, Table A-1) */
int h264_reorder(const struct h264_sps * s)
{
  int mbs, l = s->level_idc, f = s->width_mbs * s->height_map_units;
  if (s->bitstream_restriction) return s->max_num_reorder_frames;
  if (l <= 10) mbs = 396; else if (l == 11) mbs = (s->constraint_flags & 0x10) ? 396 : 900;
  else if (l <= 20) mbs = 2376; else if (l == 21) mbs = 4752; else if (l <= 30) mbs = 8100;
  else if (l == 31) mbs = 18000; else if (l == 32) mbs = 20480; else if (l <= 41) mbs = 32768;
  else if (l == 42) mbs = 34816; else if (l == 50) mbs = 110400; else mbs = 184320;
  f = f > 0 ? mbs / f : 16;
  return f > 16 ? 16 : f < 1 ? 1 : f;
}

/* ---- NAL units ---- */

int h264_next_nal(const uint8_t * b, size_t n, size_t * at, size_t * start, size_t * len)
{
  size_t i = *at, s;
  /* the next start code */
  while (i + 3 <= n && !(b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1)) i++;
  if (i + 3 > n) { *at = n; return 0; }
  s = i + 3;
  i = s;
  while (i + 3 <= n && !(b[i] == 0 && b[i + 1] == 0 && (b[i + 2] == 1 || b[i + 2] == 0))) i++;
  if (i + 3 > n) i = n;
  /* (trailing zero bytes: trailing_zero_8bits, not the NAL unit's) */
  {
    size_t e = i;
    while (e > s && b[e - 1] == 0) e--;
    *len = e - s;
  }
  *start = s;
  *at = i;
  return 1;
}

static uint8_t rb[4096];                          /* (one parser at a time per process: its headers' RBSP) */

int h264_parse_nal(struct h264_parser * p, const uint8_t * nal, size_t n)
{
  struct bits b;
  int type;
  if (n < 1) return 0;
  type = nal[0] & 31;
  if (type != 7 && type != 8) return 0;
  memset(&b, 0, sizeof b);
  b.p = rb;
  b.n = rbsp(nal + 1, n - 1, rb, sizeof rb);
  T("forbidden_zero_bit", nal[0] >> 7);
  T("nal_ref_idc", (nal[0] >> 5) & 3);
  T("nal_unit_type", type);
  return type == 7 ? parse_sps(p, &b) : parse_pps(p, &b);
}

void h264_parser_init(struct h264_parser * p)
{
  memset(p, 0, sizeof *p);
  p->max_long_term_frame_idx = -1;
}

void h264_parser_reset(struct h264_parser * p)
{
  memset(p->dpb, 0, sizeof p->dpb);
  p->max_long_term_frame_idx = -1;
  p->have_prev = 0;
  p->prev_poc_msb = p->prev_poc_lsb = p->prev_frame_num_offset = p->prev_frame_num = p->prev_ref_frame_num = 0;
  p->prev_mmco5 = 0;
}

int h264_parse_au(struct h264_parser * p, const uint8_t * au, size_t n, struct h264_picture * pic)
{
  size_t at = 0, st, len;
  int have = 0, i;
  const struct h264_sps * s;
  const struct h264_pps * q;
  struct h264_slice h;
  memset(pic, 0, sizeof *pic);
  p->error[0] = 0;
  while (h264_next_nal(au, n, &at, &st, &len)) {
    const uint8_t * nal = au + st;
    int type, ref;
    struct bits b;
    if (len < 1) continue;
    type = nal[0] & 31;
    ref = (nal[0] >> 5) & 3;
    if (type == 7 || type == 8) {
      if (h264_parse_nal(p, nal, len) < 0) return -1;
      continue;
    }
    if (type != 1 && type != 5) {
      if (type == 2 || type == 3 || type == 4) return fail(p, "a stream in data partitions (NAL type %d)", type);
      if (type == 20) return fail(p, "an MVC stream");
      continue;
    }
    memset(&b, 0, sizeof b);
    b.p = rb;
    b.n = rbsp(nal + 1, len - 1, rb, sizeof rb);
    T("forbidden_zero_bit", nal[0] >> 7);
    T("nal_ref_idc", ref);
    T("nal_unit_type", type);
    if (!have) {
      if (parse_slice(p, &b, ref, type, &pic->first) < 0) return -1;
      have = 1;
      pic->slices = 1;
      pic->slice_types = 1 << (pic->first.slice_type % 5);
    } else {
      if (parse_slice(p, &b, ref, type, &h) < 0) return -1;
      if (h.frame_num != pic->first.frame_num || h.pps_id != pic->first.pps_id || h.idr != pic->first.idr)
        return fail(p, "two pictures in an access unit");
      pic->slices++;
      pic->slice_types |= 1 << (h.slice_type % 5);
    }
  }
  if (!have) return 0;
  q = &p->pps[pic->first.pps_id];
  s = &p->sps[q->sps_id];
  if (!s->frame_mbs_only) return fail(p, "an interlaced stream (frame_mbs_only_flag 0)");
  if (s->separate_colour_plane) return fail(p, "separate colour planes");
  if (q->num_slice_groups_minus1 > 0) return fail(p, "slice groups (FMO)");
  pic->sps = s;
  pic->pps = q;
  pic->idr = pic->first.idr;
  pic->reference = pic->first.nal_ref_idc != 0;
  pic->num_ref_idx_l0_active_minus1 = pic->first.num_ref_idx_l0_active_minus1;
  pic->num_ref_idx_l1_active_minus1 = pic->first.num_ref_idx_l1_active_minus1;
  /* the scaling lists in use: the PPS's (rule B against the SPS's,
     rule A without them), else the SPS's */
  if (q->scaling_present) {
    uint8_t l4[6][16], l8[6][64];
    int present[12];
    memcpy(l4, q->sl4, sizeof l4);
    memcpy(l8, q->sl8, sizeof l8);
    memcpy(present, q->scaling_list_present, sizeof present);
    if (s->scaling_present) fall_back(present, l4, l8, (uint8_t (*)[16])s->sl4, (uint8_t (*)[64])s->sl8);
    else fall_back(present, l4, l8, NULL, NULL);
    memcpy(pic->sl4, l4, sizeof pic->sl4);
    memcpy(pic->sl8[0], l8[0], 64);
    memcpy(pic->sl8[1], l8[1], 64);
  } else {
    memcpy(pic->sl4, s->sl4, sizeof pic->sl4);
    memcpy(pic->sl8[0], s->sl8[0], 64);
    memcpy(pic->sl8[1], s->sl8[1], 64);
  }
  /* (a new size only at an IDR) */
  if (!pic->idr && p->active_w && (p->active_w != s->width || p->active_h != s->height))
    return fail(p, "a new SPS of another size without an IDR");
  p->active_sps = s;
  p->active_w = s->width;
  p->active_h = s->height;
  {
    int max_fn = 1 << s->log2_max_frame_num, msb, fno, marked;
    struct h264_dpb_frame * cur;
    if (pic->idr) h264_parser_reset(p);
    /* a gap in frame_num (8.2.5.2): frames that do not exist, through the
       sliding window (only the last max_num_ref_frames can stay); each
       one a picture for FrameNumOffset's wraps */
    else if (p->have_prev && pic->first.frame_num != p->prev_ref_frame_num &&
             pic->first.frame_num != (p->prev_ref_frame_num + 1) % max_fn) {
      int fnum = (p->prev_ref_frame_num + 1) % max_fn, missing = (pic->first.frame_num - fnum + max_fn) % max_fn;
      for (i = 0; i < missing; i++, fnum = (fnum + 1) % max_fn) {
        struct h264_dpb_frame * f;
        struct h264_slice g = pic->first;       /* (8.2.1 for its FrameNumOffset only) */
        struct h264_picture gp;
        int gmsb, gfno;
        g.frame_num = fnum;
        g.nal_ref_idc = 1;
        g.idr = 0;
        g.delta_poc[0] = g.delta_poc[1] = g.delta_poc_bottom = 0;
        memset(&gp, 0, sizeof gp);
        poc(p, s, &g, &gp, &gmsb, &gfno);
        p->prev_frame_num_offset = gfno;
        p->prev_frame_num = fnum;
        p->prev_mmco5 = 0;
        if (missing - i > s->max_num_ref_frames) continue;
        sliding_window(p, fnum, max_fn, s->max_num_ref_frames);
        if (!(f = free_frame(p))) break;
        memset(f, 0, sizeof *f);
        f->used = 1;
        f->non_existing = 1;
        f->frame_num = fnum;
        /* (its POCs unspecified: the newest short-term frame's + 2, as
           FFmpeg gives a missing frame to VA-API's drivers) */
        {
          int k, newest = -1;
          for (k = 0; k <= H264_MAX_REFS; k++)
            if (&p->dpb[k] != f && p->dpb[k].used && !p->dpb[k].long_term && (newest < 0 || p->dpb[k].order > p->dpb[newest].order)) newest = k;
          f->poc_top = f->poc_bottom = newest >= 0 ? (p->dpb[newest].poc_top < p->dpb[newest].poc_bottom ?
                                                      p->dpb[newest].poc_top : p->dpb[newest].poc_bottom) + 2 : 0;
        }
        f->order = ++p->counter;
        pic->gap_frames++;
      }
      p->prev_ref_frame_num = (pic->first.frame_num - 1 + max_fn) % max_fn;
    }
    poc(p, s, &pic->first, pic, &msb, &fno);
    snapshot(p, pic);
    /* its own marking, for the next pictures */
    pic->id = ++p->counter;
    pic->mmco5 = 0;
    marked = 0;
    cur = NULL;
    if (pic->reference) {
      struct h264_dpb_frame me;
      memset(&me, 0, sizeof me);
      me.used = 1;
      me.frame_num = pic->first.frame_num;
      me.poc_top = pic->poc_top;
      me.poc_bottom = pic->poc_bottom;
      me.order = pic->id;
      if (pic->idr) {
        if (pic->first.long_term_reference_flag) { me.long_term = 1; me.long_term_frame_idx = 0; p->max_long_term_frame_idx = 0; }
        else p->max_long_term_frame_idx = -1;
      } else if (pic->first.adaptive_ref_pic_marking) {
        marked = mmco(p, &pic->first, max_fn, &me);
        /* (an mmco5: its frame_num 0 from now on, its POCs from 0 on by
           tempPicOrderCnt, 8.2.1; FFmpeg keeps them as decoded, and the
           next pictures' after them, which only a B picture's temporal
           distances can tell) */
        if (marked & 2) {
          int t = pic->poc;
          pic->mmco5 = 1;
          me.poc_top -= t;
          me.poc_bottom -= t;
          me.frame_num = 0;
        }
      } else sliding_window(p, pic->first.frame_num, max_fn, s->max_num_ref_frames);
      /* (a stream that keeps more than max_num_ref_frames after its
         operations, against the standard: the oldest short-term out) */
      if (count_refs(p, NULL) >= (s->max_num_ref_frames > 0 ? s->max_num_ref_frames : 1))
        sliding_window(p, me.frame_num, max_fn, s->max_num_ref_frames);
      if ((cur = free_frame(p))) *cur = me;
      else return fail(p, "the reference frames overflow the DPB");
    }
    /* 8.2.1's state for the next picture */
    p->have_prev = 1;
    p->prev_mmco5 = pic->mmco5;
    if (pic->reference) {
      p->prev_poc_msb = pic->mmco5 ? 0 : msb;
      p->prev_poc_lsb = pic->mmco5 ? pic->poc_top - pic->poc : pic->first.poc_lsb;
      p->prev_ref_frame_num = pic->mmco5 ? 0 : pic->first.frame_num;
    }
    p->prev_frame_num_offset = pic->mmco5 ? 0 : fno;
    p->prev_frame_num = pic->mmco5 ? 0 : pic->first.frame_num;
  }
  return 1;
}

/* ---- a slice's reference lists (8.2.4), frames ---- */

static int ref_poc(const struct h264_ref * r) { return r->poc_top < r->poc_bottom ? r->poc_top : r->poc_bottom; }

/* idx[from..n) sorted by key, ascending */
static void by_key(signed char * idx, int from, int n, const int * key)
{
  int i, j;
  for (i = from + 1; i < n; i++)
    for (j = i; j > from && key[(int)idx[j]] < key[(int)idx[j - 1]]; j--) { signed char t = idx[j]; idx[j] = idx[j - 1]; idx[j - 1] = t; }
}

/* the initial lists (8.2.4.2.1, 8.2.4.2.3): how many entries */
static int init_list(const struct h264_picture * pic, int b, int l, int max_fn, signed char * idx)
{
  int i, n = 0, at, key[H264_MAX_REFS], cur = pic->poc;
  if (!b) {                                       /* (by PicNum, the highest first) */
    for (i = 0; i < pic->nrefs; i++)
      if (!pic->refs[i].long_term) {
        int fn = pic->refs[i].frame_idx;
        key[i] = -(fn > pic->first.frame_num ? fn - max_fn : fn);
        idx[n++] = (signed char)i;
      }
    by_key(idx, 0, n, key);
  } else {
    int pass;
    for (pass = 0; pass < 2; pass++) {            /* (list 0: the past, the nearest first, then the future) */
      int past = pass == l;
      at = n;
      for (i = 0; i < pic->nrefs; i++) {
        const struct h264_ref * r = &pic->refs[i];
        int po = ref_poc(r);
        if (r->long_term || (r->non_existing && pic->sps->poc_type == 0) || (po <= cur) != past) continue;
        key[i] = past ? -po : po;
        idx[n++] = (signed char)i;
      }
      by_key(idx, at, n, key);
    }
  }
  at = n;
  for (i = 0; i < pic->nrefs; i++) if (pic->refs[i].long_term) { key[i] = pic->refs[i].frame_idx; idx[n++] = (signed char)i; }
  by_key(idx, at, n, key);
  return n;
}

/* the modifications sent (8.2.4.3): a frame not there leaves the list as
   it is */
static void modify(const struct h264_picture * pic, const struct h264_slice_data * d, int l, int max_fn, signed char * list)
{
  int cur = pic->first.frame_num, pred = cur, k, i, at = 0, n = d->n[l];
  for (k = 0; k < d->nmods[l] && at < n; k++) {
    int idc = d->mods[l][k].idc, v = d->mods[l][k].v, want, found = -1, c, to;
    if (idc < 2) {
      if (v >= max_fn) continue;
      pred += idc == 0 ? -(v + 1) : v + 1;
      if (pred < 0) pred += max_fn;
      if (pred >= max_fn) pred -= max_fn;
      want = pred;                                /* (its frame_num: PicNum's wrap undone) */
    } else want = v;
    for (i = 0; i < pic->nrefs; i++) if (pic->refs[i].long_term == (idc == 2) && pic->refs[i].frame_idx == want) { found = i; break; }
    if (found < 0) continue;
    for (c = n; c > at; c--) list[c] = list[c - 1];   /* (list has n + 1 places) */
    list[at++] = (signed char)found;
    for (c = to = at; c <= n; c++) if (list[c] != found) list[to++] = list[c];
  }
}

int h264_slice_lists(struct h264_parser * p, const struct h264_picture * pic, const uint8_t * nal, size_t n,
                     struct h264_slice_data * d)
{
  struct bits b;
  signed char full[2][H264_MAX_REFS + 1];
  int l, i, k[2] = { 0, 0 }, type, max_fn, r;
  void (*tr)(void *, const char *, long long) = p->trace;
  memset(d, 0, sizeof *d);
  memset(d->list, -1, sizeof d->list);
  if (n < 2) return fail(p, "a slice cut short");
  memset(&b, 0, sizeof b);
  b.p = rb;
  b.n = rbsp(nal + 1, n - 1, rb, sizeof rb);
  p->want = d;
  p->trace = NULL;                                /* (traced by h264_parse_au already) */
  r = parse_slice(p, &b, (nal[0] >> 5) & 3, nal[0] & 31, &d->h);
  p->want = NULL;
  p->trace = tr;
  if (r < 0) return -1;
  d->data_bits = 8 + d->h.header_bits;
  d->qp = 26 + pic->pps->pic_init_qp_minus26 + d->h.slice_qp_delta;
  type = d->h.slice_type % 5;
  max_fn = 1 << pic->sps->log2_max_frame_num;
  if (type == 0 || type == 3 || type == 1) d->n[0] = d->h.num_ref_idx_l0_active_minus1 + 1;
  if (type == 1) d->n[1] = d->h.num_ref_idx_l1_active_minus1 + 1;
  if (d->n[0] > 32 || d->n[1] > 32) return fail(p, "a slice's reference lists");
  for (l = 0; l < 2; l++) if (d->n[l]) k[l] = init_list(pic, type == 1, l, max_fn, full[l]);
  if (type == 1 && k[1] > 1 && k[0] == k[1] && !memcmp(full[0], full[1], (size_t)k[1])) {
    signed char t = full[1][0]; full[1][0] = full[1][1]; full[1][1] = t;
  }
  for (l = 0; l < 2; l++) {
    signed char list[33];
    memset(list, -1, sizeof list);
    for (i = 0; i < d->n[l] && i < k[l]; i++) list[i] = full[l][i];
    modify(pic, d, l, max_fn, list);
    memcpy(d->list[l], list, (size_t)d->n[l]);
  }
  return 0;
}
