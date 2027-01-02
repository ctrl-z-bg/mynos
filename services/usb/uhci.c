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
 * usbd's USB 1.1 controllers on Intel's chipsets and VIA's (UHCI, PCI class
 * 0C0300), through struct usb_hc (usbhc.h) as ohci.c (mynos-r9g1): alone on a
 * PC before USB 2, EHCI's companions after (an ICH9 has six): a full- or
 * low-speed device on a USB 2 port is handed to them (ehci.c's PORT_OWNER).
 * From the Universal Host Controller Interface's design guide 1.1.
 *
 * The controller knows little: I/O ports, a list of 1024 frames, and for
 * each packet a descriptor (TD) with its data toggle, which is the driver's.
 * Every frame goes through the same chain of queue heads (QH): one for each
 * interrupt endpoint (looked at every millisecond, as on OHCI), then the one
 * of the transfers waited for (control, bulk), of which usbd has one at a
 * time. That one's link leads to itself while a full-speed transfer runs:
 * a device that answered NAK is asked again in the same frame.
 *
 * A QH's element is the controller's while there is something in it: it
 * writes the TD first, the element after. So a queue is filled again only
 * once its element says it ended (ELEMENT_END), or has stopped at a TD that
 * failed or came short (SPD), which it does not write again. Isochronous
 * endpoints: not yet.
 */

#include <string.h>
#include <stdio.h>
#include <time.h>
#include "usbhc.h"

#if defined __i386__ || defined __x86_64__

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

static inline void outw(unsigned short port, unsigned short v) { __asm__ volatile ("outw %0, %1" : : "a"(v), "Nd"(port)); }
static inline void outl(unsigned short port, unsigned int v) { __asm__ volatile ("outl %0, %1" : : "a"(v), "Nd"(port)); }
static inline unsigned short inw(unsigned short port)
{ unsigned short v; __asm__ volatile ("inw %1, %0" : "=a"(v) : "Nd"(port)); return v; }

#define MAXU   8                       /* controllers */
#define NEP    64                      /* endpoints with a toggle to keep, each controller's */
#define NINTR  32                      /* interrupt endpoints, of those */
#define NTD    1024                    /* a waited-for transfer's packets at a time (64 KB in 64s) */

/* the registers (I/O ports) */
#define USBCMD    0x00
#define USBSTS    0x02
#define USBINTR   0x04
#define FRNUM     0x06
#define FRBASE    0x08
#define SOFMOD    0x0C
#define PORT(n)   (0x10 + 2 * (n))
#define LEGSUP    0xC0                 /* (PCI's: the BIOS's keyboard emulation) */

#define CMD_RS    0x01
#define CMD_RESET 0x02
#define CMD_CF    0x40
#define CMD_MAXP  0x80                 /* (64-byte packets up to the frame's end) */
#define STS_HALTED 0x20

#define P_CCS   0x0001
#define P_CSC   0x0002
#define P_PE    0x0004
#define P_PEC   0x0008
#define P_ONE   0x0080                 /* (always 1: a port is there) */
#define P_LS    0x0100
#define P_PR    0x0200

struct qh { volatile unsigned int link, element, pad[2]; };
struct td { volatile unsigned int link, ctl, token, buf, pad[4]; };
_Static_assert(sizeof(struct qh) == 16 && sizeof(struct td) == 32, "UHCI's descriptors");

#define ELEMENT_END 1u                  /* (a link's T bit) */
#define LINK_QH     2u
#define LINK_DEPTH  4u                  /* the next TD in the same frame */

#define TD_ACTIVE  (1u << 23)
#define TD_STALLED (1u << 22)
#define TD_ERRORS  (0x76u << 16)        /* stalled, buffer, babble, timeout or CRC, bit stuffing */
#define TD_LOW     (1u << 26)
#define TD_TRIES   (3u << 27)
#define TD_SPD     (1u << 29)           /* a short packet stops the queue */
#define PID_IN     0x69u
#define PID_OUT    0xE1u
#define PID_SETUP  0x2Du

/* an endpoint: its next packet's toggle; an interrupt one's QH, TD, buffer */
struct uep {
  int used, addr, ep, mps, low, periodic, toggle;
  int busy, len;
  struct qh * q;
  struct td * t;
  unsigned char * buf;
  struct dev * d;
};

struct uhc {
  struct usb_hc hc;                    /* (first: usbd's pointer is this) */
  int bus, dev, fn, nports, scanned, dead;
  unsigned short io;
  unsigned char * mem;                 /* its DMA memory, from mem_bus */
  unsigned long mem_bus;
  struct qh * intr_head, * waited;
  struct td * tds;
  unsigned char * ctl, * bulk;
  struct uep eps[NEP];
  unsigned char used_addr[128];
};

/* a device's own: its address, endpoint 0's size, its speed */
struct xdev { int used, addr, mps0, low; };
static struct xdev xdevs[64];

#define U(h) ((struct uhc *)(h))
#define X(d) ((struct xdev *)(d)->x)
#define BUSOF(u, p) ((unsigned int)((u)->mem_bus + (unsigned long)((unsigned char *)(p) - (u)->mem)))

/* the memory: the frames' list (a page), the QHs, the interrupt TDs and their
   buffers (a page each), control's page, the waited-for TDs, bulk's 64 KB */
#define P_FRAME 0
#define P_QH    1
#define P_ITD   2
#define P_IBUF  3
#define P_CTL   4
#define P_TD    5
#define P_BULK  (P_TD + NTD * 32 / PAGE)
#define NPAGES  (P_BULK + BULK_MAX / PAGE)
#define IBUF    64                      /* an interrupt transfer's bytes, at most (full speed's) */
_Static_assert(NINTR * IBUF <= PAGE && (NINTR + 2) * 16 <= PAGE, "a page each");

static void barrier(void) { __asm__ volatile ("" : : : "memory"); }

static long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}

