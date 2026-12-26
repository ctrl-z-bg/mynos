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
 * uvcd: the driver of USB cameras (the USB Video Class, 1.0 and 1.1;
 * doc/decisions/webrtc.md, choice 13; doc/decisions/usb.md). No privilege:
 * usbd (usb/1) gives it the camera's packets, and it answers camera/1
 * (mynos_camera.h) as "camera", which only mediad opens, as testcam does.
 *
 * The main thread follows usbd's list of devices; the first camera found
 * is the camera (its video interfaces read: YUY2's sizes and rates, the
 * streaming interface's settings and their packets). A second thread
 * answers camera/1. Opened: the size that covers the one asked for (the
 * smallest; else the largest there is), the rate nearest the one asked
 * for, agreed with the camera (UVC 1.1, 4.3.1.1: probe, then commit).
 * While mediad wants pictures (its ring's wanted), a third thread runs
 * the camera: the setting whose packets carry what the camera said it
 * sends, the stream started framed (each packet whole: usb/1's stream,
 * packet -1), its packets put together into pictures by their headers
 * (UVC 1.1, 2.4.3.3: the frame's bit flips at a new picture, EOF ends
 * one, ERR spoils it), a picture with a packet lost or the wrong size
 * dropped, the others turned from YUY2 into I420 in mediad's ring, or
 * decoded from MJPEG (mjpeg.c). Not wanted: setting 0, where the camera
 * sends nothing.
 *
 * YUY2 and MJPEG: a size in both, YUY2 if it has the rate asked for (no
 * decoding), else the faster (many cameras' larger sizes: 30 a second in
 * MJPEG, 10 or 5 in YUY2, USB 2's bandwidth).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_usb.h>
#include <mynos_camera.h>
#include "mjpeg.h"

#define SERVICE "camera"
#define PAGE 4096
#define USB_RING (1 << 22)           /* bytes: 290 ms of 640x360 YUY2 at 30 a second */
#define MAXFRAMES 32
#define MAXALTS 16

/* a size, YUY2's or MJPEG's: its format's and frame's numbers, its rates (in 100 ns) */
struct frame {
  int format, index, w, h, mjpeg;
  int interval[16], nint;            /* the listed ones; or min, max, step */
  int continuous;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static int usb;                      /* usbd's port */

/* the camera: one at a time */
static struct {
  int present, id, gone;
  int vc, vs;                        /* its control and streaming interfaces */
  int uvc;                           /* bcdUVC: 0x0100, 0x0110... */
  struct frame frames[MAXFRAMES];
  int nframes;
  int alts[MAXALTS], packet[MAXALTS], nalts;  /* streaming settings, their packets' bytes */
  char name[64];
} cam;

/* the open camera: mediad's ring, the size agreed */
static struct mynos_camera_ring * ring;
static int opener, run_w, run_h, run_fps, run_frame, run_format, run_interval, run_mjpeg;
static int running;                  /* the camera's thread runs */

static uint64_t now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
}

/* ---- usb/1 requests (as uaudiod's) ---- */

static void begin(wire_writer * w, const char * protocol, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, protocol);
  wire_put_int(w, kind);
}

static int call(int port, wire_writer * w, void * shm, unsigned int size, wire_reader * r,
                mynos_msg_t ** m, char * why)
{
  int ch = w->error ? -1 : mynos_connectToPort(port), ret = -1;
  if (why) strcpy(why, "no answer");
  if (ch >= 0) {
    if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
        (!shm || mynos_send(ch, shm, size, MYNOS_IPC_SHARED) >= 0) &&
        mynos_recv(ch, m, 0, 0) >= 0) {
      wire_reader_init(r, (*m)->start, (*m)->size);
      if (wire_get_int(r) == 0) ret = 0;
      else {
        unsigned int n;
        const char * s = wire_get_string(r, &n);
        if (why) snprintf(why, 80, "%.*s", r->error ? 0 : (int)n, s ? s : "");
        mynos_freeMsg(m);
      }
    }
    mynos_freeChannel(ch);
  }
  wire_writer_free(w);
  return ret;
}

static int call_int(int port, wire_writer * w, void * shm, unsigned int size, char * why)
{
  wire_reader r;
  mynos_msg_t * m;
  int v = 0;
  if (call(port, w, shm, size, &r, &m, why) < 0) return -1;
  if (!wire_at_end(&r)) v = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  return v;
}

static int usb_iface(int kind, int iface, int arg, char * why)
{
  wire_writer w;
  begin(&w, "usb/1", kind);
  wire_put_int(&w, cam.id);
  wire_put_int(&w, iface);
  if (kind == 6) wire_put_int(&w, arg);            /* setting */
  return call_int(usb, &w, NULL, 0, why);
}

/* a class request on the streaming interface: SET_CUR (data sent), or a
   GET (len bytes read into out): the bytes, or -1 */
static int vs_request(int type, int req, int cs, unsigned char * data, int len, char * why)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * d;
  unsigned int n;
  begin(&w, "usb/1", 5);
  wire_put_int(&w, cam.id);
  wire_put_int(&w, cam.vs);
  wire_put_int(&w, type);
  wire_put_int(&w, req);
  wire_put_int(&w, cs << 8);
  wire_put_int(&w, cam.vs);
  wire_put_string(&w, type & 0x80 ? "" : (const char *)data, type & 0x80 ? 0 : (unsigned int)len);
  wire_put_int(&w, type & 0x80 ? len : 0);
  if (call(usb, &w, NULL, 0, &r, &msg, why) < 0) return -1;
  d = wire_get_string(&r, &n);
  if (r.error || (int)n > len) n = 0;
  if ((type & 0x80) && n) memcpy(data, d, n);
  mynos_freeMsg(&msg);
  return (int)n;
}

