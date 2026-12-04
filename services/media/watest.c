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
 * watest: webaudio.c's graphs rendered and checked against what they
 * must give, without mediad (wa_call directly, as webaudio/1 calls it):
 * a DelayNode in a cycle, the ConvolverNode against a direct
 * convolution, the WaveShaperNode oversampled, decodeAudioData keeping
 * a file's six channels, a ScriptProcessorNode's script (as jsd runs
 * it: its buffers taken, its output put back). On the host (make watest) and in MyNOS (lane
 * g: obj/watest). Prints "watest: all N checks passed", or what failed.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include "webaudio.h"

static struct wa_out o;
static int checks, failed;

static const double * call(const char * op, int nn, const double * n, int nb, const char * const * b, const unsigned int * bl)
{
  struct wa_args a;
  a.nn = nn; a.nb = nb; a.n = n; a.b = b; a.blen = bl;
  wa_out_free(&o);
  memset(&o, 0, sizeof o);
  if (wa_call(1, 1, op, &a, &o) < 0) {
    printf("watest: %s: %s\n", op, o.error);
    exit(1);
  }
  return o.n;
}

static const double * C1(const char * op, double a) { double n[1]; n[0] = a; return call(op, 1, n, 0, NULL, NULL); }
static const double * C2(const char * op, double a, double b) { double n[2]; n[0] = a; n[1] = b; return call(op, 2, n, 0, NULL, NULL); }
static const double * C3(const char * op, double a, double b, double c) { double n[3]; n[0] = a; n[1] = b; n[2] = c; return call(op, 3, n, 0, NULL, NULL); }
static const double * C4(const char * op, double a, double b, double c, double d)
{
  double n[4]; n[0] = a; n[1] = b; n[2] = c; n[3] = d;
  return call(op, 4, n, 0, NULL, NULL);
}

/* a buffer of len frames of ch channels, its channel 0 these samples */
static double buffer(int ch, long len, double rate, const float * x)
{
  double id = C3("buffer.new", ch, (double)len, rate)[0], n[3];
  const char * b[1];
  unsigned int bl[1];
  n[0] = id; n[1] = 0; n[2] = 0;
  b[0] = (const char *)x; bl[0] = (unsigned int)(len * sizeof (float));
  call("buffer.write", 3, n, 1, b, bl);
  return id;
}

/* an offline context's rendering, channel ch: malloc'd */
static float * rendered(double ctx, int ch, long len)
{
  double out = C2("ctx.render", ctx, -1)[1];
  float * y = malloc((size_t)len * sizeof (float));
  if (!y) exit(1);
  C4("buffer.read", out, ch, 0, (double)len);
  memcpy(y, o.b[0], (size_t)len * sizeof (float));
  return y;
}

static void check(int ok, const char * what, double got)
{
  checks++;
  if (!ok) { failed++; printf("watest: FAIL %s (%g)\n", what, got); }
}

enum { K_GAIN = 1, K_BUFSRC = 2, K_OSC = 3, K_DELAY = 6, K_WAVESHAPER = 10, K_CONVOLVER = 17, K_SCRIPT = 18 };

/* 1.18: a delay in a cycle is a quantum at least (WPT's
   delay-time-clamping): an impulse fed back each 128 frames */
static void delay_cycle(void)
{
  enum { RATE = 48000, LEN = 512 };
  const double * r = C3("ctx.new", RATE, 1, LEN);
  double ctx = r[0], dest = r[1], src, dl, fb, b;
  float one = 1, * y;
  int i, bad = 0;
  b = buffer(1, 1, RATE, &one);
  src = C3("node.new", ctx, K_BUFSRC, 0)[0];
  dl = C3("node.new", ctx, K_DELAY, 1)[0];
  fb = C3("node.new", ctx, K_GAIN, 0)[0];
  C3("node.set", src, 7, b);
  C3("param.base", dl, 0, 64.0 / RATE);
  C4("connect", src, 0, fb, 0);
  C4("connect", fb, 0, dl, 0);
  C4("connect", dl, 0, fb, 0);
  C4("connect", fb, 0, dest, 0);
  C4("start", src, 0, 0, -1);
  y = rendered(ctx, 0, LEN);
  for (i = 0; i < LEN; i++) if (y[i] != (i % 128 == 0 ? 1 : 0)) bad++;
  check(bad == 0, "a delay in a cycle: an impulse each quantum (frames wrong)", bad);
  free(y);
}

