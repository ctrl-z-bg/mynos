/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  In place of Linux's brcmsmac/mac80211_if.c (Linux 7.5's merge window,
  a79543c1, 2026-12-24), which ties brcmsmac to mac80211: its channel and
  rate tables, ieee_hw_rate_init, the start (brcms_ops_start and
  brcms_ops_add_interface's station part), brcms_dpc, the timers, the
  firmware's loading and checks (brcms_request_fw, brcms_ucode_init_buf,
  brcms_ucode_init_uint, brcms_check_firmwares) and the small calls
  main.c makes of it, theirs where the code is theirs. Its notice:

  Copyright (c) 2010 Broadcom Corporation
  Copyright (c) 2013 Hauke Mehrtens <hauke@hauke-m.de>

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY
  SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION
  OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN
  CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
*/

/*
 * brcmsd: a PC's Broadcom Wi-Fi, the BCM4313 (14e4:4727): the Samsung
 * 305U's (subsystem 185f:051a), 802.11n 1x1, an LCN PHY, its antenna
 * shared with a Broadcom Bluetooth (on USB, 0a5c:219c). Linux's
 * brcmsmac ported (mynos-6k1h): a soft MAC whose 802.11 core runs
 * Broadcom's microcode (bcm43xx-0.fw and bcm43xx_hdr-0.fw: linux-firmware,
 * Broadcom's licence; not MyNOS's, the stick's /usr/local/firmware/wifi),
 * on the AI backplane (bcma.c: Linux's drivers/bcma), the host programming
 * the MAC, the LCN PHY and its radio (phy/) and moving frames through the
 * DMA rings (dma.c). mac80211 is sta.c's station (../wifi), brcmsmac's
 * calls to it answered here. Polled, as athd and rt2860d: no interrupt
 * (INTx off), brcmsmac's interrupt status read and its second level
 * (brcms_c_dpc) run from sta.c's thread, its timers (the watchdog: the
 * PHY's calibrations) from the same polls.
 *
 * The stages of mynos-6k1h:
 *   1. the card on PCI (../wifi/wpci.c); the backplane (bcma.c): the
 *      chip's ID, revision and package, the cores in its enumeration
 *      ROM, ChipCommon and the PMU (the BCM4313's resources, its 12 mA
 *      LED drive), the PCIe core (its SERDES workarounds), the SPROM or
 *      OTP read (only read); brcms_c_attach (main.c): the 802.11 core
 *      out of reset, the chip checked, the board's flags (the
 *      Bluetooth-shared front end among them), the LCN PHY and its radio
 *      attached, the DMA rings; the microcode read and checked
 *      (ucode_loader.c's tags); brcms_c_up: the PLL and clocks, the PCIe
 *      core up, the core reset, the microcode loaded and running, the
 *      PHY's init and calibration on channel 1, the MAC enabled;
 *   2. a passive scan of channels 1 to 13 (brcms_c_set_channel, the
 *      receive filter taking every beacon), the networks by channel,
 *      signal and security (sta.c);
 *   3. joining (sta.c: probe, authentication, association, WPA2-PSK by
 *      ../wifi/wpa.c), CCMP on the host (../iwm/ccmp.c: no key in the
 *      chip), legacy rates (1 to 54 Mb/s: brcmsmac's TX header from a
 *      primary rate and a fallback, its TX status saying acknowledged or
 *      not), netd's frames over wifi/1;
 *   4. the link said each 10 s (sta.c's lines, then this driver's: the
 *      rings, the microcode's counters, the PHY's power and watchdog).
 * Each step logged ("brcmsd: "), and into /var/hwinfo/<processor>/
 * brcms.txt with the PCI configuration, the cores, the SPROM's words
 * (the MAC address's own part hidden), the microcode's tags and
 * version, the registers after each stage. Neither other people's
 * networks' names and addresses nor the card's own address are logged
 * (its maker's part only). Without such a card it ends at once (no
 * device). The switches (/etc/drivers): brcmsdebug, brcmsmac's debugging
 * lines into the record (each frame's: slow); brcmsnokill, the RF
 * disable input not obeyed; brcmsnops, the PCIe core's power save left
 * as it is (bcma_core_pci_power_save not called).
 *
 * Round 24 (the 305U): every stage up, the scan fine, the joins not: the
 * frames given stayed in FIFO 3 for seconds, the microcode's own TX
 * counter still for whole joins, then a few sent at once (acknowledged,
 * no retry: the radio's path is good), the access point answering stale
 * ones (its deauthentications, reason 6). What holds the transmitter is
 * looked for from round 25 on: at each join's step and each 10 s the
 * record gets the MAC (maccontrol's bits by name, the interrupts, the
 * PSM's state), FIFO 3 (its DMA engine's state and descriptors against
 * dma.c's), the microcode's counters and its EDCF state, the medium
 * (carrier sense sampled in phydebug, the IFS block, the noise), the
 * Bluetooth lines (ChipCommon's GPIOs, the PSM's, the host flags), the
 * TX power (target, limits, the LCN PHY's index), each frame's time
 * from queued to its status; the log a summary. The variants, each a
 * switch read at each join (tests/hwround's brcms_each cycles them):
 *   brcmsgpio56  GPIOs 5 and 6 to the 802.11 core as outputs:
 *                brcmsmac sets MHF5_4313_GPIOCTRL for a BT combo board
 *                from P250 (this one: the microcode's psm_gpio_out had
 *                bit 6 up), and never routes those pins to the core
 *                (gpiocontrol 0, psm_gpio_oe 0 in round 24); Broadcom's
 *                own wl, as remembered (si_btcombo_p250_4313_war, "WL/BT
 *                control for 4313 btcombo boards >= P250"; no source of
 *                it here to check), gives them to the core as outputs
 *   brcmsbtc     that, and the microcode's 2-wire coexistence: GPIO 7
 *                (the Bluetooth's line in) and 8 (ours out) to the core,
 *                MHF1's BT coexistence flag (b43's and Broadcom's)
 *   brcmsbtpull  GPIO 7 (the Bluetooth's line in, high in round 24)
 *                pulled down, ChipCommon's pull-up on it off: if nothing
 *                drives it (the Bluetooth has no driver here: never
 *                reset over USB, as Linux's btusb does), it reads low
 *   brcmsawake   the MAC never suspended between joins, kept awake (a
 *                wake override), the PCIe core's power save off
 *   brcmskick    a frame waiting 200 ms without its status: the MAC
 *                suspended and enabled again (does that free it?)
 *   brcmsfresh   the chip brought down and up before each join: empty
 *                FIFOs, fresh calibrations
 * Next: HT (the A-MPDUs brcmsmac's ampdu.c sends, the block acks it
 * answers), the chip's keys, power save, the interrupt.
 */

#include "brcmscompat.h"
#include <time.h>
#include "linux/bcma/bcma.h"
#include "bcma_private.h"
#include <brcm_hw_ids.h>
#include <chipcommon.h>
#include "types.h"
#include "pub.h"
#include "main.h"
#include "d11.h"
#include "aiutils.h"
#include "ucode_loader.h"
#include "mac80211_if.h"
#include "debug.h"
#include "phy/phy_hal.h"
#include "phy/phy_int.h"
#include "dma.h"
#include <mynos.h>
#include <mynos_virtio.h>
#include "sta.h"
#include "wpci.h"

#define say sta_say
#define note sta_note
#define now_us sta_now_us

#define FW_DIR "/usr/local/firmware/wifi"

static struct wpci pc;
static struct pci_dev pdev;
static struct bcma_bus bus;
static struct brcms_info wl;
static struct brcms_c_info * wlc;
static struct bcma_device * d11;

/* the switches (read at the start): brcmsdebug, brcmsnokill, brcmsnops */
static int opt_debug, opt_nokill, opt_nops;

static int switch_on(const char * name)
{ return mynos_switch(name, NULL, 0) != NULL; }

/* ---- the log: brcmsmac's and bcma's lines ---- */

/* each format's lines: an error's or a warning's said 5 times, then
   counted, into the record at the 10th, 100th, 1000th...; information
   (the record's) 20 times, then the same (brcms_c_watchdog says one
   each second) */
static struct { const char * fmt; unsigned n; } said[160];
static unsigned said_more, warns;

static int power_of_ten(unsigned n)
{
  while (n >= 10 && n % 10 == 0) n /= 10;
  return n == 1;
}

void brcms_compat_log(int level, const char * fmt, ...)
{
  char line[300];
  va_list ap;
  int n, i;
  unsigned k = 0, lim = level >= 2 ? 20 : 5;
  if (level >= 3 && !opt_debug) return;
  for (i = 0; i < (int)ARRAY_SIZE(said) && said[i].fmt && said[i].fmt != fmt; i++) ;
  if (i < (int)ARRAY_SIZE(said)) {
    said[i].fmt = fmt;
    k = ++said[i].n;
  }
  if (k > lim) {
    said_more++;
    if (!power_of_ten(k)) return;
  }
  va_start(ap, fmt);
  vsnprintf(line, sizeof line, fmt, ap);
  va_end(ap);
  n = (int)strlen(line);
  while (n > 0 && line[n - 1] == '\n') line[--n] = 0;
  if (k > lim) { note("%s%s (the %uth time)", level == 1 ? "warning: " : "", line, k); return; }
  if (level >= 2) { note("%s%s", line, k == lim ? " (the 20th time: the next ones counted)" : ""); return; }
  say("%s%s%s", level ? "warning: " : "", line, k == lim ? " (the 5th time: the next ones counted, into the record at the 10th, 100th...)" : "");
}

int brcms_compat_warn(const char * file, int line, const char * cond)
{
  static struct { const char * file; int line; } seen[64];
  int i;
  warns++;
  for (i = 0; i < 64 && seen[i].file; i++)
    if (seen[i].file == file && seen[i].line == line) return 1;
  if (i < 64) { seen[i].file = file; seen[i].line = line; }
  say("warning: %s (%s:%d)", cond, file, line);
  return 1;
}

long long brcms_compat_now_us(void)
{
  return now_us();
}

void brcms_compat_udelay(unsigned long us)
{
  long long end = now_us() + (long long)us;
  if (us >= 2000) { mynos_sleep(us); return; }
  while (now_us() < end) ;
}

/* ---- PCI configuration ---- */

int pci_read_config_dword(struct pci_dev * d, int where, u32 * val)
{
  *val = pci_read32(d->bus, d->devfn_dev, d->devfn_fn, where);
  return 0;
}

int pci_write_config_dword(struct pci_dev * d, int where, u32 val)
{
  pci_write32(d->bus, d->devfn_dev, d->devfn_fn, where, val);
  return 0;
}

/* ---- DMA: coherent memory (the rings) and the sk_buffs' slots ---- */

static struct { u8 * va; unsigned long pa; size_t size; } coh[16];
static int ncoh;
static unsigned long coh_bytes;

/* the chip's PCIe DMA reaches the first 4 GB (dma.c puts its own flag
   in the descriptors' high word) */
static int below_4g(unsigned long pa, size_t size)
{
  return (uint64_t)pa + size <= 0x100000000ULL;
}

