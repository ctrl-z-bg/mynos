/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  Ported from Linux's drivers/net/wireless/ath/ath5k (Linux 7.4-rc7,
  commit 93204efc, 2026-12-17, as athd's ath9k): pci.c's probe and its
  EEPROM reads, base.c's rates, bands, receive and transmit buffers and
  reset, rfkill.c's switch here; attach.c, reset.c, phy.c, eeprom.c,
  initvals.c, pcu.c, qcu.c, dma.c, desc.c, gpio.c and caps.c in files of
  their own; their names (ath5k_*) kept where the code is theirs. Their
  notices follow.

  pci.c:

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

  base.c (and rfkill.c, Copyright (c) 2009 Tobias Doerffel, and led.c,
  Copyright (c) 2009 Bob Copeland, under the same terms):

  Copyright (c) 2002-2005 Sam Leffler, Errno Consulting
  Copyright (c) 2004-2005 Atheros Communications, Inc.
  Copyright (c) 2006 Devicescape Software, Inc.
  Copyright (c) 2007 Jiri Slaby <jirislaby@gmail.com>
  Copyright (c) 2007 Luis R. Rodriguez <mcgrof@winlab.rutgers.edu>

  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:
  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer,
     without modification.
  2. Redistributions in binary form must reproduce at minimum a disclaimer
     similar to the "NO WARRANTY" disclaimer below ("Disclaimer") and any
     redistribution must be conditioned upon including a substantially
     similar Disclaimer requirement for further binary redistribution.
  3. Neither the names of the above-listed copyright holders nor the names
     of any contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  Alternatively, this software may be distributed under the terms of the
  GNU General Public License ("GPL") version 2 as published by the Free
  Software Foundation.

  NO WARRANTY
  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  ``AS IS'' AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF NONINFRINGEMENT, MERCHANTIBILITY
  AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL
  THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE LIABLE FOR SPECIAL, EXEMPLARY,
  OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
  SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
  INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER
  IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
  ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF
  THE POSSIBILITY OF SUCH DAMAGES.
*/

/*
 * ath5kd: a PC's older Atheros Wi-Fi, the AR5212 family as Linux's
 * ath5k drives it; first the AR5007EG (AR2425 "Swan", its single-chip
 * RF2425 radio; 168c:001c), the Acer Aspire One ZG5's (subsystem
 * 105b:e008). The AR2417 (168c:001d), the same radio, is taken too,
 * untried; ath5k's other cards (their radios' values left out) are said
 * and left. A soft MAC without firmware: the host programs the MAC, the
 * baseband and the radio through the registers of BAR0. Polled: no
 * interrupt (INTx off, the chip's mask empty), as athd.
 *
 * The stages of mynos-4gob:
 *   1. the card on PCI: brought to D0, ASPM's L0s off (pci.c's
 *      pci_disable_link_state), its memory and bus mastering on, its
 *      bridges' too (pci_enable_bridge), BAR0 mapped; ath5k_hw_init:
 *      the MAC's revision (AR5K_SREV), the chip woken and reset
 *      (ath5k_hw_nic_wakeup), the PHY's and the radio's revisions, the
 *      power-on self test, the EEPROM (version 5: the
 *      MAC address, the modes, the regulatory domain, the calibration
 *      and power data), the PCI Express SERDES, the capabilities;
 *   2. the radio on 2.4 GHz: ath5k_hw_reset onto a channel (the
 *      AR5212's and the RF2425's initial values, the RF buffer, the
 *      PHY, the TX power from the EEPROM within 20 dBm, the noise floor
 *      and the I/Q calibrations), the receive side (base.c's chain of
 *      legacy descriptors, the last linked to itself, their status
 *      polled), a passive scan of channels 1 to 13, 200 ms each; wifi/1
 *      served (wifi, wifirx, wifictl: wifi scan, the Wi-Fi window);
 *   3. transmitting: one data queue (QCU/DCU, best effort), its
 *      descriptors chained as base.c chains them, their status polled,
 *      legacy rates (management at the network's lowest basic one, data
 *      from 24 Mb/s, stepped down after failures and up after
 *      successes; two lower rates as the multi-rate retries); joining
 *      as athd does: a probe request, open authentication, association
 *      (with the RSN element), WPA2-PSK's 4-way handshake
 *      (../wifi/wpa.c), CCMP on the host (../iwm/ccmp.c; the chip's key
 *      cache cleared and left empty); netd's frames over wifi/1,
 *      /etc/secrets/wifi.env's network joined at boot; the link watched
 *      (its beacons, deauthentication), the PHY calibrated every 10 s
 *      (base.c's short and full calibrations); left with the chip on
 *      hold.
 * The Wi-Fi LED where led.c knows the board (the Aspire One's: GPIO 3,
 * lit at 0), lit while the Wi-Fi is on and its switch lets it.
 * Each step logged ("ath5kd: "), and into
 * /var/hwinfo/<processor>/ath5k.txt with the EEPROM's details, Linux's
 * debugging lines and the registers after a reset. Neither other
 * people's networks' names and addresses nor the card's own address are
 * logged: the networks by channel, signal and security, the card by its
 * maker's part (OUI). Without such a card it ends at once (no device).
 * Next: ANI (ani.c), the chip's key cache, power save.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <errno.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include <mynos_wire.h>
#include "ath5k.h"
#include "reg.h"
#include "wpa.h"
#include "ccmp.h"

/* ---- the log ---- */

static FILE * trace;

static void say_line(int to_log, const char * fmt, va_list ap)
{
  char line[256];
  int n;
  vsnprintf(line, sizeof line, fmt, ap);
  n = (int)strlen(line);
  while (n > 0 && line[n - 1] == '\n') line[--n] = 0;
  if (to_log) mynos_log("ath5kd: %s\n", line);
  if (trace) { fprintf(trace, "%s\n", line); fflush(trace); }
}

static void say(const char * fmt, ...) __printf(1, 2);
static void note(const char * fmt, ...) __printf(1, 2);

static void say(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(1, fmt, ap);
  va_end(ap);
}

/* a line for the /var/hwinfo file only (the EEPROM's details, Linux's
   debugging lines) */
static void note(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(0, fmt, ap);
  va_end(ap);
}

/* ath5k's ATH5K_ERR, ATH5K_INFO (to the log) and ATH5K_DBG (the file) */
void ath5k_printk(int to_log, const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(to_log, fmt, ap);
  va_end(ap);
}

void ath5k_warn_at(const char * file, int line)
{
  say("warning: %s, line %d (Linux's WARN_ON)", file, line);
}

/* an address as logged: its maker's part (the OUI), the rest hidden */
static const char * masked(const u8 * a)
{
  static char s[4][24];
  static int k;
  k = (k + 1) % 4;
  snprintf(s[k], sizeof s[k], "%02x:%02x:%02x:xx:xx:xx", a[0], a[1], a[2]);
  return s[k];
}

/* ---- time ---- */

static long long now_us(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

void udelay(long us)
{
  long long end = now_us() + us;
  while (now_us() < end) ;
}

void ath5k_usleep(long us)
{
  if (us >= 1000) mynos_sleep((unsigned long)us);
  else udelay(us);
}

/* ---- what Linux's other parts gave ath5k ---- */

void ath5k_sort(void * base, size_t num, size_t size, int (*cmp)(const void *, const void *))
{
  qsort(base, num, size, cmp);
}

/* ../hw.c's: the BSSID mask (AR_BSSMSKL, AR_BSSMSKU: the AR5212's
   AR5K_BSS_IDM0 and 1) */
void ath_hw_setbssidmask(struct ath_common *common)
{
  struct ath5k_hw *ah = common->ah;
  ath5k_hw_reg_write(ah, get_unaligned_le32(common->bssidmask), AR_BSSMSKL);
  ath5k_hw_reg_write(ah, get_unaligned_le16(common->bssidmask + 4), AR_BSSMSKU);
}

/* ../regd.c's ath_regd_get_band_ctl, from the EEPROM's regulatory domain
   alone (no country, no regulatory database): the FCC's, ETSI's or
   MKK's limits; a world SKU's (0x6x) or a country's none, as Linux has
   it for a world roaming SKU: the power then within 20 dBm and the
   EEPROM's targets */
u32 ath_regd_get_band_ctl(struct ath_regulatory *reg, enum nl80211_band band)
{
  u16 rd = reg->current_rd;
  (void)band;
  if (rd & 0x8000) return SD_NO_CTL;
  switch (rd & 0xF0) {
  case 0x00: case 0x10: case 0x20: return CTL_FCC;
  case 0x30: case 0x50: return CTL_ETSI;
  case 0x40: return CTL_MKK;
  default: return SD_NO_CTL;
  }
}

/* mac80211's ieee80211_generic_frame_duration (a long preamble): the
   time to send len bytes (and the FCS) at the rate, SIFS included, as
   802.11 has it: OFDM (18.4.3; in 2.4 GHz, ERP-OFDM, its signal
   extension of 6 us after a SIFS of 10) a preamble of 16 us, the
   SIGNAL's 4, then 4 us symbols of 4 bits per 100 kb/s with 16 service
   and 6 tail bits; DSSS and CCK (17.3.4) a long preamble and PLCP header
   of 192 us then the bits at the rate */
u16 ath5k_generic_frame_duration(struct ath5k_hw *ah, enum nl80211_band band, int len,
                                 const struct ieee80211_rate *rate)
{
  int r = rate->bitrate, bits = 8 * (len + FCS_LEN);
  int cck = band == NL80211_BAND_2GHZ && (r == 10 || r == 20 || r == 55 || r == 110);
  (void)ah;
  if (r <= 0) return 0;
  if (!cck)
    return (u16)(16 + 16 + 4 + 4 * DIV_ROUND_UP(16 + bits + 6, r * 4 / 10));
  return (u16)(10 + 192 + DIV_ROUND_UP(bits * 10, r));
}

/* ---- the card on PCI ---- */

static struct ath5k_hw hw;
static struct pci_dev pdev;
static int pci_bus, pci_dev, pci_fn;
static u16 pci_subvendor, pci_subdevice;

/* pci.c's IDs that ath5kd takes: the PCI Express cards of the RF2425
   (and AR5424: its radio's values are not here, it is said and left) */
static const struct {
  u16 devid;
  const char * name;
} ath5k_pci_ids[] = {
  { 0x001c, "AR5424/AR2425 (AR5007EG, PCI Express)" },
  { 0x001d, "AR2417 (Nala)" },
};

static const char * card_name;

static int find_card(void)
{
  int bus, dev, fn;
  unsigned int k;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if ((id & 0xFFFF) == 0x168C)
          for (k = 0; k < ARRAY_SIZE(ath5k_pci_ids); k++)
            if ((id >> 16) == ath5k_pci_ids[k].devid) {
              pci_bus = bus; pci_dev = dev; pci_fn = fn;
              hw.devid = (u16)(id >> 16);
              card_name = ath5k_pci_ids[k].name;
              return 0;
            }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* (one function) */
      }
  return -1;
}

/* the offset of capability id in a function's configuration space, or 0 */
static int pci_cap_of(int b, int d, int f, int id)
{
  int p, n = 0;
  if (!(pci_read32(b, d, f, 4) & (1u << 20))) return 0;   /* (no capabilities) */
  p = pci_read32(b, d, f, 0x34) & 0xFC;
  while (p && n++ < 48) {
    unsigned int v = pci_read32(b, d, f, p);
    if ((int)(v & 0xFF) == id) return p;
    p = (v >> 8) & 0xFC;
  }
  return 0;
}

/* the bridge above bus sec (its secondary bus), or -1 */
static int find_bridge_of(int sec, int * bb, int * bd, int * bf)
{
  int bus, dev, fn;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if (((pci_read32(bus, dev, fn, 12) >> 16) & 0x7F) == 1 &&
            (int)((pci_read32(bus, dev, fn, 0x18) >> 8) & 0xFF) == sec) {
          *bb = bus; *bd = dev; *bf = fn;
          return 0;
        }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;
      }
  return -1;
}

static int find_bridge(int * bb, int * bd, int * bf)
{
  return find_bridge_of(pci_bus, bb, bd, bf);
}

/* pci.c's pci_enable_device and pci_set_master enable the bridges
   above the card too (pci_enable_bridge: memory and bus mastering on
   each, up to the root): without a bridge's bus mastering the card's
   DMA does not reach memory. Each said with its status */
static void enable_bridges(void)
{
  int sec = pci_bus, bb, bd, bf, n = 0;
  while (sec != 0 && n++ < 8 && find_bridge_of(sec, &bb, &bd, &bf) == 0) {
    unsigned int c = pci_read32(bb, bd, bf, 4), sst = pci_read32(bb, bd, bf, 0x1C) >> 16;
    if ((c & 0x6) != 0x6) pci_write16(bb, bd, bf, 4, (c & 0xFFFF) | 0x6);
    say("PCI: bridge %02x:%02x.%x above bus %02x: command %04x -> %04x, status %04x, secondary status %04x",
        bb, bd, bf, sec, c & 0xFFFF, pci_read32(bb, bd, bf, 4) & 0xFFFF, c >> 16, sst);
    sec = bb;
  }
}

/* the card's and its bridge's error bits (PCI status: master and target
   aborts; PCI Express Device Status: unsupported requests), as they are
   at a step */
static void pci_diag(const char * when)
{
  int e = pci_cap_of(pci_bus, pci_dev, pci_fn, 0x10), bb, bd, bf, be = 0, br = find_bridge(&bb, &bd, &bf) == 0;
  if (br) be = pci_cap_of(bb, bd, bf, 0x10);
  say("PCI %s: card command %04x status %04x, PCIe device status %04x; bridge command %04x status %04x, secondary status %04x, PCIe device status %04x",
      when, pci_read32(pci_bus, pci_dev, pci_fn, 4) & 0xFFFF, pci_read32(pci_bus, pci_dev, pci_fn, 4) >> 16,
      e ? pci_read32(pci_bus, pci_dev, pci_fn, e + 8) >> 16 : 0, br ? pci_read32(bb, bd, bf, 4) & 0xFFFF : 0,
      br ? pci_read32(bb, bd, bf, 4) >> 16 : 0, br ? pci_read32(bb, bd, bf, 0x1C) >> 16 : 0,
      be ? pci_read32(bb, bd, bf, be + 8) >> 16 : 0);
}

/* pci_disable_link_state(pdev, PCIE_LINK_STATE_L0S), as pci.c asks it
   for every ath5k card: L0s off in the Link Control of the card and of
   its bridge (the ASPM field's bit 0), L1 left as the firmware set it */
static void aspm_l0s_off(void)
{
  int e = pci_cap_of(pci_bus, pci_dev, pci_fn, 0x10), bb, bd, bf, be = 0;
  unsigned int v, w = 0;
  if (!e) { say("PCI: no PCI Express capability: taken as a PCI card"); return; }
  pdev.is_pcie = 1;
  if (find_bridge(&bb, &bd, &bf) == 0) be = pci_cap_of(bb, bd, bf, 0x10);
  v = pci_read32(pci_bus, pci_dev, pci_fn, e + 0x10);
  if (be) w = pci_read32(bb, bd, bf, be + 0x10);
  if (v & 1) pci_write16(pci_bus, pci_dev, pci_fn, e + 0x10, (v & 0xFFFF) & ~1u);
  if (be && (w & 1)) pci_write16(bb, bd, bf, be + 0x10, (w & 0xFFFF) & ~1u);
  say("PCI Express: ASPM (Link Control) card %x -> %x, bridge %s %x -> %x (L0s off, as ath5k)",
      v & 3, pci_read32(pci_bus, pci_dev, pci_fn, e + 0x10) & 3, be ? "at" : "not found", w & 3,
      be ? pci_read32(bb, bd, bf, be + 0x10) & 3 : 0);
}

/* The card made ready as ath5k_pci_probe makes it: in D0, L0s off, the
   cache line size and the latency timer set, memory and bus mastering
   on (INTx off: polled), the RETRY_TIMEOUT register (0x41) cleared;
   BAR0's 64 KB mapped (every register ath5k names). 0, or -1 */
