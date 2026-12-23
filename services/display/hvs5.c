/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The Pi 4's HVS (BCM2711, Linux's VC4_GEN_5: vc4_plane_mode_set's
   gen-5 branch, vc4_hvs.c, vc4_regs.h SCALER5_*), for displayd's video
   layers (hvs5.h, vlayer.h, mynos-0fhx). As hvs6.c on the Pi 5, but:

   - the HVS at 0xFE400000 (the soc's ranges), its list memory at +0x4000,
     4096 words; registers per channel: DISPCTRLx (sizes, not minus 1),
     DISPLISTx (the list pointer), DISPLACTx (the list the HVS took);
   - the channel feeding HDMI 0 not fixed: DISPEOLN's bits 31:30 (pixel
     valve 2), HDMI 1's DISPDITHER's (only read, never written);
   - an element's alpha mode in its CTL2 word (bits 31:30, per pixel 0);
   - no fetch buffer (UPM): pointers are 32-bit bus addresses, RAM below
     1 GB through its 0xC0000000 alias (the soc's dma-ranges);
   - the colour conversion three words in each YUV element (Linux's
     colorspace_coeffs), no tables to load;
   - the line buffer (LBM) a pool of 61440 words, each layer a slot of
     its own at its top; positions' sizes not minus 1.

   Read on the owner's Pi 400 (2026-12-16): HDMI 0 fed by channel 1
   (DISPEOLN 0x4000c000); DISPLACT holds the list's start (as DISPLIST);
   the firmware's screen element SCALED (its framebuffer, 640 x 400 for
   the console, enlarged to the display's 1280 x 800: 15 words, its
   pointer word 6, an LBM word, two PPFs, its filter at list word 0xff4,
   the top of the list memory, its LBM at 0xa800). So: displayd's lists
   below the firmware's filter (0xd00, 0xe00), the layers' LBM slots at
   the bottom (checked against the firmware's), and the layers placed in
   the display's coordinates (the framebuffer's scaled as the screen's
   element scales it). */

#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <pthread.h>
#include <mynos.h>
#include "hvs5.h"
#include "vlayer.h"

#ifdef __aarch64__

#define HVS_PHYS      0xFE400000UL
#define HVS_PAGES     8
#define R_DISPCTRL    0x00             /* bit 31: the HVS on */
#define R_DISPID      0x08
#define R_DISPDITHER  0x14             /* bits 31:30: HDMI 1's channel */
#define R_DISPEOLN    0x18             /* bits 31:30: HDMI 0's channel (3: none) */
#define R_LIST(c)     (0x20 + 4 * (c))
#define R_LACT(c)     (0x30 + 4 * (c))
#define R_CTRL(c)     (0x40 + 0x10 * (c))
#define R_BKGND(c)    (0x44 + 0x10 * (c))
#define R_STAT(c)     (0x48 + 0x10 * (c))
#define R_DISPECTRL   0x0c             /* bit 31: output 2 (the TXP) from channel 1, else 2 */
#define R_DISPBASE(c) (0x4c + 0x10 * (c)) /* a channel's share of the COB: top << 16 | base */
/* the writeback (Linux's vc4_txp.c, bcm2835_txp_data: the transposer, fed
   by channel 2 through output 2) */
#define TXP_PHYS      0xFE004000UL
#define TXP_DST_PTR   0x00
#define TXP_PITCH     0x04
#define TXP_DIM       0x08             /* h << 16 | w */
#define TXP_CTRL      0x0c
#define LBM_CAPTURE   8192             /* a layer's copy's, in its slot's upper half: 2048 pixels wide */
#define DLIST         0x4000           /* the list memory, in bytes */
#define DLIST_WORDS   4096

#define CTL0_END      (1u << 31)
#define CTL0_VALID    (1u << 30)
#define CTL0_SIZE(w)  (((w) >> 24) & 0x3f)
#define CTL0_NEXT(n)  ((unsigned)(n) << 24)
#define CTL0_UNITY    (1u << 15)
#define FMT_RGBA8888  7
#define FMT_YUV420_3  8

#define LIST_WORDS    0x100            /* each of displayd's two lists */
#define KERNEL_WORDS  11
#define FW_MAX        64               /* the firmware's list, kept */
#define LBM_WORDS     61440            /* the line buffer: 60K words of 4 pixels */
#define LBM_SLOT      16384            /* a layer's: 4096 pixels wide at most, from 0 */
#define LISTS_AT      0xd00            /* displayd's two lists: below the firmware's filter */
#define BUS(p)        (0xC0000000u | (unsigned)(p))

static volatile unsigned int * hvs;
static int ready, chan;
static unsigned int fw[FW_MAX];        /* the firmware's list, its screen's CTL2 changed */
static int nfw, screen_at;
static unsigned int firmware_list, bkgnd;
/* displayd's lists: three where they fit (a commit while the last list
   is not taken yet builds into the third and replaces it: shown at the
   next frame; with two it waited for that frame, then one more: a
   video's 25 shows a second put the frames' presents two scans late,
   35 ms on the Pi 400, 2026-12-21), else two. cur: the one given last;
   seq: the commit each one shows */
static unsigned int lists[3], kernel_at, nlists = 2, seq[3];
static int cur = -1;
static volatile unsigned int * txp;
/* the windows and the desktop as elements (mynos-6acg), bottom to top,
   each like the firmware's screen element: unscaled, or scaled as it is
   (its scaling words copied: the screen's ratio), with LBM of its own */
#define HVS5_WINDOWS 16
static struct vl_window wins[HVS5_WINDOWS];
static unsigned int win_lbm[HVS5_WINDOWS];
static int nwins;
static int captures, capture_off;             /* capture_off: refused for good (logged once) */
#define CAPTURE_AT    0xf00                   /* the capture's list: below the firmware's filter */
#define CAPTURE_WORDS 0xf4
static int SW, SH;                     /* the display's size (the channel's) */
static int FW, FH;                     /* the framebuffer's, and where the screen's element shows it */
static int el_x, el_y, el_w, el_h;
static unsigned int commits;
static pthread_mutex_t mx = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static int pending, started;
/* the commits asked, and the asked ones the list given last (and the one
   before it) shows (mynos-vpe1) */
