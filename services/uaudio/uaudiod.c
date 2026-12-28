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
 * uaudiod: the driver of USB microphones, speakers and headsets
 * (mynos-7xhb; USB Audio Class 1; doc/decisions/usb.md, choice 5). No
 * privilege: usbd (usb/1) carries the device's packets, and it offers
 * soundd (sound/1) a source, so programs record from it as from any
 * microphone, and a sink, so that what they play goes to it.
 *
 * A speaker (an output, the device's isochronous OUT endpoint): a thread
 * of its own takes soundd's mix (44100 Hz, stereo, 16 bits) from the
 * sink's ring, resamples it to the device's rate, linearly, and puts a
 * packet a millisecond in usbd's ring (44100 Hz: 44 frames, every tenth
 * 45), about 32 ms ahead of usbd, which queues 24 ms of them to the
 * controller. A device with a clock of its own (asynchronous: its
 * feedback endpoint, which usbd reads) says how many frames it plays a
 * millisecond, 48.003 for 48000 Hz say: each packet then has that many,
 * the fraction carried to the next, so that its buffer neither runs dry
 * nor over (a click). soundd's mix follows, as it is taken.
 * Its feature units: not muted, the volume at 0 dB (soundd's volume is
 * the one the user moves).
 *
 * The main thread follows usbd's list of devices. Each microphone has a
 * thread: its audio interfaces claimed, a setting chosen (PCM, 16 bits
 * before others, the lowest rate from 44100 up), a source offered; then it
 * waits until soundd wants its frames. Wanted: the setting chosen on the
 * device, its rate set, the stream started, and every 5 ms its bytes
 * turned into stereo 16-bit frames in soundd's ring. Not wanted any more
 * (or soundd gone): setting 0, where the device sends nothing.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_sound.h>
#include <mynos_usb.h>

#define PAGE 4096
#define USB_RING 65536              /* bytes: 0.3 s at 96000 Hz, stereo, 16 bits */
#define FRAMES 16384                /* soundd's ring: 0.17 s at 96000 Hz */
#define MAXMIC 4
#define SINK_FRAMES 8192            /* soundd's mix for a speaker: 0.19 s at 44100 Hz */
#define MIX_RATE 44100              /* soundd's */
#define AHEAD_PACKETS 32            /* a speaker's packets ahead of usbd's, in its ring */
#define DUPLEX_QUEUE_MS 12          /* usbd's queue to the controller when soundd asks few
                                       (its duplex stream): 24 ms otherwise */

struct mic {
  int used, id;                     /* the device's number at usbd */
  int gone;                         /* unplugged */
  int source;                       /* soundd's number for it, or 0 */
  int ac, as, alt, ep;              /* its control and streaming interfaces (as: -1
                                       without a microphone), the setting, its endpoint */
  int os, oalt, oep;                /* the output's (a speaker's): -1 without one */
  int ochannels, obytes, obits, orate, oset_rate, omax;   /* omax: a packet's bytes, at most */
  int ovunits[8], ovch[8], onv;     /* the output's feature units with a volume */
  int channels, bytes, bits;        /* a sample's bytes, of which bits count */
  int rate, set_rate;               /* set_rate: the endpoint takes a rate */
  int units[8], nunits;             /* the feature units with a mute */
  int vunits[8], vch[8], nv;        /* those with a volume: master (0) or per channel (1) */
  int vmin[8], vmax[8];             /* its range, 1/256 dB */
  int applied;                      /* the level (0 to 100) given the device, -1 none */
  char name[64];
};
static struct mic mics[MAXMIC];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;  /* mics' used, gone, source */
static int usb;                     /* usbd's port */

/* ---- requests ---- */

static void begin(wire_writer * w, const char * protocol, int kind)
{
  wire_writer_init(w);
  wire_put_cstring(w, protocol);
  wire_put_int(w, kind);
}

/* a request (freed), a shared message after it if shm: 0 (the reply in
   *r, its message in *m, to free), or -1 (what the service said in why,
   if not NULL). In *pid, if not NULL, the service's process */
static int call(int port, wire_writer * w, void * shm, unsigned int size, wire_reader * r,
                mynos_msg_t ** m, char * why, int * pid)
{
  int ch = w->error ? -1 : mynos_connectToPort(port), ret = -1;
  if (why) strcpy(why, "no answer");
  if (ch >= 0) {
    if (mynos_send(ch, w->buf, w->len, 0) >= 0 &&
        (!shm || mynos_send(ch, shm, size, MYNOS_IPC_SHARED) >= 0) &&
        mynos_recv(ch, m, 0, 0) >= 0) {
      if (pid) *pid = mynos_channelPeer(ch);
      wire_reader_init(r, (*m)->start, (*m)->size);
      if (wire_get_int(r) == 0) ret = 0;
      else {
        unsigned int n;
        const char * s = wire_get_string(r, &n);
        if (why) snprintf(why, 80, "%.*s", r->error ? 0 : (int)n, s ? s : "");
        mynos_freeMsg(m);
      }
    }
    mynos_freeChannel(ch);
  }
  wire_writer_free(w);
  return ret;
}