void * dma_alloc_coherent(struct device * d, size_t size, dma_addr_t * pa, gfp_t f)
{
  unsigned long p;
  int pages = (int)((size + 4095) / 4096);
  u8 * va;
  (void)d;
  (void)f;
  if (ncoh >= (int)ARRAY_SIZE(coh)) { say("DMA: more than %d coherent areas asked", ncoh); return NULL; }
  va = mynos_dmaAlloc(pages, &p);
  if (!va) { say("DMA: no %d pages of DMA memory", pages); return NULL; }
  if (!below_4g(p, size)) { say("DMA: memory at %lx, past 4 GB: out of the chip's reach", p); return NULL; }
  coh[ncoh].va = va;
  coh[ncoh].pa = p;
  coh[ncoh].size = (size_t)pages * 4096;
  ncoh++;
  coh_bytes += (unsigned long)pages * 4096;
  *pa = p;
  note("DMA: %zu bytes of coherent memory at %08lx", size, p);
  return va;
}

void dma_free_coherent(struct device * d, size_t size, void * va, dma_addr_t pa)
{
  (void)d;
  (void)size;
  (void)va;
  (void)pa;                                     /* (freed when the process ends; dma_ringalloc frees one to align another) */
}

#define NSLOTS 192
static u8 * pool;
static unsigned long pool_pa;
static struct sk_buff skbs[NSLOTS];
static int free_slot[NSLOTS], nfree, skb_most, skb_none, skb_bad_free, map_bad;
/* the frames given to the chip and not given back yet (its status, or
   reclaimed): when each was given, 0 for a slot not in flight */
static long long inflight_t[NSLOTS];

static int pool_init(void)
{
  int i;
  pool = mynos_dmaAlloc(NSLOTS * BRCMS_SKB_SLOT / 4096, &pool_pa);
  if (!pool) { say("DMA: no memory for %d buffers of %d bytes", NSLOTS, BRCMS_SKB_SLOT); return -1; }
  if (!below_4g(pool_pa, NSLOTS * BRCMS_SKB_SLOT)) { say("DMA: the buffers at %lx, past 4 GB: out of the chip's reach", pool_pa); return -1; }
  for (i = 0; i < NSLOTS; i++) { free_slot[i] = NSLOTS - 1 - i; skbs[i].slot = -1; }
  nfree = NSLOTS;
  note("DMA: %d buffers of %d bytes at %08lx", NSLOTS, BRCMS_SKB_SLOT, pool_pa);
  return 0;
}

struct sk_buff * dev_alloc_skb(unsigned int len)
{
  struct sk_buff * s;
  int i;
  if (len + NET_SKB_PAD > BRCMS_SKB_SLOT) { brcms_compat_log(0, "an sk_buff of %u bytes asked: larger than a slot", len); return NULL; }
  if (!nfree) { skb_none++; return NULL; }
  i = free_slot[--nfree];
  s = &skbs[i];
  memset(s, 0, sizeof *s);
  s->slot = i;
  s->head = pool + (size_t)i * BRCMS_SKB_SLOT;
  s->end = s->head + BRCMS_SKB_SLOT;
  s->head_pa = pool_pa + (unsigned long)i * BRCMS_SKB_SLOT;
  s->data = s->head + NET_SKB_PAD;
  s->len = 0;
  if (NSLOTS - nfree > skb_most) skb_most = NSLOTS - nfree;
  return s;
}

void dev_kfree_skb_any(struct sk_buff * s)
{
  if (!s) return;
  if (s->slot < 0 || s->slot >= NSLOTS || &skbs[s->slot] != s || nfree >= NSLOTS) { skb_bad_free++; return; }
  inflight_t[s->slot] = 0;
  free_slot[nfree++] = s->slot;
  s->slot = -1;
}

/* the frames waiting for their status: how many, since when the oldest
   (0: none) */
static long long oldest_waiting(int * n)
{
  long long t = 0;
  int i, k = 0;
  for (i = 0; i < NSLOTS; i++)
    if (inflight_t[i]) { k++; if (!t || inflight_t[i] < t) t = inflight_t[i]; }
  if (n) *n = k;
  return t;
}

dma_addr_t dma_map_single(struct device * d, void * va, size_t size, enum dma_data_direction dir)
{
  u8 * p = (u8 *)va;
  int i;
  (void)d;
  (void)dir;
  if (p >= pool && p + size <= pool + (size_t)NSLOTS * BRCMS_SKB_SLOT) return pool_pa + (unsigned long)(p - pool);
  for (i = 0; i < ncoh; i++)
    if (p >= coh[i].va && p + size <= coh[i].va + coh[i].size) return coh[i].pa + (unsigned long)(p - coh[i].va);
  if (map_bad++ < 3) say("DMA: a buffer outside the DMA memory mapped (%zu bytes)", size);
  return 0;
}

/* ---- the timers (brcms_init_timer's, polled) ---- */

static unsigned timers_fired;

struct brcms_timer * brcms_init_timer(struct brcms_info * w, void (*fn)(void * arg), void * arg, const char * name)
{
  struct brcms_timer * t = kzalloc(sizeof *t, GFP_ATOMIC);
  (void)name;
  if (!t) return NULL;
  t->wl = w;
  t->fn = fn;
  t->arg = arg;
  t->next = w->timers;
  w->timers = t;
  return t;
}

void brcms_add_timer(struct brcms_timer * t, uint ms, int periodic)
{
  t->ms = ms;
  t->periodic = (bool)periodic;
  t->set = true;
  t->due = now_us() + (long long)ms * 1000;
}

bool brcms_del_timer(struct brcms_timer * t)
{
  t->set = false;
  return true;
}

void brcms_free_timer(struct brcms_timer * t)
{
  struct brcms_timer ** p;
  for (p = &t->wl->timers; *p; p = &(*p)->next)
    if (*p == t) { *p = t->next; kfree(t); return; }
}

/* the timers due fired (_brcms_timer's: a periodic one set again
   first); a timer's function may add or delete timers: the list walked
   again after each */
static void run_timers(void)
{
  struct brcms_timer * t;
  long long now = now_us();
  int guard = 0, again = 1;
  while (again && guard++ < 16) {
    again = 0;
    for (t = wl.timers; t; t = t->next)
      if (t->set && now >= t->due) {
        if (t->periodic) t->due = now + (long long)t->ms * 1000;
        else t->set = false;
        timers_fired++;
        t->fn(t->arg);
        again = 1;
        break;
      }
  }
}

/* ---- what main.c calls of mac80211_if.c ---- */

static int fatal_errors, need_restart;

void brcms_txflowcontrol(struct brcms_info * w, struct brcms_if * wlif, bool state, int prio)
{
  (void)w;
  (void)wlif;
  (void)state;
  (void)prio;
  brcms_compat_log(0, "Shouldn't be here %s", __func__);
}

uint brcms_reset(struct brcms_info * w)
{
  brcms_dbg_info(w->wlc->hw->d11core, "Resetting wl%d\n", w->pub->unit);
  brcms_c_reset(w->wlc);

  /* dpc will not be rescheduled */
  w->resched = false;

  /* inform publicly that interface is down */
  w->pub->up = false;

  return 0;
}

void brcms_init(struct brcms_info * w)
{
  brcms_dbg_info(w->wlc->hw->d11core, "Initializing wl%d\n", w->pub->unit);
  brcms_reset(w);
  brcms_c_init(w->wlc, w->mute_tx);
}

/* (mac80211's ieee80211_restart_hw: the start done again at the next
   channel set) */
void brcms_fatal_error(struct brcms_info * w)
{
  fatal_errors++;
  say("fatal error (brcms_fatal_error, %d so far): the chip reset, started again at the next channel set", fatal_errors);
  brcms_reset(w);
  need_restart = 1;
}

void brcms_intrson(struct brcms_info * w) { brcms_c_intrson(w->wlc); }
u32 brcms_intrsoff(struct brcms_info * w) { return brcms_c_intrsoff(w->wlc); }
void brcms_intrsrestore(struct brcms_info * w, u32 macintmask) { brcms_c_intrsrestore(w->wlc, macintmask); }

int brcms_up(struct brcms_info * w)
{
  if (w->pub->up) return 0;
  return brcms_c_up(w->wlc);
}

void brcms_down(struct brcms_info * w)
{
  brcms_c_down(w->wlc);
}

bool brcms_rfkill_set_hw_state(struct brcms_info * w)
{
  return brcms_c_check_radio_disabled(w->wlc);
}

/* ---- the firmware (mac80211_if.c's) ---- */

struct firmware_hdr {
  __le32 offset;
  __le32 len;
  __le32 idx;
};

int brcms_ucode_init_buf(struct brcms_info *wl, void **pbuf, u32 idx)
{
	int i, entry;
	const u8 *pdata;
	struct firmware_hdr *hdr;
	for (i = 0; i < wl->fw.fw_cnt; i++) {
		hdr = (struct firmware_hdr *)wl->fw.fw_hdr[i]->data;
		for (entry = 0; entry < wl->fw.hdr_num_entries[i];
		     entry++, hdr++) {
			u32 len = le32_to_cpu(hdr->len);
			if (le32_to_cpu(hdr->idx) == idx) {
				pdata = wl->fw.fw_bin[i]->data +
					le32_to_cpu(hdr->offset);
				*pbuf = kvmemdup(pdata, len, GFP_KERNEL);
				if (*pbuf == NULL)
					return -ENOMEM;
				return 0;
			}
		}
	}
	brcms_err(wl->wlc->hw->d11core,
		  "ERROR: ucode buf tag:%d can not be found!\n", idx);
	*pbuf = NULL;
	return -ENODATA;
}

int brcms_ucode_init_uint(struct brcms_info *wl, size_t *n_bytes, u32 idx)
{
	int i, entry;
	const u8 *pdata;
	struct firmware_hdr *hdr;
	for (i = 0; i < wl->fw.fw_cnt; i++) {
		hdr = (struct firmware_hdr *)wl->fw.fw_hdr[i]->data;
		for (entry = 0; entry < wl->fw.hdr_num_entries[i];
		     entry++, hdr++) {
			if (le32_to_cpu(hdr->idx) == idx) {
				pdata = wl->fw.fw_bin[i]->data +
					le32_to_cpu(hdr->offset);
				if (le32_to_cpu(hdr->len) != 4) {
					brcms_err(wl->wlc->hw->d11core,
						  "ERROR: fw hdr len\n");
					return -ENOMSG;
				}
				*n_bytes = le32_to_cpu(*((__le32 *) pdata));
				return 0;
			}
		}
	}
	brcms_err(wl->wlc->hw->d11core,
		  "ERROR: ucode tag:%d can not be found!\n", idx);
	return -ENOMSG;
}

void brcms_ucode_free_buf(void *p)
{
	kvfree(p);
}

