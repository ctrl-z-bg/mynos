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
 * radeon_cp.c: a Radeon Palm's command processor and 3D engine, gpud's
 * (mynos-rawl.1). Linux's radeon is the reference (MIT): evergreen.c's
 * evergreen_gpu_init (Palm's values), _cp_load_microcode, _cp_resume,
 * _cp_start, r600.c's r600_ring_test, r600_fence_ring_emit,
 * r600_copy_cpdma; Linux 3.9's evergreen_blit_kms.c and r600_blit_kms.c
 * (the 3D engine copying: its render target, textures, vertex buffer,
 * scissors, a RECTLIST drawn), with its shaders and default state
 * (radeon_shaders.c).
 *
 * The CP's microcode is linux-firmware's PALM_pfp.bin and PALM_me.bin
 * (/usr/local/firmware/radeon: AMD's, redistributable in binary form with
 * its notice, LICENSE.radeon beside them on the stick).
 *
 * As the DMA engine's, a ladder, each rung logged: the microcode loaded
 * (read back), the ring in video memory writing a scratch register (no
 * memory written at all), the ring in system memory (Linux's place), a
 * fence written to memory at the end of the pipe (EVENT_WRITE_EOP; else
 * a scratch register after the 3D engine is idle, Linux's old way); then
 * the 3D engine: a copy in video memory compared texel by texel, from and
 * into system memory, scaled, blended; the converter (YUV to RGB, both
 * layouts, BT.601 and 709, keyed) against the processor's own sums. A
 * job that does not end in 200 ms marks the engine hung: no more jobs,
 * displayd in software.
 *
 * Switches (/etc/drivers): gpucp the CP, gpu3d the 3D engine's copies,
 * blits and blends, gpuyuv its converter; gpucpvram keeps the ring in
 * video memory; gpunoeop the scratch register's fence.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "radeon_int.h"
#include "radeon_regs.h"

#define CP_DW      16384                        /* the ring: 64 KB */
#define VB_SLOTS   512                          /* vertex buffers, 128 bytes each */
#define PSC        16                           /* converters' shaders kept */

static struct rc_mem ring_v, ring_s, fence_s, sh, vb, tv, ts, stg[4];
static volatile unsigned int * ring;
static unsigned long long ring_gpu;
static int ring_vram, cp_on, td_on, yuv_on, hung, eop = 1;
static unsigned int wptr, seq;
static volatile unsigned int * fence;
static unsigned long long fence_gpu;
static pthread_mutex_t clk = PTHREAD_MUTEX_INITIALIZER;
static char result[700];
static unsigned long long vs_gpu, vs6_gpu, ps_gpu;
static struct { int used, nv12, colours, keyed; unsigned int key; unsigned long long gpu; } psc[PSC];
static int npsc;
static unsigned int vb_next, vb_seq[VB_SLOTS];

int rcp_live(void) { return cp_on && !hung; }
int r3d_live(void) { return td_on && !hung; }
int r3d_yuv_live(void) { return yuv_on && !hung; }

static void out(unsigned int v) { ring[wptr % CP_DW] = v; wptr++; }

static unsigned int room(void)
{
  unsigned int r = rc_rreg(CP_RB_RPTR) % CP_DW, w = wptr % CP_DW;
  return (r + CP_DW - w - 1) % CP_DW;
}

static void cp_regs(const char * when)
{
  rc_say("cp %s: CP_STAT %08x, CP_ME_CNTL %08x, CP_RB_CNTL %08x, BASE %08x, RPTR %08x, WPTR %08x, CP_BUSY_STAT %08x, "
         "STALLED %08x %08x, GRBM_STATUS %08x SE0 %08x, SCRATCH0 %08x 1 %08x, SRBM_STATUS %08x, VM_L2_STATUS %08x, "
         "the fence %08x (asked %08x)\n", when, rc_rreg(CP_STAT), rc_rreg(CP_ME_CNTL), rc_rreg(CP_RB_CNTL),
         rc_rreg(CP_RB_BASE), rc_rreg(CP_RB_RPTR), rc_rreg(CP_RB_WPTR), rc_rreg(CP_BUSY_STAT), rc_rreg(CP_STALLED_STAT1),
         rc_rreg(CP_STALLED_STAT2), rc_rreg(GRBM_STATUS), rc_rreg(GRBM_STATUS_SE0), rc_rreg(SCRATCH_REG0),
         rc_rreg(SCRATCH_REG0 + 4), rc_rreg(SRBM_STATUS), rc_rreg(VM_L2_STATUS), fence ? *fence : 0, seq);
}

static void mark_hung(const char * why)
{
  if (hung) return;
  hung = 1;
  rc_say("cp: hung (%s): no more jobs; displayd in software\n", why);
  cp_regs("hung");
  rc_wreg(CP_ME_CNTL, CP_ME_HALT | CP_PFP_HALT);
}

/* room for n dwords, 200 ms at most */
static int need(unsigned int n)
{
  long long end;
  if (hung) return -1;
  n += 16;                                            /* (the padding) */
  if (room() >= n) return 0;
  end = rc_now_us() + 200000;
  while (room() < n) {
    if (rc_now_us() > end) { mark_hung("the ring not read in 200 ms"); return -1; }
    rc_udelay(20);
  }
  return 0;
}

/* the new dwords handed to the CP, padded with NOPs to 16 dwords
   (radeon_ring_commit's fetch size, r600_ring_init's align_mask) */
static void commit(void)
{
  while (wptr & 15) out(PACKET2);
  __sync_synchronize();
  if (ring_vram) { (void)ring[0]; rc_hdp_flush(); }
  rc_wreg_hot(CP_RB_WPTR, wptr % CP_DW);
  (void)rc_rreg(CP_RB_WPTR);
}

static void cfg(unsigned int reg, unsigned int v)
{
  out(PACKET3(PACKET3_SET_CONFIG_REG, 1));
  out((reg - CONFIG_REG_START) >> 2);
  out(v);
}

static void ctx(unsigned int reg, int n, const unsigned int * v)
{
  int i;
  out(PACKET3(PACKET3_SET_CONTEXT_REG, n));
  out((reg - CONTEXT_REG_START) >> 2);
  for (i = 0; i < n; i++) out(v[i]);
}

static void surface_sync(unsigned int what, unsigned int size, unsigned long long base)
{
  out(PACKET3(PACKET3_SURFACE_SYNC, 3));
  out(what);
  out(size);
  out((unsigned int)(base >> 8));
  out(10);
}

/* ---- the fences ---- */

unsigned int rcp_fence(void)
{
  unsigned int s;
  if (!cp_on || hung) return seq;
  pthread_mutex_lock(&clk);
  if (need(32) < 0) { pthread_mutex_unlock(&clk); return seq; }
  s = ++seq;
  surface_sync(SYNC_TC_ACTION_ENA | SYNC_VC_ACTION_ENA | SYNC_SH_ACTION_ENA | SYNC_FULL_CACHE_ENA, 0xFFFFFFFFu, 0);
  if (eop) {
    out(PACKET3(PACKET3_EVENT_WRITE_EOP, 4));
    out(EVENT_TYPE(CACHE_FLUSH_AND_INV_EVENT_TS) | EVENT_INDEX(5));
    out((unsigned int)fence_gpu & 0xFFFFFFFCu);
    out(((unsigned int)(fence_gpu >> 32) & 0xFF) | EOP_DATA_SEL(1) | EOP_INT_SEL(0));
    out(s);
    out(0);
  } else {                                           /* (r600_fence_ring_emit without events) */
    out(PACKET3(PACKET3_EVENT_WRITE, 0));
    out(EVENT_TYPE(CACHE_FLUSH_AND_INV_EVENT) | EVENT_INDEX(0));
    cfg(WAIT_UNTIL, WAIT_3D_IDLE | WAIT_3D_IDLECLEAN);
    cfg(SCRATCH_REG0 + 4, s);
  }
  commit();
  pthread_mutex_unlock(&clk);
  return s;
}

static unsigned int fence_now(void)
{
  __sync_synchronize();
  return eop ? *fence : rc_rreg(SCRATCH_REG0 + 4);
}

int rcp_done(unsigned int s) { return !cp_on || hung || (int)(fence_now() - s) >= 0; }

/* the fence reached within us: 0, or -1 */
static int wait_fence(unsigned int s, unsigned int us)
{
  long long end = rc_now_us() + us;
  int spins = 0;
  while ((int)(fence_now() - s) < 0) {
    if (rc_now_us() > end) return -1;
    if (++spins < 64) rc_udelay(2); else mynos_sleep(1000);
  }
  return 0;
}

/* the same, and the engine marked hung past 100 ms */
int rcp_wait(unsigned int s, unsigned int us)
{
  if (!cp_on || hung) return hung ? -1 : 0;
  if (wait_fence(s, us) == 0) return 0;
  if (us >= 100000) mark_hung("a fence not reached");
  return -1;
}

/* ---- the CP's setup ---- */

static unsigned int be32(const unsigned char * p) { return (unsigned int)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]; }

/* evergreen_gpu_init's, Palm's values (one shader engine, 2 pipes, 2
   SIMDs, one render backend, 256 GPRs, 192 threads...); left out: the
   display's DMIF_ADDR_CONFIG (displayd's), UVD's address registers (its
   module's), the interrupts', the PCI read size */
static void gpu_init(void)
{
  const unsigned int gb_addr_config = 0x02010001u;   /* (CEDAR_GB_ADDR_CONFIG_GOLDEN) */
  unsigned int i, j, tmp, rb_disabled;
  for (i = 0, j = 0; i < 32; i++, j += 0x18) {        /* (the host data path's surfaces) */
    rc_wreg(0x2c14 + j, 0); rc_wreg(0x2c18 + j, 0); rc_wreg(0x2c1c + j, 0);
    rc_wreg(0x2c20 + j, 0); rc_wreg(0x2c24 + j, 0);
  }
  rc_wreg(GRBM_CNTL, 0xFF);                           /* (GRBM_READ_TIMEOUT(0xff)) */
  rc_wreg(GRBM_GFX_INDEX, 1u << 30 | 0u << 16);       /* (INSTANCE_BROADCAST_WRITES | SE_INDEX(0)) */
  rc_wreg(RLC_GFX_INDEX, 1u << 30 | 0u << 16);
  rb_disabled = (rc_rreg(CC_RB_BACKEND_DISABLE) & 0x00FF0000u) >> 16;
  rc_say("3D: CC_RB_BACKEND_DISABLE %08x, CC_GC_SHADER_PIPE_CONFIG %08x, MC_SHARED_CHMAP %08x\n",
         rc_rreg(CC_RB_BACKEND_DISABLE), rc_rreg(CC_GC_SHADER_PIPE_CONFIG), rc_rreg(MC_SHARED_CHMAP));
  if ((rb_disabled & 1) == 1) rb_disabled &= ~1u;    /* (its one backend off: on, as Linux fixes it up) */
  rc_wreg(GRBM_GFX_INDEX, 1u << 30 | 1u << 31);
  rc_wreg(RLC_GFX_INDEX, 1u << 30 | 1u << 31);
  rc_wreg(GB_ADDR_CONFIG, gb_addr_config);
  rc_wreg(HDP_ADDR_CONFIG, gb_addr_config);
  rc_wreg(DMA_TILING_CONFIG, gb_addr_config);
  rc_wreg(GB_BACKEND_MAP, (rb_disabled & 3) == 1 ? 0x11111111u : 0);   /* (one backend: RB1 if RB0 is off) */
  rc_wreg(CGTS_SYS_TCC_DISABLE, 0); rc_wreg(CGTS_TCC_DISABLE, 0);
  rc_wreg(CGTS_USER_SYS_TCC_DISABLE, 0); rc_wreg(CGTS_USER_TCC_DISABLE, 0);
  rc_wreg(CP_QUEUE_THRESHOLDS, 0x16u | 0x2Bu << 8);
  rc_wreg(CP_MEQ_THRESHOLDS, 0x30);
  rc_wreg(TA_CNTL_AUX, 1u << 1 | 1u << 24 | 1u << 25 | 1u << 26);
  rc_wreg(SX_DEBUG_1, rc_rreg(SX_DEBUG_1) | 1u << 16);
  tmp = rc_rreg(SMX_DC_CTL0) & ~(0x1FFu << 1);
  rc_wreg(SMX_DC_CTL0, tmp | 4u << 1);
  rc_wreg(SMX_SAR_CTL0, 0x00010000);
  rc_wreg(SX_EXPORT_BUFFER_SIZES, (128 / 4 - 1) | (32 / 4 - 1) << 8 | (96 / 4 - 1) << 16);
  rc_wreg(PA_SC_FIFO_SIZE, 0x40u | 0x30u << 12 | 0x130u << 20);
  rc_wreg(VGT_NUM_INSTANCES, 1);
  rc_wreg(SPI_CONFIG_CNTL, 0);
  rc_wreg(SPI_CONFIG_CNTL_1, 4);
  rc_wreg(CP_PERFMON_CNTL, 0);
  rc_wreg(SQ_MS_FIFO_SIZES, 16u | 4u << 8 | 0xE0u << 16 | 8u << 24);
  tmp = rc_rreg(SQ_CONFIG) & ~(3u << 24 | 3u << 26 | 3u << 28 | 3u << 30);
  tmp |= 1u << 1 | 0u << 24 | 1u << 26 | 2u << 28 | 3u << 30;     /* (EXPORT_SRC_C, the priorities) */
  tmp &= ~1u;                                                      /* (no vertex cache on Palm) */
  rc_wreg(SQ_CONFIG, tmp);
  rc_wreg(SQ_GPR_RESOURCE_MGMT_1, 93u | 46u << 16 | 4u << 28);
  rc_wreg(SQ_GPR_RESOURCE_MGMT_2, 31u | 31u << 16);
  rc_wreg(SQ_GPR_RESOURCE_MGMT_3, 23u | 23u << 16);
  rc_wreg(SQ_THREAD_RESOURCE_MGMT, 96u | 16u << 8 | 16u << 16 | 16u << 24);
  rc_wreg(SQ_THREAD_RESOURCE_MGMT_2, 16u | 16u << 8);
  rc_wreg(SQ_STACK_RESOURCE_MGMT_1, 42u | 42u << 16);
  rc_wreg(SQ_STACK_RESOURCE_MGMT_2, 42u | 42u << 16);
  rc_wreg(SQ_STACK_RESOURCE_MGMT_3, 42u | 42u << 16);
  rc_wreg(SQ_DYN_GPR_CNTL_PS_FLUSH_REQ, 0);
  /* (journaled as found: the 3D state's variants B-F write them through
     the ring, as Linux's blit did, which the journal does not see) */
  rc_wreg(SQ_LDS_RESOURCE_MGMT, rc_rreg(SQ_LDS_RESOURCE_MGMT));
  rc_wreg(SQ_GLOBAL_GPR_RESOURCE_MGMT_1, rc_rreg(SQ_GLOBAL_GPR_RESOURCE_MGMT_1));
  rc_wreg(SQ_GLOBAL_GPR_RESOURCE_MGMT_2, rc_rreg(SQ_GLOBAL_GPR_RESOURCE_MGMT_2));
  rc_wreg(PA_SC_FORCE_EOV_MAX_CNTS, 4095u | 255u << 16);
  rc_wreg(VGT_CACHE_INVALIDATION, 1u | 3u << 6);                  /* (TC_ONLY, ES_AND_GS_AUTO) */
  rc_wreg(VGT_GS_VERTEX_REUSE, 16);
  rc_wreg(PA_SU_LINE_STIPPLE_VALUE, 0);
  rc_wreg(PA_SC_LINE_STIPPLE_STATE, 0);
  rc_wreg(0x28C58, 14);                                            /* (VGT_VERTEX_REUSE_BLOCK_CNTL) */
  rc_wreg(0x28C5C, 16);                                            /* (VGT_OUT_DEALLOC_CNTL) */
  for (i = 0; i < 8; i++) rc_wreg(CB_COLOR0_BASE + 0x3C * i, 0);
  for (i = 0; i < 4; i++) rc_wreg(CB_COLOR8_BASE + 0x1C * i, 0);  /* (8-11 have no CMASK, FMASK: 7 registers apart) */
  for (i = 0x28140; i < 0x28200; i += 4) rc_wreg(i, 0);           /* (the constant buffers' sizes) */
  for (i = 0x28F80; i < 0x29000; i += 4) rc_wreg(i, 0);
  rc_wreg(HDP_MISC_CNTL, rc_rreg(HDP_MISC_CNTL) | 1u);             /* (HDP_FLUSH_INVALIDATE_CACHE) */
  rc_wreg(HDP_HOST_PATH_CNTL, rc_rreg(HDP_HOST_PATH_CNTL));
  rc_wreg(PA_CL_ENHANCE, 1u | 3u << 1);
  rc_udelay(50);
}

/* the ring at gpu (video memory or the GART): the CP reset, its pointers
   0, then started: ME_INITIALIZE, the default state (evergreen_cp_resume,
   _cp_start) */
static void cp_ring(volatile unsigned int * cpu, unsigned long long gpu, int vram)
{
  unsigned int tmp;
  rc_wreg(CP_ME_CNTL, CP_ME_HALT | CP_PFP_HALT);
  rc_wreg(GRBM_SOFT_RESET, SOFT_RESET_CP | SOFT_RESET_PA | SOFT_RESET_SH | SOFT_RESET_VGT | SOFT_RESET_SPI | SOFT_RESET_SX);
  (void)rc_rreg(GRBM_SOFT_RESET);
  mynos_sleep(15000);
  rc_wreg(GRBM_SOFT_RESET, 0);
  (void)rc_rreg(GRBM_SOFT_RESET);
  memset((void *)cpu, 0, CP_DW * 4);
  ring = cpu; ring_gpu = gpu; ring_vram = vram; wptr = 0;
  if (vram) { __sync_synchronize(); (void)cpu[0]; rc_hdp_flush(); }
  tmp = RB_BLKSZ(9) | RB_BUFSZ(13) | RB_NO_UPDATE;               /* (64 KB: 8192 qwords; no write-back) */
  rc_wreg(CP_RB_CNTL, tmp);
  rc_wreg(CP_SEM_WAIT_TIMER, 0);
  rc_wreg(CP_SEM_INCOMPLETE_TIMER_CNTL, 0);
  rc_wreg(CP_RB_WPTR_DELAY, 0);
  rc_wreg(CP_RB_CNTL, tmp | RB_RPTR_WR_ENA);
  rc_wreg(CP_RB_RPTR_WR, 0);
  rc_wreg(CP_RB_WPTR, 0);
  rc_wreg(CP_RB_RPTR_ADDR, (unsigned int)(fence_gpu + 128) & 0xFFFFFFFCu);
  rc_wreg(CP_RB_RPTR_ADDR_HI, (unsigned int)((fence_gpu + 128) >> 32) & 0xFF);
  rc_wreg(SCRATCH_ADDR, (unsigned int)((fence_gpu + 256) >> 8));
  rc_wreg(SCRATCH_UMSK, 0);
  mynos_sleep(1000);
  rc_wreg(CP_RB_CNTL, tmp);
  rc_wreg(CP_RB_BASE, (unsigned int)(gpu >> 8));
  rc_wreg(CP_DEBUG, 1u << 27 | 1u << 28);
  /* evergreen_cp_start */
  out(PACKET3(PACKET3_ME_INITIALIZE, 5));
  out(1); out(0); out(4 - 1); out(1u << 16); out(0); out(0);         /* (max_hw_contexts 4; DEVICE_ID(1)) */
  commit();
  rc_wreg(CP_ME_CNTL, 0xFF);
  out(PACKET3(PACKET3_PREAMBLE_CNTL, 0));
  out(PREAMBLE_BEGIN_CLEAR_STATE);
  {
    int i;
    for (i = 0; i < rsh_default_size; i++) out(rsh_default_state[i]);
  }
  out(PACKET3(PACKET3_PREAMBLE_CNTL, 0));
  out(PREAMBLE_END_CLEAR_STATE);
  out(PACKET3(PACKET3_CLEAR_STATE, 0));
  out(0);
  out(0xc0026f00); out(0); out(0); out(0);                          /* (SQ_VTX_BASE_VTX_LOC) */
  out(0xc0036f00); out(0x00000bc4); out(0xffffffffu); out(0xffffffffu); out(0xffffffffu);   /* (the constants cleared) */
  out(0xc0026900); out(0x00000316); out(0x0000000e); out(0x00000010);   /* (VGT_VERTEX_REUSE_BLOCK_CNTL) */
  commit();
}

/* a scratch register written by the ring within 100 ms: 0 and its time */
static int scratch_test(unsigned int v, long long * us)
{
  long long t0;
  rc_wreg_hot(SCRATCH_REG0, 0xCAFEDEADu);
  out(PACKET3(PACKET3_SET_CONFIG_REG, 1));
  out((SCRATCH_REG0 - CONFIG_REG_START) >> 2);
  out(v);
  t0 = rc_now_us();
  commit();
  if (rc_wait_reg(SCRATCH_REG0, 0xFFFFFFFFu, v, 100000) < 0) { *us = rc_now_us() - t0; return -1; }
  *us = rc_now_us() - t0;
  return 0;
}

void rcp_status(char * o, int n) { snprintf(o, (size_t)n, "%s", result[0] ? result : "the CP: off"); }

int rcp_up(void)
{
  void * pfp = NULL, * me = NULL;
  long np, nm;
  long long us;
  int rung = 0, i;
  if (cp_on) return hung ? -1 : 0;
  result[0] = 0; hung = 0;
#define FAIL(...) do { rc_say("cp: " __VA_ARGS__); cp_regs("failed"); rc_state("cp failed"); \
                       free(pfp); free(me); rcp_down(); \
                       snprintf(result, sizeof result, "the CP: not up (rung %d)", rung); return -1; } while (0)
  if (!rc_gart_live()) FAIL("no GART\n");
  /* rung 1: the microcode */
  rung = 1;
  np = rc_firmware("PALM_pfp.bin", &pfp);
  nm = rc_firmware("PALM_me.bin", &me);
  if (np != PFP_UCODE_DWORDS * 4 || nm != ME_UCODE_DWORDS * 4)
    FAIL("its microcode: PALM_pfp.bin %ld bytes (not %d), PALM_me.bin %ld (not %d) in /usr/local/firmware/radeon\n",
         np, PFP_UCODE_DWORDS * 4, nm, ME_UCODE_DWORDS * 4);
  if (!fence_s.cpu && rc_sys_alloc(4096, "the CP's fence", &fence_s) < 0) FAIL("no system memory\n");
  if (!ring_v.cpu && rc_vram_alloc(CP_DW * 4, 4096, "the CP's ring (video memory)", &ring_v) < 0) FAIL("no video memory\n");
  if (!ring_s.cpu && rc_sys_alloc(CP_DW * 4, "the CP's ring (system memory)", &ring_s) < 0) FAIL("no system memory\n");
  fence = fence_s.cpu; fence_gpu = fence_s.gpu; *fence = 0; seq = 0;
  cp_regs("as found");
  gpu_init();
  rc_wreg(CP_ME_CNTL, CP_ME_HALT | CP_PFP_HALT);               /* (r700_cp_stop) */
  rc_wreg(SCRATCH_UMSK, 0);
  rc_wreg(CP_RB_CNTL, RB_NO_UPDATE | RB_BLKSZ(15) | RB_BUFSZ(3));
  rc_wreg_pulse(CP_PFP_UCODE_ADDR, 0);
  for (i = 0; i < PFP_UCODE_DWORDS; i++) rc_wreg_pulse(CP_PFP_UCODE_DATA, be32((unsigned char *)pfp + 4 * i));
  rc_wreg_pulse(CP_PFP_UCODE_ADDR, 0);
  rc_wreg_pulse(CP_ME_RAM_WADDR, 0);
  for (i = 0; i < ME_UCODE_DWORDS; i++) rc_wreg_pulse(CP_ME_RAM_DATA, be32((unsigned char *)me + 4 * i));
  rc_wreg_pulse(CP_PFP_UCODE_ADDR, 0);
  rc_wreg_pulse(CP_ME_RAM_WADDR, 0);
  rc_wreg_pulse(CP_ME_RAM_RADDR, 0);
  {                                                         /* (read back: the ME's first words) */
    unsigned int rb[4];
    for (i = 0; i < 4; i++) rb[i] = rc_rreg(CP_ME_RAM_DATA);
    rc_wreg_pulse(CP_ME_RAM_RADDR, 0);
    rc_say("cp: rung 1: microcode loaded (%ld + %ld bytes); the ME's RAM reads %08x %08x %08x %08x (the file's %08x %08x "
           "%08x %08x)\n", np, nm, rb[0], rb[1], rb[2], rb[3], be32(me), be32((unsigned char *)me + 4),
           be32((unsigned char *)me + 8), be32((unsigned char *)me + 12));
  }
  free(pfp); free(me); pfp = me = NULL;
  /* rung 2: the ring in video memory, a scratch register written */
  rung = 2;
  cp_on = 1;
  cp_ring(ring_v.cpu, ring_v.gpu, 1);
  if (scratch_test(0xDEADBEEFu, &us) < 0) FAIL("rung 2: the scratch register not written in 100 ms (the ring in video memory)\n");
  rc_say("cp: rung 2: the ring in video memory: a scratch register in %lld us\n", us);
  /* rung 3: the ring in system memory */
  rung = 3;
  if (!mynos_switch("gpucpvram", NULL, 0)) {
    cp_ring(ring_s.cpu, ring_s.gpu, 0);
    if (scratch_test(0xDEADBEE1u, &us) < 0) {
      rc_say("cp: rung 3: the ring in system memory not fetched: back to video memory\n");
      cp_regs("rung 3");
      cp_ring(ring_v.cpu, ring_v.gpu, 1);
      if (scratch_test(0xDEADBEE2u, &us) < 0) FAIL("the ring in video memory again: no write\n");
    } else rc_say("cp: rung 3: the ring in system memory: a scratch register in %lld us\n", us);
  }
  /* rung 4: a fence in memory at the end of the pipe */
  rung = 4;
  eop = !mynos_switch("gpunoeop", NULL, 0);
  {
    unsigned int s = rcp_fence();
    long long t0 = rc_now_us();
    if (wait_fence(s, 100000) < 0) {
      if (!eop) FAIL("rung 4: the scratch register's fence not reached\n");
      rc_say("cp: rung 4: EVENT_WRITE_EOP's fence not written (it reads %08x): the scratch register's instead\n", *fence);
      cp_regs("rung 4");
      eop = 0;
      s = rcp_fence();
      if (wait_fence(s, 100000) < 0) FAIL("rung 4: no fence either way\n");
    }
    rc_say("cp: rung 4: a fence (%s) in %lld us\n", eop ? "EVENT_WRITE_EOP into system memory" : "a scratch register",
           rc_now_us() - t0);
  }
  snprintf(result, sizeof result, "the CP: up (its ring in %s memory, fences %s)", ring_vram ? "video" : "system",
           eop ? "by EVENT_WRITE_EOP" : "in a scratch register");
  rc_say("cp: up: %s\n", result);
  return 0;
#undef FAIL
}

void rcp_down(void)
{
  int i;
  if (cp_on && !hung && ring) rcp_wait(seq, 100000);
  if (cp_on) {
    rc_wreg(CP_ME_CNTL, CP_ME_HALT | CP_PFP_HALT);
    rc_wreg(CP_RB_CNTL, rc_rreg(CP_RB_CNTL) | RB_NO_UPDATE);
  }
  cp_on = td_on = yuv_on = 0;
  result[0] = 0;                                   /* (its status "off" until up again: round 29c's "up" after again) */
  ring = NULL;
  fence = NULL;
  npsc = 0;
  memset(psc, 0, sizeof psc);
  if (ring_v.cpu) rc_vram_free(&ring_v);
  if (sh.cpu) rc_vram_free(&sh);
  if (tv.cpu) rc_vram_free(&tv);
  for (i = 0; i < 4; i++) if (stg[i].cpu) rc_vram_free(&stg[i]);
  if (ring_s.cpu) rc_sys_free(&ring_s);
  if (fence_s.cpu) rc_sys_free(&fence_s);
  if (vb.cpu) rc_sys_free(&vb);
  if (ts.cpu) rc_sys_free(&ts);
}

/* ---- the 3D engine's jobs ---- */

struct tx { unsigned long long gpu; unsigned int pitch, w, h, fmt, bpp; };

/* the textures' and the render target's array modes: the 3D state's
   variant's (rung 5's ladder; linear aligned unless a variant says), and
   the target's CB_COLOR0_ATTRIB (H's: the tiles' order thin, as Mesa's
   linear targets; round 30: displayable, a linear target is written
   wrong); cb_mesa: Mesa's other CB words (variant I's) */
static unsigned int tex_mode = ARRAY_LINEAR_ALIGNED, cb_mode = ARRAY_LINEAR_ALIGNED, tex_w4,   /* (tex_w4: variant G's) */
                    cb_attrib = CB_ATTRIB_NON_DISP_TILING_ORDER;
static int cb_mesa;
/* rung 8 found the texture unit reading a linear general texture wrong
   (planes whose rows are not 256 bytes apart: round 34 on the 305U, the
   chroma a row off) and right linear aligned: such planes staged at an
   aligned pitch instead (tex_ok) */
static int tex_no_general;

static unsigned int fbits(float f) { unsigned int u; memcpy(&u, &f, 4); return u; }

/* a texture's resource (SET_RESOURCE's 8 words) at slot */
static void texture(int slot, const struct tx * t)
{
  unsigned int align = 256 / t->bpp < 64 ? 64 : 256 / t->bpp;
  unsigned int mode = tex_mode == ARRAY_LINEAR_ALIGNED && t->pitch % align ? ARRAY_LINEAR_GENERAL : tex_mode;
  out(PACKET3(PACKET3_SET_RESOURCE, 8));
  out((unsigned int)slot * 8);
  out(TEX_DIM_2D | TEX_PITCH(t->pitch) | TEX_WIDTH(t->w));
  out(TEX_HEIGHT(t->h) | TEX_ARRAY_MODE(mode));
  out((unsigned int)(t->gpu >> 8));
  out((unsigned int)(t->gpu >> 8));
  out(TEX_DST_SEL(SEL_X, SEL_Y, SEL_Z, SEL_W) | tex_w4);
  out(0);
  out(0);
  out(t->fmt | TEX_TYPE_VALID_TEXTURE);
}

static int tex_ok(const struct tx * t)
{
  unsigned int align = 256 / t->bpp < 64 ? 64 : 256 / t->bpp;
  if (tex_no_general && tex_mode == ARRAY_LINEAR_ALIGNED && t->pitch % align) return 0;
  return !(t->gpu & 255) && t->pitch && !(t->pitch & 7) && t->pitch >= t->w && t->w && t->h && t->w <= 16384 && t->h <= 16384;
}

static int rt_ok(const struct r3d_surf * d)
{
  return !(d->gpu & 255) && d->pitch && !(d->pitch & 63) && d->pitch >= d->width && d->width && d->height &&
         d->width <= 16384 && d->height <= 16384;
}

/* one RECTLIST drawn: its pixel shader (gprs), the vertex shader (vs6:
   six floats a vertex, else four), its textures, the sampler's filter,
   into dst within the scissor, blended or not */
static int draw(unsigned long long ps, unsigned int ps_gprs, int vs6, const struct tx * t, int nt, int smooth,
                const struct r3d_surf * d, int x0, int y0, int x1, int y1, unsigned int blend, float alpha,
                const float * verts)
{
  unsigned int slot, stride = vs6 ? 24 : 16, i;
  unsigned long long vgpu;
  float * vcpu;
  unsigned int v[16];
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x1 > (int)d->width) x1 = (int)d->width;
  if (y1 > (int)d->height) y1 = (int)d->height;
  if (x0 >= x1 || y0 >= y1) return 0;
  if (!rt_ok(d)) return -1;
  for (i = 0; i < (unsigned)nt; i++) if (!tex_ok(&t[i])) return -1;
  /* the vertex buffer's slot: free once the fence after its last use is
     reached */
  slot = vb_next++ % VB_SLOTS;
  if (vb_seq[slot] && !rcp_done(vb_seq[slot]) && rcp_wait(vb_seq[slot], 200000) < 0) return -1;
  vcpu = (float *)((char *)vb.cpu + slot * 128);
  vgpu = vb.gpu + slot * 128;
  memcpy(vcpu, verts, 3 * stride);
  vb_seq[slot] = seq + 1;
  if (need(400) < 0) return -1;
  surface_sync(SYNC_TC_ACTION_ENA, 0xFFFFFFFFu, 0);                  /* (textures and vertices: Palm fetches both by the TC) */
  v[0] = (unsigned int)((vs6 ? vs6_gpu : vs_gpu) >> 8); v[1] = RSH_VS_GPRS; v[2] = 0;
  ctx(SQ_PGM_START_VS, 3, v);
  v[0] = (unsigned int)(ps >> 8); v[1] = ps_gprs; v[2] = 0; v[3] = 2;
  ctx(SQ_PGM_START_PS, 4, v);
  /* the render target (linear, 32 bits): BASE, PITCH, SLICE, VIEW, INFO,
     ATTRIB, DIM, CMASK, CMASK_SLICE, FMASK, FMASK_SLICE, CLEAR_WORD0-3 */
  memset(v, 0, sizeof v);
  v[0] = (unsigned int)(d->gpu >> 8);
  v[1] = d->pitch / 8 - 1;
  v[2] = d->pitch * d->height / 64 - 1;
  v[3] = 0;
  v[4] = CB_COLOR0_INFO_FORMAT(COLOR_8_8_8_8) | CB_COLOR0_INFO_ARRAY_MODE(cb_mode) |
         CB_COLOR0_INFO_SOURCE_FORMAT(CB_SF_EXPORT_NORM) | CB_COLOR0_INFO_BLEND_CLAMP;
  v[5] = cb_attrib;
  v[6] = (d->width - 1) | (d->height - 1) << 16;
  if (cb_mesa) {                                                  /* (evergreen_set_color_surface_common's) */
    v[4] |= CB_COLOR0_INFO_SIMPLE_FLOAT;
    v[6] = 0;
    v[7] = v[0];                                                  /* (no CMASK: the base, as r600_texture's) */
    v[9] = v[0]; v[10] = v[2];                                    /* (no FMASK: the base and the slice) */
  }
  ctx(CB_COLOR0_BASE, 15, v);
  for (i = 0; i < (unsigned)nt; i++) texture((int)i, &t[i]);
  out(PACKET3(PACKET3_SET_SAMPLER, 3));                           /* (0: the job's filter, 1: the nearest) */
  out(0); out(SAMPLER_CLAMP_LAST_TEXEL | (smooth ? SAMPLER_BILINEAR : 0)); out(0); out(0);
  out(PACKET3(PACKET3_SET_SAMPLER, 3));
  out(3); out(SAMPLER_CLAMP_LAST_TEXEL); out(0); out(0);
  out(PACKET3(PACKET3_SET_RESOURCE, 8));                          /* (the vertex buffer: the VS's fetch resource 0) */
  out(0x580);
  out((unsigned int)vgpu);
  out(3 * stride - 1);
  out(((unsigned int)(vgpu >> 32) & 0xFF) | VTX_STRIDE(stride));
  out(VTX_SEL(SEL_X, SEL_Y, SEL_Z, SEL_W));
  out(0); out(0); out(0);
  out(TEX_TYPE_VALID_BUFFER);
  v[0] = (unsigned int)x0 | (unsigned int)y0 << 16; v[1] = (unsigned int)x1 | (unsigned int)y1 << 16;
  ctx(PA_SC_SCREEN_SCISSOR_TL, 2, v);
  v[0] |= 1u << 31;
  ctx(PA_SC_GENERIC_SCISSOR_TL, 2, v);
  ctx(PA_SC_WINDOW_SCISSOR_TL, 2, v);
  ctx(CB_BLEND0_CONTROL, 1, &blend);
  if (blend) { v[0] = v[1] = v[2] = v[3] = fbits(alpha); ctx(CB_BLEND_RED, 4, v); }
  cfg(VGT_PRIMITIVE_TYPE, DI_PT_RECTLIST);
  out(PACKET3(PACKET3_INDEX_TYPE, 0)); out(DI_INDEX_SIZE_16_BIT);
  out(PACKET3(PACKET3_NUM_INSTANCES, 0)); out(1);
  out(PACKET3(PACKET3_DRAW_INDEX_AUTO, 1)); out(3); out(DI_SRC_SEL_AUTO_INDEX);
  surface_sync(SYNC_CB_ACTION_ENA | SYNC_CB0_DEST_BASE_ENA, (d->pitch * 4 * d->height + 255) >> 8, d->gpu);
  commit();
  return 0;
}

