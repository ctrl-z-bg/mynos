/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  Ported from OpenBSD's sys/dev/pci/if_iwm.c (master, 2026-12-11), whose
  notice follows; its names (iwm_*) kept where the code is its own.

  Copyright (c) 2014, 2016 genua gmbh <info@genua.de>
    Author: Stefan Sperling <stsp@openbsd.org>
  Copyright (c) 2014 Fixup Software Ltd.
  Copyright (c) 2017 Stefan Sperling <stsp@openbsd.org>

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
*/

/*
 * iwmd: a PC's Intel Wi-Fi, the Wireless-AC 3165 (the BMAX Y11's,
 * mynos-gx3x.8), as OpenBSD's iwm(4) drives it: the 7000 family, its
 * firmware iwlwifi-7265D-29.ucode (linux-firmware's, Intel's licence:
 * not in MyNOS; make-usb-pc.sh puts it in /usr/local/firmware/wifi). A soft MAC: the
 * host loads the firmware into the chip by DMA and then speaks to it with
 * commands on a TX queue; the chip's answers and notifications come back
 * in an RX ring. Polled: no interrupt (PCI's INTx disabled, CSR_INT read
 * for the firmware's chunks, the RX ring's status for the rest).
 *
 * So far (stages 1 and 2 of mynos-gx3x.8):
 *   1. the chip on PCI (8086:3165, 3166), its registers (BAR0), the
 *      firmware's file read and parsed (its sections, capabilities);
 *   2. the chip powered up (APM), the INIT firmware loaded, alive; the
 *      NVM read: the MAC address, the bands;
 *   3. the INIT firmware's calibrations (the PHY database kept);
 *   4. the RT (regular) firmware loaded, alive, given the PHY database,
 *      the antennas, the PHY's configuration, Bluetooth coexistence.
 *   5. (stage 2) the aux station, the PHY contexts, power, the regulatory
 *      domain (ZZ: the NVM's), the TX queues; a passive LMAC scan of the
 *      NVM's channels, the beacons heard: wifi/1 served as wifid serves it
 *      (wifi, wifirx, wifictl: wifi scan, the Wi-Fi window's list).
 * Each step logged, and into /var/hwinfo/<processor>/iwm.txt; a
 * firmware's error, its error table.
 * Next: joining with WPA2 (wpa.c, the Pi's), the
 * frames to netd as wifi/1 (as wifid serves it: netd's wifinet.c).
 */

#include <stdio.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <pthread.h>
#include <unistd.h>
#include <sys/stat.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include <mynos_wire.h>
#include "iwmcompat.h"
#include "iwmreg.h"
#include "ccmp.h"
#include "wpa.h"

#define FW_FILE "/usr/local/firmware/wifi/iwlwifi-7265D-29.ucode"
#define PAGE 4096

/* if_iwmvar.h's, the driver's own */
#define IWM_UCODE_SECT_MAX_      16
#define IWM_FWDMASEGSZ_          (192 * 1024)
#define IWM_TX_RING_COUNT_       256
#define IWM_RX_RING_COUNT_       256
#define IWM_RBUF_SIZE_           4096
#define IWM_NUM_PAPD_CH_GROUPS_  9
#define IWM_NUM_TXP_CH_GROUPS_   9
#define IWM_MAX_CMD_VERSIONS_    64

enum iwm_ucode_type {
  IWM_UCODE_TYPE_REGULAR,
  IWM_UCODE_TYPE_INIT,
  IWM_UCODE_TYPE_WOW,
  IWM_UCODE_TYPE_REGULAR_USNIFFER,
  IWM_UCODE_TYPE_MAX
};

/* ---- the log ---- */

static FILE * trace;

static void say(const char * fmt, ...)
{
  char line[256];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(line, sizeof line, fmt, ap);
  va_end(ap);
  mynos_log("iwmd: %s\n", line);
  if (trace) { fprintf(trace, "%s\n", line); fflush(trace); }
}

/* ---- time ---- */

static long long now_us(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000000LL + ts.tv_nsec / 1000;
}

static void udelay(long us)
{
  long long end = now_us() + us;
  while (now_us() < end) ;
}

/* ---- the registers ---- */

static volatile unsigned char * regs;

static uint32_t rd(uint32_t o) { return *(volatile uint32_t *)(regs + o); }
static void wr(uint32_t o, uint32_t v) { *(volatile uint32_t *)(regs + o) = v; }
static void wr8(uint32_t o, uint8_t v) { *(volatile uint8_t *)(regs + o) = v; }
static void setbits(uint32_t o, uint32_t b) { wr(o, rd(o) | b); }
static void clrbits(uint32_t o, uint32_t b) { wr(o, rd(o) & ~b); }

/* the bits of reg under mask as bits, within timo microseconds */
static int poll_bit(uint32_t reg, uint32_t bits, uint32_t mask, long timo)
{
  long long end = now_us() + timo;
  for (;;) {
    if ((rd(reg) & mask) == (bits & mask)) return 1;
    if (now_us() >= end) return 0;
  }
}

static int nic_locks;

/* the chip kept awake for the host's accesses (MAC_ACCESS_REQ) */
static int nic_lock(void)
{
  if (nic_locks > 0) { nic_locks++; return 1; }
  setbits(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_FLAG_MAC_ACCESS_REQ);
  if (poll_bit(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_VAL_MAC_ACCESS_EN,
               IWM_CSR_GP_CNTRL_REG_FLAG_MAC_CLOCK_READY | IWM_CSR_GP_CNTRL_REG_FLAG_GOING_TO_SLEEP,
               150000)) {
    nic_locks++;
    return 1;
  }
  say("acquiring the device failed (GP_CNTRL %08x)", rd(IWM_CSR_GP_CNTRL));
  return 0;
}

static void nic_unlock(void)
{
  if (nic_locks > 0) {
    if (--nic_locks == 0) clrbits(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_FLAG_MAC_ACCESS_REQ);
  } else
    say("the NIC already unlocked");
}

/* the periphery's registers (PRPH), the NIC locked */
static uint32_t read_prph(uint32_t addr)
{
  wr(IWM_HBUS_TARG_PRPH_RADDR, (addr & 0x000fffff) | (3 << 24));
  return rd(IWM_HBUS_TARG_PRPH_RDAT);
}

static void write_prph(uint32_t addr, uint32_t val)
{
  wr(IWM_HBUS_TARG_PRPH_WADDR, (addr & 0x000fffff) | (3 << 24));
  wr(IWM_HBUS_TARG_PRPH_WDAT, val);
}

static int set_bits_mask_prph(uint32_t reg, uint32_t bits, uint32_t mask)
{
  if (!nic_lock()) return -1;
  write_prph(reg, (read_prph(reg) & mask) | bits);
  nic_unlock();
  return 0;
}

static int set_bits_prph(uint32_t reg, uint32_t bits) { return set_bits_mask_prph(reg, bits, ~0u); }
static int clear_bits_prph(uint32_t reg, uint32_t bits) { return set_bits_mask_prph(reg, 0, ~bits); }

/* the chip's own memory (its SRAM), by 32-bit words */
static int read_mem(uint32_t addr, void * buf, int dwords)
{
  uint32_t * v = buf;
  int i;
  if (!nic_lock()) return -1;
  wr(IWM_HBUS_TARG_MEM_RADDR, addr);
  for (i = 0; i < dwords; i++) v[i] = rd(IWM_HBUS_TARG_MEM_RDAT);
  nic_unlock();
  return 0;
}

static int write_mem(uint32_t addr, const void * buf, int dwords)
{
  const uint32_t * v = buf;
  int i;
  if (!nic_lock()) return -1;
  wr(IWM_HBUS_TARG_MEM_WADDR, addr);           /* (it moves on by itself) */
  for (i = 0; i < dwords; i++) wr(IWM_HBUS_TARG_MEM_WDAT, v ? v[i] : 0);
  nic_unlock();
  return 0;
}

static int write_mem32(uint32_t addr, uint32_t val) { return write_mem(addr, &val, 1); }

/* ---- DMA ---- */

struct dma { void * va; unsigned long pa; };

static int dma_alloc(struct dma * d, unsigned long bytes)
{
  d->va = mynos_dmaAlloc((int)((bytes + PAGE - 1) / PAGE), &d->pa);
  if (!d->va) { say("no DMA memory for %lu bytes", bytes); return -1; }
  return 0;
}

/* ---- the firmware's file ---- */

struct sect { uint32_t devoff; const uint8_t * data; uint32_t len; };
struct img { struct sect s[IWM_UCODE_SECT_MAX_]; int n; uint32_t paging; };

static unsigned char * fw_raw;
static long fw_size;
static struct img fw_img[IWM_UCODE_TYPE_MAX];
static char fw_ver[32];
static uint32_t capaflags, fw_phy_config, n_scan_channels = 40, max_probe_len;
static uint8_t enabled_capa[(IWM_NUM_UCODE_TLV_CAPA + 7) / 8];
static uint8_t ucode_api[(IWM_NUM_UCODE_TLV_API + 7) / 8];
static struct { uint32_t flow, event; } default_calib[IWM_UCODE_TYPE_MAX];
static struct iwm_fw_cmd_version cmd_versions[IWM_MAX_CMD_VERSIONS_];
static int n_cmd_versions;

#define setbit(a, i) ((a)[(i) / 8] |= 1 << ((i) % 8))
#define isset(a, i)  ((a)[(i) / 8] & (1 << ((i) % 8)))

struct tlv_calib_data { uint32_t ucode_type; struct iwm_tlv_calib_ctrl calib; } __packed;

static void version_str(uint32_t major, uint32_t minor, uint32_t api)
{
  if (major >= 35) snprintf(fw_ver, sizeof fw_ver, "%u.%08x.%u", major, minor, api);
  else snprintf(fw_ver, sizeof fw_ver, "%u.%u.%u", major, minor, api);
}

/* the file's TLVs (iwm_read_firmware): 0, or -1 */
static int parse_firmware(void)
{
  struct iwm_tlv_ucode_header * uhdr = (void *)fw_raw;
  const uint8_t * data;
  long len;
  if (fw_size < (long)sizeof *uhdr || *(uint32_t *)fw_raw != 0 || uhdr->magic != IWM_TLV_UCODE_MAGIC) {
    say("%s: not a TLV firmware", FW_FILE);
    return -1;
  }
  version_str(IWM_UCODE_MAJOR(uhdr->ver), IWM_UCODE_MINOR(uhdr->ver), IWM_UCODE_API(uhdr->ver));
  data = uhdr->data;
  len = fw_size - (long)sizeof *uhdr;
  while (len >= (long)sizeof (struct iwm_ucode_tlv)) {
    struct iwm_ucode_tlv tlv;
    const uint8_t * d;
    uint32_t tl, tt, v32 = 0;
    memcpy(&tlv, data, sizeof tlv);
    tl = tlv.length;
    tt = tlv.type;
    len -= sizeof tlv;
    data += sizeof tlv;
    d = data;
    if (len < (long)tl) { say("firmware: a TLV past the end (%ld left)", len); return -1; }
    if (tl >= 4) memcpy(&v32, d, 4);
    switch (tt) {
    case IWM_UCODE_TLV_PROBE_MAX_LEN: max_probe_len = v32; break;
    case IWM_UCODE_TLV_PAN: capaflags |= IWM_UCODE_TLV_FLAGS_PAN; break;
    case IWM_UCODE_TLV_FLAGS: capaflags = v32; break;
    case IWM_UCODE_TLV_SEC_RT:
    case IWM_UCODE_TLV_SEC_INIT:
    case IWM_UCODE_TLV_SEC_WOWLAN:
    case IWM_UCODE_TLV_SEC_RT_USNIFFER: {
      int type = tt == IWM_UCODE_TLV_SEC_RT ? IWM_UCODE_TYPE_REGULAR :
                 tt == IWM_UCODE_TLV_SEC_INIT ? IWM_UCODE_TYPE_INIT :
                 tt == IWM_UCODE_TLV_SEC_WOWLAN ? IWM_UCODE_TYPE_WOW : IWM_UCODE_TYPE_REGULAR_USNIFFER;
      struct img * im = &fw_img[type];
      if (tl < 4 || im->n >= IWM_UCODE_SECT_MAX_) { say("firmware: a bad section"); return -1; }
      im->s[im->n].devoff = v32;               /* (its first word: where in the chip) */
      im->s[im->n].data = d + 4;
      im->s[im->n].len = tl - 4;
      im->n++;
      break;
    }
    case IWM_UCODE_TLV_DEF_CALIB:
      if (tl == sizeof (struct tlv_calib_data)) {
        const struct tlv_calib_data * c = (const void *)d;
        if (c->ucode_type < IWM_UCODE_TYPE_MAX) {
          default_calib[c->ucode_type].flow = c->calib.flow_trigger;
          default_calib[c->ucode_type].event = c->calib.event_trigger;
        }
      }
      break;
    case IWM_UCODE_TLV_PHY_SKU: fw_phy_config = v32; break;
    case IWM_UCODE_TLV_API_CHANGES_SET:
    case IWM_UCODE_TLV_ENABLED_CAPABILITIES:
      if (tl == 8) {
        uint32_t idx = v32, bits, i;
        memcpy(&bits, d + 4, 4);
        for (i = 0; i < 32; i++) {
          if (!(bits & (1u << i))) continue;
          if (tt == IWM_UCODE_TLV_API_CHANGES_SET) {
            if (i + 32 * idx < IWM_NUM_UCODE_TLV_API) setbit(ucode_api, i + 32 * idx);
          } else if (i + 32 * idx < IWM_NUM_UCODE_TLV_CAPA)
            setbit(enabled_capa, i + 32 * idx);
        }
      }
      break;
    case IWM_UCODE_TLV_CMD_VERSIONS: {
      uint32_t n = tl / sizeof (struct iwm_fw_cmd_version);
      if (n > nitems(cmd_versions)) n = nitems(cmd_versions);
      memcpy(cmd_versions, d, n * sizeof (struct iwm_fw_cmd_version));
      n_cmd_versions = (int)n;
      break;
    }
    case IWM_UCODE_TLV_PAGING:
      fw_img[IWM_UCODE_TYPE_REGULAR].paging = v32;
      break;
    case IWM_UCODE_TLV_N_SCAN_CHANNELS: n_scan_channels = v32; break;
    case IWM_UCODE_TLV_FW_VERSION:
      if (tl == 12) {
        uint32_t v[3];
        memcpy(v, d, 12);
        version_str(v[0], v[1], v[2]);
      }
      break;
    default:
      break;
    }
    tl = (tl + 3) & ~3u;                        /* (each TLV 4-byte aligned) */
    if ((long)tl > len) break;
    len -= tl;
    data += tl;
  }
  if (!fw_img[IWM_UCODE_TYPE_INIT].n || !fw_img[IWM_UCODE_TYPE_REGULAR].n) {
    say("firmware: no INIT or no RT image");
    return -1;
  }
  return 0;
}

static int read_firmware(void)
{
  FILE * f;
  struct stat st;
  int i;
  for (i = 0; i < 60 && stat(FW_FILE, &st) != 0; i++) sleep(1);   /* (/home/user: some seconds after boot) */
  f = fopen(FW_FILE, "rb");
  if (!f) { say("no %s: put Intel's firmware there (linux-firmware)", FW_FILE); return -1; }
  fseek(f, 0, SEEK_END);
  fw_size = ftell(f);
  fseek(f, 0, SEEK_SET);
  fw_raw = malloc((size_t)fw_size);
  if (!fw_raw || fread(fw_raw, 1, (size_t)fw_size, f) != (size_t)fw_size) { fclose(f); say("cannot read %s", FW_FILE); return -1; }
  fclose(f);
  if (parse_firmware() < 0) return -1;
  say("firmware %s: %ld bytes; INIT %d sections, RT %d; flags %08x, PHY %08x, DQA %s, UMAC scan %s, LAR %s",
      fw_ver, fw_size, fw_img[IWM_UCODE_TYPE_INIT].n, fw_img[IWM_UCODE_TYPE_REGULAR].n, capaflags, fw_phy_config,
      isset(enabled_capa, IWM_UCODE_TLV_CAPA_DQA_SUPPORT) ? "yes" : "no",
      isset(enabled_capa, IWM_UCODE_TLV_CAPA_UMAC_SCAN) ? "yes" : "no",
      isset(enabled_capa, IWM_UCODE_TLV_CAPA_LAR_SUPPORT) ? "yes" : "no");
  return 0;
}

/* ---- the chip's state ---- */

static int pci_bus, pci_dev, pci_fn, cap_off;
static uint32_t hw_rev;
static int rfkill;

#define RX_COUNT IWM_RX_RING_COUNT_
#define TX_COUNT IWM_TX_RING_COUNT_
#define CMD_SLOT 4096                     /* a command's room (IWM_MAX_CMD_PAYLOAD_SIZE and its header) */

static struct dma fw_dma, kw_dma, sched_dma, rx_desc, rx_stat, rx_bufs;
static struct dma txq_desc[IWM_MAX_QUEUES];
static struct dma cmd_bufs;
static struct dma tx_bufs;                /* (stage 3: the frames' slots, TX_SLOT each) */
#define TX_SLOT 4096                      /* a slot: the TX command and header, then the body at +512 */
static int cmdqid = IWM_CMD_QUEUE;
static int cmd_cur, cmd_queued;
static int rx_cur;
static uint32_t sched_base;

