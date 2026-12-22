/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A PC's Realtek RTL8111/8168 Gigabit Ethernet (rtl8168.c; the RTL810x,
   10ec:8136, through the same calls), with the same calls as the
   NE2000's (ne2k.h): netd uses whichever card it finds. Polled: no
   interrupt. */

#ifndef __RTL8168_H__
#define __RTL8168_H__

/* find and start the card and its PHY (autonegotiation begun, not
   waited for): 0 and its MAC address; -1 if there is none */
int rtl_init(unsigned char mac[6]);

/* whether its link is up, waiting at most ms for it (0: as it is) */
int rtl_wait_link(int ms);

/* every half second or so, from netd's main loop: the link followed
   (its speed told to the MAC), the chip's state checked (a transmit
   that does not end: the chip started again), the counters kept. The
   link: 1 up, 0 down */
int rtl_check(void);

/* send a frame: 0, or -1 */
int rtl_send(const void * frame, unsigned int len);

/* a received frame copied into buf (NE2K_BUFSIZE bytes): its length; 0
   if none is waiting, -1 for a frame dropped (call again) */
int rtl_recv(void * buf);

/* whether a received frame waits (netd's poller) */
int rtl_pending(void);

#endif
