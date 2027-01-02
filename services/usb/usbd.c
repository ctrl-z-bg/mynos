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
 * usbd: the USB (btq.8.2, btq.8.3), its common part (doc/decisions/usb.md,
 * choice 8): the devices, hubs, keyboards and mice, the service usb/1.
 * The controllers are reached through struct usb_hc (usbhc.h) only: an
 * xHCI on PCI (xhci.c: QEMU's qemu-xhci on virt and the PC, a Raspberry
 * Pi 4's or 400's VL805, a PC's) or a Pi 3's or Zero 2 W's DWC2 (dwc2.c).
 *
 * Each root port with something connected: the device addressed, its
 * descriptors read (control transfers on endpoint 0), and, for a keyboard
 * or a mouse that speaks the boot protocol (HID, subclass 1), its
 * configuration set, the boot protocol chosen, its interrupt endpoint
 * opened and read. A USB 2 hub (btq.8.5: a Pi 4's and 400's USB 2 devices
 * all sit behind the VL805's own hub, the 400's keyboard too) is
 * configured, its ports powered and reset, and each device on them
 * attached the same way, reached by its route string; a low- or
 * full-speed one behind a high-speed hub through that hub's transaction
 * translator. A USB 3 hub is two: a USB 2 one, and a USB 3 one on the
 * root port's other half, for the devices that run at USB 3's speeds.
 *
 * A keyboard's reports (8 bytes: modifiers, six keys held) become a PC
 * keyboard's scan codes (set 1) for consoled's "keys" service: what was
 * pressed, what was let go, and a held key repeated (500 ms, then 30 a
 * second: a USB keyboard does not repeat by itself). A mouse's (buttons,
 * motion, the wheel) go to displayd's "pointer" service.
 *
 * Every other device is left to a driver of its own kind, a process that
 * asks for it through the service usb/1 (doc/decisions/usb.md): a second
 * thread answers it, under one lock.
 *
 * The main thread looks at the controllers' events every 5 ms. A device
 * plugged in later is found on a hub's port and on a root port
 * (mynos-e35k.2). An interrupt endpoint halted by a failed transfer is
 * reset and read again.
 */

#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_usb.h>
#include "usbhc.h"

struct usb_hc * xhci_find(void);
struct usb_hc * dwc2_find(void);
int ehci_find(struct usb_hc ** out, int max);   /* (USB 2's: an old PC's, ehci.c) */
int ohci_find(struct usb_hc ** out, int max);   /* (USB 1.1's: EHCI's companions on AMD's, ohci.c) */
int uhci_find(struct usb_hc ** out, int max);   /* (the same on Intel's and VIA's, uhci.c) */

/* ---- the controllers ---- */

#define MAXHC 12                         /* (an ICH9: two EHCIs, six UHCIs; and an xHCI on a card) */
static struct usb_hc * hcs[MAXHC];
static int nhcs;

/* a wait of usec microseconds, every controller's transfers served
   meanwhile: a stream must not run dry while a device is being attached */
void usb_nap(long usec)
{
  int i;
  for (; usec > 0; usec -= 1000) {
    for (i = 0; i < nhcs; i++) hcs[i]->events(hcs[i]);
    mynos_sleep(1000);
  }
}
#define nap usb_nap

/* ---- devices ---- */

#define MAXDEV 16
static struct dev devs[MAXDEV];
static int ndevs;
static int next_id = 1;
static int changes = 1;               /* moves on when a device comes or goes */

struct dev * usb_root_device(struct usb_hc * hc, int port)
{
  int i;
  for (i = 0; i < ndevs; i++)
    if (!devs[i].gone && devs[i].hc == hc && !devs[i].hub && devs[i].port == port)
      return &devs[i];
  return NULL;
}

/* ---- control transfers ---- */

static unsigned char ctl_buf[PAGE];   /* the data stage's */

/* a request on endpoint 0: setup (type, request, value, index, length),
   the data stage, if length, IN into ctl_buf or OUT from it; the bytes
   that went, or -1 */
static int control(struct dev * d, int type, int req, int value, int index, int length)
{
  if (!d->hc || !d->x) return -1;
  return d->hc->control(d, type, req, value, index, length, ctl_buf);
}

/* ---- the keyboard's reports ---- */

/* HID usages (page 7) 0x04-0x65 as set 1 scan codes (0x100: E0 first) */
static const unsigned short hid_set1[0x66] = {
  0, 0, 0, 0,
  0x1E, 0x30, 0x2E, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26,   /* a-l */
  0x32, 0x31, 0x18, 0x19, 0x10, 0x13, 0x1F, 0x14, 0x16, 0x2F, 0x11, 0x2D,   /* m-x */
  0x15, 0x2C,                                                             /* y z */
  0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B,             /* 1-0 */
  0x1C, 0x01, 0x0E, 0x0F, 0x39,                       /* Enter Esc BS Tab Space */
  0x0C, 0x0D, 0x1A, 0x1B, 0x2B, 0x2B, 0x27, 0x28, 0x29, 0x33, 0x34, 0x35, /* - = [ ] \ # ; ' ` , . / */
  0x3A,                                                                   /* Caps Lock */
  0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x41, 0x42, 0x43, 0x44, 0x57, 0x58, /* F1-F12 */
  0x137, 0x46, 0x145,                                 /* PrtSc ScrLk Pause */
  0x152, 0x147, 0x149, 0x153, 0x14F, 0x151,           /* Ins Home PgUp Del End PgDn */
  0x14D, 0x14B, 0x150, 0x148,                         /* Right Left Down Up */
  0x45, 0x135, 0x37, 0x4A, 0x4E, 0x11C,               /* NumLk KP/ KP* KP- KP+ KPEnter */
  0x4F, 0x50, 0x51, 0x4B, 0x4C, 0x4D, 0x47, 0x48, 0x49, 0x52, 0x53,       /* KP1-9 0 . */
  0x56, 0x15D                                         /* the 102nd key (< >), Menu */
};
/* the modifiers' bits: LCtrl LShift LAlt LGUI RCtrl RShift RAlt RGUI */
static const unsigned short mod_set1[8] = {
  0x1D, 0x2A, 0x38, 0x15B, 0x11D, 0x36, 0x138, 0x15C
};

static unsigned char keys_out[64];
static int keys_n;

static void key_code(unsigned short code, int released)
{
  if (keys_n > (int)sizeof keys_out - 2) return;
  if (code & 0x100) keys_out[keys_n++] = 0xE0;
  keys_out[keys_n++] = (unsigned char)((code & 0x7F) | (released ? 0x80 : 0));
}

static int keys_port = -1;

/* the keys gathered, to consoled's "keys" service (keys/1: request 0) */
static void keys_flush(void)
{
  wire_writer w;
  int ch;
  mynos_msg_t * reply;
  if (keys_n == 0) return;
  if (keys_port < 0) keys_port = mynos_registryLookUp("keys");
  if (keys_port >= 0) {
    wire_writer_init(&w);
    wire_put_cstring(&w, "keys/1");
    wire_put_int(&w, 0);
    wire_put_string(&w, (const char *)keys_out, keys_n);
    ch = w.error ? -1 : mynos_connectToPort(keys_port);
    if (ch < 0) keys_port = -1;      /* consoled restarted: looked up again */
    else {
      if (mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &reply, 0, 1000) >= 0)
        mynos_freeMsg(&reply);
      mynos_freeChannel(ch);
    }
    wire_writer_free(&w);
  }
  keys_n = 0;
}

static unsigned short held_code;      /* the key repeated, 0: none */
static long held_next;                /* when, in ms */

static long now_ms(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000L + ts.tv_nsec / 1000000;
}

static int in_report(const unsigned char * r, int code)
{
  int i;
  for (i = 2; i < 8; i++) if (r[i] == code) return 1;
  return 0;
}

static void keyboard_report(struct dev * d, const unsigned char * r)
{
  int i;
  if (r[2] == 1) return;              /* too many keys held (rollover): nothing new */
  for (i = 0; i < 8; i++)             /* the modifiers */
    if ((r[0] ^ d->last[0]) & (1 << i)) key_code(mod_set1[i], !(r[0] & (1 << i)));
  for (i = 2; i < 8; i++)             /* let go */
    if (d->last[i] >= 4 && d->last[i] < 0x66 && !in_report(r, d->last[i])) {
      key_code(hid_set1[d->last[i]], 1);
      if (hid_set1[d->last[i]] == held_code) held_code = 0;
    }
  for (i = 2; i < 8; i++)             /* pressed */
    if (r[i] >= 4 && r[i] < 0x66 && hid_set1[r[i]] && !in_report(d->last, r[i])) {
      key_code(hid_set1[r[i]], 0);
      held_code = hid_set1[r[i]];
      held_next = now_ms() + 500;
    }
  memcpy(d->last, r, 8);
  keys_flush();
}

static void repeat_keys(void)
{
  long t;
  if (!held_code) return;
  t = now_ms();
  if (t < held_next) return;
  key_code(held_code, 0);
  held_next = t + 33;
  keys_flush();
}

/* ---- the mouse's reports: to displayd's "pointer" service (pointer/1,
   request 0: dx, dy, buttons, wheel) ---- */

static int pointer_port = -1;

/* size bits of a report from bit off, sign-extended (0 if past len bytes) */
static int bits(const unsigned char * r, int len, int off, int size)
{
  unsigned int v = 0;
  int i;
  if (size <= 0 || size > 32 || off + size > len * 8) return 0;
  for (i = 0; i < size; i++)
    if (r[(off + i) / 8] & (1 << ((off + i) % 8))) v |= 1u << i;
  if (size < 32 && (v & (1u << (size - 1)))) v |= ~0u << size;
  return (int)v;
}

/* a mouse's report descriptor (HID 1.11, 6.2.2): where its buttons, X, Y
   and wheel are, in the report that has X; 0, or -1 */