/* ---- the descriptors (UVC 1.1, 3.7 and 3.9; Uncompressed Payload 1.1, 3.1) ---- */

static const unsigned char yuy2[16] = { 'Y', 'U', 'Y', '2', 0, 0, 0x10, 0, 0x80, 0, 0, 0xAA, 0, 0x38, 0x9B, 0x71 };

static unsigned int le32(const unsigned char * p) { return p[0] | p[1] << 8 | p[2] << 16 | (unsigned int)p[3] << 24; }

/* a configuration's camera: 0 (cam filled), or -1 */
static int read_camera(const unsigned char * c, int len)
{
  int i, iface = -1, alt = 0, cls = 0, sub = 0, fmt_kind = 0, fmt = 0;   /* (kind: 1 YUY2, 2 MJPEG, 0 another) */
  cam.vc = cam.vs = -1;
  cam.nframes = cam.nalts = 0;
  cam.uvc = 0;
  for (i = 0; i + 2 <= len && c[i] >= 2 && i + c[i] <= len; i += c[i]) {
    const unsigned char * p = c + i;
    if (p[1] == 4 && p[0] >= 9) {                  /* an interface's setting */
      iface = p[2]; alt = p[3]; cls = p[5]; sub = p[6];
      if (cls == 14 && sub == 1 && cam.vc < 0) cam.vc = iface;
      if (cls == 14 && sub == 2 && cam.vs < 0) cam.vs = iface;
    } else if (cls != 14)
      continue;
    else if (p[1] == 0x24 && sub == 1 && p[2] == 1 && p[0] >= 5 && iface == cam.vc)
      cam.uvc = p[3] | p[4] << 8;                  /* VC_HEADER */
    else if (p[1] == 0x24 && sub == 2 && iface == cam.vs && p[2] == 4 && p[0] >= 27) {
      fmt = p[3];                                  /* VS_FORMAT_UNCOMPRESSED */
      fmt_kind = memcmp(p + 5, yuy2, 16) ? 0 : 1;
    } else if (p[1] == 0x24 && sub == 2 && iface == cam.vs && p[2] == 6 && p[0] >= 11) {
      fmt = p[3];                                  /* VS_FORMAT_MJPEG */
      fmt_kind = 2;
    } else if (p[1] == 0x24 && sub == 2 && iface == cam.vs && p[0] >= 26 && cam.nframes < MAXFRAMES &&
               ((p[2] == 5 && fmt_kind == 1) || (p[2] == 7 && fmt_kind == 2))) {
      /* VS_FRAME_UNCOMPRESSED, VS_FRAME_MJPEG (the same fields) */
      struct frame * f = &cam.frames[cam.nframes];
      int k, type = p[25];
      f->format = fmt; f->index = p[3]; f->mjpeg = fmt_kind == 2;
      f->w = p[5] | p[6] << 8; f->h = p[7] | p[8] << 8;
      f->nint = 0;
      f->continuous = type == 0;
      if (type == 0 && p[0] >= 38) {
        f->interval[0] = (int)le32(p + 26); f->interval[1] = (int)le32(p + 30); f->interval[2] = (int)le32(p + 34);
        f->nint = 3;
      } else
        for (k = 0; k < type && k < 16 && 26 + 4 * k + 4 <= p[0]; k++) f->interval[f->nint++] = (int)le32(p + 26 + 4 * k);
      if (f->w >= 16 && f->h >= 16 && !(f->w & 1) && !(f->h & 1) && f->nint > 0) cam.nframes++;
    } else if (p[1] == 5 && p[0] >= 7 && iface == cam.vs && alt > 0 && (p[2] & 0x80) && (p[3] & 3) == 1 &&
               cam.nalts < MAXALTS) {             /* a setting's isochronous IN endpoint */
      int mps = p[4] | (p[5] & 7) << 8, mult = 1 + (p[5] >> 3 & 3);
      cam.alts[cam.nalts] = alt;
      cam.packet[cam.nalts++] = mps * mult;
    }
  }
  return cam.vc >= 0 && cam.vs >= 0 && cam.nframes > 0 && cam.nalts > 0 ? 0 : -1;
}

