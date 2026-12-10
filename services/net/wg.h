/* WireGuard in netd (wg.c, mynos-o6qh): a second lwIP interface, wg0,
   whose packets travel encrypted in UDP datagrams to its peers. Called by
   netd's one lwIP thread only. */
#ifndef WG_H
#define WG_H

#include <stddef.h>

/* a configuration in wg-quick's format ([Interface], [Peer]): wg0 set up
   anew with it. NULL, or the error (a static text) */
const char * wg_set(const char * text, size_t len);
/* wg0 removed, its keys forgotten */
void wg_down(void);
/* wg0 as `wg show` tells it (malloc'ed; "" when it is down) */
char * wg_show(void);
int wg_is_up(void);                   /* wg0 set up */
/* from netd's loop: the packets received, to lwIP; the timers */
void wg_poll(void);

#endif
