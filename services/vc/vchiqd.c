/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.
*/

/*
 * vchiqd: a Raspberry Pi's VideoCore, through VCHIQ (doc/decisions/media.md,
 * choice 11: the Pi's own H.264 decoder, mynos-rjgz). VCHIQ is the
 * VideoCore firmware's messaging: two sides in shared memory, each with its
 * slots of messages and its events, the firmware told where by the
 * mailbox's VCHIQ_INIT, a doorbell register to wake it. MyNOS is the
 * "slave" side, the firmware the "master" (as Linux is).
 *
 * Stage 1: the handshake. The slots allocated (below the
 * VideoCore's 1 GB window, its bus address 0xC0000000 + physical), slot
 * zero filled in, the firmware given its address, its side waited for, a
 * CONNECT sent and its CONNECT waited for: each step logged. Then it
 * stays: the firmware writes into the slots from then on, so their memory
 * must never be freed (the process's end would free it).
 *
 * Stage 2: the firmware's mmal service opened (VCHIQ's OPEN,
 * its OPENACK), and asked MMAL's version (GET_VERSION, a DATA message
 * between the two services' ports): MMAL answers. Every message is copied
 * out as it is read, so a slot of the firmware's goes back to it (its
 * recycle queue, its recycle event) once read to its end; a slot of ours
 * is taken only once the firmware gave it back.
 *
 * Stage 3: the firmware's H.264
 * decoder, MMAL's ril.video_decode, created; its ports read; its input
 * set to H.264, its output to I420; the component and its ports enabled.
 * Each step's status logged. Then (3c) /home/user/test.h264 decoded: its bytes
 * given in input buffers (MMAL's BUFFER_FROM_HOST, the data after it by a
 * VCHIQ bulk transmit), the pictures taken from output buffers (the
 * firmware's BUFFER_TO_HOST, the data by a bulk receive), each through a
 * page list the firmware copies by (the buffer's pages' addresses). Each
 * picture's checksum (FNV-1a of its Y, U, V), the time, the pictures a
 * second logged: H.264 is exact, so they are the software decoder's.
 *
 * Written from the protocol, as Linux's vchiq_core.c and vchiq_arm.c
 * (dual BSD-3-Clause / GPL-2.0) implement it: the shared structures'
 * layout must be theirs, byte for byte (the firmware's).
 *
 * The slots and the page lists are DMA memory mapped uncached
 * (MYNOS_DMA_UNCACHED): both sides write the same cache lines (our
 * trigger.fired beside the firmware's tx_pos), and a cached line written
 * back put the firmware's older values back (a transfer aborted, the
 * decoding stalled at 300 pictures a second). The pictures' buffers stay
 * cached, kept right by hand (dc cvac before the VideoCore reads, dc civac
 * before we read what it wrote). The clean and fresh calls on the slots
 * are harmless there and kept.
 */
#include <stdio.h>
#include <string.h>
#include <stddef.h>
#include <time.h>
#include <stdlib.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_registry.h>
#include <mynos_wire.h>
#include "../gpud/usage.h"

#ifdef __aarch64__

#define SLOT_SIZE       4096
#define MAX_SLOTS       128
#define SLOTS_PER_SIDE  64
#define DATA_SLOTS      64            /* 32 a side, as Linux's TOTAL_SLOTS */
#define FRAGMENTS       64            /* (bulk transfers' ends: a later stage) */
#define FRAGMENT_SIZE   128           /* two cache lines */
#define VCHIQ_MAGIC     ('V' << 24 | 'C' << 16 | 'H' << 8 | 'I')
#define VCHIQ_VERSION   8
#define VCHIQ_VERSION_MIN 3
#define DEBUG_MAX       11            /* VCHIQ_ENABLE_DEBUG: the firmware's too */

#define MSG_PADDING     0
#define MSG_CONNECT     1
#define MSG_OPEN        2
#define MSG_OPENACK     3
#define MSG_CLOSE       4
#define MSG_DATA        5
#define MSG_BULK_RX     6
#define MSG_BULK_TX     7
#define MSG_BULK_RX_DONE 8
#define MSG_BULK_TX_DONE 9
#define TYPE_SHIFT      24
#define MAKE_MSG(t, s, d) ((t) << TYPE_SHIFT | (s) << 12 | (d))

#define FW_VCHIQ_INIT   0x00048010    /* the mailbox's tag: the slots' bus address */
#define BUS_ALIAS       0xC0000000u   /* the VideoCore's view of the first GB */
#define BELL2           0x848         /* (in the page of 0x...B000) the VideoCore's doorbell */

#define FOURCC(a, b, c, d) ((a) << 24 | (b) << 16 | (c) << 8 | (d))   /* VCHIQ's */
#define MMAL_MAGIC      ('m' | 'm' << 8 | 'a' << 16 | 'l' << 24)       /* MMAL's */
#define MMAL_VERSION    15
#define MMAL_VERSION_MIN 10
#define MMAL_GET_VERSION 3
#define MMAL_COMPONENT_CREATE 4
#define MMAL_COMPONENT_DESTROY 5
#define MMAL_COMPONENT_ENABLE 6
#define MMAL_COMPONENT_DISABLE 7
#define MMAL_PORT_INFO_GET 8
#define MMAL_PORT_INFO_SET 9
#define MMAL_PORT_ACTION 10
#define MMAL_BUFFER_FROM_HOST 11
#define MMAL_BUFFER_TO_HOST 12
#define MMAL_EVENT_TO_HOST 16
#define MMAL_FLAG_EOS   1u
#define MMAL_TIME_UNKNOWN (1ULL << 63)
#define MMAL_PORT_ACTION_ENABLE 1
#define MMAL_PORT_ACTION_DISABLE 2
#define MMAL_FLAG_FRAME_END 4u
#define MMAL_FLAG_TRANSMISSION_FAILED 0x400u
#define MMAL_PORT_INPUT 2
#define MMAL_PORT_OUTPUT 3
#define MMAL_ES_VIDEO   3
#define MMAL_FOURCC(a, b, c, d) ((unsigned)(a) | (unsigned)(b) << 8 | (unsigned)(c) << 16 | (unsigned)(d) << 24)
#define MMAL_H264       MMAL_FOURCC('H', '2', '6', '4')
#define MMAL_I420       MMAL_FOURCC('I', '4', '2', '0')
#define MY_PORT         1             /* our mmal service's port */
#define AUDS_PORT       2             /* our audio service's (mynos-b66o.8) */

struct event { int armed, fired, unused; };
struct shared {
  int initialised, slot_first, slot_last, slot_sync;
  struct event trigger;
  int tx_pos;
  struct event recycle;
  int slot_queue_recycle;
  struct event sync_trigger, sync_release;
  int slot_queue[SLOTS_PER_SIDE];
  int debug[DEBUG_MAX];
};
struct slot_info { short use_count, release_count; };
struct slot_zero {
  int magic;
  short version, version_min;
  int slot_zero_size, slot_size, max_slots, max_slots_per_side;
  int platform_data[2];
  struct shared master, slave;
  struct slot_info slots[MAX_SLOTS];
};
struct header { int msgid; unsigned int size; };

_Static_assert(sizeof(struct shared) == 372, "VCHIQ's shared state");
_Static_assert(sizeof(struct slot_zero) == 1288, "VCHIQ's slot zero");

static char * base;                   /* the slots, slot 0 first */

/* every line logged, kept: written to /var/www/vchiqd.txt once /home/user is
   there (httpd serves it: a Pi without a serial cable or a paste) */
#include <stdarg.h>
static char log_kept[131072];
static size_t log_used;
static void vlog(const char * fmt, ...)
{
  char line[512];
  va_list a;
  static struct timespec t0;
  struct timespec t;
  int n;
  clock_gettime(CLOCK_MONOTONIC, &t);
  if (t0.tv_sec == 0 && t0.tv_nsec == 0) t0 = t;
  n = snprintf(line, sizeof line, "%6ld ", (long)((t.tv_sec - t0.tv_sec) * 1000 + (t.tv_nsec - t0.tv_nsec) / 1000000));
  va_start(a, fmt);
  vsnprintf(line + n, sizeof line - (size_t)n, fmt, a);
  va_end(a);
  mynos_log("%s", line);
  if (log_used + strlen(line) >= sizeof log_kept) log_used = 0;   /* (full: from the start again) */
  memcpy(log_kept + log_used, line, strlen(line));
  log_used += strlen(line);
}
static void log_save(void)
{
  FILE * f = fopen("/var/www/vchiqd.txt", "w");
  if (!f) return;
  fwrite(log_kept, 1, log_used, f);
  fclose(f);
}
static int pi4;                       /* a Pi 4's or 400's (36-bit page lists) */
static struct slot_zero * zero;
static volatile unsigned int * bells;

