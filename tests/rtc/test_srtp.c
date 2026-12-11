/* test_srtp.c: rtcd's SRTP (services/rtc/srtp.c) on the host, against
   RFC 3711's test vectors (B.2, B.3), libsrtp's reference packet, and
   round trips, replays, forgeries (make -C tests/rtc host) */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include "mbedtls/gcm.h"
#include "../../services/rtc/srtp.h"

static int fails;
static void hex(const char * h, uint8_t * out, int n) { int i; for (i = 0; i < n; i++) sscanf(h + 2 * i, "%2hhx", &out[i]); }
static void check(const char * what, int ok) { printf("%-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }

int main(void)
{
  uint8_t key[16], salt[14], iv[14], ks[48], want[48];
  struct srtp_ctx tx, rx;
  /* B.2: AES-CM's keystream */
  hex("2B7E151628AED2A6ABF7158809CF4F3C", key, 16);
  hex("F0F1F2F3F4F5F6F7F8F9FAFBFCFD", iv, 14);
  srtp_aes_cm(key, iv, ks, 48);
  hex("E03EAD0935C95E80E166B16DD92B4EB4D23513162B02D0F72A43A2FE4A5F97AB41E95B3BB0A2E8DD477901E4FCA894C0", want, 48);
  check("RFC 3711 B.2: AES-CM keystream", memcmp(ks, want, 48) == 0);
  /* B.3: the key derivation */
  hex("E1F97A0D3E018BE0D64FA32C06DE4139", key, 16);
  hex("0EC675AD498AFEEBB6960B3AABE6", salt, 14);
  srtp_init(&tx, key, salt);
  hex("C61E7A93744F39EE10734AFE3FF7A087", want, 16);
  check("RFC 3711 B.3: the session encryption key", memcmp(tx.rtp_key, want, 16) == 0);
  hex("30CBBC08863D8C85D49DB34A9AE1", want, 14);
  check("RFC 3711 B.3: the session salt", memcmp(tx.rtp_salt, want, 14) == 0);
  hex("CEBE321F6FF7716B6FD4AB49AF256A156D38BAA4", want, 20);
  check("RFC 3711 B.3: the session authentication key", memcmp(tx.rtp_auth, want, 20) == 0);
  /* libsrtp's reference packet (srtp_driver's srtp_test_vector) */
  {
    uint8_t p[64], ref[38];
    int n;
    hex("800f1234decafbadcafebabeabababababababababababababababab", p, 28);
    n = srtp_protect(&tx, p, 28);
    hex("800f1234decafbadcafebabe4e55dc4ce79978d88ca4d215949d2402b78d6acc99ea179b8dbb", ref, 38);
    check("libsrtp's reference packet, protected", n == 38 && memcmp(p, ref, 38) == 0);
    srtp_init(&rx, key, salt);
    n = srtp_unprotect(&rx, p, 38);
    hex("800f1234decafbadcafebabeabababababababababababababababab", ref, 28);
    check("... unprotected", n == 28 && memcmp(p, ref, 28) == 0);
    srtp_free(&rx);
  }
  srtp_free(&tx);
  /* round trips across the sequence's wrap; a replay; a forgery; SRTCP */
  {
    int i, ok = 1, n, replay, forged;
    uint8_t p[200], q[200], last[200];
    int last_n = 0;
    for (i = 0; i < 16; i++) key[i] = (uint8_t)(i * 7 + 1);
    for (i = 0; i < 14; i++) salt[i] = (uint8_t)(i * 13 + 5);
    srtp_init(&tx, key, salt); srtp_init(&rx, key, salt);
    for (i = 0; i < 200; i++) {
      uint16_t seq = (uint16_t)(65436 + i);       /* (wraps at 100) */
      int len = 12 + 160, k;
      p[0] = 0x80; p[1] = 111; p[2] = seq >> 8; p[3] = seq; p[4] = p[5] = p[6] = 0; p[7] = (uint8_t)i;
      p[8] = 0x12; p[9] = 0x34; p[10] = 0x56; p[11] = 0x78;
      for (k = 12; k < len; k++) p[k] = (uint8_t)(k + i);
      memcpy(q, p, len);
      n = srtp_protect(&tx, p, len);
      memcpy(last, p, n); last_n = n;
      if (srtp_unprotect(&rx, p, n) != len || memcmp(p, q, len) != 0) ok = 0;
    }
    check("200 packets across the sequence's wrap, both ways", ok);
    replay = srtp_unprotect(&rx, last, last_n);
    check("a packet replayed: refused", replay < 0);
    memcpy(p, q, 172); n = srtp_protect(&tx, p, 172); p[20] ^= 1;
    forged = srtp_unprotect(&rx, p, n);
    check("a packet changed on the way: refused", forged < 0);
    p[0] = 0x80; p[1] = 200; p[2] = 0; p[3] = 6; memcpy(p + 4, "\x12\x34\x56\x78", 4); memset(p + 8, 0x5A, 20);
    memcpy(q, p, 28);
    n = srtcp_protect(&tx, p, 28);
    check("SRTCP: protected (index, tag) and back", n == 28 + SRTCP_TRAILER && memcmp(p + 8, q + 8, 20) != 0
          && srtcp_unprotect(&rx, p, n) == 28 && memcmp(p, q, 28) == 0);
    srtp_free(&tx); srtp_free(&rx);
  }
  /* RFC 7714 16.1.1 and 16.2.1: the session key and salt as given (no
     derivation), the packet "Gallia est omnis divisa in partes tres":
     the start of the cipher and the tag */
  {
    static const uint8_t salt7714[12] = { 0x51, 0x75, 0x69, 0x64, 0x20, 0x70, 0x72, 0x6f, 0x20, 0x71, 0x75, 0x6f };
    static const uint8_t c128[16] = { 0xf2, 0x4d, 0xe3, 0xa3, 0xfb, 0x34, 0xde, 0x6c, 0xac, 0xba, 0x86, 0x1c, 0x9d, 0x7e, 0x4b, 0xca };
    static const uint8_t t128[16] = { 0x89, 0x9d, 0x7f, 0x27, 0xbe, 0xb1, 0x6a, 0x91, 0x52, 0xcf, 0x76, 0x5e, 0xe4, 0x39, 0x0c, 0xce };
    static const uint8_t c256[16] = { 0x32, 0xb1, 0xde, 0x78, 0xa8, 0x22, 0xfe, 0x12, 0xef, 0x9f, 0x78, 0xfa, 0x33, 0x2e, 0x33, 0xaa };
    static const uint8_t t256[16] = { 0x7a, 0xa3, 0xdb, 0x36, 0xdf, 0xff, 0xd6, 0xb0, 0xf9, 0xbb, 0x78, 0x78, 0xd7, 0xa7, 0x6c, 0x13 };
    static const char text[] = "Gallia est omnis divisa in partes tres";
    int k;
    for (k = 0; k < 2; k++) {
      struct srtp_ctx tx, rx;
      uint8_t kk[32], p[100], q[100];
      int i, n, len = 12 + (int)strlen(text);
      mbedtls_gcm_context * g[2];
      for (i = 0; i < 32; i++) kk[i] = (uint8_t)i;
      memset(&tx, 0, sizeof tx); memset(&rx, 0, sizeof rx);
      tx.profile = rx.profile = k ? SRTP_AEAD_AES_256_GCM : SRTP_AEAD_AES_128_GCM;
      tx.tag = rx.tag = 16;
      memcpy(tx.rtp_salt, salt7714, 12); memcpy(rx.rtp_salt, salt7714, 12);
      for (i = 0; i < 2; i++) {
        g[i] = malloc(sizeof *g[i]);
        mbedtls_gcm_init(g[i]);
        mbedtls_gcm_setkey(g[i], MBEDTLS_CIPHER_ID_AES, kk, k ? 256 : 128);
      }
      tx.gcm_rtp = g[0]; rx.gcm_rtp = g[1];
      memcpy(p, "\x80\x40\xf1\x7b\x80\x41\xf8\xd3\x55\x01\xa0\xb2", 12);
      memcpy(p + 12, text, strlen(text));
      memcpy(q, p, len);
      n = srtp_protect(&tx, p, len);
      check(k ? "RFC 7714 16.2.1: AES-256-GCM's cipher and tag" : "RFC 7714 16.1.1: AES-128-GCM's cipher and tag",
            n == len + 16 && memcmp(p, q, 12) == 0 && memcmp(p + 12, k ? c256 : c128, 16) == 0 && memcmp(p + len, k ? t256 : t128, 16) == 0);
      check(k ? "RFC 7714 16.2.2: ... verified and decrypted" : "RFC 7714 16.1.2: ... verified and decrypted",
            srtp_unprotect(&rx, p, n) == len && memcmp(p, q, len) == 0);
      srtp_free(&tx); srtp_free(&rx);
    }
  }
  /* AES-GCM (RFC 7714), 128 and 256-bit keys: the same, its tag 16 bytes,
     the header clear but authenticated */
  {
    static const int profiles[] = { SRTP_AEAD_AES_128_GCM, SRTP_AEAD_AES_256_GCM };
    static const char * names[] = { "AES-128-GCM", "AES-256-GCM" };
    int k;
    for (k = 0; k < 2; k++) {
      struct srtp_ctx tx, rx;
      uint8_t gk[32], gs[12], p[300], q[300], last[300];
      int i, ok = 1, n = 0, last_n = 0, klen, slen;
      char what[120];
      for (i = 0; i < 32; i++) gk[i] = (uint8_t)(i * 11 + 3);
      for (i = 0; i < 12; i++) gs[i] = (uint8_t)(i * 17 + 9);
      ok = srtp_sizes(profiles[k], &klen, &slen) == 0 && klen == (k ? 32 : 16) && slen == 12;
      ok = ok && srtp_init_profile(&tx, profiles[k], gk, gs) == 0 && srtp_init_profile(&rx, profiles[k], gk, gs) == 0;
      for (i = 0; ok && i < 200; i++) {
        uint16_t seq = (uint16_t)(65436 + i);
        int len = 12 + 160, j;
        p[0] = 0x80; p[1] = 111; p[2] = seq >> 8; p[3] = seq; p[4] = p[5] = p[6] = 0; p[7] = (uint8_t)i;
        p[8] = 0x12; p[9] = 0x34; p[10] = 0x56; p[11] = 0x78;
        for (j = 12; j < len; j++) p[j] = (uint8_t)(j + i);
        memcpy(q, p, len);
        n = srtp_protect(&tx, p, len);
        if (n != len + 16 || memcmp(p, q, 12) != 0 || memcmp(p + 12, q + 12, 160) == 0) ok = 0;
        memcpy(last, p, n); last_n = n;
        if (srtp_unprotect(&rx, p, n) != len || memcmp(p, q, len) != 0) ok = 0;
      }
      snprintf(what, sizeof what, "%s: 200 packets across the wrap, the tag 16 bytes", names[k]);
      check(what, ok);
      snprintf(what, sizeof what, "%s: a replay, a changed payload, a changed header refused; the next one taken", names[k]);
      /* (fresh sequence numbers: not refused as replays) */
      memcpy(p, q, 172); p[2] = 0; p[3] = 200; n = srtp_protect(&tx, p, 172); p[30] ^= 1;
      ok = srtp_unprotect(&rx, last, last_n) < 0 && srtp_unprotect(&rx, p, n) < 0;
      memcpy(p, q, 172); p[2] = 0; p[3] = 201; n = srtp_protect(&tx, p, 172); p[7] ^= 1;
      ok = ok && srtp_unprotect(&rx, p, n) < 0;
      memcpy(p, q, 172); p[2] = 0; p[3] = 202; n = srtp_protect(&tx, p, 172);
      check(what, ok && srtp_unprotect(&rx, p, n) == 172);
      p[0] = 0x80; p[1] = 200; p[2] = 0; p[3] = 6; memcpy(p + 4, "\x12\x34\x56\x78", 4); memset(p + 8, 0x5A, 20);
      memcpy(q, p, 28);
      n = srtcp_protect(&tx, p, 28);
      snprintf(what, sizeof what, "%s: SRTCP protected (the tag, then E and the index) and back", names[k]);
      check(what, n == 28 + 20 && memcmp(p + 8, q + 8, 20) != 0 && (p[n - 4] & 0x80) && srtcp_unprotect(&rx, p, n) == 28 && memcmp(p, q, 28) == 0);
      srtp_free(&tx); srtp_free(&rx);
    }
  }
  printf(fails ? "srtp: FAIL (%d)\n" : "srtp: all checks passed\n", fails);
  return fails != 0;
}
