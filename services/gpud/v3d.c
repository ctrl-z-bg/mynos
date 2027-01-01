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
 * v3d.c: a Raspberry Pi 4's or 5's 3D engine, the V3D (mynos-rawl.7).
 * References: Linux's drivers/gpu/drm/v3d (GPL-2.0+: the registers, the
 * order of things) and drivers/pmdomain/bcm/bcm2835-power.c (its power);
 * Mesa's src/broadcom (MIT: cle/v3d_packet.xml, the packets; vulkan's
 * meta clear, the job). This is a rewriting, not their code.
 *
 * The V3D draws in tiles of 64x64 pixels, in its own memory: a render
 * control list (RCL) says how the picture is cut and, for each tile, runs
 * a small list: load, the primitives that a binning list (BCL) sorted into
 * the tile, store. A clear needs no primitives, so no shader: the tile's
 * memory filled with a colour, stored. All the addresses are the V3D's
 * own, by its MMU: a table of 4 KB pages, 4 GB in all.
 *
 * It sees no processor's cache: what it shares with us is mapped uncached.
 *
 * Without power a read of its registers may never end: the whole board
 * stops. So the ladder runs with the Pi's watchdog set (the power
 * manager's, as Linux's bcm2835_wdt), fed between the rungs: a board that
 * stops restarts by itself.
 */
#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include "v3d.h"

#ifdef __aarch64__

#include "v3d_cl.h"
#include "render.h"
#include "usage.h"

#define say(...) mynos_log("gpud: V3D: " __VA_ARGS__)

/* ---- registers ---- */

static volatile unsigned int * hub, * core, * sms, * pm, * asb;
static int pi5, ver;
static char state_text[400] = "not used yet: its tests at the first program";

#define HUB(o)  hub[(o) / 4]
#define CORE(o) core[(o) / 4]
#define SMS(o)  sms[(o) / 4]
#define PM(o)   pm[(o) / 4]
#define ASB(o)  asb[(o) / 4]

#define PM_PASSWORD    0x5A000000u
#define PM_RSTC        0x1C
#define PM_WDOG        0x24
#define PM_GRAFX       0x10C                 /* a Pi 4's */
#define PM_GRAFX_2712  0x304
#define PM_V3DRSTN     (1u << 6)

#define HUB_AXICFG     0x0000
#define HUB_IDENT1     0x000C
#define HUB_IDENT2     0x0010
#define HUB_IDENT3     0x0014
#define HUB_INT_STS    0x0050
#define HUB_INT_CLR    0x0058
#define HUB_INT_MSK_SET 0x0060
#define HUB_UIFCFG     0x0004
#define HUB_INT_TFUC   2u                    /* a texture's layout done */
#define HUB_INT_FAULTS 0x38u                 /* the MMU's */
#define MMUC_CONTROL   0x1000
#define MMU_CTL        0x1200
#define MMU_PT_PA_BASE 0x1204
#define MMU_VIO_ID     0x122C
#define MMU_ILLEGAL    0x1230
#define MMU_VIO_ADDR   0x1234
#define MMU_DEBUG_INFO 0x1238

#define CTL_IDENT0     0x0000
#define CTL_IDENT1     0x0004
#define CTL_SLCACTL    0x0024
#define CTL_L2TCACTL   0x0030
#define CTL_L2TFLSTA   0x0034
#define CTL_L2TFLEND   0x0038
#define CTL_INT_STS    0x0050
#define CTL_INT_CLR    0x0058
#define CTL_INT_MSK_SET 0x0060
#define INT_FRDONE     1u                    /* a render list done */
#define INT_FLDONE     2u                    /* a binning list done */
#define INT_OUTOMEM    4u
#define CTL_IDENT2     0x0008
#define CLE_CT0RA      0x0118
#define CLE_CT1RA      0x011C
#define PTB_BPOA       0x0308
#define CLE_CT0CS      0x0100
#define CLE_CT1CS      0x0104
#define CLE_CT0CA      0x0110
#define CLE_CT1CA      0x0114
#define CLE_CT0QTS     0x015C
#define CLE_CT0QBA     0x0160
#define CLE_CT1QBA     0x0164
#define CLE_CT0QEA     0x0168
#define CLE_CT1QEA     0x016C
#define CLE_CT0QMA     0x0170
#define CLE_CT0QMS     0x0174
#define PTB_BPOS       0x030C
#define ERR_STAT       0x0F20

