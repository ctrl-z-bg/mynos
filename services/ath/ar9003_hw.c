/* MyNOS: Linux's drivers/net/wireless/ath/ath9k/ar9003_hw.c (Linux
   7.4-rc7, 93204efc, 2026-12-17), the AR9485's part (athd,
   mynos-u03m): its initial values chosen (ar9003_hw_init_mode_regs), its
   TX and RX gain tables as the EEPROM's txrxgain says. The other chips'
   branches are left out: athd's stage 2 runs on the AR9485 alone.

   The tables ar9485_initvals.h borrows, ar9331_1p1_mac_postamble and
   ar9300_2p2_baseband_core_txfir_coeff_japan_2484, are copied here from
   Linux's ar9330_1p1_initvals.h and ar9003_2p2_initvals.h, whose notice
   is the one below. */
/*
 * Copyright (c) 2008-2011 Atheros Communications Inc.
 * Copyright (c) 2010-2011 Atheros Communications Inc.
 * Copyright (c) 2011-2012 Qualcomm Atheros Inc.
 *
 * Permission to use, copy, modify, and/or distribute this software for any
 * purpose with or without fee is hereby granted, provided that the above
 * copyright notice and this permission notice appear in all copies.
 *
 * THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
 * WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
 * MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
 * ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
 * WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
 * ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
 * OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
 */

#include "athhw.h"

/* (ar9330_1p1_initvals.h's) */
static const u32 ar9331_1p1_mac_postamble[][5] = {
	/* Addr      5G_HT20     5G_HT40     2G_HT40     2G_HT20   */
	{0x00001030, 0x00000230, 0x00000460, 0x000002c0, 0x00000160},
	{0x00001070, 0x00000168, 0x000002d0, 0x00000318, 0x0000018c},
	{0x000010b0, 0x00000e60, 0x00001cc0, 0x00007c70, 0x00003e38},
	{0x00008014, 0x03e803e8, 0x07d007d0, 0x10801600, 0x08400b00},
	{0x0000801c, 0x128d8027, 0x128d804f, 0x12e00057, 0x12e0002b},
	{0x00008120, 0x08f04800, 0x08f04800, 0x08f04810, 0x08f04810},
	{0x000081d0, 0x00003210, 0x00003210, 0x0000320a, 0x0000320a},
	{0x00008318, 0x00003e80, 0x00007d00, 0x00006880, 0x00003440},
};

/* (ar9003_2p2_initvals.h's) */
static const u32 ar9300_2p2_baseband_core_txfir_coeff_japan_2484[][2] = {
	/* Addr      allmodes  */
	{0x0000a398, 0x00000000},
	{0x0000a39c, 0x6f7f0301},
	{0x0000a3a0, 0xca9228ee},
};

/* (the AR9485's tables athd does not choose: its XLNA RX gain, the
   high-power TX gains, are kept as Linux has them) */
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-const-variable"
#include "ar9485_initvals.h"
#pragma GCC diagnostic pop

/* General hardware code for the AR9003 hadware family */

/*
 * The AR9003 family uses a new INI format (pre, core, post
 * arrays per subsystem). This provides support for the
 * AR9003 2.2 chipsets.
 */
