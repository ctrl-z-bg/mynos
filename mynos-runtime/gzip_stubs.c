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
 * gzip_stubs.c: a gzip file (RFC 1952) decompressed, for module Gzip
 * (mynos-lib/ocaml/gzip.ml): pkg's native archives, .tar.gz
 * (doc/decisions/binary-packages.md). DEFLATE (RFC 1951) after Mark
 * Adler's puff.c: canonical Huffman codes decoded a bit at a time, the
 * output written into a string of the length the file's trailer gives
 * (ISIZE), then its CRC-32 checked. In C, not OCaml: pkg's bytecode
 * decoding megabytes a bit at a time was too slow on a Raspberry Pi.
 * A primitive of its own (caml_mynos_gunzip), linked only by the
 * system's programs (pkg), as caml_mynos_machine.
 */

#include <string.h>
#include <setjmp.h>
#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/fail.h>

#define MAXBITS 15
#define MAXLCODES 286
#define MAXDCODES 30
#define MAXCODES (MAXLCODES + MAXDCODES)
#define FIXLCODES 288

struct state {
  const unsigned char * in;
  size_t inlen, incnt;
  unsigned char * out;
  size_t outlen, outcnt;
  unsigned int bitbuf, bitcnt;
  jmp_buf env;
  const char * why;
};

static void fail(struct state * s, const char * why)
{
  s->why = why;
  longjmp(s->env, 1);
}

static int bits(struct state * s, int need)
{
  unsigned long val = s->bitbuf;
  while (s->bitcnt < (unsigned)need) {
    if (s->incnt == s->inlen) fail(s, "the data ends too soon");
    val |= (unsigned long)s->in[s->incnt++] << s->bitcnt;
    s->bitcnt += 8;
  }
  s->bitbuf = (unsigned int)(val >> need);
  s->bitcnt -= need;
  return (int)(val & ((1UL << need) - 1));
}

static void stored(struct state * s)
{
  unsigned len;
  s->bitbuf = 0;
  s->bitcnt = 0;
  if (s->incnt + 4 > s->inlen) fail(s, "the data ends too soon");
  len = s->in[s->incnt] | (s->in[s->incnt + 1] << 8);
  if (s->in[s->incnt + 2] != (~len & 0xff) || s->in[s->incnt + 3] != ((~len >> 8) & 0xff))
    fail(s, "a stored block's length is not its complement's");
  s->incnt += 4;
  if (s->incnt + len > s->inlen) fail(s, "the data ends too soon");
  if (s->outcnt + len > s->outlen) fail(s, "more data than the trailer says");
  memcpy(s->out + s->outcnt, s->in + s->incnt, len);
  s->outcnt += len;
  s->incnt += len;
}

struct huffman { short * count; short * symbol; };

static int decode(struct state * s, const struct huffman * h)
{
  int code = 0, first = 0, index = 0, len, count;
  for (len = 1; len <= MAXBITS; len++) {
    code |= bits(s, 1);
    count = h->count[len];
    if (code - count < first) return h->symbol[index + (code - first)];
    index += count;
    first += count;
    first <<= 1;
    code <<= 1;
  }
  fail(s, "a code that is not in its table");
  return 0;
}

/* the table of a code from the lengths of its symbols: 0 if complete, >0
   if incomplete, <0 if over-subscribed */