#define SMS_REE_CS     0x0000
#define SMS_TEE_CS     0x0400

static void barrier(void) { __asm__ volatile ("dsb sy" : : : "memory"); }

/* ---- time ---- */

static unsigned long counter(void)
{
  unsigned long v;
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(v));
  return v;
}

static long long now_us(void)
{
  unsigned long f;
  __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(f));
  return (long long)(counter() / (f / 1000000));
}

static int wait_for(volatile unsigned int * r, unsigned int mask, unsigned int want, int us)
{
  long long end = now_us() + us;
  while ((*r & mask) != want) if (now_us() > end) return (*r & mask) == want ? 0 : -1;
  return 0;
}

/* ---- the watchdog: 15 s; off ---- */

static void watchdog(int on)
{
  if (on) {
    PM(PM_WDOG) = PM_PASSWORD | 15u << 16;
    PM(PM_RSTC) = PM_PASSWORD | (PM(PM_RSTC) & 0xFFFFCFu) | 0x20;
  } else PM(PM_RSTC) = PM_PASSWORD | 0x102;
  barrier();
}

/* ---- the firmware's clock (V3D: 5) ---- */

static int property(unsigned int tag, unsigned int a, unsigned int b, unsigned int c, unsigned int * out)
{
  unsigned int m[12] __attribute__((aligned(16))) = { 36, 0, tag, 12, 12, a, b, c, 0 };
  if (mynos_piFirmware(m, 36) != 0 || !(m[4] & 0x80000000u)) return -1;
  *out = m[6];
  return 0;
}
#define TAG_GET_STATE  0x00030001
#define TAG_GET_RATE   0x00030002
#define TAG_GET_MAX    0x00030004
#define TAG_SET_STATE  0x00038001
#define TAG_SET_RATE   0x00038002
#define CLOCK_V3D      5

/* ---- power ---- */

static unsigned int grafx(void) { return pi5 ? PM_GRAFX_2712 : PM_GRAFX; }
static unsigned int grafx_was, clock_was, rate_was;
static int found;                       /* (the values above are the board's) */
static int clocked;                     /* its clock ours: without it, no register of it may be touched */

static int bridge(unsigned int reg, int on)
{
  ASB(reg) = PM_PASSWORD | (on ? ASB(reg) & ~1u : ASB(reg) | 1u);
  barrier();
  return wait_for(&ASB(reg), 2, on ? 0 : 2, 100);
}

static void off(void);
static int reset_off(void)
{
  if (!pi5 && (PM(grafx()) & PM_V3DRSTN)) { bridge(0x08, 0); bridge(0x0C, 0); }
  PM(grafx()) = PM_PASSWORD | (PM(grafx()) & ~PM_V3DRSTN);
  barrier();
  { long long t = now_us() + 5; while (now_us() < t) ; }
  PM(grafx()) = PM_PASSWORD | PM(grafx()) | PM_V3DRSTN;
  barrier();
  { long long t = now_us() + 5; while (now_us() < t) ; }
  if (!pi5 && (bridge(0x0C, 1) < 0 || bridge(0x08, 1) < 0)) return -1;
  return 0;
}

static void sms_reset(void)
{
  if (!pi5) return;
  SMS(SMS_REE_CS) = 4;
  barrier();
  { long long t = now_us() + 100000; unsigned int s;
    do s = SMS(SMS_REE_CS) & 15; while ((s == 10 || s == 11) && now_us() < t); }   /* (isolating; resetting) */
}

