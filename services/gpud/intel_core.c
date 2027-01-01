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
 * intel_core.c: gpud's Intel core (mynos-rawl.5; doc/decisions/gpu.md,
 * "Intel"): the GPU found (00:02.0), BAR0's registers and the global GTT
 * mapped, GMCH_CTRL's GTT and stolen memory, forcewake, the registers'
 * journal (each one's value before gpud's first write, given back at the
 * end, masked registers by their bits), gpud's window of the GTT (its
 * entries saved and given back; on Gen9 a PPGTT aliasing it, as execlists
 * need one), imports, the waits (a cycle counter calibrated against the 1
 * ms clock, mynos-7pzz), the GTT's test through the aperture.
 *
 * Who touches what on the one device (gpu.md has the table): displayd's
 * igfx.c the display engine (pipes, planes, cursor, scalers, watermarks
 * and the display buffer, the display's interrupts, the backlight's PWM,
 * the pcode mailbox) and the GTT's top (from igfx_first: the cursor, the
 * video's, the windows', the second buffer's slots); the firmware's
 * screen its entries in the aperture's low part. gpud: the PCI command's
 * bus mastering (if off), forcewake, the PPAT's entry 0 (Atom's snoop
 * bit), the blitter's registers (0x22000-0x223FF, its status page's
 * 0x4280 on Gen7), GDRST's blitter bit (a reset), and its window of the
 * GTT (32768 entries, 128 MB, from the GTT's half: below igfx's, above any
 * aperture). Both write GFX_FLSH_CNTL (a trigger). gpud only reads
 * displayd's: the shown plane's surface, stride and size (where the
 * screen is in the GTT).
 *
 * References: Intel's PRMs (Ivy Bridge Vol. 1 part 1, the GTT; Skylake's
 * and Kaby Lake's Vol. 2c, Vol. 5 the memory views); Linux's i915 (MIT):
 * intel_uncore.c's forcewake, i915_gem_gtt.c's PTE encodings and
 * private PPAT, intel_gtt's GMCH_CTRL decoding.
 */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <sys/mman.h>
#include <mynos.h>
#include "intel_int.h"
#include "intel_regs.h"

#if defined __x86_64__

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write16(int bus, int dev, int fn, int reg, unsigned int v);

static struct ig_info info;
static volatile unsigned int * mmio;           /* BAR0's first 2 MB */
static pthread_mutex_t lk = PTHREAD_MUTEX_INITIALIZER;
static unsigned int pci_cmd_was;
static int bme_set;
static int up_gtt, gtt_tested = -2;              /* (-2: not run) */

const struct ig_info * ig_info(void) { return &info; }

/* ---- time: the cycle counter ---- */

static unsigned long long tsc(void)
{
  unsigned int lo, hi;
  __asm__ __volatile__("rdtsc" : "=a"(lo), "=d"(hi));
  return (unsigned long long)hi << 32 | lo;
}

static unsigned long long per_us = 1000, tsc0;

static long long mono_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

/* against the 1 ms clock over 50 ms (as radeon_core.c's and brcmsd's) */
static void calibrate(void)
{
  long long t0, t1;
  unsigned long long c0, c1;
  t0 = mono_us();
  while (mono_us() == t0) ;
  t0 = mono_us(); c0 = tsc();
  while ((t1 = mono_us()) - t0 < 50000) mynos_sleep(5000);
  c1 = tsc();
  if (t1 > t0 && c1 > c0) per_us = (c1 - c0) / (unsigned long long)(t1 - t0);
  if (per_us < 100) per_us = 100;
  tsc0 = tsc();
}

long long ig_now_us(void) { return (long long)((tsc() - tsc0) / per_us); }

void ig_udelay(unsigned int us)
{
  unsigned long long end = tsc() + (unsigned long long)us * per_us;
  while (tsc() < end) __asm__ __volatile__("pause");
}

/* ---- registers and their journal ---- */

#define REG_LIMIT 0x200000u
#define REG_OK(r) (mmio && (r) < REG_LIMIT && !((r) & 3))

static unsigned int raw_r(unsigned int reg) { return mmio[reg / 4]; }
static void raw_w(unsigned int reg, unsigned int v) { mmio[reg / 4] = v; }

unsigned int ig_rreg(unsigned int reg) { return REG_OK(reg) ? raw_r(reg) : 0xFFFFFFFFu; }

unsigned int ig_spin_us = 400;

void ig_pause(long long since)
{
  if (ig_now_us() - since < (long long)ig_spin_us) ig_udelay(2);
  else mynos_sleep(1000);
}

int ig_wait_reg(unsigned int reg, unsigned int mask, unsigned int value, unsigned int us)
{
  long long t0 = ig_now_us(), end = t0 + us;
  for (;;) {
    if ((ig_rreg(reg) & mask) == value) return 0;
    if (ig_now_us() > end) return (ig_rreg(reg) & mask) == value ? 0 : -1;
    ig_pause(t0);
  }
}

#define JMAX 512
static struct { unsigned int reg, was, mask; } journal[JMAX];   /* (mask: a masked register's bits written) */
static int njournal, jfull;

static int journal_find(unsigned int reg)
{
  int i;
  for (i = 0; i < njournal; i++) if (journal[i].reg == reg) return i;
  return -1;
}

static void journal_add(unsigned int reg, unsigned int mask)
{
  int i = journal_find(reg);
  if (i >= 0) { journal[i].mask |= mask; return; }
  if (njournal >= JMAX) { if (!jfull) { jfull = 1; rc_say("the registers' journal is full: some not given back\n"); } return; }
  journal[njournal].reg = reg;
  journal[njournal].was = raw_r(reg);
  journal[njournal].mask = mask;
  njournal++;
}

void ig_wreg_hot(unsigned int reg, unsigned int v)
{
  if (!REG_OK(reg)) return;
  pthread_mutex_lock(&lk);
  journal_add(reg, 0);
  pthread_mutex_unlock(&lk);
  raw_w(reg, v);
}

void ig_wreg(unsigned int reg, unsigned int v)
{
  unsigned int old;
  if (!REG_OK(reg)) return;
  old = raw_r(reg);
  ig_wreg_hot(reg, v);
  rc_trace("  write %06x: %08x -> %08x (reads %08x)\n", reg, old, v, raw_r(reg));
}

void ig_wmasked(unsigned int reg, unsigned int mask, unsigned int bits)
{
  unsigned int old;
  if (!REG_OK(reg)) return;
  mask &= 0xFFFF;
  old = raw_r(reg);
  pthread_mutex_lock(&lk);
  journal_add(reg, mask);
  pthread_mutex_unlock(&lk);
  raw_w(reg, mask << 16 | (bits & mask));
  rc_trace("  masked %06x: %08x, bits %04x -> %04x (reads %08x)\n", reg, old, mask, bits & mask, raw_r(reg));
}

void ig_wreg_pulse(unsigned int reg, unsigned int v)
{
  if (REG_OK(reg)) raw_w(reg, v);
}

/* every register given back as found, the last written first */
static void give_back_regs(void)
{
  int i, n = 0;
  pthread_mutex_lock(&lk);
  if (njournal) rc_trace("giving back %d registers (the last written first):\n", njournal);
  for (i = njournal - 1; i >= 0; i--) {
    unsigned int r = journal[i].reg;
    if (journal[i].mask) { raw_w(r, journal[i].mask << 16 | (journal[i].was & journal[i].mask)); n++; }
    else if (raw_r(r) != journal[i].was) { raw_w(r, journal[i].was); n++; }
  }
  for (i = 0; i < njournal; i++)
    rc_trace("  back %06x: %08x%s (reads %08x)\n", journal[i].reg, journal[i].was, journal[i].mask ? " (masked)" : "",
             raw_r(journal[i].reg));
  njournal = 0;
  pthread_mutex_unlock(&lk);
  if (n) rc_say("%d registers given back as the firmware left them\n", n);
}

