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
 * usbd's USB 1.1 controllers (OHCI, PCI class 0C0310), through struct
 * usb_hc (usbhc.h) as ehci.c, xhci.c and dwc2.c (mynos-gnfg). On AMD's
 * chipsets and older PCs the companions of EHCI: a full- or low-speed
 * device on a USB 2 port (a mouse, a keyboard, a USB 1.1 stick) is handed
 * to them (ehci.c's PORT_OWNER), and without OHCI it did nothing (the
 * ASUS X501U's FCH 1022:7807, its round of 2026-12-22). From the OpenHCI
 * 1.0a specification.
 *
 * Each controller: taken from the BIOS (its SMM owner asked to give it up:
 * OwnershipChangeRequest, the legacy emulation off), reset, its frame
 * interval kept, made operational, its root ports powered. An endpoint
 * descriptor (ED) for each endpoint used, in the control or the bulk list
 * behind a head ED that is skipped, or in the periodic chain that every
 * frame of the HCCA's table points to (each interrupt endpoint looked at
 * every millisecond: a mouse's moves, a keyboard's keys, a hub's changes).
 * An ED's queue ends in an empty TD of its own, where its tail points; idle,
 * its head too. A transfer: that TD filled as its first, the others chained
 * to it, the last to the ED's other empty TD, then the tail moved there. The
 * tail is the driver's, the head the controller's, which writes it back
 * when it likes (QEMU's every frame, an idle ED's too): the driver writes
 * the head, with its toggle carry (the C bit), only of an ED skipped or
 * halted (4.6; a head written on a live ED was now and then overwritten,
 * and its transfer never ran: mynos-qapq). Low-speed devices: their EDs' S
 * bit (the controller sends the preamble). A bulk transfer: TDs of a page
 * each (a TD may cross one page only), a short IN packet ending it as the
 * underrun that halts the ED (buffer rounding only on the last TD), the
 * ED then made idle again. The wait: a spin of 3 ms, then sleeps.
 * Isochronous endpoints: not yet.
 */

#include <string.h>
#include <stdio.h>
#include <time.h>
#include "usbhc.h"

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

#define MAXO   4                       /* controllers */
#define NED    64                      /* endpoint descriptors, each controller's */
#define NINTR  16                      /* interrupt endpoints */
#define NTD    24                      /* the waited-for transfers' TDs but the first (the last: the
                                          list heads', never filled) */
#define PARK   (NTD - 1)

/* the registers (OHCI 1.0a, 7) */
#define REVISION      0x00
#define CONTROL       0x04
#define CMDSTATUS     0x08
#define INTRSTATUS    0x0C
#define INTRDISABLE   0x14
#define HCCA          0x18
#define CTRLHEAD      0x20
#define CTRLCUR       0x24
#define BULKHEAD      0x28
#define BULKCUR       0x2C
#define FMINTERVAL    0x34
#define FMNUMBER      0x3C
#define PERIODICSTART 0x40
#define LSTHRESHOLD   0x44
#define RHDESCA       0x48
#define RHDESCB       0x4C
#define RHSTATUS      0x50
#define RHPORT(n)     (0x54 + 4 * (n))
#define HCECONTROL    0x100            /* the legacy emulation's (if REVISION's bit 8) */

#define C_PLE   (1u << 2)
#define C_CLE   (1u << 4)
#define C_BLE   (1u << 5)
#define C_HCFS  (3u << 6)
#define C_OPER  (2u << 6)
#define C_IR    (1u << 8)
#define C_RWC   (1u << 9)
#define CS_HCR  (1u << 0)
#define CS_CLF  (1u << 1)
#define CS_BLF  (1u << 2)
#define CS_OCR  (1u << 3)

#define P_CCS   (1u << 0)
#define P_PES   (1u << 1)
#define P_PRS   (1u << 4)
#define P_PPS   (1u << 8)
#define P_LSDA  (1u << 9)
#define P_CSC   (1u << 16)
#define P_PRSC  (1u << 20)
#define P_CHANGES (0x1Fu << 16)

/* an endpoint descriptor and a general TD: 16 bytes each, 16-aligned */
struct ed { volatile unsigned int ctl, tail, head, next; };
struct td { volatile unsigned int ctl, cbp, next, be; };
_Static_assert(sizeof(struct ed) == 16 && sizeof(struct td) == 16, "OHCI's 16-byte descriptors");
_Static_assert((NTD + 2 * NED) * sizeof(struct td) <= PAGE, "the TDs, a page");

#define ED_SKIP   (1u << 14)
#define ED_LOW    (1u << 13)
#define ED_HALTED 1u
#define ED_CARRY  2u
#define DP_SETUP  0
#define DP_OUT    1
#define DP_IN     2
#define CC_NONE   0xFu                  /* not accessed yet */
#define CC_STALL  4
#define CC_UNDERRUN 9
/* a TD's control word: rounding, its direction, no interrupt (7), its
   toggle (0: the ED's carry; 2 DATA0, 3 DATA1), not accessed */
#define TDCTL(r, dp, t) ((r) << 18 | (unsigned int)(dp) << 19 | 7u << 21 | (unsigned int)(t) << 24 | CC_NONE << 28)

/* an endpoint's ED (endpoint 0: its device's control) */
struct oed {
  int used, addr, ep, mps, periodic, low;
  struct ed * e;
  unsigned long bus;
  /* its own two TDs: own[cur] the empty one its tail points to, the next
     transfer's first; t the last transfer's first */
  struct td * own, * t;
  int cur;
  /* an interrupt endpoint's buffer, its transfer queued */
  unsigned char * buf;
  unsigned long buf_bus;
  int len, busy;
  struct dev * d;
};

struct ohc {
  struct usb_hc hc;                    /* (first: usbd's pointer is this) */
  int bus, dev, fn, nports, scanned;
  volatile unsigned int * r;
  unsigned char * mem;                 /* its DMA memory, from mem_bus */
  unsigned long mem_bus;
  volatile unsigned int * hcca;        /* 32 interrupt table entries, the frame, the done head */
  struct ed * ctl_head, * bulk_head, * intr_head;
  struct td * tds;                     /* the waited-for transfers': NTD, the last parking; then
                                          each ED's own two */
  unsigned long tds_bus, park_bus;
  unsigned char * ctl, * bulk;         /* a page; 64 KB */
  unsigned long ctl_bus, bulk_bus;
  struct oed eds[NED];
  unsigned char used_addr[128];
};

/* a device's own: its address, endpoint 0's size, its speed */
struct xdev { int used, addr, mps0, low; };
static struct xdev xdevs[64];

#define R(o, reg) ((o)->r[(reg) / 4])
#define O(h) ((struct ohc *)(h))
#define X(d) ((struct xdev *)(d)->x)
#define BUSOF(o, p) ((o)->mem_bus + (unsigned long)((unsigned char *)(p) - (o)->mem))

static void barrier(void) { __asm__ volatile ("" : : : "memory"); }

static long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}

