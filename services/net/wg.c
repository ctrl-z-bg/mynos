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
 * WireGuard (mynos-o6qh, doc/decisions/wireguard.md), after its paper
 * (Donenfeld, "WireGuard: Next Generation Kernel Network Tunnel", the
 * revision of 2020-06-01) and the protocol page of wireguard.com: the
 * Noise IKpsk2 handshake, its keys, the transport messages and the
 * timers, in netd, as a second lwIP interface, wg0. An IP packet lwIP
 * routes to wg0 (an address in a peer's AllowedIPs: wg_route) is
 * encrypted for that peer and sent to its endpoint in a UDP datagram;
 * a datagram that comes to wg0's port is decrypted, checked (its source
 * must be one of the sender's AllowedIPs) and given to lwIP as received
 * by wg0.
 *
 * The cryptography: X25519 and ChaCha20-Poly1305 are mbedTLS's (already
 * in netd for TLS), BLAKE2s our own (blake2s.c), XChaCha20-Poly1305 (the
 * cookies) HChaCha20 here over mbedTLS's ChaCha20-Poly1305.
 *
 * Not done (yet): sending cookies (a responder under load asks for them;
 * netd is never under such load, so it never asks, but it answers
 * them), IPv6, more than MAXPEERS peers.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <ctype.h>
#include <strings.h>
#include <mynos.h>

#include "lwip/netif.h"
#include "lwip/udp.h"
#include "lwip/pbuf.h"
#include "lwip/ip4.h"
#include "lwip/ip_addr.h"
#include "lwip/sys.h"
#include "lwip/prot/ip4.h"

#include "mbedtls/chachapoly.h"
#include "mbedtls/platform_util.h"
#include "psa/crypto.h"

#include "blake2s.h"
#include "wg.h"
#include "wg_hook.h"

#define KEY        32
#define MAXPEERS   16
#define MAXALLOWED 8
#define MAXSTAGED  16          /* packets waiting for a handshake, per peer */
#define MAXINBOUND 64          /* packets decrypted, waiting for lwIP */
#define WG_MTU     1420        /* Linux's default: 1500 less IPv6 and UDP */

/* the paper's constants (section 6.4), in ms and messages */
#define REKEY_AFTER_MESSAGES  (1ULL << 60)
#define REJECT_AFTER_MESSAGES (UINT64_MAX - (1ULL << 13))
#define REKEY_AFTER_TIME      120000
#define REJECT_AFTER_TIME     180000
#define REKEY_ATTEMPT_TIME    90000
#define REKEY_TIMEOUT         5000
#define KEEPALIVE_TIMEOUT     10000
#define COOKIE_LIFE           120000

/* the messages */
#define MSG_INITIATION 1
#define MSG_RESPONSE   2
#define MSG_COOKIE     3
#define MSG_DATA       4
#define INITIATION_SIZE 148
#define RESPONSE_SIZE   92
#define COOKIE_SIZE     64
#define DATA_HEADER     16
#define TAG             16

/* the replay window (RFC 6479, as Linux's): 2048 bits, of which 64 are
   the slack of the word being filled */
#define WINDOW_WORDS 32
#define WINDOW_SIZE  (WINDOW_WORDS * 64 - 64)

static const char CONSTRUCTION[] = "Noise_IKpsk2_25519_ChaChaPoly_BLAKE2s";
static const char IDENTIFIER[] = "WireGuard v1 zx2c4 Jason@zx2c4.com";
static const char LABEL_MAC1[] = "mac1----";
static const char LABEL_COOKIE[] = "cookie--";

struct keypair {
  int valid;
  int initiator;               /* we sent the initiation */
  uint32_t local, remote;      /* the receiver indices: ours, the peer's */
  mbedtls_chachapoly_context send, recv;
  uint64_t send_counter;
  uint64_t recv_counter;       /* the highest counter seen, plus 1 */
  uint64_t window[WINDOW_WORDS];
  u32_t created;
  int rekey_asked;             /* a handshake already asked for on receiving */
};

enum { HS_NONE, HS_SENT };

struct peer {
  int used;
  uint8_t pub[KEY], psk[KEY];
  uint8_t ss[KEY];             /* DH(our static, its static): fixed */
  uint8_t mac1_key[KEY], cookie_key[KEY];
  ip_addr_t endpoint;
  u16_t port;                  /* 0: no endpoint known yet */
  struct { u32_t net, mask; int bits; } allowed[MAXALLOWED];
  int nallowed;
  int keepalive;               /* PersistentKeepalive, s (0: off) */
  /* the handshake we started */
  int hs_state;
  uint32_t hs_local;
  uint8_t hs_chain[KEY], hs_hash[KEY], hs_eph[KEY];
  u32_t hs_first, hs_sent;     /* the first attempt, the last one */
  uint8_t last_mac1[16];       /* of the last initiation sent (cookies) */
  uint8_t cookie[16];
  int has_cookie;
  u32_t cookie_at;
  /* the sessions */
  struct keypair cur, prev, next;
  uint8_t last_ts[12];         /* the newest initiation's timestamp */
  struct pbuf * staged[MAXSTAGED];
  int nstaged;
  u32_t last_sent, last_recv;
  int want_keepalive;          /* data came, nothing sent since */
  u32_t want_handshake_at;     /* data sent, nothing came: rekey then (0: no) */
  time_t last_handshake;       /* wall clock, for wg_show */
  unsigned long long rx, tx;
  int logged;                  /* its first handshake told the log */
};

static int up;
struct if_counts wg_counts;
static uint8_t priv[KEY], pub[KEY];
static uint8_t mac1_key[KEY];  /* HASH(LABEL_MAC1 || our public key) */
static uint8_t init_chain[KEY], init_hash[KEY];   /* HASH(CONSTRUCTION), its mix */
static uint8_t resp_hash[KEY]; /* init_hash mixed with our public key */
static int listen_port, mtu = WG_MTU;
static ip4_addr_t address, netmask;
static int bits;
static struct peer peers[MAXPEERS];
static struct udp_pcb * pcb;
static struct netif wgif;
static struct pbuf * inbound[MAXINBOUND];
static int ninbound;

/* ---------------------------------------------------------------- the primitives */

static void hash2(uint8_t out[KEY], const void * a, size_t alen, const void * b, size_t blen) {
  blake2s_state s;
  blake2s_init(&s, KEY, NULL, 0);
  blake2s_update(&s, a, alen);
  blake2s_update(&s, b, blen);
  blake2s_final(&s, out);
}

static void mix_hash(uint8_t h[KEY], const void * data, size_t len) {
  hash2(h, h, KEY, data, len);
}

