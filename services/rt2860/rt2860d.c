/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  Ported from OpenBSD's sys/dev/ic/rt2860.c (revision 1.104, 2024/09/20)
  and its rt2860reg.h (1.35), the ral(4) driver: its attachment, EEPROM
  and eFuse reads, 8051 microcode, MCU, BBP and RF access, the RT5390's
  and RT3290's channels, radio and baseband, rt2860_init and its rings;
  their names (rt2860_*, rt3090_*, rt5390_*) kept where the code is
  theirs. Its notice follows.

  Copyright (c) 2007-2010 Damien Bergamini <damien.bergamini@free.fr>

  Permission to use, copy, modify, and distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

  Cross-checked with Linux's drivers/net/wireless/ralink/rt2x00
  (rt2800lib.c, rt2800pci.c, rt2800mmio.c; GPL v2, Copyright (C)
  2004 - 2010 Ivo van Doorn, Gertjan van Wingerde, Felix Fietkau and the
  rt2x00 project): where OpenBSD's RT5390 path is its USB driver run(4)'s
  and Linux has the PCI card's (the RT5390's RF defaults, its R55 and
  R59 by revision, the frequency offset stepped in R17, AUX_CTRL before
  the microcode, the TX descriptor's WIV), Linux's values are taken,
  each marked "Linux:" below; the switch /home/user/rtobsd takes
  OpenBSD's instead. The firmware's CRC check and its version are
  rt2800lib.c's and rt2x00firmware.c's.
*/

/*
 * rt2860d: a PC's Ralink Wi-Fi, the RT5390 (1814:5390) first: the ASUS
 * X501U's (other units of it: the RT3290, 1814:3290, taken too,
 * untried); the RT5360, RT5362, RT5392 and the RT5390's other IDs as
 * Linux's rt2800pci lists them, untried. A soft MAC: an 8051 in the
 * chip runs Ralink's microcode (rt2860.bin, rt3290.bin: linux-firmware,
 * Ralink's licence; not MyNOS's, the stick's /usr/local/firmware/wifi),
 * the host programs the MAC, the baseband (BBP, through the MCU) and the
 * radio (RF) through BAR0's registers and moves frames through DMA
 * rings. Polled, as athd and ath5kd: no interrupt (INTx off, INT_MASK
 * empty).
 *
 * The stages of mynos-9a4o:
 *   1. the card on PCI (../wifi/wpci.c), its MAC/BBP version and
 *      revision (ASIC_VER_ID), its EEPROM or eFuse (the RF chip, the
 *      chains, the MAC address, the TX powers, the LNA gains and RSSI
 *      offsets, the LEDs), the microcode read, its CRC checked, loaded
 *      and the MCU ready; rt2860_init: the MAC's defaults, the BBP's, the
 *      RT5390's RF, the rings (one RX ring of 128, six TX rings of 64,
 *      the best effort one used), DMA on;
 *   2. a passive scan of channels 1 to 13, 200 ms each
 *      (rt5390_set_chan and rt2860_select_chan_group); the networks by
 *      channel, signal and security (../wifi/sta.c);
 *   3. legacy rates (1 to 54 Mb/s, the chip's TX_STAT_FIFO saying
 *      what was acknowledged), joining (sta.c: probe, open
 *      authentication, association, WPA2-PSK's 4-way handshake by
 *      ../wifi/wpa.c), CCMP on the host (../iwm/ccmp.c: no key in the
 *      chip, WCID 0xff for every frame), netd's frames over wifi/1;
 *   4. the link said each 10 s (sta.c's line, then this driver's: the
 *      rings, the MAC's counters, the status FIFO);
 *   5. (the second round's: the link up, 8.9 and 12.6 Mb/s down at
 *      legacy rates) 802.11n received: our HT Capabilities (MCS 0-7,
 *      20 MHz, the short GI) in the probe and association requests, so
 *      that the access point sends at HT rates; A-MSDUs taken apart,
 *      block ack sessions declined (no A-MPDU, no reordering: sta.c);
 *      what is sent stays legacy; the data received counted by PHY and
 *      MCS in the link's lines;
 *   6. (the third round's: HT without block acks ten times slower, the
 *      access point asking for a session each second) legacy again by
 *      default; HT a switch's: rtht with block acks declined, rtba with
 *      them accepted (the chip's block acks, as Linux's rt2800 leaves
 *      them to the hardware; sta.c's reordering window, as mac80211's);
 *      read at each join. The data's drops by why, the access point's
 *      retries and sequence gaps, the link's pauses (and those after a
 *      block ack request) in the link's lines;
 *   7. (rounds 15 and 16: rtba's A-MPDUs never block-acked, every frame
 *      plain data) the access point at WCID 33 as Linux has it; WMM's
 *      parameter element read (sta.c looked for its information element
 *      only, as athd did before its round 11), WMM's element in an HT
 *      association, QoS data sent on an HT link (the header padded to
 *      4 bytes in the TX buffer), no HT without WMM;
 *   8. (round 18: rtba at 12.6 Mb/s, the access point's MCS spread over
 *      1 to 7 at -45 dBm) the receiver's gain as Linux's rt2800 sets it:
 *      the EEPROM's LNA gain, BBP66 raised by 0x10 above -80 dBm each
 *      second (rt2800_link_tuner); rtnotune restores rounds 12-18's;
 *   9. (rounds 19 and 20: HT with block acks never slower than legacy in
 *      five runs, the access point at MCS 7 for 86-97% of its frames, all
 *      modes held at 15-17 Mb/s past the radio: mynos-thk3) HT with
 *      block acks the default; rtlegacy for a legacy station, rtht for
 *      HT with the sessions declined.
 * Each step logged ("rt2860d: "), and into /var/hwinfo/<processor>/
 * rt2860.txt with the EEPROM's words, the BBP's and RF's registers after
 * the reset. Neither other people's networks' names and addresses nor
 * the card's own address are logged (its maker's part only). Without
 * such a card it ends at once (no device).
 * Next: block acks (A-MPDUs, the chip's BA and a reordering window), HT
 * rates sent, the chip's keys (CCMP in the WCID table), power save, the
 * interrupt.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include "rt2860compat.h"
#include "rt2860reg.h"
#include "sta.h"
#include "wpci.h"

#define say sta_say
#define note sta_note
#define now_us sta_now_us

#define FW_DIR "/usr/local/firmware/wifi"

/* ---- the registers (OpenBSD's access macros, onto BAR0) ---- */

static struct wpci pc;
static unsigned reg_bad;

static uint32_t ral_read(uint32_t reg)
{
  if (reg + 4 > pc.size) { reg_bad++; return 0xffffffff; }
  return *(volatile uint32_t *)(pc.regs + reg);
}

static void ral_write(uint32_t reg, uint32_t val)
{
  if (reg + 4 > pc.size) { reg_bad++; return; }
  *(volatile uint32_t *)(pc.regs + reg) = val;
}

static void udelay(long us)
{
  long long end = now_us() + us;
  if (us >= 2000) { mynos_sleep((unsigned long)us); return; }
  while (now_us() < end) ;
}

#undef RAL_READ
#undef RAL_WRITE
#undef RAL_BARRIER_WRITE
#undef RAL_BARRIER_READ_WRITE
#undef RAL_WRITE_REGION_1
#undef RAL_SET_REGION_4
#undef RT2860_EEPROM_CTL
#define RAL_READ(sc, reg) ral_read(reg)
#define RAL_WRITE(sc, reg, val) ral_write(reg, val)
#define RAL_BARRIER_WRITE(sc) __sync_synchronize()
#define RAL_BARRIER_READ_WRITE(sc) __sync_synchronize()
#define DELAY(us) udelay(us)
#define RT2860_EEPROM_CTL(sc, val) do { \
    RAL_WRITE((sc), RT2860_PCI_EECTRL, (val)); \
    RAL_BARRIER_READ_WRITE((sc)); \
    DELAY(RT2860_EEPROM_DELAY); \
  } while (0)

/* bus_space_set_region_4: count words of val from offset */
static void RAL_SET_REGION_4(void * sc, uint32_t off, uint32_t val, int count)
{
  int i;
  (void)sc;
  for (i = 0; i < count; i++) ral_write(off + 4 * (uint32_t)i, val);
}

/* bus_space_write_region_1, as 32-bit writes (the microcode's 8 KB and
   the MAC's tables are word aligned) */
static void RAL_WRITE_REGION_1(void * sc, uint32_t off, const uint8_t * p, int count)
{
  int i;
  (void)sc;
  for (i = 0; i + 3 < count; i += 4)
    ral_write(off + (uint32_t)i, (uint32_t)p[i] | (uint32_t)p[i + 1] << 8 | (uint32_t)p[i + 2] << 16 | (uint32_t)p[i + 3] << 24);
  if (i < count) {
    uint32_t v = 0;
    int k;
    for (k = 0; i + k < count; k++) v |= (uint32_t)p[i + k] << (8 * k);
    ral_write(off + (uint32_t)i, v);
  }
}

/* ---- the chip (OpenBSD's softc, what rt2860d uses of it) ---- */

struct rt2860_softc {
  uint16_t mac_ver, mac_rev, rf_rev;
  uint8_t freq, rf24_20mhz, rf24_40mhz, patch_dac, rfswitch, ext_2ghz_lna, ext_5ghz_lna;
  uint8_t calib_2ghz, calib_5ghz, txmixgain_2ghz, ntxchains, nrxchains, leds;
  uint16_t led[3];
  struct { uint8_t reg, val; } bbp[8], rf[10];
  int8_t txpow1[54], txpow2[54];
  int8_t rssi_2ghz[3], rssi_5ghz[3];
  uint8_t lna[4];
  uint32_t txpow20mhz[5];
  uint16_t (*sc_srom_read)(struct rt2860_softc *, uint16_t);
  int sc_flags;
  uint8_t * ucode;
  size_t ucsize;
  uint8_t myaddr[6];
  /* MyNOS's */
  uint16_t eeprom_ver, country, ant, cfg;
  int bt_coexist, lna_eeprom, cur_chan;
  int mcu_fail, bbp_fail, rf_fail;
};
#define RT2860_PCIE (1 << 2)

static struct rt2860_softc softc;
static struct rt2860_softc * const sc = &softc;

/* the switches in /home/user (read at the start): rtobsd, OpenBSD's
   values where Linux's PCI ones are taken (the RT5390's RF defaults,
   R55/R59, the frequency offset by the MCU, WIV 0, no AUX_CTRL; a block
   ack session's WCID entry at the AID with one TID's bit) */
static int opt_obsd;
/* 802.11n, read at each join (wifi off and on: another try in the same
   boot): by default HT received with the access point's block ack
   sessions accepted (A-MPDUs, the chip's block acks, sta.c's reordering
   window: rounds 19 and 20, five runs never slower than legacy, the
   access point at MCS 7 nearly always); rtlegacy, a legacy station as
   the first rounds (no HT element: 1 to 54 Mb/s both ways); rtht, HT
   with the sessions declined (round 13's: the access point loses frames
   and pauses, ten times slower); rtba, the default's, still taken */
static int opt_legacy, opt_ht, opt_ba;
/* rtnotune: the receiver's gain as rounds 12 to 18 had it (OpenBSD's: the
   LNA gain taken as 10, BBP66 fixed); without it, Linux's rt2800 way:
   the EEPROM's LNA gain, BBP66 raised by 0x10 while the signal is better
   than -80 dBm (rt2800_link_tuner) */
static int opt_notune;
static uint8_t lna_obsd;                       /* OpenBSD's LNA gain, rtnotune's */
/* the block ack session's WCID entry (ba below): its TIDs, its WCID (0: none) */
static uint32_t ba_mask;
static int ba_wcid;

static int switch_on(const char * name)
{
  char path[64];
  FILE * f;
  snprintf(path, sizeof path, "/home/user/%s", name);
  if (!(f = fopen(path, "r"))) return 0;
  fclose(f);
  return 1;
}

static const struct {
  uint32_t reg;
  uint32_t val;
} rt2860_def_mac[] = {
  RT2860_DEF_MAC
};

static const struct {
  uint8_t reg;
  uint8_t val;
} rt3290_def_bbp[] = {
  RT3290_DEF_BBP
}, rt5390_def_bbp[] = {
  RT5390_DEF_BBP
};

static const struct rfprog {
  uint8_t chan;
  uint32_t r1, r2, r3, r4;
} rt2860_rf2850[] = {
  RT2860_RF2850
};

static const struct {
  uint8_t n, r, k;
} rt3090_freqs[] = {
  RT3070_RF3052
};

static const struct {
  uint8_t reg;
  uint8_t val;
} rt3290_def_rf[] = {
  RT3290_DEF_RF
}, rt5390_def_rf[] = {
  RT5390_DEF_RF
}, rt5392_def_rf[] = {
  RT5392_DEF_RF
};

/* (Linux's rt2800.h: the RT5390's F revision and the BT combo's) */
#define REV_RT5390F 0x0502
#define RT3090_AUX_CTRL_WAKE_PCIE_EN (1 << 1)
#define RT3090_AUX_CTRL_FORCE_PCIE_CLK (1 << 10)

/* ---- EEPROM and eFuse ---- */

/* Read 16-bit from eFUSE ROM (>=RT3071 only.) */
static uint16_t
rt3090_efuse_read_2(struct rt2860_softc *sc, uint16_t addr)
{
  uint32_t tmp;
  uint16_t reg;
  int ntries;

  (void)sc;
  addr *= 2;
  /*-
   * Read one 16-byte block into registers EFUSE_DATA[0-3]:
   * DATA0: F E D C
   * DATA1: B A 9 8
   * DATA2: 7 6 5 4
   * DATA3: 3 2 1 0
   */
  tmp = RAL_READ(sc, RT3070_EFUSE_CTRL);
  tmp &= ~(RT3070_EFSROM_MODE_MASK | RT3070_EFSROM_AIN_MASK);
  tmp |= (uint32_t)(addr & ~0xf) << RT3070_EFSROM_AIN_SHIFT | RT3070_EFSROM_KICK;
  RAL_WRITE(sc, RT3070_EFUSE_CTRL, tmp);
  for (ntries = 0; ntries < 500; ntries++) {
    tmp = RAL_READ(sc, RT3070_EFUSE_CTRL);
    if (!(tmp & RT3070_EFSROM_KICK))
      break;
    DELAY(2);
  }
  if (ntries == 500)
    return 0xffff;

  if ((tmp & RT3070_EFUSE_AOUT_MASK) == RT3070_EFUSE_AOUT_MASK)
    return 0xffff;	/* address not found */

  /* determine to which 32-bit register our 16-bit word belongs */
  reg = (uint16_t)(RT3070_EFUSE_DATA3 - (addr & 0xc));
  tmp = RAL_READ(sc, reg);

  return (addr & 2) ? (uint16_t)(tmp >> 16) : (uint16_t)(tmp & 0xffff);
}

