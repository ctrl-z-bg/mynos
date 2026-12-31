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
 * intel_avc.c: see intel_avc.h. The commands and their order after
 * intel-vaapi-driver's gen7_mfd.c and gen8_mfd.c (MIT; Gen9 takes Gen8's),
 * the fields' names after the Ivy Bridge manual's Vol. 2 part 3 (MFX).
 */

#if !defined MEDIA_PATENTED || MEDIA_PATENTED

#include <stdio.h>
#include <string.h>
#if defined(__SSE2__)
#include <emmintrin.h>
#endif
#include "intel_avc.h"

#define MFX(op, opa, opb)       (3u << 29 | 2u << 27 | (unsigned)(op) << 24 | (unsigned)(opa) << 21 | (unsigned)(opb) << 16)
#define MFX_PIPE_MODE_SELECT          MFX(0, 0, 0)
#define MFX_SURFACE_STATE             MFX(0, 0, 1)
#define MFX_PIPE_BUF_ADDR_STATE       MFX(0, 0, 2)
#define MFX_IND_OBJ_BASE_ADDR_STATE   MFX(0, 0, 3)
#define MFX_BSP_BUF_BASE_ADDR_STATE   MFX(0, 0, 4)
#define MFX_QM_STATE                  MFX(0, 0, 7)
#define MFX_AVC_IMG_STATE             MFX(1, 0, 0)
#define MFX_AVC_DIRECTMODE_STATE      MFX(1, 0, 2)
#define MFX_AVC_SLICE_STATE           MFX(1, 0, 3)
#define MFX_AVC_REF_IDX_STATE         MFX(1, 0, 4)
#define MFX_AVC_WEIGHTOFFSET_STATE    MFX(1, 0, 5)
#define MFD_AVC_PICID_STATE           MFX(1, 1, 5)
#define MFD_AVC_BSD_OBJECT            MFX(1, 1, 8)
#define MI_FLUSH_DW_INVALIDATE_BSD    (0x26u << 23 | 1u << 7)
#define MI_BATCH_BUFFER_END           (0x0Au << 23)

#define SLICE_DWORDS 400                   /* (a slice's commands at most: 302) */

static int fail(struct avc_dec * d, const char * e) { snprintf(d->error, sizeof d->error, "%s", e); return -2; }

static void out(struct avc_dec * d, uint32_t v) { d->b[d->nb++] = v; }
static void zeros(struct avc_dec * d, int n) { while (n-- > 0) out(d, 0); }
static void op(struct avc_dec * d, uint32_t cmd, int dwords) { out(d, cmd | (uint32_t)(dwords - 2)); }
static void data(struct avc_dec * d, const void * p, size_t bytes) { memcpy(d->b + d->nb, p, bytes); d->nb += bytes / 4; }
/* an address: Gen7's 32 bits, Gen9's 64 */
static void addr(struct avc_dec * d, uint64_t a) { out(d, (uint32_t)a); if (d->gen >= 9) out(d, (uint32_t)(a >> 32)); }
/* and, on Gen9, its cache policy */
static void addr_mocs(struct avc_dec * d, uint64_t a) { addr(d, a); if (d->gen >= 9) out(d, d->mocs); }

/* ---- memory ---- */

static void let_go(struct avc_dec * d, struct avc_mem * m) { if (m->cpu) d->release(d->cookie, m); memset(m, 0, sizeof *m); }

void avc_forget(struct avc_dec * d)
{
  int i;
  for (i = 0; i < AVC_SURFACES; i++) d->s[i].id = 0;
  memset(d->store, 0, sizeof d->store);
  h264_parser_reset(&d->p);
}

void avc_free(struct avc_dec * d)
{
  int i;
  for (i = 0; i < AVC_SURFACES; i++) { let_go(d, &d->s[i].px); let_go(d, &d->s[i].mv); d->s[i].id = 0; }
  let_go(d, &d->rows);
  let_go(d, &d->batch);
  let_go(d, &d->bits);
  memset(d->store, 0, sizeof d->store);
  d->w = d->h = d->nsurf = 0;
}

