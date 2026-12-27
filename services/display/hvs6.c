/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The Pi 5's HVS beside the firmware (hvs6.h; mynos-lm9z.11.1). The
   register layout, the display list's words and the colour conversion's
   numbers are the BCM2712 D0's, as Linux's vc4 driver has them
   (drivers/gpu/drm/vc4: vc4_regs.h SCALER6D_*, vc4_plane.c
   vc6_plane_mode_set, vc4_hvs.c vc6_hvs_hw_init), checked on the owner's
   Pi 500 (2026-12-15):

   - the firmware leaves channel 0 on (DISP0_CTRL0: enabled, the mode's
     width and lines), its list at the word DISP0_DL says, its first
     element the screen (RGBA8888 order ARGB, unity, fixed alpha: alpha
     mask 3), the elements 32 words apart, the next ones not valid;
   - a list elsewhere in the list memory is taken at the next frame once
     DISP0_LPTRS points at it (DISP0_DL then says so);
   - the colour conversion tables (SCALER_PI_CMP_CSC_*) are empty: a YUV
     layer shows black until they are loaded;
   - the screen element with alpha mask NONE: its pixels' own alpha, 0
     where a layer under it shows.

   displayd's lists sit at the top of the list memory (the firmware's at
   its bottom), two of them in turn: one is written while the other is on
   the screen. Each element's UPM (fetch) and LBM (scaling line) space is
   a share of its own, set here: the screen's (handle 0, base 0) as the
   firmware left it. */

#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "hvs6.h"

#ifdef __aarch64__

#define HVS_PHYS     0x107c580000UL
#define HVS_PAGES    0x1a
#define R_VERSION    0x000
#define R_CXM_SIZE   0x004
#define R_CTRL0      0x100
#define R_LPTRS      0x110
#define R_STATUS     0x118
#define R_DL         0x11c
#define R_CSC(i)     (0x200 + (i) * 0x40)
/* channel 2, which feeds the MOP (the writeback: the screen as composed,
   layers included, into memory; Linux's vc4_txp.c, bcm2712_mop_data) */
#define R2_CTRL0     0x180
#define R2_CTRL1     0x184
#define R2_LPTRS     0x190
#define R2_COB       0x194
#define R2_STATUS    0x198
#define MOP_PHYS     0x107c500000UL
#define MOP_DST_PTR  0x00
#define MOP_PITCH    0x04
#define MOP_DIM      0x08              /* (h - 1) << 16 | (w - 1) */
#define MOP_CTRL     0x0c
#define MOP_PROGRESS 0x10
#define MOP_PTR_HIGH 0x24
#define DLIST        0x4000            /* the list memory, in bytes */

#define CTL0_END     (1u << 31)
#define CTL0_VALID   (1u << 30)
#define CTL0_NEXT(n) ((unsigned)(n) << 24)
#define CTL0_UNITY   (1u << 15)
#define CTL0_ALPHA_FIXED (3u << 18)        /* the alpha mask: the plane's own (CTL2), its pixels' ignored */
#define FMT_RGBA8888 7
#define FMT_YUV420_3 8

#define LIST_WORDS   0x100             /* each of displayd's two lists */
#define KERNEL_WORDS 11                /* the scaling filter (Mitchell-Netravali) */

static volatile unsigned int * hvs;
static int ready;
static unsigned int screen_el[8];      /* the firmware's screen element */
static unsigned int firmware_list;     /* its list, given back at the end */
static unsigned int lists[3], kernel_at, nearest_at, shown = 1;   /* [2]: the capture's */
static volatile unsigned int * mop;
static int captures;
static int SW, SH;
static unsigned int commits;
/* the layers and the lists, between displayd's threads and the one that
   puts a list on the screen: displayd never waits for a frame (a window
   dragged waited for one at each step of the mouse, under its lock) */
static pthread_mutex_t mx = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static int pending, started;
/* the commits asked, and the asked ones the list given last (and the one
   before it) shows (mynos-vpe1) */
static unsigned int asked, built, built_before;

static struct layer {
  int on;
  struct hvs6_picture p;
  int sx, sy, sw, sh, dx, dy, dw, dh;
} layers[HVS6_LAYERS];

/* the windows as elements (mynos-6acg), bottom to top, each with its UPM
   share (from unit 640: after the screen's, the layers' and the capture's)
   and handle (from 14), set when the list is given */
#define HVS6_WINDOWS 16
#define WIN_UPM_FIRST (0x40u + 2 * HVS6_LAYERS * 128 + 64)
#define WIN_HANDLE_FIRST (2u + 6 * HVS6_LAYERS)
static struct vl_window wins[HVS6_WINDOWS];
static unsigned int win_upm[HVS6_WINDOWS];
static unsigned int win_lbm[HVS6_WINDOWS];         /* a scaled one's LBM */
static int nwins;

static unsigned int rd(unsigned int off) { return hvs[off / 4]; }
static void wr(unsigned int off, unsigned int v) { hvs[off / 4] = v; }
static unsigned int dl_rd(unsigned int word) { return hvs[(DLIST / 4) + word]; }
static void dl_wr(unsigned int word, unsigned int v) { hvs[(DLIST / 4) + word] = v; }

