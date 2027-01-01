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
 * intel_avc: an H.264 access unit into the commands of Intel's media
 * engine (MFX: Ivy Bridge, Gen7, and Gen9), and the pictures it refers to
 * kept (doc/decisions/gpu.md, "The media engine"; mynos-rawl.6). It knows
 * no registers, no ring and no system: its caller gives memory the GT
 * sees and runs the batches. So gpud (intel_mfx.c) and a check on a Linux
 * PC with the same engine (tests/gpu/intel-avc-pc.c) use the same file.
 *
 * Progressive frames, 8 bits, 4:2:0; pictures NV12, Y-major tiles (the
 * engine writes no other).
 */
#ifndef INTEL_AVC_H
#define INTEL_AVC_H

#include <stddef.h>
#include <stdint.h>
#include "../media/h264parse.h"

struct avc_mem { unsigned char * cpu; uint64_t gpu; size_t size; void * of; };

#define AVC_SURFACES (H264_MAX_REFS + 1)
#define AVC_BATCH    (1u << 20)

struct avc_surface {
  struct avc_mem px, mv;                   /* the picture; its motion vectors (direct prediction's) */
  uint64_t id;                             /* its picture's (h264_picture), 0: free */
};

struct avc_dec {
  /* the caller's */
  int gen;                                 /* 7 or 9 */
  unsigned int mocs;                       /* Gen9: the cache policy's index << 1 */
  int max_w, max_h;                        /* (0: any) */
  void * cookie;
  int (*alloc)(void * cookie, size_t bytes, const char * who, struct avc_mem * m);   /* 4 KB aligned: 0, or -1 */
  void (*release)(void * cookie, struct avc_mem * m);
  /* the batch (its bytes, MI_BATCH_BUFFER_END counted) run to its end: 0, or -1 */
  int (*run)(void * cookie, const struct avc_mem * batch, size_t bytes, const struct avc_mem * bits, size_t bits_bytes);

  struct h264_parser p;
  int w, h;                                /* coded, as the memory below was made for */
  unsigned int pitch, chroma_row;          /* bytes; the chroma's first row */
  struct avc_surface s[AVC_SURFACES];
  int nsurf;
  struct avc_mem rows, batch, bits;        /* the row stores (four); the commands; the slices */
  /* the engine's frame stores: a reference keeps its place for as long as
     it is one (a later picture's direct prediction names it by it) */
  struct { uint64_t id; int surf; unsigned long long last; } store[16];
  unsigned long long age;
  uint32_t * b;                            /* (the batch as it is written) */
  size_t nb;
  char error[160];
};

/* an access unit (Annex B) decoded: the surface's index and *pic; -1: no
   picture in it (parameter sets); -2: d->error. The picture stays in the
   surface until the next call at least */
int avc_decode(struct avc_dec * d, const uint8_t * au, size_t n, struct h264_picture * pic);
/* surface k's picture, from (x, y) on, both even, w x h: linear NV12 */
void avc_copy_out(const struct avc_dec * d, int k, int x, int y, int w, int h, unsigned char * luma, unsigned char * chroma,
                  unsigned int pitch, int swizzled);
/* the references let go (a seek); the memory too */
void avc_forget(struct avc_dec * d);
void avc_free(struct avc_dec * d);

#endif