static size_t page(size_t n) { return (n + 4095) & ~(size_t)4095; }

/* the memory for coded pictures of the SPS's size: its references and one
   more, each picture's when it is first used */
static int sized(struct avc_dec * d, const struct h264_sps * s)
{
  size_t mbs = (size_t)s->width_mbs;
  int refs = s->max_num_ref_frames < 1 ? 1 : s->max_num_ref_frames;
  if (d->max_w && (s->width > d->max_w || s->height > d->max_h)) return fail(d, "a picture too large");
  if (refs > H264_MAX_REFS) return fail(d, "more than 16 reference frames");
  if (d->w == s->width && d->h == s->height) { if (d->nsurf < refs + 1) d->nsurf = refs + 1; return 0; }
  avc_free(d);
  if (d->alloc(d->cookie, 4 * page(mbs * 256), "the row stores", &d->rows) < 0 ||
      d->alloc(d->cookie, AVC_BATCH, "the commands", &d->batch) < 0 ||
      d->alloc(d->cookie, page((size_t)s->width * (size_t)s->height * 2 + (1u << 20)), "the slices", &d->bits) < 0) {
    avc_free(d);
    return fail(d, "no memory for the stream's buffers");
  }
  d->w = s->width;
  d->h = s->height;
  d->pitch = ((unsigned)d->w + 127) & ~127u;
  d->chroma_row = ((unsigned)d->h + 31) & ~31u;
  d->nsurf = refs + 1;
  return 0;
}

static int free_surface(struct avc_dec * d)
{
  int k;
  for (k = 0; k < d->nsurf; k++) {
    struct avc_surface * s = &d->s[k];
    if (s->id) continue;
    if (!s->px.cpu && d->alloc(d->cookie, page((size_t)d->pitch * (d->chroma_row + (((unsigned)d->h / 2 + 31) & ~31u))),
                               "a picture", &s->px) < 0) return -1;
    if (!s->mv.cpu && d->alloc(d->cookie, page((size_t)(d->w / 16) * (size_t)(d->h / 16 + 1) * 64), "its motion vectors", &s->mv) < 0)
      return -1;
    return k;
  }
  return -1;
}

static int surface_of(const struct avc_dec * d, uint64_t id)
{
  int k;
  for (k = 0; k < AVC_SURFACES; k++) if (id && d->s[k].id == id) return k;
  return -1;
}

/* the picture's references in the engine's 16 frame stores: place[i] for
   refs[i] (-1: none of them has a picture) */
static void stores(struct avc_dec * d, const struct h264_picture * pic, int place[H264_MAX_REFS], int ref_at[16])
{
  int i, k, stand_in = -1;
  unsigned long long now = ++d->age;
  uint64_t newest = 0;
  for (i = 0; i < 16; i++) ref_at[i] = -1;
  for (i = 0; i < pic->nrefs; i++) {              /* (a frame lost, or that never was: the newest there is) */
    int s = surface_of(d, pic->refs[i].id);
    if (s >= 0 && pic->refs[i].id >= newest) { newest = pic->refs[i].id; stand_in = s; }
  }
  for (i = 0; i < pic->nrefs; i++) {
    place[i] = -1;
    if (stand_in < 0) continue;
    for (k = 0; k < 16; k++) if (d->store[k].id == pic->refs[i].id) { place[i] = k; d->store[k].last = now; break; }
  }
  for (i = 0; i < pic->nrefs; i++) {
    int best = -1, s = surface_of(d, pic->refs[i].id);
    if (stand_in < 0) continue;
    if (place[i] < 0) {
      for (k = 0; k < 16; k++) if (d->store[k].last != now && (best < 0 || d->store[k].last < d->store[best].last)) best = k;
      place[i] = best;
      d->store[best].id = pic->refs[i].id;
      d->store[best].last = now;
    }
    d->store[place[i]].surf = s >= 0 ? s : stand_in;
    ref_at[place[i]] = i;
  }
}