static int mouse_layout(struct dev * d, const unsigned char * p, int len)
{
  int page = 0, size = 0, count = 0, id = 0, off = 0, i, n, umin = 0, umax = -1, nu = 0;
  int usages[16];
  unsigned int v;
  d->m_ok = 0;
  while (len > 0) {
    int b = p[0], sz = (b & 3) == 3 ? 4 : b & 3, type = (b >> 2) & 3, tag = b >> 4;
    if (b == 0xFE) {                  /* a long item: skipped */
      n = len > 1 ? p[1] + 3 : len;
      p += n; len -= n;
      continue;
    }
    if (1 + sz > len) break;
    for (v = 0, i = 0; i < sz; i++) v |= (unsigned int)p[1 + i] << (8 * i);
    if (type == 1) {                  /* global */
      if (tag == 0) page = (int)v;
      else if (tag == 7) size = (int)v;
      else if (tag == 9) count = (int)v;
      else if (tag == 8) {           /* a report id: its own offsets, after its byte */
        if (d->m_ok) break;          /* (X found in the one before: done) */
        id = (int)v;
        off = 8;
        d->m_nbtn = d->m_ys = d->m_ws = 0;   /* (the report before had no X) */
      }
    } else if (type == 2) {           /* local */
      if (tag == 0 && nu < 16) usages[nu++] = (int)(sz == 4 ? v & 0xFFFF : v);
      else if (tag == 1) umin = (int)v;
      else if (tag == 2) umax = (int)v;
    } else if (type == 0) {           /* main */
      if (tag == 8) {                 /* an input */
        for (i = 0; i < count; i++) {
          int u = i < nu ? usages[i] : nu ? usages[nu - 1] : umin + i;
          int at = off + i * size;
          if (v & 1) continue;        /* a constant: padding */
          if (page == 9 && u >= 1 && (umax < 0 || u <= umax)) {
            if (d->m_nbtn == 0) d->m_btn = at;
            if (d->m_nbtn < 3) d->m_nbtn++;
          } else if (page == 1 && u == 0x30) {
            d->m_x = at; d->m_xs = size; d->m_ok = 1; d->m_id = id;
            d->m_abs = !(v & 4);      /* (not relative) */
          }
          else if (page == 1 && u == 0x31) { d->m_y = at; d->m_ys = size; }
          else if (page == 1 && u == 0x38) { d->m_w = at; d->m_ws = size; }
        }
        off += count * size;
      }
      nu = 0; umin = 0; umax = -1;    /* (the locals end with a main item) */
    }
    p += 1 + sz;
    len -= 1 + sz;
  }
  return d->m_ok && d->m_ys ? 0 : -1;
}

static void mouse_report(struct dev * d, const unsigned char * r, int len)
{
  wire_writer w;
  int ch, dx, dy, b, wh;
  mynos_msg_t * reply;
  if (d->m_ok) {
    if (d->m_id && (len < 1 || r[0] != d->m_id)) return;   /* another report */
    dx = bits(r, len, d->m_x, d->m_xs);
    dy = bits(r, len, d->m_y, d->m_ys);
    wh = bits(r, len, d->m_w, d->m_ws);
    b = d->m_nbtn ? bits(r, len, d->m_btn, d->m_nbtn) & ((1 << d->m_nbtn) - 1) : 0;
  } else {
    if (len < 3) return;
    dx = (signed char)r[1];
    dy = (signed char)r[2];
    b = r[0] & 7;
    wh = len > 3 ? (signed char)r[3] : 0;
  }
  if (pointer_port < 0) pointer_port = mynos_registryLookUp("pointer");
  if (pointer_port < 0) return;       /* no display server (yet) */
  wire_writer_init(&w);
  wire_put_cstring(&w, "pointer/1");
  wire_put_int(&w, 0);
  wire_put_int(&w, dx);
  wire_put_int(&w, dy);
  wire_put_int(&w, b);
  wire_put_int(&w, wh);
  ch = w.error ? -1 : mynos_connectToPort(pointer_port);
  if (ch < 0) pointer_port = -1;
  else {
    if (mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, &reply, 0, 1000) >= 0)
      mynos_freeMsg(&reply);
    mynos_freeChannel(ch);
  }
  wire_writer_free(&w);
}

/* ---- interrupt endpoints ---- */

static void queue_report(struct dev * d)
{
  if (d->hc->intr(d, d->ep_addr, d->intr_len) == 0) d->pending = 1;
}

/* a keyboard's pointer's (ep2) */
static void queue_report2(struct dev * d)
{
  d->hc->intr(d, d->ep2_addr, d->intr2_len);
}

/* ---- isochronous streams (doc/decisions/usb.md, choice 4) ----

   An IN endpoint's packets, kept queued ahead by its controller, each
   copied into the class driver's ring as it comes. An OUT endpoint's (a
   speaker's) come from the ring, each whole after its 4-byte length, as
   a framed IN stream's; the controller takes them a few at a time. */

/* (all controllers': a speaker and its feedback on two of them, as lane
   c's script devices on xHCI and EHCI, already made four; each controller
   keeps its own limit) */
#define MAXSTREAM 8

static struct stream streams[MAXSTREAM];

/* a packet's bytes into the class driver's ring (from NULL: silence) */
static void stream_put(struct stream * st, const unsigned char * p, unsigned int n)
{
  unsigned int written = st->h->written, held, at, run;
  held = written - __atomic_load_n(&st->h->read, __ATOMIC_ACQUIRE);
  if (held > st->size || n > st->size - held) { st->h->dropped += n; return; }
  at = written & (st->size - 1);
  run = st->size - at < n ? st->size - at : n;
  if (p) {
    memcpy(st->data + at, p, run);
    memcpy(st->data, p + run, n - run);
  } else {
    memset(st->data + at, 0, run);
    memset(st->data, 0, n - run);
  }
  __atomic_store_n(&st->h->written, written + n, __ATOMIC_RELEASE);
}

/* a packet kept whole (a framed stream's): its header (its length, and
   MYNOS_USB_PACKET_LOST for one lost), then its bytes; both or nothing */
static void stream_packet(struct stream * st, const unsigned char * p, unsigned int n, unsigned int flags)
{
  unsigned int written = st->h->written, held, hdr = n | flags, i;
  unsigned char b[4];
  held = written - __atomic_load_n(&st->h->read, __ATOMIC_ACQUIRE);
  if (held > st->size || 4 + n > st->size - held) { st->h->dropped += 4 + n; return; }
  for (i = 0; i < 4; i++) b[i] = (unsigned char)(hdr >> (8 * i));
  for (i = 0; i < 4; i++) st->data[(written + i) & (st->size - 1)] = b[i];
  written += 4;
  if (n) {
    unsigned int at = written & (st->size - 1), run = st->size - at < n ? st->size - at : n;
    memcpy(st->data + at, p, run);
    memcpy(st->data, p + run, n - run);
  }
  __atomic_store_n(&st->h->written, written + n, __ATOMIC_RELEASE);
}

void usb_iso_packet(struct stream * st, const unsigned char * p, int len)
{
  if (st->fb_of) {                                 /* a feedback value: into its OUT stream's header */
    struct stream * o = st->fb_of;
    if (o->shm && len >= 3 && len <= 4) {
      unsigned int v = p[0] | p[1] << 8 | (unsigned int)p[2] << 16 | (len == 4 ? (unsigned int)p[3] << 24 : 0);
      __atomic_store_n(&o->h->feedback, v, __ATOMIC_RELEASE);
      __atomic_store_n(&o->h->feedback_info, ((o->h->feedback_info >> 8) + 1) << 8 | (unsigned int)len,
                       __ATOMIC_RELEASE);
    }
    return;
  }
  if (!st->shm) return;
  st->h->packets++;
  if (st->framed) { if (len >= 0 && len <= st->max) stream_packet(st, p, (unsigned int)len, 0); }
  else if (len > 0 && len <= st->max) stream_put(st, p, (unsigned int)len);
}

/* a packet lost: replaced with silence, so that time does not slip; in
   a framed stream, marked (a video's frame then has a hole) */
void usb_iso_lost(struct stream * st)
{
  if (st->fb_of || !st->shm) return;
  st->h->lost++;
  if (st->framed) stream_packet(st, NULL, 0, MYNOS_USB_PACKET_LOST);
  else stream_put(st, NULL, (unsigned int)st->nominal);
}

/* an OUT stream's next packet (its length; -1: none in the ring). One
   longer than the endpoint takes is passed over */
int usb_out_ahead_ms(struct stream * st, int dflt)
{
  unsigned int v = st->h ? __atomic_load_n(&st->h->ahead_ms, __ATOMIC_ACQUIRE) : 0;
  if (!v || v > (unsigned int)dflt) return dflt;
  return v < 2 ? 2 : (int)v;
}

int usb_iso_next(struct stream * st, unsigned char * buf)
{
  unsigned int read, held, n, i, at, run;
  if (!st->shm) return -1;
  for (;;) {
    read = st->h->read;
    held = __atomic_load_n(&st->h->written, __ATOMIC_ACQUIRE) - read;
    if (held < 4 || held > st->size) return -1;
    for (n = 0, i = 0; i < 4; i++) n |= (unsigned int)st->data[(read + i) & (st->size - 1)] << (8 * i);
    n &= 0xFFFF;
    if (4 + n > held) return -1;                   /* (not whole yet) */
    read += 4;
    if ((int)n <= st->max) {
      at = read & (st->size - 1);
      run = st->size - at < n ? st->size - at : n;
      memcpy(buf, st->data + at, run);
      memcpy(buf + run, st->data, n - run);
      __atomic_store_n(&st->h->read, read + n, __ATOMIC_RELEASE);
      return (int)n;
    }
    st->h->dropped += n;
    __atomic_store_n(&st->h->read, read + n, __ATOMIC_RELEASE);
  }
}

void usb_iso_sent(struct stream * st, int ok)
{
  if (!st->shm) return;
  if (ok) st->h->packets++; else st->h->lost++;
}

/* ---- interrupt IN reports for a class driver (usb/1's reports: a game
   controller's): one transfer always queued, each report put in a ring
   shared with the driver, as a stream's: its length (a byte), its bytes ---- */

#define MAXREPORTS 4

struct reports {
  int used, addr, iface, mps, halted;
  struct dev * d;
  mynos_msg_t * shm;
  struct mynos_usb_ring_header * h;
  unsigned char * data;
  unsigned int size;
};
static struct reports reports[MAXREPORTS];

static void reports_queue(struct reports * rp)
{
  rp->d->hc->intr(rp->d, rp->addr, rp->mps);
}

static void reports_event(struct reports * rp, int status, const unsigned char * r, int len)
{
  unsigned int written, held;
  int i;
  if (!rp->shm) return;
  if (status != USB_DONE) { rp->halted = status; rp->h->lost++; return; }   /* (main recovers it) */
  written = rp->h->written;
  held = written - __atomic_load_n(&rp->h->read, __ATOMIC_ACQUIRE);
  if (len > 0 && len < 256 && held <= rp->size && (unsigned int)len + 1 <= rp->size - held) {
    rp->data[written & (rp->size - 1)] = (unsigned char)len;
    for (i = 0; i < len; i++) rp->data[(written + 1 + i) & (rp->size - 1)] = r[i];
    rp->h->packets++;
    __atomic_store_n(&rp->h->written, written + 1 + (unsigned int)len, __ATOMIC_RELEASE);
  } else if (len > 0) rp->h->dropped += (unsigned int)len;
  reports_queue(rp);
}

/* an interrupt IN transfer's end: a class driver's reports, or the
   device's own endpoint (a keyboard's, a mouse's, a hub's) */
