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
 * netd: the network service. The TCP/IP stack is lwIP (third_party/lwip),
 * the card a virtio one (vnet.c), a Raspberry Pi 4's GENET (genet.c; a Pi
 * 5's GEM, gem.c, through the same calls), a PC's Realtek RTL8111/8168
 * (rtl8168.c, polled), its Wi-Fi when no cable has a link at the start (wifinet.c: wifid's frames
 * over IPC; a cable plugged in later is taken while the Wi-Fi is not
 * connected) or an NE2000 (ne2k.c), all in this process: a frame is a function
 * call, not an IPC exchange. Programs talk to it over typed IPC, protocol
 * "net/1" (mynos-lib/ocaml/net.mli, which is its definition: the case
 * numbers below follow it).
 *
 * One thread calls lwIP (its raw API, NO_SYS): the main loop. Another
 * thread waits for connections on the service's port, receives each
 * request and queues it with its channel; a third waits for the card's
 * interrupt. The main loop wakes on a request, an interrupt, or every
 * 100 ms, reads the frames the card received, runs lwIP's timers, and
 * handles the requests. A request that has to wait (Recv, Accept,
 * Connect, Ping, Resolve) keeps its channel open, and gets its reply from
 * the lwIP callback that ends the wait.
 *
 * WireGuard (wg.c) is a second lwIP interface, wg0, set up by requests
 * 17 to 19 (the command wg, in nettools).
 *
 * Sockets (TCP, TLS, UDP) belong to the process that made them, known
 * from the request's channel (mynos_channelPeer); once a second, the
 * sockets of processes that ended are closed
 * (doc/decisions/identity-and-permissions.md).
 */

#include <stdio.h>
#include <dirent.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <pthread.h>
#include <fcntl.h>
#include <unistd.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_virtio.h>

#include "lwip/init.h"
#include "lwip/netif.h"
#include "lwip/timeouts.h"
#include "lwip/tcp.h"
#include "lwip/altcp.h"
#include "lwip/altcp_tcp.h"
#include "lwip/altcp_tls.h"
#include "lwip/raw.h"
#include "lwip/udp.h"
#include "lwip/dns.h"
#include "lwip/dhcp.h"
#include "lwip/etharp.h"
#include "lwip/inet_chksum.h"
#include "lwip/prot/icmp.h"
#include "lwip/prot/ip4.h"
#include "netif/ethernet.h"
#include "ne2k.h"
#include "vnet.h"
#include "genet.h"
#include "rtl8168.h"
#include "e1000e.h"
#include "pccard.h"
#include "wifinet.h"
#include "wg.h"

#include "mbedtls/ssl.h"
#include "mbedtls/x509_crt.h"
#include "mbedtls/error.h"
#include "psa/crypto.h"

#define SERVICE     "net"
#define PROTOCOL    "net/1"
#define NE2K_IOBASE 0x300
#define NE2K_IRQ    9         /* QEMU's ne2k_isa: tools/run-qemu.sh */
#define WAKE_MS     100       /* the loop runs at least this often */
#define MAXSOCK     256
#define MAXBACKLOG  8
#define MAXRECV     16384
/* a Connect or Connect_tls (the handshake included) that waits longer
   fails with "timeout": lwIP gives up on a SYN by itself only after
   some 27 s, with "connection aborted" (mynos-8t3) */
#define CONNECT_TIMEOUT 20000
#define MAXPING     8
#define MAXDGRAMS   32        /* datagrams kept per UDP socket */
#define MAXDGRAM    8192      /* bytes in a datagram sent */
#define OWNER_CHECK 1000      /* ms between checks of the owners */
#define DHCP_WAIT   5000      /* ms, then a static address (QEMU's) */
#define MAXPOLLERS  32        /* Poll requests waiting at once */
#define MAXPOLLSOCK 64        /* sockets in one Poll */

/* Poll's flags for each socket (the same in libmynos's socket.c) */
#define P_IN   1              /* data, the end, an error, a connection */
#define P_OUT  2              /* a Send would not wait */
#define P_HUP  4              /* the peer closed */
#define P_ERR  8              /* the connection failed */
#define P_NVAL 16             /* not a socket of the caller's */

/* lwIP's clock (NO_SYS) */
u32_t sys_now(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (u32_t)(t.tv_sec * 1000 + t.tv_nsec / 1000000);
}

/* ---------------------------------------------------------------- replies */

static void send_reply(int ch, wire_writer * w) {
  if (w->error) {
    wire_writer_free(w);
    wire_writer_init(w);
    wire_reply_error(w, "netd: out of memory");
  }
  mynos_send(ch, w->buf, w->len, 0);
  mynos_freeChannel(ch);
  wire_writer_free(w);
}

static void reply_error(int ch, const char * message) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_error(&w, message);
  send_reply(ch, &w);
}

static void reply_int(int ch, long long v) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, v);
  send_reply(ch, &w);
}

static void reply_string(int ch, const void * s, unsigned int n) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_string(&w, s, n);
  send_reply(ch, &w);
}

static void reply_unit(int ch) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  send_reply(ch, &w);
}

static const char * err_text(err_t e) {
  switch (e) {
  case ERR_RST: return "connection reset";
  case ERR_ABRT: return "connection aborted";
  case ERR_CLSD: return "connection closed";
  case ERR_CONN: return "not connected";
  case ERR_TIMEOUT: return "timeout";
  case ERR_RTE: return "no route to host";
  case ERR_USE: return "address in use";
  case ERR_MEM: return "out of memory";
  default: {
    static char text[24];
    sprintf(text, "lwIP error %d", (int)e);
    return text;
  }
  }
}

/* ---------------------------------------------------------------- the card */

static struct netif netif;
static unsigned char mac[6];

/* the card: a virtio one if there is one, else a Pi 4's GENET, else a
   PC's own (pc: a Realtek RTL8168, an Intel I219), else the NE2000 */
enum { NE2K, VIRTIO, GENET, WIFI, PC };
static const struct pc_card pc_cards[] = {
  { "rtl8168", "Realtek RTL8168", rtl_init, rtl_wait_link, rtl_check, rtl_send, rtl_recv, rtl_pending },
  { "e1000e", "Intel", e1k_init, e1k_wait_link, e1k_check, e1k_send, e1k_recv, e1k_pending },
};
static const struct pc_card * pc;   /* the one found, NULL: none */
static int usbnet;                /* WIFI's link is a USB adapter's (ucdcd) */
static int card = NE2K;
static int card_send(const void * frame, unsigned int len) {
  return card == VIRTIO ? vnet_send(frame, len) :
         card == GENET ? genet_send(frame, len) :
         card == PC ? pc->send(frame, len) :
         card == WIFI ? wifi_send(frame, len) : ne2k_send(frame, len);
}
static int card_recv(void * buf) {
  return card == VIRTIO ? vnet_recv(buf) :
         card == GENET ? genet_recv(buf) :
         card == PC ? pc->recv(buf) :
         card == WIFI ? wifi_recv(buf) : ne2k_recv(buf);
}

/* the card's traffic (net/1's interfaces), counted by netd's one lwIP
   thread (frames out here, in at poll_card) */
static struct if_counts eth_counts;

static err_t linkoutput(struct netif * n, struct pbuf * p) {
  static unsigned char frame[NE2K_BUFSIZE];
  (void)n;
  if (p->tot_len > NE2K_MAXFRAME) return ERR_IF;
  eth_counts.tx_bytes += p->tot_len;
  eth_counts.tx_packets++;
  pbuf_copy_partial(p, frame, p->tot_len, 0);
  return card_send(frame, p->tot_len) ? ERR_IF : ERR_OK;
}

static err_t netif_setup(struct netif * n) {
  n->name[0] = 'e';
  n->name[1] = '0';
  n->output = etharp_output;
  n->linkoutput = linkoutput;
  n->mtu = 1500;
  n->hwaddr_len = 6;
  memcpy(n->hwaddr, mac, 6);
  n->flags = NETIF_FLAG_BROADCAST | NETIF_FLAG_ETHARP | NETIF_FLAG_ETHERNET;
  return ERR_OK;
}

/* the frames the card received, to lwIP */
static void poll_card(void) {
  static unsigned char frame[NE2K_BUFSIZE];
  int len;
  while ((len = card_recv(frame)) != 0) {
    struct pbuf * p;
    if (len < 0) continue;
    p = pbuf_alloc(PBUF_RAW, (u16_t)len, PBUF_POOL);
    if (p == NULL) continue;
    pbuf_take(p, frame, (u16_t)len);
    eth_counts.rx_bytes += len;
    eth_counts.rx_packets++;
    if (netif.input(p, &netif) != ERR_OK) pbuf_free(p);
  }
}

/* the address: by DHCP, else QEMU's user network's after DHCP_WAIT */
static int ready = 0;
static u32_t started;
static int new_network = 0;   /* the Wi-Fi joined another: its address logged */

static void status_changed(struct netif * n) {
  if (!ip4_addr_isany_val(*netif_ip4_addr(n)) && (!ready || new_network)) {
    ready = 1;
    new_network = 0;
    mynos_log("netd: address %s\n", ip4addr_ntoa(netif_ip4_addr(n)));
  }
}

static void check_address(void) {
  ip4_addr_t a, m, g, d;
  if (ready || sys_now() - started < DHCP_WAIT) return;
  if (card == GENET || card == WIFI || card == PC) return;   /* a real network: DHCP goes on trying */
  mynos_log("netd: no DHCP answer, using 10.0.2.15\n");
  dhcp_release_and_stop(&netif);
  IP4_ADDR(&a, 10, 0, 2, 15);
  IP4_ADDR(&m, 255, 255, 255, 0);
  IP4_ADDR(&g, 10, 0, 2, 2);
  IP4_ADDR(&d, 10, 0, 2, 3);
  netif_set_addr(&netif, &a, &m, &g);
  dns_setserver(0, &d);
  ready = 1;
}

/* a fixed address, /etc/address: one line "ADDRESS/BITS [GATEWAY [DNS]]"
   ("10.0.9.1/24"; # a comment), in place of DHCP (a network without a
   DHCP server: two MyNOS on one QEMU segment, a cable between two
   machines). Read by a thread of its own every 2 s (the file system may
   come after netd), applied by lwIP's thread when it changes; the file
   gone, or without an address: DHCP again */
#define ADDRESS_FILE "/etc/address"
static pthread_mutex_t fixed_lock = PTHREAD_MUTEX_INITIALIZER;
static int fixed_version, fixed_applied, fixed_valid, fixed_on;
static ip4_addr_t fixed_a, fixed_m, fixed_g, fixed_d;
static int fixed_bits, fixed_dns;

static void * address_reader(void * arg) {
  static char text[512], last[512] = "-";
  (void)arg;
  for (;;) {
    FILE * f = fopen(ADDRESS_FILE, "r");
    size_t n = 0;
    if (f) { n = fread(text, 1, sizeof text - 1, f); fclose(f); }
    text[n] = 0;
    if (strcmp(text, last)) {
      char copy[512], * line, * save, * w, * save2, * slash;
      ip4_addr_t a, m, g, d;
      int valid = 0, bits = 0, dns = 0;
      strcpy(last, text);
      strcpy(copy, text);
      ip4_addr_set_zero(&g);
      for (line = strtok_r(copy, "\n", &save); line; line = strtok_r(NULL, "\n", &save)) {
        char * hash = strchr(line, '#');
        if (hash) *hash = 0;
        if ((w = strtok_r(line, " \t\r", &save2)) == NULL) continue;
        slash = strchr(w, '/');
        bits = slash ? atoi(slash + 1) : 24;
        if (slash) *slash = 0;
        if (!ip4addr_aton(w, &a) || bits < 1 || bits > 30) break;
        ip4_addr_set_u32(&m, lwip_htonl(0xFFFFFFFFu << (32 - bits)));
        if ((w = strtok_r(NULL, " \t\r", &save2)) != NULL && !ip4addr_aton(w, &g)) break;
        if (w && (w = strtok_r(NULL, " \t\r", &save2)) != NULL) {
          if (!ip4addr_aton(w, &d)) break;
          dns = 1;
        }
        valid = 1;
        break;
      }
      if (f && !valid && text[0])
        mynos_log("netd: %s: not ADDRESS/BITS [GATEWAY [DNS]]\n", ADDRESS_FILE);
      pthread_mutex_lock(&fixed_lock);
      fixed_valid = valid;
      if (valid) {
        fixed_a = a; fixed_m = m; fixed_g = g; fixed_bits = bits;
        fixed_dns = dns;
        if (dns) fixed_d = d;
      }
      fixed_version++;
      pthread_mutex_unlock(&fixed_lock);
    }
    mynos_sleep(2000000);
  }
  return NULL;
}

