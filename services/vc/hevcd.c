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
 * hevcd: the Raspberry Pi 4's, 400's, 5's and 500's HEVC decoder
 * (mynos-gyzz.25, doc/decisions/media.md, choice 11), a driver: mediad's
 * decoder for H.265 through decode/1 (services/media/decode1.h), under the
 * name decode-hevc/1. The block decodes a picture in two phases: the
 * first reads the bitstream (the CABAC) as a command list tells it and
 * writes the prediction units and the coefficients to memory; the second
 * makes the picture of them, from the reference pictures. The parsing,
 * the reference pictures and the order they are shown in are
 * hevcparse.c's, the command lists pihevc.c's.
 *
 *   hevcd                     the service
 *   hevcd --test FILE.h265    a raw stream through the service, as mediad
 *                             does: a line a picture (its checksum), the time
 *
 * Nothing of the block is touched before a stream is opened: its clock is
 * the firmware's (its mailbox), asked for at a session's start and let go
 * at its end; without it a read of its registers may never end, and the
 * board stops. So the Pi's watchdog is set over the first pictures after
 * each start of the clock. /etc/drivers/hevc with "off": never used.
 *
 * The block sees no processor's cache: what it reads is cleaned out of
 * them, what it writes is taken out of them before we read it.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <pthread.h>
#include <unistd.h>
#include <sys/mman.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <mynos_wire.h>

#if defined(__aarch64__) && MEDIA_PATENTED
#include "../media/hevcparse.h"
#include "../media/decode1.h"
#include "pihevc.h"

static int pi5;
static volatile unsigned int * hw, * ic, * pm;
#define HW(r) hw[(r) / 4]
#define PM_PASSWORD    0x5a000000u
#define PM_RSTC        0x1c
#define PM_WDOG        0x24

/* phase 1 */
#define PUWBASE        80
#define PUWSTRIDE      84
#define COEFFWBASE     88
#define COEFFWSTRIDE   92
#define STATUS         56
#define VERSION        60
#define CFBASE         108
#define CFNUM          112
#define CFSTATUS       116
/* phase 2 */
#define PURBASE        0x8000
#define PURSTRIDE      0x8004
#define COEFFRBASE     0x8008
#define COEFFRSTRIDE   0x800C
#define NUMROWS        0x8010
#define CONFIG2        0x8014
#define OUTYBASE       0x8018
#define OUTYSTRIDE     0x801C
#define OUTCBASE       0x8020
#define OUTCSTRIDE     0x8024
#define FRAMESIZE      0x802C
#define MVBASE         0x8030
#define MVSTRIDE       0x8034
#define COLBASE        0x8038
#define COLSTRIDE      0x803C
#define CURRPOC        0x8040
#define REFS           0x9000
/* the interrupts' register: a phase's end latched (1 written clears it) */
#define IC_INT1        (1u << 0)
#define IC_EN1         (1u << 2)
#define IC_INT2        (1u << 4)
#define IC_EN2         (1u << 6)
#define IC_ZERO        (0xffu << 12 | 1u << 11)

#define MAX_DIM        4096
#define PHASE_US       500000              /* a phase, at most: past it the block hangs */

static void barrier(void) { __asm__ volatile ("dsb sy" : : : "memory"); }

static void clean(const void * p, size_t n)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + n;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  barrier();
}

static void fresh(const void * p, size_t n)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + n;
  barrier();
  for (; a < end; a += 64) __asm__ volatile ("dc civac, %0" : : "r"(a) : "memory");
  barrier();
}

/* ---- the watchdog, 15 s (as gpud's v3d.c) ---- */

static void watchdog(int on)
{
  if (on) {
    pm[PM_WDOG / 4] = PM_PASSWORD | 15u << 16;
    pm[PM_RSTC / 4] = PM_PASSWORD | (pm[PM_RSTC / 4] & 0xFFFFCFu) | 0x20;
  } else pm[PM_RSTC / 4] = PM_PASSWORD | 0x102;
  barrier();
}
static int guarded;                         /* pictures still decoded under it */

/* ---- memory: a session's, given back at its end (munmap: the mapping is
   the pages' only reference), kept from a picture to the next ---- */

struct mem { unsigned char * v; unsigned long phys; size_t bytes; };

