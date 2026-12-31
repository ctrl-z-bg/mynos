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
 * Ivy Bridge (Gen7): its legacy ring buffer (RING_START, _CTL, _HEAD,
 * _TAIL at 0x22030-0x2203C), its status page at BLT_HWS_PGA_GEN7. Gen9's
 * family: execlists (no GuC): a logical ring context (its per-process
 * status page, its register state: the ring's head, tail, start and
 * control, the PPGTT's directories), handed to the engine through its
 * submit port (ELSP), its events read in the context status buffer (CSB).
 * Execlists run in a PPGTT: gpud's is an alias of its window of the
 * global GTT (intel_core.c).
 *
 * The ring is 256 KB in system memory mapped in the window. One gpu/1
 * submit is one batch: its jobs (XY_SRC_COPY_BLT, XY_COLOR_BLT, 32 bits a
 * pixel, linear), then a barrier (MI_FLUSH_DW, its post-sync write) and
 * the fence (MI_STORE_DATA_IMM into the status page, through the global
 * GTT), polled. A batch is handed over only when the engine has finished
 * the one before (Gen9: its context switched out, the CSB's idle event):
 * no lite restores, so the context's ring tail is never raced. Forcewake
 * is held from a batch's hand-over to its end. A batch not done in 200 ms
 * is a hang: the engine stopped and reset (GDRST's blitter bit), no more
 * jobs; gpud's clients then do their work in software.
 *
 * The blitter copies and fills; it does not scale, convert YUV nor blend
 * (gpu/1's caps say so: only copy and fill).
 *
 * From Intel's PRMs (Ivy Bridge Vol. 1 part 4, the blitter; Vol. 1 part 3,
 * the command streamer; Skylake/Kaby Lake Vol. 2a commands, Vol. 7 the
 * execlists and the context image) and Linux's i915 (MIT):
 * intel_ring_submission.c's xcs_resume, intel_execlists_submission.c's
 * enable_execlists, set_offsets (gen8_xcs_offsets) and process_csb,
 * gen8_engine_reset_prepare.
 */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "intel_int.h"
#include "intel_regs.h"

#if defined __x86_64__

#define B           BLT_RING_BASE
#define RING_BYTES  (256u << 10)
#define HANG_US     200000
#define FENCE_DW    0x40                       /* (the status page's dwords: the CSB's mirror is 0x10-0x1F) */
#define FLUSH_DW    0x42
#define STAMP0_DW   0x48                       /* the probe's GT stamps (RING_TIMESTAMP): the batch begun, */
#define STAMP1_DW   0x4A                       /* its jobs and the barrier's flush done */
#define TEST_BYTES  (2ul << 20)

static struct ig_mem ring, hws, ctx, ta, tb;
static volatile unsigned int * R, * H, * ST;  /* the ring, the status page, the context's register state */
static int started, live, hung, coherent = -1;
static unsigned int wpos, batch_start;
static int batch_open, busy;
static unsigned int seq, submitted;
static long long t_submit;
static unsigned long long desc;
static unsigned int csb_rp;
static int csb_idle, csb_active, csb_quiet_said, trace_csb;
static int stamps, fw_held;
static unsigned long batches, jobs;
static unsigned long long bytes_moved;
static long long worst_us, sum_us;
static char why_not[160];

int ig_blt_live(void) { return live && !hung; }
int ig_coherent(void) { return coherent; }

static int gen9(void) { return ig_info()->gen >= 9; }

static unsigned int hws_rd(int dw)
{
  ig_clflush(&H[dw], 4);
  return H[dw];
}

/* ---- the ring ---- */

static void emit(unsigned int v)
{
  R[wpos / 4] = v;
  wpos += 4;
  if (wpos == RING_BYTES) wpos = 0;
}

/* n dwords in one piece: what is left before the ring's end NOOPs, else */
static int room(unsigned int n)
{
  unsigned int used = (wpos - batch_start + RING_BYTES) % RING_BYTES;
  if (used + n * 4 + 8192 > RING_BYTES) return -1;      /* (a batch never past the ring's size) */
  if (wpos + n * 4 > RING_BYTES) while (wpos) emit(MI_NOOP);
  return 0;
}

static void flush_ring(unsigned int from, unsigned int to)
{
  if (to >= from) ig_clflush(R + from / 4, to - from);
  else { ig_clflush(R + from / 4, RING_BYTES - from); ig_clflush(R, to); }
}

/* the context status buffer's new events (Gen9): idle seen? */
static void csb_poll(void)
{
  unsigned int ptr = ig_rreg(RING_CONTEXT_STATUS_PTR(B)), wp = ptr & GEN8_CSB_PTR_MASK, moved = 0;
  if (wp >= GEN8_CSB_ENTRIES) return;
  while (csb_rp != wp) {
    unsigned int lo, hi;
    csb_rp = (csb_rp + 1) % GEN8_CSB_ENTRIES;
    lo = ig_rreg(RING_CONTEXT_STATUS_BUF_LO(B, csb_rp));
    hi = ig_rreg(RING_CONTEXT_STATUS_BUF_HI(B, csb_rp));
    if (trace_csb) rc_trace("  CSB[%u]: %08x %08x%s%s%s%s%s\n", csb_rp, lo, hi, lo & GEN8_CTX_STATUS_IDLE_ACTIVE ? " idle-to-active" : "",
                            lo & GEN8_CTX_STATUS_ELEMENT_SWITCH ? " element-switch" : "", lo & GEN8_CTX_STATUS_COMPLETE ? " complete" : "",
                            lo & GEN8_CTX_STATUS_ACTIVE_IDLE ? " active-to-idle" : "", lo & GEN8_CTX_STATUS_PREEMPTED ? " preempted" : "");
    if (lo & GEN8_CTX_STATUS_ACTIVE_IDLE) csb_idle = 1;
    if (lo & GEN8_CTX_STATUS_IDLE_ACTIVE) csb_active = 1;
    moved = 1;
  }
  if (moved) ig_wreg_pulse(RING_CONTEXT_STATUS_PTR(B), 0x700u << 16 | csb_rp << 8);
}

static void state(const char * when)
{
  rc_say("blitter state (%s): RING_CTL %08x START %08x HEAD %08x TAIL %08x ACTHD %08x%08x, MI_MODE %08x, IPEIR %08x IPEHR %08x, "
         "INSTDONE %08x INSTPS %08x, ESR %08x EIR %08x, fault %08x; the fence %08x (asked %u), the flush %08x; ring %u-%u\n",
         when, ig_rreg(RING_CTL(B)), ig_rreg(RING_START(B)), ig_rreg(RING_HEAD(B)), ig_rreg(RING_TAIL(B)),
         ig_rreg(RING_ACTHD_UDW(B)), ig_rreg(RING_ACTHD(B)), ig_rreg(RING_MI_MODE(B)), ig_rreg(RING_IPEIR(B)),
         ig_rreg(RING_IPEHR(B)), ig_rreg(RING_INSTDONE(B)), ig_rreg(RING_INSTPS(B)), ig_rreg(RING_ESR(B)),
         ig_rreg(RING_EIR(B)), ig_rreg(gen9() ? GEN8_RING_FAULT_REG : GEN6_RING_FAULT_BCS), H ? hws_rd(FENCE_DW) : 0,
         submitted, H ? hws_rd(FLUSH_DW) : 0, batch_start, wpos);
  if (gen9())
    rc_say("blitter execlists (%s): EXECLIST_STATUS %08x %08x, CONTEXT_CONTROL %08x, CSB pointers %08x (read %u), "
           "PDP0 %08x%08x, the image's head %08x tail %08x, fault TLB %08x %08x\n", when,
           ig_rreg(RING_EXECLIST_STATUS_LO(B)), ig_rreg(RING_EXECLIST_STATUS_HI(B)), ig_rreg(RING_CONTEXT_CONTROL(B)),
           ig_rreg(RING_CONTEXT_STATUS_PTR(B)), csb_rp, ig_rreg(GEN8_RING_PDP_UDW(B, 0)), ig_rreg(GEN8_RING_PDP_LDW(B, 0)),
           ST ? ST[CTX_RING_HEAD + 1] : 0, ST ? ST[CTX_RING_TAIL + 1] : 0, ig_rreg(GEN8_FAULT_TLB_DATA0),
           ig_rreg(GEN8_FAULT_TLB_DATA1));
}

/* ---- the engine: reset, stop, start ---- */

static void engine_reset(void)
{
  unsigned int v;
  if (gen9()) {
    v = ig_rreg(RING_RESET_CTL(B));
    if (v & RESET_CTL_CAT_ERROR) ig_wreg_pulse(RING_RESET_CTL(B), MASKED_ON(RESET_CTL_CAT_ERROR));
    else if (!(v & RESET_CTL_READY_TO_RESET)) {
      ig_wreg_pulse(RING_RESET_CTL(B), MASKED_ON(RESET_CTL_REQUEST_RESET));
      if (ig_wait_reg(RING_RESET_CTL(B), RESET_CTL_READY_TO_RESET, RESET_CTL_READY_TO_RESET, 10000) < 0)
        rc_say("the blitter: not ready to reset (RESET_CTL %08x): reset anyway\n", ig_rreg(RING_RESET_CTL(B)));
    }
  }
  ig_wreg_pulse(GEN6_GDRST, GEN6_GRDOM_BLT);
  if (ig_wait_reg(GEN6_GDRST, GEN6_GRDOM_BLT, 0, 50000) < 0) rc_say("the blitter's reset not done (GDRST %08x)\n", ig_rreg(GEN6_GDRST));
  if (gen9()) ig_wreg_pulse(RING_RESET_CTL(B), MASKED_OFF(RESET_CTL_REQUEST_RESET));
  rc_say("the blitter reset (GDRST %08x, RING_CTL %08x, RING_MODE %08x)\n", ig_rreg(GEN6_GDRST), ig_rreg(RING_CTL(B)),
         ig_rreg(RING_MODE_GEN7(B)));
}

static void engine_stop(int reset)
{
  ig_wmasked(RING_MI_MODE(B), STOP_RING, STOP_RING);
  if (ig_wait_reg(RING_MI_MODE(B), MODE_IDLE, MODE_IDLE, 20000) < 0)
    rc_say("the blitter: not idle after STOP_RING (MI_MODE %08x)\n", ig_rreg(RING_MI_MODE(B)));
  if (reset || gen9()) engine_reset();          /* (execlists' mode is left by a reset only) */
  if (!gen9()) {
    ig_wreg(RING_CTL(B), 0);
    ig_wreg(RING_HEAD(B), 0);
    ig_wreg(RING_TAIL(B), 0);
  }
}

static int start_gen7(void)
{
  unsigned int mode = ig_rreg(RING_MODE_GEN7(B));
  if (mode & GFX_PPGTT_ENABLE) { snprintf(why_not, sizeof why_not, "its PPGTT on (RING_MODE %08x)", mode); return -1; }
  if (ig_rreg(RING_CTL(B)) & RING_VALID) engine_stop(0);
  ig_wreg(RING_CTL(B), 0);
  ig_wreg(RING_HEAD(B), 0);
  ig_wreg(RING_TAIL(B), 0);
  ig_wreg(BLT_HWS_PGA_GEN7, (unsigned int)hws.gpu);
  ig_wreg(RING_HWSTAM(B), 0xFFFFFFFFu);
  (void)ig_rreg(BLT_HWS_PGA_GEN7);
  ig_wreg_pulse(RING_INSTPM(B), MASKED_ON(INSTPM_TLB_INVALIDATE | INSTPM_SYNC_FLUSH));
  if (ig_wait_reg(RING_INSTPM(B), INSTPM_SYNC_FLUSH, 0, 10000) < 0) rc_say("the blitter: INSTPM's sync flush not done\n");
  ig_wreg(RING_START(B), (unsigned int)ring.gpu);
  ig_wreg(RING_HEAD(B), 0);
  ig_wreg(RING_TAIL(B), 0);
  ig_wreg(RING_CTL(B), ((RING_BYTES - 4096) & RING_NR_PAGES) | RING_VALID);
  if (ig_wait_reg(RING_CTL(B), RING_VALID, RING_VALID, 50000) < 0 || ig_rreg(RING_START(B)) != (unsigned int)ring.gpu ||
      (ig_rreg(RING_HEAD(B)) & HEAD_ADDR)) {
    snprintf(why_not, sizeof why_not, "the ring not taken (CTL %08x START %08x HEAD %08x)", ig_rreg(RING_CTL(B)),
             ig_rreg(RING_START(B)), ig_rreg(RING_HEAD(B)));
    return -1;
  }
  ig_wmasked(RING_MI_MODE(B), STOP_RING, 0);
  wpos = batch_start = 0;
  rc_say("the blitter: its legacy ring, 256 KB at %llx, the status page %llx\n", ring.gpu, hws.gpu);
  return 0;
}

static int start_gen9(void)
{
  unsigned long long pdp[4];
  int i;
  if ((ig_rreg(RING_CTL(B)) & RING_VALID) || (ig_rreg(RING_MODE_GEN7(B)) & GFX_RUN_LIST_ENABLE) ||
      ig_rreg(RING_EXECLIST_STATUS_LO(B)) & 0x3u) {
    rc_say("the blitter not as after a reset (CTL %08x, RING_MODE %08x, EXECLIST_STATUS %08x): reset first\n",
           ig_rreg(RING_CTL(B)), ig_rreg(RING_MODE_GEN7(B)), ig_rreg(RING_EXECLIST_STATUS_LO(B)));
    engine_stop(1);
  }
  /* the context: page 0 its status page, page 1 its register state
     (i915's gen8_xcs_offsets: two MI_LOAD_REGISTER_IMMs, the ring's and
     the PPGTT's) */
  ST = (volatile unsigned int *)((volatile char *)ctx.cpu + LRC_STATE_PAGE * 4096);
  memset((void *)ctx.cpu, 0, ctx.bytes);
  ig_ppgtt_pdps(pdp);
#define CTXREG(at, reg, v) do { ST[(at)] = (reg); ST[(at) + 1] = (v); } while (0)
  ST[CTX_LRI_HEADER_0] = MI_LOAD_REGISTER_IMM(11) | MI_LRI_FORCE_POSTED;
  CTXREG(CTX_CONTEXT_CONTROL, RING_CONTEXT_CONTROL(B),
         MASKED_ON(CTX_CTRL_INHIBIT_SYN_CTX_SWITCH | CTX_CTRL_ENGINE_CTX_RESTORE_INHIBIT));
  CTXREG(CTX_RING_HEAD, RING_HEAD(B), 0);
  CTXREG(CTX_RING_TAIL, RING_TAIL(B), 0);
  CTXREG(CTX_RING_BUFFER_START, RING_START(B), (unsigned int)ring.gpu);
  CTXREG(CTX_RING_BUFFER_CONTROL, RING_CTL(B), ((RING_BYTES - 4096) & RING_NR_PAGES) | RING_VALID);
  CTXREG(CTX_BB_HEAD_U, RING_BBADDR_UDW(B), 0);
  CTXREG(CTX_BB_HEAD_L, RING_BBADDR(B), 0);
  CTXREG(CTX_BB_STATE, RING_BBSTATE(B), RING_BB_PPGTT);
  CTXREG(CTX_SECOND_BB_HEAD_U, RING_SBBADDR_UDW(B), 0);
  CTXREG(CTX_SECOND_BB_HEAD_L, RING_SBBADDR(B), 0);
  CTXREG(CTX_SECOND_BB_STATE, RING_SBBSTATE(B), 0);
  ST[CTX_LRI_HEADER_1] = MI_LOAD_REGISTER_IMM(9) | MI_LRI_FORCE_POSTED;
  CTXREG(CTX_CTX_TIMESTAMP, RING_CTX_TIMESTAMP(B), 0);
  for (i = 0; i < 4; i++) {
    CTXREG(CTX_PDP0_UDW - i * 4, GEN8_RING_PDP_UDW(B, i), (unsigned int)(pdp[i] >> 32));
    CTXREG(CTX_PDP0_LDW - i * 4, GEN8_RING_PDP_LDW(B, i), (unsigned int)pdp[i]);
  }
#undef CTXREG
  ig_clflush(ctx.cpu, ctx.bytes);
  desc = GEN8_CTX_VALID | GEN8_CTX_PRIVILEGE | GEN8_CTX_ADDRESSING_LEGACY_32B | (ctx.gpu & 0xFFFFF000ull) |
         1ull << GEN8_CTX_ID_SHIFT;
  /* the engine in execlists' mode (i915's enable_execlists) */
  ig_wreg(RING_HWSTAM(B), 0xFFFFFFFFu);
  ig_wmasked(RING_MODE_GEN7(B), GFX_RUN_LIST_ENABLE, GFX_RUN_LIST_ENABLE);
  ig_wmasked(RING_MI_MODE(B), STOP_RING, 0);
  ig_wreg(RING_HWS_PGA(B), (unsigned int)hws.gpu);
  (void)ig_rreg(RING_HWS_PGA(B));
  /* the CSB's pointers: the engine writes entry 0 next (i915's
     reset_csb_pointers) */
  ig_wreg_pulse(RING_CONTEXT_STATUS_PTR(B), 0x700u << 16 | (GEN8_CSB_ENTRIES - 1) << 8);
  ig_wreg_pulse(RING_CONTEXT_STATUS_PTR(B), 0x7u << 16 | (GEN8_CSB_ENTRIES - 1));
  csb_rp = GEN8_CSB_ENTRIES - 1;
  csb_idle = 1;
  if (!(ig_rreg(RING_MODE_GEN7(B)) & GFX_RUN_LIST_ENABLE)) {
    snprintf(why_not, sizeof why_not, "execlists not taken (RING_MODE %08x)", ig_rreg(RING_MODE_GEN7(B)));
    return -1;
  }
  wpos = batch_start = 0;
  rc_say("the blitter: execlists, the context at %llx (descriptor %016llx), its ring 256 KB at %llx, the status page %llx, "
         "CSB pointers %08x\n", ctx.gpu, desc, ring.gpu, hws.gpu, ig_rreg(RING_CONTEXT_STATUS_PTR(B)));
  return 0;
}

/* ---- batches ---- */

static void hang(const char * why)
{
  rc_say("the blitter hung (%s): stopped, reset, no more jobs\n", why);
  state("hung");
  hung = 1;
  batch_open = 0;
  engine_stop(1);
  if (busy) { busy = 0; ig_fw_put(); }
}

/* the fence's word, or the barrier's post-sync word before it (written
   once the flush is done: the jobs' writes out, i915's own breadcrumb),
   whichever the processor sees first; both only grow (a batch's first
   flush writes the fence before) */
static int fence_reached(unsigned int s)
{
  return (int)(hws_rd(FENCE_DW) - s) >= 0 || (int)(hws_rd(FLUSH_DW) - s) >= 0;
}

/* The wait for a batch. A sleep ends on the 1 ms clock's tick, one or two
   later: a 2 MB copy of 0.4 ms was seen after 3. So it is slept through
   only up to a millisecond or two before it is due, by its bytes and the
   speed the ladder measured, and spun from there; long overdue, slept
   again (a hang's 200 ms). */
static unsigned long long batch_bytes;
static long long us_per_mb = 220;              /* (the TravelMate's; the ladder's own once measured) */

static void batch_pause(void)
{
  long long t = ig_now_us() - t_submit, due = (long long)(batch_bytes >> 10) * us_per_mb >> 10;
  if (due - t > 2500) mynos_sleep((unsigned long)(due - t - 2000));
  else if (t < 2 * due + (long long)ig_spin_us) ig_udelay(2);
  else mynos_sleep(1000);
}

/* the batch handed over last, ended (its fence, Gen9 its context out):
   1; not yet 0 (block: waited for, else a hang: -1) */
static int retire(int block)
{
  long long end = t_submit + HANG_US, quiet, t0 = ig_now_us();
  if (!busy) return 1;
  for (;;) {
    if (fence_reached(submitted)) break;
    if (!block) return 0;
    if (ig_now_us() > end) { if (fence_reached(submitted)) break; hang("a batch not done in 200 ms"); return -1; }
    batch_pause();
  }
  if (gen9()) {
    t0 = ig_now_us();
    quiet = t0 + 20000;
    for (;;) {
      csb_poll();
      if (csb_idle) break;
      if (!block) return 0;
      if (ig_now_us() > quiet) {
        if (!csb_quiet_said++) state("the fence reached, no idle event in 20 ms: on regardless");
        break;
      }
      ig_pause(t0);
    }
  }
  {
    long long t = ig_now_us() - t_submit;
    if (t > worst_us) worst_us = t;
    sum_us += t;
  }
  busy = 0;
  ig_fw_put();
  return 1;
}

/* the GT's RING_TIMESTAMP into the status page (the probe's): 4 dwords */
static void stamp(int dw)
{
  emit((MI_STORE_REGISTER_MEM + (gen9() ? 1u : 0u)) | MI_USE_GGTT);
  emit(RING_TIMESTAMP(B));
  emit((unsigned int)(hws.gpu + (unsigned int)dw * 4));
  emit(gen9() ? 0 : MI_NOOP);                   /* (Gen8+: the address's top; Gen7: an even count) */
}

static int batch_begin(void)
{
  if (!live || hung) return -1;
  if (batch_open) return 0;
  if (retire(1) < 0) return -1;
  if (ig_fw_get() < 0) return -1;
  ig_clock_up();
  batch_open = 1;
  batch_bytes = 0;
  batch_start = wpos;
  /* the TLBs (the PPGTT's after a mapping) invalidated, a barrier (its
     post-sync word the fence before: the flush's word only grows) */
  room(stamps ? 8 : 4);
  if (gen9()) {
    emit((MI_FLUSH_DW + 1) | MI_INVALIDATE_TLB | MI_FLUSH_DW_OP_STOREDW);
    emit((unsigned int)(hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    emit(0);
    emit(submitted);
  } else {
    emit(MI_FLUSH_DW | MI_INVALIDATE_TLB | MI_FLUSH_DW_OP_STOREDW);
    emit((unsigned int)(hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    emit(submitted);
    emit(MI_NOOP);
  }
  if (stamps) stamp(STAMP0_DW);
  return 0;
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
  if (batch_begin() < 0 || room(10) < 0) return -1;
  emit(XY_SRC_COPY_BLT | BLT_WRITE_ALPHA | BLT_WRITE_RGB | (gen9() ? 8 : 6));
  emit(BLT_DEPTH_32 | BLT_ROP_SRC_COPY | dpitch);
  emit(dy << 16 | dx);
  emit((dy + rows) << 16 | (dx + w));
  emit((unsigned int)db);
  if (gen9()) emit((unsigned int)(db >> 32));
  emit(sy << 16 | sx);
  emit(spitch);
  emit((unsigned int)sb);
  if (gen9()) emit((unsigned int)(sb >> 32));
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
  if (batch_begin() < 0 || room(8) < 0) return -1;
  emit(XY_COLOR_BLT | BLT_WRITE_ALPHA | BLT_WRITE_RGB | (gen9() ? 5 : 4));
  emit(BLT_DEPTH_32 | BLT_ROP_COLOR_COPY | pitch);
  emit(dy << 16 | dx);
  emit((dy + rows) << 16 | (dx + w));
  emit((unsigned int)db);
  if (gen9()) emit((unsigned int)(db >> 32));
  emit(colour);
  if (gen9()) emit(MI_NOOP);                    /* (7 dwords: an even count keeps the tail on 8 bytes) */
  jobs++;
  bytes_moved += (unsigned long long)row_bytes * rows;
  batch_bytes += (unsigned long long)row_bytes * rows;
  return 0;
}

unsigned int ig_fence(void)
{
  unsigned int s;
  if (!batch_open) return submitted;
  s = ++seq;
  room(stamps ? 12 : 8);
  /* the barrier: the blitter's writes out of its caches, its post-sync
     write; then the fence */
  if (gen9()) {
    emit((MI_FLUSH_DW + 1) | MI_FLUSH_DW_OP_STOREDW);
    emit((unsigned int)(hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    emit(0);
    emit(s);
    if (stamps) stamp(STAMP1_DW);
    emit(MI_STORE_DWORD_IMM_GEN4 | MI_USE_GGTT);
    emit((unsigned int)(hws.gpu + FENCE_DW * 4));
    emit(0);
    emit(s);
  } else {
    emit(MI_FLUSH_DW | MI_FLUSH_DW_OP_STOREDW);
    emit((unsigned int)(hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    emit(s);
    if (stamps) stamp(STAMP1_DW);
    emit(MI_STORE_DWORD_IMM_GEN4 | MI_USE_GGTT);
    emit(0);
    emit((unsigned int)(hws.gpu + FENCE_DW * 4));
    emit(s);
    emit(MI_NOOP);
  }
  flush_ring(batch_start, wpos);
  if (gen9()) {
    ST[CTX_RING_TAIL + 1] = wpos;
    ig_clflush(&ST[CTX_RING_TAIL], 8);
    csb_idle = 0;
    csb_active = 0;
    ig_wreg_pulse(RING_ELSP(B), 0);           /* (element 1: none) */
    ig_wreg_pulse(RING_ELSP(B), 0);
    ig_wreg_pulse(RING_ELSP(B), (unsigned int)(desc >> 32));
    ig_wreg_pulse(RING_ELSP(B), (unsigned int)desc);
  } else
    ig_wreg_hot(RING_TAIL(B), wpos);
  submitted = s;
  t_submit = ig_now_us();
  busy = 1;
  batch_open = 0;
  batches++;
  return s;
}

int ig_done(unsigned int s)
{
  if (!s || !started) return 1;
  if (fence_reached(s)) { if (s == submitted) retire(0); return 1; }
  if (!hung && busy && ig_now_us() > t_submit + HANG_US) {
    if (fence_reached(s)) return 1;
    hang("a batch not done in 200 ms");
  }
  return 0;
}

int ig_wait(unsigned int s, unsigned int us)
{
  long long t0 = ig_now_us(), end = t0 + us;
  for (;;) {
    if (ig_done(s)) return 0;
    if (hung || ig_now_us() > end) return -1;
    if (busy) batch_pause(); else ig_pause(t0);
  }
}

/* ---- the ladder ---- */

/* the batch's fence, waited for 200 ms: its time in us, or -1 */
static long long run(const char * what)
{
  long long t0 = ig_now_us();
  unsigned int s = ig_fence();
  if (ig_wait(s, HANG_US + 50000) < 0) {
    rc_say("the blitter: %s: its fence %u not reached\n", what, s);
    if (!hung) hang(what);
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
  trace_csb = 1;
  if (batch_begin() < 0) return -1;
  if ((t = run("the ring's test")) < 0) return -1;
  rc_say("the blitter's ring: a batch's fence %u in %lld us (the flush's word %08x)\n", submitted, t, hws_rd(FLUSH_DW));
  state("after the ring's test");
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
  trace_csb = 0;
  return 0;
}

int ig_blt_up(void)
{
  long long t0 = ig_now_us();
  why_not[0] = 0;
  hung = 0; live = 0; batch_open = 0; busy = 0; coherent = -1; csb_quiet_said = 0; trace_csb = 0; stamps = 0;
  batches = jobs = 0; bytes_moved = 0; worst_us = sum_us = 0;
  if (ig_alloc(RING_BYTES, "the blitter's ring", &ring) < 0 || ig_alloc(4096, "the blitter's status page", &hws) < 0 ||
      (gen9() && ig_alloc(4 * 4096, "the blitter's context", &ctx) < 0) ||
      ig_alloc(TEST_BYTES, "the blitter's tests (a)", &ta) < 0 || ig_alloc(TEST_BYTES, "the blitter's tests (b)", &tb) < 0) {
    snprintf(why_not, sizeof why_not, "no memory");
    rc_say("the blitter: not up (no memory)\n");
    ig_blt_down();
    return -1;
  }
  R = (volatile unsigned int *)ring.cpu;
  H = (volatile unsigned int *)hws.cpu;
  H[FENCE_DW] = 0; H[FLUSH_DW] = 0;
  ig_clflush(H, 4096);
  seq = submitted = 0;
  if ((gen9() ? start_gen9() : start_gen7()) < 0) {
    rc_say("the blitter: not up (%s)\n", why_not);
    state("not started");
    started = 1;
    ig_blt_down();
    return -1;
  }
  started = 1;
  live = 1;
  if (ladder() < 0) {
    if (!why_not[0]) snprintf(why_not, sizeof why_not, "a self-test wrong");
    live = 0;
    rc_say("the blitter: not up (%s)\n", hung ? "hung in a self-test" : why_not);
    state("the ladder failed");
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

static unsigned int ts_rd(void) { return ig_rreg(RING_TIMESTAMP(B)); }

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
  if (retire(1) < 0) return -1;
  p->rc = ig_rc_state();
  p->fw0 = ig_now_us();
  if (ig_fw_get() < 0) return -1;
  p->fw1 = ig_now_us();
  H[STAMP0_DW] = 0; H[STAMP1_DW] = 0;
  ig_clflush(&H[STAMP0_DW], 16);
  stamps = 1;
  if (ig_fill(ta.gpu, 128, 128, 32, 0xFF00FF00u) < 0) { stamps = 0; ig_fw_put(); return -1; }
  head0 = batch_start;
  s = ig_fence();
  p->elsp = ig_now_us();
  p->ts_elsp = ts_rd();
  stamps = 0;
  end = p->elsp + 50000;
  for (;;) {
    t = ig_now_us();
    if (p->active < 0) {
      if (gen9()) csb_poll();
      if ((gen9() && (csb_active || csb_idle)) || (ig_rreg(RING_HEAD(B)) & HEAD_ADDR) != head0) p->active = t;
    }
    if (p->flush < 0 && (int)(hws_rd(FLUSH_DW) - s) >= 0) p->flush = t;
    if (p->fence < 0 && (int)(hws_rd(FENCE_DW) - s) >= 0) { p->fence = t; p->ts_fence = ts_rd(); }
    if (p->idle < 0) {
      if (gen9()) { csb_poll(); if (csb_idle) p->idle = t; }
      else if ((ig_rreg(RING_HEAD(B)) & HEAD_ADDR) == wpos) p->idle = t;
    }
    if ((p->active >= 0 && p->flush >= 0 && p->fence >= 0 && p->idle >= 0) || t > end) break;
    if (sleepy) mynos_sleep(1000);
  }
  p->g0 = hws_rd(STAMP0_DW);
  p->g1 = hws_rd(STAMP1_DW);
  if (retire(1) < 0) { ig_fw_put(); return -1; }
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
  if (!live || hung || !ta.cpu || !tb.cpu) return;
  ts_calibrate();
  rc6a = ig_rreg(GEN6_GT_GFX_RC6);
  if (ts_per_ms) rc_say("the blitter's probe (%s): the GT's RING_TIMESTAMP at %lld.%03lld MHz (against the cycle counter); "
                        "waits spun for %u us before sleeping\n", v, ts_per_ms / 1000, ts_per_ms % 1000, ig_spin_us);
  else rc_say("the blitter's probe (%s): the GT's RING_TIMESTAMP does not run: its stamps left out; waits spun for %u us\n",
              v, ig_spin_us);
  ig_fw_hold(0);                               /* (from RC6, each) */
  for (k = 0; k < 6 && !hung; k++) {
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
  if (!hung) probe_service(v);
  if (!hung && ig_fw_get() == 0) {
    ig_power_log("after the probe");
    ig_fw_put();
  }
  rc_say("the blitter's probe (%s): RC6's residency counter %u more over it\n", v, ig_rreg(GEN6_GT_GFX_RC6) - rc6a);
  ig_free(&ta);
  ig_free(&tb);
}

void ig_blt_down(void)
{
  if (started) {
    if (busy && !hung) retire(1);
    if (!hung) engine_stop(0);
    if (busy) { busy = 0; ig_fw_put(); }
    if (fw_held) { fw_held = 0; ig_fw_put(); }
    started = 0;
    rc_say("the blitter: stopped (%lu batches, %lu jobs, %llu MB; a batch's end at most %lld us after its hand-over)\n",
           batches, jobs, bytes_moved >> 20, worst_us);
  }
  live = 0;
  batch_open = 0;
  if (ring.cpu) ig_free(&ring);
  if (hws.cpu) ig_free(&hws);
  if (ctx.cpu) ig_free(&ctx);
  if (ta.cpu) ig_free(&ta);
  if (tb.cpu) ig_free(&tb);
  R = H = ST = NULL;
}

void ig_blt_status(char * out, int n)
{
  if (live && !hung)
    snprintf(out, (size_t)n, "the blitter: up (%s): %lu batches, %lu jobs, %llu MB; a batch's end %lld us on average, "
             "%lld at most; the GT %s the processor's caches",
             gen9() ? "execlists" : "its legacy ring", batches, jobs, bytes_moved >> 20, batches ? sum_us / (long long)batches : 0,
             worst_us, coherent > 0 ? "sees" : coherent == 0 ? "does NOT see" : "? (untested)");
  else if (hung) snprintf(out, (size_t)n, "the blitter: hung, stopped (after %lu batches)", batches);
  else if (why_not[0]) snprintf(out, (size_t)n, "the blitter: not up (%s)", why_not);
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