/* the firmware's answers */
static struct {
  int alive, alive_ok;
  uint32_t error_table, log_table, umac_error_table;
  int init_complete;                      /* IWM_INIT_COMPLETE, IWM_CALIB_COMPLETE */
} uc;
#define INIT_COMPLETE  1
#define CALIB_COMPLETE 2

static int cmd_done[TX_COUNT];
static unsigned char * cmd_resp[TX_COUNT];
static int cmd_resp_max[TX_COUNT], cmd_resp_len[TX_COUNT];

/* the PHY database (the INIT firmware's calibrations, given to the RT one) */
struct phy_entry { uint16_t size; uint8_t * data; };
static struct phy_entry phy_cfg_e, phy_nch_e, phy_papd[IWM_NUM_PAPD_CH_GROUPS_], phy_txp[IWM_NUM_TXP_CH_GROUPS_];

static struct {
  uint8_t hw_addr[6];
  uint16_t nvm_version, n_hw_addrs;
  int band24, band52, n11, ac11, mimo_disable;
  uint8_t radio_type, radio_step, radio_dash, radio_pnum;
  uint8_t valid_tx_ant, valid_rx_ant;
} nvm;

/* the NVM's channels (iwm_nvm_channels, the 7000s'), those valid here */
#define NUM_2GHZ_CHANNELS 14
static const uint8_t nvm_channels[] = {
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
  36, 40, 44, 48, 52, 56, 60, 64,
  100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144,
  149, 153, 157, 161, 165
};
static uint8_t chans[sizeof nvm_channels];
static int nchans;

/* ---- interrupts (masked: polled) ---- */

static void disable_interrupts(void)
{
  wr(IWM_CSR_INT_MASK, 0);
  wr(IWM_CSR_INT, ~0u);                   /* all acknowledged */
  wr(IWM_CSR_FH_INT_STATUS, ~0u);
}

static int check_rfkill(void)
{
  rfkill = (rd(IWM_CSR_GP_CNTRL) & IWM_CSR_GP_CNTRL_REG_FLAG_HW_RF_KILL_SW) == 0;
  return rfkill;
}

/* the firmware's error table, read from the chip (iwm_nic_error) */
struct error_table {
  uint32_t valid, error_id, trm_hw_status0, trm_hw_status1, blink2, ilink1, ilink2,
           data1, data2, data3, bcon_time, tsf_low, tsf_hi, gp1, gp2, fw_rev_type, major, minor,
           hw_ver, brd_ver, log_pc, frame_ptr, stack_ptr, hcmd_ptr, isr0, isr1, isr2, isr3, isr4,
           last_cmd_id, wait_event, l2p_control, l2p_duration, l2p_mhvalid, l2p_addr_match,
           lmpm_pmg_sel, u_timestamp, flow_handler;
} __packed;

static void nic_error(const char * why)
{
  struct error_table t;
  uint32_t base = uc.error_table;
  say("firmware error (%s): CSR_INT %08x, GP_CNTRL %08x, error table at %08x", why,
      rd(IWM_CSR_INT), rd(IWM_CSR_GP_CNTRL), base);
  if (base < 0x400000) return;                 /* (iwm's check: in the chip's SRAM) */
  if (read_mem(base, &t, sizeof t / 4) < 0) return;
  if (!t.valid) { say("  the error table is empty"); return; }
  say("  error %08x, pc blink2 %08x ilink1 %08x ilink2 %08x, data %08x %08x %08x",
      t.error_id, t.blink2, t.ilink1, t.ilink2, t.data1, t.data2, t.data3);
  say("  last command %08x, frame %08x, stack %08x, hcmd %08x, isr %08x %08x %08x %08x %08x",
      t.last_cmd_id, t.frame_ptr, t.stack_ptr, t.hcmd_ptr, t.isr0, t.isr1, t.isr2, t.isr3, t.isr4);
}

/* ---- the RX ring: the firmware's answers and notifications ---- */

static void phy_db_set(const struct iwm_calib_res_notif_phy_db * n)
{
  uint16_t type = n->type, size = n->length, chg = 0;
  struct phy_entry * e = NULL;
  if (type == IWM_PHY_DB_CALIB_CHG_PAPD || type == IWM_PHY_DB_CALIB_CHG_TXP) memcpy(&chg, n->data, 2);
  switch (type) {
  case IWM_PHY_DB_CFG: e = &phy_cfg_e; break;
  case IWM_PHY_DB_CALIB_NCH: e = &phy_nch_e; break;
  case IWM_PHY_DB_CALIB_CHG_PAPD: if (chg < IWM_NUM_PAPD_CH_GROUPS_) e = &phy_papd[chg]; break;
  case IWM_PHY_DB_CALIB_CHG_TXP: if (chg < IWM_NUM_TXP_CH_GROUPS_) e = &phy_txp[chg]; break;
  }
  if (!e) { say("PHY DB: a section of type %u (group %u) not kept", type, chg); return; }
  free(e->data);
  e->data = malloc(size ? size : 1);
  e->size = e->data ? size : 0;
  if (e->data) memcpy(e->data, n->data, size);
}

static int unhandled_said;

/* the scan's (stage 2): the PHY's last word on a frame, the networks
   heard (their beacons and probe responses) */
static struct iwm_rx_phy_info last_phy;
static void rx_mpdu(const uint8_t * d, uint32_t plen);
static void rx_tx_done(struct iwm_rx_packet * pkt, uint32_t plen);
static volatile int scan_complete;
static struct iwm_lmac_scan_complete_notif scan_notif;

static void rx_packet(struct iwm_rx_packet * pkt, uint32_t len)
{
  int qid = pkt->hdr.qid, idx = pkt->hdr.idx;
  uint32_t code = IWM_WIDE_ID(pkt->hdr.flags, pkt->hdr.code);
  uint32_t plen = len - 4 - sizeof pkt->hdr;   /* (its payload) */
  switch (code) {
  case IWM_REPLY_RX_PHY_CMD:
    if (plen >= sizeof last_phy) memcpy(&last_phy, pkt->data, sizeof last_phy);
    return;                                    /* (a frame's: never a command's answer) */
  case IWM_REPLY_RX_MPDU_CMD:
    rx_mpdu(pkt->data, plen);
    return;
  case IWM_SCAN_ITERATION_COMPLETE:
    if (plen >= sizeof scan_notif) memcpy(&scan_notif, pkt->data, sizeof scan_notif);
    scan_complete = 1;
    break;
  case IWM_SCAN_OFFLOAD_COMPLETE:
    scan_complete = 1;
    break;
  case IWM_TX_CMD:
    rx_tx_done(pkt, plen);
    return;                                    /* (a frame's, on its own queue) */
  case IWM_TIME_EVENT_NOTIFICATION: {
    struct iwm_time_event_notif n;
    if (plen >= sizeof n) { memcpy(&n, pkt->data, sizeof n); say("  time event: action %x, status %u", n.action, n.status); }
    break;
  }
  case IWM_MISSED_BEACONS_NOTIFICATION:
    say("  beacons missed");
    break;
  case IWM_MCC_CHUB_UPDATE_CMD: {
    const uint8_t * m = pkt->data;             /* (its MCC: two letters, the first byte the second) */
    if (plen >= 2) say("the firmware's country: %c%c", m[1] >= 32 ? m[1] : '?', m[0] >= 32 ? m[0] : '?');
    break;
  }
  case IWM_WIDE_ID(IWM_PHY_OPS_GROUP, IWM_DTS_MEASUREMENT_NOTIF_WIDE):
    break;
  case IWM_ALIVE: {
    if (plen == sizeof (struct iwm_alive_resp_v3)) {
      struct iwm_alive_resp_v3 * r = (void *)pkt->data;
      uc.error_table = r->error_event_table_ptr;
      uc.log_table = r->log_event_table_ptr;
      sched_base = r->scd_base_ptr;
      uc.umac_error_table = r->error_info_addr;
      uc.alive_ok = r->status == IWM_ALIVE_STATUS_OK;
    } else if (plen == sizeof (struct iwm_alive_resp_v2)) {
      struct iwm_alive_resp_v2 * r = (void *)pkt->data;
      uc.error_table = r->error_event_table_ptr;
      uc.log_table = r->log_event_table_ptr;
      sched_base = r->scd_base_ptr;
      uc.umac_error_table = r->error_info_addr;
      uc.alive_ok = r->status == IWM_ALIVE_STATUS_OK;
    } else if (plen == sizeof (struct iwm_alive_resp_v1)) {
      struct iwm_alive_resp_v1 * r = (void *)pkt->data;
      uc.error_table = r->error_event_table_ptr;
      uc.log_table = r->log_event_table_ptr;
      sched_base = r->scd_base_ptr;
      uc.alive_ok = r->status == IWM_ALIVE_STATUS_OK;
    } else
      say("ALIVE of %u bytes: a version not known", plen);
    uc.alive = 1;
    break;
  }
  case IWM_CALIB_RES_NOTIF_PHY_DB:
    phy_db_set((void *)pkt->data);
    uc.init_complete |= CALIB_COMPLETE;
    break;
  case IWM_INIT_COMPLETE_NOTIF:
    uc.init_complete |= INIT_COMPLETE;
    break;
  case IWM_REPLY_ERROR: {
    struct iwm_error_resp * r = (void *)pkt->data;
    say("the firmware's REPLY_ERROR: type %08x, command %02x, sequence %04x, timestamp %u",
        r->error_type, r->cmd_id, r->bad_cmd_seq_num, r->timestamp);
    break;
  }
  case IWM_MFUART_LOAD_NOTIFICATION:
  case IWM_PHY_DB_CMD:
  case IWM_DTS_MEASUREMENT_NOTIFICATION:
  case IWM_STATISTICS_NOTIFICATION:
    break;
  default:
    if ((qid & 0x80) && unhandled_said < 20) {
      unhandled_said++;
      say("a notification %04x (%u bytes) not handled", code, plen);
    }
    break;
  }
  /* an answer to a command of ours (bit 7 of qid: the firmware's own) */
  if (!(qid & 0x80) && qid == cmdqid && idx < TX_COUNT) {
    if (cmd_resp[idx]) {
      uint32_t n = len < (uint32_t)cmd_resp_max[idx] ? len : (uint32_t)cmd_resp_max[idx];
      memcpy(cmd_resp[idx], pkt, n);
      cmd_resp_len[idx] = (int)n;
    }
    cmd_done[idx] = 1;
    if (cmd_queued > 0 && --cmd_queued == 0) nic_unlock();   /* (the 7000s: locked while commands run) */
  }
}

static int rx_valid(const struct iwm_rx_packet * pkt)
{
  return !(pkt->hdr.qid == 0 && pkt->hdr.idx == 0 && pkt->hdr.code == 0 && pkt->hdr.flags == 0) &&
         pkt->len_n_flags != IWM_FH_RSCSR_FRAME_INVALID;
}

static void rx_buffer(unsigned char * buf)
{
  uint32_t off = 0;
  const uint32_t minsz = 4 + sizeof (struct iwm_cmd_header);
  while (off + minsz < IWM_RBUF_SIZE_) {
    struct iwm_rx_packet * pkt = (void *)(buf + off);
    uint32_t len;
    if (!rx_valid(pkt)) break;
    len = 4 + (pkt->len_n_flags & IWM_FH_RSCSR_FRAME_SIZE_MSK);
    if (len < minsz || len > IWM_RBUF_SIZE_ - off) break;
    rx_packet(pkt, len);
    off += (len + IWM_FH_RSCSR_FRAME_ALIGN - 1) & ~(uint32_t)(IWM_FH_RSCSR_FRAME_ALIGN - 1);
  }
}

/* the RX ring's new buffers, as its status says (iwm_notif_intr) */
static void rx_poll(void)
{
  volatile struct iwm_rb_status * st = rx_stat.va;
  int hw = (st->closed_rb_num & 0xfff) & (RX_COUNT - 1), w;
  if (rx_cur == hw) return;
  while (rx_cur != hw) {
    unsigned char * b = (unsigned char *)rx_bufs.va + (unsigned long)rx_cur * IWM_RBUF_SIZE_;
    rx_buffer(b);
    memset(b, 0, 16);                         /* (a stale header never taken again) */
    rx_cur = (rx_cur + 1) & (RX_COUNT - 1);
  }
  w = hw == 0 ? RX_COUNT - 1 : hw - 1;
  wr(IWM_FH_RSCSR_CHNL0_WPTR, (uint32_t)w & ~7u);
}

/* the chip's error bits: 0, or -1 (said) */
static int check_errors(void)
{
  uint32_t r = rd(IWM_CSR_INT);
  if (r == 0xffffffff || (r & 0xfffffff0) == 0xa5a5a5a0) { say("the chip is gone (CSR_INT %08x)", r); return -1; }
  if (r & IWM_CSR_INT_BIT_SW_ERR) { wr(IWM_CSR_INT, IWM_CSR_INT_BIT_SW_ERR); nic_error("SW_ERR"); return -1; }
  if (r & IWM_CSR_INT_BIT_HW_ERR) { wr(IWM_CSR_INT, IWM_CSR_INT_BIT_HW_ERR); nic_error("HW_ERR"); return -1; }
  if (r & IWM_CSR_INT_BIT_RF_KILL) { wr(IWM_CSR_INT, IWM_CSR_INT_BIT_RF_KILL); say("RF kill: %s", check_rfkill() ? "on" : "off"); }
  return 0;
}

/* wait (polling the RX ring) until *flag has all of want, up to ms */
static int wait_for(volatile int * flag, int want, int ms)
{
  long long end = now_us() + ms * 1000LL;
  for (;;) {
    rx_poll();
    if ((*flag & want) == want) return 0;
    if (check_errors() < 0) return -1;
    if (now_us() >= end) return -1;
    mynos_sleep(500);
  }
}

/* ---- commands (iwm_send_cmd): on the command queue, an answer awaited ---- */

static void update_sched(int qid, int idx, uint8_t sta_id, uint16_t len)
{
  struct iwm_agn_scd_bc_tbl * t = sched_dma.va;
  uint16_t val;
  len += IWM_TX_CRC_SIZE + IWM_TX_DELIMITER_SIZE;
  if (capaflags & IWM_UCODE_TLV_FLAGS_DW_BC_TABLE) len = (uint16_t)((len + 3) / 4);
  val = (uint16_t)(sta_id << 12 | len);
  t[qid].tfd_offset[idx] = val;
  if (idx < IWM_TFD_QUEUE_SIZE_BC_DUP) t[qid].tfd_offset[IWM_TFD_QUEUE_SIZE_MAX + idx] = val;
}

#define CMD_ASYNC 1

/* the command id (with its group: iwm_cmd_id), from up to two pieces of
   data; resp (resp_max bytes) its answer's packet, if wanted. 0, or -1 */
static int send_cmd2(uint32_t id, int flags, const void * d0, int l0, const void * d1, int l1,
                     void * resp, int resp_max, int * resp_len)
{
  struct iwm_tfd * desc = (struct iwm_tfd *)txq_desc[cmdqid].va;
  struct iwm_device_cmd * cmd;
  unsigned long paddr;
  int idx = cmd_cur, group = iwm_cmd_groupid(id), hdrlen, paylen = l0 + l1;
  unsigned char * data;
  uint32_t lo;
  if (paylen > (int)IWM_MAX_CMD_PAYLOAD_SIZE) { say("a command of %d bytes: too big", paylen); return -1; }
  cmd = (struct iwm_device_cmd *)((unsigned char *)cmd_bufs.va + (unsigned long)idx * CMD_SLOT);
  paddr = cmd_bufs.pa + (unsigned long)idx * CMD_SLOT;
  memset(cmd, 0, 16);
  if (group != 0) {
    hdrlen = sizeof cmd->hdr_wide;
    cmd->hdr_wide.opcode = iwm_cmd_opcode(id);
    cmd->hdr_wide.group_id = (uint8_t)group;
    cmd->hdr_wide.qid = (uint8_t)cmdqid;
    cmd->hdr_wide.idx = (uint8_t)idx;
    cmd->hdr_wide.length = (uint16_t)paylen;
    cmd->hdr_wide.version = iwm_cmd_version(id);
    data = cmd->data_wide;
  } else {
    hdrlen = sizeof cmd->hdr;
    cmd->hdr.code = (uint8_t)id;
    cmd->hdr.flags = 0;
    cmd->hdr.qid = (uint8_t)cmdqid;
    cmd->hdr.idx = (uint8_t)idx;
    data = cmd->data;
  }
  if (l0) memcpy(data, d0, (size_t)l0);
  if (l1) memcpy(data + l0, d1, (size_t)l1);
  memset(&desc[idx], 0, sizeof desc[idx]);
  lo = (uint32_t)paddr;
  memcpy(&desc[idx].tbs[0].lo, &lo, 4);
  desc[idx].tbs[0].hi_n_len = (uint16_t)(iwm_get_dma_hi_addr(paddr) | ((hdrlen + paylen) << 4));
  desc[idx].num_tbs = 1;
  cmd_done[idx] = 0;
  cmd_resp[idx] = resp;
  cmd_resp_max[idx] = resp_max;
  cmd_resp_len[idx] = 0;
  if (cmd_queued == 0 && !nic_lock()) return -1;    /* (the 7000s: awake while commands run) */
  update_sched(cmdqid, idx, 0, 0);
  cmd_queued++;
  cmd_cur = (cmd_cur + 1) % TX_COUNT;
  __sync_synchronize();
  wr(IWM_HBUS_TARG_WRPTR, (uint32_t)(cmdqid << 8 | cmd_cur));
  if (flags & CMD_ASYNC) return 0;
  if (wait_for(&cmd_done[idx], 1, 2000) < 0) {
    say("command %04x: no answer", id);
    cmd_resp[idx] = NULL;
    return -1;
  }
  cmd_resp[idx] = NULL;
  if (resp_len) *resp_len = cmd_resp_len[idx];
  if (resp && cmd_resp_len[idx] >= 8 && (((struct iwm_rx_packet *)resp)->hdr.flags & IWM_CMD_FAILED_MSK)) {
    say("command %04x: failed", id);
    return -1;
  }
  return 0;
}

