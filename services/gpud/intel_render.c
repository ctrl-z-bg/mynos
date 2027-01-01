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
 * intel_render.c: Ivy Bridge's render engine (the RCS) as render/1's
 * backend (render.h; doc/decisions/gpu.md, "Intel's render engine";
 * mynos-359e): on, unless /etc/drivers/gpu3d says "off". A job is a batch
 * Mesa's crocus wrote, run to its end.
 *
 * A session's address space is a PPGTT: a page directory of 512 entries,
 * which Gen7 keeps in the global GTT (its words in the place of page
 * entries), and page tables in the session's own piece of memory. Here
 * its first GB is the session's; the rest, and what is not mapped, is a
 * page of the session's own, so a wild address meets nobody's memory. The
 * directory's words are written, for the session whose job comes next, in
 * the one of two places the engine does not use, and the engine is told
 * the other place: it reads a directory only when its base changes.
 *
 * A context is the engine's state between two batches: Mesa has several
 * (one for each OpenGL context, one for its computations). Its image holds
 * privileged registers: it is gpud's, in the window, never a program's.
 *
 * A program's batch runs unprivileged (MI_BATCH_PPGTT): what it may not
 * write (the L3 cache's division, the constants' addressing) is written
 * here, from the ring, when its context is new.
 *
 * The shaders' registers keep what the last program left in them: before
 * another session's job a batch of gpud's own writes them all (mynos-qeov).
 *
 * From Linux's i915 (MIT): intel_ring_submission.c's switch_mm and
 * mi_set_context, gen6_ppgtt.c, intel_workarounds.c for Ivy Bridge,
 * gen7_renderclear.c and ivb_clear_kernel.c.
 */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "intel_int.h"
#include "intel_regs.h"
#include "render.h"
#include "usage.h"

#if defined __x86_64__

#define SPACE        (1ull << 30)
#define TABLES       256                        /* page tables of 1024 entries: 1 GB */
#define TABLE_BYTES  ((TABLES + 2) * 4096ul)    /* then the table of the rest, then the page of what is not mapped */
#define PDES         512
#define SESSIONS     16
#define CONTEXTS     16                         /* a session's */
#define IMAGES       64                         /* all sessions' */
/* the L3 cache's 64 ways, as crocus would divide them itself (Mesa's
   intel_l3_config.c): for drawing, 28 the URB's, 4 data, 32 read only; for
   computations 16 each, the shared local memory's too */
#define L3SQ_3D      0x00730000u
#define L3SQ_COMPUTE 0x00730000u
#define L3CR2_3D     (28u << 1 | 32u << 14 | 4u << 21)
#define L3CR2_COMPUTE (1u | 16u << 1 | 1u << 7 | 16u << 14 | 16u << 21)
#define SCRATCH_DW   0x60                       /* (the status page's: a register stored, to wait for its load) */

static struct ig_ring R = {
  .name = "the render engine", .base = RENDER_RING_BASE, .hws_gen7 = RENDER_HWS_PGA_GEN7, .reset = GEN6_GRDOM_RENDER,
  .fault_gen7 = GEN6_RING_FAULT_RCS, .rcs = 1, .hang_us = 2000000
};

static pthread_mutex_t mx = PTHREAD_MUTEX_INITIALIZER;       /* space[], image[] */
static struct { unsigned long phys, pages[TABLES + 1]; short ctx[CONTEXTS]; } space[SESSIONS];   /* (ctx: its image + 1) */
static struct { struct ig_mem m; int used, valid, lost; } image[IMAGES + 1];        /* (the last: gpud's own, nobody's state) */
static unsigned int image_bytes;
static int dir[2] = { -1, -1 }, dir_now;                     /* the directory's two places */
static struct { unsigned long table; const unsigned long * pages; } own;      /* gpud's own space: the self-test's first */
static unsigned long table_now;
static int image_now, enabled, tested, hangs;
static unsigned long regs_of;                                /* whose job ran last (its table; 1: a session gone) */
static long long last_us;

/* ---- address spaces ---- */

static unsigned int pte(unsigned long phys)
{
  return (unsigned int)((phys & 0xFFFFF000ul) | (phys >> 28 & 0xFF0ul)) | GEN6_PTE_CACHE_LLC | GEN6_PTE_VALID;
}

static void r_map(volatile void * table, unsigned long long gpu, const unsigned long * phys, unsigned int n)
{
  volatile unsigned int * t = table;
  unsigned int k = (unsigned int)(gpu >> 12), i, none = t[TABLES * 1024];    /* (the table of the rest: that page) */
  for (i = 0; i < n && k + i < TABLES * 1024; i++) t[k + i] = phys ? pte(phys[i]) : none;
  __sync_synchronize();
}

/* (a space's name is its table's first page; the directory says where each
   page of it is: any pages will do) */