/* rows by the CP's DMA (r600_copy_cpdma: after the 3D engine is idle,
   the last row synchronous, then the CP's DMA idle) */
static int cpdma_rows(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
                      unsigned int row_bytes, unsigned int rows)
{
  unsigned int y;
  if (!row_bytes || !rows || row_bytes > 0x1FFFFF) return -1;
  if (need(8) < 0) return -1;
  cfg(WAIT_UNTIL, WAIT_3D_IDLE);
  if (dpitch == row_bytes && spitch == row_bytes) {               /* (one piece) */
    unsigned long long n = (unsigned long long)row_bytes * rows, off = 0;
    while (n) {
      unsigned int c = n > 0x1FFFF0 ? 0x1FFFF0 : (unsigned int)n;
      if (need(8) < 0) return -1;
      n -= c;
      out(PACKET3(PACKET3_CP_DMA, 4));
      out((unsigned int)(src + off));
      out(((unsigned int)((src + off) >> 32) & 0xFF) | (n ? 0 : CP_DMA_CP_SYNC));
      out((unsigned int)(dst + off));
      out((unsigned int)((dst + off) >> 32) & 0xFF);
      out(c);
      off += c;
    }
  } else
    for (y = 0; y < rows; y++) {
      unsigned long long s = src + (unsigned long long)y * spitch, d = dst + (unsigned long long)y * dpitch;
      if ((y & 63) == 0 && need(64 * 6 + 8) < 0) return -1;
      out(PACKET3(PACKET3_CP_DMA, 4));
      out((unsigned int)s);
      out(((unsigned int)(s >> 32) & 0xFF) | (y + 1 == rows ? CP_DMA_CP_SYNC : 0));
      out((unsigned int)d);
      out((unsigned int)(d >> 32) & 0xFF);
      out(row_bytes);
    }
  if (need(4) < 0) return -1;
  cfg(WAIT_UNTIL, 1u << 8);                                       /* (WAIT_CP_DMA_IDLE) */
  commit();
  return 0;
}

