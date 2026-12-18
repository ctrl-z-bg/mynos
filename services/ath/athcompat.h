/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* What Linux's headers give ath9k's (reg.h, ar9003_eeprom.h, ...), for
   athd (mynos-u03m): the kernel's types, __packed, the byte orders. The
   PC and the Pi are little-endian, as the chip and its EEPROM are: their
   conversions are none. */

#ifndef ATHCOMPAT_H
#define ATHCOMPAT_H

#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <stdlib.h>

typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef uint64_t u64;
typedef int8_t s8;
typedef int16_t s16;
typedef int32_t s32;
typedef uint16_t u_int16_t;
typedef uint32_t u_int32_t;
typedef uint16_t __le16;
typedef uint32_t __le32;
typedef uint16_t __be16;
typedef uint32_t __be32;
typedef uint64_t __be64;
typedef uint32_t dma_addr_t;   /* (the AR9003's DMA: 32-bit) */

/* (mac80211's) */
enum rate_info_bw {
  RATE_INFO_BW_20 = 0,
  RATE_INFO_BW_5,
  RATE_INFO_BW_10,
  RATE_INFO_BW_40,
  RATE_INFO_BW_80,
  RATE_INFO_BW_160,
};

#define __packed        __attribute__((__packed__))
#define __aligned(n)    __attribute__((__aligned__(n)))
#define unlikely(x)     (x)
#define WRITE_ONCE(x, v) (*(volatile __typeof__(x) *)&(x) = (v))
#define READ_ONCE(x)     (*(const volatile __typeof__(x) *)&(x))
#define fallthrough      __attribute__((__fallthrough__))
#define BIT(n)          (1UL << (n))
#define ARRAY_SIZE(a)   (sizeof (a) / sizeof (a)[0])
#define container_of(p, type, member) ((type *)((char *)(p) - offsetof(type, member)))

#define cpu_to_le16(x)  ((uint16_t)(x))
#define cpu_to_le32(x)  ((uint32_t)(x))
#define le16_to_cpu(x)  ((uint16_t)(x))
#define le32_to_cpu(x)  ((uint32_t)(x))

static inline u16 get_unaligned_be16(const void * p)
{
  const u8 * b = p;
  return (u16)(b[0] << 8 | b[1]);
}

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

/* the kernel's bit operations on an unsigned long (single-threaded here:
   athd's main thread alone touches the chip) */
#define test_bit(n, p)    ((*(p) >> (n)) & 1UL)
#define set_bit(n, p)     (*(p) |= 1UL << (n))
#define clear_bit(n, p)   (*(p) &= ~(1UL << (n)))
#define assign_bit(n, p, v) ((v) ? set_bit(n, p) : clear_bit(n, p))

#define min(a, b)         ((a) < (b) ? (a) : (b))
#define max(a, b)         ((a) > (b) ? (a) : (b))
#define min_t(t, a, b)    ((t)(a) < (t)(b) ? (t)(a) : (t)(b))
#define max_t(t, a, b)    ((t)(a) > (t)(b) ? (t)(a) : (t)(b))
#define swap(a, b)        do { __typeof__(a) swap_t_ = (a); (a) = (b); (b) = swap_t_; } while (0)

static inline s32 sign_extend32(u32 value, int index)
{
  u8 shift = 31 - index;
  return (s32)(value << shift) >> shift;
}

/* ath9k's build options that the PC's cards need: PCOEM (the AR9462,
   AR9485 and AR9565 tests, AR_SREV_9485 and the like, are 0 without
   it), RFKILL (the EEPROM's rfSilent read) */
#define CONFIG_ATH9K_PCOEM 1
#define CONFIG_ATH9K_RFKILL 1

#endif
