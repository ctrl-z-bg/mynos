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
 * v3d_cl.h: the V3D's control lists (v3d.c's part that needs no hardware:
 * a PC can build and check them). The packets: Mesa's
 * src/broadcom/cle/v3d_packet.xml (MIT).
 */
#ifndef V3D_CL_H
#define V3D_CL_H

struct list { volatile unsigned char * p; unsigned int gpu, n, max; int over; };

static void byte(struct list * l, unsigned int v)
{
  if (l->n < l->max) l->p[l->n++] = (unsigned char)v; else l->over = 1;
}
static void op(struct list * l, unsigned int code, unsigned long long v, int bytes)
{
  byte(l, code);
  for (; bytes > 0; bytes--, v >>= 8) byte(l, (unsigned int)v & 0xFF);
}

/* the packets used (their numbers: v3d_packet.xml) */
enum { FLUSH = 4, START_BINNING = 6, END_RENDERING = 13, RETURN = 18, FLUSH_VCD = 19, GENERIC_LIST = 20,
       BRANCH_IMPLICIT = 21, SUPERTILE = 23, CLEAR = 25, END_LOADS = 26, END_TILE = 27, STORE = 29,
       OCCLUSION = 92, LAYERS = 119, BINNING_CFG = 120, RENDERING_CFG = 121, SUPERTILE_CFG = 122,
       TILE_LIST_BASE = 123, TILE_COORDS = 124, TILE_IMPLICIT = 125, INITIAL_BLOCK = 126 };

static void store(struct list * l, unsigned int what, unsigned int address, unsigned int pitch)
{
  /* (rgba8, 27: the pixels' 32 bits as the clear's; by rows) */
  op(l, STORE, what | (what == 0 ? 27ull << 12 | (unsigned long long)pitch << 28 : 0), 8);
  byte(l, address); byte(l, address >> 8); byte(l, address >> 16); byte(l, address >> 24);
}

/* a picture of w x h pixels at address filled with colour: the render list
   in rcl, each tile's in tile; binned: with the binning list's (bcl), its
   tiles' lists at bins; pi5: V3D 7.1's packets, else 4.2's */
static int clear_lists(int pi5, unsigned int bins, struct list * rcl, struct list * tile, struct list * bcl,
                       unsigned int address, unsigned int pitch, unsigned int w, unsigned int h, unsigned int colour, int binned)
{
  unsigned int tx = (w + 63) / 64, ty = (h + 63) / 64, sw = 1, sh = 1, fx, fy, x, y, i;
  for (;;) {                             /* (at most 256 supertiles, and not in one row) */
    fx = (tx + sw - 1) / sw; fy = (ty + sh - 1) / sh;
    if (fx * fy <= 256 && fx < 256 && fy < 256) break;
    if (sw < sh) sw++; else sh++;
  }
  if (binned) {
    op(bcl, LAYERS, 0, 1);
    op(bcl, BINNING_CFG, (unsigned long long)(h - 1) << 48 | (unsigned long long)(w - 1) << 32 |
       (pi5 ? 3u << 11 | 3u << 8 : 0) | 1u << 2, 8);
    op(bcl, FLUSH_VCD, 0, 0);
    op(bcl, OCCLUSION, 0, 4);
    op(bcl, START_BINNING, 0, 0);
    op(bcl, FLUSH, 0, 0);
  }
  op(tile, TILE_IMPLICIT, 0, 0);
  op(tile, END_LOADS, 0, 0);
  if (binned) op(tile, BRANCH_IMPLICIT, 0, 1);
  store(tile, 0, address, pitch);
  op(tile, END_TILE, 0, 0);
  op(tile, RETURN, 0, 0);

  op(rcl, RENDERING_CFG, 0 | (unsigned long long)w << 8 | (unsigned long long)h << 24 | 1ull << 46 |
     (pi5 ? 3ull << 52 | 3ull << 55 : 0), 8);
  if (pi5)                               /* (8 bits a channel; the tile's rows of 32 x 128 bits a pair) */
    op(rcl, RENDERING_CFG, 2 | 31ull << 18 | 8ull << 27 | (unsigned long long)colour << 32, 8);
  else {
    op(rcl, RENDERING_CFG, 3 | (unsigned long long)colour << 8, 8);
    op(rcl, RENDERING_CFG, 1 | 2ull << 6, 8);
  }
  op(rcl, RENDERING_CFG, pi5 ? 1 : 2, 8);                          /* (depth and stencil: 0) */
  op(rcl, INITIAL_BLOCK, 1u << 2 | 1, 1);
  op(rcl, TILE_LIST_BASE, bins, 4);
  op(rcl, SUPERTILE_CFG, (unsigned long long)ty << 44 | (unsigned long long)tx << 32 | fy << 24 | fx << 16 |
     (sh - 1) << 8 | (sw - 1), 8);
  for (i = 0; i < 2; i++) {              /* (twice: Mesa's, for the hardware's GFXH-1742) */
    op(rcl, TILE_COORDS, 0, 3);
    op(rcl, END_LOADS, 0, 0);
    store(rcl, 8, 0, 0);
    if (i == 0) op(rcl, CLEAR, 3, pi5 ? 0 : 1);
    op(rcl, END_TILE, 0, 0);
  }
  op(rcl, FLUSH_VCD, 0, 0);
  op(rcl, GENERIC_LIST, tile->gpu | (unsigned long long)(tile->gpu + tile->n) << 32, 8);
  for (y = 0; y < fy; y++)
    for (x = 0; x < fx; x++) op(rcl, SUPERTILE, y << 8 | x, 2);
  op(rcl, END_RENDERING, 0, 0);
  return rcl->over || tile->over || bcl->over ? -1 : 0;
}

#endif
