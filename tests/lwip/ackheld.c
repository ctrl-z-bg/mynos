/* A receiver with a small reply waiting acknowledges what it receives
   (mynos-19oz). lwIP's tcp_output, stopped by Nagle's algorithm (a small
   segment unsent while another is not acknowledged yet), went without the
   acknowledgement it was called for: one small packet of the receiver's
   lost, and the sender heard nothing until that packet's retransmission,
   most of a second later. SSH's copies to a Pi stood still so, 40 times
   in 8 MB.

   Both ends in one lwIP, a wire of 3 ms each way between them and a
   simulated clock: 1 MB sent, the receiver answering 60 bytes for each
   32 KB (SFTP's replies); one of its replies is lost. Prints the time it
   took with nothing lost and with the loss; fails if the loss costs more
   than 300 ms. (With nothing lost the acknowledgements were held back
   too, for a round trip: half the speed.) */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lwip/init.h"
#include "lwip/netif.h"
#include "lwip/tcp.h"
#include "lwip/timeouts.h"
#include "lwip/ip.h"
#include "lwip/prot/tcp.h"

#define TOTAL (1024 * 1024)
#define PORT 5000
static u32_t clock_ms = 1;
u32_t sys_now(void) { return clock_ms; }

/* the wire: packets and when they arrive */
static struct { struct pbuf * p; u32_t at; } wire[4096];
static int head, tail, replies, lose;

static err_t wire_out(struct netif * n, struct pbuf * p, const ip4_addr_t * to)
{
  struct pbuf * q = pbuf_clone(PBUF_RAW, PBUF_RAM, p);
  struct tcp_hdr h;
  (void)n; (void)to;
  if (!q) return ERR_MEM;
  pbuf_copy_partial(q, &h, sizeof h, IP_HLEN);
  if (lwip_ntohs(h.src) == PORT && q->tot_len > IP_HLEN + TCPH_HDRLEN_BYTES(&h) &&
      ++replies == lose) { pbuf_free(q); return ERR_OK; }
  wire[tail].p = q; wire[tail].at = clock_ms + 3;
  tail = (tail + 1) % 4096;
  return ERR_OK;
}
static err_t wire_init(struct netif * n)
{
  n->name[0] = 'w'; n->name[1] = 'r'; n->mtu = 1500; n->output = wire_out;
  n->flags = NETIF_FLAG_LINK_UP;
  return ERR_OK;
}

static int got, answered, sent;
static struct tcp_pcb * receiver;
static char block[TCP_MSS];
static err_t receive(void * arg, struct tcp_pcb * t, struct pbuf * p, err_t e)
{
  static const char reply[60] = "ok";
  (void)arg; (void)e;
  if (!p) return ERR_OK;
  got += p->tot_len;
  tcp_recved(t, p->tot_len);
  pbuf_free(p);
  for (; answered < got / 32768; answered++) tcp_write(t, reply, sizeof reply, TCP_WRITE_FLAG_COPY);
  tcp_output(t);
  return ERR_OK;
}
static err_t accepted(void * arg, struct tcp_pcb * t, err_t e)
{ (void)arg; (void)e; tcp_recv(t, receive); receiver = t; return ERR_OK; }

static void more(struct tcp_pcb * t)
{
  while (sent < TOTAL) {
    int n = TOTAL - sent < (int)sizeof block ? TOTAL - sent : (int)sizeof block;
    if (tcp_sndbuf(t) < n || tcp_write(t, block, n, TCP_WRITE_FLAG_COPY) != ERR_OK) break;
    sent += n;
  }
  tcp_output(t);
}
static err_t acked(void * arg, struct tcp_pcb * t, u16_t n) { (void)arg; (void)n; more(t); return ERR_OK; }
static err_t answers(void * arg, struct tcp_pcb * t, struct pbuf * p, err_t e)
{ (void)arg; (void)e; if (p) { tcp_recved(t, p->tot_len); pbuf_free(p); } return ERR_OK; }
static err_t connected(void * arg, struct tcp_pcb * t, err_t e) { (void)arg; (void)e; more(t); return ERR_OK; }

/* one copy, its reply number [which] lost (0: none): its milliseconds */
static int copy(struct netif * n, int which)
{
  struct tcp_pcb * c = tcp_new();
  u32_t start = clock_ms;
  got = answered = sent = replies = 0;
  lose = which;
  tcp_recv(c, answers);
  tcp_sent(c, acked);
  tcp_nagle_disable(c);                 /* (the sender's last piece, not held back) */
  tcp_connect(c, &n->ip_addr, PORT, connected);
  while (got < TOTAL && clock_ms - start < 60000) {
    while (head != tail && wire[head].at <= clock_ms) {
      struct pbuf * p = wire[head].p;
      head = (head + 1) % 4096;
      if (n->input(p, n) != ERR_OK) pbuf_free(p);
    }
    sys_check_timeouts();
    clock_ms++;
  }
  if (got != TOTAL) { printf("ackheld: FAIL %d bytes of %d came\n", got, TOTAL); exit(1); }
  start = clock_ms - start;
  tcp_abort(c);                         /* both ends gone, the wire empty */
  tcp_abort(receiver);
  for (; head != tail; head = (head + 1) % 4096) pbuf_free(wire[head].p);
  return (int)start;
}

int main(void)
{
  struct netif n;
  ip4_addr_t ip, mask, gw;
  struct tcp_pcb * l;
  int whole, i, t, worst = 0;
  lwip_init();
  IP4_ADDR(&ip, 10, 0, 0, 1); IP4_ADDR(&mask, 255, 255, 255, 0); IP4_ADDR(&gw, 10, 0, 0, 2);
  netif_add(&n, &ip, &mask, &gw, NULL, wire_init, ip_input);
  netif_set_default(&n);
  netif_set_up(&n);
  l = tcp_new();
  tcp_bind(l, IP_ANY_TYPE, PORT);
  l = tcp_listen(l);
  tcp_accept(l, accepted);
  whole = copy(&n, 0);
  for (i = 2; i <= 20; i += 6) {
    t = copy(&n, i);
    printf("ackheld: reply %d lost: %d ms (none lost: %d ms)\n", i, t, whole);
    if (t - whole > worst) worst = t - whole;
  }
  if (worst > 300) {
    printf("ackheld: FAIL a lost reply stops the sender for %d ms\n", worst);
    return 1;
  }
  printf("ackheld: ok, a lost reply costs the sender %d ms at most\n", worst);
  return 0;
}
