/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* dtls.c: DTLS-SRTP on mbedTLS (dtls.h) */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/time.h>
#include "mbedtls/ssl.h"
#include "mbedtls/entropy.h"
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/x509_crt.h"
#include "mbedtls/x509_csr.h"
#include "mbedtls/pk.h"
#include "mbedtls/ecp.h"
#include "mbedtls/sha256.h"
#include "mbedtls/error.h"
#include "dtls.h"
#include "srtp.h"

/* ---- randomness: one generator, seeded once ---- */

static mbedtls_entropy_context entropy;
static mbedtls_ctr_drbg_context drbg;
static int seeded;

static int seed(void)
{
  if (seeded) return 0;
  mbedtls_entropy_init(&entropy);
  mbedtls_ctr_drbg_init(&drbg);
  if (mbedtls_ctr_drbg_seed(&drbg, mbedtls_entropy_func, &entropy, (const unsigned char *)"rtcd", 4) != 0) return -1;
  seeded = 1;
  return 0;
}

int dtls_random(void * buf, int n)
{
  if (seed() < 0) return -1;
  return mbedtls_ctr_drbg_random(&drbg, buf, (size_t)n) == 0 ? 0 : -1;
}

/* ---- the certificate ---- */

struct dtls_cert {
  mbedtls_pk_context key;
  mbedtls_x509_crt crt;
  char fingerprint[8 + 32 * 3];
};

/* a DER certificate's SHA-256 fingerprint, as SDP writes it */
static void fingerprint_of(const unsigned char * der, size_t n, char out[8 + 32 * 3])
{
  unsigned char h[32];
  int i;
  mbedtls_sha256(der, n, h, 0);
  strcpy(out, "sha-256 ");
  for (i = 0; i < 32; i++) sprintf(out + 8 + 3 * i, i < 31 ? "%02X:" : "%02X", h[i]);
}

/* a validity time, from now (seconds), as X.509 writes it */
static void when(char out[15], long long from_now)
{
  time_t t = time(NULL) + (time_t)from_now;
  struct tm tm;
  gmtime_r(&t, &tm);
  snprintf(out, 15, "%04d%02d%02d%02d%02d%02d", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min, tm.tm_sec);
}

struct dtls_cert * dtls_cert_new(void)
{
  struct dtls_cert * c = calloc(1, sizeof *c);
  mbedtls_x509write_cert w;
  unsigned char der[1024], serial[8];
  char from[15], until[15];
  int n;
  if (!c || seed() < 0) { free(c); return NULL; }
  mbedtls_pk_init(&c->key);
  mbedtls_x509_crt_init(&c->crt);
  mbedtls_x509write_crt_init(&w);
  if (mbedtls_pk_setup(&c->key, mbedtls_pk_info_from_type(MBEDTLS_PK_ECKEY)) != 0
      || mbedtls_ecp_gen_key(MBEDTLS_ECP_DP_SECP256R1, mbedtls_pk_ec(c->key), mbedtls_ctr_drbg_random, &drbg) != 0)
    goto fail;
  mbedtls_ctr_drbg_random(&drbg, serial, sizeof serial);
  serial[0] &= 0x7F;                               /* (a positive number) */
  when(from, -86400);
  when(until, 30LL * 86400);
  mbedtls_x509write_crt_set_version(&w, MBEDTLS_X509_CRT_VERSION_3);
  mbedtls_x509write_crt_set_md_alg(&w, MBEDTLS_MD_SHA256);
  mbedtls_x509write_crt_set_subject_key(&w, &c->key);
  mbedtls_x509write_crt_set_issuer_key(&w, &c->key);
  if (mbedtls_x509write_crt_set_serial_raw(&w, serial, sizeof serial) != 0
      || mbedtls_x509write_crt_set_subject_name(&w, "CN=WebRTC") != 0
      || mbedtls_x509write_crt_set_issuer_name(&w, "CN=WebRTC") != 0
      || mbedtls_x509write_crt_set_validity(&w, from, until) != 0)
    goto fail;
  n = mbedtls_x509write_crt_der(&w, der, sizeof der, mbedtls_ctr_drbg_random, &drbg);
  if (n <= 0 || mbedtls_x509_crt_parse_der(&c->crt, der + sizeof der - n, (size_t)n) != 0) goto fail;
  fingerprint_of(der + sizeof der - n, (size_t)n, c->fingerprint);
  mbedtls_x509write_crt_free(&w);
  return c;
fail:
  mbedtls_x509write_crt_free(&w);
  dtls_cert_free(c);
  return NULL;
}