int rcp_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
             unsigned int row_bytes, unsigned int rows)
{
  int r;
  if (!rcp_live()) return -1;
  pthread_mutex_lock(&clk);
  r = cpdma_rows(dst, dpitch, src, spitch, row_bytes, rows);
  pthread_mutex_unlock(&clk);
  return r;
}

int rcp_wait_dma(unsigned int dseq)
{
  unsigned long long g;
  if (!rcp_live()) return -1;
  if (!rdma_fence_page(&g)) return -1;
  pthread_mutex_lock(&clk);
  if (need(8) < 0) { pthread_mutex_unlock(&clk); return -1; }
  out(PACKET3(PACKET3_WAIT_REG_MEM, 5));
  out(5u | 1u << 4);                                              /* (>=, in memory, the ME) */
  out((unsigned int)g & 0xFFFFFFFCu);
  out((unsigned int)(g >> 32) & 0xFF);
  out(dseq);
  out(0xFFFFFFFFu);
  out(10);
  commit();
  pthread_mutex_unlock(&clk);
  return 0;
}

/* a picture copied into staging memory (video memory, rows 256 bytes
   apart) for the 3D engine, which reads a texture only on 256 bytes and
   with rows a multiple of 8 texels apart */
static int stage(unsigned long long src, unsigned int spitch, unsigned int row_bytes, unsigned int rows, unsigned int which,
                 unsigned long long * gpu, unsigned int * pitch)
{
  unsigned int p = (row_bytes + 255) & ~255u;
  unsigned long need_b = (unsigned long)p * rows;
  if (which > 3) return -1;
  if (stg[which].cpu && stg[which].bytes < need_b) rc_vram_free(&stg[which]);
  if (!stg[which].cpu) {
    unsigned long b = need_b < (4ul << 20) ? (4ul << 20) : (need_b + 0xFFFFF) & ~0xFFFFFul;
    if (rc_vram_alloc(b, 65536, "the 3D engine's staging", &stg[which]) < 0) return -1;
  }
  if (cpdma_rows(stg[which].gpu, p, src, spitch, row_bytes, rows) < 0) return -1;
  *gpu = stg[which].gpu;
  *pitch = p;
  return 0;
}