static int ath5k_pci_setup(void)
{
  unsigned int cmd, bar, sz, size, v;
  uint64_t addr;
  int pm, d = 0;

  pm = pci_cap_of(pci_bus, pci_dev, pci_fn, 0x01);   /* (power management) */
  if (pm) {
    v = pci_read32(pci_bus, pci_dev, pci_fn, pm + 4);
    d = v & 3;
    if (d) {                                    /* (D3hot after the firmware: to D0, 10 ms to wake) */
      pci_write32(pci_bus, pci_dev, pci_fn, pm + 4, v & ~3u);
      mdelay(10);
      say("PCI: power state D%d -> D%u", d, pci_read32(pci_bus, pci_dev, pci_fn, pm + 4) & 3);
    }
  }
  aspm_l0s_off();
  enable_bridges();

  cmd = pci_read32(pci_bus, pci_dev, pci_fn, 4) & 0xFFFF;
  pci_write32(pci_bus, pci_dev, pci_fn, 4, cmd & ~0x7u);     /* (decoding off while BAR0 is sized) */
  bar = pci_read32(pci_bus, pci_dev, pci_fn, 0x10);
  pci_write32(pci_bus, pci_dev, pci_fn, 0x10, 0xFFFFFFFF);
  sz = pci_read32(pci_bus, pci_dev, pci_fn, 0x10);
  pci_write32(pci_bus, pci_dev, pci_fn, 0x10, bar);
  size = ~(sz & ~0xFu) + 1;
  addr = bar & ~(uint64_t)0xF;
  if ((bar & 6) == 4) addr |= (uint64_t)pci_read32(pci_bus, pci_dev, pci_fn, 0x14) << 32;

  v = pci_read32(pci_bus, pci_dev, pci_fn, 0x0C);
  if ((v & 0xFF) == 0)                          /* (the cache line size: L1_CACHE_BYTES, in words) */
    pci_write8(pci_bus, pci_dev, pci_fn, 0x0C, 64 / 4);
  pci_write8(pci_bus, pci_dev, pci_fn, 0x0D, 0xa8);           /* (the latency timer) */

  pci_write32(pci_bus, pci_dev, pci_fn, 4, (cmd & ~0x1u) | 0x6 | 0x400);
  pci_write8(pci_bus, pci_dev, pci_fn, 0x41, 0);              /* (RETRY_TIMEOUT) */

  say("PCI: command %04x -> %04x, power state D%d, cache line %u, latency timer %02x, BAR0 %08x%s (%u KB)",
      cmd, pci_read32(pci_bus, pci_dev, pci_fn, 4) & 0xFFFF, pm ? (int)(pci_read32(pci_bus, pci_dev, pci_fn, pm + 4) & 3) : -1,
      pci_read32(pci_bus, pci_dev, pci_fn, 0x0C) & 0xFF, (pci_read32(pci_bus, pci_dev, pci_fn, 0x0C) >> 8) & 0xFF,
      bar, (bar & 6) == 4 ? " (64-bit)" : "", size >> 10);
  if (bar & 1) { say("BAR0 is an I/O port, not memory"); return -1; }
  if (addr == 0) { say("BAR0 not assigned by the firmware"); return -1; }
  if (size < 0x10000 || (size & (size - 1))) say("BAR0's size read as %08x: 64 KB mapped", sz);
  size = 0x10000;                               /* (ath5k's registers: 16-bit offsets) */
  addr = pci_cpu_address((unsigned long)addr);
  if (addr != (unsigned long)addr) { say("its registers at %llx: out of reach", (unsigned long long)addr); return -1; }
  hw.iobase = mynos_mapPhysical((unsigned long)addr, (int)(size / 4096));
  if (!hw.iobase) { say("cannot map its registers at %llx", (unsigned long long)addr); return -1; }
  hw.regs_size = size;
  say("registers at %llx, %u KB mapped", (unsigned long long)addr, size >> 10);
  return 0;
}

/* ---- pci.c's bus operations ---- */

/* the bus's cache line size in 4-byte words (16 if the firmware left 0) */
static void ath5k_pci_read_cachesize(struct ath_common *common, int *csz)
{
  (void)common;
  *csz = (int)(pci_read32(pci_bus, pci_dev, pci_fn, 0x0C) & 0xFF);
  if (*csz == 0)
    *csz = 64 >> 2;
}

/* an EEPROM word: AR5K_EEPROM_BASE the offset, AR5K_EEPROM_CMD's read,
   AR5K_EEPROM_STATUS polled */
static bool ath5k_pci_eeprom_read(struct ath_common *common, u32 offset, u16 *data)
{
  struct ath5k_hw *ah = common->ah;
  u32 status, timeout;

  if (ah->ah_version == AR5K_AR5210) {
    AR5K_REG_ENABLE_BITS(ah, AR5K_PCICFG, AR5K_PCICFG_EEAE);
    (void)ath5k_hw_reg_read(ah, AR5K_EEPROM_BASE + (4 * offset));
  } else {
    ath5k_hw_reg_write(ah, offset, AR5K_EEPROM_BASE);
    AR5K_REG_ENABLE_BITS(ah, AR5K_EEPROM_CMD,
                         AR5K_EEPROM_CMD_READ);
  }

  for (timeout = AR5K_TUNE_REGISTER_TIMEOUT; timeout > 0; timeout--) {
    status = ath5k_hw_reg_read(ah, AR5K_EEPROM_STATUS);
    if (status & AR5K_EEPROM_STAT_RDDONE) {
      if (status & AR5K_EEPROM_STAT_RDERR)
        return false;
      *data = (u16)(ath5k_hw_reg_read(ah, AR5K_EEPROM_DATA) &
                    0xffff);
      return true;
    }
    usleep_range(15, 20);
  }

  return false;
}

int ath5k_hw_read_srev(struct ath5k_hw *ah)
{
  ah->ah_mac_srev = ath5k_hw_reg_read(ah, AR5K_SREV);
  return 0;
}

/* the MAC address from the EEPROM (words 0x1f to 0x1d) */
static int ath5k_pci_eeprom_read_mac(struct ath5k_hw *ah, u8 *mac)
{
  u8 mac_d[ETH_ALEN] = { 0 };
  u32 total, offset;
  u16 data;
  int octet;

  AR5K_EEPROM_READ(0x20, data);

  for (offset = 0x1f, octet = 0, total = 0; offset >= 0x1d; offset--) {
    AR5K_EEPROM_READ(offset, data);

    total += data;
    mac_d[octet + 1] = data & 0xff;
    mac_d[octet] = data >> 8;
    octet += 2;
  }

  if (!total || total == 3 * 0xffff)
    return -EINVAL;

  memcpy(mac, mac_d, ETH_ALEN);

  return 0;
}

static const struct ath_bus_ops ath_pci_bus_ops = {
  .ath_bus_type = ATH_PCI,
  .read_cachesize = ath5k_pci_read_cachesize,
  .eeprom_read = ath5k_pci_eeprom_read,
  .eeprom_read_mac = ath5k_pci_eeprom_read_mac,
};

/* ---- stage 1: what was found ---- */

/* base.c's chip names */
static const struct {
  const char * name;
  int rad;
  u16 sr;
} srev_names[] = {
  { "5210", 0, AR5K_SREV_AR5210 }, { "5311", 0, AR5K_SREV_AR5311 }, { "5311A", 0, AR5K_SREV_AR5311A },
  { "5311B", 0, AR5K_SREV_AR5311B }, { "5211", 0, AR5K_SREV_AR5211 }, { "5212", 0, AR5K_SREV_AR5212 },
  { "5213", 0, AR5K_SREV_AR5213 }, { "5213A", 0, AR5K_SREV_AR5213A }, { "2413", 0, AR5K_SREV_AR2413 },
  { "2414", 0, AR5K_SREV_AR2414 }, { "5424", 0, AR5K_SREV_AR5424 }, { "5413", 0, AR5K_SREV_AR5413 },
  { "5414", 0, AR5K_SREV_AR5414 }, { "2415", 0, AR5K_SREV_AR2415 }, { "5416", 0, AR5K_SREV_AR5416 },
  { "5418", 0, AR5K_SREV_AR5418 }, { "2425", 0, AR5K_SREV_AR2425 }, { "2417", 0, AR5K_SREV_AR2417 },
  { "xxxxx", 0, AR5K_SREV_UNKNOWN },
  { "5110", 1, AR5K_SREV_RAD_5110 }, { "5111", 1, AR5K_SREV_RAD_5111 }, { "5111A", 1, AR5K_SREV_RAD_5111A },
  { "2111", 1, AR5K_SREV_RAD_2111 }, { "5112", 1, AR5K_SREV_RAD_5112 }, { "5112A", 1, AR5K_SREV_RAD_5112A },
  { "5112B", 1, AR5K_SREV_RAD_5112B }, { "2112", 1, AR5K_SREV_RAD_2112 }, { "2112A", 1, AR5K_SREV_RAD_2112A },
  { "2112B", 1, AR5K_SREV_RAD_2112B }, { "2413", 1, AR5K_SREV_RAD_2413 }, { "5413", 1, AR5K_SREV_RAD_5413 },
  { "5424", 1, AR5K_SREV_RAD_5424 }, { "5133", 1, AR5K_SREV_RAD_5133 },
  { "xxxxx", 1, AR5K_SREV_UNKNOWN },
};

/* base.c's ath5k_chip_name: the exact revision, else its family's */
static const char * ath5k_chip_name(int rad, u16 val)
{
  const char *name = "xxxxx";
  unsigned int i;

  for (i = 0; i < ARRAY_SIZE(srev_names); i++) {
    if (srev_names[i].rad != rad)
      continue;

    if ((val & 0xf0) == srev_names[i].sr)
      name = srev_names[i].name;

    if ((val & 0xff) == srev_names[i].sr) {
      name = srev_names[i].name;
      break;
    }
  }

  return name;
}

static const char * radio_name(enum ath5k_radio r)
{
  switch (r) {
  case AR5K_RF5110: return "RF5110";
  case AR5K_RF5111: return "RF5111";
  case AR5K_RF5112: return "RF5112";
  case AR5K_RF2413: return "RF2413";
  case AR5K_RF5413: return "RF5413";
  case AR5K_RF2316: return "RF2316";
  case AR5K_RF2317: return "RF2317";
  case AR5K_RF2425: return "RF2425";
  default: return "unknown";
  }
}

static void say_eeprom(struct ath5k_hw *ah)
{
  struct ath5k_eeprom_info *ee = &ah->ah_capabilities.cap_eeprom;
  u16 rd = ee->ee_regdomain;
  int m, i;
  static const char * modes[3] = { "11a", "11b", "11g" };

  say("EEPROM: version %x.%x (%04x), magic %04x, protect %04x, header %04x:%s%s%s%s, antenna gain %04x",
      ee->ee_version >> 12, ee->ee_version & 0xfff, ee->ee_version, ee->ee_magic, ee->ee_protect, ee->ee_header,
      AR5K_EEPROM_HDR_11A(ee->ee_header) ? " 11a" : "", AR5K_EEPROM_HDR_11B(ee->ee_header) ? " 11b" : "",
      AR5K_EEPROM_HDR_11G(ee->ee_header) ? " 11g" : "",
      AR5K_EEPROM_HDR_RFKILL(ee->ee_header) ? ", an RF kill switch" : ", no RF kill switch", ee->ee_ant_gain);
  say("regulatory domain %04x (%s; its CTL %02x)", rd,
      rd & 0x8000 ? "a country code" : (rd & 0xF0) == 0x60 ? "a world SKU" :
      (rd & 0xF0) <= 0x20 ? "FCC" : (rd & 0xF0) == 0x30 || (rd & 0xF0) == 0x50 ? "ETSI" :
      (rd & 0xF0) == 0x40 ? "MKK" : "other", ath_regd_get_band_ctl(&ah->common.regulatory, NL80211_BAND_2GHZ));
  say("RF kill GPIO %u, polarity %u; serdes %d, hb63 %d; misc %04x %04x %04x %04x %04x %04x %04x",
      ee->ee_rfkill_pin, ee->ee_rfkill_pol, ee->ee_serdes, ee->ee_is_hb63, ee->ee_misc0, ee->ee_misc1,
      ee->ee_misc2, ee->ee_misc3, ee->ee_misc4, ee->ee_misc5, ee->ee_misc6);
  note("-- the EEPROM's modal data --");
  note("cck_ofdm_gain_delta %u, cck_ofdm_power_delta %u, scaled_cck_delta %u, pd_gain_overlap %d, ctls %u",
       ee->ee_cck_ofdm_gain_delta, ee->ee_cck_ofdm_power_delta, ee->ee_scaled_cck_delta, ee->ee_pd_gain_overlap,
       ee->ee_ctls);
  for (m = AR5K_EEPROM_MODE_11B; m <= AR5K_EEPROM_MODE_11G; m++) {
    note("%s: ob %u %u %u %u, db %u %u %u %u, switch_settling %u, atn_tx_rx %u, thr_62 %u, xlna_gain %u, xpd %u, x_gain %u",
         modes[m], ee->ee_ob[m][0], ee->ee_ob[m][1], ee->ee_ob[m][2], ee->ee_ob[m][3], ee->ee_db[m][0], ee->ee_db[m][1],
         ee->ee_db[m][2], ee->ee_db[m][3], ee->ee_switch_settling[m], ee->ee_atn_tx_rx[m], ee->ee_thr_62[m],
         ee->ee_xlna_gain[m], ee->ee_xpd[m], ee->ee_x_gain[m]);
    note("%s: i_gain %u, margin_tx_rx %u, false_detect %u, noise_floor_thr %d, adc_desired %d, pga_desired %d, i_cal %u, q_cal %u",
         modes[m], ee->ee_i_gain[m], ee->ee_margin_tx_rx[m], ee->ee_false_detect[m], ee->ee_noise_floor_thr[m],
         ee->ee_adc_desired_size[m], ee->ee_pga_desired_size[m], ee->ee_i_cal[m], ee->ee_q_cal[m]);
    note("%s: tx_end2xlna_enable %u, tx_end2xpa_disable %u, tx_frm2xpa_enable %u, %u power piers, %u pd gains, %u target power piers",
         modes[m], ee->ee_tx_end2xlna_enable[m], ee->ee_tx_end2xpa_disable[m], ee->ee_tx_frm2xpa_enable[m],
         ee->ee_n_piers[m], ee->ee_pd_gains[m], ee->ee_rate_target_pwr_num[m]);
  }
  for (i = 0; i < ee->ee_n_piers[AR5K_EEPROM_MODE_11G] && i < AR5K_EEPROM_N_2GHZ_CHAN_MAX; i++)
    note("11g power pier %d: %u MHz, power %d to %d (quarter dB)", i, ee->ee_pwr_cal_g[i].freq,
         ee->ee_pwr_cal_g[i].min_pwr, ee->ee_pwr_cal_g[i].max_pwr);
  for (i = 0; i < ee->ee_rate_target_pwr_num[AR5K_EEPROM_MODE_11G] && i < AR5K_EEPROM_N_2GHZ_CHAN_MAX; i++)
    note("11g target power %d: %u MHz, 6-24 Mb/s %u, 36 %u, 48 %u, 54 %u (half dB)", i, ee->ee_rate_tpwr_g[i].freq,
         ee->ee_rate_tpwr_g[i].target_power_6to24, ee->ee_rate_tpwr_g[i].target_power_36,
         ee->ee_rate_tpwr_g[i].target_power_48, ee->ee_rate_tpwr_g[i].target_power_54);
  for (i = 0; i < ee->ee_rate_target_pwr_num[AR5K_EEPROM_MODE_11B] && i < AR5K_EEPROM_N_2GHZ_CHAN_MAX; i++)
    note("11b target power %d: %u MHz, 1 Mb/s %u, 2 %u, 5.5 %u, 11 %u (half dB)", i, ee->ee_rate_tpwr_b[i].freq,
         ee->ee_rate_tpwr_b[i].target_power_6to24, ee->ee_rate_tpwr_b[i].target_power_36,
         ee->ee_rate_tpwr_b[i].target_power_48, ee->ee_rate_tpwr_b[i].target_power_54);
  for (i = 0; i < ee->ee_ctls && i < AR5K_EEPROM_MAX_CTLS; i++)
    note("CTL %d: %02x", i, ee->ee_ctl[i]);
}

