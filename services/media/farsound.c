/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* farsound.c: a session's sound on another sound service (farsound.h) */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include "farsound.h"

#define PROTOCOL "sound/1"
#define AHEAD_MS 500             /* that service holds, not played yet: under the
                                    second past which its write waits */
#define CHUNK_MS 50              /* a write's frames at least, but the last's: all
                                    there is room for (a far one answers late) */

struct far_sound {
  pthread_mutex_t m;
  pthread_cond_t c;
  char name[96], pass[80];
  int over;                      /* far_end: the thread ends it */
  /* the stream wanted: gen counts them */
  int gen, open, drain, paused, vol, rate;
  short * q;                     /* its ring: frame i at q[2 * (i % cap)] */
  unsigned int cap;
  long long written, sent;       /* frames given here, and given there */
  int dead;                      /* the service lost: a clock (below) */
  /* the frames heard: `at` when it was `since` (us; -1: standing), and by
     the clock from there, never past what was sent; never told backwards */
  long long at, since, told;
};

static long long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

/* ---- the clock (under f->m) ---- */

static long long played(struct far_sound * f)
{
  long long limit = f->dead ? f->written : f->sent, now = now_us(), p = f->at;
  if (f->since >= 0) p += (now - f->since) * f->rate / 1000000;
  if (p > limit) {                                 /* it ran dry: from now */
    f->at = p = limit;
    if (f->since >= 0) f->since = now;
  }
  if (p > f->told) f->told = p;
  return f->told;
}

static void lost(struct far_sound * f)
{
  f->at = played(f);
  f->dead = 1;
  f->since = f->paused ? -1 : now_us();
}

/* ---- requests, by the thread, without f->m ---- */

static void start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, PROTOCOL);
  wire_put_int(w, kind);
}

/* the reply's integers (n of them), or -1: why, in words */
static int call(struct far_sound * f, wire_writer * w, long long * v, int n, char * why, size_t size)
{
  mynos_msg_t * m = NULL;
  wire_reader r;
  int port = mynos_registryLookUp(f->name), ch = -1, i, ret = -1;
  snprintf(why, size, "%s", port < 0 ? "not there" : "no answer");
  if (!w->error && port >= 0 && (ch = mynos_connectToPort(port)) >= 0 &&
      mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, &m, 0, 5000) >= 0 && m) {
    wire_reader_init(&r, m->start, m->size);
    if (wire_get_int(&r) == 0) {
      for (i = 0; i < n; i++) v[i] = wire_get_int(&r);
      if (!r.error) ret = 0;
    } else wire_get_cstring(&r, why, size);
    mynos_freeMsg(&m);
  }
  if (ch >= 0) mynos_freeChannel(ch);
  wire_writer_free(w);
  return ret;
}

enum { NOTHING, OPEN, STOP, CLOSE, PAUSE, VOLUME, WRITE, POSITION };

static void * sender(void * arg)
{
  struct far_sound * f = arg;
  char why[160] = "";
  short * chunk = malloc(96000 / 1000 * AHEAD_MS * 4);
  long long v[2];
  /* the stream there: its number (0: none), whose gen; what it was told;
     its position last answered, and since when it stands */
  int id = 0, gen = 0, paused = 0, vol = 100, told_lost = 0;
  long long there = 0, moved = 0, asked = 0, opened = 0, trip = 0;   /* trip: position's last one */

  mynos_threadName("far sound");
  pthread_mutex_lock(&f->m);
  for (;;) {
    wire_writer w;
    int act = NOTHING, mine = f->open && gen == f->gen, n = 0, want_pause = f->paused, want_vol = f->vol, r;
    long long now = now_us(), t0, held = f->written - f->sent, room = 0;

    if (id && !mine) act = f->drain ? CLOSE : STOP;
    else if (f->over) break;
    else if (f->open && !mine) act = OPEN;
    else if (id && !f->dead) {
      room = (long long)f->rate * AHEAD_MS / 1000 - (f->sent - played(f));
      if (paused != want_pause && (paused || f->sent > 0)) act = PAUSE;
      else if (vol != want_vol) act = VOLUME;
      else if (!want_pause && f->sent > 0 && now - asked > (f->since < 0 || now - opened < 1000000 ? 100000 : 300000) + 3 * trip)
        act = POSITION;
      else if (!want_pause && held > 0 && room >= (long long)f->rate * CHUNK_MS / 1000) act = WRITE;
    }
    if (act == NOTHING) {
      struct timespec until;
      int ms = id && !f->dead && !f->paused ? 20 : 1000;
      clock_gettime(CLOCK_REALTIME, &until);
      until.tv_nsec += ms * 1000000L;
      while (until.tv_nsec >= 1000000000L) { until.tv_nsec -= 1000000000L; until.tv_sec++; }
      pthread_cond_timedwait(&f->c, &f->m, &until);
      continue;
    }
    switch (act) {
    case OPEN:
      gen = f->gen;
      start(&w, 23);
      wire_put_cstring(&w, f->pass);
      wire_put_int(&w, f->rate);
      break;
    case CLOSE: case STOP:
      start(&w, act == CLOSE ? 3 : 4);
      wire_put_int(&w, id);
      break;
    case PAUSE:
      start(&w, 13);
      wire_put_int(&w, id);
      wire_put_int(&w, want_pause);
      break;
    case VOLUME:
      start(&w, 8);
      wire_put_int(&w, id);
      wire_put_int(&w, want_vol);
      break;
    case WRITE: {
      int k;
      n = (int)(held < room ? held : room);
      for (k = 0; k < n; k++) memcpy(chunk + 2 * k, f->q + 2 * ((f->sent + k) % f->cap), 4);
      start(&w, 2);
      wire_put_int(&w, id);
      wire_put_string(&w, chunk, (unsigned int)n * 4);
      break;
    }
    default:
      start(&w, 9);
      wire_put_int(&w, id);
    }
    pthread_mutex_unlock(&f->m);
    t0 = now_us();
    r = call(f, &w, v, act == OPEN || act == VOLUME ? 1 : act == POSITION ? 2 : 0, why, sizeof why);
    now = now_us();
    pthread_mutex_lock(&f->m);

    if (act == CLOSE || act == STOP) { id = 0; continue; }   /* (refused: it is over there already) */
    if (r < 0 && act != VOLUME) {
      if (!told_lost) mynos_log("mediad: the sound on %s: %s: this media goes on silently\n", f->name, why);
      told_lost = 1;
      if (f->open && gen == f->gen) lost(f);
      continue;
    }
    switch (act) {
    case OPEN:
      id = (int)v[0];
      paused = 0; vol = 100;
      there = moved = asked = 0;
      opened = now;
      break;
    case PAUSE: paused = want_pause; asked = 0; moved = now; break;
    case VOLUME: vol = want_vol; break;
    case WRITE:
      if (f->open && gen == f->gen) f->sent += n;
      if (there == 0) moved = now;
      break;
    case POSITION:
      asked = now;
      trip = now - t0;
      if (!f->open || gen != f->gen || f->paused) break;
      if (v[0] != there) {
        f->at = there = v[0];
        f->since = (t0 + now) / 2;
        moved = now;
      } else if (now - moved > 300000 + trip) {
        /* it stands: nothing heard yet, or it ran dry; with all given
           there, its last frames are in the card (some never count them) */
        f->since = -1;
        f->at = there > 0 && f->sent == f->written && now - moved > 500000 + trip ? f->sent : there;
      }
      break;
    }
  }
  pthread_mutex_unlock(&f->m);
  {
    wire_writer w;
    start(&w, 24);
    wire_put_cstring(&w, f->pass);
    call(f, &w, v, 0, why, sizeof why);
  }
  pthread_mutex_destroy(&f->m);
  pthread_cond_destroy(&f->c);
  free(f->q);
  free(f);
  free(chunk);
  return NULL;
}

