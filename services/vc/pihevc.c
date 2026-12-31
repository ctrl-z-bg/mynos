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
 * pihevc.h's. The commands follow the Linux driver's
 * (drivers/media/platform/raspberrypi/hevc_dec/hevc_d_h265.c, Copyright
 * (C) 2020 Raspberry Pi Ltd, GPL-2.0-or-later): the block has no other
 * documentation.
 */

#include <string.h>
#include "pihevc.h"
#ifdef __aarch64__
#include <arm_neon.h>
#endif

/* phase 1's registers, as the command list names them */
#define SPS0        0
#define SPS1        4
#define PPS         8
#define SLICE       12
#define TILESTART   16
#define TILEEND     20
#define SLICESTART  24
#define MODE        28
#define QP          48
#define CONTROL     52
#define STATUS      56
#define BFBASE      64
#define BFNUM       68
#define BFCONTROL   72
#define SLICECMDS   96
#define BEGINTILEEND 100
#define TRANSFER    104
#define PROBS       0x1000
#define SCALING     0x2000
#define MESSAGES    0x4000

#define PROB_BACKUP ((20 << 12) + (20 << 6))
#define PROB_RELOAD ((20 << 12) + 20)
#define PAUSE_WPP   1
#define PAUSE_TILE  0xffff

/* a picture's state while its list is made */
struct st {
  struct pihevc_job * j;
  const struct hevc_picture * pic;
  const struct hevc_sps * s;
  const struct hevc_pps * p;
  const struct hevc_slice * h;
  int cw, ch, col[24], row[24];             /* the picture in CTBs, its tiles' bounds */
  uint32_t slicestart;
  int start_x, start_y, prev_x, prev_y, first;   /* the slice's first CTB, the one before it */
  /* the entry point written last */
  int ex, ey, etx, ety, eqp;
  uint32_t eslice;
};

static void w(struct st * t, uint32_t addr, uint32_t data)
{
  struct pihevc_job * j = t->j;
  if (j->n >= j->cap) { j->overflow = 1; return; }
  j->cmd[j->n].addr = addr;
  j->cmd[j->n++].data = data;
}

static int tile_of(int ctb, const int * bd) { int i; for (i = 1; ctb >= bd[i]; i++) ; return i - 1; }

/* the CABAC contexts' first values (H.265 tables 9-4 to 9-42), in the
   block's order, by initType */