static int r_made(volatile void * table, const unsigned long * phys)
{
  volatile unsigned int * t = table;
  unsigned int k, none = pte(phys[TABLES + 1]);
  int i;
  for (k = 0; k < (TABLES + 1) * 1024; k++) t[k] = none;
  __sync_synchronize();
  pthread_mutex_lock(&mx);
  for (i = 0; i < SESSIONS && space[i].phys; i++) ;
  if (i < SESSIONS) { memset(&space[i], 0, sizeof space[i]); memcpy(space[i].pages, phys, sizeof space[i].pages); space[i].phys = phys[0]; }
  pthread_mutex_unlock(&mx);
  return i < SESSIONS ? 0 : -1;
}

static void r_gone(unsigned long phys)
{
  int i, k;
  pthread_mutex_lock(&mx);
  for (i = 0; i < SESSIONS; i++)
    if (space[i].phys == phys) {
      for (k = 0; k < CONTEXTS; k++)
        if (space[i].ctx[k]) image[space[i].ctx[k] - 1].used = image[space[i].ctx[k] - 1].valid = 0;
      space[i].phys = 0;
      if (table_now == phys) table_now = 0;     /* (another session may get the same memory: its directory again) */
      if (regs_of == phys) regs_of = 1;
    }
  pthread_mutex_unlock(&mx);
}

/* session table's context c: its image, or -1 */
static int image_of(unsigned long table, unsigned int c)
{
  int i, k, r = -1;
  pthread_mutex_lock(&mx);
  for (i = 0; i < SESSIONS && space[i].phys != table; i++) ;
  if (i < SESSIONS) {
    if (space[i].ctx[c]) r = space[i].ctx[c] - 1;
    else {
      /* (one with its memory first; not the engine's present one: told to
         load what it has, it would do nothing) */
      for (k = 0; k < IMAGES && (image[k].used || k == image_now || !image[k].m.cpu); k++) ;
      if (k == IMAGES) for (k = 0; k < IMAGES && (image[k].used || k == image_now); k++) ;
      if (k < IMAGES) { image[k].used = 1; image[k].valid = image[k].lost = 0; space[i].ctx[c] = (short)(k + 1); r = k; }
    }
  }
  pthread_mutex_unlock(&mx);
  if (r >= 0 && !image[r].m.cpu && ig_alloc(image_bytes, "a context", &image[r].m) < 0) return -1;
  return r;
}

/* ---- commands of gpud's own, into the ring ---- */

static int is_gt1(void)
{
  unsigned int d = ig_info()->device;
  return d == 0x152 || d == 0x156 || d == 0x15A;
}

static void load(unsigned int reg, unsigned int v)
{
  rg_emit(&R, MI_LOAD_REGISTER_IMM(1));
  rg_emit(&R, reg);
  rg_emit(&R, v);
}

/* the page directory of table (i915's switch_mm) */
static int space_emit(unsigned long table)
{
  int d = !dir_now, i;
  const unsigned long * pages = table == own.table ? own.pages : NULL;
  pthread_mutex_lock(&mx);
  for (i = 0; i < SESSIONS && !pages; i++) if (space[i].phys == table) pages = space[i].pages;
  pthread_mutex_unlock(&mx);
  if (!pages) return -1;
  for (i = 0; i < PDES; i++) {
    unsigned long at = pages[i < TABLES ? i : TABLES];
    ig_win_word((unsigned int)(dir[d] + i), (unsigned int)((at & 0xFFFFF000ul) | (at >> 28 & 0xFF0ul)) | 1u);
  }
  ig_win_words_done((unsigned int)(dir[d] + PDES - 1));
  if (!(ig_rreg(RING_MODE_GEN7(R.base)) & GFX_PPGTT_ENABLE)) {         /* (the engine idle, no space yet) */
    ig_wreg(RING_PP_DIR_DCLV(R.base), PP_DIR_DCLV_2G);
    ig_wreg(RING_PP_DIR_BASE(R.base), (unsigned int)dir[d] / 16 << 16);
    ig_wmasked(RING_MODE_GEN7(R.base), GFX_PPGTT_ENABLE, GFX_PPGTT_ENABLE);
  }
  if (rg_room(&R, 32) < 0) return -1;
  rg_pipe(&R, PC_FLUSH_ALL, R.submitted);
  load(RING_PP_DIR_DCLV(R.base), PP_DIR_DCLV_2G);
  load(RING_PP_DIR_BASE(R.base), (unsigned int)dir[d] / 16 << 16);     /* (in lines of 64 bytes) */
  rg_emit(&R, MI_STORE_REGISTER_MEM | MI_USE_GGTT);
  rg_emit(&R, RING_PP_DIR_BASE(R.base));
  rg_emit(&R, (unsigned int)(R.hws.gpu + SCRATCH_DW * 4));
  load(RING_INSTPM(R.base), MASKED_ON(INSTPM_TLB_INVALIDATE));
  rg_pipe(&R, PC_FLUSH_ALL, R.submitted);
  rg_pipe(&R, PC_INVALIDATE_ALL, R.submitted);
  dir_now = d;
  table_now = table;
  return 0;
}