static int send_cmd(uint32_t id, int flags, const void * d, int l)
{
  return send_cmd2(id, flags, d, l, NULL, 0, NULL, 0, NULL);
}

/* ---- the chip up and down (APM) ---- */

static int set_hw_ready(void)
{
  int ready;
  setbits(IWM_CSR_HW_IF_CONFIG_REG, IWM_CSR_HW_IF_CONFIG_REG_BIT_NIC_READY);
  ready = poll_bit(IWM_CSR_HW_IF_CONFIG_REG, IWM_CSR_HW_IF_CONFIG_REG_BIT_NIC_READY,
                   IWM_CSR_HW_IF_CONFIG_REG_BIT_NIC_READY, 50);
  if (ready) setbits(IWM_CSR_MBOX_SET_REG, IWM_CSR_MBOX_SET_REG_OS_ALIVE);
  return ready;
}

static int prepare_card_hw(void)
{
  int t = 0, n;
  if (set_hw_ready()) return 0;
  setbits(IWM_CSR_DBG_LINK_PWR_MGMT_REG, IWM_CSR_RESET_LINK_PWR_MGMT_DISABLED);
  udelay(1000);
  for (n = 0; n < 10; n++) {
    setbits(IWM_CSR_HW_IF_CONFIG_REG, IWM_CSR_HW_IF_CONFIG_REG_PREPARE);
    do {
      if (set_hw_ready()) return 0;
      udelay(200);
      t += 200;
    } while (t < 150000);
    udelay(25000);
  }
  say("the chip is not ready (HW_IF_CONFIG %08x)", rd(IWM_CSR_HW_IF_CONFIG_REG));
  return -1;
}

static void apm_config(void)
{
  uint32_t lctl = cap_off ? pci_read32(pci_bus, pci_dev, pci_fn, cap_off + 0x10) : 0;
  if (lctl & 0x2)                             /* (Link Control's ASPM L1) */
    setbits(IWM_CSR_GIO_REG, IWM_CSR_GIO_REG_VAL_L0S_ENABLED);
  else
    clrbits(IWM_CSR_GIO_REG, IWM_CSR_GIO_REG_VAL_L0S_ENABLED);
}

static int apm_init(void)
{
  setbits(IWM_CSR_GIO_CHICKEN_BITS, IWM_CSR_GIO_CHICKEN_BITS_REG_BIT_DIS_L0S_EXIT_TIMER);
  setbits(IWM_CSR_GIO_CHICKEN_BITS, IWM_CSR_GIO_CHICKEN_BITS_REG_BIT_L1A_NO_L0S_RX);
  setbits(IWM_CSR_DBG_HPET_MEM_REG, IWM_CSR_DBG_HPET_MEM_REG_VAL);
  setbits(IWM_CSR_HW_IF_CONFIG_REG, IWM_CSR_HW_IF_CONFIG_REG_BIT_HAP_WAKE_L1A);
  apm_config();
  setbits(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_FLAG_INIT_DONE);
  if (!poll_bit(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_FLAG_MAC_CLOCK_READY,
                IWM_CSR_GP_CNTRL_REG_FLAG_MAC_CLOCK_READY, 25000)) {
    say("the MAC's clock is not ready (GP_CNTRL %08x)", rd(IWM_CSR_GP_CNTRL));
    return -1;
  }
  /* the 7000s: the DMA's clock, L1-Active off, the RF kill's APMG interrupt cleared */
  if (nic_lock()) { write_prph(IWM_APMG_CLK_EN_REG, IWM_APMG_CLK_VAL_DMA_CLK_RQT); nic_unlock(); }
  udelay(20);
  if (set_bits_prph(IWM_APMG_PCIDEV_STT_REG, IWM_APMG_PCIDEV_STT_VAL_L1_ACT_DIS) < 0) return -1;
  if (nic_lock()) { write_prph(IWM_APMG_RTC_INT_STT_REG, IWM_APMG_RTC_INT_STT_RFKILL); nic_unlock(); }
  return 0;
}

static void apm_stop(void)
{
  setbits(IWM_CSR_DBG_LINK_PWR_MGMT_REG, IWM_CSR_RESET_LINK_PWR_MGMT_DISABLED);
  setbits(IWM_CSR_HW_IF_CONFIG_REG, IWM_CSR_HW_IF_CONFIG_REG_PREPARE | IWM_CSR_HW_IF_CONFIG_REG_ENABLE_PME);
  udelay(1000);
  clrbits(IWM_CSR_DBG_LINK_PWR_MGMT_REG, IWM_CSR_RESET_LINK_PWR_MGMT_DISABLED);
  udelay(5000);
  setbits(IWM_CSR_RESET, IWM_CSR_RESET_REG_FLAG_STOP_MASTER);
  if (!poll_bit(IWM_CSR_RESET, IWM_CSR_RESET_REG_FLAG_MASTER_DISABLED,
                IWM_CSR_RESET_REG_FLAG_MASTER_DISABLED, 100))
    say("the bus master did not stop");
  clrbits(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_FLAG_INIT_DONE);
}

static int start_hw(void)
{
  if (prepare_card_hw() < 0) return -1;
  wr(IWM_CSR_RESET, IWM_CSR_RESET_REG_FLAG_SW_RESET);
  udelay(5000);
  if (apm_init() < 0) return -1;
  disable_interrupts();
  check_rfkill();
  return 0;
}

static void reset_rings(void)
{
  int q;
  rx_cur = 0;
  memset(rx_stat.va, 0, 16);
  memset(rx_bufs.va, 0, (unsigned long)RX_COUNT * IWM_RBUF_SIZE_);
  for (q = 0; q < IWM_MAX_QUEUES; q++) memset(txq_desc[q].va, 0, TX_COUNT * sizeof (struct iwm_tfd));
  cmd_cur = 0;
  cmd_queued = 0;
  memset(cmd_done, 0, sizeof cmd_done);
}

static void stop_device(void)
{
  int ch, n;
  disable_interrupts();
  if (nic_lock()) {
    write_prph(IWM_SCD_TXFACT, 0);
    for (ch = 0; ch < IWM_FH_TCSR_CHNL_NUM; ch++) {
      wr(IWM_FH_TCSR_CHNL_TX_CONFIG_REG(ch), 0);
      for (n = 0; n < 200; n++) {
        if (rd(IWM_FH_TSSR_TX_STATUS_REG) & IWM_FH_TSSR_TX_STATUS_REG_MSK_CHNL_IDLE(ch)) break;
        udelay(20);
      }
    }
    nic_unlock();
  }
  if (nic_lock()) {                           /* (the RX DMA stopped) */
    wr(IWM_FH_MEM_RCSR_CHNL0_CONFIG_REG, 0);
    for (n = 0; n < 1000; n++) {
      if (rd(IWM_FH_MEM_RSSR_RX_STATUS_REG) & IWM_FH_RSSR_CHNL0_RX_STATUS_CHNL_IDLE) break;
      udelay(10);
    }
    nic_unlock();
  }
  reset_rings();
  if (nic_lock()) { write_prph(IWM_APMG_CLK_DIS_REG, IWM_APMG_CLK_VAL_DMA_CLK_RQT); nic_unlock(); }
  udelay(5);
  clrbits(IWM_CSR_GP_CNTRL, IWM_CSR_GP_CNTRL_REG_FLAG_MAC_ACCESS_REQ);
  nic_locks = 0;
  apm_stop();
  wr(IWM_CSR_RESET, IWM_CSR_RESET_REG_FLAG_SW_RESET);
  udelay(5000);
  disable_interrupts();
  check_rfkill();
  prepare_card_hw();
}

/* ---- the NIC's DMA (iwm_nic_init) ---- */

static void nic_config(void)
{
  uint32_t type = (fw_phy_config & IWM_FW_PHY_CFG_RADIO_TYPE) >> IWM_FW_PHY_CFG_RADIO_TYPE_POS;
  uint32_t step = (fw_phy_config & IWM_FW_PHY_CFG_RADIO_STEP) >> IWM_FW_PHY_CFG_RADIO_STEP_POS;
  uint32_t dash = (fw_phy_config & IWM_FW_PHY_CFG_RADIO_DASH) >> IWM_FW_PHY_CFG_RADIO_DASH_POS;
  uint32_t v = 0, mask;
  v |= IWM_CSR_HW_REV_STEP(hw_rev) << IWM_CSR_HW_IF_CONFIG_REG_POS_MAC_STEP;
  v |= IWM_CSR_HW_REV_DASH(hw_rev) << IWM_CSR_HW_IF_CONFIG_REG_POS_MAC_DASH;
  v |= type << IWM_CSR_HW_IF_CONFIG_REG_POS_PHY_TYPE;
  v |= step << IWM_CSR_HW_IF_CONFIG_REG_POS_PHY_STEP;
  v |= dash << IWM_CSR_HW_IF_CONFIG_REG_POS_PHY_DASH;
  mask = IWM_CSR_HW_IF_CONFIG_REG_MSK_MAC_DASH | IWM_CSR_HW_IF_CONFIG_REG_MSK_MAC_STEP |
         IWM_CSR_HW_IF_CONFIG_REG_MSK_PHY_STEP | IWM_CSR_HW_IF_CONFIG_REG_MSK_PHY_DASH |
         IWM_CSR_HW_IF_CONFIG_REG_MSK_PHY_TYPE | IWM_CSR_HW_IF_CONFIG_REG_BIT_RADIO_SI |
         IWM_CSR_HW_IF_CONFIG_REG_BIT_MAC_SI;
  wr(IWM_CSR_HW_IF_CONFIG_REG, (rd(IWM_CSR_HW_IF_CONFIG_REG) & ~mask) | v);
  set_bits_mask_prph(IWM_APMG_PS_CTRL_REG, IWM_APMG_PS_CTRL_EARLY_PWR_OFF_RESET_DIS,
                     ~IWM_APMG_PS_CTRL_EARLY_PWR_OFF_RESET_DIS);
}

static int nic_rx_init(void)
{
  int n;
  memset(rx_stat.va, 0, 16);
  if (!nic_lock()) return -1;
  wr(IWM_FH_MEM_RCSR_CHNL0_CONFIG_REG, 0);
  for (n = 0; n < 1000; n++) {
    if (rd(IWM_FH_MEM_RSSR_RX_STATUS_REG) & IWM_FH_RSSR_CHNL0_RX_STATUS_CHNL_IDLE) break;
    udelay(10);
  }
  wr(IWM_FH_MEM_RCSR_CHNL0_RBDCB_WPTR, 0);
  wr(IWM_FH_MEM_RCSR_CHNL0_FLUSH_RB_REQ, 0);
  wr(IWM_FH_RSCSR_CHNL0_RDPTR, 0);
  wr(IWM_FH_RSCSR_CHNL0_RBDCB_WPTR_REG, 0);
  wr(IWM_FH_RSCSR_CHNL0_RBDCB_BASE_REG, (uint32_t)(rx_desc.pa >> 8));
  wr(IWM_FH_RSCSR_CHNL0_STTS_WPTR_REG, (uint32_t)(rx_stat.pa >> 4));
  wr(IWM_FH_MEM_RCSR_CHNL0_CONFIG_REG,
     IWM_FH_RCSR_RX_CONFIG_CHNL_EN_ENABLE_VAL | IWM_FH_RCSR_CHNL0_RX_IGNORE_RXF_EMPTY |
     IWM_FH_RCSR_CHNL0_RX_CONFIG_IRQ_DEST_INT_HOST_VAL |
     (IWM_RX_RB_TIMEOUT << IWM_FH_RCSR_RX_CONFIG_REG_IRQ_RBTH_POS) |
     IWM_FH_RCSR_RX_CONFIG_REG_VAL_RB_SIZE_4K |
     IWM_RX_QUEUE_SIZE_LOG << IWM_FH_RCSR_RX_CONFIG_RBDCB_SIZE_POS);
  wr8(IWM_CSR_INT_COALESCING, IWM_HOST_INT_TIMEOUT_DEF);
  nic_unlock();
  wr(IWM_FH_RSCSR_CHNL0_WPTR, 8);
  return 0;
}

static int nic_tx_init(void)
{
  int q, err;
  if (!nic_lock()) return -1;
  write_prph(IWM_SCD_TXFACT, 0);
  wr(IWM_FH_KW_MEM_ADDR_REG, (uint32_t)(kw_dma.pa >> 4));
  for (q = 0; q < IWM_MAX_QUEUES; q++) wr(IWM_FH_MEM_CBBC_QUEUE(q), (uint32_t)(txq_desc[q].pa >> 8));
  err = set_bits_prph(IWM_SCD_GP_CTRL, IWM_SCD_GP_CTRL_AUTO_ACTIVE_MODE | IWM_SCD_GP_CTRL_ENABLE_31_QUEUES);
  nic_unlock();
  return err;
}

static int nic_init(void)
{
  if (apm_init() < 0) return -1;
  set_bits_mask_prph(IWM_APMG_PS_CTRL_REG, IWM_APMG_PS_CTRL_VAL_PWR_SRC_VMAIN, ~IWM_APMG_PS_CTRL_MSK_PWR_SRC);
  nic_config();
  if (nic_rx_init() < 0 || nic_tx_init() < 0) return -1;
  setbits(IWM_CSR_MAC_SHADOW_REG_CTRL, 0x800fffff);
  return 0;
}

/* ---- the firmware into the chip ---- */

static int load_chunk(uint32_t dst, const uint8_t * chunk, uint32_t n)
{
  long long end;
  int ext = dst >= IWM_FW_MEM_EXTENDED_START && dst <= IWM_FW_MEM_EXTENDED_END;
  memcpy(fw_dma.va, chunk, n);
  if (ext && set_bits_prph(IWM_LMPM_CHICK, IWM_LMPM_CHICK_EXTENDED_ADDR_SPACE) < 0) return -1;
  wr(IWM_CSR_INT, IWM_CSR_INT_BIT_FH_TX);
  if (!nic_lock()) return -1;
  wr(IWM_FH_TCSR_CHNL_TX_CONFIG_REG(IWM_FH_SRVC_CHNL), IWM_FH_TCSR_TX_CONFIG_REG_VAL_DMA_CHNL_PAUSE);
  wr(IWM_FH_SRVC_CHNL_SRAM_ADDR_REG(IWM_FH_SRVC_CHNL), dst);
  wr(IWM_FH_TFDIB_CTRL0_REG(IWM_FH_SRVC_CHNL), (uint32_t)(fw_dma.pa & IWM_FH_MEM_TFDIB_DRAM_ADDR_LSB_MSK));
  wr(IWM_FH_TFDIB_CTRL1_REG(IWM_FH_SRVC_CHNL),
     ((uint32_t)iwm_get_dma_hi_addr(fw_dma.pa) << IWM_FH_MEM_TFDIB_REG1_ADDR_BITSHIFT) | n);
  wr(IWM_FH_TCSR_CHNL_TX_BUF_STS_REG(IWM_FH_SRVC_CHNL),
     1 << IWM_FH_TCSR_CHNL_TX_BUF_STS_REG_POS_TB_NUM | 1 << IWM_FH_TCSR_CHNL_TX_BUF_STS_REG_POS_TB_IDX |
     IWM_FH_TCSR_CHNL_TX_BUF_STS_REG_VAL_TFDB_VALID);
  wr(IWM_FH_TCSR_CHNL_TX_CONFIG_REG(IWM_FH_SRVC_CHNL),
     IWM_FH_TCSR_TX_CONFIG_REG_VAL_DMA_CHNL_ENABLE | IWM_FH_TCSR_TX_CONFIG_REG_VAL_DMA_CREDIT_DISABLE |
     IWM_FH_TCSR_TX_CONFIG_REG_VAL_CIRQ_HOST_ENDTFD);
  nic_unlock();
  /* its end: CSR_INT's FH_TX (polled) */
  end = now_us() + 1000000;
  while (!(rd(IWM_CSR_INT) & IWM_CSR_INT_BIT_FH_TX)) {
    if (now_us() >= end) {
      say("firmware chunk at %08x (%u bytes): not loaded (CSR_INT %08x, FH_INT %08x)", dst, n,
          rd(IWM_CSR_INT), rd(IWM_CSR_FH_INT_STATUS));
      return -1;
    }
    mynos_sleep(100);
  }
  wr(IWM_CSR_INT, IWM_CSR_INT_BIT_FH_TX);
  wr(IWM_CSR_FH_INT_STATUS, IWM_CSR_FH_INT_TX_MASK);
  if (ext && clear_bits_prph(IWM_LMPM_CHICK, IWM_LMPM_CHICK_EXTENDED_ADDR_SPACE) < 0) return -1;
  return 0;
}