const char * dtls_cert_fingerprint(const struct dtls_cert * c) { return c->fingerprint; }

void dtls_cert_free(struct dtls_cert * c)
{
  if (!c) return;
  mbedtls_x509_crt_free(&c->crt);
  mbedtls_pk_free(&c->key);
  free(c);
}

/* ---- a connection ---- */

#define QUEUE 16
struct dtls {
  mbedtls_ssl_context ssl;
  mbedtls_ssl_config conf;
  struct dtls_cert * cert;
  dtls_send_fn send;
  void * arg;
  int server, done, failed;
  char expect[8 + 32 * 3];
  /* the datagrams fed and not read yet by mbedTLS */
  uint8_t * q[QUEUE];
  int qlen[QUEUE], qhead, qn;
  /* the retransmission timer (mbedTLS's intermediate and final delays) */
  long long t_set, t_int, t_fin;
  /* the master secret and the randoms, for SRTP's keys */
  unsigned char master[48], randoms[64];
  int have_master;
  mbedtls_tls_prf_types prf;
  char err[96];
};

static long long now_ms(void)
{
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

static int bio_send(void * p, const unsigned char * buf, size_t len)
{
  struct dtls * d = p;
  d->send(d->arg, buf, (int)len);
  return (int)len;
}

static int bio_recv(void * p, unsigned char * buf, size_t len)
{
  struct dtls * d = p;
  int n;
  if (d->qn == 0) return MBEDTLS_ERR_SSL_WANT_READ;
  n = d->qlen[d->qhead];
  if ((size_t)n > len) n = (int)len;
  memcpy(buf, d->q[d->qhead], (size_t)n);
  free(d->q[d->qhead]);
  d->qhead = (d->qhead + 1) % QUEUE;
  d->qn--;
  return n;
}

static void timer_set(void * p, uint32_t int_ms, uint32_t fin_ms)
{
  struct dtls * d = p;
  d->t_set = now_ms();
  d->t_int = int_ms;
  d->t_fin = fin_ms;
}

/* mbedTLS's timer: -1 cancelled, 0 none passed, 1 the intermediate, 2 the final */
static int timer_get(void * p)
{
  struct dtls * d = p;
  long long e;
  if (d->t_fin == 0) return -1;
  e = now_ms() - d->t_set;
  return e >= d->t_fin ? 2 : e >= d->t_int ? 1 : 0;
}

static void export_keys(void * p, mbedtls_ssl_key_export_type type, const unsigned char * secret, size_t slen,
                        const unsigned char client_random[32], const unsigned char server_random[32],
                        mbedtls_tls_prf_types prf)
{
  struct dtls * d = p;
  if (type != MBEDTLS_SSL_KEY_EXPORT_TLS12_MASTER_SECRET || slen != 48) return;
  d->prf = prf;
  memcpy(d->master, secret, 48);
  memcpy(d->randoms, client_random, 32);
  memcpy(d->randoms + 32, server_random, 32);
  d->have_master = 1;
}

/* (Chrome's order; Meet's media servers take only AES-256-GCM) */
static const mbedtls_ssl_srtp_profile profiles[] = { MBEDTLS_TLS_SRTP_AEAD_AES_256_GCM, MBEDTLS_TLS_SRTP_AEAD_AES_128_GCM,
                                                      MBEDTLS_TLS_SRTP_AES128_CM_HMAC_SHA1_80, MBEDTLS_TLS_SRTP_UNSET };
static const int suites[] = { MBEDTLS_TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, MBEDTLS_TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
                              MBEDTLS_TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256, 0 };

struct dtls * dtls_new(struct dtls_cert * cert, int server, dtls_send_fn send, void * arg)
{
  struct dtls * d = calloc(1, sizeof *d);
  if (!d || seed() < 0) { free(d); return NULL; }
  d->cert = cert; d->send = send; d->arg = arg; d->server = server;
  mbedtls_ssl_init(&d->ssl);
  mbedtls_ssl_config_init(&d->conf);
  if (mbedtls_ssl_config_defaults(&d->conf, server ? MBEDTLS_SSL_IS_SERVER : MBEDTLS_SSL_IS_CLIENT,
                                  MBEDTLS_SSL_TRANSPORT_DATAGRAM, MBEDTLS_SSL_PRESET_DEFAULT) != 0) goto fail;
  mbedtls_ssl_conf_rng(&d->conf, mbedtls_ctr_drbg_random, &drbg);
  mbedtls_ssl_conf_min_tls_version(&d->conf, MBEDTLS_SSL_VERSION_TLS1_2);
  mbedtls_ssl_conf_max_tls_version(&d->conf, MBEDTLS_SSL_VERSION_TLS1_2);
  mbedtls_ssl_conf_ciphersuites(&d->conf, suites);
  /* (the peer's certificate is self-signed: checked by its fingerprint
     after the handshake, not by authorities; asked for of a client) */
  mbedtls_ssl_conf_authmode(&d->conf, MBEDTLS_SSL_VERIFY_OPTIONAL);
  if (mbedtls_ssl_conf_own_cert(&d->conf, &cert->crt, &cert->key) != 0) goto fail;
  if (mbedtls_ssl_conf_dtls_srtp_protection_profiles(&d->conf, profiles) != 0) goto fail;
  mbedtls_ssl_conf_dtls_cookies(&d->conf, NULL, NULL, NULL);   /* (ICE checked the path already) */
  mbedtls_ssl_conf_handshake_timeout(&d->conf, 400, 30000);
  if (mbedtls_ssl_setup(&d->ssl, &d->conf) != 0) goto fail;
  mbedtls_ssl_set_mtu(&d->ssl, 1200);
  mbedtls_ssl_set_bio(&d->ssl, d, bio_send, bio_recv, NULL);
  mbedtls_ssl_set_timer_cb(&d->ssl, d, timer_set, timer_get);
  mbedtls_ssl_set_export_keys_cb(&d->ssl, export_keys, d);
  return d;
fail:
  dtls_free(d);
  return NULL;
}

void dtls_free(struct dtls * d)
{
  if (!d) return;
  while (d->qn > 0) { free(d->q[d->qhead]); d->qhead = (d->qhead + 1) % QUEUE; d->qn--; }
  mbedtls_ssl_free(&d->ssl);
  mbedtls_ssl_config_free(&d->conf);
  memset(d->master, 0, sizeof d->master);
  free(d);
}

int dtls_expect(struct dtls * d, const char * fp)
{
  size_t i, n = strlen(fp);
  if (n >= sizeof d->expect) return -1;
  for (i = 0; i <= n; i++) d->expect[i] = fp[i] >= 'a' && fp[i] <= 'f' && i >= 8 ? (char)(fp[i] - 32) : fp[i];
  return 0;
}

/* the peer's certificate: the one its SDP named */
static int peer_ok(struct dtls * d)
{
  const mbedtls_x509_crt * p = mbedtls_ssl_get_peer_cert(&d->ssl);
  char fp[8 + 32 * 3];
  if (!p) { strcpy(d->err, "the peer sent no certificate"); return 0; }
  fingerprint_of(p->raw.p, p->raw.len, fp);
  if (d->expect[0] == 0) { strcpy(d->err, "no fingerprint expected (no remote description)"); return 0; }
  if (strcmp(fp, d->expect) != 0) { strcpy(d->err, "the peer's certificate is not the one its SDP names"); return 0; }
  return 1;
}

int dtls_handle(struct dtls * d, const uint8_t * data, int len)
{
  int r;
  if (d->failed) return DTLS_FAILED;
  if (data && len > 0) {
    if (d->qn == QUEUE) return d->done ? DTLS_DONE : DTLS_AGAIN;     /* (dropped: retransmitted) */
    if (!(d->q[(d->qhead + d->qn) % QUEUE] = malloc((size_t)len))) return DTLS_AGAIN;
    memcpy(d->q[(d->qhead + d->qn) % QUEUE], data, (size_t)len);
    d->qlen[(d->qhead + d->qn) % QUEUE] = len;
    d->qn++;
  }
  if (d->done) return DTLS_DONE;
  r = mbedtls_ssl_handshake(&d->ssl);
  if (r == 0) {
    mbedtls_dtls_srtp_info srtp;
    mbedtls_ssl_get_dtls_srtp_negotiation_result(&d->ssl, &srtp);
    if (!peer_ok(d) || srtp.MBEDTLS_PRIVATE(chosen_dtls_srtp_profile) == MBEDTLS_TLS_SRTP_UNSET) {
      if (!d->err[0]) strcpy(d->err, "no SRTP profile agreed");
      mbedtls_ssl_send_alert_message(&d->ssl, MBEDTLS_SSL_ALERT_LEVEL_FATAL, MBEDTLS_SSL_ALERT_MSG_BAD_CERT);
      d->failed = 1;
      return DTLS_FAILED;
    }
    d->done = 1;
    /* (the handshake's datagrams at most 1200 bytes; then SCTP's packets,
       1191 bytes and the record's 37: room for them) */
    mbedtls_ssl_set_mtu(&d->ssl, 1400);
    return DTLS_DONE;
  }
  if (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE || r == MBEDTLS_ERR_SSL_TIMEOUT) return DTLS_AGAIN;
  mbedtls_strerror(r, d->err, sizeof d->err);
  d->failed = 1;
  return DTLS_FAILED;
}

int dtls_timeout(struct dtls * d)
{
  long long left;
  if (d->done || d->failed || d->t_fin == 0) return -1;
  left = d->t_set + d->t_int - now_ms();
  return left < 0 ? 0 : (int)left;
}

int dtls_srtp_profile(struct dtls * d)
{
  mbedtls_dtls_srtp_info srtp;
  if (!d->done) return 0;
  mbedtls_ssl_get_dtls_srtp_negotiation_result(&d->ssl, &srtp);
  return srtp.MBEDTLS_PRIVATE(chosen_dtls_srtp_profile);
}

/* RFC 5764 4.2: the keying material, client key, server key, client
   salt, server salt (the profile's sizes); ours the client's if we are
   the client */
int dtls_srtp_keys(struct dtls * d, uint8_t * send_key, uint8_t * send_salt, uint8_t * recv_key, uint8_t * recv_salt)
{
  unsigned char m[2 * (SRTP_MAX_KEY + SRTP_MAX_SALT)];
  int k, s;
  const uint8_t * ck, * sk, * cs, * ss;
  if (!d->done || !d->have_master || srtp_sizes(dtls_srtp_profile(d), &k, &s) < 0) return -1;
  ck = m; sk = m + k; cs = m + 2 * k; ss = m + 2 * k + s;
  if (mbedtls_ssl_tls_prf(d->prf, d->master, 48, "EXTRACTOR-dtls_srtp", d->randoms, 64, m, (size_t)(2 * (k + s))) != 0) return -1;
  memcpy(send_key, d->server ? sk : ck, (size_t)k);
  memcpy(send_salt, d->server ? ss : cs, (size_t)s);
  memcpy(recv_key, d->server ? ck : sk, (size_t)k);
  memcpy(recv_salt, d->server ? cs : ss, (size_t)s);
  memset(m, 0, sizeof m);
  return 0;
}

int dtls_write(struct dtls * d, const uint8_t * data, int len)
{
  int r = d->done ? mbedtls_ssl_write(&d->ssl, data, (size_t)len) : -1;
  return r < 0 ? -1 : r;
}

int dtls_read(struct dtls * d, uint8_t * buf, int max)
{
  int r;
  if (!d->done) return -1;
  r = mbedtls_ssl_read(&d->ssl, buf, (size_t)max);
  return r == MBEDTLS_ERR_SSL_WANT_READ ? 0 : r < 0 ? -1 : r;
}

const char * dtls_error(struct dtls * d) { return d->err; }
