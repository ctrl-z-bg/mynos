// SPDX-License-Identifier: ISC
/*
 * Copyright (c) 2010 Broadcom Corporation
 */

/* MyNOS: what phy_cmn.c calls of phy_n.c (Linux 7.5's merge window,
 * a79543c1), for brcmsd (mynos-6k1h): the BCM4313's PHY is an LCN PHY,
 * never an N PHY, so phy_cmn.c's ISNPHY() branches are not taken; their
 * calls land here, said once if ever reached. The two power tables'
 * helpers are phy_n.c's as they are (phy_cmn.c's limit calculation
 * calls them under ISNPHY only). */

#include "brcmscompat.h"
#include <brcm_hw_ids.h>
#include <aiutils.h>
#include <chipcommon.h>
#include <pmu.h>
#include <d11.h>
#include <phy_shim.h>
#include "phy_int.h"
#include "phy_hal.h"
#include "phy_radio.h"
#include "phyreg_n.h"

static void nphy_reached(const char *fn)
{
	static int said;

	if (!said++)
		brcms_compat_log(0, "phy: %s reached: an N PHY's, not the BCM4313's LCN PHY (not ported)\n", fn);
}

void wlc_phy_attach_nphy(struct brcms_phy *pi)
{
	(void)pi;
	nphy_reached(__func__);
}

void wlc_phy_antsel_init(struct brcms_phy_pub *ppi, bool lut_init)
{
	(void)ppi;
	(void)lut_init;
	nphy_reached(__func__);
}

void wlc_phy_cal_perical_nphy_run(struct brcms_phy *pi, u8 caltype)
{
	(void)pi;
	(void)caltype;
	nphy_reached(__func__);
}

u16 wlc_phy_classifier_nphy(struct brcms_phy *pi, u16 mask, u16 val)
{
	(void)pi;
	(void)mask;
	(void)val;
	nphy_reached(__func__);
	return 0;
}

void wlc_phy_pa_override_nphy(struct brcms_phy *pi, bool en)
{
	(void)pi;
	(void)en;
	nphy_reached(__func__);
}

int wlc_phy_rssi_compute_nphy(struct brcms_phy *pi, struct d11rxhdr *rxh)
{
	(void)pi;
	(void)rxh;
	nphy_reached(__func__);
	return 0;
}

void wlc_phy_rxcore_setstate_nphy(struct brcms_phy_pub *pih, u8 rxcore_bitmask)
{
	(void)pih;
	(void)rxcore_bitmask;
	nphy_reached(__func__);
}

void wlc_phy_rx_iq_est_nphy(struct brcms_phy *pi, struct phy_iq_est *est,
			    u16 num_samps, u8 wait_time, u8 wait_for_crs)
{
	(void)pi;
	(void)wait_time;
	(void)wait_for_crs;
	memset(est, 0, sizeof(*est) * PHY_CORE_MAX);
	(void)num_samps;
	nphy_reached(__func__);
}

void wlc_phy_switch_radio_nphy(struct brcms_phy *pi, bool on)
{
	(void)pi;
	(void)on;
	nphy_reached(__func__);
}

s16 wlc_phy_tempsense_nphy(struct brcms_phy *pi)
{
	(void)pi;
	nphy_reached(__func__);
	return 0;
}

void wlc_phy_txpower_sromlimit_get_nphy(struct brcms_phy *pi, uint chan,
					u8 *max_pwr, u8 txp_rate_idx)
{
	(void)pi;
	(void)chan;
	(void)txp_rate_idx;
	*max_pwr = 0;
	nphy_reached(__func__);
}

void wlc_phy_txpwr_papd_cal_nphy(struct brcms_phy *pi)
{
	(void)pi;
	nphy_reached(__func__);
}

void
wlc_phy_ofdm_to_mcs_powers_nphy(u8 *power, u8 rate_mcs_start,
				u8 rate_mcs_end, u8 rate_ofdm_start)
{
	u8 rate1, rate2;

	rate2 = rate_ofdm_start;
	for (rate1 = rate_mcs_start; rate1 <= rate_mcs_end - 1; rate1++) {
		power[rate1] = power[rate2];
		rate2 += (rate1 == rate_mcs_start) ? 2 : 1;
	}
	power[rate_mcs_end] = power[rate_mcs_end - 1];
}

void
wlc_phy_mcs_to_ofdm_powers_nphy(u8 *power, u8 rate_ofdm_start,
				u8 rate_ofdm_end, u8 rate_mcs_start)
{
	u8 rate1, rate2;

	for (rate1 = rate_ofdm_start, rate2 = rate_mcs_start;
	     rate1 <= rate_ofdm_end; rate1++, rate2++) {
		power[rate1] = power[rate2];
		if (rate1 == rate_ofdm_start)
			power[++rate1] = power[rate2];
	}
}