static int load_firmware(int type)
{
  struct img * im = &fw_img[type];
  int i;
  uint32_t off;
  for (i = 0; i < im->n; i++) {
    const struct sect * s = &im->s[i];
    /* (iwm: the 7000s' sections end at a separator, or none) */
    if (s->devoff == IWM_CPU1_CPU2_SEPARATOR_SECTION || s->devoff == IWM_PAGING_SEPARATOR_SECTION) break;
    if (s->len > IWM_FWDMASEGSZ_) { say("firmware section %d: %u bytes, too big", i, s->len); return -1; }
    for (off = 0; off < s->len; off += IWM_FH_MEM_TB_MAX_LENGTH) {
      uint32_t n = s->len - off < IWM_FH_MEM_TB_MAX_LENGTH ? s->len - off : IWM_FH_MEM_TB_MAX_LENGTH;
      if (load_chunk(s->devoff + off, s->data + off, n) < 0) {
        say("firmware section %d of %d (at %08x): failed", i, im->n, s->devoff);
        return -1;
      }
    }
  }
  disable_interrupts();
  wr(IWM_CSR_RESET, 0);                       /* the chip's processor started */
  return 0;
}

static int start_fw(int type)
{
  wr(IWM_CSR_INT, ~0u);
  if (nic_init() < 0) { say("the NIC's init failed"); return -1; }
  wr(IWM_CSR_UCODE_DRV_GP1_CLR, IWM_CSR_UCODE_SW_BIT_RFKILL);
  wr(IWM_CSR_UCODE_DRV_GP1_CLR, IWM_CSR_UCODE_DRV_GP1_BIT_CMD_BLOCKED);
  wr(IWM_CSR_INT, ~0u);
  wr(IWM_CSR_UCODE_DRV_GP1_CLR, IWM_CSR_UCODE_SW_BIT_RFKILL);
  wr(IWM_CSR_UCODE_DRV_GP1_CLR, IWM_CSR_UCODE_SW_BIT_RFKILL);
  memset(&uc, 0, sizeof uc);
  if (load_firmware(type) < 0) return -1;
  if (wait_for(&uc.alive, 1, 1000) < 0 || !uc.alive_ok) {
    say("the %s firmware is not alive (%s)", type == IWM_UCODE_TYPE_INIT ? "INIT" : "RT",
        uc.alive ? "its status not OK" : "no ALIVE");
    return -1;
  }
  say("the %s firmware alive: scheduler at %08x, error table %08x", type == IWM_UCODE_TYPE_INIT ? "INIT" : "RT",
      sched_base, uc.error_table);
  return 0;
}

static int enable_ac_txq(int qid, int fifo)
{
  wr(IWM_HBUS_TARG_WRPTR, (uint32_t)(qid << 8 | 0));
  write_prph(IWM_SCD_QUEUE_STATUS_BITS(qid), (0 << IWM_SCD_QUEUE_STTS_REG_POS_ACTIVE) |
             (1 << IWM_SCD_QUEUE_STTS_REG_POS_SCD_ACT_EN));
  write_prph(IWM_SCD_AGGR_SEL, read_prph(IWM_SCD_AGGR_SEL) & ~(1u << qid));
  write_prph(IWM_SCD_QUEUE_RDPTR(qid), 0);
  write_mem32(sched_base + IWM_SCD_CONTEXT_QUEUE_OFFSET(qid), 0);
  write_mem32(sched_base + IWM_SCD_CONTEXT_QUEUE_OFFSET(qid) + 4,
              ((IWM_FRAME_LIMIT << IWM_SCD_QUEUE_CTX_REG2_WIN_SIZE_POS) & IWM_SCD_QUEUE_CTX_REG2_WIN_SIZE_MSK) |
              ((IWM_FRAME_LIMIT << IWM_SCD_QUEUE_CTX_REG2_FRAME_LIMIT_POS) & IWM_SCD_QUEUE_CTX_REG2_FRAME_LIMIT_MSK));
  write_prph(IWM_SCD_QUEUE_STATUS_BITS(qid), (1 << IWM_SCD_QUEUE_STTS_REG_POS_ACTIVE) |
             (fifo << IWM_SCD_QUEUE_STTS_REG_POS_TXF) | (1 << IWM_SCD_QUEUE_STTS_REG_POS_WSL) |
             IWM_SCD_QUEUE_STTS_REG_MSK);
  if (qid == cmdqid) write_prph(IWM_SCD_EN_CTRL, read_prph(IWM_SCD_EN_CTRL) | (1u << qid));
  return 0;
}

static int post_alive(void)
{
  int ch, nwords;
  if (!nic_lock()) return -1;
  (void)read_prph(IWM_SCD_SRAM_BASE_ADDR);
  nic_unlock();
  nwords = (IWM_SCD_TRANS_TBL_MEM_UPPER_BOUND - IWM_SCD_CONTEXT_MEM_LOWER_BOUND) / 4;
  if (write_mem(sched_base + IWM_SCD_CONTEXT_MEM_LOWER_BOUND, NULL, nwords) < 0) return -1;
  if (!nic_lock()) return -1;
  write_prph(IWM_SCD_DRAM_BASE_ADDR, (uint32_t)(sched_dma.pa >> 10));
  write_prph(IWM_SCD_CHAINEXT_EN, 0);
  enable_ac_txq(cmdqid, IWM_TX_FIFO_CMD);
  write_prph(IWM_SCD_TXFACT, 0xff);
  for (ch = 0; ch < IWM_FH_TCSR_CHNL_NUM; ch++)
    wr(IWM_FH_TCSR_CHNL_TX_CONFIG_REG(ch), IWM_FH_TCSR_TX_CONFIG_REG_VAL_DMA_CHNL_ENABLE |
       IWM_FH_TCSR_TX_CONFIG_REG_VAL_DMA_CREDIT_ENABLE);
  setbits(IWM_FH_TX_CHICKEN_BITS_REG, IWM_FH_TX_CHICKEN_BITS_SCD_AUTO_RETRY_EN);
  nic_unlock();
  return clear_bits_prph(IWM_APMG_PCIDEV_STT_REG, IWM_APMG_PCIDEV_STT_VAL_L1_ACT_DIS);
}

static int load_ucode_wait_alive(int type)
{
  cmdqid = isset(enabled_capa, IWM_UCODE_TLV_CAPA_DQA_SUPPORT) ? IWM_DQA_CMD_QUEUE : IWM_CMD_QUEUE;
  if (start_fw(type) < 0) return -1;
  if (post_alive() < 0) { say("post-alive setup failed"); return -1; }
  if (fw_img[type].paging) say("the firmware asks for paging (%u bytes): not done", fw_img[type].paging);
  return 0;
}

/* ---- commands of the INIT and RT firmwares ---- */

static int send_bt_init_conf(void)
{
  struct iwm_bt_coex_cmd c;
  memset(&c, 0, sizeof c);
  c.mode = IWM_BT_COEX_WIFI;
  c.enabled_modules = IWM_BT_COEX_HIGH_BAND_RET;
  return send_cmd(IWM_BT_CONFIG, 0, &c, sizeof c);
}

static uint8_t valid_tx_ant(void)
{
  uint8_t a = (uint8_t)((fw_phy_config & IWM_FW_PHY_CFG_TX_CHAIN) >> IWM_FW_PHY_CFG_TX_CHAIN_POS);
  if (nvm.valid_tx_ant) a &= nvm.valid_tx_ant;
  return a;
}

static int send_tx_ant_cfg(uint8_t ant)
{
  struct iwm_tx_ant_cfg_cmd c = { .valid = ant };
  return send_cmd(IWM_TX_ANT_CONFIGURATION_CMD, 0, &c, sizeof c);
}

static int send_phy_cfg_cmd(int type)
{
  struct iwm_phy_cfg_cmd c;
  c.phy_cfg = fw_phy_config;
  c.calib_control.event_trigger = default_calib[type].event;
  c.calib_control.flow_trigger = default_calib[type].flow;
  return send_cmd(IWM_PHY_CONFIGURATION_CMD, 0, &c, sizeof c);
}

static const uint32_t sf_full_timeout_def[IWM_SF_NUM_SCENARIO][IWM_SF_NUM_TIMEOUT_TYPES] = {
  { IWM_SF_SINGLE_UNICAST_AGING_TIMER_DEF, IWM_SF_SINGLE_UNICAST_IDLE_TIMER_DEF },
  { IWM_SF_AGG_UNICAST_AGING_TIMER_DEF, IWM_SF_AGG_UNICAST_IDLE_TIMER_DEF },
  { IWM_SF_MCAST_AGING_TIMER_DEF, IWM_SF_MCAST_IDLE_TIMER_DEF },
  { IWM_SF_BA_AGING_TIMER_DEF, IWM_SF_BA_IDLE_TIMER_DEF },
  { IWM_SF_TX_RE_AGING_TIMER_DEF, IWM_SF_TX_RE_IDLE_TIMER_DEF },
};

/* the smart FIFO: unassociated (iwm_sf_config's SF_INIT_OFF) */
static int sf_config_init_off(void)
{
  struct iwm_sf_cfg_cmd c;
  int i, j;
  memset(&c, 0, sizeof c);
  c.state = IWM_SF_INIT_OFF;
  c.watermark[IWM_SF_LONG_DELAY_ON] = IWM_SF_W_MARK_SCAN;
  c.watermark[IWM_SF_FULL_ON] = IWM_SF_W_MARK_MIMO2;
  for (i = 0; i < IWM_SF_NUM_SCENARIO; i++)
    for (j = 0; j < IWM_SF_NUM_TIMEOUT_TYPES; j++)
      c.long_delay_timeouts[i][j] = IWM_SF_LONG_DELAY_AGING_TIMER;
  memcpy(c.full_on_timeouts, sf_full_timeout_def, sizeof sf_full_timeout_def);
  return send_cmd(IWM_REPLY_SF_CFG_CMD, CMD_ASYNC, &c, sizeof c);
}

static int send_phy_db_cmd(uint16_t type, uint16_t len, const void * data)
{
  struct iwm_phy_db_cmd c;
  c.type = type;
  c.length = len;
  return send_cmd2(IWM_PHY_DB_CMD, CMD_ASYNC, &c, sizeof c, data, len, NULL, 0, NULL);
}

static int send_phy_db_data(void)
{
  int i;
  if (!phy_cfg_e.data || !phy_nch_e.data) { say("PHY DB: no CFG or no CALIB_NCH from the INIT firmware"); return -1; }
  if (send_phy_db_cmd(IWM_PHY_DB_CFG, phy_cfg_e.size, phy_cfg_e.data) < 0) return -1;
  if (send_phy_db_cmd(IWM_PHY_DB_CALIB_NCH, phy_nch_e.size, phy_nch_e.data) < 0) return -1;
  for (i = 0; i < IWM_NUM_PAPD_CH_GROUPS_; i++)
    if (phy_papd[i].size) {
      if (send_phy_db_cmd(IWM_PHY_DB_CALIB_CHG_PAPD, phy_papd[i].size, phy_papd[i].data) < 0) return -1;
      udelay(1000);
    }
  for (i = 0; i < IWM_NUM_TXP_CH_GROUPS_; i++)
    if (phy_txp[i].size) {
      if (send_phy_db_cmd(IWM_PHY_DB_CALIB_CHG_TXP, phy_txp[i].size, phy_txp[i].data) < 0) return -1;
      udelay(1000);
    }
  return 0;
}

/* ---- the NVM (iwm_nvm_init): the MAC address, the bands ---- */

#define NVM_CHUNK 2048
#define NVM_MAX   16384                       /* (the 3165's sc_nvm_max_section_size) */

static int nvm_read_chunk(uint16_t section, uint16_t offset, uint16_t length, uint8_t * data, uint16_t * got)
{
  struct iwm_nvm_access_cmd c = { .offset = offset, .length = length, .type = section, .op_code = 0 };
  static unsigned char resp[PAGE];
  struct iwm_rx_packet * pkt = (void *)resp;
  struct iwm_nvm_access_resp * r;
  int rlen = 0;
  if (send_cmd2(IWM_NVM_ACCESS_CMD, 0, &c, sizeof c, NULL, 0, resp, sizeof resp, &rlen) < 0) return -1;
  if (rlen < (int)(sizeof *pkt + sizeof *r)) return -1;
  r = (void *)pkt->data;
  if (r->status || r->offset != offset || r->length > length) return -1;
  memcpy(data + offset, r->data, r->length);
  *got = r->length;
  return 0;
}

static int nvm_read_section(uint16_t section, uint8_t * data, uint16_t * len)
{
  uint16_t seg = NVM_CHUNK;
  *len = 0;
  while (seg == NVM_CHUNK && *len < NVM_MAX) {
    if (nvm_read_chunk(section, *len, NVM_CHUNK, data, &seg) < 0) return -1;
    *len = (uint16_t)(*len + seg);
  }
  return 0;
}

static int nvm_init(void)
{
  static uint8_t hw[NVM_MAX], sw[NVM_MAX];
  uint16_t hwlen = 0, swlen = 0, radio_cfg, sku;
  const uint16_t * nvm_sw;
  uint8_t a[6];
  if (nvm_read_section(IWM_NVM_SECTION_TYPE_HW, hw, &hwlen) < 0 || hwlen < (IWM_HW_ADDR + 3) * 2) {
    say("NVM: no HW section (%u bytes)", hwlen);
    return -1;
  }
  if (nvm_read_section(IWM_NVM_SECTION_TYPE_SW, sw, &swlen) < 0 || swlen < 8) {
    say("NVM: no SW section (%u bytes)", swlen);
    return -1;
  }
  nvm_sw = (const uint16_t *)sw;
  nvm.nvm_version = nvm_sw[IWM_NVM_VERSION];
  radio_cfg = nvm_sw[IWM_RADIO_CFG];
  nvm.radio_type = IWM_NVM_RF_CFG_TYPE_MSK(radio_cfg);
  nvm.radio_step = IWM_NVM_RF_CFG_STEP_MSK(radio_cfg);
  nvm.radio_dash = IWM_NVM_RF_CFG_DASH_MSK(radio_cfg);
  nvm.radio_pnum = IWM_NVM_RF_CFG_PNUM_MSK(radio_cfg);
  sku = nvm_sw[IWM_SKU];
  nvm.band24 = !!(sku & IWM_NVM_SKU_CAP_BAND_24GHZ);
  nvm.band52 = !!(sku & IWM_NVM_SKU_CAP_BAND_52GHZ);
  nvm.n11 = !!(sku & IWM_NVM_SKU_CAP_11N_ENABLE);
  nvm.ac11 = !!(sku & IWM_NVM_SKU_CAP_11AC_ENABLE);
  nvm.mimo_disable = !!(sku & IWM_NVM_SKU_CAP_MIMO_DISABLE);
  nvm.n_hw_addrs = nvm_sw[IWM_N_HW_ADDRS];
  {                                          /* (iwm_init_channel_map: the valid ones) */
    int i;
    nchans = 0;
    for (i = 0; i < (int)sizeof nvm_channels && ((IWM_NVM_CHANNELS) + i + 1) * 2 <= swlen; i++) {
      uint16_t f = nvm_sw[(IWM_NVM_CHANNELS) + i];
      if (i >= NUM_2GHZ_CHANNELS && !nvm.band52) f &= ~IWM_NVM_CHANNEL_VALID;
      if (f & IWM_NVM_CHANNEL_VALID) chans[nchans++] = nvm_channels[i];
    }
  }
  memcpy(a, (const uint16_t *)hw + IWM_HW_ADDR, 6);   /* (little-endian 16-bit words: 214365) */
  nvm.hw_addr[0] = a[1]; nvm.hw_addr[1] = a[0];
  nvm.hw_addr[2] = a[3]; nvm.hw_addr[3] = a[2];
  nvm.hw_addr[4] = a[5]; nvm.hw_addr[5] = a[4];
  say("NVM %04x: MAC %02x:%02x:%02x:%02x:%02x:%02x, 2.4 GHz %s, 5 GHz %s, 11n %s, 11ac %s, MIMO %s; HW %u bytes, SW %u",
      nvm.nvm_version, nvm.hw_addr[0], nvm.hw_addr[1], nvm.hw_addr[2], nvm.hw_addr[3], nvm.hw_addr[4],
      nvm.hw_addr[5], nvm.band24 ? "yes" : "no", nvm.band52 ? "yes" : "no", nvm.n11 ? "yes" : "no",
      nvm.ac11 ? "yes" : "no", nvm.mimo_disable ? "off" : "on", hwlen, swlen);
  {
    char l[200];
    int i, o = 0;
    for (i = 0; i < nchans && o < (int)sizeof l - 6; i++) o += snprintf(l + o, sizeof l - (size_t)o, " %d", chans[i]);
    l[o] = 0;
    say("NVM: %d channels:%s", nchans, l);
  }
  return 0;
}

/* ---- the INIT firmware's run (iwm_run_init_mvm_ucode) ---- */