/* lwIP's thread: the Wi-Fi's link as wifid says it (wifinet.c), followed;
   connected again, or to another network (the wifi command, mynos-xfq8):
   DHCP asked again, the old address dropped. Not at its first word: the
   DHCP that netd's start began goes on */
static void check_wifi(void) {
  static int seen = -1, network;
  int n, up;
  if (card != WIFI || (up = wifi_link(&n)) < 0) return;
  if (seen < 0) {
    seen = up;
    network = n;
    if (!up) netif_set_link_down(&netif);
    return;
  }
  if (up && n != network) {
    network = n;
    netif_set_link_up(&netif);
    if (!fixed_on) {
      new_network = 1;
      netif_set_addr(&netif, IP4_ADDR_ANY4, IP4_ADDR_ANY4, IP4_ADDR_ANY4);
      dhcp_start(&netif);
      mynos_log("netd: the Wi-Fi connected: DHCP\n");
    }
  } else if (!up && seen)
    netif_set_link_down(&netif);
  seen = up;
}

/* the GENET (or a PC's card) found at the start without a cable's
   link, the Wi-Fi taken instead: its MAC address and interrupt line, for
   later */
static int genet_ok, genet_irq;
static unsigned char genet_mac[6], pc_mac[6];
static void * irq_thread(void * arg);
static void * poll_thread(void * arg);

/* lwIP's thread: on the Wi-Fi, while it is not connected (turned off,
   left, out of range: mynos-xfq8), the cable's link asked every second;
   a link: the GENET from now on (its MAC address, its interrupt), DHCP
   asked again. (Back to the Wi-Fi: at the next start.) */
static void check_cable(void) {
  static u32_t last;
  pthread_t t;
  int n, sem;
  if (card != WIFI || !(genet_ok || pc) || wifi_link(&n) == 1 || sys_now() - last < 1000) return;
  last = sys_now();
  if (pc) {                                 /* (polled) */
    if (!pc->check()) return;
    card = PC;
    memcpy(mac, pc_mac, 6);
    memcpy(netif.hwaddr, pc_mac, 6);
    etharp_cleanup_netif(&netif);
    netif_set_link_up(&netif);
    mynos_log("netd: a cable's link: the Ethernet (%s) from now on, %02x:%02x:%02x:xx:xx:xx\n",
              pc->what, mac[0], mac[1], mac[2]);
    pthread_create(&t, NULL, poll_thread, NULL);
    if (!fixed_on) {
      new_network = 1;
      netif_set_addr(&netif, IP4_ADDR_ANY4, IP4_ADDR_ANY4, IP4_ADDR_ANY4);
      dhcp_start(&netif);
    }
    return;
  }
  if (!genet_check_link()) return;
  card = GENET;
  memcpy(mac, genet_mac, 6);
  memcpy(netif.hwaddr, genet_mac, 6);
  etharp_cleanup_netif(&netif);
  netif_set_link_up(&netif);
  mynos_log("netd: a cable's link: the Ethernet (GENET) from now on, %02x:%02x:%02x:%02x:%02x:%02x\n",
            mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  if (genet_irq < 0)                        /* (a Pi 5's GEM: polled) */
    pthread_create(&t, NULL, poll_thread, NULL);
  else if ((sem = mynos_driverRegister("genet", genet_irq | MYNOS_IRQ_PCI, NULL, NULL)) < 0)
    mynos_log("netd: no IRQ %d (%d): polling every %d ms\n", genet_irq, sem, WAKE_MS);
  else {
    mynos_enableIrq(genet_irq);
    pthread_create(&t, NULL, irq_thread, (void *)(intptr_t)sem);
  }
  if (!fixed_on) {
    new_network = 1;
    netif_set_addr(&netif, IP4_ADDR_ANY4, IP4_ADDR_ANY4, IP4_ADDR_ANY4);
    dhcp_start(&netif);
  }
}

/* lwIP's thread: a PC's card's link and state, every half second
   (rtl8168.c's rtl_check, e1000e.c's e1k_check); the link to lwIP: up, DHCP asked again (its
   own doing: dhcp_network_changed) */
static void check_pc(void) {
  static u32_t last;
  int up;
  if (card != PC || sys_now() - last < 500) return;
  last = sys_now();
  up = pc->check();
  if (up && !netif_is_link_up(&netif)) netif_set_link_up(&netif);
  else if (!up && netif_is_link_up(&netif)) netif_set_link_down(&netif);
}

/* lwIP's thread: the fixed address, if it changed */
static void apply_fixed(void) {
  pthread_mutex_lock(&fixed_lock);
  if (fixed_version != fixed_applied) {
    fixed_applied = fixed_version;
    if (fixed_valid) {
      if (!fixed_on) dhcp_release_and_stop(&netif);
      fixed_on = 1;
      ready = 1;                          /* (status_changed: no second line) */
      netif_set_addr(&netif, &fixed_a, &fixed_m, &fixed_g);
      if (fixed_dns) dns_setserver(0, &fixed_d);
      mynos_log("netd: address %s/%d (fixed, %s)\n", ip4addr_ntoa(&fixed_a),
                fixed_bits, ADDRESS_FILE);
    } else if (fixed_on) {
      fixed_on = 0;
      ready = 0;
      netif_set_addr(&netif, IP4_ADDR_ANY4, IP4_ADDR_ANY4, IP4_ADDR_ANY4);
      started = sys_now();
      dhcp_start(&netif);
      mynos_log("netd: no fixed address (%s): DHCP\n", ADDRESS_FILE);
    }
  }
  pthread_mutex_unlock(&fixed_lock);
}

/* ---------------------------------------------------------------- sockets */

enum { S_FREE, S_CONNECTING, S_OPEN, S_LISTEN, S_UDP };
enum { W_NONE, W_CONNECT, W_RECV, W_ACCEPT, W_RECVFROM };

/* a datagram received, not read yet */
struct dgram {
  struct pbuf * p;
  ip_addr_t addr;
  u16_t port;
  struct dgram * next;
};

struct sock {
  int state;
  int owner;                    /* the pid of the process that made it */
  int * also;                   /* and those that took it, forked (Take) */
  int nalso;
  int rx_caller;                /* who waits in Accept: the new socket's owner */
  struct altcp_pcb * pcb;       /* NULL once lwIP freed it (an error) */
  int tls;                      /* TLS over TCP (Connect_tls) */
  char host[256];               /* Connect_tls: the server's name */
  struct pbuf * rx;             /* received, not read yet */
  /* (more of it, chains in order after rx: a chain's length is 16 bits,
     a window up to 256 KB: lwipopts.h) */
#define RX_MORE 8
  struct pbuf * rx_more[RX_MORE];
  int rx_nmore;
  int eof;
  int tx_shut;                  /* Shutdown: no more Sends; the end after the data */
  err_t err;
  /* a request waiting for something to come: Connect, Recv, Accept */
  int rx_ch, rx_kind, rx_max;
  u32_t timeout, rx_deadline;   /* Set_timeout (ms, 0: none) for Recv, Accept */
  /* a Send waiting for room in the send buffer */
  int tx_ch;
  char * tx;
  unsigned int tx_len, tx_off;
  /* a listener: connections not accepted yet */
  int backlog[MAXBACKLOG], nbacklog;
  ip_addr_t at;                 /* and where it listens */
  u16_t at_port;
  ip_addr_t peer;
  u16_t peer_port;
  /* UDP */
  struct udp_pcb * udp;
  struct dgram * dgrams;
  int ndgrams;
};

static struct sock socks[MAXSOCK];

static void start_wait(struct sock * s);
static void release_pcb(struct sock * s);

/* the pid of the process whose request is being handled (channelPeer of
   its channel, taken by the listener thread) */
static int current_caller = -1;

/* a free socket, the current caller's */
static int alloc_sock(void) {
  int i;
  for (i = 0; i < MAXSOCK; i++)
    if (socks[i].state == S_FREE) {
      free(socks[i].also);
      memset(&socks[i], 0, sizeof socks[i]);
      socks[i].rx_ch = socks[i].tx_ch = -1;
      socks[i].owner = current_caller;
      return i;
    }
  return -1;
}

/* a socket of the caller's (doc/decisions/identity-and-permissions.md): NULL
   and an error message if there is none of that number, or it is another
   process's */
static const char * sock_error;

static int owns(const struct sock * s, int pid) {
  int i;
  if (s->owner == pid) return 1;
  for (i = 0; i < s->nalso; i++) if (s->also[i] == pid) return 1;
  return 0;
}

/* pid has it no more: 1 if another process still has (the connections not
   accepted yet are the listener's) */
static int disown(struct sock * s, int pid) {
  int i;
  for (i = 0; i < s->nalso; i++)
    if (s->also[i] == pid) { s->also[i] = s->also[--s->nalso]; return 1; }
  if (s->owner != pid) return 1;
  if (s->nalso == 0) return 0;
  s->owner = s->also[--s->nalso];
  for (i = 0; i < s->nbacklog; i++) socks[s->backlog[i]].owner = s->owner;
  return 1;
}

static struct sock * get_sock(long long id, int caller) {
  if (id < 0 || id >= MAXSOCK || socks[id].state == S_FREE) {
    sock_error = "not a socket";
    return NULL;
  }
  if (!owns(&socks[id], caller)) {
    sock_error = "not your socket";
    return NULL;
  }
  return &socks[id];
}

#define ID(s) ((int)((s) - socks))
#define ARG(i) ((void *)(intptr_t)(i))
#define IDX(arg) ((int)(intptr_t)(arg))

static void reply_accept(int ch, struct sock * c) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, ID(c));
  wire_put_cstring(&w, ipaddr_ntoa(&c->peer));
  wire_put_int(&w, c->peer_port);
  send_reply(ch, &w);
}

/* a waiting Recv: data, the end, or the error */
static void serve_recv(struct sock * s) {
  if (s->rx_kind != W_RECV) return;
  if (s->rx) {
    unsigned int n = s->rx->tot_len;
    char * buf;
    if (n > (unsigned int)s->rx_max) n = s->rx_max;
    buf = malloc(n);
    if (buf == NULL) return;              /* try again later */
    pbuf_copy_partial(s->rx, buf, (u16_t)n, 0);
    s->rx = pbuf_free_header(s->rx, (u16_t)n);
    if (!s->rx && s->rx_nmore > 0) {     /* (the next chain) */
      s->rx = s->rx_more[0];
      memmove(s->rx_more, s->rx_more + 1, (size_t)(s->rx_nmore - 1) * sizeof s->rx_more[0]);
      s->rx_nmore--;
    }
    if (s->pcb) altcp_recved(s->pcb, (u16_t)n);
    reply_string(s->rx_ch, buf, n);
    free(buf);
  } else if (s->eof) {
    reply_string(s->rx_ch, "", 0);
  } else if (s->err != ERR_OK) {
    reply_error(s->rx_ch, err_text(s->err));
  } else
    return;                               /* nothing yet: keep waiting */
  s->rx_kind = W_NONE;
  s->rx_ch = -1;
}

/* a waiting Send: as much as fits in the send buffer */
static void serve_send(struct sock * s) {
  if (s->tx_ch < 0) return;
  if (s->pcb == NULL || s->err != ERR_OK) {
    reply_error(s->tx_ch, err_text(s->err != ERR_OK ? s->err : ERR_CLSD));
  } else {
    while (s->tx_off < s->tx_len) {
      unsigned int n = s->tx_len - s->tx_off, room = altcp_sndbuf(s->pcb);
      err_t e;
      if (n > room) n = room;
      if (n > 0xFFFF) n = 0xFFFF;
      if (n == 0) break;
      e = altcp_write(s->pcb, s->tx + s->tx_off, (u16_t)n, TCP_WRITE_FLAG_COPY);
      if (e == ERR_MEM) break;
      if (e != ERR_OK) { reply_error(s->tx_ch, err_text(e)); goto done; }
      s->tx_off += n;
    }
    altcp_output(s->pcb);
    if (s->tx_off < s->tx_len) return;    /* the rest when acknowledged */
    reply_int(s->tx_ch, s->tx_len);
  }
done:
  free(s->tx);
  s->tx = NULL;
  s->tx_ch = -1;
}

