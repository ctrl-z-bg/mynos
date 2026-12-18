/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  The definitions below are taken from Linux's
  drivers/net/wireless/ath/ath9k/hw.h, eeprom.h and ../regd.h (Linux
  7.4-rc7, 93204efc, 2026-12-17), their names and values kept; struct
  ath_hw is theirs cut down to what athd uses so far. Their notice:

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

/* athd's view of the chip (mynos-u03m): Linux's ath9k register headers,
   its EEPROM's layout, the device IDs, the EEPROM's parameters, struct
   ath_hw, and the register accesses athd.c gives ar9003_eeprom.c. */

#ifndef ATHHW_H
#define ATHHW_H

#include "athcompat.h"
#include "reg.h"
#include "phy.h"
#include "ar9003_phy.h"
#include "reg_mci.h"

/* ---- eeprom.h's ---- */

#define AR_EEPROM_MODAL_SPURS   5

#include "ar9003_eeprom.h"

#define AR5416_EEPROM_S             2
#define AR5416_EEPROM_OFFSET        0x2000

#define CTL_MODE_M              0xf
#define CTL_11A                 0
#define CTL_11B                 1
#define CTL_11G                 2
#define CTL_2GHT20              5
#define CTL_5GHT20              6
#define CTL_2GHT40              7
#define CTL_5GHT40              8

#define EXT_ADDITIVE (0x8000)
#define CTL_11A_EXT (CTL_11A | EXT_ADDITIVE)
#define CTL_11G_EXT (CTL_11G | EXT_ADDITIVE)
#define CTL_11B_EXT (CTL_11B | EXT_ADDITIVE)

#define SUB_NUM_CTL_MODES_AT_5G_40 2
#define SUB_NUM_CTL_MODES_AT_2G_40 3

#define FREQ2FBIN(x, y)		(u8)((y) ? ((x) - 2300) : (((x) - 4800) / 5))
#define FBIN2FREQ(x, y)		((y) ? (2300 + x) : (4800 + 5 * x))

#define EEP_RFSILENT_ENABLED        0x0001
#define EEP_RFSILENT_ENABLED_S      0
#define EEP_RFSILENT_POLARITY       0x0002
#define EEP_RFSILENT_POLARITY_S     1
#define EEP_RFSILENT_GPIO_SEL       ((AR_SREV_9462(ah) || AR_SREV_9565(ah)) ? 0x00fc : 0x001c)
#define EEP_RFSILENT_GPIO_SEL_S     2

#define AR5416_OPFLAGS_11A           0x01
#define AR5416_OPFLAGS_11G           0x02
#define AR5416_OPFLAGS_N_5G_HT40     0x04
#define AR5416_OPFLAGS_N_2G_HT40     0x08
#define AR5416_OPFLAGS_N_5G_HT20     0x10
#define AR5416_OPFLAGS_N_2G_HT20     0x20

enum eeprom_param {
	EEP_NFTHRESH_5,
	EEP_NFTHRESH_2,
	EEP_MAC_MSW,
	EEP_MAC_MID,
	EEP_MAC_LSW,
	EEP_REG_0,
	EEP_OP_CAP,
	EEP_OP_MODE,
	EEP_RF_SILENT,
	EEP_OB_5,
	EEP_DB_5,
	EEP_OB_2,
	EEP_DB_2,
	EEP_TX_MASK,
	EEP_RX_MASK,
	EEP_FSTCLK_5G,
	EEP_RXGAIN_TYPE,
	EEP_OL_PWRCTRL,
	EEP_TXGAIN_TYPE,
	EEP_RC_CHAIN_MASK,
	EEP_DAC_HPWR_5G,
	EEP_FRAC_N_5G,
	EEP_DEV_TYPE,
	EEP_TEMPSENSE_SLOPE,
	EEP_TEMPSENSE_SLOPE_PAL_ON,
	EEP_PWR_TABLE_OFFSET,
	EEP_PAPRD,
	EEP_MODAL_VER,
	EEP_ANT_DIV_CTL1,
	EEP_CHAIN_MASK_REDUCE,
	EEP_ANTENNA_GAIN_2G,
	EEP_ANTENNA_GAIN_5G,
};

