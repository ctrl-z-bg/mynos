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
 * So far (stages 1 to 3 of mynos-u03m):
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
 *      channel, signal and security. Asleep between scans;
 *   5. (stage 3) transmitting: one EDMA queue (best effort), its
 *      descriptors and TX status ring polled, legacy rates (management
 *      at the network's lowest basic one, data from 24 Mb/s, stepped down
 *      after failures and up after successes), the EEPROM's target
 *      powers within the world SKU's 20 dBm and its CTL limits; joining
 *      as iwmd does on the host: a probe request, open authentication,
 *      association (with the RSN element), WPA2-PSK's 4-way handshake
 *      (../wifi/wpa.c), CCMP on the host (../iwm/ccmp.c; the chip's key
 *      cache stays empty); netd's frames over wifi/1 (wifi, wifirx,
 *      wifictl, as iwmd and wifid serve them: wifi scan, wifi connect,
 *      the Wi-Fi window), /etc/secrets/wifi.env's network joined at
 *      boot; the link watched (its beacons, deauthentication, the RF
 *      kill switch), left with the chip asleep;
 *   6. (stage 4) 802.11n: our HT Capabilities in the probe and
 *      association requests (one stream, 20 MHz, the short GI), the
 *      access point's HT elements read; data sent at MCS 0 to 7 (the
 *      descriptor's 0x80 | MCS, ath_pkt_duration's air time) under a
 *      rate control of MyNOS's (minstrel's idea: each rate's success
 *      measured, a frame in ten sampling a better one, four rates in
 *      each frame's series), its choice in the link's line each minute
 *      with the rates received; the access point's block ack sessions
 *      accepted, its A-MPDUs received (the chip's block acks, MyNOS's
 *      reordering). The switches athlegacy, athnoht, athnosgi,
 *      athnoampdu in /etc/drivers take it back;
 *   7. CCMP in the chip: the pairwise and group keys in its key cache
 *      (key.c's ath_hw_set_keycache_entry) after the 4-way handshake,
 *      sent frames given the entry (the CCMP header the host's, the MIC
 *      the chip's), received ones taken decrypted where the chip did;
 *      the host's CCMP for the rest, for all with athswccmp, and for
 *      what is sent if nothing comes back in the link's first 20 s;
 *   8. A-MSDUs received (an HT station must take them); the access
 *      point's BARs moving the order window; the chip reset joined, as
 *      ath9k resets it, on a TX hang, a receiver quiet for 1 s or the
 *      PLL work-around (the AR9340's and AR9330's); the receiver read while TX waits for
 *      room; the link's health said each 10 s in its first minute;
 *   9. on an HT link, data sent as QoS data (TID 0, the header padded
 *      in the buffer as ath_tx_prepare pads it), as an HT station
 *      must; the frames dropped counted by why, the IPv4 packets handed
 *      to netd checked (checksums, lengths).
 * Each step logged ("athd: "), and into /var/hwinfo/<processor>/ath.txt
 * with the EEPROM's base header, Linux's debugging lines and the
 * registers after the reset. Without such a card it ends at once.
 * Next: A-MPDUs sent, 40 MHz, ANI, power save.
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
  /* (ath9k_hw_init_config's: the TX FIFO's trigger levels) */
  ah->config.max_txtrig_level = MAX_TX_FIFO_THRESHOLD;
  ah->tx_trig_level = (AR_FTRIG_512B >> AR_FTRIG_S);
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

  if (AR_SREV_9287_11_OR_LATER(ah) || AR_SREV_9271(ah))
    pCap->hw_caps |= ATH9K_HW_CAP_SGI_20;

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

/* 2.4 GHz's channels 1 to 13, HT20: the world SKU's (0x65); scanned
   passively, a probe request sent only to the network being joined.
   Their power (mac80211's max_power for the world's domain, dBm) 20, as
   ath9k has it; the EEPROM's target powers and its CTL limits below it */
#define NCHAN 13
#define CHAN_MAX_POWER 20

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

static int rx_poll(struct ath_hw *ah);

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

/* ---- the networks heard ---- */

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
  uint16_t ht_cap;                              /* its HT Capabilities: the capabilities' field, */
  uint8_t ht_ampdu, ht_mcs[4];                  /* A-MPDU's parameters, the MCS it receives (0 to 31) */
  int ht_op;                                    /* an HT Operation element heard: */
  uint8_t ht_chan, ht_op1, ht_op2;              /* its primary channel, its 2nd and 3rd bytes */
};
#define MAX_BSS 64
static struct bss bsses[MAX_BSS];
static int nbss;
static long long scanned_at;                    /* (the list's last scan) */
#define SCAN_OLD_US 15000000LL                  /* (an older list: scanned again before a join, as a
                                                   router started again may be on another channel;
                                                   the retries, every 20 s, always: mynos-hgx9) */
static pthread_mutex_t qlock = PTHREAD_MUTEX_INITIALIZER;
static int ch_frames[NCHAN + 1], ch_beacons[NCHAN + 1], ch_bad[NCHAN + 1], scan_ch;
static int16_t ch_nf[NCHAN + 1];

/* the link, joined or joining (as iwmd's) */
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
  int chan;                                     /* its channel's index in ath_chans */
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
  const uint8_t * htcap = NULL, * htop = NULL;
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
    else if (t == 45 && l >= 26) { ht = 1; htcap = v; }
    else if (t == 61 && l >= 22) htop = v;
    else if (t == 48 && l >= 2) {
      rsn = 1;
      if (l >= 6 && v[2] == 0x00 && v[3] == 0x0f && v[4] == 0xac) group = v[5];
      akms(v, l, 2, rsn_oui, &psk, &eap, &sae);
    } else if (t == 221 && l >= 7 && !memcmp(v, wpa_oui, 3) && v[3] == 2 && v[4] <= 1) wmm = 1;   /* (WMM's information or parameter element: beacons carry the latter) */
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
    if (htcap) {
      x->ht_cap = (uint16_t)(htcap[0] | htcap[1] << 8);
      x->ht_ampdu = htcap[2];
      memcpy(x->ht_mcs, htcap + 3, 4);
    }
    x->ht_op = htop != NULL;
    if (htop) { x->ht_chan = htop[0]; x->ht_op1 = htop[1]; x->ht_op2 = htop[2]; }
    x->wmm = wmm;
    if (dp) x->dtim_period = (uint8_t)dp;
    x->beacons++;
  }
  pthread_mutex_unlock(&qlock);
}

static void rx_join_mgmt(const uint8_t * f, int len);
static void rx_data(const uint8_t * f, int len, int rssi, int chip);
static void rx_bar(const uint8_t * f, int len);
static void tcp_seen(const uint8_t * p, int n, int in);
static int rate_of_hw(u8 code);
static const char * rate_name(int code, int sgi, char * b, int n);

/* the access point's data frames by their rate (the minute's, for the
   link's line): the 12 legacy rates, then MCS 0 to 7; with the short GI,
   at 40 MHz; the first HT one said. An A-MPDU's subframes but its last
   have no PHY status (ath9k_cmn_process_rssi: "RSSI is not available
   for subframes in an A-MPDU"; their rate, GI and width words neither:
   MCS 0 at 40 MHz read there): counted as in an A-MPDU, their rate
   from its last */
#define RX_RATES (12 + 8)
static unsigned rx_by_rate[RX_RATES], rx_sgi, rx_40, rx_count, rx_aggr, rx_sub;
static long long rx_last;                       /* (a frame's arrival, any: the receiver alive) */
static long long link_next, link_up;            /* (the link's next lines; when it came up) */
static unsigned rx_qdrops;                      /* (frames netd's queue had no room for) */
/* the link's data frames dropped, by why (the minute's), and the IPv4
   packets handed to netd checked (their header's checksum and length,
   TCP's and UDP's checksums): what the frame was, for the first bad ones */
enum { D_NULL, D_OWN, D_OTHER, D_RETRY, D_SHORT, D_NOKEY, D_HOSTFAIL, D_CHIPSAID, D_CLEAR, D_LLC, D_LONG, D_EARLY, D_DUP, D_N };
static unsigned rx_by_tid[17], rx_retrybit, rx_sess;   /* (unicast data by TID, 16 plain; the retry bit; through a session) */
static u32 rx_seen[16][4096];                   /* (when each TID's sequence number last came, ms | 1) */

static u32 now_ms(void) { return (u32)(athd_now_us() / 1000); }
static unsigned rx_drop[D_N];
static unsigned ip_ok, ip_badsum, ip_badlen, l4_bad;
static struct { int rate, aggr, more, chip, hl, pad, datalen, sn, tid, retry, fc0; u32 pn; } rx_cur;   /* (the frame being read) */
static unsigned resets[4];                      /* (the chip's resets while joined, by why: link_reset) */
static int rx_ht_said;
static unsigned rx_where[4][RX_RATES];          /* (the rate read: single frames, an A-MPDU's first, middle, last subframes) */

static void rx_rate_count(const struct ath_rx_status * rs)
{
  int i, sgi = (rs->enc_flags & RX_ENC_FLAG_SHORT_GI) != 0;
  char rn[48];
  rx_count++;
  rx_aggr += rs->rs_isaggr != 0;
  {                                             /* (the rate words by where the frame sat: which can be read) */
    int k = !rs->rs_isaggr ? 0 : rs->rs_firstaggr ? 1 : rs->rs_moreaggr ? 2 : 3, r;
    r = rs->rs_rate & 0x80 ? ((rs->rs_rate & 0x7f) > 7 ? -1 : 12 + (rs->rs_rate & 7)) : rate_of_hw(rs->rs_rate);
    if (r >= 0) rx_where[k][r]++;
  }
  if (rs->rs_moreaggr) { rx_sub++; return; }
  if (rs->rs_rate & 0x80) {
    if ((rs->rs_rate & 0x7f) > 7) return;
    i = 12 + (rs->rs_rate & 7);
    if (!rx_ht_said) {
      rx_ht_said = 1;
      say("RX: HT frames from the access point, the first at %s%s", rate_name(rs->rs_rate, sgi, rn, sizeof rn),
          rs->bw == RATE_INFO_BW_40 ? ", 40 MHz" : ", 20 MHz");
    }
  } else if ((i = rate_of_hw(rs->rs_rate)) < 0) return;
  rx_by_rate[i]++;
  rx_sgi += sgi;
  rx_40 += rs->bw == RATE_INFO_BW_40;
}

/* a received frame: its status checked (ath9k_rx_skb_preprocess's and
   ath9k_cmn_rx_accept's errors; a key miss, a decryption's or a MIC's
   error are none: the host decrypts such a frame), its signal in dBm as
   ath9k_cmn_process_rssi has it (the noise floor plus the combined
   RSSI); beacons and probe responses kept, the link's management and
   data frames to it, the data with whether the chip decrypted them (its
   key cache's entry, no error: ath9k_cmn_rx_skb_postprocess's
   RX_FLAG_DECRYPTED) */
static void rx_frame(struct ath_hw *ah, const struct ath_rx_status * rs, const uint8_t * f)
{
  int len = rs->rs_datalen, type, sub, rssi, chip;
  u8 crypt = ATH9K_RXERR_KEYMISS | ATH9K_RXERR_DECRYPT | ATH9K_RXERR_MIC;
  ch_frames[scan_ch]++;
  if ((rs->rs_status & ~crypt) || rs->rs_more || len < 24 || len > RX_BUFSIZE - ah->caps.rx_status_len) {
    ch_bad[scan_ch]++;
    return;
  }
  len -= 4;                                     /* (the FCS) */
  type = f[0] & 0x0c;
  sub = f[0] & 0xf0;
  rssi = rs->rs_rssi == ATH9K_RSSI_BAD || rs->rs_moreaggr ? -256 : ah->noise + rs->rs_rssi;
  rx_cur.rate = rs->rs_rate;
  rx_cur.aggr = rs->rs_isaggr;
  rx_cur.more = rs->rs_moreaggr;
  rx_cur.datalen = rs->rs_datalen;
  if (type == 0x08) {
    if (lk.state >= L_ASSOC && !memcmp(f + 10, lk.b.bssid, 6)) rx_rate_count(rs);
    /* (2: decrypted by a group key, maybe: the chip names no entry for
       those, rx_data looks at the frame's key id, as
       ath9k_cmn_rx_skb_postprocess's keymap does) */
    chip = !(f[1] & 0x40) || (rs->rs_status & crypt) ? 0 : rs->rs_keyix != ATH9K_RXKEYIX_INVALID ? 1 : 2;
    rx_data(f, len, rssi, chip);
  } else if (type == 0x04) {
    if (sub == 0x80) rx_bar(f, len);           /* (a block ack request: ATH9K_RX_FILTER_COMP_BAR's) */
    return;
  } else if (type != 0) return;
  else if (sub == 0x80 || sub == 0x50) {
    ch_beacons[scan_ch]++;
    rx_beacon(f, len, rssi);
    if (sub == 0x50 && lk.state != L_IDLE && !memcmp(f + 16, lk.b.bssid, 6)) lk.got_probe = 1;
  } else rx_join_mgmt(f, len);
}

/* ath_edma_get_buffers, for both FIFOs (the high priority one first, as
   ath_rx_tasklet takes them): each done buffer read, given back; how
   many (the most in one poll kept: how near the FIFO came to empty). Not
   again from within (a frame's answer waiting for room to send) */
static unsigned rx_poll_most;

static int rx_poll(struct ath_hw *ah)
{
  int q, guard, n = 0;
  static int in;
  if (in) return 0;
  in = 1;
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
      n++;
    }
  in = 0;
  if (n) rx_last = now_us();
  if ((unsigned)n > rx_poll_most) rx_poll_most = (unsigned)n;
  return n;
}

/* ---- stage 3: transmitting (xmit.c's, for one queue, polled) ---- */

/* The legacy rates (common-init.c's ath9k_legacy_rates): their hardware
   codes, kb/s, PHY; in 500 kb/s units as 802.11 elements give them */
static const struct { u8 hw; int kbps; u8 phy; u8 unit; } rates[] = {
  { 0x1b, 1000, WLAN_RC_PHY_CCK, 2 },   { 0x1a, 2000, WLAN_RC_PHY_CCK, 4 },
  { 0x19, 5500, WLAN_RC_PHY_CCK, 11 },  { 0x0b, 6000, WLAN_RC_PHY_OFDM, 12 },
  { 0x0f, 9000, WLAN_RC_PHY_OFDM, 18 }, { 0x18, 11000, WLAN_RC_PHY_CCK, 22 },
  { 0x0a, 12000, WLAN_RC_PHY_OFDM, 24 }, { 0x0e, 18000, WLAN_RC_PHY_OFDM, 36 },
  { 0x09, 24000, WLAN_RC_PHY_OFDM, 48 }, { 0x0d, 36000, WLAN_RC_PHY_OFDM, 72 },
  { 0x08, 48000, WLAN_RC_PHY_OFDM, 96 }, { 0x0c, 54000, WLAN_RC_PHY_OFDM, 108 },
};
#define NRATES ((int)ARRAY_SIZE(rates))
#define RATE_1M 0
#define RATE_24M 8

