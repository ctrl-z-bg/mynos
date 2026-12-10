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
 * ehcid (mynos-gx3x.11): USB 2's controllers (EHCI, PCI class 0C0320) and
 * their high-speed devices, as the service "usb" (usb/1, as usbd gives
 * it for an xHCI): an old PC's USB stick as /disk through umsd and fatfs
 * (the owner's Samsung N510: NVIDIA's MCP79, an Atom N270).
 *
 * What it does: every EHCI on the PCI buses, taken from the BIOS
 * (USBLEGSUP), reset, its ports routed to it (CONFIGFLAG), powered; a
 * device on a root port reset, high speed only (a full- or low-speed one
 * is left to the companion controller, OHCI or UHCI, which MyNOS does not
 * drive: PORT_OWNER), its descriptors read, an address given; the
 * asynchronous schedule only: a queue head for each endpoint used,
 * control and bulk transfers (up to 64 KB: four qTDs chained, a short
 * packet ending an IN's at an inactive one), a stall
 * cleared on both sides; connections and disconnections polled.
 * usb/1's requests 0 to 5, 8 and 9: those umsd uses (and ucdcd's bulk);
 * the others (alternate settings' isochronous streams, interrupt reports,
 * other configurations) are not on EHCI here.
 *
 * Not done: hubs (a stick straight on a port); interrupt endpoints
 * (keyboards and mice: an old laptop's own are PS/2); OHCI and UHCI.
 *
 * When usbd (an xHCI) has "usb" already, ehcid ends: one service of that
 * name. Usbd's split into a common part and a part per controller
 * (mynos-b66o.5) is where this goes, later.
 */

#include <string.h>
#include <stdio.h>
#include <pthread.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

#define SERVICE  "usb"
#define PROTOCOL "usb/1"
#define PAGE     4096
#define MAXHC    4
#define MAXDEV   16
#define MAXQH    48
#define MAXWAIT  8
#define CHUNK    16384                    /* a qTD's bytes, from a page boundary */
#define STOP     7                        /* the qTD a short packet goes to: inactive */
#define BULK_MAX 65536

/* the operational registers (the capability registers' length on) */
#define USBCMD    0x00
#define USBSTS    0x04
#define USBINTR   0x08
#define CTRLDSSEG 0x10
#define PERIODIC  0x14
#define ASYNC     0x18
#define CONFIGFLAG 0x40
#define PORTSC(n) (0x44 + 4 * (n))        /* n from 0 */
#define CMD_RS    (1u << 0)
#define CMD_RESET (1u << 1)
#define CMD_ASE   (1u << 5)
#define STS_HALTED (1u << 12)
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

/* a qTD's token */
#define TOK_ACTIVE (1u << 7)
#define TOK_HALTED (1u << 6)
#define TOK_ERRS   0x3Cu                  /* buffer, babble, transaction, missed */
#define PID_OUT    0
#define PID_IN     1
#define PID_SETUP  2
#define TOK(pid, len, dt) ((unsigned int)(dt) << 31 | (unsigned int)(len) << 16 | 3u << 10 | (unsigned int)(pid) << 8 | TOK_ACTIVE)
#define LINK_T     1u
#define LINK_QH    2u

struct qtd { volatile unsigned int next, alt, token, buf[5]; };
/* a queue head: its link, characteristics, capabilities, current qTD, and
   the overlay (a qTD); 64 bytes each */
struct qh { volatile unsigned int link, chars, caps, cur; struct qtd o; unsigned int pad[4]; };

struct hc {
  int bus, dev, fn, nports;
  unsigned int bar;
  volatile unsigned char * cap;
  volatile unsigned int * op;
  struct qh * head;                       /* the asynchronous ring's head (H) */
  unsigned long head_bus;
};

struct dev {
  int used, gone, id, hc, port, addr, mps0;
  char loc[32], name[64];
  int vendor, product, class, config, configured;
  unsigned char cfg[2048];
  int cfg_len, holder[32];
};

/* a queue head for an endpoint of a device (0: its control) */
struct ep { int used, hc, addr, ep, mps; struct qh * q; unsigned long bus; };

static struct hc hcs[MAXHC];
static int nhc;
static struct dev devs[MAXDEV];
static struct ep eps[MAXQH];
static int changes = 1, next_id = 1;
static struct { int ch, pid; } waiting[MAXWAIT];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

/* the DMA memory: the queue heads (a page and a half), the qTDs, a page
   for control's data, CHUNK for bulk's, a frame list */
static unsigned char * mem;
static unsigned long mem_bus;
static struct qtd * qtds;                 /* 8 of them, a transfer's */
static unsigned long qtds_bus;
static unsigned char * ctl_buf, * bulk_buf;
static unsigned long ctl_bus, bulk_bus;
static unsigned int * frames;
static unsigned long frames_bus;
static int nqh_used;
static unsigned char staging[BULK_MAX];

#define OP(h, r) ((h)->op[(r) / 4])
#define BUS(p) (mem_bus + (unsigned long)((unsigned char *)(p) - mem))

static void barrier(void) { __asm__ volatile ("" : : : "memory"); }

/* ---- the controller ---- */

static int find_all(void)
{
  int b, d, f;
  for (b = 0; b < 256; b++)
    for (d = 0; d < 32; d++)
      for (f = 0; f < 8; f++) {
        unsigned int id = pci_read32(b, d, f, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (f == 0) break; continue; }
        if ((pci_read32(b, d, f, 8) >> 8) == 0x0C0320 && nhc < MAXHC) {
          hcs[nhc].bus = b; hcs[nhc].dev = d; hcs[nhc].fn = f; nhc++;
        }
        if (f == 0 && !((pci_read32(b, d, 0, 12) >> 16) & 0x80)) break;
      }
  return nhc;
}

/* the BIOS lets go of it (USBLEGSUP: its semaphore, then the OS's), its
   SMIs off */
static void take_from_bios(struct hc * h)
{
  unsigned int eecp = (*(volatile unsigned int *)(h->cap + 8) >> 8) & 0xFF;
  int guard = 0;
  while (eecp >= 0x40 && guard++ < 8) {
    unsigned int v = pci_read32(h->bus, h->dev, h->fn, eecp);
    if ((v & 0xFF) == 1) {
      int ms;
      if (v & (1u << 16)) {
        pci_write32(h->bus, h->dev, h->fn, eecp, v | (1u << 24));
        for (ms = 0; ms < 1000 && (pci_read32(h->bus, h->dev, h->fn, eecp) & (1u << 16)); ms++)
          mynos_sleep(1000);
        mynos_log("ehcid: %02x:%02x.%d %s the BIOS\n", h->bus, h->dev, h->fn,
                  (pci_read32(h->bus, h->dev, h->fn, eecp) & (1u << 16)) ? "not given up by" : "taken from");
      }
      pci_write32(h->bus, h->dev, h->fn, eecp + 4, 0xE0000000u);   /* SMIs off, their status cleared */
    }
    eecp = (v >> 8) & 0xFF;
  }
}

static int start(struct hc * h)
{
  unsigned int bar, hcs_params;
  int ms, p;
  pci_write32(h->bus, h->dev, h->fn, 4, pci_read32(h->bus, h->dev, h->fn, 4) | 0x6);
  bar = pci_read32(h->bus, h->dev, h->fn, 0x10) & ~0xFu;
  /* the page mapped already for another controller (NVIDIA's MCP79: two
     EHCIs' registers, 256 bytes each, in one page; a second mapping of it
     was refused on the N510) */
  {
    int k;
    for (k = 0; k < MAXHC && &hcs[k] != h; k++)
      if (hcs[k].cap && (hcs[k].bar & ~0xFFFu) == (bar & ~0xFFFu)) {
        h->cap = hcs[k].cap - (hcs[k].bar & 0xFFF) + (bar & 0xFFF);
        break;
      }
  }
  h->bar = bar;
  if (!h->cap && bar) {
    volatile unsigned char * page = mynos_mapPhysical(bar & ~0xFFFu, 1);
    if (page) h->cap = page + (bar & 0xFFF);
  }
  if (!bar || !h->cap) {
    mynos_log("ehcid: %02x:%02x.%d: its registers (BAR %08x) not mapped\n", h->bus, h->dev, h->fn, bar);
    return -1;
  }
  h->op = (volatile unsigned int *)(h->cap + h->cap[0]);
  hcs_params = *(volatile unsigned int *)(h->cap + 4);
  h->nports = hcs_params & 0xF;
  take_from_bios(h);
  OP(h, USBCMD) &= ~CMD_RS;
  for (ms = 0; ms < 20 && !(OP(h, USBSTS) & STS_HALTED); ms++) mynos_sleep(1000);
  OP(h, USBCMD) |= CMD_RESET;
  for (ms = 0; ms < 250 && (OP(h, USBCMD) & CMD_RESET); ms++) mynos_sleep(1000);
  if (OP(h, USBCMD) & CMD_RESET) { mynos_log("ehcid: %02x:%02x.%d: no reset\n", h->bus, h->dev, h->fn); return -1; }
  /* the ring's head: halted, never run, linked to itself */
  h->head = (struct qh *)(mem + (size_t)nqh_used++ * sizeof(struct qh));
  memset((void *)h->head, 0, sizeof *h->head);
  h->head_bus = BUS(h->head);
  h->head->link = (unsigned int)h->head_bus | LINK_QH;
  h->head->chars = 1u << 15 | 2u << 12 | 64u << 16;           /* H, high speed */
  h->head->caps = 1u << 30;
  h->head->o.next = LINK_T; h->head->o.alt = LINK_T; h->head->o.token = TOK_HALTED;
  OP(h, USBINTR) = 0;
  OP(h, CTRLDSSEG) = 0;
  OP(h, PERIODIC) = (unsigned int)frames_bus;
  OP(h, ASYNC) = (unsigned int)h->head_bus;
  OP(h, USBCMD) = 8u << 16 | CMD_ASE | CMD_RS;
  OP(h, CONFIGFLAG) = 1;                                      /* the ports ours */
  mynos_sleep(5000);
  if (hcs_params & (1u << 4))                                 /* ports powered by us */
    for (p = 0; p < h->nports; p++) OP(h, PORTSC(p)) = (OP(h, PORTSC(p)) & ~PS_W1C) | PS_PP;
  mynos_sleep(20000);
  mynos_log("ehcid: %02x:%02x.%d: EHCI %x.%02x, %d ports\n", h->bus, h->dev, h->fn,
            h->cap[3], h->cap[2], h->nports);
  return 0;
}

/* ---- transfers ---- */

/* an endpoint's queue head, made and put in the ring the first time */
static struct ep * endpoint(int hcn, int addr, int epn, int mps)
{
  struct hc * h = &hcs[hcn];
  struct ep * e;
  int i;
  for (i = 0; i < MAXQH; i++)
    if (eps[i].used && eps[i].hc == hcn && eps[i].addr == addr && eps[i].ep == epn) {
      if (epn == 0 && eps[i].mps != mps) {        /* (ep 0's, known better after 8 bytes) */
        eps[i].mps = mps;
        eps[i].q->chars = (eps[i].q->chars & ~(0x7FFu << 16)) | (unsigned int)mps << 16;
      }
      return &eps[i];
    }
  for (i = 0; i < MAXQH && eps[i].used; i++) ;
  if (i == MAXQH || nqh_used >= MAXQH + MAXHC) return NULL;
  e = &eps[i];
  e->used = 1; e->hc = hcn; e->addr = addr; e->ep = epn; e->mps = mps;
  e->q = (struct qh *)(mem + (size_t)nqh_used++ * sizeof(struct qh));
  memset((void *)e->q, 0, sizeof *e->q);
  e->bus = BUS(e->q);
  /* high speed; endpoint 0: the toggle from each qTD; others: kept in
     the overlay; NAKs retried (RL 0: forever, the HC's) */
  e->q->chars = (unsigned int)addr | (unsigned int)epn << 8 | 2u << 12 |
                (epn == 0 ? 1u << 14 : 0) | (unsigned int)mps << 16;
  e->q->caps = 1u << 30;
  e->q->o.next = LINK_T; e->q->o.alt = LINK_T; e->q->o.token = 0;
  barrier();
  e->q->link = h->head->link;                               /* in the ring, after the head */
  barrier();
  h->head->link = (unsigned int)e->bus | LINK_QH;
  return e;
}

/* the asynchronous schedule stopped (a queue head then ours to change),
   started again */
static void async_stop(struct hc * h)
{
  int ms;
  OP(h, USBCMD) &= ~CMD_ASE;
  for (ms = 0; ms < 20 && (OP(h, USBSTS) & STS_ASS); ms++) mynos_sleep(1000);
}
static void async_go(struct hc * h)
{
  int ms;
  OP(h, USBCMD) |= CMD_ASE;
  for (ms = 0; ms < 20 && !(OP(h, USBSTS) & STS_ASS); ms++) mynos_sleep(1000);
}

/* a qTD for len bytes at bus address b (within CHUNK from a page) */
static void qtd_fill(struct qtd * t, unsigned int next, int pid, int len, int dt, unsigned long b)
{
  int i;
  t->next = next;
  t->alt = LINK_T;
  for (i = 0; i < 5; i++) t->buf[i] = (unsigned int)((b & ~0xFFFul) + (unsigned long)i * PAGE);
  t->buf[0] = (unsigned int)b;
  barrier();
  t->token = TOK(pid, len, dt);
}

/* the transfer's state: 1 going on, 0 done (the last qTD done; or, short
   ending it, one done short: the rest never run), else the halted one's
   status bits */
static int state(int n, int short_ends)
{
  int i;
  for (i = 0; i < n; i++) {
    unsigned int t = qtds[i].token;
    if (t & TOK_HALTED) return (int)(t & 0xFF);
    if (t & TOK_ACTIVE) return 1;
    if (short_ends && ((t >> 16) & 0x7FFF)) return 0;
  }
  return 0;
}

/* the qTDs from qtds[0] run on the endpoint's queue head, until done (see
   state) or limit ms: 0, a halted one's status, or -1 (no answer: the
   transfer taken back). A spin first, 3 ms by the clock: USB 2 moves 16 KB
   in a fraction of a millisecond, a sleep is a tick of the scheduler's
   (QEMU: 117 KB/s with sleeps, 900 KB/s with the spin; 12-10) */
static long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}

