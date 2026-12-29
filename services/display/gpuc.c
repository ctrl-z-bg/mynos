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
 * gpuc: displayd as gpud's client (gpu/1; see gpuc.h, doc/decisions/gpu.md,
 * mynos-rawl.1). The protocol's requests by hand (mynos_wire.h): caps,
 * import, release, submit, wait. Every request a connection of its own,
 * its answer awaited 2 s at most.
 */
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "gpuc.h"
#include "vlayer.h"

#define PROTOCOL "gpu/1"
#define CAN_COPY 1
#define CAN_CONVERT 4
#define CAN_KEYED 16
#define CAN_NONCOHERENT 64                     /* (the GPU does not see the processor's caches: back written back first) */
#define KEY 0xFE000000u                        /* (displayd's HOLE: a back buffer's pixel that is a layer's) */

static int port = -1, lost, copies, live, dark;
static unsigned int can;
static long long last_fence, waited_us;
static void (*on_lost)(void);
static int h_back = -1, h_fb = -1;
static int bw, bh, fbw;
static unsigned long fb_bytes_;
static const unsigned int * back_cpu;          /* (back, displayd's mapping: its rows written back for a GPU that
                                                  does not see the caches) */

void gscreen_back_cpu(const unsigned int * p) { back_cpu = p; }

/* rows y0..y1, columns x0..x1 of back out of the processor's caches, into
   memory (an Intel Atom's GT reads memory unless the GTT snoops) */
static void clean_rows(int x0, int y0, int x1, int y1)
{
#if defined __x86_64__ || defined __i386__
  int y;
  if (!back_cpu || !(can & CAN_NONCOHERENT)) return;
  for (y = y0; y < y1; y++) {
    unsigned long a = (unsigned long)(back_cpu + (long)y * bw + x0) & ~63ul, e = (unsigned long)(back_cpu + (long)y * bw + x1);
    for (; a < e; a += 64) __asm__ volatile ("clflush (%0)" : : "r"(a) : "memory");
  }
  __asm__ volatile ("mfence" : : : "memory");
#else
  (void)x0; (void)y0; (void)x1; (void)y1;
#endif
}

static long long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000LL + t.tv_nsec / 1000;
}

/* a request (w: the protocol, its number and arguments written): its Ok
   reply's reader in *r and the message in *m (freed by the caller), or -1
   (its error said once) */
static int call(wire_writer * w, wire_reader * r, mynos_msg_t ** m, int ms)
{
  int ch, ok = -1;
  static int said;
  if (port < 0 || w->error) { wire_writer_free(w); return -1; }
  ch = mynos_connectToPort(port);
  if (ch >= 0 && mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, m, 0, (unsigned)ms) >= 0) {
    wire_reader_init(r, (*m)->start, (*m)->size);
    if (wire_get_int(r) == 0) ok = 0;
    else {
      char e[300];
      wire_get_cstring(r, e, sizeof e);
      if (said++ < 8) mynos_log("displayd: gpud: %s\n", e);
      mynos_freeMsg(m);
    }
  } else if (said++ < 8) mynos_log("displayd: gpud: no answer\n");
  if (ch >= 0) mynos_freeChannel(ch);
  wire_writer_free(w);
  return ok;
}

static void request(wire_writer * w, int n)
{
  wire_writer_init(w);
  wire_put_cstring(w, PROTOCOL);
  wire_put_int(w, n);
}

static void give_up(const char * why)
{
  if (lost || !live) return;
  lost = 1;
  mynos_log("displayd: the GPU given up for this session (%s): displayd in software\n", why);
  if (on_lost) on_lost();
}

void gscreen_on_lost(void (*fn)(void)) { on_lost = fn; }

void gscreen_dark(int on) { dark = on; }

int gscreen_wanted(void)
{
  return mynos_switch("gpuscreen", NULL, 0) != NULL || mynos_switch("gpuvideo", NULL, 0) != NULL;
}

static int import(unsigned long phys, unsigned long bytes)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  int h;
  request(&w, 1);
  wire_put_int(&w, (long long)phys);
  wire_put_int(&w, (long long)((bytes + 4095) & ~4095ul));
  if (call(&w, &r, &m, 2000) < 0) return -1;
  h = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  return r.error ? -1 : h;
}