/* ---- a picture's commands ---- */

static void picture(struct avc_dec * d, const struct h264_picture * pic, int cur, int deblock, const int ref_at[16])
{
  const struct h264_sps * s = pic->sps;
  const struct h264_pps * q = pic->pps;
  uint64_t t = d->s[cur].px.gpu, r = d->rows.gpu;
  size_t one = d->rows.size / 4;
  int i, g9 = d->gen >= 9;
  out(d, MI_FLUSH_DW_INVALIDATE_BSD | (g9 ? 2 : 1));
  zeros(d, 3);                                    /* (Gen7's flush: 3 dwords, and a no-op) */
  op(d, MFX_PIPE_MODE_SELECT, 5);
  out(d, 1u << 17 | (deblock ? 1u << 9 : 1u << 8) | 2);   /* (long format, VLD, H.264; the output after the filter, or before) */
  zeros(d, 3);
  op(d, MFX_SURFACE_STATE, 6);
  out(d, 0);
  out(d, (uint32_t)(d->h - 1) << 18 | (uint32_t)(d->w - 1) << 4);
  out(d, 4u << 28 | 1u << 27 | (d->pitch - 1) << 3 | 3);  /* (4:2:0, its chroma interleaved, Y-major tiles) */
  out(d, d->chroma_row);
  out(d, 0);
  op(d, MFX_PIPE_BUF_ADDR_STATE, g9 ? 61 : 24);
  addr_mocs(d, deblock ? 0 : t);
  addr_mocs(d, deblock ? t : 0);
  zeros(d, g9 ? 6 : 2);
  addr_mocs(d, r);                                /* (the intra row store, the deblocking filter's) */
  addr_mocs(d, r + one);
  for (i = 0; i < 16; i++) addr(d, ref_at[i] < 0 ? 0 : d->s[d->store[i].surf].px.gpu);
  if (g9) { out(d, d->mocs); zeros(d, 9); } else out(d, 0);
  op(d, MFX_BSP_BUF_BASE_ADDR_STATE, g9 ? 10 : 4);
  addr_mocs(d, r + 2 * one);                      /* (the BSD's and MPC's, the MPR's) */
  addr_mocs(d, r + 3 * one);
  addr_mocs(d, 0);
  for (i = 0; i < (q->transform_8x8_mode ? 4 : 2); i++) {
    op(d, MFX_QM_STATE, 18);
    out(d, (uint32_t)i);
    if (i < 2) { data(d, pic->sl4[i * 3], 48); zeros(d, 4); } else data(d, pic->sl8[i - 2], 64);
  }
  if (g9) {
    uint16_t ids[16];
    for (i = 0; i < 16; i++) ids[i] = ref_at[i] < 0 ? 0 : (uint16_t)(i + 1);
    op(d, MFD_AVC_PICID_STATE, 10);
    out(d, 0);
    data(d, ids, sizeof ids);
  }
  op(d, MFX_AVC_IMG_STATE, g9 ? 17 : 16);
  out(d, (uint32_t)(s->width_mbs * s->height_map_units - 1));
  out(d, (uint32_t)(s->height_map_units - 1) << 16 | (uint32_t)(s->width_mbs - 1));
  out(d, ((uint32_t)q->second_chroma_qp_index_offset & 0x1F) << 24 | ((uint32_t)q->chroma_qp_index_offset & 0x1F) << 16 |
         (uint32_t)q->weighted_pred << 12 | (uint32_t)q->weighted_bipred_idc << 10);
  out(d, (uint32_t)s->chroma_format_idc << 10 | (uint32_t)q->entropy_coding_mode << 7 | (uint32_t)!pic->reference << 6 |
         (uint32_t)q->constrained_intra_pred << 5 | (uint32_t)s->direct_8x8_inference << 4 | (uint32_t)q->transform_8x8_mode << 3 | 1u << 2);
  zeros(d, g9 ? 12 : 11);
  op(d, MFX_IND_OBJ_BASE_ADDR_STATE, g9 ? 26 : 11);
  addr_mocs(d, d->bits.gpu);
  if (g9) zeros(d, 22); else { out(d, 0x80000000u); zeros(d, 8); }
}