/* the same, its reply an int (or nothing: 0); -1 on an error */
static int call_int(int port, wire_writer * w, void * shm, unsigned int size, char * why, int * pid)
{
  wire_reader r;
  mynos_msg_t * m;
  int v = 0;
  if (call(port, w, shm, size, &r, &m, why, pid) < 0) return -1;
  if (!wire_at_end(&r)) v = (int)wire_get_int(&r);
  mynos_freeMsg(&m);
  return v;
}

static int usb_iface(int kind, int id, int iface, int arg, char * why)
{
  wire_writer w;
  begin(&w, "usb/1", kind);
  wire_put_int(&w, id);
  wire_put_int(&w, iface);
  if (kind == 6) wire_put_int(&w, arg);            /* setting */
  return call_int(usb, &w, NULL, 0, why, NULL);
}
#define CLAIM(M, I, WHY)      usb_iface(3, (M)->id, I, 0, WHY)
#define RELEASE(M, I)         usb_iface(4, (M)->id, I, 0, NULL)
#define SETTING(M, ALT, WHY)  usb_iface(6, (M)->id, (M)->as, ALT, WHY)

/* a class request that sends [len] bytes */
static int usb_set(struct mic * m, int iface, int type, int value, int index, const void * data, int len)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  begin(&w, "usb/1", 5);
  wire_put_int(&w, m->id);
  wire_put_int(&w, iface);
  wire_put_int(&w, type);
  wire_put_int(&w, 1);                             /* SET_CUR */
  wire_put_int(&w, value);
  wire_put_int(&w, index);
  wire_put_string(&w, data, len);
  wire_put_int(&w, 0);
  if (call(usb, &w, NULL, 0, &r, &msg, NULL, NULL) < 0) return -1;
  mynos_freeMsg(&msg);
  return 0;
}

/* a class request that reads [len] bytes into [out] (GET_MIN, GET_MAX...):
   the bytes read, or -1 */
static int usb_get(struct mic * m, int iface, int req, int value, int index, unsigned char * out, int len)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  const char * d;
  unsigned int n;
  begin(&w, "usb/1", 5);
  wire_put_int(&w, m->id);
  wire_put_int(&w, iface);
  wire_put_int(&w, 0xA1);
  wire_put_int(&w, req);
  wire_put_int(&w, value);
  wire_put_int(&w, index);
  wire_put_string(&w, "", 0);
  wire_put_int(&w, len);
  if (call(usb, &w, NULL, 0, &r, &msg, NULL, NULL) < 0) return -1;
  d = wire_get_string(&r, &n);
  if (r.error || (int)n > len) n = 0;
  if (n) memcpy(out, d, n);
  mynos_freeMsg(&msg);
  return (int)n;
}

/* the feature units' volume ranges (GET_MIN, GET_MAX: 1/256 dB, signed) */
static void volume_ranges(struct mic * m)
{
  int i;
  unsigned char b[2];
  for (i = 0; i < m->nv; i++) {
    int ch = m->vch[i], ix = m->vunits[i] << 8 | m->ac;
    m->vmin[i] = usb_get(m, m->ac, 0x82, 0x200 | ch, ix, b, 2) == 2 ? (short)(b[0] | b[1] << 8) : 0;
    m->vmax[i] = usb_get(m, m->ac, 0x83, 0x200 | ch, ix, b, 2) == 2 ? (short)(b[0] | b[1] << 8) : 0;
    mynos_log("uaudiod: %s: volume %.1f to %.1f dB (unit %d)\n", m->name, m->vmin[i] / 256.,
              m->vmax[i] / 256., m->vunits[i]);
  }
}

/* soundd's microphone level (0 to 100) as the device's volume: its range
   in dB, evenly */
static void volume_level(struct mic * m, int level)
{
  int i, c;
  if (level < 0 || level > 100 || level == m->applied) return;
  m->applied = level;
  for (i = 0; i < m->nv; i++) {
    int v = m->vmin[i] + (m->vmax[i] - m->vmin[i]) * level / 100;
    unsigned char b[2] = { (unsigned char)v, (unsigned char)(v >> 8) };
    if (m->vmax[i] <= m->vmin[i]) continue;
    for (c = m->vch[i]; c <= (m->vch[i] ? m->channels : 0); c++)   /* (master, or each channel) */
      usb_set(m, m->ac, 0x21, 0x200 | c, m->vunits[i] << 8 | m->ac, b, 2);
  }
}

/* ---- the descriptors (USB Audio 1.0, 4; Data Formats 1.0, 2.2.5) ---- */

/* the better of two rates: the lowest from 44100 up, else the highest */
static int better(int a, int b)
{
  if (a >= 44100 && b >= 44100) return a < b ? a : b;
  return a > b ? a : b;
}

/* the feature units on a terminal's path, back from it to an input
   terminal (through mixers and selectors: their first input) */
