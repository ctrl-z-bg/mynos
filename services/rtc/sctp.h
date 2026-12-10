/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* sctp.h: SCTP as WebRTC's data channels use it, over DTLS (RFC 8261),
   rtcd's own (doc/decisions/webrtc.md, choice 10): one association
   (RFC 9260: INIT, INIT ACK, COOKIE ECHO, COOKIE ACK, both ends may
   start it), DATA and SACK with gap blocks, fragments and their
   reassembly, ordered and unordered messages, retransmission (its timer
   and fast retransmit) with a congestion window, partial reliability
   (RFC 3758: FORWARD TSN; a message abandoned after its retransmissions
   or its lifetime), streams reset (RFC 6525: a channel closed),
   heartbeats answered. No sockets nor DTLS here: packets in and out
   through the caller (tests/rtc runs two associations in one process) */

#ifndef RTC_SCTP_H
#define RTC_SCTP_H

#include <stdint.h>

#define SCTP_PORT 5000              /* RFC 8841's default, a=sctp-port */
#define SCTP_MAX_MESSAGE 262144     /* a=max-message-size */
#define SCTP_STREAMS 1024           /* streams each way (channel ids below it) */

enum { SCTP_UP, SCTP_DOWN, SCTP_RESET };

struct sctp_callbacks {
  /* an SCTP packet out (to DTLS) */
  void (*out)(void * arg, const uint8_t * pkt, int len);
  /* a whole message in, its stream and payload protocol id */
  void (*message)(void * arg, int stream, uint32_t ppid, const uint8_t * data, int len);
  /* SCTP_UP (the association up), SCTP_DOWN (aborted, or failed to
     start), SCTP_RESET (the peer reset its stream [stream]: a channel
     closed) */
  void (*event)(void * arg, int kind, int stream);
};

struct sctp;
struct sctp * sctp_new(const struct sctp_callbacks * cb, void * arg);
void sctp_free(struct sctp * s);
/* the association started from this end (INIT; the peer may start it
   too, both ends do in WebRTC) */
void sctp_connect(struct sctp * s);
/* a packet in (from DTLS) */
void sctp_input(struct sctp * s, const uint8_t * pkt, int len);
/* the timers' work (retransmissions): every 10 to 20 ms */
void sctp_tick(struct sctp * s);
int sctp_up(struct sctp * s);

/* a message out on [stream]: unordered or not; max_rtx, max_ms: its
   retransmissions' and lifetime's limits (-1: none, reliable). Queued
   (sent once the association is up): 0, or -1 (too big, the queue full) */
int sctp_send(struct sctp * s, int stream, uint32_t ppid, const uint8_t * data, int len, int unordered, int max_rtx, int max_ms);
/* the bytes of [stream]'s messages not yet acknowledged (bufferedAmount) */
long sctp_buffered(struct sctp * s, int stream);
/* our outgoing [stream] reset (a channel closed): 0, or -1 */
int sctp_reset(struct sctp * s, int stream);

#endif
