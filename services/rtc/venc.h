/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* venc.h: a call's video encoded (doc/decisions/webrtc.md, choice 13):
   libvpx's VP8 encoder, real time, constant rate, key frames when asked */
#ifndef VENC_H
#define VENC_H

#include <stdint.h>

struct venc;

/* an encoder for I420 pictures of w x h at fps, kbps its rate: NULL if not */
struct venc * venc_new(int w, int h, int fps, int kbps);
/* a picture (I420, rows unpadded), its time in microseconds, a key frame
   asked for or not: its frame into out (at most cap bytes): its bytes (0:
   none, the encoder dropped the picture to keep its rate; -1 an error),
   *key whether it is a key frame */
int venc_encode(struct venc * v, const uint8_t * i420, long long us, int key, uint8_t * out, int cap, int * key_out);
/* the rate changed (kbps) */
void venc_rate(struct venc * v, int kbps);
void venc_free(struct venc * v);

#endif
