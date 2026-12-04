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
 * Stage 1 (this one): the handshake. The slots allocated (below the
 * VideoCore's 1 GB window, its bus address 0xC0000000 + physical), slot
 * zero filled in, the firmware given its address, its side waited for, a
 * CONNECT sent and its CONNECT waited for: each step logged. Then it
 * stays: the firmware writes into the slots from then on, so their memory
 * must never be freed (the process's end would free it).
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
#define TYPE_SHIFT      24
#define MAKE_MSG(t, s, d) ((t) << TYPE_SHIFT | (s) << 12 | (d))

#define FW_VCHIQ_INIT   0x00048010    /* the mailbox's tag: the slots' bus address */
#define BUS_ALIAS       0xC0000000u   /* the VideoCore's view of the first GB */
#define BELL2           0x848         /* (in the page of 0x...B000) the VideoCore's doorbell */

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

/* a message of ours (no data: CONNECT), at our tx_pos, in our slots */
static int tx_pos;
static void send_message(int msgid)
{
  int qi = (tx_pos / SLOT_SIZE) & (SLOTS_PER_SIDE - 1);
  struct header * h = (struct header *)(slot(zero->slave.slot_queue[qi]) + (tx_pos & (SLOT_SIZE - 1)));
  h->msgid = msgid;
  h->size = 0;
  clean(h, sizeof *h);
  tx_pos += sizeof *h;                /* (a stride: the header, 8 bytes) */
  zero->slave.tx_pos = tx_pos;
  clean(&zero->slave.tx_pos, sizeof zero->slave.tx_pos);
  signal_master(&zero->master.trigger);
}

/* the master's messages, from rx_pos on: the type of each logged; 1 when a
   CONNECT came */
static int rx_pos;
static int receive(void)
{
  int connected = 0, end;
  fresh(&zero->master, sizeof zero->master);
  end = zero->master.tx_pos;
  while (rx_pos < end) {
    int qi = (rx_pos / SLOT_SIZE) & (SLOTS_PER_SIDE - 1), s = zero->master.slot_queue[qi], type;
    struct header * h;
    if (s <= 0 || s >= MAX_SLOTS) { mynos_log("vchiqd: the VideoCore's slot %d at %d: not a slot\n", s, rx_pos); return -1; }
    h = (struct header *)(slot(s) + (rx_pos & (SLOT_SIZE - 1)));
    fresh(h, sizeof *h);
    type = (unsigned int)h->msgid >> TYPE_SHIFT;
    if (type != MSG_PADDING)
      mynos_log("vchiqd: the VideoCore's message %d (%d bytes, ports %d to %d)\n", type, h->size,
                (h->msgid >> 12) & 0xFFF, h->msgid & 0xFFF);
    if (type == MSG_CONNECT) connected = 1;
    rx_pos += (int)((sizeof *h + h->size + sizeof *h - 1) & ~(sizeof *h - 1));
  }
  return connected;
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
    int r = 0;
    send_message(MAKE_MSG(MSG_CONNECT, 0, 0));
    for (t = 0; t < 200 && r == 0; t++) {
      if ((r = receive()) == 0) mynos_sleep(10000);
    }
    if (r > 0) mynos_log("vchiqd: connected to the VideoCore\n");
    else if (r == 0) mynos_log("vchiqd: no CONNECT from the VideoCore in 2 s\n");
  }
  /* the firmware has the slots: never freed */
  for (;;) mynos_sleep(3600UL * 1000000UL);
}

#else

int main(void) { return 0; }         /* (a Raspberry Pi's only) */

#endif
