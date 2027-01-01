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
 * decode1srv.c: decode/1's service side (decode1.h), for any decoder:
 * vdectest's (the lanes'), gpud's UVD (a Radeon's). The listening thread
 * takes each connection's first request (open, caps, quit, describe);
 * an open's session gets a thread of its own until close or its client
 * goes. The ring's slots: free, the backend's (being filled, or held for
 * the display order), queued for the client, the client's (until its
 * next request).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <mynos_wire.h>
#include "decode1.h"
#include "../gpud/usage.h"

enum { FREE, BACKEND, QUEUED, CLIENT };

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static struct {
  const struct d1_backend * be;
  void * cookie;
  int on;                                  /* a session */
  mynos_msg_t * ring;
  int slots;
  size_t slot_bytes;
  int layout;
  int state[D1_SLOTS_MAX];
  struct d1_picture q[D1_SLOTS_MAX];       /* queued, in display order */
  int qh, qn;
  int held;                                /* the client's slot, or -1 */
  long long packets, pictures, send_us, t0;
  int pid, whom;                           /* the client, the one it decodes for (0: itself) */
  long long busy0;                         /* the hardware's time at work at its open */
  char codec[16];
  int w, h;
} S;

long long d1_now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

int d1_profile_bit(int profile_idc)
{
  switch (profile_idc) {
  case 66: return D1_PROFILE_BASELINE;
  case 77: return D1_PROFILE_MAIN;
  case 100: return D1_PROFILE_HIGH;
  default: return 0;
  }
}

/* ---- the backend's ---- */

int d1_take(unsigned char ** mem)
{
  int i, r = -1;
  pthread_mutex_lock(&lock);
  if (S.ring)
    for (i = 0; i < S.slots; i++)
      if (S.state[i] == FREE) {
        S.state[i] = BACKEND;
        *mem = (unsigned char *)S.ring->start + (size_t)i * S.slot_bytes;
        r = i;
        break;
      }
  pthread_mutex_unlock(&lock);
  return r;
}

void d1_put(int slot)
{
  pthread_mutex_lock(&lock);
  if (slot >= 0 && slot < S.slots && S.state[slot] == BACKEND) S.state[slot] = FREE;
  pthread_mutex_unlock(&lock);
}

void d1_out(const struct d1_picture * p)
{
  pthread_mutex_lock(&lock);
  if (p->slot >= 0 && p->slot < S.slots && S.state[p->slot] == BACKEND && S.qn < D1_SLOTS_MAX) {
    S.q[(S.qh + S.qn) % D1_SLOTS_MAX] = *p;
    S.qn++;
    S.state[p->slot] = QUEUED;
    S.pictures++;
  }
  pthread_mutex_unlock(&lock);
}

int d1_slots(void)
{
  int n;
  pthread_mutex_lock(&lock);
  n = S.ring ? S.slots : 0;
  pthread_mutex_unlock(&lock);
  return n;
}

/* ---- replies ---- */

static void reply(int ch, wire_writer * w)
{
  if (w->error) { wire_writer_free(w); wire_writer_init(w); wire_reply_error(w, "decode/1: out of memory"); }
  mynos_send(ch, w->buf, w->len, 0);
  wire_writer_free(w);
}

static void reply_unit(int ch) { wire_writer w; wire_writer_init(&w); wire_reply_ok(&w); reply(ch, &w); }

static void reply_error(int ch, const char * e)
{
  wire_writer w;
  char b[200];
  snprintf(b, sizeof b, "%s: %s", S.be->name, e);
  wire_writer_init(&w);
  wire_reply_error(&w, b);
  reply(ch, &w);
}