int brcms_check_firmwares(struct brcms_info *wl)
{
	int i;
	int entry;
	int rc = 0;
	const struct firmware *fw;
	const struct firmware *fw_hdr;
	struct firmware_hdr *ucode_hdr;
	for (i = 0; i < MAX_FW_IMAGES && rc == 0; i++) {
		fw =  wl->fw.fw_bin[i];
		fw_hdr = wl->fw.fw_hdr[i];
		if (fw == NULL && fw_hdr == NULL) {
			break;
		} else if (fw == NULL || fw_hdr == NULL) {
			wiphy_err(wl->wiphy, "%s: invalid bin/hdr fw\n",
				  __func__);
			rc = -EBADF;
		} else if (fw_hdr->size % sizeof(struct firmware_hdr)) {
			wiphy_err(wl->wiphy, "%s: non integral fw hdr file "
				"size %zu/%zu\n", __func__, fw_hdr->size,
				sizeof(struct firmware_hdr));
			rc = -EBADF;
		} else if (fw->size < MIN_FW_SIZE || fw->size > MAX_FW_SIZE) {
			wiphy_err(wl->wiphy, "%s: out of bounds fw file size %zu\n",
				  __func__, fw->size);
			rc = -EBADF;
		} else {
			/* check if ucode section overruns firmware image */
			ucode_hdr = (struct firmware_hdr *)fw_hdr->data;
			for (entry = 0; entry < wl->fw.hdr_num_entries[i] &&
			     !rc; entry++, ucode_hdr++) {
				if (le32_to_cpu(ucode_hdr->offset) +
				    le32_to_cpu(ucode_hdr->len) >
				    fw->size) {
					wiphy_err(wl->wiphy,
						  "%s: conflicting bin/hdr\n",
						  __func__);
					rc = -EBADF;
				}
			}
		}
	}
	if (rc == 0 && wl->fw.fw_cnt != i) {
		wiphy_err(wl->wiphy, "%s: invalid fw_cnt=%d\n", __func__,
			wl->fw.fw_cnt);
		rc = -EBADF;
	}
	return rc;
}

/* a file read whole: its bytes (malloc's), or NULL (said) */
static u8 * read_file(const char * name, size_t * size)
{
  char path[128];
  FILE * f;
  long n;
  u8 * b;
  snprintf(path, sizeof path, FW_DIR "/%s", name);
  f = fopen(path, "rb");
  if (!f) {
    say("no %s: the microcode (linux-firmware's brcm/%s, Broadcom's licence) belongs there; tools/make-usb-pc.sh puts it on the stick",
        path, name);
    return NULL;
  }
  fseek(f, 0, SEEK_END);
  n = ftell(f);
  fseek(f, 0, SEEK_SET);
  if (n <= 0 || n > 1 << 20) { fclose(f); say("%s: %ld bytes, not a microcode file", path, n); return NULL; }
  b = malloc((size_t)n);
  if (!b || fread(b, 1, (size_t)n, f) != (size_t)n) { fclose(f); free(b); say("%s: not read", path); return NULL; }
  fclose(f);
  *size = (size_t)n;
  return b;
}

/* brcms_request_fw: the two files (bcm43xx-0.fw, its table
   bcm43xx_hdr-0.fw), the microcode's parts taken by their tags
   (brcms_ucode_data_init), the files let go */
static int request_fw(void)
{
  static struct firmware bin, hdr;
  struct firmware_hdr * h;
  size_t nb = 0, nh = 0;
  u8 * b = read_file("bcm43xx-0.fw", &nb), * hd;
  unsigned k;
  int status;
  if (!b) return -1;
  hd = read_file("bcm43xx_hdr-0.fw", &nh);
  if (!hd) { free(b); return -1; }
  bin.data = b;
  bin.size = nb;
  hdr.data = hd;
  hdr.size = nh;
  memset(&wl.fw, 0, sizeof wl.fw);
  wl.fw.fw_bin[0] = &bin;
  wl.fw.fw_hdr[0] = &hdr;
  wl.fw.hdr_num_entries[0] = (u32)(nh / sizeof(struct firmware_hdr));
  wl.fw.fw_cnt = 1;
  note("-- the microcode's table (bcm43xx_hdr-0.fw): %u entries --", wl.fw.hdr_num_entries[0]);
  for (k = 0, h = (struct firmware_hdr *)hd; k < wl.fw.hdr_num_entries[0]; k++, h++)
    note("tag %2u: %6u bytes at %6u", le32_to_cpu(h->idx), le32_to_cpu(h->len), le32_to_cpu(h->offset));
  status = brcms_ucode_data_init(&wl, &wl.ucode);
  memset(wl.fw.fw_bin, 0, sizeof wl.fw.fw_bin);  /* (brcms_release_fw: the parts were copied) */
  memset(wl.fw.fw_hdr, 0, sizeof wl.fw.fw_hdr);
  free(b);
  free(hd);
  if (status < 0) {
    say("the microcode's files are not what brcmsmac reads (brcms_ucode_data_init: %d): bcm43xx-0.fw %zu bytes, bcm43xx_hdr-0.fw %zu bytes",
        status, nb, nh);
    return -1;
  }
  say("microcode: bcm43xx-0.fw %zu bytes, %u parts in bcm43xx_hdr-0.fw; the LCN PHY's %zu bytes, its BOM version %u.%u",
      nb, wl.fw.hdr_num_entries[0], wl.ucode.bcm43xx_24_lcnsz,
      wl.ucode.bcm43xx_bommajor ? *wl.ucode.bcm43xx_bommajor : 0, wl.ucode.bcm43xx_bomminor ? *wl.ucode.bcm43xx_bomminor : 0);
  return 0;
}

/* ---- mac80211's tables (mac80211_if.c's) ---- */

#define CHAN2GHZ(channel, frequency, chflags)  { \
	.band = NL80211_BAND_2GHZ, \
	.center_freq = (frequency), \
	.hw_value = (channel), \
	.flags = chflags, \
	.max_antenna_gain = 0, \
	.max_power = 19, \
}

#define RATE(rate100m, _flags) { \
	.bitrate = (rate100m), \
	.flags = (_flags), \
	.hw_value = (rate100m / 5), \
}

static struct ieee80211_channel brcms_2ghz_chantable[] = {
	CHAN2GHZ(1, 2412, IEEE80211_CHAN_NO_HT40MINUS),
	CHAN2GHZ(2, 2417, IEEE80211_CHAN_NO_HT40MINUS),
	CHAN2GHZ(3, 2422, IEEE80211_CHAN_NO_HT40MINUS),
	CHAN2GHZ(4, 2427, IEEE80211_CHAN_NO_HT40MINUS),
	CHAN2GHZ(5, 2432, 0),
	CHAN2GHZ(6, 2437, 0),
	CHAN2GHZ(7, 2442, 0),
	CHAN2GHZ(8, 2447, IEEE80211_CHAN_NO_HT40PLUS),
	CHAN2GHZ(9, 2452, IEEE80211_CHAN_NO_HT40PLUS),
	CHAN2GHZ(10, 2457, IEEE80211_CHAN_NO_HT40PLUS),
	CHAN2GHZ(11, 2462, IEEE80211_CHAN_NO_HT40PLUS),
	/* MyNOS: 12 and 13 without IEEE80211_CHAN_NO_IR (Europe's channels:
	   cfg80211's beacon hints lift it on Linux once an access point's
	   beacon is heard there; without cfg80211, brcmsmac would mute the
	   transmitter on them, brcms_b_set_chanspec, and a network there
	   could not be joined) */
	CHAN2GHZ(12, 2467,
		 IEEE80211_CHAN_NO_HT40PLUS),
	CHAN2GHZ(13, 2472,
		 IEEE80211_CHAN_NO_HT40PLUS),
	CHAN2GHZ(14, 2484,
		 IEEE80211_CHAN_NO_IR |
		 IEEE80211_CHAN_NO_HT40PLUS | IEEE80211_CHAN_NO_HT40MINUS |
		 IEEE80211_CHAN_NO_OFDM)
};

static struct ieee80211_rate legacy_ratetable[] = {
	RATE(10, 0),
	RATE(20, IEEE80211_RATE_SHORT_PREAMBLE),
	RATE(55, IEEE80211_RATE_SHORT_PREAMBLE),
	RATE(110, IEEE80211_RATE_SHORT_PREAMBLE),
	RATE(60, 0),
	RATE(90, 0),
	RATE(120, 0),
	RATE(180, 0),
	RATE(240, 0),
	RATE(360, 0),
	RATE(480, 0),
	RATE(540, 0),
};

static const struct ieee80211_supported_band brcms_band_2GHz_nphy_template = {
	.band = NL80211_BAND_2GHZ,
	.channels = brcms_2ghz_chantable,
	.n_channels = ARRAY_SIZE(brcms_2ghz_chantable),
	.bitrates = legacy_ratetable,
	.n_bitrates = ARRAY_SIZE(legacy_ratetable),
	.ht_cap = {
		   /* from include/linux/ieee80211.h */
		   .cap = IEEE80211_HT_CAP_GRN_FLD |
			  IEEE80211_HT_CAP_SGI_20 | IEEE80211_HT_CAP_SGI_40,
		   .ht_supported = true,
		   .ampdu_factor = IEEE80211_HT_MAX_AMPDU_64K,
		   .ampdu_density = AMPDU_DEF_MPDU_DENSITY,
		   .mcs = {
			   /* placeholders for now */
			   .rx_mask = {0xff, 0xff, 0, 0, 0, 0, 0, 0, 0, 0},
			   .rx_highest = cpu_to_le16(500),
			   .tx_params = IEEE80211_HT_MCS_TX_DEFINED}
		   }
};

/* ieee_hw_rate_init, the 2.4 GHz band only (the BCM4313's one) */
static int ieee_hw_rate_init(struct ieee80211_hw *hw)
{
	struct brcms_info *w = hw->priv;
	struct brcms_c_info *c = w->wlc;
	struct ieee80211_supported_band *band;
	u16 phy_type;

	hw->wiphy->bands[NL80211_BAND_2GHZ] = NULL;
	hw->wiphy->bands[NL80211_BAND_5GHZ] = NULL;

	phy_type = brcms_c_get_phy_type(w->wlc, 0);
	if (phy_type == PHY_TYPE_N || phy_type == PHY_TYPE_LCN) {
		band = &c->bandstate[BAND_2G_INDEX].band;
		*band = brcms_band_2GHz_nphy_template;
		if (phy_type == PHY_TYPE_LCN) {
			/* Single stream */
			band->ht_cap.mcs.rx_mask[1] = 0;
			band->ht_cap.mcs.rx_highest = cpu_to_le16(72);
		}
		hw->wiphy->bands[NL80211_BAND_2GHZ] = band;
	} else {
		return -EPERM;
	}
	return 0;
}

/* sta_rates' index to legacy_ratetable's (mac80211's rate index) */
static int rate_idx(int r)
{
  int i;
  for (i = 0; i < (int)ARRAY_SIZE(legacy_ratetable); i++)
    if (legacy_ratetable[i].bitrate == sta_rates[r].unit * 5) return i;
  return 0;
}

/* ---- the records: registers ---- */

