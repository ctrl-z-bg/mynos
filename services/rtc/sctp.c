/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* sctp.c: SCTP for data channels (sctp.h): RFC 9260's association and
   its DATA, RFC 3758's FORWARD TSN, RFC 6525's stream reset */

#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "sctp.h"
#include "dtls.h"

#define MTU 1191                    /* an SCTP packet's most: Chrome's, IPv6's 1280 less IPv6's,
                                       UDP's and DTLS's (its SCTP drops bigger ones) */
#define FRAG ((MTU - 12 - 16) & ~3) /* a DATA chunk's payload: less the common and DATA headers,
                                       a multiple of 4 (the chunk's padding within the MTU) */
#define RWND (1 << 20)              /* the bytes held for reassembly: the window offered */
#define QUEUE_MAX (8 << 20)         /* the bytes queued to send */
#define MAP 8192                    /* TSNs tracked above the cumulative one */
#define RTO_INIT 1000
#define RTO_MIN 200
#define RTO_MAX 10000
#define INIT_TRIES 8
#define COOKIE_MAGIC 0x4D795343u    /* "MySC" */

/* chunk types (RFC 9260 3.2, RFC 3758, RFC 6525) */
enum { C_DATA = 0, C_INIT = 1, C_INIT_ACK = 2, C_SACK = 3, C_HEARTBEAT = 4, C_HEARTBEAT_ACK = 5, C_ABORT = 6,
       C_SHUTDOWN = 7, C_SHUTDOWN_ACK = 8, C_ERROR = 9, C_COOKIE_ECHO = 10, C_COOKIE_ACK = 11,
       C_SHUTDOWN_COMPLETE = 14, C_RECONFIG = 130, C_FORWARD_TSN = 192 };
/* DATA's flags */
enum { F_E = 1, F_B = 2, F_U = 4, F_I = 8 };
enum { S_CLOSED, S_COOKIE_WAIT, S_COOKIE_ECHOED, S_ESTABLISHED };

struct out_chunk {
  struct out_chunk * next;
  uint32_t tsn, ppid, msg;
  uint16_t stream, ssn;
  uint8_t flags;
  int len, sent, acked, abandoned, rtx, missing, fast, max_rtx, max_ms;
  long long born, sent_at;
  uint8_t data[];
};

struct in_chunk {
  struct in_chunk * next;
  uint32_t tsn, ppid;
  uint16_t stream, ssn;
  uint8_t flags;
  int len;
  uint8_t data[];
};

#define RESETS 64

struct sctp {
  struct sctp_callbacks cb;
  void * arg;
  int state, pr;                    /* pr: the peer takes FORWARD TSN */
  uint32_t my_tag, peer_tag, my_tsn0, peer_tsn0, next_tsn, msgs;
  /* sending */
  struct out_chunk * outq, * outq_tail;
  long queued;
  uint32_t cum_ack, adv_ack, peer_rwnd;
  int cwnd, ssthresh, rto, have_rtt, forward_owed;
  long long srtt, rttvar, t3;
  uint16_t out_ssn[SCTP_STREAMS];
  /* receiving */
  struct in_chunk * inq;
  long held;
  uint32_t cum_in, max_in;
  uint8_t seen[MAP];
  int sack_owed;
  uint16_t in_ssn[SCTP_STREAMS];
  /* the start: INIT or COOKIE ECHO again until answered */
  long long init_at;
  int init_tries, init_rto;
  uint8_t cookie[64];
  int cookie_len;
  /* streams reset (RFC 6525): ours in flight, those waiting, the peer's */
  int rc_pending, rc_n, rc_tries;
  uint32_t rc_seq, my_req_seq, peer_req_seq, last_resp_seq, last_result;
  uint16_t rc_streams[RESETS], waiting[RESETS];
  int nwaiting, have_last_resp;
  long long rc_at;
};

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static int lt(uint32_t a, uint32_t b) { return (int32_t)(a - b) < 0; }
static int le(uint32_t a, uint32_t b) { return (int32_t)(a - b) <= 0; }
static uint32_t be32(const uint8_t * p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static uint16_t be16(const uint8_t * p) { return (uint16_t)(p[0] << 8 | p[1]); }
static void put32(uint8_t * p, uint32_t v) { p[0] = v >> 24; p[1] = v >> 16; p[2] = v >> 8; p[3] = v; }
static void put16(uint8_t * p, uint16_t v) { p[0] = v >> 8; p[1] = (uint8_t)v; }

/* CRC32c (RFC 9260 appendix A), the packet's checksum, little-endian */
static uint32_t crc_table[256];
static uint32_t crc32c(const uint8_t * p, int n)
{
  uint32_t c = 0xFFFFFFFFu;
  if (!crc_table[1]) {
    uint32_t i, k, v;
    for (i = 0; i < 256; i++) { v = i; for (k = 0; k < 8; k++) v = v & 1 ? (v >> 1) ^ 0x82F63B78u : v >> 1; crc_table[i] = v; }
  }
  while (n--) c = crc_table[(c ^ *p++) & 0xFF] ^ (c >> 8);
  return ~c;
}

/* ---- packets out ---- */

struct pkt { uint8_t b[MTU + 64]; int n; };

static void begin(struct pkt * k, uint32_t vtag)
{
  put16(k->b, SCTP_PORT); put16(k->b + 2, SCTP_PORT);
  put32(k->b + 4, vtag); put32(k->b + 8, 0);
  k->n = 12;
}

/* a chunk's header, its value after (len: the value's), padded to 4 */
static uint8_t * chunk(struct pkt * k, int type, int flags, int len)
{
  uint8_t * c = k->b + k->n;
  c[0] = (uint8_t)type; c[1] = (uint8_t)flags; put16(c + 2, (uint16_t)(4 + len));
  memset(c + 4 + len, 0, (size_t)((4 - len % 4) % 4));
  k->n += 4 + len + (4 - len % 4) % 4;
  return c + 4;
}

static void send_pkt(struct sctp * s, struct pkt * k)
{
  uint32_t c;
  put32(k->b + 8, 0);
  c = crc32c(k->b, k->n);
  k->b[8] = (uint8_t)c; k->b[9] = (uint8_t)(c >> 8); k->b[10] = (uint8_t)(c >> 16); k->b[11] = (uint8_t)(c >> 24);
  s->cb.out(s->arg, k->b, k->n);
}

/* INIT and INIT ACK: our tag, window, streams, first TSN; FORWARD TSN
   and RE-CONFIG supported; INIT ACK's cookie: what COOKIE ECHO needs */
static void send_init(struct sctp * s, int ack)
{
  struct pkt k;
  uint8_t * v;
  int len = 16 + 8 + 4 + (ack ? 4 + 20 : 0);
  begin(&k, ack ? s->peer_tag : 0);
  v = chunk(&k, ack ? C_INIT_ACK : C_INIT, 0, len);
  put32(v, s->my_tag); put32(v + 4, RWND); put16(v + 8, SCTP_STREAMS); put16(v + 10, SCTP_STREAMS); put32(v + 12, s->my_tsn0);
  put16(v + 16, 0x8008); put16(v + 18, 6); v[20] = C_RECONFIG; v[21] = C_FORWARD_TSN; v[22] = v[23] = 0;  /* (supported extensions) */
  put16(v + 24, 0xC000); put16(v + 26, 4);                                                                 /* (forward TSN supported) */
  if (ack) {
    put16(v + 28, 7); put16(v + 30, 24);                                                                   /* (state cookie) */
    put32(v + 32, COOKIE_MAGIC); put32(v + 36, s->peer_tag); put32(v + 40, s->peer_tsn0); put32(v + 44, s->peer_rwnd);
    put32(v + 48, s->my_tag);
  }
  send_pkt(s, &k);
}

static void send_simple(struct sctp * s, int type)
{
  struct pkt k;
  begin(&k, s->peer_tag);
  chunk(&k, type, 0, 0);
  send_pkt(s, &k);
}

static void send_cookie_echo(struct sctp * s)
{
  struct pkt k;
  begin(&k, s->peer_tag);
  memcpy(chunk(&k, C_COOKIE_ECHO, 0, s->cookie_len), s->cookie, (size_t)s->cookie_len);
  send_pkt(s, &k);
}

/* SACK: the cumulative TSN, the window left, the gap blocks above it */
static void send_sack(struct sctp * s)
{
  struct pkt k;
  uint8_t * v, blocks[4 * 64];
  int nb = 0;
  uint32_t t = s->cum_in + 1;
  long w = RWND - s->held;
  while (le(t, s->max_in) && nb < 64) {
    uint32_t start;
    while (le(t, s->max_in) && !s->seen[t % MAP]) t++;
    if (lt(s->max_in, t)) break;
    start = t;
    while (le(t, s->max_in) && s->seen[t % MAP]) t++;
    put16(blocks + 4 * nb, (uint16_t)(start - s->cum_in)); put16(blocks + 4 * nb + 2, (uint16_t)(t - 1 - s->cum_in));
    nb++;
  }
  begin(&k, s->peer_tag);
  v = chunk(&k, C_SACK, 0, 12 + 4 * nb);
  put32(v, s->cum_in); put32(v + 4, (uint32_t)(w < 0 ? 0 : w)); put16(v + 8, (uint16_t)nb); put16(v + 10, 0);
  memcpy(v + 12, blocks, (size_t)(4 * nb));
  send_pkt(s, &k);
  s->sack_owed = 0;
}

static void send_data(struct sctp * s, struct out_chunk * c)
{
  struct pkt k;
  uint8_t * v;
  begin(&k, s->peer_tag);
  v = chunk(&k, C_DATA, c->flags, 12 + c->len);
  put32(v, c->tsn); put16(v + 4, c->stream); put16(v + 6, c->ssn); put32(v + 8, c->ppid);
  memcpy(v + 12, c->data, (size_t)c->len);
  send_pkt(s, &k);
  c->sent = 1;
  c->sent_at = now_ms();
  if (!s->t3) s->t3 = c->sent_at + s->rto;
}

/* FORWARD TSN: the peer's cumulative TSN moved past what was abandoned,
   and the ordered streams' last sequence numbers skipped */
static void send_forward(struct sctp * s)
{
  struct pkt k;
  uint8_t * v, pairs[4 * 64];
  int np = 0, i;
  struct out_chunk * c;
  for (c = s->outq; c && le(c->tsn, s->adv_ack); c = c->next)
    if (c->abandoned && !(c->flags & F_U)) {
      for (i = 0; i < np && be16(pairs + 4 * i) != c->stream; i++) ;
      if (i == np && np < 64) np++;
      if (i < np) { put16(pairs + 4 * i, c->stream); put16(pairs + 4 * i + 2, c->ssn); }
    }
  begin(&k, s->peer_tag);
  v = chunk(&k, C_FORWARD_TSN, 0, 4 + 4 * np);
  put32(v, s->adv_ack);
  memcpy(v + 4, pairs, (size_t)(4 * np));
  send_pkt(s, &k);
  s->forward_owed = 0;
}

/* RE-CONFIG: our outgoing streams' reset request (RFC 6525 4.1), or the
   answer to the peer's (4.4) */
static void send_reset_request(struct sctp * s)
{
  struct pkt k;
  uint8_t * v;
  int i, len = 16 + 2 * s->rc_n;
  begin(&k, s->peer_tag);
  v = chunk(&k, C_RECONFIG, 0, len + (len % 4 ? 2 : 0));
  put16(v, 13); put16(v + 2, (uint16_t)len);
  put32(v + 4, s->rc_seq); put32(v + 8, s->peer_req_seq - 1); put32(v + 12, s->next_tsn - 1);
  for (i = 0; i < s->rc_n; i++) put16(v + 16 + 2 * i, s->rc_streams[i]);
  if (len % 4) v[len] = v[len + 1] = 0;
  send_pkt(s, &k);
  s->rc_at = now_ms();
}

static void send_reset_response(struct sctp * s, uint32_t seq, uint32_t result)
{
  struct pkt k;
  uint8_t * v;
  begin(&k, s->peer_tag);
  v = chunk(&k, C_RECONFIG, 0, 12);
  put16(v, 16); put16(v + 2, 12); put32(v + 4, seq); put32(v + 8, result);
  send_pkt(s, &k);
}

/* ---- sending ---- */

static void abandon(struct sctp * s, struct out_chunk * c0)
{
  struct out_chunk * c;
  for (c = s->outq; c; c = c->next)
    if (c->msg == c0->msg && !c->abandoned && !c->acked) { c->abandoned = 1; s->queued -= c->len; }
  s->forward_owed = 1;
}

/* (partial reliability: a message past its retransmissions or its
   lifetime, if the peer takes FORWARD TSN) */
static int expired(struct sctp * s, struct out_chunk * c, long long now)
{
  if (!s->pr || c->abandoned || c->acked) return 0;
  return (c->max_rtx >= 0 && c->rtx > c->max_rtx) || (c->max_ms >= 0 && now - c->born > c->max_ms);
}

static void advance_ack_point(struct sctp * s)
{
  struct out_chunk * c;
  uint32_t a = s->cum_ack;
  for (c = s->outq; c; c = c->next) {
    if (le(c->tsn, a)) continue;
    if (c->tsn == a + 1 && (c->acked || c->abandoned)) a++;
    else break;
  }
  s->adv_ack = a;
  if (lt(s->cum_ack, s->adv_ack)) s->forward_owed = 1;
}

static void transmit(struct sctp * s)
{
  struct out_chunk * c;
  long long now = now_ms();
  long flight = 0;
  if (s->state != S_ESTABLISHED) return;
  for (c = s->outq; c; c = c->next) {
    if (c->fast && !c->acked && !c->abandoned) {
      c->rtx++;
      c->missing = 0;
      if (expired(s, c, now)) abandon(s, c);
      else send_data(s, c);
    }
    c->fast = 0;
  }
  advance_ack_point(s);
  if (s->forward_owed && lt(s->cum_ack, s->adv_ack)) send_forward(s);
  s->forward_owed = 0;
  for (c = s->outq; c; c = c->next) if (c->sent && !c->acked && !c->abandoned) flight += c->len;
  for (c = s->outq; c; c = c->next) {
    if (c->sent || c->abandoned) continue;
    if (expired(s, c, now)) { abandon(s, c); continue; }
    if (flight > 0 && (flight + c->len > s->cwnd || flight + c->len > (long)s->peer_rwnd)) break;
    send_data(s, c);
    flight += c->len;
  }
  if (s->forward_owed) { advance_ack_point(s); if (lt(s->cum_ack, s->adv_ack)) send_forward(s); s->forward_owed = 0; }
}

int sctp_send(struct sctp * s, int stream, uint32_t ppid, const uint8_t * data, int len, int unordered, int max_rtx, int max_ms)
{
  int off = 0;
  uint32_t msg = ++s->msgs;
  long long now = now_ms();
  if (stream < 0 || stream >= SCTP_STREAMS || len < 1 || len > SCTP_MAX_MESSAGE || s->queued + len > QUEUE_MAX) return -1;
  while (off < len) {
    int n = len - off < FRAG ? len - off : FRAG;
    struct out_chunk * c = calloc(1, sizeof *c + (size_t)n);
    if (!c) return -1;
    c->tsn = s->next_tsn++; c->ppid = ppid; c->msg = msg; c->stream = (uint16_t)stream;
    c->ssn = unordered ? 0 : s->out_ssn[stream];
    c->flags = (uint8_t)((unordered ? F_U : 0) | (off == 0 ? F_B : 0) | (off + n == len ? F_E : 0));
    c->len = n; c->max_rtx = max_rtx; c->max_ms = max_ms; c->born = now;
    memcpy(c->data, data + off, (size_t)n);
    if (s->outq_tail) s->outq_tail->next = c; else s->outq = c;
    s->outq_tail = c;
    s->queued += n;
    off += n;
  }
  if (!unordered) s->out_ssn[stream]++;
  transmit(s);
  return 0;
}

long sctp_buffered(struct sctp * s, int stream)
{
  struct out_chunk * c;
  long n = 0;
  for (c = s->outq; c; c = c->next) if (c->stream == stream && !c->acked && !c->abandoned) n += c->len;
  return n;
}

static void sack_in(struct sctp * s, const uint8_t * v, int len)
{
  uint32_t cum, highest;
  int nb, i, acked = 0, loss = 0;
  long long now = now_ms(), sample = -1;
  struct out_chunk * c;
  if (len < 12) return;
  cum = be32(v); nb = be16(v + 8);
  if (len < 12 + 4 * nb || lt(cum, s->cum_ack)) return;
  s->peer_rwnd = be32(v + 4);
  /* (acknowledged up to cum: off the queue; the RTT from one never sent again) */
  while (s->outq && le(s->outq->tsn, cum)) {
    c = s->outq;
    if (!c->acked && !c->abandoned) { acked += c->len; s->queued -= c->len; if (c->rtx == 0 && c->sent) sample = now - c->sent_at; }
    s->outq = c->next;
    free(c);
  }
  if (!s->outq) s->outq_tail = NULL;
  if (lt(s->cum_ack, cum)) { s->cum_ack = cum; s->t3 = 0; }
  highest = cum;
  for (i = 0; i < nb; i++) {
    uint32_t a = cum + be16(v + 12 + 4 * i), b = cum + be16(v + 14 + 4 * i);
    for (c = s->outq; c; c = c->next)
      if (le(a, c->tsn) && le(c->tsn, b) && !c->acked) { c->acked = 1; if (!c->abandoned) { acked += c->len; s->queued -= c->len; } }
    if (lt(highest, b)) highest = b;
  }
  /* (fast retransmit: three reports of a TSN missing below an acknowledged one) */
  for (c = s->outq; c; c = c->next)
    if (c->sent && !c->acked && !c->abandoned && lt(c->tsn, highest) && ++c->missing == 3) { c->fast = 1; loss = 1; }
  if (sample >= 0) {
    if (!s->have_rtt) { s->srtt = sample; s->rttvar = sample / 2; s->have_rtt = 1; }
    else { long long d = s->srtt - sample; s->rttvar = (3 * s->rttvar + (d < 0 ? -d : d)) / 4; s->srtt = (7 * s->srtt + sample) / 8; }
    s->rto = (int)(s->srtt + 4 * s->rttvar);
    if (s->rto < RTO_MIN) s->rto = RTO_MIN;
    if (s->rto > RTO_MAX) s->rto = RTO_MAX;
  }
  if (loss) { s->ssthresh = s->cwnd / 2 > 4 * MTU ? s->cwnd / 2 : 4 * MTU; s->cwnd = s->ssthresh; }
  else if (acked) s->cwnd += s->cwnd <= s->ssthresh ? (acked < MTU ? acked : MTU) : MTU * MTU / s->cwnd + 1;
  for (c = s->outq; c && (c->acked || c->abandoned || !c->sent); c = c->next) ;
  if (c && !s->t3) s->t3 = now + s->rto;
  if (!c) s->t3 = 0;
  advance_ack_point(s);
  transmit(s);
}

/* ---- receiving ---- */

/* a complete message from *pp: its last chunk's, or NULL */
static struct in_chunk * complete(struct in_chunk * c)
{
  struct in_chunk * e;
  if (!(c->flags & F_B)) return NULL;
  for (e = c; !(e->flags & F_E); e = e->next)
    if (!e->next || e->next->tsn != e->tsn + 1 || e->next->stream != c->stream || (e->next->flags & F_B)) return NULL;
  return e;
}

/* the message from *pp to e given to the page, its chunks freed */
static void consume(struct sctp * s, struct in_chunk ** pp, struct in_chunk * e)
{
  struct in_chunk * x = *pp, * nx;
  long total = 0, off = 0;
  int stream = x->stream;
  uint32_t ppid = x->ppid;
  uint8_t * buf;
  for (nx = x; ; nx = nx->next) { total += nx->len; if (nx == e) break; }
  buf = malloc((size_t)total + 1);
  *pp = e->next;
  for (;;) {
    nx = x->next;
    if (buf) memcpy(buf + off, x->data, (size_t)x->len);
    off += x->len;
    s->held -= x->len;
    if (x == e) { free(x); break; }
    free(x);
    x = nx;
  }
  if (buf) { s->cb.message(s->arg, stream, ppid, buf, (int)total); free(buf); }
}

/* the messages complete: unordered ones at once, ordered ones in their
   stream's order */
static void deliver(struct sctp * s)
{
  int again = 1;
  while (again) {
    struct in_chunk ** pp, * c, * e;
    again = 0;
    for (pp = &s->inq; (c = *pp); pp = &c->next) {
      if (!(e = complete(c))) continue;
      if (!(c->flags & F_U) && c->ssn != s->in_ssn[c->stream]) continue;
      if (!(c->flags & F_U)) s->in_ssn[c->stream]++;
      consume(s, pp, e);
      again = 1;
      break;
    }
  }
}

/* (FORWARD TSN, RFC 3758 3.6: an ordered stream's held messages up to
   the sequence number skipped to given first, in their order) */
static void deliver_upto(struct sctp * s, int stream, uint16_t last)
{
  for (;;) {
    struct in_chunk ** pp, ** best = NULL, * c, * e, * be = NULL;
    for (pp = &s->inq; (c = *pp); pp = &c->next)
      if (c->stream == stream && !(c->flags & F_U) && (int16_t)(c->ssn - last) <= 0 && (e = complete(c))
          && (!best || (int16_t)(c->ssn - (*best)->ssn) < 0)) { best = pp; be = e; }
    if (!best) return;
    s->in_ssn[stream] = (uint16_t)((*best)->ssn + 1);
    consume(s, best, be);
  }
}

static void data_in(struct sctp * s, int flags, const uint8_t * v, int len)
{
  uint32_t tsn;
  struct in_chunk * c, ** pp;
  int n = len - 12, stream;
  if (n < 1) return;
  tsn = be32(v); stream = be16(v + 4);
  s->sack_owed = 1;
  if (le(tsn, s->cum_in) || (lt(tsn, s->cum_in + MAP) && s->seen[tsn % MAP])) return;   /* (a duplicate) */
  if (!lt(tsn, s->cum_in + MAP) || stream >= SCTP_STREAMS || s->held + n > RWND) return;
  if (!(c = malloc(sizeof *c + (size_t)n))) return;
  c->tsn = tsn; c->stream = (uint16_t)stream; c->ssn = be16(v + 6); c->ppid = be32(v + 8); c->flags = (uint8_t)flags; c->len = n;
  memcpy(c->data, v + 12, (size_t)n);
  for (pp = &s->inq; *pp && lt((*pp)->tsn, tsn); pp = &(*pp)->next) ;
  c->next = *pp; *pp = c;
  s->held += n;
  s->seen[tsn % MAP] = 1;
  if (lt(s->max_in, tsn)) s->max_in = tsn;
  while (s->seen[(s->cum_in + 1) % MAP] && le(s->cum_in + 1, s->max_in)) { s->seen[(s->cum_in + 1) % MAP] = 0; s->cum_in++; }
}

/* FORWARD TSN: what the peer abandoned skipped */
static void forward_in(struct sctp * s, const uint8_t * v, int len)
{
  uint32_t nc;
  int i;
  struct in_chunk ** pp, * c;
  if (len < 4) return;
  nc = be32(v);
  if (le(nc, s->cum_in)) { s->sack_owed = 1; return; }
  while (lt(s->cum_in, nc)) { s->cum_in++; s->seen[s->cum_in % MAP] = 0; }
  if (lt(s->max_in, s->cum_in)) s->max_in = s->cum_in;
  while (s->seen[(s->cum_in + 1) % MAP] && le(s->cum_in + 1, s->max_in)) { s->seen[(s->cum_in + 1) % MAP] = 0; s->cum_in++; }
  /* (the streams' held messages up to what was skipped, then the next
     sequence number; unordered complete ones too; what is left of the
     skipped TSNs, fragments of abandoned messages, dropped) */
  for (i = 0; 4 + 4 * i + 4 <= len; i++) {
    int st = be16(v + 4 + 4 * i);
    uint16_t ssn = be16(v + 6 + 4 * i);
    if (st >= SCTP_STREAMS || (int16_t)(ssn - s->in_ssn[st]) < 0) continue;
    deliver_upto(s, st, ssn);
    s->in_ssn[st] = (uint16_t)(ssn + 1);
  }
  deliver(s);
  for (pp = &s->inq; (c = *pp);)
    if (le(c->tsn, nc)) { *pp = c->next; s->held -= c->len; free(c); }
    else pp = &c->next;
  s->sack_owed = 1;
}

static void start_reset(struct sctp * s)
{
  int i;
  if (s->rc_pending || !s->nwaiting || s->state != S_ESTABLISHED) return;
  s->rc_pending = 1; s->rc_tries = 0;
  s->rc_seq = s->my_req_seq++;
  s->rc_n = s->nwaiting;
  for (i = 0; i < s->nwaiting; i++) s->rc_streams[i] = s->waiting[i];
  s->nwaiting = 0;
  send_reset_request(s);
}

static void reconfig_in(struct sctp * s, const uint8_t * v, int len)
{
  int off = 0;
  while (off + 4 <= len) {
    int type = be16(v + off), plen = be16(v + off + 2), i;
    if (plen < 4 || off + plen > len) break;
    if (type == 16 && plen >= 12) {                 /* (an answer to ours) */
      uint32_t seq = be32(v + off + 4), result = be32(v + off + 8);
      if (s->rc_pending && seq == s->rc_seq) {
        if (result == 6) s->rc_at = now_ms();       /* (in progress: asked again later) */
        else {
          if (result <= 1) for (i = 0; i < s->rc_n; i++) s->out_ssn[s->rc_streams[i]] = 0;
          s->rc_pending = 0;
          start_reset(s);
        }
      }
    } else if (type == 13 && plen >= 16) {          /* (the peer resets its outgoing streams) */
      uint32_t seq = be32(v + off + 4), last = be32(v + off + 12), result;
      if (seq == s->peer_req_seq) {
        if (le(last, s->cum_in)) {
          for (i = 0; 16 + 2 * i + 2 <= plen; i++) {
            int st = be16(v + off + 16 + 2 * i);
            if (st < SCTP_STREAMS) { s->in_ssn[st] = 0; s->cb.event(s->arg, SCTP_RESET, st); }
          }
          result = 1;
          s->peer_req_seq++;
          s->have_last_resp = 1; s->last_resp_seq = seq; s->last_result = result;
        } else result = 6;
      } else if (s->have_last_resp && seq == s->last_resp_seq) result = s->last_result;
      else result = 5;
      send_reset_response(s, seq, result);
    }
    off += plen + (plen % 4 ? 4 - plen % 4 : 0);
  }
}

static void establish(struct sctp * s)
{
  if (s->state == S_ESTABLISHED) return;
  s->state = S_ESTABLISHED;
  s->cum_in = s->max_in = s->peer_tsn0 - 1;
  s->peer_req_seq = s->peer_tsn0;
  memset(s->seen, 0, sizeof s->seen);
  s->cb.event(s->arg, SCTP_UP, 0);
  start_reset(s);
  transmit(s);
}

/* INIT's and INIT ACK's fields and parameters */
static int init_fields(struct sctp * s, const uint8_t * v, int len, int ack)
{
  int off = 16;
  if (len < 16 || be32(v) == 0) return -1;
  s->peer_tag = be32(v); s->peer_rwnd = be32(v + 4); s->peer_tsn0 = be32(v + 12);
  while (off + 4 <= len) {
    int type = be16(v + off), plen = be16(v + off + 2);
    if (plen < 4 || off + plen > len) break;
    if (type == 0xC000) s->pr = 1;
    else if (type == 0x8008) { int i; for (i = 4; i < plen; i++) if (v[off + i] == C_FORWARD_TSN) s->pr = 1; }
    else if (type == 7 && ack && plen - 4 <= (int)sizeof s->cookie) { s->cookie_len = plen - 4; memcpy(s->cookie, v + off + 4, (size_t)s->cookie_len); }
    off += plen + (plen % 4 ? 4 - plen % 4 : 0);
  }
  return 0;
}

void sctp_input(struct sctp * s, const uint8_t * p, int len)
{
  uint32_t sum, vtag;
  int off = 12, first = 1;
  uint8_t b[4096];                                 /* (a peer's MTU may be larger than ours) */
  if (len < 16 || len > (int)sizeof b) return;
  memcpy(b, p, (size_t)len);
  sum = (uint32_t)b[8] | (uint32_t)b[9] << 8 | (uint32_t)b[10] << 16 | (uint32_t)b[11] << 24;
  put32(b + 8, 0);
  if (crc32c(b, len) != sum) return;
  vtag = be32(b + 4);
  while (off + 4 <= len) {
    int type = b[off], flags = b[off + 1], clen = be16(b + off + 2);
    const uint8_t * v = b + off + 4;
    int vlen = clen - 4;
    if (clen < 4 || off + clen > len) break;
    /* (the verification tag: INIT's 0, any other our tag) */
    if (first && (type == C_INIT ? vtag != 0 : vtag != s->my_tag)) return;
    first = 0;
    switch (type) {
    case C_INIT:
      if (init_fields(s, v, vlen, 0) == 0) send_init(s, 1);
      break;
    case C_INIT_ACK:
      if (s->state == S_COOKIE_WAIT && init_fields(s, v, vlen, 1) == 0 && s->cookie_len > 0) {
        s->state = S_COOKIE_ECHOED;
        s->init_tries = 0; s->init_rto = RTO_INIT; s->init_at = now_ms();
        send_cookie_echo(s);
      }
      break;
    case C_COOKIE_ECHO:
      if (vlen >= 20 && be32(v) == COOKIE_MAGIC && be32(v + 16) == s->my_tag) {
        if (s->state != S_ESTABLISHED) { s->peer_tag = be32(v + 4); s->peer_tsn0 = be32(v + 8); s->peer_rwnd = be32(v + 12); }
        send_simple(s, C_COOKIE_ACK);
        establish(s);
      }
      break;
    case C_COOKIE_ACK:
      if (s->state == S_COOKIE_ECHOED) establish(s);
      break;
    case C_DATA:
      if (s->state == S_ESTABLISHED) data_in(s, flags, v, vlen);
      break;
    case C_SACK:
      if (s->state == S_ESTABLISHED) sack_in(s, v, vlen);
      break;
    case C_FORWARD_TSN:
      if (s->state == S_ESTABLISHED) forward_in(s, v, vlen);
      break;
    case C_RECONFIG:
      if (s->state == S_ESTABLISHED) reconfig_in(s, v, vlen);
      break;
    case C_HEARTBEAT: {
      struct pkt k;
      if (vlen > MTU - 32) break;
      begin(&k, s->peer_tag);
      memcpy(chunk(&k, C_HEARTBEAT_ACK, 0, vlen), v, (size_t)vlen);
      send_pkt(s, &k);
      break;
    }
    case C_ABORT:
    case C_SHUTDOWN_COMPLETE:
      if (s->state != S_CLOSED) { s->state = S_CLOSED; s->cb.event(s->arg, SCTP_DOWN, 0); }
      return;
    case C_SHUTDOWN:
      send_simple(s, C_SHUTDOWN_ACK);
      break;
    case C_SHUTDOWN_ACK:
      send_simple(s, C_SHUTDOWN_COMPLETE);
      if (s->state != S_CLOSED) { s->state = S_CLOSED; s->cb.event(s->arg, SCTP_DOWN, 0); }
      return;
    default:
      /* (an unknown chunk: its type's two high bits, skip it or stop) */
      if (!(type & 0x80)) return;
    }
    off += clen + (clen % 4 ? 4 - clen % 4 : 0);
  }
  deliver(s);
  if (s->sack_owed && s->state == S_ESTABLISHED) send_sack(s);
}

/* ---- the association ---- */

struct sctp * sctp_new(const struct sctp_callbacks * cb, void * arg)
{
  struct sctp * s = calloc(1, sizeof *s);
  if (!s) return NULL;
  s->cb = *cb; s->arg = arg;
  do dtls_random(&s->my_tag, 4); while (s->my_tag == 0);
  dtls_random(&s->my_tsn0, 4);
  s->next_tsn = s->my_tsn0;
  s->cum_ack = s->adv_ack = s->my_tsn0 - 1;
  s->my_req_seq = s->my_tsn0;
  s->cwnd = 4 * MTU; s->ssthresh = RWND; s->rto = RTO_INIT; s->peer_rwnd = RWND;
  return s;
}

void sctp_free(struct sctp * s)
{
  struct out_chunk * o;
  struct in_chunk * i;
  if (!s) return;
  while ((o = s->outq)) { s->outq = o->next; free(o); }
  while ((i = s->inq)) { s->inq = i->next; free(i); }
  free(s);
}

void sctp_connect(struct sctp * s)
{
  if (s->state != S_CLOSED) return;
  s->state = S_COOKIE_WAIT;
  s->init_tries = 0; s->init_rto = RTO_INIT; s->init_at = now_ms();
  send_init(s, 0);
}

int sctp_up(struct sctp * s) { return s->state == S_ESTABLISHED; }

int sctp_reset(struct sctp * s, int stream)
{
  int i;
  if (stream < 0 || stream >= SCTP_STREAMS) return -1;
  for (i = 0; i < s->nwaiting; i++) if (s->waiting[i] == stream) return 0;
  if (s->nwaiting == RESETS) return -1;
  s->waiting[s->nwaiting++] = (uint16_t)stream;
  start_reset(s);
  return 0;
}

void sctp_tick(struct sctp * s)
{
  long long now = now_ms();
  struct out_chunk * c;
  if (s->state == S_COOKIE_WAIT || s->state == S_COOKIE_ECHOED) {
    if (now - s->init_at >= s->init_rto) {
      if (++s->init_tries > INIT_TRIES) { s->state = S_CLOSED; s->cb.event(s->arg, SCTP_DOWN, 0); return; }
      s->init_at = now;
      s->init_rto = s->init_rto * 2 > RTO_MAX ? RTO_MAX : s->init_rto * 2;
      if (s->state == S_COOKIE_WAIT) send_init(s, 0); else send_cookie_echo(s);
    }
    return;
  }
  if (s->state != S_ESTABLISHED) return;
  /* (the retransmission timer (RFC 9260 6.3.3): every outstanding chunk
     marked to go again, the window down to one packet, the timer backed
     off) */
  if (s->t3 && now >= s->t3) {
    int any = 0;
    s->t3 = 0;
    for (c = s->outq; c; c = c->next) if (c->sent && !c->acked && !c->abandoned) { c->fast = 1; any = 1; }
    if (any) {
      s->ssthresh = s->cwnd / 2 > 4 * MTU ? s->cwnd / 2 : 4 * MTU;
      s->cwnd = MTU;
      s->rto = s->rto * 2 > RTO_MAX ? RTO_MAX : s->rto * 2;
      s->t3 = now + s->rto;
    }
  }
  if (s->rc_pending && now - s->rc_at >= s->rto) {
    if (++s->rc_tries > INIT_TRIES) s->rc_pending = 0;
    else send_reset_request(s);
  }
  transmit(s);
}
