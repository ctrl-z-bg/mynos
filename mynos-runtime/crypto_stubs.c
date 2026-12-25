/*
 * crypto_stubs.c: ChaCha20 and Poly1305 (RFC 8439), for nettools' SSH
 * (packages/nettools/chacha20.ml, poly1305.ml, which have them in OCaml
 * too, for a runtime without these: it asks, caml_mynos_has_primitive).
 * In bytecode the cipher was what an ssh connection waited for: under 1
 * MB/s. Portable C, 32-bit words, 64-bit products; nothing depends on a
 * secret in its branches or its indexes.
 */
#include <string.h>
#include <stdint.h>
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/alloc.h>
#include <caml/fail.h>

static uint32_t get32(const unsigned char * p)
{
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void put32(unsigned char * p, uint32_t v)
{
  p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24;
}

#define ROT(v, n) (((v) << (n)) | ((v) >> (32 - (n))))
#define QUARTER(a, b, c, d) \
  a += b; d = ROT(d ^ a, 16); c += d; b = ROT(b ^ c, 12); \
  a += b; d = ROT(d ^ a, 8);  c += d; b = ROT(b ^ c, 7)

/* caml_mynos_chacha20 key iv s: s xor the key stream. key: 32 bytes; iv:
   the state's words 12 to 15, bytes that are moved on by the blocks used
   (the counter: word 12, carrying into 13) */
CAMLprim value caml_mynos_chacha20(value key, value iv, value s)
{
  CAMLparam3(key, iv, s);
  CAMLlocal1(out);
  uint32_t in[16], x[16];
  unsigned char block[64];
  size_t n = caml_string_length(s), i, j, m;
  const unsigned char * src;
  unsigned char * dst;

  if (caml_string_length(key) != 32 || caml_string_length(iv) != 16)
    caml_invalid_argument("chacha20");
  out = caml_alloc_string(n);
  src = (const unsigned char *)String_val(s);
  dst = Bytes_val(out);
  in[0] = 0x61707865; in[1] = 0x3320646e; in[2] = 0x79622d32; in[3] = 0x6b206574;
  for (i = 0; i < 8; i++) in[4 + i] = get32((const unsigned char *)String_val(key) + 4 * i);
  for (i = 0; i < 4; i++) in[12 + i] = get32(Bytes_val(iv) + 4 * i);
  for (i = 0; i < n; i += 64) {
    memcpy(x, in, sizeof x);
    for (j = 0; j < 10; j++) {
      QUARTER(x[0], x[4], x[8], x[12]);  QUARTER(x[1], x[5], x[9], x[13]);
      QUARTER(x[2], x[6], x[10], x[14]); QUARTER(x[3], x[7], x[11], x[15]);
      QUARTER(x[0], x[5], x[10], x[15]); QUARTER(x[1], x[6], x[11], x[12]);
      QUARTER(x[2], x[7], x[8], x[13]);  QUARTER(x[3], x[4], x[9], x[14]);
    }
    for (j = 0; j < 16; j++) put32(block + 4 * j, x[j] + in[j]);
    m = n - i < 64 ? n - i : 64;
    for (j = 0; j < m; j++) dst[i + j] = src[i + j] ^ block[j];
    if (++in[12] == 0) in[13]++;
  }
  put32(Bytes_val(iv), in[12]);
  put32(Bytes_val(iv) + 4, in[13]);
  CAMLreturn(out);
}

/* caml_mynos_poly1305 key s: the 16 bytes of the tag. The number in five
   limbs of 26 bits */
CAMLprim value caml_mynos_poly1305(value key, value s)
{
  CAMLparam2(key, s);
  CAMLlocal1(out);
  const unsigned char * k = (const unsigned char *)String_val(key), * p;
  size_t n = caml_string_length(s);
  uint32_t r0, r1, r2, r3, r4, s1, s2, s3, s4, h0 = 0, h1 = 0, h2 = 0, h3 = 0, h4 = 0;
  uint32_t g0, g1, g2, g3, g4, c, mask;
  uint64_t d0, d1, d2, d3, d4, f;
  unsigned char last[17];

  if (caml_string_length(key) != 32) caml_invalid_argument("poly1305");
  r0 = get32(k) & 0x3ffffff;
  r1 = (get32(k + 3) >> 2) & 0x3ffff03;
  r2 = (get32(k + 6) >> 4) & 0x3ffc0ff;
  r3 = (get32(k + 9) >> 6) & 0x3f03fff;
  r4 = (get32(k + 12) >> 8) & 0x00fffff;
  s1 = r1 * 5; s2 = r2 * 5; s3 = r3 * 5; s4 = r4 * 5;

  p = (const unsigned char *)String_val(s);
  while (n > 0) {
    uint32_t top = 1 << 24;
    if (n < 16) {                       /* the last: a 1 after it, then zeros */
      memset(last, 0, sizeof last);
      memcpy(last, p, n);
      last[n] = 1;
      p = last; n = 16; top = 0;
    }
    h0 += get32(p) & 0x3ffffff;
    h1 += (get32(p + 3) >> 2) & 0x3ffffff;
    h2 += (get32(p + 6) >> 4) & 0x3ffffff;
    h3 += (get32(p + 9) >> 6) & 0x3ffffff;
    h4 += (get32(p + 12) >> 8) | top;
    d0 = (uint64_t)h0 * r0 + (uint64_t)h1 * s4 + (uint64_t)h2 * s3 + (uint64_t)h3 * s2 + (uint64_t)h4 * s1;
    d1 = (uint64_t)h0 * r1 + (uint64_t)h1 * r0 + (uint64_t)h2 * s4 + (uint64_t)h3 * s3 + (uint64_t)h4 * s2;
    d2 = (uint64_t)h0 * r2 + (uint64_t)h1 * r1 + (uint64_t)h2 * r0 + (uint64_t)h3 * s4 + (uint64_t)h4 * s3;
    d3 = (uint64_t)h0 * r3 + (uint64_t)h1 * r2 + (uint64_t)h2 * r1 + (uint64_t)h3 * r0 + (uint64_t)h4 * s4;
    d4 = (uint64_t)h0 * r4 + (uint64_t)h1 * r3 + (uint64_t)h2 * r2 + (uint64_t)h3 * r1 + (uint64_t)h4 * r0;
    d1 += d0 >> 26; h0 = d0 & 0x3ffffff;
    d2 += d1 >> 26; h1 = d1 & 0x3ffffff;
    d3 += d2 >> 26; h2 = d2 & 0x3ffffff;
    d4 += d3 >> 26; h3 = d3 & 0x3ffffff;
    h0 += (uint32_t)(d4 >> 26) * 5; h4 = d4 & 0x3ffffff;
    h1 += h0 >> 26; h0 &= 0x3ffffff;
    p += 16; n -= 16;
  }

  /* carried through, and less 2^130 - 5 if it is more */
  c = h1 >> 26; h1 &= 0x3ffffff;
  h2 += c; c = h2 >> 26; h2 &= 0x3ffffff;
  h3 += c; c = h3 >> 26; h3 &= 0x3ffffff;
  h4 += c; c = h4 >> 26; h4 &= 0x3ffffff;
  h0 += c * 5; c = h0 >> 26; h0 &= 0x3ffffff;
  h1 += c;
  g0 = h0 + 5; c = g0 >> 26; g0 &= 0x3ffffff;
  g1 = h1 + c; c = g1 >> 26; g1 &= 0x3ffffff;
  g2 = h2 + c; c = g2 >> 26; g2 &= 0x3ffffff;
  g3 = h3 + c; c = g3 >> 26; g3 &= 0x3ffffff;
  g4 = h4 + c - (1 << 26);
  mask = (g4 >> 31) - 1;                /* all ones: it was more */
  h0 = (h0 & ~mask) | (g0 & mask);
  h1 = (h1 & ~mask) | (g1 & mask);
  h2 = (h2 & ~mask) | (g2 & mask);
  h3 = (h3 & ~mask) | (g3 & mask);
  h4 = (h4 & ~mask) | (g4 & mask);

  /* plus the key's second half, modulo 2^128 */
  out = caml_alloc_string(16);
  k = (const unsigned char *)String_val(key);   /* (the GC may have moved it) */
  f = (uint64_t)(h0 | (h1 << 26)) + get32(k + 16);
  put32(Bytes_val(out), f);
  f = (uint64_t)((h1 >> 6) | (h2 << 20)) + get32(k + 20) + (f >> 32);
  put32(Bytes_val(out) + 4, f);
  f = (uint64_t)((h2 >> 12) | (h3 << 14)) + get32(k + 24) + (f >> 32);
  put32(Bytes_val(out) + 8, f);
  f = (uint64_t)((h3 >> 18) | (h4 << 8)) + get32(k + 28) + (f >> 32);
  put32(Bytes_val(out) + 12, f);
  CAMLreturn(out);
}