/* HMAC-BLAKE2s (RFC 2104 over BLAKE2s, a 64-byte block) */
static void hmac(uint8_t out[KEY], const uint8_t * key, size_t keylen,
                 const void * in, size_t inlen) {
  uint8_t k[BLAKE2S_BLOCKBYTES], pad[BLAKE2S_BLOCKBYTES], inner[KEY];
  blake2s_state s;
  int i;
  memset(k, 0, sizeof k);
  if (keylen > BLAKE2S_BLOCKBYTES) blake2s(k, KEY, key, keylen, NULL, 0);
  else memcpy(k, key, keylen);
  for (i = 0; i < BLAKE2S_BLOCKBYTES; i++) pad[i] = k[i] ^ 0x36;
  blake2s_init(&s, KEY, NULL, 0);
  blake2s_update(&s, pad, sizeof pad);
  blake2s_update(&s, in, inlen);
  blake2s_final(&s, inner);
  for (i = 0; i < BLAKE2S_BLOCKBYTES; i++) pad[i] = k[i] ^ 0x5c;
  blake2s_init(&s, KEY, NULL, 0);
  blake2s_update(&s, pad, sizeof pad);
  blake2s_update(&s, inner, KEY);
  blake2s_final(&s, out);
  mbedtls_platform_zeroize(k, sizeof k);
  mbedtls_platform_zeroize(inner, sizeof inner);
}

/* the paper's KDF_n: up to three keys from the chaining key and an input */
static void kdf(uint8_t * t1, uint8_t * t2, uint8_t * t3,
                const uint8_t chain[KEY], const void * in, size_t inlen) {
  uint8_t t0[KEY], buf[KEY + 1], out[KEY];
  hmac(t0, chain, KEY, in, inlen);
  buf[0] = 1;
  hmac(out, t0, KEY, buf, 1);
  if (t1) memcpy(t1, out, KEY);
  if (t2 || t3) {
    memcpy(buf, out, KEY);
    buf[KEY] = 2;
    hmac(out, t0, KEY, buf, KEY + 1);
    if (t2) memcpy(t2, out, KEY);
  }
  if (t3) {
    memcpy(buf, out, KEY);
    buf[KEY] = 3;
    hmac(out, t0, KEY, buf, KEY + 1);
    memcpy(t3, out, KEY);
  }
  mbedtls_platform_zeroize(t0, sizeof t0);
  mbedtls_platform_zeroize(buf, sizeof buf);
  mbedtls_platform_zeroize(out, sizeof out);
}

/* ChaCha20-Poly1305 (RFC 8439) with the 64-bit counter as its nonce */
static void nonce_of(uint8_t nonce[12], uint64_t counter) {
  int i;
  memset(nonce, 0, 4);
  for (i = 0; i < 8; i++) nonce[4 + i] = (uint8_t)(counter >> (8 * i));
}

static void aead_encrypt(uint8_t * out, const uint8_t key[KEY], uint64_t counter,
                         const void * plain, size_t len, const void * ad, size_t adlen) {
  mbedtls_chachapoly_context c;
  uint8_t nonce[12];
  nonce_of(nonce, counter);
  mbedtls_chachapoly_init(&c);
  mbedtls_chachapoly_setkey(&c, key);
  mbedtls_chachapoly_encrypt_and_tag(&c, len, nonce, ad, adlen, plain, out, out + len);
  mbedtls_chachapoly_free(&c);
}

/* 0 if the tag is right: out has len - TAG bytes */
static int aead_decrypt(uint8_t * out, const uint8_t key[KEY], uint64_t counter,
                        const uint8_t * cipher, size_t len, const void * ad, size_t adlen) {
  mbedtls_chachapoly_context c;
  uint8_t nonce[12];
  int r;
  if (len < TAG) return -1;
  nonce_of(nonce, counter);
  mbedtls_chachapoly_init(&c);
  mbedtls_chachapoly_setkey(&c, key);
  r = mbedtls_chachapoly_auth_decrypt(&c, len - TAG, nonce, ad, adlen,
                                      cipher + len - TAG, cipher, out);
  mbedtls_chachapoly_free(&c);
  return r ? -1 : 0;
}

/* HChaCha20 (draft-irtf-cfrg-xchacha, 2.2): the subkey of XChaCha20 */
#define ROTL(x, n) (((x) << (n)) | ((x) >> (32 - (n))))
#define QR(a, b, c, d) (a += b, d ^= a, d = ROTL(d, 16), c += d, b ^= c, b = ROTL(b, 12), \
                        a += b, d ^= a, d = ROTL(d, 8), c += d, b ^= c, b = ROTL(b, 7))
static uint32_t le32(const uint8_t * p) {
  return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}
static void put_le32(uint8_t * p, uint32_t v) {
  p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}
static void hchacha20(uint8_t out[KEY], const uint8_t key[KEY], const uint8_t nonce[16]) {
  uint32_t x[16];
  int i;
  x[0] = 0x61707865; x[1] = 0x3320646e; x[2] = 0x79622d32; x[3] = 0x6b206574;
  for (i = 0; i < 8; i++) x[4 + i] = le32(key + 4 * i);
  for (i = 0; i < 4; i++) x[12 + i] = le32(nonce + 4 * i);
  for (i = 0; i < 10; i++) {
    QR(x[0], x[4], x[8], x[12]); QR(x[1], x[5], x[9], x[13]);
    QR(x[2], x[6], x[10], x[14]); QR(x[3], x[7], x[11], x[15]);
    QR(x[0], x[5], x[10], x[15]); QR(x[1], x[6], x[11], x[12]);
    QR(x[2], x[7], x[8], x[13]); QR(x[3], x[4], x[9], x[14]);
  }
  for (i = 0; i < 4; i++) { put_le32(out + 4 * i, x[i]); put_le32(out + 16 + 4 * i, x[12 + i]); }
}

/* XChaCha20-Poly1305: a 24-byte nonce */
static int xaead_decrypt(uint8_t * out, const uint8_t key[KEY], const uint8_t nonce[24],
                         const uint8_t * cipher, size_t len, const void * ad, size_t adlen) {
  mbedtls_chachapoly_context c;
  uint8_t sub[KEY], n12[12];
  int r;
  if (len < TAG) return -1;
  hchacha20(sub, key, nonce);
  memset(n12, 0, 4);
  memcpy(n12 + 4, nonce + 16, 8);
  mbedtls_chachapoly_init(&c);
  mbedtls_chachapoly_setkey(&c, sub);
  r = mbedtls_chachapoly_auth_decrypt(&c, len - TAG, n12, ad, adlen,
                                      cipher + len - TAG, cipher, out);
  mbedtls_chachapoly_free(&c);
  mbedtls_platform_zeroize(sub, sizeof sub);
  return r ? -1 : 0;
}

/* X25519 (RFC 7748) through PSA: 0, or -1 (a bad point, an all-zero
   result) */
static psa_key_id_t import_private(const uint8_t key[KEY]) {
  psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT;
  psa_key_id_t id = 0;
  psa_set_key_type(&a, PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_MONTGOMERY));
  psa_set_key_bits(&a, 255);
  psa_set_key_usage_flags(&a, PSA_KEY_USAGE_DERIVE);
  psa_set_key_algorithm(&a, PSA_ALG_ECDH);
  if (psa_import_key(&a, key, KEY, &id) != PSA_SUCCESS) return 0;
  return id;
}

