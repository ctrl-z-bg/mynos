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
 * hidpadd: game controllers on USB (mynos-e35k.6; HID 1.11, its report
 * descriptors; doc/decisions/usb.md). No privilege: usbd (usb/1) gives it
 * the controller's reports through a shared ring; it offers programs the
 * service "gamepad" (protocol gamepad/1): the controllers plugged in, each
 * one's buttons, sticks and D-pad.
 *
 * A controller is any HID interface whose report descriptor has a
 * Joystick or a Game Pad application collection (Generic Desktop 4 or 5):
 * from it, where its axes are (X, Y, Z, Rx, Ry, Rz, sliders: the sticks
 * and triggers), its hat switch (the D-pad) and its buttons, in which
 * report. Its axes are given from -32767 to 32767 (0 in the middle), the
 * hat as 0 (up) to 7 clockwise, -1 when not pressed, the buttons as bits
 * (1 the first). Xbox controllers speak their own protocol, not HID: not
 * here (mynos-e35k.7).
 *
 *   hidpadd          the driver (init.rc's, started by devd; it ends when it
 *                    drives no controller)
 *   hidpadd watch    the controllers' state, printed at each change
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_usb.h>

#define PAGE 4096
#define RING 4096
#define MAXPAD 4
#define MAXAXIS 8
#define SERVICE "gamepad"
#define PROTOCOL "gamepad/1"

struct field { int id, off, size, lmin, lmax, usage; };

struct pad {
  int used, gone, usb_id, iface;
  char name[64];
  int has_ids;                        /* the reports start with their id */
  struct field axes[MAXAXIS], hat, buttons;   /* buttons: size = how many */
  int naxes;
  /* the state (lock) */
  int version, button_bits, hat_dir, axis[MAXAXIS];
};
static struct pad pads[MAXPAD];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t moved = PTHREAD_COND_INITIALIZER;
static int usb;

/* ---- requests (as umsd's) ---- */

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