static void slice_state(struct avc_dec * d, int type, uint32_t refs, uint32_t how, int first, int next, int last)
{
  int w = d->w / 16;
  op(d, MFX_AVC_SLICE_STATE, 11);
  out(d, (uint32_t)type);
  out(d, refs);
  out(d, how);
  out(d, (uint32_t)(first / w) << 24 | (uint32_t)(first % w) << 16 | (uint32_t)first);
  out(d, (uint32_t)(next / w) << 16 | (uint32_t)(next % w));
  out(d, (uint32_t)last << 19);
  zeros(d, 4);
}

static void slice(struct avc_dec * d, const struct h264_picture * pic, const struct h264_slice_data * sl, int cur,
                  const int place[H264_MAX_REFS], const int ref_at[16], size_t at, size_t len, int next)
{
  int i, l, type = sl->h.slice_type % 5, bits = sl->data_bits, any = 0, g9 = d->gen >= 9, last = next < 0;
  int n0 = sl->n[0], n1 = sl->n[1], w = d->w / 16;
  type = type == 3 ? 0 : type == 4 ? 2 : type;    /* (SP as P, SI as I) */
  for (i = 0; i < 16; i++) if (ref_at[i] >= 0) any = 1;
  if (!any) n0 = n1 = 0;                          /* (a surface not there: never named) */
  op(d, MFX_AVC_DIRECTMODE_STATE, g9 ? 71 : 69);
  for (i = 0; i < 16; i++) {
    uint64_t a = ref_at[i] < 0 ? 0 : d->s[d->store[i].surf].mv.gpu;
    addr(d, a);
    if (!g9) addr(d, a);                          /* (Gen7: the bottom field's too) */
  }
  if (g9) out(d, d->mocs);
  addr(d, d->s[cur].mv.gpu);
  if (g9) out(d, d->mocs); else addr(d, d->s[cur].mv.gpu);
  for (i = 0; i < 16; i++) {
    out(d, ref_at[i] < 0 ? 0 : (uint32_t)pic->refs[ref_at[i]].poc_top);
    out(d, ref_at[i] < 0 ? 0 : (uint32_t)pic->refs[ref_at[i]].poc_bottom);
  }
  out(d, (uint32_t)pic->poc_top);
  out(d, (uint32_t)pic->poc_bottom);
  for (l = 0; l < 2; l++) {
    unsigned char e[32];
    if (l ? type != 1 : type == 2) continue;
    memset(e, 0xFF, sizeof e);
    for (i = 0; i < (l ? n1 : n0); i++) {
      int r = sl->list[l][i];
      if (r < 0 || place[r] < 0) r = 0;           /* (a frame lost: some picture, not none) */
      e[i] = (unsigned char)(pic->refs[r].long_term << 6 | 1 << 5 | place[r] << 1);
    }
    op(d, MFX_AVC_REF_IDX_STATE, 10);
    out(d, (uint32_t)l);
    data(d, e, sizeof e);
  }
  for (l = 0; l < 2; l++) {
    if (!(type == 0 && pic->pps->weighted_pred && l == 0) && !(type == 1 && pic->pps->weighted_bipred_idc == 1)) continue;
    op(d, MFX_AVC_WEIGHTOFFSET_STATE, 98);
    out(d, (uint32_t)l);
    data(d, sl->w[l], sizeof sl->w[l]);
  }
  slice_state(d, type, (uint32_t)n1 << 24 | (uint32_t)n0 << 16 | (uint32_t)sl->chroma_log2_denom << 8 | (uint32_t)sl->luma_log2_denom,
              (uint32_t)sl->h.direct_spatial_mv_pred << 29 | (uint32_t)sl->h.disable_deblocking_filter_idc << 27 |
              (uint32_t)sl->h.cabac_init_idc << 24 | (uint32_t)sl->qp << 16 |
              ((uint32_t)sl->h.slice_beta_offset_div2 & 0xF) << 8 | ((uint32_t)sl->h.slice_alpha_c0_offset_div2 & 0xF),
              sl->h.first_mb, last ? w * (d->h / 16) : next, last);
  if (pic->pps->entropy_coding_mode) bits = (bits + 7) & ~7;
  op(d, MFD_AVC_BSD_OBJECT, 6);
  out(d, (uint32_t)len);
  out(d, (uint32_t)at);
  out(d, 0);
  out(d, (uint32_t)(bits >> 3) << 16 | 1u << 7 | (uint32_t)last << 3 | ((uint32_t)bits & 7));
  out(d, 0);
}

