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
 * h264parse: what a stateless H.264 decoder needs besides the bitstream
 * (doc/decisions/media.md, choice 11; mynos-rawl's UVD): the sequence and
 * picture parameter sets, each picture's slice header, its picture order
 * count (8.2.1), and the reference frames it may use, as the decoded
 * picture buffer holds them before it is decoded (8.2.4, 8.2.5: the
 * sliding window, memory_management_control_operation, the frames of a
 * gap in frame_num). Hardware-neutral: a VA-API or UVD message is filled
 * from it, as Mesa's VA front end fills pipe_h264_picture_desc from what
 * an application (FFmpeg) parsed. Written from ITU-T H.264 (08/2021),
 * sections 7.3, 7.4, 8.2.1 and 8.2.5; Mesa's frontends/va/picture_h264.c
 * and FFmpeg's vaapi_h264.c read for what a driver is given (the
 * reference frames' order: short-term newest first, then long-term).
 *
 * One access unit at a time (a container's packet: an MP4 sample, a
 * WebM block), in Annex B (start codes); progressive frames only
 * (frame_mbs_only_flag 1: a field or MBAFF stream is refused, the
 * caller decodes it otherwise).
 */

#ifndef H264PARSE_H
#define H264PARSE_H

#include <stddef.h>
#include <stdint.h>

#define H264_MAX_REFS 16

struct h264_sps {
  int valid;
  int profile_idc, constraint_flags, level_idc, id;
  int chroma_format_idc, separate_colour_plane, bit_depth_luma, bit_depth_chroma;
  int transform_bypass, scaling_present;
  int scaling_list_present[12];            /* (seq_scaling_list_present_flag) */
  uint8_t sl4[6][16], sl8[6][64];          /* as read, raster order (fall-back rule A applied) */
  int log2_max_frame_num, poc_type, log2_max_poc_lsb, delta_pic_order_always_zero;
  int offset_for_non_ref_pic, offset_for_top_to_bottom_field, num_ref_frames_in_poc_cycle;
  int offset_for_ref_frame[256];
  int max_num_ref_frames, gaps_allowed;
  int width_mbs, height_map_units, frame_mbs_only, mbaff, direct_8x8_inference;
  int crop, crop_left, crop_right, crop_top, crop_bottom;   /* (frame_crop_*_offset) */
  int vui, video_full_range, colour_description, matrix_coefficients;
  int bitstream_restriction, max_num_reorder_frames, max_dec_frame_buffering;   /* -1: not said */
  /* derived */
  int width, height;                       /* the coded picture's luma samples */
  int crop_x, crop_y, crop_w, crop_h;      /* the picture shown, in luma samples */
};

struct h264_pps {
  int valid;
  int id, sps_id;
  int entropy_coding_mode, bottom_field_pic_order_in_frame_present;
  int num_slice_groups_minus1, slice_group_map_type, slice_group_change_rate_minus1;
  int num_ref_idx_l0_default_active_minus1, num_ref_idx_l1_default_active_minus1;
  int weighted_pred, weighted_bipred_idc;
  int pic_init_qp_minus26, pic_init_qs_minus26, chroma_qp_index_offset;
  int deblocking_filter_control_present, constrained_intra_pred, redundant_pic_cnt_present;
  int transform_8x8_mode, scaling_present, second_chroma_qp_index_offset;
  int scaling_list_present[12];
  uint8_t sl4[6][16], sl8[6][64];          /* as read (raster); resolved against the SPS at activation */
};

#define H264_MMCO_MAX 66

struct h264_slice {
  int nal_ref_idc, nal_unit_type, idr;
  int first_mb, slice_type, pps_id, colour_plane_id, frame_num;
  int field_pic, bottom_field, idr_pic_id, poc_lsb, delta_poc_bottom, delta_poc[2];
  int redundant_pic_cnt, direct_spatial_mv_pred;
  int num_ref_idx_override, num_ref_idx_l0_active_minus1, num_ref_idx_l1_active_minus1;
  int no_output_of_prior_pics, long_term_reference_flag, adaptive_ref_pic_marking;
  int n_mmco;
  struct { int op, a, b; } mmco[H264_MMCO_MAX];   /* (a: difference_of_pic_nums_minus1 or
                                                     long_term_pic_num; b: long_term_frame_idx
                                                     or max_long_term_frame_idx_plus1) */
  int cabac_init_idc, slice_qp_delta, sp_for_switch, slice_qs_delta;
  int disable_deblocking_filter_idc, slice_alpha_c0_offset_div2, slice_beta_offset_div2;
  int header_bits;                         /* the slice header's bits (after the NAL header, in the RBSP) */
};

/* a reference frame as a driver is told of it (VA-API's ReferenceFrames) */
struct h264_ref {
  int frame_idx;                           /* FrameNum, or LongTermFrameIdx when long */
  int long_term, non_existing;
  int poc_top, poc_bottom;
  unsigned long long id;                   /* its picture's id (a frame that does not exist: its own, no picture's) */
};

/* an access unit parsed: its picture */
struct h264_picture {
  const struct h264_sps * sps;
  const struct h264_pps * pps;
  struct h264_slice first;                 /* its first slice's header */
  int slices, slice_types;                 /* how many; a bit per slice_type % 5 */
  unsigned long long id;                   /* never the same twice: which picture a later one's refs mean */
  int idr, reference, mmco5;               /* (mmco5: the POCs start again after it) */
  int poc_top, poc_bottom, poc;            /* its picture order count (before an mmco5's reset) */
  int num_ref_idx_l0_active_minus1, num_ref_idx_l1_active_minus1;   /* the first slice's */
  /* the frames in the DPB marked "used for reference" when it is
     decoded (before its own marking): short-term newest first, then
     long-term by LongTermFrameIdx */
  int nrefs;
  struct h264_ref refs[H264_MAX_REFS];
  uint8_t sl4[6][16], sl8[2][64];          /* the scaling lists in use (raster; 8x8: intra Y, inter Y) */
  int gap_frames;                          /* frames of a frame_num gap put in before it */
};

/* A slice as an engine needs it that decodes macroblocks only (Intel's
   MFX; the UVD reads the slice headers itself): the reference lists
   (8.2.4), the explicit weights, where the macroblocks begin. */
#define H264_MODS_MAX 66
struct h264_slice_data {
  struct h264_slice h;
  int n[2];                                /* the lists' active entries (0: the slice has not that list) */
  signed char list[2][32];                 /* indices in the picture's refs; -1: none (past n, or a frame lost) */
  int luma_log2_denom, chroma_log2_denom;
  short w[2][32][6];                       /* luma's weight, offset, Cb's, Cr's (the inferred ones where not sent) */
  int qp;                                  /* SliceQPY */
  int data_bits;                           /* slice_data's first bit from the NAL unit's first byte (its header
                                              counted), the emulation prevention bytes not counted */
  int nmods[2];                            /* (the modifications as sent) */
  struct { unsigned char idc; int v; } mods[2][H264_MODS_MAX];
};

/* the decoder's state across access units */
struct h264_dpb_frame {
  int used;                                /* 0 free; else a reference frame */
  int long_term, non_existing;
  int frame_num, long_term_frame_idx;
  int poc_top, poc_bottom;
  unsigned long long order;                /* decode order (short-term newest first) */
};

struct h264_parser {
  struct h264_sps sps[32];
  struct h264_pps pps[256];
  const struct h264_sps * active_sps;
  int active_w, active_h;
  /* 8.2.1's state, from the previous reference picture (types 0) and the previous picture (1, 2) */
  int prev_poc_msb, prev_poc_lsb, prev_frame_num_offset, prev_frame_num, prev_ref_frame_num;
  int prev_mmco5;
  int have_prev;
  struct h264_dpb_frame dpb[H264_MAX_REFS + 1];
  int max_long_term_frame_idx;             /* "no long-term frame indices": -1 */
  unsigned long long counter;
  /* the slice header dump (h264parse-test): each syntax element as
     "name = value", trace_headers' names */
  struct h264_slice_data * want;           /* (h264_slice_lists': what the header's parse fills) */
  void (*trace)(void * cookie, const char * name, long long value);
  void * trace_cookie;
  char error[160];
};

void h264_parser_init(struct h264_parser * p);
/* the stream's start again (a seek: the next access unit an IDR); the
   parameter sets kept */
void h264_parser_reset(struct h264_parser * p);

/* an SPS or PPS as a container's configuration gives it (avcC's: the NAL
   unit with its header, without a start code): 0, or -1 (p->error) */
int h264_parse_nal(struct h264_parser * p, const uint8_t * nal, size_t n);

/* an access unit in Annex B: its parameter sets taken, its picture in
   *pic (1), nothing to decode (0: parameter sets, SEI only), or -1
   (p->error: corrupt, or a stream this parser does not take). Its
   reference marking applied once pic is filled: the next access unit's
   state */
int h264_parse_au(struct h264_parser * p, const uint8_t * au, size_t n, struct h264_picture * pic);

/* a slice of the picture h264_parse_au has just given (nal: its unit,
   without a start code), with its reference lists: 0, or -1 (p->error) */
int h264_slice_lists(struct h264_parser * p, const struct h264_picture * pic, const uint8_t * nal, size_t n,
                     struct h264_slice_data * d);

/* the frames marked "used for reference" now (after the last access
   unit's marking), as h264_picture's refs: how many */
int h264_references(const struct h264_parser * p, struct h264_ref * refs);

/* how many pictures may have to wait for a later one shown before them */
int h264_reorder(const struct h264_sps * s);

/* the NAL units of an Annex B buffer, one by one: from *at, the next
   one's start (after its start code) and length: 1, or 0 at the end */
int h264_next_nal(const uint8_t * b, size_t n, size_t * at, size_t * start, size_t * len);

#endif
