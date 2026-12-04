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
 * Each step's status logged. Then (3c) /disk/test.h264 decoded: its bytes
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
#include <mynos.h>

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
#define MMAL_COMPONENT_ENABLE 6
#define MMAL_PORT_INFO_GET 8
#define MMAL_PORT_INFO_SET 9
#define MMAL_PORT_ACTION 10
#define MMAL_BUFFER_FROM_HOST 11
#define MMAL_BUFFER_TO_HOST 12
#define MMAL_EVENT_TO_HOST 16
#define MMAL_FLAG_EOS   1u
#define MMAL_TIME_UNKNOWN (1ULL << 63)
#define MMAL_PORT_ACTION_ENABLE 1
#define MMAL_PORT_INPUT 2
#define MMAL_PORT_OUTPUT 3
#define MMAL_ES_VIDEO   3
#define MMAL_FOURCC(a, b, c, d) ((unsigned)(a) | (unsigned)(b) << 8 | (unsigned)(c) << 16 | (unsigned)(d) << 24)
#define MMAL_H264       MMAL_FOURCC('H', '2', '6', '4')
#define MMAL_I420       MMAL_FOURCC('I', '4', '2', '0')
#define MY_PORT         1             /* our mmal service's port */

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

/* every line logged, kept: written to /disk/web/vchiqd.txt once /disk is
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
  if (log_used + strlen(line) < sizeof log_kept) { memcpy(log_kept + log_used, line, strlen(line)); log_used += strlen(line); }
}
static void log_save(void)
{
  FILE * f = fopen("/disk/web/vchiqd.txt", "w");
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
#define QUEUE 64
static struct { int type; unsigned int len; unsigned char data[512]; } queue[QUEUE];
static int q_head, q_count;

static void handle(struct header * h)
{
  int type = (unsigned int)h->msgid >> TYPE_SHIFT, src = (h->msgid >> 12) & 0xFFF, dst = h->msgid & 0xFFF;
  if (type == MSG_PADDING) return;
  if (type == MSG_CONNECT) { connected = 1; return; }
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
  vlog("vchiqd: the decoder's %s: status %u, handle %u, %s %ux%u, buffers %u x %u bytes (at least %u x %u)\n",
            type == MMAL_PORT_INPUT ? "input" : "output", r->status, r->handle, enc,
            r->info.video.width, r->info.video.height, r->info.port.buffer_num_recommended,
            r->info.port.buffer_size_recommended, r->info.port.buffer_num_min, r->info.port.buffer_size_min);
  return r->status == 0 ? r->handle : 0;
}

/* a port's format set (PORT_INFO_SET): its status */
static int set_port(unsigned int component, unsigned int type, struct port_reply * cur, unsigned int encoding,
                    unsigned int w, unsigned int h, unsigned int nbuf)
{
  struct { unsigned int component, type, index; struct mmal_port_info info; } q;
  struct port_reply r;
  memset(&q, 0, sizeof q);
  q.component = component;
  q.type = type;
  q.info = cur->info;
  q.info.port.buffer_num = nbuf ? nbuf : cur->info.port.buffer_num_recommended;
  q.info.port.buffer_size = cur->info.port.buffer_size_recommended;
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
  vlog("vchiqd: the decoder's %s set: status %u\n", type == MMAL_PORT_INPUT ? "input" : "output", r.status);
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
                unsigned int len, unsigned int flags, int input)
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
  m.pts = m.dts = (long long)MMAL_TIME_UNKNOWN;
  b->busy = 1;
  if (mmal_send(MMAL_BUFFER_FROM_HOST, &m, sizeof m) < 0) return -1;
  if (input && len > 0) {
    clean(b->v, len);
    return bulk(MSG_BULK_TX, b, len);
  }
  return 0;
}

static unsigned int fnv(unsigned int h, const unsigned char * p, unsigned int n)
{
  while (n--) h = (h ^ *p++) * 0x01000193u;
  return h;
}

static double now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

#define N_IN  4
#define N_OUT 6

/* 3c: /disk/test.h264 through the decoder (the ports enabled), its
   pictures counted and checked */
