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
 * intel_int.h: gpud's Intel backend (mynos-rawl.5; doc/decisions/gpu.md,
 * "Intel"): what gpud.c calls, and what the Intel files share. Ivy Bridge
 * (Gen7: HD 2500/4000, 8086:015x/016x, legacy ring buffers) and Gen9's
 * family (Gemini Lake's UHD 600/605, 8086:3184/3185, first; execlists),
 * x86_64 only, as displayd's igfx.c: elsewhere ig_probe finds nothing.
 *
 * Who touches what on the one PCI device (00:02.0), igfx.c (displayd)
 * the display engine, gpud the GT: see intel_core.c's head and gpu.md.
 */
#ifndef INTEL_INT_H
#define INTEL_INT_H

/* ---- for gpud.c ---- */

/* the GPU found (00:02.0, Intel, VGA class, Ivy Bridge or Gen9), BAR0's
   registers and the GTT mapped, what the firmware left logged; nothing
   written: 0, or -1 (gpud has nothing to do) */
int ig_probe(void);
/* the switches read (/etc/drivers: gpugtt, the GTT window and its test;
   gpublt, the blitter, with the window), each up as a ladder of
   self-tests, logged */
void ig_up(void);
/* the engines stopped, the GTT's entries and every register written
   given back, forcewake let go: the GPU as the firmware left it */
void ig_down(void);
/* gpu/1's caps bits (gpud.c's CAN_*) */
unsigned int ig_can(void);
void ig_name(char * out, int n);
void ig_engines(char * out, int n);
void ig_status(char * out, int n);
/* memory imported: RAM's pages, or the aperture's (the screen: its pages
   as the firmware's GTT entries say), mapped in gpud's window: 0 and its
   GPU address, or -1 */
int ig_import(unsigned long phys, unsigned long bytes, unsigned long long * gpu);
void ig_release(unsigned long long gpu, unsigned long bytes);
/* the blitter's jobs, in this submit's batch (handed to the engine at
   ig_fence): rows of 32-bit pixels copied; filled with a colour.
   Addresses are gpud's window's, 4 bytes aligned; pitches in bytes */
int ig_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
            unsigned int row_bytes, unsigned int rows);
int ig_fill(unsigned long long dst, unsigned int pitch, unsigned int row_bytes, unsigned int rows,
            unsigned int colour);
int ig_blt_live(void);
/* the batch handed over: its fence; ig_done, ig_wait (us at most: past
   200 ms after its hand-over the engine is hung, stopped, no more jobs) */
unsigned int ig_fence(void);
int ig_done(unsigned int seq);
int ig_wait(unsigned int seq, unsigned int us);

/* ---- shared by the Intel files ---- */

struct ig_info {
  unsigned short device;
  unsigned char revision;
  int gen;                              /* 7 (Ivy Bridge) or 9 (Gen9's family; 95: Gemini Lake's 9.5) */
  int lp;                               /* Apollo or Gemini Lake: no LLC */
  int llc;                              /* the GT shares the processor's last level cache */
  const char * family;
  unsigned long bar0, gmadr;            /* registers and GTT; the aperture */
  unsigned int ggc;                     /* GMCH_CTRL as found */
  unsigned int gtt_entries;             /* the global GTT's */
  unsigned int pte_bytes;               /* 4 (Gen7) or 8 */
  unsigned long gtt_phys;               /* the GTT's entries (BAR0 + 2 MB, or + 8 MB) */
  unsigned long stolen, stolen_bytes;   /* BDSM, GMCH_CTRL's size */
  unsigned int win_first, win_entries;  /* gpud's window of the GTT */
  unsigned int igfx_first;              /* the lowest entry igfx.c may take */
  unsigned long fb_gtt, fb_bytes;       /* the screen's surface (the shown plane's) in the GTT */
};
const struct ig_info * ig_info(void);