static unsigned int asked;

static struct layer {
  int on;
  struct vl_picture p;
  int sx, sy, sw, sh, dx, dy, dw, dh;
} layers[VL_LAYERS];

static unsigned int rd(unsigned int off) { return hvs[off / 4]; }
static void wr(unsigned int off, unsigned int v) { hvs[off / 4] = v; }
static unsigned int dl_rd(unsigned int word) { return hvs[(DLIST / 4) + word]; }
static void dl_wr(unsigned int word, unsigned int v) { hvs[(DLIST / 4) + word] = v; }

/* the colour conversion, three words a YUV element (Linux's
   colorspace_coeffs): BT.601, 709, 2020 limited range, then full range */
static const unsigned int csc[6][3] = {
  { 0x00f00000, 0xe73304a8, 0x00066604 },
  { 0x00f00000, 0xf27784a8, 0x00072e1d },
  { 0x00f00000, 0xf43594a8, 0x0006b624 },
  { 0x00000000, 0xea349400, 0x00059dc6 },
  { 0x00000000, 0xf4388400, 0x00064ddb },
  { 0x00000000, 0xf5b6d400, 0x0005e5e2 },
};

/* the scaling filter: Linux's Mitchell-Netravali B = C = 1/3 */
#define KW(a, b, c) (((unsigned)(a) & 0x1ff) | ((unsigned)(b) & 0x1ff) << 9 | ((unsigned)(c) & 0x1ff) << 18)
static const unsigned int mitchell[6] = {
  KW(0, -2, -6), KW(-8, -10, -8), KW(-3, 2, 18), KW(50, 82, 119), KW(155, 187, 213), KW(227, 227, 0)
};

/* ---- scaled layers as elements (mynos-sare): written from hvs6's
   (window_scaled, its kernels: mynos-irm1, mynos-3ihu) and Linux's gen 5
   (vc4_plane_mode_set); checked on a Pi 400 (2026-12-20, the HVS's
   output captured: tests/viewer's layer_view and layer_kernel as on a
   Pi 500). On by default; /home/user/hvs5noscale at displayd's start:
   refused, displayd scales them. ---- */
static int scale_on;
/* the nearest pixel (Linux's nearest_neighbour kernel) */
static const unsigned int nearest[6] = {
  KW(0, 0, 0), KW(0, 0, 0), KW(0, 0, 1), KW(1, 1, 1), KW(255, 255, 255), KW(255, 255, 0)
};
static unsigned int nearest_at;
/* the layers' own kernels, as hvs6's: for each of the two lists, KSLOTS
   windows' two (across, down), 16 words apart below the nearest kernel;
   only a kernel whose taps add up to one at every phase (the HVS
   normalises, seen on hvs6), each coefficient in its 9 bits */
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
  for (i = 0; i < 16; i++) { all[i] = c[i]; all[31 - i] = c[i]; }
  for (p = 0; p < 8; p++) {
    v = all[p] + all[p + 8] + all[p + 16] + all[p + 24];
    if (v < 16) return 0;                /* (normalised by the HVS: a sum near 0 cannot be) */
  }
  return 1;
}
static int hvs5_kernel_ok(const int * f)
{
  int c[16];
  return scale_on && kern_room && kern_coeffs(f, c);
}
static void kern_load(unsigned int at, const int * c)
{
  unsigned int w[6], i;
  for (i = 0; i < 5; i++) w[i] = KW(c[3 * i], c[3 * i + 1], c[3 * i + 2]);
  w[5] = KW(c[15], c[15], 0);
  for (i = 0; i < KERNEL_WORDS; i++) dl_wr(at + i, w[i < 6 ? i : 10 - i]);
}

static void hvs5_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                       int dx, int dy, int dw, int dh);
static void hvs5_commit(void);
static void hvs5_release(void);
static int hvs5_capture(unsigned long phys, int pitch);
static int hvs5_windows(const struct vl_window * ws, int n);
static unsigned int hvs5_shown(unsigned int * n);
static const struct vl_ops ops = { "the Pi 4's HVS", VL_I420, hvs5_layer, hvs5_commit, hvs5_release, hvs5_capture,
                                   0, hvs5_windows, hvs5_shown, NULL, 0, 1, hvs5_kernel_ok, 1 };

int hvs5_output(int * w, int * h)
{
  unsigned int ctrl;
  int c;
  if ((mynos_piDevices() & (MYNOS_PI_PCIE | MYNOS_PI_RP1)) != MYNOS_PI_PCIE) return -1;
  if (!hvs && !(hvs = mynos_mapPhysical(HVS_PHYS, HVS_PAGES))) return -1;
  if (!(rd(R_DISPCTRL) & (1u << 31))) return -1;
  c = (int)(rd(R_DISPEOLN) >> 30);
  if (c == 3) c = (int)(rd(R_DISPDITHER) >> 30);
  if (c == 3) return -1;
  ctrl = rd(R_CTRL(c));
  if (!(ctrl & (1u << 31))) return -1;
  *w = (int)((ctrl >> 16) & 0x1fff);
  *h = (int)(ctrl & 0x1fff);
  return *w > 0 && *h > 0 ? 0 : -1;
}

