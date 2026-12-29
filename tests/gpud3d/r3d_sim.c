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
 * r3d-sim: gpud's CP and 3D engine (services/gpud/radeon_cp.c and
 * radeon_shaders.c, included here) on the host, against a simulated
 * Evergreen CP (mynos-rawl.1, round 29c): a radeon_core.h whose registers
 * and memory are arrays, whose CP runs the ring as it is handed over:
 * every PM4 packet decoded (an unknown one, a count past the ring's
 * hand-over, a register outside its range: a failure), the context
 * registers kept with the preamble's clear state, and each RECTLIST drawn
 * by a reference of the 3D engine for Linux's copy shader: the texture's
 * and the render target's words decoded (base, pitch, sizes, array mode
 * linear or 1D-tiled, format, swizzles, swap, the sampler's filter, the
 * scissors, the blend), checked against the hardware's alignment rules
 * (Linux's evergreen_cs.c), and the pixels written. It proves that gpud's
 * words say what gpud means, under that reference; the hardware's own
 * answer is the round's.
 *
 * Scenarios, each a fresh CP: the hardware as the reference says (variant
 * H right at once); CLEAR_STATE clearing to zeros (A writes nothing, H
 * right); the texture's linear modes or the render target's shuffled as
 * round 29c's picture (the ladder's verdict, its map);
 * /etc/drivers/gpu3dvariant; round 30's CB (a linear target written wrong
 * unless CB_COLOR0_ATTRIB's NON_DISP_TILING_ORDER is set: A's picture as
 * the round's to the pixel, H chosen), and the same whatever the bit (the
 * ladder down to round 30's own verdict); the status after the engines'
 * end (round 29c's "up" after again).
 *
 *   r3d-sim [-v]      (-v: gpud's lines too)
 * Prints "r3d-sim: ok, N checks" or what is wrong; exit 1 then.
 */
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>
#include "../../services/gpud/radeon_cp.c"
#define fbits fbits_sh                     /* (both files have one) */
#include "../../services/gpud/radeon_shaders.c"
#undef fbits

#define VRAM_BASE 0xF00000000ull
#define VRAM_SIZE (96u << 20)
#define GART_BASE 0xF10000000ull
#define SYS_SIZE (32u << 20)
static unsigned char * vram, * sysm;
static unsigned long vram_used, sys_used;
static uint32_t regs[0x40000 / 4];
static uint32_t clear_ctx[0x1000 / 4];                 /* (the preamble's state: CLEAR_STATE's) */
static uint32_t res[512 * 8], samp[64 * 3];
static int preamble, bad, verbose, checks, clear_zero, fault;
/* (fault 1: the TA's linear modes shuffled as round 29c's picture, 2: the
   CB's; 3: the CB as round 30 found it, a linear target written wrong
   unless CB_COLOR0_ATTRIB's NON_DISP_TILING_ORDER is set (Mesa's); 4: the
   same whatever the bit: the ladder's way down when H is not the cure) */
static char logbuf[1 << 17];
static size_t loglen;
static const char * switches = "";
static long long draws;

static void sim_fail(const char * fmt, ...)
{
  va_list a;
  va_start(a, fmt);
  printf("r3d-sim: FAIL: ");
  vprintf(fmt, a);
  va_end(a);
  bad = 1;
}

/* ---- the core's interface ---- */

void rc_say(const char * fmt, ...)
{
  va_list a;
  char line[800];
  va_start(a, fmt);
  vsnprintf(line, sizeof line, fmt, a);
  va_end(a);
  if (verbose) printf("  gpud: %s", line);
  if (loglen + strlen(line) + 1 < sizeof logbuf) { memcpy(logbuf + loglen, line, strlen(line) + 1); loglen += strlen(line); }
}
void rc_trace(const char * fmt, ...) { (void)fmt; }
void rc_state(const char * when) { (void)when; }
int rc_gart_live(void) { return 1; }
void rc_hdp_flush(void) {}
void rc_udelay(unsigned int us) { (void)us; }
long long rc_now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000; }
int mynos_sleep(unsigned long us) { (void)us; return 0; }
const volatile unsigned int * rdma_fence_page(unsigned long long * gpu) { (void)gpu; return NULL; }

const char * mynos_switch(const char * name, char * word, int size)
{
  static char found[64];
  const char * p = switches;
  size_t n = strlen(name);
  if (word && size > 0) word[0] = 0;
  while ((p = strstr(p, name))) {
    if ((p == switches || p[-1] == ' ') && (p[n] == 0 || p[n] == ' ' || p[n] == '=')) {
      if (p[n] == '=' && word) { int k = 0; p += n + 1; while (*p && *p != ' ' && k < size - 1) word[k++] = *p++; word[k] = 0; }
      snprintf(found, sizeof found, "/etc/drivers/%s", name);
      return found;
    }
    p += n;
  }
  return NULL;
}

long rc_firmware(const char * name, void ** data)
{
  long n = strstr(name, "pfp") ? PFP_UCODE_DWORDS * 4 : ME_UCODE_DWORDS * 4;
  *data = calloc(1, (size_t)n);
  return n;
}

int rc_vram_alloc(unsigned long bytes, unsigned long align, const char * who, struct rc_mem * m)
{
  (void)who;
  vram_used = (vram_used + align - 1) & ~(align - 1);
  if (vram_used + bytes > VRAM_SIZE) return -1;
  m->gpu = VRAM_BASE + vram_used; m->cpu = vram + vram_used; m->phys = 0; m->bytes = bytes;
  memset(vram + vram_used, 0xA5, bytes);                 /* (video memory is not zeroed) */
  vram_used += bytes;
  return 0;
}
void rc_vram_free(struct rc_mem * m) { memset(m, 0, sizeof *m); }
int rc_sys_alloc(unsigned long bytes, const char * who, struct rc_mem * m)
{
  (void)who;
  sys_used = (sys_used + 4095) & ~4095ul;
  if (sys_used + bytes > SYS_SIZE) return -1;
  m->gpu = GART_BASE + sys_used; m->cpu = sysm + sys_used; m->phys = 0; m->bytes = bytes;
  memset(sysm + sys_used, 0, bytes);
  sys_used += bytes;
  return 0;
}
void rc_sys_free(struct rc_mem * m) { memset(m, 0, sizeof *m); }

static unsigned char * at(uint64_t gpu, size_t n)
{
  if (gpu >= VRAM_BASE && gpu + n <= VRAM_BASE + VRAM_SIZE) return vram + (gpu - VRAM_BASE);
  if (gpu >= GART_BASE && gpu + n <= GART_BASE + SYS_SIZE) return sysm + (gpu - GART_BASE);
  sim_fail("an address %llx (%zu bytes) outside the video memory and the GART\n", (unsigned long long)gpu, n);
  return NULL;
}

static void run_ring(void);

unsigned int rc_rreg(unsigned int reg) { return reg < 0x40000 && !(reg & 3) ? regs[reg / 4] : 0xFFFFFFFFu; }
void rc_wreg_hot(unsigned int reg, unsigned int v)
{
  if (reg >= 0x40000 || (reg & 3)) { sim_fail("a register %x\n", reg); return; }
  regs[reg / 4] = v;
  if (reg == CP_RB_WPTR) run_ring();
  if (reg == CP_RB_RPTR_WR) regs[CP_RB_RPTR / 4] = v;
}
void rc_wreg(unsigned int reg, unsigned int v) { rc_wreg_hot(reg, v); }
void rc_wreg_pulse(unsigned int reg, unsigned int v) { if (reg < 0x40000) regs[reg / 4] = v; }
int rc_wait_reg(unsigned int reg, unsigned int mask, unsigned int value, unsigned int us)
{
  (void)us;
  return (rc_rreg(reg) & mask) == value ? 0 : -1;
}

/* ---- the 3D engine's reference ---- */

static float f32(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }
static uint32_t sctx(unsigned int reg) { return regs[reg / 4]; }

struct surf { uint64_t base; unsigned int pitch, w, h, mode, thin; };

/* a pixel's address in a surface (thin: a 1D-tiled one's 8x8 tiles in the
   thin order, CB_COLOR0_ATTRIB's NON_DISP_TILING_ORDER); the faults:
   1 and 2 shuffle round 29c's way (in each 8 pixels of a row, 0-1 and 4-7
   take the pixel 4 on, mod 8); 3 and 4 write a linear target as round 30's
   305U did: in each 8 pixels of a row, x's bit 2 taken from its bit 1 (x
   0-1 and 4-5 at 0-1, 2-3 and 6-7 at 6-7: the later pixels, 4-7, kept; 2-5
   never written). The law reproduces the round's picture exactly (its map,
   16 right in each 8x8 tile, the first pixels' texels); the hardware's
   reason is not known: Mesa's NON_DISP_TILING_ORDER on every linear
   target is the candidate (fault 3) */
static uint64_t px_at(const struct surf * s, unsigned int x, unsigned int y, int is_tex)
{
  if (s->mode == ARRAY_1D_TILED_THIN1) return s->base + 4ull * t1d(x, y, s->pitch, (int)s->thin);
  if (fault == (is_tex ? 1 : 2) && (x & 7) != 2 && (x & 7) != 3) x = (x & ~7u) | ((x + 4) & 7);
  if (!is_tex && (fault == 4 || (fault == 3 && !s->thin))) x = (x & ~7u) | (x & 3) | (x & 2) << 1;
  return s->base + 4ull * ((uint64_t)y * s->pitch + x);
}

static int mode_ok(const char * who, const struct surf * s)
{
  checks++;
  if (s->mode == ARRAY_LINEAR_GENERAL) return 1;
  if (s->mode == ARRAY_LINEAR_ALIGNED) {
    if ((s->base & 255) || (s->pitch & 63)) { sim_fail("%s: linear aligned, base %llx, pitch %u (256 bytes, 64 pixels)\n", who, (unsigned long long)s->base, s->pitch); return 0; }
    return 1;
  }
  if (s->mode == ARRAY_1D_TILED_THIN1) {
    if ((s->base & 255) || (s->pitch & 7) || (s->h & 7)) { sim_fail("%s: 1D-tiled, base %llx, pitch %u, height %u\n", who, (unsigned long long)s->base, s->pitch, s->h); return 0; }
    return 1;
  }
  sim_fail("%s: array mode %u\n", who, s->mode);
  return 0;
}

static unsigned int fetch(const struct surf * t, int x, int y)
{
  unsigned char * p;
  uint32_t v;
  if (x < 0) x = 0;
  if (y < 0) y = 0;
  if (x >= (int)t->w) x = (int)t->w - 1;
  if (y >= (int)t->h) y = (int)t->h - 1;
  if (!(p = at(px_at(t, (unsigned)x, (unsigned)y, 1), 4))) return 0;
  memcpy(&v, p, 4);
  return v;
}

static float factor(unsigned int f, float sa, float ca)
{
  switch (f) {
  case BF_ZERO: return 0;
  case BF_ONE: return 1;
  case BF_SRC_ALPHA: return sa;
  case BF_ONE_MINUS_SRC_ALPHA: return 1 - sa;
  case BF_CONST_ALPHA: return ca;
  case BF_ONE_MINUS_CONST_ALPHA: return 1 - ca;
  }
  sim_fail("a blend factor %u\n", f);
  return 0;
}

static void sim_draw(unsigned int count, unsigned int src_sel)
{
  uint64_t ps = (uint64_t)sctx(SQ_PGM_START_PS) << 8, vs = (uint64_t)sctx(SQ_PGM_START_VS) << 8, vaddr;
  uint32_t * r = &res[176 * 8], * tr = &res[0], w0, w1, cbinfo, sw0, blend;
  unsigned char * p;
  float v[3][4];
  struct surf t, d;
  int i, x0, y0, x1, y1, smooth, sc[4];
  draws++;
  checks++;
  if (regs[VGT_PRIMITIVE_TYPE / 4] != DI_PT_RECTLIST || count != 3 || src_sel != DI_SRC_SEL_AUTO_INDEX) {
    sim_fail("a draw: primitive %u, %u vertices, source %u (not a RECTLIST of 3 auto-indexed)\n", regs[VGT_PRIMITIVE_TYPE / 4], count, src_sel);
    return;
  }
  if (!(p = at(vs, sizeof linux_vs)) || memcmp(p, linux_vs, sizeof linux_vs)) { sim_fail("a draw: the vertex shader at %llx is not Linux's copy shader's\n", (unsigned long long)vs); return; }
  if (!(p = at(ps, sizeof linux_ps)) || memcmp(p, linux_ps, sizeof linux_ps)) { sim_fail("a draw: the pixel shader at %llx is not the copy's (the reference draws only that)\n", (unsigned long long)ps); return; }
  if (sctx(SQ_PGM_START_PS + 12) != 2) sim_fail("a draw: SQ_PGM_EXPORTS_PS %x, not one colour (2)\n", sctx(SQ_PGM_START_PS + 12));
  if ((sctx(SQ_PGM_START_PS + 4) & 0xFF) < 1 || (sctx(SQ_PGM_START_VS + 4) & 0xFF) < 2) sim_fail("a draw: the shaders' GPRs\n");
  /* the vertex buffer: resource 176 (Linux's 0x580) */
  if (r[7] >> 30 != 3) { sim_fail("a draw: no vertex buffer at resource 176\n"); return; }
  vaddr = r[0] | (uint64_t)(r[2] & 0xFF) << 32;
  if (((r[2] >> 8) & 0x7FF) != 16 || r[1] + 1 < 48) { sim_fail("a draw: the vertex buffer's stride %u, size %u\n", (r[2] >> 8) & 0x7FF, r[1] + 1); return; }
  if (((r[3] >> 3) & 0xFFF) != 0x688) sim_fail("a draw: the vertex buffer's swizzle %x\n", (r[3] >> 3) & 0xFFF);
  if (!(p = at(vaddr, 48))) return;
  for (i = 0; i < 12; i++) { uint32_t u; memcpy(&u, p + 4 * i, 4); v[i / 4][i % 4] = f32(u); }
  if (v[0][0] != v[1][0] || v[1][1] != v[2][1]) { sim_fail("a draw: not Linux's rectangle's vertices (x0,y0 x0,y1 x1,y1)\n"); return; }
  /* the texture: resource 0 */
  if (tr[7] >> 30 != 2) { sim_fail("a draw: no texture at resource 0\n"); return; }
  w0 = tr[0]; w1 = tr[1];
  t.base = (uint64_t)tr[2] << 8; t.pitch = (((w0 >> 6) & 0xFFF) + 1) * 8; t.w = ((w0 >> 18) & 0x3FFF) + 1;
  t.h = (w1 & 0x3FFF) + 1; t.mode = w1 >> 28; t.thin = 0;
  if ((w0 & 7) != TEX_DIM_2D || (tr[7] & 0x3F) != FMT_8_8_8_8 || ((tr[4] >> 16) & 0xFFF) != 0x688 || (tr[4] & 0x3FFF) || tr[3] != tr[2])
    sim_fail("a draw: the texture's words %08x %08x %08x %08x %08x .. %08x (dim, format 8_8_8_8, swizzle xyzw, no endian swap)\n",
             tr[0], tr[1], tr[2], tr[3], tr[4], tr[7]);
  if (t.pitch < t.w) sim_fail("a draw: the texture's pitch %u under its width %u\n", t.pitch, t.w);
  if (!mode_ok("the texture", &t)) return;
  sw0 = samp[0];
  if ((sw0 & 0x1FF) != SAMPLER_CLAMP_LAST_TEXEL) sim_fail("a draw: sampler 0's clamps %x\n", sw0 & 0x1FF);
  smooth = (sw0 >> 9 & 3) != 0;
  if (((sw0 >> 9) & 3) != ((sw0 >> 11) & 3)) sim_fail("a draw: sampler 0's magnifying and minifying filters differ\n");
  /* the render target: CB_COLOR0 */
  cbinfo = sctx(CB_COLOR0_BASE + 16);
  d.base = (uint64_t)sctx(CB_COLOR0_BASE) << 8; d.pitch = (sctx(CB_COLOR0_BASE + 4) + 1) * 8; d.mode = (cbinfo >> 8) & 0xF;
  /* (the size: the pitch and the slice; CB_COLOR0_DIM is a RAT's only:
     Mesa's targets have it 0; gpud's, if not 0, within them) */
  d.w = d.pitch; d.h = (sctx(CB_COLOR0_BASE + 8) + 1) * 64 / d.pitch;
  d.thin = (sctx(CB_COLOR0_BASE + 20) & CB_ATTRIB_NON_DISP_TILING_ORDER) != 0;
  checks++;
  if (sctx(CB_COLOR0_BASE + 20) & ~CB_ATTRIB_NON_DISP_TILING_ORDER)
    sim_fail("a draw: CB_COLOR0_ATTRIB %08x (2D tiles' fields on a linear or 1D-tiled target)\n", sctx(CB_COLOR0_BASE + 20));
  if (sctx(CB_COLOR0_BASE + 24) && ((sctx(CB_COLOR0_BASE + 24) & 0xFFFF) >= d.pitch || (sctx(CB_COLOR0_BASE + 24) >> 16) >= d.h))
    sim_fail("a draw: CB_COLOR0_DIM %08x past the pitch %u and the slice's rows %u\n", sctx(CB_COLOR0_BASE + 24), d.pitch, d.h);
  if (cbinfo & 1u << 26) sim_fail("a draw: CB_COLOR0_INFO %08x: a RAT\n", cbinfo);
  {                                                             /* (CMASK, FMASK: 0, or the base and its slice, as Mesa's) */
    uint32_t cm = sctx(CB_COLOR0_BASE + 28), fm = sctx(CB_COLOR0_BASE + 36), fs = sctx(CB_COLOR0_BASE + 40);
    if ((cm && cm != sctx(CB_COLOR0_BASE)) || (fm && fm != sctx(CB_COLOR0_BASE)) || (fs && fs != sctx(CB_COLOR0_BASE + 8)) ||
        (cbinfo & (1u << 17 | 1u << 18)))
      sim_fail("a draw: CMASK %08x, FMASK %08x, FMASK_SLICE %08x, INFO %08x: no fast clear nor compression, the masks' bases the target's\n",
               cm, fm, fs, cbinfo);
  }
  if (((cbinfo >> 2) & 0x3F) != COLOR_8_8_8_8 || (cbinfo & 3) || ((cbinfo >> 12) & 7) || ((cbinfo >> 15) & 3) || ((cbinfo >> 24) & 3) != CB_SF_EXPORT_NORM)
    sim_fail("a draw: CB_COLOR0_INFO %08x (8_8_8_8, unorm, the standard swap, no endian swap, exported normalized)\n", cbinfo);
  if (((sctx(CB_COLOR0_BASE + 8) + 1) * 64) % d.pitch) sim_fail("a draw: CB_COLOR0_SLICE %u for the pitch %u\n", sctx(CB_COLOR0_BASE + 8), d.pitch);
  if (d.pitch < d.w) sim_fail("a draw: the target's pitch %u under its width %u\n", d.pitch, d.w);
  if (!mode_ok("the render target", &d)) return;
  /* what writes at all: the default state */
  if ((sctx(0x28238) & 0xF) != 0xF || (sctx(0x2823C) & 0xF) != 0xF || ((sctx(CB_COLOR_CONTROL) >> 4) & 7) != 1 ||
      (sctx(0x28C3C) & 1) == 0 || sctx(0x28810) != 0x00010000u || sctx(0x28818) != 0x100u) {
    if (verbose) printf("  r3d-sim: a draw without the default state (CB_TARGET_MASK %x, CB_COLOR_CONTROL %x): nothing written\n",
                        sctx(0x28238), sctx(CB_COLOR_CONTROL));
    return;
  }
  /* the scissors: screen, window, generic */
  sc[0] = 0; sc[1] = 0; sc[2] = 16384; sc[3] = 16384;
  for (i = 0; i < 3; i++) {
    unsigned int reg = i == 0 ? PA_SC_SCREEN_SCISSOR_TL : i == 1 ? PA_SC_WINDOW_SCISSOR_TL : PA_SC_GENERIC_SCISSOR_TL;
    uint32_t tl = sctx(reg), br = sctx(reg + 4);
    if ((int)(tl & 0x7FFF) > sc[0]) sc[0] = (int)(tl & 0x7FFF);
    if ((int)((tl >> 16) & 0x7FFF) > sc[1]) sc[1] = (int)((tl >> 16) & 0x7FFF);
    if ((int)(br & 0x7FFF) < sc[2]) sc[2] = (int)(br & 0x7FFF);
    if ((int)((br >> 16) & 0x7FFF) < sc[3]) sc[3] = (int)((br >> 16) & 0x7FFF);
  }
  blend = sctx(CB_BLEND0_CONTROL);
  x0 = (int)v[0][0]; y0 = (int)v[0][1]; x1 = (int)v[2][0]; y1 = (int)v[2][1];
  {
    int px, py;
    float ca = f32(sctx(CB_BLEND_ALPHA));
    for (py = y0 > sc[1] ? y0 : sc[1]; py < y1 && py < sc[3]; py++)
      for (px = x0 > sc[0] ? x0 : sc[0]; px < x1 && px < sc[2]; px++) {
        float s = v[0][2] + ((float)px + 0.5f - v[0][0]) * (v[2][2] - v[0][2]) / (v[2][0] - v[0][0]);
        float tt = v[0][3] + ((float)py + 0.5f - v[0][1]) * (v[2][3] - v[0][3]) / (v[2][1] - v[0][1]);
        unsigned int c = 0, k;
        unsigned char * q;
        if (px >= (int)d.w || py >= (int)d.h) continue;
        if (!smooth) c = fetch(&t, (int)floorf(s), (int)floorf(tt));
        else {
          float fs = s - 0.5f, ft = tt - 0.5f, as = fs - floorf(fs), at_ = ft - floorf(ft);
          int sx = (int)floorf(fs), sy = (int)floorf(ft);
          unsigned int q00 = fetch(&t, sx, sy), q10 = fetch(&t, sx + 1, sy), q01 = fetch(&t, sx, sy + 1), q11 = fetch(&t, sx + 1, sy + 1);
          for (k = 0; k < 32; k += 8) {
            float a0 = (float)(q00 >> k & 255) * (1 - as) + (float)(q10 >> k & 255) * as;
            float a1 = (float)(q01 >> k & 255) * (1 - as) + (float)(q11 >> k & 255) * as;
            c |= (unsigned int)(a0 * (1 - at_) + a1 * at_ + 0.5f) << k;
          }
        }
        if (!(q = at(px_at(&d, (unsigned)px, (unsigned)py, 0), 4))) return;
        if (blend & BLEND_ENABLE) {
          unsigned int o, out_ = 0;
          float sa = (float)(c >> 24) / 255.0f;
          memcpy(&o, q, 4);
          for (k = 0; k < 32; k += 8) {
            float sv = (float)(c >> k & 255) / 255.0f, dv = (float)(o >> k & 255) / 255.0f;
            float rr = sv * factor(blend & 0x1F, sa, ca) + dv * factor((blend >> 8) & 0x1F, sa, ca);
            out_ |= (unsigned int)(rr <= 0 ? 0 : rr >= 1 ? 255 : rr * 255.0f + 0.5f) << k;
          }
          c = out_;
        }
        memcpy(q, &c, 4);
      }
  }
}

/* ---- the CP ---- */

static void set_ctx(unsigned int reg, uint32_t v)
{
  if (reg < CONTEXT_REG_START || reg >= CONTEXT_REG_START + 0x1000) { sim_fail("a context register %x\n", reg); return; }
  regs[reg / 4] = v;
  if (preamble) clear_ctx[(reg - CONTEXT_REG_START) / 4] = v;
}

static void run_ring(void)
{
  uint64_t base = (uint64_t)regs[CP_RB_BASE / 4] << 8;
  unsigned int rp = regs[CP_RB_RPTR / 4] % CP_DW, wp = regs[CP_RB_WPTR / 4] % CP_DW;
  uint32_t * ring_ = rp == wp ? NULL : (uint32_t *)at(base, CP_DW * 4);
  if (!ring_ || (regs[CP_ME_CNTL / 4] & (CP_ME_HALT | CP_PFP_HALT))) return;
#define R(i) ring_[(rp + (i)) % CP_DW]
  while (rp != wp) {
    uint32_t h = R(0), op, n, i;
    unsigned int avail = (wp + CP_DW - rp) % CP_DW;
    checks++;
    if (h == PACKET2) { rp = (rp + 1) % CP_DW; continue; }
    if (h >> 30 != 3) { sim_fail("a packet %08x at %u (not type 3 nor 2)\n", h, rp); break; }
    op = (h >> 8) & 0xFF; n = ((h >> 16) & 0x3FFF) + 1;
    if (n + 1 > avail) { sim_fail("a packet %08x at %u: %u dwords past the hand-over (%u there)\n", h, rp, n, avail - 1); break; }
    switch (op) {
    case PACKET3_NOP: case PACKET3_ME_INITIALIZE: case PACKET3_CONTEXT_CONTROL: case PACKET3_MODE_CONTROL:
    case PACKET3_SURFACE_SYNC: case PACKET3_EVENT_WRITE: case PACKET3_INDEX_TYPE: case PACKET3_NUM_INSTANCES:
    case PACKET3_WAIT_REG_MEM: case PACKET3_SET_CTL_CONST:
      break;
    case PACKET3_PREAMBLE_CNTL:
      preamble = R(1) == PREAMBLE_BEGIN_CLEAR_STATE;
      break;
    case PACKET3_CLEAR_STATE:
      for (i = 0; i < 0x1000 / 4; i++) regs[CONTEXT_REG_START / 4 + i] = clear_zero ? 0 : clear_ctx[i];
      break;
    case PACKET3_SET_CONFIG_REG:
      for (i = 1; i < n; i++) {
        unsigned int reg = CONFIG_REG_START + (R(1) + i - 1) * 4;
        if (reg >= 0xB000) sim_fail("a config register %x\n", reg); else regs[reg / 4] = R(1 + i);
      }
      break;
    case PACKET3_SET_CONTEXT_REG:
      for (i = 1; i < n; i++) set_ctx(CONTEXT_REG_START + (R(1) + i - 1) * 4, R(1 + i));
      break;
    case PACKET3_SET_RESOURCE:
      if (R(1) % 8 || R(1) / 8 >= 512 || (n - 1) % 8) { sim_fail("a resource at %u, %u words\n", R(1), n - 1); break; }
      for (i = 1; i < n; i++) res[R(1) + i - 1] = R(1 + i);
      break;
    case PACKET3_SET_SAMPLER:
      if (R(1) % 3 || R(1) / 3 >= 64 || n != 4) { sim_fail("a sampler at %u, %u words\n", R(1), n - 1); break; }
      for (i = 1; i < n; i++) samp[R(1) + i - 1] = R(1 + i);
      break;
    case PACKET3_DRAW_INDEX_AUTO:
      sim_draw(R(1), R(2));
      break;
    case PACKET3_EVENT_WRITE_EOP: {
      uint64_t a = R(2) | (uint64_t)(R(3) & 0xFF) << 32;
      unsigned char * q = at(a, 4);
      uint32_t val = R(4);
      if ((R(3) >> 29 & 7) != 1) sim_fail("EVENT_WRITE_EOP: data select %u\n", R(3) >> 29 & 7);
      if (q) memcpy(q, &val, 4);
      break;
    }
    case PACKET3_CP_DMA: {
      uint64_t s = R(1) | (uint64_t)(R(2) & 0xFF) << 32, d = R(3) | (uint64_t)(R(4) & 0xFF) << 32;
      unsigned int c = R(5) & 0x1FFFFF;
      unsigned char * ps = at(s, c), * pd = at(d, c);
      if (ps && pd) memmove(pd, ps, c);
      break;
    }
    default:
      sim_fail("an unknown packet %02x at %u\n", op, rp);
    }
    rp = (rp + n + 1) % CP_DW;
  }
#undef R
  regs[CP_RB_RPTR / 4] = rp;
}

/* ---- the scenarios ---- */

static void fresh(const char * sw, int zero, int f)
{
  memset(regs, 0, sizeof regs); memset(clear_ctx, 0, sizeof clear_ctx); memset(res, 0, sizeof res); memset(samp, 0, sizeof samp);
  vram_used = sys_used = 0; loglen = 0; logbuf[0] = 0; preamble = 0;
  switches = sw; clear_zero = zero; fault = f;
}

static int said(const char * text) { return strstr(logbuf, text) != NULL; }

static void expect(const char * what, int ok)
{
  checks++;
  if (!ok) { sim_fail("%s\n", what); if (!verbose) printf("%s", logbuf); }
}

static void lines(const char * prefix)
{
  char * p = logbuf;
  while (p && *p) {
    char * e = strchr(p, '\n');
    if (strstr(p, prefix) == p || (strstr(p, prefix) && strstr(p, prefix) < (e ? e : p + strlen(p)))) printf("  %.*s\n", (int)(e ? e - p : (long)strlen(p)), p);
    p = e ? e + 1 : NULL;
  }
}

int main(int argc, char ** argv)
{
  char st[800];
  verbose = argc > 1 && !strcmp(argv[1], "-v");
  vram = malloc(VRAM_SIZE); sysm = malloc(SYS_SIZE);
  if (!vram || !sysm) return 2;

  /* 1. as the reference says: H right at once (B, I, J right too: "not
     the bit"), every rung, the status */
  fresh("", 0, 0);
  expect("the CP up", rcp_up() == 0);
  expect("the 3D engine up (the reference: variant H right)", r3d_up(0) == 0 && v3d_on->name == 'H');
  rcp_status(st, sizeof st);
  expect("the status: the 3D engine up with variant H", strstr(st, "the 3D engine: up") && strstr(st, "variant H"));
  expect("rungs 5-7 right", said("rung 5 [H]: right") && said("rung 6: from and into system memory (the GART), exact") &&
         said("rung 7: scaled twice (exact) and blended"));
  expect("the reference's verdict: B right too", said("rung 5's ladder: H right: B right too: not the bit") &&
         said("I (Mesa's CB words) right; J (H linear general) right") && !said("rung 5 [A]"));
  rcp_down();
  rcp_status(st, sizeof st);
  expect("the status after the CP's end: off (round 29c's \"up\" after again)", !strcmp(st, "the CP: off"));

  /* 2. CLEAR_STATE clears to zeros: A writes nothing (its switch), H (with
     Linux's blit state) right */
  fresh("gpu3dvariant=A", 1, 0);
  expect("the CP up (2)", rcp_up() == 0);
  expect("A not up where CLEAR_STATE clears", r3d_up(0) < 0 && said("4096 never written"));
  rcp_down();
  fresh("", 1, 0);
  expect("the CP up (2b)", rcp_up() == 0);
  expect("the 3D engine up with H where CLEAR_STATE clears", r3d_up(0) == 0 && v3d_on->name == 'H');
  rcp_down();

  /* 3. round 29c's picture from the texture's linear modes: H wrong, the
     ladder down to G, then I and J */
  fresh("", 0, 1);
  expect("the CP up (3)", rcp_up() == 0);
  expect("the 3D engine not up when no linear variant copies right", r3d_up(0) < 0);
  expect("3072 of 4096 wrong, the first 04a94e1c at 0,0 (round 29c's)", said("rung 5 [A]: 3072 of 4096 pixels wrong") &&
         said("the first at 0,0: 04a94e1c, not 00a55a00"));
  expect("the map's first row", said("row  0: aa..bbbb aa..bbbb aa..bbbb aa..bbbb") || said("row  0: bb..aaaa bb..aaaa bb..aaaa bb..aaaa"));
  expect("the verdict: the texture's linear mode", said("H wrong; I wrong; J wrong; A wrong, again wrong; B wrong, C right") &&
         said("the texture's (TA's) linear mode is wrong") && said("rung 5 [C]: right"));
  printf("r3d-sim: the texture's linear modes shuffled, gpud's lines:\n");
  lines("rung 5");
  rcp_down();

  /* 4. the same from the render target's */
  fresh("", 0, 2);
  expect("the CP up (4)", rcp_up() == 0);
  expect("the 3D engine not up (4)", r3d_up(0) < 0);
  expect("the verdict: the target's linear mode", said("the target's (CB's) linear mode is wrong"));
  rcp_down();

  /* 5. /etc/drivers/gpu3dvariant */
  fresh("gpu3dvariant=B", 0, 0);
  expect("the CP up (5)", rcp_up() == 0);
  expect("variant B by its switch, no ladder", r3d_up(0) == 0 && v3d_on->name == 'B' && !said("rung 5 [A]") &&
         !said("rung 5 [H]") && said("as /etc/drivers/gpu3dvariant says"));
  rcp_down();
  fresh("gpu3dvariant=Q", 0, 0);
  expect("the CP up (6)", rcp_up() == 0);
  expect("no variant Q", r3d_up(0) < 0 && said("is no variant"));
  rcp_down();

  /* 6. round 30's CB (the 305U): A's picture as the round's, to the pixel */
  fresh("gpu3dvariant=A", 0, 3);
  expect("the CP up (7)", rcp_up() == 0);
  expect("A wrong under round 30's CB", r3d_up(0) < 0);
  expect("round 30's picture: 3072 wrong, 2048 never written, 1024 the texel 4 on",
         said("rung 5 [A]: 3072 of 4096 pixels wrong (2048 never written, 1024 another texel's, 0 a texel's bytes swapped, 0 no "
              "texel's), the first at 0,0: 04a94e1c, not 00a55a00; the texels taken, by offset (source - pixel): a (+4,+0) x1024"));
  expect("round 30's map and tiles", said("rung 5 [A]: row  0: aa0000.. aa0000.. aa0000.. aa0000..") &&
         said("rung 5 [A]: row 15: aa0000.. aa0000.. aa0000.. aa0000..") &&
         said("the 8x8 tiles' right pixels, tile row 7: 16 16 16 16 16 16 16 16"));
  expect("round 30's first pixels", said("row 0's first pixels (and the texel each is): 04a94e1c(4,0) 05aa4323(5,0) 00000000(-) "
         "00000000(-) 00000000(-) 00000000(-) 06b7442a(6,0) 07b07931(7,0)") &&
         said("row 1's first pixels (and the texel each is): 0fa45f0f(4,1) 0ea75230(5,1) 00000000(-) 00000000(-) 00000000(-) "
              "00000000(-) 0dba5539(6,1) 0cbd6822(7,1)"));
  rcp_down();

  /* 7. round 30's CB, the ladder: H right, B wrong (the bit is the cause),
     I and J right; the engine up with H, rungs 6-7 right */
  fresh("", 0, 3);
  expect("the CP up (8)", rcp_up() == 0);
  expect("the 3D engine up with H under round 30's CB", r3d_up(0) == 0 && v3d_on->name == 'H');
  expect("the verdict: the bit", said("rung 5's ladder: H right: B wrong: the CB's linear target needs CB_COLOR0_ATTRIB's "
         "NON_DISP_TILING_ORDER (Mesa's); I (Mesa's CB words) right; J (H linear general) right") &&
         said("rung 6: from and into system memory (the GART), exact") && said("rung 7: scaled twice"));
  printf("r3d-sim: round 30's CB, gpud's lines:\n");
  lines("rung 5");
  rcp_down();
  fresh("gpu3dvariant=I", 0, 3);
  expect("the CP up (9)", rcp_up() == 0);
  expect("variant I (Mesa's CB words: DIM 0) right under round 30's CB", r3d_up(0) == 0 && v3d_on->name == 'I');
  rcp_down();

  /* 8. round 30's CB whatever the bit: H, I, J wrong, the ladder down as
     round 30's own verdict, the engine not up */
  fresh("", 0, 4);
  expect("the CP up (10)", rcp_up() == 0);
  expect("the 3D engine not up (10)", r3d_up(0) < 0);
  expect("round 30's verdict again", said("rung 5's ladder: H wrong; I wrong; J wrong; A wrong, again wrong; B wrong, C right: "
         "the linear modes; D wrong; G wrong; E right (displayable); F wrong: the target's (CB's) linear mode is wrong") &&
         said("rung 5 [E, displayable tiles]: right") && said("rung 5 [H]: 3072 of 4096 pixels wrong"));
  rcp_down();

  if (bad) return 1;
  printf("r3d-sim: ok, %d checks, %lld draws\n", checks, draws);
  return 0;
}
