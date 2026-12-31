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
 * vtest: a video played by mediad as Ariadne plays one (media/1: open,
 * feed, vring, play), its pictures read from the ring as they are shown:
 *
 *   vtest FILE.webm [LEAD]
 *
 * The test videos (tests/media/video-*.webm) are runs of solid colours;
 * for each run, its colour, its picture's time, and the media's time
 * (status: the sound's clock) when the picture was seen. Prints
 * "vtest: in step" when every run shows in its order within 60 ms of
 * its time (polled each 5 ms), the media ending; with LEAD, that many ms
 * before it (the ring's word 10: a display far away). Lane g (tools/
 * run-tests.sh), in MyNOS; doc/decisions/media.md, V1.
 *   vtest --hw
 * prints mediad's hw_video (the videos decoded in hardware): a line
 * "vtest: hw CODEC WxH profiles P rate R" each, or "vtest: hw none"
 * (mynos-gyzz.30).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

#define W 64
#define H 48
#define SLOTS 3
#define WORDS 16
#define ROWS ((WORDS + W - 1) / W)

static int port;

/* a media/1 request (kind, its arguments in w after start) answered:
   0 (r reads the answer, *m to free), -1. ch: the connection (-1: one of
   its own) */
static void start(wire_writer * w, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, "media/1");
  wire_put_int(w, kind);
}

static int call(wire_writer * w, wire_reader * r, mynos_msg_t ** m, int ch, const void * shared, unsigned int n)
{
  int own = ch < 0, ret = -1;
  if (own) ch = mynos_connectToPort(port);
  if (ch < 0) return -1;
  if (mynos_send(ch, w->buf, w->len, 0) >= 0 && (!shared || mynos_send(ch, (void *)shared, n, MYNOS_IPC_SHARED) >= 0)
      && mynos_recv(ch, m, 0, 0) >= 0) {
    wire_reader_init(r, (*m)->start, (*m)->size);
    if (wire_get_int(r) == 0) ret = 0;
    else {
      char e[160];
      wire_get_cstring(r, e, sizeof e);
      printf("vtest: mediad: %s\n", e);
      mynos_freeMsg(m);
    }
  }
  if (own) mynos_freeChannel(ch);
  wire_writer_free(w);
  return ret;
}

static long long simple(int kind, int sid)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  long long v = 0;
  start(&w, kind);
  wire_put_int(&w, sid);
  if (call(&w, &r, &m, -1, NULL, 0) < 0) return -1;
  if (!wire_at_end(&r)) v = wire_get_int(&r);
  mynos_freeMsg(&m);
  return v;
}

/* status: the state, *t the time in ms */
static int status(int sid, long long * t)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  int st;
  start(&w, 8);
  wire_put_int(&w, sid);
  if (call(&w, &r, &m, -1, NULL, 0) < 0) return -1;
  st = (int)wire_get_int(&r);
  *t = wire_get_int(&r);
  mynos_freeMsg(&m);
  return st;
}

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static const char * colour(unsigned int c)
{
  static const struct { unsigned int rgb; const char * name; } k[] = {
    { 0xFF0000, "red" }, { 0x00FF00, "green" }, { 0x0000FF, "blue" }, { 0xFFFFFF, "white" }, { 0x000000, "black" },
  };
  int i, best = 0, bd = 1 << 30;
  for (i = 0; i < 5; i++) {
    int dr = (int)(c >> 16) - (int)(k[i].rgb >> 16), dg = (int)(c >> 8 & 255) - (int)(k[i].rgb >> 8 & 255),
        db = (int)(c & 255) - (int)(k[i].rgb & 255), d = dr * dr + dg * dg + db * db;
    if (d < bd) { bd = d; best = i; }
  }
  return bd < 40 * 40 * 3 ? k[best].name : "other";
}

static int hw(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  long long n, i;
  start(&w, 29);
  if (call(&w, &r, &m, -1, NULL, 0) < 0) return 1;
  n = wire_get_int(&r);
  for (i = 0; i < n && !r.error; i++) {
    char codec[16];
    long long wd, ht, p, rate;
    wire_get_cstring(&r, codec, sizeof codec);
    wd = wire_get_int(&r); ht = wire_get_int(&r); p = wire_get_int(&r); rate = wire_get_int(&r);
    if (!r.error) printf("vtest: hw %s %lldx%lld profiles %lld rate %lld\n", codec, wd, ht, p, rate);
  }
  if (n == 0 && !r.error) printf("vtest: hw none\n");
  mynos_freeMsg(&m);
  return r.error ? 1 : 0;
}

