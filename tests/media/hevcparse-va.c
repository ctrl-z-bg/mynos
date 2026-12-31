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
 * hevcparse-va: hevcparse.c proved on a Linux PC: a raw HEVC stream
 * (Annex B) parsed by it, each picture decoded by the PC's own stateless
 * decoder through VA-API (which must be told all that hevcparse derives:
 * the reference sets, the lists, the weights, the scaling lists), and the
 * pictures written in the order hevcparse gives them, to be compared with
 * FFmpeg's (tests/media/hevcparse-check.sh). No part of MyNOS.
 *
 *   hevcparse-va [-d /dev/dri/renderD128] FILE.bit > pictures (NV12, or P010)
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <va/va.h>
#include "../../services/media/hevcparse.h"

extern VADisplay vaGetDisplayDRM(int fd);

static VADisplay dpy;
static VAConfigID cfg = VA_INVALID_ID;
static VAContextID ctx = VA_INVALID_ID;
static VASurfaceID surf[HEVC_SURFACES];
static int cw, ch, cdepth;
static struct hevc_parser P;
static int pictures, refused;

#define VA(x) do { VAStatus st_ = (x); if (st_ != VA_STATUS_SUCCESS) { fprintf(stderr, "%s: %s\n", #x, vaErrorStr(st_)); exit(2); } } while (0)

static void take_out(void)
{
  struct hevc_shown o;
  while (hevc_next(&P, &o)) {
    VAImage im;
    unsigned char * m;
    int y, b = o.depth > 8 ? 2 : 1;
    VA(vaSyncSurface(dpy, surf[o.surface]));
    VA(vaDeriveImage(dpy, surf[o.surface], &im));
    VA(vaMapBuffer(dpy, im.buf, (void **)&m));
    for (y = 0; y < o.h; y++) fwrite(m + im.offsets[0] + (size_t)(o.y + y) * im.pitches[0] + (size_t)(o.x * b), 1, (size_t)(o.w * b), stdout);
    for (y = 0; y < (o.h + 1) / 2; y++) fwrite(m + im.offsets[1] + (size_t)(o.y / 2 + y) * im.pitches[1] + (size_t)(o.x * b), 1, (size_t)((o.w + 1) / 2 * 2 * b), stdout);
    vaUnmapBuffer(dpy, im.buf);
    vaDestroyImage(dpy, im.image_id);
    hevc_release(&P, o.surface);
    pictures++;
  }
}

static void surfaces(const struct hevc_sps * s)
{
  VASurfaceAttrib a;
  if (cw == s->width && ch == s->height && cdepth == s->bit_depth) return;
  if (ctx != VA_INVALID_ID) { vaDestroyContext(dpy, ctx); vaDestroySurfaces(dpy, surf, HEVC_SURFACES); vaDestroyConfig(dpy, cfg); }
  cw = s->width; ch = s->height; cdepth = s->bit_depth;
  VA(vaCreateConfig(dpy, cdepth > 8 ? VAProfileHEVCMain10 : VAProfileHEVCMain, VAEntrypointVLD, NULL, 0, &cfg));
  a.type = VASurfaceAttribPixelFormat;
  a.flags = VA_SURFACE_ATTRIB_SETTABLE;
  a.value.type = VAGenericValueTypeInteger;
  a.value.value.i = cdepth > 8 ? VA_FOURCC_P010 : VA_FOURCC_NV12;
  VA(vaCreateSurfaces(dpy, cdepth > 8 ? VA_RT_FORMAT_YUV420_10 : VA_RT_FORMAT_YUV420, (unsigned)cw, (unsigned)ch, surf, HEVC_SURFACES, &a, 1));
  VA(vaCreateContext(dpy, cfg, cw, ch, VA_PROGRESSIVE, surf, HEVC_SURFACES, &ctx));
}

static VABufferID bufs[4096];
static int nbufs;

static void render(int type, void * data, size_t size)
{
  if (nbufs == 4096) exit(2);
  VA(vaCreateBuffer(dpy, ctx, (VABufferType)type, (unsigned)size, 1, data, &bufs[nbufs++]));
}

/* the picture's buffers in one call, kept until its end (Intel's driver
   reads the slices only then) */