/* the memory: the HCCA and the three head EDs (a page), the EDs (a page),
   the TDs (a page: the waited-for ones, then each ED's own two),
   control's page, the interrupt buffers (a page: NINTR x 64 bytes), bulk's
   64 KB */
#define P_HCCA  0
#define P_ED    1
#define P_TD    2
#define P_CTL   3
#define P_IBUF  4
#define P_BULK  5
#define NPAGES  (P_BULK + BULK_MAX / PAGE)
#define IBUF    64                      /* an interrupt transfer's bytes, at most (full speed's) */

/* a frame or two gone by (an ED skipped is no longer looked at) */
static void frames(struct ohc * o, int n)
{
  unsigned int f = R(o, FMNUMBER) & 0xFFFF;
  int ms;
  for (ms = 0; ms < 10 && (((R(o, FMNUMBER) & 0xFFFF) - f) & 0xFFFF) < (unsigned)n; ms++) mynos_sleep(1000);
}

/* ---- the EDs ---- */

/* its empty TD, where its queue ends */
#define TAILBUS(o, h) ((unsigned int)BUSOF(o, (h)->own + (h)->cur))

/* its queue ended: all run, or halted */
static int ended(struct oed * h, unsigned int head)
{
  return (head & ED_HALTED) || (head & ~0xFu) == h->e->tail;
}