/* 1.19: the convolver's output, a direct convolution's */
static void convolver(void)
{
  enum { RATE = 8192, LEN = 1024, HL = 300 };
  static float x[LEN], h[HL];
  const double * r = C3("ctx.new", RATE, 1, LEN);
  double ctx = r[0], dest = r[1], src, cv, err = 0;
  float * y;
  int i, k;
  for (i = 0; i < LEN; i++) x[i] = (float)(sin(i * 0.37) + 0.3 * cos(i * 1.9));
  for (i = 0; i < HL; i++) h[i] = (float)(exp(-i / 60.0) * sin(i * 0.2));
  src = C3("node.new", ctx, K_BUFSRC, 0)[0];
  cv = C3("node.new", ctx, K_CONVOLVER, 0)[0];
  C3("node.set", src, 7, buffer(1, LEN, RATE, x));
  C3("node.set", cv, 16, 0);                       /* (not normalized) */
  C3("node.set", cv, 7, buffer(1, HL, RATE, h));
  C4("connect", src, 0, cv, 0);
  C4("connect", cv, 0, dest, 0);
  C4("start", src, 0, 0, -1);
  y = rendered(ctx, 0, LEN);
  for (i = 0; i < LEN; i++) {
    double s = 0;
    for (k = 0; k < HL && k <= i; k++) s += (double)x[i - k] * h[k];
    if (fabs(y[i] - s) > err) err = fabs(y[i] - s);
  }
  check(err < 1e-6, "the convolver: a direct convolution's output (max error)", err);
  free(y);
}

/* 1.32: oversampled through an identity curve, a sine comes out the
   same, 24 frames later (the filters' latency) */
static void oversampled(int L)
{
  enum { RATE = 44100, LEN = 2048 };
  const double * r = C3("ctx.new", RATE, 1, LEN);
  double ctx = r[0], dest = r[1], osc, ws, n[1], err = 0;
  float curve[2] = { -1, 1 }, * y;
  const char * b[1];
  unsigned int bl[1];
  char what[80];
  int i;
  osc = C3("node.new", ctx, K_OSC, 0)[0];
  ws = C3("node.new", ctx, K_WAVESHAPER, 0)[0];
  C3("param.base", osc, 0, 1000);
  n[0] = ws; b[0] = (const char *)curve; bl[0] = sizeof curve;
  call("node.curve", 1, n, 1, b, bl);
  C3("node.set", ws, 17, L);
  C4("connect", osc, 0, ws, 0);
  C4("connect", ws, 0, dest, 0);
  C4("start", osc, 0, 0, -1);
  y = rendered(ctx, 0, LEN);
  for (i = 100; i < LEN; i++) {
    double e = fabs(y[i] - sin(2 * M_PI * 1000.0 * (i - 24) / RATE));
    if (e > err) err = e;
  }
  snprintf(what, sizeof what, "the wave shaper at %dx: the sine 24 frames later (max error)", L);
  check(err < 1e-4, what, err);
  free(y);
}

/* 1.1.8: a 5.1 WAV decoded into six channels, each its own */
static void put16(unsigned char * p, unsigned v) { p[0] = v & 255; p[1] = (v >> 8) & 255; }
static void put32(unsigned char * p, unsigned long v) { put16(p, v & 65535); put16(p + 2, (v >> 16) & 65535); }

