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

/* sound.c: a C client of soundd's shared streams (mynos_sound.h) */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../include/mynos.h"
#include "../include/mynos_wire.h"
#include "../include/mynos_registry.h"
#include "../include/mynos_sound.h"
#include "inside.h"

#define PROTOCOL "sound/1"
#define PAGE 4096

static void start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, PROTOCOL);
  wire_put_int(w, kind);
}

/* a request on a channel of its own: the reply's reader (its message in
   *msg, to free), or -1 (an error reply too) */
static int call(int port, wire_writer * w, wire_reader * r, mynos_msg_t ** msg, int ch)
{
  int ret = -1, own = ch < 0, sent;
  if (w->error) { wire_writer_free(w); return -1; }
  __mynos_inside_begin();               /* (the request, connection to end: inside.h) */
  if (own) ch = mynos_connectToPort(port);
  if (ch < 0) { __mynos_inside_end(); wire_writer_free(w); return -1; }
  sent = mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, msg, 0, 0) >= 0;
  if (sent) {
    wire_reader_init(r, (*msg)->start, (*msg)->size);
    if (wire_get_int(r) == 0) ret = 0;
    else mynos_freeMsg(msg);
  }
  if (own) mynos_freeChannel(ch);
  __mynos_inside_end();
  wire_writer_free(w);
  return ret;
}

