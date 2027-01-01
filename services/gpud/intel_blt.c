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
 * intel_blt.c: the blitter (BCS) of an Intel GPU, gpud's (mynos-rawl.5;
 * doc/decisions/gpu.md, "Intel"): /etc/drivers/gpublt.
 *
 * Its ring, its batches, their fences: intel_ring.c. One gpu/1 submit is
 * one batch: its jobs (XY_SRC_COPY_BLT, XY_COLOR_BLT, 32 bits a pixel,
 * linear). A hang (200 ms): no more jobs; gpud's clients then do their
 * work in software.
 *
 * The blitter copies and fills; it does not scale, convert YUV nor blend
 * (gpu/1's caps say so: only copy and fill).
 *
 * From Intel's PRMs: Ivy Bridge Vol. 1 part 4, the blitter; Skylake/Kaby
 * Lake Vol. 2a, its commands.
 */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "intel_int.h"
#include "intel_regs.h"

#if defined __x86_64__

#define HANG_US     200000
#define FENCE_DW    RG_FENCE_DW
#define FLUSH_DW    RG_FLUSH_DW
#define STAMP0_DW   RG_STAMP0_DW                /* the probe's GT stamps (RING_TIMESTAMP): the batch begun, */
#define STAMP1_DW   RG_STAMP1_DW                /* its jobs and the barrier's flush done */
#define TEST_BYTES  (2ul << 20)

static struct ig_mem ta, tb;
static struct ig_ring E = {
  .name = "the blitter", .base = BLT_RING_BASE, .hws_gen7 = BLT_HWS_PGA_GEN7, .reset = GEN6_GRDOM_BLT,
  .fault_gen7 = GEN6_RING_FAULT_BCS, .hang_us = HANG_US
};
static int live, coherent = -1, fw_held;
static unsigned long jobs;
static unsigned long long bytes_moved, batch_bytes;
static long long us_per_mb = 220;              /* (the TravelMate's; the ladder's own once measured) */

int ig_blt_live(void) { return live && !E.hung; }
int ig_coherent(void) { return coherent; }

static int gen9(void) { return ig_info()->gen >= 9; }

static int batch_begin(void)
{
  if (!live) return -1;
  if (!E.batch_open) batch_bytes = 0;
  return rg_begin(&E);
}

/* an address as a 4 KB aligned base and the pixel (x, y) from it, rows
   pitch bytes apart (the blitter's coordinates: 16 bits) */
static int xy(unsigned long long a, unsigned int pitch, unsigned long long * base, unsigned int * x, unsigned int * y)
{
  unsigned int off = (unsigned int)(a & 4095);
  if ((a & 3) || (pitch & 3) || pitch < 4 || pitch > 32764) return -1;
  *base = a & ~4095ull;
  *y = off / pitch;
  *x = (off % pitch) / 4;
  return 0;
}

int ig_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
            unsigned int row_bytes, unsigned int rows)
{
  unsigned long long db, sb;
  unsigned int dx, dy, sx, sy, w = row_bytes / 4;
  if (!rows || !w || (row_bytes & 3) || xy(dst, dpitch, &db, &dx, &dy) < 0 || xy(src, spitch, &sb, &sx, &sy) < 0 ||
      dx + w > 32767 || sx + w > 32767 || dy + rows > 32767 || sy + rows > 32767) return -1;
  if (batch_begin() < 0 || rg_room(&E, 10) < 0) return -1;
  rg_emit(&E, XY_SRC_COPY_BLT | BLT_WRITE_ALPHA | BLT_WRITE_RGB | (gen9() ? 8 : 6));
  rg_emit(&E, BLT_DEPTH_32 | BLT_ROP_SRC_COPY | dpitch);
  rg_emit(&E, dy << 16 | dx);
  rg_emit(&E, (dy + rows) << 16 | (dx + w));
  rg_emit(&E, (unsigned int)db);
  if (gen9()) rg_emit(&E, (unsigned int)(db >> 32));
  rg_emit(&E, sy << 16 | sx);
  rg_emit(&E, spitch);
  rg_emit(&E, (unsigned int)sb);
  if (gen9()) rg_emit(&E, (unsigned int)(sb >> 32));
  jobs++;
  bytes_moved += (unsigned long long)row_bytes * rows;
  batch_bytes += (unsigned long long)row_bytes * rows;
  return 0;
}