static const uint8_t prob_init[3][156] = {
  { 153, 200, 139, 141, 157, 154, 154, 154, 154, 154, 184, 154, 154, 154, 184, 63, 154, 154, 154, 154, 154, 154, 154, 154, 154, 154,
    154, 154, 154, 153, 138, 138, 111, 141, 94, 138, 182, 154, 154, 154, 140, 92, 137, 138, 140, 152, 138, 139, 153, 74, 149, 92,
    139, 107, 122, 152, 140, 179, 166, 182, 140, 227, 122, 197, 110, 110, 124, 125, 140, 153, 125, 127, 140, 109, 111, 143, 127, 111,
    79, 108, 123, 63, 110, 110, 124, 125, 140, 153, 125, 127, 140, 109, 111, 143, 127, 111, 79, 108, 123, 63, 91, 171, 134, 141,
    138, 153, 136, 167, 152, 152, 139, 139, 111, 111, 125, 110, 110, 94, 124, 108, 124, 107, 125, 141, 179, 153, 125, 107, 125, 141,
    179, 153, 125, 107, 125, 141, 179, 153, 125, 140, 139, 182, 182, 152, 136, 152, 136, 153, 136, 139, 111, 136, 139, 111, 0, 0 },
  { 153, 185, 107, 139, 126, 197, 185, 201, 154, 149, 154, 139, 154, 154, 154, 152, 110, 122, 95, 79, 63, 31, 31, 153, 153, 168,
    140, 198, 79, 124, 138, 94, 153, 111, 149, 107, 167, 154, 154, 154, 154, 196, 196, 167, 154, 152, 167, 182, 182, 134, 149, 136,
    153, 121, 136, 137, 169, 194, 166, 167, 154, 167, 137, 182, 125, 110, 94, 110, 95, 79, 125, 111, 110, 78, 110, 111, 111, 95,
    94, 108, 123, 108, 125, 110, 94, 110, 95, 79, 125, 111, 110, 78, 110, 111, 111, 95, 94, 108, 123, 108, 121, 140, 61, 154,
    107, 167, 91, 122, 107, 167, 139, 139, 155, 154, 139, 153, 139, 123, 123, 63, 153, 166, 183, 140, 136, 153, 154, 166, 183, 140,
    136, 153, 154, 166, 183, 140, 136, 153, 154, 170, 153, 123, 123, 107, 121, 107, 121, 167, 151, 183, 140, 151, 183, 140, 0, 0 },
  { 153, 160, 107, 139, 126, 197, 185, 201, 154, 134, 154, 139, 154, 154, 183, 152, 154, 137, 95, 79, 63, 31, 31, 153, 153, 168,
    169, 198, 79, 224, 167, 122, 153, 111, 149, 92, 167, 154, 154, 154, 154, 196, 167, 167, 154, 152, 167, 182, 182, 134, 149, 136,
    153, 121, 136, 122, 169, 208, 166, 167, 154, 152, 167, 182, 125, 110, 124, 110, 95, 94, 125, 111, 111, 79, 125, 126, 111, 111,
    79, 108, 123, 93, 125, 110, 124, 110, 95, 94, 125, 111, 111, 79, 125, 126, 111, 111, 79, 108, 123, 93, 121, 140, 61, 154,
    107, 167, 91, 107, 107, 167, 139, 139, 170, 154, 139, 153, 139, 123, 123, 63, 124, 166, 183, 140, 136, 153, 154, 166, 183, 140,
    136, 153, 154, 166, 183, 140, 136, 153, 154, 170, 153, 138, 138, 122, 121, 122, 121, 167, 151, 183, 140, 151, 183, 140, 0, 0 }
};

static void probabilities(struct st * t)
{
  const struct hevc_slice * h = t->h;
  int type = h->cabac_init && h->type != HEVC_I ? h->type + 1 : 2 - h->type, i;
  int q = h->qp < 0 ? 0 : h->qp > 51 ? 51 : h->qp;
  uint8_t d[156];
  for (i = 0; i < 154; i++) {
    int v = prob_init[type][i], m = (v >> 4) * 5 - 45, n = ((v & 15) << 3) - 16, pre = 2 * (((m * q) >> 4) + n) - 127;
    pre ^= pre >> 31;
    if (pre > 124) pre = 124 + (pre & 1);
    d[i] = (uint8_t)pre;
  }
  d[154] = d[155] = 0;
  for (i = 0; i < 156; i += 4) w(t, PROBS + (uint32_t)i, d[i] | (uint32_t)d[i + 1] << 8 | (uint32_t)d[i + 2] << 16 | (uint32_t)d[i + 3] << 24);
  /* (kept at once: several tiles and wavefronts start again from it) */
  w(t, TRANSFER, PROB_BACKUP);
}

static void scaling_factors(struct st * t)
{
  const struct hevc_scaling * l = t->pic->scaling;
  static uint8_t f[4064];                   /* (one picture at a time) */
  uint8_t * d = f;
  int m, x, y, i;
  for (m = 0; m < 6; m++, d += 16) memcpy(d, l->l4[m], 16);
  for (m = 0; m < 6; m++, d += 64) memcpy(d, l->l8[m], 64);
  for (m = 0; m < 6; m++, d += 256) {
    for (y = 0; y < 16; y++) for (x = 0; x < 16; x++) d[y * 16 + x] = l->l16[m][(y >> 1) * 8 + (x >> 1)];
    d[0] = l->dc16[m];
  }
  for (m = 0; m < 2; m++, d += 1024) {
    for (y = 0; y < 32; y++) for (x = 0; x < 32; x++) d[y * 32 + x] = l->l32[m][(y >> 2) * 8 + (x >> 2)];
    d[0] = l->dc32[m];
  }
  for (i = 0; i < 4064; i += 4) w(t, SCALING + (uint32_t)i, f[i] | (uint32_t)f[i + 1] << 8 | (uint32_t)f[i + 2] << 16 | (uint32_t)f[i + 3] << 24);
}