#define ATH_TXFIFO_DEPTH_ 8                     /* (ath9k.h's ATH_TXFIFO_DEPTH: the EDMA queue's FIFO) */
#define ATH_TXSTATUS_RING_SIZE 512
#define ATH_TXQ_AC_BE 1                         /* (hw.h's) */
#define TXSLOTS 16                              /* each a page: the descriptor (ar9003_txc), the frame at +256 */
#define TX_DATA 256
#define TX_MAX (4096 - TX_DATA)

/* MCS 0 to 7 (one stream, 20 MHz): kb/s with the long and the short
   guard interval */
static const int mcs_kbps[8][2] = {
  { 6500, 7200 },   { 13000, 14400 }, { 19500, 21700 }, { 26000, 28900 },
  { 39000, 43300 }, { 52000, 57800 }, { 58500, 65000 }, { 65000, 72200 },
};

/* a frame's rate series, up to four as the AR9003's descriptor takes
   them (ath_buf_set_rate's): each a rate (a legacy rate's index in
   rates[], or 0x80 | MCS), its short GI, its tries; rc the rate
   control's entry it came from (-1 none) */
struct series { u8 code, sgi, tries; int8_t rc; };

static int has_rate(int r);
static int lower_rate(int r);
static void rc_done(const struct series * s, int ns, const struct ath_tx_status * ts, int ok);
static unsigned char * ts_va, * tx_va;
static unsigned long ts_pa, tx_pa;
static int txq = -1;                            /* the queue (ath_txq_setup's best effort one) */
static struct {
  int slot, kind;                               /* kind: 0 data, 1 management or EAPOL (logged), 2 probe */
  long long t;
  u8 sub;
  struct series s[4];                           /* its rates */
  int ns;
} inflight[ATH_TXFIFO_DEPTH_];
static int nin, inhead, txslot;
static u16 seqno, seqno_qos;
static int qos_tx;                              /* (this link's data sent as QoS data) */
static int data_rate = RATE_24M, ok_run, fail_run, tx_ok, tx_fail, tx_said;

/* the switches, files of /etc/drivers read at each join (as other drivers'
   are): athlegacy, stage 3's ways (legacy rates stepped, no HT, CCMP on
   the host); athnoht, no HT (the legacy rates under the rate control);
   athnosgi, no short GI either way (our MCS rates without it, our HT
   Capabilities not offering it); athswccmp, CCMP on the host;
   athnoampdu, the access point's block ack sessions declined;
   athlegacytx, HT received but our data sent at legacy rates; athnoqos,
   our data sent as plain data frames on an HT link too */
static int opt_legacy, opt_noht, opt_nosgi, opt_swccmp, opt_noampdu, opt_legacytx, opt_noqos;
static unsigned ccmp_tx_acked;                  /* (data frames acknowledged, the link's first 20 s: CCMP's watch) */
static int ht_on, sgi_on;                       /* this link's: MCS rates sent, with the short GI */
static int ht_refused;                          /* (the last association with HT failed: the next without) */

/* ath_tx_init and ath_tx_edma_init: the TX status ring, the frames'
   slots; ath_txq_setup's data queue (best effort, its interrupts
   ath9k's: athd polls) */
static int ath_tx_init(struct ath_hw *ah)
{
  struct ath9k_tx_queue_info qi;
  ts_va = mynos_dmaAlloc((ATH_TXSTATUS_RING_SIZE * (int)sizeof (struct ar9003_txs) + 4095) / 4096, &ts_pa);
  tx_va = mynos_dmaAlloc(TXSLOTS, &tx_pa);
  if (!ts_va || !tx_va) { say("no DMA memory for transmitting"); return -1; }
  if ((uint64_t)ts_pa + ATH_TXSTATUS_RING_SIZE * sizeof (struct ar9003_txs) > 0x100000000ULL ||
      (uint64_t)tx_pa + (uint64_t)TXSLOTS * 4096 > 0x100000000ULL) {
    say("the TX buffers past 4 GB, out of the chip's reach");
    return -1;
  }
  ath9k_hw_setup_statusring(ah, ts_va, (u32)ts_pa, ATH_TXSTATUS_RING_SIZE);
  memset(&qi, 0, sizeof(qi));
  qi.tqi_subtype = ATH_TXQ_AC_BE;
  qi.tqi_aifs = ATH9K_TXQ_USEDEFAULT;
  qi.tqi_cwmin = ATH9K_TXQ_USEDEFAULT;
  qi.tqi_cwmax = ATH9K_TXQ_USEDEFAULT;
  qi.tqi_physCompBuf = 0;
  qi.tqi_qflags = TXQ_FLAG_TXINT_ENABLE;
  txq = ath9k_hw_setuptxqueue(ah, ATH9K_TX_QUEUE_DATA, &qi);
  if (txq < 0) { say("the TX queue was refused"); return -1; }
  ath9k_hw_resettxqueue(ah, txq);
  note("TX: queue %d, status ring of %d at %lx, %d slots at %lx", txq, ATH_TXSTATUS_RING_SIZE, ts_pa, TXSLOTS, tx_pa);
  return 0;
}

/* a rate as said: "MCS 5 (57.8 Mb/s, short GI)", "11 Mb/s" */
static const char * rate_name(int code, int sgi, char * b, int n)
{
  if (code & 0x80) {
    int k = mcs_kbps[code & 7][sgi != 0];
    snprintf(b, (size_t)n, "MCS %d (%d.%d Mb/s%s)", code & 0x7f, k / 1000, k % 1000 / 100, sgi ? ", short GI" : "");
  } else
    snprintf(b, (size_t)n, "%d%s Mb/s", rates[code].kbps / 1000, rates[code].kbps % 1000 ? ".5" : "");
  return b;
}

/* a frame's status (ar9003_hw_proc_txdesc): acknowledged or not, at which
   of its rates, after how many tries; for data, the rate control told
   (with athlegacy, stage 3's: the data rate stepped down after two
   failures, up after twenty successes) */