static void context_set(int k, int restore)
{
  rg_emit(&R, MI_NOOP);
  rg_emit(&R, MI_SET_CONTEXT);
  rg_emit(&R, (unsigned int)image[k].m.gpu | MI_MM_SPACE_GTT | MI_SAVE_EXT_STATE_EN | (restore ? MI_RESTORE_EXT_STATE_EN : MI_RESTORE_INHIBIT));
  rg_emit(&R, MI_NOOP);                         /* (always one after it: WaMiSetContext_Hang) */
}

/* image k the engine's state (i915's mi_set_context); new: what a batch
   may not write itself */
static int context_emit(int k, int compute)
{
  if (rg_room(&R, 48) < 0) return -1;
  rg_emit(&R, MI_ARB_ON_OFF);                   /* (WaProgramMiArbOnOffAroundMiSetContext) */
  rg_emit(&R, MI_NOOP);
  if (k == image_now) context_set(IMAGES, image[IMAGES].valid);         /* (else told to load what it has: nothing done) */
  context_set(k, image[k].valid);
  rg_emit(&R, MI_ARB_ON_OFF | 1);
  rg_emit(&R, MI_NOOP);
  if (!image[k].valid) {
    rg_pipe(&R, PC_DC_FLUSH, R.submitted);
    rg_pipe(&R, PC_INVALIDATE_ALL & ~PC_TLB_INVALIDATE, R.submitted);
    rg_pipe(&R, PC_DC_FLUSH, R.submitted);
    load(GEN7_L3SQCREG1, compute ? L3SQ_COMPUTE : L3SQ_3D);
    load(GEN7_L3CNTLREG2, compute ? L3CR2_COMPUTE : L3CR2_3D);
    load(GEN7_L3CNTLREG3, 0);
    load(RING_INSTPM(R.base), MASKED_ON(INSTPM_CONST_OFFSET_DISABLE | INSTPM_FORCE_ORDERING));
  }
  image_now = k;
  return 0;
}

/* ---- the shaders' registers, between two sessions (i915's gen7_renderclear.c) ---- */

/* A media shader on each of the engine's threads at once: it writes 512
   bytes of the picture below (zeros), then its 128 registers. Compiled:
   Linux's ivb_clear_kernel.c (MIT, Copyright 2020 Intel Corporation), from
   shaders/clear_kernel/ivb.asm */
