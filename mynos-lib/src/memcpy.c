/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * memcpy and memmove for every MyNOS program on x86 (mynos-gyzz.19),
 * instead of musl's (rep movsq, rep movsl: some 15-25 ns for any copy
 * up to a few hundred bytes). Chosen at run time, on the first copy:
 * AVX2 where the processor has it and the kernel keeps its registers
 * (XSAVE, mynos-gyzz.18), else SSE2, else (an i386 without SSE2)
 * rep movsl. Copies up to 16 bytes take two overlapping loads and
 * stores, any processor; up to 128, overlapping vectors; longer ones a
 * loop of aligned stores, or rep movsb (ERMS) above 8 KB (AVX2) or 2 KB
 * (SSE2), where it is as fast. Measured (a mix of copies of 1 to 256
 * bytes; an i5-8300H, a Ryzen 7 5800X): 24 -> 6 ns, 13 -> 2.7 ns; rows
 * of 4 and 8 KB 1.4 times faster; whole screens the same (memory).
 *
 * musl's memmove jumps into its memcpy's object (__memcpy_fwd): both
 * are here, so that neither of musl's is linked (mynos.mk's -u memcpy,
 * -u memmove take these first). AArch64 keeps musl's: ARM's own
 * routines, which NEON does not beat (a Cortex-A72).
 *
 * Built -fno-builtin, -fno-tree-loop-distribute-patterns (Makefile):
 * the compiler must not turn these loops into calls to memcpy.
 */

#if defined(__x86_64__) || defined(__i386__)

#include <stddef.h>
#include <stdint.h>
#include <cpuid.h>
#include <immintrin.h>

typedef uint64_t u64a __attribute__((may_alias, aligned(1)));
typedef uint32_t u32a __attribute__((may_alias, aligned(1)));
typedef uint16_t u16a __attribute__((may_alias, aligned(1)));

/* 0: not chosen yet; 1: plain; 2: SSE2; 3: AVX2 */
static int mc_level;
static size_t mc_rep;                  /* rep movsb from this size on */

static int mc_choose(void)
{
  unsigned a, b, c, d, max, level = 1, erms = 0;
  max = __get_cpuid_max(0, 0);
  if (max >= 1) {
    __cpuid(1, a, b, c, d);
    if ((d >> 26) & 1) level = 2;
    if (max >= 7) {
      unsigned c1 = c;
      __cpuid_count(7, 0, a, b, c, d);
      erms = (b >> 9) & 1;
      /* AVX2: the processor's, and the kernel's XSAVE keeping it
         (OSXSAVE, XCR0's SSE and AVX) */
      if (level == 2 && ((b >> 5) & 1) && ((c1 >> 27) & 1) && ((c1 >> 28) & 1)) {
        unsigned lo, hi;
        __asm__ volatile ("xgetbv" : "=a"(lo), "=d"(hi) : "c"(0));
        if ((lo & 6) == 6) level = 3;
      }
    }
  }
  mc_rep = !erms ? (size_t)-1 : level == 3 ? 8192 : 2048;
  mc_level = level;
  return level;
}

static inline void small16(unsigned char * d, const unsigned char * s, size_t n)
{
  if (n >= 8) {
#if defined(__x86_64__)
    uint64_t a = *(const u64a *)s, b = *(const u64a *)(s + n - 8);
    *(u64a *)d = a; *(u64a *)(d + n - 8) = b;
#else
    uint32_t a = *(const u32a *)s, a2 = *(const u32a *)(s + 4),
             b = *(const u32a *)(s + n - 8), b2 = *(const u32a *)(s + n - 4);
    *(u32a *)d = a; *(u32a *)(d + 4) = a2;
    *(u32a *)(d + n - 8) = b; *(u32a *)(d + n - 4) = b2;
#endif
    return;
  }
  if (n >= 4) {
    uint32_t a = *(const u32a *)s, b = *(const u32a *)(s + n - 4);
    *(u32a *)d = a; *(u32a *)(d + n - 4) = b;
    return;
  }
  if (n >= 2) {
    uint16_t a = *(const u16a *)s, b = *(const u16a *)(s + n - 2);
    *(u16a *)d = a; *(u16a *)(d + n - 2) = b;
    return;
  }
  if (n) *d = *s;
}

static inline void rep_movsb(void * d, const void * s, size_t n)
{
  __asm__ volatile ("rep movsb" : "+D"(d), "+S"(s), "+c"(n) : : "memory");
}

#define LD16(p) _mm_loadu_si128((const __m128i *)(p))
#define ST16(p, v) _mm_storeu_si128((__m128i *)(p), v)
#define LD32(p) _mm256_loadu_si256((const __m256i *)(p))
#define ST32(p, v) _mm256_storeu_si256((__m256i *)(p), v)

