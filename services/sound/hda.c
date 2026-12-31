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
 *
 * Recording (mynos-y4eq): the input pins whose configuration default is a
 * microphone (built in, or a jack's; a line in where there is none), and
 * one input converter (an ADC) that reaches most of them, each by its
 * shortest path through mixers and selectors. The path set as an output's
 * is, the pin's input on with its microphone bias (VREF: 80%, else 50%,
 * else 100%, as Linux) and its boost at +20 dB. The built-in microphone
 * first; a microphone jack's sense looked at with the headphones': plugged
 * in, the path switched to it. The input stream (the first input stream
 * descriptor, its own tag) runs only while soundd records: NIBUF buffers
 * of HDA_FRAMES (743 ms in all), cyclic, no interrupt; its position says
 * which ones are filled. The level heard, in the log every 5 s meanwhile (no sound kept).
 */

#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <pthread.h>
#include <time.h>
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
static long verb_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}
static unsigned int verbs_unanswered;           /* since the last said (hda_tick) */

/* (each wait 5 ms at most, by the clock: a codec answers in microseconds,
   and 1000 sleeps of 10 us were seconds where a sleep is a tick: the Y11,
   12-31, its verbs garbled by hwinfo's, soundd held up 2 s at a time) */
static unsigned int verb(int nid, unsigned int v, unsigned int payload)
{
  unsigned int cmd = (unsigned int)cad << 28 | (unsigned int)nid << 20;
  long t = verb_us();
  cmd |= v < 0x10 ? v << 16 | (payload & 0xFFFF) : v << 8 | (payload & 0xFF);
  while ((r16(0x68) & 1) && verb_us() - t < 5000) mynos_sleep(10);   /* ICIS: busy */
  w16(0x68, 2);                                 /* (its last answer's flag cleared) */
  w32(0x60, cmd);
  w16(0x68, 1);
  t = verb_us();
  for (;;) {
    unsigned int st = r16(0x68);
    if (!(st & 1) && (st & 2)) return r32(0x64);
    if (verb_us() - t >= 5000) { verbs_unanswered++; return 0xFFFFFFFF; }
    mynos_sleep(10);
  }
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

/* ---- the inputs: the microphones (mynos-y4eq) ---- */

/* the input pins (a microphone: built in, or a jack's; a line in where
   there is no microphone) and a path to each from an input converter (an
   ADC): node[0] the ADC ... node[n-1] the pin, sel[i] the input of
   node[i] that node[i+1] is. Through mixers and selectors only, the
   shortest (not through the loopback mixer, which hears every pin). The
   ADC that reaches most of them, and another for a pin it does not: the
   Y11's built-in microphone is digital, pin 12 by ADC 11, its jack's 19
   by ADC 08 (12-31: one ADC for all, the built-in one left out) */
#define MAXIN 3
#define IN_TAG 2                                /* the input stream's tag (its own: not the output's) */
static int in_running;                          /* the input stream runs (soundd records) */
static struct in { struct path p; int mic, jack; } ins[MAXIN];
static int nins, in_now = -1, adc = -1;      /* adc: the input's now (its path's node[0]) */
static int mic_was = -1;                    /* the microphone jack: plugged in (1), out (0), not looked at yet */
/* the codec's verbs from two threads (soundd's requests: a recording
   started, stopped; its buffers' thread: hda_tick) */
static pthread_mutex_t hlock = PTHREAD_MUTEX_INITIALIZER;

static int find_pin(int nid, int pin, struct path * p, int depth, int max)
{
  struct w * x = widget(nid);
  int i;
  if (!x || depth >= max) return 0;
  p->node[depth] = nid;
  p->n = depth + 1;
  if (nid == pin) return 1;
  if (depth > 0 && x->type != 2 && x->type != 3) return 0;
  for (i = 0; i < x->nconn; i++) {
    p->sel[depth] = i;
    if (find_pin(x->conn[i], pin, p, depth + 1, max)) return 1;
  }
  return 0;
}

static int shortest(int from, int pin, struct path * p)
{
  int m;
  for (m = 2; m <= MAXPATH; m++) {
    memset(p, 0, sizeof *p);
    if (find_pin(from, pin, p, 0, m)) return 1;
  }
  return 0;
}

static void find_inputs(void)
{
  int pins[MAXIN], mic[MAXIN], jack[MAXIN], np = 0, k, i, best = 0, want;
  nins = 0; in_now = -1; adc = -1; mic_was = -1;
  for (want = 0xA; want >= 0x8 && !np; want -= 2)   /* microphones; else a line in */
    for (k = 0; k < wcount && np < MAXIN; k++) {
      struct w * x = &wd[k];
      unsigned int conn = x->config >> 30;
      if (x->type != 4 || !(x->pincaps & 0x20)) continue;     /* an input pin */
      if (conn == 1 || (int)((x->config >> 20) & 0xF) != want) continue;
      pins[np] = wfirst + k;
      mic[np] = want == 0xA;
      jack[np] = conn == 0 && (x->pincaps & 4);            /* a jack whose presence is sensed */
      np++;
    }
  /* the ADC that reaches most of them (an analog one: not S/PDIF's) */
  for (k = 0; k < wcount; k++) {
    struct w * x = &wd[k];
    struct path p;
    int n = 0;
    if (x->type != 1 || (x->caps & 0x200)) continue;
    for (i = 0; i < np; i++) n += shortest(wfirst + k, pins[i], &p);
    if (n > best) { best = n; adc = wfirst + k; }
  }
  if (adc < 0) return;
  for (i = 0; i < np; i++) {
    int ok = shortest(adc, pins[i], &ins[nins].p);
    for (k = 0; !ok && k < wcount; k++)              /* (another ADC for it) */
      if (wd[k].type == 1 && !(wd[k].caps & 0x200)) ok = shortest(wfirst + k, pins[i], &ins[nins].p);
    if (ok) { ins[nins].mic = mic[i]; ins[nins].jack = jack[i]; nins++; }
  }
  for (i = 0; i < nins && in_now < 0; i++) if (!ins[i].jack) in_now = i;   /* the built-in one first */
  if (in_now < 0 && nins) in_now = 0;
  adc = in_now >= 0 ? ins[in_now].p.node[0] : -1;
}

/* the pin's microphone bias (VREF), as Linux's snd_hda_get_default_vref:
   80%, else 50%, else 100%; none (Hi-Z) if it has no such choice (a
   built-in or digital microphone often) */
static unsigned int vref(int pin)
{
  unsigned int c = (widget(pin)->pincaps >> 8) & 0xFF;
  return c & 0x10 ? 4 : c & 0x02 ? 1 : c & 0x20 ? 5 : 0;
}

/* an input's path set: powered, its inputs selected and unmuted at 0 dB,
   a mixer's others muted; the pin's input on, its bias, its boost
   (a pin's input amplifier) at +20 dB or the most it has */
static void in_set(int i)
{
  const struct path * p = &ins[i].p;
  int j, k, pin = p->node[p->n - 1];
  struct w * x;
  /* its ADC on the input stream while it records (another input's off it) */
  if (in_running && adc >= 0 && adc != p->node[0]) verb(adc, 0x706, 0);
  adc = p->node[0];
  if (in_running) { verb(adc, 0x2, FORMAT); verb(adc, 0x706, IN_TAG << 4); }
  for (j = 0; j < p->n; j++) {
    int nid = p->node[j];
    x = widget(nid);
    if (x->caps & 0x400) verb(nid, 0x705, 0);
    if (j + 1 < p->n) {
      if (x->type == 2) {
        if (x->caps & 2) for (k = 0; k < x->nconn; k++) amp(nid, 0, k, k == p->sel[j]);
      } else {
        if (x->nconn > 1) verb(nid, 0x701, (unsigned int)p->sel[j]);
        if (x->caps & 2) amp(nid, 0, p->sel[j], 1);
      }
      if ((x->caps & 4) && j > 0) amp(nid, 1, 0, 1);
    }
  }
  x = widget(pin);
  verb(pin, 0x707, 0x20 | vref(pin));
  if (x->caps & 2) {
    unsigned int c = x->inamp, steps = (c >> 8) & 0x7F, size = ((c >> 16) & 0x7F) + 1, g = (c & 0x7F) + 80 / size;
    if (g > steps) g = steps;
    verb(pin, 0x3, 0x7000 | g);
  }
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
  find_inputs();
  {
    int at = snprintf(what, (size_t)len, "HD Audio, codec %04x:%04x:", vid >> 16, vid & 0xFFFF);
    for (i = 0; i < nouts && at < len; i++)
      at += snprintf(what + at, (size_t)(len - at), "%s %s %02x (DAC %02x)", i ? "," : "", devname[outs[i].dev],
                     outs[i].p.node[0], outs[i].p.node[outs[i].p.n - 1]);
    for (i = 0; i < nins && at < len; i++)
      at += snprintf(what + at, (size_t)(len - at), "%s %s %02x (ADC %02x)", i ? "," : ";", ins[i].mic ? (ins[i].jack ? "mic jack" : "microphone") : "line in",
                     ins[i].p.node[ins[i].p.n - 1], ins[i].p.node[0]);
  }
  return 1;
}

/* ---- the controller and its stream ---- */

static void stream_start(void);
static void sd_run(int s, unsigned long list, int nbuf, int tag);

/* the input stream (the first input stream descriptor): NIBUF buffers of
   HDA_FRAMES, cyclic, run only while soundd records; its position says
   which ones the controller has filled. 16 (743 ms): the thread that
   takes them is also hda_tick's, which a widget dump holds a while, and
   under QEMU on a loaded host it was 159 ms late; with 4 (186 ms) a
   later look found the position gone round, four buffers lost */
#define NIBUF 16
static int sdi = -1;
static unsigned char * ibufs;
static unsigned long ibufs_phys;
static int in_next, in_peak, in_says;
static int in_taken;                            /* buffers taken in the last 5 s (about 108 at 44.1 kHz) */
static long in_looked, in_gap;                  /* when the input was last looked at; the longest gap (ms) */
static int in_total;                            /* buffers taken in this recording */
static long in_began, in_gap_all;               /* when it began; its longest gap */

static long ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}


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
  /* the input's buffers and their list, if the codec has an input and the
     controller an input stream */
  if (nins && iss > 0 && (ibufs = mynos_dmaAlloc((NIBUF * BUF_BYTES + PAGE + PAGE - 1) / PAGE, &ibufs_phys))) {
    unsigned int * ibdl = (unsigned int *)(ibufs + NIBUF * BUF_BYTES);
    for (i = 0; i < NIBUF; i++) {
      unsigned long long a = ibufs_phys + (unsigned long)i * BUF_BYTES;
      ibdl[4 * i] = (unsigned int)a;
      ibdl[4 * i + 1] = (unsigned int)(a >> 32);
      ibdl[4 * i + 2] = BUF_BYTES;
      ibdl[4 * i + 3] = 0;
    }
    sdi = 0x80;                                 /* the first input stream */
    in_set(in_now);
  } else if (nins) {
    mynos_log("soundd: HD Audio: %s: no recording\n", iss ? "no DMA memory for the input" : "the controller has no input stream");
    nins = 0;
  }
  hda_tick();
  return 1;
}

