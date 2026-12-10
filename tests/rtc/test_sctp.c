/* test_sctp: rtcd's SCTP (services/rtc/sctp.c), two associations in one
   process: both ends starting it, messages ordered and unordered, a big
   one in fragments, losses retransmitted, partial reliability (FORWARD
   TSN), streams reset */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "../../services/rtc/sctp.h"

static int fails;
static void check(const char * what, int ok) { printf("%-60s %s\n", what, ok ? "ok" : "FAIL"); if (!ok) fails++; }

/* the wire: packets queued from one end to the other, one in [drop] lost */
struct end { struct sctp * s; int up, down, resets[16], nresets; int got, got_bytes, order_ok, last_seq[4]; long big; int unordered_got; };
static struct end A, B;
struct packet { struct end * to; int len; uint8_t d[4096]; };
static struct packet wire[4096];
static int nwire, drop, counted;

static void out_cb(void * arg, const uint8_t * p, int len)
{
  struct end * from = arg;
  if (drop && ++counted % drop == 0) return;
  if (nwire == 4096 || len > 4096) return;
  wire[nwire].to = from == &A ? &B : &A;
  wire[nwire].len = len;
  memcpy(wire[nwire].d, p, (size_t)len);
  nwire++;
}

static void message_cb(void * arg, int stream, uint32_t ppid, const uint8_t * d, int len)
{
  struct end * e = arg;
  e->got++;
  e->got_bytes += len;
  if (ppid == 53 && len > 100000) {
    int i, ok = 1;
    for (i = 0; i < len; i++) if (d[i] != (uint8_t)(i * 7)) ok = 0;
    if (ok) e->big = len;
  } else if (ppid == 51 && stream < 4) {
    int seq = atoi((const char *)d + 1);
    if (d[0] == 'o') { if (seq != e->last_seq[stream] + 1) e->order_ok = 0; e->last_seq[stream] = seq; }
    else e->unordered_got++;
  }
}

static void event_cb(void * arg, int kind, int stream)
{
  struct end * e = arg;
  if (kind == SCTP_UP) e->up = 1;
  if (kind == SCTP_DOWN) e->down = 1;
  if (kind == SCTP_RESET && e->nresets < 16) e->resets[e->nresets++] = stream;
}

/* ms of the wire and the timers */
static void run(int ms)
{
  int t;
  for (t = 0; t < ms; t += 5) {
    int i, n = nwire;
    static struct packet now[4096];
    memcpy(now, wire, sizeof wire[0] * (size_t)n);
    nwire = 0;
    for (i = 0; i < n; i++) sctp_input(now[i].to->s, now[i].d, now[i].len);
    sctp_tick(A.s); sctp_tick(B.s);
    usleep(5000);
  }
}

static void send_text(struct sctp * s, int stream, const char * kind, int seq, int unordered, int max_rtx)
{
  char m[32];
  int n = snprintf(m, sizeof m, "%s%d", kind, seq);
  sctp_send(s, stream, 51, (const uint8_t *)m, n + 1, unordered, max_rtx, -1);
}

int main(void)
{
  const struct sctp_callbacks cb = { out_cb, message_cb, event_cb };
  static uint8_t big[200000];
  int i;
  A.s = sctp_new(&cb, &A); B.s = sctp_new(&cb, &B);
  A.order_ok = B.order_ok = 1;
  /* (both ends start it, as in WebRTC) */
  sctp_connect(A.s); sctp_connect(B.s);
  run(100);
  check("the association up, both ends starting it", A.up && B.up && sctp_up(A.s) && sctp_up(B.s));
  for (i = 1; i <= 50; i++) send_text(A.s, 1, "o", i, 0, -1);
  for (i = 1; i <= 20; i++) send_text(A.s, 2, "u", i, 1, -1);
  run(200);
  check("50 ordered and 20 unordered messages, in their order", B.got == 70 && B.order_ok && B.last_seq[1] == 50 && B.unordered_got == 20);
  for (i = 0; i < (int)sizeof big; i++) big[i] = (uint8_t)(i * 7);
  sctp_send(B.s, 3, 53, big, sizeof big, 0, -1, -1);
  run(500);
  check("a 200,000-byte message, in fragments, whole", A.big == (long)sizeof big && sctp_buffered(B.s, 3) == 0);
  /* (a packet in five lost: retransmitted, all of them there, in order) */
  drop = 5; counted = 0; B.got = 0;
  for (i = 51; i <= 150; i++) send_text(A.s, 1, "o", i, 0, -1);
  run(6000);
  check("a packet in five lost: 100 ordered messages all there, in order", B.got == 100 && B.order_ok && B.last_seq[1] == 150);
  /* (partial reliability: never retransmitted; lost ones abandoned, the
     ordered stream not stuck) */
  B.got = 0;
  for (i = 151; i <= 250; i++) send_text(A.s, 0, "o", i, 0, 0);
  run(3000);
  drop = 0;
  for (i = 251; i <= 260; i++) send_text(A.s, 0, "o", i, 0, 0);
  run(1000);
  printf("  maxRetransmits 0, a packet in five lost: %d of 110 got, the last %d\n", B.got, B.last_seq[0]);
  check("... the lost ones abandoned (FORWARD TSN), the stream goes on", B.got >= 80 && B.got < 110 && B.last_seq[0] == 260 && sctp_buffered(A.s, 0) == 0);
  /* (a stream reset: the peer told; the sequence numbers start again) */
  sctp_reset(A.s, 1);
  run(300);
  check("a stream reset: the peer told which", B.nresets == 1 && B.resets[0] == 1);
  B.last_seq[1] = 0;
  send_text(A.s, 1, "o", 1, 0, -1);
  run(100);
  check("... its next message taken (sequence numbers from 0 again)", B.last_seq[1] == 1);
  sctp_free(A.s); sctp_free(B.s);
  printf(fails ? "sctp: FAIL (%d)\n" : "sctp: all checks passed\n", fails);
  return fails != 0;
}
