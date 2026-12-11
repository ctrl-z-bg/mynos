/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* pc.c: a peer connection's call (pc.h) */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include "opus.h"
#include "pc.h"
#include "stun.h"
#include "dtls.h"
#include "srtp.h"
#include "sctp.h"

#define MAXDC 256                   /* data channels a connection */
enum { DC_CONNECTING, DC_OPEN, DC_CLOSING, DC_CLOSED };
struct dc { int used, id, state, negotiated, ordered, max_rtx, max_ms, reset_out; char label[256], proto[256]; };
struct pc;
static void sctp_maybe(struct pc * p);

#define MAXLOCAL 8
#define MAXREMOTE 16
#define MAXPAIRS (MAXLOCAL * MAXREMOTE)
#define TA_MS 20                    /* checks' pace (RFC 8445's Ta) */
#define RTO_MS 100                  /* a check's first retransmission */
#define CHECK_TRIES 7
#define CONSENT_MS 5000             /* consent asked again (RFC 7675) */
#define CONSENT_LOST_MS 30000
#define NOMINATION_MS 10000         /* (the controlled side waits that long for it) */
#define FRAME 960                   /* 20 ms at 48 kHz */
#define JITTER 32                   /* the jitter buffer's slots */
#define PT_OPUS 111
#define PT_VP8 96
#define MAXM 32                     /* m-lines a description */

enum { C_HOST, C_PRFLX, C_SRFLX, C_RELAY };
static const int type_pref[] = { 126, 110, 100, 0 };
static const char * type_name[] = { "host", "prflx", "srflx", "relay" };

struct cand { uint32_t ip; int port, type, local; uint32_t priority; char mdns[48]; };
enum { P_WAITING, P_PROGRESS, P_SUCCEEDED, P_FAILED };
struct pair {
  int l, r, state, tries, nominate, nominated;
  uint8_t txid[12];
  long long sent;
};

/* an m-line: its kind, mid, direction ("reject": port 0), and, a remote
   one's, the payload type answered (Opus's, VP8's or the first codec's) */
/* (a video line's: its RTX's payload type and SSRC, a=ssrc-group:FID's;
   the feedback the remote takes, its a=rtcp-fb: FB_NACK, FB_PLI, FB_FIR) */
struct mline { char kind[12], mid[33], dir[10], codec[32]; int pt, rtx_pt, fb; uint32_t ssrc, rtx_ssrc; };
#define FB_NACK 1
#define FB_PLI 2
#define FB_FIR 4

struct slot { int used; uint16_t seq; int len; uint8_t data[1500]; };

/* a received audio stream: its decoder and jitter buffer; recv[0] the
   connection's (an unsignaled SSRC, one at a time), the others bound to
   an m-line (its mid), the SSRC the remote's a=ssrc names (an SFU's
   speakers, each its own line: Meet's three) */
#define MAXRX 8
struct recv {
  int used;
  char mid[33];
  uint32_t ssrc;
  OpusDecoder * dec;
  struct slot jb[JITTER];
  int jb_started;
  uint16_t next_seq;
  long long last_rtp;
  int16_t out[FRAME * 3];
  int nout;
};

/* a received video stream (VP8, RFC 7741), bound to a video m-line: its
   packets held by sequence number (RTX's unwrapped), each frame rebuilt
   once all its packets are in, in order, from a key frame: a packet
   missing asked again (NACK), a frame lost (not recovered in VLOST ms) a
   key frame asked for (FIR or PLI, as the remote takes them) and the
   frames dropped until it comes */
#define MAXVX 8
#define VJB 1024                    /* packets held: a 1080p key frame's */
#define VPKT 1232
#define VLOST 400
#define VNACK 40                    /* ms between NACKs of a packet */
struct vslot { int used; uint16_t seq; uint32_t ts; uint8_t marker; uint8_t nacks; int len; long long nacked; uint8_t data[VPKT]; };
struct vrx {
  int used;
  char mid[33];
  uint32_t ssrc, rtx_ssrc;
  int pt, rtx_pt, fb;
  struct vslot * jb;                /* (VJB, malloc'd at bind) */
  int need_key, quiet;              /* (quiet: no reader, none asked for) */
  uint16_t next;                    /* the first packet of the next frame */
  int have_next;
  long long gap_since, key_asked;
  uint8_t fir_seq;
  uint32_t highest; int have_highest;
  /* (packetsLost: the extended highest sequence number from the first
     one read, and the packets kept since) */
  int counting;
  uint32_t ext_first, ext_high, unique;
  struct pc_vstats st;
};

/* a video line that sends (choice 13): its SSRCs and payload types, its
   packets' sequence numbers, VP8's picture ID; the packets sent kept for
   NACK (plain, as sent before SRTP: resent as RTX, RFC 4588, if the line
   has it); a key frame asked for (PLI, FIR) */
#define VTXH 512
#define VPAYLOAD 1100                /* a packet's VP8 bytes at most */
struct vtxpkt { uint16_t seq; int len; uint8_t data[12 + 4 + VPAYLOAD]; };
struct vtx {
  int used;
  char mid[33];
  uint32_t ssrc, rtx_ssrc;
  int pt, rtx_pt;
  uint16_t seq, rtx_seq, picture_id;
  int key_asked;
  struct vtxpkt * hist;
  struct pc_vtstats st;
};

struct pc {
  struct pc_callbacks cb;
  void * arg;
  char lufrag[9], lpwd[33], rufrag[260], rpwd[260];
  int controlling, remote_set, local_offer;
  uint64_t tiebreak;
  struct cand local[MAXLOCAL], remote[MAXREMOTE];
  int nlocal, nremote;
  struct pair pairs[MAXPAIRS];
  int npairs, selected;
  long long last_check, consent_sent, consent_ok, checks_ended;
  uint8_t consent_tx[12];
  char ice_state[16], conn_state[16];
  /* DTLS-SRTP */
  struct dtls_cert * cert;
  struct dtls * dtls;
  int dtls_server, dtls_started, srtp_ready;
  char rfp[120];
  struct srtp_ctx tx, rx;
  /* the session's ids */
  unsigned long long session;
  char stream[37], track[37], cname[17];
  int remote_pt;
  struct mline rm[MAXM];                         /* the remote description's */
  /* a video line that sends (no camera: nothing sent): its SSRC and its
     RTX's, its track's id, as Chrome describes one (Meet builds its
     streams from them) */
  uint32_t vssrc[MAXM][2];
  char vtrack[MAXM][37];
  int nrm;
  /* sending */
  uint32_t ssrc;
  uint16_t seq;
  uint32_t ts;
  int marker;
  OpusEncoder * enc;
  int16_t pending[FRAME];
  int npending;
  /* receiving */
  struct recv recv[MAXRX];
  struct vrx vrx[MAXVX];
  struct vtx vtx[MAXVX];
  char lmid[MAXM][33];                           /* our description's lines' mids */
  int nlm;
  struct pc_stats stats;
  /* data channels: the association, once both descriptions have an
     application line (sctp_local: ours, sctp_remote: theirs) and DTLS is up */
  struct sctp * sctp;
  int sctp_local, sctp_remote;
  struct dc dc[MAXDC];
};

