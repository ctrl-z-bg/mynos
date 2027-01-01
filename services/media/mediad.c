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
 * mediad: the media service (registered as "media", protocol media/1,
 * module Media on the OCaml side; doc/decisions/media.md). A program
 * opens a session for one media, feeds it the media's bytes as they come
 * (a file's, or a download's), and plays it: mediad finds its format,
 * decodes it (media.c and the reference decoders) and writes the sound to
 * a soundd stream of its own, through a ring shared with soundd
 * (mynos_sound.h). The program sends only the controls: play, pause,
 * volume. The time is the card's: soundd's count of the frames played.
 *
 * In C, a process of its own: media bytes come from servers, untrusted,
 * and decoding is per sample work (media.md, choice 1). A bad media fails
 * its session and nothing else.
 *
 * Two threads: requests (main), and the player, which every 20 ms tops
 * up the rings of the sessions that play, under one lock. And one for each
 * video, and for each encoding (encode.c), which does not take the lock.
 */

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>
#include <mynos_sound.h>
#include "media.h"
#include "webaudio.h"
#include "mse.h"
#include "vcodec.h"
#include "../rtc/rtc_vring.h"
#include "camera.h"
#include "encode.h"
#include "farsound.h"

#define SERVICE  "media"
#define PROTOCOL "media/1"
/* the Web Audio API's graph (webaudio.c), on the same service: one
   request, call (op:S, group:I, numbers:L<F>, blobs:L<S>) ->
   (numbers:L<F>, blobs:L<S>), as dom/1 has; its operations are
   webaudio.c's (wa_call), their blobs Float32 samples; the group the
   caller's (jsd's: a page's context, forgotten when it goes). For jsd's
   __audio */
#define WEBAUDIO "webaudio/1"
#define MSE "mse/1"
/* rtcd's rings (../rtc/rtc_ring.h), a call's sound: request kind 0, attach
   (token:F, then the ring, shared, on the same connection), 1 detach
   (token), 2 the microphone wanted (token); 3 and 4 a received video
   stream's ring (rtc_vring.h) attached, detached; 5 and 6 a ring for a
   call's video sent (mynos_camera.h's layout, camera.c fills it)
   attached, detached -> unit */
#define RTCRING "rtcring/1"

#define MAXSESSION 64
#define TICK_MS 20               /* the player's pace while something plays */

/* a session's state, as status says it */
#define S_IDLE    0              /* not played yet */
#define S_PLAYING 1
#define S_PAUSED  2
#define S_ENDED   3
#define S_FAILED  4
#define S_SEEKING 5              /* as status says it: a seek waits for bytes */

#define HIST (1 << 16)                   /* frames: more than the ring holds */
#define SPECTRUM_N 2048
#define SPECTRUM_BANDS 32

#define VP_POOLS  4
#define VP_BLOCKS 32
#define VP_HOLD   4                /* shown pictures held: displayd puts a list on
                                      the screen a frame later, asynchronously
                                      (with 2 held, VP9 flickered now and then
                                      on the Pi 500: libvpx reused one still
                                      on the screen) */

struct session {
  int used, id, owner;
  char hint[64];
  struct source src;
  struct media m;
  int state;
  int vol;                       /* 0 to 100 */
  int decoded_all;               /* the decoder is at the end */
  int k;                         /* frames averaged into one: above 96000 Hz,
                                    soundd's most, the media's rate / k */
  mynos_sound_ring ring;
  int ring_open;
  int silent;                    /* no card: the ring is a clock (below) */
  struct far_sound * far;        /* play_on: its sound on another sound service
                                    (farsound.h), not soundd's ring */
  long long clock_played;        /* its frames played until clock_since */
  long long clock_since;         /* when it went on (us), -1 paused */
  long long clock_written;
  int primed;                    /* the ring has held enough to start */
  long long written;             /* frames given to the ring */
  /* (Orpheus 4) the last frames given to the ring, mono, once a spectrum
     was asked: frame i of the ring at hist[i % HIST] */
  short * hist;
  long long base;                /* the media's frame at the ring's first (a
                                    seek's place), -1: from the next decoded */
  int seeking;                   /* a seek waits for its bytes (or the headers) */
  long long seek_ms;             /* its time */
  long long decode_us;           /* time spent decoding (the log's measure) */
  long long final_ms;            /* the time once ended */
  long long live_log_ms;         /* a live stream's: the time of its next
                                    line in the log (its bytes held) */
  struct wa_feed * feed;         /* routed into a Web Audio graph (a
                                    MediaElementAudioSourceNode): its sound
                                    there, not to soundd */
  int waiter;                    /* wait's channel, or -1 */
  /* its video (V1): the decoder and its thread (started by the first
     vring); the ring its owner shares (vring: the pictures' size and
     slots; vhdr its header, vpix its first slot's pixels); a ring sent
     while the thread converts a picture waits in vnew. vgen counts the
     seeks (the thread starts again from each); vended: its last picture
     shown. Without sound, the clock is the system's (vclock: the time
     until vsince, when it went on; -1 paused) */
  struct vdec * vdec;
  pthread_t vthread;
  int vthread_on, vstop, vended, vgen, vbusy;
  mynos_msg_t * vshm, * vnew;
  int vw, vh, vslots, vnext, vnew_w, vnew_h, vnew_slots;
  unsigned int * vhdr, * vpix;
  long long vshown, vdropped;
  long long vdecode_us, vconvert_us;   /* the video's decoding, its conversion */
  long long vclock, vsince;
  long long aend;                /* when the sound ran out (us), 0: not yet */
  int vstarted;                  /* a picture shown since the start or seek */
  /* a display layer (vlayer; displayd's video layers, a Pi 5's HVS:
     mynos-lm9z.11.2): the pictures go there, as decoded (YUV 4:2:0), into
     the memory displayd shares (vl_mem), the HVS scaling and converting
     them; the ring's header still says each one shown, its pixels not
     drawn. vl_token 0: none (the ring as before) */
  int vl_token;
  mynos_msg_t * vl_mem;
  int vl_pw, vl_ph, vl_pitch, vl_slots, vl_next;
  int vl_layout;                   /* 0 three planes, 1 NV12, 2 YUYV (displayd's video_frames) */
  /* the decoder's pictures in the layer's pools, shown where decoded
     (display/1 video_pool, video_show_at: mynos-lm9z.11.5): the blocks
     a pool is cut in, each one's references (the decoder's, and the
     display's: the last two shown held); vp_mx, not the lock (the
     decoder asks without it, dav1d's frame threads put) */
  pthread_mutex_t vp_mx;
  struct vpool {
    mynos_msg_t * msg;
    unsigned char * base;
    size_t bytes, bsize;
    int idx, nblk;
    int refs[VP_BLOCKS];
  } vp[VP_POOLS];
  int nvp, vp_failed;
  int vp_held[VP_HOLD];            /* 1 + pool * VP_BLOCKS + block; 0: none */
  long long vp_direct;             /* pictures shown where decoded */
  long long vl_frame;
  long long vl_clean_us;           /* (of vconvert_us: the caches cleaned) */
};

static long long now_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

/* the rate the ring plays: the media's, or (above soundd's 96000 Hz: a
   192 kHz Vorbis) a k-th of it, each k frames averaged into one (a box
   filter, then the decimation). Its frames (played, written) are the
   ring's; times are the media's: base + frames * k */
static int ring_rate(const struct session * s) { return s->m.rate / (s->k > 0 ? s->k : 1); }
static int kk(const struct session * s) { return s->k > 0 ? s->k : 1; }

static void decimate(struct session * s)
{
  int k = kk(s), n, m, i, j;
  short * p;
  if (k == 1) return;
  n = s->m.pcm_len - s->m.pcm_at;
  m = n / k;                                       /* (a block's last n % k: dropped) */
  p = s->m.pcm + 2 * s->m.pcm_at;
  for (i = 0; i < m; i++) {
    int l = 0, rr = 0;
    for (j = 0; j < k; j++) { l += p[2 * (i * k + j)]; rr += p[2 * (i * k + j) + 1]; }
    p[2 * i] = (short)(l / k);
    p[2 * i + 1] = (short)(rr / k);
  }
  s->m.pcm_len = s->m.pcm_at + m;
}

/* ---- a session's ring: soundd's, or without a card (soundd not there,
   or refusing a stream) a clock: its frames count as played at the
   media's rate while it plays, half a second held at most; the media
   plays silently, its time and its end as with a card (as browsers play
   without a sound device). Under the lock ---- */

static long long clock_now_played(struct session * s)
{
  long long p = s->clock_played;
  if (s->clock_since >= 0) p += (now_us() - s->clock_since) * ring_rate(s) / 1000000;
  if (p > s->clock_written) {                      /* it ran dry: from now */
    s->clock_played = p = s->clock_written;
    if (s->clock_since >= 0) s->clock_since = now_us();
  }
  return p;
}

static int ring_position(struct session * s, long long * played, long long * queued)
{
  if (s->feed) { *played = wa_feed_consumed(s->feed); *queued = wa_feed_held(s->feed); return 0; }
  if (s->far) { far_position(s->far, played, queued); return 0; }
  if (!s->silent) return mynos_sound_ring_position(&s->ring, played, queued);
  *played = clock_now_played(s);
  *queued = s->clock_written - *played;
  return 0;
}

static unsigned int ring_write(struct session * s, const short * pcm, unsigned int n)
{
  long long room;
  if (s->feed) {
    unsigned int k = wa_feed_room(s->feed);
    if (n > k) n = k;
    wa_feed_write(s->feed, pcm, n);
    return n;
  }
  if (s->far) return far_write(s->far, pcm, n);
  if (!s->silent) return mynos_sound_ring_write(&s->ring, pcm, n);
  room = ring_rate(s) / 2 - (s->clock_written - clock_now_played(s));
  if (room <= 0) return 0;
  if ((long long)n > room) n = (unsigned int)room;
  s->clock_written += n;
  return n;
}

static long long ring_held(struct session * s)
{
  if (s->feed) return wa_feed_held(s->feed);
  if (s->far) return far_held(s->far);
  if (!s->silent) return mynos_sound_ring_held(&s->ring);
  return s->clock_written - clock_now_played(s);
}

static void ring_pause(struct session * s, int on)
{
  if (s->feed) { wa_feed_pause(s->feed, on); return; }
  if (s->far) { far_pause(s->far, on); return; }
  if (!s->silent) { mynos_sound_ring_pause(&s->ring, on); return; }
  if (on && s->clock_since >= 0) { s->clock_played = clock_now_played(s); s->clock_since = -1; }
  else if (!on && s->clock_since < 0) s->clock_since = now_us();
}

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static struct session sessions[MAXSESSION];
static int next_id = 1;

/* ---- replies ---- */

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "mediad: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(ch, &w);
}

static void reply_unit(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(ch, &w);
}

static void reply_int(int ch, long long v)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  send_reply(ch, &w);
}

/* ---- sessions (under the lock) ---- */

/* the time played, in ms: the ring's frames played, after the place of
   its first (0, or a seek's) */
static long long vclock_us(const struct session * s)
{
  return s->vclock + (s->vsince >= 0 ? now_us() - s->vsince : 0);
}

static long long time_ms(struct session * s)
{
  long long played, queued;
  if (s->state == S_ENDED) return s->final_ms;
  if (s->m.opened && !s->m.codec) return vclock_us(s) / 1000;    /* (a video without sound) */
  if (s->seeking || s->base < 0 || s->m.rate <= 0) return s->seek_ms;
  if (!s->ring_open || ring_position(s, &played, &queued) < 0) played = 0;
  return (s->base + played * kk(s)) * 1000 / s->m.rate;
}

/* the media's time, in us, that the video follows: the sound's (what
   the card has played; once all of it has, on by the system's clock),
   or without sound the system's */
static long long media_us(struct session * s)
{
  long long played, queued;
  if (!s->m.codec) return vclock_us(s);
  if (s->state == S_ENDED) return s->final_ms * 1000;
  if (s->seeking || s->base < 0 || s->m.rate <= 0) return s->seek_ms * 1000;
  if (!s->ring_open || ring_position(s, &played, &queued) < 0) played = 0;
  played = (s->base + played * kk(s)) * 1000000 / s->m.rate;
  if (s->aend) played += now_us() - s->aend;
  return played;
}