/* n frames begun: what was taken out of the chain is no longer looked at */
static void frames(struct uhc * u, int n)
{
  int f = inw(u->io + FRNUM), ms;
  for (ms = 0; ms < 10 && ((inw(u->io + FRNUM) - f) & 0x7FF) < n; ms++) mynos_sleep(1000);
}

/* ---- packets ---- */

static void td_fill(struct uhc * u, struct td * t, unsigned int link, int low, int spd, unsigned int pid,
                    int addr, int ep, int toggle, void * buf, int len)
{
  t->link = link;
  t->token = pid | (unsigned int)addr << 8 | (unsigned int)(ep & 0xF) << 15 | (unsigned int)(toggle & 1) << 19 |
             (unsigned int)((len - 1) & 0x7FF) << 21;
  t->buf = len ? BUSOF(u, buf) : 0;
  barrier();
  t->ctl = TD_ACTIVE | TD_TRIES | (low ? TD_LOW : 0) | (spd ? TD_SPD : 0);
}

static int td_got(struct td * t) { return (int)((t->ctl + 1) & 0x7FF); }
static int td_asked(struct td * t) { return (int)(((t->token >> 21) + 1) & 0x7FF); }

/* a TD's end as usbhc.h's codes (stalled is set after three errors too) */
static int code(unsigned int ctl)
{
  if (!(ctl & TD_ERRORS)) return USB_DONE;
  return (ctl & TD_ERRORS) == TD_STALLED ? USB_STALLED : 4;
}

/* ---- transfers waited for ---- */

/* the TDs from [first] to before [end] run, for [limit] ms: how many went
   (a short one that stops them is the last); *st: USB_DONE, another code, or -1,
   no answer in time (taken back) */