static void tx_done(struct ath_hw *ah, const struct ath_tx_status * ts)
{
  int k, ok, fin;
  char rn[48];
  static const char * subs[16] = { "association request", 0, 0, 0, "probe request", 0, 0, 0, 0, 0,
                                   "disassociation", "authentication", "deauthentication", "an action frame" };
  if (!nin) { note("TX: a status without a frame (queue %d)", ts->qid); return; }
  k = inhead;
  inhead = (inhead + 1) % ATH_TXFIFO_DEPTH_;
  nin--;
  ok = !(ts->ts_status & (ATH9K_TXERR_XRETRY | ATH9K_TXERR_FIFO | ATH9K_TXERR_FILT | ATH9K_TXERR_TIMER_EXPIRED));
  if (ok) tx_ok++;
  else tx_fail++;
  fin = ts->ts_rateindex < inflight[k].ns ? ts->ts_rateindex : inflight[k].ns - 1;
  if (inflight[k].kind == 1 || (!ok && tx_said < 10)) {
    if (!ok && inflight[k].kind != 1) tx_said++;
    (inflight[k].kind == 1 ? athd_say : athd_note)("TX: %s at %s %s (status %02x, %d retries)",
         (inflight[k].sub & 0x0c) == 0x08 ? (inflight[k].kind ? "an EAPOL frame" : "a data frame") :
         subs[inflight[k].sub >> 4] ? subs[inflight[k].sub >> 4] : "a management frame",
         rate_name(inflight[k].s[fin].code, inflight[k].s[fin].sgi, rn, sizeof rn),
         ok ? "acknowledged" : "not acknowledged", ts->ts_status, ts->ts_longretry);
  }
  if (inflight[k].kind != 0) return;
  if (ok) ccmp_tx_acked++;
  if (!opt_legacy) { rc_done(inflight[k].s, inflight[k].ns, ts, ok); return; }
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

/* the TX status ring read; a frame without its status for half a second:
   the queue stopped (ath9k_hw_stop_dma_queue), its frames dropped, and
   the chip to be reset as ath9k's ath_tx_complete_check has it ("tx hung,
   resetting the chip"): want_reset. Said with what may tell why: the
   queue's pending count, the DMA's and the PCU's state, the receiver's
   last frame, done statuses elsewhere in the ring */
static int want_reset;                          /* (why: 1 TX hung, 2 the receiver quiet, 3 the PLL) */
static unsigned tx_errdesc, tx_hangs, tx_fullwaits;

static void tx_poll(struct ath_hw *ah)
{
  struct ath_tx_status ts;
  int r, guard = 0;
  if (txq < 0) return;
  while (guard++ < ATH_TXSTATUS_RING_SIZE && (r = ath9k_hw_txprocdesc(ah, NULL, &ts)) != -EINPROGRESS) {
    if (r == 0) tx_done(ah, &ts);
    else { tx_errdesc++; note("TX: a status descriptor in error"); }
  }
  if (nin && now_us() - inflight[inhead].t > 500000) {
    int i, done = 0;
    for (i = 0; i < ah->ts_size; i++) done += (ah->ts_ring[i].status8 & AR_TxDone) != 0;
    tx_hangs++;
    (tx_hangs <= 5 ? athd_say : athd_note)("TX: no status for half a second (%d frames): AR_Q_TXE %08x AR_QSTS %08x AR_DIAG_SW %08x AR_OBS_BUS_1 %08x "
        "AR_DMADBG_4 %08x _7 %08x; %d statuses done in the ring; the last frame received %lld ms ago",
        nin, REG_READ(ah, AR_Q_TXE), REG_READ(ah, AR_QSTS(txq)), REG_READ(ah, AR_DIAG_SW), REG_READ(ah, AR_OBS_BUS_1),
        REG_READ(ah, AR_DMADBG_4), REG_READ(ah, AR_DMADBG_7), done, (now_us() - rx_last) / 1000);
    ath9k_hw_stop_dma_queue(ah, txq);
    nin = 0;
    if (lk.state == L_RUN && !want_reset) want_reset = 1;
  }
}

/* the frames in flight finished, for a reset or a channel change: up to
   100 ms, then the queue stopped */
static void tx_drain(struct ath_hw *ah)
{
  long long end = now_us() + 100000;
  if (txq < 0 || ah->power_mode != ATH9K_PM_AWAKE) { nin = 0; return; }
  while (nin && now_us() < end) { tx_poll(ah); mynos_sleep(1000); }
  if (nin || ath9k_hw_numtxpending(ah, txq)) ath9k_hw_stop_dma_queue(ah, txq);
  nin = 0;
}

/* xmit.c's ath_pkt_duration: an HT frame's air time (us), its training
   and signal fields with it; one stream, 20 MHz here */
#define OFDM_PLCP_BITS_HT       22
#define HT_RC_2_STREAMS(_rc)    ((((_rc) & 0x78) >> 3) + 1)
#define L_STF                   8
#define L_LTF                   8
#define L_SIG                   4
#define HT_SIG                  8
#define HT_STF                  4
#define HT_LTF(_ns)             (4 * (_ns))
#define SYMBOL_TIME(_ns)        ((_ns) << 2) /* ns * 4 us */
#define SYMBOL_TIME_HALFGI(_ns) (((_ns) * 18 + 4) / 5)  /* ns * 3.6 us */

static const u16 bits_per_symbol[][2] = {
	/* 20MHz 40MHz */
	{    26,   54 },     /*  0: BPSK */
	{    52,  108 },     /*  1: QPSK 1/2 */
	{    78,  162 },     /*  2: QPSK 3/4 */
	{   104,  216 },     /*  3: 16-QAM 1/2 */
	{   156,  324 },     /*  4: 16-QAM 3/4 */
	{   208,  432 },     /*  5: 64-QAM 2/3 */
	{   234,  486 },     /*  6: 64-QAM 3/4 */
	{   260,  540 },     /*  7: 64-QAM 5/6 */
};

static u32 ath_pkt_duration(u8 rix, int pktlen, int width,
		     int half_gi, bool shortPreamble)
{
	u32 nbits, nsymbits, duration, nsymbols;
	int streams;

	(void)shortPreamble;
	/* find number of symbols: PLCP + data */
	streams = HT_RC_2_STREAMS(rix);
	nbits = (pktlen << 3) + OFDM_PLCP_BITS_HT;
	nsymbits = bits_per_symbol[rix % 8][width] * streams;
	nsymbols = (nbits + nsymbits - 1) / nsymbits;

	if (!half_gi)
		duration = SYMBOL_TIME(nsymbols);
	else
		duration = SYMBOL_TIME_HALFGI(nsymbols);

	/* addup duration for legacy/ht training and signal fields */
	duration += L_STF + L_LTF + L_SIG + HT_SIG + HT_STF + HT_LTF(streams);

	return duration;
}

/* a frame's air time at a rate (us) */
static int air_time(struct ath_hw *ah, int code, int sgi, int len)
{
  if (code & 0x80) return (int)ath_pkt_duration((u8)(code & 0x7f), len, 0, sgi, false);
  return ath9k_hw_computetxtime(ah, rates[code].phy, rates[code].kbps, (u32)len, (u16)code, false);
}

/* the legacy series of stage 3: the rate given, then two lower each time
   (a broadcast: once, at that rate) */
static int legacy_series(struct series * s, int rate, int mcast)
{
  int i, r;
  for (i = 0, r = rate; i < 3; i++) {
    s[i].code = (u8)r;
    s[i].sgi = 0;
    s[i].rc = -1;
    s[i].tries = (u8)(mcast ? (i == 0) : (i == 0 ? 4 : 2));
    if (!s[i].tries) break;
    r = lower_rate(lower_rate(r));
  }
  return i;
}

/* a frame (its 802.11 header, its body; the FCS the chip's) to the air
   at the rates given, as ath_tx_fill_desc and ath_buf_set_rate fill its
   descriptor; keyix the key cache's entry that encrypts it (its CCMP
   header in the body, the chip adds its MIC: icv bytes), or
   ATH9K_TXKEYIX_INVALID; 0, or -1 */
static int tx_frame_at(struct ath_hw *ah, uint8_t * wh, int hdrlen, const uint8_t * body, int blen, int kind,
                       const struct series * s, int ns, int keyix, int icv)
{
  struct ath_tx_info info;
  unsigned char * base;
  unsigned long pa;
  int len = hdrlen + blen, i, mcast = wh[4] & 1, at, ack, pad = hdrlen & 3;
  long long end = now_us() + 50000;
  if (txq < 0 || ah->power_mode != ATH9K_PM_AWAKE || len > TX_MAX || ns < 1) return -1;
  if (nin >= ATH_TXFIFO_DEPTH_) tx_fullwaits++;
  while (nin >= ATH_TXFIFO_DEPTH_ && now_us() < end) {   /* (the receiver read meanwhile: its FIFO never left empty) */
    rx_poll(ah);
    tx_poll(ah);
    if (nin >= ATH_TXFIFO_DEPTH_) mynos_sleep(500);
  }
  if (nin >= ATH_TXFIFO_DEPTH_) return -1;
  /* the sequence number (AR_STA_ID1_PRESERVE_SEQNUM: mac80211's to
     give), the duration: the ACK's time at the lowest rate of the same
     kind, 6 Mb/s for MCS rates (the chip updates it, AR_DurUpdateEna) */
  if (wh[0] == 0x88) {                          /* (QoS data, TID 0: its own sequence numbers) */
    wh[22] = (uint8_t)(seqno_qos << 4);
    wh[23] = (uint8_t)(seqno_qos >> 4);
    seqno_qos = (u16)((seqno_qos + 1) & 0xfff);
  } else if ((wh[0] & 0x0c) != 0x04) {
    wh[22] = (uint8_t)(seqno << 4);
    wh[23] = (uint8_t)(seqno >> 4);
    seqno = (u16)((seqno + 1) & 0xfff);
  }
  ack = mcast ? 0 : !(s[0].code & 0x80) && rates[s[0].code].phy == WLAN_RC_PHY_CCK ?
        ath9k_hw_computetxtime(ah, WLAN_RC_PHY_CCK, 1000, 14, 0, false) :
        ath9k_hw_computetxtime(ah, WLAN_RC_PHY_OFDM, 6000, 14, 0, false);
  wh[2] = (uint8_t)ack;
  wh[3] = (uint8_t)(ack >> 8);
  at = txslot;
  txslot = (txslot + 1) % TXSLOTS;
  base = tx_va + (size_t)at * 4096;
  pa = tx_pa + (unsigned long)at * 4096;
  memcpy(base + TX_DATA, wh, (size_t)hdrlen);   /* (a 26-byte QoS header padded to 28: ath_tx_prepare's) */
  memset(base + TX_DATA + hdrlen, 0, (size_t)pad);
  memcpy(base + TX_DATA + hdrlen + pad, body, (size_t)blen);

  memset(&info, 0, sizeof(info));
  info.is_first = true;
  info.is_last = true;
  info.qcu = (u8)txq;
  info.type = ATH9K_PKT_TYPE_NORMAL;
  info.link = 0;
  info.flags = ATH9K_TXDESC_INTREQ | ATH9K_TXDESC_CLRDMASK;
  if (mcast) info.flags |= ATH9K_TXDESC_NOACK;
  info.dur_update = true;
  info.pkt_len = len + icv + 4;                 /* (FCS_LEN, and the MIC the chip adds) */
  for (i = 0; i < ns && i < 4; i++) {           /* (ath_buf_set_rate's: MCS rates as 0x80 | MCS) */
    info.rates[i].Tries = s[i].tries;
    if (s[i].code & 0x80) {
      info.rates[i].Rate = s[i].code;
      if (s[i].sgi) info.rates[i].RateFlags |= ATH9K_RATESERIES_HALFGI;
    } else
      info.rates[i].Rate = rates[s[i].code].hw;
    info.rates[i].ChSel = ah->txchainmask;
    info.rates[i].PktDuration = (u32)air_time(ah, s[i].code, s[i].sgi, info.pkt_len);
    info.txpower[i] = MAX_RATE_POWER;           /* (ath_get_rate_txpower without TPC) */
  }
  info.buf_addr[0] = (dma_addr_t)(pa + TX_DATA);
  info.buf_len[0] = len + pad;
  info.keyix = (u8)keyix;
  info.keytype = keyix != ATH9K_TXKEYIX_INVALID ? ATH9K_KEY_TYPE_AES : ATH9K_KEY_TYPE_CLEAR;
  ath9k_hw_set_txdesc(ah, base, &info);
  __sync_synchronize();
  ath9k_hw_puttxbuf(ah, (u32)txq, (u32)pa);
  i = (inhead + nin) % ATH_TXFIFO_DEPTH_;
  inflight[i].slot = at;
  inflight[i].kind = kind;
  memcpy(inflight[i].s, s, sizeof inflight[i].s[0] * (size_t)(ns < 4 ? ns : 4));
  inflight[i].ns = ns < 4 ? ns : 4;
  inflight[i].sub = wh[0];
  inflight[i].t = now_us();
  nin++;
  return 0;
}

/* a frame at a legacy rate and two lower (stage 3's way), unencrypted
   by the chip: management, EAPOL, broadcasts */
static int tx_frame(struct ath_hw *ah, uint8_t * wh, int hdrlen, const uint8_t * body, int blen, int kind, int rate)
{
  struct series s[4];
  int ns = legacy_series(s, rate, wh[4] & 1);
  return tx_frame_at(ah, wh, hdrlen, body, blen, kind, s, ns, ATH9K_TXKEYIX_INVALID, 0);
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

/* a received frame's legacy rate code (its CCK ones with the short
   preamble's bit, 0x04, too): the rate's index, or -1 */
static int rate_of_hw(u8 code)
{
  int r;
  for (r = 0; r < NRATES; r++)
    if (rates[r].hw == code || (rates[r].phy == WLAN_RC_PHY_CCK && r > RATE_1M && (rates[r].hw | 0x04) == code)) return r;
  return -1;
}

/* ---- the rate control (MyNOS's, after minstrel's idea, written anew:
   no mac80211 code) ----

   The data rates the link may use: the network's legacy ones; with HT,
   its CCK ones and MCS 0 to 7 (they do better than OFDM's at each step).
   Each rate's frames counted, tries and successes, from the TX status
   (the series used up to the final one, its tries); every 100 ms each
   rate tried has its success (per mille) averaged in, three parts the
   old to one the new, and a throughput expected from it: a 1200-byte
   frame's bits over its air time with the ACK and the backoff, times
   the success. A frame goes at the best rate (3 tries), then the
   second best (2), then the surest (2: the best of those through at 95%,
   else the one most through), then the lowest (2). One data frame in
   ten samples a rate not the best that could do better than the best
   does (its air time alone says so), once, before those; a rate seldom
   through (under 10%) is passed over three times in four. Nothing
   measured yet: from the rate nearest 26 Mb/s down. A new best said in
   the log once in 30 s at most, into ath.txt (a thousand times at most
   for a link) between; the link's line each minute. */

#define RC_MAX 20
#define RC_PERIOD_US 100000LL
#define RC_SAMPLE_EVERY 10

static struct rc {
  u8 code, sgi;                                 /* a legacy rate's index, or 0x80 | MCS; the short GI */
  int kbps, us;                                 /* nominal; a 1200-byte frame's air time, its ACK and backoff */
  int prob, tput;                               /* per mille through (-1 not tried); kb/s expected */
  unsigned att, ok, passed;                     /* this period's tries and successes; samples passed over */
  unsigned tot_att, tot_ok;                     /* (the minute's) */
} rc[RC_MAX];
static int nrc, rc_best, rc_second, rc_robust, rc_turn, rc_frames, rc_said_best = -1, rc_noted;
static long long rc_next, rc_said_at;
static unsigned rc_samples, rc_sent, rc_first, rc_retried, rc_lost;   /* (the minute's data frames) */

static void rc_add(struct ath_hw *ah, int code, int sgi)
{
  int ack, frame, i;
  struct rc * x;
  if (nrc == RC_MAX) return;
  for (i = nrc; i > 0; i--) {                   /* (sorted by kb/s) */
    int k = code & 0x80 ? mcs_kbps[code & 7][sgi] : rates[code].kbps;
    if (rc[i - 1].kbps <= k) break;
    rc[i] = rc[i - 1];
  }
  x = &rc[i];
  memset(x, 0, sizeof *x);
  x->code = (u8)code;
  x->sgi = (u8)sgi;
  x->kbps = code & 0x80 ? mcs_kbps[code & 7][sgi] : rates[code].kbps;
  frame = air_time(ah, code, sgi, 1200 + 4);
  ack = !(code & 0x80) && rates[code].phy == WLAN_RC_PHY_CCK ? ath9k_hw_computetxtime(ah, WLAN_RC_PHY_CCK, 1000, 14, 0, false)
                                                           : ath9k_hw_computetxtime(ah, WLAN_RC_PHY_OFDM, 6000, 14, 0, false);
  x->us = frame + ack + 28 + 68;                /* (+ DIFS, the mean backoff of CWmin 15) */
  if (x->us < 1) x->us = 1;
  x->prob = x->tput = -1;
  nrc++;
}

/* the link's rates, its start */
static void rc_setup(struct ath_hw *ah)
{
  int r, m, start = 0;
  char a[48], b[48], c[48];
  nrc = 0;
  for (r = 0; r < NRATES; r++)
    if (has_rate(r) && !(ht_on && !opt_legacytx && rates[r].phy == WLAN_RC_PHY_OFDM)) rc_add(ah, r, 0);
  if (ht_on && !opt_legacytx)
    for (m = 0; m < 8; m++)
      if (lk.b.ht_mcs[0] & (1 << m)) rc_add(ah, 0x80 | m, sgi_on);
  if (!nrc) rc_add(ah, RATE_1M, 0);
  for (r = 0; r < nrc; r++) if (rc[r].kbps <= 26000) start = r;
  rc_best = start;
  rc_second = start > 0 ? start - 1 : start;
  rc_robust = 0;
  rc_turn = rc_frames = 0;
  rc_said_best = -1;
  rc_noted = 0;
  rc_next = now_us() + RC_PERIOD_US;
  rc_samples = rc_sent = rc_first = rc_retried = rc_lost = 0;
  say("rate: %d rates, from %s to %s; starting at %s", nrc, rate_name(rc[0].code, rc[0].sgi, a, sizeof a),
      rate_name(rc[nrc - 1].code, rc[nrc - 1].sgi, b, sizeof b), rate_name(rc[start].code, rc[start].sgi, c, sizeof c));
}

/* every 100 ms: the period's counts averaged in, the best, the second,
   the surest chosen again; a new best said */
static void rc_update(void)
{
  int i, b = -1, s = -1, r = -1;
  char n1[48], n2[48], n3[48];
  if (now_us() < rc_next || !nrc) return;
  rc_next = now_us() + RC_PERIOD_US;
  for (i = 0; i < nrc; i++) {
    struct rc * x = &rc[i];
    if (!x->att) continue;
    {
      int p = (int)(x->ok > x->att ? 1000 : x->ok * 1000 / x->att);
      x->prob = x->prob < 0 ? p : (x->prob * 3 + p) / 4;
    }
    x->tput = x->prob < 100 ? 0 : (int)(x->prob * 9600LL / x->us);
    x->att = x->ok = 0;
  }
  for (i = 0; i < nrc; i++) if (rc[i].prob >= 0 && (b < 0 || rc[i].tput > rc[b].tput)) b = i;
  if (b < 0) return;                            /* (nothing measured: the start's) */
  for (i = 0; i < nrc; i++) if (i != b && rc[i].prob >= 0 && (s < 0 || rc[i].tput > rc[s].tput)) s = i;
  for (i = 0; i < nrc; i++) if (rc[i].prob >= 950 && (r < 0 || rc[i].tput > rc[r].tput)) r = i;
  if (r < 0) for (i = 0; i < nrc; i++) if (rc[i].prob >= 0 && (r < 0 || rc[i].prob > rc[r].prob)) r = i;
  if (s < 0) s = b > 0 ? b - 1 : b;
  rc_best = b;
  rc_second = s;
  rc_robust = r;
  if (b != rc_said_best && (now_us() - rc_said_at >= 30000000LL || rc_noted < 1000)) {
    int loud = now_us() - rc_said_at >= 30000000LL;
    rc_said_best = b;
    if (loud) rc_said_at = now_us();
    else rc_noted++;
    (loud ? athd_say : athd_note)("rate: now %s, %d%% through (%d.%d Mb/s expected); then %s, %d%%; surest %s, %d%%",
         rate_name(rc[b].code, rc[b].sgi, n1, sizeof n1), rc[b].prob / 10, rc[b].tput / 1000, rc[b].tput % 1000 / 100,
         rate_name(rc[s].code, rc[s].sgi, n2, sizeof n2), rc[s].prob < 0 ? 0 : rc[s].prob / 10,
         rate_name(rc[r].code, rc[r].sgi, n3, sizeof n3), rc[r].prob / 10);
  }
}

/* a rate to sample, or -1: in turn, one not the best whose air time
   alone could beat the best's throughput */
static int rc_sample(void)
{
  int k, i, bt = rc[rc_best].tput < 0 ? 0 : rc[rc_best].tput;
  for (k = 0; k < nrc; k++) {
    i = rc_turn;
    rc_turn = (rc_turn + 1) % nrc;
    if (i == rc_best || (int)(1000 * 9600LL / rc[i].us) <= bt) continue;
    if (rc[i].prob >= 0 && rc[i].prob < 100 && (rc[i].passed++ & 3) != 3) continue;
    return i;
  }
  return -1;
}

/* a data frame's series: up to four distinct rates */
static int rc_series(struct series * s)
{
  int c[5], t[5], n = 0, i, j, k, smp = -1;
  rc_update();
  if (nrc > 1 && ++rc_frames % RC_SAMPLE_EVERY == 0) smp = rc_sample();
  if (smp >= 0) { c[n] = smp; t[n++] = 1; rc_samples++; }
  c[n] = rc_best; t[n++] = smp >= 0 ? 2 : 3;
  c[n] = rc_second; t[n++] = 2;
  c[n] = rc_robust; t[n++] = 2;
  c[n] = 0; t[n++] = 2;
  for (i = 0, k = 0; i < n && k < 4; i++) {
    for (j = 0; j < k; j++) if (s[j].rc == c[i]) break;
    if (j < k) continue;
    s[k].code = rc[c[i]].code;
    s[k].sgi = rc[c[i]].sgi;
    s[k].tries = (u8)t[i];
    s[k].rc = (int8_t)c[i];
    k++;
  }
  return k;
}

/* a data frame's status into its rates' counts: each series before the
   final one tried in full and failed; the final one's tries its
   retries and one more, through if acknowledged (as ath_tx_rc_status
   counts them) */
static void rc_done(const struct series * s, int ns, const struct ath_tx_status * ts, int ok)
{
  int fin = ts->ts_rateindex < ns ? ts->ts_rateindex : ns - 1, i, tries = 0;
  if (ts->ts_status & (ATH9K_TXERR_FIFO | ATH9K_TXERR_FILT)) return;   /* (not the air's doing) */
  for (i = 0; i <= fin; i++) {
    int n = i < fin ? s[i].tries : ts->ts_longretry + 1;
    if (n > s[i].tries) n = s[i].tries;
    tries += n;
    if (s[i].rc < 0 || s[i].rc >= nrc) continue;
    rc[s[i].rc].att += (unsigned)n;
    rc[s[i].rc].tot_att += (unsigned)n;
    if (i == fin && ok) { rc[s[i].rc].ok++; rc[s[i].rc].tot_ok++; }
  }
  rc_sent++;
  if (!ok) rc_lost++;
  else if (tries <= 1) rc_first++;
  else rc_retried++;
}

/* ---- the scan ---- */

#define DWELL_MS 200

static int scans, nfull, nfast;

/* a channel set: a full reset onto the first (with its calibration
   data, as ath9k's operating channel), the fast channel change for the
   others (ath9k's scan: off-channel, without calibration data) */
static int set_channel(struct ath_hw *ah, int i, bool first)
{
  int r;
  long long t0 = now_us();
  tx_drain(ah);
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
  if (txq < 0 && ath_tx_init(ah) < 0) return -1;
  if (ah->fastcc_done) nfast++;
  else nfull++;
  if (first || scans == 0)
    note("channel %d (%d MHz): %s in %lld us, noise %d dBm", i + 1, ath_chans[i].channel,
         ah->fastcc_done ? "fast channel change" : "full reset", now_us() - t0, ah->noise);
  return 0;
}

static void say_txpower(struct ath_hw *ah)
{
  say("TX power: the EEPROM's targets within %d dBm (the world SKU's, as ath9k), half dB: CCK %d, OFDM 6-24 %d, 54 %d, HT20 MCS0 %d, MCS7 %d",
      CHAN_MAX_POWER, ah->txpower[ALL_TARGET_LEGACY_1L_5L], ah->txpower[ALL_TARGET_LEGACY_6_24],
      ah->txpower[ALL_TARGET_LEGACY_54], ah->txpower[ALL_TARGET_HT20_0_8_16], ah->txpower[ALL_TARGET_HT20_7]);
}

/* the RF kill switch read three times, 10 ms apart: blocked if each
   says so */
static int radio_blocked(struct ath_hw *ah)
{
  int i;
  for (i = 0; i < 3; i++) {
    if (rfkill_blocked(ah) != 1) return 0;
    if (i < 2) mynos_sleep(10000);
  }
  return 1;
}

static char env_ssid[33];                       /* (wifi.env's network, named in the scan's lines) */

/* a passive scan of channels 1 to 13, DWELL_MS each: nothing sent. -2
   if the RF kill switch blocks the radio. The networks said: their
   channel, signal, security; a name only if it is the one to join */
static int scan(struct ath_hw *ah)
{
  int i, j, n = 0;
  long long t0 = now_us();
  pthread_mutex_lock(&qlock);
  nbss = 0;
  scanned_at = now_us();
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
      say_txpower(ah);
    }
    if (i == 0) {
      say_rfkill(ah);
      if (radio_blocked(ah)) {
        ath_stoprecv(ah);
        ath9k_hw_setpower(ah, ATH9K_PM_FULL_SLEEP);
        scans++;
        say("scan %d: not done, the radio is off (the Wi-Fi key, its RF kill switch)", scans);
        return -2;
      }
    }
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
  for (i = 0; i < nbss; i++) {                  /* (other people's networks unnamed, no address said) */
    struct bss * x = &bsses[i];
    int ours = x->ssid[0] && ((env_ssid[0] && !strcmp(x->ssid, env_ssid)) || (lk.ssid[0] && !strcmp(x->ssid, lk.ssid)));
    say("  %-32s channel %2d, %4d dBm, %-14s %s%d beacons", ours ? "(wifi.env's network)" : x->ssid[0] ? "(another network)" : "(hidden)",
        x->channel, x->rssi, x->sec, x->ht ? "HT, " : "", x->beacons);
    n++;
  }
  pthread_mutex_unlock(&qlock);
  say("scan %d: %d networks in %lld ms (%d full resets, %d fast channel changes)", scans, n, (now_us() - t0) / 1000,
      nfull, nfast);
  return 0;
}

/* ---- stage 3: joining (iwmd's host side, its frames ours) ---- */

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

/* our HT Capabilities element (28 bytes), the AR9485 as ath9k's
   ath9k_cmn_setup_ht_cap describes it, 20 MHz only (MyNOS: 40 MHz
   later): SM power save off, the short GI at 20 MHz if the chip has it
   (ATH9K_HW_CAP_SGI_20), STBC received on one stream, no LDPC (not the
   AR9485's); A-MPDUs up to 64 KB, 8 us apart; MCS 0 to 7 received (one
   chain), the same sent */
#define HT_CAP_SGI_20 0x0020

static int ht_cap_element(struct ath_hw *ah, uint8_t * b)
{
  u16 cap = 0x000c | 1 << 8;                    /* (SM power save disabled; RX STBC, one stream) */
  int i, streams = 0;
  if ((ah->caps.hw_caps & ATH9K_HW_CAP_SGI_20) && !opt_nosgi) cap |= HT_CAP_SGI_20;   /* (athnosgi: neither way) */
  if (ah->caps.hw_caps & ATH9K_HW_CAP_LDPC) cap |= 0x0001;
  for (i = 0; i < 3; i++) streams += (ah->rxchainmask >> i) & 1;
  memset(b, 0, 28);
  b[0] = 45; b[1] = 26;
  b[2] = (uint8_t)cap; b[3] = (uint8_t)(cap >> 8);
  b[4] = 3 | 6 << 2;                            /* (IEEE80211_HT_MAX_AMPDU_64K, IEEE80211_HT_MPDU_DENSITY_8) */
  for (i = 0; i < streams && i < 3; i++) b[5 + i] = 0xff;
  b[5 + 12] = 0x01;                             /* (IEEE80211_HT_MCS_TX_DEFINED: the same sent) */
  return 28;
}

/* an HT Capabilities field, said: "20/40 MHz, short GI 20 and 40, ..." */
static void say_ht_cap(char * o, int n, u16 cap)
{
  snprintf(o, (size_t)n, "%s MHz, short GI%s%s%s, %sSTBC sent, STBC received on %d streams, SM power save %s",
           cap & 0x0002 ? "20/40" : "20", cap & 0x0020 ? " at 20" : "", cap & 0x0040 ? " at 40" : "",
           cap & 0x0060 ? "" : " none", cap & 0x0080 ? "" : "no ", (cap >> 8) & 3,
           ((cap >> 2) & 3) == 3 ? "off" : ((cap >> 2) & 3) == 1 ? "dynamic" : "static");
  if (cap & 0x0001) strncat(o, ", LDPC", (size_t)n - strlen(o) - 1);
  if (cap & 0x0800) strncat(o, ", A-MSDUs of 7935 bytes", (size_t)n - strlen(o) - 1);
}

/* the access point's MCS (its receive mask): "MCS 0-15 (2 streams)" */
static void say_mcs(char * o, int n, const uint8_t * m)
{
  int i, hi = -1, streams = 0;
  for (i = 0; i < 32; i++) if (m[i / 8] & (1 << (i % 8))) hi = i;
  for (i = 0; i < 4; i++) streams += m[i] != 0;
  if (hi < 0) snprintf(o, (size_t)n, "no MCS");
  else snprintf(o, (size_t)n, "MCS 0-%d (%d stream%s)", hi, streams, streams == 1 ? "" : "s");
}

/* a probe request for the network's name, to its access point */
static int send_probe(struct ath_hw *ah)
{
  uint8_t h[24], b[96];
  int n = 0, l = (int)strlen(lk.ssid);
  hdr80211(h, 0x40, 0, lk.b.bssid, lk.b.bssid);
  b[n++] = 0; b[n++] = (uint8_t)l;
  memcpy(b + n, lk.ssid, (size_t)l); n += l;
  n += rate_elements(b + n);
  if (ht_on) n += ht_cap_element(ah, b + n);
  return tx_frame(ah, h, 24, b, n, 2, mgmt_rate());
}

static int send_auth(struct ath_hw *ah)
{
  uint8_t h[24], b[6] = { 0, 0, 1, 0, 0, 0 };   /* open system, sequence 1, status 0 */
  hdr80211(h, 0xb0, 0, lk.b.bssid, lk.b.bssid);
  return tx_frame(ah, h, 24, b, 6, 1, mgmt_rate());
}

static int send_assoc(struct ath_hw *ah)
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
  if (rsn && rl > 0 && n + rl < (int)sizeof b - 48) { memcpy(b + n, rsn, (size_t)rl); n += rl; }
  if (ht_on) n += ht_cap_element(ah, b + n);
  if (lk.b.wmm && ht_on) {                     /* WMM's information element, QoS info 0: an HT station is a QoS one
                                                   (a legacy link as stage 3's, without: its data plain both ways) */
    static const uint8_t wmm[] = { 221, 7, 0x00, 0x50, 0xf2, 2, 0, 1, 0 };
    memcpy(b + n, wmm, sizeof wmm); n += (int)sizeof wmm;
  }
  return tx_frame(ah, h, 24, b, n, 1, mgmt_rate());
}

