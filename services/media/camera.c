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
 * camera.c: mediad's camera (doc/decisions/webrtc.md, choice 13). mediad
 * alone opens the camera's driver ("camera", camera/1: mynos_camera.h),
 * while something wants its pictures:
 *  - a session that shows them (camera_attach: a <video> whose srcObject
 *    is getUserMedia's video track), as raw I420 pictures (VCODEC_RAW),
 *    live;
 *  - a call that sends them: a ring of rtcd's (the same layout, lent
 *    through rtcring/1), filled with the newest picture, scaled to its
 *    size, while rtcd's wanted is 1.
 * Its thread opens the camera when the first wants it and closes it two
 * seconds after the last is done (the camera's light off).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_camera.h>
#include "media.h"
#include "camera.h"
#include "webaudio.h"

/* what mediad opens the camera at (the owner's choice, 2026-12-10: 640x360
   at 15 a second, what a call sends, until measured on a Pi); a camera
   faster (a USB camera's 30 a second, the least it has at that size) has
   its pictures given at that rate all the same, to the sessions showing
   them and to the calls (cam_due) */
#define CAM_W 640
#define CAM_H 360
#define CAM_FPS 15
#define MAXSEND 16

static pthread_mutex_t cam_lock = PTHREAD_MUTEX_INITIALIZER;
static struct {
  mynos_msg_t * m;                        /* the ring (NULL: closed) */
  struct mynos_camera_ring * r;
  int shows;                              /* sessions showing it */
  uint32_t seen;                          /* the sends': the last picture given */
  uint8_t * pic;                          /* (its copy) */
  long long idle_since;                   /* (ms) nobody wanted it since */
  long long retry;                        /* (ms) an open failed: not before */
  uint64_t send_next;                     /* (us) the sends' next picture: not before */
  long long opened;                       /* (ms) when it was opened */
  unsigned int shown, sent;               /* pictures given since (to sessions, to calls) */
} cam;
static struct { double token; struct mynos_camera_ring * r; } sends[MAXSEND];
static int cam_at = -2;                   /* who is at the screen */

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* the camera's newest picture's time (us) if newer than seen, else 0 */
static uint64_t cam_newest(struct mynos_camera_ring * r, uint32_t seen)
{
  uint32_t s = __atomic_load_n(&r->seq, __ATOMIC_ACQUIRE), i;
  if (s == 0 || s == seen) return 0;
  i = (s - 1) % CAMERA_SLOTS;
  if (__atomic_load_n(&r->slot_seq[i], __ATOMIC_ACQUIRE) != s) return 0;
  return r->slot_us[i];
}

/* a picture taken at us given, at CAM_FPS a second at most: 1 (and *next
   the earliest the next may be, a period on, the cadence kept), else 0;
   a quarter period early still counts (a camera's pictures come with
   jitter: of a camera at 30 a second, every other) */
static int cam_due(uint64_t us, uint64_t * next)
{
  const uint64_t period = 1000000 / CAM_FPS;
  if (*next && us + period / 4 < *next) return 0;
  *next = *next && us < *next + period ? *next + period : us + period;
  return 1;
}

/* camera/1 request (kind and its ints) on a new connection: its reply
   (the caller frees it), the connection in *chp (the caller frees it) */
static mynos_msg_t * cam_call(int kind, int a, int b, int c, int nargs, int * chp)
{
  int port = mynos_registryLookUp("camera"), ch;
  wire_writer w;
  mynos_msg_t * m = NULL;
  *chp = -1;
  if (port < 0 || (ch = mynos_connectToPort(port)) < 0) return NULL;
  wire_writer_init(&w);
  wire_put_cstring(&w, CAMERA_PROTOCOL);
  wire_put_int(&w, kind);
  if (nargs > 0) wire_put_int(&w, a);
  if (nargs > 1) wire_put_int(&w, b);
  if (nargs > 2) wire_put_int(&w, c);
  if (w.error || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &m, 0, 3000) < 0) m = NULL;
  wire_writer_free(&w);
  *chp = ch;
  return m;
}