static int run(struct uhc * u, int first, int end, int low, int limit, int * st)
{
  long t0 = now_us();
  struct qh * q = u->waited;
  int k = first, ms = 0, stop = 0;
  q->link = low ? ELEMENT_END : BUSOF(u, q) | LINK_QH;
  barrier();
  q->element = BUSOF(u, &u->tds[first]);
  *st = USB_DONE;
  for (;;) {
    while (k < end && !(u->tds[k].ctl & TD_ACTIVE)) {
      struct td * t = &u->tds[k];
      if ((*st = code(t->ctl)) != USB_DONE) { stop = 1; break; }
      k++;
      if ((t->ctl & TD_SPD) && td_got(t) < td_asked(t)) { stop = 1; break; }
    }
    if (stop || (k == end && (q->element & ELEMENT_END))) break;
    if (now_us() - t0 < 3000) continue;
    if (ms++ >= limit) { *st = -1; break; }
    mynos_sleep(1000);
  }
  q->link = ELEMENT_END;
  q->element = ELEMENT_END;
  if (*st == -1) {                                 /* taken back: a packet may end meanwhile, and the element be written */
    frames(u, 2);
    q->element = ELEMENT_END;
    while (k < end && !(u->tds[k].ctl & TD_ACTIVE) && code(u->tds[k].ctl) == USB_DONE) k++;
    if (k == end) *st = USB_DONE;
  }
  return k - first;
}

static int control_at(struct uhc * u, int addr, int mps, int low, int type, int req, int value, int index,
                      int length, unsigned char * buf)
{
  unsigned char * setup = u->ctl + PAGE - 8;
  int in = (type & 0x80) != 0, n = 1, k, at, st, got = 0, went;
  if (length < 0 || length > PAGE - 8 || mps < 8) return -1;
  setup[0] = (unsigned char)type; setup[1] = (unsigned char)req;
  setup[2] = (unsigned char)value; setup[3] = (unsigned char)(value >> 8);
  setup[4] = (unsigned char)index; setup[5] = (unsigned char)(index >> 8);
  setup[6] = (unsigned char)length; setup[7] = (unsigned char)(length >> 8);
  if (length && !in) memcpy(u->ctl, buf, length);
#define NEXT(k) (BUSOF(u, &u->tds[(k) + 1]) | LINK_DEPTH)
  td_fill(u, &u->tds[0], NEXT(0), low, 0, PID_SETUP, addr, 0, 0, setup, 8);
  for (at = 0; at < length; at += mps, n++) {
    int l = length - at > mps ? mps : length - at;
    td_fill(u, &u->tds[n], NEXT(n), low, in && at + l < length, in ? PID_IN : PID_OUT, addr, 0, n, u->ctl + at, l);
  }
  td_fill(u, &u->tds[n], ELEMENT_END, low, 0, (in && length) ? PID_OUT : PID_IN, addr, 0, 1, NULL, 0);
  went = run(u, 0, n + 1, low, 2000, &st);
  if (st != USB_DONE) return -1;
  for (k = 1; k < n && k < went; k++) got += td_got(&u->tds[k]);
  if (went < n + 1) {                              /* (less data than asked: the status is still to come) */
    run(u, n, n + 1, low, 2000, &st);
    if (st != USB_DONE) return -1;
  }
  if (in && got) memcpy(buf, u->ctl, got);
  return got;
}

/* ---- usb_hc ---- */

static int control(struct dev * d, int type, int req, int value, int index, int length,
                   unsigned char * buf)
{
  if (!X(d)) return -1;
  return control_at(U(d->hc), X(d)->addr, X(d)->mps0, X(d)->low, type, req, value, index, length, buf);
}

static int address(struct dev * d)
{
  struct uhc * u = U(d->hc);
  struct xdev * x;
  unsigned char none[1];
  int i, a;
  if (d->speed != 1 && d->speed != 2) {
    mynos_log("usbd: port %s: a %s-speed device on UHCI\n", d->loc, usb_speed_name(d->speed));
    return -1;
  }
  for (i = 0; i < (int)(sizeof xdevs / sizeof *xdevs) && xdevs[i].used; i++) ;
  if (i == (int)(sizeof xdevs / sizeof *xdevs)) return -1;
  for (a = 1; a < 128 && u->used_addr[a]; a++) ;
  if (a == 128) return -1;
  x = &xdevs[i];
  memset(x, 0, sizeof *x);
  x->used = 1;
  x->mps0 = 8;                                  /* (a low-speed device's; a full-speed's, until its descriptor) */
  x->low = d->speed == 2;
  d->x = x;
  if (control(d, 0x00, 5, a, 0, 0, none) < 0) {              /* SET_ADDRESS */
    mynos_log("usbd: port %s: no address\n", d->loc);
    x->used = 0; d->x = NULL;
    return -1;
  }
  usb_nap(2000);
  x->addr = a;
  u->used_addr[a] = 1;
  return 0;
}