static void note_registers(const char * when)
{
  static const struct { u16 off; const char * n; } ccr[] = {
    { CHIPCREGOFFS(chipid), "chipid" }, { CHIPCREGOFFS(capabilities), "capabilities" },
    { CHIPCREGOFFS(otpstatus), "otpstatus" }, { CHIPCREGOFFS(otplayout), "otplayout" },
    { CHIPCREGOFFS(chipcontrol), "chipcontrol" }, { CHIPCREGOFFS(chipstatus), "chipstatus" },
    { CHIPCREGOFFS(gpioout), "gpioout" }, { CHIPCREGOFFS(gpioouten), "gpioouten" },
    { CHIPCREGOFFS(gpiocontrol), "gpiocontrol" }, { CHIPCREGOFFS(sromcontrol), "sromcontrol" },
    { CHIPCREGOFFS(clk_ctl_st), "clk_ctl_st" }, { CHIPCREGOFFS(pmucontrol), "pmucontrol" },
    { CHIPCREGOFFS(pmucapabilities), "pmucapabilities" }, { CHIPCREGOFFS(pmustatus), "pmustatus" },
    { CHIPCREGOFFS(res_state), "res_state" }, { CHIPCREGOFFS(min_res_mask), "min_res_mask" },
    { CHIPCREGOFFS(max_res_mask), "max_res_mask" },
  };
  static const struct { u16 off; const char * n; } d11r[] = {
    { D11REGOFFS(biststatus), "biststatus" }, { D11REGOFFS(maccontrol), "maccontrol" },
    { D11REGOFFS(maccommand), "maccommand" }, { D11REGOFFS(macintstatus), "macintstatus" },
    { D11REGOFFS(macintmask), "macintmask" }, { D11REGOFFS(psmdebug), "psmdebug" },
    { D11REGOFFS(phydebug), "phydebug" }, { D11REGOFFS(machwcap), "machwcap" },
    { D11REGOFFS(clk_ctl_st), "clk_ctl_st" }, { D11REGOFFS(tsf_timerlow), "tsf_timerlow" },
  };
  char line[300];
  int i;
  note("-- the registers %s --", when);
  if (bus.drv_cc.core) {
    line[0] = 0;
    for (i = 0; i < (int)ARRAY_SIZE(ccr); i++) {
      snprintf(line + strlen(line), sizeof line - strlen(line), "%s %08x ", ccr[i].n, bcma_read32(bus.drv_cc.core, ccr[i].off));
      if (strlen(line) > 200 || i == (int)ARRAY_SIZE(ccr) - 1) { note("ChipCommon: %s", line); line[0] = 0; }
    }
  }
  if (d11) {
    note("802.11 core's agent: ioctl %08x, iostatus %08x, resetctrl %08x, resetstatus %08x", bcma_aread32(d11, BCMA_IOCTL),
         bcma_aread32(d11, BCMA_IOST), bcma_aread32(d11, BCMA_RESET_CTL), bcma_aread32(d11, BCMA_RESET_ST));
    /* (a core in reset is not read: an AI backplane may not answer) */
    if (wlc && wlc->hw->clk) {
      line[0] = 0;
      for (i = 0; i < (int)ARRAY_SIZE(d11r); i++) {
        snprintf(line + strlen(line), sizeof line - strlen(line), "%s %08x ", d11r[i].n, bcma_read32(d11, d11r[i].off));
        if (strlen(line) > 200 || i == (int)ARRAY_SIZE(d11r) - 1) { note("802.11 core: %s", line); line[0] = 0; }
      }
      note("802.11 core: phyversion %04x, psm_gpio in %04x out %04x oe %04x", bcma_read16(d11, D11REGOFFS(phyversion)),
           bcma_read16(d11, D11REGOFFS(psm_gpio_in)), bcma_read16(d11, D11REGOFFS(psm_gpio_out)), bcma_read16(d11, D11REGOFFS(psm_gpio_oe)));
    } else
      note("802.11 core: in reset (its registers not read)");
  }
  note("PCI: command %04x status %04x, BAR0 window %08x, window 2 %08x, 0x40 %08x, interrupt mask (0x94) %08x",
       pci_read32(pc.bus, pc.dev, pc.fn, 4) & 0xffff, pci_read32(pc.bus, pc.dev, pc.fn, 4) >> 16,
       pci_read32(pc.bus, pc.dev, pc.fn, BCMA_PCI_BAR0_WIN), pci_read32(pc.bus, pc.dev, pc.fn, BCMA_PCI_BAR0_WIN2),
       pci_read32(pc.bus, pc.dev, pc.fn, 0x40), pci_read32(pc.bus, pc.dev, pc.fn, BCMA_PCI_IRQMASK));
}

static void note_pci_config(void)
{
  char line[200];
  int i, k;
  note("-- the PCI configuration space --");
  for (i = 0; i < 256; i += 32) {
    line[0] = 0;
    for (k = 0; k < 32; k += 4) snprintf(line + strlen(line), sizeof line - strlen(line), " %08x", pci_read32(pc.bus, pc.dev, pc.fn, i + k));
    note("%02x:%s", i, line);
  }
}

/* the SPROM's (or OTP's) words, the MAC address's own part hidden (its
   last three bytes: SPROM revision 8's il0mac, words 0x46-0x48) */
static void note_sprom(void)
{
  unsigned mw = SSB_SPROM8_IL0MAC / 2;
  char line[200];
  size_t i, k;
  note("-- the SPROM's words (%zu, from %s at %04x; the MAC address's last three bytes as xx) --", bcma_sprom_nwords,
       bcma_sprom_source, bcma_sprom_offset);
  for (i = 0; i < bcma_sprom_nwords; i += 16) {
    line[0] = 0;
    for (k = i; k < i + 16 && k < bcma_sprom_nwords; k++) {
      if (k == mw + 1) snprintf(line + strlen(line), sizeof line - strlen(line), " %02xxx", bcma_sprom_words[k] >> 8);
      else if (k == mw + 2) snprintf(line + strlen(line), sizeof line - strlen(line), " xxxx");
      else snprintf(line + strlen(line), sizeof line - strlen(line), " %04x", bcma_sprom_words[k]);
    }
    note("%03zx:%s", i, line);
  }
}

static const char * core_name(u16 id)
{
  switch (id) {
  case BCMA_CORE_CHIPCOMMON: return "ChipCommon";
  case BCMA_CORE_80211: return "802.11";
  case BCMA_CORE_PCIE: return "PCIe";
  case BCMA_CORE_PCIE2: return "PCIe Gen 2";
  case BCMA_CORE_PMU: return "PMU";
  case BCMA_CORE_ARM_CM3: return "ARM CM3";
  case BCMA_CORE_SDIO_DEV: return "SDIO device";
  case BCMA_CORE_USB20_DEV: return "USB 2.0 device";
  case BCMA_CORE_INTERNAL_MEM: return "internal memory";
  case BCMA_CORE_SHIM: return "SHIM";
  case BCMA_CORE_GCI: return "GCI";
  case BCMA_CORE_DEFAULT: return "default";
  case BCMA_CORE_OOB_ROUTER: return "OOB router";
  }
  return "other";
}

/* the boardflags brcmsmac reads, said by name */
static void say_boardflags(u32 f, u32 f2)
{
  say("board: flags %08x:%s%s%s%s%s%s%s%s%s; flags2 %08x:%s%s%s%s%s", f,
      f & BFL_PACTRL ? " PA by GPIO 9" : "", f & BFL_NOPLLDOWN ? " PLL kept up" : "", f & BFL_FEM ? " front end module (FEM)" : "",
      f & BFL_EXTLNA ? " external LNA" : "", f & BFL_NOPA ? " no PA" : "", f & BFL_BUCKBOOST ? " buck-boost" : "",
      f & BFL_FEM_BT ? " FEM and a switch sharing the antenna with Bluetooth" : "", f & BFL_NOCBUCK ? " no CBUCK" : "",
      f & BFL_PALDO ? " PALDO" : "", f2,
      f2 & BFL2_TXPWRCTRL_EN ? " TX power control" : "", f2 & BFL2_2X4_DIV ? " 2x4 diversity" : "",
      f2 & BFL2_SPUR_WAR ? " spur workaround" : "", f2 & BFL2_SINGLEANT_CCK ? " CCK on antenna 0" : "",
      f2 & BFL2_XTALBUFOUTEN ? " crystal buffer kept on" : "");
}

/* ---- polling: brcms_isr and brcms_dpc ---- */

static unsigned isr_hits, dpc_rounds, dpc_most;
static int cur_ch, scan_on, mac_suspended, assoc, discard_rx;

static void dpc(void)
{
  int n = 0;
  if (!wl.pub || !wl.pub->up) return;
  run_timers();
  if (!wl.pub->up) return;
  if (!wl.resched && !brcms_c_isr(wlc)) return;
  isr_hits++;
  for (;;) {
    if (wl.resched) brcms_c_intrsupd(wlc);
    wl.resched = brcms_c_dpc(wlc, true);
    dpc_rounds++;
    n++;
    /* brcms_c_dpc() may bring the driver down */
    if (!wl.pub->up) break;
    if (!wl.resched) { brcms_intrson(&wl); break; }
    if (n >= 16) break;                         /* (the rest at the next poll) */
  }
  if ((unsigned)n > dpc_most) dpc_most = (unsigned)n;
}

/* ---- the frames to and from sta.c ---- */

static unsigned rx_given, rx_bad, rx_otherch, rx_discarded, rx_short;
static unsigned tx_given, tx_queued, tx_nobuf, tx_refused, tx_status, tx_acked;
/* each frame's time from given to its status (mynos-6k1h): in the 10 s
   said, and the longest ever */
static long long lat_sum_ms, lat_max_ms, lat_max_all_ms;

void ieee80211_rx_irqsafe(struct ieee80211_hw * hw, struct sk_buff * skb)
{
  struct ieee80211_rx_status * st = IEEE80211_SKB_RXCB(skb);
  int ch = st->freq == 2484 ? 14 : (st->freq - 2407) / 5;
  (void)hw;
  if (discard_rx) rx_discarded++;
  else if (st->flag & (RX_FLAG_FAILED_FCS_CRC | RX_FLAG_FAILED_PLCP_CRC)) rx_bad++;
  else if (skb->len < 10) rx_short++;
  else {
    /* (the microcode's channel for it: another than the one set, counted;
       given all the same, sta.c reads a beacon's own channel) */
    if (cur_ch && ch != cur_ch) rx_otherch++;
    rx_given++;
    sta_rx(skb->data, (int)skb->len, st->signal ? st->signal : -256);
  }
  dev_kfree_skb_any(skb);
}

void ieee80211_tx_status_irqsafe(struct ieee80211_hw * hw, struct sk_buff * skb)
{
  struct ieee80211_tx_info * info = IEEE80211_SKB_CB(skb);
  int ok = (info->flags & IEEE80211_TX_STAT_ACK) != 0, tries = 0, k;
  (void)hw;
  tx_status++;
  if (ok) tx_acked++;
  for (k = 0; k < 2; k++) if (info->status.rates[k].idx >= 0) tries += info->status.rates[k].count;
  {
    long long ms = skb->mynos_t ? (now_us() - skb->mynos_t) / 1000 : -1;
    if (ms >= 0) {
      lat_sum_ms += ms;
      if (ms > lat_max_ms) lat_max_ms = ms;
      if (ms > lat_max_all_ms) lat_max_all_ms = ms;
    }
    if (skb->mynos_kind != STA_TX_DATA)
      note("TX status: frame %02x (kind %d) %s, %d tries, %lld ms after it was given", skb->len ? skb->data[0] : 0,
           skb->mynos_kind, ok ? "acknowledged" : "not acknowledged", tries, ms);
  }
  /* (a group's frame is not acknowledged: sent is all it can be) */
  if (skb->len >= 10 && (skb->data[4] & 1)) ok = 1;
  sta_tx_status(skb->mynos_kind, skb->len ? skb->data[0] : 0, skb->mynos_rate, ok, tries > 0 ? tries - 1 : -1);
  dev_kfree_skb_any(skb);
}

/* ---- the radio for sta.c ---- */

static int bring_up(const char * why);

