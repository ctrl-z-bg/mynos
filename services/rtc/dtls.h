/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* dtls.h: DTLS 1.2 with SRTP's keys (RFC 5764) for rtcd, on mbedTLS:
   a connection's certificate (ECDSA P-256, self-signed: WebRTC's) and its
   SHA-256 fingerprint; the handshake fed datagram by datagram, its
   retransmissions on time; the peer's certificate checked against the
   fingerprint of its SDP; the SRTP master keys and salts exported.
   Portable C (tests/rtc) */

#ifndef RTC_DTLS_H
#define RTC_DTLS_H

#include <stdint.h>

/* a certificate and its key; its fingerprint as SDP writes it
   ("sha-256 AB:CD:..."), its expiry */
struct dtls_cert;
struct dtls_cert * dtls_cert_new(void);
const char * dtls_cert_fingerprint(const struct dtls_cert * c);
void dtls_cert_free(struct dtls_cert * c);

/* a connection: the server (DTLS's) or the client; send: a datagram out */
struct dtls;
typedef void (*dtls_send_fn)(void * arg, const uint8_t * data, int len);
struct dtls * dtls_new(struct dtls_cert * cert, int server, dtls_send_fn send, void * arg);
void dtls_free(struct dtls * d);
/* the fingerprint the peer's SDP gave ("sha-256 AB:CD:..."): its
   certificate must have it */
int dtls_expect(struct dtls * d, const char * fingerprint);

/* the handshake on: a datagram in (NULL: a timer's turn), its next steps
   sent. DTLS_DONE once it has ended well, DTLS_AGAIN meanwhile,
   DTLS_FAILED (the peer's certificate not the one expected, an alert) */
enum { DTLS_AGAIN, DTLS_DONE, DTLS_FAILED };
int dtls_handle(struct dtls * d, const uint8_t * data, int len);
/* milliseconds until dtls_handle(NULL) is due (-1: none) */
int dtls_timeout(struct dtls * d);
/* once done: the SRTP profile agreed (srtp.h's SRTP_*: AES-256-GCM,
   AES-128-GCM, AES128_CM_HMAC_SHA1_80 offered, in that order, as Chrome
   does), and its master keys and salts (srtp_sizes' bytes, at most
   SRTP_MAX_KEY and SRTP_MAX_SALT), ours to send, theirs to receive */
int dtls_srtp_profile(struct dtls * d);
int dtls_srtp_keys(struct dtls * d, uint8_t * send_key, uint8_t * send_salt, uint8_t * recv_key, uint8_t * recv_salt);
/* application data after the handshake (SCTP's, later) */
int dtls_write(struct dtls * d, const uint8_t * data, int len);
int dtls_read(struct dtls * d, uint8_t * buf, int max);
/* what went wrong last (mbedTLS's words) */
const char * dtls_error(struct dtls * d);

/* random bytes (the generator the certificates' keys come from): 0, or -1 */
int dtls_random(void * buf, int n);

/* the first byte of a DTLS record (RFC 7983's demultiplexing: 20-63) */
static inline int dtls_is(const uint8_t * p, int len) { return len > 0 && p[0] >= 20 && p[0] <= 63; }

#endif