struct unit { int id, kind, source, mute, vch; };     /* vch: 0 master, 1 each channel, -1 none */
static int path_units(const struct unit * u, int n, int from, int * out, int max)
{
  int k = 0, steps, i;
  for (steps = 0; steps < 16 && from > 0; steps++) {
    for (i = 0; i < n && u[i].id != from; i++) ;
    if (i == n) break;
    if (u[i].kind == 6 && u[i].vch >= 0 && k < max) out[k++] = i;
    from = u[i].source;
  }
  return k;
}

/* a device's microphone and speaker settings chosen among the
   configuration's: 0 (either), or -1 */
static int choose(struct mic * m, const unsigned char * c, int len)
{
  int i, k, iface = -1, alt = 0, cls = 0, sub = 0, proto = 0, pcm = 0, ch = 0, bytes = 0, bits = 0,
      rate = 0, best = -1, obest = -1, last = 0, out_here = 0, nu = 0, mic_ot = -1, spk_ot = -1;
  struct unit u[32];
  m->ac = m->as = m->os = -1;
  m->nunits = m->nv = m->onv = 0;
  m->applied = -1;
  for (i = 0; i + 2 <= len && c[i] >= 2 && i + c[i] <= len; i += c[i]) {
    const unsigned char * p = c + i;
    if (p[1] == 4 && p[0] >= 9) {                  /* an interface's setting */
      iface = p[2]; alt = p[3]; cls = p[5]; sub = p[6]; proto = p[7];
      pcm = rate = last = out_here = 0;
      if (cls == 1 && sub == 1 && proto == 0 && m->ac < 0) m->ac = iface;
    } else if (cls != 1 || proto != 0)
      continue;                                    /* not audio, or class 2 or 3 */
    else if (p[1] == 0x24 && sub == 1 && iface == m->ac && p[0] >= 4 && nu < 32) {
      struct unit * q = &u[nu];                    /* the units and terminals */
      q->id = p[3]; q->kind = p[2]; q->source = 0; q->mute = 0; q->vch = -1;
      if (p[2] == 2 && p[0] >= 12) nu++;           /* an input terminal */
      else if (p[2] == 3 && p[0] >= 9) {           /* an output terminal: its type, its source */
        int type = p[4] | p[5] << 8;
        q->source = p[7];
        if (type == 0x0101 && mic_ot < 0) mic_ot = q->id;            /* to USB: a microphone's */
        else if ((type >> 8) >= 3 && (type >> 8) <= 6 && spk_ot < 0) spk_ot = q->id;  /* a speaker, headphones */
        nu++;
      } else if ((p[2] == 4 || p[2] == 5) && p[0] >= 6) { q->source = p[5]; nu++; }   /* mixer, selector */
      else if (p[2] == 6 && p[0] >= 7) {           /* a feature unit */
        q->source = p[4];
        q->mute = p[5] >= 1 && (p[6] & 1);
        if (p[5] >= 1) q->vch = (p[6] & 2) ? 0 : (p[0] >= 7 + p[5] && (p[6 + p[5]] & 2)) ? 1 : -1;
        if (q->mute && m->nunits < 8) m->units[m->nunits++] = p[3];
        nu++;
      }
    } else if (p[1] == 0x24 && sub == 2 && p[2] == 1 && p[0] >= 7)
      pcm = (p[5] | p[6] << 8) == 1;
    else if (p[1] == 0x24 && sub == 2 && p[2] == 2 && p[0] >= 8 && p[3] == 1) {
      ch = p[4]; bytes = p[5]; bits = p[6];
      rate = 0;
      if (p[7] == 0 && p[0] >= 14) {               /* any rate between two */
        int lo = p[8] | p[9] << 8 | p[10] << 16, hi = p[11] | p[12] << 8 | p[13] << 16;
        rate = lo > 48000 ? lo : hi < 48000 ? hi : 48000;
      } else
        for (k = 0; k < p[7] && 8 + 3 * k + 3 <= p[0]; k++) {
          int v = p[8 + 3 * k] | p[9 + 3 * k] << 8 | p[10 + 3 * k] << 16;
          if (v >= 8000 && v <= 96000) rate = rate ? better(rate, v) : v;
        }
    } else if (p[1] == 5 && p[0] >= 7 && sub == 2 && (p[3] & 3) == 1 && pcm &&
               ch >= 1 && bytes >= 2 && bytes <= 4 && rate >= 8000 && rate <= 96000) {
      int score = (bits == 16 ? 4 : 0) + (rate >= 44100 ? 2 : 0) + (ch <= 2 ? 1 : 0);
      last = 0;
      if (!(p[2] & 0x80)) {                        /* OUT: a speaker's */
        out_here = 1;
        if (score > obest) {
          obest = score;
          last = 2;
          m->os = iface; m->oalt = alt; m->oep = p[2];
          m->ochannels = ch; m->obytes = bytes; m->obits = bits;
          m->orate = rate; m->oset_rate = 0;
          m->omax = p[4] | (p[5] & 7) << 8;
        }
      } else if (!out_here && ((p[3] >> 4) & 3) != 1 && score > best) {   /* (not an OUT's feedback) */
        best = score;
        last = 1;                                  /* (its class descriptor comes next) */
        m->as = iface; m->alt = alt; m->ep = p[2];
        m->channels = ch; m->bytes = bytes; m->bits = bits;
        m->rate = rate; m->set_rate = 0;
      }
    } else if (p[1] == 0x25 && last && p[0] >= 4 && p[2] == 1) {
      if (last == 1) m->set_rate = p[3] & 1; else m->oset_rate = p[3] & 1;
    }
  }
  if (m->ac < 0 || (best < 0 && obest < 0)) return -1;
  if (best < 0) m->as = -1;
  /* the volumes: those on each one's path; without the terminals, all of
     them the microphone's (as before) */
  if (mic_ot >= 0 || spk_ot >= 0) {
    int at[8], n;
    n = mic_ot >= 0 ? path_units(u, nu, mic_ot, at, 8) : 0;
    for (k = 0; k < n; k++) { m->vunits[m->nv] = u[at[k]].id; m->vch[m->nv++] = u[at[k]].vch; }
    n = spk_ot >= 0 ? path_units(u, nu, spk_ot, at, 8) : 0;
    for (k = 0; k < n; k++) { m->ovunits[m->onv] = u[at[k]].id; m->ovch[m->onv++] = u[at[k]].vch; }
  } else
    for (k = 0; k < nu && m->nv < 8; k++)
      if (u[k].kind == 6 && u[k].vch >= 0) { m->vunits[m->nv] = u[k].id; m->vch[m->nv++] = u[k].vch; }
  return 0;
}

