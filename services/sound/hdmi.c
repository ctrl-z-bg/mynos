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
 * hdmi.c: soundd's output on a Raspberry Pi 4 or 400 (btq.12): the
 * sound goes out over HDMI, which the firmware has set up for the
 * picture. Written from the registers' descriptions in Linux's vc4
 * driver (vc4_regs.h, vc4_hdmi_regs.h) and Circle's HDMI sound device.
 *
 * The HDMI transmitter takes its samples from a FIFO, the MAI ("HD"
 * block, at 0xFEF20000), one 32-bit word per sample: an IEC 958
 * subframe (the sample's 24 bits at 4-27, the channel status bit at 30,
 * the parity at 31, a block's first frame marked in 0-3). A DMA channel
 * (7, a "lite" one the firmware leaves to the ARM: its device tree's
 * mask 0x7f5) fills the FIFO, paced by the MAI's DREQ (10, HDMI1's 17),
 * from two buffers in turn: two control blocks that point at each
 * other, so it never stops. soundd fills the buffer the DMA has just
 * left: it watches which control block is current (CONBLK_AD), every 10
 * ms; no interrupt.
 *
 * The sink is told: the sample rate (MAI_FMT), PCM, 2 channels (an
 * audio infoframe in the packet RAM), and how to rebuild the audio
 * clock from the TMDS clock (the "audio clock regeneration" packet: N
 * and CTS, N/CTS = 128 fs / the pixel clock). The pixel clock is not
 * known here (the firmware chose the mode): it is the frame's size (the
 * HDMI block's timing registers) times its rate, measured with the HD
 * block's frame counter and the ARM's counter, and rounded to a usual
 * rate (60, 59.94...) when close. The MAI's own clock is 108 MHz
 * divided to fs (MAI_SMP).
 *
 * The mixer's 44100 Hz goes out as it is (HDMI's sinks need 32, 44.1 or
 * 48 kHz).
 *
 * A Pi 5's or 500's (BCM2712, mynos-lm9z.6), as Linux's vc4_hdmi.c and
 * bcm2835-dma.c drive it there: the same MAI in the HD block (at
 * 0x10_7C72_0000), the HDMI blocks at 0x10_7C70_1400 and 0x10_7C70_6400
 * with their audio registers 8 bytes further than a Pi 4's (vc6's
 * tables), their packet RAM 0x2400 after them; the DMA a 40-bit channel
 * (7 of dma40, at 0x10_0001_0700: its control blocks of their own
 * layout, addressed in 32-byte units), the same DREQs. Its MAI's DREQ
 * thresholds are left as they are (the D0's fields are laid out
 * otherwise, not known here).
 *
 * Only a Pi 4's and 5's: elsewhere mapPhysical refuses their addresses,
 * and hdmi_open says 0 (soundd then tries its Sound Blaster). Only with
 * a screen, whose EDID the firmware has read.
 */

#include <pthread.h>
#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include "hdmi.h"

#ifdef __aarch64__

#define PERI_BUS   0x7E000000UL           /* the peripherals, as DMA sees them */
#define HDMI_PHYS  0xFEF00000UL           /* HDMI0 at +0x700, HDMI1 at +0x5700 */
#define HDMI_PAGES 7
#define HD_PHYS    0xFEF20000UL
#define DMA_PHYS   0xFE007000UL
#define DMA_CHAN   7
#define AUDIO_CLOCK 108000000UL           /* the MAI's ("audio", the DVP's) */
/* a Pi 5's */
#define HDMI5_PHYS  0x107C700000UL        /* HDMI0 at +0x1400, HDMI1 at +0x6400 */
#define HDMI5_PAGES 10
#define HD5_PHYS    0x107C720000UL
#define DMA5_PAGE   0x1000010000UL        /* dma40's channel 7 at +0x700 */
#define DMA5_CHAN   0x700
#define OUT_RATE   44100
#define OUT_N      6272                   /* HDMI's N for 44.1 kHz */