/* Read 16 bits from eFUSE ROM (RT3290 only) */
static uint16_t
rt3290_efuse_read_2(struct rt2860_softc *sc, uint16_t addr)
{
  uint32_t tmp;
  uint16_t reg;
  int ntries;

  (void)sc;
  addr *= 2;
  /*-
   * Read one 16-byte block into registers EFUSE_DATA[0-3]:
   * DATA3: 3 2 1 0
   * DATA2: 7 6 5 4
   * DATA1: B A 9 8
   * DATA0: F E D C
   */
  tmp = RAL_READ(sc, RT3290_EFUSE_CTRL);
  tmp &= ~(RT3070_EFSROM_MODE_MASK | RT3070_EFSROM_AIN_MASK);
  tmp |= (uint32_t)(addr & ~0xf) << RT3070_EFSROM_AIN_SHIFT | RT3070_EFSROM_KICK;
  RAL_WRITE(sc, RT3290_EFUSE_CTRL, tmp);
  for (ntries = 0; ntries < 500; ntries++) {
    tmp = RAL_READ(sc, RT3290_EFUSE_CTRL);
    if (!(tmp & RT3070_EFSROM_KICK))
      break;
    DELAY(2);
  }
  if (ntries == 500)
    return 0xffff;

  if ((tmp & RT3070_EFUSE_AOUT_MASK) == RT3070_EFUSE_AOUT_MASK)
    return 0xffff;	/* address not found */

  /* determine to which 32-bit register our 16-bit word belongs */
  reg = (uint16_t)(RT3290_EFUSE_DATA3 + (addr & 0xc));
  tmp = RAL_READ(sc, reg);

  return (addr & 2) ? (uint16_t)(tmp >> 16) : (uint16_t)(tmp & 0xffff);
}

/*
 * Read 16 bits at address 'addr' from the serial EEPROM (either 93C46,
 * 93C66 or 93C86).
 */
static uint16_t
rt2860_eeprom_read_2(struct rt2860_softc *sc, uint16_t addr)
{
  uint32_t tmp;
  uint16_t val;
  int n;

  (void)sc;
  /* clock C once before the first command */
  RT2860_EEPROM_CTL(sc, 0);

  RT2860_EEPROM_CTL(sc, RT2860_S);
  RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_C);
  RT2860_EEPROM_CTL(sc, RT2860_S);

  /* write start bit (1) */
  RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_D);
  RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_D | RT2860_C);

  /* write READ opcode (10) */
  RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_D);
  RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_D | RT2860_C);
  RT2860_EEPROM_CTL(sc, RT2860_S);
  RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_C);

  /* write address (A5-A0 or A7-A0) */
  n = ((RAL_READ(sc, RT2860_PCI_EECTRL) & 0x30) == 0) ? 5 : 7;
  for (; n >= 0; n--) {
    RT2860_EEPROM_CTL(sc, RT2860_S |
        (((addr >> n) & 1) << RT2860_SHIFT_D));
    RT2860_EEPROM_CTL(sc, RT2860_S |
        (((addr >> n) & 1) << RT2860_SHIFT_D) | RT2860_C);
  }

  RT2860_EEPROM_CTL(sc, RT2860_S);

  /* read data Q15-Q0 */
  val = 0;
  for (n = 15; n >= 0; n--) {
    RT2860_EEPROM_CTL(sc, RT2860_S | RT2860_C);
    tmp = RAL_READ(sc, RT2860_PCI_EECTRL);
    val |= (uint16_t)(((tmp & RT2860_Q) >> RT2860_SHIFT_Q) << n);
    RT2860_EEPROM_CTL(sc, RT2860_S);
  }

  RT2860_EEPROM_CTL(sc, 0);

  /* clear Chip Select and clock C */
  RT2860_EEPROM_CTL(sc, RT2860_S);
  RT2860_EEPROM_CTL(sc, 0);
  RT2860_EEPROM_CTL(sc, RT2860_C);

  return val;
}

static uint16_t
rt2860_srom_read(struct rt2860_softc *sc, uint8_t addr)
{
  /* either eFUSE ROM or EEPROM */
  return sc->sc_srom_read(sc, addr);
}

/* ---- the MCU, the BBP, the RF ---- */

/*
 * Send a command to the 8051 microcontroller unit.
 */
static int
rt2860_mcu_cmd(struct rt2860_softc *sc, uint8_t cmd, uint16_t arg, int wait)
{
  int slot, ntries;
  uint32_t tmp;
  uint8_t cid;

  for (ntries = 0; ntries < 100; ntries++) {
    if (!(RAL_READ(sc, RT2860_H2M_MAILBOX) & RT2860_H2M_BUSY))
      break;
    DELAY(2);
  }
  if (ntries == 100) {
    if (sc->mcu_fail++ < 5) note("MCU: the mailbox busy (command %02x)", cmd);
    return -1;
  }

  cid = wait ? cmd : RT2860_TOKEN_NO_INTR;
  RAL_WRITE(sc, RT2860_H2M_MAILBOX, RT2860_H2M_BUSY | (uint32_t)cid << 16 | arg);
  RAL_BARRIER_WRITE(sc);
  RAL_WRITE(sc, RT2860_HOST_CMD, cmd);

  if (!wait)
    return 0;
  /* wait for the command to complete */
  for (ntries = 0; ntries < 200; ntries++) {
    tmp = RAL_READ(sc, RT2860_H2M_MAILBOX_CID);
    /* find the command slot */
    for (slot = 0; slot < 4; slot++, tmp >>= 8)
      if ((tmp & 0xff) == cid)
        break;
    if (slot < 4)
      break;
    DELAY(100);
  }
  if (ntries == 200) {
    /* clear command and status */
    RAL_WRITE(sc, RT2860_H2M_MAILBOX_STATUS, 0xffffffff);
    RAL_WRITE(sc, RT2860_H2M_MAILBOX_CID, 0xffffffff);
    return -2;
  }
  /* get command status (1 means success) */
  tmp = RAL_READ(sc, RT2860_H2M_MAILBOX_STATUS);
  tmp = (tmp >> (slot * 8)) & 0xff;
  /* clear command and status */
  RAL_WRITE(sc, RT2860_H2M_MAILBOX_STATUS, 0xffffffff);
  RAL_WRITE(sc, RT2860_H2M_MAILBOX_CID, 0xffffffff);
  return (tmp == 1) ? 0 : -3;
}

/*
 * Write to one of the BBP registers through the MCU.
 */
static void
rt2860_mcu_bbp_write(struct rt2860_softc *sc, uint8_t reg, uint8_t val)
{
  int ntries;

  for (ntries = 0; ntries < 100; ntries++) {
    if (!(RAL_READ(sc, RT2860_H2M_BBPAGENT) & RT2860_BBP_CSR_KICK))
      break;
    DELAY(1);
  }
  if (ntries == 100) {
    if (sc->bbp_fail++ < 5) say("could not write to BBP %u through MCU (H2M_BBPAGENT %08x)", reg, RAL_READ(sc, RT2860_H2M_BBPAGENT));
    return;
  }

  RAL_WRITE(sc, RT2860_H2M_BBPAGENT, RT2860_BBP_RW_PARALLEL |
      RT2860_BBP_CSR_KICK | (uint32_t)reg << 8 | val);
  RAL_BARRIER_WRITE(sc);

  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_BBP, 0, 0);
  DELAY(1000);
}

static uint8_t
rt2860_mcu_bbp_read(struct rt2860_softc *sc, uint8_t reg)
{
  uint32_t val;
  int ntries;

  for (ntries = 0; ntries < 100; ntries++) {
    if (!(RAL_READ(sc, RT2860_H2M_BBPAGENT) & RT2860_BBP_CSR_KICK))
      break;
    DELAY(1);
  }
  if (ntries == 100) {
    if (sc->bbp_fail++ < 5) say("could not read from BBP %u through MCU", reg);
    return 0;
  }

  RAL_WRITE(sc, RT2860_H2M_BBPAGENT, RT2860_BBP_RW_PARALLEL |
      RT2860_BBP_CSR_KICK | RT2860_BBP_CSR_READ | (uint32_t)reg << 8);
  RAL_BARRIER_WRITE(sc);

  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_BBP, 0, 0);
  DELAY(1000);

  for (ntries = 0; ntries < 100; ntries++) {
    val = RAL_READ(sc, RT2860_H2M_BBPAGENT);
    if (!(val & RT2860_BBP_CSR_KICK))
      return (uint8_t)(val & 0xff);
    DELAY(1);
  }
  if (sc->bbp_fail++ < 5) say("could not read from BBP %u through MCU (no answer)", reg);

  return 0;
}

static uint8_t
rt3090_rf_read(struct rt2860_softc *sc, uint8_t reg)
{
  uint32_t tmp;
  int ntries;

  for (ntries = 0; ntries < 100; ntries++) {
    if (!(RAL_READ(sc, RT3070_RF_CSR_CFG) & RT3070_RF_KICK))
      break;
    DELAY(1);
  }
  if (ntries == 100) {
    if (sc->rf_fail++ < 5) say("could not read RF register %u", reg);
    return 0xff;
  }
  tmp = RT3070_RF_KICK | (uint32_t)reg << 8;
  RAL_WRITE(sc, RT3070_RF_CSR_CFG, tmp);

  for (ntries = 0; ntries < 100; ntries++) {
    tmp = RAL_READ(sc, RT3070_RF_CSR_CFG);
    if (!(tmp & RT3070_RF_KICK))
      break;
    DELAY(1);
  }
  if (ntries == 100) {
    if (sc->rf_fail++ < 5) say("could not read RF register %u (no answer)", reg);
    return 0xff;
  }
  return (uint8_t)(tmp & 0xff);
}

static void
rt3090_rf_write(struct rt2860_softc *sc, uint8_t reg, uint8_t val)
{
  uint32_t tmp;
  int ntries;

  for (ntries = 0; ntries < 10; ntries++) {
    if (!(RAL_READ(sc, RT3070_RF_CSR_CFG) & RT3070_RF_KICK))
      break;
    DELAY(10);
  }
  if (ntries == 10) {
    if (sc->rf_fail++ < 5) say("could not write to RF register %u", reg);
    return;
  }

  tmp = RT3070_RF_WRITE | RT3070_RF_KICK | (uint32_t)reg << 8 | val;
  RAL_WRITE(sc, RT3070_RF_CSR_CFG, tmp);
}

static void
rt2860_enable_mrr(struct rt2860_softc *sc)
{
#define CCK(mcs)	(mcs)
#define OFDM(mcs)	(1 << 3 | (mcs))
  RAL_WRITE(sc, RT2860_LG_FBK_CFG0,
      (uint32_t)OFDM(6) << 28 |	/* 54->48 */
      OFDM(5) << 24 |	/* 48->36 */
      OFDM(4) << 20 |	/* 36->24 */
      OFDM(3) << 16 |	/* 24->18 */
      OFDM(2) << 12 |	/* 18->12 */
      OFDM(1) <<  8 |	/* 12-> 9 */
      OFDM(0) <<  4 |	/*  9-> 6 */
      OFDM(0));		/*  6-> 6 */

  RAL_WRITE(sc, RT2860_LG_FBK_CFG1,
      CCK(2) << 12 |	/* 11->5.5 */
      CCK(1) <<  8 |	/* 5.5-> 2 */
      CCK(0) <<  4 |	/*   2-> 1 */
      CCK(0));		/*   1-> 1 */
#undef OFDM
#undef CCK
}

/* (11g's basic rates; the preamble long: rt2860_set_txpreamble without
   IEEE80211_F_SHPREAMBLE) */
static void
rt2860_set_basicrates(struct rt2860_softc *sc)
{
  uint32_t tmp;
  RAL_WRITE(sc, RT2860_LEGACY_BASIC_RATE, 0x15f);
  tmp = RAL_READ(sc, RT2860_AUTO_RSP_CFG);
  tmp &= ~RT2860_CCK_SHORT_EN;
  RAL_WRITE(sc, RT2860_AUTO_RSP_CFG, tmp);
}

static void
rt2860_select_chan_group(struct rt2860_softc *sc, int group)
{
  uint32_t tmp;
  uint8_t agc;

  /* Wait for BBP to settle */
  DELAY(1000);

  rt2860_mcu_bbp_write(sc, 62, (uint8_t)(0x37 - sc->lna[group]));
  rt2860_mcu_bbp_write(sc, 63, (uint8_t)(0x37 - sc->lna[group]));
  rt2860_mcu_bbp_write(sc, 64, (uint8_t)(0x37 - sc->lna[group]));
  rt2860_mcu_bbp_write(sc, 86, 0x00);

  if (group == 0) {
    if (sc->ext_2ghz_lna) {
      rt2860_mcu_bbp_write(sc, 82, 0x62);
      rt2860_mcu_bbp_write(sc, 75, 0x46);
    } else {
      rt2860_mcu_bbp_write(sc, 82, 0x84);
      rt2860_mcu_bbp_write(sc, 75, 0x50);
    }
  }

  tmp = RAL_READ(sc, RT2860_TX_BAND_CFG);
  tmp &= ~(RT2860_5G_BAND_SEL_N | RT2860_5G_BAND_SEL_P);
  tmp |= (group == 0) ? RT2860_5G_BAND_SEL_N : RT2860_5G_BAND_SEL_P;
  RAL_WRITE(sc, RT2860_TX_BAND_CFG, tmp);

  /* enable appropriate Power Amplifiers and Low Noise Amplifiers */
  tmp = RT2860_RFTR_EN | RT2860_TRSW_EN | RT2860_LNA_PE0_EN;
  if (sc->nrxchains > 1)
    tmp |= RT2860_LNA_PE1_EN;
  /* 2GHz */
  tmp |= RT2860_PA_PE_G0_EN;
  if (sc->ntxchains > 1)
    tmp |= RT2860_PA_PE_G1_EN;
  RAL_WRITE(sc, RT2860_TX_PIN_CFG, tmp);

  /* set initial AGC value */
  if (sc->mac_ver >= 0x3071)
    agc = (uint8_t)(0x1c + sc->lna[0] * 2);
  else
    agc = (uint8_t)(0x2e + sc->lna[0]);
  rt2860_mcu_bbp_write(sc, 66, agc);

  DELAY(1000);
}

/* Linux's rt2800_freq_cal_mode1 for a PCI card: the EEPROM's frequency
   offset into R17, a step at a time (OpenBSD's: the MCU's command 0x74,
   run(4)'s USB way, with rtobsd) */
static void
rt5390_freq_offset(struct rt2860_softc *sc)
{
  uint8_t rf = rt3090_rf_read(sc, 17), want = sc->freq & 0x7f, cur = rf & 0x7f;
  if (want > 0x5f) want = 0x5f;                 /* (FREQ_OFFSET_BOUND) */
  if (cur == want) return;
  if (opt_obsd) {
    uint8_t to = (uint8_t)((rf & ~0x7f) | want);
    rt2860_mcu_cmd(sc, 0x74, (uint16_t)(rf << 8 | to), 0);
    return;
  }
  while (cur != want) {
    cur = (uint8_t)(cur < want ? cur + 1 : cur - 1);
    rt3090_rf_write(sc, 17, (uint8_t)((rf & ~0x7f) | cur));
    DELAY(1000);
  }
}

