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

/* testcam: a camera for tests, as tonemic is a microphone: it registers
   "camera" and answers camera/1 (mynos_camera.h), its pictures a test
   pattern drawn in time: colour bars sliding by, a square bouncing, and
   the picture's number in big digits (to see that pictures move, none
   lost, and how late they arrive). Up to 1280x720 at 30 pictures a
   second (or the size given: testcam [WIDTH HEIGHT [FPS]]). Only mediad
   may open it. Run it as a package's service
   (/usr/local/pkg/services/testcam.rc: start /usr/local/pkg/testcam/testcam). */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_camera.h>

#define SERVICE "camera"
#define PAGE 4096

static int max_w = 1280, max_h = 720, max_fps = 30;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct mynos_camera_ring * ring;       /* the one open (NULL: none) */
static unsigned int ring_size;
static int opener;                            /* its process */

static uint64_t now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
}

/* ---- the pattern ---- */

/* the bars' colours (Y, U, V): white, yellow, cyan, green, magenta, red, blue */
static const uint8_t bars[7][3] = {
  { 235, 128, 128 }, { 210, 16, 146 }, { 170, 166, 16 }, { 145, 54, 34 },
  { 106, 202, 222 }, { 81, 90, 240 }, { 41, 240, 110 } };

/* a digit's seven segments (a to g), as on a clock */
static const uint8_t seg[10] = { 0x3F, 0x06, 0x5B, 0x4F, 0x66, 0x6D, 0x7D, 0x07, 0x7F, 0x6F };

static void fill(uint8_t * y, int w, int h, int x0, int y0, int bw, int bh, uint8_t v)
{
  int r;
  if (x0 < 0) { bw += x0; x0 = 0; }
  if (y0 < 0) { bh += y0; y0 = 0; }
  if (x0 + bw > w) bw = w - x0;
  if (y0 + bh > h) bh = h - y0;
  if (bw <= 0 || bh <= 0) return;
  for (r = y0; r < y0 + bh; r++) memset(y + (size_t)r * w + x0, v, (size_t)bw);
}

static void draw(uint8_t * p, int w, int h, uint32_t n)
{
  uint8_t * Y = p, * U = p + w * h, * V = U + (w / 2) * (h / 2);
  int x, r, cw = w / 2, ch = h / 2, bar = w / 7 > 0 ? w / 7 : 1, shift = (int)(n * 4 % (unsigned)(7 * bar));
  int s = h / 6, sx, sy, d, digits[6], nd = 0, dw = h / 16 > 4 ? h / 16 : 4;
  uint32_t k = n;
  /* (the bars, sliding left: a row's, then copied) */
  for (x = 0; x < w; x++) Y[x] = bars[((x + shift) / bar) % 7][0];
  for (r = 1; r < h; r++) memcpy(Y + (size_t)r * w, Y, (size_t)w);
  for (x = 0; x < cw; x++) { U[x] = bars[((2 * x + shift) / bar) % 7][1]; V[x] = bars[((2 * x + shift) / bar) % 7][2]; }
  for (r = 1; r < ch; r++) { memcpy(U + (size_t)r * cw, U, (size_t)cw); memcpy(V + (size_t)r * cw, V, (size_t)cw); }
  /* (a black square bouncing, its chroma grey) */
  sx = (int)(n * 7 % (unsigned)(2 * (w - s))); if (sx > w - s) sx = 2 * (w - s) - sx;
  sy = (int)(n * 5 % (unsigned)(2 * (h - s))); if (sy > h - s) sy = 2 * (h - s) - sy;
  fill(Y, w, h, sx, sy, s, s, 16);
  fill(U, cw, ch, sx / 2, sy / 2, s / 2, s / 2, 128);
  fill(V, cw, ch, sx / 2, sy / 2, s / 2, s / 2, 128);
  /* (the picture's number, white on black, top left) */
  do { digits[nd++] = (int)(k % 10); k /= 10; } while (k && nd < 6);
  fill(Y, w, h, 0, 0, nd * dw * 4 + dw, dw * 7, 16);
  fill(U, cw, ch, 0, 0, (nd * dw * 4 + dw) / 2, dw * 7 / 2, 128);
  fill(V, cw, ch, 0, 0, (nd * dw * 4 + dw) / 2, dw * 7 / 2, 128);
  for (d = 0; d < nd; d++) {
    int c = seg[digits[nd - 1 - d]], x0 = dw + d * dw * 4, t = dw / 2 > 1 ? dw / 2 : 1;
    if (c & 0x01) fill(Y, w, h, x0, dw, dw * 2, t, 235);                     /* a */
    if (c & 0x02) fill(Y, w, h, x0 + dw * 2 - t, dw, t, dw * 2, 235);        /* b */
    if (c & 0x04) fill(Y, w, h, x0 + dw * 2 - t, dw * 3, t, dw * 2, 235);    /* c */
    if (c & 0x08) fill(Y, w, h, x0, dw * 5 - t, dw * 2, t, 235);             /* d */
    if (c & 0x10) fill(Y, w, h, x0, dw * 3, t, dw * 2, 235);                 /* e */
    if (c & 0x20) fill(Y, w, h, x0, dw, t, dw * 2, 235);                     /* f */
    if (c & 0x40) fill(Y, w, h, x0, dw * 3 - t / 2, dw * 2, t, 235);         /* g */
  }
}