static const wire_request_doc docs[] = {
  { 0, "open", "(width:I,height:I,codec:S,profile:I,level:I,layouts:I,for:I)", "(slot_bytes:I,layout:I,slots:I,name:S)",
    "A session (one at a time) for a stream: its size (0: not known), codec (h264), profile_idc and level_idc, the "
    "layouts the client takes (bit 0 I420, bit 1 NV12), the process it decodes for (0: itself). A slot's bytes, its pictures' layout, the slots wanted, "
    "the decoder's name; an error: decode it otherwise." },
  { 0, "ring", "(slots:I)", "U",
    "The ring of 2 to 8 picture slots, slots * slot_bytes: the next message on the channel, shared (MYNOS_IPC_SHARED)." },
  { 0, "send", "(pts:I,packet:S)", "U",
    "An access unit: H.264 in Annex B (a key frame's parameter sets before it), its time in microseconds." },
  { 1, "receive", "(wait:B)", "O(slot:I,pts:I,width:I,height:I,y:I,u:I,v:I,y_pitch:I,u_pitch:I,v_pitch:I)",
    "The next picture, in display order: its slot (the client's until its next request), its time, its size, its "
    "planes' offsets in the slot and their pitches (NV12: u the Cb and Cr interleaved, v = u + 1)." },
  { 0, "flush", "U", "U", "The stream's end: the pictures held back come out." },
  { 0, "reset", "U", "U", "A seek: everything queued and held forgotten; the next packet a key frame." },
  { 0, "close", "U", "U", "The session's end." },
  { 1, "caps", "U", "(name:S,codecs:S,max_width:I,max_height:I,profiles:I,layouts:I)",
    "What the decoder takes (profiles: bit 0 baseline, 1 main, 2 high; layouts: bit 0 I420, 1 NV12)." },
  { 0, "quit", "U", "U", "The service ends, its hardware given back (not while a session is open)." },
  { 1, "usage", "U", USAGE_SHAPE, USAGE_DOC },
};

static void describe(int ch)
{
  wire_writer w;
  char summary[160];
  snprintf(summary, sizeof summary, "A video decoder (%s): compressed access units in, pictures out in shared slots.",
           S.be->name);
  wire_writer_init(&w);
  wire_reply_description(&w, D1_SERVICE, summary, docs, (int)(sizeof docs / sizeof docs[0]));
  reply(ch, &w);
}

/* (the listening thread's: a session goes on meanwhile) */
static void usage_answer(int ch)
{
  const struct d1_backend * be = S.be;
  int state = be->state ? be->state(S.cookie) : USAGE_WORKS, hevc = !strcmp(be->codecs, "hevc");
  long long busy = be->busy ? be->busy(S.cookie) : -1;
  wire_writer w;
  wire_writer_init(&w);
  usage_begin(&w, be->name);
  wire_put_int(&w, 1);
  usage_engine(&w, hevc ? "HEVC video" : "H.264 video", state, "", busy);
  pthread_mutex_lock(&lock);
  wire_put_int(&w, S.on);
  if (S.on) {
    char what[48];
    snprintf(what, sizeof what, "%s %dx%d", hevc ? "HEVC" : "H.264", S.w, S.h);
    usage_user(&w, S.pid, S.whom, 0, what, busy < 0 ? -1 : busy - S.busy0, S.pictures, 0, (long long)S.slot_bytes * S.slots);
  }
  pthread_mutex_unlock(&lock);
  usage_refusals(&w);
  reply(ch, &w);
}

/* ---- a session ---- */

static void finish(void)
{
  if (!S.on) return;
  S.be->close(S.cookie);
  pthread_mutex_lock(&lock);
  if (S.ring) mynos_freeMsg(&S.ring);
  S.slots = 0;
  pthread_mutex_unlock(&lock);
  mynos_log("decode/1 (%s): a session's end, %s %dx%d: %lld packets, %lld pictures in %lld ms; %lld ms sending "
            "(%.2f ms a packet)\n", S.be->name, S.codec, S.w, S.h, S.packets, S.pictures, (d1_now_us() - S.t0) / 1000,
            S.send_us / 1000, S.packets ? S.send_us / 1000.0 / (double)S.packets : 0.0);
  pthread_mutex_lock(&lock);
  S.on = 0;
  pthread_mutex_unlock(&lock);
}

static void drop_queue(void)
{
  int i;
  pthread_mutex_lock(&lock);
  for (i = 0; i < S.qn; i++) S.state[S.q[(S.qh + i) % D1_SLOTS_MAX].slot] = FREE;
  S.qh = S.qn = 0;
  pthread_mutex_unlock(&lock);
}