static void reply_status(int ch, struct session * s)
{
  wire_writer w;
  const char * e = s->state == S_FAILED && s->m.error ? s->m.error : "";
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, s->seeking && s->state != S_FAILED ? S_SEEKING : s->state);
  wire_put_int(&w, time_ms(s));
  wire_put_cstring(&w, e);
  send_reply(ch, &w);
}

static void close_ring(struct session * s)
{
  if (s->feed) wa_feed_pause(s->feed, 1);
  else if (s->far) far_close(s->far);
  else if (s->ring_open && !s->silent) mynos_sound_ring_close(&s->ring, 0);
  s->ring_open = 0;
  s->silent = 0;
}

/* a video's pictures: shown, dropped, the time they cost (media.md,
   Testing); [how]: ended, or closed (a page left, a YouTube Short
   looping until the next replaces it, which never ends) */
static void log_video(struct session * s, const char * how)
{
  if (s->vshown || s->vdropped)
    mynos_log("mediad: video %s %dx%d to %dx%d: %lld pictures shown, %lld dropped; decoded in %lld ms, "
              "converted in %lld ms (%s), by %s\n", s->vdec ? vdec_name(s->vdec) : vcodec_name(s->m.vcodec), s->m.vwidth, s->m.vheight, s->vw, s->vh,
              s->vshown, s->vdropped, s->vdecode_us / 1000, s->vconvert_us / 1000, how, vcodec_converter());
  if (s->vl_clean_us)
    mynos_log("mediad: video %dx%d into a display layer: of the conversion, %lld ms cleaning the caches; %lld pictures shown where decoded\n",
              s->vl_pw, s->vl_ph, s->vl_clean_us / 1000, s->vp_direct);
}

/* the end of a session's playing: ended or failed; wait answered */
static void finish(struct session * s, int state)
{
  if (state == S_ENDED) {
    s->final_ms = s->m.rate > 0 ? ((s->base > 0 ? s->base : 0) + s->written * kk(s)) * 1000 / s->m.rate : 0;
    if (s->m.opened && !s->m.codec) s->final_ms = vclock_us(s) / 1000;           /* (a video without sound) */
    else if (s->aend) s->final_ms = media_us(s) / 1000;                          /* (a video longer than its sound) */
    /* the decoding's cost, against the time it plays (media.md, Testing) */
    mynos_log("mediad: %s %s, %d Hz: %lld ms decoded in %lld ms\n", s->m.fmt->name,
              s->m.codec ? s->m.codec : "?", s->m.rate, s->final_ms, s->decode_us / 1000);
    if (s->vthread_on) log_video(s, "ended");
  }
  close_ring(s);
  s->state = state;
  if (s->waiter >= 0) {
    reply_status(s->waiter, s);
    s->waiter = -1;
  }
}

static void video_stop(struct session * s);
static void vp_free(struct session * s);

static void drop(struct session * s)
{
  video_stop(s);
  if (s->state != S_ENDED) log_video(s, "closed");
  if (s->waiter >= 0) {
    s->m.error = "the session was closed";
    finish(s, S_FAILED);
  }
  close_ring(s);
  wa_feed_release(s->feed);
  s->feed = NULL;
  if (s->far) far_end(s->far);
  s->far = NULL;
  media_close(&s->m);
  source_free(&s->src);
  free(s->hist);
  s->hist = NULL;
  if (s->vl_mem) mynos_freeMsg(&s->vl_mem);
  vp_free(s);                           /* (the decoder closed by video_stop: no buffer of the pools' left) */
  s->vl_token = 0;
  s->used = 0;
}

/* ---- the spectrum (Orpheus 4): the sound heard now, its frequencies ---- */

/* an FFT in place (n a power of two) */
static void fft(float * re, float * im, int n)
{
  int i, j, len;
  for (i = 1, j = 0; i < n; i++) {
    int bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) { float t = re[i]; re[i] = re[j]; re[j] = t; t = im[i]; im[i] = im[j]; im[j] = t; }
  }
  for (len = 2; len <= n; len <<= 1) {
    double a = -2 * M_PI / len;
    float wr = (float)cos(a), wi = (float)sin(a);
    for (i = 0; i < n; i += len) {
      float cr = 1, ci = 0;
      for (j = 0; j < len / 2; j++) {
        float ur = re[i + j], ui = im[i + j];
        float vr = re[i + j + len / 2] * cr - im[i + j + len / 2] * ci;
        float vi = re[i + j + len / 2] * ci + im[i + j + len / 2] * cr;
        float t;
        re[i + j] = ur + vr; im[i + j] = ui + vi;
        re[i + j + len / 2] = ur - vr; im[i + j + len / 2] = ui - vi;
        t = cr * wr - ci * wi; ci = cr * wi + ci * wr; cr = t;
      }
    }
  }
}

/* the bands of the SPECTRUM_N frames ending at the card's place: each
   the loudest of its bins, from -72 dB (0) to 0 dB (255); log-spaced
   from 40 Hz to 16 kHz (or half the rate) */
static void spectrum(struct session * s, unsigned char * out)
{
  static float re[SPECTRUM_N], im[SPECTRUM_N];
  long long played = 0, queued = 0;
  int rate = s->m.rate / kk(s), b, i;
  double lo = 40, hi = rate / 2 < 16000 ? rate / 2 : 16000;
  memset(out, 0, SPECTRUM_BANDS);
  if (!s->hist || !s->ring_open || rate <= 0 || ring_position(s, &played, &queued) < 0) return;
  if (played > s->written) played = s->written;
  for (i = 0; i < SPECTRUM_N; i++) {
    long long k = played - SPECTRUM_N + i;
    float w = 0.5f - 0.5f * (float)cos(2 * M_PI * i / (SPECTRUM_N - 1));   /* Hann */
    re[i] = k >= 0 && s->written - k <= HIST ? w * s->hist[k & (HIST - 1)] / 32768.0f : 0;
    im[i] = 0;
  }
  fft(re, im, SPECTRUM_N);
  for (b = 0; b < SPECTRUM_BANDS; b++) {
    double f0 = lo * pow(hi / lo, (double)b / SPECTRUM_BANDS), f1 = lo * pow(hi / lo, (double)(b + 1) / SPECTRUM_BANDS);
    int k0 = (int)(f0 * SPECTRUM_N / rate), k1 = (int)(f1 * SPECTRUM_N / rate), k;
    float best = 0;
    double db;
    if (k1 <= k0) k1 = k0 + 1;
    for (k = k0; k < k1 && k < SPECTRUM_N / 2; k++) {
      float m = re[k] * re[k] + im[k] * im[k];
      if (m > best) best = m;
    }
    /* (a full-scale sine's bin: N/4 after the window) */
    db = 10 * log10(best / ((double)SPECTRUM_N * SPECTRUM_N / 16) + 1e-12);
    out[b] = db <= -72 ? 0 : db >= 0 ? 255 : (unsigned char)((db + 72) * 255 / 72);
  }
}

/* the ring: half a second at the media's rate; paused until it holds a
   quarter of a second (primed), so that the sound starts without a gap
   while the decoder catches up */
static int open_ring(struct session * s)
{
  static int told;
  if (s->feed) {                                   /* (into a graph) */
    wa_feed_start(s->feed, ring_rate(s));
    s->silent = 0;
    s->ring_open = 1;
    s->primed = 0;
    ring_pause(s, 1);
    return 0;
  }
  if (s->far) {                                    /* (another machine's: paused so far) */
    s->silent = 0;
    s->ring_open = 1;
    s->primed = 0;
    if (far_open(s->far, ring_rate(s), (unsigned int)(ring_rate(s) / 2)) < 0) {
      s->m.error = "out of memory";
      finish(s, S_FAILED);
      return -1;
    }
    far_volume(s->far, s->vol);
    return 0;
  }
  s->silent = mynos_sound_ring_open(&s->ring, ring_rate(s), (unsigned int)(ring_rate(s) / 2)) < 0;
  if (s->silent) {
    if (!told) { mynos_log("mediad: no sound card (soundd refused a stream): media play silently\n"); told = 1; }
    s->clock_played = s->clock_written = 0;
    s->clock_since = -1;
  }
  s->ring_open = 1;
  s->primed = 0;
  ring_pause(s, 1);
  if (s->vol != 100 && !s->silent) mynos_sound_ring_volume(&s->ring, s->vol);
  return 0;
}

static void prime(struct session * s)
{
  if (s->primed || !s->ring_open || s->state != S_PLAYING) return;
  if (!s->decoded_all && ring_held(s) < ring_rate(s) / 4) return;
  ring_pause(s, 0);
  s->primed = 1;
}

/* the headers read, if their bytes have come: 1, 0 (not yet), -1 (failed) */
static int open_now(struct session * s)
{
  int r;
  if (s->m.opened) return 1;
  r = media_open(&s->m, s->hint);
  if (r == MEDIA_ERROR) { finish(s, S_FAILED); return -1; }
  if (r != MEDIA_OK) return 0;
  for (s->k = 1; s->m.rate / s->k > 96000; s->k++) ;
  if (s->m.codec && s->m.rate < 8000) {
    s->m.error = "a rate soundd does not play (below 8000 Hz)";
    finish(s, S_FAILED);
    return -1;
  }
  return 1;
}

/* a seek, once the headers are read: the decoder moved. 0, or -1
   (failed); s->seeking while its bytes are awaited. *need: the byte
   offset to be fed from, (size_t)-1 the next as before; without `jump`
   (the request answered already), the bytes as they come */
static int seek_now(struct session * s, int jump, size_t * need)
{
  int r = media_seek(&s->m, s->seek_ms * s->m.rate / 1000, jump, need);
  if (r == MEDIA_ERROR) { finish(s, S_FAILED); return -1; }
  s->seeking = r == MEDIA_MORE;
  return 0;
}

/* a session's turn: its headers read once its bytes say them; a seek
   that waits, again; when it plays, frames decoded into its ring until
   the ring is full; the end once all is played */
static void turn(struct session * s)
{
  int r;
  if (s->state == S_ENDED || s->state == S_FAILED) return;
  if (s->src.live && time_ms(s) >= s->live_log_ms) {
    /* (an hour's radio: what it holds stays a window) */
    mynos_log("mediad: live session %d: %lld min played, %zu KB held, %llu KB skipped\n",
              s->id, time_ms(s) / 60000, source_held(&s->src) >> 10, s->src.skipped >> 10);
    s->live_log_ms += 600000;
  }
  if (open_now(s) <= 0) return;
  if (s->seeking) {                               /* (answered: no jump now) */
    size_t need;
    /* (a client that follows the source: a jump now too, a seek's search) */
    if (seek_now(s, s->src.jumps, &need) < 0 || s->seeking) return;
  }
  if (s->state != S_PLAYING) return;
  for (;;) {
    int pending = s->m.pcm_len - s->m.pcm_at;
    unsigned int put;
    if (pending == 0) {
      long long t0;
      if (s->decoded_all) break;
      t0 = now_us();
      r = media_decode(&s->m);
      if (r != MEDIA_ERROR) decimate(s);
      s->decode_us += now_us() - t0;
      if (r == MEDIA_ERROR) { finish(s, S_FAILED); return; }
      if (r == MEDIA_END) s->decoded_all = 1;
      pending = s->m.pcm_len - s->m.pcm_at;
      if (pending == 0) {
        if (r == MEDIA_MORE) { prime(s); return; }  /* the bytes have not come yet */
        continue;
      }
    }
    /* the rate is sure once frames are decoded (HE-AAC's may double) */
    if (!s->ring_open && open_ring(s) < 0) return;
    /* the place of the first frame after a seek, as the decoder says */
    if (s->base < 0) s->base = s->m.decoded - (long long)(s->m.pcm_len - s->m.pcm_at) * kk(s);
    put = ring_write(s, s->m.pcm + 2 * s->m.pcm_at, (unsigned int)pending);
    if (s->hist) {
      const short * q = s->m.pcm + 2 * s->m.pcm_at;
      unsigned int i;
      for (i = 0; i < put; i++) s->hist[(s->written + i) & (HIST - 1)] = (short)((q[2 * i] + q[2 * i + 1]) / 2);
    }
    s->m.pcm_at += (int)put;
    s->written += put;
    if ((int)put < pending) { prime(s); return; }   /* the ring is full */
  }
  prime(s);
  /* all decoded and given to the ring: ended once played (and the
     video's last picture shown) */
  if (s->ring_open) {
    long long played, queued;
    if (ring_position(s, &played, &queued) < 0 || queued > 0) return;
  }
  if (s->m.vcodec && s->vthread_on && !s->vended) {
    if (s->m.codec && !s->aend) s->aend = now_us();  /* (the video on by the clock) */
    return;
  }
  finish(s, S_ENDED);
}

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