/* ---- forcewake ---- */

static int fw_count, fw_mode;                  /* Gen7: 1 multi-threaded, 2 the single register */
static pthread_mutex_t fw_lk = PTHREAD_MUTEX_INITIALIZER;
static const struct { unsigned int reg, ack; const char * name; } fw9[3] = {
  { FORCEWAKE_RENDER_GEN9, FORCEWAKE_ACK_RENDER_GEN9, "render" },
  { FORCEWAKE_MT, FORCEWAKE_ACK_GT_GEN9, "GT" },
  { FORCEWAKE_MEDIA_GEN9, FORCEWAKE_ACK_MEDIA_GEN9, "media" },
};

static int fw_hw_get(void)
{
  if (info.gen >= 9) {
    int d;
    for (d = 0; d < 3; d++) {
      if (ig_wait_reg(fw9[d].ack, FORCEWAKE_KERNEL, 0, 20000) < 0)
        rc_trace("forcewake %s: its ack not clear before (%08x)\n", fw9[d].name, raw_r(fw9[d].ack));
      raw_w(fw9[d].reg, MASKED_ON(FORCEWAKE_KERNEL));
      if (ig_wait_reg(fw9[d].ack, FORCEWAKE_KERNEL, FORCEWAKE_KERNEL, 50000) < 0) {
        /* (i915's fallback: the other bit pulsed, then wait again) */
        raw_w(fw9[d].reg, MASKED_ON(FORCEWAKE_KERNEL_FALLBACK));
        ig_udelay(100);
        raw_w(fw9[d].reg, MASKED_OFF(FORCEWAKE_KERNEL_FALLBACK));
        if (ig_wait_reg(fw9[d].ack, FORCEWAKE_KERNEL, FORCEWAKE_KERNEL, 50000) < 0) {
          rc_say("forcewake %s: not acknowledged (%08x = %08x): no engines\n", fw9[d].name, fw9[d].ack, raw_r(fw9[d].ack));
          while (d-- > 0) raw_w(fw9[d].reg, MASKED_OFF(FORCEWAKE_KERNEL));
          return -1;
        }
        rc_say("forcewake %s: acknowledged after the fallback's pulse\n", fw9[d].name);
      }
    }
    return 0;
  }
  /* Ivy Bridge: multi-threaded if the firmware set it up (ECOBUS), else
     the single register (i915's intel_uncore_fw_domains_init) */
  if (fw_mode != 2) {
    raw_w(FORCEWAKE_MT, MASKED_ON(FORCEWAKE_KERNEL));
    if (ig_wait_reg(FORCEWAKE_MT_ACK, FORCEWAKE_KERNEL, FORCEWAKE_KERNEL, 50000) == 0) {
      if (!fw_mode) {
        unsigned int eco = raw_r(ECOBUS);
        fw_mode = eco & FORCEWAKE_MT_ENABLE ? 1 : 2;
        rc_say("forcewake: ECOBUS %08x: %s\n", eco, fw_mode == 1 ? "multi-threaded" : "the single register");
        if (fw_mode == 2) raw_w(FORCEWAKE_MT, MASKED_OFF(FORCEWAKE_KERNEL));
      }
    } else {
      raw_w(FORCEWAKE_MT, MASKED_OFF(FORCEWAKE_KERNEL));
      if (!fw_mode) rc_say("forcewake: the multi-threaded one not acknowledged (%08x): the single register\n", raw_r(FORCEWAKE_MT_ACK));
      fw_mode = 2;
    }
  }
  if (fw_mode == 2) {
    raw_w(FORCEWAKE, 1);
    if (ig_wait_reg(FORCEWAKE_ACK, 1, 1, 50000) < 0) {
      rc_say("forcewake: not acknowledged (FORCEWAKE_ACK %08x): no engines\n", raw_r(FORCEWAKE_ACK));
      raw_w(FORCEWAKE, 0);
      return -1;
    }
  }
  /* (the GT's threads awake: i915's __gen6_gt_wait_for_thread_c0) */
  if (ig_wait_reg(GEN6_GT_THREAD_STATUS, 7, 0, 5000) < 0)
    rc_trace("forcewake: the GT's threads not awake in 5 ms (%08x)\n", raw_r(GEN6_GT_THREAD_STATUS));
  return 0;
}

static void fw_hw_put(void)
{
  int d;
  if (info.gen >= 9) { for (d = 0; d < 3; d++) raw_w(fw9[d].reg, MASKED_OFF(FORCEWAKE_KERNEL)); return; }
  if (fw_mode == 1) raw_w(FORCEWAKE_MT, MASKED_OFF(FORCEWAKE_KERNEL));
  else if (fw_mode == 2) raw_w(FORCEWAKE, 0);
}

/* The GT's clock: the firmware leaves its lowest asked for (350 of 1000
   MHz on the TravelMate, 200 on the Y11). While there is work its highest
   is asked, as i915's gen6_rps_set does; the one found, once idle. The
   request counts only with RP_CONTROL's enable: i915's value if it was off
   (fw_lk held, and forcewake, for both). */
#define RP_CONTROL_I915 0x592u                 /* media with the GT, enabled, up by busy, down by idle averages */
static unsigned int clk_was;
static int clk_high, clk_off;                  /* clk_off: gpubltslow, or no highest known */

static void clock_up(void)
{
  unsigned int top, req;
  static int told;
  if (clk_high || clk_off) return;
  if (info.gen >= 9) {                         /* (in 50/3 MHz: Atom's caps too, the others' in 50) */
    top = info.lp ? ig_rreg(BXT_RP_STATE_CAP) >> 16 & 0xFF : (ig_rreg(GEN6_RP_STATE_CAP) & 0xFF) * 3;
    req = top << 23;
  } else {
    top = ig_rreg(GEN6_RP_STATE_CAP) & 0x7F;
    req = top << 25;
  }
  if (!top) { clk_off = 1; rc_say("the GT's clock: its highest not known: left as found\n"); return; }
  if (!(ig_rreg(GEN6_RP_CONTROL) & 0x80)) ig_wreg(GEN6_RP_CONTROL, RP_CONTROL_I915);
  clk_was = raw_r(GEN6_RPNSWREQ);
  raw_w(GEN6_RPNSWREQ, req);
  clk_high = 1;
  if (!told++) rc_say("the GT's clock: %u MHz asked while there is work (RPNSWREQ %08x, found %08x)\n",
                      info.gen >= 9 ? top * 50 / 3 : top * 50, req, clk_was);
}

static void clock_down(void)
{
  if (clk_high) raw_w(GEN6_RPNSWREQ, clk_was);
  clk_high = 0;
}

void ig_clock_up(void)
{
  pthread_mutex_lock(&fw_lk);
  if (fw_count) clock_up();
  pthread_mutex_unlock(&fw_lk);
}

/* Forcewake let go only FW_HOLD_US after its last use: waking the GT from
   RC6 takes 225 to 350 us, a small batch 5 to 20 (rounds 31 and 42). Longer
   than a frame at 60 Hz: awake while something moves, asleep on a still
   screen. */