/* ---- what mediad calls ---- */

struct far_sound * far_new(const char * name, unsigned int nlen, const char * pass, unsigned int plen)
{
  struct far_sound * f = calloc(1, sizeof *f);
  pthread_attr_t attr;
  pthread_t t;
  if (!f || !name || !pass || nlen == 0 || nlen >= sizeof f->name || plen >= sizeof f->pass) { free(f); return NULL; }
  memcpy(f->name, name, nlen);
  memcpy(f->pass, pass, plen);
  f->vol = 100;
  f->since = -1;
  pthread_mutex_init(&f->m, NULL);
  pthread_cond_init(&f->c, NULL);
  pthread_attr_init(&attr);
  pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
  if (pthread_create(&t, &attr, sender, f)) { free(f); f = NULL; }
  pthread_attr_destroy(&attr);
  return f;
}

int far_open(struct far_sound * f, int rate, unsigned int frames)
{
  short * q = malloc((size_t)frames * 4);
  if (!q) return -1;
  pthread_mutex_lock(&f->m);
  free(f->q);
  f->q = q;
  f->cap = frames;
  f->rate = rate;
  f->gen++;
  f->open = f->paused = 1;
  f->dead = 0;
  f->written = f->sent = f->at = f->told = 0;
  f->since = -1;
  pthread_cond_signal(&f->c);
  pthread_mutex_unlock(&f->m);
  return 0;
}

static long long held(struct far_sound * f) { return f->written - (f->dead ? played(f) : f->sent); }

unsigned int far_write(struct far_sound * f, const short * pcm, unsigned int n)
{
  long long room;
  unsigned int i;
  pthread_mutex_lock(&f->m);
  room = f->cap - held(f);
  if (room < 0) room = 0;
  if (n > room) n = (unsigned int)room;
  for (i = 0; i < n; i++) memcpy(f->q + 2 * ((f->written + i) % f->cap), pcm + 2 * i, 4);
  f->written += n;
  pthread_cond_signal(&f->c);
  pthread_mutex_unlock(&f->m);
  return n;
}

long long far_held(struct far_sound * f)
{
  long long n;
  pthread_mutex_lock(&f->m);
  n = held(f);
  pthread_mutex_unlock(&f->m);
  return n;
}

void far_position(struct far_sound * f, long long * p, long long * queued)
{
  pthread_mutex_lock(&f->m);
  *p = played(f);
  *queued = f->written - *p;
  pthread_mutex_unlock(&f->m);
}

void far_pause(struct far_sound * f, int on)
{
  pthread_mutex_lock(&f->m);
  if (on && !f->paused) { f->at = played(f); f->since = -1; }
  if (!on && f->paused && f->dead) f->since = now_us();
  f->paused = on;
  pthread_cond_signal(&f->c);
  pthread_mutex_unlock(&f->m);
}

void far_volume(struct far_sound * f, int level)
{
  pthread_mutex_lock(&f->m);
  f->vol = level;
  pthread_cond_signal(&f->c);
  pthread_mutex_unlock(&f->m);
}

void far_close(struct far_sound * f)
{
  pthread_mutex_lock(&f->m);
  f->drain = f->open && f->written > 0 && played(f) >= f->written;
  f->open = 0;
  pthread_cond_signal(&f->c);
  pthread_mutex_unlock(&f->m);
}

void far_end(struct far_sound * f)
{
  pthread_mutex_lock(&f->m);
  f->open = 0;
  f->over = 1;
  pthread_cond_signal(&f->c);
  pthread_mutex_unlock(&f->m);
}