/* the HDMI block's registers (from its base; a Pi 5's 8 further: v) */
static unsigned int v;
#define MAI_CHANNEL_MAP     (0x09C + v)
#define MAI_CONFIG          (0x0A0 + v)
#define AUDIO_PACKET_CONFIG (0x0B8 + v)
#define RAM_PACKET_CONFIG   (0x0BC + v)
#define RAM_PACKET_STATUS   (0x0C4 + v)
#define CRP_CFG             (0x0C8 + v)
#define CTS_0               (0x0CC + v)
#define CTS_1               (0x0D0 + v)
#define SCHEDULER_CONTROL   (0x0E0 + v)   /* bit 0 HDMI mode (not DVI), 1 HDMI active */
#define HORZA               (0x0E4 + v)
#define HORZB               (0x0E8 + v)
#define VERTA0              (0x0EC + v)
#define VERTB0              (0x0F0 + v)
/* from the HDMI block: its PHY's power-down control, its packet RAM */
#define PHY_OFF             0x800
#define PHY_POWERDOWN       0x004
#define PHY_RNG_PWRDN       (1u << 4)
static unsigned int ram_off = 0x1400;     /* a Pi 5's 0x2400 */
#define RAM_AUDIO           0x090         /* packet 4 (0x84, the audio infoframe), 0x24 each */
#define PACKET_AUDIO        (1u << 4)
#define RAM_PACKET_ENABLE   (1u << 16)    /* HDMI, not DVI: the sink takes packets */

/* the HD block's, per HDMI (HDMI1's 0x20 further, its frame counter 4) */
#define MAI_CTL     0x10
#define MAI_THR     0x14
#define MAI_FMT     0x18
#define MAI_DATA    0x1C
#define MAI_SMP     0x20
#define FRAME_COUNT 0x60

#define CTL_RESET   (1u << 0)
#define CTL_ERRORF  (1u << 1)
#define CTL_ERRORE  (1u << 2)
#define CTL_ENABLE  (1u << 3)
#define CTL_FLUSH   (1u << 9)
#define CTL_WHOLSMP (1u << 12)
#define CTL_CHALIGN (1u << 13)
#define CTL_DLATE   (1u << 15)

/* a DMA channel's registers; the controller's enable bits */
#define DMA_CS      0x00
#define DMA_CONBLK  0x04
#define DMA_DEBUG   0x20
#define DMA_ENABLE  0xFF0
#define CS_ACTIVE   (1u << 0)
#define CS_END      (1u << 1)
#define CS_ERROR    (1u << 8)
#define CS_WAIT_WR  (1u << 28)
#define CS_RESET    (1u << 31)
#define TI_WAIT_RESP (1u << 3)
#define TI_DEST_DREQ (1u << 6)
#define TI_SRC_INC   (1u << 8)
#define TI_PERMAP(n) ((unsigned)(n) << 16)
/* a Pi 5's 40-bit channel (bcm2835-dma.c's BCM2711_DMA40_*) */
#define D40_CS      0x00
#define D40_CB      0x04                  /* a control block's address / 32 */
#define D40_ACTIVE  (1u << 0)
#define D40_END     (1u << 1)
#define D40_INT     (1u << 2)
#define D40_ERR     (1u << 10)
#define D40_PROT    (3u << 8)
#define D40_QOS(x)  ((unsigned)(x) << 16)
#define D40_PANIC(x) ((unsigned)(x) << 20)
#define D40_WAIT_RESP (1u << 2)
#define D40_PERMAP(n) ((unsigned)(n) << 9)
#define D40_D_DREQ  (1u << 15)
#define D40_INC     (1u << 12)
struct cb40 { unsigned int ti, src, srci, dst, dsti, len, next, rsvd; };
static int pi5;

#define SUBFRAMES (HDMI_FRAMES * 2)       /* a buffer: 44.1 kHz frames, 2 channels */

static volatile unsigned int * hdmi, * hd, * dma;
static unsigned int hd_off, frame_off;    /* this HDMI's MAI registers, frame counter */
struct cb { unsigned int ti, src, dst, len, stride, next, pad[2]; };
static struct cb * cbs;                   /* two control blocks, then the buffers */
static unsigned int * bufs[2];
static unsigned int cb_bus[2];
static unsigned int status_bit[192];      /* the channel status, a block's 192 frames */

#define R(base, off) (*(volatile unsigned int *)((volatile char *)(base) + (off)))

static void cache_clean(const void * p, unsigned long len)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" ::: "memory");
}

static unsigned long counter(void)
{
  unsigned long v;
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(v));
  return v;
}

static unsigned long counter_hz(void)
{
  unsigned long v;
  __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(v));
  return v;
}