#define FW_HOLD_US 25000
static int fw_hold = FW_HOLD_US, fw_lingers, fw_holder_on;
static long long fw_idle_since;
static pthread_cond_t fw_cv = PTHREAD_COND_INITIALIZER;

static void fw_let_go(void) { clock_down(); fw_hw_put(); fw_lingers = 0; }

static void * fw_holder(void * arg)
{
  (void)arg;
  mynos_threadName("gpud-idle");
  pthread_mutex_lock(&fw_lk);
  for (;;) {
    long long left;
    while (!fw_lingers) pthread_cond_wait(&fw_cv, &fw_lk);
    left = fw_idle_since + fw_hold - ig_now_us();
    if (left <= 0) { fw_let_go(); continue; }
    pthread_mutex_unlock(&fw_lk);
    mynos_sleep((unsigned int)left);
    pthread_mutex_lock(&fw_lk);
  }
  return NULL;
}

void ig_fw_hold(int on)
{
  pthread_mutex_lock(&fw_lk);
  fw_hold = on ? FW_HOLD_US : 0;
  if (!on && fw_lingers) fw_let_go();
  pthread_mutex_unlock(&fw_lk);
}

int ig_fw_get(void)
{
  int r = 0;
  pthread_mutex_lock(&fw_lk);
  if (fw_lingers) fw_lingers = 0;              /* (still awake) */
  else if (!fw_count && (r = fw_hw_get()) < 0) { pthread_mutex_unlock(&fw_lk); return -1; }
  fw_count++;
  pthread_mutex_unlock(&fw_lk);
  return r;
}

void ig_fw_put(void)
{
  pthread_mutex_lock(&fw_lk);
  if (fw_count > 0 && !--fw_count) {
    if (fw_hold && !fw_holder_on) {
      pthread_t t;
      if (pthread_create(&t, NULL, fw_holder, NULL) == 0) { pthread_detach(t); fw_holder_on = 1; }
    }
    if (fw_hold && fw_holder_on) {
      fw_lingers = 1;
      fw_idle_since = ig_now_us();
      pthread_cond_signal(&fw_cv);
    } else fw_let_go();
  }
  pthread_mutex_unlock(&fw_lk);
}

static void fw_put_all(void)
{
  pthread_mutex_lock(&fw_lk);
  if (fw_count || fw_lingers) { fw_count = 0; fw_let_go(); }
  pthread_mutex_unlock(&fw_lk);
}

/* ---- the caches ---- */

void ig_clflush(const volatile void * p, unsigned long n)
{
  unsigned long a = (unsigned long)p & ~63ul, e = (unsigned long)p + n;
  __asm__ __volatile__("mfence" ::: "memory");
  for (; a < e; a += 64) __asm__ __volatile__("clflush (%0)" :: "r"(a) : "memory");
  __asm__ __volatile__("mfence" ::: "memory");
}

/* ---- the GTT's entries ---- */

static unsigned long long pte_decode(unsigned long long e)
{
  if (info.pte_bytes == 4) return (e & 0xFFFFF000ull) | (e & 0xFF0ull) << 28;
  return e & 0x7FFFFFF000ull;
}

static int pte_valid(unsigned long long e) { return (int)(e & 1); }

static unsigned long long pte_encode(unsigned long long phys, int cached)
{
  if (info.pte_bytes == 4)
    return (phys & 0xFFFFF000ull) | ((phys >> 28) & 0xFF0ull) | (cached ? GEN6_PTE_CACHE_LLC : GEN6_PTE_UNCACHED) | GEN6_PTE_VALID;
  return (phys & 0x7FFFFFF000ull) | GEN8_PAGE_PRESENT;   /* (Gen8+'s global GTT: the PPAT's entry 0, no cache bits) */
}

/* entries [first, first + n) mapped here (whole pages of entries) */
static volatile void * gtt_map(unsigned int first, unsigned int n, unsigned int * skip)
{
  unsigned long a = info.gtt_phys + (unsigned long)first * info.pte_bytes, b = a & ~4095ul;
  unsigned long e = info.gtt_phys + (unsigned long)(first + n) * info.pte_bytes;
  *skip = (unsigned int)((a - b) / info.pte_bytes);
  return mynos_mapPhysical(b, (int)((e - b + 4095) / 4096));
}

static unsigned long long gtt_read(volatile void * g, unsigned int i)
{
  return info.pte_bytes == 4 ? ((volatile unsigned int *)g)[i] : ((volatile unsigned long long *)g)[i];
}

static void gtt_write(volatile void * g, unsigned int i, unsigned long long v)
{
  if (info.pte_bytes == 4) ((volatile unsigned int *)g)[i] = (unsigned int)v;
  else ((volatile unsigned long long *)g)[i] = v;
}

void ig_gtt_flush(void)
{
  __asm__ __volatile__("mfence" ::: "memory");
  raw_w(GFX_FLSH_CNTL_GEN6, 1);
  (void)raw_r(GFX_FLSH_CNTL_GEN6);
}

/* ---- the GPU found ---- */

static int gen9_id(unsigned short id, int * lp)
{
  unsigned short f = id & 0xFF00, g = id & 0xFFF0;
  *lp = g == 0x3180 || id == 0x5A84 || id == 0x5A85 || id == 0x1A84 || id == 0x1A85 || id == 0x0A84;
  return *lp || f == 0x1900 || f == 0x5900 || f == 0x3E00 || f == 0x9B00 || g == 0x87C0;
}

static void probe_engine_regs(const char * when)
{
  unsigned int b = BLT_RING_BASE;
  rc_say("the blitter (%s): RING_CTL %08x START %08x HEAD %08x TAIL %08x ACTHD %08x, MI_MODE %08x, RING_MODE %08x, "
         "IMR %08x, HWSTAM %08x, %s %08x, IPEHR %08x, INSTDONE %08x, ESR %08x%s\n", when,
         ig_rreg(RING_CTL(b)), ig_rreg(RING_START(b)), ig_rreg(RING_HEAD(b)), ig_rreg(RING_TAIL(b)), ig_rreg(RING_ACTHD(b)),
         ig_rreg(RING_MI_MODE(b)), ig_rreg(RING_MODE_GEN7(b)), ig_rreg(RING_IMR(b)), ig_rreg(RING_HWSTAM(b)),
         info.gen >= 9 ? "HWS_PGA" : "BLT_HWS_PGA", ig_rreg(info.gen >= 9 ? RING_HWS_PGA(b) : BLT_HWS_PGA_GEN7),
         ig_rreg(RING_IPEHR(b)), ig_rreg(RING_INSTDONE(b)), ig_rreg(RING_ESR(b)), "");
  if (info.gen >= 9)
    rc_say("the blitter's execlists (%s): EXECLIST_STATUS %08x %08x, CONTEXT_CONTROL %08x, CSB pointers %08x, "
           "RESET_CTL %08x, PDP0 %08x%08x; fault %08x; PPAT %08x %08x\n", when,
           ig_rreg(RING_EXECLIST_STATUS_LO(b)), ig_rreg(RING_EXECLIST_STATUS_HI(b)), ig_rreg(RING_CONTEXT_CONTROL(b)),
           ig_rreg(RING_CONTEXT_STATUS_PTR(b)), ig_rreg(RING_RESET_CTL(b)), ig_rreg(GEN8_RING_PDP_UDW(b, 0)),
           ig_rreg(GEN8_RING_PDP_LDW(b, 0)), ig_rreg(GEN8_RING_FAULT_REG), ig_rreg(GEN8_PRIVATE_PAT_LO),
           ig_rreg(GEN8_PRIVATE_PAT_HI));
  else
    rc_say("the blitter's faults (%s): %08x; GDRST %08x\n", when, ig_rreg(GEN6_RING_FAULT_BCS), ig_rreg(GEN6_GDRST));
}