/* ---- the Web Audio API's realtime contexts' sound (webaudio.c's sink):
   a ring of soundd's of a tenth of a second (their output latency), or
   without a card a clock that takes the frames as they would play ---- */

#define WA_RING_FRAMES(rate) ((unsigned int)(rate) / 10)

struct wa_ring {
  mynos_sound_ring ring;
  int silent, rate, paused;
  unsigned int cap;
  long long written, played, since;      /* the clock's: frames, from when */
};

static long long wa_played(struct wa_ring * r)
{
  long long p = r->played;
  if (!r->paused) p += (now_us() - r->since) * r->rate / 1000000;
  if (p > r->written) {                     /* (ran dry: from now) */
    r->played = p = r->written;
    r->since = now_us();
  }
  return p;
}

static void * wa_open(int rate)
{
  struct wa_ring * r = calloc(1, sizeof *r);
  if (!r) return NULL;
  r->rate = rate;
  r->cap = WA_RING_FRAMES(rate);
  r->silent = mynos_sound_ring_open(&r->ring, rate, r->cap) < 0;
  r->since = now_us();
  return r;
}

/* the frames to render now: the ring's room, paced while it is more than
   half full (20 ms a turn, the player's turns 10 ms apart while a context
   runs): the graph rendered evenly, not in soundd's periods, so that
   currentTime moves smoothly and what a script schedules a little after
   it (WPT's realtime-conv: 31 ms) is still ahead of the rendering */
#define WA_TICK_MS 10
static unsigned int wa_room(void * p)
{
  struct wa_ring * r = p;
  long long held = r->silent ? r->written - wa_played(r) : (long long)mynos_sound_ring_held(&r->ring);
  unsigned int room, step;
  /* full (no room for a quantum): soundd may not be playing (it starts its card on a request, not
     on frames written in a shared ring; idle since boot, or 20 s of
     silence): a wait it answers at once (the level held already) tells it
     there is sound to play. A context stalled at a tenth of a second, its
     currentTime with it, else */
  if (held + WA_QUANTUM > r->cap) {
    if (!r->silent) mynos_sound_ring_wait(&r->ring, r->cap);
    return 0;
  }
  room = (unsigned int)(r->cap - held);
  step = (unsigned int)r->rate * 2 * WA_TICK_MS / 1000;
  if (step < WA_QUANTUM) step = WA_QUANTUM;
  if (held >= r->cap / 2 && room > step) room = step;
  return room;
}

static void wa_write(void * p, const short * pcm, unsigned int n)
{
  struct wa_ring * r = p;
  if (r->silent) r->written += n;
  else mynos_sound_ring_write(&r->ring, pcm, n);
}

static void wa_pause(void * p, int paused)
{
  struct wa_ring * r = p;
  if (!r->silent) { mynos_sound_ring_pause(&r->ring, paused); return; }
  if (paused && !r->paused) { r->played = wa_played(r); r->paused = 1; }
  else if (!paused && r->paused) { r->since = now_us(); r->paused = 0; }
}

static void wa_close(void * p)
{
  struct wa_ring * r = p;
  if (!r->silent) mynos_sound_ring_close(&r->ring, 0);
  free(r);
}

static const struct wa_sink_ops wa_sink = { wa_open, wa_room, wa_write, wa_pause, wa_close };

/* a session's program still there (a pid long gone: an error, a negative
   number, whose bits include MYNOS_PROC_ALIVE: a closed Ariadne's video
   played on, mynos-n6b1) */
static int owner_alive(int pid)
{
  int info = mynos_processInfo(pid);
  return info >= 0 && (info & MYNOS_PROC_ALIVE);
}

static void * player(void * arg)
{
  struct timespec until;
  long long checked = 0;
  (void)arg;
  mynos_threadName("player");
  pthread_mutex_lock(&lock);
  for (;;) {
    int i, busy = 0, check = now_ms() - checked >= 1000;
    if (check) checked = now_ms();
    for (i = 0; i < MAXSESSION; i++) {
      struct session * s = &sessions[i];
      if (!s->used) continue;
      /* a session goes with its program (every second or so) */
      if (check && !owner_alive(s->owner)) {
        drop(s);
        continue;
      }
      turn(s);
      if (s->state == S_PLAYING) busy = 1;
    }
    if (wa_turn()) busy = 2;
    clock_gettime(CLOCK_REALTIME, &until);
    until.tv_nsec += (busy == 2 ? WA_TICK_MS : busy ? TICK_MS : 1000) * 1000000L;
    while (until.tv_nsec >= 1000000000L) { until.tv_nsec -= 1000000000L; until.tv_sec++; }
    pthread_cond_timedwait(&wake, &lock, &until);
  }
  return NULL;
}

/* ---- video (V1): a session's thread decodes its video track's
   packets (vcodec.c), converts each picture to the ring's pixels and size
   (a slot not shown), and shows it when the media's time reaches its own
   (media_us: the sound's clock): the ring's header says which slot, and
   its time. A picture late by more than a frame is not shown (dropped).
   The first after the start or a seek is shown at once, playing or not
   (the element's first frame).

   The ring (vring), shared by the session's owner (Ariadne: a Gfx buffer
   of width w, its rows a header then the slots): a header of VR_WORDS
   32-bit words, each holding 24 bits (as Gfx.get reads a pixel), in
   VR_ROWS(w) rows; then slot i's pixels (0xRRGGBB, w x h) from row
   VR_ROWS(w) + i * h. The header's words: ---- */

#define VR_SEQ      0            /* bumped at each picture shown */
#define VR_SLOT     1            /* the slot shown */
#define VR_PTS_LO   2            /* its time in ms: its low 24 bits */
#define VR_PTS_HI   3            /* and the bits above */
#define VR_SHOWN    4            /* the pictures shown, and dropped */
#define VR_DROPPED  5
#define VR_PIC_W    6            /* the decoded picture's own size */
#define VR_PIC_H    7
#define VR_MIRROR   8            /* (the owner's) its pictures mirrored: 1
                                    left to right, 2 top to bottom (a video
                                    under transform: scaleX(-1), Meet's own
                                    camera: shown by Ariadne's video domain) */
#define VR_LAYER    9            /* 1: the picture shown went to a display layer
                                    (vlayer: its pixels not in the ring); 0:
                                    in the ring (none, or the layer failed:
                                    the owner draws it again) */
#define VR_LEAD     10           /* (the owner's) ms from a picture shown here to
                                    its being seen, on a display far away
                                    (ssh -X, ipcd): shown that much earlier */
#define VR_AT       11           /* when it was shown: ms since boot, 24 bits */
#define VR_WORDS    16
#define VR_ROWS(w)  ((VR_WORDS + (w) - 1) / (w))
#define VR_SLOTS    3

static pthread_cond_t vwake = PTHREAD_COND_INITIALIZER;

static void timed_wait(pthread_cond_t * c, long long us)
{
  struct timespec until;
  clock_gettime(CLOCK_REALTIME, &until);
  until.tv_nsec += (us % 1000000) * 1000;
  until.tv_sec += us / 1000000 + until.tv_nsec / 1000000000L;
  until.tv_nsec %= 1000000000L;
  pthread_cond_timedwait(c, &lock, &until);
}

/* a ring taken (its pictures from now); the old one let go */
static void vring_show(struct session * s, int slot, long long pts_us, int pw, int ph);

/* ---- a display layer's pictures (vlayer): display/1's video_frames and
   video_show, to displayd ---- */

#define VL_SLOTS 3

/* a request to displayd: 0 and its reply in *m (and the message after it
   in *then), or -1 (its error, if any, in the log) */
static int display_call(wire_writer * w, mynos_msg_t ** m, mynos_msg_t ** then)
{
  int port = mynos_registryLookUp("display"), ch, ok = -1;
  wire_reader r;
  if (port < 0 || (ch = mynos_connectToPort(port)) < 0) { wire_writer_free(w); return -1; }
  if (mynos_send(ch, w->buf, w->len, 0) >= 0 && mynos_recv(ch, m, 0, 5000) >= 0) {
    wire_reader_init(&r, (*m)->start, (*m)->size);
    if (wire_get_int(&r) == 0) ok = !then || mynos_recv(ch, then, 0, 5000) >= 0 ? 0 : -1;
    else {
      unsigned int n;
      const char * e = wire_get_string(&r, &n);
      mynos_log("mediad: display: %.*s\n", e ? (int)n : 0, e ? e : "?");
    }
    if (ok < 0) mynos_freeMsg(m);
  }
  mynos_freeChannel(ch);
  wire_writer_free(w);
  return ok;
}

/* the layer's memory for pictures of the decoder's size (asked again when
   it changes): 0, or -1 (the layer left: the ring's pictures again).
   Called with the lock, which it lets go while it asks. */
static int vl_prepare(struct session * s, const struct vpicture * pic)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m = NULL, * mem = NULL;
  int token = s->vl_token, pw = pic->width & ~1, ph = pic->height & ~1;
  if (pic->xs != 1 || pic->ys != 1) {
    mynos_log("mediad: session %d: a layer takes 4:2:0 pictures only: the ring's\n", s->id);
    s->vl_token = 0;
    return -1;
  }
  if (s->vl_mem && s->vl_pw == pw && s->vl_ph == ph) return 0;
  wire_writer_init(&w);
  wire_put_cstring(&w, "display/1");
  wire_put_int(&w, 32);                            /* video_frames */
  wire_put_int(&w, token); wire_put_int(&w, pw);
  wire_put_int(&w, ph); wire_put_int(&w, VL_SLOTS);
  pthread_mutex_unlock(&lock);
  if (display_call(&w, &m, &mem) < 0) m = NULL;
  pthread_mutex_lock(&lock);
  if (!m || s->vl_token != token) {
    if (m) mynos_freeMsg(&m);
    if (mem) mynos_freeMsg(&mem);
    if (s->vl_token == token) {
      mynos_log("mediad: session %d: no pictures from the layer: the ring's\n", s->id);
      s->vl_token = 0;
    }
    return -1;
  }
  wire_reader_init(&r, m->start, m->size);
  wire_get_int(&r);
  s->vl_pitch = (int)wire_get_int(&r);
  s->vl_frame = wire_get_int(&r);
  s->vl_layout = (int)wire_get_int(&r);           /* (0 from a displayd without it) */
  mynos_freeMsg(&m);
  if (s->vl_mem) mynos_freeMsg(&s->vl_mem);
  s->vl_mem = mem;
  s->vl_pw = pw; s->vl_ph = ph;
  s->vl_slots = VL_SLOTS;
  s->vl_next = 0;
  mynos_log("mediad: session %d: video %dx%d into a display layer\n", s->id, pw, ph);
  return 0;
}

/* the processor's cache written back: the display controller reads the
   memory */
static void vl_clean(const void * p, unsigned long len)
{
#ifdef __aarch64__
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
#elif defined __x86_64__ || defined __i386__
  /* (an Intel display engine reads the memory, not the caches) */
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  for (; a < end; a += 64) __asm__ volatile ("clflush (%0)" : : "r"(a) : "memory");
  __asm__ volatile ("mfence" : : : "memory");
#else
  (void)p; (void)len;
#endif
}