static void decode_test(unsigned int component, struct port_reply * in, struct port_reply * out)
{
  static struct buf ib[N_IN], ob[N_OUT];
  int n_in = N_IN, n_out = OUT_BUFFERS, i, t, done = 0, eos_sent = 0, frames = 0;
  unsigned int in_size = in->info.port.buffer_size_recommended, out_size = out->info.port.buffer_size_recommended;
  unsigned int wa = out->info.video.width, ha = out->info.video.height;
  unsigned int cw = (unsigned int)out->info.video.crop_w, ch = (unsigned int)out->info.video.crop_h;
  unsigned int chain = 0x811c9dc5u, rx_fifo[N_OUT], rx_len[N_OUT], rx_flags[N_OUT], last = 0;
  int rx_n = 0, tx_done = 0;
  double t0 = 0, t1;
  FILE * f = NULL;
  if (n_out > N_OUT) n_out = N_OUT;
  if (n_out < (int)out->info.port.buffer_num_min) n_out = (int)out->info.port.buffer_num_min;
  if (n_out > N_OUT) n_out = N_OUT;
  if (cw == 0 || ch == 0) { cw = wa; ch = ha; }
  for (t = 0; t < 300 && !(f = fopen("/disk/test.h264", "rb")); t++) mynos_sleep(100000);
  if (!f) { vlog("vchiqd: no /disk/test.h264: nothing decoded\n"); return; }
  for (i = 0; i < n_in; i++) if (buf_alloc(&ib[i], in_size) < 0) { vlog("vchiqd: no memory for an input buffer\n"); return; }
  for (i = 0; i < n_out; i++) if (buf_alloc(&ob[i], out_size) < 0) { vlog("vchiqd: no memory for an output buffer\n"); return; }
  vlog("vchiqd: decoding /disk/test.h264: %d input buffers of %u bytes, %d output of %u (%ux%u, %ux%u shown)\n",
            n_in, in_size, n_out, out_size, wa, ha, cw, ch);
  for (i = 0; i < n_out; i++) if (give(component, out->handle, 100 + i, &ob[i], 0, 0, 0) < 0) return;
  t0 = now_ms();
  while (!done && now_ms() - t0 < 20000) {
    int progress = 0;
    /* the input: the file in buffers, its end flagged */
    for (i = 0; i < n_in && !eos_sent; i++) {
      size_t n;
      if (ib[i].busy || bulk_tx_out >= BULKS) continue;
      n = fread(ib[i].v, 1, in_size, f);
      vlog("vchiqd: > input buffer %d: %u bytes%s (tx %d out)\n", i, (unsigned int)n, n < in_size ? ", end of stream" : "", bulk_tx_out);
      if (give(component, in->handle, i, &ib[i], (unsigned int)n, n < in_size ? MMAL_FLAG_EOS : 0, 1) < 0) return;
      if (n < in_size) eos_sent = 1;
      progress = 1;
    }
    if (receive() < 0) return;
    while (q_count > 0) {
      unsigned char d[512];
      unsigned int len;
      int type;
      unqueue(0, &type, d, &len);
      progress = 1;
      if (type == MSG_DATA && len >= sizeof(struct mmal_header) + 32) {
        struct mmal_header * mh = (struct mmal_header *)d;
        unsigned int * w = (unsigned int *)(d + sizeof *mh);
        if (mh->type == MMAL_BUFFER_TO_HOST)
          vlog("vchiqd: < buffer %u back: length %u, flags %x, cmd %x, status %u [frames %d, rx %d out, tx %d out, tx_pos %d, rx_pos %d]\n",
               w[3], w[13], w[15], w[10], mh->status, frames, bulk_rx_out, bulk_tx_out, tx_pos, rx_pos);
        else vlog("vchiqd: < MMAL %u, status %u, words %x %x %x %x %x\n", mh->type, mh->status, w[0], w[1], w[2], w[3], w[4]);
      }
      else vlog("vchiqd: < VCHIQ %d, %u bytes, %d [frames %d, rx %d out, tx %d out]\n", type, len,
                len >= 4 ? *(int *)d : 0, frames, bulk_rx_out, bulk_tx_out);
      if (type == MSG_BULK_TX_DONE) { tx_done++; bulk_tx_out--; continue; }
      if (type == MSG_BULK_RX_DONE) {
        int actual = len >= 4 ? *(int *)d : -1;
        unsigned int k, y;
        struct buf * b;
        if (rx_n == 0) { vlog("vchiqd: a bulk receive done, none asked\n"); continue; }
        bulk_rx_out--;
        k = rx_fifo[0];
        b = &ob[k];
        if (actual < 0) vlog("vchiqd: a bulk receive failed (%d): output buffer %u, %u bytes asked\n", actual, k, rx_len[0]);
        else {
          unsigned int h = 0x811c9dc5u;
          const unsigned char * yp = (unsigned char *)b->v, * up = yp + wa * ha, * vp = up + (wa / 2) * (ha / 2);
          fresh(b->v, rx_len[0]);
          for (y = 0; y < ch; y++) { h = fnv(h, yp + y * wa, cw); chain = fnv(chain, yp + y * wa, cw); }
          for (y = 0; y < ch / 2; y++) { h = fnv(h, up + y * (wa / 2), cw / 2); chain = fnv(chain, up + y * (wa / 2), cw / 2); }
          for (y = 0; y < ch / 2; y++) { h = fnv(h, vp + y * (wa / 2), cw / 2); chain = fnv(chain, vp + y * (wa / 2), cw / 2); }
          if (frames < 2) vlog("vchiqd: picture %d: %d bytes, fnv %08x\n", frames, actual, h);
          last = h;
          frames++;
        }
        if (rx_flags[0] & MMAL_FLAG_EOS) done = 1;
        for (y = 1; y < (unsigned int)rx_n; y++) { rx_fifo[y - 1] = rx_fifo[y]; rx_len[y - 1] = rx_len[y]; rx_flags[y - 1] = rx_flags[y]; }
        rx_n--;
        if (!done && give(component, out->handle, 100 + k, b, 0, 0, 0) < 0) return;
        continue;
      }
      if (type == MSG_DATA && len >= sizeof(struct mmal_header)) {
        struct mmal_header * mh = (struct mmal_header *)d;
        if (mh->type == MMAL_BUFFER_TO_HOST && len >= sizeof *mh + offsetof(struct mmal_buffer, short_data)) {
          /* (the firmware's is shorter than the host's: no short data unless
             there is some) */
          struct mmal_buffer * m = (struct mmal_buffer *)(d + sizeof *mh);
          memset(d + len, 0, sizeof d - len < sizeof(struct mmal_buffer) ? sizeof d - len : sizeof(struct mmal_buffer));
          unsigned int c = m->drv_context;
          if (mh->status != 0) vlog("vchiqd: a buffer back with status %u\n", mh->status);
          if (c < (unsigned int)n_in) { ib[c].busy = 0; continue; }
          if (c >= 100 && c < 100 + (unsigned int)n_out) {
            struct buf * b = &ob[c - 100];
            if (m->length == 0) {
              if (m->flags & MMAL_FLAG_EOS) done = 1;
              else if (give(component, out->handle, c, b, 0, 0, 0) < 0) return;
              continue;
            }
            if (frames + rx_n < 3)
              vlog("vchiqd: output buffer back: cmd %08x, length %u, offset %u, flags %x, planes %u, offsets %u %u %u, pitches %u %u %u\n",
                   m->cmd, m->length, m->offset, m->flags, m->video[0], m->video[1], m->video[2], m->video[3],
                   m->video[5], m->video[6], m->video[7]);
            if (m->payload_in_message) { vlog("vchiqd: a picture in the message (%u bytes): not expected\n", m->payload_in_message); continue; }
            if ((m->length & 63) != 0) vlog("vchiqd: a picture of %u bytes: not whole cache lines\n", m->length);
            fresh(b->v, m->length);
            rx_fifo[rx_n] = c - 100; rx_len[rx_n] = m->length; rx_flags[rx_n] = m->flags; rx_n++;
            vlog("vchiqd: > bulk receive: output buffer %u, %u bytes (%d out)\n", c - 100, m->length, bulk_rx_out + 1);
            if (bulk(MSG_BULK_RX, b, m->length) < 0) return;
            continue;
          }
          vlog("vchiqd: a buffer back with context %u\n", c);
          continue;
        }
        if (mh->type == MMAL_EVENT_TO_HOST) {
          /* (client_component, port_type, port_num, cmd, length, then the event's data) */
          unsigned int * e = (unsigned int *)(d + sizeof *mh);
          char cmd[5];
          fourcc_text(len >= sizeof *mh + 16 ? e[3] : 0, cmd);
          vlog("vchiqd: an MMAL event %s on port type %u, %u bytes of data; status %u; words %x %x %x %x %x %x\n", cmd,
                    len >= sizeof *mh + 8 ? e[1] : 0, len >= sizeof *mh + 20 ? e[4] : 0, mh->status,
                    e[0], e[1], e[2], e[3], e[4], len >= sizeof *mh + 24 ? e[5] : 0);
          continue;
        }
        vlog("vchiqd: MMAL message %u, status %u, during the decoding\n", mh->type, mh->status);
      }
    }
    if (!progress) mynos_sleep(1000);
  }
  t1 = now_ms();
  fclose(f);
  vlog("vchiqd: %d pictures in %.0f ms (%.1f a second), %d bulk transmits; the last fnv %08x, all %08x%s\n",
            frames, t1 - t0, frames * 1000.0 / (t1 - t0 > 0 ? t1 - t0 : 1), tx_done, last, chain,
            done ? "" : " (not to its end: 20 s)");
  log_save();
}

