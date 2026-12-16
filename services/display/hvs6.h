/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The Pi 5's display controller, the HVS (BCM2712 D0), driven by displayd
   beside the firmware (mynos-lm9z.11.1): the firmware's screen stays one
   layer of a display list of displayd's own, with other layers under it
   (a video, YUV 4:2:0, scaled and converted by the HVS). Where the
   screen's pixels have alpha 0 the layer under it shows; everywhere
   else the screen covers it, windows and the pointer over a video too.
   Elsewhere (QEMU, a PC, a Pi 3 or 4, a BCM2712 C0 for now): no layers,
   hvs6_init says so, displayd does as before. */

#ifndef HVS6_H
#define HVS6_H

#define HVS6_LAYERS 2                 /* layers under the screen */

/* a picture in memory the HVS reads (mynos_dmaAlloc's physical
   addresses): YUV 4:2:0 in three planes, its rows pitch[] bytes apart */
struct hvs6_picture {
  unsigned long plane[3];
  int pitch[3];
  int width, height;
  int colours;                         /* 0 BT.601, 1 BT.709, 2 BT.2020; + 3: full range */
};

/* 0: the HVS is there and the firmware's screen found in its list
   (fb_phys, the framebuffer's physical address, w x h); then the layers
   may be used. Else <0 (said in the log), and no layer ever. */
int hvs6_init(unsigned long fb_phys, int w, int h);
/* the same with no screen from the firmware (a display off at boot):
   displayd's own framebuffer (fb_phys, w x h, 32 bits a pixel) shown by
   the HVS, its channel 0 started at that size; HDMI is hdmi6's */
int hvs6_init_own(unsigned long fb_phys, int w, int h);
int hvs6_ready(void);

/* layer [i] (0: the lowest): the picture's rectangle (sx, sy, sw, sh) shown
   at (dx, dy) as dw x dh on the screen (clipped to it); NULL: off. Takes
   effect at hvs6_commit. */
void hvs6_layer(int i, const struct hvs6_picture * p, int sx, int sy, int sw, int sh,
                int dx, int dy, int dw, int dh);

/* the list as the layers say, shown from the next frame (never half of
   one), by a thread of hvs6's: returns at once (the layers changed again
   before that frame: their latest state shown) */
void hvs6_commit(void);

/* the firmware's own list again (the session's end, a reboot): the
   layers off */
void hvs6_release(void);

#endif
