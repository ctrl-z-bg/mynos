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
 * radeon_uvd.c: a Radeon Palm's UVD 2.2 (mynos-rawl.2) as gpud's module
 * (rc_module_uvd, radeon_core.h; its switch /etc/drivers/uvd, cycled by
 * gpud again): H.264 (Baseline, Main, High; 8 bits, 4:2:0, progressive)
 * decoded for decode/1, mediad its client (doc/decisions/media.md,
 * choice 11). No AMD documentation: Linux's radeon (MIT; drivers/gpu/drm/
 * radeon: radeon_uvd.c, uvd_v1_0.c, uvd_v2_2.c, evergreen.c's
 * sumo_set_uvd_clocks and evergreen_gpu_init, r600d.h's and rv770d.h's
 * registers) for the hardware's side, Mesa's (MIT; src/gallium/drivers/
 * r600/radeon_uvd.c and r600_uvd.c, frontends/va/picture_h264.c) for the
 * messages: Mesa's legacy path (r600: the addresses in the commands as
 * the kernel's radeon_uvd_cs_reloc patches them in).
 *
 * The steps, as Linux on Palm does them:
 *  - its memory (the core's: video memory, and system pages in the
 *    GART for the bitstream and the picture, which the processor then reads
 *    cached): the VCPU's (the firmware, radeon/SUMO_uvd.bin,
 *    then 200 KB of stack, 256 KB of heap, 10 sessions of 50 KB; the
 *    fence after the firmware), the ring (4 KB), the indirect buffers, the
 *    messages with their feedback (in the VCPU's 256 MB segment), and a
 *    session's: its DPB (17 frames, the firmware's own references: Mesa's
 *    legacy calc_dpb_size), its bitstream, the picture it writes (NV12,
 *    linear);
 *  - its clocks: Linux raises VCLK and DCLK to 533 and 400 MHz while it
 *    boots the VCPU (radeon_set_uvd_clocks, sumo_set_uvd_clocks on Palm:
 *    a divider in CG_VCLK_CNTL and CG_DCLK_CNTL from AtomBIOS's
 *    ComputeMemoryEnginePLL, the DFS's post divider, then CG_*_STATUS's
 *    bit 0 waited for). MyNOS runs no AtomBIOS: the clocks are kept as
 *    the firmware left them (logged), or set from /etc/drivers/uvdclk's
 *    dividers, read off a Linux on the same machine (see uvdclk below);
 *  - uvd_v2_2_resume: the VCPU's cache windows (rv770d.h's offsets), the
 *    address extensions (bits 28-31, 32-39), the chip's id (Palm's,
 *    0x0100000e); uvd_v1_0_start: clock gating off, the block reset and
 *    let go in order, its memory interface set, the VCPU booted
 *    (UVD_STATUS bit 1, up to 1 s, three tries), the ring (RBC) set;
 *  - the ring tested (UVD_CONTEXT_ID written through it), its semaphore
 *    timeouts (uvd_v1_0_init), a create and a destroy message with a
 *    fence (uvd_v1_0_ib_test);
 *  - a session: a create message; each access unit parsed (h264parse.c:
 *    the SPS, PPS, slice header, picture order count, the reference
 *    frames), its slices (start codes and all) the bitstream, a decode
 *    message (ruvd_h264 as Mesa's get_h264_msg fills it), the commands
 *    (message, DPB, bitstream, target, feedback, ENGINE_CNTL) in an
 *    indirect buffer, a fence after it, waited for (500 ms at most); the
 *    picture copied into a slot of the client's ring (NV12, cropped),
 *    held until its turn in display order (the stream's
 *    max_num_reorder_frames, else its level's DPB), out at an IDR or an
 *    mmco5 and at the stream's end; a destroy message at its end.
 *
 * Bounded waits everywhere: a UVD that does not answer makes the request
 * an error (mediad decodes in software from there) and the UVD is reset
 * at the next session. Every register written is logged with what it
 * held, and given back at the module's down (rc_wreg_restore).
 *
 * Switches (/etc/drivers): uvd (the module up, at gpud's start or at
 * gpud again), uvdregs (the probe reads the UVD's own
 * registers too), uvdclk (VCLK:DCLK dividers, CG_VCLK_CNTL's and
 * CG_DCLK_CNTL's bits 0-6 as Linux leaves them while it decodes, e.g.
 * "uvdclk" holding "12:14"; optionally :VMHZ:DMHZ for CG_SCRATCH1),
 * uvdnoibtest (no create/destroy test at the start).
 */

#ifndef MEDIA_PATENTED
#define MEDIA_PATENTED 1              /* (gpud's Makefile does not say: MyNOS's default) */
#endif
#if MEDIA_PATENTED                    /* (H.264 only: no module without it, media.md's choice 9) */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <pthread.h>
#include <mynos.h>
#include "radeon_core.h"
#include "radeon_uvd_msg.h"
#include "../media/decode1.h"
#include "../media/h264parse.h"
/* (services/media's parser and decode/1's service side, built into this
   module: gpud's Makefile links its own directory's radeon_*.c) */
#include "../media/h264parse.c"
#ifndef UVD_SIM
#include "../media/decode1srv.c"
#endif

/* ---- the core (radeon_core.h), as this module uses it ---- */

#define gpu_rd rc_rreg
#define gpu_now_us rc_now_us
#define gpu_hdp_flush rc_hdp_flush
#define gpu_log(...) rc_say("uvd: " __VA_ARGS__)

/* a delay never shorter than ms (1 ms ticks: mynos-7pzz) */
static void gpu_delay_ms(unsigned int ms)
{
  long long end = rc_now_us() + (long long)ms * 1000;
  if (ms >= 2) mynos_sleep((unsigned long)(ms - 1) * 1000);
  while (rc_now_us() < end) rc_udelay(50);
}

/* memory: the GPU's (video memory), or system pages in the GART (cached
   here: the bitstream, the decoded picture) */
#define GPU_VRAM 1
#define GPU_GART 2
struct gpu_bo { void * cpu; uint64_t gpu; size_t size; int sys, own; struct rc_mem m; };

static int gpu_alloc(size_t size, int domain, const char * who, struct gpu_bo * bo)
{
  memset(bo, 0, sizeof *bo);
  if (domain == GPU_GART ? rc_sys_alloc(size, who, &bo->m) : rc_vram_alloc(size, 4096, who, &bo->m)) return -1;
  bo->cpu = (void *)bo->m.cpu;
  bo->gpu = bo->m.gpu;
  bo->size = bo->m.bytes;
  bo->sys = domain == GPU_GART;
  bo->own = 1;
  if (!bo->sys) memset(bo->cpu, 0, bo->size);       /* (rc_sys_alloc's are zeroed) */
  /* (the UVD takes no buffer across a 256 MB boundary: radeon_uvd_cs_reloc) */
  if ((bo->gpu >> 28) != ((bo->gpu + bo->size - 1) >> 28)) {
    gpu_log("memory: %s's %zu bytes at %llx across a 256 MB boundary\n", who, bo->size, (unsigned long long)bo->gpu);
    if (bo->sys) rc_sys_free(&bo->m); else rc_vram_free(&bo->m);
    memset(bo, 0, sizeof *bo);
    return -1;
  }
  return 0;
}

/* a part of another (not freed alone) */
static void gpu_part(struct gpu_bo * of, size_t at, size_t size, struct gpu_bo * bo)
{
  memset(bo, 0, sizeof *bo);
  bo->cpu = (unsigned char *)of->cpu + at;
  bo->gpu = of->gpu + at;
  bo->size = size;
}

static void gpu_free(struct gpu_bo * bo)
{
  if (bo->own) { if (bo->sys) rc_sys_free(&bo->m); else rc_vram_free(&bo->m); }
  memset(bo, 0, sizeof *bo);
}

static const char * gpu_name(void)
{
  switch (rc_info()->device) {
  case 0x9802: case 0x9803: case 0x9804: case 0x9805: return "Radeon HD 6310/6250 (Palm)";
  case 0x9806: return "Radeon HD 6320 (Palm)";
  case 0x9807: return "Radeon HD 6290 (Palm)";
  default: return "Radeon HD 7340/7310 (Palm)";
  }
}

/* ---- registers (r600d.h, rv770d.h, evergreend.h, sumod.h) ---- */

#define SRBM_STATUS               0x0E50
#define SRBM_SOFT_RESET           0x0E60
#define   SOFT_RESET_UVD          (1u << 18)
#define SRBM_STATUS2              0x0EC4
#define CG_DCLK_CNTL              0x0610
#define CG_DCLK_STATUS            0x0614
#define CG_VCLK_CNTL              0x0618
#define CG_VCLK_STATUS            0x061C
#define   DCLK_DIVIDER_MASK       0x7Fu
#define   DCLK_DIR_CNTL_EN        (1u << 8)
#define   DCLK_STATUS             (1u << 0)
#define CG_SCRATCH1               0x0820
#define MC_VM_FB_LOCATION         0x2024
#define MC_VM_AGP_TOP             0x2028
#define MC_VM_AGP_BOT             0x202C
#define MC_VM_SYSTEM_APERTURE_LOW_ADDR 0x2034
#define MC_VM_SYSTEM_APERTURE_HIGH_ADDR 0x2038
#define VM_CONTEXT0_CNTL          0x1410
#define FUS_MC_ARB_RAMCFG         0x2768
#define GB_ADDR_CONFIG            0x98F8
#define CEDAR_GB_ADDR_CONFIG_GOLDEN 0x02010001u   /* (Palm's, evergreen_gpu_init) */

#define UVD_GPCOM_VCPU_CMD        0xEF0C
#define UVD_GPCOM_VCPU_DATA0      0xEF10
#define UVD_GPCOM_VCPU_DATA1      0xEF14
#define UVD_ENGINE_CNTL           0xEF18
#define UVD_UDEC_ADDR_CONFIG      0xEF4C
#define UVD_UDEC_DB_ADDR_CONFIG   0xEF50
#define UVD_UDEC_DBW_ADDR_CONFIG  0xEF54
#define UVD_NO_OP                 0xEFFC
#define UVD_SEMA_CNTL             0xF400
#define UVD_RB_ARB_CTRL           0xF480
#define UVD_LMI_EXT40_ADDR        0xF498
#define UVD_CGC_GATE              0xF4A8
#define UVD_VCPU_CHIP_ID          0xF4D4          /* (rv770d.h: UVD 2.2's) */
#define UVD_VCPU_CACHE_OFFSET0    0xF4D8
#define UVD_VCPU_CACHE_SIZE0      0xF4DC
#define UVD_VCPU_CACHE_OFFSET1    0xF4E0
#define UVD_VCPU_CACHE_SIZE1      0xF4E4
#define UVD_VCPU_CACHE_OFFSET2    0xF4E8
#define UVD_VCPU_CACHE_SIZE2      0xF4EC
#define UVD_LMI_CTRL2             0xF4F4
#define UVD_MASTINT_EN            0xF500
#define UVD_LMI_ADDR_EXT          0xF594
#define UVD_LMI_CTRL              0xF598
#define UVD_LMI_SWAP_CNTL         0xF5B4
#define UVD_MP_SWAP_CNTL          0xF5BC
#define UVD_MPC_SET_MUXA0         0xF5E4
#define UVD_MPC_SET_MUXA1         0xF5E8
#define UVD_MPC_SET_MUXB0         0xF5EC
#define UVD_MPC_SET_MUXB1         0xF5F0
#define UVD_MPC_SET_MUX           0xF5F4
#define UVD_MPC_SET_ALU           0xF5F8
#define UVD_VCPU_CNTL             0xF660
#define UVD_SOFT_RESET            0xF680
#define   RBC_SOFT_RESET          (1u << 0)
#define   LBSI_SOFT_RESET         (1u << 1)
#define   LMI_SOFT_RESET          (1u << 2)
#define   VCPU_SOFT_RESET         (1u << 3)
#define   CSM_SOFT_RESET          (1u << 5)
#define   CXW_SOFT_RESET          (1u << 6)
#define   TAP_SOFT_RESET          (1u << 7)
#define   LMI_UMC_SOFT_RESET      (1u << 13)
#define UVD_RBC_IB_BASE           0xF684
#define UVD_RBC_IB_SIZE           0xF688
#define UVD_RBC_RB_BASE           0xF68C
#define UVD_RBC_RB_RPTR           0xF690
#define UVD_RBC_RB_WPTR           0xF694
#define UVD_RBC_RB_WPTR_CNTL      0xF698
#define UVD_RBC_RB_CNTL           0xF6A4
#define UVD_STATUS                0xF6BC
#define UVD_SEMA_TIMEOUT_STATUS   0xF6C0
#define UVD_SEMA_WAIT_INCOMPLETE_TIMEOUT_CNTL 0xF6C4
#define UVD_SEMA_WAIT_FAULT_TIMEOUT_CNTL 0xF6C8
#define UVD_SEMA_SIGNAL_INCOMPLETE_TIMEOUT_CNTL 0xF6CC
#define UVD_CONTEXT_ID            0xF6F4

#define PACKET0(reg, n)  ((((reg) >> 2) & 0xFFFFu) | ((unsigned)(n) & 0x3FFFu) << 16)
#define PACKET2          0x80000000u

/* sizes (radeon.h, Mesa's radeon_uvd.c) */
#define STACK_SIZE   (200 * 1024)
#define HEAP_SIZE    (256 * 1024)
#define SESSION_SIZE (50 * 1024)
#define HANDLES      10
#define RING_BYTES   4096
#define RING_DW      (RING_BYTES / 4)
#define IBS          8
#define IB_BYTES     256
#define MSGS         4
#define FB_OFFSET    0x1000
#define FB_SIZE      2048
#define FENCE_MS     500
#define MAX_W        2048
#define MAX_H        1152
#define CHIP_ID_PALM 0x0100000Eu

/* ---- state ---- */

static int started, broken, touched, start_failed, enabled;  /* (touched: the UVD's own registers written: its block clocked) */
static long long idle_since;
/* one at a time: decode/1's session thread, gpud's up and down, the idle stop */
static pthread_mutex_t uvd_mx = PTHREAD_MUTEX_INITIALIZER;
static struct gpu_bo block, vcpu, ring_bo, ib_bo, msg_bo[MSGS];
static size_t fw_size;
static volatile uint32_t * ring, * fence;
static uint64_t fence_gpu;
static unsigned int wptr, seq, next_ib, next_msg;
static char status_line[200] = "not started";

/* the registers written, with what they held (given back at the module's down) */
#define KEPT 64
static struct { uint32_t reg, was; const char * name; } kept[KEPT];
static int nkept, nwrites;

static uint32_t rd(uint32_t r) { return gpu_rd(r); }

static void keep(const char * name, uint32_t r)
{
  int i;
  for (i = 0; i < nkept; i++) if (kept[i].reg == r) return;
  if (nkept < KEPT) { kept[nkept].reg = r; kept[nkept].was = rd(r); kept[nkept].name = name; nkept++; }
}

/* a register written (the core logs it, with what it held; it is given
   back at the module's down as well as at gpud's end) */
static void w(const char * name, uint32_t r, uint32_t v)
{
  keep(name, r);
  rc_wreg(r, v);
  nwrites++;
}

/* WREG32_P: mask's bits kept */
static void wp(const char * name, uint32_t r, uint32_t v, uint32_t mask)
{
  w(name, r, (rd(r) & mask) | (v & ~mask));
}

#define W(r, v) w(#r, r, v)
#define WP(r, v, m) wp(#r, r, v, m)

static void state(const char * when)
{
  gpu_log("%s: UVD_STATUS %08x, UVD_SOFT_RESET %08x, UVD_VCPU_CNTL %08x, RB_CNTL %08x, RPTR %08x, WPTR %08x, "
          "CONTEXT_ID %08x, LMI_CTRL2 %08x, SRBM_STATUS %08x, SRBM_STATUS2 %08x, fence %08x (asked %08x)\n", when,
          rd(UVD_STATUS), rd(UVD_SOFT_RESET), rd(UVD_VCPU_CNTL), rd(UVD_RBC_RB_CNTL), rd(UVD_RBC_RB_RPTR),
          rd(UVD_RBC_RB_WPTR), rd(UVD_CONTEXT_ID), rd(UVD_LMI_CTRL2), rd(SRBM_STATUS), rd(SRBM_STATUS2),
          fence ? *fence : 0, seq);
}

/* ---- the probe ---- */

static int uvd_probe(void)
{
  if (strcmp(rc_info()->family, "PALM")) { gpu_log("probe: 1002:%04x: not a Palm, no UVD 2.2 of this module's\n", rc_info()->device); return -1; }
  gpu_log("probe: %s, UVD 2.2 (Linux: uvd_v2_2, firmware radeon/SUMO_uvd.bin, chip id %08x)\n", gpu_name(), CHIP_ID_PALM);
  gpu_log("probe: clocks: CG_VCLK_CNTL %08x, CG_VCLK_STATUS %08x, CG_DCLK_CNTL %08x, CG_DCLK_STATUS %08x, "
          "CG_SCRATCH1 %08x (Linux's VCLK and DCLK in MHz: %u, %u)\n", rd(CG_VCLK_CNTL), rd(CG_VCLK_STATUS),
          rd(CG_DCLK_CNTL), rd(CG_DCLK_STATUS), rd(CG_SCRATCH1), rd(CG_SCRATCH1) & 0xFFFF, rd(CG_SCRATCH1) >> 16);
  gpu_log("probe: SRBM_STATUS %08x, SRBM_STATUS2 %08x, SRBM_SOFT_RESET %08x (UVD %s), MC_VM_FB_LOCATION %08x, "
          "MC_VM_AGP_TOP/BOT %08x %08x, MC_VM_SYSTEM_APERTURE %08x-%08x, VM_CONTEXT0_CNTL %08x, FUS_MC_ARB_RAMCFG %08x, "
          "GB_ADDR_CONFIG %08x\n", rd(SRBM_STATUS), rd(SRBM_STATUS2), rd(SRBM_SOFT_RESET),
          rd(SRBM_SOFT_RESET) & SOFT_RESET_UVD ? "in reset" : "out of reset", rd(MC_VM_FB_LOCATION), rd(MC_VM_AGP_TOP),
          rd(MC_VM_AGP_BOT), rd(MC_VM_SYSTEM_APERTURE_LOW_ADDR), rd(MC_VM_SYSTEM_APERTURE_HIGH_ADDR), rd(VM_CONTEXT0_CNTL),
          rd(FUS_MC_ARB_RAMCFG), rd(GB_ADDR_CONFIG));
  if (mynos_switch("uvdregs", NULL, 0)) {
    static const struct { const char * n; uint32_t r; } regs[] = {
      { "UVD_STATUS", UVD_STATUS }, { "UVD_SOFT_RESET", UVD_SOFT_RESET }, { "UVD_VCPU_CNTL", UVD_VCPU_CNTL },
      { "UVD_CGC_GATE", UVD_CGC_GATE }, { "UVD_LMI_CTRL", UVD_LMI_CTRL }, { "UVD_LMI_CTRL2", UVD_LMI_CTRL2 },
      { "UVD_MASTINT_EN", UVD_MASTINT_EN }, { "UVD_RB_ARB_CTRL", UVD_RB_ARB_CTRL }, { "UVD_RBC_RB_CNTL", UVD_RBC_RB_CNTL },
      { "UVD_RBC_RB_BASE", UVD_RBC_RB_BASE }, { "UVD_RBC_RB_RPTR", UVD_RBC_RB_RPTR }, { "UVD_RBC_RB_WPTR", UVD_RBC_RB_WPTR },
      { "UVD_CONTEXT_ID", UVD_CONTEXT_ID }, { "UVD_LMI_EXT40_ADDR", UVD_LMI_EXT40_ADDR }, { "UVD_LMI_ADDR_EXT", UVD_LMI_ADDR_EXT },
      { "UVD_VCPU_CHIP_ID", UVD_VCPU_CHIP_ID }, { "UVD_VCPU_CACHE_OFFSET0", UVD_VCPU_CACHE_OFFSET0 },
      { "UVD_VCPU_CACHE_SIZE0", UVD_VCPU_CACHE_SIZE0 }, { "UVD_UDEC_ADDR_CONFIG", UVD_UDEC_ADDR_CONFIG },
      { "UVD_SEMA_CNTL", UVD_SEMA_CNTL } };
    char line[1200];
    size_t i, at = 0;
    for (i = 0; i < sizeof regs / sizeof regs[0]; i++)
      at += (size_t)snprintf(line + at, sizeof line - at, "%s %s %08x", i ? "," : "", regs[i].n, rd(regs[i].r));
    gpu_log("probe: the UVD's registers (uvdregs):%s\n", line);
  }
  return 0;
}

/* ---- the clocks (sumo_set_uvd_clocks's registers) ---- */

/* a divider set (sumo_set_uvd_clock), its status waited for (1 s): 0, or -1 */
static int set_clock(const char * name, uint32_t cntl, uint32_t status, uint32_t div)
{
  int i;
  wp(name, cntl, div & DCLK_DIVIDER_MASK, ~(DCLK_DIR_CNTL_EN | DCLK_DIVIDER_MASK));
  for (i = 0; i < 100; i++) {
    if (rd(status) & DCLK_STATUS) return 0;
    gpu_delay_ms(10);
  }
  gpu_log("clocks: %s's status (%05x) not set in 1 s: %08x\n", name, status, rd(status));
  return -1;
}

static int clocks_up(void)
{
  char word[64];
  unsigned int v, d, vm = 0, dm = 0;
  const char * sw = mynos_switch("uvdclk", word, sizeof word);
  if (!sw || !word[0] || !strcmp(word, "keep")) {
    gpu_log("clocks: kept as the firmware left them (CG_VCLK_CNTL %08x, CG_DCLK_CNTL %08x, status %08x %08x; "
            "Linux sets 533 and 400 MHz here through AtomBIOS, which MyNOS does not run: /etc/drivers/uvdclk V:D sets "
            "dividers)\n", rd(CG_VCLK_CNTL), rd(CG_DCLK_CNTL), rd(CG_VCLK_STATUS), rd(CG_DCLK_STATUS));
    return 0;
  }
  if (sscanf(word, "%i:%i:%u:%u", &v, &d, &vm, &dm) < 2 || v > 0x7F || d > 0x7F) {
    gpu_log("clocks: uvdclk \"%s\": not V:D (two dividers, 0 to 127): kept\n", word);
    return 0;
  }
  gpu_log("clocks: uvdclk: VCLK divider %u, DCLK divider %u%s\n", v, d, vm ? ", CG_SCRATCH1 too" : "");
  rc_lock();                                        /* (the clocks: the core's too) */
  if (set_clock("CG_VCLK_CNTL", CG_VCLK_CNTL, CG_VCLK_STATUS, v) < 0 ||
      set_clock("CG_DCLK_CNTL", CG_DCLK_CNTL, CG_DCLK_STATUS, d) < 0) { rc_unlock(); return -1; }
  if (vm && dm) W(CG_SCRATCH1, (vm & 0xFFFF) | (dm & 0xFFFF) << 16);
  rc_unlock();
  return 0;
}

/* ---- the ring, indirect buffers, fences ---- */

static void put(uint32_t v) { ring[wptr % RING_DW] = v; wptr++; }
static void put_reg(uint32_t reg, uint32_t v) { put(PACKET0(reg, 0)); put(v); }

/* room for n dwords (the RBC's read pointer behind), within ms: 0, or -1 */
static int room(unsigned int n, int ms)
{
  long long until = gpu_now_us() + (long long)ms * 1000;
  for (;;) {
    unsigned int r = rd(UVD_RBC_RB_RPTR) % RING_DW, used = (wptr - r) % RING_DW;
    if (RING_DW - 1 - used >= n + 16) return 0;
    if (gpu_now_us() > until) return -1;
    mynos_sleep(1000);
  }
}

/* the new dwords handed to the RBC, padded to 16 with no-ops (the ring's
   alignment) */
static void commit(void)
{
  while (wptr % 16) put_reg(UVD_NO_OP, 0);
  gpu_hdp_flush();
  rc_wreg_hot(UVD_RBC_RB_WPTR, wptr % RING_DW);
}

/* uvd_v2_2_fence_emit */
static void fence_emit(void)
{
  seq++;
  put_reg(UVD_CONTEXT_ID, seq);
  put_reg(UVD_GPCOM_VCPU_DATA0, (uint32_t)fence_gpu);
  put_reg(UVD_GPCOM_VCPU_DATA1, (uint32_t)(fence_gpu >> 32) & 0xFF);
  put_reg(UVD_GPCOM_VCPU_CMD, 0);
  put_reg(UVD_GPCOM_VCPU_DATA0, 0);
  put_reg(UVD_GPCOM_VCPU_DATA1, 0);
  put_reg(UVD_GPCOM_VCPU_CMD, 2);
}

/* the last fence reached within ms: 0, or -1 */
static int fence_wait(int ms) { return rc_wait_mem(fence, seq, (unsigned int)ms * 1000); }

/* an indirect buffer's commands */
struct ib { uint32_t * p; uint64_t gpu; unsigned int n; };

static void ib_begin(struct ib * b)
{
  b->p = (uint32_t *)((unsigned char *)ib_bo.cpu + (size_t)next_ib * IB_BYTES);
  b->gpu = ib_bo.gpu + (uint64_t)next_ib * IB_BYTES;
  b->n = 0;
  next_ib = (next_ib + 1) % IBS;
}

static void ib_reg(struct ib * b, uint32_t reg, uint32_t v) { b->p[b->n++] = PACKET0(reg, 0); b->p[b->n++] = v; }

/* a buffer given to the VCPU (Mesa's send_cmd, as the kernel patches it) */
static void ib_cmd(struct ib * b, uint32_t cmd, uint64_t addr)
{
  ib_reg(b, UVD_GPCOM_VCPU_DATA0, (uint32_t)addr);
  ib_reg(b, UVD_GPCOM_VCPU_DATA1, (uint32_t)(addr >> 32));
  ib_reg(b, UVD_GPCOM_VCPU_CMD, cmd << 1);
}

/* the buffer run (uvd_v1_0_ib_execute), a fence after it, waited for:
   0, or -1 (the UVD hung: broken) */
static int ib_run(struct ib * b, const char * what)
{
  while (b->n % 16) b->p[b->n++] = PACKET2;          /* (type 2 no-ops: a length of 16 dwords' multiple) */
  if (room(48, 200) < 0) { state("no room in the ring"); broken = 1; return -1; }
  put_reg(UVD_RBC_IB_BASE, (uint32_t)b->gpu);
  put_reg(UVD_RBC_IB_SIZE, b->n);
  fence_emit();
  commit();
  if (fence_wait(FENCE_MS) < 0) {
    char when[80];
    snprintf(when, sizeof when, "%s: no fence in %d ms", what, FENCE_MS);
    state(when);
    broken = 1;
    return -1;
  }
  return 0;
}

/* a message buffer (the VCPU's segment: Linux's radeon_uvd_cs_reloc) */
static struct ruvd_msg * msg_next(uint64_t * gpu_addr, uint32_t ** fb)
{
  struct gpu_bo * m = &msg_bo[next_msg];
  next_msg = (next_msg + 1) % MSGS;
  memset(m->cpu, 0, FB_OFFSET + FB_SIZE);
  *gpu_addr = m->gpu;
  if (fb) *fb = (uint32_t *)((unsigned char *)m->cpu + FB_OFFSET);
  return m->cpu;
}

/* a message alone (create, destroy): 0, or -1 */
static int send_msg(uint64_t addr, const char * what)
{
  struct ib b;
  gpu_hdp_flush();
  ib_begin(&b);
  ib_cmd(&b, RUVD_CMD_MSG_BUFFER, addr);
  return ib_run(&b, what);
}

static int create_msg(uint32_t handle, int w, int h, uint32_t dpb_size)
{
  uint64_t a;
  struct ruvd_msg * m = msg_next(&a, NULL);
  m->size = sizeof *m;
  m->msg_type = RUVD_MSG_CREATE;
  m->stream_handle = handle;
  m->body.create.stream_type = RUVD_CODEC_H264;
  m->body.create.width_in_samples = (uint32_t)w;
  m->body.create.height_in_samples = (uint32_t)h;
  m->body.create.dpb_size = dpb_size;
  return send_msg(a, "create");
}

static int destroy_msg(uint32_t handle)
{
  uint64_t a;
  struct ruvd_msg * m = msg_next(&a, NULL);
  m->size = sizeof *m;
  m->msg_type = RUVD_MSG_DESTROY;
  m->stream_handle = handle;
  return send_msg(a, "destroy");
}

/* ---- start, stop ---- */

static void free_all(void)
{
  int i;
  gpu_free(&block);                                 /* (the others its parts) */
  memset(&vcpu, 0, sizeof vcpu);
  memset(&ring_bo, 0, sizeof ring_bo);
  memset(&ib_bo, 0, sizeof ib_bo);
  for (i = 0; i < MSGS; i++) memset(&msg_bo[i], 0, sizeof msg_bo[i]);
  ring = fence = NULL;
}

/* uvd_v1_0_stop */
static void vcpu_stop(void)
{
  W(UVD_RBC_RB_CNTL, 0x11010101);
  WP(UVD_LMI_CTRL2, 1u << 8, ~(1u << 8));
  WP(UVD_RB_ARB_CTRL, 1u << 3, ~(1u << 3));
  gpu_delay_ms(1);
  W(UVD_SOFT_RESET, VCPU_SOFT_RESET);
  gpu_delay_ms(5);
  W(UVD_VCPU_CNTL, 0);
  WP(UVD_LMI_CTRL2, 0, ~(1u << 8));
  WP(UVD_RB_ARB_CTRL, 0, ~(1u << 3));
}

static void stop_locked(void)
{
  int i;
  if (!nkept && !started) { free_all(); return; }
  if (started && touched) {                         /* (Linux: MMIO only once the block is clocked) */
    vcpu_stop();
    gpu_log("stop: the VCPU in reset, its clock off\n");
  }
  /* every register as found, the last written first (the clocks among
     them; SRBM_SOFT_RESET's other bits are the core's: under its lock) */
  rc_lock();
  for (i = nkept - 1; i >= 0; i--) rc_wreg_restore(kept[i].reg);
  rc_unlock();
  gpu_log("stop: %d registers given back as found\n", nkept);
  nkept = 0;
  nwrites = 0;
  free_all();
  started = 0;
  touched = 0;
  broken = 0;
  snprintf(status_line, sizeof status_line, "stopped (its registers and clocks as found)");
}


#define FAIL(...) do { gpu_log("start: " __VA_ARGS__); snprintf(status_line, sizeof status_line, "start failed: see gpud.txt"); \
                       stop_locked(); start_failed = 1; return -1; } while (0)

static int start_locked(void)
{
  void * fw = NULL;
  size_t vcpu_size, i;
  uint64_t seg_lo, seg_hi, a;
  uint32_t size, gb;
  int k, r = -1;
  long long t0 = gpu_now_us();
  if (started) return broken ? -1 : 0;
  gpu_log("start: %s's UVD (uvd_v2_2_resume, uvd_v1_0_start and init)\n", gpu_name());
  {
    long n = rc_firmware("SUMO_uvd.bin", &fw);
    if (n < 0) FAIL("no firmware (/usr/local/firmware/radeon/SUMO_uvd.bin): not started\n");
    fw_size = (size_t)n;
  }
  if (fw_size < 1024 || fw_size > (1u << 20)) { free(fw); FAIL("a firmware of %zu bytes: not SUMO_uvd.bin's\n", fw_size); }
  /* one piece of video memory: the VCPU's (radeon_uvd_init: the firmware
     + 8, stack, heap, sessions; the fence after the firmware), then the
     messages and their feedback (in the VCPU's 256 MB segment: Linux
     refuses them out of it), the ring and the indirect buffers (in its 4
     GB: one 40-bit extension for the RBC) */
  vcpu_size = ((fw_size + 8 + 4095) & ~(size_t)4095) + STACK_SIZE + HEAP_SIZE + SESSION_SIZE * HANDLES;
  if (gpu_alloc(vcpu_size + MSGS * 8192 + RING_BYTES + 4096, GPU_VRAM, "the UVD's VCPU", &block) < 0) {
    free(fw);
    FAIL("no video memory for the VCPU (or across 256 MB)\n");
  }
  gpu_part(&block, 0, vcpu_size, &vcpu);
  for (k = 0; k < MSGS; k++) gpu_part(&block, vcpu_size + (size_t)k * 8192, FB_OFFSET + FB_SIZE, &msg_bo[k]);
  gpu_part(&block, vcpu_size + MSGS * 8192, RING_BYTES, &ring_bo);
  gpu_part(&block, vcpu_size + MSGS * 8192 + RING_BYTES, IBS * IB_BYTES, &ib_bo);
  seg_lo = vcpu.gpu >> 28 << 28;
  seg_hi = seg_lo + (1ull << 28);
  (void)seg_hi;
  memcpy(vcpu.cpu, fw, fw_size);
  free(fw);
  fence = (volatile uint32_t *)((unsigned char *)vcpu.cpu + ((fw_size + 7) & ~(size_t)7));
  fence_gpu = vcpu.gpu + ((fw_size + 7) & ~(size_t)7);
  *fence = 0;
  seq = 0;
  ring = ring_bo.cpu;
  gpu_hdp_flush();
  gpu_log("start: the VCPU's memory %llx (%zu bytes, the firmware's %zu), the fence at %llx, the ring %llx, the indirect "
          "buffers %llx, the messages %llx-\n", (unsigned long long)vcpu.gpu, vcpu.size, fw_size, (unsigned long long)fence_gpu,
          (unsigned long long)ring_bo.gpu, (unsigned long long)ib_bo.gpu, (unsigned long long)msg_bo[0].gpu);
  started = 1;                                      /* (from here stop_locked gives everything back) */
  /* the clocks up (Linux: while the VCPU boots) */
  if (clocks_up() < 0) FAIL("the clocks not set\n");
  /* out of the SRBM's reset (uvd_v1_0_start does it after its own reset) */
  keep("SRBM_SOFT_RESET", SRBM_SOFT_RESET);
  touched = 1;
  /* the tiling configuration evergreen_gpu_init gives the UVD */
  gb = rd(GB_ADDR_CONFIG);
  if (gb == 0 || gb == 0xFFFFFFFFu) gb = CEDAR_GB_ADDR_CONFIG_GOLDEN;
  W(UVD_UDEC_ADDR_CONFIG, gb);
  W(UVD_UDEC_DB_ADDR_CONFIG, gb);
  W(UVD_UDEC_DBW_ADDR_CONFIG, gb);
  /* uvd_v2_2_resume: the VCPU's caches over its memory, the address bits
     28-31 and 32-39, the chip */
  a = vcpu.gpu >> 3;
  size = (uint32_t)(((fw_size + 4 + 4095) & ~(size_t)4095) >> 3);
  W(UVD_VCPU_CACHE_OFFSET0, (uint32_t)a);
  W(UVD_VCPU_CACHE_SIZE0, size);
  a += size;
  W(UVD_VCPU_CACHE_OFFSET1, (uint32_t)a);
  W(UVD_VCPU_CACHE_SIZE1, HEAP_SIZE >> 3);
  a += HEAP_SIZE >> 3;
  W(UVD_VCPU_CACHE_OFFSET2, (uint32_t)a);
  W(UVD_VCPU_CACHE_SIZE2, (STACK_SIZE + SESSION_SIZE * HANDLES) >> 3);
  {
    uint32_t x = (uint32_t)(vcpu.gpu >> 28) & 0xF;
    W(UVD_LMI_ADDR_EXT, x << 12 | x);
    W(UVD_LMI_EXT40_ADDR, ((uint32_t)(vcpu.gpu >> 32) & 0xFF) | 0x9u << 16 | 1u << 31);
  }
  W(UVD_VCPU_CHIP_ID, CHIP_ID_PALM);
  /* uvd_v1_0_start */
  W(UVD_CGC_GATE, 0);                               /* (clock gating off) */
  WP(UVD_MASTINT_EN, 0, ~(1u << 1));
  WP(UVD_LMI_CTRL2, 1u << 8, ~(1u << 8));           /* (the memory interface and the register bus stalled) */
  WP(UVD_RB_ARB_CTRL, 1u << 3, ~(1u << 3));
  gpu_delay_ms(1);
  W(UVD_SOFT_RESET, LMI_SOFT_RESET | VCPU_SOFT_RESET | LBSI_SOFT_RESET | RBC_SOFT_RESET | CSM_SOFT_RESET |
                    CXW_SOFT_RESET | TAP_SOFT_RESET | LMI_UMC_SOFT_RESET);
  gpu_delay_ms(5);
  rc_lock();
  WP(SRBM_SOFT_RESET, 0, ~SOFT_RESET_UVD);
  rc_unlock();
  gpu_delay_ms(5);
  W(UVD_LMI_CTRL, 0x40 | 1u << 8 | 1u << 13 | 1u << 21 | 1u << 9 | 1u << 20);
  W(UVD_LMI_SWAP_CNTL, 0);
  W(UVD_MP_SWAP_CNTL, 0);
  W(UVD_MPC_SET_MUXA0, 0x40c2040);
  W(UVD_MPC_SET_MUXA1, 0);
  W(UVD_MPC_SET_MUXB0, 0x40c2040);
  W(UVD_MPC_SET_MUXB1, 0);
  W(UVD_MPC_SET_ALU, 0);
  W(UVD_MPC_SET_MUX, 0x88);
  W(UVD_SOFT_RESET, VCPU_SOFT_RESET);               /* (all out of reset but the VCPU) */
  gpu_delay_ms(5);
  W(UVD_VCPU_CNTL, 1u << 9);                        /* (the VCPU's clock) */
  WP(UVD_LMI_CTRL2, 0, ~(1u << 8));
  WP(UVD_RB_ARB_CTRL, 0, ~(1u << 3));
  W(UVD_SOFT_RESET, 0);                             /* (the VCPU boots) */
  gpu_delay_ms(10);
  for (k = 0; k < 3; k++) {
    long long until = gpu_now_us() + 1000000;
    while (!(rd(UVD_STATUS) & 2) && gpu_now_us() < until) gpu_delay_ms(10);
    if (rd(UVD_STATUS) & 2) { r = 0; break; }
    state("the VCPU not up in 1 s: reset again");
    WP(UVD_SOFT_RESET, VCPU_SOFT_RESET, ~VCPU_SOFT_RESET);
    gpu_delay_ms(10);
    WP(UVD_SOFT_RESET, 0, ~VCPU_SOFT_RESET);
    gpu_delay_ms(10);
  }
  if (r < 0) { state("the VCPU never up"); FAIL("the VCPU did not answer (its clocks? UVD_STATUS %08x)\n", rd(UVD_STATUS)); }
  gpu_log("start: the VCPU is up (UVD_STATUS %08x) in %lld ms\n", rd(UVD_STATUS), (gpu_now_us() - t0) / 1000);
  WP(UVD_MASTINT_EN, 3u << 1, ~(3u << 1));
  W(UVD_RBC_RB_CNTL, 0x11010101);                   /* (the RBC idle) */
  W(UVD_RBC_RB_WPTR_CNTL, 0);
  W(UVD_LMI_EXT40_ADDR, ((uint32_t)(ring_bo.gpu >> 32) & 0xFF) | 0x7u << 16 | 1u << 31);
  W(UVD_RBC_RB_RPTR, 0);
  wptr = rd(UVD_RBC_RB_RPTR);
  W(UVD_RBC_RB_WPTR, wptr);
  W(UVD_RBC_RB_BASE, (uint32_t)ring_bo.gpu);
  {
    unsigned int bits = 0;
    while ((1u << bits) < RING_BYTES) bits++;
    WP(UVD_RBC_RB_CNTL, 1u << 8 | bits, ~0x11f1fu);
  }
  /* the ring test (uvd_v1_0_ring_test) */
  W(UVD_CONTEXT_ID, 0xCAFEDEAD);
  put_reg(UVD_CONTEXT_ID, 0xDEADBEEF);
  commit();
  {
    long long until = gpu_now_us() + 100000;
    while (rd(UVD_CONTEXT_ID) != 0xDEADBEEF && gpu_now_us() < until) mynos_sleep(1000);
  }
  if (rd(UVD_CONTEXT_ID) != 0xDEADBEEF) { state("the ring test"); FAIL("the ring test failed (UVD_CONTEXT_ID %08x)\n", rd(UVD_CONTEXT_ID)); }
  gpu_log("start: the ring test done (RPTR %08x, WPTR %08x)\n", rd(UVD_RBC_RB_RPTR), rd(UVD_RBC_RB_WPTR));
  /* uvd_v1_0_init's semaphore timeouts, through the ring */
  put_reg(UVD_SEMA_WAIT_FAULT_TIMEOUT_CNTL, 0xFFFFF);
  put_reg(UVD_SEMA_WAIT_INCOMPLETE_TIMEOUT_CNTL, 0xFFFFF);
  put_reg(UVD_SEMA_SIGNAL_INCOMPLETE_TIMEOUT_CNTL, 0xFFFFF);
  put_reg(UVD_SEMA_TIMEOUT_STATUS, 0x8);
  put_reg(UVD_SEMA_CNTL, 3);
  commit();
  /* uvd_v1_0_ib_test: a create and a destroy, each with its fence */
  if (!mynos_switch("uvdnoibtest", NULL, 0)) {
    if (create_msg(1, 0x780, 0x440, 0x01b37000) < 0 || destroy_msg(1) < 0)
      FAIL("the message test failed: no fence from the VCPU\n");
    gpu_log("start: the message test done (create, destroy: fences %u)\n", seq);
  }
  (void)i;
  gpu_log("start: the UVD is up in %lld ms\n", (gpu_now_us() - t0) / 1000);
  snprintf(status_line, sizeof status_line, "up (since %lld ms of uptime)", gpu_now_us() / 1000);
  start_failed = 0;
  idle_since = gpu_now_us();
  return 0;
}



/* ---- a session: decode/1's backend ---- */

/* a picture held for its turn: in a slot of the client's, or (more of
   them than the ring has room for: a deep reorder) a copy in memory of
   ours, put into a slot when it goes out */
#define HELD_MAX 18
struct held { int slot; unsigned char * ram; size_t bytes; long long key; struct d1_picture pic; };

static struct {
  int on;
  uint32_t handle;
  int w, h, aw, ah;                    /* the session's size, aligned to 16 */
  unsigned int pitch, chroma_at;       /* the target's */
  struct gpu_bo dpb, bs, dt;
  uint32_t dpb_size;
  struct h264_parser p;
  int reorder, created;
  struct held held[HELD_MAX];
  int nheld, in_slots, seq, flushing;
  size_t slot_bytes;
  unsigned int frame;
  long long pictures, decode_us, copy_us, parse_us;
  int fb_said;
} U;

static unsigned int next_handle = 0x4D590001u;

/* Mesa's calc_dpb_size, its legacy branch: 17 frames always */
static uint32_t dpb_size_for(int w, int h)
{
  unsigned int image = (unsigned int)w * (unsigned int)h, wmb = (unsigned int)w / 16, hmb = (((unsigned int)h / 16) + 1) & ~1u;
  image += image / 2;
  image = (image + 1023) & ~1023u;
  return image * 17 + wmb * hmb * 17 * 192 + wmb * hmb * 32;
}

/* MaxDpbMbs (Table A-1) */
static int max_dpb_frames(const struct h264_sps * s)
{
  int mbs, l = s->level_idc, f = s->width_mbs * s->height_map_units;
  if (l <= 10) mbs = 396; else if (l == 11) mbs = (s->constraint_flags & 0x10) ? 396 : 900;
  else if (l <= 20) mbs = 2376; else if (l == 21) mbs = 4752; else if (l <= 30) mbs = 8100;
  else if (l == 31) mbs = 18000; else if (l == 32) mbs = 20480; else if (l <= 41) mbs = 32768;
  else if (l == 42) mbs = 34816; else if (l == 50) mbs = 110400; else mbs = 184320;
  f = f > 0 ? mbs / f : 16;
  return f > 16 ? 16 : f < 1 ? 1 : f;
}

/* held picture k out (into a slot if it is in our memory): 0; -1 (no
   free slot now: the client takes the ones queued first) */
static int out_held(int k)
{
  struct held * h = &U.held[k];
  if (h->slot < 0) {
    unsigned char * m;
    int slot = d1_take(&m);
    if (slot < 0) return -1;
    memcpy(m, h->ram, h->bytes);
    free(h->ram);
    h->ram = NULL;
    h->slot = h->pic.slot = slot;
  } else U.in_slots--;
  d1_out(&h->pic);
  memmove(U.held + k, U.held + k + 1, (size_t)(U.nheld - k - 1) * sizeof U.held[0]);
  U.nheld--;
  return 0;
}

/* the held picture first in display order (its sequence, an IDR's or an
   mmco5's, then its POC) out: 0, or -1 (none, or no slot) */
static int bump(void)
{
  int k, best = 0;
  if (!U.nheld) return -1;
  for (k = 1; k < U.nheld; k++) if (U.held[k].key < U.held[best].key) best = k;
  return out_held(best);
}

static void bump_all(void) { while (bump() == 0) ; }

static void drop_held(void)
{
  while (U.nheld) {
    if (U.held[0].slot >= 0) d1_put(U.held[0].slot);
    free(U.held[0].ram);
    memmove(U.held, U.held + 1, (size_t)--U.nheld * sizeof U.held[0]);
  }
  U.in_slots = 0;
}

static void session_free(void)
{
  gpu_free(&U.dpb);
  gpu_free(&U.bs);
  gpu_free(&U.dt);
}

/* the UVD's session for coded pictures of aw x ah (16's multiples): its
   buffers, its create message. NULL, or an error */
static const char * session_make(int aw, int ah)
{
  U.aw = aw;
  U.ah = ah;
  U.pitch = ((unsigned int)U.aw + 255) & ~255u;     /* (linear, 256 bytes: Palm's group size) */
  U.chroma_at = (U.pitch * (unsigned int)U.ah + 4095) & ~4095u;
  U.dpb_size = dpb_size_for(U.aw, U.ah);
  /* (the DPB in video memory, Mesa's; the bitstream and the picture in
     system pages of the GART: the copy out of it reads cached memory) */
  if (gpu_alloc(U.dpb_size, GPU_VRAM, "the UVD's DPB", &U.dpb) < 0 ||
      gpu_alloc((size_t)U.chroma_at + U.pitch * (unsigned int)U.ah / 2, GPU_GART, "the UVD's picture", &U.dt) < 0 ||
      gpu_alloc((size_t)U.aw * U.ah * 2 + (1u << 20), GPU_GART, "the UVD's bitstream", &U.bs) < 0) {
    session_free();
    return "no memory for the stream's buffers";
  }
  U.handle = next_handle++;
  if (create_msg(U.handle, U.aw, U.ah, U.dpb_size) < 0) { session_free(); return "the UVD did not take the session (no fence)"; }
  U.created = 1;
  gpu_log("session %08x: %dx%d (coded %dx%d), DPB %u bytes at %llx, target %llx (pitch %u, chroma at +%u), bitstream %llx\n",
          U.handle, U.w, U.h, U.aw, U.ah, U.dpb_size, (unsigned long long)U.dpb.gpu, (unsigned long long)U.dt.gpu, U.pitch,
          U.chroma_at, (unsigned long long)U.bs.gpu);
  return NULL;
}

static const char * u_open_l(void * c, const struct d1_stream * s, size_t * slot_bytes, int * layout, int * slots)
{
  (void)c;
  if (U.on) return "busy";
  if (!enabled) return "the UVD's module is down (gpud: /etc/drivers/uvd, gpud again)";
  if (broken) {
    gpu_log("session: the UVD hung before: started again\n");
    stop_locked();
  }
  if (!started && start_failed) return "the UVD did not start (see gpud.txt; gpud again tries again)";
  if (!started && start_locked() < 0) return "the UVD did not start (see gpud.txt)";
  if (!(s->layouts & 1 << D1_NV12)) return "NV12 pictures only (the UVD's)";
  if (s->profile && !d1_profile_bit(s->profile)) return "a profile the UVD 2.2 has not (Baseline, Main, High only)";
  if (s->width <= 0 || s->height <= 0) return "the stream's size not known";
  if (s->width > MAX_W || s->height > MAX_H) return "larger than the UVD 2.2 decodes (2048x1152)";
  memset(&U, 0, sizeof U);
  U.w = s->width;
  U.h = s->height;
  {
    const char * e = session_make((s->width + 15) & ~15, (s->height + 15) & ~15);
    if (e) return e;
  }
  h264_parser_init(&U.p);
  U.on = 1;
  U.reorder = 2;                                    /* (until the SPS says) */
  *layout = D1_NV12;
  U.slot_bytes = *slot_bytes = (size_t)U.aw * U.ah * 3 / 2 + 4096;
  *slots = D1_SLOTS_MAX;
  return NULL;
}

/* Mesa's get_h264_msg, from the parsed picture */
static void fill_h264(struct ruvd_h264 * r, const struct h264_picture * pic)
{
  const struct h264_sps * s = pic->sps;
  const struct h264_pps * q = pic->pps;
  int i;
  memset(r, 0, sizeof *r);
  r->profile = s->profile_idc == 100 ? RUVD_H264_PROFILE_HIGH : s->profile_idc == 77 ? RUVD_H264_PROFILE_MAIN
             : RUVD_H264_PROFILE_BASELINE;
  r->level = (uint32_t)s->level_idc;
  r->sps_info_flags = (uint32_t)(s->direct_8x8_inference << 0 | s->mbaff << 1 | s->frame_mbs_only << 2 |
                                 s->delta_pic_order_always_zero << 3);
  r->bit_depth_luma_minus8 = (uint8_t)(s->bit_depth_luma - 8);
  r->bit_depth_chroma_minus8 = (uint8_t)(s->bit_depth_chroma - 8);
  r->log2_max_frame_num_minus4 = (uint8_t)(s->log2_max_frame_num - 4);
  r->pic_order_cnt_type = (uint8_t)s->poc_type;
  r->log2_max_pic_order_cnt_lsb_minus4 = (uint8_t)(s->poc_type == 0 ? s->log2_max_poc_lsb - 4 : 0);
  r->chroma_format = (uint8_t)s->chroma_format_idc;
  r->pps_info_flags = (uint32_t)(q->transform_8x8_mode << 0 | q->redundant_pic_cnt_present << 1 |
                                 q->constrained_intra_pred << 2 | q->deblocking_filter_control_present << 3 |
                                 q->weighted_bipred_idc << 4 | q->weighted_pred << 6 |
                                 q->bottom_field_pic_order_in_frame_present << 7 | q->entropy_coding_mode << 8);
  r->num_slice_groups_minus1 = (uint8_t)q->num_slice_groups_minus1;
  r->slice_group_map_type = (uint8_t)q->slice_group_map_type;
  r->slice_group_change_rate_minus1 = (uint16_t)q->slice_group_change_rate_minus1;
  r->pic_init_qp_minus26 = (int8_t)q->pic_init_qp_minus26;
  r->pic_init_qs_minus26 = (int8_t)q->pic_init_qs_minus26;
  r->chroma_qp_index_offset = (int8_t)q->chroma_qp_index_offset;
  r->second_chroma_qp_index_offset = (int8_t)q->second_chroma_qp_index_offset;
  memcpy(r->scaling_list_4x4, pic->sl4, sizeof r->scaling_list_4x4);
  memcpy(r->scaling_list_8x8, pic->sl8, sizeof r->scaling_list_8x8);
  r->num_ref_frames = (uint8_t)s->max_num_ref_frames;
  r->num_ref_idx_l0_active_minus1 = (uint8_t)pic->num_ref_idx_l0_active_minus1;
  r->num_ref_idx_l1_active_minus1 = (uint8_t)pic->num_ref_idx_l1_active_minus1;
  r->frame_num = (uint32_t)pic->first.frame_num;
  for (i = 0; i < pic->nrefs && i < 16; i++) {
    r->frame_num_list[i] = (uint32_t)pic->refs[i].frame_idx;
    r->field_order_cnt_list[i][0] = pic->refs[i].poc_top;
    r->field_order_cnt_list[i][1] = pic->refs[i].poc_bottom;
  }
  r->curr_field_order_cnt_list[0] = pic->poc_top;
  r->curr_field_order_cnt_list[1] = pic->poc_bottom;
  r->decoded_pic_idx = (uint32_t)pic->first.frame_num;  /* (Mesa's legacy: the frame_num) */
}

static const char * u_send_l(void * c, const uint8_t * au, size_t n, long long pts)
{
  struct h264_picture pic;
  struct ruvd_msg * m;
  uint32_t * fb;
  uint64_t ma;
  size_t at = 0, st, len, bs = 0;
  struct ib b;
  unsigned char * slot_mem;
  int r;
  long long t0 = gpu_now_us(), t1;
  (void)c;
  if (!U.on) return "no session";
  if (broken) return "the UVD hung";
  r = h264_parse_au(&U.p, au, n, &pic);
  U.parse_us += gpu_now_us() - t0;
  if (r < 0) { gpu_log("session %08x: %s\n", U.handle, U.p.error); return U.p.error; }
  if (r == 0) return NULL;                         /* (parameter sets, SEI) */
  {
    const struct h264_sps * s = pic.sps;
    if (s->chroma_format_idc != 1 || s->bit_depth_luma != 8 || s->bit_depth_chroma != 8)
      return "not 8-bit 4:2:0 (the UVD 2.2 decodes only that)";
    if (s->profile_idc != 66 && s->profile_idc != 77 && s->profile_idc != 100) return "a profile the UVD 2.2 has not";
    if (s->width > MAX_W || s->height > MAX_H) return "larger than the UVD 2.2 decodes (2048x1152)";
    if ((size_t)((s->crop_w + 15) & ~15) * (size_t)s->crop_h * 3 / 2 > U.slot_bytes) return "a picture larger than the session's slots";
    /* (coded larger than the container said: a large cropping, or a new
       size at an IDR: the UVD's session made again for it) */
    if (s->width != U.aw || s->height != U.ah) {
      const char * e;
      if (!pic.idr) return "a picture of another size, not at an IDR";
      if (U.created && destroy_msg(U.handle) < 0) return "the UVD did not end its session (no fence)";
      U.created = 0;
      session_free();
      gpu_log("session: coded %dx%d now: made again\n", s->width, s->height);
      if ((e = session_make(s->width, s->height))) return e;
    }
    U.reorder = s->bitstream_restriction ? s->max_num_reorder_frames
              : s->max_dec_frame_buffering >= 0 ? s->max_dec_frame_buffering : max_dpb_frames(s);
    if (U.reorder > HELD_MAX - 2) U.reorder = HELD_MAX - 2;
  }
  /* the bitstream: its slices, each after a start code, padded to 128 */
  while (h264_next_nal(au, n, &at, &st, &len)) {
    int type = len ? au[st] & 31 : 0;
    if (type != 1 && type != 5) continue;
    if (bs + 3 + len + 128 > U.bs.size) return "an access unit larger than the bitstream buffer";
    memcpy((unsigned char *)U.bs.cpu + bs, "\0\0\1", 3);
    memcpy((unsigned char *)U.bs.cpu + bs + 3, au + st, len);
    bs += 3 + len;
  }
  memset((unsigned char *)U.bs.cpu + bs, 0, ((bs + 127) & ~(size_t)127) - bs);
  bs = (bs + 127) & ~(size_t)127;
  /* the message (Mesa's ruvd_end_frame) */
  m = msg_next(&ma, &fb);
  m->size = sizeof *m;
  m->msg_type = RUVD_MSG_DECODE;
  m->stream_handle = U.handle;
  m->status_report_feedback_number = ++U.frame;
  m->body.decode.stream_type = RUVD_CODEC_H264;
  m->body.decode.decode_flags = 0x1;
  m->body.decode.width_in_samples = (uint32_t)U.aw;
  m->body.decode.height_in_samples = (uint32_t)U.ah;
  m->body.decode.dpb_size = U.dpb_size;
  m->body.decode.bsd_size = (uint32_t)bs;
  m->body.decode.db_pitch = (uint32_t)U.aw;
  m->body.decode.dt_pitch = U.pitch;
  m->body.decode.dt_tiling_mode = RUVD_TILE_LINEAR;
  m->body.decode.dt_array_mode = RUVD_ARRAY_MODE_LINEAR;
  m->body.decode.dt_field_mode = 0;
  m->body.decode.dt_luma_top_offset = m->body.decode.dt_luma_bottom_offset = 0;
  m->body.decode.dt_chroma_top_offset = m->body.decode.dt_chroma_bottom_offset = U.chroma_at;
  m->body.decode.dt_surf_tile_config = RUVD_NUM_BANKS(2)   /* (8 banks: every Fusion APU's) */;
  m->body.decode.db_surf_tile_config = m->body.decode.dt_surf_tile_config;
  fill_h264(&m->body.decode.codec.h264, &pic);
  m->body.decode.extension_support = 0x1;
  fb[0] = FB_SIZE;
  gpu_hdp_flush();
  ib_begin(&b);
  ib_cmd(&b, RUVD_CMD_MSG_BUFFER, ma);
  ib_cmd(&b, RUVD_CMD_DPB_BUFFER, U.dpb.gpu);
  ib_cmd(&b, RUVD_CMD_BITSTREAM_BUFFER, U.bs.gpu);
  ib_cmd(&b, RUVD_CMD_DECODING_TARGET_BUFFER, U.dt.gpu);
  ib_cmd(&b, RUVD_CMD_FEEDBACK_BUFFER, ma + FB_OFFSET);
  ib_reg(&b, UVD_ENGINE_CNTL, 1);
  t1 = gpu_now_us();
  if (ib_run(&b, "a picture") < 0) return "the UVD did not finish a picture in 500 ms";
  U.decode_us += gpu_now_us() - t1;
  gpu_hdp_flush();                                 /* (the picture read through the aperture: the host data path's cache) */
  if (U.fb_said < 3) {
    U.fb_said++;
    gpu_log("session %08x: picture %u (frame_num %d, POC %d, %d references, %d slices, %zu bytes): feedback %08x %08x %08x %08x\n",
            U.handle, U.frame, pic.first.frame_num, pic.poc, pic.nrefs, pic.slices, bs, fb[0], fb[1], fb[2], fb[3]);
  }
  /* (an IDR, an mmco5: a sequence after the held ones; the pictures
     before it out first) */
  if (pic.idr || pic.mmco5) { U.seq++; bump_all(); }
  if (U.nheld == HELD_MAX && bump() < 0) return "no free slot in the client's ring";
  /* the picture as shown (cropped), NV12: into a slot (three kept free
     for the client), else into our memory */
  t1 = gpu_now_us();
  {
    const struct h264_sps * s = pic.sps;
    int cx = s->crop_x & ~1, cy = s->crop_y & ~1, cw = s->crop_w & ~1, ch = s->crop_h & ~1, y;
    const unsigned char * src = (const unsigned char *)U.dt.cpu;
    unsigned int dp = ((unsigned int)cw + 15) & ~15u;
    struct held * h = &U.held[U.nheld];
    size_t bytes = (size_t)dp * ch * 3 / 2;
    memset(h, 0, sizeof *h);
    h->slot = U.in_slots < D1_SLOTS_MAX - 3 ? d1_take(&slot_mem) : -1;
    if (h->slot < 0) {
      if (!(h->ram = malloc(bytes))) return "out of memory for a picture held";
      slot_mem = h->ram;
    } else U.in_slots++;
    h->bytes = bytes;
    for (y = 0; y < ch; y++) memcpy(slot_mem + (size_t)y * dp, src + (size_t)(cy + y) * U.pitch + cx, (size_t)cw);
    for (y = 0; y < ch / 2; y++)
      memcpy(slot_mem + (size_t)dp * ch + (size_t)y * dp, src + U.chroma_at + (size_t)(cy / 2 + y) * U.pitch + cx, (size_t)cw);
    h->key = (long long)U.seq << 32 | (unsigned int)((pic.mmco5 ? 0 : pic.poc) + 0x40000000);
    h->pic.slot = h->slot;
    h->pic.pts = pts;
    h->pic.width = cw;
    h->pic.height = ch;
    h->pic.offset[0] = 0;
    h->pic.offset[1] = (long)dp * ch;
    h->pic.offset[2] = h->pic.offset[1] + 1;
    h->pic.pitch[0] = h->pic.pitch[1] = h->pic.pitch[2] = (int)dp;
    U.nheld++;
  }
  U.copy_us += gpu_now_us() - t1;
  U.pictures++;
  while (U.nheld > U.reorder && bump() == 0) ;
  return NULL;
}

/* the stream's end: all out (those beyond the ring's room as the client
   takes the others: u_more) */
static const char * u_flush_l(void * c) { (void)c; U.flushing = 1; bump_all(); return NULL; }

/* the client found none queued: more out if there are (after a flush,
   or beyond the reorder) */
static void u_more_l(void * c)
{
  (void)c;
  if (U.flushing) bump_all();
  else while (U.nheld > U.reorder && bump() == 0) ;
}

static const char * u_reset_l(void * c)
{
  (void)c;
  drop_held();
  U.flushing = 0;
  h264_parser_reset(&U.p);
  return NULL;
}

static void u_close_l(void * c)
{
  (void)c;
  if (!U.on) return;
  drop_held();
  if (U.created && !broken && destroy_msg(U.handle) < 0) gpu_log("session %08x: the destroy message not done\n", U.handle);
  gpu_log("session %08x: its end: %lld pictures; a picture %.2f ms in the UVD, %.2f ms copied out, %.2f ms parsed\n", U.handle,
          U.pictures, U.pictures ? U.decode_us / 1000.0 / (double)U.pictures : 0.0,
          U.pictures ? U.copy_us / 1000.0 / (double)U.pictures : 0.0, U.pictures ? U.parse_us / 1000.0 / (double)U.pictures : 0.0);
  session_free();
  U.on = 0;
}

/* (decode/1's quit: gpud's to give the GPU back, gpud stop; not a client's) */
static int u_quit_l(void * c) { (void)c; return -1; }

static const char * u_open(void * c, const struct d1_stream * s, size_t * b, int * l, int * n)
{
  const char * e;
  pthread_mutex_lock(&uvd_mx);
  e = u_open_l(c, s, b, l, n);
  pthread_mutex_unlock(&uvd_mx);
  return e;
}
static const char * u_send(void * c, const uint8_t * au, size_t n, long long pts)
{
  const char * e;
  pthread_mutex_lock(&uvd_mx);
  e = u_send_l(c, au, n, pts);
  pthread_mutex_unlock(&uvd_mx);
  return e;
}
static const char * u_flush(void * c) { const char * e; pthread_mutex_lock(&uvd_mx); e = u_flush_l(c); pthread_mutex_unlock(&uvd_mx); return e; }
static void u_more(void * c) { pthread_mutex_lock(&uvd_mx); u_more_l(c); pthread_mutex_unlock(&uvd_mx); }
static const char * u_reset(void * c) { const char * e; pthread_mutex_lock(&uvd_mx); e = u_reset_l(c); pthread_mutex_unlock(&uvd_mx); return e; }
static void u_close(void * c)
{
  pthread_mutex_lock(&uvd_mx);
  u_close_l(c);
  idle_since = gpu_now_us();
  pthread_mutex_unlock(&uvd_mx);
}
static int u_quit(void * c) { int r; pthread_mutex_lock(&uvd_mx); r = u_quit_l(c); pthread_mutex_unlock(&uvd_mx); return r; }

static const struct d1_backend uvd_backend = {
  "UVD (Radeon Palm)", "h264", MAX_W, MAX_H, D1_PROFILE_BASELINE | D1_PROFILE_MAIN | D1_PROFILE_HIGH, 1 << D1_NV12,
  u_open, u_send, u_flush, u_reset, u_close, u_quit, u_more
};

/* ---- gpud's module (radeon_core.h's rc_module) ---- */

/* the UVD stopped once idle for a minute (no session), as Linux's idle
   work lowers its clocks; the next session starts it again */
static void * idle_thread(void * arg)
{
  (void)arg;
  mynos_threadName("uvd-idle");
  for (;;) {
    mynos_sleep(10000000);
    pthread_mutex_lock(&uvd_mx);
    if (started && !U.on && gpu_now_us() - idle_since > 60000000LL) {
      gpu_log("idle for 60 s: the UVD stopped (started again at the next session)\n");
      stop_locked();
    }
    pthread_mutex_unlock(&uvd_mx);
  }
  return NULL;
}

#ifndef UVD_SIM
/* decode/1, served from gpud for as long as it runs (opens refused while
   the module is down) */
static void * serve_thread(void * arg)
{
  (void)arg;
  mynos_threadName("decode1");
  if (d1_serve(&uvd_backend, NULL) < 0) gpu_log("decode/1 not served: its name taken (another decoder)\n");
  return NULL;
}
#endif

static int threads_on;

/* up (gpud's up, with /etc/drivers/uvd): the probe, the UVD started (so
   that its steps are in gpud.txt now), decode/1 served */
static int uvd_up(void)
{
  int r;
  pthread_t t;
  if (uvd_probe() < 0) return -1;
  pthread_mutex_lock(&uvd_mx);
  start_failed = 0;
  r = start_locked();
  if (r == 0) enabled = 1;
  pthread_mutex_unlock(&uvd_mx);
  if (r < 0) return -1;
  if (!threads_on) {
    threads_on = 1;
#ifndef UVD_SIM
    if (pthread_create(&t, NULL, serve_thread, NULL) == 0) pthread_detach(t);
#endif
    if (pthread_create(&t, NULL, idle_thread, NULL) == 0) pthread_detach(t);
  }
  return 0;
}

/* down (gpud again, gpud's end): a session ended (its client decodes in
   software from its next request), the UVD stopped, its registers and
   clocks given back */
static void uvd_down(void)
{
  pthread_mutex_lock(&uvd_mx);
  enabled = 0;
  if (U.on) { gpu_log("down: the open session ended\n"); u_close_l(NULL); }
  stop_locked();
  pthread_mutex_unlock(&uvd_mx);
}

const struct rc_module rc_module_uvd = { "uvd", "uvd", uvd_up, uvd_down };

#endif /* MEDIA_PATENTED */