static int tx(uint8_t * hdr, int hdrlen, const uint8_t * body, int blen, int kind, int rate)
{
  struct sk_buff * skb;
  struct ieee80211_tx_info * info;
  int len = hdrlen + blen, fb;
  if (!wl.pub || !wl.pub->up) return -1;
  tx_given++;
  skb = dev_alloc_skb((unsigned)(len + 256));
  if (!skb) { tx_nobuf++; return -1; }
  skb_reserve(skb, 192);                        /* (brcmsmac's TX header and PLCP before the frame: TXOFF) */
  memcpy(skb_put(skb, (unsigned)hdrlen), hdr, (size_t)hdrlen);
  memcpy(skb_put(skb, (unsigned)blen), body, (size_t)blen);
  skb->mynos_kind = kind;
  skb->mynos_rate = rate;
  skb->mynos_t = now_us();
  /* management and EAPOL frames as mac80211 queues them (voice), data
     best effort */
  skb_set_queue_mapping(skb, (hdr[0] & 0x0c) == 0x08 && kind == STA_TX_DATA ? IEEE80211_AC_BE : IEEE80211_AC_VO);
  info = IEEE80211_SKB_CB(skb);
  memset(info, 0, sizeof *info);
  info->band = NL80211_BAND_2GHZ;
  info->control.rates[0].idx = (s8)rate_idx(rate);
  info->control.rates[0].count = 4;
  /* the fallback: the next lower rate of the same kind (mac80211's
     rate control gives one) */
  fb = rate;
  if (rate > 0) {
    int k;
    for (k = rate - 1; k >= 0; k--) if (sta_rates[k].cck == sta_rates[rate].cck || k == 0) { fb = k; break; }
  }
  info->control.rates[1].idx = (s8)rate_idx(fb);
  info->control.rates[1].count = 3;
  info->control.rates[2].idx = -1;
  info->control.rates[3].idx = -1;
  inflight_t[skb->slot] = skb->mynos_t;
  if (!brcms_c_sendpkt_mac80211(wlc, skb, &wl.hw)) { tx_refused++; return -1; }   /* (freed by it) */
  tx_queued++;
  return 0;
}

static void drain(void)
{
  long long end = now_us() + 100000;
  if (!wl.pub || !wl.pub->up) return;
  dpc();
  while (!brcms_c_tx_flush_completed(wlc) && now_us() < end && wl.pub->up) { mynos_sleep(1000); dpc(); }
}

static u16 ms_read(int field_off)
{
  return brcms_b_read_shm(wlc->hw, M_UCODE_MACSTAT + (uint)field_off);
}
#define MS(f) ms_read((int)offsetof(struct macstat, f))

static u16 ms_last[6];

/* ---- the variants (mynos-6k1h): switches read at each join ---- */

/* (Broadcom's d11.h, b43's B43_HF_BTCOEX: the microcode's Bluetooth
   coexistence) */
#define MHF1_BTCOEXIST 0x0010
/* GPIOs 5 and 6: the WL/BT switch lines the microcode drives on a BT
   combo board from P250 (MHF5_4313_GPIOCTRL); 7, the Bluetooth's line in,
   8 ours out (b43's coexistence pair) */
#define GPIO_5_6 0x0060
#define GPIO_7_8 0x0180
/* the wake override's bit of brcmsawake (main.h's are 0x01 to 0x10) */
#define WAKE_OVERRIDE_AWAKE 0x20

static int v_gpio56, v_btc, v_btpull, v_awake, v_kick, v_fresh;
static int awake_on, psm_oe_ours, gpio_saved;
static u32 cc_gpioctl0, cc_gpiooe0, cc_pullup0, cc_pulldown0;
static unsigned kicks, kicks_all;
static char variant[96] = "?";

static void read_variant(void)
{
  char v[96];
  v_btc = switch_on("brcmsbtc");
  v_gpio56 = v_btc || switch_on("brcmsgpio56");
  v_btpull = switch_on("brcmsbtpull");
  v_awake = switch_on("brcmsawake");
  v_kick = switch_on("brcmskick");
  v_fresh = switch_on("brcmsfresh");
  snprintf(v, sizeof v, "%s%s%s%s%s%s", v_btc ? " brcmsbtc" : v_gpio56 ? " brcmsgpio56" : "", v_btpull ? " brcmsbtpull" : "",
           v_awake ? " brcmsawake" : "", v_kick ? " brcmskick" : "", v_fresh ? " brcmsfresh" : "",
           v_btc || v_gpio56 || v_btpull || v_awake || v_kick || v_fresh ? "" : " the default");
  if (strcmp(v, variant)) {
    snprintf(variant, sizeof variant, "%s", v);
    say("variant:%s%s%s%s%s", variant, v_gpio56 ? " (GPIOs 5 and 6 to the 802.11 core as outputs" : "",
        v_btc ? ", 7 and 8 too, the microcode's Bluetooth coexistence on)" : v_gpio56 ? ")" : "",
        v_btpull ? " (GPIO 7, the Bluetooth's line, pulled down, its pull-up off)" : "",
        v_awake ? " (the MAC not suspended between joins, kept awake, no PCIe power save)" : "");
  }
}

/* the variant onto the chip: after each start (a core reset clears the
   host flags and the PSM's GPIO registers) and at each join. What a
   variant changed is put back when it is gone */
static void apply_variant(void)
{
  struct bcma_device * cc = bus.drv_cc.core;
  u32 ctl = 0, oe = 0;
  u16 psm_oe = 0;
  if (!wl.pub || !wl.pub->up || !cc) return;
  if (!gpio_saved) {
    cc_gpioctl0 = bcma_read32(cc, CHIPCREGOFFS(gpiocontrol));
    cc_gpiooe0 = bcma_read32(cc, CHIPCREGOFFS(gpioouten));
    cc_pullup0 = bcma_read32(cc, CHIPCREGOFFS(gpiopullup));
    cc_pulldown0 = bcma_read32(cc, CHIPCREGOFFS(gpiopulldown));
    gpio_saved = 1;
  }
  if (v_gpio56) { ctl |= GPIO_5_6; oe |= GPIO_5_6; psm_oe |= GPIO_5_6; }
  if (v_btc) { ctl |= GPIO_7_8; psm_oe |= 0x0100; }
  bcma_write32(cc, CHIPCREGOFFS(gpiocontrol), cc_gpioctl0 | ctl);
  bcma_write32(cc, CHIPCREGOFFS(gpioouten), cc_gpiooe0 | oe);
  bcma_write32(cc, CHIPCREGOFFS(gpiopullup), v_btpull ? cc_pullup0 & ~0x80u : cc_pullup0);
  bcma_write32(cc, CHIPCREGOFFS(gpiopulldown), v_btpull ? cc_pulldown0 | 0x80u : cc_pulldown0);
  if (psm_oe || psm_oe_ours) bcma_maskset16(d11, D11REGOFFS(psm_gpio_oe), (u16)~(GPIO_5_6 | 0x0100), psm_oe);
  psm_oe_ours = psm_oe != 0;
  brcms_b_mhf(wlc->hw, MHF1, MHF1_BTCOEXIST, v_btc ? MHF1_BTCOEXIST : 0, BRCM_BAND_ALL);
  if (v_awake && !awake_on) {
    brcms_c_ucode_wake_override_set(wlc->hw, WAKE_OVERRIDE_AWAKE);
    bcma_core_pci_power_save(&bus, false);
    awake_on = 1;
  } else if (!v_awake && awake_on) {
    brcms_c_ucode_wake_override_clear(wlc->hw, WAKE_OVERRIDE_AWAKE);
    if (!opt_nops) bcma_core_pci_power_save(&bus, true);
    awake_on = 0;
  }
}

/* ---- the diagnostics (mynos-6k1h): what holds the transmitter ---- */

static const char * mctl_names(u32 m, char * b, size_t n)
{
  static const struct { u32 bit; const char * name; } names[] = {
    { MCTL_EN_MAC, "EN_MAC" }, { MCTL_PSM_RUN, "PSM_RUN" }, { MCTL_PSM_JMP_0, "PSM_JMP_0" }, { MCTL_SHM_EN, "SHM_EN" },
    { MCTL_SHM_UPPER, "SHM_UPPER" }, { MCTL_IHR_EN, "IHR_EN" }, { MCTL_EN_PSMDBG, "PSMDBG" }, { MCTL_BIGEND, "BIGEND" },
    { MCTL_INFRA, "INFRA" }, { MCTL_AP, "AP" }, { MCTL_LOCK_RADIO, "LOCK_RADIO" }, { MCTL_BCNS_PROMISC, "BCNS_PROMISC" },
    { MCTL_PHYLOCK, "PHYLOCK" }, { MCTL_KEEPCONTROL, "KEEPCONTROL" }, { MCTL_KEEPBADFCS, "KEEPBADFCS" },
    { MCTL_PROMISC, "PROMISC" }, { MCTL_HPS, "HPS" }, { MCTL_WAKE, "WAKE" }, { MCTL_TBTTHOLD, "TBTTHOLD" },
    { MCTL_DISCARD_PMQ, "DISCARD_PMQ" }, { MCTL_GMODE, "GMODE" },
  };
  size_t i;
  b[0] = 0;
  for (i = 0; i < ARRAY_SIZE(names); i++)
    if (m & names[i].bit) snprintf(b + strlen(b), n - strlen(b), "%s%s", b[0] ? " " : "", names[i].name);
  if (m & MCTL_GPOUT_SEL_MASK) snprintf(b + strlen(b), n - strlen(b), " GPOUT_SEL %u", (m & MCTL_GPOUT_SEL_MASK) >> MCTL_GPOUT_SEL_SHIFT);
  return b;
}

static const char * dbgst_name(u16 s)
{
  switch (s) {
  case DBGST_INACTIVE: return "inactive";
  case DBGST_INIT: return "init";
  case DBGST_ACTIVE: return "active";
  case DBGST_SUSPENDED: return "suspended";
  case DBGST_ASLEEP: return "asleep";
  }
  return "?";
}

static const char * xs_name(u32 s0)
{
  switch (s0 & 0xf0000000) {
  case 0x00000000: return "disabled";
  case 0x10000000: return "active";
  case 0x20000000: return "idle";
  case 0x30000000: return "stopped";
  case 0x40000000: return "suspend pending";
  }
  return "?";
}

/* the medium as the PHY sees it: phydebug read n times about 50 us
   apart, its bits counted (carrier sense, the MAC sending, a PLCP
   header received); the GPIOs the PSM sees at the same moments (7: the
   Bluetooth's line, high in round 24's two reads; 5 and 6) */
struct crs { unsigned n, crs, txf, rxs, g5, g6, g7; };

static void crs_sample(struct crs * c, unsigned n)
{
  unsigned i;
  memset(c, 0, sizeof *c);
  for (i = 0; i < n; i++) {
    u32 d = bcma_read32(d11, D11REGOFFS(phydebug));
    if (d == 0xffffffff) break;
    c->n++;
    if (d & PDBG_CRS) c->crs++;
    if (d & PDBG_TXF) c->txf++;
    if (d & PDBG_RXS) c->rxs++;
    d = bcma_read16(d11, D11REGOFFS(psm_gpio_in));
    if (d & 0x20) c->g5++;
    if (d & 0x40) c->g6++;
    if (d & 0x80) c->g7++;
    brcms_compat_udelay(50);
  }
}

static unsigned pct(unsigned a, unsigned n) { return n ? a * 100 / n : 0; }

static struct brcms_phy * phy(void) { return container_of(wlc->band->pi, struct brcms_phy, pubpi_ro); }

static int noise_dbm(void)
{
  struct brcms_phy * pi = phy();
  return pi->sh->phy_noise_window[(pi->sh->phy_noise_index + MA_WINDOW_SZ - 1) % MA_WINDOW_SZ];
}