/* (never while the block may still write there) */
static void give_back(struct mem * m)
{
  if (m->v && munmap(m->v, m->bytes) < 0) mynos_log("hevcd: %lu KB not given back\n", (unsigned long)(m->bytes / 1024));
  memset(m, 0, sizeof *m);
}

static int ram(struct mem * m, size_t bytes)
{
  int pages = (int)((bytes + 4095) / 4096);
  if (m->v && m->bytes >= bytes) return 0;
  if (pages > 4096) return -1;
  give_back(m);
  m->v = mynos_dmaAlloc(pages, &m->phys);
  m->bytes = m->v ? (size_t)pages * 4096 : 0;
  if (!m->v) return -1;
  fresh(m->v, m->bytes);                    /* (its zeros out of the caches, not over the block's writes later) */
  return 0;
}

static struct {
  struct hevc_parser p;
  struct mem bits, cmds, pu, coeff, pic[HEVC_SURFACES], mv[HEVC_SURFACES];
  int has_mv[HEVC_SURFACES];
  struct pihevc_layout lay[HEVC_SURFACES];
  int w, h;                                 /* the slots' */
  struct hevc_shown shown; int waiting;     /* a picture chosen, no slot for it yet */
  int broken;                               /* the block hangs: refused from now on */
  long pictures, skipped;
  long long us1, us2, us_out;
} D;

static void give_all_back(void)
{
  int i;
  for (i = 0; i < HEVC_SURFACES; i++) { give_back(&D.pic[i]); give_back(&D.mv[i]); D.has_mv[i] = 0; }
  give_back(&D.bits); give_back(&D.cmds); give_back(&D.pu); give_back(&D.coeff);
}

/* ---- the clock: the firmware's (HEVC: 11) ---- */

#define CLOCK_HEVC     11
#define TAG_GET_MAX    0x00030004
#define TAG_SET_STATE  0x00038001
#define TAG_SET_RATE   0x00038002
static int clocked;

static int property(unsigned int tag, unsigned int a, unsigned int b, unsigned int c, unsigned int * out)
{
  unsigned int m[12] __attribute__((aligned(16))) = { 36, 0, tag, 12, 12, a, b, c, 0 };
  if (mynos_piFirmware(m, 36) != 0 || !(m[4] & 0x80000000u)) return -1;
  *out = m[6];
  return 0;
}

static int probe(void)
{
  unsigned int m[8] __attribute__((aligned(16))) = { 28, 0, 0x00010002, 4, 0, 0, 0 };   /* the board's revision */
  if (mynos_piFirmware(m, 28) != 0 || !(m[4] & 0x80000000u) || !(m[5] & 1u << 23)) return -1;
  switch (m[5] >> 12 & 15) {                 /* its processor */
  case 3: pi5 = 0; return 0;                 /* BCM2711 */
  case 4: pi5 = 1; return 0;                 /* BCM2712 */
  }
  return -1;
}

/* a Pi 5's block reads and writes memory through an address translator
   (its IOMMU 2, as Linux names them), which passes addresses unchanged
   while it is off, as the firmware leaves it. The driver gives physical
   addresses: with it on they would be another's memory, so not a picture
   is decoded then. */
#define MMU_CTRL       0x100
#define MMU_INFO       0x138
static const char * translator_off(void)
{
  volatile unsigned int * mmu = mynos_mapPhysical(0x1000005000UL, 1);
  unsigned int c;
  if (!mmu) return "the HEVC decoder's address translator not mapped";
  c = mmu[MMU_CTRL / 4];
  mynos_log("hevcd: the address translator: control %08x, %08x: %s\n", c, mmu[MMU_INFO / 4], c & 1 ? "on" : "off");
  return c & 1 ? "the HEVC decoder's address translator is on" : NULL;
}

