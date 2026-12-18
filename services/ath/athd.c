/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  Ported from Linux's drivers/net/wireless/ath/ath9k (Linux 7.4-rc7,
  commit 93204efc, 2026-12-17: tmp/linux-ath's `git log -1`): hw.c's
  attach and power, pci.c, eeprom.c and recv.c's EDMA here; hw.c's reset,
  ar9003_eeprom.c, ar9003_hw.c, ar9003_phy.c, ar9003_calib.c, calib.c and
  mac.c in files of their own; whose notice follows; their names
  (ath9k_hw_*, ath_pci_*, ath_rx_*) kept where the code is theirs.

  Copyright (c) 2008-2011 Atheros Communications Inc.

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

/*
 * athd: a PC's Atheros Wi-Fi, the AR9003 family as Linux's ath9k drives
 * it; first the AR9485 (168c:0032), the Acer TravelMate P253-M's
 * (subsystem 11ad:6617). The other AR9003 PCIe cards ath9k's pci.c lists
 * (AR9300, AR9580, AR9462, AR9565, AR1111) are taken too, untried. A soft
 * MAC without firmware: the host programs the MAC, the baseband and the
 * radio through the registers of BAR0. Polled: no interrupt (INTx off).
 *
 * So far (stages 1 and 2 of mynos-u03m):
 *   1. the card on PCI: brought to D0, its memory and bus mastering on,
 *      BAR0 mapped;
 *   2. the chip's revision (AR_SREV: macVersion, macRev), its power-on
 *      reset and its waking (ath9k_hw_set_reset_reg,
 *      ath9k_hw_set_power_awake), the register test;
 *   3. its EEPROM restored as ar9003_eeprom.c does (the EEPROM, else the
 *      OTP; the compressed blocks over a reference template): the MAC
 *      address, the bands, the chains, the regulatory domain;
 *   4. (stage 2, the AR9485 alone) the RF kill switch read; a full reset
 *      onto channel 1 as ath9k_hw_reset does it (the AR9485's initial
 *      values, the synthesizer, the EEPROM's board values, the AGC, TX
 *      IQ and carrier leak calibrations, the noise floor); the receive
 *      side (EDMA's two FIFOs of DMA buffers, their status polled, the
 *      filter for beacons); a passive scan of channels 1 to 13, 200 ms
 *      each, by the fast channel change: each network's BSSID, SSID,
 *      channel, signal and security; wifi/1 served as iwmd and wifid
 *      serve it (wifi scan, the Wi-Fi window), joining refused. Asleep
 *      between scans. Nothing is ever sent: no TX queue is set up.
 * Each step logged ("athd: "), and into /var/hwinfo/<processor>/ath.txt
 * with the EEPROM's base header, Linux's debugging lines and the
 * registers after the reset. Without such a card it ends at once.
 * Next: transmitting, joining with WPA2 (stage 3).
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
#include "athhw.h"

/* ---- the log ---- */

static FILE * trace;

static void say_line(int to_log, const char * fmt, va_list ap)
{
  char line[256];
  int n;
  vsnprintf(line, sizeof line, fmt, ap);
  n = (int)strlen(line);
  while (n > 0 && line[n - 1] == '\n') line[--n] = 0;
  if (to_log) mynos_log("athd: %s\n", line);
  if (trace) { fprintf(trace, "%s\n", line); fflush(trace); }
}

void athd_say(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(1, fmt, ap);
  va_end(ap);
}

/* a line for the /var/hwinfo file only (the EEPROM's details, Linux's
   debugging lines) */
void athd_note(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(0, fmt, ap);
  va_end(ap);
}

#define say athd_say
#define note athd_note

/* ---- time ---- */

long long athd_now_us(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

#define now_us athd_now_us

void udelay(long us)
{
  long long end = now_us() + us;
  while (now_us() < end) ;
}


/* ---- the registers ---- */

static struct ath_hw hw;

/* a register of BAR0; one past what was mapped read as all ones, said
   once (no access out of the mapping) */
u32 REG_READ(struct ath_hw *ah, u32 reg)
{
  static int said;
  if (reg + 4 > ah->regs_size) {
    if (!said++) say("register %05x past the %u KB mapped: read as ffffffff", reg, ah->regs_size >> 10);
    return 0xFFFFFFFF;
  }
  return *(volatile u32 *)(ah->regs + reg);
}

void REG_WRITE(struct ath_hw *ah, u32 reg, u32 val)
{
  static int said;
  if (reg + 4 > ah->regs_size) {
    if (!said++) say("register %05x past the %u KB mapped: not written", reg, ah->regs_size >> 10);
    return;
  }
  *(volatile u32 *)(ah->regs + reg) = val;
}

/* hw.c's: reg's bits under mask equal to val within timeout
   microseconds. MyNOS: the time is bounded too (twice the timeout and
   20 ms more), not only the number of reads: a card that does not
   answer makes each read slow */
bool ath9k_hw_wait(struct ath_hw *ah, u32 reg, u32 mask, u32 val, u32 timeout)
{
  int i;
  long long end = now_us() + 2LL * timeout + 20000;

  for (i = 0; i < (int)(timeout / AH_TIME_QUANTUM); i++) {
    if ((REG_READ(ah, reg) & mask) == val)
      return true;

    udelay(AH_TIME_QUANTUM);
    if (now_us() > end)
      break;
  }

  ath_dbg(ath9k_hw_common(ah), ANY,
          "timeout (%d us) on reg 0x%x: 0x%08x & 0x%08x != 0x%08x\n",
          timeout, reg, REG_READ(ah, reg), mask, val);

  return false;
}

/* ---- the card on PCI ---- */

static int pci_bus, pci_dev, pci_fn;
static u16 pci_subvendor, pci_subdevice;

/* ath9k's pci.c's AR9003 PCIe cards (the SoCs' IDs left out) */
static const struct {
  u16 devid;
  const char * name;
} ath_pci_ids[] = {
  { AR9300_DEVID_PCIE, "AR9300" },
  { AR9300_DEVID_AR9485_PCIE, "AR9485" },
  { AR9300_DEVID_AR9580, "AR9580" },
  { AR9300_DEVID_AR9462, "AR9462" },
  { AR9300_DEVID_AR9565, "AR9565" },
  { AR9485_DEVID_AR1111, "AR1111/AR9485" },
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
          for (k = 0; k < ARRAY_SIZE(ath_pci_ids); k++)
            if ((id >> 16) == ath_pci_ids[k].devid) {
              pci_bus = bus; pci_dev = dev; pci_fn = fn;
              hw.hw_version.devid = (u16)(id >> 16);
              card_name = ath_pci_ids[k].name;
              return 0;
            }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* (one function) */
      }
  return -1;
}

/* the offset of the card's capability id in its configuration space, or 0 */
static int pci_cap(int id)
{
  int p, n = 0;
  if (!(pci_read32(pci_bus, pci_dev, pci_fn, 4) & (1u << 20))) return 0;   /* (no capabilities) */
  p = pci_read32(pci_bus, pci_dev, pci_fn, 0x34) & 0xFC;
  while (p && n++ < 48) {
    unsigned int v = pci_read32(pci_bus, pci_dev, pci_fn, p);
    if ((int)(v & 0xFF) == id) return p;
    p = (v >> 8) & 0xFC;
  }
  return 0;
}

/* The card made ready as pcim_enable_device and ath_pci_probe make it:
   in D0, its BAR0's size found, the cache line size and the latency
   timer set, memory and bus mastering on (INTx off: polled), the
   RETRY_TIMEOUT register (0x41) cleared; BAR0 mapped. 0, or -1 */
static int ath_pci_setup(void)
{
  unsigned int cmd, bar, sz, size, v;
  uint64_t addr;
  int pm, d = 0, pages;

  pm = pci_cap(0x01);                           /* (power management) */
  if (pm) {
    v = pci_read32(pci_bus, pci_dev, pci_fn, pm + 4);
    d = v & 3;
    if (d) {                                    /* (D3hot after the firmware: to D0, 10 ms to wake) */
      pci_write32(pci_bus, pci_dev, pci_fn, pm + 4, v & ~3u);
      mdelay(10);
      say("PCI: power state D%d -> D%u", d, pci_read32(pci_bus, pci_dev, pci_fn, pm + 4) & 3);
    }
  }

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
  if ((v & 0xFF) == 0)                          /* (the cache line size: 64 bytes, in words) */
    pci_write8(pci_bus, pci_dev, pci_fn, 0x0C, 64 / 4);
  pci_write8(pci_bus, pci_dev, pci_fn, 0x0D, 0xa8);           /* (the latency timer) */

  pci_write32(pci_bus, pci_dev, pci_fn, 4, (cmd & ~0x1u) | 0x6 | 0x400);
  v = pci_read32(pci_bus, pci_dev, pci_fn, 0x40);
  if ((v & 0x0000ff00) != 0)
    pci_write32(pci_bus, pci_dev, pci_fn, 0x40, v & 0xffff00ff);

  say("PCI: command %04x -> %04x, power state D%d, cache line %u, latency timer %02x, BAR0 %08x (%u KB)",
      cmd, pci_read32(pci_bus, pci_dev, pci_fn, 4) & 0xFFFF, pm ? (int)(pci_read32(pci_bus, pci_dev, pci_fn, pm + 4) & 3) : -1,
      pci_read32(pci_bus, pci_dev, pci_fn, 0x0C) & 0xFF, (pci_read32(pci_bus, pci_dev, pci_fn, 0x0C) >> 8) & 0xFF,
      bar, size >> 10);
  (void)d;
  if (bar & 1) { say("BAR0 is an I/O port, not memory"); return -1; }
  if (addr == 0) { say("BAR0 not assigned by the firmware"); return -1; }
  if (size < 0x1000 || (size & (size - 1))) {   /* (an odd size: what the registers need, 128 KB) */
    say("BAR0's size read as %08x: taken as 128 KB", sz);
    size = 0x20000;
  }
  if (size > 0x80000) size = 0x80000;           /* (512 KB, the AR9003's whole register space) */
  addr = pci_cpu_address((unsigned long)addr);
  if (addr != (unsigned long)addr) { say("its registers at %llx: out of reach", (unsigned long long)addr); return -1; }
  pages = (int)(size / 4096);
  hw.regs = mynos_mapPhysical((unsigned long)addr, pages);
  if (!hw.regs) { say("cannot map its registers at %llx", (unsigned long long)addr); return -1; }
  hw.regs_size = size;
  say("registers at %llx, %u KB mapped", (unsigned long long)addr, size >> 10);
  return 0;
}

/* ---- pci.c's and eeprom.c's: the EEPROM's 16-bit words ---- */

/* pci.c's ath_pci_eeprom_read: a read of AR5416_EEPROM_OFFSET + off * 4
   starts it; AR_EEPROM_STATUS_DATA gives the word once not busy */