/* FIFO 3's (voice: the management frames') DMA engine against dma.c */
struct fifo_state { u32 ctl, s0, s1, ptr; uint txin, txout, ntxd, cd, ad, pidx; int pending, susp; };

static void fifo_read(int f, struct fifo_state * st)
{
  u32 base;
  memset(st, 0, sizeof *st);
  if (!wlc->hw->di[f]) return;
  st->ctl = bcma_read32(d11, D11REGOFFS(fifo64regs[f].dmaxmt.control));
  st->ptr = bcma_read32(d11, D11REGOFFS(fifo64regs[f].dmaxmt.ptr));
  st->s0 = bcma_read32(d11, D11REGOFFS(fifo64regs[f].dmaxmt.status0));
  st->s1 = bcma_read32(d11, D11REGOFFS(fifo64regs[f].dmaxmt.status1));
  dma_mynos_txstate(wlc->hw->di[f], &st->txin, &st->txout, &st->ntxd, &base);
  st->cd = (((st->s0 & 0x1fff) - base) & 0x1fff) / 16;
  st->ad = (((st->s1 & 0x1fff) - base) & 0x1fff) / 16;
  st->pidx = (((st->ptr & 0x1fff) - base) & 0x1fff) / 16;
  st->pending = dma_txpending(wlc->hw->di[f]);
  st->susp = dma_txsuspended(wlc->hw->di[f]);
}

/* the counters at a join's start: what moved within it */
static u16 join_txall, join_txack;

/* the whole state into the record (note: brcms.txt), four lines */
static void diag(const char * when)
{
  char mn[200];
  u32 mc, mi;
  struct crs c;
  struct fifo_state f;
  struct brcms_phy * pi;
  int n;
  long long old;
  u16 edcf[8];
  int i;
  if (!wl.pub || !wl.pub->up) { note("diag %s: the chip down", when); return; }
  pi = phy();
  mc = bcma_read32(d11, D11REGOFFS(maccontrol));
  mi = bcma_read32(d11, D11REGOFFS(macintstatus));
  note("diag %s: MAC: maccontrol %08x (%s), macintstatus %08x, macintmask %08x (driver's %08x, default %08x), maccommand %08x; "
       "PSM: microcode %s (%u), psmdebug %08x, psm_brc %04x; suspend depth %u, wake overrides %x, suspended FIFOs %x",
       when, mc, mctl_names(mc, mn, sizeof mn), mi, bcma_read32(d11, D11REGOFFS(macintmask)), wlc->macintmask, wlc->defmacintmask,
       bcma_read32(d11, D11REGOFFS(maccommand)), dbgst_name(brcms_b_read_shm(wlc->hw, M_UCODE_DBGST)),
       brcms_b_read_shm(wlc->hw, M_UCODE_DBGST), bcma_read32(d11, D11REGOFFS(psmdebug)), bcma_read16(d11, D11REGOFFS(psm_brc)),
       wlc->hw->mac_suspend_depth, wlc->hw->wake_override, wlc->hw->suspended_fifos);
  fifo_read(TX_AC_VO_FIFO, &f);
  old = oldest_waiting(&n);
  for (i = 0; i < 8; i++) edcf[i] = brcms_b_read_shm(wlc->hw, M_EDCF_QINFO + TX_AC_VO_FIFO * M_EDCF_QLEN + i * 2);
  note("diag %s: TX: FIFO 3: control %08x, status0 %08x (%s, at descriptor %u), status1 %08x (active %u, error %x), ptr %u; "
       "dma.c: txin %u, txout %u of %u, %d pending%s; %d frames waiting, the oldest %lld ms; txe_ctl %04x txe_status %04x "
       "xmtfifordy %04x frame_cnt %04x; EDCF of FIFO 3: txop %u cwmin %u cwmax %u cwcur %u aifs %u bslots %u reggap %u status %04x; "
       "underflows by FIFO %u %u %u %u %u %u",
       when, f.ctl, f.s0, xs_name(f.s0), f.cd, f.s1, f.ad, f.s1 >> 28, f.pidx, f.txin, f.txout, f.ntxd, f.pending,
       f.susp ? " (suspended)" : "", n, old ? (now_us() - old) / 1000 : 0LL, bcma_read16(d11, D11REGOFFS(txe_ctl)),
       bcma_read16(d11, D11REGOFFS(txe_status)), bcma_read16(d11, D11REGOFFS(xmtfifordy)),
       bcma_read16(d11, D11REGOFFS(xmtfifo_frame_cnt)), edcf[0], edcf[1], edcf[2], edcf[3], edcf[4], edcf[5], edcf[6], edcf[7],
       MS(txfunfl[0]), MS(txfunfl[1]), MS(txfunfl[2]), MS(txfunfl[3]), MS(txfunfl[4]), MS(txfunfl[5]));
  crs_sample(&c, 200);
  note("diag %s: medium: carrier sense %u%% of %u samples (the MAC sending %u%%, a PLCP header %u%%; GPIO 7 high %u%%, 6 %u%%, 5 %u%%); "
       "ifsstat %04x, ifsmedbusyctl %04x, "
       "iftxdur %04x, ifs_ctl %04x, ifs_ctl1 %04x, ifs_slot %04x; noise %d dBm; microcode: TX %u (%u since the join), ACKs %u (%u), "
       "RX starts %u, bad PLCP %u, CRS glitches %u, response timeouts %u, TX status overflows %u, NACKs %u, bursts %u, "
       "prs timeouts %u, B-PHY glitches %u and bad PLCP %u",
       when, pct(c.crs, c.n), c.n, pct(c.txf, c.n), pct(c.rxs, c.n), pct(c.g7, c.n), pct(c.g6, c.n), pct(c.g5, c.n),
       bcma_read16(d11, D11REGOFFS(ifsstat)),
       bcma_read16(d11, D11REGOFFS(ifsmedbusyctl)), bcma_read16(d11, D11REGOFFS(iftxdur)), bcma_read16(d11, D11REGOFFS(ifs_ctl)),
       bcma_read16(d11, D11REGOFFS(ifs_ctl1)), bcma_read16(d11, D11REGOFFS(ifs_slot)), noise_dbm(), MS(txallfrm),
       (u16)(MS(txallfrm) - join_txall), MS(txackfrm), (u16)(MS(txackfrm) - join_txack), MS(rxstrt), MS(rxbadplcp), MS(rxcrsglitch), MS(rxrsptmout), MS(txsfovfl),
       MS(txnack), MS(txburst), MS(prs_timeout), MS(bphy_rxcrsglitch), MS(bphy_badplcp));
  note("diag %s: Bluetooth and FEM: ChipCommon gpioin %08x gpioout %08x gpioouten %08x gpiocontrol %08x pullup %08x pulldown %08x "
       "chipcontrol %08x; psm_gpio in %04x out %04x oe %04x; host flags %04x %04x %04x %04x %04x; TX power (qdBm): ours %u, "
       "target CCK %u OFDM %u (max %u, min %u), limit %u, LCN 0x4a4 %04x 0x473 %04x 0x4a7 %04x, index %d; kicks %u; variant%s",
       when, bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(gpioin)), bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(gpioout)),
       bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(gpioouten)), bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(gpiocontrol)),
       bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(gpiopullup)), bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(gpiopulldown)),
       bcma_read32(bus.drv_cc.core, CHIPCREGOFFS(chipcontrol)), bcma_read16(d11, D11REGOFFS(psm_gpio_in)),
       bcma_read16(d11, D11REGOFFS(psm_gpio_out)), bcma_read16(d11, D11REGOFFS(psm_gpio_oe)),
       brcms_b_read_shm(wlc->hw, M_HOST_FLAGS1), brcms_b_read_shm(wlc->hw, M_HOST_FLAGS2), brcms_b_read_shm(wlc->hw, M_HOST_FLAGS3),
       brcms_b_read_shm(wlc->hw, M_HOST_FLAGS4), brcms_b_read_shm(wlc->hw, M_HOST_FLAGS5), pi->tx_user_target[0],
       pi->tx_power_target[0], pi->tx_power_target[TXP_FIRST_OFDM], pi->tx_power_max, pi->tx_power_min, pi->txpwr_limit[0],
       read_phy_reg(pi, 0x4a4), read_phy_reg(pi, 0x473), read_phy_reg(pi, 0x4a7), wlc_lcnphy_get_current_tx_pwr_idx(pi), kicks_all,
       variant);
}

/* a summary for the log: the frames waiting, the microcode's TX since
   the join's start, the medium, the MAC and the Bluetooth lines */
static void say_brief(const char * when)
{
  struct crs c;
  struct fifo_state f;
  int n;
  long long old;
  u32 mc;
  if (!wl.pub || !wl.pub->up) return;
  fifo_read(TX_AC_VO_FIFO, &f);
  old = oldest_waiting(&n);
  crs_sample(&c, 100);
  mc = bcma_read32(d11, D11REGOFFS(maccontrol));
  say("%s: %d frames waiting (the oldest %lld ms), FIFO 3's DMA %s at %u of %u-%u; microcode TX %u since the join; carrier sense %u%%, "
      "the Bluetooth's line (GPIO 7) high %u%%; MAC %s%s, microcode %s; kicks %u", when, n, old ? (now_us() - old) / 1000 : 0LL,
      xs_name(f.s0), f.cd, f.txin, f.txout, (u16)(MS(txallfrm) - join_txall), pct(c.crs, c.n), pct(c.g7, c.n),
      mc & MCTL_EN_MAC ? "on" : "suspended", mc & MCTL_HPS ? " (HPS)" : "", dbgst_name(brcms_b_read_shm(wlc->hw, M_UCODE_DBGST)), kicks);
}

/* brcmsskick: a frame waiting 200 ms for its status: the MAC suspended
   and enabled again, at most each 200 ms */
static void kick_check(void)
{
  static long long last;
  long long now, old;
  if (!v_kick || mac_suspended || !wl.pub->up) return;
  now = now_us();
  old = oldest_waiting(NULL);
  if (!old || now - old < 200000 || now - last < 200000) return;
  last = now;
  kicks++;
  kicks_all++;
  brcms_c_suspend_mac_and_wait(wlc);
  brcms_c_enable_mac(wlc);
}

static void rt_poll(void)
{
  if (need_restart) { bring_up("after a fatal error"); return; }
  dpc();
  kick_check();
}

/* a join's step (sta.c): its start reads the variant again (and with
   brcmsfresh brings the chip down and up); each step's state into the
   record; the failures' summary into the log */
static void join_step(const char * what)
{
  char when[64];
  if (!strcmp(what, "start")) {
    read_variant();
    if (v_fresh && wl.pub->up) {
      if (!opt_nops) bcma_core_pci_power_save(&bus, false);
      brcms_down(&wl);
      bring_up("fresh for the join");
    }
    apply_variant();
    kicks = 0;
    if (wl.pub->up) {
      join_txall = MS(txallfrm);
      join_txack = MS(txackfrm);
    }
  }
  snprintf(when, sizeof when, "join, %s", what);
  diag(when);
  if (!strcmp(what, "no association") || !strcmp(what, "no keys") || !strcmp(what, "associated")) say_brief(when);
}