static err_t on_recv(void * arg, struct altcp_pcb * pcb, struct pbuf * p, err_t err) {
  struct sock * s = &socks[IDX(arg)];
  (void)pcb;
  if (p == NULL) s->eof = 1;
  else if (err != ERR_OK) { pbuf_free(p); return err; }
  else if (s->rx) {
    /* (onto the last chain while its 16-bit length holds it, else a chain
       of its own; all taken (more than the window): lwIP keeps it and
       gives it again) */
    struct pbuf * last = s->rx_nmore > 0 ? s->rx_more[s->rx_nmore - 1] : s->rx;
    if ((u32_t)last->tot_len + p->tot_len <= 0xFFFFu) pbuf_cat(last, p);
    else if (s->rx_nmore < RX_MORE) s->rx_more[s->rx_nmore++] = p;
    else return ERR_MEM;
  } else s->rx = p;
  serve_recv(s);
  return ERR_OK;
}

static err_t on_sent(void * arg, struct altcp_pcb * pcb, u16_t len) {
  (void)pcb; (void)len;
  serve_send(&socks[IDX(arg)]);
  return ERR_OK;
}

/* ---------------------------------------------------------------- TLS */

/* altcp_tls_mbedtls.c (MyNOS's change): why the last handshake failed */
extern int altcp_mbedtls_handshake_error;
extern uint32_t altcp_mbedtls_verify_result;

static const char * tls_error(err_t err) {
  static char text[400];
  char info[300], * p;
  int e = altcp_mbedtls_handshake_error;
  uint32_t v = altcp_mbedtls_verify_result;
  altcp_mbedtls_handshake_error = 0;
  altcp_mbedtls_verify_result = 0;
  if (e == 0) return err_text(err);       /* TCP's, not TLS's */
  if (e == MBEDTLS_ERR_X509_CERT_VERIFY_FAILED && v != 0 && v != (uint32_t)-1) {
    /* one line per reason: joined */
    mbedtls_x509_crt_verify_info(info, sizeof info, "", v);
    for (p = info; *p; p++) if (*p == '\n') *p = p[1] ? ';' : 0;
    snprintf(text, sizeof text, "TLS: bad certificate: %s", info);
  } else {
    mbedtls_strerror(e, info, sizeof info);
    snprintf(text, sizeof text, "TLS: %s", info);
  }
  return text;
}

/* lwIP freed the pcb */
static void on_err(void * arg, err_t err) {
  struct sock * s = &socks[IDX(arg)];
  s->pcb = NULL;
  /* both sides ended, the last ACK came (LAST_ACK): not a failure */
  if (!(err == ERR_CLSD && s->tx_shut && s->eof)) s->err = err;
  if (s->rx_kind == W_CONNECT) {
    /* a reset while connecting: nobody listens on that port */
    reply_error(s->rx_ch, err == ERR_RST ? "connection refused"
                          : s->tls ? tls_error(err) : err_text(err));
    s->state = S_FREE;                    /* the client never had it */
    return;
  }
  serve_recv(s);
  serve_send(s);
}

static void setup_pcb(struct altcp_pcb * pcb, int id) {
  altcp_arg(pcb, ARG(id));
  altcp_recv(pcb, on_recv);
  altcp_sent(pcb, on_sent);
  altcp_err(pcb, on_err);
}

static err_t on_connected(void * arg, struct altcp_pcb * pcb, err_t err) {
  struct sock * s = &socks[IDX(arg)];
  (void)pcb; (void)err;
  s->state = S_OPEN;
  reply_int(s->rx_ch, ID(s));
  s->rx_kind = W_NONE;
  s->rx_ch = -1;
  return ERR_OK;
}

static err_t on_accept(void * arg, struct altcp_pcb * pcb, err_t err) {
  struct sock * l = &socks[IDX(arg)];
  struct sock * c;
  int id;
  if (err != ERR_OK || pcb == NULL) return ERR_VAL;
  if (l->rx_kind != W_ACCEPT && l->nbacklog == MAXBACKLOG) {
    altcp_abort(pcb);
    return ERR_ABRT;
  }
  if ((id = alloc_sock()) < 0) { altcp_abort(pcb); return ERR_ABRT; }
  c = &socks[id];
  c->state = S_OPEN;
  c->pcb = pcb;
  /* the process that accepts it; until then, the listener's */
  c->owner = l->rx_kind == W_ACCEPT ? l->rx_caller : l->owner;
  altcp_get_tcp_addrinfo(pcb, 0, &c->peer, &c->peer_port);
  setup_pcb(pcb, id);
  if (l->rx_kind == W_ACCEPT) {
    reply_accept(l->rx_ch, c);
    l->rx_kind = W_NONE;
    l->rx_ch = -1;
  } else
    l->backlog[l->nbacklog++] = id;
  return ERR_OK;
}

static void close_sock(struct sock * s) {
  int i;
  if (s->pcb) {
    altcp_arg(s->pcb, NULL);
    if (s->state == S_LISTEN) altcp_accept(s->pcb, NULL);
    else {
      altcp_recv(s->pcb, NULL);
      altcp_sent(s->pcb, NULL);
      altcp_err(s->pcb, NULL);
    }
    if (altcp_close(s->pcb) != ERR_OK) altcp_abort(s->pcb);
  }
  if (s->udp) udp_remove(s->udp);
  while (s->dgrams) {
    struct dgram * d = s->dgrams;
    s->dgrams = d->next;
    pbuf_free(d->p);
    free(d);
  }
  if (s->rx) pbuf_free(s->rx);
  s->rx = NULL;
  for (i = 0; i < s->rx_nmore; i++) pbuf_free(s->rx_more[i]);
  s->rx_nmore = 0;
  if (s->rx_ch >= 0) reply_error(s->rx_ch, "socket closed");
  if (s->tx_ch >= 0) reply_error(s->tx_ch, "socket closed");
  free(s->tx);
  for (i = 0; i < s->nbacklog; i++) close_sock(&socks[s->backlog[i]]);
  s->state = S_FREE;
}

/* ---------------------------------------------------------------- ping */

#define PING_ID 0x4D59           /* "MY" */

struct ping { int ch; u16_t seq; u32_t start, deadline; };
static struct ping pings[MAXPING];
static int nping = 0;
static u16_t ping_seq = 0;
static struct raw_pcb * icmp_pcb;

static void ping_done(int i, const char * error) {
  if (error) reply_error(pings[i].ch, error);
  else reply_int(pings[i].ch, sys_now() - pings[i].start);
  pings[i] = pings[--nping];
}

static u8_t on_icmp(void * arg, struct raw_pcb * pcb, struct pbuf * p,
                    const ip_addr_t * addr) {
  struct icmp_echo_hdr echo;
  struct ip_hdr ip;
  int i;
  (void)arg; (void)pcb; (void)addr;
  if (p->tot_len < sizeof ip) return 0;
  pbuf_copy_partial(p, &ip, sizeof ip, 0);
  if (p->tot_len < IPH_HL_BYTES(&ip) + sizeof echo) return 0;
  pbuf_copy_partial(p, &echo, sizeof echo, IPH_HL_BYTES(&ip));
  if (echo.type != ICMP_ER || echo.id != PP_HTONS(PING_ID)) return 0;
  for (i = 0; i < nping; i++)
    if (pings[i].seq == lwip_ntohs(echo.seqno)) {
      ping_done(i, NULL);
      break;
    }
  pbuf_free(p);
  return 1;                               /* eaten */
}

static void do_ping(int ch, const char * host, long long timeout) {
  ip_addr_t addr;
  struct pbuf * p;
  struct icmp_echo_hdr * echo;
  unsigned int i, size = sizeof(struct icmp_echo_hdr) + 32;

  if (!ipaddr_aton(host, &addr)) { reply_error(ch, "not an address"); return; }
  if (nping == MAXPING) { reply_error(ch, "too many pings"); return; }
  p = pbuf_alloc(PBUF_IP, (u16_t)size, PBUF_RAM);
  if (p == NULL) { reply_error(ch, "out of memory"); return; }
  echo = p->payload;
  ICMPH_TYPE_SET(echo, ICMP_ECHO);
  ICMPH_CODE_SET(echo, 0);
  echo->id = PP_HTONS(PING_ID);
  echo->seqno = lwip_htons(++ping_seq);
  for (i = sizeof *echo; i < size; i++) ((char *)echo)[i] = (char)i;
  echo->chksum = 0;
  echo->chksum = inet_chksum(echo, (u16_t)size);
  pings[nping].ch = ch;
  pings[nping].seq = ping_seq;
  pings[nping].start = sys_now();
  pings[nping].deadline = sys_now() + (timeout > 0 ? (u32_t)timeout : 1000);
  nping++;
  raw_sendto(icmp_pcb, p, &addr);
  pbuf_free(p);
}

static void ping_timeouts(void) {
  int i;
  for (i = 0; i < nping; i++)
    if ((s32_t)(sys_now() - pings[i].deadline) >= 0) {
      ping_done(i, "timeout");
      i--;
    }
}

/* ---------------------------------------------------------------- DNS */

/* the hosts file, /etc/hosts: lines of an IPv4 address and its names
   ("10.0.2.2 web-platform.test www.web-platform.test"; # a comment), the
   names answered before DNS (lwIP's local host list). Read by a thread of
   its own (every 2 s: a file system may take its time, or not be there),
   its table taken by lwIP's thread when it changed */
#define HOSTS_FILE "/etc/hosts"
#define HOSTS_MAX 64
struct host_entry { char name[DNS_LOCAL_HOSTLIST_MAX_NAMELEN + 1]; ip_addr_t addr; };
static struct host_entry hosts_read[HOSTS_MAX];   /* the reader's, under hosts_lock */
static int hosts_count, hosts_version, hosts_applied;
static pthread_mutex_t hosts_lock = PTHREAD_MUTEX_INITIALIZER;

static void * hosts_reader(void * arg) {
  static char text[8192];
  unsigned long last = 1;
  (void)arg;
  for (;;) {
    FILE * f = fopen(HOSTS_FILE, "r");
    size_t n = 0;
    unsigned long sum = 5381;
    if (f) { n = fread(text, 1, sizeof text - 1, f); fclose(f); }
    text[n] = 0;
    for (size_t i = 0; i < n; i++) sum = sum * 33 + (unsigned char)text[i];
    if (!f) sum = 0;
    if (sum != last) {
      struct host_entry got[HOSTS_MAX];
      int count = 0;
      char * line, * save;
      last = sum;
      for (line = strtok_r(text, "\n", &save); line && count < HOSTS_MAX; line = strtok_r(NULL, "\n", &save)) {
        char * hash = strchr(line, '#'), * word, * save2;
        ip_addr_t addr;
        if (hash) *hash = 0;
        word = strtok_r(line, " \t\r", &save2);
        if (!word || !ipaddr_aton(word, &addr)) continue;
        while ((word = strtok_r(NULL, " \t\r", &save2)) != NULL && count < HOSTS_MAX)
          if (strlen(word) <= DNS_LOCAL_HOSTLIST_MAX_NAMELEN) {
            strcpy(got[count].name, word);
            got[count].addr = addr;
            count++;
          }
      }
      pthread_mutex_lock(&hosts_lock);
      memcpy(hosts_read, got, sizeof got[0] * count);
      hosts_count = count;
      hosts_version++;
      pthread_mutex_unlock(&hosts_lock);
    }
    mynos_sleep(2000000);
  }
  return NULL;
}

/* lwIP's thread: the reader's latest table, if new (before each lookup) */
static void load_hosts(void) {
  static int started;
  if (!started) {
    pthread_t t;
    started = 1;
    pthread_create(&t, NULL, hosts_reader, NULL);
  }
  pthread_mutex_lock(&hosts_lock);
  if (hosts_version != hosts_applied) {
    hosts_applied = hosts_version;
    dns_local_removehost(NULL, NULL);
    for (int i = 0; i < hosts_count; i++) dns_local_addhost(hosts_read[i].name, &hosts_read[i].addr);
  }
  pthread_mutex_unlock(&hosts_lock);
}

static void on_resolved(const char * name, const ip_addr_t * addr, void * arg) {
  (void)name;
  if (addr == NULL) reply_error(IDX(arg), "host not found");
  else {
    const char * a = ipaddr_ntoa(addr);
    reply_string(IDX(arg), a, strlen(a));
  }
}