static int call_unit(int port, wire_writer * w)
{
  wire_reader r;
  mynos_msg_t * msg;
  if (call(port, w, &r, &msg, -1) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

int mynos_sound_ring_open(mynos_sound_ring * r, int rate, unsigned int frames)
{
  int sent;
  wire_writer w;
  wire_reader rd;
  mynos_msg_t * msg;
  int ch, ret = -1;
  memset(r, 0, sizeof *r);
  r->port = mynos_registryLookUp("sound");
  if (r->port < 0) return -1;
  r->size = (MYNOS_SOUND_RING_HEADER + frames * 4 + PAGE - 1) / PAGE * PAGE;
  r->mem = aligned_alloc(PAGE, r->size);
  if (!r->mem) return -1;
  memset(r->mem, 0, r->size);
  r->h = r->mem;
  r->ring = (short *)((char *)r->mem + MYNOS_SOUND_RING_HEADER);
  r->frames = r->h->frames = frames;
  r->rate = r->h->rate = rate;
  /* the request, then the ring, shared, on the same connection; the
     reply after */
  ch = mynos_connectToPort(r->port);
  if (ch < 0) { free(r->mem); return -1; }
  start(&w, 11);                                   /* open_shared */
  wire_put_int(&w, rate);
  wire_put_int(&w, frames);
  __mynos_inside_begin();
  sent = !w.error && mynos_send(ch, w.buf, w.len, 0) >= 0 &&
      mynos_send(ch, r->mem, r->size, MYNOS_IPC_SHARED) >= 0 &&
      mynos_recv(ch, &msg, 0, 0) >= 0;
  __mynos_inside_end();
  if (sent) {
    wire_reader_init(&rd, msg->start, msg->size);
    if (wire_get_int(&rd) == 0) {
      r->stream = (int)wire_get_int(&rd);
      ret = rd.error ? -1 : 0;
    }
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  mynos_freeChannel(ch);
  if (ret < 0) { free(r->mem); r->mem = NULL; }
  return ret;
}

unsigned int mynos_sound_ring_held(mynos_sound_ring * r)
{
  unsigned int read = __atomic_load_n(&r->h->read, __ATOMIC_ACQUIRE);
  unsigned int held = r->h->written - read;
  return held > r->frames ? r->frames : held;
}

unsigned int mynos_sound_ring_write(mynos_sound_ring * r, const short * pcm, unsigned int n)
{
  unsigned int written = r->h->written, room = r->frames - mynos_sound_ring_held(r), i, at, run;
  if (n > room) n = room;
  /* in at most two runs: to the ring's end, then from its start */
  for (i = 0; i < n; i += run) {
    at = (written + i) % r->frames;
    run = r->frames - at;
    if (run > n - i) run = n - i;
    memcpy(r->ring + 2 * at, pcm + 2 * i, (size_t)run * 4);
  }
  __atomic_store_n(&r->h->written, written + n, __ATOMIC_RELEASE);
  return n;
}

int mynos_sound_ring_wait(mynos_sound_ring * r, unsigned int level)
{
  wire_writer w;
  start(&w, 12);                                   /* wait */
  wire_put_int(&w, r->stream);
  wire_put_int(&w, level);
  return call_unit(r->port, &w);
}

int mynos_sound_ring_position(mynos_sound_ring * r, long long * played, long long * queued)
{
  wire_writer w;
  wire_reader rd;
  mynos_msg_t * msg;
  start(&w, 9);                                    /* position */
  wire_put_int(&w, r->stream);
  if (call(r->port, &w, &rd, &msg, -1) < 0) return -1;
  *played = wire_get_int(&rd);
  *queued = wire_get_int(&rd);
  mynos_freeMsg(&msg);
  return 0;
}

int mynos_sound_ring_volume(mynos_sound_ring * r, int level)
{
  wire_writer w;
  wire_reader rd;
  mynos_msg_t * msg;
  int v;
  start(&w, 8);                                    /* stream_volume */
  wire_put_int(&w, r->stream);
  wire_put_int(&w, level);
  if (call(r->port, &w, &rd, &msg, -1) < 0) return -1;
  v = (int)wire_get_int(&rd);
  mynos_freeMsg(&msg);
  return v;
}

int mynos_sound_ring_pause(mynos_sound_ring * r, int paused)
{
  wire_writer w;
  start(&w, 13);                                   /* pause */
  wire_put_int(&w, r->stream);
  wire_put_int(&w, paused != 0);
  return call_unit(r->port, &w);
}

int mynos_sound_ring_close(mynos_sound_ring * r, int drain)
{
  wire_writer w;
  int ret;
  start(&w, drain ? 3 : 4);                        /* close, stop */
  wire_put_int(&w, r->stream);
  ret = call_unit(r->port, &w);
  free(r->mem);
  r->mem = NULL;
  return ret;
}

/* ---- recording ---- */

int mynos_sound_input(int * rate, int * channels, int * recorder)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int port = mynos_registryLookUp("sound");
  if (port < 0) return -1;
  start(&w, 14);                                   /* input */
  if (call(port, &w, &r, &msg, -1) < 0) return -1;
  *rate = (int)wire_get_int(&r);
  *channels = (int)wire_get_int(&r);
  *recorder = (int)wire_get_int(&r);
  mynos_freeMsg(&msg);
  return 0;
}

int mynos_sound_record(int rate, char * why, unsigned int why_size)
{
  int sent;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  int port = mynos_registryLookUp("sound"), ch, id = -1;
  if (why && why_size) why[0] = 0;
  if (port < 0) { if (why && why_size) snprintf(why, why_size, "no sound service"); return -1; }
  start(&w, 15);                                   /* record */
  wire_put_int(&w, rate);
  if (w.error) { wire_writer_free(&w); return -1; }
  /* (the call's own way, to keep an error's words) */
  ch = mynos_connectToPort(port);
  if (ch < 0) { wire_writer_free(&w); return -1; }
  __mynos_inside_begin();
  sent = mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &msg, 0, 0) >= 0;
  __mynos_inside_end();
  if (sent) {
    wire_reader_init(&r, msg->start, msg->size);
    if (wire_get_int(&r) == 0) id = (int)wire_get_int(&r);
    else if (why && why_size) wire_get_cstring(&r, why, why_size);
    mynos_freeMsg(&msg);
  }
  mynos_freeChannel(ch);
  wire_writer_free(&w);
  return id;
}

int mynos_sound_read(int recording, short * pcm, int frames, int * lost)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * s;
  unsigned int len;
  int port = mynos_registryLookUp("sound"), n;
  if (port < 0) return -1;
  start(&w, 16);                                   /* read */
  wire_put_int(&w, recording);
  wire_put_int(&w, frames);
  if (call(port, &w, &r, &msg, -1) < 0) return -1;
  s = wire_get_string(&r, &len);
  *lost = (int)wire_get_int(&r);
  n = (int)(len / 4);
  if (n > frames) n = frames;
  if (s) memcpy(pcm, s, (size_t)n * 4);
  mynos_freeMsg(&msg);
  return n;
}

int mynos_sound_stop(int id)
{
  wire_writer w;
  int port = mynos_registryLookUp("sound");
  if (port < 0) return -1;
  start(&w, 4);                                    /* stop */
  wire_put_int(&w, id);
  return call_unit(port, &w);
}

/* ---- the duplex stream (sound.md's 9) ---- */