static struct oed * ed_of(struct ohc * o, int addr, int ep, int mps, int low, int periodic)
{
  struct oed * h;
  struct ed * head;
  int i, k;
  for (i = 0; i < NED; i++)
    if (o->eds[i].used && o->eds[i].addr == addr && o->eds[i].ep == ep && o->eds[i].periodic == periodic) {
      if (ep == 0 && (o->eds[i].mps != mps || o->eds[i].low != low)) {   /* (endpoint 0's: after 8 bytes; address 0's, the next device's) */
        o->eds[i].mps = mps; o->eds[i].low = low;
        o->eds[i].e->ctl = (o->eds[i].e->ctl & ~(0x7FFu << 16 | ED_LOW)) | (unsigned int)mps << 16 | (low ? ED_LOW : 0);
      }
      return &o->eds[i];
    }
  for (i = 0; i < NED && o->eds[i].used; i++) ;
  if (i == NED) return NULL;
  h = &o->eds[i];
  memset(h, 0, sizeof *h);
  h->used = 1; h->addr = addr; h->ep = ep; h->mps = mps; h->periodic = periodic; h->low = low;
  h->e = (struct ed *)(o->mem + P_ED * PAGE) + i;
  h->bus = BUSOF(o, h->e);
  /* its direction: from the TDs for endpoint 0, else the endpoint's */
  h->e->ctl = (unsigned int)addr | (unsigned int)(ep & 0xF) << 7 |
              (ep == 0 ? 0u : (ep & 0x80) ? (unsigned)DP_IN << 11 : (unsigned)DP_OUT << 11) |
              (low ? ED_LOW : 0) | (unsigned int)mps << 16;
  h->own = o->tds + NTD + 2 * i;
  h->t = h->own;
  h->e->tail = TAILBUS(o, h);
  h->e->head = TAILBUS(o, h);
  if (periodic) {
    for (k = 0; k < NINTR; k++) {                    /* its buffer */
      int taken = 0, j;
      for (j = 0; j < NED; j++) if (j != i && o->eds[j].used && o->eds[j].periodic &&
                                    o->eds[j].buf == o->mem + P_IBUF * PAGE + (size_t)k * IBUF) taken = 1;
      if (!taken) break;
    }
    if (k == NINTR) { h->used = 0; return NULL; }
    h->buf = o->mem + P_IBUF * PAGE + (size_t)k * IBUF;
    h->buf_bus = BUSOF(o, h->buf);
    head = o->intr_head;
  } else head = ep == 0 ? o->ctl_head : o->bulk_head;
  barrier();
  h->e->next = head->next;
  barrier();
  head->next = (unsigned int)h->bus;
  return h;
}

/* an ED out of its list (skipped first, a frame waited: no longer
   looked at), its slot free */
static void ed_drop(struct ohc * o, struct oed * h)
{
  struct ed * prev = h->periodic ? o->intr_head : h->ep == 0 ? o->ctl_head : o->bulk_head;
  int i, guard = 0;
  h->e->ctl |= ED_SKIP;
  frames(o, 2);
  while (prev->next != h->bus && prev->next && guard++ < NED + 2) {
    for (i = 0; i < NED; i++)
      if (o->eds[i].used && o->eds[i].bus == prev->next) { prev = o->eds[i].e; break; }
    if (i == NED) break;
  }
  if (prev->next == h->bus) prev->next = h->e->next;
  frames(o, 1);
  h->used = 0;
}

/* idle again: its head its empty TD (the ED skipped meanwhile: the
   controller's word is the driver's then), its toggle kept or anew */
static void ed_reset(struct ohc * o, struct oed * h, int keep_toggle)
{
  unsigned int c;
  h->e->ctl |= ED_SKIP;
  frames(o, 1);
  c = keep_toggle ? (h->e->head & ED_CARRY) : 0;     /* (once it stopped: a packet may have ended meanwhile) */
  h->e->tail = TAILBUS(o, h);
  h->e->head = TAILBUS(o, h) | c;
  barrier();
  h->e->ctl &= ~ED_SKIP;
}

/* ---- transfers waited for ---- */

/* a transfer's TD k: its first the ED's empty one, the others tds[k] */
#define TDK(o, h, k) ((k) ? &(o)->tds[k] : (h)->t)

/* TD k of a transfer on h, last or not. The first is where the tail points:
   nothing is run until run() moves it */
static void td_fill(struct ohc * o, struct oed * h, int k, int last, int r, int dp, int t, unsigned long b, int len)
{
  struct td * d;
  if (k == 0) h->t = h->own + h->cur;
  d = TDK(o, h, k);
  d->cbp = len ? (unsigned int)b : 0;
  d->be = len ? (unsigned int)(b + (unsigned long)len - 1) : 0;
  d->next = (unsigned int)BUSOF(o, last ? h->own + !h->cur : &o->tds[k + 1]);
  barrier();
  d->ctl = TDCTL(r, dp, t);
}

