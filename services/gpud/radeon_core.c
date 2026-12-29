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
 * radeon_core.c: gpud's core for a Radeon Palm (mynos-rawl.1;
 * doc/decisions/gpu.md): the GPU found and its registers mapped, the
 * registers' journal (each one's value before gpud's first write, given
 * back at the end), the memory controller's apertures checked, the GART
 * (VM context 0: a page table in gpud's video memory), gpud's video
 * memory (after displayd's), system memory for the GPU, the waits (a
 * cycle counter, calibrated: MyNOS's clock has 1 ms ticks, mynos-7pzz),
 * the firmware, the log (gpud.txt in this machine's hwinfo folder).
 *
 * Who touches what on the one PCI device (doc/decisions/gpu.md):
 * displayd's radeon.c the display controller (VGA 0x0300-0x033F, the
 * display FIFO 0x0BF0-0x0CBF, the CRTCs' blocks 0x6800-0x6FFF and
 * 0x7400-0x7BFF) and the video memory from the firmware's picture to 16
 * MB on; gpud the rest: the PCI command register's bus mastering, the
 * memory controller's VM (0x1400-0x15FF, 0x2000-0x2FFF: its apertures,
 * the L1 TLBs), the host data path's flush (0x5480), SRBM (0x0E00-0x0EFF),
 * the graphics block (0x8000-0xAFFF, its context registers 0x28000-),
 * the RLC (0x3F00-), the CP (0xC000-0xC1FF), the DMA engine (0xD000-),
 * UVD (0xEF00-0xF7FF, its module's). displayd's registers gpud only reads
 * (where the firmware's picture is: the split).
 *
 * Linux's radeon is the reference (MIT): evergreen.c's
 * evergreen_pcie_gart_enable, _tlb_flush, evergreen_mc_program (the
 * apertures only: the memory controller's window stays the firmware's).
 */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <mynos.h>
#include "radeon_int.h"
#include "radeon_regs.h"

#if defined __x86_64__ || defined __i386__

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write16(int bus, int dev, int fn, int reg, unsigned int v);

static volatile unsigned int * mmio;
static unsigned int mmio_bytes;
#define MM_INDEX 0x0000                      /* (registers past the mapped 64 KB, as Linux's radeon_mm_rreg) */
#define MM_DATA  0x0004
static pthread_mutex_t mm_lk = PTHREAD_MUTEX_INITIALIZER;

/* a register: directly in the first 64 KB, else through MM_INDEX and
   MM_DATA (the context registers, 0x28000-: Linux does the same past
   its BAR's size, RADEON_MIN_MMIO_SIZE) */
static unsigned int raw_r(unsigned int reg)
{
  unsigned int v;
  if (reg < mmio_bytes) return mmio[reg / 4];
  pthread_mutex_lock(&mm_lk);
  mmio[MM_INDEX / 4] = reg;
  v = mmio[MM_DATA / 4];
  pthread_mutex_unlock(&mm_lk);
  return v;
}

static void raw_w(unsigned int reg, unsigned int v)
{
  if (reg < mmio_bytes) { mmio[reg / 4] = v; return; }
  pthread_mutex_lock(&mm_lk);
  mmio[MM_INDEX / 4] = reg;
  mmio[MM_DATA / 4] = v;
  pthread_mutex_unlock(&mm_lk);
}
static struct rc_info info;
static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;     /* the journal, the allocators, the log */
static pthread_mutex_t seq_lk;                             /* rc_lock's (recursive) */

/* ---- the log ---- */

static FILE * trace;
static int trace_tried;

static void file_line(const char * line)
{
  if (!trace && !trace_tried) {
    char d[200], f[240];
    trace_tried = 1;
    if (mynos_hwinfoDir(d, sizeof d) == 0) {
      snprintf(f, sizeof f, "%s/gpud.txt", d);
      trace = fopen(f, "a");
      if (trace) fputs("---- gpud started ----\n", trace);
    }
  }
  if (trace) { fputs(line, trace); fflush(trace); }
}

void rc_trace(const char * fmt, ...)
{
  va_list a;
  char line[700];
  va_start(a, fmt);
  vsnprintf(line, sizeof line, fmt, a);
  va_end(a);
  pthread_mutex_lock(&lk);
  file_line(line);
  pthread_mutex_unlock(&lk);
}

void rc_say(const char * fmt, ...)
{
  va_list a;
  char line[700];
  size_t n;
  va_start(a, fmt);
  vsnprintf(line, sizeof line, fmt, a);
  va_end(a);
  n = strlen(line);
  if (!n || line[n - 1] != '\n') { if (n + 1 < sizeof line) { line[n] = '\n'; line[n + 1] = 0; } }
  mynos_log("gpud: %s", line);
  pthread_mutex_lock(&lk);
  file_line(line);
  pthread_mutex_unlock(&lk);
}

void rc_dump(unsigned int a, unsigned int bytes, const char * what)
{
  char line[256];
  int n = 0, len = 0;
  unsigned int e = a + bytes;
  if (!mmio) return;
  rc_trace("%s, %05x-%05x (nonzero words):\n", what, a, e - 1);
  for (; a < e; a += 4) {
    unsigned int v = raw_r(a);
    if (!v) continue;
    len += snprintf(line + len, sizeof line - (size_t)len, " %05x=%08x", a, v);
    if (++n == 6) { rc_trace("%s\n", line); n = 0; len = 0; }
  }
  if (n) rc_trace("%s\n", line);
}

/* ---- time: the cycle counter ---- */

static unsigned long long tsc(void)
{
  unsigned int lo, hi;
  __asm__ __volatile__("rdtsc" : "=a"(lo), "=d"(hi));
  return (unsigned long long)hi << 32 | lo;
}

static unsigned long long per_us = 1000, tsc0;   /* (1 GHz until calibrated) */

static long long mono_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

/* the counter's ticks per microsecond, against the 1 ms clock over 50 ms
   (as brcmsd's calibration: mynos-6k1h) */
static void calibrate(void)
{
  long long t0, t1;
  unsigned long long c0, c1;
  t0 = mono_us();
  while (mono_us() == t0) ;                    /* (a tick's edge) */
  t0 = mono_us(); c0 = tsc();
  while ((t1 = mono_us()) - t0 < 50000) mynos_sleep(5000);
  c1 = tsc();
  if (t1 > t0 && c1 > c0) per_us = (c1 - c0) / (unsigned long long)(t1 - t0);
  if (per_us < 100) per_us = 100;
  tsc0 = tsc();
}

unsigned long long rc_cycles(void) { return per_us; }

long long rc_now_us(void) { return (long long)((tsc() - tsc0) / per_us); }

void rc_udelay(unsigned int us)
{
  unsigned long long end = tsc() + (unsigned long long)us * per_us;
  while (tsc() < end) __asm__ __volatile__("pause");
}

int rc_wait_reg(unsigned int reg, unsigned int mask, unsigned int value, unsigned int us)
{
  long long end = rc_now_us() + us;
  int spins = 0;
  for (;;) {
    if ((raw_r(reg) & mask) == value) return 0;
    if (rc_now_us() > end) return (raw_r(reg) & mask) == value ? 0 : -1;
    if (++spins < 64) rc_udelay(1); else mynos_sleep(1000);
  }
}

int rc_wait_mem(const volatile unsigned int * p, unsigned int seq, unsigned int us)
{
  long long end = rc_now_us() + us;
  int spins = 0;
  for (;;) {
    __sync_synchronize();
    if ((int)(*p - seq) >= 0) return 0;
    if (rc_now_us() > end) return (int)(*p - seq) >= 0 ? 0 : -1;
    if (++spins < 64) rc_udelay(1); else mynos_sleep(1000);
  }
}

/* ---- registers and their journal ---- */

#define JMAX 4096
static struct { unsigned int reg, was; } journal[JMAX];
static int njournal;
static unsigned char seen[0x40000 / 4 / 8];   /* (a bit a register: in the journal) */
static int jfull;

static void journal_add(unsigned int reg)
{
  unsigned int i = reg / 4;
  if (reg >= 0x40000) return;
  if (seen[i / 8] & (1u << (i % 8))) return;
  if (njournal >= JMAX) { if (!jfull) { jfull = 1; rc_say("the registers' journal is full: some not given back\n"); } return; }
  seen[i / 8] |= (unsigned char)(1u << (i % 8));
  journal[njournal].reg = reg;
  journal[njournal].was = raw_r(reg);
  njournal++;
}

#define REG_OK(r) (mmio && (r) < 0x40000 && !((r) & 3))

unsigned int rc_rreg(unsigned int reg)
{
  if (!REG_OK(reg)) return 0xFFFFFFFFu;
  return raw_r(reg);
}

void rc_wreg_hot(unsigned int reg, unsigned int v)
{
  if (!REG_OK(reg)) return;
  pthread_mutex_lock(&lk);
  journal_add(reg);
  pthread_mutex_unlock(&lk);
  raw_w(reg, v);
}

void rc_wreg(unsigned int reg, unsigned int v)
{
  unsigned int old;
  if (!REG_OK(reg)) return;
  old = raw_r(reg);
  rc_wreg_hot(reg, v);
  rc_trace("  write %05x: %08x -> %08x (reads %08x)\n", reg, old, v, raw_r(reg));
}

void rc_wreg_pulse(unsigned int reg, unsigned int v)
{
  if (!REG_OK(reg)) return;
  raw_w(reg, v);
}

void rc_wreg_restore(unsigned int reg)
{
  int i;
  pthread_mutex_lock(&lk);
  for (i = njournal - 1; i >= 0; i--)
    if (journal[i].reg == reg) { raw_w(reg, journal[i].was); break; }
  pthread_mutex_unlock(&lk);
}

void rc_lock(void) { pthread_mutex_lock(&seq_lk); }
void rc_unlock(void) { pthread_mutex_unlock(&seq_lk); }

const struct rc_info * rc_info(void) { return &info; }

void rc_hdp_flush(void)
{
  __sync_synchronize();
  rc_wreg_pulse(HDP_MEM_COHERENCY_FLUSH_CNTL, 1);
  (void)rc_rreg(HDP_MEM_COHERENCY_FLUSH_CNTL);
}

void rc_state(const char * when)
{
  rc_say("state (%s): GRBM_STATUS %08x SE0 %08x, SRBM_STATUS %08x, SRBM_STATUS2 %08x, SRBM_READ_ERROR %08x; "
         "DMA_STATUS %08x, DMA_RB_CNTL %08x RPTR %08x WPTR %08x; CP_STAT %08x, CP_ME_CNTL %08x, CP_RB_RPTR %08x "
         "WPTR %08x, CP_BUSY_STAT %08x, STALLED %08x %08x; VM_L2_STATUS %08x, VM_CONTEXT0_CNTL %08x, "
         "VM_CONTEXT1 fault %08x at %08x\n", when,
         rc_rreg(GRBM_STATUS), rc_rreg(GRBM_STATUS_SE0), rc_rreg(SRBM_STATUS), rc_rreg(SRBM_STATUS2),
         rc_rreg(SRBM_READ_ERROR), rc_rreg(DMA_STATUS_REG), rc_rreg(DMA_RB_CNTL), rc_rreg(DMA_RB_RPTR),
         rc_rreg(DMA_RB_WPTR), rc_rreg(CP_STAT), rc_rreg(CP_ME_CNTL), rc_rreg(CP_RB_RPTR), rc_rreg(CP_RB_WPTR),
         rc_rreg(CP_BUSY_STAT), rc_rreg(CP_STALLED_STAT1), rc_rreg(CP_STALLED_STAT2), rc_rreg(VM_L2_STATUS),
         rc_rreg(VM_CONTEXT0_CNTL), rc_rreg(VM_CONTEXT1_PROTECTION_FAULT_STATUS),
         rc_rreg(VM_CONTEXT1_PROTECTION_FAULT_ADDR));
}

/* ---- the GPU found ---- */

static unsigned int pci_cmd_was;
static int bme_set;
static unsigned long long fb_start, fb_end;   /* the memory controller's window for the video memory */
static unsigned long disp_lo, disp_hi;        /* displayd's part (offsets in the video memory) */
static unsigned long mine_lo, mine_hi;        /* gpud's */

void rc_display_part(unsigned long * start, unsigned long * end) { *start = disp_lo; *end = disp_hi; }

int rc_probe(void)
{
  int bus, dev, found = 0;
  unsigned int id = 0, b[6], i, cmd, fbloc, memsz;
  unsigned long mm;
  unsigned long surf_lo = ~0ul, surf_hi = 0;
  static const unsigned int crtc[2] = { 0, 0xC00 };   /* (displayd's radeon.c: CRTC0's and CRTC1's blocks) */
  pthread_mutexattr_t ma;
  pthread_mutexattr_init(&ma);
  pthread_mutexattr_settype(&ma, PTHREAD_MUTEX_RECURSIVE);
  pthread_mutex_init(&seq_lk, &ma);
  for (bus = 0; bus < 8 && !found; bus++)
    for (dev = 0; dev < 32; dev++) {
      unsigned int v = pci_read32(bus, dev, 0, 0);
      if ((v & 0xFFFF) == 0x1002 && (pci_read32(bus, dev, 0, 8) >> 24) == 0x03) { id = v; found = 1; break; }
    }
  if (!found) { mynos_log("gpud: no AMD GPU (PCI 1002, class 03) on buses 0-7\n"); return -1; }
  bus--;
  info.device = (unsigned short)(id >> 16);
  info.revision = (unsigned char)pci_read32(bus, dev, 0, 8);
  info.bus = bus; info.dev = dev; info.fn = 0;
  if (info.device < 0x9802 || info.device > 0x980A) {
    mynos_log("gpud: AMD %04x at %02x:%02x.0: not a Palm (1002:9802-980A): nothing for gpud yet\n", info.device, bus, dev);
    return -1;
  }
  info.family = "PALM";
  calibrate();
  cmd = pci_read32(bus, dev, 0, 4) & 0xFFFF;
  pci_cmd_was = cmd;
  for (i = 0; i < 6; i++) b[i] = pci_read32(bus, dev, 0, 0x10 + 4 * (int)i);
  rc_say("AMD Radeon 1002:%04x (Palm: Evergreen's 3D, DCE 4.1, UVD 2.2) at %02x:%02x.0, revision %02x, subsystem %08x, "
         "PCI command %04x (memory %s, bus mastering %s), BARs %08x %08x %08x %08x %08x %08x; the cycle counter "
         "%llu MHz\n", info.device, bus, dev, info.revision, pci_read32(bus, dev, 0, 0x2C), cmd,
         cmd & 2 ? "on" : "off", cmd & 4 ? "on" : "off", b[0], b[1], b[2], b[3], b[4], b[5], per_us);
  info.aperture = b[0] & ~0xFul;
  if ((b[0] & 6) == 4) {
#if defined __x86_64__
    info.aperture |= (unsigned long)b[1] << 32;
#else
    if (b[1]) { rc_say("the aperture above 4 GB: not on i386\n"); return -1; }
#endif
  }
  mm = b[2] & ~0xFul;
  if ((b[2] & 1) || !mm || (b[2] & 6) == 4 || !(cmd & 2)) {
    rc_say("the registers' BAR (config 0x18) %08x not a 32-bit memory BAR, or memory decoding off: nothing done\n", b[2]);
    return -1;
  }
  /* 64 KB mapped (as displayd's radeon.c), the registers past it (the
     context registers, 0x28000-0x28FFF) through MM_INDEX: the BAR's size
     is not sized here (that moves the BAR while displayd draws) */
  mmio_bytes = 0x10000;
  if (!(mmio = mynos_mapPhysical(mm, 16))) { rc_say("its registers at %lx not mapped\n", mm); return -1; }
  if (rc_rreg(GRBM_STATUS) == 0xFFFFFFFFu && rc_rreg(MC_VM_FB_LOCATION) == 0xFFFFFFFFu) {
    rc_say("its registers read all ones: nothing done\n");
    return -1;
  }
  fbloc = rc_rreg(MC_VM_FB_LOCATION);
  memsz = rc_rreg(CONFIG_MEMSIZE);
  fb_start = (unsigned long long)(fbloc & 0xFFFF) << 24;
  fb_end = ((unsigned long long)(fbloc >> 16) << 24) | 0xFFFFFF;
  info.vram_start = fb_start;
  info.vram_size = fb_end >= fb_start ? fb_end - fb_start + 1 : 0;
  if (memsz && memsz < info.vram_size) info.vram_size = memsz;
  /* the aperture's size: the part of the video memory the processor
     reaches (not sized here: decoding off while displayd's picture is
     read; HDP_NONSURFACE_SIZE says the host path's) */
  info.aperture_size = (unsigned long)info.vram_size;
  if (info.aperture_size > (256ul << 20)) info.aperture_size = 256ul << 20;
  rc_say("memory controller: MC_VM_FB_LOCATION %08x (video memory %llx-%llx), CONFIG_MEMSIZE %08x, MC_FUS_VM_FB_OFFSET %08x, "
         "HDP_NONSURFACE_BASE %08x INFO %08x SIZE %08x, system aperture %08x-%08x default %08x, AGP %08x-%08x base %08x, "
         "MC_SHARED_CHMAP %08x, FUS_MC_ARB_RAMCFG %08x, BIF_FB_EN %08x, HDP_HOST_PATH_CNTL %08x, HDP_MISC_CNTL %08x\n",
         fbloc, fb_start, fb_end, memsz, rc_rreg(MC_FUS_VM_FB_OFFSET), rc_rreg(HDP_NONSURFACE_BASE),
         rc_rreg(HDP_NONSURFACE_INFO), rc_rreg(HDP_NONSURFACE_SIZE), rc_rreg(MC_VM_SYSTEM_APERTURE_LOW_ADDR),
         rc_rreg(MC_VM_SYSTEM_APERTURE_HIGH_ADDR), rc_rreg(MC_VM_SYSTEM_APERTURE_DEFAULT_ADDR), rc_rreg(MC_VM_AGP_BOT),
         rc_rreg(MC_VM_AGP_TOP), rc_rreg(MC_VM_AGP_BASE), rc_rreg(MC_SHARED_CHMAP), rc_rreg(FUS_MC_ARB_RAMCFG),
         rc_rreg(BIF_FB_EN), rc_rreg(HDP_HOST_PATH_CNTL), rc_rreg(HDP_MISC_CNTL));
  rc_say("VM: VM_L2_CNTL %08x CNTL2 %08x CNTL3 %08x STATUS %08x, VM_CONTEXT0_CNTL %08x (table %08x, %08x-%08x), "
         "VM_CONTEXT1_CNTL %08x, L1 TLBs MD %08x %08x %08x MB %08x %08x %08x %08x\n",
         rc_rreg(VM_L2_CNTL), rc_rreg(VM_L2_CNTL2), rc_rreg(VM_L2_CNTL3), rc_rreg(VM_L2_STATUS), rc_rreg(VM_CONTEXT0_CNTL),
         rc_rreg(VM_CONTEXT0_PAGE_TABLE_BASE_ADDR), rc_rreg(VM_CONTEXT0_PAGE_TABLE_START_ADDR),
         rc_rreg(VM_CONTEXT0_PAGE_TABLE_END_ADDR), rc_rreg(VM_CONTEXT1_CNTL), rc_rreg(FUS_MC_VM_MD_L1_TLB0_CNTL),
         rc_rreg(FUS_MC_VM_MD_L1_TLB0_CNTL + 4), rc_rreg(FUS_MC_VM_MD_L1_TLB0_CNTL + 8), rc_rreg(MC_VM_MB_L1_TLB0_CNTL),
         rc_rreg(MC_VM_MB_L1_TLB0_CNTL + 4), rc_rreg(MC_VM_MB_L1_TLB0_CNTL + 8), rc_rreg(MC_VM_MB_L1_TLB0_CNTL + 12));
  rc_say("engines as found: GRBM_STATUS %08x, SRBM_STATUS %08x %08x, CP_ME_CNTL %08x, CP_RB_CNTL %08x, CP_STAT %08x, "
         "RLC_CNTL %08x, DMA_RB_CNTL %08x, DMA_CNTL %08x, DMA_STATUS %08x, GB_ADDR_CONFIG %08x, GB_BACKEND_MAP %08x, "
         "CC_RB_BACKEND_DISABLE %08x, CC_GC_SHADER_PIPE_CONFIG %08x, SQ_CONFIG %08x\n",
         rc_rreg(GRBM_STATUS), rc_rreg(SRBM_STATUS), rc_rreg(SRBM_STATUS2), rc_rreg(CP_ME_CNTL), rc_rreg(CP_RB_CNTL),
         rc_rreg(CP_STAT), rc_rreg(RLC_CNTL), rc_rreg(DMA_RB_CNTL), rc_rreg(DMA_CNTL), rc_rreg(DMA_STATUS_REG),
         rc_rreg(GB_ADDR_CONFIG), rc_rreg(GB_BACKEND_MAP), rc_rreg(CC_RB_BACKEND_DISABLE),
         rc_rreg(CC_GC_SHADER_PIPE_CONFIG), rc_rreg(SQ_CONFIG));
  rc_dump(0x1400, 0x200, "VM");
  rc_dump(0x2000, 0x300, "the memory controller");
  rc_dump(0x2600, 0x300, "the memory controller (Fusion)");
  rc_dump(0x2C00, 0x400, "the host data path");
  rc_dump(0xD000, 0x100, "the DMA engine");
  rc_dump(0xC100, 0x100, "the CP");
  rc_dump(0x8000, 0x100, "GRBM");
  /* displayd's part of the video memory: from the firmware's pictures
     (each CRTC's that is on) to 16 MB after them; gpud's from there to
     the aperture's end (what the processor reaches: the page table, the
     shaders, the tests) */
  for (i = 0; i < 2; i++) {
    unsigned int o = crtc[i];
    unsigned long long s = (unsigned long long)rc_rreg(0x681C + o) << 32 | (rc_rreg(0x6810 + o) & 0xFFFFFF00u);
    if (!(rc_rreg(0x6E70 + o) & 1) || !(rc_rreg(0x6800 + o) & 1)) continue;   /* (CRTC_CONTROL, GRPH_ENABLE) */
    if (s < fb_start || s > fb_end) continue;
    if (s - fb_start < surf_lo) surf_lo = (unsigned long)(s - fb_start);
    if (s - fb_start > surf_hi) surf_hi = (unsigned long)(s - fb_start);
  }
  if (surf_lo == ~0ul) { surf_lo = 0; surf_hi = 0; }
  disp_lo = surf_lo & ~0xFFFFFul;
  disp_hi = ((surf_hi + (16ul << 20)) + 0xFFFFFul) & ~0xFFFFFul;
  mine_lo = disp_hi;
  mine_hi = (unsigned long)info.vram_size;
  if (mine_hi > info.aperture_size) mine_hi = info.aperture_size;
  rc_say("the video memory: %llu MB at %llx (the processor's at %lx); displayd's %lx-%lx (its picture, its cursor), "
         "gpud's %lx-%lx\n", info.vram_size >> 20, fb_start, info.aperture, disp_lo, disp_hi, mine_lo, mine_hi);
  if (mine_hi <= mine_lo + (4ul << 20)) { rc_say("no video memory for gpud after displayd's: nothing done\n"); return -1; }
  return 0;
}

/* ---- gpud's video memory: first fit, in 4 KB ---- */

#define VMAX 128
static struct { unsigned long off, bytes; int used; } vblk[VMAX];
static int nvblk;

int rc_vram_alloc(unsigned long bytes, unsigned long align, const char * who, struct rc_mem * m)
{
  unsigned long at = mine_lo;
  int i, k = -1;
  if (align < 4096) align = 4096;
  bytes = (bytes + 4095) & ~4095ul;
  pthread_mutex_lock(&lk);
  for (;;) {                                         /* (the lowest place free of every block in use) */
    int moved = 0;
    at = (at + align - 1) & ~(align - 1);
    for (i = 0; i < nvblk; i++)
      if (vblk[i].used && at < vblk[i].off + vblk[i].bytes && vblk[i].off < at + bytes) {
        at = vblk[i].off + vblk[i].bytes; moved = 1; break;
      }
    if (!moved) break;
  }
  if (at + bytes > mine_hi) { pthread_mutex_unlock(&lk); rc_say("video memory: no %lu KB for %s\n", bytes >> 10, who); return -1; }
  for (i = 0; i < nvblk; i++) if (!vblk[i].used) { k = i; break; }
  if (k < 0 && nvblk < VMAX) k = nvblk++;
  if (k < 0) { pthread_mutex_unlock(&lk); return -1; }
  vblk[k].off = at; vblk[k].bytes = bytes; vblk[k].used = 1;
  pthread_mutex_unlock(&lk);
  m->gpu = info.vram_start + at;
  m->phys = info.aperture + at;
  m->bytes = bytes;
  m->cpu = mynos_mapFramebuffer(m->phys, (int)(bytes / 4096));
  if (!m->cpu) {
    pthread_mutex_lock(&lk); vblk[k].used = 0; pthread_mutex_unlock(&lk);
    rc_say("video memory: %s's %lu KB at %lx not mapped\n", who, bytes >> 10, m->phys);
    return -1;
  }
  rc_trace("video memory: %lu KB at +%lx (GPU %llx) for %s\n", bytes >> 10, at, m->gpu, who);
  return 0;
}

void rc_vram_free(struct rc_mem * m)
{
  int i;
  unsigned long off = (unsigned long)(m->gpu - info.vram_start);
  pthread_mutex_lock(&lk);
  for (i = 0; i < nvblk; i++) if (vblk[i].used && vblk[i].off == off) vblk[i].used = 0;
  pthread_mutex_unlock(&lk);
  /* (the mapping stays: MyNOS has no unmap of a device's memory; the
     next allocation of the same place maps it again) */
  m->cpu = NULL;
}

int rc_aperture_gpu(unsigned long phys, unsigned long bytes, unsigned long long * gpu)
{
  if (phys >= info.aperture && phys + bytes <= info.aperture + info.aperture_size && phys + bytes > phys) {
    *gpu = info.vram_start + (phys - info.aperture);
    return 0;
  }
  return -1;
}

/* ---- the GART ---- */

#define GTT_PAGES 32768                          /* 128 MB: the screen, back, a video's pictures and pools */
static struct rc_mem pt_mem;                     /* the page table, in gpud's video memory */
static volatile unsigned long long * pt;
static unsigned char gtt_used[GTT_PAGES / 8];
static int gart_on;
static void * dummy;
static unsigned long dummy_phys;
static struct rc_mem vram_scratch;               /* the system aperture's default page */

int rc_gart_live(void) { return gart_on; }
unsigned long long rc_dummy_gpu(void) { return info.gtt_start; }   /* (entry 0: the dummy page) */

static int tlb_flush(void)
{
  int i;
  rc_hdp_flush();
  rc_wreg_pulse(VM_CONTEXT0_REQUEST_RESPONSE, 1);          /* REQUEST_TYPE(1) */
  for (i = 0; i < 2000; i++) {
    unsigned int t = (rc_rreg(VM_CONTEXT0_REQUEST_RESPONSE) & 0xF0) >> 4;
    if (t == 2) return -1;
    if (t) return 0;
    rc_udelay(1);
  }
  return -1;
}

static void pte(unsigned int i, unsigned long long phys)
{
  pt[i] = (phys & ~0xFFFull) | PTE_VALID | PTE_SYSTEM | PTE_SNOOPED | PTE_READABLE | PTE_WRITEABLE;
}

int rc_gart_map(unsigned long phys, unsigned long bytes, unsigned long long * gpu)
{
  unsigned int n = (unsigned int)((bytes + 4095) / 4096), i, run = 0, at = 0;
  if (!gart_on || !n || (phys & 4095)) return -1;
  pthread_mutex_lock(&lk);
  for (i = 1; i < GTT_PAGES; i++) {                 /* (entry 0 is the dummy page's) */
    if (gtt_used[i / 8] & (1u << (i % 8))) { run = 0; continue; }
    if (!run) at = i;
    if (++run == n) break;
  }
  if (run < n) { pthread_mutex_unlock(&lk); rc_say("GART: no room for %u pages\n", n); return -1; }
  for (i = at; i < at + n; i++) {
    gtt_used[i / 8] |= (unsigned char)(1u << (i % 8));
    pte(i, (unsigned long long)phys + (unsigned long long)(i - at) * 4096);
  }
  pthread_mutex_unlock(&lk);
  __sync_synchronize();
  (void)pt[at];                                     /* (the write-combining buffers out) */
  if (tlb_flush() < 0) rc_say("GART: the TLB's flush not answered (VM_CONTEXT0_REQUEST_RESPONSE %08x)\n",
                              rc_rreg(VM_CONTEXT0_REQUEST_RESPONSE));
  *gpu = info.gtt_start + (unsigned long long)at * 4096;
  return 0;
}

void rc_gart_unmap(unsigned long long gpu, unsigned long bytes)
{
  unsigned int n = (unsigned int)((bytes + 4095) / 4096), at, i;
  if (!gart_on || gpu < info.gtt_start) return;
  at = (unsigned int)((gpu - info.gtt_start) / 4096);
  pthread_mutex_lock(&lk);
  for (i = at; i < at + n && i < GTT_PAGES; i++) {
    gtt_used[i / 8] &= (unsigned char)~(1u << (i % 8));
    pte(i, dummy_phys);
  }
  pthread_mutex_unlock(&lk);
  __sync_synchronize();
  tlb_flush();
}

/* system memory: pieces of DMA memory, given back to a pool (never
   freed by MyNOS) */
#define SMAX 64
static struct { void * cpu; unsigned long phys, bytes; int used; } spool[SMAX];
static int nspool;

int rc_sys_alloc(unsigned long bytes, const char * who, struct rc_mem * m)
{
  int i, k = -1;
  void * p = NULL;
  unsigned long phys = 0;
  bytes = (bytes + 4095) & ~4095ul;
  pthread_mutex_lock(&lk);
  for (i = 0; i < nspool; i++)
    if (!spool[i].used && spool[i].bytes == bytes) { k = i; spool[i].used = 1; p = spool[i].cpu; phys = spool[i].phys; break; }
  pthread_mutex_unlock(&lk);
  if (k < 0) {
    if (bytes / 4096 > 4096 || !(p = mynos_dmaAlloc((int)(bytes / 4096), &phys))) {
      rc_say("system memory: no %lu KB in one piece for %s\n", bytes >> 10, who);
      return -1;
    }
    pthread_mutex_lock(&lk);
    if (nspool < SMAX) { k = nspool++; spool[k].cpu = p; spool[k].phys = phys; spool[k].bytes = bytes; spool[k].used = 1; }
    pthread_mutex_unlock(&lk);
  } else memset(p, 0, bytes);
  m->cpu = p; m->phys = phys; m->bytes = bytes;
  if (rc_gart_map(phys, bytes, &m->gpu) < 0) { rc_sys_free(m); return -1; }
  rc_trace("system memory: %lu KB at %lx (GART %llx) for %s\n", bytes >> 10, phys, m->gpu, who);
  return 0;
}

void rc_sys_free(struct rc_mem * m)
{
  int i;
  if (m->gpu) rc_gart_unmap(m->gpu, m->bytes);
  pthread_mutex_lock(&lk);
  for (i = 0; i < nspool; i++) if (spool[i].used && spool[i].phys == m->phys) spool[i].used = 0;
  pthread_mutex_unlock(&lk);
  m->cpu = NULL; m->gpu = 0;
}

int rc_gart_up(void)
{
  unsigned long long lo, hi, agp_lo, agp_hi;
  unsigned int tmp, i, agp_top, agp_bot;
  if (gart_on) return 0;
#define GREFUSE(...) do { rc_say("GART: " __VA_ARGS__); rc_give_back(); return -1; } while (0)
  /* bus mastering: the GPU reads and writes system memory (the GART's
     pages) by itself; a firmware that never needed it may leave it off
     (a first suspect of round 15's: the DMA engine's first write never
     done) */
  if (!(pci_cmd_was & 4)) {
    pci_write16(info.bus, info.dev, info.fn, 4, (pci_cmd_was | 4) & 0xFFFF);
    bme_set = 1;
    rc_say("PCI: bus mastering on (command %04x -> %04x)\n", pci_cmd_was, pci_read32(info.bus, info.dev, info.fn, 4) & 0xFFFF);
  }
  /* the GART's window after the video memory's (radeon_gtt_location),
     clear of the system aperture and of AGP's */
  info.gtt_size = (unsigned long long)GTT_PAGES * 4096;
  info.gtt_start = (fb_end + 1 + 0xFFFFFFull) & ~0xFFFFFFull;
  if (info.gtt_start + info.gtt_size > (1ull << 40)) GREFUSE("its window past 40 bits\n");
  if (!(dummy = mynos_dmaAlloc(1, &dummy_phys))) GREFUSE("no dummy page\n");
  if (rc_vram_alloc((unsigned long)GTT_PAGES * 8, 65536, "the GART's page table", &pt_mem) < 0) GREFUSE("no page table\n");
  pt = (volatile unsigned long long *)pt_mem.cpu;
  if (rc_vram_alloc(4096, 4096, "the system aperture's default page", &vram_scratch) < 0) GREFUSE("no scratch page\n");
  memset(gtt_used, 0, sizeof gtt_used);
  gtt_used[0] = 1;
  for (i = 0; i < GTT_PAGES; i++) pte(i, dummy_phys);
  __sync_synchronize();
  (void)pt[0];
  /* the system aperture (the addresses that are the memory controller's
     own, not translated): Linux makes it the video memory's window. With
     the L1 TLBs on in "not in the system aperture: translated" mode a
     firmware's narrower aperture would send the display's own reads of
     its picture through VM context 0 (round 15: the display's updates
     stuck after the DMA engine's try) */
  lo = (unsigned long long)rc_rreg(MC_VM_SYSTEM_APERTURE_LOW_ADDR) << 12;
  hi = (unsigned long long)rc_rreg(MC_VM_SYSTEM_APERTURE_HIGH_ADDR) << 12 | 0xFFF;
  if (!(lo <= fb_start && hi >= fb_end) || !(info.gtt_start + info.gtt_size <= lo || info.gtt_start > hi)) {
    /* (not the video memory's whole window, or over the GART's: the
       video memory's exactly, Linux's value) */
    rc_say("the system aperture %llx-%llx %s: made the video memory's %llx-%llx (Linux's evergreen_mc_program)\n",
           lo, hi, !(lo <= fb_start && hi >= fb_end) ? "does not cover the video memory" : "covers the GART's window",
           fb_start, fb_end);
    rc_wreg(MC_VM_SYSTEM_APERTURE_LOW_ADDR, (unsigned int)(fb_start >> 12));
    rc_wreg(MC_VM_SYSTEM_APERTURE_HIGH_ADDR, (unsigned int)(fb_end >> 12));
    rc_wreg(MC_VM_SYSTEM_APERTURE_DEFAULT_ADDR, (unsigned int)(vram_scratch.gpu >> 12));
    lo = fb_start; hi = fb_end;
  }
  if (!(info.gtt_start + info.gtt_size <= lo || info.gtt_start > hi)) GREFUSE("its window %llx in the system aperture\n", info.gtt_start);
  /* AGP's aperture (64 KB units on Evergreen): off if it covers the
     GART's window, as Linux leaves it */
  agp_top = rc_rreg(MC_VM_AGP_TOP); agp_bot = rc_rreg(MC_VM_AGP_BOT);
  agp_lo = (unsigned long long)agp_bot << 16; agp_hi = (unsigned long long)agp_top << 16 | 0xFFFF;
  if (agp_top >= agp_bot && !(info.gtt_start + info.gtt_size <= agp_lo || info.gtt_start > agp_hi)) {
    rc_say("AGP's aperture %llx-%llx over the GART's window: off (Linux's values)\n", agp_lo, agp_hi);
    rc_wreg(MC_VM_AGP_BASE, 0);
    rc_wreg(MC_VM_AGP_TOP, 0x0FFFFFFF);
    rc_wreg(MC_VM_AGP_BOT, 0x0FFFFFFF);
  }
  rc_say("GART: %llu MB at %llx, its table at %llx (video memory), the dummy page %lx\n",
         info.gtt_size >> 20, info.gtt_start, pt_mem.gpu, dummy_phys);
  /* evergreen_pcie_gart_enable */
  rc_wreg(VM_L2_CNTL, ENABLE_L2_CACHE | ENABLE_L2_FRAGMENT_PROCESSING | ENABLE_L2_PTE_CACHE_LRU_UPDATE_BY_WRITE |
                      EFFECTIVE_L2_QUEUE_SIZE(7));
  rc_wreg(VM_L2_CNTL2, 0);
  rc_wreg(VM_L2_CNTL3, BANK_SELECT(0) | CACHE_UPDATE_MODE(2));
  tmp = ENABLE_L1_TLB | ENABLE_L1_FRAGMENT_PROCESSING | SYSTEM_ACCESS_MODE_NOT_IN_SYS |
        SYSTEM_APERTURE_UNMAPPED_ACCESS_PASS_THRU | EFFECTIVE_L1_TLB_SIZE(5) | EFFECTIVE_L1_QUEUE_SIZE(5);
  for (i = 0; i < 3; i++) rc_wreg(FUS_MC_VM_MD_L1_TLB0_CNTL + 4 * i, tmp);
  for (i = 0; i < 4; i++) rc_wreg(MC_VM_MB_L1_TLB0_CNTL + 4 * i, tmp);
  rc_wreg(VM_CONTEXT0_PAGE_TABLE_START_ADDR, (unsigned int)(info.gtt_start >> 12));
  rc_wreg(VM_CONTEXT0_PAGE_TABLE_END_ADDR, (unsigned int)((info.gtt_start + info.gtt_size - 1) >> 12));
  rc_wreg(VM_CONTEXT0_PAGE_TABLE_BASE_ADDR, (unsigned int)(pt_mem.gpu >> 12));
  rc_wreg(VM_CONTEXT0_CNTL, ENABLE_CONTEXT | PAGE_TABLE_DEPTH(0) | RANGE_PROTECTION_FAULT_ENABLE_DEFAULT);
  rc_wreg(VM_CONTEXT0_PROTECTION_FAULT_DEFAULT_ADDR, (unsigned int)(dummy_phys >> 12));
  rc_wreg(VM_CONTEXT1_CNTL, 0);
  gart_on = 1;
  if (tlb_flush() < 0) GREFUSE("the TLB's flush not answered (VM_CONTEXT0_REQUEST_RESPONSE %08x)\n",
                               rc_rreg(VM_CONTEXT0_REQUEST_RESPONSE));
  rc_say("GART: on (VM_L2_STATUS %08x, VM_CONTEXT0_CNTL %08x)\n", rc_rreg(VM_L2_STATUS), rc_rreg(VM_CONTEXT0_CNTL));
  return 0;
#undef GREFUSE
}

void rc_give_back(void)
{
  int i, n = 0;
  pthread_mutex_lock(&lk);
  /* (file_line, not rc_trace: rc_trace takes lk, held here; the 305U's
     gpud slept for good at its first "again", round 29b) */
  if (njournal) {
    char line[80];
    snprintf(line, sizeof line, "giving back %d registers (the last written first):\n", njournal);
    file_line(line);
  }
  for (i = njournal - 1; i >= 0; i--) {
    unsigned int r = journal[i].reg;
    if (raw_r(r) != journal[i].was) {
      raw_w(r, journal[i].was);
      n++;
    }
  }
  for (i = 0; i < njournal; i++) {
    unsigned int r = journal[i].reg;
    char line[80];
    snprintf(line, sizeof line, "  back %05x: %08x (reads %08x)\n", r, journal[i].was, raw_r(r));
    file_line(line);
    seen[(r / 4) / 8] &= (unsigned char)~(1u << ((r / 4) % 8));
  }
  njournal = 0;
  pthread_mutex_unlock(&lk);
  if (gart_on) {
    gart_on = 0;
    tlb_flush();
  }
  if (bme_set) {
    pci_write16(info.bus, info.dev, info.fn, 4, pci_cmd_was & 0xFFFF);
    bme_set = 0;
  }
  if (n) rc_say("the GPU as the firmware left it: %d registers given back%s\n", n,
                pci_cmd_was & 4 ? "" : ", bus mastering off again");
  if (pt_mem.cpu) rc_vram_free(&pt_mem);
  if (vram_scratch.cpu) rc_vram_free(&vram_scratch);
  pt = NULL;
}

/* ---- firmware ---- */

long rc_firmware(const char * name, void ** data)
{
  char path[256];
  FILE * f;
  long n;
  void * p;
  snprintf(path, sizeof path, "/usr/local/firmware/radeon/%s", name);
  if (!(f = fopen(path, "rb"))) { rc_say("firmware: no %s\n", path); return -1; }
  fseek(f, 0, SEEK_END);
  n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n <= 0 || n > (64l << 20) || !(p = malloc((size_t)n))) { fclose(f); return -1; }
  if (fread(p, 1, (size_t)n, f) != (size_t)n) { fclose(f); free(p); return -1; }
  fclose(f);
  *data = p;
  rc_trace("firmware: %s, %ld bytes\n", path, n);
  return n;
}

long rc_vbios(const void ** data)
{
  static unsigned char * img;
  static long len;
  unsigned char hdr[64];
  int i;
  if (img) { *data = img; return len; }
  /* ACPI's VFCT: its image for this device (Linux's radeon_acpi_vfct_bios) */
  for (i = 0; i < 64; i++) {
    long n = mynos_acpiTable(i, hdr, sizeof hdr);
    unsigned char * t;
    unsigned long off;
    if (n < 0) break;
    if (memcmp(hdr, "VFCT", 4) || n < 64) continue;
    if (!(t = malloc((size_t)n))) break;
    if (mynos_acpiTable(i, t, (unsigned long)n) != n) { free(t); break; }
    off = t[52] | (unsigned long)t[53] << 8 | (unsigned long)t[54] << 16 | (unsigned long)t[55] << 24;
    while (off + 28 <= (unsigned long)n) {
      unsigned int vid = t[off + 12] | (unsigned int)t[off + 13] << 8, did = t[off + 14] | (unsigned int)t[off + 15] << 8;
      unsigned long ilen = t[off + 24] | (unsigned long)t[off + 25] << 8 | (unsigned long)t[off + 26] << 16 |
                           (unsigned long)t[off + 27] << 24;
      if (off + 28 + ilen > (unsigned long)n || !ilen) break;
      if (vid == 0x1002 && did == info.device && (img = malloc(ilen))) {
        memcpy(img, t + off + 28, ilen);
        len = (long)ilen;
        break;
      }
      off += 28 + ilen;
    }
    free(t);
    if (img) { rc_trace("video BIOS: ACPI's VFCT, %ld bytes\n", len); *data = img; return len; }
  }
  {                                                  /* (the legacy ROM's copy at 0xC0000) */
    volatile unsigned char * r = mynos_mapPhysical(0xC0000, 32);
    if (r && r[0] == 0x55 && r[1] == 0xAA && r[2] && (img = malloc((size_t)r[2] * 512))) {
      len = (long)r[2] * 512;
      for (i = 0; i < len; i++) img[i] = r[i];
      rc_trace("video BIOS: the legacy ROM at c0000, %ld bytes\n", len);
      *data = img;
      return len;
    }
  }
  return -1;
}

#else   /* not a PC: no Radeon */

int rc_probe(void) { return -1; }
int rc_gart_up(void) { return -1; }
int rc_gart_live(void) { return 0; }
void rc_give_back(void) { }
const struct rc_info * rc_info(void) { static struct rc_info i; return &i; }
unsigned int rc_rreg(unsigned int reg) { (void)reg; return 0xFFFFFFFFu; }
void rc_wreg(unsigned int reg, unsigned int v) { (void)reg; (void)v; }
void rc_wreg_hot(unsigned int reg, unsigned int v) { (void)reg; (void)v; }
void rc_wreg_pulse(unsigned int reg, unsigned int v) { (void)reg; (void)v; }
void rc_wreg_restore(unsigned int reg) { (void)reg; }
void rc_lock(void) { }
void rc_unlock(void) { }
int rc_vram_alloc(unsigned long bytes, unsigned long align, const char * who, struct rc_mem * m)
{ (void)bytes; (void)align; (void)who; (void)m; return -1; }
void rc_vram_free(struct rc_mem * m) { (void)m; }
int rc_sys_alloc(unsigned long bytes, const char * who, struct rc_mem * m) { (void)bytes; (void)who; (void)m; return -1; }
void rc_sys_free(struct rc_mem * m) { (void)m; }
int rc_gart_map(unsigned long phys, unsigned long bytes, unsigned long long * gpu) { (void)phys; (void)bytes; (void)gpu; return -1; }
void rc_gart_unmap(unsigned long long gpu, unsigned long bytes) { (void)gpu; (void)bytes; }
void rc_hdp_flush(void) { }
long long rc_now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000; }
void rc_udelay(unsigned int us) { (void)us; }
int rc_wait_reg(unsigned int reg, unsigned int mask, unsigned int value, unsigned int us)
{ (void)reg; (void)mask; (void)value; (void)us; return -1; }
int rc_wait_mem(const volatile unsigned int * p, unsigned int seq, unsigned int us) { (void)p; (void)seq; (void)us; return -1; }
long rc_firmware(const char * name, void ** data) { (void)name; (void)data; return -1; }
long rc_vbios(const void ** data) { (void)data; return -1; }
void rc_say(const char * fmt, ...) { (void)fmt; }
void rc_trace(const char * fmt, ...) { (void)fmt; }
void rc_dump(unsigned int a, unsigned int bytes, const char * what) { (void)a; (void)bytes; (void)what; }
void rc_state(const char * when) { (void)when; }
void rc_display_part(unsigned long * start, unsigned long * end) { *start = *end = 0; }
int rc_aperture_gpu(unsigned long phys, unsigned long bytes, unsigned long long * gpu) { (void)phys; (void)bytes; (void)gpu; return -1; }
unsigned long long rc_dummy_gpu(void) { return 0; }
unsigned long long rc_cycles(void) { return 0; }

#endif