void usb_intr_done(struct dev * d, int addr, int status, const unsigned char * r, int len)
{
  int i;
  for (i = 0; i < MAXREPORTS; i++)
    if (reports[i].used && reports[i].d == d && reports[i].addr == addr) {
      reports_event(&reports[i], status, r, len);
      return;
    }
  if (!d->gone && d->ep2_addr && addr == d->ep2_addr) {      /* a keyboard's pointer */
    if (status != USB_DONE) {
      d->halted2 = status;
      d->fails++;
      if (d->errors++ < 5 || d->errors % 100 == 0)
        mynos_log("usbd: port %s: a transfer failed (%d), %d so far\n", d->loc, status, d->errors);
      return;
    }
    d->fails = 0;
    if (len > d->intr2_len) len = d->intr2_len;
    if (len > 0) memcpy(d->report2, r, len);
    mouse_report(d, d->report2, len);
    queue_report2(d);
    return;
  }
  if (d->gone || !d->kind || d->ep_addr != addr) return;
  d->pending = 0;
  if (status != USB_DONE) {           /* recovered, then read again, by main */
    d->halted = status;
    d->fails++;
    if (d->errors++ < 5 || d->errors % 100 == 0)
      mynos_log("usbd: port %s: a transfer failed (%d), %d so far\n", d->loc, status, d->errors);
    return;
  }
  d->fails = 0;
  if (len > d->intr_len) len = d->intr_len;
  if (len > 0) memcpy(d->report, r, len);
  if (d->kind == 1) keyboard_report(d, d->report);
  else if (d->kind == 2) mouse_report(d, d->report, len);
  else { d->hub_change = 1; return; }   /* a hub's: its ports looked at by main */
  queue_report(d);
}

/* ---- a device, on a root port or a hub's ---- */

const char * usb_speed_name(int s)
{
  return s == 1 ? "full" : s == 2 ? "low" : s == 3 ? "high" : USB_SUPER(s) ? "super" : "?";
}
#define speed_name usb_speed_name

static void hub_scan(struct dev * h);

/* the device's string [index] (US English, else its first language's is
   not asked for) in UTF-8; "" if it has none */
static void read_string(struct dev * d, int index, char * out, int size)
{
  int n, i, o = 0;
  out[0] = 0;
  if (!index) return;
  n = control(d, 0x80, 6, 0x300 | index, 0x409, 255);
  if (n > ctl_buf[0]) n = ctl_buf[0];
  for (i = 2; i + 1 < n && o + 4 < size; i += 2) {
    unsigned int c = ctl_buf[i] | ctl_buf[i + 1] << 8;
    if (c < 0x20 || (c >= 0x7F && c < 0xA0) || (c >= 0xD800 && c < 0xE000)) c = '?';
    if (c < 0x80) out[o++] = (char)c;
    else if (c < 0x800) { out[o++] = (char)(0xC0 | c >> 6); out[o++] = (char)(0x80 | (c & 63)); }
    else {
      out[o++] = (char)(0xE0 | c >> 12);
      out[o++] = (char)(0x80 | (c >> 6 & 63));
      out[o++] = (char)(0x80 | (c & 63));
    }
  }
  out[o] = 0;
}

/* a keyboard's pointer on another of its HID interfaces (a wireless
   keyboard's receiver: the keys on one, the trackpad's or the mouse's
   reports on another, with report ids): the first whose report
   descriptor has a relative X and Y, its interrupt IN endpoint read as a
   mouse's (mouse_report, its layout in d->m_*) */
static void keyboard_pointer(struct dev * d)
{
  unsigned char * p = d->cfg, * ep = NULL;
  int n, cur = -1, rd = 0, found = -1, len;
  for (n = 0; n + 2 <= d->cfg_len && p[0] >= 2; n += p[0], p += p[0]) {
    if (p[1] == 4) {                  /* an interface: a HID one, not the keys' */
      cur = p[2] != d->own_iface && p[3] == 0 && p[5] == 3 ? p[2] : -1;
      rd = 0;
      ep = NULL;
    } else if (cur >= 0 && p[1] == 0x21 && p[0] >= 9 && p[6] == 0x22)
      rd = p[7] | p[8] << 8;          /* (its report descriptor's length) */
    else if (cur >= 0 && !ep && p[1] == 5 && p[0] >= 7 && (p[2] & 0x80) && (p[3] & 3) == 3) {
      ep = p;
      if (rd > 0 && rd <= PAGE && control(d, 0x81, 6, 0x2200, cur, rd) == rd &&
          mouse_layout(d, ctl_buf, rd) == 0 && !d->m_abs) {
        found = cur;
        break;
      }
      cur = -1;
    }
  }
  if (found < 0) { d->m_ok = 0; return; }
  control(d, 0x21, 0x0B, 1, found, 0);    /* SET_PROTOCOL: report (a boot one's; others refuse) */
  control(d, 0x21, 0x0A, 0, found, 0);    /* SET_IDLE: only changes */
  len = ep[4] | (ep[5] & 7) << 8;
  d->report2 = calloc(1, len > 8 ? len : 8);
  if (!d->report2 || len < 1 || len > PAGE || d->hc->open(d, ep, 0, 0) < 0) {
    mynos_log("usbd: port %s: its pointer's endpoint not opened\n", d->loc);
    return;
  }
  d->ep2_addr = ep[2];
  d->intr2_len = len;
  d->own_iface2 = found;
  mynos_log("usbd: port %s: and a pointer (interface %d)%s\n", d->loc, found,
            d->m_ws ? ", with a wheel" : "");
  queue_report2(d);
}

/* a device at root port [port] of [hc], [route] below it, of [speed]:
   [hub] the hub it is on (NULL: a root port), [hub_port] its port there */
void usb_attach(struct usb_hc * hc, int port, unsigned int route, int speed,
                struct dev * hub, int hub_port)
{
  struct dev * d;
  int n, i, cfg_len, config, iface = -1, proto = 0, ep_len = 0, kind = 0, rd_len = 0;
  unsigned char * p, * ep = NULL;
  int idx;
  for (idx = 0; idx < ndevs && !devs[idx].gone; idx++) ;   /* an unplugged one's entry */
  if (idx == MAXDEV) return;
  d = &devs[idx];
  free(d->cfg);
  free(d->report);
  free(d->report2);
  memset(d, 0, sizeof *d);
  d->own_iface = d->own_iface2 = -1;
  d->gone = 1;                        /* (until addressed) */
  d->hc = hc;
  d->hub = hub;
  d->hub_port = hub_port;
  d->port = port;
  d->route = route;
  d->speed = speed;
  if (hub) {
    d->depth = hub->depth + 1;
    snprintf(d->loc, sizeof d->loc, "%.20s.%u", hub->loc, hub_port & 15u);
    if ((speed == 1 || speed == 2) && hub->speed == 3) {
      d->tt_hub = hub;                /* the high-speed hub's TT */
      d->tt_port = hub_port;
    } else {
      d->tt_hub = hub->tt_hub;        /* (or the one above it, if any) */
      d->tt_port = hub->tt_port;
    }
  } else if (hc->number > 1)
    snprintf(d->loc, sizeof d->loc, "%d-%d", hc->number, port);
  else
    snprintf(d->loc, sizeof d->loc, "%d", port);
  if (hc->address(d) < 0) {
    if (d->x) hc->forget(d);
    return;
  }
  d->gone = 0;
  if (idx == ndevs) ndevs++;
  /* the device descriptor's first 8 bytes: its endpoint 0's size */
  if (control(d, 0x80, 6, 0x100, 0, 8) < 0) {
    mynos_log("usbd: port %s: no descriptor\n", d->loc);
    d->gone = 1;
    hc->forget(d);
    return;
  }
  if (speed == 1 && ctl_buf[7] >= 8) hc->ep0_size(d, ctl_buf[7]);   /* a full-speed device's */
  if (control(d, 0x80, 6, 0x100, 0, 18) < 18) { d->gone = 1; hc->forget(d); return; }
  mynos_log("usbd: port %s: %s speed, %04x:%04x, class %d\n", d->loc, speed_name(speed),
            ctl_buf[8] | ctl_buf[9] << 8, ctl_buf[10] | ctl_buf[11] << 8, ctl_buf[4]);
  d->vendor = ctl_buf[8] | ctl_buf[9] << 8;
  d->product = ctl_buf[10] | ctl_buf[11] << 8;
  d->class = ctl_buf[4];
  d->nconfigs = ctl_buf[17];
  memset(d->alt, 0, sizeof d->alt);
  read_string(d, ctl_buf[15], d->name, sizeof d->name);
  /* the configuration: its interfaces, the first HID boot one's (or a
     hub's) interrupt IN endpoint */
  if (control(d, 0x80, 6, 0x200, 0, 9) < 9) return;
  cfg_len = ctl_buf[2] | ctl_buf[3] << 8;
  if (cfg_len > PAGE) cfg_len = PAGE;
  if (control(d, 0x80, 6, 0x200, 0, cfg_len) < cfg_len) return;
  config = d->config = ctl_buf[5];
  d->cfg = malloc(cfg_len);
  if (!d->cfg) return;
  memcpy(d->cfg, ctl_buf, cfg_len);
  d->cfg_len = cfg_len;
  d->id = next_id++;                  /* from now on usb/1 tells of it */
  changes++;
  for (p = ctl_buf, n = 0; n + 2 <= cfg_len && p[0] >= 2; n += p[0], p += p[0]) {
    if (p[1] == 4 && iface < 0 && p[3] == 0 &&
        ((p[5] == 3 && p[6] == 1 && (p[7] == 1 || p[7] == 2)) || p[5] == 9)) {
      iface = p[2];
      proto = p[7];
      kind = p[5] == 9 ? 9 : proto;
    } else if (p[1] == 4 && iface >= 0 && !ep)
      break;                          /* the next interface: none found in it */
    else if (p[1] == 0x21 && iface >= 0 && !ep && p[0] >= 9 && p[6] == 0x22)
      rd_len = p[7] | p[8] << 8;      /* (HID: its report descriptor's length) */
    else if (p[1] == 5 && iface >= 0 && !ep && p[0] >= 7 && (p[2] & 0x80) && (p[3] & 3) == 3) {
      ep = d->cfg + (p - ctl_buf);    /* (the copy's: ctl_buf is used again) */
      ep_len = p[4] | (p[5] & 7) << 8;
    }
  }
  if (iface < 0 || !ep) return;       /* not a keyboard, a mouse or a hub */
  d->own_iface = iface;
  if (control(d, 0x00, 9, config, 0, 0) < 0) return;            /* SET_CONFIGURATION */
  d->configured = 1;
  if (kind == 9) {
    /* the hub's descriptor: its ports, its TT's think time (its slot's
       context says it is a hub when its endpoint is configured) */
    int super = USB_SUPER(speed), size = super ? 12 : 7;
    if (control(d, 0xA0, 6, super ? 0x2A00 : 0x2900, 0, size) < size) return;
    d->hub_ports = ctl_buf[2] > 15 ? 15 : ctl_buf[2];
    d->ttt = speed == 3 ? (ctl_buf[3] >> 5) & 3 : 0;
    d->power_ms = ctl_buf[5] * 2;
    /* a USB 3 hub is told how deep it is: which part of a packet's route
       is its own (SET_HUB_DEPTH: USB 3.2, 10.16.2.9) */
    if (super && control(d, 0x20, 12, d->depth, 0, 0) < 0) {
      mynos_log("usbd: port %s: a USB 3 hub, its depth refused\n", d->loc);
      return;
    }
  } else {
    /* a mouse: its report descriptor understood, the report protocol
       (the wheel); else, and a keyboard, the boot protocol */
    if (proto == 2 && rd_len > 0 && rd_len <= PAGE &&
        control(d, 0x81, 6, 0x2200, iface, rd_len) == rd_len &&
        mouse_layout(d, ctl_buf, rd_len) == 0)
      control(d, 0x21, 0x0B, 1, iface, 0);                      /* SET_PROTOCOL: report */
    else
      control(d, 0x21, 0x0B, 0, iface, 0);                      /* SET_PROTOCOL: boot */
    control(d, 0x21, 0x0A, 0, iface, 0);                        /* SET_IDLE: only changes */
  }
  /* its interrupt endpoint: opened, then read */
  d->kind = kind;
  d->ep_addr = ep[2];
  d->intr_len = ep_len;               /* (a boot report: its first 8 bytes) */
  d->report = calloc(1, ep_len > 8 ? ep_len : 8);
  if (!d->report || ep_len < 1 || ep_len > PAGE || hc->open(d, ep, 0, 0) < 0) {
    mynos_log("usbd: port %s: its endpoint not opened\n", d->loc);
    d->kind = 0;
    return;
  }
  if (kind == 9) {
    mynos_log("usbd: port %s: a %shub, %d ports\n", d->loc, USB_SUPER(speed) ? "USB 3 " : "", d->hub_ports);
    hub_scan(d);
    queue_report(d);                  /* its ports' changes, from now on */
    return;
  }
  mynos_log("usbd: port %s: a %s%s\n", d->loc, proto == 1 ? "keyboard" : "mouse",
            proto == 2 ? (d->m_ok ? (d->m_ws ? ", with a wheel" : ", no wheel") : ", boot protocol") : "");
  for (i = 0; i < 8; i++) d->last[i] = 0;
  queue_report(d);
  if (kind == 1) keyboard_pointer(d);
}

