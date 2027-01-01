/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A PC's Intel Ethernet, the chipset's I219 and the 82574L (e1000e.c):
   the same calls as the RTL8168's (rtl8168.h). Polled: no interrupt. */

#ifndef __E1000E_H__
#define __E1000E_H__

int e1k_init(unsigned char mac[6]);
int e1k_wait_link(int ms);
int e1k_check(void);
int e1k_send(const void * frame, unsigned int len);
int e1k_recv(void * buf);
int e1k_pending(void);

#endif
