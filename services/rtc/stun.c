/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* stun.c: STUN messages (stun.h) */

#include <string.h>
#include "mbedtls/md.h"
#include "stun.h"

static void put16(uint8_t * p, unsigned v) { p[0] = v >> 8; p[1] = v; }
static void put32(uint8_t * p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static unsigned get16(const uint8_t * p) { return (unsigned)p[0] << 8 | p[1]; }
static uint32_t get32(const uint8_t * p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }

uint32_t stun_crc32(const uint8_t * p, size_t n)
{
  static uint32_t table[256];
  static int made;
  uint32_t c = 0xFFFFFFFFu;
  size_t i;
  if (!made) {
    uint32_t k, b, v;
    for (k = 0; k < 256; k++) {
      v = k;
      for (b = 0; b < 8; b++) v = v & 1 ? 0xEDB88320u ^ (v >> 1) : v >> 1;
      table[k] = v;
    }
    made = 1;
  }
  for (i = 0; i < n; i++) c = table[(c ^ p[i]) & 0xFF] ^ (c >> 8);
  return c ^ 0xFFFFFFFFu;
}

void stun_begin(struct stun_out * m, int type, const uint8_t txid[12])
{
  put16(m->buf, (unsigned)type);
  put16(m->buf + 2, 0);
  put32(m->buf + 4, STUN_MAGIC);
  memcpy(m->buf + 8, txid, 12);
  m->len = STUN_HEADER;
}

int stun_add(struct stun_out * m, int type, const void * value, int len)
{
  int padded = (len + 3) & ~3;
  if (m->len + 4 + padded > STUN_MAX) return -1;
  put16(m->buf + m->len, (unsigned)type);
  put16(m->buf + m->len + 2, (unsigned)len);
  if (len) memcpy(m->buf + m->len + 4, value, (size_t)len);
  memset(m->buf + m->len + 4 + len, 0, (size_t)(padded - len));
  m->len += 4 + padded;
  put16(m->buf + 2, (unsigned)(m->len - STUN_HEADER));
  return 0;
}

int stun_add_u32(struct stun_out * m, int type, uint32_t v)
{
  uint8_t b[4];
  put32(b, v);
  return stun_add(m, type, b, 4);
}

int stun_add_u64(struct stun_out * m, int type, uint64_t v)
{
  uint8_t b[8];
  put32(b, (uint32_t)(v >> 32));
  put32(b + 4, (uint32_t)v);
  return stun_add(m, type, b, 8);
}

int stun_add_xor_addr(struct stun_out * m, int type, uint32_t ip, int port)
{
  uint8_t b[8];
  b[0] = 0; b[1] = 1;                              /* IPv4 */
  put16(b + 2, (unsigned)port ^ (STUN_MAGIC >> 16));
  put32(b + 4, ip ^ STUN_MAGIC);
  return stun_add(m, type, b, 8);
}

/* HMAC-SHA1 over the message so far, its length as if it ended after the
   attribute that holds it */
int stun_add_integrity(struct stun_out * m, const void * key, int keylen)
{
  uint8_t mac[20];
  int at = m->len;
  if (m->len + 24 > STUN_MAX) return -1;
  put16(m->buf + 2, (unsigned)(m->len + 24 - STUN_HEADER));
  if (mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA1), key, (size_t)keylen, m->buf, (size_t)at, mac) != 0) return -1;
  return stun_add(m, STUN_A_MESSAGE_INTEGRITY, mac, 20);
}

int stun_add_fingerprint(struct stun_out * m)
{
  int at = m->len;
  if (m->len + 8 > STUN_MAX) return -1;
  put16(m->buf + 2, (unsigned)(m->len + 8 - STUN_HEADER));
  return stun_add_u32(m, STUN_A_FINGERPRINT, stun_crc32(m->buf, (size_t)at) ^ 0x5354554Eu);
}