/* ---- a hub's port whose power went off (an over-current: a device
   that draws too much, or shorts as it is plugged in; USB 2.0, 11.12.5):
   powered again by the host once the over-current is over, its device
   attached afresh; while it lasts, tried again later and later, then left
   off (mynos-cp8r: a mixer on a Pi 400 cut its internal hub's ports, the
   keyboard with them, until a restart) ---- */
#define MAXREPOWER 16
static struct { struct dev * h; int n; long due; int tries; } repower[MAXREPOWER];

/* 1: now waiting; 0: it was already */
static int repower_later(struct dev * h, int n, long after_ms)
{
  int i, free_ = -1;
  for (i = 0; i < MAXREPOWER; i++) {
    if (repower[i].h == h && repower[i].n == n) return 0;    /* (already waiting) */
    if (!repower[i].h && free_ < 0) free_ = i;
  }
  if (free_ < 0) return 0;
  repower[free_].h = h; repower[free_].n = n; repower[free_].tries = 0;
  repower[free_].due = now_ms() + after_ms;
  return 1;
}


/* the devices on a hub's port let go (its power gone: they are no more) */
static void port_detach(struct dev * h, int n)
{
  int i;
  for (i = 0; i < ndevs; i++)
    if (!devs[i].gone && devs[i].hub == h && devs[i].hub_port == n) usb_detach(&devs[i]);
}

/* a hub's port's status (wPortStatus) and changes (wPortChange << 16),
   or -1. A USB 3 hub's (USB 3.2, 10.16.2.6) put as a USB 2 one's, its
   power in the same bit; P_DEAD: its link inactive or in compliance,
   which only a warm reset ends */
#define P_POWER  0x100
#define P_DEAD   0x8000
static int hub_port_status(struct dev * h, int n)
{
  int st, link;
  if (control(h, 0xA3, 0, 0, n, 4) < 4) return -1;
  st = ctl_buf[0] | ctl_buf[1] << 8;
  if (USB_SUPER(h->speed)) {
    link = (st >> 5) & 15;
    st = (st & 0x1B) | ((st & 0x200) ? P_POWER : 0) | (link == 6 || link == 10 ? P_DEAD : 0);
  }
  return st | ctl_buf[2] << 16 | (ctl_buf[3] & 0x7F) << 24;
}

#define HUB_SET_FEATURE(H, F, N)   control(H, 0x23, 3, F, N, 0)
#define HUB_CLEAR_FEATURE(H, F, N) control(H, 0x23, 1, F, N, 0)
#define F_PORT_RESET     4
#define F_PORT_POWER     8
#define F_C_CONNECTION   16
#define F_C_RESET        20
#define F_WARM_RESET     28           /* (a USB 3 hub's: BH_PORT_RESET) */

/* a port's changes [st] acknowledged, each by its feature: USB 2's in
   order (connection, enable, suspend, over-current, reset); USB 3's
   connection, over-current, reset, warm reset, link state, configuration
   error */
static void hub_ack(struct dev * h, int n, int st)
{
  static const unsigned char usb2[8] = { 16, 17, 18, 19, 20 }, usb3[8] = { 16, 0, 0, 19, 20, 29, 25, 26 };
  const unsigned char * f = USB_SUPER(h->speed) ? usb3 : usb2;
  int i;
  for (i = 0; i < 8; i++)
    if (f[i] && (st & (1 << (16 + i)))) HUB_CLEAR_FEATURE(h, f[i], n);
}

/* a USB 3 hub's port reset (warm: its link trained from the start): its
   status, its changes acknowledged; or -1 */
static int hub_reset3(struct dev * h, int n, int warm)
{
  int ms, st = -1, done = warm ? 1 << 21 : 1 << 20;
  HUB_SET_FEATURE(h, warm ? F_WARM_RESET : F_PORT_RESET, n);
  for (ms = 0; ms < 500; ms += 10) {
    nap(10000);
    st = hub_port_status(h, n);
    if (st >= 0 && (st & done) && !(st & 0x10)) break;
  }
  if (st >= 0) hub_ack(h, n, st);
  return st;
}

/* a USB 3 hub's port with a device, or a link that is dead: reset, warm
   if the link is dead or the reset did not bring it back; attached (at 5
   Gb/s as far as the controller is told, whatever the link's rate) */
static void hub_port_attach3(struct dev * h, int n)
{
  int st = hub_port_status(h, n), warm = st >= 0 && (st & P_DEAD) != 0;
  if (st < 0) return;
  hub_ack(h, n, st);
  if (warm) mynos_log("usbd: port %s.%d: its USB 3 link inactive: a warm reset\n", h->loc, n);
  st = hub_reset3(h, n, warm);
  if (!warm && (st < 0 || !(st & 2) || (st & P_DEAD))) st = hub_reset3(h, n, 1);
  if (st < 0 || !(st & 1)) return;    /* (nothing there, or not yet: its connection will be told) */
  if (!(st & 2) || (st & P_DEAD)) {
    mynos_log("usbd: port %s.%d: not enabled (%08x)\n", h->loc, n, st);
    return;
  }
  nap(20000);
  usb_attach(h->hc, h->port, h->route | (unsigned int)n << (4 * h->depth), 4, h, n);
}

/* a hub's port with a device: reset, the device attached */
static void hub_port_attach(struct dev * h, int n)
{
  int ms, st, speed;
  if (USB_SUPER(h->speed)) { hub_port_attach3(h, n); return; }
  HUB_CLEAR_FEATURE(h, F_C_CONNECTION, n);
  HUB_SET_FEATURE(h, F_PORT_RESET, n);
  for (ms = 0, st = -1; ms < 500; ms += 10) {
    nap(10000);
    st = hub_port_status(h, n);
    if (st >= 0 && (st & (0x10 << 16))) break;     /* C_PORT_RESET */
  }
  if (st < 0 || !(st & 2)) {
    mynos_log("usbd: port %s.%d: not enabled (%08x)\n", h->loc, n, st);
    return;
  }
  HUB_CLEAR_FEATURE(h, F_C_RESET, n);
  speed = (st & 0x200) ? 2 : (st & 0x400) ? 3 : 1;   /* low, high, full */
  nap(20000);                 /* the device's recovery after the reset */
  usb_attach(h->hc, h->port, h->route | (unsigned int)n << (4 * h->depth), speed, h, n);
}

/* a hub's ports (USB 2.0, chapter 11.24; USB 3.2, 10.16): powered, those
   with a device reset, each device attached */
static void hub_scan(struct dev * h)
{
  int n, st;
  if (h->depth >= 5) return;          /* the route string's five tiers */
  for (n = 1; n <= h->hub_ports; n++) HUB_SET_FEATURE(h, F_PORT_POWER, n);
  /* power good, then the connections seen (at least 100 ms) */
  nap((h->power_ms < 100 ? 100 : h->power_ms) * 1000);
  for (n = 1; n <= h->hub_ports; n++) {
    st = hub_port_status(h, n);
    if (st < 0 || !(st & (1 | (USB_SUPER(h->speed) ? P_DEAD : 0)))) continue;   /* nothing connected */
    hub_port_attach(h, n);
  }
}

/* the ports waiting to be powered again, those due: the over-current
   over, powered, a device there attached; still on, tried again later
   (2, 4, 8, 16 s), then left off, said so */
static void repower_due(void)
{
  int i, st;
  long now = now_ms();
  for (i = 0; i < MAXREPOWER; i++) {
    struct dev * h = repower[i].h;
    int n = repower[i].n;
    if (!h || now < repower[i].due) continue;
    if (h->gone) { repower[i].h = NULL; continue; }
    st = hub_port_status(h, n);
    if (st >= 0 && !(st & 8)) {
      if (!(st & 0x100)) HUB_SET_FEATURE(h, F_PORT_POWER, n);
      nap((h->power_ms < 100 ? 100 : h->power_ms) * 1000);
      st = hub_port_status(h, n);
      mynos_log("usbd: port %s.%d: powered again (status %04x)\n", h->loc, n, st < 0 ? 0 : st & 0xFFFF);
      repower[i].h = NULL;
      if (st >= 0 && (st & 1)) {
        port_detach(h, n);
        nap(100000);          /* (the connection settled) */
        hub_port_attach(h, n);
      }
      continue;
    }
    /* (the over-current still on, or the hub not answering): tried
       again, later and later; then every 30 s, quietly (the device
       unplugged: the port back) */
    if (++repower[i].tries == 5)
      mynos_log("usbd: port %s.%d: over-current again and again: the port off, tried every 30 s (its device "
                "draws too much: give it its own power, or a powered hub)\n", h->loc, n);
    if (st >= 0 && !(st & 0x100)) HUB_SET_FEATURE(h, F_PORT_POWER, n);     /* (it may hold now) */
    repower[i].due = now + (repower[i].tries >= 5 ? 30000L : 1000L << repower[i].tries);
  }
}

/* a class driver's reports ended: told, its endpoint closed (unless the
   device is gone, its endpoints with it) */
static void reports_end(struct reports * rp, int gone)
{
  if (!rp->used) return;
  if (rp->shm) {
    __atomic_store_n(&rp->h->ended, 1, __ATOMIC_RELEASE);
    mynos_freeMsg(&rp->shm);
    rp->shm = NULL;
  }
  rp->used = 0;
  if (!gone) rp->d->hc->close(rp->d, rp->addr);
}