/* ---- an access unit ---- */

int avc_decode(struct avc_dec * d, const uint8_t * au, size_t n, struct h264_picture * pic)
{
  static struct h264_slice_data sl[2];            /* (a slice, and the one after: the next one's first macroblock) */
  int place[H264_MAX_REFS], ref_at[16], cur, k, r, have = 0, deblock = 0, prev = -1, i;
  size_t at, st, len, bits = 0, where[2] = { 0, 0 }, size[2] = { 0, 0 };
  struct h264_ref refs[H264_MAX_REFS];
  r = h264_parse_au(&d->p, au, n, pic);
  if (r < 0) return fail(d, d->p.error);
  if (r == 0) return -1;
  if (pic->sps->chroma_format_idc != 1 || pic->sps->bit_depth_luma != 8 || pic->sps->bit_depth_chroma != 8)
    return fail(d, "not 8-bit 4:2:0");
  if ((r = sized(d, pic->sps)) < 0) return r;
  if ((cur = free_surface(d)) < 0) return fail(d, "no memory for a picture");
  stores(d, pic, place, ref_at);
  /* does any slice ask for the deblocking filter? (which of the two
     outputs is written is the picture's) */
  for (at = 0; h264_next_nal(au, n, &at, &st, &len);) {
    int type = len ? au[st] & 31 : 0;
    if (type != 1 && type != 5) continue;
    if (h264_slice_lists(&d->p, pic, au + st, len, &sl[0]) < 0) return fail(d, d->p.error);
    if (sl[0].h.redundant_pic_cnt) continue;
    if (sl[0].h.disable_deblocking_filter_idc != 1) deblock = 1;
    if (sl[0].h.first_mb <= prev) return fail(d, "slices in an arbitrary order");
    if (sl[0].h.first_mb >= pic->sps->width_mbs * pic->sps->height_map_units || sl[0].qp < 0 || sl[0].qp > 51 ||
        sl[0].h.disable_deblocking_filter_idc > 2 || sl[0].h.cabac_init_idc > 2 || sl[0].data_bits / 8 >= (int)len)
      return fail(d, "a slice header out of range");
    prev = sl[0].h.first_mb;
  }
  if (prev < 0) return fail(d, "no primary slice");
  d->b = (uint32_t *)(void *)d->batch.cpu;
  d->nb = 0;
  picture(d, pic, cur, deblock, ref_at);
  for (at = 0, k = 0; h264_next_nal(au, n, &at, &st, &len);) {
    int type = len ? au[st] & 31 : 0;
    if (type != 1 && type != 5) continue;
    (void)h264_slice_lists(&d->p, pic, au + st, len, &sl[k]);
    if (sl[k].h.redundant_pic_cnt) continue;
    if (bits + len + 64 > d->bits.size) return fail(d, "an access unit too large");
    if ((d->nb + 2 * SLICE_DWORDS) * 4 > AVC_BATCH) return fail(d, "too many slices");
    memcpy(d->bits.cpu + bits, au + st, len);
    where[k] = bits;
    size[k] = len;
    bits = (bits + len + 15) & ~(size_t)15;
    if (have) slice(d, pic, &sl[!k], cur, place, ref_at, where[!k], size[!k], sl[k].h.first_mb);
    else if (sl[k].h.first_mb) {                  /* (the picture's beginning lost: an empty slice up to it) */
      slice_state(d, 0, 0, 0, 0, sl[k].h.first_mb, 0);
      op(d, MFD_AVC_BSD_OBJECT, 6);
      zeros(d, 5);
    }
    have = 1;
    k = !k;
  }
  slice(d, pic, &sl[!k], cur, place, ref_at, where[!k], size[!k], -1);
  memset(d->bits.cpu + bits, 0, 64);
  out(d, d->gen >= 9 ? 0x26u << 23 | 2 : 0x26u << 23 | 1);
  zeros(d, 3);
  out(d, MI_BATCH_BUFFER_END);
  if (d->nb & 1) out(d, 0);
  if (d->run(d->cookie, &d->batch, d->nb * 4, &d->bits, bits + 64) < 0) return fail(d, "the media engine did not finish a picture");
  d->s[cur].id = pic->id;
  /* the surfaces no later picture refers to, free (this one too, once
     its picture is taken: the next call uses it at the earliest) */
  r = h264_references(&d->p, refs);
  for (k = 0; k < AVC_SURFACES; k++) {
    for (i = 0; i < r; i++) if (refs[i].id == d->s[k].id) break;
    if (i == r) d->s[k].id = 0;
  }
  return cur;
}