static int call_unit(int port, wire_writer * w, void * shm, unsigned int size, char * why)
{
  wire_reader r;
  mynos_msg_t * m;
  if (call(port, w, shm, size, &r, &m, why) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* a request on endpoint 0 to the interface: up to [len] bytes read into
   [in] (type with 0x80), none sent; the bytes read, or -1 */
static int control(struct pad * p, int type, int req, int value, int len, unsigned char * in)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  const char * s;
  unsigned int n;
  begin(&w, "usb/1", 5);
  wire_put_int(&w, p->usb_id);
  wire_put_int(&w, p->iface);
  wire_put_int(&w, type);
  wire_put_int(&w, req);
  wire_put_int(&w, value);
  wire_put_int(&w, p->iface);
  wire_put_string(&w, "", 0);
  wire_put_int(&w, len);
  if (call(usb, &w, NULL, 0, &r, &m, NULL) < 0) return -1;
  s = wire_get_string(&r, &n);
  if (r.error || (int)n > len) n = 0;
  if (in && n) memcpy(in, s, n);
  mynos_freeMsg(&m);
  return (int)n;
}

/* ---- the report descriptor (HID 1.11, 6.2.2) ---- */

/* the controller's fields: 0, or -1 if it is no game controller */
static int parse(struct pad * p, const unsigned char * d, int len)
{
  int i = 0, page = 0, size = 0, count = 0, id = 0, lmin = 0, lmax = 0, depth = 0, game = 0;
  int usages[16], nu = 0, umin = -1, umax = -1, offs[256];
  memset(offs, 0, sizeof offs);
  p->naxes = 0;
  p->hat.size = p->buttons.size = 0;
  p->has_ids = 0;
  while (i < len) {
    int b = d[i], bsize = (b & 3) == 3 ? 4 : (b & 3), tag = b & 0xFC, v = 0, k;
    unsigned int u = 0;
    if (b == 0xFE) { if (i + 2 < len) i += 3 + d[i + 1]; else break; continue; }   /* a long item */
    if (i + 1 + bsize > len) break;
    for (k = 0; k < bsize; k++) u |= (unsigned int)d[i + 1 + k] << (8 * k);
    v = bsize == 1 ? (signed char)u : bsize == 2 ? (short)u : (int)u;
    i += 1 + bsize;
    switch (tag) {
    case 0x04: page = (int)u; break;                       /* Usage Page */
    case 0x14: lmin = v; break;                            /* Logical Minimum */
    case 0x24: lmax = bsize < 4 && v < lmin ? (int)u : v; break;   /* Logical Maximum */
    case 0x74: size = (int)u; break;                       /* Report Size */
    case 0x84: id = (int)u; p->has_ids = 1; break;         /* Report ID */
    case 0x94: count = (int)u; break;                      /* Report Count */
    case 0x08: if (nu < 16) usages[nu++] = (int)(bsize == 4 ? u : (unsigned int)page << 16 | u); break;
    case 0x18: umin = (int)(bsize == 4 ? u : (unsigned int)page << 16 | u); break;
    case 0x28: umax = (int)(bsize == 4 ? u : (unsigned int)page << 16 | u); break;
    case 0xA0:                                             /* Collection */
      if (depth == 0 && nu > 0 && (usages[0] == 0x10004 || usages[0] == 0x10005)) game = 1;
      depth++; nu = 0; umin = umax = -1;
      break;
    case 0xC0: depth--; break;                             /* End Collection */
    case 0x80: {                                           /* Input */
      int f, at = id < 256 ? offs[id] : 0;
      for (f = 0; f < count; f++) {
        int usage = f < nu ? usages[f] : nu > 0 ? usages[nu - 1] : umin >= 0 ? umin + f : -1;
        if (umin >= 0 && nu == 0 && umin + f > umax) usage = -1;
        if (game && !(u & 1) && usage >= 0) {              /* (not a constant) */
          struct field fl = { id, at + f * size, size, lmin, lmax, usage & 0xFFFF };
          if ((usage >> 16) == 1 && (usage & 0xFFFF) >= 0x30 && (usage & 0xFFFF) <= 0x36 && p->naxes < MAXAXIS)
            p->axes[p->naxes++] = fl;
          else if ((usage >> 16) == 1 && (usage & 0xFFFF) == 0x39 && !p->hat.size) p->hat = fl;
          else if ((usage >> 16) == 9 && size == 1) {
            if (!p->buttons.size) { p->buttons = fl; p->buttons.size = 0; }
            if (p->buttons.id == id && at + f * size == p->buttons.off + p->buttons.size && p->buttons.size < 32)
              p->buttons.size++;
          }
        }
      }
      if (id < 256) offs[id] = at + count * size;
      nu = 0; umin = umax = -1;
      break;
    }
    case 0x90: case 0xB0: nu = 0; umin = umax = -1; break; /* Output, Feature */
    }
  }
  return game && (p->naxes || p->hat.size || p->buttons.size) ? 0 : -1;
}

static int bits(const unsigned char * r, int len, int off, int size, int sign)
{
  unsigned int v = 0;
  int i;
  if (size <= 0 || size > 32 || off + size > len * 8) return 0;
  for (i = 0; i < size; i++)
    if (r[(off + i) / 8] & (1 << ((off + i) % 8))) v |= 1u << i;
  if (sign && size < 32 && (v & (1u << (size - 1)))) v |= ~0u << size;
  return (int)v;
}

/* a report into the state: whether it changed */
static int decode(struct pad * p, const unsigned char * r, int len)
{
  int i, id = 0, b, h, changed = 0;
  if (p->has_ids) { if (len < 1) return 0; id = r[0]; r++; len--; }
  for (i = 0; i < p->naxes; i++) {
    struct field * f = &p->axes[i];
    int v, span = f->lmax - f->lmin, a;
    if (f->id != id) continue;
    v = bits(r, len, f->off, f->size, f->lmin < 0);
    a = span > 0 ? (int)(((long long)(v - f->lmin) * 65534) / span) - 32767 : 0;
    if (a > -800 && a < 800) a = 0;                        /* (the middle: a little play) */
    if (a != p->axis[i]) { p->axis[i] = a; changed = 1; }
  }
  if (p->hat.size && p->hat.id == id) {
    int v = bits(r, len, p->hat.off, p->hat.size, 0) - p->hat.lmin;
    int n = p->hat.lmax - p->hat.lmin + 1;
    h = v >= 0 && v < n ? (n == 4 ? v * 2 : v) : -1;       /* (4 directions, or 8) */
    if (h != p->hat_dir) { p->hat_dir = h; changed = 1; }
  }
  if (p->buttons.size && p->buttons.id == id) {
    b = bits(r, len, p->buttons.off, p->buttons.size, 0);
    if (b != p->button_bits) { p->button_bits = b; changed = 1; }
  }
  return changed;
}

/* ---- each controller ---- */

/* devd started hidpadd for a HID interface (doc/decisions/usb.md, choice
   9): without a controller left (the last unplugged, or what it was
   started for not one: a keyboard's media keys) it ends, its work done.
   Under the lock: look marks a pad used before its thread starts */
static void ends_if_none(void)
{
  int i;
  for (i = 0; i < MAXPAD; i++) if (pads[i].used && !pads[i].gone) return;
  mynos_log("hidpadd: no game controller: ending\n");
  exit(0);
}

static void * pad_thread(void * arg)
{
  struct pad * p = arg;
  wire_writer w;
  unsigned char hd[9], desc[1024];
  char why[80];
  int dlen, n, i;
  unsigned int size = MYNOS_USB_RING_HEADER + RING;
  struct mynos_usb_ring_header * h = NULL;
  unsigned char * data;
  begin(&w, "usb/1", 3);                           /* claim */
  wire_put_int(&w, p->usb_id);
  wire_put_int(&w, p->iface);
  if (call_unit(usb, &w, NULL, 0, why) < 0) { mynos_log("hidpadd: %s: not claimed: %s\n", p->name, why); goto end; }
  /* its report descriptor: its HID descriptor's length of it */
  n = control(p, 0x81, 6, 0x2100, 9, hd);
  dlen = n >= 9 ? hd[7] | hd[8] << 8 : 0;
  if (dlen <= 0 || dlen > (int)sizeof desc) dlen = sizeof desc;
  dlen = control(p, 0x81, 6, 0x2200, dlen, desc);
  if (dlen <= 0 || parse(p, desc, dlen) < 0) {
    begin(&w, "usb/1", 4);                         /* release: not a controller */
    wire_put_int(&w, p->usb_id);
    wire_put_int(&w, p->iface);
    call_unit(usb, &w, NULL, 0, NULL);
    goto end;
  }
  control(p, 0x21, 0x0A, 0, 0, NULL);              /* SET_IDLE: only changes */
  h = calloc(1, (size + PAGE - 1) / PAGE * PAGE);
  if (!h) goto end;
  h->size = RING;
  begin(&w, "usb/1", 10);                          /* reports */
  wire_put_int(&w, p->usb_id);
  wire_put_int(&w, p->iface);
  wire_put_int(&w, RING);
  if (call_unit(usb, &w, h, (size + PAGE - 1) / PAGE * PAGE, why) < 0) {
    mynos_log("hidpadd: %s: no reports: %s\n", p->name, why);
    goto end;
  }
  mynos_log("hidpadd: %s: a game controller, %d axes, %s%d buttons\n", p->name, p->naxes,
            p->hat.size ? "a D-pad, " : "", p->buttons.size);
  data = (unsigned char *)h + MYNOS_USB_RING_HEADER;
  for (;;) {
    unsigned int written = __atomic_load_n(&h->written, __ATOMIC_ACQUIRE), at = h->read;
    if (__atomic_load_n(&h->ended, __ATOMIC_ACQUIRE)) break;
    while (at != written) {
      unsigned char r[256];
      int len = data[at & (RING - 1)];
      for (i = 0; i < len; i++) r[i] = data[(at + 1 + i) & (RING - 1)];
      at += 1 + (unsigned int)len;
      pthread_mutex_lock(&lock);
      if (decode(p, r, len)) { p->version++; pthread_cond_broadcast(&moved); }
      pthread_mutex_unlock(&lock);
    }
    __atomic_store_n(&h->read, at, __ATOMIC_RELEASE);
    mynos_sleep(4000);
  }
  mynos_log("hidpadd: %s: gone\n", p->name);
end:
  free(h);
  pthread_mutex_lock(&lock);
  p->gone = 1;
  p->version++;
  pthread_cond_broadcast(&moved);
  ends_if_none();
  pthread_mutex_unlock(&lock);
  return NULL;
}

/* ---- the service gamepad/1 ---- */

static const wire_request_doc docs[] = {
  { 1, "pads", "U", "L(pad:I,name:S,axes:I,dpad:I,buttons:I)",
    "The game controllers plugged in: each one's number, name, how many axes (sticks, "
    "triggers), whether it has a D-pad, how many buttons." },
  { 1, "state", "pad:I", "(version:I,buttons:I,dpad:I,axes:L I)",
    "A controller's state: its buttons (bit 0 the first), its D-pad (0 up to 7 clockwise, -1 "
    "none pressed), its axes (-32767 to 32767, 0 in the middle); version moves at each change." },
  { 1, "changed", "(pad:I,version:I,timeout:I)", "(version:I,buttons:I,dpad:I,axes:L I)",
    "The same, once it differs from that version (or timeout ms have passed, at most 10000)." },
};

static void put_state(wire_writer * w, struct pad * p)
{
  int i;
  wire_reply_ok(w);
  wire_put_int(w, p->version);
  wire_put_int(w, p->button_bits);
  wire_put_int(w, p->hat_dir);
  wire_put_int(w, p->naxes);
  for (i = 0; i < p->naxes; i++) wire_put_int(w, p->axis[i]);
}

static struct pad * pad_of(int n)
{
  return n >= 1 && n <= MAXPAD && pads[n - 1].used && !pads[n - 1].gone ? &pads[n - 1] : NULL;
}

struct waiter { int ch, pad, version, timeout; };

static void * wait_thread(void * arg)
{
  struct waiter * wt = arg;
  wire_writer w;
  struct pad * p;
  struct timespec until;
  clock_gettime(CLOCK_REALTIME, &until);
  until.tv_sec += wt->timeout / 1000;
  until.tv_nsec += (long)(wt->timeout % 1000) * 1000000;
  if (until.tv_nsec >= 1000000000) { until.tv_sec++; until.tv_nsec -= 1000000000; }
  wire_writer_init(&w);
  pthread_mutex_lock(&lock);
  while ((p = pad_of(wt->pad)) && p->version == wt->version &&
         pthread_cond_timedwait(&moved, &lock, &until) == 0) ;
  if ((p = pad_of(wt->pad))) put_state(&w, p);
  else wire_reply_error(&w, "no such controller");
  pthread_mutex_unlock(&lock);
  if (!w.error) mynos_send(wt->ch, w.buf, w.len, 0);
  wire_writer_free(&w);
  mynos_freeChannel(wt->ch);
  free(wt);
  return NULL;
}

/* one request: answered, or handed to a thread that waits (changed) */
static int serve(int ch, wire_reader * r, wire_writer * w)
{
  long long kind = wire_get_int(r);
  int i, n;
  struct pad * p;
  if (kind == 0) {
    if (!wire_at_end(r)) { wire_reply_error(w, "invalid"); return 0; }
    wire_reply_ok(w);
    for (i = n = 0; i < MAXPAD; i++) n += pads[i].used && !pads[i].gone;
    wire_put_int(w, n);
    for (i = 0; i < MAXPAD; i++) {
      if (!pads[i].used || pads[i].gone) continue;
      wire_put_int(w, i + 1);
      wire_put_cstring(w, pads[i].name);
      wire_put_int(w, pads[i].naxes);
      wire_put_int(w, pads[i].hat.size > 0);
      wire_put_int(w, pads[i].buttons.size);
    }
    return 0;
  }
  n = (int)wire_get_int(r);
  if (kind == 1) {
    if (r->error || !wire_at_end(r)) { wire_reply_error(w, "invalid"); return 0; }
    if (!(p = pad_of(n))) { wire_reply_error(w, "no such controller"); return 0; }
    put_state(w, p);
    return 0;
  }
  if (kind == 2) {
    struct waiter * wt;
    pthread_t t;
    int version = (int)wire_get_int(r), timeout = (int)wire_get_int(r);
    if (r->error || !wire_at_end(r)) { wire_reply_error(w, "invalid"); return 0; }
    if (!pad_of(n)) { wire_reply_error(w, "no such controller"); return 0; }
    wt = malloc(sizeof *wt);
    if (!wt) { wire_reply_error(w, "out of memory"); return 0; }
    wt->ch = ch; wt->pad = n; wt->version = version;
    wt->timeout = timeout < 0 ? 0 : timeout > 10000 ? 10000 : timeout;
    if (pthread_create(&t, NULL, wait_thread, wt) != 0) { free(wt); wire_reply_error(w, "busy"); return 0; }
    pthread_detach(t);
    return 1;                                      /* (its thread answers) */
  }
  wire_reply_error(w, "unknown request");
  return 0;
}

static void * service_thread(void * arg)
{
  int port = (int)(long)arg;
  for (;;) {
    int ch = mynos_listenPort(port), later = 0;
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    pthread_mutex_lock(&lock);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL, "Game controllers (hidpadd): their buttons, D-pads and sticks.",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen))
      later = serve(ch, &r, &w);
    else
      wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    pthread_mutex_unlock(&lock);
    if (!later) {
      if (!w.error) mynos_send(ch, w.buf, w.len, 0);
      mynos_freeChannel(ch);
    }
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
  }
  return NULL;
}

