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
 * radeon_int.h: what gpud's own Radeon files share beyond radeon_core.h
 * (the core's probe and its end, the engines, the backend): not for
 * modules.
 */
#ifndef RADEON_INT_H
#define RADEON_INT_H

#include "radeon_core.h"

/* ---- the core (radeon_core.c) ---- */

/* the GPU found (PCI), its registers mapped, what the firmware left
   logged; read only: 0, or -1 (no Palm: gpud has nothing to do) */
int rc_probe(void);
/* the GART and gpud's video memory made ready (bus mastering on, the
   memory controller's apertures checked, the page table in video memory,
   VM context 0 on): 0, or -1 (all given back) */
int rc_gart_up(void);
int rc_gart_live(void);
/* every register written given back as found, the last written first;
   bus mastering as found */
void rc_give_back(void);
/* the video memory's part that is displayd's: [start, end) offsets */
void rc_display_part(unsigned long * start, unsigned long * end);
/* the processor's physical address of a buffer to its GPU address
   without the GART: in the aperture (video memory): 0 and *gpu; -1 */
int rc_aperture_gpu(unsigned long phys, unsigned long bytes, unsigned long long * gpu);
/* a line into gpud.txt only (the register writes, the dumps) */
void rc_trace(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
/* the nonzero registers of [a, a + bytes) into gpud.txt */
void rc_dump(unsigned int a, unsigned int bytes, const char * what);
/* the registers' state for a failure's lines: the engines' status */
void rc_state(const char * when);
/* the dummy page's GPU address (a fault's default) */
unsigned long long rc_dummy_gpu(void);
/* microseconds in a cycle counter's ticks: calibrated at probe */
unsigned long long rc_cycles(void);

/* ---- the engines ---- */

/* the async DMA engine (radeon_dma.c): up (its ring, tested by the
   ladder: a write to video memory, to the GART, a copy), down; its jobs:
   rows of bytes copied, a fence; the fence reached */
int rdma_up(void);
void rdma_down(void);
int rdma_live(void);
int rdma_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
              unsigned int row_bytes, unsigned int rows);
unsigned int rdma_fence(void);
int rdma_done(unsigned int seq);
int rdma_wait(unsigned int seq, unsigned int us);
void rdma_status(char * out, int n);
/* where the engine writes its fence (the CP waits on it), or NULL */
const volatile unsigned int * rdma_fence_page(unsigned long long * gpu);

/* the command processor and the 3D engine (radeon_cp.c) */
int rcp_up(void);                       /* the CP: microcode, ring, tests */
int r3d_up(int yuv);                    /* the 3D engine: its setup, shaders, tests (yuv: the converter's too) */
void rcp_down(void);
int rcp_live(void);
int r3d_live(void);
int r3d_yuv_live(void);
/* rows copied by the CP's DMA (one ring with the 3D engine's jobs) */
int rcp_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
             unsigned int row_bytes, unsigned int rows);
/* the CP waits for the DMA engine's fence seq (both engines in one job) */
int rcp_wait_dma(unsigned int seq);
struct r3d_surf {                       /* a 32-bit picture the 3D engine reads or writes */
  unsigned long long gpu;               /* its first pixel's (256-byte aligned for the 3D engine) */
  unsigned int pitch;                   /* pixels (a multiple of 8; of 64 to draw into) */
  unsigned int width, height;
};
struct r3d_yuv {                        /* a YUV 4:2:0 picture */
  unsigned long long plane[3];          /* Y, Cb (NV12: CbCr), Cr */
  unsigned int pitch[3];                /* bytes */
  unsigned int width, height;
  int nv12;                             /* 1: plane[1] Cb and Cr interleaved */
  int colours;                          /* 0 BT.601, 1 BT.709 (2 BT.2020: as 709), + 3 full range */
};
int r3d_blit(const struct r3d_surf * src, int sx, int sy, int sw, int sh,
             const struct r3d_surf * dst, int dx, int dy, int dw, int dh, int smooth);
/* the picture's (sx, sy, sw, sh) scaled to dst's (dx, dy, dw, dh), only
   within the clip (cx, cy, cw, ch); keyed: under's pixels (ux, uy is
   under's pixel at dx, dy) where they are not the key */
int r3d_convert(const struct r3d_yuv * p, int sx, int sy, int sw, int sh,
                const struct r3d_surf * dst, int dx, int dy, int dw, int dh, int smooth,
                int cx, int cy, int cw, int ch,
                const struct r3d_surf * under, int ux, int uy, int keyed, unsigned int key);
/* mode 0: alpha (constant, 0-255) over an opaque source; 1: the source's
   own alpha, straight; 2: premultiplied */
int r3d_blend(const struct r3d_surf * src, int sx, int sy, int w, int h,
              const struct r3d_surf * dst, int dx, int dy, int mode, int alpha);
/* a staging buffer in video memory for a picture the 3D engine cannot
   read where it is (its pitch, its alignment): the CP's DMA copies rows
   there first; NULL if none */
int r3d_stage(unsigned long long src, unsigned int spitch, unsigned int row_bytes, unsigned int rows,
              unsigned int which, unsigned long long * gpu, unsigned int * pitch);
unsigned int rcp_fence(void);
int rcp_done(unsigned int seq);
int rcp_wait(unsigned int seq, unsigned int us);
void rcp_status(char * out, int n);

/* the shaders (radeon_shaders.c): written into memory at dst (dwords at
   most max): how many, or -1 */
extern const unsigned int rsh_default_state[];
extern const int rsh_default_size;
int rsh_vs(unsigned int * dst, int max);         /* Linux's: x, y, s, t */
int rsh_vs6(unsigned int * dst, int max);        /* x, y, s, t, u, v */
int rsh_ps_copy(unsigned int * dst, int max);
/* the converter: nv12 (two planes) or three; colours as r3d_yuv's;
   keyed: the under picture where it is not the key; key: its 0xAARRGGBB */
int rsh_ps_yuv(unsigned int * dst, int max, int nv12, int colours, int keyed, unsigned int key);
/* (the GPRs a shader needs) */
#define RSH_VS_GPRS 2
#define RSH_PS_COPY_GPRS 2
#define RSH_PS_YUV_GPRS 6

#endif
