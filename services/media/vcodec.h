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
 * vcodec.h: mediad's video decoders (doc/decisions/media.md, choices 2
 * and 4; V1): a container's video packets (struct vpacket, media.h) in,
 * pictures out (8-bit Y, U and V planes), and a picture converted to the
 * display's pixels (0xRRGGBB), scaled to a box. Apart from the service,
 * so that mediatool decodes with the same code.
 */

#ifndef VCODEC_H
#define VCODEC_H

#include <stddef.h>

/* a decoded picture: its planes (U and V subsampled by 1 << xs across,
   1 << ys down), its size, its colours (BT.601 or BT.709's matrix; full
   range or the studio's 16-235), its presentation time (microseconds) */
struct vpicture {
  const unsigned char * plane[3];
  int stride[3];
  int width, height;
  int xs, ys;
  int bt709, full_range;
  long long pts;
};

struct vdec;

/* a decoder for a codec (VCODEC_*), its configuration (the container's:
   CodecPrivate, avcC), its pictures' size as the container says it (a
   hardware decoder's: 0 if not known), with threads of its own (1:
   none), for process whom (the client's client, only said to a hardware
   decoder: gputop shows it; 0: this one): NULL with *err if it cannot be */
struct vdec * vdec_open(int codec, const unsigned char * config, size_t len, int width, int height, int threads,
                        int whom, const char ** err);
/* a packet decoded: 0, or -1 with *err (a corrupt packet: the decoder
   goes on with the next key frame) */
int vdec_send(struct vdec * d, const unsigned char * p, size_t n, long long pts, const char ** err);
/* the next picture decoded: 1 (*pic valid until the next send), or 0 */
int vdec_receive(struct vdec * d, struct vpicture * pic);
/* the packets ended: the pictures it holds back come out (receive) */
void vdec_flush(struct vdec * d);
/* its state forgotten (a seek): the next packet must be a key frame */
void vdec_reset(struct vdec * d);
void vdec_close(struct vdec * d);

/* H.264's packets already in Annex B (start codes), not length-prefixed
   as avcC's (a decoder of decode/1's: vdectest) */
void vdec_annexb(struct vdec * d);
/* a driver's hardware decoder (decode/1) for H.264 and HEVC, for the decoders
   opened from now on: 0 never, 1 if one takes the stream (the default;
   MEDIA_HW=0 in the environment: never), 2 only (vdec_open fails
   without one: vdeccheck) */
void vcodec_hw(int mode);
/* 1 if a driver decodes HEVC here (decode-hevc/1): there is no decoder of
   ours for it */
int vcodec_hevc(void);
/* the videos decoded in hardware here, by the drivers' caps (decode/1,
   decode-hevc/1; mynos-gyzz.30): up to max, their number (0: software
   only, or MEDIA_HW=0) */
struct vcodec_hwcaps {
  char codec[16];                  /* "h264", "hevc" */
  int width, height;               /* the largest picture */
  int profiles;                    /* (decode1.h's D1_PROFILE_* for H.264; 0: not said) */
  long long rate;                  /* pixels a second it keeps up with (0: not said) */
};
int vcodec_hw_video(struct vcodec_hwcaps * out, int max);

/* the decoders' frame buffers from the caller (mynos-lm9z.11.5: a display
   layer's memory, the pictures shown where they are decoded): VP9's
   (libvpx's external frame buffers) and AV1's at 8 bits 4:2:0 (dav1d's
   picture allocator), for the decoders opened from now on. get: bytes,
   zeroed, aligned to 64, and a handle (not NULL) for put; NULL: refused
   (then malloc's). Thread-safe (dav1d's frame threads put). */
struct vbuf_ops {
  void * (*get)(void * cookie, size_t bytes, void ** handle);
  void (*put)(void * cookie, void * handle);
};
void vcodec_buffers(const struct vbuf_ops * ops);
/* the cookie given to get and put for this decoder's buffers */
void vdec_set_cookie(struct vdec * d, void * cookie);
/* the codec's name */
const char * vcodec_name(int codec);
const char * vcodec_converter(void);   /* YUV to RGB's: "SSSE3, 16-bit", "AVX2", "NEON"... */
/* a decoder's: its codec's, and whose (the VideoCore's) */
const char * vdec_name(const struct vdec * d);

/* a picture to pixels (0xRRGGBB), scaled to w x h (bilinear), a row
   every `pitch` pixels */
void vpicture_rgb(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch);
/* the same, in bands of rows on up to [threads] threads (a pool kept) */
void vpicture_rgb_par(const struct vpicture * pic, unsigned int * out, int w, int h, int pitch, int threads);
/* the processors online, 1 to 8: the decoders' threads, the bands */
int vcodec_cpus(void);

#endif
