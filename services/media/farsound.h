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
 * farsound.h: a session's sound on another sound service than this
 * machine's soundd (media/1's play_on; doc/decisions/media.md, "Sound
 * somewhere else"): an X screen's (xbridge), another MyNOS's (ipcd).
 *
 * soundd's shared ring does not go to another machine, and an answer may
 * take long: here a ring of our own, that a thread empties with sound/1's
 * writes, and the time by our clock, set right by that service's
 * position a few times a second. No function here waits for it. If it is
 * lost, or refuses, the media goes on silently, its time and end as with
 * a card.
 */

#ifndef FARSOUND_H
#define FARSOUND_H

struct far_sound;

/* the service's name, and the pass its program had from it; NULL: no
   memory, or not a name */
struct far_sound * far_new(const char * name, unsigned int nlen, const char * pass, unsigned int plen);
/* a stream, paused, whose ring holds frames; the one before is over: 0, -1 */
int far_open(struct far_sound * f, int rate, unsigned int frames);
unsigned int far_write(struct far_sound * f, const short * pcm, unsigned int n);
long long far_held(struct far_sound * f);
void far_position(struct far_sound * f, long long * played, long long * queued);
void far_pause(struct far_sound * f, int on);
void far_volume(struct far_sound * f, int level);
/* the stream over (what has not played is dropped) */
void far_close(struct far_sound * f);
/* f is no more, nor its pass */
void far_end(struct far_sound * f);

#endif