int ig_fill(unsigned long long dst, unsigned int pitch, unsigned int row_bytes, unsigned int rows, unsigned int colour)
{
  unsigned long long db;
  unsigned int dx, dy, w = row_bytes / 4;
  if (!rows || !w || (row_bytes & 3) || xy(dst, pitch, &db, &dx, &dy) < 0 || dx + w > 32767 || dy + rows > 32767) return -1;
  if (batch_begin() < 0 || rg_room(&E, 8) < 0) return -1;
  rg_emit(&E, XY_COLOR_BLT | BLT_WRITE_ALPHA | BLT_WRITE_RGB | (gen9() ? 5 : 4));
  rg_emit(&E, BLT_DEPTH_32 | BLT_ROP_COLOR_COPY | pitch);
  rg_emit(&E, dy << 16 | dx);
  rg_emit(&E, (dy + rows) << 16 | (dx + w));
  rg_emit(&E, (unsigned int)db);
  if (gen9()) rg_emit(&E, (unsigned int)(db >> 32));
  rg_emit(&E, colour);
  if (gen9()) rg_emit(&E, MI_NOOP);                    /* (7 dwords: an even count keeps the tail on 8 bytes) */
  jobs++;
  bytes_moved += (unsigned long long)row_bytes * rows;
  batch_bytes += (unsigned long long)row_bytes * rows;
  return 0;
}

unsigned int ig_fence(void)
{
  E.due_us = (long long)(batch_bytes >> 10) * us_per_mb >> 10;
  return rg_fence(&E);
}

int ig_done(unsigned int s) { return rg_done(&E, s); }
int ig_wait(unsigned int s, unsigned int us) { return rg_wait(&E, s, us); }

/* ---- the ladder ---- */

/* the batch's fence, waited for 200 ms: its time in us, or -1 */
static long long run(const char * what)
{
  long long t0 = ig_now_us();
  unsigned int s = ig_fence();
  if (ig_wait(s, HANG_US + 50000) < 0) {
    rc_say("the blitter: %s: its fence %u not reached\n", what, s);
    if (!E.hung) rg_hang(&E, what);
    return -1;
  }
  return ig_now_us() - t0;
}

static unsigned int pat(unsigned int i, unsigned int k) { return (i * 2654435761u) ^ (k * 0x9E3779B9u) ^ 0x80000000u; }