/* the caches and the VideoCore (as usbd's, genet.c's) */
static void clean(const void * p, size_t n)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + n;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
}
static void fresh(const void * p, size_t n)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + n;
  __asm__ volatile ("dsb sy" : : : "memory");
  for (; a < end; a += 64) __asm__ volatile ("dc civac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
}

static char * slot(int i) { return base + (size_t)i * SLOT_SIZE; }

/* the master's (the firmware's) event signalled: fired set, the doorbell rung
   (also when not armed: a doorbell more is harmless, one less a stall) */
static void signal_master(struct event * e)
{
  fresh(e, sizeof *e);
  e->fired = 1;
  clean(e, sizeof *e);
  bells[BELL2 / 4] = 0;
}

/* a message of ours, at our tx_pos, in our slots: padding to a slot's end
   if it does not fit; a new slot only once the firmware gave it back (our
   slot_queue, up to its slot_queue_recycle): 0, or -1 if none came in 2 s */
static int tx_pos;
static int send_message(int msgid, const void * data, unsigned int size)
{
  unsigned int stride = (sizeof(struct header) + size + 7) & ~7u;
  struct header * h;
  int qi, t;
  if (stride > SLOT_SIZE) return -1;
  if (SLOT_SIZE - (tx_pos & (SLOT_SIZE - 1)) < (int)stride) {
    struct header * pad;
    qi = (tx_pos / SLOT_SIZE) & (SLOTS_PER_SIDE - 1);
    pad = (struct header *)(slot(zero->slave.slot_queue[qi]) + (tx_pos & (SLOT_SIZE - 1)));
    pad->msgid = MAKE_MSG(MSG_PADDING, 0, 0);
    pad->size = SLOT_SIZE - (tx_pos & (SLOT_SIZE - 1)) - sizeof *pad;
    clean(pad, sizeof *pad);
    tx_pos += SLOT_SIZE - (tx_pos & (SLOT_SIZE - 1));
  }
  qi = tx_pos / SLOT_SIZE;
  if ((tx_pos & (SLOT_SIZE - 1)) == 0) {
    for (t = 0; ; t++) {
      fresh(&zero->slave.slot_queue_recycle, sizeof(int));
      if (qi < zero->slave.slot_queue_recycle) break;
      if (t == 200) { vlog("vchiqd: no slot back from the VideoCore\n"); return -1; }
      mynos_sleep(10000);
    }
    fresh(&zero->slave.slot_queue[qi & (SLOTS_PER_SIDE - 1)], sizeof(int));
  }
  h = (struct header *)(slot(zero->slave.slot_queue[qi & (SLOTS_PER_SIDE - 1)]) + (tx_pos & (SLOT_SIZE - 1)));
  if (size) memcpy(h + 1, data, size);
  h->size = size;
  h->msgid = msgid;
  clean(h, sizeof *h + size);
  tx_pos += stride;
  fresh(&zero->slave.tx_pos, sizeof(int));
  zero->slave.tx_pos = tx_pos;
  clean(&zero->slave.tx_pos, sizeof(int));
  signal_master(&zero->master.trigger);
  return 0;
}

/* a slot of the firmware's, read to its end: back to it */
static void recycle(int s)
{
  int r;
  fresh(&zero->master, sizeof zero->master);
  r = zero->master.slot_queue_recycle;
  zero->master.slot_queue[r & (SLOTS_PER_SIDE - 1)] = s;
  clean(&zero->master.slot_queue[r & (SLOTS_PER_SIDE - 1)], sizeof(int));
  zero->master.slot_queue_recycle = r + 1;
  clean(&zero->master.slot_queue_recycle, sizeof(int));
  signal_master(&zero->master.recycle);
}

/* what came: the handshake's CONNECT, our service's OPENACK (its port,
   its version); its DATA messages and bulk completions, queued (copied: the
   slot goes back) */
static int connected, mmal_port = -1, mmal_version;
/* the firmware's audio service, AUDS (Linux's bcm2835-audio,
   vc_vchi_audioserv_defs.h): its port, its version; its RESULTs (0 ok)
   and the bytes its COMPLETEs said it played */
static int auds_port = -1, auds_version, auds_got, auds_result;
static unsigned long long auds_sent, auds_done;
struct auds_msg { int type; unsigned int u[4]; };   /* 20 bytes: the type, its union */
#define AUDS_RESULT   0
#define AUDS_COMPLETE 1
#define AUDS_CONFIG   2
#define AUDS_CONTROL  3
#define AUDS_OPEN     4
#define AUDS_START    6
#define AUDS_STOP     7
#define AUDS_WRITE    8
#define AUDS_DEST_HDMI 2
#define AUDS_PACKET   4000            /* data in messages of this much (version 2) */
#define QUEUE 64
static struct { int type; unsigned int len; unsigned char data[512]; } queue[QUEUE];
static int q_head, q_count;

static void handle(struct header * h)
{
  int type = (unsigned int)h->msgid >> TYPE_SHIFT, src = (h->msgid >> 12) & 0xFFF, dst = h->msgid & 0xFFF;
  if (type == MSG_PADDING) return;
  if (type == MSG_CONNECT) { connected = 1; return; }
  if (type == MSG_OPENACK && dst == AUDS_PORT) {
    auds_port = src;
    if (h->size >= 2) { fresh(h + 1, 2); auds_version = *(short *)(h + 1); }
    return;
  }
  if (type == MSG_DATA && dst == AUDS_PORT && h->size >= 8) {
    struct auds_msg m;
    memset(&m, 0, sizeof m);
    fresh(h + 1, h->size < sizeof m ? h->size : sizeof m);
    memcpy(&m, h + 1, h->size < sizeof m ? h->size : sizeof m);
    if (m.type == AUDS_RESULT) { auds_result = (int)m.u[0]; auds_got = 1; }
    else if (m.type == AUDS_COMPLETE) auds_done += m.u[0];
    return;
  }
  if (type == MSG_OPENACK && dst == MY_PORT) {
    mmal_port = src;
    if (h->size >= 2) { fresh(h + 1, 2); mmal_version = *(short *)(h + 1); }
    return;
  }
  if ((type == MSG_DATA || type == MSG_BULK_RX_DONE || type == MSG_BULK_TX_DONE) && dst == MY_PORT) {
    int at;
    if (q_count == QUEUE) { vlog("vchiqd: the message queue is full: one lost\n"); return; }
    at = (q_head + q_count++) % QUEUE;
    queue[at].type = type;
    queue[at].len = h->size < sizeof queue[at].data ? h->size : sizeof queue[at].data;
    fresh(h + 1, queue[at].len);
    memcpy(queue[at].data, h + 1, queue[at].len);
    return;
  }
  vlog("vchiqd: the VideoCore's message %d (%d bytes, ports %d to %d)\n", type, h->size, src, dst);
}

/* the queued message at place i (0 the oldest) taken out */
static void unqueue(int i, int * type, unsigned char * data, unsigned int * len)
{
  int at = (q_head + i) % QUEUE, k;
  *type = queue[at].type;
  *len = queue[at].len;
  memcpy(data, queue[at].data, queue[at].len);
  for (k = i; k > 0; k--) queue[(q_head + k) % QUEUE] = queue[(q_head + k - 1) % QUEUE];
  q_head = (q_head + 1) % QUEUE;
  q_count--;
}

/* the master's messages, from rx_pos on, each handled; a slot read to its
   end, recycled */
static int rx_pos;
static int receive(void)
{
  int end;
  fresh(&zero->master, sizeof zero->master);
  end = zero->master.tx_pos;
  while (rx_pos != end) {
    int qi = (rx_pos / SLOT_SIZE) & (SLOTS_PER_SIDE - 1), s = zero->master.slot_queue[qi];
    struct header * h;
    if (s <= 0 || s >= MAX_SLOTS) { vlog("vchiqd: the VideoCore's slot %d at %d: not a slot\n", s, rx_pos); return -1; }
    h = (struct header *)(slot(s) + (rx_pos & (SLOT_SIZE - 1)));
    fresh(h, sizeof *h);
    handle(h);
    rx_pos += (int)((sizeof *h + h->size + 7) & ~7u);
    if ((rx_pos & (SLOT_SIZE - 1)) == 0) recycle(s);
  }
  return 0;
}

/* the firmware's messages read until *flag is set: 1, or 0 after 2 s */
static int wait_for(int * flag)
{
  int t;
  for (t = 0; t < 200; t++) {
    if (receive() < 0) return 0;
    if (*flag) return 1;
    mynos_sleep(10000);
  }
  return 0;
}

/* ---- MMAL (Linux's vchiq-mmal/mmal-msg*.h, the firmware's layout) ---- */