static int power_up(int quiet)
{
  unsigned int v = 0, max = 0;
  if (!found) {
    grafx_was = PM(grafx());
    clock_was = rate_was = 0;
    property(TAG_GET_STATE, CLOCK_V3D, 0, 0, &clock_was);
    property(TAG_GET_RATE, CLOCK_V3D, 0, 0, &rate_was);
    found = 1;
  }
  if (property(TAG_GET_MAX, CLOCK_V3D, 0, 0, &max) < 0 || !max) { say("rung 1: the firmware does not know its clock\n"); return -1; }
  if (property(TAG_SET_STATE, CLOCK_V3D, 1, 0, &v) < 0 || !(v & 1)) { say("rung 1: its clock not on (%x)\n", v); return -1; }
  clocked = 1;
  property(TAG_SET_RATE, CLOCK_V3D, max, 0, &v);
  if (!quiet) say("rung 1: found: power %08x, clock %s at %u MHz; now %u MHz\n", grafx_was, clock_was & 1 ? "on" : "off",
      rate_was / 1000000, v / 1000000);
  if (!pi5 && ASB(0x20) != 0x62726467) { say("rung 1: no bus bridge (%08x)\n", ASB(0x20)); return -1; }
  if (reset_off() < 0) { say("rung 1: the bus bridge does not open\n"); return -1; }
  if (pi5) {
    SMS(SMS_TEE_CS) = 1u << 29;              /* (its own power manager woken) */
    barrier();
    if (wait_for(&SMS(SMS_TEE_CS), 15, 0, 100000) < 0) { say("rung 1: asleep (%08x)\n", SMS(SMS_TEE_CS)); return -1; }
    sms_reset();
  }
  return 0;
}

/* ---- memory: the V3D's addresses ---- */

struct mem { volatile unsigned char * cpu; unsigned long phys, bytes; unsigned int gpu; };
#define PTE_WRITE (1u << 29)
#define PTE_VALID (1u << 28)
static struct mem table, scratch, lists, bins, picture;
static int drawn;                           /* its caches may hold a program's writes */
static unsigned long table_now;             /* the page table in use: its physical address */
static unsigned int next_page = 256;         /* (from 1 MB: 0 means none to it) */

static int mmu_flush(void)
{
  HUB(MMUC_CONTROL) = 3;
  barrier();
  if (wait_for(&HUB(MMUC_CONTROL), 4, 0, 100000) < 0) return -1;
  HUB(MMU_CTL) = HUB(MMU_CTL) | 4;
  barrier();
  return wait_for(&HUB(MMU_CTL), 0x80, 0, 100000);
}

static int ram(struct mem * m, unsigned long bytes)
{
  int n = (int)((bytes + 4095) / 4096);
  if (m->cpu) return 0;
  m->bytes = (unsigned long)n * 4096;
  m->cpu = mynos_dmaAlloc(n | MYNOS_DMA_UNCACHED, &m->phys);
  if (!m->cpu) return -1;
  { volatile unsigned int * p = (volatile unsigned int *)m->cpu; unsigned long i;
    for (i = 0; i < m->bytes / 4; i++) p[i] = 0; }
  return 0;
}

/* mapped for the V3D, a page left out after it: what runs past the end is
   caught */
static int map(struct mem * m)
{
  volatile unsigned int * t = (volatile unsigned int *)table.cpu;
  unsigned long i, n = m->bytes / 4096;
  if (m->gpu) return 0;
  if (next_page + n + 1 > table.bytes / 4) return -1;
  for (i = 0; i < n; i++) t[next_page + i] = PTE_WRITE | PTE_VALID | (unsigned int)((m->phys >> 12) + i);
  m->gpu = next_page << 12;
  next_page += (unsigned int)n + 1;
  barrier();
  return 0;
}

static int core_up(void)
{
  HUB(HUB_INT_MSK_SET) = ~0u; HUB(HUB_INT_CLR) = ~0u;     /* (polled: no interrupts) */
  CORE(CTL_INT_MSK_SET) = ~0u; CORE(CTL_INT_CLR) = ~0u;
  CORE(CTL_L2TFLSTA) = 0; CORE(CTL_L2TFLEND) = ~0u;
  HUB(MMU_PT_PA_BASE) = (unsigned int)(table_now >> 12);
  /* (on; an entry not valid, a write to a read-only page, an address past
     the end: stopped, and said) */
  HUB(MMU_CTL) = 1 | 1u << 16 | 1u << 19 | 1u << 18 | 1u << 11 | 1u << 10 | 1u << 26 | 1u << 25;
  HUB(MMU_ILLEGAL) = (unsigned int)(scratch.phys >> 12) | 1u << 31;
  HUB(MMUC_CONTROL) = 1;
  barrier();
  return mmu_flush();
}

/* ---- a job run ---- */