/* 3a and 3b: the decoder created, its ports read and set, all enabled */
static void decoder_setup(void)
{
  struct { unsigned int client; char name[128]; unsigned int pid; } create;
  struct { unsigned int status, handle, inputs, outputs, clocks; } created;
  struct port_reply in, out;
  unsigned int component, st;
  memset(&create, 0, sizeof create);
  create.client = 1;
  strcpy(create.name, "ril.video_decode");
  if (mmal_call(MMAL_COMPONENT_CREATE, &create, sizeof create, &created, sizeof created) < (int)sizeof created) return;
  vlog("vchiqd: ril.video_decode: status %u, handle %u, %u inputs, %u outputs, %u clocks\n",
            created.status, created.handle, created.inputs, created.outputs, created.clocks);
  if (created.status != 0) return;
  component = created.handle;
  if (!get_port(component, MMAL_PORT_INPUT, &in) || !get_port(component, MMAL_PORT_OUTPUT, &out)) return;
  if (set_port(component, MMAL_PORT_INPUT, &in, MMAL_H264, 1280, 720, 0) != 0) return;
  if (!get_port(component, MMAL_PORT_OUTPUT, &out)) return;
  /* (three output buffers: the decoder recommends one, which stalled it at
     the third picture of a stream with B-frames) */
  if (set_port(component, MMAL_PORT_OUTPUT, &out, MMAL_I420, 1280, 720, OUT_BUFFERS) != 0) return;
  if (!get_port(component, MMAL_PORT_INPUT, &in) || !get_port(component, MMAL_PORT_OUTPUT, &out)) return;
  if (mmal_call(MMAL_COMPONENT_ENABLE, &component, sizeof component, &st, sizeof st) < 4) return;
  vlog("vchiqd: the decoder enabled: status %u\n", st);
  {
    struct { unsigned int component, port, action; struct mmal_port p; } a;
    struct port_reply * ports[2] = { &in, &out };
    int i;
    for (i = 0; i < 2; i++) {
      memset(&a, 0, sizeof a);
      a.component = component;
      a.port = ports[i]->handle;
      a.action = MMAL_PORT_ACTION_ENABLE;
      a.p = ports[i]->info.port;
      a.p.buffer_num = i == 0 ? ports[i]->info.port.buffer_num_recommended : OUT_BUFFERS;
      a.p.buffer_size = ports[i]->info.port.buffer_size_recommended;
      if (mmal_call(MMAL_PORT_ACTION, &a, sizeof a, &st, sizeof st) < 4) return;
      vlog("vchiqd: the decoder's %s enabled: status %u\n", i == 0 ? "input" : "output", st);
      if (st != 0) return;
    }
  }
  decode_test(component, &in, &out);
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
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u)) return 0;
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
          vlog("vchiqd: MMAL %u.%u (at least %u)\n", v[1], v[2], v[3]);
          decoder_setup();
        }
      }
    }
  }
  /* the lines logged, on /disk/web (once /disk is there: up to 30 s) */
  for (t = 0; t < 30; t++) {
    FILE * f = fopen("/disk/web/vchiqd.txt", "w");
    if (f) { fwrite(log_kept, 1, log_used, f); fclose(f); break; }
    mynos_sleep(1000000);
  }
  /* the firmware has the slots: never freed */
  for (;;) mynos_sleep(3600UL * 1000000UL);
}

#else

int main(void) { return 0; }         /* (a Raspberry Pi's only) */

#endif