/* Linux's rt2800_config_channel_rf53xx's R55 and R59 for channel chan
   (1 to 14) of an RT5390: by revision (the F's and later) and whether
   it is a Bluetooth combo (EEPROM NIC_CONF1's BT_COEXIST) */
static void
rt5390_r55_r59(struct rt2860_softc *sc, unsigned chan)
{
  static const uint8_t r55_bt_rev[] = { 0x83, 0x83, 0x83, 0x73, 0x73, 0x63, 0x53, 0x53, 0x53, 0x43, 0x43, 0x43, 0x43, 0x43 };
  static const uint8_t r59_bt_rev[] = { 0x0e, 0x0e, 0x0e, 0x0e, 0x0e, 0x0b, 0x0a, 0x09, 0x07, 0x07, 0x07, 0x07, 0x07, 0x07 };
  static const uint8_t r59_bt[] = { 0x8b, 0x8b, 0x8b, 0x8b, 0x8b, 0x8b, 0x8b, 0x8a, 0x89, 0x88, 0x88, 0x86, 0x85, 0x84 };
  static const uint8_t r55_nonbt_rev[] = { 0x23, 0x23, 0x23, 0x23, 0x13, 0x13, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03, 0x03 };
  static const uint8_t r59_nonbt_rev[] = { 0x07, 0x07, 0x07, 0x07, 0x07, 0x07, 0x07, 0x07, 0x07, 0x07, 0x06, 0x05, 0x04, 0x04 };
  static const uint8_t r59_non_bt[] = { 0x8f, 0x8f, 0x8f, 0x8f, 0x8f, 0x8f, 0x8f, 0x8d, 0x8a, 0x88, 0x88, 0x87, 0x87, 0x86 };
  int idx = (int)chan - 1, revf = sc->mac_rev >= REV_RT5390F;
  if (sc->bt_coexist) {
    if (revf) {
      rt3090_rf_write(sc, 55, r55_bt_rev[idx]);
      rt3090_rf_write(sc, 59, r59_bt_rev[idx]);
    } else
      rt3090_rf_write(sc, 59, r59_bt[idx]);
  } else {
    if (revf) {
      rt3090_rf_write(sc, 55, r55_nonbt_rev[idx]);
      rt3090_rf_write(sc, 59, r59_nonbt_rev[idx]);
    } else
      rt3090_rf_write(sc, 59, r59_non_bt[idx]);
  }
}

static void
rt5390_set_chan(struct rt2860_softc *sc, unsigned chan)
{
  uint8_t h20mhz, rf;
  int8_t txpow1, txpow2;
  int i;

  /* find the settings for this channel (we know it exists) */
  for (i = 0; rt2860_rf2850[i].chan != chan; i++)
    ;

  /* use Tx power values from EEPROM */
  txpow1 = sc->txpow1[i];
  txpow2 = sc->txpow2[i];

  rt3090_rf_write(sc, 8, rt3090_freqs[i].n);
  rt3090_rf_write(sc, 9, rt3090_freqs[i].k & 0x0f);
  rf = rt3090_rf_read(sc, 11);
  rf = (rf & ~0x03) | (rt3090_freqs[i].r & 0x03);
  rt3090_rf_write(sc, 11, rf);

  rf = rt3090_rf_read(sc, 49);
  rf = (uint8_t)((rf & ~0x3f) | (txpow1 & 0x3f));
  /* the valid range of the RF R49 is 0x00~0x27 */
  if ((rf & 0x3f) > 0x27)
    rf = (rf & ~0x3f) | 0x27;
  rt3090_rf_write(sc, 49, rf);
  if (sc->mac_ver == 0x5392) {
    rf = rt3090_rf_read(sc, 50);
    rf = (uint8_t)((rf & ~0x3f) | (txpow2 & 0x3f));
    /* the valid range of the RF R50 is 0x00~0x27 */
    if ((rf & 0x3f) > 0x27)
      rf = (rf & ~0x3f) | 0x27;
    rt3090_rf_write(sc, 50, rf);
  }

  rf = rt3090_rf_read(sc, 1);
  rf |= RT3070_RF_BLOCK | RT3070_PLL_PD | RT3070_RX0_PD | RT3070_TX0_PD;
  if (sc->mac_ver == 0x5392)
    rf |= RT3070_RX1_PD | RT3070_TX1_PD;
  rt3090_rf_write(sc, 1, rf);

  rf = rt3090_rf_read(sc, 2);
  rt3090_rf_write(sc, 2, rf | RT3593_RESCAL);
  DELAY(1000);
  rt3090_rf_write(sc, 2, rf & ~RT3593_RESCAL);

  rt5390_freq_offset(sc);

  if (sc->mac_ver == 0x5390 || sc->mac_ver == 0x5392) {
    if (!opt_obsd)                              /* Linux: by revision and Bluetooth */
      rt5390_r55_r59(sc, chan);
    else if (sc->mac_ver == 0x5390) {
      if (chan <= 4)
        rf = 0x73;
      else if (chan >= 5 && chan <= 6)
        rf = 0x63;
      else if (chan >= 7 && chan <= 10)
        rf = 0x53;
      else
        rf = 43;
      rt3090_rf_write(sc, 55, rf);

      if (chan == 1)
        rf = 0x0c;
      else if (chan == 2)
        rf = 0x0b;
      else if (chan == 3)
        rf = 0x0a;
      else if (chan >= 4 && chan <= 6)
        rf = 0x09;
      else if (chan >= 7 && chan <= 12)
        rf = 0x08;
      else if (chan == 13)
        rf = 0x07;
      else
        rf = 0x06;
      rt3090_rf_write(sc, 59, rf);
    }
  } else if (sc->mac_ver == 0x3290) {
    if (chan == 6)
      rt2860_mcu_bbp_write(sc, 68, 0x0c);
    else
      rt2860_mcu_bbp_write(sc, 68, 0x0b);

    if (chan >= 1 && chan < 6)
      rf = 0x0f;
    else if (chan >= 7 && chan <= 11)
      rf = 0x0e;
    else
      rf = 0x0d;
    rt3090_rf_write(sc, 59, rf);
  }

  /* Tx/Rx h20M */
  h20mhz = (sc->rf24_20mhz & 0x20) >> 5;
  rf = rt3090_rf_read(sc, 30);
  rf = (uint8_t)((rf & ~0x06) | (h20mhz << 1) | (h20mhz << 2));
  rt3090_rf_write(sc, 30, rf);

  /* Rx BB filter VCM */
  rf = rt3090_rf_read(sc, 30);
  rf = (rf & ~0x18) | 0x10;
  rt3090_rf_write(sc, 30, rf);

  /* Initiate VCO calibration. */
  rf = rt3090_rf_read(sc, 3);
  rf |= RT3593_VCOCAL;
  rt3090_rf_write(sc, 3, rf);
}

static void
rt3090_set_rx_antenna(struct rt2860_softc *sc, int aux)
{
  uint32_t tmp;
  if (aux) {
    if (sc->mac_ver == 0x5390) {
      rt2860_mcu_bbp_write(sc, 152,
          rt2860_mcu_bbp_read(sc, 152) & ~0x80);
    } else {
      tmp = RAL_READ(sc, RT2860_PCI_EECTRL);
      RAL_WRITE(sc, RT2860_PCI_EECTRL,
          tmp & ~RT2860_C);
      tmp = RAL_READ(sc, RT2860_GPIO_CTRL);
      RAL_WRITE(sc, RT2860_GPIO_CTRL,
          (tmp & ~0x0808) | 0x08);
    }
  } else {
    if (sc->mac_ver == 0x5390) {
      rt2860_mcu_bbp_write(sc, 152,
          rt2860_mcu_bbp_read(sc, 152) | 0x80);
    } else {
      tmp = RAL_READ(sc, RT2860_PCI_EECTRL);
      RAL_WRITE(sc, RT2860_PCI_EECTRL,
          tmp | RT2860_C);
      tmp = RAL_READ(sc, RT2860_GPIO_CTRL);
      RAL_WRITE(sc, RT2860_GPIO_CTRL,
          tmp & ~0x0808);
    }
  }
}

static void
rt5390_rf_init(struct rt2860_softc *sc)
{
  uint8_t rf, bbp;
  int i;

  rf = rt3090_rf_read(sc, 2);
  /* Toggle RF R2 bit 7. */
  rt3090_rf_write(sc, 2, rf | RT3593_RESCAL);
  DELAY(1000);
  rt3090_rf_write(sc, 2, rf & ~RT3593_RESCAL);

  /* Initialize RF registers to default value. */
  if (sc->mac_ver == 0x5392) {
    for (i = 0; i < nitems(rt5392_def_rf); i++) {
      rt3090_rf_write(sc, rt5392_def_rf[i].reg,
          rt5392_def_rf[i].val);
    }
  } else if (sc->mac_ver == 0x3290) {
    for (i = 0; i < nitems(rt3290_def_rf); i++) {
      rt3090_rf_write(sc, rt3290_def_rf[i].reg,
          rt3290_def_rf[i].val);
    }
  } else {
    for (i = 0; i < nitems(rt5390_def_rf); i++) {
      rt3090_rf_write(sc, rt5390_def_rf[i].reg,
          rt5390_def_rf[i].val);
    }
    /* Linux: rt2800_init_rfcsr_5390's values for a PCI card where
       OpenBSD's table (run(4)'s, a USB stick's) differs, and its F
       revision's */
    if (sc->mac_ver == 0x5390 && !opt_obsd) {
      int revf = sc->mac_rev >= REV_RT5390F;
      rt3090_rf_write(sc, 6, revf ? 0xe0 : 0xa0);
      rt3090_rf_write(sc, 46, revf ? 0x73 : 0x7b);
      rt3090_rf_write(sc, 53, revf ? 0x00 : 0x84);
      rt3090_rf_write(sc, 56, revf ? 0x42 : 0x22);
      rt3090_rf_write(sc, 61, revf ? 0xd5 : 0xb5);
    }
  }

  sc->rf24_20mhz = 0x1f;
  sc->rf24_40mhz = 0x2f;

  if (sc->mac_rev < 0x0211)
    rt3090_rf_write(sc, 27, 0x03);

  /* Set led open drain enable. */
  RAL_WRITE(sc, RT3070_OPT_14, RAL_READ(sc, RT3070_OPT_14) | 1);

  RAL_WRITE(sc, RT2860_TX_SW_CFG1, 0);
  RAL_WRITE(sc, RT2860_TX_SW_CFG2, 0);

  if (sc->mac_ver == 0x3290 ||
      sc->mac_ver == 0x5390)
    rt3090_set_rx_antenna(sc, 0);

  /* Patch RSSI inaccurate issue. */
  rt2860_mcu_bbp_write(sc, 79, 0x13);
  rt2860_mcu_bbp_write(sc, 80, 0x05);
  rt2860_mcu_bbp_write(sc, 81, 0x33);

  /* Enable DC filter. */
  if (sc->mac_rev >= 0x0211 ||
      sc->mac_ver == 0x3290)
    rt2860_mcu_bbp_write(sc, 103, 0xc0);

  bbp = rt2860_mcu_bbp_read(sc, 138);
  if (sc->ntxchains == 1)
    bbp |= 0x20;    /* Turn off DAC1. */
  if (sc->nrxchains == 1)
    bbp &= ~0x02;   /* Turn off ADC1. */
  rt2860_mcu_bbp_write(sc, 138, bbp);

  /* Enable RX LO1 and LO2. */
  rt3090_rf_write(sc, 38, rt3090_rf_read(sc, 38) & ~RT5390_RX_LO1);
  rt3090_rf_write(sc, 39, rt3090_rf_read(sc, 39) & ~RT5390_RX_LO2);

  /* Avoid data lost and CRC error. */
  rt2860_mcu_bbp_write(sc, 4,
      rt2860_mcu_bbp_read(sc, 4) | RT5390_MAC_IF_CTRL);

  rf = rt3090_rf_read(sc, 30);
  rf = (rf & ~0x18) | 0x10;
  rt3090_rf_write(sc, 30, rf);

  /* Disable hardware antenna diversity. */
  if (sc->mac_ver == 0x5390)
    rt2860_mcu_bbp_write(sc, 154, 0);
}

static void
rt5390_rf_wakeup(struct rt2860_softc *sc)
{
  uint32_t tmp;
  uint8_t rf;

  rf = rt3090_rf_read(sc, 1);
  rf |= RT3070_RF_BLOCK | RT3070_PLL_PD | RT3070_RX0_PD |
      RT3070_TX0_PD;
  if (sc->mac_ver == 0x5392)
    rf |= RT3070_RX1_PD | RT3070_TX1_PD;
  rt3090_rf_write(sc, 1, rf);

  rf = rt3090_rf_read(sc, 6);
  rf |= RT3593_VCO_IC | RT3593_VCOCAL;
  if (sc->mac_ver == 0x5390)
    rf &= ~RT3593_VCO_IC;
  rt3090_rf_write(sc, 6, rf);

  rt3090_rf_write(sc, 2, rt3090_rf_read(sc, 2) | RT3593_RESCAL);

  rf = rt3090_rf_read(sc, 22);
  rf = (rf & ~0xe0) | 0x20;
  rt3090_rf_write(sc, 22, rf);

  rt3090_rf_write(sc, 42, rt3090_rf_read(sc, 42) | RT5390_RX_CTB);
  rt3090_rf_write(sc, 20, rt3090_rf_read(sc, 20) & ~0x77);
  rt3090_rf_write(sc, 3, rt3090_rf_read(sc, 3) | RT3593_VCOCAL);

  if (sc->patch_dac && sc->mac_rev < 0x0211) {
    tmp = RAL_READ(sc, RT3070_LDO_CFG0);
    tmp = (tmp & ~0x1f000000) | 0x0d000000;
    RAL_WRITE(sc, RT3070_LDO_CFG0, tmp);
  }
}

static void
rt3090_rf_setup(struct rt2860_softc *sc)
{
  uint8_t bbp;
  int i;

  if (sc->mac_rev >= 0x0211) {
    /* enable DC filter */
    rt2860_mcu_bbp_write(sc, 103, 0xc0);

    /* improve power consumption */
    bbp = rt2860_mcu_bbp_read(sc, 31);
    rt2860_mcu_bbp_write(sc, 31, bbp & ~0x03);
  }

  RAL_WRITE(sc, RT2860_TX_SW_CFG1, 0);
  if (sc->mac_rev < 0x0211) {
    RAL_WRITE(sc, RT2860_TX_SW_CFG2,
        sc->patch_dac ? 0x2c : 0x0f);
  } else
    RAL_WRITE(sc, RT2860_TX_SW_CFG2, 0);

  /* initialize RF registers from ROM */
  if (sc->mac_ver < 0x5390) {
    for (i = 0; i < 10; i++) {
      if (sc->rf[i].reg == 0 || sc->rf[i].reg == 0xff)
        continue;
      rt3090_rf_write(sc, sc->rf[i].reg, sc->rf[i].val);
    }
  }
}

static void
rt2860_set_leds(struct rt2860_softc *sc, uint16_t which)
{
  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_LEDS,
      (uint16_t)(which | (sc->leds & 0x7f)), 0);
}

