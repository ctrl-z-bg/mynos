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
 * soundd: the sound server (mynos-7jn), in C, a driver (the io
 * privilege: "driver soundd" in init.rc). It drives a virtio sound card
 * (vsnd.c: QEMU's virtio-sound-pci, on every architecture), or a Sound
 * Blaster 16 at 0x220 (QEMU's -device sb16, v86's), or on a Raspberry
 * Pi 4 or 400 the HDMI's sound (hdmi.c, btq.12), and mixes what programs
 * play.
 *
 * The card reads its samples from the kernel's DMA area (mynos_dmaArea:
 * 64 KB of RAM below 16 MB, chosen at boot), by 16-bit auto-init DMA on
 * channel 5: two halves of BLOCK bytes, played in turn; the card's
 * interrupt (IRQ 5) at the end of each says which half to fill again,
 * with the next BLOCK bytes of the mix. The output is 44100 Hz, 16-bit,
 * stereo. A stream has its own rate (open: 22050 Hz, what programs have
 * always sent; open_at: 8000 to 96000), and the mix resamples it to the
 * card's, by linear interpolation (media.md, choice 5). When nothing
 * plays for 20 s the DMA pauses, and resumes with the next sound.
 *
 * Protocol "sound/1" (typed IPC): info, open a stream, write samples to
 * it (the request waits while the stream holds more than a second: the
 * pace of the music is the card's), close it (it ends when played) or
 * stop it (at once), a tone (a square wave, for beeps and games), the
 * volume; a stream's own volume, and its position: the frames of it
 * the card has played, the clock that a player's pictures follow. A
 * stream's samples come in write requests, or (open_shared) through a
 * ring shared with its program (mynos_sound.h): no request, no copy; the
 * mix reads the ring where soundd's own would be. A stream belongs to
 * the process that opened it, and goes when that process ends.
 *
 * Recording (mynos-o7p, sound.md's 8; a virtio card's input, a PC's HD
 * Audio's: its microphone, mynos-y4eq): one
 * program at a time, told to whoever asks (input); its samples wait here,
 * the last RECORD_SECONDS, resampled to its rate, until it reads them.
 * The card's input runs only meanwhile. A microphone may also be another
 * process's (uaudiod: a USB one; doc/decisions/usb.md, choice 5), which
 * offers it as a source: a ring as open_shared's, the other way round,
 * filled only while soundd wants it. A source, the last one offered,
 * comes before the card's own input.
 *
 * An output may be another process's too (uaudiod: a USB speaker or
 * headset; doc/decisions/usb.md, choice 5), offered as a sink: a ring as
 * open_shared's, the other way round, that a thread of soundd's keeps
 * SINK_AHEAD frames ahead of what its driver took. The last one offered
 * gets the mix; the card plays silence meanwhile, and the mix again once
 * the sink goes (unplugged). Without a card of its own, on a machine with
 * USB (a Pi 500 without a screen that takes sound), soundd stays: the
 * mix then goes nowhere, at the clock's pace, until a sink comes.
 *
 * On a PC's HD Audio (hda.c, mynos-gx3x.13: the controller and its
 * analog codec, the paths to its speaker and headphone pins found in its
 * widgets) the mix goes into two buffers of HDA_FRAMES that its DMA
 * plays in turn, as HDMI's below (buffer_thread).
 *
 * Over HDMI the mix is the same, at 44100 Hz, in
 * buffers of HDMI_FRAMES that a DMA channel plays in turn, refilled by
 * a thread that looks every 10 ms which one it plays; after two silent
 * buffers it stops refilling them (the DMA goes on, playing silence).
 *
 * On a virtio card, VSND_PERIODS periods of VSND_FRAMES are offered at
 * a time; each the card gives back (played) is mixed again and offered.
 * After 20 s of silence the stream stops (its periods kept), and starts
 * again with the next sound.
 *
 * Threads: requests (the main one), the card's interrupts (HDMI: the
 * DMA's watcher); one lock.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <time.h>
#include <sys/random.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_sound.h>
#include "hdmi.h"
#include "hda.h"
#include "vcout.h"
#include "vsnd.h"

#define SERVICE  "sound"
#define PROTOCOL "sound/1"

#define SB 0x220
#define DSP_RESET (SB + 0x6)
#define DSP_READ (SB + 0xA)
#define DSP_WRITE (SB + 0xC)
#define DSP_STATUS (SB + 0xE)
#define DSP_ACK16 (SB + 0xF)
#define MIXER_ADDR (SB + 0x4)
#define MIXER_DATA (SB + 0x5)
#define SB_IRQ 5

#define RATE 44100                 /* the card's */
#define OPEN_RATE 22050            /* a stream's from open (sound/1's first) */
#define MIN_RATE 8000
#define MAX_RATE 96000
#define BLOCK 8192                 /* bytes: 2048 frames, 46 ms */
#define FRAMES (BLOCK / 4)
#define MAXSTREAM 8
#define LAGMAX 8                   /* buffers mixed ahead of the card, at most */
#define MAXTONE 4
#define RECORD_SECONDS 2           /* of a recording not read yet, kept */
#define MAXSOURCE 4
/* 20 s of silence: pause. Not less: under QEMU with a real audio
   backend (PipeWire...) each pause and resume opens and closes the
   host's stream, and the machine stood still a moment each time (a
   game's beeps, a second apart) */
#define IDLE_BLOCKS 430

/* ---- the card ---- */

static int dsp_write(unsigned char v)
{
  int n;
  for (n = 0; n < 100000; n++)
    if (!(inportb(DSP_WRITE) & 0x80)) { outportb(DSP_WRITE, v); return 0; }
  return -1;
}

static int dsp_read(void)
{
  int n;
  for (n = 0; n < 100000; n++)
    if (inportb(DSP_STATUS) & 0x80) return inportb(DSP_READ);
  return -1;
}

static int dsp_reset(void)
{
  int n;
  outportb(DSP_RESET, 1);
  for (n = 0; n < 100; n++) inportb(DSP_STATUS);       /* more than 3 us */
  outportb(DSP_RESET, 0);
  for (n = 0; n < 1000; n++)
    if ((inportb(DSP_STATUS) & 0x80) && inportb(DSP_READ) == 0xAA) return 0;
  return -1;
}

static int mixer_read(int reg)
{
  outportb(MIXER_ADDR, reg);
  return inportb(MIXER_DATA);
}

/* 16-bit DMA, channel 5 (the second controller): the two halves,
   auto-init, memory to the card. Its addresses and counts are in words */
static void dma16_program(unsigned long phys, int bytes)
{
  unsigned long words = phys >> 1;
  int count = (bytes >> 1) - 1;
  outportb(0xD4, 0x05);                         /* mask channel 5 */
  outportb(0xD8, 0);                            /* the flip-flop: low byte first */
  outportb(0xD6, 0x59);                         /* single, auto-init, read, channel 1 */
  outportb(0xC4, words & 0xFF);
  outportb(0xC4, (words >> 8) & 0xFF);
  outportb(0xC6, count & 0xFF);
  outportb(0xC6, (count >> 8) & 0xFF);
  outportb(0x8B, (phys >> 16) & 0xFF);          /* the page: address bits 23-17 */
  outportb(0xD4, 0x01);                         /* unmask */
}

/* ---- streams, tones, the mix (under the lock) ---- */

struct stream {
  int used, id, owner, closing;
  int granter;                     /* a pass's: the program it plays for (0: none) */
  int paused;                      /* not mixed: its position stays */
  int rate, vol;                   /* its frames a second; its volume, 0 to 100 */
  short * q;                       /* stereo frames, a ring of cap frames: soundd's
                                      own (a second), or the shared one's */
  int cap, head, count;
  mynos_msg_t * shm;               /* open_shared: the ring, shared (q points in it) */
  struct mynos_sound_ring_header * hdr;
  unsigned int wait_level;         /* a shared stream's wait: answered at or below */
  unsigned int frac, step;         /* the mix's place between q[head] and the next
                                      (1/65536 of a frame), and its step a card's frame */
  /* its frames taken by the mix: all, and before each of the last mixes
     (before[0]: the last one's; the buffer the card plays now began at
     before[lag - 1]) */
  unsigned long long taken, before[LAGMAX];
  int waiting;                     /* a write's channel that waits, or -1 */
  int closer;                      /* close's channel, answered when played, or -1 */
  char * rest;                     /* what that write could not queue yet */
  unsigned int rest_len, rest_off;
};

/* a tone's phase: a cycle is 65536, it moves by step a sample (the
   frequency stays exact, not rounded to whole samples a period) */
struct tone { int used, step, left, phase; };

/* a pass: what a program gives a service that plays on its behalf (mediad)
   for this one to know who let it. Bound to who first shows it */
#define MAXPASS 64
static struct pass {
  char key[33];                    /* 16 random bytes, in hexadecimal; "" free */
  int granter, bearer;             /* bearer 0: not shown yet */
  int stream;                      /* the last one opened with it, 0 none */
  unsigned int age;
} passes[MAXPASS];
static unsigned int pass_age;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct stream streams[MAXSTREAM];
static struct tone tones[MAXTONE];
static int next_id = 1, volume = 80;
/* the microphone's level (input_volume): a USB one's driver makes it the
   device's own volume; a card's microphone is scaled, 75 as it hears */
static int in_level = 75;
static short * area;                 /* the DMA area, mapped */
static unsigned long area_phys;
static int playing = 0, started = 0, half = 0, idle = 0;
static unsigned long blocks = 0;
static int hdmi;                     /* the output is buffers its own thread fills: HDMI's
                                        (hdmi.c, vcout.c), HD Audio's (hda.c) */
static int vsnd;                     /* the output is a virtio card's (vsnd.c) */
static int vsnd_free[VSND_PERIODS], vsnd_nfree;  /* its periods not offered */
static int lag = 2;                  /* buffers mixed, the one the card plays the
                                        oldest: two halves (SB16, HDMI), or the
                                        virtio card's periods */
static long half_began;              /* when the card began the half it plays (ms) */
static int nocard;                   /* no card of our own: sinks only (USB) */
static char card_name[32];           /* the card's, in sound/1's devices */
static char card_what[240];          /* what was set up, as the log says it (sound/1's card) */
static int card_hda;                 /* the card a PC's HD Audio: its codec driven, hda_codecs's last */
/* the input and output preferred (sound.md's 10), by name: the card's, or
   a USB device's; "": the last offered, as before. Not there: the same */
static char pref_in[32], pref_out[32];

/* a source's or a sink's device's name, as its driver wrote it */
static void hdr_name(const struct mynos_sound_ring_header * h, char * out, size_t n)
{
  size_t i;
  for (i = 0; i < sizeof h->name && i + 1 < n && h->name[i]; i++) out[i] = h->name[i];
  out[i] = 0;
  if (!i) snprintf(out, n, "USB device %u", h->device);
}

static int named(const struct mynos_sound_ring_header * h, const char * want)
{
  char b[32];
  hdr_name(h, b, sizeof b);
  return !strcmp(b, want);
}

static int card_preferred(const char * pref) { return pref[0] && !strcmp(pref, card_name); }

/* the card has a microphone: a virtio card's input, a PC's HD Audio's
   (hda.c: built in or a jack's, mynos-y4eq) */
static int card_input(void) { return (vsnd && vsnd_has_input()) || (card_hda && hda_has_input()); }

/* an output another process offers (a USB speaker's): a ring of stereo
   frames at RATE that its driver takes */
