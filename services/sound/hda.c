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
 * Intel High Definition Audio (the specification's revision 1.0a), the
 * sound of a PC: the controller (PCI class 04.03) and its analog codec,
 * mynos-gx3x.13. Written for the BMAX Y11 (Gemini Lake, a Realtek ALC282:
 * its widgets in /var/hwinfo's hda.txt, hwinfo.c) and checked under
 * QEMU's ich9-intel-hda; nothing in it is that codec's own.
 *
 * The controller: reset, its codecs found (STATESTS); the first with an
 * audio function group and an analog output pin taken (not an HDMI
 * one's). Its verbs through the Immediate Command interface (ICOI, ICII,
 * ICIS): a few dozen at the start, a jack's sense now and then; no CORB
 * or RIRB.
 *
 * The codec: its widgets read; each output pin (a speaker, a headphone
 * jack, a line out: its configuration default not "no connection") and
 * a path to it from an output converter (a DAC), through mixers and
 * selectors, found by its connection lists; every widget on the paths
 * powered (D0), selected, unmuted at 0 dB (its amplifier's offset), the
 * other inputs of a mixer muted; the pins' outputs enabled, EAPD on
 * wherever a pin has it (the external amplifier's enable, as Linux does
 * for Realtek's pins). The converter gets stream 1, 44.1 kHz, 16 bits,
 * stereo.
 *
 * The stream: the first output stream descriptor (after the input
 * ones), a buffer descriptor list of two buffers of HDA_FRAMES, cyclic,
 * run for ever; no interrupt: the position (LPIB) says which buffer it
 * plays, the other is refilled (soundd's thread, as HDMI's). Silence
 * while nothing plays.
 *
 * The jack: a headphone pin's presence (its sense), looked at every
 * half second: plugged in, the speaker's output off, the headphones';
 * else the speaker's on.
 */

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include "hda.h"

#if defined __x86_64__ || defined __i386__         /* (a PC's: PCI's configuration by its ports) */

#define PAGE 4096
#define NBUF 2
#define BUF_BYTES (HDA_FRAMES * 4)
#define STREAM_TAG 1
#define FORMAT 0x4011                  /* 44.1 kHz base, 16 bits, two channels */

static volatile unsigned char * r;     /* the controller's registers */
static int sd;                          /* our stream descriptor's offset */
static int cad = -1;                    /* the codec's address */
static unsigned char * bufs;            /* NBUF buffers, then the BDL */
static int pbus, pdev, pfn;             /* the controller's PCI address */
static int mlcap = -1, ppcap = -1;      /* Intel's extended capabilities: multi-link, processing pipe */
static unsigned long bufs_phys;

static unsigned int r32(int o) { return *(volatile unsigned int *)(r + o); }
static unsigned int r16(int o) { return *(volatile unsigned short *)(r + o); }
static unsigned int r8(int o) { return r[o]; }
static void w32(int o, unsigned int v) { *(volatile unsigned int *)(r + o) = v; }
static void w16(int o, unsigned int v) { *(volatile unsigned short *)(r + o) = (unsigned short)v; }
static void w8(int o, unsigned int v) { r[o] = (unsigned char)v; }

/* a verb through the Immediate Command interface: its answer, or
   0xFFFFFFFF (none). A 12-bit verb with an 8-bit payload (0x7xx, 0xFxx),
   or a 4-bit one with 16 (0x2, 0x3: the format, an amplifier) */
static unsigned int verb(int nid, unsigned int v, unsigned int payload)
{
  unsigned int cmd = (unsigned int)cad << 28 | (unsigned int)nid << 20;
  int i;
  cmd |= v < 0x10 ? v << 16 | (payload & 0xFFFF) : v << 8 | (payload & 0xFF);
  for (i = 0; i < 1000 && (r16(0x68) & 1); i++) mynos_sleep(10);   /* ICIS: busy */
  w16(0x68, 2);                                 /* (its last answer's flag cleared) */
  w32(0x60, cmd);
  w16(0x68, 1);
  for (i = 0; i < 1000; i++) {
    unsigned int st = r16(0x68);
    if (!(st & 1) && (st & 2)) return r32(0x64);
    mynos_sleep(10);
  }
  return 0xFFFFFFFF;
}
#define PARAM(nid, p) verb(nid, 0xF00, p)

/* a Realtek's processing coefficient (its vendor widget 0x20) */
static unsigned int coef_get(int idx) { verb(0x20, 0x5, (unsigned int)idx); return verb(0x20, 0xC, 0) & 0xFFFF; }
static int realtek;                     /* the codec a Realtek: its coefficients there */
static void coef_set(int idx, unsigned int v) { verb(0x20, 0x5, (unsigned int)idx); verb(0x20, 0x4, v); }

/* the ALC282's own defaults, written at every start as Linux does
   (alc282_coefs in sound/hda/codecs/realtek/alc269.c): index, mask (0:
   the whole word written), value. Its power-down control, LDOs to the
   DAC and ADC, the DAC's "simple content protection", the class D
   amplifier... the firmware leaves them as it likes */
static const unsigned short alc282_coefs[][3] = {
  { 0x03, 0, 0x0002 },          /* Power Down Control */
  { 0x05, 0xff3f, 0x0700 },     /* FIFO and filter clock */
  { 0x07, 0, 0x0200 },          /* DMIC control */
  { 0x06, 0x00f0, 0 },          /* Analog clock */
  { 0x08, 0xfffc, 0x0c2c },     /* JD */
  { 0x0a, 0, 0xcccc },          /* JD offset1 */
  { 0x0b, 0, 0xcccc },          /* JD offset2 */
  { 0x0e, 0, 0x6e00 },          /* LDO1/2/3, DAC/ADC */
  { 0x0f, 0xf800, 0x1000 },     /* JD */
  { 0x10, 0xfc00, 0x0c00 },     /* Capless */
  { 0x6f, 0, 0x0 },             /* Class D test 4 */
  { 0x0c, 0xfe00, 0 },          /* IO power down directly */
  { 0x34, 0, 0xa0c0 },          /* ANC */
  { 0x16, 0x0008, 0 },          /* AGC MUX */
  { 0x1d, 0x00e0, 0 },          /* DAC simple content protection */
  { 0x1f, 0x00e0, 0 },          /* ADC simple content protection */
  { 0x21, 0, 0x8804 },          /* DAC ADC Zero Detection */
  { 0x63, 0, 0x2902 },          /* PLL */
  { 0x68, 0, 0xa080 },          /* capless control 2 */
  { 0x69, 0, 0x3400 },          /* capless control 3 */
  { 0x6a, 0, 0x2f3e },          /* capless control 4 */
  { 0x6b, 0, 0x0 },             /* capless control 5 */
  { 0x6d, 0x0fff, 0x0900 },     /* class D test 2 */
  { 0x6e, 0, 0x110a },          /* class D test 3 */
  { 0x70, 0x00f8, 0x00d8 },     /* class D test 5 */
  { 0x71, 0, 0x0014 },          /* class D test 6 */
  { 0x72, 0, 0xc2ba },          /* classD OCP */
  { 0x77, 0x0f80, 0 },          /* classD pure DC test */
  { 0x6c, 0, 0xfc06 },          /* Class D amp control */
};

static void alc282_init(void)
{
  char line[400];
  int i, at = snprintf(line, sizeof line, "soundd: ALC282's defaults (index was>now where changed):");
  for (i = 0; i < (int)(sizeof alc282_coefs / sizeof alc282_coefs[0]); i++) {
    unsigned int idx = alc282_coefs[i][0], mask = alc282_coefs[i][1], val = alc282_coefs[i][2];
    unsigned int was = coef_get((int)idx), now = mask ? (was & ~mask) | val : val;
    coef_set((int)idx, now);
    now = coef_get((int)idx);
    if (now != was && at < (int)sizeof line - 20) at += snprintf(line + at, sizeof line - at, " %02x %04x>%04x", idx, was, now);
  }
  mynos_log("%s\n", line);
}

/* ---- the codec's widgets ---- */

#define MAXW 128
#define MAXCONN 16
static struct w {
  unsigned int caps, pincaps, config, outamp, inamp;
  int type, nconn, conn[MAXCONN];
} wd[MAXW];
static int wfirst, wcount, afg;

static struct w * widget(int nid) { return nid >= wfirst && nid < wfirst + wcount ? &wd[nid - wfirst] : NULL; }

static void read_widgets(void)
{
  unsigned int sub = PARAM(afg, 0x04), defout = PARAM(afg, 0x12), defin = PARAM(afg, 0x0D);
  int k, n;
  wfirst = (sub >> 16) & 0xFF;
  wcount = sub & 0xFF;
  if (wcount > MAXW) wcount = MAXW;
  for (k = 0; k < wcount; k++) {
    struct w * x = &wd[k];
    int nid = wfirst + k;
    unsigned int cl;
    memset(x, 0, sizeof *x);
    x->caps = PARAM(nid, 0x09);
    x->type = (x->caps >> 20) & 0xF;
    x->outamp = (x->caps & 8) ? PARAM(nid, 0x12) : defout;   /* (its own, or the group's) */
    x->inamp = (x->caps & 8) ? PARAM(nid, 0x0D) : defin;
    if (x->type == 4) { x->pincaps = PARAM(nid, 0x0C); x->config = verb(nid, 0xF1C, 0); }
    if (!(x->caps & 0x100)) continue;           /* no connection list */
    cl = PARAM(nid, 0x0E);
    for (n = 0; n < (int)(cl & 0x7F) && n < MAXCONN; ) {
      unsigned int e = verb(nid, 0xF02, (unsigned int)n);
      int per = (cl & 0x80) ? 2 : 4, c;
      for (c = 0; c < per && n < (int)(cl & 0x7F) && n < MAXCONN; c++, n++)
        x->conn[n] = (cl & 0x80) ? (int)((e >> (16 * c)) & 0x7FFF) : (int)((e >> (8 * c)) & 0xFF);
    }
    x->nconn = n;
  }
}

/* a path from a DAC to a pin: path[0] the pin, ... path[n-1] the DAC;
   sel[i] the input of path[i] that path[i+1] is */
#define MAXPATH 5
struct path { int n, node[MAXPATH], sel[MAXPATH]; };

static unsigned char dac_used[256];            /* DACs an output already has */

/* fresh: only a DAC no output has yet */
static int find_dac(int nid, struct path * p, int depth, int fresh)
{
  struct w * x = widget(nid);
  int i;
  if (!x || depth >= MAXPATH) return 0;
  p->node[depth] = nid;
  p->n = depth + 1;
  if (x->type == 0) return !fresh || !dac_used[nid & 0xFF];   /* an output converter */
  if (depth > 0 && x->type != 2 && x->type != 3) return 0;   /* (mixers, selectors on the way) */
  for (i = 0; i < x->nconn; i++) {
    p->sel[depth] = i;
    if (find_dac(x->conn[i], p, depth + 1, fresh)) return 1;
  }
  return 0;
}

#define MAXOUT 4
static struct out { struct path p; int dev; } outs[MAXOUT];   /* dev: 0 line out, 1 speaker, 2 headphones */
static int nouts, hp_jack = -1;

/* the amplifier of a widget set: out (1) or input i, unmuted at 0 dB (its
   offset), or muted */
static void amp(int nid, int out, int i, int on)
{
  struct w * x = widget(nid);
  unsigned int caps = out ? x->outamp : x->inamp, gain = caps & 0x7F;
  verb(nid, 0x3, (out ? 0x8000u : 0x4000u) | 0x3000u | (unsigned int)(i & 0xF) << 8 | (on ? gain : 0x80u));
}

static void set_path(const struct path * p)
{
  int i, k;
  for (i = 0; i < p->n; i++) {
    int nid = p->node[i];
    struct w * x = widget(nid);
    if (x->caps & 0x400) verb(nid, 0x705, 0);   /* powered: D0 */
    if (i + 1 < p->n) {                         /* the input on the way */
      if (x->type == 2) {                       /* a mixer: that one unmuted, the others muted */
        if (x->caps & 2) for (k = 0; k < x->nconn; k++) amp(nid, 0, k, k == p->sel[i]);
      } else if (x->nconn > 1) verb(nid, 0x701, (unsigned int)p->sel[i]);
      if (x->type == 3 && (x->caps & 2)) amp(nid, 0, p->sel[i], 1);   /* (a selector's input amplifier) */
    }
    if (x->caps & 4) amp(nid, 1, 0, 1);
  }
}

static void pin_out(const struct out * o, int on)
{
  int pin = o->p.node[0];
  struct w * x = widget(pin);
  unsigned int ctl = on ? 0x40 : 0;             /* out enable */
  if (on && o->dev == 2 && (x->pincaps & 8)) ctl |= 0x80;   /* (a headphone amplifier) */
  verb(pin, 0x707, ctl);
  if (x->pincaps & 0x10000) verb(pin, 0x70C, 2);            /* EAPD */
}

/* the codecs asked, their vendor and device (10ec0269), for sound/1's
   card (hwsupport: what the machine's sound is): each controller's
   codecs tried in turn, the one driven last */
#define MAXSEEN 8
static unsigned int seen[MAXSEEN];
static int nseen;

int hda_codecs(unsigned int * out, int max)
{
  int i;
  for (i = 0; i < nseen && i < max; i++) out[i] = seen[i];
  return i;
}

static int setup_codec(char * what, int len)
{
  unsigned int vid = PARAM(0, 0x00), sub = PARAM(0, 0x04);
  int fg, n, k, i;
  static const char * devname[3] = { "line out", "speaker", "headphones" };
  if (nseen < MAXSEEN && vid != 0xFFFFFFFFu && vid) seen[nseen++] = vid;
  afg = -1;
  for (fg = (sub >> 16) & 0xFF, n = 0; n < (int)(sub & 0xFF); n++, fg++)
    if ((PARAM(fg, 0x05) & 0xFF) == 1) { afg = fg; break; }
  if (afg < 0) return 0;
  verb(afg, 0x705, 0);                          /* the group in D0 */
  mynos_sleep(10000);
  read_widgets();
  nouts = 0;
  for (k = 0; k < wcount && nouts < MAXOUT; k++) {
    struct w * x = &wd[k];
    int dev = (x->config >> 20) & 0xF;
    struct path p;
    if (x->type != 4 || !(x->pincaps & 0x10)) continue;      /* an output pin */
    if ((x->config >> 30) == 1 || dev > 2) continue;         /* not connected; not analog out */
    memset(&p, 0, sizeof p);
    if (!find_dac(wfirst + k, &p, 0, 0)) continue;
    outs[nouts].p = p;
    outs[nouts].dev = dev;
    nouts++;
  }
  if (!nouts) return 0;
  /* a DAC of its own for each output where one is left, as Linux does: the
     headphones choose first, then the speaker, then a line out; an output
     with none left shares the DAC its first path reaches. The BMAX Y11
     (ALC282) is silent with the speaker (1b) and the headphones (21) on
     one mixer (0c) and DAC (02); under Linux, headphones 21 from 0c and
     DAC 02, speaker 1b from 0d and DAC 03, it plays */
  {
    static const int order[3] = { 2, 1, 0 };
    struct out sorted[MAXOUT];
    int m = 0, o;
    for (o = 0; o < 3; o++)
      for (i = 0; i < nouts; i++) if (outs[i].dev == order[o]) sorted[m++] = outs[i];
    memcpy(outs, sorted, (size_t)m * sizeof sorted[0]);
    memset(dac_used, 0, sizeof dac_used);
    for (i = 0; i < nouts; i++) {
      struct path q;
      memset(&q, 0, sizeof q);
      if (find_dac(outs[i].p.node[0], &q, 0, 1)) outs[i].p = q;
      dac_used[outs[i].p.node[outs[i].p.n - 1] & 0xFF] = 1;
    }
  }
  /* Realtek: the EAPD coefficient (coefficient 0x10's bit 9 cleared, as
     Linux's alc_fill_eapd_coef for the ALC282 and its kin): else the
     EAPD pin, an external amplifier's enable, may stay low */
  realtek = (vid >> 16) == 0x10EC;
  if (vid == 0x10EC0282) alc282_init();
  if ((vid >> 16) == 0x10EC) {
    static const unsigned short kin[] = { 0x0233, 0x0235, 0x0236, 0x0255, 0x0256, 0x0257, 0x0282, 0x0283,
                                          0x0285, 0x0286, 0x0288, 0x0289, 0x0298, 0x0300 };
    for (k = 0; k < (int)(sizeof kin / sizeof kin[0]); k++)
      if ((vid & 0xFFFF) == kin[k]) {
        unsigned int c = coef_get(0x10);
        coef_set(0x10, c & ~(1u << 9));
        mynos_log("soundd: Realtek %04x: EAPD coefficient 10 was %04x, now %04x\n", vid & 0xFFFF, c, coef_get(0x10));
        break;
      }
  }
  /* EAPD on at every pin that has it, ours or not: a Realtek's EAPD pin,
     an external amplifier's enable, follows pin 14's (Linux's
     alc_auto_setup_eapd: 0x14, 0x15); the Y11's speaker is on pin 1b,
     which has none */
  for (k = 0; k < wcount; k++)
    if (wd[k].type == 4 && (wd[k].pincaps & 0x10000)) verb(wfirst + k, 0x70C, 2);
  for (i = 0; i < nouts; i++) {
    set_path(&outs[i].p);
    pin_out(&outs[i], 1);
    if (outs[i].dev == 2 && (widget(outs[i].p.node[0])->pincaps & 4)) hp_jack = i;   /* presence detect */
  }
  for (k = 0; k < 256; k++)                     /* every DAC an output has: on the stream, channel 0 */
    if (dac_used[k]) { verb(k, 0x706, STREAM_TAG << 4); verb(k, 0x2, FORMAT); }
  {
    int at = snprintf(what, (size_t)len, "HD Audio, codec %04x:%04x:", vid >> 16, vid & 0xFFFF);
    for (i = 0; i < nouts && at < len; i++)
      at += snprintf(what + at, (size_t)(len - at), "%s %s %02x (DAC %02x)", i ? "," : "", devname[outs[i].dev],
                     outs[i].p.node[0], outs[i].p.node[outs[i].p.n - 1]);
  }
  return 1;
}

/* ---- the controller and its stream ---- */

static void stream_start(void);



/* Intel's controllers from Skylake on (Gemini Lake's 3198 among them):
   what Linux's snd_hda_intel does past the specification, out of reset
   and before the codecs are asked. Their extended capabilities (a list
   from LLCH, 0x14): the multi-link one's link control (LCTL) with its
   sync clock (SCF) at 6 MHz is set to the fastest it offers
   (intel_init_lctl: the link powered down, SCF, up); the processing
   pipe's GPROCEN off (the streams the host's, not a DSP's); Apollo and
   Gemini Lake's DMA latency reduced (bxt_reduce_dma_latency: EM4L) */
static void intel_extras(void)
{
  unsigned int id = pci_read32(pbus, pdev, pfn, 0), off = r16(0x14), hdr, dev = id >> 16;
  int n, i;
  if ((id & 0xFFFF) != 0x8086) return;
  for (n = 0; off && off < 0x4000 && n < 16; n++, off = hdr & 0xFFFF) {
    hdr = r32((int)off);
    if (((hdr >> 16) & 0xFFF) == 2) mlcap = (int)off;          /* (1 is the time stamps', GTS) */
    if (((hdr >> 16) & 0xFFF) == 3) ppcap = (int)off;
  }
  if (mlcap >= 0) {
    unsigned int lcap = r32(mlcap + 0x40), lctl = r32(mlcap + 0x44);
    mynos_log("soundd: HD Audio link: LCAP %08x, LCTL %08x\n", lcap, lctl);
    if (lcap && !(lctl & 0xF)) {
      static const int pref[] = { 2, 3, 1, 4, 5 };
      unsigned int scf = 0;
      for (i = 0; i < 5 && !scf; i++) if (lcap & (1u << pref[i])) scf = (unsigned int)pref[i];
      w32(mlcap + 0x44, lctl & ~(1u << 16));                       /* SPA 0 */
      for (i = 0; i < 50 && (r32(mlcap + 0x44) & (1u << 23)); i++) mynos_sleep(10);
      mynos_sleep(100);
      w32(mlcap + 0x44, (r32(mlcap + 0x44) & ~0xFu) | scf);
      w32(mlcap + 0x44, r32(mlcap + 0x44) | (1u << 16));           /* SPA 1 */
      for (i = 0; i < 50 && !(r32(mlcap + 0x44) & (1u << 23)); i++) mynos_sleep(10);
      mynos_sleep(10000);                                           /* (the codecs back) */
      mynos_log("soundd: HD Audio link: its clock from 6 MHz to SCF %u: LCTL %08x\n", scf, r32(mlcap + 0x44));
    }
  }
  if (ppcap >= 0) {
    unsigned int ppctl = r32(ppcap + 4);
    if (ppctl & (1u << 30)) w32(ppcap + 4, ppctl & ~(1u << 30));
    mynos_log("soundd: HD Audio processing pipe: PPCTL %08x, now %08x\n", ppctl, r32(ppcap + 4));
  }
  if (dev == 0x3198 || dev == 0x5A98 || dev == 0x1A98) {
    unsigned int em4l = r32(0x1040);
    w32(0x1040, em4l & (3u << 20));
    mynos_log("soundd: HD Audio DMA latency: EM4L %08x, now %08x\n", em4l, r32(0x1040));
  }
}

/* the [skip]th HD Audio controller (0: the first): the ASUS X501U's
   first is its Radeon's, HDMI only (codec 1002:aa01), its Realtek ALC270
   on the second (the FCH's, 00:14.2): soundd took the first and stopped
   there (2026-12-22) */
static int find_controller(int skip, int * bus, int * dev, int * fn)
{
  int b, d, f;
  for (b = 0; b < 256; b++)
    for (d = 0; d < 32; d++)
      for (f = 0; f < 8; f++) {
        unsigned int id = pci_read32(b, d, f, 0);
        if ((id & 0xFFFF) == 0xFFFF || id == 0) { if (f == 0) break; continue; }
        if ((pci_read32(b, d, f, 8) >> 16) == 0x0403 && skip-- == 0) { *bus = b; *dev = d; *fn = f; return 0; }
        if (f == 0 && !((pci_read32(b, d, 0, 12) >> 16) & 0x80)) break;
      }
  return -1;
}

static void dump_widgets(const char * when);

int hda_open(char * what, int len)
{
  int bus, dev, fn, i, iss, k;
  unsigned long long bar;
  unsigned int cmd, *bdl, states;
  for (k = 0; ; k++) {                          /* each controller until one has an analog codec */
  if (k > 0) mynos_log("soundd: %s: the next HD Audio controller\n", what);
  if (find_controller(k, &bus, &dev, &fn) < 0) return k ? -1 : 0;
  pbus = bus; pdev = dev; pfn = fn;
  cmd = pci_read32(bus, dev, fn, 4);
  pci_write32(bus, dev, fn, 4, (cmd & 0xFFFF) | 0x6 | 0x400);   /* memory, bus master; INTx off */
  if ((pci_read32(bus, dev, fn, 0) & 0xFFFF) == 0x8086) {
    pci_write32(bus, dev, fn, 0x44, pci_read32(bus, dev, fn, 0x44) & ~7u);        /* TCSEL: TC0 */
    pci_write32(bus, dev, fn, 0x78, pci_read32(bus, dev, fn, 0x78) & ~0x800u);    /* (snooped: no NOSNOOP) */
  }
  /* NVIDIA's (the Samsung N510's MCP79, ION): its DMA sees the processor's
     caches only when told, as Linux's azx_init_pci (AZX_SNOOP_TYPE_NVIDIA):
     0x4E's transaction coherence bits (0-3), 0x4D's input streams', 0x4C's
     output streams' (bit 0). Without them it read the buffers from memory
     while the samples were still in the cache: the N510 played, crackling */
  if ((pci_read32(bus, dev, fn, 0) & 0xFFFF) == 0x10DE) {
    unsigned int was = pci_read32(bus, dev, fn, 0x4C);   /* (each byte alone, as Linux's update_pci_byte) */
    pci_write8(bus, dev, fn, 0x4E, ((was >> 16) & 0xF0) | 0x0F);
    pci_write8(bus, dev, fn, 0x4D, ((was >> 8) & 0xFE) | 0x01);
    pci_write8(bus, dev, fn, 0x4C, (was & 0xFE) | 0x01);
    mynos_log("soundd: NVIDIA HD Audio: snooped (4C-4F %08x, now %08x)\n", was, pci_read32(bus, dev, fn, 0x4C));
  }
  /* ATI's and AMD's southbridges (SB450/SB600's 1002:437b, 4383; every
     AMD's, as the ASUS X501U's Hudson 1022:780d) likewise, as Linux's
     AZX_SNOOP_TYPE_ATI: 0x42's bits 0-2, snoop (bit 1) alone. Without it
     the X501U's ALC270 stuttered. (Not the Radeon's HDMI controllers) */
  {
    unsigned int id = pci_read32(bus, dev, fn, 0);
    if ((id & 0xFFFF) == 0x1022 || id == 0x437b1002 || id == 0x43831002) {
      unsigned int was = pci_read32(bus, dev, fn, 0x40);
      pci_write8(bus, dev, fn, 0x42, ((was >> 16) & 0xF8) | 0x02);
      mynos_log("soundd: AMD HD Audio: snooped (40-43 %08x, now %08x)\n", was, pci_read32(bus, dev, fn, 0x40));
    }
  }
  bar = pci_read32(bus, dev, fn, 0x10);
  if ((bar & 6) == 4) bar |= (unsigned long long)pci_read32(bus, dev, fn, 0x14) << 32;
  bar &= ~0xFULL;
  if (bar != (unsigned long)bar || !(r = mynos_mapPhysical((unsigned long)bar, 4))) {
    snprintf(what, (size_t)len, "HD Audio at %02x:%02x.%x: its registers not mapped", bus, dev, fn);
    continue;
  }
  w32(0x08, r32(0x08) & ~1u);                   /* reset: CRST 0, then 1 */
  for (i = 0; i < 100 && (r32(0x08) & 1); i++) mynos_sleep(1000);
  mynos_sleep(1000);
  w32(0x08, r32(0x08) | 1);
  for (i = 0; i < 100 && !(r32(0x08) & 1); i++) mynos_sleep(1000);
  mynos_sleep(10000);                           /* (the codecs say they are there) */
  intel_extras();
  w32(0x20, 0);                                 /* INTCTL: no interrupt */
  states = r16(0x0E);
  for (i = 0; i < 15 && cad < 0; i++)
    if (states & (1u << i)) {
      cad = i;
      if (!setup_codec(what, len)) cad = -1;
      else dump_widgets("at start");           /* (its inputs too: the microphones' paths, mynos-y4eq) */
    }
  if (cad >= 0) break;
  snprintf(what, (size_t)len, "HD Audio at %02x:%02x.%x: no analog codec with an output (codecs %04x)", bus, dev, fn, states);
  }
  /* the stream: our buffers and their list (128-byte aligned: a page's
     end), the descriptor reset, then set up and run */
  if (!(bufs = mynos_dmaAlloc((NBUF * BUF_BYTES + PAGE + PAGE - 1) / PAGE, &bufs_phys))) {
    snprintf(what, (size_t)len, "HD Audio: no DMA memory");
    return -1;
  }
  memset(bufs, 0, NBUF * BUF_BYTES);
  bdl = (unsigned int *)(bufs + NBUF * BUF_BYTES);
  for (i = 0; i < NBUF; i++) {
    unsigned long long a = bufs_phys + (unsigned long)i * BUF_BYTES;
    bdl[4 * i] = (unsigned int)a;
    bdl[4 * i + 1] = (unsigned int)(a >> 32);
    bdl[4 * i + 2] = BUF_BYTES;
    bdl[4 * i + 3] = 0;                         /* (no interrupt on completion) */
  }
  iss = (r16(0x00) >> 8) & 0xF;
  sd = 0x80 + iss * 0x20;                       /* the first output stream */
  stream_start();
  hda_tick();
  return 1;
}

/* the stream: reset, set up (our buffers' list), run */
static void stream_start(void)
{
  int i;
  w8(sd, r8(sd) & ~2u);                         /* stopped first: RUN 0, read back 0 */
  for (i = 0; i < 100 && (r8(sd) & 2); i++) mynos_sleep(100);
  w8(sd, r8(sd) | 1);                           /* SRST */
  for (i = 0; i < 100 && !(r8(sd) & 1); i++) mynos_sleep(100);
  w8(sd, r8(sd) & ~1u);
  for (i = 0; i < 100 && (r8(sd) & 1); i++) mynos_sleep(100);
  w32(sd, (r32(sd) & ~0xF00000u) | STREAM_TAG << 20);   /* the stream's tag (a 32-bit write, as Linux) */
  w32(sd + 0x08, NBUF * BUF_BYTES);             /* CBL */
  w16(sd + 0x0C, NBUF - 1);                     /* LVI */
  w16(sd + 0x12, FORMAT);
  w32(sd + 0x18, (unsigned int)(bufs_phys + NBUF * BUF_BYTES));
  w32(sd + 0x1C, (unsigned int)((unsigned long long)(bufs_phys + NBUF * BUF_BYTES) >> 32));
  w8(sd + 3, 0x1C);                             /* (its status bits cleared) */
  w32(0x38, r32(0x38) & ~(1u << (sd - 0x80) / 0x20));   /* SSYNC: ours not held */
  __sync_synchronize();
  w8(sd, r8(sd) | 2);                           /* RUN */
}

int hda_current(void)
{
  unsigned int pos;
  if (!r) return -1;
  pos = r32(sd + 0x04);                         /* LPIB */
  if (pos >= NBUF * BUF_BYTES) return -1;
  return (int)(pos / BUF_BYTES);
}

static int peak;                                /* the loudest sample put since the last say */

void hda_put(int h, const short * pcm)
{
  int i;
  if (h < 0 || h >= NBUF) return;
  for (i = 0; i < HDA_FRAMES * 2; i += 7) { int v = pcm[i] < 0 ? -pcm[i] : pcm[i]; if (v > peak) peak = v; }
  memcpy(bufs + (unsigned long)h * BUF_BYTES, pcm, BUF_BYTES);
  __sync_synchronize();
}

/* what the controller and the codec are at, in the log: the stream
   (control, status, position), each output's path read back (power
   state; amplifiers' gain and mute; a pin's control and EAPD) */
static void report(const char * when)
{
  char line[400];
  int i, j, at;
  unsigned int wc0 = r32(0x30), lp0 = r32(sd + 4), wc1, lp1;
  mynos_sleep(20000);
  wc1 = r32(0x30); lp1 = r32(sd + 4);
  mynos_log("soundd: HD Audio %s: GCTL %08x, stream %02x: CTL %06x STS %02x LPIB %u then %u (20 ms), FIFOS %u, SSYNC %08x; "
            "wall clock %u then %u; PCI status %04x, PM %08x; INTSTS %08x; EM4L %08x D0I3C %02x; LCTL %08x PPCTL %08x\n", when,
            r32(0x08), (sd - 0x80) / 0x20, r32(sd) & 0xFFFFFF, r8(sd + 3), lp0, lp1, r16(sd + 0x10), r32(0x38),
            wc0, wc1, pci_read32(pbus, pdev, pfn, 4) >> 16, pci_read32(pbus, pdev, pfn, 0x54), r32(0x24),
            r32(0x1040), r8(0x104A), mlcap >= 0 ? r32(mlcap + 0x44) : 0, ppcap >= 0 ? r32(ppcap + 4) : 0);
  mynos_log("soundd:   function group power %02x, stream format %04x; GPIO data %02x mask %02x direction %02x; coefficients 03 %04x 0e %04x 1d %04x 6c %04x\n",
            verb(afg, 0xF05, 0) & 0xFF, r16(sd + 0x12), verb(afg, 0xF15, 0) & 0xFF, verb(afg, 0xF16, 0) & 0xFF, verb(afg, 0xF17, 0) & 0xFF,
            realtek ? coef_get(0x03) : 0, realtek ? coef_get(0x0e) : 0, realtek ? coef_get(0x1d) : 0, realtek ? coef_get(0x6c) : 0);
  if (realtek)                                  /* all of a Realtek's coefficients, 8 a line */
    for (i = 0; i < 0x80; i += 8) {
      at = snprintf(line, sizeof line, "soundd:   coefficients");
      for (j = i; j < i + 8; j++) at += snprintf(line + at, sizeof line - at, " %02x:%04x", j, coef_get(j));
      mynos_log("%s\n", line);
    }
  for (i = 0; i < wcount; i++)
    if (wd[i].type == 4 && (wd[i].pincaps & 0x10000))
      mynos_log("soundd:   pin %02x: EAPD %02x, control %02x, power D%u\n", wfirst + i, verb(wfirst + i, 0xF0C, 0) & 0xFF,
                verb(wfirst + i, 0xF07, 0) & 0xFF, verb(wfirst + i, 0xF05, 0) & 0xF);
  for (i = 0; i < nouts; i++) {
    const struct path * p = &outs[i].p;
    at = snprintf(line, sizeof line, "soundd:   output %d:", i);
    for (j = 0; j < p->n && at < (int)sizeof line - 80; j++) {
      int nid = p->node[j];
      struct w * x = widget(nid);
      at += snprintf(line + at, sizeof line - at, " %02x[D%u", nid, verb(nid, 0xF05, 0) & 0xF);
      if (x->caps & 4) at += snprintf(line + at, sizeof line - at, " out %02x", verb(nid, 0xB, 0xA000) & 0xFF);
      if ((x->caps & 2) && j + 1 < p->n) at += snprintf(line + at, sizeof line - at, " in%d %02x", p->sel[j], verb(nid, 0xB, 0x2000 | p->sel[j]) & 0xFF);
      if (x->type == 4) at += snprintf(line + at, sizeof line - at, " ctl %02x eapd %x sel %x sense %08x", verb(nid, 0xF07, 0) & 0xFF, verb(nid, 0xF0C, 0) & 0xFF, verb(nid, 0xF01, 0) & 0xFF, verb(nid, 0xF09, 0));
      if (x->type == 0) at += snprintf(line + at, sizeof line - at, " stream %02x fmt %04x", verb(nid, 0xF06, 0) & 0xFF, verb(nid, 0xA, 0) & 0xFFFF);
      at += snprintf(line + at, sizeof line - at, "]");
    }
    mynos_log("%s\n", line);
  }
}

/* every widget's state in the log, a line each: power, a pin's control,
   EAPD and selection, a converter's stream, the amplifiers (out L/R, each
   input's L) */
static void dump_widgets(const char * when)
{
  char line[300];
  int k, i, at;
  mynos_log("soundd: HD Audio widgets %s:\n", when);
  for (k = 0; k < wcount; k++) {
    struct w * x = &wd[k];
    int nid = wfirst + k;
    at = snprintf(line, sizeof line, "soundd:   %02x t%d D%u", nid, x->type, verb(nid, 0xF05, 0) & 0xF);
    if (x->type == 4) at += snprintf(line + at, sizeof line - at, " cfg %08x caps %08x ctl %02x eapd %x", x->config, x->pincaps,
                                     verb(nid, 0xF07, 0) & 0xFF, verb(nid, 0xF0C, 0) & 0xFF);
    if (x->nconn) {
      at += snprintf(line + at, sizeof line - at, " from");
      for (i = 0; i < x->nconn && at < (int)sizeof line - 40; i++) at += snprintf(line + at, sizeof line - at, " %02x", x->conn[i]);
    }
    if (x->nconn > 1) at += snprintf(line + at, sizeof line - at, " sel %x", verb(nid, 0xF01, 0) & 0xFF);
    if (x->type == 0) at += snprintf(line + at, sizeof line - at, " stream %02x", verb(nid, 0xF06, 0) & 0xFF);
    if (x->caps & 4) at += snprintf(line + at, sizeof line - at, " out %02x/%02x", verb(nid, 0xB, 0xA000) & 0xFF, verb(nid, 0xB, 0x8000) & 0xFF);
    if (x->caps & 2)
      for (i = 0; i < (x->nconn ? x->nconn : 1) && at < (int)sizeof line - 12; i++)
        at += snprintf(line + at, sizeof line - at, " in%d %02x", i, verb(nid, 0xB, 0x2000 | (unsigned int)i) & 0xFF);
    mynos_log("%s\n", line);
  }
}

/* a test of the codec's settings: /etc/hda-verbs, lines of "node verb
   payload" in hex (a 4-bit verb such as 3, the amplifiers, takes 16 bits
   of payload; '#' a comment; "wait N": N ms), looked at every 2 s; when it changes, its
   verbs sent once and the widgets logged at the next sound. Also sent
   again after the codec is set up anew */
static unsigned int verbs_sum;
static int dumped;
static void verbs_file(void)
{
  char buf[2048];
  unsigned int sum = 5381, nid, v, pl;
  size_t n = 0, i;
  int sent = 0;
  char * p;
  FILE * f = fopen("/etc/hda-verbs", "r");
  if (!f) return;
  n = fread(buf, 1, sizeof buf - 1, f);
  fclose(f);
  buf[n] = 0;
  for (i = 0; i < n; i++) sum = sum * 33 + (unsigned char)buf[i];
  if (sum == verbs_sum) return;
  verbs_sum = sum;
  for (p = buf; p && *p; p = strchr(p, '\n'), p = p ? p + 1 : p) {
    if (*p == '#' || *p == '\n') continue;
    if (!strncmp(p, "wait ", 5)) { mynos_sleep(1000 * (unsigned int)atoi(p + 5)); continue; }   /* (ms) */
    if (sscanf(p, "%x %x %x", &nid, &v, &pl) == 3 && nid < 0x100 && v < 0x1000) { verb((int)nid, v, pl); sent++; }
  }
  mynos_log("soundd: /etc/hda-verbs (%08x): %d verbs sent\n", sum, sent);
  dumped = 0;
}

void hda_tick(void)
{
  static int ticks, plugged = -1, reports;
  int now, i;
  if (!r || (ticks++ % 50)) return;             /* (every 50 calls: half a second at 10 ms) */
  if (ticks > 100 && (!(r8(sd) & 2) || !(r32(0x08) & 1))) {   /* our stream stopped: the controller reset under us */
    mynos_log("soundd: HD Audio's stream stopped (GCTL %08x, CTL %02x): set up again\n", r32(0x08), r8(sd));
    report("stopped");
    if (!(r32(0x08) & 1)) {
      w32(0x08, r32(0x08) | 1);
      for (i = 0; i < 100 && !(r32(0x08) & 1); i++) mynos_sleep(1000);
      mynos_sleep(10000);
    }
    {
      char what[160];
      setup_codec(what, sizeof what);
    }
    stream_start();
    plugged = -1;
    verbs_sum = 0;
  }
  if (reports < 2 && (ticks == 1 + 50 * 4 || ticks == 1 + 50 * 60)) {   /* at 2 s and 30 s */
    reports++;
    report(reports == 1 ? "at 2 s" : "at 30 s");
  }
  if (ticks % 200 == 1) verbs_file();
  if (peak && !dumped) { dumped = 1; dump_widgets("while sound goes out"); }
  if (peak && ticks % 500 == 1) {               /* (every 5 s: sound went out, how loud) */
    mynos_log("soundd: HD Audio: sound out in the last 5 s, peak %d\n", peak);
    peak = 0;
  }
  if (hp_jack < 0) return;
  /* trigger required (pin capabilities bit 1; bit 3 is a headphone
     amplifier): the sense measured first. Bit 3 here before sent the
     Y11's headphone pin (21, no trigger) a measurement every half second,
     which on a Realtek drives the jack: its speaker silent since? */
  if (widget(outs[hp_jack].p.node[0])->pincaps & 2) verb(outs[hp_jack].p.node[0], 0x709, 0);
  now = (verb(outs[hp_jack].p.node[0], 0xF09, 0) >> 31) & 1;
  if (now == plugged) return;
  plugged = now;
  for (i = 0; i < nouts; i++)
    if (outs[i].dev == 1) pin_out(&outs[i], !now);      /* the speaker off while headphones are in */
  mynos_log("soundd: headphones %s\n", now ? "plugged in: the speaker off" : "out: the speaker on");
}

#else                                           /* elsewhere: none */
int hda_open(char * what, int len) { (void)what; (void)len; return 0; }
int hda_codecs(unsigned int * out, int max) { (void)out; (void)max; return 0; }
int hda_current(void) { return -1; }
void hda_put(int h, const short * pcm) { (void)h; (void)pcm; }
void hda_tick(void) {}
#endif