/* wait for the frame counter to move (at most 100 ms): the ARM's
   counter then, or 0 */
static unsigned long frame_edge(unsigned int * count)
{
  unsigned int c = R(hd, frame_off);
  unsigned long t0 = counter(), hz = counter_hz(), t;
  while ((t = counter()) - t0 < hz / 10)
    if (R(hd, frame_off) != c) { *count = R(hd, frame_off); return t; }
  return 0;
}

/* frames a second, in thousandths: measured over 1 s, rounded to a
   usual rate within 0.05 %; 60000 if the counter does not move */
static unsigned long frame_rate(void)
{
  static const unsigned long usual[] = { 23976, 24000, 25000, 29970, 30000, 50000,
                                         59940, 60000, 75000, 100000, 119880, 120000 };
  unsigned int c0, c1;
  unsigned long t0, t1, r, i;
  if (!(t0 = frame_edge(&c0))) return 60000;
  mynos_sleep(1000000);
  if (!(t1 = frame_edge(&c1)) || c1 == c0) return 60000;
  r = (unsigned long)(c1 - c0) * counter_hz() * 1000 / (t1 - t0);
  for (i = 0; i < sizeof usual / sizeof usual[0]; i++)
    if (r * 2000 > usual[i] * 1999 && r * 2000 < usual[i] * 2001) return usual[i];
  return r;
}

/* N/M closest to clock/rate, N to 24 bits, M to 256 */
static unsigned int mai_smp(unsigned long clock, unsigned long rate)
{
  unsigned long m, best_m = 1, best_n = 0, best_err = ~0UL;
  for (m = 1; m <= 256; m++) {
    unsigned long n = (clock * m + rate / 2) / rate, err;
    if (n == 0 || n > 0xFFFFFF) continue;
    err = clock * m > n * rate ? clock * m - n * rate : n * rate - clock * m;
    err = err * 256 / m;                       /* per M: comparable */
    if (err < best_err) { best_err = err; best_n = n; best_m = m; }
    if (err == 0) break;
  }
  return (unsigned int)(best_n << 8 | (best_m - 1));
}

static int wait_bit(unsigned int off, unsigned int bit, int set)
{
  int i;
  for (i = 0; i < 100; i++) {
    if (!(R(hdmi, off) & bit) == !set) return 0;
    mynos_sleep(1000);
  }
  return -1;
}

/* the audio infoframe: PCM, 2 channels, the rest from the stream */
static int audio_infoframe(void)
{
  unsigned char b[14] = { 0 };
  volatile char * ram = (volatile char *)hdmi + ram_off + RAM_AUDIO;
  int i, sum = 0x84 + 0x01 + 10;
  R(hdmi, RAM_PACKET_CONFIG) &= ~PACKET_AUDIO;
  if (wait_bit(RAM_PACKET_STATUS, PACKET_AUDIO, 0) < 0) return -1;
  b[1] = 1;                                    /* PB1: channels less one */
  for (i = 1; i < 11; i++) sum += b[i];
  b[0] = (unsigned char)(0x100 - (sum & 0xFF)); /* PB0: the checksum */
  R(ram, 0) = 0x84 | 0x01 << 8 | 10 << 16;     /* type, version, length */
  for (i = 0; i < 14; i += 7) {                /* 7 bytes in two words */
    R(ram, 4 + i / 7 * 8) = b[i] | b[i + 1] << 8 | b[i + 2] << 16;
    R(ram, 8 + i / 7 * 8) = b[i + 3] | b[i + 4] << 8 | b[i + 5] << 16 | (unsigned)b[i + 6] << 24;
  }
  for (i = 20; i < 36; i += 4) R(ram, i) = 0;
  R(hdmi, RAM_PACKET_CONFIG) |= PACKET_AUDIO;
  return wait_bit(RAM_PACKET_STATUS, PACKET_AUDIO, 1);
}

static unsigned int subframe(int sample, int frame)
{
  unsigned int v = (((unsigned int)sample << 8) & 0xFFFFFF) << 4;
  if (status_bit[frame]) v |= 1u << 30;
  if (__builtin_parity(v)) v |= 1u << 31;
  if (frame == 0) v |= 0xF;                    /* the block's start (B) */
  return v;
}