static int tune(int ch, int first)
{
  long long t0 = now_us();
  int err;
  static int tunes;
  if (need_restart && bring_up("after a fatal error") < 0) return -1;
  if (!wl.pub->up) {
    /* (down: the RF disable input, or a start that failed: tried again) */
    if (bring_up("again") < 0 || !wl.pub->up) {
      if (!opt_nokill && brcms_c_check_radio_disabled(wlc)) return 0;   /* (sta.c asks radio_blocked next) */
      say("channel %d: the chip is not up", ch);
      return -1;
    }
  }
  if (ai_deviceremoved(wlc->hw->sih)) { say("channel %d: the card does not answer (its vendor ID gone)", ch); return -1; }
  wl.hw.conf.chandef.chan = &brcms_2ghz_chantable[ch - 1];
  wl.hw.conf.chandef.width = NL80211_CHAN_WIDTH_20_NOHT;
  if (mac_suspended) { brcms_c_enable_mac(wlc); mac_suspended = 0; }
  if (!assoc) {
    /* (scanning, or joining: every network's beacons and probe
       responses; mac80211's sw_scan_start and its filter) */
    if (first && !scan_on) { brcms_c_scan_start(wlc); scan_on = 1; }
    brcms_c_mac_promisc(wlc, FIF_BCN_PRBRESP_PROMISC);
  }
  err = brcms_c_set_channel(wlc, (u16)ch);
  if (err) { say("channel %d: brcms_c_set_channel: %d", ch, err); return -1; }
  cur_ch = ch;
  discard_rx = 1;                               /* (the frames of the channel before: dropped) */
  dpc();
  discard_rx = 0;
  ms_last[0] = MS(rxbadfcs);
  ms_last[1] = MS(rxbadplcp);
  ms_last[2] = MS(rxcrsglitch);
  ms_last[3] = MS(rxstrt);
  ms_last[4] = MS(rxbeaconobss);
  ms_last[5] = MS(rxf0ovfl);
  rx_bad = rx_otherch = 0;
  if (tunes++ == 0) {
    note("channel %d: set in %lld ms (chanspec %04x)", ch, (now_us() - t0) / 1000, wlc_phy_chanspec_get(wlc->band->pi));
    note_registers("on channel 1 after the start");
  }
  return 0;
}

static void scan_channel_done(int ch, char * extra, int n)
{
  (void)ch;
  if (!wl.pub->up) { snprintf(extra, (size_t)n, "the chip down"); return; }
  snprintf(extra, (size_t)n, "ucode: %u RX starts, %u bad FCS, %u bad PLCP, %u CRS glitches, %u other BSSes' beacons, %u RX FIFO overflows; %u bad given up, %u on another channel by the microcode",
           (u16)(MS(rxstrt) - ms_last[3]), (u16)(MS(rxbadfcs) - ms_last[0]), (u16)(MS(rxbadplcp) - ms_last[1]),
           (u16)(MS(rxcrsglitch) - ms_last[2]), (u16)(MS(rxbeaconobss) - ms_last[4]), (u16)(MS(rxf0ovfl) - ms_last[5]), rx_bad, rx_otherch);
}

static void stop(void)
{
  if (!wl.pub || !wl.pub->up) return;
  drain();
  if (scan_on) { brcms_c_scan_stop(wlc); scan_on = 0; }
  {
    int n;
    long long old = oldest_waiting(&n);
    if (n) note("stop: %d frames still waiting for their status, the oldest %lld ms%s", n, (now_us() - old) / 1000,
                v_awake ? " (brcmsawake: the MAC left running)" : " (sent at the next join, if the MAC lets them)");
  }
  /* (brcmsawake: never suspended, as on Linux, whose MAC runs while
     idle) */
  if (!mac_suspended && !v_awake) { brcms_c_suspend_mac_and_wait(wlc); mac_suspended = 1; }
  discard_rx = 1;
  dpc();
  discard_rx = 0;
}

static void bssid(const uint8_t * b, int aid)
{
  static const u8 none[ETH_ALEN];
  if (!wl.pub || !wl.pub->up) return;
  /* mac80211's bss_info_changed: the BSSID (BSS_CHANGED_BSSID), the
     association (BSS_CHANGED_ASSOC), the scan's end and its filter */
  brcms_c_set_addrmatch(wlc, RCM_BSSID_OFFSET, b ? b : none);
  if (b && !aid) {
    /* the join's start: mac80211's scan is over by then
       (sw_scan_complete: brcms_c_scan_stop, the PHY's calibrations and
       noise samples no longer held) and its filter takes beacons only
       of the BSSID (FIF_BCN_PRBRESP_PROMISC is a scan's). Round 24's
       joins ran held, as the scan they followed */
    if (scan_on) { brcms_c_scan_stop(wlc); scan_on = 0; }
    brcms_c_mac_promisc(wlc, 0);
  } else if (b && aid) {
    if (scan_on) { brcms_c_scan_stop(wlc); scan_on = 0; }
    brcms_c_associate_upd(wlc, true);
    brcms_c_mac_promisc(wlc, 0);
    assoc = 1;
  } else if (!b) {
    if (assoc) brcms_c_associate_upd(wlc, false);
    assoc = 0;
  }
}

static int radio_blocked(void)
{
  if (opt_nokill || !wlc) return opt_nokill ? 0 : -1;
  return brcms_c_check_radio_disabled(wlc) ? 1 : 0;
}

static unsigned health_n;

/* qdBm said in dBm */
static const char * qdb(unsigned q, char * b)
{
  snprintf(b, 16, "%u.%02u", q / 4, (q % 4) * 25);
  return b;
}

static void say_health(void)
{
  uint qdbm = 0;
  bool ovr = false;
  int i, n;
  long long old;
  char av[64] = "", q1[16], q2[16], q3[16], q4[16];
  struct crs c;
  struct fifo_state f;
  struct brcms_phy * pi;
  if (!wl.pub->up) { say("link: chip: down (%d fatal errors)", fatal_errors); return; }
  pi = phy();
  for (i = 0; i < NFIFO; i++)
    if (wlc->hw->di[i]) snprintf(av + strlen(av), sizeof av - strlen(av), " %u", *wlc->hw->txavail[i]);
  wlc_phy_txpower_get(wlc->band->pi, &qdbm, &ovr);
  fifo_read(TX_AC_VO_FIFO, &f);
  old = oldest_waiting(&n);
  say("link: chip: TX %u given, %u queued, %u statuses (%u acknowledged) %lld ms after they were given on average, %lld at most "
      "(%lld ever), %u without a buffer, %u refused; %d waiting, the oldest %lld ms; FIFO 3's DMA %s at %u of %u-%u%s; descriptors "
      "free by FIFO:%s; buffers in use %d of %d (at most %d, %d times none); kicks %u", tx_given, tx_queued, tx_status, tx_acked,
      tx_status ? lat_sum_ms / tx_status : 0LL, lat_max_ms, lat_max_all_ms, tx_nobuf, tx_refused, n,
      old ? (now_us() - old) / 1000 : 0LL, xs_name(f.s0), f.cd, f.txin, f.txout, f.susp ? " (suspended)" : "", av, NSLOTS - nfree,
      NSLOTS, skb_most, skb_none, kicks_all);
  say("link: chip: RX %u to the station (%u of them on another channel by the microcode), %u bad, %u short; %u interrupts read, %u second levels (at most %u a poll), "
      "%u timers fired", rx_given, rx_otherch, rx_bad, rx_short, isr_hits, dpc_rounds, dpc_most, timers_fired);
  say("link: ucode: TX %u frames (%u ACKs, %u RTS, %u underflows BE, %u PHY errors), RX %u starts, %u bad FCS, %u bad PLCP, %u CRS glitches, "
      "%u too long, %u too short, %u FIFO overflows, %u response timeouts, %u PHY watchdogs",
      MS(txallfrm), MS(txackfrm), MS(txrtsfrm), MS(txfunfl[1]), MS(txphyerr), MS(rxstrt), MS(rxbadfcs), MS(rxbadplcp), MS(rxcrsglitch),
      MS(rxfrmtoolong), MS(rxfrmtooshrt), MS(rxf0ovfl), MS(rxrsptmout), MS(phywatchdog));
  crs_sample(&c, 200);
  say("link: PHY: TX power (dBm): ours %s%s, the target %s (CCK) %s (OFDM), the limit %s, the LCN PHY's index %d; carrier sense %u%% "
      "busy, the Bluetooth's line (GPIO 7) high %u%%, noise %d dBm; chanspec %04x; %d fatal errors, %u warnings, %u lines counted (past their 5th or 20th)",
      qdb(qdbm, q1), ovr ? " (overridden)" : "", qdb(pi->tx_power_target[0], q2), qdb(pi->tx_power_target[TXP_FIRST_OFDM], q3),
      qdb(pi->txpwr_limit[0], q4), wlc_lcnphy_get_current_tx_pwr_idx(pi), pct(c.crs, c.n), pct(c.g7, c.n), noise_dbm(),
      wlc_phy_chanspec_get(wlc->band->pi), fatal_errors, warns, said_more);
  diag("each 10 s");
  if (health_n++ == 0) note_registers("on the network");
  lat_sum_ms = lat_max_ms = 0;
  tx_given = tx_queued = tx_status = tx_acked = tx_nobuf = tx_refused = 0;
  rx_given = rx_bad = rx_otherch = rx_short = isr_hits = dpc_rounds = dpc_most = timers_fired = 0;
}

static const struct sta_radio radio = {
  .record = "brcms.txt",
  .tune = tune,
  .poll = rt_poll,
  .tx = tx,
  .drain = drain,
  .bssid = bssid,
  .stop = stop,
  .radio_blocked = radio_blocked,
  .scan_channel_done = scan_channel_done,
  .say_health = say_health,
  .tick = NULL,
  .ht_cap = NULL,                               /* (legacy first: brcmsmac's HT next) */
  .ba = NULL,
  .join_step = join_step,
};

/* ---- the start: brcms_ops_start and the station's interface ---- */

static int starts;