static int construct(struct huffman * h, const short * length, int n)
{
  int symbol, len, left;
  short offs[MAXBITS + 1];
  for (len = 0; len <= MAXBITS; len++) h->count[len] = 0;
  for (symbol = 0; symbol < n; symbol++) h->count[length[symbol]]++;
  if (h->count[0] == n) return 0;
  left = 1;
  for (len = 1; len <= MAXBITS; len++) {
    left <<= 1;
    left -= h->count[len];
    if (left < 0) return left;
  }
  offs[1] = 0;
  for (len = 1; len < MAXBITS; len++) offs[len + 1] = offs[len] + h->count[len];
  for (symbol = 0; symbol < n; symbol++)
    if (length[symbol] != 0) h->symbol[offs[length[symbol]]++] = (short)symbol;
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

static void codes(struct state * s, const struct huffman * lencode,
                  const struct huffman * distcode)
{
  int symbol, len;
  unsigned dist;
  for (;;) {
    symbol = decode(s, lencode);
    if (symbol < 256) {
      if (s->outcnt == s->outlen) fail(s, "more data than the trailer says");
      s->out[s->outcnt++] = (unsigned char)symbol;
    } else if (symbol > 256) {
      symbol -= 257;
      if (symbol >= 29) fail(s, "a bad length code");
      len = lbase[symbol] + bits(s, lext[symbol]);
      symbol = decode(s, distcode);
      if (symbol < 0 || symbol >= 30) fail(s, "a bad distance code");
      dist = dbase[symbol] + bits(s, dext[symbol]);
      if (dist > s->outcnt) fail(s, "a distance before the start");
      if (s->outcnt + len > s->outlen) fail(s, "more data than the trailer says");
      while (len--) {
        s->out[s->outcnt] = s->out[s->outcnt - dist];
        s->outcnt++;
      }
    } else
      return;                                   /* the block's end */
  }
}

static void fixed(struct state * s)
{
  static int built = 0;
  static short lencnt[MAXBITS + 1], lensym[FIXLCODES];
  static short distcnt[MAXBITS + 1], distsym[MAXDCODES];
  static struct huffman lencode, distcode;
  if (!built) {
    short lengths[FIXLCODES];
    int symbol;
    lencode.count = lencnt; lencode.symbol = lensym;
    distcode.count = distcnt; distcode.symbol = distsym;
    for (symbol = 0; symbol < 144; symbol++) lengths[symbol] = 8;
    for (; symbol < 256; symbol++) lengths[symbol] = 9;
    for (; symbol < 280; symbol++) lengths[symbol] = 7;
    for (; symbol < FIXLCODES; symbol++) lengths[symbol] = 8;
    construct(&lencode, lengths, FIXLCODES);
    for (symbol = 0; symbol < MAXDCODES; symbol++) lengths[symbol] = 5;
    construct(&distcode, lengths, MAXDCODES);
    built = 1;
  }
  codes(s, &lencode, &distcode);
}

static void dynamic(struct state * s)
{
  int nlen, ndist, ncode, index, err;
  short lengths[MAXCODES];
  short lencnt[MAXBITS + 1], lensym[MAXLCODES];
  short distcnt[MAXBITS + 1], distsym[MAXDCODES];
  struct huffman lencode = { lencnt, lensym }, distcode = { distcnt, distsym };
  static const short order[19] = {
    16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 };

  nlen = bits(s, 5) + 257;
  ndist = bits(s, 5) + 1;
  ncode = bits(s, 4) + 4;
  if (nlen > MAXLCODES || ndist > MAXDCODES) fail(s, "too many codes");
  for (index = 0; index < ncode; index++) lengths[order[index]] = (short)bits(s, 3);
  for (; index < 19; index++) lengths[order[index]] = 0;
  if (construct(&lencode, lengths, 19) != 0) fail(s, "an incomplete code of lengths");
  index = 0;
  while (index < nlen + ndist) {
    int symbol = decode(s, &lencode), len;
    if (symbol < 16)
      lengths[index++] = (short)symbol;
    else {
      len = 0;
      if (symbol == 16) {
        if (index == 0) fail(s, "a repeat with nothing to repeat");
        len = lengths[index - 1];
        symbol = 3 + bits(s, 2);
      } else if (symbol == 17)
        symbol = 3 + bits(s, 3);
      else
        symbol = 11 + bits(s, 7);
      if (index + symbol > nlen + ndist) fail(s, "too many lengths");
      while (symbol--) lengths[index++] = (short)len;
    }
  }
  if (lengths[256] == 0) fail(s, "no end-of-block code");
  err = construct(&lencode, lengths, nlen);
  if (err && (err < 0 || nlen != lencode.count[0] + lencode.count[1]))
    fail(s, "an incomplete code of literals and lengths");
  err = construct(&distcode, lengths + nlen, ndist);
  if (err && (err < 0 || ndist != distcode.count[0] + distcode.count[1]))
    fail(s, "an incomplete code of distances");
  codes(s, &lencode, &distcode);
}

static unsigned long crc32(const unsigned char * p, size_t n)
{
  static unsigned long table[256];
  static int made = 0;
  unsigned long c = 0xffffffffUL;
  size_t i;
  if (!made) {
    unsigned long k, v;
    int b;
    for (k = 0; k < 256; k++) {
      v = k;
      for (b = 0; b < 8; b++) v = v & 1 ? 0xedb88320UL ^ (v >> 1) : v >> 1;
      table[k] = v;
    }
    made = 1;
  }
  for (i = 0; i < n; i++) c = table[(c ^ p[i]) & 0xff] ^ (c >> 8);
  return c ^ 0xffffffffUL;
}

static unsigned long le32(const unsigned char * p)
{
  return (unsigned long)p[0] | ((unsigned long)p[1] << 8)
    | ((unsigned long)p[2] << 16) | ((unsigned long)p[3] << 24);
}

/* Gzip.decompress: the gzip file's contents (one member), or Failure
   with what is wrong */
CAMLprim value caml_mynos_gunzip(value data)
{
  CAMLparam1(data);
  CAMLlocal1(out);
  struct state s;
  size_t n = caml_string_length(data), pos = 10;
  const unsigned char * in = (const unsigned char *)String_val(data);
  int flags, last;

  if (n < 18 || in[0] != 0x1f || in[1] != 0x8b) caml_failwith("not a gzip file");
  if (in[2] != 8) caml_failwith("a gzip file not compressed by DEFLATE");
  flags = in[3];
  if (flags & 0xe0) caml_failwith("a gzip file with unknown flags");
  if (flags & 4) {                              /* FEXTRA */
    if (pos + 2 > n) caml_failwith("the gzip header ends too soon");
    pos += 2 + (in[pos] | (in[pos + 1] << 8));
  }
  if (flags & 8) { while (pos < n && in[pos]) pos++; pos++; }   /* FNAME */
  if (flags & 16) { while (pos < n && in[pos]) pos++; pos++; }  /* FCOMMENT */
  if (flags & 2) pos += 2;                                      /* FHCRC */
  if (pos + 8 > n) caml_failwith("the gzip header ends too soon");

  /* the output: the trailer's ISIZE bytes (the contents' length, modulo
     2^32: a package is much smaller) */
  out = caml_alloc_string(le32(in + n - 4));
  in = (const unsigned char *)String_val(data);   /* (the GC may have moved it) */

  memset(&s, 0, sizeof s);
  s.in = in + pos;
  s.inlen = n - 8 - pos;
  s.out = (unsigned char *)Bytes_val(out);
  s.outlen = caml_string_length(out);
  if (setjmp(s.env)) caml_failwith(s.why);
  do {
    int type;
    last = bits(&s, 1);
    type = bits(&s, 2);
    if (type == 0) stored(&s);
    else if (type == 1) fixed(&s);
    else if (type == 2) dynamic(&s);
    else fail(&s, "a block of an unknown type");
  } while (!last);
  if (s.outcnt != s.outlen) caml_failwith("less data than the trailer says");
  if (crc32(s.out, s.outlen) != le32(in + n - 8)) caml_failwith("the CRC-32 is not the trailer's");
  CAMLreturn(out);
}