int stun_is(const uint8_t * buf, int len)
{
  return len >= STUN_HEADER && (buf[0] & 0xC0) == 0 && get32(buf + 4) == STUN_MAGIC && (get16(buf + 2) & 3) == 0;
}

int stun_parse(struct stun_in * s, const uint8_t * buf, int len)
{
  int at, n;
  if (!stun_is(buf, len)) return -1;
  n = (int)get16(buf + 2);
  if (STUN_HEADER + n > len) return -1;
  memset(s, 0, sizeof *s);
  s->buf = buf;
  s->len = STUN_HEADER + n;
  s->type = (int)get16(buf);
  memcpy(s->txid, buf + 8, 12);
  s->integrity_at = s->fingerprint_at = -1;
  for (at = STUN_HEADER; at + 4 <= s->len;) {
    int t = (int)get16(buf + at), l = (int)get16(buf + at + 2);
    if (at + 4 + l > s->len) return -1;
    /* (after MESSAGE-INTEGRITY only FINGERPRINT counts; after
       FINGERPRINT, nothing) */
    if (s->fingerprint_at >= 0) break;
    if (t == STUN_A_FINGERPRINT) s->fingerprint_at = at;
    else if (s->integrity_at >= 0) { at += 4 + ((l + 3) & ~3); continue; }
    if (t == STUN_A_MESSAGE_INTEGRITY) s->integrity_at = at;
    if (s->nattr < STUN_ATTRS && !stun_attr(s, t, NULL)) {
      s->attr[s->nattr].type = t;
      s->attr[s->nattr].off = at + 4;
      s->attr[s->nattr].len = l;
      s->nattr++;
    }
    at += 4 + ((l + 3) & ~3);
  }
  return 0;
}

const uint8_t * stun_attr(const struct stun_in * s, int type, int * len)
{
  int i;
  for (i = 0; i < s->nattr; i++)
    if (s->attr[i].type == type) { if (len) *len = s->attr[i].len; return s->buf + s->attr[i].off; }
  return NULL;
}

int stun_attr_u32(const struct stun_in * s, int type, uint32_t * v)
{
  int l;
  const uint8_t * p = stun_attr(s, type, &l);
  if (!p || l != 4) return -1;
  *v = get32(p);
  return 0;
}

int stun_xor_addr(const struct stun_in * s, int type, uint32_t * ip, int * port)
{
  int l;
  const uint8_t * p = stun_attr(s, type, &l);
  if (!p || l < 8 || p[1] != 1) return -1;         /* (IPv4 only) */
  *port = (int)(get16(p + 2) ^ (STUN_MAGIC >> 16));
  *ip = get32(p + 4) ^ STUN_MAGIC;
  return 0;
}

int stun_check_integrity(const struct stun_in * s, const void * key, int keylen)
{
  uint8_t copy[STUN_MAX], mac[20];
  int at = s->integrity_at, d = 0, i;
  if (at < 0 || at + 24 > s->len || at > STUN_MAX) return -1;
  memcpy(copy, s->buf, (size_t)at);
  put16(copy + 2, (unsigned)(at + 24 - STUN_HEADER));
  if (mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA1), key, (size_t)keylen, copy, (size_t)at, mac) != 0) return -1;
  for (i = 0; i < 20; i++) d |= mac[i] ^ s->buf[at + 4 + i];
  return d == 0 ? 0 : -1;
}

int stun_check_fingerprint(const struct stun_in * s)
{
  uint8_t copy[STUN_MAX];
  int at = s->fingerprint_at;
  if (at < 0 || at + 8 > s->len || at > STUN_MAX) return -1;
  memcpy(copy, s->buf, (size_t)at);
  put16(copy + 2, (unsigned)(at + 8 - STUN_HEADER));
  return (stun_crc32(copy, (size_t)at) ^ 0x5354554Eu) == get32(s->buf + at + 4) ? 0 : -1;
}