int r3d_stage(unsigned long long src, unsigned int spitch, unsigned int row_bytes, unsigned int rows,
              unsigned int which, unsigned long long * gpu, unsigned int * pitch)
{
  int r;
  pthread_mutex_lock(&clk);
  r = stage(src, spitch, row_bytes, rows, which, gpu, pitch);
  pthread_mutex_unlock(&clk);
  return r;
}

/* a 32-bit surface as a texture, staged if it must be (its rectangle
   only: the texture's origin then the rectangle's) */
static int as_texture(const struct r3d_surf * s, int sx, int sy, int sw, int sh, unsigned int which, struct tx * t,
                      int * ox, int * oy)
{
  t->fmt = FMT_8_8_8_8; t->bpp = 4;
  t->gpu = s->gpu; t->pitch = s->pitch; t->w = s->width; t->h = s->height;
  *ox = 0; *oy = 0;
  if (tex_ok(t)) return 0;
  {
    unsigned long long g;
    unsigned int p;
    if (sx < 0 || sy < 0 || sw <= 0 || sh <= 0 || (unsigned)(sx + sw) > s->width || (unsigned)(sy + sh) > s->height) return -1;
    if (stage(s->gpu + ((unsigned long long)sy * s->pitch + (unsigned)sx) * 4, s->pitch * 4, (unsigned)sw * 4,
              (unsigned)sh, which, &g, &p) < 0) return -1;
    t->gpu = g; t->pitch = p / 4; t->w = (unsigned)sw; t->h = (unsigned)sh;
    *ox = sx; *oy = sy;
  }
  return 0;
}

int r3d_blit(const struct r3d_surf * src, int sx, int sy, int sw, int sh,
             const struct r3d_surf * dst, int dx, int dy, int dw, int dh, int smooth)
{
  struct tx t;
  int ox, oy, r;
  float v[12];
  if (!r3d_live()) return -1;
  pthread_mutex_lock(&clk);
  if (as_texture(src, sx, sy, sw, sh, 3, &t, &ox, &oy) < 0) { pthread_mutex_unlock(&clk); return -1; }
  sx -= ox; sy -= oy;
  v[0] = (float)dx; v[1] = (float)dy; v[2] = (float)sx; v[3] = (float)sy;
  v[4] = (float)dx; v[5] = (float)(dy + dh); v[6] = (float)sx; v[7] = (float)(sy + sh);
  v[8] = (float)(dx + dw); v[9] = (float)(dy + dh); v[10] = (float)(sx + sw); v[11] = (float)(sy + sh);
  r = draw(ps_gpu, RSH_PS_COPY_GPRS, 0, &t, 1, smooth, dst, dx, dy, dx + dw, dy + dh, 0, 0, v);
  pthread_mutex_unlock(&clk);
  return r;
}

int r3d_blend(const struct r3d_surf * src, int sx, int sy, int w, int h,
              const struct r3d_surf * dst, int dx, int dy, int mode, int alpha)
{
  struct tx t;
  int ox, oy, r;
  float v[12];
  unsigned int b;
  if (!r3d_live()) return -1;
  if (mode == 0) b = BLEND_ENABLE | BLEND_COLOR_SRC(BF_CONST_ALPHA) | BLEND_COLOR_DST(BF_ONE_MINUS_CONST_ALPHA);
  else if (mode == 1) b = BLEND_ENABLE | BLEND_COLOR_SRC(BF_SRC_ALPHA) | BLEND_COLOR_DST(BF_ONE_MINUS_SRC_ALPHA);
  else b = BLEND_ENABLE | BLEND_COLOR_SRC(BF_ONE) | BLEND_COLOR_DST(BF_ONE_MINUS_SRC_ALPHA);
  pthread_mutex_lock(&clk);
  if (as_texture(src, sx, sy, w, h, 3, &t, &ox, &oy) < 0) { pthread_mutex_unlock(&clk); return -1; }
  sx -= ox; sy -= oy;
  v[0] = (float)dx; v[1] = (float)dy; v[2] = (float)sx; v[3] = (float)sy;
  v[4] = (float)dx; v[5] = (float)(dy + h); v[6] = (float)sx; v[7] = (float)(sy + h);
  v[8] = (float)(dx + w); v[9] = (float)(dy + h); v[10] = (float)(sx + w); v[11] = (float)(sy + h);
  r = draw(ps_gpu, RSH_PS_COPY_GPRS, 0, &t, 1, 0, dst, dx, dy, dx + w, dy + h, b, (float)alpha / 255.0f, v);
  pthread_mutex_unlock(&clk);
  return r;
}

/* the converter's shader for these, assembled into video memory once */
static unsigned long long ps_yuv(int nv12, int colours, int keyed, unsigned int key)
{
  int i, n;
  unsigned int words[512];
  for (i = 0; i < npsc; i++)
    if (psc[i].used && psc[i].nv12 == nv12 && psc[i].colours == colours && psc[i].keyed == keyed && (!keyed || psc[i].key == key))
      return psc[i].gpu;
  if (npsc >= PSC) return 0;
  n = rsh_ps_yuv(words, 512, nv12, colours, keyed, key);
  if (n < 0 || n * 4 > 2048) { rc_say("3D: the converter's shader not assembled (%d)\n", n); return 0; }
  i = npsc++;
  {
    volatile unsigned int * d = (volatile unsigned int *)((volatile char *)sh.cpu + 4096 + (unsigned)i * 2048);
    int k;
    for (k = 0; k < n; k++) d[k] = words[k];
    __sync_synchronize();
    (void)d[0];
    rc_hdp_flush();
  }
  psc[i].used = 1; psc[i].nv12 = nv12; psc[i].colours = colours; psc[i].keyed = keyed; psc[i].key = key;
  psc[i].gpu = sh.gpu + 4096 + (unsigned)i * 2048;
  if (need(8) == 0) { surface_sync(SYNC_SH_ACTION_ENA, 2048 >> 8, psc[i].gpu); commit(); }
  rc_trace("3D: the converter's shader (nv12 %d, colours %d, keyed %d, key %08x): %d words at %llx\n", nv12, colours,
           keyed, key, n, psc[i].gpu);
  return psc[i].gpu;
}

/* a plane as a texture: where it is if the 3D engine reads it there, else
   staged */
static int plane(unsigned long long gpu, unsigned int pitch, unsigned int w, unsigned int h, unsigned int fmt,
                 unsigned int bpp, unsigned int which, struct tx * t)
{
  t->gpu = gpu; t->pitch = pitch / bpp; t->w = w; t->h = h; t->fmt = fmt; t->bpp = bpp;
  if (pitch % bpp == 0 && tex_ok(t)) return 0;
  {
    unsigned long long g;
    unsigned int p;
    if (stage(gpu, pitch, w * bpp, h, which, &g, &p) < 0) return -1;
    t->gpu = g; t->pitch = p / bpp;
  }
  return 0;
}

