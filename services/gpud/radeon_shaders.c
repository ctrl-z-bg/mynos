/*
 * radeon_shaders.c: the 3D engine's shaders and its default state for an
 * Evergreen-class Radeon (Palm), gpud's (mynos-rawl.1).
 *
 * The default state, the copy's vertex shader and pixel shader are
 * Linux's, from its removed blit code (drivers/gpu/drm/radeon,
 * evergreen_blit_shaders.c in Linux 3.9; the default state is still in
 * evergreen_blit_shaders.h): "statically generated state tables ... hand
 * generated to support blitting functionality", MIT licence:
 *
 *   Copyright 2010 Advanced Micro Devices, Inc.
 *
 *   Permission is hereby granted, free of charge, to any person obtaining a
 *   copy of this software and associated documentation files (the
 *   "Software"), to deal in the Software without restriction, including
 *   without limitation the rights to use, copy, modify, merge, publish,
 *   distribute, sublicense, and/or sell copies of the Software, and to
 *   permit persons to whom the Software is furnished to do so, subject to
 *   the following conditions: The above copyright notice and this
 *   permission notice shall be included in all copies or substantial
 *   portions of the Software. THE SOFTWARE IS PROVIDED "AS IS", WITHOUT
 *   WARRANTY OF ANY KIND, EXPRESS OR IMPLIED.
 *
 * The converter's shaders (YUV 4:2:0 to RGB, scaled, keyed) are gpud's,
 * assembled here word by word in the R800 ISA's encoding (Mesa's eg_sq.h
 * and r600_isa.c give the fields and the opcodes): a vertex shader with
 * a four-component texture coordinate, and a pixel shader per layout
 * (NV12, three planes), colours (BT.601, BT.709; studio or full range;
 * the matrix in literals) and keying.
 */
#include <string.h>
#include "radeon_int.h"
#include "radeon_regs.h"

/* ---- Linux's: the default state (evergreen_blit_shaders.h's
   evergreen_default_state), the copy's shaders (Linux 3.9's evergreen_vs,
   evergreen_ps: a vertex of x, y, s, t floats; the texture sampled at s,
   t unnormalized, into the colour) ---- */

const unsigned int rsh_default_state[] = {
  0xc0016900, 0x0000023b, 0x00000000,                         /* SQ_LDS_ALLOC_PS */
  0xc0066900, 0x00000240, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0xc0046900, 0x00000247, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0xc0026900, 0x00000010, 0x00000000, 0x00000000,             /* DB_Z_INFO, DB_STENCIL_INFO */
  0xc0016900, 0x00000200, 0x00000000,                         /* DB_DEPTH_CONTROL */
  0xc0066900, 0x00000000, 0x00000060, 0x00000000, 0x00000000, 0x0000002a, 0x00000000, 0x00000000,
  0xc0026900, 0x0000000a, 0x00000000, 0x00000000,
  0xc0016900, 0x000002dc, 0x0000aa00,                         /* DB_ALPHA_TO_MASK */
  0xc0016900, 0x00000080, 0x00000000,                         /* PA_SC_WINDOW_OFFSET */
  0xc00d6900, 0x00000083, 0x0000ffff, 0x00000000, 0x20002000, 0x00000000, 0x20002000, 0x00000000,
  0x20002000, 0x00000000, 0x20002000, 0xaaaaaaaa, 0x00000000, 0x0000000f, 0x0000000f,
  0xc0226900, 0x00000094, 0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000,
  0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000,
  0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000,
  0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000, 0x80000000, 0x20002000,
  0x80000000, 0x20002000, 0x00000000, 0x3f800000,
  0xc0016900, 0x000000d4, 0x00000000,                         /* SX_MISC */
  0xc0026900, 0x00000292, 0x00000000, 0x00000000,             /* PA_SC_MODE_CNTL_0, _1 */
  0xc0106900, 0x00000300, 0x00000000, 0x00000000, 0x00000005, 0x3f800000, 0x3f800000, 0x3f800000,
  0x3f800000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0x00000000, 0xffffffff,
  0xc00d6900, 0x00000202, 0x00cc0010, 0x00000210, 0x00010000, 0x00000004, 0x00000100, 0x00000000,
  0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0xc0066900, 0x000002de, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0xc0016900, 0x00000229, 0x00000000,                         /* SQ_PGM_START_FS */
  0xc0016900, 0x0000022a, 0x00000000,                         /* SQ_PGM_RESOURCES_FS */
  0xc0096900, 0x00000100, 0x00ffffff, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0x00000000, 0x00000000, 0x00000000,
  0xc0026900, 0x000002a8, 0x00000000, 0x00000000,             /* VGT_INSTANCE_STEP_RATE_0 */
  0xc0026900, 0x000002ad, 0x00000000, 0x00000000,             /* VGT_REUSE_OFF */
  0xc0116900, 0x00000280, 0x00000000, 0x00000000, 0x00000008, 0x00000000, 0x00000000, 0x00000000,
  0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0x00000000, 0x00000000, 0x00000000,
  0xc0016900, 0x000002a1, 0x00000000,                         /* VGT_PRIMITIVEID_EN */
  0xc0016900, 0x000002a5, 0x00000000,                         /* VGT_MULTI_PRIM_IB_RESET_EN */
  0xc0016900, 0x000002d5, 0x00000000,                         /* VGT_SHADER_STAGES_EN */
  0xc0026900, 0x000002e5, 0x00000000, 0x00000000,             /* VGT_STRMOUT_CONFIG */
  0xc0016900, 0x000001e0, 0x00000000,                         /* CB_BLEND0_CONTROL */
  0xc0016900, 0x000001b1, 0x00000000,                         /* SPI_VS_OUT_CONFIG */
  0xc0016900, 0x00000187, 0x00000000,                         /* SPI_VS_OUT_ID_0 */
  0xc0016900, 0x00000191, 0x00000100,                         /* SPI_PS_INPUT_CNTL_0 */
  0xc00b6900, 0x000001b3, 0x20000001, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00100000,
  0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000,
  0xc0026900, 0x00000316, 0x0000000e, 0x00000010,             /* VGT_VERTEX_REUSE_BLOCK_CNTL */
};
const int rsh_default_size = (int)(sizeof rsh_default_state / sizeof rsh_default_state[0]);