#define MAXSINK 4
#define SINK_AHEAD (RATE / 25)       /* 40 ms mixed ahead of the driver */
struct sink {
  int used, id, owner, cap;
  mynos_msg_t * shm;
  struct mynos_sound_ring_header * hdr;
  short * q;
};
static struct sink sinks[MAXSINK];
static struct sink * active_sink;    /* the one the mix goes to, or NULL: the card */

static long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000L + t.tv_nsec / 1000000;
}

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "soundd: out of memory");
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

static void reply_int(int ch, int v)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  send_reply(ch, &w);
}

/* a shared stream: what its ring holds now (the program's counter read
   with acquire, then its frames) */
static unsigned int shared_held(struct stream * s)
{
  unsigned int written = __atomic_load_n(&s->hdr->written, __ATOMIC_ACQUIRE);
  unsigned int held = written - s->hdr->read;
  return held > (unsigned int)s->cap ? (unsigned int)s->cap : held;
}

/* frames a stream holds, not mixed yet */
static unsigned int held(struct stream * s)
{
  return s->shm ? shared_held(s) : (unsigned int)s->count;
}

/* queue frames (bytes of stereo 16-bit samples): how many bytes fit */
static unsigned int enqueue(struct stream * s, const char * data, unsigned int len)
{
  unsigned int frames = len / 4, room = s->cap - s->count, i;
  if (frames > room) frames = room;
  for (i = 0; i < frames; i++) {
    int at = (s->head + s->count + i) % s->cap;
    memcpy(&s->q[2 * at], data + 4 * i, 4);
  }
  s->count += frames;
  return frames * 4;
}

/* a waiting write: more of it queued; answered once all is. A shared
   stream's wait: answered once its ring holds no more than asked */
static void feed(struct stream * s)
{
  if (s->waiting < 0) return;
  if (s->shm) {
    if (shared_held(s) <= s->wait_level) { reply_unit(s->waiting); s->waiting = -1; }
    return;
  }
  s->rest_off += enqueue(s, s->rest + s->rest_off, s->rest_len - s->rest_off);
  if (s->rest_len - s->rest_off < 4) {
    free(s->rest);
    s->rest = NULL;
    reply_unit(s->waiting);
    s->waiting = -1;
  }
}

static void drop(struct stream * s)
{
  if (s->waiting >= 0) { reply_error(s->waiting, "the stream was stopped"); s->waiting = -1; }
  if (s->closer >= 0) { reply_unit(s->closer); s->closer = -1; }
  free(s->rest);
  s->rest = NULL;
  if (s->shm) mynos_freeMsg(&s->shm);
  else free(s->q);
  s->shm = NULL;
  s->hdr = NULL;
  s->q = NULL;
  s->used = 0;
}

/* a stream's program still there (a pid long gone: an error, a negative
   number, whose bits include MYNOS_PROC_ALIVE) */
static int owner_alive(int pid)
{
  int info = mynos_processInfo(pid);
  return info >= 0 && (info & MYNOS_PROC_ALIVE);
}

/* the next frames of the mix (stereo, 16-bit), into out; whether there
   was anything to play. A stream at another rate than the card's is
   resampled: between its frame at head and the next, linearly */
static int mix_frames(short * out, int frames)
{
  int f, i, any = 0;
  for (i = 0; i < MAXSTREAM; i++) {
    struct stream * s = &streams[i];
    if (!s->used) continue;
    memmove(s->before + 1, s->before, (LAGMAX - 1) * sizeof s->before[0]);
    s->before[0] = s->taken;
    if (s->shm) {                                  /* the ring, as the program left it */
      s->count = (int)shared_held(s);
      s->head = (int)(s->hdr->read % (unsigned int)s->cap);
    }
  }
  for (f = 0; f < frames; f++) {
    int l = 0, r = 0;
    for (i = 0; i < MAXSTREAM; i++) {
      struct stream * s = &streams[i];
      int al, ar, bl, br, next;
      if (!s->used || s->paused || s->count == 0) continue;
      al = s->q[2 * s->head];
      ar = s->q[2 * s->head + 1];
      if (s->frac && s->count > 1) {
        next = (s->head + 1) % s->cap;
        bl = s->q[2 * next];
        br = s->q[2 * next + 1];
        al += (int)(((long long)(bl - al) * s->frac) >> 16);
        ar += (int)(((long long)(br - ar) * s->frac) >> 16);
      }
      l += al * s->vol / 100;
      r += ar * s->vol / 100;
      s->frac += s->step;
      while (s->frac >= 65536 && s->count > 0) {
        s->frac -= 65536;
        s->head = (s->head + 1) % s->cap;
        s->count--;
        s->taken++;
      }
      if (s->count == 0) s->frac = 0;
      any = 1;
    }
    for (i = 0; i < MAXTONE; i++) {
      struct tone * t = &tones[i];
      int v;
      if (!t->used) continue;
      v = (t->phase < 32768) ? 6000 : -6000;
      l += v;
      r += v;
      t->phase = (t->phase + t->step) & 0xFFFF;
      if (--t->left <= 0) t->used = 0;
      any = 1;
    }
    l = l * volume / 100;
    r = r * volume / 100;
    out[2 * f] = l > 32767 ? 32767 : l < -32768 ? -32768 : l;
    out[2 * f + 1] = r > 32767 ? 32767 : r < -32768 ? -32768 : r;
  }
  /* streams: a shared ring's frames taken, for its program; their
     waiting writes go on; the closed and played go; those of processes
     that ended go too (every second or so) */
  for (i = 0; i < MAXSTREAM; i++) {
    struct stream * s = &streams[i];
    if (!s->used) continue;
    if (s->shm)
      __atomic_store_n(&s->hdr->read, s->hdr->read + (unsigned int)(s->taken - s->before[0]),
                       __ATOMIC_RELEASE);
    feed(s);
    if (s->closing && held(s) == 0 && s->waiting < 0) drop(s);
    else if (blocks % 22 == 0 && (!owner_alive(s->owner) || (s->granter && !owner_alive(s->granter)))) drop(s);
  }
  blocks++;
  return any;
}

/* the card's next frames: the mix, or silence while a sink takes it */
static int mix_into(short * out, int frames)
{
  if (active_sink) { memset(out, 0, (size_t)frames * 4); return 0; }
  return mix_frames(out, frames);
}

/* the next BLOCK bytes of the mix, into the card's half [h] */
static int mix(int h)
{
  return mix_into(area + h * (BLOCK / 2), FRAMES);
}

/* the frames of a stream that the card has played: those before the half
   it plays now, and of that half's, as many as the time since it began
   (the card's pace is its rate) */
static unsigned long long played(struct stream * s)
{
  unsigned long long began = s->before[lag - 1], in_half = s->before[lag - 2] - began, more;
  long t;
  if (active_sink) {                          /* what the sink's ring holds is not heard yet */
    unsigned long long back = (unsigned long long)(active_sink->hdr->written -
                                __atomic_load_n(&active_sink->hdr->read, __ATOMIC_ACQUIRE)) * s->rate / RATE;
    return s->taken > back ? s->taken - back : 0;
  }
  if (nocard || !playing) return s->taken;    /* paused: after silence, all heard */
  t = now_ms() - half_began;
  if (t < 0) t = 0;
  more = (unsigned long long)t * (unsigned long long)s->rate / 1000;
  return began + (more < in_half ? more : in_half);
}

/* something to play: the card starts, or resumes */
static void play(void)
{
  if (playing) return;
  idle = 0;
  if (hdmi || nocard) { playing = 1; return; }  /* its watcher mixes again; or soundd's own */
  if (vsnd) {
    /* its periods not offered: mixed and offered; the stream (stopped
       after silence, or never started) starts, those it kept first */
    while (vsnd_nfree > 0) {
      int p = vsnd_free[--vsnd_nfree];
      mix_into(vsnd_period(p), VSND_FRAMES);
      vsnd_offer(p);
    }
    vsnd_start();
    half_began = now_ms();
    playing = 1;
    return;
  }
  if (!started) {
    half = 0;
    mix(0);
    mix(1);
    dma16_program(area_phys, 2 * BLOCK);
    dsp_write(0x41);                              /* the output rate */
    dsp_write(RATE >> 8);
    dsp_write(RATE & 0xFF);
    dsp_write(0xB6);                              /* 16-bit, output, auto-init, FIFO */
    dsp_write(0x30);                              /* signed, stereo */
    dsp_write((BLOCK / 2 - 1) & 0xFF);            /* a half, in samples, less one */
    dsp_write((BLOCK / 2 - 1) >> 8);
    half_began = now_ms();
    started = 1;
  } else {
    /* the card resumes in the half it paused in (silence), then plays
       the other: the new sound goes there at once */
    mix(half ^ 1);
    dsp_write(0xD6);                              /* continue 16-bit DMA */
    half_began = now_ms();
  }
  playing = 1;
}

static void * irq_thread(void * arg)
{
  int sem = (int)(long)arg;
  for (;;) {
    if (mynos_P(sem) < 0) return NULL;
    inportb(DSP_ACK16);                           /* the card's interrupt, seen */
    pthread_mutex_lock(&lock);
    half_began = now_ms();
    if (playing) {
      /* the half just played is filled again; after 20 s of silence the
         card pauses (on silence it fills) */
      if (mix(half)) idle = 0;
      else if (++idle >= IDLE_BLOCKS) {
        dsp_write(0xD5);                          /* pause 16-bit DMA */
        playing = 0;
      }
      half ^= 1;
    }
    pthread_mutex_unlock(&lock);
  }
  return NULL;
}

/* an output of buffers a DMA plays in turn (HDMI's, hda.c's: as usbd's
   controllers, each its own file behind a few calls): the buffer the
   DMA has just left, filled again (the DMA has moved on when its
   current buffer changes); after two silent ones, no more mixing (the
   DMA goes on, playing the silence they hold) */
struct buffered {
  int frames;
  int (*current)(void);
  void (*put)(int h, const short * pcm);
  void (*tick)(void);                   /* (now and then: a jack looked at), or NULL */
  void (*input)(void);                  /* (every turn, under the lock: what the input filled), or NULL */
};
static void hda_input(void);
static const struct buffered hdmi_out = { HDMI_FRAMES, hdmi_current, hdmi_put, NULL, NULL };
static const struct buffered hda_out = { HDA_FRAMES, hda_current, hda_put, hda_tick, hda_input };

static void * buffer_thread(void * arg)
{
  const struct buffered * o = arg;
  short * pcm = malloc((size_t)o->frames * 4);
  int cur = 0;
  /* how late the thread looked, while sound goes out: its longest gap
     between two looks, in the log every 5 s when more than half a
     buffer (a buffer's time and more: a refill missed, a buffer played
     twice; the ASUS X501U's stutter) */
  long last = now_ms(), window = last, gap_max = 0, buffer_ms = (long)o->frames * 1000 / RATE;
  int missed = 0;
  if (!pcm) return NULL;
  for (;;) {
    int h;
    long t;
    mynos_sleep(10000);
    t = now_ms();
    if (playing) {
      if (t - last > gap_max) gap_max = t - last;
      if (t - last > buffer_ms) missed++;
    }
    last = t;
    if (t - window >= 5000) {
      if (gap_max > buffer_ms / 2)
        mynos_log("soundd: the buffers looked at late: at most %ld ms apart in the last 5 s (a buffer is %ld ms), %d buffers missed\n",
                  gap_max, buffer_ms, missed);
      window = t; gap_max = 0; missed = 0;
    }
    if (o->tick) o->tick();
    if (o->input) { pthread_mutex_lock(&lock); o->input(); pthread_mutex_unlock(&lock); }
    h = o->current();
    if (h < 0 || h == cur) continue;
    pthread_mutex_lock(&lock);
    half_began = now_ms();
    if (playing) {
      if (mix_into(pcm, o->frames)) idle = 0;
      else if (++idle >= 2) playing = 0;        /* both buffers silent */
      o->put(cur, pcm);
    }
    pthread_mutex_unlock(&lock);
    cur = h;
  }
  return NULL;
}

