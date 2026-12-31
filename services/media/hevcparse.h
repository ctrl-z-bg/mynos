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
 * hevcparse: what a stateless HEVC decoder needs besides the bitstream
 * (doc/decisions/media.md, choice 11; mynos-gyzz.25: the Raspberry Pi 4's
 * and 5's): the sequence and picture parameter sets, every slice segment's
 * header, each picture's order count (8.3.1), its reference picture set
 * and lists (8.3.2, 8.3.4), and the decoded picture buffer: which surface
 * a picture is decoded into, which are its references, which is shown
 * next (C.5.2, "bumping"). Hardware-neutral. Written from ITU-T H.265
 * (08/2021), sections 7.3, 7.4, 8.3 and C.5.2.
 *
 * One access unit at a time (a container's packet), in Annex B. Main,
 * Main 10 and Main Still Picture (4:2:0, 8 or 10 bits); the base layer
 * only.
 */

#ifndef HEVCPARSE_H
#define HEVCPARSE_H

#include <stddef.h>
#include <stdint.h>

#define HEVC_MAX_REFS 16
/* the surfaces a decoder has: the DPB's 16, the current one, and those
   to be shown that the caller has not taken yet */
#define HEVC_SURFACES 20

#define HEVC_B 0
#define HEVC_P 1
#define HEVC_I 2

struct hevc_scaling {                      /* raster order */
  uint8_t l4[6][16], l8[6][64], l16[6][64], l32[2][64], dc16[6], dc32[2];
};

/* a short-term reference picture set, derived (7.4.8) */
struct hevc_rps {
  int nneg, npos;                          /* S0: before in output order, S1: after */
  int delta[2][16];
  uint8_t used[2][16];
};

struct hevc_sps {
  int valid, id;
  int profile, level, max_sub_layers, temporal_id_nesting;
  int width, height;                       /* the coded picture's luma samples */
  int crop_x, crop_y, crop_w, crop_h;      /* the picture shown, in luma samples */
  int bit_depth, log2_max_poc_lsb;
  int max_dec_pic_buffering, max_num_reorder, max_latency_increase;   /* (the highest sub-layer's; the first as DpbSize) */
  int log2_min_cb, log2_ctb, log2_min_tb, log2_max_tb;
  int max_tr_depth_inter, max_tr_depth_intra;
  int scaling_enabled, amp, sao, pcm, pcm_depth_luma, pcm_depth_chroma;
  int log2_min_pcm, log2_max_pcm, pcm_loop_filter_disabled;
  int nrps;
  struct hevc_rps rps[65];
  int long_term_present, nlt;
  int lt_poc_lsb[33];
  uint8_t lt_used[33];
  int temporal_mvp, strong_intra;
  int full_range, matrix_coeffs, transfer;  /* the VUI's (2: not said) */
  struct hevc_scaling sl;
};

struct hevc_pps {
  int valid, id, sps_id;
  int dependent_slices, output_flag_present, extra_slice_bits, sign_hiding, cabac_init_present;
  int l0_default, l1_default, init_qp, constrained_intra, transform_skip;
  int cu_qp_delta, cu_qp_delta_depth, cb_qp_offset, cr_qp_offset, slice_chroma_qp_present;
  int weighted_pred, weighted_bipred, transquant_bypass, tiles, wpp;
  int tile_cols, tile_rows, uniform;
  int col_w[20], row_h[22];                 /* (as read; hevc_tiles derives the uniform ones) */
  int loop_filter_across_tiles, loop_filter_across_slices;
  int deblocking_override, deblocking_disabled, beta_div2, tc_div2;
  int scaling_present, lists_modification, log2_par_mrg, slice_ext;
  struct hevc_scaling sl;
};

struct hevc_weights {
  int luma_denom, chroma_denom;             /* log2 */
  int16_t luma[2][16], luma_off[2][16];     /* the weights themselves (not the deltas) */
  int16_t chroma[2][16][2], chroma_off[2][16][2];
};

struct hevc_slice {
  int nal_type, temporal_id;
  int first, no_output_of_prior, pps_id, dependent, address;
  int type, output, poc_lsb;
  int temporal_mvp, sao_luma, sao_chroma;
  int nref[2];
  uint8_t ref[2][16];                       /* the lists: indices into the picture's refs */
  int mvd_l1_zero, cabac_init, collocated_l0, collocated_ref;
  int merge_cand;                           /* MaxNumMergeCand */
  int qp, cb_qp_offset, cr_qp_offset;       /* (qp: SliceQpY) */
  int deblocking_disabled, beta_div2, tc_div2, loop_filter_across;
  struct hevc_weights w;
  size_t nal, nal_len;                      /* the NAL unit (its header first) in the access unit */
  int st_rps_bits;                          /* st_ref_pic_set's bits when in this header, else 0 */
  int entry_points;                         /* num_entry_point_offsets (tiles, wavefronts) */
  size_t data;                              /* where slice_segment_data starts in it, its emulation
                                               prevention bytes counted */
  /* (the lists before the references are known) */
  int modification[2];
  uint8_t list_entry[2][16];
};

struct hevc_ref { int surface, poc, long_term; };

/* an access unit parsed: its picture */
struct hevc_picture {
  const struct hevc_sps * sps;
  const struct hevc_pps * pps;
  const struct hevc_scaling * scaling;      /* the lists in use, or NULL */
  int surface, poc, irap, idr, reference;   /* (reference: not a sub-layer non-reference picture) */
  int temporal_id;
  int nrefs;                                /* what it may refer to */
  struct hevc_ref refs[HEVC_MAX_REFS];
  int nslices;
  const struct hevc_slice * slices;         /* (the parser's, until the next access unit) */
};

struct hevc_frame {
  int used;                                 /* a picture is in the DPB */
  int ref;                                  /* 0 not a reference, 1 short-term, 2 long-term */
  int output;                               /* to be shown, not yet chosen */
  int queued;                               /* chosen, the caller has not let go of it */
  int poc, latency;
  long long pts;
  int cx, cy, cw, ch, depth, full_range, matrix;
};

struct hevc_shown { int surface, poc, x, y, w, h, depth, full_range, matrix; long long pts; };

struct hevc_parser {
  struct hevc_sps sps[16];
  struct hevc_pps pps[64];
  struct hevc_sps active;                   /* (copies: a new set may come under the same number) */
  struct hevc_pps active_pps;
  struct hevc_frame dpb[HEVC_SURFACES];
  int queue[HEVC_SURFACES], nqueue;         /* the surfaces to show, in order */
  int started, no_rasl;                     /* an IRAP picture was seen; the last one's NoRaslOutputFlag */
  int eos;                                  /* an end of sequence came before this picture */
  int prev_tid0_poc;
  struct hevc_slice * slices;
  int nslices, cap;
  long long dropped;                        /* pictures left out: their references missing */
  char error[160];
};

void hevc_parser_init(struct hevc_parser * p);
void hevc_parser_free(struct hevc_parser * p);
/* a seek: the pictures forgotten, the parameter sets kept */
void hevc_parser_reset(struct hevc_parser * p);

/* an access unit in Annex B: 1 (*pic: decode it into its surface, before
   anything is taken out), 0 (nothing to decode: parameter sets only, or a
   picture whose references are not there: the stream entered in its
   middle), -1 (p->error: corrupt, or not taken) */
int hevc_parse_au(struct hevc_parser * p, const uint8_t * au, size_t n, long long pts, struct hevc_picture * pic);
/* the next picture to show, in display order: 1, its surface the
   caller's until hevc_release; or 0 */
int hevc_next(struct hevc_parser * p, struct hevc_shown * out);
void hevc_release(struct hevc_parser * p, int surface);
/* the stream's end: all that is held comes out (hevc_next) */
void hevc_flush(struct hevc_parser * p);

/* the tiles' bounds in CTBs, cols + 1 and rows + 1 of them */
void hevc_tiles(const struct hevc_sps * s, const struct hevc_pps * p, int * col_bd, int * row_bd);

#endif