/* a frame's shortest interval (its fastest rate) */
static int fastest(const struct frame * f)
{
  int k, best = f->interval[0];
  for (k = 1; k < f->nint && !f->continuous; k++) if (f->interval[k] < best) best = f->interval[k];
  return best;
}

/* the frame for an open of w x h at fps: the size that covers it (the
   nearest aspect first, then the smallest), else the largest; of that
   size, YUY2 if it has the rate, else the faster format */
static struct frame * choose_frame(int w, int h, int fps)
{
  struct frame * best = NULL, * big = NULL, * pick;
  int i, want = 10000000 / (fps > 0 ? fps : 15);
  for (i = 0; i < cam.nframes; i++) {
    struct frame * f = &cam.frames[i];
    if (!big || f->w * f->h > big->w * big->h) big = f;
    if (f->w >= w && f->h >= h) {
      /* (the same shape before a smaller one: 640x360 for 640x360, not 640x480) */
      int same = f->w * h == f->h * w, bsame = best && best->w * h == best->h * w;
      if (!best || (same && !bsame) || (same == bsame && f->w * f->h < best->w * best->h)) best = f;
    }
  }
  pick = best ? best : big;
  for (i = 0; i < cam.nframes; i++) {
    struct frame * f = &cam.frames[i];
    int ok, pok;
    if (f == pick || f->w != pick->w || f->h != pick->h) continue;
    ok = fastest(f) <= want; pok = fastest(pick) <= want;
    if ((ok && !pok) || (ok == pok && (ok ? !f->mjpeg && pick->mjpeg : fastest(f) < fastest(pick)))) pick = f;
  }
  return pick;
}

/* the interval (100 ns) nearest to fps */
static int choose_interval(struct frame * f, int fps)
{
  int want = 10000000 / (fps > 0 ? fps : 15), best = f->interval[0], i;
  if (f->continuous) {
    int lo = f->interval[0], hi = f->interval[1], step = f->interval[2] > 0 ? f->interval[2] : 1;
    if (want <= lo) return lo;
    if (want >= hi) return hi;
    return lo + (want - lo) / step * step;
  }
  for (i = 1; i < f->nint; i++)
    if (abs(f->interval[i] - want) < abs(best - want)) best = f->interval[i];
  return best;
}