/* ---- ../regd.h's ---- */

enum ctl_group {
	CTL_FCC = 0x10,
	CTL_MKK = 0x40,
	CTL_ETSI = 0x30,
};

/* ---- hw.h's ---- */

#define AR5416_DEVID_PCI	0x0023
#define AR5416_DEVID_PCIE	0x0024
#define AR9160_DEVID_PCI	0x0027
#define AR9280_DEVID_PCI	0x0029
#define AR9280_DEVID_PCIE	0x002a
#define AR9285_DEVID_PCIE	0x002b
#define AR2427_DEVID_PCIE	0x002c
#define AR9287_DEVID_PCI	0x002d
#define AR9287_DEVID_PCIE	0x002e
#define AR9300_DEVID_PCIE	0x0030
#define AR9300_DEVID_AR9340	0x0031
#define AR9300_DEVID_AR9485_PCIE 0x0032
#define AR9300_DEVID_AR9580	0x0033
#define AR9300_DEVID_AR9462	0x0034
#define AR9300_DEVID_AR9330	0x0035
#define AR9300_DEVID_QCA955X	0x0038
#define AR9485_DEVID_AR1111	0x0037
#define AR9300_DEVID_AR9565     0x0036
#define AR9300_DEVID_AR953X     0x003d
#define AR9300_DEVID_QCA956X    0x003f

#define AR5416_AR9100_DEVID	0x000b

#define	AR_SUBVENDOR_ID_NOG	0x0e11
#define AR_SUBVENDOR_ID_NEW_A	0x7065
#define AR5416_MAGIC		0x19641014

#define ATH9K_HW_RX_HP_QDEPTH	16
#define ATH9K_HW_RX_LP_QDEPTH	128

#define MAX_COMBINED_POWER          254 /* 128 dBm, chosen to fit in u8 */
#define AH_WAIT_TIMEOUT             100000 /* (us) */
#define AH_TIME_QUANTUM             10
#define POWER_UP_TIME               10000

enum ath9k_hw_caps {
	ATH9K_HW_CAP_HT                         = BIT(0),
	ATH9K_HW_CAP_RFSILENT                   = BIT(1),
	ATH9K_HW_CAP_AUTOSLEEP                  = BIT(2),
	ATH9K_HW_CAP_4KB_SPLITTRANS             = BIT(3),
	ATH9K_HW_CAP_EDMA			= BIT(4),
	ATH9K_HW_CAP_RAC_SUPPORTED		= BIT(5),
	ATH9K_HW_CAP_LDPC			= BIT(6),
	ATH9K_HW_CAP_FASTCLOCK			= BIT(7),
	ATH9K_HW_CAP_SGI_20			= BIT(8),
	ATH9K_HW_CAP_ANT_DIV_COMB		= BIT(10),
	ATH9K_HW_CAP_2GHZ			= BIT(11),
	ATH9K_HW_CAP_5GHZ			= BIT(12),
	ATH9K_HW_CAP_APM			= BIT(13),
	ATH9K_HW_CAP_RTT			= BIT(14),
	ATH9K_HW_CAP_MCI			= BIT(15),
	ATH9K_HW_CAP_BT_ANT_DIV			= BIT(17),
	ATH9K_HW_CAP_DFS			= BIT(18),
	ATH9K_HW_CAP_PAPRD			= BIT(19),
	ATH9K_HW_CAP_FCC_BAND_SWITCH		= BIT(20),
};

enum ath9k_power_mode {
	ATH9K_PM_AWAKE = 0,
	ATH9K_PM_FULL_SLEEP,
	ATH9K_PM_NETWORK_SLEEP,
	ATH9K_PM_UNDEFINED
};

enum {
	ATH9K_RESET_POWER_ON,
	ATH9K_RESET_WARM,
	ATH9K_RESET_COLD,
};