static void
rt2860_set_bssid(struct rt2860_softc *sc, const uint8_t *bssid)
{
  RAL_WRITE(sc, RT2860_MAC_BSSID_DW0,
      (uint32_t)bssid[0] | (uint32_t)bssid[1] << 8 | (uint32_t)bssid[2] << 16 | (uint32_t)bssid[3] << 24);
  RAL_WRITE(sc, RT2860_MAC_BSSID_DW1,
      (uint32_t)bssid[4] | (uint32_t)bssid[5] << 8);
}

static void
rt2860_set_macaddr(struct rt2860_softc *sc, const uint8_t *addr)
{
  RAL_WRITE(sc, RT2860_MAC_ADDR_DW0,
      (uint32_t)addr[0] | (uint32_t)addr[1] << 8 | (uint32_t)addr[2] << 16 | (uint32_t)addr[3] << 24);
  RAL_WRITE(sc, RT2860_MAC_ADDR_DW1,
      (uint32_t)addr[4] | (uint32_t)addr[5] << 8 | 0xffu << 16);
}

static void
rt2860_updateprot(struct rt2860_softc *sc)
{
  uint32_t tmp;

  tmp = RT2860_RTSTH_EN | RT2860_PROT_NAV_SHORT | RT2860_TXOP_ALLOW_ALL;
  /* setup protection frame rate (MCS code) */
  tmp |= rt2860_rates[RT2860_RIDX_CCK11].mcs;

  /* CCK frames don't require protection */
  RAL_WRITE(sc, RT2860_CCK_PROT_CFG, tmp);
  RAL_WRITE(sc, RT2860_OFDM_PROT_CFG, tmp);
}

static const char *
rt2860_get_rf(uint16_t rev)
{
  switch (rev) {
  case RT2860_RF_2820:	return "RT2820";
  case RT2860_RF_2850:	return "RT2850";
  case RT2860_RF_2720:	return "RT2720";
  case RT2860_RF_2750:	return "RT2750";
  case RT3070_RF_3020:	return "RT3020";
  case RT3070_RF_2020:	return "RT2020";
  case RT3070_RF_3021:	return "RT3021";
  case RT3070_RF_3022:	return "RT3022";
  case RT3070_RF_3052:	return "RT3052";
  case RT3070_RF_3320:	return "RT3320";
  case RT3070_RF_3053:	return "RT3053";
  case RT3290_RF_3290:	return "RT3290";
  case RT5390_RF_5360:	return "RT5360";
  case RT5390_RF_5370:	return "RT5370";
  case RT5390_RF_5372:	return "RT5372";
  case RT5390_RF_5390:	return "RT5390";
  case RT5390_RF_5392:	return "RT5392";
  default:		return "unknown";
  }
}

/* rt2860_read_eeprom, its 2.4 GHz part, each value said */
static int
rt2860_read_eeprom(struct rt2860_softc *sc)
{
  uint32_t tmp = 0;
  uint16_t val;
  int ridx, ant, i;
  const char * rom = "a serial EEPROM (93Cx6)";
  char line[200];

  /* check whether the ROM is eFUSE ROM or EEPROM */
  sc->sc_srom_read = rt2860_eeprom_read_2;
  if (sc->mac_ver == 0x3290) {
    tmp = RAL_READ(sc, RT3290_EFUSE_CTRL);
    if (tmp & RT3070_SEL_EFUSE) {
      sc->sc_srom_read = rt3290_efuse_read_2;
      rom = "the eFuse";
    }
  } else if (sc->mac_ver >= 0x3071) {
    tmp = RAL_READ(sc, RT3070_EFUSE_CTRL);
    if (tmp & RT3070_SEL_EFUSE) {
      sc->sc_srom_read = rt3090_efuse_read_2;
      rom = "the eFuse";
    }
  }

  /* read EEPROM version */
  val = rt2860_srom_read(sc, RT2860_EEPROM_VERSION);
  sc->eeprom_ver = val;
  say("EEPROM: from %s (EFUSE_CTRL %08x), version %d, FAE %d, chip id %04x", rom, tmp, val & 0xff, val >> 8,
      rt2860_srom_read(sc, RT2860_EEPROM_CHIPID));

  /* read MAC address */
  val = rt2860_srom_read(sc, RT2860_EEPROM_MAC01);
  sc->myaddr[0] = (uint8_t)(val & 0xff);
  sc->myaddr[1] = (uint8_t)(val >> 8);
  val = rt2860_srom_read(sc, RT2860_EEPROM_MAC23);
  sc->myaddr[2] = (uint8_t)(val & 0xff);
  sc->myaddr[3] = (uint8_t)(val >> 8);
  val = rt2860_srom_read(sc, RT2860_EEPROM_MAC45);
  sc->myaddr[4] = (uint8_t)(val & 0xff);
  sc->myaddr[5] = (uint8_t)(val >> 8);

  /* read country code */
  sc->country = rt2860_srom_read(sc, RT2860_EEPROM_COUNTRY);

  /* read vendor BBP settings */
  line[0] = 0;
  for (i = 0; i < 8; i++) {
    val = rt2860_srom_read(sc, (uint8_t)(RT2860_EEPROM_BBP_BASE + i));
    sc->bbp[i].val = (uint8_t)(val & 0xff);
    sc->bbp[i].reg = (uint8_t)(val >> 8);
    if (sc->bbp[i].reg != 0 && sc->bbp[i].reg != 0xff)
      snprintf(line + strlen(line), sizeof line - strlen(line), " BBP%u=%02x", sc->bbp[i].reg, sc->bbp[i].val);
  }
  say("EEPROM: the vendor's BBP values:%s", line[0] ? line : " none");
  if (sc->mac_ver >= 0x3071) {
    /* read vendor RF settings */
    line[0] = 0;
    for (i = 0; i < 10; i++) {
      val = rt2860_srom_read(sc, (uint8_t)(RT3071_EEPROM_RF_BASE + i));
      sc->rf[i].val = (uint8_t)(val & 0xff);
      sc->rf[i].reg = (uint8_t)(val >> 8);
      if (sc->rf[i].reg != 0 && sc->rf[i].reg != 0xff)
        snprintf(line + strlen(line), sizeof line - strlen(line), " R%u=%02x", sc->rf[i].reg, sc->rf[i].val);
    }
    note("EEPROM: the vendor's RF values (not used on the RT5390, as OpenBSD):%s", line[0] ? line : " none");
  }

  /* read RF frequency offset from EEPROM */
  val = rt2860_srom_read(sc, RT2860_EEPROM_FREQ_LEDS);
  sc->freq = ((val & 0xff) != 0xff) ? (uint8_t)(val & 0xff) : 0;
  if ((val >> 8) != 0xff) {
    /* read LEDs operating mode */
    sc->leds = (uint8_t)(val >> 8);
    sc->led[0] = rt2860_srom_read(sc, RT2860_EEPROM_LED1);
    sc->led[1] = rt2860_srom_read(sc, RT2860_EEPROM_LED2);
    sc->led[2] = rt2860_srom_read(sc, RT2860_EEPROM_LED3);
  } else {
    /* broken EEPROM, use default settings */
    sc->leds = 0x01;
    sc->led[0] = 0x5555;
    sc->led[1] = 0x2221;
    sc->led[2] = 0xa9f8;
  }

  /* read RF information */
  val = rt2860_srom_read(sc, RT2860_EEPROM_ANTENNA);
  sc->ant = val;
  if (sc->mac_ver >= 0x5390 || sc->mac_ver == 0x3290)
    sc->rf_rev = rt2860_srom_read(sc, RT2860_EEPROM_CHIPID);
  else
    sc->rf_rev = (val >> 8) & 0xf;
  sc->ntxchains = (val >> 4) & 0xf;
  sc->nrxchains = val & 0xf;

  /* check if RF supports automatic Tx access gain control */
  val = rt2860_srom_read(sc, RT2860_EEPROM_CONFIG);
  sc->cfg = val;
  /* check if driver should patch the DAC issue */
  if ((val >> 8) != 0xff) {
    sc->patch_dac = (val >> 15) & 1;
    sc->bt_coexist = (val >> 14) & 1;          /* (Linux's NIC_CONF1_BT_COEXIST) */
  }
  if ((val & 0xff) != 0xff) {
    sc->ext_5ghz_lna = (val >> 3) & 1;
    sc->ext_2ghz_lna = (val >> 2) & 1;
    /* check if RF supports automatic Tx access gain control */
    sc->calib_2ghz = sc->calib_5ghz = 0; /* XXX (val >> 1) & 1 */
    /* check if we have a hardware radio switch */
    sc->rfswitch = val & 1;
  }
  say("EEPROM: RF %s (%04x), %dT%dR (antenna word %04x), NIC config %04x: %s LNA, %sDAC patch, %sradio switch, %sBluetooth combo; "
      "country %04x; frequency offset %02x; LEDs mode %02x (%04x %04x %04x)",
      rt2860_get_rf(sc->rf_rev), sc->rf_rev, sc->ntxchains, sc->nrxchains, sc->ant, sc->cfg,
      sc->ext_2ghz_lna ? "an external 2.4 GHz" : "the internal", sc->patch_dac ? "" : "no ", sc->rfswitch ? "a " : "no ",
      sc->bt_coexist ? "a " : "not a ", sc->country, sc->freq, sc->leds, sc->led[0], sc->led[1], sc->led[2]);

  /* read power settings for 2GHz channels */
  for (i = 0; i < 14; i += 2) {
    val = rt2860_srom_read(sc,
        (uint8_t)(RT2860_EEPROM_PWR2GHZ_BASE1 + i / 2));
    sc->txpow1[i + 0] = (int8_t)(val & 0xff);
    sc->txpow1[i + 1] = (int8_t)(val >> 8);

    if (sc->mac_ver != 0x5390) {
      val = rt2860_srom_read(sc,
          (uint8_t)(RT2860_EEPROM_PWR2GHZ_BASE2 + i / 2));
      sc->txpow2[i + 0] = (int8_t)(val & 0xff);
      sc->txpow2[i + 1] = (int8_t)(val >> 8);
    }
  }
  /* fix broken Tx power entries */
  line[0] = 0;
  for (i = 0; i < 14; i++) {
    int was = sc->txpow1[i];
    if (sc->txpow1[i] < 0 ||
        sc->txpow1[i] > ((sc->mac_ver >= 0x5390) ? 39 : 31))
      sc->txpow1[i] = 5;
    if (sc->mac_ver != 0x5390) {
      if (sc->txpow2[i] < 0 ||
          sc->txpow2[i] > ((sc->mac_ver == 0x5392) ? 39 : 31))
        sc->txpow2[i] = 5;
    }
    snprintf(line + strlen(line), sizeof line - strlen(line), " %d%s", sc->txpow1[i], was != sc->txpow1[i] ? "!" : "");
  }
  say("EEPROM: TX power of channels 1 to 14 (R49's units; ! a broken entry taken as 5):%s", line);

  for (ridx = 0; ridx < 5; ridx++) {
    uint32_t reg;

    val = rt2860_srom_read(sc, (uint8_t)(RT2860_EEPROM_RPWR + ridx * 2));
    reg = val;
    val = rt2860_srom_read(sc, (uint8_t)(RT2860_EEPROM_RPWR + ridx * 2 + 1));
    reg |= (uint32_t)val << 16;

    sc->txpow20mhz[ridx] = reg;
  }
  note("EEPROM: TX power by rate (TX_PWR_CFG 0 to 4): %08x %08x %08x %08x %08x", sc->txpow20mhz[0], sc->txpow20mhz[1],
       sc->txpow20mhz[2], sc->txpow20mhz[3], sc->txpow20mhz[4]);

  /* read RSSI offsets and LNA gains from EEPROM */
  val = rt2860_srom_read(sc, RT2860_EEPROM_RSSI1_2GHZ);
  sc->rssi_2ghz[0] = (int8_t)(val & 0xff);	/* Ant A */
  sc->rssi_2ghz[1] = (int8_t)(val >> 8);	/* Ant B */
  val = rt2860_srom_read(sc, RT2860_EEPROM_RSSI2_2GHZ);
  if (sc->mac_ver >= 0x3071) {
    /*
     * On RT3090 chips (limited to 2 Rx chains), this ROM
     * field contains the Tx mixer gain for the 2GHz band.
     */
    if ((val & 0xff) != 0xff)
      sc->txmixgain_2ghz = val & 0x7;
  } else
    sc->rssi_2ghz[2] = (int8_t)(val & 0xff);	/* Ant C */
  sc->lna[2] = (uint8_t)(val >> 8);		/* channel group 2 */

  val = rt2860_srom_read(sc, RT2860_EEPROM_LNA);
  sc->lna_eeprom = val & 0xff;
  if (sc->mac_ver >= 0x3071)
    sc->lna[0] = RT3090_DEF_LNA;
  else				/* channel group 0 */
    sc->lna[0] = (uint8_t)(val & 0xff);
  /* Linux: the EEPROM's LNA gain (rt2800_init_eeprom's lna_gain, for
     BBP62-64, BBP66 and the RSSI), unless rtnotune */
  lna_obsd = sc->lna[0];
  if (!opt_notune && sc->lna_eeprom != 0 && sc->lna_eeprom != 0xff)
    sc->lna[0] = (uint8_t)sc->lna_eeprom;
  sc->lna[1] = (uint8_t)(val >> 8);		/* channel group 1 */

  /* fix broken RSSI offset entries */
  for (ant = 0; ant < 3; ant++) {
    if (sc->rssi_2ghz[ant] < -10 || sc->rssi_2ghz[ant] > 10) {
      sc->rssi_2ghz[ant] = 0;
    }
  }
  say("EEPROM: RSSI offsets %d %d, LNA gain %d (the EEPROM's %d), TX mixer gain %d", sc->rssi_2ghz[0], sc->rssi_2ghz[1],
      sc->lna[0], sc->lna_eeprom, sc->txmixgain_2ghz);

  /* the words into the record (those rt2860.c and rt2800lib.c know of,
     up to the vendor's RF values), the MAC address's own part hidden */
  for (i = 0; i < 0x90; i += 8) {
    int k;
    line[0] = 0;
    for (k = 0; k < 8; k++) {
      int w = i + k;
      val = rt2860_srom_read(sc, (uint8_t)w);
      if (w == RT2860_EEPROM_MAC23) snprintf(line + strlen(line), sizeof line - strlen(line), " xx%02x", val & 0xff);
      else if (w == RT2860_EEPROM_MAC45) snprintf(line + strlen(line), sizeof line - strlen(line), " xxxx");
      else snprintf(line + strlen(line), sizeof line - strlen(line), " %04x", val);
    }
    note("EEPROM %02x:%s", i, line);
  }
  return 0;
}

/* ---- the BBP, the radio, the DMA engine ---- */