static void say_caps(struct ath5k_hw *ah)
{
  struct ath5k_capabilities *c = &ah->ah_capabilities;
  say("capabilities:%s%s%s, 2.4 GHz %u-%u MHz, %u TX queues, multi-rate retry %s, PHY error counters %s",
      test_bit(AR5K_MODE_11A, c->cap_mode) ? " 11a" : "", test_bit(AR5K_MODE_11B, c->cap_mode) ? " 11b" : "",
      test_bit(AR5K_MODE_11G, c->cap_mode) ? " 11g" : "", c->cap_range.range_2ghz_min, c->cap_range.range_2ghz_max,
      c->cap_queues.q_tx_num, c->cap_has_mrr_support ? "yes" : "no", c->cap_has_phyerr_counters ? "yes" : "no");
}

/* ---- stage 2: the bands, the channels ---- */

/* base.c's rates (the 2.4 GHz band's twelve: CCK's four then OFDM's) */
static const struct ieee80211_rate ath5k_rates[] = {
  { .bitrate = 10,
    .hw_value = ATH5K_RATE_CODE_1M, },
  { .bitrate = 20,
    .hw_value = ATH5K_RATE_CODE_2M,
    .hw_value_short = ATH5K_RATE_CODE_2M | AR5K_SET_SHORT_PREAMBLE,
    .flags = IEEE80211_RATE_SHORT_PREAMBLE },
  { .bitrate = 55,
    .hw_value = ATH5K_RATE_CODE_5_5M,
    .hw_value_short = ATH5K_RATE_CODE_5_5M | AR5K_SET_SHORT_PREAMBLE,
    .flags = IEEE80211_RATE_SHORT_PREAMBLE },
  { .bitrate = 110,
    .hw_value = ATH5K_RATE_CODE_11M,
    .hw_value_short = ATH5K_RATE_CODE_11M | AR5K_SET_SHORT_PREAMBLE,
    .flags = IEEE80211_RATE_SHORT_PREAMBLE },
  { .bitrate = 60, .hw_value = ATH5K_RATE_CODE_6M, },
  { .bitrate = 90, .hw_value = ATH5K_RATE_CODE_9M, },
  { .bitrate = 120, .hw_value = ATH5K_RATE_CODE_12M, },
  { .bitrate = 180, .hw_value = ATH5K_RATE_CODE_18M, },
  { .bitrate = 240, .hw_value = ATH5K_RATE_CODE_24M, },
  { .bitrate = 360, .hw_value = ATH5K_RATE_CODE_36M, },
  { .bitrate = 480, .hw_value = ATH5K_RATE_CODE_48M, },
  { .bitrate = 540, .hw_value = ATH5K_RATE_CODE_54M, },
};

/* 2.4 GHz's channels 1 to 13 (their mode 11g, else 11b); their power 20
   dBm at most, as mac80211's for the world's domain */
#define NCHAN 13
#define CHAN_MAX_POWER 20

/* base.c's ath5k_setup_bands, the 2.4 GHz band alone */
static void ath5k_setup_bands(struct ath5k_hw *ah)
{
  struct ieee80211_supported_band *sband = &ah->sbands[NL80211_BAND_2GHZ];
  int g = test_bit(AR5K_MODE_11G, ah->ah_capabilities.cap_mode), i;

  sband->band = NL80211_BAND_2GHZ;
  sband->bitrates = &ah->rates[NL80211_BAND_2GHZ][0];
  memcpy(sband->bitrates, ath5k_rates, sizeof(struct ieee80211_rate) * (g ? 12 : 4));
  sband->n_bitrates = g ? 12 : 4;
  sband->channels = ah->channels;
  sband->n_channels = NCHAN;
  for (i = 0; i < AR5K_MAX_RATES; i++) ah->rate_idx[NL80211_BAND_2GHZ][i] = -1;
  for (i = 0; i < sband->n_bitrates; i++) {
    ah->rate_idx[NL80211_BAND_2GHZ][sband->bitrates[i].hw_value] = (s8)i;
    if (sband->bitrates[i].hw_value_short)
      ah->rate_idx[NL80211_BAND_2GHZ][sband->bitrates[i].hw_value_short] = (s8)i;
  }
  for (i = 0; i < NCHAN; i++) {
    ah->channels[i].band = NL80211_BAND_2GHZ;
    ah->channels[i].center_freq = (u32)(2412 + 5 * i);
    ah->channels[i].hw_value = g ? AR5K_MODE_11G : AR5K_MODE_11B;
    ah->channels[i].max_power = CHAN_MAX_POWER;
  }
}

/* ---- the RF kill switch (rfkill.c's) ---- */

static int rfkill_gpio, rfkill_pol, rfkill_has;

/* ath5k_rfkill_hw_start: the GPIO driven to "enabled", then (an EEPROM
   with a switch) read as an input */
static void ath5k_rfkill_hw_start(struct ath5k_hw *ah)
{
  rfkill_gpio = ah->ah_capabilities.cap_eeprom.ee_rfkill_pin;
  rfkill_pol = ah->ah_capabilities.cap_eeprom.ee_rfkill_pol;
  rfkill_has = AR5K_EEPROM_HDR_RFKILL(ah->ah_capabilities.cap_eeprom.ee_header);
  ath5k_hw_set_gpio_output(ah, rfkill_gpio);
  ath5k_hw_set_gpio(ah, rfkill_gpio, !rfkill_pol);
  if (rfkill_has)
    ath5k_hw_set_gpio_input(ah, rfkill_gpio);
}

/* ath5k_is_rfkill_set: 1 blocked, 0 not, -1 no switch */
static int rfkill_blocked(struct ath5k_hw *ah)
{
  if (!rfkill_has) return -1;
  return ath5k_hw_get_gpio(ah, rfkill_gpio) == (u32)rfkill_pol;
}

static int rfkill_said = -2;

/* ---- the Wi-Fi LED (led.c's) ---- */

/* led.c's ath5k_led_devices, the Aspire One's lines: the LED on GPIO 3,
   lit at 0 */
static const struct { u16 subv, subd; u8 pin, polarity; } ath5k_led_devices[] = {
  { 0x105b, 0xe008, 3, 0 },     /* Acer Aspire One A150 */
  { 0x105b, 0xe00d, 3, 0 },     /* Acer Aspire One AO531h AO751h */
};

static int led_pin = -1, led_on_val, led_lit = -1;

/* ath5k_init_leds: the card's LED if led.c knows its maker's board */
static void ath5k_init_leds(u16 subv, u16 subd)
{
  unsigned int i;
  for (i = 0; i < ARRAY_SIZE(ath5k_led_devices); i++)
    if (ath5k_led_devices[i].subv == subv && ath5k_led_devices[i].subd == subd) {
      led_pin = ath5k_led_devices[i].pin;
      led_on_val = ath5k_led_devices[i].polarity;
      say("Wi-Fi LED: GPIO %d, lit at %d (led.c's table)", led_pin, led_on_val);
      return;
    }
}

/* ath5k_led_on and _off: the GPIO an output, driven (the LED lit while
   the Wi-Fi is on and its switch does not block it; mac80211's
   triggers, the frames' blinking, not taken) */
static void led_set(struct ath5k_hw *ah, int on)
{
  if (led_pin < 0) return;
  ath5k_hw_set_gpio_output(ah, (u32)led_pin);
  ath5k_hw_set_gpio(ah, (u32)led_pin, on ? (u32)led_on_val : (u32)!led_on_val);
  if (on != led_lit) note("Wi-Fi LED %s (AR5K_GPIOCR %08x AR5K_GPIODO %08x)", on ? "on" : "off",
                          ath5k_hw_reg_read(ah, AR5K_GPIOCR), ath5k_hw_reg_read(ah, AR5K_GPIODO));
  led_lit = on;
}

static void led_update(struct ath5k_hw *ah);

static void say_rfkill(struct ath5k_hw *ah)
{
  int b = rfkill_blocked(ah);
  if (b == rfkill_said) return;
  rfkill_said = b;
  if (b < 0) say("no RF kill switch in the EEPROM's header (GPIO %d driven to enable the radio)", rfkill_gpio);
  else say("RF kill switch (GPIO %d, polarity %d, AR5K_GPIODI %08x): %s", rfkill_gpio, rfkill_pol,
           ath5k_hw_reg_read(ah, AR5K_GPIODI), b ? "says BLOCKED (the Wi-Fi switch off?): tried anyway"
                                                : "radio enabled");
}

/* ---- the registers, into the file ---- */

static void note_registers(struct ath5k_hw *ah, const char * when)
{
  note("-- the registers %s --", when);
  note("AR5K_CR %08x AR5K_CFG %08x AR5K_RXDP %08x AR5K_RXCFG %08x AR5K_TXCFG %08x AR5K_DIAG_SW %08x AR5K_RX_FILTER %08x",
       ath5k_hw_reg_read(ah, AR5K_CR), ath5k_hw_reg_read(ah, AR5K_CFG), ath5k_hw_reg_read(ah, AR5K_RXDP),
       ath5k_hw_reg_read(ah, AR5K_RXCFG), ath5k_hw_reg_read(ah, AR5K_TXCFG), ath5k_hw_reg_read(ah, AR5K_DIAG_SW_5211),
       ath5k_hw_reg_read(ah, AR5K_RX_FILTER));
  note("AR5K_STA_ID1 %08x AR5K_BSS_ID1 %08x AR_BSSMSKU %08x AR5K_PCICFG %08x AR5K_SLEEP_CTL %08x AR5K_PHY_ACT %08x",
       ath5k_hw_reg_read(ah, AR5K_STA_ID1), ath5k_hw_reg_read(ah, AR5K_BSS_ID1),
       ath5k_hw_reg_read(ah, AR_BSSMSKU), ath5k_hw_reg_read(ah, AR5K_PCICFG), ath5k_hw_reg_read(ah, AR5K_SLEEP_CTL),
       ath5k_hw_reg_read(ah, AR5K_PHY_ACT));
  note("AR5K_PHY_AGCCTL %08x AR5K_PHY_NF %08x AR5K_PHY_IQ %08x AR5K_PHY_PLL %08x AR5K_PHY_MODE %08x AR5K_PHY_TURBO %08x",
       ath5k_hw_reg_read(ah, AR5K_PHY_AGCCTL), ath5k_hw_reg_read(ah, AR5K_PHY_NF), ath5k_hw_reg_read(ah, AR5K_PHY_IQ),
       ath5k_hw_reg_read(ah, AR5K_PHY_PLL), ath5k_hw_reg_read(ah, AR5K_PHY_MODE), ath5k_hw_reg_read(ah, AR5K_PHY_TURBO));
  note("AR5K_QCU_TXE %08x AR5K_IMR %08x AR5K_IER %08x AR5K_USEC_5211 %08x AR5K_TIME_OUT %08x AR5K_DCU_GBL_IFS_SLOT %08x",
       ath5k_hw_reg_read(ah, AR5K_QCU_TXE), ath5k_hw_reg_read(ah, AR5K_PIMR), ath5k_hw_reg_read(ah, AR5K_IER),
       ath5k_hw_reg_read(ah, AR5K_USEC_5211), ath5k_hw_reg_read(ah, AR5K_TIME_OUT),
       ath5k_hw_reg_read(ah, AR5K_DCU_GBL_IFS_SLOT));
  note("TX power: %d to %d (quarter dB), current %d, offset %d, requested %d dBm; noise floor %d dBm",
       ah->ah_txpower.txp_min_pwr, ah->ah_txpower.txp_max_pwr, ah->ah_txpower.txp_cur_pwr, ah->ah_txpower.txp_offset,
       ah->ah_txpower.txp_requested, ah->ah_noise_floor);
}

/* ---- stage 2: receiving (base.c's buffers, polled) ---- */

/* Each buffer one page: its descriptor (struct ath5k_desc) then, at 128,
   the frame (common.rx_bufsize bytes). base.c's list of buffers taken
   in turn here: the head processed, then set up again at the tail,
   linked after the one before it and to itself (the chip never runs
   off the chain) */
#define NRXBUF ATH_RXBUF
#define RX_DATA 128

static unsigned char * rx_va;
static unsigned long rx_pa;
static int rx_head;
static u32 * rxlink;

static struct ath5k_desc * rx_desc(int b) { return (struct ath5k_desc *)(rx_va + (size_t)b * 4096); }
static u32 rx_daddr(int b) { return (u32)(rx_pa + (unsigned long)b * 4096); }

static int ath5k_rx_init(struct ath5k_hw *ah)
{
  rx_va = mynos_dmaAlloc(NRXBUF, &rx_pa);
  if (!rx_va) { say("no DMA memory for the %d receive buffers", NRXBUF); return -1; }
  if ((uint64_t)rx_pa + (uint64_t)NRXBUF * 4096 > 0x100000000ULL) {
    say("the receive buffers at %lx: past 4 GB, out of the chip's reach", rx_pa);
    return -1;
  }
  ah->common.rx_bufsize = roundup(IEEE80211_MAX_FRAME_LEN, ah->common.cachelsz);
  if (RX_DATA + ah->common.rx_bufsize > 4096) ah->common.rx_bufsize = 4096 - RX_DATA;
  note("receive buffers: %d of %u bytes at %lx (cache line %u)", NRXBUF, ah->common.rx_bufsize, rx_pa,
       ah->common.cachelsz);
  return 0;
}

/* ath5k_rxbuf_setup: the descriptor linked to itself, given the buffer,
   linked after the last */
static int ath5k_rxbuf_setup(struct ath5k_hw *ah, int b)
{
  struct ath5k_desc *ds = rx_desc(b);
  int ret;

  ds->ds_link = rx_daddr(b);    /* link to self */
  ds->ds_data = rx_daddr(b) + RX_DATA;
  ret = ath5k_hw_setup_rx_desc(ah, ds, ah->common.rx_bufsize, 0);
  if (ret) {
    say("could not setup RX desc (%d)", ret);
    return ret;
  }
  __sync_synchronize();
  if (rxlink != NULL)
    *rxlink = rx_daddr(b);
  rxlink = &ds->ds_link;
  return 0;
}

static u32 rx_filter;

/* ath5k_update_bssid_mask_and_opmode, for a station: every address bit
   matters, the receive filter as asked; every multicast group's frames
   (mac80211-ops.c's ath5k_configure_filter with FIF_ALLMULTI) */
static void ath5k_update_bssid_mask_and_opmode(struct ath5k_hw *ah)
{
  static const u8 all[ETH_ALEN] = { 0xff, 0xff, 0xff, 0xff, 0xff, 0xff };
  ah->opmode = NL80211_IFTYPE_STATION;
  ath5k_hw_set_opmode(ah, ah->opmode);
  ath5k_hw_set_bssid_mask(ah, all);
  ath5k_hw_set_mcast_filter(ah, ~0u, ~0u);
  ath5k_hw_set_rx_filter(ah, rx_filter);
}

/* ath5k_rx_start: the chain set up from the head, RXDP, the DMA, the
   filters, the PCU */
static int ath5k_rx_start(struct ath5k_hw *ah)
{
  int i, ret;
  rxlink = NULL;
  for (i = 0; i < NRXBUF; i++) {
    ret = ath5k_rxbuf_setup(ah, (rx_head + i) % NRXBUF);
    if (ret) return ret;
  }
  ath5k_hw_set_rxdp(ah, rx_daddr(rx_head));
  ath5k_hw_start_rx_dma(ah);
  ath5k_update_bssid_mask_and_opmode(ah);
  ath5k_hw_start_rx_pcu(ah);
  return 0;
}

