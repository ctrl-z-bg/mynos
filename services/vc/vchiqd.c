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
 * Stage 3 (this one, its first steps, 3a and 3b): the firmware's H.264
 * decoder, MMAL's ril.video_decode, created; its ports read; its input
 * set to H.264, its output to I420; the component and its ports enabled.
 * Each step's status logged. (3c: buffers through VCHIQ's bulk
 * transfers, a test file decoded.)
 *
 * Written from the protocol, as Linux's vchiq_core.c and vchiq_arm.c
 * (dual BSD-3-Clause / GPL-2.0) implement it: the shared structures'
 * layout must be theirs, byte for byte (the firmware's).
 *
 * The slots are MyNOS's DMA memory, which the processor caches; the
 * VideoCore reads and writes RAM itself, past the caches: each line
 * written is cleaned (dc cvac) before the VideoCore is told, each line of
 * its read invalidated first (dc civac). The one line both sides write
 * holds only the firmware's debug counters (master.debug[6..]) beside our
 * tx_pos. The decoder's stage will want uncached DMA memory instead.
 */
#include <stdio.h>
#include <string.h>
#include <stddef.h>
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
      if (t == 200) { mynos_log("vchiqd: no slot back from the VideoCore\n"); return -1; }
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
   its version), a DATA message for it (its first bytes kept) */
static int connected, mmal_port = -1, mmal_version, got_data;
static unsigned char data_in[512];
static unsigned int data_len;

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
  if (type == MSG_DATA && dst == MY_PORT) {
    data_len = h->size < sizeof data_in ? h->size : sizeof data_in;
    fresh(h + 1, data_len);
    memcpy(data_in, h + 1, data_len);
    got_data = 1;
    return;
  }
  mynos_log("vchiqd: the VideoCore's message %d (%d bytes, ports %d to %d)\n", type, h->size, src, dst);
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
    if (s <= 0 || s >= MAX_SLOTS) { mynos_log("vchiqd: the VideoCore's slot %d at %d: not a slot\n", s, rx_pos); return -1; }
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

/* an MMAL request (its header, then its body of len bytes) to the mmal
   service, its answer of the same type waited for (2 s): the answer's
   body in *out (at most outlen bytes), its length; -1 if none came */
static int mmal_call(unsigned int type, const void * body, unsigned int len, void * out, unsigned int outlen)
{
  unsigned char m[512];
  struct mmal_header * h = (struct mmal_header *)m;
  int t;
  if (sizeof *h + len > sizeof m) return -1;
  memset(h, 0, sizeof *h);
  h->magic = MMAL_MAGIC;
  h->type = type;
  h->context = ++mmal_context;
  memcpy(m + sizeof *h, body, len);
  got_data = 0;
  if (send_message(MAKE_MSG(MSG_DATA, MY_PORT, mmal_port), m, sizeof *h + len) < 0) return -1;
  for (t = 0; t < 200; t++) {
    if (receive() < 0) return -1;
    if (got_data) {
      struct mmal_header * r = (struct mmal_header *)data_in;
      got_data = 0;
      if (data_len >= sizeof *r && r->magic == MMAL_MAGIC && r->type == type) {
        unsigned int n = data_len - sizeof *r;
        if (n > outlen) n = outlen;
        memcpy(out, data_in + sizeof *r, n);
        return (int)n;
      }
      mynos_log("vchiqd: MMAL message %u (%u bytes) while waiting for %u\n",
                data_len >= 8 ? r->type : 0, data_len, type);
      continue;
    }
    mynos_sleep(10000);
  }
  mynos_log("vchiqd: MMAL did not answer request %u in 2 s\n", type);
  return -1;
}

static void fourcc_text(unsigned int f, char * s)
{
  int i;
  for (i = 0; i < 4; i++) { unsigned c = (f >> (8 * i)) & 255; s[i] = c >= 32 && c < 127 ? (char)c : '?'; }
  s[4] = 0;
}

/* a port's state (PORT_INFO_GET): its handle, or 0 */
struct port_reply { unsigned int status, component, port_type, port_index; int found; unsigned int handle; struct mmal_port_info info; };
static unsigned int get_port(unsigned int component, unsigned int type, struct port_reply * r)
{
  unsigned int q[3] = { component, type, 0 };
  char enc[5];
  memset(r, 0, sizeof *r);
  if (mmal_call(MMAL_PORT_INFO_GET, q, sizeof q, r, sizeof *r) < (int)offsetof(struct port_reply, info.extradata)) return 0;
  fourcc_text(r->info.format.encoding, enc);
  mynos_log("vchiqd: the decoder's %s: status %u, handle %u, %s %ux%u, buffers %u x %u bytes (at least %u x %u)\n",
            type == MMAL_PORT_INPUT ? "input" : "output", r->status, r->handle, enc,
            r->info.video.width, r->info.video.height, r->info.port.buffer_num_recommended,
            r->info.port.buffer_size_recommended, r->info.port.buffer_num_min, r->info.port.buffer_size_min);
  return r->status == 0 ? r->handle : 0;
}