/* the TDs filled queued: the tail to the other empty TD */
static void queue(struct ohc * o, struct oed * h)
{
  h->cur = !h->cur;
  barrier();
  h->e->tail = TAILBUS(o, h);
  barrier();
}

/* the condition codes as usbhc.h's: done (a short packet too), stalled, an error */
static int code(unsigned int cc)
{
  if (cc == 0 || cc == CC_UNDERRUN) return USB_DONE;
  return cc == CC_STALL ? USB_STALLED : 4;
}

/* the n TDs filled run on the ED, the list told:
   USB_DONE, another code, or -1 (no answer in limit ms: taken back) */
static int run(struct ohc * o, struct oed * h, int n, int limit, unsigned int fill)
{
  long t0 = now_us();
  int ms, k;
  queue(o, h);
  R(o, CMDSTATUS) = fill;
  for (ms = 0; ; ) {
    if (ended(h, h->e->head)) break;
    if (now_us() - t0 < 3000) continue;
    if (ms++ >= limit) {
      ed_reset(o, h, 1);
      k = (int)(TDK(o, h, n - 1)->ctl >> 28);
      if (k != CC_NONE && k != 0xE) break;           /* (it ended as the list stopped: not lost) */
      return -1;
    }
    mynos_sleep(1000);
  }
  for (k = 0; k < n; k++) {                         /* the first that did not end right */
    unsigned int cc = TDK(o, h, k)->ctl >> 28;
    if (cc == CC_NONE || cc == 0xE) break;
    if (cc != 0) {
      if (h->e->head & ED_HALTED) ed_reset(o, h, cc != CC_STALL);
      return code(cc);
    }
  }
  if (h->e->head & ED_HALTED) ed_reset(o, h, 1);
  return USB_DONE;
}

/* a TD's bytes that went (len asked): its CBP 0 when all of it */
static int td_got(struct ohc * o, struct oed * h, int k, unsigned long b, int len)
{
  unsigned int cc = TDK(o, h, k)->ctl >> 28, cbp = TDK(o, h, k)->cbp;
  if (cc == CC_NONE || cc == 0xE) return 0;
  if (!len || !cbp) return len;
  return (int)(cbp - (unsigned int)b);
}

static int control_at(struct ohc * o, int addr, int mps, int low, int type, int req, int value, int index,
                      int length, unsigned char * buf)
{
  struct oed * h = ed_of(o, addr, 0, mps, low, 0);
  unsigned char * setup = o->ctl + PAGE - 8;
  int in = (type & 0x80) != 0, n = 0, st;
  if (!h || length < 0 || length > PAGE - 8) return -1;
  setup[0] = (unsigned char)type; setup[1] = (unsigned char)req;
  setup[2] = (unsigned char)value; setup[3] = (unsigned char)(value >> 8);
  setup[4] = (unsigned char)index; setup[5] = (unsigned char)(index >> 8);
  setup[6] = (unsigned char)length; setup[7] = (unsigned char)(length >> 8);
  if (length && !in) memcpy(o->ctl, buf, length);
  td_fill(o, h, n, 0, 0, DP_SETUP, 2, o->ctl_bus + PAGE - 8, 8); n++;
  if (length) { td_fill(o, h, n, 0, 1, in ? DP_IN : DP_OUT, 3, o->ctl_bus, length); n++; }
  td_fill(o, h, n, 1, 0, (in && length) ? DP_OUT : DP_IN, 3, 0, 0); n++;
  st = run(o, h, n, 2000, CS_CLF);
  if (st != USB_DONE) return -1;
  if (!length) return 0;
  length = td_got(o, h, 1, o->ctl_bus, length);
  if (in) memcpy(buf, o->ctl, length);
  return length;
}

/* ---- usb_hc ---- */

static int control(struct dev * d, int type, int req, int value, int index, int length,
                   unsigned char * buf)
{
  if (!X(d)) return -1;
  return control_at(O(d->hc), X(d)->addr, X(d)->mps0, X(d)->low, type, req, value, index, length, buf);
}

