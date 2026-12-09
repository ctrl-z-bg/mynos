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
 * uaudiod: the driver of USB microphones (mynos-7xhb; USB Audio Class 1;
 * doc/decisions/usb.md, choice 5). No privilege: usbd (usb/1) gives it the
 * device's packets, and it offers soundd (sound/1) a source, so programs
 * record from it as from any microphone.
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

struct mic {
  int used, id;                     /* the device's number at usbd */
  int gone;                         /* unplugged */
  int source;                       /* soundd's number for it, or 0 */
  int ac, as, alt, ep;              /* its control and streaming interfaces, the
                                       setting, its endpoint */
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

/* a microphone's setting chosen among the configuration's: 0, or -1 */
static int choose(struct mic * m, const unsigned char * c, int len)
{
  int i, k, iface = -1, alt = 0, cls = 0, sub = 0, proto = 0, pcm = 0, ch = 0, bytes = 0, bits = 0,
      rate = 0, best = -1, last = 0;
  m->ac = m->as = -1;
  m->nunits = m->nv = 0;
  m->applied = -1;
  for (i = 0; i + 2 <= len && c[i] >= 2 && i + c[i] <= len; i += c[i]) {
    const unsigned char * p = c + i;
    if (p[1] == 4 && p[0] >= 9) {                  /* an interface's setting */
      iface = p[2]; alt = p[3]; cls = p[5]; sub = p[6]; proto = p[7];
      pcm = rate = last = 0;
      if (cls == 1 && sub == 1 && proto == 0 && m->ac < 0) m->ac = iface;
    } else if (cls != 1 || proto != 0)
      continue;                                    /* not audio, or class 2 or 3 */
    else if (p[1] == 0x24 && sub == 1 && p[2] == 6 && p[0] >= 7 && iface == m->ac) {
      if (p[5] >= 1 && (p[6] & 1) && m->nunits < 8) m->units[m->nunits++] = p[3];
      if (p[5] >= 1 && m->nv < 8) {                /* a volume: the master's, else each channel's */
        int c = (p[6] & 2) ? 0 : (p[0] >= 7 + p[5] && (p[6 + p[5]] & 2)) ? 1 : -1;
        if (c >= 0) { m->vunits[m->nv] = p[3]; m->vch[m->nv++] = c; }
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
    } else if (p[1] == 5 && p[0] >= 7 && sub == 2 && (p[2] & 0x80) && (p[3] & 3) == 1 && pcm &&
               ch >= 1 && bytes >= 2 && bytes <= 4 && rate >= 8000 && rate <= 96000) {
      int score = (bits == 16 ? 4 : 0) + (rate >= 44100 ? 2 : 0) + (ch <= 2 ? 1 : 0);
      last = 0;
      if (score > best) {
        best = score;
        last = 1;                                  /* (its class descriptor comes next) */
        m->as = iface; m->alt = alt; m->ep = p[2];
        m->channels = ch; m->bytes = bytes; m->bits = bits;
        m->rate = rate; m->set_rate = 0;
      }
    } else if (p[1] == 0x25 && last && p[0] >= 4 && p[2] == 1)
      m->set_rate = p[3] & 1;
  }
  return best >= 0 && m->ac >= 0 ? 0 : -1;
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

static void * mic_thread(void * arg)
{
  struct mic * m = arg;
  unsigned int size = (MYNOS_SOUND_RING_HEADER + FRAMES * 4 + PAGE - 1) / PAGE * PAGE;
  char why[80];
  int i, zero = 0;
  if (CLAIM(m, m->ac, why) < 0 || CLAIM(m, m->as, why) < 0) {
    mynos_log("uaudiod: %s: not claimed: %s\n", m->name, why);
    goto end;
  }
  for (i = 0; i < m->nunits; i++)                  /* not muted */
    usb_set(m, m->ac, 0x21, 0x100, m->units[i] << 8 | m->ac, &zero, 1);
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
  RELEASE(m, m->as);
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