/* HDMI through the VideoCore's firmware (vcout.c: a Zero 2 W's, a Pi
   3's): blocks of VC_FRAMES mixed by the clock, three ahead of what the
   screen plays; the firmware's stream stopped after three silent ones,
   started again with the next sound */
static void * vc_thread(void * arg)
{
  static short pcm[VC_FRAMES * 2];
  unsigned long long sent = 0;
  long t0 = 0;
  int on = 0, start = 0;
  (void)arg;
  for (;;) {
    long due;
    mynos_sleep(5000);
    pthread_mutex_lock(&lock);
    if (!playing) {
      pthread_mutex_unlock(&lock);
      if (on) { on = 0; vc_stop(); }
      continue;
    }
    if (!on) { on = 1; start = 1; t0 = now_ms(); sent = 0; }
    due = (now_ms() - t0) * RATE / 1000 + 3 * VC_FRAMES;
    if ((long)sent + VC_FRAMES > due) { pthread_mutex_unlock(&lock); continue; }
    half_began = now_ms();
    if (mix_into(pcm, VC_FRAMES)) idle = 0;
    else if (++idle >= 3) playing = 0;           /* three silent blocks */
    sent += VC_FRAMES;
    pthread_mutex_unlock(&lock);
    vc_write(pcm, VC_FRAMES);
    if (start) { start = 0; vc_start(); }
  }
  return NULL;
}

/* ---- recording (under the lock) ---- */

/* a microphone that another process offers */
struct source {
  int used, id, owner, rate, channels, cap;
  mynos_msg_t * shm;               /* its ring: stereo frames at its rate */
  struct mynos_sound_ring_header * hdr;
  const short * q;
  int waiting, told;               /* wanted's channel that waits, or -1; what it knows */
};
static struct source sources[MAXSOURCE];
static pthread_cond_t source_wanted = PTHREAD_COND_INITIALIZER;

static struct {
  int used, id, owner, rate;
  struct source * src;             /* the source it hears, or NULL: the card */
  short * q;                       /* the frames not read yet, a ring of cap */
  int cap, head, count;
  unsigned int lost;               /* frames dropped since the last read (not read in time) */
  unsigned int pos, step;          /* resampling: the next frame's place past the last
                                      card's frame (1/65536), and a frame's step */
  int l, r, begun;                 /* that last card's frame, once there is one */
  int skip;                        /* periods to throw away, after a start */
  int waiting, want;               /* a read's channel that waits, or -1; its frames */
} rec;
static int rec_free[VSND_PERIODS], rec_nfree;  /* the input's periods not with the card */
static unsigned long rec_blocks;

/* the duplex stream (sound.md's 9): one at a time, a virtio card's both ways */
#define DUPLEX_PERIODS 2                   /* periods with the card each way */
#define DUPLEX_LEAD (DUPLEX_PERIODS + 1)   /* output slot = input period + lead */
#define USB_AHEAD 8                        /* a USB sink's driver: its packets (a ms each) ahead of usbd */
#define USB_DRIVER_MS (USB_AHEAD + 2)      /* what it may take at once, and its turn (a ms) */
#define USB_QUEUE_MS 12                    /* usbd's output queue then (uaudiod's DUPLEX_QUEUE_MS) */
#define USB_MIC_MS 3                       /* the microphone's driver: its turn of 5 ms, half on average */
static struct {
  int used, id, owner, ch;
  int period;
  mynos_msg_t * shm;
  struct mynos_sound_duplex_header * hdr;
  float * in, * out;
  unsigned int in_count, out_next;
  short * mixbuf;                          /* the other streams' mix, added */
  int usb;                                 /* a USB interface's (its source and sink), not the card's */
  struct source * src;
  struct sink * snk;
  short * inbuf;                           /* (USB) an input period, as its source's ring holds it */
  int started;                             /* (USB) its input began: the periods counted from there */
  unsigned int hidden;                     /* frames of the round trip past the lead's: queues
                                              soundd does not see (USB: the sink's, uaudiod's, usbd's) */
} dx;

/* a read's answer: [n] frames, the oldest, and those lost before them */
static void reply_frames(int ch, int n)
{
  wire_writer w;
  char * b = malloc((size_t)n * 4 + 1);
  int i;
  if (!b) { reply_error(ch, "out of memory"); return; }
  for (i = 0; i < n; i++) memcpy(b + 4 * i, &rec.q[2 * ((rec.head + i) % rec.cap)], 4);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, b, (unsigned int)n * 4);
  wire_put_int(&w, rec.lost);
  free(b);
  rec.head = (rec.head + n) % rec.cap;
  rec.count -= n;
  rec.lost = 0;
  send_reply(ch, &w);
}

/* a source told whether its frames are wanted */
static void source_want(struct source * s, int on)
{
  __atomic_store_n(&s->hdr->wanted, on, __ATOMIC_RELEASE);
  if (s->waiting >= 0 && s->told != on) { reply_int(s->waiting, on); s->waiting = -1; }
  if (on) pthread_cond_signal(&source_wanted);
}

/* the last recording ended and why: said to its program if it was not waiting in
   a read just then */
static struct ended { int id, owner; char why[64]; } rec_ended, dx_ended;

/* the recording's end, for that reason: the microphone off */
static void rec_end_for(const char * why)
{
  if (!rec.used) return;
  if (rec.src) source_want(rec.src, 0);
  else if (vsnd) vsnd_rec_stop();
  else if (card_hda) hda_rec_stop();
  if (rec.waiting >= 0) reply_error(rec.waiting, why);
  rec_ended.id = rec.id;
  rec_ended.owner = rec.owner;
  snprintf(rec_ended.why, sizeof rec_ended.why, "%s", why);
  free(rec.q);
  memset(&rec, 0, sizeof rec);
  rec.waiting = -1;
}

static void rec_end(void) { rec_end_for("the recording was stopped"); }

/* a source's end (unplugged, or its process ended): a recording that
   hears it ends too, with an error, not with silence */
static void source_end(struct source * s)
{
  if (!s->used) return;
  if (rec.used && rec.src == s) rec_end_for("the microphone was unplugged");
  if (s->waiting >= 0) { reply_error(s->waiting, "the source ended"); s->waiting = -1; }
  if (s->shm) mynos_freeMsg(&s->shm);
  memset(s, 0, sizeof *s);
  s->waiting = -1;
}

/* the source to record from: the one preferred, the card if it is the
   one preferred (and records), else the last one offered; or NULL */
static struct source * source(void)
{
  struct source * best = NULL, * chosen = NULL;
  int i;
  for (i = 0; i < MAXSOURCE; i++) {
    struct source * s = &sources[i];
    if (!s->used || !s->shm) continue;
    if (!owner_alive(s->owner)) { source_end(s); continue; }
    if (!best || s->id > best->id) best = s;
    if (pref_in[0] && named(s->hdr, pref_in)) chosen = s;
  }
  if (chosen) return chosen;
  if (card_preferred(pref_in) && card_input()) return NULL;
  return best;
}

/* whether a program records now (one that ended does not) */
static int recording(void)
{
  if (rec.used && !owner_alive(rec.owner)) rec_end();
  return rec.used;
}

static void rec_put(int l, int r)
{
  int at;
  if (rec.count == rec.cap) {                      /* not read in time: the oldest goes */
    rec.head = (rec.head + 1) % rec.cap;
    rec.count--;
    rec.lost++;
  }
  at = (rec.head + rec.count++) % rec.cap;
  rec.q[2 * at] = (short)l;
  rec.q[2 * at + 1] = (short)r;
}

/* the card's frames, at RATE: resampled, linearly, as the mix does */
static void rec_take(const short * in, int frames)
{
  int f;
  for (f = 0; f < frames; f++) {
    int l = in[2 * f], r = in[2 * f + 1];
    if (!rec.src && in_level != 75) {              /* a card's microphone: its level */
      l = l * in_level / 75; r = r * in_level / 75;
      l = l > 32767 ? 32767 : l < -32768 ? -32768 : l;
      r = r > 32767 ? 32767 : r < -32768 ? -32768 : r;
    }
    if (!rec.begun) {                              /* the first: nothing before it */
      rec.begun = 1;
      rec.l = l;
      rec.r = r;
      continue;
    }
    while (rec.pos < 65536) {
      rec_put(rec.l + (int)(((long long)(l - rec.l) * rec.pos) >> 16),
              rec.r + (int)(((long long)(r - rec.r) * rec.pos) >> 16));
      rec.pos += rec.step;
    }
    rec.pos -= 65536;
    rec.l = l;
    rec.r = r;
  }
  if (rec.waiting >= 0 && rec.count >= rec.want) {
    int ch = rec.waiting;
    rec.waiting = -1;
    reply_frames(ch, rec.want);
  }
}

/* HD Audio's input buffers filled (every 10 ms, while it records): taken,
   the first thrown away (it may hold the bias's settling). An input that
   fills none for 5 s ends the recording, with an error: its program does
   not wait for ever. Counted only while soundd looks: a gap between two
   looks counts 50 ms at most (soundd itself held up, the whole machine
   under QEMU on a loaded host, is not a silent input). 5 s, not 2: QEMU's
   emulated input itself stalled 2 s and more on a host at a load of 15 to
   20 (a laptop's controller does not) */
static long hda_quiet, hda_looked;                 /* ms with nothing filled; the last look */
static void hda_input(void)
{
  int b, got = 0;
  long t = now_ms(), d = t - hda_looked;
  hda_looked = t;
  while ((b = hda_recorded()) >= 0) {
    got = 1;
    if (!rec.used || rec.src) continue;
    if (rec.skip > 0) rec.skip--;
    else rec_take(hda_rec_buffer(b), HDA_FRAMES);
    if (++rec_blocks % 22 == 0) recording();       /* (every second: its program ended?) */
  }
  if (got) hda_quiet = 0;
  else hda_quiet += d < 0 ? 0 : d > 50 ? 50 : d;
  if (rec.used && !rec.src && hda_quiet > 5000) {
    mynos_log("soundd: HD Audio's input filled nothing in 5 s: the recording ended\n");
    rec_end_for("the microphone gives nothing");
  }
}

/* a source's frames, every 10 ms while a recording hears it */
static void * source_thread(void * arg)
{
  unsigned int turns = 0;
  (void)arg;
  pthread_mutex_lock(&lock);
  for (;;) {
    struct source * s;
    unsigned int held, at, run;
    while (!rec.used || !rec.src) pthread_cond_wait(&source_wanted, &lock);
    s = rec.src;
    held = __atomic_load_n(&s->hdr->written, __ATOMIC_ACQUIRE) - s->hdr->read;
    if (held > (unsigned int)s->cap) held = s->cap;
    while (held > 0) {                             /* (in at most two runs) */
      at = s->hdr->read % s->cap;
      run = s->cap - at < held ? s->cap - at : held;
      rec_take(s->q + 2 * at, (int)run);
      __atomic_store_n(&s->hdr->read, s->hdr->read + run, __ATOMIC_RELEASE);
      held -= run;
    }
    if (++turns % 100 == 0 && recording() && !owner_alive(s->owner)) source_end(s);
    pthread_mutex_unlock(&lock);
    mynos_sleep(10000);
    pthread_mutex_lock(&lock);
  }
  return NULL;
}

