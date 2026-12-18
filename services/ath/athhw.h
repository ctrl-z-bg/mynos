/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  The definitions below are taken from Linux's
  drivers/net/wireless/ath/ath9k/hw.h, hw-ops.h, eeprom.h, calib.h, mac.h,
  ../ath.h and ../regd.h, and nl80211's and mac80211's few (Linux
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
   its EEPROM's layout, the device IDs, the EEPROM's parameters, the
   channels, the calibration data, the initial values' arrays, the
   receive status (mac.h's), struct ath_hw, hw-ops.h's operations named
   for the AR9003, and what each file gives the others. */

#ifndef ATHHW_H
#define ATHHW_H

#include "athcompat.h"

struct ath_hw;
#include "reg.h"
#include "phy.h"
#include "ar9003_phy.h"
#include "reg_mci.h"

/* ---- eeprom.h's ---- */

#define AR_EEPROM_MODAL_SPURS   5
#define AR5416_MAX_CHAINS       3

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

#define AR5416_BCHAN_UNUSED          0xFF
#define AR_NO_SPUR                   0x8000
#define NO_CTL                  0xff
#define SD_NO_CTL               0xE0

static inline u16 ath9k_hw_fbin2freq(u8 fbin, bool is2GHz)
{
	if (fbin == AR5416_BCHAN_UNUSED)
		return fbin;

	return (u16) ((is2GHz) ? (2300 + fbin) : (4800 + 5 * fbin));
}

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
	u8 num_gpio_pins;
	u32 gpio_mask;
	u8 rx_hp_qdepth;
	u8 rx_lp_qdepth;
	u8 rx_status_len;
	u8 tx_desc_len;
	u8 txs_len;
};

#define ATH_DEFAULT_NOISE_FLOOR -95
#define ATH9K_RSSI_BAD			-128

#define BASE_ACTIVATE_DELAY         100
#define RTC_PLL_SETTLE_DELAY        (AR_SREV_9340(ah) ? 1000 : 100)
#define COEF_SCALE_S                24
#define HT40_CHANNEL_CENTER_SHIFT   10
#define INIT_RSSI_THR               0x00000700
#define AH_TSF_WRITE_TIMEOUT        100    /* (us) */
#define AR_KEYTABLE_SIZE            128

#define AR_GPIO_OUTPUT_MUX_AS_OUTPUT             0
#define AR_GPIO_OUTPUT_MUX_AS_PCIE_ATTENTION_LED 1

#define PAPRD_TABLE_SZ			24

#define AR_PCIE_PLL_PWRSAVE_CONTROL BIT(0)

enum ath_ini_subsys {
	ATH_INI_PRE = 0,
	ATH_INI_CORE,
	ATH_INI_POST,
	ATH_INI_NUM_SPLIT,
};

enum ath9k_hw_hang_checks {
	HW_BB_WATCHDOG            = BIT(0),
	HW_PHYRESTART_CLC_WAR     = BIT(1),
	HW_BB_RIFS_HANG           = BIT(2),
	HW_BB_DFS_HANG            = BIT(3),
	HW_BB_RX_CLEAR_STUCK_HANG = BIT(4),
	HW_MAC_HANG               = BIT(5),
};

#define MAX_RTT_TABLE_ENTRY     6
#define MAX_IQCAL_MEASUREMENT	8
#define MAX_CL_TAB_ENTRY	16
#define CL_TAB_ENTRY(reg_base)	(reg_base + (4 * j))

enum ath9k_cal_flags {
	RTT_DONE,
	PAPRD_PACKET_SENT,
	PAPRD_DONE,
	NFCAL_PENDING,
	NFCAL_INTF,
	TXIQCAL_DONE,
	TXCLCAL_DONE,
	SW_PKDET_DONE,
	LONGCAL_PENDING,
};

/* ---- calib.h's ---- */

#define AR_PHY_CCA_FILTERWINDOW_LENGTH          5

/* Internal noise floor can vary by about 6db depending on the frequency */
#define ATH9K_NF_CAL_NOISE_THRESH		6

#define NUM_NF_READINGS       6
#define ATH9K_NF_CAL_HIST_MAX 5

struct ar5416IniArray {
	u32 *ia_array;
	u32 ia_rows;
	u32 ia_columns;
};

#define INIT_INI_ARRAY(iniarray, array) do {	\
		(iniarray)->ia_array = (u32 *)(array);		\
		(iniarray)->ia_rows = ARRAY_SIZE(array);	\
		(iniarray)->ia_columns = ARRAY_SIZE(array[0]);	\
	} while (0)