static void
rt5390_bbp_init(struct rt2860_softc *sc)
{
  uint8_t bbp;
  int i;

  /* Apply maximum likelihood detection for 2 stream case. */
  if (sc->nrxchains > 1) {
    bbp = rt2860_mcu_bbp_read(sc, 105);
    rt2860_mcu_bbp_write(sc, 105, bbp | RT5390_MLD);
  }

  /* Avoid data lost and CRC error. */
  bbp = rt2860_mcu_bbp_read(sc, 4);
  rt2860_mcu_bbp_write(sc, 4, bbp | RT5390_MAC_IF_CTRL);
  if (sc->mac_ver == 0x3290) {
    for (i = 0; i < nitems(rt3290_def_bbp); i++) {
      rt2860_mcu_bbp_write(sc, rt3290_def_bbp[i].reg,
          rt3290_def_bbp[i].val);
    }
  } else {
    for (i = 0; i < nitems(rt5390_def_bbp); i++) {
      rt2860_mcu_bbp_write(sc, rt5390_def_bbp[i].reg,
          rt5390_def_bbp[i].val);
    }
  }

  if (sc->mac_ver == 0x5392) {
    rt2860_mcu_bbp_write(sc, 84, 0x9a);
    rt2860_mcu_bbp_write(sc, 95, 0x9a);
    rt2860_mcu_bbp_write(sc, 98, 0x12);
    rt2860_mcu_bbp_write(sc, 106, 0x05);
    rt2860_mcu_bbp_write(sc, 134, 0xd0);
    rt2860_mcu_bbp_write(sc, 135, 0xf6);
  }

  bbp = rt2860_mcu_bbp_read(sc, 152);
  rt2860_mcu_bbp_write(sc, 152, bbp | 0x80);

  /* Disable hardware antenna diversity. */
  if (sc->mac_ver == 0x5390)
    rt2860_mcu_bbp_write(sc, 154, 0);
}

static int
rt2860_bbp_init(struct rt2860_softc *sc)
{
  int ntries;
  uint8_t bbp0 = 0;

  /* wait for BBP to wake up */
  for (ntries = 0; ntries < 20; ntries++) {
    bbp0 = rt2860_mcu_bbp_read(sc, 0);
    if (bbp0 != 0 && bbp0 != 0xff)
      break;
  }
  if (ntries == 20) {
    say("timeout waiting for BBP to wake up (BBP0 %02x, H2M_BBPAGENT %08x, H2M_MAILBOX %08x)", bbp0,
        RAL_READ(sc, RT2860_H2M_BBPAGENT), RAL_READ(sc, RT2860_H2M_MAILBOX));
    return -1;
  }
  say("BBP awake: its version (BBP0) %02x, after %d reads", bbp0, ntries + 1);

  /* initialize BBP registers to default values */
  rt5390_bbp_init(sc);

  rt2860_mcu_bbp_write(sc, 79, 0x13);
  rt2860_mcu_bbp_write(sc, 80, 0x05);
  rt2860_mcu_bbp_write(sc, 81, 0x33);

  return 0;
}

static int
rt3290_wlan_enable(struct rt2860_softc *sc)
{
  uint32_t tmp;
  int ntries;

  /* enable chip and check readiness */
  tmp = RAL_READ(sc, RT3290_WLAN_CTRL);
  tmp |= RT3290_WLAN_EN | RT3290_FRC_WL_ANT_SET |
      RT3290_GPIO_OUT_OE_ALL;
  RAL_WRITE(sc, RT3290_WLAN_CTRL, tmp);

  for (ntries = 0; ntries < 200; ntries++) {
    tmp = RAL_READ(sc, RT3290_CMB_CTRL);
    if ((tmp & RT3290_PLL_LD) &&
        (tmp & RT3290_XTAL_RDY))
      break;
    DELAY(20);
  }
  if (ntries == 200) {
    say("RT3290: the PLL and crystal not ready (CMB_CTRL %08x, WLAN_CTRL %08x)", tmp, RAL_READ(sc, RT3290_WLAN_CTRL));
    return -1;
  }

  /* toggle reset */
  tmp = RAL_READ(sc, RT3290_WLAN_CTRL);
  tmp |= RT3290_WLAN_RESET | RT3290_WLAN_CLK_EN;
  tmp &= ~RT3290_PCIE_APP0_CLK_REQ;
  RAL_WRITE(sc, RT3290_WLAN_CTRL, tmp);
  DELAY(20);
  tmp &= ~RT3290_WLAN_RESET;
  RAL_WRITE(sc, RT3290_WLAN_CTRL, tmp);
  DELAY(1000);

  /* clear garbage interrupts */
  RAL_WRITE(sc, RT2860_INT_STATUS, 0x7fffffff);

  return 0;
}

static int
rt2860_txrx_enable(struct rt2860_softc *sc)
{
  uint32_t tmp = 0;
  int ntries;

  /* enable Tx/Rx DMA engine */
  RAL_WRITE(sc, RT2860_MAC_SYS_CTRL, RT2860_MAC_TX_EN);
  RAL_BARRIER_READ_WRITE(sc);
  for (ntries = 0; ntries < 200; ntries++) {
    tmp = RAL_READ(sc, RT2860_WPDMA_GLO_CFG);
    if ((tmp & (RT2860_TX_DMA_BUSY | RT2860_RX_DMA_BUSY)) == 0)
      break;
    DELAY(1000);
  }
  if (ntries == 200) {
    say("timeout waiting for DMA engine (WPDMA_GLO_CFG %08x)", tmp);
    return -1;
  }

  DELAY(50);

  tmp |= RT2860_RX_DMA_EN | RT2860_TX_DMA_EN |
      RT2860_WPDMA_BT_SIZE64 << RT2860_WPDMA_BT_SIZE_SHIFT;
  RAL_WRITE(sc, RT2860_WPDMA_GLO_CFG, tmp);

  /* set Rx filter (a station's) */
  tmp = RT2860_DROP_CRC_ERR | RT2860_DROP_PHY_ERR;
  tmp |= RT2860_DROP_UC_NOME | RT2860_DROP_DUPL |
      RT2860_DROP_CTS | RT2860_DROP_BA | RT2860_DROP_ACK |
      RT2860_DROP_VER_ERR | RT2860_DROP_CTRL_RSV |
      RT2860_DROP_CFACK | RT2860_DROP_CFEND;
  tmp |= RT2860_DROP_RTS | RT2860_DROP_PSPOLL;
  RAL_WRITE(sc, RT2860_RX_FILTR_CFG, tmp);

  RAL_WRITE(sc, RT2860_MAC_SYS_CTRL,
      RT2860_MAC_RX_EN | RT2860_MAC_TX_EN);

  return 0;
}

/* ---- the microcode ---- */

/* Linux's crc_ccitt (CRC-16, 0x8408 reflected) */
static uint16_t crc_ccitt(uint16_t crc, const uint8_t * p, size_t n)
{
  int k;
  while (n--) {
    crc ^= *p++;
    for (k = 0; k < 8; k++) crc = (uint16_t)((crc & 1) ? (crc >> 1) ^ 0x8408 : crc >> 1);
  }
  return crc;
}

/* the file read, its length and CRC checked as rt2800_check_firmware
   checks them (a PCI card's microcode 8 KB, the RT3290's 4 KB, a
   multiple of it taken: each part ends with its CRC, its version
   before): 0, or -1 */
static int read_microcode(void)
{
  char path[96];
  FILE * f;
  long n;
  size_t part = sc->mac_ver == 0x3290 ? 4096 : 8192, off;
  const char * name = sc->mac_ver == 0x3290 ? "rt3290.bin" : "rt2860.bin";
  snprintf(path, sizeof path, FW_DIR "/%s", name);
  f = fopen(path, "rb");
  if (!f) {
    say("no %s: the microcode (linux-firmware's, Ralink's licence) belongs there; tools/make-usb-pc.sh puts it on the stick", path);
    return -1;
  }
  fseek(f, 0, SEEK_END);
  n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n <= 0 || n > 65536) { fclose(f); say("%s: %ld bytes, not a microcode", path, n); return -1; }
  sc->ucode = malloc((size_t)n);
  if (!sc->ucode || fread(sc->ucode, 1, (size_t)n, f) != (size_t)n) { fclose(f); say("%s: not read", path); return -1; }
  fclose(f);
  sc->ucsize = (size_t)n;
  if (sc->ucsize % part) { say("%s: %zu bytes, not a multiple of %zu (rt2800_check_firmware: a bad length)", path, sc->ucsize, part); return -1; }
  for (off = 0; off < sc->ucsize; off += part) {
    const uint8_t * d = sc->ucode + off;
    uint16_t want = (uint16_t)(d[part - 2] << 8 | d[part - 1]), crc = crc_ccitt(0xffff, d, part - 2);
    crc = (uint16_t)(crc << 8 | crc >> 8);
    if (crc != want) { say("%s: the CRC of its part at %zu is %04x, it says %04x: damaged", path, off, crc, want); return -1; }
  }
  say("microcode %s: %zu bytes, version %d.%d, CRC good", name, sc->ucsize, sc->ucode[sc->ucsize - 4], sc->ucode[sc->ucsize - 3]);
  return 0;
}

static int
rt2860_load_microcode(struct rt2860_softc *sc)
{
  int ntries;
  long long t0 = now_us();

  /* set "host program ram write selection" bit */
  RAL_WRITE(sc, RT2860_SYS_CTRL, RT2860_HST_PM_SEL);
  /* write microcode image */
  RAL_WRITE_REGION_1(sc, RT2860_FW_BASE, sc->ucode, (int)sc->ucsize);
  /* kick microcontroller unit */
  RAL_WRITE(sc, RT2860_SYS_CTRL, 0);
  RAL_BARRIER_WRITE(sc);
  RAL_WRITE(sc, RT2860_SYS_CTRL, RT2860_MCU_RESET);

  RAL_WRITE(sc, RT2860_H2M_BBPAGENT, 0);
  RAL_WRITE(sc, RT2860_H2M_MAILBOX, 0);

  /* wait until microcontroller is ready */
  RAL_BARRIER_READ_WRITE(sc);
  for (ntries = 0; ntries < 1000; ntries++) {
    if (RAL_READ(sc, RT2860_SYS_CTRL) & RT2860_MCU_READY)
      break;
    DELAY(1000);
  }
  if (ntries == 1000) {
    say("timeout waiting for MCU to initialize (SYS_CTRL %08x, H2M_MAILBOX %08x)", RAL_READ(sc, RT2860_SYS_CTRL),
        RAL_READ(sc, RT2860_H2M_MAILBOX));
    return -1;
  }
  say("microcode loaded: the MCU ready in %lld ms (SYS_CTRL %08x)", (now_us() - t0) / 1000, RAL_READ(sc, RT2860_SYS_CTRL));
  return 0;
}

/* ---- the rings: one RX ring, six TX rings (4 EDCA, HCCA, management),
   the best effort one used; buffers of 2 KB (OpenBSD's mbuf
   clusters'), the TX ones a TXWI then the frame (Linux's way: SD_PTR0
   the TXWI, SD_PTR1 the 802.11 frame) ---- */

#define RT2860_RX_RING_COUNT 128                /* (rt2860var.h's) */
#define RT2860_TX_RING_COUNT 64
#define RXBUF 2048
#define TXBUF 2048
#define TXQ 0                                   /* (EDCA_AC_BE) */

static volatile struct rt2860_rxd * rxd;
static volatile struct rt2860_txd * txd[6];
static uint32_t rxd_pa, txd_pa[6];
static uint8_t * rxbuf, * txbuf;
static uint32_t rxbuf_pa, txbuf_pa;
static int rxcur, txcur, txnext, txqueued, running;

static int alloc_rings(void)
{
  unsigned long pa, pb, pt;
  uint8_t * va = mynos_dmaAlloc(2, &pa);
  int q, i;
  rxbuf = mynos_dmaAlloc(RT2860_RX_RING_COUNT * RXBUF / 4096, &pb);
  txbuf = mynos_dmaAlloc(RT2860_TX_RING_COUNT * TXBUF / 4096, &pt);
  if (!va || !rxbuf || !txbuf) { say("no DMA memory for the rings"); return -1; }
  if ((uint64_t)pa + 8192 > 0x100000000ULL || (uint64_t)pb + RT2860_RX_RING_COUNT * RXBUF > 0x100000000ULL ||
      (uint64_t)pt + RT2860_TX_RING_COUNT * TXBUF > 0x100000000ULL) {
    say("the rings past 4 GB, out of the chip's reach (32-bit DMA)");
    return -1;
  }
  rxd = (volatile struct rt2860_rxd *)va;      /* (128 x 16 bytes, 16-byte aligned) */
  rxd_pa = (uint32_t)pa;
  for (q = 0; q < 6; q++) {                     /* (64 x 16 bytes each, after it) */
    txd[q] = (volatile struct rt2860_txd *)(va + 2048 + 1024 * q);
    txd_pa[q] = (uint32_t)(pa + 2048 + 1024 * (unsigned)q);
  }
  rxbuf_pa = (uint32_t)pb;
  txbuf_pa = (uint32_t)pt;
  for (i = 0; i < RT2860_RX_RING_COUNT; i++) {
    rxd[i].sdp0 = rxbuf_pa + (uint32_t)i * RXBUF;
    rxd[i].sdl0 = RXBUF;
  }
  note("rings: RX at %08x, TX at %08x, RX buffers at %08x, TX buffers at %08x", rxd_pa, txd_pa[0], rxbuf_pa, txbuf_pa);
  return 0;
}

/* rt2860_reset_tx_ring and rt2860_reset_rx_ring */
static void reset_rings(void)
{
  int i, q;
  for (i = 0; i < RT2860_RX_RING_COUNT; i++) rxd[i].sdl0 = RXBUF;
  for (q = 0; q < 6; q++)
    for (i = 0; i < RT2860_TX_RING_COUNT; i++) {
      txd[q][i].sdl0 = RT2860_TX_DDONE;
      txd[q][i].sdl1 = 0;
    }
  __sync_synchronize();
  rxcur = txcur = txnext = txqueued = 0;
}

/* ---- rt2860_init: the chip from its reset to receiving ---- */

