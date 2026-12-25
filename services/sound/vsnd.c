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
 * recorded (rxq). soundd asks for the first output stream that
 * takes 44100 Hz, 16-bit, stereo (PCM_INFO), sets it to VSND_PERIODS
 * periods of VSND_FRAMES (SET_PARAMS), prepares it, and plays: each
 * period is a txq request (the stream's number, the samples; the card
 * writes a status), given back once the card has played it, then filled
 * again and offered. START and STOP when sound begins and after a long
 * silence (soundd.c). Control requests are synchronous: soundd's lock
 * is held around them.
 *
 * Recording: the first input stream of the same kind, if the card has
 * one (QEMU's: with streams=2, MIC=1 in run-qemu.sh), set up and prepared
 * as the output is; its periods are offered on the rxq (the card writes
 * the samples, then a status), and START and STOP begin and end it.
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
#define R_PCM_RELEASE    0x0103
#define R_PCM_START      0x0104
#define R_PCM_STOP       0x0105
#define S_OK             0x8000

#define DIR_OUTPUT  0
#define DIR_INPUT   1
#define FMT_S16     5
#define RATE_44100  6
#define INFO_SIZE   32                  /* struct virtio_snd_pcm_info */
#define MAXSTREAMS  16

/* the periods now: VSND_FRAMES and VSND_PERIODS, or a duplex stream's
   (vsnd_set_period: sound.md's 9) */
static unsigned int period_bytes = VSND_FRAMES * 4, periods = VSND_PERIODS;
static int tx_flight, rx_flight;        /* requests with the card */
#define PERIOD_BYTES period_bytes

static virtio_dev_t dev;
static virtq_t ctlq, evq, txq, rxq;
static unsigned char * ctl;             /* a request at 0, its answer at 2048 */
static unsigned long ctl_phys;
static unsigned char * per;             /* the periods: samples at p * 8192,
                                           the request's header at + 4096,
                                           its status at + 4096 + 64 */
static unsigned long per_phys;
static unsigned char * ev;              /* the event buffers, 16 bytes each */
static unsigned long ev_phys;
static int stream_id, in_id = -1;       /* the output's; the input's, or -1 */
static int period_of[256];              /* a txq request's period */
static unsigned char * rec;             /* the input's periods, laid out as per's */
static unsigned long rec_phys;
static int rec_of[256];                 /* an rxq request's period */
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

static int pcm_simple(unsigned int code, int id)
{
  put32(ctl, code);
  put32(ctl + 4, (unsigned int)id);
  return control(8, 4) == S_OK ? 0 : -1;
}

/* a stream's periods (buffer_bytes, period_bytes, features, channels,
   format, rate), then prepared: 0, or -1 */
static int pcm_setup(int id)
{
  memset(ctl, 0, 24);
  put32(ctl, R_PCM_SET_PARAMS);
  put32(ctl + 4, (unsigned int)id);
  put32(ctl + 8, periods * PERIOD_BYTES);
  put32(ctl + 12, PERIOD_BYTES);
  ctl[20] = 2; ctl[21] = FMT_S16; ctl[22] = RATE_44100;
  return control(24, 4) == S_OK ? pcm_simple(R_PCM_PREPARE, id) : -1;
}

/* the first of the card's [n] streams (PCM_INFO's answer) of a direction
   that takes 44100 Hz, 16-bit, stereo, or -1 */
static int find_stream(unsigned int n, int dir)
{
  unsigned int i;
  for (i = 0; i < n; i++) {
    const unsigned char * in = ctl + 2048 + 4 + i * INFO_SIZE;
    if (in[24] == dir && (get64(in + 8) >> FMT_S16 & 1) && (get64(in + 16) >> RATE_44100 & 1)
        && in[25] <= 2 && in[26] >= 2)
      return (int)i;
  }
  return -1;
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
  int input;
  if (virtio_find(VIRTIO_SOUND, 0, &dev) < 0) return 0;
  if (virtio_start(&dev, 0) < 0 ||
      virtq_setup(&dev, 0, 16, &ctlq) < 0 ||
      virtq_setup(&dev, 1, 16, &evq) < 0 ||
      virtq_setup(&dev, 2, 16, &txq) < 0 ||
      virtq_setup(&dev, 3, 16, &rxq) < 0)
    return -1;
  ctl = virtio_dma(1, &ctl_phys);
  per = virtio_dma(2 * VSND_PERIODS, &per_phys);
  ev = virtio_dma(1, &ev_phys);
  if (!ctl || !per || !ev) return -1;
  for (i = 0; i < 8; i++) offer_event((int)i);
  virtio_ready(&dev);
  virtq_kick(&evq);
  /* its streams: an output, and an input if it has one */
  streams = virtio_config32(&dev, 4);
  if (streams > MAXSTREAMS) streams = MAXSTREAMS;
  put32(ctl, R_PCM_INFO);
  put32(ctl + 4, 0);
  put32(ctl + 8, streams);
  put32(ctl + 12, INFO_SIZE);
  if (streams == 0 || control(16, 4 + streams * INFO_SIZE) != S_OK) return -1;
  stream_id = find_stream(streams, DIR_OUTPUT);
  input = find_stream(streams, DIR_INPUT);
  if (stream_id < 0 || pcm_setup(stream_id) < 0) return -1;
  for (i = 0; i < VSND_PERIODS; i++) put32(per + i * 8192 + 4096, (unsigned int)stream_id);
  /* (an input that refuses: the card plays all the same) */
  if (input >= 0 && pcm_setup(input) == 0 && (rec = virtio_dma(2 * VSND_PERIODS, &rec_phys))) {
    in_id = input;
    for (i = 0; i < VSND_PERIODS; i++) put32(rec + i * 8192 + 4096, (unsigned int)in_id);
  }
  snprintf(what, len, "virtio sound (stream %d of %u%s)", stream_id, streams, in_id >= 0 ? ", a microphone" : "");
  *irq = dev.irq;
  return 1;
}

int vsnd_start(void) { return pcm_simple(R_PCM_START, stream_id); }
int vsnd_stop(void) { return pcm_simple(R_PCM_STOP, stream_id); }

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
  tx_flight++;
  virtq_kick(&txq);
}