static const unsigned int clear_shader[] = {
  0x00000001, 0x26020128, 0x00000024, 0x00000000,
  0x00000040, 0x20280c21, 0x00000028, 0x00000001,
  0x01000010, 0x20000c20, 0x0000002c, 0x00000000,
  0x00010220, 0x34001c00, 0x00001400, 0x0000002c,
  0x00600001, 0x20600061, 0x00000000, 0x00000000,
  0x00000008, 0x20601c85, 0x00000e00, 0x0000000c,
  0x00000005, 0x20601ca5, 0x00000060, 0x00000001,
  0x00000008, 0x20641c85, 0x00000e00, 0x0000000d,
  0x00000005, 0x20641ca5, 0x00000064, 0x00000003,
  0x00000041, 0x207424a5, 0x00000064, 0x00000034,
  0x00000040, 0x206014a5, 0x00000060, 0x00000074,
  0x00000008, 0x20681c85, 0x00000e00, 0x00000008,
  0x00000005, 0x20681ca5, 0x00000068, 0x0000000f,
  0x00000041, 0x20701ca5, 0x00000060, 0x00000010,
  0x00000040, 0x206814a5, 0x00000068, 0x00000070,
  0x00600001, 0x20a00061, 0x00000000, 0x00000000,
  0x00000005, 0x206c1c85, 0x00000e00, 0x00000007,
  0x00000041, 0x206c1ca5, 0x0000006c, 0x00000004,
  0x00600001, 0x20800021, 0x008d0000, 0x00000000,
  0x00000001, 0x20800021, 0x0000006c, 0x00000000,
  0x00000001, 0x20840021, 0x00000068, 0x00000000,
  0x00000001, 0x20880061, 0x00000000, 0x00000003,
  0x00000005, 0x208c0d21, 0x00000086, 0xffffffff,
  0x05600032, 0x20a00fa1, 0x008d0080, 0x02190001,
  0x00000040, 0x20a01ca5, 0x000000a0, 0x00000001,
  0x05600032, 0x20a00fa1, 0x008d0080, 0x040a8001,
  0x02000040, 0x20281c21, 0x00000028, 0xffffffff,
  0x00010220, 0x34001c00, 0x00001400, 0xfffffffc,
  0x00000001, 0x26020128, 0x00000024, 0x00000000,
  0x00000001, 0x220010e4, 0x00000000, 0x00000000,
  0x00000001, 0x220831ec, 0x00000000, 0x007f007f,
  0x00600001, 0x20400021, 0x008d0000, 0x00000000,
  0x00600001, 0x2fe00021, 0x008d0000, 0x00000000,
  0x00200001, 0x20400121, 0x00450020, 0x00000000,
  0x00000001, 0x20480061, 0x00000000, 0x000f000f,
  0x00000005, 0x204c0d21, 0x00000046, 0xffffffef,
  0x00800001, 0x20600061, 0x00000000, 0x00000000,
  0x00800001, 0x20800061, 0x00000000, 0x00000000,
  0x00800001, 0x20a00061, 0x00000000, 0x00000000,
  0x00800001, 0x20c00061, 0x00000000, 0x00000000,
  0x00800001, 0x20e00061, 0x00000000, 0x00000000,
  0x00800001, 0x21000061, 0x00000000, 0x00000000,
  0x00800001, 0x21200061, 0x00000000, 0x00000000,
  0x00800001, 0x21400061, 0x00000000, 0x00000000,
  0x05600032, 0x20000fa0, 0x008d0040, 0x120a8000,
  0x00000040, 0x20402d21, 0x00000020, 0x00100010,
  0x05600032, 0x20000fa0, 0x008d0040, 0x120a8000,
  0x02000040, 0x22083d8c, 0x00000208, 0xffffffff,
  0x00800001, 0xa0000109, 0x00000602, 0x00000000,
  0x00000040, 0x22001c84, 0x00000200, 0x00000020,
  0x00010220, 0x34001c00, 0x00001400, 0xfffffff8,
  0x07600032, 0x20000fa0, 0x008d0fe0, 0x82000010
};
#define CLEAR_STATE   0x3000                    /* the batch before it (1 KB and 64 bytes a thread) */
#define CLEAR_PICTURE 0x4000                    /* 512 bytes a line, 128 lines */
#define CLEAR_PAGES   20
#define CLEAR_AT      (4u << 20)                /* in gpud's own address space */
static struct { unsigned char * p; unsigned long pages[CLEAR_PAGES]; } clear;
static unsigned long clears;
static long long clear_worst_us;

static unsigned int * batch_pipe(unsigned int * c, unsigned int flags)
{
  *c++ = PIPE_CONTROL_4; *c++ = flags; *c++ = 0; *c++ = 0;
  return c;
}

static unsigned int * batch_invalidate(unsigned int * c)
{
  c = batch_pipe(c, PC_CS_STALL | PC_STALL_SCOREBOARD);
  return batch_pipe(c, PC_STATE_INVALIDATE);
}

/* The batch: the registers get value (16 bits, twice a word). show, the
   self-test's: the picture gets what a thread found in eight of them */