/* a report endpoint halted by a failed transfer: reset, read again */
static void reports_recover(struct reports * rp)
{
  struct dev * d = rp->d;
  int cc = rp->halted;
  rp->halted = 0;
  d->hc->recover(d, rp->addr, cc);
  if (cc == USB_STALLED) control(d, 0x02, 1, 0, rp->addr, 0);   /* CLEAR_FEATURE(ENDPOINT_HALT) */
  reports_queue(rp);
}

/* a stream's end: its class driver told, its endpoint closed (unless the
   device is gone, its endpoints with it) */
static void stream_end(struct stream * st, int gone)
{
  if (!st->used) return;
  if (st->fb) { struct stream * f = st->fb; st->fb = NULL; f->fb_of = NULL; stream_end(f, gone); }
  if (st->fb_of) { st->fb_of->fb = NULL; st->fb_of = NULL; }
  if (st->shm) {
    __atomic_store_n(&st->h->ended, 1, __ATOMIC_RELEASE);
    mynos_freeMsg(&st->shm);
    st->shm = NULL;
  }
  st->used = 0;
  st->d->hc->iso_close(st, gone);
}

/* interface [n]'s streams ended, the device told (setting 0: it sends
   nothing) */
static void iface_quiet(struct dev * d, int n)
{
  int i, any = 0;
  for (i = 0; i < MAXSTREAM; i++)
    if (streams[i].used && streams[i].d == d && streams[i].iface == n) { any = 1; stream_end(&streams[i], 0); }
  if (any) control(d, 0x01, 11, 0, n, 0);          /* SET_INTERFACE */
  for (i = 0; i < MAXREPORTS; i++)
    if (reports[i].used && reports[i].d == d && reports[i].iface == n) reports_end(&reports[i], 0);
}

/* a device unplugged (or come again: its old self): its state on the
   controller freed, its entry free; a hub's devices with it */
void usb_detach(struct dev * d)
{
  int i;
  if (d->gone) return;
  d->gone = 1;
  for (i = 0; i < ndevs; i++)
    if (devs[i].hub == d) usb_detach(&devs[i]);
  for (i = 0; i < MAXSTREAM; i++)
    if (streams[i].used && streams[i].d == d) stream_end(&streams[i], 1);
  for (i = 0; i < MAXREPORTS; i++)
    if (reports[i].used && reports[i].d == d) reports_end(&reports[i], 1);
  d->hc->forget(d);
  if (d->kind == 1) {                 /* (no key left held) */
    held_code = 0;
    memset(d->last, 0, sizeof d->last);
  }
  if (d->id) changes++;
  mynos_log("usbd: port %s: gone\n", d->loc);
}
#define detach usb_detach

/* an interrupt endpoint whose transfer failed: if the controller halted
   it (a stall, a transaction error), reset (keeping the data toggle,
   but for a stall, which the device's halt cleared resets too), the
   device's halt cleared after a stall; then read again */
static void recover(struct dev * d)
{
  int cc = d->halted;
  d->halted = 0;
  if (d->fails > 20) {                /* not there any more: until its port changes */
    if (d->fails == 21) {
      /* (on a hub: its port asked first. Unpowered: powered again later,
         the device attached afresh; nothing there: gone) */
      int st = d->hub ? hub_port_status(d->hub, d->hub_port) : -1;
      struct dev * h = d->hub;
      int n = d->hub_port;
      if (st >= 0 && !(st & 0x100)) {
        mynos_log("usbd: port %s: no answer, its port unpowered: powered again in a second\n", d->loc);
        port_detach(h, n);
        repower_later(h, n, 1000);
        return;
      }
      if (st >= 0 && !(st & 1)) {
        mynos_log("usbd: port %s: no answer, nothing on its port: gone\n", d->loc);
        port_detach(h, n);
        return;
      }
      mynos_log("usbd: port %s: no answer, left alone\n", d->loc);
    }
    return;
  }
  d->hc->recover(d, d->ep_addr, cc);
  if (cc == USB_STALLED) control(d, 0x02, 1, 0, d->ep_addr, 0);   /* CLEAR_FEATURE(ENDPOINT_HALT) */
  queue_report(d);
}

/* a keyboard's pointer's endpoint, as recover does the device's own */
static void recover2(struct dev * d)
{
  int cc = d->halted2;
  d->halted2 = 0;
  if (d->fails > 20) return;          /* (recover says so) */
  d->hc->recover(d, d->ep2_addr, cc);
  if (cc == USB_STALLED) control(d, 0x02, 1, 0, d->ep2_addr, 0);   /* CLEAR_FEATURE(ENDPOINT_HALT) */
  queue_report2(d);
}

/* a hub's ports changed (its status change endpoint's bitmap): each
   port's status logged, its changes acknowledged */
static void hub_changes(struct dev * h)
{
  unsigned int bits = h->report[0] | (h->intr_len > 1 ? h->report[1] << 8 : 0);
  int n, st;
  h->hub_change = 0;
  /* the hub itself (bit 0): its over-current (a hub that switches its
     ports' power together): every port let go, powered again later */
  if ((bits & 1) && control(h, 0xA0, 0, 0, 0, 4) == 4) {
    int hs = ctl_buf[0] | ctl_buf[1] << 8, hc = ctl_buf[2] | ctl_buf[3] << 8;
    mynos_log("usbd: port %s: the hub changed (status %04x, changes %04x)\n", h->loc, hs, hc);
    if (hc & 1) control(h, 0x20, 1, 0, 0, 0);      /* CLEAR_FEATURE C_HUB_LOCAL_POWER */
    if (hc & 2) {
      control(h, 0x20, 1, 1, 0, 0);                /* CLEAR_FEATURE C_HUB_OVER_CURRENT */
      mynos_log("usbd: port %s: over-current on the hub: its ports powered again in a second\n", h->loc);
      for (n = 1; n <= h->hub_ports; n++) { port_detach(h, n); repower_later(h, n, 1000); }
    }
  }
  for (n = 1; n <= h->hub_ports; n++) {
    if (!(bits & (1u << n))) continue;
    st = hub_port_status(h, n);
    if (st < 0) continue;
    mynos_log("usbd: port %s.%d: changed (status %04x, changes %04x)\n", h->loc, n,
              st & 0xFFFF, (st >> 16) & 0xFFFF);
    hub_ack(h, n, st);
    /* an over-current: its power off, its device gone with it; powered
       again once it is over (repower_due) */
    if ((st & (1 << 19)) && !(st & 0x100)) {
      port_detach(h, n);
      if (repower_later(h, n, 1000))
        mynos_log("usbd: port %s.%d: over-current%s: its device let go, the port powered again in a second\n",
                  h->loc, n, (st & 8) ? " (still on)" : "");
      continue;
    }
    /* a connection changed (unplugged, plugged, or a device that reset
       itself): the old one gone, the new one attached */
    if (st & (1 << 16)) {
      int i;
      for (i = 0; i < ndevs; i++)
        if (!devs[i].gone && devs[i].hub == h && devs[i].hub_port == n) detach(&devs[i]);
      if (st & 1) {
        nap(100000);          /* (the connection settled) */
        hub_port_attach(h, n);
      }
    } else if (USB_SUPER(h->speed) && (st & P_DEAD)) {
      port_detach(h, n);              /* (the link lost: trained again) */
      hub_port_attach(h, n);
    } else if (!USB_SUPER(h->speed) && (st & (1 << 17)) && (st & 1) && !(st & 2)) {
      /* the hub disabled a port still connected (an error on it: noise
         while a plug settles; the owner's pad, a hub plugged in again):
         its device reset and attached again, as Linux does */
      int i;
      mynos_log("usbd: port %s.%d: disabled by its hub: reset\n", h->loc, n);
      for (i = 0; i < ndevs; i++)
        if (!devs[i].gone && devs[i].hub == h && devs[i].hub_port == n) detach(&devs[i]);
      nap(100000);
      hub_port_attach(h, n);
    }
  }
  queue_report(h);
}

/* ---- the service usb/1 (doc/decisions/usb.md) ---- */

#define SERVICE  "usb"
#define PROTOCOL "usb/1"

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

#define MAXWAIT 8
static struct { int ch, pid; } waiting[MAXWAIT];   /* changed's callers (ch < 0: none) */

static const wire_request_doc requests[] = {
  { 1, "devices", "U",
    "(changes:I,devices:L(id:I,place:S,vendor:I,product:I,class:I,speed:S,name:S,"
    "interfaces:L(number:I,class:I,subclass:I,protocol:I,holder:I)))",
    "The devices connected, and the counter that changed takes. An interface's holder: the "
    "process that claimed it, 0 nobody, -1 usbd itself." },
  { 1, "changed", "changes:I", "I",
    "Waits until a device comes or goes, if none has since that counter: the counter now." },
  { 1, "configuration", "id:I", "S", "A device's configuration descriptors, as it gave them." },
  { 0, "claim", "(id:I,interface:I)", "U",
    "An interface for the caller, one of init's services, until it ends or releases it." },
  { 0, "release", "(id:I,interface:I)", "U", "A claimed interface given back." },
  { 0, "control", "(id:I,interface:I,type:I,request:I,value:I,index:I,data:S,length:I)", "S",
    "A request on endpoint 0, to a claimed interface or its endpoints: data sent, or up to "
    "length bytes read." },
  { 0, "setting", "(id:I,interface:I,setting:I)", "U",
    "A claimed interface's alternate setting; its isochronous endpoint made ready (OUT before "
    "IN). 0 ends its stream." },
  { 0, "stream", "(id:I,interface:I,packet:I,size:I)", "U",
    "The packets of the interface's endpoint, from now on, into a ring shared with the caller "
    "(mynos_usb.h): the same connection then carries it, a 64-byte header and size bytes, a "
    "power of 2. packet: the bytes a packet usually has, put as silence for one lost; -1: "
    "each packet kept whole, after a 4-byte header, its length (and 1 << 31 for one lost). "
    "An OUT endpoint's (-1 only): the caller puts each packet so, one is sent each interval, "
    "an empty one when the ring has none." },
  { 0, "bulk", "(id:I,interface:I,endpoint:I,data:S,length:I,timeout:I)", "S",
    "A transfer on a bulk, or interrupt OUT, endpoint of a claimed interface: data sent (OUT), or up to length "
    "bytes read (IN), at most 64 KB, within timeout ms (up to 60000). A stall is an error "
    "\"stalled\", the endpoint cleared on both sides." },
  { 0, "clear", "(id:I,interface:I,endpoint:I)", "U",
    "A bulk, or interrupt OUT, endpoint of a claimed interface made new, on the controller and on the device "
    "(CLEAR_FEATURE ENDPOINT_HALT): after a class reset." },
  { 0, "reports", "(id:I,interface:I,size:I)", "U",
    "A claimed interface's interrupt IN endpoint (its setting 0's) read from now on, each "
    "report into a ring shared with the caller (mynos_usb.h): the same connection then carries "
    "it, a 64-byte header and size bytes, a power of 2; a report its length (a byte), then its "
    "bytes. A game controller's." },
  { 1, "configuration at", "(id:I,index:I)", "S",
    "A device's configuration number index (0 to its count less 1), its descriptors, as it "
    "gave them: to choose another than the first." },
  { 0, "configure", "(id:I,value:I)", "U",
    "The device's configuration whose value this is, from now on (its interfaces anew), if "
    "none of its interfaces is held." },
  { 1, "string", "(id:I,index:I)", "S", "A device's string descriptor (its MAC address: CDC Ethernet's)." },
  { 0, "off", "U", "U",
    "The controllers stopped, their ports given back to the firmware: init's, at the machine's "
    "power-off, after the disks wrote what they had." },
  { 0, "borrow", "id:I", "I",
    "A whole device for the caller, any program (an emulator's guest), if a person says yes: "
    "usbd asks, through approvals/1, and answers then. To everybody else the device goes, as if "
    "unplugged, and comes back once the caller ends or releases any interface of it. The "
    "caller's: its number from now on; all its interfaces are held, and requests to the device "
    "itself are let through (not its address)." },
};