/* ---- outputs that other processes offer: sinks ---- */

/* a sink gone: sink_choose follows at once (the lock held), which says
   where the sound goes now */
static void sink_end(struct sink * k)
{
  if (!k->used) return;
  if (k->shm) mynos_freeMsg(&k->shm);
  memset(k, 0, sizeof *k);
}

/* the sink the mix goes to: the last one offered whose process is there;
   back to the card (started again if something plays) when there is none */
static void sink_choose(void)
{
  struct sink * best = NULL, * chosen = NULL, * was = active_sink;
  int i;
  for (i = 0; i < MAXSINK; i++) {
    struct sink * k = &sinks[i];
    if (!k->used || !k->shm) continue;
    if (!owner_alive(k->owner)) { sink_end(k); continue; }
    if (!best || k->id > best->id) best = k;
    if (pref_out[0] && named(k->hdr, pref_out)) chosen = k;
  }
  /* (the one preferred; the card if preferred; else the last offered) */
  if (chosen) best = chosen;
  else if (card_preferred(pref_out) && !nocard) best = NULL;
  active_sink = best;
  if (best == was) return;
  if (best) mynos_log("soundd: the sound goes to process %d's output\n", best->owner);
  else {
    mynos_log("soundd: the sound goes to %s again\n", nocard ? "nowhere (no card)" : "the card");
    for (i = 0; i < MAXSTREAM; i++)
      if (streams[i].used) { play(); break; }  /* (the card may have paused meanwhile) */
  }
}

/* the sink's ring kept SINK_AHEAD frames ahead of its driver, every 5 ms;
   without a sink and a card, the mix taken at the clock's pace (nobody
   hears it: programs go on as if it played) */
static void * out_thread(void * arg)
{
  static short buf[2 * 512];
  long t0 = now_ms();
  unsigned long long done = 0;
  struct sink * was = NULL;
  unsigned int turns = 0;
  (void)arg;
  pthread_mutex_lock(&lock);
  for (;;) {
    struct sink * k;
    if (++turns % 200 == 0) sink_choose();       /* (every second: its process there?) */
    k = active_sink;
    if (k != was) { t0 = now_ms(); done = 0; was = k; }
    if (k && dx.used && dx.usb && dx.snk == k) ;   /* (the duplex stream fills it) */
    else if (k) {
      unsigned int w = k->hdr->written, held = w - __atomic_load_n(&k->hdr->read, __ATOMIC_ACQUIRE);
      int want = held > (unsigned int)k->cap ? 0 : SINK_AHEAD - (int)held;
      while (want > 0) {
        int at = (int)(w % (unsigned int)k->cap), n = want < 512 ? want : 512;
        if (n > k->cap - at) n = k->cap - at;
        mix_frames(k->q + 2 * at, n);
        w += (unsigned int)n;
        want -= n;
      }
      __atomic_store_n(&k->hdr->written, w, __ATOMIC_RELEASE);
    } else if (nocard) {
      unsigned long long due = (unsigned long long)(now_ms() - t0) * RATE / 1000;
      if (due > done + RATE) done = due - RATE;  /* (a second at most, after a stall) */
      while (done < due) {
        int n = due - done > 512 ? 512 : (int)(due - done);
        mix_frames(buf, n);
        done += (unsigned long long)n;
      }
    }
    pthread_mutex_unlock(&lock);
    mynos_sleep(5000);
    pthread_mutex_lock(&lock);
  }
  return NULL;
}

static int out_started;

static void out_start(void)
{
  pthread_t t;
  if (!out_started && pthread_create(&t, NULL, out_thread, NULL) == 0) out_started = 1;
}

/* the card's periods as they were (VSND_FRAMES, VSND_PERIODS), all of them
   free: after a duplex stream */
static void periods_back(void)
{
  int i;
  vsnd_set_period(VSND_FRAMES, VSND_PERIODS);
  vsnd_nfree = rec_nfree = 0;
  for (i = 0; i < VSND_PERIODS; i++) vsnd_free[vsnd_nfree++] = rec_free[rec_nfree++] = i;
  playing = 0;
}

static void sink_rate(struct sink * k, unsigned int rate);
static int room_watched;                           /* (room_thread runs) */
static void duplex_end(const char * why)
{
  if (!dx.used) return;
  mynos_log("soundd: the duplex stream of process %d ends (%s): %u periods, %u xruns, lead %u\n",
            dx.owner, why, dx.in_count, dx.hdr ? dx.hdr->xruns : 0, dx.hdr ? dx.hdr->lead : 0);
  dx_ended.id = dx.id;
  dx_ended.owner = dx.owner;
  snprintf(dx_ended.why, sizeof dx_ended.why, "%s", why);
  dx.used = 0;
  if (dx.ch >= 0) mynos_freeChannel(dx.ch);
  dx.ch = -1;
  if (dx.shm) mynos_freeMsg(&dx.shm);
  dx.shm = NULL; dx.hdr = NULL;
  free(dx.mixbuf); dx.mixbuf = NULL;
  free(dx.inbuf); dx.inbuf = NULL;
  if (dx.usb) {                                    /* the sink at soundd's mix again; the microphone off */
    if (dx.snk && dx.snk->used) { sink_rate(dx.snk, 0); __atomic_store_n(&dx.snk->hdr->ahead, 0, __ATOMIC_RELEASE); }
    if (dx.src && dx.src->used) source_want(dx.src, 0);
    dx.usb = 0; dx.src = NULL; dx.snk = NULL;
    return;
  }
  periods_back();
}

/* an output period of the duplex stream: its slot, if the program answered
   it in time (else silence, an xrun), with the other streams' mix added */
static void duplex_fill(short * out, int frames)
{
  unsigned int o = dx.out_next++, answered = __atomic_load_n(&dx.hdr->answered, __ATOMIC_ACQUIRE);
  int f, any;
  if ((int)(answered - o) > 0) {
    const float * q = dx.out + (o % MYNOS_SOUND_DUPLEX_SLOTS) * (unsigned int)dx.period * 2;
    for (f = 0; f < 2 * frames; f++) {        /* (x 32768: what came in goes out the same) */
      float v = q[f] * 32768.f;
      out[f] = v > 32767.f ? 32767 : v < -32768.f ? -32768 : (short)v;
    }
  } else {
    memset(out, 0, (size_t)frames * 4);
    if (o >= dx.hdr->lead) {
      __atomic_store_n(&dx.hdr->xruns, dx.hdr->xruns + 1, __ATOMIC_RELEASE);
      /* (the card's output runs further ahead of its input than the lead:
         one period more, as far as the rings allow; the round trip with it) */
      if (dx.hdr->lead < MYNOS_SOUND_DUPLEX_SLOTS - 2 && answered != 0) {
        __atomic_store_n(&dx.hdr->lead, dx.hdr->lead + 1, __ATOMIC_RELEASE);
        dx.hdr->round_trip = dx.hdr->lead * (unsigned int)dx.period + dx.hidden;
      }
    }
  }
  any = dx.usb ? 0 : mix_frames(dx.mixbuf, frames);   /* (a USB device's rate is not the mix's) */
  if (any)
    for (f = 0; f < 2 * frames; f++) {
      int v = out[f] + dx.mixbuf[f];
      out[f] = v > 32767 ? 32767 : v < -32768 ? -32768 : (short)v;
    }
}

/* an input period of the duplex stream: into its slot, counted, the
   program woken (a word on its channel); a program gone ends it */
static void duplex_take(const short * in, int frames)
{
  float * q = dx.in + (dx.in_count % MYNOS_SOUND_DUPLEX_SLOTS) * (unsigned int)dx.period * 2;
  unsigned int word;
  int f;
  for (f = 0; f < 2 * frames; f++) q[f] = in[f] * (1.f / 32768.f);
  for (; f < 2 * dx.period; f++) q[f] = 0.f;
  /* the lead the card's queue needs: its next output period is out_next,
     the program answers this input period's into slot in_count + lead (a
     card that takes output further ahead than thought: more, at once) */
  {
    unsigned int need = dx.out_next - dx.in_count;
    if ((int)need > (int)dx.hdr->lead && need < MYNOS_SOUND_DUPLEX_SLOTS - 1) {
      __atomic_store_n(&dx.hdr->lead, need, __ATOMIC_RELEASE);
      dx.hdr->round_trip = need * (unsigned int)dx.period + dx.hidden;
    }
  }
  dx.in_count++;
  __atomic_store_n(&dx.hdr->recorded, dx.in_count, __ATOMIC_RELEASE);
  word = dx.in_count;
  /* (not waited for: a send waits for its receiver otherwise, and the
     card's thread must never wait for a program) */
  if (mynos_send(dx.ch, &word, sizeof word, MYNOS_IPC_NONBLOCK) < 0 && !owner_alive(dx.owner)) {
    duplex_end("its program is gone");
    return;
  }
  if (dx.in_count % 64 == 0 && !owner_alive(dx.owner)) duplex_end("its program ended");
}

/* a duplex stream over a USB interface (sound.md's 9): every millisecond,
   the input periods its source's ring holds taken, and the sink kept
   DUPLEX_PERIODS periods ahead of its driver, as the card's queue: a
   period when it falls below, the program's if answered, else silence
   (an xrun, the lead raised) */
/* the sink's frames from those written next at that rate (0: soundd's mix) */
static void sink_rate(struct sink * k, unsigned int rate)
{
  __atomic_store_n(&k->hdr->rate_from, k->hdr->written, __ATOMIC_RELEASE);
  __atomic_store_n(&k->hdr->rate, rate, __ATOMIC_RELEASE);
}

/* (under the lock) a request that a shared ring follows, refused: the ring is
   taken first, or its sender waits for us to take it and we for it to take the
   answer, for ever */
static void refuse_ring(int ch, const char * why)
{
  mynos_msg_t * m = NULL;
  pthread_mutex_unlock(&lock);
  if (mynos_recv(ch, &m, 0, 2000) >= 0 && m) mynos_freeMsg(&m);
  pthread_mutex_lock(&lock);
  reply_error(ch, why);
}

/* ---- who may hear (mynos-t6ra.4, .6): the microphone is for who sits at the
   screen, and who has the permission from afar. Somebody else sits there by now: a
   recording and a duplex stream begun before end. Looked at twice a second
   by a thread of its own while there is one, without the lock: displayd is
   asked, and the card's thread waits for nobody; and when another asks for the
   microphone, at once ---- */
static const char gone_from_screen[] = "another user has the screen";

static void * room_thread(void * arg)
{
  (void)arg;
  for (;;) {
    int r, rid, d, did;
    mynos_sleep(500000);
    pthread_mutex_lock(&lock);
    r = rec.used ? rec.owner : 0; rid = rec.id;
    d = dx.used ? dx.owner : 0; did = dx.id;
    if (!r && !d) { room_watched = 0; pthread_mutex_unlock(&lock); return NULL; }
    pthread_mutex_unlock(&lock);
    if (r && mynos_inFront(r) != 0) r = 0;
    if (d && mynos_inFront(d) != 0) d = 0;
    if (!r && !d) continue;
    pthread_mutex_lock(&lock);
    if (r && rec.used && rec.id == rid) rec_end_for(gone_from_screen);
    if (d && dx.used && dx.id == did) duplex_end(gone_from_screen);
    pthread_mutex_unlock(&lock);
  }
}

/* (under the lock) a recording or a duplex stream begins; 0, or -1: nobody would
   end it */
static int room_watch(void)
{
  pthread_t t;
  if (room_watched) return 0;
  if (pthread_create(&t, NULL, room_thread, NULL) != 0) return -1;
  pthread_detach(t);
  room_watched = 1;
  return 0;
}