static const char * up(void)
{
  unsigned int v = 0, max = 0;
  static int told;
  if (clocked) return NULL;
  if (!hw) {
    const char * e;
    if (pi5 && (e = translator_off())) return e;
    pm = mynos_mapPhysical(pi5 ? 0x107D200000UL : 0xFE100000UL, 1);
    ic = mynos_mapPhysical(pi5 ? 0x1000840000UL : 0xFEB10000UL, 1);
    hw = mynos_mapPhysical(pi5 ? 0x1000800000UL : 0xFEB00000UL, 16);
    if (!pm || !ic || !hw) { hw = NULL; return "the HEVC decoder's registers not mapped"; }
  }
  if (property(TAG_GET_MAX, CLOCK_HEVC, 0, 0, &max) < 0 || !max) return "the firmware does not know the HEVC decoder's clock";
  if (property(TAG_SET_STATE, CLOCK_HEVC, 1, 0, &v) < 0 || !(v & 1)) return "the HEVC decoder's clock not on";
  property(TAG_SET_RATE, CLOCK_HEVC, max, 0, &v);
  clocked = 1;
  guarded = 3;
  watchdog(1);
  if (!told) mynos_log("hevcd: the HEVC decoder: clock %u MHz, version %08x\n", v / 1000000, HW(VERSION));
  told = 1;
  *ic = IC_EN1 | IC_EN2;                    /* (nothing latched without them) */
  barrier();
  *ic = *ic & ~IC_ZERO;
  barrier();
  watchdog(0);
  return NULL;
}

static void down(void)
{
  unsigned int v;
  if (!clocked || D.broken) return;         /* (hanging: its clock not taken from under it) */
  clocked = 0;
  property(TAG_SET_STATE, CLOCK_HEVC, 0, 0, &v);
}

#define CMDS (512u * 1024u / sizeof(struct pihevc_cmd))

/* ---- a picture ---- */

static int wait_int(unsigned int bit)
{
  long long t0 = d1_now_us(), t;
  while (!(*ic & bit)) {
    t = d1_now_us() - t0;
    if (t > PHASE_US) return -1;
    if (t > 200) mynos_sleep(200);
  }
  *ic = (*ic & ~IC_ZERO & ~(IC_INT1 | IC_INT2)) | bit;
  barrier();
  return 0;
}

static void addr(unsigned int r, unsigned long a) { HW(r) = (unsigned int)(a >> 6); }
static void len(unsigned int r, size_t n) { HW(r) = (unsigned int)((n + 63) >> 6); }

static long long busy_total;                /* (the decoder's time at work, all sessions) */