int ig_probe(void)
{
  unsigned int id = pci_read32(0, 2, 0, 0), cls = pci_read32(0, 2, 0, 8) >> 16, b[6], i, gtt_mb;
  unsigned long gms_bytes;
  int lp = 0, p;
  if ((id & 0xFFFF) != 0x8086 || cls != 0x0300) return -1;
  memset(&info, 0, sizeof info);
  info.device = (unsigned short)(id >> 16);
  info.revision = (unsigned char)pci_read32(0, 2, 0, 8);
  if ((info.device & 0xFFF0) == 0x0150 || (info.device & 0xFFF0) == 0x0160) {
    info.gen = 7; info.llc = 1; info.family = "Ivy Bridge (Gen7)"; info.pte_bytes = 4;
  } else if (gen9_id(info.device, &lp)) {
    info.gen = 9; info.lp = lp; info.llc = !lp; info.pte_bytes = 8;
    info.family = (info.device & 0xFFF0) == 0x3180 ? "Gemini Lake (Gen9.5)" : lp ? "Apollo Lake (Gen9)" : "Gen9's family (untested)";
  } else {
    mynos_log("gpud: Intel graphics 8086:%04x: neither an Ivy Bridge nor Gen9's: nothing for gpud\n", info.device);
    return -1;
  }
  calibrate();
  pci_cmd_was = pci_read32(0, 2, 0, 4) & 0xFFFF;
  for (i = 0; i < 6; i++) b[i] = pci_read32(0, 2, 0, 0x10 + 4 * (int)i);
  info.bar0 = (b[0] & ~0xFul) | ((b[0] & 6) == 4 ? (unsigned long)b[1] << 32 : 0);
  info.gmadr = (b[2] & ~0xFul) | ((b[2] & 6) == 4 ? (unsigned long)b[3] << 32 : 0);
  info.ggc = pci_read32(0, 2, 0, PCI_GMCH_CTRL) & 0xFFFF;
  if (info.gen == 7) {
    gtt_mb = (info.ggc >> 8) & 3;
    gms_bytes = (unsigned long)((info.ggc >> 3) & 0x1F) * (32ul << 20);
    info.gtt_phys = info.bar0 + (2ul << 20);
  } else {
    unsigned int l = (info.ggc >> 6) & 3, gms = info.ggc >> 8;
    gtt_mb = l ? 1u << l : 0;
    gms_bytes = gms < 0xF0 ? (unsigned long)gms * (32ul << 20) : (unsigned long)(gms - 0xF0 + 1) * (4ul << 20);
    info.gtt_phys = info.bar0 + (8ul << 20);
  }
  info.stolen = pci_read32(0, 2, 0, PCI_BDSM) & 0xFFF00000u;
  info.stolen_bytes = gms_bytes;
  info.gtt_entries = gtt_mb * (1u << 20) / info.pte_bytes;
  rc_say("Intel %s 8086:%04x at 00:02.0, revision %02x, subsystem %08x, PCI command %04x (memory %s, bus mastering %s), "
         "BAR0 %lx (registers, the GTT at +%u MB), the aperture %lx; GMCH_CTRL %04x (GTT size field %u, stolen field %u): "
         "the GTT %u MB, %u entries of %u bytes (%u MB of addresses); stolen %lu MB at %lx (BDSM %08x)\n",
         info.family, info.device, info.revision, pci_read32(0, 2, 0, 0x2C), pci_cmd_was, pci_cmd_was & 2 ? "on" : "off",
         pci_cmd_was & 4 ? "on" : "off", info.bar0, info.gen == 7 ? 2 : 8, info.gmadr, info.ggc,
         info.gen == 7 ? (info.ggc >> 8) & 3 : (info.ggc >> 6) & 3, info.gen == 7 ? (info.ggc >> 3) & 0x1F : info.ggc >> 8,
         gtt_mb, info.gtt_entries, info.pte_bytes, (unsigned int)((unsigned long long)info.gtt_entries * 4096 >> 20),
         info.stolen_bytes >> 20, info.stolen, pci_read32(0, 2, 0, PCI_BDSM));
  if (!info.bar0 || !(pci_cmd_was & 2) || info.gtt_entries < 65536) {
    rc_say("no registers' BAR, memory decoding off, or a GTT under 256 MB: nothing done\n");
    return -1;
  }
  if (!(mmio = mynos_mapPhysical(info.bar0, (int)(REG_LIMIT / 4096)))) { rc_say("its registers at %lx not mapped\n", info.bar0); return -1; }
  if (raw_r(0x2000 + 0x6C) == 0xFFFFFFFFu && raw_r(PIPECONF(0)) == 0xFFFFFFFFu) {
    rc_say("its registers read all ones: nothing done\n");
    mmio = NULL;
    return -1;
  }
  /* where the screen is: the shown planes' surfaces (displayd's registers,
     read only) */
  for (p = 0; p < 3; p++) {
    unsigned int ctl = raw_r(DSPCNTR(p)), src = raw_r(PIPESRC(p)), st = raw_r(DSPSTRIDE(p));
    unsigned long stride = info.gen >= 9 ? (unsigned long)(st & 0x3FF) * 64 : st & 0xFFC0u;
    unsigned long h = (src & 0xFFFF) + 1, surf = raw_r(DSPSURF(p)) & ~0xFFFu;
    if (!(ctl & 0x80000000u)) continue;
    rc_say("pipe %c: its plane %08x, surface %08lx, stride %lu bytes, %lux%lu\n", 'A' + p, ctl, surf, stride,
           (unsigned long)(src >> 16) + 1, h);
    if (surf + stride * h > info.fb_gtt + info.fb_bytes) { info.fb_gtt = surf; info.fb_bytes = stride * h; }
  }
  {
    unsigned int skip, e = (unsigned int)(info.fb_gtt / 4096);
    volatile void * g = gtt_map(e, 2, &skip);
    if (g && e < info.gtt_entries) {
      unsigned long long v = gtt_read(g, skip);
      rc_say("the screen: %lu KB at %08lx in the GTT, its first entry %llx (page %llx, %s%s)\n", info.fb_bytes >> 10,
             info.fb_gtt, v, pte_decode(v), pte_valid(v) ? "valid" : "NOT valid",
             pte_decode(v) >= info.stolen && pte_decode(v) < info.stolen + info.stolen_bytes ? ", in stolen memory" : "");
    }
  }
  /* gpud's window: 128 MB from the GTT's half (past any aperture's 512 MB),
     below the lowest entry igfx.c takes (its slots under the GTT's top) */
  {
    unsigned int n = info.gtt_entries;
    info.igfx_first = info.gen == 7 ? ((((n - 1024 - 8192) & ~1023u) - 4096) & ~1023u)
                                    : ((n - 512 - 8192 - 24576 - 4096 - 512) & ~511u);
    info.win_entries = 32768;
    info.win_first = n / 2 > 131072 ? n / 2 : 131072;
    info.win_first = (info.win_first + 32767) & ~32767u;
    if (info.win_first + info.win_entries + 1024 > info.igfx_first) {
      rc_say("no room for gpud's window (entries %u-%u) below igfx's (from %u): nothing done\n", info.win_first,
             info.win_first + info.win_entries - 1, info.igfx_first);
      mmio = NULL;
      return -1;
    }
    rc_say("the GTT: gpud's window entries %u-%u (%08llx-%08llx), igfx's from %u (%08llx), the aperture's at the bottom\n",
           info.win_first, info.win_first + info.win_entries - 1, (unsigned long long)info.win_first * 4096,
           (unsigned long long)(info.win_first + info.win_entries) * 4096 - 1, info.igfx_first,
           (unsigned long long)info.igfx_first * 4096);
  }
  {
    unsigned int skip, k, valid = 0, distinct = 0;
    unsigned long long first = 0, prev = ~0ull;
    volatile void * g = gtt_map(info.win_first, info.win_entries, &skip);
    if (g) {
      for (k = 0; k < info.win_entries; k++) {
        unsigned long long v = gtt_read(g, skip + k);
        if (!k) first = v;
        if (pte_valid(v)) valid++;
        if (v != prev) distinct++;
        prev = v;
      }
      rc_say("the window as found: %u of %u entries valid, %u runs of one value (the first %llx)\n", valid,
             info.win_entries, distinct, first);
    }
  }
  if (info.gen == 7)
    rc_say("forcewake as found: FORCEWAKE %08x ACK %08x, MT %08x ACK %08x, ECOBUS %08x (without forcewake)\n",
           raw_r(FORCEWAKE), raw_r(FORCEWAKE_ACK), raw_r(FORCEWAKE_MT), raw_r(FORCEWAKE_MT_ACK), raw_r(ECOBUS));
  else
    rc_say("forcewake as found: render %08x ACK %08x, GT %08x ACK %08x, media %08x ACK %08x\n",
           raw_r(FORCEWAKE_RENDER_GEN9), raw_r(FORCEWAKE_ACK_RENDER_GEN9), raw_r(FORCEWAKE_MT),
           raw_r(FORCEWAKE_ACK_GT_GEN9), raw_r(FORCEWAKE_MEDIA_GEN9), raw_r(FORCEWAKE_ACK_MEDIA_GEN9));
  probe_engine_regs("as found, without forcewake");
  return 0;
}