static void ep0_size(struct dev * d, int mps)
{
  if (X(d)) X(d)->mps0 = mps;
}

static struct uep * find_ep(struct dev * d, int ep)
{
  struct uhc * u = U(d->hc);
  int i;
  if (!X(d)) return NULL;
  for (i = 0; i < NEP; i++)
    if (u->eps[i].used && u->eps[i].addr == X(d)->addr && u->eps[i].ep == ep) return &u->eps[i];
  return NULL;
}

/* an interrupt endpoint's transfer taken back, its QH idle */
static void idle(struct uhc * u, struct uep * h)
{
  if (!h->periodic) return;
  h->q->element = ELEMENT_END;
  frames(u, 2);
  h->q->element = ELEMENT_END;                     /* (a packet may have ended meanwhile) */
  if (h->busy && !(h->t->ctl & (TD_ACTIVE | TD_ERRORS))) h->toggle ^= 1;
  h->busy = 0;
}

static void ep_drop(struct uhc * u, struct uep * h)
{
  if (h->periodic) {
    struct qh * prev = u->intr_head;
    unsigned int me = BUSOF(u, h->q) | LINK_QH;
    int guard = 0;
    while (prev->link != me && prev != u->waited && guard++ < NINTR + 2)
      prev = (struct qh *)(u->mem + ((prev->link & ~0xFu) - (unsigned int)u->mem_bus));
    if (prev->link == me) prev->link = h->q->link;
    frames(u, 2);
  }
  h->used = 0;
}

static void forget(struct dev * d)
{
  struct uhc * u = U(d->hc);
  int i;
  if (!X(d)) return;
  for (i = 0; i < NEP; i++)
    if (u->eps[i].used && u->eps[i].addr == X(d)->addr) ep_drop(u, &u->eps[i]);
  u->used_addr[X(d)->addr] = 0;
  X(d)->used = 0;
  d->x = NULL;
}

static int open_ep(struct dev * d, const unsigned char * ep, int burst, int drop)
{
  struct uhc * u = U(d->hc);
  int type = ep[3] & 3, mps = ep[4] | (ep[5] & 7) << 8, i, j, k;
  struct uep * h;
  (void)burst;
  if (!X(d) || type == 1 || type == 0 || mps < 1 || mps > 64) return -1;     /* (isochronous: not yet) */
  if ((h = find_ep(d, ep[2])) != NULL) {
    h->d = d;
    if (drop) { idle(u, h); h->toggle = 0; }
    return 0;
  }
  for (i = 0; i < NEP && u->eps[i].used; i++) ;
  if (i == NEP) return -1;
  h = &u->eps[i];
  memset(h, 0, sizeof *h);
  h->addr = X(d)->addr; h->ep = ep[2]; h->mps = mps; h->low = X(d)->low; h->d = d;
  if (!usb_waited(ep)) {                           /* (interrupt OUT: as bulk) */
    for (k = 0; k < NINTR; k++) {
      struct qh * q = (struct qh *)(u->mem + P_QH * PAGE) + 2 + k;
      for (j = 0; j < NEP && !(u->eps[j].used && u->eps[j].q == q); j++) ;
      if (j == NEP) { h->q = q; break; }
    }
    if (!h->q) return -1;
    h->periodic = 1;
    h->t = (struct td *)(u->mem + P_ITD * PAGE) + k;
    h->buf = u->mem + P_IBUF * PAGE + (size_t)k * IBUF;
    h->q->element = ELEMENT_END;
    h->q->link = u->intr_head->link;
    barrier();
    u->intr_head->link = BUSOF(u, h->q) | LINK_QH;
  }
  h->used = 1;
  return 0;
}

static void close_ep(struct dev * d, int addr)
{
  struct uep * h = find_ep(d, addr);
  if (h) ep_drop(U(d->hc), h);
}

static void recover(struct dev * d, int addr, int status)
{
  struct uep * h = find_ep(d, addr);
  if (!h) return;
  idle(U(d->hc), h);
  if (status == USB_STALLED) h->toggle = 0;
}