static const char * run(const uint8_t * au, size_t n, const struct hevc_picture * pic)
{
  static char why[160];
  const struct hevc_sps * s = pic->sps;
  struct pihevc_layout * l = &D.lay[pic->surface];
  struct pihevc_job j;
  const char * err = NULL;
  size_t mv_stride = ((size_t)s->width + 63) & ~(size_t)63, mv_bytes = mv_stride * ((((size_t)s->height + 63) & ~(size_t)63) >> 4), area = (size_t)s->width * (size_t)s->height;
  size_t pus, cos;
  int i, tries;
  long long t0;
  pihevc_layout(s, l);
  if (s->width > MAX_DIM || s->height > MAX_DIM || l->bytes > (16u << 20)) return "a picture larger than the decoder takes here";
  if (area < 1920 * 1088) area = 1920 * 1088;
  D.has_mv[pic->surface] = 0;               /* (until they are written) */
  if (ram(&D.pic[pic->surface], l->bytes) < 0 || ram(&D.mv[pic->surface], mv_bytes) < 0 || ram(&D.bits, n + 128) < 0 ||
      ram(&D.cmds, CMDS * sizeof(struct pihevc_cmd)) < 0 || ram(&D.pu, area / 2) < 0 || ram(&D.coeff, area * 3 / 2) < 0) return "no memory for the decoder's pictures";
  memcpy(D.bits.v, au, n);
  memset(D.bits.v + n, 0, 64);
  clean(D.bits.v, n + 64);
  memset(&j, 0, sizeof j);
  j.cmd = (struct pihevc_cmd *)D.cmds.v;
  j.cap = CMDS;
  if (pihevc_build(&j, pic, D.bits.phys, &err) < 0) return err;
  clean(D.cmds.v, j.n * sizeof *j.cmd);
  D.has_mv[pic->surface] = j.write_mv;
  if (j.col >= 0 && (!D.has_mv[pic->refs[j.col].surface] || D.lay[pic->refs[j.col].surface].bytes != l->bytes)) return "the collocated picture has no motion vectors";
  /* the first phase, again with more memory if it had too little */
  for (tries = 0; ; tries++) {
    unsigned int st;
    pus = D.pu.bytes / j.rows & ~(size_t)63;
    cos = D.coeff.bytes / j.rows & ~(size_t)63;
    t0 = d1_now_us();
    addr(PUWBASE, D.pu.phys);
    len(PUWSTRIDE, pus);
    addr(COEFFWBASE, D.coeff.phys);
    len(COEFFWSTRIDE, cos);
    HW(CFNUM) = j.n;
    barrier();
    addr(CFBASE, D.cmds.phys);              /* (it starts) */
    barrier();
    if (wait_int(IC_INT1) < 0) {
      snprintf(why, sizeof why, "the HEVC decoder's first phase does not end (status %x, command %u of %u)", HW(STATUS), HW(CFSTATUS), j.n);
      D.broken = 1;
      return why;
    }
    D.us1 += d1_now_us() - t0;
    busy_total += d1_now_us() - t0;
    if (HW(CFSTATUS) == HW(CFNUM)) break;
    st = HW(STATUS) & 24;
    if (!st || tries == 6) { snprintf(why, sizeof why, "the bitstream: stopped at command %u of %u (status %x)", HW(CFSTATUS), j.n, HW(STATUS)); return why; }
    if (((st & 16) && ram(&D.pu, D.pu.bytes * 2) < 0) || ((st & 8) && ram(&D.coeff, D.coeff.bytes * 2) < 0)) return "no memory for the decoder's coefficients";
  }

  /* the second */
  t0 = d1_now_us();
  addr(PURBASE, D.pu.phys);
  len(PURSTRIDE, pus);
  addr(COEFFRBASE, D.coeff.phys);
  len(COEFFRSTRIDE, cos);
  addr(OUTYBASE, D.pic[pic->surface].phys);
  addr(OUTCBASE, D.pic[pic->surface].phys + l->chroma);
  len(OUTYSTRIDE, (size_t)l->col_rows * PIHEVC_COL);
  len(OUTCSTRIDE, (size_t)l->col_rows * PIHEVC_COL);
  for (i = 0; i < 16; i++) {                /* (those not there: the picture itself, an address of ours) */
    int f = i < pic->nrefs ? pic->refs[i].surface : pic->surface;
    if (!D.pic[f].v || D.lay[f].bytes != l->bytes) f = pic->surface;
    addr(REFS + 16 * (unsigned)i, D.pic[f].phys);
    len(REFS + 4 + 16 * (unsigned)i, (size_t)l->col_rows * PIHEVC_COL);
    addr(REFS + 8 + 16 * (unsigned)i, D.pic[f].phys + l->chroma);
    len(REFS + 12 + 16 * (unsigned)i, (size_t)l->col_rows * PIHEVC_COL);
  }
  HW(CONFIG2) = j.config2;
  HW(FRAMESIZE) = j.framesize;
  HW(CURRPOC) = j.currpoc;
  len(COLSTRIDE, mv_stride);
  len(MVSTRIDE, mv_stride);
  addr(MVBASE, j.write_mv ? D.mv[pic->surface].phys : 0);
  addr(COLBASE, j.col >= 0 ? D.mv[pic->refs[j.col].surface].phys : 0);
  barrier();
  HW(NUMROWS) = j.rows;                     /* (it starts) */
  barrier();
  if (wait_int(IC_INT2) < 0) { D.broken = 1; return "the HEVC decoder's second phase does not end"; }
  D.us2 += d1_now_us() - t0;
  busy_total += d1_now_us() - t0;
  D.pictures++;
  return NULL;
}

/* (the watchdog only while a picture is decoded, and off however it ends:
   it is there for a register read that never returns, not for an error) */
static const char * decode(const uint8_t * au, size_t n, const struct hevc_picture * pic)
{
  const char * e;
  if (!guarded) return run(au, n, pic);
  watchdog(1);
  e = run(au, n, pic);
  watchdog(0);
  guarded--;
  return e;
}

/* the picture chosen, as I420 in memory of w x h (its pitches w's and half) */
static void take(const struct hevc_shown * o, uint8_t * m, int w, int h)
{
  const struct pihevc_layout * l = &D.lay[o->surface];
  long long t0 = d1_now_us();
  int cw = (w + 1) / 2;
  fresh(D.pic[o->surface].v, l->bytes);
  pihevc_i420(l, D.pic[o->surface].v, o->depth, o->x, o->y, o->w, o->h, m, w, m + (size_t)w * (size_t)h,
              m + (size_t)w * (size_t)h + (size_t)cw * (size_t)((h + 1) / 2), cw);
  D.us_out += d1_now_us() - t0;
}

