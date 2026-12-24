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
 * usbd's DWC2 (usbhc.h; doc/decisions/usb.md, choice 8; mynos-b66o.5): a
 * Raspberry Pi 3's or Zero 2 W's USB, Synopsys's DesignWare OTG core at
 * 0x3F980000, as a host. From Linux's dwc2, the BCM2835's datasheet
 * (chapter 15) and QEMU's model (hw/usb/hcd-dwc2.c).
 *
 * The core: powered by the firmware (its mailbox, SET_POWER_STATE device
 * 3), reset, forced into host mode, buffer DMA mode (its FIFOs never
 * written here: QEMU's model has none), its one port powered and reset.
 * It queues nothing: a channel (of eight) is set up for one transfer at a
 * time (the device's address, the endpoint, its type and size, the
 * packet count, the data PID) and halts when it ends; the driver keeps
 * each endpoint's data toggle.
 *
 * Channel 0 does the transfers waited for (control, bulk), one at a time
 * (usbd's lock). An interrupt IN endpoint has a channel of its own: its
 * transfer started again when the device answered NAK, at its interval
 * (bInterval), looked at by events(), every 5 ms from usbd's loop and
 * every millisecond while usbd waits.
 *
 * DMA memory is uncached (MYNOS_DMA_UNCACHED); the core sees it through
 * the VideoCore's alias of the first GB (bus address 0xC0000000 + its
 * physical address), as vchiqd's and hdmi.c's DMA do.
 *
 * A low- or full-speed device behind a high-speed hub (a keyboard behind
 * a USB 2 hub, a Pi 3 B's LAN9514; mynos-b66o.6) is reached through the
 * hub's transaction translator, with split transactions, as Linux's dwc2
 * does: each packet a start-split (HCSPLT: the hub's address and port),
 * which the hub ACKs, then complete-splits until the answer is there
 * (NYET: not yet), one packet at a time. QEMU's DWC2 has no split
 * transactions: tried on the board only.
 *
 * Not yet: isochronous endpoints (mynos-b66o.7).
 */

#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <mynos.h>
#include "usbhc.h"

#define DWC2_PHYS 0x3F980000UL
#define BUS_ALIAS 0xC0000000UL

static volatile unsigned int * r;

#define R(OFF) r[(OFF) / 4]

/* the core's registers */
#define GAHBCFG   0x008
#define GUSBCFG   0x00C
#define GRSTCTL   0x010
#define GINTSTS   0x014
#define GRXFSIZ   0x024
#define GNPTXFSIZ 0x028
#define GSNPSID   0x040
#define GHWCFG2   0x048
#define HPTXFSIZ  0x100
#define HCFG      0x400
#define HFNUM     0x408
#define HPRT      0x440
#define HCCHAR(N) (0x500 + 0x20 * (N))
#define HCSPLT(N) (0x504 + 0x20 * (N))
#define HCINT(N)  (0x508 + 0x20 * (N))
#define HCINTMSK(N) (0x50C + 0x20 * (N))
#define HCTSIZ(N) (0x510 + 0x20 * (N))
#define HCDMA(N)  (0x514 + 0x20 * (N))

#define AHB_DMAEN     (1u << 5)
#define USB_FHMOD     (1u << 29)
#define USB_FDMOD     (1u << 30)
#define RST_CSFTRST   (1u << 0)
#define RST_RXFFLSH   (1u << 4)
#define RST_TXFFLSH   (1u << 5)
#define RST_AHBIDLE   (1u << 31)
/* HPRT: CONNDET, ENA, ENCHNG, OVRCURRCHNG are cleared by writing 1 (ENA:
   the port disabled), so never written back */
#define PRT_CONNSTS   (1u << 0)
#define PRT_CONNDET   (1u << 1)
#define PRT_ENA       (1u << 2)
#define PRT_ENCHNG    (1u << 3)
#define PRT_OVRCHNG   (1u << 5)
#define PRT_RST       (1u << 8)
#define PRT_PWR       (1u << 12)
#define PRT_SPD(V)    (((V) >> 17) & 3)          /* 0 high, 1 full, 2 low */
#define PRT_W1C       (PRT_CONNDET | PRT_ENA | PRT_ENCHNG | PRT_OVRCHNG)
/* a channel's */
#define CH_LSPDDEV    (1u << 17)
#define SPLT_ENA      (1u << 31)
#define SPLT_COMP     (1u << 16)
#define SPLT_ALL      (3u << 14)          /* XACTPOS: the whole payload */
#define CH_ODDFRM     (1u << 29)
#define CH_DIS        (1u << 30)
#define CH_ENA        (1u << 31)
#define INT_XFERCOMPL (1u << 0)
#define INT_CHHLTD    (1u << 1)
#define INT_AHBERR    (1u << 2)
#define INT_STALL     (1u << 3)
#define INT_NAK       (1u << 4)
#define INT_ACK       (1u << 5)
#define INT_NYET      (1u << 6)
#define INT_XACTERR   (1u << 7)
#define INT_BBLERR    (1u << 8)
#define INT_FRMOVRUN  (1u << 9)
#define INT_DATATGLERR (1u << 10)
#define INT_ALL       0x7FFu
/* the data PIDs, as HCTSIZ has them */
#define PID_DATA0 0
#define PID_DATA1 2
#define PID_SETUP 3
/* endpoint types */
#define T_CONTROL 0
#define T_ISO     1
#define T_BULK    2
#define T_INTR    3

#define NCH 8

static long now_ms(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000L + ts.tv_nsec / 1000000;
}

/* ---- DMA memory ---- */

/* uncached pages: their address here, the core's bus address in *bus */
static void * dma(int npages, unsigned long * bus)
{
  unsigned long phys;
  void * p = mynos_dmaAlloc(npages | MYNOS_DMA_UNCACHED, &phys);
  if (p) *bus = phys | BUS_ALIAS;
  return p;
}

/* ---- devices ---- */

#define MAXX 16

struct ep {                           /* an endpoint, by its number and direction */
  int type, mps, interval, toggle, open;
};

struct xdev {
  int used, addr, mps0;
  struct dev * d;
  struct ep ep[32];                   /* [n + 16 if IN]; endpoint 0's toggle unused */
};

static struct xdev xdevs[MAXX];
static struct usb_hc hc;

#define X(D) ((struct xdev *)(D)->x)

static struct ep * ep_of(struct xdev * x, int addr)
{
  return &x->ep[(addr & 0xF) + ((addr & 0x80) ? 16 : 0)];
}

/* ---- channels ---- */

struct chan {
  int busy;                           /* an interrupt transfer going, or waiting its turn */
  int split, nyets;                   /* behind a hub (polled by split_poll, its due time in due) */
  struct dev * d;
  int addr, len;
  long due;                           /* (after a NAK) when to try again */
  unsigned char * buf;
  unsigned long bus;
};
static struct chan chans[NCH];        /* [0]: the transfers waited for */
static int nchans;

/* channel [ch] started: [len] bytes at bus address [bus] to or from the
   device's endpoint [addr] of [type] (control: its direction in addr's
   bit 7 still), its packets of [mps], data PID [pid]; [split] 0, or for a
   device behind a high-speed hub 1 a start-split, 2 a complete-split (one
   packet: an IN asks for a whole one, a complete-split OUT carries none) */
static void ch_split(int ch, struct dev * d, int addr, int type, int mps, int pid,
                     unsigned long bus, int len, int split)
{
  struct xdev * x = X(d);
  int pkts = len > 0 ? (len + mps - 1) / mps : 1, mc = 1;
  unsigned int c, sp = 0;
  if (split) {
    struct xdev * hub = d->tt_hub ? X(d->tt_hub) : NULL;
    sp = SPLT_ENA | SPLT_ALL | (unsigned int)((hub ? hub->addr : 0) & 0x7F) << 7 |
         (unsigned int)(d->tt_port & 0x7F) | (split == 2 ? SPLT_COMP : 0);
    if (addr & 0x80) len = mps;
    else if (split == 2) len = 0;
    pkts = 1;
    if (type == T_INTR) mc = 3;      /* (as Linux: retried at once) */
  }
  R(HCINT(ch)) = INT_ALL;
  R(HCINTMSK(ch)) = INT_ALL;
  R(HCSPLT(ch)) = sp;
  R(HCTSIZ(ch)) = (unsigned int)len | (unsigned int)pkts << 19 | (unsigned int)pid << 29;
  R(HCDMA(ch)) = (unsigned int)bus;
  c = (unsigned int)mps | (unsigned int)(addr & 0xF) << 11 | ((addr & 0x80) ? 1u << 15 : 0) |
      (d->speed == 2 ? CH_LSPDDEV : 0) | (unsigned int)type << 18 | (unsigned int)mc << 20 |
      (unsigned int)(x->addr & 0x7F) << 22;
  if (type == T_INTR || type == T_ISO)       /* (in the next frame) */
    c |= (R(HFNUM) & 1) ? 0 : CH_ODDFRM;
  R(HCCHAR(ch)) = c;
  R(HCCHAR(ch)) = c | CH_ENA;
}

static void ch_start(int ch, struct dev * d, int addr, int type, int mps, int pid,
                     unsigned long bus, int len)
{
  ch_split(ch, d, addr, type, mps, pid, bus, len, 0);
}

/* the channel's end: its HCINT, 0 if still going */
static unsigned int ch_halted(int ch)
{
  unsigned int v = R(HCINT(ch));
  if (!(v & INT_CHHLTD)) return 0;
  R(HCINT(ch)) = v;
  return v;
}

/* a channel stopped (a transfer given up) */
static void ch_stop(int ch)
{
  int i;
  if (R(HCCHAR(ch)) & CH_ENA) {
    R(HCCHAR(ch)) = (R(HCCHAR(ch)) & ~CH_ENA) | CH_DIS | CH_ENA;
    for (i = 0; i < 1000 && !(R(HCINT(ch)) & INT_CHHLTD); i++) mynos_sleep(100);
  }
  R(HCINT(ch)) = INT_ALL;
}

/* an HCINT as usbhc.h's codes */
static int status_of(unsigned int v)
{
  if (v & INT_STALL) return USB_STALLED;
  if (v & (INT_XACTERR | INT_BBLERR | INT_DATATGLERR | INT_FRMOVRUN | INT_AHBERR)) return 4;
  if (v & INT_XFERCOMPL) return USB_DONE;
  return 4;
}

/* the bytes the channel moved, of [len] asked */
static int ch_moved(int ch, int len)
{
  return len - (int)(R(HCTSIZ(ch)) & 0x7FFFF);
}

/* the next data PID the channel left */
static int ch_pid(int ch)
{
  return (int)(R(HCTSIZ(ch)) >> 29 & 3);
}

/* a transfer on channel 0, waited for within [limit] ms, tried again
   after each NAK (the other channels looked at meanwhile): its status;
   the bytes moved in *moved, the next PID in *pid */
static unsigned char * xfer_buf;      /* channel 0's: 64 KB */
static unsigned long xfer_bus;

static void events(struct usb_hc * h);

/* channel 0 started, its halt waited for until [end]: its HCINT, 0 if
   too late (the channel stopped) */
static unsigned int ch0_wait(long end)
{
  unsigned int v;
  int spins;
  for (spins = 0; !(v = ch_halted(0)); spins++) {
    if (now_ms() > end) { ch_stop(0); return 0; }
    if (spins > 50) { events(&hc); mynos_sleep(1000); }
  }
  return v;
}

/* a transfer through a hub's transaction translator: a packet at a time,
   each a start-split and its complete-splits (Linux's dwc2: an ACK on the
   start, then NYET until the hub has the answer, a NAK from the device
   the whole packet again) */
static int split_transfer(struct dev * d, int addr, int type, int mps, int * pid, int len,
                          long end, int * moved)
{
  int done = 0, in = (addr & 0x80) != 0, errs = 0;
  unsigned int v;
  for (;;) {
    int n = len - done < mps ? len - done : mps, got;
    ch_split(0, d, addr, type, mps, *pid, xfer_bus + (unsigned long)done, n, 1);
    if (!(v = ch0_wait(end))) return -1;
    if (v & INT_STALL) return USB_STALLED;
    if (v & INT_NAK) { if (now_ms() > end) return -1; events(&hc); mynos_sleep(1000); continue; }
    if (!(v & INT_ACK)) {             /* the hub's TT busy, or lost: again */
      if (++errs > 20 || now_ms() > end) return status_of(v);
      mynos_sleep(1000);
      continue;
    }
    for (;;) {                        /* the complete-splits */
      ch_split(0, d, addr, type, mps, *pid, xfer_bus + (unsigned long)done, n, 2);
      if (!(v = ch0_wait(end))) return -1;
      if (!(v & INT_NYET)) break;
      if (now_ms() > end) return -1;
    }
    if (v & INT_STALL) return USB_STALLED;
    if (v & INT_NAK) { if (now_ms() > end) return -1; events(&hc); mynos_sleep(1000); continue; }
    if (!(v & INT_XFERCOMPL)) {
      if (++errs > 20 || now_ms() > end) return status_of(v);
      continue;
    }
    errs = 0;
    got = in ? mps - (int)(R(HCTSIZ(0)) & 0x7FFFF) : n;
    if (in && got > len - done) got = len - done;
    *pid = ch_pid(0);
    done += got;
    *moved = done;
    if (done >= len || (in && got < mps)) return USB_DONE;   /* (a short packet: the end) */
  }
}

static int transfer(struct dev * d, int addr, int type, int mps, int * pid, int len,
                    int limit, int * moved)
{
  long end = now_ms() + limit;
  int done = 0, spins;
  unsigned int v;
  *moved = 0;
  if (d->tt_hub) return split_transfer(d, addr, type, mps, pid, len, end, moved);
  for (;;) {
    ch_start(0, d, addr, type, mps, *pid, xfer_bus + (unsigned long)done, len - done);
    for (spins = 0; !(v = ch_halted(0)); spins++) {
      if (now_ms() > end) {
        ch_stop(0);
        *pid = ch_pid(0);
        return -1;
      }
      if (spins > 50) { events(&hc); mynos_sleep(1000); }
    }
    done += ch_moved(0, len - done);
    *pid = ch_pid(0);
    *moved = done;
    if (v & INT_XFERCOMPL) return USB_DONE;
    if ((v & INT_NAK) && !(v & (INT_STALL | INT_XACTERR | INT_BBLERR | INT_AHBERR))) {
      if (now_ms() > end) return -1;
      events(&hc);
      mynos_sleep(1000);
      continue;                       /* (the rest, as the toggle left it) */
    }
    return status_of(v);
  }
}

/* ---- control transfers ---- */

static int control(struct dev * d, int type, int req, int value, int index, int length,
                   unsigned char * buf)
{
  struct xdev * x = X(d);
  int in = (type & 0x80) != 0, pid, st, got = 0, moved;
  if (!x || length < 0 || length > PAGE) return -1;
  xfer_buf[0] = (unsigned char)type;
  xfer_buf[1] = (unsigned char)req;
  xfer_buf[2] = (unsigned char)value; xfer_buf[3] = (unsigned char)(value >> 8);
  xfer_buf[4] = (unsigned char)index; xfer_buf[5] = (unsigned char)(index >> 8);
  xfer_buf[6] = (unsigned char)length; xfer_buf[7] = (unsigned char)(length >> 8);
  pid = PID_SETUP;
  st = transfer(d, 0x00, T_CONTROL, x->mps0, &pid, 8, 1000, &moved);
  if (st != USB_DONE) return -1;
  if (length) {                       /* the data stage, DATA1 first */
    if (!in) memcpy(xfer_buf, buf, length);
    pid = PID_DATA1;
    st = transfer(d, in ? 0x80 : 0x00, T_CONTROL, x->mps0, &pid, length, 2000, &got);
    if (st != USB_DONE) return -1;
    if (in) memcpy(buf, xfer_buf, got);
  }
  pid = PID_DATA1;                    /* the status stage: the other way */
  st = transfer(d, (length && in) ? 0x00 : 0x80, T_CONTROL, x->mps0, &pid, 0, 1000, &moved);
  if (st != USB_DONE) return -1;
  return length ? got : 0;
}

/* ---- a device ---- */

static int address(struct dev * d)
{
  struct xdev * x;
  int i, a;
  unsigned char none[1];
  for (i = 0; i < MAXX && xdevs[i].used; i++) ;
  if (i == MAXX) { mynos_log("usbd: port %s: too many devices\n", d->loc); return -1; }
  x = &xdevs[i];
  memset(x, 0, sizeof *x);
  x->used = 1;
  x->d = d;
  x->addr = 0;                        /* (until SET_ADDRESS) */
  x->mps0 = d->speed == 3 ? 64 : 8;
  d->x = x;
  a = i + 1;
  if (control(d, 0x00, 5, a, 0, 0, none) < 0) {                 /* SET_ADDRESS */
    mynos_log("usbd: port %s: no address\n", d->loc);
    return -1;
  }
  usb_nap(2000);                      /* (the device's recovery) */
  x->addr = a;
  return 0;
}

static void ep0_size(struct dev * d, int mps)
{
  if (X(d)) X(d)->mps0 = mps;
}

static void close_ep(struct dev * d, int addr);

static void forget(struct dev * d)
{
  struct xdev * x = X(d);
  int i;
  if (!x) return;
  for (i = 1; i < nchans; i++)
    if (chans[i].d == d) close_ep(d, chans[i].addr);
  x->used = 0;
  d->x = NULL;
}

/* ---- interrupt and bulk endpoints ---- */

static int open_ep(struct dev * d, const unsigned char * e, int burst, int drop)
{
  struct xdev * x = X(d);
  struct ep * p;
  int type = e[3] & 3, i;
  (void)burst; (void)drop;
  if (!x || type == T_ISO) return -1;
  p = ep_of(x, e[2]);
  p->type = type;
  p->mps = e[4] | (e[5] & 7) << 8;
  p->interval = d->speed == 3 ? (e[6] >= 1 && e[6] <= 16 ? 1 << (e[6] - 1) : 8) / 8 : e[6];
  if (p->interval < 1) p->interval = 1;
  p->toggle = PID_DATA0;
  p->open = 1;
  if (usb_waited(e)) return 0;        /* (interrupt OUT: channel 0, as bulk) */
  if (p->mps < 1 || p->mps > PAGE) return -1;
  for (i = 1; i < nchans; i++)        /* (already its own: kept) */
    if (chans[i].d == d && chans[i].addr == e[2]) return 0;
  for (i = 1; i < nchans && chans[i].d; i++) ;
  if (i == nchans) {
    mynos_log("usbd: port %s: no channel left for endpoint %02x\n", d->loc, e[2]);
    p->open = 0;
    return -1;
  }
  if (!chans[i].buf) chans[i].buf = dma(1, &chans[i].bus);
  if (!chans[i].buf) { p->open = 0; return -1; }
  chans[i].d = d;
  chans[i].addr = e[2];
  chans[i].busy = 0;
  return 0;
}

static void close_ep(struct dev * d, int addr)
{
  struct xdev * x = X(d);
  int i;
  if (!x) return;
  ep_of(x, addr)->open = 0;
  for (i = 1; i < nchans; i++)
    if (chans[i].d == d && chans[i].addr == addr) {
      if (chans[i].busy) ch_stop(i);
      chans[i].d = NULL;
      chans[i].busy = 0;
    }
}

/* after a failed transfer: the toggle kept, but after a stall (cleared
   on the device: DATA0 there) */
static void recover(struct dev * d, int addr, int status)
{
  if (X(d) && status == USB_STALLED) ep_of(X(d), addr)->toggle = PID_DATA0;
}

static int intr(struct dev * d, int addr, int len)
{
  struct xdev * x = X(d);
  struct ep * p;
  int i;
  if (!x) return -1;
  p = ep_of(x, addr);
  for (i = 1; i < nchans; i++)
    if (chans[i].d == d && chans[i].addr == addr) break;
  if (i == nchans || chans[i].busy) return -1;
  if (len < 1 || len > p->mps) len = p->mps;
  chans[i].len = len;
  chans[i].busy = 1;
  chans[i].due = 0;
  chans[i].split = d->tt_hub ? 1 : 0;
  chans[i].nyets = 0;
  if (!chans[i].split) ch_start(i, d, addr, T_INTR, p->mps, p->toggle, chans[i].bus, len);
  return 0;                           /* (behind a hub: events() polls it, at once) */
}

/* a channel's halt, waited for spinning (a split's answers come within
   microframes, and the complete-split must follow the start-split within
   the same frame: usbd's 5 ms between events() were too late, every
   complete-split a NYET): its HCINT, 0 after [ms] (the channel stopped) */
static unsigned int ch_spin(int ch, int ms)
{
  long end = now_ms() + ms;
  unsigned int v;
  while (!(v = ch_halted(ch)))
    if (now_ms() > end) { ch_stop(ch); return 0; }
  return v;
}

/* an interrupt IN endpoint behind a hub, polled: a start-split, then its
   complete-splits, at once; the data told, or (a NAK, an error) the next
   poll at its interval */
static void split_poll(int i, struct chan * c, struct ep * p, long now)
{
  unsigned int v;
  int tries;
  static int said;
  c->due = now + p->interval;
  ch_split(i, c->d, c->addr, T_INTR, p->mps, p->toggle, c->bus, c->len, 1);
  if (!(v = ch_spin(i, 3)) || !(v & INT_ACK)) {
    if (v & INT_STALL) { c->busy = 0; usb_intr_done(c->d, c->addr, USB_STALLED, c->buf, 0); return; }
    if (v && !(v & INT_NAK) && said < 5) {
      said++;
      mynos_log("usbd: port %s: interrupt start-split %02x: %03x\n", c->d->loc, c->addr, v);
    }
    return;
  }
  for (tries = 0; tries < 16; tries++) {
    ch_split(i, c->d, c->addr, T_INTR, p->mps, p->toggle, c->bus, c->len, 2);
    if (!(v = ch_spin(i, 3)) || !(v & INT_NYET)) break;
  }
  if (v & INT_XFERCOMPL) {
    int got = p->mps - (int)(R(HCTSIZ(i)) & 0x7FFFF);
    p->toggle = ch_pid(i);
    c->busy = 0;
    usb_intr_done(c->d, c->addr, USB_DONE, c->buf, got < c->len ? got : c->len);
    return;
  }
  if (v & INT_STALL) { c->busy = 0; usb_intr_done(c->d, c->addr, USB_STALLED, c->buf, 0); return; }
  if (!(v & INT_NAK) && said < 5) {   /* (a NAK: nothing to say yet) */
    said++;
    mynos_log("usbd: port %s: interrupt complete-split %02x: %03x after %d\n", c->d->loc,
              c->addr, v, tries);
  }
}

/* the interrupt channels: each that halted, its end told, or (a NAK)
   started again at its interval */
static void events(struct usb_hc * h)
{
  int i;
  long now = -1;
  unsigned int v;
  (void)h;
  for (i = 1; i < nchans; i++) {
    struct chan * c = &chans[i];
    struct xdev * x;
    struct ep * p;
    if (!c->busy || !c->d || !(x = X(c->d))) continue;
    p = ep_of(x, c->addr);
    if (c->split) {                   /* behind a hub: polled here, at its interval */
      if (now < 0) now = now_ms();
      if (now < c->due) continue;
      split_poll(i, c, p, now);
      continue;
    }
    if (c->due) {                     /* waiting its turn after a NAK */
      if (now < 0) now = now_ms();
      if (now < c->due) continue;
      c->due = 0;
      ch_start(i, c->d, c->addr, T_INTR, p->mps, p->toggle, c->bus, c->len);
      continue;
    }
    if (!(v = ch_halted(i))) continue;
    p->toggle = ch_pid(i);
    if ((v & INT_NAK) && !(v & (INT_XFERCOMPL | INT_STALL | INT_XACTERR | INT_BBLERR))) {
      if (now < 0) now = now_ms();
      c->due = now + p->interval;
      continue;
    }
    c->busy = 0;
    usb_intr_done(c->d, c->addr, status_of(v), c->buf, ch_moved(i, c->len));
  }
}

/* a bulk transfer on channel 0 */
static int bulk(struct dev * d, int addr, const unsigned char * e, int burst,
                unsigned char * buf, int len, int limit, const char ** why)
{
  struct xdev * x = X(d);
  struct ep * p;
  int st, moved, in = (addr & 0x80) != 0;
  unsigned char none[1];
  (void)burst;
  if (!x) { *why = "the device went"; return -1; }
  if (len < 0 || len > BULK_MAX) { *why = "at most 64 KB"; return -1; }
  p = ep_of(x, addr);
  if (!p->open && open_ep(d, e, 0, 0) < 0) { *why = "the endpoint was not opened"; return -1; }
  if (!in) memcpy(xfer_buf, buf, len);
  st = transfer(d, addr, T_BULK, p->mps, &p->toggle, len, limit, &moved);
  if (st == USB_DONE) {
    if (in) memcpy(buf, xfer_buf, moved);
    return moved;
  }
  if (st < 0 && in) {                 /* nothing came in its time: as it is */
    *why = "timed out";
    return -1;
  }
  *why = st == USB_STALLED ? "stalled" : st < 0 ? "timed out" : "failed";
  if (st != USB_STALLED) mynos_log("usbd: port %s: bulk %02x %s (%d)\n", d->loc, addr, *why, st);
  p->toggle = PID_DATA0;              /* the endpoint anew, both sides */
  if (control(d, 0x02, 1, 0, addr, 0, none) < 0)
    *why = st == USB_STALLED ? "stalled, and not cleared" : "failed, and not cleared";
  return -1;
}

static int clear(struct dev * d, const unsigned char * e, int burst)
{
  unsigned char none[1];
  (void)burst;
  if (!X(d)) return -1;
  ep_of(X(d), e[2])->toggle = PID_DATA0;
  return control(d, 0x02, 1, 0, e[2], 0, none) < 0 ? -1 : 0;
}

static int iso_open(struct stream * st, const unsigned char * e, const char ** why)
{
  (void)st; (void)e;
  *why = "not yet on this controller (mynos-b66o.7)";
  return -1;
}

static void iso_start(struct stream * st) { (void)st; }
static void iso_close(struct stream * st, int gone) { (void)st; (void)gone; }

/* ---- its port ---- */

/* HPRT written without its bits cleared by writing 1 */
static void hprt(unsigned int set, unsigned int clr)
{
  unsigned int v = R(HPRT) & ~PRT_W1C;
  R(HPRT) = (v & ~clr) | set;
}

/* the port reset, its device attached: its speed as usbhc.h's */
static void port_attach(void)
{
  unsigned int v;
  int ms, speed;
  hprt(PRT_RST, 0);
  usb_nap(60000);                     /* (Linux's 60 ms) */
  hprt(0, PRT_RST);
  for (ms = 0; ms < 500 && !((v = R(HPRT)) & PRT_ENA); ms++) usb_nap(1000);
  R(HPRT) = (R(HPRT) & ~PRT_W1C) | (v & (PRT_CONNDET | PRT_ENCHNG | PRT_OVRCHNG));
  if (!(v & PRT_ENA)) {
    mynos_log("usbd: port 1: not enabled (%08x)\n", v);
    return;
  }
  speed = PRT_SPD(v) == 0 ? 3 : PRT_SPD(v) == 2 ? 2 : 1;
  usb_nap(20000);                     /* the device's recovery after the reset */
  usb_attach(&hc, 1, 0, speed, NULL, 0);
}

/* the port: the first time, its device; then its changes (a device
   unplugged, another plugged in: a Zero's OTG adapter) */
static void ports(struct usb_hc * h)
{
  static int scanned;
  unsigned int v = R(HPRT);
  struct dev * d;
  (void)h;
  if (!scanned) {
    scanned = 1;
    R(HPRT) = (v & ~PRT_W1C) | (v & PRT_W1C & ~PRT_ENA);   /* (changes acknowledged) */
    if (v & PRT_CONNSTS) port_attach();
    return;
  }
  if (!(v & (PRT_CONNDET | PRT_ENCHNG))) return;
  R(HPRT) = (v & ~PRT_W1C) | (v & (PRT_CONNDET | PRT_ENCHNG | PRT_OVRCHNG));
  mynos_log("usbd: port 1: changed (%08x)\n", v);
  d = usb_root_device(&hc, 1);
  if (d && (!(v & PRT_CONNSTS) || (v & PRT_CONNDET))) { usb_detach(d); d = NULL; }
  if ((v & PRT_CONNSTS) && !d) {
    usb_nap(100000);                  /* (the connection settled) */
    port_attach();
  }
}

/* ---- the core ---- */

/* the core powered by the firmware (SET_POWER_STATE, device 3: USB HCD,
   on and waited for) */
static void power_on(void)
{
  unsigned int b[8] __attribute__((aligned(16)));
  b[0] = sizeof b; b[1] = 0;
  b[2] = 0x00028001; b[3] = 8; b[4] = 0;
  b[5] = 3; b[6] = 3;
  b[7] = 0;
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[6] & 1))
    mynos_log("usbd: DWC2: the firmware did not say it is powered (%x)\n", b[6]);
}

static int start(void)
{
  int ms;
  unsigned int id, v;
  r = mynos_mapPhysical(DWC2_PHYS, 1);
  if (!r) return -1;
  id = R(GSNPSID);
  if ((id & 0xFFFFF000u) != 0x4F542000u && (id & 0xFFFFF000u) != 0x4F543000u) return -1;
  power_on();
  /* reset: the AHB idle, the core's soft reset done */
  for (ms = 0; ms < 100 && !(R(GRSTCTL) & RST_AHBIDLE); ms++) mynos_sleep(1000);
  R(GRSTCTL) = RST_CSFTRST;
  for (ms = 0; ms < 100 && (R(GRSTCTL) & RST_CSFTRST); ms++) mynos_sleep(1000);
  for (ms = 0; ms < 100 && !(R(GRSTCTL) & RST_AHBIDLE); ms++) mynos_sleep(1000);
  mynos_sleep(10000);
  /* a host (the Zero's port is OTG), DMA, the FIFOs as Linux sizes a
     BCM2835's (in words: receive 774, non-periodic 256, periodic 512) */
  R(GUSBCFG) = (R(GUSBCFG) & ~USB_FDMOD) | USB_FHMOD;
  mynos_sleep(50000);
  R(GAHBCFG) = AHB_DMAEN;             /* (no interrupts: polled) */
  R(GRXFSIZ) = 774;
  R(GNPTXFSIZ) = 256u << 16 | 774;
  R(HPTXFSIZ) = 512u << 16 | (774 + 256);
  R(GRSTCTL) = RST_TXFFLSH | 0x10u << 6;          /* all the TX FIFOs */
  for (ms = 0; ms < 100 && (R(GRSTCTL) & RST_TXFFLSH); ms++) mynos_sleep(1000);
  R(GRSTCTL) = RST_RXFFLSH;
  for (ms = 0; ms < 100 && (R(GRSTCTL) & RST_RXFFLSH); ms++) mynos_sleep(1000);
  R(HCFG) = R(HCFG) & ~3u;            /* FS and LS clock from the UTMI PHY's 30/60 MHz */
  nchans = (int)((R(GHWCFG2) >> 14) & 0xF) + 1;
  if (nchans > NCH || nchans < 2) nchans = NCH;
  for (ms = 0; ms < nchans; ms++) {
    if (R(HCCHAR(ms)) & CH_ENA) ch_stop(ms);
    R(HCINT(ms)) = INT_ALL;
  }
  xfer_buf = dma(BULK_MAX / PAGE, &xfer_bus);
  if (!xfer_buf) return -1;
  /* the port powered, its connection seen */
  hprt(PRT_PWR, 0);
  mynos_sleep(100000);
  v = R(HPRT);
  mynos_log("usbd: DWC2 %x.%03x, %d channels, its port %s\n", (id >> 12) & 0xF, id & 0xFFF,
            nchans, (v & PRT_CONNSTS) ? "connected" : "empty");
  return 0;
}

static struct usb_hc hc = {
  .name = "DWC2",
  .events = events,
  .ports = ports,
  .address = address,
  .ep0_size = ep0_size,
  .forget = forget,
  .control = control,
  .open = open_ep,
  .close = close_ep,
  .recover = recover,
  .intr = intr,
  .bulk = bulk,
  .clear = clear,
  .iso_open = iso_open,
  .iso_start = iso_start,
  .iso_close = iso_close,
};

/* a Pi 3's or Zero 2 W's DWC2, started: NULL elsewhere (a Pi 4 has its
   xHCI behind PCIe), or if it did not start */
struct usb_hc * dwc2_find(void)
{
#ifdef __aarch64__
  if (mynos_piDevices() & MYNOS_PI_PCIE) return NULL;
  if (start() < 0) return NULL;
  return &hc;
#else
  return NULL;
#endif
}
