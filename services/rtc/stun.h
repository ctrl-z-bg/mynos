/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* stun.h: STUN messages (RFC 8489) for rtcd's ICE (RFC 8445) and TURN
   (RFC 8656): built and read; MESSAGE-INTEGRITY (HMAC-SHA1) and
   FINGERPRINT (CRC-32) made and checked. Portable C (tests/rtc) */

#ifndef RTC_STUN_H
#define RTC_STUN_H

#include <stdint.h>
#include <stddef.h>

#define STUN_MAGIC 0x2112A442u
#define STUN_HEADER 20
#define STUN_MAX 1280

/* methods and classes: a type is method | class */
enum {
  STUN_BINDING = 0x001, STUN_ALLOCATE = 0x003, STUN_REFRESH = 0x004, STUN_SEND = 0x006, STUN_DATA = 0x007,
  STUN_CREATE_PERMISSION = 0x008, STUN_CHANNEL_BIND = 0x009,
  STUN_REQUEST = 0x000, STUN_INDICATION = 0x010, STUN_SUCCESS = 0x100, STUN_ERROR = 0x110
};
/* attributes */
enum {
  STUN_A_MAPPED_ADDRESS = 0x0001, STUN_A_USERNAME = 0x0006, STUN_A_MESSAGE_INTEGRITY = 0x0008,
  STUN_A_ERROR_CODE = 0x0009, STUN_A_CHANNEL_NUMBER = 0x000C, STUN_A_LIFETIME = 0x000D,
  STUN_A_XOR_PEER_ADDRESS = 0x0012, STUN_A_DATA = 0x0013, STUN_A_REALM = 0x0014, STUN_A_NONCE = 0x0015,
  STUN_A_XOR_RELAYED_ADDRESS = 0x0016, STUN_A_REQUESTED_TRANSPORT = 0x0019, STUN_A_XOR_MAPPED_ADDRESS = 0x0020,
  STUN_A_PRIORITY = 0x0024, STUN_A_USE_CANDIDATE = 0x0025, STUN_A_SOFTWARE = 0x8022,
  STUN_A_FINGERPRINT = 0x8028, STUN_A_ICE_CONTROLLED = 0x8029, STUN_A_ICE_CONTROLLING = 0x802A
};

/* a message being built: its bytes and length */
struct stun_out { uint8_t buf[STUN_MAX]; int len; };

/* a message read: where its attributes are (the first of each type) */
#define STUN_ATTRS 24
struct stun_in {
  const uint8_t * buf;
  int len;
  int type;
  uint8_t txid[12];
  int nattr;
  struct { int type, off, len; } attr[STUN_ATTRS];   /* off: its value's */
  int integrity_at;                 /* MESSAGE-INTEGRITY's header, or -1 */
  int fingerprint_at;               /* FINGERPRINT's header, or -1 */
};

void stun_begin(struct stun_out * m, int type, const uint8_t txid[12]);
int stun_add(struct stun_out * m, int type, const void * value, int len);
int stun_add_u32(struct stun_out * m, int type, uint32_t v);
int stun_add_u64(struct stun_out * m, int type, uint64_t v);
/* an (XOR-)address attribute: IPv4, host order */
int stun_add_xor_addr(struct stun_out * m, int type, uint32_t ip, int port);
/* MESSAGE-INTEGRITY with this key (a short-term credential: the
   password itself; a long-term one: MD5(user:realm:password)) */
int stun_add_integrity(struct stun_out * m, const void * key, int keylen);
int stun_add_fingerprint(struct stun_out * m);

/* a message read (its header, its attributes; 0), or -1 (not STUN) */
int stun_parse(struct stun_in * s, const uint8_t * buf, int len);
/* an attribute's value and length (NULL: none) */
const uint8_t * stun_attr(const struct stun_in * s, int type, int * len);
int stun_attr_u32(const struct stun_in * s, int type, uint32_t * v);
int stun_xor_addr(const struct stun_in * s, int type, uint32_t * ip, int * port);
int stun_check_integrity(const struct stun_in * s, const void * key, int keylen);
int stun_check_fingerprint(const struct stun_in * s);
/* the first bytes of a datagram: a STUN message's (its first two bits 0,
   the magic cookie) */
int stun_is(const uint8_t * buf, int len);

uint32_t stun_crc32(const uint8_t * p, size_t n);

#endif