static void do_resolve(int ch, const char * name) {
  ip_addr_t addr;
  err_t e;
  load_hosts();
  e = dns_gethostbyname(name, &addr, on_resolved, ARG(ch));
  if (e == ERR_OK) on_resolved(name, &addr, ARG(ch));
  else if (e != ERR_INPROGRESS) reply_error(ch, "cannot resolve");
}

/* ---------------------------------------------------------------- requests */

static void do_config(int ch) {
  wire_writer w;
  char m[18];
  sprintf(m, "%02x:%02x:%02x:%02x:%02x:%02x",
          mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_cstring(&w, m);
  wire_put_cstring(&w, ip4addr_ntoa(netif_ip4_addr(&netif)));
  wire_put_cstring(&w, ip4addr_ntoa(netif_ip4_netmask(&netif)));
  wire_put_cstring(&w, ip4addr_ntoa(netif_ip4_gw(&netif)));
  wire_put_cstring(&w, ipaddr_ntoa(dns_getserver(0)));
  send_reply(ch, &w);
}

static const char * card_name(void) {
  return card == PC ? pc->name : card == VIRTIO ? "virtio" : card == GENET ? "genet" :
         card == WIFI ? usbnet ? "usb" : "wifi" : "ne2k";
}

/* interface (15): the card, its link (the top bar's network icon) */
static void do_interface(int ch) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_cstring(&w, card_name());
  wire_put_int(&w, netif_is_link_up(&netif) ? 1 : 0);
  send_reply(ch, &w);
}

/* interfaces (26, mynos-7wqy.16): lo, the card as eth0, wg0 when it is
   up; each one's card, link, MAC, address, netmask, gateway, MTU and the
   bytes and packets in and out that netd counted since it started (lo's:
   lwIP's own, not counted: 0). For ifconfig and route (libmynos's
   SIOCGIF* ioctls, procfs's /proc/net/dev and route) */
static void put_iface(wire_writer * w, const char * name, const char * cardname, int up, const char * m,
                      const char * address, const char * netmask, const char * gateway, int mtu,
                      const struct if_counts * c) {
  wire_put_cstring(w, name);
  wire_put_cstring(w, cardname);
  wire_put_bool(w, up);
  wire_put_cstring(w, m);
  wire_put_cstring(w, address);
  wire_put_cstring(w, netmask);
  wire_put_cstring(w, gateway);
  wire_put_int(w, mtu);
  wire_put_float(w, c ? (double)c->rx_bytes : 0);
  wire_put_float(w, c ? (double)c->rx_packets : 0);
  wire_put_float(w, c ? (double)c->tx_bytes : 0);
  wire_put_float(w, c ? (double)c->tx_packets : 0);
}

static void do_interfaces(int ch) {
  wire_writer w;
  char m[18], a[16], nm[16], gw[16];
  int up = wg_is_up();
  sprintf(m, "%02x:%02x:%02x:%02x:%02x:%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, up ? 3 : 2);
  put_iface(&w, "lo", "loopback", 1, "00:00:00:00:00:00", "127.0.0.1", "255.0.0.0", "0.0.0.0", 65536, NULL);
  snprintf(a, sizeof a, "%s", ip4addr_ntoa(netif_ip4_addr(&netif)));
  snprintf(nm, sizeof nm, "%s", ip4addr_ntoa(netif_ip4_netmask(&netif)));
  snprintf(gw, sizeof gw, "%s", ip4addr_ntoa(netif_ip4_gw(&netif)));
  put_iface(&w, "eth0", card_name(), netif_is_link_up(&netif) && netif_is_up(&netif),
            m, a, nm, gw, netif.mtu, &eth_counts);
  if (up) {
    unsigned int wa, wn;
    int wm;
    ip4_addr_t x;
    wg_address(&wa, &wn, &wm);
    ip4_addr_set_u32(&x, wa); snprintf(a, sizeof a, "%s", ip4addr_ntoa(&x));
    ip4_addr_set_u32(&x, wn); snprintf(nm, sizeof nm, "%s", ip4addr_ntoa(&x));
    put_iface(&w, "wg0", "wireguard", 1, "00:00:00:00:00:00", a, nm, "0.0.0.0", wm, &wg_counts);
  }
  send_reply(ch, &w);
}

/* WireGuard (19-21, wg.c): wg0 set up from a configuration in
   wg-quick's format, told as `wg show` does, taken down */
static void do_wg_up(int ch, const char * text, unsigned int n) {
  const char * e = wg_set(text, n);
  if (e) reply_error(ch, e);
  else reply_unit(ch);
}

/* wg0 at boot (mynos-o6qh.4): once netd has an address, /etc/wg0.conf
   (net join writes it) brought up as wg up would. A thread reads it (the
   disk's service may come later than netd: a try a second, 30 s), lwIP's
   thread sets it up. The file there is the switch: net leave deletes it. */
#define WG_CONF_FILE "/etc/wg0.conf"
static char * wg_boot_text;           /* the reader's, under wg_boot_lock */
static unsigned int wg_boot_len;
static int wg_boot_state;             /* 0 not started, 1 reading, 2 done */
static pthread_mutex_t wg_boot_lock = PTHREAD_MUTEX_INITIALIZER;

static void * wg_conf_reader(void * arg) {
  (void)arg;
  for (int i = 0; i < 30; i++) {
    FILE * f = fopen(WG_CONF_FILE, "r");
    if (f == NULL) {
      /* the disk there and no file: nothing to bring up (a file that
         net join writes later is its own to bring up) */
      DIR * d = opendir("/etc");
      if (d) { closedir(d); return NULL; }
    }
    if (f) {
      static char text[4096];
      size_t n = fread(text, 1, sizeof text, f);
      fclose(f);
      char * t = malloc(n + 1);
      if (t) { memcpy(t, text, n); t[n] = 0; }
      pthread_mutex_lock(&wg_boot_lock);
      wg_boot_text = t;
      wg_boot_len = (unsigned int)n;
      pthread_mutex_unlock(&wg_boot_lock);
      return NULL;
    }
    mynos_sleep(1000000);
  }
  return NULL;
}

static void wg_boot(void) {
  char * t;
  if (!ready || wg_boot_state == 2) return;
  if (wg_boot_state == 0) {
    pthread_t th;
    wg_boot_state = 1;
    pthread_create(&th, NULL, wg_conf_reader, NULL);
    return;
  }
  pthread_mutex_lock(&wg_boot_lock);
  t = wg_boot_text;
  wg_boot_text = NULL;
  pthread_mutex_unlock(&wg_boot_lock);
  if (t == NULL) return;
  wg_boot_state = 2;
  if (wg_is_up()) { free(t); return; }     /* brought up already (wg up) */
  const char * e = wg_set(t, wg_boot_len);
  if (e) mynos_log("netd: wg0: " WG_CONF_FILE ": %s\n", e);
  else mynos_log("netd: wg0 up at boot (" WG_CONF_FILE ")\n");
  free(t);
}

static void do_wg_show(int ch) {
  char * s = wg_show();
  if (s == NULL) { reply_error(ch, "out of memory"); return; }
  reply_string(ch, s, (unsigned int)strlen(s));
  free(s);
}

static void do_connect(int ch, const char * host, long long port) {
  ip_addr_t addr;
  struct sock * s;
  int id;
  err_t e;
  if (!ipaddr_aton(host, &addr)) { reply_error(ch, "not an address"); return; }
  if (port <= 0 || port > 65535) { reply_error(ch, "bad port"); return; }
  if ((id = alloc_sock()) < 0) { reply_error(ch, "too many sockets"); return; }
  s = &socks[id];
  if ((s->pcb = altcp_tcp_new()) == NULL) { reply_error(ch, "out of memory"); return; }
  s->state = S_CONNECTING;
  s->rx_kind = W_CONNECT;
  s->rx_ch = ch;
  s->rx_deadline = sys_now() + CONNECT_TIMEOUT;
  ip_addr_copy(s->peer, addr);
  s->peer_port = (u16_t)port;
  setup_pcb(s->pcb, id);
  e = altcp_connect(s->pcb, &addr, (u16_t)port, on_connected);
  if (e != ERR_OK) {
    altcp_abort(s->pcb);                    /* calls on_err: replies, frees */
    if (s->state != S_FREE) { s->state = S_FREE; reply_error(ch, err_text(e)); }
  }
}

/* The authorities netd trusts: the system's list (Mozilla's, on the RAM
   disk) and the user's own, if any. Read at the first Connect_tls. */
#define CA_SYSTEM "/share/cacert.pem"
#define CA_USER   "/home/user/ca.pem"

static struct altcp_tls_config * tls_conf;
/* the same, its handshake offering HTTP/2 first (ALPN, RFC 7301:
   Connect_h2): a configuration of its own, the others' unchanged */
static struct altcp_tls_config * tls_conf_h2;
static const char * alpn_h2[] = { "h2", "http/1.1", NULL };

/* a file at the end of buf (NUL-terminated) */
static char * append_file(const char * path, char * buf, size_t * len) {
  int fd = open(path, O_RDONLY);
  ssize_t n;
  if (fd < 0) return buf;
  for (;;) {
    char * b = realloc(buf, *len + 4096 + 1);
    if (b == NULL) break;
    buf = b;
    if ((n = read(fd, buf + *len, 4096)) <= 0) break;
    *len += n;
  }
  close(fd);
  if (buf) buf[*len] = 0;
  return buf;
}

/* /home/user/ca.pem: its size and date, to notice a new one */
static long user_ca_signature(void) {
  struct stat st;
  if (stat(CA_USER, &st) != 0) return -1;
  return (long)st.st_size * 31 + (long)st.st_mtime;
}

/* the trusted certificates, read at the first TLS connection, and again
   when /home/user/ca.pem changes (the configuration it replaces is kept: a
   connection may still use it) */
static struct altcp_tls_config * tls_config(void) {
  static long signature = -2;
  long now = user_ca_signature();
  size_t len = 0;
  char * pem;
  if (tls_conf && now == signature) return tls_conf;
  signature = now;
  pem = append_file(CA_SYSTEM, NULL, &len);
  pem = append_file(CA_USER, pem, &len);
  if (pem == NULL || len == 0) { free(pem); return NULL; }
  tls_conf = altcp_tls_create_config_client((const u8_t *)pem, len + 1);
  tls_conf_h2 = altcp_tls_create_config_client((const u8_t *)pem, len + 1);
  if (tls_conf_h2 && altcp_tls_configure_alpn_protocols(tls_conf_h2, alpn_h2) != 0) tls_conf_h2 = NULL;
  mynos_log("netd: TLS: %u KB of trusted certificates%s\n",
            (unsigned)(len / 1024), tls_conf ? "" : ", not usable");
  free(pem);
  return tls_conf;
}

/* the server's address is known: connect, the handshake follows */
static void tls_start(struct sock * s, const ip_addr_t * addr) {
  int ch = s->rx_ch;
  err_t e;
  s->pcb = altcp_tls_new(s->tls == 2 && tls_conf_h2 ? tls_conf_h2 : tls_conf, IPADDR_TYPE_V4);
  if (s->pcb == NULL) { s->state = S_FREE; reply_error(ch, "out of memory"); return; }
  /* the name for the server (SNI) and for checking its certificate */
  if (mbedtls_ssl_set_hostname(altcp_tls_context(s->pcb), s->host) != 0) {
    altcp_abort(s->pcb);
    s->state = S_FREE;
    reply_error(ch, "TLS: bad host name");
    return;
  }
  ip_addr_copy(s->peer, *addr);
  setup_pcb(s->pcb, ID(s));
  e = altcp_connect(s->pcb, addr, s->peer_port, on_connected);
  if (e != ERR_OK) {
    altcp_abort(s->pcb);                  /* calls on_err: replies, frees */
    if (s->state != S_FREE) { s->state = S_FREE; reply_error(ch, err_text(e)); }
  }
}

static void on_tls_resolved(const char * name, const ip_addr_t * addr, void * arg) {
  struct sock * s = &socks[IDX(arg)];
  (void)name;
  /* the connection timed out while the name was being resolved: the
     socket was kept for this callback, which frees it */
  if (s->rx_kind != W_CONNECT) { s->state = S_FREE; return; }
  if (addr) tls_start(s, addr);
  else { s->state = S_FREE; reply_error(s->rx_ch, "host not found"); }
}

static void do_connect_tls(int ch, const char * host, long long port, int h2) {
  ip_addr_t addr;
  struct sock * s;
  int id;
  err_t e;
  if (port <= 0 || port > 65535) { reply_error(ch, "bad port"); return; }
  if (strlen(host) >= sizeof s->host) { reply_error(ch, "host name too long"); return; }
  if (tls_config() == NULL) {
    reply_error(ch, "TLS: no trusted certificates (" CA_SYSTEM ", " CA_USER ")");
    return;
  }
  if ((id = alloc_sock()) < 0) { reply_error(ch, "too many sockets"); return; }
  s = &socks[id];
  s->state = S_CONNECTING;
  s->rx_kind = W_CONNECT;
  s->rx_ch = ch;
  s->rx_deadline = sys_now() + CONNECT_TIMEOUT;
  s->tls = h2 ? 2 : 1;
  s->peer_port = (u16_t)port;
  strcpy(s->host, host);
  load_hosts();
  e = dns_gethostbyname(host, &addr, on_tls_resolved, ARG(id));
  if (e == ERR_OK) tls_start(s, &addr);
  else if (e != ERR_INPROGRESS) { s->state = S_FREE; reply_error(ch, "cannot resolve"); }
}

/* every server's port is taken with SOF_REUSEADDR, as servers do elsewhere
   (mynos-sybv): its last connections (TIME_WAIT, two minutes; or still
   open) do not keep it from a server started again. They have the option
   too, from the socket that accepted them. A port that someone listens on
   is refused by altcp_listen then, no longer by altcp_bind. Refused: the
   ended processes' sockets closed at once, and tried again (a server
   killed and started again at once by init, as sshd by service restart,
   found its port still held for up to OWNER_CHECK ms and ended:
   mynos-prqf) */
static void owner_checks_now(int now);
/* the address a socket is to be reached at (Listen_at, Udp_bind_at): one of
   this machine's, or 0.0.0.0, all of them; 0 if it is neither (mynos-v4my) */
static int own_address(const char * host, ip_addr_t * at) {
  struct netif * n;
  if (!ipaddr_aton(host, at)) return 0;
  if (ip_addr_isany(at)) { *at = *IP_ANY_TYPE; return 1; }
  if (ip_addr_isloopback(at)) return 1;
  NETIF_FOREACH(n) if (ip_addr_cmp(at, netif_ip_addr4(n))) return 1;
  return 0;
}

/* whether a port is listened on at that address, or one of the two at all
   of them: lwIP lets both be, and gives the connections to the narrower, so
   that a program could take another's on 127.0.0.1 */
static int listened(const ip_addr_t * at, long long port) {
  int i;
  for (i = 0; i < MAXSOCK; i++)
    if (socks[i].state == S_LISTEN && socks[i].at_port == port &&
        (ip_addr_isany(at) || ip_addr_isany(&socks[i].at) || ip_addr_cmp(at, &socks[i].at))) return 1;
  return 0;
}

static void do_listen_try(int ch, const ip_addr_t * at, long long port, int again);
static void do_listen(int ch, long long port) { do_listen_try(ch, IP_ANY_TYPE, port, 1); }
static void do_listen_at(int ch, const char * host, long long port) {
  ip_addr_t at;
  if (!own_address(host, &at)) { reply_error(ch, "not an address of this machine"); return; }
  do_listen_try(ch, &at, port, 1);
}
static void do_listen_try(int ch, const ip_addr_t * at, long long port, int again) {
  struct altcp_pcb * pcb, * lpcb;
  struct tcp_pcb * tpcb;
  struct sock * s;
  int id;
  err_t e;
  if (port <= 0 || port > 65535) { reply_error(ch, "bad port"); return; }
  /* (22, 80: a server that others take for the machine's) */
  if (again && port < 1024 && !mynos_mayManage(ch)) { reply_error(ch, "denied: a port below 1024 is an administrator's"); return; }
  if (listened(at, port)) {
    if (again) { owner_checks_now(1); do_listen_try(ch, at, port, 0); return; }
    reply_error(ch, err_text(ERR_USE));
    return;
  }
  if ((id = alloc_sock()) < 0) { reply_error(ch, "too many sockets"); return; }
  if ((tpcb = tcp_new()) == NULL) { reply_error(ch, "out of memory"); return; }
  ip_set_option(tpcb, SOF_REUSEADDR);
  if ((pcb = altcp_tcp_wrap(tpcb)) == NULL) {
    tcp_close(tpcb);
    reply_error(ch, "out of memory");
    return;
  }
  if ((e = altcp_bind(pcb, at, (u16_t)port)) != ERR_OK) {
    altcp_close(pcb);
    if (e == ERR_USE && again) { owner_checks_now(1); do_listen_try(ch, at, port, 0); return; }
    reply_error(ch, err_text(e));
    return;
  }
  if ((lpcb = altcp_listen_with_backlog_and_err(pcb, TCP_DEFAULT_LISTEN_BACKLOG, &e)) == NULL) {
    altcp_close(pcb);
    if (e == ERR_USE && again) { owner_checks_now(1); do_listen_try(ch, at, port, 0); return; }
    reply_error(ch, err_text(e));
    return;
  }
  s = &socks[id];
  s->state = S_LISTEN;
  s->at = *at;
  s->at_port = (u16_t)port;
  s->pcb = lpcb;
  altcp_arg(lpcb, ARG(id));
  altcp_accept(lpcb, on_accept);
  reply_int(ch, id);
}

static void do_accept(int ch, long long id) {
  struct sock * l = get_sock(id, current_caller);
  int i;
  if (l == NULL) { reply_error(ch, sock_error); return; }
  if (l->state != S_LISTEN) { reply_error(ch, "not a listening socket"); return; }
  if (l->rx_ch >= 0) { reply_error(ch, "an Accept is already waiting"); return; }
  if (l->nbacklog > 0) {
    socks[l->backlog[0]].owner = current_caller;
    reply_accept(ch, &socks[l->backlog[0]]);
    for (i = 1; i < l->nbacklog; i++) l->backlog[i - 1] = l->backlog[i];
    l->nbacklog--;
    return;
  }
  l->rx_kind = W_ACCEPT;
  l->rx_ch = ch;
  l->rx_caller = current_caller;
  start_wait(l);
}

static void do_send(int ch, long long id, const char * data, unsigned int n) {
  struct sock * s = get_sock(id, current_caller);
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_OPEN) { reply_error(ch, "not a connected socket"); return; }
  if (s->tx_ch >= 0) { reply_error(ch, "a Send is already waiting"); return; }
  if (s->tx_shut) { reply_error(ch, "sending shut down"); return; }
  if ((s->tx = malloc(n ? n : 1)) == NULL) { reply_error(ch, "out of memory"); return; }
  memcpy(s->tx, data, n);
  s->tx_len = n;
  s->tx_off = 0;
  s->tx_ch = ch;
  serve_send(s);
}