struct mmal_header { unsigned int magic, type, control_service, context, status, padding; };
struct mmal_port {
  unsigned int priv, name, type;
  unsigned short index, index_all;
  unsigned int is_enabled, format, buffer_num_min, buffer_size_min, buffer_alignment_min,
    buffer_num_recommended, buffer_size_recommended, buffer_num, buffer_size, component,
    userdata, capabilities;
};
struct mmal_format {
  unsigned int type, encoding, encoding_variant, es, bitrate, flags, extradata_size, extradata;
};
struct mmal_video {
  unsigned int width, height;
  int crop_x, crop_y, crop_w, crop_h, rate_num, rate_den, par_num, par_den;
  unsigned int color_space;
};
/* (PORT_INFO_GET's answer and PORT_INFO_SET's request share this tail) */
struct mmal_port_info {
  struct mmal_port port;
  struct mmal_format format;
  struct mmal_video video;           /* (the union's largest member) */
  unsigned char extradata[128];
};
_Static_assert(sizeof(struct mmal_port) == 64, "MMAL's port");
_Static_assert(sizeof(struct mmal_video) == 44, "MMAL's video format");

static unsigned int mmal_context;

/* an MMAL message (its header, then its body of len bytes) to the mmal
   service, not waited for: 0, or -1 */
static int mmal_send(unsigned int type, const void * body, unsigned int len)
{
  unsigned char m[512];
  struct mmal_header * h = (struct mmal_header *)m;
  if (sizeof *h + len > sizeof m) return -1;
  memset(h, 0, sizeof *h);
  h->magic = MMAL_MAGIC;
  h->type = type;
  h->context = ++mmal_context;
  memcpy(m + sizeof *h, body, len);
  return send_message(MAKE_MSG(MSG_DATA, MY_PORT, mmal_port), m, sizeof *h + len);
}

/* an MMAL request, its answer of the same type waited for (2 s; other
   messages stay queued): the answer's body in *out (at most outlen
   bytes), its length; -1 if none came */
static int mmal_call(unsigned int type, const void * body, unsigned int len, void * out, unsigned int outlen)
{
  int t, i;
  if (mmal_send(type, body, len) < 0) return -1;
  for (t = 0; t < 200; t++) {
    if (receive() < 0) return -1;
    for (i = 0; i < q_count; i++) {
      int at = (q_head + i) % QUEUE, vt;
      struct mmal_header * r = (struct mmal_header *)queue[at].data;
      unsigned char d[512];
      unsigned int n;
      if (queue[at].type != MSG_DATA || queue[at].len < sizeof *r || r->magic != MMAL_MAGIC || r->type != type) continue;
      unqueue(i, &vt, d, &n);
      n -= sizeof *r;
      if (n > outlen) n = outlen;
      memcpy(out, d + sizeof *r, n);
      return (int)n;
    }
    mynos_sleep(10000);
  }
  vlog("vchiqd: MMAL did not answer request %u in 2 s\n", type);
  return -1;
}

static void fourcc_text(unsigned int f, char * s)
{
  int i;
  for (i = 0; i < 4; i++) { unsigned c = (f >> (8 * i)) & 255; s[i] = c >= 32 && c < 127 ? (char)c : '?'; }
  s[4] = 0;
}

/* a port's state (PORT_INFO_GET): its handle, or 0 */
#define OUT_BUFFERS 3
struct port_reply { unsigned int status, component, port_type, port_index; int found; unsigned int handle; struct mmal_port_info info; };
static unsigned int get_port(unsigned int component, unsigned int type, struct port_reply * r)
{
  unsigned int q[3] = { component, type, 0 };
  char enc[5];
  memset(r, 0, sizeof *r);
  if (mmal_call(MMAL_PORT_INFO_GET, q, sizeof q, r, sizeof *r) < (int)offsetof(struct port_reply, info.extradata)) return 0;
  fourcc_text(r->info.format.encoding, enc);
  if (r->status != 0) vlog("vchiqd: the decoder's %s: status %u, handle %u, %s %ux%u, buffers %u x %u bytes (at least %u x %u)\n",
            type == MMAL_PORT_INPUT ? "input" : "output", r->status, r->handle, enc,
            r->info.video.width, r->info.video.height, r->info.port.buffer_num_recommended,
            r->info.port.buffer_size_recommended, r->info.port.buffer_num_min, r->info.port.buffer_size_min);
  return r->status == 0 ? r->handle : 0;
}

/* a port's format set (PORT_INFO_SET): its status */
static int set_port(unsigned int component, unsigned int type, struct port_reply * cur, unsigned int encoding,
                    unsigned int w, unsigned int h, unsigned int nbuf, unsigned int size)
{
  struct { unsigned int component, type, index; struct mmal_port_info info; } q;
  struct port_reply r;
  memset(&q, 0, sizeof q);
  q.component = component;
  q.type = type;
  q.info = cur->info;
  q.info.port.buffer_num = nbuf ? nbuf : cur->info.port.buffer_num_recommended;
  q.info.port.buffer_size = size ? size : cur->info.port.buffer_size_recommended;
  q.info.format.type = MMAL_ES_VIDEO;
  q.info.format.encoding = encoding;
  q.info.format.encoding_variant = 0;
  q.info.format.extradata_size = 0;
  q.info.video.width = (w + 31) & ~31u;
  q.info.video.height = (h + 15) & ~15u;
  q.info.video.crop_x = q.info.video.crop_y = 0;
  q.info.video.crop_w = (int)w;
  q.info.video.crop_h = (int)h;
  q.info.video.rate_num = 30;
  q.info.video.rate_den = 1;
  q.info.video.par_num = q.info.video.par_den = 1;
  if (mmal_call(MMAL_PORT_INFO_SET, &q, sizeof q, &r, sizeof r) < 4) return -1;
  if (r.status != 0) vlog("vchiqd: the decoder's %s not set: status %u\n", type == MMAL_PORT_INPUT ? "input" : "output", r.status);
  return (int)r.status;
}

/* ---- 3c: buffers, page lists, bulk transfers ---- */

/* MMAL's buffer message (BUFFER_FROM_HOST and _TO_HOST alike) */
struct mmal_buffer {
  unsigned int drv_magic, drv_component, drv_port, drv_context;
  unsigned int ref[4];
  unsigned int next, priv, cmd, data, alloc_size, length, offset, flags;
  long long pts, dts;
  unsigned int type, user_data;
  unsigned int video[10];             /* (planes, offsets, pitches, flags) */
  int is_zero_copy, has_reference;
  unsigned int payload_in_message;
  unsigned char short_data[128];
};
_Static_assert(sizeof(struct mmal_buffer) == 272, "MMAL's buffer message");

struct buf {
  char * v; unsigned long phys; unsigned int size;
  unsigned int * pl; unsigned long pl_phys;   /* its page list's page */
  int busy;
};

static int buf_alloc(struct buf * b, unsigned int size)
{
  int pages = (int)((size + 4095) / 4096);
  b->size = size;
  b->busy = 0;
  if (!(b->v = mynos_dmaAlloc(pages, &b->phys))) return -1;
  if (!(b->pl = mynos_dmaAlloc(1 | MYNOS_DMA_UNCACHED, &b->pl_phys))) return -1;
  return 0;
}

/* a page list of the buffer's first len bytes (Linux's create_pagelist,
   the buffer in one physical piece): its bus address; the firmware reads
   it (type 0, PAGELIST_WRITE) or writes it (1, PAGELIST_READ) */
static unsigned int page_list(struct buf * b, unsigned int len, int type)
{
  unsigned int pages = (len + 4095) / 4096, k = 0, done = 0;
  b->pl[0] = len;
  b->pl[1] = (unsigned int)type;      /* (type, then offset 0, as two shorts) */
  while (done < pages) {
    unsigned long a = b->phys + (unsigned long)done * 4096;
    unsigned int n;
    if (pi4) {                        /* (the 40-bit DMA's view: an address / 16) */
      n = pages - done > 256 ? 256 : pages - done;
      b->pl[2 + k++] = (unsigned int)((a >> 4) & ~0xFFUL) | (n - 1);
    } else {
      n = pages - done > 4096 ? 4096 : pages - done;
      b->pl[2 + k++] = (unsigned int)((BUS_ALIAS + a) & ~0xFFFUL) | (n - 1);
    }
    done += n;
  }
  clean(b->pl, (2 + k) * 4);
  return BUS_ALIAS + (unsigned int)b->pl_phys;
}

/* the bulk transfers asked and not done, each way: at most 4 (the
   firmware's queue of a service's bulks, VCHIQ_NUM_SERVICE_BULKS: a fifth
   overwrote the first, and the transfers no longer matched) */
static int bulk_tx_out, bulk_rx_out;
#define BULKS 4