void hdmi_put(int h, const short * pcm)
{
  unsigned int * out = bufs[h];
  int i, f = 0;
  for (i = 0; i < HDMI_FRAMES; i++) {
    out[0] = subframe(pcm[2 * i], f);
    out[1] = subframe(pcm[2 * i + 1], f);
    f = (f + 1) % 192;
    out += 2;
  }
  cache_clean(bufs[h], SUBFRAMES * 4);
}

int hdmi_current(void)
{
  unsigned int a = pi5 ? R(dma, DMA5_CHAN + D40_CB) : R(dma, DMA_CHAN * 0x100 + DMA_CONBLK);
  return a == cb_bus[0] ? 0 : a == cb_bus[1] ? 1 : -1;
}

/* the firmware has the screen's EDID: a screen on HDMI. (QEMU's
   raspi4b answers the tag, but not with an EDID; an access to its
   HDMI's registers never ends) */
static int screen_edid(void)
{
  unsigned int b[40];
  memset(b, 0, sizeof b);
  b[0] = sizeof b;
  b[2] = 0x00030020;                           /* GET_EDID_BLOCK */
  b[3] = 136;                                  /* block, status, 128 bytes */
  b[4] = 4;
  b[5] = 0;                                    /* block 0 */
  b[39] = 0;                                   /* the end tag */
  /* an EDID's header: 00 FF FF FF FF FF FF 00 */
  return mynos_piFirmware(b, sizeof b) == 0 && (b[4] & 0x80000000u) && b[6] == 0 &&
         b[7] == 0xFFFFFF00u && b[8] == 0x00FFFFFFu;
}

/* the frame's size (htotal << 16 | vtotal), from the core's timings */
static unsigned int geometry(void)
{
  unsigned int a = R(hdmi, HORZA), b = R(hdmi, HORZB), va = R(hdmi, VERTA0), vb = R(hdmi, VERTB0);
  unsigned int ht = (a & 0x3FFF) + (a >> 16 & 0x1FFF) + (b & 0x7FF) + (b >> 16 & 0x7FF);
  unsigned int vt = (va & 0x1FFF) + (va >> 16 & 0x7F) + (va >> 24 & 0x1F) + (vb & 0x1FF);
  /* (a Pi 5's front porch: in the word after VERTB0, VERTA0's field 0,
     as its firmware and displayd write them: 1080p's 4 lines, 720p's 5;
     without it the CTS was 0.4 to 0.7 % low) */
  if (pi5 && !(va >> 16 & 0x7F)) vt += R(hdmi, VERTB0 + 4) & 0x7F;
  return ht << 16 | vt;
}

/* a Pi 5's mode changes (displayd's own HDMI choosing another one, or
   its 720p test): the core's packets are reset and the audio clock's CTS
   is the old mode's. Every second: other timings, or the audio packet
   gone, and once HDMI is active again, the CTS for the new pixel clock
   and the audio infoframe again (mynos-lm9z.11.6) */
static void * mode_watch(void * arg)
{
  unsigned int last = (unsigned int)(unsigned long)arg, g;
  for (;;) {
    mynos_sleep(1000000);
    g = geometry();
    if (g == last && (R(hdmi, RAM_PACKET_CONFIG) & PACKET_AUDIO)) continue;
    {
      unsigned long rate, pix, cts;
      int ms;
      for (ms = 0; ms < 5000 && !(R(hdmi, SCHEDULER_CONTROL) & 2u); ms += 10) mynos_sleep(10000);
      g = geometry();
      if ((g >> 16) < 100 || (g & 0xFFFF) < 100) continue;
      rate = frame_rate();
      pix = (unsigned long)(g >> 16) * (g & 0xFFFF) * rate / 1000;
      cts = pix * OUT_N / (128UL * OUT_RATE);
      R(hdmi, CRP_CFG) = 1u << 24 | OUT_N;
      R(hdmi, CTS_0) = (unsigned int)cts;
      R(hdmi, CTS_1) = (unsigned int)cts;
      if (audio_infoframe() < 0) mynos_log("soundd: HDMI's audio infoframe not taken again\n");
      mynos_log("soundd: HDMI: another mode, %ux%u at %lu.%03lu Hz: CTS %lu\n",
                g >> 16, g & 0xFFFF, rate / 1000, rate % 1000, cts);
      last = g;
    }
  }
  return NULL;
}