static bool ath_pci_eeprom_read(struct ath_hw *ah, u32 off, u16 *data)
{
  (void)REG_READ(ah, AR5416_EEPROM_OFFSET + (off << AR5416_EEPROM_S));

  if (!ath9k_hw_wait(ah,
                     AR_EEPROM_STATUS_DATA(ah),
                     AR_EEPROM_STATUS_DATA_BUSY |
                     AR_EEPROM_STATUS_DATA_PROT_ACCESS, 0,
                     AH_WAIT_TIMEOUT)) {
    return false;
  }

  *data = MS(REG_READ(ah, AR_EEPROM_STATUS_DATA(ah)),
             AR_EEPROM_STATUS_DATA_VAL);

  return true;
}

/* eeprom.c's: a PCI card's words are its bus's (no NVMEM, no EEPROM file) */
bool ath9k_hw_nvram_read(struct ath_hw *ah, u32 off, u16 *data)
{
  bool ret;

  ret = ath_pci_eeprom_read(ah, off, data);

  if (!ret)
    ath_dbg(ath9k_hw_common(ah), EEPROM,
            "unable to read eeprom region at offset %u\n", off);

  return ret;
}

/* ---- hw.c's: the chip's revision ---- */

static bool ath9k_hw_read_revisions(struct ath_hw *ah)
{
  u32 srev;
  u32 val;

  /* (the SoCs' IDs, which have no AR_SREV to read, are not taken) */

  srev = REG_READ(ah, AR_SREV(ah));

  if (srev == 0xFFFFFFFF) {
    ath_err(ath9k_hw_common(ah),
            "Failed to read SREV register");
    return false;
  }

  val = srev & AR_SREV_ID(ah);

  if (val == 0xFF) {
    val = srev;
    ah->hw_version.macVersion =
      (val & AR_SREV_VERSION2) >> AR_SREV_TYPE2_S;
    ah->hw_version.macRev = MS(val, AR_SREV_REVISION2);

    if (AR_SREV_9462(ah) || AR_SREV_9565(ah))
      ah->is_pciexpress = true;
    else
      ah->is_pciexpress = (val &
                           AR_SREV_TYPE2_HOST_MODE) ? 0 : 1;
  } else {
    if (!AR_SREV_9100(ah))
      ah->hw_version.macVersion = MS(val, AR_SREV_VERSION);

    ah->hw_version.macRev = val & AR_SREV_REVISION;

    if (ah->hw_version.macVersion == AR_SREV_VERSION_5416_PCIE)
      ah->is_pciexpress = true;
  }

  say("AR_SREV %08x: macVersion %#x, macRev %#x, %s", srev,
      ah->hw_version.macVersion, ah->hw_version.macRev,
      ah->is_pciexpress ? "PCI Express" : "not PCI Express");
  return true;
}

static struct {
  u32 version;
  const char * name;
} ath_mac_bb_names[] = {
  /* Devices with external radios */
  { AR_SREV_VERSION_5416_PCI,  "5416" },
  { AR_SREV_VERSION_5416_PCIE, "5418" },
  { AR_SREV_VERSION_9100,      "9100" },
  { AR_SREV_VERSION_9160,      "9160" },
  /* Single-chip solutions */
  { AR_SREV_VERSION_9280,      "9280" },
  { AR_SREV_VERSION_9285,      "9285" },
  { AR_SREV_VERSION_9287,      "9287" },
  { AR_SREV_VERSION_9271,      "9271" },
  { AR_SREV_VERSION_9300,      "9300" },
  { AR_SREV_VERSION_9330,      "9330" },
  { AR_SREV_VERSION_9340,      "9340" },
  { AR_SREV_VERSION_9485,      "9485" },
  { AR_SREV_VERSION_9462,      "9462" },
  { AR_SREV_VERSION_9550,      "9550" },
  { AR_SREV_VERSION_9565,      "9565" },
  { AR_SREV_VERSION_9531,      "9531" },
  { AR_SREV_VERSION_9561,      "9561" },
};

/* the MAC/BB's name, "????" if unknown */
static const char *ath9k_hw_mac_bb_name(u32 mac_bb_version)
{
  unsigned int i;

  for (i = 0; i < ARRAY_SIZE(ath_mac_bb_names); i++) {
    if (ath_mac_bb_names[i].version == mac_bb_version) {
      return ath_mac_bb_names[i].name;
    }
  }

  return "????";
}

/* ---- hw.c's: reset and power ---- */

/* the register test: AR_STA_ID0 written and read back, then restored */
static bool ath9k_hw_chip_test(struct ath_hw *ah)
{
  struct ath_common *common = ath9k_hw_common(ah);
  u32 regAddr[2] = { AR_STA_ID0 };
  u32 regHold[2];
  static const u32 patternData[4] = {
    0x55555555, 0xaaaaaaaa, 0x66666666, 0x99999999
  };
  int i, j, loop_max;

  if (!AR_SREV_9300_20_OR_LATER(ah)) {
    loop_max = 2;
    regAddr[1] = AR_PHY_BASE + (8 << 2);
  } else
    loop_max = 1;

  for (i = 0; i < loop_max; i++) {
    u32 addr = regAddr[i];
    u32 wrData, rdData;

    regHold[i] = REG_READ(ah, addr);
    for (j = 0; j < 0x100; j++) {
      wrData = (j << 16) | j;
      REG_WRITE(ah, addr, wrData);
      rdData = REG_READ(ah, addr);
      if (rdData != wrData) {
        ath_err(common,
                "address test failed addr: 0x%08x - wr:0x%08x != rd:0x%08x\n",
                addr, wrData, rdData);
        return false;
      }
    }
    for (j = 0; j < 4; j++) {
      wrData = patternData[j];
      REG_WRITE(ah, addr, wrData);
      rdData = REG_READ(ah, addr);
      if (wrData != rdData) {
        ath_err(common,
                "address test failed addr: 0x%08x - wr:0x%08x != rd:0x%08x\n",
                addr, wrData, rdData);
        return false;
      }
    }
    REG_WRITE(ah, regAddr[i], regHold[i]);
  }
  udelay(100);

  return true;
}

/* what athd keeps of ath9k_hw_init_defaults */
static void ath9k_hw_init_defaults(struct ath_hw *ah)
{
  struct ath_regulatory *regulatory = &ah->regulatory;

  regulatory->power_limit = MAX_COMBINED_POWER;

  ah->hw_version.magic = AR5416_MAGIC;
  ah->hw_version.subvendorid = 0;

  ah->sta_id1_defaults = AR_STA_ID1_CRPT_MIC_ENABLE |
                         AR_STA_ID1_MCAST_KSRCH;

  ah->slottime = 9;
  ah->globaltxtimeout = (u32) -1;
  ah->power_mode = ATH9K_PM_UNDEFINED;
}

/* a warm or cold reset of the MAC through AR_RTC_RC (the AR9003 path;
   the AR9100's and the AR9330's left out: not PCI cards) */
static bool ath9k_hw_set_reset(struct ath_hw *ah, int type)
{
  u32 rst_flags;
  u32 tmpReg;

  if (AR_SREV_9300_20_OR_LATER(ah)) {
    REG_WRITE(ah, AR_WA(ah), ah->WARegVal);
    udelay(10);
  }

  REG_WRITE(ah, AR_RTC_FORCE_WAKE(ah), AR_RTC_FORCE_WAKE_EN |
            AR_RTC_FORCE_WAKE_ON_INT);

  tmpReg = REG_READ(ah, AR_INTR_SYNC_CAUSE(ah));
  if (AR_SREV_9340(ah))
    tmpReg &= AR9340_INTR_SYNC_LOCAL_TIMEOUT;
  else
    tmpReg &= AR_INTR_SYNC_LOCAL_TIMEOUT |
              AR_INTR_SYNC_RADM_CPL_TIMEOUT;

  if (tmpReg) {
    u32 val;
    REG_WRITE(ah, AR_INTR_SYNC_ENABLE(ah), 0);

    val = AR_RC_HOSTIF;
    if (!AR_SREV_9300_20_OR_LATER(ah))
      val |= AR_RC_AHB;
    REG_WRITE(ah, AR_RC, val);

  } else if (!AR_SREV_9300_20_OR_LATER(ah))
    REG_WRITE(ah, AR_RC, AR_RC_AHB);

  rst_flags = AR_RTC_RC_MAC_WARM;
  if (type == ATH9K_RESET_COLD)
    rst_flags |= AR_RTC_RC_MAC_COLD;

  /* (ath9k_hw_mci_is_enabled: Bluetooth's MCI, not on yet) */

  /* DMA HALT added to resolve ar9300 and ar9580 bus error during
   * RTC_RC reg read
   */
  if (AR_SREV_9300(ah) || AR_SREV_9580(ah)) {
    REG_SET_BIT(ah, AR_CFG, AR_CFG_HALT_REQ);
    ath9k_hw_wait(ah, AR_CFG, AR_CFG_HALT_ACK, AR_CFG_HALT_ACK,
                  20 * AH_WAIT_TIMEOUT);
    REG_CLR_BIT(ah, AR_CFG, AR_CFG_HALT_REQ);
  }

  REG_WRITE(ah, AR_RTC_RC(ah), rst_flags);

  if (AR_SREV_9300_20_OR_LATER(ah))
    udelay(50);
  else
    udelay(100);

  REG_WRITE(ah, AR_RTC_RC(ah), 0);
  if (!ath9k_hw_wait(ah, AR_RTC_RC(ah), AR_RTC_RC_M, 0, AH_WAIT_TIMEOUT)) {
    ath_dbg(ath9k_hw_common(ah), RESET, "RTC stuck in MAC reset\n");
    return false;
  }

  REG_WRITE(ah, AR_RC, 0);

  say("MAC %s reset: AR_INTR_SYNC_CAUSE's timeouts %08x, AR_RTC_RC %08x", type == ATH9K_RESET_COLD ? "cold" : "warm",
      tmpReg, REG_READ(ah, AR_RTC_RC(ah)));
  return true;
}

/* the power-on reset: AR_RTC_RESET low then high, AR_RTC_STATUS ON
   awaited, then a warm reset */
