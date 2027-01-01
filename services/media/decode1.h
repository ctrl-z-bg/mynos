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
 * decode/1: a hardware video decoder's protocol (doc/decisions/media.md,
 * choice 11): a driver serves it, mediad (vcodec.c) is its client and
 * decodes in software when there is none, when it cannot take the
 * stream, or once it fails. Hardware-neutral: a stream's parameters,
 * compressed access units in, pictures out in memory the client shares.
 * The Raspberry Pi's vchiqd serves its first form (open with a size,
 * I420 pictures); the fields added since are at the ends of the
 * messages, so that either side may lack them.
 *
 * Each message starts with the protocol's name and the request's kind.
 * A connection's first request is open (a session), caps or quit; the
 * service answers each request (wire_reply_ok, or an error and its text).
 *
 *   0 open (width:I, height:I [, codec:C, profile:I, level:I, layouts:I [, for:I]])
 *          -> (slot_bytes:I [, layout:I, slots:I, name:C])
 *        a session for a stream of that size (the container's: 0 if not
 *        known), codec "h264" or "hevc", its profile_idc and
 *        level_idc (avcC's; hvcC's), the picture layouts the client takes (a bit
 *        each: 1 << D1_I420, 1 << D1_NV12), the process the client decodes
 *        for (its own client; 0: itself; only shown, usage). The reply: a slot's bytes,
 *        the layout of its pictures, the slots it wants (2 to 8), its name
 *        for the logs. An error: the service cannot take it (busy, too
 *        large, a profile it has not), the client decodes in software.
 *   1 ring (slots:I) -> U, then the ring itself, slots * slot_bytes, the
 *        next message on the channel, shared (MYNOS_IPC_SHARED).
 *   2 send (pts:I, packet:S) -> U: an access unit (in Annex B, the
 *        parameter sets before a key frame's), its time in microseconds.
 *   3 receive (wait:B) -> O(slot:I, pts:I, width:I, height:I, y:I, u:I,
 *        v:I, y_pitch:I, u_pitch:I, v_pitch:I): the next picture in
 *        display order, the size it is shown at, its planes' offsets in the
 *        slot and their pitches (NV12: u the interleaved Cb and Cr, v =
 *        u + 1, the same pitch). The slot is the client's until its next
 *        request. None: not yet (wait, at the stream's end: the service may
 *        wait up to a second).
 *   4 flush -> U: the stream's end: the pictures held back come out.
 *   5 reset -> U: a seek: all queued and held forgotten, the next packet a
 *        key frame.
 *   6 close -> U: the session's end.
 *   7 caps -> (name:C, codecs:C, max_width:I, max_height:I, profiles:I,
 *        layouts:I [, rate:I]): what the service decodes (profiles: a bit
 *        each, D1_PROFILE_*; 0 not said), and the pixels a second it keeps
 *        up with, one stream after another (0 not said: mediad's media/1
 *        hw_video tells programs, mynos-gyzz.30); a connection's first
 *        request, no session.
 *   8 quit -> U: the service ends (its hardware given back), if no session
 *        is open; else an error.
 *   9 usage -> how busy, for whom, and who was refused: ../gpud/usage.h
 *        (the command gputop); a connection's first request, no session.
 *
 * A service bounds every wait of its own (a hardware decoder that hangs
 * is an error, never a request without an answer); a client bounds its
 * own (vcodec.c: 2 s a request) and takes a missing answer as a failure.
 */

#ifndef DECODE1_H
#define DECODE1_H

#include <stddef.h>
#include <stdint.h>

#define D1_SERVICE "decode/1"               /* the protocol, and H.264's decoder */
#define D1_SERVICE_HEVC "decode-hevc/1"     /* HEVC's, the same protocol: a Pi 4 has one of each */

#define D1_OPEN    0
#define D1_RING    1
#define D1_SEND    2
#define D1_RECEIVE 3
#define D1_FLUSH   4
#define D1_RESET   5
#define D1_CLOSE   6
#define D1_CAPS    7
#define D1_QUIT    8
#define D1_USAGE   9

#define D1_I420 0
#define D1_NV12 1

#define D1_PROFILE_BASELINE 1      /* profile_idc 66 (constrained baseline: constraint_set1) */
#define D1_PROFILE_MAIN     2      /* 77 */
#define D1_PROFILE_HIGH     4      /* 100 */

#define D1_SLOTS_MAX 8

/* a profile_idc's bit (0: none of them) */
int d1_profile_bit(int profile_idc);

/* ---- the service's side (decode1srv.c): a backend decodes, the server
   speaks the protocol. One session at a time, its requests on a thread
   of their own; the backend's calls come from it (none at once) ---- */

struct d1_stream {
  char codec[16];
  int width, height;               /* (0: not known) */
  int profile, level;              /* (0: not said) */
  int layouts;                     /* the client's: 1 << D1_I420 | 1 << D1_NV12 */
};

struct d1_backend {
  const char * name;               /* for the logs: "vdectest", "UVD (Radeon HD 6320)" */
  const char * codecs;             /* "h264" */
  int max_width, max_height, profiles, layouts;
  /* a session: NULL, *slot_bytes, *layout (one of s->layouts) and the
     slots it wants set; or an error (the client decodes in software) */
  const char * (*open)(void * cookie, const struct d1_stream * s, size_t * slot_bytes, int * layout, int * slots);
  /* an access unit: NULL, or an error (the client stops using it) */
  const char * (*send)(void * cookie, const uint8_t * au, size_t n, long long pts);
  /* the stream's end: the pictures it holds given out (d1_out) */
  const char * (*flush)(void * cookie);
  /* a seek: what it holds forgotten (its slots given back: d1_put) */
  const char * (*reset)(void * cookie);
  void (*close)(void * cookie);
  /* quit: the hardware given back; 0, or -1 (not now) */
  int (*quit)(void * cookie);
  /* (NULL, or) the client found no picture queued: the backend gives out
     more if it holds some (more held than the ring has slots: a deep
     reorder, the stream's end) */
  void (*more)(void * cookie);
  const char * service;            /* the name it is registered under (NULL: D1_SERVICE) */
  long long rate;                  /* caps: pixels a second it keeps up with (0: not said) */
  /* (either NULL, or) usage: the hardware's time at work so far, in
     microseconds, all sessions; its state, usage.h's USAGE_* (0: works).
     Asked at any time, from another thread */
  long long (*busy)(void * cookie);
  int (*state)(void * cookie);
};

/* a picture in a slot, for the client */
struct d1_picture {
  int slot;
  long long pts;
  int width, height;
  long offset[3];                  /* in the slot (NV12: offset[2] = offset[1] + 1) */
  int pitch[3];
};

/* the backend's: a free slot to fill (its memory in *mem), or -1 (none:
   the client holds them all, or the ring is not there yet) */
int d1_take(unsigned char ** mem);
/* a slot back unused */
void d1_put(int slot);
/* a slot's picture, the next in display order */
void d1_out(const struct d1_picture * p);
/* the slots the server has now (0 before the ring) */
int d1_slots(void);

/* the service: registered (D1_SERVICE), served until quit: 0; -1 if the
   name could not be had (another decoder has it) */
int d1_serve(const struct d1_backend * be, void * cookie);

/* the time, in microseconds (CLOCK_MONOTONIC) */
long long d1_now_us(void);

#endif