static void send_deauth(struct ath_hw *ah, int reason)
{
  uint8_t h[24], b[2] = { (uint8_t)reason, 0 };
  hdr80211(h, 0xc0, 0, lk.b.bssid, lk.b.bssid);
  tx_frame(ah, h, 24, b, 2, 1, mgmt_rate());
}

/* an ADDBA request answered: accepted (0: the immediate policy, its
   TID, a window of size frames, its timeout given back), or declined
   (37, "the request has been declined", its parameters given back); its
   dialog token */
static void send_addba_response(struct ath_hw *ah, const uint8_t * req, int size)
{
  uint8_t h[24], b[9];
  u16 par = (u16)(req[27] | req[28] << 8);
  hdr80211(h, 0xd0, 0, lk.b.bssid, lk.b.bssid);
  b[0] = 3; b[1] = 1; b[2] = req[26];           /* (block ack, ADDBA response, the token) */
  b[3] = size ? 0 : 37; b[4] = 0;
  if (size) par = (u16)((par & 0x3c) | 0x02 | size << 6);
  b[5] = (uint8_t)par; b[6] = (uint8_t)(par >> 8);
  b[7] = size ? req[29] : 0; b[8] = size ? req[30] : 0;
  tx_frame(ah, h, 24, b, 9, 1, mgmt_rate());
}

static int ba_start(int tid, int size, int ssn);
static int addba_said;                          /* (the link's ADDBA requests said: two, the rest into ath.txt) */
static void ba_stop(int tid, const char * why, int loud);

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
  } else if (sub == 0xd0 && len >= 33 && f[24] == 3 && f[25] == 0) {   /* an ADDBA request (a block ack session) */
    int par = f[27] | f[28] << 8, tid = par >> 2 & 15, size = par >> 6, imm = par & 2, ssn = (f[31] | f[32] << 8) >> 4, got = 0;
    if (ht_on && !opt_noampdu && imm && tid < 8) got = ba_start(tid, size, ssn);
    (addba_said++ < 2 ? athd_say : athd_note)("HT: the access point asks for a block ack session (TID %d, %d frames%s): %s", tid, size,
         imm ? "" : ", delayed", got ? "accepted, its A-MPDUs received (the chip answers with the block acks)" :
         !ht_on ? "declined (not HT)" : opt_noampdu ? "declined (athnoampdu): its frames come one by one" : "declined");
    send_addba_response(&hw, f, got);
  } else if (sub == 0xd0 && len >= 28 && f[24] == 3 && f[25] == 2) {   /* DELBA */
    int par = f[26] | f[27] << 8;
    if (par & 0x0800) ba_stop(par >> 12, "the access point ended it (DELBA)", 1);
  } else if ((sub == 0xc0 || sub == 0xa0) && len >= 26) {    /* deauthentication, disassociation */
    lk.lost = f[24] | f[25] << 8;
    say("%s by the access point (reason %d)", sub == 0xc0 ? "deauthenticated" : "disassociated", lk.lost);
    if (!lk.lost) lk.lost = -1;
  }
}

/* ---- stage 3: data frames, Ethernet's to 802.11's and back ---- */

/* CCMP in the chip (key.c's ath_key_config for a station): the pairwise
   key in the key cache's entry 4 (ath_reserve_key_cache_slot's first, past
   the four group ones) for the access point's address, the group key in
   the entry of its index without an address; the chip decrypts what
   matches, the host what it did not (or with athswccmp, athlegacy:
   all). Sent frames carry the CCMP header the host writes (mac80211's
   IEEE80211_KEY_FLAG_GENERATE_IV), the chip adds the MIC; if nothing
   comes back to us in the link's first 20 s though the access point
   acknowledged our frames, the host encrypts again, for this boot */
#define KEY_PAIRWISE 4
static int ccmp_chip_tx, ccmp_tx_doubted, ccmp_gtk_entry = -1, ccmp_ptk_entry = -1;
static unsigned ccmp_rx_chip, ccmp_rx_host, ccmp_rx_unicast, ccmp_tx_chip, ccmp_tx_host;
static long long ccmp_since;

/* a key into the key cache, read back: 0, or -1 */
static int key_install(struct ath_hw *ah, int entry, const uint8_t key[16], const uint8_t * mac)
{
  u32 t, m1;
  if (!ath_hw_set_keycache_entry(ah, (u16)entry, key, AR_KEYTABLE_TYPE_CCM, mac)) return -1;
  t = REG_READ(ah, AR_KEYTABLE_TYPE(entry));
  m1 = REG_READ(ah, AR_KEYTABLE_MAC1(entry));
  note("CCMP: the key cache's entry %d: type %08x, MAC1 %08x", entry, t, m1);
  if ((t & 7) != AR_KEYTABLE_TYPE_CCM) {       /* (as ath_hw_keyreset reads it) */
    say("CCMP: the key cache's entry %d did not take the key (its type reads %08x): CCMP on the host", entry, t);
    ath_hw_keyreset(ah, (u16)entry, 0);
    return -1;
  }
  return 0;
}

