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
 * compd: the compression service (registered as "comp", protocol comp/1,
 * module Comp on the OCaml side; doc/decisions/compd.md). A program sends
 * bytes and a coding; compd decodes them (gzip, deflate, zlib, raw
 * deflate with zlib 1.3.1; br with Brotli 1.1.0's decoder) up to a limit
 * it gives (a compression bomb stopped there), or encodes them (gzip,
 * zlib, raw: zlib's deflate). In C, a process of its own: a server's
 * answer is untrusted data.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "zlib.h"
#include <brotli/decode.h>

#define SERVICE  "comp"
#define PROTOCOL "comp/1"

static void send_reply(int ch, wire_writer * w)
{
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "compd: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * m)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, m);
  send_reply(ch, &w);
}

static const wire_request_doc requests[] = {
  { 1, "decode", "(coding:S,data:S,limit:I)", "data:S",
    "Bytes decoded: gzip, deflate (zlib or a bare stream, as servers send both), zlib, raw, br; "
    "an error past limit bytes of output (a compression bomb)." },
  { 1, "encode", "(coding:S,level:I,data:S)", "data:S",
    "Bytes encoded: gzip, zlib, raw (deflate), at level 0-9 (-1: zlib's default)." },
};

static void describe(int ch)
{
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "Compression (compd, in C, with zlib 1.3.1 and Brotli 1.1.0's decoder): gzip, deflate, zlib "
    "and br decoded up to a limit, gzip, zlib and deflate encoded, for Ariadne and any program.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

/* a growing output, at most [limit] bytes */
struct out { unsigned char * buf; size_t len, cap, limit; int over; };

static int out_room(struct out * o, size_t want)
{
  if (o->len + want > o->limit) { o->over = 1; return -1; }
  if (o->len + want > o->cap) {
    size_t c = o->cap ? o->cap : 65536;
    unsigned char * b;
    while (c < o->len + want) c *= 2;
    if (c > o->limit) c = o->limit;
    b = realloc(o->buf, c);
    if (!b) return -1;
    o->buf = b; o->cap = c;
  }
  return 0;
}

/* zlib's inflate: [wbits] 15 + 16 (gzip), 15 (zlib), -15 (raw); gzip's
   members one after the other */
static const char * inflate_into(const unsigned char * d, size_t n, int wbits, struct out * o)
{
  z_stream z;
  int r;
  memset(&z, 0, sizeof z);
  if (inflateInit2(&z, wbits) != Z_OK) return "compd: zlib cannot start";
  z.next_in = (unsigned char *)d;
  z.avail_in = (uInt)n;
  for (;;) {
    if (out_room(o, 65536) < 0) {
      /* the last bit of room up to the limit */
      if (o->over && o->len < o->limit && out_room(o, o->limit - o->len) == 0) o->over = 0;
      else { inflateEnd(&z); return o->over ? "more output than allowed" : "compd: out of memory"; }
    }
    z.next_out = o->buf + o->len;
    z.avail_out = (uInt)(o->cap - o->len);
    r = inflate(&z, Z_NO_FLUSH);
    o->len = o->cap - z.avail_out;
    if (r == Z_STREAM_END) {
      /* gzip: another member may follow */
      if (wbits > 15 && z.avail_in > 0) { inflateReset(&z); continue; }
      break;
    }
    if (r == Z_BUF_ERROR && z.avail_in == 0) { inflateEnd(&z); return "the data ends early"; }
    if (r != Z_OK && r != Z_BUF_ERROR) { inflateEnd(&z); return z.msg ? z.msg : "bad compressed data"; }
    if (o->len >= o->limit && z.avail_out == 0) { inflateEnd(&z); return "more output than allowed"; }
  }
  inflateEnd(&z);
  return NULL;
}

static const char * brotli_into(const unsigned char * d, size_t n, struct out * o)
{
  BrotliDecoderState * s = BrotliDecoderCreateInstance(NULL, NULL, NULL);
  size_t avail_in = n;
  const uint8_t * next_in = d;
  BrotliDecoderResult r;
  if (!s) return "compd: out of memory";
  do {
    size_t avail_out;
    uint8_t * next_out;
    if (out_room(o, 65536) < 0) {
      if (o->over && o->len < o->limit && out_room(o, o->limit - o->len) == 0) o->over = 0;
      else { BrotliDecoderDestroyInstance(s); return o->over ? "more output than allowed" : "compd: out of memory"; }
    }
    avail_out = o->cap - o->len;
    next_out = o->buf + o->len;
    r = BrotliDecoderDecompressStream(s, &avail_in, &next_in, &avail_out, &next_out, NULL);
    o->len = (size_t)(next_out - o->buf);
    if (r == BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT && o->len >= o->limit) {
      BrotliDecoderDestroyInstance(s);
      return "more output than allowed";
    }
  } while (r == BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT);
  BrotliDecoderDestroyInstance(s);
  if (r == BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT) return "the data ends early";
  if (r != BROTLI_DECODER_RESULT_SUCCESS) return "bad brotli data";
  return NULL;
}

static void decode(int ch, wire_reader * r)
{
  char coding[16];
  unsigned int dlen;
  const unsigned char * data;
  long long limit;
  struct out o = { NULL, 0, 0, 0, 0 };
  const char * err;
  wire_writer w;
  wire_get_cstring(r, coding, sizeof coding);
  data = (const unsigned char *)wire_get_string(r, &dlen);
  limit = wire_get_int(r);
  if (!wire_at_end(r) || r->error || limit < 0) { reply_error(ch, "malformed request"); return; }
  o.limit = (size_t)limit;
  if (!strcmp(coding, "gzip") || !strcmp(coding, "x-gzip")) err = inflate_into(data, dlen, 15 + 16, &o);
  else if (!strcmp(coding, "zlib")) err = inflate_into(data, dlen, 15, &o);
  else if (!strcmp(coding, "raw")) err = inflate_into(data, dlen, -15, &o);
  else if (!strcmp(coding, "deflate")) {
    /* zlib's wrapper, as RFC 9110 says; a bare stream, as some servers send */
    err = inflate_into(data, dlen, 15, &o);
    if (err && strcmp(err, "more output than allowed")) { o.len = 0; err = inflate_into(data, dlen, -15, &o); }
  }
  else if (!strcmp(coding, "br")) err = brotli_into(data, dlen, &o);
  else err = "compd: no such coding";
  if (err) { free(o.buf); reply_error(ch, err); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, o.buf ? (const char *)o.buf : "", (unsigned int)o.len);
  free(o.buf);
  send_reply(ch, &w);
}

static void encode(int ch, wire_reader * r)
{
  char coding[16];
  unsigned int dlen;
  const unsigned char * data;
  int level, wbits, ret;
  z_stream z;
  unsigned char * buf;
  uLong cap;
  wire_writer w;
  wire_get_cstring(r, coding, sizeof coding);
  level = (int)wire_get_int(r);
  data = (const unsigned char *)wire_get_string(r, &dlen);
  if (!wire_at_end(r) || r->error) { reply_error(ch, "malformed request"); return; }
  if (!strcmp(coding, "gzip")) wbits = 15 + 16;
  else if (!strcmp(coding, "zlib") || !strcmp(coding, "deflate")) wbits = 15;
  else if (!strcmp(coding, "raw")) wbits = -15;
  else { reply_error(ch, "compd: encodes gzip, zlib and raw"); return; }
  if (level < -1 || level > 9) level = -1;
  memset(&z, 0, sizeof z);
  if (deflateInit2(&z, level, Z_DEFLATED, wbits, 8, Z_DEFAULT_STRATEGY) != Z_OK) { reply_error(ch, "compd: zlib cannot start"); return; }
  cap = deflateBound(&z, dlen) + 32;
  buf = malloc(cap);
  if (!buf) { deflateEnd(&z); reply_error(ch, "compd: out of memory"); return; }
  z.next_in = (unsigned char *)data; z.avail_in = dlen;
  z.next_out = buf; z.avail_out = (uInt)cap;
  ret = deflate(&z, Z_FINISH);
  if (ret != Z_STREAM_END) { deflateEnd(&z); free(buf); reply_error(ch, "compd: deflate failed"); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, buf, (unsigned int)z.total_out);
  deflateEnd(&z);
  free(buf);
  send_reply(ch, &w);
}

static void handle(int ch, const char * msg, unsigned int len)
{
  wire_reader r;
  unsigned int n;
  const char * id;
  long long kind;
  wire_reader_init(&r, msg, len);
  id = wire_get_string(&r, &n);
  if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n) && wire_at_end(&r)) {
    describe(ch);
    return;
  }
  if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
    reply_error(ch, "protocol: compd speaks " PROTOCOL);
    return;
  }
  kind = wire_get_int(&r);
  if (kind == 0) decode(ch, &r);
  else if (kind == 1) encode(ch, &r);
  else reply_error(ch, "compd: unknown request");
}

int main(void)
{
  int port = mynos_registryRegister(SERVICE);
  if (port < 0) {
    mynos_log("compd: cannot register (%d)\n", port);
    return 1;
  }
  mynos_log("compd: gzip, deflate, zlib, br; service %s\n", SERVICE);
  for (;;) {
    mynos_msg_t * m;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 5000) < 0) { mynos_freeChannel(ch); continue; }
    handle(ch, m->start, m->size);
    mynos_freeMsg(&m);
  }
  return 0;
}