int r3d_convert(const struct r3d_yuv * p, int sx, int sy, int sw, int sh,
                const struct r3d_surf * dst, int dx, int dy, int dw, int dh, int smooth,
                int cx, int cy, int clw, int clh,
                const struct r3d_surf * under, int ux, int uy, int keyed, unsigned int key)
{
  struct tx t[4];
  int nt = 0, r, cx0 = cx > dx ? cx : dx, cy0 = cy > dy ? cy : dy;
  int cx1 = cx + clw < dx + dw ? cx + clw : dx + dw, cy1 = cy + clh < dy + dh ? cy + clh : dy + dh;
  unsigned int cw = (p->width + 1) / 2, ch = (p->height + 1) / 2;
  unsigned long long ps;
  float v[18], s0, t0, s1, t1;
  if (!r3d_yuv_live() || p->width < 2 || p->height < 2 || sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0) return -1;
  pthread_mutex_lock(&clk);
  if (!(ps = ps_yuv(p->nv12, p->colours, keyed, key))) { pthread_mutex_unlock(&clk); return -1; }
  if (plane(p->plane[0], p->pitch[0], p->width, p->height, FMT_8, 1, 0, &t[nt++]) < 0) goto refused;
  if (p->nv12) {
    if (plane(p->plane[1], p->pitch[1], cw, ch, FMT_8_8, 2, 1, &t[nt++]) < 0) goto refused;
    t[nt] = t[nt - 1]; nt++;                                     /* (resource 2 unused: the same) */
  } else {
    if (plane(p->plane[1], p->pitch[1], cw, ch, FMT_8, 1, 1, &t[nt++]) < 0) goto refused;
    if (plane(p->plane[2], p->pitch[2], cw, ch, FMT_8, 1, 2, &t[nt++]) < 0) goto refused;
  }
  if (cx0 < 0) cx0 = 0;
  if (cy0 < 0) cy0 = 0;
  if (cx1 > (int)dst->width) cx1 = (int)dst->width;
  if (cy1 > (int)dst->height) cy1 = (int)dst->height;
  if (cx0 >= cx1 || cy0 >= cy1) { pthread_mutex_unlock(&clk); return 0; }
  /* the under picture, keyed: its rectangle under the clip (ux, uy is
     the under picture's pixel under dx, dy) staged */
  if (keyed) {
    int ox, oy;
    if (!under) goto refused;
    if (as_texture(under, ux + (cx0 - dx), uy + (cy0 - dy), cx1 - cx0, cy1 - cy0, 3, &t[nt], &ox, &oy) < 0) goto refused;
    /* (its coordinates: the under picture's texel of each destination's
       pixel, in the texture's) */
    ux = ux - ox; uy = uy - oy;
    nt++;
  }
  s0 = (float)sx / (float)p->width; t0 = (float)sy / (float)p->height;
  s1 = (float)(sx + sw) / (float)p->width; t1 = (float)(sy + sh) / (float)p->height;
  v[0] = (float)dx; v[1] = (float)dy; v[2] = s0; v[3] = t0; v[4] = (float)ux; v[5] = (float)uy;
  v[6] = (float)dx; v[7] = (float)(dy + dh); v[8] = s0; v[9] = t1; v[10] = (float)ux; v[11] = (float)(uy + dh);
  v[12] = (float)(dx + dw); v[13] = (float)(dy + dh); v[14] = s1; v[15] = t1; v[16] = (float)(ux + dw); v[17] = (float)(uy + dh);
  r = draw(ps, RSH_PS_YUV_GPRS, 1, t, nt, smooth, dst, cx0, cy0, cx1, cy1, 0, 0, v);
  pthread_mutex_unlock(&clk);
  return r;
refused:
  pthread_mutex_unlock(&clk);
  return -1;
}

/* ---- the 3D engine's setup and tests ---- */

static unsigned int pat(unsigned int x, unsigned int y) { return (x * 0x01030507u) ^ (y * 0x0B0D1113u) ^ 0x00A55A00u; }

static unsigned int got_px[64 * 64];
static unsigned int shape(const char * what, unsigned int w, unsigned int h, unsigned int (*want)(unsigned int, unsigned int),
                          int full);
static unsigned int want_copy(unsigned int x, unsigned int y);

static int compare(const char * what, volatile unsigned int * d, unsigned int pitch, unsigned int w, unsigned int h,
                   unsigned int (*want)(unsigned int, unsigned int), int tol)
{
  unsigned int x, y, bad = 0, fx = 0, fy = 0, got = 0, exp = 0;
  rc_hdp_flush();                                     /* (the host path's read cache) */
  for (y = 0; y < h; y++)
    for (x = 0; x < w; x++) {
      unsigned int a = d[y * pitch + x], b = want(x, y);
      int ok = 1, c;
      if (tol == 0) ok = a == b;
      else
        for (c = 0; c < 32; c += 8) {
          int da = (int)((a >> c) & 0xFF) - (int)((b >> c) & 0xFF);
          if (da > tol || da < -tol) ok = 0;
        }
      if (!ok && !bad++) { fx = x; fy = y; got = a; exp = b; }
    }
  if (bad) rc_say("3D: %s: %u of %u pixels wrong, the first at %u,%u: %08x, not %08x\n", what, bad, w * h, fx, fy, got, exp);
  if (bad && want == want_copy && w <= 64 && h <= 64) {   /* (its shape, as rung 5's) */
    for (y = 0; y < h; y++) for (x = 0; x < w; x++) got_px[y * w + x] = d[y * pitch + x];
    shape(what, w, h, want, 1);
  }
  return bad ? -1 : 0;
}

/* the expected pixels of the tests */
static unsigned int want_copy(unsigned int x, unsigned int y) { return pat(x, y); }
static unsigned int want_x2(unsigned int x, unsigned int y) { return pat(x / 2, y / 2); }
static unsigned int blend_dst = 0x40808080u;
static unsigned int want_blend(unsigned int x, unsigned int y)
{
  unsigned int s = pat(x, y), r = 0;
  int c;
  for (c = 0; c < 32; c += 8) {
    unsigned int a = (s >> c) & 0xFF, b = (blend_dst >> c) & 0xFF;
    r |= ((a * 128 + b * 127 + 127) / 255) << c;
  }
  return r;
}

static int test_colours;
/* (round 35: the channels kept off 0 and 255, so a wrong chroma shows in
   each and the one used can be told: explain) */
static unsigned int ty(unsigned int x, unsigned int y) { return 64 + (x * 3 + y * 2) % 128; }
static unsigned int tu(unsigned int x, unsigned int y) { return 100 + (x * 5 + y) % 56; }
static unsigned int tvv(unsigned int x, unsigned int y) { return 156 - (x + y * 3) % 56; }
static unsigned int clampb(float f) { return f <= 0 ? 0 : f >= 255 ? 255 : (unsigned int)(f + 0.5f); }
/* the chroma at pixel (x, y) of a 2x2-subsampled plane: the nearest sample
   (displayd's video_fill), or bilinear with centred siting and the edges
   clamped (what the texture unit's filter gives: round 33 on the 305U,
   1706 of 4096 pixels a few levels from the nearest's) */
static int chroma_bil;
static float chroma(unsigned int (*c)(unsigned int, unsigned int), unsigned int x, unsigned int y)
{
  float fx, fy, ax, ay;
  int x0, y0, x1, y1;
  if (!chroma_bil) return (float)c(x / 2, y / 2);
  fx = ((float)x + 0.5f) / 2.0f - 0.5f; fy = ((float)y + 0.5f) / 2.0f - 0.5f;
  x0 = (int)(fx < 0 ? -1 : fx); y0 = (int)(fy < 0 ? -1 : fy);
  ax = fx - (float)x0; ay = fy - (float)y0;
  x1 = x0 + 1; y1 = y0 + 1;
  if (x0 < 0) x0 = 0;
  if (y0 < 0) y0 = 0;
  if (x1 > 31) x1 = 31;
  if (y1 > 31) y1 = 31;
  return (1 - ay) * ((1 - ax) * (float)c((unsigned)x0, (unsigned)y0) + ax * (float)c((unsigned)x1, (unsigned)y0))
       + ay * ((1 - ax) * (float)c((unsigned)x0, (unsigned)y1) + ax * (float)c((unsigned)x1, (unsigned)y1));
}

static unsigned int want_yuv(unsigned int x, unsigned int y)
{
  /* (the processor's sums, as displayd's video_fill: BT.601 or 709, studio range) */
  float Y = (float)ty(x, y), U = chroma(tu, x, y) - 128.0f, V = chroma(tvv, x, y) - 128.0f;
  float ky = 255.0f / 219.0f, c = 255.0f / 224.0f, kvr, kug, kvg, kub;
  if (test_colours == 1) { kvr = 1.5748f; kug = -0.187324f; kvg = -0.468124f; kub = 1.8556f; }
  else { kvr = 1.402f; kug = -0.344136f; kvg = -0.714136f; kub = 1.772f; }
  Y = (Y - 16.0f) * ky;
  return 0xFF000000u | clampb(Y + kvr * c * V) << 16 | clampb(Y + (kug * U + kvg * V) * c) << 8 | clampb(Y + kub * c * U);
}
/* which chroma sample the converter used at the pixels of the top left
   8x8, from its R and B (Cr and Cb back from them): the nearest of the
   plane's, "cx,cy", a row of the log each */
static void explain(volatile unsigned int * d)
{
  unsigned int x, y;
  float ky = 255.0f / 219.0f, c = 255.0f / 224.0f, kvr = test_colours == 1 ? 1.5748f : 1.402f,
        kub = test_colours == 1 ? 1.8556f : 1.772f;
  for (y = 0; y < 8; y++) {
    char line[200];
    int n = 0;
    for (x = 0; x < 8; x++) {
      unsigned int px = d[y * 64 + x], cx, cy, bx = 0, by = 0;
      float Y = ((float)ty(x, y) - 16.0f) * ky, best = 1e9f;
      float V = ((float)((px >> 16) & 0xFF) - Y) / (kvr * c) + 128.0f, U = ((float)(px & 0xFF) - Y) / (kub * c) + 128.0f;
      for (cy = 0; cy < 32; cy++)
        for (cx = 0; cx < 32; cx++) {
          float e = (float)tu(cx, cy) - U, f = (float)tvv(cx, cy) - V;
          e = (e < 0 ? -e : e) + (f < 0 ? -f : f);
          if (e < best) { best = e; bx = cx; by = cy; }
        }
      n += snprintf(line + n, sizeof line - (size_t)n, " %u,%u%s", bx, by, best > 3.0f ? "?" : "");
    }
    rc_say("3D: rung 8: the chroma it used, row %u (the nearest's: x/2,%u):%s\n", y, y / 2, line);
  }
}
#define HOLE_KEY 0xFE000000u
static unsigned int under_px(unsigned int x, unsigned int y) { return (x + y) % 3 == 0 ? HOLE_KEY : 0x00112233u + x * 0x10101u; }
static unsigned int want_keyed(unsigned int x, unsigned int y) { return (x + y) % 3 == 0 ? want_yuv(x, y) : under_px(x, y); }

/* ---- the 3D state's variants (round 29c: a copy 1 pixel in 4 right) ----

   Each is tried by rung 5 in turn until one copies right, each logged: A
   is round 29c's (the default state only in the CP's preamble, CLEAR_STATE
   trusted to give it back; textures and the target linear aligned); B
   emits after CLEAR_STATE what Linux 3.9's blit did (evergreen_blit_kms.c's
   set_default_state: the SQ's resources, CONTEXT_CONTROL, a sampler, DX10
   mode, the default state); C is B with Linux's blit's own array mode,
   1D-tiled on both sides (a copy of whole tiles is then a copy of the
   memory: right whatever the tiles' order); D B linear general; E and F
   only one side 1D-tiled (which of the texture's or the target's linear
   mode is wrong), checked against the 8x8 tiles' two orders (Evergreen's
   displayable and thin, 32 bits); G B with the texture's request size of
   Mesa's r600 (word 4's bits 14-15: reserved on Evergreen, if they are,
   harmless). A-G with CB_COLOR0_ATTRIB 0: the 8x8 tiles' order
   displayable.

   Round 30 (the 305U): every linear target wrong alike (A, B, D, F, G: in
   each 8 pixels of a row, 0-1 hold the texels 4-5, 2-5 never written, 6-7
   right), C and E (the target 1D-tiled, displayable) right: the TA reads
   linear memory right, the CB writes it wrong. Mesa sets
   CB_COLOR0_ATTRIB's NON_DISP_TILING_ORDER for every linear render target
   (evergreen_set_color_surface_common: "non_disp_tiling = 1" for
   LINEAR_ALIGNED; _buffer's too); gpud left it 0. So H: B with it; I: H
   and Mesa's other CB words (SIMPLE_FLOAT, DIM 0, CMASK and FMASK at the
   base, FMASK_SLICE the slice); J: H with the target linear general.

   The ladder tries H first: right, then B, I and J once each (one line:
   whether the bit alone is the cause); wrong, A-G as round 29c's, then I
   and J. The engine's copies use the first of H, A, B, D, G, I, J that is
   right (a linear target: displayd's pictures); /etc/drivers/gpu3dvariant
   (a letter) takes one at once, without the ladder. */