static int run_init(int justnvm)
{
  if (load_ucode_wait_alive(IWM_UCODE_TYPE_INIT) < 0) return -1;
  if (send_bt_init_conf() < 0) { say("BT_CONFIG failed"); return -1; }
  if (justnvm) return nvm_init();
  if (sf_config_init_off() < 0) { say("SF_CFG failed"); return -1; }
  if (send_tx_ant_cfg(valid_tx_ant()) < 0) { say("TX_ANT_CONFIGURATION failed"); return -1; }
  if (send_phy_cfg_cmd(IWM_UCODE_TYPE_INIT) < 0) { say("PHY_CONFIGURATION failed"); return -1; }
  if (wait_for(&uc.init_complete, INIT_COMPLETE | CALIB_COMPLETE, 2000) < 0) {
    say("the INIT firmware's calibrations did not complete (%x)", uc.init_complete);
    return -1;
  }
  {
    int i, papd = 0, txp = 0;
    for (i = 0; i < IWM_NUM_PAPD_CH_GROUPS_; i++) papd += phy_papd[i].size != 0;
    for (i = 0; i < IWM_NUM_TXP_CH_GROUPS_; i++) txp += phy_txp[i].size != 0;
    say("calibrated: PHY DB CFG %u bytes, CALIB_NCH %u, PAPD groups %d, TXP groups %d",
        phy_cfg_e.size, phy_nch_e.size, papd, txp);
  }
  return 0;
}

/* ---- stage 2: the RT firmware made ready to scan (iwm_init_hw, its
   second part), the scan (iwm_lmac_scan: this firmware has no UMAC
   scan), the networks heard ---- */

#define IWM_STATION_ID 0                     /* (if_iwmvar.h's) */
#define IWM_AUX_STA_ID 1

static uint8_t valid_rx_ant(void)
{
  uint8_t a = (uint8_t)((fw_phy_config & IWM_FW_PHY_CFG_RX_CHAIN) >> IWM_FW_PHY_CFG_RX_CHAIN_POS);
  if (nvm.valid_rx_ant) a &= nvm.valid_rx_ant;
  return a;
}

/* a command whose answer is a status (iwm_send_cmd_pdu_status): 0 and
   *status, or -1 */
static int send_cmd_status(uint32_t id, const void * d, int l, uint32_t * status)
{
  static unsigned char resp[64];
  struct iwm_rx_packet * pkt = (void *)resp;
  int rlen = 0;
  if (send_cmd2(id, 0, d, l, NULL, 0, resp, sizeof resp, &rlen) < 0) return -1;
  if (rlen - (int)sizeof *pkt != (int)sizeof (struct iwm_cmd_response)) {
    say("command %04x: an answer of %d bytes", id, rlen);
    return -1;
  }
  memcpy(status, pkt->data, 4);
  return 0;
}

static int txq_cur[IWM_MAX_QUEUES];          /* (each TX queue's next slot: stage 3's frames) */

/* a TX queue to a station and a FIFO (iwm_enable_txq, DQA's) */
static int enable_txq(int sta_id, int qid, int fifo, int tid)
{
  struct iwm_scd_txq_cfg_cmd c;
  wr(IWM_HBUS_TARG_WRPTR, (uint32_t)(qid << 8 | 0));
  txq_cur[qid] = 0;
  memset(&c, 0, sizeof c);
  c.tid = (uint8_t)tid;
  c.scd_queue = (uint8_t)qid;
  c.enable = 1;
  c.sta_id = (uint8_t)sta_id;
  c.tx_fifo = (uint8_t)fifo;
  c.aggregate = 0;
  c.ssn = 0;
  c.window = IWM_FRAME_LIMIT;
  return send_cmd(IWM_SCD_QUEUE_CFG, 0, &c, sizeof c);
}

/* the auxiliary station, the scan's sender (iwm_add_aux_sta) */
static int add_aux_sta(void)
{
  struct iwm_add_sta_cmd c;
  uint32_t status = 0;
  int qid = IWM_DQA_AUX_QUEUE;
  if (enable_txq(IWM_AUX_STA_ID, qid, IWM_TX_FIFO_MCAST, IWM_MAX_TID_COUNT) < 0) { say("the aux queue not enabled"); return -1; }
  memset(&c, 0, sizeof c);
  c.sta_id = IWM_AUX_STA_ID;
  if (isset(ucode_api, IWM_UCODE_TLV_API_STA_TYPE)) c.station_type = IWM_STA_AUX_ACTIVITY;
  c.mac_id_n_color = IWM_FW_CMD_ID_AND_COLOR(IWM_MAC_INDEX_AUX, 0);
  c.tfd_queue_msk = 1u << qid;
  c.tid_disable_tx = 0xffff;
  if (send_cmd_status(IWM_ADD_STA, &c, isset(ucode_api, IWM_UCODE_TLV_API_STA_TYPE) ? (int)sizeof c
                      : (int)sizeof (struct iwm_add_sta_cmd_v7), &status) < 0) return -1;
  if ((status & IWM_ADD_STA_STATUS_MASK) != IWM_ADD_STA_SUCCESS) { say("ADD_STA (aux): status %x", status); return -1; }
  return 0;
}

/* a PHY context on a channel (iwm_phy_ctxt_cmd, 20 MHz) */
static int phy_ctxt_cmd(int id, int channel, uint32_t action)
{
  struct iwm_phy_context_cmd c;
  memset(&c, 0, sizeof c);
  c.id_and_color = IWM_FW_CMD_ID_AND_COLOR(id, 0);
  c.action = action;
  c.apply_time = 0;
  c.ci.band = channel <= 14 ? IWM_PHY_BAND_24 : IWM_PHY_BAND_5;
  c.ci.channel = (uint8_t)channel;
  c.ci.width = IWM_PHY_VHT_CHANNEL_MODE20;
  c.ci.ctrl_pos = IWM_PHY_VHT_CTRL_POS_1_BELOW;
  c.rxchain_info = (uint32_t)valid_rx_ant() << IWM_PHY_RX_CHAIN_VALID_POS |
                   1u << IWM_PHY_RX_CHAIN_CNT_POS | 1u << IWM_PHY_RX_CHAIN_MIMO_CNT_POS;
  c.txchain_info = valid_tx_ant();
  return send_cmd(IWM_PHY_CONTEXT_CMD, 0, &c, sizeof c);
}

/* the regulatory domain from the NVM ("ZZ": its default; iwm_send_update_mcc_cmd) */
static int update_mcc(const char * a2)
{
  struct iwm_mcc_update_cmd c;
  static unsigned char resp[PAGE];
  struct iwm_rx_packet * pkt = (void *)resp;
  struct iwm_mcc_update_resp_v1 r;
  int rlen = 0, len;
  memset(&c, 0, sizeof c);
  c.mcc = (uint16_t)(a2[0] << 8 | a2[1]);
  c.source_id = isset(ucode_api, IWM_UCODE_TLV_API_WIFI_MCC_UPDATE) || isset(enabled_capa, IWM_UCODE_TLV_CAPA_LAR_MULTI_MCC)
                ? IWM_MCC_SOURCE_GET_CURRENT : IWM_MCC_SOURCE_OLD_FW;
  len = isset(enabled_capa, IWM_UCODE_TLV_CAPA_LAR_SUPPORT_V3) ? (int)sizeof c : (int)sizeof (struct iwm_mcc_update_cmd_v1);
  if (send_cmd2(IWM_MCC_UPDATE_CMD, 0, &c, len, NULL, 0, resp, sizeof resp, &rlen) < 0) return -1;
  if (rlen < (int)(sizeof *pkt + sizeof r)) { say("MCC_UPDATE: an answer of %d bytes", rlen); return -1; }
  memcpy(&r, pkt->data, sizeof r);
  say("regulatory domain %c%c asked: status %u, now %c%c, %u channels", a2[0], a2[1], r.status,
      (r.mcc >> 8) >= 32 ? r.mcc >> 8 : '?', (r.mcc & 0xff) >= 32 ? r.mcc & 0xff : '?', r.n_channels);
  return 0;
}

static const uint8_t ac_to_fifo[4] = { IWM_TX_FIFO_BE, IWM_TX_FIFO_BK, IWM_TX_FIFO_VI, IWM_TX_FIFO_VO };

/* the rest of iwm_init_hw, the NIC locked: 0, or -1 (said) */
static int rt_setup(void)
{
  int i;
  uint32_t zero = 0;
  struct iwm_device_power_cmd pw;
  struct iwm_beacon_filter_cmd bf;
  if (add_aux_sta() < 0) { say("RT: the aux station not added"); return -1; }
  if (isset(enabled_capa, IWM_UCODE_TLV_CAPA_ULTRA_HB_CHANNELS)) say("RT: the firmware wants UHB channel info (not done)");
  for (i = 0; i < IWM_NUM_PHY_CTX; i++)
    if (phy_ctxt_cmd(i, 1, IWM_FW_CTXT_ACTION_ADD) < 0) { say("RT: PHY context %d not added", i); return -1; }
  send_cmd(IWM_REPLY_THERMAL_MNG_BACKOFF, 0, &zero, 4);     /* (the TX backoff at its least) */
  if (isset(enabled_capa, IWM_UCODE_TLV_CAPA_CT_KILL_BY_FW)) {
    struct iwm_temp_report_ths_cmd t;
    memset(&t, 0, sizeof t);
    if (send_cmd(IWM_WIDE_ID(IWM_PHY_OPS_GROUP, IWM_TEMP_REPORTING_THRESHOLDS_CMD), 0, &t, sizeof t) < 0)
      say("RT: TEMP_REPORTING_THRESHOLDS failed");
  }
  memset(&pw, 0, sizeof pw);
  pw.flags = IWM_DEVICE_POWER_FLAGS_POWER_SAVE_ENA_MSK;
  if (send_cmd(IWM_POWER_TABLE_CMD, 0, &pw, sizeof pw) < 0) { say("RT: POWER_TABLE failed"); return -1; }
  if (isset(enabled_capa, IWM_UCODE_TLV_CAPA_LAR_SUPPORT) && update_mcc("ZZ") < 0) { say("RT: MCC_UPDATE failed"); return -1; }
  for (i = 0; i < 4; i++)
    if (enable_txq(IWM_STATION_ID, IWM_DQA_MIN_MGMT_QUEUE + i, ac_to_fifo[i], IWM_TID_NON_QOS) < 0)
      say("RT: TX queue %d not enabled", IWM_DQA_MIN_MGMT_QUEUE + i);
  memset(&bf, 0, sizeof bf);
  if (send_cmd(IWM_REPLY_BEACON_FILTERING_CMD, 0, &bf, sizeof bf) < 0) say("RT: the beacon filter not disabled");
  say("RT: ready to scan (aux station, %d PHY contexts, power, regulatory)", IWM_NUM_PHY_CTX);
  return 0;
}

/* the networks heard (as wifid's: the Wi-Fi window's list) */
struct bss {
  uint8_t bssid[6];
  char ssid[33];
  int channel, rssi, secured, group;          /* secured: 0 open, 1 WEP or WPA1, 2 WPA2 (its group cipher) */
  uint16_t bintval, cap;                      /* the beacon interval (TU), the capabilities */
  uint8_t dtim_period, dtim_count;
  uint8_t rates[16];                          /* (in 500 kb/s, 0x80 basic) */
  int nrates, ht, wmm;
  uint64_t tsf;                               /* the last beacon's timestamp, */
  uint32_t rstamp;                            /* the chip's time when it came */
};
#define MAX_BSS 64
static struct bss bsses[MAX_BSS];
static int nbss, nframes;
static long long scanned_at;                    /* (the list's last scan) */
#define SCAN_OLD_US 15000000LL                  /* (an older list: scanned again before a join, as a
                                                   router started again may be on another channel;
                                                   the retries, every 20 s, always: mynos-hgx9) */
static pthread_mutex_t qlock = PTHREAD_MUTEX_INITIALIZER;

static int phy_rssi(const struct iwm_rx_phy_info * p)
{
  uint32_t v = p->non_cfg_phy[IWM_RX_INFO_ENERGY_ANT_ABC_IDX];
  int a = (int)((v & IWM_RX_INFO_ENERGY_ANT_A_MSK) >> IWM_RX_INFO_ENERGY_ANT_A_POS);
  int b = (int)((v & IWM_RX_INFO_ENERGY_ANT_B_MSK) >> IWM_RX_INFO_ENERGY_ANT_B_POS);
  int c = (int)((v & IWM_RX_INFO_ENERGY_ANT_C_MSK) >> IWM_RX_INFO_ENERGY_ANT_C_POS);
  int m = -256;
  if (a && -a > m) m = -a;
  if (b && -b > m) m = -b;
  if (c && -c > m) m = -c;
  return m;
}

/* a beacon or a probe response: its network kept (its strongest) */
static void rx_beacon(const uint8_t * f, uint32_t len, int rssi, int phychan)
{
  int at, i, ch = phychan, sec, nr = 0, ht = 0, wmm = 0, group = 0, dp = 0, dc = 0;
  char ssid[33] = "";
  uint8_t rates[16];
  if (len < 36) return;
  nframes++;
  sec = (f[34] & 0x10) ? 1 : 0;                /* (the capability's privacy bit) */
  for (at = 36; at + 2 <= (int)len && at + 2 + f[at + 1] <= (int)len; at += 2 + f[at + 1]) {
    int t = f[at], l = f[at + 1], k;
    const uint8_t * v = f + at + 2;
    if (t == 0 && l <= 32) {
      int named = 0;
      for (k = 0; k < l; k++) named |= v[k] != 0;
      if (named) { memcpy(ssid, v, (size_t)l); ssid[l] = 0; }
    } else if (t == 3 && l == 1) ch = v[0];
    else if ((t == 1 || t == 50) && l) { for (k = 0; k < l && nr < 16; k++) rates[nr++] = v[k]; }
    else if (t == 5 && l >= 2) { dc = v[0]; dp = v[1]; }
    else if (t == 45 && l >= 26) ht = 1;
    else if (t == 221 && l >= 7 && v[0] == 0x00 && v[1] == 0x50 && v[2] == 0xf2 && v[3] == 2 && v[4] == 0) wmm = 1;
    else if (t == 0x30 && l >= 2) {             /* RSN: WPA2, its group cipher */
      sec = 2;
      if (l >= 6 && v[2] == 0x00 && v[3] == 0x0f && v[4] == 0xac) group = v[5];
    }
  }
  for (i = 0; i < (int)strlen(ssid); i++) if ((unsigned char)ssid[i] < 32) ssid[i] = '?';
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
    if (ch) x->channel = ch;
    if (rssi > x->rssi) x->rssi = rssi;
    x->secured = sec;
    x->group = group;
    x->bintval = (uint16_t)(f[32] | f[33] << 8);
    x->cap = (uint16_t)(f[34] | f[35] << 8);
    if (nr) { memcpy(x->rates, rates, (size_t)nr); x->nrates = nr; }
    x->ht = ht;
    x->wmm = wmm;
    if (dp) { x->dtim_period = (uint8_t)dp; x->dtim_count = (uint8_t)dc; }
    memcpy(&x->tsf, f + 24, 8);
    x->rstamp = last_phy.system_timestamp;
  }
  pthread_mutex_unlock(&qlock);
}

static void rx_join_mgmt(const uint8_t * f, uint32_t len);
static void rx_data(const uint8_t * f, uint32_t len, int rssi);

static void rx_mpdu(const uint8_t * d, uint32_t plen)
{
  struct iwm_rx_mpdu_res_start rs;
  uint32_t len, st;
  const uint8_t * f;
  int sub;
  if (plen < sizeof rs + 4) return;
  memcpy(&rs, d, sizeof rs);
  len = rs.byte_count;
  if (len < sizeof (struct ieee80211_frame) || len > plen - sizeof rs - 4 || last_phy.cfg_phy_cnt > 20) return;
  memcpy(&st, d + sizeof rs + len, 4);
  if (!(st & IWM_RX_MPDU_RES_STATUS_CRC_OK) || !(st & IWM_RX_MPDU_RES_STATUS_OVERRUN_OK)) return;
  f = d + sizeof rs;
  sub = f[0] & 0xf0;
  if ((f[0] & 0x0c) == 0x08) rx_data(f, len, phy_rssi(&last_phy));
  else if ((f[0] & 0x0c) != 0) return;
  else if (sub == 0x80 || sub == 0x50) rx_beacon(f, len, phy_rssi(&last_phy), last_phy.channel);
  else rx_join_mgmt(f, len);
}

/* a probe request's template (iwm_fill_probe_req: the SSID element the
   chip fills, the rates of 2.4 and 5 GHz) */
static void fill_probe_req(struct iwm_scan_probe_req_v1 * p)
{
  static const uint8_t rates_g[] = { 0x82, 0x84, 0x8b, 0x96, 0x0c, 0x12, 0x18, 0x24 }, xrates_g[] = { 0x30, 0x48, 0x60, 0x6c };
  static const uint8_t rates_a[] = { 0x8c, 0x12, 0x98, 0x24, 0xb0, 0x48, 0x60, 0x6c };
  struct ieee80211_frame * wh = (void *)p->buf;
  uint8_t * frm, * pos;
  memset(p, 0, sizeof *p);
  wh->i_fc[0] = 0x40;                          /* management, probe request */
  wh->i_fc[1] = 0;
  memset(wh->i_addr1, 0xff, 6);
  memcpy(wh->i_addr2, nvm.hw_addr, 6);
  memset(wh->i_addr3, 0xff, 6);
  frm = (uint8_t *)(wh + 1);
  *frm++ = 0; *frm++ = 0;                      /* the SSID: the chip's */
  p->mac_header.offset = 0;
  p->mac_header.len = (uint16_t)(frm - p->buf);
  p->band_data[0].offset = (uint16_t)(frm - p->buf);
  pos = frm;
  *frm++ = 1; *frm++ = sizeof rates_g; memcpy(frm, rates_g, sizeof rates_g); frm += sizeof rates_g;
  *frm++ = 50; *frm++ = sizeof xrates_g; memcpy(frm, xrates_g, sizeof xrates_g); frm += sizeof xrates_g;
  if (isset(enabled_capa, IWM_UCODE_TLV_CAPA_DS_PARAM_SET_IE_SUPPORT)) { *frm++ = 3; *frm++ = 1; *frm++ = 0; }
  p->band_data[0].len = (uint16_t)(frm - pos);
  if (nvm.band52) {
    p->band_data[1].offset = (uint16_t)(frm - p->buf);
    pos = frm;
    *frm++ = 1; *frm++ = sizeof rates_a; memcpy(frm, rates_a, sizeof rates_a); frm += sizeof rates_a;
    p->band_data[1].len = (uint16_t)(frm - pos);
  }
  p->common_data.offset = (uint16_t)(frm - p->buf);
  p->common_data.len = 0;
}