static int dh(uint8_t out[KEY], const uint8_t secret[KEY], const uint8_t public[KEY]) {
  psa_key_id_t id = import_private(secret);
  size_t n = 0;
  uint8_t zero[KEY];
  psa_status_t s;
  if (!id) return -1;
  s = psa_raw_key_agreement(PSA_ALG_ECDH, id, public, KEY, out, KEY, &n);
  psa_destroy_key(id);
  memset(zero, 0, KEY);
  if (s != PSA_SUCCESS || n != KEY || !memcmp(out, zero, KEY)) return -1;
  return 0;
}

static int public_of(uint8_t out[KEY], const uint8_t secret[KEY]) {
  psa_key_id_t id = import_private(secret);
  size_t n = 0;
  psa_status_t s;
  if (!id) return -1;
  s = psa_export_public_key(id, out, KEY, &n);
  psa_destroy_key(id);
  return s == PSA_SUCCESS && n == KEY ? 0 : -1;
}

/* a new key pair (the ephemeral one of a handshake) */
static int generate(uint8_t secret[KEY], uint8_t public[KEY]) {
  if (psa_generate_random(secret, KEY) != PSA_SUCCESS) return -1;
  secret[0] &= 248;            /* clamped, as RFC 7748 does on use */
  secret[31] = (secret[31] & 127) | 64;
  return public_of(public, secret);
}

static uint32_t random32(void) {
  uint32_t v = 0;
  psa_generate_random((uint8_t *)&v, sizeof v);
  return v;
}

/* TAI64N, its nanoseconds rounded down as Linux's are (2^24 ns: no
   timing to read in them) */
static void tai64n(uint8_t out[12]) {
  struct timespec t;
  uint64_t s;
  uint32_t ns;
  int i;
  clock_gettime(CLOCK_REALTIME, &t);
  s = 0x400000000000000aULL + (uint64_t)t.tv_sec;
  ns = (uint32_t)t.tv_nsec & ~((1u << 24) - 1);
  for (i = 0; i < 8; i++) out[i] = (uint8_t)(s >> (56 - 8 * i));
  for (i = 0; i < 4; i++) out[8 + i] = (uint8_t)(ns >> (24 - 8 * i));
}

/* ---------------------------------------------------------------- base64 */

static const char b64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static void base64_key(char out[45], const uint8_t key[KEY]) {
  int i, o = 0;
  for (i = 0; i < 30; i += 3) {
    uint32_t v = (uint32_t)key[i] << 16 | (uint32_t)key[i + 1] << 8 | key[i + 2];
    out[o++] = b64[v >> 18]; out[o++] = b64[(v >> 12) & 63];
    out[o++] = b64[(v >> 6) & 63]; out[o++] = b64[v & 63];
  }
  {
    uint32_t v = (uint32_t)key[30] << 16 | (uint32_t)key[31] << 8;
    out[o++] = b64[v >> 18]; out[o++] = b64[(v >> 12) & 63];
    out[o++] = b64[(v >> 6) & 63]; out[o++] = '=';
  }
  out[o] = 0;
}

/* a key as wg writes it: 44 characters, the last '=' */
static int parse_key(uint8_t key[KEY], const char * s) {
  uint8_t buf[33];
  int i, o = 0;
  if (strlen(s) != 44 || s[43] != '=') return -1;
  for (i = 0; i < 44; i += 4) {
    uint32_t v = 0;
    int j;
    for (j = 0; j < 4; j++) {
      const char * p = s[i + j] == '=' ? b64 : strchr(b64, s[i + j]);
      if (p == NULL || s[i + j] == 0) return -1;
      v = v << 6 | (uint32_t)(p - b64);
    }
    buf[o++] = (uint8_t)(v >> 16);
    buf[o++] = (uint8_t)(v >> 8);
    if (o < 33) buf[o++] = (uint8_t)v;
  }
  memcpy(key, buf, KEY);
  mbedtls_platform_zeroize(buf, sizeof buf);
  return 0;
}

/* ---------------------------------------------------------------- the peers */

static int allows(struct peer * p, u32_t a, int * len) {
  int i, best = -1;
  for (i = 0; i < p->nallowed; i++)
    if ((a & p->allowed[i].mask) == p->allowed[i].net && p->allowed[i].bits > best)
      best = p->allowed[i].bits;
  if (len) *len = best;
  return best >= 0;
}

/* the peer that owns an address: the longest prefix */
static struct peer * peer_for(u32_t a) {
  struct peer * found = NULL;
  int i, best = -1, len;
  for (i = 0; i < MAXPEERS; i++)
    if (peers[i].used && allows(&peers[i], a, &len) && len > best) {
      best = len;
      found = &peers[i];
    }
  return found;
}

static int index_used(uint32_t v) {
  int i;
  for (i = 0; i < MAXPEERS; i++) {
    struct peer * p = &peers[i];
    if (!p->used) continue;
    if ((p->hs_state == HS_SENT && p->hs_local == v) ||
        (p->cur.valid && p->cur.local == v) || (p->prev.valid && p->prev.local == v) ||
        (p->next.valid && p->next.local == v))
      return 1;
  }
  return 0;
}

static uint32_t new_index(void) {
  uint32_t v;
  do v = random32(); while (v == 0 || index_used(v));
  return v;
}

static void keypair_clear(struct keypair * k) {
  if (k->valid) {
    mbedtls_chachapoly_free(&k->send);
    mbedtls_chachapoly_free(&k->recv);
  }
  mbedtls_platform_zeroize(k, sizeof *k);
}

/* the session of a handshake that ended: from its chaining key */
static void keypair_make(struct keypair * k, const uint8_t chain[KEY], int initiator,
                         uint32_t local, uint32_t remote) {
  uint8_t a[KEY], b[KEY];
  kdf(a, b, NULL, chain, NULL, 0);
  keypair_clear(k);
  mbedtls_chachapoly_init(&k->send);
  mbedtls_chachapoly_init(&k->recv);
  mbedtls_chachapoly_setkey(&k->send, initiator ? a : b);
  mbedtls_chachapoly_setkey(&k->recv, initiator ? b : a);
  k->valid = 1;
  k->initiator = initiator;
  k->local = local;
  k->remote = remote;
  k->created = sys_now();
  mbedtls_platform_zeroize(a, sizeof a);
  mbedtls_platform_zeroize(b, sizeof b);
}

/* a keypair is moved, not copied: its contexts go with it */
static void keypair_move(struct keypair * to, struct keypair * from) {
  keypair_clear(to);
  memcpy(to, from, sizeof *to);
  memset(from, 0, sizeof *from);
}

