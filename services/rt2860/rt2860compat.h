/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* What OpenBSD's rt2860reg.h takes from OpenBSD's headers, for rt2860d */

#ifndef __RT2860COMPAT_H__
#define __RT2860COMPAT_H__

#include <stdint.h>

#define __packed __attribute__((packed))

/* (net80211's: the PHY of a rate in rt2860_rates) */
enum ieee80211_phytype {
  IEEE80211_T_DS,
  IEEE80211_T_OFDM
};

#define nitems(a) ((int)(sizeof(a) / sizeof((a)[0])))

#endif