/* the pictures, in time, while the opener wants them */
static void * writer(void * arg)
{
  uint64_t next = 0;
  uint32_t n = 0;
  (void)arg;
  for (;;) {
    uint64_t t = now_us(), period;
    pthread_mutex_lock(&lock);
    if (!ring || !__atomic_load_n(&ring->wanted, __ATOMIC_ACQUIRE)) {
      pthread_mutex_unlock(&lock);
      next = 0;
      mynos_sleep(20000);
      continue;
    }
    period = 1000000u / ring->fps;
    if (next == 0 || t > next + period) next = t;     /* (late: from now) */
    if (t >= next) {
      draw(mynos_camera_next(ring), (int)ring->width, (int)ring->height, n++);
      mynos_camera_publish(ring, t);
      next += period;
    }
    pthread_mutex_unlock(&lock);
    t = now_us();
    if (next > t) mynos_sleep((unsigned int)(next - t));
  }
  return NULL;
}

/* ---- camera/1 ---- */

static const wire_request_doc docs[] = {
  { 0, "open", "(width:I,height:I,fps:I)", "(width:I,height:I,fps:I,bytes:I)",
    "The test pattern's pictures, as near that size and rate as it gives (no larger, even "
    "sizes, 1 to 30 a second); then the ring on the same connection (mynos_camera.h), "
    "filled while its wanted is 1. Only mediad's; one at a time." },
  { 0, "close", "U", "U", "The ring is the opener's no more." },
  { 0, "info", "U", "(name:S,width:I,height:I,fps:I)", "The camera's name, its largest pictures and their rate." },
};

/* the process that registered "media" (mediad), or -1 */
static int media_owner(void)
{
  static mynos_reg_entry_t e[128];
  int n = mynos_registryList(e, 128), i;
  for (i = 0; i < n; i++) if (!strcmp(e[i].name, "media")) return e[i].owner;
  return -1;
}

static void reply_error(int ch, const char * why)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, why);
  if (!w.error) mynos_send(ch, w.buf, w.len, 0);
  wire_writer_free(&w);
}

/* the ring taken back (under the lock) */
static void drop(void)
{
  if (!ring) return;
  free(ring);
  ring = NULL;
  opener = 0;
}