/* ---- the camera's pictures ---- */

static void * pages(unsigned int size)
{
  void * p = aligned_alloc(PAGE, (size + PAGE - 1) / PAGE * PAGE);
  if (p) memset(p, 0, (size + PAGE - 1) / PAGE * PAGE);
  return p;
}

/* a YUY2 picture as I420 (the chroma of the even rows) */
static void yuy2_to_i420(const unsigned char * s, unsigned char * d, int w, int h)
{
  unsigned char * Y = d, * U = d + w * h, * V = U + (w / 2) * (h / 2);
  int x, y;
  for (y = 0; y < h; y++) {
    const unsigned char * r = s + (size_t)y * w * 2;
    unsigned char * yr = Y + (size_t)y * w;
    for (x = 0; x < w; x++) yr[x] = r[2 * x];
    if (!(y & 1)) {
      unsigned char * ur = U + (size_t)(y / 2) * (w / 2), * vr = V + (size_t)(y / 2) * (w / 2);
      for (x = 0; x < w / 2; x++) { ur[x] = r[4 * x + 1]; vr[x] = r[4 * x + 3]; }
    }
  }
}

/* a picture put together: into mediad's ring if whole and sound */
/* (spoiled: 1 a packet lost, 2 the camera's error bit, 4 more bytes than
   a picture's; the dropped counted by why: those, too short, MJPEG's not
   decoded) */
struct assembly {
  unsigned char * pic, * i420;       /* (MJPEG's: decoded here, out of the lock) */
  int have, size, spoiled, w, h, mjpeg;
  unsigned int frames, dropped, why[5];
  double decode_s;                   /* MJPEG's: the time its decoding took */
};
static void finish(struct assembly * a)
{
  int whole = a->mjpeg ? a->have > 0 : a->have == a->size, decoded = 1;
  if (whole && !a->spoiled && a->mjpeg) {
    uint64_t t0 = now_us();
    decoded = mjpeg_to_i420(a->pic, (size_t)a->have, a->i420, a->w, a->h) == 0;
    a->decode_s += (now_us() - t0) / 1e6;
  }
  if (whole && !a->spoiled && decoded) {
    pthread_mutex_lock(&lock);
    if (ring && (int)ring->width == a->w && (int)ring->height == a->h) {
      if (a->mjpeg) memcpy(mynos_camera_next(ring), a->i420, (size_t)a->w * a->h * 3 / 2);
      else yuy2_to_i420(a->pic, mynos_camera_next(ring), a->w, a->h);
      mynos_camera_publish(ring, now_us());
      a->frames++;
    }
    pthread_mutex_unlock(&lock);
  } else if (a->have) {
    a->dropped++;
    a->why[a->spoiled & 1 ? 0 : a->spoiled & 2 ? 1 : a->spoiled & 4 ? 2 : !decoded ? 4 : 3]++;
  }
  a->have = 0;
  a->spoiled = 0;
}

/* probe and commit (UVC 1.1, 4.3.1.1; 1.5's 48 bytes): the camera's packets' bytes, or -1 */
static int negotiate(int format, int frame, int interval, char * why)
{
  unsigned char p[48];
  int len = cam.uvc >= 0x0150 ? 48 : cam.uvc >= 0x0110 ? 34 : 26, got;
  memset(p, 0, sizeof p);
  p[0] = 1;                                        /* bmHint: the interval fixed */
  p[2] = (unsigned char)format;
  p[3] = (unsigned char)frame;
  p[4] = (unsigned char)interval; p[5] = (unsigned char)(interval >> 8);
  p[6] = (unsigned char)(interval >> 16); p[7] = (unsigned char)(interval >> 24);
  if (vs_request(0x21, 0x01, 1, p, len, why) < 0) return -1;            /* SET_CUR probe */
  got = vs_request(0xA1, 0x81, 1, p, len, why);                         /* GET_CUR probe */
  if (got < 26) { if (got >= 0) strcpy(why, "the camera's probe too short"); return -1; }
  if (vs_request(0x21, 0x01, 2, p, len, why) < 0) return -1;            /* SET_CUR commit */
  return (int)le32(p + 22);                        /* dwMaxPayloadTransferSize */
}