static int run(struct ep * e, int n, int limit, int short_ends)
{
  struct hc * h = &hcs[e->hc];
  int ms, i, st;
  long t0 = now_us();
  e->q->o.token &= 1u << 31;                                 /* (its toggle kept) */
  barrier();
  e->q->o.next = (unsigned int)qtds_bus;
  for (i = 0; now_us() - t0 < 3000; i++) {
    if ((st = state(n, short_ends)) != 1) goto over;
    __asm__ volatile ("" : : : "memory");
  }
  for (ms = 0; ms < limit; ms++) {
    if ((st = state(n, short_ends)) != 1) goto over;
    mynos_sleep(1000);
  }
  /* no answer: taken back, the schedule stopped meanwhile */
  async_stop(h);
  for (i = 0; i < n; i++) qtds[i].token &= ~TOK_ACTIVE;
  e->q->o.next = LINK_T;
  e->q->o.token &= 1u << 31;
  e->q->cur = 0;
  async_go(h);
  return -1;
over:
  for (i = 0; i < n; i++) qtds[i].token &= ~TOK_ACTIVE;      /* (those a short packet skipped) */
  return st;
}

static struct dev * device(int id)
{
  int i;
  for (i = 0; i < MAXDEV; i++)
    if (devs[i].used && !devs[i].gone && devs[i].id == id && id > 0) return &devs[i];
  return NULL;
}

