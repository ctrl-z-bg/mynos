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
 * radeon (mynos-6hp8): an AMD Radeon's display engine beside the
 * firmware's framebuffer (displayd's "firmware's framebuffer" back end).
 * DCE 4.1 only for now: Palm ("Wrestler", 1002:9802-980A), the Radeon HD
 * 6250/6290/6310/6320/7310/7340 of the C-60, E-350 and E-450 APUs: the
 * ASUS X501U's HD 6290, 1002:9807.
 *
 * Its UEFI firmware (GOP) sets 1024x768 on the 1366x768 panel: the
 * display controller drives the panel at its own timing and its scaler
 * stretches the 1024x768 picture to it. No mode set is needed for the
 * panel's own mode, then (no PLL, encoder or AtomBIOS): only the picture
 * the controller reads made the panel's size and the scaler turned off.
 *
 *  - radeon_probe (displayd's start): the controller found over PCI, its
 *    registers (the MMIO BAR, config offset 0x18: Linux's resource 2 on
 *    Evergreen) mapped, what the firmware left written to radeon.txt in
 *    this machine's hwinfo folder and to the log: the memory controller's
 *    window, each CRTC's timing, its surface (GRPH), line buffer, scaler,
 *    viewport, cursor, the display FIFO's watermarks; and whether the
 *    panel's own mode can be had: one CRTC on, its active area larger than
 *    the picture, the scaler on at the ratios that stretch the one into
 *    the other (a check that its registers are where we think): set by
 *    hand in its ratio registers, or worked out by the scaler itself
 *    (automatic mode, the X501U's firmware's: the ratio registers 0, its
 *    ALU's ratios and source read back), a linear 32-bit surface, room in
 *    the video memory after it.
 *  - radeon_up (a session's start): with all that still as found, the
 *    surface's pitch, size and the viewport made the panel's (its address
 *    the same: the firmware's framebuffer, larger), the scaler off, the
 *    display FIFO's priority marks scaled as the picture grew (Linux's
 *    evergreen_program_watermarks: proportional to the source's width),
 *    all under the controller's update locks, applied at the next frame.
 *    Checked two frames on: no update pending, every register reads what
 *    was written, the CRTC still running (the scaler's own idea of its
 *    source said too). Else all undone at once, and displayd keeps the
 *    firmware's picture.
 *  - radeon_down (a session's end): every register written given back,
 *    so that the kernel's console is drawn on the firmware's setup again.
 *  - a hardware cursor (radeon_cursor, with /etc/drivers/radeoncursor): a
 *    64 x 64 ARGB image in the video memory after the picture.
 *
 * Every register written is logged, with its old value, and the old
 * values are kept: /etc/drivers/noradeon turns it all off (the firmware's
 * stretched picture, as before).
 *
 * No AMD documentation: the register map is Linux's (MIT licence, AMD's
 * and Alex Deucher's): drivers/gpu/drm/radeon (evergreen_reg.h,
 * evergreend.h, evergreen.c's evergreen_mc_stop/resume and watermarks,
 * atombios_crtc.c's dce4_crtc_do_set_base, radeon_cursor.c, r500_reg.h's
 * VGA controls) and, for the CRTC timing and the scaler (which radeon
 * leaves to AtomBIOS), amdgpu's DCE 6 register headers
 * (include/asic_reg/dce/dce_6_0_d.h, dce_6_0_sh_mask.h) and DC's
 * dce_transform.c (dce60_transform_set_scaler: the scaler off). DCE 6
 * keeps DCE 4's layout: every register both name (GRPH, cursor, line
 * buffer, viewport, CRTC control and status, the update locks) is at the
 * same offset in both; the scaler's ratios are checked on the chip before
 * anything is written.
 */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <mynos.h>
#include "radeon.h"

#if defined __x86_64__ || defined __i386__

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */

/* ---- registers (byte offsets in the MMIO BAR; a CRTC's own blocks at
   CRTC0's + crtc_off[n]) ---- */

/* the memory controller, VGA */
#define MC_VM_FB_LOCATION         0x2024   /* the video memory's window: start >> 24 | end >> 24 << 16 */
#define MC_FUS_VM_FB_OFFSET       0x2898   /* (Fusion: its place in system memory) */
#define HDP_NONSURFACE_BASE       0x2C04   /* BAR0's first byte, in the window (>> 8) */
#define CONFIG_MEMSIZE            0x5428   /* the video memory's size (bytes on Fusion) */
#define VGA_RENDER_CONTROL        0x0300
#define VGA_MEMORY_BASE_ADDRESS   0x0310
#define D1VGA_CONTROL             0x0330
#define D2VGA_CONTROL             0x0338
#define DVGA_MODE_ENABLE          1u

/* the display FIFO (DMIF): its watermarks, a pipe's at + 16 (Linux's
   evergreen_program_watermarks), its buffers at + 0x20 */
#define PIPE0_ARBITRATION_CONTROL3 0x0BF0
#define PIPE0_LATENCY_CONTROL     0x0BF4
#define PIPE0_DMIF_BUFFER_CONTROL 0x0CA0

/* the surface (GRPH) */
#define GRPH_ENABLE               0x6800
#define GRPH_CONTROL              0x6804   /* depth 1:0, format 10:8, array mode 23:20 */
#define GRPH_LUT_10BIT_BYPASS     0x6808
#define GRPH_SWAP_CONTROL         0x680C
#define GRPH_PRIMARY_SURFACE_ADDRESS 0x6810
#define GRPH_SECONDARY_SURFACE_ADDRESS 0x6814
#define GRPH_PITCH                0x6818   /* pixels */
#define GRPH_PRIMARY_SURFACE_ADDRESS_HIGH 0x681C
#define GRPH_SECONDARY_SURFACE_ADDRESS_HIGH 0x6820
#define GRPH_SURFACE_OFFSET_X     0x6824
#define GRPH_SURFACE_OFFSET_Y     0x6828
#define GRPH_X_START              0x682C
#define GRPH_Y_START              0x6830
#define GRPH_X_END                0x6834
#define GRPH_Y_END                0x6838
#define GRPH_UPDATE               0x6844
#define GRPH_MODE_UPDATE_PENDING  (1u << 0)
#define GRPH_SURFACE_UPDATE_PENDING (1u << 2)
#define GRPH_UPDATE_LOCK          (1u << 16)
#define GRPH_FLIP_CONTROL         0x6848

/* the cursor */
#define CUR_CONTROL               0x6998
#define CURSOR_EN                 1u
#define CURSOR_MODE_24_8_PRE_MULT (2u << 8)
#define CURSOR_URGENT_1_2         (4u << 24)
#define CUR_SURFACE_ADDRESS       0x699C   /* 4 KB aligned */
#define CUR_SIZE                  0x69A0   /* (w - 1) << 16 | (h - 1) */
#define CUR_SURFACE_ADDRESS_HIGH  0x69A4
#define CUR_POSITION              0x69A8
#define CUR_HOT_SPOT              0x69AC
#define CUR_UPDATE                0x69B8
#define CURSOR_UPDATE_PENDING     (1u << 0)
#define CURSOR_UPDATE_LOCK        (1u << 16)

/* the line buffer */
#define DATA_FORMAT               0x6B00
#define DESKTOP_HEIGHT            0x6B04
#define DC_LB_MEMORY_SPLIT        0x6B0C
#define PRIORITY_A_CNT            0x6B18
#define PRIORITY_B_CNT            0x6B1C
#define PRIORITY_MARK_MASK        0x7FFFu
#define PRIORITY_OFF              (1u << 16)

/* the scaler (DCE 6's offsets: SCL0_*), the viewport */
#define SCL_SCALER_ENABLE         0x6D08
#define SCL_SCALE_EN              1u
#define SCL_TAP_CONTROL           0x6D0C
#define SCL_CONTROL               0x6D10
#define SCL_BYPASS_CONTROL        0x6D14
#define SCL_MANUAL_REPLICATE_CONTROL 0x6D18
#define SCL_AUTOMATIC_MODE_CONTROL 0x6D1C  /* the ratios worked out by the scaler: V bit 0, H bit 16 */
#define SCL_AUTO_RATIOS           0x00010001u
#define SCL_HORZ_FILTER_CONTROL   0x6D28
#define SCL_HORZ_FILTER_SCALE_RATIO 0x6D2C /* source / destination, 2.24 */
#define SCL_HORZ_FILTER_INIT_RGB_LUMA 0x6D30
#define SCL_HORZ_FILTER_INIT_CHROMA 0x6D34
#define SCL_VERT_FILTER_CONTROL   0x6D38
#define SCL_VERT_FILTER_SCALE_RATIO 0x6D3C
#define SCL_VERT_FILTER_INIT      0x6D40
#define SCL_UPDATE                0x6D44
#define SCL_UPDATE_PENDING        (1u << 0)
#define SCL_UPDATE_LOCK           (1u << 16)
#define SCL_F_SHARP_CONTROL       0x6D4C
#define SCL_ALU_CONTROL           0x6D50
#define VIEWPORT_START            0x6D70   /* x << 16 | y */
#define VIEWPORT_SIZE             0x6D74   /* w << 16 | h */
#define EXT_OVERSCAN_LEFT_RIGHT   0x6D78
#define EXT_OVERSCAN_TOP_BOTTOM   0x6D7C
#define SCL_MODE_CHANGE_DET1      0x6D80   /* the scaler's ALU's H ratio, 0.19, in 27:7 */
#define SCL_MODE_CHANGE_DET2      0x6D84   /* its V ratio, 0.19, in 20:0 */
#define SCL_MODE_CHANGE_DET3      0x6D88   /* the scaler's source: w << 16 | h */

/* the CRTC */
#define CRTC_H_TOTAL              0x6E00   /* total - 1 */
#define CRTC_H_BLANK_START_END    0x6E04   /* start 12:0, end 28:16: active = start - end */
#define CRTC_H_SYNC_A             0x6E08
#define CRTC_H_SYNC_A_CNTL        0x6E0C
#define CRTC_V_TOTAL              0x6E1C
#define CRTC_V_BLANK_START_END    0x6E34
#define CRTC_V_SYNC_A             0x6E38
#define CRTC_V_SYNC_A_CNTL        0x6E3C
#define CRTC_CONTROL              0x6E70
#define CRTC_MASTER_EN            1u
#define CRTC_DISP_READ_REQUEST_DISABLE (1u << 24)
#define CRTC_BLANK_CONTROL        0x6E74
#define CRTC_INTERLACE_CONTROL    0x6E78
#define CRTC_STATUS               0x6E8C
#define CRTC_STATUS_POSITION      0x6E90
#define CRTC_STATUS_FRAME_COUNT   0x6E98
#define CRTC_UPDATE_LOCK          0x6ED4
#define MASTER_UPDATE_LOCK        0x6EF4
#define MASTER_UPDATE_MODE        0x6EF8

static const unsigned int crtc_off[2] = { 0, 0x79F0 - 0x6DF0 };   /* Palm: two CRTCs */

static volatile unsigned int * mmio;
static unsigned short device;
static FILE * trace;
static char early[32768];                     /* the lines before the file */
static int trace_off = 1;                     /* (no Palm: no file) */

static unsigned int rd(unsigned int r) { return mmio[r / 4]; }

static void say(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
static void say(const char * fmt, ...)
{
  va_list a;
  char line[600];
  va_start(a, fmt);
  vsnprintf(line, sizeof line, fmt, a);
  va_end(a);
  /* the log, and the file in this machine's folder once it is there
     (displayd starts before it: the lines before it kept until then), as
     igfx's */
  mynos_log("radeon: %s", line);
  if (trace_off) return;
  if (!trace) {
    char d[200], f[240];
    if (mynos_hwinfoDir(d, sizeof d) == 0) {
      snprintf(f, sizeof f, "%s/radeon.txt", d);
      if ((trace = fopen(f, "w"))) fputs(early, trace);
    }
  }
  if (trace) { fputs(line, trace); fflush(trace); }
  else if (strlen(early) + strlen(line) < sizeof early) strcat(early, line);
}

static unsigned int nwrites;

/* a register written, said with what it held and reads now */
static void wr(const char * name, unsigned int r, unsigned int v)
{
  unsigned int old = rd(r);
  mmio[r / 4] = v;
  nwrites++;
  say("  write %-28s %05x: %08x -> %08x (reads %08x)\n", name, r, old, v, rd(r));
}

/* the frame counter of the CRTC at off moved n times (100 ms each at
   most): 0, or -1 (it stood still) */
static int frames(unsigned int off, int n)
{
  while (n-- > 0) {
    unsigned int f = rd(CRTC_STATUS_FRAME_COUNT + off);
    int i;
    for (i = 0; i < 100 && rd(CRTC_STATUS_FRAME_COUNT + off) == f; i++) mynos_sleep(1000);
    if (rd(CRTC_STATUS_FRAME_COUNT + off) == f) return -1;
  }
  return 0;
}

/* the nonzero words of [a, a + bytes), six a line */
static void dump(unsigned int a, unsigned int bytes, const char * what)
{
  char line[256];
  int n = 0, len = 0;
  unsigned int e = a + bytes;
  say("%s, %05x-%05x (nonzero words):\n", what, a, e - 1);
  for (; a < e; a += 4) {
    unsigned int v = rd(a);
    if (!v) continue;
    len += snprintf(line + len, sizeof line - (size_t)len, " %05x=%08x", a, v);
    if (++n == 6) { say("%s\n", line); n = 0; len = 0; }
  }
  if (n) say("%s\n", line);
}

/* ---- what the firmware left ---- */

struct timing { unsigned int ht, hbs, hbe, hss, hse, vt, vbs, vbe, vss, vse, aw, ah; };

static void timing_of(unsigned int o, struct timing * t)
{
  unsigned int hb = rd(CRTC_H_BLANK_START_END + o), vb = rd(CRTC_V_BLANK_START_END + o);
  unsigned int hs = rd(CRTC_H_SYNC_A + o), vs = rd(CRTC_V_SYNC_A + o);
  t->ht = (rd(CRTC_H_TOTAL + o) & 0x3FFF) + 1;
  t->vt = (rd(CRTC_V_TOTAL + o) & 0x3FFF) + 1;
  t->hbs = hb & 0x3FFF; t->hbe = (hb >> 16) & 0x3FFF;
  t->vbs = vb & 0x3FFF; t->vbe = (vb >> 16) & 0x3FFF;
  t->hss = hs & 0x3FFF; t->hse = (hs >> 16) & 0x3FFF;
  t->vss = vs & 0x3FFF; t->vse = (vs >> 16) & 0x3FFF;
  t->aw = t->hbs > t->hbe ? t->hbs - t->hbe : 0;
  t->ah = t->vbs > t->vbe ? t->vbs - t->vbe : 0;
}

static void crtc_state(int c, const char * when)
{
  unsigned int o = crtc_off[c], ctl = rd(GRPH_CONTROL + o), vs = rd(VIEWPORT_SIZE + o), vp = rd(VIEWPORT_START + o);
  unsigned int det3 = rd(SCL_MODE_CHANGE_DET3 + o);
  struct timing t;
  timing_of(o, &t);
  say("CRTC%d (%s): CONTROL %08x (%s), BLANK_CONTROL %08x, STATUS %08x, position %08x, frame %u, "
      "INTERLACE %08x, UPDATE_LOCK %08x, MASTER_UPDATE_LOCK %08x MODE %08x\n",
      c, when, rd(CRTC_CONTROL + o), rd(CRTC_CONTROL + o) & CRTC_MASTER_EN ? "on" : "off",
      rd(CRTC_BLANK_CONTROL + o), rd(CRTC_STATUS + o), rd(CRTC_STATUS_POSITION + o),
      rd(CRTC_STATUS_FRAME_COUNT + o) & 0xFFFFFF, rd(CRTC_INTERLACE_CONTROL + o),
      rd(CRTC_UPDATE_LOCK + o), rd(MASTER_UPDATE_LOCK + o), rd(MASTER_UPDATE_MODE + o));
  say("CRTC%d timing: H total %u, blank %u-%u, sync %u-%u (A_CNTL %08x); V total %u, blank %u-%u, sync %u-%u "
      "(A_CNTL %08x): active %ux%u\n",
      c, t.ht, t.hbs, t.hbe, t.hss, t.hse, rd(CRTC_H_SYNC_A_CNTL + o), t.vt, t.vbs, t.vbe, t.vss, t.vse,
      rd(CRTC_V_SYNC_A_CNTL + o), t.aw, t.ah);
  say("GRPH%d: ENABLE %08x, CONTROL %08x (depth %u, format %u, array mode %u), SWAP %08x, LUT bypass %08x, "
      "surface %08x:%08x (secondary %08x:%08x), PITCH %u, OFFSET %u,%u, X %u-%u, Y %u-%u, UPDATE %08x, FLIP %08x\n",
      c, rd(GRPH_ENABLE + o), ctl, ctl & 3, (ctl >> 8) & 7, (ctl >> 20) & 0xF, rd(GRPH_SWAP_CONTROL + o),
      rd(GRPH_LUT_10BIT_BYPASS + o), rd(GRPH_PRIMARY_SURFACE_ADDRESS_HIGH + o), rd(GRPH_PRIMARY_SURFACE_ADDRESS + o),
      rd(GRPH_SECONDARY_SURFACE_ADDRESS_HIGH + o), rd(GRPH_SECONDARY_SURFACE_ADDRESS + o),
      rd(GRPH_PITCH + o), rd(GRPH_SURFACE_OFFSET_X + o), rd(GRPH_SURFACE_OFFSET_Y + o),
      rd(GRPH_X_START + o), rd(GRPH_X_END + o), rd(GRPH_Y_START + o), rd(GRPH_Y_END + o),
      rd(GRPH_UPDATE + o), rd(GRPH_FLIP_CONTROL + o));
  say("LB%d: DATA_FORMAT %08x, DESKTOP_HEIGHT %u, MEMORY_SPLIT %08x, PRIORITY A %08x B %08x\n",
      c, rd(DATA_FORMAT + o), rd(DESKTOP_HEIGHT + o), rd(DC_LB_MEMORY_SPLIT + o),
      rd(PRIORITY_A_CNT + o), rd(PRIORITY_B_CNT + o));
  say("SCL%d: ENABLE %08x, TAP %08x, CONTROL %08x, BYPASS %08x, REPLICATE %08x, AUTO %08x; H filter %08x ratio %08x "
      "init %08x/%08x; V filter %08x ratio %08x init %08x; UPDATE %08x, SHARP %08x, ALU %08x; "
      "DET1 %08x DET2 %08x (its ALU's ratios %05x %05x, 0.19), its source (DET3) %ux%u\n",
      c, rd(SCL_SCALER_ENABLE + o), rd(SCL_TAP_CONTROL + o), rd(SCL_CONTROL + o), rd(SCL_BYPASS_CONTROL + o),
      rd(SCL_MANUAL_REPLICATE_CONTROL + o), rd(SCL_AUTOMATIC_MODE_CONTROL + o),
      rd(SCL_HORZ_FILTER_CONTROL + o), rd(SCL_HORZ_FILTER_SCALE_RATIO + o),
      rd(SCL_HORZ_FILTER_INIT_RGB_LUMA + o), rd(SCL_HORZ_FILTER_INIT_CHROMA + o),
      rd(SCL_VERT_FILTER_CONTROL + o), rd(SCL_VERT_FILTER_SCALE_RATIO + o), rd(SCL_VERT_FILTER_INIT + o),
      rd(SCL_UPDATE + o), rd(SCL_F_SHARP_CONTROL + o), rd(SCL_ALU_CONTROL + o),
      rd(SCL_MODE_CHANGE_DET1 + o), rd(SCL_MODE_CHANGE_DET2 + o), (rd(SCL_MODE_CHANGE_DET1 + o) >> 7) & 0x1FFFFF,
      rd(SCL_MODE_CHANGE_DET2 + o) & 0x1FFFFF, det3 >> 16, det3 & 0xFFFF);
  say("VIEWPORT%d: start %u,%u, size %ux%u; overscan left/right %08x, top/bottom %08x\n",
      c, vp >> 16, vp & 0xFFFF, vs >> 16, vs & 0xFFFF,
      rd(EXT_OVERSCAN_LEFT_RIGHT + o), rd(EXT_OVERSCAN_TOP_BOTTOM + o));
  say("CUR%d: CONTROL %08x, surface %08x:%08x, SIZE %08x, POSITION %08x, HOT_SPOT %08x, UPDATE %08x\n",
      c, rd(CUR_CONTROL + o), rd(CUR_SURFACE_ADDRESS_HIGH + o), rd(CUR_SURFACE_ADDRESS + o),
      rd(CUR_SIZE + o), rd(CUR_POSITION + o), rd(CUR_HOT_SPOT + o), rd(CUR_UPDATE + o));
  say("DMIF pipe %d: ARBITRATION_CONTROL3 %08x, LATENCY_CONTROL %08x, DMIF_BUFFER_CONTROL %08x\n",
      c, rd(PIPE0_ARBITRATION_CONTROL3 + 16u * (unsigned)c), rd(PIPE0_LATENCY_CONTROL + 16u * (unsigned)c),
      rd(PIPE0_DMIF_BUFFER_CONTROL + 0x20u * (unsigned)c));
}

/* ---- the panel's own mode ---- */

static int cand = -1;                         /* the CRTC whose picture is scaled up, if it can be undone */
static int fw_w, fw_h;                        /* the firmware's picture */
static unsigned int aw, ah;                   /* the panel's (the CRTC's active area) */
static unsigned int npitch;                   /* the new pitch, pixels */
static unsigned long long fb_start;           /* the video memory's window */
static unsigned long long fb_end, vram_size;  /* its end, the video memory's size */
static unsigned long long surf;               /* the surface's address in it */
static unsigned long bar0, cpu;               /* the aperture; the surface, as the processor sees it */
static unsigned long nbytes;                  /* the new picture's */
static unsigned long cur_at;                  /* the cursor's image: its offset from the surface */
static int native;
static volatile unsigned int * vram;          /* the new picture and the cursor's image, mapped */

/* the registers radeon_up writes, as found (given back by radeon_down) */
static const struct { const char * name; unsigned int r; } kept[] = {
  { "GRPH_PITCH", GRPH_PITCH }, { "GRPH_X_END", GRPH_X_END }, { "GRPH_Y_END", GRPH_Y_END },
  { "DESKTOP_HEIGHT", DESKTOP_HEIGHT }, { "VIEWPORT_START", VIEWPORT_START }, { "VIEWPORT_SIZE", VIEWPORT_SIZE },
  { "SCL_F_SHARP_CONTROL", SCL_F_SHARP_CONTROL }, { "SCL_BYPASS_CONTROL", SCL_BYPASS_CONTROL },
  { "SCL_TAP_CONTROL", SCL_TAP_CONTROL }, { "SCL_AUTOMATIC_MODE_CONTROL", SCL_AUTOMATIC_MODE_CONTROL },
  { "SCL_SCALER_ENABLE", SCL_SCALER_ENABLE },
  { "PRIORITY_A_CNT", PRIORITY_A_CNT }, { "PRIORITY_B_CNT", PRIORITY_B_CNT },
};
#define NKEPT ((int)(sizeof kept / sizeof kept[0]))
static unsigned int kept_was[NKEPT], kept_now[NKEPT];
static unsigned int found_at_probe[NKEPT], found_surface, found_control;

/* a priority mark made larger by the picture's growth (aw / fw_w): the
   FIFO asks for data sooner, as Linux's marks grow with the source's
   width; flags kept, an "off" mark left */
static unsigned int mark_scaled(unsigned int v)
{
  unsigned int m = v & PRIORITY_MARK_MASK;
  if ((v & PRIORITY_OFF) || !m || !fw_w) return v;
  m = (m * aw + (unsigned)fw_w - 1) / (unsigned)fw_w;
  if (m > PRIORITY_MARK_MASK) m = PRIORITY_MARK_MASK;
  return (v & ~PRIORITY_MARK_MASK) | m;
}

/* a ratio v near source / destination with frac fractional bits (1%):
   the scaler's registers 2.24, its ALU's (automatic mode) 0.19 */
static int ratio_ok(unsigned int v, unsigned int src, unsigned int dst, int frac, unsigned int * want)
{
  unsigned long long w = ((unsigned long long)src << frac) / dst;
  *want = (unsigned int)w;
  return v && v + w / 100 >= w && v <= w + w / 100;
}

/* the update locks of CRTC o: on (1), off (0) */
static void locks(unsigned int o, int on)
{
  if (on) {
    wr("MASTER_UPDATE_LOCK", MASTER_UPDATE_LOCK + o, rd(MASTER_UPDATE_LOCK + o) | 1);
    wr("GRPH_UPDATE", GRPH_UPDATE + o, rd(GRPH_UPDATE + o) | GRPH_UPDATE_LOCK);
    wr("SCL_UPDATE", SCL_UPDATE + o, rd(SCL_UPDATE + o) | SCL_UPDATE_LOCK);
  } else {
    wr("SCL_UPDATE", SCL_UPDATE + o, rd(SCL_UPDATE + o) & ~SCL_UPDATE_LOCK);
    wr("GRPH_UPDATE", GRPH_UPDATE + o, rd(GRPH_UPDATE + o) & ~GRPH_UPDATE_LOCK);
    wr("MASTER_UPDATE_LOCK", MASTER_UPDATE_LOCK + o, rd(MASTER_UPDATE_LOCK + o) & ~1u);
  }
}

/* the firmware's values back (all of kept[]), the locks as they were */
static void give_back(const char * why)
{
  unsigned int o = crtc_off[cand];
  int i;
  say("giving the firmware's setup back (%s):\n", why);
  locks(o, 1);
  for (i = 0; i < NKEPT; i++)
    if (rd(kept[i].r + o) != kept_was[i]) wr(kept[i].name, kept[i].r + o, kept_was[i]);
  locks(o, 0);
  if (frames(o, 2) < 0) say("  the frame counter stands still\n");
  say("  after: GRPH_UPDATE %08x, SCL_UPDATE %08x, its source (DET3) %08x, CRTC STATUS %08x\n",
      rd(GRPH_UPDATE + o), rd(SCL_UPDATE + o), rd(SCL_MODE_CHANGE_DET3 + o), rd(CRTC_STATUS + o));
  native = 0;
}

static int cur_wanted, cur_ok, cur_live, cur_shown, cur_kind = -1, cur_checked;
static int cur_set;                           /* its registers set this session (given back at its end) */
static unsigned int cur_was[6];               /* its registers as found */
static const unsigned int cur_regs[6] = { CUR_SIZE, CUR_SURFACE_ADDRESS_HIGH, CUR_SURFACE_ADDRESS, CUR_POSITION,
                                          CUR_HOT_SPOT, CUR_CONTROL };
static const char * const cur_names[6] = { "CUR_SIZE", "CUR_SURFACE_ADDRESS_HIGH", "CUR_SURFACE_ADDRESS", "CUR_POSITION",
                                           "CUR_HOT_SPOT", "CUR_CONTROL" };

void radeon_probe(int fixed, int w, int h)
{
  int bus, dev, c, on = 0, pick = -1;
  unsigned int id = 0, cmd, b[6], i, fbloc, hdp, memsz, vga[2];
  unsigned long mm;
  unsigned int o, ctl, want_h = 0, want_v = 0;
  struct timing t;

  for (bus = 0; bus < 8 && !id; bus++)
    for (dev = 0; dev < 32; dev++) {
      unsigned int v = pci_read32(bus, dev, 0, 0);
      if ((v & 0xFFFF) == 0x1002 && (pci_read32(bus, dev, 0, 8) >> 24) == 0x03) { id = v; break; }
    }
  if (!id) {
    mynos_log("radeon: no AMD display controller (PCI 1002, class 03) on buses 0-7\n");
    return;
  }
  bus--;
  device = (unsigned short)(id >> 16);
  cmd = pci_read32(bus, dev, 0, 4) & 0xFFFF;
  for (i = 0; i < 6; i++) b[i] = pci_read32(bus, dev, 0, 0x10 + 4 * (int)i);
  if (device < 0x9802 || device > 0x980A) {
    mynos_log("radeon: AMD %04x at %02x:%02x.0 (class %06x): not a Palm (DCE 4.1, 1002:9802-980A): "
              "the firmware's framebuffer only\n", device, bus, dev, pci_read32(bus, dev, 0, 8) >> 8);
    return;
  }
  trace_off = 0;
  say("AMD Radeon 1002:%04x (Palm, DCE 4.1) at %02x:%02x.0, revision %02x, subsystem %08x, command %04x, "
      "BARs %08x %08x %08x %08x %08x %08x\n",
      device, bus, dev, pci_read32(bus, dev, 0, 8) & 0xFF, pci_read32(bus, dev, 0, 0x2C), cmd,
      b[0], b[1], b[2], b[3], b[4], b[5]);
  /* BAR0 the video memory's aperture (64 bits, prefetchable), the
     registers at config 0x18 (Linux's resource 2) */
  bar0 = b[0] & ~0xFul;
  if ((b[0] & 6) == 4) {
#if defined __x86_64__
    bar0 |= (unsigned long)b[1] << 32;
#else
    if (b[1]) { say("its aperture above 4 GB: not on i386\n"); bar0 = 0; }
#endif
  }
  mm = b[2] & ~0xFul;
  if ((b[2] & 1) || !mm || (b[2] & 6) == 4 || !(cmd & 2)) {
    say("its registers' BAR (config 0x18) %08x %08x not a 32-bit memory BAR, or memory decoding off: nothing done\n",
        b[2], b[3]);
    mynos_log("displayd: Radeon 1002:%04x: its registers not found\n", device);
    return;
  }
  if (!(mmio = mynos_mapPhysical(mm, 16))) {
    say("its registers at %lx not mapped\n", mm);
    return;
  }
  if (rd(CRTC_CONTROL) == 0xFFFFFFFFu && rd(GRPH_CONTROL) == 0xFFFFFFFFu) {
    say("its registers read all ones: nothing done\n");
    return;
  }
  fbloc = rd(MC_VM_FB_LOCATION);
  hdp = rd(HDP_NONSURFACE_BASE);
  memsz = rd(CONFIG_MEMSIZE);
  vga[0] = rd(D1VGA_CONTROL);
  vga[1] = rd(D2VGA_CONTROL);
  fb_start = (unsigned long long)(fbloc & 0xFFFF) << 24;
  fb_end = ((unsigned long long)(fbloc >> 16) << 24) | 0xFFFFFF;
  say("registers at %lx, aperture (BAR0) %lx; MC_VM_FB_LOCATION %08x (video memory %llx-%llx), "
      "HDP_NONSURFACE_BASE %08x, CONFIG_MEMSIZE %08x, MC_FUS_VM_FB_OFFSET %08x; "
      "VGA_RENDER_CONTROL %08x, VGA_MEMORY_BASE %08x, D1VGA_CONTROL %08x, D2VGA_CONTROL %08x\n",
      mm, bar0, fbloc, fb_start, fb_end, hdp, memsz, rd(MC_FUS_VM_FB_OFFSET),
      rd(VGA_RENDER_CONTROL), rd(VGA_MEMORY_BASE_ADDRESS), vga[0], vga[1]);
  for (c = 0; c < 2; c++) {
    crtc_state(c, "as the firmware left it");
    if (rd(CRTC_CONTROL + crtc_off[c]) & CRTC_MASTER_EN) { on++; pick = c; }
  }
  for (c = 0; c < 2; c++) {
    char what[40];
    snprintf(what, sizeof what, "CRTC%d's blocks", c);
    dump(0x6800 + crtc_off[c], 0x700, what);
  }
  dump(0x0BF0, 0x40, "the display FIFO's watermarks");

  /* the panel's own mode: can it be had without a mode set? */
#define REFUSE(...) do { say(__VA_ARGS__); \
    mynos_log("displayd: Radeon 1002:%04x: the firmware's picture kept (radeon.txt says why)\n", device); \
    return; } while (0)
  if (!fixed) REFUSE("not on a firmware's framebuffer: nothing to change\n");
  if (on != 1) REFUSE("%d CRTCs on: the panel's own mode only with one (another display plugged in?)\n", on);
  o = crtc_off[pick];
  timing_of(o, &t);
  ctl = rd(GRPH_CONTROL + o);
  if (vga[pick] & DVGA_MODE_ENABLE) REFUSE("CRTC%d in VGA mode (D%dVGA_CONTROL %08x)\n", pick, pick + 1, vga[pick]);
  if (!(rd(GRPH_ENABLE + o) & 1)) REFUSE("CRTC%d's surface (GRPH) off\n", pick);
  if ((ctl & 3) != 2 || ((ctl >> 8) & 7) != 0 || ((ctl >> 20) & 0xF) > 1)
    REFUSE("CRTC%d's surface not linear ARGB 8888 (GRPH_CONTROL %08x)\n", pick, ctl);
  if (rd(CRTC_INTERLACE_CONTROL + o) & 1) REFUSE("CRTC%d interlaced\n", pick);
  if ((rd(MASTER_UPDATE_LOCK + o) & 1) || (rd(GRPH_UPDATE + o) & GRPH_UPDATE_LOCK) || (rd(SCL_UPDATE + o) & SCL_UPDATE_LOCK))
    REFUSE("CRTC%d's updates locked by the firmware (MASTER_UPDATE_LOCK %08x, GRPH_UPDATE %08x, SCL_UPDATE %08x)\n",
           pick, rd(MASTER_UPDATE_LOCK + o), rd(GRPH_UPDATE + o), rd(SCL_UPDATE + o));
  if (rd(GRPH_X_START + o) || rd(GRPH_Y_START + o) || rd(GRPH_SURFACE_OFFSET_X + o) || rd(GRPH_SURFACE_OFFSET_Y + o) ||
      rd(GRPH_X_END + o) != (unsigned)w || rd(GRPH_Y_END + o) != (unsigned)h || rd(VIEWPORT_START + o) ||
      rd(VIEWPORT_SIZE + o) != ((unsigned)w << 16 | (((unsigned)h + 1) & ~1u)))
    REFUSE("CRTC%d's surface or viewport not the firmware's %dx%d at 0,0\n", pick, w, h);
  if (rd(GRPH_PITCH + o) < (unsigned)w) REFUSE("CRTC%d's pitch %u under %d\n", pick, rd(GRPH_PITCH + o), w);
  if (t.aw == (unsigned)w && t.ah == (unsigned)h) {
    say("CRTC%d drives %ux%u, the picture's size: already the panel's own mode, nothing to do\n", pick, t.aw, t.ah);
    mynos_log("displayd: Radeon 1002:%04x: the picture is the screen's own size (%dx%d)\n", device, w, h);
    return;
  }
  if (t.aw < (unsigned)w || t.ah < (unsigned)h || t.aw > 4096 || t.ah > 4096 || t.vt <= t.ah || t.ht <= t.aw)
    REFUSE("CRTC%d's active area %ux%u (totals %ux%u) not a larger mode than the picture's %dx%d: a mode set would "
           "be needed (an AtomBIOS interpreter): nothing done\n", pick, t.aw, t.ah, t.ht, t.vt, w, h);
  if (!(rd(SCL_SCALER_ENABLE + o) & SCL_SCALE_EN))
    REFUSE("CRTC%d drives %ux%u, the picture %dx%d, but the scaler is off (SCL_SCALER_ENABLE %08x): centred? kept\n",
           pick, t.aw, t.ah, w, h, rd(SCL_SCALER_ENABLE + o));
  /* the scaler stretching the picture onto the panel: its ratios set by
     hand (2.24, in its ratio registers), or worked out by itself
     (automatic mode, SCL_AUTOMATIC_MODE_CONTROL's two bits: the ratio
     registers stay 0, its ALU's own in SCL_MODE_CHANGE_DET1/2, 0.19, its
     source in DET3: the X501U's firmware, 2026-12-22, DET1 02ffa000 =
     0x5ff40 = 0.7496, 1024/1366) */
  {
    unsigned int hr = rd(SCL_HORZ_FILTER_SCALE_RATIO + o) & 0x03FFFFFFu, vr = rd(SCL_VERT_FILTER_SCALE_RATIO + o) & 0x03FFFFFFu;
    unsigned int am = rd(SCL_AUTOMATIC_MODE_CONTROL + o), d3 = rd(SCL_MODE_CHANGE_DET3 + o);
    unsigned int ah19 = (rd(SCL_MODE_CHANGE_DET1 + o) >> 7) & 0x1FFFFF, av19 = rd(SCL_MODE_CHANGE_DET2 + o) & 0x1FFFFF;
    unsigned int want_ah, want_av;
    int by_hand = ratio_ok(hr, (unsigned)w, t.aw, 24, &want_h) & ratio_ok(vr, (unsigned)h, t.ah, 24, &want_v);
    int automatic = (am & SCL_AUTO_RATIOS) == SCL_AUTO_RATIOS && d3 == ((unsigned)w << 16 | (unsigned)h) &&
                    (ratio_ok(ah19, (unsigned)w, t.aw, 19, &want_ah) & ratio_ok(av19, (unsigned)h, t.ah, 19, &want_av));
    if (!by_hand && !automatic) {
      ratio_ok(ah19, (unsigned)w, t.aw, 19, &want_ah);
      ratio_ok(av19, (unsigned)h, t.ah, 19, &want_av);
      REFUSE("the scaler's ratios neither set by hand (%08x %08x, 2.24, not about %08x %08x) nor its own (automatic "
             "mode %08x, its ALU's %05x %05x, 0.19, not about %05x %05x, or its source %ux%u): %dx%d to %ux%u not "
             "understood: nothing done\n", hr, vr, want_h, want_v, am, ah19, av19, want_ah, want_av,
             d3 >> 16, d3 & 0xFFFF, w, h, t.aw, t.ah);
    }
    if (by_hand)
      say("the scaler's ratios set by hand: %08x %08x (2.24), about %08x %08x: %dx%d to %ux%u\n",
          hr, vr, want_h, want_v, w, h, t.aw, t.ah);
    else
      say("the scaler in automatic mode (SCL_AUTOMATIC_MODE_CONTROL %08x, its ratio registers %08x %08x): its ALU's "
          "ratios %05x %05x (0.19), about %05x %05x, its source %ux%u: %dx%d to %ux%u\n",
          am, hr, vr, ah19, av19, want_ah, want_av, d3 >> 16, d3 & 0xFFFF, w, h, t.aw, t.ah);
  }
  if (rd(EXT_OVERSCAN_LEFT_RIGHT + o) || rd(EXT_OVERSCAN_TOP_BOTTOM + o))
    REFUSE("borders (overscan %08x %08x) around the scaled picture: kept\n",
           rd(EXT_OVERSCAN_LEFT_RIGHT + o), rd(EXT_OVERSCAN_TOP_BOTTOM + o));
  /* where the surface is: in the video memory's window, BAR0 its start */
  surf = (unsigned long long)rd(GRPH_PRIMARY_SURFACE_ADDRESS_HIGH + o) << 32 |
         (rd(GRPH_PRIMARY_SURFACE_ADDRESS + o) & 0xFFFFFF00u);
  if (!bar0 || fbloc == 0 || fb_end <= fb_start || surf < fb_start || surf > fb_end)
    REFUSE("the surface %llx not in the video memory's window %llx-%llx (aperture %lx)\n", surf, fb_start, fb_end, bar0);
  if ((unsigned long long)hdp << 8 != fb_start)
    REFUSE("the aperture does not start at the video memory's (HDP_NONSURFACE_BASE %08x, window %llx)\n", hdp, fb_start);
  vram_size = fb_end - fb_start + 1;
  if (memsz && memsz < vram_size) vram_size = memsz;
  aw = t.aw; ah = t.ah;
  npitch = (aw + 63) & ~63u;                  /* (Linux's radeon_align_pitch: 64 pixels at 32 bits) */
  nbytes = (unsigned long)npitch * 4 * ah;
  cur_at = (nbytes + 4095) & ~4095ul;
  if (surf - fb_start + cur_at + 64 * 64 * 4 > vram_size)
    REFUSE("no room for a %ux%u picture (%lu bytes) and a cursor after the surface (at %llx of %llx bytes)\n",
           aw, ah, nbytes, surf - fb_start, vram_size);
  cpu = bar0 + (unsigned long)(surf - fb_start);
  fw_w = w; fw_h = h;
  cand = pick;
  for (i = 0; i < (unsigned)NKEPT; i++) found_at_probe[i] = rd(kept[i].r + o);
  found_surface = rd(GRPH_PRIMARY_SURFACE_ADDRESS + o);
  found_control = rd(GRPH_CONTROL + o);
  say("CRTC%d drives the panel at %ux%u (%ux%u total), the picture %dx%d scaled up to it: its own mode at the "
      "session's start: the surface at %lx (video memory %llx), %u pixels a row, %lu bytes; the scaler off; the "
      "cursor's image at +%lx\n", pick, aw, ah, t.ht, t.vt, w, h, cpu, surf, npitch, nbytes, cur_at);
  mynos_log("displayd: Radeon 1002:%04x: the panel's own mode %ux%u (the firmware's %dx%d scaled up): "
            "at the session's start (/etc/drivers/noradeon: kept as it is)\n", device, aw, ah, w, h);
#undef REFUSE
}

int radeon_session(void)
{
  if (trace_off) return 0;
  say("a session starts%s\n", cand < 0 ? ": the firmware's picture as it is" : native ? ": already shown" : "");
  return cand >= 0 && !native;
}

int radeon_up(unsigned long phys, unsigned long pitch, int fw, int fh, int * w, int * h, unsigned long * out)
{
  unsigned int o, i, det3_before, bad = 0;
  if (trace_off || cand < 0 || native) return -1;
  say("the firmware's framebuffer %dx%d at %lx, %lu bytes a row\n", fw, fh, phys, pitch);
  if (mynos_switch("noradeon", NULL, 0) != NULL) {
    say("/etc/drivers/noradeon: the firmware's picture kept\n");
    return -1;
  }
  o = crtc_off[cand];
  if (fw != fw_w || fh != fw_h || phys != cpu || pitch != rd(GRPH_PITCH + o) * 4) {
    say("not the surface found at boot (%dx%d at %lx, %lu bytes a row; CRTC%d's %dx%d at %lx, pitch %u): nothing done\n",
        fw, fh, phys, pitch, cand, fw_w, fw_h, cpu, rd(GRPH_PITCH + o));
    cand = -1;
    return -1;
  }
  for (i = 0; i < (unsigned)NKEPT; i++) {
    kept_was[i] = rd(kept[i].r + o);
    if (kept_was[i] != found_at_probe[i]) bad = 1;
  }
  if (bad || rd(GRPH_PRIMARY_SURFACE_ADDRESS + o) != found_surface || rd(GRPH_CONTROL + o) != found_control ||
      !(rd(CRTC_CONTROL + o) & CRTC_MASTER_EN)) {
    say("CRTC%d's registers changed since boot: nothing done\n", cand);
    crtc_state(cand, "now");
    cand = -1;
    return -1;
  }
  if (!vram && !(vram = mynos_mapFramebuffer(cpu, (int)((cur_at + 64 * 64 * 4 + 4095) / 4096)))) {
    say("the video memory at %lx not mapped: nothing done\n", cpu);
    cand = -1;
    return -1;
  }
  memset((void *)vram, 0, nbytes);              /* (black, not the console's picture skewed) */
  det3_before = rd(SCL_MODE_CHANGE_DET3 + o);
  nwrites = 0;
  say("the panel's own mode, CRTC%d: %ux%u, %u pixels a row (the firmware's: %dx%d, %u):\n",
      cand, aw, ah, npitch, fw_w, fw_h, rd(GRPH_PITCH + o));
  locks(o, 1);
  for (i = 0; i < (unsigned)NKEPT; i++) {
    unsigned int r = kept[i].r, v = kept_was[i];
    switch (r) {
    case GRPH_PITCH: v = npitch; break;
    case GRPH_X_END: v = aw; break;
    case GRPH_Y_END: v = ah; break;
    case DESKTOP_HEIGHT: if (kept_was[i] && kept_was[i] != ah) v = ah; break;   /* (0 on the X501U: left) */
    case VIEWPORT_START: v = 0; break;
    case VIEWPORT_SIZE: v = aw << 16 | ((ah + 1) & ~1u); break;
    case SCL_F_SHARP_CONTROL: case SCL_BYPASS_CONTROL: case SCL_TAP_CONTROL:
    case SCL_AUTOMATIC_MODE_CONTROL: case SCL_SCALER_ENABLE: v = 0; break;
    case PRIORITY_A_CNT: case PRIORITY_B_CNT: v = mark_scaled(v); break;
    }
    kept_now[i] = v;
    if (v != kept_was[i]) wr(kept[i].name, r + o, v);   /* (the others as they are) */
  }
  locks(o, 0);
  native = 1;
  /* checked two frames on: taken (nothing pending), as written, the
     CRTC still on */
  if (frames(o, 2) < 0) { say("the frame counter stands still\n"); bad = 1; }
  if (rd(GRPH_UPDATE + o) & (GRPH_SURFACE_UPDATE_PENDING | GRPH_MODE_UPDATE_PENDING | GRPH_UPDATE_LOCK)) {
    say("GRPH_UPDATE %08x: still pending or locked\n", rd(GRPH_UPDATE + o));
    bad = 1;
  }
  if (rd(SCL_UPDATE + o) & (SCL_UPDATE_PENDING | SCL_UPDATE_LOCK)) {
    say("SCL_UPDATE %08x: still pending or locked\n", rd(SCL_UPDATE + o));
    bad = 1;
  }
  for (i = 0; i < (unsigned)NKEPT; i++)
    if (rd(kept[i].r + o) != kept_now[i]) {
      say("%s reads %08x, not %08x\n", kept[i].name, rd(kept[i].r + o), kept_now[i]);
      bad = 1;
    }
  if (!(rd(CRTC_CONTROL + o) & CRTC_MASTER_EN)) { say("CRTC%d off\n", cand); bad = 1; }
  /* (said only: whether the scaler's ALU says its source changed with
     the scaler off is not known) */
  if (rd(SCL_MODE_CHANGE_DET3 + o) != (aw << 16 | ah))
    say("the scaler's source (DET3) reads %08x, not %08x (was %08x)\n", rd(SCL_MODE_CHANGE_DET3 + o),
        aw << 16 | ah, det3_before);
  crtc_state(cand, "the panel's own mode");
  if (bad) {
    give_back("not taken as written");
    cand = -1;
    mynos_log("displayd: Radeon: the panel's own mode not taken: the firmware's %dx%d kept (radeon.txt says why)\n",
              fw_w, fw_h);
    return -1;
  }
  say("shown: %u registers written, all taken; the scaler's source (DET3) %08x (was %08x)\n",
      nwrites, rd(SCL_MODE_CHANGE_DET3 + o), det3_before);
  mynos_log("displayd: Radeon: the panel's own mode, %ux%u (the scaler off)\n", aw, ah);
  *w = (int)aw;
  *h = (int)ah;
  radeon_surface(out);
  cur_wanted = mynos_switch("radeoncursor", NULL, 0) != NULL;
  cur_kind = -1;                               /* (its image drawn again) */
  if (cur_wanted && !cur_ok && !cur_checked) {
    cur_ok = 1;
    say("cursor: wanted (/etc/drivers/radeoncursor), its image at %lx (video memory %llx), checked at its first showing\n",
        cpu + cur_at, surf + cur_at);
  }
  return 0;
}

int radeon_native(void) { return native; }

void radeon_surface(unsigned long * out)
{
  out[0] = cpu;
  out[1] = nbytes;
  out[2] = (unsigned long)npitch * 4;
}

void radeon_down(void)
{
  if (!native) return;
  radeon_cursor_hide();
  if (cur_set) {                                /* (the cursor's registers as found) */
    unsigned int o = crtc_off[cand];
    int i;
    say("the cursor's registers back:\n");
    for (i = 0; i < 6; i++) wr(cur_names[i], cur_regs[i] + o, cur_was[i]);
    cur_set = 0;
  }
  give_back("the session's end");
}

/* (the async DMA engine that was here, /etc/drivers/radeondma, is gpud's
   now: services/gpud, mynos-rawl.1; displayd its client, gpuc.c) */

/* ---- the cursor ---- */

void radeon_cursor(int x, int y, int serial, const unsigned int * px, int pw, int ph)
{
  unsigned int o, xo = 0, yo = 0;
  if (!native || !cur_ok || !cur_wanted) return;
  o = crtc_off[cand];
  if (serial != cur_kind) {                     /* its image, premultiplied (CURSOR_MODE_24_8_PRE_MULT) */
    volatile unsigned int * img = vram + cur_at / 4;
    int r, c;
    for (r = 0; r < 64; r++)
      for (c = 0; c < 64; c++) img[r * 64 + c] = r < ph && c < pw ? px[r * pw + c] : 0;
    __sync_synchronize();
    (void)img[0];
    cur_kind = serial;
  }
  if (!cur_set) {                               /* (its registers as found: given back at the end) */
    int i;
    for (i = 0; i < 6; i++) cur_was[i] = rd(cur_regs[i] + o);
  }
  /* (off the top or left edge: the image's first rows or columns skipped,
     as Linux's radeon_cursor_move_locked does with the hot spot) */
  if (x < 0) { xo = (unsigned)(-x) > 63 ? 63 : (unsigned)(-x); x = 0; }
  if (y < 0) { yo = (unsigned)(-y) > 63 ? 63 : (unsigned)(-y); y = 0; }
  mmio[(CUR_UPDATE + o) / 4] = rd(CUR_UPDATE + o) | CURSOR_UPDATE_LOCK;
  mmio[(CUR_POSITION + o) / 4] = (unsigned)x << 16 | (unsigned)y;
  mmio[(CUR_HOT_SPOT + o) / 4] = xo << 16 | yo;
  if (!cur_set) {                              /* (said once a session) */
    unsigned long long a = surf + cur_at;
    say("cursor: shown at %d,%d (hot spot %u,%u):\n", x, y, xo, yo);
    wr("CUR_SIZE", CUR_SIZE + o, 63u << 16 | 63u);
    wr("CUR_SURFACE_ADDRESS_HIGH", CUR_SURFACE_ADDRESS_HIGH + o, (unsigned)(a >> 32));
    wr("CUR_SURFACE_ADDRESS", CUR_SURFACE_ADDRESS + o, (unsigned)a);
    wr("CUR_CONTROL", CUR_CONTROL + o, CURSOR_EN | CURSOR_MODE_24_8_PRE_MULT | CURSOR_URGENT_1_2);
    cur_set = 1;
    cur_shown = 1;
  } else if (!cur_shown) {
    mmio[(CUR_CONTROL + o) / 4] = CURSOR_EN | CURSOR_MODE_24_8_PRE_MULT | CURSOR_URGENT_1_2;
    cur_shown = 1;
  }
  mmio[(CUR_UPDATE + o) / 4] = rd(CUR_UPDATE + o) & ~CURSOR_UPDATE_LOCK;
  /* its first showing: taken (nothing pending two frames on, enabled as
     written): then it is the pointer; else off, displayd's pointer */
  if (!cur_checked) {
    unsigned int u, ctl;
    cur_checked = 1;
    frames(o, 2);
    u = rd(CUR_UPDATE + o);
    ctl = rd(CUR_CONTROL + o);
    if (!(u & (CURSOR_UPDATE_PENDING | CURSOR_UPDATE_LOCK)) && (ctl & CURSOR_EN) &&
        rd(CUR_SURFACE_ADDRESS + o) == (unsigned)(surf + cur_at)) {
      cur_live = 1;
      say("cursor: taken (CUR_UPDATE %08x, CUR_CONTROL %08x): the pointer from now on\n", u, ctl);
      mynos_log("displayd: the Radeon's hardware cursor is the pointer\n");
    } else {
      say("cursor: not taken (CUR_UPDATE %08x, CUR_CONTROL %08x, surface %08x): off, displayd's pointer\n",
          u, ctl, rd(CUR_SURFACE_ADDRESS + o));
      radeon_cursor_hide();
      cur_ok = 0;
    }
  }
}

int radeon_cursor_live(void) { return native && cur_ok && cur_wanted && cur_live; }

void radeon_cursor_hide(void)
{
  unsigned int o;
  if (!native || !cur_shown) return;
  o = crtc_off[cand];
  mmio[(CUR_CONTROL + o) / 4] = rd(CUR_CONTROL + o) & ~CURSOR_EN;
  cur_shown = 0;
}

#else   /* not a PC */

int radeon_session(void) { return 0; }
void radeon_probe(int fixed, int w, int h) { (void)fixed; (void)w; (void)h; }
int radeon_up(unsigned long phys, unsigned long pitch, int fw, int fh, int * w, int * h, unsigned long * out)
{ (void)phys; (void)pitch; (void)fw; (void)fh; (void)w; (void)h; (void)out; return -1; }
int radeon_native(void) { return 0; }
void radeon_surface(unsigned long * out) { (void)out; }
void radeon_down(void) { }
void radeon_cursor(int x, int y, int serial, const unsigned int * px, int pw, int ph)
{ (void)x; (void)y; (void)serial; (void)px; (void)pw; (void)ph; }
void radeon_cursor_hide(void) { }
int radeon_cursor_live(void) { return 0; }

#endif