static int bulk(int dir, struct buf * b, unsigned int len)
{
  unsigned int payload[2];
  if (dir == MSG_BULK_TX) bulk_tx_out++; else bulk_rx_out++;
  /* a whole number of words, as Linux's and the firmware's own MMAL ask
     (38271 bytes, the stream's end, were aborted: TRANSMISSION_FAILED); the
     buffers are whole pages, the MMAL header keeps the true length */
  len = (len + 3) & ~3u;
  payload[0] = page_list(b, len, dir == MSG_BULK_TX ? 0 : 1);
  payload[1] = len;
  return send_message(MAKE_MSG(dir, MY_PORT, mmal_port), payload, sizeof payload);
}

/* a buffer given to a port: an output's empty, an input's with len bytes
   (then sent by a bulk transmit) */
static int give(unsigned int component, unsigned int port, unsigned int context, struct buf * b,
                unsigned int len, unsigned int flags, int input, long long pts)
{
  struct mmal_buffer m;
  memset(&m, 0, sizeof m);
  m.drv_magic = MMAL_MAGIC;
  m.drv_component = component;
  m.drv_port = port;
  m.drv_context = context;
  m.data = (unsigned int)b->phys;
  m.alloc_size = b->size;
  m.length = input ? len : 0;
  m.flags = input ? flags : 0;
  m.pts = pts;
  m.dts = (long long)MMAL_TIME_UNKNOWN;
  b->busy = 1;
  if (mmal_send(MMAL_BUFFER_FROM_HOST, &m, sizeof m) < 0) return -1;
  if (input && len > 0) {
    clean(b->v, len);
    return bulk(MSG_BULK_TX, b, len);
  }
  return 0;
}

/* ---- 4: the decoder as a service, decode/1 ----

   One session at a time (a second client is told the decoder is busy:
   mediad decodes in software then). The client (mediad's vcodec.c) opens
   it with its pictures' size, shares a ring of picture slots (the next
   message after the request, MYNOS_IPC_SHARED), then sends packets (H.264
   in Annex B, each a frame, with its time) and takes pictures. A thread of
   ours (pump) keeps the firmware fed between the client's requests:
   packets wait in a queue for an input buffer; a picture received goes
   into a free slot (copied from the output buffer, which goes back to the
   decoder at once); a slot given to the client is its until its next
   request. The buffers are allocated once, for 1920x1088 (MyNOS gives DMA
   memory back to no one: no dmaFree), and kept for the next sessions. */

#define MAX_W     1920
#define MAX_H     1088
#define N_IN      4
#define IN_SIZE   (512u * 1024u)
#define OUT_SIZE  ((unsigned int)MAX_W * MAX_H * 3 / 2)
#define RING_MAX  8
#define FIFO      256
#define FIFO_FULL 16                    /* packets waiting: a client's send waits */
#define SERVICE   "decode/1"
/* caps' rate: 1920x1088 at 60, the decoder's own (on a Pi 400 it decoded
   360 pictures of 1080p in 4.1 to 4.3 s, about 85 a second) */
#define RATE      (1920LL * 1088 * 60)

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;

static struct buf ib[N_IN], ob[OUT_BUFFERS];
static int bufs_ready;

struct pkt { unsigned char * d; unsigned int len, at, flags; long long pts; };
struct pic { int k; unsigned int len, flags; long long pts; unsigned int video[10]; };

/* an answer pump looks for among the messages (disable_port) */
static struct { unsigned int type, status; int got; } awaited;

static struct {
  int on, enabled, broken, component_on;
  unsigned int component;
  struct port_reply in, out;
  int w, h;
  unsigned int out_size;                /* a picture's buffer, a slot's */
  struct pkt q[FIFO]; int qh, qn;       /* packets waiting for an input buffer */
  struct pic rx[OUT_BUFFERS]; int rxn;  /* bulk receives asked, in order */
  struct pic done[OUT_BUFFERS]; int dn; /* pictures received, waiting for a slot */
  mynos_msg_t * ring; int slots;
  int state[RING_MAX];                  /* 0 free, 1 a picture, 2 the client's */
  struct pic shown[RING_MAX];
  int fill[RING_MAX], fh, fn;           /* the slots with a picture, in order */
  int held;                             /* the client's slot, or -1 */
  int eos_out;                          /* the stream's end came out */
  long long packets, pictures, dropped;
  double t0;
} S;

static double now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

/* an output buffer back to the decoder (or kept, the ports off) */
static void give_out(int k)
{
  if (!S.enabled) { ob[k].busy = 0; return; }
  if (give(S.component, S.out.handle, 100 + (unsigned int)k, &ob[k], 0, 0, 0, (long long)MMAL_TIME_UNKNOWN) < 0) S.broken = 1;
}

/* the queued packets into the free input buffers (a packet larger than a
   buffer in several, the last marked the frame's end) */
static int feed(void)
{
  int i, progress = 0;
  while (S.enabled && S.qn > 0 && bulk_tx_out < BULKS) {
    struct pkt * p = &S.q[S.qh];
    unsigned int n, flags = 0;
    for (i = 0; i < N_IN && ib[i].busy; i++) ;
    if (i == N_IN) break;
    n = p->len - p->at;
    if (n > IN_SIZE) n = IN_SIZE;
    if (n) memcpy(ib[i].v, p->d + p->at, n);
    if (p->at + n == p->len) flags = MMAL_FLAG_FRAME_END | p->flags;
    if (give(S.component, S.in.handle, (unsigned int)i, &ib[i], n, flags, 1,
             p->at == 0 ? p->pts : (long long)MMAL_TIME_UNKNOWN) < 0) { S.broken = 1; return progress; }
    p->at += n;
    if (p->at == p->len) { free(p->d); p->d = NULL; S.qh = (S.qh + 1) % FIFO; S.qn--; }
    progress = 1;
  }
  return progress;
}

/* the pictures received into free slots: copied, their buffers back to
   the decoder (the ports off: dropped) */
static int deliver(void)
{
  int progress = 0;
  while (S.dn > 0) {
    struct pic p = S.done[0];
    int sl = -1, i;
    if (S.enabled && S.ring) {
      for (i = 0; i < S.slots; i++) if (S.state[i] == 0) { sl = i; break; }
      if (sl < 0) break;                /* (all taken: the decoder waits) */
      fresh(ob[p.k].v, p.len);
      memcpy((char *)S.ring->start + (size_t)sl * S.out_size, ob[p.k].v, p.len);
      S.state[sl] = 1;
      S.shown[sl] = p;
      S.fill[(S.fh + S.fn++) % RING_MAX] = sl;
      S.pictures++;
    } else if (S.enabled) break;        /* (no ring yet: kept) */
    else S.dropped++;
    memmove(S.done, S.done + 1, (size_t)--S.dn * sizeof *S.done);
    give_out(p.k);
    progress = 1;
  }
  return progress;
}

/* the firmware's messages, the queue fed, the pictures delivered: whether
   anything moved (the lock held) */
static int pump(void)
{
  int progress = feed();
  if (receive() < 0) { S.broken = 1; return progress; }
  while (q_count > 0) {
    unsigned char d[512];
    unsigned int len;
    int type;
    struct mmal_header * mh;
    unqueue(0, &type, d, &len);
    progress = 1;
    if (type == MSG_BULK_TX_DONE) {
      bulk_tx_out--;
      if (len >= 4 && *(int *)d < 0) vlog("vchiqd: a packet's transfer was aborted\n");
      continue;
    }
    if (type == MSG_BULK_RX_DONE) {
      int actual = len >= 4 ? *(int *)d : -1;
      struct pic p;
      bulk_rx_out--;
      if (S.rxn == 0) { vlog("vchiqd: a picture's transfer done, none asked\n"); continue; }
      p = S.rx[0];
      memmove(S.rx, S.rx + 1, (size_t)--S.rxn * sizeof *S.rx);
      if (p.flags & MMAL_FLAG_EOS) S.eos_out = 1;
      if (actual < 0) { vlog("vchiqd: a picture's transfer was aborted\n"); S.dropped++; give_out(p.k); continue; }
      if (p.len == 0) { give_out(p.k); continue; }   /* (the stream's end, without a picture) */
      S.done[S.dn++] = p;
      continue;
    }
    if (type != MSG_DATA || len < sizeof *mh) continue;
    mh = (struct mmal_header *)d;
    if (mh->type == MMAL_BUFFER_TO_HOST && len >= sizeof *mh + offsetof(struct mmal_buffer, short_data)) {
      /* (the firmware's message is shorter than ours: no short data) */
      struct mmal_buffer * m = (struct mmal_buffer *)(d + sizeof *mh);
      unsigned int c;
      memset(d + len, 0, sizeof d - len);
      c = m->drv_context;
      if (c < N_IN) {
        ib[c].busy = 0;
        if (m->flags & MMAL_FLAG_TRANSMISSION_FAILED) vlog("vchiqd: a packet not received by the decoder\n");
        continue;
      }
      if (c >= 100 && c < 100 + OUT_BUFFERS) {
        int k = (int)c - 100;
        /* (an empty one is only a buffer back; the stream's end, though
           empty, has a bulk transfer of 8 bytes behind it all the same, as
           Linux's: left unasked, the firmware waited for it, and the port
           was never disabled) */
        if (m->length == 0 && !(m->flags & MMAL_FLAG_EOS)) { give_out(k); continue; }
        if (m->payload_in_message || m->length > ob[k].size || S.rxn == OUT_BUFFERS) {
          vlog("vchiqd: a picture of %u bytes not taken\n", m->length);
          give_out(k);
          continue;
        }
        fresh(ob[k].v, m->length);
        S.rx[S.rxn].k = k;
        S.rx[S.rxn].len = m->length;
        S.rx[S.rxn].flags = m->flags;
        S.rx[S.rxn].pts = m->pts;
        memcpy(S.rx[S.rxn].video, m->video, sizeof m->video);
        S.rxn++;
        if (bulk(MSG_BULK_RX, &ob[k], m->length ? m->length : 8) < 0) S.broken = 1;
        continue;
      }
      continue;
    }
    if (awaited.type && mh->type == awaited.type) {
      awaited.type = 0;
      awaited.status = len >= sizeof *mh + 4 ? *(unsigned int *)(d + sizeof *mh) : 1;
      awaited.got = 1;
      continue;
    }
    if (mh->type == MMAL_EVENT_TO_HOST) continue;   /* (a format's change: the size is the client's) */
    vlog("vchiqd: MMAL message %u (status %u) not asked for: dropped\n", mh->type, mh->status);
  }
  progress |= deliver();
  if (progress) pthread_cond_broadcast(&changed);
  return progress;
}