/* ---- a microphone ---- */

static void * pages(unsigned int size)
{
  void * p = aligned_alloc(PAGE, (size + PAGE - 1) / PAGE * PAGE);
  if (p) memset(p, 0, (size + PAGE - 1) / PAGE * PAGE);
  return p;
}

static int gone(struct mic * m)
{
  int g;
  pthread_mutex_lock(&lock);
  g = m->gone;
  pthread_mutex_unlock(&lock);
  return g;
}

/* the device on, its bytes into soundd's ring while they are wanted, the
   device off: 0, or -1 (what went wrong in why) */
static int run(struct mic * m, struct mynos_sound_ring_header * out, short * frames, int sound, char * why)
{
  unsigned int usize = MYNOS_USB_RING_HEADER + USB_RING, turns = 0, frame = m->channels * m->bytes;
  struct mynos_usb_ring_header * in = pages(usize);
  unsigned char * data = (unsigned char *)in + MYNOS_USB_RING_HEADER, rate[3];
  wire_writer w;
  int ret = -1, right = m->channels > 1 ? m->bytes : 0;
  if (!in) { strcpy(why, "out of memory"); return -1; }
  if (SETTING(m, m->alt, why) < 0) { free(in); return -1; }
  if (m->set_rate) {
    rate[0] = m->rate; rate[1] = m->rate >> 8; rate[2] = m->rate >> 16;
    if (usb_set(m, m->as, 0x22, 0x100, m->ep, rate, 3) < 0)
      mynos_log("uaudiod: %s: did not take %d Hz\n", m->name, m->rate);
  }
  volume_level(m, (int)__atomic_load_n(&out->level, __ATOMIC_ACQUIRE));
  in->size = USB_RING;
  begin(&w, "usb/1", 7);                           /* stream */
  wire_put_int(&w, m->id);
  wire_put_int(&w, m->as);
  wire_put_int(&w, m->rate / 1000 * (int)frame);   /* (a packet a millisecond) */
  wire_put_int(&w, USB_RING);
  if (call_int(usb, &w, in, (usize + PAGE - 1) / PAGE * PAGE, why, NULL) == 0) {
    ret = 0;
    while (__atomic_load_n(&out->wanted, __ATOMIC_ACQUIRE)) {
      unsigned int held = __atomic_load_n(&in->written, __ATOMIC_ACQUIRE) - in->read, n, i, at = in->read,
                   to = out->written, room;
      if (__atomic_load_n(&in->ended, __ATOMIC_ACQUIRE)) { strcpy(why, "unplugged"); ret = -1; break; }
      /* (every second: soundd still there? else nobody turns it off. Its
         registry entry, not its pid: a channel's peer may be one of its
         threads, which processInfo does not call alive: the Pi 400) */
      if (++turns % 200 == 0 && mynos_registryLookUp("sound") != sound) break;
      if (turns % 20 == 0) volume_level(m, (int)__atomic_load_n(&out->level, __ATOMIC_ACQUIRE));
      room = FRAMES - (to - __atomic_load_n(&out->read, __ATOMIC_ACQUIRE));
      n = held / frame;
      if (n > room) n = room;
      for (i = 0; i < n; i++, at += frame) {       /* each sample's two high bytes */
        unsigned int l = at + m->bytes - 2, r = l + right;
        short * f = frames + 2 * ((to + i) & (FRAMES - 1));
        f[0] = (short)(data[l & (USB_RING - 1)] | data[(l + 1) & (USB_RING - 1)] << 8);
        f[1] = (short)(data[r & (USB_RING - 1)] | data[(r + 1) & (USB_RING - 1)] << 8);
      }
      __atomic_store_n(&in->read, at, __ATOMIC_RELEASE);
      __atomic_store_n(&out->written, to + n, __ATOMIC_RELEASE);
      mynos_sleep(5000);
    }
    mynos_log("uaudiod: %s: %u packets, %u lost, %u bytes dropped\n", m->name, in->packets, in->lost,
              in->dropped);
  }
  SETTING(m, 0, NULL);
  free(in);
  return ret;
}