static void bitstream(struct st * t, uint64_t base)
{
  uint64_t a = base + t->h->nal + t->h->data;
  uint32_t off = (uint32_t)(a & 63);
  w(t, BFBASE, (uint32_t)(a >> 6));
  w(t, BFNUM, (uint32_t)(t->h->nal_len - t->h->data));
  w(t, BFCONTROL, off + (1 << 7));          /* stop */
  w(t, BFCONTROL, off + (1 << 6));          /* (it takes the emulation prevention bytes out itself) */
}

static uint32_t slice_const(const struct hevc_slice * h)
{
  return (uint32_t)(h->merge_cand | h->nref[0] << 4 | h->nref[1] << 8 | h->type << 12 | (h->sao_luma ? 1 << 14 : 0) |
                    (h->sao_chroma ? 1 << 15 : 0) | (h->type == HEVC_B && h->mvd_l1_zero ? 1 << 16 : 0));
}

static void segment(struct st * t)
{
  const struct hevc_sps * s = t->s;
  const struct hevc_pps * p = t->p;
  const struct hevc_slice * h = t->h;
  int pcm = s->pcm;
  w(t, SPS0, (uint32_t)s->log2_min_cb | (uint32_t)s->log2_ctb << 4 | (uint32_t)s->log2_min_tb << 8 | (uint32_t)s->log2_max_tb << 12 |
    (uint32_t)s->bit_depth << 16 | (uint32_t)s->bit_depth << 20 | (uint32_t)s->max_tr_depth_intra << 24 | (uint32_t)s->max_tr_depth_inter << 28);
  w(t, SPS1, (uint32_t)(pcm ? s->pcm_depth_luma : 1) | (uint32_t)(pcm ? s->pcm_depth_chroma : 1) << 4 | (uint32_t)(pcm ? s->log2_min_pcm : 3) << 8 |
    (uint32_t)(pcm ? s->log2_max_pcm : 3) << 12 | 1u << 16 | (uint32_t)s->amp << 18 | (uint32_t)pcm << 19 | (uint32_t)s->scaling_enabled << 20 |
    (uint32_t)s->strong_intra << 21);
  w(t, PPS, (uint32_t)(s->log2_ctb - p->cu_qp_delta_depth) | (uint32_t)p->cu_qp_delta << 4 | (uint32_t)p->transquant_bypass << 5 |
    (uint32_t)p->transform_skip << 6 | (uint32_t)p->sign_hiding << 7 | (uint32_t)((p->cb_qp_offset + h->cb_qp_offset) & 255) << 8 |
    (uint32_t)((p->cr_qp_offset + h->cr_qp_offset) & 255) << 16 | (uint32_t)p->constrained_intra << 24);
  if (t->first && t->pic->scaling) scaling_factors(t);
  if (!h->dependent) t->slicestart = (uint32_t)(h->address % t->cw) | (uint32_t)(h->address / t->cw) << 16;
  w(t, SLICESTART, t->slicestart);
}