/* the camera on, its pictures into mediad's ring while it wants them,
   then off */
static void * camera_thread(void * arg)
{
  unsigned int usize = MYNOS_USB_RING_HEADER + USB_RING;
  struct mynos_usb_ring_header * in = pages(usize);
  unsigned char * data = (unsigned char *)in + MYNOS_USB_RING_HEADER, pkt[3072];
  int w, h, format, frame, interval, mjpeg, payload, alt = 0, apk = 0, j, k = -1, fid = -1;
  struct assembly st;
  char why[80] = "";
  wire_writer wr;
  (void)arg;
  pthread_mutex_lock(&lock);
  w = run_w; h = run_h; format = run_format; frame = run_frame; interval = run_interval; mjpeg = run_mjpeg;
  pthread_mutex_unlock(&lock);
  memset(&st, 0, sizeof st);
  /* (an MJPEG picture: its JPEG, smaller than YUY2's two bytes a pixel) */
  st.w = w; st.h = h; st.size = w * h * 2; st.mjpeg = mjpeg;
  if (!in || !(st.pic = malloc((size_t)st.size)) || (mjpeg && !(st.i420 = malloc((size_t)w * h * 3 / 2)))) {
    mynos_log("uvcd: out of memory\n");
    goto end;
  }
  payload = negotiate(format, frame, interval, why);
  if (payload < 0) { mynos_log("uvcd: %s: not agreed: %s\n", cam.name, why); goto end; }
  /* (the setting with the smallest packets that carry it; else the largest) */
  for (j = 0; j < cam.nalts; j++)
    if (cam.packet[j] >= payload && (k < 0 || cam.packet[j] < cam.packet[k])) k = j;
  if (k < 0) for (j = 0; j < cam.nalts; j++) if (k < 0 || cam.packet[j] > cam.packet[k]) k = j;
  alt = cam.alts[k]; apk = cam.packet[k];
  if (usb_iface(6, cam.vs, alt, why) < 0) { mynos_log("uvcd: %s: setting %d: %s\n", cam.name, alt, why); goto end; }
  in->size = USB_RING;
  begin(&wr, "usb/1", 7);                          /* stream, framed */
  wire_put_int(&wr, cam.id);
  wire_put_int(&wr, cam.vs);
  wire_put_int(&wr, -1);
  wire_put_int(&wr, USB_RING);
  if (call_int(usb, &wr, in, (usize + PAGE - 1) / PAGE * PAGE, why) < 0) {
    mynos_log("uvcd: %s: no stream: %s\n", cam.name, why);
    usb_iface(6, cam.vs, 0, NULL);
    goto end;
  }
  mynos_log("uvcd: %s: %s %dx%d at %.1f a second, setting %d (packets of %d for %d)\n", cam.name,
            mjpeg ? "MJPEG" : "YUY2", w, h, 10000000.0 / interval, alt, apk, payload);
  for (;;) {
    unsigned int written = __atomic_load_n(&in->written, __ATOMIC_ACQUIRE), at = in->read;
    int want;
    pthread_mutex_lock(&lock);
    /* (wanted, at the size this thread runs: another open, another size, another thread) */
    want = ring && __atomic_load_n(&ring->wanted, __ATOMIC_ACQUIRE) && !cam.gone
           && (int)ring->width == w && (int)ring->height == h;
    pthread_mutex_unlock(&lock);
    if (!want || __atomic_load_n(&in->ended, __ATOMIC_ACQUIRE)) break;
    while (written - at >= 4) {
      unsigned int hdr = 0, n, k;
      for (k = 0; k < 4; k++) hdr |= (unsigned int)data[(at + k) & (USB_RING - 1)] << (8 * k);
      n = hdr & 0xFFFF;
      if (written - at < 4 + n || n > sizeof pkt) break;    /* (never: put whole) */
      for (k = 0; k < n; k++) pkt[k] = data[(at + 4 + k) & (USB_RING - 1)];
      at += 4 + n;
      if (hdr & MYNOS_USB_PACKET_LOST) { st.spoiled |= 1; continue; }
      if (n < 2 || pkt[0] < 2 || pkt[0] > n) continue;    /* (an empty packet: nothing to send now) */
      if (fid >= 0 && (pkt[1] & 1) != fid) finish(&st);   /* a new picture began: the last one ends */
      fid = pkt[1] & 1;
      if (pkt[1] & 0x40) st.spoiled |= 2;         /* ERR */
      if ((int)n > pkt[0]) {
        int len = (int)n - pkt[0];
        if (st.have + len > st.size) st.spoiled |= 4;
        else { memcpy(st.pic + st.have, pkt + pkt[0], (size_t)len); st.have += len; }
      }
      if (pkt[1] & 2) { finish(&st); fid = -1; }  /* EOF */
    }
    __atomic_store_n(&in->read, at, __ATOMIC_RELEASE);
    mynos_sleep(5000);
  }
  mynos_log("uvcd: %s: %u pictures, %u dropped (%u a packet lost, %u the camera's error, %u too long, "
            "%u too short, %u not decoded); %u packets, %u lost, %u bytes found the ring full\n", cam.name, st.frames,
            st.dropped, st.why[0], st.why[1], st.why[2], st.why[3], st.why[4], in->packets, in->lost, in->dropped);
  if (mjpeg && st.frames) mynos_log("uvcd: %s: MJPEG decoded in %.1f ms a picture\n", cam.name, st.decode_s * 1000 / st.frames);
  usb_iface(6, cam.vs, 0, NULL);
end:
  free(st.i420);
  free(st.pic);
  free(in);
  pthread_mutex_lock(&lock);
  running = 0;
  pthread_mutex_unlock(&lock);
  return NULL;
}