/* ---- the networks heard (athd's) ---- */

struct bss {
  uint8_t bssid[6];
  char ssid[33];
  int channel, rssi, secured, group;            /* secured: 0 open, 1 WEP or WPA1, 2 WPA2 (wifi/1's); group: RSN's cipher */
  char sec[24];                                 /* the security as said: WPA2-PSK, open, ... */
  uint16_t bintval, cap;                        /* the beacon interval (TU), the capabilities */
  uint8_t rates[16];                            /* (in 500 kb/s, 0x80 basic) */
  int nrates, ht, wmm, psk;
  uint8_t dtim_period;
  int beacons;
};
#define MAX_BSS 64
static struct bss bsses[MAX_BSS];
static int nbss;
static long long scanned_at;                    /* (the list's last scan) */
#define SCAN_OLD_US 15000000LL                  /* (an older list: scanned again before a join, as a
                                                   router started again may be on another channel;
                                                   the retries, every 20 s, always: mynos-hgx9) */
static pthread_mutex_t qlock = PTHREAD_MUTEX_INITIALIZER;
static int ch_frames[NCHAN + 1], ch_beacons[NCHAN + 1], ch_bad[NCHAN + 1], ch_phyerr[NCHAN + 1], scan_ch;
static int ch_nf[NCHAN + 1];

/* the link, joined or joining (as athd's) */
enum { L_IDLE, L_AUTH, L_ASSOC, L_KEYS, L_RUN };
static struct {
  int state;
  struct bss b;                                 /* the network, as its beacons told */
  char ssid[33];
  volatile int got_auth, got_assoc, got_probe, auth_status, assoc_status;
  uint16_t aid;
  int rsn, have_ptk, have_gtk, gtk_idx;
  uint8_t tk[16], gtk[16];
  uint64_t tx_pn;
  int rssi, count;                              /* the AP's signal; connections so far */
  int lost;                                     /* deauthenticated, disassociated, its beacons lost: why */
  long long last_beacon;                        /* (now_us) */
  int chan;                                     /* its channel's index */
} lk;

/* the AKM suites of an RSN or WPA element: PSK, 802.1X, SAE */
static void akms(const uint8_t * v, int l, int at, const uint8_t * oui, int * psk, int * eap, int * sae)
{
  int pc, ac, k;
  at += 4;                                      /* (past the group cipher) */
  if (at + 2 > l) return;
  pc = v[at] | v[at + 1] << 8;
  at += 2 + 4 * pc;
  if (at + 2 > l) return;
  ac = v[at] | v[at + 1] << 8;
  at += 2;
  for (k = 0; k < ac && at + 4 <= l; k++, at += 4)
    if (!memcmp(v + at, oui, 3)) {
      if (v[at + 3] == 2 || v[at + 3] == 6) *psk = 1;
      else if (v[at + 3] == 1 || v[at + 3] == 5) *eap = 1;
      else if (v[at + 3] == 8) *sae = 1;
    }
}

/* a beacon or a probe response: its network kept (its strongest) */
static void rx_beacon(const uint8_t * f, int len, int rssi)
{
  static const uint8_t rsn_oui[3] = { 0x00, 0x0f, 0xac }, wpa_oui[3] = { 0x00, 0x50, 0xf2 };
  int at, i, ch = 0, privacy, rsn = 0, wpa = 0, psk = 0, eap = 0, sae = 0, secured, group = 0, nr = 0, ht = 0, wmm = 0, dp = 0;
  char ssid[33] = "", sec[24];
  uint8_t rates[16];
  if (len < 36) return;
  privacy = (f[34] & 0x10) != 0;               /* (the capability's privacy bit) */
  for (at = 36; at + 2 <= len && at + 2 + f[at + 1] <= len; at += 2 + f[at + 1]) {
    int t = f[at], l = f[at + 1], k;
    const uint8_t * v = f + at + 2;
    if (t == 0 && l <= 32) {
      int named = 0;
      for (k = 0; k < l; k++) named |= v[k] != 0;
      if (named) { memcpy(ssid, v, (size_t)l); ssid[l] = 0; }
    } else if (t == 3 && l == 1) ch = v[0];
    else if ((t == 1 || t == 50) && l) { for (k = 0; k < l && nr < 16; k++) rates[nr++] = v[k]; }
    else if (t == 5 && l >= 2) dp = v[1];
    else if (t == 45 && l >= 26) ht = 1;
    else if (t == 48 && l >= 2) {
      rsn = 1;
      if (l >= 6 && v[2] == 0x00 && v[3] == 0x0f && v[4] == 0xac) group = v[5];
      akms(v, l, 2, rsn_oui, &psk, &eap, &sae);
    } else if (t == 221 && l >= 7 && !memcmp(v, wpa_oui, 3) && v[3] == 2 && v[4] == 0) wmm = 1;
    else if (t == 221 && l >= 8 && !memcmp(v, wpa_oui, 3) && v[3] == 1) { wpa = 1; akms(v + 4, l - 4, 2, wpa_oui, &psk, &eap, &sae); }
  }
  if (rsn) {
    secured = 2;
    snprintf(sec, sizeof sec, "%s%s", sae && psk ? "WPA2/WPA3-PSK" : sae ? "WPA3-SAE" : eap && !psk ? "WPA2-EAP" : "WPA2-PSK",
             wpa ? " (+WPA)" : "");
  } else if (wpa) { secured = 1; snprintf(sec, sizeof sec, "%s", eap && !psk ? "WPA-EAP" : "WPA-PSK"); }
  else if (privacy) { secured = 1; snprintf(sec, sizeof sec, "WEP"); }
  else { secured = 0; snprintf(sec, sizeof sec, "open"); }
  for (i = 0; i < (int)strlen(ssid); i++) if ((unsigned char)ssid[i] < 32) ssid[i] = '?';
  if (!ch) ch = scan_ch;
  pthread_mutex_lock(&qlock);
  if (lk.state != L_IDLE && !memcmp(f + 16, lk.b.bssid, 6)) {    /* (our access point's: alive) */
    lk.last_beacon = now_us();
    if (rssi > -256) lk.rssi = rssi;
  }
  for (i = 0; i < nbss; i++) if (!memcmp(bsses[i].bssid, f + 16, 6)) break;
  if (i == nbss) {
    if (nbss == MAX_BSS) { pthread_mutex_unlock(&qlock); return; }
    memset(&bsses[i], 0, sizeof bsses[i]);
    memcpy(bsses[i].bssid, f + 16, 6);
    bsses[i].rssi = -256;
    nbss++;
  }
  {
    struct bss * x = &bsses[i];
    if (ssid[0]) memcpy(x->ssid, ssid, sizeof ssid);
    x->channel = ch;
    if (rssi > x->rssi) x->rssi = rssi;
    x->secured = secured;
    x->group = group;
    x->psk = psk;
    memcpy(x->sec, sec, sizeof sec);
    x->bintval = (uint16_t)(f[32] | f[33] << 8);
    x->cap = (uint16_t)(f[34] | f[35] << 8);
    if (nr) { memcpy(x->rates, rates, (size_t)nr); x->nrates = nr; }
    x->ht = ht;
    x->wmm = wmm;
    if (dp) x->dtim_period = (uint8_t)dp;
    x->beacons++;
  }
  pthread_mutex_unlock(&qlock);
}

static void rx_join_mgmt(const uint8_t * f, int len);
static void rx_data(const uint8_t * f, int len, int rssi);

/* base.c's ath5k_receive_frame_ok: the frames with errors dropped (a
   decryption error without a key is none: the chip's key cache is
   empty, CCMP is the host's) */
static bool ath5k_receive_frame_ok(struct ath5k_hw *ah, struct ath5k_rx_status *rs)
{
  ah->stats.rx_all_count++;
  ah->stats.rx_bytes_count += rs->rs_datalen;

  if (unlikely(rs->rs_status)) {
    unsigned int filters;

    if (rs->rs_status & AR5K_RXERR_CRC)
      ah->stats.rxerr_crc++;
    if (rs->rs_status & AR5K_RXERR_FIFO)
      ah->stats.rxerr_fifo++;
    if (rs->rs_status & AR5K_RXERR_PHY) {
      ah->stats.rxerr_phy++;
      if (rs->rs_phyerr > 0 && rs->rs_phyerr < 32)
        ah->stats.rxerr_phy_code[rs->rs_phyerr]++;
      if (rs->rs_phyerr == AR5K_RX_PHY_ERROR_OFDM_RESTART ||
          rs->rs_phyerr == AR5K_RX_PHY_ERROR_CCK_RESTART) {
        rs->rs_status |= AR5K_RXERR_CRC;
        rs->rs_status &= ~AR5K_RXERR_PHY;
      } else {
        return false;
      }
    }
    if (rs->rs_status & AR5K_RXERR_DECRYPT) {
      ah->stats.rxerr_decrypt++;
      if (rs->rs_keyix == AR5K_RXKEYIX_INVALID &&
          !(rs->rs_status & AR5K_RXERR_CRC))
        return true;
    }
    if (rs->rs_status & AR5K_RXERR_MIC) {
      ah->stats.rxerr_mic++;
      return true;
    }

    filters = AR5K_RXERR_DECRYPT;
    if (rs->rs_status & ~filters)
      return false;
  }

  if (unlikely(rs->rs_more)) {
    ah->stats.rxerr_jumbo++;
    return false;
  }
  return true;
}

/* a received frame: its padding taken out (base.c's
   ath5k_remove_padding: the chip pads a header to 4 bytes, a QoS data
   frame's 26), its signal in dBm (the noise floor plus the RSSI);
   beacons and probe responses kept, the link's management and data
   frames to it */
static void rx_frame(struct ath5k_hw *ah, struct ath5k_rx_status * rs, uint8_t * f)
{
  int len = rs->rs_datalen, type, sub, rssi, padpos;
  ch_frames[scan_ch]++;
  if (!ath5k_receive_frame_ok(ah, rs) || len < 24 + FCS_LEN || len > (int)ah->common.rx_bufsize) {
    if (rs->rs_status & AR5K_RXERR_PHY) ch_phyerr[scan_ch]++;
    else ch_bad[scan_ch]++;
    return;
  }
  len -= FCS_LEN;
  type = f[0] & 0x0c;
  sub = f[0] & 0xf0;
  padpos = 24;
  if ((f[1] & 3) == 3) padpos += ETH_ALEN;
  if (type == 0x08 && (sub & 0x80)) padpos += 2;
  if ((padpos & 3) && len >= padpos + 2) {
    memmove(f + 2, f, (size_t)padpos);
    f += 2;
    len -= 2;
  }
  rssi = ah->ah_noise_floor + rs->rs_rssi;
  if (type == 0x08) rx_data(f, len, rssi);
  else if (type != 0) return;
  else if (sub == 0x80 || sub == 0x50) {
    ch_beacons[scan_ch]++;
    rx_beacon(f, len, rssi);
    if (sub == 0x50 && lk.state != L_IDLE && !memcmp(f + 16, lk.b.bssid, 6)) lk.got_probe = 1;
  } else rx_join_mgmt(f, len);
}

/* base.c's ath5k_tasklet_rx: from the head, each done descriptor read,
   its buffer set up again at the tail; the one the chip is on (RXDP)
   left */
static void rx_poll(struct ath5k_hw *ah)
{
  int guard, ret;
  for (guard = 0; guard < NRXBUF; guard++) {
    struct ath5k_rx_status rs;
    struct ath5k_desc *ds = rx_desc(rx_head);
    memset(&rs, 0, sizeof rs);
    if (ath5k_hw_get_rxdp(ah) == rx_daddr(rx_head))
      break;
    __sync_synchronize();
    ret = ah->ah_proc_rx_desc(ah, ds, &rs);
    if (ret == -EINPROGRESS)
      break;
    if (ret) {
      ah->stats.rxerr_proc++;
      note("error in processing rx descriptor (%d)", ret);
      break;
    }
    rx_frame(ah, &rs, rx_va + (size_t)rx_head * 4096 + RX_DATA);
    if (ath5k_rxbuf_setup(ah, rx_head)) break;
    rx_head = (rx_head + 1) % NRXBUF;
  }
}

/* ---- stage 3: transmitting (base.c's, for one queue, polled) ---- */

/* The legacy rates by speed: their hardware codes, kb/s, whether CCK;
   in 500 kb/s units as 802.11 elements give them */
static const struct { u16 hw; int kbps; int cck; u8 unit; } rates[] = {
  { ATH5K_RATE_CODE_1M, 1000, 1, 2 },    { ATH5K_RATE_CODE_2M, 2000, 1, 4 },
  { ATH5K_RATE_CODE_5_5M, 5500, 1, 11 }, { ATH5K_RATE_CODE_6M, 6000, 0, 12 },
  { ATH5K_RATE_CODE_9M, 9000, 0, 18 },   { ATH5K_RATE_CODE_11M, 11000, 1, 22 },
  { ATH5K_RATE_CODE_12M, 12000, 0, 24 }, { ATH5K_RATE_CODE_18M, 18000, 0, 36 },
  { ATH5K_RATE_CODE_24M, 24000, 0, 48 }, { ATH5K_RATE_CODE_36M, 36000, 0, 72 },
  { ATH5K_RATE_CODE_48M, 48000, 0, 96 }, { ATH5K_RATE_CODE_54M, 54000, 0, 108 },
};
#define NRATES ((int)ARRAY_SIZE(rates))
#define RATE_1M 0
#define RATE_24M 8

#define TXSLOTS 16                              /* each a page: the descriptor, the frame at +256 */
#define TX_DATA 256
#define TX_MAX (4096 - TX_DATA)

static int has_rate(int r);
static int lower_rate(int r);
static unsigned char * tx_va;
static unsigned long tx_pa;
static int txq = -1;                            /* the data queue's number */
static u32 * txlink;                            /* base.c's txq->link: the last descriptor's link */
static struct {
  int slot, kind, rate, done;                   /* kind: 0 data, 1 management or EAPOL (logged), 2 probe */
  long long t;
  u8 sub;
} inq[TXSLOTS];                                 /* base.c's txq->q: oldest first */
static int nin, inhead, txslot_next, need_reset;
static u16 seqno;
static int data_rate = RATE_24M, ok_run, fail_run, tx_ok, tx_fail, tx_said;

static struct ath5k_desc * tx_desc(int s) { return (struct ath5k_desc *)(tx_va + (size_t)s * 4096); }
static u32 tx_daddr(int s) { return (u32)(tx_pa + (unsigned long)s * 4096); }

/* base.c's ath5k_txq_setup: the data queue (best effort; its interrupts
   ath5k's, ath5kd polls), before the first reset sets it up */
static int ath5k_tx_init(struct ath5k_hw *ah)
{
  struct ath5k_txq_info qi;
  tx_va = mynos_dmaAlloc(TXSLOTS, &tx_pa);
  if (!tx_va) { say("no DMA memory for transmitting"); return -1; }
  if ((uint64_t)tx_pa + (uint64_t)TXSLOTS * 4096 > 0x100000000ULL) {
    say("the TX buffers past 4 GB, out of the chip's reach");
    return -1;
  }
  memset(&qi, 0, sizeof qi);
  qi.tqi_subtype = AR5K_WME_AC_BE;
  qi.tqi_aifs = AR5K_TUNE_AIFS;
  qi.tqi_cw_min = AR5K_TUNE_CWMIN;
  qi.tqi_cw_max = AR5K_TUNE_CWMAX;
  qi.tqi_flags = AR5K_TXQ_FLAG_TXEOLINT_ENABLE | AR5K_TXQ_FLAG_TXDESCINT_ENABLE;
  txq = ath5k_hw_setup_tx_queue(ah, AR5K_TX_QUEUE_DATA, &qi);
  if (txq < 0) { say("the TX queue was refused (%d)", txq); return -1; }
  note("TX: queue %d, %d slots at %lx", txq, TXSLOTS, tx_pa);
  return 0;
}

/* a frame's status: acknowledged or not; the data rate stepped down
   after two failures, up after twenty successes */
