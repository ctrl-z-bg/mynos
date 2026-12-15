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

   Not yet: the display's EDID (its modes: 1080p60 fixed), audio, a mode
   change, the display unplugged. Reading the CEC or the DDC's I2C block
   with the display off at boot froze the SoC: not touched. */

#include <stdio.h>
#include <unistd.h>
#include <mynos.h>
#include "hdmi6.h"

#ifdef __aarch64__

#define PV0_PHYS   0x107c410000UL
#define HDMI_PHYS  0x107c701000UL      /* its dvp (+0), hdmi (+0x400), phy (+0xd00) */
#define RM_PHYS    0x107c702000UL
#define PKT_PHYS   0x107c703000UL      /* its packet RAM at +0x800 */
#define HD_PHYS    0x107c720000UL

static volatile unsigned int * pv, * hd, * hdmi, * rm, * pkt;
static int up;

#define DVP(o)  hdmi[(0x000 + (o)) / 4]
#define CORE(o) hdmi[(0x400 + (o)) / 4]
#define PHY(o)  hdmi[(0xd00 + (o)) / 4]
#define PV(o)   pv[(o) / 4]
#define HD(o)   hd[(o) / 4]
#define RM(o)   rm[(o) / 4]
#define PKT(o)  pkt[(0x800 + (o)) / 4]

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

int hdmi6_up(void)
{
  static const unsigned int pll_misc[9] = {
    0x810c6000, 0x00b8c451, 0x46402e31, 0x00b8c005, 0x42410261,
    0xcc021001, 0xc8301c80, 0xb0804444, 0xf80f8000
  };
  /* the AVI infoframe: RGB, BT.709, 16:9, VIC 16 (1080p60), as the firmware's */
  static const unsigned int avi[3] = { 0x000d0282, 0x80a81027, 0x00000010 };
  unsigned int drift;
  int i, r;
  if (up) return 0;
  if (!(mynos_piDevices() & MYNOS_PI_RP1)) return -1;
  if ((!pv && !(pv = mynos_mapPhysical(PV0_PHYS, 1))) || (!hd && !(hd = mynos_mapPhysical(HD_PHYS, 1))) ||
      (!hdmi && !(hdmi = mynos_mapPhysical(HDMI_PHYS, 1))) || (!rm && !(rm = mynos_mapPhysical(RM_PHYS, 1))) ||
      (!pkt && !(pkt = mynos_mapPhysical(PKT_PHYS, 1)))) {
    mynos_log("displayd: HDMI's registers not mapped: no screen\n");
    return -1;
  }
  if ((r = fw_clock(9, 148500000)) <= 0) {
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
  RM(0x018) = 0x98100000;                       /* RM_OFFSET: only | VCO 10.395 GHz */
  PHY(0x02c) = 0x407;                           /* VCOCLK_DIV: on, 7 */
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
  /* the core's timings: 1920 (88 148 44), 1080 (4 36 5) */
  CORE(0x0ec) = 0x0058c780;                     /* HORZA: + syncs, 1920, front 88 */
  CORE(0x0f0) = 0x0094002c;                     /* HORZB: back 148, sync 44 */
  CORE(0x0f4) = 0x05000438;  CORE(0x0f8) = 0x24;  CORE(0x0fc) = 4;   /* VERTA0, VERTB0, front */
  CORE(0x100) = 0x05000438;  CORE(0x104) = 0x24;  CORE(0x108) = 4;   /* VERTA1, VERTB1, front */
  CORE(0x110) = 2;
  CORE(0x124) = 0x02000201;
  DVP(0x0bc) = 0;                               /* CLOCK_STOP: pixels go */
  sync_();
  /* pixel valve 0, two pixels a clock */
  PV(0x000) = 0x00048002;                       /* off, its FIFO cleared */
  PV(0x00c) = 0x004a0016;                       /* HORZA: back 74, sync 22 */
  PV(0x010) = 0x002c03c0;                       /* HORZB: front 44, 960 */
  PV(0x004) = 2;                                /* V_CONTROL: continuous */
  PV(0x008) = 0;
  PV(0x014) = 0x00240005;                       /* VERTA: back 36, sync 5 */
  PV(0x018) = 0x00040438;                       /* VERTB: front 4, 1080 */
  PV(0x034) = 0x20;                             /* MUX_CFG */
  PV(0x094) = 0x101;                            /* PIPE_INIT_CTRL */
  PV(0x06c) = 0x3c0;
  PV(0x000) = 0x07174002;
  sync_();
  PV(0x000) = 0x07174001;                       /* on */
  PV(0x004) = 3;                                /* video on */
  HD(0x044) = 0x80010000;                       /* VID_CTL: on, blanking inserted */
  sync_();
  usleep(50000);
  /* the AVI infoframe (packet 2), then the packets on */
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
  mynos_log("displayd: HDMI 0 started by displayd: %dx%d at 60 Hz (no screen from the firmware at boot)\n",
            HDMI6_W, HDMI6_H);
  return 0;
}

#else

int hdmi6_up(void) { return -1; }

#endif
