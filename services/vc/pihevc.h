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
 * pihevc: a picture parsed (services/media/hevcparse.h) as the command
 * list of the Raspberry Pi 4's and 5's HEVC decoder (mynos-gyzz.25,
 * doc/decisions/media.md, choice 11). No register touched here: the
 * driver (hevcd.c) hands the list to the decoder; on a PC
 * tests/media/pihevc-check compares it with the Linux driver's, word for
 * word.
 */

#ifndef PIHEVC_H
#define PIHEVC_H

#include "../media/hevcparse.h"

struct pihevc_cmd { uint32_t addr, data; };

struct pihevc_job {
  struct pihevc_cmd * cmd;                  /* phase 1's list (the caller's memory, a device's) */
  unsigned n, cap;
  int overflow;                             /* the list did not fit */
  /* phase 2's registers */
  uint32_t config2, framesize, currpoc, rows;
  int write_mv;                             /* its motion vectors kept, for later pictures */
  int col;                                  /* the collocated picture: an index into the refs, or -1 */
};

/* the list for a picture; bitstream: the access unit's bus address (64
   bytes past its end readable): 0, or -1 with *err */
int pihevc_build(struct pihevc_job * j, const struct hevc_picture * pic, uint64_t bitstream, const char ** err);

/* the pictures' layout: columns 128 bytes wide, each the luma's rows then
   the chroma's (Cb and Cr by turns): a byte a sample at 8 bits, three
   samples in four bytes at 10 */
#define PIHEVC_COL 128
struct pihevc_layout { int columns, luma_rows, col_rows; size_t chroma, bytes; };
void pihevc_layout(const struct hevc_sps * s, struct pihevc_layout * l);
/* the part shown to I420 at 8 bits (10: the two low bits left out) */
void pihevc_i420(const struct pihevc_layout * l, const uint8_t * pic, int depth, int x, int y, int w, int h,
                 uint8_t * Y, int yp, uint8_t * U, uint8_t * V, int cp);

#endif