/* a request on endpoint 0 (setup, data into or from ctl_buf, status): the
   bytes that went, or -1 */
static int control_at(int hcn, int addr, int mps, int type, int req, int value, int index, int length)
{
  struct ep * e = endpoint(hcn, addr, 0, mps);
  unsigned char * setup = ctl_buf + PAGE - 8;
  int in = (type & 0x80) != 0, n = 0, st, got;
  if (!e || length < 0 || length > PAGE - 8) return -1;
  setup[0] = (unsigned char)type; setup[1] = (unsigned char)req;
  setup[2] = (unsigned char)value; setup[3] = (unsigned char)(value >> 8);
  setup[4] = (unsigned char)index; setup[5] = (unsigned char)(index >> 8);
  setup[6] = (unsigned char)length; setup[7] = (unsigned char)(length >> 8);
  qtd_fill(&qtds[n], (unsigned int)(qtds_bus + 32), PID_SETUP, 8, 0, ctl_bus + PAGE - 8); n++;
  if (length) { qtd_fill(&qtds[n], (unsigned int)(qtds_bus + 64), in ? PID_IN : PID_OUT, length, 1, ctl_bus); n++; }
  qtd_fill(&qtds[n], LINK_T, (in && length) ? PID_OUT : PID_IN, 0, 1, ctl_bus); n++;
  /* (a short IN data stage: its qTD's alt is none, the next, the status, follows) */
  st = run(e, n, 2000, 0);
  if (st != 0) return -1;
  got = length ? length - (int)((qtds[1].token >> 16) & 0x7FFF) : 0;
  return got;
}