static bool ath9k_hw_set_reset_power_on(struct ath_hw *ah)
{
  if (AR_SREV_9300_20_OR_LATER(ah)) {
    REG_WRITE(ah, AR_WA(ah), ah->WARegVal);
    udelay(10);
  }

  REG_WRITE(ah, AR_RTC_FORCE_WAKE(ah), AR_RTC_FORCE_WAKE_EN |
            AR_RTC_FORCE_WAKE_ON_INT);

  if (!AR_SREV_9100(ah) && !AR_SREV_9300_20_OR_LATER(ah))
    REG_WRITE(ah, AR_RC, AR_RC_AHB);

  REG_WRITE(ah, AR_RTC_RESET(ah), 0);

  udelay(2);

  if (!AR_SREV_9100(ah) && !AR_SREV_9300_20_OR_LATER(ah))
    REG_WRITE(ah, AR_RC, 0);

  REG_WRITE(ah, AR_RTC_RESET(ah), 1);

  if (!ath9k_hw_wait(ah,
                     AR_RTC_STATUS(ah),
                     AR_RTC_STATUS_M(ah),
                     AR_RTC_STATUS_ON,
                     AH_WAIT_TIMEOUT)) {
    ath_dbg(ath9k_hw_common(ah), RESET, "RTC not waking up\n");
    return false;
  }
  say("power-on reset: AR_RTC_STATUS %08x (ON)", REG_READ(ah, AR_RTC_STATUS(ah)));

  return ath9k_hw_set_reset(ah, ATH9K_RESET_WARM);
}

bool ath9k_hw_set_reset_reg(struct ath_hw *ah, u32 type)
{
  bool ret = false;

  if (AR_SREV_9300_20_OR_LATER(ah)) {
    REG_WRITE(ah, AR_WA(ah), ah->WARegVal);
    udelay(10);
  }

  REG_WRITE(ah, AR_RTC_FORCE_WAKE(ah),
            AR_RTC_FORCE_WAKE_EN | AR_RTC_FORCE_WAKE_ON_INT);

  if (!ah->reset_power_on)
    type = ATH9K_RESET_POWER_ON;

  switch (type) {
  case ATH9K_RESET_POWER_ON:
    ret = ath9k_hw_set_reset_power_on(ah);
    if (ret)
      ah->reset_power_on = true;
    break;
  case ATH9K_RESET_WARM:
  case ATH9K_RESET_COLD:
    ret = ath9k_hw_set_reset(ah, type);
    break;
  default:
    break;
  }

  return ret;
}

/* the chip awake: AR_RTC_FORCE_WAKE set till AR_RTC_STATUS says ON
   (a power-on reset first if it was shut down) */
static bool ath9k_hw_set_power_awake(struct ath_hw *ah)
{
  u32 val;
  int i;

  /* Set Bits 14 and 17 of AR_WA(ah) before powering on the chip. */
  if (AR_SREV_9300_20_OR_LATER(ah)) {
    REG_WRITE(ah, AR_WA(ah), ah->WARegVal);
    udelay(10);
  }

  if ((REG_READ(ah, AR_RTC_STATUS(ah)) &
       AR_RTC_STATUS_M(ah)) == AR_RTC_STATUS_SHUTDOWN) {
    if (!ath9k_hw_set_reset_reg(ah, ATH9K_RESET_POWER_ON)) {
      return false;
    }
    /* (ath9k_hw_init_pll: only before the AR9300) */
  }

  REG_SET_BIT(ah, AR_RTC_FORCE_WAKE(ah),
              AR_RTC_FORCE_WAKE_EN);
  udelay(50);

  for (i = POWER_UP_TIME / 50; i > 0; i--) {
    val = REG_READ(ah, AR_RTC_STATUS(ah)) & AR_RTC_STATUS_M(ah);
    if (val == AR_RTC_STATUS_ON)
      break;
    udelay(50);
    REG_SET_BIT(ah, AR_RTC_FORCE_WAKE(ah),
                AR_RTC_FORCE_WAKE_EN);
  }
  if (i == 0) {
    ath_err(ath9k_hw_common(ah),
            "Failed to wakeup in %uus (AR_RTC_STATUS %08x)\n",
            POWER_UP_TIME / 20, REG_READ(ah, AR_RTC_STATUS(ah)));
    return false;
  }

  /* (ar9003_mci_set_power_awake: Bluetooth's MCI, not on yet) */

  REG_CLR_BIT(ah, AR_STA_ID1, AR_STA_ID1_PWR_SAV);

  return true;
}

/* the chip to full sleep: hw.c's ath9k_set_power_sleep */
static void ath9k_set_power_sleep(struct ath_hw *ah)
{
  REG_SET_BIT(ah, AR_STA_ID1, AR_STA_ID1_PWR_SAV);

  if (AR_SREV_9462(ah) || AR_SREV_9565(ah)) {
    REG_CLR_BIT(ah, AR_TIMER_MODE, 0xff);
    REG_CLR_BIT(ah, AR_NDP2_TIMER_MODE, 0xff);
    REG_CLR_BIT(ah, AR_SLP32_INC, 0xfffff);
    /* xxx Required for WLAN only case ? */
    REG_WRITE(ah, AR_MCI_INTERRUPT_RX_MSG_EN, 0);
    udelay(100);
  }

  /*
   * Clear the RTC force wake bit to allow the
   * mac to go to sleep.
   */
  REG_CLR_BIT(ah, AR_RTC_FORCE_WAKE(ah), AR_RTC_FORCE_WAKE_EN);

  if (!AR_SREV_9100(ah) && !AR_SREV_9300_20_OR_LATER(ah))
    REG_WRITE(ah, AR_RC, AR_RC_AHB | AR_RC_HOSTIF);

  /* Shutdown chip. Active low */
  if (!AR_SREV_5416(ah) && !AR_SREV_9271(ah)) {
    REG_CLR_BIT(ah, AR_RTC_RESET(ah), AR_RTC_RESET_EN);
    udelay(2);
  }

  /* Clear Bit 14 of AR_WA(ah) after putting chip into Full Sleep mode. */
  if (AR_SREV_9300_20_OR_LATER(ah))
    REG_WRITE(ah, AR_WA(ah), ah->WARegVal & ~AR_WA_D3_L1_DISABLE);
}

bool ath9k_hw_setpower(struct ath_hw *ah, enum ath9k_power_mode mode)
{
  bool status = true;

  if (ah->power_mode == mode)
    return status;

  switch (mode) {
  case ATH9K_PM_AWAKE:
    status = ath9k_hw_set_power_awake(ah);
    break;
  case ATH9K_PM_FULL_SLEEP:
    ath9k_set_power_sleep(ah);
    ah->chip_fullsleep = true;
    break;
  default:
    ath_err(ath9k_hw_common(ah), "Unknown power mode %u\n", mode);
    return false;
  }
  ah->power_mode = mode;

  return status;
}

/* ---- hw.c's: the EEPROM and the capabilities ---- */

static int ath9k_hw_eeprom_init(struct ath_hw *ah)
{
  if (!ath9k_hw_ar9300_fill_eeprom(ah))
    return -1;

  return ath9k_hw_ar9300_check_eeprom(ah);
}

static int ath9k_hw_post_init(struct ath_hw *ah)
{
  int ecode;

  if (!ath9k_hw_chip_test(ah)) {
    say("register test (AR_STA_ID0) failed");
    return -1;
  }
  say("register test (AR_STA_ID0) passed");

  ecode = ath9k_hw_eeprom_init(ah);
  if (ecode != 0) {
    say("no EEPROM data, neither in the EEPROM nor in the OTP (AR_EEPROM_STATUS_DATA %08x, OTP status %08x)",
        REG_READ(ah, AR_EEPROM_STATUS_DATA(ah)), REG_READ(ah, AR9300_OTP_STATUS(ah)));
    return ecode;
  }

  ath_dbg(ath9k_hw_common(ah), CONFIG, "Eeprom VER: %d, REV: %d\n",
          ath9k_hw_ar9300_get_eeprom_ver(ah),
          ath9k_hw_ar9300_get_eeprom_rev(ah));

  /*
   * EEPROM needs to be initialized before we do this.
   * This is required for regulatory compliance.
   */
  if (AR_SREV_9300_20_OR_LATER(ah)) {
    u16 regdmn = ath9k_hw_ar9300_get_eeprom(ah, EEP_REG_0);
    if ((regdmn & 0xF0) == CTL_FCC) {
      ah->nf_2g.max = AR_PHY_CCA_MAX_GOOD_VAL_9300_FCC_2GHZ;
      ah->nf_5g.max = AR_PHY_CCA_MAX_GOOD_VAL_9300_FCC_5GHZ;
    }
  }

  return 0;
}

static u8 fixup_chainmask(u8 chip_chainmask, u8 eeprom_chainmask)
{
  eeprom_chainmask &= chip_chainmask;
  if (eeprom_chainmask)
    return eeprom_chainmask;
  else
    return chip_chainmask;
}

static bool ath9k_hw_dfs_tested(struct ath_hw *ah)
{
  switch (ah->hw_version.macVersion) {
  /* for temporary testing DFS with 9280 */
  case AR_SREV_VERSION_9280:
  /* AR9580 will likely be our first target to get testing on */
  case AR_SREV_VERSION_9580:
    return true;
  default:
    return false;
  }
}

/* hw.c's ath9k_hw_fill_cap_info, the AR9003's part (GPIOs, WoW and the
   descriptors' sizes later) */