/* a request of the session: 1 when it ends */
static int request(int ch, wire_reader * r)
{
  int kind = (int)wire_get_int(r);
  const char * e;
  pthread_mutex_lock(&lock);
  if (S.held >= 0) { S.state[S.held] = FREE; S.held = -1; }
  pthread_mutex_unlock(&lock);
  switch (kind) {
  case D1_RING: {
    int n = (int)wire_get_int(r), i;
    mynos_msg_t * m = NULL;
    if (r->error || n < 2 || n > D1_SLOTS_MAX) { reply_error(ch, "ring: 2 to 8 slots"); return 0; }
    i = mynos_recv(ch, &m, 0, 2000);
    if (i < 0 || !m || m->size < (size_t)n * S.slot_bytes) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "ring: no ring of that size");
      return 0;
    }
    S.be->reset(S.cookie);                         /* (the backend's slots are the old ring's) */
    drop_queue();
    pthread_mutex_lock(&lock);
    if (S.ring) mynos_freeMsg(&S.ring);
    S.ring = m;
    S.slots = n;
    for (i = 0; i < D1_SLOTS_MAX; i++) S.state[i] = FREE;
    pthread_mutex_unlock(&lock);
    reply_unit(ch);
    return 0;
  }
  case D1_SEND: {
    long long pts = wire_get_int(r), t0;
    unsigned int n;
    const char * b = wire_get_string(r, &n);
    if (r->error || n == 0) { reply_error(ch, "send: a packet"); return 0; }
    if (!S.ring) { reply_error(ch, "send: no ring"); return 0; }
    t0 = d1_now_us();
    e = S.be->send(S.cookie, (const uint8_t *)b, n, pts);
    S.send_us += d1_now_us() - t0;
    S.packets++;
    if (e) reply_error(ch, e); else reply_unit(ch);
    return 0;
  }
  case D1_RECEIVE: {
    wire_writer w;
    (void)wire_get_bool(r);                         /* (all is synchronous here: nothing to wait for) */
    if (S.be->more) {
      int none;
      pthread_mutex_lock(&lock);
      none = S.qn == 0;
      pthread_mutex_unlock(&lock);
      if (none) S.be->more(S.cookie);
    }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    pthread_mutex_lock(&lock);
    if (S.qn == 0) wire_put_bool(&w, 0);
    else {
      struct d1_picture p = S.q[S.qh];
      S.qh = (S.qh + 1) % D1_SLOTS_MAX;
      S.qn--;
      S.state[p.slot] = CLIENT;
      S.held = p.slot;
      wire_put_bool(&w, 1);
      wire_put_int(&w, p.slot);
      wire_put_int(&w, p.pts);
      wire_put_int(&w, p.width);
      wire_put_int(&w, p.height);
      wire_put_int(&w, p.offset[0]); wire_put_int(&w, p.offset[1]); wire_put_int(&w, p.offset[2]);
      wire_put_int(&w, p.pitch[0]); wire_put_int(&w, p.pitch[1]); wire_put_int(&w, p.pitch[2]);
    }
    pthread_mutex_unlock(&lock);
    reply(ch, &w);
    return 0;
  }
  case D1_FLUSH:
    if ((e = S.be->flush(S.cookie))) reply_error(ch, e); else reply_unit(ch);
    return 0;
  case D1_RESET:
    e = S.be->reset(S.cookie);
    drop_queue();
    if (e) reply_error(ch, e); else reply_unit(ch);
    return 0;
  case D1_CLOSE:
    finish();
    reply_unit(ch);
    return 1;
  default:
    reply_error(ch, "an unknown request");
    return 0;
  }
}

static void * session(void * arg)
{
  int ch = (int)(long)arg;
  mynos_threadName("decode1-session");
  for (;;) {
    mynos_msg_t * m;
    wire_reader r;
    int end;
    if (mynos_recv(ch, &m, 0, 0) < 0) break;
    wire_reader_init(&r, m->start, m->size);
    if (wire_check_protocol(&r, D1_SERVICE) != 0) { reply_error(ch, "not its protocol"); end = 0; }
    else end = request(ch, &r);
    mynos_freeMsg(&m);
    if (end) break;
  }
  finish();                                         /* (its client gone without close) */
  mynos_freeChannel(ch);
  return NULL;
}