static void keys_clear(struct ath_hw *ah)
{
  if (ah->power_mode == ATH9K_PM_AWAKE) {
    if (ccmp_ptk_entry >= 0) ath_hw_keyreset(ah, (u16)ccmp_ptk_entry, 0);
    if (ccmp_gtk_entry >= 0) ath_hw_keyreset(ah, (u16)ccmp_gtk_entry, 0);
  }
  ccmp_ptk_entry = ccmp_gtk_entry = -1;
  ccmp_chip_tx = 0;
}

#define QLEN   256                              /* (an A-MPDU's subframes at once) */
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

/* an Ethernet frame (ours) to the AP: LLC/SNAP, CCMP once the PTK is
   known (EAPOL's first replies before it): the chip's (the CCMP header
   ours, its key cache's entry in the descriptor), else the host's; data
   at the rate control's rates, kind 1 (logged) at the lowest basic one */
static int send_eth(struct ath_hw *ah, const uint8_t * eth, int n, int kind)
{
  uint8_t h[26], body[QFRAME + 16], out[QFRAME + 32];
  int bl, hl = 24;
  struct series s[4];
  int ns, keyix = ATH9K_TXKEYIX_INVALID, icv = 0;
  if (n < 14 || n > QFRAME) return -1;
  if (kind == 0 && eth[12] == 0x08 && eth[13] == 0x00) tcp_seen(eth + 14, n - 14, 0);
  hdr80211(h, 0x08, 0x01, lk.b.bssid, eth);     /* ToDS: A1 the AP, A2 us, A3 the destination */
  if (kind == 0 && qos_tx) {                    /* (QoS data: TID 0, the normal ack policy) */
    h[0] = 0x88;
    h[24] = h[25] = 0;
    hl = 26;
  }
  memcpy(body, "\xaa\xaa\x03\x00\x00\x00", 6);
  memcpy(body + 6, eth + 12, (size_t)(n - 12));
  bl = 6 + n - 12;
  if (lk.rsn && !lk.have_ptk) return tx_frame(ah, h, hl, body, bl, kind, mgmt_rate());
  if (lk.have_ptk && ccmp_chip_tx) {           /* (the chip's: the CCMP header ours, key 0, the MIC its) */
    uint64_t pn = ++lk.tx_pn;
    h[1] |= 0x40;
    out[0] = (uint8_t)pn; out[1] = (uint8_t)(pn >> 8); out[2] = 0; out[3] = 0x20;
    out[4] = (uint8_t)(pn >> 16); out[5] = (uint8_t)(pn >> 24); out[6] = (uint8_t)(pn >> 32); out[7] = (uint8_t)(pn >> 40);
    memcpy(out + 8, body, (size_t)bl);
    bl += 8;
    keyix = ccmp_ptk_entry;
    icv = 8;
    ccmp_tx_chip++;
  } else if (lk.have_ptk) {
    h[1] |= 0x40;                              /* protected */
    bl = ccmp_encrypt(lk.tk, ++lk.tx_pn, 0, h, hl, body, bl, out);
    if (bl < 0) return -1;
    ccmp_tx_host++;
  } else
    memcpy(out, body, (size_t)bl);
  if (kind || opt_legacy) ns = legacy_series(s, kind ? mgmt_rate() : data_rate, 0);
  else ns = rc_series(s);                      /* (the rate control's series) */
  return tx_frame_at(ah, h, hl, out, bl, kind, s, ns, keyix, icv);
}

/* ---- A-MPDUs received: the access point's block ack sessions ----

   The chip answers an A-MPDU with its block ack itself (ath9k does
   nothing for IEEE80211_AMPDU_RX_START); its subframes come as frames.
   Those the access point sends again (not in the block ack) come late:
   a session's frames are held by their sequence number in a window of
   its size (802.11's receive reordering, MyNOS's code) and handed to
   netd in order: the next expected, those after it held; one past the
   window moves it, what it leaves handed on; a hole kept 100 ms given
   up. A frame before the window, or one held already: a duplicate,
   dropped. */

#define BA_WIN 64
#define BA_TIDS 8
static struct ba {
  int on, size, held;
  u16 head;                                     /* the next sequence number expected */
  long long since;                              /* (the oldest held frame's arrival) */
  int len[BA_WIN];
  u16 sn[BA_WIN];
  unsigned char (*buf)[QFRAME];                 /* BA_WIN frames, Ethernet's */
} ba[BA_TIDS];
static unsigned ba_inorder, ba_late, ba_dup, ba_gaveup;   /* (the minute's) */

static void deliver(const unsigned char * eth, int n)
{
  pthread_mutex_lock(&qlock);
  if (rx_attached) {
    if (fq_put(&rxq, eth, n) == 0) pthread_cond_signal(&rx_ready);
    else rx_qdrops++;
  }
  pthread_mutex_unlock(&qlock);
}

static int ba_start(int tid, int size, int ssn)
{
  struct ba * b = &ba[tid];
  if (!size || size > BA_WIN) size = BA_WIN;
  if (!b->buf && !(b->buf = malloc(sizeof *b->buf * BA_WIN))) return 0;
  b->on = 1;
  b->size = size;
  b->held = 0;
  b->head = (u16)(ssn & 0xfff);
  memset(b->len, 0, sizeof b->len);
  return size;
}

/* the window's head handed on if held (a frame, or a place kept: -1),
   moved one on; a hole counted given up */
static void ba_step(struct ba * b)
{
  int i = b->head % BA_WIN;
  if (b->len[i] && b->sn[i] == b->head) {
    if (b->len[i] > 0) { deliver(b->buf[i], b->len[i]); ba_late++; }
    b->len[i] = 0;
    b->held--;
  } else
    ba_gaveup++;
  b->head = (u16)((b->head + 1) & 0xfff);
}

/* those held next in order handed on */
static void ba_flow(struct ba * b)
{
  int i;
  while (b->held && b->len[i = b->head % BA_WIN] && b->sn[i] == b->head) ba_step(b);
}

static void ba_stop(int tid, const char * why, int loud)
{
  struct ba * b;
  if (tid < 0 || tid >= BA_TIDS || !ba[tid].on) return;
  b = &ba[tid];
  while (b->held) ba_step(b);
  b->on = 0;
  free(b->buf);
  b->buf = NULL;
  (loud ? athd_say : athd_note)("HT: the block ack session of TID %d ended: %s", tid, why);
}

/* a frame of a session, sequence number sn: handed on, held or dropped
   (eth NULL: one not for netd, EAPOL's, its place kept) */
static void ba_rx(struct ba * b, int sn, const unsigned char * eth, int n)
{
  int d = (sn - b->head) & 0xfff, i;
  if (d >= 2048) { ba_dup++; return; }          /* (before the window) */
  while (d >= b->size) { ba_step(b); d--; }     /* (past it: the window moved) */
  if (d == 0) {                                 /* (the next expected) */
    if (eth) { deliver(eth, n); ba_inorder++; }
    b->head = (u16)((b->head + 1) & 0xfff);
    ba_flow(b);
    if (b->held) b->since = now_us();
    return;
  }
  i = sn % BA_WIN;
  if (b->len[i] && b->sn[i] == sn) { ba_dup++; return; }
  if (!b->held) b->since = now_us();
  if (eth) memcpy(b->buf[i], eth, (size_t)n);
  b->len[i] = eth ? n : -1;
  b->sn[i] = (u16)sn;
  b->held++;
}

/* a block ack request from the access point (a compressed BAR: its TID,
   its starting sequence number): what it will not send again given up,
   the window moved to it (mac80211's ieee80211_release_reorder_frames
   for a BAR, MyNOS's code) */
static unsigned ba_bars;

static void rx_bar(const uint8_t * f, int len)
{
  int tid, ssn;
  struct ba * b;
  if (len < 20 || lk.state != L_RUN || memcmp(f + 4, hw.common.macaddr, 6) || memcmp(f + 10, lk.b.bssid, 6)) return;
  if (f[16] & 0x02) return;                     /* (a multi-TID one: not ours) */
  tid = f[17] >> 4;
  ssn = (f[18] | f[19] << 8) >> 4;
  if (tid >= BA_TIDS || !ba[tid].on) return;
  b = &ba[tid];
  ba_bars++;
  while (b->held && ((ssn - b->head) & 0xfff) && ((ssn - b->head) & 0xfff) < 2048) ba_step(b);
  if (((ssn - b->head) & 0xfff) < 2048) b->head = (u16)ssn;
  ba_flow(b);
}

/* a hole kept 100 ms: given up, the frames after it handed on */
static void ba_timeout(void)
{
  int t, i;
  for (t = 0; t < BA_TIDS; t++)
    if (ba[t].on && ba[t].held && now_us() - ba[t].since > 100000) {
      struct ba * b = &ba[t];
      while (b->held && !(b->len[i = b->head % BA_WIN] && b->sn[i] == b->head)) ba_step(b);
      ba_flow(b);
      b->since = now_us();
    }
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
  if (r & WPA_PTK) {
    int chip = !opt_legacy && !opt_swccmp && key_install(&hw, KEY_PAIRWISE, k.tk, lk.b.bssid) == 0;
    memcpy(lk.tk, k.tk, 16); lk.have_ptk = 1; lk.tx_pn = 0;
    ccmp_ptk_entry = chip ? KEY_PAIRWISE : -1;
    ccmp_chip_tx = chip && !ccmp_tx_doubted;
    say("WPA2: the pairwise key (CCMP %s)", !chip ? "on the host" : ccmp_chip_tx ? "in the chip: its key cache's entry 4" :
        "in the chip's key cache for what comes, sent encrypted by the host: the chip's encryption doubted this boot");
  }
  if (r & WPA_GTK) {
    if (k.gtk_len != 16) say("WPA2: a group key of %d bytes (not CCMP): broadcasts lost", k.gtk_len);
    else {
      /* (on the host always: with the group key in the chip's key cache
         its broadcasts still came undecrypted, some, ARP's questions
         among them (the TravelMate, 12-30, mynos-em7s: unreachable by
         its address while "connected"); without it they come with a key
         miss, as athlegacy has it, and ccmp.c decrypts them all; a few a
         second) */
      int chip = 0;
      if (ccmp_gtk_entry >= 0 && ccmp_gtk_entry != (chip ? k.gtk_idx : -1)) ath_hw_keyreset(&hw, (u16)ccmp_gtk_entry, 0);
      ccmp_gtk_entry = chip ? k.gtk_idx : -1;
      memcpy(lk.gtk, k.gtk, 16); lk.gtk_idx = k.gtk_idx; lk.have_gtk = 1;
      say("WPA2: the group key (index %d, CCMP %s)", k.gtk_idx, chip ? "in the chip" : "on the host");
    }
  }
}

static int data_said;

/* ---- TCP as it passes athd (diagnostics for the HT rounds): each flow
   (by its ports, no address), the segments coming (new bytes, bytes
   again, after a gap) and ours going (ACKs moving on, repeated); the
   first 40 segments each way after the link's first 15 s into ath.txt
   with the 802.11 frame they came in ---- */

#define NFLOW 8
static struct tflow {
  u16 lport, rport;
  int used;
  u32 max_end, last_ack, segs, newb, again, gaps, acks, ack_moved, ack_same, ackb, syn, fin, rst;
} flows[NFLOW];
static int tcp_dumped_in, tcp_dumped_out;

static struct tflow * flow_of(u16 lport, u16 rport)
{
  int i, free = -1, least = 0;
  for (i = 0; i < NFLOW; i++) {
    if (flows[i].used && flows[i].lport == lport && flows[i].rport == rport) return &flows[i];
    if (!flows[i].used && free < 0) free = i;
    if (flows[i].segs + flows[i].acks < flows[least].segs + flows[least].acks) least = i;
  }
  if (free < 0) free = least;
  memset(&flows[free], 0, sizeof flows[free]);
  flows[free].used = 1;
  flows[free].lport = lport;
  flows[free].rport = rport;
  return &flows[free];
}

/* an IPv4 packet, coming (in 1) or going: its TCP segment counted */
static void tcp_seen(const uint8_t * p, int n, int in)
{
  int ihl, tot, doff, plen;
  u32 seq, ack, end;
  u16 sp, dp;
  struct tflow * fl;
  const uint8_t * t;
  if (n < 40 || (p[0] >> 4) != 4 || p[9] != 6) return;
  ihl = (p[0] & 15) * 4;
  tot = p[2] << 8 | p[3];
  if (tot > n || tot < ihl + 20) return;
  t = p + ihl;
  sp = (u16)(t[0] << 8 | t[1]);
  dp = (u16)(t[2] << 8 | t[3]);
  seq = (u32)t[4] << 24 | (u32)t[5] << 16 | (u32)t[6] << 8 | t[7];
  ack = (u32)t[8] << 24 | (u32)t[9] << 16 | (u32)t[10] << 8 | t[11];
  doff = (t[12] >> 4) * 4;
  plen = tot - ihl - doff;
  if (plen < 0) return;
  fl = in ? flow_of(dp, sp) : flow_of(sp, dp);
  if (t[13] & 0x02) fl->syn++;
  if (t[13] & 0x01) fl->fin++;
  if (t[13] & 0x04) fl->rst++;
  if (in) {
    if (plen) {
      fl->segs++;
      end = seq + (u32)plen;
      if (fl->segs == 1) { fl->max_end = end; fl->newb += (u32)plen; }
      else if ((int)(end - fl->max_end) > 0) {
        if ((int)(seq - fl->max_end) > 0) fl->gaps++;
        fl->newb += end - fl->max_end;
        fl->max_end = end;
      } else
        fl->again++;
    }
  } else if (t[13] & 0x10) {
    fl->acks++;
    if (fl->acks > 1 && (int)(ack - fl->last_ack) > 0) { fl->ack_moved++; fl->ackb += ack - fl->last_ack; }
    else if (fl->acks > 1 && ack == fl->last_ack && !plen) fl->ack_same++;
    if (fl->acks == 1 || (int)(ack - fl->last_ack) > 0) fl->last_ack = ack;
  }
  if (lk.state == L_RUN && now_us() - link_up > 15000000LL && (in ? tcp_dumped_in : tcp_dumped_out) < 40 && (plen || !in)) {
    if (in) tcp_dumped_in++; else tcp_dumped_out++;
    if (in)
      note("tcp in  %u>%u seq %u len %d ack %u fl %02x | 802.11 fc %02x seq %u tid %d retry %d PN %u rate %02x aggr %d more %d len %d chip %d",
           sp, dp, seq, plen, ack, t[13], rx_cur.fc0, rx_cur.sn, rx_cur.tid, rx_cur.retry, rx_cur.pn, rx_cur.rate, rx_cur.aggr,
           rx_cur.more, rx_cur.datalen, rx_cur.chip);
    else
      note("tcp out %u>%u seq %u len %d ack %u win %u fl %02x | %s", sp, dp, seq, plen, ack, (unsigned)(t[14] << 8 | t[15]),
           t[13], qos_tx ? "QoS data, TID 0" : "plain data");
  }
}

