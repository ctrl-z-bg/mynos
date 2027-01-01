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
 * gpud: a GPU's engines in one service (mynos-rawl.1; doc/decisions/gpu.md).
 * The one process that owns a GPU's shared parts (its memory controller
 * as the firmware left it, the GART, its video memory beyond the
 * display's, its engines); displayd keeps the display controller and is a
 * client. Served as "gpu", protocol gpu/1, its first requests:
 *
 *   caps      what is in hardware here (copy, blit, convert, blend, keyed)
 *   import    memory (a driver's: its physical pages, one piece) the GPU
 *             reads and writes, a handle
 *   release   the handle let go
 *   submit    jobs: copy, scaled blit, YUV 4:2:0 to RGB convert-and-scale
 *             (keyed: shown where another picture has a key colour), blend
 *             of a rectangle; a fence
 *   wait      the fence reached, within so many ms
 *   status    what is up, what the self-tests said
 *   again     everything given back, the switches read again, up again
 *   stop      everything given back, gpud ends
 *   usage     the engines, how busy, for whom (usage.h; the command gputop)
 *
 * Hardware-neutral: buffers are memory, jobs are rectangles, the backend
 * (radeon_*.c, the Radeon Palm's: the async DMA engine, the CP and the 3D
 * engine; intel_*.c, an Ivy Bridge's or a Gen9's blitter: copies and
 * fills) says what it does in hardware; what it does not, the client does
 * in software. A program's display/1 buffers by a token displayd confirms,
 * WebGPU's objects (gpu/1 proper, mynos-rawl): later requests.
 *
 * Its switches in /etc/drivers, read at its start and at again: on a
 * Radeon gpudma (the DMA engine), gpucp (the CP), gpu3d (the 3D engine's
 * copies, blits, blends), gpuyuv (its converter); on an Intel gpugtt (the
 * GTT's window), gpublt (the blitter); none: the GPU found and logged only.
 *
 *   gpud            the service (init starts it: a driver)
 *   gpud status     its status, printed
 *   gpud again      the switches read again (the buffers let go)
 *   gpud stop       the GPU given back, gpud ends
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "radeon_int.h"
#include "intel_int.h"
#include "v3d.h"
#include "render.h"
#include "usage.h"

#define SERVICE "gpu"
#define PROTOCOL "gpu/1"

#define CAN_COPY   1
#define CAN_BLIT   2
#define CAN_CONVERT 4
#define CAN_BLEND  8
#define CAN_KEYED  16
#define CAN_FILL   32
#define CAN_NONCOHERENT 64                     /* (the client writes back the caches the GPU reads) */

/* the backend: the Radeon's (radeon_*.c), Intel's (intel_*.c), or */
static int intel;
static int v3d;                          /* a Pi's (v3d.h): no jobs of gpu/1 yet */

/* ---- buffers ---- */

#define NBUF 64
static struct buf { int used, id, pid, vram; unsigned long phys, bytes; unsigned long long gpu; } bufs[NBUF];
static int next_id = 1;

static struct buf * buf_of(int id, int pid)
{
  int i;
  for (i = 0; i < NBUF; i++) if (bufs[i].used && bufs[i].id == id && bufs[i].pid == pid) return &bufs[i];
  return NULL;
}

static void buf_drop(struct buf * b)
{
  if (intel) ig_release(b->gpu, b->bytes);
  else if (!b->vram) rc_gart_unmap(b->gpu, b->bytes);
  b->used = 0;
}

static void bufs_sweep(void)
{
  int i;
  for (i = 0; i < NBUF; i++)
    if (bufs[i].used && !(mynos_processInfo(bufs[i].pid) & MYNOS_PROC_ALIVE)) {
      rc_say("buffer %d: its owner (pid %d) gone: let go\n", bufs[i].id, bufs[i].pid);
      buf_drop(&bufs[i]);
    }
}

/* ---- the engines: up and down ---- */

static int up_dma, up_cp, up_3d, up_yuv;
static const struct rc_module * modules[] = { &rc_module_uvd };
static int module_up[sizeof modules / sizeof modules[0]];

static unsigned int can(void)
{
  unsigned int c = 0;
  if (intel) return ig_can();
  if (v3d) return 0;
  if (rdma_live() || rcp_live()) c |= CAN_COPY;
  if (r3d_live()) c |= CAN_BLIT | CAN_BLEND;
  if (r3d_yuv_live()) c |= CAN_CONVERT | CAN_KEYED;
  return c;
}

static void up(void)
{
  int dma = mynos_switch("gpudma", NULL, 0) != NULL, cp = mynos_switch("gpucp", NULL, 0) != NULL;
  int td = mynos_switch("gpu3d", NULL, 0) != NULL, yuv = mynos_switch("gpuyuv", NULL, 0) != NULL;
  unsigned int i;
  long long t0 = rc_now_us();
  up_dma = up_cp = up_3d = up_yuv = 0;
  if (intel) { ig_up(); return; }
  if (v3d) { v3_up(); return; }
  if (td || yuv) cp = 1;
  rc_say("switches: gpudma %s, gpucp %s, gpu3d %s, gpuyuv %s\n", dma ? "on" : "off", cp ? "on" : "off",
         td ? "on" : "off", yuv ? "on" : "off");
  if (dma || cp) {
    if (rc_gart_up() < 0) { rc_say("no GART: no engines\n"); return; }
    if (dma) up_dma = rdma_up() == 0;
    if (cp && (up_cp = rcp_up() == 0) && (td || yuv)) {
      up_3d = r3d_up(yuv) == 0;
      up_yuv = up_3d && yuv && r3d_yuv_live();
    }
  }
  for (i = 0; i < sizeof modules / sizeof modules[0]; i++) {
    const struct rc_module * m = modules[i];
    module_up[i] = 0;
    if (!m) continue;
    if (m->sw && !mynos_switch(m->sw, NULL, 0)) { rc_say("module %s: off (/etc/drivers/%s)\n", m->name, m->sw); continue; }
    if (!rc_gart_live() && rc_gart_up() < 0) { rc_say("module %s: no GART\n", m->name); continue; }
    module_up[i] = m->up && m->up() == 0;
    rc_say("module %s: %s\n", m->name, module_up[i] ? "up" : "not up");
  }
  rc_say("up in %lld ms: in hardware: %s%s%s%s%s\n", (rc_now_us() - t0) / 1000, can() ? "" : "nothing",
         can() & CAN_COPY ? "copies " : "", can() & CAN_BLIT ? "blits " : "", can() & CAN_BLEND ? "blends " : "",
         can() & CAN_CONVERT ? "conversions (keyed too)" : "");
}

static void down(void)
{
  unsigned int i;
  if (intel) {
    for (i = 0; i < NBUF; i++) if (bufs[i].used) buf_drop(&bufs[i]);
    ig_down();
    return;
  }
  if (v3d) { v3_down(); return; }
  for (i = 0; i < sizeof modules / sizeof modules[0]; i++)
    if (module_up[i] && modules[i]->down) { modules[i]->down(); module_up[i] = 0; }
  for (i = 0; i < NBUF; i++) if (bufs[i].used) buf_drop(&bufs[i]);
  rcp_down();
  rdma_down();
  rc_give_back();
}

/* ---- fences: gpud's, over the engines' ---- */

#define NFENCE 256
static struct { long long id; unsigned int dma, cp, ig; int has_dma, has_cp, has_ig; } fences[NFENCE];
static long long fence_id;

static int fence_done(long long f)
{
  int k = (int)(f % NFENCE);
  if (f <= 0 || f > fence_id) return 1;
  if (fences[k].id != f) return 1;                    /* (long past) */
  return (!fences[k].has_dma || rdma_done(fences[k].dma)) && (!fences[k].has_cp || rcp_done(fences[k].cp)) &&
         (!fences[k].has_ig || ig_done(fences[k].ig));
}

static int fence_wait(long long f, int ms)
{
  int k = (int)(f % NFENCE);
  unsigned int us = (unsigned int)(ms < 0 ? 0 : ms > 2000 ? 2000 : ms) * 1000;
  if (fence_done(f)) return 1;
  if (fences[k].has_dma && rdma_wait(fences[k].dma, us) < 0) return 0;
  if (fences[k].has_cp && rcp_wait(fences[k].cp, us) < 0) return 0;
  if (fences[k].has_ig && ig_wait(fences[k].ig, us) < 0) return 0;
  return 1;
}

/* ---- the jobs ---- */

struct surf { struct buf * b; unsigned long offset; unsigned int pitch, width, height; };

static int get_surf(wire_reader * r, int pid, struct surf * s, char * why)
{
  long long h = wire_get_int(r), off = wire_get_int(r), pitch = wire_get_int(r), w = wire_get_int(r), ht = wire_get_int(r);
  if (r->error) { strcpy(why, "malformed"); return -1; }
  if (!(s->b = buf_of((int)h, pid))) { sprintf(why, "no buffer %lld of yours", h); return -1; }
  if (off < 0 || pitch < 4 || pitch % 4 || w <= 0 || ht <= 0 || w > 16384 || ht > 16384 || pitch < w * 4 ||
      (unsigned long long)off + (unsigned long long)pitch * (unsigned long long)(ht - 1) + (unsigned long long)w * 4 > s->b->bytes) {
    sprintf(why, "a picture outside buffer %lld", h);
    return -1;
  }
  s->offset = (unsigned long)off; s->pitch = (unsigned int)pitch; s->width = (unsigned int)w; s->height = (unsigned int)ht;
  return 0;
}

static struct r3d_surf r3d_of(const struct surf * s)
{
  struct r3d_surf o;
  o.gpu = s->b->gpu + s->offset; o.pitch = s->pitch / 4; o.width = s->width; o.height = s->height;
  return o;
}

static int in_rect(long long x, long long y, long long w, long long h, const struct surf * s)
{
  return x >= 0 && y >= 0 && w > 0 && h > 0 && x + w <= s->width && y + h <= s->height;
}

static unsigned int dma_seq_seen;      /* (the DMA engine's last fence a CP job waited for) */

/* one submit's jobs, done in order: 0 and its fence, or -1 (why) */
static long long submit(wire_reader * r, int pid, char * why)
{
  long long n = wire_get_int(r), i, f;
  int used_dma = 0, used_cp = 0, used_ig = 0;
  unsigned int dma_pending = 0;
  if (r->error || n < 0 || n > 4096) { strcpy(why, "malformed"); return -1; }
  for (i = 0; i < n; i++) {
    long long kind = wire_get_int(r);
    struct surf s, d;
    if (r->error) { strcpy(why, "malformed"); return -1; }
    if (kind == 0) {                                   /* copy */
      long long sx, sy, w, h, dx, dy;
      int ok;
      if (get_surf(r, pid, &s, why) < 0) return -1;
      sx = wire_get_int(r); sy = wire_get_int(r); w = wire_get_int(r); h = wire_get_int(r);
      if (get_surf(r, pid, &d, why) < 0) return -1;
      dx = wire_get_int(r); dy = wire_get_int(r);
      if (r->error || !in_rect(sx, sy, w, h, &s) || !in_rect(dx, dy, w, h, &d)) { strcpy(why, "copy: a rectangle outside"); return -1; }
      {
        unsigned long long src = s.b->gpu + s.offset + (unsigned long long)sy * s.pitch + (unsigned long long)sx * 4;
        unsigned long long dst = d.b->gpu + d.offset + (unsigned long long)dy * d.pitch + (unsigned long long)dx * 4;
        if (intel) { ok = ig_copy(dst, d.pitch, src, s.pitch, (unsigned)w * 4, (unsigned)h) == 0; used_ig = 1; }
        else if (rdma_live()) { ok = rdma_copy(dst, d.pitch, src, s.pitch, (unsigned)w * 4, (unsigned)h) == 0; used_dma = 1; dma_pending = 1; }
        else { ok = rcp_copy(dst, d.pitch, src, s.pitch, (unsigned)w * 4, (unsigned)h) == 0; used_cp = 1; }
      }
      if (!ok) { strcpy(why, "copy: the engine refused (hung?)"); return -1; }
      continue;
    }
    if (kind == 4) {                                   /* fill */
      long long x, y, w, h, colour;
      if (get_surf(r, pid, &d, why) < 0) return -1;
      x = wire_get_int(r); y = wire_get_int(r); w = wire_get_int(r); h = wire_get_int(r); colour = wire_get_int(r);
      if (r->error || !in_rect(x, y, w, h, &d)) { strcpy(why, "fill: a rectangle outside"); return -1; }
      if (!(can() & CAN_FILL)) { strcpy(why, "no fill here (caps)"); return -1; }
      if (ig_fill(d.b->gpu + d.offset + (unsigned long long)y * d.pitch + (unsigned long long)x * 4, d.pitch,
                  (unsigned)w * 4, (unsigned)h, (unsigned int)colour) < 0) { strcpy(why, "fill: the engine refused (hung?)"); return -1; }
      used_ig = 1;
      continue;
    }
    /* (a 3D job after the DMA engine's copies of this submit: the CP
       waits for them) */
    if (dma_pending && rdma_live()) {
      unsigned int ds = rdma_fence();
      if (rcp_wait_dma(ds) < 0) { strcpy(why, "the CP's wait for the DMA engine refused"); return -1; }
      dma_seq_seen = ds; dma_pending = 0;
    }
    if (kind == 1 || kind == 3) {                      /* blit, blend */
      long long sx, sy, sw, sh, dx, dy, dw, dh, filter = 0, mode = 0, alpha = 255;
      struct r3d_surf a, b;
      int ok;
      if (get_surf(r, pid, &s, why) < 0) return -1;
      sx = wire_get_int(r); sy = wire_get_int(r); sw = wire_get_int(r); sh = wire_get_int(r);
      if (get_surf(r, pid, &d, why) < 0) return -1;
      dx = wire_get_int(r); dy = wire_get_int(r);
      if (kind == 1) { dw = wire_get_int(r); dh = wire_get_int(r); filter = wire_get_int(r); }
      else { dw = sw; dh = sh; mode = wire_get_int(r); alpha = wire_get_int(r); }
      if (r->error || !in_rect(sx, sy, sw, sh, &s) || !in_rect(dx, dy, dw, dh, &d) || mode < 0 || mode > 2 || alpha < 0 || alpha > 255) {
        strcpy(why, "blit or blend: a rectangle outside"); return -1;
      }
      if (!r3d_live()) { strcpy(why, "no 3D engine"); return -1; }
      a = r3d_of(&s); b = r3d_of(&d);
      ok = kind == 1 ? r3d_blit(&a, (int)sx, (int)sy, (int)sw, (int)sh, &b, (int)dx, (int)dy, (int)dw, (int)dh, filter != 0) == 0
                     : r3d_blend(&a, (int)sx, (int)sy, (int)sw, (int)sh, &b, (int)dx, (int)dy, (int)mode, (int)alpha) == 0;
      if (!ok) { strcpy(why, "blit or blend: the 3D engine refused (its alignment, or hung)"); return -1; }
      used_cp = 1;
      continue;
    }
    if (kind == 2) {                                   /* convert */
      long long h = wire_get_int(r), off[3], pitch[2], pw, ph, layout, colours, sx, sy, sw, sh, dx, dy, dw, dh, filter;
      long long cx, cy, cw, ch, ux = 0, uy = 0, key = 0;
      int keyed, k;
      struct buf * pb;
      struct r3d_yuv p;
      struct r3d_surf b, u;
      off[0] = wire_get_int(r); off[1] = wire_get_int(r); off[2] = wire_get_int(r);
      pitch[0] = wire_get_int(r); pitch[1] = wire_get_int(r);
      pw = wire_get_int(r); ph = wire_get_int(r); layout = wire_get_int(r); colours = wire_get_int(r);
      sx = wire_get_int(r); sy = wire_get_int(r); sw = wire_get_int(r); sh = wire_get_int(r);
      if (get_surf(r, pid, &d, why) < 0) return -1;
      dx = wire_get_int(r); dy = wire_get_int(r); dw = wire_get_int(r); dh = wire_get_int(r); filter = wire_get_int(r);
      cx = wire_get_int(r); cy = wire_get_int(r); cw = wire_get_int(r); ch = wire_get_int(r);
      keyed = wire_get_bool(r);
      if (keyed) {
        if (get_surf(r, pid, &s, why) < 0) return -1;
        ux = wire_get_int(r); uy = wire_get_int(r); key = wire_get_int(r);
      }
      if (r->error) { strcpy(why, "malformed"); return -1; }
      if (!(pb = buf_of((int)h, pid))) { sprintf(why, "convert: no buffer %lld of yours", h); return -1; }
      if (pw < 2 || ph < 2 || pw > 4096 || ph > 4096 || layout < 0 || layout > 1 || colours < 0 || colours > 5 ||
          pitch[0] < pw || pitch[1] < (layout ? pw : pw / 2)) { strcpy(why, "convert: its picture"); return -1; }
      for (k = 0; k < 3; k++) {
        unsigned long long rows = k ? (unsigned long long)(ph + 1) / 2 : (unsigned long long)ph;
        unsigned long long pt = k ? (unsigned long long)pitch[1] : (unsigned long long)pitch[0];
        if (k == 2 && layout == 1) break;
        if (off[k] < 0 || (unsigned long long)off[k] + pt * rows > pb->bytes) { strcpy(why, "convert: a plane outside its buffer"); return -1; }
      }
      if (sx < 0 || sy < 0 || sw <= 0 || sh <= 0 || sx + sw > pw || sy + sh > ph || dw <= 0 || dh <= 0) {
        strcpy(why, "convert: a rectangle outside"); return -1;
      }
      if (!r3d_yuv_live()) { strcpy(why, "no converter"); return -1; }
      memset(&p, 0, sizeof p);
      p.plane[0] = pb->gpu + (unsigned long long)off[0]; p.plane[1] = pb->gpu + (unsigned long long)off[1];
      p.plane[2] = pb->gpu + (unsigned long long)off[2];
      p.pitch[0] = (unsigned int)pitch[0]; p.pitch[1] = p.pitch[2] = (unsigned int)pitch[1];
      p.width = (unsigned int)pw; p.height = (unsigned int)ph; p.nv12 = layout == 1; p.colours = (int)colours;
      b = r3d_of(&d);
      /* (the clip: within the destination's rectangle and its picture) */
      if (cx < dx) { cw -= dx - cx; cx = dx; }
      if (cy < dy) { ch -= dy - cy; cy = dy; }
      if (cx + cw > dx + dw) cw = dx + dw - cx;
      if (cy + ch > dy + dh) ch = dy + dh - cy;
      if (cx < 0) { cw += cx; cx = 0; }
      if (cy < 0) { ch += cy; cy = 0; }
      if (cx + cw > d.width) cw = d.width - cx;
      if (cy + ch > d.height) ch = d.height - cy;
      if (cw <= 0 || ch <= 0) continue;
      if (keyed) {
        u = r3d_of(&s);
        /* (the under picture under the clip, inside it) */
        if (!in_rect(ux + (cx - dx), uy + (cy - dy), cw, ch, &s)) { strcpy(why, "convert: the under picture outside"); return -1; }
      }
      if (r3d_convert(&p, (int)sx, (int)sy, (int)sw, (int)sh, &b, (int)dx, (int)dy, (int)dw, (int)dh, filter != 0,
                      (int)cx, (int)cy, (int)cw, (int)ch, keyed ? &u : NULL, (int)ux, (int)uy, keyed, (unsigned int)key) < 0) {
        strcpy(why, "convert: the 3D engine refused (hung?)");
        return -1;
      }
      used_cp = 1;
      continue;
    }
    strcpy(why, "an unknown job");
    return -1;
  }
  f = ++fence_id;
  {
    int k = (int)(f % NFENCE);
    fences[k].id = f;
    fences[k].has_dma = used_dma; fences[k].has_cp = used_cp;
    fences[k].dma = used_dma ? rdma_fence() : 0;
    fences[k].cp = used_cp ? rcp_fence() : 0;
    fences[k].has_ig = used_ig;
    fences[k].ig = used_ig ? ig_fence() : 0;
  }
  (void)dma_seq_seen;
  return f;
}

/* ---- usage (usage.h) ---- */

/* submit's users: drivers, few */
static struct { int pid; long long jobs; } copiers[8];

static void copied(int pid)
{
  int i, k = -1;
  for (i = 0; i < 8; i++) {
    if (copiers[i].pid == pid) { copiers[i].jobs++; return; }
    if (k < 0 && (!copiers[i].pid || !(mynos_processInfo(copiers[i].pid) & MYNOS_PROC_ALIVE))) k = i;
  }
  if (k >= 0) { copiers[k].pid = pid; copiers[k].jobs = 1; }
}

static void usage_answer(wire_writer * w)
{
  const struct rc_info * in = rc_info();
  char name[100], note[200] = "no 3D for this GPU yet";
  int state = USAGE_OFF, n = 0, i, k;
  if (v3d) v3_name(name, sizeof name);
  else if (intel) ig_name(name, sizeof name);
  else snprintf(name, sizeof name, "Radeon %s (1002:%04x)", in->family ? in->family : "?", in->device);
  if (v3d) state = v3_state(note, sizeof note);
  else if (intel) state = ig_render_state(note, sizeof note);
  usage_begin(w, name);
  wire_put_int(w, can() ? 2 : 1);
  usage_engine(w, "3D", state, note, render_busy());
  if (can()) usage_engine(w, "copies", USAGE_WORKS, "", -1);
  bufs_sweep();
  for (i = 0; i < 8; i++) {
    int alive = copiers[i].pid && (mynos_processInfo(copiers[i].pid) & MYNOS_PROC_ALIVE);
    if (!alive) copiers[i].pid = 0;
    n += alive;
  }
  render_users(w, 0, can() ? n : 0);
  if (can()) for (i = 0; i < 8; i++) if (copiers[i].pid) {
    long long bytes = 0;
    for (k = 0; k < NBUF; k++) if (bufs[k].used && bufs[k].pid == copiers[i].pid) bytes += (long long)bufs[k].bytes;
    usage_user(w, copiers[i].pid, 0, 1, "copies", -1, copiers[i].jobs, 0, bytes);
  }
  render_refusals(w);
}

/* ---- the service ---- */

static void status_text(char * o, int n)
{
  const struct rc_info * in = rc_info();
  char a[800], b[800];
  if (intel) { ig_status(o, n); return; }
  if (v3d) { v3_status(o, n); return; }
  rdma_status(a, sizeof a);
  rcp_status(b, sizeof b);
  snprintf(o, (size_t)n, "Radeon %s 1002:%04x, video memory %llu MB (%llx), GART %llu MB (%llx)\n%s\n%s\n",
           in->family ? in->family : "?", in->device, in->vram_size >> 20, in->vram_start, in->gtt_size >> 20,
           in->gtt_start, a, b);
}

static const wire_request_doc docs[] = {
  { 1, "caps", "U", "(name:S,can:I,engines:S)",
    "What the GPU does in hardware here: can's bits 1 copy, 2 scaled blit, 4 YUV 4:2:0 to RGB convert-and-scale, "
    "8 blend, 16 keyed convert, 32 fill; 64: the GPU does not see the processor's caches (the client writes back "
    "what it wrote before a submit, and drops its cached lines of what the GPU wrote before reading it); the "
    "engines up, in words." },
  { 0, "import", "(phys:I,bytes:I)", "I",
    "Memory the GPU reads and writes, by its physical pages (one piece, on pages: a driver's DMA memory, or the "
    "screen's video memory): a handle. Drivers only (the io privilege)." },
  { 0, "release", "I", "U", "A handle let go." },
  { 0, "submit", "L<V(0:copy=((I,I,I,I,I),(I,I,I,I),(I,I,I,I,I),(I,I)),1:blit=((I,I,I,I,I),(I,I,I,I),(I,I,I,I,I),(I,I,I,I),I),"
    "2:convert=((I,I,I,I,I,I,I,I,I,I),(I,I,I,I),(I,I,I,I,I),(I,I,I,I),I,(I,I,I,I),O<((I,I,I,I,I),I,I,I)>),"
    "3:blend=((I,I,I,I,I),(I,I,I,I),(I,I,I,I,I),(I,I),I,I),4:fill=((I,I,I,I,I),(I,I,I,I),I))>", "I",
    "Jobs done in order; a fence. A picture is (handle, offset, pitch in bytes, width, height), 32 bits a pixel, "
    "0xAARRGGBB. copy: (src, (x, y, w, h), dst, (x, y)). blit: (src, rect, dst, rect, filter 0 nearest 1 smooth). "
    "convert: (YUV 4:2:0 picture: handle, offsets of Y Cb Cr, pitches of Y and of the chroma, width, height, "
    "layout 0 three planes 1 NV12, colours 0 BT.601 1 BT.709 2 BT.2020 + 3 full range; its rect; dst; dst rect; "
    "filter; the clip, in dst; keyed: the under picture, its pixel under dst rect's corner, the key: the under "
    "picture's pixels where they are not the key). blend: (src, rect, dst, (x, y), mode 0 the alpha over an opaque "
    "source 1 the source's alpha 2 premultiplied, alpha 0-255). fill: (dst, rect, colour). Each kind only where caps "
    "has its bit. Drivers only." },
  { 1, "wait", "(fence:I,ms:I)", "B", "Whether the fence's jobs are done, waiting so many ms at most (2000)." },
  { 1, "status", "U", "S", "What is up and what the self-tests said." },
  { 0, "again", "U", "S", "Everything given back, the switches read again, up again; its status. (The switches "
    "are the administrators', /etc/drivers: this only reads them; the buffers imported are let go.)" },
  { 0, "stop", "U", "U", "The GPU given back as the firmware left it; gpud ends." },
  { 1, "usage", "U", USAGE_SHAPE, USAGE_DOC },
};

static int driver(int pid)
{
  int i = pid > 0 ? mynos_processInfo(pid) : -1;
  return i >= 0 && (i & MYNOS_PRIV_IO);
}

static void serve(int port)
{
  for (;;) {
    int ch = mynos_listenPort(port), pid, stop = 0;
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    long long n;
    char why[200];
    if (ch < 0) continue;
    if (mynos_recv(ch, &msg, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    pid = mynos_channelPeer(ch);
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    why[0] = 0;
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL, "A GPU's engines (gpud): copies, scaled blits, YUV conversion, blends, fences.",
                             docs, sizeof docs / sizeof docs[0]);
    else if (r.error || idlen != strlen(PROTOCOL) || memcmp(id, PROTOCOL, idlen) || (n = wire_get_int(&r)) < 0 || n > 8 || r.error)
      wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    else if ((n == 1 || n == 3) && !driver(pid))
      wire_reply_error(&w, "denied: drivers only (the io privilege), for now");
    else switch (n) {
    case 0: {
      const struct rc_info * in = rc_info();
      char name[64], eng[300];
      snprintf(name, sizeof name, "Radeon %s (1002:%04x)", in->family ? in->family : "?", in->device);
      snprintf(eng, sizeof eng, "%s%s%s%s", rdma_live() ? "the DMA engine; " : "", rcp_live() ? "the CP; " : "",
               r3d_live() ? "the 3D engine; " : "", r3d_yuv_live() ? "its converter" : "");
      if (intel) { ig_name(name, sizeof name); ig_engines(eng, sizeof eng); }
      if (v3d) { v3_name(name, sizeof name); eng[0] = 0; }
      if (!wire_at_end(&r)) { wire_reply_error(&w, "caps: no arguments"); break; }
      wire_reply_ok(&w);
      wire_put_cstring(&w, name);
      wire_put_int(&w, can());
      wire_put_cstring(&w, eng);
      break;
    }
    case 1: {
      long long phys = wire_get_int(&r), bytes = wire_get_int(&r);
      int i, k = -1;
      unsigned long long g;
      int vram = 0;
      if (r.error || !wire_at_end(&r) || phys <= 0 || bytes <= 0 || (phys & 4095) || bytes > (64ll << 20)) {
        wire_reply_error(&w, "import: (physical address on a page, bytes up to 64 MB)"); break;
      }
      bufs_sweep();
      for (i = 0; i < NBUF; i++) if (!bufs[i].used) { k = i; break; }
      if (k < 0) { wire_reply_error(&w, "import: too many buffers"); break; }
      if (intel) {
        if (ig_import((unsigned long)phys, (unsigned long)bytes, &g) < 0) { wire_reply_error(&w, "import: not mapped (no GTT window, or no room)"); break; }
      } else if (rc_aperture_gpu((unsigned long)phys, (unsigned long)bytes, &g) == 0) vram = 1;
      else if (!rc_gart_live() || rc_gart_map((unsigned long)phys, (unsigned long)bytes, &g) < 0) {
        wire_reply_error(&w, "import: not mapped (no GART, or no room)"); break;
      }
      bufs[k].used = 1; bufs[k].id = next_id++; bufs[k].pid = pid; bufs[k].vram = vram;
      bufs[k].phys = (unsigned long)phys; bufs[k].bytes = (unsigned long)bytes; bufs[k].gpu = g;
      rc_trace("buffer %d: pid %d's %lld KB at %llx (%s %llx)\n", bufs[k].id, pid, bytes >> 10, phys,
               vram ? "video memory" : intel ? "GTT" : "GART", g);
      wire_reply_ok(&w);
      wire_put_int(&w, bufs[k].id);
      break;
    }
    case 2: {
      long long h = wire_get_int(&r);
      struct buf * b;
      if (r.error || !wire_at_end(&r)) { wire_reply_error(&w, "release: a handle"); break; }
      if ((b = buf_of((int)h, pid))) buf_drop(b);
      wire_reply_ok(&w);
      break;
    }
    case 3: {
      long long f = submit(&r, pid, why);
      if (f < 0) { char e[260]; snprintf(e, sizeof e, "submit: %s", why); wire_reply_error(&w, e); break; }
      copied(pid);
      wire_reply_ok(&w);
      wire_put_int(&w, f);
      break;
    }
    case 4: {
      long long f = wire_get_int(&r), ms = wire_get_int(&r);
      if (r.error || !wire_at_end(&r)) { wire_reply_error(&w, "wait: (fence, ms)"); break; }
      wire_reply_ok(&w);
      wire_put_bool(&w, fence_wait(f, (int)ms));
      break;
    }
    case 5: case 6: {
      char s[2000];
      if (n == 6) { rc_say("again: asked by pid %d\n", pid); down(); fence_id += NFENCE; up(); }
      status_text(s, sizeof s);
      wire_reply_ok(&w);
      wire_put_cstring(&w, s);
      break;
    }
    case 8:
      if (!wire_at_end(&r)) { wire_reply_error(&w, "usage: no arguments"); break; }
      usage_answer(&w);
      break;
    case 7:
      rc_say("stop: asked by pid %d\n", pid);
      wire_reply_ok(&w);
      stop = 1;
      break;
    }
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(ch);
    if (stop) { down(); rc_say("ended: the GPU as the firmware left it\n"); exit(0); }
  }
}

/* a request to the service: its text reply printed */
static int ask(int n)
{
  int port = mynos_registryLookUp(SERVICE), ch;
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  if (port < 0) { fprintf(stderr, "gpud: no gpu service (no GPU it drives?)\n"); return 1; }
  wire_writer_init(&w);
  wire_put_cstring(&w, PROTOCOL);
  wire_put_int(&w, n);
  ch = mynos_connectToPort(port);
  if (ch < 0 || mynos_send(ch, w.buf, w.len, 0) < 0 || mynos_recv(ch, &m, 0, 30000) < 0) {
    if (ch >= 0) mynos_freeChannel(ch);
    wire_writer_free(&w);
    fprintf(stderr, "gpud: no answer\n");
    return 1;
  }
  mynos_freeChannel(ch);
  wire_writer_free(&w);
  wire_reader_init(&r, m->start, m->size);
  if (wire_get_int(&r) != 0) {
    char e[300];
    wire_get_cstring(&r, e, sizeof e);
    fprintf(stderr, "gpud: %s\n", e);
    mynos_freeMsg(&m);
    return 1;
  }
  if (n != 7) {
    char s[2000];
    wire_get_cstring(&r, s, sizeof s);
    fputs(s, stdout);
  }
  mynos_freeMsg(&m);
  return 0;
}

int main(int argc, char ** argv)
{
  int port;
  if (argc > 1 && !strcmp(argv[1], "status")) return ask(5);
  if (argc > 1 && !strcmp(argv[1], "again")) return ask(6);
  if (argc > 1 && !strcmp(argv[1], "stop")) return ask(7);
  if (argc > 1) { fprintf(stderr, "usage: gpud [status | again | stop]\n"); return 2; }
  if (rc_probe() < 0) {
    if (ig_probe() == 0) intel = 1;
    else if (v3_probe() == 0) v3d = 1;
    else return MYNOS_EXIT_NO_DEVICE;
  }
  port = mynos_registryRegister(SERVICE);
  if (port < 0) { rc_say("cannot register %s (%d)\n", SERVICE, port); if (!intel && !v3d) rc_give_back(); return 1; }
  up();
  serve(port);
  return 0;
}