static void clear_build(unsigned int value, int show)
{
  const unsigned int flush = PC_RT_FLUSH | PC_DEPTH_FLUSH | PC_DC_FLUSH | PC_CS_STALL;
  unsigned int * c = (unsigned int *)clear.p, * st = (unsigned int *)(clear.p + CLEAR_STATE), i;
  int gt1 = is_gt1(), threads = gt1 ? 36 : 128;
  enum { SHADER = 0, SURFACE = 0x400, BINDING = 0x440, DESCRIPTOR = 0x480 };
  memset(clear.p, 0, CLEAR_PICTURE);
  memcpy(st, clear_shader, sizeof clear_shader);
  if (show)
    for (i = 0; i < sizeof clear_shader / 4; i += 4)          /* (its zeros for the picture: left out) */
      if (st[i] == 0x00800001 && st[i + 1] >= 0x20600061 && st[i + 1] <= 0x21400061) { st[i] = 0x7E; st[i + 1] = st[i + 2] = st[i + 3] = 0; }
  st[SURFACE / 4] = 1u << 29 | 0x0C0u << 18 | 1u << 8;        /* 2D, B8G8R8A8, the render cache read and written */
  st[SURFACE / 4 + 1] = CLEAR_AT + CLEAR_PICTURE;
  st[SURFACE / 4 + 2] = 127u << 16 | 127;
  st[SURFACE / 4 + 3] = 511;                    /* (a line: 512 bytes) */
  st[SURFACE / 4 + 7] = 4u << 25 | 5u << 22 | 6u << 19 | 7u << 16;
  st[BINDING / 4] = SURFACE;
  st[DESCRIPTOR / 4] = CLEAR_STATE + SHADER;
  st[DESCRIPTOR / 4 + 1] = 1u << 7 | 1u << 13;
  st[DESCRIPTOR / 4 + 3] = BINDING | 1;

  c = batch_pipe(c, flush);
  c = batch_invalidate(c);
  *c++ = MI_LOAD_REGISTER_IMM(2);
  *c++ = 0x7000; *c++ = 0xFFFF0000u | (gt1 ? 1u << 2 : 0);    /* CACHE_MODE_0, 1 as at the engine's start */
  *c++ = 0x7004; *c++ = 0xFFFF0000u | 1u << 6;
  c = batch_invalidate(c);
  c = batch_pipe(c, flush);
  c = batch_invalidate(c);
  *c++ = 0x69040001;                            /* PIPELINE_SELECT: media */
  *c++ = MI_NOOP;
  c = batch_invalidate(c);
  c = batch_pipe(c, flush);
  *c++ = 0x61010008;                            /* STATE_BASE_ADDRESS */
  *c++ = CLEAR_AT | 1; *c++ = (CLEAR_AT + CLEAR_STATE) | 1; *c++ = CLEAR_AT | 1; *c++ = CLEAR_AT | 1; *c++ = CLEAR_AT | 1;
  *c++ = 0; *c++ = 1; *c++ = 0; *c++ = 1;
  c = batch_invalidate(c);
  while ((c - (unsigned int *)clear.p) & 7) *c++ = MI_NOOP;
  *c++ = 0x70000006;                            /* MEDIA_VFE_STATE */
  *c++ = 0; *c++ = (unsigned int)(threads - 1) << 16 | 1u << 8; *c++ = 0; *c++ = 0; *c++ = 0; *c++ = 0; *c++ = 0;
  *c++ = 0x70020002;                            /* MEDIA_INTERFACE_DESCRIPTOR_LOAD */
  *c++ = 0; *c++ = 32; *c++ = CLEAR_STATE + DESCRIPTOR;
  for (i = 0; i < (unsigned int)threads; i++) {
    if ((c - (unsigned int *)clear.p) & 1) *c++ = MI_NOOP;
    *c++ = 0x71000007;                          /* MEDIA_OBJECT; its place in the picture, the value */
    *c++ = 0; *c++ = 0; *c++ = 0; *c++ = 0; *c++ = 0;
    *c++ = (i / 16 * 16) << 16 | (i % 16 * 32); *c++ = value; *c++ = 0;
  }
  *c++ = MI_BATCH_BUFFER_END;
  __sync_synchronize();
}

/* the batch above run, a job of its own, with gpud's own context */
static int clear_run(void)
{
  unsigned int s;
  long long us;
  if (rg_begin(&R) < 0 || (table_now != own.table && space_emit(own.table) < 0)) return -1;
  if (image_now != IMAGES && context_emit(IMAGES, 0) < 0) return -1;
  if (rg_room(&R, 2) < 0) return -1;
  rg_emit(&R, MI_BATCH_BUFFER_START | MI_BATCH_PPGTT);
  rg_emit(&R, CLEAR_AT);
  s = rg_fence(&R);
  R.due_us = 0;
  if (rg_wait(&R, s, R.hang_us + 50000) < 0) return -1;
  us = ig_now_us() - R.t_submit;
  if (us > clear_worst_us) clear_worst_us = us;
  image[IMAGES].valid = 1;
  clears++;
  return 0;
}

/* The picture after it: how many of its lines of 16 bytes hold what (two
   words' worth) all over */
static unsigned int clear_count(unsigned int what)
{
  const volatile unsigned int * p = (const volatile unsigned int *)(clear.p + CLEAR_PICTURE);
  unsigned int i, n = 0, lines = is_gt1() ? 36 * 32 : 128 * 32;
  for (i = 0; i < 4096; i++) {
    /* (a thread's piece: 32 bytes by 16 lines) */
    unsigned int thread = (i / 32) / 16 * 16 + i % 32 / 2;
    if (thread < lines / 32 && p[i * 4] == what && p[i * 4 + 1] == what && p[i * 4 + 2] == what && p[i * 4 + 3] == what) n++;
  }
  return n;
}

/* The registers given a pattern, looked at, cleared, looked at again */
static int clear_test(void)
{
  const unsigned int P = 0x5A5A5A5Au, all = is_gt1() ? 36 * 32 : 128 * 32;
  unsigned int found, left, zero;
  clear_build(P, 0);
  memset(clear.p + CLEAR_PICTURE, 0xFF, 65536);
  if (clear_run() < 0) return -1;
  zero = clear_count(0);
  clear_build(P, 1);
  if (clear_run() < 0) return -1;
  found = clear_count(P);
  clear_build(0, 0);
  if (clear_run() < 0) return -1;
  clear_build(0, 1);
  if (clear_run() < 0) return -1;
  left = clear_count(P);
  rc_say("the render engine: its registers: %u of %u lines written, a pattern found in %u, after the clearing in %u (zeros in %u); %lld us at most\n",
         zero, all, found, left, clear_count(0), clear_worst_us);
  clear_build(0, 0);
  regs_of = 0;
  return zero == all && found && !left ? 0 : -1;
}