static void tx_done(struct ath5k_hw *ah, int k, const struct ath5k_tx_status * ts)
{
  int ok;
  static const char * subs[16] = { "association request", 0, 0, 0, "probe request", 0, 0, 0, 0, 0,
                                   "disassociation", "authentication", "deauthentication" };
  ok = !(ts->ts_status & (AR5K_TXERR_XRETRY | AR5K_TXERR_FIFO | AR5K_TXERR_FILT));
  ah->stats.tx_all_count++;
  if (ok) tx_ok++;
  else {
    tx_fail++;
    ah->stats.ack_fail++;
    if (ts->ts_status & AR5K_TXERR_FILT) ah->stats.txerr_filt++;
    if (ts->ts_status & AR5K_TXERR_XRETRY) ah->stats.txerr_retry++;
    if (ts->ts_status & AR5K_TXERR_FIFO) ah->stats.txerr_fifo++;
  }
  if (inq[k].kind == 1 || (!ok && tx_said < 10)) {
    if (!ok && inq[k].kind != 1) tx_said++;
    ath5k_printk(inq[k].kind == 1, "TX: %s at %d.%d Mb/s %s (status %02x, rate index %d, %d retries, ack RSSI %d)",
                 (inq[k].sub & 0x0c) == 0x08 ? (inq[k].kind ? "an EAPOL frame" : "a data frame") :
                 subs[inq[k].sub >> 4] ? subs[inq[k].sub >> 4] : "a management frame",
                 rates[inq[k].rate].kbps / 1000, rates[inq[k].rate].kbps % 1000 / 100,
                 ok ? "acknowledged" : "not acknowledged", ts->ts_status, ts->ts_final_idx, ts->ts_final_retry,
                 ts->ts_rssi);
  }
  if (inq[k].kind != 0) return;
  if (ok) {
    fail_run = 0;
    if (++ok_run >= 20) {
      int r;
      ok_run = 0;
      for (r = data_rate + 1; r < NRATES; r++) if (has_rate(r)) { data_rate = r; break; }
    }
  } else {
    ok_run = 0;
    if (++fail_run >= 2 && data_rate > RATE_1M) {
      fail_run = 0;
      data_rate = lower_rate(data_rate);
    }
  }
}

/* base.c's ath5k_tx_processq: the queue's frames, oldest first, their
   status read; a done one kept while the chip's TXDP is on it (the
   chip may not have read its link yet). A frame without status for
   half a second: its frames dropped, the chip reset on its channel (as
   base.c's ath5k_tx_complete_poll_work does for a stuck queue) */
static void tx_poll(struct ath5k_hw *ah)
{
  int guard, ret;
  if (txq < 0) return;
  for (guard = 0; nin && guard < TXSLOTS; guard++) {
    int k = inhead, s = inq[k].slot;
    if (!inq[k].done) {
      struct ath5k_tx_status ts;
      memset(&ts, 0, sizeof ts);
      __sync_synchronize();
      ret = ah->ah_proc_tx_desc(ah, tx_desc(s), &ts);
      if (ret == -EINPROGRESS) break;
      if (ret) { note("TX: error %d while processing queue %d", ret, txq); break; }
      inq[k].done = 1;
      tx_done(ah, k, &ts);
    }
    if (ath5k_hw_get_txdp(ah, (unsigned int)txq) == tx_daddr(s)) break;
    inhead = (inhead + 1) % TXSLOTS;
    nin--;
  }
  if (nin && !inq[inhead].done && now_us() - inq[inhead].t > 500000) {
    say("TX: no status for half a second (%d frames): the queue stopped (AR5K_QCU_TXE %08x, TXDP %08x)", nin,
        ath5k_hw_reg_read(ah, AR5K_QCU_TXE), ath5k_hw_get_txdp(ah, (unsigned int)txq));
    nin = 0;
    need_reset = 1;
  }
}

/* base.c's ath5k_drain_tx_buffs: the queue's frames forgotten (after
   ath5k_hw_dma_stop) */
static void tx_forget(void)
{
  nin = 0;
  txlink = NULL;
}

/* the frames in flight finished, before a reset: up to 100 ms */
static void tx_drain(struct ath5k_hw *ah)
{
  long long end = now_us() + 100000;
  while (nin && !inq[(inhead + nin - 1) % TXSLOTS].done && now_us() < end) { tx_poll(ah); mynos_sleep(1000); }
}

/* the duration field: the ACK's time at the lowest rate of the same
   kind, SIFS included (the network's ACK no slower) */
static u16 ack_duration(struct ath5k_hw *ah, int rate)
{
  struct ieee80211_rate r;
  memset(&r, 0, sizeof r);
  r.bitrate = rates[rate].cck ? 10 : 60;
  return ath5k_generic_frame_duration(ah, NL80211_BAND_2GHZ, 10, &r);
}

/* a frame (its 802.11 header, its body; the FCS the chip's) to the air
   at the rate given, as base.c's ath5k_txbuf_setup sets it up: four
   tries at it, then two at each of two lower rates (the multi-rate
   retry); no key (CCMP is the host's); chained after the last. 0, or -1 */
static int tx_frame(struct ath5k_hw *ah, uint8_t * wh, int hdrlen, const uint8_t * body, int blen, int kind, int rate)
{
  struct ath5k_desc *ds;
  unsigned char * base;
  int len = hdrlen + blen, mcast = wh[4] & 1, s, i, ret, r1, r2;
  unsigned int flags = AR5K_TXDESC_INTREQ | AR5K_TXDESC_CLRDMASK;
  long long end = now_us() + 50000;
  if (txq < 0 || len > TX_MAX) return -1;
  while (nin >= TXSLOTS - 1 && now_us() < end) { tx_poll(ah); mynos_sleep(500); }
  if (nin >= TXSLOTS - 1) return -1;
  /* the sequence number (mac80211's to give), the duration */
  if ((wh[0] & 0x0c) != 0x04) {
    wh[22] = (uint8_t)(seqno << 4);
    wh[23] = (uint8_t)(seqno >> 4);
    seqno = (u16)((seqno + 1) & 0xfff);
  }
  {
    u16 dur = mcast ? 0 : ack_duration(ah, rate);
    wh[2] = (uint8_t)dur;
    wh[3] = (uint8_t)(dur >> 8);
  }
  s = txslot_next;
  txslot_next = (txslot_next + 1) % TXSLOTS;
  base = tx_va + (size_t)s * 4096;
  memcpy(base + TX_DATA, wh, (size_t)hdrlen);
  memcpy(base + TX_DATA + hdrlen, body, (size_t)blen);
  ds = tx_desc(s);
  memset(ds, 0, sizeof *ds);
  if (mcast) flags |= AR5K_TXDESC_NOACK;
  ret = ah->ah_setup_tx_desc(ah, ds, (unsigned int)len, (unsigned int)hdrlen, 0, AR5K_PKT_TYPE_NORMAL,
                             (unsigned int)(ah->ah_txpower.txp_requested * 2), rates[rate].hw,
                             mcast ? 1 : 4, AR5K_TXKEYIX_INVALID, ah->ah_tx_ant, flags, 0, 0);
  if (ret) { note("TX: the descriptor refused (%d)", ret); return -1; }
  if (ah->ah_capabilities.cap_has_mrr_support && !mcast) {
    r1 = lower_rate(lower_rate(rate));
    r2 = lower_rate(lower_rate(r1));
    ath5k_hw_setup_mrr_tx_desc(ah, ds, rates[r1].hw, 2, rates[r2].hw, 2, 0, 0);
  }
  ds->ds_link = 0;
  ds->ds_data = tx_daddr(s) + TX_DATA;
  __sync_synchronize();
  i = (inhead + nin) % TXSLOTS;
  inq[i].slot = s;
  inq[i].kind = kind;
  inq[i].rate = rate;
  inq[i].done = 0;
  inq[i].sub = wh[0];
  inq[i].t = now_us();
  nin++;
  if (txlink == NULL) {                         /* (the first frame since the reset) */
    ret = ath5k_hw_set_txdp(ah, (unsigned int)txq, tx_daddr(s));
    if (ret) note("TX: TXDP not set (%d: the queue active, AR5K_QCU_TXE %08x)", ret, ath5k_hw_reg_read(ah, AR5K_QCU_TXE));
  } else
    *txlink = tx_daddr(s);
  txlink = &ds->ds_link;
  __sync_synchronize();
  ret = ath5k_hw_start_tx_dma(ah, (unsigned int)txq);
  if (ret) note("TX: the queue not started (%d: AR5K_QCU_TXD %08x)", ret, ath5k_hw_reg_read(ah, AR5K_QCU_TXD));
  return 0;
}

/* the network's rates: whether it has rate r */
static int has_rate(int r)
{
  int j;
  if (!lk.b.nrates) return r == RATE_1M;
  for (j = 0; j < lk.b.nrates; j++) if ((lk.b.rates[j] & 0x7f) == rates[r].unit) return 1;
  return 0;
}

/* the next rate below r the network has (1 Mb/s at least) */
static int lower_rate(int r)
{
  while (--r > RATE_1M) if (has_rate(r)) return r;
  return RATE_1M;
}

/* the highest rate up to r the network has */
static int rate_upto(int r)
{
  for (; r > RATE_1M; r--) if (has_rate(r)) return r;
  return RATE_1M;
}

/* the lowest rate the network says basic (its management frames'), 1
   Mb/s without one */
static int mgmt_rate(void)
{
  int r, j;
  for (r = 0; r < NRATES; r++)
    for (j = 0; j < lk.b.nrates; j++)
      if ((lk.b.rates[j] & 0x80) && (lk.b.rates[j] & 0x7f) == rates[r].unit) return r;
  return RATE_1M;
}

/* ---- the reset (base.c's ath5k_reset) and the stop ---- */

static int cur_chan = -1, on_hold = 1, resets, reset_fails;
static long long cal_short, cal_full;

/* ../key.c's ath_hw_keyreset for each entry: the chip's key cache
   emptied (some parts keep garbage after power-up, ath5k_start says);
   its registers ../reg.h's AR_KEYTABLE (32 bytes an entry, at 0x8800) */
static void keycache_reset(struct ath5k_hw *ah)
{
  u32 i, w;
  for (i = 0; i < ah->common.keymax; i++)
    for (w = 0; w < 8; w++)
      ath5k_hw_reg_write(ah, w == 5 ? 7 : 0, (u16)(0x8800 + 32 * i + 4 * w));   /* (type 7: clear) */
}

/* the chip onto channel i: interrupts off, the PCU and the DMA stopped,
   ath5k_hw_reset (the PCU's registers kept after the first, as a
   channel change does), the receive side started again */
static int ath5k_reset(struct ath5k_hw *ah, int i)
{
  int ret;
  long long t0 = now_us();
  bool skip_pcu = !on_hold;
  ath5k_hw_set_imr(ah, 0);
  if (!on_hold) {
    tx_drain(ah);
    ath5k_hw_stop_rx_pcu(ah);
    ret = ath5k_hw_dma_stop(ah);
    if (ret) note("DMA did not stop (%d)", ret);
  }
  tx_forget();
  ret = ath5k_hw_reset(ah, ah->opmode, &ah->channels[i], false, skip_pcu);
  resets++;
  if (ret) {
    reset_fails++;
    say("channel %d (%u MHz): can't reset hardware (%d): AR5K_CR %08x AR5K_PHY_ACT %08x AR5K_PHY_AGCCTL %08x AR5K_PCICFG %08x",
        i + 1, ah->channels[i].center_freq, ret, ath5k_hw_reg_read(ah, AR5K_CR), ath5k_hw_reg_read(ah, AR5K_PHY_ACT),
        ath5k_hw_reg_read(ah, AR5K_PHY_AGCCTL), ath5k_hw_reg_read(ah, AR5K_PCICFG));
    note_registers(ah, "after the failed reset");
    return -1;
  }
  ah->ah_current_channel = &ah->channels[i];
  cur_chan = i;
  ret = ath5k_rx_start(ah);
  if (ret) { say("can't start recv logic (%d)", ret); return -1; }
  ath5k_hw_set_imr(ah, 0);                     /* (polled: no interrupt) */
  if (on_hold) {                                /* (ath5k_start's, after its reset) */
    on_hold = 0;
    ath5k_rfkill_hw_start(ah);
    keycache_reset(ah);
    ah->ah_ack_bitrate_high = true;
  }
  cal_short = now_us() + ATH5K_TUNE_CALIBRATION_INTERVAL_SHORT * 1000LL;
  cal_full = now_us() + ATH5K_TUNE_CALIBRATION_INTERVAL_FULL * 1000LL;
  if (resets == 1)
    note("channel %d (%u MHz): the first reset in %lld us, noise floor %d dBm", i + 1, ah->channels[i].center_freq,
         now_us() - t0, ah->ah_noise_floor);
  led_update(ah);
  return 0;
}

/* base.c's ath5k_stop_locked and ath5k_stop: the receive side and the
   DMA stopped, the PHY off, the chip on hold (nothing sent) */
static void ath5k_stop(struct ath5k_hw *ah)
{
  if (on_hold) return;
  ath5k_hw_set_imr(ah, 0);
  tx_drain(ah);
  ath5k_hw_set_rx_filter(ah, 0);
  ath5k_hw_stop_rx_pcu(ah);
  ath5k_hw_dma_stop(ah);
  tx_forget();
  ath5k_hw_phy_disable(ah);
  ath5k_hw_on_hold(ah);
  on_hold = 1;
  cur_chan = -1;
  led_lit = -1;
  led_update(ah);                               /* (the GPIOs again after the warm reset) */
}

/* base.c's calibration (ath5k_intr_calibration_poll and
   ath5k_calibrate_work), on the network's channel: short each 10 s,
   full each 60 s (the RF gain's, the RF5111's and RF5112's alone) */
static void calibrate(struct ath5k_hw *ah)
{
  static int said;
  long long t = now_us();
  if (on_hold || t < cal_short) return;
  cal_short = t + ATH5K_TUNE_CALIBRATION_INTERVAL_SHORT * 1000LL;
  if (t >= cal_full) {
    cal_full = t + ATH5K_TUNE_CALIBRATION_INTERVAL_FULL * 1000LL;
    ah->ah_cal_mask |= AR5K_CALIBRATION_FULL;
    if (ath5k_hw_gainf_calibrate(ah) == AR5K_RFGAIN_NEED_CHANGE)
      note("calibration: new RF gain (a reset needed: not done)");
  } else
    ah->ah_cal_mask |= AR5K_CALIBRATION_SHORT;
  if (ath5k_hw_phy_calibrate(ah, ah->ah_current_channel))
    say("calibration of channel %u failed", cur_chan + 1);
  if (said++ < 3) note("calibration (%s): noise floor %d dBm", ah->ah_cal_mask & AR5K_CALIBRATION_FULL ? "full" : "short",
                       ah->ah_noise_floor);
  if (ah->ah_cal_mask & AR5K_CALIBRATION_FULL)
    ah->ah_cal_mask &= ~AR5K_CALIBRATION_FULL;
  else if (ah->ah_cal_mask & AR5K_CALIBRATION_SHORT)
    ah->ah_cal_mask &= ~AR5K_CALIBRATION_SHORT;
}

/* ---- the scan ---- */

#define DWELL_MS 200

static int scans;
static char env_ssid[33], env_pass[65];

/* what the chip did on a channel, from the reset to the end of the
   dwell: RXDP and the receive buffer at the head (its descriptor's six
   words: link, data, the two control words, the two status words), the
   MAC's counters (FCS failures, beacons: they count without the DMA),
   the profile counters' cycles (receiving, the medium busy, sending,
   all) */
static struct { u32 rxdp, cycle, rx, rxclr, tx; int head; } dg;