/* a decoded picture's planes into the layer's slot (without the lock), as
   the controller reads them (layout 1: NV12, Cb and Cr interleaved): the
   time the caches' cleaning took (us) */
static long long vl_copy(unsigned char * f, int pitch, int pw, int ph, int layout, const struct vpicture * pic)
{
  long long t;
  if (layout == 2) {                                /* YUYV: Y0 U Y1 V, the 4:2:0's chroma row on two rows */
    int y, x;
    for (y = 0; y < ph; y++) {
      unsigned char * d = f + (size_t)y * pitch;
      const unsigned char * yl = pic->plane[0] + (size_t)y * pic->stride[0];
      const unsigned char * u = pic->plane[1] + (size_t)(y / 2) * pic->stride[1], * v = pic->plane[2] + (size_t)(y / 2) * pic->stride[2];
      for (x = 0; x < pw / 2; x++) {
        d[4 * x] = yl[2 * x]; d[4 * x + 1] = u[x]; d[4 * x + 2] = yl[2 * x + 1]; d[4 * x + 3] = v[x];
      }
    }
    t = now_us();
    vl_clean(f, (unsigned long)pitch * ph);
    return now_us() - t;
  }
  if (layout == 1) {
    int y, x;
    for (y = 0; y < ph; y++) memcpy(f + (size_t)y * pitch, pic->plane[0] + (size_t)y * pic->stride[0], (size_t)pw);
    for (y = 0; y < ph / 2; y++) {
      unsigned char * d = f + (((size_t)pitch * ph + 4095) & ~(size_t)4095) + (size_t)y * pitch;
      const unsigned char * u = pic->plane[1] + (size_t)y * pic->stride[1], * v = pic->plane[2] + (size_t)y * pic->stride[2];
      for (x = 0; x < pw / 2; x++) { d[2 * x] = u[x]; d[2 * x + 1] = v[x]; }
    }
    t = now_us();
    /* (Y, then Cb and Cr from the next 4 KB: both, not 1.5 times Y's
       size from f, which left the last of Cb and Cr in the caches) */
    vl_clean(f, (unsigned long)pitch * ph);
    vl_clean(f + (((size_t)pitch * ph + 4095) & ~(size_t)4095), (unsigned long)pitch * (ph / 2));
    return now_us() - t;
  }
  int y, k;
  for (k = 0; k < 3; k++) {
    int p = k ? pitch / 2 : pitch, w = k ? pw / 2 : pw, h = k ? ph / 2 : ph;
    unsigned char * d = f + (k == 0 ? 0 : k == 1 ? (size_t)pitch * ph : (size_t)pitch * ph + (size_t)(pitch / 2) * (ph / 2));
    for (y = 0; y < h; y++) memcpy(d + (size_t)y * p, pic->plane[k] + (size_t)y * pic->stride[k], (size_t)w);
  }
  t = now_us();
  vl_clean(f, (unsigned long)pitch * ph * 3 / 2);
  return now_us() - t;
}

/* the slot shown (without the lock): 0, or -1 */
static int vl_show(int token, int slot, const struct vpicture * pic)
{
  wire_writer w;
  mynos_msg_t * m = NULL;
  wire_writer_init(&w);
  wire_put_cstring(&w, "display/1");
  wire_put_int(&w, 33);                            /* video_show */
  wire_put_int(&w, token); wire_put_int(&w, slot);
  wire_put_int(&w, (pic->bt709 ? 1 : 0) + (pic->full_range ? 3 : 0));
  if (display_call(&w, &m, NULL) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* ---- the decoder's pictures in the layer's pools (vcodec_buffers) ---- */

/* a pool of the layer's for blocks of at least bytes (under vp_mx): its
   number in s->vp, or -1 */
static int vp_new(struct session * s, size_t bytes)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * m = NULL, * mem = NULL;
  size_t bsize = (bytes + 65535) & ~(size_t)65535, total;
  int nblk = (int)((12u << 20) / bsize), k = s->nvp;
  if (nblk > VP_BLOCKS) nblk = VP_BLOCKS;
  if (nblk < 4) nblk = 4;
  total = bsize * (size_t)nblk;
  if (total > (16u << 20) || k >= VP_POOLS) return -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, "display/1");
  wire_put_int(&w, 34);                            /* video_pool */
  wire_put_int(&w, s->vl_token); wire_put_int(&w, (long long)total);
  if (display_call(&w, &m, &mem) < 0) {
    s->vp_failed = 1;                              /* (not asked again this video) */
    mynos_log("mediad: session %d: no pool from the layer: its pictures copied\n", s->id);
    return -1;
  }
  wire_reader_init(&r, m->start, m->size);
  wire_get_int(&r);
  s->vp[k].idx = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  if (mem->size < total) { mynos_freeMsg(&mem); s->vp_failed = 1; return -1; }
  s->vp[k].msg = mem;
  s->vp[k].base = mem->start;
  s->vp[k].bytes = total;
  s->vp[k].bsize = bsize;
  s->vp[k].nblk = nblk;
  memset(s->vp[k].refs, 0, sizeof s->vp[k].refs);
  s->nvp++;
  mynos_log("mediad: session %d: a pool of %d pictures of %zu bytes: decoded where shown\n", s->id, nblk, bsize);
  return k;
}

/* the decoder's buffer (vbuf_ops.get): a free block of a pool's while the
   video has a layer that takes them (three planes), else NULL (malloc's) */
static void * vp_get(void * cookie, size_t bytes, void ** handle)
{
  struct session * s = cookie;
  void * r = NULL;
  int k, b;
  pthread_mutex_lock(&s->vp_mx);
  if (s->vl_token && s->vl_mem && s->vl_layout == 0) {
    for (k = 0; k < s->nvp && !r; k++)
      if (s->vp[k].bsize >= bytes)
        for (b = 0; b < s->vp[k].nblk; b++)
          if (!s->vp[k].refs[b]) {
            s->vp[k].refs[b] = 1;
            r = s->vp[k].base + (size_t)b * s->vp[k].bsize;
            *handle = (void *)(((uintptr_t)(k * VP_BLOCKS + b) + 1) << 1);
            break;
          }
    if (!r && !s->vp_failed && (k = vp_new(s, bytes)) >= 0) {
      s->vp[k].refs[0] = 1;
      r = s->vp[k].base;
      *handle = (void *)(((uintptr_t)(k * VP_BLOCKS) + 1) << 1);
    }
  }
  pthread_mutex_unlock(&s->vp_mx);
  return r;
}

static void vp_unref(struct session * s, int code)    /* (under vp_mx) code: 1 + k * VP_BLOCKS + b */
{
  int k = (code - 1) / VP_BLOCKS, b = (code - 1) % VP_BLOCKS;
  if (code > 0 && k < s->nvp && s->vp[k].refs[b] > 0) s->vp[k].refs[b]--;
}

static void vp_put(void * cookie, void * handle)
{
  struct session * s = cookie;
  pthread_mutex_lock(&s->vp_mx);
  vp_unref(s, (int)((uintptr_t)handle >> 1));
  pthread_mutex_unlock(&s->vp_mx);
}

static const struct vbuf_ops vp_ops = { vp_get, vp_put };

/* the pool and block a picture is in (its three planes in one block): 1 +
   k * VP_BLOCKS + b, or 0 */
static int vp_find(struct session * s, const struct vpicture * pic)
{
  int k, code = 0;
  pthread_mutex_lock(&s->vp_mx);
  for (k = 0; k < s->nvp && !code; k++) {
    const unsigned char * base = s->vp[k].base, * p0 = pic->plane[0];
    if (p0 >= base && p0 < base + s->vp[k].bytes) {
      size_t b = (size_t)(p0 - base) / s->vp[k].bsize;
      const unsigned char * lo = base + b * s->vp[k].bsize, * hi = lo + s->vp[k].bsize;
      int i, in = 1;
      for (i = 1; i < 3; i++)
        if (pic->plane[i] < lo || pic->plane[i] + (size_t)pic->stride[i] * (size_t)(pic->height / 2) > hi) in = 0;
      if (pic->plane[0] + (size_t)pic->stride[0] * (size_t)pic->height > hi) in = 0;
      if (in) code = 1 + k * VP_BLOCKS + (int)b;
    }
  }
  pthread_mutex_unlock(&s->vp_mx);
  return code;
}

/* a pool's picture shown where it is (without the lock): 0, or -1 */
static int vl_show_at(struct session * s, int token, int code, const struct vpicture * pic)
{
  wire_writer w;
  mynos_msg_t * m = NULL;
  int k = (code - 1) / VP_BLOCKS;
  const unsigned char * base = s->vp[k].base;
  wire_writer_init(&w);
  wire_put_cstring(&w, "display/1");
  wire_put_int(&w, 35);                            /* video_show_at */
  wire_put_int(&w, token); wire_put_int(&w, s->vp[k].idx);
  wire_put_int(&w, (long long)(pic->plane[0] - base)); wire_put_int(&w, (long long)(pic->plane[1] - base));
  wire_put_int(&w, (long long)(pic->plane[2] - base));
  wire_put_int(&w, pic->stride[0]); wire_put_int(&w, pic->stride[1]);
  wire_put_int(&w, pic->width & ~1); wire_put_int(&w, pic->height & ~1);
  wire_put_int(&w, (pic->bt709 ? 1 : 0) + (pic->full_range ? 3 : 0));
  if (display_call(&w, &m, NULL) < 0) return -1;
  mynos_freeMsg(&m);
  return 0;
}

/* a picture shown from its block: held (the display may read it until
   VP_HOLD more are shown), the oldest held let go */
static void vp_hold(struct session * s, int code)
{
  int i;
  pthread_mutex_lock(&s->vp_mx);
  if (code > 0) {
    int k = (code - 1) / VP_BLOCKS, b = (code - 1) % VP_BLOCKS;
    s->vp[k].refs[b]++;
  }
  vp_unref(s, s->vp_held[VP_HOLD - 1]);
  for (i = VP_HOLD - 1; i > 0; i--) s->vp_held[i] = s->vp_held[i - 1];
  s->vp_held[0] = code;
  pthread_mutex_unlock(&s->vp_mx);
}

/* the pools given back (the decoder closed: none of its buffers left) */
static void vp_free(struct session * s)
{
  int k;
  pthread_mutex_lock(&s->vp_mx);
  for (k = 0; k < s->nvp; k++) if (s->vp[k].msg) mynos_freeMsg(&s->vp[k].msg);
  s->nvp = 0;
  memset(s->vp_held, 0, sizeof s->vp_held);
  s->vp_failed = 0;
  pthread_mutex_unlock(&s->vp_mx);
}

/* a picture of sw x sh pixels (0xRRGGBB) scaled to dw x dh (bilinear) */
/* a slot's picture mirrored in place (the ring's VR_MIRROR) */
static void mirror_slot(unsigned int * px, int w, int h, unsigned int how)
{
  int i, j;
  if (how & 1)
    for (j = 0; j < h; j++) {
      unsigned int * r = px + (size_t)j * w;
      for (i = 0; i < w / 2; i++) { unsigned int t = r[i]; r[i] = r[w - 1 - i]; r[w - 1 - i] = t; }
    }
  if (how & 2)
    for (j = 0; j < h / 2; j++) {
      unsigned int * a = px + (size_t)j * w, * b = px + (size_t)(h - 1 - j) * w;
      for (i = 0; i < w; i++) { unsigned int t = a[i]; a[i] = b[i]; b[i] = t; }
    }
}