static int intr(struct dev * d, int addr, int len)
{
  struct uep * h = find_ep(d, addr);
  struct uhc * u = U(d->hc);
  if (!h || !h->periodic || h->busy) return -1;
  if (len < 1 || len > h->mps) len = h->mps;
  h->len = len;
  h->busy = 1;
  td_fill(u, h->t, ELEMENT_END, h->low, 0, PID_IN, h->addr, h->ep, h->toggle, h->buf, len);
  barrier();
  h->q->element = BUSOF(u, h->t);
  return 0;
}

/* the interrupt endpoints' transfers: each that ended, told */
static void events(struct usb_hc * hc)
{
  struct uhc * u = U(hc);
  int i;
  if (!u->dead && (inw(u->io + USBSTS) & STS_HALTED)) {
    u->dead = 1;
    mynos_log("usbd: UHCI %02x:%02x.%d stopped by itself (status %04x)\n", u->bus, u->dev, u->fn, inw(u->io + USBSTS));
  }
  for (i = 0; i < NEP; i++) {
    struct uep * h = &u->eps[i];
    unsigned int c;
    int st;
    if (!h->used || !h->busy || ((c = h->t->ctl) & TD_ACTIVE)) continue;
    st = code(c);
    if (st == USB_DONE) {
      if (!(h->q->element & ELEMENT_END)) continue;          /* (its end still to be written there) */
      h->toggle ^= 1;
    } else h->q->element = ELEMENT_END;
    h->busy = 0;
    usb_intr_done(h->d, h->ep, st, h->buf, st == USB_DONE ? td_got(h->t) : 0);
  }
}

static int bulk(struct dev * d, int addr, const unsigned char * ep, int burst,
                unsigned char * buf, int len, int limit, const char ** why)
{
  struct uhc * u = U(d->hc);
  struct uep * h;
  int in = (addr & 0x80) != 0, done = 0, st = USB_DONE, more = 1;
  unsigned char none[1];
  if (!X(d)) { *why = "the device went"; return -1; }
  if (len < 0 || len > BULK_MAX) { *why = "at most 64 KB"; return -1; }
  if (!(h = find_ep(d, addr)) && (open_ep(d, ep, burst, 0) < 0 || !(h = find_ep(d, addr)))) {
    *why = "the endpoint was not opened";
    return -1;
  }
  if (!in) memcpy(u->bulk, buf, len);
  while (more) {                                   /* (once, but for an endpoint of small packets) */
    int n = 0, at = done, k, went;
    do {
      int l = len - at > h->mps ? h->mps : len - at, last = at + l >= len || n == NTD - 1;
      td_fill(u, &u->tds[n], last ? ELEMENT_END : NEXT(n), h->low, in && !last, in ? PID_IN : PID_OUT,
              h->addr, h->ep, h->toggle + n, u->bulk + at, l);
      at += l; n++;
      if (last) break;
    } while (1);
    went = run(u, 0, n, h->low, limit, &st);
    h->toggle = (h->toggle + went) & 1;
    more = st == USB_DONE && went == n && at < len;
    for (k = 0; k < went; k++) {
      int got = td_got(&u->tds[k]);
      done += got;
      if (got < td_asked(&u->tds[k])) more = 0;
    }
  }
  if (st == USB_DONE) {
    if (in) memcpy(buf, u->bulk, done);
    return done;
  }
  if (st < 0 && in) { *why = "timed out"; return -1; }    /* (nothing came: as it is) */
  *why = st == USB_STALLED ? "stalled" : st < 0 ? "timed out" : "failed";
  if (st != USB_STALLED) mynos_log("usbd: port %s: bulk %02x %s (%d)\n", d->loc, addr, *why, st);
  h->toggle = 0;                                            /* the endpoint anew, both sides */
  if (control(d, 0x02, 1, 0, addr, 0, none) < 0)
    *why = st == USB_STALLED ? "stalled, and not cleared" : "failed, and not cleared";
  return -1;
}