static int
rt2860_init(struct rt2860_softc *sc)
{
  uint32_t tmp = 0;
  uint8_t bbp1, bbp3;
  int i, qid, ridx, ntries, r;

  if (sc->mac_ver == 0x3290) {
    if (rt3290_wlan_enable(sc) != 0) {
      say("could not enable wlan (RT3290)");
      return -1;
    }
    if (sc->rfswitch && !(RAL_READ(sc, RT3290_WLAN_CTRL) & RT3290_RADIO_EN))
      say("the radio is disabled by the hardware switch (WLAN_CTRL %08x)", RAL_READ(sc, RT3290_WLAN_CTRL));
  } else if (sc->rfswitch) {
    /* hardware has a radio switch on GPIO pin 2 */
    if (!(RAL_READ(sc, RT2860_GPIO_CTRL) & (1 << 2)))
      say("the radio is disabled by the hardware switch (GPIO_CTRL %08x: GPIO 2 low; going on, as OpenBSD)",
          RAL_READ(sc, RT2860_GPIO_CTRL));
    else
      say("the hardware radio switch lets the radio on (GPIO_CTRL %08x)", RAL_READ(sc, RT2860_GPIO_CTRL));
  }

  /* Linux's rt2800_load_firmware: no automatic wakeup; a PCI RT3290,
     RT5390 or RT5392's PCIe clock forced on and its wake enabled
     (AUX_CTRL) */
  RAL_WRITE(sc, RT2860_AUTO_WAKEUP_CFG, 0);
  if (!opt_obsd && (sc->mac_ver == 0x3290 || sc->mac_ver == 0x5390 || sc->mac_ver == 0x5392)) {
    tmp = RAL_READ(sc, RT3090_AUX_CTRL);
    RAL_WRITE(sc, RT3090_AUX_CTRL, tmp | RT3090_AUX_CTRL_FORCE_PCIE_CLK | RT3090_AUX_CTRL_WAKE_PCIE_EN);
    note("AUX_CTRL %08x -> %08x (Linux: the PCIe clock forced, its wake on)", tmp, RAL_READ(sc, RT3090_AUX_CTRL));
  }

  RAL_WRITE(sc, RT2860_PWR_PIN_CFG, RT2860_IO_RA_PE);

  /* disable DMA */
  tmp = RAL_READ(sc, RT2860_WPDMA_GLO_CFG);
  tmp &= 0xff0;
  RAL_WRITE(sc, RT2860_WPDMA_GLO_CFG, tmp);

  /* PBF hardware reset */
  RAL_WRITE(sc, RT2860_SYS_CTRL, 0xe1f);
  RAL_BARRIER_WRITE(sc);
  RAL_WRITE(sc, RT2860_SYS_CTRL, 0xe00);

  if (rt2860_load_microcode(sc) != 0) {
    say("could not load 8051 microcode");
    return -1;
  }

  rt2860_set_macaddr(sc, sc->myaddr);

  /* init Tx power for all Tx rates (from EEPROM) */
  for (ridx = 0; ridx < 5; ridx++) {
    if (sc->txpow20mhz[ridx] == 0xffffffff)
      continue;
    RAL_WRITE(sc, RT2860_TX_PWR_CFG(ridx), sc->txpow20mhz[ridx]);
  }

  for (ntries = 0; ntries < 100; ntries++) {
    tmp = RAL_READ(sc, RT2860_WPDMA_GLO_CFG);
    if ((tmp & (RT2860_TX_DMA_BUSY | RT2860_RX_DMA_BUSY)) == 0)
      break;
    DELAY(1000);
  }
  if (ntries == 100) {
    say("timeout waiting for DMA engine (WPDMA_GLO_CFG %08x)", tmp);
    return -1;
  }
  tmp &= 0xff0;
  RAL_WRITE(sc, RT2860_WPDMA_GLO_CFG, tmp);

  /* reset Rx ring and all 6 Tx rings */
  RAL_WRITE(sc, RT2860_WPDMA_RST_IDX, 0x1003f);

  /* PBF hardware reset */
  RAL_WRITE(sc, RT2860_SYS_CTRL, 0xe1f);
  RAL_BARRIER_WRITE(sc);
  RAL_WRITE(sc, RT2860_SYS_CTRL, 0xe00);

  RAL_WRITE(sc, RT2860_PWR_PIN_CFG, RT2860_IO_RA_PE | RT2860_IO_RF_PE);

  RAL_WRITE(sc, RT2860_MAC_SYS_CTRL, RT2860_BBP_HRST | RT2860_MAC_SRST);
  RAL_BARRIER_WRITE(sc);
  RAL_WRITE(sc, RT2860_MAC_SYS_CTRL, 0);

  for (i = 0; i < nitems(rt2860_def_mac); i++)
    RAL_WRITE(sc, rt2860_def_mac[i].reg, rt2860_def_mac[i].val);
  RAL_WRITE(sc, RT2860_TX_SW_CFG0, 0x00000404);   /* (the RT3290's and RT5390's) */

  if (!(RAL_READ(sc, RT2860_PCI_CFG) & RT2860_PCI_CFG_PCI)) {
    sc->sc_flags |= RT2860_PCIE;
    /* PCIe has different clock cycle count than PCI */
    tmp = RAL_READ(sc, RT2860_US_CYC_CNT);
    tmp = (tmp & ~0xffu) | 0x7d;
    RAL_WRITE(sc, RT2860_US_CYC_CNT, tmp);
  }

  /* wait while MAC is busy */
  for (ntries = 0; ntries < 100; ntries++) {
    if (!(RAL_READ(sc, RT2860_MAC_STATUS_REG) &
        (RT2860_RX_STATUS_BUSY | RT2860_TX_STATUS_BUSY)))
      break;
    DELAY(1000);
  }
  if (ntries == 100) {
    say("timeout waiting for MAC (MAC_STATUS_REG %08x)", RAL_READ(sc, RT2860_MAC_STATUS_REG));
    return -1;
  }

  /* clear Host to MCU mailbox */
  RAL_WRITE(sc, RT2860_H2M_BBPAGENT, 0);
  RAL_WRITE(sc, RT2860_H2M_MAILBOX, 0);

  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_RFRESET, 0, 0);
  DELAY(1000);

  if (rt2860_bbp_init(sc) != 0)
    return -1;

  /* clear RX WCID search table */
  RAL_SET_REGION_4(sc, RT2860_WCID_ENTRY(0), 0, 512);
  /* clear pairwise key table */
  RAL_SET_REGION_4(sc, RT2860_PKEY(0), 0, 2048);
  /* clear IV/EIV table */
  RAL_SET_REGION_4(sc, RT2860_IVEIV(0), 0, 512);
  /* clear WCID attribute table */
  RAL_SET_REGION_4(sc, RT2860_WCID_ATTR(0), 0, 256);
  /* clear shared key table */
  RAL_SET_REGION_4(sc, RT2860_SKEY(0, 0), 0, 8 * 32);
  /* clear shared key mode */
  RAL_SET_REGION_4(sc, RT2860_SKEY_MODE_0_7, 0, 4);

  /* init Tx rings (4 EDCAs + HCCA + Mgt) */
  reset_rings();
  for (qid = 0; qid < 6; qid++) {
    RAL_WRITE(sc, RT2860_TX_BASE_PTR(qid), txd_pa[qid]);
    RAL_WRITE(sc, RT2860_TX_MAX_CNT(qid), RT2860_TX_RING_COUNT);
    RAL_WRITE(sc, RT2860_TX_CTX_IDX(qid), 0);
  }

  /* init Rx ring */
  RAL_WRITE(sc, RT2860_RX_BASE_PTR, rxd_pa);
  RAL_WRITE(sc, RT2860_RX_MAX_CNT, RT2860_RX_RING_COUNT);
  RAL_WRITE(sc, RT2860_RX_CALC_IDX, RT2860_RX_RING_COUNT - 1);

  /* setup maximum buffer sizes */
  RAL_WRITE(sc, RT2860_MAX_LEN_CFG, 1 << 12 |
      (RXBUF - sizeof (struct rt2860_rxwi) - 2));

  for (ntries = 0; ntries < 100; ntries++) {
    tmp = RAL_READ(sc, RT2860_WPDMA_GLO_CFG);
    if ((tmp & (RT2860_TX_DMA_BUSY | RT2860_RX_DMA_BUSY)) == 0)
      break;
    DELAY(1000);
  }
  if (ntries == 100) {
    say("timeout waiting for DMA engine (WPDMA_GLO_CFG %08x)", tmp);
    return -1;
  }
  tmp &= 0xff0;
  RAL_WRITE(sc, RT2860_WPDMA_GLO_CFG, tmp);

  /* disable interrupts mitigation */
  RAL_WRITE(sc, RT2860_DELAY_INT_CFG, 0);

  /* write vendor-specific BBP values (from EEPROM) */
  for (i = 0; i < 8; i++) {
    if (sc->bbp[i].reg == 0 || sc->bbp[i].reg == 0xff)
      continue;
    rt2860_mcu_bbp_write(sc, sc->bbp[i].reg, sc->bbp[i].val);
  }

  /* select Main antenna for 1T1R devices */
  if (sc->rf_rev == RT3290_RF_3290 ||
      sc->rf_rev == RT5390_RF_5390)
    rt3090_set_rx_antenna(sc, 0);

  /* send LEDs operating mode to microcontroller */
  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_LED1, sc->led[0], 0);
  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_LED2, sc->led[1], 0);
  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_LED3, sc->led[2], 0);

  rt5390_rf_init(sc);

  r = rt2860_mcu_cmd(sc, RT2860_MCU_CMD_SLEEP, 0x02ff, 1);
  i = rt2860_mcu_cmd(sc, RT2860_MCU_CMD_WAKEUP, 0, 1);
  say("MCU: sleep %s, wakeup %s", r == 0 ? "done" : r == -2 ? "not answered" : "refused",
      i == 0 ? "done" : i == -2 ? "not answered" : "refused");

  rt5390_rf_wakeup(sc);

  /* disable non-existing Rx chains */
  bbp3 = rt2860_mcu_bbp_read(sc, 3);
  bbp3 &= ~(1 << 3 | 1 << 4);
  if (sc->nrxchains == 2)
    bbp3 |= 1 << 3;
  else if (sc->nrxchains == 3)
    bbp3 |= 1 << 4;
  rt2860_mcu_bbp_write(sc, 3, bbp3);

  /* disable non-existing Tx chains */
  bbp1 = rt2860_mcu_bbp_read(sc, 1);
  if (sc->ntxchains == 1)
    bbp1 = (bbp1 & ~(1 << 3 | 1 << 4));
  rt2860_mcu_bbp_write(sc, 1, bbp1);

  rt3090_rf_setup(sc);

  /* select default channel */
  rt5390_set_chan(sc, 1);
  if (sc->mac_ver <= 0x5390)
    rt2860_select_chan_group(sc, 0);
  sc->cur_chan = 1;

  /* reset RF from MCU */
  rt2860_mcu_cmd(sc, RT2860_MCU_CMD_RFRESET, 0, 0);

  /* set RTS threshold (net80211's default, 2347: none) */
  tmp = RAL_READ(sc, RT2860_TX_RTS_CFG);
  tmp &= ~0xffff00u;
  tmp |= 2347 << 8;
  RAL_WRITE(sc, RT2860_TX_RTS_CFG, tmp);

  /* setup initial protection mode */
  rt2860_updateprot(sc);
  rt2860_enable_mrr(sc);
  rt2860_set_basicrates(sc);

  /* turn radio LED on */
  rt2860_set_leds(sc, RT2860_LED_RADIO);

  /* enable Tx/Rx DMA engine */
  if (rt2860_txrx_enable(sc) != 0)
    return -1;

  /* clear pending interrupts; none enabled (polled) */
  RAL_WRITE(sc, RT2860_INT_STATUS, 0xffffffff);
  RAL_WRITE(sc, RT2860_INT_MASK, 0);
  running = 1;
  return 0;
}

/* ---- the registers into the record ---- */

static void note_registers(const char * when)
{
  static const struct { uint32_t r; const char * n; } regs[] = {
    { RT2860_ASIC_VER_ID, "ASIC_VER_ID" }, { RT2860_SYS_CTRL, "SYS_CTRL" }, { RT2860_PCI_CFG, "PCI_CFG" },
    { RT2860_MAC_SYS_CTRL, "MAC_SYS_CTRL" }, { RT2860_WPDMA_GLO_CFG, "WPDMA_GLO_CFG" }, { RT2860_INT_STATUS, "INT_STATUS" },
    { RT2860_PWR_PIN_CFG, "PWR_PIN_CFG" }, { RT2860_GPIO_CTRL, "GPIO_CTRL" }, { RT3090_AUX_CTRL, "AUX_CTRL" },
    { RT3070_OPT_14, "OPT_14" }, { RT3070_LDO_CFG0, "LDO_CFG0" }, { RT2860_US_CYC_CNT, "US_CYC_CNT" },
    { RT2860_RX_FILTR_CFG, "RX_FILTR_CFG" }, { RT2860_MAX_LEN_CFG, "MAX_LEN_CFG" }, { RT2860_TX_PIN_CFG, "TX_PIN_CFG" },
    { RT2860_TX_BAND_CFG, "TX_BAND_CFG" }, { RT2860_TX_SW_CFG0, "TX_SW_CFG0" }, { RT2860_TX_SW_CFG1, "TX_SW_CFG1" },
    { RT2860_TX_SW_CFG2, "TX_SW_CFG2" }, { RT2860_TX_PWR_CFG(0), "TX_PWR_CFG0" }, { RT2860_TX_RTY_CFG, "TX_RTY_CFG" },
    { RT2860_LEGACY_BASIC_RATE, "LEGACY_BASIC_RATE" }, { RT2860_BKOFF_SLOT_CFG, "BKOFF_SLOT_CFG" },
    { RT2860_RX_BASE_PTR, "RX_BASE_PTR" }, { RT2860_RX_CALC_IDX, "RX_CALC_IDX" }, { RT2860_FS_DRX_IDX, "FS_DRX_IDX" },
    { RT2860_TX_BASE_PTR(0), "TX_BASE_PTR0" }, { RT2860_TX_CTX_IDX(0), "TX_CTX_IDX0" }, { RT2860_TX_DTX_IDX(0), "TX_DTX_IDX0" },
  };
  char line[300];
  int i, k;
  note("-- the registers %s --", when);
  line[0] = 0;
  for (i = 0; i < nitems(regs); i++) {
    snprintf(line + strlen(line), sizeof line - strlen(line), "%s %08x ", regs[i].n, ral_read(regs[i].r));
    if (strlen(line) > 200 || i == nitems(regs) - 1) { note("%s", line); line[0] = 0; }
  }
  for (i = 0; i < 160; i += 16) {               /* (BBP and RF through the MCU and RF_CSR_CFG: slow, once) */
    line[0] = 0;
    for (k = 0; k < 16; k++) snprintf(line + strlen(line), sizeof line - strlen(line), " %02x", rt2860_mcu_bbp_read(sc, (uint8_t)(i + k)));
    note("BBP %3d:%s", i, line);
  }
  for (i = 0; i < 64; i += 16) {
    line[0] = 0;
    for (k = 0; k < 16; k++) snprintf(line + strlen(line), sizeof line - strlen(line), " %02x", rt3090_rf_read(sc, (uint8_t)(i + k)));
    note("RF  %3d:%s", i, line);
  }
}

/* ---- transmitting ---- */

/* the frames given, by their packet id (TXWI's PID, 1 to 15: the
   status FIFO says it back) */
static struct {
  int used, kind, rate;
  uint8_t fc0, mcs;
  long long t;
} pids[16];
static int pid_next = 1;
static unsigned st_dma_done, st_status, st_nostatus, st_fallback, st_ring_full, st_coherent, st_fifo_unknown;

/* sta_rates' index to OpenBSD's rate index (rt2860_rates) */
static int ridx_of(int rate)
{
  int i;
  for (i = 0; i <= RT2860_RIDX_MAX; i++) if (rt2860_rates[i].rate == sta_rates[rate].unit) return i;
  return RT2860_RIDX_CCK1;
}