static void diag_start(struct ath5k_hw *ah)
{
  dg.rxdp = ath5k_hw_get_rxdp(ah);
  dg.head = rx_head;
  (void)ath5k_hw_reg_read(ah, AR5K_FCS_FAIL);   /* (read and cleared) */
  (void)ath5k_hw_reg_read(ah, AR5K_BEACON_CNT);
  dg.cycle = ath5k_hw_reg_read(ah, AR5K_PROFCNT_CYCLE);
  dg.rx = ath5k_hw_reg_read(ah, AR5K_PROFCNT_RX);
  dg.rxclr = ath5k_hw_reg_read(ah, AR5K_PROFCNT_RXCLR);
  dg.tx = ath5k_hw_reg_read(ah, AR5K_PROFCNT_TX);
}

static void diag_end(struct ath5k_hw *ah, int ch, int to_log)
{
  u32 * d = (u32 *)rx_desc(rx_head), * d1 = (u32 *)rx_desc((rx_head + 1) % NRXBUF);
  u32 fcs = ath5k_hw_reg_read(ah, AR5K_FCS_FAIL), bcn = ath5k_hw_reg_read(ah, AR5K_BEACON_CNT);
  __sync_synchronize();
  ath5k_printk(to_log, "rx channel %d: %d frames read; RXDP %08x -> %08x (buffer %d -> head %d at %08x); AR5K_CR %08x DIAG_SW %08x CFG %08x MIBC %08x; "
               "MAC counters: FCS failures %u, beacons %u; cycles %u: receiving %u, medium busy %u, sending %u",
               ch, ch_frames[ch], dg.rxdp, ath5k_hw_get_rxdp(ah), dg.head, rx_head, rx_daddr(rx_head),
               ath5k_hw_reg_read(ah, AR5K_CR), ath5k_hw_reg_read(ah, AR5K_DIAG_SW_5211), ath5k_hw_reg_read(ah, AR5K_CFG),
               ath5k_hw_reg_read(ah, AR5K_MIBC), fcs, bcn, ath5k_hw_reg_read(ah, AR5K_PROFCNT_CYCLE) - dg.cycle,
               ath5k_hw_reg_read(ah, AR5K_PROFCNT_RX) - dg.rx, ath5k_hw_reg_read(ah, AR5K_PROFCNT_RXCLR) - dg.rxclr,
               ath5k_hw_reg_read(ah, AR5K_PROFCNT_TX) - dg.tx);
  ath5k_printk(to_log, "rx channel %d: head descriptor %08x %08x %08x %08x %08x %08x, next %08x %08x %08x %08x %08x %08x",
               ch, d[0], d[1], d[2], d[3], d[4], d[5], d1[0], d1[1], d1[2], d1[3], d1[4], d1[5]);
}

/* a passive scan of channels 1 to 13, DWELL_MS each: nothing sent; the
   chip on hold after it */
static int scan(struct ath5k_hw *ah)
{
  int i, j, n = 0, frames = 0, beacons = 0;
  long long t0 = now_us();
  pthread_mutex_lock(&qlock);
  nbss = 0;
  scanned_at = now_us();
  pthread_mutex_unlock(&qlock);
  memset(ch_frames, 0, sizeof ch_frames);
  memset(ch_beacons, 0, sizeof ch_beacons);
  memset(ch_bad, 0, sizeof ch_bad);
  memset(ch_phyerr, 0, sizeof ch_phyerr);
  for (i = 0; i < NCHAN; i++) {
    long long end;
    scan_ch = i + 1;
    if (ath5k_reset(ah, i) < 0) { ath5k_stop(ah); return -1; }
    if (i == 0 && scans == 0) {
      say("on channel 1: noise floor %d dBm, TX power %d to %d (quarter dB), AR5K_PHY_AGCCTL %08x, AR5K_CFG %08x (no swapping: 0 or 100)",
          ah->ah_noise_floor, ah->ah_txpower.txp_min_pwr, ah->ah_txpower.txp_max_pwr,
          ath5k_hw_reg_read(ah, AR5K_PHY_AGCCTL), ath5k_hw_reg_read(ah, AR5K_CFG));
      note_registers(ah, "on channel 1 after the first reset");
    }
    if (i == 0) say_rfkill(ah);
    diag_start(ah);
    end = now_us() + DWELL_MS * 1000LL;
    while (now_us() < end) {
      rx_poll(ah);
      mynos_sleep(2000);
    }
    rx_poll(ah);
    diag_end(ah, i + 1, scans == 0 || i == 0);
    if (scans == 0 && i == 0) pci_diag("after channel 1's dwell");
    ath5k_hw_update_noise_floor(ah);
    ch_nf[i + 1] = ah->ah_noise_floor;
  }
  if (scans == 0) note_registers(ah, "on channel 13 at the end of the first scan");
  ath5k_stop(ah);
  scans++;
  for (i = 1; i <= NCHAN; i++) {
    int nets = 0;
    pthread_mutex_lock(&qlock);
    for (j = 0; j < nbss; j++) nets += bsses[j].channel == i;
    pthread_mutex_unlock(&qlock);
    frames += ch_frames[i];
    beacons += ch_beacons[i];
    say("scan %d: channel %2d (%d MHz): %d frames, %d beacons, %d bad, %d PHY errors, %d networks, noise floor %d",
        scans, i, 2407 + 5 * i, ch_frames[i], ch_beacons[i], ch_bad[i], ch_phyerr[i], nets, ch_nf[i]);
  }
  pthread_mutex_lock(&qlock);
  for (i = 0; i < nbss; i++) {                  /* (other people's networks: no name, no address) */
    struct bss * x = &bsses[i];
    say("  network %d: channel %2d, %4d dBm, %-14s %d beacons%s%s", i + 1, x->channel, x->rssi, x->sec, x->beacons,
        x->ssid[0] ? "" : ", hidden", env_ssid[0] && !strcmp(x->ssid, env_ssid) ? " (wifi.env's network)" : "");
    n++;
  }
  pthread_mutex_unlock(&qlock);
  say("scan %d: %d networks in %lld ms (%d frames, %d beacons; RX errors: CRC %u, PHY %u, FIFO %u, decrypt %u)", scans, n,
      (now_us() - t0) / 1000, frames, beacons, ah->stats.rxerr_crc, ah->stats.rxerr_phy, ah->stats.rxerr_fifo,
      ah->stats.rxerr_decrypt);
  return 0;
}

/* ---- stage 3: joining (athd's, iwmd's host side) ---- */

static void hdr80211(uint8_t * h, uint8_t fc0, uint8_t fc1, const uint8_t * a1, const uint8_t * a3)
{
  memset(h, 0, 24);
  h[0] = fc0;
  h[1] = fc1;
  memcpy(h + 4, a1, 6);
  memcpy(h + 10, hw.common.macaddr, 6);
  memcpy(h + 16, a3, 6);
}

/* our rates as the network's, its basic ones marked: the supported
   rates' element and the extended one's (up to 8 each) */
static int rate_elements(uint8_t * b)
{
  uint8_t r[12];
  int i, n = 0, nr = 0;
  static const u8 order[12] = { 2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108 };
  for (i = 0; i < 12; i++) {
    int j, basic = 0;
    for (j = 0; j < lk.b.nrates; j++) if ((lk.b.rates[j] & 0x7f) == order[i]) basic = lk.b.rates[j] & 0x80;
    r[nr++] = (uint8_t)(order[i] | basic);
  }
  b[n++] = 1; b[n++] = 8;
  memcpy(b + n, r, 8); n += 8;
  b[n++] = 50; b[n++] = (uint8_t)(nr - 8);
  memcpy(b + n, r + 8, (size_t)(nr - 8)); n += nr - 8;
  return n;
}

/* a probe request for the network's name, to its access point */
static int send_probe(struct ath5k_hw *ah)
{
  uint8_t h[24], b[64];
  int n = 0, l = (int)strlen(lk.ssid);
  hdr80211(h, 0x40, 0, lk.b.bssid, lk.b.bssid);
  b[n++] = 0; b[n++] = (uint8_t)l;
  memcpy(b + n, lk.ssid, (size_t)l); n += l;
  n += rate_elements(b + n);
  return tx_frame(ah, h, 24, b, n, 2, mgmt_rate());
}

static int send_auth(struct ath5k_hw *ah)
{
  uint8_t h[24], b[6] = { 0, 0, 1, 0, 0, 0 };   /* open system, sequence 1, status 0 */
  hdr80211(h, 0xb0, 0, lk.b.bssid, lk.b.bssid);
  return tx_frame(ah, h, 24, b, 6, 1, mgmt_rate());
}

static int send_assoc(struct ath5k_hw *ah)
{
  uint8_t h[24], b[256];
  int n = 0, rl = 0;
  uint16_t cap = 0x0001;                       /* ESS */
  const unsigned char * rsn = lk.rsn ? wpa_ie(&rl) : NULL;
  if (lk.b.cap & 0x10) cap |= 0x0010;          /* privacy */
  if (lk.b.cap & 0x400) cap |= 0x0400;         /* short slot */
  hdr80211(h, 0x00, 0, lk.b.bssid, lk.b.bssid);
  b[n++] = (uint8_t)cap; b[n++] = (uint8_t)(cap >> 8);
  b[n++] = 10; b[n++] = 0;                     /* listen interval */
  b[n++] = 0; b[n++] = (uint8_t)strlen(lk.ssid);
  memcpy(b + n, lk.ssid, strlen(lk.ssid)); n += (int)strlen(lk.ssid);
  n += rate_elements(b + n);
  if (rsn && rl > 0 && n + rl < (int)sizeof b - 16) { memcpy(b + n, rsn, (size_t)rl); n += rl; }
  if (lk.b.wmm) {                              /* WMM's information element: QoS info 0 */
    static const uint8_t wmm[] = { 221, 7, 0x00, 0x50, 0xf2, 2, 0, 1, 0 };
    memcpy(b + n, wmm, sizeof wmm); n += (int)sizeof wmm;
  }
  return tx_frame(ah, h, 24, b, n, 1, mgmt_rate());
}

static void send_deauth(struct ath5k_hw *ah, int reason)
{
  uint8_t h[24], b[2] = { (uint8_t)reason, 0 };
  hdr80211(h, 0xc0, 0, lk.b.bssid, lk.b.bssid);
  tx_frame(ah, h, 24, b, 2, 1, mgmt_rate());
}

/* the AP's answers while joining; its deauthentication or disassociation */
static void rx_join_mgmt(const uint8_t * f, int len)
{
  int sub = f[0] & 0xf0;
  if (lk.state == L_IDLE || memcmp(f + 10, lk.b.bssid, 6) || memcmp(f + 4, hw.common.macaddr, 6)) return;
  if (sub == 0xb0 && len >= 30) {               /* authentication: algorithm, sequence, status */
    if ((f[26] | f[27] << 8) == 2) { lk.auth_status = f[28] | f[29] << 8; lk.got_auth = 1; }
  } else if ((sub == 0x10 || sub == 0x30) && len >= 30) {   /* (re)association response */
    lk.assoc_status = f[26] | f[27] << 8;
    lk.aid = (uint16_t)((f[28] | f[29] << 8) & 0x3fff);
    lk.got_assoc = 1;
  } else if ((sub == 0xc0 || sub == 0xa0) && len >= 26) {    /* deauthentication, disassociation */
    lk.lost = f[24] | f[25] << 8;
    say("%s by the access point (reason %d)", sub == 0xc0 ? "deauthenticated" : "disassociated", lk.lost);
    if (!lk.lost) lk.lost = -1;
  }
}

/* ---- stage 3: data frames, Ethernet's to 802.11's and back ---- */

#define QLEN   64
#define QFRAME 1600
struct fq { unsigned char d[QLEN][QFRAME]; int len[QLEN], head, n; };
static struct fq rxq, txq_eth;
static pthread_cond_t rx_ready = PTHREAD_COND_INITIALIZER;
static int rx_attached;

static int fq_put(struct fq * q, const unsigned char * d, int n)
{
  int i;
  if (q->n == QLEN || n > QFRAME) return -1;
  i = (q->head + q->n) % QLEN;
  memcpy(q->d[i], d, (size_t)n);
  q->len[i] = n;
  q->n++;
  return 0;
}

static int fq_get(struct fq * q, unsigned char * d)
{
  int n;
  if (!q->n) return -1;
  n = q->len[q->head];
  memcpy(d, q->d[q->head], (size_t)n);
  q->head = (q->head + 1) % QLEN;
  q->n--;
  return n;
}

/* an Ethernet frame (ours) to the AP: LLC/SNAP, CCMP (the host's) once
   the PTK is known (EAPOL's first replies before it); kind 1: logged */
static int send_eth(struct ath5k_hw *ah, const uint8_t * eth, int n, int kind)
{
  uint8_t h[24], body[QFRAME + 16], out[QFRAME + 32];
  int bl;
  if (n < 14 || n > QFRAME) return -1;
  hdr80211(h, 0x08, 0x01, lk.b.bssid, eth);     /* ToDS: A1 the AP, A2 us, A3 the destination */
  memcpy(body, "\xaa\xaa\x03\x00\x00\x00", 6);
  memcpy(body + 6, eth + 12, (size_t)(n - 12));
  bl = 6 + n - 12;
  if (!lk.have_ptk) return tx_frame(ah, h, 24, body, bl, kind, mgmt_rate());
  h[1] |= 0x40;                                /* protected */
  bl = ccmp_encrypt(lk.tk, ++lk.tx_pn, 0, h, 24, body, bl, out);
  if (bl < 0) return -1;
  return tx_frame(ah, h, 24, out, bl, kind, kind ? mgmt_rate() : data_rate);
}

static void eapol(const uint8_t * eth, int n)
{
  unsigned char reply[300];
  int rl = 0, r;
  struct wpa_keys k;
  if (!lk.rsn) return;
  memset(&k, 0, sizeof k);
  r = wpa_eapol(eth, n, reply, &rl, &k);
  if (r) say("WPA2: an EAPOL-Key message from the access point%s", r & WPA_REPLY ? ", answered" : "");
  if (r & WPA_REPLY) send_eth(&hw, reply, rl, 1);
  if (r & WPA_PTK) { memcpy(lk.tk, k.tk, 16); lk.have_ptk = 1; lk.tx_pn = 0; say("WPA2: the pairwise key (CCMP, on the host)"); }
  if (r & WPA_GTK) {
    if (k.gtk_len != 16) say("WPA2: a group key of %d bytes (not CCMP): broadcasts lost", k.gtk_len);
    else { memcpy(lk.gtk, k.gtk, 16); lk.gtk_idx = k.gtk_idx; lk.have_gtk = 1; say("WPA2: the group key (index %d)", k.gtk_idx); }
  }
  memset(&k, 0, sizeof k);
}

static int data_said, data_in;

/* a data frame from the AP: decrypted, to Ethernet, to netd (EAPOL to wpa.c) */
static void rx_data(const uint8_t * f, int len, int rssi)
{
  static uint8_t plain[4096], eth[QFRAME + 32];
  int qos = (f[0] & 0x80) != 0, hl = 24 + (qos ? 2 : 0), bl, type;
  const uint8_t * body;
  static int last_seq = -1;
  int seq = f[22] | f[23] << 8;
  if (lk.state < L_ASSOC || !lk.got_assoc || (f[1] & 3) != 2 || memcmp(f + 10, lk.b.bssid, 6)) return;
  if (f[0] & 0x40) return;                     /* (no data: a null frame) */
  if ((f[4] & 1) && !memcmp(f + 16, hw.common.macaddr, 6)) return;   /* (our own broadcast, sent back) */
  if (!(f[4] & 1)) {                           /* a retry of the last one: dropped */
    if (memcmp(f + 4, hw.common.macaddr, 6)) return;
    if ((f[1] & 0x08) && seq == last_seq) return;
    last_seq = seq;
  }
  if (qos && (f[1] & 0x80)) hl += 4;           /* (an HT control field) */
  if (len < hl + 8) return;
  if (rssi > -256) lk.rssi = rssi;
  body = f + hl;
  bl = len - hl;
  if (f[1] & 0x40) {                           /* protected: the pairwise key, or the group's */
    int group = f[4] & 1;
    const uint8_t * key = group ? lk.gtk : lk.tk;
    if (group ? !lk.have_gtk : !lk.have_ptk) return;
    bl = ccmp_decrypt(key, f, hl, body, bl, plain, NULL, NULL);
    if (bl < 0) { if (data_said++ < 5) say("a %s frame not decrypted", group ? "group" : "unicast"); return; }
    body = plain;
  } else if (lk.rsn && !(bl >= 8 && body[6] == 0x88 && body[7] == 0x8e))
    return;                                    /* (unprotected on a WPA2 network: only EAPOL) */
  if (bl < 8 || body[0] != 0xaa || body[1] != 0xaa || body[2] != 0x03) return;
  type = body[6] << 8 | body[7];
  if (bl - 8 + 14 > (int)sizeof eth) return;
  memcpy(eth, f + 4, 6);                       /* DA: A1 */
  memcpy(eth + 6, f + 16, 6);                  /* SA: A3 */
  eth[12] = (uint8_t)(type >> 8); eth[13] = (uint8_t)type;
  memcpy(eth + 14, body + 8, (size_t)(bl - 8));
  if (type == 0x888e) { eapol(eth, bl - 8 + 14); return; }
  if (lk.state != L_RUN) return;
  if (!data_in++) say("the first data frame from the network, to netd");
  pthread_mutex_lock(&qlock);
  if (rx_attached && fq_put(&rxq, eth, bl - 8 + 14) == 0) pthread_cond_signal(&rx_ready);
  pthread_mutex_unlock(&qlock);
}