static int bring_up(const char * why)
{
  long long t0 = now_us();
  int err;
  bool blocked;
  need_restart = 0;
  if (wl.pub->up) return 0;
  starts++;
  /* brcms_ops_start: muted till the interface is added (no frame
     acknowledged before) */
  wl.mute_tx = true;
  blocked = opt_nokill ? false : brcms_rfkill_set_hw_state(&wl);
  if (blocked && starts == 1) say("the RF disable input says the radio is off (the Wi-Fi key, its switch); brcmsnokill ignores it");
  err = brcms_up(&wl);
  if (err || !wl.pub->up) {
    if (starts <= 3 || !(starts % 20))
      say("start %d (%s): brcms_c_up %d, %s", starts, why, err,
          wl.pub->radio_disabled ? "the radio disabled (its RF disable input)" : "not up");
    return err ? -1 : 0;
  }
  if (!opt_nops) bcma_core_pci_power_save(&bus, true);
  /* brcms_ops_add_interface: a station */
  wl.mute_tx = false;
  brcms_c_mute(wlc, false);
  brcms_c_start_station(wlc, sta_mac);
  brcms_c_init_scb(&wlc->pri_scb);              /* (brcms_ops_sta_add's) */
  brcms_c_mac_promisc(wlc, 0);
  /* what mac80211 gives a driver it brings up (ieee80211_do_open:
     drv_config with every change, ieee80211_set_wmm_default's
     drv_conf_tx for each queue), brcms_ops_config's and
     brcms_ops_conf_tx's calls: the TX power's limit, the channel's 19 dBm
     (the PHY's target stays the SPROM's, lower: round 24's "31.75 dBm"
     was brcmsmac's unset 127 qdBm); the retry limits, 7 and 4; a
     station's queues before QoS, AIFSN 2, CWmin 15, CWmax 1023, no TXOP
     (brcmsmac's own defaults otherwise, set by 802.11's ACI where
     brcms_c_wme_setparams takes mac80211's queue: voice's FIFO had best
     effort's) */
  brcms_c_set_tx_power(wlc, 19);
  brcms_c_set_rate_limit(wlc, 7, 4);
  {
    struct ieee80211_tx_queue_params q;
    u16 ac;
    memset(&q, 0, sizeof q);
    q.aifs = 2;
    q.cw_min = 15;
    q.cw_max = 1023;
    for (ac = 0; ac < IEEE80211_NUM_ACS; ac++) brcms_c_wme_setparams(wlc, ac, &q, true);
  }
  mac_suspended = scan_on = assoc = 0;
  awake_on = psm_oe_ours = 0;                   /* (the core's reset cleared them) */
  if (cur_ch) {
    wl.hw.conf.chandef.chan = &brcms_2ghz_chantable[cur_ch - 1];
    brcms_c_set_channel(wlc, (u16)cur_ch);
  }
  apply_variant();
  say("start %d (%s): up in %lld ms, the microcode %u.%u running (%s), PHY chanspec %04x", starts, why, (now_us() - t0) / 1000,
      wlc->ucode_rev >> 16, wlc->ucode_rev & 0xffff, wl.wiphy->fw_version, wlc_phy_chanspec_get(wlc->band->pi));
  return 0;
}

static const char * attach_error(uint err)
{
  switch (err) {
  case 11: return "ai_attach failed (the backplane)";
  case 12: return "an unsupported device (brcms_c_chipmatch)";
  case 13: return "the chip, its revision or the core's not good (brcms_c_isgoodchip)";
  case 14: return "the 802.11 core's registers and shared memory not answering right (brcms_b_validate_chip_access)";
  case 15: return "an unsupported board type or revision";
  case 16: return "the PHY's shared state not attached";
  case 17: return "the PHY not attached (wlc_phy_attach: its radio's ID?)";
  case 18: return "an unsupported PHY type or revision";
  case 19: return "the DMA rings not attached";
  case 22: return "no valid MAC address (the SPROM's)";
  case 24: return "the antennas' setup (brcms_c_attach_stf_ant_init)";
  case 25: return "the PHY shim not attached";
  case 32: return "the timers";
  case 33: return "the channel manager";
  }
  return "(see the lines before)";
}

static void stopped(const char * why)
{
  note_registers("when stopped");
  wpci_diag(&pc, "when stopped");
  say("stopped: %s (/var/hwinfo's brcms.txt has the registers)", why);
  sta_log_close();
}

static const uint16_t ids[] = { BCM4313_D11N2G_ID };

int main(void)
{
  long long t0, t1;
  uint err = 0;
  struct bcma_device * core;
  struct ssb_sprom * sp;
#if !defined __x86_64__ && !defined __i386__
  /* (PCI Express cards on the PC only) */
  return MYNOS_EXIT_NO_DEVICE;
#endif
  if (wpci_find(&pc, PCI_VENDOR_ID_BROADCOM, ids, (int)ARRAY_SIZE(ids)) < 0) return MYNOS_EXIT_NO_DEVICE;   /* (no such card: nothing to do) */
  sta_log_open("brcmsd", "brcms.txt");
  say("Broadcom %04x (14e4:%04x, subsystem %04x:%04x, revision %02x) at %02x:%02x.%x, interrupt line %u", pc.device, pc.device,
      pc.subvendor, pc.subdevice, pc.revision, pc.bus, pc.dev, pc.fn, pc.irq);
  opt_debug = switch_on("brcmsdebug");
  opt_nokill = switch_on("brcmsnokill");
  opt_nops = switch_on("brcmsnops");
  read_variant();
  if (opt_debug || opt_nokill || opt_nops)
    say("switches:%s%s%s", opt_debug ? " brcmsdebug (brcmsmac's debugging lines into the record)" : "",
        opt_nokill ? " brcmsnokill (the RF disable input not obeyed)" : "",
        opt_nops ? " brcmsnops (the PCIe core's power save not set)" : "");
  t0 = now_us();
  if (wpci_setup(&pc, 0x4000) < 0) { say("stopped at PCI"); sta_log_close(); return 1; }
  if (pc.size < 0x4000) { say("stopped: BAR0 has %u KB; bcma's windows need 16", pc.size >> 10); sta_log_close(); return 1; }
  wpci_diag(&pc, "after the setup");
  note_pci_config();
  pdev.vendor = pc.vendor;
  pdev.device = pc.device;
  pdev.subsystem_vendor = pc.subvendor;
  pdev.subsystem_device = pc.subdevice;
  pdev.revision = pc.revision;
  pdev.irq = pc.irq;
  pdev.bus = pc.bus;
  pdev.devfn_dev = pc.dev;
  pdev.devfn_fn = pc.fn;
  pdev.pcie = pc.pcie;
  if (pool_init() < 0) { say("stopped: no DMA memory"); sta_log_close(); return 1; }

  /* the backplane (bcma_host_pci_probe) */
  if (bcma_host_pci_attach(&bus, &pdev, (void *)pc.regs) < 0 || !bus.nr_cores) {
    say("stopped: the backplane not found (its enumeration ROM: chip %04x, %u cores)", bus.chipinfo.id, bus.nr_cores);
    note_registers("after the failed scan");
    sta_log_close();
    return 1;
  }
  say("backplane: chip BCM%04X, revision %u, package %u, %u cores, in %lld ms", bus.chipinfo.id, bus.chipinfo.rev, bus.chipinfo.pkg,
      bus.nr_cores, (now_us() - t0) / 1000);
  list_for_each_entry(core, &bus.cores, list)
    say("  core %u: %s (manufacturer %03x, ID %03x, revision %u, class %x) at %08x, its wrapper at %08x", core->core_index,
        core_name(core->id.id), core->id.manuf, core->id.id, core->id.rev, core->id.class, core->addr, core->wrap);
  if (bus.drv_cc.core)
    say("ChipCommon: capabilities %08x, chip status %08x, PMU revision %u, ALP clock %u Hz", bus.drv_cc.capabilities, bus.drv_cc.status,
        bus.drv_cc.pmu.rev, bcma_chipco_get_alp_clock(&bus.drv_cc));
  if (bus.chipinfo.id != BCMA_CHIP_ID_BCM4313) { stopped("not a BCM4313: only its path of brcmsmac is ported"); return 1; }
  d11 = bcma_find_core(&bus, BCMA_CORE_80211);
  if (!d11) { stopped("no 802.11 core on the backplane"); return 1; }

  /* the SPROM (read by bcma_bus_register) */
  sp = &bus.sprom;
  note_sprom();
  say("SPROM: revision %u from %s (%zu words): board revision %04x, %d antennas available (%x), antenna gain %d qdBm, country %c%c",
      sp->revision, bcma_sprom_source, bcma_sprom_nwords, sp->board_rev, __builtin_popcount(sp->ant_available_bg),
      sp->ant_available_bg, sp->antenna_gain.a0, sp->alpha2[0] ? sp->alpha2[0] : '-', sp->alpha2[1] ? sp->alpha2[1] : '-');
  say("SPROM: 2.4 GHz: max power %d qdBm, PA %04x %04x %04x, idle TSSI %u, CCK %04x OFDM %08x MCS %04x %04x %04x %04x offsets, "
      "RX power offset %d, RSSI %u/%u/%u, temperature sense %u/%u/%u, TX chains %x RX chains %x", sp->core_pwr_info[0].maxpwr_2g ? sp->core_pwr_info[0].maxpwr_2g : sp->maxpwr_bg,
      sp->pa0b0, sp->pa0b1, sp->pa0b2, sp->itssi_bg, sp->cck2gpo, sp->ofdm2gpo, sp->mcs2gpo[0], sp->mcs2gpo[1], sp->mcs2gpo[2], sp->mcs2gpo[3],
      sp->rxpo2g, sp->rssismc2g, sp->rssismf2g, sp->rssisav2g, sp->tempsense_slope, sp->tempcorrx, sp->tempsense_option, sp->txchain,
      sp->rxchain);
  say_boardflags(sp->boardflags_lo | (u32)sp->boardflags_hi << 16, sp->boardflags2_lo | (u32)sp->boardflags2_hi << 16);
  say("SPROM: MAC address %s", sta_masked(sp->il0mac));
  say("stage 1: the backplane found, its SPROM read");

  /* brcms_bcma_probe and brcms_attach */
  wl.wiphy = &wl.wiphy_s;
  wl.hw.wiphy = wl.wiphy;
  wl.hw.priv = &wl;
  wl.hw.conf.chandef.chan = &brcms_2ghz_chantable[0];
  wl.hw.conf.chandef.width = NL80211_CHAN_WIDTH_20_NOHT;
  wl.hw.max_rates = 2;                          /* (ieee_hw_init's: a primary rate and a fallback) */
  wl.hw.queues = 4;
  t1 = now_us();
  wl.wlc = wlc = brcms_c_attach(&wl, d11, 0, false, &err);
  if (!wlc) {
    char why[160];
    snprintf(why, sizeof why, "brcms_c_attach failed with %u: %s", err, attach_error(err));
    stopped(why);
    return 1;
  }
  wl.pub = brcms_c_pub(wlc);
  wl.pub->ieee_hw = &wl.hw;
  wl.hw.extra_tx_headroom = (unsigned)brcms_c_get_header_len();
  if (ieee_hw_rate_init(&wl.hw)) { stopped("not an N or LCN PHY (ieee_hw_rate_init)"); return 1; }
  memcpy(sta_mac, wl.pub->cur_etheraddr, ETH_ALEN);
  say("brcms_c_attach in %lld ms: 802.11 core revision %u, PHY type %u%s revision %u, radio %04x revision %u, %u band, board %04x revision %04x, "
      "SPROM revision %u; MAC address %s", (now_us() - t1) / 1000, wlc->pub->corerev, wlc->band->phytype,
      wlc->band->phytype == PHY_TYPE_LCN ? " (LCN)" : "", wlc->band->phyrev, wlc->band->radioid, wlc->band->radiorev,
      wlc->pub->_nbands, ai_get_boardtype(wlc->hw->sih), wlc->pub->boardrev, wlc->pub->sromrev, sta_masked(sta_mac));
  note_registers("after the attach (the core down again)");

  if (request_fw() < 0) { stopped("no microcode (stage 1)"); return 1; }
  if (bring_up("the first") < 0 || (!wl.pub->up && !wl.pub->radio_disabled)) { stopped("brcms_c_up failed (stage 1)"); return 1; }
  if (wl.pub->up) {
    note_registers("after the start");
    say("stage 1 done in %lld ms: the microcode running, the LCN PHY on channel %u, DMA on", (now_us() - t0) / 1000,
        CHSPEC_CHANNEL(wlc_phy_chanspec_get(wlc->band->pi)));
  } else
    say("stage 1 done in %lld ms, but the radio is off (its RF disable input): started when it is on", (now_us() - t0) / 1000);
  if (sta_run(&radio) < 0) {
    stop();
    stopped("stage 2 failed");
    return 1;
  }
  return 0;
}
