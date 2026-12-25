/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * mynos_usb.h: the ring of a usb/1 stream (services/usb/usbd.c,
 * doc/decisions/usb.md, choice 4): an isochronous endpoint's bytes, shared
 * by usbd and a class driver. A shared message: this header, then size
 * bytes. An IN endpoint's: usbd writes at `written`, the class driver
 * reads at `read`. Both count bytes since the start, modulo 2^32, so size
 * is a power of 2; each side reads the other's counter with acquire and
 * writes its own with release.
 *
 * An OUT endpoint's (a speaker's): the class driver writes each packet so
 * (framed, below), usbd reads them. If the device has a feedback endpoint
 * (an asynchronous one: its own clock), usbd reads it too and puts its
 * last value in the header: the frames a millisecond (full speed: 10.14
 * fixed point, 3 bytes) or a microframe (high speed: 16.16, 4 bytes; some
 * devices send it a millisecond's) the device plays, which the driver
 * then sends, so that neither side runs dry nor over.
 *
 * A framed stream's (usb/1's stream with packet -1: a camera's, whose
 * packets each begin with a header of their own): each packet is a
 * 4-byte header, little-endian, its length in the low 16 bits and
 * MYNOS_USB_PACKET_LOST for a packet lost (no bytes then), then its
 * bytes; put whole or not at all.
 */

#ifndef MYNOS_USB_H
#define MYNOS_USB_H

#define MYNOS_USB_RING_HEADER 64
#define MYNOS_USB_PACKET_LOST 0x80000000u

struct mynos_usb_ring_header {
  unsigned int written;          /* bytes put in, mod 2^32 */
  unsigned int size;             /* the ring's bytes, a power of 2 */
  unsigned int packets;          /* packets that came */
  unsigned int lost;             /* packets lost or failed: silence in their place */
  unsigned int dropped;          /* bytes that found the ring full */
  unsigned int ended;            /* 1: the stream is over (stopped, or unplugged) */
  unsigned int feedback;         /* an OUT stream's: its feedback endpoint's last value,
                                    as the device sent it (little-endian, 3 or 4 bytes) */
  unsigned int feedback_info;    /* its bytes (bits 0-3), and how many came (8-31) */
  unsigned int read;             /* bytes taken, mod 2^32 */
  unsigned int ahead_ms;         /* an OUT stream's: milliseconds of packets usbd keeps
                                    queued to its controller, 0 for its own (24); fewer
                                    for low latency (soundd's duplex stream), 2 at least */
  unsigned int pad1[6];
};

#endif