static int ladder(void)
{
  volatile unsigned int * a = (volatile unsigned int *)ta.cpu, * b = (volatile unsigned int *)tb.cpu;
  unsigned int i, bad, x, y;
  long long t;
  /* 1: the ring: a batch of a barrier and the fence only */
  E.trace_csb = 1;
  if (batch_begin() < 0) return -1;
  if ((t = run("the ring's test")) < 0) return -1;
  rc_say("the blitter's ring: a batch's fence %u in %lld us (the flush's word %08x)\n", E.submitted, t, rg_hws(&E, FLUSH_DW));
  rg_state(&E, "after the ring's test");
  /* 2: a fill, 4 KB */
  memset((void *)a, 0, 8192);
  ig_clflush(a, 8192);
  if (ig_fill(ta.gpu, 128, 128, 32, 0xFF336699u) < 0 || (t = run("a fill")) < 0) return -1;
  ig_clflush(a, 8192);
  for (i = 0, bad = 0; i < 1024; i++) if (a[i] != 0xFF336699u) bad++;
  rc_say("the blitter: a 4 KB fill in %lld us: %s (%u of 1024 wrong, the next word %08x)\n", t, bad || a[1024] ? "WRONG" : "right",
         bad, a[1024]);
  if (bad || a[1024]) { rc_say("the blitter: the fill's first words %08x %08x\n", a[0], a[1]); return -1; }
  /* 3: a copy, 4 KB, compared */
  for (i = 0; i < 1024; i++) a[i] = pat(i, 1);
  memset((void *)b, 0, 8192);
  ig_clflush(a, 4096); ig_clflush(b, 8192);
  if (ig_copy(tb.gpu, 128, ta.gpu, 128, 128, 32) < 0 || (t = run("a copy")) < 0) return -1;
  ig_clflush(b, 8192);
  for (i = 0, bad = 0; i < 1024; i++) if (b[i] != pat(i, 1)) bad++;
  rc_say("the blitter: a 4 KB copy in %lld us: %s (%u of 1024 wrong, the next word %08x)\n", t, bad || b[1024] ? "WRONG" : "right",
         bad, b[1024]);
  if (bad || b[1024]) { rc_say("the blitter: the copy's first words %08x %08x (sent %08x %08x)\n", b[0], b[1], pat(0, 1), pat(1, 1)); return -1; }
  /* 3b: a rectangle between pitches, off the pages' starts: 100 x 20
     from (5, 3), rows 512 bytes apart, to (9, 7), rows 1024 apart */
  for (i = 0; i < 64 * 128; i++) a[i] = pat(i, 2);
  memset((void *)b, 0, 64 * 1024);
  ig_clflush(a, 64 * 512); ig_clflush(b, 64 * 1024);
  if (ig_copy(tb.gpu + 7 * 1024 + 9 * 4 + 4096, 1024, ta.gpu + 3 * 512 + 5 * 4 + 4096, 512, 400, 20) < 0 ||
      (t = run("a copy between pitches")) < 0) return -1;
  ig_clflush(b, 64 * 1024);
  for (y = 0, bad = 0; y < 40; y++)
    for (x = 0; x < 256; x++) {
      unsigned int got = b[1024 + y * 256 + x];
      int in = y >= 7 && y < 27 && x >= 9 && x < 109;
      unsigned int want = in ? pat(1024 + (y - 7 + 3) * 128 + (x - 9 + 5), 2) : 0;
      if (got != want) bad++;
    }
  rc_say("the blitter: a 100x20 copy between pitches 512 and 1024 in %lld us: %s (%u wrong in and around it)\n", t,
         bad ? "WRONG" : "right", bad);
  if (bad) return -1;
  /* 4: whether the GT sees the processor's caches: a source written to
     memory, then again in the cache only; a destination read into the
     cache before the GPU writes it */
  {
    int reads, writes;
    for (i = 0; i < 1024; i++) a[i] = pat(i, 3);
    ig_clflush(a, 4096);
    for (i = 0; i < 1024; i++) a[i] = pat(i, 4);           /* (in the cache alone) */
    memset((void *)b, 0, 4096);
    ig_clflush(b, 4096);
    if (ig_copy(tb.gpu, 128, ta.gpu, 128, 128, 32) < 0 || run("the caches' test (reads)") < 0) return -1;
    ig_clflush(b, 4096);
    for (i = 0, bad = 0, x = 0; i < 1024; i++) { if (b[i] != pat(i, 4)) bad++; if (b[i] == pat(i, 3)) x++; }
    reads = !bad;
    rc_say("the blitter: the GT's reads %s the processor's caches (%u of 1024 words the cache's, %u memory's)\n",
           reads ? "see" : "do NOT see", 1024 - bad, x);
    ig_clflush(a, 4096);
    for (i = 0; i < 1024; i++) b[i] = 0x11111111u;
    ig_clflush(b, 4096);
    for (i = 0, x = 0; i < 1024; i++) x += b[i];             /* (b's lines in the cache) */
    if (ig_copy(tb.gpu, 128, ta.gpu, 128, 128, 32) < 0 || run("the caches' test (writes)") < 0) return -1;
    for (i = 0, bad = 0; i < 1024; i++) if (b[i] != pat(i, 4)) bad++;
    writes = !bad;
    ig_clflush(b, 4096);
    for (i = 0, y = 0; i < 1024; i++) if (b[i] != pat(i, 4)) y++;
    rc_say("the blitter: the GT's writes %s by the processor's caches (%u of 1024 stale; after a flush %u wrong)\n",
           writes ? "seen" : "NOT seen", bad, y);
    if (y) return -1;
    coherent = reads && writes;
    rc_say("the blitter: the GT %s coherent with the processor's caches%s\n", coherent ? "is" : "is NOT",
           coherent ? "" : ": gpu/1's clients write back what the GPU reads (caps' bit 64)");
  }
  /* 5: 2 MB copied, four times, timed, against the processor's memcpy */
  {
    long long best = -1, cpu = -1;
    int k;
    for (i = 0; i < TEST_BYTES / 4; i++) a[i] = pat(i, 5);
    ig_clflush(a, TEST_BYTES);
    for (k = 0; k < 4; k++) {
      memset((void *)b, 0, TEST_BYTES);
      ig_clflush(b, TEST_BYTES);
      if (ig_copy(tb.gpu, 4096, ta.gpu, 4096, 4096, (unsigned)(TEST_BYTES / 4096)) < 0 || (t = run("a 2 MB copy")) < 0) return -1;
      if (best < 0 || t < best) best = t;
      us_per_mb = best >> 1 ? best >> 1 : 1;   /* (a wait that slept past it: the next is spun, and right) */
    }
    ig_clflush(b, TEST_BYTES);
    for (i = 0, bad = 0; i < TEST_BYTES / 4; i++) if (b[i] != pat(i, 5)) bad++;
    for (k = 0; k < 4; k++) {
      long long t0 = ig_now_us();
      memcpy((void *)b, (const void *)a, TEST_BYTES);
      t = ig_now_us() - t0;
      if (cpu < 0 || t < cpu) cpu = t;
    }
    rc_say("the blitter: 2 MB copied in %lld us (%lld MB/s), %s (%u words wrong); the processor's memcpy %lld us (%lld MB/s)\n",
           best, best > 0 ? 2000000ll / best : 0, bad ? "WRONG" : "right", bad, cpu, cpu > 0 ? 2000000ll / cpu : 0);
    if (bad) return -1;
  }
  E.trace_csb = 0;
  return 0;
}