/* a port's format set (PORT_INFO_SET): its status */
static int set_port(unsigned int component, unsigned int type, struct port_reply * cur, unsigned int encoding,
                    unsigned int w, unsigned int h)
{
  struct { unsigned int component, type, index; struct mmal_port_info info; } q;
  struct port_reply r;
  memset(&q, 0, sizeof q);
  q.component = component;
  q.type = type;
  q.info = cur->info;
  q.info.port.buffer_num = cur->info.port.buffer_num_recommended;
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
  mynos_log("vchiqd: the decoder's %s set: status %u\n", type == MMAL_PORT_INPUT ? "input" : "output", r.status);
  return (int)r.status;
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
  mynos_log("vchiqd: ril.video_decode: status %u, handle %u, %u inputs, %u outputs, %u clocks\n",
            created.status, created.handle, created.inputs, created.outputs, created.clocks);
  if (created.status != 0) return;
  component = created.handle;
  if (!get_port(component, MMAL_PORT_INPUT, &in) || !get_port(component, MMAL_PORT_OUTPUT, &out)) return;
  if (set_port(component, MMAL_PORT_INPUT, &in, MMAL_H264, 1280, 720) != 0) return;
  if (!get_port(component, MMAL_PORT_OUTPUT, &out)) return;
  if (out.info.format.encoding != MMAL_I420 && set_port(component, MMAL_PORT_OUTPUT, &out, MMAL_I420, 1280, 720) != 0) return;
  if (!get_port(component, MMAL_PORT_INPUT, &in) || !get_port(component, MMAL_PORT_OUTPUT, &out)) return;
  if (mmal_call(MMAL_COMPONENT_ENABLE, &component, sizeof component, &st, sizeof st) < 4) return;
  mynos_log("vchiqd: the decoder enabled: status %u\n", st);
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
      a.p.buffer_num = ports[i]->info.port.buffer_num_recommended;
      a.p.buffer_size = ports[i]->info.port.buffer_size_recommended;
      if (mmal_call(MMAL_PORT_ACTION, &a, sizeof a, &st, sizeof st) < 4) return;
      mynos_log("vchiqd: the decoder's %s enabled: status %u\n", i == 0 ? "input" : "output", st);
    }
  }
}

/* the VideoCore's doorbells: a Pi 4's or 400's, else a Pi 3's (the
   kernel maps only its own Pi's) */
static int map_bells(void)
{
  char * p = mynos_mapPhysical(0xFE00B000UL, 1);
  if (!p) p = mynos_mapPhysical(0x3F00B000UL, 1);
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
  if (map_bells() < 0) { mynos_log("vchiqd: no VideoCore doorbell\n"); return 0; }
  if (!(base = mynos_dmaAlloc(npages, &phys))) { mynos_log("vchiqd: no memory for the slots\n"); return 0; }
  if (phys + (unsigned long)npages * 4096 > 0x40000000UL) {
    mynos_log("vchiqd: the slots at 0x%lx: past the VideoCore's first GB\n", phys);
    return 0;
  }
  mynos_log("vchiqd: the firmware %u, the slots at 0x%lx (%d pages)\n", b[5], phys, npages);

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
    mynos_log("vchiqd: the firmware does not know VCHIQ_INIT\n");
    return 0;                         /* (it never had the slots) */
  }
  if (b[5] != 0) {
    mynos_log("vchiqd: the firmware refused the slots (0x%x)\n", b[5]);
    return 0;
  }
  mynos_log("vchiqd: the firmware took the slots\n");

  /* its side, then the handshake: at most 2 s each, in 10 ms steps */
  for (t = 0; t < 200; t++) {
    fresh(&zero->master, sizeof zero->master);
    if (zero->master.initialised) break;
    mynos_sleep(10000);
  }
  if (!zero->master.initialised) mynos_log("vchiqd: the VideoCore's side never came\n");
  else {
    mynos_log("vchiqd: the VideoCore's side: slots %d to %d, sync %d\n",
              zero->master.slot_first, zero->master.slot_last, zero->master.slot_sync);
    send_message(MAKE_MSG(MSG_CONNECT, 0, 0), NULL, 0);
    if (!wait_for(&connected)) mynos_log("vchiqd: no CONNECT from the VideoCore in 2 s\n");
    else {
      int got_ack = 0;
      struct { int fourcc, client_id; short version, version_min; } open =
        { FOURCC('m', 'm', 'a', 'l'), 0, MMAL_VERSION, MMAL_VERSION_MIN };
      mynos_log("vchiqd: connected to the VideoCore\n");
      /* the mmal service */
      send_message(MAKE_MSG(MSG_OPEN, MY_PORT, 0), &open, sizeof open);
      for (t = 0; t < 200 && mmal_port < 0; t++) { receive(); if (mmal_port < 0) mynos_sleep(10000); }
      got_ack = mmal_port >= 0;
      if (!got_ack) mynos_log("vchiqd: the mmal service did not open in 2 s\n");
      else {
        struct { unsigned int magic, type, control_service, context, status, padding; unsigned int u[4]; } m;
        mynos_log("vchiqd: the mmal service opened (its port %d, VCHIQ version %d)\n", mmal_port, mmal_version);
        memset(&m, 0, sizeof m);
        m.magic = MMAL_MAGIC;
        m.type = MMAL_GET_VERSION;
        m.context = 1;
        send_message(MAKE_MSG(MSG_DATA, MY_PORT, mmal_port), &m, sizeof m);
        if (!wait_for(&got_data)) mynos_log("vchiqd: MMAL did not answer in 2 s\n");
        else {
          unsigned int * r = (unsigned int *)data_in;
          if (data_len >= 40 && r[0] == MMAL_MAGIC && r[1] == MMAL_GET_VERSION) {
            mynos_log("vchiqd: MMAL %u.%u (at least %u)\n", r[7], r[8], r[9]);
            got_data = 0;
            decoder_setup();
          }
          else mynos_log("vchiqd: MMAL answered %u bytes, type %u, status %u\n", data_len,
                         data_len >= 8 ? r[1] : 0, data_len >= 20 ? r[4] : 0);
        }
      }
    }
  }
  /* the firmware has the slots: never freed */
  for (;;) mynos_sleep(3600UL * 1000000UL);
}

#else

int main(void) { return 0; }         /* (a Raspberry Pi's only) */

#endif