/* (under cam_lock) */
static int cam_open(void)
{
  int ch, ok = -1;
  mynos_msg_t * m = cam_call(CAMERA_OPEN, CAM_W, CAM_H, CAM_FPS, 3, &ch), * ring = NULL;
  if (m) {
    wire_reader r;
    wire_reader_init(&r, m->start, m->size);
    if (wire_get_int(&r) == 0) {
      int w = (int)wire_get_int(&r), h = (int)wire_get_int(&r), fps = (int)wire_get_int(&r);
      unsigned int bytes = (unsigned int)wire_get_int(&r);
      if (!r.error && mynos_recv(ch, &ring, 0, 3000) >= 0 && ring && ring->size >= bytes
          && ring->size >= sizeof(struct mynos_camera_ring)) {
        struct mynos_camera_ring * cr = (struct mynos_camera_ring *)ring->start;
        if (cr->magic == CAMERA_MAGIC && (int)cr->width == w && (int)cr->height == h
            && (size_t)CAMERA_HEADER + CAMERA_SLOTS * (size_t)cr->slot <= ring->size && cr->picture <= cr->slot
            && (cam.pic = malloc(cr->picture))) {
          cam.m = ring; cam.r = cr; cam.seen = 0; cam.send_next = 0;
          cam.opened = now_ms(); cam.shown = cam.sent = 0;
          __atomic_store_n(&cr->wanted, 1, __ATOMIC_RELEASE);
          mynos_log("mediad: the camera, %dx%d at %d a second\n", w, h, fps);
          ok = 0;
        }
      }
      if (ok < 0 && ring) mynos_freeMsg(&ring);
    }
    mynos_freeMsg(&m);
  }
  if (ch >= 0) mynos_freeChannel(ch);
  return ok;
}

static void cam_close(void)
{
  int ch;
  mynos_msg_t * m;
  if (!cam.m) return;
  __atomic_store_n(&cam.r->wanted, 0, __ATOMIC_RELEASE);
  if ((m = cam_call(CAMERA_CLOSE, 0, 0, 0, 0, &ch))) mynos_freeMsg(&m);
  if (ch >= 0) mynos_freeChannel(ch);
  mynos_freeMsg(&cam.m);
  cam.r = NULL;
  free(cam.pic);
  cam.pic = NULL;
  mynos_log("mediad: the camera closed: %u pictures shown, %u sent, in %.1f s\n",
            cam.shown, cam.sent, (now_ms() - cam.opened) / 1000.0);
}

/* a picture (I420, sw x sh) into another's size (nearest: the sizes are
   the same but for a camera that cannot give the size asked) */
static void scale_i420(const uint8_t * s, int sw, int sh, uint8_t * d, int dw, int dh)
{
  int p, x, y, cw = sw, ch = sh, cx = 0, cy = 0;
  if (sw == dw && sh == dh) { memcpy(d, s, (size_t)dw * dh * 3 / 2); return; }
  /* (the middle of the picture of the other's shape, cropped: a camera of
     4:3's 640x480 gives 640x360 of its middle, not squashed; even edges,
     the chroma's halves) */
  if ((long long)sw * dh > (long long)sh * dw) { cw = (int)((long long)sh * dw / dh) & ~1; cx = (sw - cw) / 2 & ~1; }
  else if ((long long)sw * dh < (long long)sh * dw) { ch = (int)((long long)sw * dh / dw) & ~1; cy = (sh - ch) / 2 & ~1; }
  for (p = 0; p < 3; p++) {
    int f = p ? 2 : 1, w = sw / f, ow = dw / f, oh = dh / f;
    int rw = cw / f, rh = ch / f, rx = cx / f, ry = cy / f;
    const uint8_t * sp = s + (p == 0 ? 0 : p == 1 ? (size_t)sw * sh : (size_t)sw * sh + (size_t)(sw / 2) * (sh / 2));
    uint8_t * dp = d + (p == 0 ? 0 : p == 1 ? (size_t)dw * dh : (size_t)dw * dh + (size_t)(dw / 2) * (dh / 2));
    for (y = 0; y < oh; y++) {
      const uint8_t * row = sp + (size_t)(ry + y * rh / oh) * w + rx;
      for (x = 0; x < ow; x++) dp[(size_t)y * ow + x] = row[x * rw / ow];
    }
  }
}

/* a session that shows it, its user at the screen (under cam_lock) */
static int cam_seen(void);

