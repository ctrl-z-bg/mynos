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
 * inflate.c: gzip files (RFC 1952) decompressed by pieces, for the
 * runtime's gzip_stubs.c (a string, module Gzip) and gunzip_stubs.c (a
 * file, pkg's archives: mynos-7wqy.44). DEFLATE (RFC 1951) with the
 * canonical Huffman codes of Mark Adler's puff.c, and before them a table
 * of the codes of up to 9 bits. The last 32 KB written are kept here, so
 * that the caller's buffer may be any: where a copy or a stored block
 * stops, for want of room, it goes on at the next call. The input is read
 * when it is needed (the descriptor's: it waits), so nothing else has to
 * stop midway. Plain C: tests/gunzip builds it on the host too.
 */
#include <errno.h>
#include <setjmp.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "inflate.h"

#define MAXBITS 15
#define FASTBITS 9
#define MAXLCODES 286
#define MAXDCODES 30
#define FIXLCODES 288
#define WINDOW 32768u
#define INPUT 524288                    /* (large: a FAT disk pays each turn from reading to writing) */

struct huffman {
  uint16_t fast[1 << FASTBITS];         /* symbol * 16 + length; 0: a longer code, or none */
  short count[MAXBITS + 1], symbol[FIXLCODES];
};

enum mode { HEADER, BLOCK, STORED, CODES, TRAILER, END, WRONG };

struct inflate {
  int fd, eof;
  const unsigned char * in;             /* what was read: [pos, len) is still to use */
  size_t pos, len;
  unsigned char * buffer;               /* (the descriptor's) */
  uint64_t bits;                        /* taken from in, not used yet: the first in the lowest */
  int nbits;
  enum mode mode;
  int last, first_member;
  unsigned left;                        /* a stored block's bytes, or a copy's, to write */
  unsigned dist;                        /* the copy's */
  uint32_t total, crc;                  /* written in this member (modulo 2^32) */
  int full;                             /* a whole window was written */
  struct huffman lens, dists;
  jmp_buf env;
  const char * why;
  unsigned char window[WINDOW];
};

static void wrong(struct inflate * s, const char * why)
{
  s->why = why;
  s->mode = WRONG;
  longjmp(s->env, 1);
}

/* more of the file in [in]: 0 at its end */
static int more(struct inflate * s)
{
  ssize_t n;
  if (s->eof) return 0;
  if (!s->buffer) { s->eof = 1; return 0; }
  do n = read(s->fd, s->buffer, INPUT); while (n < 0 && errno == EINTR);
  if (n < 0) wrong(s, "the file cannot be read");
  s->in = s->buffer; s->pos = 0; s->len = (size_t)n;
  if (n == 0) s->eof = 1;
  return n > 0;
}

static void refill(struct inflate * s)
{
  while (s->nbits <= 56) {
    if (s->pos == s->len && !more(s)) return;
    s->bits |= (uint64_t)s->in[s->pos++] << s->nbits;
    s->nbits += 8;
  }
}

static void drop(struct inflate * s, int n)
{
  if (n > s->nbits) wrong(s, "the data ends too soon");
  s->bits >>= n;
  s->nbits -= n;
}

static unsigned take(struct inflate * s, int n)            /* up to 16 bits */
{
  unsigned v;
  if (s->nbits < n) refill(s);
  v = (unsigned)(s->bits & (((uint64_t)1 << n) - 1));
  drop(s, n);
  return v;
}

static uint32_t take32(struct inflate * s)
{
  uint32_t low = take(s, 16);
  return low | ((uint32_t)take(s, 16) << 16);
}

static int decode(struct inflate * s, const struct huffman * h)
{
  int code = 0, first = 0, index = 0, len, count;
  unsigned e;
  if (s->nbits < MAXBITS) refill(s);
  e = h->fast[s->bits & ((1 << FASTBITS) - 1)];
  if (e) { drop(s, e & 15); return (int)(e >> 4); }
  for (len = 1; len <= MAXBITS; len++) {
    code |= (int)(s->bits >> (len - 1)) & 1;
    count = h->count[len];
    if (code - count < first) { drop(s, len); return h->symbol[index + (code - first)]; }
    index += count;
    first = (first + count) << 1;
    code <<= 1;
  }
  wrong(s, s->nbits < MAXBITS ? "the data ends too soon" : "a code that is not in its table");
  return 0;
}

/* the tables of a code from the lengths of its symbols: 0 if complete, >0
   if incomplete, <0 if over-subscribed */
static int construct(struct huffman * h, const short * length, int n)
{
  int symbol, len, left = 1, code = 0;
  short offs[MAXBITS + 2];
  int next[MAXBITS + 2];
  memset(h->fast, 0, sizeof h->fast);
  memset(h->count, 0, sizeof h->count);
  for (symbol = 0; symbol < n; symbol++) h->count[length[symbol]]++;
  if (h->count[0] == n) return 0;
  for (len = 1; len <= MAXBITS; len++) {
    left = (left << 1) - h->count[len];
    if (left < 0) return left;
  }
  offs[1] = 0; next[1] = 0;
  for (len = 1; len <= MAXBITS; len++) {
    offs[len + 1] = (short)(offs[len] + h->count[len]);
    code = (code + h->count[len]) << 1;
    next[len + 1] = code;
  }
  for (symbol = 0; symbol < n; symbol++) {
    int l = length[symbol], c, r = 0, i;
    if (l == 0) continue;
    h->symbol[offs[l]++] = (short)symbol;
    c = next[l]++;
    if (l > FASTBITS) continue;
    for (i = 0; i < l; i++) r |= ((c >> i) & 1) << (l - 1 - i);   /* (the code's first bit comes first) */
    for (; r < 1 << FASTBITS; r += 1 << l) h->fast[r] = (uint16_t)(symbol << 4 | l);
  }
  return left;
}

static const short lbase[29] = {
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
  35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258 };
static const short lext[29] = {
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
  3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0 };
static const short dbase[30] = {
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
  257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
  8193, 12289, 16385, 24577 };
static const short dext[30] = {
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
  7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13 };

static void fixed(struct inflate * s)
{
  short lengths[FIXLCODES];
  int i;
  for (i = 0; i < 144; i++) lengths[i] = 8;
  for (; i < 256; i++) lengths[i] = 9;
  for (; i < 280; i++) lengths[i] = 7;
  for (; i < FIXLCODES; i++) lengths[i] = 8;
  construct(&s->lens, lengths, FIXLCODES);
  for (i = 0; i < MAXDCODES; i++) lengths[i] = 5;
  construct(&s->dists, lengths, MAXDCODES);
}

static void dynamic(struct inflate * s)
{
  short lengths[MAXLCODES + MAXDCODES];
  static const short order[19] = {
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };
  int nlen = (int)take(s, 5) + 257, ndist = (int)take(s, 5) + 1, ncode = (int)take(s, 4) + 4;
  int i, err;

  if (nlen > MAXLCODES || ndist > MAXDCODES) wrong(s, "too many codes");
  for (i = 0; i < ncode; i++) lengths[order[i]] = (short)take(s, 3);
  for (; i < 19; i++) lengths[order[i]] = 0;
  if (construct(&s->lens, lengths, 19) != 0) wrong(s, "an incomplete code of lengths");
  i = 0;
  while (i < nlen + ndist) {
    int symbol = decode(s, &s->lens), len = 0, n;
    if (symbol < 16) { lengths[i++] = (short)symbol; continue; }
    if (symbol == 16) {
      if (i == 0) wrong(s, "a repeat with nothing to repeat");
      len = lengths[i - 1];
      n = 3 + (int)take(s, 2);
    } else
      n = symbol == 17 ? 3 + (int)take(s, 3) : 11 + (int)take(s, 7);
    if (i + n > nlen + ndist) wrong(s, "too many lengths");
    while (n--) lengths[i++] = (short)len;
  }
  if (lengths[256] == 0) wrong(s, "no end-of-block code");
  err = construct(&s->lens, lengths, nlen);
  if (err && (err < 0 || nlen != s->lens.count[0] + s->lens.count[1]))
    wrong(s, "an incomplete code of literals and lengths");
  err = construct(&s->dists, lengths + nlen, ndist);
  if (err && (err < 0 || ndist != s->dists.count[0] + s->dists.count[1]))
    wrong(s, "an incomplete code of distances");
}

/* a member's header; at the file's end after a member, END */
static void header(struct inflate * s)
{
  unsigned flags, n;
  refill(s);
  if (!s->first_member && s->nbits == 0) { s->mode = END; return; }
  if (s->nbits < 16 || (s->bits & 0xffff) != 0x8b1f)
    wrong(s, s->first_member ? "not a gzip file" : "something else after the gzip file's end");
  drop(s, 16);
  if (take(s, 8) != 8) wrong(s, "a gzip file not compressed by DEFLATE");
  flags = take(s, 8);
  if (flags & 0xe0) wrong(s, "a gzip file with unknown flags");
  take32(s); take(s, 16);                                  /* the time, the system */
  if (flags & 4) for (n = take(s, 16); n > 0; n--) take(s, 8);        /* FEXTRA */
  if (flags & 8) while (take(s, 8)) ;                      /* FNAME */
  if (flags & 16) while (take(s, 8)) ;                     /* FCOMMENT */
  if (flags & 2) take(s, 16);                              /* FHCRC */
  s->first_member = 0;
  s->last = 0; s->total = 0; s->crc = 0; s->full = 0;
  s->mode = BLOCK;
}

static void block(struct inflate * s)
{
  if (s->last) { drop(s, s->nbits & 7); s->mode = TRAILER; return; }
  s->last = (int)take(s, 1);
  s->left = 0;
  switch (take(s, 2)) {
  case 0:
    drop(s, s->nbits & 7);
    s->left = take(s, 16);
    if (take(s, 16) != (~s->left & 0xffff)) wrong(s, "a stored block's length is not its complement's");
    s->mode = STORED;
    break;
  case 1: fixed(s); s->mode = CODES; break;
  case 2: dynamic(s); s->mode = CODES; break;
  default: wrong(s, "a block of an unknown type");
  }
}

static uint32_t crc32(uint32_t c, const unsigned char * p, size_t n)
{
  static uint32_t table[4][256];
  static int made = 0;
  if (!made) {
    uint32_t k, v;
    int b;
    for (k = 0; k < 256; k++) {
      for (v = k, b = 0; b < 8; b++) v = v & 1 ? 0xedb88320u ^ (v >> 1) : v >> 1;
      table[0][k] = v;
    }
    for (k = 0; k < 256; k++)
      for (b = 1; b < 4; b++) table[b][k] = table[0][table[b - 1][k] & 0xff] ^ (table[b - 1][k] >> 8);
    made = 1;
  }
  c = ~c;
  for (; n >= 4; n -= 4, p += 4) {
    c ^= (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
    c = table[3][c & 0xff] ^ table[2][c >> 8 & 0xff] ^ table[1][c >> 16 & 0xff] ^ table[0][c >> 24];
  }
  for (; n > 0; n--) c = table[0][(c ^ *p++) & 0xff] ^ (c >> 8);
  return ~c;
}

/* a block's symbols, till [out] is full or the block ends: how many bytes */
static size_t codes(struct inflate * s, unsigned char * out, size_t want)
{
  size_t n = 0;
  unsigned w = s->total % WINDOW;                 /* (the window's next place) */
  unsigned char * window = s->window;
  while (n < want) {
    int symbol;
    if (s->left > 0) {
      unsigned from = (w - s->dist) % WINDOW;
      while (s->left > 0 && n < want) {
        unsigned char c = window[from];
        from = (from + 1) % WINDOW;
        window[w] = c; out[n++] = c;
        w = (w + 1) % WINDOW;
        s->left--;
      }
      continue;
    }
    symbol = decode(s, &s->lens);
    if (symbol < 256) {
      window[w] = (unsigned char)symbol; out[n++] = (unsigned char)symbol;
      w = (w + 1) % WINDOW;
    } else if (symbol == 256) {
      s->mode = BLOCK;
      break;
    } else {
      symbol -= 257;
      if (symbol >= 29) wrong(s, "a bad length code");
      s->left = (unsigned)lbase[symbol] + take(s, lext[symbol]);
      symbol = decode(s, &s->dists);
      if (symbol >= 30) wrong(s, "a bad distance code");
      s->dist = (unsigned)dbase[symbol] + take(s, dext[symbol]);
      if (!s->full && s->dist > WINDOW) wrong(s, "a distance before the start");
      if (!s->full && (uint64_t)s->dist > (uint64_t)s->total + n) wrong(s, "a distance before the start");
    }
  }
  return n;
}

static size_t stored(struct inflate * s, unsigned char * out, size_t want)
{
  size_t n = 0;
  unsigned w = s->total % WINDOW;
  size_t i;
  if (want > s->left) want = s->left;
  while (n < want && s->nbits > 0) out[n++] = (unsigned char)take(s, 8);
  while (n < want) {
    size_t k;
    if (s->pos == s->len && !more(s)) wrong(s, "the data ends too soon");
    k = s->len - s->pos;
    if (k > want - n) k = want - n;
    memcpy(out + n, s->in + s->pos, k);
    s->pos += k; n += k;
  }
  for (i = n > WINDOW ? n - WINDOW : 0; i < n; i++) s->window[(w + i) % WINDOW] = out[i];
  s->left -= (unsigned)n;
  if (s->left == 0) s->mode = BLOCK;
  return n;
}

long inflate_read(struct inflate * s, unsigned char * out, size_t want)
{
  volatile size_t done = 0;
  if (s->mode == WRONG) return -1;
  if (setjmp(s->env)) return -1;
  while (done < want || s->mode != CODES) {
    size_t n = 0;
    switch (s->mode) {
    case HEADER: header(s); break;
    case BLOCK: block(s); break;
    case STORED: if (done == want && s->left > 0) return (long)done; n = stored(s, out + done, want - done); break;
    case CODES: n = codes(s, out + done, want - done); break;
    case TRAILER:
      if (take32(s) != s->crc) wrong(s, "the CRC-32 is not the trailer's");
      if (take32(s) != s->total) wrong(s, "the length is not the trailer's");
      s->mode = HEADER;
      break;
    case END: return (long)done;
    case WRONG: return -1;
    }
    if (n > 0) {
      s->crc = crc32(s->crc, out + done, n);
      if (!s->full && (uint64_t)s->total + n >= WINDOW) s->full = 1;
      s->total += (uint32_t)n;
      done += n;
    }
  }
  return (long)done;
}

const char * inflate_why(const struct inflate * s) { return s->why; }

struct inflate * inflate_new(const unsigned char * mem, size_t n, int fd)
{
  struct inflate * s = calloc(1, sizeof *s);
  if (!s) return NULL;
  s->fd = fd;
  s->first_member = 1;
  s->mode = HEADER;
  if (mem) { s->in = mem; s->len = n; }
  else if (!(s->buffer = malloc(INPUT))) { free(s); return NULL; }
  return s;
}

void inflate_free(struct inflate * s)
{
  if (s) { free(s->buffer); free(s); }
}