/* ---- a device new to us: a thread for each HID interface not a boot
   keyboard's or mouse's (usbd's own) ---- */

static void look(int id, const char * name, int iface)
{
  int i, k;
  pthread_t t;
  pthread_mutex_lock(&lock);
  for (i = 0; i < MAXPAD && pads[i].used && !pads[i].gone; i++) ;
  if (i == MAXPAD) { pthread_mutex_unlock(&lock); return; }
  memset(&pads[i], 0, sizeof pads[i]);
  pads[i].used = 1;
  pads[i].usb_id = id;
  pads[i].iface = iface;
  pads[i].hat_dir = -1;
  snprintf(pads[i].name, sizeof pads[i].name, "%s", *name ? name : "a game controller");
  for (k = (int)strlen(pads[i].name); k > 0 && pads[i].name[k - 1] == ' '; k--) pads[i].name[k - 1] = 0;   /* (DragonRise: padded) */
  pthread_mutex_unlock(&lock);
  if (pthread_create(&t, NULL, pad_thread, &pads[i]) == 0) pthread_detach(t);
  else pads[i].used = 0;
}

/* ---- hidpadd watch: the state at each change ---- */

static int watch(void)
{
  int port, versions[MAXPAD + 1], k;
  for (k = 0; (port = mynos_registryLookUp(SERVICE)) < 0; k++) {
    if (k == 20) { fprintf(stderr, "hidpadd: no gamepad service\n"); return 1; }
    mynos_sleep(250000);
  }
  for (k = 0; k <= MAXPAD; k++) versions[k] = -1;
  for (;;) {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    int n, i, pad = 0;
    begin(&w, PROTOCOL, 0);
    if (call(port, &w, NULL, 0, &r, &m, NULL) < 0) return 1;
    n = (int)wire_get_int(&r);
    for (i = 0; i < n && !r.error; i++) {           /* (the first one watched) */
      unsigned int len;
      int id = (int)wire_get_int(&r);
      const char * s = wire_get_string(&r, &len);
      int ax = (int)wire_get_int(&r), dp = (int)wire_get_int(&r), bt = (int)wire_get_int(&r);
      if (!pad) pad = id;
      if (versions[id] < 0) printf("pad %d: %.*s, %d axes, %s%d buttons\n", id, (int)len, s, ax, dp ? "a D-pad, " : "", bt);
    }
    mynos_freeMsg(&m);
    if (!pad) { mynos_sleep(500000); continue; }
    begin(&w, PROTOCOL, 2);
    wire_put_int(&w, pad);
    wire_put_int(&w, versions[pad]);
    wire_put_int(&w, 5000);
    if (call(port, &w, NULL, 0, &r, &m, NULL) < 0) { versions[pad] = -1; continue; }
    {
      int v = (int)wire_get_int(&r), b = (int)wire_get_int(&r), d = (int)wire_get_int(&r),
          na = (int)wire_get_int(&r);
      if (v != versions[pad]) {
        printf("pad %d: buttons %03x  dpad %2d  axes", pad, b, d);
        for (i = 0; i < na && !r.error; i++) printf(" %6d", (int)wire_get_int(&r));
        printf("\n");
        fflush(stdout);
        versions[pad] = v;
      }
    }
    mynos_freeMsg(&m);
  }
}

