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
 * usbd's xHCI (usbhc.h; doc/decisions/usb.md, choice 8): a controller
 * found on PCI: QEMU's qemu-xhci on virt and the PC, a Raspberry Pi 4's
 * or 400's VL805 (behind the PCIe the kernel brings up:
 * arch/aarch64/pcie4.c), a PC's on any bus and function.
 *
 * The controller (xHCI 1.x, its chapter 4): reset, its slots, the device
 * context base array, the command ring, one event ring (interrupter 0),
 * scratchpad pages if it asks for them. A device: a slot, addressed, its
 * endpoints configured in its contexts, each with a ring; a low- or
 * full-speed one behind a high-speed hub reached through that hub's
 * transaction translator (its slot context says which).
 *
 * Rings and contexts are DMA memory; their bytes are cleaned out of the
 * processor's caches before the controller reads them and dropped from
 * them before the processor reads what it wrote (a Pi 4's PCIe is not
 * coherent with the caches; elsewhere this costs nothing that matters).
 * DMA memory is freed only with usbd: a device's, an endpoint's and a
 * stream's are kept for the next.
 *
 * One controller for now: a Pi 500's two inside its RP1 (mynos-lm9z.3)
 * will want this file's state in a structure of its own, one a
 * controller.
 */

#include <string.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include "usbhc.h"

/* ---- the controller's registers ---- */

static volatile unsigned char * mmio;
static unsigned long mmio_len;          /* its bytes mapped */
static volatile unsigned int * op, * rt, * db;
static unsigned int max_slots, max_ports, ctx_size;

#define R32(P, OFF)   (*(volatile unsigned int *)((volatile unsigned char *)(P) + (OFF)))

/* capability registers */
#define CAPLENGTH   0x00
#define HCSPARAMS1  0x04
#define HCSPARAMS2  0x08
#define HCCPARAMS1  0x10
#define DBOFF       0x14
#define RTSOFF      0x18
/* operational */
#define USBCMD      0x00
#define USBSTS      0x04
#define CRCR        0x18
#define DCBAAP      0x30
#define CONFIG      0x38
#define PORTSC(N)   (0x400 + 0x10 * ((N) - 1))
#define CMD_RS      (1u << 0)
#define CMD_HCRST   (1u << 1)
#define STS_HCH     (1u << 0)
#define STS_CNR     (1u << 11)
/* PORTSC: writing 1 to a change bit clears it; PED is cleared by writing
   1, so it is never written back */
#define PS_CCS      (1u << 0)
#define PS_PED      (1u << 1)
#define PS_PR       (1u << 4)
#define PS_PP       (1u << 9)
#define PS_SPEED(V) (((V) >> 10) & 0xF)
#define PS_CHANGES  (0x7Fu << 17)
#define PS_PRC      (1u << 21)
#define PS_PLS(V)   (((V) >> 5) & 0xF)
#define PS_WPR      (1u << 31)       /* a USB 3 port's warm reset */
#define PS_WRC      (1u << 19)
/* the runtime registers' interrupter 0 */
#define IMAN        0x20
#define ERSTSZ      0x28
#define ERSTBA      0x30
#define ERDP        0x38

/* what the controller reads and writes is of 64 bits on every machine,
   its addresses too: never unsigned long, 4 bytes on the i386
   (mynos-c8rf). A bus address of ours fits in one */
typedef unsigned long long u64;

static unsigned int high(u64 v) { return (unsigned int)(v >> 32); }

static void w64(volatile unsigned int * base, int off, u64 v)
{
  R32(base, off) = (unsigned int)v;
  R32(base, off + 4) = high(v);
}

/* ---- DMA memory and the caches ---- */

static void cache_clean(const volatile void * p, unsigned long len)
{
#ifdef __aarch64__
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
#else
  (void)p; (void)len;
  __asm__ volatile ("" : : : "memory");
#endif
}