struct v3d { char name; int linux_state; unsigned int tex, cb, w4, attrib; int mesa; const char * what; };
static const struct v3d v3ds[] = {
  { 'A', 0, ARRAY_LINEAR_ALIGNED, ARRAY_LINEAR_ALIGNED, 0, 0, 0, "round 29c's: the default state only in the preamble, linear aligned" },
  { 'B', 1, ARRAY_LINEAR_ALIGNED, ARRAY_LINEAR_ALIGNED, 0, 0, 0, "Linux's blit state after CLEAR_STATE, linear aligned" },
  { 'C', 1, ARRAY_1D_TILED_THIN1, ARRAY_1D_TILED_THIN1, 0, 0, 0, "B, texture and target 1D-tiled (Linux's blit exactly)" },
  { 'D', 1, ARRAY_LINEAR_GENERAL, ARRAY_LINEAR_GENERAL, 0, 0, 0, "B, texture and target linear general" },
  { 'E', 1, ARRAY_LINEAR_ALIGNED, ARRAY_1D_TILED_THIN1, 0, 0, 0, "B, the texture linear aligned, the target 1D-tiled" },
  { 'F', 1, ARRAY_1D_TILED_THIN1, ARRAY_LINEAR_ALIGNED, 0, 0, 0, "B, the texture 1D-tiled, the target linear aligned" },
  { 'G', 1, ARRAY_LINEAR_ALIGNED, ARRAY_LINEAR_ALIGNED, 1u << 14, 0, 0, "B, the texture's word 4 REQUEST_SIZE 1 (Mesa's r600 textures)" },
  { 'H', 1, ARRAY_LINEAR_ALIGNED, ARRAY_LINEAR_ALIGNED, 0, CB_ATTRIB_NON_DISP_TILING_ORDER, 0,
    "B, the target's CB_COLOR0_ATTRIB NON_DISP_TILING_ORDER 1 (Mesa's linear render targets)" },
  { 'I', 1, ARRAY_LINEAR_ALIGNED, ARRAY_LINEAR_ALIGNED, 0, CB_ATTRIB_NON_DISP_TILING_ORDER, 1,
    "H and Mesa's other CB words: SIMPLE_FLOAT, DIM 0, CMASK and FMASK at the base, FMASK_SLICE the slice" },
  { 'J', 1, ARRAY_LINEAR_ALIGNED, ARRAY_LINEAR_GENERAL, 0, CB_ATTRIB_NON_DISP_TILING_ORDER, 0,
    "H, the target linear general" },
};
#define NV3D ((int)(sizeof v3ds / sizeof v3ds[0]))
static const struct v3d * v3d_on = &v3ds[7];                     /* (H) */

static const struct v3d * vz(char c)
{
  int i;
  for (i = 0; i < NV3D; i++) if (v3ds[i].name == c) return &v3ds[i];
  return &v3ds[1];
}

/* the 3D engine's state from CLEAR_STATE (under clk) */
static int state_3d(const struct v3d * v)
{
  int i;
  if (need(64 + (unsigned)rsh_default_size) < 0) return -1;
  out(PACKET3(PACKET3_CLEAR_STATE, 0)); out(0);
  if (v->linux_state) {                                         /* (set_default_state, Palm's values) */
    cfg(SQ_DYN_GPR_CNTL_PS_FLUSH_REQ, 0);
    cfg(SQ_LDS_RESOURCE_MGMT, 0x10001000u);
    out(PACKET3(PACKET3_SET_CONFIG_REG, 11));
    out((SQ_CONFIG - CONFIG_REG_START) >> 2);
    out(1u << 1 | 1u << 26 | 2u << 28 | 3u << 30);                /* (EXPORT_SRC_C, VS 1, GS 2, ES 3: no vertex cache) */
    out(93u | 46u << 16 | 4u << 28); out(31u | 31u << 16); out(23u | 23u << 16);
    out(0); out(0);
    out(96u | 16u << 8 | 16u << 16 | 16u << 24); out(16u | 16u << 8);
    out(42u | 42u << 16); out(42u | 42u << 16); out(42u | 42u << 16);
  }
  out(0xc0012800); out(0x80000000u); out(0x80000000u);           /* (CONTEXT_CONTROL) */
  out(0xc0026f00); out(0); out(0); out(0);                         /* (SQ_VTX_BASE_VTX_LOC) */
  if (v->linux_state) { out(0xc0036e00); out(0); out(0x12); out(0); out(0); }   /* (SET_SAMPLER) */
  out(PACKET3(PACKET3_MODE_CONTROL, 0)); out(1);                   /* (DX10/11) */
  if (v->linux_state) for (i = 0; i < rsh_default_size; i++) out(rsh_default_state[i]);
  surface_sync(SYNC_SH_ACTION_ENA, 65536 >> 8, sh.gpu);
  commit();
  tex_mode = v->tex; cb_mode = v->cb; tex_w4 = v->w4; cb_attrib = v->attrib; cb_mesa = v->mesa;
  return 0;
}

/* a pixel's place in a 1D-tiled 32-bit picture (pitch pixels): its 8x8
   tile's, then within it (addrlib's ComputePixelIndexWithinMicroTile:
   displayable x0 x1 y0 x2 y1 y2, thin x0 y0 x1 y1 x2 y2) */
static unsigned int t1d(unsigned int x, unsigned int y, unsigned int pitch, int thin)
{
  unsigned int b[6] = { x & 1, x >> 1 & 1, y & 1, x >> 2 & 1, y >> 1 & 1, y >> 2 & 1 }, p;
  if (thin) p = b[0] | b[2] << 1 | b[1] << 2 | b[4] << 3 | b[3] << 4 | b[5] << 5;
  else p = b[0] | b[1] << 1 | b[2] << 2 | b[3] << 3 | b[4] << 4 | b[5] << 5;
  return ((y / 8) * (pitch / 8) + x / 8) * 64 + p;
}

/* ---- a wrong picture's shape, for the round: which pixels are right,
   which texel each wrong one holds ---- */

#define SH 64                                           /* (the test pictures: 64x64 at most here) */
static struct pv { unsigned int v; unsigned short x, y; } ptab[SH * SH];
static int ptab_n;
static int pv_cmp(const void * a, const void * b)
{
  unsigned int x = ((const struct pv *)a)->v, y = ((const struct pv *)b)->v;
  return x < y ? -1 : x > y;
}
/* the source texel holding v: 0 and where, or -1 */
static int texel_of(unsigned int v, unsigned int * sx, unsigned int * sy)
{
  int lo = 0, hi = ptab_n - 1;
  if (!ptab_n) {
    unsigned int x, y;
    for (y = 0; y < SH; y++) for (x = 0; x < SH; x++) { ptab[ptab_n].v = pat(x, y); ptab[ptab_n].x = (unsigned short)x; ptab[ptab_n].y = (unsigned short)y; ptab_n++; }
    qsort(ptab, (size_t)ptab_n, sizeof ptab[0], pv_cmp);
    hi = ptab_n - 1;
  }
  while (lo <= hi) {
    int m = (lo + hi) / 2;
    if (ptab[m].v == v) { *sx = ptab[m].x; *sy = ptab[m].y; return 0; }
    if (ptab[m].v < v) lo = m + 1; else hi = m - 1;
  }
  return -1;
}

/* (got_px: the picture read back, by its pixels) */

/* got_px (w x h, at most SH) against want: logged as one line, and with
   full the right/wrong map of the first 16 rows and 32 columns, the 8x8
   tiles' right pixels and the first pixels' values. Its wrong pixels */
static unsigned int shape(const char * what, unsigned int w, unsigned int h, unsigned int (*want)(unsigned int, unsigned int),
                          int full)
{
  struct { int dx, dy; unsigned int n; } d[64];
  int nd = 0, i, k;
  unsigned int x, y, bad = 0, zero = 0, moved = 0, swapped = 0, other = 0, fx = 0, fy = 0;
  char line[200];
  for (y = 0; y < h; y++)
    for (x = 0; x < w; x++) {
      unsigned int g = got_px[y * w + x], sx, sy;
      if (g == want(x, y)) continue;
      if (!bad++) { fx = x; fy = y; }
      if (g == 0) { zero++; continue; }
      if (texel_of(g, &sx, &sy) == 0) {
        int dx = (int)sx - (int)x, dy = (int)sy - (int)y;
        moved++;
        for (i = 0; i < nd; i++) if (d[i].dx == dx && d[i].dy == dy) { d[i].n++; break; }
        if (i == nd && nd < 64) { d[nd].dx = dx; d[nd].dy = dy; d[nd].n = 1; nd++; }
        continue;
      }
      {
        unsigned int rb = (g & 0xFF00FF00u) | (g >> 16 & 0xFF) | (g & 0xFF) << 16;
        unsigned int rev = g >> 24 | (g >> 8 & 0xFF00) | (g << 8 & 0xFF0000) | g << 24;
        if (texel_of(rb, &sx, &sy) == 0 || texel_of(rev, &sx, &sy) == 0) swapped++; else other++;
      }
    }
  if (!bad) { rc_say("3D: %s: right\n", what); return 0; }
  /* (the deltas, the commonest first) */
  for (i = 0; i < nd; i++)
    for (k = i + 1; k < nd; k++)
      if (d[k].n > d[i].n) { int tx = d[i].dx, ty = d[i].dy; unsigned int tn = d[i].n; d[i] = d[k]; d[k].dx = tx; d[k].dy = ty; d[k].n = tn; }
  {
    int len = 0;
    line[0] = 0;
    for (i = 0; i < nd && i < 6; i++)
      len += snprintf(line + len, sizeof line - (size_t)len, "%s%c (%+d,%+d) x%u", i ? ", " : "", 'a' + i, d[i].dx, d[i].dy, d[i].n);
    if (nd > 6) snprintf(line + len, sizeof line - (size_t)len, ", %d more offsets", nd - 6);
  }
  rc_say("3D: %s: %u of %u pixels wrong (%u never written, %u another texel's, %u a texel's bytes swapped, %u no texel's), "
         "the first at %u,%u: %08x, not %08x; the texels taken, by offset (source - pixel): %s\n", what, bad, w * h, zero,
         moved, swapped, other, fx, fy, got_px[fy * w + fx], want(fx, fy), nd ? line : "none");
  if (!full) return bad;
  rc_say("3D: %s: the map, rows 0-15, columns 0-31 ('.' right, '0' never written, a-f the offsets above, '+' another offset, "
         "'s' bytes swapped, '?' no texel's):\n", what);
  for (y = 0; y < 16 && y < h; y++) {
    int n = 0;
    for (x = 0; x < 32 && x < w; x++) {
      unsigned int g = got_px[y * w + x], sx, sy;
      char c = '.';
      if (g != want(x, y)) {
        if (g == 0) c = '0';
        else if (texel_of(g, &sx, &sy) == 0) {
          c = '+';
          for (i = 0; i < nd && i < 6; i++) if (d[i].dx == (int)sx - (int)x && d[i].dy == (int)sy - (int)y) { c = (char)('a' + i); break; }
        } else c = '?';
        if (c == '?') {
          unsigned int rb = (g & 0xFF00FF00u) | (g >> 16 & 0xFF) | (g & 0xFF) << 16;
          unsigned int rev = g >> 24 | (g >> 8 & 0xFF00) | (g << 8 & 0xFF0000) | g << 24;
          if (texel_of(rb, &sx, &sy) == 0 || texel_of(rev, &sx, &sy) == 0) c = 's';
        }
      }
      line[n++] = c;
      if ((x & 7) == 7) line[n++] = ' ';
    }
    line[n] = 0;
    rc_say("3D: %s: row %2u: %s\n", what, y, line);
  }
  {
    int len = 0;
    unsigned int tx, ty;
    for (ty = 0; ty < h / 8; ty++) {
      len = 0;
      for (tx = 0; tx < w / 8; tx++) {
        unsigned int r = 0;
        for (y = ty * 8; y < ty * 8 + 8; y++) for (x = tx * 8; x < tx * 8 + 8; x++) r += got_px[y * w + x] == want(x, y);
        len += snprintf(line + len, sizeof line - (size_t)len, " %2u", r);
      }
      rc_say("3D: %s: the 8x8 tiles' right pixels, tile row %u:%s\n", what, ty, line);
    }
  }
  {
    int len = 0;
    for (y = 0; y < 2; y++) {
      len = 0;
      for (x = 0; x < 8; x++) {
        unsigned int g = got_px[y * w + x], sx, sy;
        if (texel_of(g, &sx, &sy) == 0) len += snprintf(line + len, sizeof line - (size_t)len, " %08x(%u,%u)", g, sx, sy);
        else len += snprintf(line + len, sizeof line - (size_t)len, " %08x(-)", g);
      }
      rc_say("3D: %s: row %u's first pixels (and the texel each is):%s\n", what, y, line);
    }
  }
  return bad;
}

