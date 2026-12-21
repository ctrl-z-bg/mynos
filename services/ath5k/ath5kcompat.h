/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  The few definitions of Linux's drivers/net/wireless/ath/ath.h and
  regd.h below (struct ath_common's fields, the CTL values, enum
  ath_bus_type, the crypto capabilities; Linux 7.4-rc7, 93204efc,
  2026-12-17) keep their names and values. Their notice:

  Copyright (c) 2008-2009 Atheros Communications Inc.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
*/

/* What Linux's headers give ath5k's hardware files (attach.c, reset.c,
   phy.c, ...), for ath5kd (mynos-4gob): the kernel's types, its delays,
   its allocations, its bit operations; of mac80211 and nl80211 the
   channel, the rate and the band; of ../ath.h struct ath_common; of
   ../regd.h the CTL values; ath5k's debugging lines (debug.h's, not
   taken: GPL) into /var/hwinfo's file. The PC is little-endian, as the
   chip, its descriptors and its EEPROM are: their conversions are none.
   ath5kd.c has what is declared here. */

#ifndef ATH5KCOMPAT_H
#define ATH5KCOMPAT_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t s8;
typedef int16_t s16;
typedef int32_t s32;
typedef int64_t s64;
typedef unsigned int u_int;
typedef uint16_t u_int16_t;
typedef uint32_t u_int32_t;
typedef uint16_t __le16;
typedef uint32_t __le32;
typedef uint32_t dma_addr_t;    /* (the AR5212's DMA: 32-bit) */

#define __packed        __attribute__((__packed__))
#define __aligned(n)    __attribute__((__aligned__(n)))
#define __iomem
#define __printf(a, b)  __attribute__((format(printf, a, b)))
#define unlikely(x)     (x)
#define likely(x)       (x)
#define fallthrough     __attribute__((__fallthrough__))
#define BIT(n)          (1UL << (n))
#define ARRAY_SIZE(a)   (sizeof (a) / sizeof (a)[0])
#define DIV_ROUND_UP(n, d) (((n) + (d) - 1) / (d))
#define roundup(x, y)   ((((x) + ((y) - 1)) / (y)) * (y))
#define ETH_ALEN        6
#define BUILD_BUG_ON(c) ((void)sizeof(char[1 - 2 * !!(c)]))

#define cpu_to_le16(x)  ((uint16_t)(x))
#define cpu_to_le32(x)  ((uint32_t)(x))
#define le16_to_cpu(x)  ((uint16_t)(x))
#define le32_to_cpu(x)  ((uint32_t)(x))

static inline u16 get_unaligned_le16(const void * p)
{
  const u8 * b = p;
  return (u16)(b[0] | b[1] << 8);
}

static inline u32 get_unaligned_le32(const void * p)
{
  const u8 * b = p;
  return (u32)b[0] | (u32)b[1] << 8 | (u32)b[2] << 16 | (u32)b[3] << 24;
}

#define min(a, b)         ((a) < (b) ? (a) : (b))
#define max(a, b)         ((a) > (b) ? (a) : (b))
#define min_t(t, a, b)    ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b)    ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define clamp(v, lo, hi)  min(max(v, lo), hi)
#define clamp_t(t, v, lo, hi) min_t(t, max_t(t, v, lo), hi)
#define swap(a, b)        do { __typeof__(a) swap_t_ = (a); (a) = (b); (b) = swap_t_; } while (0)

/* the kernel's bitmaps of unsigned longs (single-threaded here: ath5kd's
   main thread alone touches the chip) */
#define BITS_PER_LONG     ((int)(8 * sizeof(long)))
#define DECLARE_BITMAP(name, bits) unsigned long name[((bits) + BITS_PER_LONG - 1) / BITS_PER_LONG]
#define test_bit(n, p)    (((p)[(n) / BITS_PER_LONG] >> ((n) % BITS_PER_LONG)) & 1UL)
#define __set_bit(n, p)   ((p)[(n) / BITS_PER_LONG] |= 1UL << ((n) % BITS_PER_LONG))
#define __clear_bit(n, p) ((p)[(n) / BITS_PER_LONG] &= ~(1UL << ((n) % BITS_PER_LONG)))
#define set_bit(n, p)     __set_bit(n, p)
#define clear_bit(n, p)   __clear_bit(n, p)

static inline int ilog2(u32 v)
{
  int r = -1;
  while (v) { v >>= 1; r++; }
  return r;
}