static int ath9k_hw_fill_cap_info(struct ath_hw *ah)
{
  struct ath9k_hw_capabilities *pCap = &ah->caps;
  struct ath_regulatory *regulatory = &ah->regulatory;
  struct ath_common *common = ath9k_hw_common(ah);
  u16 eeval;
  u8 ant_div_ctl1, tx_chainmask, rx_chainmask;

  eeval = ath9k_hw_ar9300_get_eeprom(ah, EEP_REG_0);
  regulatory->current_rd = eeval;

  /* (the AR_SUBVENDOR_ID_NEW_A mapping: subvendorid is 0, as
     ath9k_hw_init_defaults leaves it) */

  eeval = ath9k_hw_ar9300_get_eeprom(ah, EEP_OP_MODE);

  if (eeval & AR5416_OPFLAGS_11A)
    pCap->hw_caps |= ATH9K_HW_CAP_5GHZ;

  if (eeval & AR5416_OPFLAGS_11G)
    pCap->hw_caps |= ATH9K_HW_CAP_2GHZ;

  if ((pCap->hw_caps & (ATH9K_HW_CAP_2GHZ | ATH9K_HW_CAP_5GHZ)) == 0) {
    ath_err(common, "both bands are disabled\n");
    return -1;
  }

  ath9k_gpio_cap_init(ah);

  if (AR_SREV_9485(ah) ||
      AR_SREV_9285(ah) ||
      AR_SREV_9330(ah) ||
      AR_SREV_9565(ah))
    pCap->chip_chainmask = 1;
  else if (!AR_SREV_9280_20_OR_LATER(ah))
    pCap->chip_chainmask = 7;
  else if (!AR_SREV_9300_20_OR_LATER(ah) ||
           AR_SREV_9340(ah) ||
           AR_SREV_9462(ah) ||
           AR_SREV_9531(ah))
    pCap->chip_chainmask = 3;
  else
    pCap->chip_chainmask = 7;

  pCap->tx_chainmask = ath9k_hw_ar9300_get_eeprom(ah, EEP_TX_MASK);
  /* Use rx_chainmask from EEPROM. */
  pCap->rx_chainmask = ath9k_hw_ar9300_get_eeprom(ah, EEP_RX_MASK);

  pCap->tx_chainmask = fixup_chainmask(pCap->chip_chainmask, pCap->tx_chainmask);
  pCap->rx_chainmask = fixup_chainmask(pCap->chip_chainmask, pCap->rx_chainmask);
  ah->txchainmask = pCap->tx_chainmask;
  ah->rxchainmask = pCap->rx_chainmask;

  ah->misc_mode |= AR_PCU_MIC_NEW_LOC_ENA;

  /* enable key search for every frame in an aggregate */
  ah->misc_mode |= AR_PCU_ALWAYS_PERFORM_KEYSEARCH;

  if (ah->hw_version.devid != AR2427_DEVID_PCIE)
    pCap->hw_caps |= ATH9K_HW_CAP_HT;
  else
    pCap->hw_caps &= ~ATH9K_HW_CAP_HT;

  ah->rfsilent = ath9k_hw_ar9300_get_eeprom(ah, EEP_RF_SILENT);
  if (ah->rfsilent & EEP_RFSILENT_ENABLED) {
    ah->rfkill_gpio =
      MS(ah->rfsilent, EEP_RFSILENT_GPIO_SEL);
    ah->rfkill_polarity =
      MS(ah->rfsilent, EEP_RFSILENT_POLARITY);

    pCap->hw_caps |= ATH9K_HW_CAP_RFSILENT;
  }
  pCap->hw_caps |= ATH9K_HW_CAP_AUTOSLEEP;
  pCap->hw_caps |= ATH9K_HW_CAP_4KB_SPLITTRANS;

  pCap->hw_caps |= ATH9K_HW_CAP_EDMA | ATH9K_HW_CAP_FASTCLOCK;
  if (!AR_SREV_9330(ah) && !AR_SREV_9485(ah) &&
      !AR_SREV_9561(ah) && !AR_SREV_9565(ah))
    pCap->hw_caps |= ATH9K_HW_CAP_LDPC;

  pCap->rx_hp_qdepth = ATH9K_HW_RX_HP_QDEPTH;
  pCap->rx_lp_qdepth = ATH9K_HW_RX_LP_QDEPTH;
  pCap->rx_status_len = sizeof(struct ar9003_rxs);
  pCap->tx_desc_len = sizeof(struct ar9003_txc);
  pCap->txs_len = sizeof(struct ar9003_txs);

  pCap->hw_caps |= ATH9K_HW_CAP_RAC_SUPPORTED;

  if (AR_SREV_9561(ah))
    ah->ent_mode = 0x3BDA000;
  else
    ah->ent_mode = REG_READ(ah, AR_ENT_OTP);

  if (ath9k_hw_ar9300_get_eeprom(ah, EEP_CHAIN_MASK_REDUCE))
    pCap->hw_caps |= ATH9K_HW_CAP_APM;

  if (AR_SREV_9330(ah) || AR_SREV_9485(ah) || AR_SREV_9565(ah)) {
    ant_div_ctl1 = ath9k_hw_ar9300_get_eeprom(ah, EEP_ANT_DIV_CTL1);
    if ((ant_div_ctl1 >> 0x6) == 0x3) {
      pCap->hw_caps |= ATH9K_HW_CAP_ANT_DIV_COMB;
      ath_dbg(common, ANY, "Enable LNA combining\n");
    }
  }

  if (ath9k_hw_dfs_tested(ah))
    pCap->hw_caps |= ATH9K_HW_CAP_DFS;

  tx_chainmask = pCap->tx_chainmask;
  rx_chainmask = pCap->rx_chainmask;
  while (tx_chainmask || rx_chainmask) {
    if (tx_chainmask & BIT(0))
      pCap->max_txchains++;
    if (rx_chainmask & BIT(0))
      pCap->max_rxchains++;

    tx_chainmask >>= 1;
    rx_chainmask >>= 1;
  }

  if (AR_SREV_9462(ah) || AR_SREV_9565(ah)) {
    if (!(ah->ent_mode & AR_ENT_OTP_49GHZ_DISABLE))
      pCap->hw_caps |= ATH9K_HW_CAP_MCI;

    if (AR_SREV_9462_20_OR_LATER(ah))
      pCap->hw_caps |= ATH9K_HW_CAP_RTT;
  }

  if (ath9k_hw_ar9300_get_eeprom(ah, EEP_PAPRD))
    pCap->hw_caps |= ATH9K_HW_CAP_PAPRD;

  return 0;
}

static int is_valid_ether_addr(const u8 *a)
{
  return !(a[0] & 1) && (a[0] | a[1] | a[2] | a[3] | a[4] | a[5]);
}

/* the MAC address, the EEPROM's (an invalid one said: Linux takes a
   random one then) */
static void ath9k_hw_init_macaddr(struct ath_hw *ah)
{
  struct ath_common *common = ath9k_hw_common(ah);
  int i;
  u16 eeval;
  static const u32 EEP_MAC[] = { EEP_MAC_LSW, EEP_MAC_MID, EEP_MAC_MSW };

  for (i = 0; i < 3; i++) {
    eeval = ath9k_hw_ar9300_get_eeprom(ah, EEP_MAC[i]);
    common->macaddr[2 * i] = eeval >> 8;
    common->macaddr[2 * i + 1] = eeval & 0xff;
  }
}

/* ---- what was found ---- */

static const char * template_name(int v)
{
  switch (v) {                                  /* (ar9300_eep_templates' templateVersion) */
  case 2: return "ar9300_default";
  case 3: return "ar9300_h112";
  case 4: return "ar9300_h116";
  case 5: return "ar9300_x112";
  case 6: return "ar9300_x113";
  default: return "unknown";
  }
}

static void say_caps(struct ath_hw *ah)
{
  static const struct { u32 bit; const char * name; } caps[] = {
    { ATH9K_HW_CAP_HT, "HT" }, { ATH9K_HW_CAP_RFSILENT, "RFSILENT" },
    { ATH9K_HW_CAP_AUTOSLEEP, "AUTOSLEEP" }, { ATH9K_HW_CAP_4KB_SPLITTRANS, "4KB_SPLITTRANS" },
    { ATH9K_HW_CAP_EDMA, "EDMA" }, { ATH9K_HW_CAP_RAC_SUPPORTED, "RAC" },
    { ATH9K_HW_CAP_LDPC, "LDPC" }, { ATH9K_HW_CAP_FASTCLOCK, "FASTCLOCK" },
    { ATH9K_HW_CAP_SGI_20, "SGI_20" }, { ATH9K_HW_CAP_ANT_DIV_COMB, "ANT_DIV_COMB" },
    { ATH9K_HW_CAP_2GHZ, "2GHZ" }, { ATH9K_HW_CAP_5GHZ, "5GHZ" }, { ATH9K_HW_CAP_APM, "APM" },
    { ATH9K_HW_CAP_RTT, "RTT" }, { ATH9K_HW_CAP_MCI, "MCI" }, { ATH9K_HW_CAP_DFS, "DFS" },
    { ATH9K_HW_CAP_PAPRD, "PAPRD" },
  };
  char s[200] = "";
  unsigned int i;
  for (i = 0; i < ARRAY_SIZE(caps); i++)
    if (ah->caps.hw_caps & caps[i].bit) {
      strncat(s, " ", sizeof s - strlen(s) - 1);
      strncat(s, caps[i].name, sizeof s - strlen(s) - 1);
    }
  say("capabilities:%s", s);
}

