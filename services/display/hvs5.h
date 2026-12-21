/*
  MyNOS
  Copyright (C) 2026
  Alessandro Tommasi <alessandro.tommasi@gmail.com>

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* The Pi 4's (and 400's) display controller, the HVS (BCM2711, Linux's
   VC4_GEN_5), driven by displayd beside the firmware as hvs6 drives the
   Pi 5's (mynos-0fhx): the firmware's list kept, under its screen
   element the video layers (vlayer.h), the screen given per-pixel alpha.
   Its init says vl_use when it succeeds; elsewhere it fails, saying so,
   and displayd does as without layers. */

#ifndef HVS5_H
#define HVS5_H

/* 0: the HVS is there, the firmware's screen (fb_phys, w x h, 32 bits a
   pixel) found in the list of the channel feeding HDMI; the layers then
   in use (vl_use). Else < 0, said in the log. */
int hvs5_init(unsigned long fb_phys, int w, int h);

/* 0 and the size of the mode HDMI is driven at (the HVS channel feeding
   it), before or during a session (mynos-1fj6); -1 where there is none */
int hvs5_output(int * w, int * h);

#endif
