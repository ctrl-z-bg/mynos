/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  Ported from Linux's drivers/net/wireless/ath/ath9k (Linux 7.4-rc7,
  commit 93204efc, 2026-12-17: tmp/linux-ath's `git log -1`): hw.c, pci.c
  and eeprom.c here, ar9003_eeprom.c in its own file; whose notice
  follows; their names (ath9k_hw_*, ath_pci_*) kept where the code is
  theirs.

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
 * So far (stage 1 of mynos-u03m):
 *   1. the card on PCI: brought to D0, its memory and bus mastering on,
 *      BAR0 mapped;
 *   2. the chip's revision (AR_SREV: macVersion, macRev), its power-on
 *      reset and its waking (ath9k_hw_set_reset_reg,
 *      ath9k_hw_set_power_awake), the register test;
 *   3. its EEPROM restored as ar9003_eeprom.c does (the EEPROM, else the
 *      OTP; the compressed blocks over a reference template): the MAC
 *      address, the bands, the chains, the regulatory domain;
 *   4. the chip put back to sleep (ath9k_set_power_sleep).
 * Each step logged ("athd: "), and into /var/hwinfo/<processor>/ath.txt
 * with the EEPROM's base header. Without such a card it ends at once.
 * Next: the radio, its channels and a scan (stage 2); DMA, joining
 * (stage 3).
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <mynos.h>
#include <mynos_virtio.h>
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

/* a line for the /var/hwinfo file only (the EEPROM's details) */
static void note(const char * fmt, ...) __attribute__((format(printf, 1, 2)));
static void note(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  say_line(0, fmt, ap);
  va_end(ap);
}

#define say athd_say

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

#define mdelay(ms) udelay((ms) * 1000L)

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
  ah->hw_version.magic = AR5416_MAGIC;
  ah->hw_version.subvendorid = 0;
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

static bool ath9k_hw_set_reset_reg(struct ath_hw *ah, u32 type)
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

static bool ath9k_hw_setpower(struct ath_hw *ah, enum ath9k_power_mode mode)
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

  if (!ath9k_hw_setpower(ah, ATH9K_PM_AWAKE)) {
    say("Couldn't wakeup chip");
    return -1;
  }

  ah->hw_version.phyRev = REG_READ(ah, AR_PHY_CHIP_ID);
  say("awake: AR_RTC_STATUS %08x, AR_RTC_FORCE_WAKE %08x, AR_WA %08x, AR_PHY_CHIP_ID %08x",
      REG_READ(ah, AR_RTC_STATUS(ah)), REG_READ(ah, AR_RTC_FORCE_WAKE(ah)), REG_READ(ah, AR_WA(ah)),
      ah->hw_version.phyRev);
  say("Atheros AR%s Rev:%x", ath9k_hw_mac_bb_name(ah->hw_version.macVersion), ah->hw_version.macRev);

  if (ath9k_hw_post_init(ah) != 0)
    return -1;

  if (ath9k_hw_fill_cap_info(ah) != 0) {
    say_eeprom(ah);
    return -1;
  }

  ath9k_hw_init_macaddr(ah);
  return 0;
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
  if (hw.power_mode == ATH9K_PM_AWAKE) {        /* (back to sleep till the radio's stage) */
    ath9k_hw_setpower(&hw, ATH9K_PM_FULL_SLEEP);
    say("asleep again: AR_RTC_STATUS %08x", REG_READ(&hw, AR_RTC_STATUS(&hw)));
  }
  say(r == 0 ? "stage 1 done: the chip woken, its EEPROM read" : "stopped: stage 1 failed");
  if (trace) fclose(trace);
  return r == 0 ? 0 : 1;
}