int hvs5_init(unsigned long fb_phys, int w, int h)
{
  unsigned int ctrl, list, at, el0, i;
  int k;
  if (ready) return 0;
  if ((mynos_piDevices() & (MYNOS_PI_PCIE | MYNOS_PI_RP1)) != MYNOS_PI_PCIE) return -1;
  if (!hvs && !(hvs = mynos_mapPhysical(HVS_PHYS, HVS_PAGES))) {
    mynos_log("displayd: no HVS mapped: no layers\n");
    return -1;
  }
  if (!(rd(R_DISPCTRL) & (1u << 31))) {
    mynos_log("displayd: the HVS is off: no layers\n");
    return -1;
  }
  /* the channel feeding HDMI 0, else HDMI 1 (the firmware's choice) */
  chan = (int)(rd(R_DISPEOLN) >> 30);
  if (chan == 3) chan = (int)(rd(R_DISPDITHER) >> 30);
  if (chan == 3) {
    mynos_log("displayd: the HVS feeds no HDMI: no layers\n");
    return -1;
  }
  ctrl = rd(R_CTRL(chan));
  if (!(ctrl & (1u << 31))) {
    mynos_log("displayd: the HVS's channel %d is off (%08x): no layers\n", chan, ctrl);
    return -1;
  }
  /* the firmware's list, its screen found: RGBA8888, the framebuffer's
     address (whatever its bus alias). A new framebuffer (the session's,
     just asked) gets a new list from the firmware within a frame or two
     (seen on a Pi 400: 0x664 the console's, then 0x994): awaited */
  for (k = 0; k < 30; k++) {
    if (k) mynos_sleep(10000);
    list = rd(R_LIST(chan)) & 0xfff;
    nfw = 0;
    screen_at = -1;
    for (at = list; nfw < FW_MAX - 1 && at < DLIST_WORDS; ) {
      unsigned int n;
      el0 = dl_rd(at);
      if (el0 & CTL0_END) break;
      n = CTL0_SIZE(el0);
      if (!(el0 & CTL0_VALID) || n == 0 || nfw + (int)n >= FW_MAX) { nfw = 0; break; }
      /* (unity: its pointer word 5; scaled, with POS1: word 6) */
      if ((el0 & 0x1f) == FMT_RGBA8888 && n >= 8 && screen_at < 0 &&
          (dl_rd(at + ((el0 & CTL0_UNITY) ? 5 : 6)) & 0x3fffffff) == (fb_phys & 0x3fffffff))
        screen_at = nfw;
      for (i = 0; i < n; i++) fw[nfw + i] = dl_rd(at + i);
      nfw += (int)n;
      at += n;
    }
    if (screen_at >= 0) break;
  }
  if (screen_at < 0 || nfw == 0 || list + (unsigned)nfw + 1 >= LISTS_AT - 16) {
    mynos_log("displayd: the HVS's list (at %u) does not show the screen as expected: no layers\n", list);
    return -1;
  }
  /* where the screen's element shows the framebuffer (scaled or not) */
  FW = w; FH = h;
  el_x = (int)(fw[screen_at + 1] & 0x3fff); el_y = (int)((fw[screen_at + 1] >> 16) & 0xfff);
  if (fw[screen_at] & CTL0_UNITY) { el_w = w; el_h = h; }
  else { el_w = (int)(fw[screen_at + 3] & 0x1fff); el_h = (int)((fw[screen_at + 3] >> 16) & 0x1fff); }
  /* the firmware's own LBM (a scaled screen's: the word after its pitch)
     not under the layers' slots */
  if (!(fw[screen_at] & CTL0_UNITY)) {
    unsigned int fl = fw[screen_at + 9];
    mynos_log("displayd: the firmware's screen scaled (%dx%d as %dx%d): its line buffer from %u\n", w, h, el_w, el_h, fl);
    if (fl < (unsigned)(VL_LAYERS * LBM_SLOT)) {
      mynos_log("displayd: the firmware's screen uses the HVS's line buffer at %u: no layers\n", fl);
      return -1;
    }
  }
  /* the screen: its pixels' own alpha (straight: the holes' 0 alpha shows
     what is under them), its plane alpha kept */
  fw[screen_at + 2] &= ~(0xfu << 28);
  firmware_list = list;
  lists[0] = LISTS_AT;
  lists[1] = LISTS_AT + LIST_WORDS;
  lists[2] = LISTS_AT - LIST_WORDS;
  nlists = list + (unsigned)nfw + 1 + 16 < lists[2] ? 3 : 2;
  kernel_at = lists[nlists == 3 ? 2 : 0] - 16;
  for (k = 0; k < KERNEL_WORDS; k++) dl_wr(kernel_at + k, mitchell[k < 6 ? k : 10 - k]);
  nearest_at = kernel_at - 16;
  for (k = 0; k < KERNEL_WORDS; k++) dl_wr(nearest_at + k, nearest[k < 6 ? k : 10 - k]);
  kern_room = kslot_at(nlists - 1, KSLOTS - 1, 1) > list + (unsigned)nfw + 16;
  {
    struct stat st;
    scale_on = stat("/home/user/hvs5noscale", &st) != 0;
    if (!scale_on) mynos_log("displayd: the Pi 4's HVS scales no layers (/home/user/hvs5noscale): displayd does\n");
  }
  /* where the screen has alpha 0 and no layer: black (the background
     fill, as Linux always sets it); given back at the end */
  bkgnd = rd(R_BKGND(chan));
  wr(R_BKGND(chan), (bkgnd & ~(0xe0ffffffu)) | 1u << 24);
  SW = (int)((ctrl >> 16) & 0x1fff); SH = (int)(ctrl & 0x1fff);
  memset(layers, 0, sizeof layers);
  cur = -1;
  ready = 1;
  vl_use(&ops);
  mynos_log("displayd: the HVS (Pi 4, id %x, channel %d, %dx%d, the screen %dx%d at %d,%d as %dx%d): %d layers under it, %u lists at %u, %u%s (the firmware's at %u)\n",
            rd(R_DISPID), chan, SW, SH, w, h, el_x, el_y, el_w, el_h, VL_LAYERS, nlists, lists[0], lists[1],
            nlists == 3 ? " and below" : "", list);
  return 0;
}

