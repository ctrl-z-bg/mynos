/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.
*/

/* tonemic: a microphone for tests, that hears a tone (440 Hz, or the
   number given): it offers soundd (sound/1) a source, as uaudiod does a USB
   one's, and fills its ring with the tone, in time, while a recording wants
   it. soundd takes sources only from init's services: run it as a
   package's (/usr/local/pkg/services/tonemic.rc: start /usr/local/pkg/tonemic/tonemic) */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_sound.h>

#define PAGE 4096
#define RATE 48000
#define FRAMES 16384                /* the ring: a third of a second */
#define AHEAD (RATE / 20)           /* frames kept written ahead of soundd: 50 ms */

static void begin(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, "sound/1");
  wire_put_int(w, kind);
}

/* a request (and a shared message after it, if shm): its int reply (0 if
   none), or -1 */
static int call_int(int port, wire_writer * w, void * shm, unsigned int size)
{
  mynos_msg_t * m;
  wire_reader r;
  int ch = w->error ? -1 : mynos_connectToPort(port), v = -1;
  if (ch >= 0) {
    if (mynos_send(ch, w->buf, w->len, 0) >= 0 && (!shm || mynos_send(ch, shm, size, MYNOS_IPC_SHARED) >= 0)
        && mynos_recv(ch, &m, 0, 0) >= 0) {
      wire_reader_init(&r, m->start, m->size);
      if (wire_get_int(&r) == 0) v = wire_at_end(&r) ? 0 : (int)wire_get_int(&r);
      mynos_freeMsg(&m);
    }
    mynos_freeChannel(ch);
  }
  wire_writer_free(w);
  return v;
}

int main(int argc, char ** argv)
{
  unsigned int size = (MYNOS_SOUND_RING_HEADER + FRAMES * 4 + PAGE - 1) / PAGE * PAGE;
  double hz = argc > 1 ? atof(argv[1]) : 440, phase = 0;
  struct mynos_sound_ring_header * out = aligned_alloc(PAGE, size);
  short * frames = (short *)((char *)out + MYNOS_SOUND_RING_HEADER);
  if (!out || hz <= 0) return 1;
  for (;;) {
    int sound = mynos_registryLookUp("sound"), id, on = 0;
    wire_writer w;
    if (sound < 0) { mynos_sleep(1000000); continue; }
    memset(out, 0, size);
    out->frames = FRAMES;
    out->rate = RATE;
    begin(&w, 17);                                 /* source */
    wire_put_int(&w, RATE);
    wire_put_int(&w, 2);
    wire_put_int(&w, FRAMES);
    if ((id = call_int(sound, &w, out, size)) < 0) { mynos_sleep(1000000); continue; }
    mynos_log("tonemic: a microphone of %g Hz (soundd's source %d)\n", hz, id);
    for (;;) {
      begin(&w, 18);                               /* wanted */
      wire_put_int(&w, id);
      wire_put_int(&w, on);
      if ((on = call_int(sound, &w, NULL, 0)) < 0) break;
      /* (wanted: the tone written as soundd reads, 50 ms ahead, and no
         faster than the clock, as a microphone hears: soundd reads what
         there is) */
      struct timespec t0, t;           /* (monotonic: timed may step the clock) */
      unsigned long long given = 0;
      clock_gettime(CLOCK_MONOTONIC, &t0);
      while (on && __atomic_load_n(&out->wanted, __ATOMIC_ACQUIRE)) {
        unsigned int to = out->written, held = to - __atomic_load_n(&out->read, __ATOMIC_ACQUIRE), i;
        unsigned long long due;
        clock_gettime(CLOCK_MONOTONIC, &t);
        due = (unsigned long long)((t.tv_sec - t0.tv_sec) * 1000000LL + (t.tv_nsec - t0.tv_nsec) / 1000) * RATE / 1000000 + AHEAD;
        for (i = 0; held + i < AHEAD && given + i < due; i++) {
          short v = (short)(8000 * sin(phase));
          short * f = frames + 2 * ((to + i) & (FRAMES - 1));
          f[0] = f[1] = v;
          phase += 2 * M_PI * hz / RATE;
          if (phase > 2 * M_PI) phase -= 2 * M_PI;
        }
        __atomic_store_n(&out->written, to + i, __ATOMIC_RELEASE);
        given += i;
        mynos_sleep(5000);
      }
      on = 0;                      /* (seen: a recording begun since is news, as uaudiod's) */
    }
    mynos_sleep(1000000);
  }
}