/* (under the lock) who asks may hear: what is of who may no more ends */
static void room_clear(void)
{
  if (recording() && mynos_inFront(rec.owner) == 0) rec_end_for(gone_from_screen);
  if (dx.used && !owner_alive(dx.owner)) duplex_end("its program ended");
  if (dx.used && mynos_inFront(dx.owner) == 0) duplex_end(gone_from_screen);
}

static void sink_put(struct sink * k, const short * frames, int n)
{
  unsigned int w = k->hdr->written;
  int f;
  for (f = 0; f < n; f++) {
    unsigned int at = (w + (unsigned int)f) % (unsigned int)k->cap;
    k->q[2 * at] = frames[2 * f];
    k->q[2 * at + 1] = frames[2 * f + 1];
  }
  __atomic_store_n(&k->hdr->written, w + (unsigned int)n, __ATOMIC_RELEASE);
}

static void * usb_duplex_thread(void * arg)
{
  int id = (int)(long)arg;
  pthread_mutex_lock(&lock);
  while (dx.used && dx.usb && dx.id == id) {
    struct source * s = dx.src;
    struct sink * k = dx.snk;
    unsigned int held, kheld;
    if (!s->used || !k->used) { duplex_end("its device is gone"); break; }
    held = __atomic_load_n(&s->hdr->written, __ATOMIC_ACQUIRE) - s->hdr->read;
    if (held > (unsigned int)s->cap) { s->hdr->read += held - (unsigned int)s->cap; held = (unsigned int)s->cap; }
    /* (the microphone takes a while to start: until its first period, the
       sink gets silence, not the stream's periods, so that both count from
       the same moment) */
    if (!dx.started && held >= (unsigned int)dx.period) dx.started = 1;
    /* (an input period handed on only while its answer lands on a slot
       played after the ones not played yet: early input, a burst, waits in
       the source's ring; what is played where follows from the counts) */
    while (held >= (unsigned int)dx.period && dx.used &&
           (int)(dx.in_count + dx.hdr->lead - dx.out_next) < MYNOS_SOUND_DUPLEX_SLOTS - 2) {
      int f;
      for (f = 0; f < dx.period; f++) {
        unsigned int at = (s->hdr->read + (unsigned int)f) % (unsigned int)s->cap;
        dx.inbuf[2 * f] = s->q[2 * at];
        dx.inbuf[2 * f + 1] = s->q[2 * at + 1];
      }
      __atomic_store_n(&s->hdr->read, s->hdr->read + (unsigned int)dx.period, __ATOMIC_RELEASE);
      held -= (unsigned int)dx.period;
      duplex_take(dx.inbuf, dx.period);
    }
    if (!dx.used || !dx.usb || dx.id != id) break;
    kheld = k->hdr->written - __atomic_load_n(&k->hdr->read, __ATOMIC_ACQUIRE);
    /* (two periods, and what its driver takes at once: a few packets of a
       millisecond, every 2 ms: else it sends empty ones, and the device's
       clock no longer paces the output) */
    while (kheld < (unsigned int)(DUPLEX_PERIODS * dx.period) + (unsigned int)dx.src->rate * USB_DRIVER_MS / 1000 && dx.used) {
      if (!dx.started) memset(dx.mixbuf, 0, (size_t)dx.period * 4);
      else duplex_fill(dx.mixbuf, dx.period);
      sink_put(k, dx.mixbuf, dx.period);
      kheld += (unsigned int)dx.period;
    }
    pthread_mutex_unlock(&lock);
    mynos_sleep(1000);
    pthread_mutex_lock(&lock);
  }
  pthread_mutex_unlock(&lock);
  return NULL;
}

/* a USB interface that records and plays on one clock: the active sink and
   a source of the same device, at the same rate; or NULL */
static struct source * usb_pair(void)
{
  int i;
  if (!active_sink || !active_sink->hdr->device) return NULL;
  for (i = 0; i < MAXSOURCE; i++)
    if (sources[i].used && sources[i].hdr->device == active_sink->hdr->device &&
        (!pref_in[0] || card_preferred(pref_in) || named(sources[i].hdr, pref_in)) &&
        (unsigned int)sources[i].rate == active_sink->hdr->out_rate)
      return &sources[i];
  return NULL;
}

/* the duplex stream on the card: it records, and no other input is preferred */
static int card_duplex(void)
{
  return vsnd && vsnd_has_input() && (!pref_in[0] || card_preferred(pref_in));
}

/* the input's periods that the card has filled: taken, offered again; with
   nobody recording, kept for the next recording, what they hold unread */
static void rec_interrupt(void)
{
  int p, frames;
  while ((p = vsnd_recorded(&frames)) >= 0) {
    if (dx.used) { duplex_take(vsnd_rec_period(p), frames); if (dx.used) vsnd_rec_offer(p); continue; }
    if (!rec.used || rec.src) { rec_free[rec_nfree++] = p; continue; }
    if (rec.skip > 0) rec.skip--;
    else rec_take(vsnd_rec_period(p), frames);
    vsnd_rec_offer(p);
    if (++rec_blocks % 43 == 0) recording();       /* (every second: its program ended?) */
  }
}

/* a virtio card: each period it gives back (played) mixed again and
   offered; after 20 s of silence the stream stops, its periods kept */
static void * vsnd_thread(void * arg)
{
  int sem = (int)(long)arg, p;
  for (;;) {
    if (mynos_P(sem) < 0) return NULL;
    pthread_mutex_lock(&lock);
    vsnd_ack();
    while ((p = vsnd_played()) >= 0) {
      half_began = now_ms();
      if (dx.used) { duplex_fill(vsnd_period(p), vsnd_frames()); vsnd_offer(p); continue; }
      if (!playing) { vsnd_free[vsnd_nfree++] = p; continue; }
      if (mix_into(vsnd_period(p), VSND_FRAMES)) idle = 0;
      else if (++idle >= IDLE_BLOCKS * FRAMES / VSND_FRAMES) {
        vsnd_free[vsnd_nfree++] = p;
        vsnd_stop();
        playing = 0;
        continue;
      }
      vsnd_offer(p);
    }
    rec_interrupt();
    pthread_mutex_unlock(&lock);
  }
  return NULL;
}

/* ---- requests ---- */

static const wire_request_doc requests[] = {
  { 1, "info", "U", "(rate:I,channels:I)",
    "A stream's from open: samples a second, and channels (16-bit signed samples, "
    "little-endian)." },
  { 0, "open", "U", "I", "A stream of samples at 22050 Hz, mixed with the others: its number." },
  { 0, "write", "(stream:I,samples:S)", "U",
    "Samples for a stream: stereo pairs of 16-bit signed little-endian samples at the "
    "stream's rate. Waits while the stream holds more than a second." },
  { 0, "close", "stream:I", "U",
    "The stream ends when what it holds has played. Waits until then." },
  { 0, "stop", "stream:I", "U", "The stream ends at once. A duplex stream that ended by itself: the error says why." },
  { 0, "tone", "(hz:I,ms:I)", "U", "A tone (a square wave), mixed with the rest." },
  { 0, "volume", "level:I", "I", "The volume, 0 to 100 (-1: unchanged): the one in use." },
  { 0, "open_at", "rate:I", "I",
    "A stream of samples at this rate (8000 to 96000 Hz), resampled to the card's: its number." },
  { 0, "stream_volume", "(stream:I,level:I)", "I",
    "A stream's own volume, 0 to 100 (-1: unchanged), before the mix's: the one in use." },
  { 0, "position", "stream:I", "(played:I,queued:I)",
    "The stream's frames that the card has played (the clock of what it plays), and "
    "those it holds, not played yet." },
  { 1, "output", "U", "(rate:I,channels:I)", "The card's rate and channels." },
  { 0, "open_shared", "(rate:I,frames:I)", "I",
    "A stream whose samples come through a ring shared with the program (mynos_sound.h): "
    "the same connection then carries a shared message, a 64-byte header and that many "
    "frames. Its number." },
  { 0, "wait", "(stream:I,frames:I)", "U",
    "A shared stream: waits until its ring holds that many frames or fewer." },
  { 0, "pause", "(stream:I,paused:I)", "U",
    "A stream paused (1) is not mixed and its position stays, until it plays again (0)." },
  { 1, "input", "U", "(rate:I,channels:I,recorder:I)",
    "The microphone: the card's rate and channels (0 and 0: none), and the process that "
    "records now (0: none)." },
  { 0, "record", "rate:I", "I",
    "Records from the microphone at this rate (8000 to 96000 Hz), one program at a time: "
    "the recording's number. stop ends it." },
  { 0, "read", "(stream:I,frames:I)", "(samples:S,lost:I)",
    "A recording's next frames (a second's at most; stereo, 16-bit): waits for them. And "
    "how many were lost before them: the last two seconds are kept." },
  { 0, "source", "(rate:I,channels:I,frames:I)", "I",
    "A microphone that the caller, one of init's services, drives (uaudiod: a USB one): its "
    "rate and channels. The same connection then carries a ring as open_shared's (stereo "
    "frames at that rate, a power of 2 of them), that the caller fills while its header's "
    "wanted is 1. Its number." },
  { 0, "wanted", "(source:I,known:I)", "I",
    "Waits until whether the source's frames are wanted is no longer as known: 1 or 0." },
  { 0, "withdraw", "source:I", "U",
    "The source (or sink) is no more (unplugged): a recording that hears it ends with an "
    "error; the sound goes back to the card." },
  { 0, "input_volume", "level:I", "I",
    "The microphone's level, 0 to 100 (-1: unchanged): the one in use. A USB microphone's "
    "driver makes it the device's own volume; a card's microphone is scaled (75: as it hears)." },
  { 0, "sink", "frames:I", "I",
    "An output that the caller, one of init's services, drives (uaudiod: a USB speaker or "
    "headset). The same connection then carries a ring as open_shared's (stereo frames at "
    "the card's rate, a power of 2 of them, 4096 or more) that soundd fills with the mix and "
    "the caller empties at its device's pace; the last offered plays, the card is silent "
    "meanwhile. Its number." },
  { 0, "pass", "U", "S",
    "A pass, for a service that plays on the caller's behalf (mediad): who first shows it opens "
    "streams with it, one at a time. It ends with the caller, or by pass_over." },
  { 0, "open_pass", "(pass:S,rate:I)", "I",
    "open_at's, for who has another program's pass: its number. The stream opened with it before, "
    "if there still, ends at once." },
  { 0, "pass_over", "pass:S", "U", "The pass is no more, nor its stream." },
  { 0, "duplex", "period:I", "(stream:I,rate:I,round_trip:I)",
    "A low-latency stream both ways on the card's clock (sound.md's 9), one program at a "
    "time, no recording meanwhile: periods of that many frames (64 to 1024, a power of 2). "
    "The same connection then carries the shared rings (mynos_sound.h's duplex header, then "
    "16 input and 16 output periods, stereo float32), and stays: soundd sends a word on it "
    "for each input period. stop ends it." },
  { 1, "devices", "U", "(devices:L<(name:S,does:I)>,input:S,output:S)",
    "The devices: the card, then each USB device (its microphone and speaker under one "
    "name), each with what it does (1 plays, 2 records, 4 the output now, 8 the input "
    "now); then the input and the output preferred (\"\": the last offered)." },
  { 0, "prefer", "(input:S,output:S)", "U",
    "The input and the output preferred, by name (devices's; \"\": the last offered, as "
    "before; one not there: the same): the output followed at once, the input from the "
    "next recording or duplex stream." },
  { 1, "card", "U", "(name:S,what:S,codecs:L<(vendor:I,device:I,driven:B)>)",
    "The card: its name (devices's), what was set up on it as the log says it (\"HD Audio, "
    "codec 10ec:0269: speaker 14 (DAC 02)\"), and an HD Audio controller's codecs that were "
    "asked, their vendor and device (0x10ec, 0x0269), and whether it is the one driven "
    "(hwsupport)." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "Sound (soundd, in C): streams of samples mixed and played by a virtio sound card, "
    "a Sound Blaster 16 (or HDMI, on a Raspberry Pi 4), tones, the volume; recording from "
    "a virtio card's microphone, or a USB one (uaudiod).",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

static struct stream * owned(int ch, int id, int caller)
{
  int i;
  for (i = 0; i < MAXSTREAM; i++)
    if (streams[i].used && streams[i].id == id) {
      if (streams[i].owner != caller) { reply_error(ch, "not your stream"); return NULL; }
      return &streams[i];
    }
  reply_error(ch, "no such stream");
  return NULL;
}

/* a free pass: one whose program ended, else the oldest without a stream
   (a program that asks for more than it uses) */
static struct pass * new_pass(void)
{
  struct pass * p, * best = NULL;
  int i;
  for (p = passes; p < passes + MAXPASS; p++) {
    if (p->key[0] && !owner_alive(p->granter)) p->key[0] = 0;
    if (!p->key[0]) return p;
    for (i = 0; i < MAXSTREAM && !(p->stream && streams[i].used && streams[i].id == p->stream); i++) ;
    if (i == MAXSTREAM && (!best || p->age < best->age)) best = p;
  }
  return best;
}

/* the pass that the caller shows, or shows first; NULL: an error replied */
static struct pass * pass_of(int ch, const char * key, unsigned int len, int caller)
{
  struct pass * p;
  for (p = passes; key && len == 32 && p < passes + MAXPASS; p++)
    if (p->key[0] && !memcmp(p->key, key, 32) && owner_alive(p->granter) &&
        (!p->bearer || p->bearer == caller || p->granter == caller)) return p;
  reply_error(ch, "no such pass");
  return NULL;
}

static void end_pass_stream(struct pass * p)
{
  int i;
  for (i = 0; i < MAXSTREAM; i++)
    if (p->stream && streams[i].used && streams[i].id == p->stream) drop(&streams[i]);
  p->stream = 0;
}

/* a request (under the lock); a write that waits keeps its channel */
static void handle(int ch, int caller, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  int kind, i;
  struct stream * s;

  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) &&
      wire_at_end(&r)) { describe(ch); return; }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: soundd speaks " PROTOCOL);
    return;
  }