/* the log (radeon_core.c's: one gpud.txt, the kernel's log) */
void rc_say(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
void rc_trace(const char * fmt, ...) __attribute__((format(printf, 1, 2)));

/* registers: reads; writes journaled (the value before gpud's first,
   given back at the end, the last written first), logged or not (hot);
   masked registers (the bits' mask in the top 16) journaled by their
   bits; pulses never given back (triggers, a handshake) */
unsigned int ig_rreg(unsigned int reg);
void ig_wreg(unsigned int reg, unsigned int v);
void ig_wreg_hot(unsigned int reg, unsigned int v);
void ig_wmasked(unsigned int reg, unsigned int mask, unsigned int bits);
void ig_wreg_pulse(unsigned int reg, unsigned int v);

/* forcewake (every domain: render, GT, media): held while counted */
int ig_fw_get(void);
void ig_fw_put(void);
/* let go at once (0), or 25 ms after its last use (1: the default) */
void ig_fw_hold(int on);
/* forcewake held: the GT's highest clock asked, until it is let go */
void ig_clock_up(void);

/* time: the calibrated cycle counter (CLOCK_MONOTONIC's ticks are 1 ms,
   mynos-7pzz) */
long long ig_now_us(void);
void ig_udelay(unsigned int us);
/* until (reg & mask) == value, us at most: 0, or -1 */
int ig_wait_reg(unsigned int reg, unsigned int mask, unsigned int value, unsigned int us);
/* a wait's pause, the wait begun at since (ig_now_us): spun on the cycle
   counter (2 us) for its first ig_spin_us, then slept (the 1 ms clock's
   ticks). ig_spin_us: 400, or gpubltspin's (a word: us, 5000 if none) */
extern unsigned int ig_spin_us;
void ig_pause(long long since);

/* the GT's power and clock logged (read only: RC6's state and residency,
   the power wells' gating, the actual frequency, RP_STATE_CAP) */
void ig_power_log(const char * when);
/* the GT's state (GEN6_GT_CORE_STATUS 2:0), read without forcewake */
unsigned int ig_rc_state(void);
const char * ig_rc_name(unsigned int st);
/* the variant switches on (for the logs): "" or e.g. "gpubltspin 5000 us, gpubltrc6" */
const char * ig_variant(void);

/* the processor's caches written back and dropped over [p, p + n) (the
   GT does not see them on a Gemini Lake unless snooped) */
void ig_clflush(const volatile void * p, unsigned long n);

/* gpud's window: up (its entries saved, the dummy page in each; Gen9's
   page tables, a PPGTT aliasing it), its pages mapped (the GTT's and the
   PPGTT's entries), down (the entries given back) */
int ig_win_up(void);
int ig_win_live(void);
void ig_win_down(void);
/* npages of physical pages from phys (RAM: cached = 1, the GT's caches
   coherent with the processor's; 0, the screen's stolen memory: uncached
   on Gen7) mapped: 0 and their GPU address, or -1 */
int ig_win_map(unsigned long phys, unsigned int npages, int cached, unsigned long long * gpu);
void ig_win_unmap(unsigned long long gpu, unsigned int npages);
/* n entries of the window that hold no pages but a Gen7 page directory's
   words (the first on a multiple of 16): their first, from the GTT's
   start, or -1; a word written; read back and the GT's TLBs flushed;
   given back by ig_win_unmap */
int ig_win_words(unsigned int n);
void ig_win_word(unsigned int entry, unsigned int v);
void ig_win_words_done(unsigned int last);
/* the PPGTT's 4 page directories' physical addresses (Gen9) */
void ig_ppgtt_pdps(unsigned long long pd[4]);
/* the GT's TLBs: the GTT's (GFX_FLSH_CNTL) */
void ig_gtt_flush(void);

/* system memory for gpud (rings, contexts, tests): zeroed, one piece,
   mapped in the window */
struct ig_mem { volatile void * cpu; unsigned long phys, bytes; unsigned long long gpu; };
int ig_alloc(unsigned long bytes, const char * who, struct ig_mem * m);
void ig_free(struct ig_mem * m);
/* and its pages back to the system (ig_free keeps them for the next
   ig_alloc of their size): large pieces of a session */
void ig_free_back(struct ig_mem * m);

/* the GTT's test through the aperture (gpugtt): 0 right, 1 left out (no
   aperture entry above the screen), -1 wrong */
int ig_gtt_test(void);

/* an engine fed with commands (intel_ring.c): one thread at a time */
#define RG_BYTES     (256u << 10)
#define RG_FENCE_DW  0x40                /* (the status page's dwords: the CSB's mirror is 0x10-0x1F) */
#define RG_FLUSH_DW  0x42
#define RG_STAMP0_DW 0x48
#define RG_STAMP1_DW 0x4A
struct ig_ring {
  /* which: its registers' base, Gen7's status page register and faults,
     its bit of GDRST; what kind */
  const char * name;
  unsigned int base, hws_gen7, fault_gen7, reset;
  int bsd, rcs;                         /* the video engine; the render engine (Gen7's: flushed by PIPE_CONTROL) */
  unsigned int hang_us;                 /* a batch longer than this is a hang */
  long long due_us;                     /* how long the next batch may take (a guess: how its wait sleeps) */
  /* its state */
  struct ig_mem ring, hws, ctx;
  volatile unsigned int * R, * H, * ST; /* the ring, the status page, the context's register state */
  int started, hung, batch_open, busy, stamps;
  unsigned int wpos, batch_start, seq, submitted;
  unsigned long long desc;
  unsigned int csb_rp;
  int csb_idle, csb_active, csb_quiet_said, trace_csb;
  long long t_submit, worst_us, sum_us;
  unsigned long batches;
  char why_not[160];
};
int rg_up(struct ig_ring * e);
void rg_down(struct ig_ring * e);
/* a batch: begun (the one before waited for), its dwords (room for n in
   one piece first), or commands elsewhere run; handed over: its fence;
   done, waited for (us at most) */
int rg_begin(struct ig_ring * e);
int rg_room(struct ig_ring * e, unsigned int n);
void rg_emit(struct ig_ring * e, unsigned int v);
int rg_call(struct ig_ring * e, unsigned long long commands);
void rg_pipe(struct ig_ring * e, unsigned int flags, unsigned int value);
unsigned int rg_fence(struct ig_ring * e);
int rg_done(struct ig_ring * e, unsigned int seq);
int rg_wait(struct ig_ring * e, unsigned int seq, unsigned int us);
/* for the self-tests */
int rg_retire(struct ig_ring * e, int block);
unsigned int rg_hws(struct ig_ring * e, int dw);
void rg_csb_poll(struct ig_ring * e);
void rg_state(struct ig_ring * e, const char * when);
void rg_hang(struct ig_ring * e, const char * why);
void rg_stop_engine(struct ig_ring * e, int reset);

/* the media engine (intel_mfx.c): H.264 for mediad, decode/1 */
int ig_mfx_up(void);
void ig_mfx_down(void);
int ig_mfx_live(void);
void ig_mfx_status(char * out, int n);

/* the render engine (intel_render.c): render/1 on Ivy Bridge */
void ig_render_up(void);
void ig_render_down(void);
void ig_render_status(char * out, int n);
int ig_render_state(char * out, int n);   /* USAGE_* (usage.h), and why in words */

/* the blitter (intel_blt.c) */
int ig_blt_up(void);
void ig_blt_down(void);
void ig_blt_status(char * out, int n);
/* after the ladder, forcewake let go: a few batches' phases timed (the
   cycle counter, the GT's RING_TIMESTAMP), then the service path's 4 KB
   fills and 2 MB copies (gpu/1's own: forcewake from none, gpud's waits),
   each in a line; the tests' memory freed */
void ig_blt_probe(void);
/* whether the GT sees the processor's caches (the blitter's test): 1, 0,
   -1 not known */
int ig_coherent(void);

#endif