static void six_channels(void)
{
  enum { RATE = 8000, FRAMES = 400, CH = 6 };
  static unsigned char wav[44 + FRAMES * CH * 2];
  const char * b[1];
  unsigned int bl[1];
  double n[1], id;
  int c, i, bad = 0;
  memcpy(wav, "RIFF", 4); put32(wav + 4, sizeof wav - 8); memcpy(wav + 8, "WAVEfmt ", 8);
  put32(wav + 16, 16); put16(wav + 20, 1); put16(wav + 22, CH); put32(wav + 24, RATE);
  put32(wav + 28, RATE * CH * 2); put16(wav + 32, CH * 2); put16(wav + 34, 16);
  memcpy(wav + 36, "data", 4); put32(wav + 40, FRAMES * CH * 2);
  for (i = 0; i < FRAMES; i++)
    for (c = 0; c < CH; c++) put16(wav + 44 + (i * CH + c) * 2, (unsigned)(short)(1000 * (c + 1)) & 65535);
  n[0] = RATE; b[0] = (const char *)wav; bl[0] = sizeof wav;
  id = call("decode", 1, n, 1, b, bl)[0];
  check((int)C1("buffer.info", id)[0] == CH, "decodeAudioData: a 5.1 WAV's six channels (channels)", C1("buffer.info", id)[0]);
  for (c = 0; c < CH; c++) {
    const float * x;
    C4("buffer.read", id, c, 0, FRAMES);
    x = (const float *)o.b[0];
    for (i = 0; i < FRAMES; i++) if (fabs(x[i] - 1000.0 * (c + 1) / 32768) > 1e-6) bad++;
  }
  check(bad == 0, "decodeAudioData: each channel its own samples (wrong)", bad);
}

/* 1.29: a script processor adding 1 to its input (WPT's
   simple-input-output): its output two buffers later; an offline
   rendering stopping at each buffer for the script */
static void script(void)
{
  enum { RATE = 48000, LEN = 8192, B = 512 };
  const double * r = C3("ctx.new", RATE, 1, LEN);
  double ctx = r[0], dest = r[1], osc, sp, at = 0;
  static float in[LEN], y[LEN];
  int i, events = 0, bad = 0, late = 0;
  osc = C3("node.new", ctx, K_OSC, 0)[0];
  sp = C3("node.new", ctx, K_SCRIPT, B)[0];
  C3("node.set", sp, 18, 1 * 64 + 1);
  C3("node.set", sp, 19, 1);
  C4("connect", osc, 0, sp, 0);
  C4("connect", sp, 0, dest, 0);
  C4("start", osc, 0, 0, -1);
  for (;;) {
    double frame, out;
    r = C2("ctx.render", ctx, -1);
    frame = r[0]; out = r[1];
    for (;;) {
      double n[2], f, node;
      float ob[B];
      const char * b[1];
      unsigned int bl[1];
      r = C1("script.take", ctx);
      if (o.nn == 0) break;
      node = r[0]; f = r[1];
      if (node != sp || r[2] != 1 || r[3] != B || f != at + 2 * B) late++;
      for (i = 0; i < B; i++) { float x; memcpy(&x, o.b[0] + 4 * i, 4); ob[i] = x + 1; if (at + i < LEN) in[(int)at + i] = x; }
      at += B;
      events++;
      n[0] = sp; n[1] = f; b[0] = (const char *)ob; bl[0] = sizeof ob;
      call("script.put", 2, n, 1, b, bl);
    }
    if (out) {
      C4("buffer.read", out, 0, 0, LEN);
      memcpy(y, o.b[0], sizeof y);
      break;
    }
    if (frame >= LEN) break;
  }
  for (i = 0; i < LEN; i++) {
    volatile float e = i < 2 * B ? 0 : in[i - 2 * B] + 1;     /* (a float: the i386's x87 rounds it) */
    if (y[i] != e) bad++;
  }
  check(events == LEN / B && late == 0, "a script processor: an event a buffer, in order (events)", events);
  check(bad == 0, "a script processor: its script's output two buffers later (frames wrong)", bad);
}

int main(void)
{
  delay_cycle();
  convolver();
  oversampled(2);
  oversampled(4);
  six_channels();
  script();
  wa_out_free(&o);
  if (failed) { printf("watest: %d of %d checks failed\n", failed, checks); return 1; }
  printf("watest: all %d checks passed\n", checks);
  return 0;
}