struct ath9k_hw_version {
	u32 magic;
	u16 devid;
	u16 subvendorid;
	u32 macVersion;
	u16 macRev;
	u16 phyRev;
	u16 analog5GhzRev;
	u16 analog2GhzRev;
	enum ath_usb_dev usbdev;
};

struct ath9k_hw_capabilities {
	u32 hw_caps; /* ATH9K_HW_CAP_* from ath9k_hw_caps */
	u8 rx_chainmask;
	u8 tx_chainmask;
	u8 chip_chainmask;
	u8 max_txchains;
	u8 max_rxchains;
	u8 rx_hp_qdepth;
	u8 rx_lp_qdepth;
};

struct ath9k_nfcal_limits {
	s16 max;
};

/* ath.h's struct ath_common and ath_regulatory: what athd keeps of them */
struct ath_common {
	u8 macaddr[6];
};

struct ath_regulatory {
	u16 current_rd;
};

/* the chip: hw.h's struct ath_hw, what athd uses of it; regs and
   regs_size its registers (BAR0) as athd mapped them */
struct ath_hw {
	volatile u8 *regs;
	u32 regs_size;
	struct ath_common common;
	struct ath_regulatory regulatory;
	struct ath9k_hw_version hw_version;
	struct ath9k_hw_capabilities caps;
	struct ath9k_nfcal_limits nf_2g, nf_5g;
	union {
		struct ar9300_eeprom ar9300_eep;
	} eeprom;
	bool is_pciexpress;
	bool reset_power_on;
	enum ath9k_power_mode power_mode;
	u32 WARegVal;
	u32 ent_mode;
	u16 rfsilent;
	u32 rfkill_gpio;
	u32 rfkill_polarity;
	u8 txchainmask;
	u8 rxchainmask;
	int eeprom_source;   /* (MyNOS's) where the EEPROM's data came from: ATH_EEP_* */
	int eeprom_cptr;     /* (MyNOS's) its first block's address */
	int eeprom_blocks;   /* (MyNOS's) the blocks restored */
};

/* where ar9300_eeprom_restore_internal found the data (MyNOS's, for the
   log) */
enum { ATH_EEP_NONE, ATH_EEP_EEPROM, ATH_EEP_OTP };

#define ath9k_hw_common(ah)	(&(ah)->common)

#define SM(_v, _f)  (((_v) << _f##_S) & _f)
#define MS(_v, _f)  (((_v) & _f) >> _f##_S)

/* ---- athd.c's, for ar9003_eeprom.c ---- */

u32 REG_READ(struct ath_hw *ah, u32 reg);
void REG_WRITE(struct ath_hw *ah, u32 reg, u32 val);
#define REG_SET_BIT(_a, _r, _f) \
	REG_WRITE(_a, _r, REG_READ(_a, _r) | (_f))
#define REG_CLR_BIT(_a, _r, _f) \
	REG_WRITE(_a, _r, REG_READ(_a, _r) & ~(_f))
void udelay(long us);
bool ath9k_hw_wait(struct ath_hw *ah, u32 reg, u32 mask, u32 val, u32 timeout);
bool ath9k_hw_nvram_read(struct ath_hw *ah, u32 off, u16 *data);
/* a line of athd's log (mynos_log, "athd: " before it) and of its
   /var/hwinfo file, a final newline dropped; Linux's ath_dbg and
   ath_err say theirs there too */
void athd_say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
#define ath_dbg(common, dbg_mask, fmt, ...) \
	((void)(common), athd_say(fmt, ##__VA_ARGS__))
#define ath_err(common, fmt, ...) \
	((void)(common), athd_say(fmt, ##__VA_ARGS__))

/* ---- ar9003_eeprom.c's ---- */

bool ath9k_hw_ar9300_fill_eeprom(struct ath_hw *ah);
int ath9k_hw_ar9300_check_eeprom(struct ath_hw *ah);
u32 ath9k_hw_ar9300_get_eeprom(struct ath_hw *ah, enum eeprom_param param);
int ath9k_hw_ar9300_get_eeprom_ver(struct ath_hw *ah);
int ath9k_hw_ar9300_get_eeprom_rev(struct ath_hw *ah);

#endif
