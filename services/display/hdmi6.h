/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A Pi 5's HDMI 0 started by displayd (mynos-lm9z.11), when the firmware
   gave no screen: the display was off at boot, and the firmware sets HDMI
   up only for a display it finds then. 1920 x 1080 at 60 Hz, from the HVS's
   channel 0 (hvs6_init_own) through pixel valve 0: a display turned on
   later shows it. */

#ifndef HDMI6_H
#define HDMI6_H

/* the largest screen it gives (its framebuffer's size at most) */
#define HDMI6_MAX_W 1920
#define HDMI6_MAX_H 1080

/* a mode: its pixel clock (Hz), sizes and porches (pixels, lines), the
   syncs' polarities (1: positive), its CEA format's number (0: none) and
   whether it is 16:9 */
struct hdmi6_mode {
  unsigned int clock;
  int w, hfp, hsync, hbp, hpos;
  int h, vfp, vsync, vbp, vpos;
  int vic, wide;
};

/* the mode to start with, before the display is asked: 1920 x 1080 at
   60 Hz (CEA 16) */
void hdmi6_default(struct hdmi6_mode * m);

/* the display's mode, from its EDID (read over HDMI 0's DDC: only once
   HDMI 0 runs; the CEC block froze the SoC, the DDC's did not): its
   native CEA format if known here, else its preferred timing if it fits,
   else another CEA format it lists. 1 and *m set, or 0 (no display
   answered, or nothing here fits: *m unchanged), said in the log */
int hdmi6_choose(struct hdmi6_mode * m);

/* HDMI 0 started in mode *m (or changed to it): 0, or < 0 (said in the
   log). After hvs6_init_own at the mode's size, the channel feeding it
   on. */
int hdmi6_up(const struct hdmi6_mode * m);

/* an EDID's block 0: the screen's picture size in millimetres, from its
   first detailed timing, else from its size in centimetres (mynos-qmih,
   for the text's size): 1 and *w, *h set, or 0 when it gives none (a
   projector, a TV giving only its aspect ratio) or a size no screen has */
int edid_physical(const unsigned char * e, int * w, int * h);

/* the size hdmi6_choose read from the display's EDID: 1 and *w, *h set
   (millimetres), or 0 */
int hdmi6_physical(int * w, int * h);

#endif