/* rung 5's copy under variant v: 64x64 from tv to tv + 64 KB, read back
   (a 1D-tiled side in the tiles' order thin): 0 right, -1 wrong, -2 not
   done (the engine hung) */
static int copy_try(const struct v3d * v, const char * label, int thin, int full)
{
  volatile unsigned int * a = tv.cpu, * b = (volatile unsigned int *)((volatile char *)tv.cpu + 65536);
  struct r3d_surf sa = { tv.gpu, 64, 64, 64 }, sb = { tv.gpu + 65536, 64, 64, 64 };
  unsigned int x, y, s;
  char what[120];
  long long t0;
  int r;
  /* (C: both tiled: a copy of the memory, compared as memory) */
  int memcopy = v->tex == ARRAY_1D_TILED_THIN1 && v->cb == ARRAY_1D_TILED_THIN1;
  pthread_mutex_lock(&clk);
  r = state_3d(v);
  pthread_mutex_unlock(&clk);
  if (r < 0) return -2;
  for (y = 0; y < 64; y++)
    for (x = 0; x < 64; x++) {
      unsigned int at = v->tex == ARRAY_1D_TILED_THIN1 && !memcopy ? t1d(x, y, 64, thin) : y * 64 + x;
      a[at] = pat(x, y); b[y * 64 + x] = 0;
    }
  __sync_synchronize(); (void)a[0]; rc_hdp_flush();
  t0 = rc_now_us();
  if (r3d_blit(&sa, 0, 0, 64, 64, &sb, 0, 0, 64, 64, 0) < 0) return -2;
  s = rcp_fence();
  if (rcp_wait(s, 200000) < 0) return -2;
  t0 = rc_now_us() - t0;
  rc_hdp_flush();
  for (y = 0; y < 64; y++)
    for (x = 0; x < 64; x++)
      got_px[y * 64 + x] = b[v->cb == ARRAY_1D_TILED_THIN1 && !memcopy ? t1d(x, y, 64, thin) : y * 64 + x];
  snprintf(what, sizeof what, "rung 5 [%s]", label);
  r = shape(what, 64, 64, want_copy, full) ? -1 : 0;
  if (r == 0) rc_say("3D: rung 5 [%s] (%s): 64x64 copied in video memory, exact, in %lld us\n", label, v->what, t0);
  return r;
}

int r3d_up(int yuv)
{
  int rung = 4;
  long long t0;
  unsigned int s, i, x, y;
  if (td_on) return yuv && !yuv_on ? -1 : 0;
#define FAIL(...) do { rc_say("3D: " __VA_ARGS__); cp_regs("3D failed"); \
                       snprintf(result + strlen(result), sizeof result - strlen(result), "; the 3D engine: not up (rung %d)", rung); \
                       td_on = yuv_on = 0; return -1; } while (0)
  if (!rcp_live()) FAIL("no CP\n");
  if (!sh.cpu && rc_vram_alloc(65536, 4096, "the shaders", &sh) < 0) FAIL("no video memory\n");
  if (!tv.cpu && rc_vram_alloc(4u << 20, 65536, "the 3D tests (video memory)", &tv) < 0) FAIL("no video memory\n");
  if (!vb.cpu && rc_sys_alloc(VB_SLOTS * 128, "the vertex buffers", &vb) < 0) FAIL("no system memory\n");
  if (!ts.cpu && rc_sys_alloc(1u << 20, "the 3D tests (system memory)", &ts) < 0) FAIL("no system memory\n");
  memset(vb_seq, 0, sizeof vb_seq);
  {                                                       /* (the shaders: VS 0, PS 256, VS6 512, converters from 4096) */
    unsigned int w[64];
    volatile unsigned int * d = sh.cpu;
    int n;
    n = rsh_vs(w, 64); for (i = 0; i < (unsigned)n; i++) d[i] = w[i];
    n = rsh_ps_copy(w, 64); for (i = 0; i < (unsigned)n; i++) d[64 + i] = w[i];
    n = rsh_vs6(w, 64); for (i = 0; i < (unsigned)n; i++) d[128 + i] = w[i];
    __sync_synchronize(); (void)d[0]; rc_hdp_flush();
    vs_gpu = sh.gpu; ps_gpu = sh.gpu + 256; vs6_gpu = sh.gpu + 512;
  }
  td_on = 1;
  /* rung 5: a copy in video memory, texel for texel: the 3D state's
     variants in turn until one is right (round 29c: 1 pixel in 4) */
  rung = 5;
  {
    char word[8], verdict[560];
    const struct v3d * use = NULL;
    int r, i, res[12], vl = 0;              /* (res: A-D, E and F displayable, E and F thin, G, H, I, J) */
    for (i = 0; i < 12; i++) res[i] = 9;
    verdict[0] = 0;
    if (mynos_switch("gpu3dvariant", word, sizeof word) && word[0]) {
      for (i = 0; i < NV3D; i++) if (word[0] == v3ds[i].name) use = &v3ds[i];
      if (!use) FAIL("/etc/drivers/gpu3dvariant: \"%s\" is no variant (A-J)\n", word);
      rc_say("3D: rung 5: variant %c (%s), as /etc/drivers/gpu3dvariant says\n", use->name, use->what);
      r = copy_try(use, (char[2]){ use->name, 0 }, 0, 1);
      if (r == -2) FAIL("rung 5: the copy's fence not reached in 200 ms\n");
      if (r < 0) FAIL("rung 5: the copy is wrong\n");
    } else {
      for (i = 0; i < NV3D; i++) rc_say("3D: rung 5's variant %c: %s\n", v3ds[i].name, v3ds[i].what);
#define TRY(k, c, label, thin, full) do { res[k] = copy_try(vz(c), label, thin, full); \
                                          if (res[k] == -2) FAIL("rung 5 [%s]: the copy's fence not reached in 200 ms\n", label); } while (0)
#define RW(k) (res[k] == 0 ? "right" : "wrong")
      TRY(9, 'H', "H", 0, 1);
      if (res[9] == 0) {
        /* (the others once, a line each: whether the bit alone is the cause) */
        use = vz('H');
        TRY(1, 'B', "B", 0, 0);
        TRY(10, 'I', "I", 0, 0);
        TRY(11, 'J', "J", 0, 0);
        snprintf(verdict, sizeof verdict, "H right: %s; I (Mesa's CB words) %s; J (H linear general) %s",
                 res[1] != 0 ? "B wrong: the CB's linear target needs CB_COLOR0_ATTRIB's NON_DISP_TILING_ORDER (Mesa's)" :
                 "B right too: not the bit (round 30's B was wrong)", RW(10), RW(11));
      } else {
        int again;
        TRY(0, 'A', "A", 0, 1);
        if (res[0] == 0) use = vz('A');
        again = res[0] == 0 ? 0 : copy_try(vz('A'), "A again", 0, 0);
        if (again == -2) FAIL("rung 5 [A again]: the copy's fence not reached in 200 ms\n");
        if (res[0] != 0) {
          TRY(1, 'B', "B", 0, 1);
          if (res[1] == 0) use = vz('B');
          else {
            TRY(2, 'C', "C", 0, 0);
            TRY(3, 'D', "D", 0, 0);
            if (res[3] == 0) use = vz('D');
            TRY(4, 'E', "E, displayable tiles", 0, 0);
            TRY(6, 'E', "E, thin tiles", 1, 0);
            TRY(5, 'F', "F, displayable tiles", 0, 0);
            TRY(7, 'F', "F, thin tiles", 1, 0);
            TRY(8, 'G', "G", 0, 0);
            if (!use && res[8] == 0) use = vz('G');
          }
        }
        TRY(10, 'I', "I", 0, 1);
        if (!use && res[10] == 0) use = vz('I');
        TRY(11, 'J', "J", 0, 0);
        if (!use && res[11] == 0) use = vz('J');
        vl = snprintf(verdict, sizeof verdict, "H wrong; I %s; J %s; A %s", RW(10), RW(11),
                      res[0] == 0 ? "right" : again == 0 ? "wrong, again right (only the first draw wrong)" : "wrong, again wrong");
        if (res[0] != 0 && res[1] == 0) snprintf(verdict + vl, sizeof verdict - (size_t)vl, "; B right: CLEAR_STATE does not give back the "
                                       "preamble's state, Linux's blit state is needed");
        else if (res[0] != 0 && res[2] != 0) snprintf(verdict + vl, sizeof verdict - (size_t)vl, "; B wrong, C (Linux's blit exactly) wrong: "
                                       "not the array modes, the state or the shaders%s%s", res[3] == 0 ? "; D right" : "",
                                       res[8] == 0 ? "; G right" : "");
        else if (res[0] != 0) snprintf(verdict + vl, sizeof verdict - (size_t)vl, "; B wrong, C right: the linear modes; D %s; G %s; E %s; F %s: %s",
                      RW(3), RW(8), res[4] == 0 ? "right (displayable)" : res[6] == 0 ? "right (thin)" : "wrong",
                      res[5] == 0 ? "right (displayable)" : res[7] == 0 ? "right (thin)" : "wrong",
                      (res[4] == 0 || res[6] == 0) && res[5] != 0 && res[7] != 0 ? "the target's (CB's) linear mode is wrong" :
                      (res[5] == 0 || res[7] == 0) && res[4] != 0 && res[6] != 0 ? "the texture's (TA's) linear mode is wrong" :
                      "both sides' linear modes, or the tiles' order unknown");
      }
      rc_say("3D: rung 5's ladder: %s\n", verdict);
#undef RW
#undef TRY
    }
    if (!use) FAIL("rung 5: no variant copies right into linear memory (the ladder above)\n");
    pthread_mutex_lock(&clk);
    r = state_3d(use);
    pthread_mutex_unlock(&clk);
    if (r < 0) FAIL("no room in the ring\n");
    v3d_on = use;
    rc_say("3D: rung 5: the engine's copies with variant %c (%s)\n", use->name, use->what);
  }
  /* rung 6: from system memory, into system memory */
  rung = 6;
  {
    volatile unsigned int * a = ts.cpu, * b = (volatile unsigned int *)((volatile char *)tv.cpu + 131072);
    volatile unsigned int * c = (volatile unsigned int *)((volatile char *)ts.cpu + 65536);
    struct r3d_surf sa = { ts.gpu, 64, 64, 64 }, sb = { tv.gpu + 131072, 64, 64, 64 }, sc = { ts.gpu + 65536, 64, 64, 64 };
    for (y = 0; y < 64; y++) for (x = 0; x < 64; x++) { a[y * 64 + x] = pat(x, y); b[y * 64 + x] = 0; c[y * 64 + x] = 0; }
    __sync_synchronize(); (void)b[0]; rc_hdp_flush();
    if (r3d_blit(&sa, 0, 0, 64, 64, &sb, 0, 0, 64, 64, 0) < 0 || r3d_blit(&sb, 0, 0, 64, 64, &sc, 0, 0, 64, 64, 0) < 0)
      FAIL("rung 6: not asked\n");
    s = rcp_fence();
    if (rcp_wait(s, 200000) < 0) FAIL("rung 6: its fence not reached in 200 ms\n");
    if (compare("rung 6, from system memory", b, 64, 64, 64, want_copy, 0) < 0) FAIL("rung 6: from system memory: wrong\n");
    if (compare("rung 6, into system memory", c, 64, 64, 64, want_copy, 0) < 0) FAIL("rung 6: into system memory: wrong\n");
    rc_say("3D: rung 6: from and into system memory (the GART), exact\n");
  }
  /* rung 7: scaled twice (the nearest texel), blended */
  rung = 7;
  {
    volatile unsigned int * b = (volatile unsigned int *)((volatile char *)tv.cpu + 196608);
    volatile unsigned int * c = (volatile unsigned int *)((volatile char *)tv.cpu + 262144);
    struct r3d_surf sa = { tv.gpu, 64, 64, 64 }, sb = { tv.gpu + 196608, 128, 128, 128 }, sc = { tv.gpu + 262144, 64, 64, 64 };
    for (i = 0; i < 128 * 128; i++) b[i] = 0;
    for (i = 0; i < 64 * 64; i++) c[i] = blend_dst;
    __sync_synchronize(); (void)c[0]; rc_hdp_flush();
    if (r3d_blit(&sa, 0, 0, 64, 64, &sb, 0, 0, 128, 128, 0) < 0 || r3d_blend(&sa, 0, 0, 64, 64, &sc, 0, 0, 0, 128) < 0)
      FAIL("rung 7: not asked\n");
    s = rcp_fence();
    if (rcp_wait(s, 200000) < 0) FAIL("rung 7: its fence not reached in 200 ms\n");
    if (compare("rung 7, scaled", b, 128, 128, 128, want_x2, 0) < 0) FAIL("rung 7: the scaled copy is wrong\n");
    if (compare("rung 7, blended", c, 64, 64, 64, want_blend, 2) < 0) FAIL("rung 7: the blend is wrong\n");
    rc_say("3D: rung 7: scaled twice (exact) and blended at 128/255 (within 2)\n");
  }
  /* the speed: 512x512 (1 MB) copied in video memory, smooth */
  {
    struct r3d_surf src = { tv.gpu, 512, 512, 512 }, dst = { tv.gpu + (2u << 20), 512, 512, 512 };
    long long tc;
    t0 = rc_now_us();
    if (r3d_blit(&src, 0, 0, 512, 512, &dst, 0, 0, 512, 512, 1) < 0) FAIL("the speed test not asked\n");
    s = rcp_fence();
    if (rcp_wait(s, 200000) < 0) FAIL("the speed test's fence not reached\n");
    tc = rc_now_us() - t0;
    rc_say("3D: speed: 512x512 (1 MB) copied in video memory, smooth, in %lld us (%lld MB/s)\n", tc, tc ? 1000000 / tc : 0);
  }
  snprintf(result + strlen(result), sizeof result - strlen(result), "; the 3D engine: up (copies, blits, blends; variant %c)",
           v3d_on->name);
  if (!yuv) return 0;
  /* rung 8: the converter, against the processor's sums: three planes and
     NV12, BT.601 and 709 (studio range), then keyed */
  /* (a converter's failure leaves the 3D engine's copies, blits and blends up) */