static inline bool is_power_of_2(unsigned long n)
{
  return n != 0 && (n & (n - 1)) == 0;
}

static inline unsigned long roundup_pow_of_two(unsigned long n)
{
  unsigned long r = 1;
  while (r < n) r <<= 1;
  return r;
}

static inline s32 sign_extend32(u32 value, int index)
{
  u8 shift = 31 - index;
  return (s32)(value << shift) >> shift;
}

#define READ_ONCE(x)      (*(const volatile __typeof__(x) *)&(x))
#define FCS_LEN           4
#define ENOTSUPP          524
#define net_ratelimit()   1
#define local_irq_save(f)    ((void)(f))
#define local_irq_restore(f) ((void)(f))

/* ---- delays, allocations, sorting, warnings (ath5kd.c's) ---- */

void udelay(long us);
void ath5k_usleep(long us);     /* (1 ms or more: asleep; less: a busy wait) */
#define usleep_range(lo, hi) ath5k_usleep(lo)
#define mdelay(ms)        udelay((ms) * 1000L)
#define msleep(ms)        ath5k_usleep((ms) * 1000L)

#define GFP_KERNEL        0
#define GFP_ATOMIC        0
#define kmalloc(n, f)     malloc(n)
#define kzalloc(n, f)     calloc(1, n)
#define kcalloc(n, s, f)  calloc(n, s)
#define kmalloc_objs(t, n) ((t *)malloc(sizeof(t) * (size_t)(n)))
#define kzalloc_objs(t, n) ((t *)calloc((size_t)(n), sizeof(t)))
#define kfree(p)          free(p)

void ath5k_sort(void * base, size_t num, size_t size, int (*cmp)(const void *, const void *));
#define sort(base, num, size, cmp, swp) ath5k_sort(base, num, size, cmp)

void ath5k_warn_at(const char * file, int line);
#define WARN_ON(c)        ({ int warn_c_ = !!(c); if (warn_c_) ath5k_warn_at(__FILE__, __LINE__); warn_c_; })
#define BUG_ON(c)         ((void)WARN_ON(c))

/* ---- the registers ---- */

static inline u32 ioread32(const volatile void * p) { return *(const volatile u32 *)p; }
static inline void iowrite32(u32 v, volatile void * p) { *(volatile u32 *)p = v; }

/* ---- the card on its bus: a PCI Express one (pci.c's, ath5kd.c's) ---- */

struct pci_dev {
  int is_pcie;
};
#define pci_is_pcie(p)    ((p)->is_pcie)

/* ---- nl80211's and mac80211's ---- */

enum nl80211_band {
  NL80211_BAND_2GHZ,
  NL80211_BAND_5GHZ,
  NL80211_BAND_60GHZ,
  NL80211_BAND_6GHZ,
  NL80211_BAND_S1GHZ,
  NL80211_BAND_LC,
  NUM_NL80211_BANDS,
};

enum nl80211_iftype {
  NL80211_IFTYPE_UNSPECIFIED,
  NL80211_IFTYPE_ADHOC,
  NL80211_IFTYPE_STATION,
  NL80211_IFTYPE_AP,
  NL80211_IFTYPE_AP_VLAN,
  NL80211_IFTYPE_WDS,
  NL80211_IFTYPE_MONITOR,
  NL80211_IFTYPE_MESH_POINT,
};

struct ieee80211_channel {
  enum nl80211_band band;
  u32 center_freq;
  u16 hw_value;                 /* (ath5k's: the channel's mode, AR5K_MODE_11G) */
  u32 flags;
  int max_power;
};

enum ieee80211_rate_flags {
  IEEE80211_RATE_SHORT_PREAMBLE = BIT(0),
  IEEE80211_RATE_MANDATORY_A    = BIT(1),
  IEEE80211_RATE_MANDATORY_B    = BIT(2),
  IEEE80211_RATE_MANDATORY_G    = BIT(3),
  IEEE80211_RATE_ERP_G          = BIT(4),
  IEEE80211_RATE_SUPPORTS_5MHZ  = BIT(5),
  IEEE80211_RATE_SUPPORTS_10MHZ = BIT(6),
};

struct ieee80211_rate {
  u32 flags;
  u16 bitrate;                  /* (in 100 kb/s) */
  u16 hw_value, hw_value_short;
};

struct ieee80211_supported_band {
  struct ieee80211_channel * channels;
  struct ieee80211_rate * bitrates;
  enum nl80211_band band;
  int n_channels;
  int n_bitrates;
};

