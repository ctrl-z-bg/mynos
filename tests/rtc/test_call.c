/* test_call.c: a whole call on the host (services/rtc/pc.c): two peer
   connections in one process, their datagrams through a pretend network;
   the offer and answer exchanged, ICE, DTLS-SRTP, Opus both ways; a tone
   sent, heard at the other end; then the same with a packet in ten lost;
   then video received (VP8's frames rebuilt, NACK, RTX, PLI); then video
   sent (libvpx's VP8 encoded, packetized, NACK answered by RTX, a key
   frame for PLI/FIR) */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <math.h>
#include <unistd.h>
#include "../../services/rtc/pc.h"
#include "../../services/rtc/venc.h"

static int fails;
static void check(const char * what, int ok) { printf("%-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }

/* the network: each end's address, the datagrams in flight */
#define A_IP 0x0A000001u
#define B_IP 0x0A000002u
struct dgram { uint32_t from, to; int fport, tport, len; uint8_t d[1600]; };
static struct dgram net[512], copy[512];
static int innet, drop_every, sent_rtp;
/* (video sent: A's VP8 packets counted, two dropped by their number; its
   RTX dropped while rtx_blocked) */
static int vcount, vdrop1 = -1, vdrop2 = -1, rtx_blocked, rtx_dropped;
struct end { struct pc * pc; const char * name; char state[32], ice[32]; char cands[8][128]; int ncands; uint32_t ip;
             /* data channels: opened (their ids), the peer's (its label), messages (the last), closed */
             int opens, open_ids[4], channels, msgs, closes, last_binary; char channel_label[64], last[64]; };
static struct end A = { .name = "A", .ip = A_IP }, B = { .name = "B", .ip = B_IP };

static void send_cb(void * arg, int local, uint32_t ip, int port, const uint8_t * d, int n)
{
  struct end * e = arg;
  (void)local;
  if (innet == 512 || n > 1600) return;
  if (d[0] >= 128 && d[0] <= 191 && drop_every && ++sent_rtp % drop_every == 0) return;   /* (lost) */
  if (e->ip == A_IP && n >= 12 && d[0] >= 128 && d[0] <= 191 && (d[1] < 192 || d[1] > 223)) {
    if ((d[1] & 0x7F) == 96 && (++vcount == vdrop1 || vcount == vdrop2)) { if (vcount == vdrop2) rtx_blocked = 1; return; }
    if ((d[1] & 0x7F) == 97 && rtx_blocked) { rtx_dropped++; return; }
  }
  net[innet].from = e->ip; net[innet].fport = 5000; net[innet].to = ip; net[innet].tport = port; net[innet].len = n;
  memcpy(net[innet].d, d, (size_t)n);
  innet++;
}

static void event_cb(void * arg, const char * kind, const char * v)
{
  struct end * e = arg;
  if (!strcmp(kind, "icecandidate") && e->ncands < 8) snprintf(e->cands[e->ncands++], 128, "%s", v);
  else if (!strcmp(kind, "connectionstate")) snprintf(e->state, 32, "%s", v);
  else if (!strcmp(kind, "iceconnectionstate")) snprintf(e->ice, 32, "%s", v);
  else if (!strcmp(kind, "error")) printf("  %s: error: %s\n", e->name, v);
}

static void deliver(void)
{
  int i, n = innet;
  memcpy(copy, net, sizeof net[0] * (size_t)n);
  innet = 0;
  for (i = 0; i < n; i++) {
    struct end * e = copy[i].to == A_IP ? &A : copy[i].to == B_IP ? &B : NULL;
    if (e) pc_input(e->pc, 0, copy[i].from, copy[i].fport, copy[i].d, copy[i].len);
  }
}

static void dc_cb(void * arg, const char * kind, int h, const uint8_t * d, int len)
{
  struct end * e = arg;
  (void)h;
  if (!strcmp(kind, "dc.open") && len == 2 && e->opens < 4) e->open_ids[e->opens++] = d[0] << 8 | d[1];
  else if (!strcmp(kind, "dc.channel") && len >= 14) { int ll = d[12] << 8 | d[13]; e->channels++; snprintf(e->channel_label, sizeof e->channel_label, "%.*s", ll, (const char *)d + 14); }
  else if (!strcmp(kind, "dc.message") && len >= 1) { e->msgs++; e->last_binary = d[0]; snprintf(e->last, sizeof e->last, "%.*s", len - 1, (const char *)d + 1); }
  else if (!strcmp(kind, "dc.close")) e->closes++;
}

/* (the mDNS names: the ends' own) */
#define A_NAME "1f0e3dad-9990-4be5-9f3c-3a0b5ad6a1c1.local"
#define B_NAME "6c8349cc-7260-4e62-9a6f-2e8f0d1a2b3c.local"
static int resolve_cb(void * arg, const char * name, uint32_t * ip)
{
  (void)arg;
  if (!strcmp(name, A_NAME)) { *ip = A_IP; return 0; }
  if (!strcmp(name, B_NAME)) { *ip = B_IP; return 0; }
  return -1;
}

/* a call: a tone from A for 5 s, what B pulls after 2 s measured; the
   candidates' addresses as mDNS names (mdns), or not; the m-lines of the
   offer and the answer (olay, alay: pc.h's layouts, NULL: one audio
   line), the descriptions kept in last_offer, last_answer */
static char * last_offer, * last_answer;
/* (route: B's stream 1 bound to A's audio line, mid "0": what B hears
   measured there; stream 0's energy kept in other_rms) */
static int route;
static double other_rms;
static int count(const char * s, const char * w)
{
  int n = 0;
  while (s && (s = strstr(s, w))) { n++; s++; }
  return n;
}
static void call(int drop, int mdns, const char * olay, const char * alay, double * rms, double * hz, unsigned * concealed)
{
  const struct pc_callbacks cb = { send_cb, event_cb, resolve_cb, dc_cb };
  char * offer, * answer;
  int i, ms, ngot = 0;
  static int16_t tone[960], got[960 * 150];
  double ph = 0, s = 0, other = 0;
  int nother = 0;
  int z = 0;
  struct pc_stats st;
  A.state[0] = B.state[0] = A.ice[0] = B.ice[0] = 0;
  A.ncands = B.ncands = 0;
  drop_every = drop; sent_rtp = 0; innet = 0;
  A.pc = pc_new(&cb, &A); B.pc = pc_new(&cb, &B);
  A.opens = B.opens = A.channels = B.channels = A.msgs = B.msgs = A.closes = B.closes = 0;
  if (olay && strstr(olay, "application")) {
    /* (one by DCEP from A, one negotiated by both, id 7) */
    pc_dc_open(A.pc, -1, "chat", "", 1, -1, -1, 0);
    pc_dc_open(A.pc, 7, "neg", "", 0, 0, -1, 1);
    pc_dc_open(B.pc, 7, "neg", "", 0, 0, -1, 1);
  }
  pc_add_local(A.pc, A_IP, 5000, mdns ? A_NAME : NULL); pc_add_local(B.pc, B_IP, 5000, mdns ? B_NAME : NULL);
  offer = pc_create_offer(A.pc, olay);
  pc_set_remote(B.pc, offer, 1);
  if (route) pc_bind_stream(B.pc, 1, "0");
  answer = pc_create_answer(B.pc, alay);
  pc_set_remote(A.pc, answer, 0);
  for (i = 0; i < B.ncands; i++) pc_add_remote_candidate(A.pc, B.cands[i]);
  for (i = 0; i < A.ncands; i++) pc_add_remote_candidate(B.pc, A.cands[i]);
  for (ms = 0; ms < 5000; ms += 10) {             /* (10 ms turns) */
    pc_tick(A.pc); pc_tick(B.pc);
    deliver(); deliver();
    if (olay && strstr(olay, "application")) {
      if (ms == 2500) { pc_dc_send(A.pc, 0, 0, (const uint8_t *)"hello", 5); pc_dc_send(B.pc, 0, 1, (const uint8_t *)"\x01\x02", 2); }
      if (ms == 3000) pc_dc_close(A.pc, 0);
    }
    if (ms % 20 == 0) {
      int16_t mute[960] = { 0 }, sink[960];
      for (i = 0; i < 960; i++) { tone[i] = (int16_t)(8000 * sin(ph)); ph += 2 * M_PI * 440 / 48000; }
      pc_send_audio(A.pc, tone, 960);
      pc_send_audio(B.pc, mute, 960);
      if (ms >= 2000 && ngot + 960 <= (int)(sizeof got / 2)) {
        if (route) {
          int j;
          pc_pull_stream(B.pc, 1, got + ngot, 960);
          pc_pull_audio(B.pc, sink, 960);
          for (j = 0; j < 960; j++) other += (double)sink[j] * sink[j];
          nother += 960;
        } else pc_pull_audio(B.pc, got + ngot, 960);
        ngot += 960;
      }
      else pc_pull_audio(B.pc, sink, 960);
    }
    usleep(10000);
  }
  for (i = 0; i < ngot; i++) s += (double)got[i] * got[i];
  for (i = 1; i < ngot; i++) z += (got[i - 1] < 0) != (got[i] < 0);
  *rms = ngot ? sqrt(s / ngot) : 0;
  other_rms = nother ? sqrt(other / nother) : 0;
  *hz = ngot ? z / 2.0 / (ngot / 48000.0) : 0;
  pc_stats(B.pc, &st);
  *concealed = st.concealed;
  free(last_offer); free(last_answer);
  last_offer = offer; last_answer = answer;
}

/* received video (VP8, RFC 7741): A's video line sends, the test its
   packets (pc_send_rtp: a frame of 1300 bytes each 30 ms, three packets,
   its bytes its number's); B's stream 0 bound to that line, read from
   1 s on. A packet of the first frame after 1.5 s lost, sent again (RTX)
   once B asks (NACK); one of frame 80 lost for good: B drops the frames until the
   key frame it asks for (PLI) */
#define VFRAME 1300
static struct { int frames, keys, bad, order, got[400]; } vg;
static int resent_frame;
static void video_call(unsigned * plis, unsigned * nacked, int * key_after)
{
  const struct pc_callbacks cb = { send_cb, event_cb, resolve_cb, dc_cb };
  char * offer, * answer;
  const char * q;
  unsigned vs = 0, xs = 0, seen_plis = 0, seen_nacks = 0;
  int ms, i, f = 0, key_next = 1, rtx_pt = 0, resend = -1, last = -1;
  uint16_t seq = 1000, rtx_seq = 7;
  static uint8_t hist[256][12 + 1 + 500];
  static int hlen[256];
  struct pc_stats st;
  memset(&vg, 0, sizeof vg);
  *key_after = -1;
  resent_frame = -1;
  A.state[0] = B.state[0] = A.ice[0] = B.ice[0] = 0;
  A.ncands = B.ncands = 0;
  drop_every = 0; innet = 0;
  A.pc = pc_new(&cb, &A); B.pc = pc_new(&cb, &B);
  pc_add_local(A.pc, A_IP, 5000, NULL); pc_add_local(B.pc, B_IP, 5000, NULL);
  offer = pc_create_offer(A.pc, "audio 0 sendrecv\nvideo 1 sendonly\n");
  pc_set_remote(B.pc, offer, 1);
  pc_bind_video(B.pc, 0, "1");
  answer = pc_create_answer(B.pc, "audio 0 sendrecv\nvideo 1 recvonly\n");
  pc_set_remote(A.pc, answer, 0);
  for (i = 0; i < B.ncands; i++) pc_add_remote_candidate(A.pc, B.cands[i]);
  for (i = 0; i < A.ncands; i++) pc_add_remote_candidate(B.pc, A.cands[i]);
  if ((q = strstr(offer, "a=ssrc-group:FID "))) sscanf(q + 17, "%u %u", &vs, &xs);
  if ((q = strstr(answer, " apt=96"))) { while (q > answer && q[-1] != ':') q--; rtx_pt = atoi(q); }
  for (ms = 0; ms < 6000; ms += 10) {
    uint8_t out[VFRAME + 64];
    uint32_t ts;
    int key, n;
    pc_tick(A.pc); pc_tick(B.pc);
    deliver(); deliver();
    pc_video_reader(B.pc, 0, ms >= 1000, 0);
    pc_stats(A.pc, &st);
    if (st.plis_received + st.firs_received != seen_plis) { seen_plis = st.plis_received + st.firs_received; key_next = 1; }
    /* (asked again: frame 10's lost packet, as RTX: its sequence number
       first, then its payload) */
    if (st.nacked_received != seen_nacks) {
      seen_nacks = st.nacked_received;
      if (resend >= 0 && rtx_pt) {
        uint8_t r[12 + 2 + 1 + 500 + 16];
        int h = resend % 256;
        memcpy(r, hist[h], 12);
        r[1] = (uint8_t)((hist[h][1] & 0x80) | rtx_pt);
        r[2] = rtx_seq >> 8; r[3] = (uint8_t)rtx_seq; rtx_seq++;
        r[8] = xs >> 24; r[9] = xs >> 16; r[10] = xs >> 8; r[11] = (uint8_t)xs;
        r[12] = hist[h][2]; r[13] = hist[h][3];
        memcpy(r + 14, hist[h] + 12, (size_t)(hlen[h] - 12));
        pc_send_rtp(A.pc, r, hlen[h] + 2);
        resend = -1;
      }
    }
    if (ms % 30 == 0 && !strcmp(A.state, "connected") && f < 400) {
      uint8_t frame[VFRAME];
      int k = key_next, part;
      for (i = 0; i < VFRAME; i++) frame[i] = (uint8_t)(f + i);
      frame[0] = k ? 0x00 : 0x01;                /* (the frame tag's P bit: 0 a key frame) */
      if (k) { frame[3] = 0x9d; frame[4] = 0x01; frame[5] = 0x2a; frame[6] = 64; frame[7] = 0; frame[8] = 48; frame[9] = 0; }
      if (k && f > 80 && *key_after < 0) *key_after = f;
      if (ms >= 1500 && resent_frame < 0) resent_frame = f;
      key_next = 0;
      for (part = 0; part < 3; part++) {
        uint8_t pk[12 + 1 + 500 + 16];
        int from = part * 434, len = part < 2 ? 434 : VFRAME - 868, h = seq % 256;
        uint32_t ts = (uint32_t)f * 3000;
        pk[0] = 0x80; pk[1] = (uint8_t)(96 | (part == 2 ? 0x80 : 0));
        pk[2] = seq >> 8; pk[3] = (uint8_t)seq;
        pk[4] = ts >> 24; pk[5] = ts >> 16; pk[6] = ts >> 8; pk[7] = (uint8_t)ts;
        pk[8] = vs >> 24; pk[9] = vs >> 16; pk[10] = vs >> 8; pk[11] = (uint8_t)vs;
        pk[12] = part == 0 ? 0x10 : 0x00;        /* (VP8's descriptor: S on the first) */
        memcpy(pk + 13, frame + from, (size_t)len);
        memcpy(hist[h], pk, (size_t)(13 + len)); hlen[h] = 13 + len;
        if (part == 1 && f == resent_frame) { resend = seq; seq++; continue; }   /* (lost, sent again) */
        if (part == 1 && f == 80) { seq++; continue; }                            /* (lost for good) */
        pc_send_rtp(A.pc, pk, 13 + len);
        seq++;
      }
      f++;
    }
    while ((n = pc_pull_video(B.pc, 0, out, sizeof out, &ts, &key)) > 0) {
      int fr = (int)(ts / 3000), ok = n == VFRAME && out[0] == (key ? 0x00 : 0x01);
      for (i = 10; ok && i < VFRAME; i++) ok = out[i] == (uint8_t)(fr + i);
      if (!ok) vg.bad++;
      if (fr <= last) vg.order++;
      last = fr;
      vg.frames++; vg.keys += key;
      if (fr >= 0 && fr < 400) vg.got[fr] = 1;
    }
    usleep(10000);
  }
  pc_stats(A.pc, &st);
  *plis = st.plis_received + st.firs_received;
  *nacked = st.nacked_received;
  free(last_offer); free(last_answer);
  last_offer = offer; last_answer = answer;
}

/* video sent: A encodes a moving picture (320x180, 15 a second) and sends
   it on its sendonly video line; B rebuilds the frames. A's 40th packet
   lost (B's NACK, A's RTX); its 100th lost for good (its RTX dropped for
   a second): B asks for a key frame, A encodes one */
static struct { int frames, keys, bad; } vs;
static void video_send_call(struct pc_vtstats * st, char ** answer2)
{
  const struct pc_callbacks cb = { send_cb, event_cb, resolve_cb, dc_cb };
  char * offer, * answer;
  struct venc * enc = venc_new(320, 180, 15, 300);
  static uint8_t pic[320 * 180 * 3 / 2], frame[256 * 1024];
  int ms, i, f = 0, blocked_at = -1;
  memset(&vs, 0, sizeof vs);
  A.state[0] = B.state[0] = A.ice[0] = B.ice[0] = 0;
  A.ncands = B.ncands = 0;
  drop_every = 0; innet = 0; vcount = 0; vdrop1 = 40; vdrop2 = 100; rtx_blocked = 0; rtx_dropped = 0;
  A.pc = pc_new(&cb, &A); B.pc = pc_new(&cb, &B);
  pc_add_local(A.pc, A_IP, 5000, NULL); pc_add_local(B.pc, B_IP, 5000, NULL);
  offer = pc_create_offer(A.pc, "audio 0 sendrecv\nvideo 1 sendonly\n");
  pc_set_remote(B.pc, offer, 1);
  pc_bind_video(B.pc, 0, "1");
  answer = pc_create_answer(B.pc, "audio 0 sendrecv\nvideo 1 recvonly\n");
  pc_set_remote(A.pc, answer, 0);
  for (i = 0; i < B.ncands; i++) pc_add_remote_candidate(A.pc, B.cands[i]);
  for (i = 0; i < A.ncands; i++) pc_add_remote_candidate(B.pc, A.cands[i]);
  for (ms = 0; ms < 9000 && enc; ms += 10) {
    uint8_t out[256 * 1024];
    uint32_t ts;
    int key, n;
    pc_tick(A.pc); pc_tick(B.pc);
    deliver(); deliver();
    pc_video_reader(B.pc, 0, 1, 0);
    if (rtx_blocked && blocked_at < 0) blocked_at = ms;
    if (blocked_at >= 0 && ms - blocked_at > 1000) rtx_blocked = 0;
    if (ms % 70 == 0 && !strcmp(A.state, "connected")) {
      int x, y, got_key, len;
      /* (a gradient sliding by, a bright square moving) */
      for (y = 0; y < 180; y++) for (x = 0; x < 320; x++)
        pic[y * 320 + x] = (uint8_t)((x + f * 4) & 0xFF) / 2 + ((x / 16 + y / 16 + f / 4) % 3 == 0 ? 100 : 16);
      memset(pic + 320 * 180, 128, 320 * 180 / 2);
      key = pc_video_key_asked(A.pc, "1");
      len = venc_encode(enc, pic, (long long)f * 70000, key, frame, sizeof frame, &got_key);
      if (len > 0) pc_send_video(A.pc, "1", frame, len, (uint32_t)f * 6300, got_key);
      f++;
    }
    while ((n = pc_pull_video(B.pc, 0, out, sizeof out, &ts, &key)) > 0) {
      int ok = (out[0] & 1) == !key;
      if (key) ok = ok && n >= 10 && out[3] == 0x9d && out[4] == 0x01 && out[5] == 0x2a
                && ((out[6] | out[7] << 8) & 0x3FFF) == 320 && ((out[8] | out[9] << 8) & 0x3FFF) == 180;
      if (!ok) vs.bad++;
      vs.frames++; vs.keys += key;
    }
    usleep(10000);
  }
  memset(st, 0, sizeof *st);
  pc_video_sent_stats(A.pc, "1", st);
  venc_free(enc);
  /* (an answer that sends video: its SSRCs, as an offer's) */
  {
    struct pc * c = pc_new(&cb, &B);
    pc_add_local(c, B_IP, 5001, NULL);
    pc_set_remote(c, offer, 1);
    *answer2 = pc_create_answer(c, "audio 0 sendrecv\nvideo 1 sendrecv\n");
    pc_free(c);
  }
  free(last_offer); free(last_answer);
  last_offer = offer; last_answer = answer;
}

int main(void)
{
  double rms, hz;
  unsigned concealed;
  call(0, 0, NULL, NULL, &rms, &hz, &concealed);
  printf("  A: %s/%s, B: %s/%s; B heard rms %.0f, %.1f Hz, %u concealed\n", A.ice, A.state, B.ice, B.state, rms, hz, concealed);
  check("ICE and DTLS: both ends connected", !strcmp(A.state, "connected") && !strcmp(B.state, "connected"));
  check("the tone heard at the other end (440 Hz, about 5600 rms)", fabs(hz - 440) < 5 && rms > 4000 && rms < 7000);
  pc_free(A.pc); pc_free(B.pc);
  call(10, 0, NULL, NULL, &rms, &hz, &concealed);
  printf("  a packet in ten lost: B heard rms %.0f, %.1f Hz, %u concealed\n", rms, hz, concealed);
  check("... a packet in ten lost: still the tone, the losses concealed", fabs(hz - 440) < 10 && rms > 3000 && concealed > 0);
  pc_free(A.pc); pc_free(B.pc);
  call(0, 1, NULL, NULL, &rms, &hz, &concealed);
  printf("  mDNS names: A's candidate %s; B: %s, heard rms %.0f, %.1f Hz\n", A.ncands ? A.cands[0] : "none", B.state, rms, hz);
  check("mDNS names: the candidates name no address", A.ncands == 1 && strstr(A.cands[0], A_NAME) && !strstr(A.cands[0], "10.") && B.ncands == 1 && strstr(B.cands[0], B_NAME));
  check("... both ends connected through them, the tone heard", !strcmp(A.state, "connected") && !strcmp(B.state, "connected") && fabs(hz - 440) < 5);
  pc_free(A.pc); pc_free(B.pc);
  /* (Meet's kind of offer: a video line first, two audio lines, a data
     channel's line refused) */
  call(0, 0, "video v0 recvonly\naudio a1 sendrecv\naudio a2 recvonly\napplication d3 reject\n",
       "video v0 inactive\naudio a1 sendrecv\naudio a2 inactive\napplication d3 reject\n", &rms, &hz, &concealed);
  printf("  four m-lines: B: %s, heard rms %.0f, %.1f Hz\n", B.state, rms, hz);
  check("four m-lines: bundled but the refused one, the first carrying the candidates",
        last_offer && strstr(last_offer, "a=group:BUNDLE v0 a1 a2\r\n") && strstr(last_offer, "m=video 9 UDP/TLS/RTP/SAVPF 96 97\r\n")
        && strstr(last_offer, "m=application 0 ") && strstr(last_offer, "a=mid:v0\r\na=recvonly\r\n")
        && strstr(strstr(last_offer, "m=video"), "a=candidate:") < strstr(last_offer, "m=audio"));
  check("... the answer: VP8 on the video line, the second audio inactive, one ssrc (the first audio's)",
        last_answer && strstr(last_answer, "a=rtpmap:96 VP8/90000") && strstr(last_answer, "a=mid:a2\r\na=inactive\r\n")
        && count(last_answer, " cname:") == 1 && strstr(last_answer, "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n")
        && strstr(last_answer, "m=application 0 "));
  check("... the call on the first audio line: connected, the tone heard", !strcmp(A.state, "connected") && !strcmp(B.state, "connected") && fabs(hz - 440) < 5);
  pc_free(A.pc); pc_free(B.pc);
  /* (an SFU's way: B's stream 1 bound to A's line, by the SSRC A's
     description names there) */
  route = 1;
  call(0, 0, NULL, NULL, &rms, &hz, &concealed);
  route = 0;
  printf("  a stream bound to A's line: rms %.0f, %.1f Hz; the connection's stream rms %.0f\n", rms, hz, other_rms);
  check("a stream bound to a line: A's tone there, by its SSRC, not in the connection's", fabs(hz - 440) < 5 && rms > 4000 && other_rms < 50);
  pc_free(A.pc); pc_free(B.pc);
  /* (data channels: an application line beside the audio) */
  call(0, 0, "audio 0 sendrecv\napplication 1 sendrecv\n", "audio 0 sendrecv\napplication 1 sendrecv\n", &rms, &hz, &concealed);
  printf("  data channels: A opened %d (ids %d, %d), B %d; B's peer channel \"%s\"; B got %d (\"%s\"), A %d (binary %d); closed A %d, B %d\n",
         A.opens, A.open_ids[0], A.open_ids[1], B.opens, B.channel_label, B.msgs, B.last, A.msgs, A.last_binary, A.closes, B.closes);
  check("data channels: the application line, SCTP over DTLS, the tone too",
        last_offer && strstr(last_offer, "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n") && strstr(last_offer, "a=sctp-port:5000")
        && fabs(hz - 440) < 5);
  check("... a DCEP channel (odd id: B answered active, A is DTLS's server) and a negotiated one open",
        A.opens == 2 && B.opens == 2 && B.channels == 1 && !strcmp(B.channel_label, "chat") && A.open_ids[1] == 7 && A.open_ids[0] % 2 == 1);
  check("... messages both ways, text and binary", B.msgs == 1 && !strcmp(B.last, "hello") && A.msgs == 1 && A.last_binary == 1);
  check("... the DCEP channel closed at both ends (streams reset)", A.closes == 1 && B.closes == 1);
  pc_free(A.pc); pc_free(B.pc);
  {
    unsigned plis, nacked;
    int key_after, gap = 0, j;
    video_call(&plis, &nacked, &key_after);
    for (j = 80; j < key_after && j < 400; j++) gap += vg.got[j];
    printf("  video: %d frames (%d key), %d bad, %d out of order; A asked %u key frames, %u packets again; frame %d %s; frames 80 to %d: %d; the key frame after %s\n",
           vg.frames, vg.keys, vg.bad, vg.order, plis, nacked, resent_frame, resent_frame > 0 && vg.got[resent_frame] ? "got" : "lost", key_after, gap,
           key_after > 0 && key_after < 400 && vg.got[key_after] ? "got" : "lost");
    check("video: VP8 frames rebuilt whole, in order (B reading from 1 s, from a key frame)", vg.frames > 100 && !vg.bad && !vg.order && !vg.got[0]);
    check("... the video line: RTX and feedback offered and answered",
          last_offer && strstr(last_offer, "a=rtpmap:97 rtx/90000") && strstr(last_offer, "a=rtcp-fb:96 nack pli")
          && last_answer && strstr(last_answer, "a=fmtp:97 apt=96") && strstr(last_answer, "a=rtcp-fb:96 ccm fir"));
    check("... a lost packet asked again (NACK), its RTX: the frame whole",
          nacked > 0 && resent_frame > 0 && vg.got[resent_frame - 1] && vg.got[resent_frame] && vg.got[resent_frame + 1]);
    check("... a packet lost for good: frames dropped until the key frame asked for (PLI)",
          plis >= 2 && key_after > 81 && !gap && vg.got[key_after] && vg.got[key_after + 1]);
    pc_free(A.pc); pc_free(B.pc);
  }
  {
    struct pc_vtstats st;
    char * answer2 = NULL;
    video_send_call(&st, &answer2);
    printf("  video sent: A %u frames (%u key), %u packets, %llu bytes, %u NACKs, %u resent, %u PLI, %u FIR; "
           "B %d frames (%d key), %d bad; %d RTX dropped\n", st.frames, st.keys, st.packets, st.bytes, st.nacks,
           st.retransmitted, st.plis, st.firs, vs.frames, vs.keys, vs.bad, rtx_dropped);
    check("video sent: VP8 encoded, its frames rebuilt at the other end (320x180)",
          st.frames > 100 && vs.frames > 90 && !vs.bad && st.ssrc != 0);
    check("... the offer's SSRCs (FID group), and an answer's that sends",
          last_offer && strstr(last_offer, "a=ssrc-group:FID ") && answer2 && strstr(answer2, "a=ssrc-group:FID "));
    check("... a lost packet asked again (NACK): A sent it again (RTX)", st.nacks > 0 && st.retransmitted > 0);
    check("... a packet lost for good: B asked for a key frame, A encoded one",
          st.plis + st.firs > 0 && st.keys >= 2 && vs.keys >= 2);
    free(answer2);
    pc_free(A.pc); pc_free(B.pc);
  }
  printf(fails ? "call: FAIL (%d)\n" : "call: all checks passed\n", fails);
  return fails != 0;
}
