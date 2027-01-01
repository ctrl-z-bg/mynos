/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * A PC's Intel Gigabit Ethernet, polled (mynos-e8c3): the I219 of the
 * chipsets from Skylake's to Raptor Lake's (PCI 8086:1a1e is the ASUS TUF
 * Dash F15's), and the 82574L, which QEMU has (-device e1000e). The same
 * calls as the RTL8168's (rtl8168.h): netd uses whichever card it finds.
 *
 * Written for MyNOS. One ring each way of 16-byte descriptors, as iPXE's
 * intel.c (GPL-2.0-or-later, Michael Brown). How an I219 is started comes
 * from Intel's own driver as FreeBSD and Linux have it (sys/dev/e1000,
 * BSD-3-Clause, Copyright (c) 2001-2020 Intel Corporation; e1000e,
 * GPL-2.0), read as documentation: the registers' names are kept, the code
 * is ours. iPXE resets the MAC alone; on the ASUS, as its firmware leaves
 * the chip, that was not enough: the link up, no frame received.
 *
 * What is done:
 *   - PCI: the card in D0, memory and bus mastering on, INTx off (netd
 *     polls it, as the RTL8168), its registers mapped;
 *   - the I219 shares its PHY with the chipset's management engine (ME):
 *     each access under the software flag (EXTCNF_CTRL), taken and given
 *     back. The PHY brought out of its low power mode (ULP), by the ME if
 *     it runs, else by us, its power toggled; then reset, if the ME allows
 *     it, and given the settings that the NVM holds for it;
 *   - before each reset of an I219 its rings emptied if it says so (PCI
 *     configuration 0xE4): a reset with descriptors pending hangs it until
 *     the machine is turned off;
 *   - the MAC reset, an I219's PHY with it, and started; its address the registers' (the chip
 *     loads it from the NVM);
 *   - every half second (e1k_check, netd's main loop): the link from
 *     STATUS; when it comes, the PHY's settings for its speed; a
 *     transmission that does not end in 2 s: the MAC started again.
 *
 * The NVM is only read: its window's cycles are always set to a read.
 * Not done: interrupts, jumbo frames, checksums, pause frames sent (those
 * received are heeded), Energy Efficient Ethernet (turned off).
 *
 * What one boot says: netd's log, and in full
 * /var/hwinfo/<processor>/e1000e.txt, as the RTL8168's. The MAC address
 * only as its first three bytes (the maker's).
 */

#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include "e1000e.h"
#include "ne2k.h"

#if defined(__x86_64__) || defined(__i386__)

#include <mynos_virtio.h>

/* ---------------------------------------------------------------- registers */

#define CTRL            0x0000
#define  CTRL_GIO_MASTER_DISABLE 0x00000004
#define  CTRL_ASDE      0x00000020
#define  CTRL_SLU       0x00000040
#define  CTRL_FRCSPD    0x00000800
#define  CTRL_FRCDPX    0x00001000
#define  CTRL_LANPHYPC_OVERRIDE 0x00010000
#define  CTRL_LANPHYPC_VALUE    0x00020000
#define  CTRL_MEHE      0x00080000
#define  CTRL_RST       0x04000000
#define  CTRL_RFCE      0x08000000
#define  CTRL_TFCE      0x10000000
#define  CTRL_PHY_RST   0x80000000u
#define STATUS          0x0008
#define  STATUS_FD      0x00000001
#define  STATUS_LU      0x00000002
#define  STATUS_LAN_INIT_DONE 0x00000200
#define  STATUS_PHYRA   0x00000400
#define  STATUS_GIO_MASTER_ENABLE 0x00080000
#define STRAP           0x000C
#define CTRL_EXT        0x0018
#define  CTRL_EXT_LPCD  0x00000004
#define  CTRL_EXT_FORCE_SMBUS 0x00000800
#define  CTRL_EXT_RO_DIS 0x00020000
#define  CTRL_EXT_PHYPDEN 0x00100000
#define  CTRL_EXT_DRV_LOAD 0x10000000
#define MDIC            0x0020
#define  MDIC_WRITE     0x04000000
#define  MDIC_READ      0x08000000
#define  MDIC_READY     0x10000000
#define  MDIC_ERROR     0x40000000
#define FEXTNVM6        0x0010
#define  FEXTNVM6_K1_OFF 0x80000000u
#define FEXTNVM4        0x0024
#define FEXTNVM         0x0028
#define  FEXTNVM_SW_CONFIG 0x08000000   /* the PHY's settings are the driver's to load */
#define FEXTNVM3        0x003C
#define ICR             0x00C0
#define IMC             0x00D8
#define FEXTNVM7        0x00E4
#define  FEXTNVM7_DISABLE_SMB_PERST 0x00000020
#define  FEXTNVM7_SIDE_CLK_UNGATE 0x00000004
#define RCTL            0x0100
#define  RCTL_EN        0x00000002
#define  RCTL_MPE       0x00000010
#define  RCTL_BAM       0x00008000
#define  RCTL_SECRC     0x04000000
#define TCTL            0x0400
#define  TCTL_EN        0x00000002
#define  TCTL_PSP       0x00000008
#define TIPG            0x0410
#define EXTCNF_CTRL     0x0F00
#define  EXTCNF_SWFLAG  0x00000020
#define  EXTCNF_GATE_PHY_CFG 0x00000080
#define EXTCNF_SIZE     0x0F08
#define PHY_CTRL        0x0F10
#define LEDCTL          0x0E00
#define IOSFPC          0x0F28
#define PBA             0x1000
#define PBECCSTS        0x100C
#define RDBAL           0x2800
#define RDTR            0x2820
#define RXDCTL          0x2828
#define RADV            0x282C
#define KABGTXD         0x3004
#define TDBAL           0x3800
#define TXDCTL          0x3828
#define TARC0           0x3840
#define TARC1           0x3940
#define  xBAH           0x04            /* from a ring's first register */
#define  xLEN           0x08
#define  xH             0x10
#define  xT             0x18
#define CRCERRS         0x4000          /* (the counters: cleared as they are read) */
#define ALGNERRC        0x4004
#define RXERRC          0x400C
#define MPC             0x4010
#define RLEC            0x4040
#define GPRC            0x4074
#define GPTC            0x4080
#define RNBC            0x40A0
#define RXCSUM          0x5000
#define RFCTL           0x5008
#define MTA             0x5200
#define RAL0            0x5400
#define RAH0            0x5404
#define  RAH_AV         0x80000000u
#define WUFC            0x5808
#define H2ME            0x5B50
#define  H2ME_ULP       0x00000800
#define  H2ME_ENFORCE_SETTINGS 0x00001000
#define FWSM            0x5B54
#define  FWSM_RSPCIPHY  0x00000040      /* 0: the ME does not let the PHY be reset */
#define  FWSM_ULP_CFG_DONE 0x00000400
#define  FWSM_FW_VALID  0x00008000      /* the ME runs */
#define FEXTNVM11       0x5BBC
#define  FEXTNVM11_DISABLE_MULR_FIX 0x00002000
#define FEXTNVM9        0x5BB4
#define FFLT_DBG        0x5F04
#define WUC             0x5800
#define FLASH           0xE000          /* the NVM's window: read only, here */
#define  HSFSTS         0x04
#define  FADDR          0x08
#define  FDATA0         0x10

#define RING_STATUS     0xE4            /* PCI configuration, an I219's */
#define  FLUSH_REQUIRED 0x100

/* the PHY's: a page and a register */
#define MII_BMCR        0
#define MII_BMSR        1
#define MII_ID1         2
#define MII_ID2         3
#define MII_ADV         4
#define MII_LPA         5
#define HV_OEM_BITS     768, 25
#define HV_SMB_ADDR     768, 26
#define HV_LED_CONFIG   768, 30
#define PORT_GEN_CFG    769, 17
#define I82577_CFG      0, 22
#define I82577_CTRL2    0, 18
#define  OEM_LPLU       0x0004
#define  OEM_RESTART_AN 0x0400
#define  OEM_GBE_DIS    0x0040
#define CV_SMB_CTRL     769, 23
#define HV_PM_CTRL      770, 17
#define LPI_CTRL        772, 20
#define PLL_CLOCK_GATE  772, 28
#define RX_PTR_GAP      776, 20
#define ULP_CONFIG1     779, 16
#define  ULP_BITS       (0x0004 | 0x0010 | 0x0100 | 0x0040 | 0x0020 | 0x0400 | 0x0800 | 0x1000)
#define EMI_RX_CONFIG   0xB20C

/* ---------------------------------------------------------------- the chips */

enum { C82574, SPT, CNP, TGP, ADP };    /* (an I219's chipset: Skylake's, Cannon Lake's...) */
static const struct { unsigned short first, last; int gen; const char * name; } chips[] = {
  { 0x10D3, 0x10D3, C82574, "82574L" }, { 0x10F6, 0x10F6, C82574, "82574LA" },
  { 0x156F, 0x1570, SPT, "I219 (Skylake)" }, { 0x15B7, 0x15B9, SPT, "I219 (Skylake)" },
  { 0x15D6, 0x15D8, SPT, "I219 (Kaby Lake)" }, { 0x15E3, 0x15E3, SPT, "I219 (Kaby Lake)" },
  { 0x15BB, 0x15BE, CNP, "I219 (Cannon Lake)" }, { 0x15DF, 0x15E2, CNP, "I219 (Ice Lake)" },
  { 0x0D4C, 0x0D4F, CNP, "I219 (Comet Lake)" }, { 0x0D53, 0x0D53, CNP, "I219 (Comet Lake)" },
  { 0x0D55, 0x0D55, CNP, "I219 (Comet Lake)" },
  { 0x15F4, 0x15F5, TGP, "I219 (Tiger Lake)" }, { 0x15F9, 0x15FC, TGP, "I219 (Tiger Lake)" },
  { 0x1A1C, 0x1A1F, ADP, "I219 (Alder Lake)" }, { 0x0DC5, 0x0DC8, ADP, "I219 (Raptor Lake)" },
};

/* ---------------------------------------------------------------- state */

#define RX_RING 128                     /* (each ring half a page) */
#define TX_RING 128
#define BUF     2048

struct desc {                           /* as the chip reads and writes it */
  uint64_t addr;
  uint16_t len;
  uint8_t  flags, cmd;                  /* sent: TX_DATA; the command. Received: a checksum */
  uint32_t status;                      /* bit 0 done, bit 1 the frame's end; bits 8-15 errors */
};
#define DONE      0x00000001
#define RX_EOP    0x00000002
#define RX_ERRORS 0x00009700            /* CRC, symbol, sequence, carrier, data */
#define TX_DATA   0x10                  /* the descriptor's type 1, data: an I219 drops, and says
                                           done, the frames of another (QEMU's 82574L does not) */
#define CMD_SEND  (0x20 | 0x08 | 0x02 | 0x01)   /* extended, report, CRC added, the frame's end */

static int pci_bus, pci_dev, pci_fn, pci_id, gen;
static const char * chip_name = "?";
static volatile struct desc * rxd, * txd;
static unsigned char * rxb, * txb;
static unsigned long ring_phys, rxb_phys, txb_phys;
static int rx_i, started;
static unsigned int tx_prod, tx_cons;
static unsigned char the_mac[6];
static int link_up = -1, link_speed, link_full, link_pause;
static long long t0, link_since;
static struct {
  unsigned long rx, rx_bytes, rx_dropped, tx, tx_bytes, tx_full, tx_waited, tx_stuck, resets, link_changes;
  unsigned long crc, align, rxerr, missed, lenerr, nobuf, good_rx, good_tx;   /* the chip's */
} st;
static int mdio_errors, flag_errors;

static long long now_ms(void)
{
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000LL + ts.tv_nsec / 1000000;
}

static volatile unsigned char * regs;
#define R32(r)     (*(volatile uint32_t *)(regs + (r)))
#define W32(r, v)  (R32(r) = (uint32_t)(v))
#define R16(r)     (*(volatile uint16_t *)(regs + (r)))
#define BARRIER()  __sync_synchronize()
#define FLUSH()    ((void)R32(STATUS))

/* (a read of the card takes a microsecond or so: waits shorter than the
   clock's millisecond) */
static void udelay(long us) { while (us-- > 0) { FLUSH(); FLUSH(); } }
static void mdelay(long ms) { mynos_sleep(ms * 1000); }

/* ---------------------------------------------------------------- the record */

#define REC_MAX 16384
static char rec[REC_MAX];
static int rec_len, rec_gen;
static pthread_mutex_t rec_lock = PTHREAD_MUTEX_INITIALIZER;

static void rec_line(int to_log, const char * fmt, va_list ap)
{
  char line[300];
  vsnprintf(line, sizeof line, fmt, ap);
  if (to_log) mynos_log("netd: e1000e: %s\n", line);
  pthread_mutex_lock(&rec_lock);
  if (rec_len + (int)strlen(line) + 16 < REC_MAX)
    rec_len += snprintf(rec + rec_len, REC_MAX - rec_len, "%6.1f %s\n", (now_ms() - t0) / 1000.0, line);
  rec_gen++;
  pthread_mutex_unlock(&rec_lock);
}

/* a line for the log and the record; for the record only */
static void say(const char * fmt, ...)  { va_list ap; va_start(ap, fmt); rec_line(1, fmt, ap); va_end(ap); }
static void note(const char * fmt, ...) { va_list ap; va_start(ap, fmt); rec_line(0, fmt, ap); va_end(ap); }

static const char * speed_text(void)
{
  static char s[64];
  if (link_up <= 0) return "down";
  snprintf(s, sizeof s, "%d Mb/s %s duplex%s", link_speed, link_full ? "full" : "half",
           link_pause ? ", rx pause" : "");
  return s;
}

static int counters_text(char * out, int max)
{
  int n = snprintf(out, max,
      "link: %s (%lu changes)\n"
      "received: %lu frames, %lu bytes; dropped %lu\n"
      "sent: %lu frames, %lu bytes; ring full %lu (waited for %lu), stuck %lu; chip started again %lu times\n"
      "chip's counts: received %lu, sent %lu; CRC %lu, alignment %lu, receive errors %lu, length %lu, "
      "missed %lu, no buffer %lu\n"
      "PHY: %d accesses failed, the software flag not had %d times\n",
      speed_text(), st.link_changes, st.rx, st.rx_bytes, st.rx_dropped,
      st.tx, st.tx_bytes, st.tx_full, st.tx_waited, st.tx_stuck, st.resets,
      st.good_rx, st.good_tx, st.crc, st.align, st.rxerr, st.lenerr, st.missed, st.nobuf,
      mdio_errors, flag_errors);
  return n < max ? n : max - 1;
}

/* the record in /var/hwinfo (there only on a stick that asks for it),
   again while something changes (as rtl8168.c's) */
static void * record_thread(void * arg)
{
  static char text[REC_MAX + 1024];
  char dir[200], path[260], prev[1024] = "";
  int gen_ = -1;
  long long last = 0;
  (void)arg;
  for (;;) {
    char now[1024];
    long long t = now_ms();
    int n;
    counters_text(now, sizeof now);
    if (mynos_hwinfoDir(dir, sizeof dir) == 0 && (gen_ != rec_gen || strcmp(now, prev)) &&
        (t - t0 < 60000 || t - last >= 30000)) {
      FILE * f;
      pthread_mutex_lock(&rec_lock);
      gen_ = rec_gen;
      memcpy(text, rec, rec_len);
      n = rec_len;
      pthread_mutex_unlock(&rec_lock);
      n += snprintf(text + n, sizeof text - n, "--- at %.0f s:\n%s", (t - t0) / 1000.0, now);
      snprintf(path, sizeof path, "%s/e1000e.txt", dir);
      if ((f = fopen(path, "w")) != NULL) {
        fwrite(text, 1, n, f);
        fclose(f);
      }
      strcpy(prev, now);
      last = t;
    }
    mynos_sleep(2000000);
  }
  return NULL;
}

/* ---------------------------------------------------------------- PCI */

static unsigned int cfg8(int reg)  { return (pci_read32(pci_bus, pci_dev, pci_fn, reg & ~3) >> ((reg & 3) * 8)) & 0xFF; }
static unsigned int cfg16(int reg) { return (pci_read32(pci_bus, pci_dev, pci_fn, reg & ~3) >> ((reg & 2) * 8)) & 0xFFFF; }

static int pci_cap(int id)
{
  int p, n = 0;
  if (!(cfg16(6) & 0x10)) return 0;
  for (p = cfg8(0x34) & 0xFC; p && n < 48; p = cfg8(p + 1) & 0xFC, n++)
    if ((int)cfg8(p) == id) return p;
  return 0;
}

static int find_card(void)
{
  int bus, dev, fn;
  unsigned int i;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if ((id & 0xFFFF) == 0x8086)
          for (i = 0; i < sizeof chips / sizeof chips[0]; i++)
            if (id >> 16 >= chips[i].first && id >> 16 <= chips[i].last) {
              pci_bus = bus; pci_dev = dev; pci_fn = fn; pci_id = id >> 16;
              gen = chips[i].gen; chip_name = chips[i].name;
              return 0;
            }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* (one function) */
      }
  return -1;
}

static int pci_setup(void)
{
  unsigned int v, cmd, lo = pci_read32(pci_bus, pci_dev, pci_fn, 0x10);
  int pm = pci_cap(0x01), pcie = pci_cap(0x10);
  unsigned long long addr = lo & ~0xFu;
  say("PCI %02x:%02x.%d: 8086:%04x rev %02x, %s", pci_bus, pci_dev, pci_fn, pci_id, cfg8(8), chip_name);
  if (pm && (v = pci_read32(pci_bus, pci_dev, pci_fn, pm + 4)) & 3) {
    pci_write32(pci_bus, pci_dev, pci_fn, pm + 4, v & ~3u);
    mdelay(10);
    say("PCI: power state D%u -> D%u", v & 3, pci_read32(pci_bus, pci_dev, pci_fn, pm + 4) & 3);
  }
  if (pcie) {                           /* (the 82574's: its link's ASPM off, an erratum) */
    v = cfg16(pcie + 0x10);
    pci_write16(pci_bus, pci_dev, pci_fn, pcie + 0x10, v & ~3u);
  }
  if (((lo >> 1) & 3) == 2) addr |= (unsigned long long)pci_read32(pci_bus, pci_dev, pci_fn, 0x14) << 32;
  if ((lo & 1) || !addr) { say("no memory BAR assigned by the firmware"); return -1; }
  cmd = cfg16(4);
  pci_write16(pci_bus, pci_dev, pci_fn, 4, (cmd | 0x6 | 0x400) & ~0x1u);   /* memory, bus master, INTx off */
  addr = pci_cpu_address((unsigned long)addr);
  if (addr != (unsigned long)addr) { say("registers at %llx: out of reach", addr); return -1; }
  regs = mynos_mapPhysical((unsigned long)addr, 32);                       /* 128 KB */
  if (!regs) { say("cannot map the registers at %llx", addr); return -1; }
  note("PCI: command %04x -> %04x, registers at %llx", cmd, cfg16(4), addr);
  return 0;
}

/* ---------------------------------------------------------------- the PHY */

/* the software flag: the PHY is the ME's too. 0, or -1 */
static int flag_take(void)
{
  int i;
  for (i = 0; i < 100 && (R32(EXTCNF_CTRL) & EXTCNF_SWFLAG); i++) mdelay(1);
  if (i < 100) {
    W32(EXTCNF_CTRL, R32(EXTCNF_CTRL) | EXTCNF_SWFLAG);
    for (i = 0; i < 1000; i++) {
      if (R32(EXTCNF_CTRL) & EXTCNF_SWFLAG) return 0;
      mdelay(1);
    }
    W32(EXTCNF_CTRL, R32(EXTCNF_CTRL) & ~EXTCNF_SWFLAG);
  }
  if (!flag_errors++) say("the software flag is not given (FWSM %08x, EXTCNF_CTRL %08x)", R32(FWSM), R32(EXTCNF_CTRL));
  return -1;
}

static void flag_give(void) { W32(EXTCNF_CTRL, R32(EXTCNF_CTRL) & ~EXTCNF_SWFLAG); }

/* one access by MDIO (the flag held): the value, or -1 */
static int mdio(int addr, int reg, uint32_t op)
{
  uint32_t v = 0;
  int i;
  W32(MDIC, op | (uint32_t)reg << 16 | (uint32_t)addr << 21);
  for (i = 0; i < 1920; i++) {
    udelay(50);
    if ((v = R32(MDIC)) & MDIC_READY) break;
  }
  if (!(v & MDIC_READY) || (v & MDIC_ERROR) || (int)(v >> 16 & 0x1F) != reg) { mdio_errors++; return -1; }
  return v & 0xFFFF;
}

/* a register of a page (the flag held). An I219's: the pages from 768 at
   address 1, page 0 at address 2; past register 15 the page chosen first,
   by address 1's register 31 */
static int phy_access(int page, int reg, uint32_t op)
{
  int addr = gen == C82574 || page >= 768 ? 1 : 2;
  if (page == 768) page = 0;
  if (gen != C82574 && reg > 15 && mdio(1, 31, MDIC_WRITE | (uint32_t)page << 5) < 0) return -1;
  return mdio(addr, reg, op);
}

static int phy_read(int page, int reg) { return phy_access(page, reg, MDIC_READ); }
static int phy_write(int page, int reg, int v) { return phy_access(page, reg, MDIC_WRITE | (v & 0xFFFF)); }

static void phy_mod(int page, int reg, int clear, int set)
{
  int v = phy_read(page, reg);
  if (v >= 0 && ((v & ~clear) | set) != v) phy_write(page, reg, (v & ~clear) | set);
}

/* a PHY there: its id, or 0 */
static uint32_t phy_id(void)
{
  int i, a, b;
  for (i = 0; i < 2; i++)
    if ((a = phy_read(0, MII_ID1)) > 0 && a != 0xFFFF && (b = phy_read(0, MII_ID2)) >= 0 && b != 0xFFFF)
      return (uint32_t)a << 16 | b;
  return 0;
}

/* whether the ME lets the PHY be reset (asked for 300 ms at most) */
static int reset_allowed(void)
{
  int i;
  for (i = 0; i < 30; i++) {
    if (R32(FWSM) & FWSM_RSPCIPHY) return 1;
    mdelay(10);
  }
  return 0;
}

/* the PHY's power toggled: it comes back on PCIe, not SMBus
   (e1000_toggle_lanphypc_pch_lpt) */
static void phy_power_toggle(void)
{
  int i;
  W32(FEXTNVM3, (R32(FEXTNVM3) & ~0x0C000000u) | 0x08000000);
  W32(CTRL, (R32(CTRL) | CTRL_LANPHYPC_OVERRIDE) & ~CTRL_LANPHYPC_VALUE);
  FLUSH();
  mdelay(1);
  W32(CTRL, R32(CTRL) & ~CTRL_LANPHYPC_OVERRIDE);
  FLUSH();
  for (i = 0; i < 20 && !(R32(CTRL_EXT) & CTRL_EXT_LPCD); i++) mdelay(5);
  mdelay(30);
}

/* a double word of the NVM, at a word's (16 bits) offset, by a read cycle
   of its window: the cycle's kind is always set to a read. 0, or -1 */
static int nvm_read32(unsigned int word, uint32_t * v)
{
  unsigned int st = R16(FLASH + HSFSTS), c;
  int i;
  if (!(st & 0x4000)) return -1;        /* (no valid descriptor) */
  for (i = 0; i < 10000 && (R16(FLASH + HSFSTS) & 0x20); i++) udelay(1);
  if (i == 10000) return -1;
  W32(FLASH + HSFSTS, 0x0007);          /* done, error, log: cleared */
  c = (R32(FLASH + HSFSTS) >> 16 & ~0x031Fu) | 3 << 8;   /* a read (0), 4 bytes, not yet gone */
  W32(FLASH + HSFSTS, c << 16);
  W32(FLASH + FADDR, (word * 2) & 0x00FFFFFC);
  W32(FLASH + HSFSTS, (c | 1) << 16);
  for (i = 0; i < 10000 && !(R16(FLASH + HSFSTS) & 1); i++) udelay(1);
  if (i == 10000 || (R16(FLASH + HSFSTS) & 2)) return -1;
  *v = R32(FLASH + FDATA0);
  return 0;
}

/* the PHY's settings that the NVM holds, after a reset of it
   (e1000_sw_lcd_config_ich8lan), if the chip leaves them to the driver */
static void phy_from_nvm(void)
{
  uint32_t ext = R32(EXTCNF_CTRL), strap = R32(STRAP), d, sig, bank_words;
  unsigned int n = R32(EXTCNF_SIZE) >> 16 & 0xFF, at = (ext >> 16 & 0xFFF) * 2, bank = 0, i;
  unsigned int freq = strap >> 12 & 3;
  int page = 0, v;
  if (!(R32(FEXTNVM) & FEXTNVM_SW_CONFIG) || !n) { note("the PHY's settings: the chip's own doing"); return; }
  if ((v = phy_read(HV_SMB_ADDR)) >= 0) {
    v = (v & ~0x7F) | (strap >> 17 & 0x7F) | 0x0280;
    if (freq--) v = (v & ~0x1100) | (freq & 1) << 8 | (freq & 2) << 11;
    phy_write(HV_SMB_ADDR, v);
  }
  phy_write(HV_LED_CONFIG, R32(LEDCTL) & 0xFFFF);
  bank_words = ((strap >> 1 & 0x1F) + 1) * 4096 / 4;     /* (half of it, in words) */
  if (nvm_read32(0x12, &sig) < 0) { note("the NVM does not read: the PHY without its settings"); return; }
  if ((sig >> 24 & 0xC0) != 0x80 && nvm_read32(bank_words + 0x12, &sig) == 0 && (sig >> 24 & 0xC0) == 0x80) bank = bank_words;
  for (i = 0; i < n; i++) {
    unsigned int reg, val;
    if (nvm_read32(bank + at + i * 2, &d) < 0) break;
    val = d & 0xFFFF;
    reg = d >> 16;
    if (reg == 0x1F) { page = val >> 5; continue; }
    phy_write(page, reg & 0x1F, val);
  }
  note("the PHY's settings: %u of %u from the NVM (bank %s)", i, n, bank ? "1" : "0");
}

/* after a reset of the PHY (e1000_get_cfg_done_ich8lan,
   e1000_post_phy_reset_ich8lan): its basic settings waited for, those of
   the NVM, no waiting for a wake-up frame, its speeds as the machine on */
static void phy_after_reset(void)
{
  int i, oem;
  mdelay(10);
  for (i = 0; i < 150 && !(R32(STATUS) & STATUS_LAN_INIT_DONE); i++) mdelay(1);
  W32(STATUS, R32(STATUS) & ~(STATUS_LAN_INIT_DONE | STATUS_PHYRA));
  mdelay(10);
  if (flag_take() < 0) return;
  phy_mod(PORT_GEN_CFG, 1 << 4, 0);
  phy_from_nvm();
  if ((oem = phy_read(HV_OEM_BITS)) >= 0) {
    oem &= ~(OEM_GBE_DIS | OEM_LPLU);
    if (R32(PHY_CTRL) & 0x40) oem |= OEM_GBE_DIS;
    if (R32(PHY_CTRL) & 0x02) oem |= OEM_LPLU;
    phy_write(HV_OEM_BITS, oem | OEM_RESTART_AN);
  }
  flag_give();
}

/* the PHY alone reset */
static void phy_reset(void)
{
  uint32_t c;
  if (!reset_allowed() || flag_take() < 0) return;
  c = R32(CTRL);
  W32(CTRL, c | CTRL_PHY_RST);
  FLUSH();
  udelay(100);
  W32(CTRL, c);
  FLUSH();
  udelay(300);
  flag_give();
  phy_after_reset();
}

/* the I219's PHY out of its low power mode, reached over PCIe, and reset
   (e1000_init_phy_workarounds_pchlan, e1000_disable_ulp_lpt_lp): its id,
   or 0 */
static uint32_t phy_wake(void)
{
  uint32_t fwsm = R32(FWSM), id;
  int i, v, me = (fwsm & FWSM_FW_VALID) != 0;
  W32(EXTCNF_CTRL, R32(EXTCNF_CTRL) | EXTCNF_GATE_PHY_CFG);
  if (me) {                             /* the ME runs: asked to leave the low power mode */
    W32(H2ME, (R32(H2ME) & ~H2ME_ULP) | H2ME_ENFORCE_SETTINGS);
    for (i = 0; i < 250 && (R32(FWSM) & FWSM_ULP_CFG_DONE); i++) mdelay(10);
    W32(H2ME, R32(H2ME) & ~H2ME_ENFORCE_SETTINGS);
    note("the ME runs (FWSM %08x): low power mode left after %d ms%s", fwsm, i * 10, i == 250 ? ": NOT left" : "");
  }
  if (flag_take() < 0) return 0;
  if (!me) phy_power_toggle();
  id = phy_id();
  if (!id) {
    note("the PHY does not answer: SMBus tried");
    W32(CTRL_EXT, R32(CTRL_EXT) | CTRL_EXT_FORCE_SMBUS);
    mdelay(50);
    id = phy_id();
  }
  if (!id && reset_allowed()) {
    note("the PHY does not answer: its power toggled");
    phy_power_toggle();
    if (!(id = phy_id())) {
      W32(CTRL_EXT, R32(CTRL_EXT) & ~CTRL_EXT_FORCE_SMBUS);
      id = phy_id();
    }
  }
  if (id && !me) {                      /* no ME: SMBus and the low power mode's settings undone by us */
    phy_mod(CV_SMB_CTRL, 1, 0);
    W32(CTRL_EXT, R32(CTRL_EXT) & ~CTRL_EXT_FORCE_SMBUS);
    phy_mod(HV_PM_CTRL, 0, 0x4000);
    if ((v = phy_read(ULP_CONFIG1)) >= 0) {
      if (v & ULP_BITS) note("low power mode's settings %04x: undone", v);
      phy_write(ULP_CONFIG1, v & ~ULP_BITS);
      phy_write(ULP_CONFIG1, (v & ~ULP_BITS) | 1);
    }
    W32(FEXTNVM7, R32(FEXTNVM7) & ~FEXTNVM7_DISABLE_SMB_PERST);
  }
  flag_give();
  if (id) {
    phy_reset();
    mdelay(50);
  }
  note("PHY id %08x%s", id, reset_allowed() ? "" : "; the ME does not let it be reset");
  return id;
}

/* what the PHY says to its partner, and the two asked to agree again
   (e1000_copper_link_setup_82577, e1000_copper_link_autoneg) */
static void phy_link_start(void)
{
  if (flag_take() < 0) return;
  phy_mod(I82577_CFG, 0, 1 << 15 | 3 << 10);
  phy_mod(I82577_CTRL2, 0x0600, 0x0400);
  phy_write(0, MII_ADV, 0x0DE1);        /* 10, 100, both duplexes, pauses */
  phy_mod(0, 9, 0x0100, 0x0200);        /* 1000, full duplex */
  phy_mod(0, MII_BMCR, 0x0C00, 0x1200);
  flag_give();
}

/* ---------------------------------------------------------------- the MAC */

/* an I219 that says its rings must be emptied before a reset
   (em_flush_desc_rings): a dummy descriptor given to the transmitter, the
   receiver's prefetched ones dropped */
static void flush_rings(void)
{
  W32(FEXTNVM11, R32(FEXTNVM11) | FEXTNVM11_DISABLE_MULR_FIX);
  if (!(cfg16(RING_STATUS) & FLUSH_REQUIRED) || !R32(TDBAL + xLEN)) return;
  say("the rings emptied before the reset (status %04x)", cfg16(RING_STATUS));
  W32(TCTL, R32(TCTL) & ~TCTL_EN);      /* (the ring ours: the firmware's memory is gone) */
  memset((void *)txd, 0, TX_RING * sizeof *txd);
  W32(TDBAL, (uint32_t)(ring_phys + RX_RING * sizeof *rxd));
  W32(TDBAL + xBAH, (unsigned long long)(ring_phys + RX_RING * sizeof *rxd) >> 32);
  W32(TDBAL + xLEN, TX_RING * sizeof *txd);
  W32(TDBAL + xH, 0);
  W32(TDBAL + xT, 0);
  W32(TCTL, R32(TCTL) | TCTL_EN);
  txd[0].addr = ring_phys + RX_RING * sizeof *rxd;
  txd[0].len = 512;
  txd[0].cmd = 0x02;
  BARRIER();
  W32(TDBAL + xT, 1);
  FLUSH();
  udelay(250);
  if (cfg16(RING_STATUS) & FLUSH_REQUIRED) {
    W32(RCTL, R32(RCTL) & ~RCTL_EN);
    FLUSH();
    udelay(150);
    W32(RXDCTL, (R32(RXDCTL) & 0xFFFFC000u) | 0x1F | 1 << 8 | 0x01000000);
    W32(RCTL, R32(RCTL) | RCTL_EN);
    FLUSH();
    udelay(150);
    W32(RCTL, R32(RCTL) & ~RCTL_EN);
  }
  if (cfg16(RING_STATUS) & FLUSH_REQUIRED) say("the rings are still not empty (status %04x)", cfg16(RING_STATUS));
}

/* the MAC reset; an I219's PHY with it, if the ME allows it */
static void chip_reset(void)
{
  int i, flag, phy = gen != C82574 && reset_allowed();
  if (gen != C82574) {
    flush_rings();
    W32(PBA, 26);                       /* (KB for what is received; the rest for what is sent) */
  }
  W32(CTRL, R32(CTRL) | CTRL_GIO_MASTER_DISABLE);
  for (i = 0; i < 80 && (R32(STATUS) & STATUS_GIO_MASTER_ENABLE); i++) mdelay(1);
  W32(IMC, 0xFFFFFFFF);
  W32(RCTL, 0);
  W32(TCTL, TCTL_PSP);
  FLUSH();
  mdelay(10);
  flag = flag_take();
  if (gen != C82574) W32(STRAP, cfg16(0));   /* (a configuration read done before the reset: a delay it needs) */
  W32(CTRL, R32(CTRL) | CTRL_RST | (phy ? CTRL_PHY_RST : 0));   /* (no read right after: it hangs the chip) */
  mdelay(20);
  if (gen != C82574) W32(STRAP, cfg16(0));
  if (flag == 0) flag_give();
  for (i = 0; i < 100 && (R32(CTRL) & CTRL_RST); i++) mdelay(1);
  if (i == 100) say("the reset does not end (CTRL %08x)", R32(CTRL));
  if (phy) phy_after_reset();
  W32(IMC, 0xFFFFFFFF);
  (void)R32(ICR);
}

static int mac_read(unsigned char * mac)
{
  uint32_t lo = R32(RAL0), hi = R32(RAH0);
  int i, z = 0;
  for (i = 0; i < 4; i++) mac[i] = lo >> (8 * i);
  mac[4] = hi; mac[5] = hi >> 8;
  for (i = 0; i < 6; i++) z |= mac[i];
  return z && !(mac[0] & 1);
}

static void hw_start(void)
{
  unsigned long long rx_ring = ring_phys, tx_ring = ring_phys + RX_RING * sizeof *rxd;
  int i;
  memset((void *)rxd, 0, RX_RING * sizeof *rxd);
  memset((void *)txd, 0, TX_RING * sizeof *txd);
  for (i = 0; i < RX_RING; i++) rxd[i].addr = rxb_phys + (unsigned long)i * BUF;
  rx_i = tx_prod = tx_cons = 0;
  BARRIER();

  if (gen != C82574) {                  /* (e1000_initialize_hw_bits_ich8lan) */
    W32(KABGTXD, R32(KABGTXD) | 0x00050000);
    W32(CTRL_EXT, R32(CTRL_EXT) | 1 << 22 | CTRL_EXT_PHYPDEN | CTRL_EXT_RO_DIS);
    W32(TARC0, R32(TARC0) | 1 << 23 | 1 << 24 | 1 << 26 | 1 << 27);
    W32(TARC1, R32(TARC1) | 1 << 24 | 1 << 26 | 1 << 28 | 1 << 30);
    W32(PBECCSTS, R32(PBECCSTS) | 0x00010000);          /* its memory's errors corrected */
    W32(CTRL, R32(CTRL) | CTRL_MEHE);
    W32(FEXTNVM11, R32(FEXTNVM11) | FEXTNVM11_DISABLE_MULR_FIX);
    W32(FEXTNVM6, R32(FEXTNVM6) & ~FEXTNVM6_K1_OFF);
    W32(FEXTNVM7, R32(FEXTNVM7) | FEXTNVM7_SIDE_CLK_UNGATE);   /* (as Linux without MSI) */
    W32(FEXTNVM9, R32(FEXTNVM9) | 0x1800);
    if (gen >= TGP) W32(FFLT_DBG, R32(FFLT_DBG) | 1 << 12);   /* (its DMA clock always: frames lost) */
    if (gen == SPT) {                   /* (the I219's specification update, 1.5.4.5) */
      W32(IOSFPC, R32(IOSFPC) | 0x00010000);
      W32(TARC0, (R32(TARC0) & ~0x30000000u) | 0x20000000);
    }
  } else
    W32(TARC0, R32(TARC0) | 1 << 26);
  W32(CTRL_EXT, R32(CTRL_EXT) | CTRL_EXT_DRV_LOAD);     /* (the ME told that a driver is here) */
  W32(RFCTL, (R32(RFCTL) & ~0x8000u) | 0xC0);   /* (plain descriptors; no NFS filters) */
  W32(RXCSUM, 0);
  W32(WUC, 0);
  W32(WUFC, 0);

  W32(RAL0, the_mac[0] | the_mac[1] << 8 | the_mac[2] << 16 | (uint32_t)the_mac[3] << 24);
  FLUSH();
  W32(RAH0, the_mac[4] | the_mac[5] << 8 | RAH_AV);
  for (i = 0; i < (gen == C82574 ? 128 : 32); i++) W32(MTA + 4 * i, 0);

  W32(CTRL, (R32(CTRL) | CTRL_SLU) & ~(CTRL_GIO_MASTER_DISABLE | CTRL_FRCSPD | CTRL_FRCDPX | CTRL_RFCE | CTRL_TFCE));

  W32(TDBAL, (uint32_t)tx_ring);
  W32(TDBAL + xBAH, tx_ring >> 32);
  W32(TDBAL + xLEN, TX_RING * sizeof *txd);
  W32(TDBAL + xH, 0);
  W32(TDBAL + xT, 0);
  /* each descriptor said done at once, 31 read ahead */
  W32(TXDCTL, (R32(TXDCTL) & ~0x003F003Fu) | 0x0101001F | 1 << 22);
  W32(TIPG, 8 | 8 << 10 | 6 << 20);
  W32(TCTL, (R32(TCTL) & ~0x003FFFF0u) | TCTL_EN | TCTL_PSP | 0x0F << 4 | 0x40 << 12);

  W32(RDTR, 0);                         /* (received: said at once) */
  W32(RADV, 0);
  W32(RDBAL, (uint32_t)rx_ring);
  W32(RDBAL + xBAH, rx_ring >> 32);
  W32(RDBAL + xLEN, RX_RING * sizeof *rxd);
  W32(RDBAL + xH, 0);
  W32(RDBAL + xT, 0);
  W32(RCTL, RCTL_EN | RCTL_MPE | RCTL_BAM | RCTL_SECRC);   /* 2 KB buffers; every multicast (mDNS, IPv6's) */
  FLUSH();
  W32(RDBAL + xT, RX_RING - 1);         /* (one kept: a full ring is not an empty one) */
}

/* the link came: the PHY's and the MAC's settings for its speed
   (e1000_check_for_copper_link_ich8lan), the partner's pauses heeded */
static void link_settings(void)
{
  int adv, lpa;
  if (flag_take() < 0) return;
  adv = phy_read(0, MII_ADV);
  lpa = phy_read(0, MII_LPA);
  link_pause = link_full && adv > 0 && lpa > 0 && (adv & lpa & 0x400);
  note("PHY: BMSR %04x, advertised %04x, partner %04x", phy_read(0, MII_BMSR) & 0xFFFF, adv & 0xFFFF, lpa & 0xFFFF);
  if (gen != C82574) {
    int slow_half = link_speed == 10 && !link_full, v;
    W32(TIPG, (R32(TIPG) & ~0x3FFu) | (slow_half ? 0xFF : link_full && link_speed != 1000 ? 0x0C : 0x08));
    if (phy_write(0, 0x10, EMI_RX_CONFIG) >= 0) phy_write(0, 0x11, slow_half ? 0 : 1);
    phy_mod(PLL_CLOCK_GATE, 0x07FF, link_speed == 1000 ? 0xFA : 0x3E8);
    if (link_speed == 1000) {
      phy_mod(HV_PM_CTRL, 0, 0x200);
      if ((v = phy_read(RX_PTR_GAP)) >= 0 && (v >> 2 & 0x3FF) < 0x18)
        phy_write(RX_PTR_GAP, (v & ~(0x3FF << 2)) | 0x18 << 2);
    } else
      phy_write(RX_PTR_GAP, 0xC023);
    phy_mod(LPI_CTRL, 0x6000, 0);       /* (Energy Efficient Ethernet off) */
    W32(FEXTNVM4, R32(FEXTNVM4) | 7);   /* (the beacon 8 us: an I217 and later lose frames) */
  }
  flag_give();
  W32(CTRL, (R32(CTRL) & ~CTRL_RFCE) | (link_pause ? CTRL_RFCE : 0));
}

static void restart(const char * why)
{
  st.resets++;
  say("%s: the chip started again (%lu); CTRL %08x, STATUS %08x, sent to %u of %u",
      why, st.resets, R32(CTRL), R32(STATUS), R32(TDBAL + xH), R32(TDBAL + xT));
  chip_reset();
  hw_start();
  if (gen != C82574) {                  /* (its PHY was reset too: the link comes again) */
    phy_link_start();
    link_up = 0;
    link_since = now_ms();
  } else if (link_up == 1) link_settings();
}

/* ---------------------------------------------------------------- the calls */

int e1k_init(unsigned char mac[6])
{
  pthread_t t;
  uint32_t id;
  int ok;

  if (find_card() < 0) return -1;
  t0 = now_ms();
  pthread_create(&t, NULL, record_thread, NULL);
  if (pci_setup() < 0) { say("stopped at PCI"); return -1; }
  if (R32(STATUS) == 0xFFFFFFFF) { say("STATUS reads ffffffff: the chip does not answer"); return -1; }
  note("as the firmware left it: CTRL %08x, STATUS %08x, CTRL_EXT %08x, FWSM %08x, rings' status %04x",
       R32(CTRL), R32(STATUS), R32(CTRL_EXT), gen != C82574 ? R32(FWSM) : 0, gen != C82574 ? cfg16(RING_STATUS) : 0);

  if ((rxd = virtio_dma(1, &ring_phys)) == NULL ||
      (rxb = virtio_dma(RX_RING * BUF / 4096, &rxb_phys)) == NULL ||
      (txb = virtio_dma(TX_RING * BUF / 4096, &txb_phys)) == NULL) {
    say("no DMA memory");
    return -1;
  }
  txd = rxd + RX_RING;

  ok = mac_read(the_mac);
  if (gen != C82574 && !phy_wake()) say("the PHY does not answer: gone on, the link may not come");
  chip_reset();
  if (!ok) ok = mac_read(the_mac);
  if (!ok) {
    unsigned int r = (unsigned int)now_ms() * 2654435761u;
    the_mac[0] = 0x02; the_mac[1] = 0x4D; the_mac[2] = r >> 24;
    the_mac[3] = r >> 16; the_mac[4] = r >> 8; the_mac[5] = r;
  }
  memcpy(mac, the_mac, 6);
  say("%s %02x:%02x:%02x:xx:xx:xx", ok ? "MAC address" : "no MAC address in the chip: a made-up one,",
      mac[0], mac[1], mac[2]);
  hw_start();
  if (gen != C82574) phy_link_start();
  if (gen == C82574 && flag_take() == 0) {
    id = phy_id();
    flag_give();
    note("PHY id %08x", id);
  }
  started = 1;
  note("started: CTRL %08x, STATUS %08x, RCTL %08x, TCTL %08x, TXDCTL %08x", R32(CTRL), R32(STATUS), R32(RCTL),
       R32(TCTL), R32(TXDCTL));
  link_since = now_ms();
  e1k_check();
  return 0;
}

int e1k_wait_link(int ms)
{
  long long end = now_ms() + ms;
  if (!started) return 0;
  while (e1k_check() != 1 && now_ms() < end) mdelay(100);
  return link_up == 1;
}

int e1k_check(void)
{
  static long long last_counts, tx_wait_since, next_summary = 60000;
  static unsigned int tx_wait_cons = ~0u;
  long long t = now_ms();
  uint32_t s;
  int up;
  if (!started) return 0;
  s = R32(STATUS);
  if (s == 0xFFFFFFFF) {                /* (the card is gone, or off the bus) */
    static int said;
    if (!said++) say("the registers read ffffffff: the card does not answer");
    return 0;
  }
  up = (s & STATUS_LU) != 0;
  if (up != link_up) {
    int was = link_up;
    link_up = up;
    link_speed = s & 0x80 ? 1000 : s & 0x40 ? 100 : 10;
    link_full = s & STATUS_FD;
    link_pause = 0;
    if (was >= 0) st.link_changes++;
    if (up) {
      link_settings();
      say("link up after %.1f s: %s", (t - link_since) / 1000.0, speed_text());
    } else if (was >= 0)
      say("link down (it was up %.0f s)", (t - link_since) / 1000.0);
    else
      note("no link yet (STATUS %08x)", s);
    link_since = t;
  }

  /* a transmission the chip does not end in 2 s, the link up */
  while (tx_cons != tx_prod && (txd[tx_cons % TX_RING].status & DONE)) tx_cons++;
  if (tx_cons != tx_prod && link_up == 1) {
    if (tx_cons != tx_wait_cons) { tx_wait_cons = tx_cons; tx_wait_since = t; }
    else if (t - tx_wait_since > 2000) {
      st.tx_stuck++;
      tx_wait_cons = ~0u;
      restart("a frame not sent in 2 s");
    }
  } else
    tx_wait_cons = ~0u;

  if (t - last_counts >= 5000) {
    last_counts = t;
    st.crc += R32(CRCERRS); st.align += R32(ALGNERRC); st.rxerr += R32(RXERRC); st.missed += R32(MPC);
    st.lenerr += R32(RLEC); st.nobuf += R32(RNBC); st.good_rx += R32(GPRC); st.good_tx += R32(GPTC);
  }
  if (t - t0 >= next_summary) {         /* (after a minute, then every quarter of an hour) */
    next_summary += next_summary < 900000 ? 900000 - 60000 : 900000;
    mynos_log("netd: e1000e: link %s; received %lu frames (%lu dropped, %lu missed), sent %lu; restarts %lu\n",
              speed_text(), st.rx, st.rx_dropped, st.missed, st.tx, st.resets);
  }
  return link_up == 1;
}

int e1k_send(const void * frame, unsigned int len)
{
  volatile struct desc * d;
  int i, tries;
  if (!started || len > NE2K_MAXFRAME) return -1;
  for (tries = 0; ; tries++) {
    while (tx_cons != tx_prod && (txd[tx_cons % TX_RING].status & DONE)) tx_cons++;
    if (tx_prod - tx_cons < TX_RING - 1) break;
    if (tries == 0) st.tx_waited++;
    if (tries == 500 || link_up != 1) { st.tx_full++; return -1; }   /* (no link: not waited for) */
    mynos_sleep(1000);
  }
  i = tx_prod % TX_RING;
  d = &txd[i];
  memcpy(txb + (unsigned long)i * BUF, frame, len);
  if (len < 60) { memset(txb + (unsigned long)i * BUF + len, 0, 60 - len); len = 60; }
  d->addr = txb_phys + (unsigned long)i * BUF;
  d->len = len;
  d->flags = TX_DATA;
  d->cmd = CMD_SEND;
  d->status = 0;
  BARRIER();
  tx_prod++;
  W32(TDBAL + xT, tx_prod % TX_RING);
  st.tx++;
  st.tx_bytes += len;
  return 0;
}

int e1k_recv(void * buf)
{
  volatile struct desc * d;
  uint32_t s;
  int n;
  if (!started) return 0;
  d = &rxd[rx_i];
  s = d->status;
  if (!(s & DONE)) return 0;
  BARRIER();
  n = d->len;                           /* (its CRC taken off by the chip) */
  if (!(s & RX_EOP) || (s & RX_ERRORS) || n <= 0 || n > NE2K_BUFSIZE) { st.rx_dropped++; n = -1; }
  else {
    memcpy(buf, rxb + (unsigned long)rx_i * BUF, n);
    st.rx++;
    st.rx_bytes += n;
  }
  d->addr = rxb_phys + (unsigned long)rx_i * BUF;
  d->status = 0;
  BARRIER();
  W32(RDBAL + xT, rx_i);                /* the chip's again, up to this one */
  rx_i = (rx_i + 1) % RX_RING;
  return n;
}

int e1k_pending(void)
{
  return started && (rxd[rx_i].status & DONE);
}

#else   /* not a PC */

int e1k_init(unsigned char mac[6]) { (void)mac; return -1; }
int e1k_wait_link(int ms) { (void)ms; return 0; }
int e1k_check(void) { return 0; }
int e1k_send(const void * frame, unsigned int len) { (void)frame; (void)len; return -1; }
int e1k_recv(void * buf) { (void)buf; return 0; }
int e1k_pending(void) { return 0; }

#endif