static void failure(const char * what)
{
  say("%s: interrupts %08x hub %08x, errors %08x, lists %08x at %08x, %08x at %08x, MMU %08x fault at %08x by %x\n",
      what, CORE(CTL_INT_STS), HUB(HUB_INT_STS), CORE(ERR_STAT), CORE(CLE_CT0CS), CORE(CLE_CT0CA),
      CORE(CLE_CT1CS), CORE(CLE_CT1CA), HUB(MMU_CTL), HUB(MMU_VIO_ADDR), HUB(MMU_VIO_ID));
}

static void caches_dropped(void)
{
  CORE(CTL_L2TCACTL) = 1;                /* (the L2 for textures, flushed) */
  CORE(CTL_SLCACTL) = 0x0F0F0F0F;
  barrier();
}

/* 0 and *us, or -1: the MMU's faults end it too (faulted) */
static int faulted;
static int wait_done(unsigned int bit, long long t0, int * us)
{
  long long end = t0 + 500000;
  faulted = 0;
  for (;;) {
    unsigned int s = CORE(CTL_INT_STS), h = HUB(HUB_INT_STS);
    if (h & HUB_INT_FAULTS) { faulted = 1; return -1; }
    if (s & bit) { *us = (int)(now_us() - t0); return 0; }
    if (s & INT_OUTOMEM) return -1;
    if (now_us() > end) return -1;
  }
}

static int run(const struct list * bcl, const struct list * rcl, unsigned int bin_bytes, unsigned int state, int * us)
{
  long long t0 = now_us();
  int one = 0;
  *us = 0;
  CORE(CTL_INT_CLR) = ~0u; HUB(HUB_INT_CLR) = ~0u;
  if (bcl->n) {
    CORE(PTB_BPOS) = 0;
    caches_dropped();
    CORE(CLE_CT0QMA) = bins.gpu; CORE(CLE_CT0QMS) = bin_bytes;
    CORE(CLE_CT0QTS) = state | 2;
    CORE(CLE_CT0QBA) = bcl->gpu;
    barrier();
    CORE(CLE_CT0QEA) = bcl->gpu + bcl->n;
    if (wait_done(INT_FLDONE, t0, &one) < 0) return -1;
  }
  caches_dropped();
  CORE(CLE_CT1QBA) = rcl->gpu;
  barrier();
  CORE(CLE_CT1QEA) = rcl->gpu + rcl->n;
  if (wait_done(INT_FRDONE, t0, us) < 0) return -1;
  barrier();
  return 0;
}

/* after a fault or a job that never ends: the V3D reset, its MMU again */
static int again(void)
{
  sms_reset();
  if (reset_off() < 0) return -1;
  return core_up();
}

/* a fill, checked: every pixel of the rectangle, and what is around it */
static int fill(const char * rung, unsigned int at, unsigned int pitch, unsigned int w, unsigned int h,
                unsigned int colour, int binned, int check)
{
  struct list rcl = { lists.cpu, lists.gpu, 0, 8192, 0 };
  struct list tile = { lists.cpu + 8192, lists.gpu + 8192, 0, 256, 0 };
  struct list bcl = { lists.cpu + 12288, lists.gpu + 12288, 0, 256, 0 };
  volatile unsigned int * px = (volatile unsigned int *)picture.cpu;
  unsigned int tiles = ((w + 63) / 64) * ((h + 63) / 64), first = at / 4, row = pitch / 4, i, end = 0, bad = 0;
  unsigned int bin_bytes = ((tiles * 128 + 4095) & ~4095u) + 8192;
  int us;
  if (check) {
    end = first + row * h + 64;
    for (i = 0; i < end; i++) px[i] = 0x11223344;
  }
  if ((unsigned long)bin_bytes + tiles * 256 > bins.bytes) { say("%s: too many tiles\n", rung); return -1; }
  if (clear_lists(pi5, bins.gpu, &rcl, &tile, &bcl, picture.gpu + at, pitch, w, h, colour, binned) < 0) { say("%s: a list too long\n", rung); return -1; }
  if (run(&bcl, &rcl, bin_bytes, bins.gpu + bin_bytes, &us) < 0) { failure(rung); return -1; }
  if (!check) return us;
  for (i = 0; i < end; i++) {
    int in = i >= first && (i - first) / row < h && (i - first) % row < w;
    if (px[i] != (in ? colour : 0x11223344)) {
      if (!bad++) say("%s: pixel %u (row %d) is %08x, not %08x\n", rung, i, (int)(i - first) / (int)row, px[i],
                      in ? colour : 0x11223344);
    }
  }
  say("%s: %u x %u pixels in %d us: %s (%u wrong)\n", rung, w, h, us, bad ? "WRONG" : "right", bad);
  return bad ? -1 : us;
}