static void release(int h)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  if (h < 0) return;
  request(&w, 2);
  wire_put_int(&w, h);
  if (call(&w, &r, &m, 1000) == 0) mynos_freeMsg(&m);
}

/* ---- the jobs, kept until the flush ---- */

#define NJOB 256
#define JINTS 40
static struct { int n, boolat; long long v[JINTS]; } jobs[NJOB];   /* (boolat: an option's bool there, else 0) */
static int njobs;

static long long * job(int kind, int n)
{
  if (njobs >= NJOB) gscreen_flush();
  if (njobs >= NJOB || n + 1 > JINTS) return NULL;
  jobs[njobs].n = n + 1;
  jobs[njobs].boolat = 0;
  jobs[njobs].v[0] = kind;
  return jobs[njobs++].v + 1;
}

static void surf(long long * v, int h, unsigned long off, int pitch, int w, int ht)
{
  v[0] = h; v[1] = (long long)off; v[2] = pitch; v[3] = w; v[4] = ht;
}

void gscreen_flush(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  int i, k;
  if (!njobs) return;
  if (!live || lost) { njobs = 0; return; }
  request(&w, 3);
  wire_put_int(&w, njobs);
  for (i = 0; i < njobs; i++)
    for (k = 0; k < jobs[i].n; k++) {
      if (jobs[i].boolat && k == jobs[i].boolat) wire_put_bool(&w, (int)jobs[i].v[k]);
      else wire_put_int(&w, jobs[i].v[k]);
    }
  njobs = 0;
  if (call(&w, &r, &m, 2000) < 0) { give_up("a submit refused"); return; }
  last_fence = wire_get_int(&r);
  mynos_freeMsg(&m);
}

void gscreen_wait(void)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m;
  long long t0;
  int done;
  if (!live || lost || !last_fence) return;
  t0 = now_us();
  request(&w, 4);
  wire_put_int(&w, last_fence);
  wire_put_int(&w, 1000);
  if (call(&w, &r, &m, 3000) < 0) { give_up("no answer to a wait"); return; }
  done = wire_get_bool(&r);
  mynos_freeMsg(&m);
  waited_us += now_us() - t0;
  if (!done) { give_up("a fence not reached in 1 s"); return; }
  last_fence = 0;
}

long long gscreen_waited(void) { long long t = waited_us; waited_us = 0; return t; }

int gscreen_live(void) { return live && !lost; }
int gscreen_copies(void) { return live && !lost && copies; }

int gscreen_copy(int x0, int y0, int x1, int y1)
{
  long long * v;
  if (!gscreen_copies() || x0 >= x1 || y0 >= y1 || x0 < 0 || y0 < 0 || x1 > bw || y1 > bh) return -1;
  if (!(v = job(0, 16))) return -1;
  clean_rows(x0, y0, x1, y1);
  surf(v, h_back, 0, bw * 4, bw, bh);
  v[5] = x0; v[6] = y0; v[7] = x1 - x0; v[8] = y1 - y0;
  surf(v + 9, h_fb, 0, fbw * 4, fbw, (int)(fb_bytes_ / ((unsigned long)fbw * 4)));
  v[14] = x0; v[15] = y0;
  return 0;
}

static struct { unsigned long phys, bytes; int h; } mem[16];
static int nmem;

void gscreen_down(void)
{
  int i;
  if (!live) return;
  if (!lost) {
    gscreen_flush();
    gscreen_wait();
    for (i = 0; i < nmem; i++) release(mem[i].h);
    release(h_back);
    release(h_fb);
  }
  nmem = 0;
  h_back = h_fb = -1;
  live = 0;
}