static int control(struct dev * d, int type, int req, int value, int index, int length)
{
  return control_at(d->hc, d->addr, d->mps0, type, req, value, index, length);
}

/* the endpoint descriptor of interface n (setting 0) at that address */
static unsigned char * endpoint_desc(struct dev * d, int n, int addr)
{
  int i, in = 0;
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i]) {
    unsigned char * p = d->cfg + i;
    if (p[1] == 4 && p[0] >= 9) in = p[2] == n && p[3] == 0;
    else if (p[1] == 5 && p[0] >= 7 && in && p[2] == addr) return p;
  }
  return NULL;
}

static unsigned char * interface(struct dev * d, int n)
{
  int i;
  for (i = 0; i + 2 <= d->cfg_len && d->cfg[i] >= 2 && i + d->cfg[i] <= d->cfg_len; i += d->cfg[i]) {
    unsigned char * p = d->cfg + i;
    if (p[1] == 4 && p[0] >= 9 && p[2] == n && p[3] == 0) return p;
  }
  return NULL;
}

/* a bulk endpoint made new on both sides (the device's halt cleared, our
   toggle 0) */
static int bulk_clear(struct dev * d, int addr)
{
  struct ep * e = endpoint(d->hc, d->addr, addr & 0xF, 512);
  if (!e) return -1;
  async_stop(&hcs[d->hc]);
  e->q->o.next = LINK_T;
  e->q->o.token = 0;                                         /* toggle 0, not halted */
  e->q->cur = 0;
  async_go(&hcs[d->hc]);
  return control(d, 0x02, 1, 0, addr, 0) < 0 ? -1 : 0;        /* CLEAR_FEATURE ENDPOINT_HALT */
}