/* the camera's thread started, when mediad wants pictures and it is not
   running; every 20 ms */
static void * starter(void * arg)
{
  (void)arg;
  for (;;) {
    pthread_t t;
    int start;
    pthread_mutex_lock(&lock);
    start = ring && __atomic_load_n(&ring->wanted, __ATOMIC_ACQUIRE) && !running && cam.present && !cam.gone;
    if (start) running = 1;
    pthread_mutex_unlock(&lock);
    if (start) {
      if (pthread_create(&t, NULL, camera_thread, NULL) != 0) {
        pthread_mutex_lock(&lock);
        running = 0;
        pthread_mutex_unlock(&lock);
      } else
        pthread_detach(t);
    }
    mynos_sleep(20000);
  }
  return NULL;
}

/* ---- camera/1 ---- */

static const wire_request_doc docs[] = {
  { 0, "open", "(width:I,height:I,fps:I)", "(width:I,height:I,fps:I,bytes:I)",
    "The camera's pictures: the size of its own that covers the one asked for (the smallest; "
    "else its largest), the rate nearest; then the ring on the same connection "
    "(mynos_camera.h), filled while its wanted is 1. Only mediad's; one at a time." },
  { 0, "close", "U", "U", "The ring is the opener's no more." },
  { 0, "info", "U", "(name:S,width:I,height:I,fps:I)", "The camera's name, its largest pictures and their rate." },
};