int ig_blt_up(void)
{
  long long t0 = ig_now_us();
  live = 0; coherent = -1;
  jobs = 0; bytes_moved = 0;
  if (ig_alloc(TEST_BYTES, "the blitter's tests (a)", &ta) < 0 || ig_alloc(TEST_BYTES, "the blitter's tests (b)", &tb) < 0 ||
      rg_up(&E) < 0) {
    rc_say("the blitter: not up (%s)\n", E.why_not[0] ? E.why_not : "no memory");
    ig_blt_down();
    return -1;
  }
  live = 1;
  if (ladder() < 0) {
    if (!E.why_not[0]) snprintf(E.why_not, sizeof E.why_not, "a self-test wrong");
    live = 0;
    rc_say("the blitter: not up (%s)\n", E.hung ? "hung in a self-test" : E.why_not);
    rg_state(&E, "the ladder failed");
    ig_blt_down();
    return -1;
  }
  rc_say("the blitter: up in %lld ms (%s)\n", (ig_now_us() - t0) / 1000, gen9() ? "execlists" : "its legacy ring");
  /* gpubltfw: forcewake held from here to the blitter's end (the GT
     never in RC6 between batches) */
  if (mynos_switch("gpubltfw", NULL, 0) && ig_fw_get() == 0) {
    fw_held = 1;
    rc_say("gpubltfw: forcewake held while the blitter is up\n");
  }
  return 0;
}