/* ---- gpud's window of the GTT ---- */

#define WIN 32768
static volatile void * win_gtt;                 /* its entries */
static unsigned int win_skip;
static unsigned long long win_saved[WIN];
static unsigned char win_used[WIN / 8];
static int win_on;
static void * dummy;
static unsigned long dummy_phys;
/* Gen9: the PPGTT (legacy 32 bits: 4 directories of 512, tables of 512) */
static unsigned long long * pd[4];
static unsigned long pd_phys[4];
static unsigned long long * pt_scratch;
static unsigned long pt_scratch_phys;
static unsigned long long * pt_win[WIN / 512];
static unsigned long pt_win_phys[WIN / 512];
static int ppgtt_ready;

int ig_win_live(void) { return win_on; }

void ig_ppgtt_pdps(unsigned long long out[4])
{
  int i;
  for (i = 0; i < 4; i++) out[i] = pd_phys[i];
}

static int ppgtt_up(void)
{
  int i, k;
  unsigned int pdi = info.win_first >> 18, pde0 = (info.win_first >> 9) & 511;
  if (!ppgtt_ready) {
    for (i = 0; i < 4; i++) if (!(pd[i] = mynos_dmaAlloc(1, &pd_phys[i]))) return -1;
    if (!(pt_scratch = mynos_dmaAlloc(1, &pt_scratch_phys))) return -1;
    for (i = 0; i < WIN / 512; i++) if (!(pt_win[i] = mynos_dmaAlloc(1, &pt_win_phys[i]))) return -1;
    ppgtt_ready = 1;
  }
  for (k = 0; k < 512; k++) pt_scratch[k] = dummy_phys | GEN8_PAGE_PRESENT | GEN8_PAGE_RW;
  for (i = 0; i < 4; i++)
    for (k = 0; k < 512; k++) pd[i][k] = pt_scratch_phys | GEN8_PAGE_PRESENT | GEN8_PAGE_RW;
  for (i = 0; i < WIN / 512; i++) {
    for (k = 0; k < 512; k++) pt_win[i][k] = dummy_phys | GEN8_PAGE_PRESENT | GEN8_PAGE_RW;
    pd[pdi][pde0 + (unsigned)i] = pt_win_phys[i] | GEN8_PAGE_PRESENT | GEN8_PAGE_RW;
    ig_clflush(pt_win[i], 4096);
  }
  /* (the page tables are never snooped: i915's chv_setup_private_ppat) */
  ig_clflush(pt_scratch, 4096);
  for (i = 0; i < 4; i++) ig_clflush(pd[i], 4096);
  rc_say("PPGTT: an alias of the window, directories %lx %lx %lx %lx, the window's in directory %u from entry %u\n",
         pd_phys[0], pd_phys[1], pd_phys[2], pd_phys[3], pdi, pde0);
  return 0;
}

int ig_win_up(void)
{
  unsigned int k;
  if (win_on) return 0;
  if (!dummy && !(dummy = mynos_dmaAlloc(1, &dummy_phys))) { rc_say("the window: no dummy page\n"); return -1; }
  if (!win_gtt && !(win_gtt = gtt_map(info.win_first, WIN, &win_skip))) { rc_say("the window: its entries not mapped\n"); return -1; }
  for (k = 0; k < WIN; k++) win_saved[k] = gtt_read(win_gtt, win_skip + k);
  for (k = 0; k < WIN; k++) gtt_write(win_gtt, win_skip + k, pte_encode(dummy_phys, 1));
  (void)gtt_read(win_gtt, win_skip + WIN - 1);
  ig_gtt_flush();
  memset(win_used, 0, sizeof win_used);
  win_on = 1;
  if (info.gen >= 9 && ppgtt_up() < 0) { rc_say("the window: no memory for the PPGTT\n"); ig_win_down(); return -1; }
  rc_say("the window: %u entries saved, each the dummy page (%lx)\n", WIN, dummy_phys);
  return 0;
}

void ig_win_down(void)
{
  unsigned int k;
  if (!win_on) return;
  for (k = 0; k < WIN; k++) gtt_write(win_gtt, win_skip + k, win_saved[k]);
  (void)gtt_read(win_gtt, win_skip + WIN - 1);
  ig_gtt_flush();
  win_on = 0;
  rc_say("the window: its %u entries given back\n", WIN);
}

static void win_set(unsigned int k, unsigned long long phys, int cached)
{
  gtt_write(win_gtt, win_skip + k, pte_encode(phys, cached));
  if (info.gen >= 9) pt_win[k / 512][k % 512] = (phys & 0x7FFFFFF000ull) | GEN8_PAGE_PRESENT | GEN8_PAGE_RW;
}

static int win_alloc(unsigned int n)
{
  unsigned int i, run = 0, at = 0;
  for (i = 0; i < WIN; i++) {
    if (win_used[i / 8] & (1u << (i % 8))) { run = 0; continue; }
    if (!run) at = i;
    if (++run == n) break;
  }
  if (run < n) return -1;
  for (i = at; i < at + n; i++) win_used[i / 8] |= (unsigned char)(1u << (i % 8));
  return (int)at;
}