static void rgb_scale(const unsigned int * src, int sw, int sh, unsigned int * dst, int dw, int dh)
{
  int x, y;
  for (y = 0; y < dh; y++) {
    long fy = dh > 1 ? (long)y * ((sh - 1) << 8) / (dh - 1) : 0;
    int y0 = (int)(fy >> 8), y1 = y0 + 1 < sh ? y0 + 1 : y0, wy = (int)(fy & 255);
    for (x = 0; x < dw; x++) {
      long fx = dw > 1 ? (long)x * ((sw - 1) << 8) / (dw - 1) : 0;
      int x0 = (int)(fx >> 8), x1 = x0 + 1 < sw ? x0 + 1 : x0, wx = (int)(fx & 255);
      unsigned int a = src[y0 * sw + x0], b = src[y0 * sw + x1], c = src[y1 * sw + x0], d = src[y1 * sw + x1];
      unsigned int out = 0;
      int sh8;
      for (sh8 = 0; sh8 <= 16; sh8 += 8) {
        int top = (int)((a >> sh8) & 255) * (256 - wx) + (int)((b >> sh8) & 255) * wx;
        int bot = (int)((c >> sh8) & 255) * (256 - wx) + (int)((d >> sh8) & 255) * wx;
        out |= (unsigned int)(((top * (256 - wy) + bot * wy) >> 16) & 255) << sh8;
      }
      dst[(size_t)y * dw + x] = out;
    }
  }
}

/* the ring asked for last, now the one shown in: the picture the one
   before showed, scaled into it (a paused video's, its box resized: it
   stays, until the next is due) */
static void vring_take(struct session * s)
{
  unsigned int * oldh = s->vhdr, * oldpix = s->vpix;
  int ow = s->vw, oh = s->vh, oslots = s->vslots;
  if (!s->vnew) return;
  s->vhdr = (unsigned int *)s->vnew->start;
  s->vw = s->vnew_w; s->vh = s->vnew_h; s->vslots = s->vnew_slots;
  s->vpix = s->vhdr + (size_t)VR_ROWS(s->vw) * s->vw;
  s->vnext = 0;
  if (s->vshm && oldh && oldh[VR_SEQ] && ow > 0 && oh > 0 && (int)oldh[VR_SLOT] < oslots) {
    long long ms = (long long)oldh[VR_PTS_LO] | (long long)oldh[VR_PTS_HI] << 24;
    rgb_scale(oldpix + (size_t)oldh[VR_SLOT] * ow * oh, ow, oh, s->vpix, s->vw, s->vh);
    vring_show(s, 0, ms * 1000, (int)oldh[VR_PIC_W], (int)oldh[VR_PIC_H]);
    s->vnext = 1 % s->vslots;
  }
  if (s->vshm) mynos_freeMsg(&s->vshm);
  s->vshm = s->vnew;
  s->vnew = NULL;
}

/* a picture shown: the header told (the pixels first) */
static void vring_show(struct session * s, int slot, long long pts_us, int pw, int ph)
{
  unsigned int * h = s->vhdr;
  long long ms = pts_us / 1000;
  if (ms < 0) ms = 0;
  __sync_synchronize();
  h[VR_PTS_LO] = (unsigned int)(ms & 0xFFFFFF);
  h[VR_PTS_HI] = (unsigned int)((ms >> 24) & 0xFFFFFF);
  h[VR_PIC_W] = (unsigned int)pw;
  h[VR_PIC_H] = (unsigned int)ph;
  h[VR_SLOT] = (unsigned int)slot;
  h[VR_AT] = (unsigned int)(now_us() / 1000 & 0xFFFFFF);
  h[VR_SHOWN] = (unsigned int)(++s->vshown & 0xFFFFFF);
  __sync_synchronize();
  h[VR_SEQ] = (h[VR_SEQ] + 1) & 0xFFFFFF;
}

/* the media's time when a picture shown now is seen */
#define LEAD_MAX_MS 500

static long long seen_us(struct session * s)
{
  unsigned int lead = s->vhdr && s->state == S_PLAYING ? s->vhdr[VR_LEAD] : 0;
  return media_us(s) + (lead > LEAD_MAX_MS ? LEAD_MAX_MS : lead) * 1000LL;
}

static void * video_thread(void * arg)
{
  struct session * s = arg;
  unsigned char * pkt = NULL;
  size_t cap = 0;
  int gen = -1, waitkey = 1, flushed = 0;
  long long target = -1, last_pts = -1, frame_us = 40000;
  unsigned int * conv = NULL;                    /* the ring a picture was made in */
  mynos_threadName("video");
  pthread_mutex_lock(&lock);
  while (!s->vstop) {
    struct vpacket p;
    struct vpicture pic;
    const char * err = NULL;
    int r, sent;
    if (gen != s->vgen) {                        /* the start, a seek: from a key frame */
      if (gen >= 0) vdec_reset(s->vdec);
      gen = s->vgen;
      flushed = 0;
      waitkey = 1;
      target = gen > 0 ? s->seek_ms * 1000 : -1;
      last_pts = -1;
    }
    if (s->seeking || !s->m.opened || s->vended || s->state == S_FAILED || s->state == S_ENDED) {
      timed_wait(&vwake, 50000);
      continue;
    }
    /* (a picture decoded ahead at most: the next one waits for its time) */
    memset(&p, 0, sizeof p);
    r = s->m.fmt->video(&s->m, &p);
    if (r == MEDIA_MORE) { timed_wait(&vwake, 20000); continue; }
    /* (a stream's new configuration, MSE's: a decoder for it) */
    if (r == MEDIA_OK && p.reconfig) {
      struct vdec * d;
      /* (the old one first: a driver's decoder has one session, and the
         new one would find it busy) */
      vdec_close(s->vdec);
      s->vdec = NULL;
      d = vdec_open(s->m.vcodec, s->m.vconfig, s->m.vconfig_len, s->m.vwidth, s->m.vheight, vcodec_cpus(), s->owner > 0 ? s->owner : 0, &err);
      vdec_set_cookie(d, s);
      if (!d) { mynos_log("mediad: session %d: video: %s\n", s->id, err ? err : "?"); s->vended = 1; continue; }
      s->vdec = d;
      waitkey = 0;
    }
    if (r != MEDIA_OK) {                         /* its end (an error: the sound plays on) */
      if (r == MEDIA_ERROR) mynos_log("mediad: session %d: video: %s\n", s->id, s->m.error ? s->m.error : "?");
      if (!flushed) {                            /* (the pictures held back: shown first) */
        flushed = 1;
        vdec_flush(s->vdec);
        goto pictures;
      }
      s->vended = 1;
      pthread_cond_signal(&wake);
      continue;
    }
    flushed = 0;
    if (waitkey && !p.key) continue;
    waitkey = 0;
    if (p.len > cap) {
      unsigned char * n = realloc(pkt, p.len);
      if (!n) continue;
      pkt = n;
      cap = p.len;
    }
    memcpy(pkt, p.data, p.len);
    pthread_mutex_unlock(&lock);
    {
      long long t0 = now_us();
      sent = vdec_send(s->vdec, pkt, p.len, p.pts, &err);
      t0 = now_us() - t0;
      pthread_mutex_lock(&lock);
      s->vdecode_us += t0;
    }
    if (sent < 0) { mynos_log("mediad: session %d: video: %s\n", s->id, err ? err : "?"); waitkey = 1; continue; }
  pictures:
    while (!s->vstop && gen == s->vgen && vdec_receive(s->vdec, &pic)) {
      int slot;
      unsigned int * px;
      if (last_pts >= 0 && pic.pts > last_pts && pic.pts - last_pts < 1000000) frame_us = pic.pts - last_pts;
      last_pts = pic.pts;
      if (target >= 0 && pic.pts + frame_us <= target) continue;   /* (before a seek's place) */
      /* late by more than a frame: not shown (but the first) */
      if (!s->m.live && s->vstarted && s->state == S_PLAYING && seen_us(s) - pic.pts > frame_us) {
        s->vdropped++;
        if (s->vhdr) s->vhdr[VR_DROPPED] = (unsigned int)(s->vdropped & 0xFFFFFF);
        continue;
      }
      vring_take(s);
      if (s->vl_token && vl_prepare(s, &pic) == 0) {   /* a display layer's */
        int vslot = s->vl_next, token = s->vl_token, pitch = s->vl_pitch, pw = s->vl_pw, ph = s->vl_ph, layout = s->vl_layout;
        unsigned char * f = (unsigned char *)s->vl_mem->start + (size_t)vslot * s->vl_frame;
        long long t0;
        int code = layout == 0 ? vp_find(s, &pic) : 0;   /* (decoded in a pool: shown there) */
        s->vbusy = 1;
        pthread_mutex_unlock(&lock);
        t0 = now_us();
        if (code) {
          long long c = now_us();
          vl_clean(pic.plane[0], (unsigned long)pic.stride[0] * (unsigned long)pic.height);
          vl_clean(pic.plane[1], (unsigned long)pic.stride[1] * (unsigned long)(pic.height / 2));
          vl_clean(pic.plane[2], (unsigned long)pic.stride[2] * (unsigned long)(pic.height / 2));
          c = now_us() - c;
          t0 = now_us() - t0;
          pthread_mutex_lock(&lock);
          s->vl_clean_us += c;
        } else {
          long long c = vl_copy(f, pitch, pw, ph, layout, &pic);
          t0 = now_us() - t0;
          pthread_mutex_lock(&lock);
          s->vl_clean_us += c;
        }
        s->vbusy = 0;
        s->vconvert_us += t0;
        while (!s->m.live && !s->vstop && gen == s->vgen && s->vstarted) {
          long long due;
          if (s->state != S_PLAYING) { timed_wait(&vwake, 50000); continue; }
          due = pic.pts - seen_us(s);
          if (due <= 1000) break;
          timed_wait(&vwake, due > 20000 ? 20000 : due);
        }
        if (s->vstop || gen != s->vgen) break;
        if (s->vl_token != token) continue;
        pthread_mutex_unlock(&lock);
        if (code ? vl_show_at(s, token, code, &pic) : vl_show(token, vslot, &pic)) {
          pthread_mutex_lock(&lock);
          if (s->vl_token == token) { s->vl_token = 0; mynos_log("mediad: session %d: the layer is gone: the ring's\n", s->id); }
          continue;
        }
        vp_hold(s, code);                  /* (the last two shown held, the display reads them) */
        pthread_mutex_lock(&lock);
        if (code) s->vp_direct++;
        s->vl_next = (vslot + 1) % s->vl_slots;
        if (s->vhdr) {                   /* (its header: what the owner reads) */
          s->vhdr[VR_LAYER] = 1;
          vring_show(s, s->vnext, pic.pts, pic.width, pic.height);
        }
        else s->vshown++;
        if (!s->vstarted) {
          s->vstarted = 1;
          if (!s->m.codec) { if (pic.pts > s->vclock + 500000) s->vclock = pic.pts; if (s->state == S_PLAYING) s->vsince = now_us(); }
        }
        continue;
      }
      if (!s->vshm) continue;
      slot = s->vnext;
      px = s->vpix + (size_t)slot * s->vw * s->vh;
      s->vbusy = 1;
      {
        int w = s->vw, h = s->vh;
        long long t0;
        pthread_mutex_unlock(&lock);
        t0 = now_us();
        vpicture_rgb_par(&pic, px, w, h, w, vcodec_cpus());   /* (in bands, one a processor) */
        mirror_slot(px, w, h, s->vhdr[VR_MIRROR] & 3);
        t0 = now_us() - t0;
        pthread_mutex_lock(&lock);
        s->vconvert_us += t0;
      }
      s->vbusy = 0;
      if (s->vnew) continue;                     /* (for the ring before: the next for the new) */
      conv = s->vhdr;
      /* its time: shown once the media's time reaches it */
      while (!s->m.live && !s->vstop && gen == s->vgen && s->vstarted) {
        long long due;
        if (s->state != S_PLAYING) { timed_wait(&vwake, 50000); continue; }
        due = pic.pts - seen_us(s);
        if (due <= 1000) break;
        timed_wait(&vwake, due > 20000 ? 20000 : due);
      }
      if (s->vstop || gen != s->vgen) break;
      vring_take(s);
      if (!s->vshm || s->vw * s->vh == 0) continue;
      /* (a new ring while it waited: the picture made again in it, its
         planes still the decoder's) */
      if (s->vhdr != conv) {
        int w = s->vw, h = s->vh;
        slot = s->vnext;
        px = s->vpix + (size_t)slot * w * h;
        s->vbusy = 1;
        pthread_mutex_unlock(&lock);
        vpicture_rgb_par(&pic, px, w, h, w, vcodec_cpus());
        mirror_slot(px, w, h, s->vhdr[VR_MIRROR] & 3);
        pthread_mutex_lock(&lock);
        s->vbusy = 0;
        if (s->vnew || s->vstop || gen != s->vgen) continue;
      }
      s->vhdr[VR_LAYER] = 0;              /* (in the ring: the owner draws it) */
      vring_show(s, slot, pic.pts, pic.width, pic.height);
      s->vnext = (slot + 1) % s->vslots;
      if (!s->vstarted) {
        s->vstarted = 1;
        /* (the clock from its start, 0 or a seek's: on from the first
           picture's time only past a gap of more than half a second, as
           the sound's; a page's position stays where it was while paused) */
        if (!s->m.codec) { if (pic.pts > s->vclock + 500000) s->vclock = pic.pts; if (s->state == S_PLAYING) s->vsince = now_us(); }
      }
    }
  }
  pthread_mutex_unlock(&lock);
  free(pkt);
  return NULL;
}

