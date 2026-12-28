/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* MyNOS: brcmsmac's debug.h, its macros onto brcmsd's log
   (brcms_compat_log): errors and warnings said, information into the
   record (/var/hwinfo/<processor>/brcms.txt), the per-frame debugging
   (RX, TX, interrupts, DMA, HT) there only with the switch brcmsdebug.
   No debugfs. */

#ifndef _BRCMS_DEBUG_H_
#define _BRCMS_DEBUG_H_

#include "brcmscompat.h"
#include "main.h"
#include "mac80211_if.h"

#define brcms_dbg(core, l, f, a...)	((void)(core), brcms_compat_log(3, f, ##a))
#define brcms_info(core, f, a...)	((void)(core), brcms_compat_log(2, f, ##a))
#define brcms_warn(core, f, a...)	((void)(core), brcms_compat_log(1, f, ##a))
#define brcms_err(core, f, a...)	((void)(core), brcms_compat_log(0, f, ##a))
#define brcms_crit(core, f, a...)	((void)(core), brcms_compat_log(0, f, ##a))

#define brcms_dbg_info(core, f, a...)		((void)(core), brcms_compat_log(2, f, ##a))
#define brcms_dbg_mac80211(core, f, a...)	((void)(core), brcms_compat_log(2, f, ##a))
#define brcms_dbg_rx(core, f, a...)		brcms_dbg(core, BRCM_DL_RX, f, ##a)
#define brcms_dbg_tx(core, f, a...)		brcms_dbg(core, BRCM_DL_TX, f, ##a)
#define brcms_dbg_int(core, f, a...)		brcms_dbg(core, BRCM_DL_INT, f, ##a)
#define brcms_dbg_dma(core, f, a...)		brcms_dbg(core, BRCM_DL_DMA, f, ##a)
#define brcms_dbg_ht(core, f, a...)		brcms_dbg(core, BRCM_DL_HT, f, ##a)

struct brcms_pub;
static inline void brcms_debugfs_init(void) { }
static inline void brcms_debugfs_exit(void) { }
static inline void brcms_debugfs_attach(struct brcms_pub *drvr) { (void)drvr; }
static inline void brcms_debugfs_detach(struct brcms_pub *drvr) { (void)drvr; }
static inline void brcms_debugfs_create_files(struct brcms_pub *drvr) { (void)drvr; }

#endif /* _BRCMS_DEBUG_H_ */