static void win_flush(unsigned int at, unsigned int n)
{
  (void)gtt_read(win_gtt, win_skip + at + n - 1);
  if (info.gen >= 9) {
    unsigned int k;
    for (k = at / 512; k <= (at + n - 1) / 512; k++) ig_clflush(pt_win[k], 4096);
  }
  ig_gtt_flush();
}

/* npages from phys, or each where pages says */
static int win_map(unsigned long phys, const unsigned long * pages, unsigned int npages, int cached, unsigned long long * gpu)
{
  int at;
  unsigned int i;
  if (!win_on || !npages || (phys & 4095)) return -1;
  pthread_mutex_lock(&lk);
  if ((at = win_alloc(npages)) < 0) { pthread_mutex_unlock(&lk); rc_say("the window: no room for %u pages\n", npages); return -1; }
  for (i = 0; i < npages; i++) win_set((unsigned)at + i, pages ? pages[i] : (unsigned long long)phys + (unsigned long long)i * 4096, cached);
  win_flush((unsigned)at, npages);
  pthread_mutex_unlock(&lk);
  *gpu = (unsigned long long)(info.win_first + (unsigned)at) * 4096;
  return 0;
}

int ig_win_map(unsigned long phys, unsigned int npages, int cached, unsigned long long * gpu)
{
  return win_map(phys, NULL, npages, cached, gpu);
}

int ig_win_words(unsigned int n)
{
  int at;
  if (!win_on || info.pte_bytes != 4) return -1;
  pthread_mutex_lock(&lk);
  at = win_alloc(n + 15);                     /* (15 more: its start on 64 bytes) */
  pthread_mutex_unlock(&lk);
  return at < 0 ? -1 : (int)((info.win_first + (unsigned)at + 15) & ~15u);
}
void ig_win_word(unsigned int entry, unsigned int v)
{
  if (win_on && entry >= info.win_first && entry < info.win_first + WIN) gtt_write(win_gtt, win_skip + entry - info.win_first, v);
}
void ig_win_words_done(unsigned int last)
{
  if (!win_on || last < info.win_first || last >= info.win_first + WIN) return;
  (void)gtt_read(win_gtt, win_skip + last - info.win_first);
  ig_gtt_flush();
}

void ig_win_unmap(unsigned long long gpu, unsigned int npages)
{
  unsigned int at, i;
  if (!win_on || gpu < (unsigned long long)info.win_first * 4096) return;
  at = (unsigned int)(gpu / 4096 - info.win_first);
  pthread_mutex_lock(&lk);
  for (i = at; i < at + npages && i < WIN; i++) {
    win_used[i / 8] &= (unsigned char)~(1u << (i % 8));
    win_set(i, dummy_phys, 1);
  }
  if (at < WIN) win_flush(at, (at + npages <= WIN ? npages : WIN - at));
  pthread_mutex_unlock(&lk);
}

/* ---- memory ---- */

/* (any free pages, in order by the GTT: a machine hours up has no large
   pieces, mynos-9t3u; phys: the first's, the memory's name) */
#define SMAX 192                                /* (a decoder's: 37 pieces; the programs' 3D contexts: 65) */
static struct { void * cpu; unsigned long phys, bytes, * pages; int used; } spool[SMAX];
static int nspool;

int ig_alloc(unsigned long bytes, const char * who, struct ig_mem * m)
{
  int i, k = -1;
  void * p = NULL;
  unsigned long phys = 0, * pages = NULL;
  bytes = (bytes + 4095) & ~4095ul;
  pthread_mutex_lock(&lk);
  for (i = 0; i < nspool; i++)
    if (!spool[i].used && spool[i].bytes == bytes) { k = i; spool[i].used = 1; p = spool[i].cpu; phys = spool[i].phys; pages = spool[i].pages; break; }
  pthread_mutex_unlock(&lk);
  if (k < 0) {
    if (bytes / 4096 > 4096 || !(pages = calloc(bytes / 4096, sizeof *pages)) ||
        !(p = mynos_dmaAlloc((int)(bytes / 4096) | MYNOS_DMA_SCATTERED, pages))) {
      free(pages);
      rc_say("memory: no %lu KB for %s\n", bytes >> 10, who);
      return -1;
    }
    phys = pages[0];
    pthread_mutex_lock(&lk);
    if (nspool < SMAX) { k = nspool++; spool[k].cpu = p; spool[k].phys = phys; spool[k].pages = pages; spool[k].bytes = bytes; spool[k].used = 1; }
    pthread_mutex_unlock(&lk);
  } else memset(p, 0, bytes);
  ig_clflush(p, bytes);
  m->cpu = p; m->phys = phys; m->bytes = bytes;
  i = win_map(phys, pages, (unsigned)(bytes / 4096), 1, &m->gpu);
  if (k < 0) free(pages);                       /* (not in the pool: full) */
  if (i < 0) { ig_free(m); return -1; }
  rc_trace("memory: %lu KB from %lx (GTT %llx) for %s\n", bytes >> 10, phys, m->gpu, who);
  return 0;
}

void ig_free(struct ig_mem * m)
{
  int i;
  if (m->gpu) ig_win_unmap(m->gpu, (unsigned)(m->bytes / 4096));
  pthread_mutex_lock(&lk);
  for (i = 0; i < nspool; i++) if (spool[i].used && spool[i].phys == m->phys) spool[i].used = 0;
  pthread_mutex_unlock(&lk);
  m->cpu = NULL; m->gpu = 0;
}

void ig_free_back(struct ig_mem * m)
{
  int i;
  void * cpu = (void *)m->cpu;
  unsigned long bytes = m->bytes, phys = m->phys;
  ig_free(m);
  pthread_mutex_lock(&lk);
  for (i = 0; i < nspool; i++)
    if (spool[i].phys == phys && !spool[i].used) { free(spool[i].pages); spool[i] = spool[--nspool]; munmap(cpu, bytes); break; }
  pthread_mutex_unlock(&lk);
}

/* ---- imports ---- */

int ig_import(unsigned long phys, unsigned long bytes, unsigned long long * gpu)
{
  unsigned int n = (unsigned int)((bytes + 4095) / 4096), i, skip;
  int at;
  if (!win_on || !n || (phys & 4095)) return -1;
  if (phys < info.gmadr || phys >= info.gmadr + (1ul << 30))   /* (RAM: its own pages, cached) */
    return ig_win_map(phys, n, 1, gpu);
  /* the aperture (the screen): each page as the firmware's GTT entry
     says, mapped again in gpud's window (uncached on Gen7: the display
     reads memory, not the LLC) */
  {
    unsigned int e0 = (unsigned int)((phys - info.gmadr) / 4096);
    volatile void * g;
    if (e0 + n > info.win_first || n > WIN || !(g = gtt_map(e0, n, &skip))) {
      rc_say("import: %lx not in the aperture's entries\n", phys);
      return -1;
    }
    for (i = 0; i < n; i++)
      if (!pte_valid(gtt_read(g, skip + i))) { rc_say("import: the aperture's entry %u not valid\n", e0 + i); return -1; }
    pthread_mutex_lock(&lk);
    if ((at = win_alloc(n)) < 0) { pthread_mutex_unlock(&lk); rc_say("the window: no room for %u pages\n", n); return -1; }
    for (i = 0; i < n; i++) win_set((unsigned)at + i, pte_decode(gtt_read(g, skip + i)), 0);
    win_flush((unsigned)at, n);
    pthread_mutex_unlock(&lk);
    *gpu = (unsigned long long)(info.win_first + (unsigned)at) * 4096;
    rc_trace("import: the aperture's %u pages from entry %u (page %llx...) at %llx\n", n, e0,
             pte_decode(gtt_read(g, skip)), *gpu);
  }
  return 0;
}

