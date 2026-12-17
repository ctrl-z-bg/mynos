/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/
/* the HDMI's sound of a Raspberry Pi other than a 4 (a Zero 2 W's only
   output, mynos-b66o.8): the VideoCore firmware's audio, through vchiqd's
   vcaudio/1 */
#ifndef SOUND_VCOUT_H
#define SOUND_VCOUT_H
/* the mixer's frames a block: 40 ms at 44100 Hz */
#define VC_FRAMES 1764
/* 1: vchiqd's vcaudio/1 opened at rate (stereo, 16 bits), a line on it in
   what; 0: not a Raspberry Pi, or no VideoCore audio (vchiqd waited for,
   up to 30 s) */
int vc_open(int rate, char * what, int len);
/* frames of stereo samples to the firmware: the bytes it has not played
   yet, or -1 */
int vc_write(const short * pcm, int frames);
void vc_start(void);
void vc_stop(void);
#endif