int hdmi_open(char * what, int len)
{
  static const unsigned char cs[5] = { 0x04, 0, 0, 0x00, 0x0B | 15 << 4 }; /* consumer, PCM,
                       copying allowed; 44.1 kHz; 24-bit samples, originally 44.1 kHz */
  unsigned long phys, pix, rate, htotal, vtotal, cts;
  unsigned int a, va, vb, base = 0, dreq = 10;
  volatile unsigned int * hdmis;
  int i, n;

  pi5 = (mynos_piDevices() & MYNOS_PI_RP1) != 0;
  if (pi5) { v = 8; ram_off = 0x2400; }
  if (!(hdmis = mynos_mapPhysical(pi5 ? HDMI5_PHYS : HDMI_PHYS, pi5 ? HDMI5_PAGES : HDMI_PAGES)))
    return 0;
  if (!(hd = mynos_mapPhysical(pi5 ? HD5_PHYS : HD_PHYS, 1)) ||
      !(dma = mynos_mapPhysical(pi5 ? DMA5_PAGE : DMA_PHYS, 1)))
    return 0;
  /* (a Pi 5's firmware answers no EDID: a screen is the port it shows
     the picture on, below) */
  if (!pi5 && !screen_edid()) {
    mynos_log("soundd: HDMI: the firmware has no screen's EDID\n");
    return -1;
  }
  if (pi5) {
    /* a port with its video on (HD's VID_CTL): the firmware's, or one
       displayd starts at boot (no screen from the firmware): awaited */
    int ms;
    for (ms = 0; ms < 5000 && !((R(hd, 0x44) | R(hd, 0x48)) & (1u << 31)); ms += 10) mynos_sleep(10000);
  }
  /* the HDMI the firmware drives as HDMI (not DVI): 0, else 1 */
  for (n = 0; n < 2; n++) {
    base = pi5 ? (n ? 0x6400 : 0x1400) : n ? 0x5700 : 0x700;
    hdmi = (volatile unsigned int *)((volatile char *)hdmis + base);
    if (R(hdmi, RAM_PACKET_CONFIG) & RAM_PACKET_ENABLE) break;
  }
  if (n == 2 && pi5) {
    /* a Pi 5's firmware leaves its port in DVI mode: the port with the
       picture (its HD block's VID_CTL enabled, bit 31) made HDMI as
       Linux's vc4_hdmi_encoder_post_crtc_enable does: the scheduler's
       HDMI mode, HDMI active awaited (a second), the packet RAM on */
    int ms;
    for (n = 0; n < 2; n++)
      if (R(hd, n ? 0x48 : 0x44) & (1u << 31)) break;
    if (n < 2) {
      hdmi = (volatile unsigned int *)((volatile char *)hdmis + (n ? 0x6400 : 0x1400));
      R(hdmi, SCHEDULER_CONTROL) |= 1u;
      for (ms = 0; ms < 1000 && !(R(hdmi, SCHEDULER_CONTROL) & 2u); ms++) mynos_sleep(1000);
      if (!(R(hdmi, SCHEDULER_CONTROL) & 2u)) {
        mynos_log("soundd: HDMI%d: not HDMI active after a second (scheduler %08x)\n", n,
                  R(hdmi, SCHEDULER_CONTROL));
        return -1;
      }
      R(hdmi, RAM_PACKET_CONFIG) = RAM_PACKET_ENABLE;
      mynos_log("soundd: HDMI%d: switched from DVI to HDMI, for its sound\n", n);
    }
  }
  if (n < 2 && pi5 && !(R(hdmi, SCHEDULER_CONTROL) & 2u)) {
    /* a port displayd is starting itself (no screen from the firmware at
       boot, mynos-lm9z.11): its timings and packets are final once it is
       HDMI active; read before, they were the firmware's 640x480 and the
       audio clock's CTS wrong */
    int ms;
    for (ms = 0; ms < 5000 && !(R(hdmi, SCHEDULER_CONTROL) & 2u); ms += 10) mynos_sleep(10000);
    if (!(R(hdmi, SCHEDULER_CONTROL) & 2u)) {
      mynos_log("soundd: HDMI%d: not HDMI active after 5 s (scheduler %08x)\n", n, R(hdmi, SCHEDULER_CONTROL));
      return -1;
    }
  }
  if (n == 2) {
    /* (DVI: the screen said it takes no sound, or config.txt; its
       hdmi_drive=2 makes it HDMI) */
    mynos_log("soundd: HDMI: a screen, both ports DVI (their packet configs %08x %08x): "
              "hdmi_drive=2 in config.txt for HDMI's sound\n",
              R((volatile char *)hdmis + (pi5 ? 0x1400 : 0x700), RAM_PACKET_CONFIG),
              R((volatile char *)hdmis + (pi5 ? 0x6400 : 0x5700), RAM_PACKET_CONFIG));
    return -1;
  }
  hd_off = n ? 0x20 : 0;
  frame_off = n ? 0x64 : 0x60;
  if (n) dreq = 17;
  /* a BCM2712 D0's (a Pi 500's) DREQs are its own: HDMI0's 12, HDMI1's
     13 (its device tree's dma40 cells, 41fa000c and 41fa000d, read on a
     Pi 500 under Raspberry Pi OS: Linux's channel 9 there with TI
     00009805, PERMAP 12); 10 and 17 are a C0's. On 10 the DMA waited for
     ever, paused for a request HDMI never made (mynos-lm9z.6) */
  if (pi5 && (mynos_piDevices() & MYNOS_PI_BCM2712D0)) dreq = n ? 13 : 12;

  /* the pixel clock: the frame's size times its rate */
  va = R(hdmi, VERTA0); vb = R(hdmi, VERTB0);
  htotal = geometry() >> 16;
  vtotal = geometry() & 0xFFFF;
  if (htotal < 100 || vtotal < 100) return -1;
  rate = frame_rate();
  pix = htotal * vtotal * rate / 1000;
  cts = pix * OUT_N / (128UL * OUT_RATE);

  /* the buffers: two control blocks, then two buffers, in RAM the DMA
     reaches through its uncached alias (below 1 GB, at 0xC0000000) */
  cbs = mynos_dmaAlloc((2 * 32 + 2 * SUBFRAMES * 4 + 4095) / 4096, &phys);
  if (!cbs || (!pi5 && phys >= 0x3C000000UL)) return -2;
  bufs[0] = (unsigned int *)(cbs + 2);
  bufs[1] = bufs[0] + SUBFRAMES;
  for (i = 0; i < 192; i++) status_bit[i] = i < 40 && (cs[i / 8] >> (i % 8) & 1);

  for (i = 0; pi5 && i < 2; i++) {        /* a Pi 5's: 40-bit addresses, as they are */
    struct cb40 * c = (struct cb40 *)&cbs[i];
    unsigned long src = phys + 64 + (unsigned long)i * SUBFRAMES * 4;
    unsigned long dst = HD5_PHYS + hd_off + MAI_DATA;
    cb_bus[i] = (unsigned int)((phys + (unsigned long)i * 32) >> 5);
    c->ti = D40_PERMAP(dreq) | D40_D_DREQ | D40_WAIT_RESP;
    c->src = (unsigned int)src;
    c->srci = (unsigned int)(src >> 32) | D40_INC;
    c->dst = (unsigned int)dst;
    c->dsti = (unsigned int)(dst >> 32);
    c->len = SUBFRAMES * 4;
    c->next = (unsigned int)((phys + (unsigned long)(1 - i) * 32) >> 5);
    c->rsvd = 0;
  }
  for (i = 0; !pi5 && i < 2; i++) {
    cb_bus[i] = (unsigned int)((phys + i * 32) | 0xC0000000UL);
    cbs[i].ti = TI_PERMAP(dreq) | TI_SRC_INC | TI_DEST_DREQ | TI_WAIT_RESP;
    cbs[i].src = (unsigned int)((phys + 64 + (unsigned long)i * SUBFRAMES * 4) | 0xC0000000UL);
    cbs[i].dst = (unsigned int)(PERI_BUS + (HD_PHYS & 0xFFFFFF) + hd_off + MAI_DATA);
    cbs[i].len = SUBFRAMES * 4;
    cbs[i].stride = 0;
    cbs[i].pad[0] = cbs[i].pad[1] = 0;
  }
  if (!pi5) {
    cbs[0].next = cb_bus[1];
    cbs[1].next = cb_bus[0];
  }
  { static const short silence[HDMI_FRAMES * 2]; hdmi_put(0, silence); hdmi_put(1, silence); }
  cache_clean(cbs, 64);

  /* a Pi 5's DVP (the first page of its HDMI's: clk-bcm2711-dvp's,
     brcm2711-dvp at 0x107c700000): MISC_CONFIG's bit 3 + port gates
     that port's 108 MHz audio clock when set (CLK_GATE_SET_TO_DISABLE);
     its firmware, which plays no sound, may leave it shut, and then the
     MAI neither takes samples nor asks the DMA for them */
  if (pi5) {
    unsigned int misc = R(hdmis, 0x08);
    /* the port's own DVP (0x107c701000, HDMI1's 0x107c706000): its
       CLOCK_STOP (0xbc), which Linux's vc5_hdmi_set_timings writes 0 while
       the picture runs (only bit 1, the pixel clock's, named: a stop bit
       the firmware leaves set is cleared by it all the same); the HD
       block's DVP_CTL logged */
    unsigned int stop_off = (n ? 0x6000 : 0x1000) + 0xbc, stop = R(hdmis, stop_off);
    mynos_log("soundd: HDMI%d: DVP SW_INIT %08x MISC_CONFIG %08x; CLOCK_STOP %08x, DVP_CTL %08x\n",
              n, R(hdmis, 0x04), misc, stop, R(hd, 0));
    if (stop) {
      R(hdmis, stop_off) = 0;
      mynos_log("soundd: HDMI%d: its clock stop bits cleared (%08x), as Linux leaves them\n", n, stop);
    }
    if (misc & (1u << (3 + n))) {
      R(hdmis, 0x08) = misc & ~(1u << (3 + n));
      mynos_log("soundd: HDMI%d: its 108 MHz audio clock was gated: opened\n", n);
    }
  }

  /* the MAI: reset, 44.1 kHz PCM, 2 channels; the packets; the PHY's
     audio part on */
  R(hd, hd_off + MAI_CTL) = CTL_RESET | CTL_FLUSH | CTL_DLATE | CTL_ERRORE | CTL_ERRORF;
  R(hd, hd_off + MAI_SMP) = mai_smp(AUDIO_CLOCK, OUT_RATE);
  R(hd, hd_off + MAI_FMT) = 8 << 8 | 2 << 16;            /* 44.1 kHz (code 8), PCM */
  /* the FIFO's DREQ and panic levels, as Linux's vc4_hdmi_audio_prepare
     writes them: a Pi 4's and a Pi 5's 0x10, 0x10, 0x1c, 0x1c (panic
     high, low, DREQ high, low), a BCM2712 D0's (a Pi 500's) in its own
     layout, fields of 7 bits at 23, 15, 7, 0 (VC4_D0_HD_MAI_THR_*): in
     the C0's, our values were nonsense there and the MAI never asked
     its DMA (mynos-lm9z.6) */
  if (pi5 && (mynos_piDevices() & MYNOS_PI_BCM2712D0))
    R(hd, hd_off + MAI_THR) = 0x10u << 23 | 0x10u << 15 | 0x1cu << 7 | 0x1cu;
  else if (pi5)
    R(hd, hd_off + MAI_THR) = 0x10u << 24 | 0x10u << 16 | 0x1cu << 8 | 0x1cu;
  else
    R(hd, hd_off + MAI_THR) = 8 << 24 | 8 << 16 | 6 << 8 | 8;
  R(hdmi, MAI_CONFIG) = 1u << 27 | 1u << 26 | 0x3;       /* format, bit reversed; 2 channels */
  R(hdmi, MAI_CHANNEL_MAP) = 0x10;                       /* channel 0 to 0, 1 to 1 */
  R(hdmi, AUDIO_PACKET_CONFIG) = 1u << 29 | 1u << 24 | 0xF << 10 | 0x3;
  R(hdmi, CRP_CFG) = 1u << 24 | OUT_N;                   /* external CTS, N */
  R(hdmi, CTS_0) = (unsigned int)cts;
  R(hdmi, CTS_1) = (unsigned int)cts;
  if (audio_infoframe() < 0) mynos_log("soundd: HDMI's audio infoframe not taken\n");
  if (!pi5) R(hdmi, PHY_OFF + PHY_POWERDOWN) &= ~PHY_RNG_PWRDN;   /* (vc6: none) */

  if (pi5) {
    /* the 40-bit channel: stopped, its flags cleared, started at the
       first control block, with the QoS bcm2712-rpi.dtsi's cell gives */
    R(dma, DMA5_CHAN + D40_CS) = 0;
    R(dma, DMA5_CHAN + D40_CS) = D40_END | D40_INT;
    R(dma, DMA5_CHAN + D40_CB) = cb_bus[0];
    R(dma, DMA5_CHAN + D40_CS) = D40_PROT | D40_QOS(10) | D40_PANIC(15) | D40_ACTIVE;
    R(hd, hd_off + MAI_CTL) = 2 << 4 | CTL_WHOLSMP | CTL_CHALIGN | CTL_ENABLE;
    mynos_sleep(100000);
    a = R(dma, DMA5_CHAN + D40_CS);
    {
      /* whether the DMA moves (HDMI's DREQ answered): its control
         block and the MAI's state, now and a second later (mynos-lm9z.6) */
      unsigned int cb1 = R(dma, DMA5_CHAN + D40_CB), ctl1 = R(hd, hd_off + MAI_CTL), cb2;
      mynos_sleep(1000000);
      cb2 = R(dma, DMA5_CHAN + D40_CB);
      mynos_log("soundd: HDMI%d: DMA cs %08x, its block %08x then %08x (ours %08x %08x), "
                "MAI_CTL %08x then %08x; VERTA0 %08x VERTB0 %08x\n", n, a, cb1, cb2,
                cb_bus[0], cb_bus[1], ctl1, R(hd, hd_off + MAI_CTL), va, vb);
      if (cb2 == cb1) {
        /* the DMA never asked (its channel paused for a DREQ that does
           not come: the Pi 500's, a 40-bit channel; Linux feeds HDMI
           from dma32): no sound, rather than players waiting for ever
           on a card that never plays */
        R(dma, DMA5_CHAN + D40_CS) = 0;
        R(hd, hd_off + MAI_CTL) = CTL_RESET | CTL_FLUSH;
        mynos_log("soundd: HDMI%d: its DMA did not move in a second: no sound\n", n);
        return -1;
      }
    }
    snprintf(what, len, "HDMI%d, %lux%lu at %lu.%03lu Hz (pixel clock %lu Hz, N %d, CTS %lu)%s",
             n, htotal, vtotal, rate / 1000, rate % 1000, pix, OUT_N, cts,
             (a & D40_ERR) ? ", DMA error" : !(a & D40_ACTIVE) ? ", DMA stopped" : "");
    {
      pthread_t t;
      pthread_create(&t, NULL, mode_watch, (void *)(unsigned long)(htotal << 16 | vtotal));
    }
    return 1;
  }

  /* the DMA channel: on, reset, started at the first control block */
  R(dma, DMA_ENABLE) |= 1u << DMA_CHAN;
  R(dma, DMA_CHAN * 0x100 + DMA_CS) = CS_RESET;
  for (i = 0; i < 1000 && (R(dma, DMA_CHAN * 0x100 + DMA_CS) & CS_RESET); i++) ;
  R(dma, DMA_CHAN * 0x100 + DMA_CS) = CS_END;
  R(dma, DMA_CHAN * 0x100 + DMA_CONBLK) = cb_bus[0];
  R(dma, DMA_CHAN * 0x100 + DMA_CS) = CS_WAIT_WR | 15u << 20 | 1u << 16 | CS_ACTIVE;
  R(hd, hd_off + MAI_CTL) = 2 << 4 | CTL_WHOLSMP | CTL_CHALIGN | CTL_ENABLE;

  mynos_sleep(100000);
  a = R(dma, DMA_CHAN * 0x100 + DMA_CS);
  snprintf(what, len, "HDMI%d, %lux%lu at %lu.%03lu Hz (pixel clock %lu Hz, N %d, CTS %lu)%s",
           n, htotal, vtotal, rate / 1000, rate % 1000, pix, OUT_N, cts,
           (a & CS_ERROR) ? ", DMA error" : !(a & CS_ACTIVE) ? ", DMA stopped" : "");
  return 1;
}

#else

void hdmi_put(int h, const short * pcm) { (void)h; (void)pcm; }
int hdmi_current(void) { return -1; }
int hdmi_open(char * what, int len) { (void)what; (void)len; return 0; }

#endif
