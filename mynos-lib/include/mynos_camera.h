/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/* camera/1: a camera's pictures (doc/decisions/webrtc.md, choice 13).
   A camera's driver (tests/camera/testcam, a test pattern; services/uvc/
   uvcd, a USB camera's) registers "camera" and answers camera/1; only mediad,
   the process that registered "media", may open it (mediad gives the
   pictures to the pages the user allowed, as it records the microphone
   for them).

   open (width:I, height:I, fps:I) -> (width:I, height:I, fps:I, bytes:I):
     the pictures as near that size and rate as the camera gives, no
     larger; then, on the same connection, the camera's ring (a shared
     message of bytes: the header below, then CAMERA_SLOTS pictures),
     that the driver fills while the header's wanted is 1. One opener at a
     time: an open while one is open is refused (busy).
   close U -> U: the ring is the driver's no more (it stops writing; the
     opener frees its message).
   info U -> (name:S, width:I, height:I, fps:I): the camera's name, its
     largest pictures and their rate.

   A picture is I420: the Y plane (width x height), then U and V
   (width/2 x height/2 each), rows without padding; width and height even.
   The writer fills slot seq % CAMERA_SLOTS, then sets that slot's seq and
   time, then the header's seq (release); a reader takes the newest
   (seq - 1), copies it, and keeps it only if the slot's seq has not
   changed meanwhile (the writer three pictures ahead). */

#ifndef MYNOS_CAMERA_H
#define MYNOS_CAMERA_H

#include <stdint.h>
#include <string.h>

#define CAMERA_PROTOCOL "camera/1"
#define CAMERA_OPEN  0
#define CAMERA_CLOSE 1
#define CAMERA_INFO  2

#define CAMERA_MAGIC 0x434D5231u              /* "CMR1" */
#define CAMERA_SLOTS 3
#define CAMERA_HEADER 4096                    /* the pictures start a page in */

struct mynos_camera_ring {
  uint32_t magic;
  uint32_t width, height, fps;                /* the pictures' (open's answer) */
  uint32_t picture;                           /* a picture's bytes, width * height * 3 / 2 */
  uint32_t slot;                              /* a slot's bytes (a picture's, whole pages) */
  uint32_t seq;                               /* pictures written, mod 2^32 (the writer's) */
  uint32_t wanted;                            /* the opener's: 1 while it wants pictures */
  uint32_t slot_seq[CAMERA_SLOTS];            /* each slot's picture's seq + 1 (0: none yet) */
  uint32_t pad0;
  uint64_t slot_us[CAMERA_SLOTS];             /* when each was taken (CLOCK_MONOTONIC, us) */
};

/* a ring's bytes for pictures of w x h */
static inline uint32_t mynos_camera_slot_bytes(uint32_t w, uint32_t h)
{
  return (w * h * 3 / 2 + 4095) / 4096 * 4096;
}
static inline uint32_t mynos_camera_ring_bytes(uint32_t w, uint32_t h)
{
  return CAMERA_HEADER + CAMERA_SLOTS * mynos_camera_slot_bytes(w, h);
}
static inline uint8_t * mynos_camera_slot(struct mynos_camera_ring * r, uint32_t i)
{
  return (uint8_t *)r + CAMERA_HEADER + (i % CAMERA_SLOTS) * r->slot;
}

/* (the reader's) the newest picture, copied into out (r->picture bytes),
   if it is newer than *seen: 1 (and *seen, *us its), 0 none newer */
static inline int mynos_camera_take(struct mynos_camera_ring * r, uint8_t * out, uint32_t * seen, uint64_t * us)
{
  int tries;
  for (tries = 0; tries < 3; tries++) {
    uint32_t s = __atomic_load_n(&r->seq, __ATOMIC_ACQUIRE), i;
    if (s == 0 || s == *seen) return 0;
    i = (s - 1) % CAMERA_SLOTS;
    if (__atomic_load_n(&r->slot_seq[i], __ATOMIC_ACQUIRE) != s) continue;
    memcpy(out, mynos_camera_slot(r, i), r->picture);
    if (__atomic_load_n(&r->slot_seq[i], __ATOMIC_ACQUIRE) != s) continue;
    *seen = s;
    if (us) *us = r->slot_us[i];
    return 1;
  }
  return 0;
}

/* (the writer's) the slot the next picture goes into; then publish it */
static inline uint8_t * mynos_camera_next(struct mynos_camera_ring * r)
{
  uint32_t i = r->seq % CAMERA_SLOTS;
  __atomic_store_n(&r->slot_seq[i], 0, __ATOMIC_RELEASE);
  return mynos_camera_slot(r, i);
}
static inline void mynos_camera_publish(struct mynos_camera_ring * r, uint64_t us)
{
  uint32_t s = r->seq + 1, i = r->seq % CAMERA_SLOTS;
  r->slot_us[i] = us;
  __atomic_store_n(&r->slot_seq[i], s, __ATOMIC_RELEASE);
  __atomic_store_n(&r->seq, s, __ATOMIC_RELEASE);
}

#endif
