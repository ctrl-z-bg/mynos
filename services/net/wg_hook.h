/* lwIP's hooks (lwipopts.h: LWIP_HOOK_FILENAME): the route to wg0 of
   the addresses its peers own (their AllowedIPs, wg.c). Included by lwIP's
   sources, after their own headers. */
#ifndef WG_HOOK_H
#define WG_HOOK_H

struct netif;
struct ip4_addr;
struct netif * wg_route(const struct ip4_addr * src, const struct ip4_addr * dest);

#endif