static int address(struct dev * d)
{
  struct ohc * o = O(d->hc);
  struct xdev * x;
  unsigned char none[1];
  int i, a;
  if (d->speed != 1 && d->speed != 2) {
    mynos_log("usbd: port %s: a %s-speed device on OHCI\n", d->loc, usb_speed_name(d->speed));
    return -1;
  }
  for (i = 0; i < (int)(sizeof xdevs / sizeof *xdevs) && xdevs[i].used; i++) ;
  if (i == (int)(sizeof xdevs / sizeof *xdevs)) return -1;
  for (a = 1; a < 128 && o->used_addr[a]; a++) ;
  if (a == 128) return -1;
  x = &xdevs[i];
  memset(x, 0, sizeof *x);
  x->used = 1;
  x->addr = 0;
  x->mps0 = 8;                                  /* (a low-speed device's; a full-speed's, until its descriptor) */
  x->low = d->speed == 2;
  d->x = x;
  if (control(d, 0x00, 5, a, 0, 0, none) < 0) {              /* SET_ADDRESS */
    mynos_log("usbd: port %s: no address\n", d->loc);
    x->used = 0; d->x = NULL;
    return -1;
  }
  usb_nap(2000);
  {                                             /* (address 0's ED: for the next device) */
    struct oed * h0;
    int k;
    for (k = 0; k < NED; k++) {
      h0 = &o->eds[k];
      if (h0->used && h0->addr == 0 && h0->ep == 0) { ed_drop(o, h0); break; }
    }
  }
  x->addr = a;
  o->used_addr[a] = 1;
  return 0;
}

static void ep0_size(struct dev * d, int mps)
{
  if (X(d)) X(d)->mps0 = mps;
}

static struct oed * find_ed(struct dev * d, int ep, int periodic)
{
  struct ohc * o = O(d->hc);
  int i;
  if (!X(d)) return NULL;
  for (i = 0; i < NED; i++)
    if (o->eds[i].used && o->eds[i].addr == X(d)->addr && o->eds[i].ep == ep &&
        (periodic < 0 || o->eds[i].periodic == periodic)) return &o->eds[i];
  return NULL;
}

static void forget(struct dev * d)
{
  struct ohc * o = O(d->hc);
  int i;
  if (!X(d)) return;
  for (i = 0; i < NED; i++)
    if (o->eds[i].used && o->eds[i].addr == X(d)->addr) ed_drop(o, &o->eds[i]);
  o->used_addr[X(d)->addr] = 0;
  X(d)->used = 0;
  d->x = NULL;
}

static int open_ep(struct dev * d, const unsigned char * ep, int burst, int drop)
{
  struct ohc * o = O(d->hc);
  int type = ep[3] & 3, mps = ep[4] | (ep[5] & 7) << 8;
  struct oed * h;
  (void)burst;
  if (!X(d) || type == 1 || type == 0) return -1;              /* (isochronous: not yet) */
  h = ed_of(o, X(d)->addr, ep[2], mps, X(d)->low, !usb_waited(ep));   /* (interrupt OUT: the bulk list) */
  if (!h) return -1;
  h->d = d;
  if (drop) ed_reset(o, h, 0);
  return 0;
}

static void close_ep(struct dev * d, int addr)
{
  struct oed * h = find_ed(d, addr, -1);
  if (h) ed_drop(O(d->hc), h);
}

static void recover(struct dev * d, int addr, int status)
{
  struct oed * h = find_ed(d, addr, -1);
  if (h) ed_reset(O(d->hc), h, status != USB_STALLED);
}

static int intr(struct dev * d, int addr, int len)
{
  struct oed * h = find_ed(d, addr, 1);
  struct ohc * o = O(d->hc);
  if (!h || h->busy) return -1;
  if (len < 1 || len > h->mps || len > IBUF) len = h->mps > IBUF ? IBUF : h->mps;
  h->len = len;
  h->busy = 1;
  td_fill(o, h, 0, 1, 1, DP_IN, 0, h->buf_bus, len);
  queue(o, h);
  return 0;
}

/* the interrupt endpoints' transfers: each that ended, told */
static void events(struct usb_hc * hc)
{
  struct ohc * o = O(hc);
  int i;
  for (i = 0; i < NED; i++) {
    struct oed * h = &o->eds[i];
    unsigned int hd, cc, cbp;
    int got;
    if (!h->used || !h->periodic || !h->busy || !h->d) continue;
    hd = h->e->head;
    if (!ended(h, hd)) continue;
    cc = h->t->ctl >> 28;
    if (cc == CC_NONE || cc == 0xE) continue;
    cbp = h->t->cbp;
    got = cbp ? (int)(cbp - (unsigned int)h->buf_bus) : h->len;
    h->busy = 0;
    if (hd & ED_HALTED) ed_reset(o, h, cc != CC_STALL);
    usb_intr_done(h->d, h->ep, code(cc), h->buf, code(cc) == USB_DONE ? got : 0);
  }
}