/* a stream descriptor: stopped, reset, set up (a list of nbuf buffers of
   BUF_BYTES at list, its tag), run */
static void sd_run(int s, unsigned long list, int nbuf, int tag)
{
  int i;
  w8(s, r8(s) & ~2u);                           /* stopped first: RUN 0, read back 0 */
  for (i = 0; i < 100 && (r8(s) & 2); i++) mynos_sleep(100);
  w8(s, r8(s) | 1);                             /* SRST */
  for (i = 0; i < 100 && !(r8(s) & 1); i++) mynos_sleep(100);
  w8(s, r8(s) & ~1u);
  for (i = 0; i < 100 && (r8(s) & 1); i++) mynos_sleep(100);
  w32(s, (r32(s) & ~0xF00000u) | (unsigned int)tag << 20);   /* the stream's tag (a 32-bit write, as Linux) */
  w32(s + 0x08, (unsigned int)(nbuf * BUF_BYTES));   /* CBL */
  w16(s + 0x0C, (unsigned int)(nbuf - 1));      /* LVI */
  w16(s + 0x12, FORMAT);
  w32(s + 0x18, (unsigned int)list);
  w32(s + 0x1C, (unsigned int)((unsigned long long)list >> 32));
  w8(s + 3, 0x1C);                              /* (its status bits cleared) */
  w32(0x38, r32(0x38) & ~(1u << (s - 0x80) / 0x20));   /* SSYNC: ours not held */
  __sync_synchronize();
  w8(s, r8(s) | 2);                             /* RUN */
}