static void * pump_thread(void * arg)
{
  (void)arg;
  mynos_threadName("vchiqd-pump");
  for (;;) {
    int progress = 0;
    pthread_mutex_lock(&lock);
    if (S.on && S.enabled && !S.broken) progress = pump();
    else if (auds_port >= 0) receive();         /* (the audio's COMPLETEs) */
    pthread_mutex_unlock(&lock);
    if (!progress) mynos_sleep(S.on ? 1000 : 20000);
  }
  return NULL;
}

/* the ports enabled, the output buffers given */
static int ports_on(void)
{
  struct { unsigned int component, port, action; struct mmal_port p; } a;
  struct port_reply * ports[2] = { &S.in, &S.out };
  unsigned int st;
  int i;
  for (i = 0; i < 2; i++) {
    memset(&a, 0, sizeof a);
    a.component = S.component;
    a.port = ports[i]->handle;
    a.action = MMAL_PORT_ACTION_ENABLE;
    a.p = ports[i]->info.port;
    a.p.buffer_num = i == 0 ? N_IN : OUT_BUFFERS;
    a.p.buffer_size = i == 0 ? IN_SIZE : S.out_size;
    if (mmal_call(MMAL_PORT_ACTION, &a, sizeof a, &st, sizeof st) < 4 || st != 0) {
      vlog("vchiqd: the decoder's %s not enabled\n", i == 0 ? "input" : "output");
      return -1;
    }
  }
  S.enabled = 1;
  S.eos_out = 0;
  for (i = 0; i < OUT_BUFFERS; i++) give_out(i);
  return S.broken ? -1 : 0;
}

/* a port disabled: 0, or -1. The firmware answers once the pictures it had
   under way are out, and each needs its bulk receive asked: so the answer
   is waited for with the pump running (mmal_call only queues what else
   comes: the firmware waited for us, we for it, and the decoder was
   refused from then on) */
static int disable_port(struct port_reply * port)
{
  struct { unsigned int component, port, action; struct mmal_port p; } a;
  double t;
  memset(&a, 0, sizeof a);
  a.component = S.component;
  a.port = port->handle;
  a.action = MMAL_PORT_ACTION_DISABLE;
  a.p = port->info.port;
  awaited.type = MMAL_PORT_ACTION;
  awaited.got = 0;
  if (mmal_send(MMAL_PORT_ACTION, &a, sizeof a) < 0) { awaited.type = 0; return -1; }
  for (t = now_ms(); !awaited.got && now_ms() - t < 2000; ) if (!pump()) mynos_sleep(1000);
  awaited.type = 0;
  return awaited.got && awaited.status == 0 ? 0 : -1;
}

/* the ports disabled, every buffer back (the transfers done first);
   with destroy, the component gone too: -1 if the firmware did not give
   everything back (the decoder then refused from now on) */
static int ports_off(int destroy)
{
  unsigned int st;
  double t;
  int i, busy = 0;
  S.enabled = 0;
  while (S.qn > 0) { free(S.q[S.qh].d); S.q[S.qh].d = NULL; S.qh = (S.qh + 1) % FIFO; S.qn--; }
  for (t = now_ms(); (bulk_tx_out > 0 || bulk_rx_out > 0) && now_ms() - t < 1000; ) if (!pump()) mynos_sleep(1000);
  if (S.component_on) {
    if (disable_port(&S.in) < 0) vlog("vchiqd: the decoder's input not disabled\n");
    if (disable_port(&S.out) < 0) vlog("vchiqd: the decoder's output not disabled\n");
  }
  for (t = now_ms(); now_ms() - t < 1000; ) {
    for (busy = 0, i = 0; i < N_IN; i++) busy |= ib[i].busy;
    for (i = 0; i < OUT_BUFFERS; i++) busy |= ob[i].busy;
    if (!busy && bulk_tx_out == 0 && bulk_rx_out == 0 && S.rxn == 0) break;
    if (!pump()) mynos_sleep(1000);
  }
  if (busy || bulk_tx_out || bulk_rx_out || S.rxn) {
    vlog("vchiqd: buffers not back from the decoder: refused from now on\n");
    S.broken = 1;
    return -1;
  }
  S.dn = 0;
  S.fh = S.fn = 0;
  for (i = 0; i < RING_MAX; i++) S.state[i] = 0;
  S.held = -1;
  S.eos_out = 0;
  if (destroy && S.component_on) {
    mmal_call(MMAL_COMPONENT_DISABLE, &S.component, sizeof S.component, &st, sizeof st);
    mmal_call(MMAL_COMPONENT_DESTROY, &S.component, sizeof S.component, &st, sizeof st);
    S.component_on = 0;
  }
  return 0;
}

/* a session's decoder: created, its ports set for w x h and enabled */
static const char * start(int w, int h)
{
  struct { unsigned int client; char name[128]; unsigned int pid; } create;
  struct { unsigned int status, handle, inputs, outputs, clocks; } created;
  unsigned int st;
  int i;
  if (S.broken) return "the VideoCore's decoder failed earlier";
  if (w < 16 || h < 16 || w > MAX_W || h > MAX_H) return "a size the VideoCore's decoder does not take here (up to 1920x1088)";
  if (!bufs_ready) {
    for (i = 0; i < N_IN; i++) if (buf_alloc(&ib[i], IN_SIZE) < 0) return "no memory for the decoder's buffers";
    for (i = 0; i < OUT_BUFFERS; i++) if (buf_alloc(&ob[i], OUT_SIZE) < 0) return "no memory for the decoder's buffers";
    bufs_ready = 1;
  }
  memset(&create, 0, sizeof create);
  create.client = 1;
  strcpy(create.name, "ril.video_decode");
  if (mmal_call(MMAL_COMPONENT_CREATE, &create, sizeof create, &created, sizeof created) < (int)sizeof created || created.status != 0)
    return "the firmware made no decoder";
  S.component = created.handle;
  S.component_on = 1;
  if (!get_port(S.component, MMAL_PORT_INPUT, &S.in) || !get_port(S.component, MMAL_PORT_OUTPUT, &S.out) ||
      set_port(S.component, MMAL_PORT_INPUT, &S.in, MMAL_H264, (unsigned int)w, (unsigned int)h, N_IN, IN_SIZE) != 0 ||
      !get_port(S.component, MMAL_PORT_OUTPUT, &S.out) ||
      set_port(S.component, MMAL_PORT_OUTPUT, &S.out, MMAL_I420, (unsigned int)w, (unsigned int)h, OUT_BUFFERS, 0) != 0 ||
      !get_port(S.component, MMAL_PORT_INPUT, &S.in) || !get_port(S.component, MMAL_PORT_OUTPUT, &S.out)) {
    ports_off(1);
    return "the decoder's ports not set";
  }
  S.out_size = S.out.info.port.buffer_size_recommended;
  if (S.out_size == 0 || S.out_size > OUT_SIZE) { ports_off(1); return "the decoder's pictures larger than its buffers"; }
  if (mmal_call(MMAL_COMPONENT_ENABLE, &S.component, sizeof S.component, &st, sizeof st) < 4 || st != 0) {
    ports_off(1);
    return "the decoder not enabled";
  }
  if (ports_on() < 0) { ports_off(1); return "the decoder's ports not enabled"; }
  S.w = w;
  S.h = h;
  return NULL;
}