int vsnd_played(void)
{
  int id = virtq_get(&txq, NULL);
  if (id < 0) return -1;
  tx_flight--;
  return period_of[id];
}

int vsnd_has_input(void) { return in_id >= 0; }
int vsnd_rec_start(void) { return in_id < 0 ? -1 : pcm_simple(R_PCM_START, in_id); }
int vsnd_rec_stop(void) { return in_id < 0 ? -1 : pcm_simple(R_PCM_STOP, in_id); }

const short * vsnd_rec_period(int p) { return (const short *)(rec + p * 8192); }

void vsnd_rec_offer(int p)
{
  virtq_buf_t b[3];
  int id;
  b[0].phys = rec_phys + p * 8192 + 4096; b[0].len = 4; b[0].write = 0;       /* the stream */
  b[1].phys = rec_phys + p * 8192; b[1].len = PERIOD_BYTES; b[1].write = 1;   /* the samples */
  b[2].phys = rec_phys + p * 8192 + 4096 + 64; b[2].len = 8; b[2].write = 1;  /* its status */
  if ((id = virtq_add(&rxq, b, 3)) < 0) return;
  rec_of[id] = p;
  rx_flight++;
  virtq_kick(&rxq);
}

int vsnd_recorded(int * frames)
{
  unsigned int len = 0;
  int id = in_id < 0 ? -1 : virtq_get(&rxq, &len), p;
  if (id < 0) return -1;
  rx_flight--;
  p = rec_of[id];
  /* (what the card wrote: the samples and the status) */
  *frames = get32(rec + p * 8192 + 4096 + 64) != S_OK || len < 8 ? 0 : (int)((len - 8) / 4);
  if (*frames > (int)(period_bytes / 4)) *frames = (int)(period_bytes / 4);
  return p;
}

/* both streams set to [n] periods of [frames] (a duplex stream's, or back
   to VSND_FRAMES, VSND_PERIODS): stopped, released (the card gives back
   every request, waited for and dropped), set, prepared; the caller offers
   all periods again. 0, or -1 */
int vsnd_set_period(int frames, int n)
{
  int k, ok;
  if (frames < 32 || frames > 2048 || n < 2 || n > VSND_PERIODS) return -1;
  pcm_simple(R_PCM_STOP, stream_id);
  if (in_id >= 0) pcm_simple(R_PCM_STOP, in_id);
  pcm_simple(R_PCM_RELEASE, stream_id);
  if (in_id >= 0) pcm_simple(R_PCM_RELEASE, in_id);
  for (k = 0; k < 1000 && (tx_flight > 0 || rx_flight > 0); k++) {
    int f;
    while (vsnd_played() >= 0) ;
    while (in_id >= 0 && vsnd_recorded(&f) >= 0) ;
    if (tx_flight > 0 || rx_flight > 0) mynos_sleep(1000);
  }
  tx_flight = rx_flight = 0;
  period_bytes = (unsigned int)frames * 4;
  periods = (unsigned int)n;
  ok = pcm_setup(stream_id);
  if (in_id >= 0 && pcm_setup(in_id) < 0) ok = -1;
  return ok;
}

int vsnd_frames(void) { return (int)(period_bytes / 4); }
int vsnd_nperiods(void) { return (int)periods; }

void vsnd_ack(void)
{
  int id;
  virtio_isr(&dev);
  /* the card's events (a period elapsed, an underrun): seen, offered again */
  while ((id = virtq_get(&evq, NULL)) >= 0) offer_event(ev_of[id]);
  virtq_kick(&evq);
  mynos_enableIrq(dev.irq);
}
