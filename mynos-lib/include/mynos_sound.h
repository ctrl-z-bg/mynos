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

/*
 * mynos_sound.h: a C client of soundd (sound/1, services/sound): a
 * stream whose samples go through a ring shared with soundd (open_shared,
 * doc/decisions/media.md, choice 5), without a request per write.
 *
 * The ring is a shared message: a header of MYNOS_SOUND_RING_HEADER
 * bytes, then the frames (stereo, 16-bit signed little-endian samples, at
 * the stream's rate). The client writes frames at `written`, then moves
 * `written` on; soundd reads them at `read`, then moves `read` on. Both
 * count frames since the start, modulo 2^32; what the ring holds is
 * written - read, never more than its frames. Each side reads the other's
 * counter with acquire and writes its own with release.
 *
 *   mynos_sound_ring r;
 *   if (mynos_sound_ring_open(&r, 48000, 48000 / 2) == 0) {
 *     mynos_sound_ring_write(&r, frames, n);   (what fits)
 *     mynos_sound_ring_wait(&r, 48000 / 4);    (until a quarter second is left)
 *     ...
 *     mynos_sound_ring_close(&r, 1);           (once played)
 *   }
 */

#ifndef MYNOS_SOUND_H
#define MYNOS_SOUND_H

#define MYNOS_SOUND_RING_HEADER 64

/* the header, at the shared message's start */
struct mynos_sound_ring_header {
  unsigned int written;          /* frames the client has put, mod 2^32 */
  unsigned int frames;           /* the ring's size, in frames */
  unsigned int rate;             /* the stream's rate */
  unsigned int pad0[5];
  unsigned int read;             /* frames soundd has taken, mod 2^32 */
  unsigned int wanted;           /* a source's (a USB microphone's): 1 while
                                    soundd wants its frames */
  unsigned int level;            /* a source's: the microphone's level asked,
                                    0 to 100 (sound/1's input_volume), which
                                    its driver gives the device */
  unsigned int pad1[5];
};

typedef struct {
  int port;                      /* soundd's */
  int stream;                    /* its number in soundd */
  void * mem;                    /* the shared message: header, then frames */
  unsigned int size;             /* its bytes (whole pages) */
  struct mynos_sound_ring_header * h;
  short * ring;
  unsigned int frames, rate;
} mynos_sound_ring;

/* a stream at rate (8000 to 96000) whose ring holds frames (256 to four
   seconds' worth): 0, or -1 (no soundd, no memory, refused) */
int mynos_sound_ring_open(mynos_sound_ring * r, int rate, unsigned int frames);
/* frames the ring holds, not taken by soundd yet */
unsigned int mynos_sound_ring_held(mynos_sound_ring * r);
/* put up to n frames (n * 2 samples) in the ring: how many fit */
unsigned int mynos_sound_ring_write(mynos_sound_ring * r, const short * pcm, unsigned int n);
/* wait until the ring holds level frames or fewer (soundd answers at its
   next block, 46 ms at most): 0, or -1 */
int mynos_sound_ring_wait(mynos_sound_ring * r, unsigned int level);
/* the stream's frames the card has played, and those not played yet */
int mynos_sound_ring_position(mynos_sound_ring * r, long long * played, long long * queued);
/* the stream's own volume, 0 to 100 (-1 asks): the one in use, or -1 */
int mynos_sound_ring_volume(mynos_sound_ring * r, int level);
/* paused (1: not mixed, its position kept) or playing again (0): 0, or -1 */
int mynos_sound_ring_pause(mynos_sound_ring * r, int paused);
/* the end: once what it holds has played (drain), or at once; frees r */
int mynos_sound_ring_close(mynos_sound_ring * r, int drain);

/* ---- recording (sound.md's 8): from the microphone, one program at a
   time (soundd's record, read, stop) ---- */

/* the microphone: its rate and channels (0 and 0: none), and the process
   that records now (0: none): 0, or -1 (no soundd) */
int mynos_sound_input(int * rate, int * channels, int * recorder);
/* a recording at rate (8000 to 96000): its number, or -1 (no microphone,
   another program records: soundd's words in why, if not NULL) */
int mynos_sound_record(int rate, char * why, unsigned int why_size);
/* the recording's next frames (stereo, 16-bit), up to frames (a second's at
   most) into pcm, waited for; how many were lost before them (not read in
   time: soundd keeps two seconds) in *lost: the frames read, or -1 (the
   recording ended: stopped, its source gone) */
int mynos_sound_read(int recording, short * pcm, int frames, int * lost);
/* a recording (or a stream) ended at once: 0, or -1 */
int mynos_sound_stop(int id);

#endif