#define INI_RA(iniarray, row, column) \
	(((iniarray)->ia_array)[(row) *	((iniarray)->ia_columns) + (column)])

struct ath9k_nfcal_hist {
	int16_t nfCalBuffer[ATH9K_NF_CAL_HIST_MAX];
	u8 currIndex;
	int16_t privNF;
	u8 invalidNFcount;
};

/* ---- hw.h's: channels, calibration data, noise floor limits ---- */

struct ath9k_hw_cal_data {
	u16 channel;
	u16 channelFlags;
	unsigned long cal_flags;
	int32_t CalValid;
	int8_t iCoff;
	int8_t qCoff;
	u8 caldac[2];
	u16 small_signal_gain[AR9300_MAX_CHAINS];
	u32 pa_table[AR9300_MAX_CHAINS][PAPRD_TABLE_SZ];
	u32 num_measures[AR9300_MAX_CHAINS];
	int tx_corr_coeff[MAX_IQCAL_MEASUREMENT][AR9300_MAX_CHAINS];
	u32 tx_clcal[AR9300_MAX_CHAINS][MAX_CL_TAB_ENTRY];
	u32 rtt_table[AR9300_MAX_CHAINS][MAX_RTT_TABLE_ENTRY];
	struct ath9k_nfcal_hist nfCalHist[NUM_NF_READINGS];
};

/* mac80211's struct ieee80211_channel: what ath9k reads of it */
enum nl80211_band { NL80211_BAND_2GHZ, NL80211_BAND_5GHZ };
struct ieee80211_channel {
	enum nl80211_band band;
	u16 center_freq;
	u16 hw_value;
	int max_power;
};

struct ath9k_channel {
	struct ieee80211_channel *chan;
	u16 channel;
	u16 channelFlags;
	s16 noisefloor;
};

#define CHANNEL_5GHZ		BIT(0)
#define CHANNEL_HALF		BIT(1)
#define CHANNEL_QUARTER		BIT(2)
#define CHANNEL_HT		BIT(3)
#define CHANNEL_HT40PLUS	BIT(4)
#define CHANNEL_HT40MINUS	BIT(5)

#define IS_CHAN_5GHZ(_c) (!!((_c)->channelFlags & CHANNEL_5GHZ))
#define IS_CHAN_2GHZ(_c) (!IS_CHAN_5GHZ(_c))

#define IS_CHAN_HALF_RATE(_c) (!!((_c)->channelFlags & CHANNEL_HALF))
#define IS_CHAN_QUARTER_RATE(_c) (!!((_c)->channelFlags & CHANNEL_QUARTER))
#define IS_CHAN_A_FAST_CLOCK(_ah, _c)			\
	(IS_CHAN_5GHZ(_c) && ((_ah)->caps.hw_caps & ATH9K_HW_CAP_FASTCLOCK))

#define IS_CHAN_HT(_c) ((_c)->channelFlags & CHANNEL_HT)

#define IS_CHAN_HT20(_c) (IS_CHAN_HT(_c) && !IS_CHAN_HT40(_c))

#define IS_CHAN_HT40(_c) \
	(!!((_c)->channelFlags & (CHANNEL_HT40PLUS | CHANNEL_HT40MINUS)))

#define IS_CHAN_HT40PLUS(_c) ((_c)->channelFlags & CHANNEL_HT40PLUS)
#define IS_CHAN_HT40MINUS(_c) ((_c)->channelFlags & CHANNEL_HT40MINUS)

enum ath9k_rx_qtype {
	ATH9K_RX_QUEUE_HP,
	ATH9K_RX_QUEUE_LP,
	ATH9K_RX_QUEUE_MAX,
};