static const char * kind_name(int kind, uint8_t fc0)
{
  static const char * subs[16] = { "association request", 0, 0, 0, "probe request", 0, 0, 0, 0, 0,
                                   "disassociation", "authentication", "deauthentication" };
  if ((fc0 & 0x0c) == 0x08) return kind ? "EAPOL frame" : "data frame";
  return subs[fc0 >> 4] ? subs[fc0 >> 4] : "management frame";
}

/* the TX status FIFO drained (rt2860_drain_stats_fifo): each status to
   its frame, by its PID; frames without one for half a second given up */
static void drain_stats_fifo(void)
{
  uint32_t stat;
  int guard = 0, p;
  while (guard++ < 64 && ((stat = RAL_READ(sc, RT2860_TX_STAT_FIFO)) & RT2860_TXQ_VLD)) {
    p = (int)((stat >> RT2860_TXQ_PID_SHIFT) & 0xf);
    if (!p || !pids[p].used) { st_fifo_unknown++; continue; }
    st_status++;
    if (((stat >> RT2860_TXQ_MCS_SHIFT) & 0x7f) != pids[p].mcs) st_fallback++;
    pids[p].used = 0;
    sta_tx_status(pids[p].kind, pids[p].fc0, pids[p].rate, (stat & RT2860_TXQ_OK) != 0, -1);
  }
  for (p = 1; p < 16; p++)
    if (pids[p].used && now_us() - pids[p].t > 500000) {
      pids[p].used = 0;
      st_nostatus++;
      (pids[p].kind == STA_TX_LOGGED ? sta_say : sta_note)("TX: a %s: no status from the chip in 0.5 s (TX_DTX_IDX %u, TX_CTX_IDX %u)",
          kind_name(pids[p].kind, pids[p].fc0), RAL_READ(sc, RT2860_TX_DTX_IDX(TXQ)), RAL_READ(sc, RT2860_TX_CTX_IDX(TXQ)));
    }
}

/* rt2860_tx_intr: the descriptors the DMA is done with */
static void tx_reap(void)
{
  uint32_t hw = RAL_READ(sc, RT2860_TX_DTX_IDX(TXQ)) & 0xfff;
  int guard = 0;
  if (hw >= RT2860_TX_RING_COUNT) return;
  while (txnext != (int)hw && guard++ < RT2860_TX_RING_COUNT) {
    txqueued--;
    st_dma_done++;
    txnext = (txnext + 1) % RT2860_TX_RING_COUNT;
  }
}

/* rt2860_tx for a frame of sta.c: its TXWI (the rate as a legacy MCS, an
   ACK asked if it is unicast, no key: WCID 0xff, a PID), then the frame;
   the ring kicked */
static int tx(uint8_t * hdr, int hdrlen, const uint8_t * body, int blen, int kind, int rate)
{
  struct rt2860_txwi * txwi;
  volatile struct rt2860_txd * d;
  int len = hdrlen + blen, ridx, p, k, mcast = hdr[4] & 1, pad = (4 - (hdrlen & 3)) & 3;
  long long end = now_us() + 50000;
  uint8_t mcs;
  uint32_t pa;
  if (!running || len + pad > TXBUF - (int)sizeof *txwi || len > 0xfff) return -1;
  tx_reap();
  while (txqueued >= RT2860_TX_RING_COUNT - 2 && now_us() < end) { mynos_sleep(500); tx_reap(); }
  if (txqueued >= RT2860_TX_RING_COUNT - 2) { st_ring_full++; return -1; }
  /* a PID free (the oldest given up if none is) */
  for (k = 0, p = pid_next; k < 15 && pids[p].used; k++) p = p % 15 + 1;
  if (pids[p].used) st_nostatus++;
  pid_next = p % 15 + 1;

  ridx = ridx_of(rate);
  mcs = rt2860_rates[ridx].mcs;
  txwi = (struct rt2860_txwi *)(txbuf + (size_t)txcur * TXBUF);
  pa = txbuf_pa + (uint32_t)txcur * TXBUF;
  memset(txwi, 0, sizeof *txwi);
  txwi->txop = RT2860_TX_TXOP_BACKOFF;
  txwi->phy = (uint16_t)((rt2860_rates[ridx].phy == IEEE80211_T_DS ? RT2860_PHY_CCK : RT2860_PHY_OFDM) | mcs);
  txwi->xflags = mcast ? 0 : RT2860_TX_ACK;
  txwi->wcid = 0xff;
  txwi->len = (uint16_t)(len | p << RT2860_TX_PID_SHIFT);
  /* the header padded to 4 bytes (a QoS data frame's 26: Linux's
     REQUIRE_L2PAD, rt2x00queue_insert_l2pad), the TXWI's length the
     frame's without it */
  memcpy(txwi + 1, hdr, (size_t)hdrlen);
  memset((uint8_t *)(txwi + 1) + hdrlen, 0, (size_t)pad);
  memcpy((uint8_t *)(txwi + 1) + hdrlen + pad, body, (size_t)blen);

  pids[p].used = 1;
  pids[p].kind = kind;
  pids[p].rate = rate;
  pids[p].fc0 = hdr[0];
  pids[p].mcs = mcs;
  pids[p].t = now_us();

  d = &txd[TXQ][txcur];
  d->sdp0 = pa;
  d->sdp1 = pa + (uint32_t)sizeof *txwi;
  d->sdl1 = (uint16_t)((len + pad) | RT2860_TX_LS1);
  d->flags = (uint8_t)(RT2860_TX_QSEL_EDCA | (opt_obsd ? 0 : RT2860_TX_WIV));   /* Linux: WIV, the chip adds no IV */
  __sync_synchronize();
  d->sdl0 = (uint16_t)sizeof *txwi;             /* (DDONE cleared last) */
  __sync_synchronize();
  txcur = (txcur + 1) % RT2860_TX_RING_COUNT;
  txqueued++;
  RAL_WRITE(sc, RT2860_TX_CTX_IDX(TXQ), (uint32_t)txcur);
  return 0;
}

static void drain(void)
{
  long long end = now_us() + 100000;
  tx_reap();
  while (txqueued && now_us() < end) { mynos_sleep(1000); tx_reap(); drain_stats_fifo(); }
  drain_stats_fifo();
}

/* ---- receiving (rt2860_rx_intr, polled) ---- */

static unsigned rx_ok, rx_crc, rx_icv, rx_mic, rx_long, rx_dec, rx_noddone, ch_rxerr;
/* the data frames received by their PHY (RXWI's): CCK, OFDM, HT (mixed
   or greenfield) and its MCS, the short GI, 40 MHz; whether the access
   point sends at HT rates */
static unsigned rx_cck, rx_ofdm, rx_ht, rx_mcs[8], rx_sgi, rx_bw40, rx_mcs_hi, rx_ampdu;
/* the data frames' WCID (RXWI's: which entry the chip matched their
   sender to; 0xff none) */
static unsigned rx_wcid_ba, rx_wcid_none, rx_wcid_other;
/* the data frames' signal, averaged (dBm x 16), for the link tuner */
static int rssi_avg16 = -256 * 16;
static int rx_most;

/* an 802.11 header's length (for the chip's padding after it) */
static int hdrlen_of(const uint8_t * f)
{
  int n = 24;
  if ((f[0] & 0x0c) == 0x04) return 0;          /* (control frames: not padded) */
  if ((f[0] & 0x0c) == 0x08) {
    if ((f[1] & 3) == 3) n += 6;
    if (f[0] & 0x80) { n += 2; if (f[1] & 0x80) n += 4; }
  }
  return n;
}

static void rx_poll(int discard)
{
  uint32_t hw = RAL_READ(sc, RT2860_FS_DRX_IDX) & 0xfff;
  int n = 0;
  if (hw >= RT2860_RX_RING_COUNT) return;
  while (rxcur != (int)hw && n < RT2860_RX_RING_COUNT) {
    volatile struct rt2860_rxd * d = &rxd[rxcur];
    uint8_t * buf = rxbuf + (size_t)rxcur * RXBUF;
    const struct rt2860_rxwi * rxwi = (const struct rt2860_rxwi *)buf;
    uint32_t flags;
    int len, hl, pad, rssi;
    __sync_synchronize();
    if (!(d->sdl0 & RT2860_RX_DDONE)) { rx_noddone++; break; }
    flags = d->flags;
    len = rxwi->len & 0xfff;
    if (flags & (RT2860_RX_CRCERR | RT2860_RX_ICVERR | RT2860_RX_MICERR)) {
      if (flags & RT2860_RX_CRCERR) rx_crc++;
      else if (flags & RT2860_RX_ICVERR) rx_icv++;
      else rx_mic++;
      ch_rxerr++;
    } else if (len < 10 || len > RXBUF - (int)sizeof *rxwi - 4) {
      rx_long++;
      ch_rxerr++;
    } else if (!discard) {
      uint8_t * f = buf + sizeof *rxwi;
      rx_ok++;
      if (flags & RT2860_RX_DEC) rx_dec++;     /* (decrypted by the chip: it has no key, it should not be) */
      hl = hdrlen_of(f);
      pad = (flags & RT2860_RX_L2PAD) && hl && len > hl ? (4 - (hl & 3)) & 3 : 0;   /* Linux: L2PAD_SIZE */
      if (pad) { memmove(f + pad, f, (size_t)hl); f += pad; }
      rssi = rxwi->rssi[0] ? -12 - sc->rssi_2ghz[0] - sc->lna[0] - (int8_t)rxwi->rssi[0] : -256;
      if ((f[0] & 0x0c) == 0x08) {
        unsigned phy = rxwi->phy, mode = (phy & RT2860_PHY_MODE) >> 14, mcs = phy & RT2860_PHY_MCS;
        if (mode == 0) rx_cck++;
        else if (mode == 1) rx_ofdm++;
        else {
          rx_ht++;
          if (mcs < 8) rx_mcs[mcs]++;
          else rx_mcs_hi++;
          if (phy & RT2860_PHY_SGI) rx_sgi++;
          if (phy & RT2860_PHY_BW40) rx_bw40++;
        }
        if (flags & RT2860_RX_AMPDU) rx_ampdu++;
        if (rssi > -256) rssi_avg16 = rssi_avg16 <= -256 * 16 ? rssi * 16 : rssi_avg16 + rssi - rssi_avg16 / 16;
        if (rxwi->wcid == 0xff) rx_wcid_none++;
        else if (ba_wcid && rxwi->wcid == ba_wcid) rx_wcid_ba++;
        else rx_wcid_other++;
      }
      sta_rx(f, len, rssi);
    }
    d->sdl0 = RXBUF;                            /* (DDONE cleared: the chip's again) */
    rxcur = (rxcur + 1) % RT2860_RX_RING_COUNT;
    n++;
  }
  if (n) {
    __sync_synchronize();
    RAL_WRITE(sc, RT2860_RX_CALC_IDX, (uint32_t)((rxcur + RT2860_RX_RING_COUNT - 1) % RT2860_RX_RING_COUNT));
  }
  if (n > rx_most) rx_most = n;
}

/* rt2860_intr_coherent: a DMA coherence error (the chip found a
   descriptor changing under it): DMA restarted */
static void check_interrupts(void)
{
  uint32_t r = RAL_READ(sc, RT2860_INT_STATUS);
  if (r == 0xffffffff || !r) return;
  RAL_WRITE(sc, RT2860_INT_STATUS, r);
  if (r & (RT2860_TX_RX_COHERENT | RT2860_RX_COHERENT | RT2860_TX_COHERENT)) {
    uint32_t tmp;
    if (st_coherent++ < 5) say("DMA coherence error (INT_STATUS %08x): DMA restarted", r);
    tmp = RAL_READ(sc, RT2860_WPDMA_GLO_CFG);
    tmp &= ~(RT2860_TX_WB_DDONE | RT2860_RX_DMA_EN | RT2860_TX_DMA_EN);
    RAL_WRITE(sc, RT2860_WPDMA_GLO_CFG, tmp);
    rt2860_txrx_enable(sc);
  }
}

static void rt_poll(void)
{
  if (!running) return;
  check_interrupts();
  rx_poll(0);
  tx_reap();
  drain_stats_fifo();
}

/* ---- the radio for sta.c ---- */

static uint32_t cnt[6];                         /* the MAC's counters (RX_STA_CNT0..2, TX_STA_CNT0..2: read, cleared) */

static void read_counters(void)
{
  int i;
  for (i = 0; i < 3; i++) cnt[i] = RAL_READ(sc, RT2860_RX_STA_CNT0 + 4 * (uint32_t)i);
  for (i = 0; i < 3; i++) cnt[3 + i] = RAL_READ(sc, RT2860_TX_STA_CNT0 + 4 * (uint32_t)i);
}

static int tunes;

/* rt2800_link_tuner, each second on the network's channel: BBP66 (the
   VGC) the default, 0x1c + 2 x the LNA gain, raised by 0x10 while the
   data's signal is better than -80 dBm (rt2800_get_default_vgc and the
   tuner's "default" case, the RT5390's); rtnotune: left as the reset
   left it */
static int vgc_cur = -1, vgc_changes;
static long long vgc_next;

static void link_tuner(void)
{
  int vgc;
  if (opt_notune || now_us() < vgc_next) return;
  vgc_next = now_us() + 1000000;
  vgc = 0x1c + 2 * sc->lna[0];
  if (rssi_avg16 > -80 * 16) vgc += 0x10;
  if (vgc == vgc_cur) return;
  rt2860_mcu_bbp_write(sc, 66, (uint8_t)vgc);
  if (vgc_changes++ < 6) say("link tuner: BBP66 %02x -> %02x (the signal %d dBm)", vgc_cur, vgc, rssi_avg16 / 16);
  vgc_cur = vgc;
}

static int tune(int ch, int first)
{
  long long t0 = now_us();
  uint32_t mac;
  (void)first;
  if (!running) return -1;
  drain();
  if (RAL_READ(sc, RT2860_ASIC_VER_ID) == 0xffffffff) { say("channel %d: the card does not answer (ASIC_VER_ID all ones)", ch); return -1; }
  rt5390_set_chan(sc, (unsigned)ch);
  if (sc->mac_ver <= 0x5390)                    /* (rt2860_switch_chan's: not the RT5392) */
    rt2860_select_chan_group(sc, 0);
  sc->cur_chan = ch;
  mac =RAL_READ(sc, RT2860_MAC_SYS_CTRL);
  if ((mac & (RT2860_MAC_RX_EN | RT2860_MAC_TX_EN)) != (RT2860_MAC_RX_EN | RT2860_MAC_TX_EN))
    RAL_WRITE(sc, RT2860_MAC_SYS_CTRL, mac | RT2860_MAC_RX_EN | RT2860_MAC_TX_EN);
  rx_poll(1);                                   /* (the frames of the channel before: dropped) */
  vgc_cur = 0x1c + 2 * sc->lna[0];              /* (rt2860_select_chan_group's AGC: rt2800_reset_tuner's) */
  rssi_avg16 = -256 * 16;
  read_counters();
  ch_rxerr = 0;
  if (tunes++ == 0) {
    note("channel %d: set in %lld ms", ch, (now_us() - t0) / 1000);
    note_registers("on channel 1 after the reset");
  }
  return 0;
}