/* the flows' lines: the busiest four, then their counts again from 0 */
static void say_flows(void)
{
  int i, k;
  for (k = 0; k < 4; k++) {
    struct tflow * b = NULL;
    for (i = 0; i < NFLOW; i++)
      if (flows[i].used && (flows[i].segs || flows[i].acks) && (!b || flows[i].segs + flows[i].acks > b->segs + b->acks))
        b = &flows[i];
    if (!b) break;
    say("TCP %u<%u: in %u segments, %u KB new, %u again, %u after a gap; out %u ACKs, %u moving on (%u KB), %u repeated; SYN %u FIN %u RST %u",
        b->lport, b->rport, b->segs, b->newb >> 10, b->again, b->gaps, b->acks, b->ack_moved, b->ackb >> 10, b->ack_same,
        b->syn, b->fin, b->rst);
    b->segs = b->newb = b->again = b->gaps = b->acks = b->ack_moved = b->ackb = b->ack_same = b->syn = b->fin = b->rst = 0;
  }
}

/* the Internet checksum's sum, folded later */
static u32 csum_add(u32 sum, const uint8_t * p, int n)
{
  int i;
  for (i = 0; i + 1 < n; i += 2) sum += (u32)(p[i] << 8 | p[i + 1]);
  if (n & 1) sum += (u32)(p[n - 1] << 8);
  return sum;
}

static u16 csum_fold(u32 sum)
{
  while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
  return (u16)~sum;
}

/* an IPv4 packet for netd checked: its header's checksum, its length
   within what came, TCP's or UDP's checksum (with the pseudo-header); the
   first three bad ones said with the frame they came in */
static int ip_said;

static void ip_check(const uint8_t * p, int n)
{
  int ihl, tot, proto, bad = 0, l4;
  u32 sum;
  if (n < 20 || (p[0] >> 4) != 4) return;
  ihl = (p[0] & 15) * 4;
  tot = p[2] << 8 | p[3];
  proto = p[9];
  if (ihl < 20 || tot < ihl || tot > n) { ip_badlen++; bad = 1; }
  else if (csum_fold(csum_add(0, p, ihl))) { ip_badsum++; bad = 2; }
  else if ((proto == 6 || proto == 17) && !(p[6] & 0x3f) && !p[7]) {   /* (not a fragment) */
    l4 = tot - ihl;
    sum = csum_add(0, p + 12, 8) + (u32)proto + (u32)l4;
    sum = csum_add(sum, p + ihl, l4);
    if (!(proto == 17 && l4 >= 8 && !p[ihl + 6] && !p[ihl + 7]) && csum_fold(sum)) { l4_bad++; bad = 3; }
  }
  if (!bad) { ip_ok++; return; }
  if (ip_said++ < 3)
    say("RX: a bad IPv4 packet (%s): %d bytes came, its length %d; the frame's rate %02x%s, its length %d, header %d + pad %d, %s",
        bad == 1 ? "its length" : bad == 2 ? "its header's checksum" : proto == 6 ? "TCP's checksum" : "UDP's checksum",
        n, tot, rx_cur.rate, rx_cur.aggr ? (rx_cur.more ? ", in an A-MPDU" : ", an A-MPDU's last") : "", rx_cur.datalen,
        rx_cur.hl, rx_cur.pad, rx_cur.chip ? "decrypted by the chip" : "decrypted by the host");
}

/* an MSDU (LLC/SNAP, the payload), its addresses: to Ethernet, to netd
   (through its block ack session's window if in one: sess, sequence
   number sn), EAPOL to wpa.c */
static unsigned amsdus, amsdu_subs, amsdu_bad;  /* (the minute's) */

static void rx_msdu(const uint8_t * da, const uint8_t * sa, const uint8_t * body, int bl, struct ba * sess, int sn)
{
  static uint8_t eth[QFRAME + 32];
  int type;
  if (bl < 8 || body[0] != 0xaa || body[1] != 0xaa || body[2] != 0x03) { rx_drop[D_LLC]++; return; }
  type = body[6] << 8 | body[7];
  if (bl - 8 + 14 > (int)sizeof eth) { rx_drop[D_LONG]++; return; }
  if (type == 0x0800 && lk.state == L_RUN) ip_check(body + 8, bl - 8);
  memcpy(eth, da, 6);
  memcpy(eth + 6, sa, 6);
  eth[12] = (uint8_t)(type >> 8); eth[13] = (uint8_t)type;
  memcpy(eth + 14, body + 8, (size_t)(bl - 8));
  if (type == 0x888e || lk.state != L_RUN) {    /* (not for netd: its place in a session's window kept) */
    if (sess) ba_rx(sess, sn, NULL, 0);
    if (type == 0x888e) eapol(eth, bl - 8 + 14);
    else rx_drop[D_EARLY]++;
    return;
  }
  if (type == 0x0800) tcp_seen(eth + 14, bl - 8, 1);
  if (sess) { rx_sess++; ba_rx(sess, sn, eth, bl - 8 + 14); }
  else deliver(eth, bl - 8 + 14);
}

/* a data frame from the AP: decrypted, to Ethernet, to netd (EAPOL to
   wpa.c); an A-MSDU (802.11n's: the QoS control's bit 7, which an HT
   station must take, block ack session or not) split into its MSDUs */
static void rx_data(const uint8_t * f, int len, int rssi, int chip)
{
  static uint8_t plain[4096];
  int qos = (f[0] & 0x80) != 0, hl = 24 + (qos ? 2 : 0), bl, amsdu = qos && (f[24] & 0x80);
  const uint8_t * body;
  static int last_seq = -1;
  int seq = f[22] | f[23] << 8;
  struct ba * sess;
  if (lk.state < L_ASSOC || !lk.got_assoc || (f[1] & 3) != 2 || memcmp(f + 10, lk.b.bssid, 6)) return;
  if (f[0] & 0x40) { rx_drop[D_NULL]++; return; }   /* (no data: a null frame) */
  if ((f[4] & 1) && !memcmp(f + 16, hw.common.macaddr, 6)) { rx_drop[D_OWN]++; return; }   /* (our own broadcast, sent back) */
  if (!(f[4] & 1)) {                           /* a retry of the last one: dropped */
    int k = qos ? f[24] & 15 : 16;              /* (the TID; 16: plain data) */
    if (memcmp(f + 4, hw.common.macaddr, 6)) { rx_drop[D_OTHER]++; return; }
    if ((f[1] & 0x08) && seq == last_seq) { rx_drop[D_RETRY]++; return; }
    last_seq = seq;
    rx_by_tid[k]++;
    if (f[1] & 0x08) rx_retrybit++;
    /* a frame sent again (its retry bit) whose TID and sequence number
       came in the last 500 ms: the same frame again (802.11's duplicate
       detection, by TID: an A-MPDU's subframes sent again are not the
       last one's; 500 ms: 4096 numbers last longer at 70 Mb/s) */
    if (k < 16 && (f[1] & 0x08) && rx_seen[k][seq >> 4] && (int)(now_ms() - rx_seen[k][seq >> 4]) < 500) {
      rx_drop[D_DUP]++;
      return;
    }
    if (k < 16) rx_seen[k][seq >> 4] = now_ms() | 1;
  }
  if (qos && (f[1] & 0x80)) hl += 4;           /* (an HT control field) */
  if (len < hl + 8) { rx_drop[D_SHORT]++; return; }
  if (rssi > -256) lk.rssi = rssi;
  body = f + hl;
  bl = len - hl;
  if (hl & 3) {                                /* (the chip pads the header to 4 bytes, ath9k says) */
    int pad = hl & 3, padded;
    static int said = -1;
    if (f[1] & 0x40) padded = bl >= pad + 8 && f[hl + pad + 2] == 0 && (f[hl + pad + 3] & 0x20);
    else padded = bl >= pad + 8 && body[pad] == 0xaa && body[pad + 1] == 0xaa && body[pad + 2] == 0x03;
    if (padded != said) {
      said = padded;
      note("RX: a QoS data frame's %d-byte header %s", hl, padded ? "padded to 4 bytes, as ath9k has it" : "not padded");
    }
    if (padded) { body += pad; bl -= pad; }
    rx_cur.pad = padded ? pad : 0;
  } else
    rx_cur.pad = 0;
  /* a protected frame without the chip's error and no key entry named:
     decrypted by the chip if its key id is the group key's the chip has
     (ath9k: keymap); else the host's. Without this, every broadcast the
     chip had decrypted went to ccmp.c and was lost: ARP's questions,
     DHCP's offers; the TravelMate "connected" but unreachable, 12-30 */
  if (chip == 2)
    chip = (f[4] & 1) && ccmp_gtk_entry >= 0 && bl >= 8 && (body[3] & 0x20)   /* (ExtIV: CCMP's header) */
           && (body[3] >> 6) == ccmp_gtk_entry ? 1 : 0;
  rx_cur.hl = hl;
  rx_cur.chip = chip;
  rx_cur.sn = seq >> 4;
  rx_cur.tid = qos ? f[24] & 15 : -1;
  rx_cur.retry = (f[1] & 0x08) != 0;
  rx_cur.fc0 = f[0];
  rx_cur.pn = (f[1] & 0x40) && bl >= 8 ? (u32)body[0] | (u32)body[1] << 8 | (u32)body[4] << 16 | (u32)body[5] << 24 : 0;
  if (f[1] & 0x40) {                           /* protected: the pairwise key, or the group's */
    int group = f[4] & 1;
    const uint8_t * key = group ? lk.gtk : lk.tk;
    if (group ? !lk.have_gtk : !lk.have_ptk) { rx_drop[D_NOKEY]++; return; }
    if (chip && bl >= 16 + 8 && (amsdu ? (body[8 + 12] << 8 | body[8 + 13]) <= bl - 16 - 14 :
                                  body[8] == 0xaa && body[9] == 0xaa && body[10] == 0x03)) {
      body += 8;                               /* (decrypted by the chip: its CCMP header and MIC left) */
      bl -= 16;
      ccmp_rx_chip++;
    } else {
      bl = ccmp_decrypt(key, f, hl, body, bl, plain, NULL, NULL);
      if (bl < 0) {
        rx_drop[chip ? D_CHIPSAID : D_HOSTFAIL]++;
        if (data_said++ < 5) say("a %s frame not decrypted%s", group ? "group" : "unicast", chip ? " (the chip said it was)" : "");
        return;
      }
      body = plain;
      ccmp_rx_host++;
    }
    if (!group && lk.state == L_RUN) ccmp_rx_unicast++;
  } else if (lk.rsn && !(bl >= 8 && body[6] == 0x88 && body[7] == 0x8e)) {
    rx_drop[D_CLEAR]++;
    return;                                    /* (unprotected on a WPA2 network: only EAPOL) */
  }
  sess = qos && !(f[4] & 1) && !(f[24] & 8) && ba[f[24] & 7].on ? &ba[f[24] & 7] : NULL;
  if (amsdu) {                                 /* an A-MSDU: subframes (DA, SA, length, the MSDU; 4-byte padded) */
    int at = 0, k = 0;
    if (sess) ba_rx(sess, seq >> 4, NULL, 0);   /* (its place kept; its MSDUs handed on at once) */
    amsdus++;
    while (at + 14 <= bl) {
      int ml = body[at + 12] << 8 | body[at + 13];
      if (at + 14 + ml > bl) { amsdu_bad++; break; }
      rx_msdu(body + at, body + at + 6, body + at + 14, ml, NULL, 0);
      k++;
      at += (14 + ml + 3) & ~3;
    }
    amsdu_subs += (unsigned)k;
    return;
  }
  rx_msdu(f + 4, f + 16, body, bl, sess, seq >> 4);    /* (DA: A1, SA: A3) */
}

/* ---- joining and leaving ---- */

/* the link left: a deauthentication first if asked (and associated);
   the BSSID cleared, the queue drained, the receiver stopped, the chip
   asleep: nothing left sending */
static void leave(struct ath_hw *ah, int deauth)
{
  int i;
  if (lk.state == L_IDLE) return;
  if (deauth && lk.state >= L_ASSOC && ah->power_mode == ATH9K_PM_AWAKE) {
    send_deauth(ah, 3);
    say("left the network (a deauthentication sent)");
  }
  if (ah->power_mode == ATH9K_PM_AWAKE) {
    tx_drain(ah);
    keys_clear(ah);
    memset(ah->common.curbssid, 0, 6);
    ah->common.curaid = 0;
    ath9k_hw_write_associd(ah);
    ath_stoprecv(ah);
    ath9k_hw_setpower(ah, ATH9K_PM_FULL_SLEEP);
  }
  for (i = 0; i < BA_TIDS; i++) ba_stop(i, "the link left", 0);
  pthread_mutex_lock(&qlock);
  lk.state = L_IDLE;
  ccmp_ptk_entry = ccmp_gtk_entry = -1;
  ccmp_chip_tx = 0;
  lk.have_ptk = lk.have_gtk = 0;
  memset(lk.tk, 0, sizeof lk.tk);
  memset(lk.gtk, 0, sizeof lk.gtk);
  rxq.n = txq_eth.n = 0;
  pthread_mutex_unlock(&qlock);
}

/* a switch: /etc/drivers/NAME there (or, as before, in the first user's home) */
static int switch_on(const char * name)
{ return mynos_switch(name, NULL, 0) != NULL; }

/* the switches read; HT chosen for the link, the access point's HT and
   ours said (capabilities, never an address) */