static void do_recv(int ch, long long id, long long max) {
  struct sock * s = get_sock(id, current_caller);
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_OPEN) { reply_error(ch, "not a connected socket"); return; }
  if (s->rx_ch >= 0) { reply_error(ch, "a Recv is already waiting"); return; }
  if (max < 1) { reply_error(ch, "bad size"); return; }
  s->rx_kind = W_RECV;
  s->rx_ch = ch;
  s->rx_max = max > MAXRECV ? MAXRECV : (int)max;
  start_wait(s);
  serve_recv(s);
}

/* a Recv or Accept starts waiting */
static void start_wait(struct sock * s) {
  s->rx_deadline = s->timeout ? sys_now() + s->timeout : 0;
}

/* the ones that waited too long */
static void socket_timeouts(void) {
  int i;
  for (i = 0; i < MAXSOCK; i++) {
    struct sock * s = &socks[i];
    if (s->state == S_CONNECTING && s->rx_kind == W_CONNECT && s->rx_ch >= 0 &&
        (s32_t)(sys_now() - s->rx_deadline) >= 0) {
      reply_error(s->rx_ch, "timeout");
      s->rx_ch = -1;
      s->rx_kind = W_NONE;
      /* connecting, or in the TLS handshake: given up; still resolving the
         name (TLS): on_tls_resolved frees the socket when DNS answers */
      if (s->pcb) {
        altcp_abort(s->pcb);                  /* on_err: the pcb is gone */
        s->pcb = NULL;
        s->state = S_FREE;
      }
      continue;
    }
    if (s->state == S_OPEN && s->tx_shut && s->eof && s->pcb) release_pcb(s);
    if (s->state != S_FREE && s->rx_ch >= 0 &&
        (s->rx_kind == W_RECV || s->rx_kind == W_ACCEPT ||
         s->rx_kind == W_RECVFROM) && s->rx_deadline &&
        (s32_t)(sys_now() - s->rx_deadline) >= 0) {
      reply_error(s->rx_ch, "timeout");
      s->rx_ch = -1;
      s->rx_kind = W_NONE;
    }
  }
}

static void do_set_timeout(int ch, long long id, long long ms) {
  struct sock * s = get_sock(id, current_caller);
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (ms < 0 || ms > 86400000) { reply_error(ch, "bad timeout"); return; }
  s->timeout = (u32_t)ms;
  reply_unit(ch);
}

static void do_close(int ch, long long id) {
  struct sock * s = get_sock(id, current_caller);
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (!disown(s, current_caller)) close_sock(s);
  reply_unit(ch);
}

/* a fork's child: its parent's socket is its too, until each closes it */
static void do_take(int ch, long long id) {
  static mynos_process_t ps[1000];
  struct sock * s;
  int i, n, * more;
  if (id < 0 || id >= MAXSOCK || socks[id].state == S_FREE) { reply_error(ch, "not a socket"); return; }
  s = &socks[id];
  if (!owns(s, current_caller)) {
    n = mynos_processes(ps, 1000);
    for (i = 0; i < n && ps[i].pid != current_caller; i++) ;
    if (i == n || !owns(s, ps[i].ppid)) { reply_error(ch, "not your socket"); return; }
    if ((more = realloc(s->also, (s->nalso + 1) * sizeof *more)) == NULL) {
      reply_error(ch, "out of memory");
      return;
    }
    s->also = more;
    s->also[s->nalso++] = current_caller;
  }
  reply_unit(ch);
}

static void do_has(int ch, long long id, long long pid) {
  struct sock * s = get_sock(id, current_caller);
  wire_writer w;
  if (s == NULL) { reply_error(ch, sock_error); return; }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_bool(&w, owns(s, (int)pid));
  send_reply(ch, &w);
}

/* the processes at the other end of a connection of the caller's, if that
   end is on this machine: the socket whose addresses are this one's the
   other way round. For a server that lets in some programs only (vncd) */
static void do_peers(int ch, long long id) {
  struct sock * s = get_sock(id, current_caller);
  ip_addr_t here, there, a, b;
  u16_t hport, tport, ap, bp;
  wire_writer w;
  int i, j;
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_OPEN || s->pcb == NULL
      || altcp_get_tcp_addrinfo(s->pcb, 1, &here, &hport) != ERR_OK
      || altcp_get_tcp_addrinfo(s->pcb, 0, &there, &tport) != ERR_OK) {
    reply_error(ch, "not connected");
    return;
  }
  for (i = 0; i < MAXSOCK; i++)
    if (&socks[i] != s && (socks[i].state == S_OPEN || socks[i].state == S_CONNECTING) && socks[i].pcb
        && altcp_get_tcp_addrinfo(socks[i].pcb, 1, &a, &ap) == ERR_OK
        && altcp_get_tcp_addrinfo(socks[i].pcb, 0, &b, &bp) == ERR_OK
        && ap == tport && bp == hport && ip_addr_cmp(&a, &there) && ip_addr_cmp(&b, &here))
      break;
  /* this machine's, and closed since: not taken for another machine's */
  if (i == MAXSOCK && (ip_addr_isloopback(&there) || ip_addr_cmp(&there, &here))) {
    reply_error(ch, "the other end, on this machine, has closed");
    return;
  }
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, i == MAXSOCK ? 0 : 1 + socks[i].nalso);
  if (i < MAXSOCK) {
    wire_put_int(&w, socks[i].owner);
    for (j = 0; j < socks[i].nalso; j++) wire_put_int(&w, socks[i].also[j]);
  }
  send_reply(ch, &w);
}