static const unsigned int linux_vs[] = {
  0x00000004, 0x80800400, 0x0000a03c, 0x95000688, 0x00004000, 0x15200688, 0x00000000, 0x00000000,
  0x3c000000, 0x67961001, 0x00080000, 0x00000000, 0x1c000000, 0x67961000, 0x00000008, 0x00000000,
};

static const unsigned int linux_ps[] = {
  0x00000003, 0xa00c0000, 0x00000008, 0x80400000, 0x00000000, 0x95200688, 0x00380400, 0x00146b10,
  0x00380000, 0x20146b10, 0x00380400, 0x40146b00, 0x80380000, 0x60146b00, 0x00000000, 0x00000000,
  0x00000010, 0x000d1000, 0xb0800000, 0x00000000,
};

int rsh_vs(unsigned int * dst, int max)
{
  int n = (int)(sizeof linux_vs / 4);
  if (n > max) return -1;
  memcpy(dst, linux_vs, sizeof linux_vs);
  return n;
}

int rsh_ps_copy(unsigned int * dst, int max)
{
  int n = (int)(sizeof linux_ps / 4);
  if (n > max) return -1;
  memcpy(dst, linux_ps, sizeof linux_ps);
  return n;
}

/* ---- the assembler (the converter's) ---- */

struct asmb { unsigned int * w; int n, max; };

static void emit(struct asmb * a, unsigned int v) { if (a->n < a->max) a->w[a->n] = v; a->n++; }

/* CF words */
static void cf(struct asmb * a, unsigned int addr, unsigned int inst, unsigned int count, int barrier, int eop)
{
  emit(a, addr & 0xFFFFFF);
  emit(a, (count & 0x3F) << 10 | (eop ? 1u << 21 : 0) | (inst & 0xFF) << 22 | (barrier ? 1u << 31 : 0));
}
static void cf_alu(struct asmb * a, unsigned int addr, unsigned int count)
{
  emit(a, addr & 0x3FFFFF);
  emit(a, (count & 0x7F) << 18 | (unsigned)CF_INST_ALU << 26 | 1u << 31);
}
static void cf_export(struct asmb * a, unsigned int type, unsigned int base, unsigned int gpr, int done, int eop)
{
  emit(a, (base & 0x1FFF) | (type & 3) << 13 | (gpr & 0x7F) << 15);
  emit(a, 0u | 1u << 3 | 2u << 6 | 3u << 9 | (eop ? 1u << 21 : 0) |
          (unsigned)(done ? CF_INST_EXPORT_DONE : CF_INST_EXPORT) << 22 | 1u << 31);
}