/* the YUV to RGB tables: BT.601, 709, 2020 limited range, then full range
   (Linux's vc6_d0_csc_coeffs) */
static const unsigned int csc[6][3][2] = {
  { { 0x1f002543, 0x00003313 }, { 0x18002543, 0xf377e5fc }, { 0x18002543, 0x408d0000 } },
  { { 0x1f002543, 0x0000395e }, { 0x18002543, 0xf92deef2 }, { 0x18002543, 0x43990000 } },
  { { 0x1f002543, 0x000035a0 }, { 0x18002543, 0xfa00eb20 }, { 0x18002543, 0x44800000 } },
  { { 0x00002000, 0x00002cdd }, { 0x18002000, 0xf4fde926 }, { 0x18002000, 0x38b40000 } },
  { { 0x00002000, 0x00003265 }, { 0x18002000, 0xfa01f105 }, { 0x18002000, 0x3b610000 } },
  { { 0x00002000, 0x00002f30 }, { 0x18002000, 0xfabcedb7 }, { 0x18002000, 0x3c340000 } },
};

/* the scaling filter when the firmware left none (no screen at boot: the
   list memory not set up): Linux's, Mitchell-Netravali B = C = 1/3
   (vc4_hvs.c), six words then the first five mirrored */
#define KW(a, b, c) (((unsigned)(a) & 0x1ff) | ((unsigned)(b) & 0x1ff) << 9 | ((unsigned)(c) & 0x1ff) << 18)
static const unsigned int mitchell[6] = {
  KW(0, -2, -6), KW(-8, -10, -8), KW(-3, 2, 18), KW(50, 82, 119), KW(155, 187, 213), KW(227, 227, 0)
};
/* the nearest pixel (Linux's nearest_neighbour kernel, vc4_hvs.c): a
   scaled layer's crisp filter (mynos-irm1's layer_view) */
static const unsigned int nearest[6] = {
  KW(0, 0, 0), KW(0, 0, 0), KW(0, 0, 1), KW(1, 1, 1), KW(255, 255, 255), KW(255, 255, 0)
};
/* the layers' own kernels (display/1's layer_kernel, mynos-3ihu): for
   each list (the two shown in turn, the capture's), KSLOTS windows' two
   (across, down), 16 words apart below the nearest kernel; written as the
   list is built. From the program's samples f(0), f(1/8) .. f(15/8)
   (1/256ths) to the HVS's 16 coefficients, Linux's order (c15 at the
   centre): c(15 - i) the kernel at (2i + 1)/16, between two samples (as
   Linux's Mitchell-Netravali is sampled); 9 bits signed. The HVS
   normalises: each output pixel's four taps weighted by their sum (seen
   on a Pi 500: a flat 32 left a plain colour as it was, a narrow Gaussian
   on rows of two colours gave the normalised values), where display/1's
   kernels are used as given (a kernel adding up to less than one darkens,
   scanlines' gaps). So only a kernel whose taps add up to one at every
   phase (within 3%: 248 .. 264), each coefficient in its 9 bits, is taken:
   there both agree; any other is scaled by displayd */
#define KSLOTS 4
static int kern_room, kused;
static unsigned int building;
static unsigned int kslot_at(unsigned int li, int s, int axis)
{
  return nearest_at - 16u * (1u + (li * KSLOTS + (unsigned)s) * 2u + (unsigned)axis);
}
static int kern_coeffs(const int * f, int * c)
{
  int i, v, h, p, all[32];
  for (i = 0; i < 16; i++) {
    v = f[i] + (i < 15 ? f[i + 1] : 0);
    h = v >= 0 ? (v + 1) / 2 : -((-v + 1) / 2);
    if (h < -256 || h > 255) return 0;
    c[15 - i] = h;
  }
  /* (the 32 taps, c0 .. c15 c15 .. c0; a phase's four 8 apart) */
  for (i = 0; i < 16; i++) { all[i] = c[i]; all[31 - i] = c[i]; }
  for (p = 0; p < 8; p++) {
    v = all[p] + all[p + 8] + all[p + 16] + all[p + 24];
    if (v < 16) return 0;                /* (normalised by the HVS: a sum near 0 cannot be) */
  }
  return 1;
}
static int hvs6_kernel_ok(const int * f)
{
  int c[16];
  return kern_room && kern_coeffs(f, c);
}
static void kern_load(unsigned int at, const int * c)
{
  unsigned int w[6], i;
  for (i = 0; i < 5; i++) w[i] = KW(c[3 * i], c[3 * i + 1], c[3 * i + 2]);
  w[5] = KW(c[15], c[15], 0);
  for (i = 0; i < KERNEL_WORDS; i++) dl_wr(at + i, w[i < 6 ? i : 10 - i]);
}

static void load_nearest(void)
{
  unsigned int i;
  nearest_at = kernel_at - 16;
  for (i = 0; i < KERNEL_WORDS; i++) dl_wr(nearest_at + i, nearest[i < 6 ? i : 10 - i]);
  kern_room = kslot_at(2, KSLOTS - 1, 1) > firmware_list + 64;
}

/* the scaling filter: the firmware's own (at the list memory's word 1,
   eleven words, symmetric), copied beside displayd's lists; 0 if it is not
   there as expected */