/* the layers as the capture composes them: in the framebuffer's
   coordinates (channel 2 at its size, the screen not scaled) */
static struct layer cap[VL_LAYERS];

static void set_capture(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                        int dx, int dy, int dw, int dh)
{
  struct layer * l = &cap[i];
  l->on = 0;
  if (dx < 0) { int c = (int)((long long)-dx * sw / dw); sx += c; sw -= c; dw += dx; dx = 0; }
  if (dy < 0) { int c = (int)((long long)-dy * sh / dh); sy += c; sh -= c; dh += dy; dy = 0; }
  if (dx + dw > FW) { int c = (int)((long long)(dx + dw - FW) * sw / dw); sw -= c; dw = FW - dx; }
  if (dy + dh > FH) { int c = (int)((long long)(dy + dh - FH) * sh / dh); sh -= c; dh = FH - dy; }
  if (sw < 2 || sh < 2 || dw < 1 || dh < 1 || sw > 4096) return;
  l->p = *p;
  l->sx = sx & ~1; l->sy = sy & ~1; l->sw = sw & ~1; l->sh = sh & ~1;
  l->dx = dx; l->dy = dy; l->dw = dw; l->dh = dh;
  l->on = 1;
}

static void set_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                      int dx, int dy, int dw, int dh)
{
  struct layer * l = &layers[i];
  int k;
  l->on = 0;
  cap[i].on = 0;
  if (!p || sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return;
  /* (its memory below 1 GB, which the HVS reaches) */
  for (k = 0; k < 3; k++)
    if (p->plane[k] + (unsigned long)p->pitch[k] * (unsigned long)p->height >= 0x40000000UL) {
      mynos_log("displayd: a video's pictures above 1 GB: not shown by the HVS\n");
      return;
    }
  set_capture(i, p, sx, sy, sw, sh, dx, dy, dw, dh);
  /* the framebuffer's rectangle in the display's coordinates (as the
     screen's element scales it) */
  {
    int x1 = dx + dw, y1 = dy + dh;
    dx = el_x + (int)((long long)dx * el_w / FW); dy = el_y + (int)((long long)dy * el_h / FH);
    dw = el_x + (int)((long long)x1 * el_w / FW) - dx; dh = el_y + (int)((long long)y1 * el_h / FH) - dy;
    if (dw <= 0 || dh <= 0) return;
  }
  if (dx < 0) { int c = (int)((long long)-dx * sw / dw); sx += c; sw -= c; dw += dx; dx = 0; }
  if (dy < 0) { int c = (int)((long long)-dy * sh / dh); sy += c; sh -= c; dh += dy; dy = 0; }
  if (dx + dw > SW) { int c = (int)((long long)(dx + dw - SW) * sw / dw); sw -= c; dw = SW - dx; }
  if (dy + dh > SH) { int c = (int)((long long)(dy + dh - SH) * sh / dh); sh -= c; dh = SH - dy; }
  if (sw < 2 || sh < 2 || dw < 1 || dh < 1 || sw > 4096) return;
  l->p = *p;
  l->sx = sx & ~1; l->sy = sy & ~1; l->sw = sw & ~1; l->sh = sh & ~1;
  l->dx = dx; l->dy = dy; l->dw = dw; l->dh = dh;
  l->on = 1;
}

static void hvs5_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh,
                       int dx, int dy, int dw, int dh)
{
  if (i < 0 || i >= VL_LAYERS) return;
  pthread_mutex_lock(&mx);
  set_layer(i, p, sx, sy, sw, sh, dx, dy, dw, dh);
  pthread_mutex_unlock(&mx);
}

/* a scaling's mode (vc4_get_scaling_mode): 1 PPF, 2 TPZ (a YUV layer's
   channels always scaled, 1:1 by the PPF too, as hvs6's) */
static int scaling(int src, int dst) { return 3 * dst >= 2 * src ? 1 : 2; }

/* a PPF's word (vc4_write_ppf) */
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
  w[(*n)++] = (scale << 8) & 0x1fffff00u;
  w[(*n)++] = recip & 0xffff;
}

/* layer [i]'s element at word [at] (vc4_plane_mode_set, gen 5): its
   length in words */