int d1_serve(const struct d1_backend * be, void * cookie)
{
  int port;
  S.be = be;
  S.cookie = cookie;
  S.held = -1;
  if ((port = mynos_registryRegister((char *)(be->service ? be->service : D1_SERVICE))) < 0) {
    mynos_log("decode/1 (%s): the name %s is taken (%d): another decoder has it\n", be->name, be->service ? be->service : D1_SERVICE, port);
    return -1;
  }
  mynos_log("decode/1 (%s): serving %s up to %dx%d\n", be->name, be->codecs, be->max_width, be->max_height);
  for (;;) {
    mynos_msg_t * m;
    wire_reader r;
    int ch = mynos_listenPort(port), kind;
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    wire_reader_init(&r, m->start, m->size);
    {
      unsigned int n;
      const char * id = wire_get_string(&r, &n);
      if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)) {
        describe(ch);
        mynos_freeMsg(&m);
        mynos_freeChannel(ch);
        continue;
      }
      if (r.error || n != strlen(D1_SERVICE) || memcmp(id, D1_SERVICE, n)) {
        reply_error(ch, "not its protocol");
        mynos_freeMsg(&m);
        mynos_freeChannel(ch);
        continue;
      }
    }
    kind = (int)wire_get_int(&r);
    if (kind == D1_CAPS) {
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_cstring(&w, be->name);
      wire_put_cstring(&w, be->codecs);
      wire_put_int(&w, be->max_width);
      wire_put_int(&w, be->max_height);
      wire_put_int(&w, be->profiles);
      wire_put_int(&w, be->layouts);
      wire_put_int(&w, be->rate);
      reply(ch, &w);
    } else if (kind == D1_QUIT) {
      if (S.on || be->quit(cookie) < 0) reply_error(ch, "quit: a session is open");
      else {
        reply_unit(ch);
        mynos_freeMsg(&m);
        mynos_freeChannel(ch);
        mynos_log("decode/1 (%s): quit, as asked\n", be->name);
        return 0;
      }
    } else if (kind == D1_USAGE) usage_answer(ch);
    else if (kind != D1_OPEN) reply_error(ch, "open first");
    else {
      struct d1_stream s;
      size_t slot = 0;
      int layout = D1_I420, slots = 4, i, whom = 0;
      const char * e;
      memset(&s, 0, sizeof s);
      s.width = (int)wire_get_int(&r);
      s.height = (int)wire_get_int(&r);
      if (r.error) e = "open: a width and a height";
      else {
        /* (vchiqd's clients said only the size: H.264, I420) */
        strcpy(s.codec, "h264");
        s.layouts = 1 << D1_I420;
        if (!wire_at_end(&r)) {
          wire_get_cstring(&r, s.codec, sizeof s.codec);
          s.profile = (int)wire_get_int(&r);
          s.level = (int)wire_get_int(&r);
          s.layouts = (int)wire_get_int(&r);
          if (!r.error && !wire_at_end(&r)) whom = (int)wire_get_int(&r);
          if (r.error) { e = "open: its parameters"; goto refused; }
        }
        e = S.on ? "busy (another session)" : strcmp(s.codec, be->codecs) ? "open: a codec it does not decode" : be->open(cookie, &s, &slot, &layout, &slots);
      }
    refused:
      if (e) { usage_refused(mynos_channelPeer(ch), whom, e); reply_error(ch, e); }
      else {
        wire_writer w;
        pthread_t t;
        if (slots < 2) slots = 2;
        if (slots > D1_SLOTS_MAX) slots = D1_SLOTS_MAX;
        pthread_mutex_lock(&lock);
        S.on = 1;
        S.slot_bytes = slot;
        S.layout = layout;
        S.held = -1;
        S.qh = S.qn = 0;
        for (i = 0; i < D1_SLOTS_MAX; i++) S.state[i] = FREE;
        S.packets = S.pictures = S.send_us = 0;
        S.t0 = d1_now_us();
        S.pid = mynos_channelPeer(ch); S.whom = whom;
        S.busy0 = be->busy ? be->busy(cookie) : 0;
        snprintf(S.codec, sizeof S.codec, "%s", s.codec);
        S.w = s.width; S.h = s.height;
        pthread_mutex_unlock(&lock);
        wire_writer_init(&w);
        wire_reply_ok(&w);
        wire_put_int(&w, (long long)slot);
        wire_put_int(&w, layout);
        wire_put_int(&w, slots);
        wire_put_cstring(&w, be->name);
        reply(ch, &w);
        mynos_log("decode/1 (%s): a session, %s %dx%d (profile %d, level %d), %s pictures, %d slots of %zu bytes\n",
                  be->name, s.codec, s.width, s.height, s.profile, s.level, layout == D1_NV12 ? "NV12" : "I420", slots, slot);
        if (pthread_create(&t, NULL, session, (void *)(long)ch) == 0) {
          pthread_detach(t);
          mynos_freeMsg(&m);
          continue;                                 /* (the channel the session's) */
        }
        finish();
      }
    }
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
}