static int copy_kernel(unsigned int at)
{
  unsigned int i;
  for (i = 0; i < 5; i++)
    if (dl_rd(1 + i) != dl_rd(1 + KERNEL_WORDS - 1 - i) || dl_rd(1 + i) == 0) return 0;
  for (i = 0; i < KERNEL_WORDS; i++) dl_wr(at + i, dl_rd(1 + i));
  return 1;
}

int hvs6_ready(void) { return ready; }

static void load_csc(void);
static void finish(int w, int h);
static void put_list(void);

/* no screen from the firmware (the display off at boot): displayd's own
   framebuffer (fb_phys, w x h, 32 bits a pixel) as the screen's element,
   channel 0 started at its size if it is not (hdmi6 then drives HDMI 0,
   mynos-lm9z.11) */
int hvs6_init_own(unsigned long fb_phys, int w, int h)
{
  unsigned int size, i, ctrl;
  if (ready) return 0;
  if (!(mynos_piDevices() & MYNOS_PI_RP1)) return -1;
  if (!hvs && !(hvs = mynos_mapPhysical(HVS_PHYS, HVS_PAGES))) {
    mynos_log("displayd: no HVS mapped: no screen of its own\n");
    return -1;
  }
  size = rd(R_CXM_SIZE);
  if (size < 0x800 || size > 0x4000 || (fb_phys >> 40) != 0) {
    mynos_log("displayd: the HVS's list memory (%u words), the screen at %lx: no screen of its own\n", size, fb_phys);
    return -1;
  }
  /* the list the channel shows now (the firmware's empty one), given
     back at the end: black, the HDMI signal kept */
  firmware_list = rd(R_LPTRS) & 0xfff;
  lists[2] = size - 3 * LIST_WORDS;
  lists[0] = size - 2 * LIST_WORDS;
  lists[1] = size - LIST_WORDS;
  kernel_at = lists[2] - 16;
  if (!copy_kernel(kernel_at))
    for (i = 0; i < KERNEL_WORDS; i++) dl_wr(kernel_at + i, mitchell[i < 6 ? i : 10 - i]);
  load_nearest();
  /* as the firmware's: unity, RGBA8888 (its alpha the pixels'), at 0,0 */
  screen_el[0] = 0x600cc007;
  screen_el[1] = 0;
  screen_el[2] = 0xfff0;
  screen_el[3] = (unsigned)(h - 1) << 16 | (unsigned)(w - 1);
  screen_el[4] = 0;
  screen_el[5] = (unsigned)(fb_phys >> 32) & 0xff;
  screen_el[6] = (unsigned)fb_phys;
  screen_el[7] = (unsigned)w * 4;
  load_csc();
  finish(w, h);
  pthread_mutex_lock(&mx);
  put_list();
  pthread_mutex_unlock(&mx);
  ctrl = rd(R_CTRL0);
  if (!(ctrl & (1u << 31)) || ((ctrl >> 16) & 0x1fff) != (unsigned)w - 1 || (ctrl & 0x1fff) != (unsigned)h - 1) {
    /* (Linux's vc4_hvs_atomic_enable: reset, progressive, on) */
    wr(R_CTRL0, 1u << 30);
    wr(R_CTRL0 + 4, rd(R_CTRL0 + 4) & ~1u);
    wr(R_CTRL0, 1u << 31 | (unsigned)(w - 1) << 16 | (unsigned)(h - 1));
  }
  return 0;
}

int hvs6_init(unsigned long fb_phys, int w, int h)
{
  unsigned int ctrl, list, size, i;
  if (ready) return 0;
  if (!(mynos_piDevices() & MYNOS_PI_RP1)) return -1;
  if (!hvs && !(hvs = mynos_mapPhysical(HVS_PHYS, HVS_PAGES))) {
    mynos_log("displayd: no HVS mapped: no layers\n");
    return -1;
  }
  /* a D0 (the Pi 500, later Pi 5s), its channel 0 on at the screen's size */
  ctrl = rd(R_CTRL0);
  if (!(ctrl & (1u << 31)) || ((ctrl >> 16) & 0x1fff) != (unsigned)w - 1 || (ctrl & 0x1fff) != (unsigned)h - 1) {
    mynos_log("displayd: the HVS is not as a BCM2712 D0's firmware leaves it (%08x): no layers\n", ctrl);
    return -1;
  }
  size = rd(R_CXM_SIZE);
  list = rd(R_DL) & 0xfff;
  if (size < 0x800 || size > 0x4000 || list + 8 >= size) {
    mynos_log("displayd: the HVS's list memory (%u words, list at %u): no layers\n", size, list);
    return -1;
  }
  for (i = 0; i < 8; i++) screen_el[i] = dl_rd(list + i);
  if (!(screen_el[0] & CTL0_VALID) || (screen_el[0] & 0x1f) != FMT_RGBA8888 ||
      (screen_el[6] & 0x3fffffff) != (fb_phys & 0x3fffffff)) {
    mynos_log("displayd: the HVS's list does not show the screen (%08x, %08x): no layers\n",
              screen_el[0], screen_el[6]);
    return -1;
  }
  firmware_list = list;
  lists[2] = size - 3 * LIST_WORDS;
  lists[0] = size - 2 * LIST_WORDS;
  lists[1] = size - LIST_WORDS;
  kernel_at = lists[2] - 16;
  if (!copy_kernel(kernel_at)) {
    mynos_log("displayd: no scaling filter in the HVS's list memory: no layers\n");
    return -1;
  }
  load_nearest();
  load_csc();
  finish(w, h);
  return 0;
}