int main(int argc, char ** argv)
{
  int i, k, n, changes, newest = 0, port;
  pthread_t t;
  if (argc > 1 && !strcmp(argv[1], "watch")) return watch();
  for (i = 0; (usb = mynos_registryLookUp("usb")) < 0; i++) {
    if (i == 20) return 0;                         /* no USB here: by choice */
    mynos_sleep(500000);
  }
  port = mynos_registryRegister(SERVICE);
  if (port < 0 || pthread_create(&t, NULL, service_thread, (void *)(long)port) != 0) {
    mynos_log("hidpadd: no service %s (%d)\n", SERVICE, port);
    return 1;
  }
  for (;;) {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    struct { int id, iface; char name[64]; } devs[32];
    begin(&w, "usb/1", 0);                         /* devices */
    if (call(usb, &w, NULL, 0, &r, &m, NULL) < 0) return 1;
    changes = (int)wire_get_int(&r);
    n = (int)wire_get_int(&r);
    for (i = 0; i < n && !r.error; i++) {
      int ifs, id = (int)wire_get_int(&r), hid = -1;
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
        int num = (int)wire_get_int(&r), cls = (int)wire_get_int(&r), sub = (int)wire_get_int(&r);
        int proto = (int)wire_get_int(&r), holder = (int)wire_get_int(&r);
        (void)proto;
        if (cls == 3 && sub == 0 && holder == 0 && hid < 0) hid = num;   /* (not a boot device) */
      }
      if (i < 32) { devs[i].id = id; devs[i].iface = hid; strcpy(devs[i].name, text); }
    }
    if (n > 32) n = 32;
    k = r.error;
    mynos_freeMsg(&m);
    if (k) return 1;
    for (i = 0, k = newest; i < n; i++) {
      if (devs[i].id > newest && devs[i].iface >= 0) look(devs[i].id, devs[i].name, devs[i].iface);
      if (devs[i].id > k) k = devs[i].id;
    }
    newest = k;
    pthread_mutex_lock(&lock);
    ends_if_none();                                /* (none to look at) */
    pthread_mutex_unlock(&lock);
    begin(&w, "usb/1", 1);                         /* changed */
    wire_put_int(&w, changes);
    if (call_unit(usb, &w, NULL, 0, NULL) < 0) return 1;
  }
}