/* an ALU source: a GPR or a constant (sel), its channel, negated */
struct src { unsigned int sel, chan, neg, abs; };
#define G(r, c) ((struct src){ (r), (c), 0, 0 })
#define GN(r, c) ((struct src){ (r), (c), 1, 0 })
#define GA(r, c) ((struct src){ (r), (c), 0, 1 })
#define LIT(c) ((struct src){ ALU_SRC_LITERAL, (c), 0, 0 })
#define LITN(c) ((struct src){ ALU_SRC_LITERAL, (c), 1, 0 })
#define ONE ((struct src){ ALU_SRC_1, 0, 0, 0 })

static unsigned int word0(struct src s0, struct src s1, int last)
{
  return (s0.sel & 0x1FF) | (s0.chan & 3) << 10 | (s0.neg & 1) << 12 |
         (s1.sel & 0x1FF) << 13 | (s1.chan & 3) << 23 | (s1.neg & 1) << 25 | (last ? 1u << 31 : 0);
}

/* op2: dst.chan = op(s0, s1) (chan the slot's), written or not */
static void op2(struct asmb * a, unsigned int op, unsigned int dst, unsigned int chan, int write,
                struct src s0, struct src s1, int bank, int clamp, int last)
{
  emit(a, word0(s0, s1, last));
  emit(a, (s0.abs & 1) | (s1.abs & 1) << 1 | (write ? 1u << 4 : 0) | (op & 0x7FF) << 7 | ((unsigned)bank & 7) << 18 |
          (dst & 0x7F) << 21 | (chan & 3) << 29 | (clamp ? 1u << 31 : 0));
}

/* op3: dst.chan = op(s0, s1, s2) */
static void op3(struct asmb * a, unsigned int op, unsigned int dst, unsigned int chan,
                struct src s0, struct src s1, struct src s2, int clamp, int last)
{
  emit(a, word0(s0, s1, last));
  emit(a, (s2.sel & 0x1FF) | (s2.chan & 3) << 10 | (s2.neg & 1) << 12 | (op & 0x1F) << 13 |
          (dst & 0x7F) << 21 | (chan & 3) << 29 | (clamp ? 1u << 31 : 0));
}

static unsigned int fbits(float f) { unsigned int u; memcpy(&u, &f, 4); return u; }

/* a group's literals: 2 or 4 dwords */
static void lits(struct asmb * a, int n, const float * v)
{
  int i, k = n <= 2 ? 2 : 4;
  for (i = 0; i < k; i++) emit(a, i < n ? fbits(v[i]) : 0);
}

/* a texture fetch: dst's channels from the texel's (sel 7: not written),
   at src.xy or src.zw, normalized or not */
static void tex(struct asmb * a, unsigned int res, unsigned int sampler, unsigned int dst, unsigned int src,
                int zw, int normalized, unsigned int dx, unsigned int dy, unsigned int dz, unsigned int dw)
{
  unsigned int n = normalized ? 1 : 0;
  emit(a, TEX_INST_SAMPLE | (res & 0xFF) << 8 | (src & 0x7F) << 16);
  emit(a, (dst & 0x7F) | (dx & 7) << 9 | (dy & 7) << 12 | (dz & 7) << 15 | (dw & 7) << 18 |
          n << 28 | n << 29 | n << 30 | n << 31);
  emit(a, (sampler & 0x1F) << 15 | (zw ? 2u : 0u) << 20 | (zw ? 3u : 1u) << 23 | 4u << 26 | 5u << 29);
  emit(a, 0);
}

/* the colours' matrix: Y, Cb, Cr (0-1, the texels') to R, G, B */
struct mat { float ky, y0, kvr, kug, kvg, kub; };

static struct mat matrix(int colours)
{
  int full = colours >= 3, m = colours % 3;            /* (BT.2020 as BT.709: close enough here) */
  struct mat k;
  if (m == 0) {                                        /* BT.601 */
    k.kvr = 1.402f; k.kug = -0.344136f; k.kvg = -0.714136f; k.kub = 1.772f;
  } else {                                             /* BT.709 */
    k.kvr = 1.5748f; k.kug = -0.187324f; k.kvg = -0.468124f; k.kub = 1.8556f;
  }
  if (full) { k.ky = 1.0f; k.y0 = 0.0f; }
  else {                                               /* (studio range: Y 16-235, C 16-240) */
    float c = 255.0f / 224.0f;
    k.ky = 255.0f / 219.0f; k.y0 = 16.0f / 255.0f;
    k.kvr *= c; k.kug *= c; k.kvg *= c; k.kub *= c;
  }
  return k;
}