static int sends_wanted(void)
{
  int i;
  for (i = 0; i < MAXSEND; i++)
    if (sends[i].r && __atomic_load_n(&sends[i].r->wanted, __ATOMIC_ACQUIRE)) return 1;
  return 0;
}

static void cam_whose(void);
static void * cam_thread(void * arg)
{
  unsigned int turns = 0;
  (void)arg;
  for (;;) {
    long long t = now_ms();
    int want, i;
    uint64_t us;
    /* who is at the screen, twice a second while a camera or a microphone is in use */
    if (++turns % 100 == 0 && (cam.shows > 0 || wa_mic_used())) {
      int at = mynos_atScreen();
      wa_mic_at(at);
      pthread_mutex_lock(&cam_lock);
      if (at != -2) cam_at = at;
      cam_whose();
      pthread_mutex_unlock(&cam_lock);
    }
    pthread_mutex_lock(&cam_lock);
    want = cam_seen() || sends_wanted();        /* (calls' pictures: rtcd wants none while its user is away) */
    if (want) cam.idle_since = 0;
    else if (!cam.idle_since) cam.idle_since = t;
    if (want && !cam.m && t >= cam.retry && cam_open() < 0) cam.retry = t + 1000;
    if (!want && cam.m && t - cam.idle_since >= 2000) cam_close();
    /* (the newest picture to each send that wants it) */
    if (cam.m && sends_wanted() && (us = cam_newest(cam.r, cam.seen)) && cam_due(us, &cam.send_next)
        && mynos_camera_take(cam.r, cam.pic, &cam.seen, &us))
      for (i = 0; i < MAXSEND; i++) {
        struct mynos_camera_ring * s = sends[i].r;
        if (!s || !__atomic_load_n(&s->wanted, __ATOMIC_ACQUIRE)) continue;
        scale_i420(cam.pic, (int)cam.r->width, (int)cam.r->height, mynos_camera_next(s), (int)s->width, (int)s->height);
        mynos_camera_publish(s, us);
        cam.sent++;
      }
    pthread_mutex_unlock(&cam_lock);
    mynos_sleep(5000);
  }
  return NULL;
}

void camera_start(void)
{
  pthread_t t;
  pthread_attr_t attr;
  pthread_attr_init(&attr);
  pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
  if (pthread_create(&t, &attr, cam_thread, NULL)) mynos_log("mediad: no camera thread\n");
  pthread_attr_destroy(&attr);
}

/* ---- a session that shows the camera ---- */

struct cplay {
  struct cplay * next_of;                 /* (all of them: plays) */
  int who, user;                          /* its program, and whose (mynos_roomUser): no pictures while another is at the screen */
  uint8_t * buf;                          /* a picture of the camera's */
  uint8_t * out;                          /* CAM_W x CAM_H (buf if the camera's are) */
  int cw, ch;                             /* the camera's, at the open */
  uint32_t seen;
  uint64_t t0, next;
  int counted;
};

static struct cplay * plays;

/* (the permission to see from afar may be given or taken meanwhile) */
static void cam_whose(void)
{
  struct cplay * p;
  for (p = plays; p; p = p->next_of) p->user = mynos_roomUser(p->who);
}

static int cam_seen(void)
{
  struct cplay * p;
  for (p = plays; p; p = p->next_of) if (!mynos_isAway(p->user, cam_at)) return 1;
  return 0;
}

static int cam_fopen(struct media * m)
{
  struct cplay * p = m->st;
  int ok = 0;
  pthread_mutex_lock(&cam_lock);
  if (cam.m) {
    m->vcodec = VCODEC_RAW;
    /* (CAM_W x CAM_H whatever the camera's, cropped and scaled: what the
       page's track says, what a call sends) */
    m->vwidth = CAM_W;
    m->vheight = CAM_H;
    p->cw = (int)cam.r->width; p->ch = (int)cam.r->height;
    p->buf = malloc(cam.r->picture);
    p->out = p->cw == CAM_W && p->ch == CAM_H ? p->buf : malloc((size_t)CAM_W * CAM_H * 3 / 2);
    ok = p->buf && p->out;
    if (!ok) { if (p->out != p->buf) free(p->out); free(p->buf); p->buf = p->out = NULL; }
  }
  pthread_mutex_unlock(&cam_lock);
  if (!ok) return MEDIA_MORE;                   /* (its thread opens it) */
  m->codec = NULL;                              /* (video alone: a timeline of milliseconds) */
  m->rate = 1000;
  m->channels = 2;
  m->duration = -1;
  m->live = 1;
  return MEDIA_OK;
}