static int bulk(struct dev * d, int addr, const unsigned char * ep, int burst,
                unsigned char * buf, int len, int limit, const char ** why)
{
  struct ohc * o = O(d->hc);
  struct oed * h;
  int in = (addr & 0x80) != 0, nt, k, st, done = 0;
  unsigned char none[1];
  if (!X(d)) { *why = "the device went"; return -1; }
  if (len < 0 || len > BULK_MAX) { *why = "at most 64 KB"; return -1; }
  if (!(h = find_ed(d, addr, 0)) && (open_ep(d, ep, burst, 0) < 0 || !(h = find_ed(d, addr, 0)))) {
    *why = "the endpoint was not opened";
    return -1;
  }
  if (!in) memcpy(o->bulk, buf, len);
  nt = len ? (len + PAGE - 1) / PAGE : 1;
  for (k = 0; k < nt; k++) {                         /* (a page each; a short IN packet halts it but on the last) */
    int l = len - k * PAGE > PAGE ? PAGE : len - k * PAGE;
    td_fill(o, h, k, k == nt - 1, k == nt - 1 || !in,
            in ? DP_IN : DP_OUT, 0, o->bulk_bus + (unsigned long)k * PAGE, l);
  }
  st = run(o, h, nt, limit, CS_BLF);
  if (st == USB_DONE) {
    for (k = 0; k < nt; k++) {
      int l = len - k * PAGE > PAGE ? PAGE : len - k * PAGE, got = td_got(o, h, k, o->bulk_bus + (unsigned long)k * PAGE, l);
      done += got;
      if (got < l) break;
    }
    if (in) memcpy(buf, o->bulk, done);
    return done;
  }
  if (st < 0 && in) { *why = "timed out"; return -1; }    /* (nothing came: as it is) */
  *why = st == USB_STALLED ? "stalled" : st < 0 ? "timed out" : "failed";
  if (st != USB_STALLED) mynos_log("usbd: port %s: bulk %02x %s (%d)\n", d->loc, addr, *why, st);
  ed_reset(o, h, 0);                                        /* the endpoint anew, both sides */
  if (control(d, 0x02, 1, 0, addr, 0, none) < 0)
    *why = st == USB_STALLED ? "stalled, and not cleared" : "failed, and not cleared";
  return -1;
}

static int clear(struct dev * d, const unsigned char * ep, int burst)
{
  struct oed * h = find_ed(d, ep[2], -1);
  unsigned char none[1];
  (void)burst;
  if (!X(d)) return -1;
  if (h) ed_reset(O(d->hc), h, 0);
  return control(d, 0x02, 1, 0, ep[2], 0, none) < 0 ? -1 : 0;
}

static int iso_open(struct stream * st, const unsigned char * ep, const char ** why)
{
  (void)st; (void)ep;
  *why = "not yet on OHCI";
  return -1;
}
static void iso_start(struct stream * st) { (void)st; }
static void iso_close(struct stream * st, int gone) { (void)st; (void)gone; }

/* ---- the root ports ---- */

/* a device on root port p (from 0): reset, enabled, attached at its speed */
static void port_attach(struct ohc * o, int p)
{
  unsigned int v;
  int ms;
  R(o, RHPORT(p)) = P_PRS;                                   /* SetPortReset */
  for (ms = 0; ms < 50 && !(R(o, RHPORT(p)) & P_PRSC); ms++) mynos_sleep(1000);
  R(o, RHPORT(p)) = P_PRSC;
  usb_nap(10000);
  v = R(o, RHPORT(p));
  if (!(v & P_PES)) {
    if (v & P_CCS) mynos_log("usbd: port %d.%d: not enabled after its reset (%08x)\n", o->hc.number, p + 1, v);
    return;
  }
  usb_attach(&o->hc, p + 1, 0, (v & P_LSDA) ? 2 : 1, NULL, 0);
}

