/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A Raspberry Pi's Wi-Fi as netd's card (wifinet.c): wifid's frames over
   IPC (wifi/1), with the same calls as the other cards'. */

#ifndef __WIFINET_H__
#define __WIFINET_H__

/* the services to use: wifid's ("wifi", "wifirx"), the default, or a USB
   Ethernet adapter's (ucdcd: "usbnet", "usbnetrx"), the same protocol */
void wifi_services(const char * service, const char * rx);

/* wifid found (waited for up to wait_s seconds), its MAC address; wake
   is called (from another thread) when frames have come: 0, or -1 */
int wifi_init(unsigned char mac[6], int wait_s, void (*wake)(void));

/* send a frame: 0, or -1 */
int wifi_send(const void * frame, unsigned int len);

/* a received frame copied into buf (NE2K_BUFSIZE bytes): its length; 0
   if none is waiting */
int wifi_recv(void * buf);

/* the Wi-Fi's link as wifid said it last (asked every second): 1
   connected, 0 not, -1 not known yet; *network counts the connections
   (a new one, or to another network: a new number) */
int wifi_link(int * network);

#endif