static int usable(struct keypair * k) {
  return k->valid && sys_now() - k->created < REJECT_AFTER_TIME &&
         k->send_counter < REJECT_AFTER_MESSAGES;
}

/* the replay window: 1 if the counter is new (it is then marked) */
static int counter_fresh(struct keypair * k, uint64_t c) {
  uint64_t index, current, top, i;
  if (k->recv_counter >= REJECT_AFTER_MESSAGES || c >= REJECT_AFTER_MESSAGES) return 0;
  c++;
  if (c + WINDOW_SIZE < k->recv_counter) return 0;
  index = c >> 6;
  if (c > k->recv_counter) {
    current = k->recv_counter >> 6;
    top = index - current < WINDOW_WORDS ? index - current : WINDOW_WORDS;
    for (i = 1; i <= top; i++) k->window[(current + i) & (WINDOW_WORDS - 1)] = 0;
    k->recv_counter = c;
  }
  index &= WINDOW_WORDS - 1;
  if (k->window[index] & (1ULL << (c & 63))) return 0;
  k->window[index] |= 1ULL << (c & 63);
  return 1;
}

/* ---------------------------------------------------------------- sending */

static void send_datagram(struct peer * p, const uint8_t * msg, size_t len) {
  struct pbuf * b;
  if (!p->port || pcb == NULL) return;
  b = pbuf_alloc(PBUF_TRANSPORT, (u16_t)len, PBUF_RAM);
  if (b == NULL) return;
  memcpy(b->payload, msg, len);
  if (udp_sendto(pcb, b, &p->endpoint, p->port) == ERR_OK) p->tx += len;
  pbuf_free(b);
  p->last_sent = sys_now();
  p->want_keepalive = 0;
}

static void macs(struct peer * p, uint8_t * msg, size_t len) {
  /* mac1 over the message before it, mac2 over both (a cookie's) */
  blake2s(msg + len - 32, 16, msg, len - 32, p->mac1_key, KEY);
  memcpy(p->last_mac1, msg + len - 32, 16);
  if (p->has_cookie && sys_now() - p->cookie_at < COOKIE_LIFE)
    blake2s(msg + len - 16, 16, msg, len - 16, p->cookie, 16);
  else
    memset(msg + len - 16, 0, 16);
}

/* the handshake's first message (the paper's 5.4.2) */
static void send_initiation(struct peer * p) {
  uint8_t msg[INITIATION_SIZE], eph_pub[KEY], k[KEY], shared[KEY], ts[12];
  u32_t now = sys_now();
  if (!p->port) return;        /* where to? the peer will come to us */
  memset(msg, 0, sizeof msg);
  if (p->hs_state != HS_SENT) p->hs_first = now;
  p->hs_state = HS_NONE;
  memcpy(p->hs_chain, init_chain, KEY);
  hash2(p->hs_hash, init_hash, KEY, p->pub, KEY);
  if (generate(p->hs_eph, eph_pub) < 0) return;
  p->hs_local = new_index();
  msg[0] = MSG_INITIATION;
  put_le32(msg + 4, p->hs_local);
  memcpy(msg + 8, eph_pub, KEY);
  kdf(p->hs_chain, NULL, NULL, p->hs_chain, eph_pub, KEY);
  mix_hash(p->hs_hash, eph_pub, KEY);
  if (dh(shared, p->hs_eph, p->pub) < 0) return;
  kdf(p->hs_chain, k, NULL, p->hs_chain, shared, KEY);
  aead_encrypt(msg + 40, k, 0, pub, KEY, p->hs_hash, KEY);
  mix_hash(p->hs_hash, msg + 40, KEY + TAG);
  kdf(p->hs_chain, k, NULL, p->hs_chain, p->ss, KEY);
  tai64n(ts);
  aead_encrypt(msg + 88, k, 0, ts, 12, p->hs_hash, KEY);
  mix_hash(p->hs_hash, msg + 88, 12 + TAG);
  macs(p, msg, INITIATION_SIZE);
  p->hs_state = HS_SENT;
  p->hs_sent = now;
  send_datagram(p, msg, INITIATION_SIZE);
  mbedtls_platform_zeroize(k, sizeof k);
  mbedtls_platform_zeroize(shared, sizeof shared);
}

/* a handshake is wanted: started unless one is under way */
static void want_handshake(struct peer * p) {
  if (p->hs_state == HS_SENT && sys_now() - p->hs_sent < REKEY_TIMEOUT) return;
  send_initiation(p);
}

/* an IP packet (or none: a keepalive) in a transport message */
static void send_data(struct peer * p, struct pbuf * packet) {
  struct keypair * k = &p->cur;
  size_t len = packet ? packet->tot_len : 0, padded;
  uint8_t * msg, nonce[12];
  if (!usable(k)) {
    if (packet && p->nstaged < MAXSTAGED) {
      pbuf_ref(packet);
      p->staged[p->nstaged++] = packet;
    }
    want_handshake(p);
    return;
  }
  padded = (len + 15) & ~(size_t)15;
  if (padded > (size_t)mtu) padded = len > (size_t)mtu ? len : (size_t)mtu;
  msg = calloc(1, DATA_HEADER + padded + TAG);
  if (msg == NULL) return;
  if (packet) pbuf_copy_partial(packet, msg + DATA_HEADER, (u16_t)len, 0);
  msg[0] = MSG_DATA;
  put_le32(msg + 4, k->remote);
  {
    int i;
    for (i = 0; i < 8; i++) msg[8 + i] = (uint8_t)(k->send_counter >> (8 * i));
  }
  nonce_of(nonce, k->send_counter);
  k->send_counter++;
  mbedtls_chachapoly_encrypt_and_tag(&k->send, padded, nonce, NULL, 0,
                                     msg + DATA_HEADER, msg + DATA_HEADER,
                                     msg + DATA_HEADER + padded);
  send_datagram(p, msg, DATA_HEADER + padded + TAG);
  free(msg);
  if (packet && !p->want_handshake_at)
    p->want_handshake_at = sys_now() + KEEPALIVE_TIMEOUT + REKEY_TIMEOUT;
  /* fresh keys before these are old (the initiator's duty) */
  if (k->send_counter > REKEY_AFTER_MESSAGES ||
      (k->initiator && sys_now() - k->created > REKEY_AFTER_TIME))
    want_handshake(p);
}

static void send_staged(struct peer * p) {
  int i, n = p->nstaged;
  if (!usable(&p->cur)) return;
  p->nstaged = 0;
  for (i = 0; i < n; i++) {
    send_data(p, p->staged[i]);
    pbuf_free(p->staged[i]);
  }
}

static void drop_staged(struct peer * p) {
  int i;
  for (i = 0; i < p->nstaged; i++) pbuf_free(p->staged[i]);
  p->nstaged = 0;
}

/* lwIP's output for wg0 */
void wg_address(unsigned int * address, unsigned int * netmask, int * m) {
  *address = ip4_addr_get_u32(netif_ip4_addr(&wgif));
  *netmask = ip4_addr_get_u32(netif_ip4_netmask(&wgif));
  *m = wgif.mtu;
}