/* the slice's messages: its lists, their weights, its filters */
static void messages(struct st * t, int id)
{
  const struct hevc_slice * h = t->h;
  const struct hevc_picture * pic = t->pic;
  uint16_t m[2 * 16 * 8 + 3];
  int n = 0, l, i, k, col_l0, past = 1, weighted;
  uint32_t c = h->type == HEVC_I ? 1 : h->type == HEVC_P ? 2 : 3;
  col_l0 = !h->temporal_mvp || h->type != HEVC_B || h->collocated_l0;
  c |= (uint32_t)(h->nref[0] << 2 | h->nref[1] << 6 | h->merge_cand << 11 | col_l0 << 14);
  if (h->type != HEVC_I) {
    for (l = 0; l < 2; l++) for (i = 0; i < h->nref[l]; i++) if (pic->refs[h->ref[l][i]].poc > pic->poc) past = 0;
    m[n++] = (uint16_t)(c | (uint32_t)past << 10);
    if (h->temporal_mvp) t->j->col = h->ref[col_l0 ? 0 : 1][h->collocated_ref];
    weighted = h->type == HEVC_P ? t->p->weighted_pred : t->p->weighted_bipred;
    for (l = 0; l < 2; l++) for (i = 0; i < h->nref[l]; i++) {
      const struct hevc_ref * r = &pic->refs[h->ref[l][i]];
      m[n++] = (uint16_t)(h->ref[l][i] | (r->long_term ? 1 << 4 : 0) | (weighted ? 3 << 5 : 0));
      m[n++] = (uint16_t)r->poc;
      if (weighted) {
        m[n++] = (uint16_t)(h->w.luma_denom | (h->w.luma[l][i] & 0x1ff) << 3);
        m[n++] = (uint16_t)(h->w.luma_off[l][i] & 0xff);
        for (k = 0; k < 2; k++) {
          m[n++] = (uint16_t)(h->w.chroma_denom | (h->w.chroma[l][i][k] & 0x1ff) << 3);
          m[n++] = (uint16_t)(h->w.chroma_off[l][i][k] & 0xff);
        }
      }
    }
  } else m[n++] = (uint16_t)c;
  m[n++] = (uint16_t)((h->beta_div2 & 15) | (h->tc_div2 & 15) << 4 | (h->deblocking_disabled ? 1 << 8 : 0) | (h->loop_filter_across ? 1 << 9 : 0) |
                      (t->p->loop_filter_across_tiles ? 1 << 10 : 0));
  m[n++] = (uint16_t)((h->cr_qp_offset & 31) << 5 | (h->cb_qp_offset & 31));
  w(t, SLICECMDS, (uint32_t)(n + (id << 8)));
  for (i = 0; i < n; i++) w(t, MESSAGES + 4 * (uint32_t)i, m[i]);
}

/* an entry point: a slice's start, a tile's, a wavefront's row (it may go
   on with the slice before: nothing of the current one but what is given) */
static void entry(struct st * t, int begin, int reset_qp, uint32_t pause, int tx, int ty, int x, int y, int qp, uint32_t sc)
{
  const struct hevc_sps * s = t->s;
  int cs = 1 << s->log2_ctb, wl = s->width & (cs - 1), hl = s->height & (cs - 1);
  int endx = t->col[tx + 1] - 1, endy = pause == PAUSE_WPP ? y : t->row[ty + 1] - 1;
  uint32_t end = (uint32_t)endx | (uint32_t)endy << 16;
  w(t, TILESTART, (uint32_t)t->col[tx] | (uint32_t)t->row[ty] << 16);
  w(t, TILEEND, end);
  if (begin) w(t, BEGINTILEEND, end);
  w(t, SLICE, sc | (uint32_t)(endx + 1 < t->cw || !wl ? cs : wl) << 17 | (uint32_t)(endy + 1 < t->ch || !hl ? cs : hl) << 24);
  if (reset_qp) w(t, QP, (uint32_t)(6 * (s->bit_depth - 8) + qp));
  w(t, MODE, pause | (uint32_t)(endx == t->cw - 1) << 17 | (uint32_t)(endy == t->ch - 1) << 18);
  w(t, CONTROL, (uint32_t)x | (uint32_t)y << 16);
  t->etx = tx; t->ety = ty; t->ex = x; t->ey = y; t->eqp = qp; t->eslice = sc;
}