static void end_picture(void)
{
  int i;
  VA(vaRenderPicture(dpy, ctx, bufs, nbufs));
  VA(vaEndPicture(dpy, ctx));
  for (i = 0; i < nbufs; i++) vaDestroyBuffer(dpy, bufs[i]);
  nbufs = 0;
}

static void decode(const uint8_t * au, const struct hevc_picture * pic)
{
  const struct hevc_sps * s = pic->sps;
  const struct hevc_pps * p = pic->pps;
  VAPictureParameterBufferHEVC v;
  int i, k, j, col[24], row[24];
  memset(&v, 0, sizeof v);
  v.CurrPic.picture_id = surf[pic->surface];
  v.CurrPic.pic_order_cnt = pic->poc;
  for (i = 0; i < 15; i++) { v.ReferenceFrames[i].picture_id = VA_INVALID_ID; v.ReferenceFrames[i].flags = VA_PICTURE_HEVC_INVALID; }
  for (i = 0; i < pic->nrefs && i < 15; i++) {
    int in[3] = { 0, 0, 0 };
    v.ReferenceFrames[i].picture_id = surf[pic->refs[i].surface];
    v.ReferenceFrames[i].pic_order_cnt = pic->refs[i].poc;
    /* (whether a slice uses it: near enough to the sets for a driver) */
    for (k = 0; k < pic->nslices; k++) for (j = 0; j < 2; j++) { int n; for (n = 0; n < pic->slices[k].nref[j]; n++) if (pic->slices[k].ref[j][n] == i) in[0] = 1; }
    v.ReferenceFrames[i].flags = (pic->refs[i].long_term ? VA_PICTURE_HEVC_LONG_TERM_REFERENCE : 0) |
      (!in[0] ? 0 : pic->refs[i].long_term ? VA_PICTURE_HEVC_RPS_LT_CURR : pic->refs[i].poc < pic->poc ? VA_PICTURE_HEVC_RPS_ST_CURR_BEFORE : VA_PICTURE_HEVC_RPS_ST_CURR_AFTER);
  }
  v.pic_width_in_luma_samples = (uint16_t)s->width;
  v.pic_height_in_luma_samples = (uint16_t)s->height;
  v.pic_fields.bits.chroma_format_idc = 1;
  v.pic_fields.bits.pcm_enabled_flag = (unsigned)s->pcm;
  v.pic_fields.bits.scaling_list_enabled_flag = (unsigned)s->scaling_enabled;
  v.pic_fields.bits.transform_skip_enabled_flag = (unsigned)p->transform_skip;
  v.pic_fields.bits.amp_enabled_flag = (unsigned)s->amp;
  v.pic_fields.bits.strong_intra_smoothing_enabled_flag = (unsigned)s->strong_intra;
  v.pic_fields.bits.sign_data_hiding_enabled_flag = (unsigned)p->sign_hiding;
  v.pic_fields.bits.constrained_intra_pred_flag = (unsigned)p->constrained_intra;
  v.pic_fields.bits.cu_qp_delta_enabled_flag = (unsigned)p->cu_qp_delta;
  v.pic_fields.bits.weighted_pred_flag = (unsigned)p->weighted_pred;
  v.pic_fields.bits.weighted_bipred_flag = (unsigned)p->weighted_bipred;
  v.pic_fields.bits.transquant_bypass_enabled_flag = (unsigned)p->transquant_bypass;
  v.pic_fields.bits.tiles_enabled_flag = (unsigned)p->tiles;
  v.pic_fields.bits.entropy_coding_sync_enabled_flag = (unsigned)p->wpp;
  v.pic_fields.bits.pps_loop_filter_across_slices_enabled_flag = (unsigned)p->loop_filter_across_slices;
  v.pic_fields.bits.loop_filter_across_tiles_enabled_flag = (unsigned)p->loop_filter_across_tiles;
  v.pic_fields.bits.pcm_loop_filter_disabled_flag = (unsigned)s->pcm_loop_filter_disabled;
  v.sps_max_dec_pic_buffering_minus1 = (uint8_t)(s->max_dec_pic_buffering - 1);
  v.bit_depth_luma_minus8 = v.bit_depth_chroma_minus8 = (uint8_t)(s->bit_depth - 8);
  if (s->pcm) {
    v.pcm_sample_bit_depth_luma_minus1 = (uint8_t)(s->pcm_depth_luma - 1);
    v.pcm_sample_bit_depth_chroma_minus1 = (uint8_t)(s->pcm_depth_chroma - 1);
    v.log2_min_pcm_luma_coding_block_size_minus3 = (uint8_t)(s->log2_min_pcm - 3);
    v.log2_diff_max_min_pcm_luma_coding_block_size = (uint8_t)(s->log2_max_pcm - s->log2_min_pcm);
  }
  v.log2_min_luma_coding_block_size_minus3 = (uint8_t)(s->log2_min_cb - 3);
  v.log2_diff_max_min_luma_coding_block_size = (uint8_t)(s->log2_ctb - s->log2_min_cb);
  v.log2_min_transform_block_size_minus2 = (uint8_t)(s->log2_min_tb - 2);
  v.log2_diff_max_min_transform_block_size = (uint8_t)(s->log2_max_tb - s->log2_min_tb);
  v.max_transform_hierarchy_depth_intra = (uint8_t)s->max_tr_depth_intra;
  v.max_transform_hierarchy_depth_inter = (uint8_t)s->max_tr_depth_inter;
  v.init_qp_minus26 = (int8_t)(p->init_qp - 26);
  v.diff_cu_qp_delta_depth = (uint8_t)p->cu_qp_delta_depth;
  v.pps_cb_qp_offset = (int8_t)p->cb_qp_offset;
  v.pps_cr_qp_offset = (int8_t)p->cr_qp_offset;
  v.log2_parallel_merge_level_minus2 = (uint8_t)(p->log2_par_mrg - 2);
  if (p->tiles) {
    v.num_tile_columns_minus1 = (uint8_t)(p->tile_cols - 1);
    v.num_tile_rows_minus1 = (uint8_t)(p->tile_rows - 1);
    hevc_tiles(s, p, col, row);
    for (i = 0; i < p->tile_cols && i < 19; i++) v.column_width_minus1[i] = (uint16_t)(col[i + 1] - col[i] - 1);
    for (i = 0; i < p->tile_rows && i < 21; i++) v.row_height_minus1[i] = (uint16_t)(row[i + 1] - row[i] - 1);
  }
  v.slice_parsing_fields.bits.lists_modification_present_flag = (unsigned)p->lists_modification;
  v.slice_parsing_fields.bits.long_term_ref_pics_present_flag = (unsigned)s->long_term_present;
  v.slice_parsing_fields.bits.sps_temporal_mvp_enabled_flag = (unsigned)s->temporal_mvp;
  v.slice_parsing_fields.bits.cabac_init_present_flag = (unsigned)p->cabac_init_present;
  v.slice_parsing_fields.bits.output_flag_present_flag = (unsigned)p->output_flag_present;
  v.slice_parsing_fields.bits.dependent_slice_segments_enabled_flag = (unsigned)p->dependent_slices;
  v.slice_parsing_fields.bits.pps_slice_chroma_qp_offsets_present_flag = (unsigned)p->slice_chroma_qp_present;
  v.slice_parsing_fields.bits.sample_adaptive_offset_enabled_flag = (unsigned)s->sao;
  v.slice_parsing_fields.bits.deblocking_filter_override_enabled_flag = (unsigned)p->deblocking_override;
  v.slice_parsing_fields.bits.pps_disable_deblocking_filter_flag = (unsigned)p->deblocking_disabled;
  v.slice_parsing_fields.bits.slice_segment_header_extension_present_flag = (unsigned)p->slice_ext;
  v.slice_parsing_fields.bits.RapPicFlag = (unsigned)pic->irap;
  v.slice_parsing_fields.bits.IdrPicFlag = (unsigned)pic->idr;
  v.slice_parsing_fields.bits.IntraPicFlag = (unsigned)pic->irap;
  v.log2_max_pic_order_cnt_lsb_minus4 = (uint8_t)(s->log2_max_poc_lsb - 4);
  v.num_short_term_ref_pic_sets = (uint8_t)s->nrps;
  v.num_long_term_ref_pic_sps = (uint8_t)s->nlt;
  v.num_ref_idx_l0_default_active_minus1 = (uint8_t)(p->l0_default - 1);
  v.num_ref_idx_l1_default_active_minus1 = (uint8_t)(p->l1_default - 1);
  v.pps_beta_offset_div2 = (int8_t)p->beta_div2;
  v.pps_tc_offset_div2 = (int8_t)p->tc_div2;
  v.num_extra_slice_header_bits = (uint8_t)p->extra_slice_bits;

  v.st_rps_bits = (uint32_t)pic->slices[0].st_rps_bits;
  VA(vaBeginPicture(dpy, ctx, surf[pic->surface]));
  render(VAPictureParameterBufferType, &v, sizeof v);
  if (pic->scaling) {
    VAIQMatrixBufferHEVC q;                 /* (raster order, as ours) */
    memset(&q, 0, sizeof q);
    memcpy(q.ScalingList4x4, pic->scaling->l4, sizeof q.ScalingList4x4);
    memcpy(q.ScalingList8x8, pic->scaling->l8, sizeof q.ScalingList8x8);
    memcpy(q.ScalingList16x16, pic->scaling->l16, sizeof q.ScalingList16x16);
    memcpy(q.ScalingList32x32, pic->scaling->l32, sizeof q.ScalingList32x32);
    memcpy(q.ScalingListDC16x16, pic->scaling->dc16, sizeof q.ScalingListDC16x16);
    memcpy(q.ScalingListDC32x32, pic->scaling->dc32, sizeof q.ScalingListDC32x32);
    render(VAIQMatrixBufferType, &q, sizeof q);
  }
  for (k = 0; k < pic->nslices; k++) {
    const struct hevc_slice * h = &pic->slices[k];
    VASliceParameterBufferHEVC sp;
    int l;
    size_t raw = h->data, z = 0, e;
    memset(&sp, 0, sizeof sp);
    sp.slice_data_size = (uint32_t)h->nal_len;
    sp.slice_data_flag = VA_SLICE_DATA_FLAG_ALL;
    /* (its offset is counted without the emulation prevention bytes) */
    for (e = 2; e < raw; e++) if (au[h->nal + e] == 3 && au[h->nal + e - 1] == 0 && au[h->nal + e - 2] == 0) z++;
    sp.slice_data_byte_offset = (uint32_t)(raw - z);
    sp.slice_data_num_emu_prevn_bytes = (uint16_t)z;
    sp.slice_segment_address = (uint32_t)h->address;
    memset(sp.RefPicList, 0xFF, sizeof sp.RefPicList);
    for (l = 0; l < 2; l++) for (i = 0; i < h->nref[l] && i < 15; i++) sp.RefPicList[l][i] = h->ref[l][i];
    sp.LongSliceFlags.fields.LastSliceOfPic = k == pic->nslices - 1;
    sp.LongSliceFlags.fields.dependent_slice_segment_flag = (unsigned)h->dependent;
    sp.LongSliceFlags.fields.slice_type = (unsigned)h->type;
    sp.LongSliceFlags.fields.slice_sao_luma_flag = (unsigned)h->sao_luma;
    sp.LongSliceFlags.fields.slice_sao_chroma_flag = (unsigned)h->sao_chroma;
    sp.LongSliceFlags.fields.mvd_l1_zero_flag = (unsigned)h->mvd_l1_zero;
    sp.LongSliceFlags.fields.cabac_init_flag = (unsigned)h->cabac_init;
    sp.LongSliceFlags.fields.slice_temporal_mvp_enabled_flag = (unsigned)h->temporal_mvp;
    sp.LongSliceFlags.fields.slice_deblocking_filter_disabled_flag = (unsigned)h->deblocking_disabled;
    sp.LongSliceFlags.fields.collocated_from_l0_flag = (unsigned)h->collocated_l0;
    sp.LongSliceFlags.fields.slice_loop_filter_across_slices_enabled_flag = (unsigned)h->loop_filter_across;
    sp.collocated_ref_idx = h->type == HEVC_I || !h->temporal_mvp ? 0xFF : (uint8_t)h->collocated_ref;
    sp.num_ref_idx_l0_active_minus1 = (uint8_t)(h->nref[0] ? h->nref[0] - 1 : 0);
    sp.num_ref_idx_l1_active_minus1 = (uint8_t)(h->nref[1] ? h->nref[1] - 1 : 0);
    sp.slice_qp_delta = (int8_t)(h->qp - p->init_qp);
    sp.slice_cb_qp_offset = (int8_t)h->cb_qp_offset;
    sp.slice_cr_qp_offset = (int8_t)h->cr_qp_offset;
    sp.slice_beta_offset_div2 = (int8_t)h->beta_div2;
    sp.slice_tc_offset_div2 = (int8_t)h->tc_div2;
    sp.five_minus_max_num_merge_cand = (uint8_t)(h->type == HEVC_I ? 0 : 5 - h->merge_cand);
    if ((p->weighted_pred && h->type == HEVC_P) || (p->weighted_bipred && h->type == HEVC_B)) {
      const struct hevc_weights * w = &h->w;
      sp.luma_log2_weight_denom = (uint8_t)w->luma_denom;
      sp.delta_chroma_log2_weight_denom = (int8_t)(w->chroma_denom - w->luma_denom);
#define W(L, l) for (i = 0; i < h->nref[l] && i < 15; i++) { \
        sp.delta_luma_weight_##L[i] = (int8_t)(w->luma[l][i] - (1 << w->luma_denom)); sp.luma_offset_##L[i] = (int8_t)w->luma_off[l][i]; \
        for (j = 0; j < 2; j++) { sp.delta_chroma_weight_##L[i][j] = (int8_t)(w->chroma[l][i][j] - (1 << w->chroma_denom)); sp.ChromaOffset##L[i][j] = (int8_t)w->chroma_off[l][i][j]; } }
#define ChromaOffsetl0 ChromaOffsetL0
#define ChromaOffsetl1 ChromaOffsetL1
      W(l0, 0)
      W(l1, 1)
    }
    render(VASliceParameterBufferType, &sp, sizeof sp);
    render(VASliceDataBufferType, (void *)(au + h->nal), h->nal_len);
  }
  end_picture();
}

static void unit(const uint8_t * au, size_t n)
{
  static long long pts;
  struct hevc_picture pic;
  int r = hevc_parse_au(&P, au, n, pts++, &pic);
  if (r < 0) { if (refused++ < 3) fprintf(stderr, "refused: %s\n", P.error); return; }
  if (r > 0) {
    /* (the pictures of the size before, before their surfaces go) */
    if (cw && (cw != pic.sps->width || ch != pic.sps->height || cdepth != pic.sps->bit_depth)) take_out();
    surfaces(pic.sps);
    decode(au, &pic);
  }
  take_out();
}

int main(int argc, char ** argv)
{
  const char * dev = "/dev/dri/renderD128";
  FILE * f;
  uint8_t * b;
  size_t n, i, start = 0, last = 0;
  int maj, min, seen = 0, fd;
  if (argc > 2 && !strcmp(argv[1], "-d")) { dev = argv[2]; argv += 2; argc -= 2; }
  if (argc < 2 || !(f = fopen(argv[1], "rb"))) return 2;
  fseek(f, 0, SEEK_END); n = (size_t)ftell(f); rewind(f);
  b = malloc(n + 8);
  if (fread(b, 1, n, f) != n) return 2;
  fd = open(dev, O_RDWR);
  dpy = vaGetDisplayDRM(fd);
  VA(vaInitialize(dpy, &maj, &min));
  hevc_parser_init(&P);
  /* the access units: a new one at a picture's first slice, or at the
     sets, delimiters and prefix SEI before it (7.4.2.4.4) */
  for (i = 0; i + 5 < n; i++) if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1) {
    int type = b[i + 3] >> 1 & 63, layer = (b[i + 3] & 1) << 5 | b[i + 4] >> 3;
    if (layer == 0 && seen && ((type <= 31 && b[i + 5] & 0x80) || (type >= 32 && type <= 35) || type == 39)) { unit(b + start, i - start); start = i; seen = 0; }
    if (layer == 0 && type <= 31) seen = 1;
    last = i; i += 2;
  }
  (void)last;
  unit(b + start, n - start);
  hevc_flush(&P);
  take_out();
  fprintf(stderr, "pictures %d refused %d dropped %lld\n", pictures, refused, P.dropped);
  return 0;
}