static int clear(struct dev * d, const unsigned char * ep, int burst)
{
  struct uep * h = find_ep(d, ep[2]);
  unsigned char none[1];
  (void)burst;
  if (!X(d)) return -1;
  if (h) { idle(U(d->hc), h); h->toggle = 0; }
  return control(d, 0x02, 1, 0, ep[2], 0, none) < 0 ? -1 : 0;
}

static int iso_open(struct stream * st, const unsigned char * ep, const char ** why)
{
  (void)st; (void)ep;
  *why = "not yet on UHCI";
  return -1;
}
static void iso_start(struct stream * st) { (void)st; }
static void iso_close(struct stream * st, int gone) { (void)st; (void)gone; }

/* ---- the root ports ---- */

/* a device on root port p (from 0): reset for 50 ms, enabled (the driver's
   work here), attached at its speed */
static void port_attach(struct uhc * u, int p)
{
  unsigned short port = u->io + PORT(p), v;
  int ms;
  outw(port, P_PR);
  usb_nap(50000);
  outw(port, 0);
  mynos_sleep(1000);
  for (ms = 0; ms < 10; ms++) {
    outw(port, P_PE | P_CSC | P_PEC);
    mynos_sleep(1000);
    v = inw(port);
    if (!(v & P_CCS) || ((v & P_PE) && !(v & (P_CSC | P_PEC)))) break;
  }
  usb_nap(10000);
  v = inw(port);
  if (!(v & P_PE)) {
    if (v & P_CCS) mynos_log("usbd: port %d.%d: not enabled after its reset (%04x)\n", u->hc.number, p + 1, v);
    return;
  }
  usb_attach(&u->hc, p + 1, 0, (v & P_LS) ? 2 : 1, NULL, 0);
}

static void ports(struct usb_hc * hc)
{
  struct uhc * u = U(hc);
  int p;
  for (p = 0; p < u->nports; p++) {
    unsigned short v = inw(u->io + PORT(p));
    struct dev * d;
    if (v & (P_CSC | P_PEC)) outw(u->io + PORT(p), v & (P_PE | P_CSC | P_PEC));
    if (!u->scanned) {
      if (v & P_CCS) port_attach(u, p);
      continue;
    }
    d = usb_root_device(hc, p + 1);
    /* (or the controller disabled it: a device that babbled) */
    if (!(v & P_CSC) && !((v & P_PEC) && !(v & P_PE) && d)) continue;
    if (d) usb_detach(d);
    if (v & P_CCS) { usb_nap(100000); port_attach(u, p); }
  }
  u->scanned = 1;
}

/* ---- the controllers ---- */

/* the machine's power-off (usbhc.h's halt): stopped, in its reset state */
static void halt(struct usb_hc * hc)
{
  struct uhc * u = U(hc);
  outw(u->io + USBINTR, 0);
  outw(u->io + USBCMD, 0);
  mynos_sleep(2000);
  outw(u->io + USBCMD, CMD_RESET);
  u->dead = 1;
  mynos_log("usbd: UHCI %02x:%02x.%x stopped for the power-off\n", u->bus, u->dev, u->fn);
}

static struct uhc uhcs[MAXU];