static err_t wg_output(struct netif * n, struct pbuf * packet, const ip4_addr_t * dest) {
  wg_counts.tx_bytes += packet->tot_len;
  wg_counts.tx_packets++;
  struct peer * p = peer_for(ip4_addr_get_u32(dest));
  (void)n;
  if (p == NULL) return ERR_RTE;
  send_data(p, packet);
  return ERR_OK;
}

/* ---------------------------------------------------------------- receiving */

static void handshake_done(struct peer * p) {
  p->last_handshake = time(NULL);
  if (!p->logged) {
    char k[45];
    base64_key(k, p->pub);
    mynos_log("netd: wg0: a session with %s (%s:%d)\n", k,
              ipaddr_ntoa(&p->endpoint), p->port);
    p->logged = 1;
  }
}

static void learn_endpoint(struct peer * p, const ip_addr_t * addr, u16_t port) {
  ip_addr_copy(p->endpoint, *addr);
  p->port = port;
}

/* the paper's 5.4.2, on the responder's side, and 5.4.3, its answer */
static void on_initiation(const uint8_t * msg, const ip_addr_t * addr, u16_t port) {
  uint8_t chain[KEY], h[KEY], k[KEY], shared[KEY], peer_pub[KEY], ts[12];
  uint8_t eph[KEY], eph_pub[KEY], t[KEY], mac[16], resp[RESPONSE_SIZE];
  struct peer * p = NULL;
  uint32_t sender = le32(msg + 4), local;
  int i;
  blake2s(mac, 16, msg, INITIATION_SIZE - 32, mac1_key, KEY);
  if (memcmp(mac, msg + INITIATION_SIZE - 32, 16)) return;
  memcpy(chain, init_chain, KEY);
  memcpy(h, resp_hash, KEY);
  kdf(chain, NULL, NULL, chain, msg + 8, KEY);
  mix_hash(h, msg + 8, KEY);
  if (dh(shared, priv, msg + 8) < 0) goto out;
  kdf(chain, k, NULL, chain, shared, KEY);
  if (aead_decrypt(peer_pub, k, 0, msg + 40, KEY + TAG, h, KEY) < 0) goto out;
  mix_hash(h, msg + 40, KEY + TAG);
  for (i = 0; i < MAXPEERS; i++)
    if (peers[i].used && !memcmp(peers[i].pub, peer_pub, KEY)) { p = &peers[i]; break; }
  if (p == NULL) goto out;     /* not one of ours */
  kdf(chain, k, NULL, chain, p->ss, KEY);
  if (aead_decrypt(ts, k, 0, msg + 88, 12 + TAG, h, KEY) < 0) goto out;
  mix_hash(h, msg + 88, 12 + TAG);
  if (memcmp(ts, p->last_ts, 12) <= 0) goto out;   /* a replay, or an old one */
  memcpy(p->last_ts, ts, 12);

  /* the response */
  memset(resp, 0, sizeof resp);
  if (generate(eph, eph_pub) < 0) goto out;
  local = new_index();
  resp[0] = MSG_RESPONSE;
  put_le32(resp + 4, local);
  put_le32(resp + 8, sender);
  memcpy(resp + 12, eph_pub, KEY);
  kdf(chain, NULL, NULL, chain, eph_pub, KEY);
  mix_hash(h, eph_pub, KEY);
  if (dh(shared, eph, msg + 8) < 0) goto out;
  kdf(chain, NULL, NULL, chain, shared, KEY);
  if (dh(shared, eph, p->pub) < 0) goto out;
  kdf(chain, NULL, NULL, chain, shared, KEY);
  kdf(chain, t, k, chain, p->psk, KEY);
  mix_hash(h, t, KEY);
  aead_encrypt(resp + 44, k, 0, NULL, 0, h, KEY);
  mix_hash(h, resp + 44, TAG);
  learn_endpoint(p, addr, port);
  macs(p, resp, RESPONSE_SIZE);
  /* the new session waits in next until the initiator uses it */
  keypair_make(&p->next, chain, 0, local, sender);
  send_datagram(p, resp, RESPONSE_SIZE);
  handshake_done(p);
out:
  mbedtls_platform_zeroize(chain, sizeof chain);
  mbedtls_platform_zeroize(k, sizeof k);
  mbedtls_platform_zeroize(t, sizeof t);
  mbedtls_platform_zeroize(shared, sizeof shared);
  mbedtls_platform_zeroize(eph, sizeof eph);
}

/* the paper's 5.4.3, on the initiator's side */
static void on_response(const uint8_t * msg, const ip_addr_t * addr, u16_t port) {
  uint8_t chain[KEY], h[KEY], k[KEY], t[KEY], shared[KEY], mac[16], empty[1];
  uint32_t sender = le32(msg + 4), receiver = le32(msg + 8);
  struct peer * p = NULL;
  int i;
  blake2s(mac, 16, msg, RESPONSE_SIZE - 32, mac1_key, KEY);
  if (memcmp(mac, msg + RESPONSE_SIZE - 32, 16)) return;
  for (i = 0; i < MAXPEERS; i++)
    if (peers[i].used && peers[i].hs_state == HS_SENT && peers[i].hs_local == receiver) {
      p = &peers[i];
      break;
    }
  if (p == NULL) return;
  memcpy(chain, p->hs_chain, KEY);
  memcpy(h, p->hs_hash, KEY);
  kdf(chain, NULL, NULL, chain, msg + 12, KEY);
  mix_hash(h, msg + 12, KEY);
  if (dh(shared, p->hs_eph, msg + 12) < 0) goto out;
  kdf(chain, NULL, NULL, chain, shared, KEY);
  if (dh(shared, priv, msg + 12) < 0) goto out;
  kdf(chain, NULL, NULL, chain, shared, KEY);
  kdf(chain, t, k, chain, p->psk, KEY);
  mix_hash(h, t, KEY);
  if (aead_decrypt(empty, k, 0, msg + 44, TAG, h, KEY) < 0) goto out;
  /* ours: the old session kept a while for what is still on its way */
  p->hs_state = HS_NONE;
  mbedtls_platform_zeroize(p->hs_eph, KEY);
  keypair_move(&p->prev, &p->cur);
  keypair_clear(&p->next);
  keypair_make(&p->cur, chain, 1, receiver, sender);
  learn_endpoint(p, addr, port);
  handshake_done(p);
  p->last_recv = sys_now();
  p->want_handshake_at = 0;
  if (p->nstaged) send_staged(p);
  else send_data(p, NULL);     /* the responder learns the session works */
out:
  mbedtls_platform_zeroize(chain, sizeof chain);
  mbedtls_platform_zeroize(k, sizeof k);
  mbedtls_platform_zeroize(t, sizeof t);
  mbedtls_platform_zeroize(shared, sizeof shared);
}

