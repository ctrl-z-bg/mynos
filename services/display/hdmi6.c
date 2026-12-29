/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A Pi 5's HDMI 0 started by displayd (hdmi6.h, mynos-lm9z.11).

   Found on the Pi 500 (BCM2712 D0) by comparing its registers after a
   boot with the TV on (the firmware's 1080p60) and one with it off (HDMI
   left at 640x480, off), in Linux's order (vc4_hdmi.c, vc4_hdmi_phy.c,
   vc4_crtc.c: bcm2712_hdmi0_variant) and with the firmware's values:

   - firmware clock 9 (the pixel clock) at 148.5 MHz (stopped with no
     display at boot);
   - the PHY: reset, its PLL's constants, 54 MHz reference, the rate
     manager's offset and the VCO divider for a 1.485 GHz TMDS (Linux's
     vc6_hdmi_phy_init: VCO 10.395 GHz, divider 7), the lanes' drive,
     powered up;
   - the HDMI core's timings (the vertical front porch in its own words at
     +0xfc and +0x108, as the firmware's, not Linux's layout);
   - pixel valve 0 at two pixels a clock (the firmware's: half the
     horizontal timings);
   - the video path on (HD's VID_CTL), the AVI infoframe (VIC 16, RGB);
   - and last the HDMI core's input FIFO as master, recentred: without it
     the TV said "no signal".

   The mode: the display's EDID read over HDMI 0's DDC (a brcmstb I2C
   block, as Linux's i2c-brcmstb.c drives it, polled), once HDMI runs:
   reading the CEC block with the display off at boot froze the SoC, the
   DDC's not (with the display off, its transfer ends unanswered). Modes
   up to 222 MHz (one PHY setting; the rate manager's offset and the VCO
   divider computed as vc6_hdmi_phy_init does), even horizontal numbers
   (the pixel valve's two pixels a clock), progressive.

   After a mode change soundd sets the audio clock and its packet again
   (it watches the timings). Not yet: the display unplugged. */

#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <mynos.h>
#include "hdmi6.h"

#ifdef __aarch64__

#define PV0_PHYS   0x107c410000UL
#define HDMI_PHYS  0x107c701000UL      /* its dvp (+0), hdmi (+0x400), phy (+0xd00) */
#define RM_PHYS    0x107c702000UL
#define PKT_PHYS   0x107c703000UL      /* its packet RAM at +0x800 */
#define HD_PHYS    0x107c720000UL
#define DDC_PHYS   0x107d508000UL      /* HDMI 0's I2C at +0x200 */

static volatile unsigned int * pv, * hd, * hdmi, * rm, * pkt, * ddc;
static int up;
static struct hdmi6_mode now;

#define DVP(o)  hdmi[(0x000 + (o)) / 4]
#define CORE(o) hdmi[(0x400 + (o)) / 4]
#define PHY(o)  hdmi[(0xd00 + (o)) / 4]
#define PV(o)   pv[(o) / 4]
#define HD(o)   hd[(o) / 4]
#define RM(o)   rm[(o) / 4]
#define PKT(o)  pkt[(0x800 + (o)) / 4]
#define DDC(o)  ddc[(0x200 + (o)) / 4]

/* the CEA formats known here: 1080p60, 720p60, 1080p50, 720p50 */
static const struct hdmi6_mode cea[] = {
  { 148500000, 1920, 88, 44, 148, 1, 1080, 4, 5, 36, 1, 16, 1 },
  { 74250000, 1280, 110, 40, 220, 1, 720, 5, 5, 20, 1, 4, 1 },
  { 148500000, 1920, 528, 44, 148, 1, 1080, 4, 5, 36, 1, 31, 1 },
  { 74250000, 1280, 440, 40, 220, 1, 720, 5, 5, 20, 1, 19, 1 },
};
#define NCEA ((int)(sizeof cea / sizeof cea[0]))

void hdmi6_default(struct hdmi6_mode * m) { *m = cea[0]; }

static void sync_(void) { __asm__ volatile ("dsb sy" : : : "memory"); }

/* the firmware's clock [id] on at rate Hz */
static int fw_clock(unsigned int id, unsigned int rate)
{
  unsigned int b[9] = { sizeof b, 0, 0x38001, 8, 8, id, 1, 0, 0 };
  unsigned int c[10] = { sizeof c, 0, 0x38002, 12, 12, id, rate, 0, 0, 0 };
  if (mynos_piFirmware(b, sizeof b) != 0 || b[1] != 0x80000000u) return -1;
  if (mynos_piFirmware(c, sizeof c) != 0 || c[1] != 0x80000000u) return -1;
  return (int)c[6];
}

/* polls word *w until (v & mask) == want, ms at most: 0, or -1 */
static int wait_for(volatile unsigned int * w, unsigned int mask, unsigned int want, int ms)
{
  for (; ms > 0; ms--) {
    if ((*w & mask) == want) return 0;
    usleep(1000);
  }
  return (*w & mask) == want ? 0 : -1;
}

/* ---- the EDID, over the DDC (I2C address 0x50) ---- */

/* one transfer of the BSC: conditions cond (its IIC_ENABLE's restart,
   no-start, no-stop bits), n bytes (32 at most), reading or writing *b:
   0, or -1 (no answer, or none within 100 ms) */
static int bsc(unsigned int chip, int rd, unsigned char * b, int n, unsigned int cond)
{
  int i, ms, r = 0;
  DDC(0x50) = (DDC(0x50) & ~2u) | 0x40;          /* CTLHI: 4-byte data registers, acks checked */
  DDC(0x00) = chip;
  DDC(0x28) = (DDC(0x28) & ~3u) | (rd ? 1 : 0);  /* CTL: the direction */
  DDC(0x24) = (unsigned)n & 0x3f;                /* CNT */
  if (!rd)
    for (i = 0; i < n; i += 4)
      DDC(0x04 + i) = (unsigned)b[i] | (i + 1 < n ? (unsigned)b[i + 1] << 8 : 0) |
                      (i + 2 < n ? (unsigned)b[i + 2] << 16 : 0) | (i + 3 < n ? (unsigned)b[i + 3] << 24 : 0);
  DDC(0x2c) = cond | 1;                          /* IIC_ENABLE: go */
  sync_();
  for (ms = 0; ms < 100 && !(DDC(0x2c) & 2); ms++) usleep(1000);
  if (!(DDC(0x2c) & 2) || (DDC(0x2c) & 4)) r = -1;   /* no end, or not acknowledged */
  if (!r && rd)
    for (i = 0; i < n; i++) b[i] = (unsigned char)(DDC(0x30 + (i & ~3)) >> 8 * (i & 3));
  DDC(0x24) = 0;
  DDC(0x2c) = 0;
  sync_();
  return r;
}

/* the EDID's block [blk] (128 bytes): 0, or -1 */
static int edid_block(int blk, unsigned char * out)
{
  unsigned char off = (unsigned char)(blk * 128);
  int k, sum = 0;
  if (!ddc && !(ddc = mynos_mapPhysical(DDC_PHYS, 1))) return -1;
  /* the offset written, then 128 bytes read in four (as Linux's
     brcmstb_i2c_xfer: restart and no stop, then no stop, then no start) */
  if (bsc(0xa0, 0, &off, 1, 0x50) < 0) return -1;
  for (k = 0; k < 4; k++)
    if (bsc(0xa1, 1, out + 32 * k, 32, k == 0 ? 0x10 : k < 3 ? 0x30 : 0x20) < 0) return -1;
  for (k = 0; k < 128; k++) sum += out[k];
  return (sum & 255) == 0 ? 0 : -1;
}

/* a detailed timing (18 bytes) as a mode, if it fits here: 1, else 0 */
static int from_dtd(const unsigned char * x, struct hdmi6_mode * m)
{
  unsigned int clock = (unsigned)(x[0] | x[1] << 8) * 10000;
  int ha = x[2] | (x[4] >> 4) << 8, hb = x[3] | (x[4] & 15) << 8;
  int va = x[5] | (x[7] >> 4) << 8, vb = x[6] | (x[7] & 15) << 8;
  int hfp = x[8] | (x[11] >> 6) << 8, hs = x[9] | (x[11] >> 4 & 3) << 8;
  int vfp = (x[10] >> 4) | (x[11] >> 2 & 3) << 4, vs = (x[10] & 15) | (x[11] & 3) << 4;
  if (clock == 0 || clock > 222000000 || (x[17] & 0x80) || (x[17] & 0x18) != 0x18) return 0;
  if (ha > HDMI6_MAX_W || va > HDMI6_MAX_H || ha < 640 || va < 400) return 0;
  if ((ha | hfp | hs | (hb - hfp - hs)) & 1 || hb - hfp - hs <= 0 || vb - vfp - vs <= 0) return 0;
  m->clock = clock;
  m->w = ha; m->hfp = hfp; m->hsync = hs; m->hbp = hb - hfp - hs; m->hpos = (x[17] >> 1) & 1;
  m->h = va; m->vfp = vfp; m->vsync = vs; m->vbp = vb - vfp - vs; m->vpos = (x[17] >> 2) & 1;
  m->vic = 0;
  m->wide = ha * 9 == va * 16;
  return 1;
}

int edid_physical(const unsigned char * e, int * w, int * h)
{
  const unsigned char * d = e + 54;
  int mw = 0, mh = 0;
  if (d[0] | d[1]) {                             /* a detailed timing */
    mw = d[12] | (d[14] >> 4) << 8;
    mh = d[13] | (d[14] & 15) << 8;
  }
  if (mw < 50 || mh < 30) { mw = e[21] * 10; mh = e[22] * 10; }
  /* (an aspect ratio in the timing's size, 16 x 9; a size no screen has) */
  if (mw < 50 || mh < 30 || mw > 4000 || mh > 3000) return 0;
  *w = mw; *h = mh;
  return 1;
}

static int phys_w, phys_h;

int hdmi6_physical(int * w, int * h)
{
  if (!phys_w) return 0;
  *w = phys_w; *h = phys_h;
  return 1;
}

int hdmi6_choose(struct hdmi6_mode * m)
{
  unsigned char e[128], x[128];
  char name[14] = "";
  int i, k, nvic = 0, native = 0, have_x;
  unsigned char vics[32];
  struct hdmi6_mode dtd;
  int dtd_ok;
  if (!up || edid_block(0, e) < 0 || e[0] != 0 || e[1] != 0xff || e[7] != 0) {
    mynos_log("displayd: HDMI 0: no EDID (no display answered)\n");
    return 0;
  }
  if (!edid_physical(e, &phys_w, &phys_h)) phys_w = phys_h = 0;
  for (i = 0; i < 4; i++) {                      /* its name */
    const unsigned char * d = e + 54 + 18 * i;
    if (d[0] == 0 && d[1] == 0 && d[3] == 0xfc) {
      for (k = 0; k < 13 && d[5 + k] != '\n'; k++) name[k] = (char)d[5 + k];
      name[k] = 0;
      while (k > 0 && name[k - 1] == ' ') name[--k] = 0;
    }
  }
  dtd_ok = from_dtd(e + 54, &dtd);
  /* its CEA extension: the formats it takes (each SVD's number, 0x80 its native) */
  have_x = e[126] >= 1 && edid_block(1, x) == 0 && x[0] == 2;
  if (have_x)
    for (i = 4; i < x[2] && i < 127; i += 1 + (x[i] & 31))
      if (x[i] >> 5 == 2)
        for (k = 1; k <= (x[i] & 31) && i + k < 127 && nvic < 32; k++) {
          vics[nvic] = x[i + k];
          if ((x[i + k] & 0x80) && !native) native = x[i + k] & 0x7f;
          nvic++;
        }
  /* its native format, if known here */
  for (k = 0; native && k < NCEA; k++)
    if (cea[k].vic == native) {
      *m = cea[k];
      mynos_log("displayd: HDMI 0: %s: its native format, CEA %d, %dx%d\n", name[0] ? name : "the display", native, m->w, m->h);
      return 1;
    }
  /* its preferred timing, if it fits */
  if (dtd_ok) {
    *m = dtd;
    mynos_log("displayd: HDMI 0: %s: its preferred timing, %dx%d, %u kHz\n", name[0] ? name : "the display", m->w, m->h, m->clock / 1000);
    return 1;
  }
  /* another format it takes */
  for (k = 0; k < NCEA; k++)
    for (i = 0; i < nvic; i++)
      if ((vics[i] & 0x7f) == cea[k].vic) {
        *m = cea[k];
        mynos_log("displayd: HDMI 0: %s: CEA %d, %dx%d\n", name[0] ? name : "the display", m->vic, m->w, m->h);
        return 1;
      }
  mynos_log("displayd: HDMI 0: %s: no mode of its EDID fits here\n", name[0] ? name : "the display");
  return 0;
}

static int same(const struct hdmi6_mode * a, const struct hdmi6_mode * b)
{
  return a->clock == b->clock && a->w == b->w && a->h == b->h && a->hfp == b->hfp && a->hsync == b->hsync &&
         a->hbp == b->hbp && a->vfp == b->vfp && a->vsync == b->vsync && a->vbp == b->vbp &&
         a->hpos == b->hpos && a->vpos == b->vpos && a->vic == b->vic;
}

int hdmi6_up(const struct hdmi6_mode * m)
{
  static const unsigned int pll_misc[9] = {
    0x810c6000, 0x00b8c451, 0x46402e31, 0x00b8c005, 0x42410261,
    0xcc021001, 0xc8301c80, 0xb0804444, 0xf80f8000
  };
  unsigned char pb[14];
  unsigned int avi[3], drift, sum;
  unsigned long long vco, rmo;
  unsigned int div, mn;
  int i, r;
  if (up && same(m, &now)) return 0;
  if (!(mynos_piDevices() & MYNOS_PI_RP1)) return -1;
  if ((!pv && !(pv = mynos_mapPhysical(PV0_PHYS, 1))) || (!hd && !(hd = mynos_mapPhysical(HD_PHYS, 1))) ||
      (!hdmi && !(hdmi = mynos_mapPhysical(HDMI_PHYS, 1))) || (!rm && !(rm = mynos_mapPhysical(RM_PHYS, 1))) ||
      (!pkt && !(pkt = mynos_mapPhysical(PKT_PHYS, 1)))) {
    mynos_log("displayd: HDMI's registers not mapped: no screen\n");
    return -1;
  }
  if (up) {                                      /* another mode: the video off first */
    PV(0x004) = 0;
    PV(0x000) &= ~1u;
    HD(0x044) &= ~(1u << 31);
    sync_();
    usleep(20000);
    up = 0;
  }
  if ((r = fw_clock(9, m->clock)) <= 0) {
    mynos_log("displayd: the firmware's pixel clock refused (%d): no screen\n", r);
    return -1;
  }
  /* reset, packets off, pixels stopped (vc5_hdmi_reset) */
  HD(0x000) = 0;
  CORE(0x0c4) = 0x00010000;                     /* RAM_PACKET_CONFIG: enabled, none yet */
  DVP(0x0bc) = 3;                               /* CLOCK_STOP */
  sync_();
  /* the PHY (vc6_hdmi_phy_init, 148.5 MHz) */
  PHY(0x000) = 0;
  PHY(0x004) = 0;
  PHY(0x028) = 0x10;                            /* POST_KDIV: bypass */
  for (i = 0; i < 9; i++) PHY(0x060 + 4 * i) = pll_misc[i];
  PHY(0x01c) = 0x2036;                          /* PLL_REFCLK: CMOS, 54 MHz */
  PHY(0x000) = 0x7f;                            /* RESET_CTL */
  /* the VCO between 8 and 12 GHz, its divider the middle one that fits
     (1080p60: 7, 10.395 GHz); the rate manager's offset in 9.22 */
  for (div = 0; (unsigned long long)m->clock * div * 10 < 8000000000ULL; div++) ;
  for (mn = div; (unsigned long long)m->clock * (div + 1) * 10 < 12000000000ULL; div++) ;
  div = mn + (div - mn) / 2;
  vco = (unsigned long long)m->clock * div * 10;
  rmo = ((vco * 2) << 22) / 54000000ULL >> 2;
  RM(0x018) = 0x80000000u | (unsigned)(rmo & 0x7fffffff);   /* RM_OFFSET: only */
  PHY(0x02c) = 0x400 | div;                     /* VCOCLK_DIV: on */
  PHY(0x044) = 0;                               /* PLL_CFG */
  PHY(0x028) = 9;                               /* POST_KDIV */
  for (i = 0; i < 4; i++) PHY(0x008 + 4 * i) = 0x80828700;   /* CTL_0..2, CK */
  PHY(0x054) = 0;                               /* TMDS_CLK_WORD_SEL */
  PHY(0x004) = 0x1cf;                           /* POWERUP_CTL */
  PHY(0x194) = 1;                               /* PLL_POWERUP_CTL */
  PHY(0x190) = 0;                               /* PLL_RESET_CTL */
  sync_();
  PHY(0x190) = 1;
  sync_();
  usleep(20000);
  /* the core's timings (1080p60's: 0x0058c780 0x0094002c 0x05000438 0x24 4) */
  CORE(0x0ec) = (unsigned)m->vpos << 15 | (unsigned)m->hpos << 14 | (unsigned)m->w | (unsigned)m->hfp << 16;
  CORE(0x0f0) = (unsigned)m->hbp << 16 | (unsigned)m->hsync;
  CORE(0x0f4) = (unsigned)m->vsync << 24 | (unsigned)m->h;  CORE(0x0f8) = (unsigned)m->vbp;  CORE(0x0fc) = (unsigned)m->vfp;
  CORE(0x100) = (unsigned)m->vsync << 24 | (unsigned)m->h;  CORE(0x104) = (unsigned)m->vbp;  CORE(0x108) = (unsigned)m->vfp;
  CORE(0x110) = 2;
  CORE(0x124) = 0x02000201;
  DVP(0x0bc) = 0;                               /* CLOCK_STOP: pixels go */
  sync_();
  /* pixel valve 0, two pixels a clock */
  PV(0x000) = 0x00048002;                       /* off, its FIFO cleared */
  PV(0x00c) = (unsigned)(m->hbp / 2) << 16 | (unsigned)(m->hsync / 2);   /* HORZA: back, sync */
  PV(0x010) = (unsigned)(m->hfp / 2) << 16 | (unsigned)(m->w / 2);       /* HORZB: front, active */
  PV(0x004) = 2;                                /* V_CONTROL: continuous */
  PV(0x008) = 0;
  PV(0x014) = (unsigned)m->vbp << 16 | (unsigned)m->vsync;               /* VERTA */
  PV(0x018) = (unsigned)m->vfp << 16 | (unsigned)m->h;                   /* VERTB */
  PV(0x034) = 0x20;                             /* MUX_CFG */
  PV(0x094) = 0x101;                            /* PIPE_INIT_CTRL */
  PV(0x06c) = (unsigned)(m->w / 2);
  PV(0x000) = 0x07174002;
  sync_();
  PV(0x000) = 0x07174001;                       /* on */
  PV(0x004) = 3;                                /* video on */
  HD(0x044) = 0x80010000 | (m->vpos ? 0 : 1u << 28) | (m->hpos ? 0 : 1u << 27);   /* VID_CTL: on, blanking inserted, syncs low */
  sync_();
  usleep(50000);
  /* the AVI infoframe (packet 2: version 2, 13 bytes): RGB, the active
     format, BT.709 and 16:9 or none, IT content, the format's number */
  memset(pb, 0, sizeof pb);
  pb[1] = 0x10;
  pb[2] = m->wide ? 0xa8 : 0x88;
  pb[3] = 0x80;
  pb[4] = (unsigned char)m->vic;
  for (sum = 0x82 + 0x02 + 0x0d, i = 1; i < 14; i++) sum += pb[i];
  pb[0] = (unsigned char)(256 - (sum & 255));
  avi[0] = 0x000d0282;
  avi[1] = (unsigned)pb[0] | (unsigned)pb[1] << 8 | (unsigned)pb[2] << 16 | (unsigned)pb[3] << 24;
  avi[2] = (unsigned)pb[4] | (unsigned)pb[5] << 8 | (unsigned)pb[6] << 16;
  for (i = 0; i < 9; i++) PKT(0x048 + 4 * i) = i < 3 ? avi[i] : 0;
  CORE(0x0c4) |= 0x00010004;                    /* (soundd's audio infoframe kept) */
  /* HDMI mode, and its scheduler running */
  CORE(0x0e8) = (CORE(0x0e8) & ~2u) | 1;
  sync_();
  if (wait_for(&CORE(0x0e8), 2, 2, 1000) < 0)
    mynos_log("displayd: HDMI's scheduler not running (%08x)\n", CORE(0x0e8));
  /* the input FIFO: master, recentred (vc4_hdmi_recenter_fifo) */
  CORE(0x07c) = 1;
  sync_();
  usleep(5000);
  drift = CORE(0x07c) & 0xefff;
  CORE(0x07c) = drift & ~0x40u;
  CORE(0x07c) = drift | 0x40;
  usleep(1100);
  CORE(0x07c) = drift & ~0x40u;
  CORE(0x07c) = drift | 0x40;
  sync_();
  if (wait_for(&CORE(0x07c), 1u << 14, 1u << 14, 20) < 0) {
    mynos_log("displayd: HDMI's FIFO not recentred (%08x): no screen\n", CORE(0x07c));
    return -1;
  }
  up = 1;
  now = *m;
  mynos_log("displayd: HDMI 0 started by displayd: %dx%d at %u Hz (no screen from the firmware at boot)\n",
            m->w, m->h, (unsigned)((unsigned long long)m->clock * 10 / ((unsigned long long)(m->w + m->hfp + m->hsync + m->hbp) *
                                                                    (m->h + m->vfp + m->vsync + m->vbp)) + 5) / 10);
  return 0;
}

#else

void hdmi6_default(struct hdmi6_mode * m) { memset(m, 0, sizeof *m); m->w = HDMI6_MAX_W; m->h = HDMI6_MAX_H; }
int hdmi6_choose(struct hdmi6_mode * m) { (void)m; return 0; }
int hdmi6_up(const struct hdmi6_mode * m) { (void)m; return -1; }

#endif