static void say_eeprom(struct ath_hw *ah)
{
  struct ar9300_eeprom *eep = &ah->eeprom.ar9300_eep;
  struct ar9300_base_eep_hdr *pBase = &eep->baseEepHeader;
  u8 *m = ah->common.macaddr;
  u8 op = pBase->opCapFlags.opFlags;
  u16 rd = le16_to_cpu(pBase->regDmn[0]);
  char cust[AR9300_CUSTOMER_DATA_SIZE + 1];
  int i;

  say("EEPROM: version %d, template %d (%s), from the %s at %#x, %d block%s restored",
      ath9k_hw_ar9300_get_eeprom_ver(ah), eep->templateVersion, template_name(eep->templateVersion),
      ah->eeprom_source == ATH_EEP_OTP ? "OTP" : "EEPROM", ah->eeprom_cptr, ah->eeprom_blocks,
      ah->eeprom_blocks == 1 ? "" : "s");
  say("MAC address %02x:%02x:%02x:%02x:%02x:%02x%s", m[0], m[1], m[2], m[3], m[4], m[5],
      is_valid_ether_addr(m) ? "" : " (invalid: Linux would take a random one)");
  say("opFlags %02x:%s%s%s%s%s%s", op,
      op & AR5416_OPFLAGS_11G ? " 2.4 GHz" : "", op & AR5416_OPFLAGS_11A ? " 5 GHz" : "",
      op & AR5416_OPFLAGS_N_2G_HT20 ? " (2.4 GHz HT20 off)" : "", op & AR5416_OPFLAGS_N_2G_HT40 ? " (2.4 GHz HT40 off)" : "",
      op & AR5416_OPFLAGS_N_5G_HT20 ? " (5 GHz HT20 off)" : "", op & AR5416_OPFLAGS_N_5G_HT40 ? " (5 GHz HT40 off)" : "");
  say("txrxMask %02x: TX chains %x, RX chains %x (the chip's %x: TX %x, RX %x, %d and %d)", pBase->txrxMask,
      pBase->txrxMask >> 4, pBase->txrxMask & 0xf, ah->caps.chip_chainmask, ah->txchainmask, ah->rxchainmask,
      ah->caps.max_txchains, ah->caps.max_rxchains);
  say("regulatory domain %04x (%s), second %04x", rd,
      rd & 0x8000 ? "a country code" : (rd & 0xF0) == 0x60 ? "a world SKU" : (rd & 0xF0) == CTL_FCC ? "FCC" :
      (rd & 0xF0) == CTL_ETSI ? "ETSI" : (rd & 0xF0) == CTL_MKK ? "MKK" : "a regulatory domain",
      le16_to_cpu(pBase->regDmn[1]));
  say("rfSilent %02x%s, deviceCap %02x, deviceType %02x, featureEnable %02x, miscConfiguration %02x, txrxgain %02x, swreg %08x",
      pBase->rfSilent, ah->caps.hw_caps & ATH9K_HW_CAP_RFSILENT ? " (an RF kill switch)" : "", pBase->deviceCap,
      pBase->deviceType, pBase->featureEnable, pBase->miscConfiguration, pBase->txrxgain, le32_to_cpu(pBase->swreg));
  say("antenna gain 2.4 GHz %d, 5 GHz %d; ant_div_control %02x; AR_ENT_OTP %08x",
      eep->modalHeader2G.antennaGain, eep->modalHeader5G.antennaGain, eep->base_ext1.ant_div_control, ah->ent_mode);
  for (i = 0; i < AR9300_CUSTOMER_DATA_SIZE; i++) {
    u8 c = eep->custData[i];
    cust[i] = c >= 32 && c < 127 ? (char)c : c ? '.' : ' ';
  }
  cust[i] = 0;
  for (i = AR9300_CUSTOMER_DATA_SIZE - 1; i >= 0 && cust[i] == ' '; i--) cust[i] = 0;
  say("customer data \"%s\"", cust);

  /* the base header as ath9k's debugfs shows it, and the modal headers,
     into the file */
  note("-- the EEPROM's base header --");
  note("%20s : %10d", "EEPROM Version", eep->eepromVersion);
  note("%20s : %10d", "RegDomain1", le16_to_cpu(pBase->regDmn[0]));
  note("%20s : %10d", "RegDomain2", le16_to_cpu(pBase->regDmn[1]));
  note("%20s : %10d", "TX Mask", pBase->txrxMask >> 4);
  note("%20s : %10d", "RX Mask", pBase->txrxMask & 0x0f);
  note("%20s : %10d", "Allow 5GHz", !!(op & AR5416_OPFLAGS_11A));
  note("%20s : %10d", "Allow 2GHz", !!(op & AR5416_OPFLAGS_11G));
  note("%20s : %10d", "Disable 2GHz HT20", !!(op & AR5416_OPFLAGS_N_2G_HT20));
  note("%20s : %10d", "Disable 2GHz HT40", !!(op & AR5416_OPFLAGS_N_2G_HT40));
  note("%20s : %10d", "Disable 5Ghz HT20", !!(op & AR5416_OPFLAGS_N_5G_HT20));
  note("%20s : %10d", "Disable 5Ghz HT40", !!(op & AR5416_OPFLAGS_N_5G_HT40));
  note("%20s : %10d", "eepMisc", pBase->opCapFlags.eepMisc);
  note("%20s : %10d", "RF Silent", pBase->rfSilent);
  note("%20s : %10d", "BT option", pBase->blueToothOptions);
  note("%20s : %10d", "Device Cap", pBase->deviceCap);
  note("%20s : %10d", "Device Type", pBase->deviceType);
  note("%20s : %10d", "Power Table Offset", pBase->pwrTableOffset);
  note("%20s : %10d", "Tuning Caps1", pBase->params_for_tuning_caps[0]);
  note("%20s : %10d", "Tuning Caps2", pBase->params_for_tuning_caps[1]);
  note("%20s : %10d", "Enable Tx Temp Comp", !!(pBase->featureEnable & BIT(0)));
  note("%20s : %10d", "Enable Tx Volt Comp", !!(pBase->featureEnable & BIT(1)));
  note("%20s : %10d", "Enable fast clock", !!(pBase->featureEnable & BIT(2)));
  note("%20s : %10d", "Enable doubling", !!(pBase->featureEnable & BIT(3)));
  note("%20s : %10d", "Internal regulator", !!(pBase->featureEnable & BIT(4)));
  note("%20s : %10d", "Enable Paprd", !!(pBase->featureEnable & BIT(5)));
  note("%20s : %10d", "Driver Strength", !!(pBase->miscConfiguration & BIT(0)));
  note("%20s : %10d", "Quick Drop", !!(pBase->miscConfiguration & BIT(1)));
  note("%20s : %10d", "Chain mask Reduce", (pBase->miscConfiguration >> 0x3) & 0x1);
  note("%20s : %10d", "Write enable Gpio", pBase->eepromWriteEnableGpio);
  note("%20s : %10d", "WLAN Disable Gpio", pBase->wlanDisableGpio);
  note("%20s : %10d", "WLAN LED Gpio", pBase->wlanLedGpio);
  note("%20s : %10d", "Rx Band Select Gpio", pBase->rxBandSelectGpio);
  note("%20s : %10d", "Tx Gain", pBase->txrxgain >> 4);
  note("%20s : %10d", "Rx Gain", pBase->txrxgain & 0xf);
  note("%20s : %10u", "SW Reg", le32_to_cpu(pBase->swreg));
  for (i = 0; i < 2; i++) {
    struct ar9300_modal_eep_header *mh = i ? &eep->modalHeader5G : &eep->modalHeader2G;
    note("-- the %s modal header --", i ? "5 GHz" : "2.4 GHz");
    note("antCtrlCommon %08x, antCtrlCommon2 %08x, antCtrlChain %04x %04x %04x",
         le32_to_cpu(mh->antCtrlCommon), le32_to_cpu(mh->antCtrlCommon2), le16_to_cpu(mh->antCtrlChain[0]),
         le16_to_cpu(mh->antCtrlChain[1]), le16_to_cpu(mh->antCtrlChain[2]));
    note("xatten1DB %d %d %d, xatten1Margin %d %d %d, tempSlope %d, voltSlope %d",
         mh->xatten1DB[0], mh->xatten1DB[1], mh->xatten1DB[2], mh->xatten1Margin[0], mh->xatten1Margin[1],
         mh->xatten1Margin[2], mh->tempSlope, mh->voltSlope);
    note("spurChans %d %d %d %d %d, noiseFloorThreshCh %d %d %d, quick_drop %d, xpaBiasLvl %d",
         mh->spurChans[0], mh->spurChans[1], mh->spurChans[2], mh->spurChans[3], mh->spurChans[4],
         mh->noiseFloorThreshCh[0], mh->noiseFloorThreshCh[1], mh->noiseFloorThreshCh[2], mh->quick_drop,
         mh->xpaBiasLvl);
    note("txFrameToDataStart %d, txFrameToPaOn %d, txClip %d, antennaGain %d, switchSettling %d, adcDesiredSize %d",
         mh->txFrameToDataStart, mh->txFrameToPaOn, mh->txClip, mh->antennaGain, mh->switchSettling,
         mh->adcDesiredSize);
    note("txEndToXpaOff %d, txEndToRxOn %d, txFrameToXpaOn %d, thresh62 %d, papdRateMaskHt20 %08x, Ht40 %08x",
         mh->txEndToXpaOff, mh->txEndToRxOn, mh->txFrameToXpaOn, mh->thresh62, le32_to_cpu(mh->papdRateMaskHt20),
         le32_to_cpu(mh->papdRateMaskHt40));
  }
  note("2.4 GHz calibration piers: %d %d %d MHz", FBIN2FREQ(eep->calFreqPier2G[0], 1),
       FBIN2FREQ(eep->calFreqPier2G[1], 1), FBIN2FREQ(eep->calFreqPier2G[2], 1));
}

/* ---- hw.c's __ath9k_hw_init, its steps logged ---- */

static int ath_init(struct ath_hw *ah)
{
  switch (ah->hw_version.macVersion) {
  case AR_SREV_VERSION_9300:
  case AR_SREV_VERSION_9485:
  case AR_SREV_VERSION_9462:
  case AR_SREV_VERSION_9565:
    break;
  default:                                      /* (ath9k's others: not AR9003 PCIe cards) */
    say("Mac Chip Rev 0x%02x.%x is not supported by athd", ah->hw_version.macVersion, ah->hw_version.macRev);
    return -1;
  }

  /*
   * Read back AR_WA(ah) into a permanent copy and set bits 14 and 17.
   * We need to do this to avoid RMW of this register. We cannot
   * read the reg when chip is asleep.
   */
  ah->WARegVal = REG_READ(ah, AR_WA(ah));
  say("AR_WA %08x, AR_RTC_STATUS %08x, AR_RTC_FORCE_WAKE %08x, AR_RTC_RESET %08x", ah->WARegVal,
      REG_READ(ah, AR_RTC_STATUS(ah)), REG_READ(ah, AR_RTC_FORCE_WAKE(ah)), REG_READ(ah, AR_RTC_RESET(ah)));
  ah->WARegVal |= (AR_WA_D3_L1_DISABLE |
                   AR_WA_ASPM_TIMER_BASED_DISABLE);

  if (!ath9k_hw_set_reset_reg(ah, ATH9K_RESET_POWER_ON)) {
    say("Couldn't reset chip (AR_RTC_STATUS %08x, AR_RTC_RC %08x)", REG_READ(ah, AR_RTC_STATUS(ah)),
        REG_READ(ah, AR_RTC_RC(ah)));
    return -1;
  }

  if (AR_SREV_9565(ah)) {
    ah->WARegVal |= AR_WA_BIT22;
    REG_WRITE(ah, AR_WA(ah), ah->WARegVal);
  }

  ath9k_hw_init_defaults(ah);

  /* ath9k_hw_attach_ops: the AR9485's initial values (stage 2's), the
     noise floor's limits and registers */
  if (AR_SREV_9485(ah))
    ar9003_hw_init_mode_regs(ah);
  ar9003_hw_attach_phy_ops(ah);

  if (!ath9k_hw_setpower(ah, ATH9K_PM_AWAKE)) {
    say("Couldn't wakeup chip");
    return -1;
  }

  ah->hw_version.phyRev = REG_READ(ah, AR_PHY_CHIP_ID);
  say("awake: AR_RTC_STATUS %08x, AR_RTC_FORCE_WAKE %08x, AR_WA %08x, AR_PHY_CHIP_ID %08x",
      REG_READ(ah, AR_RTC_STATUS(ah)), REG_READ(ah, AR_RTC_FORCE_WAKE(ah)), REG_READ(ah, AR_WA(ah)),
      ah->hw_version.phyRev);
  say("Atheros AR%s Rev:%x", ath9k_hw_mac_bb_name(ah->hw_version.macVersion), ah->hw_version.macRev);
  ath9k_hw_init_cal_settings(ah);

  if (ath9k_hw_post_init(ah) != 0)
    return -1;

  if (AR_SREV_9485(ah))
    ath9k_hw_init_mode_gain_regs(ah);

  if (ath9k_hw_fill_cap_info(ah) != 0) {
    say_eeprom(ah);
    return -1;
  }

  ath9k_hw_init_macaddr(ah);

  /* ar9003_hw_init_hang_checks: the watchdog's checks; its time-out 0
     (MyNOS: the watchdog's interrupt, polled here, later) */
  ah->config.hw_hang_checks |= HW_BB_WATCHDOG;
  ah->config.hw_hang_checks |= HW_MAC_HANG;
  if (AR_SREV_9300_22(ah))
    ah->config.hw_hang_checks |= HW_PHYRESTART_CLC_WAR;
  ah->bb_watchdog_timeout_ms = 0;
  return 0;
}

