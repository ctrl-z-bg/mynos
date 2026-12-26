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
 * ringtest: a stream through a ring shared with soundd (mynos_sound.h,
 * mynos-gyzz.1): 0.4 s of 660 Hz at 48000 Hz, written a little at a time
 * into a ring of a quarter second, waiting for room; its position read
 * on the way never goes back; closed once played. Before it, two rings that
 * soundd refuses. run-tests.sh finds the
 * 660 Hz in what the card played.
 */

#include <stdio.h>
#include <math.h>
#include <mynos_sound.h>

#define RATE 48000
#define TOTAL (RATE * 4 / 10)
#define RING (RATE / 4)
#define CHUNK 1000

int main(void)
{
  static short pcm[TOTAL * 2];
  mynos_sound_ring r;
  unsigned int done = 0, i;
  long long played, queued, last = 0;
  int bad = 0;

  for (i = 0; i < TOTAL; i++)
    pcm[2 * i] = pcm[2 * i + 1] = (short)(12000 * sin(2 * M_PI * 660 * i / RATE));
  /* refused, and answered (it hung both, mynos-45en): a rate, a size */
  if (mynos_sound_ring_open(&r, 100, RING) == 0 || mynos_sound_ring_open(&r, RATE, 16) == 0) {
    printf("ringtest: a stream that is not one was opened\n");
    return 1;
  }
  if (mynos_sound_ring_open(&r, RATE, RING) < 0) {
    printf("ringtest: no shared stream\n");
    return 1;
  }
  while (done < TOTAL) {
    unsigned int n = TOTAL - done < CHUNK ? TOTAL - done : CHUNK;
    unsigned int put = mynos_sound_ring_write(&r, pcm + 2 * done, n);
    done += put;
    if (put < n && mynos_sound_ring_wait(&r, RING / 2) < 0) { bad = 1; break; }
    if (mynos_sound_ring_position(&r, &played, &queued) < 0 || played < last ||
        played + queued > done) {
      printf("ringtest: position %lld then %lld (%lld queued, %u written)\n", last, played, queued, done);
      bad = 1;
      break;
    }
    last = played;
  }
  if (mynos_sound_ring_close(&r, 1) < 0) bad = 1;
  if (bad) { printf("ringtest: failed\n"); return 1; }
  printf("ringtest: %u frames through a shared ring, played\n", done);
  return 0;
}