/* ---- a speaker ---- */

/* the output's feature units at 0 dB (or their most, if that is below):
   soundd's volume is the one the user moves */
static void output_volume(struct mic * m)
{
  int i, c;
  unsigned char b[2];
  for (i = 0; i < m->onv; i++) {
    int ix = m->ovunits[i] << 8 | m->ac, ch = m->ovch[i], v;
    int lo = usb_get(m, m->ac, 0x82, 0x200 | ch, ix, b, 2) == 2 ? (short)(b[0] | b[1] << 8) : 0;
    int hi = usb_get(m, m->ac, 0x83, 0x200 | ch, ix, b, 2) == 2 ? (short)(b[0] | b[1] << 8) : 0;
    v = hi < 0 ? hi : lo > 0 ? lo : 0;
    b[0] = (unsigned char)v; b[1] = (unsigned char)(v >> 8);
    for (c = ch; c <= (ch ? m->ochannels : 0); c++)
      usb_set(m, m->ac, 0x21, 0x200 | c, ix, b, 2);
  }
}

/* a feedback value (3 bytes: 10.14 frames a millisecond, full speed's; 4:
   16.16 a microframe, high speed's, or a millisecond, as some devices
   send it) as frames a millisecond, 16.16: 0 if it is none of those
   within 10% of the nominal rate */
static unsigned int feedback_rate(unsigned int v, unsigned int bytes, int rate)
{
  unsigned long long nominal = ((unsigned long long)rate << 16) / 1000, c[2];
  int k, n = 0;
  if (bytes == 3) c[n++] = (unsigned long long)(v & 0xFFFFFF) << 2;
  else if (bytes == 4) { c[n++] = (unsigned long long)v * 8; c[n++] = v; }
  for (k = 0; k < n; k++)
    if (c[k] * 10 >= nominal * 9 && c[k] * 10 <= nominal * 11) return (unsigned int)c[k];
  return 0;
}

/* a sample (16 bits) into the device's format: bytes of it, little-endian */
static void put_sample(unsigned char * d, unsigned int at, int v, int bytes)
{
  int k;
  unsigned int x = (unsigned int)v << (8 * (bytes - 2));
  for (k = 0; k < bytes; k++) d[(at + (unsigned int)k) & (USB_RING - 1)] = (unsigned char)(x >> (8 * k));
}

/* the device's setting on, soundd's mix into its packets while the device
   is there and soundd too, the device off: 0 (soundd ended), or -1
   (what went wrong in why) */
