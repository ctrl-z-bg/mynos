/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* vencbench [W H [FPS [FRAMES]]]: what encoding a call's video costs here
   (venc.c, as rtcd encodes it): FRAMES pictures (300) of a moving scene
   with a camera's grain, W x H (640x360) at FPS (15); the processor time
   the encoding took (the pictures' drawing not counted), as a share of a
   processor at that rate, and the bytes made. make -C services/rtc
   obj/vencbench */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "venc.h"

static double cpu_s(void)
{
  struct timespec t;
  clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &t);
  return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

int main(int argc, char ** argv)
{
  int w = argc > 2 ? atoi(argv[1]) : 640, h = argc > 2 ? atoi(argv[2]) : 360;
  int fps = argc > 3 ? atoi(argv[3]) : 15, n = argc > 4 ? atoi(argv[4]) : 300, f, x, y, keys = 0, frames = 0;
  uint8_t * pic = malloc((size_t)w * h * 3 / 2), * out = malloc(1 << 20);
  struct venc * v = venc_new(w, h, fps, 500);
  unsigned seed = 1;
  long long bytes = 0;
  double spent = 0;
  if (!pic || !out || !v || fps < 1 || n < 1) { fprintf(stderr, "vencbench: no encoder for %dx%d\n", w, h); return 1; }
  for (f = 0; f < n; f++) {
    int key, len;
    double t;
    /* (a gradient sliding, a square moving, and grain: a camera's noise) */
    for (y = 0; y < h; y++)
      for (x = 0; x < w; x++) {
        int sx = (f * 5) % (w - 80), sq = x > sx && x < sx + 80 && y > h / 3 && y < h / 3 + 80;
        seed = seed * 1103515245u + 12345u;
        pic[y * w + x] = (uint8_t)((sq ? 40 : 60 + ((x + y + f * 3) & 127)) + (int)(seed >> 28));
      }
    for (y = 0; y < h / 2; y++)
      for (x = 0; x < w / 2; x++) {
        pic[w * h + y * (w / 2) + x] = (uint8_t)(110 + x * 40 / (w / 2));
        pic[w * h + (w / 2) * (h / 2) + y * (w / 2) + x] = (uint8_t)(140 - y * 30 / (h / 2));
      }
    t = cpu_s();
    len = venc_encode(v, pic, (long long)f * 1000000 / fps, 0, out, 1 << 20, &key);
    spent += cpu_s() - t;
    if (len > 0) { bytes += len; keys += key; frames++; }
  }
  printf("vencbench: %d pictures %dx%d at %d a second: %.1f ms each, %.1f%% of a processor; "
         "%d frames (%d key), %.0f kbit/s\n", n, w, h, fps, spent * 1000 / n, spent * fps * 100 / n,
         frames, keys, bytes * 8.0 * fps / n / 1000);
  free(pic);
  free(out);
  venc_free(v);
  return 0;
}