int gscreen_up(unsigned long back_phys, unsigned long back_bytes, int w, int h,
               unsigned long fb_phys, unsigned long fb_bytes, int fbw_)
{
  wire_writer o;
  wire_reader r;
  mynos_msg_t * m;
  char name[100], eng[300];
  if (live) gscreen_down();
  lost = 0; copies = 0; last_fence = 0; njobs = 0; nmem = 0;
  if (!gscreen_wanted()) return -1;
  if ((port = mynos_registryLookUp("gpu")) < 0) {
    mynos_log("displayd: /etc/drivers/gpuscreen or gpuvideo, but no gpud (no GPU it drives): in software\n");
    return -1;
  }
  request(&o, 0);
  if (call(&o, &r, &m, 2000) < 0) return -1;
  wire_get_cstring(&r, name, sizeof name);
  can = (unsigned int)wire_get_int(&r);
  wire_get_cstring(&r, eng, sizeof eng);
  mynos_freeMsg(&m);
  mynos_log("displayd: gpud: %s, in hardware %u (%s)\n", name, can, eng[0] ? eng : "nothing");
  if (!back_phys || (back_phys & 4095) || fb_phys & 4095) {
    mynos_log("displayd: gpud: the back buffer or the screen not on pages: in software\n");
    return -1;
  }
  if ((h_back = import(back_phys, back_bytes)) < 0 || (h_fb = import(fb_phys, fb_bytes)) < 0) {
    release(h_back);
    h_back = -1;
    mynos_log("displayd: gpud: the back buffer or the screen not imported: in software\n");
    return -1;
  }
  bw = w; bh = h; fbw = fbw_; fb_bytes_ = fb_bytes;
  live = 1;
  copies = mynos_switch("gpuscreen", NULL, 0) && (can & CAN_COPY);
  mynos_log("displayd: gpud: the screen imported (back %d, screen %d)%s%s\n", h_back, h_fb,
            copies ? ": its copies by the GPU" : "", copies && (can & CAN_NONCOHERENT) ? " (back's rows written back first)" : "");
  return 0;
}

/* ---- the video layers' backend (vl_ops): pictures converted into the
   screen where back's pixels are the key ---- */

static struct { int on, dirty; struct vl_picture p; int sx, sy, sw, sh, dx, dy, dw, dh; } lay[VL_LAYERS];

int gvl_memory(unsigned long phys, unsigned long bytes)
{
  int i, h;
  if (!gscreen_live()) return -1;
  for (i = 0; i < nmem; i++) if (phys >= mem[i].phys && phys + bytes <= mem[i].phys + mem[i].bytes) return mem[i].h;
  if (nmem >= 16 || (h = import(phys & ~4095ul, ((phys & 4095) + bytes + 4095) & ~4095ul)) < 0) return -1;
  mem[nmem].phys = phys & ~4095ul; mem[nmem].bytes = ((phys & 4095) + bytes + 4095) & ~4095ul; mem[nmem].h = h;
  nmem++;
  return h;
}

/* the memory holding a picture's planes: its handle and the planes'
   offsets in it */
static int mem_of(const struct vl_picture * p, unsigned long * off)
{
  int i, k;
  for (i = 0; i < nmem; i++) {
    int ok = 1;
    for (k = 0; k < 3; k++) {
      if (!p->plane[k]) { off[k] = 0; continue; }
      if (p->plane[k] < mem[i].phys || p->plane[k] >= mem[i].phys + mem[i].bytes) { ok = 0; break; }
      off[k] = p->plane[k] - mem[i].phys;
    }
    if (ok) return mem[i].h;
  }
  return -1;
}