/* len bytes from (into) staging, to (from) the endpoint, CHUNK at a time:
   the bytes that went, or -1 (*why) */
static int bulk(struct dev * d, int n_if, int addr, int len, int limit, const char ** why)
{
  unsigned char * ed = endpoint_desc(d, n_if, addr);
  int in = (addr & 0x80) != 0, done = 0, mps;
  struct ep * e;
  if (!ed || (ed[3] & 3) != 2) { *why = "no such bulk endpoint in that interface"; return -1; }
  mps = ed[4] | (ed[5] & 7) << 8;
  if (!(e = endpoint(d->hc, d->addr, addr & 0xF, mps))) { *why = "no queue head left"; return -1; }
  {
    int nq = len ? (len + CHUNK - 1) / CHUNK : 1, k, st;
    if (!in) memcpy(bulk_buf, staging, len);
    qtds[STOP].next = LINK_T; qtds[STOP].alt = LINK_T; qtds[STOP].token = 0;
    for (k = 0; k < nq; k++) {
      int l = len - k * CHUNK > CHUNK ? CHUNK : len - k * CHUNK;
      qtd_fill(&qtds[k], k == nq - 1 ? LINK_T : (unsigned int)(qtds_bus + 32 * (k + 1)),
               in ? PID_IN : PID_OUT, l, 0, bulk_bus + (unsigned long)k * CHUNK);
      if (in) qtds[k].alt = (unsigned int)(qtds_bus + 32 * STOP);   /* a short packet: the end */
    }
    st = run(e, nq, limit, in);
    if (st < 0) { *why = "timed out"; return -1; }
    if (st & TOK_HALTED) {
      *why = bulk_clear(d, addr) < 0 ? "stalled, and not cleared" : "stalled";
      return -1;
    }
    if (st) { *why = "failed"; return -1; }
    for (k = 0; k < nq; k++) {
      int l = len - k * CHUNK > CHUNK ? CHUNK : len - k * CHUNK, got = l - (int)((qtds[k].token >> 16) & 0x7FFF);
      done += got;
      if (got < l) break;
    }
    if (in) memcpy(staging, bulk_buf, done);
  }
  return done;
}

/* ---- devices ---- */

static void read_string(struct dev * d, int index, char * out, int max)
{
  int got, i, k = 0;
  out[0] = 0;
  if (!index || control(d, 0x80, 6, 0x0300 | index, 0x0409, 255) < 4) return;
  got = ctl_buf[0];
  for (i = 2; i + 1 < got && k < max - 1; i += 2) {
    unsigned int c = ctl_buf[i] | ctl_buf[i + 1] << 8;
    out[k++] = c >= 32 && c < 127 ? (char)c : '?';
  }
  out[k] = 0;
}

/* a device on a root port, reset: high speed ours, its descriptors read,
   its address given; else the companion's */