/* ---- wavefronts ---- */

static void wpp_pause(struct st * t, int y)
{
  w(t, STATUS, (uint32_t)y << 18 | 0x25);
  w(t, TRANSFER, PROB_BACKUP);
  w(t, MODE, y == t->ch - 1 ? 0x70000 : 0x30000);
  w(t, CONTROL, ((uint32_t)y << 16) + 2);
}

static void wpp_fill(struct st * t, int last)
{
  while (t->ey < last && !t->j->overflow) {
    if (t->cw > 2) wpp_pause(t, t->ey);
    w(t, STATUS, (uint32_t)t->ey << 18 | (uint32_t)(t->cw - 1) << 5 | 2);
    w(t, TRANSFER, t->cw == 2 ? PROB_BACKUP : PROB_RELOAD);
    entry(t, 0, 1, PAUSE_WPP, 0, 0, 0, t->ey + 1, t->eqp, t->eslice);
  }
}

static void wpp_slice(struct st * t, uint64_t base, int id, int last)
{
  int indep = !t->h->dependent, reset = 1;
  if (!t->first) {
    wpp_fill(t, t->prev_y);
    if (t->ex < 2 && (t->ey < t->start_y || t->start_x > 2) && t->cw > 2) wpp_pause(t, t->prev_y);
    w(t, STATUS, 1 | (uint32_t)t->prev_x << 5 | (uint32_t)t->prev_y << 18);
    if (t->start_x == 2 || (t->cw == 2 && t->ey < t->start_y)) w(t, TRANSFER, PROB_BACKUP);
  }
  bitstream(t, base);
  if (t->first || indep || t->cw == 1) probabilities(t);
  else if (!t->start_x) w(t, TRANSFER, PROB_RELOAD);
  else reset = 0;
  messages(t, id);
  segment(t);
  entry(t, indep, reset, PAUSE_WPP, 0, 0, t->start_x, t->start_y, t->h->qp, slice_const(t->h));
  if (last) {
    wpp_fill(t, t->ch - 1);
    if (t->ex < 2 && t->cw > 2) wpp_pause(t, t->ch - 1);
    w(t, STATUS, 1 | (uint32_t)(t->cw - 1) << 5 | (uint32_t)(t->ch - 1) << 18);
  }
}

/* ---- tiles (or one) ---- */

static void tile_fill(struct st * t, int tx, int ty)
{
  while ((t->ety < ty || (t->ety == ty && t->etx < tx)) && !t->j->overflow) {
    int x = t->etx, y = t->ety;
    w(t, STATUS, 2 | (uint32_t)(t->col[x + 1] - 1) << 5 | (uint32_t)(t->row[y + 1] - 1) << 18);
    w(t, TRANSFER, PROB_RELOAD);
    if (++x >= t->p->tile_cols) { x = 0; y++; }
    entry(t, 0, 1, PAUSE_TILE, x, y, t->col[x], t->row[y], t->eqp, t->eslice);
  }
}

static void tile_slice(struct st * t, uint64_t base, int id, int last)
{
  int tx = tile_of(t->start_x, t->col), ty = tile_of(t->start_y, t->row), reset;
  int px = tile_of(t->prev_x, t->col), py = tile_of(t->prev_y, t->row);
  if (!t->first) {
    tile_fill(t, px, py);
    w(t, STATUS, 1 | (uint32_t)t->prev_x << 5 | (uint32_t)t->prev_y << 18);
  }
  bitstream(t, base);
  reset = t->first || !t->h->dependent || tx != px || ty != py;
  if (reset) probabilities(t);
  messages(t, id);
  segment(t);
  entry(t, !t->h->dependent, reset, PAUSE_TILE, tx, ty, t->start_x, t->start_y, t->h->qp, slice_const(t->h));
  if (last) {
    tile_fill(t, t->p->tile_cols - 1, t->p->tile_rows - 1);
    w(t, STATUS, 1 | (uint32_t)(t->cw - 1) << 5 | (uint32_t)(t->ch - 1) << 18);
  }
}