static void ports(struct usb_hc * hc)
{
  struct ohc * o = O(hc);
  int p;
  for (p = 0; p < o->nports; p++) {
    unsigned int v = R(o, RHPORT(p));
    struct dev * d;
    if (!o->scanned) {
      R(o, RHPORT(p)) = v & P_CHANGES;
      if (v & P_CCS) port_attach(o, p);
      continue;
    }
    if (!(v & P_CSC)) {
      if (v & P_CHANGES) R(o, RHPORT(p)) = v & P_CHANGES;
      continue;
    }
    R(o, RHPORT(p)) = v & P_CHANGES;
    d = usb_root_device(hc, p + 1);
    if (d) usb_detach(d);
    if (v & P_CCS) { usb_nap(100000); port_attach(o, p); }
  }
  o->scanned = 1;
}

/* ---- the controllers ---- */

/* the BIOS's: its SMM driver asked to give it up (InterruptRouting set:
   OwnershipChangeRequest, as Linux's ohci_hcd's), its keyboard emulation
   off */
static void take_from_bios(struct ohc * o)
{
  int ms;
  if (R(o, CONTROL) & C_IR) {
    R(o, CMDSTATUS) = CS_OCR;
    for (ms = 0; ms < 500 && (R(o, CONTROL) & C_IR); ms++) mynos_sleep(1000);
    mynos_log("usbd: OHCI %02x:%02x.%d %s the BIOS\n", o->bus, o->dev, o->fn,
              (R(o, CONTROL) & C_IR) ? "not given up by" : "taken from");
  }
  if (R(o, REVISION) & (1u << 8)) R(o, HCECONTROL) = 0;     /* (the legacy emulation off) */
}

/* the machine's power-off (usbhc.h's halt): no interrupts, back to its
   reset state (as Linux's ohci_shutdown) */
static void halt(struct usb_hc * hc)
{
  struct ohc * o = O(hc);
  R(o, INTRDISABLE) = 0x8000007Fu;
  R(o, CONTROL) = R(o, CONTROL) & C_RWC;
  mynos_log("usbd: OHCI %02x:%02x.%x stopped for the power-off\n", o->bus, o->dev, o->fn);
}

static struct ohc ohcs[MAXO];