static int media_owner(void)
{
  static mynos_reg_entry_t e[128];
  int n = mynos_registryList(e, 128), i;
  for (i = 0; i < n; i++) if (!strcmp(e[i].name, "media") && mynos_userOf(e[i].owner) == 0) return e[i].owner;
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

/* the ring taken back (under the lock; the camera's thread sees it gone) */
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
    wire_reply_description(&w, CAMERA_PROTOCOL, "A USB camera (uvcd, the USB Video Class).", docs,
                           sizeof docs / sizeof docs[0]);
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
    int wd = (int)wire_get_int(&r), ht = (int)wire_get_int(&r), fps = (int)wire_get_int(&r), interval;
    struct mynos_camera_ring * nr;
    struct frame * f;
    unsigned int size;
    if (r.error || !wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
    if (mynos_inFront(caller) != 1) { reply_error(ch, "denied: the camera is for who sits here"); return; }
    if (caller != media_owner()) { reply_error(ch, "refused: only mediad opens the camera"); return; }
    pthread_mutex_lock(&lock);
    if (!cam.present || cam.gone) { pthread_mutex_unlock(&lock); reply_error(ch, "no camera: unplugged"); return; }
    if (ring && opener == caller) { pthread_mutex_unlock(&lock); reply_error(ch, "busy: the camera is open"); return; }
    drop();
    f = choose_frame(wd, ht, fps);
    interval = choose_interval(f, fps);
    size = mynos_camera_ring_bytes((uint32_t)f->w, (uint32_t)f->h);
    if (!(nr = aligned_alloc(PAGE, size))) { pthread_mutex_unlock(&lock); reply_error(ch, "out of memory"); return; }
    memset(nr, 0, CAMERA_HEADER);
    nr->magic = CAMERA_MAGIC;
    nr->width = (uint32_t)f->w; nr->height = (uint32_t)f->h;
    nr->fps = (uint32_t)((10000000 + interval / 2) / interval);
    nr->picture = (uint32_t)(f->w * f->h * 3 / 2);
    nr->slot = mynos_camera_slot_bytes((uint32_t)f->w, (uint32_t)f->h);
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, f->w); wire_put_int(&w, f->h); wire_put_int(&w, (int)nr->fps); wire_put_int(&w, (int)size);
    if (w.error || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_send(ch, nr, size, MYNOS_IPC_SHARED) < 0) {
      wire_writer_free(&w);
      free(nr);
      pthread_mutex_unlock(&lock);
      return;
    }
    wire_writer_free(&w);
    /* (the camera's thread uses the ring under the lock: another one, of
       another size, ends it; the starter runs one again) */
    ring = nr; opener = caller;
    run_w = f->w; run_h = f->h; run_fps = (int)nr->fps;
    run_format = f->format; run_frame = f->index; run_interval = interval; run_mjpeg = f->mjpeg;
    mynos_log("uvcd: %s: %s %dx%d at %d a second, for process %d\n", cam.name, f->mjpeg ? "MJPEG" : "YUY2",
              f->w, f->h, (int)nr->fps, caller);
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
    int i, bw = 0, bh = 0, fps = 0;
    if (r.error || !wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
    pthread_mutex_lock(&lock);
    for (i = 0; i < cam.nframes; i++) {
      struct frame * f = &cam.frames[i];
      int best = fastest(f);
      if (f->w * f->h > bw * bh || (f->w * f->h == bw * bh && best > 0 && (10000000 + best / 2) / best > fps)) { bw = f->w; bh = f->h; fps = best > 0 ? (10000000 + best / 2) / best : 0; }
    }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_cstring(&w, cam.present ? cam.name : "");
    wire_put_int(&w, bw); wire_put_int(&w, bh); wire_put_int(&w, fps);
    pthread_mutex_unlock(&lock);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    return;
  }
  reply_error(ch, "invalid: no such camera/1 request");
}

