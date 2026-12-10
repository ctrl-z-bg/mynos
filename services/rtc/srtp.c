/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* srtp.c: SRTP and SRTCP (RFC 3711), AES_CM_128_HMAC_SHA1_80, and
   AEAD_AES_128_GCM, AEAD_AES_256_GCM (RFC 7714) (srtp.h) */

#include <stdlib.h>
#include <string.h>
#include "mbedtls/aes.h"
#include "mbedtls/md.h"
#include "mbedtls/gcm.h"
#include "srtp.h"

/* AES-CM's keystream (RFC 3711 4.1.1): the counter block the IV, its last
   16 bits the block's number */
static int keystream(mbedtls_aes_context * aes, const uint8_t iv[16], uint8_t * out, size_t n)
{
  uint8_t ctr[16], block[16];
  size_t off = 0;
  memcpy(ctr, iv, 16);
  memset(out, 0, n);
  return mbedtls_aes_crypt_ctr(aes, n, &off, ctr, block, out, out);
}

static int aes_cm(const uint8_t * key, int bits, const uint8_t iv[14], uint8_t * out, size_t n)
{
  mbedtls_aes_context aes;
  uint8_t ctr[16];
  int r;
  mbedtls_aes_init(&aes);
  if (mbedtls_aes_setkey_enc(&aes, key, (unsigned)bits) != 0) { mbedtls_aes_free(&aes); return -1; }
  memcpy(ctr, iv, 14);
  ctr[14] = ctr[15] = 0;
  r = keystream(&aes, ctr, out, n);
  mbedtls_aes_free(&aes);
  return r == 0 ? 0 : -1;
}

int srtp_aes_cm(const uint8_t key[16], const uint8_t iv[14], uint8_t * out, size_t n) { return aes_cm(key, 128, iv, out, n); }

/* the key derivation (4.3.1): label's key, n bytes, the PRF AES-CM with
   the master key (128 or 256 bits: RFC 6188), its IV the master salt XOR
   the label (the index 0); AES-GCM's 96-bit salt padded with zeros to
   the PRF's 112 (RFC 7714 11, as libsrtp) */
static int derive_bits(const uint8_t * key, int bits, const uint8_t salt[14], int label, uint8_t * out, size_t n)
{
  uint8_t x[14];
  memcpy(x, salt, 14);
  x[7] ^= (uint8_t)label;
  return aes_cm(key, bits, x, out, n);
}
static int derive(const uint8_t key[16], const uint8_t salt[14], int label, uint8_t * out, size_t n) { return derive_bits(key, 128, salt, label, out, n); }

static void * aes_with(const uint8_t key[16])
{
  mbedtls_aes_context * aes = malloc(sizeof *aes);
  if (!aes) return NULL;
  mbedtls_aes_init(aes);
  if (mbedtls_aes_setkey_enc(aes, key, 128) != 0) { mbedtls_aes_free(aes); free(aes); return NULL; }
  return aes;
}

static void * gcm_with(const uint8_t * key, int bits)
{
  mbedtls_gcm_context * g = malloc(sizeof *g);
  if (!g) return NULL;
  mbedtls_gcm_init(g);
  if (mbedtls_gcm_setkey(g, MBEDTLS_CIPHER_ID_AES, key, (unsigned)bits) != 0) { mbedtls_gcm_free(g); free(g); return NULL; }
  return g;
}

int srtp_sizes(int profile, int * key, int * salt)
{
  switch (profile) {
  case SRTP_AES128_CM_SHA1_80: *key = 16; *salt = 14; return 0;
  case SRTP_AEAD_AES_128_GCM: *key = 16; *salt = 12; return 0;
  case SRTP_AEAD_AES_256_GCM: *key = 32; *salt = 12; return 0;
  }
  return -1;
}

int srtp_init_profile(struct srtp_ctx * c, int profile, const uint8_t * key, const uint8_t * salt)
{
  int k, s;
  uint8_t pad[14] = { 0 };
  if (profile == SRTP_AES128_CM_SHA1_80) return srtp_init(c, key, salt);
  if (srtp_sizes(profile, &k, &s) < 0) return -1;
  memset(c, 0, sizeof *c);
  c->profile = profile;
  c->tag = 16;
  memcpy(pad, salt, (size_t)s);
  if (derive_bits(key, k * 8, pad, 0, c->rtp_key, (size_t)k) || derive_bits(key, k * 8, pad, 2, c->rtp_salt, 12)
      || derive_bits(key, k * 8, pad, 3, c->rtcp_key, (size_t)k) || derive_bits(key, k * 8, pad, 5, c->rtcp_salt, 12))
    return -1;
  c->gcm_rtp = gcm_with(c->rtp_key, k * 8);
  c->gcm_rtcp = gcm_with(c->rtcp_key, k * 8);
  if (!c->gcm_rtp || !c->gcm_rtcp) { srtp_free(c); return -1; }
  return 0;
}