static void handle(int ch, const char * msg, unsigned int len)
{
  wire_reader r;
  wire_writer w;
  const char * id;
  unsigned int n;
  int caller = mynos_channelPeer(ch), kind;
  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  wire_writer_init(&w);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    wire_reply_description(&w, CAMERA_PROTOCOL, "A test camera (testcam): colour bars, a square, the "
                           "picture's number.", docs, sizeof docs / sizeof docs[0]);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    return;
  }
  wire_writer_free(&w);
  if (r.error || n != strlen(CAMERA_PROTOCOL) || memcmp(id, CAMERA_PROTOCOL, n)) {
    reply_error(ch, "invalid: " SERVICE " speaks " CAMERA_PROTOCOL);
    return;
  }
  kind = (int)wire_get_int(&r);
  if (kind == CAMERA_OPEN) {
    int wd = (int)wire_get_int(&r), ht = (int)wire_get_int(&r), fps = (int)wire_get_int(&r);
    struct mynos_camera_ring * nr;
    unsigned int size;
    if (r.error || !wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
    if (caller != media_owner()) { reply_error(ch, "refused: only mediad opens the camera"); return; }
    pthread_mutex_lock(&lock);
    /* (a mediad that died with it open: a new one takes it) */
    if (ring && opener == caller) { pthread_mutex_unlock(&lock); reply_error(ch, "busy: the camera is open"); return; }
    drop();
    if (wd > max_w) wd = max_w;
    if (ht > max_h) ht = max_h;
    if (wd < 16) wd = 16;
    if (ht < 16) ht = 16;
    wd &= ~1; ht &= ~1;
    if (fps < 1) fps = 1;
    if (fps > max_fps) fps = max_fps;
    size = mynos_camera_ring_bytes((uint32_t)wd, (uint32_t)ht);
    if (!(nr = aligned_alloc(PAGE, size))) { pthread_mutex_unlock(&lock); reply_error(ch, "out of memory"); return; }
    memset(nr, 0, CAMERA_HEADER);
    nr->magic = CAMERA_MAGIC;
    nr->width = (uint32_t)wd; nr->height = (uint32_t)ht; nr->fps = (uint32_t)fps;
    nr->picture = (uint32_t)(wd * ht * 3 / 2);
    nr->slot = mynos_camera_slot_bytes((uint32_t)wd, (uint32_t)ht);
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, wd); wire_put_int(&w, ht); wire_put_int(&w, fps); wire_put_int(&w, size);
    if (w.error || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_send(ch, nr, size, MYNOS_IPC_SHARED) < 0) {
      wire_writer_free(&w);
      free(nr);
      pthread_mutex_unlock(&lock);
      return;
    }
    wire_writer_free(&w);
    ring = nr; ring_size = size; opener = caller;
    mynos_log("testcam: %dx%d at %d a second, for process %d\n", wd, ht, fps, caller);
    pthread_mutex_unlock(&lock);
    return;
  }
  if (kind == CAMERA_CLOSE) {
    if (r.error || !wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
    pthread_mutex_lock(&lock);
    if (ring && opener != caller) { pthread_mutex_unlock(&lock); reply_error(ch, "not yours: another process opened the camera"); return; }
    drop();
    pthread_mutex_unlock(&lock);
    wire_writer_init(&w);
    wire_reply_ok(&w);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    return;
  }
  if (kind == CAMERA_INFO) {
    if (r.error || !wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_cstring(&w, "Test camera");
    wire_put_int(&w, max_w); wire_put_int(&w, max_h); wire_put_int(&w, max_fps);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    return;
  }
  reply_error(ch, "invalid: no such camera/1 request");
}

int main(int argc, char ** argv)
{
  pthread_t t;
  int port;
  if (argc > 2) { max_w = atoi(argv[1]) & ~1; max_h = atoi(argv[2]) & ~1; }
  if (argc > 3) max_fps = atoi(argv[3]);
  if (max_w < 16 || max_h < 16 || max_w > 4096 || max_h > 4096 || max_fps < 1 || max_fps > 60) {
    fprintf(stderr, "usage: testcam [WIDTH HEIGHT [FPS]]\n");
    return 1;
  }
  while ((port = mynos_registryRegister(SERVICE)) < 0) mynos_sleep(1000000);
  mynos_log("testcam: a test camera, %dx%d at %d a second (service %s)\n", max_w, max_h, max_fps, SERVICE);
  if (pthread_create(&t, NULL, writer, NULL) != 0) return 1;
  for (;;) {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    handle(ch, m->start, m->size);
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  return 0;
}