/* ---- stage 2: the channels ---- */

/* 2.4 GHz's channels 1 to 13, HT20: the world SKU's (0x65), passive
   only. Their power (mac80211's max_power, dBm) held modest: nothing is
   sent in stage 2, the table is written for the reset alone */
#define NCHAN 13
#define CHAN_MAX_POWER 10

static struct ieee80211_channel chans[NCHAN];
static struct ath9k_channel ath_chans[NCHAN];
static struct ath9k_hw_cal_data caldata;

static void init_channels(void)
{
  int i;
  for (i = 0; i < NCHAN; i++) {
    chans[i].band = NL80211_BAND_2GHZ;
    chans[i].center_freq = (u16)(2412 + 5 * i);
    chans[i].hw_value = (u16)(i + 1);
    chans[i].max_power = CHAN_MAX_POWER;
    ath_chans[i].chan = &chans[i];
    ath_chans[i].channel = chans[i].center_freq;
    ath_chans[i].channelFlags = CHANNEL_HT;
  }
}

/* the RF kill switch as ath9k reads it (gpio.c's ath_is_rfkill_set): the
   EEPROM's GPIO, blocked when it reads its polarity; -1 without one */
static int rfkill_blocked(struct ath_hw *ah)
{
  if (!(ah->caps.hw_caps & ATH9K_HW_CAP_RFSILENT)) return -1;
  return ath9k_hw_gpio_get(ah, ah->rfkill_gpio) == ah->rfkill_polarity;
}

static int rfkill_said = -2;

static void say_rfkill(struct ath_hw *ah)
{
  int b = rfkill_blocked(ah);
  if (b == rfkill_said) return;
  rfkill_said = b;
  if (b < 0) say("no RF kill switch (the EEPROM's rfSilent %02x)", ah->rfsilent);
  else say("RF kill switch (GPIO %u, polarity %u, AR_GPIO_IN %08x): %s", ah->rfkill_gpio, ah->rfkill_polarity,
           REG_READ(ah, AR_GPIO_IN(ah)), b ? "BLOCKED by the switch: the radio is off, nothing will be heard"
                                            : "radio enabled");
}

/* the registers a reset and its calibrations leave, into the file */
static void note_registers(struct ath_hw *ah, const char * when)
{
  int i;
  note("-- the registers %s --", when);
  note("AR_PHY_ACTIVE %08x AR_PHY_MODE %08x AR_PHY_GEN_CTRL %08x AR_PHY_AGC_CONTROL %08x", REG_READ(ah, AR_PHY_ACTIVE),
       REG_READ(ah, AR_PHY_MODE), REG_READ(ah, AR_PHY_GEN_CTRL), REG_READ(ah, AR_PHY_AGC_CONTROL(ah)));
  note("AR_PHY_65NM_CH0_SYNTH7 %08x AR_PHY_SYNTH_CONTROL %08x AR_PHY_RX_DELAY %08x AR_RTC_PLL_CONTROL %08x",
       REG_READ(ah, AR_PHY_65NM_CH0_SYNTH7), REG_READ(ah, AR_PHY_SYNTH_CONTROL), REG_READ(ah, AR_PHY_RX_DELAY),
       REG_READ(ah, AR_RTC_PLL_CONTROL(ah)));
  note("AR_PHY_CL_CAL_CTL %08x AR_PHY_TX_IQCAL_CONTROL_0 %08x AR_PHY_TX_IQCAL_STATUS_B0 %08x AR_PHY_RX_IQCAL_CORR_B0 %08x",
       REG_READ(ah, AR_PHY_CL_CAL_CTL), REG_READ(ah, AR_PHY_TX_IQCAL_CONTROL_0(ah)),
       REG_READ(ah, AR_PHY_TX_IQCAL_STATUS_B0(ah)), REG_READ(ah, AR_PHY_RX_IQCAL_CORR_B0));
  note("AR_PHY_RX_CHAINMASK %08x AR_PHY_CAL_CHAINMASK %08x AR_SELFGEN_MASK %08x AR_PHY_SWITCH_COM %08x AR_PHY_SWITCH_COM_2 %08x",
       REG_READ(ah, AR_PHY_RX_CHAINMASK), REG_READ(ah, AR_PHY_CAL_CHAINMASK), REG_READ(ah, AR_SELFGEN_MASK),
       REG_READ(ah, AR_PHY_SWITCH_COM), REG_READ(ah, AR_PHY_SWITCH_COM_2));
  note("AR_PHY_SWITCH_CHAIN_0 %08x AR_PHY_MC_GAIN_CTRL %08x AR_PHY_CCK_DETECT %08x AR_CH0_XTAL %08x AR_PHY_PMU1 %08x AR_PHY_PMU2 %08x",
       REG_READ(ah, AR_PHY_SWITCH_CHAIN_0), REG_READ(ah, AR_PHY_MC_GAIN_CTRL), REG_READ(ah, AR_PHY_CCK_DETECT),
       REG_READ(ah, AR_CH0_XTAL(ah)), REG_READ(ah, AR_PHY_PMU1(ah)), REG_READ(ah, AR_PHY_PMU2(ah)));
  note("AR_PHY_CCA_0 %08x AR_PHY_EXT_CCA %08x AR_PHY_TIMING3 %08x AR_PHY_SGI_DELTA %08x AR_PHY_CCK_SPUR_MIT %08x",
       REG_READ(ah, AR_PHY_CCA_0), REG_READ(ah, AR_PHY_EXT_CCA), REG_READ(ah, AR_PHY_TIMING3),
       REG_READ(ah, AR_PHY_SGI_DELTA), REG_READ(ah, AR_PHY_CCK_SPUR_MIT));
  note("AR_CR %08x AR_DIAG_SW %08x AR_RX_FILTER %08x AR_RXCFG %08x AR_DATABUF_SIZE %08x AR_RXBP_THRESH %08x",
       REG_READ(ah, AR_CR), REG_READ(ah, AR_DIAG_SW), REG_READ(ah, AR_RX_FILTER), REG_READ(ah, AR_RXCFG),
       REG_READ(ah, AR_DATABUF_SIZE), REG_READ(ah, AR_RXBP_THRESH));
  note("AR_STA_ID0 %08x AR_STA_ID1 %08x AR_BSSMSKL %08x AR_BSSMSKU %08x AR_USEC %08x AR_D_GBL_IFS_SLOT %08x AR_TIME_OUT %08x",
       REG_READ(ah, AR_STA_ID0), REG_READ(ah, AR_STA_ID1), REG_READ(ah, AR_BSSMSKL), REG_READ(ah, AR_BSSMSKU),
       REG_READ(ah, AR_USEC), REG_READ(ah, AR_D_GBL_IFS_SLOT), REG_READ(ah, AR_TIME_OUT));
  note("AR_Q_TXE %08x AR_IMR %08x AR_IER %08x AR_INTR_SYNC_ENABLE %08x AR_PHY_WATCHDOG_CTL_1 %08x AR_PHY_WATCHDOG_CTL_2 %08x",
       REG_READ(ah, AR_Q_TXE), REG_READ(ah, AR_IMR), REG_READ(ah, AR_IER), REG_READ(ah, AR_INTR_SYNC_ENABLE(ah)),
       REG_READ(ah, AR_PHY_WATCHDOG_CTL_1), REG_READ(ah, AR_PHY_WATCHDOG_CTL_2));
  note("AR_PHY_POWER_TX_RATE(0..9) %08x %08x %08x %08x %08x %08x %08x %08x %08x %08x AR_PHY_PWRTX_MAX %08x",
       REG_READ(ah, AR_PHY_POWER_TX_RATE(0)), REG_READ(ah, AR_PHY_POWER_TX_RATE(1)), REG_READ(ah, AR_PHY_POWER_TX_RATE(2)),
       REG_READ(ah, AR_PHY_POWER_TX_RATE(3)), REG_READ(ah, AR_PHY_POWER_TX_RATE(4)), REG_READ(ah, AR_PHY_POWER_TX_RATE(5)),
       REG_READ(ah, AR_PHY_POWER_TX_RATE(6)), REG_READ(ah, AR_PHY_POWER_TX_RATE(7)), REG_READ(ah, AR_PHY_POWER_TX_RATE(8)),
       REG_READ(ah, AR_PHY_POWER_TX_RATE(9)), REG_READ(ah, AR_PHY_PWRTX_MAX));
  if (ah->caldata) {
    note("caldata: cal_flags %lx (TX IQ %s, TX carrier leak %s, peak detect %s)", ah->caldata->cal_flags,
         test_bit(TXIQCAL_DONE, &ah->caldata->cal_flags) ? "done" : "not done",
         test_bit(TXCLCAL_DONE, &ah->caldata->cal_flags) ? "done" : "not done",
         test_bit(SW_PKDET_DONE, &ah->caldata->cal_flags) ? "done" : "not done");
    for (i = 0; i < MAX_IQCAL_MEASUREMENT; i++)
      if (ah->caldata->tx_corr_coeff[i][0]) note("  tx_corr_coeff[%d] %08x", i, ah->caldata->tx_corr_coeff[i][0]);
  }
}

/* ---- stage 2: receiving (recv.c's EDMA, polled) ---- */

/* Each buffer one page: its receive status (struct ar9003_rxs, 48
   bytes) then the frame. The two FIFOs, high and low priority, fed as
   ath_rx_edma_buf_link feeds them; a buffer's status polled, oldest
   first, in each FIFO's order */
#define RX_BUFSIZE 4096
#define NRXBUF (ATH9K_HW_RX_HP_QDEPTH + ATH9K_HW_RX_LP_QDEPTH)

static unsigned char * rx_va;
static unsigned long rx_pa;
static struct {
  int buf[ATH9K_HW_RX_LP_QDEPTH];               /* the buffers given to the chip, oldest first */
  int head, n, size;
} fifo[ATH9K_RX_QUEUE_MAX];
static int freebuf[NRXBUF], nfree;

static int ath_rx_edma_init(struct ath_hw *ah)
{
  int i;
  ah->common.rx_bufsize = RX_BUFSIZE;
  rx_va = mynos_dmaAlloc(NRXBUF * RX_BUFSIZE / 4096, &rx_pa);
  if (!rx_va) { say("no DMA memory for the %d receive buffers", NRXBUF); return -1; }
  if ((uint64_t)rx_pa + (uint64_t)NRXBUF * RX_BUFSIZE > 0x100000000ULL) {
    say("the receive buffers at %lx: past 4 GB, out of the chip's reach", rx_pa);
    return -1;
  }
  ath9k_hw_set_rx_bufsize(ah, ah->common.rx_bufsize - ah->caps.rx_status_len);
  fifo[ATH9K_RX_QUEUE_LP].size = ah->caps.rx_lp_qdepth;
  fifo[ATH9K_RX_QUEUE_HP].size = ah->caps.rx_hp_qdepth;
  for (i = 0; i < NRXBUF; i++) freebuf[i] = i;
  nfree = NRXBUF;
  note("receive buffers: %d of %d bytes at %lx", NRXBUF, RX_BUFSIZE, rx_pa);
  return 0;
}