/* ---- out of the tiles ---- */

/* A Y-major tile: 128 bytes by 32 rows, its bytes in columns of 16.
   swizzled: the memory controller's channels interleaved by the GT (bit 6
   of an address exclusive-or'ed with bit 9) */
static void plane_out(const unsigned char * tiles, unsigned int tpitch, int x, int y, int w, int h, unsigned char * to, unsigned int pitch,
                      int swizzled)
{
  int row;
  for (row = 0; row < h; row++) {
    unsigned int ty = (unsigned)(y + row), col = (unsigned)x & ~15u, skip = (unsigned)x & 15;
    const unsigned char * band = tiles + (size_t)(ty / 32) * tpitch * 32 + (ty % 32) * 16;
    unsigned char * o = to + (size_t)row * pitch;
    int left = w;
    while (left > 0) {
      size_t off = (size_t)(col / 128) * 4096 + (size_t)(col % 128 / 16) * 512;
      const unsigned char * f = band + off;
      int n = 16 - (int)skip;
      if (swizzled && ((f - tiles) >> 9 & 1)) f = tiles + ((size_t)(f - tiles) ^ 64);
      if (n > left) n = left;
#if defined(__SSE2__)
      if (n == 16) _mm_storeu_si128((__m128i *)(void *)o, _mm_load_si128((const __m128i *)(const void *)f));
      else
#endif
      memcpy(o, f + skip, (size_t)n);
      o += n;
      left -= n;
      col += 16;
      skip = 0;
    }
  }
}

void avc_copy_out(const struct avc_dec * d, int k, int x, int y, int w, int h, unsigned char * luma, unsigned char * chroma,
                  unsigned int pitch, int swizzled)
{
  const unsigned char * t = d->s[k].px.cpu;
  plane_out(t, d->pitch, x, y, w, h, luma, pitch, swizzled);
  plane_out(t + (size_t)d->chroma_row * d->pitch, d->pitch, x, y / 2, w, h / 2, chroma, pitch, swizzled);
}

#endif