struct chan_centers {
	u16 synth_center;
	u16 ctl_center;
	u16 ext_center;
};

struct ath_nf_limits {
	s16 max;
	s16 min;
	s16 nominal;
	s16 cal[AR5416_MAX_CHAINS];
	s16 pwr[AR5416_MAX_CHAINS];
};

enum ath_cal_list {
	TX_IQ_CAL         =	BIT(0),
	TX_IQ_ON_AGC_CAL  =	BIT(1),
	TX_CL_CAL         =	BIT(2),
};

/* ah_flags */
#define AH_USE_EEPROM   0x1
#define AH_UNPLUGGED    0x2 /* The card has been physically removed. */
#define AH_FASTCC       0x4

#define ATH9K_CLOCK_RATE_CCK		22
#define ATH9K_CLOCK_RATE_5GHZ_OFDM	40
#define ATH9K_CLOCK_RATE_2GHZ_OFDM	44
#define ATH9K_CLOCK_FAST_RATE_5GHZ_OFDM 44

/* nl80211's interface types: what ath9k_hw_set_operating_mode tells apart */
enum nl80211_iftype {
	NL80211_IFTYPE_UNSPECIFIED,
	NL80211_IFTYPE_ADHOC,
	NL80211_IFTYPE_STATION,
	NL80211_IFTYPE_AP,
	NL80211_IFTYPE_AP_VLAN,
	NL80211_IFTYPE_WDS,
	NL80211_IFTYPE_MONITOR,
	NL80211_IFTYPE_MESH_POINT,
	NL80211_IFTYPE_P2P_CLIENT,
	NL80211_IFTYPE_P2P_GO,
	NL80211_IFTYPE_P2P_DEVICE,
	NL80211_IFTYPE_OCB,
};

/* ---- mac.h's: the receive status, the receive filter ---- */

#define	ATH9K_NUM_TX_QUEUES 10

struct ath_rx_status {
	u32 rs_tstamp;
	u16 rs_datalen;
	u8 rs_status;
	u8 rs_phyerr;
	int8_t rs_rssi;
	u8 rs_keyix;
	u8 rs_rate;
	u8 rs_antenna;
	u8 rs_more;
	int8_t rs_rssi_ctl[3];
	int8_t rs_rssi_ext[3];
	u8 rs_isaggr;
	u8 rs_firstaggr;
	u8 rs_moreaggr;
	u8 rs_num_delims;
	u8 rs_flags;
	bool is_mybeacon;
	u32 evm0;
	u32 evm1;
	u32 evm2;
	u32 evm3;
	u32 evm4;
	u16 enc_flags;
	int bw;
};

#define ATH9K_RXERR_CRC           0x01
#define ATH9K_RXERR_PHY           0x02
#define ATH9K_RXERR_FIFO          0x04
#define ATH9K_RXERR_DECRYPT       0x08
#define ATH9K_RXERR_MIC           0x10
#define ATH9K_RXERR_KEYMISS       0x20
#define ATH9K_RXERR_CORRUPT_DESC  0x40

#define ATH9K_RX_MORE             0x01
#define ATH9K_RX_MORE_AGGR        0x02
#define ATH9K_RX_GI               0x04
#define ATH9K_RX_2040             0x08
#define ATH9K_RX_DELIM_CRC_PRE    0x10
#define ATH9K_RX_DELIM_CRC_POST   0x20
#define ATH9K_RX_DECRYPT_BUSY     0x40

#define ATH9K_RXKEYIX_INVALID	((u8)-1)

#define ATH9K_PHYERR_OFDM_RESTART 23

/* (mac80211's) */
#define RATE_INFO_BW_20 0
#define RATE_INFO_BW_40 1
#define RX_ENC_FLAG_SHORT_GI 4
#define RX_ENC_FLAG_STBC_SHIFT 4

#define AR_RxRSSIAnt00      0x000000ff
#define AR_RxRSSIAnt00_S    0
#define AR_RxRSSIAnt01      0x0000ff00
#define AR_RxRSSIAnt01_S    8
#define AR_RxRSSIAnt02      0x00ff0000
#define AR_RxRSSIAnt02_S    16
#define AR_RxRate           0xff000000
#define AR_RxRate_S         24