/* the video's thread stopped, its decoder and ring let go (under the
   lock, let go while the thread ends) */
static void video_stop(struct session * s)
{
  if (s->vthread_on) {
    s->vstop = 1;
    pthread_cond_broadcast(&vwake);
    pthread_mutex_unlock(&lock);
    pthread_join(s->vthread, NULL);
    pthread_mutex_lock(&lock);
    s->vthread_on = 0;
  }
  vdec_close(s->vdec);
  s->vdec = NULL;
  if (s->vshm) mynos_freeMsg(&s->vshm);
  if (s->vnew) mynos_freeMsg(&s->vnew);
}

/* the video's thread, once a ring is there: 0, or an error */
static const char * video_start(struct session * s)
{
  pthread_attr_t attr;
  const char * err = NULL;
  if (s->vthread_on) return NULL;
  if (!(s->vdec = vdec_open(s->m.vcodec, s->m.vconfig, s->m.vconfig_len, s->m.vwidth, s->m.vheight, vcodec_cpus(), s->owner > 0 ? s->owner : 0, &err))) return err;
  vdec_set_cookie(s->vdec, s);
  s->vstop = 0;
  s->vsince = -1;
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 1 << 20);
  if (pthread_create(&s->vthread, &attr, video_thread, s)) {
    vdec_close(s->vdec);
    s->vdec = NULL;
    return "mediad: no thread for the video";
  }
  s->vthread_on = 1;
  return NULL;
}

/* ---- requests ---- */

/* (in the order of their cases: a description numbers them so) */
static const wire_request_doc requests[] = {
  { 1, "can_play", "type:S", "S",
    "Whether a MIME type plays, with its codecs parameter: \"probably\", \"maybe\" or \"\" "
    "(canPlayType's answer)." },
  { 0, "open", "hint:S", "I",
    "A session for one media: its MIME type, or \"\" for mediad to sniff it from its bytes. "
    "Its number." },
  { 0, "feed", "(session:I,bytes:S)", "U",
    "The media's next bytes, in order (64 MB at most)." },
  { 0, "end", "session:I", "U", "All the media's bytes have been fed." },
  { 0, "info", "session:I",
    "((ready:I,container:S,codec:S),(rate:I,channels:I,duration:I))",
    "The media's format once its headers are read (ready 1): its container, codec, rate, "
    "channels and duration in ms (-1 unknown)." },
  { 0, "play", "session:I", "U", "The media plays (from where it paused)." },
  { 0, "pause", "session:I", "U", "The media pauses." },
  { 0, "volume", "(session:I,level:I)", "I",
    "The media's volume, 0 to 100 (-1: unchanged): the one in use." },
  { 0, "status", "session:I", "(state:I,time:I,error:S)",
    "The session's state (0 not played yet, 1 playing, 2 paused, 3 ended, 4 failed, 5 "
    "seeking), the time played in ms (the card's), and the error that failed it." },
  { 0, "wait", "session:I", "(state:I,time:I,error:S)",
    "Waits until the media has ended or failed: status then." },
  { 0, "close", "session:I", "U", "The session ends, its sound at once." },
  { 0, "seek", "(session:I,time:I)", "I",
    "The media goes to a time in ms (clamped to its duration), its sound queued dropped; "
    "playing or paused as before, an ended media paused. The byte offset to feed from next: "
    "the end of the bytes fed, or a place past or before them (fetched with a Range request), "
    "the bytes held dropped. Until the bytes that say the place have come, status says 5 "
    "(seeking)." },
  { 0, "live", "session:I", "U",
    "A live stream (a length not known, no Range): only a window of its bytes is held, "
    "those decoded dropped; it does not seek." },
  { 0, "route", "(session:I,node:I)", "U",
    "The session's sound into a Web Audio graph (webaudio/1's node: a "
    "MediaElementAudioSourceNode), not to soundd; node 0: to soundd again." },
  { 0, "vinfo", "session:I", "(codec:S,width:I,height:I)",
    "The media's video once its headers are read: its codec (\"\" none), the picture's size." },
  { 0, "vring", "((session:I,width:I),(height:I,slots:I))", "U",
    "The video's pictures, scaled to width x height, into the ring that follows this request, "
    "shared: a header of 16 words of 24 bits (the picture shown's sequence number, slot, time "
    "in ms (low 24 bits, high), the pictures shown, dropped, the picture's own width and "
    "height) in its first rows of width words, then each slot's pixels (0xRRGGBB). Each "
    "picture is shown at its time; another ring replaces the one before." },
  { 0, "mse_attach", "(session:I,source:I)", "U",
    "The session plays a page's MediaSource (mse/1's object: its SourceBuffers' track buffers), "
    "not bytes fed; its end, the MediaSource's end of stream." },
  { 0, "room", "(session:I,length:I)", "(offset:I,room:I)",
    "Where the media's bytes are wanted next, and how many it takes now (0: full, or all "
    "fed); length: the media's, as the client knows it (-1 not). A client that asks feeds "
    "with feed_at, from that offset: mediad then holds only a window of a long media, "
    "and its readers jump (a seek back, an index at the end)." },
  { 0, "feed_at", "((session:I,offset:I),bytes:S)", "(offset:I,room:I)",
    "The media's bytes at an offset: kept if it is the one wanted (else dropped). Where "
    "they are wanted next, and the room, as room says." },
  { 0, "tags", "session:I", "(title:S,artist:S,album:S)",
    "The media's tags, once its headers are read, as its file says them (ID3v2, Vorbis "
    "comments, MP4's ilst, Matroska's Tags, WAV's INFO), in UTF-8: \"\" none." },
  { 0, "spectrum", "session:I", "S",
    "The sound heard now, its frequencies: 32 bands, log-spaced from 40 Hz to 16 kHz, each a "
    "byte (0: -72 dB or less, 255: full scale), from the 2048 frames before the card's place "
    "(the first answer starts keeping them: zeros at first)." },
  { 0, "rtc_attach", "(session:I,token:I)", "U",
    "The session plays a call's received video (rtcd's stream, its token), VP8, live: "
    "each picture shown once decoded, no sound, no end." },
  { 0, "camera_attach", "session:I", "U",
    "The session shows the camera's pictures (camera/1's, opened while something shows or "
    "sends them), live: no sound, no end. The caller asked the user (getUserMedia)." },
  { 0, "vlayer", "(session:I,token:I)", "U",
    "The video's pictures go to a display layer (display/1's video_layer token), as they are "
    "decoded, the display controller scaling them; the ring's header still says each picture "
    "shown, its word 9 where: 1 the layer (its pixels not drawn), 0 the ring (a picture the "
    "layer cannot take, or the layer failed: said in the log; the owner draws it). Token 0: "
    "the ring's pictures again." },
  /* (24 to 27: encode.c) */
  { 0, "encode_open",
    "(((format:S,sample:S),(rate:I,channels:I)),((bitrate:I,quality:I),tags:L<(name:S,value:S)>))",
    "(encoding:I,bytes:S)",
    "Sound to encode for a file: format mp3; samples s16 or f32 (little-endian, the channels' "
    "one after the other), 1 or 2 channels, a rate of the format's (never converted here); "
    "bitrate in kbit/s, or 0: variable, of a quality from 0 (the best) to 9. Tags in UTF-8: "
    "title, artist, album, album_artist, track, date, genre, composer, comment, cover (a JPEG, "
    "PNG or GIF file's bytes). The encoding's number, and the file's first bytes." },
  { 0, "encode", "(encoding:I,samples:S)", "S",
    "The next samples (whole frames, 1 MB at most): the file's next bytes, \"\" when none came "
    "out yet." },
  { 0, "encode_end", "encoding:I", "(bytes:S,(offset:I,again:S))",
    "No more samples: the file's last bytes, and those to write again at an offset of it, once "
    "it is written (its length, for players: \"\" none). The encoding is over." },
  { 0, "encode_close", "encoding:I", "U", "The encoding given up." },
  { 0, "play_on", "(session:I,(service:S,pass:S))", "U",
    "The session's sound on another sound service than this machine's (sound/1: an X screen's, "
    "another machine's), before it plays, with a pass its program asked it (sound/1's pass). That "
    "service lost, the media goes on silently." },
  { 1, "hw_video", "U", "L<(codec:S,((max_width:I,max_height:I),(profiles:I,rate:I)))>",
    "The videos this machine decodes in hardware (its drivers' decode/1 and decode-hevc/1), each: "
    "its codec (h264, hevc), the largest picture, its profiles (H.264's: 1 baseline, 2 main, 4 high; "
    "0 not said) and the pixels a second it keeps up with (0 not said). None: in software only "
    "(MEDIA_HW=0 too)." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "Media (mediad, in C): MP3, Vorbis, Opus, FLAC, AAC and WAV, in Ogg, WebM, MP4 or their "
    "own files, decoded and played through soundd, for Ariadne and any program; MP3 encoded.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

static struct session * owned(int ch, int id, int caller)
{
  int i;
  for (i = 0; i < MAXSESSION; i++)
    if (sessions[i].used && sessions[i].id == id) {
      if (sessions[i].owner != caller) { reply_error(ch, "not your session"); return NULL; }
      return &sessions[i];
    }
  reply_error(ch, "no such session");
  return NULL;
}

#define END() do { if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return; } } while (0)

/* webaudio/1's call: its operation, numbers and blobs to wa_call; its
   answer back */
typedef int (*object_call)(int owner, int group, const char * op, const struct wa_args * a, struct wa_out * o);
static void objects(int ch, wire_reader * r, int caller, object_call call);
static void webaudio(int ch, wire_reader * r, int caller) { objects(ch, r, caller, wa_call); }

/* mse/1's calls (Media Source Extensions: mse.c), as webaudio/1's */
static void mse(int ch, wire_reader * r, int caller)
{
  objects(ch, r, caller, mse_call);
  pthread_cond_broadcast(&vwake);                  /* (frames for a video waiting) */
}

static void objects(int ch, wire_reader * r, int caller, object_call call)
{
  char op[48];
  double nums[64];
  const char * blobs[WA_MAXCH + 2];
  unsigned int blen[WA_MAXCH + 2];
  struct wa_args a;
  struct wa_out o;
  long long k, nn, nb;
  wire_writer w;
  int i, group;
  int request = (int)wire_get_int(r), who = caller;    /* 0 call; 1 call_for: the process it is for, last */
  wire_get_cstring(r, op, sizeof op);
  group = (int)wire_get_int(r);
  nn = wire_get_int(r);
  if (nn < 0 || nn > 64) { reply_error(ch, "webaudio: too many numbers"); return; }
  for (k = 0; k < nn; k++) nums[k] = wire_get_float(r);
  nb = wire_get_int(r);
  if (nb < 0 || nb > WA_MAXCH + 2) { reply_error(ch, "webaudio: too many blobs"); return; }
  for (k = 0; k < nb; k++) blobs[k] = wire_get_string(r, &blen[k]);
  if (request == 1) {
    who = (int)wire_get_int(r);
    if (mynos_userOf(caller) != 0) who = caller;   /* (jsd's word is taken: the system's) */
  }
  wa_mic_for(who);
  if (r->error || !wire_at_end(r)) { reply_error(ch, "malformed request"); return; }
  a.nn = (int)nn; a.n = nums; a.nb = (int)nb; a.b = blobs; a.blen = blen;
  if (call(caller, group, op, &a, &o) < 0) { reply_error(ch, o.error); wa_out_free(&o); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, o.nn);
  for (i = 0; i < o.nn; i++) wire_put_float(&w, o.n[i]);
  wire_put_int(&w, o.nb);
  for (i = 0; i < o.nb; i++) wire_put_string(&w, o.b[i], o.blen[i]);
  send_reply(ch, &w);
  wa_out_free(&o);
  /* (a context resumed, a source started: the player's turn now, not after
     its idle second) */
  pthread_cond_signal(&wake);
}

/* ---- a call's received video (rtcd's rings, ../rtc/rtc_vring.h): a
   session attached to one (rtc_attach) plays its frames, VP8, live: no
   sound, no end, each picture shown once decoded ---- */

#define RTC_VLENT 64
static struct { double token; mynos_msg_t * m; } rtc_vlent[RTC_VLENT];

struct rplay {
  double token;
  struct rtc_vring * v;                  /* (NULL: rtcd took it back) */
  unsigned char * buf;
  size_t cap;
  uint32_t last_ts;
  long long pts;                         /* (the last frame's, in us) */
  int started;
};

static int rtc_open(struct media * m)
{
  struct rplay * p = m->st;
  const uint8_t * f;
  uint32_t ts, flags;
  int n;
  if (!p->v) return media_fail(m, "the call's video ended");
  /* (its first key frame: the picture's size) */
  while ((n = rtc_vpeek(p->v, &f, &ts, &flags)) >= 0) {
    if ((flags & RTC_VKEY) && n >= 10 && f[3] == 0x9d && f[4] == 0x01 && f[5] == 0x2a) {
      m->vcodec = VCODEC_VP8;
      m->vwidth = (f[6] | f[7] << 8) & 0x3FFF;
      m->vheight = (f[8] | f[9] << 8) & 0x3FFF;
      m->codec = NULL;                    /* (video alone: a timeline of milliseconds) */
      m->rate = 1000;
      m->channels = 2;
      m->duration = -1;
      m->live = 1;
      return MEDIA_OK;
    }
    rtc_vnext(p->v, (uint32_t)n);
  }
  return MEDIA_MORE;
}

static int rtc_decode(struct media * m) { (void)m; return MEDIA_MORE; }

static void rtc_close(struct media * m)
{
  struct rplay * p = m->st;
  if (!p) return;
  if (p->v) __atomic_store_n(&p->v->reading, 0, __ATOMIC_RELEASE);
  free(p->buf);
  free(p);
  m->src->ended = 0;
}

static int rtc_seek(struct media * m, long long frame, size_t * need) { (void)m; (void)frame; (void)need; return MEDIA_OK; }

/* the next frame, copied (the ring's place given back at once); its time
   from its RTP timestamp (90 kHz) */
static int rtc_video(struct media * m, struct vpacket * pk)
{
  struct rplay * p = m->st;
  const uint8_t * f;
  uint32_t ts, flags;
  int n;
  if (!p->v) return MEDIA_END;
  if ((n = rtc_vpeek(p->v, &f, &ts, &flags)) < 0) return MEDIA_MORE;
  if ((size_t)n > p->cap) {
    unsigned char * b = realloc(p->buf, (size_t)n);
    if (!b) { rtc_vnext(p->v, (uint32_t)n); return MEDIA_MORE; }
    p->buf = b;
    p->cap = (size_t)n;
  }
  memcpy(p->buf, f, (size_t)n);
  rtc_vnext(p->v, (uint32_t)n);
  if (p->started) p->pts += (long long)(int32_t)(ts - p->last_ts) * 100 / 9;
  p->started = 1;
  p->last_ts = ts;
  pk->data = p->buf;
  pk->len = (size_t)n;
  pk->pts = p->pts;
  pk->key = (flags & RTC_VKEY) != 0;
  return MEDIA_OK;
}

static const struct format format_rtc = { "rtc", rtc_open, rtc_decode, rtc_close, rtc_seek, rtc_video };

static int rtc_attach(struct media * m, double token, const char ** err)
{
  struct rplay * p;
  int i;
  for (i = 0; i < RTC_VLENT && !(rtc_vlent[i].m && rtc_vlent[i].token == token); i++) ;
  if (i == RTC_VLENT) { *err = "rtc_attach: no such video stream"; return -1; }
  if (!(p = calloc(1, sizeof *p))) { *err = "mediad: out of memory"; return -1; }
  p->token = token;
  p->v = (struct rtc_vring *)rtc_vlent[i].m->start;
  if (__atomic_load_n(&p->v->reading, __ATOMIC_ACQUIRE)) { free(p); *err = "rtc_attach: the video stream is shown already"; return -1; }
  rtc_vflush(p->v);
  __atomic_store_n(&p->v->want_key, 1, __ATOMIC_RELEASE);
  __atomic_store_n(&p->v->reading, 1, __ATOMIC_RELEASE);
  m->st = p;
  m->fmt = &format_rtc;
  m->duration = -1;
  m->limit = -1;
  m->target = -1;
  return 0;
}

/* the rings lent: their messages, freed when rtcd takes them back */
#define RTC_LENT 64
static struct { double token; mynos_msg_t * m; } rtc_lent[RTC_LENT];
/* (and the rings for the video sent) */
static struct { double token; mynos_msg_t * m; } cam_lent[RTC_VLENT];

static void rtcring(int ch, wire_reader * r)
{
  int kind = (int)wire_get_int(r), i;
  double token = wire_get_float(r);
  if (r->error || !wire_at_end(r)) { reply_error(ch, "malformed request"); return; }
  if (kind == 0) {
    mynos_msg_t * m = NULL;
    unsigned int got;
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    for (i = 0; i < RTC_LENT && rtc_lent[i].m; i++) ;
    if ((int)got < 0 || !m || i == RTC_LENT || wa_rtc_attach(token, m->start, m->size) < 0) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "rtcring: no ring");
      return;
    }
    rtc_lent[i].token = token; rtc_lent[i].m = m;
  } else if (kind == 1) {
    wa_rtc_detach(token);
    for (i = 0; i < RTC_LENT; i++)
      if (rtc_lent[i].m && rtc_lent[i].token == token) mynos_freeMsg(&rtc_lent[i].m);
  } else if (kind == 2) wa_rtc_mic();
  else if (kind == 3) {                            /* (a video stream's ring) */
    mynos_msg_t * m = NULL;
    unsigned int got;
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    for (i = 0; i < RTC_VLENT && rtc_vlent[i].m; i++) ;
    if ((int)got < 0 || !m || i == RTC_VLENT || m->size < sizeof(struct rtc_vring)
        || ((struct rtc_vring *)m->start)->magic != RTC_VRING_MAGIC) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "rtcring: no video ring");
      return;
    }
    rtc_vlent[i].token = token; rtc_vlent[i].m = m;
  } else if (kind == 4) {
    /* (its sessions: the stream ended, their last picture stays) */
    for (i = 0; i < MAXSESSION; i++)
      if (sessions[i].used && sessions[i].m.fmt == &format_rtc && ((struct rplay *)sessions[i].m.st)->token == token)
        ((struct rplay *)sessions[i].m.st)->v = NULL;
    for (i = 0; i < RTC_VLENT; i++)
      if (rtc_vlent[i].m && rtc_vlent[i].token == token) mynos_freeMsg(&rtc_vlent[i].m);
  }
  else if (kind == 5) {                            /* (a ring for the video sent) */
    mynos_msg_t * m = NULL;
    unsigned int got;
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    for (i = 0; i < RTC_VLENT && cam_lent[i].m; i++) ;
    if ((int)got < 0 || !m || i == RTC_VLENT || camera_send_attach(token, m->start, m->size) < 0) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "rtcring: no camera ring");
      return;
    }
    cam_lent[i].token = token; cam_lent[i].m = m;
  } else if (kind == 6) {
    camera_send_detach(token);
    for (i = 0; i < RTC_VLENT; i++)
      if (cam_lent[i].m && cam_lent[i].token == token) mynos_freeMsg(&cam_lent[i].m);
  }
  else { reply_error(ch, "rtcring: unknown request"); return; }
  reply_unit(ch);
  pthread_cond_signal(&wake);
}