static int speak(struct mic * m, struct mynos_sound_ring_header * mix, const short * frames, int sound, char * why)
{
  unsigned int usize = MYNOS_USB_RING_HEADER + USB_RING, turns = 0, fb = (unsigned int)(m->ochannels * m->obytes);
  unsigned int step = (unsigned int)(((unsigned long long)MIX_RATE << 16) / (unsigned int)m->orate), pos = 0;
  unsigned int most = AHEAD_PACKETS * (4 + ((unsigned int)m->orate / 1000 + 1) * fb), acc = 0, under = 0;
  unsigned int in_rate = MIX_RATE, ahead = AHEAD_PACKETS;
  unsigned int seen = 0, per_ms = 0, facc = 0, fbs = 0;   /* the feedback: frames a ms, 16.16 */
  struct mynos_usb_ring_header * out = pages(usize);
  unsigned char * data = (unsigned char *)out + MYNOS_USB_RING_HEADER, rate[3];
  wire_writer w;
  int ret = -1;
  if (!out) { strcpy(why, "out of memory"); return -1; }
  if (usb_iface(6, m->id, m->os, m->oalt, why) < 0) { free(out); return -1; }
  if (m->oset_rate) {
    rate[0] = m->orate; rate[1] = m->orate >> 8; rate[2] = m->orate >> 16;
    if (usb_set(m, m->os, 0x22, 0x100, m->oep, rate, 3) < 0)
      mynos_log("uaudiod: %s: did not take %d Hz\n", m->name, m->orate);
  }
  output_volume(m);
  out->size = USB_RING;
  begin(&w, "usb/1", 7);                           /* stream: each packet whole */
  wire_put_int(&w, m->id);
  wire_put_int(&w, m->os);
  wire_put_int(&w, -1);
  wire_put_int(&w, USB_RING);
  if (call_int(usb, &w, out, (usize + PAGE - 1) / PAGE * PAGE, why, NULL) == 0) {
    for (;;) {
      unsigned int held, w0, r0, avail;
      if (__atomic_load_n(&out->ended, __ATOMIC_ACQUIRE)) { strcpy(why, "unplugged"); break; }
      if (gone(m)) { strcpy(why, "unplugged"); break; }
      if (++turns % 500 == 0 && mynos_registryLookUp("sound") != sound) { ret = 0; break; }
      /* packets while usbd's ring has room for them and the mix has their frames */
      {
        unsigned int info = __atomic_load_n(&out->feedback_info, __ATOMIC_ACQUIRE);
        if (info >> 8 != seen) {
          unsigned int v = feedback_rate(__atomic_load_n(&out->feedback, __ATOMIC_ACQUIRE), info & 15, m->orate);
          seen = info >> 8;
          if (v && !per_ms) mynos_log("uaudiod: %s: the device's clock: %u.%03u frames a ms\n", m->name,
                                      v >> 16, (unsigned int)(((unsigned long long)(v & 0xFFFF) * 1000) >> 16));
          if (v) { per_ms = v; fbs++; }
        }
      }
      for (;;) {
        unsigned int nf = (unsigned int)m->orate / 1000, len, at, i, need;
        /* soundd's frames at another rate (its duplex stream's: the device's
           own, so none resampled), and fewer packets ahead (sound.md's 9) */
        {
          unsigned int r = __atomic_load_n(&mix->rate, __ATOMIC_ACQUIRE), a = __atomic_load_n(&mix->ahead, __ATOMIC_ACQUIRE);
          unsigned int from = __atomic_load_n(&mix->rate_from, __ATOMIC_ACQUIRE);
          if (!r) r = MIX_RATE;
          if (!a) a = AHEAD_PACKETS;
          if (r != in_rate && (int)(mix->read + (pos >> 16) - from) >= 0) {   /* (from its first frame at that rate) */
            in_rate = r; step = (unsigned int)(((unsigned long long)r << 16) / (unsigned int)m->orate); pos = 0;
          }
          if (a != ahead) {                       /* (few: usbd's queue short too) */
            ahead = a; most = ahead * (4 + ((unsigned int)m->orate / 1000 + 1) * fb);
            __atomic_store_n(&out->ahead_ms, ahead < AHEAD_PACKETS ? DUPLEX_QUEUE_MS : 0, __ATOMIC_RELEASE);
          }
        }
        held = __atomic_load_n(&out->written, __ATOMIC_ACQUIRE) - __atomic_load_n(&out->read, __ATOMIC_ACQUIRE);
        if (per_ms) nf = (facc + per_ms) >> 16;   /* the device's pace */
        else if (acc + (unsigned int)m->orate % 1000 >= 1000) nf++;
        if (m->omax >= (int)fb && nf > (unsigned int)m->omax / fb) nf = (unsigned int)m->omax / fb;
        len = nf * fb;
        if (held + 4 + len > most) break;
        w0 = __atomic_load_n(&mix->written, __ATOMIC_ACQUIRE);
        r0 = mix->read;
        avail = w0 - r0;
        need = ((pos + step * nf) >> 16) + 1;     /* (the frame after the last, to interpolate) */
        if (avail > SINK_FRAMES || need > avail) { under++; break; }
        if (per_ms) facc = (facc + per_ms) & 0xFFFF;
        else acc = (acc + (unsigned int)m->orate % 1000) % 1000;
        at = out->written;
        for (i = 0; i < 4; i++) data[(at + i) & (USB_RING - 1)] = (unsigned char)(len >> (8 * i));
        at += 4;
        for (i = 0; i < nf; i++, pos += step) {
          unsigned int a = r0 + (pos >> 16), f = pos & 0xFFFF, c;
          const short * x = frames + 2 * (a & (SINK_FRAMES - 1)), * y = frames + 2 * ((a + 1) & (SINK_FRAMES - 1));
          int l = x[0] + (int)(((long long)(y[0] - x[0]) * f) >> 16);
          int r = x[1] + (int)(((long long)(y[1] - x[1]) * f) >> 16);
          if (m->ochannels == 1) { put_sample(data, at, (l + r) / 2, m->obytes); at += (unsigned int)m->obytes; continue; }
          put_sample(data, at, l, m->obytes); at += (unsigned int)m->obytes;
          put_sample(data, at, r, m->obytes); at += (unsigned int)m->obytes;
          for (c = 2; c < (unsigned int)m->ochannels; c++) { put_sample(data, at, 0, m->obytes); at += (unsigned int)m->obytes; }
        }
        __atomic_store_n(&mix->read, r0 + (pos >> 16), __ATOMIC_RELEASE);
        pos &= 0xFFFF;
        __atomic_store_n(&out->written, at, __ATOMIC_RELEASE);
      }
      mynos_sleep(ahead < AHEAD_PACKETS ? 1000 : 2000);   /* (few ahead: a duplex stream's) */
    }
    mynos_log("uaudiod: %s: %u packets played, %u failed, %u bytes dropped, the mix late %u times, "
              "%u values of its clock\n", m->name, out->packets, out->lost, out->dropped, under, fbs);
  }
  usb_iface(6, m->id, m->os, 0, NULL);             /* setting 0: nothing sent */
  free(out);
  return ret;
}