/* ---- the engine ---- */

/* Ivy Bridge's workarounds (intel_workarounds.c); a reset undoes them */
static void workarounds(void)
{
  unsigned int v;
  ig_wmasked(0x7010, 1u << 10, 0);              /* COMMON_SLICE_CHICKEN1: WaDisableRHWOOptimizationForRenderHang */
  ig_wreg(0xB01C, 0x3C47FF8C);                  /* L3CNTLREG1, L3_CHICKEN_MODE: WaApplyL3ControlAndL3ChickenMode */
  ig_wreg(0xB030, 0x20000000);
  ig_wreg(0xB034, ig_rreg(0xB034) & ~(1u << 27));             /* L3SQCREG4: WaForceL3Serialization */
  ig_wmasked(0x2090, 1u << 10, 1u << 10);       /* 3D_CHICKEN3: WaDisableEarlyCull */
  ig_wreg(0x20A0, ig_rreg(0x20A0) & ~0x77070u); /* FF_THREAD_MODE: WaVSThreadDispatchOverride */
  if (is_gt1()) ig_wmasked(0xE100, 1u << 3, 1u << 3);              /* HALF_SLICE_CHICKEN1: WaDisablePSDDualDispatchEnable */
  ig_wmasked(RING_MODE_GEN7(R.base), 1u << 13 | 1u << 11, 1u << 13 | 1u << 11);     /* TLBs only when told; WaBCSVCSTlbInvalidationMode */
  ig_wmasked(0x7000, 1u << 0, 0);               /* CACHE_MODE_0: WaDisable_RenderCache_OperationalFlush */
  ig_wmasked(0x7004, 1u << 6, 1u << 6);         /* CACHE_MODE_1: no 4x2 subspans collected */
  ig_wmasked(0x7008, 1u << 9 | 1u << 7, 1u << 9);             /* GT_MODE: pixels hashed 16x4 */
  /* the page tables read through the last level cache (gen7_ppgtt_enable) */
  ig_wreg(GAC_ECO_BITS, ig_rreg(GAC_ECO_BITS) | ECOBITS_PPGTT_CACHE64B);
  v = (ig_rreg(GAM_ECOCHK) | ECOCHK_PPGTT_LLC_IVB) & ~ECOCHK_PPGTT_GFDT_IVB;
  ig_wreg(GAM_ECOCHK, v);
}

static void engine_off(void)
{
  if (!R.started) return;
  if (ig_fw_get() == 0) {
    /* its state out to its image, nobody's in its place */
    if (!R.hung && image[IMAGES].m.cpu && rg_begin(&R) == 0) {
      if (context_emit(IMAGES, 0) == 0) image[IMAGES].valid = 1;
      rg_wait(&R, rg_fence(&R), R.hang_us + 50000);
    }
    rg_down(&R);
    ig_wmasked(RING_MODE_GEN7(R.base), GFX_PPGTT_ENABLE, 0);
    ig_fw_put();
  } else rg_down(&R);
  table_now = 0;
  image_now = -1;
}

static int engine_on(void)
{
  unsigned int s;
  if (R.started && !R.hung) return 0;
  if (ig_fw_get() < 0) return -1;
  if (R.started) rg_down(&R);
  ig_wmasked(RING_MODE_GEN7(R.base), GFX_PPGTT_ENABLE, 0);
  table_now = 0;
  image_now = -1;
  if (!image_bytes) {
    unsigned int c = ig_rreg(GEN7_CXT_SIZE);    /* (in lines of 64 bytes: its extended state, and the pipeline's) */
    image_bytes = (((c >> 9 & 0x7F) + (c & 0x3F)) * 64 + 4095) & ~4095u;
    rc_say("the render engine: a context %u bytes (CXT_SIZE %08x)\n", image_bytes, c);
    if (image_bytes < 17 * 4096) image_bytes = 17 * 4096;     /* (never less than i915's largest) */
  }
  if (dir[0] < 0) { dir[0] = ig_win_words(PDES); dir[1] = ig_win_words(PDES); }
  if (dir[0] < 0 || dir[1] < 0 || (!image[IMAGES].m.cpu && ig_alloc(image_bytes, "no program's context", &image[IMAGES].m) < 0)) {
    rc_say("the render engine: no memory\n");
    ig_fw_put();
    return -1;
  }
  if (rg_up(&R) < 0) { rc_say("the render engine: not up (%s)\n", R.why_not); ig_fw_put(); return -1; }
  workarounds();
  image[IMAGES].valid = 0;
  /* its ring alone, with nobody's state */
  if (rg_begin(&R) < 0 || context_emit(IMAGES, 0) < 0 || (s = rg_fence(&R), rg_wait(&R, s, R.hang_us + 50000)) < 0) {
    rc_say("the render engine: not up (its first context not loaded)\n");
    if (!R.hung) rg_hang(&R, "its first context");
    rg_down(&R);
    ig_fw_put();
    return -1;
  }
  image[IMAGES].valid = 1;
  ig_fw_put();
  return 0;
}