static void attach(int hcn, int p)
{
  struct hc * h = &hcs[hcn];
  unsigned int v = OP(h, PORTSC(p));
  struct dev * d;
  int ms, i, addr, mps0, len;
  if ((v & PS_LS) == 1u << 10) {                             /* K: a low-speed device */
    OP(h, PORTSC(p)) = (v & ~PS_W1C) | PS_OWNER;
    mynos_log("ehcid: port %d.%d: a low-speed device, the companion's (not driven)\n", hcn, p + 1);
    return;
  }
  OP(h, PORTSC(p)) = ((v & ~PS_W1C) & ~PS_PE) | PS_PR;
  mynos_sleep(50000);
  OP(h, PORTSC(p)) = OP(h, PORTSC(p)) & ~PS_W1C & ~PS_PR;
  for (ms = 0; ms < 10 && (OP(h, PORTSC(p)) & PS_PR); ms++) mynos_sleep(1000);
  mynos_sleep(10000);
  v = OP(h, PORTSC(p));
  if (!(v & PS_PE)) {
    if (v & PS_CCS) {
      OP(h, PORTSC(p)) = (v & ~PS_W1C) | PS_OWNER;
      mynos_log("ehcid: port %d.%d: a full-speed device, the companion's (not driven)\n", hcn, p + 1);
    }
    return;
  }
  for (i = 0; i < MAXDEV && devs[i].used && !devs[i].gone; i++) ;
  if (i == MAXDEV) return;
  for (addr = 1; addr < 128; addr++) {
    int k, taken = 0;
    for (k = 0; k < MAXDEV; k++) if (devs[k].used && !devs[k].gone && devs[k].hc == hcn && devs[k].addr == addr) taken = 1;
    if (!taken) break;
  }
  /* address 0: its first 8 bytes (endpoint 0's packet), then its address */
  if (control_at(hcn, 0, 64, 0x80, 6, 0x0100, 0, 8) < 8) {
    mynos_log("ehcid: port %d.%d: no device descriptor\n", hcn, p + 1);
    return;
  }
  mps0 = ctl_buf[7] ? ctl_buf[7] : 64;
  if (control_at(hcn, 0, mps0, 0x00, 5, addr, 0, 0) < 0) {
    mynos_log("ehcid: port %d.%d: no address\n", hcn, p + 1);
    return;
  }
  mynos_sleep(10000);
  d = &devs[i];
  memset(d, 0, sizeof *d);
  d->used = 1; d->hc = hcn; d->port = p; d->addr = addr; d->mps0 = mps0;
  snprintf(d->loc, sizeof d->loc, "e%d.%d", hcn, p + 1);
  if (control(d, 0x80, 6, 0x0100, 0, 18) < 18) { d->used = 0; return; }
  d->vendor = ctl_buf[8] | ctl_buf[9] << 8;
  d->product = ctl_buf[10] | ctl_buf[11] << 8;
  d->class = ctl_buf[4];
  {
    int iprod = ctl_buf[15];
    if (control(d, 0x80, 6, 0x0200, 0, 9) < 9) { d->used = 0; return; }
    len = ctl_buf[2] | ctl_buf[3] << 8;
    if (len > (int)sizeof d->cfg) len = sizeof d->cfg;
    if (len > PAGE - 8) len = PAGE - 8;
    if ((len = control(d, 0x80, 6, 0x0200, 0, len)) < 9) { d->used = 0; return; }
    memcpy(d->cfg, ctl_buf, len);
    d->cfg_len = len;
    d->config = d->cfg[5];
    read_string(d, iprod, d->name, sizeof d->name);
  }
  if (d->class == 9) {
    mynos_log("ehcid: port %s: a hub (%04x:%04x): not driven yet\n", d->loc, d->vendor, d->product);
    d->used = 0;
    return;
  }
  d->id = next_id++;
  changes++;
  mynos_log("ehcid: port %s: high speed, %04x:%04x, class %d, %s\n", d->loc, d->vendor, d->product,
            d->class, d->name[0] ? d->name : "(no name)");
}

static void port_changes(int hcn)
{
  struct hc * h = &hcs[hcn];
  int p, i;
  for (p = 0; p < h->nports; p++) {
    unsigned int v = OP(h, PORTSC(p));
    if (!(v & PS_CSC) || (v & PS_OWNER)) continue;
    OP(h, PORTSC(p)) = (v & ~PS_W1C) | PS_CSC;               /* (seen) */
    for (i = 0; i < MAXDEV; i++)                             /* what was there, gone */
      if (devs[i].used && !devs[i].gone && devs[i].hc == hcn && devs[i].port == p) {
        devs[i].gone = 1;
        changes++;
        mynos_log("ehcid: port %s: gone\n", devs[i].loc);
      }
    if (v & PS_CCS) { mynos_sleep(100000); attach(hcn, p); }
  }
}

/* ---- usb/1 ---- */