static void reply(int ch, wire_writer * w)
{
  if (!w->error) mynos_send(ch, w->buf, w->len, 0);
  wire_writer_free(w);
  mynos_freeChannel(ch);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  reply(ch, &w);
}

static void reply_int(int ch, int v)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  reply(ch, &w);
}

static void reply_unit(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  reply(ch, &w);
}

static int alive(int pid)
{
  int i = mynos_processInfo(pid);
  return i >= 0 && (i & MYNOS_PROC_ALIVE);
}

/* interface [n]'s first descriptor (its alternate setting 0), or NULL */
static unsigned char * interface(struct dev * d, int n)
{
  int i;
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i])
    if (d->cfg[i + 1] == 4 && d->cfg[i] >= 9 && d->cfg[i + 3] == 0 && d->cfg[i + 2] == n)
      return d->cfg + i;
  return NULL;
}

/* whether endpoint [addr] is interface [n]'s, in any of its settings */
static int has_endpoint(struct dev * d, int n, int addr)
{
  int i, in = -1;
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i]) {
    if (d->cfg[i + 1] == 4 && d->cfg[i] >= 9) in = d->cfg[i + 2];
    else if (d->cfg[i + 1] == 5 && d->cfg[i] >= 7 && in == n && d->cfg[i + 2] == addr) return 1;
  }
  return 0;
}

/* who holds interface [n]: a process that has ended holds nothing, and
   its stream ends */
static int holder(struct dev * d, int n)
{
  if (n == d->own_iface || n == d->own_iface2) return -1;
  if (d->lent) return d->lent;                     /* (its end: main's lent_ends) */
  if (d->holder[n] && !alive(d->holder[n])) {
    d->holder[n] = 0;
    iface_quiet(d, n);
  }
  return d->holder[n];
}

/* interface [n]'s setting [alt] chosen, its isochronous endpoint, if
   any, configured: NULL, or what went wrong. An OUT one (a speaker's)
   before an IN one: beside an OUT endpoint, an IN one is its feedback
   (the device's clock: an asynchronous one's), opened with it */
static struct stream * open_stream(struct dev * d, int n, unsigned char * e, const char ** why)
{
  struct stream * st;
  int i;
  for (i = 0; i < MAXSTREAM && streams[i].used; i++) ;
  if (i == MAXSTREAM) { *why = "too many streams"; return NULL; }
  st = &streams[i];
  st->max = (e[4] | (e[5] & 7) << 8) * (d->speed == 3 ? 1 + (e[5] >> 3 & 3) : 1);
  if (st->max < 1 || st->max > ISO_MAX) { *why = "packets too large"; return NULL; }
  st->d = d;
  st->iface = n;
  st->addr = e[2];
  st->out = !(e[2] & 0x80);
  st->interval = (e[6] < 1 ? 0 : e[6] > 8 ? 7 : e[6] - 1) + (d->speed == 1 ? 3 : 0);
  st->shm = NULL;
  st->fb = st->fb_of = NULL;
  if (d->hc->iso_open(st, e, why) < 0) return NULL;
  st->used = 1;
  return st;
}

static const char * set_interface(struct dev * d, int n, int alt)
{
  unsigned char * e = NULL, * eo = NULL;
  int i, in = 0, found = 0;
  struct stream * st = NULL, * fb;
  const char * why = NULL;
  iface_quiet(d, n);
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i]) {
    unsigned char * p = d->cfg + i;
    if (p[1] == 4 && p[0] >= 9) { in = p[2] == n && p[3] == alt; found |= in; }
    else if (p[1] == 5 && p[0] >= 7 && in && !e && (p[3] & 3) == 1 && (p[2] & 0x80)) e = p;
    else if (p[1] == 5 && p[0] >= 7 && in && !eo && (p[3] & 3) == 1 && !(p[2] & 0x80)) eo = p;
  }
  if (!found) return "no such setting";
  if (eo || e) {
    st = open_stream(d, n, eo ? eo : e, &why);
    if (!st) return why;
  }
  /* an OUT endpoint's feedback: the IN one its descriptor names (USB Audio
     1's bSynchAddress), or one that says it is a feedback endpoint */
  if (eo && e && ((eo[0] >= 9 && eo[8] == e[2]) || ((e[3] >> 4) & 3) == 1)) {
    fb = open_stream(d, n, e, &why);
    if (!fb) { iface_quiet(d, n); return why; }
    fb->fb_of = st;
    st->fb = fb;
  }
  if (control(d, 0x01, 11, alt, n, 0) < 0) {       /* SET_INTERFACE */
    iface_quiet(d, n);
    return "the device refused the setting";
  }
  /* its bulk endpoints: the setting's, configured at their first use
     (a CDC Ethernet's data interface has them in setting 1 only) */
  d->alt[n] = alt;
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i]) {
    unsigned char * p = d->cfg + i;
    if (p[1] == 4 && p[0] >= 9) in = p[2] == n && p[3] == alt;
    else if (p[1] == 5 && p[0] >= 7 && in && usb_waited(p))
      d->hc->close(d, p[2]);
  }
  return NULL;
}


/* ---- bulk transfers (usb/1's bulk and clear: a storage device's), and
   interrupt OUT ones (usb_waited) ----

   One at a time, the lock held, through the controller's own DMA
   memory. */

static unsigned char bulk_buf[BULK_MAX];

/* the bulk (or interrupt OUT) endpoint [addr] of interface [n] (its setting now: 0, or the
   one setting chose), its descriptor and its companion's max burst
   (SuperSpeed) */
static unsigned char * bulk_endpoint(struct dev * d, int n, int addr, int * burst)
{
  int i, in = 0;
  unsigned char * e = NULL;
  *burst = 0;
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i]) {
    unsigned char * p = d->cfg + i;
    if (p[1] == 4 && p[0] >= 9) { if (e) break; in = p[2] == n && p[3] == d->alt[n]; }
    else if (p[1] == 5 && p[0] >= 7 && in && !e && p[2] == addr && usb_waited(p)) e = p;
    else if (p[1] == 0x30 && p[0] >= 6 && e) { *burst = p[2] & 15; break; }
    else if (p[1] == 5 && e) break;
  }
  return e;
}

/* [len] bytes to (from bulk_buf) or from (into it) the endpoint, within
   [limit] ms: the bytes that went, or -1 (*why says what) */
static int bulk_transfer(struct dev * d, int n, int addr, int len, int limit, const char ** why)
{
  int burst;
  unsigned char * e = bulk_endpoint(d, n, addr, &burst);
  if (!e) { *why = "no such bulk or interrupt OUT endpoint in that interface"; return -1; }
  return d->hc->bulk(d, addr, e, burst, bulk_buf, len, limit, why);
}

/* ---- a device lent to a program (choice 10) ---- */

/* the device as if unplugged and plugged in again: whatever read it
   ended, its configuration set anew, another number; held whole by [pid],
   or free (0): 0, or -1 if it refused its configuration */
static int replug(struct dev * d, int pid)
{
  int i, ret = 0;
  d->lent = 0;
  for (i = 0; i < 32; i++) iface_quiet(d, i);
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i])
    if (d->cfg[i + 1] == 5 && d->cfg[i] >= 7 && usb_waited(d->cfg + i)) d->hc->close(d, d->cfg[i + 2]);
  if (d->configured) control(d, 0x00, 9, 0, 0, 0);               /* SET_CONFIGURATION: none */
  d->configured = 0;
  memset(d->alt, 0, sizeof d->alt);
  memset(d->holder, 0, sizeof d->holder);
  if (pid) {
    if (control(d, 0x00, 9, d->config, 0, 0) < 0) { pid = 0; ret = -1; }
    else d->configured = 1;
  }
  d->lent = pid;
  d->id = next_id++;
  changes++;
  return ret;
}

/* a program's name, for a person to read */
static void process_name(int pid, char * out, int size)
{
  mynos_process_t * ps = malloc(1000 * sizeof *ps);
  int i, n = ps ? mynos_processes(ps, 1000) : 0;
  snprintf(out, size, "process %d", pid);
  for (i = 0; i < n; i++)
    if (ps[i].pid == pid) snprintf(out, size, "%.16s (process %d)", ps[i].name, pid);
  free(ps);
}

/* a request to approvalsd, answered within a few seconds: the reader past
   its ok, *m to be freed; 0, or -1 */
static int approvals(wire_writer * w, wire_reader * r, mynos_msg_t ** m)
{
  int port = mynos_registryLookUp("approvals"), ch = port < 0 || w->error ? -1 : mynos_connectToPort(port), ret = -1;
  *m = NULL;
  if (ch >= 0) {
    if (mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, m, 0, 5000) >= 0) {
      wire_reader_init(r, (*m)->start, (*m)->size);
      if (wire_get_int(r) == 0) ret = 0;
    }
    mynos_freeChannel(ch);
  }
  wire_writer_free(w);
  if (ret < 0 && *m) mynos_freeMsg(m);
  return ret;
}

/* a person asked, for as long as [pid] waits (two minutes at most): 1 yes,
   0 no or no answer, -1 nobody to ask */
static int ask_person(int pid, const char * who, const char * action)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  int id, turns, yes = 0, answered = 0;
  wire_writer_init(&w);
  wire_put_cstring(&w, "approvals/1");
  wire_put_int(&w, 4);                             /* post */
  wire_put_cstring(&w, "usbd");
  wire_put_cstring(&w, who);
  wire_put_cstring(&w, action);
  if (approvals(&w, &r, &m) < 0) return -1;
  id = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  for (turns = 0; turns < 120 && !answered && alive(pid); turns++) {
    wire_writer_init(&w);
    wire_put_cstring(&w, "approvals/1");
    wire_put_int(&w, 5);                           /* result */
    wire_put_int(&w, id);
    wire_put_float(&w, 1.0);
    if (approvals(&w, &r, &m) < 0) return 0;
    if (wire_get_bool(&r)) {
      int a = (int)wire_get_int(&r);               /* yes, no, all */
      answered = 1;
      yes = !r.error && (a == 0 || a == 2);
    }
    mynos_freeMsg(&m);
  }
  if (!answered) {
    wire_writer_init(&w);
    wire_put_cstring(&w, "approvals/1");
    wire_put_int(&w, 6);                           /* withdraw */
    wire_put_int(&w, id);
    if (approvals(&w, &r, &m) == 0) mynos_freeMsg(&m);
  }
  return yes;
}