void ig_release(unsigned long long gpu, unsigned long bytes) { ig_win_unmap(gpu, (unsigned)((bytes + 4095) / 4096)); }

/* ---- the GTT's test: a page of RAM in one of the aperture's entries
   (above the screen's), written through the aperture and read in RAM,
   and the other way; the entry given back at once ---- */

int ig_gtt_test(void)
{
  static volatile unsigned int * ap;
  static unsigned int ap_entry;
  static unsigned int * page;
  static unsigned long page_phys;
  unsigned int e = (unsigned int)((((info.fb_gtt + info.fb_bytes + (2ul << 20) - 1) & ~((2ul << 20) - 1)) + (2ul << 20)) / 4096);
  unsigned int skip, i, bad1 = 0, bad2 = 0, bad0 = 0;
  unsigned long long was;
  volatile void * g;
  if ((unsigned long long)e * 4096 >= (256ull << 20)) {
    rc_say("the GTT's test: no aperture entry under 256 MB above the screen: left out (the blitter's tests say)\n");
    return 1;
  }
  if (!page && !(page = mynos_dmaAlloc(1, &page_phys))) return -1;
  if (!(g = gtt_map(e, 1, &skip))) return -1;
  if (!ap || ap_entry != e) { if (!(ap = mynos_mapPhysical(info.gmadr + (unsigned long)e * 4096, 1))) return -1; ap_entry = e; }
  was = gtt_read(g, skip);
  memset(page, 0, 4096);
  ig_clflush(page, 4096);
  gtt_write(g, skip, pte_encode(page_phys, 1));
  (void)gtt_read(g, skip);
  ig_gtt_flush();
  for (i = 0; i < 1024; i++) ap[i] = 0x5A000000u + i * 2654435761u % 0x1000000u;
  for (i = 0; i < 1024; i++) if (ap[i] != 0x5A000000u + i * 2654435761u % 0x1000000u) bad0++;
  ig_clflush(page, 4096);
  for (i = 0; i < 1024; i++) if (page[i] != 0x5A000000u + i * 2654435761u % 0x1000000u) bad1++;
  for (i = 0; i < 1024; i++) page[i] = ~(0x5A000000u + i * 2654435761u % 0x1000000u);
  ig_clflush(page, 4096);
  for (i = 0; i < 1024; i++) if (ap[i] != ~(0x5A000000u + i * 2654435761u % 0x1000000u)) bad2++;
  gtt_write(g, skip, was);
  (void)gtt_read(g, skip);
  ig_gtt_flush();
  rc_say("the GTT's test: entry %u (was %llx) the page %lx: written through the aperture, read back there %s, "
         "in RAM %s (%u of 1024 words wrong); written in RAM, read through the aperture %s (%u wrong); the entry given back\n",
         e, was, page_phys, bad0 ? "WRONG" : "right", bad1 ? "WRONG" : "right", bad1, bad2 ? "WRONG" : "right", bad2);
  if (bad1 || bad2) rc_say("the GTT's test: first words: aperture %08x, RAM %08x\n", ap[0], page[0]);
  return bad0 || bad1 || bad2 ? -1 : 0;
}

/* ---- the GT's power and clock (read only) ---- */

unsigned int ig_rc_state(void) { return ig_rreg(GEN6_GT_CORE_STATUS) & 7; }

const char * ig_rc_name(unsigned int st)
{
  return st == 0 ? "RC0" : st == 2 ? "RC3" : st == 3 ? "RC6" : st == 4 ? "RC7" : "RC?";
}

void ig_power_log(const char * when)
{
  unsigned int rp = ig_rreg(GEN6_RPSTAT1), cap, cagf, mhz, rp0, rp1, rpn, st = ig_rc_state();
  if (info.gen >= 9) {
    cagf = rp >> 23 & 0x1FF;
    mhz = cagf * 50 / 3;
    if (info.lp) {
      cap = ig_rreg(BXT_RP_STATE_CAP);
      rp0 = (cap >> 16 & 0xFF) * 50 / 3; rp1 = (cap >> 8 & 0xFF) * 50 / 3; rpn = (cap & 0xFF) * 50 / 3;
    } else {
      cap = ig_rreg(GEN6_RP_STATE_CAP);
      rp0 = (cap & 0xFF) * 50; rp1 = (cap >> 8 & 0xFF) * 50; rpn = (cap >> 16 & 0xFF) * 50;
    }
  } else {
    cagf = rp >> 8 & 0x7F;
    mhz = cagf * 50;
    cap = ig_rreg(GEN6_RP_STATE_CAP);
    rp0 = (cap & 0xFF) * 50; rp1 = (cap >> 8 & 0xFF) * 50; rpn = (cap >> 16 & 0xFF) * 50;
  }
  rc_say("the GT's power (%s): %s (GT_CORE_STATUS %08x), RC_CONTROL %08x, RC_STATE %08x, RC6 residency %08x, %s %08x, "
         "the power wells %08x; its clock: CAGF %u, %u MHz (RPSTAT1 %08x), asked RPNSWREQ %08x, RP_CONTROL %08x, "
         "RP_STATE_CAP %08x (RP0 %u, RP1 %u, RPn %u MHz)\n", when, ig_rc_name(st), ig_rreg(GEN6_GT_CORE_STATUS),
         ig_rreg(GEN6_RC_CONTROL), ig_rreg(GEN6_RC_STATE), ig_rreg(GEN6_GT_GFX_RC6),
         info.gen >= 9 ? "PG_ENABLE" : "PG_ENABLE (none on Gen7)", info.gen >= 9 ? ig_rreg(GEN9_PG_ENABLE) : 0,
         info.gen >= 9 ? ig_rreg(GEN9_PWRGT_DOMAIN_STATUS) : 0, cagf, mhz, rp, ig_rreg(GEN6_RPNSWREQ),
         ig_rreg(GEN6_RP_CONTROL), cap, rp0, rp1, rpn);
}

/* the variants (mynos-rawl.5's round 29c: a batch's ~7 ms on the Y11),
   each its own switch, so one round compares them: gpubltspin (waits spun
   longer), gpubltfw (forcewake held while the blitter is up: intel_blt.c),
   gpubltrc6 (RC6 off while gpud's engines are up), gpubltpg (Gen9: the
   render's and media's power gating off), gpubltslow (as before the hold
   and the clock: forcewake let go at once, the clock as found) */
static char variant[160];

const char * ig_variant(void) { return variant; }

static void variants_read(void)
{
  char w[16];
  int n = 0;
  int slow = mynos_switch("gpubltslow", NULL, 0) != NULL;
  ig_spin_us = 400;
  ig_fw_hold(!slow);
  clk_off = slow;
  variant[0] = 0;
  if (mynos_switch("gpubltspin", w, sizeof w)) {
    long v = strtol(w, NULL, 10);
    ig_spin_us = v > 0 && v <= 100000 ? (unsigned int)v : 5000;
    n += snprintf(variant + n, sizeof variant - (size_t)n, "gpubltspin %u us", ig_spin_us);
  }
  if (slow) n += snprintf(variant + n, sizeof variant - (size_t)n, "%sgpubltslow", n ? ", " : "");
  if (mynos_switch("gpubltfw", NULL, 0)) n += snprintf(variant + n, sizeof variant - (size_t)n, "%sgpubltfw", n ? ", " : "");
  if (mynos_switch("gpubltrc6", NULL, 0)) n += snprintf(variant + n, sizeof variant - (size_t)n, "%sgpubltrc6", n ? ", " : "");
  if (mynos_switch("gpubltpg", NULL, 0)) n += snprintf(variant + n, sizeof variant - (size_t)n, "%sgpubltpg", n ? ", " : "");
  (void)n;
}