/* ---- the requests ---- */

static void reply(int ch, wire_writer * w)
{
  if (w->error) { wire_writer_free(w); wire_writer_init(w); wire_reply_error(w, "vchiqd: out of memory"); }
  mynos_send(ch, w->buf, w->len, 0);
  wire_writer_free(w);
}

static void reply_unit(int ch) { wire_writer w; wire_writer_init(&w); wire_reply_ok(&w); reply(ch, &w); }
static void reply_error(int ch, const char * e) { wire_writer w; wire_writer_init(&w); wire_reply_error(&w, e); reply(ch, &w); }

static const wire_request_doc docs[] = {
  { 0, "open", "(width:I,height:I)", "(slot_bytes:I)",
    "A session (one at a time: else an error, busy): the VideoCore's H.264 decoder set for pictures of that size "
    "(up to 1920x1088). A slot's bytes: an I420 picture as the decoder lays it out." },
  { 0, "ring", "(slots:I)", "U",
    "The ring of 2 to 8 picture slots, slots * slot_bytes: the next message on the channel, shared (MYNOS_IPC_SHARED)." },
  { 0, "send", "(pts:I,packet:S)", "U",
    "A packet: H.264 in Annex B, a frame (a key frame's SPS and PPS before it), its time in microseconds. Queued." },
  { 1, "receive", "(wait:B)", "O(slot:I,pts:I,width:I,height:I,y:I,u:I,v:I,y_pitch:I,u_pitch:I,v_pitch:I)",
    "The next picture, in display order: its slot (the client's until its next request), its time, its size, its planes' "
    "offsets in the slot and their pitches; none yet (wait: for up to a second, at the stream's end)." },
  { 0, "flush", "U", "U", "The stream's end: the pictures held back come out (receive with wait, until none)." },
  { 0, "reset", "U", "U", "Everything queued and decoded forgotten (a seek): the next packet a key frame, its SPS and PPS before it." },
  { 0, "close", "U", "U", "The session's end." },
  { 1, "caps", "U", "(name:S,codecs:S,max_width:I,max_height:I,profiles:I,layouts:I,rate:I)",
    "What it decodes, without a session: h264 up to 1920x1088, baseline, main and high profiles (a bit each), "
    "I420, and the pixels a second it keeps up with." },
  { 1, "usage", "U", USAGE_SHAPE, USAGE_DOC },
};

static struct { int pid, whom, w, h; } user;     /* the session's client, the one it decodes for (0: itself) */

static void usage_answer(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  usage_begin(&w, "the VideoCore");
  wire_put_int(&w, 1);
  usage_engine(&w, "H.264 video", USAGE_WORKS, "", -1);     /* (its firmware does not say how busy) */
  pthread_mutex_lock(&lock);
  wire_put_int(&w, S.on != 0);
  if (S.on) {
    char what[48];
    snprintf(what, sizeof what, "H.264 %dx%d", user.w, user.h);
    usage_user(&w, user.pid, user.whom, 0, what, -1, S.pictures, 0, (long long)S.out_size * (S.ring ? S.slots : 0));
  }
  pthread_mutex_unlock(&lock);
  usage_refusals(&w);
  reply(ch, &w);
}

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, SERVICE, "The Raspberry Pi's VideoCore H.264 decoder (vchiqd): packets in, I420 pictures out.",
                         docs, (int)(sizeof docs / sizeof docs[0]));
  reply(ch, &w);
}

/* a session's end: the decoder gone, the ring let go */
static void finish(void)
{
  if (!S.on) return;
  ports_off(1);
  if (S.ring) mynos_freeMsg(&S.ring);
  vlog("vchiqd: a session's end: %lld packets, %lld pictures (%lld dropped) in %.0f ms\n",
       S.packets, S.pictures, S.dropped, now_ms() - S.t0);
  S.on = 0;
}

/* until the pump moved something, 20 ms at most (the lock let go meanwhile) */
static void wait_change(void)
{
  struct timespec until;
  clock_gettime(CLOCK_REALTIME, &until);
  until.tv_nsec += 20000000L;
  if (until.tv_nsec >= 1000000000L) { until.tv_sec++; until.tv_nsec -= 1000000000L; }
  pthread_cond_timedwait(&changed, &lock, &until);
}

/* a session's request (the lock held); 1 when the session ends */
static int request(int ch, wire_reader * r)
{
  int kind = (int)wire_get_int(r);
  if (S.held >= 0) { S.state[S.held] = 0; S.held = -1; }   /* (the client's slot: free again) */
  switch (kind) {
  case 1: {                                       /* ring */
    int n = (int)wire_get_int(r), i;
    mynos_msg_t * m = NULL;
    if (r->error || n < 2 || n > RING_MAX) { reply_error(ch, "ring: 2 to 8 slots"); return 0; }
    pthread_mutex_unlock(&lock);
    i = mynos_recv(ch, &m, 0, 2000);
    pthread_mutex_lock(&lock);
    if (i < 0 || !m || m->size < (size_t)n * S.out_size) {
      if (m) mynos_freeMsg(&m);
      reply_error(ch, "ring: no ring of that size");
      return 0;
    }
    if (S.ring) mynos_freeMsg(&S.ring);
    S.ring = m;
    S.slots = n;
    S.fh = S.fn = 0;
    for (i = 0; i < RING_MAX; i++) S.state[i] = 0;
    reply_unit(ch);
    return 0;
  }
  case 2: {                                       /* send */
    long long pts = wire_get_int(r);
    unsigned int n;
    const char * b = wire_get_string(r, &n);
    struct pkt * p;
    double t0;
    if (r->error || n == 0) { reply_error(ch, "send: a packet"); return 0; }
    /* (a client faster than the decoder: it waits here, unless pictures
       wait for it, which the decoder may need taken to go on) */
    for (t0 = now_ms(); S.qn >= FIFO_FULL && S.fn == 0 && !S.broken && now_ms() - t0 < 1000; ) wait_change();
    if (S.qn == FIFO) { reply_error(ch, "send: the decoder's queue is full"); return 0; }
    p = &S.q[(S.qh + S.qn) % FIFO];
    if (!(p->d = malloc(n))) { reply_error(ch, "vchiqd: out of memory"); return 0; }
    memcpy(p->d, b, n);
    p->len = n; p->at = 0; p->flags = 0; p->pts = pts;
    S.qn++;
    S.packets++;
    reply_unit(ch);
    return 0;
  }
  case 3: {                                       /* receive */
    int wait = wire_get_bool(r), sl;
    wire_writer w;
    double t0 = now_ms();
    /* (the end: its flag back, and no picture still on its way) */
    while (wait && S.fn == 0 && !(S.eos_out && S.rxn == 0 && S.dn == 0) && !S.broken && now_ms() - t0 < 1000)
      wait_change();
    wire_writer_init(&w);
    wire_reply_ok(&w);
    if (S.fn == 0) wire_put_bool(&w, 0);
    else {
      struct pic * p;
      sl = S.fill[S.fh];
      S.fh = (S.fh + 1) % RING_MAX;
      S.fn--;
      S.state[sl] = 2;
      S.held = sl;
      p = &S.shown[sl];
      wire_put_bool(&w, 1);
      wire_put_int(&w, sl);
      wire_put_int(&w, p->pts);
      wire_put_int(&w, S.w);
      wire_put_int(&w, S.h);
      wire_put_int(&w, p->video[1]); wire_put_int(&w, p->video[2]); wire_put_int(&w, p->video[3]);
      wire_put_int(&w, p->video[5]); wire_put_int(&w, p->video[6]); wire_put_int(&w, p->video[7]);
    }
    reply(ch, &w);
    return 0;
  }
  case 4: {                                       /* flush */
    struct pkt * p;
    if (S.qn == FIFO) { reply_error(ch, "flush: the decoder's queue is full"); return 0; }
    p = &S.q[(S.qh + S.qn) % FIFO];
    p->d = NULL; p->len = 0; p->at = 0; p->flags = MMAL_FLAG_EOS; p->pts = (long long)MMAL_TIME_UNKNOWN;
    S.qn++;
    reply_unit(ch);
    return 0;
  }
  case 5:                                         /* reset */
    if (ports_off(0) < 0 || ports_on() < 0) { reply_error(ch, "reset: the decoder failed"); return 0; }
    reply_unit(ch);
    return 0;
  case 6:                                         /* close */
    finish();                                     /* (the ring let go before the client frees it) */
    reply_unit(ch);
    return 1;
  default:
    reply_error(ch, "decode/1: an unknown request");
    return 0;
  }
}

