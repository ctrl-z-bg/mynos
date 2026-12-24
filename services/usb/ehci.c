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
 * usbd's USB 2 controllers (EHCI, PCI class 0C0320), through struct usb_hc
 * (usbhc.h) as xhci.c and dwc2.c: an old PC's (the owner's Samsung N510:
 * NVIDIA's MCP79, two of them), so that its stick is /home/user (umsd), a
 * phone's tethering or an adapter its network (ucdcd), a hub's devices
 * found (usbd's common part). Was ehcid, a service of its own
 * (mynos-gx3x.11), until usbd's split (mynos-b66o.5) made room for it.
 *
 * Each controller: taken from the BIOS (USBLEGSUP, its SMIs off), reset,
 * its ports routed to it (CONFIGFLAG) and powered. A high-speed device on
 * a root port or behind a high-speed hub is driven; a full- or low-speed
 * one on a root port is left to the companion controller (OHCI or UHCI,
 * PORT_OWNER: OHCI's driven by ohci.c, UHCI's not), and one behind a hub needs
 * split transactions (not yet: as dwc2.c).
 *
 * The asynchronous schedule: a queue head for each endpoint used (control
 * and bulk), in a ring from a halted head, the data toggle kept in each's
 * overlay (endpoint 0's from its qTDs); a bulk transfer up to 64 KB as
 * four qTDs chained, a short packet ending an IN at an inactive one. The
 * periodic schedule: every frame of the list to a chain of the interrupt
 * endpoints' queue heads (each looked at every frame: a hub's changes, a
 * keyboard's keys), each with one qTD of its own, polled by events(). A
 * queue head taken out or changed with its schedule stopped meanwhile.
 * Isochronous endpoints: not yet. The wait for a transfer: a spin of 3 ms
 * by the clock first (USB 2 moves 16 KB in a fraction of one), then
 * sleeps.
 */

#include <string.h>
#include <stdio.h>
#include <time.h>
#include "usbhc.h"

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

#define MAXE     4                     /* controllers */
#define NQH      64                    /* queue heads, each controller's */
#define NINTR    16                    /* interrupt endpoints */
#define CHUNK    16384
#define STOP     7                     /* the qTD a short packet goes to */

#define USBCMD    0x00
#define USBSTS    0x04
#define USBINTR   0x08
#define CTRLDSSEG 0x10
#define PERIODIC  0x14
#define ASYNC     0x18
#define CONFIGFLAG 0x40
#define PORTSC(n) (0x44 + 4 * (n))
#define CMD_RS    (1u << 0)
#define CMD_RESET (1u << 1)
#define CMD_PSE   (1u << 4)
#define CMD_ASE   (1u << 5)
#define STS_HALTED (1u << 12)
#define STS_PSS   (1u << 14)
#define STS_ASS   (1u << 15)
#define PS_CCS    (1u << 0)
#define PS_CSC    (1u << 1)
#define PS_PE     (1u << 2)
#define PS_PEC    (1u << 3)
#define PS_OCC    (1u << 5)
#define PS_PR     (1u << 8)
#define PS_LS     (3u << 10)
#define PS_PP     (1u << 12)
#define PS_OWNER  (1u << 13)
#define PS_W1C    (PS_CSC | PS_PEC | PS_OCC)

#define TOK_ACTIVE (1u << 7)
#define TOK_HALTED (1u << 6)
#define TOK_ERRMASK 0x3Cu               /* buffer, babble, transaction, missed */
#define TOK_DT     (1u << 31)
#define PID_OUT    0
#define PID_IN     1
#define PID_SETUP  2
#define TOK(pid, len, dt) ((unsigned int)(dt) << 31 | (unsigned int)(len) << 16 | 3u << 10 | (unsigned int)(pid) << 8 | TOK_ACTIVE)
#define LINK_T     1u
#define LINK_QH    2u

/* the 64-bit layouts (EHCI's appendix B), always: a controller that can
   address 64 bits (HCCPARAMS bit 0: Intel's, the Acer TravelMate P253-M's)
   reads the buffers' high halves after each qTD's and queue head's own
   words, and writes them into the overlay. With the 32-bit ones (32 and
   64 bytes apart) it read the next qTD's words as high halves, and wrote
   the next queue head's link: not one SET_ADDRESS answered. A 32-bit
   controller (NVIDIA's MCP79) never looks at them. The high halves 0
   (CTRLDSSEG too): all of it under 4 GB */
struct qtd { volatile unsigned int next, alt, token, buf[5], buf_hi[5]; unsigned int pad[3]; };   /* 64 */
struct qh { volatile unsigned int link, chars, caps, cur; struct qtd o; unsigned int pad[12]; };  /* 128 */
_Static_assert(sizeof(struct qtd) == 64 && sizeof(struct qh) == 128, "EHCI's 64-bit layouts, 32-byte aligned");

/* an endpoint's queue head (endpoint 0: its device's control) */
struct eqh {
  int used, addr, ep, mps, periodic;
  struct qh * q;
  unsigned long bus;
  /* an interrupt endpoint's own qTD and buffer, its transfer queued */
  struct qtd * t;
  unsigned long t_bus;
  unsigned char * buf;
  unsigned long buf_bus;
  int len, busy;
  struct dev * d;
};

struct ehc {
  struct usb_hc hc;                    /* (first: usbd's pointer is this) */
  int bus, dev, fn, nports, scanned;
  volatile unsigned char * cap;
  volatile unsigned int * op;
  unsigned char * mem;                 /* its DMA memory, from mem_bus */
  unsigned long mem_bus;
  struct qh * async_head, * intr_head;
  struct qtd * qtds;                   /* the transfers waited for: 8 */
  unsigned long qtds_bus;
  unsigned char * ctl, * bulk;         /* a page; 64 KB */
  unsigned long ctl_bus, bulk_bus;
  unsigned int * frames;
  struct eqh qhs[NQH];
  int nused;                           /* queue heads made (their slots) */
  unsigned char used_addr[128];
};

/* a device's own: its address */
struct xdev { int used, addr, mps0; };
static struct xdev xdevs[64];

#define OP(e, r) ((e)->op[(r) / 4])
#define E(h) ((struct ehc *)(h))
#define X(d) ((struct xdev *)(d)->x)
#define BUSOF(e, p) ((e)->mem_bus + (unsigned long)((unsigned char *)(p) - (e)->mem))

static void barrier(void) { __asm__ volatile ("" : : : "memory"); }

static long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}

/* the memory: queue heads (NQH + 2 x 128 bytes: 3 pages), the waited-for
   qTDs (1 page), the interrupt endpoints' qTDs (1 page), control's page,
   the frame list (1 page), the interrupt buffers (NINTR x 1 KB: 4 pages),
   bulk's 64 KB */
#define P_QH    0
#define P_QTD   3
#define P_IQTD  4
#define P_CTL   5
#define P_FRAME 6
#define P_IBUF  7
#define P_BULK  11
#define NPAGES  (P_BULK + BULK_MAX / PAGE)

/* ---- the schedules ---- */

static void async_stop(struct ehc * e)
{
  int ms;
  OP(e, USBCMD) &= ~CMD_ASE;
  for (ms = 0; ms < 20 && (OP(e, USBSTS) & STS_ASS); ms++) mynos_sleep(1000);
}
static void async_go(struct ehc * e)
{
  int ms;
  OP(e, USBCMD) |= CMD_ASE;
  for (ms = 0; ms < 20 && !(OP(e, USBSTS) & STS_ASS); ms++) mynos_sleep(1000);
}
static void periodic_stop(struct ehc * e)
{
  int ms;
  OP(e, USBCMD) &= ~CMD_PSE;
  for (ms = 0; ms < 20 && (OP(e, USBSTS) & STS_PSS); ms++) mynos_sleep(1000);
}
static void periodic_go(struct ehc * e)
{
  int ms;
  OP(e, USBCMD) |= CMD_PSE;
  for (ms = 0; ms < 20 && !(OP(e, USBSTS) & STS_PSS); ms++) mynos_sleep(1000);
}

/* an endpoint's queue head, made and linked the first time (periodic: an
   interrupt endpoint's, in the frames' chain) */
static struct eqh * qh_of(struct ehc * e, int addr, int ep, int mps, int periodic)
{
  struct eqh * h;
  int i, k;
  for (i = 0; i < NQH; i++)
    if (e->qhs[i].used && e->qhs[i].addr == addr && e->qhs[i].ep == ep && e->qhs[i].periodic == periodic) {
      if (ep == 0 && e->qhs[i].mps != mps) {       /* (endpoint 0's, after 8 bytes) */
        e->qhs[i].mps = mps;
        e->qhs[i].q->chars = (e->qhs[i].q->chars & ~(0x7FFu << 16)) | (unsigned int)mps << 16;
      }
      return &e->qhs[i];
    }
  for (i = 0; i < NQH && e->qhs[i].used; i++) ;
  if (i == NQH) return NULL;
  h = &e->qhs[i];
  memset(h, 0, sizeof *h);
  h->used = 1; h->addr = addr; h->ep = ep; h->mps = mps; h->periodic = periodic;
  h->q = (struct qh *)(e->mem + P_QH * PAGE) + 2 + i;      /* (0, 1: the heads) */
  h->bus = BUSOF(e, h->q);
  memset((void *)h->q, 0, sizeof *h->q);
  h->q->chars = (unsigned int)addr | (unsigned int)(ep & 0xF) << 8 | 2u << 12 |
                (ep == 0 ? 1u << 14 : 0) | (unsigned int)mps << 16;
  h->q->caps = 1u << 30 | (periodic ? 0x01u : 0);           /* (S-mask: microframe 0) */
  h->q->o.next = LINK_T; h->q->o.alt = LINK_T; h->q->o.token = 0;
  if (periodic) {
    for (k = 0; k < NINTR; k++) {                            /* its qTD and buffer */
      int taken = 0, j;
      for (j = 0; j < NQH; j++) if (j != i && e->qhs[j].used && e->qhs[j].periodic && e->qhs[j].t ==
                                     (struct qtd *)(e->mem + P_IQTD * PAGE) + k) taken = 1;
      if (!taken) break;
    }
    if (k == NINTR) { h->used = 0; return NULL; }
    h->t = (struct qtd *)(e->mem + P_IQTD * PAGE) + k;
    h->t_bus = BUSOF(e, h->t);
    h->buf = e->mem + P_IBUF * PAGE + (size_t)k * 1024;
    h->buf_bus = BUSOF(e, h->buf);
    barrier();
    h->q->link = e->intr_head->link;
    barrier();
    e->intr_head->link = (unsigned int)h->bus | LINK_QH;
  } else {
    barrier();
    h->q->link = e->async_head->link;
    barrier();
    e->async_head->link = (unsigned int)h->bus | LINK_QH;
  }
  return h;
}

/* a queue head out of its schedule (stopped meanwhile), its slot free */
static void qh_drop(struct ehc * e, struct eqh * h)
{
  struct qh * prev = h->periodic ? e->intr_head : e->async_head;
  int i, guard = 0;
  if (h->periodic) periodic_stop(e); else async_stop(e);
  while ((prev->link & ~0x1Fu) != h->bus && guard++ < NQH + 2) {
    for (i = 0; i < NQH; i++)
      if (e->qhs[i].used && e->qhs[i].bus == (prev->link & ~0x1Fu)) { prev = e->qhs[i].q; break; }
    if (i == NQH) break;
  }
  if ((prev->link & ~0x1Fu) == h->bus) prev->link = h->q->link;
  if (h->periodic) periodic_go(e); else async_go(e);
  h->used = 0;
}

/* the toggle anew and the queue head idle (after a stall, or a clear) */
static void qh_reset(struct ehc * e, struct eqh * h, int keep_toggle)
{
  int periodic = h->periodic;
  if (periodic) periodic_stop(e); else async_stop(e);
  h->q->o.next = LINK_T;
  h->q->o.token = keep_toggle ? (h->q->o.token & TOK_DT) : 0;
  h->q->cur = 0;
  if (periodic) periodic_go(e); else async_go(e);
}

/* ---- transfers waited for ---- */

static void qtd_fill(struct qtd * t, unsigned int next, int pid, int len, int dt, unsigned long b)
{
  int i;
  t->next = next;
  t->alt = LINK_T;
  for (i = 0; i < 5; i++) {
    t->buf[i] = (unsigned int)((b & ~0xFFFul) + (unsigned long)i * PAGE);
    t->buf_hi[i] = 0;
  }
  t->buf[0] = (unsigned int)b;
  barrier();
  t->token = TOK(pid, len, dt);
}

/* the transfer's state: 1 going on, 0 done (or ended by a short packet
   when short_ends), else the halted one's token */
static int state(struct ehc * e, int n, int short_ends)
{
  int i;
  for (i = 0; i < n; i++) {
    unsigned int t = e->qtds[i].token;
    if (t & TOK_HALTED) return (int)(t & 0xFF);
    if (t & TOK_ACTIVE) return 1;
    if (short_ends && ((t >> 16) & 0x7FFF)) return 0;
  }
  return 0;
}

/* the token's bits as usbhc.h's codes */
static int code(int t)
{
  if (!(t & TOK_HALTED)) return USB_DONE;
  return (t & TOK_ERRMASK) ? 4 : USB_STALLED;
}

/* qtds[0..n) on the queue head: USB_DONE, another code, or -1 (no answer
   in limit ms: taken back) */
static int run(struct ehc * e, struct eqh * h, int n, int limit, int short_ends)
{
  long t0 = now_us();
  int i, st, ms;
  h->q->o.token &= TOK_DT;
  barrier();
  h->q->o.next = (unsigned int)e->qtds_bus;
  while (now_us() - t0 < 3000)
    if ((st = state(e, n, short_ends)) != 1) goto over;
  for (ms = 0; ms < limit; ms++) {
    if ((st = state(e, n, short_ends)) != 1) goto over;
    mynos_sleep(1000);
  }
  async_stop(e);
  if ((st = state(e, n, short_ends)) != 1) {         /* it ended as the list stopped: not lost */
    async_go(e);
    goto over;
  }
  for (i = 0; i < n; i++) e->qtds[i].token &= ~TOK_ACTIVE;
  h->q->o.next = LINK_T;
  h->q->o.token &= TOK_DT;
  h->q->cur = 0;
  async_go(e);
  return -1;
over:
  for (i = 0; i < n; i++) e->qtds[i].token &= ~TOK_ACTIVE;
  return code(st);
}

static int control_at(struct ehc * e, int addr, int mps, int type, int req, int value, int index,
                      int length, unsigned char * buf)
{
  struct eqh * h = qh_of(e, addr, 0, mps, 0);
  unsigned char * setup = e->ctl + PAGE - 8;
  int in = (type & 0x80) != 0, n = 0, st;
  if (!h || length < 0 || length > PAGE - 8) return -1;
  setup[0] = (unsigned char)type; setup[1] = (unsigned char)req;
  setup[2] = (unsigned char)value; setup[3] = (unsigned char)(value >> 8);
  setup[4] = (unsigned char)index; setup[5] = (unsigned char)(index >> 8);
  setup[6] = (unsigned char)length; setup[7] = (unsigned char)(length >> 8);
  if (length && !in) memcpy(e->ctl, buf, length);
  qtd_fill(&e->qtds[n], (unsigned int)(e->qtds_bus + sizeof(struct qtd)), PID_SETUP, 8, 0, e->ctl_bus + PAGE - 8); n++;
  if (length) { qtd_fill(&e->qtds[n], (unsigned int)(e->qtds_bus + 2 * sizeof(struct qtd)), in ? PID_IN : PID_OUT, length, 1, e->ctl_bus); n++; }
  qtd_fill(&e->qtds[n], LINK_T, (in && length) ? PID_OUT : PID_IN, 0, 1, e->ctl_bus); n++;
  st = run(e, h, n, 2000, 0);
  if (st != USB_DONE) {
    if (st > 0) qh_reset(e, h, 0);     /* (a stall: its next setup clears it there) */
    return -1;
  }
  if (!length) return 0;
  length -= (int)((e->qtds[1].token >> 16) & 0x7FFF);
  if (in) memcpy(buf, e->ctl, length);
  return length;
}

/* ---- usb_hc ---- */

static int control(struct dev * d, int type, int req, int value, int index, int length,
                   unsigned char * buf)
{
  if (!X(d)) return -1;
  return control_at(E(d->hc), X(d)->addr, X(d)->mps0, type, req, value, index, length, buf);
}

static int address(struct dev * d)
{
  struct ehc * e = E(d->hc);
  struct xdev * x;
  unsigned char none[1];
  int i, a;
  if (d->tt_hub || d->speed != 3) {
    mynos_log("usbd: port %s: a %s-speed device behind a hub: not yet on EHCI (split transactions)\n",
              d->loc, usb_speed_name(d->speed));
    return -1;
  }
  for (i = 0; i < (int)(sizeof xdevs / sizeof *xdevs) && xdevs[i].used; i++) ;
  if (i == (int)(sizeof xdevs / sizeof *xdevs)) return -1;
  for (a = 1; a < 128 && e->used_addr[a]; a++) ;
  if (a == 128) return -1;
  x = &xdevs[i];
  memset(x, 0, sizeof *x);
  x->used = 1;
  x->addr = 0;
  x->mps0 = 64;
  d->x = x;
  if (control(d, 0x00, 5, a, 0, 0, none) < 0) {              /* SET_ADDRESS */
    mynos_log("usbd: port %s: no address\n", d->loc);
    x->used = 0; d->x = NULL;
    return -1;
  }
  usb_nap(2000);
  x->addr = a;
  e->used_addr[a] = 1;
  return 0;
}

static void ep0_size(struct dev * d, int mps)
{
  if (X(d)) X(d)->mps0 = mps;
}

static struct eqh * find_qh(struct dev * d, int ep, int periodic)
{
  struct ehc * e = E(d->hc);
  int i;
  if (!X(d)) return NULL;
  for (i = 0; i < NQH; i++)
    if (e->qhs[i].used && e->qhs[i].addr == X(d)->addr && e->qhs[i].ep == ep &&
        (periodic < 0 || e->qhs[i].periodic == periodic)) return &e->qhs[i];
  return NULL;
}

static void forget(struct dev * d)
{
  struct ehc * e = E(d->hc);
  int i;
  if (!X(d)) return;
  for (i = 0; i < NQH; i++)
    if (e->qhs[i].used && e->qhs[i].addr == X(d)->addr) qh_drop(e, &e->qhs[i]);
  e->used_addr[X(d)->addr] = 0;
  X(d)->used = 0;
  d->x = NULL;
}

static int open_ep(struct dev * d, const unsigned char * ep, int burst, int drop)
{
  struct ehc * e = E(d->hc);
  int type = ep[3] & 3, mps = ep[4] | (ep[5] & 7) << 8;
  struct eqh * h;
  (void)burst;
  if (!X(d) || type == 1 || type == 0) return -1;              /* (isochronous: not yet) */
  h = qh_of(e, X(d)->addr, ep[2], mps, !usb_waited(ep));   /* (interrupt OUT: the asynchronous list) */
  if (!h) return -1;
  /* (ep[2] as the endpoint's number with its direction: IN and OUT apart) */
  h->q->chars = (h->q->chars & ~(0xFu << 8)) | (unsigned int)(ep[2] & 0xF) << 8;
  h->d = d;
  if (drop) qh_reset(e, h, 0);
  return 0;
}

static void close_ep(struct dev * d, int addr)
{
  struct eqh * h = find_qh(d, addr, -1);
  if (h) qh_drop(E(d->hc), h);
}

static void recover(struct dev * d, int addr, int status)
{
  struct eqh * h = find_qh(d, addr, -1);
  if (h) qh_reset(E(d->hc), h, status != USB_STALLED);
}

static int intr(struct dev * d, int addr, int len)
{
  struct eqh * h = find_qh(d, addr, 1);
  if (!h || h->busy) return -1;
  if (len < 1 || len > h->mps || len > 1024) len = h->mps > 1024 ? 1024 : h->mps;
  h->len = len;
  h->busy = 1;
  h->t->next = LINK_T;
  h->t->alt = LINK_T;
  h->t->buf[0] = (unsigned int)h->buf_bus;
  h->t->buf[1] = (unsigned int)((h->buf_bus & ~0xFFFul) + PAGE);
  barrier();
  h->t->token = TOK(PID_IN, len, 0);
  barrier();
  h->q->o.next = (unsigned int)h->t_bus;
  return 0;
}

/* the interrupt endpoints' transfers: each that ended, told */
static void events(struct usb_hc * hc)
{
  struct ehc * e = E(hc);
  int i;
  for (i = 0; i < NQH; i++) {
    struct eqh * h = &e->qhs[i];
    unsigned int t;
    if (!h->used || !h->periodic || !h->busy || !h->d) continue;
    t = h->t->token;
    if (t & TOK_ACTIVE) continue;
    h->busy = 0;
    usb_intr_done(h->d, h->ep, code((int)t), h->buf, h->len - (int)((t >> 16) & 0x7FFF));
  }
}

static int bulk(struct dev * d, int addr, const unsigned char * ep, int burst,
                unsigned char * buf, int len, int limit, const char ** why)
{
  struct ehc * e = E(d->hc);
  struct eqh * h;
  int in = (addr & 0x80) != 0, nq, k, st, done = 0;
  unsigned char none[1];
  if (!X(d)) { *why = "the device went"; return -1; }
  if (len < 0 || len > BULK_MAX) { *why = "at most 64 KB"; return -1; }
  if (!(h = find_qh(d, addr, 0)) && (open_ep(d, ep, burst, 0) < 0 || !(h = find_qh(d, addr, 0)))) {
    *why = "the endpoint was not opened";
    return -1;
  }
  if (!in) memcpy(e->bulk, buf, len);
  nq = len ? (len + CHUNK - 1) / CHUNK : 1;
  e->qtds[STOP].next = LINK_T; e->qtds[STOP].alt = LINK_T; e->qtds[STOP].token = 0;
  for (k = 0; k < nq; k++) {
    int l = len - k * CHUNK > CHUNK ? CHUNK : len - k * CHUNK;
    qtd_fill(&e->qtds[k], k == nq - 1 ? LINK_T : (unsigned int)(e->qtds_bus + sizeof(struct qtd) * (k + 1)),
             in ? PID_IN : PID_OUT, l, 0, e->bulk_bus + (unsigned long)k * CHUNK);
    if (in) e->qtds[k].alt = (unsigned int)(e->qtds_bus + sizeof(struct qtd) * STOP);
  }
  st = run(e, h, nq, limit, in);
  if (st == USB_DONE) {
    for (k = 0; k < nq; k++) {
      int l = len - k * CHUNK > CHUNK ? CHUNK : len - k * CHUNK, got = l - (int)((e->qtds[k].token >> 16) & 0x7FFF);
      done += got;
      if (got < l) break;
    }
    if (in) memcpy(buf, e->bulk, done);
    return done;
  }
  if (st < 0 && in) { *why = "timed out"; return -1; }    /* (nothing came: as it is) */
  *why = st == USB_STALLED ? "stalled" : st < 0 ? "timed out" : "failed";
  if (st != USB_STALLED) mynos_log("usbd: port %s: bulk %02x %s (%d)\n", d->loc, addr, *why, st);
  qh_reset(e, h, 0);                                       /* the endpoint anew, both sides */
  if (control(d, 0x02, 1, 0, addr, 0, none) < 0)
    *why = st == USB_STALLED ? "stalled, and not cleared" : "failed, and not cleared";
  return -1;
}

static int clear(struct dev * d, const unsigned char * ep, int burst)
{
  struct eqh * h = find_qh(d, ep[2], -1);
  unsigned char none[1];
  (void)burst;
  if (!X(d)) return -1;
  if (h) qh_reset(E(d->hc), h, 0);
  return control(d, 0x02, 1, 0, ep[2], 0, none) < 0 ? -1 : 0;
}

static int iso_open(struct stream * st, const unsigned char * ep, const char ** why)
{
  (void)st; (void)ep;
  *why = "not yet on EHCI";
  return -1;
}
static void iso_start(struct stream * st) { (void)st; }
static void iso_close(struct stream * st, int gone) { (void)st; (void)gone; }

/* ---- the root ports ---- */

/* a device on root port p (from 0) reset: high speed attached; else the
   companion's */
static void port_attach(struct ehc * e, int p)
{
  unsigned int v = OP(e, PORTSC(p));
  int ms;
  if ((v & PS_LS) == 1u << 10) {                             /* K: low speed */
    OP(e, PORTSC(p)) = (v & ~PS_W1C) | PS_OWNER;
    mynos_log("usbd: port %d.%d: a low-speed device, handed to the companion\n", e->hc.number, p + 1);
    return;
  }
  OP(e, PORTSC(p)) = ((v & ~PS_W1C) & ~PS_PE) | PS_PR;
  usb_nap(50000);
  OP(e, PORTSC(p)) = OP(e, PORTSC(p)) & ~PS_W1C & ~PS_PR;
  for (ms = 0; ms < 10 && (OP(e, PORTSC(p)) & PS_PR); ms++) mynos_sleep(1000);
  usb_nap(10000);
  v = OP(e, PORTSC(p));
  if (!(v & PS_PE)) {
    if (v & PS_CCS) {
      OP(e, PORTSC(p)) = (v & ~PS_W1C) | PS_OWNER;
      mynos_log("usbd: port %d.%d: a full-speed device, handed to the companion\n", e->hc.number, p + 1);
    }
    return;
  }
  usb_attach(&e->hc, p + 1, 0, 3, NULL, 0);
}

static void ports(struct usb_hc * hc)
{
  struct ehc * e = E(hc);
  int p;
  for (p = 0; p < e->nports; p++) {
    unsigned int v = OP(e, PORTSC(p));
    struct dev * d;
    if (v & PS_OWNER) continue;                              /* (the companion's) */
    if (!e->scanned) {
      OP(e, PORTSC(p)) = (v & ~PS_W1C) | (v & PS_W1C);
      if (v & PS_CCS) port_attach(e, p);
      continue;
    }
    if (!(v & PS_CSC)) continue;
    OP(e, PORTSC(p)) = (v & ~PS_W1C) | PS_CSC;
    d = usb_root_device(hc, p + 1);
    if (d) usb_detach(d);
    if (v & PS_CCS) { usb_nap(100000); port_attach(e, p); }
  }
  e->scanned = 1;
}

/* ---- the controllers ---- */

static void take_from_bios(struct ehc * e)
{
  unsigned int eecp = (*(volatile unsigned int *)(e->cap + 8) >> 8) & 0xFF;
  int guard = 0;
  while (eecp >= 0x40 && guard++ < 8) {
    unsigned int v = pci_read32(e->bus, e->dev, e->fn, eecp);
    if ((v & 0xFF) == 1) {
      int ms;
      if (v & (1u << 16)) {
        pci_write32(e->bus, e->dev, e->fn, eecp, v | (1u << 24));
        for (ms = 0; ms < 1000 && (pci_read32(e->bus, e->dev, e->fn, eecp) & (1u << 16)); ms++)
          mynos_sleep(1000);
        mynos_log("usbd: EHCI %02x:%02x.%d %s the BIOS\n", e->bus, e->dev, e->fn,
                  (pci_read32(e->bus, e->dev, e->fn, eecp) & (1u << 16)) ? "not given up by" : "taken from");
      }
      pci_write32(e->bus, e->dev, e->fn, eecp + 4, 0xE0000000u);
    }
    eecp = (v >> 8) & 0xFF;
  }
}

/* the machine's power-off (usbhc.h's halt): as Linux's
   ehci_silence_controller, no interrupts, stopped, the ports' power off
   where the controller switches it, the ports routed back to the
   companion controllers (CONFIGFLAG 0): the firmware's again */
static void halt(struct usb_hc * hc)
{
  struct ehc * e = E(hc);
  unsigned int hcs_params = *(volatile unsigned int *)(e->cap + 4);
  int ms, p;
  OP(e, USBINTR) = 0;
  OP(e, USBCMD) &= ~(CMD_RS | CMD_PSE | CMD_ASE);
  for (ms = 0; ms < 20 && !(OP(e, USBSTS) & STS_HALTED); ms++) mynos_sleep(1000);
  if (hcs_params & (1u << 4))
    for (p = 0; p < e->nports; p++) OP(e, PORTSC(p)) = OP(e, PORTSC(p)) & ~PS_W1C & ~PS_PP;
  OP(e, CONFIGFLAG) = 0;
  mynos_log("usbd: EHCI %02x:%02x.%x stopped (%s) for the power-off\n", e->bus, e->dev, e->fn,
            OP(e, USBSTS) & STS_HALTED ? "halted" : "not halted");
}

static struct ehc ehcs[MAXE];

static int start(struct ehc * e, struct ehc * before, int nbefore)
{
  unsigned int bar = pci_read32(e->bus, e->dev, e->fn, 0x10) & ~0xFu, hcs_params;
  int ms, p, i;
  pci_write32(e->bus, e->dev, e->fn, 4, pci_read32(e->bus, e->dev, e->fn, 4) | 0x6);
  /* its registers (256 bytes: NVIDIA's MCP79 puts two in a page; a page
     mapped twice was refused): the page once, the offset added */
  for (i = 0; i < nbefore; i++) {
    unsigned int b = pci_read32(before[i].bus, before[i].dev, before[i].fn, 0x10) & ~0xFu;
    if (before[i].cap && (b & ~0xFFFu) == (bar & ~0xFFFu)) {
      e->cap = before[i].cap - (b & 0xFFF) + (bar & 0xFFF);
      break;
    }
  }
  if (!e->cap && bar) {
    volatile unsigned char * page = mynos_mapPhysical(bar & ~0xFFFu, 1);
    if (page) e->cap = page + (bar & 0xFFF);
  }
  if (!e->cap) {
    mynos_log("usbd: EHCI %02x:%02x.%d: its registers (%08x) not mapped\n", e->bus, e->dev, e->fn, bar);
    return -1;
  }
  e->op = (volatile unsigned int *)(e->cap + e->cap[0]);
  hcs_params = *(volatile unsigned int *)(e->cap + 4);
  e->nports = hcs_params & 0xF;
  if (!(e->mem = mynos_dmaAlloc(NPAGES, &e->mem_bus)) ||
      e->mem_bus + (unsigned long)NPAGES * PAGE > 0xFFFFFFFFul) {
    mynos_log("usbd: EHCI %02x:%02x.%d: no DMA memory under 4 GB\n", e->bus, e->dev, e->fn);
    return -1;
  }
  e->async_head = (struct qh *)(e->mem + P_QH * PAGE);
  e->intr_head = e->async_head + 1;
  e->qtds = (struct qtd *)(e->mem + P_QTD * PAGE);
  e->qtds_bus = e->mem_bus + P_QTD * PAGE;
  e->ctl = e->mem + P_CTL * PAGE; e->ctl_bus = e->mem_bus + P_CTL * PAGE;
  e->frames = (unsigned int *)(e->mem + P_FRAME * PAGE);
  e->bulk = e->mem + P_BULK * PAGE; e->bulk_bus = e->mem_bus + P_BULK * PAGE;
  take_from_bios(e);
  OP(e, USBCMD) &= ~CMD_RS;
  for (ms = 0; ms < 20 && !(OP(e, USBSTS) & STS_HALTED); ms++) mynos_sleep(1000);
  OP(e, USBCMD) |= CMD_RESET;
  for (ms = 0; ms < 250 && (OP(e, USBCMD) & CMD_RESET); ms++) mynos_sleep(1000);
  if (OP(e, USBCMD) & CMD_RESET) { mynos_log("usbd: EHCI %02x:%02x.%d: no reset\n", e->bus, e->dev, e->fn); return -1; }
  /* the heads: the asynchronous ring's, halted, to itself; the periodic
     chain's, halted, its end; every frame to it */
  memset((void *)e->async_head, 0, 2 * sizeof *e->async_head);
  e->async_head->link = (unsigned int)BUSOF(e, e->async_head) | LINK_QH;
  e->async_head->chars = 1u << 15 | 2u << 12 | 64u << 16;
  e->async_head->caps = 1u << 30;
  e->async_head->o.next = LINK_T; e->async_head->o.alt = LINK_T; e->async_head->o.token = TOK_HALTED;
  e->intr_head->link = LINK_T;
  e->intr_head->chars = 2u << 12 | 64u << 16;
  e->intr_head->caps = 1u << 30;
  e->intr_head->o.next = LINK_T; e->intr_head->o.alt = LINK_T; e->intr_head->o.token = TOK_HALTED;
  for (i = 0; i < 1024; i++) e->frames[i] = (unsigned int)BUSOF(e, e->intr_head) | LINK_QH;
  OP(e, USBINTR) = 0;
  OP(e, CTRLDSSEG) = 0;
  OP(e, PERIODIC) = (unsigned int)(e->mem_bus + P_FRAME * PAGE);
  OP(e, ASYNC) = (unsigned int)BUSOF(e, e->async_head);
  OP(e, USBCMD) = 8u << 16 | CMD_PSE | CMD_ASE | CMD_RS;
  OP(e, CONFIGFLAG) = 1;
  mynos_sleep(5000);
  if (hcs_params & (1u << 4))
    for (p = 0; p < e->nports; p++) OP(e, PORTSC(p)) = (OP(e, PORTSC(p)) & ~PS_W1C) | PS_PP;
  mynos_sleep(20000);
  e->hc.name = "EHCI";
  e->hc.halt = halt;
  e->hc.events = events;
  e->hc.ports = ports;
  e->hc.address = address;
  e->hc.ep0_size = ep0_size;
  e->hc.forget = forget;
  e->hc.control = control;
  e->hc.open = open_ep;
  e->hc.close = close_ep;
  e->hc.recover = recover;
  e->hc.intr = intr;
  e->hc.bulk = bulk;
  e->hc.clear = clear;
  e->hc.iso_open = iso_open;
  e->hc.iso_start = iso_start;
  e->hc.iso_close = iso_close;
  mynos_log("usbd: EHCI %02x:%02x.%d: %x.%02x, %d ports%s\n", e->bus, e->dev, e->fn,
            e->cap[3], e->cap[2], e->nports,
            (*(volatile unsigned int *)(e->cap + 8) & 1) ? ", 64-bit addressing" : "");
  return 0;
}

/* the EHCIs on the PCI buses, started: their usb_hc in out (max of them):
   how many */
int ehci_find(struct usb_hc ** out, int max)
{
#if defined __i386__ || defined __x86_64__
  int b, d, f, n = 0, found = 0;
  for (b = 0; b < 256; b++)
    for (d = 0; d < 32; d++)
      for (f = 0; f < 8; f++) {
        unsigned int id = pci_read32(b, d, f, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (f == 0) break; continue; }
        if ((pci_read32(b, d, f, 8) >> 8) == 0x0C0320 && found < MAXE && n < max) {
          struct ehc * e = &ehcs[found];
          memset(e, 0, sizeof *e);
          e->bus = b; e->dev = d; e->fn = f;
          if (start(e, ehcs, found) == 0) { out[n++] = &e->hc; found++; }
        }
        if (f == 0 && !((pci_read32(b, d, 0, 12) >> 16) & 0x80)) break;
      }
  return n;
#else
  (void)out; (void)max;
  return 0;
#endif
}
