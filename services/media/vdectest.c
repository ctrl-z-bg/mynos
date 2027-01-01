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
 * vdectest: a decode/1 service for the tests (decode1.h; lane g): the
 * software decoder of mediad (openh264, vcodec.c) behind the protocol, so
 * that a machine without a hardware decoder (QEMU) proves decode/1's
 * client (vcodec.c: the session, the ring, NV12, the fallback to software
 * mid-stream) and decode1srv.c:
 *
 *   vdectest [--nv12] [--slots N] [--fail-after N] [--hang-after N]
 *            [--die-after N] [--refuse] [--once] [--for SECONDS]
 *
 * --nv12 gives NV12 pictures (else I420); --fail-after N answers an error
 * to the packets once N pictures are out, --hang-after N stops answering
 * then (and ends 5 s later), --die-after N ends at once then; --refuse
 * refuses every session; --once ends after its first session; --for
 * ends after that many seconds (60 by default: a test's never lingers).
 * A user's program: only that user's programs (mediatool) see it, not
 * mediad, a system service.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <unistd.h>
#include <mynos.h>
#include "media.h"
#include "vcodec.h"
#include "decode1.h"

static int nv12, slots = 4, fail_after = -1, hang_after = -1, die_after = -1, refuse, once, lifetime = 60;
static struct vdec * dec;
static int w, h, layout;
static long long out;

static void * ender(void * arg)
{
  mynos_sleep((unsigned long)(long)arg * 1000);
  mynos_log("vdectest: ended (its time)\n");
  exit(0);
  return NULL;
}

static void end_in(long ms)
{
  pthread_t t;
  if (pthread_create(&t, NULL, ender, (void *)ms) == 0) pthread_detach(t);
}

static const char * t_open(void * c, const struct d1_stream * s, size_t * slot_bytes, int * lay, int * n)
{
  const char * err = NULL;
  (void)c;
  if (refuse) return "refused, as asked (--refuse)";
  w = s->width > 0 ? s->width : 1920;
  h = s->height > 0 ? s->height : 1088;
  if (w > 4096 || h > 2304) return "too large";
  vcodec_hw(0);                                  /* (its own decoder: openh264, never decode/1) */
  if (!(dec = vdec_open(VCODEC_H264, NULL, 0, w, h, 1, 0, &err))) return err ? err : "no decoder";
  vdec_annexb(dec);
  layout = nv12 && (s->layouts & 1 << D1_NV12) ? D1_NV12 : D1_I420;
  *lay = layout;
  *slot_bytes = (size_t)w * h + 2 * (size_t)((w + 1) / 2) * ((h + 1) / 2) + 64;
  *n = slots;
  out = 0;
  return NULL;
}

/* the pictures decoded, into slots, in their order (openh264's) */
static void drain(void)
{
  struct vpicture pic;
  while (vdec_receive(dec, &pic)) {
    unsigned char * m;
    int slot = d1_take(&m), y, x, cw = (pic.width + 1) / 2, ch = (pic.height + 1) / 2;
    struct d1_picture p;
    if (slot < 0) { mynos_log("vdectest: no free slot: a picture dropped\n"); continue; }
    if ((size_t)pic.width * pic.height + 2 * (size_t)cw * ch > (size_t)w * h + 2 * (size_t)((w + 1) / 2) * ((h + 1) / 2)) {
      d1_put(slot);
      continue;
    }
    memset(&p, 0, sizeof p);
    p.slot = slot;
    p.pts = pic.pts;
    p.width = pic.width;
    p.height = pic.height;
    for (y = 0; y < pic.height; y++) memcpy(m + (size_t)y * pic.width, pic.plane[0] + (size_t)y * pic.stride[0], (size_t)pic.width);
    p.offset[0] = 0;
    p.pitch[0] = pic.width;
    p.offset[1] = (long)pic.width * pic.height;
    if (layout == D1_NV12) {
      unsigned char * uv = m + p.offset[1];
      for (y = 0; y < ch; y++)
        for (x = 0; x < cw; x++) {
          uv[(size_t)y * 2 * cw + 2 * x] = pic.plane[1][(size_t)y * pic.stride[1] + x];
          uv[(size_t)y * 2 * cw + 2 * x + 1] = pic.plane[2][(size_t)y * pic.stride[2] + x];
        }
      p.offset[2] = p.offset[1] + 1;
      p.pitch[1] = p.pitch[2] = 2 * cw;
    } else {
      p.offset[2] = p.offset[1] + (long)cw * ch;
      for (y = 0; y < ch; y++) {
        memcpy(m + p.offset[1] + (size_t)y * cw, pic.plane[1] + (size_t)y * pic.stride[1], (size_t)cw);
        memcpy(m + p.offset[2] + (size_t)y * cw, pic.plane[2] + (size_t)y * pic.stride[2], (size_t)cw);
      }
      p.pitch[1] = p.pitch[2] = cw;
    }
    d1_out(&p);
    out++;
  }
}

static const char * t_send(void * c, const uint8_t * au, size_t n, long long pts)
{
  const char * err = NULL;
  (void)c;
  if (die_after >= 0 && out >= die_after) { mynos_log("vdectest: gone, as asked (--die-after %d)\n", die_after); exit(1); }
  if (hang_after >= 0 && out >= hang_after) {
    mynos_log("vdectest: no more answers, as asked (--hang-after %d): its end in 5 s\n", hang_after);
    end_in(5000);
    for (;;) mynos_sleep(1000000);
  }
  if (fail_after >= 0 && out >= fail_after) return "a failure, as asked (--fail-after)";
  if (vdec_send(dec, au, n, pts, &err) < 0) return err ? err : "a packet not decoded";
  drain();
  return NULL;
}

static const char * t_flush(void * c) { (void)c; vdec_flush(dec); drain(); return NULL; }
static const char * t_reset(void * c) { (void)c; if (dec) vdec_reset(dec); return NULL; }

static void t_close(void * c)
{
  (void)c;
  vdec_close(dec);
  dec = NULL;
  if (once) end_in(300);                         /* (after close's answer) */
}

static int t_quit(void * c) { (void)c; return 0; }

int main(int argc, char ** argv)
{
  struct d1_backend be;
  int i;
  for (i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--nv12")) nv12 = 1;
    else if (!strcmp(argv[i], "--refuse")) refuse = 1;
    else if (!strcmp(argv[i], "--once")) once = 1;
    else if (i + 1 < argc && !strcmp(argv[i], "--slots")) slots = atoi(argv[++i]);
    else if (i + 1 < argc && !strcmp(argv[i], "--fail-after")) fail_after = atoi(argv[++i]);
    else if (i + 1 < argc && !strcmp(argv[i], "--hang-after")) hang_after = atoi(argv[++i]);
    else if (i + 1 < argc && !strcmp(argv[i], "--die-after")) die_after = atoi(argv[++i]);
    else if (i + 1 < argc && !strcmp(argv[i], "--for")) lifetime = atoi(argv[++i]);
    else {
      fprintf(stderr, "usage: vdectest [--nv12] [--slots N] [--fail-after N] [--hang-after N] [--die-after N] "
              "[--refuse] [--once] [--for SECONDS]\n");
      return 2;
    }
  }
  memset(&be, 0, sizeof be);
  be.name = "vdectest";
  be.codecs = "h264";
  be.max_width = 4096;
  be.max_height = 2304;
  be.profiles = D1_PROFILE_BASELINE | D1_PROFILE_MAIN | D1_PROFILE_HIGH;
  be.layouts = 1 << D1_I420 | 1 << D1_NV12;
  be.open = t_open;
  be.send = t_send;
  be.flush = t_flush;
  be.reset = t_reset;
  be.close = t_close;
  be.quit = t_quit;
  if (lifetime > 0) end_in((long)lifetime * 1000);
  return d1_serve(&be, NULL) < 0 ? 1 : 0;
}