/* the output stream: run for ever */
static void stream_start(void) { sd_run(sd, bufs_phys + NBUF * BUF_BYTES, NBUF, STREAM_TAG); }

/* ---- recording ---- */

int hda_has_input(void) { return sdi >= 0 && nins > 0; }

/* the input converter on the input stream, the stream run */
static int rec_start(void)
{
  if (!hda_has_input()) return -1;
  in_set(in_now);
  verb(adc, 0x2, FORMAT);
  verb(adc, 0x706, IN_TAG << 4);
  memset(ibufs, 0, NIBUF * BUF_BYTES);
  __sync_synchronize();
  in_next = 0; in_peak = 0; in_says = 0; in_taken = 0; in_gap = 0; in_looked = ms();
  in_total = 0; in_gap_all = 0; in_began = in_looked;
  sd_run(sdi, ibufs_phys + NIBUF * BUF_BYTES, NIBUF, IN_TAG);
  in_running = 1;
  return 0;
}

int hda_rec_start(void) { int v; pthread_mutex_lock(&hlock); v = rec_start(); pthread_mutex_unlock(&hlock); return v; }

int hda_rec_stop(void)
{
  int i;
  pthread_mutex_lock(&hlock);
  if (in_running) {
    in_running = 0;
    w8(sdi, r8(sdi) & ~2u);
    for (i = 0; i < 100 && (r8(sdi) & 2); i++) mynos_sleep(100);
    verb(adc, 0x706, 0);                        /* (the converter on no stream) */
    {
      long d = ms() - in_began;
      mynos_log("soundd: HD Audio: the recording stopped: %d buffers taken in %ld ms (%ld in that time), looked at %ld ms apart at most\n",
                in_total, d, d * 44100 / 1000 / HDA_FRAMES, in_gap_all);
    }
  }
  pthread_mutex_unlock(&hlock);
  return 0;
}

