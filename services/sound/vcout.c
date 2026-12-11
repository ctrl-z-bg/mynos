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
 * The HDMI's sound through the VideoCore's firmware (mynos-b66o.8): on a
 * Raspberry Pi other than a 4 (whose HDMI soundd drives itself, hdmi.c)
 * the firmware's own audio service, AUDS, plays what it is given on the
 * HDMI (Linux's snd-bcm2835 does the same). vchiqd talks to the firmware
 * (VCHIQ) and offers it as vcaudio/1: one channel kept open here, a
 * request a block of samples.
 */
#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <mynos_wire.h>
#include "vcout.h"

#define SERVICE "vcaudio/1"

static int ch = -1;

/* a request on the channel, its answer waited for: 0 (ok, its first
   integer in *v if v), or -1 */
static int call(wire_writer * w, long long * v)
{
  mynos_msg_t * m;
  wire_reader r;
  int ok = -1;
  if (w->error || mynos_send(ch, w->buf, w->len, 0) < 0) { wire_writer_free(w); return -1; }
  wire_writer_free(w);
  if (mynos_recv(ch, &m, 0, 5000) < 0) return -1;
  wire_reader_init(&r, m->start, m->size);
  if (wire_get_int(&r) == 0 && !r.error) {
    ok = 0;
    if (v) { *v = wire_get_int(&r); if (r.error) *v = 0; }
  }
  mynos_freeMsg(&m);
  return ok;
}

static void request(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, SERVICE);
  wire_put_int(w, kind);
}

int vc_open(int rate, char * what, int len)
{
  unsigned int b[8];
  wire_writer w;
  int port = -1, i;
  /* a Raspberry Pi: its firmware answers (GET_FIRMWARE_REVISION) */
  memset(b, 0, sizeof b);
  b[0] = sizeof b; b[2] = 0x00000001; b[3] = 4;
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u)) return 0;
  for (i = 0; i < 300 && (port = mynos_registryLookUp(SERVICE)) < 0; i++)
    mynos_sleep(100000);              /* (vchiqd starts after us) */
  if (port < 0 || (ch = mynos_connectToPort(port)) < 0) return 0;
  request(&w, 0);
  wire_put_int(&w, rate);
  wire_put_int(&w, 2);
  if (call(&w, NULL) < 0) { mynos_freeChannel(ch); ch = -1; return 0; }
  snprintf(what, (size_t)len, "the HDMI through the VideoCore's audio, %d Hz", rate);
  return 1;
}

int vc_write(const short * pcm, int frames)
{
  wire_writer w;
  long long queued = 0;
  request(&w, 1);
  wire_put_string(&w, pcm, (unsigned int)frames * 4);
  return call(&w, &queued) < 0 ? -1 : (int)queued;
}

void vc_start(void) { wire_writer w; request(&w, 2); call(&w, NULL); }
void vc_stop(void) { wire_writer w; request(&w, 3); call(&w, NULL); }