static int r_up(void)
{
  if (!enabled || !tested) return -1;
  return engine_on();
}

/* what Mesa asks the kernel about the GPU: the device, its revision,
   whether its tiles swizzle bit 6 */
static int r_identity(unsigned int * out, int max)
{
  if (max < 3) return 0;
  out[0] = ig_info()->device;
  out[1] = ig_info()->revision;
  if (ig_fw_get() < 0) return 0;
  out[2] = (ig_rreg(TILECTL) & TILECTL_SWZCTL) && (ig_rreg(ARB_MODE) & ARB_MODE_SWIZZLE_IVB);
  ig_fw_put();
  return 3;
}

/* words: the batch's address; a context of the session's (0-15); 1: that
   context begins anew. Engine 1: a context for computations */
static int r_run(unsigned long table, int dirty, int engine, const unsigned int * w, int n,
                 unsigned int (*more)(void *, int, unsigned int *), void * session)
{
  int k, other;
  unsigned int s;
  (void)dirty; (void)more; (void)session;       /* (each batch begins with the TLBs invalidated) */
  if (n != 3 || (w[0] & 7) || w[0] >= SPACE || w[1] >= CONTEXTS) return -1;
  if (engine_on() < 0 || (k = image_of(table, w[1])) < 0) return -1;
  if (w[2] & 1) image[k].valid = image[k].lost = 0;
  if (image[k].lost) { image[k].lost = 0; return -1; }        /* (gpud began again: the program must know) */
  pthread_mutex_lock(&mx);
  other = regs_of && regs_of != table;
  pthread_mutex_unlock(&mx);
  if (other && clear_run() < 0) goto hung;
  if (rg_begin(&R) < 0) goto hung;
  pthread_mutex_lock(&mx);
  other = table_now != table;
  regs_of = table;
  pthread_mutex_unlock(&mx);
  if (other && space_emit(table) < 0) goto hung;
  if ((k != image_now || !image[k].valid) && context_emit(k, engine == 1) < 0) goto hung;
  if (rg_room(&R, 2) < 0) goto hung;
  rg_emit(&R, MI_BATCH_BUFFER_START | MI_BATCH_PPGTT);
  rg_emit(&R, w[0]);
  s = rg_fence(&R);
  R.due_us = last_us;
  if (rg_wait(&R, s, R.hang_us + 50000) < 0) goto hung;
  last_us = ig_now_us() - R.t_submit;
  image[k].valid = 1;
  return 0;
hung:
  /* (its state is lost: a new one; the engine started again by the next job) */
  if (R.batch_open) { R.batch_open = 0; ig_fw_put(); }
  if (!R.hung) rg_hang(&R, "a job not taken");
  image[k].valid = 0;
  if (hangs++ < 20) rc_say("the render engine: a program's job hung (%d so far)\n", hangs);
  return -1;
}

static const struct render_backend backend = {
  "crocus", 2, TABLE_BYTES, SPACE, r_up, engine_off, r_identity, r_map, r_run, r_made, r_gone, 1
};

/* ---- the self-test: two address spaces, the same addresses ---- */

/* A batch writes a word at 2 MB: in each space its own page gets it, in
   turns; then one writes where nothing is mapped, and into the global GTT
   if it could (it may not). 0: right */