/* ---- decode/1's backend ---- */

static void give_out(void)
{
  for (;;) {
    unsigned char * m;
    struct d1_picture p;
    int slot;
    if (!D.waiting && !(D.waiting = hevc_next(&D.p, &D.shown))) return;
    /* (larger than the slots: refused at its decoding, not here; or no
       memory was found for it) */
    if (D.shown.w > D.w || D.shown.h > D.h || !D.pic[D.shown.surface].v) {
      hevc_release(&D.p, D.shown.surface);
      D.waiting = 0;
      continue;
    }
    if ((slot = d1_take(&m)) < 0) return;
    take(&D.shown, m, D.w, D.h);
    memset(&p, 0, sizeof p);
    p.slot = slot;
    p.pts = D.shown.pts;
    p.width = D.shown.w;
    p.height = D.shown.h;
    p.offset[1] = (long)D.w * D.h;
    p.offset[2] = p.offset[1] + (long)((D.w + 1) / 2) * ((D.h + 1) / 2);
    p.pitch[0] = D.w;
    p.pitch[1] = p.pitch[2] = (D.w + 1) / 2;
    d1_out(&p);
    hevc_release(&D.p, D.shown.surface);
    D.waiting = 0;
  }
}

static const char * h_open(void * c, const struct d1_stream * s, size_t * slot_bytes, int * layout, int * slots)
{
  const char * e;
  (void)c;
  if (D.broken) return "the HEVC decoder failed earlier";
  if (s->width < 8 || s->height < 8 || s->width > MAX_DIM || s->height > MAX_DIM) return "a size the decoder does not take";
  if (!(s->layouts & 1 << D1_I420)) return "I420 pictures only";
  if ((e = up())) return e;
  hevc_parser_free(&D.p);
  hevc_parser_init(&D.p);
  D.w = s->width; D.h = s->height;
  D.waiting = 0;
  D.pictures = D.skipped = 0;
  D.us1 = D.us2 = D.us_out = 0;
  *slot_bytes = (size_t)D.w * (size_t)D.h + 2 * (size_t)((D.w + 1) / 2) * (size_t)((D.h + 1) / 2);
  *layout = D1_I420;
  *slots = 4;
  return NULL;
}

static const char * one(const uint8_t * au, size_t n, long long pts)
{
  struct hevc_picture pic;
  const char * e;
  int r = hevc_parse_au(&D.p, au, n, pts, &pic);
  if (r < 0) {
    /* (one bad packet in a stream that went well: left out) */
    if (D.pictures == 0 || !strncmp(D.p.error, "SPS", 3)) return D.p.error;
    if (D.skipped++ < 5) mynos_log("hevcd: a packet left out: %s\n", D.p.error);
    return NULL;
  }
  if (r == 0) return NULL;
  /* (a picture that fails in a stream that went well: the next ones still
     decoded, unless the block itself hangs) */
  if ((e = decode(au, n, &pic)) && !D.broken && D.pictures > 0) {
    if (D.skipped++ < 5) mynos_log("hevcd: a picture lost: %s\n", e);
    e = NULL;
  }
  return e;
}

static const char * h_send(void * c, const uint8_t * au, size_t n, long long pts)
{
  const char * e;
  (void)c;
  if (D.broken) return "the HEVC decoder failed earlier";
  give_out();
  if ((e = one(au, n, pts))) return e;
  if (D.p.active.crop_w > D.w || D.p.active.crop_h > D.h) return "pictures larger than the container said";
  give_out();
  return NULL;
}

static const char * h_flush(void * c) { (void)c; hevc_flush(&D.p); give_out(); return NULL; }
static void h_more(void * c) { (void)c; give_out(); }

static const char * h_reset(void * c)
{
  (void)c;
  if (D.waiting) { hevc_release(&D.p, D.shown.surface); D.waiting = 0; }
  hevc_parser_reset(&D.p);
  return NULL;
}

static void h_close(void * c)
{
  h_reset(c);
  if (D.pictures) mynos_log("hevcd: %ld pictures: %lld + %lld us each, %lld to give it out\n", D.pictures, D.us1 / D.pictures, D.us2 / D.pictures, D.us_out / D.pictures);
  down();
  if (!D.broken) give_all_back();           /* (hanging: it may write yet) */
}