/* the CTB before a slice's first, in the tiles' order (6.5.1) */
static int before(const struct st * t, int x, int y)
{
  int tx = tile_of(x, t->col), ty = tile_of(y, t->row);
  if (x > t->col[tx]) return y * t->cw + x - 1;
  if (y > t->row[ty]) return (y - 1) * t->cw + t->col[tx + 1] - 1;
  if (tx > 0) return (t->row[ty + 1] - 1) * t->cw + t->col[tx] - 1;
  return (t->row[ty] - 1) * t->cw + t->cw - 1;
}

int pihevc_build(struct pihevc_job * j, const struct hevc_picture * pic, uint64_t base, const char ** err)
{
  struct st t;
  const struct hevc_sps * s = pic->sps;
  const struct hevc_pps * p = pic->pps;
  int k, i;
  memset(&t, 0, sizeof t);
  t.j = j; t.pic = pic; t.s = s; t.p = p;
  j->n = 0; j->overflow = 0; j->col = -1;
  if (s->width > 4096 || s->height > 4096) { *err = "a picture larger than 4096x4096"; return -1; }
  if (p->wpp && p->tiles && (p->tile_cols > 1 || p->tile_rows > 1)) { *err = "tiles and wavefronts together"; return -1; }
  t.cw = (s->width + (1 << s->log2_ctb) - 1) >> s->log2_ctb;
  t.ch = (s->height + (1 << s->log2_ctb) - 1) >> s->log2_ctb;
  hevc_tiles(s, p, t.col, t.row);
  for (i = 0; i < p->tile_cols; i++) if (t.col[i + 1] <= t.col[i]) { *err = "tiles past the picture"; return -1; }
  for (i = 0; i < p->tile_rows; i++) if (t.row[i + 1] <= t.row[i]) { *err = "tiles past the picture"; return -1; }
  if (pic->slices[0].address != 0) { *err = "a picture without its first slice"; return -1; }
  for (k = 0; k < pic->nslices; k++) {
    int last = k == pic->nslices - 1, prev;
    t.h = &pic->slices[k];
    t.first = k == 0;
    t.start_x = t.h->address % t.cw;
    t.start_y = t.h->address / t.cw;
    prev = t.first ? 0 : before(&t, t.start_x, t.start_y);
    t.prev_x = prev % t.cw;
    t.prev_y = prev / t.cw;
    if (p->wpp) wpp_slice(&t, base, k, last); else tile_slice(&t, base, k, last);
  }
  if (j->overflow) { *err = "the command list is too long"; return -1; }
  j->write_mv = s->temporal_mvp && (s->max_sub_layers - 1 >= pic->temporal_id + 1 || pic->reference);
  j->config2 = (uint32_t)s->bit_depth | (uint32_t)s->bit_depth << 4 | (s->bit_depth > 8 ? 3u << 8 : 0) | (uint32_t)s->log2_ctb << 10 |
    (uint32_t)p->constrained_intra << 13 | (uint32_t)s->strong_intra << 14 | (uint32_t)j->write_mv << 15 | (uint32_t)p->log2_par_mrg << 16 |
    (uint32_t)pic->slices[0].temporal_mvp << 19 | (uint32_t)s->pcm_loop_filter_disabled << 20 | (uint32_t)(p->cb_qp_offset & 31) << 21 |
    (uint32_t)(p->cr_qp_offset & 31) << 26;
  j->framesize = (uint32_t)s->height << 16 | (uint32_t)s->width;
  j->currpoc = (uint32_t)pic->poc;
  j->rows = (uint32_t)t.ch;
  return 0;
}