static void * speaker_thread(void * arg)
{
  struct mic * m = arg;
  unsigned int size = (MYNOS_SOUND_RING_HEADER + SINK_FRAMES * 4 + PAGE - 1) / PAGE * PAGE;
  char why[80];
  mynos_log("uaudiod: %s: a speaker, %d Hz, %d bits, %d channel%s\n", m->name, m->orate, m->obits,
            m->ochannels, m->ochannels == 1 ? "" : "s");
  while (!gone(m)) {                               /* a sink; again if soundd ends */
    int sound = mynos_registryLookUp("sound"), id, r;
    struct mynos_sound_ring_header * mix;
    wire_writer w;
    if (sound < 0) { mynos_sleep(1000000); continue; }
    mix = pages(size);
    if (!mix) break;
    mix->device = (unsigned int)m->id + 1;        /* the device, as its source says (soundd's duplex) */
    mix->out_rate = (unsigned int)m->orate;         /* its output's rate */
    strncpy(mix->name, m->name, sizeof mix->name);  /* (soundd's devices: by name) */
    begin(&w, "sound/1", 21);                      /* sink */
    wire_put_int(&w, SINK_FRAMES);
    id = call_int(sound, &w, mix, size, why, NULL);
    if (id < 0) {
      mynos_log("uaudiod: %s: no output: %s\n", m->name, why);
      free(mix);
      mynos_sleep(1000000);
      continue;
    }
    r = speak(m, mix, (const short *)((char *)mix + MYNOS_SOUND_RING_HEADER), sound, why);
    if (r < 0) mynos_log("uaudiod: %s: %s\n", m->name, why);
    begin(&w, "sound/1", 19);                      /* withdraw: the sound back to the card */
    wire_put_int(&w, id);
    call_int(sound, &w, NULL, 0, NULL, NULL);
    free(mix);
    if (r < 0) break;                              /* (unplugged; or the device refused) */
  }
  return NULL;
}

/* ---- a device: its interfaces claimed, its speaker's thread, its
   microphone ---- */

static void * mic_thread(void * arg)
{
  struct mic * m = arg;
  unsigned int size = (MYNOS_SOUND_RING_HEADER + FRAMES * 4 + PAGE - 1) / PAGE * PAGE;
  char why[80];
  int i, zero = 0;
  pthread_t spk;
  if (CLAIM(m, m->ac, why) < 0 || (m->as >= 0 && CLAIM(m, m->as, why) < 0) ||
      (m->os >= 0 && CLAIM(m, m->os, why) < 0)) {
    mynos_log("uaudiod: %s: not claimed: %s\n", m->name, why);
    goto end;
  }
  for (i = 0; i < m->nunits; i++)                  /* not muted */
    usb_set(m, m->ac, 0x21, 0x100, m->units[i] << 8 | m->ac, &zero, 1);
  if (m->os >= 0 && pthread_create(&spk, NULL, speaker_thread, m) == 0) pthread_detach(spk);
  if (m->as < 0) {                                 /* a speaker only */
    while (!gone(m)) mynos_sleep(1000000);
    goto released;
  }
  mynos_log("uaudiod: %s: a microphone, %d Hz, %d bits, %d channel%s\n", m->name, m->rate, m->bits,
            m->channels, m->channels == 1 ? "" : "s");
  volume_ranges(m);
  while (!gone(m)) {                               /* a source; again if soundd ends */
    int sound = mynos_registryLookUp("sound"), id, on = 0;
    struct mynos_sound_ring_header * out;
    wire_writer w;
    if (sound < 0) { mynos_sleep(1000000); continue; }
    out = pages(size);
    if (!out) break;
    out->frames = FRAMES;
    out->rate = m->rate;
    out->device = (unsigned int)m->id + 1;        /* the device (its sink says the same: sound.md's 9) */
    strncpy(out->name, m->name, sizeof out->name); /* (soundd's devices: by name) */
    begin(&w, "sound/1", 17);                      /* source */
    wire_put_int(&w, m->rate);
    wire_put_int(&w, m->channels);
    wire_put_int(&w, FRAMES);
    id = call_int(sound, &w, out, size, why, NULL);
    if (id < 0) { free(out); mynos_sleep(1000000); continue; }
    pthread_mutex_lock(&lock);
    m->source = id;
    pthread_mutex_unlock(&lock);
    while (!gone(m)) {
      begin(&w, "sound/1", 18);                    /* wanted */
      wire_put_int(&w, id);
      wire_put_int(&w, on);
      on = call_int(sound, &w, NULL, 0, why, NULL);
      if (on < 0) break;                           /* withdrawn, or soundd ended */
      if (on && run(m, out, (short *)((char *)out + MYNOS_SOUND_RING_HEADER), sound, why) < 0) {
        mynos_log("uaudiod: %s: %s\n", m->name, why);
        begin(&w, "sound/1", 19);                  /* withdraw: its recording told */
        wire_put_int(&w, id);
        call_int(sound, &w, NULL, 0, NULL, NULL);
        break;
      }
      on = 0;
    }
    pthread_mutex_lock(&lock);
    m->source = 0;
    pthread_mutex_unlock(&lock);
    free(out);
    if (!gone(m)) mynos_sleep(1000000);
  }
released:
  mynos_sleep(100000);                             /* (the speaker's thread sees it gone) */
  if (m->as >= 0) RELEASE(m, m->as);
  if (m->os >= 0) RELEASE(m, m->os);
  RELEASE(m, m->ac);
end:
  while (!gone(m)) mynos_sleep(1000000);           /* (its entry kept: not tried again) */
  pthread_mutex_lock(&lock);
  m->used = 0;
  pthread_mutex_unlock(&lock);
  return NULL;
}