static void cache_drop(const volatile void * p, unsigned long len)
{
#ifdef __aarch64__
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  __asm__ volatile ("dsb sy" : : : "memory");
  for (; a < end; a += 64) __asm__ volatile ("dc civac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
#else
  (void)p; (void)len;
  __asm__ volatile ("" : : : "memory");
#endif
}

/* where the controller sees RAM: its physical address + dma_off (a Pi
   5's RP1, behind PCIe: 0x10_0000_0000) */
static unsigned long dma_off;

/* pages of DMA memory: their address here, their bus address in *bus */
static void * dma(int npages, unsigned long * bus)
{
  void * p = mynos_dmaAlloc(npages, bus);
  if (p) *bus += dma_off;
  if (p) cache_clean(p, (unsigned long)npages * PAGE);
  return p;
}

/* ---- TRBs and rings ---- */

struct trb { u64 param; unsigned int status, control; };
_Static_assert(sizeof(struct trb) == 16, "a TRB's size is the controller's");

#define TRB_TYPE(T)       ((unsigned int)(T) << 10)
#define TRB_GET_TYPE(C)   (((C) >> 10) & 0x3F)
#define T_NORMAL          1
#define T_SETUP           2
#define T_DATA            3
#define T_STATUS          4
#define T_ISOCH           5
#define T_LINK            6
#define T_ENABLE_SLOT     9
#define T_NOOP_CMD        23
#define T_DISABLE_SLOT    10
#define T_ADDRESS_DEVICE  11
#define T_CONFIGURE_EP    12
#define T_EVALUATE_CTX    13
#define T_RESET_EP        14
#define T_STOP_EP         15
#define T_SET_TR_DEQ      16
#define T_EV_TRANSFER     32
#define T_EV_COMMAND      33
#define T_EV_PORT         34
#define C_CYCLE           (1u << 0)
#define C_TOGGLE          (1u << 1)   /* a link: the cycle flips */
#define C_ISP             (1u << 2)
#define C_IOC             (1u << 5)
#define C_IDT             (1u << 6)
#define C_DIR_IN          (1u << 16)
#define C_SIA             (1u << 31)  /* isochronous: as soon as possible */

#define RING 64                       /* TRBs a ring, the last a link */
#define ISO_RING (4 * PAGE / 16)      /* an isochronous endpoint's: four pages of them, 1024 */

struct ring {
  volatile struct trb * t;
  unsigned long bus;
  int i, cycle, n;                    /* n: its TRBs, the link included */
};

/* a ring empty, as new */
static void ring_clear(struct ring * r, int n)
{
  memset((void *)r->t, 0, (size_t)n * sizeof *r->t);
  r->i = 0;
  r->cycle = 1;
  r->n = n;
  r->t[n - 1].param = r->bus;
  r->t[n - 1].status = 0;
  r->t[n - 1].control = TRB_TYPE(T_LINK) | C_TOGGLE;
  cache_clean((void *)r->t, (unsigned long)n * sizeof *r->t);
}

/* a ring's page (kept, if it has one), empty */
static int ring_init(struct ring * r)
{
  if (!r->t) r->t = dma(1, &r->bus);
  if (!r->t) return -1;
  ring_clear(r, RING);
  return 0;
}

/* a TRB on the ring (its cycle bit the ring's, written last): its bus
   address */
static unsigned long ring_put(struct ring * r, u64 param, unsigned int status,
                              unsigned int control)
{
  volatile struct trb * t = &r->t[r->i];
  unsigned long at = r->bus + (unsigned long)r->i * sizeof *t;
  t->param = param;
  t->status = status;
  __asm__ volatile ("" : : : "memory");
  t->control = (control & ~C_CYCLE) | (r->cycle ? C_CYCLE : 0);
  cache_clean(t, sizeof *t);
  if (++r->i == r->n - 1) {          /* the link: handed over, the cycle flips */
    volatile struct trb * l = &r->t[r->n - 1];
    l->control = (TRB_TYPE(T_LINK) | C_TOGGLE) | (r->cycle ? C_CYCLE : 0);
    cache_clean(l, sizeof *l);
    r->i = 0;
    r->cycle ^= 1;
  }
  return at;
}

/* the ring's next TRB, as Set TR Dequeue Pointer wants it */
static unsigned long ring_deq(struct ring * r)
{
  return (r->bus + (unsigned long)r->i * 16) | (unsigned long)r->cycle;
}

/* the event ring: one segment of a page (256 TRBs) */
#define EVENTS (PAGE / 16)
static volatile struct trb * ev;
static unsigned long ev_bus;
static int ev_i, ev_cycle = 1;

static struct ring cmd;

/* ---- a device's state here ---- */

#define MAXX 16                       /* slots used, at most */

struct xdev {
  int used, slot;
  struct dev * d;
  void * in_ctx, * out_ctx;           /* the input and the device contexts */
  unsigned long in_bus, out_bus;
  struct ring ep0;
  struct ring ring[32];               /* an endpoint's, by its DCI */
  int type[32];                       /* 0 none; 1 isochronous, 2 bulk or interrupt OUT, 3 interrupt IN */
  int ready[32];                      /* configured on the controller */
  unsigned char * buf[32];            /* an interrupt endpoint's: its report */
  unsigned long buf_bus[32];
  int len[32];                        /* its transfer's bytes */
  int unhurried[32];                  /* waits to begin asleep: the last one saw nothing soon */
};

static struct xdev xdevs[MAXX];
static u64 * dcbaa;
static struct usb_hc hc;
/* the controllers (a Pi 5's RP1: two DWC3s; a PC with Thunderbolt: its
   ports' and the chipset's), each its usb_hc; this file's
   state the selected one's (sel: swapped in at each call, all of them
   under usbd's one lock) */
#define MAXXHC 4
static struct usb_hc xhcs[MAXXHC];
static int nxhc, xcur;
#define HC (&xhcs[xcur])
static void sel(struct usb_hc * h);
static void sel_k(int k);

#define X(D) ((struct xdev *)(D)->x)

/* an endpoint's DCI: its number twice, plus one for IN (control: 1) */
static int dci_of(int addr)
{
  return (addr & 0xF) * 2 + ((addr & 0x80) ? 1 : 0);
}

/* the context at index i (0 the input control, then the slot, then the
   endpoints by DCI) of an input context; of a device context, from 0 */
static volatile unsigned int * ctx(void * base, int i)
{
  return (volatile unsigned int *)((unsigned char *)base + i * ctx_size);
}

/* the last endpoint context the device has (its slot context's entries) */
static int last_dci(struct xdev * x)
{
  int n = 1, i;
  for (i = 2; i < 32; i++) if (x->ready[i]) n = i;
  return n;
}

/* the slot's context (xHCI 6.2.2): its route, speed, entries, root port,
   its hub's TT; a hub's own fields */
static void slot_ctx(volatile unsigned int * c, struct dev * d, int entries)
{
  int tt_slot = d->tt_hub && d->tt_hub->x ? X(d->tt_hub)->slot : 0;
  c[0] = d->route | (unsigned int)d->speed << 20 | (unsigned int)entries << 27 |
         (d->hub_ports ? 1u << 26 : 0);
  c[1] = (unsigned int)d->port << 16 | (unsigned int)d->hub_ports << 24;
  c[2] = (unsigned int)tt_slot | (unsigned int)d->tt_port << 8 | (unsigned int)d->ttt << 16;
  c[3] = 0;
}

/* ---- events ---- */

struct event { u64 param; unsigned int status, control; };

static void handle_transfer(struct event * e);

/* the next event, if any: 1 */
static int next_event(struct event * out)
{
  volatile struct trb * t = &ev[ev_i];
  cache_drop(t, sizeof *t);
  if ((t->control & C_CYCLE) != (unsigned int)ev_cycle) return 0;
  out->param = t->param;
  out->status = t->status;
  out->control = t->control;
  if (++ev_i == EVENTS) { ev_i = 0; ev_cycle ^= 1; }
  w64(rt, ERDP, (ev_bus + (unsigned long)ev_i * 16) | (1u << 3));   /* EHB cleared */
  return 1;
}

/* an event that came while waiting for another: a transfer's served, a
   root port's change kept for the main loop (port_pending), never lost:
   a drive unplugged while usbd waits on it must still be seen gone */
static unsigned int port_pending;
/* a bulk transfer given up, its endpoint being stopped: its event, which
   comes before the command's, kept (its packet had come after all) */
static unsigned long stopped_at;                   /* its TRB, 0: none */
static struct event stopped;
static void other_event(struct event * e)
{
  if (stopped_at && TRB_GET_TYPE(e->control) == T_EV_TRANSFER && e->param == stopped_at) {
    stopped = *e;
    stopped_at = 0;
  }
  else if (TRB_GET_TYPE(e->control) == T_EV_TRANSFER) handle_transfer(e);
  else if (TRB_GET_TYPE(e->control) == T_EV_PORT) {
    int p = (int)(e->param >> 24 & 0xFF);
    if (p >= 1 && p <= 31) port_pending |= 1u << p;
  }
}

static void events(struct usb_hc * h)
{
  struct event e;
  int was = xcur;
  sel(h);
  while (next_event(&e)) other_event(&e);
  sel_k(was);                 /* (usb_nap's polling, amid another's work) */
}

/* the completion of the command at bus address [at] (other events served
   meanwhile): its completion code, its slot in *slot; -1 if none came */
static int wait_command(unsigned long at, int * slot)
{
  int ms;
  struct event e;
  for (ms = 0; ms < 2000; ) {
    if (!next_event(&e)) { mynos_sleep(1000); ms++; continue; }
    if (TRB_GET_TYPE(e.control) == T_EV_COMMAND && e.param == at) {
      if (slot) *slot = e.control >> 24;
      return e.status >> 24;
    }
    other_event(&e);
  }
  return -1;
}

static int command(u64 param, unsigned int status, unsigned int control, int * slot)
{
  unsigned long at = ring_put(&cmd, param, status, control);
  db[0] = 0;
  return wait_command(at, slot);
}

/* an endpoint's command: [type] with its DCI and the device's slot */
static int ep_command(struct xdev * x, int type, int dci, unsigned int more)
{
  return command(0, 0, TRB_TYPE(type) | (unsigned int)dci << 16 |
                 (unsigned int)x->slot << 24 | more, NULL);
}

/* the input context's contexts made the controller's */
static int configure(struct xdev * x)
{
  cache_clean(x->in_ctx, PAGE);
  return command(x->in_bus, 0, TRB_TYPE(T_CONFIGURE_EP) | (unsigned int)x->slot << 24, NULL);
}

static long long now_us(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

/* an event within SOON_US, looked for without sleeping: 1. A sleep of 1 ms
   is one or two ticks, and a stick answers 4 KB in half a millisecond: a
   read, three transfers (its command, data, status), took 10 ms, not 1
   (mynos-e8c3's ASUS: 1.5 MB/s where Linux reads 17). An endpoint that had
   nothing soon (a network adapter's IN, read until a frame comes) is
   waited for asleep the next 8 times: no processor kept busy for it */
#define SOON_US 2000
static int soon(struct xdev * x, int dci, struct event * e)
{
  long long end;
  if (x->unhurried[dci] > 0) { x->unhurried[dci]--; return 0; }
  for (end = now_us() + SOON_US; now_us() < end; sched_yield())
    if (next_event(e)) return 1;
  x->unhurried[dci] = 8;
  return 0;
}

/* the completion of a transfer on dev's endpoint [dci] (the last TRB:
   [at]) within [limit] ms: its completion code, -1 if none came */
static int wait_endpoint(struct dev * d, int dci, unsigned long at, int * residue, int limit)
{
  int ms;
  struct event e;
  for (ms = 0; ; ) {
    if (!next_event(&e) && !(ms == 0 && soon(X(d), dci, &e))) {
      if (ms++ >= limit) break;                    /* (a last look after the last sleep) */
      mynos_sleep(1000);
      continue;
    }
    if (TRB_GET_TYPE(e.control) == T_EV_TRANSFER && (int)(e.control >> 24) == X(d)->slot &&
        (int)((e.control >> 16) & 0x1F) == dci) {
      if (residue && e.param != at) *residue = e.status & 0xFFFFFF;
      /* a bulk transfer is one TRB: a short packet's residue is in its own
         event (endpoint 0's: in its data stage's, before the status's) */
      if (residue && e.param == at && dci != 1) *residue = e.status & 0xFFFFFF;
      if (e.param == at) return e.status >> 24;
      if ((e.status >> 24) != 1 && (e.status >> 24) != 13) return e.status >> 24;
      continue;                      /* (a short packet's event: the status's comes) */
    }
    other_event(&e);
    /* (its root port's connection gone meanwhile: no answer will come) */
    if (TRB_GET_TYPE(e.control) == T_EV_PORT && (int)(e.param >> 24 & 0xFF) == d->port &&
        !(R32(op, PORTSC(d->port)) & PS_CCS))
      return -1;
  }
  return -1;
}

/* a completion code as usbhc.h's: 0 done (a short packet too) */
static int status_of(int cc)
{
  return cc == 1 || cc == 13 ? USB_DONE : cc;
}

/* ---- isochronous streams (doc/decisions/usb.md, choice 4) ----

   An IN endpoint's packets, each a TRB with a buffer of its own (the
   TRB's place in the ring), about AHEAD_MS of them queued. An OUT
   endpoint's (a speaker's), OUT_AHEAD_MS of them: each the class
   driver's next packet, or an empty one when it has none (the device
   then plays silence; time does not slip). */

#define MAXSTREAM 4
#define AHEAD_MS 96
#define OUT_AHEAD_MS 24

struct xstream {
  int used, dci;
  int mps, burst;                     /* a transaction's bytes; transactions a packet, less one */
  struct stream * st;
  struct ring ring;
  unsigned char * buf;                /* ISO_RING buffers of ISO_MAX */
  unsigned long buf_bus;
  int tail, queued;                   /* the oldest TRB not completed, how many */
};
static struct xstream xstreams[MAXSTREAM];

#define XS(ST) ((struct xstream *)(ST)->x)

/* packets queued as far ahead as they should be, and at least MORE new ones */
static void iso_fill(struct stream * st, int more)
{
  struct xstream * xs = (sel(st->d->hc), XS(st));
  int want = ((st->out ? usb_out_ahead_ms(st, OUT_AHEAD_MS) : AHEAD_MS) * 8) >> st->interval;
  if (want < 2) want = 2;
  if (want < xs->queued + more) want = xs->queued + more;
  if (want > ISO_RING - 4) want = ISO_RING - 4;
  if (xs->queued >= want) return;
  if (st->out) {
    for (; xs->queued < want; xs->queued++) {
      int i = xs->ring.i, len = st->shm ? usb_iso_next(st, xs->buf + i * ISO_MAX) : -1;
      int pkts, tbc, tlbpc;
      if (len < 0) len = 0;                        /* (nothing to send: an empty packet) */
      pkts = len ? (len + xs->mps - 1) / xs->mps : 1;
      tbc = (pkts + xs->burst) / (xs->burst + 1) - 1;
      tlbpc = pkts - tbc * (xs->burst + 1) - 1;
      if (len) cache_clean(xs->buf + i * ISO_MAX, (unsigned long)len);
      ring_put(&xs->ring, xs->buf_bus + (unsigned long)i * ISO_MAX, (unsigned int)len,
               TRB_TYPE(T_ISOCH) | C_IOC | C_SIA | (unsigned int)tbc << 7 | (unsigned int)tlbpc << 16);
    }
    db[X(st->d)->slot] = (unsigned int)xs->dci;
    return;
  }
  /* (a packet of several transactions, a high-speed camera's: xHCI
     1.1's 4.11.2.3, its bursts less one (TBC) and its last burst's
     transactions less one (TLBPC)) */
  int pkts = (st->max + xs->mps - 1) / xs->mps;
  int tbc = (pkts + xs->burst) / (xs->burst + 1) - 1, tlbpc = pkts - tbc * (xs->burst + 1) - 1;
  for (; xs->queued < want; xs->queued++) {
    int i = xs->ring.i;
    cache_drop(xs->buf + i * ISO_MAX, st->max);
    ring_put(&xs->ring, xs->buf_bus + (unsigned long)i * ISO_MAX, (unsigned int)st->max,
             TRB_TYPE(T_ISOCH) | C_IOC | C_ISP | C_SIA | (unsigned int)tbc << 7 | (unsigned int)tlbpc << 16);
  }
  db[X(st->d)->slot] = (unsigned int)xs->dci;
}

static void iso_start(struct stream * st) { iso_fill(st, 0); }

/* an isochronous transfer's event. The controller says nothing of the
   packets it skipped: those before this one are lost */
static void stream_event(struct xstream * xs, struct event * e)
{
  struct stream * st = xs->st;
  int cc = e->status >> 24, i, len;
  if (!st->shm && !(st->fb_of && st->fb_of->shm)) return;
  /* the ring ran dry. This event may be an old one, behind the last
     packet's, which has filled the ring by now: nothing queued is thrown
     away (its events would come all the same, and be taken for others').
     A few packets more instead: their events tell of any skipped */
  if (cc == 14 || cc == 15) {
    mynos_log("usbd: port %s: a stream ran dry\n", st->d->loc);
    iso_fill(st, 8);
    return;
  }
  if (cc == 23 || e->param < xs->ring.bus) return;   /* missed: the next one tells which */
  i = (int)((e->param - xs->ring.bus) / 16);
  if (i >= ISO_RING - 1) return;
  while (xs->queued > 0) {
    int at = xs->tail;
    xs->tail = (xs->tail + 1) % (ISO_RING - 1);
    xs->queued--;
    if (st->out) usb_iso_sent(st, at == i && (cc == 1 || cc == 13));
    else if (at != i || (cc != 1 && cc != 13)) usb_iso_lost(st);
    else {
      len = st->max - (int)(e->status & 0xFFFFFF);
      cache_drop(xs->buf + at * ISO_MAX, st->max);
      usb_iso_packet(st, xs->buf + at * ISO_MAX, len);
    }
    if (at == i) break;
  }
  iso_start(st);
}

static int iso_open(struct stream * st, const unsigned char * e, const char ** why)
{
  struct dev * d = st->d;
  struct xdev * x = (sel(d->hc), X(d));
  struct xstream * xs;
  volatile unsigned int * c;
  int i, dci = dci_of(e[2]), cc;
  for (i = 0; i < MAXSTREAM && xstreams[i].used; i++) ;
  if (i == MAXSTREAM) { *why = "too many streams"; return -1; }
  xs = &xstreams[i];
  if (!xs->buf) xs->buf = dma(ISO_RING * ISO_MAX / PAGE, &xs->buf_bus);
  if (!xs->ring.t) xs->ring.t = dma(ISO_RING * 16 / PAGE, &xs->ring.bus);
  if (!xs->buf || !xs->ring.t) { *why = "no DMA memory"; return -1; }
  ring_clear(&xs->ring, ISO_RING);
  xs->st = st;
  xs->dci = dci;
  xs->mps = e[4] | (e[5] & 7) << 8;
  if (xs->mps < 1) xs->mps = 1;
  xs->burst = d->speed == 3 ? e[5] >> 3 & 3 : 0;
  xs->tail = xs->queued = 0;
  x->ready[dci] = 1;
  x->type[dci] = 1;
  memset(x->in_ctx, 0, PAGE);
  c = ctx(x->in_ctx, 0); c[1] = 1u | 1u << dci;
  slot_ctx(ctx(x->in_ctx, 1), d, last_dci(x));
  c = ctx(x->in_ctx, 1 + dci);        /* isochronous IN (5) or OUT (1): never tried again */
  c[0] = (unsigned int)st->interval << 16;
  c[1] = (st->out ? 1u : 5u) << 3 | (d->speed == 3 ? (unsigned int)(e[5] >> 3 & 3) << 8 : 0) |
         (unsigned int)(e[4] | (e[5] & 7) << 8) << 16;
  c[2] = (unsigned int)xs->ring.bus | 1;
  c[3] = high(xs->ring.bus);
  c[4] = (unsigned int)st->max | (unsigned int)st->max << 16;
  cc = configure(x);
  if (cc != 1) {
    x->ready[dci] = x->type[dci] = 0;
    mynos_log("usbd: port %s: its isochronous endpoint refused (%d)\n", d->loc, cc);
    *why = "the controller refused the endpoint (its bandwidth?)";
    return -1;
  }
  xs->used = 1;
  st->x = xs;
  return 0;
}

/* an endpoint taken out of the device's slot */
static void drop(struct xdev * x, int dci)
{
  volatile unsigned int * c;
  ep_command(x, T_STOP_EP, dci, 0);
  x->ready[dci] = x->type[dci] = 0;
  memset(x->in_ctx, 0, PAGE);
  c = ctx(x->in_ctx, 0); c[0] = 1u << dci; c[1] = 1;
  slot_ctx(ctx(x->in_ctx, 1), x->d, last_dci(x));
  configure(x);
}

static void iso_close(struct stream * st, int gone)
{
  struct xstream * xs = (sel(st->d->hc), XS(st));
  if (!xs) return;
  xs->used = 0;
  st->x = NULL;
  if (!gone && X(st->d)) drop(X(st->d), xs->dci);
}

/* ---- transfers' ends ---- */

static void handle_transfer(struct event * e)
{
  int slot = e->control >> 24, dci = (e->control >> 16) & 0x1F, i, cc = e->status >> 24;
  struct xdev * x = NULL;
  for (i = 0; i < MAXX; i++)
    if (xdevs[i].used && xdevs[i].slot == slot) x = &xdevs[i];
  if (!x || dci < 2) return;
  if (x->type[dci] == 1) {
    for (i = 0; i < MAXSTREAM; i++)
      if (xstreams[i].used && xstreams[i].dci == dci && xstreams[i].st->d == x->d) {
        stream_event(&xstreams[i], e);
        return;
      }
    return;
  }
  if (x->type[dci] != 3) return;      /* (a bulk transfer's: waited for) */
  cache_drop(x->buf[dci], x->len[dci]);
  usb_intr_done(x->d, dci / 2 | 0x80, status_of(cc), x->buf[dci],
                x->len[dci] - (int)(e->status & 0xFFFFFF));
}

/* ---- a device ---- */

static int max_packet0(int speed)
{
  switch (speed) {
  case 2: return 8;                  /* low speed */
  case 3: return 64;                 /* high */
  case 4: case 5: case 6: case 7: return 512;   /* super, at 5, 10 and 20 Gb/s */
  default: return 8;                 /* full: 8 to 64, read from its descriptor */
  }
}

/* the interval of an interrupt endpoint, as the slot's context wants it
   (2^n x 125 us): from its descriptor's bInterval */
static int ep_interval(int speed, int b)
{
  int n = 3;
  if (speed == 3 || USB_SUPER(speed)) return b >= 1 && b <= 16 ? b - 1 : 3;
  if (b < 1) b = 1;
  while ((1 << (n - 3)) * 2 <= b && n < 10) n++;
  return n;                          /* full and low speed: b ms */
}

static int address(struct dev * d)
{
  struct xdev * x;
  volatile unsigned int * c;
  int i, slot = 0, cc;
  sel(d->hc);
  for (i = 0; i < MAXX && xdevs[i].used; i++) ;
  if (i == MAXX) { mynos_log("usbd: port %s: too many devices\n", d->loc); return -1; }
  x = &xdevs[i];
  cc = command(0, 0, TRB_TYPE(T_ENABLE_SLOT), &slot);
  if (cc != 1 || slot <= 0 || slot > (int)max_slots) {
    mynos_log("usbd: port %s: no slot (%d)\n", d->loc, cc);
    return -1;
  }
  if (!x->in_ctx) x->in_ctx = dma(1, &x->in_bus);
  if (!x->out_ctx) x->out_ctx = dma(1, &x->out_bus);
  if (!x->in_ctx || !x->out_ctx || ring_init(&x->ep0) < 0) return -1;
  memset(x->in_ctx, 0, PAGE);
  memset(x->out_ctx, 0, PAGE);
  cache_clean(x->out_ctx, PAGE);
  memset(x->ready, 0, sizeof x->ready);
  memset(x->type, 0, sizeof x->type);
  x->used = 1;
  x->slot = slot;
  x->d = d;
  d->x = x;
  dcbaa[slot] = x->out_bus;
  cache_clean(&dcbaa[slot], 8);
  /* the input context: add the slot and endpoint 0 */
  c = ctx(x->in_ctx, 0); c[1] = 0x3;
  slot_ctx(ctx(x->in_ctx, 1), d, 1);
  c = ctx(x->in_ctx, 2);              /* endpoint 0: control, its first TRB */
  c[1] = 3u << 1 | 4u << 3 | (unsigned int)max_packet0(d->speed) << 16;
  c[2] = (unsigned int)x->ep0.bus | 1;
  c[3] = high(x->ep0.bus);
  c[4] = 8;
  cache_clean(x->in_ctx, PAGE);
  /* a transaction error (4: the device did not answer its SET_ADDRESS)
     on a root port: the port reset again and the command again, as
     Linux's hub_port_init does (its slot stays enabled: xHCI 4.6.5) */
  for (i = 0; ; i++) {
    cc = command(x->in_bus, 0, TRB_TYPE(T_ADDRESS_DEVICE) | (unsigned int)slot << 24, NULL);
    if (cc == 1) break;
    if (d->hub || cc != 4 || i == 2) {
      mynos_log("usbd: port %s: no address (%d, port %08x)\n", d->loc, cc,
                d->hub ? 0u : R32(op, PORTSC(d->port)));
      return -1;
    }
    mynos_log("usbd: port %s: no address (%d, port %08x): reset, again\n", d->loc, cc,
              R32(op, PORTSC(d->port)));
    R32(op, PORTSC(d->port)) = PS_PP | PS_PR;
    for (cc = 0; cc < 500 && !(R32(op, PORTSC(d->port)) & PS_PRC); cc++) usb_nap(1000);
    R32(op, PORTSC(d->port)) = PS_PP | (R32(op, PORTSC(d->port)) & PS_CHANGES);
    usb_nap(50000);
  }
  return 0;
}

/* a full-speed device's endpoint 0: its size, from its descriptor */
static void ep0_size(struct dev * d, int mps)
{
  struct xdev * x = (sel(d->hc), X(d));
  volatile unsigned int * c;
  if (mps == max_packet0(d->speed)) return;
  c = ctx(x->in_ctx, 0); c[0] = 0; c[1] = 0x2;
  c = ctx(x->in_ctx, 2); c[1] = (c[1] & 0xFFFF) | (unsigned int)mps << 16;
  cache_clean(x->in_ctx, PAGE);
  command(x->in_bus, 0, TRB_TYPE(T_EVALUATE_CTX) | (unsigned int)x->slot << 24, NULL);
}

/* a device gone: its slot disabled */
static void forget(struct dev * d)
{
  struct xdev * x = (sel(d->hc), X(d));
  int i;
  if (!x) return;
  for (i = 0; i < MAXSTREAM; i++)
    if (xstreams[i].used && xstreams[i].st->d == d) iso_close(xstreams[i].st, 1);
  if (x->slot) {
    command(0, 0, TRB_TYPE(T_DISABLE_SLOT) | (unsigned int)x->slot << 24, NULL);
    dcbaa[x->slot] = 0;
    cache_clean(&dcbaa[x->slot], 8);
  }
  x->slot = 0;
  x->used = 0;
  d->x = NULL;
}

/* ---- control transfers ---- */

static unsigned char * ctl_dma;      /* a page for the data stage */
static unsigned long ctl_bus;

/* endpoint 0 halted by a request the device refused (a stall) or that
   failed: reset, its ring's dequeue moved past it (the device's side
   clears with the next setup) */
static void ep0_recover(struct xdev * x)
{
  cache_drop(x->out_ctx, PAGE);
  if ((ctx(x->out_ctx, 1)[0] & 7) != 2) return;                 /* not Halted */
  ep_command(x, T_RESET_EP, 1, 0);
  command(ring_deq(&x->ep0), 0, TRB_TYPE(T_SET_TR_DEQ) | 1u << 16 |
          (unsigned int)x->slot << 24, NULL);
}

static int control(struct dev * d, int type, int req, int value, int index, int length,
                   unsigned char * buf)
{
  struct xdev * x = (sel(d->hc), X(d));
  u64 setup = (u64)(type & 0xFF) | (u64)(req & 0xFF) << 8 | (u64)(value & 0xFFFF) << 16 |
              (u64)(index & 0xFFFF) << 32 | (u64)(length & 0xFFFF) << 48;
  int in = (type & 0x80) != 0, cc, residue = 0;
  unsigned long at;
  if (!x || length < 0 || length > PAGE) return -1;
  /* transfer type: 3 IN data, 2 OUT data, 0 none */
  ring_put(&x->ep0, setup, 8, TRB_TYPE(T_SETUP) | C_IDT |
           ((length ? (in ? 3u : 2u) : 0u) << 16));
  if (length) {
    if (in) cache_drop(ctl_dma, length);
    else { memcpy(ctl_dma, buf, length); cache_clean(ctl_dma, length); }
    ring_put(&x->ep0, ctl_bus, (unsigned int)length, TRB_TYPE(T_DATA) | C_ISP |
             (in ? C_DIR_IN : 0));
  }
  at = ring_put(&x->ep0, 0, 0, TRB_TYPE(T_STATUS) | C_IOC |
                ((length && in) ? 0 : C_DIR_IN));
  db[x->slot] = 1;
  cc = wait_endpoint(d, 1, at, &residue, 2000);
  if (cc != 1 && cc != 13) {          /* not success, nor a short packet */
    ep0_recover(x);
    return -1;
  }
  if (length && in) {
    cache_drop(ctl_dma, length);
    memcpy(buf, ctl_dma, length - residue);
  }
  return length - residue;
}

/* ---- interrupt and bulk endpoints ---- */

static int open_ep(struct dev * d, const unsigned char * e, int burst, int drop_it)
{
  struct xdev * x = (sel(d->hc), X(d));
  int dci = dci_of(e[2]), mps = e[4] | (e[5] & 7) << 8, bulk = (e[3] & 3) == 2, cc;
  int waited = usb_waited(e);
  struct ring * r;
  volatile unsigned int * c;
  if (!x) return -1;
  r = &x->ring[dci];
  if (ring_init(r) < 0) return -1;
  if (!bulk && (mps < 1 || mps > PAGE)) return -1;
  if (!waited) {
    if (!x->buf[dci]) x->buf[dci] = dma(1, &x->buf_bus[dci]);
    if (!x->buf[dci]) return -1;
    x->len[dci] = mps;
  }
  x->ready[dci] = 1;
  x->type[dci] = waited ? 2 : 3;
  memset(x->in_ctx, 0, PAGE);
  c = ctx(x->in_ctx, 0); c[0] = drop_it ? 1u << dci : 0; c[1] = 1u | 1u << dci;
  slot_ctx(ctx(x->in_ctx, 1), d, last_dci(x));
  c = ctx(x->in_ctx, 1 + dci);
  if (bulk) {                         /* bulk OUT (2) or IN (6) */
    c[0] = 0;
    c[1] = 3u << 1 | ((e[2] & 0x80) ? 6u : 2u) << 3 | (unsigned int)burst << 8 |
           (unsigned int)mps << 16;
    c[4] = 3072;                      /* the average TRB's length (xHCI 4.14.1.1) */
  } else {                            /* interrupt OUT (3) or IN (7), its interval */
    c[0] = (unsigned int)ep_interval(d->speed, e[6]) << 16;
    c[1] = 3u << 1 | ((e[2] & 0x80) ? 7u : 3u) << 3 | (unsigned int)mps << 16;
    c[4] = (unsigned int)mps | (unsigned int)mps << 16;
  }
  c[2] = (unsigned int)r->bus | 1;
  c[3] = high(r->bus);
  cc = configure(x);
  if (cc != 1) {
    x->ready[dci] = x->type[dci] = 0;
    mynos_log("usbd: port %s: endpoint %02x refused (%d)\n", d->loc, e[2], cc);
    return -1;
  }
  return 0;
}

/* a bulk endpoint: configured again at its next use (a new setting or
   configuration); another: taken out of the slot */
static void close_ep(struct dev * d, int addr)
{
  struct xdev * x = (sel(d->hc), X(d));
  int dci = dci_of(addr);
  if (!x || !x->ready[dci]) return;
  if (x->type[dci] == 2) { x->ready[dci] = 0; return; }
  drop(x, dci);
}

static void recover(struct dev * d, int addr, int status)
{
  struct xdev * x = (sel(d->hc), X(d));
  int dci = dci_of(addr);
  if (!x) return;
  cache_drop(x->out_ctx, PAGE);
  if ((ctx(x->out_ctx, dci)[0] & 7) != 2) return;              /* not Halted */
  ep_command(x, T_RESET_EP, dci, status == USB_STALLED ? 0 : 1u << 9);   /* TSP: the toggle kept */
  command(ring_deq(&x->ring[dci]), 0, TRB_TYPE(T_SET_TR_DEQ) | (unsigned int)dci << 16 |
          (unsigned int)x->slot << 24, NULL);
}

static int intr(struct dev * d, int addr, int len)
{
  struct xdev * x = (sel(d->hc), X(d));
  int dci = dci_of(addr);
  if (!x || x->type[dci] != 3) return -1;
  if (len > 0 && len <= PAGE) x->len[dci] = len;
  cache_drop(x->buf[dci], x->len[dci]);
  ring_put(&x->ring[dci], x->buf_bus[dci], (unsigned int)x->len[dci],
           TRB_TYPE(T_NORMAL) | C_IOC | C_ISP);
  db[x->slot] = (unsigned int)dci;
  return 0;
}

/* bulk transfers: one at a time, into a buffer of 64 KB that starts on a
   64 KB boundary (a TRB's buffer must not cross one: xHCI 4.11.7.1), so
   each transfer is a single Normal TRB */
static unsigned char * bulk_dma;
static unsigned long bulk_bus;

/* the endpoint made new on both sides: the controller's (halted, or a
   transfer left in it: stopped, then dropped and added, its sequence
   from 0) and the device's (CLEAR_FEATURE ENDPOINT_HALT) */
static int clear(struct dev * d, const unsigned char * e, int burst)
{
  struct xdev * x = (sel(d->hc), X(d));
  int dci = dci_of(e[2]), state;
  unsigned char none[1];
  if (!x) return -1;
  cache_drop(x->out_ctx, PAGE);
  state = ctx(x->out_ctx, dci)[0] & 7;
  if (state == 2) ep_command(x, T_RESET_EP, dci, 0);           /* halted */
  else if (state == 1) ep_command(x, T_STOP_EP, dci, 0);       /* running */
  if (open_ep(d, e, burst, 1) < 0) return -1;
  return control(d, 0x02, 1, 0, e[2], 0, none) < 0 ? -1 : 0;
}

static int bulk(struct dev * d, int addr, const unsigned char * e, int burst,
                unsigned char * buf, int len, int limit, const char ** why)
{
  struct xdev * x = (sel(d->hc), X(d));
  int dci = dci_of(addr), cc, residue = 0, in = (addr & 0x80) != 0;
  unsigned long at;
  if (!x) { *why = "the device went"; return -1; }
  if (len < 0 || len > BULK_MAX) { *why = "at most 64 KB"; return -1; }
  if (!bulk_dma) {                    /* 128 KB, its first 64 KB boundary on */
    unsigned long bus;
    unsigned char * p = dma(32, &bus);
    if (!p) { *why = "no DMA memory"; return -1; }
    bulk_bus = (bus + BULK_MAX - 1) & ~(unsigned long)(BULK_MAX - 1);
    bulk_dma = p + (bulk_bus - bus);
  }
  if (!x->ready[dci] && open_ep(d, e, burst, 0) < 0) {
    *why = "the controller refused the endpoint";
    return -1;
  }
  if (in) cache_drop(bulk_dma, len);
  else { memcpy(bulk_dma, buf, len); cache_clean(bulk_dma, len); }
  at = ring_put(&x->ring[dci], bulk_bus, (unsigned int)(len & 0x1FFFF),
                TRB_TYPE(T_NORMAL) | C_IOC | (in ? C_ISP : 0));
  db[x->slot] = (unsigned int)dci;
  cc = wait_endpoint(d, dci, at, &residue, limit);
  if (cc == 1 || cc == 13) {
    if (in) { cache_drop(bulk_dma, len); memcpy(buf, bulk_dma, len - residue); }
    return len - residue;
  }
  /* an IN transfer that saw nothing in its time (a network adapter's: no
     frame came, mynos-gx3x.3): the endpoint stopped and its ring's
     dequeue moved past the transfer, the device left as it is (its
     toggle kept: a clear would lose its frames), nothing said; what came
     as it stopped, returned: all of it (1, 13), or the packets of a
     longer read (26, Stopped: the residue says how many bytes did not) */
  if (cc < 0 && in && (R32(op, PORTSC(d->port)) & PS_CCS)) {   /* (still connected) */
    stopped_at = at;
    ep_command(x, T_STOP_EP, dci, 0);
    if (!stopped_at) { cc = (int)(stopped.status >> 24); residue = (int)(stopped.status & 0xFFFFFF); }
    else { stopped_at = 0; cc = wait_endpoint(d, dci, at, &residue, 5); }
    if (cc != 1 && cc != 13 && cc != 26) residue = len;
    if (cc == 1 || cc == 13) {
      cache_drop(bulk_dma, len);
      memcpy(buf, bulk_dma, len - residue);
      return len - residue;
    }
    command(ring_deq(&x->ring[dci]), 0, TRB_TYPE(T_SET_TR_DEQ) | (unsigned int)dci << 16 |
            (unsigned int)x->slot << 24, NULL);
    if (residue >= 0 && residue < len) {
      cache_drop(bulk_dma, len);
      memcpy(buf, bulk_dma, len - residue);
      return len - residue;
    }
    *why = "timed out";
    return -1;
  }
  /* a stall (6), a failure, or no answer: the endpoint anew, both sides */
  *why = cc == 6 ? "stalled" : cc < 0 ? "timed out" : "failed";
  if (cc != 6) mynos_log("usbd: port %s: bulk %02x %s (%d)\n", d->loc, addr, *why, cc);
  if (clear(d, e, burst) < 0) *why = cc == 6 ? "stalled, and not cleared" : "failed, and not cleared";
  if (cc < 0) {                       /* (the stopped transfer's event, if late) */
    struct event ev2;
    while (next_event(&ev2)) other_event(&ev2);
  }
  return -1;
}

/* ---- root ports ---- */

/* a root port's device: the port reset (a USB 2 port's; a USB 3 one's
   is enabled by itself), its speed */
static void port_scan(int n)
{
  unsigned int v = R32(op, PORTSC(n)), keep = PS_PP;
  int ms;
  if (!(v & PS_CCS)) return;
  if (!(v & PS_PED)) {
    R32(op, PORTSC(n)) = keep | PS_PR;
    for (ms = 0; ms < 500 && !(R32(op, PORTSC(n)) & PS_PRC); ms++) usb_nap(1000);
  }
  v = R32(op, PORTSC(n));
  R32(op, PORTSC(n)) = keep | (v & PS_CHANGES);     /* the changes acknowledged */
  if (!(v & PS_PED)) {
    mynos_log("usbd: port %d: not enabled (%08x)\n", n, v);
    return;
  }
  usb_nap(20000);             /* the device's recovery after the reset */
  usb_attach(HC, n, 0, PS_SPEED(v), NULL, 0);
}

/* a root port's change (mynos-e35k.2, .15): the device there gone when
   its connection is (unplugged, or reset by itself: a USB drive on a
   Pi 400 when a hub plugged in elsewhere dips the power); a USB 3 link
   left inactive (SS.Inactive, or compliance) warm reset, after which its
   device connects again; a connection with nothing attached: attached */
static void root_port_change(int p, unsigned int v)
{
  int attached = 0, ms;
  struct dev * d = usb_root_device(HC, p);
  if (d) {
    if (!(v & PS_CCS) || (v & (1u << 17))) usb_detach(d);    /* (CSC: a new connection) */
    else attached = 1;
  }
  if (PS_PLS(v) == 6 || PS_PLS(v) == 10) {
    mynos_log("usbd: port %d: its USB 3 link inactive: a warm reset\n", p);
    R32(op, PORTSC(p)) = PS_PP | PS_WPR;
    for (ms = 0; ms < 500 && !(R32(op, PORTSC(p)) & (PS_WRC | PS_PRC)); ms++) usb_nap(1000);
    v = R32(op, PORTSC(p));
    R32(op, PORTSC(p)) = PS_PP | (v & PS_CHANGES);
  }
  if ((v & PS_CCS) && !attached) {
    usb_nap(100000);                  /* (the connection settled) */
    port_scan(p);
  }
}

/* the root ports as the controller sees them (mynos-gx3x.2): each one's
   PORTSC (bit 0 a connection, 1 enabled, 9 powered, 5-8 the link's
   state, 10-13 the speed), eight a line; at start, the protocol of each
   range of ports too (its Supported Protocol capability, ID 2). For a
   port where nothing appears: the Y11's USB-C hub said nothing (12-11) */
static void say_ports(const char * when)
{
  char line[200];
  int n, k;
  for (n = 1; n <= (int)max_ports; ) {
    k = snprintf(line, sizeof line, "usbd: ports %s:", when);
    for (; n <= (int)max_ports && k < (int)sizeof line - 16; n++) {
      k += snprintf(line + k, sizeof line - k, " %d:%08x", n, R32(op, PORTSC(n)));
      if (n % 8 == 0) { n++; break; }
    }
    mynos_log("%s\n", line);
  }
  if (strcmp(when, "at start")) return;
  {
    unsigned int off = (R32(mmio, HCCPARAMS1) >> 16) << 2, guard = 0, next;
    while (off && off + 12 <= mmio_len && ++guard <= 64) {
      volatile unsigned int * cap = (volatile unsigned int *)(mmio + off);
      if ((cap[0] & 0xFF) == 2 && ((cap[2] >> 8) & 0xFF))
        mynos_log("usbd: USB %x.%x on ports %u-%u\n", cap[0] >> 24, (cap[0] >> 20) & 0xF,
                  cap[2] & 0xFF, (cap[2] & 0xFF) + ((cap[2] >> 8) & 0xFF) - 1);
      next = ((cap[0] >> 8) & 0xFF) << 2;
      off = next ? off + next : 0;
    }
  }
}

static long seconds_now(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec;
}

/* (each controller's, swapped by XSTATE: a Pi 5's two RP1 DWC3s) */
static int ports_scanned;              /* (its root ports seen once) */
static int ports_said_later;           /* (its ports logged again after 20 s) */
static long ports_started;
static void ports(struct usb_hc * h)
{
  int n;
  sel(h);
  if (!ports_scanned) {
    ports_scanned = 1;
    say_ports("at start");
    ports_started = seconds_now();
    for (n = 1; n <= (int)max_ports; n++) port_scan(n);
    return;
  }
  if (!ports_said_later && seconds_now() - ports_started >= 20) {   /* (a slow link, a late hub) */
    ports_said_later = 1;
    say_ports("after 20 s");
  }
  while (port_pending) {                           /* the root ports that changed */
    int p;
    for (p = 1; p < 32 && !(port_pending & (1u << p)); p++) ;
    port_pending &= ~(1u << p);
    if (p <= (int)max_ports) {
      unsigned int v = R32(op, PORTSC(p));
      if (v & PS_CHANGES) {
        mynos_log("usbd: port %d: changed (%08x)\n", p, v);
        R32(op, PORTSC(p)) = PS_PP | (v & PS_CHANGES);
        root_port_change(p, v);
      }
    }
  }
}

/* ---- the controller ---- */

/* an xHCI, the one after the first [skip]: on any bus, device and
   function (a PC's may be anywhere: mynos-gx3x.2; a Pi 4's on bus 1) */
static int find_xhci(int skip, int * bus_out, int * dev_out, int * fn_out)
{
  int bus, dev, fn;
#if defined __x86_64__ || defined __i386__
  const int buses = 256, fns = 8;
#else
  const int buses = 2, fns = 1;           /* (a Pi 4's PCIe: no reads where nothing is) */
#endif
  for (bus = 0; bus < buses; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < fns; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0), class;
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        class = pci_read32(bus, dev, fn, 8) >> 8;
        if (class == 0x0C0330 && skip-- == 0) { *bus_out = bus; *dev_out = dev; *fn_out = fn; return 0; }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* one function */
      }
  return -1;
}

/* the controller taken from the firmware (xHCI 4.22.1: its extended
   capability USB Legacy Support, ID 1): the OS's semaphore set, the
   BIOS's waited for (a second at most), the firmware's SMIs off. A PC's
   firmware keeps the keyboard so (its PS/2 emulation); a Pi's has none */
static void take_from_firmware(void)
{
  unsigned int off = (R32(mmio, HCCPARAMS1) >> 16) << 2, ms, n = 0;
  while (off) {
    if (off + 8 > mmio_len || ++n > 64) {         /* (a controller's nonsense) */
      mynos_log("usbd: its capabilities run off at %x\n", off);
      return;
    }
    volatile unsigned int * cap = (volatile unsigned int *)(mmio + off);
    unsigned int next = ((cap[0] >> 8) & 0xFF) << 2;
    if ((cap[0] & 0xFF) == 1) {
      if (cap[0] & (1u << 16)) {
        cap[0] |= 1u << 24;                       /* the OS's */
        for (ms = 0; ms < 1000 && (cap[0] & (1u << 16)); ms++) mynos_sleep(1000);
        mynos_log("usbd: the controller %s the firmware\n",
                  (cap[0] & (1u << 16)) ? "not given up by" : "taken from");
      }
      cap[1] = (cap[1] & ~0xE011u) | 0xE0000000u;   /* SMIs off, their status cleared */
      return;
    }
    off = next ? off + next : 0;
  }
}

static int start_at(unsigned long bar, int dwc3);

static int start(int bus, int dev, int fn)
{
  unsigned long bar = pci_read32(bus, dev, fn, 0x10);
  if ((bar & 6) == 4) {
    u64 all = bar | (u64)pci_read32(bus, dev, fn, 0x14) << 32;
    bar = (unsigned long)all;
    if (bar != all) {                 /* (the i386: no way to map it) */
      mynos_log("usbd: the xHCI is above 4 GB, at %x%08x: out of reach here\n", high(all), (unsigned int)all);
      return -1;
    }
  }
  bar = pci_cpu_address(bar & ~0xFUL);  /* (a Pi 4's: through its PCIe's window) */
  pci_write32(bus, dev, fn, 4, pci_read32(bus, dev, fn, 4) | 0x6);  /* memory, bus master */
  return start_at(bar, 0);
}

/* a DWC3 (Synopsys's, a Pi 5's RP1's): its global registers past the
   xHCI's; GCTL's port capability direction, host (1); GSTS's current
   mode (bits 0-1: 0 device, 1 host); GSNPSID, the core's id */
#define DWC3_GCTL    0xC110
#define DWC3_GSTS    0xC118
#define DWC3_GSNPSID 0xC120
#define DWC3_GUSB2PHYCFG  0xC200
#define DWC3_GUSB3PIPECTL 0xC2C0
#define DWC3_GTXTHRCFG 0xC108
#define DWC3_GUCTL1  0xC11C
#define DWC3_GUCTL2  0xC19C
#define DWC3_CORESOFTRESET (1u << 11)
#define DWC3_PHYSOFTRST    (1u << 31)

/* what the RP1's controllers said: repeated after the boot's messages
   when none started (a Pi 500 without its serial port: its screen) */
static char rp1_said[1536];
static int rp1_n;

/* an xHCI's capability registers, believable: their length, version */
static int xhci_believable(void)
{
  unsigned int caplen = mmio[CAPLENGTH], v = R32(mmio, 0) >> 16;
  return caplen >= 0x20 && !(caplen & 3) &&
         (v == 0x0090 || v == 0x0095 || v == 0x0096 || v == 0x0100 || v == 0x0110 || v == 0x0120);
}

/* a DWC3's state, kept (rp1_said) and logged */
static void dwc3_said(unsigned long bar, const char * when)
{
  int k = snprintf(rp1_said + rp1_n, sizeof rp1_said - (unsigned long)rp1_n,
                   "usbd: DWC3 %lx %s: id %08x GCTL %08x GSTS %08x xHCI %08x %08x %08x"
                   " USB2PHY %08x GUCTL1 %08x\n",
                   bar, when, R32(mmio, DWC3_GSNPSID), R32(mmio, DWC3_GCTL),
                   R32(mmio, DWC3_GSTS), R32(mmio, 0), R32(mmio, HCSPARAMS1),
                   R32(mmio, HCCPARAMS1), R32(mmio, DWC3_GUSB2PHYCFG), R32(mmio, DWC3_GUCTL1));
  if (k > 0 && k < (int)(sizeof rp1_said) - rp1_n) {
    mynos_log("%s", rp1_said + rp1_n);
    rp1_n += k;
  }
}

/* a DWC3 to host: GCTL's port capability direction; if its xHCI does
   not answer then, Linux's older reset (dwc3_core_reset): the core held,
   both PHYs reset and let go, the core let go, host again */
/* the RP1's DWC3s as Linux's dwc3 core.c sets them from rp1.dtsi's
   quirks (a DWC_usb3 3.30b): USB 2's and 3's park modes off, the
   full-speed NAKs' enhancement (GUCTL1: bits 15-17, 19; without them a
   full-speed keyboard's Address Device ended in a transaction error),
   USB 3's receiver detection off in P3 (GUSB3PIPECTL 28), the transmit
   threshold (GTXTHRCFG: 2 packets, bursts of 8), the port reset's
   active bit later (GUCTL2 14, from 3.10a) */
static void dwc3_quirks(volatile unsigned char * g)
{
  R32(g, DWC3_GUCTL1) |= 1u << 19 | 1u << 17 | 1u << 16 | 1u << 15;
  R32(g, DWC3_GUSB3PIPECTL) |= 1u << 28;
  R32(g, DWC3_GTXTHRCFG) = (R32(g, DWC3_GTXTHRCFG) & ~(0xFu << 24 | 0xFFu << 16)) |
                           1u << 29 | 2u << 24 | 8u << 16;
  R32(g, DWC3_GUCTL2) |= 1u << 14;
}

static void dwc3_host(unsigned long bar)
{
  volatile unsigned char * g = mmio;
  dwc3_said(bar, "found");
  R32(g, DWC3_GCTL) = (R32(g, DWC3_GCTL) & ~(3u << 12)) | (1u << 12);
  mynos_sleep(20000);
  dwc3_said(bar, "host");
  if (xhci_believable()) { dwc3_quirks(g); return; }
  R32(g, DWC3_GCTL) |= DWC3_CORESOFTRESET;
  R32(g, DWC3_GUSB3PIPECTL) |= DWC3_PHYSOFTRST;
  R32(g, DWC3_GUSB2PHYCFG) |= DWC3_PHYSOFTRST;
  mynos_sleep(100000);
  R32(g, DWC3_GUSB3PIPECTL) &= ~DWC3_PHYSOFTRST;
  R32(g, DWC3_GUSB2PHYCFG) &= ~DWC3_PHYSOFTRST;
  mynos_sleep(100000);
  R32(g, DWC3_GCTL) &= ~DWC3_CORESOFTRESET;
  R32(g, DWC3_GCTL) = (R32(g, DWC3_GCTL) & ~(3u << 12)) | (1u << 12);
  mynos_sleep(20000);
  dwc3_quirks(g);
  dwc3_said(bar, "reset");
}

/* the controller at [bar] (physical), started */
static int start_at(unsigned long bar, int dwc3)
{
  unsigned long dcbaa_bus, erst_bus;
  u64 * erst;
  unsigned int caplen, scratch, i, ms;
  mmio_len = (dwc3 ? 64 : 16) * 4096UL;
  mmio = mynos_mapPhysical(bar, mmio_len / 4096);
  if (!mmio) { mynos_log("usbd: cannot map the controller at %lx\n", bar); return -1; }
  if (dwc3) dwc3_host(bar);
  /* an xHCI there: its capabilities' length and version believable */
  if (!xhci_believable()) {
    mynos_log("usbd: no xHCI answers at %lx (%08x)\n", bar, R32(mmio, 0));
    return -1;
  }
  take_from_firmware();
  caplen = mmio[CAPLENGTH];
  op = (volatile unsigned int *)(mmio + caplen);
  rt = (volatile unsigned int *)(mmio + (R32(mmio, RTSOFF) & ~0x1Fu));
  db = (volatile unsigned int *)(mmio + (R32(mmio, DBOFF) & ~0x3u));
  max_slots = R32(mmio, HCSPARAMS1) & 0xFF;
  max_ports = R32(mmio, HCSPARAMS1) >> 24;
  ctx_size = (R32(mmio, HCCPARAMS1) & 4) ? 64 : 32;
  scratch = (R32(mmio, HCSPARAMS2) >> 27 & 0x1F) | (R32(mmio, HCSPARAMS2) >> 21 & 0x1F) << 5;
  if (max_slots > MAXX) max_slots = MAXX;
  /* stopped, reset */
  R32(op, USBCMD) &= ~CMD_RS;
  for (ms = 0; ms < 100 && !(R32(op, USBSTS) & STS_HCH); ms++) mynos_sleep(1000);
  R32(op, USBCMD) |= CMD_HCRST;
  for (ms = 0; ms < 1000 && (R32(op, USBCMD) & CMD_HCRST); ms++) mynos_sleep(1000);
  for (ms = 0; ms < 1000 && (R32(op, USBSTS) & STS_CNR); ms++) mynos_sleep(1000);
  if (R32(op, USBSTS) & STS_CNR) { mynos_log("usbd: the controller is not ready\n"); return -1; }
  /* the ports' power ours (HCCPARAMS1's PPC): off after the reset until
     PP is set (xHCI 4.19.4; a PC's ports may be such) */
  if (R32(mmio, HCCPARAMS1) & 8) {
    for (i = 1; i <= max_ports; i++) R32(op, PORTSC(i)) = PS_PP;
    mynos_sleep(20000);
  }
  R32(op, CONFIG) = max_slots;
  /* the device context base array (entry 0: the scratchpad's array) */
  dcbaa = dma(1, &dcbaa_bus);
  if (!dcbaa) return -1;
  if (scratch) {
    unsigned long arr_bus, pg_bus;
    u64 * arr = dma(1, &arr_bus);
    if (!arr || scratch > 256) return -1;
    for (i = 0; i < scratch; i++) {
      if (!dma(1, &pg_bus)) return -1;
      arr[i] = pg_bus;
    }
    cache_clean(arr, PAGE);
    dcbaa[0] = arr_bus;
  }
  cache_clean(dcbaa, PAGE);
  w64(op, DCBAAP, dcbaa_bus);
  /* the command ring */
  if (ring_init(&cmd) < 0) return -1;
  w64(op, CRCR, cmd.bus | 1);
  /* the event ring: its segment table (one), interrupter 0 */
  ev = dma(1, &ev_bus);
  erst = dma(1, &erst_bus);
  if (!ev || !erst) return -1;
  erst[0] = ev_bus;
  erst[1] = EVENTS;
  cache_clean(erst, 16);
  R32(rt, ERSTSZ) = 1;
  w64(rt, ERDP, ev_bus);
  w64(rt, ERSTBA, erst_bus);
  R32(rt, IMAN) = 0x3;                /* (polled: its pending bit cleared) */
  ctl_dma = dma(1, &ctl_bus);
  if (!ctl_dma) return -1;
  R32(op, USBCMD) |= CMD_RS;
  for (ms = 0; ms < 100 && (R32(op, USBSTS) & STS_HCH); ms++) mynos_sleep(1000);
  mynos_log("usbd: xHCI %x.%02x, %u ports, %u slots%s%s\n", R32(mmio, 0) >> 24,
            (R32(mmio, 0) >> 16) & 0xFF, max_ports, max_slots,
            ctx_size == 64 ? ", 64-byte contexts" : "",
            (R32(mmio, HCCPARAMS1) & 8) ? ", the ports' power ours" : "");
  return 0;
}

static struct usb_hc hc = {
  .name = "xHCI",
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

/* ---- more than one controller ---- */

/* this file's state, one controller's: kept while another is selected */
#define XSTATE(F) F(mmio) F(mmio_len) F(op) F(rt) F(db) F(max_slots) F(max_ports) \
  F(ctx_size) F(ev) F(ev_bus) F(ev_i) F(ev_cycle) F(cmd) F(xdevs) F(dcbaa) F(port_pending) \
  F(xstreams) F(ctl_dma) F(ctl_bus) F(bulk_dma) F(bulk_bus) F(ports_scanned) \
  F(ports_said_later) F(ports_started)
#define X_DECL(N) __typeof__(N) N;
#define X_SAVE(N) memcpy(&xsaved[xcur].N, (const void *)&N, sizeof N);
#define X_LOAD(N) memcpy((void *)&N, &xsaved[k].N, sizeof N);
struct xstate { XSTATE(X_DECL) };
static struct xstate xsaved[MAXXHC];

static void sel_k(int k)
{
  if (k == xcur) return;
  XSTATE(X_SAVE)
  xcur = k;
  XSTATE(X_LOAD)
}

static void sel(struct usb_hc * h)
{
  int k = (int)(h - xhcs);
  if (k >= 0 && k < nxhc) sel_k(k);
}

/* a new controller's: this file's state as at its start, selected */
static void fresh(int k)
{
  if (k != xcur) {
    XSTATE(X_SAVE)
    xcur = k;
  }
  memset(&xsaved[k], 0, sizeof xsaved[k]);
  xsaved[k].ev_cycle = 1;
  XSTATE(X_LOAD)
}

/* the xHCIs, started: each call the next, NULL when there are no more.
   A PC's: all of them on PCI, up to MAXXHC (a laptop with Thunderbolt has
   that port's before the chipset's, which has the rest). A Pi 5's: the
   RP1's two DWC3s (its ports, the Pi 500's keyboard), where the firmware
   puts them (pciex4_reset=0), else where Linux does */
struct usb_hc * xhci_find(void)
{
  static int found, given;
  int bus, dev, fn, i;
  if (found) return given < nxhc ? &xhcs[given++] : NULL;
  found = 1;
#ifdef __aarch64__
  if (mynos_piDevices() & MYNOS_PI_RP1) {
    static const unsigned long rp1[2] = { 0x1C00000000UL, 0x1F00000000UL };
    int b, k;
    dma_off = 0x1000000000UL;
    for (b = 0; b < 2 && !nxhc; b++)
      for (k = 0; k < 2 && nxhc < MAXXHC; k++) {
        fresh(nxhc);
        if (start_at(rp1[b] + 0x200000UL + 0x100000UL * (unsigned long)k, 1) < 0) continue;
        /* the controller reaching RAM (its rings): a no-op's completion */
        int cc = command(0, 0, TRB_TYPE(T_NOOP_CMD), NULL);
        if (cc != 1) {
          mynos_log("usbd: the RP1's USB %d does not reach RAM: a no-op command %d (USBSTS %08x)\n",
                    k, cc, R32(op, USBSTS));
          R32(op, USBCMD) &= ~CMD_RS;
          continue;
        }
        mynos_log("usbd: the RP1's USB %d at %lx\n", k, rp1[b]);
        xhcs[nxhc] = hc;
        nxhc++;
      }
    if (!nxhc) {
      mynos_sleep(25000000);          /* (said again, last on the screen) */
      mynos_log("usbd: the RP1's USB did not start:\n%s", rp1_said);
      return NULL;
    }
    sel_k(0);
    mynos_sleep(500000);              /* the ports' connections seen */
    return &xhcs[given++];
  }
#endif
  for (i = 0; nxhc < MAXXHC && find_xhci(i, &bus, &dev, &fn) == 0; i++) {
    fresh(nxhc);
    mynos_log("usbd: an xHCI at %02x:%02x.%x\n", bus, dev, fn);
    if (start(bus, dev, fn) < 0) continue;         /* (said; the next one) */
    xhcs[nxhc++] = hc;
  }
  if (!nxhc) return NULL;
  sel_k(0);
  return &xhcs[given++];
}