/* a session: its requests until close, or its client gone */
static void * session(void * arg)
{
  int ch = (int)(long)arg;
  mynos_threadName("vchiqd-session");
  for (;;) {
    mynos_msg_t * m;
    wire_reader r;
    unsigned int n;
    const char * id;
    int end;
    if (mynos_recv(ch, &m, 0, 0) < 0) break;
    pthread_mutex_lock(&lock);
    wire_reader_init(&r, m->start, m->size);
    id = wire_get_string(&r, &n);
    if (r.error || n != strlen(SERVICE) || memcmp(id, SERVICE, n)) { reply_error(ch, "decode/1: not its protocol"); end = 0; }
    else end = request(ch, &r);
    pthread_mutex_unlock(&lock);
    mynos_freeMsg(&m);
    if (end) break;
  }
  pthread_mutex_lock(&lock);
  finish();                                       /* (the client gone without close) */
  pthread_mutex_unlock(&lock);
  mynos_freeChannel(ch);
  log_save();
  return NULL;
}

/* the service: each connection's first request open or caps (or describe) */
/* ---- 5: the HDMI's sound, the firmware's AUDS service, as vcaudio/1
   (mynos-b66o.8: a Zero 2 W's only output; soundd sends its mix here) ---- */

#define AUDIO_SERVICE "vcaudio/1"

/* an AUDS message (under the lock); with wait, its RESULT waited for, up
   to 2 s: 0, or -1 */
static int auds_simple(int type, unsigned int a, unsigned int b, unsigned int c, int wait)
{
  struct auds_msg m = { type, { a, b, c, 0 } };
  int t;
  auds_got = 0;
  if (send_message(MAKE_MSG(MSG_DATA, AUDS_PORT, auds_port), &m, sizeof m) < 0) return -1;
  if (!wait) return 0;
  for (t = 0; t < 200 && !auds_got; t++) {
    receive();
    if (!auds_got) { pthread_mutex_unlock(&lock); mynos_sleep(10000); pthread_mutex_lock(&lock); }
  }
  return auds_got && auds_result == 0 ? 0 : -1;
}

/* samples to the firmware (under the lock): a WRITE, then the bytes in
   messages of AUDS_PACKET (as Linux with a version 2 service) */
static int auds_write(const unsigned char * d, unsigned int n)
{
  struct auds_msg m = { AUDS_WRITE, { n, FOURCC('B', 'C', 'M', 'A'), FOURCC('D', 'A', 'T', 'A'),
                                      (unsigned int)AUDS_PACKET << 16 } };
  if (send_message(MAKE_MSG(MSG_DATA, AUDS_PORT, auds_port), &m, sizeof m) < 0) return -1;
  while (n > 0) {
    unsigned int k = n < AUDS_PACKET ? n : AUDS_PACKET;
    if (send_message(MAKE_MSG(MSG_DATA, AUDS_PORT, auds_port), d, k) < 0) return -1;
    d += k;
    n -= k;
  }
  auds_sent += m.u[0];
  return 0;
}

/* vcaudio/1, one client at a time on one channel: 0 open (rate, channels:
   16-bit samples, to the HDMI), 1 write (bytes) -> the bytes the firmware
   has not played yet, 2 start, 3 stop */
static void * audio_thread(void * arg)
{
  int port = (int)(long)arg;
  mynos_threadName("vchiqd-audio");
  for (;;) {
    int ch = mynos_listenPort(port), opened = 0;
    if (ch < 0) continue;
    for (;;) {
      mynos_msg_t * m;
      wire_reader r;
      wire_writer w;
      unsigned int n;
      const char * id, * err = NULL;
      long long kind;
      if (mynos_recv(ch, &m, 0, 0) < 0) break;            /* (the client gone) */
      wire_reader_init(&r, m->start, m->size);
      id = wire_get_string(&r, &n);
      kind = wire_get_int(&r);
      wire_writer_init(&w);
      if (r.error || n != strlen(AUDIO_SERVICE) || memcmp(id, AUDIO_SERVICE, n)) err = "vcaudio/1: not its protocol";
      else if (kind != 0 && !opened) err = "vcaudio/1: open first";
      pthread_mutex_lock(&lock);
      if (!err && kind == 0) {
        int rate = (int)wire_get_int(&r), chans = (int)wire_get_int(&r);
        if (r.error || rate < 8000 || rate > 48000 || chans < 1 || chans > 2) err = "open: a rate and 1 or 2 channels";
        else if (auds_simple(AUDS_OPEN, 0, 0, 0, 0) < 0 ||
                 auds_simple(AUDS_CONTROL, 0, AUDS_DEST_HDMI, 0, 1) < 0 ||
                 auds_simple(AUDS_CONFIG, (unsigned int)chans, (unsigned int)rate, 16, 1) < 0)
          err = "the VideoCore's audio refused the settings";
        else {
          opened = 1;
          auds_sent = auds_done = 0;
          vlog("vchiqd: the HDMI's sound: %d Hz, %d channels\n", rate, chans);
          wire_reply_ok(&w);
        }
      } else if (!err && kind == 1) {
        const char * d = wire_get_string(&r, &n);
        if (r.error || n % 4) err = "write: whole frames";
        else if (auds_write((const unsigned char *)d, n) < 0) err = "the VideoCore took no samples";
        else {
          receive();
          wire_reply_ok(&w);
          wire_put_int(&w, (long long)(auds_sent - auds_done));
        }
      } else if (!err && (kind == 2 || kind == 3)) {
        if (auds_simple(kind == 2 ? AUDS_START : AUDS_STOP, 0, 0, 0, 0) < 0) err = "the VideoCore's audio did not answer";
        else wire_reply_ok(&w);
      } else if (!err) err = "vcaudio/1: no such request";
      pthread_mutex_unlock(&lock);
      if (err) { wire_writer_free(&w); wire_writer_init(&w); wire_reply_error(&w, err); }
      reply(ch, &w);
      mynos_freeMsg(&m);
    }
    if (opened) {
      pthread_mutex_lock(&lock);
      auds_simple(AUDS_STOP, 0, 0, 0, 0);
      pthread_mutex_unlock(&lock);
    }
    mynos_freeChannel(ch);
  }
  return NULL;
}

static void serve(void)
{
  pthread_t t;
  int port;
  S.held = -1;
  if (auds_port >= 0 && auds_version < 2)
    vlog("vchiqd: the VideoCore's audio is version %d: its samples would go in bulk transfers, "
         "not written here\n", auds_version);
  else if (auds_port >= 0) {          /* the sound first: its own thread and service */
    int ap = mynos_registryRegister(AUDIO_SERVICE);
    if (ap < 0) vlog("vchiqd: %s not registered (%d)\n", AUDIO_SERVICE, ap);
    else if (pthread_create(&t, NULL, audio_thread, (void *)(long)ap) == 0) {
      pthread_detach(t);
      vlog("vchiqd: the VideoCore's audio (AUDS version %d): service %s\n", auds_version, AUDIO_SERVICE);
    }
  }
  if (pthread_create(&t, NULL, pump_thread, NULL)) { vlog("vchiqd: no pump thread\n"); return; }
  if ((port = mynos_registryRegister(SERVICE)) < 0) { vlog("vchiqd: %s not registered (%d)\n", SERVICE, port); return; }
  vlog("vchiqd: the VideoCore's H.264 decoder: service %s\n", SERVICE);
  log_save();
  for (;;) {
    mynos_msg_t * m;
    wire_reader r;
    unsigned int n;
    const char * id;
    long long kind;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    wire_reader_init(&r, m->start, m->size);
    id = wire_get_string(&r, &n);
    if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)) describe(ch);
    else if (r.error || n != strlen(SERVICE) || memcmp(id, SERVICE, n)) reply_error(ch, "decode/1: not its protocol");
    else if ((kind = wire_get_int(&r)) == 7) {          /* caps (decode1.h's D1_CAPS) */
      wire_writer wr;
      wire_writer_init(&wr);
      wire_reply_ok(&wr);
      wire_put_cstring(&wr, "the VideoCore");
      wire_put_cstring(&wr, "h264");
      wire_put_int(&wr, MAX_W);
      wire_put_int(&wr, MAX_H);
      wire_put_int(&wr, 1 | 2 | 4);                   /* baseline, main, high (D1_PROFILE_*) */
      wire_put_int(&wr, 1);                           /* I420 (1 << D1_I420) */
      wire_put_int(&wr, RATE);
      reply(ch, &wr);
    } else if (kind == 9) usage_answer(ch);             /* (D1_USAGE) */
    else if (kind != 0) reply_error(ch, "decode/1: open first");
    else {
      int w = (int)wire_get_int(&r), h = (int)wire_get_int(&r), whom = 0;
      const char * err;
      if (!r.error && !wire_at_end(&r)) {      /* (codec, profile, level, layouts: H.264 whatever they say; for whom) */
        wire_reader q = r;
        char codec[16];
        wire_get_cstring(&q, codec, sizeof codec);
        wire_get_int(&q); wire_get_int(&q); wire_get_int(&q);
        if (!q.error && !wire_at_end(&q)) whom = (int)wire_get_int(&q);
      }
      pthread_mutex_lock(&lock);
      if (r.error) err = "open: a width and a height";
      else if (S.on) err = "the VideoCore's decoder is busy (another session)";
      else err = start(w, h);
      if (!err) {
        wire_writer wr;
        S.on = 1;
        S.held = -1;
        S.packets = S.pictures = S.dropped = 0;
        S.t0 = now_ms();
        user.pid = mynos_channelPeer(ch); user.whom = whom; user.w = w; user.h = h;
        vlog("vchiqd: a session, %dx%d\n", w, h);
        wire_writer_init(&wr);
        wire_reply_ok(&wr);
        wire_put_int(&wr, S.out_size);
        reply(ch, &wr);
      }
      pthread_mutex_unlock(&lock);
      if (!err && pthread_create(&t, NULL, session, (void *)(long)ch) == 0) { pthread_detach(t); mynos_freeMsg(&m); continue; }
      if (!err) {                       /* (no thread: the session undone) */
        pthread_mutex_lock(&lock);
        ports_off(1);
        S.on = 0;
        pthread_mutex_unlock(&lock);
      } else { usage_refused(mynos_channelPeer(ch), whom, err); reply_error(ch, err); }
    }
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
}