/* the pcb given back to lwIP, the socket kept (its data still to read):
   once both sides have ended (by the main loop, not inside lwIP's
   callbacks). lwIP frees a pcb that ends in TIME_WAIT by itself, telling
   nobody; closed, it is lwIP's alone. Our FIN is sent, so the close
   sends nothing (no reset: that is only in ESTABLISHED and CLOSE_WAIT) */
static void release_pcb(struct sock * s) {
  altcp_arg(s->pcb, NULL);
  altcp_recv(s->pcb, NULL);
  altcp_sent(s->pcb, NULL);
  altcp_err(s->pcb, NULL);
  if (altcp_close(s->pcb) != ERR_OK) altcp_abort(s->pcb);
  s->pcb = NULL;
}

/* Shutdown: the end of what this side sends (TCP's FIN, after the data
   already sent); recv goes on until the peer's end. Not on TLS (it would
   end without TLS's close_notify) */
/* a TLS socket's application protocol, as its server chose it (ALPN):
   "" none, or not a TLS socket */
static void do_alpn(int ch, long long id) {
  struct sock * s = get_sock(id, current_caller);
  const char * p = NULL;
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->tls && s->pcb != NULL) p = mbedtls_ssl_get_alpn_protocol(altcp_tls_context(s->pcb));
  reply_string(ch, p ? p : "", p ? (unsigned int)strlen(p) : 0);
}

/* Nagle's algorithm off (or on again): with it a small request waits for
   the acknowledgement of the bytes before it, which the other end may
   put off for a quarter of a second (a call through ipcd took 300 ms) */
static void do_local(int ch, long long id) {
  struct sock * s = get_sock(id, current_caller);
  ip_addr_t at;
  u16_t port;
  char a[48];
  wire_writer w;
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->udp != NULL) { at = s->udp->local_ip; port = s->udp->local_port; }
  else if (s->pcb == NULL || altcp_get_tcp_addrinfo(s->pcb, 1, &at, &port) != ERR_OK) { reply_error(ch, "not a connected socket"); return; }
  ipaddr_ntoa_r(&at, a, sizeof a);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_cstring(&w, a);
  wire_put_int(&w, port);
  send_reply(ch, &w);
}
static void do_nodelay(int ch, long long id, int on) {
  struct sock * s = get_sock(id, current_caller);
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_OPEN) { reply_error(ch, "not a connected socket"); return; }
  if (s->pcb != NULL) {
    if (on) altcp_nagle_disable(s->pcb); else altcp_nagle_enable(s->pcb);
  }
  reply_unit(ch);
}

static void do_shutdown(int ch, long long id) {
  struct sock * s = get_sock(id, current_caller);
  err_t e;
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_OPEN) { reply_error(ch, "not a connected socket"); return; }
  if (s->tls) { reply_error(ch, "not on a TLS socket"); return; }
  if (s->tx_shut) { reply_unit(ch); return; }
  if (s->tx_ch >= 0) { reply_error(ch, "a Send is still waiting"); return; }
  if (s->pcb == NULL) {
    reply_error(ch, err_text(s->err != ERR_OK ? s->err : ERR_CLSD));
    return;
  }
  /* a FIN after the data, also when the peer has ended (a close there
     would reset the connection if data is still unread) */
  s->tx_shut = 1;
  e = altcp_shutdown(s->pcb, 0, 1);
  if (e != ERR_OK) { s->tx_shut = 0; reply_error(ch, err_text(e)); return; }
  reply_unit(ch);
}

/* the sockets of processes that ended: closed (their listening ports are
   free again). Every OWNER_CHECK ms, one processInfo per owner; at once
   when [now] (a Listen whose port is taken: mynos-prqf) */
static void owner_checks_now(int now) {
  static u32_t last = 0;
  int i, j;
  if (!now && sys_now() - last < OWNER_CHECK) return;
  last = sys_now();
  /* those that took one: gone, it is the others' */
  for (i = 0; i < MAXSOCK; i++)
    for (j = socks[i].state == S_FREE ? -1 : socks[i].nalso - 1; j >= 0; j--) {
      int info = mynos_processInfo(socks[i].also[j]);
      if (info < 0 || !(info & MYNOS_PROC_ALIVE)) disown(&socks[i], socks[i].also[j]);
    }
  for (i = 0; i < MAXSOCK; i++) {
    int owner = socks[i].owner, info;
    if (socks[i].state == S_FREE || socks[i].owner < 0) continue;
    /* the owner's first socket: check it once, close all its sockets */
    for (j = 0; j < i; j++)
      if (socks[j].state != S_FREE && socks[j].owner == owner) break;
    if (j < i) continue;
    info = mynos_processInfo(owner);
    if (info >= 0 && (info & MYNOS_PROC_ALIVE)) continue;
    for (j = i; j < MAXSOCK; j++)
      if (socks[j].state != S_FREE && socks[j].owner == owner) {
        /* a listener's backlog goes with it */
        if (!disown(&socks[j], owner)) close_sock(&socks[j]);
      }
  }
}
static void owner_checks(void) { owner_checks_now(0); }

/* ---------------------------------------------------------------- poll */

/* a Poll waiting for one of its sockets, or for its deadline */
struct poller {
  int ch, caller, n;
  int ids[MAXPOLLSOCK], events[MAXPOLLSOCK];
  int forever;
  u32_t deadline;
};
static struct poller pollers[MAXPOLLERS];
static int npollers = 0;

/* what a socket is ready for, for this caller */
static int readiness(int id, int caller) {
  struct sock * s = get_sock(id, caller);
  int f = 0;
  if (s == NULL) return P_NVAL;
  switch (s->state) {
  case S_LISTEN:
    if (s->nbacklog > 0) f |= P_IN;
    break;
  case S_OPEN:
    if (s->rx || s->eof) f |= P_IN;
    if (s->eof) f |= P_HUP;
    if (s->err != ERR_OK) f |= P_IN | P_ERR | P_HUP;
    else if (s->pcb && s->tx_ch < 0 && altcp_sndbuf(s->pcb) > 0) f |= P_OUT;
    break;
  case S_UDP:
    if (s->dgrams) f |= P_IN;
    f |= P_OUT;
    break;
  default:                                /* connecting: nothing yet */
    break;
  }
  return f;
}

/* the poller answered if one of its sockets is ready or its time is up:
   1 if it was */
static int serve_poller(struct poller * p) {
  wire_writer w;
  int i, any = 0, flags[MAXPOLLSOCK];
  for (i = 0; i < p->n; i++) {
    flags[i] = readiness(p->ids[i], p->caller) &
               (p->events[i] | P_HUP | P_ERR | P_NVAL);
    if (flags[i]) any = 1;
  }
  if (!any && (p->forever || (s32_t)(sys_now() - p->deadline) < 0)) return 0;
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_int(&w, p->n);
  for (i = 0; i < p->n; i++) wire_put_int(&w, flags[i]);
  send_reply(p->ch, &w);
  return 1;
}

static void serve_pollers(void) {
  int i = 0;
  while (i < npollers)
    if (serve_poller(&pollers[i])) pollers[i] = pollers[--npollers];
    else i++;
}

/* ms until the nearest poller's deadline (at most WAKE_MS) */
static long poll_wait_ms(void) {
  long ms = WAKE_MS;
  int i;
  for (i = 0; i < npollers; i++)
    if (!pollers[i].forever) {
      s32_t left = (s32_t)(pollers[i].deadline - sys_now());
      if (left < ms) ms = left < 0 ? 0 : left;
    }
  return ms;
}

/* Poll: (socket, the flags it waits for) pairs; their flags as soon as one
   is ready, or when timeout_ms have passed (0: at once; negative: no
   limit). The peer's end, a failure and a bad socket count as ready */
static void do_poll(int ch, wire_reader * r) {
  struct poller * p;
  long long n = wire_get_int(r), i, timeout;
  if (r->error || n < 0 || n > MAXPOLLSOCK) { reply_error(ch, "bad socket list"); return; }
  if (npollers == MAXPOLLERS) { reply_error(ch, "too many polls"); return; }
  p = &pollers[npollers];
  p->ch = ch;
  p->caller = current_caller;
  p->n = (int)n;
  for (i = 0; i < n; i++) {
    p->ids[i] = (int)wire_get_int(r);
    p->events[i] = (int)wire_get_int(r);
  }
  timeout = wire_get_int(r);
  if (r->error || !wire_at_end(r)) { reply_error(ch, "malformed request"); return; }
  p->forever = timeout < 0;
  if (timeout > 86400000) timeout = 86400000;
  p->deadline = sys_now() + (u32_t)(timeout < 0 ? 0 : timeout);
  if (!serve_poller(p)) npollers++;
}

/* ---------------------------------------------------------------- UDP */

static void reply_datagram(int ch, struct dgram * d, int max) {
  wire_writer w;
  unsigned int n = d->p->tot_len;
  char * buf;
  if (n > (unsigned int)max) n = max;            /* the rest is lost */
  if ((buf = malloc(n ? n : 1)) == NULL) { reply_error(ch, "out of memory"); return; }
  pbuf_copy_partial(d->p, buf, (u16_t)n, 0);
  wire_writer_init(&w);
  wire_reply_ok(&w);
  wire_put_cstring(&w, ipaddr_ntoa(&d->addr));
  wire_put_int(&w, d->port);
  wire_put_string(&w, buf, n);
  send_reply(ch, &w);
  free(buf);
}

/* a waiting Recv_from: the first datagram */
static void serve_recvfrom(struct sock * s) {
  struct dgram * d = s->dgrams;
  if (s->rx_kind != W_RECVFROM || d == NULL) return;
  s->dgrams = d->next;
  s->ndgrams--;
  reply_datagram(s->rx_ch, d, s->rx_max);
  pbuf_free(d->p);
  free(d);
  s->rx_kind = W_NONE;
  s->rx_ch = -1;
}

static void on_udp(void * arg, struct udp_pcb * pcb, struct pbuf * p,
                   const ip_addr_t * addr, u16_t port) {
  struct sock * s = &socks[IDX(arg)];
  struct dgram * d, ** last;
  (void)pcb;
  if (s->ndgrams == MAXDGRAMS || (d = malloc(sizeof *d)) == NULL) {
    pbuf_free(p);                         /* full: dropped, as UDP may */
    return;
  }
  d->p = p;
  ip_addr_copy(d->addr, *addr);
  d->port = port;
  d->next = NULL;
  for (last = &s->dgrams; *last; last = &(*last)->next) ;
  *last = d;
  s->ndgrams++;
  serve_recvfrom(s);
}

static void do_udp_bind(int ch, const char * host, long long port) {
  ip_addr_t at;
  struct sock * s;
  int id;
  err_t e;
  if (port < 0 || port > 65535) { reply_error(ch, "bad port"); return; }
  if (!own_address(host, &at)) { reply_error(ch, "not an address of this machine"); return; }
  if ((id = alloc_sock()) < 0) { reply_error(ch, "too many sockets"); return; }
  s = &socks[id];
  if ((s->udp = udp_new()) == NULL) { reply_error(ch, "out of memory"); return; }
  if ((e = udp_bind(s->udp, &at, (u16_t)port)) != ERR_OK) {
    udp_remove(s->udp);
    s->udp = NULL;
    reply_error(ch, err_text(e));
    return;
  }
  s->state = S_UDP;
  udp_recv(s->udp, on_udp, ARG(id));
  reply_int(ch, id);
}

static void do_send_to(int ch, long long id, const char * host, long long port,
                       const char * data, unsigned int n) {
  struct sock * s = get_sock(id, current_caller);
  ip_addr_t addr;
  struct pbuf * p;
  err_t e;
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_UDP) { reply_error(ch, "not a UDP socket"); return; }
  if (!ipaddr_aton(host, &addr)) { reply_error(ch, "not an address"); return; }
  if (port <= 0 || port > 65535) { reply_error(ch, "bad port"); return; }
  if (n > MAXDGRAM) { reply_error(ch, "datagram too large"); return; }
  if ((p = pbuf_alloc(PBUF_TRANSPORT, (u16_t)n, PBUF_RAM)) == NULL) {
    reply_error(ch, "out of memory");
    return;
  }
  pbuf_take(p, data, (u16_t)n);
  e = udp_sendto(s->udp, p, &addr, (u16_t)port);
  pbuf_free(p);
  if (e != ERR_OK) reply_error(ch, err_text(e));
  else reply_int(ch, n);
}