int main(int argc, char ** argv)
{
  static const char * order[] = { "red", "green", "blue", "white" };
  FILE * f;
  unsigned char * file;
  long size, at;
  unsigned int * ring, seq = 0, ring_size;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  const char * run = NULL;
  long long t0, looked, oldest = 0, oldest_since = 0;
  int sid, st = 0, runs = 0, bad = 0, ch, lead = argc > 2 ? atoi(argv[2]) : 0;
  char codec[16];
  if (argc < 2) { fprintf(stderr, "usage: vtest FILE.webm | vtest --hw\n"); return 2; }
  if ((port = mynos_registryLookUp("media")) < 0) { printf("vtest: no mediad\n"); return 1; }
  if (!strcmp(argv[1], "--hw")) return hw();
  if (!(f = fopen(argv[1], "rb"))) { perror(argv[1]); return 1; }
  fseek(f, 0, SEEK_END);
  size = ftell(f);
  fseek(f, 0, SEEK_SET);
  file = malloc((size_t)size);
  if (!file || fread(file, 1, (size_t)size, f) != (size_t)size) { perror(argv[1]); return 1; }
  fclose(f);
  /* the session, its bytes */
  start(&w, 1);
  wire_put_cstring(&w, "video/webm");
  if (call(&w, &r, &m, -1, NULL, 0) < 0) return 1;
  sid = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  for (at = 0; at < size; at += 65536) {
    start(&w, 2);
    wire_put_int(&w, sid);
    wire_put_string(&w, file + at, (unsigned int)(size - at < 65536 ? size - at : 65536));
    if (call(&w, &r, &m, -1, NULL, 0) < 0) return 1;
    mynos_freeMsg(&m);
  }
  simple(3, sid);                                  /* end */
  /* its video, once its headers are read */
  for (t0 = now_ms(); ; ) {
    start(&w, 14);
    wire_put_int(&w, sid);
    if (call(&w, &r, &m, -1, NULL, 0) < 0) return 1;
    wire_get_cstring(&r, codec, sizeof codec);
    {
      long long vw = wire_get_int(&r), vh = wire_get_int(&r);
      mynos_freeMsg(&m);
      if (codec[0]) { printf("vtest: %s %lldx%lld\n", codec, vw, vh); break; }
    }
    if (now_ms() - t0 > 3000) { printf("vtest: no video\n"); return 1; }
    mynos_sleep(10000);
  }
  /* the ring, shared */
  ring_size = ((ROWS + SLOTS * H) * W * 4 + 4095) / 4096 * 4096;
  if (!(ring = aligned_alloc(4096, ring_size))) return 1;
  memset(ring, 0, ring_size);
  start(&w, 15);
  wire_put_int(&w, sid); wire_put_int(&w, W); wire_put_int(&w, H); wire_put_int(&w, SLOTS);
  if ((ch = mynos_connectToPort(port)) < 0 || call(&w, &r, &m, ch, ring, ring_size) < 0) return 1;
  mynos_freeMsg(&m);
  mynos_freeChannel(ch);
  /* paused, its first picture shown (as a page's video shows it before
     it plays); left for the loop below to see */
  for (t0 = now_ms(); !ring[0] && now_ms() - t0 < 2000; ) mynos_sleep(10000);
  printf("vtest: %s\n", ring[0] ? "a picture before play" : "no picture before play");
  /* a new ring meanwhile (the box resized): the picture in it too */
  {
    unsigned int * ring2 = aligned_alloc(4096, ring_size);
    if (!ring2) return 1;
    memset(ring2, 0, ring_size);
    start(&w, 15);
    wire_put_int(&w, sid); wire_put_int(&w, W); wire_put_int(&w, H); wire_put_int(&w, SLOTS);
    if ((ch = mynos_connectToPort(port)) < 0 || call(&w, &r, &m, ch, ring2, ring_size) < 0) return 1;
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
    for (t0 = now_ms(); !ring2[0] && now_ms() - t0 < 2000; ) mynos_sleep(10000);
    printf("vtest: %s\n", ring2[0] ? "the picture kept in a new ring" : "no picture in a new ring");
    ring = ring2;
  }
  ring[10] = (unsigned int)lead;
  looked = now_ms();
  simple(5, sid);                                  /* play */
  printf("vtest: play answered after %lld ms\n", now_ms() - looked);
  /* its pictures as they are shown */
  for (t0 = now_ms(); now_ms() - t0 < 5000; ) {
    long long t = 0, before = looked;
    st = status(sid, &t);
    looked = now_ms();
    if (ring[0] != seq) {
      unsigned int slot = ring[1], c;
      long long pts = (long long)ring[2] | (long long)ring[3] << 24;
      const char * name;
      seq = ring[0];
      /* (word 11: when it was shown: since the last look at the ring, or
         a little before it. Not "within 60 ms", as it was: at play the
         first look may come later than that, 61 and 62 ms on the i386) */
      if (pts > 0) {
        long long ago = (now_ms() - ring[11]) & 0xFFFFFF, since = now_ms() - before;
        if (ago > oldest) { oldest = ago; oldest_since = since; }
        if (ago > since + 20) { printf("vtest: shown %lld ms ago, not seen %lld ms ago?\n", ago, since); bad = 1; }
      }
      __sync_synchronize();
      c = ring[(ROWS + slot * H + H / 2) * W + W / 2] & 0xFFFFFF;
      name = colour(c);
      if (name != run) {
        int late = (int)(t - pts) + (pts > 0 ? lead : 0);
        printf("vtest: %s at %lld ms, seen at %lld ms (%+d)\n", name, pts, t, late);
        if (runs >= 4 || strcmp(name, order[runs]) || late < -60 || late > 60) bad = 1;
        run = name;
        runs++;
      }
    }
    if (st == 3 || st == 4 || st < 0) break;
    mynos_sleep(5000);
  }
  printf("vtest: %u shown, %u dropped, state %d; seen %lld ms after it was shown at most, looking after %lld\n",
         ring[4], ring[5], st, oldest, oldest_since);
  simple(10, sid);                                 /* close */
  if (runs == 4 && !bad && st == 3) {
    if (lead) printf("vtest: in step, %d ms ahead\n", lead); else printf("vtest: in step\n");
  }
  else printf("vtest: not in step (%d runs)\n", runs);
  return 0;
}