int srtp_init(struct srtp_ctx * c, const uint8_t key[SRTP_MASTER_KEY], const uint8_t salt[SRTP_MASTER_SALT])
{
  memset(c, 0, sizeof *c);
  c->profile = SRTP_AES128_CM_SHA1_80;
  c->tag = SRTP_TAG;
  if (derive(key, salt, 0, c->rtp_key, 16) || derive(key, salt, 1, c->rtp_auth, 20) || derive(key, salt, 2, c->rtp_salt, 14)
      || derive(key, salt, 3, c->rtcp_key, 16) || derive(key, salt, 4, c->rtcp_auth, 20) || derive(key, salt, 5, c->rtcp_salt, 14))
    return -1;
  c->aes_rtp = aes_with(c->rtp_key);
  c->aes_rtcp = aes_with(c->rtcp_key);
  if (!c->aes_rtp || !c->aes_rtcp) { srtp_free(c); return -1; }
  return 0;
}

void srtp_free(struct srtp_ctx * c)
{
  if (c->aes_rtp) { mbedtls_aes_free(c->aes_rtp); free(c->aes_rtp); }
  if (c->aes_rtcp) { mbedtls_aes_free(c->aes_rtcp); free(c->aes_rtcp); }
  if (c->gcm_rtp) { mbedtls_gcm_free(c->gcm_rtp); free(c->gcm_rtp); }
  if (c->gcm_rtcp) { mbedtls_gcm_free(c->gcm_rtcp); free(c->gcm_rtcp); }
  memset(c, 0, sizeof *c);
}

/* a stream's state; a new one's kept (commit) at once when sending,
   received only once its first packet is authentic (kept): a forged
   packet's SSRC takes no room */
static struct srtp_stream * stream_of(struct srtp_ctx * c, uint32_t ssrc, int commit)
{
  int i;
  for (i = 0; i < c->nstreams; i++) if (c->streams[i].ssrc == ssrc) return &c->streams[i];
  if (c->nstreams == SRTP_STREAMS) return NULL;
  memset(&c->streams[c->nstreams], 0, sizeof c->streams[0]);
  c->streams[c->nstreams].ssrc = ssrc;
  return commit ? &c->streams[c->nstreams++] : &c->streams[c->nstreams];
}

static void kept(struct srtp_ctx * c, struct srtp_stream * s)
{
  if (c->nstreams < SRTP_STREAMS && s == &c->streams[c->nstreams]) c->nstreams++;
}