static int element(unsigned int at, int i, unsigned int lbm, struct layer * l)
{
  unsigned int w[40];
  int n = 0, k, xl = scaling(l->sw, l->dw), yl = scaling(l->sh, l->dh),
      xc = scaling(l->sw / 2, l->dw), yc = scaling(l->sh / 2, l->dh);
  static const unsigned int mode[3][3] = { { 0, 0, 0 }, { 0, 0, 2 }, { 0, 1, 3 } };
  unsigned long off[3];
  off[0] = l->p.plane[0] + (unsigned long)l->sy * l->p.pitch[0] + l->sx;
  off[1] = l->p.plane[1] + (unsigned long)(l->sy / 2) * l->p.pitch[1] + l->sx / 2;
  off[2] = l->p.plane[2] + (unsigned long)(l->sy / 2) * l->p.pitch[2] + l->sx / 2;
  w[n++] = 0;                                      /* control 0: below */
  w[n++] = (unsigned)l->dy << 16 | (unsigned)l->dx;              /* POS0 */
  w[n++] = 1u << 30 | 0xfffu << 4;                 /* CTL2: fixed alpha, opaque */
  w[n++] = (unsigned)l->dh << 16 | (unsigned)l->dw;              /* POS1: the scaled size */
  w[n++] = (unsigned)l->sh << 16 | (unsigned)l->sw;              /* POS2: the source's */
  w[n++] = 0xc0c0c0c0;                             /* POS3: context */
  for (k = 0; k < 3; k++) w[n++] = BUS(off[k]);    /* Y, Cb, Cr */
  for (k = 0; k < 3; k++) w[n++] = 0xc0c0c0c0;     /* their contexts */
  for (k = 0; k < 3; k++) w[n++] = (unsigned)l->p.pitch[k] & 0xffff;
  {
    int c = l->p.colours >= 0 && l->p.colours < 6 ? l->p.colours : 0;
    for (k = 0; k < 3; k++) w[n++] = csc[c][k];
  }
  (void)i;
  w[n++] = lbm;                                    /* LBM: the layer's slot (the firmware's above) */
  if (xc == 1) w[n++] = ppf(l->sw / 2, l->dw, 1);   /* channel 0, the chroma */
  if (yc == 1) { w[n++] = ppf(l->sh / 2, l->dh, 1); w[n++] = 0xc0c0c0c0; }
  if (xc == 2) tpz(w, &n, l->sw / 2, l->dw);
  if (yc == 2) { tpz(w, &n, l->sh / 2, l->dh); w[n++] = 0xc0c0c0c0; }
  if (xl == 1) w[n++] = ppf(l->sw, l->dw, 0);       /* channel 1, Y */
  if (yl == 1) { w[n++] = ppf(l->sh, l->dh, 0); w[n++] = 0xc0c0c0c0; }
  if (xl == 2) tpz(w, &n, l->sw, l->dw);
  if (yl == 2) { tpz(w, &n, l->sh, l->dh); w[n++] = 0xc0c0c0c0; }
  if (xc == 1 || yc == 1 || xl == 1 || yl == 1)    /* the filter, each PPF (Linux: if any) */
    for (k = 0; k < 4; k++) w[n++] = kernel_at & 0x3fff;
  w[0] = CTL0_VALID | CTL0_NEXT(n) | 0u << 13 /* XYCBCR */ | 1u << 12 | 1u << 11 /* expand */ |
         mode[xc][yc] << 5 | mode[xl][yl] << 8 | FMT_YUV420_3;
  for (k = 1; k < n; k++) dl_wr(at + k, w[k]);
  dl_wr(at, w[0]);
  return n;
}

/* the screen element's words (unscaled: 8; scaled: the firmware's) */
static int screen_words(void) { return (fw[screen_at] & CTL0_UNITY) ? 8 : (int)CTL0_SIZE(fw[screen_at]); }

/* the LBM a scaled window of w pixels needs (RGB, PPF: 16 bytes a pixel of
   a line, 4 pixels a word, 128 bytes aligned) */
static unsigned int win_lbm_need(int w) { return ((unsigned)w * 16 + 127) / 128 * 32; }

/* window k's element at word at, as the screen's (its position and size
   in the framebuffer's coordinates, scaled as the screen is); its length
   (0: off the screen) */
static int window_scaled(unsigned int at, int k);

static int window_element(unsigned int at, int k)
{
  const struct vl_window * v = &wins[k];
  const unsigned int * e = &fw[screen_at];
  int x = v->x, y = v->y, w = v->w, h = v->h, n, i, dx, dy, dw, dh;
  unsigned int ctl2;
  unsigned long a = v->phys;
  if (v->sw && (v->sw != v->w || v->sh != v->h)) return window_scaled(at, k);
  if (x < 0) { a += (unsigned long)(-x) * 4; w += x; x = 0; }
  if (y < 0) { a += (unsigned long)(-y) * (unsigned long)v->pitch; h += y; y = 0; }
  if (x + w > FW) w = FW - x;
  if (y + h > FH) h = FH - y;
  if (w <= 0 || h <= 0) return 0;
  /* (opaque: the alpha fixed, 0xfff; else the pixels', as the screen's) */
  {
    /* (its opacity: the alpha in bits 15:4; an opaque one's fixed, else
       mixed with its pixels' own, bit 28) */
    unsigned int a12 = (unsigned)(v->alpha >= 255 ? 0xfff : v->alpha <= 0 ? 0 : v->alpha * 0xfff / 255);
    ctl2 = v->opaque ? (e[2] & ~(0xfu << 28) & ~(0xfffu << 4)) | 1u << 30 | a12 << 4
         : v->alpha < 255 ? (e[2] & ~(0xfffu << 4)) | 1u << 28 | a12 << 4 : e[2];
  }
  dx = el_x + (int)((long long)x * el_w / FW); dy = el_y + (int)((long long)y * el_h / FH);
  dw = el_x + (int)((long long)(x + w) * el_w / FW) - dx; dh = el_y + (int)((long long)(y + h) * el_h / FH) - dy;
  if (e[0] & CTL0_UNITY) {
    dl_wr(at + 1, (e[1] & ~0x0fff3fffu) | (unsigned)dy << 16 | (unsigned)dx);
    dl_wr(at + 2, ctl2);
    dl_wr(at + 3, (unsigned)h << 16 | (unsigned)w);
    dl_wr(at + 4, 0xc0c0c0c0);
    dl_wr(at + 5, BUS(a));
    dl_wr(at + 6, e[6]);
    dl_wr(at + 7, (unsigned)v->pitch & 0xffff);
    dl_wr(at, (e[0] & ~(0x3fu << 24)) | CTL0_NEXT(8));
    return 8;
  }
  n = (int)CTL0_SIZE(e[0]);
  for (i = 1; i < n; i++) dl_wr(at + (unsigned)i, e[i]);
  dl_wr(at + 1, (e[1] & ~0x0fff3fffu) | (unsigned)dy << 16 | (unsigned)dx);
  dl_wr(at + 3, (e[3] & ~0x1fff1fffu) | (unsigned)dh << 16 | (unsigned)dw);
  dl_wr(at + 4, (e[4] & ~0x1fff1fffu) | (unsigned)h << 16 | (unsigned)w);
  dl_wr(at + 5, 0xc0c0c0c0);
  dl_wr(at + 6, BUS(a));
  dl_wr(at + 7, 0xc0c0c0c0);
  dl_wr(at + 8, (e[8] & ~0xffffu) | ((unsigned)v->pitch & 0xffff));
  dl_wr(at + 9, win_lbm[k]);
  dl_wr(at + 2, ctl2);
  dl_wr(at, e[0]);
  return n;
}

