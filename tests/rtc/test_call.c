/* test_call.c: a whole call on the host (services/rtc/pc.c): two peer
   connections in one process, their datagrams through a pretend network;
   the offer and answer exchanged, ICE, DTLS-SRTP, Opus both ways; a tone
   sent, heard at the other end; then the same with a packet in ten lost */
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <math.h>
#include <unistd.h>
#include "../../services/rtc/pc.h"

static int fails;
static void check(const char * what, int ok) { printf("%-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }

/* the network: each end's address, the datagrams in flight */
#define A_IP 0x0A000001u
#define B_IP 0x0A000002u
struct dgram { uint32_t from, to; int fport, tport, len; uint8_t d[1600]; };
static struct dgram net[512], copy[512];
static int innet, drop_every, sent_rtp;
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
        last_offer && strstr(last_offer, "a=group:BUNDLE v0 a1 a2\r\n") && strstr(last_offer, "m=video 9 UDP/TLS/RTP/SAVPF 96\r\n")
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
  printf(fails ? "call: FAIL (%d)\n" : "call: all checks passed\n", fails);
  return fails != 0;
}