static int start(struct uhc * u)
{
  unsigned int bar = pci_read32(u->bus, u->dev, u->fn, 0x20), sof;
  unsigned int * list;
  int ms, i;
  if (!(bar & 1) || !(bar & 0xFFE0)) {
    mynos_log("usbd: UHCI %02x:%02x.%d: no I/O ports (%08x)\n", u->bus, u->dev, u->fn, bar);
    return -1;
  }
  u->io = (unsigned short)(bar & 0xFFE0);
  pci_write32(u->bus, u->dev, u->fn, 4, (pci_read32(u->bus, u->dev, u->fn, 4) & 0xFFFF) | 0x5);
  if (!(u->mem = mynos_dmaAlloc(NPAGES, &u->mem_bus)) ||
      u->mem_bus + (unsigned long)NPAGES * PAGE > 0xFFFFFFFFul) {
    mynos_log("usbd: UHCI %02x:%02x.%d: no DMA memory under 4 GB\n", u->bus, u->dev, u->fn);
    return -1;
  }
  memset(u->mem, 0, (size_t)P_BULK * PAGE);
  u->intr_head = (struct qh *)(u->mem + P_QH * PAGE);
  u->waited = u->intr_head + 1;
  u->ctl = u->mem + P_CTL * PAGE;
  u->tds = (struct td *)(u->mem + P_TD * PAGE);
  u->bulk = u->mem + P_BULK * PAGE;
  u->intr_head->link = BUSOF(u, u->waited) | LINK_QH;
  u->intr_head->element = u->waited->link = u->waited->element = ELEMENT_END;
  list = (unsigned int *)(u->mem + P_FRAME * PAGE);
  for (i = 0; i < 1024; i++) list[i] = BUSOF(u, u->intr_head) | LINK_QH;
  /* from the BIOS: its emulation's traps off and their marks cleared (as
     Linux's uhci_reset_hc), then the reset; the frame's length is the board's */
  sof = inw(u->io + SOFMOD) & 0x7F;
  pci_write32(u->bus, u->dev, u->fn, LEGSUP, (pci_read32(u->bus, u->dev, u->fn, LEGSUP) & 0xFFFF0000u) | 0x8F00);
  outw(u->io + USBINTR, 0);
  outw(u->io + USBCMD, CMD_RESET);
  for (ms = 0; ms < 30 && (inw(u->io + USBCMD) & CMD_RESET); ms++) mynos_sleep(1000);
  if (inw(u->io + USBCMD) & CMD_RESET) { mynos_log("usbd: UHCI %02x:%02x.%d: no reset\n", u->bus, u->dev, u->fn); return -1; }
  outw(u->io + USBINTR, 0);
  __asm__ volatile ("outb %b0, %w1" : : "a"(sof ? sof : 64), "Nd"((unsigned short)(u->io + SOFMOD)));
  outw(u->io + FRNUM, 0);
  outl(u->io + FRBASE, (unsigned int)(u->mem_bus + P_FRAME * PAGE));
  outw(u->io + USBSTS, 0x3F);
  barrier();
  outw(u->io + USBCMD, CMD_RS | CMD_CF | CMD_MAXP);
  /* its ports: two, on all but a few */
  for (i = 0; i < 8; i++) { unsigned short v = inw(u->io + PORT(i)); if (v == 0xFFFF || !(v & P_ONE)) break; }
  u->nports = i < 1 || i > 7 ? 2 : i;
  mynos_sleep(20000);
  u->hc.name = "UHCI";
  u->hc.halt = halt;
  u->hc.events = events;
  u->hc.ports = ports;
  u->hc.address = address;
  u->hc.ep0_size = ep0_size;
  u->hc.forget = forget;
  u->hc.control = control;
  u->hc.open = open_ep;
  u->hc.close = close_ep;
  u->hc.recover = recover;
  u->hc.intr = intr;
  u->hc.bulk = bulk;
  u->hc.clear = clear;
  u->hc.iso_open = iso_open;
  u->hc.iso_start = iso_start;
  u->hc.iso_close = iso_close;
  mynos_log("usbd: UHCI %02x:%02x.%d: %d ports, at %04x\n", u->bus, u->dev, u->fn, u->nports, u->io);
  return 0;
}
#endif

/* the UHCIs on the PCI buses, started: their usb_hc in out (max of them):
   how many */
int uhci_find(struct usb_hc ** out, int max)
{
#if defined __i386__ || defined __x86_64__
  int b, d, f, n = 0;
  for (b = 0; b < 256; b++)
    for (d = 0; d < 32; d++)
      for (f = 0; f < 8; f++) {
        unsigned int id = pci_read32(b, d, f, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (f == 0) break; continue; }
        if ((pci_read32(b, d, f, 8) >> 8) == 0x0C0300 && n < MAXU && n < max) {
          struct uhc * u = &uhcs[n];
          memset(u, 0, sizeof *u);
          u->bus = b; u->dev = d; u->fn = f;
          if (start(u) == 0) out[n++] = &u->hc;
        }
        if (f == 0 && !((pci_read32(b, d, 0, 12) >> 16) & 0x80)) break;
      }
  return n;
#else
  (void)out; (void)max;
  return 0;
#endif
}