/* a responder under load asks for a cookie (the paper's 5.4.7) */
static void on_cookie(const uint8_t * msg) {
  uint32_t receiver = le32(msg + 4);
  int i;
  for (i = 0; i < MAXPEERS; i++) {
    struct peer * p = &peers[i];
    uint8_t cookie[16];
    if (!p->used || p->hs_state != HS_SENT || p->hs_local != receiver) continue;
    if (xaead_decrypt(cookie, p->cookie_key, msg + 8, msg + 32, 16 + TAG,
                      p->last_mac1, 16) < 0)
      return;
    memcpy(p->cookie, cookie, 16);
    p->has_cookie = 1;
    p->cookie_at = sys_now();
    return;                    /* the next attempt carries its mac2 */
  }
}

static void on_data(struct pbuf * b, const ip_addr_t * addr, u16_t port) {
  uint8_t head[DATA_HEADER], nonce[12];
  uint32_t receiver;
  uint64_t counter = 0;
  struct peer * p = NULL;
  struct keypair * k = NULL;
  struct pbuf * packet;
  uint8_t * buf;
  size_t len = b->tot_len - DATA_HEADER - TAG;
  int i;
  pbuf_copy_partial(b, head, DATA_HEADER, 0);
  receiver = le32(head + 4);
  for (i = 7; i >= 0; i--) counter = counter << 8 | head[8 + i];
  for (i = 0; i < MAXPEERS && k == NULL; i++) {
    struct peer * q = &peers[i];
    if (!q->used) continue;
    if (q->cur.valid && q->cur.local == receiver) k = &q->cur;
    else if (q->prev.valid && q->prev.local == receiver) k = &q->prev;
    else if (q->next.valid && q->next.local == receiver) k = &q->next;
    if (k) p = q;
  }
  if (k == NULL || sys_now() - k->created >= REJECT_AFTER_TIME) return;
  if ((buf = malloc(b->tot_len - DATA_HEADER)) == NULL) return;
  pbuf_copy_partial(b, buf, b->tot_len - DATA_HEADER, DATA_HEADER);
  nonce_of(nonce, counter);
  if (mbedtls_chachapoly_auth_decrypt(&k->recv, len, nonce, NULL, 0, buf + len, buf, buf) ||
      !counter_fresh(k, counter)) {
    free(buf);
    return;
  }
  p->rx += b->tot_len;
  p->last_recv = sys_now();
  p->want_handshake_at = 0;
  learn_endpoint(p, addr, port);
  if (k == &p->next) {         /* the initiator uses the new session: ours too */
    keypair_move(&p->prev, &p->cur);
    keypair_move(&p->cur, &p->next);
    k = &p->cur;
    send_staged(p);
  }
  /* the initiator renews keys that will soon be refused */
  if (k->initiator && !k->rekey_asked &&
      sys_now() - k->created > REJECT_AFTER_TIME - KEEPALIVE_TIMEOUT - REKEY_TIMEOUT) {
    k->rekey_asked = 1;
    want_handshake(p);
  }
  if (len == 0) { free(buf); return; }   /* a keepalive */
  p->want_keepalive = 1;
  /* an IPv4 packet whose source the peer owns */
  if (len < IP_HLEN || (buf[0] >> 4) != 4) { free(buf); return; }
  {
    size_t total = (size_t)buf[2] << 8 | buf[3];
    u32_t src;
    memcpy(&src, buf + 12, 4);
    if (total < IP_HLEN || total > len || !allows(p, src, NULL) || ninbound == MAXINBOUND) {
      free(buf);
      return;
    }
    packet = pbuf_alloc(PBUF_RAW, (u16_t)total, PBUF_RAM);
    if (packet) {
      memcpy(packet->payload, buf, total);
      inbound[ninbound++] = packet;
    }
  }
  free(buf);
}

static void on_udp(void * arg, struct udp_pcb * u, struct pbuf * b,
                   const ip_addr_t * addr, u16_t port) {
  uint8_t msg[INITIATION_SIZE];
  (void)arg; (void)u;
  if (b->tot_len >= 4) {
    pbuf_copy_partial(b, msg, 4, 0);
    if (msg[1] || msg[2] || msg[3]) ;            /* reserved: not ours */
    else if (msg[0] == MSG_INITIATION && b->tot_len == INITIATION_SIZE) {
      pbuf_copy_partial(b, msg, INITIATION_SIZE, 0);
      on_initiation(msg, addr, port);
    } else if (msg[0] == MSG_RESPONSE && b->tot_len == RESPONSE_SIZE) {
      pbuf_copy_partial(b, msg, RESPONSE_SIZE, 0);
      on_response(msg, addr, port);
    } else if (msg[0] == MSG_COOKIE && b->tot_len == COOKIE_SIZE) {
      pbuf_copy_partial(b, msg, COOKIE_SIZE, 0);
      on_cookie(msg);
    } else if (msg[0] == MSG_DATA && b->tot_len >= DATA_HEADER + TAG)
      on_data(b, addr, port);
  }
  pbuf_free(b);
}

/* ---------------------------------------------------------------- lwIP's side */

/* the addresses of wg0's peers go to wg0, but not those of the card's
   own network, nor the peers' endpoints (the tunnel's datagrams) */
struct netif * wg_route(const struct ip4_addr * src, const struct ip4_addr * dest) {
  u32_t a = ip4_addr_get_u32(dest);
  int i;
  (void)src;
  if (!up) return NULL;
  if (netif_default && netif_default != &wgif &&
      ip4_addr_net_eq(dest, netif_ip4_addr(netif_default), netif_ip4_netmask(netif_default)))
    return NULL;
  for (i = 0; i < MAXPEERS; i++)
    if (peers[i].used && peers[i].port && ip4_addr_get_u32(ip_2_ip4(&peers[i].endpoint)) == a)
      return NULL;
  return peer_for(a) ? &wgif : NULL;
}

static err_t wgif_setup(struct netif * n) {
  n->name[0] = 'w';
  n->name[1] = 'g';
  n->output = wg_output;
  n->mtu = (u16_t)mtu;
  n->flags = 0;                /* no ARP, no broadcast: point to point */
  return ERR_OK;
}