static void * service(void * arg)
{
  int port;
  (void)arg;
  while ((port = mynos_registryRegister(SERVICE)) < 0) mynos_sleep(1000000);
  for (;;) {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    handle(ch, m->start, m->size);
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  return NULL;
}

/* ---- usbd's devices ---- */

/* a device new to us: the camera, if it is one and there is none */
static void look(int id, const char * name)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * c;
  unsigned int n;
  char why[80];
  int ok, i;
  static int started;
  pthread_t t;
  pthread_mutex_lock(&lock);
  if (cam.present && !cam.gone) { pthread_mutex_unlock(&lock); return; }
  pthread_mutex_unlock(&lock);
  begin(&w, "usb/1", 2);                           /* configuration */
  wire_put_int(&w, id);
  if (call(usb, &w, NULL, 0, &r, &msg, NULL) < 0) return;
  c = wire_get_string(&r, &n);
  pthread_mutex_lock(&lock);
  memset(&cam, 0, sizeof cam);
  cam.id = id;
  snprintf(cam.name, sizeof cam.name, "%s", *name ? name : "a USB camera");
  ok = !r.error && read_camera((const unsigned char *)c, (int)n) == 0;
  pthread_mutex_unlock(&lock);
  mynos_freeMsg(&msg);
  if (!ok) { mynos_log("uvcd: %s: a video device with no YUY2 pictures (MJPEG only?)\n", cam.name); return; }
  if (usb_iface(3, cam.vc, 0, why) < 0 || usb_iface(3, cam.vs, 0, why) < 0) {
    mynos_log("uvcd: %s: not claimed: %s\n", cam.name, why);
    return;
  }
  pthread_mutex_lock(&lock);
  cam.present = 1;
  pthread_mutex_unlock(&lock);
  for (i = 0; i < cam.nframes; i++)
    mynos_log("uvcd: %s: %s %dx%d, %d rates, up to %.1f a second\n", cam.name, cam.frames[i].mjpeg ? "MJPEG" : "YUY2",
              cam.frames[i].w, cam.frames[i].h, cam.frames[i].nint, 10000000.0 / fastest(&cam.frames[i]));
  if (!started) {
    started = 1;
    if (pthread_create(&t, NULL, service, NULL) == 0) pthread_detach(t);
    if (pthread_create(&t, NULL, starter, NULL) == 0) pthread_detach(t);
  }
}

int main(void)
{
  int i, k, n, changes, newest = 0;
  for (i = 0; (usb = mynos_registryLookUp("usb")) < 0; i++) {
    if (i == 20) return 0;                         /* no USB here: by choice */
    mynos_sleep(500000);
  }
  for (;;) {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    struct { int id, video; char name[64]; } devs[32];
    begin(&w, "usb/1", 0);                         /* devices */
    if (call(usb, &w, NULL, 0, &r, &m, NULL) < 0) return 1;  /* usbd ended: init starts us again */
    changes = (int)wire_get_int(&r);
    n = (int)wire_get_int(&r);
    for (i = 0; i < n && !r.error; i++) {
      int ifs, id = (int)wire_get_int(&r), video = 0;
      char text[64];
      unsigned int len;
      const char * s;
      wire_get_string(&r, &len);                   /* place */
      for (k = 0; k < 3; k++) wire_get_int(&r);    /* vendor, product, class */
      wire_get_string(&r, &len);                   /* speed */
      s = wire_get_string(&r, &len);
      snprintf(text, sizeof text, "%.*s", r.error ? 0 : (int)len, s ? s : "");
      ifs = (int)wire_get_int(&r);
      for (k = 0; k < ifs && !r.error; k++) {
        int cls, sub;
        wire_get_int(&r);
        cls = (int)wire_get_int(&r);
        sub = (int)wire_get_int(&r);
        wire_get_int(&r);
        wire_get_int(&r);
        video |= cls == 14 && sub == 2;
      }
      if (i < 32) { devs[i].id = id; devs[i].video = video; strcpy(devs[i].name, text); }
    }
    if (n > 32) n = 32;
    k = r.error;
    mynos_freeMsg(&m);
    if (k) return 1;
    /* the camera unplugged: opens refused, its thread ends (its stream ended) */
    pthread_mutex_lock(&lock);
    for (i = 0; i < n && devs[i].id != cam.id; i++) ;
    if (cam.present && !cam.gone && i == n) {
      cam.gone = 1;
      mynos_log("uvcd: %s: unplugged\n", cam.name);
    }
    pthread_mutex_unlock(&lock);
    /* the new ones (usbd's numbers only grow) */
    for (i = 0, k = newest; i < n; i++) {
      if (devs[i].id > newest && devs[i].video) look(devs[i].id, devs[i].name);
      if (devs[i].id > k) k = devs[i].id;
    }
    newest = k;
    begin(&w, "usb/1", 1);                         /* changed */
    wire_put_int(&w, changes);
    if (call_int(usb, &w, NULL, 0, NULL) < 0) return 1;
  }
}
