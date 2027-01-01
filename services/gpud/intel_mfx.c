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
 * intel_mfx.c: H.264 decoded by an Intel GPU's media engine (MFX), served
 * as decode/1 to mediad (mynos-rawl.6; doc/decisions/gpu.md, "The media
 * engine"): on by itself on Ivy Bridge, elsewhere with
 * /etc/drivers/gpumfx ("off" in it: off; gpumfxhang, a test: each stream's 21st
 * picture hangs the engine). The engine's ring: intel_ring.c; the
 * commands, the references: intel_avc.c; here its memory, a picture's run,
 * its way out: read from its tiles by the processor into the client's
 * slot, in display order (d1hold.h).
 */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <sys/mman.h>
#include <mynos.h>
#include "intel_int.h"
#include "intel_regs.h"

#if defined __x86_64__ && MEDIA_PATENTED

#include "intel_avc.h"
#include "../media/d1hold.h"

#define MAX_W 2048
#define MAX_H 1152

static struct ig_ring V = {
  .name = "the media engine", .base = BSD_RING_BASE, .hws_gen7 = BSD_HWS_PGA_GEN7, .reset = GEN6_GRDOM_MEDIA,
  .fault_gen7 = GEN6_RING_FAULT_VCS, .bsd = 1, .hang_us = 500000
};
static pthread_mutex_t mx = PTHREAD_MUTEX_INITIALIZER;
static int up, threads_on, swizzled, snooped, hangs, hang_test;
static long long picture_us;                    /* (the last picture's: the next one's guess) */

static struct {
  int on, w, h;
  struct avc_dec d;
  struct d1_hold hold;
  size_t slot_bytes;
  long long pictures, engine_us, out_us;
} U;
static struct ig_mem pieces[2 * AVC_SURFACES + 3];

/* ---- intel_avc.c's memory, its batches ---- */

static int m_alloc(void * c, size_t bytes, const char * who, struct avc_mem * m)
{
  size_t i;
  (void)c;
  for (i = 0; i < sizeof pieces / sizeof pieces[0]; i++)
    if (!pieces[i].cpu) {
      if (ig_alloc(bytes, who, &pieces[i]) < 0) return -1;
      m->cpu = (unsigned char *)pieces[i].cpu;
      m->gpu = pieces[i].gpu;
      m->size = pieces[i].bytes;
      m->of = &pieces[i];
      return 0;
    }
  return -1;
}

static void m_release(void * c, struct avc_mem * m) { (void)c; ig_free_back(m->of); }

static long long engine_total;            /* (the engine's time at work, all streams) */

static int m_run(void * c, const struct avc_mem * batch, size_t bytes, const struct avc_mem * bits, size_t bits_bytes)
{
  unsigned int s;
  (void)c;
  if (hang_test && U.pictures == 20) {          /* (gpumfxhang: this one never ends) */
    uint32_t * b = (uint32_t *)(void *)batch->cpu;
    b[0] = MI_BATCH_BUFFER_START | (U.d.gen >= 9 ? MI_BATCH_PPGTT | 1 : 0);
    b[1] = (uint32_t)batch->gpu;
    b[2] = 0;
    rc_say("the media engine: gpumfxhang: a batch that loops\n");
  }
  ig_clflush(batch->cpu, bytes);
  ig_clflush(bits->cpu, bits_bytes);
  if (rg_call(&V, batch->gpu) < 0) return -1;
  V.due_us = picture_us;
  s = rg_fence(&V);
  if (rg_wait(&V, s, V.hang_us + 50000) < 0) { hangs++; return -1; }
  picture_us = ig_now_us() - V.t_submit;
  U.engine_us += picture_us;
  engine_total += picture_us;
  return 0;
}

/* ---- decode/1's backend ---- */

static const char * open_l(const struct d1_stream * s, size_t * slot_bytes, int * layout, int * slots)
{
  if (!up) return "the media engine is off (/etc/drivers/gpumfx, gpud again)";
  if (U.on) return "busy";
  if (V.hung) {                                 /* (reset then: started again, three times at most) */
    if (hangs >= 3) return "the media engine hung three times (gpud again starts it)";
    rg_down(&V);
    if (rg_up(&V) < 0) return "the media engine did not start again after a hang";
    rc_say("the media engine: started again after a hang\n");
  }
  if (!(s->layouts & 1 << D1_NV12)) return "NV12 pictures only";
  if (s->profile && !d1_profile_bit(s->profile)) return "a profile it has not (Baseline, Main, High only)";
  if (s->width <= 0 || s->height <= 0) return "the stream's size not known";
  if (s->width > MAX_W || s->height > MAX_H) return "larger than 2048x1152";
  memset(&U, 0, sizeof U);
  U.w = s->width;
  U.h = s->height;
  U.d.gen = ig_info()->gen;
  U.d.mocs = 2;                                 /* (entry 1: as the page tables say) */
  U.d.max_w = MAX_W;
  U.d.max_h = MAX_H;
  U.d.alloc = m_alloc;
  U.d.release = m_release;
  U.d.run = m_run;
  h264_parser_init(&U.d.p);
  U.hold.reorder = 2;                           /* (until the SPS says) */
  U.slot_bytes = *slot_bytes = (size_t)((s->width + 15) & ~15) * (size_t)((s->height + 15) & ~15) * 3 / 2 + 4096;
  *layout = D1_NV12;
  *slots = D1_SLOTS_MAX;
  U.on = 1;
  rc_say("the media engine: a stream, %dx%d\n", U.w, U.h);
  return NULL;
}

static const char * send_l(const uint8_t * au, size_t n, long long pts)
{
  static struct h264_picture pic;
  const struct h264_sps * s;
  struct d1_picture o;
  unsigned char * to;
  int k, cx, cy, cw, ch;
  unsigned int pitch;
  size_t bytes;
  long long t;
  if (!U.on) return "no session";
  if (V.hung) return "the media engine hung";
  k = avc_decode(&U.d, au, n, &pic);
  if (k == -1) return NULL;
  if (k < 0) { rc_say("the media engine: %s\n", U.d.error); return U.d.error; }
  s = pic.sps;
  cx = s->crop_x & ~1; cy = s->crop_y & ~1; cw = s->crop_w & ~1; ch = s->crop_h & ~1;
  pitch = ((unsigned int)cw + 15) & ~15u;
  bytes = (size_t)pitch * (size_t)ch * 3 / 2;
  if (bytes > U.slot_bytes) return "a picture larger than the session's slots";
  U.hold.reorder = h264_reorder(s);
  if (U.hold.reorder > D1H_MAX - 2) U.hold.reorder = D1H_MAX - 2;
  if (!(to = d1h_take(&U.hold, bytes))) return "no room for a picture held";
  t = ig_now_us();
  if (!snooped) ig_clflush(U.d.s[k].px.cpu, U.d.s[k].px.size);
  avc_copy_out(&U.d, k, cx, cy, cw, ch, to, to + (size_t)pitch * (size_t)ch, pitch, swizzled);
  U.out_us += ig_now_us() - t;
  U.pictures++;
  memset(&o, 0, sizeof o);
  o.pts = pts;
  o.width = cw;
  o.height = ch;
  o.offset[1] = (long)pitch * ch;
  o.offset[2] = o.offset[1] + 1;
  o.pitch[0] = o.pitch[1] = o.pitch[2] = (int)pitch;
  d1h_put(&U.hold, &o, pic.mmco5 ? 0 : pic.poc, pic.idr || pic.mmco5);
  return NULL;
}

static void close_l(void)
{
  if (!U.on) return;
  d1h_drop(&U.hold);
  avc_free(&U.d);                               /* (hung: reset, so it writes no more) */
  rc_say("the media engine: the stream's end: %lld pictures, each %lld us in the engine, %lld to give it out\n", U.pictures,
         U.pictures ? U.engine_us / U.pictures : 0, U.pictures ? U.out_us / U.pictures : 0);
  U.on = 0;
}

#define LOCKED(what) do { pthread_mutex_lock(&mx); what; pthread_mutex_unlock(&mx); } while (0)
static const char * m_open(void * c, const struct d1_stream * s, size_t * b, int * l, int * n)
{ const char * e; (void)c; LOCKED(e = open_l(s, b, l, n)); return e; }
static const char * m_send(void * c, const uint8_t * au, size_t n, long long pts)
{ const char * e; (void)c; LOCKED(e = send_l(au, n, pts)); return e; }
static const char * m_flush(void * c) { (void)c; LOCKED(U.hold.flushing = 1; d1h_due(&U.hold)); return NULL; }
static void m_more(void * c) { (void)c; LOCKED(d1h_due(&U.hold)); }
static const char * m_reset(void * c) { (void)c; LOCKED(d1h_drop(&U.hold); if (U.on) avc_forget(&U.d)); return NULL; }
static void m_close(void * c) { (void)c; LOCKED(close_l()); }
static long long m_busy(void * c) { (void)c; return engine_total; }
static int m_state(void * c) { (void)c; return !up ? 1 : V.hung && hangs >= 3 ? 2 : 0; }
static int m_quit(void * c) { (void)c; return -1; }      /* (gpud's to end: gpud stop) */

static struct d1_backend backend = {
  "Intel's media engine", "h264", MAX_W, MAX_H, D1_PROFILE_BASELINE | D1_PROFILE_MAIN | D1_PROFILE_HIGH, 1 << D1_NV12,
  m_open, m_send, m_flush, m_reset, m_close, m_quit, m_more, NULL, 0, m_busy, m_state
};

static void * serve(void * a)
{
  (void)a;
  mynos_threadName("decode1");
  if (d1_serve(&backend, NULL) < 0) rc_say("decode/1 not served: its name taken (another decoder)\n");
  return NULL;
}

/* ---- up, down (gpud's) ---- */

int ig_mfx_up(void)
{
  const struct ig_info * I = ig_info();
  unsigned int s;
  int r;
  pthread_t t;
  if (V.started) return -1;
  if ((r = rg_up(&V)) < 0) { rc_say("the media engine: not up (%s)\n", V.why_not); return -1; }
  /* first its ring alone */
  if (rg_begin(&V) < 0 || (s = rg_fence(&V), rg_wait(&V, s, V.hang_us + 50000)) < 0) {
    rc_say("the media engine: not up (its ring's fence not reached)\n");
    if (!V.hung) rg_hang(&V, "its ring's test");
    rg_down(&V);
    return -1;
  }
  rg_state(&V, "after the ring's test");
  if (I->gen >= 9) {
    /* its cache policies' entry 1: as the page tables say (i915's table) */
    ig_wreg(GEN9_MFX0_MOCS(1), 0x38);
    swizzled = 0;
  } else {
    /* do its tiles swizzle bit 6? (as the firmware left it) */
    unsigned int tilectl = ig_rreg(TILECTL), arb = ig_rreg(ARB_MODE);
    swizzled = (tilectl & TILECTL_SWZCTL) && (arb & ARB_MODE_SWIZZLE_IVB);
    rc_say("the media engine: TILECTL %08x, ARB_MODE %08x: its tiles %sswizzled\n", tilectl, arb, swizzled ? "" : "not ");
  }
  snooped = I->llc || ig_coherent() > 0;
  picture_us = 0;
  hangs = 0;
  hang_test = mynos_switch("gpumfxhang", NULL, 0) != NULL;
  if (I->gen == 7) backend.rate = 1920ll * 1080 * 120;   /* (measured: 1080p in 2.6 ms with its way out) */
  LOCKED(up = 1);
  if (!threads_on && pthread_create(&t, NULL, serve, NULL) == 0) { pthread_detach(t); threads_on = 1; }
  rc_say("the media engine: up: H.264 to %dx%d, the processor's caches %s\n", MAX_W, MAX_H, snooped ? "seen" : "written back for it");
  return 0;
}

void ig_mfx_down(void)
{
  if (!V.started) return;
  LOCKED(up = 0; close_l());
  rg_down(&V);
  rc_say("the media engine: stopped (%lu batches; the longest %lld us)\n", V.batches, V.worst_us);
}

int ig_mfx_live(void) { return up && !V.hung; }

void ig_mfx_status(char * out, int n)
{
  if (V.hung) snprintf(out, (size_t)n, "the media engine: hung, stopped (%d; the next stream starts it again)", hangs);
  else if (up) snprintf(out, (size_t)n, "the media engine: up: H.264 (decode/1); %lu batches, the longest %lld us%s", V.batches, V.worst_us,
                        U.on ? "; a stream now" : "");
  else if (V.why_not[0]) snprintf(out, (size_t)n, "the media engine: not up (%s)", V.why_not);
  else snprintf(out, (size_t)n, "the media engine: off (/etc/drivers/gpumfx)");
}

#else

int ig_mfx_up(void) { return -1; }
void ig_mfx_down(void) { }
int ig_mfx_live(void) { return 0; }
void ig_mfx_status(char * out, int n) { snprintf(out, (size_t)n, "the media engine: not in this gpud"); }

#endif