void wg_poll(void) {
  u32_t now = sys_now();
  int i;
  for (i = 0; i < ninbound; i++) {
    wg_counts.rx_bytes += inbound[i]->tot_len;
    wg_counts.rx_packets++;
    if (wgif.input(inbound[i], &wgif) != ERR_OK) pbuf_free(inbound[i]);
  }
  ninbound = 0;
  if (!up) return;
  for (i = 0; i < MAXPEERS; i++) {
    struct peer * p = &peers[i];
    if (!p->used) continue;
    /* no response: again, for REKEY_ATTEMPT_TIME, then the packets go */
    if (p->hs_state == HS_SENT && now - p->hs_sent >= REKEY_TIMEOUT + (random32() % 334)) {
      if (now - p->hs_first >= REKEY_ATTEMPT_TIME) {
        p->hs_state = HS_NONE;
        drop_staged(p);
      } else
        send_initiation(p);
    }
    /* data sent, nothing back for 15 s: a new handshake */
    if (p->want_handshake_at && (s32_t)(now - p->want_handshake_at) >= 0) {
      p->want_handshake_at = 0;
      want_handshake(p);
    }
    /* data came, nothing went back for 10 s: a keepalive says so */
    if (p->want_keepalive && usable(&p->cur) && now - p->last_recv >= KEEPALIVE_TIMEOUT)
      send_data(p, NULL);
    /* the peer is told we are here (a NAT keeps our way open) */
    if (p->keepalive && now - p->last_sent >= (u32_t)p->keepalive * 1000)
      send_data(p, NULL);
    /* keys unused for three times their life go (the paper's 6.3) */
    if (p->cur.valid && now - p->cur.created >= 3 * REJECT_AFTER_TIME) {
      keypair_clear(&p->cur);
      keypair_clear(&p->prev);
      keypair_clear(&p->next);
    }
  }
}

/* ---------------------------------------------------------------- configuration */

static void peer_clear(struct peer * p) {
  keypair_clear(&p->cur);
  keypair_clear(&p->prev);
  keypair_clear(&p->next);
  drop_staged(p);
  mbedtls_platform_zeroize(p, sizeof *p);
}

void wg_down(void) {
  int i;
  if (up) {
    netif_set_down(&wgif);
    netif_remove(&wgif);
  }
  if (pcb) { udp_remove(pcb); pcb = NULL; }
  for (i = 0; i < ninbound; i++) pbuf_free(inbound[i]);
  ninbound = 0;
  for (i = 0; i < MAXPEERS; i++) peer_clear(&peers[i]);
  mbedtls_platform_zeroize(priv, sizeof priv);
  up = 0;
}

/* ADDRESS/BITS */
static int parse_prefix(const char * s, u32_t * net, u32_t * mask, int * len) {
  char a[32];
  const char * slash = strchr(s, '/');
  ip4_addr_t ip;
  size_t n = slash ? (size_t)(slash - s) : strlen(s);
  int b = slash ? atoi(slash + 1) : 32;
  if (n >= sizeof a || b < 0 || b > 32) return -1;
  if (slash && (!slash[1] || strspn(slash + 1, "0123456789") != strlen(slash + 1))) return -1;
  memcpy(a, s, n);
  a[n] = 0;
  if (!ip4addr_aton(a, &ip)) return -1;
  *mask = b ? lwip_htonl(0xFFFFFFFFu << (32 - b)) : 0;
  *net = ip4_addr_get_u32(&ip);
  *len = b;
  return 0;
}

static char * trim(char * s) {
  char * e;
  while (isspace((unsigned char)*s)) s++;
  e = s + strlen(s);
  while (e > s && isspace((unsigned char)e[-1])) *--e = 0;
  return s;
}