static long long now_ms(void)
{
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

static void rnd(void * b, int n) { dtls_random(b, n); }

/* random characters ICE's credentials may have (ice-char: ALPHA, DIGIT, + /) */
static void ice_chars(char * out, int n)
{
  static const char a[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  uint8_t b[64];
  int i;
  rnd(b, n);
  for (i = 0; i < n; i++) out[i] = a[b[i] & 63];
  out[n] = 0;
}

static void uuid(char out[37])
{
  uint8_t b[16];
  rnd(b, 16);
  b[6] = (b[6] & 0x0F) | 0x40; b[8] = (b[8] & 0x3F) | 0x80;
  sprintf(out, "%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
          b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]);
}

static void set_state(struct pc * p, char * field, const char * kind, const char * v)
{
  if (strcmp(field, v) == 0) return;
  snprintf(field, 16, "%s", v);
  p->cb.event(p->arg, kind, v);
}

/* (an error: the page told, and the log: a call that fails says why) */
static void error(struct pc * p, const char * why) { fprintf(stderr, "rtcd: %s\n", why); p->cb.event(p->arg, "error", why); }
static void dtls_out(void * arg, const uint8_t * d, int n);

struct pc * pc_new(const struct pc_callbacks * cb, void * arg)
{
  struct pc * p = calloc(1, sizeof *p);
  int err;
  if (!p) return NULL;
  p->cb = *cb;
  p->arg = arg;
  ice_chars(p->lufrag, 8);
  ice_chars(p->lpwd, 24);
  rnd(&p->tiebreak, 8);
  rnd(&p->session, 8);
  p->session &= 0x7FFFFFFFFFFFFFFFULL;
  uuid(p->stream);
  uuid(p->track);
  ice_chars(p->cname, 16);
  rnd(&p->ssrc, 4);
  rnd(&p->seq, 2);
  rnd(&p->ts, 4);
  p->marker = 1;
  p->selected = -1;
  p->remote_pt = PT_OPUS;
  strcpy(p->ice_state, "new");
  strcpy(p->conn_state, "new");
  p->cert = dtls_cert_new();
  p->enc = opus_encoder_create(48000, 1, OPUS_APPLICATION_VOIP, &err);
  p->recv[0].dec = opus_decoder_create(48000, 1, &err);
  p->recv[0].used = 1;
  if (!p->cert || !p->enc || !p->recv[0].dec) { pc_free(p); return NULL; }
  opus_encoder_ctl(p->enc, OPUS_SET_BITRATE(32000));
  opus_encoder_ctl(p->enc, OPUS_SET_INBAND_FEC(1));
  opus_encoder_ctl(p->enc, OPUS_SET_PACKET_LOSS_PERC(5));
  return p;
}

void pc_free(struct pc * p)
{
  int vt;
  if (p) for (vt = 0; vt < MAXVX; vt++) free(p->vtx[vt].hist);
  if (!p) return;
  if (p->sctp) sctp_free(p->sctp);
  if (p->dtls) dtls_free(p->dtls);
  if (p->cert) dtls_cert_free(p->cert);
  if (p->srtp_ready) { srtp_free(&p->tx); srtp_free(&p->rx); }
  if (p->enc) opus_encoder_destroy(p->enc);
  {
    int k;
    for (k = 0; k < MAXRX; k++) if (p->recv[k].dec) opus_decoder_destroy(p->recv[k].dec);
    for (k = 0; k < MAXVX; k++) free(p->vrx[k].jb);
  }
  free(p);
}

/* ---- candidates and pairs ---- */

static uint32_t cand_priority(int type, int local_pref)
{
  return (uint32_t)type_pref[type] << 24 | (uint32_t)local_pref << 8 | (256 - 1);   /* component 1 */
}

static uint64_t pair_priority(struct pc * p, const struct pair * x)
{
  uint64_t g = p->controlling ? p->local[x->l].priority : p->remote[x->r].priority;
  uint64_t d = p->controlling ? p->remote[x->r].priority : p->local[x->l].priority;
  return ((g < d ? g : d) << 32) + 2 * (g > d ? g : d) + (g > d ? 1 : 0);
}

static void ipstr(uint32_t ip, char out[16])
{
  snprintf(out, 16, "%u.%u.%u.%u", ip >> 24, (ip >> 16) & 255, (ip >> 8) & 255, ip & 255);
}

static void add_pair(struct pc * p, int l, int r)
{
  int i;
  for (i = 0; i < p->npairs; i++) if (p->pairs[i].l == l && p->pairs[i].r == r) return;
  if (p->npairs == MAXPAIRS) return;
  memset(&p->pairs[p->npairs], 0, sizeof p->pairs[0]);
  p->pairs[p->npairs].l = l;
  p->pairs[p->npairs].r = r;
  p->npairs++;
}

/* a candidate's line: "candidate:FOUNDATION 1 udp PRIORITY IP PORT typ TYPE" */
static void cand_line(const struct cand * c, char * out, int n)
{
  char ip[16];
  ipstr(c->ip, ip);
  snprintf(out, (size_t)n, "candidate:%u 1 udp %u %s %d typ %s", (unsigned)(c->type * 1000 + c->local), c->priority,
           c->mdns[0] ? c->mdns : ip, c->port, type_name[c->type]);
}

int pc_add_local(struct pc * p, uint32_t ip, int port, const char * mdns)
{
  struct cand * c;
  char line[160];
  int i;
  if (p->nlocal == MAXLOCAL) return -1;
  c = &p->local[p->nlocal];
  c->ip = ip; c->port = port; c->type = C_HOST; c->local = p->nlocal;
  snprintf(c->mdns, sizeof c->mdns, "%s", mdns ? mdns : "");
  c->priority = cand_priority(C_HOST, 65535 - p->nlocal);
  p->nlocal++;
  for (i = 0; i < p->nremote; i++) add_pair(p, p->nlocal - 1, i);
  cand_line(c, line, sizeof line);
  p->cb.event(p->arg, "icecandidate", line);
  return p->nlocal - 1;
}

static int find_remote(struct pc * p, uint32_t ip, int port)
{
  int i;
  for (i = 0; i < p->nremote; i++) if (p->remote[i].ip == ip && p->remote[i].port == port) return i;
  return -1;
}

static int add_remote(struct pc * p, uint32_t ip, int port, int type, uint32_t priority)
{
  int r = find_remote(p, ip, port), i;
  if (r >= 0) return r;
  if (p->nremote == MAXREMOTE) return -1;
  r = p->nremote++;
  p->remote[r].ip = ip; p->remote[r].port = port; p->remote[r].type = type; p->remote[r].priority = priority;
  for (i = 0; i < p->nlocal; i++) add_pair(p, i, r);
  if (p->remote_set && strcmp(p->ice_state, "new") == 0) set_state(p, p->ice_state, "iceconnectionstate", "checking");
  return r;
}

static int parse_ip(const char * s, uint32_t * ip)
{
  unsigned a, b, c, d;
  if (sscanf(s, "%u.%u.%u.%u", &a, &b, &c, &d) != 4 || a > 255 || b > 255 || c > 255 || d > 255) return -1;
  *ip = a << 24 | b << 16 | c << 8 | d;
  return 0;
}

int pc_add_remote_candidate(struct pc * p, const char * line)
{
  char found[64], proto[16], ip[64], typ[16], type[16];
  unsigned comp, prio;
  int port, t;
  uint32_t a;
  if (!line || !*line) return 0;                   /* (the end of candidates) */
  if (strncmp(line, "a=", 2) == 0) line += 2;
  if (strncmp(line, "candidate:", 10) == 0) line += 10;
  if (sscanf(line, "%63s %u %15s %u %63s %d %15s %15s", found, &comp, proto, &prio, ip, &port, typ, type) != 8) return -1;
  if (comp != 1 || strcmp(typ, "typ") != 0) return 0;          /* (RTCP's: rtcp-mux) */
  if (strcasecmp(proto, "udp") != 0) return 0;                  /* (TCP candidates: not yet) */
  /* (an mDNS name: resolved, or the candidate dropped, the draft's; IPv6:
     not yet) */
  if (parse_ip(ip, &a) < 0) {
    size_t k = strlen(ip);
    if (!(k > 6 && strcasecmp(ip + k - 6, ".local") == 0 && p->cb.resolve && p->cb.resolve(p->arg, ip, &a) == 0)) return 0;
  }
  t = strcmp(type, "host") == 0 ? C_HOST : strcmp(type, "srflx") == 0 ? C_SRFLX : strcmp(type, "relay") == 0 ? C_RELAY : C_PRFLX;
  return add_remote(p, a, port, t, prio) < 0 ? -1 : 0;
}

/* ---- the descriptions ---- */

/* the page's m-lines (webrtc.js: a line each, "KIND MID DIRECTION", the
   direction "reject" for a rejected one); NULL: one audio, sendrecv */
static int layout_of(const char * l, struct mline * m)
{
  int n = 0, used;
  if (!l || !*l) {
    memset(m, 0, sizeof *m);
    strcpy(m->kind, "audio"); strcpy(m->mid, "0"); strcpy(m->dir, "sendrecv");
    return 1;
  }
  while (n < MAXM) {
    memset(&m[n], 0, sizeof m[n]);
    l += strspn(l, " \r\n");
    if (sscanf(l, "%11s %32s %9s%n", m[n].kind, m[n].mid, m[n].dir, &used) != 3) break;
    l += used;
    n++;
  }
  return n;
}

static const struct mline * remote_line(struct pc * p, const char * mid)
{
  int i;
  for (i = 0; i < p->nrm; i++) if (!strcmp(p->rm[i].mid, mid)) return &p->rm[i];
  return NULL;
}

/* a description: the m-lines of the layout, bundled on one transport (the
   first's candidates), the first audio one the call's (Opus, its ssrc and
   msid when it sends); others negotiated without media (their packets
   dropped): audio ones Opus, video ones VP8 (or the offer's first codec) */
static char * describe(struct pc * p, int offer, const char * layout)
{
  struct mline m[MAXM];
  int nm = layout_of(layout, m), size, n = 0, i, k, first = 1, primary = 0, rtx = 0;
  char * s, line[160];
  size = 1024 + nm * 1024 + p->nlocal * 160;
  if (!(s = malloc((size_t)size))) return NULL;
#define ADD(...) n += snprintf(s + n, (size_t)(n < size ? size - n : 0), __VA_ARGS__)
  ADD("v=0\r\no=- %llu 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\na=group:BUNDLE", p->session);
  for (i = 0; i < nm; i++) if (strcmp(m[i].dir, "reject")) ADD(" %s", m[i].mid);
  ADD("\r\na=msid-semantic: WMS %s\r\n", p->stream);
  p->nlm = nm;
  for (i = 0; i < nm; i++) {
    const struct mline * r = offer ? NULL : remote_line(p, m[i].mid);
    strcpy(p->lmid[i], m[i].mid);
    int audio = !strcmp(m[i].kind, "audio"), video = !strcmp(m[i].kind, "video"), app = !strcmp(m[i].kind, "application");
    int pt = audio ? (r && r->pt ? r->pt : p->remote_pt) : r && r->pt ? r->pt : PT_VP8;
    const char * codec = audio ? "opus/48000/2" : r && r->codec[0] ? r->codec : "VP8/90000";
    if (app && strcmp(m[i].dir, "reject")) {
      /* (data channels: SCTP over DTLS, RFC 8841) */
      ADD("m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\n");
      ADD("a=ice-ufrag:%s\r\na=ice-pwd:%s\r\na=ice-options:trickle\r\n", p->lufrag, p->lpwd);
      ADD("a=fingerprint:%s\r\na=setup:%s\r\na=mid:%s\r\n", dtls_cert_fingerprint(p->cert), offer ? "actpass" : "active", m[i].mid);
      ADD("a=sctp-port:%d\r\na=max-message-size:%d\r\n", SCTP_PORT, SCTP_MAX_MESSAGE);
      if (first) for (k = 0; k < p->nlocal; k++) { cand_line(&p->local[k], line, sizeof line); ADD("a=%s\r\n", line); }
      first = 0;
      p->sctp_local = 1;
      continue;
    }
    if (!strcmp(m[i].dir, "reject") || (!audio && !video)) {
      if (!audio && !video) ADD("m=%s 0 UDP/DTLS/SCTP webrtc-datachannel\r\nc=IN IP4 0.0.0.0\r\na=mid:%s\r\n", m[i].kind, m[i].mid);
      else ADD("m=%s 0 UDP/TLS/RTP/SAVPF %d\r\nc=IN IP4 0.0.0.0\r\na=mid:%s\r\na=inactive\r\na=rtpmap:%d %s\r\n",
               m[i].kind, pt, m[i].mid, pt, codec);
      continue;
    }
    {
      /* (a video line that sends, offered: VP8 and its RTX, Chrome's
         form; its SSRCs and track id the line's, kept) */
      int vsend = video && strstr(m[i].dir, "send") && i < MAXM;
      if (vsend && !p->vssrc[i][0]) { rnd(p->vssrc[i], 8); uuid(p->vtrack[i]); }
      /* (every video line: VP8's RTX, offered, or the offer's answered;
         the feedback we send, receiving: NACK, PLI and FIR) */
      rtx = !video ? 0 : offer ? pt + 1 : r ? r->rtx_pt : 0;
      if (rtx) ADD("m=video 9 UDP/TLS/RTP/SAVPF %d %d\r\nc=IN IP4 0.0.0.0\r\na=rtcp:9 IN IP4 0.0.0.0\r\n", pt, rtx);
      else ADD("m=%s 9 UDP/TLS/RTP/SAVPF %d\r\nc=IN IP4 0.0.0.0\r\na=rtcp:9 IN IP4 0.0.0.0\r\n", m[i].kind, pt);
    }
    ADD("a=ice-ufrag:%s\r\na=ice-pwd:%s\r\na=ice-options:trickle\r\n", p->lufrag, p->lpwd);
    ADD("a=fingerprint:%s\r\n", dtls_cert_fingerprint(p->cert));
    /* (the offerer lets the answerer choose; we answer as DTLS's client) */
    ADD("a=setup:%s\r\na=mid:%s\r\na=%s\r\n", offer ? "actpass" : "active", m[i].mid, m[i].dir);
    if (audio && !primary++ && strstr(m[i].dir, "send")) ADD("a=msid:%s %s\r\n", p->stream, p->track);
    ADD("a=rtcp-mux\r\na=rtcp-rsize\r\na=rtpmap:%d %s\r\n", pt, codec);
    if (audio) ADD("a=fmtp:%d minptime=10;useinbandfec=1\r\n", pt);
    if (video) ADD("a=rtcp-fb:%d ccm fir\r\na=rtcp-fb:%d nack\r\na=rtcp-fb:%d nack pli\r\n", pt, pt, pt);
    if (rtx) ADD("a=rtpmap:%d rtx/90000\r\na=fmtp:%d apt=%d\r\n", rtx, rtx, pt);
    if (audio && primary == 1 && strstr(m[i].dir, "send"))
      ADD("a=ssrc:%u cname:%s\r\na=ssrc:%u msid:%s %s\r\n", p->ssrc, p->cname, p->ssrc, p->stream, p->track);
    if (video && strstr(m[i].dir, "send") && i < MAXM) {
      uint32_t v = p->vssrc[i][0], x = p->vssrc[i][1];
      ADD("a=msid:%s %s\r\n", p->stream, p->vtrack[i]);
      ADD("a=ssrc-group:FID %u %u\r\na=ssrc:%u cname:%s\r\na=ssrc:%u msid:%s %s\r\na=ssrc:%u cname:%s\r\na=ssrc:%u msid:%s %s\r\n",
          v, x, v, p->cname, v, p->stream, p->vtrack[i], x, p->cname, x, p->stream, p->vtrack[i]);
    }
    if (first) for (k = 0; k < p->nlocal; k++) { cand_line(&p->local[k], line, sizeof line); ADD("a=%s\r\n", line); }
    first = 0;
  }
#undef ADD
  if (n >= size) { free(s); return NULL; }
  sctp_maybe(p);
  return s;
}

char * pc_create_offer(struct pc * p, const char * layout)
{
  p->local_offer = 1;
  p->controlling = 1;                              /* (the offerer controls, both full ICE) */
  return describe(p, 1, layout);
}

char * pc_create_answer(struct pc * p, const char * layout)
{
  if (!p->remote_set) return NULL;
  p->local_offer = 0;
  p->controlling = 0;
  return describe(p, 0, layout);
}

/* a bound video stream's SSRCs, payload types and feedback: its line's in
   the remote description (VP8's only: another codec's packets dropped) */
static void vrx_line(struct pc * p, struct vrx * x)
{
  const struct mline * m = remote_line(p, x->mid);
  int vp8 = m && !strcmp(m->kind, "video") && !strncasecmp(m->codec, "VP8/", 4);
  uint32_t ssrc = vp8 ? m->ssrc : 0;
  if (ssrc != x->ssrc || !vp8) {
    if (x->jb) memset(x->jb, 0, VJB * sizeof *x->jb);
    x->need_key = 1; x->have_next = 0; x->have_highest = 0; x->gap_since = 0;
  }
  x->ssrc = ssrc;
  x->rtx_ssrc = vp8 ? m->rtx_ssrc : 0;
  x->pt = vp8 ? m->pt : -1;
  x->rtx_pt = vp8 && m->rtx_pt ? m->rtx_pt : -1;
  x->fb = vp8 ? m->fb : 0;
  x->st.ssrc = x->ssrc;
}

int pc_set_remote(struct pc * p, const char * sdp, int is_offer)
{
  const char * l = sdp;
  char setup[16] = "";
  int has_opus = 0, audio = 0;
  struct mline * cur = NULL;
  p->rufrag[0] = p->rpwd[0] = p->rfp[0] = 0;
  p->nrm = 0;
  while (l && *l) {
    const char * e = strpbrk(l, "\r\n");
    int n = e ? (int)(e - l) : (int)strlen(l);
    char line[1024];
    if (n >= (int)sizeof line) n = sizeof line - 1;
    memcpy(line, l, (size_t)n);
    line[n] = 0;
    if (strncmp(line, "m=", 2) == 0) {
      cur = p->nrm < MAXM ? &p->rm[p->nrm++] : NULL;
      if (cur) {
        memset(cur, 0, sizeof *cur);
        sscanf(line + 2, "%11s", cur->kind);
        snprintf(cur->mid, sizeof cur->mid, "%d", p->nrm - 1);
      }
      if (strncmp(line, "m=audio", 7) == 0) audio = 1;
      if (strncmp(line, "m=application ", 14) == 0 && atoi(line + 14) != 0 && strstr(line, "SCTP")) p->sctp_remote = 1;
    }
    else if (strncmp(line, "a=mid:", 6) == 0) { if (cur) snprintf(cur->mid, sizeof cur->mid, "%s", line + 6); }
    else if (strncmp(line, "a=ssrc:", 7) == 0) { if (cur && !cur->ssrc) cur->ssrc = (uint32_t)strtoul(line + 7, NULL, 10); }
    else if (strncmp(line, "a=ssrc-group:FID ", 17) == 0) {
      unsigned long a, b;
      if (cur && sscanf(line + 17, "%lu %lu", &a, &b) == 2) { cur->ssrc = (uint32_t)a; cur->rtx_ssrc = (uint32_t)b; }
    }
    else if (strncmp(line, "a=fmtp:", 7) == 0) {
      int x, apt;
      const char * q = strstr(line, "apt=");
      if (cur && q && sscanf(line + 7, "%d", &x) == 1 && sscanf(q + 4, "%d", &apt) == 1 && apt == cur->pt && !cur->rtx_pt) cur->rtx_pt = x;
    }
    else if (strncmp(line, "a=rtcp-fb:", 10) == 0) {
      char pts[8] = "", what[40] = "";
      if (cur && sscanf(line + 10, "%7s %39[^\r\n]", pts, what) == 2 && (!strcmp(pts, "*") || (cur->pt && atoi(pts) == cur->pt))) {
        if (!strcmp(what, "nack")) cur->fb |= FB_NACK;
        else if (!strcmp(what, "nack pli")) cur->fb |= FB_PLI;
        else if (!strcmp(what, "ccm fir")) cur->fb |= FB_FIR;
      }
    }
    else if (strncmp(line, "a=ice-ufrag:", 12) == 0) snprintf(p->rufrag, sizeof p->rufrag, "%s", line + 12);
    else if (strncmp(line, "a=ice-pwd:", 10) == 0) snprintf(p->rpwd, sizeof p->rpwd, "%s", line + 10);
    else if (strncmp(line, "a=fingerprint:", 14) == 0) snprintf(p->rfp, sizeof p->rfp, "%s", line + 14);
    else if (strncmp(line, "a=setup:", 8) == 0) snprintf(setup, sizeof setup, "%s", line + 8);
    else if (strncmp(line, "a=candidate:", 12) == 0) pc_add_remote_candidate(p, line + 2);
    else if (strncmp(line, "a=rtpmap:", 9) == 0) {
      int pt;
      char codec[64];
      if (sscanf(line + 9, "%d %63s", &pt, codec) == 2) {
        int opus = strncasecmp(codec, "opus/48000", 10) == 0;
        if (opus && !has_opus && cur && !strcmp(cur->kind, "audio")) { p->remote_pt = pt; has_opus = 1; }
        /* (a line's: Opus for audio; VP8, else the first, for video) */
        if (cur && (!strcmp(cur->kind, "audio") ? opus && !cur->pt
                    : !cur->pt || (strncasecmp(codec, "VP8/", 4) == 0 && strncasecmp(cur->codec, "VP8/", 4) != 0))) {
          cur->pt = pt;
          snprintf(cur->codec, sizeof cur->codec, "%s", codec);
        }
      }
    }
    l = e ? e + strspn(e, "\r\n") : NULL;
  }
  if (audio && !has_opus) { error(p, "the remote description's audio has no Opus"); return -1; }
  if (!audio && !p->sctp_remote) { error(p, "the remote description has no audio nor data channels"); return -1; }
  if (!p->rufrag[0] || !p->rpwd[0]) { error(p, "the remote description has no ICE credentials"); return -1; }
  if (strncasecmp(p->rfp, "sha-256 ", 8) != 0) { error(p, "the remote description has no SHA-256 fingerprint"); return -1; }
  /* DTLS's roles (RFC 8842): an offer's actpass, we answer active (the
     client); an answer's active makes us the server, passive the client */
  if (is_offer) { p->controlling = 0; p->dtls_server = 0; }
  else p->dtls_server = strcmp(setup, "active") == 0;
  p->remote_set = 1;
  if (!p->dtls) {
    p->dtls = dtls_new(p->cert, p->dtls_server, dtls_out, p);
    if (!p->dtls) { error(p, "DTLS could not start"); return -1; }
  }
  dtls_expect(p->dtls, p->rfp);
  if (strcmp(p->ice_state, "new") == 0 && p->nremote > 0) set_state(p, p->ice_state, "iceconnectionstate", "checking");
  sctp_maybe(p);
  /* (the bound streams' SSRCs: their lines' now) */
  {
    int k;
    for (k = 1; k < MAXRX; k++) if (p->recv[k].used) {
        const struct mline * m = remote_line(p, p->recv[k].mid);
        uint32_t ssrc = m ? m->ssrc : 0;
        if (ssrc != p->recv[k].ssrc) { p->recv[k].ssrc = ssrc; memset(p->recv[k].jb, 0, sizeof p->recv[k].jb); p->recv[k].jb_started = 0; }
      }
    for (k = 0; k < MAXVX; k++) if (p->vrx[k].used) vrx_line(p, &p->vrx[k]);
  }
  return 0;
}

/* ---- ICE ---- */

static void send_to(struct pc * p, int l, uint32_t ip, int port, const uint8_t * d, int n)
{
  p->stats.dgrams_sent++;
  p->stats.bytes_sent += (unsigned)n;
  p->cb.send(p->arg, l, ip, port, d, n);
}

static void send_check(struct pc * p, struct pair * x, int consent)
{
  struct stun_out m;
  char user[600];
  uint8_t * tx = consent ? p->consent_tx : x->txid;
  rnd(tx, 12);
  stun_begin(&m, STUN_BINDING | STUN_REQUEST, tx);
  snprintf(user, sizeof user, "%s:%s", p->rufrag, p->lufrag);
  stun_add(&m, STUN_A_USERNAME, user, (int)strlen(user));
  stun_add_u32(&m, STUN_A_PRIORITY, cand_priority(C_PRFLX, 65535 - x->l));
  stun_add_u64(&m, p->controlling ? STUN_A_ICE_CONTROLLING : STUN_A_ICE_CONTROLLED, p->tiebreak);
  if (x->nominate && p->controlling) stun_add(&m, STUN_A_USE_CANDIDATE, NULL, 0);
  stun_add_integrity(&m, p->rpwd, (int)strlen(p->rpwd));
  stun_add_fingerprint(&m);
  if (!consent) { x->sent = now_ms(); x->tries++; x->state = P_PROGRESS; }
  p->stats.requests_sent++;
  if (consent) p->stats.consent_sent++;
  send_to(p, p->local[x->l].local, p->remote[x->r].ip, p->remote[x->r].port, m.buf, m.len);
}

/* DTLS's datagrams: over the selected pair */
static void dtls_out(void * arg, const uint8_t * d, int n)
{
  struct pc * p = arg;
  struct pair * x;
  if (p->selected < 0) return;
  x = &p->pairs[p->selected];
  send_to(p, p->local[x->l].local, p->remote[x->r].ip, p->remote[x->r].port, d, n);
}

static void dtls_progress(struct pc * p, int r);

static void select_pair(struct pc * p, int i)
{
  if (p->selected >= 0) return;
  p->selected = i;
  p->consent_ok = p->consent_sent = now_ms();
  set_state(p, p->ice_state, "iceconnectionstate", "connected");
  set_state(p, p->conn_state, "connectionstate", "connecting");
  /* the DTLS client says hello */
  if (p->dtls && !p->dtls_started) {
    p->dtls_started = 1;
    dtls_progress(p, dtls_handle(p->dtls, NULL, 0));
  }
}

static int pair_of(struct pc * p, int l, int r)
{
  int i;
  for (i = 0; i < p->npairs; i++) {
    struct pair * x = &p->pairs[i];
    if (p->local[x->l].local == l && x->r == r) return i;
  }
  return -1;
}

static void stun_reply(struct pc * p, int l, uint32_t ip, int port, const struct stun_in * s, int code)
{
  struct stun_out m;
  stun_begin(&m, STUN_BINDING | (code ? STUN_ERROR : STUN_SUCCESS), s->txid);
  if (code) {
    uint8_t e[24] = { 0, 0, (uint8_t)(code / 100), (uint8_t)(code % 100) };
    memcpy(e + 4, "Role Conflict", 13);
    stun_add(&m, STUN_A_ERROR_CODE, e, 17);
  } else stun_add_xor_addr(&m, STUN_A_XOR_MAPPED_ADDRESS, ip, port);
  stun_add_integrity(&m, p->lpwd, (int)strlen(p->lpwd));
  stun_add_fingerprint(&m);
  send_to(p, l, ip, port, m.buf, m.len);
}

static void stun_in(struct pc * p, int l, uint32_t ip, int port, const uint8_t * d, int n)
{
  struct stun_in s;
  int cls, i;
  if (stun_parse(&s, d, n) < 0 || stun_check_fingerprint(&s) < 0) return;
  cls = s.type & 0x110;
  if ((s.type & ~0x110) != STUN_BINDING) return;
  if (cls == STUN_REQUEST) {
    int ul, r, k;
    const uint8_t * u = stun_attr(&s, STUN_A_USERNAME, &ul);
    size_t lu = strlen(p->lufrag);
    uint32_t prio = 0;
    uint64_t theirs = 0;
    const uint8_t * tb;
    int tbl;
    if (!u || ul <= (int)lu || memcmp(u, p->lufrag, lu) != 0 || u[lu] != ':') return;
    if (stun_check_integrity(&s, p->lpwd, (int)strlen(p->lpwd)) < 0) return;
    p->stats.requests_received++;
    /* a role conflict (7.3.1.1): the larger tie-breaker controls */
    if ((tb = stun_attr(&s, p->controlling ? STUN_A_ICE_CONTROLLING : STUN_A_ICE_CONTROLLED, &tbl)) && tbl == 8) {
      for (k = 0; k < 8; k++) theirs = theirs << 8 | tb[k];
      if ((p->tiebreak >= theirs) == p->controlling) { stun_reply(p, l, ip, port, &s, 487); return; }
      p->controlling = !p->controlling;
    }
    stun_attr_u32(&s, STUN_A_PRIORITY, &prio);
    if (!p->remote_set) return;                    /* (no credentials of theirs yet to check back) */
    r = add_remote(p, ip, port, C_PRFLX, prio);
    stun_reply(p, l, ip, port, &s, 0);
    p->stats.responses_sent++;
    if (r < 0 || (i = pair_of(p, l, r)) < 0) return;
    if (stun_attr(&s, STUN_A_USE_CANDIDATE, NULL) && !p->controlling) p->pairs[i].nominated = 1;
    /* a triggered check (7.3.1.4): this pair, now */
    if (p->pairs[i].state != P_SUCCEEDED && p->pairs[i].state != P_PROGRESS) send_check(p, &p->pairs[i], 0);
    else if (p->pairs[i].state == P_SUCCEEDED && p->pairs[i].nominated) select_pair(p, i);
    return;
  }
  if (cls != STUN_SUCCESS && cls != STUN_ERROR) return;
  if (stun_check_integrity(&s, p->rpwd, (int)strlen(p->rpwd)) < 0) return;
  if (p->selected >= 0 && memcmp(s.txid, p->consent_tx, 12) == 0) {
    p->consent_ok = now_ms();
    p->stats.responses_received++;
    p->stats.rtt_current = (double)(p->consent_ok - p->consent_sent) / 1000;
    p->stats.rtt_total += p->stats.rtt_current; p->stats.rtt_count++;
    return;
  }
  for (i = 0; i < p->npairs; i++) {
    struct pair * x = &p->pairs[i];
    if (x->state != P_PROGRESS || memcmp(x->txid, s.txid, 12) != 0) continue;
    p->stats.responses_received++;
    if (cls == STUN_SUCCESS) {
      p->stats.rtt_current = (double)(now_ms() - x->sent) / 1000;
      p->stats.rtt_total += p->stats.rtt_current; p->stats.rtt_count++;
    }
    if (cls == STUN_ERROR) {
      int el;
      const uint8_t * e = stun_attr(&s, STUN_A_ERROR_CODE, &el);
      if (e && el >= 4 && e[2] * 100 + e[3] == 487) { p->controlling = !p->controlling; x->state = P_WAITING; x->tries = 0; }
      else x->state = P_FAILED;
      return;
    }
    x->state = P_SUCCEEDED;
    /* the controlling agent nominates the first pair that works (a check
       again with USE-CANDIDATE); the controlled one selects a nominated one */
    if (p->controlling) {
      if (x->nominate) select_pair(p, i);
      else if (p->selected < 0) { int k, any = 0; for (k = 0; k < p->npairs; k++) any |= p->pairs[k].nominate;
                                 if (!any) { x->nominate = 1; x->tries = 0; send_check(p, x, 0); } }
    } else if (x->nominated) select_pair(p, i);
    return;
  }
}

static void ice_tick(struct pc * p)
{
  long long now = now_ms();
  int i, best = -1, open = 0, waiting = 0;
  if (!p->remote_set) return;
  /* (retransmissions; those out of tries failed) */
  for (i = 0; i < p->npairs; i++) {
    struct pair * x = &p->pairs[i];
    if (x->state == P_PROGRESS) {
      if (now - x->sent >= (long long)RTO_MS << (x->tries - 1 < 4 ? x->tries - 1 : 4)) {
        if (x->tries >= CHECK_TRIES) x->state = P_FAILED;
        else send_check(p, x, 0);
      }
    }
    if (x->state == P_WAITING || x->state == P_PROGRESS) open = 1;
    if (x->state == P_SUCCEEDED) waiting = 1;
  }
  /* (the next check, every Ta: the waiting pair of the highest priority) */
  if (p->selected < 0 && now - p->last_check >= TA_MS) {
    for (i = 0; i < p->npairs; i++)
      if (p->pairs[i].state == P_WAITING && p->pairs[i].tries == 0
          && (best < 0 || pair_priority(p, &p->pairs[i]) > pair_priority(p, &p->pairs[best]))) best = i;
    if (best >= 0) { send_check(p, &p->pairs[best], 0); p->last_check = now; open = 1; }
  }
  /* (checks over: the controlled agent waits a while with a pair that
     works for the controlling one's nomination) */
  if (open) p->checks_ended = now;
  else if (!p->controlling && waiting && now - p->checks_ended < NOMINATION_MS) open = 1;
  if (p->selected < 0 && !open && p->npairs > 0 && strcmp(p->ice_state, "checking") == 0) {
    set_state(p, p->ice_state, "iceconnectionstate", "failed");
    set_state(p, p->conn_state, "connectionstate", "failed");
  }
  /* consent (RFC 7675) */
  if (p->selected >= 0) {
    if (now - p->consent_sent >= CONSENT_MS) { p->consent_sent = now; send_check(p, &p->pairs[p->selected], 1); }
    if (now - p->consent_ok >= CONSENT_LOST_MS) {
      set_state(p, p->ice_state, "iceconnectionstate", "failed");
      set_state(p, p->conn_state, "connectionstate", "failed");
    }
  }
}

/* ---- DTLS, then SRTP ---- */

static void dtls_progress(struct pc * p, int r)
{
  if (r == DTLS_DONE && !p->srtp_ready) {
    uint8_t sk[SRTP_MAX_KEY], ss[SRTP_MAX_SALT], rk[SRTP_MAX_KEY], rs[SRTP_MAX_SALT];
    int prof = dtls_srtp_profile(p->dtls);
    if (dtls_srtp_keys(p->dtls, sk, ss, rk, rs) < 0 || srtp_init_profile(&p->tx, prof, sk, ss) < 0
        || srtp_init_profile(&p->rx, prof, rk, rs) < 0) {
      error(p, "SRTP's keys could not be made");
      set_state(p, p->conn_state, "connectionstate", "failed");
      return;
    }
    p->srtp_ready = 1;
    p->stats.connected = 1;
    set_state(p, p->conn_state, "connectionstate", "connected");
    sctp_maybe(p);
  } else if (r == DTLS_FAILED) {
    char why[160];
    snprintf(why, sizeof why, "DTLS: %s", dtls_error(p->dtls));
    error(p, why);
    set_state(p, p->conn_state, "connectionstate", "failed");
  }
}


/* ---- RTP ---- */

/* ---- received video (VP8) ---- */

/* RTCP out (rtcp-mux): a compound packet, an empty receiver report then
   pkt's feedback (len bytes, room after it for the report's 8 and
   SRTCP's trailer) */
static void rtcp_send(struct pc * p, const uint8_t * fb, int len)
{
  uint8_t pkt[8 + 300 + SRTCP_MAX_TRAILER];
  int n;
  if (!p->srtp_ready || p->selected < 0 || len > 300) return;
  pkt[0] = 0x80; pkt[1] = 201; pkt[2] = 0; pkt[3] = 1;
  pkt[4] = p->ssrc >> 24; pkt[5] = p->ssrc >> 16; pkt[6] = p->ssrc >> 8; pkt[7] = (uint8_t)p->ssrc;
  memcpy(pkt + 8, fb, (size_t)len);
  if ((n = srtcp_protect(&p->tx, pkt, 8 + len)) > 0) dtls_out(p, pkt, n);
}

static void put32(uint8_t * b, uint32_t v) { b[0] = v >> 24; b[1] = v >> 16; b[2] = v >> 8; b[3] = (uint8_t)v; }
static struct vtx * vtx_of(struct pc * p, uint32_t ssrc);
static void vtx_resend(struct pc * p, struct vtx * t, uint16_t seq);

/* RTCP in (a compound packet, decrypted: n bytes, or -1): the feedback
   counted, NACK's packets (each FCI's and its bitmask's), PLI, FIR */
static void rtcp_in(struct pc * p, const uint8_t * d, int n)
{
  while (n >= 4) {
    int len = ((d[2] << 8 | d[3]) + 1) * 4, fmt = d[0] & 31, i;
    if (len > n) return;
    uint32_t media = len >= 12 ? (uint32_t)d[8] << 24 | (uint32_t)d[9] << 16 | (uint32_t)d[10] << 8 | d[11] : 0;
    struct vtx * t = vtx_of(p, media);
    if (d[1] == 205 && fmt == 1)
      for (i = 12; i + 4 <= len; i += 4) {
        unsigned pid = (unsigned)(d[i] << 8 | d[i + 1]), blp = (unsigned)(d[i + 2] << 8 | d[i + 3]), b;
        p->stats.nacked_received++;
        if (t) { t->st.nacks++; vtx_resend(p, t, (uint16_t)pid); }
        for (b = 0; b < 16; b++)
          if (blp >> b & 1) {
            p->stats.nacked_received++;
            if (t) vtx_resend(p, t, (uint16_t)(pid + b + 1));
          }
      }
    else if (d[1] == 206 && fmt == 1) { p->stats.plis_received++; if (t) { t->st.plis++; t->key_asked = 1; } }
    else if (d[1] == 206 && fmt == 4) {
      p->stats.firs_received += (unsigned)(len - 12) / 8;
      /* (FIR's media SSRC 0: each FCI names its stream) */
      for (i = 12; i + 8 <= len; i += 8) {
        struct vtx * f = vtx_of(p, (uint32_t)d[i] << 24 | (uint32_t)d[i + 1] << 16 | (uint32_t)d[i + 2] << 8 | d[i + 3]);
        if (f) { f->st.firs++; f->key_asked = 1; }
      }
    }
    d += len; n -= len;
  }
}

int pc_send_rtp(struct pc * p, uint8_t * pkt, int len)
{
  int n;
  if (!p->srtp_ready || p->selected < 0 || (n = srtp_protect(&p->tx, pkt, len)) < 0) return -1;
  dtls_out(p, pkt, n);
  return 0;
}

/* ---- video sent (choice 13) ---- */

static struct vtx * vtx_of(struct pc * p, uint32_t ssrc)
{
  int k;
  if (!ssrc) return NULL;
  for (k = 0; k < MAXVX; k++) if (p->vtx[k].used && p->vtx[k].ssrc == ssrc) return &p->vtx[k];
  return NULL;
}

/* a packet sent again (NACK): as RTX's (its original sequence number
   first), or as it was if the line has no RTX */
static void vtx_resend(struct pc * p, struct vtx * t, uint16_t seq)
{
  struct vtxpkt * h = t->hist ? &t->hist[seq % VTXH] : NULL;
  uint8_t pkt[sizeof h->data + 2 + SRTP_MAX_TAG];
  int n;
  if (!h || h->len == 0 || h->seq != seq || !p->srtp_ready || p->selected < 0) return;
  if (t->rtx_pt && t->rtx_ssrc) {
    memcpy(pkt, h->data, 12);
    pkt[1] = (uint8_t)((h->data[1] & 0x80) | t->rtx_pt);
    pkt[2] = t->rtx_seq >> 8; pkt[3] = (uint8_t)t->rtx_seq;
    put32(pkt + 8, t->rtx_ssrc);
    pkt[12] = seq >> 8; pkt[13] = (uint8_t)seq;
    memcpy(pkt + 14, h->data + 12, (size_t)(h->len - 12));
    t->rtx_seq++;
    n = h->len + 2;
  } else {
    memcpy(pkt, h->data, (size_t)h->len);
    n = h->len;
  }
  if ((n = srtp_protect(&p->tx, pkt, n)) > 0) { dtls_out(p, pkt, n); t->st.retransmitted++; t->st.bytes += (unsigned)n; }
}

/* the line mid's sender: its SSRCs ours (describe's), its payload types
   the remote description's (or ours offered) */
static struct vtx * vtx_for(struct pc * p, const char * mid)
{
  int i, k, free_k = -1;
  const struct mline * r;
  for (k = 0; k < MAXVX; k++) {
    if (p->vtx[k].used && !strcmp(p->vtx[k].mid, mid)) break;
    if (!p->vtx[k].used && free_k < 0) free_k = k;
  }
  if (k == MAXVX) {
    for (i = 0; i < p->nlm && strcmp(p->lmid[i], mid); i++) ;
    if (i == p->nlm || free_k < 0 || !p->vssrc[i][0]) return NULL;
    k = free_k;
    memset(&p->vtx[k], 0, sizeof p->vtx[k]);
    if (!(p->vtx[k].hist = calloc(VTXH, sizeof *p->vtx[k].hist))) return NULL;
    p->vtx[k].used = 1;
    snprintf(p->vtx[k].mid, sizeof p->vtx[k].mid, "%s", mid);
    p->vtx[k].ssrc = p->vssrc[i][0];
    p->vtx[k].rtx_ssrc = p->vssrc[i][1];
    rnd(&p->vtx[k].seq, 2);
    rnd(&p->vtx[k].rtx_seq, 2);
    rnd(&p->vtx[k].picture_id, 2);
    p->vtx[k].st.ssrc = p->vtx[k].ssrc;
  }
  /* (the payload types: the remote's line, once it has one) */
  r = remote_line(p, mid);
  p->vtx[k].pt = r && r->pt ? r->pt : PT_VP8;
  p->vtx[k].rtx_pt = r ? r->rtx_pt : PT_VP8 + 1;
  return &p->vtx[k];
}

int pc_send_video(struct pc * p, const char * mid, const uint8_t * frame, int len, uint32_t ts, int key)
{
  struct vtx * t = vtx_for(p, mid);
  int npk, per, off = 0, i;
  if (!t) return -1;
  if (!p->srtp_ready || p->selected < 0 || len <= 0) return 0;
  /* (RFC 7741: the frame in packets of about equal size, each with the
     payload descriptor: X, S on the first, PID 0; I, a 15-bit picture ID) */
  npk = (len + VPAYLOAD - 1) / VPAYLOAD;
  per = (len + npk - 1) / npk;
  for (i = 0; i < npk; i++) {
    struct vtxpkt * h = &t->hist[t->seq % VTXH];
    uint8_t pkt[sizeof h->data + SRTP_MAX_TAG];
    int take = len - off < per ? len - off : per, n, last = i == npk - 1;
    pkt[0] = 0x80; pkt[1] = (uint8_t)(t->pt | (last ? 0x80 : 0));
    pkt[2] = t->seq >> 8; pkt[3] = (uint8_t)t->seq;
    put32(pkt + 4, ts); put32(pkt + 8, t->ssrc);
    pkt[12] = (uint8_t)(0x80 | (i == 0 ? 0x10 : 0));
    pkt[13] = 0x80;
    pkt[14] = (uint8_t)(0x80 | (t->picture_id >> 8 & 0x7F)); pkt[15] = (uint8_t)t->picture_id;
    memcpy(pkt + 16, frame + off, (size_t)take);
    n = 16 + take;
    h->seq = t->seq; h->len = n;
    memcpy(h->data, pkt, (size_t)n);
    t->seq++;
    off += take;
    if ((n = srtp_protect(&p->tx, pkt, n)) > 0) { dtls_out(p, pkt, n); t->st.packets++; t->st.bytes += (unsigned)n; }
  }
  t->picture_id = (uint16_t)((t->picture_id + 1) & 0x7FFF);
  t->st.frames++;
  if (key) t->st.keys++;
  return 0;
}

int pc_video_key_asked(struct pc * p, const char * mid)
{
  struct vtx * t = vtx_for(p, mid);
  int k;
  if (!t) return 0;
  k = t->key_asked;
  t->key_asked = 0;
  return k;
}

int pc_video_sent_stats(struct pc * p, const char * mid, struct pc_vtstats * s)
{
  struct vtx * t = vtx_for(p, mid);
  if (!t) return -1;
  *s = t->st;
  return 0;
}

/* a key frame asked for: FIR (RFC 5104) if the remote takes it and not
   PLI, else PLI (RFC 4585) */
static void ask_key(struct pc * p, struct vrx * x)
{
  uint8_t b[20];
  x->key_asked = now_ms();
  if (!x->ssrc) return;
  if ((x->fb & FB_FIR) && !(x->fb & FB_PLI)) {
    b[0] = 0x84; b[1] = 206; b[2] = 0; b[3] = 4;
    put32(b + 4, p->ssrc); put32(b + 8, 0); put32(b + 12, x->ssrc);
    b[16] = x->fir_seq++; b[17] = b[18] = b[19] = 0;
    rtcp_send(p, b, 20);
    x->st.firs++;
  } else {
    b[0] = 0x81; b[1] = 206; b[2] = 0; b[3] = 2;
    put32(b + 4, p->ssrc); put32(b + 8, x->ssrc);
    rtcp_send(p, b, 12);
    x->st.plis++;
  }
}

/* VP8's payload descriptor (RFC 7741 4.2): its length (-1: malformed, or
   no payload after it); *start: the first packet of a frame (S, PID 0) */
static int vp8_desc(const uint8_t * d, int n, int * start)
{
  int h = 1;
  if (n < 1) return -1;
  *start = (d[0] & 0x10) && (d[0] & 7) == 0;
  if (d[0] & 0x80) {
    uint8_t x;
    if (n < 2) return -1;
    x = d[1];
    h = 2;
    if (x & 0x80) { if (n <= h) return -1; h += (d[h] & 0x80) ? 2 : 1; }
    if (x & 0x40) h++;
    if (x & 0x30) h++;
  }
  return h < n ? h : -1;
}

static void video_in(struct pc * p, uint8_t * d, int n)
{
  int pt = d[1] & 0x7F, v, len, h, rtx;
  uint32_t ssrc = (uint32_t)d[8] << 24 | (uint32_t)d[9] << 16 | (uint32_t)d[10] << 8 | d[11], ts;
  uint16_t seq;
  struct vrx * x = NULL;
  struct vslot * s;
  for (v = 0; v < MAXVX && !x; v++) {
    struct vrx * c = &p->vrx[v];
    if (c->used && c->jb && c->ssrc && (ssrc == c->ssrc || (c->rtx_ssrc && ssrc == c->rtx_ssrc))) x = c;
  }
  /* (an SSRC the description did not say: the first stream without one) */
  for (v = 0; v < MAXVX && !x; v++) {
    struct vrx * c = &p->vrx[v];
    if (c->used && c->jb && !c->ssrc && c->pt >= 0 && pt == c->pt) { c->ssrc = c->st.ssrc = ssrc; x = c; }
  }
  if (!x || (pt != x->pt && pt != x->rtx_pt)) return;
  rtx = pt == x->rtx_pt && ssrc != x->ssrc;
  if ((len = srtp_unprotect(&p->rx, d, n)) < 0) return;
  h = 12 + 4 * (d[0] & 15);
  if (d[0] & 0x10) { if (len < h + 4) return; h += 4 + 4 * (d[h + 2] << 8 | d[h + 3]); }
  if (d[0] & 0x20) { int pad = d[len - 1]; if (pad > len - h) return; len -= pad; }
  if (h >= len) return;
  seq = (uint16_t)(d[2] << 8 | d[3]);
  ts = (uint32_t)d[4] << 24 | (uint32_t)d[5] << 16 | (uint32_t)d[6] << 8 | d[7];
  if (rtx) {                                     /* (RFC 4588: the original's sequence number first) */
    if (len - h < 3) return;
    seq = (uint16_t)(d[h] << 8 | d[h + 1]);
    h += 2;
  }
  x->st.packets++;
  x->st.bytes += (unsigned)(len - h);
  if (x->quiet || len - h > VPKT) return;
  if (x->have_next && !x->need_key) {
    if ((int16_t)(seq - x->next) < 0) return;    /* (a frame given already) */
    if ((uint16_t)(seq - x->next) >= VJB) {      /* (too far ahead: what is held is lost) */
      x->need_key = 1; x->st.lost++;
      ask_key(p, x);
    }
  }
  s = &x->jb[seq % VJB];
  if (s->used && s->seq == seq) return;
  if (!x->counting) { x->counting = 1; x->ext_first = x->ext_high = seq; x->unique = 0; }
  else if ((int16_t)(seq - (uint16_t)x->ext_high) > 0) x->ext_high += (uint16_t)(seq - (uint16_t)x->ext_high);
  x->unique++;
  {
    uint32_t expected = x->ext_high - x->ext_first + 1;
    x->st.packets_lost = expected > x->unique ? expected - x->unique : 0;
  }
  s->used = 1; s->seq = seq; s->ts = ts; s->marker = (d[1] & 0x80) != 0; s->len = len - h; s->nacks = 0;
  memcpy(s->data, d + h, (size_t)(len - h));
  if (!x->have_highest || (int16_t)(seq - x->highest) > 0) { x->highest = seq; x->have_highest = 1; }
}

/* the frame whose first packet is at seq: its length into out (and
   *last its last packet), 0 not whole yet, -1 broken */
static int frame_at(struct vrx * x, uint16_t seq, uint8_t * out, int cap, uint16_t * last, int * key)
{
  int n = 0, first = 1, hl, start, count = 0;
  uint32_t ts = 0;
  for (;; seq++) {
    struct vslot * s = &x->jb[seq % VJB];
    if (!s->used || s->seq != seq) return 0;
    if ((hl = vp8_desc(s->data, s->len, &start)) < 0) return -1;
    if (first) {
      if (!start) return -1;
      ts = s->ts;
      *key = !(s->data[hl] & 1);
    } else if (s->ts != ts || start) return -1;
    if (n + s->len - hl > cap) return -1;
    if (out) memcpy(out + n, s->data + hl, (size_t)(s->len - hl));
    n += s->len - hl;
    first = 0;
    if (s->marker) { *last = seq; return n; }
    if (++count >= VJB) return -1;
  }
}

int pc_bind_video(struct pc * p, int k, const char * mid)
{
  struct vrx * x;
  if (k < 0 || k >= MAXVX) return -1;
  x = &p->vrx[k];
  if (!x->jb && !(x->jb = calloc(VJB, sizeof *x->jb))) return -1;
  x->used = 1;
  x->quiet = 1;
  snprintf(x->mid, sizeof x->mid, "%s", mid);
  x->ssrc = (uint32_t)-1;                        /* (vrx_line: reset) */
  vrx_line(p, x);
  return 0;
}

void pc_video_reader(struct pc * p, int k, int reading, int want_key)
{
  struct vrx * x = k >= 0 && k < MAXVX && p->vrx[k].used ? &p->vrx[k] : NULL;
  int was;
  if (!x) return;
  was = x->quiet;
  if (!reading) {
    if (!was) { memset(x->jb, 0, VJB * sizeof *x->jb); x->have_next = x->have_highest = 0; x->need_key = 1; }
    x->quiet = 1;
    return;
  }
  x->quiet = 0;
  if (was) x->counting = 0;
  if (was || want_key) { x->need_key = 1; ask_key(p, x); }
}

void pc_video_stats(struct pc * p, int k, struct pc_vstats * s)
{
  if (k >= 0 && k < MAXVX && p->vrx[k].used) *s = p->vrx[k].st; else memset(s, 0, sizeof *s);
}

int pc_pull_video(struct pc * p, int k, uint8_t * out, int cap, uint32_t * ts, int * key)
{
  struct vrx * x = k >= 0 && k < MAXVX && p->vrx[k].used ? &p->vrx[k] : NULL;
  uint16_t last;
  int n, i;
  if (!x || !x->jb || x->quiet) return 0;
  if (x->need_key) {
    /* (the first whole key frame held: the frames from it) */
    int best = -1;
    for (i = 0; i < VJB; i++) {
      struct vslot * s = &x->jb[i];
      int start, hl, kf;
      if (!s->used || (hl = vp8_desc(s->data, s->len, &start)) < 0 || !start || (s->data[hl] & 1)) continue;
      if (best >= 0 && (int16_t)(s->seq - x->jb[best].seq) > 0) continue;
      if (frame_at(x, s->seq, NULL, 1 << 30, &last, &kf) > 0) best = i;
    }
    if (best < 0) return 0;
    x->next = x->jb[best].seq;
    x->have_next = 1;
    x->need_key = 0;
    x->gap_since = 0;
    for (i = 0; i < VJB; i++) if (x->jb[i].used && (int16_t)(x->jb[i].seq - x->next) < 0) x->jb[i].used = 0;
  }
  if (!x->have_next) return 0;
  n = frame_at(x, x->next, out, cap, &last, key);
  if (n > 0) {
    uint16_t s;
    uint32_t t = x->jb[x->next % VJB].ts;
    for (s = x->next; s != (uint16_t)(last + 1); s++) x->jb[s % VJB].used = 0;
    x->next = (uint16_t)(last + 1);
    x->gap_since = 0;
    x->st.frames++;
    *ts = t;
    if (*key) {
      const uint8_t * f = out;
      x->st.keys++;
      if (n >= 10 && f[3] == 0x9d && f[4] == 0x01 && f[5] == 0x2a) {
        x->st.width = (f[6] | f[7] << 8) & 0x3FFF;
        x->st.height = (f[8] | f[9] << 8) & 0x3FFF;
      }
    }
    return n;
  }
  /* (broken, or a packet missing while later ones came: lost after
     VLOST ms, the frames from the next key frame) */
  if (n < 0 || (x->have_highest && (int16_t)(x->highest - x->next) > 0)) {
    long long t = now_ms();
    if (n < 0 || (x->gap_since && t - x->gap_since > VLOST)) {
      x->need_key = 1;
      x->st.lost++;
      ask_key(p, x);
    } else if (!x->gap_since) x->gap_since = t;
  }
  return 0;
}

/* the timers' (pc_tick): the missing packets asked again (NACK, RFC 4585
   6.2.1: each VNACK ms, ten times at most), a key frame asked again each
   half second while it has not come */
static void video_tick(struct pc * p)
{
  int k;
  long long t = now_ms();
  for (k = 0; k < MAXVX; k++) {
    struct vrx * x = &p->vrx[k];
    uint8_t b[12 + 4 * 32];
    int nf = 0;
    uint16_t s, end;
    if (!x->used || !x->jb || x->quiet || !x->ssrc) continue;
    if (x->need_key) { if (t - x->key_asked > 500) ask_key(p, x); continue; }
    if (!(x->fb & FB_NACK) || !x->have_next || !x->have_highest || (int16_t)(x->highest - x->next) <= 0) continue;
    end = x->highest;
    for (s = x->next; s != end && nf < 32; s++) {
      struct vslot * q = &x->jb[s % VJB];
      int i;
      if (q->used && q->seq == s) continue;
      if (q->seq != s) { q->seq = s; q->nacks = 0; q->nacked = 0; }
      if (q->nacks >= 10 || t - q->nacked < VNACK) continue;
      q->nacks++; q->nacked = t;
      /* (a FCI: this one, and the next 16 missing in its bitmask) */
      b[12 + 4 * nf] = s >> 8; b[13 + 4 * nf] = (uint8_t)s; b[14 + 4 * nf] = b[15 + 4 * nf] = 0;
      for (i = 1; i <= 16 && (uint16_t)(s + i) != end; i++) {
        struct vslot * o = &x->jb[(uint16_t)(s + i) % VJB];
        if (o->used && o->seq == (uint16_t)(s + i)) continue;
        if (o->seq != (uint16_t)(s + i)) { o->seq = (uint16_t)(s + i); o->nacks = 0; }
        if (o->nacks >= 10) continue;
        o->nacks++; o->nacked = t;
        b[14 + 4 * nf + (i <= 8 ? 1 : 0)] |= (uint8_t)(1 << ((i - 1) & 7));
      }
      nf++;
      x->st.nacks++;
    }
    if (!nf) continue;
    b[0] = 0x81; b[1] = 205; b[2] = 0; b[3] = (uint8_t)(2 + nf);
    put32(b + 4, p->ssrc); put32(b + 8, x->ssrc);
    rtcp_send(p, b, 12 + 4 * nf);
  }
}

static void rtp_in(struct pc * p, uint8_t * d, int n)
{
  int len, h, k;
  uint32_t ssrc;
  uint16_t seq;
  struct slot * s;
  struct recv * r;
  /* RTCP (RFC 5761: payload types 64 to 95 with the marker) */
  if (n >= 2 && d[1] >= 192 && d[1] <= 223) { rtcp_in(p, d, srtcp_unprotect(&p->rx, d, n)); return; }
  if (n >= 12 && (d[1] & 0x7F) != p->remote_pt) { video_in(p, d, n); return; }
  /* (only Opus's, before decrypting: a bundled video line's packets
     dropped. Its stream: the one bound to the line whose a=ssrc names it;
     else the connection's, one at a time, another taken when it has been
     quiet 300 ms) */
  if (n < 12 || (d[1] & 0x7F) != p->remote_pt) return;
  ssrc = (uint32_t)d[8] << 24 | (uint32_t)d[9] << 16 | (uint32_t)d[10] << 8 | d[11];
  for (k = 1; k < MAXRX && !(p->recv[k].used && p->recv[k].ssrc == ssrc); k++) ;
  r = &p->recv[k < MAXRX ? k : 0];
  if (k == MAXRX && ssrc != r->ssrc) {
    if (r->ssrc && now_ms() - r->last_rtp < 300) return;
    r->ssrc = ssrc;
    memset(r->jb, 0, sizeof r->jb);
    r->jb_started = 0;
  }
  if ((len = srtp_unprotect(&p->rx, d, n)) < 0) return;
  h = 12 + 4 * (d[0] & 15);
  if (d[0] & 0x10) { if (len < h + 4) return; h += 4 + 4 * (d[h + 2] << 8 | d[h + 3]); }
  if (d[0] & 0x20) { int pad = d[len - 1]; if (pad > len - h) return; len -= pad; }
  if (h >= len || len - h > 1500) return;
  seq = (uint16_t)(d[2] << 8 | d[3]);
  if (r->jb_started && (int16_t)(seq - r->next_seq) < 0) return;   /* (too late) */
  s = &r->jb[seq % JITTER];
  s->used = 1; s->seq = seq; s->len = len - h;
  memcpy(s->data, d + h, (size_t)(len - h));
  p->stats.received++;
  r->last_rtp = now_ms();
}

int pc_send_audio(struct pc * p, const int16_t * pcm, int samples)
{
  while (samples > 0) {
    int take = FRAME - p->npending;
    if (take > samples) take = samples;
    memcpy(p->pending + p->npending, pcm, (size_t)take * 2);
    p->npending += take; pcm += take; samples -= take;
    if (p->npending == FRAME) {
      uint8_t pkt[1500];
      int n;
      p->npending = 0;
      if (!p->srtp_ready || p->selected < 0) continue;
      n = opus_encode(p->enc, p->pending, FRAME, pkt + 12, 1500 - 12 - SRTP_MAX_TAG);
      if (n < 0) continue;
      pkt[0] = 0x80; pkt[1] = (uint8_t)(p->remote_pt | (p->marker ? 0x80 : 0));
      pkt[2] = p->seq >> 8; pkt[3] = (uint8_t)p->seq;
      pkt[4] = p->ts >> 24; pkt[5] = p->ts >> 16; pkt[6] = p->ts >> 8; pkt[7] = (uint8_t)p->ts;
      pkt[8] = p->ssrc >> 24; pkt[9] = p->ssrc >> 16; pkt[10] = p->ssrc >> 8; pkt[11] = (uint8_t)p->ssrc;
      p->marker = 0; p->seq++; p->ts += FRAME;
      if ((n = srtp_protect(&p->tx, pkt, 12 + n)) > 0) {
        dtls_out(p, pkt, n);
        p->stats.sent++;
      }
    }
  }
  return 0;
}

/* the jitter buffer: playing from three packets held (60 ms); a missing
   packet from the next one's FEC, or concealed; behind more than ten
   (200 ms), skipped ahead */
static void decode_next(struct pc * p, struct recv * r)
{
  struct slot * s = &r->jb[r->next_seq % JITTER], * after = &r->jb[(uint16_t)(r->next_seq + 1) % JITTER];
  int n;
  if (s->used && s->seq == r->next_seq) {
    n = opus_decode(r->dec, s->data, s->len, r->out + r->nout, FRAME, 0);
    s->used = 0;
  } else if (after->used && after->seq == (uint16_t)(r->next_seq + 1)) {
    n = opus_decode(r->dec, after->data, after->len, r->out + r->nout, FRAME, 1);
    p->stats.lost++; p->stats.concealed++;
  } else {
    n = opus_decode(r->dec, NULL, 0, r->out + r->nout, FRAME, 0);
    p->stats.concealed++;
  }
  if (n > 0) r->nout += n;
  r->next_seq++;
}

int pc_pull_stream(struct pc * p, int k, int16_t * pcm, int samples)
{
  int i, held = 0, done = 0;
  uint16_t low = 0;
  struct recv * r = k >= 0 && k < MAXRX && p->recv[k].used && p->recv[k].dec ? &p->recv[k] : NULL;
  if (!r) { memset(pcm, 0, (size_t)samples * 2); return samples; }
  for (i = 0; i < JITTER; i++) if (r->jb[i].used) {
      if (!held || (int16_t)(r->jb[i].seq - low) < 0) low = r->jb[i].seq;
      held++;
    }
  if (!r->jb_started && held >= 3) { r->jb_started = 1; r->next_seq = low; }
  if (r->jb_started && held > 10) {                /* (behind: to the oldest held) */
    for (i = 0; i < JITTER; i++) if (r->jb[i].used && (int16_t)(r->jb[i].seq - r->next_seq) < 0) r->jb[i].used = 0;
    r->next_seq = low;
  }
  if (r->jb_started && now_ms() - r->last_rtp > 1000) { r->jb_started = 0; r->nout = 0; }
  while (done < samples) {
    int take;
    if (r->nout == 0) {
      if (!r->jb_started) break;
      decode_next(p, r);
      if (r->nout == 0) break;
    }
    take = r->nout < samples - done ? r->nout : samples - done;
    memcpy(pcm + done, r->out, (size_t)take * 2);
    memmove(r->out, r->out + take, (size_t)(r->nout - take) * 2);
    r->nout -= take;
    done += take;
  }
  if (done < samples) memset(pcm + done, 0, (size_t)(samples - done) * 2);
  return samples;
}

int pc_pull_audio(struct pc * p, int16_t * pcm, int samples) { return pc_pull_stream(p, 0, pcm, samples); }

int pc_bind_stream(struct pc * p, int k, const char * mid)
{
  struct recv * r;
  const struct mline * m;
  int err;
  if (k < 1 || k >= MAXRX) return -1;
  r = &p->recv[k];
  if (!r->dec && !(r->dec = opus_decoder_create(48000, 1, &err))) return -1;
  r->used = 1;
  snprintf(r->mid, sizeof r->mid, "%s", mid);
  m = remote_line(p, r->mid);
  r->ssrc = m ? m->ssrc : 0;
  memset(r->jb, 0, sizeof r->jb);
  r->jb_started = 0;
  r->nout = 0;
  return 0;
}

/* ---- the datagrams in (RFC 7983's demultiplexing) ---- */

void pc_input(struct pc * p, int l, uint32_t ip, int port, const uint8_t * data, int len)
{
  uint8_t d[1600];
  if (len <= 0 || len > (int)sizeof d) return;
  p->stats.dgrams_received++;
  p->stats.bytes_received += (unsigned)len;
  memcpy(d, data, (size_t)len);
  if (d[0] < 4) { stun_in(p, l, ip, port, d, len); return; }
  if (dtls_is(d, len)) {
    int r = find_remote(p, ip, port), i;
    if (!p->dtls) return;
    /* (the client's hello before our checks ended: its pair, selected) */
    if (p->selected < 0 && r >= 0 && (i = pair_of(p, l, r)) >= 0 && p->pairs[i].state == P_SUCCEEDED) select_pair(p, i);
    p->dtls_started = 1;
    dtls_progress(p, dtls_handle(p->dtls, d, len));
    /* (after the handshake: application data, SCTP's) */
    if (p->srtp_ready) {
      uint8_t a[4096];
      int n;
      while ((n = dtls_read(p->dtls, a, sizeof a)) > 0) if (p->sctp) sctp_input(p->sctp, a, n);
    }
    return;
  }
  if (d[0] >= 128 && d[0] <= 191 && p->srtp_ready) rtp_in(p, d, len);
}

void pc_tick(struct pc * p)
{
  ice_tick(p);
  if (p->sctp) sctp_tick(p->sctp);
  video_tick(p);
  if (p->dtls && p->dtls_started && !p->srtp_ready && dtls_timeout(p->dtls) == 0) dtls_progress(p, dtls_handle(p->dtls, NULL, 0));
}

void pc_stats(struct pc * p, struct pc_stats * s)
{
  *s = p->stats;
  if (p->selected >= 0) {
    const struct pair * x = &p->pairs[p->selected];
    s->selected = 1;
    s->local_ip = p->local[x->l].ip; s->local_port = p->local[x->l].port; s->local_type = p->local[x->l].type;
    s->remote_ip = p->remote[x->r].ip; s->remote_port = p->remote[x->r].port; s->remote_type = p->remote[x->r].type;
  }
  s->srtp_profile = p->srtp_ready ? dtls_srtp_profile(p->dtls) : 0;
  s->dtls_role = p->dtls ? (p->dtls_server ? 2 : 1) : 0;
}

/* ---- data channels ---- */

static void dc_emit(struct pc * p, const char * kind, int h, const uint8_t * d, int len)
{
  if (p->cb.dc_event) p->cb.dc_event(p->arg, kind, h, d, len);
}

static int dc_by_id(struct pc * p, int id)
{
  int h;
  for (h = 0; h < MAXDC; h++) if (p->dc[h].used && p->dc[h].id == id && p->dc[h].state != DC_CLOSED) return h;
  return -1;
}

static void dc_closed(struct pc * p, int h)
{
  if (p->dc[h].state == DC_CLOSED) return;
  p->dc[h].state = DC_CLOSED;
  dc_emit(p, "dc.close", h, NULL, 0);
  p->dc[h].used = 0;
}

/* (the channel opened: its id chosen if the page left it, DCEP's OPEN
   sent unless negotiated (RFC 8832 5.1: ordered, reliable)) */
static void dc_start(struct pc * p, int h)
{
  struct dc * d = &p->dc[h];
  uint8_t m[16 + 512], idb[2];
  if (d->id < 0) {
    int id;
    for (id = p->dtls_server ? 1 : 0; id < SCTP_STREAMS && dc_by_id(p, id) >= 0; id += 2) ;
    if (id >= SCTP_STREAMS) { dc_closed(p, h); return; }
    d->id = id;
  }
  if (!d->negotiated) {
    int ll = (int)strlen(d->label), pl = (int)strlen(d->proto);
    m[0] = 0x03;
    m[1] = (uint8_t)((d->ordered ? 0 : 0x80) | (d->max_rtx >= 0 ? 0x01 : d->max_ms >= 0 ? 0x02 : 0));
    m[2] = 1; m[3] = 0;                                         /* (priority 256: normal) */
    {
      uint32_t r = (uint32_t)(d->max_rtx >= 0 ? d->max_rtx : d->max_ms >= 0 ? d->max_ms : 0);
      m[4] = r >> 24; m[5] = r >> 16; m[6] = r >> 8; m[7] = (uint8_t)r;
    }
    m[8] = (uint8_t)(ll >> 8); m[9] = (uint8_t)ll; m[10] = (uint8_t)(pl >> 8); m[11] = (uint8_t)pl;
    memcpy(m + 12, d->label, (size_t)ll); memcpy(m + 12 + ll, d->proto, (size_t)pl);
    sctp_send(p->sctp, d->id, 50, m, 12 + ll + pl, 0, -1, -1);
  }
  d->state = DC_OPEN;
  idb[0] = (uint8_t)(d->id >> 8); idb[1] = (uint8_t)d->id;
  dc_emit(p, "dc.open", h, idb, 2);
}

static int dc_new(struct pc * p)
{
  int h;
  for (h = 0; h < MAXDC; h++) if (!p->dc[h].used) { memset(&p->dc[h], 0, sizeof p->dc[h]); p->dc[h].used = 1; return h; }
  return -1;
}

static uint32_t rd32(const uint8_t * d) { return (uint32_t)d[0] << 24 | (uint32_t)d[1] << 16 | (uint32_t)d[2] << 8 | d[3]; }

/* DCEP (RFC 8832): the peer's OPEN (a channel, our ACK), its ACK */
static void dcep_in(struct pc * p, int stream, const uint8_t * d, int len)
{
  int h, ll, pl;
  struct dc * c;
  uint8_t info[2 + 1 + 4 + 4 + 1 + 2 + 512], ack = 0x02;
  if (len < 1 || d[0] != 0x03 || len < 12) return;
  ll = d[8] << 8 | d[9]; pl = d[10] << 8 | d[11];
  if (12 + ll + pl > len || ll > 255 || pl > 255 || dc_by_id(p, stream) >= 0 || (h = dc_new(p)) < 0) return;
  c = &p->dc[h];
  c->id = stream;
  c->ordered = !(d[1] & 0x80);
  c->max_rtx = (d[1] & 0x7F) == 0x01 ? (int)rd32(d + 4) : -1;
  c->max_ms = (d[1] & 0x7F) == 0x02 ? (int)rd32(d + 4) : -1;
  memcpy(c->label, d + 12, (size_t)ll); c->label[ll] = 0;
  memcpy(c->proto, d + 12 + ll, (size_t)pl); c->proto[pl] = 0;
  c->state = DC_OPEN;
  sctp_send(p->sctp, stream, 50, &ack, 1, 0, -1, -1);
  info[0] = (uint8_t)(stream >> 8); info[1] = (uint8_t)stream; info[2] = (uint8_t)c->ordered;
  info[3] = (uint8_t)(c->max_rtx >> 24); info[4] = (uint8_t)(c->max_rtx >> 16); info[5] = (uint8_t)(c->max_rtx >> 8); info[6] = (uint8_t)c->max_rtx;
  info[7] = (uint8_t)(c->max_ms >> 24); info[8] = (uint8_t)(c->max_ms >> 16); info[9] = (uint8_t)(c->max_ms >> 8); info[10] = (uint8_t)c->max_ms;
  info[11] = 0; info[12] = (uint8_t)(ll >> 8); info[13] = (uint8_t)ll;
  memcpy(info + 14, c->label, (size_t)ll); memcpy(info + 14 + ll, c->proto, (size_t)pl);
  dc_emit(p, "dc.channel", h, info, 14 + ll + pl);
  info[0] = (uint8_t)(stream >> 8); info[1] = (uint8_t)stream;
  dc_emit(p, "dc.open", h, info, 2);
}

static void sctp_out_cb(void * arg, const uint8_t * pkt, int len)
{
  struct pc * p = arg;
  static int told;
  if (p->dtls && dtls_write(p->dtls, pkt, len) < 0 && !told++) fprintf(stderr, "rtcd: DTLS refused an SCTP packet of %d bytes\n", len);
}

/* a message: DCEP's (PPID 50), text (51; 56 empty), binary (53; 57 empty) */
static void sctp_message_cb(void * arg, int stream, uint32_t ppid, const uint8_t * d, int len)
{
  struct pc * p = arg;
  int h, binary = ppid == 53 || ppid == 57, empty = ppid == 56 || ppid == 57;
  uint8_t * m;
  if (ppid == 50) { dcep_in(p, stream, d, len); return; }
  if ((h = dc_by_id(p, stream)) < 0 || p->dc[h].state != DC_OPEN || (ppid != 51 && ppid != 53 && !empty)) return;
  if (empty) len = 0;
  if (!(m = malloc((size_t)len + 1))) return;
  m[0] = (uint8_t)binary;
  memcpy(m + 1, d, (size_t)len);
  dc_emit(p, "dc.message", h, m, len + 1);
  free(m);
}

static void sctp_event_cb(void * arg, int kind, int stream)
{
  struct pc * p = arg;
  int h;
  if (kind == SCTP_UP) {
    for (h = 0; h < MAXDC; h++) if (p->dc[h].used && p->dc[h].state == DC_CONNECTING) dc_start(p, h);
  } else if (kind == SCTP_DOWN) {
    for (h = 0; h < MAXDC; h++) if (p->dc[h].used) dc_closed(p, h);
  } else if (kind == SCTP_RESET && (h = dc_by_id(p, stream)) >= 0) {
    /* (the peer closed it, or answered our closing: ours reset too) */
    if (!p->dc[h].reset_out) { sctp_reset(p->sctp, stream); p->dc[h].reset_out = 1; }
    dc_closed(p, h);
  }
}

/* the association, when both descriptions have an application line and
   DTLS is up (both ends start it, as Chrome's and Firefox's do) */
static void sctp_maybe(struct pc * p)
{
  static const struct sctp_callbacks cb = { sctp_out_cb, sctp_message_cb, sctp_event_cb };
  if (p->sctp || !p->sctp_local || !p->sctp_remote || !p->srtp_ready) return;
  if (!(p->sctp = sctp_new(&cb, p))) return;
  sctp_connect(p->sctp);
}

int pc_dc_open(struct pc * p, int id, const char * label, const char * protocol, int ordered, int max_rtx, int max_ms, int negotiated)
{
  int h;
  if ((id >= SCTP_STREAMS) || (id >= 0 && dc_by_id(p, id) >= 0) || (h = dc_new(p)) < 0) return -1;
  p->dc[h].id = id; p->dc[h].ordered = ordered; p->dc[h].max_rtx = max_rtx; p->dc[h].max_ms = max_ms; p->dc[h].negotiated = negotiated;
  snprintf(p->dc[h].label, sizeof p->dc[h].label, "%s", label ? label : "");
  snprintf(p->dc[h].proto, sizeof p->dc[h].proto, "%s", protocol ? protocol : "");
  p->dc[h].state = DC_CONNECTING;
  if (p->sctp && sctp_up(p->sctp)) dc_start(p, h);
  return h;
}

int pc_dc_send(struct pc * p, int h, int binary, const uint8_t * data, int len)
{
  struct dc * d;
  static const uint8_t zero = 0;
  if (h < 0 || h >= MAXDC || !(d = &p->dc[h])->used || d->state != DC_OPEN || !p->sctp) return -1;
  /* (an empty message: one byte, PPID 56 or 57, RFC 8831 6.6) */
  if (len == 0) return sctp_send(p->sctp, d->id, binary ? 57 : 56, &zero, 1, !d->ordered, d->max_rtx, d->max_ms);
  return sctp_send(p->sctp, d->id, binary ? 53 : 51, data, len, !d->ordered, d->max_rtx, d->max_ms);
}

long pc_dc_buffered(struct pc * p, int h)
{
  if (h < 0 || h >= MAXDC || !p->dc[h].used || !p->sctp || p->dc[h].id < 0) return 0;
  return sctp_buffered(p->sctp, p->dc[h].id);
}

void pc_dc_close(struct pc * p, int h)
{
  struct dc * d;
  if (h < 0 || h >= MAXDC || !(d = &p->dc[h])->used || d->state == DC_CLOSED || d->state == DC_CLOSING) return;
  if (d->state == DC_CONNECTING || !p->sctp || !sctp_up(p->sctp)) { dc_closed(p, h); return; }
  d->state = DC_CLOSING;
  if (!d->reset_out) { sctp_reset(p->sctp, d->id); d->reset_out = 1; }
}
