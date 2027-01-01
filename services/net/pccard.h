/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A PC's Ethernet card of its own, polled: what netd asks of its driver
   (rtl8168.c, e1000e.c; rtl8168.h says each call). netd takes the first
   that is there. */

#ifndef __PCCARD_H__
#define __PCCARD_H__

struct pc_card {
  const char * name;                            /* net/1's interface */
  const char * what;                            /* for the log */
  int (*init)(unsigned char mac[6]);
  int (*wait_link)(int ms);
  int (*check)(void);
  int (*send)(const void * frame, unsigned int len);
  int (*recv)(void * buf);
  int (*pending)(void);
};

#endif