static void handle(int ch, const char * msg, unsigned int len, int caller)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  struct session * s;
  int kind, i;

  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    describe(ch);
    return;
  }
  if (!r.error && n == strlen(WEBAUDIO) && !memcmp(id, WEBAUDIO, n)) {
    webaudio(ch, &r, caller);
    return;
  }
  if (!r.error && n == strlen(MSE) && !memcmp(id, MSE, n)) {
    mse(ch, &r, caller);
    return;
  }
  if (!r.error && n == strlen(RTCRING) && !memcmp(id, RTCRING, n)) {
    /* (a ring that wants the microphone gets it: rtcd's only, which looks for whom) */
    if (mynos_userOf(caller) != 0) { reply_error(ch, "denied: rtcring/1 is rtcd's"); return; }
    rtcring(ch, &r);
    return;
  }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: mediad speaks " PROTOCOL ", " WEBAUDIO " and " MSE);
    return;
  }
  kind = (int)wire_get_int(&r);
  switch (kind) {
  case 0: {                                        /* can_play */
    char type[256];
    const char * t = wire_get_string(&r, &n);
    wire_writer w;
    END();
    if (n >= sizeof type) n = sizeof type - 1;
    memcpy(type, t, n);
    type[n] = 0;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_cstring(&w, media_can_play(type));
    send_reply(ch, &w);
    return;
  }
  case 1: {                                        /* open */
    const char * h = wire_get_string(&r, &n);
    END();
    for (i = 0; i < MAXSESSION && sessions[i].used; i++) ;
    if (i == MAXSESSION) { reply_error(ch, "too many sessions"); return; }
    s = &sessions[i];
    memset(s, 0, sizeof *s);
    s->used = 1;
    s->id = next_id++;
    s->owner = caller;
    if (n >= sizeof s->hint) n = sizeof s->hint - 1;
    memcpy(s->hint, h, n);
    s->m.src = &s->src;
    s->vsince = -1;
    s->vol = 100;
    s->waiter = -1;
    reply_int(ch, s->id);
    return;
  }
  case 2: {                                        /* feed */
    int sid = (int)wire_get_int(&r);
    const char * b = wire_get_string(&r, &n);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->src.ended) { reply_error(ch, "the media's bytes have ended"); return; }
    if (source_feed(&s->src, b, n) < 0) { reply_error(ch, "the media is too large (64 MB)"); return; }
    pthread_cond_signal(&wake);
    reply_unit(ch);
    return;
  }
  case 3: {                                        /* end */
    int sid = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    source_end(&s->src);
    pthread_cond_signal(&wake);
    reply_unit(ch);
    return;
  }
  case 4: {                                        /* info */
    int sid = (int)wire_get_int(&r);
    wire_writer w;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, s->m.opened);
    wire_put_cstring(&w, s->m.opened ? s->m.fmt->name : "");
    wire_put_cstring(&w, s->m.opened && s->m.codec ? s->m.codec : "");
    wire_put_int(&w, s->m.opened ? s->m.rate : 0);
    wire_put_int(&w, s->m.opened ? s->m.channels : 0);
    /* (a live stream's: none, whatever its first headers say) */
    wire_put_int(&w, s->m.opened && !s->src.live && s->m.duration >= 0 && s->m.rate > 0 ?
                 s->m.duration * 1000 / s->m.rate : -1);
    send_reply(ch, &w);
    return;
  }
  case 5: case 6: {                                /* play, pause */
    int sid = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->state == S_FAILED) { reply_error(ch, s->m.error ? s->m.error : "the media failed"); return; }
    if (s->state != S_ENDED) {
      int st = kind == 5 ? S_PLAYING : S_PAUSED;
      if (s->ring_open && s->primed && st != s->state) ring_pause(s, st == S_PAUSED);
      if (!s->m.codec && s->vstarted && st != s->state) {     /* (a video without sound: the clock) */
        if (st == S_PLAYING && s->vsince < 0) s->vsince = now_us();
        else if (st == S_PAUSED && s->vsince >= 0) { s->vclock += now_us() - s->vsince; s->vsince = -1; }
      }
      s->state = st;
      pthread_cond_signal(&wake);
      pthread_cond_broadcast(&vwake);
    }
    reply_unit(ch);
    return;
  }
  case 7: {                                        /* volume */
    int sid = (int)wire_get_int(&r), v = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (v >= 0) {
      s->vol = v > 100 ? 100 : v;
      if (s->far) far_volume(s->far, s->vol);
      else if (s->ring_open && !s->silent && !s->feed) mynos_sound_ring_volume(&s->ring, s->vol);
    }
    reply_int(ch, s->vol);
    return;
  }
  case 8: {                                        /* status */
    int sid = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    reply_status(ch, s);
    return;
  }
  case 9: {                                        /* wait */
    int sid = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->state == S_ENDED || s->state == S_FAILED) { reply_status(ch, s); return; }
    if (s->waiter >= 0) { reply_error(ch, "the session is waited for already"); return; }
    s->waiter = ch;                                /* answered by finish */
    return;
  }
  case 10: {                                       /* close */
    int sid = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    drop(s);
    reply_unit(ch);
    return;
  }
  case 11: {                                       /* seek */
    int sid = (int)wire_get_int(&r);
    long long t = wire_get_int(&r);
    size_t need = (size_t)-1;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->state == S_FAILED) { reply_error(ch, s->m.error ? s->m.error : "the media failed"); return; }
    if (s->src.live) { reply_error(ch, "a live stream does not seek"); return; }
    close_ring(s);                                 /* its sound dropped */
    s->decoded_all = 0;
    s->written = 0;
    s->base = -1;
    s->seek_ms = t < 0 ? 0 : t;
    if (s->state == S_ENDED) s->state = S_PAUSED;
    s->seeking = 1;
    s->aend = 0;
    s->vgen++;                                     /* (the video from there) */
    s->vended = 0;
    s->vstarted = 0;
    s->vclock = s->seek_ms * 1000;
    s->vsince = -1;
    pthread_cond_broadcast(&vwake);
    /* (the headers read now if they can be: a jump is told only here) */
    if (open_now(s) < 0 || (s->m.opened && seek_now(s, 1, &need) < 0)) {
      reply_error(ch, s->m.error ? s->m.error : "the seek failed");
      return;
    }
    pthread_cond_signal(&wake);
    reply_int(ch, (long long)s->src.next);
    return;
  }
  case 13: {                                       /* route */
    int sid = (int)wire_get_int(&r), node = (int)wire_get_int(&r);
    struct wa_feed * f = NULL;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (node > 0 && !(f = wa_feed_of(node))) { reply_error(ch, "no such MediaElementAudioSourceNode"); return; }
    if (s->ring_open) {
      /* (switched while it plays: from the decoder's place, the sound
         queued dropped) */
      if (s->base >= 0) s->base += s->written * kk(s);
      s->written = 0;
      close_ring(s);
    }
    wa_feed_release(s->feed);
    s->feed = f;
    pthread_cond_signal(&wake);
    reply_unit(ch);
    return;
  }
  case 28: {                                       /* play_on */
    int sid = (int)wire_get_int(&r);
    unsigned int pn;
    const char * name = wire_get_string(&r, &n), * pass = wire_get_string(&r, &pn);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->ring_open || s->far) { reply_error(ch, "the session's sound has begun"); return; }
    if (!(s->far = far_new(name, n, pass, pn))) { reply_error(ch, "no such sound service"); return; }
    reply_unit(ch);
    return;
  }
  case 29: {                                       /* hw_video */
    struct vcodec_hwcaps c[8];
    wire_writer w;
    int i, k;
    END();
    k = vcodec_hw_video(c, 8);
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, k);
    for (i = 0; i < k; i++) {
      wire_put_cstring(&w, c[i].codec);
      wire_put_int(&w, c[i].width);
      wire_put_int(&w, c[i].height);
      wire_put_int(&w, c[i].profiles);
      wire_put_int(&w, c[i].rate);
    }
    send_reply(ch, &w);
    return;
  }
  case 12: {                                       /* live */
    int sid = (int)wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    s->src.live = 1;
    s->live_log_ms = 600000;
    mynos_log("mediad: session %d is a live stream\n", s->id);
    reply_unit(ch);
    return;
  }
  case 14: {                                       /* vinfo */
    int sid = (int)wire_get_int(&r);
    wire_writer w;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_cstring(&w, s->m.opened && s->m.vcodec ? vcodec_name(s->m.vcodec) : "");
    wire_put_int(&w, s->m.opened ? s->m.vwidth : 0);
    wire_put_int(&w, s->m.opened ? s->m.vheight : 0);
    send_reply(ch, &w);
    return;
  }
  case 15: {                                       /* vring */
    int sid = (int)wire_get_int(&r), w = (int)wire_get_int(&r), h = (int)wire_get_int(&r), n = (int)wire_get_int(&r);
    mynos_msg_t * m = NULL;
    unsigned int got;
    const char * err;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (w < 1 || h < 1 || w > 4096 || h > 4096 || n < 2 || n > 8) { reply_error(ch, "vring: a size of 1 to 4096, 2 to 8 slots"); return; }
    if (!s->m.opened || !s->m.vcodec) { reply_error(ch, "vring: no video (yet)"); return; }
    /* the ring: the next message, shared (the lock let go meanwhile) */
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if ((int)got < 0 || !m || m->size < ((size_t)VR_ROWS(w) + (size_t)n * h) * w * 4 || !s->used || s->id != sid) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "vring: no ring of that size");
      return;
    }
    if (s->vnew) mynos_freeMsg(&s->vnew);
    s->vnew = m;
    s->vnew_w = w; s->vnew_h = h; s->vnew_slots = n;
    memset(m->start, 0, (size_t)VR_WORDS * 4);
    if (!s->vbusy) vring_take(s);
    if ((err = video_start(s))) { reply_error(ch, err); return; }
    pthread_cond_broadcast(&vwake);
    reply_unit(ch);
    return;
  }
  case 21: {                                       /* rtc_attach */
    int sid = (int)wire_get_int(&r);
    double token = (double)wire_get_int(&r);
    const char * err = NULL;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->m.opened || s->m.fmt) { reply_error(ch, "rtc_attach: the session has a media already"); return; }
    if (rtc_attach(&s->m, token, &err) < 0) { reply_error(ch, err); return; }
    reply_unit(ch);
    pthread_cond_signal(&wake);
    return;
  }
  case 23: {                                       /* vlayer */
    int sid = (int)wire_get_int(&r), token = (int)wire_get_int(&r);
    END();
    const char * err;
    if (!(s = owned(ch, sid, caller))) return;
    s->vl_token = token;
    if (!token && s->vl_mem) mynos_freeMsg(&s->vl_mem);
    s->vl_pw = s->vl_ph = 0;
    /* (the video's thread, as a ring starts it: a layer may be all there is) */
    if (token && (err = video_start(s))) { reply_error(ch, err); return; }
    reply_unit(ch);
    pthread_cond_broadcast(&vwake);
    return;
  }
  case 22: {                                       /* camera_attach */
    int sid = (int)wire_get_int(&r);
    const char * err = NULL;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (mynos_inFront(caller) != 1) { reply_error(ch, "denied: the camera is for who sits here"); return; }
    if (s->m.opened || s->m.fmt) { reply_error(ch, "camera_attach: the session has a media already"); return; }
    if (camera_attach(&s->m, caller, &err) < 0) { reply_error(ch, err); return; }
    reply_unit(ch);
    pthread_cond_signal(&wake);
    return;
  }
  case 16: {                                       /* mse_attach */
    int sid = (int)wire_get_int(&r), id = (int)wire_get_int(&r);
    const char * err = NULL;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->m.opened || s->m.fmt) { reply_error(ch, "mse_attach: the session has a media already"); return; }
    if (mse_attach(&s->m, id, &err) < 0) { reply_error(ch, err); return; }
    reply_unit(ch);
    pthread_cond_signal(&wake);
    return;
  }
  case 19: {                                       /* tags */
    int sid = (int)wire_get_int(&r);
    wire_writer w;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_cstring(&w, s->m.tag[0] ? s->m.tag[0] : "");
    wire_put_cstring(&w, s->m.tag[1] ? s->m.tag[1] : "");
    wire_put_cstring(&w, s->m.tag[2] ? s->m.tag[2] : "");
    send_reply(ch, &w);
    return;
  }
  case 20: {                                       /* spectrum */
    int sid = (int)wire_get_int(&r);
    unsigned char bands[SPECTRUM_BANDS];
    wire_writer w;
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (!s->hist) s->hist = calloc(HIST, sizeof *s->hist);
    spectrum(s, bands);
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_string(&w, (const char *)bands, SPECTRUM_BANDS);
    send_reply(ch, &w);
    return;
  }
  case 17:                                         /* room */
  case 18: {                                       /* feed_at */
    int sid = (int)wire_get_int(&r);
    long long a = wire_get_int(&r);
    const char * b = NULL;
    wire_writer w;
    if (kind == 18) b = wire_get_string(&r, &n);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->src.live) { reply_error(ch, "a live stream is fed with feed"); return; }
    /* (from now on the client follows the source: a window, jumps) */
    s->src.jumps = 1;
    if (kind == 17 && a >= 0) source_length(&s->src, (size_t)a);
    if (kind == 18 && n > 0 && a >= 0 && (size_t)a == s->src.next && !s->src.ended) {
      /* (past the room: refused, the client asks again later) */
      if (n <= source_room(&s->src) && source_feed(&s->src, b, n) == 0) {
        if (s->src.eof_known && s->src.next >= s->src.eof) s->src.ended = 1;
        pthread_cond_signal(&wake);
      }
    }
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_int(&w, (long long)s->src.next);
    wire_put_int(&w, (long long)source_room(&s->src));
    send_reply(ch, &w);
    return;
  }
  default:
    reply_error(ch, "unknown request");
  }
}