struct borrow { int ch, pid, id; char who[48], action[256]; };

static struct dev * device(int id);
static void reply_error(int ch, const char * m);
static void reply_int(int ch, int v);

/* the question, away from the other requests; then the device lent */
static void * borrow_thread(void * arg)
{
  struct borrow * b = arg;
  int yes = ask_person(b->pid, b->who, b->action);
  struct dev * d;
  pthread_mutex_lock(&lock);
  d = device(b->id);
  if (d) d->asked = 0;
  if (yes < 0) reply_error(b->ch, "nobody to ask: approvalsd does not answer");
  else if (!yes) reply_error(b->ch, "not allowed (approve, or the Approvals window, answers)");
  else if (!d || d->lent) reply_error(b->ch, "the device went meanwhile");
  else if (!alive(b->pid)) mynos_freeChannel(b->ch);
  else if (replug(d, b->pid) < 0) reply_error(b->ch, "the device refused its configuration");
  else {
    mynos_log("usbd: port %s: lent to %s\n", d->loc, b->who);
    reply_int(b->ch, d->id);
  }
  pthread_mutex_unlock(&lock);
  free(b);
  return NULL;
}

/* the devices whose borrower has ended: everybody's again */
static void lent_ends(void)
{
  int i;
  for (i = 0; i < ndevs; i++)
    if (!devs[i].gone && devs[i].lent && !alive(devs[i].lent)) {
      mynos_log("usbd: port %s: given back\n", devs[i].loc);
      replug(&devs[i], 0);
    }
}

static struct dev * device(int id)
{
  int i;
  for (i = 0; i < ndevs; i++) if (!devs[i].gone && id > 0 && devs[i].id == id) return &devs[i];
  return NULL;
}

static void reply_devices(int ch)
{
  wire_writer w;
  int i, n, k;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, changes);
  for (i = n = 0; i < ndevs; i++) n += !devs[i].gone && devs[i].id;
  wire_put_int(&w, n);
  for (i = 0; i < ndevs; i++) {
    struct dev * d = &devs[i];
    if (d->gone || !d->id) continue;
    wire_put_int(&w, d->id);
    wire_put_cstring(&w, d->loc);
    wire_put_int(&w, d->vendor);
    wire_put_int(&w, d->product);
    wire_put_int(&w, d->class);
    wire_put_cstring(&w, speed_name(d->speed));
    wire_put_cstring(&w, d->name);
    for (k = n = 0; k < 32; k++) n += interface(d, k) != NULL;
    wire_put_int(&w, n);
    for (k = 0; k < 32; k++) {
      unsigned char * f = interface(d, k);
      if (!f) continue;
      wire_put_int(&w, k);
      wire_put_int(&w, f[5]);
      wire_put_int(&w, f[6]);
      wire_put_int(&w, f[7]);
      wire_put_int(&w, holder(d, k));
    }
  }
  reply(ch, &w);
}

/* changed's callers answered, if there is something to tell */
static void tell_changes(void)
{
  static int told = 1;
  int i;
  if (told == changes) return;
  told = changes;
  for (i = 0; i < MAXWAIT; i++)
    if (waiting[i].ch >= 0) { reply_int(waiting[i].ch, changes); waiting[i].ch = -1; }
}

#define END() if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return; }