#define AR_DataLen          0x00000fff
#define AR_RxMore           0x00001000

#define AR_GI               0x00000001
#define AR_2040             0x00000002
#define AR_STBC             0x00000008 /* on ar9280 and later */
#define AR_RxAntenna	    0xffffff00
#define AR_RxAntenna_S	    8

#define AR_RxRSSIAnt10            0x000000ff
#define AR_RxRSSIAnt10_S          0
#define AR_RxRSSIAnt11            0x0000ff00
#define AR_RxRSSIAnt11_S          8
#define AR_RxRSSIAnt12            0x00ff0000
#define AR_RxRSSIAnt12_S          16
#define AR_RxRSSICombined         0xff000000
#define AR_RxRSSICombined_S       24

#define AR_RxDone           0x00000001
#define AR_RxFrameOK        0x00000002
#define AR_CRCErr           0x00000004
#define AR_DecryptCRCErr    0x00000008
#define AR_PHYErr           0x00000010
#define AR_MichaelErr       0x00000020
#define AR_PreDelimCRCErr   0x00000040
#define AR_RxKeyIdxValid    0x00000100
#define AR_KeyIdx           0x0000fe00
#define AR_KeyIdx_S         9
#define AR_PHYErrCode       0x0000ff00
#define AR_PHYErrCode_S     8
#define AR_RxMoreAggr       0x00010000
#define AR_RxAggr           0x00020000
#define AR_PostDelimCRCErr  0x00040000
#define AR_RxFirstAggr      0x20000000
#define AR_DecryptBusyErr   0x40000000
#define AR_KeyMiss          0x80000000

enum ath9k_rx_filter {
	ATH9K_RX_FILTER_UCAST = 0x00000001,
	ATH9K_RX_FILTER_MCAST = 0x00000002,
	ATH9K_RX_FILTER_BCAST = 0x00000004,
	ATH9K_RX_FILTER_CONTROL = 0x00000008,
	ATH9K_RX_FILTER_BEACON = 0x00000010,
	ATH9K_RX_FILTER_PROM = 0x00000020,
	ATH9K_RX_FILTER_PROBEREQ = 0x00000080,
	ATH9K_RX_FILTER_PHYERR = 0x00000100,
	ATH9K_RX_FILTER_MYBEACON = 0x00000200,
	ATH9K_RX_FILTER_COMP_BAR = 0x00000400,
	ATH9K_RX_FILTER_COMP_BA = 0x00000800,
	ATH9K_RX_FILTER_UNCOMP_BA_BAR = 0x00001000,
	ATH9K_RX_FILTER_PSPOLL = 0x00004000,
	ATH9K_RX_FILTER_PHYRADAR = 0x00002000,
	ATH9K_RX_FILTER_MCAST_BCAST_ALL = 0x00008000,
	ATH9K_RX_FILTER_CONTROL_WRAPPER = 0x00080000,
	ATH9K_RX_FILTER_4ADDRESS = 0x00100000,
};

#include "ar9003_mac.h"

/* ---- ath.h's struct ath_common and ath_regulatory: what athd keeps ---- */

struct ath_common {
	u8 macaddr[6];
	u8 curbssid[6];
	u8 bssidmask[6];
	u16 curaid;
	int clockrate;
	u32 rx_bufsize;
	bool bt_ant_diversity;
};

struct ath_regulatory {
	u16 current_rd;
	u16 power_limit;
	u16 max_power_level;
};

/* ---- the chip: hw.h's struct ath_hw, what athd uses of it ---- */

struct ath9k_ops_config {
	int dma_beacon_response_time;
	int sw_beacon_response_time;
	bool cwm_ignore_extcca;
	u32 pcie_waen;
	u8 analog_shiftreg;
	u32 ofdm_trig_low;
	u32 ofdm_trig_high;
	u32 cck_trig_high;
	u32 cck_trig_low;
	bool enable_paprd;
	int serialize_regmode;
	bool rx_intr_mitigation;
	bool tx_intr_mitigation;
	u8 max_txtrig_level;
	u16 ani_poll_interval; /* ANI poll interval in ms */
	u16 hw_hang_checks;
	u16 rimt_first;
	u16 rimt_last;