/* a device new to us: a microphone's thread started, if it is one */
static void look(int id, const char * name)
{
  wire_writer w;
  wire_reader r;
  mynos_msg_t * msg;
  struct mic m;
  const char * c;
  unsigned int n;
  pthread_t t;
  int i;
  memset(&m, 0, sizeof m);
  m.used = 1;
  m.id = id;
  snprintf(m.name, sizeof m.name, "%s", *name ? name : "a USB device");
  begin(&w, "usb/1", 2);                           /* configuration */
  wire_put_int(&w, id);
  if (call(usb, &w, NULL, 0, &r, &msg, NULL, NULL) < 0) return;
  c = wire_get_string(&r, &n);
  i = r.error ? -1 : choose(&m, (const unsigned char *)c, (int)n);
  mynos_freeMsg(&msg);
  if (i < 0) return;
  pthread_mutex_lock(&lock);
  for (i = 0; i < MAXMIC && mics[i].used; i++) ;
  if (i < MAXMIC) mics[i] = m;
  pthread_mutex_unlock(&lock);
  if (i == MAXMIC) mynos_log("uaudiod: %s: too many microphones\n", m.name);
  else if (pthread_create(&t, NULL, mic_thread, &mics[i]) != 0) mics[i].used = 0;
  else pthread_detach(t);
}

int main(void)
{
  int i, k, n, changes, newest = 0;
  for (i = 0; (usb = mynos_registryLookUp("usb")) < 0; i++) {
    if (i == 20) return 0;                         /* no USB here: by choice */
    mynos_sleep(500000);
  }
  for (;;) {
    wire_writer w;
    wire_reader r;
    mynos_msg_t * m;
    struct { int id, audio; char name[64]; } devs[32];
    begin(&w, "usb/1", 0);                         /* devices */
    if (call(usb, &w, NULL, 0, &r, &m, NULL, NULL) < 0) return 1;  /* usbd ended: init starts us again */
    changes = (int)wire_get_int(&r);
    n = (int)wire_get_int(&r);
    for (i = 0; i < n && !r.error; i++) {
      int ifs, id = (int)wire_get_int(&r), audio = 0;
      char text[64];
      unsigned int len;
      const char * s;
      wire_get_string(&r, &len);                   /* place */
      for (k = 0; k < 3; k++) wire_get_int(&r);    /* vendor, product, class */
      wire_get_string(&r, &len);                   /* speed */
      s = wire_get_string(&r, &len);
      snprintf(text, sizeof text, "%.*s", r.error ? 0 : (int)len, s ? s : "");
      ifs = (int)wire_get_int(&r);
      for (k = 0; k < ifs && !r.error; k++) {
        int cls, sub;
        wire_get_int(&r);
        cls = (int)wire_get_int(&r);
        sub = (int)wire_get_int(&r);
        wire_get_int(&r);
        wire_get_int(&r);
        audio |= cls == 1 && sub == 2;
      }
      if (i < 32) { devs[i].id = id; devs[i].audio = audio; strcpy(devs[i].name, text); }
    }
    if (n > 32) n = 32;
    k = r.error;
    mynos_freeMsg(&m);
    if (k) return 1;
    /* those unplugged: their source withdrawn, which ends their thread's wait */
    for (k = 0; k < MAXMIC; k++) {
      int source = 0, sound;
      pthread_mutex_lock(&lock);
      for (i = 0; i < n && devs[i].id != mics[k].id; i++) ;
      if (mics[k].used && !mics[k].gone && i == n) { mics[k].gone = 1; source = mics[k].source; }
      pthread_mutex_unlock(&lock);
      if (source && (sound = mynos_registryLookUp("sound")) >= 0) {
        begin(&w, "sound/1", 19);
        wire_put_int(&w, source);
        call_int(sound, &w, NULL, 0, NULL, NULL);
      }
    }
    /* the new ones (usbd's numbers only grow) */
    for (i = 0, k = newest; i < n; i++) {
      if (devs[i].id > newest && devs[i].audio) look(devs[i].id, devs[i].name);
      if (devs[i].id > k) k = devs[i].id;
    }
    newest = k;
    begin(&w, "usb/1", 1);                         /* changed */
    wire_put_int(&w, changes);
    if (call_int(usb, &w, NULL, 0, NULL, NULL) < 0) return 1;
  }
}