static void handle(int ch, int caller, const void * msg, unsigned int len)
{
  wire_reader r;
  struct dev * d;
  int kind, id, n, i;
  wire_reader_init(&r, msg, len);
  if (wire_check_protocol(&r, WIRE_DESCRIBE) == 0) {
    wire_writer w;
    wire_writer_init(&w);
    wire_reply_description(&w, PROTOCOL, "The USB devices, for the drivers of each kind of them.",
                           requests, sizeof requests / sizeof requests[0]);
    reply(ch, &w);
    return;
  }
  wire_reader_init(&r, msg, len);
  if (wire_check_protocol(&r, PROTOCOL) != 0) { reply_error(ch, "expected " PROTOCOL); return; }
  kind = (int)wire_get_int(&r);
  if (kind == 0) { END(); reply_devices(ch); return; }
  if (kind == 1) {                                 /* changed */
    int seen = (int)wire_get_int(&r);
    END();
    if (seen != changes) { reply_int(ch, changes); return; }
    for (i = 0; i < MAXWAIT; i++) {
      if (waiting[i].ch >= 0 && !alive(waiting[i].pid)) {
        mynos_freeChannel(waiting[i].ch);
        waiting[i].ch = -1;
      }
      if (waiting[i].ch < 0) { waiting[i].ch = ch; waiting[i].pid = caller; return; }
    }
    reply_error(ch, "too many programs wait already");
    return;
  }
  if (kind == 14) {                                /* off: init's, the power-off */
    wire_writer w;
    END();
    if (caller != 1) { reply_error(ch, "only init turns the controllers off"); return; }
    for (i = 0; i < nhcs; i++)
      if (hcs[i]->halt) hcs[i]->halt(hcs[i]);
    wire_writer_init(&w);
    wire_reply_ok(&w);
    reply(ch, &w);
    return;
  }
  if (kind < 0 || kind > 15) { reply_error(ch, "unknown request"); return; }
  id = (int)wire_get_int(&r);
  d = device(id);
  if (kind == 15) {                                /* borrow */
    struct borrow * b;
    pthread_t t;
    char held[128] = "";
    int drive = 0;
    END();
    if (!d) { reply_error(ch, "no such device"); return; }
    if (d->own_iface >= 0 || d->own_iface2 >= 0 || d->class == 9) {
      reply_error(ch, "a hub, or a keyboard or mouse that MyNOS uses");
      return;
    }
    if (d->lent) { reply_error(ch, "lent already"); return; }
    if (d->asked) { reply_error(ch, "somebody is being asked about it already"); return; }
    for (i = 0; i < 32; i++) {
      unsigned char * f = interface(d, i);
      if (f && f[5] == 8) drive = 1;
      if (f && !held[0] && holder(d, i) > 0) {
        char name[40];
        process_name(holder(d, i), name, sizeof name);
        snprintf(held, sizeof held, ", which %s uses now%s", name,
                 drive ? ": its folder goes, as if unplugged (say no if MyNOS started from it)" : "");
      }
    }
    b = calloc(1, sizeof *b);
    if (!b) { reply_error(ch, "out of memory"); return; }
    b->ch = ch; b->pid = caller; b->id = id;
    process_name(caller, b->who, sizeof b->who);
    snprintf(b->action, sizeof b->action, "take the USB device %04x:%04x%s%s%s, port %s%s, until it ends",
             d->vendor, d->product, d->name[0] ? " \"" : "", d->name, d->name[0] ? "\"" : "", d->loc, held);
    if (pthread_create(&t, NULL, borrow_thread, b) != 0) { free(b); reply_error(ch, "no thread"); return; }
    pthread_detach(t);
    d->asked = 1;
    return;
  }
  if (kind == 11 || kind == 12 || kind == 13) {
    int arg = (int)wire_get_int(&r), len, k;
    wire_writer w;
    END();
    if (!d) { reply_error(ch, "no such device"); return; }
    if (kind == 13) {                              /* string */
      char text[128];
      if (arg < 1 || arg > 255) { reply_error(ch, "no such string"); return; }
      text[0] = 0;
      read_string(d, arg, text, sizeof text);
      if (!text[0]) { reply_error(ch, "no such string"); return; }
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_cstring(&w, text);
      reply(ch, &w);
      return;
    }
    if (kind == 11) {                              /* configuration number arg, its descriptors */
      if (arg < 0 || arg >= d->nconfigs) { reply_error(ch, "no such configuration"); return; }
      if (control(d, 0x80, 6, 0x200 | arg, 0, 9) < 9) { reply_error(ch, "the device did not answer"); return; }
      len = ctl_buf[2] | ctl_buf[3] << 8;
      if (len > PAGE) len = PAGE;
      if (control(d, 0x80, 6, 0x200 | arg, 0, len) < len) { reply_error(ch, "the device did not answer"); return; }
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_string(&w, ctl_buf, (unsigned int)len);
      reply(ch, &w);
      return;
    }
    /* configure: the configuration whose value is arg, the device's from
       now on (its interfaces anew), if no interface is held */
    for (k = 0; k < 32; k++)
      if (d->holder[k] || (d->lent && d->lent != caller)) { reply_error(ch, "an interface is held"); return; }
    if (d->lent) for (k = 0; k < 32; k++) iface_quiet(d, k);
    else if (!mynos_isSibling(caller)) { reply_error(ch, "only a service that init started may configure"); return; }
    for (k = 0; k < d->nconfigs; k++) {
      if (control(d, 0x80, 6, 0x200 | k, 0, 9) < 9) continue;
      if (ctl_buf[5] != arg) continue;
      len = ctl_buf[2] | ctl_buf[3] << 8;
      if (len > PAGE) len = PAGE;
      if (control(d, 0x80, 6, 0x200 | k, 0, len) < len) break;
      if (control(d, 0x00, 9, arg, 0, 0) < 0) break;               /* SET_CONFIGURATION */
      for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2; i += d->cfg[i])   /* (configured anew) */
        if (d->cfg[i + 1] == 5 && d->cfg[i] >= 7 && usb_waited(d->cfg + i)) d->hc->close(d, d->cfg[i + 2]);
      free(d->cfg);
      d->cfg = malloc(len);
      if (!d->cfg) { d->cfg_len = 0; break; }
      memcpy(d->cfg, ctl_buf, len);
      d->cfg_len = len;
      d->config = arg;
      d->configured = 1;
      memset(d->alt, 0, sizeof d->alt);
      changes++;
      mynos_log("usbd: port %s: configuration %d\n", d->loc, arg);
      reply_unit(ch);
      return;
    }
    reply_error(ch, "no such configuration, or the device refused it");
    return;
  }
  if (kind == 2) {                                 /* configuration */
    wire_writer w;
    END();
    if (!d) { reply_error(ch, "no such device"); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, d->cfg, d->cfg_len);
    reply(ch, &w);
    return;
  }
  n = (int)wire_get_int(&r);
  if (kind < 5) END();                             /* (the others: more to read) */
  if (!d) { reply_error(ch, "no such device"); return; }
  if (n < 0 || n > 31 || !interface(d, n)) { reply_error(ch, "no such interface"); return; }
  if (kind == 3) {                                 /* claim */
    int h = holder(d, n);
    if (h == -1) { reply_error(ch, "usbd uses it itself"); return; }
    if (!d->lent && !mynos_isSibling(caller)) { reply_error(ch, "only a service that init started may claim (a program borrows)"); return; }
    if (h && h != caller) { reply_error(ch, "another process holds it"); return; }
    if (d->lent) { reply_unit(ch); return; }       /* (its already) */
    if (!d->configured) {
      if (control(d, 0x00, 9, d->config, 0, 0) < 0) {           /* SET_CONFIGURATION */
        reply_error(ch, "the device refused its configuration");
        return;
      }
      d->configured = 1;
    }
    d->holder[n] = caller;
    reply_unit(ch);
    return;
  }
  if (holder(d, n) != caller) { reply_error(ch, "not your interface"); return; }
  if (kind == 4 && d->lent) {                      /* a borrowed device given back, whole */
    mynos_log("usbd: port %s: given back\n", d->loc);
    replug(d, 0);
    reply_unit(ch);
    return;
  }
  if (kind == 4) {                                 /* release */
    iface_quiet(d, n);
    d->holder[n] = 0;
    reply_unit(ch);
    return;
  }
  if (kind == 6) {                                 /* setting */
    int alt = (int)wire_get_int(&r);
    const char * wrong;
    END();
    wrong = set_interface(d, n, alt);
    if (wrong) reply_error(ch, wrong); else reply_unit(ch);
    return;
  }
  if (kind == 7) {                                 /* stream */
    int packet = (int)wire_get_int(&r), size = (int)wire_get_int(&r), got;
    mynos_msg_t * m = NULL;
    struct stream * st = NULL;
    END();
    if (size < PAGE || size > 1 << 22 || (size & (size - 1))) { reply_error(ch, "a ring of 4 KB to 4 MB, a power of 2"); return; }
    /* the ring: the next message (the lock let go meanwhile: all looked
       up again after) */
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    d = device(id);
    for (i = 0; d && i < MAXSTREAM; i++)
      if (streams[i].used && streams[i].d == d && streams[i].iface == n && !streams[i].fb_of) st = &streams[i];
    if (got < 0 || !m || m->size < MYNOS_USB_RING_HEADER + (unsigned int)size || !st || st->shm ||
        holder(d, n) != caller || packet < -1 || packet > st->max || (st->out && packet != -1)) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "no ring of that size, or no endpoint ready for it");
      return;
    }
    st->framed = packet < 0;
    st->nominal = packet < 0 ? 0 : packet;
    st->size = (unsigned int)size;
    st->data = (unsigned char *)m->start + MYNOS_USB_RING_HEADER;
    st->h = m->start;
    st->shm = m;
    d->hc->iso_start(st);
    if (st->fb) d->hc->iso_start(st->fb);           /* (its feedback read from now on) */
    reply_unit(ch);
    return;
  }
  if (kind == 8) {                                 /* bulk */
    int addr = (int)wire_get_int(&r), length, limit, got;
    unsigned int dlen;
    const char * data = wire_get_string(&r, &dlen), * why = "";
    wire_writer w;
    length = (int)wire_get_int(&r);
    limit = (int)wire_get_int(&r);
    END();
    if (addr & 0x80) dlen = 0; else length = (int)dlen;
    if (length < 0 || length > BULK_MAX) { reply_error(ch, "at most 64 KB"); return; }
    if (limit < 1 || limit > 60000) limit = 5000;
    if (dlen) memcpy(bulk_buf, data, dlen);
    got = bulk_transfer(d, n, addr, length, limit, &why);
    if (got < 0) { reply_error(ch, why); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, bulk_buf, (addr & 0x80) ? (unsigned int)got : 0);
    reply(ch, &w);
    return;
  }
  if (kind == 10) {                                /* reports */
    int size = (int)wire_get_int(&r), got, k, in = 0, mps = 0;
    mynos_msg_t * m = NULL;
    struct reports * rp = NULL;
    unsigned char * e = NULL;
    END();
    if (size < PAGE || size > 1 << 16 || (size & (size - 1))) { reply_error(ch, "a ring of 4 KB to 64 KB, a power of 2"); return; }
    for (k = 0; k + 2 <= d->cfg_len && d->cfg[k] >= 2 && k + d->cfg[k] <= d->cfg_len; k += d->cfg[k]) {
      unsigned char * q = d->cfg + k;
      if (q[1] == 4 && q[0] >= 9) { if (e) break; in = q[2] == n && q[3] == 0; }
      else if (q[1] == 5 && q[0] >= 7 && in && !e && (q[3] & 3) == 3 && (q[2] & 0x80)) e = q;
    }
    if (!e) { reply_error(ch, "no interrupt IN endpoint in that interface"); return; }
    for (k = 0; k < MAXREPORTS; k++)
      if (reports[k].used && reports[k].d == d && reports[k].iface == n) { reply_error(ch, "read already"); return; }
    for (k = 0; k < MAXREPORTS && reports[k].used; k++) ;
    if (k == MAXREPORTS) { reply_error(ch, "too many report endpoints"); return; }
    rp = &reports[k];
    mps = e[4] | (e[5] & 7) << 8;
    if (mps < 1 || mps > PAGE) { reply_error(ch, "reports too large"); return; }
    /* the ring: the next message (the lock let go meanwhile: all looked
       up again after) */
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    d = device(id);
    if (got < 0 || !m || m->size < MYNOS_USB_RING_HEADER + (unsigned int)size || !d || holder(d, n) != caller || rp->used) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "no ring of that size, or the device went");
      return;
    }
    if (d->hc->open(d, e, 0, 0) < 0) {
      mynos_freeMsg(&m);
      reply_error(ch, "the controller refused the endpoint");
      return;
    }
    rp->d = d; rp->iface = n; rp->addr = e[2]; rp->mps = mps; rp->halted = 0;
    rp->used = 1;
    rp->size = (unsigned int)size;
    rp->h = m->start;
    rp->data = (unsigned char *)m->start + MYNOS_USB_RING_HEADER;
    rp->shm = m;
    reports_queue(rp);
    reply_unit(ch);
    return;
  }
  if (kind == 9) {                                 /* clear */
    int addr = (int)wire_get_int(&r), burst;
    unsigned char * e;
    END();
    e = bulk_endpoint(d, n, addr, &burst);
    if (!e) { reply_error(ch, "no such bulk or interrupt OUT endpoint in that interface"); return; }
    if (d->hc->clear(d, e, burst) < 0) reply_error(ch, "the endpoint was not cleared");
    else reply_unit(ch);
    return;
  }
  {                                                /* control */
    int type = (int)wire_get_int(&r), req = (int)wire_get_int(&r), value = (int)wire_get_int(&r),
        index = (int)wire_get_int(&r), length, got, to;
    unsigned int dlen;
    const char * data = wire_get_string(&r, &dlen);
    wire_writer w;
    length = (int)wire_get_int(&r);
    END();
    /* to the interface itself, or an endpoint of its; never SET_INTERFACE
       (its endpoints are usbd's to configure) */
    to = type & 0x1F;
    if (d->lent && to <= 2 && !((type & 0x60) == 0 && (req == 5 || req == 9 || req == 11)))
      ;                                            /* (a borrower's: but SET_ADDRESS, and those configure and setting do) */
    else if (!((to == 1 && (index & 0xFF) == n) || (to == 2 && has_endpoint(d, n, index & 0xFF))) ||
        ((type & 0x60) == 0 && req == 11)) {
      reply_error(ch, "not a request to that interface");
      return;
    }
    if (type & 0x80) dlen = 0; else length = (int)dlen;
    if (length < 0 || length > PAGE) { reply_error(ch, "too long"); return; }
    if (dlen) memcpy(ctl_buf, data, dlen);
    got = control(d, type, req, value, index, length);
    if (got < 0) { reply_error(ch, "the device refused"); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, ctl_buf, (type & 0x80) ? (unsigned int)got : 0);
    reply(ch, &w);
  }
}

static void * serve(void * arg)
{
  int port = (int)(long)arg;
  for (;;) {
    mynos_msg_t * m;
    int caller, ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    caller = mynos_channelPeer(ch);
    pthread_mutex_lock(&lock);
    handle(ch, caller, m->start, m->size);
    pthread_mutex_unlock(&lock);
    mynos_freeMsg(&m);
  }
  return NULL;
}

int main(void)
{
  int n, port;
  unsigned int turns = 0;
  pthread_t t;
  struct usb_hc * h;
  while (nhcs < MAXHC && (h = xhci_find()) != NULL) hcs[nhcs++] = h;   /* (a Pi 5's: two) */
  if (!nhcs && (h = dwc2_find()) != NULL) hcs[nhcs++] = h;   /* (a Pi 3's, a Zero 2 W's) */
  nhcs += ehci_find(hcs + nhcs, MAXHC - nhcs);              /* (a PC's USB 2: the N510's) */
  nhcs += ohci_find(hcs + nhcs, MAXHC - nhcs);              /* (its USB 1.1 companions: the X501U's) */
  nhcs += uhci_find(hcs + nhcs, MAXHC - nhcs);              /* (and Intel's) */
  if (!nhcs) {
    mynos_log("usbd: no USB controller (xHCI, DWC2, EHCI, OHCI, UHCI)\n");
    return 0;                         /* by choice: init does not start it again */
  }
  for (n = 0; n < nhcs; n++) hcs[n]->number = n + 1;
  mynos_sleep(100000);                /* the ports' connections seen */
  /* the service first, its requests waiting (the lock) until the devices
     are found */
  for (n = 0; n < MAXWAIT; n++) waiting[n].ch = -1;
  pthread_mutex_lock(&lock);
  port = mynos_registryRegister(SERVICE);
  if (port < 0 || pthread_create(&t, NULL, serve, (void *)(long)port) != 0)
    mynos_log("usbd: no service %s (%d): keyboards and mice only\n", SERVICE, port);
  for (n = 0; n < nhcs; n++) hcs[n]->ports(hcs[n]);   /* (the first time: all of them) */
  pthread_mutex_unlock(&lock);
  for (;;) {
    pthread_mutex_lock(&lock);
    for (n = 0; n < nhcs; n++) {
      hcs[n]->events(hcs[n]);
      hcs[n]->ports(hcs[n]);                       /* the root ports that changed */
    }
    for (n = 0; n < ndevs; n++) {
      if (devs[n].gone) continue;
      if (devs[n].halted) recover(&devs[n]);
      if (devs[n].halted2) recover2(&devs[n]);
      if (devs[n].hub_change) hub_changes(&devs[n]);
    }
    repower_due();
    repeat_keys();
    tell_changes();
    if (++turns % 200 == 0) {         /* (every second: a stream's process ended?) */
      lent_ends();
      for (n = 0; n < MAXSTREAM; n++)
        if (streams[n].used) holder(streams[n].d, streams[n].iface);
      for (n = 0; n < MAXREPORTS; n++)
        if (reports[n].used) holder(reports[n].d, reports[n].iface);
    }
    for (n = 0; n < MAXREPORTS; n++)
      if (reports[n].used && reports[n].halted && !reports[n].d->gone) reports_recover(&reports[n]);
    pthread_mutex_unlock(&lock);
    mynos_sleep(5000);
  }
  return 0;
}