/* ---- the probe: a batch's phases (round 29c: ~7 ms a batch on the Y11,
   4 us on the TravelMate). Each phase timed on the cycle counter, and on
   the GT's RING_TIMESTAMP: read by the processor at its points, stored by
   the GT itself (MI_STORE_REGISTER_MEM) when the batch begins and when its
   job and barrier are done. Six batches of a 4 KB fill, 20 ms apart (the
   GT may sleep between, as between displayd's frames): three watched by
   the processor spinning, three sleeping 1 ms between looks (gpud's
   waits after their spin). Then the service path, gpu/1's own ---- */

static long long ts_per_ms;                     /* the GT's timestamp's ticks a ms (0: it does not run) */

static unsigned int ts_rd(void) { return ig_rreg(RING_TIMESTAMP(E.base)); }

static void ts_calibrate(void)
{
  unsigned int a, b;
  long long t0, t1;
  ts_per_ms = 0;
  if (ig_fw_get() < 0) return;
  t0 = ig_now_us(); a = ts_rd();
  mynos_sleep(10000);
  t1 = ig_now_us(); b = ts_rd();
  ig_fw_put();
  if (t1 > t0 && b != a) ts_per_ms = (long long)(b - a) * 1000 / (t1 - t0);
}

struct phases {
  unsigned int rc, ts_elsp, ts_fence, g0, g1;
  long long fw0, fw1, elsp, active, flush, fence, idle;
};

/* us after ELSP, or "never" */
static const char * cpu_at(char * b, long long t, long long elsp)
{
  if (t < 0) snprintf(b, 24, "never");
  else snprintf(b, 24, "+%lld", t - elsp);
  return b;
}

/* the GT's ticks from the processor's read after ELSP, in us */
static const char * gt_at(char * b, unsigned int ts, unsigned int ts_elsp)
{
  long long t;
  if (!ts_per_ms) snprintf(b, 24, "?");
  else if (!ts) snprintf(b, 24, "never");
  else {
    t = (long long)(int)(ts - ts_elsp) * 10000 / ts_per_ms;
    snprintf(b, 24, "%s%lld.%lld", t < 0 ? "-" : "+", (t < 0 ? -t : t) / 10, (t < 0 ? -t : t) % 10);
  }
  return b;
}

static int probe_batch(int sleepy, struct phases * p)
{
  unsigned int s, head0;
  long long end, t;
  memset(p, 0, sizeof *p);
  p->active = p->flush = p->fence = p->idle = -1;
  if (rg_retire(&E, 1) < 0) return -1;
  p->rc = ig_rc_state();
  p->fw0 = ig_now_us();
  if (ig_fw_get() < 0) return -1;
  p->fw1 = ig_now_us();
  E.H[STAMP0_DW] = 0; E.H[STAMP1_DW] = 0;
  ig_clflush(&E.H[STAMP0_DW], 16);
  E.stamps = 1;
  if (ig_fill(ta.gpu, 128, 128, 32, 0xFF00FF00u) < 0) { E.stamps = 0; ig_fw_put(); return -1; }
  head0 = E.batch_start;
  s = ig_fence();
  p->elsp = ig_now_us();
  p->ts_elsp = ts_rd();
  E.stamps = 0;
  end = p->elsp + 50000;
  for (;;) {
    t = ig_now_us();
    if (p->active < 0) {
      if (gen9()) rg_csb_poll(&E);
      if ((gen9() && (E.csb_active || E.csb_idle)) || (ig_rreg(RING_HEAD(E.base)) & HEAD_ADDR) != head0) p->active = t;
    }
    if (p->flush < 0 && (int)(rg_hws(&E, FLUSH_DW) - s) >= 0) p->flush = t;
    if (p->fence < 0 && (int)(rg_hws(&E, FENCE_DW) - s) >= 0) { p->fence = t; p->ts_fence = ts_rd(); }
    if (p->idle < 0) {
      if (gen9()) { rg_csb_poll(&E); if (E.csb_idle) p->idle = t; }
      else if ((ig_rreg(RING_HEAD(E.base)) & HEAD_ADDR) == E.wpos) p->idle = t;
    }
    if ((p->active >= 0 && p->flush >= 0 && p->fence >= 0 && p->idle >= 0) || t > end) break;
    if (sleepy) mynos_sleep(1000);
  }
  p->g0 = rg_hws(&E, STAMP0_DW);
  p->g1 = rg_hws(&E, STAMP1_DW);
  if (rg_retire(&E, 1) < 0) { ig_fw_put(); return -1; }
  ig_fw_put();
  return 0;
}