static void load_csc(void)
{
  int i;
  for (i = 0; i < 6; i++) {
    wr(R_CSC(i) + 0x00, csc[i][0][0]); wr(R_CSC(i) + 0x04, csc[i][0][1]);
    wr(R_CSC(i) + 0x08, 0xfff00000); wr(R_CSC(i) + 0x0c, 1);
    wr(R_CSC(i) + 0x10, csc[i][1][0]); wr(R_CSC(i) + 0x14, csc[i][1][1]);
    wr(R_CSC(i) + 0x18, 0xfff00000);
    wr(R_CSC(i) + 0x20, csc[i][2][0]); wr(R_CSC(i) + 0x24, csc[i][2][1]);
    wr(R_CSC(i) + 0x28, 0xfff00000);
  }
}

static int hvs6_capture(unsigned long phys, int pitch);
static int hvs6_windows(const struct vl_window * ws, int n);
static unsigned int hvs6_shown(unsigned int * n);
static int hvs6_kernel_ok(const int * f);
static const struct vl_ops ops = { "the Pi 5's HVS", VL_I420, hvs6_layer, hvs6_commit, hvs6_release, hvs6_capture,
                                   0, hvs6_windows, hvs6_shown, NULL, 0, 1, hvs6_kernel_ok, 1 };

static void finish(int w, int h)
{
  SW = w; SH = h;
  memset(layers, 0, sizeof layers);
  ready = 1;
  vl_use(&ops);
  mynos_log("displayd: the HVS (version %x): %d layers under the screen, lists at %u and %u\n",
            rd(R_VERSION), HVS6_LAYERS, lists[0], lists[1]);
}

