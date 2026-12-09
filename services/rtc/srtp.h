/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* srtp.h: SRTP and SRTCP (RFC 3711), the AES_CM_128_HMAC_SHA1_80 profile
   (every browser's), for rtcd (doc/decisions/webrtc.md): a direction's
   keys derived from its master key and salt (DTLS-SRTP's, RFC 5764), its
   packets encrypted and authenticated, those received checked against
   replays. Portable C on mbedTLS's AES and HMAC: built for the host too
   (tests/rtc) */

#ifndef RTC_SRTP_H
#define RTC_SRTP_H

#include <stdint.h>
#include <stddef.h>

#define SRTP_MASTER_KEY 16
#define SRTP_MASTER_SALT 14
#define SRTP_TAG 10                 /* HMAC-SHA1 truncated to 80 bits */
#define SRTCP_TRAILER (4 + SRTP_TAG) /* E flag and index, then the tag */

/* a stream's state: one per SSRC and direction (the rollover counter, the
   highest sequence number, the replay window), its keys the context's */
struct srtp_stream {
  uint32_t ssrc;
  uint32_t roc;                     /* rollover counter */
  uint16_t s_l;                     /* the highest sequence number seen (receive) or sent */
  int seen;                         /* a packet seen yet (receive) */
  uint64_t window;                  /* the last 64 indexes received: bit 0 the highest */
  uint32_t rtcp_index;              /* SRTCP's index, sent or the highest received */
  uint64_t rtcp_window;
  int rtcp_seen;
};

/* a direction's keys (one master key and salt: every stream of it) */
struct srtp_ctx {
  uint8_t rtp_key[16], rtp_salt[14], rtp_auth[20];
  uint8_t rtcp_key[16], rtcp_salt[14], rtcp_auth[20];
  void * aes_rtp, * aes_rtcp;       /* mbedtls_aes_context, the session keys set */
#define SRTP_STREAMS 8
  struct srtp_stream streams[SRTP_STREAMS];
  int nstreams;
};

/* the session keys from the master key and salt (RFC 3711 4.3, the key
   derivation rate 0): 0, or -1 */
int srtp_init(struct srtp_ctx * c, const uint8_t key[SRTP_MASTER_KEY], const uint8_t salt[SRTP_MASTER_SALT]);
void srtp_free(struct srtp_ctx * c);

/* an RTP packet in pkt (len bytes, room for SRTP_TAG more): encrypted and
   its tag appended in place; the SRTP packet's length, or -1 */
int srtp_protect(struct srtp_ctx * c, uint8_t * pkt, int len);
/* an SRTP packet: checked (its tag, not a replay) and decrypted in place;
   the RTP packet's length, or -1 (refused) */
int srtp_unprotect(struct srtp_ctx * c, uint8_t * pkt, int len);
/* the same for RTCP (room for SRTCP_TRAILER more) */
int srtcp_protect(struct srtp_ctx * c, uint8_t * pkt, int len);
int srtcp_unprotect(struct srtp_ctx * c, uint8_t * pkt, int len);

/* (for the tests) the PRF's keystream: AES-CM's, key and 112-bit IV */
int srtp_aes_cm(const uint8_t key[16], const uint8_t iv[14], uint8_t * out, size_t n);

#endif
