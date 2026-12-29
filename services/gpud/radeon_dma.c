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
 * radeon_dma.c: a Radeon Palm's async DMA engine (mynos-rawl.1; from
 * mynos-6hp8's, displayd's radeon.c, where on the ASUS X501U, round 15,
 * its first write was never done). Linux's radeon is the reference (MIT):
 * r600_dma.c's r600_dma_resume and _ring_test (in 3.9 with a soft reset
 * of the engine first), evergreen_dma.c's packets, evergreen.c's
 * wrestler_golden_registers (DMA_CNTL 0x08421000).
 *
 * Brought up as a ladder, each rung logged with the registers before and
 * after, so that a round says where it breaks: the engine reset; its ring
 * in video memory writing a word into video memory (no GART at all); the
 * same into a page of system memory through the GART (bus mastering, the
 * GART's entries, the snoop); the ring itself in system memory (Linux's
 * place); copies between the two, compared; then the copy's speed. The
 * ring stays where the ladder got highest. Waits bounded (100 ms a rung).
 *
 * Every hand-over of the ring padded with NOPs to 16 dwords, as Linux's
 * (radeon_ring_commit: the fetch's size): round 15's first write, a packet
 * of 4 dwords, was not, a first suspect.
 *
 * Switches (/etc/drivers): gpudma brings it up; gpudmanoreset leaves out
 * the engine's soft reset; gpudmanogolden leaves DMA_CNTL as the firmware
 * left it (else Linux's golden value for Palm); gpunopad leaves the ring
 * unpadded (round 15's way, to tell whether that was it).
 */
#include <stdio.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include "radeon_int.h"
#include "radeon_regs.h"

#define RING_DW   16384                         /* 64 KB */

static struct rc_mem ring_v, ring_s, test_v, test_s, fence_s;
static volatile unsigned int * ring;            /* where the engine reads it now */
static unsigned long long ring_gpu;
static int ring_in_vram;
static unsigned int wptr, seq;
static volatile unsigned int * fence;           /* its value written by the engine */
static unsigned long long fence_gpu;
static int live;
static pthread_mutex_t dlk = PTHREAD_MUTEX_INITIALIZER;
static char result[400];

int rdma_live(void) { return live; }

const volatile unsigned int * rdma_fence_page(unsigned long long * gpu) { if (!live) return NULL; *gpu = fence_gpu; return fence; }

static void put(unsigned int v) { ring[wptr % RING_DW] = v; wptr++; }

static int nopad;                               /* (/etc/drivers/gpunopad: round 15's way, unpadded) */

/* the new dwords handed to the engine: padded with NOPs to 16 dwords
   first (Linux's radeon_ring_commit: "we pad to match fetch size", the
   DMA ring's align_mask 15; round 15's first write, 4 dwords, was not) */
static void kick(void)
{
  if (!nopad) while (wptr & 15) put(DMA_PACKET(DMA_PACKET_NOP, 0, 0));
  __sync_synchronize();
  if (ring_in_vram) { (void)ring[0]; rc_hdp_flush(); }   /* (the write-combining buffers out, the host path flushed) */
  rc_wreg_hot(DMA_RB_WPTR, (wptr % RING_DW) << 2);
}

/* dwords free in the ring (the engine's read pointer, bytes) */
static unsigned int room(void)
{
  unsigned int r = (rc_rreg(DMA_RB_RPTR) >> 2) % RING_DW, w = wptr % RING_DW;
  return (r + RING_DW - w - 1) % RING_DW;
}

static int wait_room(unsigned int n)
{
  long long end = rc_now_us() + 200000;
  n += 16;                                            /* (the padding) */
  while (room() < n) {
    if (rc_now_us() > end) return -1;
    rc_udelay(20);
  }
  return 0;
}

static void regs(const char * when)
{
  rc_say("dma %s: DMA_STATUS %08x, DMA_RB_CNTL %08x, BASE %08x, RPTR %08x, WPTR %08x, IB_CNTL %08x, DMA_CNTL %08x, "
         "DMA_MODE %08x, SRBM_STATUS2 %08x, SRBM_STATUS %08x, VM_L2_STATUS %08x\n", when, rc_rreg(DMA_STATUS_REG),
         rc_rreg(DMA_RB_CNTL), rc_rreg(DMA_RB_BASE), rc_rreg(DMA_RB_RPTR), rc_rreg(DMA_RB_WPTR), rc_rreg(DMA_IB_CNTL),
         rc_rreg(DMA_CNTL), rc_rreg(DMA_MODE), rc_rreg(SRBM_STATUS2), rc_rreg(SRBM_STATUS), rc_rreg(VM_L2_STATUS));
}

/* the engine stopped, its ring at gpu (video memory or the GART), the
   pointers 0, started (r600_dma_resume) */
static void ring_start(volatile unsigned int * cpu, unsigned long long gpu, int vram)
{
  rc_wreg(DMA_RB_CNTL, rc_rreg(DMA_RB_CNTL) & ~DMA_RB_ENABLE);
  memset((void *)cpu, 0, RING_DW * 4);
  ring = cpu; ring_gpu = gpu; ring_in_vram = vram; wptr = 0;
  if (vram) { __sync_synchronize(); (void)cpu[0]; rc_hdp_flush(); }
  rc_wreg(DMA_SEM_INCOMPLETE_TIMER_CNTL, 0);
  rc_wreg(DMA_SEM_WAIT_FAIL_TIMER_CNTL, 0);
  rc_wreg(DMA_RB_CNTL, DMA_RB_SIZE(14));          /* (log2 of 16384 dwords) */
  rc_wreg(DMA_RB_RPTR, 0);
  rc_wreg(DMA_RB_WPTR, 0);
  rc_wreg(DMA_RB_RPTR_ADDR_HI, (unsigned int)((fence_gpu + 64) >> 32) & 0xFF);
  rc_wreg(DMA_RB_RPTR_ADDR_LO, (unsigned int)(fence_gpu + 64) & 0xFFFFFFFCu);
  rc_wreg(DMA_RB_BASE, (unsigned int)(gpu >> 8));
  rc_wreg(DMA_IB_CNTL, DMA_IB_ENABLE);
  rc_wreg(DMA_CNTL, rc_rreg(DMA_CNTL) & ~CTXEMPTY_INT_ENABLE);
  rc_wreg(DMA_MODE, 1);
  rc_wreg(DMA_RB_WPTR, 0);
  rc_wreg(DMA_RB_CNTL, DMA_RB_SIZE(14) | DMA_RB_ENABLE);
}

/* a word written by the engine at gpu, seen at cpu within 100 ms: 0 and
   the microseconds in *us, or -1 */
static int write_test(unsigned long long gpu, volatile unsigned int * cpu, unsigned int v, long long * us)
{
  long long t0;
  *cpu = 0;
  __sync_synchronize();
  if (wait_room(8) < 0) return -1;
  put(DMA_PACKET(DMA_PACKET_WRITE, 0, 1));
  put((unsigned int)gpu & 0xFFFFFFFCu);
  put((unsigned int)(gpu >> 32) & 0xFF);
  put(v);
  t0 = rc_now_us();
  kick();
  while (rc_now_us() - t0 < 100000) {
    rc_hdp_flush();                               /* (the host path's read cache: video memory's word read again) */
    if (*cpu == v) { *us = rc_now_us() - t0; return 0; }
    rc_udelay(2);
  }
  *us = rc_now_us() - t0;
  return *cpu == v ? 0 : -1;
}

int rdma_copy(unsigned long long dst, unsigned int dpitch, unsigned long long src, unsigned int spitch,
              unsigned int row_bytes, unsigned int rows)
{
  unsigned int y;
  if (!live || !rows || !row_bytes || (row_bytes & 3) || (dst & 3) || (src & 3)) return -1;
  pthread_mutex_lock(&dlk);
  if (dpitch == row_bytes && spitch == row_bytes) {     /* (one piece: packets of 0xFFFFF dwords at most) */
    unsigned long long n = (unsigned long long)row_bytes * rows / 4, off = 0;
    while (n) {
      unsigned int c = n > 0xFFFFF ? 0xFFFFF : (unsigned int)n;
      if (wait_room(16) < 0) { pthread_mutex_unlock(&dlk); return -1; }
      put(DMA_PACKET(DMA_PACKET_COPY, 0, c));
      put((unsigned int)(dst + off) & 0xFFFFFFFCu);
      put((unsigned int)(src + off) & 0xFFFFFFFCu);
      put((unsigned int)((dst + off) >> 32) & 0xFF);
      put((unsigned int)((src + off) >> 32) & 0xFF);
      off += (unsigned long long)c * 4; n -= c;
    }
  } else
    for (y = 0; y < rows; y++) {                         /* (a packet a row: Palm copies linearly only) */
      unsigned long long d = dst + (unsigned long long)y * dpitch, s = src + (unsigned long long)y * spitch;
      if ((y & 63) == 0 && wait_room(64 * 5 + 16) < 0) { pthread_mutex_unlock(&dlk); return -1; }
      put(DMA_PACKET(DMA_PACKET_COPY, 0, row_bytes / 4));
      put((unsigned int)d & 0xFFFFFFFCu);
      put((unsigned int)s & 0xFFFFFFFCu);
      put((unsigned int)(d >> 32) & 0xFF);
      put((unsigned int)(s >> 32) & 0xFF);
    }
  pthread_mutex_unlock(&dlk);
  return 0;
}

/* the fence after what is in the ring (its value written once all before
   it is done; the host path flushed after: evergreen_dma_fence_ring_emit) */
unsigned int rdma_fence(void)
{
  unsigned int s;
  if (!live) return 0;
  pthread_mutex_lock(&dlk);
  if (wait_room(16) < 0) { pthread_mutex_unlock(&dlk); return seq; }
  s = ++seq;
  put(DMA_PACKET(DMA_PACKET_FENCE, 0, 0));
  put((unsigned int)fence_gpu & 0xFFFFFFFCu);
  put((unsigned int)(fence_gpu >> 32) & 0xFF);
  put(s);
  put(DMA_PACKET(DMA_PACKET_SRBM_WRITE, 0, 0));
  put(0xFu << 16 | HDP_MEM_COHERENCY_FLUSH_CNTL >> 2);
  put(1);
  kick();
  pthread_mutex_unlock(&dlk);
  return s;
}

int rdma_done(unsigned int s)
{
  __sync_synchronize();
  return !live || (int)(*fence - s) >= 0;
}

int rdma_wait(unsigned int s, unsigned int us)
{
  if (!live) return 0;
  if (rc_wait_mem(fence, s, us) == 0) return 0;
  regs("a fence not reached");
  return -1;
}

/* a copy of bytes from src to dst, a pattern compared: 0, or -1; the
   microseconds in *us */
static int copy_test(const char * what, struct rc_mem * dst, struct rc_mem * src, unsigned int bytes, long long * us)
{
  unsigned int i, bad = 0, first = 0;
  unsigned int s;
  long long t0;
  volatile unsigned int * d = dst->cpu, * p = src->cpu;
  for (i = 0; i < bytes / 4; i++) { p[i] = 0x5A000000u ^ (i * 2654435761u); d[i] = 0; }
  __sync_synchronize();
  (void)p[0]; (void)d[0];
  rc_hdp_flush();
  t0 = rc_now_us();
  if (rdma_copy(dst->gpu, bytes, src->gpu, bytes, bytes, 1) < 0) return -1;
  s = rdma_fence();
  if (rdma_wait(s, 100000) < 0) { rc_say("dma: copy %s: its fence not reached in 100 ms (%08x, asked %08x)\n", what, *fence, s); return -1; }
  *us = rc_now_us() - t0;
  rc_hdp_flush();
  for (i = 0; i < bytes / 4; i++)
    if (d[i] != (0x5A000000u ^ (i * 2654435761u))) { if (!bad++) first = i; }
  if (bad) {
    rc_say("dma: copy %s: %u of %u words wrong, the first at %u (%08x, not %08x)\n", what, bad, bytes / 4, first,
           d[first], 0x5A000000u ^ (first * 2654435761u));
    return -1;
  }
  return 0;
}

void rdma_status(char * out, int n) { snprintf(out, (size_t)n, "%s", result[0] ? result : "the DMA engine: off"); }

int rdma_up(void)
{
  long long us;
  int rung = 0;
  char word[16];
  if (live) return 0;
  result[0] = 0;
#define FAIL(...) do { rc_say("dma: " __VA_ARGS__); regs("failed"); rc_state("dma failed"); \
                       rdma_down(); snprintf(result, sizeof result, "the DMA engine: not up (rung %d)", rung); return -1; } while (0)
  if (!rc_gart_live()) FAIL("no GART\n");
  if (!ring_v.cpu && rc_vram_alloc(RING_DW * 4, 4096, "the DMA ring (video memory)", &ring_v) < 0) FAIL("no video memory\n");
  if (!test_v.cpu && rc_vram_alloc(1 << 22, 4096, "the DMA tests (video memory)", &test_v) < 0) FAIL("no video memory\n");
  if (!fence_s.cpu && rc_sys_alloc(4096, "the DMA fence", &fence_s) < 0) FAIL("no system memory\n");
  if (!ring_s.cpu && rc_sys_alloc(RING_DW * 4, "the DMA ring (system memory)", &ring_s) < 0) FAIL("no system memory\n");
  if (!test_s.cpu && rc_sys_alloc(1 << 22, "the DMA tests (system memory)", &test_s) < 0) FAIL("no system memory\n");
  fence = fence_s.cpu; fence_gpu = fence_s.gpu; *fence = 0; seq = 0;
  regs("as found");
  if (rc_rreg(DMA_RB_CNTL) & DMA_RB_ENABLE) rc_say("dma: the engine was on (DMA_RB_CNTL %08x): stopped first\n", rc_rreg(DMA_RB_CNTL));
  rc_wreg(DMA_RB_CNTL, rc_rreg(DMA_RB_CNTL) & ~DMA_RB_ENABLE);
  /* rung 1: a soft reset of the engine (Linux 3.9's r600_dma_resume:
     RV770's and later's bit 20, 50 us) */
  rung = 1;
  if (!mynos_switch("gpudmanoreset", NULL, 0)) {
    rc_lock();
    rc_wreg(SRBM_SOFT_RESET, rc_rreg(SRBM_SOFT_RESET) | SOFT_RESET_DMA);
    (void)rc_rreg(SRBM_SOFT_RESET);
    rc_udelay(50);
    rc_wreg(SRBM_SOFT_RESET, rc_rreg(SRBM_SOFT_RESET) & ~SOFT_RESET_DMA);
    (void)rc_rreg(SRBM_SOFT_RESET);
    rc_udelay(50);
    rc_unlock();
    regs("reset");
  }
  if (!mynos_switch("gpudmanogolden", NULL, 0)) rc_wreg(DMA_CNTL, 0x08421000u);   /* (Linux's golden value for Palm) */
  /* (the host path's flushes invalidate its read cache too: what an
     engine wrote into video memory read right through the aperture;
     evergreen_gpu_init's HDP_FLUSH_INVALIDATE_CACHE) */
  rc_wreg(HDP_MISC_CNTL, rc_rreg(HDP_MISC_CNTL) | 1u);
  nopad = mynos_switch("gpunopad", NULL, 0) != NULL;
  if (nopad) rc_say("dma: /etc/drivers/gpunopad: the ring's writes not padded to 16 dwords (round 15's way)\n");
  /* rung 2: its ring in video memory, a word into video memory: the
     engine and the memory controller alone */
  rung = 2;
  ring_start(ring_v.cpu, ring_v.gpu, 1);
  if (write_test(test_v.gpu, test_v.cpu, 0xCAFE0001u, &us) < 0) {
    regs("rung 2: no word in video memory");
    if (mynos_switch("gpudmanoreset", NULL, 0)) FAIL("its first write (into video memory) not done in 100 ms\n");
    FAIL("its first write (into video memory, the ring there too) not done in 100 ms\n");
  }
  rc_say("dma: rung 2: ring and word in video memory: done in %lld us\n", us);
  /* rung 3: the word through the GART into system memory */
  rung = 3;
  if (write_test(test_s.gpu, test_s.cpu, 0xCAFE0002u, &us) < 0) {
    regs("rung 3: no word in system memory");
    FAIL("its write through the GART (system memory at %llx) not done in 100 ms: the GART's path\n", test_s.gpu);
  }
  rc_say("dma: rung 3: a word through the GART into system memory: done in %lld us\n", us);
  /* rung 4: the ring itself in system memory (Linux's place) */
  rung = 4;
  ring_start(ring_s.cpu, ring_s.gpu, 0);
  if (write_test(test_s.gpu, test_s.cpu, 0xCAFE0003u, &us) < 0) {
    regs("rung 4: the ring in system memory not read");
    rc_say("dma: rung 4: the ring in system memory not fetched: back to video memory\n");
    ring_start(ring_v.cpu, ring_v.gpu, 1);
    if (write_test(test_v.gpu, test_v.cpu, 0xCAFE0004u, &us) < 0) FAIL("the ring in video memory again: no write\n");
  } else rc_say("dma: rung 4: the ring in system memory: a word in %lld us\n", us);
  live = 1;
  /* rung 5: copies, compared */
  rung = 5;
  {
    struct rc_mem a = test_v, b = test_s, c = test_v;
    long long t1, t2, t3;
    c.gpu += 1 << 21; c.cpu = (volatile char *)c.cpu + (1 << 21);
    if (copy_test("video memory to video memory", &c, &a, 4096, &t1) < 0) FAIL("the copy in video memory failed\n");
    if (copy_test("system memory to video memory", &a, &b, 4096, &t2) < 0) FAIL("the copy from the GART failed\n");
    if (copy_test("video memory to system memory", &b, &c, 4096, &t3) < 0) FAIL("the copy into the GART failed\n");
    rc_say("dma: rung 5: 4 KB copied and compared: video to video %lld us, system to video %lld us, video to system %lld us\n",
           t1, t2, t3);
  }
  /* the speed: 2 MB from system memory into video memory (a screen's
     copy) and within video memory, against the processor's */
  {
    long long t0, tg, tv, tc;
    unsigned int s;
    volatile unsigned int * d = test_v.cpu;
    const unsigned int * p = (const unsigned int *)test_s.cpu;
    unsigned int i;
    t0 = rc_now_us();
    rdma_copy(test_v.gpu, 1 << 21, test_s.gpu, 1 << 21, 1 << 21, 1);
    s = rdma_fence();
    if (rdma_wait(s, 200000) < 0) FAIL("2 MB not copied in 200 ms\n");
    tg = rc_now_us() - t0;
    t0 = rc_now_us();
    rdma_copy(test_v.gpu + (1 << 21), 1 << 21, test_v.gpu, 1 << 21, 1 << 21, 1);
    s = rdma_fence();
    if (rdma_wait(s, 200000) < 0) FAIL("2 MB not copied in 200 ms\n");
    tv = rc_now_us() - t0;
    t0 = rc_now_us();
    for (i = 0; i < (1u << 21) / 4; i++) d[i] = p[i];
    __sync_synchronize();
    tc = rc_now_us() - t0;
    rc_say("dma: speed: 2 MB system to video memory in %lld us (%lld MB/s), video to video %lld us (%lld MB/s); the "
           "processor's copy through the aperture %lld us (%lld MB/s)\n", tg, tg ? 2000000 / tg : 0, tv,
           tv ? 2000000 / tv : 0, tc, tc ? 2000000 / tc : 0);
  }
  snprintf(result, sizeof result, "the DMA engine: up (its ring in %s memory)", ring_in_vram ? "video" : "system");
  rc_say("dma: up: %s\n", result);
  (void)word;
  return 0;
#undef FAIL
}

void rdma_down(void)
{
  if (live && fence) rdma_wait(seq, 100000);
  live = 0;
  result[0] = 0;                                   /* (its status "off" until up again: round 29c's "up" after again) */
  if (rc_rreg(DMA_RB_CNTL) & DMA_RB_ENABLE) {
    rc_wreg(DMA_RB_CNTL, rc_rreg(DMA_RB_CNTL) & ~DMA_RB_ENABLE);
    if (rc_wait_reg(SRBM_STATUS2, DMA_BUSY, 0, 100000) < 0) regs("still busy after its stop");
  }
  ring = NULL;
  fence = NULL;
  /* (its memory back: the GART is made again at the next up) */
  if (ring_v.cpu) rc_vram_free(&ring_v);
  if (test_v.cpu) rc_vram_free(&test_v);
  if (ring_s.cpu) rc_sys_free(&ring_s);
  if (test_s.cpu) rc_sys_free(&test_s);
  if (fence_s.cpu) rc_sys_free(&fence_s);
}