void ar9003_hw_init_mode_regs(struct ath_hw *ah)
{
	/* (AR_SREV_9485_11_OR_LATER: the AR9485 1.1, macRev 1) */
	/* mac */
	INIT_INI_ARRAY(&ah->iniMac[ATH_INI_CORE],
			ar9485_1_1_mac_core);
	INIT_INI_ARRAY(&ah->iniMac[ATH_INI_POST],
			ar9485_1_1_mac_postamble);

	/* bb */
	INIT_INI_ARRAY(&ah->iniBB[ATH_INI_PRE], ar9485_1_1);
	INIT_INI_ARRAY(&ah->iniBB[ATH_INI_CORE],
			ar9485_1_1_baseband_core);
	INIT_INI_ARRAY(&ah->iniBB[ATH_INI_POST],
			ar9485_1_1_baseband_postamble);

	/* radio */
	INIT_INI_ARRAY(&ah->iniRadio[ATH_INI_CORE],
			ar9485_1_1_radio_core);
	INIT_INI_ARRAY(&ah->iniRadio[ATH_INI_POST],
			ar9485_1_1_radio_postamble);

	/* soc */
	INIT_INI_ARRAY(&ah->iniSOC[ATH_INI_PRE],
			ar9485_1_1_soc_preamble);

	/* rx/tx gain */
	INIT_INI_ARRAY(&ah->iniModesRxGain,
			ar9485Common_wo_xlna_rx_gain_1_1);
	INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485_modes_lowest_ob_db_tx_gain_1_1);

	/* Japan 2484 Mhz CCK */
	INIT_INI_ARRAY(&ah->iniCckfirJapan2484,
		       ar9485_1_1_baseband_core_txfir_coeff_japan_2484);

	if (ah->config.pll_pwrsave & AR_PCIE_PLL_PWRSAVE_CONTROL) {
		INIT_INI_ARRAY(&ah->iniPcieSerdes,
			       ar9485_1_1_pll_on_cdr_on_clkreq_disable_L1);
		INIT_INI_ARRAY(&ah->iniPcieSerdesLowPower,
			       ar9485_1_1_pll_on_cdr_on_clkreq_disable_L1);
	} else {
		INIT_INI_ARRAY(&ah->iniPcieSerdes,
			       ar9485_1_1_pcie_phy_clkreq_disable_L1);
		INIT_INI_ARRAY(&ah->iniPcieSerdesLowPower,
			       ar9485_1_1_pcie_phy_clkreq_disable_L1);
	}
}

/* ar9003_tx_gain_table_mode0 to mode7 and ar9003_tx_gain_table_apply,
   the AR9485's lines: its table for each of the EEPROM's TX gain modes
   (mode 7 has none, and keeps what ar9003_hw_init_mode_regs set, as
   Linux does) */
static void ar9003_tx_gain_table_apply(struct ath_hw *ah)
{
	int idx = ar9003_hw_get_tx_gain_idx(ah);

	if (idx >= 8)
		idx = 0;

	switch (idx) {
	case 0:
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485_modes_lowest_ob_db_tx_gain_1_1);
		break;
	case 1:
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485Modes_high_ob_db_tx_gain_1_1);
		break;
	case 2:
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485Modes_low_ob_db_tx_gain_1_1);
		break;
	case 3:
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485Modes_high_power_tx_gain_1_1);
		break;
	case 4:
		/* (Linux takes the AR9300's mixed table here, for every
		   chip without its own: athd keeps the AR9485's lowest) */
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485_modes_lowest_ob_db_tx_gain_1_1);
		break;
	case 5:
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485Modes_green_ob_db_tx_gain_1_1);
		break;
	case 6:
		INIT_INI_ARRAY(&ah->iniModesTxGain,
			ar9485Modes_green_spur_ob_db_tx_gain_1_1);
		break;
	default:
		break;
	}
}

/* ar9003_rx_gain_table_mode0 to mode3 and ar9003_rx_gain_table_apply,
   the AR9485's lines (modes 2 and 3 have none for it) */
static void ar9003_rx_gain_table_apply(struct ath_hw *ah)
{
	switch (ar9003_hw_get_rx_gain_idx(ah)) {
	case 0:
	default:
		INIT_INI_ARRAY(&ah->iniModesRxGain,
			       ar9485_common_rx_gain_1_1);
		break;
	case 1:
		INIT_INI_ARRAY(&ah->iniModesRxGain,
			ar9485Common_wo_xlna_rx_gain_1_1);
		break;
	case 2:
	case 3:
		break;
	}
}

/* set gain table pointers according to values read from the eeprom */
void ar9003_hw_init_mode_gain_regs(struct ath_hw *ah)
{
	ar9003_tx_gain_table_apply(ah);
	ar9003_rx_gain_table_apply(ah);
}