/* ---- the ladder ---- */

static int ladder(void)
{
  unsigned int i1, i2, i3, c0, c1;
  int us, k, best = 1 << 30;
  if (power_up(0) < 0) return 1;
  watchdog(1);
  i1 = HUB(HUB_IDENT1); i2 = HUB(HUB_IDENT2); i3 = HUB(HUB_IDENT3);
  c0 = CORE(CTL_IDENT0); c1 = CORE(CTL_IDENT1);
  ver = (int)((i1 & 15) * 10 + (i1 >> 4 & 15));
  say("rung 2: it answers: hub %08x %08x %08x, core %08x %08x: V3D %d.%d, %u core, %u QPUs, MMU %08x\n", i1, i2, i3,
      c0, c1, ver / 10, ver % 10, i1 >> 8 & 15, (c1 >> 4 & 15) * (c1 >> 8 & 15), HUB(MMU_DEBUG_INFO));
  if (ver != (pi5 ? 71 : 42) || (c0 & 0xFFFFFF) != 0x443356) { say("rung 2: not the V3D expected\n"); return 2; }
  if (ram(&table, 4 << 20) < 0 || ram(&scratch, 4096) < 0 || ram(&lists, 16384) < 0 || ram(&bins, 512 << 10) < 0 ||
      ram(&picture, 9 << 20) < 0) { say("rung 3: no memory\n"); return 3; }
  table_now = table.phys;
  if (map(&lists) < 0 || map(&bins) < 0 || map(&picture) < 0 || core_up() < 0) { failure("rung 3: the MMU"); return 3; }
  say("rung 3: its MMU on: 4 GB of its own addresses\n");
  watchdog(1);
  if (fill("rung 4: a tile filled", 4096, 256, 64, 64, 0xFF3366CC, 0, 1) < 0) return 4;
  watchdog(1);
  if (fill("rung 5: a picture with edges, in a wider one", 4096 + 64, 1024 * 4, 250, 130, 0x80FF0010, 0, 1) < 0) return 5;
  watchdog(1);
  if (fill("rung 6: through the binner", 4096, 1024 * 4, 1000, 300, 0xFF10FF40, 1, 1) < 0) return 6;
  watchdog(1);
  if (fill("rung 7: a whole screen", 0, 1920 * 4, 1920, 1080, 0xFF204080, 0, 1) < 0) return 7;
  for (k = 0; k < 20; k++) {
    us = fill("rung 7: a whole screen", 0, 1920 * 4, 1920, 1080, 0xFF204080, 0, 0);
    if (us < 0) return 7;
    if (us < best) best = us;
  }
  say("rung 7: 1920 x 1080 in %d us at best: %d MB/s\n", best, (int)(1920L * 1080 * 4 / best));
  watchdog(1);
  {                                          /* past the picture's memory: stopped, and it recovers */
    unsigned long at = picture.bytes - 64 * 256;
    struct list rcl = { lists.cpu, lists.gpu, 0, 8192, 0 }, tile = { lists.cpu + 8192, lists.gpu + 8192, 0, 256, 0 };
    struct list none = { 0, 0, 0, 0, 0 };
    clear_lists(pi5, bins.gpu, &rcl, &tile, &none, picture.gpu + (unsigned int)at, 256, 64, 128, 0xFFFFFFFF, 0);
    if (run(&none, &rcl, 0, 0, &us) == 0 || !faulted) { failure("rung 8: a write outside its memory not caught"); return 8; }
    say("rung 8: a write outside its memory caught: MMU %08x at %08x\n", HUB(MMU_CTL), HUB(MMU_VIO_ADDR));
    if (again() < 0 || fill("rung 8: reset, then a tile", 4096, 256, 64, 64, 0xFFCC6633, 0, 1) < 0) return 8;
  }
  snprintf(state_text, sizeof state_text, "V3D %d.%d: its tests passed, 1920 x 1080 filled in %d us",
           ver / 10, ver % 10, best);
  return 0;
}

