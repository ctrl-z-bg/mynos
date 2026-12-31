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
 * intel_ring.c: an engine of an Intel GPU fed with commands (mynos-rawl.5,
 * .6; doc/decisions/gpu.md, "Intel"): the blitter's (intel_blt.c) and the
 * media engine's (intel_mfx.c), each a struct ig_ring.
 *
 * Ivy Bridge (Gen7): its legacy ring buffer (RING_START, _CTL, _HEAD,
 * _TAIL at the engine's base + 0x30-0x3C), its status page. Gen9's
 * family: execlists (no GuC): a logical ring context (its per-process
 * status page, its register state: the ring's head, tail, start and
 * control, the PPGTT's directories), handed to the engine through its
 * submit port (ELSP), its events read in the context status buffer (CSB).
 * Execlists run in a PPGTT: gpud's is an alias of its window of the
 * global GTT (intel_core.c).
 *
 * The ring is 256 KB in system memory mapped in the window. A batch: a
 * barrier and the TLBs invalidated, its engine's commands, a barrier
 * (MI_FLUSH_DW, its post-sync write) and the fence (MI_STORE_DATA_IMM into
 * the status page, through the global GTT), polled. A batch is handed over
 * only when the engine has finished the one before (Gen9: its context
 * switched out, the CSB's idle event): no lite restores, so the context's
 * ring tail is never raced. Forcewake is held from a batch's begin to its
 * end. A batch not done in hang_us is a hang: the engine stopped and reset
 * (its bit of GDRST), no more batches.
 *
 * From Intel's PRMs (Ivy Bridge Vol. 1 part 3, the command streamer;
 * Skylake/Kaby Lake Vol. 2a commands, Vol. 7 the execlists and the context
 * image) and Linux's i915 (MIT): intel_ring_submission.c's xcs_resume and
 * gen6_bsd_submit_request, intel_execlists_submission.c's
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

#define RING_BYTES  RG_BYTES
#define FENCE_DW    RG_FENCE_DW
#define FLUSH_DW    RG_FLUSH_DW
#define STAMP0_DW   RG_STAMP0_DW
#define STAMP1_DW   RG_STAMP1_DW

static int gen9(void) { return ig_info()->gen >= 9; }

unsigned int rg_hws(struct ig_ring * e, int dw)
{
  ig_clflush(&e->H[dw], 4);
  return e->H[dw];
}

/* ---- the ring ---- */

void rg_emit(struct ig_ring * e, unsigned int v)
{
  e->R[e->wpos / 4] = v;
  e->wpos += 4;
  if (e->wpos == RING_BYTES) e->wpos = 0;
}

/* n dwords in one piece: what is left before the ring's end NOOPs, else */
int rg_room(struct ig_ring * e, unsigned int n)
{
  unsigned int used = (e->wpos - e->batch_start + RING_BYTES) % RING_BYTES;
  if (used + n * 4 + 8192 > RING_BYTES) return -1;      /* (a batch never past the ring's size) */
  if (e->wpos + n * 4 > RING_BYTES) while (e->wpos) rg_emit(e, MI_NOOP);
  return 0;
}

static void flush_ring(struct ig_ring * e, unsigned int from, unsigned int to)
{
  if (to >= from) ig_clflush(e->R + from / 4, to - from);
  else { ig_clflush(e->R + from / 4, RING_BYTES - from); ig_clflush(e->R, to); }
}

/* the context status buffer's new events (Gen9): idle seen? */
void rg_csb_poll(struct ig_ring * e)
{
  unsigned int ptr = ig_rreg(RING_CONTEXT_STATUS_PTR(e->base)), wp = ptr & GEN8_CSB_PTR_MASK, moved = 0;
  if (wp >= GEN8_CSB_ENTRIES) return;
  while (e->csb_rp != wp) {
    unsigned int lo, hi;
    e->csb_rp = (e->csb_rp + 1) % GEN8_CSB_ENTRIES;
    lo = ig_rreg(RING_CONTEXT_STATUS_BUF_LO(e->base, e->csb_rp));
    hi = ig_rreg(RING_CONTEXT_STATUS_BUF_HI(e->base, e->csb_rp));
    if (e->trace_csb) rc_trace("  CSB[%u]: %08x %08x%s%s%s%s%s\n", e->csb_rp, lo, hi, lo & GEN8_CTX_STATUS_IDLE_ACTIVE ? " idle-to-active" : "",
                            lo & GEN8_CTX_STATUS_ELEMENT_SWITCH ? " element-switch" : "", lo & GEN8_CTX_STATUS_COMPLETE ? " complete" : "",
                            lo & GEN8_CTX_STATUS_ACTIVE_IDLE ? " active-to-idle" : "", lo & GEN8_CTX_STATUS_PREEMPTED ? " preempted" : "");
    if (lo & GEN8_CTX_STATUS_ACTIVE_IDLE) e->csb_idle = 1;
    if (lo & GEN8_CTX_STATUS_IDLE_ACTIVE) e->csb_active = 1;
    moved = 1;
  }
  if (moved) ig_wreg_pulse(RING_CONTEXT_STATUS_PTR(e->base), 0x700u << 16 | e->csb_rp << 8);
}

void rg_state(struct ig_ring * e, const char * when)
{
  rc_say("%s state (%s): RING_CTL %08x START %08x HEAD %08x TAIL %08x ACTHD %08x%08x, MI_MODE %08x, IPEIR %08x IPEHR %08x, "
         "INSTDONE %08x INSTPS %08x, ESR %08x EIR %08x, fault %08x; the fence %08x (asked %u), the flush %08x; ring %u-%u\n", e->name,
         when, ig_rreg(RING_CTL(e->base)), ig_rreg(RING_START(e->base)), ig_rreg(RING_HEAD(e->base)), ig_rreg(RING_TAIL(e->base)),
         ig_rreg(RING_ACTHD_UDW(e->base)), ig_rreg(RING_ACTHD(e->base)), ig_rreg(RING_MI_MODE(e->base)), ig_rreg(RING_IPEIR(e->base)),
         ig_rreg(RING_IPEHR(e->base)), ig_rreg(RING_INSTDONE(e->base)), ig_rreg(RING_INSTPS(e->base)), ig_rreg(RING_ESR(e->base)),
         ig_rreg(RING_EIR(e->base)), ig_rreg(gen9() ? GEN8_RING_FAULT_REG : e->fault_gen7), e->H ? rg_hws(e, FENCE_DW) : 0,
         e->submitted, e->H ? rg_hws(e, FLUSH_DW) : 0, e->batch_start, e->wpos);
  if (gen9())
    rc_say("%s execlists (%s): EXECLIST_STATUS %08x %08x, CONTEXT_CONTROL %08x, CSB pointers %08x (read %u), "
           "PDP0 %08x%08x, the image's head %08x tail %08x, fault TLB %08x %08x\n", e->name, when,
           ig_rreg(RING_EXECLIST_STATUS_LO(e->base)), ig_rreg(RING_EXECLIST_STATUS_HI(e->base)), ig_rreg(RING_CONTEXT_CONTROL(e->base)),
           ig_rreg(RING_CONTEXT_STATUS_PTR(e->base)), e->csb_rp, ig_rreg(GEN8_RING_PDP_UDW(e->base, 0)), ig_rreg(GEN8_RING_PDP_LDW(e->base, 0)),
           e->ST ? e->ST[CTX_RING_HEAD + 1] : 0, e->ST ? e->ST[CTX_RING_TAIL + 1] : 0, ig_rreg(GEN8_FAULT_TLB_DATA0),
           ig_rreg(GEN8_FAULT_TLB_DATA1));
}

/* ---- the engine: reset, stop, start ---- */

static void engine_reset(struct ig_ring * e)
{
  unsigned int v;
  if (gen9()) {
    v = ig_rreg(RING_RESET_CTL(e->base));
    if (v & RESET_CTL_CAT_ERROR) ig_wreg_pulse(RING_RESET_CTL(e->base), MASKED_ON(RESET_CTL_CAT_ERROR));
    else if (!(v & RESET_CTL_READY_TO_RESET)) {
      ig_wreg_pulse(RING_RESET_CTL(e->base), MASKED_ON(RESET_CTL_REQUEST_RESET));
      if (ig_wait_reg(RING_RESET_CTL(e->base), RESET_CTL_READY_TO_RESET, RESET_CTL_READY_TO_RESET, 10000) < 0)
        rc_say("%s: not ready to reset (RESET_CTL %08x): reset anyway\n", e->name, ig_rreg(RING_RESET_CTL(e->base)));
    }
  }
  ig_wreg_pulse(GEN6_GDRST, e->reset);
  if (ig_wait_reg(GEN6_GDRST, e->reset, 0, 50000) < 0) rc_say("%s's reset not done (GDRST %08x)\n", e->name, ig_rreg(GEN6_GDRST));
  if (gen9()) ig_wreg_pulse(RING_RESET_CTL(e->base), MASKED_OFF(RESET_CTL_REQUEST_RESET));
  rc_say("%s reset (GDRST %08x, RING_CTL %08x, RING_MODE %08x)\n", e->name, ig_rreg(GEN6_GDRST), ig_rreg(RING_CTL(e->base)),
         ig_rreg(RING_MODE_GEN7(e->base)));
}

void rg_stop_engine(struct ig_ring * e, int reset)
{
  ig_wmasked(RING_MI_MODE(e->base), STOP_RING, STOP_RING);
  if (ig_wait_reg(RING_MI_MODE(e->base), MODE_IDLE, MODE_IDLE, 20000) < 0)
    rc_say("%s: not idle after STOP_RING (MI_MODE %08x)\n", e->name, ig_rreg(RING_MI_MODE(e->base)));
  if (reset || gen9()) engine_reset(e);          /* (execlists' mode is left by a reset only) */
  if (!gen9()) {
    ig_wreg(RING_CTL(e->base), 0);
    ig_wreg(RING_HEAD(e->base), 0);
    ig_wreg(RING_TAIL(e->base), 0);
  }
}

static int start_gen7(struct ig_ring * e)
{
  unsigned int mode = ig_rreg(RING_MODE_GEN7(e->base));
  if (mode & GFX_PPGTT_ENABLE) { snprintf(e->why_not, sizeof e->why_not, "its PPGTT on (RING_MODE %08x)", mode); return -1; }
  if (ig_rreg(RING_CTL(e->base)) & RING_VALID) rg_stop_engine(e, 0);
  ig_wreg(RING_CTL(e->base), 0);
  ig_wreg(RING_HEAD(e->base), 0);
  ig_wreg(RING_TAIL(e->base), 0);
  ig_wreg(e->hws_gen7, (unsigned int)e->hws.gpu);
  ig_wreg(RING_HWSTAM(e->base), 0xFFFFFFFFu);
  (void)ig_rreg(e->hws_gen7);
  ig_wreg_pulse(RING_INSTPM(e->base), MASKED_ON(INSTPM_TLB_INVALIDATE | INSTPM_SYNC_FLUSH));
  if (ig_wait_reg(RING_INSTPM(e->base), INSTPM_SYNC_FLUSH, 0, 10000) < 0) rc_say("%s: INSTPM's sync flush not done\n", e->name);
  ig_wreg(RING_START(e->base), (unsigned int)e->ring.gpu);
  ig_wreg(RING_HEAD(e->base), 0);
  ig_wreg(RING_TAIL(e->base), 0);
  ig_wreg(RING_CTL(e->base), ((RING_BYTES - 4096) & RING_NR_PAGES) | RING_VALID);
  if (ig_wait_reg(RING_CTL(e->base), RING_VALID, RING_VALID, 50000) < 0 || ig_rreg(RING_START(e->base)) != (unsigned int)e->ring.gpu ||
      (ig_rreg(RING_HEAD(e->base)) & HEAD_ADDR)) {
    snprintf(e->why_not, sizeof e->why_not, "the ring not taken (CTL %08x START %08x HEAD %08x)", ig_rreg(RING_CTL(e->base)),
             ig_rreg(RING_START(e->base)), ig_rreg(RING_HEAD(e->base)));
    return -1;
  }
  ig_wmasked(RING_MI_MODE(e->base), STOP_RING, 0);
  e->wpos = e->batch_start = 0;
  rc_say("%s: its legacy ring, 256 KB at %llx, the status page %llx\n", e->name, e->ring.gpu, e->hws.gpu);
  return 0;
}

static int start_gen9(struct ig_ring * e)
{
  unsigned long long pdp[4];
  int i;
  if ((ig_rreg(RING_CTL(e->base)) & RING_VALID) || (ig_rreg(RING_MODE_GEN7(e->base)) & GFX_RUN_LIST_ENABLE) ||
      ig_rreg(RING_EXECLIST_STATUS_LO(e->base)) & 0x3u) {
    rc_say("%s not as after a reset (CTL %08x, RING_MODE %08x, EXECLIST_STATUS %08x): reset first\n", e->name,
           ig_rreg(RING_CTL(e->base)), ig_rreg(RING_MODE_GEN7(e->base)), ig_rreg(RING_EXECLIST_STATUS_LO(e->base)));
    rg_stop_engine(e, 1);
  }
  /* the context: page 0 its status page, page 1 its register state
     (i915's gen8_xcs_offsets: two MI_LOAD_REGISTER_IMMs, the ring's and
     the PPGTT's) */
  e->ST = (volatile unsigned int *)((volatile char *)e->ctx.cpu + LRC_STATE_PAGE * 4096);
  memset((void *)e->ctx.cpu, 0, e->ctx.bytes);
  ig_ppgtt_pdps(pdp);
#define CTXREG(at, reg, v) do { e->ST[(at)] = (reg); e->ST[(at) + 1] = (v); } while (0)
  e->ST[CTX_LRI_HEADER_0] = MI_LOAD_REGISTER_IMM(11) | MI_LRI_FORCE_POSTED;
  CTXREG(CTX_CONTEXT_CONTROL, RING_CONTEXT_CONTROL(e->base),
         MASKED_ON(CTX_CTRL_INHIBIT_SYN_CTX_SWITCH | CTX_CTRL_ENGINE_CTX_RESTORE_INHIBIT));
  CTXREG(CTX_RING_HEAD, RING_HEAD(e->base), 0);
  CTXREG(CTX_RING_TAIL, RING_TAIL(e->base), 0);
  CTXREG(CTX_RING_BUFFER_START, RING_START(e->base), (unsigned int)e->ring.gpu);
  CTXREG(CTX_RING_BUFFER_CONTROL, RING_CTL(e->base), ((RING_BYTES - 4096) & RING_NR_PAGES) | RING_VALID);
  CTXREG(CTX_BB_HEAD_U, RING_BBADDR_UDW(e->base), 0);
  CTXREG(CTX_BB_HEAD_L, RING_BBADDR(e->base), 0);
  CTXREG(CTX_BB_STATE, RING_BBSTATE(e->base), RING_BB_PPGTT);
  CTXREG(CTX_SECOND_BB_HEAD_U, RING_SBBADDR_UDW(e->base), 0);
  CTXREG(CTX_SECOND_BB_HEAD_L, RING_SBBADDR(e->base), 0);
  CTXREG(CTX_SECOND_BB_STATE, RING_SBBSTATE(e->base), 0);
  e->ST[CTX_LRI_HEADER_1] = MI_LOAD_REGISTER_IMM(9) | MI_LRI_FORCE_POSTED;
  CTXREG(CTX_CTX_TIMESTAMP, RING_CTX_TIMESTAMP(e->base), 0);
  for (i = 0; i < 4; i++) {
    CTXREG(CTX_PDP0_UDW - i * 4, GEN8_RING_PDP_UDW(e->base, i), (unsigned int)(pdp[i] >> 32));
    CTXREG(CTX_PDP0_LDW - i * 4, GEN8_RING_PDP_LDW(e->base, i), (unsigned int)pdp[i]);
  }
#undef CTXREG
  ig_clflush(e->ctx.cpu, e->ctx.bytes);
  e->desc = GEN8_CTX_VALID | GEN8_CTX_PRIVILEGE | GEN8_CTX_ADDRESSING_LEGACY_32B | (e->ctx.gpu & 0xFFFFF000ull) |
         1ull << GEN8_CTX_ID_SHIFT;
  /* the engine in execlists' mode (i915's enable_execlists) */
  ig_wreg(RING_HWSTAM(e->base), 0xFFFFFFFFu);
  ig_wmasked(RING_MODE_GEN7(e->base), GFX_RUN_LIST_ENABLE, GFX_RUN_LIST_ENABLE);
  ig_wmasked(RING_MI_MODE(e->base), STOP_RING, 0);
  ig_wreg(RING_HWS_PGA(e->base), (unsigned int)e->hws.gpu);
  (void)ig_rreg(RING_HWS_PGA(e->base));
  /* the CSB's pointers: the engine writes entry 0 next (i915's
     reset_csb_pointers) */
  ig_wreg_pulse(RING_CONTEXT_STATUS_PTR(e->base), 0x700u << 16 | (GEN8_CSB_ENTRIES - 1) << 8);
  ig_wreg_pulse(RING_CONTEXT_STATUS_PTR(e->base), 0x7u << 16 | (GEN8_CSB_ENTRIES - 1));
  e->csb_rp = GEN8_CSB_ENTRIES - 1;
  e->csb_idle = 1;
  if (!(ig_rreg(RING_MODE_GEN7(e->base)) & GFX_RUN_LIST_ENABLE)) {
    snprintf(e->why_not, sizeof e->why_not, "execlists not taken (RING_MODE %08x)", ig_rreg(RING_MODE_GEN7(e->base)));
    return -1;
  }
  e->wpos = e->batch_start = 0;
  rc_say("%s: execlists, the context at %llx (descriptor %016llx), its ring 256 KB at %llx, the status page %llx, "
         "CSB pointers %08x\n", e->name, e->ctx.gpu, e->desc, e->ring.gpu, e->hws.gpu, ig_rreg(RING_CONTEXT_STATUS_PTR(e->base)));
  return 0;
}

/* ---- batches ---- */

void rg_hang(struct ig_ring * e, const char * why)
{
  rc_say("%s hung (%s): stopped, reset, no more jobs\n", e->name, why);
  rg_state(e, "hung");
  e->hung = 1;
  e->batch_open = 0;
  rg_stop_engine(e, 1);
  if (e->busy) { e->busy = 0; ig_fw_put(); }
}

/* the fence's word, or the barrier's post-sync word before it (written
   once the flush is done: the jobs' writes out, i915's own breadcrumb),
   whichever the processor sees first; both only grow (a batch's first
   flush writes the fence before) */
static int fence_reached(struct ig_ring * e, unsigned int s)
{
  return (int)(rg_hws(e, FENCE_DW) - s) >= 0 || (int)(rg_hws(e, FLUSH_DW) - s) >= 0;
}

/* The wait for a batch. A sleep ends on the 1 ms clock's tick, one or two
   later: a 2 MB copy of 0.4 ms was seen after 3. So it is slept through
   only up to a millisecond or two before it is due (due_us, its
   engine's guess), and spun from there; long overdue, slept again (a
   hang's 200 ms). */
static void batch_pause(struct ig_ring * e)
{
  long long t = ig_now_us() - e->t_submit, due = e->due_us;
  if (due - t > 2500) mynos_sleep((unsigned long)(due - t - 2000));
  else if (t < 2 * due + (long long)ig_spin_us) ig_udelay(2);
  else mynos_sleep(1000);
}

/* the batch handed over last, ended (its fence, Gen9 its context out):
   1; not yet 0 (block: waited for, else a hang: -1) */
int rg_retire(struct ig_ring * e, int block)
{
  long long end = e->t_submit + e->hang_us, quiet, t0 = ig_now_us();
  if (!e->busy) return 1;
  for (;;) {
    if (fence_reached(e, e->submitted)) break;
    if (!block) return 0;
    if (ig_now_us() > end) { if (fence_reached(e, e->submitted)) break; rg_hang(e, "a batch not done in time"); return -1; }
    batch_pause(e);
  }
  if (gen9()) {
    t0 = ig_now_us();
    quiet = t0 + 20000;
    for (;;) {
      rg_csb_poll(e);
      if (e->csb_idle) break;
      if (!block) return 0;
      if (ig_now_us() > quiet) {
        if (!e->csb_quiet_said++) rg_state(e, "the fence reached, no idle event in 20 ms: on regardless");
        break;
      }
      ig_pause(t0);
    }
  }
  {
    long long t = ig_now_us() - e->t_submit;
    if (t > e->worst_us) e->worst_us = t;
    e->sum_us += t;
  }
  e->busy = 0;
  ig_fw_put();
  return 1;
}

/* the GT's RING_TIMESTAMP into the status page (the probe's): 4 dwords */
static void stamp(struct ig_ring * e, int dw)
{
  rg_emit(e, (MI_STORE_REGISTER_MEM + (gen9() ? 1u : 0u)) | MI_USE_GGTT);
  rg_emit(e, RING_TIMESTAMP(e->base));
  rg_emit(e, (unsigned int)(e->hws.gpu + (unsigned int)dw * 4));
  rg_emit(e, gen9() ? 0 : MI_NOOP);                   /* (Gen8+: the address's top; Gen7: an even count) */
}

/* the render engine's flushes (Gen7; i915's gen7_emit_flush_rcs): always a
   stall with a post-sync write; before the state cache is invalidated, a
   stall of its own. value: into the status page's flush word */
void rg_pipe(struct ig_ring * e, unsigned int flags, unsigned int value)
{
  if (flags & PC_STATE_INVALIDATE) {
    rg_emit(e, PIPE_CONTROL_4);
    rg_emit(e, PC_CS_STALL | PC_STALL_SCOREBOARD);
    rg_emit(e, 0);
    rg_emit(e, 0);
  }
  rg_emit(e, PIPE_CONTROL_4);
  rg_emit(e, flags | PC_CS_STALL | PC_QW_WRITE | PC_GLOBAL_GTT);
  rg_emit(e, (unsigned int)(e->hws.gpu + FLUSH_DW * 4));
  rg_emit(e, value);
}

int rg_begin(struct ig_ring * e)
{
  if (!e->started || e->hung) return -1;
  if (e->batch_open) return 0;
  if (rg_retire(e, 1) < 0) return -1;
  if (ig_fw_get() < 0) return -1;
  ig_clock_up();
  e->batch_open = 1;
  e->batch_start = e->wpos;
  /* the TLBs (the PPGTT's after a mapping) invalidated, a barrier (its
     post-sync word the fence before: the flush's word only grows) */
  rg_room(e, e->stamps ? 12 : 8);
  if (e->rcs) rg_pipe(e, PC_INVALIDATE_ALL, e->submitted);
  else if (gen9()) {
    rg_emit(e, (MI_FLUSH_DW + 1) | MI_INVALIDATE_TLB | (e->bsd ? MI_INVALIDATE_BSD : 0) | MI_FLUSH_DW_OP_STOREDW);
    rg_emit(e, (unsigned int)(e->hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    rg_emit(e, 0);
    rg_emit(e, e->submitted);
  } else {
    rg_emit(e, MI_FLUSH_DW | MI_INVALIDATE_TLB | (e->bsd ? MI_INVALIDATE_BSD : 0) | MI_FLUSH_DW_OP_STOREDW);
    rg_emit(e, (unsigned int)(e->hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    rg_emit(e, e->submitted);
    rg_emit(e, MI_NOOP);
  }
  if (e->stamps) stamp(e, STAMP0_DW);
  return 0;
}

unsigned int rg_fence(struct ig_ring * e)
{
  unsigned int s;
  if (!e->batch_open) return e->submitted;
  s = ++e->seq;
  rg_room(e, e->stamps ? 14 : 10);
  /* the barrier: the engine's writes out of its caches, its post-sync
     write; then the fence */
  if (gen9()) {
    rg_emit(e, (MI_FLUSH_DW + 1) | MI_FLUSH_DW_OP_STOREDW);
    rg_emit(e, (unsigned int)(e->hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
    rg_emit(e, 0);
    rg_emit(e, s);
    if (e->stamps) stamp(e, STAMP1_DW);
    rg_emit(e, MI_STORE_DWORD_IMM_GEN4 | MI_USE_GGTT);
    rg_emit(e, (unsigned int)(e->hws.gpu + FENCE_DW * 4));
    rg_emit(e, 0);
    rg_emit(e, s);
  } else {
    if (e->rcs) rg_pipe(e, PC_FLUSH_ALL, s);
    else {
      rg_emit(e, MI_FLUSH_DW | MI_FLUSH_DW_OP_STOREDW);
      rg_emit(e, (unsigned int)(e->hws.gpu + FLUSH_DW * 4) | MI_FLUSH_DW_USE_GTT);
      rg_emit(e, s);
    }
    if (e->stamps) stamp(e, STAMP1_DW);
    rg_emit(e, MI_STORE_DWORD_IMM_GEN4 | MI_USE_GGTT);
    rg_emit(e, 0);
    rg_emit(e, (unsigned int)(e->hws.gpu + FENCE_DW * 4));
    rg_emit(e, s);
    if (!e->rcs) rg_emit(e, MI_NOOP);          /* (the tail on 8 bytes) */
  }
  flush_ring(e, e->batch_start, e->wpos);
  if (gen9()) {
    e->ST[CTX_RING_TAIL + 1] = e->wpos;
    ig_clflush(&e->ST[CTX_RING_TAIL], 8);
    e->csb_idle = 0;
    e->csb_active = 0;
    ig_wreg_pulse(RING_ELSP(e->base), 0);           /* (element 1: none) */
    ig_wreg_pulse(RING_ELSP(e->base), 0);
    ig_wreg_pulse(RING_ELSP(e->base), (unsigned int)(e->desc >> 32));
    ig_wreg_pulse(RING_ELSP(e->base), (unsigned int)e->desc);
  } else if (e->bsd) {
    /* Gen7's video engine: awake (its idle message off) while its tail
       moves, else the move may be lost (i915's gen6_bsd_submit_request) */
    ig_wreg_pulse(GEN6_BSD_SLEEP_PSMI_CONTROL, MASKED_ON(GEN6_BSD_SLEEP_MSG_DISABLE));
    ig_wreg_pulse(GEN6_BSD_RNCID, 0);
    ig_wreg_pulse(GEN6_BSD_RNCID + 4, 0);
    if (ig_wait_reg(GEN6_BSD_SLEEP_PSMI_CONTROL, GEN6_BSD_SLEEP_INDICATOR, 0, 50000) < 0) rc_say("%s: still asleep\n", e->name);
    ig_wreg_hot(RING_TAIL(e->base), e->wpos);
    (void)ig_rreg(RING_TAIL(e->base));
    ig_wreg_pulse(GEN6_BSD_SLEEP_PSMI_CONTROL, MASKED_OFF(GEN6_BSD_SLEEP_MSG_DISABLE));
  } else
    ig_wreg_hot(RING_TAIL(e->base), e->wpos);
  e->submitted = s;
  e->t_submit = ig_now_us();
  e->busy = 1;
  e->batch_open = 0;
  e->batches++;
  return s;
}

int rg_done(struct ig_ring * e, unsigned int s)
{
  if (!s || !e->started) return 1;
  if (fence_reached(e, s)) { if (s == e->submitted) rg_retire(e, 0); return 1; }
  if (!e->hung && e->busy && ig_now_us() > e->t_submit + e->hang_us) {
    if (fence_reached(e, s)) return 1;
    rg_hang(e, "a batch not done in time");
  }
  return 0;
}

int rg_wait(struct ig_ring * e, unsigned int s, unsigned int us)
{
  long long t0 = ig_now_us(), end = t0 + us;
  for (;;) {
    if (rg_done(e, s)) return 0;
    if (e->hung || ig_now_us() > end) return -1;
    if (e->busy) batch_pause(e); else ig_pause(t0);
  }
}

/* commands elsewhere run from the ring: MI_BATCH_BUFFER_START, to their
   MI_BATCH_BUFFER_END */
int rg_call(struct ig_ring * e, unsigned long long commands)
{
  if (rg_begin(e) < 0 || rg_room(e, 4) < 0) return -1;
  if (gen9()) {
    rg_emit(e, MI_BATCH_BUFFER_START | MI_BATCH_PPGTT | 1);
    rg_emit(e, (unsigned int)commands);
    rg_emit(e, (unsigned int)(commands >> 32));
    rg_emit(e, MI_NOOP);
  } else {
    rg_emit(e, MI_BATCH_BUFFER_START);
    rg_emit(e, (unsigned int)commands);
  }
  return 0;
}

/* the engine's memory, the engine started: 0; or -1 (why_not; all given
   back). The GT awake over it, and over the engine's stop: a sleeping
   one's registers read 0 and lose what is written */
int rg_up(struct ig_ring * e)
{
  e->why_not[0] = 0;
  e->hung = e->started = e->batch_open = e->busy = e->csb_quiet_said = e->trace_csb = e->stamps = 0;
  e->batches = 0;
  e->worst_us = e->sum_us = e->due_us = 0;
  if (ig_alloc(RING_BYTES, "its ring", &e->ring) < 0 || ig_alloc(4096, "its status page", &e->hws) < 0 ||
      (gen9() && ig_alloc(4 * 4096, "its context", &e->ctx) < 0)) {
    snprintf(e->why_not, sizeof e->why_not, "no memory");
    rg_down(e);
    return -1;
  }
  e->R = (volatile unsigned int *)e->ring.cpu;
  e->H = (volatile unsigned int *)e->hws.cpu;
  e->H[FENCE_DW] = 0;
  e->H[FLUSH_DW] = 0;
  ig_clflush(e->H, 4096);
  e->seq = e->submitted = 0;
  if (ig_fw_get() < 0) {
    snprintf(e->why_not, sizeof e->why_not, "the GT not awake");
    rg_down(e);
    return -1;
  }
  e->started = 1;
  if ((gen9() ? start_gen9(e) : start_gen7(e)) < 0) {
    rg_state(e, "not started");
    rg_down(e);
    ig_fw_put();
    return -1;
  }
  ig_fw_put();
  return 0;
}

void rg_down(struct ig_ring * e)
{
  if (e->started) {
    int awake = ig_fw_get() == 0;
    if (e->busy && !e->hung) rg_retire(e, 1);
    if (!e->hung) rg_stop_engine(e, 0);
    if (e->busy) { e->busy = 0; ig_fw_put(); }
    if (awake) ig_fw_put();
    e->started = 0;
  }
  e->batch_open = 0;
  if (e->ring.cpu) ig_free(&e->ring);
  if (e->hws.cpu) ig_free(&e->hws);
  if (e->ctx.cpu) ig_free(&e->ctx);
  e->R = e->H = e->ST = NULL;
}

#endif