static const wire_request_doc requests[] = {
  { 1, "devices", "U",
    "(changes:I,devices:L(id:I,place:S,vendor:I,product:I,class:I,speed:S,name:S,"
    "interfaces:L(number:I,class:I,subclass:I,protocol:I,holder:I)))",
    "The devices connected (USB 2's high-speed ones), and the counter that changed takes." },
  { 1, "changed", "changes:I", "I", "Waits until a device comes or goes, if none has since that counter." },
  { 1, "configuration", "id:I", "S", "A device's configuration descriptors, as it gave them." },
  { 0, "claim", "(id:I,interface:I)", "U", "An interface for the caller, one of init's services." },
  { 0, "release", "(id:I,interface:I)", "U", "A claimed interface given back." },
  { 0, "control", "(id:I,interface:I,type:I,request:I,value:I,index:I,data:S,length:I)", "S",
    "A request on endpoint 0, to a claimed interface or its endpoints." },
  { 0, "setting", "(id:I,interface:I,setting:I)", "U", "Not on EHCI here." },
  { 0, "stream", "(id:I,interface:I,packet:I,size:I)", "U", "Not on EHCI here." },
  { 0, "bulk", "(id:I,interface:I,endpoint:I,data:S,length:I,timeout:I)", "S",
    "A transfer on a bulk endpoint of a claimed interface, at most 64 KB." },
  { 0, "clear", "(id:I,interface:I,endpoint:I)", "U", "A bulk endpoint made new on both sides." },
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
  unsigned int st[6];
  return mynos_procstat(pid, st) == 0;
}

static int holder(struct dev * d, int n)
{
  if (d->holder[n] && !alive(d->holder[n])) d->holder[n] = 0;
  return d->holder[n];
}