int mynos_sound_duplex_open(mynos_sound_duplex * d, int period, char * why, unsigned int why_size)
{
  int sent;
  wire_writer w;
  wire_reader rd;
  mynos_msg_t * msg;
  unsigned int bytes;
  int ret = -1;
  memset(d, 0, sizeof *d);
  d->ch = -1;
  if (why && why_size) why[0] = 0;
  d->port = mynos_registryLookUp("sound");
  if (d->port < 0) { if (why) snprintf(why, why_size, "no sound service"); return -1; }
  d->slots = MYNOS_SOUND_DUPLEX_SLOTS;
  d->period = (unsigned int)period;
  bytes = MYNOS_SOUND_RING_HEADER + 2 * d->slots * d->period * 2 * sizeof(float);
  d->size = (bytes + PAGE - 1) / PAGE * PAGE;
  d->mem = aligned_alloc(PAGE, d->size);
  if (!d->mem) return -1;
  memset(d->mem, 0, d->size);
  d->h = d->mem;
  d->in = (float *)((char *)d->mem + MYNOS_SOUND_RING_HEADER);
  d->out = d->in + d->slots * d->period * 2;
  /* the request, then the rings, shared, on a connection kept: soundd's
     word comes on it each period */
  d->ch = mynos_connectToPort(d->port);
  if (d->ch < 0) { free(d->mem); return -1; }
  start(&w, 25);                                   /* duplex */
  wire_put_int(&w, period);
  __mynos_inside_begin();
  sent = !w.error && mynos_send(d->ch, w.buf, w.len, 0) >= 0 &&
      mynos_send(d->ch, d->mem, d->size, MYNOS_IPC_SHARED) >= 0 &&
      mynos_recv(d->ch, &msg, 0, 0) >= 0;
  __mynos_inside_end();
  if (sent) {
    wire_reader_init(&rd, msg->start, msg->size);
    if (wire_get_int(&rd) == 0) {
      d->stream = (int)wire_get_int(&rd);
      ret = rd.error ? -1 : 0;
    } else if (why) {
      unsigned int n;
      const char * m = wire_get_string(&rd, &n);
      if (!rd.error) snprintf(why, why_size, "%.*s", (int)n, m);
    }
    mynos_freeMsg(&msg);
  }
  wire_writer_free(&w);
  if (ret < 0) { mynos_freeChannel(d->ch); d->ch = -1; free(d->mem); d->mem = NULL; }
  return ret;
}

int mynos_sound_duplex_wait(mynos_sound_duplex * d)
{
  mynos_msg_t * msg;
  if (d->ch < 0 || mynos_recv(d->ch, &msg, 0, 0) < 0) return -1;
  mynos_freeMsg(&msg);
  return (int)__atomic_load_n(&d->h->recorded, __ATOMIC_ACQUIRE);
}

const float * mynos_sound_duplex_input(mynos_sound_duplex * d, unsigned int i)
{
  return d->in + (i % d->slots) * d->period * 2;
}

/* the output period for input period i: i + the lead. A lead that rose
   since the last leaves periods nobody writes: silent, not what their
   slots held 16 periods before */
float * mynos_sound_duplex_output(mynos_sound_duplex * d, unsigned int i)
{
  unsigned int t = i + __atomic_load_n(&d->h->lead, __ATOMIC_ACQUIRE), p;
  if ((int)(t - d->next) > (int)d->slots) d->next = t - d->slots;
  for (p = d->next; (int)(t - p) > 0; p++)
    memset(d->out + (p % d->slots) * d->period * 2, 0, d->period * 2 * sizeof(float));
  d->cur = t;
  return d->out + (t % d->slots) * d->period * 2;
}

void mynos_sound_duplex_answer(mynos_sound_duplex * d, unsigned int i)
{
  (void)i;
  d->next = d->cur + 1;
  __atomic_store_n(&d->h->answered, d->cur + 1, __ATOMIC_RELEASE);
}

int mynos_sound_duplex_close(mynos_sound_duplex * d)
{
  wire_writer w;
  int ret;
  start(&w, 4);                                    /* stop */
  wire_put_int(&w, d->stream);
  ret = call_unit(d->port, &w);
  if (d->ch >= 0) mynos_freeChannel(d->ch);
  d->ch = -1;
  free(d->mem);
  d->mem = NULL;
  return ret;
}