static void set_layer(int i, const struct hvs6_picture * p, int sx, int sy, int sw, int sh,
                      int dx, int dy, int dw, int dh)
{
  struct layer * l = &layers[i];
  l->on = 0;
  if (!p || sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return;
  /* clipped to the screen, the source with it (in proportion) */
  if (dx < 0) { int c = (int)((long long)-dx * sw / dw); sx += c; sw -= c; dw += dx; dx = 0; }
  if (dy < 0) { int c = (int)((long long)-dy * sh / dh); sy += c; sh -= c; dh += dy; dy = 0; }
  if (dx + dw > SW) { int c = (int)((long long)(dx + dw - SW) * sw / dw); sw -= c; dw = SW - dx; }
  if (dy + dh > SH) { int c = (int)((long long)(dy + dh - SH) * sh / dh); sh -= c; dh = SH - dy; }
  if (sw < 2 || sh < 2 || dw < 1 || dh < 1) return;
  l->p = *p;
  l->sx = sx & ~1; l->sy = sy & ~1; l->sw = sw & ~1; l->sh = sh & ~1;
  l->dx = dx; l->dy = dy; l->dw = dw; l->dh = dh;
  l->on = 1;
}

void hvs6_layer(int i, const struct hvs6_picture * p, int sx, int sy, int sw, int sh,
                int dx, int dy, int dw, int dh)
{
  if (i < 0 || i >= HVS6_LAYERS) return;
  pthread_mutex_lock(&mx);
  set_layer(i, p, sx, sy, sw, sh, dx, dy, dw, dh);
  pthread_mutex_unlock(&mx);
}

/* a scaling's mode (vc4_get_scaling_mode): 1 PPF, 2 TPZ (a YUV layer's
   channels always scaled, 1:1 by the PPF too: a channel with none would
   need its own element layout) */
static int scaling(int src, int dst)
{
  return 3 * dst >= 2 * src ? 1 : 2;
}

/* a PPF's words (vc4_write_ppf), src and dst in pixels */
static unsigned int ppf(int src, int dst, int chroma)
{
  unsigned int scale = (unsigned int)(((unsigned long long)src << 16) / (unsigned)dst);
  int phase;
  if (!chroma) scale &= ~1u;
  phase = (chroma ? -16 : -32) + (int)((((long long)src << 16) - (long long)dst * scale) >> 10) / 2;
  if (phase >= 64) phase = 63;
  return 1u << 30 | (scale & 0x1ffff) << 8 | ((unsigned)phase & 0x7f);
}

/* a TPZ's two words (vc4_write_tpz) */
static void tpz(unsigned int * w, int * n, int src, int dst)
{
  unsigned int scale, recip;
  if (dst < src) {
    scale = (unsigned int)(((unsigned long long)src << 16) / (unsigned)dst);
    recip = 0xffffffffu / scale;
  } else {
    scale = (1 << 16) + 1;
    recip = (1 << 16) - 1;
  }
  w[(*n)++] = (scale << 8) & 0x1fffff00u;          /* SCALER_TPZ0_SCALE, bits 28-8; phase 0 */
  w[(*n)++] = recip & 0xffff;                      /* SCALER_TPZ1_RECIP, bits 15-0 */
}

/* a layer's element at word [at] of the list, in share [i] of the UPM,
   its handles and the LBM (the layer's index; the capture's copy: + the
   layers, the screen's channel composing the same layers meanwhile); its
   length */
static int element(unsigned int at, int i, struct layer * l)
{
  unsigned int w[40];
  int n = 0, k, xl = scaling(l->sw, l->dw), yl = scaling(l->sh, l->dh),
      xc = scaling(l->sw / 2, l->dw), yc = scaling(l->sh / 2, l->dh);
  /* channel 0 Cb/Cr, channel 1 Y (scl0 the chroma's mode, scl1 Y's):
     SCALER_CTL0_SCL_H_x_V_y by [x][y], 1 PPF, 2 TPZ */
  static const unsigned int mode[3][3] = { { 0, 0, 0 }, { 0, 0, 2 }, { 0, 1, 3 } };
  unsigned long off[3];
  off[0] = l->p.plane[0] + (unsigned long)l->sy * l->p.pitch[0] + l->sx;
  off[1] = l->p.plane[1] + (unsigned long)(l->sy / 2) * l->p.pitch[1] + l->sx / 2;
  off[2] = l->p.plane[2] + (unsigned long)(l->sy / 2) * l->p.pitch[2] + l->sx / 2;
  w[n++] = 0;                                      /* control 0: below */
  w[n++] = (unsigned)l->dy << 16 | (unsigned)l->dx;
  w[n++] = 1u << 19 | (unsigned)(l->p.colours >= 0 && l->p.colours < 6 ? l->p.colours : 0) << 20
           | 0xfff << 4;                           /* the CSC on, its table; opaque */
  w[n++] = (unsigned)(l->dh - 1) << 16 | (unsigned)(l->dw - 1);
  w[n++] = (unsigned)(l->sh - 1) << 16 | (unsigned)(l->sw - 1);
  w[n++] = 0xc0c0c0c0;                             /* context */
  for (k = 0; k < 3; k++) {
    /* UPM: 128 units of 256 bytes a layer, Y's 64, Cb's and Cr's 32 (the
       screen's at 0, 60 units); handles 1 + 3 i + k */
    unsigned int base = 0x40 + i * 128 + (k == 0 ? 0 : k == 1 ? 64 : 96);
    w[n++] = base << 16 | (unsigned)(1 + 3 * i + k) << 10 | (unsigned)((off[k] >> 32) & 0xff);
    w[n++] = (unsigned int)off[k];
    w[n++] = (unsigned)l->p.pitch[k] & 0x1ffff;
  }
  w[n++] = (unsigned)i * 256;                      /* LBM: 256 words a layer */
  if (xc == 1) w[n++] = ppf(l->sw / 2, l->dw, 1);   /* channel 0, the chroma */
  if (yc == 1) { w[n++] = ppf(l->sh / 2, l->dh, 1); w[n++] = 0xc0c0c0c0; }
  if (xc == 2) tpz(w, &n, l->sw / 2, l->dw);
  if (yc == 2) { tpz(w, &n, l->sh / 2, l->dh); w[n++] = 0xc0c0c0c0; }
  if (xl == 1) w[n++] = ppf(l->sw, l->dw, 0);       /* channel 1, Y */
  if (yl == 1) { w[n++] = ppf(l->sh, l->dh, 0); w[n++] = 0xc0c0c0c0; }
  if (xl == 2) tpz(w, &n, l->sw, l->dw);
  if (yl == 2) { tpz(w, &n, l->sh, l->dh); w[n++] = 0xc0c0c0c0; }
  for (k = 0; k < 4; k++) w[n++] = kernel_at;       /* the filter, each PPF */
  w[0] = CTL0_VALID | CTL0_NEXT(n) | 3u << 18 /* fixed alpha */ | 0u << 13 /* XYCBCR */ |
         mode[xc][yc] << 5 | mode[xl][yl] << 8 | FMT_YUV420_3;
  for (k = 1; k < n; k++) dl_wr(at + k, w[k]);
  dl_wr(at, w[0]);
  return n;
}

/* the layers, then the screen over them (its pixels' own alpha), into
   the list at word at (under mx): its length */
/* window k's element at word at: opaque (the alpha fixed, its pixels'
   byte ignored), not scaled, clipped to the screen; its length (0: off
   the screen) */
/* window k's element scaled (a layer's view, mynos-irm1's layer_view): its
   picture sw x sh shown w x h, as a layer's (PPF up, TPZ down: vc4's),
   RGB one channel, the nearest or Mitchell kernel; clipped to the
   screen with its source; its LBM after the layers' and their copies'
   (512 words each); its length (0: off the screen) */
static int window_scaled(unsigned int at, int k)
{
  const struct vl_window * v = &wins[k];
  static const unsigned int mode[3][3] = { { 0, 0, 0 }, { 0, 0, 2 }, { 0, 1, 3 } };
  unsigned int w[24];
  int x = v->x, y = v->y, dw = v->w, dh = v->h, sw = v->sw, sh = v->sh, sx = 0, sy = 0, n = 0, xs, ys, i;
  unsigned long a;
  if (x < 0) { int c = (int)((long long)-x * sw / dw); sx += c; sw -= c; dw += x; x = 0; }
  if (y < 0) { int c = (int)((long long)-y * sh / dh); sy += c; sh -= c; dh += y; y = 0; }
  if (x + dw > SW) { int c = (int)((long long)(x + dw - SW) * sw / dw); sw -= c; dw = SW - x; }
  if (y + dh > SH) { int c = (int)((long long)(y + dh - SH) * sh / dh); sh -= c; dh = SH - y; }
  if (dw <= 0 || dh <= 0 || sw <= 0 || sh <= 0) return 0;
  a = v->phys + (unsigned long)sy * (unsigned long)v->pitch + (unsigned long)sx * 4;
  xs = scaling(sw, dw); ys = scaling(sh, dh);
  w[n++] = 0;
  w[n++] = (unsigned)y << 16 | (unsigned)x;                       /* POS0 */
  w[n++] = (unsigned)(v->alpha >= 255 ? 0xfff : v->alpha <= 0 ? 0 : v->alpha * 0xfff / 255) << 4 |
           (!v->opaque && v->alpha < 255 ? 1u << 28 : 0);         /* CTL2 */
  w[n++] = (unsigned)(dh - 1) << 16 | (unsigned)(dw - 1);         /* POS1: on the screen */
  w[n++] = (unsigned)(sh - 1) << 16 | (unsigned)(sw - 1);         /* POS2: its picture */
  w[n++] = 0xc0c0c0c0;                                            /* context */
  w[n++] = win_upm[k] << 16 | (WIN_HANDLE_FIRST + (unsigned)k) << 10 | (unsigned)((a >> 32) & 0xff);
  w[n++] = (unsigned int)a;
  w[n++] = (unsigned)v->pitch & 0x1ffff;
  w[n++] = win_lbm[k];                                            /* LBM */
  if (xs == 1) w[n++] = ppf(sw, dw, 0);
  if (ys == 1) { w[n++] = ppf(sh, dh, 0); w[n++] = 0xc0c0c0c0; }
  if (xs == 2) tpz(w, &n, sw, dw);
  if (ys == 2) { tpz(w, &n, sh, dh); w[n++] = 0xc0c0c0c0; }
  if (xs == 1 || ys == 1) {           /* (HPPF, VPPF of plane 0, then of plane 1: vc4's order) */
    unsigned int kx = v->filter ? kernel_at : nearest_at, ky = kx;
    int c[16];
    if ((v->kern[0] || v->kern[1]) && kern_room && kused < KSLOTS) {
      if (v->kern[0] && kern_coeffs(v->kern[0], c)) { kx = kslot_at(building, kused, 0); kern_load(kx, c); }
      if (v->kern[1] && kern_coeffs(v->kern[1], c)) { ky = kslot_at(building, kused, 1); kern_load(ky, c); }
      kused++;
    }
    w[n++] = kx; w[n++] = ky; w[n++] = kx; w[n++] = ky;
  }
  w[0] = (screen_el[0] & ~(0x3fu << 24) & ~CTL0_UNITY & ~CTL0_ALPHA_FIXED & ~(0x3fu << 5)) | (v->opaque ? CTL0_ALPHA_FIXED : 0) |
         mode[xs][ys] << 5 | mode[xs][ys] << 8 | CTL0_NEXT(n);
  for (i = 1; i < n; i++) dl_wr(at + (unsigned)i, w[i]);
  dl_wr(at, w[0]);
  return n;
}

static int window_element(unsigned int at, int k)
{
  const struct vl_window * v = &wins[k];
  int x = v->x, y = v->y, w = v->w, h = v->h;
  unsigned long a = v->phys;
  if (v->sw && (v->sw != v->w || v->sh != v->h)) return window_scaled(at, k);
  if (x < 0) { a += (unsigned long)(-x) * 4; w += x; x = 0; }
  if (y < 0) { a += (unsigned long)(-y) * (unsigned long)v->pitch; h += y; y = 0; }
  if (x + w > SW) w = SW - x;
  if (y + h > SH) h = SH - y;
  if (w <= 0 || h <= 0) return 0;
  dl_wr(at + 1, (unsigned)y << 16 | (unsigned)x);                 /* POS0 */
  /* CTL2: its alpha (the element's opacity; mixed with its pixels' own
     unless opaque: bit 28, as Linux's SCALER5_CTL2_ALPHA_MIX) */
  dl_wr(at + 2, (unsigned)(v->alpha >= 255 ? 0xfff : v->alpha <= 0 ? 0 : v->alpha * 0xfff / 255) << 4 |
                (!v->opaque && v->alpha < 255 ? 1u << 28 : 0));
  dl_wr(at + 3, (unsigned)(h - 1) << 16 | (unsigned)(w - 1));     /* its size */
  dl_wr(at + 4, 0xc0c0c0c0);                                      /* context, as Linux seeds it */
  dl_wr(at + 5, win_upm[k] << 16 | (WIN_HANDLE_FIRST + (unsigned)k) << 10 | (unsigned)((a >> 32) & 0xff));
  dl_wr(at + 6, (unsigned int)a);
  dl_wr(at + 7, (unsigned)v->pitch & 0x1ffff);
  /* (opaque: the alpha fixed, said here and not taken from the firmware's
     element, whose mask is NONE on some: the owner's Pi 500, 2026-12-27,
     6000c007; a program's pixels, their alpha 0, were then not shown and
     its window white, mynos-r699. Else the pixels') */
  dl_wr(at, (screen_el[0] & ~(0x3fu << 24) & ~CTL0_ALPHA_FIXED) | (v->opaque ? CTL0_ALPHA_FIXED : 0) | CTL0_NEXT(8));
  {
    static int said;
    if (said < 4) {
      said++;
      mynos_log("displayd: HVS window %d element at %u: %08x %08x %08x %08x %08x %08x %08x %08x (its copy at %lx, screen's %08x %08x; status %08x)\n",
                k, at, dl_rd(at), dl_rd(at + 1), dl_rd(at + 2), dl_rd(at + 3), dl_rd(at + 4), dl_rd(at + 5),
                dl_rd(at + 6), dl_rd(at + 7), a, screen_el[0], screen_el[5], rd(R_STATUS));
    }
  }
  return 8;
}

static unsigned int build_list(unsigned int at, int capture)
{
  unsigned int first = at;
  building = at == lists[0] ? 0 : at == lists[1] ? 1 : 2;
  kused = 0;
  int i, k, done[HVS6_LAYERS] = { 0 };
  /* (not in the capture's: viewers take windows from displayd's copies) */
  for (k = 0; !capture && k < nwins; k++) {
    if (wins[k].phys) at += (unsigned)window_element(at, k);
    i = wins[k].video;
    if (i >= 0 && i < HVS6_LAYERS && layers[i].on && !done[i]) { at += element(at, i, &layers[i]); done[i] = 1; }
  }
  for (i = 0; i < HVS6_LAYERS; i++)
    if (layers[i].on && !done[i]) at += element(at, capture ? HVS6_LAYERS + i : i, &layers[i]);
  for (i = 1; i < 8; i++) dl_wr(at + i, screen_el[i]);
  /* (the capture's screen: its own UPM share and handle, after the
     layers' both lists': 0x40 + 2 * layers * 128 units, handle 1 + 6 *
     layers; its 64 units within the UPM's 1024) */
  if (capture)
    dl_wr(at + 5, (0x40u + 2 * HVS6_LAYERS * 128) << 16 | (1u + 6 * HVS6_LAYERS) << 10 | (screen_el[5] & 0x3ff));
  dl_wr(at, (screen_el[0] & ~(0x3fu << 24) & ~(3u << 18)) | CTL0_NEXT(8));
  dl_wr(at + 8, CTL0_END);
  __asm__ volatile ("dsb sy" : : : "memory");
  return at + 9 - first;
}

/* the layers into the list not on the screen, which the HVS takes at the
   next frame (under mx) */
static void put_list(void)
{
  unsigned int at, next;
  unsigned int snap = asked;
  next = lists[shown ^ 1];
  at = next + build_list(next, 0) - 9;
  wr(R_LPTRS, next);
  shown ^= 1;
  built_before = built; built = snap;
  if (commits < 3) mynos_log("displayd: HVS list %u, %u words\n", next, at + 9 - next);
  commits++;
}

/* puts the layers on the screen when they changed: once the list it gave
   last is the one the HVS shows (the other one free to be written), the
   latest layers (those changed meanwhile, the steps in between skipped) */
static void * lister(void * arg)
{
  (void)arg;
  pthread_mutex_lock(&mx);
  for (;;) {
    unsigned int dl;
    while (!pending) pthread_cond_wait(&wake, &mx);
    if (!ready) { pending = 0; continue; }
    dl = rd(R_DL) & 0xfff;
    if (dl != lists[shown] && dl != firmware_list) {
      pthread_mutex_unlock(&mx);       /* (the last one not taken yet: a frame at most) */
      mynos_sleep(1000);
      pthread_mutex_lock(&mx);
      continue;
    }
    pending = 0;
    put_list();
  }
  return NULL;
}

/* the screen as composed (its layers included) written into memory at
   phys (32-bit ARGB, the alpha 0xff, its rows pitch bytes apart) by the
   MOP, from channel 2 in one-shot mode on a copy of the list (the HVS
   writes a list's context words: the screen's own list not shared). 0
   once written, or -1 (none within 100 ms) */
static int hvs6_capture(unsigned long phys, int pitch)
{
  unsigned int ctrl = 0;
  int t;
  if (!ready) return -1;
  if (!mop && !(mop = mynos_mapPhysical(MOP_PHYS, 1))) return -1;
  pthread_mutex_lock(&mx);
  if (!captures) {
    /* (its share of the composite output buffer: Linux's, 3840 pixels
       from 0, if the firmware left it none) */
    if (!rd(R2_COB)) wr(R2_COB, 3840u << 16);
    mynos_log("displayd: the HVS's writeback: channel 2 (COB %08x), the MOP (control %08x)\n",
              rd(R2_COB), mop[MOP_CTRL / 4]);
  }
  build_list(lists[2], 1);
  wr(R2_CTRL0, 1u << 30);                          /* reset */
  wr(R2_CTRL1, rd(R2_CTRL1) & ~1u);                /* progressive */
  wr(R2_LPTRS, lists[2]);
  wr(R2_CTRL0, 1u << 31 | 1u << 15 /* one-shot */ | (unsigned)(SW - 1) << 16 | (unsigned)(SH - 1));
  mop[MOP_DST_PTR / 4] = (unsigned int)phys;
  mop[MOP_PTR_HIGH / 4] = (unsigned int)(phys >> 32) & 0xff;
  mop[MOP_PITCH / 4] = (unsigned int)pitch;
  mop[MOP_DIM / 4] = (unsigned)(SH - 1) << 16 | (unsigned)(SW - 1);
  __asm__ volatile ("dsb sy" : : : "memory");
  /* go; ARGB8888, every byte written, the alpha forced 0xff */
  mop[MOP_CTRL / 4] = 1u | 0xfu << 16 | 13u << 8 | 1u << 12;
  pthread_mutex_unlock(&mx);
  for (t = 0; t < 100; t++) {
    ctrl = mop[MOP_CTRL / 4];
    if (!(ctrl & 3u)) break;                       /* (neither go nor busy) */
    mynos_sleep(1000);
  }
  if (captures++ < 3)
    mynos_log("displayd: a capture: %s after %d ms (MOP control %08x, progress %08x; channel 2 status %08x)\n",
              ctrl & 3u ? "NOT DONE" : "done", t, ctrl, mop[MOP_PROGRESS / 4], rd(R2_STATUS));
  if (ctrl & 3u) { mop[MOP_CTRL / 4] = 1u << 14; return -1; }   /* (abort) */
  return 0;
}

/* the windows (bottom to top) as elements from the next commit: their UPM
   shares (two lines of each one's pitch, Linux's vc6_upm_size) within the
   UPM's 1024 units, a handle each; else -1, none taken */
static int hvs6_windows(const struct vl_window * ws, int n)
{
  unsigned int at = WIN_UPM_FIRST, k, sizes[HVS6_WINDOWS], words = 9 + 40 * HVS6_LAYERS;
  if (n < 0 || n > HVS6_WINDOWS || !ready) return -1;
  /* (the list's words: 8 a window, a scaled one's up to 20; the layers'
     about 40 each; the screen's 9) */
  for (k = 0; k < (unsigned)n; k++) words += ws[k].sw && (ws[k].sw != ws[k].w || ws[k].sh != ws[k].h) ? 20 : 8;
  if (words > LIST_WORDS) return -1;
  for (k = 0; k < (unsigned)n; k++) {
    unsigned int line = ((unsigned)ws[k].pitch + 62) / 32 * 32;
    sizes[k] = ws[k].phys ? (line * 2 + 255) / 256 : 0;
    if (at + sizes[k] > 1024) return -1;
    at += sizes[k];
  }
  pthread_mutex_lock(&mx);
  for (at = WIN_UPM_FIRST, k = 0; k < (unsigned)n; k++) { wins[k] = ws[k]; win_upm[k] = at; at += sizes[k]; }
  {                                      /* (the scaled ones' LBM, 512 words each, after the layers' and their copies') */
    unsigned int lbm = 2 * HVS6_LAYERS * 256;
    for (k = 0; k < (unsigned)n; k++)
      if (ws[k].sw && (ws[k].sw != ws[k].w || ws[k].sh != ws[k].h)) { win_lbm[k] = lbm; lbm += 512; }
  }
  nwins = n;
  pthread_mutex_unlock(&mx);
  return 0;
}

void hvs6_commit(void)
{
  if (!ready) return;
  pthread_mutex_lock(&mx);
  if (!started) {
    pthread_t t;
    started = pthread_create(&t, NULL, lister, NULL) == 0;
  }
  asked++;
  pending = 1;
  pthread_cond_signal(&wake);
  pthread_mutex_unlock(&mx);
}

/* the latest commit whose list the HVS shows: the one given last once
   it took it, else the one before (with the firmware's back: all) */
static unsigned int hvs6_shown(unsigned int * n)
{
  unsigned int r, dl;
  pthread_mutex_lock(&mx);
  dl = rd(R_DL) & 0xfff;
  r = !ready || dl == firmware_list ? asked : dl == lists[shown] ? built : built_before;
  *n = asked;
  pthread_mutex_unlock(&mx);
  return r;
}

void hvs6_release(void)
{
  int t;
  nwins = 0;
  if (!ready) return;
  pthread_mutex_lock(&mx);
  pending = 0;
  ready = 0;
  wr(R_LPTRS, firmware_list);
  pthread_mutex_unlock(&mx);
  for (t = 0; t < 40 && (rd(R_DL) & 0xfff) != firmware_list; t++) mynos_sleep(1000);
  memset(layers, 0, sizeof layers);
}

#else

int hvs6_init(unsigned long fb_phys, int w, int h) { (void)fb_phys; (void)w; (void)h; return -1; }
int hvs6_init_own(unsigned long fb_phys, int w, int h) { (void)fb_phys; (void)w; (void)h; return -1; }
int hvs6_ready(void) { return 0; }
void hvs6_layer(int i, const struct hvs6_picture * p, int sx, int sy, int sw, int sh,
                int dx, int dy, int dw, int dh)
{ (void)i; (void)p; (void)sx; (void)sy; (void)sw; (void)sh; (void)dx; (void)dy; (void)dw; (void)dh; }
void hvs6_commit(void) { }
void hvs6_release(void) { }

#endif
