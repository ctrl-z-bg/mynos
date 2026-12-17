/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A Raspberry Pi 4's Ethernet, GENET (genet.c), with the same calls as
   the NE2000's (ne2k.h): netd uses whichever card it finds. On a Pi 5
   the same calls drive the RP1's Cadence GEM (gem.c). */

#ifndef __GENET_H__
#define __GENET_H__

/* start the GENET and its PHY: 0, its MAC address and its interrupt
   line; -1 if there is none */
int genet_init(unsigned char mac[6], int * irq);

/* whether its link was up when it started (a cable to something) */
int genet_link(void);

/* the link asked of the PHY now (a cable plugged in later): 1 up, 0 not */
int genet_check_link(void);

/* send a frame: 0, or -1 */
int genet_send(const void * frame, unsigned int len);

/* a received frame copied into buf (NE2K_BUFSIZE bytes): its length; 0
   if none is waiting, -1 for a frame dropped */
int genet_recv(void * buf);

/* the GENET interrupted: acknowledged, its line unmasked again */
void genet_ack(void);

/* without an interrupt (*irq -1: a Pi 5's GEM): whether a received frame
   waits, for netd's poller */
int genet_pending(void);

/* the RP1's GEM (gem.c): the same calls, a Pi 5's */
int gem_init(unsigned char mac[6], int * irq);
int gem_link(void);
int gem_check_link(void);
int gem_send(const void * frame, unsigned int len);
int gem_recv(void * buf);
int gem_pending(void);

#endif