static uint32_t be32(const uint8_t * p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static void put32(uint8_t * p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }

/* the IV (4.1.1): the session salt * 2^16 XOR SSRC * 2^64 XOR index * 2^16 */
static void iv_of(uint8_t iv[16], const uint8_t salt[14], uint32_t ssrc, uint64_t index)
{
  int k;
  memcpy(iv, salt, 14);
  iv[14] = iv[15] = 0;
  iv[4] ^= ssrc >> 24; iv[5] ^= ssrc >> 16; iv[6] ^= ssrc >> 8; iv[7] ^= ssrc;
  for (k = 0; k < 6; k++) iv[8 + k] ^= (uint8_t)(index >> (8 * (5 - k)));
}

/* AES-GCM's IVs (RFC 7714 8.1, 9.1): 12 bytes, 00 00, the SSRC, then
   SRTP's ROC and sequence number or SRTCP's 00 00 and index, XOR the
   session salt */
static void gcm_iv(uint8_t iv[12], const uint8_t salt[14], uint32_t ssrc, uint32_t hi, uint16_t lo)
{
  int k;
  uint8_t b[12] = { 0, 0, ssrc >> 24, ssrc >> 16, ssrc >> 8, ssrc, hi >> 24, hi >> 16, hi >> 8, hi, lo >> 8, lo };
  for (k = 0; k < 12; k++) iv[k] = b[k] ^ salt[k];
}

static int crypt(void * aes, const uint8_t salt[14], uint32_t ssrc, uint64_t index, uint8_t * p, size_t n)
{
  uint8_t iv[16], block[16];
  size_t off = 0;
  if (n == 0) return 0;
  iv_of(iv, salt, ssrc, index);
  return mbedtls_aes_crypt_ctr(aes, n, &off, iv, block, p, p) == 0 ? 0 : -1;
}

/* HMAC-SHA1 over data and, if extra, its 4 bytes; 80 bits of it */
static int tag_of(const uint8_t key[20], const uint8_t * data, size_t n, const uint8_t * extra, uint8_t out[SRTP_TAG])
{
  mbedtls_md_context_t md;
  uint8_t full[20];
  int r;
  mbedtls_md_init(&md);
  r = mbedtls_md_setup(&md, mbedtls_md_info_from_type(MBEDTLS_MD_SHA1), 1)
      || mbedtls_md_hmac_starts(&md, key, 20) || mbedtls_md_hmac_update(&md, data, n)
      || (extra && mbedtls_md_hmac_update(&md, extra, 4)) || mbedtls_md_hmac_finish(&md, full);
  mbedtls_md_free(&md);
  if (r) return -1;
  memcpy(out, full, SRTP_TAG);
  return 0;
}

static int same(const uint8_t * a, const uint8_t * b, int n)
{
  int i, d = 0;
  for (i = 0; i < n; i++) d |= a[i] ^ b[i];
  return d == 0;
}

/* an RTP header's length (its CSRCs, its extension), or -1 */
static int header_len(const uint8_t * p, int len)
{
  int h;
  if (len < 12 || (p[0] >> 6) != 2) return -1;
  h = 12 + 4 * (p[0] & 0x0F);
  if (p[0] & 0x10) {
    if (len < h + 4) return -1;
    h += 4 + 4 * (p[h + 2] << 8 | p[h + 3]);
  }
  return h <= len ? h : -1;
}

int srtp_protect(struct srtp_ctx * c, uint8_t * pkt, int len)
{
  int h = header_len(pkt, len);
  uint16_t seq;
  uint8_t roc[4];
  struct srtp_stream * s;
  uint64_t index;
  if (h < 0) return -1;
  seq = (uint16_t)(pkt[2] << 8 | pkt[3]);
  if (!(s = stream_of(c, be32(pkt + 8), 1))) return -1;
  /* (the sender's index: the counter up when the sequence wraps) */
  if (s->seen && seq < s->s_l && s->s_l - seq > 32768) s->roc++;
  if (!s->seen || (uint16_t)(seq - s->s_l) < 32768) s->s_l = seq;
  s->seen = 1;
  index = (uint64_t)s->roc << 16 | seq;
  if (c->gcm_rtp) {
    /* (AEAD: the header authenticated, the payload encrypted, the tag after) */
    uint8_t iv[12];
    gcm_iv(iv, c->rtp_salt, s->ssrc, s->roc, seq);
    if (mbedtls_gcm_crypt_and_tag(c->gcm_rtp, MBEDTLS_GCM_ENCRYPT, (size_t)(len - h), iv, 12, pkt, (size_t)h,
                                  pkt + h, pkt + h, 16, pkt + len) != 0) return -1;
    return len + 16;
  }
  if (crypt(c->aes_rtp, c->rtp_salt, s->ssrc, index, pkt + h, (size_t)(len - h)) < 0) return -1;
  put32(roc, s->roc);
  if (tag_of(c->rtp_auth, pkt, (size_t)len, roc, pkt + len) < 0) return -1;
  return len + SRTP_TAG;
}

int srtp_unprotect(struct srtp_ctx * c, uint8_t * pkt, int len)
{
  int h, n = len - c->tag;
  uint16_t seq;
  uint32_t v;
  uint8_t roc[4], tag[SRTP_TAG];
  struct srtp_stream * s;
  uint64_t index, highest;
  if (n < 12 || (h = header_len(pkt, n)) < 0) return -1;
  seq = (uint16_t)(pkt[2] << 8 | pkt[3]);
  if (!(s = stream_of(c, be32(pkt + 8), 0))) return -1;
  /* the index (3.3.1): the rollover counter guessed from the highest */
  if (!s->seen) v = s->roc;
  else if (s->s_l < 32768) v = (seq > s->s_l && seq - s->s_l > 32768) ? s->roc - 1 : s->roc;
  else v = (s->s_l - 32768 > seq) ? s->roc + 1 : s->roc;
  index = (uint64_t)v << 16 | seq;
  highest = (uint64_t)s->roc << 16 | s->s_l;
  /* (a replay, or older than the window: refused before the tag's work) */
  if (s->seen && index <= highest) {
    uint64_t back = highest - index;
    if (back >= 64 || (s->window >> back & 1)) return -1;
  }
  if (c->gcm_rtp) {
    uint8_t iv[12];
    gcm_iv(iv, c->rtp_salt, s->ssrc, v, seq);
    if (mbedtls_gcm_auth_decrypt(c->gcm_rtp, (size_t)(n - h), iv, 12, pkt, (size_t)h, pkt + n, 16, pkt + h, pkt + h) != 0) return -1;
  } else {
    put32(roc, v);
    if (tag_of(c->rtp_auth, pkt, (size_t)n, roc, tag) < 0 || !same(tag, pkt + n, SRTP_TAG)) return -1;
    if (crypt(c->aes_rtp, c->rtp_salt, s->ssrc, index, pkt + h, (size_t)(n - h)) < 0) return -1;
  }
  if (!s->seen || index > highest) {
    uint64_t ahead = s->seen ? index - highest : 64;
    s->window = ahead >= 64 ? 1 : (s->window << ahead | 1);
    s->roc = v;
    s->s_l = seq;
    s->seen = 1;
  } else s->window |= 1ULL << (highest - index);
  kept(c, s);
  return n;
}

int srtcp_protect(struct srtp_ctx * c, uint8_t * pkt, int len)
{
  struct srtp_stream * s;
  uint32_t index;
  if (len < 8 || (pkt[0] >> 6) != 2) return -1;
  if (!(s = stream_of(c, be32(pkt + 4), 1))) return -1;
  index = s->rtcp_index++ & 0x7FFFFFFF;
  if (c->gcm_rtcp) {
    /* (RFC 7714 9: the first 8 bytes and E with the index authenticated,
       the rest encrypted, the tag, then E and the index) */
    uint8_t iv[12], aad[12];
    gcm_iv(iv, c->rtcp_salt, s->ssrc, 0, 0);
    iv[8] ^= index >> 24; iv[9] ^= index >> 16; iv[10] ^= index >> 8; iv[11] ^= index;
    memcpy(aad, pkt, 8);
    put32(aad + 8, 0x80000000u | index);
    if (mbedtls_gcm_crypt_and_tag(c->gcm_rtcp, MBEDTLS_GCM_ENCRYPT, (size_t)(len - 8), iv, 12, aad, 12,
                                  pkt + 8, pkt + 8, 16, pkt + len) != 0) return -1;
    put32(pkt + len + 16, 0x80000000u | index);
    return len + 20;
  }
  if (crypt(c->aes_rtcp, c->rtcp_salt, s->ssrc, index, pkt + 8, (size_t)(len - 8)) < 0) return -1;
  put32(pkt + len, 0x80000000u | index);          /* E: encrypted */
  if (tag_of(c->rtcp_auth, pkt, (size_t)len + 4, NULL, pkt + len + 4) < 0) return -1;
  return len + SRTCP_TRAILER;
}

int srtcp_unprotect(struct srtp_ctx * c, uint8_t * pkt, int len)
{
  int n = len - 4 - c->tag;
  uint32_t e_index, index;
  uint8_t tag[SRTP_TAG];
  struct srtp_stream * s;
  if (n < 8 || (pkt[0] >> 6) != 2) return -1;
  if (!(s = stream_of(c, be32(pkt + 4), 0))) return -1;
  e_index = be32(c->gcm_rtcp ? pkt + len - 4 : pkt + n);
  index = e_index & 0x7FFFFFFF;
  if (s->rtcp_seen && index <= s->rtcp_index) {
    uint32_t back = s->rtcp_index - index;
    if (back >= 64 || (s->rtcp_window >> back & 1)) return -1;
  }
  if (c->gcm_rtcp) {
    /* (encrypted: the header and E with the index the AAD; not: all of
       it the AAD, nothing encrypted) */
    uint8_t iv[12], aad[1500 + 4], * eix = pkt + len - 4;
    int enc = (e_index & 0x80000000u) != 0, alen = enc ? 8 : n;
    if (alen + 4 > (int)sizeof aad) return -1;
    gcm_iv(iv, c->rtcp_salt, s->ssrc, 0, 0);
    iv[8] ^= index >> 24; iv[9] ^= index >> 16; iv[10] ^= index >> 8; iv[11] ^= index;
    memcpy(aad, pkt, (size_t)alen);
    memcpy(aad + alen, eix, 4);
    if (mbedtls_gcm_auth_decrypt(c->gcm_rtcp, enc ? (size_t)(n - 8) : 0, iv, 12, aad, (size_t)alen + 4, pkt + n, 16,
                                 pkt + 8, pkt + 8) != 0) return -1;
  } else {
    if (tag_of(c->rtcp_auth, pkt, (size_t)n + 4, NULL, tag) < 0 || !same(tag, pkt + n + 4, SRTP_TAG)) return -1;
    if ((e_index & 0x80000000u) && crypt(c->aes_rtcp, c->rtcp_salt, s->ssrc, index, pkt + 8, (size_t)(n - 8)) < 0) return -1;
  }
  if (!s->rtcp_seen || index > s->rtcp_index) {
    uint32_t ahead = s->rtcp_seen ? index - s->rtcp_index : 64;
    s->rtcp_window = ahead >= 64 ? 1 : (s->rtcp_window << ahead | 1);
    s->rtcp_index = index;
    s->rtcp_seen = 1;
  } else s->rtcp_window |= 1ULL << (s->rtcp_index - index);
  kept(c, s);
  return n;
}