static int scan_last_ant;

static uint32_t scan_rate(int band24)
{
  int i, ind = scan_last_ant;
  for (i = 0; i < IWM_RATE_MCS_ANT_NUM; i++) {
    ind = (ind + 1) % IWM_RATE_MCS_ANT_NUM;
    if (valid_tx_ant() & (1 << ind)) { scan_last_ant = ind; break; }
  }
  (void)band24;                                /* (OpenBSD: no CCK for the scan's probes) */
  return IWM_RATE_6M_PLCP | (1u << scan_last_ant) << IWM_RATE_MCS_ANT_POS;
}

/* a passive scan of every channel the NVM allows (iwm_lmac_scan): the
   networks heard in bsses, the strongest first; 0, or -1 (said) */
static int lmac_scan(void)
{
  static unsigned char req_buf[IWM_MAX_CMD_PAYLOAD_SIZE];
  struct iwm_scan_req_lmac * req = (void *)req_buf;
  struct iwm_scan_channel_cfg_lmac * ch;
  struct iwm_scan_probe_req_v1 * preq;
  int nslots = (int)n_scan_channels, i, j, len;
  long long t0, end;
  if (!nchans) { say("scan: no channels"); return -1; }
  if (nslots < nchans) nslots = nchans;
  len = (int)(sizeof *req + sizeof *ch * (size_t)nslots + sizeof *preq);
  if (len > (int)sizeof req_buf) { say("scan: a request of %d bytes", len); return -1; }
  memset(req_buf, 0, (size_t)len);
  req->active_dwell = 10;                      /* (iwlwifi's unassociated scan) */
  req->passive_dwell = 110;
  req->fragmented_dwell = 44;
  req->extended_dwell = 90;
  req->max_out_time = 0;
  req->suspend_time = 0;
  req->scan_prio = IWM_SCAN_PRIORITY_HIGH;
  req->rx_chain_select = (uint16_t)(valid_rx_ant() << IWM_PHY_RX_CHAIN_VALID_POS |
                                    valid_rx_ant() << IWM_PHY_RX_CHAIN_FORCE_MIMO_SEL_POS |
                                    valid_rx_ant() << IWM_PHY_RX_CHAIN_FORCE_SEL_POS |
                                    1 << IWM_PHY_RX_CHAIN_DRIVER_FORCE_POS);
  req->iter_num = 1;
  req->delay = 0;
  req->scan_flags = IWM_LMAC_SCAN_FLAG_PASS_ALL | IWM_LMAC_SCAN_FLAG_ITER_COMPLETE |
                    IWM_LMAC_SCAN_FLAG_EXTENDED_DWELL | IWM_LMAC_SCAN_FLAG_PASSIVE;
  if (isset(enabled_capa, IWM_UCODE_TLV_CAPA_DS_PARAM_SET_IE_SUPPORT) &&
      isset(enabled_capa, IWM_UCODE_TLV_CAPA_WFA_TPC_REP_IE_SUPPORT))
    req->scan_flags |= IWM_LMAC_SCAN_FLAGS_RRM_ENABLED;
  req->flags = IWM_PHY_BAND_24 | (nvm.band52 ? IWM_PHY_BAND_5 : 0);
  req->filter_flags = IWM_MAC_FILTER_ACCEPT_GRP | IWM_MAC_FILTER_IN_BEACON;
  for (i = 0; i < 2; i++) {
    req->tx_cmd[i].tx_flags = IWM_TX_CMD_FLG_SEQ_CTL | IWM_TX_CMD_FLG_BT_DIS;
    req->tx_cmd[i].rate_n_flags = scan_rate(i == 0);
    req->tx_cmd[i].sta_id = IWM_AUX_STA_ID;
  }
  ch = (struct iwm_scan_channel_cfg_lmac *)req->data;
  for (i = 0; i < nchans && i < nslots; i++) {
    ch[i].channel_num = chans[i];
    ch[i].iter_count = 1;
    ch[i].iter_interval = 0;
    ch[i].flags = IWM_UNIFIED_SCAN_CHANNEL_PARTIAL;
  }
  req->n_channels = (uint8_t)i;
  preq = (struct iwm_scan_probe_req_v1 *)(req->data + sizeof *ch * (size_t)nslots);
  fill_probe_req(preq);
  req->schedule[0].iterations = 1;
  req->schedule[0].full_scan_mul = 1;
  req->channel_opt[0].non_ebs_ratio = 1;       /* (EBS off) */
  req->channel_opt[1].non_ebs_ratio = 1;
  pthread_mutex_lock(&qlock);
  nbss = 0;
  scanned_at = now_us();
  pthread_mutex_unlock(&qlock);
  nframes = 0;
  scan_complete = 0;
  t0 = now_us();
  {
    static unsigned char resp[64];
    int rlen = 0;
    uint32_t st = 0;
    if (send_cmd2(IWM_SCAN_OFFLOAD_REQUEST_CMD, 0, req_buf, len, NULL, 0, resp, sizeof resp, &rlen) < 0) {
      say("scan: the request refused (%d bytes, %d channels)", len, req->n_channels);
      return -1;
    }
    if (rlen >= (int)sizeof (struct iwm_rx_packet) + 4) memcpy(&st, ((struct iwm_rx_packet *)resp)->data, 4);
    if (st) say("scan: the request answered with status %u", st);   /* (iwlwifi does not look at it) */
  }
  end = t0 + 30 * 1000000LL;
  while (!scan_complete && now_us() < end) {
    rx_poll();
    if (check_errors() < 0) return -1;
    mynos_sleep(2000);
  }
  if (!scan_complete) { say("scan: no end in 30 s (%d frames heard)", nframes); return -1; }
  pthread_mutex_lock(&qlock);                  /* the strongest first */
  for (i = 1; i < nbss; i++)
    for (j = i; j > 0 && bsses[j].rssi > bsses[j - 1].rssi; j--) {
      struct bss t = bsses[j]; bsses[j] = bsses[j - 1]; bsses[j - 1] = t;
    }
  pthread_mutex_unlock(&qlock);
  say("scan: %d channels in %lld ms (status %u, last channel %u): %d networks, %d beacons and probe responses",
      req->n_channels, (now_us() - t0) / 1000, scan_notif.status, scan_notif.last_channel, nbss, nframes);
  return 0;
}

static char env_ssid[33];                       /* (wifi.env's network: named in no log line, recognised) */

static void say_networks(void)
{
  int i;
  pthread_mutex_lock(&qlock);
  for (i = 0; i < nbss; i++)          /* (no network's name nor address in the log: it goes onto the round's stick) */
    say("  %-32s channel %3d, %4d dBm, %s", !bsses[i].ssid[0] ? "(hidden)" :
        env_ssid[0] && !strcmp(bsses[i].ssid, env_ssid) ? "(wifi.env's network)" : "(another network)",
        bsses[i].channel, bsses[i].rssi, bsses[i].secured == 2 ? "WPA2" : bsses[i].secured ? "secured" : "open");
  pthread_mutex_unlock(&qlock);
}

/* ---- the RT firmware (iwm_init_hw, its first part) ---- */

static int send_dqa_cmd(void)
{
  struct iwm_dqa_enable_cmd c = { .cmd_queue = IWM_DQA_CMD_QUEUE };
  return send_cmd(iwm_cmd_id(IWM_DQA_ENABLE_CMD, IWM_DATA_PATH_GROUP, 0), 0, &c, sizeof c);
}

static int init_hw(void)
{
  if (run_init(0) < 0) return -1;
  stop_device();
  if (start_hw() < 0) return -1;
  if (load_ucode_wait_alive(IWM_UCODE_TYPE_REGULAR) < 0) return -1;
  if (!nic_lock()) return -1;
  if (send_tx_ant_cfg(valid_tx_ant()) < 0) { say("RT: TX_ANT_CONFIGURATION failed"); goto fail; }
  if (send_phy_db_data() < 0) { say("RT: the PHY DB not given"); goto fail; }
  if (send_phy_cfg_cmd(IWM_UCODE_TYPE_REGULAR) < 0) { say("RT: PHY_CONFIGURATION failed"); goto fail; }
  if (send_bt_init_conf() < 0) { say("RT: BT_CONFIG failed"); goto fail; }
  if (isset(enabled_capa, IWM_UCODE_TLV_CAPA_DQA_SUPPORT) && send_dqa_cmd() < 0) { say("RT: DQA_ENABLE failed"); goto fail; }
  say("the RT firmware runs: configured (antennas: TX %x, RX %x)", valid_tx_ant(), valid_rx_ant());
  if (rt_setup() < 0) goto fail;
  nic_unlock();
  return 0;
fail:
  nic_unlock();
  return -1;
}

/* ---- the chip on PCI ---- */

static int find_chip(void)
{
  int bus, dev, fn;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if ((id & 0xFFFF) == 0x8086 && ((id >> 16) == 0x3165 || (id >> 16) == 0x3166)) {
          pci_bus = bus; pci_dev = dev; pci_fn = fn;
          return 0;
        }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* (one function) */
      }
  return -1;
}

static int pcie_cap(void)
{
  int p, n = 0;
  if (!(pci_read32(pci_bus, pci_dev, pci_fn, 4) & (1u << 20))) return 0;   /* (no capabilities) */
  p = pci_read32(pci_bus, pci_dev, pci_fn, 0x34) & 0xFC;
  while (p && n++ < 48) {
    unsigned int v = pci_read32(pci_bus, pci_dev, pci_fn, p);
    if ((v & 0xFF) == 0x10) return p;
    p = (v >> 8) & 0xFC;
  }
  return 0;
}

static int alloc_dma(void)
{
  int q, i;
  if (dma_alloc(&fw_dma, IWM_FWDMASEGSZ_) < 0 || dma_alloc(&kw_dma, PAGE) < 0 ||
      dma_alloc(&sched_dma, IWM_MAX_QUEUES * sizeof (struct iwm_agn_scd_bc_tbl)) < 0 ||
      dma_alloc(&rx_desc, RX_COUNT * 4) < 0 || dma_alloc(&rx_stat, 16) < 0 ||
      dma_alloc(&rx_bufs, (unsigned long)RX_COUNT * IWM_RBUF_SIZE_) < 0 ||
      dma_alloc(&cmd_bufs, (unsigned long)TX_COUNT * CMD_SLOT) < 0 ||
      dma_alloc(&tx_bufs, (unsigned long)TX_COUNT * TX_SLOT) < 0)
    return -1;
  for (q = 0; q < IWM_MAX_QUEUES; q++)
    if (dma_alloc(&txq_desc[q], TX_COUNT * sizeof (struct iwm_tfd)) < 0) return -1;
  for (i = 0; i < RX_COUNT; i++)                /* (each 4 KB buffer's address >> 8) */
    ((uint32_t *)rx_desc.va)[i] = (uint32_t)((rx_bufs.pa + (unsigned long)i * IWM_RBUF_SIZE_) >> 8);
  if (((uint64_t)rx_bufs.pa + (uint64_t)RX_COUNT * IWM_RBUF_SIZE_) >> 40) { say("RX buffers past 1 TB"); return -1; }
  return 0;
}

/* ---- stage 3: joining a network (iwm_auth, iwm_run, net80211's
   station side) and stage 4: its frames to netd. One TX queue (DQA's
   first, AC BE) for every frame; legacy rates (no HT yet: 24 Mb/s for
   data, the lowest for the rest); CCMP on the host (ccmp.c), the
   handshakes in wpa.c (the Pi's): no key in the firmware ---- */

#define TXQ      IWM_DQA_MIN_MGMT_QUEUE
#define TX_BODY  512
#define TB0_SIZE 16

static uint8_t tx_kind[TX_COUNT];             /* 0 data, 1 management or EAPOL (logged) */
static int tx_fail_said;

enum { L_IDLE, L_AUTH, L_ASSOC, L_KEYS, L_RUN };
static struct {
  int state;
  struct bss b;                               /* the network, as its beacons told */
  char ssid[33];
  volatile int got_auth, got_assoc, auth_status, assoc_status;
  uint16_t aid;
  int rsn, have_ptk, have_gtk, gtk_idx;
  uint8_t tk[16], gtk[16];
  uint64_t tx_pn;
  int mac_added, binding_added, sta_added;
  int rssi, count;                            /* the AP's signal; connections so far */
  int lost;                                   /* deauthenticated or disassociated: its reason */
} lk;

static uint8_t mgmt_rate_cck(void) { return lk.b.channel <= 14; }

static uint32_t ant_mask(void)
{
  return (valid_tx_ant() & 1) ? IWM_RATE_MCS_ANT_A_MSK : (1u << (IWM_RATE_MCS_ANT_POS + 1));
}

/* an 802.11 frame (its header, its body) to the AP, on TXQ: 0, or -1 */
static int tx_frame(const uint8_t * wh, int hdrlen, const uint8_t * body, int blen, int kind)
{
  int slot = txq_cur[TXQ], type = wh[0] & 0x0c, sub = wh[0] & 0xf0;
  unsigned char * base = (unsigned char *)tx_bufs.va + (unsigned long)slot * TX_SLOT;
  unsigned long pa = tx_bufs.pa + (unsigned long)slot * TX_SLOT;
  struct iwm_cmd_header * h = (void *)base;
  struct iwm_tx_cmd * tx = (void *)(base + sizeof *h);
  struct iwm_tfd * desc = (struct iwm_tfd *)txq_desc[TXQ].va + slot;
  int pad = (hdrlen & 3) ? 4 - (hdrlen & 3) : 0, first = (int)(sizeof *h + sizeof *tx) + hdrlen + pad;
  uint32_t flags = IWM_TX_CMD_FLG_BT_DIS | IWM_TX_CMD_FLG_SEQ_CTL, lo;
  if (blen < 0 || blen > TX_SLOT - TX_BODY || first > TX_BODY) return -1;
  memset(base, 0, (size_t)first);
  h->code = IWM_TX_CMD;
  h->flags = 0;
  h->qid = TXQ;
  h->idx = (uint8_t)slot;
  if (!(wh[4] & 1)) flags |= IWM_TX_CMD_FLG_ACK;
  if (pad) { flags |= IWM_TX_CMD_FLG_MH_PAD; tx->offload_assist |= IWM_TX_CMD_OFFLD_PAD; }
  tx->tx_flags = flags;
  tx->rts_retry_limit = IWM_RTS_DFAULT_RETRY_LIMIT;
  if (type == 0x08 && kind == 0) {
    tx->data_retry_limit = IWM_LOW_RETRY_LIMIT;
    tx->rate_n_flags = IWM_RATE_24M_PLCP | ant_mask();
  } else {
    tx->data_retry_limit = IWM_MGMT_DFAULT_RETRY_LIMIT;
    tx->rate_n_flags = mgmt_rate_cck() ? (IWM_RATE_1M_PLCP | IWM_RATE_MCS_CCK_MSK | ant_mask()) : (IWM_RATE_6M_PLCP | ant_mask());
  }
  tx->sta_id = IWM_STATION_ID;
  tx->sec_ctl = 0;
  tx->len = (uint16_t)(hdrlen + blen);
  tx->tid_tspec = type == 0x08 ? IWM_TID_NON_QOS : IWM_MAX_TID_COUNT;
  tx->life_time = IWM_TX_CMD_LIFE_TIME_INFINITE;
  tx->pm_frame_timeout = type == 0 ? (sub == 0x00 || sub == 0x20 ? 3 : 2) : 0;
  {
    unsigned long sp = pa + sizeof *h + offsetof(struct iwm_tx_cmd, scratch);
    tx->dram_lsb_ptr = (uint32_t)sp;
    tx->dram_msb_ptr = (uint8_t)iwm_get_dma_hi_addr(sp);
  }
  memcpy((uint8_t *)tx + sizeof *tx, wh, (size_t)hdrlen);
  if (blen) memcpy(base + TX_BODY, body, (size_t)blen);
  memset(desc, 0, sizeof *desc);
  lo = (uint32_t)pa;
  memcpy(&desc->tbs[0].lo, &lo, 4);
  desc->tbs[0].hi_n_len = (uint16_t)(iwm_get_dma_hi_addr(pa) | (TB0_SIZE << 4));
  lo = (uint32_t)(pa + TB0_SIZE);
  memcpy(&desc->tbs[1].lo, &lo, 4);
  desc->tbs[1].hi_n_len = (uint16_t)(iwm_get_dma_hi_addr(pa + TB0_SIZE) | ((first - TB0_SIZE) << 4));
  desc->num_tbs = 2;
  if (blen) {
    lo = (uint32_t)(pa + TX_BODY);
    memcpy(&desc->tbs[2].lo, &lo, 4);
    desc->tbs[2].hi_n_len = (uint16_t)(iwm_get_dma_hi_addr(pa + TX_BODY) | (blen << 4));
    desc->num_tbs = 3;
  }
  tx_kind[slot] = (uint8_t)kind;
  update_sched(TXQ, slot, IWM_STATION_ID, (uint16_t)(hdrlen + blen));
  txq_cur[TXQ] = (slot + 1) % TX_COUNT;
  __sync_synchronize();
  wr(IWM_HBUS_TARG_WRPTR, (uint32_t)(TXQ << 8 | txq_cur[TXQ]));
  return 0;
}