/* window k's element scaled (a layer's view: its picture sw x sh shown
   w x h in the framebuffer's coordinates, then as the screen is), gen 5:
   CTL0, POS0, CTL2, POS1 (on the display), POS2 (its picture), context,
   pointer, its context, pitch, LBM, the PPF or TPZ words across then
   down, the four kernels (HPPF, VPPF of plane 0 then 1); clipped to the
   framebuffer with its source; its length (0: off the screen) */
static int window_scaled(unsigned int at, int k)
{
  const struct vl_window * v = &wins[k];
  const unsigned int * e = &fw[screen_at];
  static const unsigned int mode[3][3] = { { 0, 0, 0 }, { 0, 0, 2 }, { 0, 1, 3 } };
  unsigned int w[24], a12, ctl2, pw;
  int x = v->x, y = v->y, fw_ = v->w, fh_ = v->h, sw = v->sw, sh = v->sh, sx = 0, sy = 0, n = 0, xs, ys, i;
  int dx, dy, dw, dh;
  unsigned long a;
  if (x < 0) { int c = (int)((long long)-x * sw / fw_); sx += c; sw -= c; fw_ += x; x = 0; }
  if (y < 0) { int c = (int)((long long)-y * sh / fh_); sy += c; sh -= c; fh_ += y; y = 0; }
  if (x + fw_ > FW) { int c = (int)((long long)(x + fw_ - FW) * sw / fw_); sw -= c; fw_ = FW - x; }
  if (y + fh_ > FH) { int c = (int)((long long)(y + fh_ - FH) * sh / fh_); sh -= c; fh_ = FH - y; }
  if (fw_ <= 0 || fh_ <= 0 || sw <= 0 || sh <= 0) return 0;
  /* (on the display: as the screen's element shows the framebuffer) */
  dx = el_x + (int)((long long)x * el_w / FW); dy = el_y + (int)((long long)y * el_h / FH);
  dw = el_x + (int)((long long)(x + fw_) * el_w / FW) - dx; dh = el_y + (int)((long long)(y + fh_) * el_h / FH) - dy;
  if (dw <= 0 || dh <= 0) return 0;
  a = v->phys + (unsigned long)sy * (unsigned long)v->pitch + (unsigned long)sx * 4;
  xs = scaling(sw, dw); ys = scaling(sh, dh);
  a12 = (unsigned)(v->alpha >= 255 ? 0xfff : v->alpha <= 0 ? 0 : v->alpha * 0xfff / 255);
  ctl2 = v->opaque ? (e[2] & ~(0xfu << 28) & ~(0xfffu << 4)) | 1u << 30 | a12 << 4
       : v->alpha < 255 ? (e[2] & ~(0xfffu << 4)) | 1u << 28 | a12 << 4 : e[2];
  pw = (e[0] & CTL0_UNITY) ? e[7] : e[8];        /* (the screen's pitch word: its other bits kept) */
  w[n++] = 0;
  w[n++] = (unsigned)dy << 16 | (unsigned)dx;                     /* POS0 */
  w[n++] = ctl2;                                                  /* CTL2 */
  w[n++] = (unsigned)dh << 16 | (unsigned)dw;                     /* POS1: on the display */
  w[n++] = (unsigned)sh << 16 | (unsigned)sw;                     /* POS2: its picture */
  w[n++] = 0xc0c0c0c0;                                            /* context */
  w[n++] = BUS(a);
  w[n++] = 0xc0c0c0c0;
  w[n++] = (pw & ~0xffffu) | ((unsigned)v->pitch & 0xffff);
  w[n++] = win_lbm[k];                                            /* LBM */
  if (xs == 1) w[n++] = ppf(sw, dw, 0);
  if (ys == 1) { w[n++] = ppf(sh, dh, 0); w[n++] = 0xc0c0c0c0; }
  if (xs == 2) tpz(w, &n, sw, dw);
  if (ys == 2) { tpz(w, &n, sh, dh); w[n++] = 0xc0c0c0c0; }
  if (xs == 1 || ys == 1) {
    unsigned int kx = v->filter ? kernel_at : nearest_at, ky = kx;
    int c[16];
    if ((v->kern[0] || v->kern[1]) && kern_room && kused < KSLOTS) {
      if (v->kern[0] && kern_coeffs(v->kern[0], c)) { kx = kslot_at(building, kused, 0); kern_load(kx, c); }
      if (v->kern[1] && kern_coeffs(v->kern[1], c)) { ky = kslot_at(building, kused, 1); kern_load(ky, c); }
      kused++;
    }
    w[n++] = kx & 0x3fff; w[n++] = ky & 0x3fff; w[n++] = kx & 0x3fff; w[n++] = ky & 0x3fff;
  }
  w[0] = (e[0] & ~(0x3fu << 24) & ~CTL0_UNITY & ~(0x3fu << 5)) | mode[xs][ys] << 5 | mode[xs][ys] << 8 | CTL0_NEXT(n);
  for (i = 1; i < n; i++) dl_wr(at + (unsigned)i, w[i]);
  dl_wr(at, w[0]);
  return n;
}

/* the windows (bottom to top) as elements from the next commit: within
   the list's words and the LBM (a scaled screen's: above the layers'
   slots, beside the firmware's); else -1, none taken */