/* ---- its registers mapped ---- */

static int registers(void)
{
  if (!hub) {
    pm = mynos_mapPhysical(pi5 ? 0x107D200000UL : 0xFE100000UL, 1);
    if (pi5) {
      hub = mynos_mapPhysical(0x1002000000UL, 4);
      core = mynos_mapPhysical(0x1002008000UL, 6);
      sms = mynos_mapPhysical(0x1002030000UL, 1);
      if (sms) sms += 0x800 / 4;
    } else {
      hub = mynos_mapPhysical(0xFEC00000UL, 4);
      core = mynos_mapPhysical(0xFEC04000UL, 4);
      asb = mynos_mapPhysical(0xFEC11000UL, 1);
    }
    if (!pm || !hub || !core || !(pi5 ? sms : asb)) { say("its registers not mapped\n"); hub = NULL; return -1; }
  }
  return 0;
}

/* ---- render/1's backend: programs' jobs ---- */

enum { ENGINE_CL, ENGINE_TFU, ENGINE_CSD };
/* a job's words. CL: the binning list's start and end (none: equal), the
   render list's, the tiles' memory, its size, the tiles' state, flags
   (1: what shaders wrote reaches memory). TFU: IIA IIS ICA IUA IOA IOC
   IOS COEF0-3 ICFG. CSD: its seven words. Every address in them goes
   through the session's table. */

/* On, unless /etc/drivers/gpuv3d says "off". Read at each use: the disk is
   not there yet when gpud starts */
static int allowed(void)
{
  char word[8];
  return !mynos_switch("gpuv3d", word, sizeof word) || strcmp(word, "off") != 0;
}

/* the ladder, once: at the first program's use, not at gpud's start, so
   that a V3D that stops the board cannot do it at every start */
static int tested;                         /* 1: passed; -1: not */
static void test(void)
{
  int r;
  long long t0 = now_us();
  watchdog(1);
  r = ladder();
  watchdog(0);
  if (r) snprintf(state_text, sizeof state_text, "not up: stopped at rung %d (the log says how)", r);
  off();
  tested = r ? -1 : 1;
  say("%s (%d ms)\n", state_text, (int)((now_us() - t0) / 1000));
}

static int r_up(void)
{
  int r;
  if (!allowed() || registers() < 0) return -1;
  if (!tested) test();
  if (tested < 0) return -1;
  watchdog(1);
  if ((r = power_up(1)) == 0) {
    HUB(HUB_INT_MSK_SET) = ~0u; HUB(HUB_INT_CLR) = ~0u;
    CORE(CTL_INT_MSK_SET) = ~0u; CORE(CTL_INT_CLR) = ~0u;
    barrier();
    (void)HUB(HUB_IDENT1); (void)CORE(CTL_IDENT0);   /* (one that never ends: the watchdog still on) */
  }
  watchdog(0);
  table_now = 0;
  if (r < 0) off();
  return r;
}

static int r_identity(unsigned int * out, int max)
{
  if (max < 7) return 0;
  out[0] = HUB(HUB_UIFCFG); out[1] = HUB(HUB_IDENT1); out[2] = HUB(HUB_IDENT2); out[3] = HUB(HUB_IDENT3);
  out[4] = CORE(CTL_IDENT0); out[5] = CORE(CTL_IDENT1); out[6] = CORE(CTL_IDENT2);
  return 7;
}

static void r_map(volatile void * t, unsigned long long gpu, const unsigned long * phys, unsigned int n)
{
  volatile unsigned int * p = (volatile unsigned int *)t + (gpu >> 12);
  unsigned int i;
  for (i = 0; i < n; i++) p[i] = phys ? PTE_WRITE | PTE_VALID | (unsigned int)(phys[i] >> 12) : 0;
  barrier();
}

/* what the shaders wrote, out of the caches: 0, or -1 */
static int cleaned(void)
{
  CORE(CTL_L2TCACTL) = 1u << 8;
  barrier();
  if (wait_for(&CORE(CTL_L2TCACTL), 1u << 8, 0, 100000) < 0) return -1;
  CORE(CTL_L2TCACTL) = 1 | 2u << 1;
  barrier();
  return wait_for(&CORE(CTL_L2TCACTL), 1, 0, 100000);
}

