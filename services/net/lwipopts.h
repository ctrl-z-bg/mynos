/* lwIP's configuration for netd: one thread calls lwIP (NO_SYS, the raw
   API); TCP, UDP (for DNS and DHCP), ICMP, raw sockets for ping. */
#ifndef __LWIPOPTS_H__
#define __LWIPOPTS_H__

#define NO_SYS                  1
#define LWIP_SOCKET             0
#define LWIP_NETCONN            0
#define SYS_LIGHTWEIGHT_PROT    0

#define LWIP_IPV4               1
#define LWIP_IPV6               0
#define LWIP_ARP                1
#define LWIP_ETHERNET           1
#define LWIP_ICMP               1
#define LWIP_RAW                1
#define LWIP_UDP                1
#define LWIP_TCP                1
#define LWIP_DHCP               1
#define LWIP_DHCP_DOES_ACD_CHECK 0
#define LWIP_DNS                1
/* DNS: names asked for at once. The defaults (4 in all) refused the
   fifth request for a name still being resolved ("cannot resolve"):
   a browser asks for one host's images all together. 16 names, 64
   requests; their queries share at most 4 UDP ports */
#define DNS_TABLE_SIZE          16
#define DNS_MAX_REQUESTS        64
#define DNS_MAX_SOURCE_PORTS    4
/* the hosts file's names (netd: /etc/hosts), answered before DNS */
#define DNS_LOCAL_HOSTLIST      1
#define DNS_LOCAL_HOSTLIST_IS_DYNAMIC 1
#define MEMP_NUM_LOCALHOSTLIST  64
#define LWIP_NETIF_STATUS_CALLBACK 1

/* memory: lwIP's heap from malloc, its pools static */
#define MEM_LIBC_MALLOC         1
#define MEM_ALIGNMENT           4
#define MEM_SIZE                (64 * 1024)
#define MEMP_NUM_PBUF           128
#define MEMP_NUM_RAW_PCB        4
/* (DNS, DHCP, and rtcd's calls: a socket a peer connection that gathers;
   wg0's one;
   8 ran out on a page of WebRTC's tests) */
#define MEMP_NUM_UDP_PCB        32
/* a browser's: a page reaches some 20 to 60 servers, a connection each
   (HTTP/2: one per server; HTTP/1.1: up to 6), browsers some 256 in all;
   a pcb some 200 bytes, a TLS connection's buffers malloc'ed (~35 KB) */
#define MEMP_NUM_TCP_PCB        128
/* a TLS connection takes two altcp pcbs (TLS over TCP): with the
   default (as many as TCP pcbs) the 17th TLS connection failed, "out of
   memory" */
#define MEMP_NUM_ALTCP_PCB      (2 * MEMP_NUM_TCP_PCB)
#define MEMP_NUM_TCP_PCB_LISTEN 8
#define MEMP_NUM_TCP_SEG        1024
/* (the cards' frames: a 256 KB window's worth and more) */
#define PBUF_POOL_SIZE          512

/* the windows: a connection moves at most a window a round trip. 64 KB
   (the most without window scaling) held the Pi 500's Wi-Fi to 2.7 MB/s
   in, 4.4 out: under load its round trip is 18 to 33 ms, not the 6 ms
   idle (2026-12-24; the ASUS's 16 Mb/s, mynos-thk3). With window scaling
   (RFC 7323, a shift of 2), 256 KB in, 128 KB out; a peer without it
   gets 64 KB as before. (A socket's unread data: chains of 64 KB at
   most, netd.c's rx_more) */
#define LWIP_WND_SCALE          1
#define TCP_RCV_SCALE           2
#define TCP_MSS                 1460
#define TCP_WND                 (176 * TCP_MSS)
#define TCP_SND_BUF             (88 * TCP_MSS)
/* (writable again with a quarter of it free: lwIP's default, half, is
   past its 16-bit check) */
#define TCP_SNDLOWAT            (22 * TCP_MSS)
#define TCP_SND_QUEUELEN        (4 * TCP_SND_BUF / TCP_MSS)
#define TCP_LISTEN_BACKLOG      1
/* a listening socket's SOF_REUSEADDR (netd's do_listen, mynos-sybv) */
#define SO_REUSE                1

/* TLS: altcp (TCP, or TLS over TCP) with mbedTLS; mbedTLS's memory from
   malloc */
#define LWIP_ALTCP              1
#define LWIP_ALTCP_TLS          1
#define LWIP_ALTCP_TLS_MBEDTLS  1
#define ALTCP_MBEDTLS_AUTHMODE  MBEDTLS_SSL_VERIFY_REQUIRED

/* packets to the card's own address go back in through a queue, which
   the main loop empties (netif_poll_all): a program can reach a server of
   its own machine (httpd) by its address; and by 127.0.0.1, lwIP's
   loopback interface (lo) */
#define LWIP_NETIF_LOOPBACK     1
#define LWIP_HAVE_LOOPIF        1

/* WireGuard's wg0 (wg.c): the addresses its peers own are routed to it,
   whatever wg0's own network (a peer's AllowedIPs) */
#define LWIP_HOOK_FILENAME      "wg_hook.h"
#define LWIP_HOOK_IP4_ROUTE_SRC(src, dest) wg_route(src, dest)

#define LWIP_STATS              0
#define LWIP_DEBUG              0
#define LWIP_CHECKSUM_CTRL_PER_NETIF 0

#endif