/* the converter's pixel shader:
     GPR0      the barycentrics (the interpolator's)
     GPR1      xy: the picture's coordinates (normalized), zw: the under picture's (texels)
     GPR2      x Y, y Cb, z Cr
     GPR3      the under picture's texel (keyed)
     GPR4      the colour: x B, y G, z R, w A (the memory's byte order: B, G, R, A)
     GPR5      the key's test (keyed)
   textures: 0 Y, 1 Cb (NV12: CbCr), 2 Cr, 3 the under picture; sampler
   0 the job's filter, 1 the nearest texel */
int rsh_ps_yuv(unsigned int * dst, int max, int nv12, int colours, int keyed, unsigned int key)
{
  struct asmb a = { dst, 0, max };
  struct mat k = matrix(colours);
  float c0 = 128.0f / 255.0f;
  float oR = -k.ky * k.y0 - k.kvr * c0, oG = -k.ky * k.y0 - (k.kug + k.kvg) * c0, oB = -k.ky * k.y0 - k.kub * c0;
  unsigned int ninterp = 8, nfetch = keyed ? (nv12 ? 3 : 4) : (nv12 ? 2 : 3);
  unsigned int alu_b = 13 + (keyed ? 15 : 0);
  unsigned int at_a = 4, at_t = 12, at_b = at_t + 2 * nfetch;
  int i;
  /* CF */
  cf_alu(&a, at_a, ninterp - 1);
  cf(&a, at_t, CF_INST_TC, nfetch - 1, 1, 0);
  cf_alu(&a, at_b, alu_b - 1);
  cf_export(&a, EXPORT_PIXEL, 0, 4, 1, 1);
  /* the interpolation: param 0's xy, then zw, into GPR1 (as Linux's
     copy shader, its bank swizzle 5; the barycentrics alternate j, i) */
  for (i = 0; i < 4; i++)
    op2(&a, OP2_INTERP_XY, 1, (unsigned)i, i < 2, G(0, (i & 1) ? 0 : 1), G(ALU_SRC_PARAM(0), 0), 5, 0, i == 3);
  for (i = 0; i < 4; i++)
    op2(&a, OP2_INTERP_ZW, 1, (unsigned)i, i >= 2, G(0, (i & 1) ? 0 : 1), G(ALU_SRC_PARAM(0), 0), 5, 0, i == 3);
  /* the fetches */
  tex(&a, 0, 0, 2, 1, 0, 1, SEL_X, SEL_MASK, SEL_MASK, SEL_MASK);           /* Y -> GPR2.x */
  if (nv12)
    tex(&a, 1, 0, 2, 1, 0, 1, SEL_MASK, SEL_X, SEL_Y, SEL_MASK);            /* CbCr -> GPR2.yz */
  else {
    tex(&a, 1, 0, 2, 1, 0, 1, SEL_MASK, SEL_X, SEL_MASK, SEL_MASK);         /* Cb -> GPR2.y */
    tex(&a, 2, 0, 2, 1, 0, 1, SEL_MASK, SEL_MASK, SEL_X, SEL_MASK);         /* Cr -> GPR2.z */
  }
  if (keyed) tex(&a, 3, 1, 3, 1, 1, 0, SEL_X, SEL_Y, SEL_Z, SEL_W);         /* under -> GPR3 */
  /* the matrix: B = ky Y + kub Cb + oB, G = ky Y + kug Cb + kvg Cr + oG,
     R = ky Y + kvr Cr + oR */
  {
    float l1[4] = { k.ky, oR, oG, oB }, l2[4] = { k.kub, k.kug, k.kvr, 0 }, l3[1] = { k.kvg };
    op3(&a, OP3_MULADD, 4, 0, G(2, 0), LIT(0), LIT(3), 0, 0);
    op3(&a, OP3_MULADD, 4, 1, G(2, 0), LIT(0), LIT(2), 0, 0);
    op3(&a, OP3_MULADD, 4, 2, G(2, 0), LIT(0), LIT(1), 0, 1);
    lits(&a, 4, l1);
    op3(&a, OP3_MULADD, 4, 0, G(2, 1), LIT(0), G(4, 0), 1, 0);
    op3(&a, OP3_MULADD, 4, 1, G(2, 1), LIT(1), G(4, 1), 0, 0);
    op3(&a, OP3_MULADD, 4, 2, G(2, 2), LIT(2), G(4, 2), 1, 0);
    op2(&a, OP2_MOV, 4, 3, 1, ONE, ONE, 0, 0, 1);
    lits(&a, 3, l2);
    op3(&a, OP3_MULADD, 4, 1, G(2, 2), LIT(0), G(4, 1), 1, 1);
    lits(&a, 1, l3);
  }
  if (keyed) {
    /* the under picture's texel where it is not the key (0xAARRGGBB: its
       bytes B, G, R, A as the channels x, y, z, w), the picture's where
       it is: every channel within half a step of the key's */
    float kv[4] = { (float)(key & 0xFF) / 255.0f, (float)((key >> 8) & 0xFF) / 255.0f,
                    (float)((key >> 16) & 0xFF) / 255.0f, (float)((key >> 24) & 0xFF) / 255.0f };
    float thr[1] = { 0.5f / 255.0f };
    op2(&a, OP2_ADD, 5, 0, 1, G(3, 0), LITN(0), 0, 0, 0);
    op2(&a, OP2_ADD, 5, 1, 1, G(3, 1), LITN(1), 0, 0, 0);
    op2(&a, OP2_ADD, 5, 2, 1, G(3, 2), LITN(2), 0, 0, 0);
    op2(&a, OP2_ADD, 5, 3, 1, G(3, 3), LITN(3), 0, 0, 1);
    lits(&a, 4, kv);
    op2(&a, OP2_MAX, 5, 0, 1, GA(5, 0), GA(5, 1), 0, 0, 0);
    op2(&a, OP2_MAX, 5, 1, 1, GA(5, 2), GA(5, 3), 0, 0, 1);
    op2(&a, OP2_MAX, 5, 0, 1, G(5, 0), G(5, 1), 0, 0, 1);
    op2(&a, OP2_ADD, 5, 0, 1, LIT(0), GN(5, 0), 0, 0, 1);
    lits(&a, 1, thr);
    for (i = 0; i < 4; i++) op3(&a, OP3_CNDGE, 4, (unsigned)i, G(5, 0), G(4, (unsigned)i), G(3, (unsigned)i), 0, i == 3);
  }
  if (a.n != (int)(2 * at_b + 2 * alu_b)) return -1;     /* (the clause's length as counted above) */
  return a.n > max ? -1 : a.n;
}