static void choose_ht(struct ath_hw *ah)
{
  static const char * dens[8] = { "no", "1/4 us", "1/2 us", "1 us", "2 us", "4 us", "8 us", "16 us" };
  static const char * prot[4] = { "none", "non-member", "20 MHz", "non-HT mixed" };
  static const char * sec[4] = { "none", "above", "?", "below" };
  char a[200], m[48];
  uint8_t ours[28];
  opt_legacy = switch_on("athlegacy");
  opt_noht = switch_on("athnoht");
  opt_nosgi = switch_on("athnosgi");
  opt_swccmp = switch_on("athswccmp");
  opt_noampdu = switch_on("athnoampdu");
  opt_legacytx = switch_on("athlegacytx");
  opt_noqos = switch_on("athnoqos");
  if (opt_legacy || opt_noht || opt_nosgi || opt_swccmp || opt_noampdu || opt_legacytx || opt_noqos)
    say("switches:%s%s%s%s%s%s%s", opt_legacy ? " athlegacy (stage 3's legacy rates, CCMP on the host)" : "",
        opt_noht ? " athnoht (no HT)" : "", opt_nosgi ? " athnosgi (no short GI, either way)" : "",
        opt_swccmp ? " athswccmp (CCMP on the host)" : "", opt_noampdu ? " athnoampdu (no A-MPDU received)" : "",
        opt_legacytx ? " athlegacytx (HT received, legacy rates sent)" : "", opt_noqos ? " athnoqos (no QoS data sent)" : "");
  ht_on = lk.b.ht && (ah->caps.hw_caps & ATH9K_HW_CAP_HT) && !opt_legacy && !opt_noht && (lk.b.ht_mcs[0] & 1) && !ht_refused &&
          lk.b.wmm;                             /* (HT needs QoS: no WMM, no HT) */
  qos_tx = ht_on && !opt_noqos;                /* (an HT station is a QoS one: mac80211 sends QoS data to a QoS AP) */
  sgi_on = ht_on && (lk.b.ht_cap & HT_CAP_SGI_20) && (ah->caps.hw_caps & ATH9K_HW_CAP_SGI_20) && !opt_nosgi;
  if (lk.b.ht) {
    say_ht_cap(a, sizeof a, lk.b.ht_cap);
    say_mcs(m, sizeof m, lk.b.ht_mcs);
    say("HT: the access point's: %s, %s; A-MPDUs up to %d KB, %s apart", m, a, 8 << (lk.b.ht_ampdu & 3),
        dens[(lk.b.ht_ampdu >> 2) & 7]);
    if (lk.b.ht_op)
      say("HT: its operation: primary channel %d, secondary channel %s, %s; protection %s%s%s", lk.b.ht_chan,
          sec[lk.b.ht_op1 & 3], lk.b.ht_op1 & 4 ? "any width" : "20 MHz only", prot[lk.b.ht_op2 & 3],
          lk.b.ht_op2 & 4 ? ", non-greenfield stations" : "", lk.b.ht_op2 & 0x10 ? ", non-HT stations nearby" : "");
  }
  ht_cap_element(ah, ours);
  say_ht_cap(a, sizeof a, (u16)(ours[2] | ours[3] << 8));
  say_mcs(m, sizeof m, ours + 5);
  if (ht_on) {
    say("HT: ours (in the probe and association requests): %s, %s; A-MPDUs up to 64 KB, 8 us apart", m, a);
    if (opt_legacytx) say("HT: used for what comes; data sent at legacy rates (athlegacytx), %s", qos_tx ? "as QoS data (TID 0)" : "as plain data");
    else say("HT: used: data sent at MCS 0-7%s, 20 MHz, %s", sgi_on ? " with the short GI" : "", qos_tx ? "as QoS data (TID 0)" : "as plain data");
  } else
    say("HT: not used (%s): legacy rates", opt_legacy ? "athlegacy" : opt_noht ? "athnoht" : !lk.b.ht ? "the access point is not HT" :
        ht_refused ? "the last association with HT failed: this one without" :
        !(ah->caps.hw_caps & ATH9K_HW_CAP_HT) ? "the chip is not HT" : !lk.b.wmm ? "the access point has no WMM: HT needs QoS" :
        "the access point's MCS 0 missing");
}

/* the link said once a minute: its signal; the data frames sent (at the
   first try, retried, lost), the rates chosen; those received, by rate;
   where CCMP is done */

static void say_link(void)
{
  int i, most = -1;
  unsigned ht = 0;
  char a[48], b[48], c[48], cc[120];
  u32 isr;
  if (now_us() < link_next) return;
  link_next = now_us() + (now_us() - link_up < 60000000LL ? 10000000LL : 60000000LL);
  for (i = 0; i < RX_RATES; i++) {
    if (rx_by_rate[i] && (most < 0 || rx_by_rate[i] > rx_by_rate[most])) most = i;
    if (i >= 12) ht += rx_by_rate[i];
  }
  if (opt_legacy)
    say("link: %d dBm, channel %d; TX at %s (stage 3's stepping), %d acknowledged, %d not", lk.rssi, lk.b.channel,
        rate_name(data_rate, 0, a, sizeof a), tx_ok, tx_fail);
  else {
    say("link: %d dBm, channel %d%s; TX %u data frames: %u at the first try, %u retried, %u lost; %u samples", lk.rssi,
        lk.b.channel, ht_on ? ", HT" : "", rc_sent, rc_first, rc_retried, rc_lost, rc_samples);
    say("link: TX at %s %d%%, then %s %d%%, surest %s %d%%", rate_name(rc[rc_best].code, rc[rc_best].sgi, a, sizeof a),
        rc[rc_best].prob < 0 ? 0 : rc[rc_best].prob / 10, rate_name(rc[rc_second].code, rc[rc_second].sgi, b, sizeof b),
        rc[rc_second].prob < 0 ? 0 : rc[rc_second].prob / 10, rate_name(rc[rc_robust].code, rc[rc_robust].sgi, c, sizeof c),
        rc[rc_robust].prob < 0 ? 0 : rc[rc_robust].prob / 10);
  }
  if (!lk.rsn) snprintf(cc, sizeof cc, "open network");
  else snprintf(cc, sizeof cc, "CCMP: sent %u by the chip, %u by the host; received %u by the chip, %u by the host",
                ccmp_tx_chip, ccmp_tx_host, ccmp_rx_chip, ccmp_rx_host);
  say("link: RX %u data frames%s%s, %u%% HT, %u%% short GI%s, %u%% in A-MPDUs; %s", rx_count, most >= 0 ? ", most at " : "",
      most >= 0 ? (most >= 12 ? rate_name(0x80 | (most - 12), 0, b, sizeof b) : rate_name(most, 0, b, sizeof b)) : "",
      rx_count ? ht * 100 / rx_count : 0, rx_count ? rx_sgi * 100 / rx_count : 0, rx_40 ? ", some at 40 MHz" : "",
      rx_count ? rx_aggr * 100 / rx_count : 0, cc);
  if (ba_inorder || ba_late || ba_dup || ba_gaveup || ba_bars || amsdus)
    say("link: A-MPDUs: %u subframes before a last; window: %u in order, %u held, %u duplicates, %u holes given up, %u BARs; "
        "A-MSDUs %u (%u MSDUs, %u cut short)", rx_sub, ba_inorder, ba_late, ba_dup, ba_gaveup, ba_bars, amsdus, amsdu_subs, amsdu_bad);
  ba_inorder = ba_late = ba_dup = ba_gaveup = ba_bars = rx_sub = amsdus = amsdu_subs = amsdu_bad = 0;
  say("link: RX drops: null %u, own %u, not ours %u, retries %u, short %u, no key %u, undecrypted %u (chip said ok %u), "
      "clear %u, not LLC %u, long %u, early %u; IPv4: %u good, bad: %u sum, %u length, %u TCP/UDP",
      rx_drop[D_NULL], rx_drop[D_OWN], rx_drop[D_OTHER], rx_drop[D_RETRY], rx_drop[D_SHORT], rx_drop[D_NOKEY],
      rx_drop[D_HOSTFAIL], rx_drop[D_CHIPSAID], rx_drop[D_CLEAR], rx_drop[D_LLC], rx_drop[D_LONG], rx_drop[D_EARLY],
      ip_ok, ip_badsum, ip_badlen, l4_bad);
  say("link: RX unicast data by TID: 0 %u, 5 %u, 6 %u, others %u, plain %u; %u with the retry bit, %u again within 0.5 s (dropped), %u through a session's window",
      rx_by_tid[0], rx_by_tid[5], rx_by_tid[6],
      rx_by_tid[1] + rx_by_tid[2] + rx_by_tid[3] + rx_by_tid[4] + rx_by_tid[7] + rx_by_tid[8] + rx_by_tid[9] + rx_by_tid[10] +
      rx_by_tid[11] + rx_by_tid[12] + rx_by_tid[13] + rx_by_tid[14] + rx_by_tid[15],
      rx_by_tid[16], rx_retrybit, rx_drop[D_DUP], rx_sess);
  {
    static const char * wh[4] = { "single frames", "A-MPDUs' first", "middle", "last" };
    char t[4][40];
    int w, r, m;
    for (w = 0; w < 4; w++) {
      unsigned tot = 0;
      for (r = 0, m = -1; r < RX_RATES; r++) { tot += rx_where[w][r]; if (rx_where[w][r] && (m < 0 || rx_where[w][r] > rx_where[w][m])) m = r; }
      if (m < 0) snprintf(t[w], sizeof t[w], "none");
      else snprintf(t[w], sizeof t[w], "%u, most %s %u", tot, m >= 12 ? "MCS" : "legacy", m >= 12 ? m - 12 : rates[m].kbps / 1000);
    }
    say("link: RX rate words: %s: %s; %s: %s; %s: %s; %s: %s", wh[0], t[0], wh[1], t[1], wh[2], t[2], wh[3], t[3]);
    memset(rx_where, 0, sizeof rx_where);
  }
  say_flows();
  memset(rx_by_tid, 0, sizeof rx_by_tid);
  rx_retrybit = rx_sess = 0;
  memset(rx_drop, 0, sizeof rx_drop);
  ip_ok = ip_badsum = ip_badlen = l4_bad = 0;
  isr = REG_READ(&hw, AR_ISR);                  /* (the causes latched since: written back, cleared) */
  REG_WRITE(&hw, AR_ISR, isr & (AR_ISR_RXEOL | AR_ISR_RXORN | AR_ISR_TXURN));
  say("link: health: TX hung %u, its FIFO full %u, bad statuses %u; RX at most %u frames a poll (128 buffers), netd's queue full %u%s%s%s; resets %u/%u/%u",
      tx_hangs, tx_fullwaits, tx_errdesc, rx_poll_most, rx_qdrops, isr & AR_ISR_RXEOL ? ", RXEOL (no buffer)" : "",
      isr & AR_ISR_RXORN ? ", RXORN (overrun)" : "", isr & AR_ISR_TXURN ? ", TXURN" : "", resets[1], resets[2], resets[3]);
  tx_hangs = tx_fullwaits = tx_errdesc = rx_poll_most = rx_qdrops = 0;
  ccmp_rx_chip = ccmp_rx_host = ccmp_tx_chip = ccmp_tx_host = 0;
  if (!opt_legacy)
    for (i = 0; i < nrc; i++)
      if (rc[i].tot_att)
        note("link:   %s: %u tries, %u through, %d%% lately", rate_name(rc[i].code, rc[i].sgi, a, sizeof a), rc[i].tot_att,
             rc[i].tot_ok, rc[i].prob < 0 ? 0 : rc[i].prob / 10);
  for (i = 0; i < nrc; i++) rc[i].tot_att = rc[i].tot_ok = 0;
  memset(rx_by_rate, 0, sizeof rx_by_rate);
  rx_sgi = rx_40 = rx_count = rx_aggr = 0;
  rc_sent = rc_first = rc_retried = rc_lost = rc_samples = 0;
}

/* wait (polling) for a flag, up to ms */
static int wait_flag(struct ath_hw *ah, volatile int * flag, int ms)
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

