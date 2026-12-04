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
 * The virtio sound card (virtio 1.2, 5.14): queue 0 carries control
 * requests (a request the card reads, its answer the card writes), queue
 * 1 the card's events, queue 2 the samples played (txq), queue 3 those
 * recorded (not used). soundd asks for the first output stream that
 * takes 44100 Hz, 16-bit, stereo (PCM_INFO), sets it to VSND_PERIODS
 * periods of VSND_FRAMES (SET_PARAMS), prepares it, and plays: each
 * period is a txq request (the stream's number, the samples; the card
 * writes a status), given back once the card has played it, then filled
 * again and offered. START and STOP when sound begins and after a long
 * silence (soundd.c). Control requests are synchronous: soundd's lock
 * is held around them.
 */

#include <string.h>
#include <stdio.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include "vsnd.h"

/* requests and answers (5.14.6) */
#define R_PCM_INFO       0x0100
#define R_PCM_SET_PARAMS 0x0101
#define R_PCM_PREPARE    0x0102
#define R_PCM_START      0x0104
#define R_PCM_STOP       0x0105
#define S_OK             0x8000

#define DIR_OUTPUT  0
#define FMT_S16     5
#define RATE_44100  6
#define INFO_SIZE   32                  /* struct virtio_snd_pcm_info */
#define MAXSTREAMS  16

#define PERIOD_BYTES (VSND_FRAMES * 4)

static virtio_dev_t dev;
static virtq_t ctlq, evq, txq;
static unsigned char * ctl;             /* a request at 0, its answer at 2048 */
static unsigned long ctl_phys;
static unsigned char * per;             /* the periods: samples at p * 8192,
                                           the request's header at + 4096,
                                           its status at + 4096 + 64 */
static unsigned long per_phys;
static unsigned char * ev;              /* the event buffers, 16 bytes each */
static unsigned long ev_phys;
static int stream_id;
static int period_of[256];              /* a txq request's period */
static int ev_of[256];

static void put32(unsigned char * p, unsigned int v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }
static unsigned int get32(const unsigned char * p) { return p[0] | p[1] << 8 | p[2] << 16 | (unsigned int)p[3] << 24; }
static unsigned long long get64(const unsigned char * p) { return get32(p) | (unsigned long long)get32(p + 4) << 32; }

/* a control request of [len] bytes (in ctl), its answer of [alen] bytes
   (at ctl + 2048): the answer's status, or -1 if the card did not answer */
static int control(unsigned int len, unsigned int alen)
{
  virtq_buf_t b[2];
  int id, n;
  b[0].phys = ctl_phys; b[0].len = len; b[0].write = 0;
  b[1].phys = ctl_phys + 2048; b[1].len = alen; b[1].write = 1;
  memset(ctl + 2048, 0, alen);
  if ((id = virtq_add(&ctlq, b, 2)) < 0) return -1;
  virtq_kick(&ctlq);
  for (n = 0; n < 2000; n++) {                    /* (2 s at most) */
    if (virtq_get(&ctlq, NULL) == id) return (int)get32(ctl + 2048);
    mynos_sleep(1000);
  }
  return -1;
}

static int pcm_simple(unsigned int code)
{
  put32(ctl, code);
  put32(ctl + 4, (unsigned int)stream_id);
  return control(8, 4) == S_OK ? 0 : -1;
}

static void offer_event(int e)
{
  virtq_buf_t b = { ev_phys + 16 * e, 16, 1 };
  int id = virtq_add(&evq, &b, 1);
  if (id >= 0) ev_of[id] = e;
}

int vsnd_open(char * what, int len, int * irq)
{
  unsigned int streams, i;
  int st;
  if (virtio_find(VIRTIO_SOUND, 0, &dev) < 0) return 0;
  if (virtio_start(&dev, 0) < 0 ||
      virtq_setup(&dev, 0, 16, &ctlq) < 0 ||
      virtq_setup(&dev, 1, 16, &evq) < 0 ||
      virtq_setup(&dev, 2, 16, &txq) < 0)
    return -1;
  ctl = virtio_dma(1, &ctl_phys);
  per = virtio_dma(2 * VSND_PERIODS, &per_phys);
  ev = virtio_dma(1, &ev_phys);
  if (!ctl || !per || !ev) return -1;
  for (i = 0; i < 8; i++) offer_event((int)i);
  virtio_ready(&dev);
  virtq_kick(&evq);
  /* its output streams: the first that plays 44100 Hz, 16-bit, stereo */
  streams = virtio_config32(&dev, 4);
  if (streams > MAXSTREAMS) streams = MAXSTREAMS;
  put32(ctl, R_PCM_INFO);
  put32(ctl + 4, 0);
  put32(ctl + 8, streams);
  put32(ctl + 12, INFO_SIZE);
  if (streams == 0 || control(16, 4 + streams * INFO_SIZE) != S_OK) return -1;
  for (stream_id = -1, i = 0; i < streams && stream_id < 0; i++) {
    const unsigned char * in = ctl + 2048 + 4 + i * INFO_SIZE;
    if (in[24] == DIR_OUTPUT && (get64(in + 8) >> FMT_S16 & 1) && (get64(in + 16) >> RATE_44100 & 1)
        && in[25] <= 2 && in[26] >= 2)
      stream_id = (int)i;
  }
  if (stream_id < 0) return -1;
  /* its periods (buffer_bytes, period_bytes, features, channels, format,
     rate), then prepared */
  memset(ctl, 0, 24);
  put32(ctl, R_PCM_SET_PARAMS);
  put32(ctl + 4, (unsigned int)stream_id);
  put32(ctl + 8, VSND_PERIODS * PERIOD_BYTES);
  put32(ctl + 12, PERIOD_BYTES);
  ctl[20] = 2; ctl[21] = FMT_S16; ctl[22] = RATE_44100;
  if ((st = control(24, 4)) != S_OK || pcm_simple(R_PCM_PREPARE) < 0) return -1;
  for (i = 0; i < VSND_PERIODS; i++) put32(per + i * 8192 + 4096, (unsigned int)stream_id);
  snprintf(what, len, "virtio sound (stream %d of %u)", stream_id, streams);
  *irq = dev.irq;
  return 1;
}

int vsnd_start(void) { return pcm_simple(R_PCM_START); }
int vsnd_stop(void) { return pcm_simple(R_PCM_STOP); }

short * vsnd_period(int p) { return (short *)(per + p * 8192); }

void vsnd_offer(int p)
{
  virtq_buf_t b[3];
  int id;
  b[0].phys = per_phys + p * 8192 + 4096; b[0].len = 4; b[0].write = 0;       /* the stream */
  b[1].phys = per_phys + p * 8192; b[1].len = PERIOD_BYTES; b[1].write = 0;   /* the samples */
  b[2].phys = per_phys + p * 8192 + 4096 + 64; b[2].len = 8; b[2].write = 1;  /* its status */
  if ((id = virtq_add(&txq, b, 3)) < 0) return;
  period_of[id] = p;
  virtq_kick(&txq);
}

int vsnd_played(void)
{
  int id = virtq_get(&txq, NULL);
  return id < 0 ? -1 : period_of[id];
}

void vsnd_ack(void)
{
  int id;
  virtio_isr(&dev);
  /* the card's events (a period elapsed, an underrun): seen, offered again */
  while ((id = virtq_get(&evq, NULL)) >= 0) offer_event(ev_of[id]);
  virtq_kick(&evq);
  mynos_enableIrq(dev.irq);
}