/* a frame sent: its status (iwm_rx_tx_cmd); management's and EAPOL's said */
static void rx_tx_done(struct iwm_rx_packet * pkt, uint32_t plen)
{
  struct iwm_tx_resp r;
  int status, idx = pkt->hdr.idx;
  if (plen < sizeof r) return;
  memcpy(&r, pkt->data, sizeof r);
  status = r.status.status & IWM_TX_STATUS_MSK;
  if (tx_kind[idx] || ((status != IWM_TX_STATUS_SUCCESS && status != IWM_TX_STATUS_DIRECT_DONE) && tx_fail_said < 10)) {
    if (!tx_kind[idx]) tx_fail_said++;
    say("  sent: frame %02x, status %02x after %u retries%s", r.frame_ctrl & 0xff, status, r.failure_frame,
        status == IWM_TX_STATUS_SUCCESS || status == IWM_TX_STATUS_DIRECT_DONE ? "" : " (not acknowledged)");
  }
}

/* ---- the firmware's contexts for a network (MAC, binding, station) ---- */

static const uint8_t rate_val[12] = { 2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108 };

static void ack_rates(int * cck_out, int * ofdm_out)    /* (iwm_ack_rates) */
{
  int i, j, lc = -1, lo = -1, cck = 0, ofdm = 0;
  for (i = 0; i < lk.b.nrates; i++) {
    if (!(lk.b.rates[i] & 0x80)) continue;
    for (j = 0; j < 12; j++) if (rate_val[j] == (lk.b.rates[i] & 0x7f)) break;
    if (j == 12) continue;
    if (j < 4) { if (lk.b.channel <= 14) { cck |= 1 << j; if (lc < 0 || lc > j) lc = j; } }
    else { ofdm |= 1 << (j - 4); if (lo < 0 || lo > j) lo = j; }
  }
  if (8 < lo) ofdm |= 1 << 4;                  /* 24 Mb/s */
  if (6 < lo) ofdm |= 1 << 2;                  /* 12 */
  ofdm |= 1;                                   /* 6 */
  if (3 < lc) cck |= 1 << 3;
  if (2 < lc) cck |= 1 << 2;
  if (1 < lc) cck |= 1 << 1;
  cck |= 1;
  *cck_out = cck;
  *ofdm_out = ofdm;
}

static int mac_ctxt_cmd(uint32_t action, int assoc)     /* (iwm_mac_ctxt_cmd) */
{
  static const struct { uint8_t ecwmin, ecwmax, aifsn; uint16_t txop; } edca[4] = {
    { 4, 10, 3, 0 }, { 4, 10, 7, 0 }, { 3, 4, 2, 94 }, { 2, 3, 2, 47 } };   /* BE, BK, VI, VO */
  struct iwm_mac_ctx_cmd c;
  int i, cck, ofdm;
  memset(&c, 0, sizeof c);
  c.id_and_color = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  c.action = action;
  c.mac_type = IWM_FW_MAC_TYPE_BSS_STA;
  c.tsf_id = IWM_TSF_ID_A;
  memcpy(c.node_addr, nvm.hw_addr, 6);
  memcpy(c.bssid_addr, lk.b.bssid, 6);
  ack_rates(&cck, &ofdm);
  c.cck_rates = (uint32_t)cck;
  c.ofdm_rates = (uint32_t)ofdm;
  c.cck_short_preamble = (lk.b.cap & 0x20) ? IWM_MAC_FLG_SHORT_PREAMBLE : 0;
  c.short_slot = (lk.b.cap & 0x400) || lk.b.channel > 14 ? IWM_MAC_FLG_SHORT_SLOT : 0;
  for (i = 0; i < 4; i++) {
    int f = ac_to_fifo[i];
    c.ac[f].cw_min = (uint16_t)((1 << edca[i].ecwmin) - 1);
    c.ac[f].cw_max = (uint16_t)((1 << edca[i].ecwmax) - 1);
    c.ac[f].aifsn = edca[i].aifsn;
    c.ac[f].fifos_mask = (uint8_t)(1 << f);
    c.ac[f].edca_txop = (uint16_t)(edca[i].txop * 32);
  }
  c.filter_flags = IWM_MAC_FILTER_ACCEPT_GRP;
  if (!assoc || !lk.aid || !lk.b.dtim_period || !lk.b.bintval)
    c.filter_flags |= IWM_MAC_FILTER_IN_BEACON;
  else {                                       /* (iwm_mac_ctxt_cmd_fill_sta) */
    uint32_t dtim_off = (uint32_t)lk.b.dtim_count * lk.b.bintval * 1024;
    c.sta.is_assoc = 1;
    c.sta.dtim_time = lk.b.rstamp + dtim_off;
    c.sta.dtim_tsf = lk.b.tsf + dtim_off;
    c.sta.bi = lk.b.bintval;
    c.sta.bi_reciprocal = iwm_reciprocal(lk.b.bintval);
    c.sta.dtim_interval = (uint32_t)lk.b.bintval * lk.b.dtim_period;
    c.sta.dtim_reciprocal = iwm_reciprocal(c.sta.dtim_interval);
    c.sta.listen_interval = 10;
    c.sta.assoc_id = lk.aid;
    c.sta.assoc_beacon_arrive_time = lk.b.rstamp;
  }
  return send_cmd(IWM_MAC_CONTEXT_CMD, 0, &c, sizeof c);
}

static int binding_cmd(uint32_t action)                 /* (iwm_binding_cmd, its v1) */
{
  struct iwm_binding_cmd_v1 c;
  uint32_t status = 0;
  int i;
  memset(&c, 0, sizeof c);
  c.id_and_color = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  c.action = action;
  c.phy = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  c.macs[0] = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  for (i = 1; i < IWM_MAX_MACS_IN_BINDING; i++) c.macs[i] = IWM_FW_CTXT_INVALID;
  if (send_cmd_status(IWM_BINDING_CONTEXT_CMD, &c, sizeof c, &status) < 0) return -1;
  if (status) { say("BINDING: status %u", status); return -1; }
  return 0;
}

static int add_sta_cmd(int update)                      /* (iwm_add_sta_cmd, without HT) */
{
  struct iwm_add_sta_cmd c;
  uint32_t status = 0;
  int i;
  memset(&c, 0, sizeof c);
  c.sta_id = IWM_STATION_ID;
  c.mac_id_n_color = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  for (i = 0; i < 4; i++) c.tfd_queue_msk |= 1u << (IWM_DQA_MIN_MGMT_QUEUE + i);
  if (!update) memcpy(c.addr, lk.b.bssid, 6);
  c.add_modify = update ? 1 : 0;
  c.station_flags_msk = IWM_STA_FLG_FAT_EN_MSK | IWM_STA_FLG_MIMO_EN_MSK;
  if (update) c.modify_mask = IWM_STA_MODIFY_QUEUES | IWM_STA_MODIFY_TID_DISABLE_TX;
  c.tid_disable_tx = 0xffff;
  if (send_cmd_status(IWM_ADD_STA, &c, isset(ucode_api, IWM_UCODE_TLV_API_STA_TYPE) ? (int)sizeof c
                      : (int)sizeof (struct iwm_add_sta_cmd_v7), &status) < 0) return -1;
  if ((status & IWM_ADD_STA_STATUS_MASK) != IWM_ADD_STA_SUCCESS) { say("ADD_STA: status %x", status); return -1; }
  return 0;
}

static int rm_sta_cmd(void)
{
  struct iwm_rm_sta_cmd c;
  memset(&c, 0, sizeof c);
  c.sta_id = IWM_STATION_ID;
  return send_cmd(IWM_REMOVE_STA, 0, &c, sizeof c);
}

/* the firmware kept on the network's channel while joining (iwm_protect_session) */
static void protect_session(uint32_t duration, uint32_t max_delay)
{
  struct iwm_time_event_cmd c;
  static unsigned char resp[64];
  int rlen = 0;
  memset(&c, 0, sizeof c);
  c.id_and_color = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  c.action = IWM_FW_CTXT_ACTION_ADD;
  c.id = IWM_TE_BSS_STA_AGGRESSIVE_ASSOC;
  c.apply_time = 0;
  c.max_frags = IWM_TE_V2_FRAG_NONE;
  c.max_delay = max_delay;
  c.interval = 1;
  c.duration = duration;
  c.repeat = 1;
  c.policy = IWM_TE_V2_NOTIF_HOST_EVENT_START | IWM_TE_V2_NOTIF_HOST_EVENT_END | IWM_T2_V2_START_IMMEDIATELY;
  if (send_cmd2(IWM_TIME_EVENT_CMD, 0, &c, sizeof c, NULL, 0, resp, sizeof resp, &rlen) < 0) say("TIME_EVENT refused");
  else if (rlen >= (int)sizeof (struct iwm_rx_packet) + 4 && *(uint32_t *)((struct iwm_rx_packet *)resp)->data)
    say("TIME_EVENT: status %u", *(uint32_t *)((struct iwm_rx_packet *)resp)->data);
}

static int update_quotas(int running)                   /* (iwm_update_quotas, v1) */
{
  struct iwm_time_quota_cmd_v1 c;
  int i;
  memset(&c, 0, sizeof c);
  for (i = 0; i < IWM_MAX_BINDINGS; i++) c.quotas[i].id_and_color = IWM_FW_CTXT_INVALID;
  c.quotas[0].id_and_color = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  c.quotas[0].quota = running ? IWM_MAX_QUOTA : 0;
  c.quotas[0].max_duration = 0;
  return send_cmd(IWM_TIME_QUOTA_CMD, 0, &c, sizeof c);
}

static int allow_mcast(void)
{
  uint8_t buf[(sizeof (struct iwm_mcast_filter_cmd) + 3) & ~3u];
  struct iwm_mcast_filter_cmd * c = (void *)buf;
  memset(buf, 0, sizeof buf);
  c->filter_own = 1;
  c->pass_all = 1;
  memcpy(c->bssid, lk.b.bssid, 6);
  return send_cmd(IWM_MCAST_FILTER_CMD, 0, buf, sizeof buf);
}

static int mac_power_cmd(void)                          /* (iwm_power_mac_update_mode: no power save) */
{
  struct iwm_mac_power_cmd c;
  memset(&c, 0, sizeof c);
  c.id_and_color = IWM_FW_CMD_ID_AND_COLOR(0, 0);
  c.keep_alive_seconds = 25;
  c.flags = IWM_POWER_FLAGS_POWER_SAVE_ENA_MSK;
  return send_cmd(IWM_MAC_PM_POWER_TABLE, 0, &c, sizeof c);
}

/* ---- the frames of joining ---- */

static void hdr80211(uint8_t * h, uint8_t fc0, uint8_t fc1, const uint8_t * a1, const uint8_t * a3)
{
  memset(h, 0, 24);
  h[0] = fc0;
  h[1] = fc1;
  memcpy(h + 4, a1, 6);
  memcpy(h + 10, nvm.hw_addr, 6);
  memcpy(h + 16, a3, 6);
}

static int send_auth(void)
{
  uint8_t h[24], b[6] = { 0, 0, 1, 0, 0, 0 };   /* open system, sequence 1, status 0 */
  hdr80211(h, 0xb0, 0, lk.b.bssid, lk.b.bssid);
  return tx_frame(h, 24, b, 6, 1);
}

static int send_assoc(void)
{
  uint8_t h[24], b[256];
  int n = 0, i, nr = 0, rl = 0;
  uint16_t cap = 0x0001;                       /* ESS */
  const unsigned char * rsn = lk.rsn ? wpa_ie(&rl) : NULL;
  if (lk.b.cap & 0x10) cap |= 0x0010;          /* privacy */
  if (lk.b.cap & 0x20) cap |= 0x0020;          /* short preamble */
  if (lk.b.cap & 0x400) cap |= 0x0400;         /* short slot */
  hdr80211(h, 0x00, 0, lk.b.bssid, lk.b.bssid);
  b[n++] = (uint8_t)cap; b[n++] = (uint8_t)(cap >> 8);
  b[n++] = 10; b[n++] = 0;                     /* listen interval */
  b[n++] = 0; b[n++] = (uint8_t)strlen(lk.ssid);
  memcpy(b + n, lk.ssid, strlen(lk.ssid)); n += (int)strlen(lk.ssid);
  {                                            /* the rates: ours as the network's, basic ones as it says */
    uint8_t r[12];
    for (i = lk.b.channel <= 14 ? 0 : 4; i < 12; i++) {
      int j, basic = 0;
      for (j = 0; j < lk.b.nrates; j++) if ((lk.b.rates[j] & 0x7f) == rate_val[i]) basic = lk.b.rates[j] & 0x80;
      r[nr++] = (uint8_t)(rate_val[i] | basic);
    }
    b[n++] = 1; b[n++] = (uint8_t)(nr > 8 ? 8 : nr);
    memcpy(b + n, r, (size_t)(nr > 8 ? 8 : nr)); n += nr > 8 ? 8 : nr;
    if (nr > 8) { b[n++] = 50; b[n++] = (uint8_t)(nr - 8); memcpy(b + n, r + 8, (size_t)(nr - 8)); n += nr - 8; }
  }
  if (rsn && rl > 0 && n + rl < (int)sizeof b - 16) { memcpy(b + n, rsn, (size_t)rl); n += rl; }
  if (lk.b.wmm) {                              /* WMM's information element: QoS info 0 */
    static const uint8_t wmm[] = { 221, 7, 0x00, 0x50, 0xf2, 2, 0, 1, 0 };
    memcpy(b + n, wmm, sizeof wmm); n += (int)sizeof wmm;
  }
  return tx_frame(h, 24, b, n, 1);
}

static void send_deauth(int reason)
{
  uint8_t h[24], b[2] = { (uint8_t)reason, 0 };
  hdr80211(h, 0xc0, 0, lk.b.bssid, lk.b.bssid);
  tx_frame(h, 24, b, 2, 1);
}

/* the AP's answers while joining; its deauthentication or disassociation */
static void rx_join_mgmt(const uint8_t * f, uint32_t len)
{
  int sub = f[0] & 0xf0;
  if (lk.state == L_IDLE || memcmp(f + 10, lk.b.bssid, 6) || memcmp(f + 4, nvm.hw_addr, 6)) return;
  if (sub == 0xb0 && len >= 30) {               /* authentication: algorithm, sequence, status */
    if ((f[26] | f[27] << 8) == 2) { lk.auth_status = f[28] | f[29] << 8; lk.got_auth = 1; }
  } else if ((sub == 0x10 || sub == 0x30) && len >= 30) {   /* (re)association response */
    lk.assoc_status = f[26] | f[27] << 8;
    lk.aid = (uint16_t)((f[28] | f[29] << 8) & 0x3fff);
    lk.got_assoc = 1;
  } else if ((sub == 0xc0 || sub == 0xa0) && len >= 26) {    /* deauthentication, disassociation */
    lk.lost = f[24] | f[25] << 8;
    say("%s by the access point (reason %d)", sub == 0xc0 ? "deauthenticated" : "disassociated", lk.lost);
    if (!lk.lost) lk.lost = -1;
  }
}

/* ---- data frames: Ethernet's to 802.11's and back ---- */