/* the converter's vertex shader: a vertex of x, y, then s, t, u, v (24
   bytes): the position into GPR1 (z 0, w 1), the four coordinates into
   GPR0, exported as the position and parameter 0 (Linux's copy shader,
   its second fetch four floats wide) */
int rsh_vs6(unsigned int * dst, int max)
{
  struct asmb a = { dst, 0, max };
  cf(&a, 4, CF_INST_VC, 1, 1, 0);
  cf_export(&a, EXPORT_POS, 60, 1, 1, 0);
  cf_export(&a, EXPORT_PARAM, 0, 0, 1, 1);
  emit(&a, 0); emit(&a, 0);
  /* fetch 1: x, y (32_32_FLOAT, scaled, signed) -> GPR1 (x, y, 0, 1) */
  emit(&a, 0u | 0u << 8 | 0u << 16 | 0x1Fu << 26);
  emit(&a, 1u | 0u << 9 | 1u << 12 | 4u << 15 | 5u << 18 | (unsigned)FMT_32_32_FLOAT << 22 | 2u << 28 | 1u << 30);
  emit(&a, 0u | 1u << 19);
  emit(&a, 0);
  /* fetch 2: s, t, u, v (32_32_32_32_FLOAT) at 8 -> GPR0 */
  emit(&a, 0u | 0u << 8 | 0u << 16 | 0x1Fu << 26);
  emit(&a, 0u | 0u << 9 | 1u << 12 | 2u << 15 | 3u << 18 | (unsigned)FMT_32_32_32_32_FLOAT << 22 | 2u << 28 | 1u << 30);
  emit(&a, 8u | 1u << 19);
  emit(&a, 0);
  return a.n > max ? -1 : a.n;
}