/* ---- joining and leaving ---- */

/* the link left: a deauthentication first if asked (and associated);
   the BSSID cleared, the chip on hold: nothing left sending */
static void leave(struct ath5k_hw *ah, int deauth)
{
  if (lk.state == L_IDLE) return;
  if (deauth && lk.state >= L_ASSOC && !on_hold) {
    send_deauth(ah, 3);
    tx_drain(ah);
    say("left the network (a deauthentication sent)");
  }
  if (!on_hold) {
    eth_broadcast_addr(ah->common.curbssid);
    ah->common.curaid = 0;
    ath5k_hw_set_bssid(ah);
    ath5k_stop(ah);
  }
  pthread_mutex_lock(&qlock);
  lk.state = L_IDLE;
  lk.have_ptk = lk.have_gtk = 0;
  memset(lk.tk, 0, sizeof lk.tk);
  memset(lk.gtk, 0, sizeof lk.gtk);
  rxq.n = txq_eth.n = 0;
  pthread_mutex_unlock(&qlock);
}

/* wait (polling) for a flag, up to ms */
static int wait_flag(struct ath5k_hw *ah, volatile int * flag, int ms)
{
  long long end = now_us() + ms * 1000LL;
  while (!*flag && !lk.lost && now_us() < end) {
    rx_poll(ah);
    tx_poll(ah);
    mynos_sleep(1000);
  }
  return *flag ? 0 : -1;
}

static void want(const char * why, char * err, int errlen) { snprintf(err, (size_t)errlen, "%s", why); say("join: %s", why); }

/* the network named, its strongest access point: 0 joined, or -1 and
   why (its name never logged) */
static int join(struct ath5k_hw *ah, const char * ssid, const char * pass, char * err, int errlen)
{
  int i, k, found = -1, r;
  long long t0 = now_us();
  leave(ah, 1);
  for (k = 0; k < 2 && found < 0; k++) {
    if (k == 1 || !nbss || now_us() - scanned_at > SCAN_OLD_US) {
      r = scan(ah);
      if (r < 0) { want("the scan failed", err, errlen); return -1; }
    }
    pthread_mutex_lock(&qlock);
    for (i = 0; i < nbss; i++)
      if (!strcmp(bsses[i].ssid, ssid) && bsses[i].channel >= 1 && bsses[i].channel <= NCHAN &&
          (found < 0 || bsses[i].rssi > bsses[found].rssi)) found = i;
    if (found >= 0) lk.b = bsses[found];
    pthread_mutex_unlock(&qlock);
  }
  if (found < 0) { want("the network is not in range", err, errlen); return -1; }
  snprintf(lk.ssid, sizeof lk.ssid, "%s", ssid);
  lk.rsn = lk.b.secured == 2;
  if (lk.b.secured == 1) { want("the network is not WPA2 (WEP or WPA1): not supported", err, errlen); return -1; }
  if (lk.rsn && !lk.b.psk) { want("the network's WPA2 is not PSK (802.1X or SAE): not supported", err, errlen); return -1; }
  if (lk.rsn && !pass[0]) { want("the network needs a passphrase", err, errlen); return -1; }
  if (lk.rsn && lk.b.group != 4) { want("the network's group cipher is not CCMP (TKIP): not supported", err, errlen); return -1; }
  say("join: network %d, channel %d, %d dBm, %s%s%s, beacon %u TU, DTIM %u, %d rates (basic lowest %d.%d Mb/s)",
      found + 1, lk.b.channel, lk.b.rssi, lk.rsn ? "WPA2-PSK" : "open", lk.b.wmm ? ", WMM" : "",
      lk.b.ht ? ", HT (legacy rates here)" : "", lk.b.bintval, lk.b.dtim_period, lk.b.nrates,
      rates[mgmt_rate()].kbps / 1000, rates[mgmt_rate()].kbps % 1000 / 100);
  if (lk.rsn) wpa_start(ssid, pass, hw.common.macaddr, lk.b.group);
  lk.rssi = lk.b.rssi;
  lk.aid = 0;
  lk.lost = 0;
  lk.chan = lk.b.channel - 1;
  data_rate = rate_upto(RATE_24M);
  ok_run = fail_run = 0;
  tx_ok = tx_fail = 0;
  /* the channel; the BSSID for the MAC's filter (mac80211-ops.c's
     ath5k_bss_info_changed: ath5k_hw_set_bssid), beacons kept for the
     link's watch */
  scan_ch = lk.b.channel;
  if (ath5k_reset(ah, lk.chan) < 0) {
    ath5k_stop(ah);
    want("the chip did not take the channel", err, errlen);
    return -1;
  }
  memcpy(ah->common.curbssid, lk.b.bssid, 6);
  ah->common.curaid = 0;
  ath5k_hw_set_bssid(ah);
  pthread_mutex_lock(&qlock);
  lk.state = L_AUTH;
  lk.last_beacon = now_us();
  pthread_mutex_unlock(&qlock);
  say("join: on channel %d, TX power %d dBm asked (%d to %d quarter dB), noise floor %d dBm", lk.b.channel,
      ah->ah_txpower.txp_requested, ah->ah_txpower.txp_min_pwr, ah->ah_txpower.txp_max_pwr, ah->ah_noise_floor);
  for (i = 0, lk.got_probe = 0; i < 2 && !lk.got_probe; i++) {      /* (an active probe: the AP there) */
    if (send_probe(ah) < 0) say("join: the probe request not queued");
    wait_flag(ah, &lk.got_probe, 60);
  }
  say("join: probe %s (TX: %d acknowledged, %d not)", lk.got_probe ? "answered" : "not answered (going on: its beacons were heard)",
      tx_ok, tx_fail);
  for (i = 0, lk.got_auth = 0; i < 4 && !lk.got_auth && !lk.lost; i++) {
    send_auth(ah);
    wait_flag(ah, &lk.got_auth, 300);
  }
  if (!lk.got_auth || lk.auth_status) {
    snprintf(err, (size_t)errlen, lk.got_auth ? "the access point refused the authentication (status %d)" :
             "no answer from the access point", lk.auth_status);
    say("join: %s (TX: %d acknowledged, %d not; AR5K_QCU_TXE %08x)", err, tx_ok, tx_fail,
        ath5k_hw_reg_read(ah, AR5K_QCU_TXE));
    note_registers(ah, "after the authentication failed");
    leave(ah, 0);
    return -1;
  }
  say("join: authenticated (open system)");
  lk.state = L_ASSOC;
  for (i = 0, lk.got_assoc = 0; i < 4 && !lk.got_assoc && !lk.lost; i++) {
    send_assoc(ah);
    wait_flag(ah, &lk.got_assoc, 500);
  }
  if (!lk.got_assoc || lk.assoc_status) {
    leave(ah, 1);
    snprintf(err, (size_t)errlen, lk.got_assoc ? "the access point refused the association (status %d)" :
             "no answer to the association", lk.assoc_status);
    say("join: %s", err);
    return -1;
  }
  ah->common.curaid = lk.aid;
  ath5k_hw_set_bssid(ah);
  say("join: associated (AID %u) in %lld ms", lk.aid, (now_us() - t0) / 1000);
  lk.state = L_KEYS;
  if (lk.rsn) {
    long long end = now_us() + 8000000LL;
    while (!(lk.have_ptk && lk.have_gtk) && !lk.lost && now_us() < end) {
      rx_poll(ah);
      tx_poll(ah);
      mynos_sleep(1000);
    }
    if (!(lk.have_ptk && lk.have_gtk)) {
      leave(ah, 1);
      want(lk.have_ptk ? "no group key from the access point" : "the WPA2 handshake failed (a wrong passphrase?)", err, errlen);
      return -1;
    }
    say("join: the keys installed (CCMP on the host, ccmp.c: the chip's key cache later)");
  }
  pthread_mutex_lock(&qlock);
  lk.state = L_RUN;
  lk.count++;
  lk.last_beacon = now_us();
  pthread_mutex_unlock(&qlock);
  data_in = 0;
  say("join: connected in %lld ms: the link is up (netd's DHCP next)", (now_us() - t0) / 1000);
  return 0;
}

/* ---- wifi/1, as athd, iwmd and wifid serve it: "wifi" (0 the MAC
   address, 1 send a frame, 2 the status, 4 the signal, 8 on, asked),
   "wifirx" (3 the frames), "wifictl" (5 scan: the networks, each name
   once, its strongest; 6 join, remembered in /etc/secrets/wifi.env; 7
   disconnect; 8 on or off). The main thread alone speaks to the chip:
   what is asked is handed to it under qlock. ---- */

enum { OP_NONE, OP_SCAN, OP_JOIN, OP_LEAVE, OP_ON, OP_OFF };
static pthread_cond_t op_cond = PTHREAD_COND_INITIALIZER, op_done = PTHREAD_COND_INITIALIZER;
static int op, op_result, ctl_port = -1, enabled = 1, dead;
static char op_ssid[33], op_pass[65], op_error[128];
static int want_join;
static long long next_join;

#define ENV_FILE "/etc/secrets/wifi.env"

static void led_update(struct ath5k_hw *ah)
{
  led_set(ah, enabled && rfkill_blocked(ah) != 1);
}

static void read_env(void)
{
  FILE * f = fopen(ENV_FILE, "r");
  char line[160];
  if (!f) return;
  while (fgets(line, sizeof line, f)) {
    char * v = strchr(line, '=');
    size_t n;
    if (!v) continue;
    *v++ = 0;
    n = strlen(v);
    while (n && (v[n - 1] == '\n' || v[n - 1] == '\r')) v[--n] = 0;
    if (!strcmp(line, "SSID")) snprintf(env_ssid, sizeof env_ssid, "%s", v);
    else if (!strcmp(line, "PASSPHRASE")) snprintf(env_pass, sizeof env_pass, "%s", v);
    else if (!strcmp(line, "ENABLED")) enabled = strcmp(v, "0") != 0;
  }
  memset(line, 0, sizeof line);
  fclose(f);
}

static void write_env(void)
{
  FILE * f = fopen(ENV_FILE, "w");
  if (!f) { say(ENV_FILE " not written"); return; }
  fprintf(f, "SSID=%s\nPASSPHRASE=%s\n", env_ssid, env_pass);
  if (!enabled) fprintf(f, "ENABLED=0\n");
  fclose(f);
}

static void deadline(struct timespec * t, int ms)
{
  clock_gettime(CLOCK_REALTIME, t);
  t->tv_nsec += (long)ms % 1000 * 1000000L;
  t->tv_sec += ms / 1000 + t->tv_nsec / 1000000000L;
  t->tv_nsec %= 1000000000L;
}

/* an operation for the main thread, waited for (a minute at most) */
static int operate(int what, const char * ssid, const char * pass, char * err, int errlen)
{
  struct timespec t;
  int r;
  pthread_mutex_lock(&qlock);
  while (op != OP_NONE) pthread_cond_wait(&op_done, &qlock);
  op = what;
  snprintf(op_ssid, sizeof op_ssid, "%s", ssid ? ssid : "");
  snprintf(op_pass, sizeof op_pass, "%s", pass ? pass : "");
  op_error[0] = 0;
  pthread_cond_broadcast(&op_cond);
  deadline(&t, 60000);
  while (op == what && pthread_cond_timedwait(&op_done, &qlock, &t) == 0) ;
  if (op == what) { r = -1; snprintf(err, (size_t)errlen, "the Wi-Fi did not answer"); }
  else { r = op_result; snprintf(err, (size_t)errlen, "%s", op_error); }
  pthread_mutex_unlock(&qlock);
  return r;
}

static int valid_text(const char * s, unsigned int n, unsigned int lo, unsigned int hi, int ascii)
{
  unsigned int i;
  if (n < lo || n > hi) return 0;
  for (i = 0; i < n; i++) {
    unsigned char c = (unsigned char)s[i];
    if (c < 32 || c == 127 || (ascii && c > 126)) return 0;
  }
  return 1;
}

static void serve(wire_reader * r, wire_writer * w, int ctl)
{
  long long k = wire_get_int(r);
  char err[128];
  if (r->error) { wire_reply_error(w, "invalid: wifi speaks wifi/1"); return; }
  if (k == 0) {
    wire_reply_ok(w);
    wire_put_string(w, (const char *)hw.common.macaddr, 6);
  } else if (k == 1) {
    unsigned int n;
    const char * f = wire_get_string(r, &n);
    int e;
    if (r->error || n < 14 || n > QFRAME) { wire_reply_error(w, "invalid: a frame"); return; }
    pthread_mutex_lock(&qlock);
    e = lk.state == L_RUN ? fq_put(&txq_eth, (const unsigned char *)f, (int)n) : 0;
    pthread_cond_broadcast(&op_cond);
    pthread_mutex_unlock(&qlock);
    if (e) wire_reply_error(w, "busy: the queue is full");
    else wire_reply_ok(w);
  } else if (k == 2) {
    pthread_mutex_lock(&qlock);
    wire_reply_ok(w);
    wire_put_int(w, lk.state == L_RUN);
    wire_put_cstring(w, lk.state == L_RUN ? lk.ssid : "");
    pthread_mutex_unlock(&qlock);
  } else if (k == 4) {
    wire_reply_ok(w);
    wire_put_int(w, lk.state == L_RUN && lk.rssi > -256 ? lk.rssi : 0);
  } else if (k == 3) {
    static unsigned char out[16384], fr[QFRAME];
    struct timespec t;
    long long ms = wire_get_int(r);
    int used = 0, n;
    if (ms < 0 || ms > 10000) ms = 1000;
    deadline(&t, (int)ms);
    pthread_mutex_lock(&qlock);
    rx_attached = 1;
    while (!rxq.n && pthread_cond_timedwait(&rx_ready, &qlock, &t) == 0) ;
    while (rxq.n && used + 2 + rxq.len[rxq.head] <= (int)sizeof out) {
      n = fq_get(&rxq, fr);
      out[used] = (unsigned char)n; out[used + 1] = (unsigned char)(n >> 8);
      memcpy(out + used + 2, fr, (size_t)n);
      used += 2 + n;
    }
    pthread_mutex_unlock(&qlock);
    wire_reply_ok(w);
    wire_put_string(w, (const char *)out, (unsigned int)used);
  } else if (k == 8) {
    long long v = wire_get_int(r);
    if (r->error || (v != -1 && !ctl) || (v != -1 && v != 0 && v != 1)) { wire_reply_error(w, "invalid: 1 on, 0 off, -1 asked (on wifictl)"); return; }
    if (v != -1) operate(v ? OP_ON : OP_OFF, NULL, NULL, err, sizeof err);
    wire_reply_ok(w);
    wire_put_int(w, enabled);
  } else if (ctl && k == 5) {
    int i, j, n = 0;
    static int keep[MAX_BSS];
    if (operate(OP_SCAN, NULL, NULL, err, sizeof err) < 0) { wire_reply_error(w, err[0] ? err : "the scan failed"); return; }
    pthread_mutex_lock(&qlock);
    for (i = 0; i < nbss; i++) {               /* named ones, each name once: its strongest */
      if (!bsses[i].ssid[0]) continue;
      for (j = 0; j < n; j++) if (!strcmp(bsses[keep[j]].ssid, bsses[i].ssid)) break;
      if (j == n) keep[n++] = i;
      else if (bsses[i].rssi > bsses[keep[j]].rssi) keep[j] = i;
    }
    wire_reply_ok(w);
    wire_put_int(w, n);
    for (j = 0; j < n; j++) {
      wire_put_cstring(w, bsses[keep[j]].ssid);
      wire_put_int(w, bsses[keep[j]].channel);
      wire_put_int(w, bsses[keep[j]].rssi > -256 ? bsses[keep[j]].rssi : 0);
      wire_put_int(w, bsses[keep[j]].secured);
    }
    pthread_mutex_unlock(&qlock);
  } else if (ctl && k == 6) {
    unsigned int sn, pn;
    char ssid[33], pass[65];
    const char * sp = wire_get_string(r, &sn), * pp = wire_get_string(r, &pn);
    if (r->error || !valid_text(sp, sn, 1, 32, 0)) { wire_reply_error(w, "invalid: a network's name is 1 to 32 bytes"); return; }
    if (pn && !valid_text(pp, pn, 8, 63, 1)) { wire_reply_error(w, "invalid: a WPA2 passphrase is 8 to 63 characters"); return; }
    memcpy(ssid, sp, sn); ssid[sn] = 0;
    memcpy(pass, pp, pn); pass[pn] = 0;
    if (operate(OP_JOIN, ssid, pass, err, sizeof err) < 0) wire_reply_error(w, err);
    else wire_reply_ok(w);
    memset(pass, 0, sizeof pass);
  } else if (ctl && k == 7) {
    if (operate(OP_LEAVE, NULL, NULL, err, sizeof err) < 0) wire_reply_error(w, err);
    else wire_reply_ok(w);
  } else
    wire_reply_error(w, "invalid: wifi speaks wifi/1");
}