/* gpu/1's own path, as displayd's submits take it: from the job's call
   (forcewake from none, the batch before ended) to gpud's wait seeing
   the fence */
static void probe_service(const char * v)
{
  long long f[3], c[3], t0, best;
  unsigned int s;
  int k;
  for (k = -1; k < 3; k++) {                   /* (the first, from RC6, not counted: then as between frames) */
    if (!k) mynos_sleep(15000);
    t0 = ig_now_us();
    if (ig_fill(ta.gpu, 128, 128, 32, 0xFF112233u) < 0) return;
    s = ig_fence();
    if (ig_wait(s, HANG_US + 50000) < 0) { rc_say("the blitter's service path (%s): a fill's fence not reached\n", v); return; }
    if (k >= 0) f[k] = ig_now_us() - t0;
  }
  for (k = 0; k < 3; k++) {
    mynos_sleep(15000);
    t0 = ig_now_us();
    if (ig_copy(tb.gpu, 4096, ta.gpu, 4096, 4096, (unsigned)(TEST_BYTES / 4096)) < 0) return;
    s = ig_fence();
    if (ig_wait(s, HANG_US + 50000) < 0) { rc_say("the blitter's service path (%s): a copy's fence not reached\n", v); return; }
    c[k] = ig_now_us() - t0;
  }
  best = c[0] < c[1] ? c[0] : c[1];
  if (c[2] < best) best = c[2];
  rc_say("the blitter's service path (%s): a 4 KB fill after 15 ms idle in %lld us, then two back to back in %lld and %lld us; "
         "2 MB copies, each after 15 ms idle, in %lld, %lld, %lld us (the best %lld MB/s); each from the job's call to gpud's "
         "wait seeing the fence\n", v, f[0], f[1], f[2], c[0], c[1], c[2], best > 0 ? 2000000ll / best : 0);
}