static int cam_fdecode(struct media * m) { (void)m; return MEDIA_MORE; }

static void cam_fclose(struct media * m)
{
  struct cplay * p = m->st;
  if (!p) return;
  pthread_mutex_lock(&cam_lock);
  if (p->counted) {
    struct cplay ** q = &plays;
    cam.shows--;
    while (*q && *q != p) q = &(*q)->next_of;
    if (*q) *q = p->next_of;
  }
  pthread_mutex_unlock(&cam_lock);
  if (p->out != p->buf) free(p->out);
  free(p->buf);
  free(p);
  m->st = NULL;
  m->src->ended = 0;
}

static int cam_fseek(struct media * m, long long frame, size_t * need) { (void)m; (void)frame; (void)need; return MEDIA_OK; }

/* the newest picture, if new; its time since the first */
static int cam_fvideo(struct media * m, struct vpacket * pk)
{
  struct cplay * p = m->st;
  uint64_t us;
  int got = 0;
  pthread_mutex_lock(&cam_lock);
  if (cam.m && p->buf && !mynos_isAway(p->user, cam_at) && (int)cam.r->width == p->cw && (int)cam.r->height == p->ch
      && (us = cam_newest(cam.r, p->seen)) && cam_due(us, &p->next))
    got = mynos_camera_take(cam.r, p->buf, &p->seen, &us);
  if (got) cam.shown++;
  pthread_mutex_unlock(&cam_lock);
  if (!got) return MEDIA_MORE;
  if (!p->t0) p->t0 = us;
  if (p->out != p->buf) scale_i420(p->buf, p->cw, p->ch, p->out, CAM_W, CAM_H);
  pk->data = p->out;
  pk->len = (size_t)m->vwidth * m->vheight * 3 / 2;
  pk->pts = (long long)(us - p->t0);
  pk->key = 1;
  return MEDIA_OK;
}

static const struct format format_camera = { "camera", cam_fopen, cam_fdecode, cam_fclose, cam_fseek, cam_fvideo };

int camera_attach(struct media * m, int who, const char ** err)
{
  struct cplay * p;
  int user = mynos_roomUser(who), at = mynos_atScreen();
  if (mynos_registryLookUp("camera") < 0) { *err = "camera_attach: there is no camera"; return -1; }
  if (!(p = calloc(1, sizeof *p))) { *err = "mediad: out of memory"; return -1; }
  pthread_mutex_lock(&cam_lock);
  cam.shows++;
  p->who = who;
  p->user = user;
  p->next_of = plays; plays = p;
  if (at != -2) cam_at = at;
  p->counted = 1;
  pthread_mutex_unlock(&cam_lock);
  m->st = p;
  m->fmt = &format_camera;
  m->duration = -1;
  m->limit = -1;
  m->target = -1;
  return 0;
}

/* ---- the rings rtcd lends for a call's video sent ---- */

int camera_send_attach(double token, void * mem, size_t size)
{
  struct mynos_camera_ring * r = mem;
  int i, ok = -1;
  if (size < CAMERA_HEADER || r->magic != CAMERA_MAGIC || (r->width | r->height) & 1 || r->width < 16 || r->height < 16
      || r->picture != r->width * r->height * 3 / 2 || r->slot < r->picture
      || (size_t)CAMERA_HEADER + CAMERA_SLOTS * (size_t)r->slot > size) return -1;
  pthread_mutex_lock(&cam_lock);
  for (i = 0; i < MAXSEND; i++)
    if (!sends[i].r) { sends[i].token = token; sends[i].r = r; ok = 0; break; }
  pthread_mutex_unlock(&cam_lock);
  return ok;
}

void camera_send_detach(double token)
{
  int i;
  pthread_mutex_lock(&cam_lock);
  for (i = 0; i < MAXSEND; i++) if (sends[i].r && sends[i].token == token) sends[i].r = NULL;
  pthread_mutex_unlock(&cam_lock);
}