	/* Platform specific config */
	u32 aspm_l1_fix;
	u32 xlna_gpio;
	u32 ant_ctrl_comm2g_switch_enable;
	bool xatten_margin_cfg;
	bool alt_mingainidx;
	u8 pll_pwrsave;
};

/* regs and regs_size: the registers (BAR0) as athd mapped them */
struct ath_hw {
	volatile u8 *regs;
	u32 regs_size;
	struct ath_common common;
	struct ath_regulatory regulatory;
	struct ath9k_hw_version hw_version;
	struct ath9k_ops_config config;
	struct ath9k_hw_capabilities caps;
	struct ath9k_channel *curchan;

	union {
		struct ar9300_eeprom ar9300_eep;
	} eeprom;

	bool is_pciexpress;
	bool reset_power_on;
	bool chip_fullsleep;
	bool is_clk_25mhz;
	bool tpc_enabled;
	bool paprd_table_write_done;
	enum ath9k_power_mode power_mode;
	enum nl80211_iftype opmode;

	s8 noise;
	struct ath9k_hw_cal_data *caldata;
	struct ath_nf_limits nf_2g;
	struct ath_nf_limits nf_5g;
	u16 rfsilent;
	u32 rfkill_gpio;
	u32 rfkill_polarity;
	u32 ah_flags;
	s16 nf_override;

	u32 WARegVal;
	u32 ent_mode;
	u8 txchainmask;
	u8 rxchainmask;

	u32 sta_id1_defaults;
	u32 misc_mode;
	u32 imrs2_reg;
	u32 slottime;
	u32 globaltxtimeout;
	u8 coverage_class;
	struct {
		bool enabled;
		int ackto;
	} dynack;

	u32 nf_regs[6];
	u8 enabled_cals;
	u32 modes_index;
	u32 gpio_mask;
	u32 gpio_val;
	u32 bb_watchdog_last_status;
	u32 bb_watchdog_timeout_ms; /* in ms, 0 to disable */
	u8 bb_hang_rx_ofdm; /* true if bb hang due to rx_ofdm */

	struct ar5416IniArray iniMac[ATH_INI_NUM_SPLIT];
	struct ar5416IniArray iniBB[ATH_INI_NUM_SPLIT];
	struct ar5416IniArray iniRadio[ATH_INI_NUM_SPLIT];
	struct ar5416IniArray iniSOC[ATH_INI_NUM_SPLIT];

	struct ar5416IniArray iniModesRxGain;
	struct ar5416IniArray iniModesTxGain;
	struct ar5416IniArray iniModesFastClock;
	struct ar5416IniArray iniAdditional;
	struct ar5416IniArray iniCckfirJapan2484;
	struct ar5416IniArray iniPcieSerdes;
	struct ar5416IniArray iniPcieSerdesLowPower;
	struct ar5416IniArray ini_radio_post_sys2ant;
	struct ar5416IniArray ini_modes_rxgain_xlna;
	struct ar5416IniArray ini_modes_rxgain_bb_core;
	struct ar5416IniArray ini_modes_rxgain_bb_postamble;
	struct ar5416IniArray ini_modes_rx_gain_bounds;

	int eeprom_source;   /* (MyNOS's) where the EEPROM's data came from: ATH_EEP_* */
	int eeprom_cptr;     /* (MyNOS's) its first block's address */
	int eeprom_blocks;   /* (MyNOS's) the blocks restored */
	u8 txpower[ar9300RateSize]; /* (MyNOS's) the last power table written, half dB */
	bool fastcc_done;    /* (MyNOS's) the last reset a fast channel change */
};

/* where ar9300_eeprom_restore_internal found the data (MyNOS's, for the
   log) */
enum { ATH_EEP_NONE, ATH_EEP_EEPROM, ATH_EEP_OTP };