static void do_recv_from(int ch, long long id, long long max) {
  struct sock * s = get_sock(id, current_caller);
  if (s == NULL) { reply_error(ch, sock_error); return; }
  if (s->state != S_UDP) { reply_error(ch, "not a UDP socket"); return; }
  if (s->rx_ch >= 0) { reply_error(ch, "a Recv_from is already waiting"); return; }
  if (max < 1) { reply_error(ch, "bad size"); return; }
  s->rx_kind = W_RECVFROM;
  s->rx_ch = ch;
  s->rx_max = max > MAXRECV ? MAXRECV : (int)max;
  start_wait(s);
  serve_recvfrom(s);
}

/* the description of "net/1", for Ipc.describe (doc/decisions/llm.md):
   the same as Net.Protocol.requests (mynos-lib/ocaml/net.ml), which the
   network test checks; the case of each request is its index */
static const wire_request_doc requests[] = {
  { 1, "config", "U", "(mac:S,address:S,(netmask:S,gateway:S,dns:S))",
    "The network's configuration (by DHCP)." },
  { 1, "ping", "(address:S,timeout_ms:I)", "I",
    "Ping an address (IPv4, dotted): the round trip time in ms." },
  { 1, "resolve", "name:S", "S", "A host name's IPv4 address (DNS)." },
  { 0, "connect", "(address:S,port:I)", "I",
    "A TCP connection to an address and port: its socket; \"timeout\" "
    "after 20 s without one." },
  { 0, "listen", "port:I", "I", "Listen on a TCP port: a listening socket." },
  { 0, "accept", "socket:I", "(socket:I,address:S,port:I)",
    "Wait for a connection on a listening socket: its socket, and the "
    "peer's address and port." },
  { 0, "send", "(socket:I,data:S)", "I",
    "Send all of these bytes on a socket: their number." },
  { 0, "recv", "(socket:I,max:I)", "S",
    "Receive at most max bytes (up to 16384) from a socket; empty at the "
    "end. Waits." },
  { 0, "close", "socket:I", "U", "Close a socket." },
  { 0, "set_timeout", "(socket:I,ms:I)", "U",
    "A recv or accept on this socket that waits longer than ms fails with "
    "\"timeout\" (0: wait forever)." },
  { 0, "connect_tls", "(host:S,port:I)", "I",
    "A TCP connection with TLS to a host (a name, or an address) and port, "
    "the server's certificate checked: its socket. send and recv then "
    "carry the clear bytes. \"timeout\" after 20 s without the "
    "connection and its handshake." },
  { 0, "udp_bind", "port:I", "I", "A UDP socket on a port (0: any)." },
  { 0, "send_to", "((socket:I,address:S),(port:I,data:S))", "I",
    "Send one UDP datagram: its size." },
  { 0, "recv_from", "(socket:I,max:I)", "(address:S,port:I,data:S)",
    "Receive one UDP datagram (at most max bytes): the sender's address "
    "and port, and the data. Waits." },
  { 0, "poll", "(sockets:L<(socket:I,events:I)>,timeout_ms:I)", "L<I>",
    "Wait until one of the sockets is ready for what it is asked for (1 "
    "data or a connection to take, 2 a send would not wait), or after "
    "timeout_ms (0: at once, negative: no limit): each one's flags, those "
    "and 4 the peer closed, 8 failed, 16 not a socket of ours." },
  { 1, "interface", "U", "(card:S,link:I)",
    "The card netd drives (ne2k, virtio, genet, rtl8168, e1000e or wifi) and whether its link is up (1)." },
  { 0, "shutdown", "socket:I", "U",
    "Send no more on a TCP socket: the peer gets the end after the data "
    "already sent; recv goes on until its end. Not on TLS." },
  { 0, "connect_h2", "(host:S,port:I)", "I",
    "connect_tls, its handshake offering HTTP/2 first (ALPN: h2, then "
    "http/1.1): its socket; alpn says which the server chose." },
  { 0, "alpn", "socket:I", "S",
    "A TLS socket's application protocol, as its server chose it (RFC "
    "7301): h2, http/1.1, or empty (none, or not TLS)." },
  { 0, "wg_up", "config:S", "U",
    "Set up the WireGuard interface wg0 from a configuration in "
    "wg-quick's format ([Interface] PrivateKey, Address, ListenPort; "
    "[Peer] PublicKey, Endpoint as ADDRESS:PORT, AllowedIPs, "
    "PresharedKey, PersistentKeepalive), in place of the one it had." },
  { 1, "wg_show", "U", "S",
    "wg0 as wg show tells it: its public key and port, each peer's "
    "endpoint, allowed IPs, latest handshake and transfer; empty when "
    "it is down." },
  { 0, "wg_down", "U", "U",
    "Take wg0 down: its keys and sessions are forgotten." },
  { 0, "take", "socket:I", "U",
    "A socket of the caller's parent is the caller's too (a fork): it is "
    "closed when each has closed it." },
  { 1, "has", "(socket:I,pid:I)", "B",
    "Whether a process has this socket of ours too." },
  { 1, "peers", "socket:I", "L<pid:I>",
    "The processes at the other end of a connection, if it is on this "
    "machine; empty: another machine's. An error if that end has closed." },
  { 0, "nodelay", "(socket:I,on:I)", "U",
    "A TCP socket's small sends go at once (1), for programs that wait for "
    "an answer to each, or (0, a socket's way at first) wait for the bytes "
    "sent before to be acknowledged, to go together." },
  { 1, "interfaces", "U",
    "L<((name:S,card:S,up:B),(mac:S,address:S,netmask:S),(gateway:S,mtu:I,"
    "(rx_bytes:F,rx_packets:F,(tx_bytes:F,tx_packets:F))))>",
    "The network's interfaces: lo, the card as eth0, wg0 when it is up; "
    "each one's card, whether it is up, MAC, address, netmask, gateway, MTU, "
    "and the bytes and packets received and sent since netd started (lo's "
    "not counted: 0)." },
  { 0, "listen_at", "(address:S,port:I)", "I",
    "listen, reached at one of this machine's addresses only (127.0.0.1: "
    "from this machine)." },
  { 0, "udp_bind_at", "(address:S,port:I)", "I",
    "udp_bind, reached at one of this machine's addresses only." },
  { 1, "local", "socket:I", "(address:S,port:I)",
    "This end of a TCP connection, or a UDP socket's: its address (0.0.0.0: "
    "any of ours) and port." },
};

static void describe(int ch) {
  wire_writer w;
  wire_writer_init(&w);
  wire_reply_description(&w, PROTOCOL,
    "The network (TCP/IP over the NE2000 card; netd, in C): addresses, DNS, "
    "TCP connections (also with TLS) and listening sockets, UDP, the "
    "WireGuard interface wg0. Sockets are numbers and belong to the process "
    "that made them.",
    requests, sizeof requests / sizeof requests[0]);
  send_reply(ch, &w);
}

static void handle(int ch, int caller, const char * msg, unsigned int len) {
  wire_reader r;
  char a[256];
  long long kind, x, y;
  const char * data;
  unsigned int n;

  current_caller = caller;
  wire_reader_init(&r, msg, len);
  {
    unsigned int n;
    const char * id = wire_get_string(&r, &n);
    if (!r.error && n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)
        && wire_at_end(&r)) {
      describe(ch);
      return;
    }
    if (r.error || n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) {
      reply_error(ch, "protocol: netd speaks " PROTOCOL);
      return;
    }
  }
#define END() if (!wire_at_end(&r)) { reply_error(ch, "malformed request"); return; }
  kind = wire_get_int(&r);
  switch (kind) {
  case 0: END(); do_config(ch); break;
  case 1: wire_get_cstring(&r, a, sizeof a); x = wire_get_int(&r); END();
    do_ping(ch, a, x); break;
  case 2: wire_get_cstring(&r, a, sizeof a); END(); do_resolve(ch, a); break;
  case 3: wire_get_cstring(&r, a, sizeof a); x = wire_get_int(&r); END();
    do_connect(ch, a, x); break;
  case 4: x = wire_get_int(&r); END(); do_listen(ch, x); break;
  case 5: x = wire_get_int(&r); END(); do_accept(ch, x); break;
  case 6: x = wire_get_int(&r); data = wire_get_string(&r, &n); END();
    do_send(ch, x, data, n); break;
  case 7: x = wire_get_int(&r); y = wire_get_int(&r); END();
    do_recv(ch, x, y); break;
  case 8: x = wire_get_int(&r); END(); do_close(ch, x); break;
  case 9: x = wire_get_int(&r); y = wire_get_int(&r); END();
    do_set_timeout(ch, x, y); break;
  case 10: wire_get_cstring(&r, a, sizeof a); x = wire_get_int(&r); END();
    do_connect_tls(ch, a, x, 0); break;
  case 11: x = wire_get_int(&r); END(); do_udp_bind(ch, "0.0.0.0", x); break;
  case 12: x = wire_get_int(&r); wire_get_cstring(&r, a, sizeof a);
    y = wire_get_int(&r); data = wire_get_string(&r, &n); END();
    do_send_to(ch, x, a, y, data, n); break;
  case 13: x = wire_get_int(&r); y = wire_get_int(&r); END();
    do_recv_from(ch, x, y); break;
  case 14: do_poll(ch, &r); break;
  case 15: END(); do_interface(ch); break;
  case 16: x = wire_get_int(&r); END(); do_shutdown(ch, x); break;
  case 17: wire_get_cstring(&r, a, sizeof a); x = wire_get_int(&r); END();
    do_connect_tls(ch, a, x, 1); break;
  case 18: x = wire_get_int(&r); END(); do_alpn(ch, x); break;
  case 19: data = wire_get_string(&r, &n); END();
    if (!mynos_mayManage(ch)) { reply_error(ch, "denied: the network is an administrator's to change"); break; }
    do_wg_up(ch, data, n); break;
  case 20: END(); do_wg_show(ch); break;
  case 21: END();
    if (!mynos_mayManage(ch)) { reply_error(ch, "denied: the network is an administrator's to change"); break; }
    wg_down(); reply_unit(ch); break;
  case 22: x = wire_get_int(&r); END(); do_take(ch, x); break;
  case 23: x = wire_get_int(&r); y = wire_get_int(&r); END(); do_has(ch, x, y); break;
  case 24: x = wire_get_int(&r); END(); do_peers(ch, x); break;
  case 25: x = wire_get_int(&r); y = wire_get_int(&r); END(); do_nodelay(ch, x, y != 0); break;
  case 26: END(); do_interfaces(ch); break;
  case 29: x = wire_get_int(&r); END(); do_local(ch, x); break;
  case 27: wire_get_cstring(&r, a, sizeof a); x = wire_get_int(&r); END();
    do_listen_at(ch, a, x); break;
  case 28: wire_get_cstring(&r, a, sizeof a); x = wire_get_int(&r); END();
    do_udp_bind(ch, a, x); break;
  default: reply_error(ch, "unknown request"); break;
  }
#undef END
}

/* ---------------------------------------------------------------- the loop */

struct request {
  int ch;
  int caller;                   /* the pid at the other end */
  char * msg;
  unsigned int len;
  u32_t at;                     /* when it came (sys_now) */
  struct request * next;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t wake = PTHREAD_COND_INITIALIZER;
static struct request * queue, ** queue_end = &queue;
static int interrupted = 0;

/* the Wi-Fi's frames came (wifinet.c's thread): as an interrupt */
static void card_wake(void) {
  pthread_mutex_lock(&lock);
  interrupted = 1;
  pthread_cond_signal(&wake);
  pthread_mutex_unlock(&lock);
}

/* the card's interrupts: wake the main loop */
static void * irq_thread(void * arg) {
  int sem = IDX(arg);
  for (;;) {
    if (mynos_P(sem) < 0) return NULL;
    if (card == VIRTIO) vnet_ack();   /* its PCI line, unmasked again */
    else if (card == GENET) genet_ack();   /* (level-triggered too) */
    pthread_mutex_lock(&lock);
    interrupted = 1;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&lock);
  }
  return NULL;
}

/* a card without an interrupt (a Pi 5's GEM, a PC's card, its frames
   polled: 1 ms while they come, then 5 ms): wake the main loop when a
   frame waits */