static void scan_channel_done(int ch, char * extra, int n)
{
  (void)ch;
  read_counters();
  snprintf(extra, (size_t)n, "MAC: %u FCS errors, %u PHY errors, %u false CCA, %u PLCP errors; %u bad in the ring",
           cnt[0] & 0xffff, cnt[0] >> 16, cnt[1] & 0xffff, cnt[1] >> 16, ch_rxerr);
}

static void stop(void)
{
  uint32_t tmp;
  if (!running) return;
  drain();
  tmp = RAL_READ(sc, RT2860_MAC_SYS_CTRL);
  RAL_WRITE(sc, RT2860_MAC_SYS_CTRL, tmp & ~(RT2860_MAC_RX_EN | RT2860_MAC_TX_EN));
  rx_poll(1);
}

static void bssid(const uint8_t * b, int aid)
{
  static const uint8_t none[6];
  rt2860_set_bssid(sc, b ? b : none);
  if (b && aid) {                               /* (rt2860_newstate's RUN) */
    rt2860_enable_mrr(sc);
    rt2860_set_basicrates(sc);
    rt2860_set_leds(sc, RT2860_LED_RADIO | RT2860_LED_LINK_2GHZ);
  } else if (!b)
    rt2860_set_leds(sc, RT2860_LED_RADIO);
}

static void say_health(void)
{
  read_counters();
  say("link: chip: TX ring %d queued (CTX %u, DTX %u), %u done by the DMA, %u statuses, %u without one, %u at a fallback rate, "
      "%u not queued (ring full), %u unknown statuses; MAC: TX %u succeeded, %u failed, %u retransmitted, %u underflows",
      txqueued, RAL_READ(sc, RT2860_TX_CTX_IDX(TXQ)), RAL_READ(sc, RT2860_TX_DTX_IDX(TXQ)), st_dma_done, st_status,
      st_nostatus, st_fallback, st_ring_full, st_fifo_unknown, cnt[4] & 0xffff, cnt[3] & 0xffff, cnt[4] >> 16, cnt[5] >> 16);
  say("link: chip: RX %u frames (at most %d a poll), %u bad (CRC %u, ICV %u, MIC %u, length %u), %u decrypted by the chip, %u not done; "
      "MAC: %u FCS errors, %u PHY errors, %u false CCA, %u PLCP errors, %u duplicates, %u overflows; DMA coherence errors %u",
      rx_ok, rx_most, rx_crc + rx_icv + rx_mic + rx_long, rx_crc, rx_icv, rx_mic, rx_long, rx_dec, rx_noddone,
      cnt[0] & 0xffff, cnt[0] >> 16, cnt[1] & 0xffff, cnt[1] >> 16, cnt[2] & 0xffff, cnt[2] >> 16, st_coherent);
  if (rx_cck + rx_ofdm + rx_ht)
    say("link: chip: RX data by PHY: CCK %u, OFDM %u, HT %u (MCS 0-7: %u %u %u %u %u %u %u %u; above %u), short GI %u, 40 MHz %u, in A-MPDUs %u",
        rx_cck, rx_ofdm, rx_ht, rx_mcs[0], rx_mcs[1], rx_mcs[2], rx_mcs[3], rx_mcs[4], rx_mcs[5], rx_mcs[6], rx_mcs[7],
        rx_mcs_hi, rx_sgi, rx_bw40, rx_ampdu);
  say("link: chip: RX signal %d dBm (the data's average), BBP66 %02x (%s), LNA gain %d", rssi_avg16 > -256 * 16 ? rssi_avg16 / 16 : 0,
      vgc_cur, opt_notune ? "fixed: rtnotune" : "Linux's link tuner", sc->lna[0]);
  if (ba_wcid || rx_wcid_ba || rx_wcid_other)
    say("link: chip: RX data by WCID: the access point's entry (%d) %u, none %u, others %u", ba_wcid, rx_wcid_ba, rx_wcid_none, rx_wcid_other);
  rx_wcid_ba = rx_wcid_none = rx_wcid_other = 0;
  rx_cck = rx_ofdm = rx_ht = rx_sgi = rx_bw40 = rx_mcs_hi = rx_ampdu = 0;
  memset(rx_mcs, 0, sizeof rx_mcs);
  st_dma_done = st_status = st_nostatus = st_fallback = st_ring_full = st_fifo_unknown = 0;
  rx_ok = rx_crc = rx_icv = rx_mic = rx_long = rx_dec = rx_noddone = 0;
  rx_most = 0;
}

/* our HT Capabilities element (802.11n's, as Linux's rt2800lib gives a
   1T1R RT5390 to mac80211, less greenfield and RX STBC): SM power save
   off, the short GI at 20 MHz, 20 MHz only, A-MSDUs up to 3839 bytes;
   A-MPDUs up to 64 KB, 4 us apart; RX MCS 0-7 (one stream; MCS 0-15 for a 2R RT5392), the TX
   set the same */
static int ht_cap(uint8_t * e, int * ba)
{
  uint16_t cap = 0x000c | 0x0020;              /* (SM power save disabled, SGI 20) */
  opt_legacy = switch_on("rtlegacy");
  opt_ht = switch_on("rtht");
  opt_ba = switch_on("rtba");
  /* rtnotune read again too: the gain goes to BBP66 at the join's
     channel set (rt2860_select_chan_group), after this */
  opt_notune = switch_on("rtnotune");
  sc->lna[0] = !opt_notune && sc->lna_eeprom != 0 && sc->lna_eeprom != 0xff ? (uint8_t)sc->lna_eeprom : lna_obsd;
  say("switches in /home/user at this join:%s%s%s%s%s%s", opt_legacy ? " rtlegacy" : "", opt_ht ? " rtht" : "", opt_ba ? " rtba" : "",
      opt_notune ? " rtnotune" : "", !(opt_legacy || opt_ht || opt_ba || opt_notune) ? " none" : "",
      opt_legacy ? " (legacy)" : opt_ht ? " (HT, block acks declined)" : opt_ba ? " (HT, block acks accepted)" : " (HT, block acks accepted: the default)");
  *ba = !opt_ht;
  if (opt_legacy) return 0;
  memset(e, 0, 28);
  e[0] = 45;
  e[1] = 26;
  e[2] = (uint8_t)cap;
  e[3] = (uint8_t)(cap >> 8);
  e[4] = 0x03 | 5 << 2;                        /* (64 KB, 4 us) */
  e[5] = 0xff;                                 /* (MCS 0-7) */
  if (sc->nrxchains > 1) e[6] = 0xff;          /* (MCS 8-15) */
  e[5 + 12] = 0x01;                            /* (the TX MCS set defined: the RX one) */
  return 28;
}

/* a block ack session: the access point in the RX WCID table, as
   Linux's rt2800 has it (rt2800_sta_add and rt2800_config_wcid): at
   WCID 33, its first station's (WCID 0 to 32 are the shared keys'), the
   entry's last two bytes 0xff (the BA mask of every TID: the chip
   answers its A-MPDUs and BARs with block acks, "the hw will BlockAck
   incoming AMPDUs without further setup"). OpenBSD's rt2860 (no 11n)
   put it at the AID with one TID's bit: the third round's RT5390 sent
   no block ack there (every A-MPDU retried down to MCS 0). With
   rtobsd, OpenBSD's way. The entry cleared when no session is left */
#define BA_WCID 33

static void ba(const uint8_t * ta, int aid, int tid, int on)
{
  int w = opt_obsd ? ((aid & 0xff) == 0 || (aid & 0xff) == 0xff ? 1 : aid & 0xff) : BA_WCID;
  uint32_t hi;
  if (ba_wcid && ba_wcid != w) {
    RAL_SET_REGION_4(sc, RT2860_WCID_ENTRY(ba_wcid), 0, 2);
    ba_mask = 0;
  }
  if (on) ba_mask |= 1u << tid;
  else ba_mask &= ~(1u << tid);
  if (!ba_mask) {
    RAL_SET_REGION_4(sc, RT2860_WCID_ENTRY(w), 0, 2);
    ba_wcid = 0;
  } else {
    hi = opt_obsd ? ba_mask << 16 : 0xffffu << 16;
    RAL_WRITE(sc, RT2860_WCID_ENTRY(w), (uint32_t)ta[0] | (uint32_t)ta[1] << 8 | (uint32_t)ta[2] << 16 | (uint32_t)ta[3] << 24);
    RAL_WRITE(sc, RT2860_WCID_ENTRY(w) + 4, (uint32_t)ta[4] | (uint32_t)ta[5] << 8 | hi);
    RAL_WRITE(sc, RT2860_WCID_ATTR(w), 0);       /* (rt2800_config_wcid_attr_bssidx: BSS 0; no key) */
    ba_wcid = w;
  }
  say("block ack: TID %d %s; the access point at WCID %d, its entry's BA bytes %04x (%s)", tid, on ? "on" : "off", w,
      ba_mask ? (unsigned)(ral_read(RT2860_WCID_ENTRY(w) + 4) >> 16) : 0u, opt_obsd ? "OpenBSD's: the AID, one TID" : "Linux's: WCID 33, every TID");
}

static const struct sta_radio radio = {
  .record = "rt2860.txt",
  .tune = tune,
  .poll = rt_poll,
  .tx = tx,
  .drain = drain,
  .bssid = bssid,
  .stop = stop,
  .radio_blocked = NULL,                        /* (the switch said at the start, not obeyed: OpenBSD's "notyet") */
  .scan_channel_done = scan_channel_done,
  .say_health = say_health,
  .tick = link_tuner,
  .ht_cap = ht_cap,
  .ba = ba,
};

/* ---- main ---- */

static const uint16_t ids[] = { 0x5390, 0x5392, 0x539a, 0x539b, 0x539f, 0x5360, 0x5362, 0x3290 };

static int is_valid_ether_addr(const uint8_t * a)
{
  return !(a[0] & 1) && (a[0] | a[1] | a[2] | a[3] | a[4] | a[5]);
}

int main(void)
{
  uint32_t tmp = 0, reg;
  int ntries;
#if !defined __x86_64__ && !defined __i386__
  /* (PCI Express cards on the PC only) */
  return MYNOS_EXIT_NO_DEVICE;
#endif
  if (wpci_find(&pc, 0x1814, ids, nitems(ids)) < 0) return MYNOS_EXIT_NO_DEVICE;   /* (no such card: nothing to do) */
  sta_log_open("rt2860d", "rt2860.txt");
  say("Ralink %04x (1814:%04x, subsystem %04x:%04x, revision %02x) at %02x:%02x.%x, interrupt line %u", pc.device,
      pc.device, pc.subvendor, pc.subdevice, pc.revision, pc.bus, pc.dev, pc.fn, pc.irq);
  opt_obsd = switch_on("rtobsd");
  opt_notune = switch_on("rtnotune");
  if (opt_obsd || opt_notune)
    say("switches in /home/user:%s%s", opt_obsd ? " rtobsd (OpenBSD's RT5390 values where Linux's PCI ones were taken)" : "",
        opt_notune ? " rtnotune (the receiver's gain fixed, OpenBSD's LNA gain: rounds 12-18)" : "");
  if (wpci_setup(&pc, 0x10000) < 0) { say("stopped at PCI"); sta_log_close(); return 1; }
  wpci_diag(&pc, "after the setup");

  /* rt2860_attach: wait for NIC to initialize */
  reg = pc.device == 0x3290 ? RT2860_PCI_CFG : RT2860_ASIC_VER_ID;
  for (ntries = 0; ntries < 100; ntries++) {
    tmp = RAL_READ(sc, reg);
    if (tmp != 0 && tmp != 0xffffffff)
      break;
    DELAY(10);
  }
  if (ntries == 100) {
    say("stopped: timeout waiting for NIC to initialize (%s %08x)", reg ? "ASIC_VER_ID" : "PCI_CFG", tmp);
    sta_log_close();
    return 1;
  }
  sc->mac_ver = (uint16_t)(tmp >> 16);
  sc->mac_rev = (uint16_t)(tmp & 0xffff);
  say("MAC/BBP RT%04X, revision %04x%s (%s %08x, PCI_CFG %08x, SYS_CTRL %08x)", sc->mac_ver, sc->mac_rev,
      sc->mac_ver == 0x5390 ? (sc->mac_rev >= REV_RT5390F ? " (Linux's F revision or later)" : " (before Linux's F revision)") : "",
      reg ? "ASIC_VER_ID" : "PCI_CFG", tmp, RAL_READ(sc, RT2860_PCI_CFG), RAL_READ(sc, RT2860_SYS_CTRL));
  if (sc->mac_ver != 0x5390 && sc->mac_ver != 0x5392 && sc->mac_ver != 0x3290) {
    say("stopped: RT%04X is not a chip rt2860d drives (the RT5390, RT5392 and RT3290 only)", sc->mac_ver);
    sta_log_close();
    return 1;
  }

  /* retrieve RF rev. no and various other things from EEPROM */
  rt2860_read_eeprom(sc);
  if (!is_valid_ether_addr(sc->myaddr)) {
    int i;
    for (i = 0; i < 6; i++) sc->myaddr[i] = (uint8_t)(rand() ^ (now_us() >> (3 * i)));
    sc->myaddr[0] = (uint8_t)((sc->myaddr[0] & 0xfe) | 0x02);
    say("MAC address: none in the EEPROM: a random local one, %s", sta_masked(sc->myaddr));
  } else
    say("MAC address from the EEPROM: %s", sta_masked(sc->myaddr));
  say("MAC/BBP RT%04X (rev 0x%04X), RF %s (MIMO %dT%dR)", sc->mac_ver, sc->mac_rev, rt2860_get_rf(sc->rf_rev), sc->ntxchains,
      sc->nrxchains);
  memcpy(sta_mac, sc->myaddr, 6);
  say("stage 1: the card found and its EEPROM read");

  if (read_microcode() < 0) { say("stopped: no microcode (stage 1)"); sta_log_close(); return 1; }
  if (alloc_rings() < 0) { say("stopped: no rings"); sta_log_close(); return 1; }
  if (rt2860_init(sc) != 0) {
    note_registers("after the failed init");
    wpci_diag(&pc, "after the failed init");
    say("stopped: rt2860_init failed (MCU %d, BBP %d, RF %d access failures; /var/hwinfo's rt2860.txt has the registers)",
        sc->mcu_fail, sc->bbp_fail, sc->rf_fail);
    sta_log_close();
    return 1;
  }
  say("stage 1 done: the microcode running, the chip initialised (MCU %d, BBP %d, RF %d access failures), %s, DMA on",
      sc->mcu_fail, sc->bbp_fail, sc->rf_fail, sc->sc_flags & RT2860_PCIE ? "PCI Express" : "PCI");
  if (sta_run(&radio) < 0) {
    stop();
    wpci_diag(&pc, "after the failed scan");
    say("stopped: stage 2 failed (/var/hwinfo's rt2860.txt has the registers)");
    sta_log_close();
    return 1;
  }
  return 0;
}