/* an interrupt's bit: 0; -1: a fault, or a second without progress (ten in
   all). Spinning first (a job is short), then asleep between looks */
static int r_wait(volatile unsigned int * sts, unsigned int bit, volatile unsigned int * at, volatile unsigned int * ret,
                  unsigned int (*more)(void *, int, unsigned int *), void * session, int * k)
{
  long long t0 = now_us(), look = t0;
  unsigned int a = at ? *at : 0, b = ret ? *ret : 0;
  for (;;) {
    long long t = now_us();
    if (HUB(HUB_INT_STS) & HUB_INT_FAULTS) return -1;
    if (*sts & bit) return 0;
    if (more && (CORE(CTL_INT_STS) & INT_OUTOMEM)) {
      unsigned int bytes = 0, gpu = more(session, (*k)++, &bytes);
      if (!gpu || mmu_flush() < 0) return -1;
      CORE(CTL_INT_CLR) = INT_OUTOMEM;
      CORE(PTB_BPOA) = gpu; barrier();
      CORE(PTB_BPOS) = bytes; barrier();
    }
    if (t - look > 1000000) {
      if (t - t0 > 10000000 || !at || (*at == a && *ret == b)) return -1;
      a = *at; b = *ret; look = t;
    }
    if (t - t0 > 1000) mynos_sleep(1000);
  }
}

static int r_job(int engine, const unsigned int * w, int n, unsigned int (*more)(void *, int, unsigned int *), void * session)
{
  int k = 0, i;
  CORE(CTL_INT_CLR) = ~0u; HUB(HUB_INT_CLR) = ~0u;
  caches_dropped();
  if (engine == ENGINE_CL && n == 8) {
    if (w[0] != w[1]) {
      CORE(PTB_BPOS) = 0;
      CORE(CLE_CT0QMA) = w[4]; CORE(CLE_CT0QMS) = w[5];
      CORE(CLE_CT0QTS) = w[6] | 2;
      CORE(CLE_CT0QBA) = w[0]; barrier();
      CORE(CLE_CT0QEA) = w[1]; barrier();
      if (r_wait(&CORE(CTL_INT_STS), INT_FLDONE, &CORE(CLE_CT0CA), &CORE(CLE_CT0RA), more, session, &k) < 0) return -1;
      caches_dropped();
    }
    CORE(CLE_CT1QBA) = w[2]; barrier();
    CORE(CLE_CT1QEA) = w[3]; barrier();
    if (r_wait(&CORE(CTL_INT_STS), INT_FRDONE, &CORE(CLE_CT1CA), &CORE(CLE_CT1RA), NULL, NULL, NULL) < 0) return -1;
    return w[7] & 1 ? cleaned() : 0;
  }
  if (engine == ENGINE_TFU && n == 12) {
    static const unsigned short at71[] = { 0x70C, 0x714, 0x710, 0x718, 0x720, 0x71C, 0x724, 0x728, 0x72C, 0x730, 0x734, 0x708 };
    static const unsigned short at42[] = { 0x40C, 0x414, 0x410, 0x418, 0x41C, 0, 0x420, 0x424, 0x428, 0x42C, 0x430, 0x408 };
    for (i = 0; i < 12; i++) {
      unsigned int o = pi5 ? at71[i] : at42[i];
      if (i == 11) barrier();
      if (o) HUB(o) = w[i] | (i == 11);           /* (ICFG last: it starts; its bit 0: say when done) */
    }
    barrier();
    return r_wait(&HUB(HUB_INT_STS), HUB_INT_TFUC, NULL, NULL, NULL, NULL, NULL);
  }
  if (engine == ENGINE_CSD && n == 7) {
    unsigned int q = pi5 ? 0x930 : 0x904, now = pi5 ? 0x968 : 0x930;
    for (i = 1; i < 7; i++) CORE(q + 4 * i) = w[i];
    if (pi5) CORE(0x94C) = 0;
    barrier();
    CORE(q) = w[0]; barrier();
    if (r_wait(&CORE(CTL_INT_STS), pi5 ? 1u << 6 : 1u << 7, &CORE(now), &CORE(now), NULL, NULL, NULL) < 0) return -1;
    return cleaned();
  }
  return -1;
}