static int start(struct ohc * o)
{
  unsigned int bar = pci_read32(o->bus, o->dev, o->fn, 0x10) & ~0xFu, fi, da;
  int ms, p, i;
  pci_write32(o->bus, o->dev, o->fn, 4, pci_read32(o->bus, o->dev, o->fn, 4) | 0x6);
  if (!bar || !(o->r = mynos_mapPhysical(bar & ~0xFFFu, 1))) {
    mynos_log("usbd: OHCI %02x:%02x.%d: its registers (%08x) not mapped\n", o->bus, o->dev, o->fn, bar);
    return -1;
  }
  o->r = (volatile unsigned int *)((volatile unsigned char *)o->r + (bar & 0xFFF));
  if ((R(o, REVISION) & 0xFF) != 0x10) {
    mynos_log("usbd: OHCI %02x:%02x.%d: revision %02x, not 1.0\n", o->bus, o->dev, o->fn, R(o, REVISION) & 0xFF);
    return -1;
  }
  if (!(o->mem = mynos_dmaAlloc(NPAGES, &o->mem_bus)) ||
      o->mem_bus + (unsigned long)NPAGES * PAGE > 0xFFFFFFFFul) {
    mynos_log("usbd: OHCI %02x:%02x.%d: no DMA memory under 4 GB\n", o->bus, o->dev, o->fn);
    return -1;
  }
  memset(o->mem, 0, (size_t)P_BULK * PAGE);
  o->hcca = (volatile unsigned int *)(o->mem + P_HCCA * PAGE);
  o->ctl_head = (struct ed *)(o->mem + P_HCCA * PAGE + 256);
  o->bulk_head = o->ctl_head + 1;
  o->intr_head = o->ctl_head + 2;
  o->tds = (struct td *)(o->mem + P_TD * PAGE);
  o->tds_bus = o->mem_bus + P_TD * PAGE;
  o->park_bus = o->tds_bus + (unsigned long)PARK * sizeof(struct td);
  o->ctl = o->mem + P_CTL * PAGE; o->ctl_bus = o->mem_bus + P_CTL * PAGE;
  o->bulk = o->mem + P_BULK * PAGE; o->bulk_bus = o->mem_bus + P_BULK * PAGE;
  /* the heads: skipped EDs, each list's first; every frame's entry the
     periodic chain's head */
  o->ctl_head->ctl = o->bulk_head->ctl = o->intr_head->ctl = ED_SKIP;
  o->ctl_head->tail = o->ctl_head->head = (unsigned int)o->park_bus;
  o->bulk_head->tail = o->bulk_head->head = (unsigned int)o->park_bus;
  o->intr_head->tail = o->intr_head->head = (unsigned int)o->park_bus;
  for (i = 0; i < 32; i++) o->hcca[i] = (unsigned int)BUSOF(o, o->intr_head);
  take_from_bios(o);
  fi = R(o, FMINTERVAL) & 0x3FFF;
  if (fi < 11000 || fi > 13000) fi = 11999;
  R(o, INTRDISABLE) = 0x8000007Fu;
  R(o, CONTROL) = R(o, CONTROL) & C_RWC;                      /* (the reset state) */
  mynos_sleep(10000);
  R(o, CMDSTATUS) = CS_HCR;
  for (ms = 0; ms < 30 && (R(o, CMDSTATUS) & CS_HCR); ms++) mynos_sleep(1000);
  if (R(o, CMDSTATUS) & CS_HCR) { mynos_log("usbd: OHCI %02x:%02x.%d: no reset\n", o->bus, o->dev, o->fn); return -1; }
  /* (operational within 2 ms of the reset, else it suspends) */
  R(o, HCCA) = (unsigned int)(o->mem_bus + P_HCCA * PAGE);
  R(o, CTRLHEAD) = (unsigned int)BUSOF(o, o->ctl_head);
  R(o, BULKHEAD) = (unsigned int)BUSOF(o, o->bulk_head);
  R(o, CTRLCUR) = 0; R(o, BULKCUR) = 0;
  R(o, FMINTERVAL) = ((R(o, FMINTERVAL) & 0x80000000u) ^ 0x80000000u) | (6u * (fi - 210) / 7) << 16 | fi;
  R(o, PERIODICSTART) = fi * 9 / 10;
  R(o, LSTHRESHOLD) = 0x628;
  R(o, CONTROL) = (R(o, CONTROL) & C_RWC) | 3u /* control:bulk 4:1 */ | C_PLE | C_CLE | C_BLE | C_OPER;
  (void)R(o, CONTROL);
  R(o, INTRSTATUS) = 0xFFFFFFFFu;
  /* the root ports, powered (all together, or each, or always on) */
  da = R(o, RHDESCA);
  o->nports = (int)(da & 0xFF);
  if (o->nports > 15) o->nports = 15;
  if (!(da & (1u << 9))) {
    R(o, RHSTATUS) = 1u << 16;                                /* SetGlobalPower */
    if (da & (1u << 8)) for (p = 0; p < o->nports; p++) R(o, RHPORT(p)) = P_PPS;
  }
  ms = (int)((da >> 24) & 0xFF) * 2;
  mynos_sleep((ms < 20 ? 20 : ms) * 1000);
  o->hc.name = "OHCI";
  o->hc.halt = halt;
  o->hc.events = events;
  o->hc.ports = ports;
  o->hc.address = address;
  o->hc.ep0_size = ep0_size;
  o->hc.forget = forget;
  o->hc.control = control;
  o->hc.open = open_ep;
  o->hc.close = close_ep;
  o->hc.recover = recover;
  o->hc.intr = intr;
  o->hc.bulk = bulk;
  o->hc.clear = clear;
  o->hc.iso_open = iso_open;
  o->hc.iso_start = iso_start;
  o->hc.iso_close = iso_close;
  mynos_log("usbd: OHCI %02x:%02x.%d: %d ports, frame interval %u\n", o->bus, o->dev, o->fn, o->nports, fi);
  return 0;
}

/* the OHCIs on the PCI buses, started: their usb_hc in out (max of them):
   how many */
int ohci_find(struct usb_hc ** out, int max)
{
#if defined __i386__ || defined __x86_64__
  int b, d, f, n = 0, found = 0;
  for (b = 0; b < 256; b++)
    for (d = 0; d < 32; d++)
      for (f = 0; f < 8; f++) {
        unsigned int id = pci_read32(b, d, f, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (f == 0) break; continue; }
        if ((pci_read32(b, d, f, 8) >> 8) == 0x0C0310 && found < MAXO && n < max) {
          struct ohc * o = &ohcs[found];
          memset(o, 0, sizeof *o);
          o->bus = b; o->dev = d; o->fn = f;
          if (start(o) == 0) { out[n++] = &o->hc; found++; }
        }
        if (f == 0 && !((pci_read32(b, d, 0, 12) >> 16) & 0x80)) break;
      }
  return n;
#else
  (void)out; (void)max;
  return 0;
#endif
}
