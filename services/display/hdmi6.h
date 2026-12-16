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

#define HDMI6_W 1920
#define HDMI6_H 1080

/* 0: HDMI 0 runs (started now, or already); < 0: it could not (said in
   the log). After hvs6_init_own, the channel feeding it on. */
int hdmi6_up(void);

#endif