static void * poll_thread(void * arg) {
  int idle = 0;
  (void)arg;
  for (;;) {
    if (card == PC ? pc->pending() : genet_pending()) {
      idle = 0;
      pthread_mutex_lock(&lock);
      interrupted = 1;
      pthread_cond_signal(&wake);
      pthread_mutex_unlock(&lock);
    } else if (idle < 50)
      idle++;
    mynos_sleep(idle < 50 ? 1000 : 5000);
  }
  return NULL;
}

/* the requests: received here, handled by the main loop */
static void * listener(void * arg) {
  int port = IDX(arg);
  for (;;) {
    mynos_msg_t * m;
    struct request * r;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    /* a client that connects and sends nothing must not stop us */
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    r = malloc(sizeof *r);
    if (r) r->msg = malloc(m->size ? m->size : 1);
    if (r == NULL || r->msg == NULL) {
      free(r);
      mynos_freeMsg(&m);
      mynos_freeChannel(ch);
      continue;
    }
    memcpy(r->msg, m->start, m->size);
    r->len = m->size;
    r->ch = ch;
    r->caller = mynos_channelPeer(ch);
    r->at = sys_now();
    r->next = NULL;
    mynos_freeMsg(&m);
    pthread_mutex_lock(&lock);
    *queue_end = r;
    queue_end = &r->next;
    pthread_cond_signal(&wake);
    pthread_mutex_unlock(&lock);
  }
  return NULL;
}

/* a PC's Wi-Fi: an Intel one (iwmd's, mynos-gx3x.8: the Wireless-AC
   3165), 1; an Atheros AR9003 (athd's, mynos-u03m: the AR9485 and the
   others ath9k's pci.c lists), 2; an Atheros AR5212-family PCI Express
   one (ath5kd's, mynos-4gob: the AR5007EG, 168c:001c, and the AR2417), 3;
   a Ralink RT5390 or RT3290 (rt2860d's, mynos-9a4o: the ASUS X501U's),
   4; a Broadcom BCM4313 (brcmsd's, mynos-6k1h: the Samsung 305U's,
   14e4:4727), 5; its frames over IPC as wifid's on a Pi */
static int pc_wifi_card(void) {
#if defined(__x86_64__) || defined(__i386__)
  int bus, dev, fn;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if ((id & 0xFFFF) == 0x8086 && ((id >> 16) == 0x3165 || (id >> 16) == 0x3166)) return 1;
        if ((id & 0xFFFF) == 0x168C && ((id >> 16) == 0x0030 || (id >> 16) == 0x0032 || (id >> 16) == 0x0033 ||
                                        (id >> 16) == 0x0034 || (id >> 16) == 0x0036 || (id >> 16) == 0x0037)) return 2;
        if ((id & 0xFFFF) == 0x168C && ((id >> 16) == 0x001c || (id >> 16) == 0x001d)) return 3;
        if ((id & 0xFFFF) == 0x1814 && ((id >> 16) == 0x5390 || (id >> 16) == 0x5392 || (id >> 16) == 0x539a ||
                                        (id >> 16) == 0x539b || (id >> 16) == 0x539f || (id >> 16) == 0x5360 ||
                                        (id >> 16) == 0x5362 || (id >> 16) == 0x3290)) return 4;
        if ((id & 0xFFFF) == 0x14E4 && (id >> 16) == 0x4727) return 5;
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;
      }
#endif
  return 0;
}

/* requests wait for an address; those that only ask netd's state
   (Config, Interface, Interfaces, describe) are answered after
   STATE_WAIT without one, with an empty address: a machine with no network
   (the Samsung 305U: its RTL8168 without a cable, its Wi-Fi not driven)
   left them waiting forever, ifconfig and the round's wait with them
   (mynos-1xfw) */
#define STATE_WAIT 30000      /* ms */

static int asks_state(const struct request * q) {
  wire_reader r;
  unsigned int n;
  const char * id;
  long long kind;
  wire_reader_init(&r, q->msg, q->len);
  id = wire_get_string(&r, &n);
  if (r.error) return 0;
  if (n == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, n)) return 1;
  if (n != strlen(PROTOCOL) || memcmp(id, PROTOCOL, n)) return 0;
  kind = wire_get_int(&r);
  return !r.error && (kind == 0 || kind == 15 || kind == 26);
}

/* (with the lock held) the queue's state requests, taken out of it
   once netd has looked for an address for STATE_WAIT (then at once: a
   program polling "is the network up?" is not held 30 s each time), or
   once they waited that long themselves */
static struct request * waited_too_long(void) {
  struct request * out = NULL, ** out_end = &out, ** p = &queue;
  u32_t now = sys_now();
  int late = now - started >= STATE_WAIT;
  queue_end = &queue;
  while (*p) {
    struct request * q = *p;
    if ((late || now - q->at >= STATE_WAIT) && asks_state(q)) {
      *p = q->next;
      q->next = NULL;
      *out_end = q;
      out_end = &q->next;
    } else {
      p = &q->next;
      queue_end = p;
    }
  }
  return out;
}

/* a PC's Ethernet card found and started (pc): 1, or 0 */
static int find_pc_card(void) {
  unsigned int i;
  for (i = 0; i < sizeof pc_cards / sizeof *pc_cards && !pc; i++)
    if (pc_cards[i].init(pc_mac) == 0) pc = &pc_cards[i];
  return pc != NULL;
}

static void take_pc_card(void) {
  card = PC;
  memcpy(mac, pc_mac, 6);
  mynos_log("netd: %s Ethernet (polled), %02x:%02x:%02x:xx:xx:xx\n", pc->what, mac[0], mac[1], mac[2]);
}

int main(void) {
  pthread_t t;
  int port = -1, registered = 0;

  int irq = NE2K_IRQ;
  int pc_wifi = pc_wifi_card();
  /* a Pi with a Wi-Fi, or a PC with an Intel one: the service first. Its card may be known only
     after 5 s (the cable's link) and a minute and a half more (wifid:
     its firmware read from /home/user, late on a Zero 2 W), and
     programs give up after 5 s; requests wait for an address anyway */
  if (((mynos_piDevices() & MYNOS_PI_WIFI) || pc_wifi) && (port = mynos_registryRegister(SERVICE)) >= 0 &&
      pthread_create(&t, NULL, listener, ARG(port)) == 0)
    registered = 1;
  if (vnet_init(mac, &irq) == 0) {
    card = VIRTIO;
    mynos_log("netd: virtio card, IRQ %d, %02x:%02x:%02x:%02x:%02x:%02x\n",
              irq, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  } else if ((genet_ok = genet_init(genet_mac, &genet_irq) == 0) &&
             (genet_link() || !(mynos_piDevices() & MYNOS_PI_WIFI))) {
    card = GENET;
    memcpy(mac, genet_mac, 6);
    irq = genet_irq;
    mynos_log("netd: the Pi's Ethernet, %02x:%02x:%02x:%02x:%02x:%02x\n",
              mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  } else if (find_pc_card() && (!registered || pc->wait_link(4000))) {
    /* a PC's own: taken at once, or, with a Wi-Fi beside it, if its
       link comes in 4 s (autonegotiation: some 3 s) */
    take_pc_card();
  } else if (registered && wifi_init(mac, 90, card_wake) == 0) {
    card = WIFI;                  /* (no cable's link: the Wi-Fi, wifid's; a PC's, iwmd's, athd's, ath5kd's, rt2860d's or brcmsd's) */
    /* (the address by its maker's part only: the drivers' logging rule,
       a hardware round's log goes onto the stick) */
    mynos_log("netd: Wi-Fi (%s), %02x:%02x:%02x:xx:xx:xx\n", pc_wifi == 5 ? "brcmsd" : pc_wifi == 4 ? "rt2860d" : pc_wifi == 3 ? "ath5kd" : pc_wifi == 2 ? "athd" : pc_wifi ? "iwmd" : "wifid",
              mac[0], mac[1], mac[2]);
  } else if (pc) {                /* (a PC's card without a link, and no Wi-Fi after all) */
    take_pc_card();
  } else if (ne2k_init(NE2K_IOBASE, mac) < 0) {
    /* a USB Ethernet adapter (ucdcd, its frames over IPC as wifid's: a
       PC without a card of its own, mynos-gx3x.3): if there is USB (usbd
       starts after netd: a few seconds for it), 20 s for the adapter */
    int i, usb = -1;
    for (i = 0; i < 50 && (usb = mynos_registryLookUp("usb")) < 0; i++) mynos_sleep(100000);
    wifi_services("usbnet", "usbnetrx");
    if (usb < 0 || wifi_init(mac, 20, card_wake) < 0) {
      mynos_log("netd: no network card (virtio, RTL8168, I219, NE2000 at 0x%x, a USB adapter)\n", NE2K_IOBASE);
      return 0;                   /* nothing to serve: not a failure (init) */
    }
    card = WIFI;                  /* (the same link: frames over IPC) */
    usbnet = 1;
    mynos_log("netd: a USB Ethernet adapter (ucdcd), %02x:%02x:%02x:%02x:%02x:%02x\n",
              mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
  } else
    mynos_log("netd: NE2000 at 0x%x, %02x:%02x:%02x:%02x:%02x:%02x\n",
              NE2K_IOBASE, mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

  /* mbedTLS's cryptography (PSA): its random numbers come from the
     kernel's (getrandom) */
  if (psa_crypto_init() != PSA_SUCCESS)
    mynos_log("netd: no cryptography: TLS will fail\n");

  lwip_init();
  netif_add(&netif, IP4_ADDR_ANY4, IP4_ADDR_ANY4, IP4_ADDR_ANY4, NULL,
            netif_setup, ethernet_input);
  netif_set_default(&netif);
  netif_set_status_callback(&netif, status_changed);
  netif_set_up(&netif);
  netif_set_link_up(&netif);
  if (card == PC && !pc->check()) netif_set_link_down(&netif);   /* (DHCP at its link) */
  started = sys_now();
  dhcp_start(&netif);
  pthread_create(&t, NULL, address_reader, NULL);

  if ((card == GENET && irq < 0) || card == PC)
    pthread_create(&t, NULL, poll_thread, NULL);
  else if (card != WIFI) {
    int sem = mynos_driverRegister(card == VIRTIO ? "virtio-net" : card == GENET ? "genet" : "ne2k",
                                   card != NE2K ? (irq | MYNOS_IRQ_PCI) : irq, NULL, NULL);
    if (sem < 0)
      mynos_log("netd: no IRQ %d (%d): polling every %d ms\n", irq, sem, WAKE_MS);
    else {
      mynos_enableIrq(irq);
      pthread_create(&t, NULL, irq_thread, ARG(sem));
    }
  }

  icmp_pcb = raw_new(IP_PROTO_ICMP);
  raw_recv(icmp_pcb, on_icmp, NULL);
  raw_bind(icmp_pcb, IP_ADDR_ANY);

  if (!registered) {
    port = mynos_registryRegister(SERVICE);
    if (port < 0) {
      mynos_log("netd: cannot register (%d)\n", port);
      return 1;
    }
    pthread_create(&t, NULL, listener, ARG(port));
  }

  for (;;) {
    struct request * r = NULL;
    struct timespec until;

    pthread_mutex_lock(&lock);
    if ((queue == NULL || !ready) && !interrupted) {
      clock_gettime(CLOCK_REALTIME, &until);
      until.tv_nsec += poll_wait_ms() * 1000000L;
      if (until.tv_nsec >= 1000000000) { until.tv_sec++; until.tv_nsec -= 1000000000; }
      pthread_cond_timedwait(&wake, &lock, &until);
    }
    if (ready) {                          /* requests wait for an address */
      r = queue;
      queue = NULL;
      queue_end = &queue;
    } else if (queue)
      r = waited_too_long();
    interrupted = 0;
    pthread_mutex_unlock(&lock);

    poll_card();
    wg_poll();                            /* wg0's packets, its timers */
    netif_poll_all();                     /* to our own address, to 127.0.0.1 */
    sys_check_timeouts();
    apply_fixed();
    check_wifi();
    check_cable();
    check_pc();
    check_address();
    wg_boot();
    ping_timeouts();
    socket_timeouts();
    owner_checks();
    while (r) {
      struct request * next = r->next;
      handle(r->ch, r->caller, r->msg, r->len);
      poll_card();
      wg_poll();
      netif_poll_all();
      free(r->msg);
      free(r);
      r = next;
    }
    serve_pollers();
  }
}