#define END() if (!wire_at_end(&r) || r.error) { reply_error(ch, "malformed request"); return; }
  kind = wire_get_int(&r);
  switch (kind) {
  case 0:                                          /* info */
  case 10: {                                       /* output */
    wire_writer o;
    END();
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, kind == 0 ? OPEN_RATE : RATE);
    wire_put_int(&o, 2);
    send_reply(ch, &o);
    break;
  }
  case 1:                                          /* open */
  case 7:                                          /* open_at */
  case 23: {                                       /* open_pass */
    int rate = OPEN_RATE;
    struct pass * p = NULL;
    const char * key = NULL;
    unsigned int klen = 0;
    if (kind == 23) key = wire_get_string(&r, &klen);
    if (kind != 1) rate = wire_get_int(&r);
    END();
    if (rate < MIN_RATE || rate > MAX_RATE) { reply_error(ch, "a rate of 8000 to 96000 Hz"); return; }
    if (kind == 23) {
      if (!(p = pass_of(ch, key, klen, caller))) return;
      p->bearer = caller;
      end_pass_stream(p);
    }
    for (i = 0; i < MAXSTREAM && streams[i].used; i++) ;
    if (i == MAXSTREAM) { reply_error(ch, "too many streams"); return; }
    s = &streams[i];
    s->q = malloc((size_t)rate * 4);
    if (!s->q) { reply_error(ch, "out of memory"); return; }
    s->cap = rate;
    s->shm = NULL;
    s->hdr = NULL;
    s->used = 1;
    s->id = next_id++;
    s->owner = caller;
    s->closing = 0;
    s->paused = 0;
    s->rate = rate;
    s->granter = p ? p->granter : 0;
    if (p) p->stream = s->id;
    s->vol = 100;
    s->step = (unsigned int)(((unsigned long long)rate << 16) / RATE);
    s->frac = 0;
    s->taken = 0;
    memset(s->before, 0, sizeof s->before);
    s->head = s->count = 0;
    s->waiting = -1;
    s->closer = -1;
    s->rest = NULL;
    reply_int(ch, s->id);
    break;
  }
  case 25: {                                       /* duplex */
    mynos_msg_t * m = NULL;
    int period = wire_get_int(&r), did;
    unsigned int got, need;
    END();
    if (mynos_inFront(caller) != 1) { refuse_ring(ch, "denied: the microphone is for who sits here"); return; }
    if (!card_duplex() && !usb_pair()) { refuse_ring(ch, "no card or USB interface that records and plays on one clock"); return; }
    if (period < 64 || period > 1024 || (period & (period - 1))) { refuse_ring(ch, "a period of 64 to 1024 frames, a power of 2"); return; }
    room_clear();
    if (dx.used) { char t[64]; snprintf(t, sizeof t, "process %d has the duplex stream", dx.owner); refuse_ring(ch, t); return; }
    if (room_watch() < 0) { refuse_ring(ch, "no thread"); return; }
    if (recording()) { char t[64]; snprintf(t, sizeof t, "process %d is recording", rec.owner); refuse_ring(ch, t); return; }
    dx.used = 1;
    dx.owner = caller;
    dx.id = did = next_id++;
    dx.ch = -1;
    dx.period = period;
    need = MYNOS_SOUND_RING_HEADER + 2 * MYNOS_SOUND_DUPLEX_SLOTS * (unsigned int)period * 2 * sizeof(float);
    pthread_mutex_unlock(&lock);                   /* (as open_shared) */
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if ((int)got < 0 || !m || m->size < need || !dx.used || dx.id != did ||
        !(dx.mixbuf = malloc((size_t)period * 4))) {
      if (m) mynos_freeMsg(&m);
      if (dx.used && dx.id == did) dx.used = 0;
      reply_error(ch, "duplex: no rings of that size");
      return;
    }
    dx.shm = m;
    dx.hdr = (struct mynos_sound_duplex_header *)m->start;
    dx.in = (float *)((char *)m->start + MYNOS_SOUND_RING_HEADER);
    dx.out = dx.in + MYNOS_SOUND_DUPLEX_SLOTS * period * 2;
    dx.hdr->period = (unsigned int)period;
    dx.hdr->slots = MYNOS_SOUND_DUPLEX_SLOTS;
    dx.hdr->rate = RATE;
    dx.usb = 0;
    if (!card_duplex() && (dx.src = usb_pair()) && (dx.inbuf = malloc((size_t)period * 4))) {
      /* a USB interface: its microphone on, its speaker at its own rate and
         few packets ahead; two silent periods first */
      pthread_t t;
      dx.usb = 1;
      dx.snk = active_sink;
      dx.hdr->rate = (unsigned int)dx.src->rate;
      dx.hdr->lead = DUPLEX_LEAD;
      /* (the lead finds what is late in soundd, as on the card; the queues
         after the sink are known only by their sizes: an estimate, until a
         loopback measures them, mynos-nxp9.2) */
      dx.hidden = (unsigned int)(DUPLEX_PERIODS * period) +
                  (unsigned int)dx.src->rate * (USB_DRIVER_MS + USB_AHEAD + USB_QUEUE_MS + USB_MIC_MS) / 1000;
      dx.hdr->round_trip = (unsigned int)(DUPLEX_LEAD * period) + dx.hidden;
      dx.hdr->xruns = 0;
      __atomic_store_n(&dx.hdr->recorded, 0, __ATOMIC_RELEASE);
      dx.in_count = 0;
      dx.out_next = 0;
      sink_rate(dx.snk, (unsigned int)dx.src->rate);
      __atomic_store_n(&dx.snk->hdr->ahead, USB_AHEAD, __ATOMIC_RELEASE);
      dx.src->hdr->read = __atomic_load_n(&dx.src->hdr->written, __ATOMIC_ACQUIRE);
      dx.started = 0;
      source_want(dx.src, 1);
      dx.out_next = DUPLEX_PERIODS;                /* (its first periods silent, as the card's) */
      if (pthread_create(&t, NULL, usb_duplex_thread, (void *)(long)did) != 0) {
        duplex_end("no thread"); reply_error(ch, "duplex: no thread"); return;
      }
      pthread_detach(t);
      {
        wire_writer w;
        wire_writer_init(&w);
        wire_reply_ok(&w);
        wire_put_int(&w, did);
        wire_put_int(&w, dx.src->rate);
        wire_put_int(&w, (int)dx.hdr->round_trip);
        mynos_send(ch, w.buf, w.len, 0);
        wire_writer_free(&w);
      }
      dx.ch = ch;
      break;
    }
    dx.hdr->lead = DUPLEX_LEAD;
    dx.hidden = 0;
    dx.hdr->round_trip = (unsigned int)(DUPLEX_LEAD * period);
    dx.hdr->xruns = 0;
    __atomic_store_n(&dx.hdr->recorded, 0, __ATOMIC_RELEASE);
    dx.in_count = 0;
    /* the card at the stream's period, both ways; its first output periods silent */
    if (vsnd_set_period(period, DUPLEX_PERIODS) < 0) {
      dx.used = 0; mynos_freeMsg(&dx.shm); free(dx.mixbuf); dx.mixbuf = NULL; periods_back();
      reply_error(ch, "the card refuses that period");
      return;
    }
    vsnd_nfree = rec_nfree = 0;
    for (i = 0; i < DUPLEX_PERIODS; i++) {
      memset(vsnd_period(i), 0, (size_t)period * 4);
      vsnd_offer(i);
      vsnd_rec_offer(i);
    }
    dx.out_next = DUPLEX_PERIODS;
    vsnd_start();
    vsnd_rec_start();
    playing = 1;
    {                                              /* the reply; the channel stays the stream's */
      wire_writer w;
      wire_writer_init(&w);
      wire_reply_ok(&w);
      wire_put_int(&w, did);
      wire_put_int(&w, RATE);
      wire_put_int(&w, (int)dx.hdr->round_trip);
      mynos_send(ch, w.buf, w.len, 0);
      wire_writer_free(&w);
    }
    dx.ch = ch;
    break;
  }
  case 22: {                                       /* pass */
    unsigned char b[16];
    struct pass * p;
    wire_writer w;
    END();
    if (!(p = new_pass()) || getrandom(b, sizeof b, 0) != sizeof b) { reply_error(ch, "no pass now"); return; }
    for (i = 0; i < 16; i++) snprintf(p->key + 2 * i, 3, "%02x", b[i]);
    p->granter = caller;
    p->bearer = p->stream = 0;
    p->age = ++pass_age;
    wire_writer_init(&w);
    wire_reply_ok(&w);
    wire_put_cstring(&w, p->key);
    send_reply(ch, &w);
    break;
  }
  case 24: {                                       /* pass_over */
    struct pass * p;
    const char * key = wire_get_string(&r, &n);
    END();
    if (!(p = pass_of(ch, key, n, caller))) return;
    end_pass_stream(p);
    p->key[0] = 0;
    reply_unit(ch);
    break;
  }
  case 2: {                                        /* write */
    int sid = wire_get_int(&r);
    unsigned int dlen;
    const char * data = wire_get_string(&r, &dlen);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (s->shm) { reply_error(ch, "a shared stream: its samples go through its ring"); return; }
    if (s->waiting >= 0 || s->closing) { reply_error(ch, "the stream is busy or closed"); return; }
    n = enqueue(s, data, dlen);
    if (dlen - n >= 4) {
      /* the rest waits for room: the card plays at its pace */
      s->rest = malloc(dlen - n);
      if (!s->rest) { reply_error(ch, "out of memory"); return; }
      memcpy(s->rest, data + n, dlen - n);
      s->rest_len = dlen - n;
      s->rest_off = 0;
      s->waiting = ch;
    } else
      reply_unit(ch);
    play();
    break;
  }
  case 3:                                          /* close */
  case 4: {                                        /* stop */
    int sid = wire_get_int(&r);
    END();
    if (dx.used && dx.id == sid) {
      if (dx.owner != caller) { reply_error(ch, "not your stream"); return; }
      duplex_end("stopped");
      reply_unit(ch);
      return;
    }
    /* (ended already, its connection freed: its program asks why) */
    if (sid == dx_ended.id && caller == dx_ended.owner) { reply_error(ch, dx_ended.why); return; }
    if (rec.used && rec.id == sid) {
      if (rec.owner != caller) { reply_error(ch, "not your stream"); return; }
      rec_end();
      reply_unit(ch);
      return;
    }
    if (!(s = owned(ch, sid, caller))) return;
    if (kind == 4) { drop(s); reply_unit(ch); }
    else if (s->closer >= 0) reply_error(ch, "the stream is closing");
    else if (held(s) == 0 && s->waiting < 0) { drop(s); reply_unit(ch); }
    else { s->closing = 1; s->closer = ch; play(); }  /* answered when played */
    break;
  }
  case 5: {                                        /* tone */
    int hz = wire_get_int(&r), ms = wire_get_int(&r);
    END();
    if (hz < 20 || hz > 11000 || ms < 1 || ms > 10000) {
      reply_error(ch, "a tone of 20 to 11000 Hz, 1 to 10000 ms");
      return;
    }
    for (i = 0; i < MAXTONE && tones[i].used; i++) ;
    if (i == MAXTONE) i = 0;                       /* the oldest gives way */
    tones[i].used = 1;
    tones[i].step = (int)((long long)hz * 65536 / RATE);
    tones[i].left = RATE / 1000 * ms + RATE % 1000 * ms / 1000;
    tones[i].phase = 0;
    reply_unit(ch);
    play();
    break;
  }
  case 6: {                                        /* volume */
    int v = wire_get_int(&r);
    END();
    if (v >= 0) volume = v > 100 ? 100 : v;
    reply_int(ch, volume);
    break;
  }
  case 8: {                                        /* stream_volume */
    int sid = wire_get_int(&r), v = wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (v >= 0) s->vol = v > 100 ? 100 : v;
    reply_int(ch, s->vol);
    break;
  }
  case 9: {                                        /* position */
    wire_writer o;
    int sid = wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, (long long)played(s));
    wire_put_int(&o, (long long)(s->taken - played(s)) + held(s) +
                     (s->waiting >= 0 ? (s->rest_len - s->rest_off) / 4 : 0));
    send_reply(ch, &o);
    break;
  }
  case 11: {                                       /* open_shared */
    mynos_msg_t * m = NULL;
    int rate = wire_get_int(&r), frames = wire_get_int(&r), sid;
    unsigned int got;
    END();
    if (rate < MIN_RATE || rate > MAX_RATE) { refuse_ring(ch, "a rate of 8000 to 96000 Hz"); return; }
    if (frames < 256 || frames > 4 * rate) { refuse_ring(ch, "a ring of 256 frames to four seconds"); return; }
    for (i = 0; i < MAXSTREAM && streams[i].used; i++) ;
    if (i == MAXSTREAM) { refuse_ring(ch, "too many streams"); return; }
    /* the ring: the next message, shared (the lock let go meanwhile: the
       slot is taken first, so no other open takes it) */
    s = &streams[i];
    s->used = 1;
    s->owner = caller;
    s->granter = 0;
    s->id = sid = next_id++;
    s->shm = NULL;
    s->q = NULL;
    s->waiting = s->closer = -1;
    s->rest = NULL;
    s->closing = 0;
    s->paused = 0;
    s->count = 0;
    s->taken = 0;
    memset(s->before, 0, sizeof s->before);
    s->rate = rate;
    s->cap = frames;
    pthread_mutex_unlock(&lock);
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if ((int)got < 0 || !m || m->size < MYNOS_SOUND_RING_HEADER + (unsigned int)frames * 4 ||
        !s->used || s->id != sid) {                /* (or its program ended meanwhile) */
      if (m) mynos_freeMsg(&m);
      if (s->used && s->id == sid) s->used = 0;
      reply_error(ch, "open_shared: no ring of that size");
      return;
    }
    s->shm = m;
    s->hdr = (struct mynos_sound_ring_header *)m->start;
    s->q = (short *)((char *)m->start + MYNOS_SOUND_RING_HEADER);
    s->hdr->read = s->hdr->written;              /* from what it holds now: nothing */
    s->head = 0;
    s->vol = 100;
    s->step = (unsigned int)(((unsigned long long)rate << 16) / RATE);
    s->frac = 0;
    reply_int(ch, s->id);
    break;
  }
  case 12: {                                       /* wait */
    int sid = wire_get_int(&r), level = wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    if (!s->shm) { reply_error(ch, "not a shared stream"); return; }
    if (s->waiting >= 0) { reply_error(ch, "the stream is waiting already"); return; }
    if (level < 0) level = 0;
    if (shared_held(s) > 0) play();                /* its frames heard: the card goes on */
    if (shared_held(s) <= (unsigned int)level) { reply_unit(ch); return; }
    s->wait_level = (unsigned int)level;
    s->waiting = ch;                               /* answered by the mix (feed) */
    break;
  }
  case 13: {                                       /* pause */
    int sid = wire_get_int(&r), on = wire_get_int(&r);
    END();
    if (!(s = owned(ch, sid, caller))) return;
    s->paused = on != 0;
    if (!s->paused && held(s) > 0) play();         /* the card goes on */
    reply_unit(ch);
    break;
  }
  case 14: {                                       /* input */
    wire_writer o;
    int in = card_input();
    struct source * src;
    END();
    src = source();
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, src ? src->rate : in ? RATE : 0);
    wire_put_int(&o, src ? src->channels : in ? 2 : 0);
    wire_put_int(&o, recording() ? rec.owner : 0);
    send_reply(ch, &o);
    break;
  }
  case 15: {                                       /* record */
    int rate = wire_get_int(&r);
    struct source * src;
    END();
    if (rate < MIN_RATE || rate > MAX_RATE) { reply_error(ch, "a rate of 8000 to 96000 Hz"); return; }
    if (mynos_inFront(caller) != 1) { reply_error(ch, "denied: the microphone is for who sits here"); return; }
    src = source();
    if (!src && !card_input()) { reply_error(ch, "no microphone"); return; }
    room_clear();
    if (room_watch() < 0) { reply_error(ch, "no thread"); return; }
    if (dx.used) {
      char m[64];
      snprintf(m, sizeof m, "process %d has the duplex stream", dx.owner);
      reply_error(ch, m);
      return;
    }
    if (recording()) {
      char m[64];
      snprintf(m, sizeof m, "process %d is recording", rec.owner);
      reply_error(ch, m);
      return;
    }
    rec.q = malloc((size_t)rate * RECORD_SECONDS * 4);
    if (!rec.q) { reply_error(ch, "out of memory"); return; }
    rec.cap = rate * RECORD_SECONDS;
    rec.rate = rate;
    rec.step = (unsigned int)(((unsigned long long)(src ? src->rate : RATE) << 16) / rate);
    rec.id = next_id++;
    rec.owner = caller;
    rec.waiting = -1;
    rec.skip = 1;                                  /* (it may hold what the card heard before) */
    rec.used = 1;
    if (src) {                                     /* from now on: what its ring held goes */
      rec.src = src;
      src->hdr->read = __atomic_load_n(&src->hdr->written, __ATOMIC_ACQUIRE);
      source_want(src, 1);
      reply_int(ch, rec.id);
      return;
    }
    if (!vsnd) {                                   /* a PC's HD Audio: its input stream runs meanwhile */
      if (hda_rec_start() < 0) { rec_end(); reply_error(ch, "the microphone does not start"); return; }
      hda_quiet = 0; hda_looked = now_ms();
      reply_int(ch, rec.id);
      break;
    }
    while (rec_nfree > 0) vsnd_rec_offer(rec_free[--rec_nfree]);
    if (vsnd_rec_start() < 0) { rec_end(); reply_error(ch, "the microphone does not start"); return; }
    reply_int(ch, rec.id);
    break;
  }
  case 16: {                                       /* read */
    int sid = wire_get_int(&r), frames = wire_get_int(&r);
    END();
    if (!rec.used || rec.id != sid) {
      reply_error(ch, sid == rec_ended.id && caller == rec_ended.owner ? rec_ended.why : "no such recording");
      return;
    }
    if (rec.owner != caller) { reply_error(ch, "not your recording"); return; }
    if (rec.waiting >= 0) { reply_error(ch, "the recording is being read already"); return; }
    if (frames < 1 || frames > rec.rate) { reply_error(ch, "from a frame to a second's"); return; }
    if (rec.count >= frames) reply_frames(ch, frames);
    else { rec.waiting = ch; rec.want = frames; }  /* answered by the card's interrupts */
    break;
  }
  case 17: {                                       /* source */
    mynos_msg_t * m = NULL;
    int rate = wire_get_int(&r), channels = wire_get_int(&r), frames = wire_get_int(&r), sid, got;
    static int thread;
    pthread_t t;
    struct source * src;
    END();
    if (!mynos_isSibling(caller)) { refuse_ring(ch, "only a service that init started may be a source"); return; }
    if (rate < MIN_RATE || rate > MAX_RATE || channels < 1) { refuse_ring(ch, "a rate of 8000 to 96000 Hz"); return; }
    if (frames < 256 || frames > 1 << 18 || (frames & (frames - 1))) { refuse_ring(ch, "a ring of 256 frames or more, a power of 2"); return; }
    source();                                      /* (those whose process ended go) */
    for (i = 0; i < MAXSOURCE && sources[i].used; i++) ;
    if (i == MAXSOURCE) { refuse_ring(ch, "too many sources"); return; }
    src = &sources[i];
    memset(src, 0, sizeof *src);
    src->used = 1;
    src->owner = caller;
    src->id = sid = next_id++;
    src->waiting = -1;
    pthread_mutex_unlock(&lock);                   /* (as open_shared) */
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if (got < 0 || !m || m->size < MYNOS_SOUND_RING_HEADER + (unsigned int)frames * 4 ||
        (!thread && pthread_create(&t, NULL, source_thread, NULL) != 0)) {
      if (m) mynos_freeMsg(&m);
      src->used = 0;
      reply_error(ch, "source: no ring of that size");
      return;
    }
    thread = 1;
    src->rate = rate;
    src->channels = channels;
    src->cap = frames;
    src->hdr = m->start;
    src->q = (const short *)((char *)m->start + MYNOS_SOUND_RING_HEADER);
    src->hdr->wanted = 0;
    __atomic_store_n(&src->hdr->level, (unsigned int)in_level, __ATOMIC_RELEASE);
    src->shm = m;
    mynos_log("soundd: a microphone from process %d, %d Hz, %d channel%s\n", caller, rate,
              channels, channels == 1 ? "" : "s");
    reply_int(ch, sid);
    break;
  }
  case 18:                                         /* wanted */
  case 19: {                                       /* withdraw */
    int sid = wire_get_int(&r), known = kind == 18 ? (int)wire_get_int(&r) : 0, now;
    struct source * src = NULL;
    END();
    for (i = 0; i < MAXSOURCE; i++)
      if (sources[i].used && sources[i].shm && sources[i].id == sid && sources[i].owner == caller) src = &sources[i];
    if (!src && kind == 19)
      for (i = 0; i < MAXSINK; i++)
        if (sinks[i].used && sinks[i].id == sid && sinks[i].owner == caller) {
          sink_end(&sinks[i]);
          sink_choose();
          reply_unit(ch);
          return;
        }
    if (!src) { reply_error(ch, "no such source of yours"); return; }
    if (kind == 19) { source_end(src); reply_unit(ch); return; }
    now = rec.used && rec.src == src;
    if (now != known) { reply_int(ch, now); return; }
    if (src->waiting >= 0) { reply_error(ch, "asked already"); return; }
    src->told = known;
    src->waiting = ch;
    break;
  }
  case 20: {                                       /* input_volume */
    int v = wire_get_int(&r);
    END();
    if (v >= 0) {
      in_level = v > 100 ? 100 : v;
      for (i = 0; i < MAXSOURCE; i++)              /* (each source's driver reads it) */
        if (sources[i].used && sources[i].hdr) __atomic_store_n(&sources[i].hdr->level, (unsigned int)in_level, __ATOMIC_RELEASE);
    }
    reply_int(ch, in_level);
    break;
  }
  case 21: {                                       /* sink */
    mynos_msg_t * m = NULL;
    int frames = wire_get_int(&r), id, got;
    struct sink * k;
    END();
    if (!mynos_isSibling(caller)) { refuse_ring(ch, "only a service that init started may be an output"); return; }
    if (frames < 4096 || frames > 1 << 18 || (frames & (frames - 1))) { refuse_ring(ch, "a ring of 4096 frames or more, a power of 2"); return; }
    sink_choose();                                 /* (those whose process ended go) */
    for (i = 0; i < MAXSINK && sinks[i].used; i++) ;
    if (i == MAXSINK) { refuse_ring(ch, "too many outputs"); return; }
    k = &sinks[i];
    memset(k, 0, sizeof *k);
    k->used = 1;
    k->owner = caller;
    k->id = id = next_id++;
    pthread_mutex_unlock(&lock);                   /* (as open_shared) */
    got = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if (got < 0 || !m || m->size < MYNOS_SOUND_RING_HEADER + (unsigned int)frames * 4) {
      if (m) mynos_freeMsg(&m);
      k->used = 0;
      reply_error(ch, "sink: no ring of that size");
      return;
    }
    k->cap = frames;
    k->hdr = m->start;
    k->q = (short *)((char *)m->start + MYNOS_SOUND_RING_HEADER);
    k->hdr->frames = (unsigned int)frames;
    k->hdr->rate = RATE;
    k->shm = m;
    mynos_log("soundd: an output from process %d\n", caller);
    sink_choose();
    out_start();
    reply_int(ch, id);
    break;
  }
  case 26: {                                       /* devices (sound.md's 10) */
    /* the card, then each USB device (its source and sink, one name): its
       name and what it does: 1 plays, 2 records, 4 the output now, 8 the
       input now; then the input and output preferred */
    wire_writer o;
    struct source * in = source();
    unsigned int devs[MAXSOURCE + MAXSINK];
    int nd = 0, j;
    END();
    sink_choose();                                 /* (sinks whose process ended: gone) */
    for (i = 0; i < MAXSOURCE; i++)
      if (sources[i].used && sources[i].shm) devs[nd++] = sources[i].hdr->device;
    for (i = 0; i < MAXSINK; i++)
      if (sinks[i].used && sinks[i].shm) {
        for (j = 0; j < nd && devs[j] != sinks[i].hdr->device; j++) ;
        if (j == nd) devs[nd++] = sinks[i].hdr->device;
      }
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_int(&o, nd + (nocard ? 0 : 1));
    if (!nocard) {
      wire_put_string(&o, card_name, (unsigned int)strlen(card_name));
      wire_put_int(&o, 1 | (card_input() ? 2 : 0) | (!active_sink ? 4 : 0) |
                       (!in && card_input() ? 8 : 0));
    }
    for (j = 0; j < nd; j++) {
      char name[32] = "";
      int flags = 0;
      for (i = 0; i < MAXSOURCE; i++)
        if (sources[i].used && sources[i].shm && sources[i].hdr->device == devs[j]) {
          flags |= 2 | (in == &sources[i] ? 8 : 0);
          hdr_name(sources[i].hdr, name, sizeof name);
        }
      for (i = 0; i < MAXSINK; i++)
        if (sinks[i].used && sinks[i].shm && sinks[i].hdr->device == devs[j]) {
          flags |= 1 | (active_sink == &sinks[i] ? 4 : 0);
          hdr_name(sinks[i].hdr, name, sizeof name);
        }
      wire_put_string(&o, name, (unsigned int)strlen(name));
      wire_put_int(&o, flags);
    }
    wire_put_string(&o, pref_in, (unsigned int)strlen(pref_in));
    wire_put_string(&o, pref_out, (unsigned int)strlen(pref_out));
    send_reply(ch, &o);
    break;
  }
  case 27: {                                       /* prefer */
    /* the input and the output preferred, by name ("": the last offered);
       the output followed at once, the input from the next recording */
    unsigned int ni = 0, no = 0;
    const char * a = wire_get_string(&r, &ni);
    const char * b = wire_get_string(&r, &no);
    END();
    snprintf(pref_in, sizeof pref_in, "%.*s", a ? (int)ni : 0, a ? a : "");
    snprintf(pref_out, sizeof pref_out, "%.*s", b ? (int)no : 0, b ? b : "");
    mynos_log("soundd: preferred: input \"%s\", output \"%s\"\n", pref_in, pref_out);
    sink_choose();
    reply_unit(ch);
    break;
  }
  case 28: {                                       /* card (hwsupport) */
    wire_writer o;
    unsigned int codecs[8];
    int n = hda_codecs(codecs, 8), j;
    END();
    wire_writer_init(&o);
    wire_reply_ok(&o);
    wire_put_cstring(&o, nocard ? "" : card_name);
    wire_put_cstring(&o, card_what);
    wire_put_int(&o, n);
    for (j = 0; j < n; j++) {
      wire_put_int(&o, codecs[j] >> 16);
      wire_put_int(&o, codecs[j] & 0xFFFF);
      wire_put_bool(&o, card_hda && j == n - 1);
    }
    send_reply(ch, &o);
    break;
  }
  default:
    reply_error(ch, "unknown request");
  }
}