static void reply_devices(int ch)
{
  wire_writer w;
  int i, n, k;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, changes);
  for (i = n = 0; i < MAXDEV; i++) n += devs[i].used && !devs[i].gone && devs[i].id;
  wire_put_int(&w, n);
  for (i = 0; i < MAXDEV; i++) {
    struct dev * d = &devs[i];
    if (!d->used || d->gone || !d->id) continue;
    wire_put_int(&w, d->id);
    wire_put_cstring(&w, d->loc);
    wire_put_int(&w, d->vendor);
    wire_put_int(&w, d->product);
    wire_put_int(&w, d->class);
    wire_put_cstring(&w, "high");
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
    wire_reply_description(&w, PROTOCOL, "The USB devices (USB 2's: EHCI), for the drivers of each kind of them.",
                           requests, sizeof requests / sizeof requests[0]);
    reply(ch, &w);
    return;
  }
  wire_reader_init(&r, msg, len);
  if (wire_check_protocol(&r, PROTOCOL) != 0) { reply_error(ch, "expected " PROTOCOL); return; }
  kind = (int)wire_get_int(&r);
  if (kind == 0) { END(); reply_devices(ch); return; }
  if (kind == 1) {
    int seen = (int)wire_get_int(&r);
    END();
    if (seen != changes) { reply_int(ch, changes); return; }
    for (i = 0; i < MAXWAIT; i++) {
      if (waiting[i].ch >= 0 && !alive(waiting[i].pid)) { mynos_freeChannel(waiting[i].ch); waiting[i].ch = -1; }
      if (waiting[i].ch < 0) { waiting[i].ch = ch; waiting[i].pid = caller; return; }
    }
    reply_error(ch, "too many programs wait already");
    return;
  }
  if (kind < 0 || kind > 9) { reply_error(ch, "not on EHCI here"); return; }
  id = (int)wire_get_int(&r);
  d = device(id);
  if (kind == 2) {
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
  if (kind < 5) END();
  if (!d) { reply_error(ch, "no such device"); return; }
  if (n < 0 || n > 31 || !interface(d, n)) { reply_error(ch, "no such interface"); return; }
  if (kind == 3) {
    int h = holder(d, n);
    if (!mynos_isSibling(caller)) { reply_error(ch, "only a service that init started may claim"); return; }
    if (h && h != caller) { reply_error(ch, "another process holds it"); return; }
    if (!d->configured) {
      if (control(d, 0x00, 9, d->config, 0, 0) < 0) { reply_error(ch, "the device refused its configuration"); return; }
      d->configured = 1;
    }
    d->holder[n] = caller;
    reply_unit(ch);
    return;
  }
  if (holder(d, n) != caller) { reply_error(ch, "not your interface"); return; }
  if (kind == 4) { d->holder[n] = 0; reply_unit(ch); return; }
  if (kind == 6 || kind == 7) { reply_error(ch, "not on EHCI here"); return; }
  if (kind == 8) {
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
    if (!endpoint_desc(d, n, addr)) { reply_error(ch, "no such bulk endpoint in that interface"); return; }
    if (dlen) memcpy(staging, data, dlen);
    got = bulk(d, n, addr, length, limit, &why);
    if (got < 0) { reply_error(ch, why); return; }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, staging, (addr & 0x80) ? (unsigned int)got : 0);
    reply(ch, &w);
    return;
  }
  if (kind == 9) {
    int addr = (int)wire_get_int(&r);
    END();
    if (!endpoint_desc(d, n, addr)) { reply_error(ch, "no such bulk endpoint in that interface"); return; }
    if (bulk_clear(d, addr) < 0) reply_error(ch, "the endpoint was not cleared"); else reply_unit(ch);
    return;
  }
  {                                                          /* control */
    int type = (int)wire_get_int(&r), req = (int)wire_get_int(&r), value = (int)wire_get_int(&r),
        index = (int)wire_get_int(&r), length, got, to;
    unsigned int dlen;
    const char * data = wire_get_string(&r, &dlen);
    wire_writer w;
    length = (int)wire_get_int(&r);
    END();
    to = type & 0x1F;
    if (!((to == 1 && (index & 0xFF) == n) || (to == 2 && endpoint_desc(d, n, index & 0xFF))) ||
        ((type & 0x60) == 0 && req == 11)) {
      reply_error(ch, "not a request to that interface");
      return;
    }
    if (type & 0x80) dlen = 0; else length = (int)dlen;
    if (length < 0 || length > PAGE - 8) { reply_error(ch, "too long"); return; }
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
  int i, k, port, ok = 0;
  pthread_t t;
  if (!find_all()) {
    mynos_log("ehcid: no USB 2 controller (EHCI)\n");
    return 0;                             /* by choice: init does not start it again */
  }
  if (mynos_registryLookUp(SERVICE) >= 0) {
    mynos_log("ehcid: usb is served already (usbd, an xHCI): EHCI left alone\n");
    return 0;
  }
  /* 2 pages of queue heads, 1 of qTDs, 1 for control, a frame list, 64 KB
     for bulk (from a page boundary: CHUNK for each qTD) */
  if (!(mem = mynos_dmaAlloc(5 + BULK_MAX / PAGE, &mem_bus)) || mem_bus + (5 + BULK_MAX / PAGE) * PAGE > 0xFFFFFFFFul) {
    mynos_log("ehcid: no DMA memory under 4 GB\n");
    return 1;
  }
  qtds = (struct qtd *)(mem + 2 * PAGE); qtds_bus = mem_bus + 2 * PAGE;
  ctl_buf = mem + 3 * PAGE; ctl_bus = mem_bus + 3 * PAGE;
  frames = (unsigned int *)(mem + 4 * PAGE); frames_bus = mem_bus + 4 * PAGE;
  bulk_buf = mem + 5 * PAGE; bulk_bus = mem_bus + 5 * PAGE;
  for (i = 0; i < 1024; i++) frames[i] = LINK_T;
  /* the service at once, its requests waiting (the lock) until the
     controllers are ours and their devices found: umsd waits 10 s for
     "usb", fatfs looks for it once, 10 s after it started; ehcid starts
     last, and taking the controllers from the BIOS takes its time (a slow
     Atom's, the N510's) */
  for (i = 0; i < MAXWAIT; i++) waiting[i].ch = -1;
  pthread_mutex_lock(&lock);
  port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("ehcid: no service %s (%d)\n", SERVICE, port);
    return 1;
  }
  pthread_create(&t, NULL, serve, (void *)(long)port);
  for (i = 0; i < nhc; i++) if (start(&hcs[i]) == 0) ok = 1; else hcs[i].nports = 0;
  if (!ok) return 1;
  for (i = 0; i < nhc; i++)
    for (k = 0; k < hcs[i].nports; k++)
      if (OP(&hcs[i], PORTSC(k)) & PS_CCS) {
        OP(&hcs[i], PORTSC(k)) = (OP(&hcs[i], PORTSC(k)) & ~PS_W1C) | PS_CSC;
        attach(i, k);
      }
  pthread_mutex_unlock(&lock);
  for (;;) {
    pthread_mutex_lock(&lock);
    for (i = 0; i < nhc; i++) port_changes(i);
    tell_changes();
    pthread_mutex_unlock(&lock);
    mynos_sleep(100000);
  }
  return 0;
}