/* the network named, its strongest access point: 0 joined, or -1 and why */
static int join(struct ath_hw *ah, const char * ssid, const char * pass, char * err, int errlen)
{
  int i, k, found = -1, r;
  long long t0 = now_us();
  leave(ah, 1);
  for (k = 0; k < 2 && found < 0; k++) {
    if (k == 1 || !nbss || now_us() - scanned_at > SCAN_OLD_US) {
      r = scan(ah);
      if (r == -2) { want("the radio is off (the Wi-Fi key, its RF kill switch)", err, errlen); return -1; }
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
  /* (no network's name in the log: it goes onto the round's stick) */
  say("join: %s, channel %d, %d dBm, %s%s%s, beacon %u TU, DTIM %u",
      env_ssid[0] && !strcmp(ssid, env_ssid) ? "wifi.env's network" : "a network asked for", lk.b.channel, lk.b.rssi, lk.rsn ? "WPA2-PSK" : "open", lk.b.wmm ? ", WMM" : "", lk.b.ht ? ", HT" : "",
      lk.b.bintval, lk.b.dtim_period);
  choose_ht(ah);
  if (lk.rsn) wpa_start(ssid, pass, hw.common.macaddr, lk.b.group);
  lk.rssi = lk.b.rssi;
  lk.aid = 0;
  lk.lost = 0;
  lk.chan = lk.b.channel - 1;
  data_rate = rate_upto(RATE_24M);
  ok_run = fail_run = 0;
  /* the channel, with its calibration (ath9k's operating channel); the
     BSSID for the MAC's filter (ath9k_bss_info_changed's
     ath9k_hw_write_associd), beacons kept for the link's watch */
  if (!ath9k_hw_setpower(ah, ATH9K_PM_AWAKE) || set_channel(ah, lk.chan, true) < 0) {
    ath9k_hw_setpower(ah, ATH9K_PM_FULL_SLEEP);
    want("the chip did not take the channel", err, errlen);
    return -1;
  }
  scan_ch = lk.b.channel;
  if (!opt_legacy) rc_setup(ah);              /* (the channel set: its rates' air times) */
  memset(rx_by_rate, 0, sizeof rx_by_rate);
  rx_sgi = rx_40 = rx_count = rx_aggr = 0;
  rx_ht_said = addba_said = ip_said = data_said = 0;
  memset(rx_drop, 0, sizeof rx_drop);
  ip_ok = ip_badsum = ip_badlen = l4_bad = 0;
  memset(rx_seen, 0, sizeof rx_seen);
  memset(rx_by_tid, 0, sizeof rx_by_tid);
  memset(rx_where, 0, sizeof rx_where);
  memset(flows, 0, sizeof flows);
  rx_retrybit = rx_sess = 0;
  tcp_dumped_in = tcp_dumped_out = 0;
  if (radio_blocked(ah)) { lk.state = L_AUTH; leave(ah, 0); want("the radio is off (the Wi-Fi key, its RF kill switch)", err, errlen); return -1; }
  memcpy(ah->common.curbssid, lk.b.bssid, 6);
  ah->common.curaid = 0;
  ath9k_hw_write_associd(ah);
  pthread_mutex_lock(&qlock);
  lk.state = L_AUTH;
  lk.last_beacon = now_us();
  pthread_mutex_unlock(&qlock);
  say("join: on channel %d (%s), TX power %d dBm at most", lk.b.channel, ah->fastcc_done ? "fast change" : "full reset",
      ah->regulatory.max_power_level / 2);
  for (i = 0, lk.got_probe = 0; i < 2 && !lk.got_probe; i++) {      /* (an active probe: the AP there) */
    send_probe(ah);
    wait_flag(ah, &lk.got_probe, 60);
  }
  say("join: probe %s", lk.got_probe ? "answered" : "not answered (going on: its beacons were heard)");
  for (i = 0, lk.got_auth = 0; i < 4 && !lk.got_auth && !lk.lost; i++) {
    send_auth(ah);
    wait_flag(ah, &lk.got_auth, 300);
  }
  if (!lk.got_auth || lk.auth_status) {
    leave(ah, 0);
    snprintf(err, (size_t)errlen, lk.got_auth ? "the access point refused the authentication (status %d)" :
             "no answer from the access point", lk.auth_status);
    say("join: %s (TX: %d acknowledged, %d not)", err, tx_ok, tx_fail);
    return -1;
  }
  say("join: authenticated (open system)");
  lk.state = L_ASSOC;
  for (i = 0, lk.got_assoc = 0; i < 4 && !lk.got_assoc && !lk.lost; i++) {
    send_assoc(ah);
    wait_flag(ah, &lk.got_assoc, 500);
  }
  if (!lk.got_assoc || lk.assoc_status) {
    ht_refused = ht_on;                         /* (the next join without HT, the one after with it again) */
    leave(ah, 1);
    snprintf(err, (size_t)errlen, lk.got_assoc ? "the access point refused the association (status %d)" :
             "no answer to the association", lk.assoc_status);
    say("join: %s", err);
    return -1;
  }
  ht_refused = 0;
  ah->common.curaid = lk.aid;
  ath9k_hw_write_associd(ah);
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
    say("join: the keys installed (CCMP: sent %s, received %s)", ccmp_chip_tx ? "by the chip" : "by the host (ccmp.c)",
        ccmp_ptk_entry >= 0 ? "by the chip, the host when it did not" : "by the host (ccmp.c)");
  }
  pthread_mutex_lock(&qlock);
  lk.state = L_RUN;
  lk.count++;
  lk.last_beacon = now_us();
  pthread_mutex_unlock(&qlock);
  link_next = now_us() + 10000000LL;            /* (each 10 s in the link's first minute) */
  link_up = rx_last = now_us();
  want_reset = 0;
  tx_hangs = tx_fullwaits = tx_errdesc = rx_poll_most = rx_qdrops = 0;
  ccmp_since = now_us();
  ccmp_rx_unicast = ccmp_tx_acked = 0;
  ccmp_rx_chip = ccmp_rx_host = ccmp_tx_chip = ccmp_tx_host = 0;
  say("join: connected in %lld ms: the link is up (netd's DHCP next)", (now_us() - t0) / 1000);
  return 0;
}

/* ---- wifi/1, as iwmd and wifid serve it: "wifi" (0 the MAC address,
   1 send a frame, 2 the status, 4 the signal, 8 on, asked), "wifirx" (3
   the frames), "wifictl" (5 scan: the networks, each name once, its
   strongest; 6 join, remembered in /etc/secrets/wifi.env; 7 disconnect;
   8 on or off). The main thread alone speaks to the chip: what is asked
   is handed to it under qlock. ---- */

enum { OP_NONE, OP_SCAN, OP_JOIN, OP_LEAVE, OP_ON, OP_OFF };
static pthread_cond_t op_cond = PTHREAD_COND_INITIALIZER, op_done = PTHREAD_COND_INITIALIZER;
static int op, op_result, ctl_port = -1, enabled = 1, dead;
static char op_ssid[33], op_pass[65], op_error[128];
static char env_ssid[33], env_pass[65];
static int want_join;
static long long next_join;

#define ENV_FILE "/etc/secrets/wifi.env"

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
static void do_asked(struct ath_hw *ah)
{
  int what, r = 0;
  char ssid[33], pass[65], err[128] = "";
  pthread_mutex_lock(&qlock);
  what = op;
  memcpy(ssid, op_ssid, sizeof ssid);
  memcpy(pass, op_pass, sizeof pass);
  pthread_mutex_unlock(&qlock);
  if (what == OP_NONE) return;
  if ((what == OP_SCAN || what == OP_JOIN) && dead) { r = -1; snprintf(err, sizeof err, "the Wi-Fi card failed (/var/hwinfo's ath.txt)"); }
  else if ((what == OP_SCAN || what == OP_JOIN) && !enabled) { r = -1; snprintf(err, sizeof err, "the Wi-Fi is off (wifi on)"); }
  else if (what == OP_SCAN && lk.state != L_IDLE) {
    say("scan: connected, the networks as last heard (a scan would leave the network's channel)");
  } else if (what == OP_SCAN) {
    r = scan(ah);
    if (r == -2) snprintf(err, sizeof err, "the radio is off: the Wi-Fi key (its RF kill switch) turned it off");
    else if (r < 0) { dead = 1; ath9k_hw_setpower(ah, ATH9K_PM_FULL_SLEEP); snprintf(err, sizeof err, "the scan failed (/var/hwinfo's ath.txt)"); }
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
static void send_queued(struct ath_hw *ah)
{
  static unsigned char fr[QFRAME];
  int n;
  for (;;) {
    if (nin >= ATH_TXFIFO_DEPTH_) break;      /* (the rest when there is room: the receiver read meanwhile) */
    pthread_mutex_lock(&qlock);
    n = fq_get(&txq_eth, fr);
    pthread_mutex_unlock(&qlock);
    if (n < 0) break;
    if (lk.state == L_RUN) send_eth(ah, fr, n, 0);
  }
}

/* hw.c's ar9003_get_pll_sqsum_dvc: the baseband PLL's measure (the PLL
   work-around, link.c's ath_hw_pll_work: the AR9340's and AR9330's, as
   main.c's ath_restart_work runs it; not the AR9485's) */
static u32 ar9003_get_pll_sqsum_dvc(struct ath_hw *ah)
{
	int i = 0;

	REG_CLR_BIT(ah, PLL3, PLL3_DO_MEAS_MASK);
	udelay(100);
	REG_SET_BIT(ah, PLL3, PLL3_DO_MEAS_MASK);

	while ((REG_READ(ah, PLL4) & PLL4_MEAS_DONE) == 0) {

		udelay(100);

		if (i >= 100) {
			note("PLL4 measurement not done");
			break;
		}

		i++;
	}

	return (REG_READ(ah, PLL3) & SQSUM_DVC_MASK) >> 3;
}

/* the chip reset on the link's channel, joined still, as ath9k's
   ath_reset does after a TX hang, a quiet receiver or the PLL's
   work-around: the frames in flight dropped, the receiver stopped, the
   full reset with the channel's calibration data, the receiver started;
   the BSSID and AID kept (ath9k_hw_reset writes them again), the key
   cache's entries checked and written again if the reset emptied them */
static long long reset_said;

static void link_reset(struct ath_hw *ah, int why)
{
  static const char * whys[4] = { "", "TX hung", "the receiver quiet for 1 s", "the PLL's measure past 0x40000 three times" };
  long long t0 = now_us();
  int keys = 0, held = 0, i;
  resets[why]++;
  for (i = 0; i < BA_TIDS; i++) held += ba[i].held;
  if (set_channel(ah, lk.chan, true) < 0) { say("link: the chip's reset failed (%s): leaving", whys[why]); lk.lost = -4; return; }
  if (ccmp_ptk_entry >= 0 && (REG_READ(ah, AR_KEYTABLE_TYPE(ccmp_ptk_entry)) & 7) != AR_KEYTABLE_TYPE_CCM) {
    keys = 1;
    if (key_install(ah, ccmp_ptk_entry, lk.tk, lk.b.bssid) < 0) { ccmp_ptk_entry = -1; ccmp_chip_tx = 0; }
  }
  if (ccmp_gtk_entry >= 0 && (REG_READ(ah, AR_KEYTABLE_TYPE(ccmp_gtk_entry)) & 7) != AR_KEYTABLE_TYPE_CCM) {
    keys = 1;
    if (key_install(ah, ccmp_gtk_entry, lk.gtk, NULL) < 0) ccmp_gtk_entry = -1;
  }
  rx_last = lk.last_beacon = now_us();
  want_reset = 0;                               /* (a hang seen while draining: this reset's) */
  (now_us() - reset_said > 10000000LL ? athd_say : athd_note)(
      "link: the chip reset (%s) in %lld ms, joined still%s; %d frames held for the order; resets so far: %u TX hung, %u receiver quiet, %u PLL",
      whys[why], (now_us() - t0) / 1000, keys ? ", the keys written again (the reset emptied the key cache)" : "", held,
      resets[1], resets[2], resets[3]);
  if (now_us() - reset_said > 10000000LL) reset_said = now_us();
  link_next = now_us() + 10000000LL;            /* (the link's lines again in 10 s) */
}

/* the chip's health, joined: a TX hang (tx_poll's), the receiver quiet
   for 1 s (beacons come each 100 ms: link.c's ath_hw_rx_inactive_check
   for the AR9485's), the PLL's measure each 100 ms on the AR9340 and
   AR9330 (link.c's ath_hw_pll_rx_hang_check): a reset */
static void watch_chip(struct ath_hw *ah)
{
  static long long next_pll;
  static int pll_high;
  if (!want_reset && now_us() - rx_last > 1000000LL) want_reset = 2;
  if (!want_reset && (AR_SREV_9340(ah) || AR_SREV_9330(ah)) && now_us() >= next_pll) {   /* (main.c's ath_restart_work: not the AR9485's) */
    u32 sq = ar9003_get_pll_sqsum_dvc(ah);
    next_pll = now_us() + 100000;
    if (sq >= 0x40000) {
      note("PLL: sqsum_dvc %05x", sq);
      if (++pll_high == 3) { pll_high = 0; want_reset = 3; }
    } else
      pll_high = 0;
  }
  if (want_reset) {
    int why = want_reset;
    want_reset = 0;
    link_reset(ah, why);
  }
}

/* the link watched: its beacons (3 s without one: lost), the RF kill
   switch (each second), the AP's deauthentication; the chip's health */
static void watch_link(struct ath_hw *ah)
{
  static long long next_rfkill;
  if (lk.state != L_RUN) return;
  watch_chip(ah);
  if (lk.lost) return;
  if (now_us() - lk.last_beacon > 3000000LL) {
    say("the access point's beacons lost for 3 s: disconnected");
    lk.lost = -2;
  } else if (now_us() >= next_rfkill) {
    next_rfkill = now_us() + 1000000LL;
    if (radio_blocked(ah)) { say("the radio was switched off (the Wi-Fi key): disconnected"); lk.lost = -3; }
  }
  if (ccmp_chip_tx && !ccmp_rx_unicast && ccmp_tx_acked >= 5 && now_us() - ccmp_since > 20000000LL) {
    say("CCMP: nothing came back to us in the link's first 20 s, %u frames of ours acknowledged: the chip's encryption "
        "doubted, the host encrypts from now on (this boot; the chip still decrypts)", ccmp_tx_acked);
    ccmp_chip_tx = 0;
    ccmp_tx_doubted = 1;
  }
  ba_timeout();
  say_link();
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

  /* stages 2 and 3: a station (ath9k_init_softc's, ath_rx_init's,
     ath_tx_init's, ath9k_start's), a first scan; then what is asked, and
     the network in /etc/secrets/wifi.env joined, as iwmd does */
  init_channels();
  memset(hw.common.bssidmask, 0xff, sizeof hw.common.bssidmask);
  hw.opmode = NL80211_IFTYPE_STATION;
  hw.regulatory.power_limit = 2 * CHAN_MAX_POWER;   /* (ath9k_hw_set_txpowerlimit: mac80211's 20 dBm) */
  rx_filter = ATH9K_RX_FILTER_UCAST | ATH9K_RX_FILTER_BCAST | ATH9K_RX_FILTER_MCAST | ATH9K_RX_FILTER_BEACON |
              ATH9K_RX_FILTER_COMP_BAR;          /* (ath_calcrxfilter's, the channel HT) */
  say("stage 2: TX gain table %d, RX gain table %d (the EEPROM's txrxgain %02x); a passive scan of channels 1 to 13, %d ms each",
      ar9003_hw_get_tx_gain_idx(&hw), ar9003_hw_get_rx_gain_idx(&hw), hw.eeprom.ar9300_eep.baseEepHeader.txrxgain, DWELL_MS);
  read_env();                                   /* (the network to join, named in the first scan's lines) */
  r = ath_rx_edma_init(&hw);
  if (r == 0) r = scan(&hw);
  if (r == -1) {
    ath9k_hw_kill_interrupts(&hw);
    ath9k_hw_setpower(&hw, ATH9K_PM_FULL_SLEEP);
    say("stopped: stage 2 failed (the chip put to sleep; /var/hwinfo's ath.txt has its registers)");
    if (trace) fclose(trace);
    return 1;
  }
  start_services();
  read_env();
  if (!enabled) say("the Wi-Fi is off (" ENV_FILE "'s ENABLED=0; wifi on)");
  else if (env_ssid[0]) { say("%s: a network to join, a passphrase of %d characters", ENV_FILE, (int)strlen(env_pass)); want_join = 1; }
  else say("no network to join (wifi connect NAME PASSPHRASE)");
  for (;;) {                                    /* (the link's frames, what is asked, the joins) */
    struct timespec t;
    int busy = 0;
    if (lk.state != L_IDLE && hw.power_mode == ATH9K_PM_AWAKE) {
      busy = rx_poll(&hw) >= 32;               /* (the FIFO a quarter used: no sleep; else 1 ms, the CPU left to netd) */
      tx_poll(&hw);
      send_queued(&hw);
      watch_link(&hw);
    }
    do_asked(&hw);
    if (lk.lost && lk.state != L_IDLE) {        /* (dropped by the AP, its beacons lost: joined again soon) */
      leave(&hw, 0);
      lk.lost = 0;
      next_join = now_us() + 3000000LL;
    }
    if (want_join && enabled && lk.state == L_IDLE && now_us() >= next_join) {
      char err[128];
      if (join(&hw, env_ssid, env_pass, err, sizeof err) < 0) next_join = now_us() + 20000000LL;
    }
    pthread_mutex_lock(&qlock);                 /* (asleep till asked, or a frame to send: 1 ms at most joined; */
    if (op == OP_NONE && !busy && (!txq_eth.n || nin >= ATH_TXFIFO_DEPTH_)) {   /* not while frames come) */
      deadline(&t, lk.state != L_IDLE ? 1 : 20);
      pthread_cond_timedwait(&op_cond, &qlock, &t);
    }
    pthread_mutex_unlock(&qlock);
  }
  return 0;
}