/* no card of our own: with USB, soundd stays for a USB one (a sink); else
   it ends (by choice: 0) */
static int no_card(const char * why, char * what, int size)
{
  int i;
  for (i = 0; i < 10 && mynos_registryLookUp("usb") < 0; i++) mynos_sleep(300000);
  if (i == 10) { mynos_log("soundd: %s: no sound\n", why); return 0; }
  snprintf(what, (size_t)size, "%s: a USB one waited for", why);
  nocard = 1;
  return 1;
}

int main(void)
{
  int major, minor, sem, port, irq, i;
  pthread_t t;
  char what[240];

  rec.waiting = -1;
  /* a virtio sound card, if there is one (VIRTIO=1, AArch64's virt) */
  switch (vsnd_open(what, sizeof what, &irq)) {
  case 1:
    sem = mynos_driverRegister("virtio-snd", irq | MYNOS_IRQ_PCI, NULL, NULL);
    if (sem < 0) {
      mynos_log("soundd: no IRQ %d for the virtio sound card (%d): no sound\n", irq, sem);
      return 0;
    }
    mynos_enableIrq(irq);
    vsnd = 1;
    snprintf(card_name, sizeof card_name, "Virtio sound card");
    lag = VSND_PERIODS;
    for (i = 0; i < VSND_PERIODS; i++) vsnd_free[vsnd_nfree++] = rec_free[rec_nfree++] = i;
    pthread_create(&t, NULL, vsnd_thread, (void *)(long)sem);
    goto serve;
  case -1:
    mynos_log("soundd: the virtio sound card refused 44100 Hz, 16-bit stereo: trying others\n");
    break;
  }
  switch (hdmi_open(what, sizeof what)) {
  case 1:
    hdmi = 1;
    snprintf(card_name, sizeof card_name, "HDMI");
    pthread_create(&t, NULL, buffer_thread, (void *)&hdmi_out);
    goto serve;
  case -1:
    if (!no_card("no screen on HDMI that takes sound", what, sizeof what)) return 0;
    goto serve;
  case -2:
    mynos_log("soundd: no DMA memory for HDMI's sound: no sound\n");
    return 0;
  }
  if (vc_open(RATE, what, sizeof what) == 1) {   /* another Pi: the firmware's audio */
    hdmi = 1;
    snprintf(card_name, sizeof card_name, "HDMI");
    lag = 4;
    pthread_create(&t, NULL, vc_thread, NULL);
    goto serve;
  }
  switch (hda_open(what, sizeof what)) {        /* a PC's HD Audio (mynos-gx3x.13) */
  case 1:
    hdmi = 1;
    snprintf(card_name, sizeof card_name, "HD Audio");
    card_hda = 1;
    pthread_create(&t, NULL, buffer_thread, (void *)&hda_out);
    goto serve;
  case -1:
    mynos_log("soundd: %s: trying others\n", what);
    break;
  }
  if (dsp_reset() < 0) {
    if (!no_card("no sound card", what, sizeof what)) return 0;
    goto serve;
  }
  snprintf(card_name, sizeof card_name, "Sound Blaster 16");
  dsp_write(0xE1);
  major = dsp_read();
  minor = dsp_read();
  /* the card's IRQ and DMA channels (mixer 0x80, 0x81): IRQ 5, DMA 5 */
  if (!(mixer_read(0x80) & 0x02) || !(mixer_read(0x81) & 0x20)) {
    mynos_log("soundd: the Sound Blaster is not on IRQ 5 and DMA 5: no sound\n");
    return 0;
  }
  area = mynos_dmaArea(&area_phys);
  if (!area) {
    mynos_log("soundd: no DMA area from the kernel: no sound\n");
    return 0;
  }
  sem = mynos_driverRegister("sb16", SB_IRQ, NULL, NULL);
  if (sem < 0) {
    mynos_log("soundd: no IRQ %d (%d): no sound\n", SB_IRQ, sem);
    return 0;
  }
  mynos_enableIrq(SB_IRQ);
  dsp_write(0xD1);                                /* the speaker on */
  pthread_create(&t, NULL, irq_thread, (void *)(long)sem);
  snprintf(what, sizeof what, "Sound Blaster 16 (DSP %d.%02d)", major, minor);

serve:
  port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("soundd: cannot register (%d)\n", port);
    return 1;
  }
  snprintf(card_what, sizeof card_what, "%s", what);
  mynos_log("soundd: %s, %d Hz stereo, service %s\n", what, RATE, SERVICE);
  if (nocard) out_start();

  for (;;) {
    mynos_msg_t * m;
    int caller;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    caller = mynos_channelPeer(ch);
    pthread_mutex_lock(&lock);
    handle(ch, caller, m->start, m->size);
    pthread_mutex_unlock(&lock);
    mynos_freeMsg(&m);
  }
  return 0;
}