/* a layer's part within (x0, y0, x1, y1) converted: a job */
static void convert(int i, int x0, int y0, int x1, int y1)
{
  long long * v;
  unsigned long off[3];
  int h, nv12;
  if (!lay[i].on || !gscreen_live() || dark) return;
  if ((h = mem_of(&lay[i].p, off)) < 0) {        /* (not mapped: the layer would stay a hole) */
    give_up("a layer's picture in memory gpud has not mapped");
    return;
  }
  if (x0 < lay[i].dx) x0 = lay[i].dx;
  if (y0 < lay[i].dy) y0 = lay[i].dy;
  if (x1 > lay[i].dx + lay[i].dw) x1 = lay[i].dx + lay[i].dw;
  if (y1 > lay[i].dy + lay[i].dh) y1 = lay[i].dy + lay[i].dh;
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x1 > bw) x1 = bw;
  if (y1 > bh) y1 = bh;
  if (x0 >= x1 || y0 >= y1) return;
  nv12 = lay[i].p.plane[2] == 0;
  /* (the picture 10, its rectangle 4, the screen 5, its rectangle 4, the
     filter, the clip 4, the option's bool, back 5, its corner 2, the key) */
  if (!(v = job(2, 10 + 4 + 5 + 4 + 1 + 4 + 1 + 5 + 2 + 1))) return;
  jobs[njobs - 1].boolat = 1 + 28;
  v[0] = h; v[1] = (long long)off[0]; v[2] = (long long)off[1]; v[3] = (long long)(nv12 ? 0 : off[2]);
  v[4] = lay[i].p.pitch[0]; v[5] = lay[i].p.pitch[1]; v[6] = lay[i].p.width; v[7] = lay[i].p.height;
  v[8] = nv12; v[9] = lay[i].p.colours;
  v[10] = lay[i].sx; v[11] = lay[i].sy; v[12] = lay[i].sw; v[13] = lay[i].sh;
  surf(v + 14, h_fb, 0, fbw * 4, fbw, (int)(fb_bytes_ / ((unsigned long)fbw * 4)));
  v[19] = lay[i].dx; v[20] = lay[i].dy; v[21] = lay[i].dw; v[22] = lay[i].dh;
  v[23] = 1;                                           /* (smooth) */
  v[24] = x0; v[25] = y0; v[26] = x1 - x0; v[27] = y1 - y0;
  v[28] = 1;                                           /* (keyed: the option's bool) */
  surf(v + 29, h_back, 0, bw * 4, bw, bh);
  v[34] = lay[i].dx; v[35] = lay[i].dy; v[36] = KEY;
}

static void gvl_layer(int i, const struct vl_picture * p, int sx, int sy, int sw, int sh, int dx, int dy, int dw, int dh)
{
  if (!p) { lay[i].on = 0; return; }
  lay[i].on = 1; lay[i].dirty = 1; lay[i].p = *p;
  lay[i].sx = sx; lay[i].sy = sy; lay[i].sw = sw; lay[i].sh = sh;
  lay[i].dx = dx; lay[i].dy = dy; lay[i].dw = dw; lay[i].dh = dh;
}

static void gvl_commit(void)
{
  int i, any = 0;
  for (i = 0; i < VL_LAYERS; i++)
    if (lay[i].on && lay[i].dirty) { lay[i].dirty = 0; convert(i, 0, 0, bw, bh); any = 1; }
  if (any) gscreen_flush();
}

static void gvl_present(int x0, int y0, int x1, int y1)
{
  int i;
  for (i = 0; i < VL_LAYERS; i++) if (lay[i].on) { convert(i, x0, y0, x1, y1); lay[i].dirty = 0; }
}

static int gvl_rects(int (*r)[4], int max)
{
  int i, n = 0;
  for (i = 0; i < VL_LAYERS && n < max; i++)
    if (lay[i].on) { r[n][0] = lay[i].dx; r[n][1] = lay[i].dy; r[n][2] = lay[i].dx + lay[i].dw; r[n][3] = lay[i].dy + lay[i].dh; n++; }
  return n;
}

static void gvl_release(void)
{
  int i;
  for (i = 0; i < VL_LAYERS; i++) lay[i].on = 0;
}

static const struct vl_ops gvl_ops = {
  .name = "the GPU's converter (gpud; no planes)", .layout = VL_I420,
  .layer = gvl_layer, .commit = gvl_commit, .release = gvl_release, .hole = 0,
  .into_screen = 1, .present = gvl_present, .rects = gvl_rects,
};

int gvl_init(void)
{
  if (!gscreen_live() || !mynos_switch("gpuvideo", NULL, 0)) return -1;
  if ((can & (CAN_CONVERT | CAN_KEYED)) != (CAN_CONVERT | CAN_KEYED)) {
    mynos_log("displayd: /etc/drivers/gpuvideo, but gpud does not convert keyed here: video in software\n");
    return -1;
  }
  if (fbw % 64) {                                /* (a 3D engine's render target: rows a multiple of 64 pixels) */
    mynos_log("displayd: /etc/drivers/gpuvideo, but the screen's rows (%d pixels) are not the GPU's: video in software\n", fbw);
    return -1;
  }
  gvl_release();
  vl_use(&gvl_ops);
  mynos_log("displayd: video layers by the GPU's converter (gpud), keyed into the screen\n");
  return 0;
}