static long long h_busy(void * c) { (void)c; return busy_total; }
static int h_state(void * c) { (void)c; return D.broken ? 2 : 0; }
static int h_quit(void * c) { (void)c; down(); return 0; }

static const struct d1_backend backend = {
  .codecs = "hevc", .service = D1_SERVICE_HEVC, .max_width = MAX_DIM, .max_height = MAX_DIM, .profiles = 0, .layouts = 1 << D1_I420,
  /* (3840x2160 at 30: a Pi 400 decodes a picture of it in 25 ms, a Pi 500 in 18; 1080p in 7 and 5) */
  .rate = 3840LL * 2160 * 30,
  .name = "the Pi's HEVC decoder", .open = h_open, .send = h_send, .flush = h_flush, .reset = h_reset, .close = h_close, .quit = h_quit, .more = h_more,
  .busy = h_busy, .state = h_state };

/* ---- --test: a raw stream through the service, as mediad does ---- */

static struct {
  int ch, w, h, k;
  unsigned char * ring;
  size_t slot;
  char err[200];
} T;

/* a request, its reply read into r (*m: freed by the caller): 0, or -1 (T.err) */
static int ask(int kind, wire_writer * a, wire_reader * r, mynos_msg_t ** m, const void * ring, size_t len)
{
  wire_writer w;
  int bad;
  wire_writer_init(&w);
  wire_put_cstring(&w, D1_SERVICE);
  wire_put_int(&w, kind);
  if (a && a->len) {
    char * b = realloc(w.buf, w.len + a->len);
    if (!b) w.error = 1; else { w.buf = b; w.cap = w.len + a->len; memcpy(b + w.len, a->buf, a->len); w.len += a->len; }
  }
  bad = w.error || mynos_send(T.ch, w.buf, w.len, 0) < 0 || (ring && mynos_send(T.ch, (void *)ring, (unsigned int)len, MYNOS_IPC_SHARED) < 0) ||
    mynos_recv(T.ch, m, 0, 5000) < 0;
  wire_writer_free(&w);
  if (bad) { snprintf(T.err, sizeof T.err, "the service does not answer"); return -1; }
  wire_reader_init(r, (*m)->start, (*m)->size);
  if (wire_get_int(r) == 0) return 0;
  wire_get_cstring(r, T.err, sizeof T.err);
  mynos_freeMsg(m);
  return -1;
}

