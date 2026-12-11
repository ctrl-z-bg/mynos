/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* pc.h: a peer connection's call, rtcd's (doc/decisions/webrtc.md): its
   SDP (JSEP's offer and answer, Opus on the first audio m-line, the
   others bundled without media), ICE (RFC 8445:
   checks, nomination, answers to the peer's checks, consent), DTLS-SRTP,
   RTP with Opus 20 ms at 48 kHz, a jitter buffer with Opus's concealment
   and FEC. No sockets nor sound here: datagrams in and out through the
   caller, mono 48 kHz samples in and out (pc_send_audio, pc_pull_audio):
   a whole call can run between two in one process (tests/rtc) */

#ifndef RTC_PC_H
#define RTC_PC_H

#include <stdint.h>

struct pc_callbacks {
  /* a datagram out, from the local candidate's socket [local] */
  void (*send)(void * arg, int local, uint32_t ip, int port, const uint8_t * data, int len);
  /* a state or a candidate for the page: kind "icecandidate" (an SDP
     a=candidate line's value), "iceconnectionstate", "connectionstate"
     ("new", "checking", "connected", "failed"...), "error" */
  void (*event)(void * arg, const char * kind, const char * value);
  /* an mDNS name's address (a remote candidate's "NAME.local"): 0 and
     *ip, or -1 (not known: the candidate dropped); NULL: none known */
  int (*resolve)(void * arg, const char * name, uint32_t * ip);
  /* a data channel's event, [handle] pc_dc_open's (or a new one's, the
     peer's): "dc.open" (data: its id, 2 bytes), "dc.message" (a byte, 1
     binary, 0 text, then the message's bytes), "dc.close", "dc.channel"
     (the peer opened one: its id (2), ordered (1), max_rtx (4), max_ms
     (4: -1 none), negotiated (1), the label's length (2), the label, the
     protocol). Big-endian numbers */
  void (*dc_event)(void * arg, const char * kind, int handle, const uint8_t * data, int len);
};

struct pc;
struct pc * pc_new(const struct pc_callbacks * cb, void * arg);
void pc_free(struct pc * p);

/* a local host candidate: socket [local]'s address (host order); told
   the page as mdns (its "NAME.local", draft-ietf-mmusic-mdns-ice-candidates),
   not as the address, unless mdns is NULL */
int pc_add_local(struct pc * p, uint32_t ip, int port, const char * mdns);
/* the descriptions (malloc'd SDP): an offer, an answer to the remote
   offer; layout: the m-lines, a line each "KIND MID DIRECTION" (sendrecv,
   sendonly, recvonly, inactive, or reject: port 0), in their order (an
   answer's the offer's); NULL: one audio line, sendrecv. The first audio
   line is the call's; the others are negotiated without media */
char * pc_create_offer(struct pc * p, const char * layout);
char * pc_create_answer(struct pc * p, const char * layout);
/* the remote description (an offer or an answer): 0, or -1 (why: an
   "error" event) */
int pc_set_remote(struct pc * p, const char * sdp, int is_offer);
/* a remote candidate (an a=candidate line's value, "candidate:..."; "":
   the end of them) */
int pc_add_remote_candidate(struct pc * p, const char * cand);

/* a datagram in on socket [local], from ip:port */
void pc_input(struct pc * p, int local, uint32_t ip, int port, const uint8_t * data, int len);
/* the timers' work (checks, retransmissions, consent): every 10 to 20 ms */
void pc_tick(struct pc * p);

/* the sound: mono 48 kHz samples sent (20 ms a packet, once connected),
   and the remote's pulled, its jitter buffer's (silence while none) */
int pc_send_audio(struct pc * p, const int16_t * pcm, int samples);
int pc_pull_audio(struct pc * p, int16_t * pcm, int samples);
/* received streams beyond the connection's: stream k (1 to 7) bound to
   the m-line mid, the SSRC the remote description's a=ssrc gives it
   (0, or -1); its samples (silence while none) */
int pc_bind_stream(struct pc * p, int k, const char * mid);
int pc_pull_stream(struct pc * p, int k, int16_t * pcm, int samples);

/* data channels (RFC 8831, 8832's DCEP), over sctp.h's association,
   started once DTLS is up and both descriptions have an application
   line: a channel's handle (id -1: chosen once the DTLS role is known,
   even for its client, odd for its server; negotiated: no DCEP, the id
   the page's), or -1. max_rtx, max_ms: -1, reliable */
int pc_dc_open(struct pc * p, int id, const char * label, const char * protocol, int ordered, int max_rtx, int max_ms, int negotiated);
/* a message (binary or text): 0, or -1 (not open, too big, the queue full) */
int pc_dc_send(struct pc * p, int handle, int binary, const uint8_t * data, int len);
long pc_dc_buffered(struct pc * p, int handle);
/* closed: our stream reset, "dc.close" once the peer has reset its */
void pc_dc_close(struct pc * p, int handle);

/* numbers for getStats and the tests */
struct pc_stats {
  unsigned sent, received, lost, concealed;      /* RTP's audio */
  int connected;
  /* ICE and the transport (getStats' candidate pair and transport): the
     checks sent and answered (consent's among them), the peer's received
     and answered; every datagram and its bytes; the checks' round trips;
     the selected pair (selected 0: none), its candidates' addresses and
     types (0 host, 1 prflx, 2 srflx, 3 relay); SRTP's profile, DTLS's
     role (1 client, 2 server) */
  unsigned requests_sent, responses_received, consent_sent, requests_received, responses_sent;
  unsigned long long bytes_sent, bytes_received;
  unsigned dgrams_sent, dgrams_received;
  double rtt_total, rtt_current;
  unsigned rtt_count;
  int selected;
  uint32_t local_ip, remote_ip;
  int local_port, remote_port, local_type, remote_type;
  int srtp_profile, dtls_role;
  /* the feedback the peer sent (RTCP's): NACKs (the packets asked
     again), PLIs, FIRs */
  unsigned nacked_received, plis_received, firs_received;
};
void pc_stats(struct pc * p, struct pc_stats * s);
/* video sent (VP8; doc/decisions/webrtc.md, choice 13) on the video
   m-line mid that sends (its SSRCs our description's): a frame (VP8's,
   its RTP timestamp at 90 kHz, a key frame or not) in RFC 7741's
   packets, kept for NACK (resent as RTX if the line has it): 0, 0 not
   sent (the transport not up yet), -1 no such line */
int pc_send_video(struct pc * p, const char * mid, const uint8_t * frame, int len, uint32_t ts, int key);
/* whether the remote asked for a key frame (PLI, FIR) since: 1 once */
int pc_video_key_asked(struct pc * p, const char * mid);
struct pc_vtstats {
  uint32_t ssrc;
  unsigned packets, frames, keys, nacks, plis, firs, retransmitted;
  unsigned long long bytes;
};
int pc_video_sent_stats(struct pc * p, const char * mid, struct pc_vtstats * s);
/* received video (VP8): stream k (0 to 7) bound to the video m-line mid
   (its SSRCs the remote description's; 0, or -1); its frames, whole and
   in order from a key frame: the next one's length into out (0: none
   yet), its RTP timestamp, whether a key frame. Its reader: while there
   is none (reading 0), its packets dropped and no key frame asked for;
   want_key: one asked for now, the frames dropped until it comes */
int pc_bind_video(struct pc * p, int k, const char * mid);
/* an RTP packet sent as it is (its header the caller's: a video sender's,
   the tests'), pkt with room for SRTP_MAX_TAG more: 0, or -1 (not
   connected) */
int pc_send_rtp(struct pc * p, uint8_t * pkt, int len);
int pc_pull_video(struct pc * p, int k, uint8_t * out, int cap, uint32_t * ts, int * key);
void pc_video_reader(struct pc * p, int k, int reading, int want_key);
struct pc_vstats {
  uint32_t ssrc;
  unsigned packets, frames, keys, lost, nacks, plis, firs, width, height;
  unsigned packets_lost;                         /* (RTP's: expected, not received, while read) */
  unsigned long long bytes;
};
void pc_video_stats(struct pc * p, int k, struct pc_vstats * s);

#endif
