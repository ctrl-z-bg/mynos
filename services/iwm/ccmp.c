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
 * CCMP (IEEE 802.11-2016 12.5.3): a data frame's body encrypted and
 * authenticated with AES-128 in CCM mode (RFC 3610: an 8-byte MIC, a
 * 2-byte length), on the host: iwmd gives the Intel chip its frames
 * encrypted already and takes them encrypted (as iwlwifi's swcrypto,
 * and OpenBSD's iwm for group keys), so no key goes into the firmware.
 * AES from mbedTLS (its AES-NI on a PC).
 */

#include <stdint.h>
#include <string.h>
#include "mbedtls/aes.h"
#include "ccmp.h"

/* the frame's header: its length (24, 30 with a fourth address, 2 more
   with QoS), whether QoS, the AAD and the nonce's priority */
static int header(const uint8_t * h, int hlen, uint8_t aad[32], int * aadlen, uint8_t * prio)
{
  int a4 = (h[1] & 3) == 3, qos = (h[0] & 0x0c) == 0x08 && (h[0] & 0x80), n = 24 + (a4 ? 6 : 0) + (qos ? 2 : 0);
  if (hlen < n) return -1;
  aad[0] = (h[0] & 0x0c) == 0x08 ? (uint8_t)(h[0] & 0x8f) : h[0];   /* (a data frame's subtype bits 4-6 masked) */
  aad[1] = (uint8_t)((h[1] & ~0x38) | 0x40);  /* retry, power management, more data masked; protected */
  if (qos) aad[1] &= 0x7f;                     /* (the order bit too, for QoS) */
  memcpy(aad + 2, h + 4, 18);                  /* A1, A2, A3 */
  aad[20] = h[22] & 0x0f;                      /* the fragment number; the sequence number masked */
  aad[21] = 0;
  *aadlen = 22;
  if (a4) { memcpy(aad + 22, h + 24, 6); *aadlen += 6; }
  *prio = 0;
  if (qos) {
    aad[*aadlen] = h[n - 2] & 0x0f;            /* the TID; the rest masked */
    aad[*aadlen + 1] = 0;
    *aadlen += 2;
    *prio = h[n - 2] & 0x0f;
  }
  return n;
}

static void nonce(uint8_t out[13], uint8_t prio, const uint8_t * a2, uint64_t pn)
{
  int i;
  out[0] = prio;
  memcpy(out + 1, a2, 6);
  for (i = 0; i < 6; i++) out[7 + i] = (uint8_t)(pn >> (8 * (5 - i)));
}

/* CCM's MIC over the AAD and the plain text (CBC-MAC), and the counter
   mode's key stream for block i (i 0: the MIC's) */
static void cbc_mac(mbedtls_aes_context * aes, const uint8_t n[13], const uint8_t * aad, int aadlen,
                    const uint8_t * p, int len, uint8_t mic[16])
{
  uint8_t b[16], x[16];
  int i, k;
  b[0] = 0x59;                                 /* Adata, M 8, L 2 */
  memcpy(b + 1, n, 13);
  b[14] = (uint8_t)(len >> 8); b[15] = (uint8_t)len;
  mbedtls_aes_crypt_ecb(aes, MBEDTLS_AES_ENCRYPT, b, x);
  memset(b, 0, 16);                            /* the AAD: its length, it, padded */
  b[0] = (uint8_t)(aadlen >> 8); b[1] = (uint8_t)aadlen;
  for (i = 0, k = 2; i < aadlen; i++) {
    b[k++] = aad[i];
    if (k == 16) { for (k = 0; k < 16; k++) x[k] ^= b[k]; mbedtls_aes_crypt_ecb(aes, MBEDTLS_AES_ENCRYPT, x, x); memset(b, 0, 16); k = 0; }
  }
  if (k) { for (i = 0; i < 16; i++) x[i] ^= b[i]; mbedtls_aes_crypt_ecb(aes, MBEDTLS_AES_ENCRYPT, x, x); }
  for (i = 0; i < len; i += 16) {
    int m = len - i < 16 ? len - i : 16;
    for (k = 0; k < m; k++) x[k] ^= p[i + k];
    mbedtls_aes_crypt_ecb(aes, MBEDTLS_AES_ENCRYPT, x, x);
  }
  memcpy(mic, x, 16);
}

static void ctr(mbedtls_aes_context * aes, const uint8_t n[13], int i, uint8_t s[16])
{
  uint8_t a[16];
  a[0] = 0x01;                                 /* L 2 */
  memcpy(a + 1, n, 13);
  a[14] = (uint8_t)(i >> 8); a[15] = (uint8_t)i;
  mbedtls_aes_crypt_ecb(aes, MBEDTLS_AES_ENCRYPT, a, s);
}

static void crypt(mbedtls_aes_context * aes, const uint8_t n[13], const uint8_t * in, uint8_t * out, int len)
{
  uint8_t s[16];
  int i, k;
  for (i = 0; i < len; i += 16) {
    int m = len - i < 16 ? len - i : 16;
    ctr(aes, n, i / 16 + 1, s);
    for (k = 0; k < m; k++) out[i + k] = in[i + k] ^ s[k];
  }
}

int ccmp_encrypt(const uint8_t tk[16], uint64_t pn, int keyid, const uint8_t * hdr, int hdrlen,
                 const uint8_t * plain, int len, uint8_t * out)
{
  mbedtls_aes_context aes;
  uint8_t aad[32], n[13], prio, mic[16], s0[16];
  int aadlen, i;
  if (header(hdr, hdrlen, aad, &aadlen, &prio) < 0 || len < 0 || len > 4000) return -1;
  nonce(n, prio, hdr + 10, pn);
  out[0] = (uint8_t)pn; out[1] = (uint8_t)(pn >> 8); out[2] = 0;
  out[3] = (uint8_t)(0x20 | (keyid & 3) << 6);  /* ExtIV, the key's id */
  for (i = 0; i < 4; i++) out[4 + i] = (uint8_t)(pn >> (16 + 8 * i));
  mbedtls_aes_init(&aes);
  mbedtls_aes_setkey_enc(&aes, tk, 128);
  cbc_mac(&aes, n, aad, aadlen, plain, len, mic);
  crypt(&aes, n, plain, out + 8, len);
  ctr(&aes, n, 0, s0);
  for (i = 0; i < 8; i++) out[8 + len + i] = mic[i] ^ s0[i];
  mbedtls_aes_free(&aes);
  return 8 + len + 8;
}

int ccmp_decrypt(const uint8_t tk[16], const uint8_t * hdr, int hdrlen, const uint8_t * in, int inlen,
                 uint8_t * plain, uint64_t * pn, int * keyid)
{
  mbedtls_aes_context aes;
  uint8_t aad[32], n[13], prio, mic[16], s0[16], d = 0;
  int aadlen, i, len = inlen - 16;
  uint64_t p;
  if (header(hdr, hdrlen, aad, &aadlen, &prio) < 0 || len < 0 || !(in[3] & 0x20)) return -1;
  p = (uint64_t)in[0] | (uint64_t)in[1] << 8 | (uint64_t)in[4] << 16 | (uint64_t)in[5] << 24 |
      (uint64_t)in[6] << 32 | (uint64_t)in[7] << 40;
  nonce(n, prio, hdr + 10, p);
  mbedtls_aes_init(&aes);
  mbedtls_aes_setkey_enc(&aes, tk, 128);
  crypt(&aes, n, in + 8, plain, len);
  cbc_mac(&aes, n, aad, aadlen, plain, len, mic);
  ctr(&aes, n, 0, s0);
  for (i = 0; i < 8; i++) d |= (uint8_t)((mic[i] ^ s0[i]) ^ in[8 + len + i]);
  mbedtls_aes_free(&aes);
  if (d) return -1;
  if (pn) *pn = p;
  if (keyid) *keyid = in[3] >> 6;
  return len;
}