/* RC6 and the power gating off while gpud's engines are up (forcewake
   held: i915's __intel_rc6_disable), journaled: given back at the end */
static void variants_apply(void)
{
  if (mynos_switch("gpubltrc6", NULL, 0)) {
    rc_say("gpubltrc6: RC6 off while gpud's engines are up (RC_CONTROL %08x -> 0)\n", ig_rreg(GEN6_RC_CONTROL));
    ig_wreg(GEN6_RC_CONTROL, 0);
  }
  if (mynos_switch("gpubltpg", NULL, 0)) {
    if (info.gen >= 9) {
      rc_say("gpubltpg: the render's and media's power gating off (PG_ENABLE %08x -> 0)\n", ig_rreg(GEN9_PG_ENABLE));
      ig_wreg(GEN9_PG_ENABLE, 0);
    } else rc_say("gpubltpg: not applicable (Gen7: no power wells' gating)\n");
  }
}

/* ---- up and down ---- */

void ig_up(void)
{
  int gtt = mynos_switch("gpugtt", NULL, 0) != NULL, blt = mynos_switch("gpublt", NULL, 0) != NULL,
      mfx, r3d;
  char w[16];
  long long t0 = ig_now_us();
  /* the media engine: on Ivy Bridge by itself, unless its switch says
     "off"; on Gen9 with its switch (not tried there yet, mynos-rawl.6) */
  mfx = mynos_switch("gpumfx", w, sizeof w) ? strcmp(w, "off") != 0 : info.gen == 7;
  r3d = mynos_switch("gpu3d", w, sizeof w) ? strcmp(w, "off") != 0 : info.gen == 7;
  up_gtt = 0; gtt_tested = -2;
  if (blt || mfx || r3d) gtt = 1;
  variants_read();
  rc_say("switches: gpugtt %s, gpublt %s, gpumfx %s, gpu3d %s%s%s\n", gtt ? "on" : "off", blt ? "on" : "off", mfx ? "on" : "off", r3d ? "on" : "off", variant[0] ? "; " : "", variant);
  if (!gtt) { rc_say("up: nothing asked (the GPU found and logged only)\n"); return; }
  if (ig_fw_get() < 0) return;
  probe_engine_regs("with forcewake");
  if (!(pci_cmd_was & 4)) {
    pci_write16(0, 2, 0, 4, (pci_cmd_was | 4) & 0xFFFF);
    bme_set = 1;
    rc_say("PCI: bus mastering on (command %04x -> %04x)\n", pci_cmd_was, pci_read32(0, 2, 0, 4) & 0xFFFF);
  }
  if (info.gen >= 9 && info.lp) {
    /* Atom's GT snoops the processor's caches only where the PPAT's
       entry 0 (the global GTT's, always) says so (i915's
       chv_setup_private_ppat) */
    unsigned int pat = ig_rreg(GEN8_PRIVATE_PAT_LO);
    if (!(pat & CHV_PPAT_SNOOP)) {
      rc_say("PPAT: entry 0 (%02x) not snooped: snooped\n", pat & 0xFF);
      ig_wreg(GEN8_PRIVATE_PAT_LO, pat | CHV_PPAT_SNOOP);
    } else rc_say("PPAT: entry 0 (%02x) snooped already\n", pat & 0xFF);
  }
  if (blt) {
    ig_power_log("as found");
    variants_apply();
  }
  if (ig_win_up() < 0) { ig_fw_put(); return; }
  gtt_tested = ig_gtt_test();
  up_gtt = gtt_tested >= 0;
  rc_say("GTT: %s\n", up_gtt ? (gtt_tested ? "up (its test left out)" : "up (its test right)") : "its test wrong: no engines");
  if (up_gtt && blt) ig_blt_up();
  ig_fw_put();
  rc_say("up in %lld ms: in hardware: %s\n", (ig_now_us() - t0) / 1000,
         ig_blt_live() ? "copies, fills (the blitter: no scaling, no YUV, no blending)" : "nothing");
  if (ig_blt_live()) ig_blt_probe();
  if (up_gtt && mfx && ig_fw_get() == 0) { ig_mfx_up(); ig_fw_put(); }
  if (up_gtt && r3d) ig_render_up();
}

void ig_down(void)
{
  if (!mmio) return;
  if (!njournal && !win_on && !bme_set && !fw_count && !fw_lingers) return;     /* (nothing written: the probe's alone) */
  ig_fw_get();
  ig_render_down();
  ig_mfx_down();
  ig_blt_down();
  ig_win_down();
  give_back_regs();
  fw_put_all();
  if (bme_set) {
    pci_write16(0, 2, 0, 4, pci_cmd_was & 0xFFFF);
    bme_set = 0;
    rc_say("PCI: bus mastering off again\n");
  }
  up_gtt = 0;
}

#define CAN_COPY 1
#define CAN_FILL 32
#define CAN_NONCOHERENT 64

unsigned int ig_can(void)
{
  unsigned int c = 0;
  if (ig_blt_live()) c |= CAN_COPY | CAN_FILL;
  if (c && ig_coherent() == 0) c |= CAN_NONCOHERENT;
  return c;
}

void ig_name(char * out, int n) { snprintf(out, (size_t)n, "Intel %s (8086:%04x)", info.family, info.device); }

void ig_engines(char * out, int n)
{
  snprintf(out, (size_t)n, "%s%s%s", up_gtt ? "the GTT's window; " : "", ig_blt_live() ? "the blitter; " : "", ig_mfx_live() ? "the media engine" : "");
}

void ig_status(char * out, int n)
{
  char b[900], v[200], r[500];
  ig_blt_status(b, sizeof b);
  ig_mfx_status(v, sizeof v);
  ig_render_status(r, sizeof r);
  snprintf(out, (size_t)n, "Intel %s 8086:%04x, the GTT %u entries, stolen %lu MB, the window %u-%u\nGTT: %s\n%s\n%s\n%s\n",
           info.family, info.device, info.gtt_entries, info.stolen_bytes >> 20, info.win_first,
           info.win_first + info.win_entries - 1,
           up_gtt ? (gtt_tested ? "up (its test left out)" : "up (its test right)") : gtt_tested == -1 ? "its test wrong" : "off (no engine asked for: /etc/drivers/gpugtt, gpublt, gpumfx, gpu3d)", b, v, r);
}

#else   /* the Intel backend is x86_64's, as displayd's igfx.c */

int ig_probe(void) { return -1; }
void ig_up(void) { }
void ig_down(void) { }
unsigned int ig_can(void) { return 0; }
void ig_name(char * out, int n) { snprintf(out, (size_t)n, "?"); }
void ig_engines(char * out, int n) { snprintf(out, (size_t)n, "%s", ""); }
void ig_status(char * out, int n) { snprintf(out, (size_t)n, "no Intel backend here\n"); }
int ig_import(unsigned long phys, unsigned long bytes, unsigned long long * gpu) { (void)phys; (void)bytes; (void)gpu; return -1; }
void ig_release(unsigned long long gpu, unsigned long bytes) { (void)gpu; (void)bytes; }

#endif