/* ---- the pictures ---- */

void pihevc_layout(const struct hevc_sps * s, struct pihevc_layout * l)
{
  int px = s->bit_depth > 8 ? 96 : 128;
  l->columns = (s->width + px - 1) / px;
  l->luma_rows = (s->height + 7) & ~7;
  l->col_rows = (l->luma_rows * 3 / 2 + 15) & ~15;
  l->chroma = (size_t)l->luma_rows * PIHEVC_COL;
  l->bytes = (size_t)l->columns * (size_t)l->col_rows * PIHEVC_COL;
}

/* a column's row to bytes: n samples from its sample at on */
static void samples(const uint8_t * s, int depth, int at, int n, uint8_t * d)
{
  int i;
  if (depth == 8) { memcpy(d, s + at, (size_t)n); return; }
#ifdef __aarch64__
  if (at % 3 == 0)                          /* (24 samples: 8 words, each one's three by turns) */
    for (; n >= 24; n -= 24, at += 24, d += 24) {
      uint32x4_t a = vreinterpretq_u32_u8(vld1q_u8(s + at / 3 * 4)), b = vreinterpretq_u32_u8(vld1q_u8(s + at / 3 * 4 + 16));
      uint8x8x3_t o;
      o.val[0] = vmovn_u16(vcombine_u16(vmovn_u32(vshrq_n_u32(a, 2)), vmovn_u32(vshrq_n_u32(b, 2))));
      o.val[1] = vmovn_u16(vcombine_u16(vmovn_u32(vshrq_n_u32(a, 12)), vmovn_u32(vshrq_n_u32(b, 12))));
      o.val[2] = vmovn_u16(vcombine_u16(vmovn_u32(vshrq_n_u32(a, 22)), vmovn_u32(vshrq_n_u32(b, 22))));
      vst3_u8(d, o);
    }
#endif
  for (i = 0; i < n; i++, at++) {
    uint32_t v;
    memcpy(&v, s + at / 3 * 4, 4);
    d[i] = (uint8_t)(v >> (at % 3 * 10 + 2));
  }
}

static void split(const uint8_t * s, int n, uint8_t * u, uint8_t * v)
{
  int i = 0;
#ifdef __aarch64__
  for (; i + 16 <= n; i += 16) { uint8x16x2_t a = vld2q_u8(s + 2 * i); vst1q_u8(u + i, a.val[0]); vst1q_u8(v + i, a.val[1]); }
#endif
  for (; i < n; i++) { u[i] = s[2 * i]; v[i] = s[2 * i + 1]; }
}

/* (column by column: the way they lie in memory) */
void pihevc_i420(const struct pihevc_layout * l, const uint8_t * pic, int depth, int x, int y, int wd, int h,
                 uint8_t * Y, int yp, uint8_t * U, uint8_t * V, int cp)
{
  int px = depth > 8 ? 96 : 128, c, r;
  uint8_t t[128];
  for (c = x / px; c * px < x + wd; c++) {
    int a = c * px < x ? x - c * px : 0, b = (c + 1) * px > x + wd ? x + wd - c * px : px, o = c * px + a - x, n = b - a;
    const uint8_t * col = pic + (size_t)c * (size_t)l->col_rows * PIHEVC_COL;
    for (r = 0; r < h; r++) samples(col + (size_t)(y + r) * PIHEVC_COL, depth, a, n, Y + (size_t)r * (size_t)yp + o);
    a &= ~1; n = (b - a + 1) & ~1;
    for (r = 0; r < (h + 1) / 2; r++) {
      const uint8_t * s = col + l->chroma + (size_t)(y / 2 + r) * PIHEVC_COL;
      if (depth > 8) { samples(s, depth, a, n, t); s = t; } else s += a;
      split(s, n / 2, U + (size_t)r * (size_t)cp + o / 2, V + (size_t)r * (size_t)cp + o / 2);
    }
  }
}