static int r_run(unsigned long table, int dirty, int engine, const unsigned int * w, int n,
                 unsigned int (*more)(void *, int, unsigned int *), void * session)
{
  static int said;
  int r;
  if (!scratch.cpu && ram(&scratch, 4096) < 0) return -1;
  if (table != table_now) {
    if (table_now && cleaned() < 0) say("its caches do not empty\n");   /* (another program's, by its own table) */
    table_now = table;
    r = core_up();
  } else r = dirty ? mmu_flush() : 0;
  if (r == 0) { drawn = 1; r = r_job(engine, w, n, more, session); }
  if (r == 0) return 0;
  if (said++ < 20) failure(engine == ENGINE_CL ? "a drawing" : engine == ENGINE_TFU ? "a texture's layout" : "a computation");
  drawn = 0;
  if (again() < 0) say("it does not come back from its reset\n");
  return -1;
}

static const struct render_backend backend = {
  "v3d", 3, 4 << 20, 1ull << 32, r_up, off, r_identity, r_map, r_run
};

/* ---- for gpud.c ---- */

int v3_probe(void)
{
  unsigned int m[8] __attribute__((aligned(16))) = { 28, 0, 0x00010002, 4, 0, 0, 0 };   /* the board's revision */
  if (mynos_piFirmware(m, 28) != 0 || !(m[4] & 0x80000000u) || !(m[5] & 1u << 23)) return -1;
  switch (m[5] >> 12 & 15) {                 /* its processor */
  case 3: pi5 = 0; return 0;                 /* BCM2711 */
  case 4: pi5 = 1; return 0;                 /* BCM2712 */
  }
  return -1;
}

/* at gpud's start only served, nothing of the V3D touched; by "gpud again"
   its tests, now */
void v3_up(void)
{
  static int started;
  if (started++ && allowed() && registers() == 0) {
    render_hold();
    test();
    render_free();
  }
  render_serve(&backend);
}

static void off(void)
{
  if (!clocked) return;
  watchdog(1);
  /* (the programs' memory may be anybody's next: nothing written late) */
  if (drawn && cleaned() < 0) say("its caches do not empty\n");
  drawn = 0;
  if (pi5) { SMS(SMS_TEE_CS) = 1u << 30; barrier(); wait_for(&SMS(SMS_TEE_CS), 15, 13, 100000); }
  if (!pi5) { bridge(0x08, 0); bridge(0x0C, 0); }   /* (closed before the reset, as Linux does: left open, the
                                                         next read of a register never ends) */
  PM(grafx()) = PM_PASSWORD | (grafx_was & 0xFFFFFFu);
  barrier();
  { unsigned int v; if (rate_was) property(TAG_SET_RATE, CLOCK_V3D, rate_was, 0, &v);
    property(TAG_SET_STATE, CLOCK_V3D, clock_was & 1, 0, &v); }
  clocked = 0;
  watchdog(0);
}

void v3_down(void) { render_hold(); off(); render_free(); }

void v3_name(char * out, int n) { snprintf(out, (size_t)n, "VideoCore %s (a Pi %d's V3D)", pi5 ? "VII" : "VI", pi5 ? 5 : 4); }
int v3_state(char * out, int n)
{
  *out = 0;
  if (!allowed()) { snprintf(out, (size_t)n, "/etc/drivers/gpuv3d"); return USAGE_OFF; }
  if (!tested) return USAGE_UNTRIED;
  if (tested < 0) { snprintf(out, (size_t)n, "%s", state_text); return USAGE_BROKEN; }
  return USAGE_WORKS;
}

void v3_status(char * out, int n)
{
  char a[80];
  v3_name(a, sizeof a);
  snprintf(out, (size_t)n, "%s: %s\n", a, allowed() ? state_text : "off (/etc/drivers/gpuv3d)");
  { int k = (int)strlen(out); if (k < n) render_status(out + k, n - k); }
}

#else

int v3_probe(void) { return -1; }
void v3_up(void) { }
void v3_down(void) { }
void v3_name(char * out, int n) { if (n) *out = 0; }
void v3_status(char * out, int n) { if (n) *out = 0; }
int v3_state(char * out, int n) { if (n) *out = 0; return 1; }

#endif
