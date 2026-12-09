/* test_srtp.c: rtcd's SRTP (services/rtc/srtp.c) on the host, against
   RFC 3711's test vectors (B.2, B.3), libsrtp's reference packet, and
   round trips, replays, forgeries (make -C tests/rtc host) */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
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
  printf(fails ? "srtp: FAIL (%d)\n" : "srtp: all checks passed\n", fails);
  return fails != 0;
}