/* the VideoCore's doorbells: a Pi 4's or 400's, else a Pi 3's (the
   kernel maps only its own Pi's) */
static int map_bells(void)
{
  char * p = mynos_mapPhysical(0xFE00B000UL, 1);
  if (p) pi4 = 1;
  else p = mynos_mapPhysical(0x3F00B000UL, 1);
  if (!p) return -1;
  bells = (volatile unsigned int *)p;
  return 0;
}

int main(void)
{
  unsigned int b[8];
  unsigned long phys;
  int npages = 1 + DATA_SLOTS + (FRAGMENTS * FRAGMENT_SIZE + 4095) / 4096, data_slots, i, t;
  /* (elsewhere than on a Pi: the firmware's mailbox answers nothing) */
  memset(b, 0, sizeof b);
  b[0] = sizeof b; b[2] = 0x00000001; b[3] = 4; b[4] = 0;   /* GET_FIRMWARE_REVISION */
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u)) return MYNOS_EXIT_NO_DEVICE;
  if (map_bells() < 0) { vlog("vchiqd: no VideoCore doorbell\n"); return 0; }
  if (!(base = mynos_dmaAlloc(npages | MYNOS_DMA_UNCACHED, &phys))) { vlog("vchiqd: no memory for the slots\n"); return 0; }
  if (phys + (unsigned long)npages * 4096 > 0x40000000UL) {
    vlog("vchiqd: the slots at 0x%lx: past the VideoCore's first GB\n", phys);
    return 0;
  }
  vlog("vchiqd: the firmware %u, the slots at 0x%lx (%d pages)\n", b[5], phys, npages);

  /* slot zero (vchiq_init_slots: the master's slots first, then ours) */
  zero = (struct slot_zero *)base;
  memset(zero, 0, sizeof *zero);
  zero->magic = VCHIQ_MAGIC;
  zero->version = VCHIQ_VERSION;
  zero->version_min = VCHIQ_VERSION_MIN;
  zero->slot_zero_size = sizeof *zero;
  zero->slot_size = SLOT_SIZE;
  zero->max_slots = MAX_SLOTS;
  zero->max_slots_per_side = SLOTS_PER_SIDE;
  data_slots = DATA_SLOTS;
  zero->master.slot_sync = 1;
  zero->master.slot_first = 2;
  zero->master.slot_last = 1 + data_slots / 2 - 1;
  zero->slave.slot_sync = 1 + data_slots / 2;
  zero->slave.slot_first = 1 + data_slots / 2 + 1;
  zero->slave.slot_last = 1 + data_slots - 1;
  zero->platform_data[0] = (int)(BUS_ALIAS + phys + (unsigned long)(1 + DATA_SLOTS) * SLOT_SIZE);
  zero->platform_data[1] = FRAGMENTS;
  /* our side (vchiq_init_state): our slots queued, our sync slot empty */
  for (i = zero->slave.slot_first, t = 0; i <= zero->slave.slot_last; i++) zero->slave.slot_queue[t++] = i;
  zero->slave.slot_queue_recycle = t;
  ((struct header *)slot(zero->slave.slot_sync))->msgid = MAKE_MSG(MSG_PADDING, 0, 0);
  zero->slave.sync_release.fired = 1;
  zero->slave.debug[0] = DEBUG_MAX;
  zero->slave.initialised = 1;
  clean(base, (size_t)npages * 4096);

  /* the firmware told: 0 back when it took them */
  memset(b, 0, sizeof b);
  b[0] = sizeof b; b[2] = FW_VCHIQ_INIT; b[3] = 4; b[4] = 0;
  b[5] = BUS_ALIAS + (unsigned int)phys;
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u)) {
    vlog("vchiqd: the firmware does not know VCHIQ_INIT\n");
    return 0;                         /* (it never had the slots) */
  }
  if (b[5] != 0) {
    vlog("vchiqd: the firmware refused the slots (0x%x)\n", b[5]);
    return 0;
  }
  vlog("vchiqd: the firmware took the slots\n");

  /* its side, then the handshake: at most 2 s each, in 10 ms steps */
  for (t = 0; t < 200; t++) {
    fresh(&zero->master, sizeof zero->master);
    if (zero->master.initialised) break;
    mynos_sleep(10000);
  }
  if (!zero->master.initialised) vlog("vchiqd: the VideoCore's side never came\n");
  else {
    vlog("vchiqd: the VideoCore's side: slots %d to %d, sync %d\n",
              zero->master.slot_first, zero->master.slot_last, zero->master.slot_sync);
    send_message(MAKE_MSG(MSG_CONNECT, 0, 0), NULL, 0);
    if (!wait_for(&connected)) vlog("vchiqd: no CONNECT from the VideoCore in 2 s\n");
    else {
      int got_ack = 0;
      struct { int fourcc, client_id; short version, version_min; } open =
        { FOURCC('m', 'm', 'a', 'l'), 0, MMAL_VERSION, MMAL_VERSION_MIN };
      vlog("vchiqd: connected to the VideoCore\n");
      /* the mmal service */
      send_message(MAKE_MSG(MSG_OPEN, MY_PORT, 0), &open, sizeof open);
      for (t = 0; t < 200 && mmal_port < 0; t++) { receive(); if (mmal_port < 0) mynos_sleep(10000); }
      got_ack = mmal_port >= 0;
      if (!got_ack) vlog("vchiqd: the mmal service did not open in 2 s\n");
      else {
        unsigned int v[4] = { 0, 0, 0, 0 };
        vlog("vchiqd: the mmal service opened (its port %d, VCHIQ version %d)\n", mmal_port, mmal_version);
        if (mmal_call(MMAL_GET_VERSION, v, sizeof v, v, sizeof v) == (int)sizeof v) {
          struct { int fourcc, client_id; short version, version_min; } auds =
            { FOURCC('A', 'U', 'D', 'S'), 0, 2, 1 };
          vlog("vchiqd: MMAL %u.%u (at least %u)\n", v[1], v[2], v[3]);
          /* the audio service too (its data in messages: version 2) */
          send_message(MAKE_MSG(MSG_OPEN, AUDS_PORT, 0), &auds, sizeof auds);
          for (t = 0; t < 100 && auds_port < 0; t++) { receive(); if (auds_port < 0) mynos_sleep(10000); }
          if (auds_port < 0) vlog("vchiqd: the audio service did not open in 1 s\n");
          serve();                    /* (returns only if the service could not start) */
        }
      }
    }
  }
  /* the lines logged, on /var/www (once /home/user is there: up to 30 s) */
  for (t = 0; t < 30; t++) {
    FILE * f = fopen("/var/www/vchiqd.txt", "w");
    if (f) { fwrite(log_kept, 1, log_used, f); fclose(f); break; }
    mynos_sleep(1000000);
  }
  /* the firmware has the slots: never freed */
  for (;;) mynos_sleep(3600UL * 1000000UL);
}

#else

int main(void) { return MYNOS_EXIT_NO_DEVICE; }   /* (a Raspberry Pi's only) */

#endif