static int hvs5_windows(const struct vl_window * ws, int n)
{
  unsigned int words = 0, k, lbm[HVS5_WINDOWS], lo = VL_LAYERS * LBM_SLOT, fl = 0, fend = 0;
  int scaled;
  if (n < 0 || n > HVS5_WINDOWS || !ready) return -1;
  /* (a scaled layer: as an element of its own (mynos-sare), unless
     /home/user/hvs5noscale: refused, displayd scales it) */
  for (k = 0; k < (unsigned)n; k++)
    if (!scale_on && ws[k].sw && (ws[k].sw != ws[k].w || ws[k].sh != ws[k].h)) return -1;
  scaled = !(fw[screen_at] & CTL0_UNITY);
  /* (the firmware's scaled screen: its line buffer from fl, as wide as
     the wider of the picture and the display, kept clear) */
  if (scaled) { fl = fw[screen_at + 9]; fend = fl + win_lbm_need(FW > el_w ? FW : el_w); }
  for (k = 0; k < (unsigned)n; k++) {
    int own = ws[k].sw && (ws[k].sw != ws[k].w || ws[k].sh != ws[k].h);
    lbm[k] = 0;
    if (!ws[k].phys) continue;
    words += own ? 24u : (unsigned)screen_words();
    if (scaled || own) {
      /* (the line buffer: its picture's width; when shrunk (TPZ: the
         screen's element smaller than the framebuffer, or a layer
         shrunk), its width on the display, as Linux's __vc4_lbm_size:
         the Pi 400 on a 720x576 output, 2026-12-21, reserved by the
         picture's width, ran out, and windows' contents were composed) */
      int dwid = (el_w < FW) ? ws[k].w * el_w / FW : ws[k].w;
      unsigned int need = win_lbm_need(own ? (3 * ws[k].w >= 2 * ws[k].sw ? ws[k].sw : dwid) : (el_w < FW ? dwid : ws[k].w));
      /* (past the firmware's when they overlap at all: only one starting
         below it was moved, and with the firmware's from the windows' very
         first word (the Pi 400, a 1280x720 screen scaled to 1920x1080 on
         a 1920x1280 monitor, 2026-12-23) the windows' lines went into the
         screen's: a striped ghost of a window over the picture) */
      if (scaled && lo < fend && lo + need > fl) lo = fend;
      if (lo + need > LBM_WORDS) return -1;
      lbm[k] = lo;
      lo += need;
    }
  }
  /* (the layers' elements, at most about 40 words each; the firmware's list) */
  if (words + 40 * VL_LAYERS + (unsigned)nfw + 1 > LIST_WORDS) return -1;
  pthread_mutex_lock(&mx);
  for (k = 0; k < (unsigned)n; k++) { wins[k] = ws[k]; win_lbm[k] = lbm[k]; }
  nwins = n;
  pthread_mutex_unlock(&mx);
  return 0;
}

/* the desktop and the windows (each its video layer above it), the
   other layers, then the firmware's list (its screen with per-pixel
   alpha), into the list not shown, which the HVS takes at the next frame
   (under mx) */
static void put_list(int ni)
{
  unsigned int at, next;
  int i, k, done[VL_LAYERS] = { 0 };
  next = lists[ni];
  at = next;
  building = (unsigned)ni; kused = 0;   /* (the layers' kernels: this list's slots) */
  for (k = 0; k < nwins; k++) {
    if (wins[k].phys) at += (unsigned)window_element(at, k);
    i = wins[k].video;
    if (i >= 0 && i < VL_LAYERS && layers[i].on && !done[i]) { at += element(at, i, (unsigned)i * LBM_SLOT, &layers[i]); done[i] = 1; }
  }
  for (i = 0; i < VL_LAYERS; i++)
    if (layers[i].on && !done[i]) at += element(at, i, (unsigned)i * LBM_SLOT, &layers[i]);
  for (i = 0; i < nfw; i++) dl_wr(at + i, fw[i]);
  dl_wr(at + nfw, CTL0_END);
  __asm__ volatile ("dsb sy" : : : "memory");
  wr(R_LIST(chan), next);
  cur = ni;
  seq[ni] = asked;
  if (commits < 3) mynos_log("displayd: HVS list %u, %u words\n", next, at + nfw + 1 - next);
  commits++;
}

static void * lister(void * arg)
{
  (void)arg;
  pthread_mutex_lock(&mx);
  for (;;) {
    unsigned int dl;
    while (!pending) pthread_cond_wait(&wake, &mx);
    if (!ready) { pending = 0; continue; }
    int ni;
    dl = rd(R_LACT(chan)) & 0xfff;
    /* (a list neither shown nor given last: with two, none while the
       last one is not taken yet) */
    for (ni = 0; ni < (int)nlists && (ni == cur || lists[ni] == dl); ni++) ;
    if (ni == (int)nlists) {
      pthread_mutex_unlock(&mx);       /* (the last one not taken yet: a frame at most) */
      mynos_sleep(1000);
      pthread_mutex_lock(&mx);
      continue;
    }
    pending = 0;
    put_list(ni);
  }
  return NULL;
}

/* the LBM a layer needs (Linux's __vc4_lbm_size, YUV: 16 bytes a pixel
   of a line, 4 pixels a word, 128 bytes aligned) */
static unsigned int lbm_need(const struct layer * l)
{
  unsigned int px = (unsigned)(scaling(l->sw, l->dw) == 2 ? l->dw : l->sw);
  return (px * 16 + 127) / 128 * 32;
}

/* the screen as composed, layers included, into memory at phys (32-bit
   ARGB, the alpha 0xff, rows pitch bytes apart): channel 2 in one-shot
   mode on a copy of the list, with LBM of its own (channel 1 composes the
   same elements meanwhile), into the TXP. 0, or -1 */