/* media/1's encode_open, encode, encode_end or encode_close: its number;
   -1 another request */
static int encoding_kind(const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  long long k;
  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) return -1;
  k = wire_get_int(&r);
  return !r.error && k >= ENCODE_FIRST && k <= ENCODE_LAST ? (int)k : -1;
}

int main(void)
{
  pthread_attr_t attr;
  pthread_t t;
  int port = mynos_registryRegister(SERVICE);
  vcodec_buffers(&vp_ops);              /* (VP9's and AV1's pictures in a layer's pools, when it has them) */
  if (port < 0) {
    mynos_log("mediad: cannot register (%d)\n", port);
    return 1;
  }
  wa_set_sink(&wa_sink);
  camera_start();
  /* the decoders want more stack than a thread's default */
  pthread_attr_init(&attr);
  pthread_attr_setstacksize(&attr, 1 << 20);
  if (pthread_create(&t, &attr, player, NULL)) {
    mynos_log("mediad: no player thread\n");
    return 1;
  }
  mynos_log("mediad: MP3, Vorbis, Opus, FLAC, %sWAV; Ogg, WebM, MP4; MP3 encoded; service %s\n",
            MEDIA_PATENTED ? "AAC, " : "", SERVICE);
  for (;;) {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port), caller, kind;
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    caller = mynos_channelPeer(ch);
    kind = encoding_kind(m->start, m->size);
    if (kind >= 0) {                     /* (not under the lock: encode.c answers) */
      encode_request(kind, ch, m, caller);
      continue;
    }
    pthread_mutex_lock(&lock);
    handle(ch, m->start, m->size, caller);
    pthread_mutex_unlock(&lock);
    mynos_freeMsg(&m);
  }
  return 0;
}