#define QLEN   64
#define QFRAME 1600
struct fq { unsigned char d[QLEN][QFRAME]; int len[QLEN], head, n; };
static struct fq rxq, txq;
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
   known (EAPOL's first replies before it); kind 1: logged */
static int send_eth(const uint8_t * eth, int n, int kind)
{
  uint8_t h[24], body[QFRAME + 16], out[QFRAME + 32];
  int bl;
  if (n < 14 || n > QFRAME) return -1;
  hdr80211(h, 0x08, 0x01, lk.b.bssid, eth);     /* ToDS: A1 the AP, A2 us, A3 the destination */
  memcpy(body, "\xaa\xaa\x03\x00\x00\x00", 6);
  memcpy(body + 6, eth + 12, (size_t)(n - 12));
  bl = 6 + n - 12;
  if (!lk.have_ptk) return tx_frame(h, 24, body, bl, kind);
  h[1] |= 0x40;                                /* protected */
  bl = ccmp_encrypt(lk.tk, ++lk.tx_pn, 0, h, 24, body, bl, out);
  if (bl < 0) return -1;
  return tx_frame(h, 24, out, bl, kind);
}

static void eapol(const uint8_t * eth, int n)
{
  unsigned char reply[300];
  int rl = 0, r;
  struct wpa_keys k;
  if (!lk.rsn) return;
  memset(&k, 0, sizeof k);
  r = wpa_eapol(eth, n, reply, &rl, &k);
  if (r & WPA_REPLY) send_eth(reply, rl, 1);
  if (r & WPA_PTK) { memcpy(lk.tk, k.tk, 16); lk.have_ptk = 1; lk.tx_pn = 0; say("WPA2: the pairwise key"); }
  if (r & WPA_GTK) {
    if (k.gtk_len != 16) say("WPA2: a group key of %d bytes (not CCMP): broadcasts lost", k.gtk_len);
    else { memcpy(lk.gtk, k.gtk, 16); lk.gtk_idx = k.gtk_idx; lk.have_gtk = 1; say("WPA2: the group key (index %d)", k.gtk_idx); }
  }
}

static int data_said;

/* a data frame from the AP: decrypted, to Ethernet, to netd (EAPOL to wpa.c) */
static void rx_data(const uint8_t * f, uint32_t len, int rssi)
{
  static uint8_t plain[4096], eth[QFRAME + 32];
  int qos = (f[0] & 0x80) != 0, hl = 24 + (qos ? 2 : 0), bl, type;
  const uint8_t * body;
  static int last_seq = -1;
  int seq = f[22] | f[23] << 8;
  if (lk.state < L_ASSOC || !lk.got_assoc || (f[1] & 3) != 2 || memcmp(f + 10, lk.b.bssid, 6)) return;
  if (f[0] & 0x40) return;                     /* (no data: a null frame) */
  if ((f[4] & 1) && !memcmp(f + 16, nvm.hw_addr, 6)) return;   /* (our own broadcast, sent back) */
  if (!(f[4] & 1)) {                           /* a retry of the last one: dropped */
    if ((f[1] & 0x08) && seq == last_seq) return;
    last_seq = seq;
  }
  if (qos && (f[1] & 0x80)) hl += 4;           /* (an HT control field) */
  if ((int)len < hl + 8) return;
  if (rssi > -256) lk.rssi = rssi;
  body = f + hl;
  bl = (int)len - hl;
  if (f[1] & 0x40) {                           /* protected: the pairwise key, or the group's */
    int group = f[4] & 1;
    const uint8_t * key = group ? lk.gtk : lk.tk;
    if (group ? !lk.have_gtk : !lk.have_ptk) return;
    bl = ccmp_decrypt(key, f, hl, body, bl, plain, NULL, NULL);
    if (bl < 0) { if (data_said++ < 5) say("a %s frame not decrypted", group ? "group" : "unicast"); return; }
    body = plain;
  } else if (lk.have_ptk && !(bl >= 8 && body[6] == 0x88 && body[7] == 0x8e))
    return;                                    /* (unprotected: only EAPOL) */
  if (bl < 8 || body[0] != 0xaa || body[1] != 0xaa || body[2] != 0x03) return;
  type = body[6] << 8 | body[7];
  if (bl - 8 + 14 > (int)sizeof eth) return;
  memcpy(eth, f + 4, 6);                       /* DA: A1 */
  memcpy(eth + 6, f + 16, 6);                  /* SA: A3 */
  eth[12] = (uint8_t)(type >> 8); eth[13] = (uint8_t)type;
  memcpy(eth + 14, body + 8, (size_t)(bl - 8));
  if (type == 0x888e) { eapol(eth, bl - 8 + 14); return; }
  if (lk.state != L_RUN) return;
  pthread_mutex_lock(&qlock);
  if (rx_attached && fq_put(&rxq, eth, bl - 8 + 14) == 0) pthread_cond_signal(&rx_ready);
  pthread_mutex_unlock(&qlock);
}

/* ---- joining and leaving ---- */

static void leave(int deauth)
{
  if (lk.state == L_IDLE && !lk.mac_added) return;
  if (!nic_lock()) return;
  if (deauth && lk.state >= L_ASSOC) send_deauth(3);
  if (lk.state == L_RUN) update_quotas(0);
  if (lk.sta_added) { rm_sta_cmd(); lk.sta_added = 0; }
  if (lk.binding_added) { binding_cmd(IWM_FW_CTXT_ACTION_REMOVE); lk.binding_added = 0; }
  if (lk.mac_added) { mac_ctxt_cmd(IWM_FW_CTXT_ACTION_REMOVE, 0); lk.mac_added = 0; }
  nic_unlock();
  pthread_mutex_lock(&qlock);
  lk.state = L_IDLE;
  lk.have_ptk = lk.have_gtk = 0;
  memset(lk.tk, 0, sizeof lk.tk);
  memset(lk.gtk, 0, sizeof lk.gtk);
  pthread_mutex_unlock(&qlock);
}

/* wait (polling) for a flag, up to ms */
static int wait_flag(volatile int * flag, int ms)
{
  long long end = now_us() + ms * 1000LL;
  while (!*flag && now_us() < end) {
    rx_poll();
    if (check_errors() < 0) return -1;
    mynos_sleep(1000);
  }
  return *flag ? 0 : -1;
}

static void want(const char * why, char * err, int errlen) { snprintf(err, (size_t)errlen, "%s", why); say("join: %s", why); }

/* the network named, its strongest access point: 0 joined, or -1 and why */
static int join(const char * ssid, const char * pass, char * err, int errlen)
{
  int i, k, found = -1;
  long long t0 = now_us();
  leave(1);
  for (k = 0; k < 2 && found < 0; k++) {
    if (k == 1 || !nbss || now_us() - scanned_at > SCAN_OLD_US) lmac_scan();
    pthread_mutex_lock(&qlock);
    for (i = 0; i < nbss; i++) if (!strcmp(bsses[i].ssid, ssid) && bsses[i].channel) { found = i; break; }
    if (found >= 0) lk.b = bsses[found];
    pthread_mutex_unlock(&qlock);
  }
  if (found < 0) { want("the network is not in range", err, errlen); return -1; }
  snprintf(lk.ssid, sizeof lk.ssid, "%s", ssid);
  lk.rsn = lk.b.secured == 2;
  if (lk.b.secured == 1) { want("the network is not WPA2 (WEP or WPA1): not supported", err, errlen); return -1; }
  if (lk.rsn && !pass[0]) { want("the network needs a passphrase", err, errlen); return -1; }
  if (lk.rsn && lk.b.group != 4) { want("the network's group cipher is not CCMP (TKIP): not supported", err, errlen); return -1; }
  say("join: %s, channel %d, %d dBm, %s%s%s, beacon %u TU, DTIM %u",
      env_ssid[0] && !strcmp(ssid, env_ssid) ? "wifi.env's network" : "a network asked for",
      lk.b.channel, lk.b.rssi, lk.rsn ? "WPA2" : "open", lk.b.wmm ? ", WMM" : "", lk.b.ht ? ", HT" : "",
      lk.b.bintval, lk.b.dtim_period);
  if (lk.rsn) wpa_start(ssid, pass, nvm.hw_addr, lk.b.group);
  lk.rssi = lk.b.rssi;
  lk.aid = 0;
  lk.lost = 0;
  if (!nic_lock()) { want("the chip did not wake", err, errlen); return -1; }
  if (phy_ctxt_cmd(0, lk.b.channel, IWM_FW_CTXT_ACTION_MODIFY) < 0) { nic_unlock(); want("the PHY context refused the channel", err, errlen); return -1; }
  if (mac_ctxt_cmd(IWM_FW_CTXT_ACTION_ADD, 0) < 0) { nic_unlock(); want("the MAC context refused", err, errlen); return -1; }
  lk.mac_added = 1;
  if (binding_cmd(IWM_FW_CTXT_ACTION_ADD) < 0) { nic_unlock(); leave(0); want("the binding refused", err, errlen); return -1; }
  lk.binding_added = 1;
  if (add_sta_cmd(0) < 0) { nic_unlock(); leave(0); want("the station refused", err, errlen); return -1; }
  lk.sta_added = 1;
  protect_session((uint32_t)(lk.b.bintval ? lk.b.bintval : 100) * 5, (uint32_t)(lk.b.bintval ? lk.b.bintval : 100) / 2);
  nic_unlock();
  mynos_sleep(20000);
  lk.state = L_AUTH;
  for (i = 0, lk.got_auth = 0; i < 4 && !lk.got_auth; i++) {
    send_auth();
    wait_flag(&lk.got_auth, 300);
  }
  if (!lk.got_auth || lk.auth_status) {
    leave(0);
    snprintf(err, (size_t)errlen, lk.got_auth ? "the access point refused the authentication (status %d)" :
             "no answer from the access point", lk.auth_status);
    say("join: %s", err);
    return -1;
  }
  lk.state = L_ASSOC;
  for (i = 0, lk.got_assoc = 0; i < 4 && !lk.got_assoc; i++) {
    send_assoc();
    wait_flag(&lk.got_assoc, 500);
  }
  if (!lk.got_assoc || lk.assoc_status) {
    leave(1);
    snprintf(err, (size_t)errlen, lk.got_assoc ? "the access point refused the association (status %d)" :
             "no answer to the association", lk.assoc_status);
    say("join: %s", err);
    return -1;
  }
  say("join: authenticated and associated (AID %u) in %lld ms", lk.aid, (now_us() - t0) / 1000);
  pthread_mutex_lock(&qlock);                  /* (its latest beacon's time, for the DTIM) */
  for (i = 0; i < nbss; i++)
    if (!memcmp(bsses[i].bssid, lk.b.bssid, 6)) {
      lk.b.tsf = bsses[i].tsf; lk.b.rstamp = bsses[i].rstamp; lk.b.dtim_count = bsses[i].dtim_count;
      if (bsses[i].dtim_period) lk.b.dtim_period = bsses[i].dtim_period;
    }
  pthread_mutex_unlock(&qlock);
  if (!nic_lock()) { leave(0); want("the chip did not wake", err, errlen); return -1; }
  if (add_sta_cmd(1) < 0 || mac_ctxt_cmd(IWM_FW_CTXT_ACTION_MODIFY, 1) < 0 || allow_mcast() < 0 ||
      mac_power_cmd() < 0 || update_quotas(1) < 0) {
    nic_unlock();
    leave(1);
    want("the firmware refused the association's settings", err, errlen);
    return -1;
  }
  nic_unlock();
  lk.state = L_KEYS;
  if (lk.rsn) {
    long long end = now_us() + 8000000LL;
    while (!(lk.have_ptk && lk.have_gtk) && !lk.lost && now_us() < end) {
      rx_poll();
      if (check_errors() < 0) break;
      mynos_sleep(1000);
    }
    if (!(lk.have_ptk && lk.have_gtk)) {
      leave(1);
      want(lk.have_ptk ? "no group key from the access point" : "the WPA2 handshake failed (a wrong passphrase?)", err, errlen);
      return -1;
    }
  }
  pthread_mutex_lock(&qlock);
  lk.state = L_RUN;
  lk.count++;
  pthread_mutex_unlock(&qlock);
  say("join: connected in %lld ms", (now_us() - t0) / 1000);
  return 0;
}

/* ---- wifi/1, as wifid serves it (the Pi's): "wifi" (0 the MAC address,
   1 send a frame, 2 the status, 4 the signal, 8 on, asked), "wifirx" (3
   the frames), "wifictl" (5 scan: the networks, the strongest first,
   each name once; 6 join, remembered in /etc/secrets/wifi.env;
   7 disconnect; 8 on or off). The main thread alone speaks to the
   chip: what is asked is handed to it under qlock. ---- */

enum { OP_NONE, OP_SCAN, OP_JOIN, OP_LEAVE, OP_ON, OP_OFF };
static pthread_cond_t op_cond = PTHREAD_COND_INITIALIZER, op_done = PTHREAD_COND_INITIALIZER;
static int op, op_result, ctl_port = -1, enabled = 1;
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
    wire_put_string(w, (const char *)nvm.hw_addr, 6);
  } else if (k == 1) {
    unsigned int n;
    const char * f = wire_get_string(r, &n);
    int e;
    if (r->error || n < 14 || n > QFRAME) { wire_reply_error(w, "invalid: a frame"); return; }
    pthread_mutex_lock(&qlock);
    e = lk.state == L_RUN ? fq_put(&txq, (const unsigned char *)f, (int)n) : 0;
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
    else if (({ wire_reader k = r; long long n = wire_get_int(&k); n != 2 && n != 4 && n != 5; }) && !mynos_mayManage(ch))
      wire_reply_error(&w, "denied: the network is an administrator's to change");   /* (its state, a scan: anybody's) */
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
static void do_asked(void)
{
  int what, r = 0;
  char ssid[33], pass[65], err[128] = "";
  pthread_mutex_lock(&qlock);
  what = op;
  memcpy(ssid, op_ssid, sizeof ssid);
  memcpy(pass, op_pass, sizeof pass);
  pthread_mutex_unlock(&qlock);
  if (what == OP_NONE) return;
  if ((what == OP_SCAN || what == OP_JOIN) && !enabled) { r = -1; snprintf(err, sizeof err, "the Wi-Fi is off (wifi on)"); }
  else if (what == OP_SCAN) { r = lmac_scan(); if (r < 0) snprintf(err, sizeof err, "the scan failed (/var/hwinfo's iwm.txt)"); }
  else if (what == OP_ON) {
    if (!enabled) { enabled = 1; write_env(); want_join = env_ssid[0] != 0; next_join = 0; say("the Wi-Fi turned on"); }
  } else if (what == OP_OFF) {
    want_join = 0;
    leave(1);
    if (enabled) { enabled = 0; write_env(); say("the Wi-Fi turned off"); }
  } else if (what == OP_LEAVE) { want_join = 0; leave(1); }
  else {                                       /* join: remembered if it worked */
    want_join = 0;
    r = join(ssid, pass, err, sizeof err);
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
static void send_queued(void)
{
  static unsigned char fr[QFRAME];
  int n;
  for (;;) {
    pthread_mutex_lock(&qlock);
    n = fq_get(&txq, fr);
    pthread_mutex_unlock(&qlock);
    if (n < 0) break;
    if (lk.state == L_RUN) send_eth(fr, n, 0);
  }
}

int main(void)
{
  uint64_t bar;
  unsigned int cmd, r40;
  char dir[200], path[240];
  if (find_chip() < 0) return MYNOS_EXIT_NO_DEVICE;                /* (no Intel 3165: nothing to do) */
  if (mynos_hwinfoDir(dir, sizeof dir) == 0) {
    snprintf(path, sizeof path, "%s/iwm.txt", dir);
    trace = fopen(path, "w");
  }
  say("Intel Wireless-AC 3165 at %02x:%02x.%x", pci_bus, pci_dev, pci_fn);
  cap_off = pcie_cap();
  /* PCI: its retry timeout off (iwm: keeps PCI's retries from C3), memory
     and bus master on, INTx off (polled) */
  r40 = pci_read32(pci_bus, pci_dev, pci_fn, 0x40);
  pci_write32(pci_bus, pci_dev, pci_fn, 0x40, r40 & ~0xff00u);
  cmd = pci_read32(pci_bus, pci_dev, pci_fn, 4);
  pci_write32(pci_bus, pci_dev, pci_fn, 4, (cmd & 0xFFFF) | 0x6 | 0x400);
  bar = pci_read32(pci_bus, pci_dev, pci_fn, 0x10);
  if ((bar & 6) == 4) bar |= (uint64_t)pci_read32(pci_bus, pci_dev, pci_fn, 0x14) << 32;
  bar &= ~(uint64_t)0xF;
  if (bar != (unsigned long)bar) { say("its registers at %llx: out of reach", (unsigned long long)bar); return 1; }
  regs = mynos_mapPhysical((unsigned long)bar, 2);
  if (!regs) { say("cannot map its registers at %llx", (unsigned long long)bar); return 1; }
  hw_rev = rd(IWM_CSR_HW_REV);
  say("registers at %llx, HW_REV %08x, PCIe capability at %02x, GP_CNTRL %08x", (unsigned long long)bar, hw_rev, cap_off,
      rd(IWM_CSR_GP_CNTRL));
  if (hw_rev == 0xFFFFFFFF) { say("the chip does not answer"); return 1; }
  if (read_firmware() < 0 || alloc_dma() < 0) return 1;
  if (start_hw() < 0) return 1;
  say("powered up; RF kill %s", rfkill ? "ON (the radio switched off)" : "off");
  if (run_init(1) < 0) { say("stage 1 (the NVM) failed"); stop_device(); return 1; }
  stop_device();
  if (start_hw() < 0) return 1;
  if (init_hw() < 0) { say("the RT firmware's start failed"); stop_device(); return 1; }
  if (lmac_scan() == 0) say_networks();       /* (the first, for the trace) */
  start_services();
  read_env();
  if (!enabled) say("the Wi-Fi is off (" ENV_FILE "'s ENABLED=0; wifi on)");
  else if (env_ssid[0]) { say("%s: a network to join, a passphrase of %d characters", ENV_FILE, (int)strlen(env_pass)); want_join = 1; }
  else say("no network to join (wifi connect NAME PASSPHRASE)");
  for (;;) {                                    /* the firmware's notifications, what is asked, the frames */
    rx_poll();
    if (check_errors() < 0) break;
    do_asked();
    send_queued();
    if (lk.lost && lk.state != L_IDLE) {        /* dropped by the AP: joined again soon */
      leave(0);
      lk.lost = 0;
      next_join = now_us() + 3000000LL;
    }
    if (want_join && enabled && lk.state == L_IDLE && now_us() >= next_join) {
      char err[128];
      if (join(env_ssid, env_pass, err, sizeof err) < 0) next_join = now_us() + 20000000LL;
    }
    pthread_mutex_lock(&qlock);                 /* (asleep till asked, or a frame to send: 2 ms at most) */
    if (op == OP_NONE && !txq.n) {
      struct timespec t;
      deadline(&t, lk.state == L_RUN ? 2 : 20);
      pthread_cond_timedwait(&op_cond, &qlock, &t);
    }
    pthread_mutex_unlock(&qlock);
  }
  stop_device();
  return 1;
}