static int hvs5_capture(unsigned long phys, int pitch)
{
  unsigned int at, ctrl = 0, base2;
  int i, t;
  if (!ready || capture_off) return -1;
  if (phys + (unsigned long)pitch * FH > 0x40000000UL) return -1;   /* (its bus alias: under 1 GB) */
  pthread_mutex_lock(&mx);
  if (!captures) {
    const char * no = NULL;
    base2 = rd(R_DISPBASE(2));
    if (chan == 2 || (rd(R_DISPCTRL) >> 18 & 3) == 2 || (rd(R_DISPEOLN) >> 30) == 2 ||
        (rd(R_DISPDITHER) >> 30) == 2 || (rd(R_CTRL(2)) & (1u << 31)))
      no = "channel 2 in use";
    else if ((base2 >> 16) <= (base2 & 0xffff)) no = "channel 2 has no COB";
    else if (!(txp = mynos_mapPhysical(TXP_PHYS, 1))) no = "the TXP not mapped";
    mynos_log("displayd: the HVS's writeback: %s (COB %08x %08x %08x, DSP mux %08x %08x %08x %08x)\n",
              no ? no : "channel 2 into the TXP", rd(R_DISPBASE(0)), rd(R_DISPBASE(1)), base2,
              rd(R_DISPCTRL), rd(R_DISPECTRL), rd(R_DISPEOLN), rd(R_DISPDITHER));
    if (no) { capture_off = 1; pthread_mutex_unlock(&mx); return -1; }
  }
  /* the copy, at the framebuffer's size: the layers in its coordinates
     (each with LBM of its own, in its slot's upper half), then the
     screen's element unscaled at 0,0 (vc4_plane_mode_set's order: CTL0,
     POS0, CTL2, POS2, POS3, the pointer, its context, the pitch) */
  at = CAPTURE_AT;
  for (i = 0; i < VL_LAYERS; i++) {
    if (!cap[i].on) continue;
    if (lbm_need(&cap[i]) > LBM_CAPTURE) { pthread_mutex_unlock(&mx); return -1; }
    at += element(at, i, (unsigned)i * LBM_SLOT + LBM_CAPTURE, &cap[i]);
  }
  if (at + 9 > CAPTURE_AT + CAPTURE_WORDS) { pthread_mutex_unlock(&mx); return -1; }
  {
    const unsigned int * e = &fw[screen_at];
    int u = (e[0] & CTL0_UNITY) ? 0 : 1;           /* (a scaled one: POS1 after CTL2) */
    dl_wr(at + 1, e[1] & ~0x0fff3fffu);
    dl_wr(at + 2, e[2]);
    dl_wr(at + 3, (unsigned)FH << 16 | (unsigned)FW);
    dl_wr(at + 4, 0xc0c0c0c0);
    dl_wr(at + 5, e[5 + u]);
    dl_wr(at + 6, e[6 + u]);
    dl_wr(at + 7, e[7 + u]);
    dl_wr(at, (e[0] & ~(0x3fu << 24) & ~0x7e0u) | CTL0_UNITY | CTL0_NEXT(8));
    dl_wr(at + 8, CTL0_END);
  }
  __asm__ volatile ("dsb sy" : : : "memory");
  /* channel 2 (vc4_hvs_init_channel, one-shot): to output 2, reset, its
     list, the background black, on at the screen's size */
  wr(R_DISPECTRL, rd(R_DISPECTRL) & ~(1u << 31));
  wr(R_CTRL(2), 0);
  wr(R_CTRL(2), 1u << 30);
  wr(R_CTRL(2), 0);
  wr(R_LIST(2), CAPTURE_AT);
  wr(R_BKGND(2), (rd(R_BKGND(2)) & ~(0xe0ffffffu)) | 1u << 24);
  wr(R_CTRL(2), 1u << 31 | (unsigned)FW << 16 | 1u << 15 | (unsigned)FH);
  txp[TXP_DST_PTR / 4] = BUS(phys);
  txp[TXP_PITCH / 4] = (unsigned)pitch;
  txp[TXP_DIM / 4] = (unsigned)FH << 16 | (unsigned)FW;
  __asm__ volatile ("dsb sy" : : : "memory");
  /* go; every byte; ARGB8888; the alpha forced 0xff */
  txp[TXP_CTRL / 4] = 1u | 0xfu << 16 | 13u << 8 | 1u << 12;
  pthread_mutex_unlock(&mx);
  for (t = 0; t < 100; t++) {
    ctrl = txp[TXP_CTRL / 4];
    if (!(ctrl & 3u)) break;
    mynos_sleep(1000);
  }
  if (captures++ < 3)
    mynos_log("displayd: a capture: %s after %d ms (TXP control %08x; channel 2 %08x, status %08x)\n",
              ctrl & 3u ? "NOT DONE" : "done", t, ctrl, rd(R_CTRL(2)), rd(R_STAT(2)));
  if (ctrl & 3u) { txp[TXP_CTRL / 4] = 1u << 14; return -1; }   /* (abort) */
  return 0;
}

static void hvs5_commit(void)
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
static unsigned int hvs5_shown(unsigned int * n)
{
  unsigned int r, dl, i;
  pthread_mutex_lock(&mx);
  dl = rd(R_LACT(chan)) & 0xfff;
  if (!ready || dl == firmware_list) r = asked;
  else {
    r = asked - 0x40000000u;            /* (none of ours: the oldest) */
    for (i = 0; i < nlists; i++) if (lists[i] == dl) r = seq[i];
  }
  *n = asked;
  pthread_mutex_unlock(&mx);
  return r;
}

static void hvs5_release(void)
{
  int t;
  nwins = 0;
  if (!ready) return;
  pthread_mutex_lock(&mx);
  pending = 0;
  ready = 0;
  wr(R_LIST(chan), firmware_list);
  cur = -1;
  wr(R_BKGND(chan), bkgnd);
  if (captures) wr(R_CTRL(2), 0);                  /* (the capture's channel off) */
  pthread_mutex_unlock(&mx);
  for (t = 0; t < 40 && (rd(R_LACT(chan)) & 0xfff) != firmware_list; t++) mynos_sleep(1000);
  memset(layers, 0, sizeof layers);
}

#else

int hvs5_init(unsigned long fb_phys, int w, int h) { (void)fb_phys; (void)w; (void)h; return -1; }
int hvs5_output(int * w, int * h) { (void)w; (void)h; return -1; }

#endif