/* the next buffer the controller has filled, or -1. Its position counts
   what came over the link, some of which may still be in the stream's
   FIFO: the buffer it has just left is taken once the position is past
   the FIFO's size into the next one */
int hda_recorded(void)
{
  unsigned int pos, fifo;
  int h, b, i;
  const short * s;
  if (!in_running) return -1;
  {
    long t = ms();
    if (t - in_looked > in_gap) in_gap = t - in_looked;
    if (t - in_looked > in_gap_all) in_gap_all = t - in_looked;
    in_looked = t;
  }
  pos = r32(sdi + 0x04);
  if (pos >= NIBUF * BUF_BYTES) return -1;
  h = (int)(pos / BUF_BYTES);
  if (h == in_next) return -1;
  fifo = r16(sdi + 0x10) + 64;
  if (h == (in_next + 1) % NIBUF && pos % BUF_BYTES < fifo) return -1;
  b = in_next;
  in_next = (in_next + 1) % NIBUF;
  in_taken++;
  in_total++;
  __sync_synchronize();
  s = (const short *)(ibufs + (unsigned long)b * BUF_BYTES);
  for (i = 0; i < HDA_FRAMES * 2; i += 3) { int v = s[i] < 0 ? -s[i] : s[i]; if (v > in_peak) in_peak = v; }
  return b;
}

const short * hda_rec_buffer(int b) { return (const short *)(ibufs + (unsigned long)b * BUF_BYTES); }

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
  if (sdi >= 0)
    mynos_log("soundd:   input stream: CTL %06x STS %02x LPIB %u, %s; pin %02x control %02x, ADC %02x stream %02x\n", r32(sdi) & 0xFFFFFF, r8(sdi + 3),
              r32(sdi + 4), in_running ? "recording" : "stopped", ins[in_now].p.node[ins[in_now].p.n - 1],
              verb(ins[in_now].p.node[ins[in_now].p.n - 1], 0xF07, 0) & 0xFF, adc, verb(adc, 0xF06, 0) & 0xFF);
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

/* a microphone jack's presence, every half second: plugged in, the
   recording from it; else from the built-in microphone (the codec's
   path switched, the stream goes on) */
static void mic_jack(void)
{
  int i, j = -1, b = -1, now;
  unsigned int pin;
  for (i = 0; i < nins; i++) { if (ins[i].jack && j < 0) j = i; if (!ins[i].jack && b < 0) b = i; }
  if (j < 0 || b < 0) return;
  pin = (unsigned int)ins[j].p.node[ins[j].p.n - 1];
  if (widget((int)pin)->pincaps & 2) verb((int)pin, 0x709, 0);
  now = (verb((int)pin, 0xF09, 0) >> 31) & 1;
  if (now == mic_was) return;
  mic_was = now;
  in_now = now ? j : b;
  in_set(in_now);
  mynos_log("soundd: microphone jack %s\n", now ? "plugged in: recording from it" : "out: the built-in microphone");
}

static void tick(void);
void hda_tick(void) { pthread_mutex_lock(&hlock); tick(); pthread_mutex_unlock(&hlock); }

static void tick(void)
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
    if (in_running) { in_running = 0; if (rec_start() < 0) mynos_log("soundd: HD Audio: the recording not started again\n"); }
  }
  if (in_running && ticks % 500 == 1 && in_says++ > 0) {   /* (every 5 s while it records: how loud) */
    mynos_log("soundd: HD Audio: sound in from pin %02x in the last 5 s, peak %d; %d buffers taken, looked at %ld ms apart at most\n",
              ins[in_now].p.node[ins[in_now].p.n - 1], in_peak, in_taken, in_gap);
    in_peak = 0; in_taken = 0; in_gap = 0;
  }
  if (verbs_unanswered && ticks % 500 == 1) {   /* (every 5 s: verbs the codec did not answer) */
    mynos_log("soundd: HD Audio: %u verbs unanswered in the last 5 s\n", verbs_unanswered);
    verbs_unanswered = 0;
  }
  mic_jack();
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
int hda_has_input(void) { return 0; }
int hda_rec_start(void) { return -1; }
int hda_rec_stop(void) { return 0; }
int hda_recorded(void) { return -1; }
const short * hda_rec_buffer(int b) { (void)b; return NULL; }
#endif