const char * wg_set(const char * text, size_t len) {
  static char err[160];
  char * copy, * line, * save;
  int section = 0, lineno = 0, has_key = 0, has_address = 0, port = 0, m = WG_MTU, i;
  uint8_t key[KEY], npriv[KEY];
  struct peer * nw = calloc(MAXPEERS, sizeof *nw);
  int npeers = 0;
  u32_t addr = 0, mask = 0;
  int abits = 0;
  if (nw == NULL || (copy = malloc(len + 1)) == NULL) { free(nw); return "out of memory"; }
  memcpy(copy, text, len);
  copy[len] = 0;
#define FAIL(...) do { snprintf(err, sizeof err, __VA_ARGS__); goto fail; } while (0)
  for (line = copy; line; line = save) {
    char * name, * value, * eq;
    struct peer * p = npeers ? &nw[npeers - 1] : NULL;
    save = strchr(line, '\n');
    if (save) *save++ = 0;
    lineno++;
    if ((eq = strchr(line, '#')) != NULL) *eq = 0;
    line = trim(line);
    if (!*line) continue;
    if (!strcasecmp(line, "[Interface]")) { section = 1; continue; }
    if (!strcasecmp(line, "[Peer]")) {
      if (npeers == MAXPEERS) FAIL("line %d: more than %d peers", lineno, MAXPEERS);
      npeers++;
      section = 2;
      continue;
    }
    if ((eq = strchr(line, '=')) == NULL) FAIL("line %d: not NAME = VALUE", lineno);
    *eq = 0;
    name = trim(line);
    value = trim(eq + 1);
    if (section == 0) FAIL("line %d: %s outside [Interface] or [Peer]", lineno, name);
    if (section == 1) {
      if (!strcasecmp(name, "PrivateKey")) {
        if (parse_key(npriv, value) < 0) FAIL("line %d: PrivateKey is not a key", lineno);
        has_key = 1;
      } else if (!strcasecmp(name, "ListenPort")) {
        port = atoi(value);
        if (port < 1 || port > 65535) FAIL("line %d: ListenPort out of 1-65535", lineno);
      } else if (!strcasecmp(name, "Address")) {
        char * tok, * s2;
        for (tok = strtok_r(value, ",", &s2); tok; tok = strtok_r(NULL, ",", &s2)) {
          tok = trim(tok);
          if (strchr(tok, ':')) continue;              /* IPv6: not yet */
          if (has_address || parse_prefix(tok, &addr, &mask, &abits) < 0 || abits == 0)
            FAIL("line %d: Address: one IPv4 address with its /BITS", lineno);
          has_address = 1;
        }
      } else if (!strcasecmp(name, "MTU")) {
        m = atoi(value);
        if (m < 576 || m > 1420) FAIL("line %d: MTU out of 576-1420", lineno);
      } else if (!strcasecmp(name, "DNS") || !strcasecmp(name, "Table") ||
                 !strcasecmp(name, "PreUp") || !strcasecmp(name, "PostUp") ||
                 !strcasecmp(name, "PreDown") || !strcasecmp(name, "PostDown") ||
                 !strcasecmp(name, "SaveConfig") || !strcasecmp(name, "FwMark"))
        ;                                              /* wg-quick's, Linux's */
      else FAIL("line %d: [Interface] has no %s", lineno, name);
    } else {
      if (!strcasecmp(name, "PublicKey")) {
        if (parse_key(p->pub, value) < 0) FAIL("line %d: PublicKey is not a key", lineno);
        p->used = 1;
      } else if (!strcasecmp(name, "PresharedKey")) {
        if (parse_key(p->psk, value) < 0) FAIL("line %d: PresharedKey is not a key", lineno);
      } else if (!strcasecmp(name, "Endpoint")) {
        char * colon = strrchr(value, ':');
        int pt;
        if (colon == NULL) FAIL("line %d: Endpoint is ADDRESS:PORT", lineno);
        *colon = 0;
        pt = atoi(colon + 1);
        if (pt < 1 || pt > 65535 || !ipaddr_aton(value, &p->endpoint))
          FAIL("line %d: Endpoint is ADDRESS:PORT (a name: wg up resolves it)", lineno);
        p->port = (u16_t)pt;
      } else if (!strcasecmp(name, "AllowedIPs")) {
        char * tok, * s2;
        for (tok = strtok_r(value, ",", &s2); tok; tok = strtok_r(NULL, ",", &s2)) {
          tok = trim(tok);
          if (strchr(tok, ':')) continue;              /* IPv6: not yet */
          if (p->nallowed == MAXALLOWED) FAIL("line %d: more than %d AllowedIPs", lineno, MAXALLOWED);
          if (parse_prefix(tok, &p->allowed[p->nallowed].net, &p->allowed[p->nallowed].mask,
                           &p->allowed[p->nallowed].bits) < 0)
            FAIL("line %d: AllowedIPs: %s is not ADDRESS/BITS", lineno, tok);
          p->allowed[p->nallowed].net &= p->allowed[p->nallowed].mask;
          p->nallowed++;
        }
      } else if (!strcasecmp(name, "PersistentKeepalive")) {
        p->keepalive = strcasecmp(value, "off") ? atoi(value) : 0;
        if (p->keepalive < 0 || p->keepalive > 65535)
          FAIL("line %d: PersistentKeepalive out of 0-65535", lineno);
      } else FAIL("line %d: [Peer] has no %s", lineno, name);
    }
  }
  if (!has_key) FAIL("no PrivateKey in [Interface]");
  if (!has_address) FAIL("no Address in [Interface] (as 10.77.0.2/24)");
  for (i = 0; i < npeers; i++)
    if (!nw[i].used) FAIL("peer %d has no PublicKey", i + 1);
  if (public_of(key, npriv) < 0) FAIL("PrivateKey: not a Curve25519 key");

  /* the old one goes, the new one comes */
  wg_down();
  memcpy(priv, npriv, KEY);
  memcpy(pub, key, KEY);
  hash2(mac1_key, LABEL_MAC1, 8, pub, KEY);
  blake2s(init_chain, KEY, CONSTRUCTION, strlen(CONSTRUCTION), NULL, 0);
  hash2(init_hash, init_chain, KEY, IDENTIFIER, strlen(IDENTIFIER));
  hash2(resp_hash, init_hash, KEY, pub, KEY);
  for (i = 0; i < npeers; i++) {
    struct peer * p = &peers[i];
    *p = nw[i];
    hash2(p->mac1_key, LABEL_MAC1, 8, p->pub, KEY);
    hash2(p->cookie_key, LABEL_COOKIE, 8, p->pub, KEY);
    if (dh(p->ss, priv, p->pub) < 0) {
      char k[45];
      base64_key(k, p->pub);
      snprintf(err, sizeof err, "peer %s: not a usable public key", k);
      wg_down();
      goto fail;
    }
  }
  mtu = m;
  ip4_addr_set_u32(&address, addr);
  ip4_addr_set_u32(&netmask, mask);
  bits = abits;
  pcb = udp_new();
  if (pcb == NULL || udp_bind(pcb, IP4_ADDR_ANY, (u16_t)port) != ERR_OK) {
    snprintf(err, sizeof err, "cannot listen on UDP port %d", port);
    wg_down();
    goto fail;
  }
  listen_port = pcb->local_port;
  udp_recv(pcb, on_udp, NULL);
  netif_add(&wgif, &address, &netmask, IP4_ADDR_ANY4, NULL, wgif_setup, ip4_input);
  netif_set_up(&wgif);
  netif_set_link_up(&wgif);
  up = 1;
  mynos_log("netd: wg0 up, %s/%d, UDP port %d, %d peer%s\n", ip4addr_ntoa(&address),
            bits, listen_port, npeers, npeers == 1 ? "" : "s");
  /* the peers with an endpoint and a keepalive are reached at once */
  for (i = 0; i < npeers; i++)
    if (peers[i].port && peers[i].keepalive) send_initiation(&peers[i]);
  mbedtls_platform_zeroize(npriv, sizeof npriv);
  mbedtls_platform_zeroize(nw, MAXPEERS * sizeof *nw);
  free(nw);
  mbedtls_platform_zeroize(copy, len + 1);
  free(copy);
  return NULL;
fail:
#undef FAIL
  mbedtls_platform_zeroize(npriv, sizeof npriv);
  mbedtls_platform_zeroize(nw, MAXPEERS * sizeof *nw);
  free(nw);
  mbedtls_platform_zeroize(copy, len + 1);
  free(copy);
  return err;
}

/* ---------------------------------------------------------------- wg show */

static void bytes(char * out, size_t n, unsigned long long b) {
  if (b < 1024) snprintf(out, n, "%llu B", b);
  else if (b < 1024 * 1024) snprintf(out, n, "%.2f KiB", b / 1024.0);
  else if (b < 1024ULL * 1024 * 1024) snprintf(out, n, "%.2f MiB", b / 1048576.0);
  else snprintf(out, n, "%.2f GiB", b / 1073741824.0);
}

int wg_is_up(void) { return up; }

char * wg_show(void) {
  size_t cap = 512 + MAXPEERS * (512 + MAXALLOWED * 24), o = 0;
  char * s = malloc(cap), k[45], rx[32], tx[32];
  int i, j;
  if (s == NULL) return NULL;
  s[0] = 0;
  if (!up) return s;
#define P(...) (o += (size_t)snprintf(s + o, cap - o, __VA_ARGS__))
  base64_key(k, pub);
  P("interface: wg0\n  public key: %s\n  listening port: %d\n  address: %s/%d\n",
    k, listen_port, ip4addr_ntoa(&address), bits);
  for (i = 0; i < MAXPEERS; i++) {
    struct peer * p = &peers[i];
    if (!p->used) continue;
    base64_key(k, p->pub);
    P("\npeer: %s\n", k);
    if (p->port) P("  endpoint: %s:%d\n", ipaddr_ntoa(&p->endpoint), p->port);
    P("  allowed ips: ");
    for (j = 0; j < p->nallowed; j++) {
      ip4_addr_t a;
      ip4_addr_set_u32(&a, p->allowed[j].net);
      P("%s%s/%d", j ? ", " : "", ip4addr_ntoa(&a), p->allowed[j].bits);
    }
    P("%s\n", p->nallowed ? "" : "(none)");
    if (p->last_handshake) {
      long ago = (long)(time(NULL) - p->last_handshake);
      P("  latest handshake: %ld second%s ago\n", ago, ago == 1 ? "" : "s");
    }
    bytes(rx, sizeof rx, p->rx);
    bytes(tx, sizeof tx, p->tx);
    P("  transfer: %s received, %s sent\n", rx, tx);
    if (p->keepalive) P("  persistent keepalive: every %d seconds\n", p->keepalive);
  }
#undef P
  return s;
}
