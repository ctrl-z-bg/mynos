/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* What OpenBSD's headers give if_iwmreg.h (iwmreg.h), for iwmd
   (mynos-gx3x.8). x86 is little-endian, as the chip is: its conversions
   are none. */

#ifndef IWMCOMPAT_H
#define IWMCOMPAT_H

#include <stdint.h>
#include <stddef.h>

#define __packed        __attribute__((__packed__))
#ifndef htole16
#define htole16(x)      ((uint16_t)(x))
#endif
#ifndef htole32
#define htole32(x)      ((uint32_t)(x))
#endif
#ifndef htole64
#define htole64(x)      ((uint64_t)(x))
#endif
#ifndef le16toh
#define le16toh(x)      ((uint16_t)(x))
#endif
#ifndef le32toh
#define le32toh(x)      ((uint32_t)(x))
#endif
#ifndef le64toh
#define le64toh(x)      ((uint64_t)(x))
#endif
#define ETHER_ADDR_LEN  6
#define IEEE80211_NWID_LEN 32
#define nitems(a)       (sizeof (a) / sizeof (a)[0])
#define le32_to_cpup(p) (*(const uint32_t *)(p))

typedef uint64_t bus_addr_t;

/* an 802.11 frame's header (its three addresses: data and management
   frames to and from an access point) */
struct ieee80211_frame {
  uint8_t i_fc[2];
  uint8_t i_dur[2];
  uint8_t i_addr1[6];
  uint8_t i_addr2[6];
  uint8_t i_addr3[6];
  uint8_t i_seq[2];
} __packed;

#endif