/* ath_rx_edma_buf_link: a free buffer's status cleared, given to a FIFO */
static bool ath_rx_edma_buf_link(struct ath_hw *ah, enum ath9k_rx_qtype qtype)
{
  int b, at;
  if (fifo[qtype].n >= fifo[qtype].size || !nfree) return false;
  b = freebuf[--nfree];
  memset(rx_va + (size_t)b * RX_BUFSIZE, 0, ah->caps.rx_status_len);
  __sync_synchronize();
  ath9k_hw_addrxbuf_edma(ah, (u32)(rx_pa + (unsigned long)b * RX_BUFSIZE), qtype);
  at = (fifo[qtype].head + fifo[qtype].n) % ATH9K_HW_RX_LP_QDEPTH;
  fifo[qtype].buf[at] = b;
  fifo[qtype].n++;
  return true;
}

static void ath_rx_addbuffer_edma(struct ath_hw *ah, enum ath9k_rx_qtype qtype)
{
  while (ath_rx_edma_buf_link(ah, qtype)) ;
}

/* ath_rx_remove_buffer: a FIFO's buffers back to the free ones */
static void ath_rx_remove_buffer(enum ath9k_rx_qtype qtype)
{
  while (fifo[qtype].n) {
    freebuf[nfree++] = fifo[qtype].buf[fifo[qtype].head];
    fifo[qtype].head = (fifo[qtype].head + 1) % ATH9K_HW_RX_LP_QDEPTH;
    fifo[qtype].n--;
  }
  fifo[qtype].head = 0;
}

static u32 rx_filter;

/* ath_opmode_init: the receive filter (beacons, as when scanning), the
   BSSID mask, the station mode, every multicast */
static void ath_opmode_init(struct ath_hw *ah)
{
  ath9k_hw_setrxfilter(ah, rx_filter);
  ath_hw_setbssidmask(&ah->common);
  ath9k_hw_setopmode(ah);
  ath9k_hw_setmcastfilter(ah, ~0u, ~0u);
}

/* ath_edma_start_recv, ath_startrecv's on the AR9003 */
static void ath_startrecv(struct ath_hw *ah)
{
  ath9k_hw_rxena(ah);
  ath_rx_addbuffer_edma(ah, ATH9K_RX_QUEUE_HP);
  ath_rx_addbuffer_edma(ah, ATH9K_RX_QUEUE_LP);
  ath_opmode_init(ah);
  ath9k_hw_startpcureceive(ah, true);
}

static void rx_poll(struct ath_hw *ah);

/* ath_stoprecv: the PCU's reception aborted, the filter emptied, the
   DMA stopped, what came in read, the buffers taken back */
static bool ath_stoprecv(struct ath_hw *ah)
{
  bool stopped, reset = false;

  ath9k_hw_abortpcurecv(ah);
  ath9k_hw_setrxfilter(ah, 0);
  stopped = ath9k_hw_stopdmarecv(ah, &reset);
  rx_poll(ah);
  ath_rx_remove_buffer(ATH9K_RX_QUEUE_HP);
  ath_rx_remove_buffer(ATH9K_RX_QUEUE_LP);
  if (!stopped) note("Failed to stop Rx DMA");
  return stopped && !reset;
}

/* ---- stage 2: the networks heard ---- */

struct bss {
  uint8_t bssid[6];
  char ssid[33];
  int channel, rssi, secured;                   /* secured: 0 open, 1 WEP or WPA1, 2 WPA2 (wifi/1's) */
  char sec[24];                                 /* the security as said: WPA2-PSK, open, ... */
  uint16_t bintval;
  int beacons;
};
#define MAX_BSS 64
static struct bss bsses[MAX_BSS];
static int nbss;
static pthread_mutex_t qlock = PTHREAD_MUTEX_INITIALIZER;
static int ch_frames[NCHAN + 1], ch_beacons[NCHAN + 1], ch_bad[NCHAN + 1], scan_ch;
static int16_t ch_nf[NCHAN + 1];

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
  int at, i, ch = 0, privacy, rsn = 0, wpa = 0, psk = 0, eap = 0, sae = 0, secured;
  char ssid[33] = "", sec[24];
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
    else if (t == 48 && l >= 2) { rsn = 1; akms(v, l, 2, rsn_oui, &psk, &eap, &sae); }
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
    memcpy(x->sec, sec, sizeof sec);
    x->bintval = (uint16_t)(f[32] | f[33] << 8);
    x->beacons++;
  }
  pthread_mutex_unlock(&qlock);
}

/* a received frame: its status checked (ath9k_rx_skb_preprocess's
   errors), a beacon or a probe response taken; its signal in dBm as
   ath9k_cmn_process_rssi has it, the noise floor plus the combined
   RSSI */
static void rx_frame(struct ath_hw *ah, const struct ath_rx_status * rs, const uint8_t * f)
{
  int len = rs->rs_datalen, sub;
  ch_frames[scan_ch]++;
  if (rs->rs_status || rs->rs_more || len < 24 || len > RX_BUFSIZE - ah->caps.rx_status_len) { ch_bad[scan_ch]++; return; }
  len -= 4;                                     /* (the FCS) */
  sub = f[0] & 0xfc;
  if (sub == 0x80 || sub == 0x50) {
    ch_beacons[scan_ch]++;
    rx_beacon(f, len, rs->rs_rssi == ATH9K_RSSI_BAD ? -256 : ah->noise + rs->rs_rssi);
  }
}

/* ath_edma_get_buffers, for both FIFOs (the high priority one first, as
   ath_rx_tasklet takes them): each done buffer read, given back */
static void rx_poll(struct ath_hw *ah)
{
  int q, guard;
  for (q = ATH9K_RX_QUEUE_HP; q < ATH9K_RX_QUEUE_MAX; q++)
    for (guard = 0; fifo[q].n && guard < NRXBUF; guard++) {
      struct ath_rx_status rs;
      int b = fifo[q].buf[fifo[q].head], ret;
      unsigned char * buf = rx_va + (size_t)b * RX_BUFSIZE;
      __sync_synchronize();
      ret = ath9k_hw_process_rxdesc_edma(ah, &rs, buf);
      if (ret == -EINPROGRESS) break;
      fifo[q].head = (fifo[q].head + 1) % ATH9K_HW_RX_LP_QDEPTH;
      fifo[q].n--;
      if (ret == -EINVAL) {                     /* corrupt descriptor, skip this one and the following one */
        freebuf[nfree++] = b;
        ath_rx_edma_buf_link(ah, (enum ath9k_rx_qtype)q);
        if (fifo[q].n) {
          freebuf[nfree++] = fifo[q].buf[fifo[q].head];
          fifo[q].head = (fifo[q].head + 1) % ATH9K_HW_RX_LP_QDEPTH;
          fifo[q].n--;
          ath_rx_edma_buf_link(ah, (enum ath9k_rx_qtype)q);
        }
        ch_bad[scan_ch]++;
        continue;
      }
      rx_frame(ah, &rs, buf + ah->caps.rx_status_len);
      freebuf[nfree++] = b;
      ath_rx_edma_buf_link(ah, (enum ath9k_rx_qtype)q);
    }
}

/* ---- stage 2: the scan ---- */

#define DWELL_MS 200

static int scans, nfull, nfast;

/* a channel set: a full reset onto the first (with its calibration
   data, as ath9k's operating channel), the fast channel change for the
   others (ath9k's scan: off-channel, without calibration data) */
static int set_channel(struct ath_hw *ah, int i, bool first)
{
  int r;
  long long t0 = now_us();
  ath_stoprecv(ah);
  r = ath9k_hw_reset(ah, &ath_chans[i], first ? &caldata : NULL, !first);
  if (r) {
    say("channel %d (%d MHz): the reset failed (%d): AR_RTC_STATUS %08x AR_PHY_AGC_CONTROL %08x AR_PHY_ACTIVE %08x AR_CR %08x AR_DIAG_SW %08x",
        i + 1, ath_chans[i].channel, r, REG_READ(ah, AR_RTC_STATUS(ah)), REG_READ(ah, AR_PHY_AGC_CONTROL(ah)),
        REG_READ(ah, AR_PHY_ACTIVE), REG_READ(ah, AR_CR), REG_READ(ah, AR_DIAG_SW));
    note_registers(ah, "after the failed reset");
    return -1;
  }
  ath9k_hw_kill_interrupts(ah);
  ath_startrecv(ah);
  if (first && scans == 0) ath9k_cmn_init_crypto(ah);   /* (ath9k_start's, after its first reset) */
  if (ah->fastcc_done) nfast++;
  else nfull++;
  if (first || scans == 0)
    note("channel %d (%d MHz): %s in %lld us, noise %d dBm", i + 1, ath_chans[i].channel,
         ah->fastcc_done ? "fast channel change" : "full reset", now_us() - t0, ah->noise);
  return 0;
}