static int ask_unit(int kind)
{
  wire_reader r;
  mynos_msg_t * m;
  if (ask(kind, NULL, &r, &m, NULL, 0) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* the pictures there are: a line each */
static int pictures(void)
{
  for (;;) {
    wire_writer a;
    wire_reader r;
    mynos_msg_t * m;
    long long v[10];
    unsigned long long f = 0xcbf29ce484222325ull;   /* (FNV-1a over the I420 bytes) */
    int i, x, y, rc;
    wire_writer_init(&a);
    wire_put_bool(&a, 0);
    rc = ask(D1_RECEIVE, &a, &r, &m, NULL, 0);
    wire_writer_free(&a);
    if (rc < 0) return -1;
    if (!wire_get_bool(&r)) { mynos_freeMsg(&m); return 0; }
    for (i = 0; i < 10; i++) v[i] = wire_get_int(&r);
    mynos_freeMsg(&m);
    if (r.error || v[0] < 0 || v[0] > 3 || v[2] > T.w || v[3] > T.h) { snprintf(T.err, sizeof T.err, "a picture's reply"); return -1; }
    for (i = 0; i < 3; i++) {
      const unsigned char * b = T.ring + (size_t)v[0] * T.slot + v[4 + i];
      int w = i ? (int)(v[2] + 1) / 2 : (int)v[2], h = i ? (int)(v[3] + 1) / 2 : (int)v[3];
      for (y = 0; y < h; y++, b += v[7 + i]) for (x = 0; x < w; x++) f = (f ^ b[x]) * 0x100000001b3ull;
    }
    printf("%d %dx%d %016llx\n", T.k++, (int)v[2], (int)v[3], f);
  }
}

static int give(const uint8_t * au, size_t n)
{
  wire_writer a;
  wire_reader r;
  mynos_msg_t * m;
  int rc;
  wire_writer_init(&a);
  wire_put_int(&a, 0);
  wire_put_string(&a, (const char *)au, (unsigned int)n);
  rc = ask(D1_SEND, &a, &r, &m, NULL, 0);
  wire_writer_free(&a);
  if (rc < 0) return -1;
  mynos_freeMsg(&m);
  return pictures();
}

/* each access unit (from the sets or a picture's first slice on) to f;
   its first failure */
static int units(const uint8_t * b, size_t n, int (*f)(const uint8_t *, size_t))
{
  size_t i, start = 0;
  int seen = 0;
  for (i = 0; i + 5 < n; i++) if (b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1) {
    int type = b[i + 3] >> 1 & 63, layer = (b[i + 3] & 1) << 5 | b[i + 4] >> 3;
    if (layer == 0 && seen && ((type <= 31 && b[i + 5] & 0x80) || (type >= 32 && type <= 35) || type == 39)) {
      if (f(b + start, i - start) < 0) return -1;
      start = i;
      seen = 0;
    }
    if (layer == 0 && type <= 31) seen = 1;
    i += 2;
  }
  return f(b + start, n - start);
}

/* (the stream's size, as a container would say it: its first picture's) */
static int size_of(const uint8_t * au, size_t n)
{
  struct hevc_picture pic;
  if (hevc_parse_au(&D.p, au, n, 0, &pic) <= 0) return 0;
  T.w = pic.sps->crop_w;
  T.h = pic.sps->crop_h;
  return -1;
}

static int test(const char * path)
{
  FILE * f = fopen(path, "rb");
  uint8_t * b = NULL;
  size_t n = 0, bytes;
  wire_writer a;
  wire_reader r;
  mynos_msg_t * m;
  long long t0;
  int port, rc = -1;
  if (f) { fseek(f, 0, SEEK_END); n = (size_t)ftell(f); rewind(f); }
  if (!f || !(b = malloc(n + 8)) || fread(b, 1, n, f) != n) { printf("hevcd: %s not read\n", path); return 1; }
  fclose(f);
  hevc_parser_init(&D.p);
  units(b, n, size_of);
  if (!T.w) { printf("hevcd: no picture to decode: %s\n", D.p.error); return 1; }
  if ((port = mynos_registryLookUp(D1_SERVICE_HEVC)) < 0 || (T.ch = mynos_connectToPort(port)) < 0) { printf("hevcd: the service is not there\n"); return 1; }
  t0 = d1_now_us();
  wire_writer_init(&a);
  wire_put_int(&a, T.w);
  wire_put_int(&a, T.h);
  wire_put_cstring(&a, "hevc");
  wire_put_int(&a, 0);
  wire_put_int(&a, 0);
  wire_put_int(&a, 1 << D1_I420);
  if (ask(D1_OPEN, &a, &r, &m, NULL, 0) == 0) {
    T.slot = (size_t)wire_get_int(&r);
    mynos_freeMsg(&m);
    bytes = (4 * T.slot + 4095) & ~(size_t)4095;
    T.ring = aligned_alloc(4096, bytes);
    wire_writer_free(&a);
    wire_writer_init(&a);
    wire_put_int(&a, 4);
    if (T.ring && ask(D1_RING, &a, &r, &m, T.ring, bytes) == 0) {
      mynos_freeMsg(&m);
      rc = units(b, n, give);
      if (rc == 0 && (rc = ask_unit(D1_FLUSH)) == 0) rc = pictures();
    }
  }
  if (rc < 0) printf("hevcd: %s\n", T.err);
  ask_unit(D1_CLOSE);
  printf("hevcd: %d pictures in %lld ms\n", T.k, (d1_now_us() - t0) / 1000);
  return rc < 0;
}

int main(int argc, char ** argv)
{
  char word[8];
  if (argc == 3 && !strcmp(argv[1], "--test")) return test(argv[2]);
  if (probe() < 0) return MYNOS_EXIT_NO_DEVICE;
  /* (not offered at all then: mediad says it plays HEVC where the name is) */
  if (mynos_switch("hevc", word, sizeof word) && !strcmp(word, "off")) return MYNOS_EXIT_NO_DEVICE;
  return d1_serve(&backend, NULL) < 0;
}

#else
int main(void) { return MYNOS_EXIT_NO_DEVICE; }   /* (a Raspberry Pi 4's and 5's only) */
#endif