static void * listener(void * arg)
{
  int port = (int)(long)arg;
  for (;;) {
    mynos_msg_t * m;
    wire_reader r;
    wire_writer w;
    int ch = mynos_listenPort(port);
    if (ch < 0) continue;
    if (mynos_recv(ch, &m, 0, 1000) < 0) { mynos_freeChannel(ch); continue; }
    wire_reader_init(&r, m->start, m->size);
    wire_writer_init(&w);
    if (wire_check_protocol(&r, "wifi/1") != 0) wire_reply_error(&w, "invalid: wifi speaks wifi/1");
    else serve(&r, &w, port == ctl_port);
    if (!w.error) mynos_send(ch, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&m);
    mynos_freeChannel(ch);
  }
  return NULL;
}

static void start_services(void)
{
  pthread_t t;
  int p1 = mynos_registryRegister("wifi"), p2 = mynos_registryRegister("wifirx");
  ctl_port = mynos_registryRegister("wifictl");
  if (p1 < 0 || p2 < 0 || ctl_port < 0) { say("cannot register wifi, wifirx, wifictl (%d, %d, %d)", p1, p2, ctl_port); return; }
  pthread_create(&t, NULL, listener, (void *)(long)p1);
  pthread_create(&t, NULL, listener, (void *)(long)p2);
  pthread_create(&t, NULL, listener, (void *)(long)ctl_port);
  say("wifi/1 served: wifi, wifirx, wifictl");
}

/* the main thread's: what was asked, done */
static void do_asked(struct ath5k_hw *ah)
{
  int what, r = 0;
  char ssid[33], pass[65], err[128] = "";
  pthread_mutex_lock(&qlock);
  what = op;
  memcpy(ssid, op_ssid, sizeof ssid);
  memcpy(pass, op_pass, sizeof pass);
  pthread_mutex_unlock(&qlock);
  if (what == OP_NONE) return;
  if ((what == OP_SCAN || what == OP_JOIN) && dead) { r = -1; snprintf(err, sizeof err, "the Wi-Fi card failed (/var/hwinfo's ath5k.txt)"); }
  else if ((what == OP_SCAN || what == OP_JOIN) && !enabled) { r = -1; snprintf(err, sizeof err, "the Wi-Fi is off (wifi on)"); }
  else if (what == OP_SCAN && lk.state != L_IDLE) {
    say("scan: connected, the networks as last heard (a scan would leave the network's channel)");
  } else if (what == OP_SCAN) {
    r = scan(ah);
    if (r < 0) { dead = 1; snprintf(err, sizeof err, "the scan failed (/var/hwinfo's ath5k.txt)"); }
  } else if (what == OP_ON) {
    if (!enabled) { enabled = 1; write_env(); want_join = env_ssid[0] != 0; next_join = 0; say("the Wi-Fi turned on"); }
  } else if (what == OP_OFF) {
    want_join = 0;
    leave(ah, 1);
    if (enabled) { enabled = 0; write_env(); say("the Wi-Fi turned off"); }
  } else if (what == OP_LEAVE) { want_join = 0; leave(ah, 1); }
  else {                                       /* join: remembered if it worked */
    want_join = 0;
    r = join(ah, ssid, pass, err, sizeof err);
    if (r == 0) {
      want_join = 1;
      if (strcmp(env_ssid, ssid) || strcmp(env_pass, pass)) {
        snprintf(env_ssid, sizeof env_ssid, "%s", ssid);
        snprintf(env_pass, sizeof env_pass, "%s", pass);
        write_env();
      }
    }
  }
  memset(pass, 0, sizeof pass);
  pthread_mutex_lock(&qlock);
  memset(op_pass, 0, sizeof op_pass);
  op_result = r;
  snprintf(op_error, sizeof op_error, "%s", err);
  op = OP_NONE;
  pthread_cond_broadcast(&op_done);
  pthread_mutex_unlock(&qlock);
}

/* netd's frames, queued, to the AP */
static void send_queued(struct ath5k_hw *ah)
{
  static unsigned char fr[QFRAME];
  int n;
  for (;;) {
    pthread_mutex_lock(&qlock);
    n = fq_get(&txq_eth, fr);
    pthread_mutex_unlock(&qlock);
    if (n < 0) break;
    if (lk.state == L_RUN) send_eth(ah, fr, n, 0);
  }
}

/* the link watched: its beacons (3 s without one: lost), the AP's
   deauthentication; a word each minute on what went and came */
static void watch_link(struct ath5k_hw *ah)
{
  static long long next_said;
  if (lk.state != L_RUN) return;
  if (now_us() - lk.last_beacon > 3000000LL) {
    say("the access point's beacons lost for 3 s: disconnected");
    lk.lost = -2;
  }
  if (now_us() >= next_said) {
    if (next_said) say("link: %d dBm, data rate %d.%d Mb/s, TX %d acknowledged, %d not; %u frames received, noise floor %d",
                       lk.rssi, rates[data_rate].kbps / 1000, rates[data_rate].kbps % 1000 / 100, tx_ok, tx_fail,
                       ah->stats.rx_all_count, ah->ah_noise_floor);
    next_said = now_us() + 60000000LL;
  }
}

/* ---- main ---- */

static int is_valid_ether_addr(const u8 *a)
{
  return !(a[0] & 1) && (a[0] | a[1] | a[2] | a[3] | a[4] | a[5]);
}

int main(void)
{
  struct ath5k_hw *ah = &hw;                    /* (reg.h's AR5K_EEPROM_STATUS reads ah) */
  char dir[200], path[240];
  u8 mac[ETH_ALEN];
  u32 sub;
  int r, csz;
#if !defined __x86_64__ && !defined __i386__
  /* (PCI cards on the PC only) */
  return MYNOS_EXIT_NO_DEVICE;
#endif
  if (find_card() < 0) return MYNOS_EXIT_NO_DEVICE;     /* (no ath5k card: nothing to do) */
  if (mynos_hwinfoDir(dir, sizeof dir) == 0) {
    snprintf(path, sizeof path, "%s/ath5k.txt", dir);
    trace = fopen(path, "w");
  }
  sub = pci_read32(pci_bus, pci_dev, pci_fn, 0x2C);
  pci_subvendor = sub & 0xFFFF;
  pci_subdevice = sub >> 16;
  say("Atheros %s (168c:%04x, subsystem %04x:%04x, revision %02x) at %02x:%02x.%x, interrupt line %u", card_name,
      hw.devid, pci_subvendor, pci_subdevice, pci_read32(pci_bus, pci_dev, pci_fn, 8) & 0xFF,
      pci_bus, pci_dev, pci_fn, pci_read32(pci_bus, pci_dev, pci_fn, 0x3C) & 0xFF);
  if (ath5k_pci_setup() < 0) { say("stopped at PCI"); return 1; }
  pci_diag("after the setup");

  /* ath5k_pci_probe's and ath5k_init_ah's */
  hw.pdev = &pdev;
  hw.opmode = NL80211_IFTYPE_STATION;
  hw.common.ah = &hw;
  hw.common.priv = &hw;
  hw.common.bus_ops = &ath_pci_bus_ops;
  hw.common.clockrate = 40;
  ath5k_read_cachesize(&hw.common, &csz);
  hw.common.cachelsz = (u16)(csz << 2);
  say("AR5K_SREV %08x, AR5K_PCICFG %08x, AR5K_SLEEP_CTL %08x, AR5K_RESET_CTL %08x (before the wakeup)",
      ath5k_hw_reg_read(&hw, AR5K_SREV), ath5k_hw_reg_read(&hw, AR5K_PCICFG), ath5k_hw_reg_read(&hw, AR5K_SLEEP_CTL),
      ath5k_hw_reg_read(&hw, AR5K_RESET_CTL));
  if (ath5k_hw_reg_read(&hw, AR5K_SREV) == 0xFFFFFFFF) { say("stopped: the chip does not answer (AR5K_SREV all ones)"); return 1; }

  r = ath5k_hw_init(&hw);
  say("Atheros AR%s chip (MAC srev 0x%x, version %x; PHY 0x%x); radio %s (5 GHz revision 0x%x, %s; 2 GHz revision 0x%x)%s",
      ath5k_chip_name(0, (u16)hw.ah_mac_srev), hw.ah_mac_srev, hw.ah_mac_version, hw.ah_phy_revision,
      radio_name(hw.ah_radio), hw.ah_radio_5ghz_revision, ath5k_chip_name(1, hw.ah_radio_5ghz_revision),
      hw.ah_radio_2ghz_revision, hw.ah_single_chip ? ", single chip" : "");
  if (r != 0) {
    say("stopped: ath5k_hw_init failed (%d): AR5K_PCICFG %08x AR5K_SLEEP_CTL %08x AR5K_RESET_CTL %08x AR5K_EEPROM_STATUS %08x",
        r, ath5k_hw_reg_read(&hw, AR5K_PCICFG), ath5k_hw_reg_read(&hw, AR5K_SLEEP_CTL),
        ath5k_hw_reg_read(&hw, AR5K_RESET_CTL), ath5k_hw_reg_read(&hw, AR5K_EEPROM_STATUS));
    if (trace) fclose(trace);
    return 1;
  }
  hw.common.regulatory.current_rd = hw.ah_capabilities.cap_eeprom.ee_regdomain;
  say_eeprom(&hw);
  say_caps(&hw);
  if (ath5k_pci_eeprom_read_mac(&hw, mac) != 0 || !is_valid_ether_addr(mac)) {
    int i;
    for (i = 0; i < ETH_ALEN; i++) mac[i] = (u8)(rand() ^ (now_us() >> (3 * i)));
    mac[0] = (u8)((mac[0] & 0xfe) | 0x02);
    say("MAC address: none in the EEPROM: a random local one, %s", masked(mac));
  } else
    say("MAC address from the EEPROM: %s", masked(mac));
  ath5k_hw_set_lladdr(&hw, mac);
  if (hw.ah_radio != AR5K_RF2425 || hw.ah_version != AR5K_AR5212) {
    ath5k_hw_on_hold(&hw);
    say("stage 1 done; the radio (stage 2) is the RF2425's alone so far (this one: %s): the chip left on hold",
        radio_name(hw.ah_radio));
    if (trace) fclose(trace);
    return 0;
  }
  say("stage 1 done: the chip woken, its EEPROM read");
  ath5k_init_leds(pci_subvendor, pci_subdevice);

  /* stages 2 and 3: a station (ath5k_init's bands and queue,
     ath5k_start's reset), a first scan; then what is asked, and the
     network in /etc/secrets/wifi.env joined, as athd does */
  ath5k_setup_bands(&hw);
  hw.nvifs = 1;                                 /* (one station: mac80211's add_interface) */
  eth_broadcast_addr(hw.common.curbssid);
  hw.ah_txpower.txp_requested = CHAN_MAX_POWER;   /* (mac80211's power_level, ath5k_config's) */
  rx_filter = AR5K_RX_FILTER_UCAST | AR5K_RX_FILTER_BCAST | AR5K_RX_FILTER_MCAST | AR5K_RX_FILTER_BEACON;
  read_env();
  say("stage 2: %s rates, TX power %d dBm asked; a passive scan of channels 1 to 13, %d ms each",
      hw.sbands[NL80211_BAND_2GHZ].n_bitrates == 12 ? "11g's twelve" : "11b's four", CHAN_MAX_POWER, DWELL_MS);
  r = ath5k_rx_init(&hw);
  if (r == 0) r = ath5k_tx_init(&hw);
  if (r == 0) r = scan(&hw);
  if (r < 0) {
    ath5k_stop(&hw);
    say("stopped: stage 2 failed (%d resets, %d failed; /var/hwinfo's ath5k.txt has the registers)", resets, reset_fails);
    if (trace) fclose(trace);
    return 1;
  }
  say("stage 2 done: %d networks heard", nbss);
  start_services();
  if (!enabled) say("the Wi-Fi is off (" ENV_FILE "'s ENABLED=0; wifi on)");
  else if (env_ssid[0]) { say("%s: a network to join%s", ENV_FILE, env_pass[0] ? ", with a passphrase" : ", open"); want_join = 1; }
  else say("no network to join (wifi connect NAME PASSPHRASE)");
  for (;;) {                                    /* (the link's frames, what is asked, the joins) */
    struct timespec t;
    if (lk.state != L_IDLE && !on_hold) {
      rx_poll(&hw);
      tx_poll(&hw);
      send_queued(&hw);
      watch_link(&hw);
      if (lk.state == L_RUN) calibrate(&hw);
      if (need_reset && !on_hold) {
        need_reset = 0;
        if (ath5k_reset(&hw, cur_chan) < 0) lk.lost = -4;
      }
    }
    do_asked(&hw);
    {
      static long long next_led;
      if (now_us() >= next_led) { next_led = now_us() + 1000000LL; led_update(&hw); }
    }
    if (lk.lost && lk.state != L_IDLE) {        /* (dropped by the AP, its beacons lost: joined again soon) */
      leave(&hw, 0);
      lk.lost = 0;
      next_join = now_us() + 3000000LL;
    }
    if (want_join && enabled && lk.state == L_IDLE && now_us() >= next_join) {
      char err[128];
      if (join(&hw, env_ssid, env_pass, err, sizeof err) < 0) next_join = now_us() + 20000000LL;
    }
    pthread_mutex_lock(&qlock);                 /* (asleep till asked, or a frame to send: 2 ms at most joined) */
    if (op == OP_NONE && !txq_eth.n) {
      deadline(&t, lk.state != L_IDLE ? 2 : 20);
      pthread_cond_timedwait(&op_cond, &qlock, &t);
    }
    pthread_mutex_unlock(&qlock);
  }
  return 0;
}