/* a passive scan of channels 1 to 13, DWELL_MS each: nothing sent */
static int scan(struct ath_hw *ah)
{
  int i, j, n = 0;
  long long t0 = now_us();
  pthread_mutex_lock(&qlock);
  nbss = 0;
  pthread_mutex_unlock(&qlock);
  memset(ch_frames, 0, sizeof ch_frames);
  memset(ch_beacons, 0, sizeof ch_beacons);
  memset(ch_bad, 0, sizeof ch_bad);
  nfull = nfast = 0;
  if (!ath9k_hw_setpower(ah, ATH9K_PM_AWAKE)) {  /* (asleep between scans: no register read before) */
    say("the chip does not wake up (AR_RTC_STATUS %08x)", REG_READ(ah, AR_RTC_STATUS(ah)));
    return -1;
  }
  for (i = 0; i < NCHAN; i++) {
    long long end;
    if (set_channel(ah, i, i == 0) < 0) return -1;
    scan_ch = i + 1;                            /* (the frames read while stopping: the channel before's) */
    if (i == 0 && scans == 0) {
      say("on channel 1: AR_PHY_AGC_CONTROL %08x, TX IQ calibration %s, carrier leak %s; noise %d dBm",
          REG_READ(ah, AR_PHY_AGC_CONTROL(ah)), test_bit(TXIQCAL_DONE, &caldata.cal_flags) ? "done" : "not done",
          test_bit(TXCLCAL_DONE, &caldata.cal_flags) ? "done" : "not done", ah->noise);
      note_registers(ah, "on channel 1 after the full reset and its calibrations");
      say("TX power table written, half dB (nothing is sent): CCK 1L-5L %d, OFDM 6-24 %d, 54 %d, HT20 MCS0 %d, MCS7 %d",
          ah->txpower[ALL_TARGET_LEGACY_1L_5L], ah->txpower[ALL_TARGET_LEGACY_6_24], ah->txpower[ALL_TARGET_LEGACY_54],
          ah->txpower[ALL_TARGET_HT20_0_8_16], ah->txpower[ALL_TARGET_HT20_7]);
    }
    if (i == 0) say_rfkill(ah);
    end = now_us() + DWELL_MS * 1000LL;
    while (now_us() < end) {
      rx_poll(ah);
      mynos_sleep(2000);
    }
    rx_poll(ah);
    ath9k_hw_getnf(ah, &ath_chans[i]);
    ch_nf[i + 1] = ath_chans[i].noisefloor;
  }
  ath_stoprecv(ah);
  ath9k_hw_setpower(ah, ATH9K_PM_FULL_SLEEP);   /* (asleep between scans) */
  scans++;
  for (i = 1; i <= NCHAN; i++) {
    int nets = 0;
    pthread_mutex_lock(&qlock);
    for (j = 0; j < nbss; j++) nets += bsses[j].channel == i;
    pthread_mutex_unlock(&qlock);
    say("scan %d: channel %2d (%d MHz): %d frames, %d beacons, %d bad, %d networks, noise floor %d",
        scans, i, 2407 + 5 * i, ch_frames[i], ch_beacons[i], ch_bad[i], nets, ch_nf[i]);
  }
  pthread_mutex_lock(&qlock);
  for (i = 0; i < nbss; i++) {
    struct bss * x = &bsses[i];
    say("  %-32s channel %2d, %4d dBm, %-14s %02x:%02x:%02x:%02x:%02x:%02x, %d beacons", x->ssid[0] ? x->ssid : "(hidden)",
        x->channel, x->rssi, x->sec, x->bssid[0], x->bssid[1], x->bssid[2], x->bssid[3], x->bssid[4], x->bssid[5],
        x->beacons);
    n++;
  }
  pthread_mutex_unlock(&qlock);
  say("scan %d: %d networks in %lld ms (%d full resets, %d fast channel changes)", scans, n, (now_us() - t0) / 1000,
      nfull, nfast);
  return 0;
}

/* ---- stage 2: wifi/1, as iwmd and wifid serve it ---- */

enum { OP_NONE, OP_SCAN, OP_ON, OP_OFF };
static pthread_cond_t op_cond = PTHREAD_COND_INITIALIZER, op_done = PTHREAD_COND_INITIALIZER;
static int op, op_result, ctl_port = -1, enabled = 1, dead;
static char op_error[128];

static void deadline(struct timespec * t, int ms)
{
  clock_gettime(CLOCK_REALTIME, t);
  t->tv_nsec += (long)ms % 1000 * 1000000L;
  t->tv_sec += ms / 1000 + t->tv_nsec / 1000000000L;
  t->tv_nsec %= 1000000000L;
}

/* an operation for the main thread, waited for (a minute at most) */
static int operate(int what, char * err, int errlen)
{
  struct timespec t;
  int r;
  pthread_mutex_lock(&qlock);
  while (op != OP_NONE) pthread_cond_wait(&op_done, &qlock);
  op = what;
  op_error[0] = 0;
  pthread_cond_broadcast(&op_cond);
  deadline(&t, 60000);
  while (op == what && pthread_cond_timedwait(&op_done, &qlock, &t) == 0) ;
  if (op == what) { r = -1; snprintf(err, (size_t)errlen, "the Wi-Fi did not answer"); }
  else { r = op_result; snprintf(err, (size_t)errlen, "%s", op_error); }
  pthread_mutex_unlock(&qlock);
  return r;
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
    wire_reply_error(w, "not joined: athd scans only, so far (mynos-u03m's stage 2)");
  } else if (k == 2) {
    wire_reply_ok(w);
    wire_put_int(w, 0);
    wire_put_cstring(w, "");
  } else if (k == 4) {
    wire_reply_ok(w);
    wire_put_int(w, 0);
  } else if (k == 3) {
    long long ms = wire_get_int(r);
    if (ms < 0 || ms > 10000) ms = 1000;
    mynos_sleep((unsigned long)ms * 1000);       /* (no frames: not joined) */
    wire_reply_ok(w);
    wire_put_string(w, "", 0);
  } else if (k == 8) {
    long long v = wire_get_int(r);
    if (r->error || (v != -1 && !ctl) || (v != -1 && v != 0 && v != 1)) { wire_reply_error(w, "invalid: 1 on, 0 off, -1 asked (on wifictl)"); return; }
    if (v != -1) operate(v ? OP_ON : OP_OFF, err, sizeof err);
    wire_reply_ok(w);
    wire_put_int(w, enabled);
  } else if (ctl && k == 5) {
    int i, j, n = 0;
    static int keep[MAX_BSS];
    if (operate(OP_SCAN, err, sizeof err) < 0) { wire_reply_error(w, err[0] ? err : "the scan failed"); return; }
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
    wire_reply_error(w, "joining is not there yet: athd (an Atheros AR9485) only scans, so far (mynos-u03m's stage 3)");
  } else if (ctl && k == 7) {
    wire_reply_ok(w);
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
  say("wifi/1 served: wifi, wifirx, wifictl (scans; joining not yet)");
}

/* the main thread's: what was asked, done */
static void do_asked(struct ath_hw *ah)
{
  int what, r = 0;
  char err[128] = "";
  pthread_mutex_lock(&qlock);
  what = op;
  pthread_mutex_unlock(&qlock);
  if (what == OP_NONE) return;
  if (what == OP_SCAN && dead) { r = -1; snprintf(err, sizeof err, "the Wi-Fi card failed (/var/hwinfo's ath.txt)"); }
  else if (what == OP_SCAN && !enabled) { r = -1; snprintf(err, sizeof err, "the Wi-Fi is off (wifi on)"); }
  else if (what == OP_SCAN) {
    r = scan(ah);
    if (r < 0) { dead = 1; ath9k_hw_setpower(ah, ATH9K_PM_FULL_SLEEP); snprintf(err, sizeof err, "the scan failed (/var/hwinfo's ath.txt)"); }
  } else if (what == OP_ON) {
    if (!enabled) { enabled = 1; say("the Wi-Fi turned on"); }
  } else if (what == OP_OFF) {
    if (enabled) { enabled = 0; say("the Wi-Fi turned off"); }
  }
  pthread_mutex_lock(&qlock);
  op_result = r;
  snprintf(op_error, sizeof op_error, "%s", err);
  op = OP_NONE;
  pthread_cond_broadcast(&op_done);
  pthread_mutex_unlock(&qlock);
}

int main(void)
{
  char dir[200], path[240];
  u32 sub;
  int r;
#if !defined __x86_64__ && !defined __i386__
  /* (PCI Express cards on the PC only, so far: a Pi's PCIe slot later) */
  return MYNOS_EXIT_NO_DEVICE;
#endif
  if (find_card() < 0) return MYNOS_EXIT_NO_DEVICE;     /* (no AR9003 card: nothing to do) */
  if (mynos_hwinfoDir(dir, sizeof dir) == 0) {
    snprintf(path, sizeof path, "%s/ath.txt", dir);
    trace = fopen(path, "w");
  }
  sub = pci_read32(pci_bus, pci_dev, pci_fn, 0x2C);
  pci_subvendor = sub & 0xFFFF;
  pci_subdevice = sub >> 16;
  say("Atheros %s (168c:%04x, subsystem %04x:%04x, revision %02x) at %02x:%02x.%x", card_name,
      hw.hw_version.devid, pci_subvendor, pci_subdevice, pci_read32(pci_bus, pci_dev, pci_fn, 8) & 0xFF,
      pci_bus, pci_dev, pci_fn);
  if (ath_pci_setup() < 0) { say("stopped at PCI"); return 1; }
  if (!ath9k_hw_read_revisions(&hw)) { say("stopped: the chip does not answer"); return 1; }
  r = ath_init(&hw);
  if (r == 0) {
    say_eeprom(&hw);
    say_caps(&hw);
  }
  if (r != 0 || !AR_SREV_9485(&hw)) {           /* (stage 2 is the AR9485's alone, so far) */
    if (hw.power_mode == ATH9K_PM_AWAKE) {
      ath9k_hw_setpower(&hw, ATH9K_PM_FULL_SLEEP);
      say("asleep again: AR_RTC_STATUS %08x", REG_READ(&hw, AR_RTC_STATUS(&hw)));
    }
    say(r ? "stopped: stage 1 failed" : "stage 1 done; the radio (stage 2) is the AR9485's alone so far: the chip left asleep");
    if (trace) fclose(trace);
    return r ? 1 : 0;
  }
  say("stage 1 done: the chip woken, its EEPROM read");

  /* stage 2: a station that only listens (ath9k_init_softc's, ath_rx_init's,
     ath9k_start's), then the scan */
  init_channels();
  memset(hw.common.bssidmask, 0xff, sizeof hw.common.bssidmask);
  hw.opmode = NL80211_IFTYPE_STATION;
  rx_filter = ATH9K_RX_FILTER_UCAST | ATH9K_RX_FILTER_BCAST | ATH9K_RX_FILTER_MCAST | ATH9K_RX_FILTER_BEACON;
  say("stage 2: TX gain table %d, RX gain table %d (the EEPROM's txrxgain %02x); a passive scan of channels 1 to 13, %d ms each, nothing sent",
      ar9003_hw_get_tx_gain_idx(&hw), ar9003_hw_get_rx_gain_idx(&hw), hw.eeprom.ar9300_eep.baseEepHeader.txrxgain, DWELL_MS);
  if (ath_rx_edma_init(&hw) < 0 || scan(&hw) < 0) {
    ath9k_hw_kill_interrupts(&hw);
    ath9k_hw_setpower(&hw, ATH9K_PM_FULL_SLEEP);
    say("stopped: stage 2 failed (the chip put to sleep; /var/hwinfo's ath.txt has its registers)");
    if (trace) fclose(trace);
    return 1;
  }
  start_services();
  say("stage 2 done: the networks heard; asleep till a scan is asked (wifi scan, the Wi-Fi window)");
  for (;;) {                                    /* (what is asked, one at a time) */
    struct timespec t;
    pthread_mutex_lock(&qlock);
    if (op == OP_NONE) {
      deadline(&t, 1000);
      pthread_cond_timedwait(&op_cond, &qlock, &t);
    }
    pthread_mutex_unlock(&qlock);
    do_asked(&hw);
  }
  return 0;
}