/* the copies of more than 16 bytes, each processor's; dst returned */
__attribute__((target("sse2")))
static void * copy_sse2(void * restrict dst, const void * restrict src, size_t n)
{
  unsigned char * d = dst;
  const unsigned char * s = src;
  if (n <= 32) {
    __m128i a = LD16(s), b = LD16(s + n - 16);
    ST16(d, a); ST16(d + n - 16, b);
    return dst;
  }
  if (n <= 64) {
    __m128i a = LD16(s), b = LD16(s + 16), c = LD16(s + n - 32), e = LD16(s + n - 16);
    ST16(d, a); ST16(d + 16, b); ST16(d + n - 32, c); ST16(d + n - 16, e);
    return dst;
  }
  if (n >= mc_rep) { rep_movsb(d, s, n); return dst; }
  {
    /* the last 64 bytes and the first 16 loaded first; the rest in
       aligned stores of 64 */
    __m128i head = LD16(s), t0 = LD16(s + n - 64), t1 = LD16(s + n - 48),
            t2 = LD16(s + n - 32), t3 = LD16(s + n - 16);
    unsigned char * end = d + n;
    size_t skip = 16 - ((uintptr_t)d & 15);
    ST16(d, head);
    d += skip; s += skip; n -= skip;
    while (n > 64) {
      __m128i a = LD16(s), b = LD16(s + 16), c = LD16(s + 32), e = LD16(s + 48);
      _mm_store_si128((__m128i *)d, a); _mm_store_si128((__m128i *)(d + 16), b);
      _mm_store_si128((__m128i *)(d + 32), c); _mm_store_si128((__m128i *)(d + 48), e);
      d += 64; s += 64; n -= 64;
    }
    ST16(end - 64, t0); ST16(end - 48, t1); ST16(end - 32, t2); ST16(end - 16, t3);
  }
  return dst;
}

__attribute__((target("avx2")))
static void * copy_avx2(void * restrict dst, const void * restrict src, size_t n)
{
  unsigned char * d = dst;
  const unsigned char * s = src;
  if (n <= 32) {
    __m128i a = LD16(s), b = LD16(s + n - 16);
    ST16(d, a); ST16(d + n - 16, b);
    return dst;
  }
  if (n <= 64) {
    __m256i a = LD32(s), b = LD32(s + n - 32);
    ST32(d, a); ST32(d + n - 32, b);
    return dst;
  }
  if (n <= 128) {
    __m256i a = LD32(s), b = LD32(s + 32), c = LD32(s + n - 64), e = LD32(s + n - 32);
    ST32(d, a); ST32(d + 32, b); ST32(d + n - 64, c); ST32(d + n - 32, e);
    return dst;
  }
  if (n >= mc_rep) { rep_movsb(d, s, n); return dst; }
  {
    __m256i head = LD32(s), t0 = LD32(s + n - 128), t1 = LD32(s + n - 96),
            t2 = LD32(s + n - 64), t3 = LD32(s + n - 32);
    unsigned char * end = d + n;
    size_t skip = 32 - ((uintptr_t)d & 31);
    ST32(d, head);
    d += skip; s += skip; n -= skip;
    while (n > 128) {
      __m256i a = LD32(s), b = LD32(s + 32), c = LD32(s + 64), e = LD32(s + 96);
      _mm256_store_si256((__m256i *)d, a); _mm256_store_si256((__m256i *)(d + 32), b);
      _mm256_store_si256((__m256i *)(d + 64), c); _mm256_store_si256((__m256i *)(d + 96), e);
      d += 128; s += 128; n -= 128;
    }
    ST32(end - 128, t0); ST32(end - 96, t1); ST32(end - 64, t2); ST32(end - 32, t3);
  }
  return dst;
}

/* no SSE2 (an old i386): words, then bytes */
static void * copy_plain(void * restrict dst, const void * restrict src, size_t n)
{
  unsigned char * d = dst;
  const unsigned char * s = src;
  size_t w = n / sizeof(long);
  __asm__ volatile (
#if defined(__x86_64__)
    "rep movsq"
#else
    "rep movsl"
#endif
    : "+D"(d), "+S"(s), "+c"(w) : : "memory");
  n %= sizeof(long);
  while (n--) *d++ = *s++;
  return dst;
}

/* the copy chosen on the first: a jump through a pointer (a check of
   the level and a call cost some 2 ns more a copy, measured) */
static void * copy_first(void * restrict dst, const void * restrict src, size_t n);
static void * (*copy)(void * restrict, const void * restrict, size_t) = copy_first;

static void * copy_first(void * restrict dst, const void * restrict src, size_t n)
{
  int level = mc_level ? mc_level : mc_choose();
  copy = level == 3 ? copy_avx2 : level == 2 ? copy_sse2 : copy_plain;
  return copy(dst, src, n);
}

void * memcpy(void * restrict dst, const void * restrict src, size_t n)
{
  if (n <= 16) { small16(dst, src, n); return dst; }
  return copy(dst, src, n);
}

/* overlapping: forwards when the destination is below, backwards when
   above; each load before the store that could overwrite it */
__attribute__((target("sse2")))
static void move_sse2(unsigned char * d, const unsigned char * s, size_t n)
{
  if (d < s) {
    for (; n >= 16; n -= 16, d += 16, s += 16) ST16(d, LD16(s));
    while (n--) *d++ = *s++;
  } else {
    while (n >= 16) { n -= 16; ST16(d + n, LD16(s + n)); }
    while (n--) d[n] = s[n];
  }
}

void * memmove(void * dst, const void * src, size_t n)
{
  unsigned char * d = dst;
  const unsigned char * s = src;
  int level;
  if ((uintptr_t)d - (uintptr_t)s >= n && (uintptr_t)s - (uintptr_t)d >= n)
    return memcpy(dst, src, n);
  if (d == s) return dst;
  level = mc_level ? mc_level : mc_choose();
  if (level >= 2) move_sse2(d, s, n);
  else if (d < s) while (n--) *d++ = *s++;
  else while (n--) d[n] = s[n];
  return dst;
}

#endif