#define IEEE80211_MAX_FRAME_LEN 2352

static inline int ieee80211_frequency_to_channel(int freq)
{
  if (freq == 2484) return 14;
  if (freq < 2484) return (freq - 2407) / 5;
  if (freq >= 4910 && freq <= 4980) return (freq - 4000) / 5;
  return (freq - 5000) / 5;
}

static inline void eth_broadcast_addr(u8 * a)
{
  memset(a, 0xff, ETH_ALEN);
}

/* (mac80211's ieee80211_generic_frame_duration: ath5kd.c's, the
   standard's formulas: 802.11-2012 17.3.4 and 18.4.3) */
struct ath5k_hw;
u16 ath5k_generic_frame_duration(struct ath5k_hw *ah, enum nl80211_band band, int len,
                                 const struct ieee80211_rate *rate);

/* ---- ../ath.h's and ../regd.h's ---- */

enum ath_bus_type {
  ATH_PCI,
  ATH_AHB,
  ATH_USB,
};

#define ATH_CRYPT_CAP_CIPHER_AESCCM  BIT(0)
#define ATH_CRYPT_CAP_MIC_COMBINED   BIT(1)

struct ath_regulatory {
  char alpha2[2];
  u16 country_code;
  u16 max_power_level;
  u16 current_rd;
  int16_t power_limit;
};

struct ath_bus_ops;

struct ath_common {
  void *ah;
  void *priv;
  const struct ath_bus_ops *bus_ops;
  int debug_mask;
  u16 cachelsz;
  u16 curaid;
  u8 macaddr[ETH_ALEN];
  u8 curbssid[ETH_ALEN];
  u8 bssidmask[ETH_ALEN];
  u32 rx_bufsize;
  u32 keymax;
  int clockrate;
  struct ath_regulatory regulatory;
  u32 crypt_caps;
};

enum CountryCode { CTRY_DEFAULT = 0 };

enum ctl_group {
  CTL_FCC = 0x10,
  CTL_MKK = 0x40,
  CTL_ETSI = 0x30,
};
#define NO_CTL 0xff
#define SD_NO_CTL 0xE0

u32 ath_regd_get_band_ctl(struct ath_regulatory *reg, enum nl80211_band band);
#define ath_is_49ghz_allowed(rd) false   /* (5 GHz: not used) */

/* (../hw.c's: the BSSID mask, ath5kd.c's) */
void ath_hw_setbssidmask(struct ath_common *common);

/* ---- ath5k's printing (ath5k.h's ATH5K_*) and debugging (debug.h's) ---- */

enum ath5k_debug_level {
  ATH5K_DEBUG_RESET     = 0x00000001,
  ATH5K_DEBUG_INTR      = 0x00000002,
  ATH5K_DEBUG_MODE      = 0x00000004,
  ATH5K_DEBUG_XMIT      = 0x00000008,
  ATH5K_DEBUG_BEACON    = 0x00000010,
  ATH5K_DEBUG_CALIBRATE = 0x00000020,
  ATH5K_DEBUG_TXPOWER   = 0x00000040,
  ATH5K_DEBUG_LED       = 0x00000080,
  ATH5K_DEBUG_DUMPBANDS = 0x00000400,
  ATH5K_DEBUG_DMA       = 0x00000800,
  ATH5K_DEBUG_ANI       = 0x00002000,
  ATH5K_DEBUG_DESC      = 0x00004000,
  ATH5K_DEBUG_ANY       = 0xffffffff
};

void ath5k_printk(int to_log, const char * fmt, ...) __printf(2, 3);
#define ATH5K_PRINTF(fmt, ...)          ath5k_printk(1, "%s: " fmt, __func__, ##__VA_ARGS__)
#define ATH5K_INFO(ah, fmt, ...)        ath5k_printk(1, fmt, ##__VA_ARGS__)
#define ATH5K_WARN(ah, fmt, ...)        ath5k_printk(1, "warning: " fmt, ##__VA_ARGS__)
#define ATH5K_ERR(ah, fmt, ...)         ath5k_printk(1, "error: " fmt, ##__VA_ARGS__)
#define ATH5K_DBG(ah, level, fmt, ...)  ath5k_printk(0, fmt, ##__VA_ARGS__)
#define ATH5K_DBG_UNLIMIT(ah, level, fmt, ...) ath5k_printk(0, fmt, ##__VA_ARGS__)

#endif