void ig_blt_probe(void)
{
  struct phases p;
  char a[7][24];
  unsigned int rc6a;
  int k;
  const char * v = ig_variant()[0] ? ig_variant() : "the default";
  if (!live || E.hung || !ta.cpu || !tb.cpu) return;
  ts_calibrate();
  rc6a = ig_rreg(GEN6_GT_GFX_RC6);
  if (ts_per_ms) rc_say("the blitter's probe (%s): the GT's RING_TIMESTAMP at %lld.%03lld MHz (against the cycle counter); "
                        "waits spun for %u us before sleeping\n", v, ts_per_ms / 1000, ts_per_ms % 1000, ig_spin_us);
  else rc_say("the blitter's probe (%s): the GT's RING_TIMESTAMP does not run: its stamps left out; waits spun for %u us\n",
              v, ig_spin_us);
  ig_fw_hold(0);                               /* (from RC6, each) */
  for (k = 0; k < 6 && !E.hung; k++) {
    int sleepy = k >= 3;
    mynos_sleep(20000);
    if (probe_batch(sleepy, &p) < 0) { rc_say("the blitter's phases (%s): batch %d not done\n", v, k + 1); break; }
    rc_say("the blitter's phases (%s; %s, batch %d): the GT in %s before; forcewake asked to acked %lld us, ELSP %lld us "
           "after; on the GT's clock: begun %s, its fill and barrier done %s us after ELSP; seen by the processor: %s %s, "
           "the barrier's word %s, the fence %s, %s %s us (the GT's clock then %s)\n",
           v, sleepy ? "watched sleeping 1 ms between looks" : "watched spinning", k % 3 + 1, ig_rc_name(p.rc),
           p.fw1 - p.fw0, p.elsp - p.fw1, gt_at(a[0], p.g0, p.ts_elsp), gt_at(a[1], p.g1, p.ts_elsp),
           gen9() ? "active (the CSB)" : "begun (its head moved)", cpu_at(a[2], p.active, p.elsp),
           cpu_at(a[3], p.flush, p.elsp), cpu_at(a[4], p.fence, p.elsp), gen9() ? "idle (the CSB)" : "the head at the tail",
           cpu_at(a[5], p.idle, p.elsp), p.fence >= 0 ? gt_at(a[6], p.ts_fence, p.ts_elsp) : "-");
  }
  if (!mynos_switch("gpubltslow", NULL, 0)) ig_fw_hold(1);
  if (!E.hung) probe_service(v);
  if (!E.hung && ig_fw_get() == 0) {
    ig_power_log("after the probe");
    ig_fw_put();
  }
  rc_say("the blitter's probe (%s): RC6's residency counter %u more over it\n", v, ig_rreg(GEN6_GT_GFX_RC6) - rc6a);
  ig_free(&ta);
  ig_free(&tb);
}

void ig_blt_down(void)
{
  if (E.started) {
    rg_down(&E);
    if (fw_held) { fw_held = 0; ig_fw_put(); }
    rc_say("the blitter: stopped (%lu batches, %lu jobs, %llu MB; a batch's end at most %lld us after its hand-over)\n",
           E.batches, jobs, bytes_moved >> 20, E.worst_us);
  }
  live = 0;
  if (ta.cpu) ig_free(&ta);
  if (tb.cpu) ig_free(&tb);
}

void ig_blt_status(char * out, int n)
{
  if (live && !E.hung)
    snprintf(out, (size_t)n, "the blitter: up (%s): %lu batches, %lu jobs, %llu MB; a batch's end %lld us on average, "
             "%lld at most; the GT %s the processor's caches",
             gen9() ? "execlists" : "its legacy ring", E.batches, jobs, bytes_moved >> 20, E.batches ? E.sum_us / (long long)E.batches : 0,
             E.worst_us, coherent > 0 ? "sees" : coherent == 0 ? "does NOT see" : "? (untested)");
  else if (E.hung) snprintf(out, (size_t)n, "the blitter: hung, stopped (after %lu batches)", E.batches);
  else if (E.why_not[0]) snprintf(out, (size_t)n, "the blitter: not up (%s)", E.why_not);
  else snprintf(out, (size_t)n, "the blitter: off (no /etc/drivers/gpublt)");
}

#else

int ig_blt_live(void) { return 0; }
int ig_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
            unsigned int row_bytes, unsigned int rows)
{ (void)dst; (void)dpitch; (void)src; (void)spitch; (void)row_bytes; (void)rows; return -1; }
int ig_fill(unsigned long long dst, unsigned int pitch, unsigned int row_bytes, unsigned int rows, unsigned int colour)
{ (void)dst; (void)pitch; (void)row_bytes; (void)rows; (void)colour; return -1; }
unsigned int ig_fence(void) { return 0; }
int ig_done(unsigned int s) { (void)s; return 1; }
int ig_wait(unsigned int s, unsigned int us) { (void)s; (void)us; return 0; }
void ig_blt_probe(void) { }

#endif