#define ath9k_hw_common(ah)	(&(ah)->common)
#define ath9k_hw_regulatory(ah)	(&(ah)->regulatory)

#define SM(_v, _f)  (((_v) << _f##_S) & _f)
#define MS(_v, _f)  (((_v) & _f) >> _f##_S)

/* ---- the registers (hw.c's and athd.c's) ---- */

u32 REG_READ(struct ath_hw *ah, u32 reg);
void REG_WRITE(struct ath_hw *ah, u32 reg, u32 val);
u32 REG_RMW(struct ath_hw *ah, u32 reg, u32 set, u32 clr);
#define REG_RMW_FIELD(_a, _r, _f, _v) \
	REG_RMW(_a, _r, (((_v) << _f##_S) & _f), (_f))
#define REG_READ_FIELD(_a, _r, _f) \
	(((REG_READ(_a, _r) & _f) >> _f##_S))
#define REG_SET_BIT(_a, _r, _f) \
	REG_RMW(_a, _r, (_f), 0)
#define REG_CLR_BIT(_a, _r, _f) \
	REG_RMW(_a, _r, 0, (_f))
/* (the write buffers: USB's, none on PCI) */
#define ENABLE_REGWRITE_BUFFER(_ah) do { } while (0)
#define REGWRITE_BUFFER_FLUSH(_ah) do { } while (0)
#define ENABLE_REG_RMW_BUFFER(_ah) do { } while (0)
#define REG_RMW_BUFFER_FLUSH(_ah) do { } while (0)
#define DO_DELAY(x) do {					\
		if ((++(x) % 64) == 0)				\
			udelay(1);				\
	} while (0)
#define REG_WRITE_ARRAY(iniarray, column, regWr) \
	ath9k_hw_write_array(ah, iniarray, column, &(regWr))

void udelay(long us);
long long athd_now_us(void);
#define mdelay(ms) udelay((ms) * 1000L)
/* a line of athd's log (mynos_log, "athd: " before it) and of its
   /var/hwinfo file, a final newline dropped */
void athd_say(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
/* a line of the /var/hwinfo file only */
void athd_note(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
/* Linux's debugging lines into the /var/hwinfo file, its errors into the
   log too */
#define ath_dbg(common, dbg_mask, fmt, ...) \
	((void)(common), athd_note(fmt, ##__VA_ARGS__))
#define ath_err(common, fmt, ...) \
	((void)(common), athd_say(fmt, ##__VA_ARGS__))

/* ---- hw.c's ---- */

bool ath9k_hw_wait(struct ath_hw *ah, u32 reg, u32 mask, u32 val, u32 timeout);
void ath9k_hw_write_array(struct ath_hw *ah, const struct ar5416IniArray *array,
			  int column, unsigned int *writecnt);
void ath9k_hw_synth_delay(struct ath_hw *ah, struct ath9k_channel *chan,
			  int hw_delay);
void ath9k_hw_get_channel_centers(struct ath_hw *ah,
				  struct ath9k_channel *chan,
				  struct chan_centers *centers);
void ath9k_hw_get_delta_slope_vals(struct ath_hw *ah, u32 coef_scaled,
				   u32 *coef_mantissa, u32 *coef_exponent);
void ath9k_hw_set11nmac2040(struct ath_hw *ah, struct ath9k_channel *chan);
void ath9k_hw_gpio_request_out(struct ath_hw *ah, u32 gpio, const char *label,
			       u32 ah_signal_type);
void ath9k_hw_gpio_request_in(struct ath_hw *ah, u32 gpio, const char *label);
u32 ath9k_hw_gpio_get(struct ath_hw *ah, u32 gpio);
void ath9k_hw_apply_txpower(struct ath_hw *ah, struct ath9k_channel *chan,
			    bool test);
bool ath9k_hw_setpower(struct ath_hw *ah, enum ath9k_power_mode mode);
bool ath9k_hw_set_reset_reg(struct ath_hw *ah, u32 type);
void ath9k_hw_set_gpio(struct ath_hw *ah, u32 gpio, u32 val);
void ath9k_gpio_cap_init(struct ath_hw *ah);
void ath9k_hw_write_associd(struct ath_hw *ah);
u64 ath9k_hw_gettsf64(struct ath_hw *ah);
void ath9k_hw_settsf64(struct ath_hw *ah, u64 tsf64);
void ath9k_hw_set_rx_bufsize(struct ath_hw *ah, u16 buf_size);
void ath9k_hw_addrxbuf_edma(struct ath_hw *ah, u32 rxdp,
			    enum ath9k_rx_qtype qtype);
int ath9k_hw_process_rxdesc_edma(struct ath_hw *ah, struct ath_rx_status *rxs,
				 void *buf_addr);
void ath9k_hw_reset_txstatus_ring(struct ath_hw *ah);
int ath9k_hw_reset(struct ath_hw *ah, struct ath9k_channel *chan,
		   struct ath9k_hw_cal_data *caldata, bool fastcc);
void ath9k_hw_setrxfilter(struct ath_hw *ah, u32 bits);
void ath9k_hw_setopmode(struct ath_hw *ah);
void ath9k_hw_setmcastfilter(struct ath_hw *ah, u32 filter0, u32 filter1);
void ath_hw_setbssidmask(struct ath_common *common);
void ath9k_cmn_init_crypto(struct ath_hw *ah);

/* ---- pci.c's and eeprom.c's (athd.c) ---- */

bool ath9k_hw_nvram_read(struct ath_hw *ah, u32 off, u16 *data);

/* ---- ar9003_eeprom.c's ---- */

bool ath9k_hw_ar9300_fill_eeprom(struct ath_hw *ah);
int ath9k_hw_ar9300_check_eeprom(struct ath_hw *ah);
u32 ath9k_hw_ar9300_get_eeprom(struct ath_hw *ah, enum eeprom_param param);
int ath9k_hw_ar9300_get_eeprom_ver(struct ath_hw *ah);
int ath9k_hw_ar9300_get_eeprom_rev(struct ath_hw *ah);
void ath9k_hw_ar9300_set_board_values(struct ath_hw *ah,
				      struct ath9k_channel *chan);
void ath9k_hw_ar9300_set_txpower(struct ath_hw *ah,
				 struct ath9k_channel *chan, u16 cfgCtl,
				 u8 twiceAntennaReduction,
				 u8 powerLimit, bool test);
s32 ar9003_hw_get_tx_gain_idx(struct ath_hw *ah);
s32 ar9003_hw_get_rx_gain_idx(struct ath_hw *ah);
u8 *ar9003_get_spur_chan_ptr(struct ath_hw *ah, bool is_2ghz);
void ar9003_hw_internal_regulator_apply(struct ath_hw *ah);
int ar9003_hw_tx_power_regwrite(struct ath_hw *ah, u8 * pPwrArray);

/* ---- ar9003_hw.c's ---- */

void ar9003_hw_init_mode_regs(struct ath_hw *ah);
void ar9003_hw_init_mode_gain_regs(struct ath_hw *ah);

/* ---- ar9003_phy.c's ---- */

void ar9003_hw_attach_phy_ops(struct ath_hw *ah);
int ar9003_hw_set_channel(struct ath_hw *ah, struct ath9k_channel *chan);
void ar9003_hw_spur_mitigate(struct ath_hw *ah, struct ath9k_channel *chan);
u32 ar9003_hw_compute_pll_control(struct ath_hw *ah, struct ath9k_channel *chan);
void ar9003_hw_set_channel_regs(struct ath_hw *ah, struct ath9k_channel *chan);
void ar9003_hw_init_bb(struct ath_hw *ah, struct ath9k_channel *chan);
void ar9003_hw_set_chain_masks(struct ath_hw *ah, u8 rx, u8 tx);
int ar9003_hw_process_ini(struct ath_hw *ah, struct ath9k_channel *chan);
void ar9003_hw_set_rfmode(struct ath_hw *ah, struct ath9k_channel *chan);
void ar9003_hw_mark_phy_inactive(struct ath_hw *ah);
void ar9003_hw_set_delta_slope(struct ath_hw *ah, struct ath9k_channel *chan);
bool ar9003_hw_rfbus_req(struct ath_hw *ah);
void ar9003_hw_rfbus_done(struct ath_hw *ah);
void ar9003_hw_do_getnf(struct ath_hw *ah, int16_t nfarray[NUM_NF_READINGS]);
int ar9003_hw_fast_chan_change(struct ath_hw *ah, struct ath9k_channel *chan,
			       u8 *ini_reloaded);
void ar9003_hw_bb_watchdog_config(struct ath_hw *ah);
void ar9003_hw_disable_phy_restart(struct ath_hw *ah);

/* ---- hw-ops.h's: the private operations, the AR9003's ---- */

#define ath9k_hw_mci_is_enabled(ah)		(0)
#define ath9k_hw_rf_set_freq(ah, chan)		ar9003_hw_set_channel(ah, chan)
#define ath9k_hw_spur_mitigate_freq(ah, chan)	ar9003_hw_spur_mitigate(ah, chan)
#define ath9k_hw_init_bb(ah, chan)		ar9003_hw_init_bb(ah, chan)
#define ath9k_hw_set_channel_regs(ah, chan)	ar9003_hw_set_channel_regs(ah, chan)
#define ath9k_hw_process_ini(ah, chan)		ar9003_hw_process_ini(ah, chan)
#define ath9k_hw_set_rfmode(ah, chan)		ar9003_hw_set_rfmode(ah, chan)
#define ath9k_hw_mark_phy_inactive(ah)		ar9003_hw_mark_phy_inactive(ah)
#define ath9k_hw_set_delta_slope(ah, chan)	ar9003_hw_set_delta_slope(ah, chan)
#define ath9k_hw_rfbus_req(ah)			ar9003_hw_rfbus_req(ah)
#define ath9k_hw_rfbus_done(ah)			ar9003_hw_rfbus_done(ah)
#define ath9k_hw_restore_chainmask(ah)		do { } while (0)  /* (the AR5008's alone) */
#define ath9k_hw_do_getnf(ah, nfarray)		ar9003_hw_do_getnf(ah, nfarray)
#define ath9k_hw_init_cal(ah, chan)		ar9003_hw_init_cal_pcoem(ah, chan)
#define ath9k_hw_fast_chan_change(ah, chan, ini_reloaded) \
	ar9003_hw_fast_chan_change(ah, chan, ini_reloaded)
#define ath9k_hw_init_cal_settings(ah)		ar9003_hw_init_cal_settings(ah)
#define ath9k_hw_compute_pll_control(ah, chan)	ar9003_hw_compute_pll_control(ah, chan)
#define ath9k_hw_init_mode_gain_regs(ah)	ar9003_hw_init_mode_gain_regs(ah)

/* ---- ar9003_calib.c's ---- */

void ar9003_hw_init_cal_settings(struct ath_hw *ah);
bool ar9003_hw_init_cal_pcoem(struct ath_hw *ah, struct ath9k_channel *chan);

/* ---- calib.c's ---- */

s16 ath9k_hw_getchan_noise(struct ath_hw *ah, struct ath9k_channel *chan,
			   s16 nf);
void ath9k_hw_start_nfcal(struct ath_hw *ah, bool update);
int ath9k_hw_loadnf(struct ath_hw *ah, struct ath9k_channel *chan);
bool ath9k_hw_getnf(struct ath_hw *ah, struct ath9k_channel *chan);
void ath9k_init_nfcal_hist_buffer(struct ath_hw *ah,
				  struct ath9k_channel *chan);

/* ---- mac.c's and ar9003_mac.c's ---- */

void ath9k_hw_rxena(struct ath_hw *ah);
void ath9k_hw_startpcureceive(struct ath_hw *ah, bool is_scanning);
void ath9k_hw_abortpcurecv(struct ath_hw *ah);
bool ath9k_hw_stopdmarecv(struct ath_hw *ah, bool *reset);
bool ath9k_hw_setrxabort(struct ath_hw *ah, bool set);
void ath9k_hw_kill_interrupts(struct ath_hw *ah);
u32 ath9k_hw_numtxpending(struct ath_hw *ah, u32 q);

#endif