#define YFAIL(...) do { rc_say("3D: " __VA_ARGS__); cp_regs("3D converter failed"); \
                        snprintf(result + strlen(result), sizeof result - strlen(result), "; the converter: not up (rung 8)"); \
                        yuv_on = 0; return 0; } while (0)
  rung = 8;
  yuv_on = 1;            /* (r3d_convert takes only a live converter: on for its own test, FAIL turns it off;
                            round 32 on the 305U: "rung 8: not asked", never tried) */
  {
    volatile unsigned char * pic = (volatile unsigned char *)ts.cpu;   /* (64x64: Y 4 KB, Cb, Cr 1 KB each; NV12's CbCr 2 KB) */
    volatile unsigned int * d = (volatile unsigned int *)((volatile char *)tv.cpu + 327680);
    struct r3d_surf sd = { tv.gpu + 327680, 64, 64, 64 };
    struct r3d_yuv p;
    int lay, col;
    for (y = 0; y < 64; y++) for (x = 0; x < 64; x++) pic[y * 64 + x] = (unsigned char)ty(x, y);
    for (y = 0; y < 32; y++) for (x = 0; x < 32; x++) {
      pic[4096 + y * 32 + x] = (unsigned char)tu(x, y);
      pic[5120 + y * 32 + x] = (unsigned char)tvv(x, y);
      pic[8192 + y * 64 + 2 * x] = (unsigned char)tu(x, y);
      pic[8192 + y * 64 + 2 * x + 1] = (unsigned char)tvv(x, y);
    }
    /* (the same planes, rows 256 bytes apart: textures linear aligned, at
       64 KB: Y 16 KB, Cb and Cr 8 KB each, NV12's CbCr 8 KB) */
    for (y = 0; y < 64; y++) for (x = 0; x < 64; x++) pic[65536 + y * 256 + x] = (unsigned char)ty(x, y);
    for (y = 0; y < 32; y++) for (x = 0; x < 32; x++) {
      pic[81920 + y * 256 + x] = (unsigned char)tu(x, y);
      pic[90112 + y * 256 + x] = (unsigned char)tvv(x, y);
      pic[98304 + y * 256 + 2 * x] = (unsigned char)tu(x, y);
      pic[98304 + y * 256 + 2 * x + 1] = (unsigned char)tvv(x, y);
    }
    __sync_synchronize();
    for (lay = 0; lay < 2; lay++)
      for (col = 0; col < 2; col++) {
        int wide;
        for (wide = 0; wide < 2; wide++) {
        memset(&p, 0, sizeof p);
        p.width = 64; p.height = 64; p.nv12 = lay; p.colours = col;
        if (wide) {
          p.plane[0] = ts.gpu + 65536; p.pitch[0] = 256;
          if (lay) { p.plane[1] = ts.gpu + 98304; p.pitch[1] = 256; }
          else { p.plane[1] = ts.gpu + 81920; p.plane[2] = ts.gpu + 90112; p.pitch[1] = p.pitch[2] = 256; }
        } else {
        p.plane[0] = ts.gpu; p.pitch[0] = 64;
        if (lay) { p.plane[1] = ts.gpu + 8192; p.pitch[1] = 64; }
        else { p.plane[1] = ts.gpu + 4096; p.plane[2] = ts.gpu + 5120; p.pitch[1] = p.pitch[2] = 32; }
        }
        for (i = 0; i < 64 * 64; i++) d[i] = 0;
        __sync_synchronize(); (void)d[0]; rc_hdp_flush();
        t0 = rc_now_us();
        if (r3d_convert(&p, 0, 0, 64, 64, &sd, 0, 0, 64, 64, 0, 0, 0, 64, 64, NULL, 0, 0, 0, 0) < 0) YFAIL("rung 8: not asked\n");
        s = rcp_fence();
        if (rcp_wait(s, 200000) < 0) YFAIL("rung 8: its fence not reached in 200 ms\n");
        test_colours = col;
        {
          const char * what = lay ? (col ? "rung 8, NV12, BT.709" : "rung 8, NV12, BT.601") :
                              (col ? "rung 8, three planes, BT.709" : "rung 8, three planes, BT.601");
          /* (the nearest chroma first, then the filter's bilinear one) */
          chroma_bil = 0;
          if (compare(what, d, 64, 64, 64, want_yuv, 3) < 0) {
            chroma_bil = 1;
            if (compare(what, d, 64, 64, 64, want_yuv, 3) < 0) {
              explain(d);
              if (!wide && !tex_no_general) {
                rc_say("3D: rung 8: wrong with the planes' rows %s apart (linear general textures): again 256 bytes apart\n",
                       lay ? "64 bytes" : "64 and 32 bytes");
                continue;
              }
              YFAIL("rung 8: the converter is wrong (%s, %s, rows %s): neither the nearest chroma nor the bilinear one\n",
                    lay ? "NV12" : "three planes", col ? "BT.709" : "BT.601", wide ? "256 bytes apart" : "as given");
            }
          }
        }
        if (wide && !tex_no_general) {
          tex_no_general = 1;
          rc_say("3D: rung 8: right with rows 256 bytes apart, wrong linear general: planes not 256 bytes a row are staged from here on\n");
        }
        rc_say("3D: rung 8: 64x64 %s, %s%s: within 3 of the processor's (%s chroma), in %lld us\n", lay ? "NV12" : "three planes",
               col ? "BT.709" : "BT.601", wide ? " (rows 256 bytes apart)" : tex_no_general ? " (staged)" : "",
               chroma_bil ? "bilinear" : "nearest", rc_now_us() - t0);
        break;
        }
      }
    /* keyed: the under picture in system memory, rows 70 pixels apart
       (staged as displayd's back buffer is) */
    rung = 9;
    {
      volatile unsigned int * u = (volatile unsigned int *)((volatile char *)ts.cpu + 16384);
      struct r3d_surf su = { ts.gpu + 16384, 70, 70, 64 };
      for (y = 0; y < 64; y++) for (x = 0; x < 70; x++) u[y * 70 + x] = x < 64 ? under_px(x, y) : 0x00FF00FFu;
      for (i = 0; i < 64 * 64; i++) d[i] = 0;
      __sync_synchronize(); (void)d[0]; rc_hdp_flush();
      memset(&p, 0, sizeof p);
      p.width = 64; p.height = 64; p.colours = 0;
      p.plane[0] = ts.gpu; p.pitch[0] = 64; p.plane[1] = ts.gpu + 4096; p.plane[2] = ts.gpu + 5120; p.pitch[1] = p.pitch[2] = 32;
      if (r3d_convert(&p, 0, 0, 64, 64, &sd, 0, 0, 64, 64, 0, 0, 0, 64, 64, &su, 0, 0, 1, HOLE_KEY) < 0) YFAIL("rung 9: not asked\n");
      s = rcp_fence();
      if (rcp_wait(s, 200000) < 0) YFAIL("rung 9: its fence not reached in 200 ms\n");
      test_colours = 0;
      if (compare("rung 9, keyed", d, 64, 64, 64, want_keyed, 3) < 0) YFAIL("rung 9: the keyed converter is wrong\n");
      rc_say("3D: rung 9: keyed (the under picture staged, its holes the video's): right\n");
    }
    /* the speed: 640x360 (three planes) to 1280x720, smooth */
    {
      struct r3d_surf big = { tv.gpu + (1u << 20), 1280, 1280, 720 };
      long long tc;
      memset(&p, 0, sizeof p);
      p.width = 64; p.height = 64; p.plane[0] = ts.gpu; p.pitch[0] = 64; p.plane[1] = ts.gpu + 4096;
      p.plane[2] = ts.gpu + 5120; p.pitch[1] = p.pitch[2] = 32;
      if (tv.bytes < (1u << 20) + 1280u * 720 * 4) big.height = 400;
      t0 = rc_now_us();
      if (r3d_convert(&p, 0, 0, 64, 64, &big, 0, 0, 1280, (int)big.height, 1, 0, 0, 1280, (int)big.height, NULL, 0, 0, 0, 0) < 0) YFAIL("the speed test not asked\n");
      s = rcp_fence();
      if (rcp_wait(s, 200000) < 0) YFAIL("the speed test's fence not reached\n");
      tc = rc_now_us() - t0;
      rc_say("3D: speed: a picture converted and scaled to 1280x%u in %lld us\n", big.height, tc);
    }
  }
  yuv_on = 1;
  snprintf(result + strlen(result), sizeof result - strlen(result), ", the converter (YUV to RGB, scaled, keyed)");
  return 0;
#undef FAIL
}