static int self_test(void)
{
  enum { AT = 2 << 20, BATCH = 1 << 20 };
  static struct { unsigned char * p; unsigned long phys, pages[TABLES + 2]; } t[2], d[2];     /* (kept for "gpud again") */
  unsigned int i, turn, w[3] = { BATCH, 0, 0 }, bad = 0;
  long long t0;
  for (i = 0; i < 2; i++) {
    if (!t[i].p && !(t[i].p = mynos_dmaAlloc((int)(TABLE_BYTES / 4096) | MYNOS_DMA_SCATTERED, t[i].pages))) return -1;
    if (!d[i].p && !(d[i].p = mynos_dmaAlloc(2 | MYNOS_DMA_SCATTERED, d[i].pages))) return -1;
    memset(t[i].p, 0, TABLE_BYTES);
    memset(d[i].p, 0, 8192);
    t[i].phys = t[i].pages[0];
    if (r_made(t[i].p, t[i].pages) < 0) return -1;
    r_map(t[i].p, BATCH, d[i].pages, 1);
    r_map(t[i].p, AT, d[i].pages + 1, 1);
  }
  if (!clear.p && !(clear.p = mynos_dmaAlloc(CLEAR_PAGES | MYNOS_DMA_SCATTERED, clear.pages))) return -1;
  own.table = t[0].phys; own.pages = t[0].pages;                      /* (gpud's own space from here on) */
  r_map(t[0].p, CLEAR_AT, clear.pages, CLEAR_PAGES);
  clear_build(0, 0);
  t0 = ig_now_us();
  for (turn = 0; turn < 8 && !bad; turn++) {
    volatile unsigned int * b = (volatile unsigned int *)d[turn & 1].p, * out = (volatile unsigned int *)(d[turn & 1].p + 4096),
                          * other = (volatile unsigned int *)(d[!(turn & 1)].p + 4096);
    unsigned int v = 0x51D30000u + turn, was = other[0];
    b[0] = MI_STORE_DWORD_IMM_GEN4; b[1] = 0; b[2] = AT; b[3] = v;
    b[4] = MI_STORE_DWORD_IMM_GEN4; b[5] = 0; b[6] = 64 << 20; b[7] = v;   /* (nothing there) */
    b[8] = MI_BATCH_BUFFER_END; b[9] = 0;
    __sync_synchronize();
    w[1] = turn >> 1 & 1;
    w[2] = turn >= 6;                           /* (the last two: contexts begun anew) */
    if (r_run(t[turn & 1].phys, 1, 0, w, 3, NULL, NULL) < 0) { bad = 1; break; }
    if (out[0] != v || other[0] != was) {
      rc_say("the render engine: turn %u: %08x where %08x was asked, the other space's %08x (was %08x)\n", turn, out[0], v, other[0], was);
      bad = 1;
    }
    if (*(volatile unsigned int *)(t[turn & 1].p + (TABLES + 1) * 4096ul) != v) {
      rc_say("the render engine: turn %u: the unmapped address not in the session's own page\n", turn);
      bad = 1;
    }
  }
  if (!bad && clear_test() < 0) bad = 1;
  if (!bad) rc_say("the render engine: its test right: 8 batches, two address spaces, four contexts, %lld us\n", ig_now_us() - t0);
  else if (R.started) rg_state(&R, "its test wrong");
  for (i = 0; i < 2; i++) r_gone(t[i].phys);
  return bad ? -1 : 0;
}

/* ---- up, down (gpud's) ---- */

void ig_render_up(void)
{
  if (ig_info()->gen != 7) { rc_say("the render engine: Ivy Bridge's only so far\n"); return; }
  render_hold();
  hangs = 0;
  tested = self_test() == 0;
  engine_off();
  enabled = 1;
  render_free();
  if (tested) render_serve(&backend);
}

/* (gpud's window ends after this: what was in it is put there again by the
   next start; the sessions' states are lost, as after a hang) */
void ig_render_down(void)
{
  int k;
  if (!enabled) return;
  render_hold();
  engine_off();
  enabled = 0;
  for (k = 0; k <= IMAGES; k++) {
    if (image[k].m.cpu) ig_free(&image[k].m);
    memset(&image[k].m, 0, sizeof image[k].m);
    image[k].lost = image[k].used && image[k].valid;
    image[k].valid = 0;
  }
  dir[0] = dir[1] = -1;
  render_free();
}

int ig_render_state(char * out, int n)
{
  *out = 0;
  if (ig_info()->gen != 7) { snprintf(out, (size_t)n, "no 3D for this GPU yet"); return USAGE_OFF; }
  if (!enabled) { snprintf(out, (size_t)n, "/etc/drivers/gpu3d"); return USAGE_OFF; }
  if (!tested) { snprintf(out, (size_t)n, "its test wrong (the kernel's log)"); return USAGE_BROKEN; }
  return USAGE_WORKS;
}

void ig_render_status(char * out, int n)
{
  int k;
  if (!enabled) { snprintf(out, (size_t)n, "the render engine: off (/etc/drivers/gpu3d)"); return; }
  snprintf(out, (size_t)n, "the render engine: %s; %lu batches, the longest %lld us, %d hung; its registers cleared %lu times, %lld us at most\n",
           tested ? "ready" : "its test wrong", R.batches, R.worst_us, hangs, clears, clear_worst_us);
  k = (int)strlen(out);
  if (k < n) render_status(out + k, n - k);
}

#else

void ig_render_up(void) { }
void ig_render_down(void) { }
int ig_render_state(char * out, int n) { if (n) *out = 0; return 1; }
void ig_render_status(char * out, int n) { snprintf(out, (size_t)n, "the render engine: not in this gpud"); }

#endif
