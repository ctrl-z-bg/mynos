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
 * A PC's Realtek RTL8111/8168 Gigabit Ethernet (PCI 10ec:8168, 10ec:8161)
 * and its Fast Ethernet sibling RTL810x (10ec:8136), polled (mynos-nc3g:
 * the ASUS X501U's RTL8111E-VL). The same calls as the NE2000's (ne2k.h):
 * netd uses whichever card it finds.
 *
 * Written for MyNOS. The datapath is the one iPXE's realtek.c drives
 * (GPL-2.0-or-later, Michael Brown): one receive ring and one transmit
 * ring of 16-byte descriptors (an ownership bit, the end of the ring, a
 * length, a 64-bit address), the chip told of a frame to send by TPPoll,
 * a received frame its descriptor given back. The chip's versions (the
 * XID in TxConfig's bits 20-30), their register names and what the
 * RTL8168E-VL needs beyond that (Linux's r8169 calls it
 * RTL_GIGA_MAC_VER_34: its rtl_hw_start_8168e_2, rtl8168e_2_hw_phy_config,
 * rtl_rar_exgmac_set and rtl_link_chg_patch) follow Linux's r8169 driver,
 * read as documentation: the register names are kept, the code is ours.
 * OpenBSD's re(4) was not used (its licence has the advertising clause).
 *
 * What is done:
 *   - PCI: the card in D0, memory and bus mastering on, INTx off (netd
 *     polls it: a thread looks at the next receive descriptor every 1 ms
 *     while frames come, 5 ms otherwise); ASPM and CLKREQ off in the
 *     PCIe link (r8169 turns L1 off: chips that stop); the first memory
 *     BAR mapped;
 *   - the chip stopped and reset; the MAC address its registers have
 *     after the reset (loaded from its EEPROM or eFuse), written back;
 *   - the PHY: r8169's settings for the RTL8168E-VL (pages 3, 5, 7 of its
 *     registers; not the firmware patch rtl8168e-3.fw, which MyNOS does
 *     not ship), reset, 10/100/1000 and pause advertised, autonegotiation
 *     restarted. Not waited for: the link comes in about 3 s;
 *   - the MAC started as r8169's rtl_hw_start does for that chip; for the
 *     others a generic start (iPXE's): untested, said so in the log;
 *   - every half second (rtl_check, netd's main loop): the link from
 *     PHYstatus, its speed given to the chip (rtl_link_chg_patch), the
 *     interrupt status read and acknowledged (counted), a transmission
 *     that does not end in 2 s: the chip stopped and started again.
 *
 * What one boot says, in netd's log (a few lines) and, line by line,
 * in /var/hwinfo/<processor>/rtl8168.txt (written again as the counters
 * change): the PCI device, the chip's XID and name, the PHY's id and
 * registers, every link change with its speed and duplex, the frames,
 * bytes and errors both ways, the chip's own tally counters. The MAC
 * address only as its first three bytes (the maker's).
 */

#include <stdio.h>
#include <stdarg.h>
#include <string.h>
#include <stdint.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include "rtl8168.h"
#include "ne2k.h"

#if defined(__x86_64__) || defined(__i386__)

#include <mynos_virtio.h>

/* ---------------------------------------------------------------- registers */

#define MAC0            0x00    /* the MAC address (IDR0-5) */
#define MAC4            0x04
#define MAR0            0x08    /* the multicast filter (8 bytes) */
#define CounterAddrLow  0x10    /* the tally counters' dump */
#define CounterAddrHigh 0x14
#define  CounterDump    0x08
#define TxDescStartAddrLow  0x20
#define TxDescStartAddrHigh 0x24
#define ChipCmd         0x37
#define  StopReq        0x80
#define  CmdReset       0x10
#define  CmdRxEnb       0x08
#define  CmdTxEnb       0x04
#define TxPoll          0x38
#define  NPQ            0x40
#define IntrMask        0x3C
#define IntrStatus      0x3E
#define  SYSErr         0x8000
#define  PCSTimeout     0x4000
#define  SWInt          0x0100
#define  TxDescUnavail  0x0080
#define  RxFIFOOver     0x0040
#define  LinkChg        0x0020
#define  RxOverflow     0x0010  /* (no free receive descriptor) */
#define  TxErr          0x0008
#define  TxOK           0x0004
#define  RxErr          0x0002
#define  RxOK           0x0001
#define TxConfig        0x40
#define  TXCFG_AUTO_FIFO (1u << 7)
#define  TXCFG_EMPTY    (1u << 11)
#define RxConfig        0x44
#define  RX128_INT_EN   (1u << 15)
#define  RX_MULTI_EN    (1u << 14)
#define  RX_FIFO_THRESH (7u << 13)
#define  RX_EARLY_OFF   (1u << 11)
#define  RX_DMA_BURST   (7u << 8)
#define  AcceptErr      0x20
#define  AcceptRunt     0x10
#define  AcceptBroadcast 0x08
#define  AcceptMulticast 0x04
#define  AcceptMyPhys   0x02
#define  AcceptAllPhys  0x01
#define Cfg9346         0x50
#define  Cfg9346_Lock   0x00
#define  Cfg9346_Unlock 0xC0
#define Config1         0x52
#define Config2         0x53
#define  ClkReqEn       0x80
#define Config3         0x54
#define Config4         0x55
#define Config5         0x56
#define  Spi_en         0x08
#define  ASPM_en        0x01
#define PHYAR           0x60
#define CSIDR           0x64
#define CSIAR           0x68
#define  CSIAR_FLAG     0x80000000u
#define  CSIAR_BYTE_ENABLE 0x0000F000u
#define PHYstatus       0x6C
#define  TBI_Enable     0x80
#define  TxFlowCtrl     0x40
#define  RxFlowCtrl     0x20
#define  _1000bpsF      0x10
#define  _100bps        0x08
#define  _10bps         0x04
#define  LinkStatus     0x02
#define  FullDup        0x01
#define ERIDR           0x70
#define ERIAR           0x74
#define  ERIAR_FLAG     0x80000000u
#define  ERIAR_MASK_0001 (0x1u << 12)
#define  ERIAR_MASK_0011 (0x3u << 12)
#define  ERIAR_MASK_1111 (0xFu << 12)
#define EPHYAR          0x80
#define  EPHYAR_FLAG    0x80000000u
#define OCPDR           0xB0    /* the MAC's OCP registers (8168G on) */
#define GPHY_OCP        0xB8    /* the PHY's (8168G on) */
#define  OCPAR_FLAG     0x80000000u
#define DLLPR           0xD0
#define  PFM_EN         (1 << 6)
#define MCU             0xD3
#define  NOW_IS_OOB     (1 << 7)
#define RxMaxSize       0xDA
#define CPlusCmd        0xE0
#define  CPCMD_KEEP     0x2003  /* Normal_mode and INTT: what r8169 keeps */
#define IntrMitigate    0xE2
#define RxDescAddrLow   0xE4
#define RxDescAddrHigh  0xE8
#define MaxTxPacketSize 0xEC
#define  EarlySize      0x27
#define  TxPacketMax    (8064 >> 7)
#define MISC            0xF0    /* (8168E on) */
#define  TXPLA_RST      (1u << 29)
#define  PWM_EN         (1u << 22)
#define  RXDV_GATED_EN  (1u << 19)

/* descriptors */
#define DescOwn         (1u << 31)
#define RingEnd         (1u << 30)
#define FirstFrag       (1u << 29)
#define LastFrag        (1u << 28)
#define RxRWT           (1u << 22)
#define RxRES           (1u << 21)
#define RxRUNT          (1u << 20)
#define RxCRC           (1u << 19)

/* the PHY's standard registers */
#define MII_BMCR        0x00
#define  BMCR_RESET     0x8000
#define  BMCR_ANENABLE  0x1000
#define  BMCR_PDOWN     0x0800
#define  BMCR_ANRESTART 0x0200
#define MII_BMSR        0x01
#define MII_PHYSID1     0x02
#define MII_PHYSID2     0x03
#define MII_ADVERTISE   0x04
#define MII_LPA         0x05
#define MII_CTRL1000    0x09
#define MII_STAT1000    0x0A

/* ---------------------------------------------------------------- the card */

#define RX_RING  128
#define TX_RING  64
#define BUF      2048                   /* a frame's buffer (the descriptor's size) */

struct desc { volatile uint32_t opts1, opts2; volatile uint64_t addr; };

static int pci_bus, pci_dev, pci_fn, pci_id;
static int ver;                         /* r8169's RTL_GIGA_MAC_VER_*, 0 unknown */
static const char * chip_name = "?";
static int gigabit;
static int ocp_phy;                     /* the PHY through GPHY_OCP (8168G on) */
static struct desc * rxd, * txd;        /* the rings (one page) */
static unsigned char * tally;           /* the tally counters (64 bytes in it) */
static unsigned long ring_phys;
static unsigned char * rxb, * txb;
static unsigned long rxb_phys, txb_phys;
static int rx_i, tx_prod, tx_cons;      /* tx_*: counts, the ring's index modulo */
static unsigned char the_mac[6];
static int started;                     /* rtl_init succeeded */

/* what one boot says (the record) */
static struct {
  unsigned long rx, rx_bytes, tx, tx_bytes;
  unsigned long rx_dropped, rx_crc, rx_runt, rx_long, rx_split, rx_other;
  unsigned long tx_full, tx_waited, tx_stuck, resets;
  unsigned long isr_rdu, isr_fifo, isr_rxerr, isr_txerr, isr_syserr, isr_desc, isr_link;
  unsigned long link_changes;
} st;
static int link_up = -1, link_speed, link_full, link_flow;
static long long link_since;            /* ms, the last change */
static long long t0;                    /* ms, rtl_init's start */

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}

/* a short wait: the chip's register read again (a PCIe read takes half
   a microsecond or more; the clock counts milliseconds) */
static volatile unsigned char * regs;
static void udelay(long us)
{
  long i;
  for (i = 0; i < 2 * us; i++) (void)*(volatile uint8_t *)(regs + 0x37);
}

static void mdelay(long ms) { mynos_sleep(ms * 1000); }

#define R8(r)      (*(volatile uint8_t *)(regs + (r)))
#define R16(r)     (*(volatile uint16_t *)(regs + (r)))
#define R32(r)     (*(volatile uint32_t *)(regs + (r)))
#define W8(r, v)   (R8(r) = (uint8_t)(v))
#define W16(r, v)  (R16(r) = (uint16_t)(v))
#define W32(r, v)  (R32(r) = (uint32_t)(v))
#define BARRIER()  __sync_synchronize()

/* ---------------------------------------------------------------- the record */

#define REC_MAX 24576
static char rec[REC_MAX];
static int rec_len, rec_gen;
static pthread_mutex_t rec_lock = PTHREAD_MUTEX_INITIALIZER;

static void rec_line(int to_log, const char * fmt, va_list ap)
{
  char line[300];
  int n;
  vsnprintf(line, sizeof line, fmt, ap);
  n = (int)strlen(line);
  while (n > 0 && line[n - 1] == '\n') line[--n] = 0;
  if (to_log) mynos_log("netd: rtl8168: %s\n", line);
  pthread_mutex_lock(&rec_lock);
  if (rec_len + n + 16 < REC_MAX)
    rec_len += snprintf(rec + rec_len, REC_MAX - rec_len, "%6.1f %s\n",
                        t0 ? (now_ms() - t0) / 1000.0 : 0.0, line);
  rec_gen++;
  pthread_mutex_unlock(&rec_lock);
}

/* a line for the log and the record */
static void say(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  rec_line(1, fmt, ap);
  va_end(ap);
}

/* a line for the record only */
static void note(const char * fmt, ...)
{
  va_list ap;
  va_start(ap, fmt);
  rec_line(0, fmt, ap);
  va_end(ap);
}

static const char * speed_text(void)
{
  static char s[64];
  if (link_up <= 0) return "down";
  snprintf(s, sizeof s, "%d Mb/s %s duplex%s%s", link_speed, link_full ? "full" : "half",
           link_flow & RxFlowCtrl ? ", rx pause" : "", link_flow & TxFlowCtrl ? ", tx pause" : "");
  return s;
}

/* the counters, as text (the record's last lines) */
static int counters_text(char * out, int max)
{
  const unsigned char * t = tally;
  unsigned long long tx_ok = 0, rx_ok = 0, tx_err = 0;
  unsigned int rx_err = 0, missed = 0, align = 0, col1 = 0, colm = 0, abort_ = 0, under = 0;
  int n;
  if (t) {
    memcpy(&tx_ok, t + 0, 8); memcpy(&rx_ok, t + 8, 8); memcpy(&tx_err, t + 16, 8);
    memcpy(&rx_err, t + 24, 4);
    missed = t[28] | t[29] << 8; align = t[30] | t[31] << 8;
    memcpy(&col1, t + 32, 4); memcpy(&colm, t + 36, 4);
    abort_ = t[60] | t[61] << 8; under = t[62] | t[63] << 8;
  }
  n = snprintf(out, max,
      "link: %s (%lu changes)\n"
      "received: %lu frames, %lu bytes; dropped %lu (CRC %lu, runt %lu, too long %lu, in pieces %lu, other %lu)\n"
      "sent: %lu frames, %lu bytes; ring full %lu (waited for %lu), stuck %lu; chip started again %lu times\n"
      "status seen: no receive descriptor %lu, FIFO overflow %lu, receive error %lu, transmit error %lu, "
      "system (PCI) error %lu, no transmit descriptor %lu, link change %lu\n"
      "chip's tally: tx ok %llu, rx ok %llu, tx errors %llu, rx errors %u, rx missed %u, alignment %u, "
      "one collision %u, more collisions %u, tx aborted %u, tx underrun %u\n",
      speed_text(), st.link_changes,
      st.rx, st.rx_bytes, st.rx_dropped, st.rx_crc, st.rx_runt, st.rx_long, st.rx_split, st.rx_other,
      st.tx, st.tx_bytes, st.tx_full, st.tx_waited, st.tx_stuck, st.resets,
      st.isr_rdu, st.isr_fifo, st.isr_rxerr, st.isr_txerr, st.isr_syserr, st.isr_desc, st.isr_link,
      tx_ok, rx_ok, tx_err, rx_err, missed, align, col1, colm, abort_, under);
  return n < max ? n : max - 1;
}

/* the record written to /var/hwinfo (there only on a stick that asks for
   it), again while something changes: every 2 s in the first minute,
   then every 30 s. Its own thread: the file system may come after netd */
static void * record_thread(void * arg)
{
  static char text[REC_MAX + 2048];
  char dir[200], path[260], prev[1024] = "";
  int gen = -1;
  long long last = 0;
  (void)arg;
  for (;;) {
    char now[1024];
    long long t = now_ms();
    int n;
    counters_text(now, sizeof now);
    if (mynos_hwinfoDir(dir, sizeof dir) == 0 && (gen != rec_gen || strcmp(now, prev)) &&
        (t - t0 < 60000 || t - last >= 30000)) {
      FILE * f;
      pthread_mutex_lock(&rec_lock);
      gen = rec_gen;
      memcpy(text, rec, rec_len);
      n = rec_len;
      pthread_mutex_unlock(&rec_lock);
      n += snprintf(text + n, sizeof text - n, "--- at %.0f s:\n%s", (t - t0) / 1000.0, now);
      snprintf(path, sizeof path, "%s/rtl8168.txt", dir);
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
  if (!(cfg16(6) & 0x10)) return 0;               /* (no capabilities) */
  for (p = cfg8(0x34) & 0xFC; p && n < 48; p = cfg8(p + 1) & 0xFC, n++)
    if ((int)cfg8(p) == id) return p;
  return 0;
}

static int find_card(void)
{
  int bus, dev, fn;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if ((id & 0xFFFF) == 0x10EC &&
            ((id >> 16) == 0x8168 || (id >> 16) == 0x8161 || (id >> 16) == 0x8136)) {
          pci_bus = bus; pci_dev = dev; pci_fn = fn; pci_id = id >> 16;
          return 0;
        }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* (one function) */
      }
  return -1;
}

/* the card in D0, its link without ASPM nor CLKREQ, memory and bus
   mastering on, INTx off; its first memory BAR mapped. 0, or -1 */
static int pci_setup(void)
{
  unsigned int cmd, v, sub = pci_read32(pci_bus, pci_dev, pci_fn, 0x2C);
  int pm = pci_cap(0x01), pcie = pci_cap(0x10), b;
  unsigned long long addr = 0;

  say("PCI %02x:%02x.%d: %04x:%04x rev %02x, subsystem %04x:%04x", pci_bus, pci_dev, pci_fn,
      0x10EC, pci_id, cfg8(8), sub & 0xFFFF, sub >> 16);
  if (pm && (v = pci_read32(pci_bus, pci_dev, pci_fn, pm + 4)) & 3) {
    pci_write32(pci_bus, pci_dev, pci_fn, pm + 4, v & ~3u);   /* (to D0: 10 ms to wake) */
    mdelay(10);
    say("PCI: power state D%u -> D%u", v & 3, pci_read32(pci_bus, pci_dev, pci_fn, pm + 4) & 3);
  }
  if (pcie) {
    /* Link Control: ASPM L0s and L1 (bits 0-1) and CLKREQ (bit 8) off */
    unsigned int lc = cfg16(pcie + 0x10);
    pci_write16(pci_bus, pci_dev, pci_fn, pcie + 0x10, lc & ~0x103u);
    note("PCIe: link control %04x -> %04x, link status %04x", lc, cfg16(pcie + 0x10), cfg16(pcie + 0x12));
  }
  for (b = 0; b < 6; b++) {                         /* the first memory BAR (BAR2 on an 8168) */
    unsigned int lo = pci_read32(pci_bus, pci_dev, pci_fn, 0x10 + 4 * b);
    if (lo & 1) continue;                           /* (I/O) */
    if (((lo >> 1) & 3) == 2) {
      addr = (unsigned long long)pci_read32(pci_bus, pci_dev, pci_fn, 0x14 + 4 * b) << 32 | (lo & ~0xFu);
      if (addr) break;
      b++;
    } else if ((addr = lo & ~0xFu) != 0)
      break;
  }
  if (b >= 6 || !addr) { say("no memory BAR assigned by the firmware"); return -1; }
  cmd = cfg16(4);
  pci_write16(pci_bus, pci_dev, pci_fn, 4, (cmd | 0x6 | 0x400) & ~0x1u);   /* memory, bus master, INTx off */
  addr = pci_cpu_address((unsigned long)addr);
  if (addr != (unsigned long)addr) { say("registers at %llx: out of reach", addr); return -1; }
  regs = mynos_mapPhysical((unsigned long)addr & ~0xFFFul, 1);
  if (!regs) { say("cannot map the registers at %llx", addr); return -1; }
  regs += addr & 0xFFF;
  note("PCI: command %04x -> %04x, BAR%d at %llx", cmd, cfg16(4), b, addr);
  return 0;
}

/* ---------------------------------------------------------------- the chip's versions */

/* r8169's table (rtl_chip_infos): the XID masked, its version, its name.
   Only the 8168 and 810x; the 8125 and later have other device ids */
static const struct { unsigned int mask, val; int ver; const char * name; } chips[] = {
  { 0x7cf, 0x54b, 52, "RTL8168fp/RTL8117" }, { 0x7cf, 0x54a, 52, "RTL8168fp/RTL8117" },
  { 0x7cf, 0x502, 51, "RTL8168ep/8111ep" },
  { 0x7cf, 0x541, 46, "RTL8168h/8111h" }, { 0x7cf, 0x6c0, 46, "RTL8168M" },
  { 0x7cf, 0x5c8, 44, "RTL8411b" }, { 0x7cf, 0x509, 42, "RTL8168gu/8111gu" },
  { 0x7cf, 0x4c0, 40, "RTL8168g/8111g" },
  { 0x7c8, 0x488, 38, "RTL8411" }, { 0x7cf, 0x481, 36, "RTL8168f/8111f" },
  { 0x7cf, 0x480, 35, "RTL8168f/8111f" },
  { 0x7c8, 0x2c8, 34, "RTL8168evl/8111evl" }, { 0x7cf, 0x2c1, 32, "RTL8168e/8111e" },
  { 0x7c8, 0x2c0, 33, "RTL8168e/8111e" },
  { 0x7cf, 0x281, 25, "RTL8168d/8111d" }, { 0x7c8, 0x280, 26, "RTL8168d/8111d" },
  { 0x7cf, 0x28a, 28, "RTL8168dp/8111dp" }, { 0x7cf, 0x28b, 31, "RTL8168dp/8111dp" },
  { 0x7cf, 0x3c9, 23, "RTL8168cp/8111cp" }, { 0x7cf, 0x3c8, 18, "RTL8168cp/8111cp" },
  { 0x7c8, 0x3c8, 24, "RTL8168cp/8111cp" }, { 0x7cf, 0x3c0, 19, "RTL8168c/8111c" },
  { 0x7cf, 0x3c2, 20, "RTL8168c/8111c" }, { 0x7cf, 0x3c3, 21, "RTL8168c/8111c" },
  { 0x7c8, 0x3c0, 22, "RTL8168c/8111c" },
  { 0x7c8, 0x380, 17, "RTL8168b/8111b" },
  { 0x7c8, 0x448, 39, "RTL8106e" }, { 0x7c8, 0x440, 37, "RTL8402" },
  { 0x7cf, 0x409, 29, "RTL8105e" }, { 0x7c8, 0x408, 30, "RTL8105e" },
  { 0x7cf, 0x349, 8, "RTL8102e" }, { 0x7cf, 0x249, 8, "RTL8102e" },
  { 0x7cf, 0x348, 7, "RTL8102e" }, { 0x7cf, 0x248, 7, "RTL8102e" },
  { 0x7cf, 0x240, 14, "RTL8401" },
  { 0x7c8, 0x348, 9, "RTL8102e/RTL8103e" }, { 0x7c8, 0x248, 9, "RTL8102e/RTL8103e" },
  { 0x7c8, 0x340, 10, "RTL8101e/RTL8100e" },
};

/* the 8168E-VL and later 8168s (r8169's rtl_is_8168evl_up) */
static int evl_up(void) { return ver >= 34 && ver != 39 && ver <= 52; }

/* ---------------------------------------------------------------- indirect registers */

static int wait_flag(int reg, uint32_t flag, int high, int tries, int us)
{
  int i;
  for (i = 0; i < tries; i++) {
    if (!!(R32(reg) & flag) == high) return 0;
    udelay(us);
  }
  return -1;
}

static int wait8(int reg, unsigned int bit, int high, int tries, int us)
{
  int i;
  for (i = 0; i < tries; i++) {
    if (!!(R8(reg) & bit) == high) return 0;
    udelay(us);
  }
  return -1;
}

static int eri_errors;

/* the chip's extended registers (ERI, its "exgmac" space) */
static void eri_write(int addr, uint32_t mask, uint32_t val)
{
  W32(ERIDR, val);
  W32(ERIAR, ERIAR_FLAG | mask | addr);
  if (wait_flag(ERIAR, ERIAR_FLAG, 0, 100, 100) < 0) eri_errors++;
}

static uint32_t eri_read(int addr)
{
  W32(ERIAR, ERIAR_MASK_1111 | addr);
  if (wait_flag(ERIAR, ERIAR_FLAG, 1, 100, 100) < 0) { eri_errors++; return ~0u; }
  return R32(ERIDR);
}

static void eri_mod(int addr, uint32_t clear, uint32_t set)
{
  eri_write(addr, ERIAR_MASK_1111, (eri_read(addr) & ~clear) | set);
}

/* the PCIe PHY's (EPHY) */
static uint16_t ephy_read(int reg)
{
  W32(EPHYAR, (reg & 0x1F) << 16);
  if (wait_flag(EPHYAR, EPHYAR_FLAG, 1, 100, 10) < 0) { eri_errors++; return 0xFFFF; }
  return R32(EPHYAR) & 0xFFFF;
}

static void ephy_write(int reg, uint16_t v)
{
  W32(EPHYAR, EPHYAR_FLAG | (reg & 0x1F) << 16 | v);
  if (wait_flag(EPHYAR, EPHYAR_FLAG, 0, 100, 10) < 0) eri_errors++;
  udelay(10);
}

/* the PCI configuration through the chip (CSI): for what is past the
   256 bytes port I/O reaches */
static uint32_t csi_read(int addr)
{
  W32(CSIAR, (addr & 0xFFF) | pci_fn << 16 | CSIAR_BYTE_ENABLE);
  if (wait_flag(CSIAR, CSIAR_FLAG, 1, 100, 10) < 0) { eri_errors++; return ~0u; }
  return R32(CSIDR);
}

static void csi_write(int addr, uint32_t v)
{
  W32(CSIDR, v);
  W32(CSIAR, CSIAR_FLAG | (addr & 0xFFF) | pci_fn << 16 | CSIAR_BYTE_ENABLE);
  if (wait_flag(CSIAR, CSIAR_FLAG, 0, 100, 10) < 0) eri_errors++;
}

/* the MAC's OCP registers (8168G on) */
static uint16_t mac_ocp_read(uint32_t reg) { W32(OCPDR, reg << 15); return R32(OCPDR) & 0xFFFF; }
static void mac_ocp_write(uint32_t reg, uint16_t v) { W32(OCPDR, OCPAR_FLAG | reg << 15 | v); }

/* ---------------------------------------------------------------- the PHY */

static int mdio_errors;
static int ocp_base = 0xA400;           /* (OCP: the page selected) */

static int phy_read(int reg)
{
  int v;
  if (ocp_phy) {
    if (reg == 0x1F) return ocp_base == 0xA400 ? 0 : ocp_base >> 4;
    if (ocp_base != 0xA400) reg -= 0x10;
    W32(GPHY_OCP, (uint32_t)(ocp_base + reg * 2) << 15);
    if (wait_flag(GPHY_OCP, OCPAR_FLAG, 1, 100, 10) < 0) { mdio_errors++; return -1; }
    return R32(GPHY_OCP) & 0xFFFF;
  }
  W32(PHYAR, (reg & 0x1F) << 16);
  v = wait_flag(PHYAR, 0x80000000u, 1, 100, 20) < 0 ? -1 : (int)(R32(PHYAR) & 0xFFFF);
  udelay(20);                           /* (20 us before the next command) */
  if (v < 0) mdio_errors++;
  return v;
}

static void phy_write(int reg, int v)
{
  if (ocp_phy) {
    if (reg == 0x1F) { ocp_base = v ? v << 4 : 0xA400; return; }
    if (ocp_base != 0xA400) reg -= 0x10;
    W32(GPHY_OCP, OCPAR_FLAG | (uint32_t)(ocp_base + reg * 2) << 15 | (v & 0xFFFF));
    if (wait_flag(GPHY_OCP, OCPAR_FLAG, 0, 100, 10) < 0) mdio_errors++;
    return;
  }
  W32(PHYAR, 0x80000000u | (reg & 0x1F) << 16 | (v & 0xFFFF));
  if (wait_flag(PHYAR, 0x80000000u, 0, 100, 20) < 0) mdio_errors++;
  udelay(20);
}

static void phy_mod(int reg, int clear, int set)
{
  int v = phy_read(reg);
  if (v >= 0) phy_write(reg, (v & ~clear) | set);
}

static void phy_page(int p) { phy_write(0x1F, p); }

/* a register of page [page]: written, or changed (r8169's
   phy_write_paged, phy_modify_paged) */
static void paged_write(int page, int reg, int v) { phy_page(page); phy_write(reg, v); phy_page(0); }
static void paged_mod(int page, int reg, int clear, int set) { phy_page(page); phy_mod(reg, clear, set); phy_page(0); }

/* an extension page's register (page 7, register 0x1e: r8168d_modify_extpage) */
static void ext_mod(int ext, int reg, int clear, int set)
{
  phy_page(0x0007);
  phy_write(0x1E, ext);
  phy_mod(reg, clear, set);
  phy_page(0);
}

/* a parameter (page 5, register 5 its number, 6 its value: r8168d_phy_param) */
static void param_mod(int parm, int clear, int set)
{
  phy_page(0x0005);
  phy_write(0x05, parm);
  phy_mod(0x06, clear, set);
  phy_page(0);
}

/* r8169's rtl8168e_2_hw_phy_config (but the firmware patch) */
static void phy_config_8168e_2(void)
{
  ext_mod(0x00AC, 0x18, 0xFFFF, 0x0006);        /* delay cap */
  paged_write(0x0003, 0x09, 0xA20F);            /* channel estimation */
  param_mod(0x8B5B, 0xFFFF, 0x9222);            /* green settings */
  param_mod(0x8B6D, 0xFFFF, 0x8000);
  param_mod(0x8B76, 0xFFFF, 0x8000);
  phy_page(0x0005);                             /* 4-corner performance */
  phy_write(0x05, 0x8B80);
  phy_mod(0x17, 0, 0x0006);
  phy_page(0);
  ext_mod(0x002D, 0x18, 0, 0x0010);             /* auto speed down */
  phy_mod(0x14, 0, 1 << 15);
  param_mod(0x8B86, 0, 0x0001);                 /* 10M EEE waveform */
  param_mod(0x8B85, 0, 0x4000);                 /* 2-pair detection */
  ext_mod(0x0020, 0x15, 0, 1 << 8);             /* EEE (rtl8168f_config_eee_phy) */
  param_mod(0x8B85, 0, 1 << 13);
  phy_page(0x0003);                             /* green feature */
  phy_mod(0x19, 0, 1 << 0);
  phy_mod(0x10, 0, 1 << 10);
  phy_page(0);
  paged_mod(0x0005, 0x01, 0, 1 << 8);
}

/* the PHY: its settings, a reset, what it offers, autonegotiation */
static void phy_start(void)
{
  int id1, id2, i, bmcr = 0;
  phy_page(0);
  id1 = phy_read(MII_PHYSID1);
  id2 = phy_read(MII_PHYSID2);
  say("PHY id %04x:%04x (rev %d), BMCR %04x, BMSR %04x", id1 & 0xFFFF, id2 & 0xFFFF, id2 & 0xF,
      phy_read(MII_BMCR) & 0xFFFF, phy_read(MII_BMSR) & 0xFFFF);
  phy_mod(MII_BMCR, BMCR_PDOWN, 0);             /* (powered: phy_resume) */
  if (ver == 34) {
    phy_config_8168e_2();
    note("PHY: the RTL8168E-VL's settings (r8169's), without the firmware patch rtl8168e-3.fw");
  }
  phy_write(MII_BMCR, BMCR_RESET | BMCR_ANENABLE);
  for (i = 0; i < 50; i++) {                    /* (500 ms at most) */
    mdelay(10);
    if (!((bmcr = phy_read(MII_BMCR)) & BMCR_RESET)) break;
  }
  if (bmcr & BMCR_RESET) say("PHY: still in reset after 500 ms (BMCR %04x)", bmcr & 0xFFFF);
  /* 10 and 100 half and full, pause both ways (as phylib's r8169 asks); 1000 */
  phy_mod(MII_ADVERTISE, 0x0DE0, 0x0DE0);
  if (gigabit) phy_mod(MII_CTRL1000, 0x0300, 0x0300);
  phy_mod(MII_BMCR, BMCR_PDOWN, BMCR_ANENABLE | BMCR_ANRESTART);
  note("PHY: advertising %04x, 1000BASE-T %04x, BMCR %04x; mdio errors %d",
       phy_read(MII_ADVERTISE) & 0xFFFF, gigabit ? phy_read(MII_CTRL1000) & 0xFFFF : 0,
       phy_read(MII_BMCR) & 0xFFFF, mdio_errors);
}

/* ---------------------------------------------------------------- the MAC */

static void unlock_config(void) { W8(Cfg9346, Cfg9346_Unlock); }
static void lock_config(void) { W8(Cfg9346, Cfg9346_Lock); }

/* r8169's rtl_init_rxcfg: the receiver's DMA and FIFO, by version */
static uint32_t rxcfg_base(void)
{
  if (ver <= 6 || (ver >= 10 && ver <= 17)) return RX_FIFO_THRESH | RX_DMA_BURST;
  if ((ver >= 18 && ver <= 24) || (ver >= 34 && ver <= 36) || ver == 38)
    return RX128_INT_EN | RX_MULTI_EN | RX_DMA_BURST;
  if (ver >= 40 && ver <= 52) return RX128_INT_EN | RX_MULTI_EN | RX_DMA_BURST | RX_EARLY_OFF;
  return RX128_INT_EN | RX_DMA_BURST;
}

/* the chip's DMA stopped, then a reset (r8169's rtl8169_cleanup) */
static void chip_reset(void)
{
  W16(IntrMask, 0);
  W16(IntrStatus, 0xFFFF);
  if (ver >= 34 && ver <= 38) {
    W8(ChipCmd, R8(ChipCmd) | StopReq);
    if (wait_flag(TxConfig, TXCFG_EMPTY, 1, 666, 100) < 0) note("reset: the transmit FIFO did not empty");
  } else if (ver >= 40) {
    W32(MISC, R32(MISC) | RXDV_GATED_EN);
    mdelay(2);
  } else {
    W8(ChipCmd, R8(ChipCmd) | StopReq);
    udelay(100);
  }
  W8(ChipCmd, CmdReset);
  if (wait8(ChipCmd, CmdReset, 0, 100, 100) < 0) say("reset: the chip did not come out of it");
  /* (RXDV may stay gated after a warm boot from another system: iPXE) */
  if (ver >= 32) W32(MISC, R32(MISC) & ~RXDV_GATED_EN);
}

static void set_mac(const unsigned char * a)
{
  unlock_config();
  W32(MAC4, a[4] | a[5] << 8);
  (void)R8(ChipCmd);
  W32(MAC0, a[0] | a[1] << 8 | a[2] << 16 | (uint32_t)a[3] << 24);
  (void)R8(ChipCmd);
  if (ver == 34) {                              /* (rtl_rar_exgmac_set) */
    eri_write(0xE0, ERIAR_MASK_1111, a[0] | a[1] << 8 | a[2] << 16 | (uint32_t)a[3] << 24);
    eri_write(0xE4, ERIAR_MASK_1111, a[4] | a[5] << 8);
    eri_write(0xF0, ERIAR_MASK_1111, (uint32_t)(a[0] | a[1] << 8) << 16);
    eri_write(0xF4, ERIAR_MASK_1111, a[2] | a[3] << 8 | a[4] << 16 | (uint32_t)a[5] << 24);
  }
  lock_config();
}

static int mac_valid(const unsigned char * a)
{
  return !(a[0] & 1) && (a[0] | a[1] | a[2] | a[3] | a[4] | a[5]) != 0;
}

/* the RTL8168E-VL's own start (r8169's rtl_hw_start_8168e_2) */
static void start_8168e_2(void)
{
  static const struct { int reg; uint16_t clear, set; } ephy[] = {
    { 0x09, 0x0000, 0x0080 }, { 0x19, 0x0000, 0x0224 },
    { 0x00, 0x0000, 0x0004 }, { 0x0C, 0x3DF0, 0x0200 },
  };
  unsigned int i;
  uint32_t v = csi_read(0x070C);                /* ASPM entry latency: L0s 7 us, L1 16 us */
  if (v != ~0u) csi_write(0x070C, (v & 0x00FFFFFF) | 0x27u << 24);
  for (i = 0; i < sizeof ephy / sizeof ephy[0]; i++) {
    uint16_t w = ephy_read(ephy[i].reg);
    ephy_write(ephy[i].reg, (w & ~ephy[i].clear) | ephy[i].set);
    note("EPHY %02x: %04x -> %04x", ephy[i].reg, w, ephy_read(ephy[i].reg));
  }
  eri_write(0xC0, ERIAR_MASK_0011, 0x0000);
  eri_write(0xB8, ERIAR_MASK_1111, 0x0000);
  eri_write(0xC8, ERIAR_MASK_1111, 0x10u << 16 | 0x02);    /* the FIFO's sizes */
  eri_write(0xE8, ERIAR_MASK_1111, 0x10u << 16 | 0x06);
  eri_mod(0x1D0, 0, 1u << 1);
  eri_mod(0xDC, 1u << 0, 0);                    /* the packet filter reset */
  eri_mod(0xDC, 0, 1u << 0);
  eri_mod(0x1B0, 0, 1u << 4);
  eri_write(0xCC, ERIAR_MASK_1111, 0x00000050);
  eri_write(0xD0, ERIAR_MASK_1111, 0x07FF0060);
  W8(MCU, R8(MCU) & ~NOW_IS_OOB);
  W8(DLLPR, R8(DLLPR) | PFM_EN);
  W32(MISC, R32(MISC) | PWM_EN);
  W8(Config5, R8(Config5) & ~Spi_en);
}

/* the rings, all descriptors the chip's (receive) or ours (transmit) */
static void rings_init(void)
{
  int i;
  memset((void *)rxd, 0, RX_RING * sizeof *rxd);
  memset((void *)txd, 0, TX_RING * sizeof *txd);
  for (i = 0; i < RX_RING; i++) {
    rxd[i].addr = rxb_phys + (unsigned long)i * BUF;
    rxd[i].opts1 = DescOwn | (i == RX_RING - 1 ? RingEnd : 0) | BUF;
  }
  rx_i = tx_prod = tx_cons = 0;
  BARRIER();
}

/* the MAC started (r8169's rtl_hw_start, for the 8168s) */
static void hw_start(void)
{
  unsigned long long rx_ring = ring_phys, tx_ring = ring_phys + RX_RING * sizeof *rxd;
  rings_init();
  unlock_config();
  W8(Config2, R8(Config2) & ~ClkReqEn);         /* (ASPM and clock requests off) */
  W8(Config5, R8(Config5) & ~ASPM_en);
  W16(CPlusCmd, R16(CPlusCmd) & CPCMD_KEEP);    /* (no VLAN stripping, no checksums) */
  if (pci_id != 0x8136) W8(MaxTxPacketSize, evl_up() ? EarlySize : TxPacketMax);
  if (ver == 34) start_8168e_2();
  else if (ver >= 32) W8(MCU, R8(MCU) & ~NOW_IS_OOB);
  if (ver >= 32) W32(MISC, R32(MISC) & ~RXDV_GATED_EN);
  W16(IntrMitigate, 0);
  if (ver >= 34 && ver <= 36) eri_mod(0xD4, 0, 0x1F00);   /* (rtl_enable_exit_l1) */
  W16(RxMaxSize, BUF);
  W32(TxDescStartAddrHigh, tx_ring >> 32);
  W32(TxDescStartAddrLow, (uint32_t)tx_ring);
  W32(RxDescAddrHigh, rx_ring >> 32);
  W32(RxDescAddrLow, (uint32_t)rx_ring);
  lock_config();
  (void)R8(ChipCmd);
  W8(ChipCmd, CmdTxEnb | CmdRxEnb);
  W32(RxConfig, rxcfg_base());
  W32(TxConfig, 7u << 8 | 3u << 24 | (evl_up() ? TXCFG_AUTO_FIFO : 0));
  W32(MAR0 + 4, 0xFFFFFFFF);                    /* every multicast (mDNS, IPv6's) */
  W32(MAR0, 0xFFFFFFFF);
  W32(RxConfig, (R32(RxConfig) & ~0x3Fu) | AcceptBroadcast | AcceptMulticast | AcceptMyPhys);
  W16(IntrStatus, 0xFFFF);
  W16(IntrMask, 0);                             /* (polled) */
}

/* the chip's tally counters, dumped into memory */
static void tally_dump(void)
{
  unsigned long long a = ring_phys + 3072;
  if (!tally) return;
  W32(CounterAddrHigh, a >> 32);
  W32(CounterAddrLow, (uint32_t)a | CounterDump);
  wait_flag(CounterAddrLow, CounterDump, 0, 100, 10);
}

/* ---------------------------------------------------------------- the calls */

int rtl_init(unsigned char mac[6])
{
  pthread_t t;
  uint32_t txconfig, xid;
  unsigned int i;
  int pages;

  if (find_card() < 0) return -1;
  t0 = now_ms();
  pthread_create(&t, NULL, record_thread, NULL);
  if (pci_setup() < 0) { say("stopped at PCI"); return -1; }
  gigabit = pci_id != 0x8136;

  txconfig = R32(TxConfig);
  if (txconfig == 0xFFFFFFFF) { say("TxConfig reads ffffffff: the chip does not answer"); return -1; }
  xid = (txconfig >> 20) & 0xFCF;
  for (i = 0; i < sizeof chips / sizeof chips[0]; i++)
    if ((xid & chips[i].mask) == chips[i].val) { ver = chips[i].ver; chip_name = chips[i].name; break; }
  say("chip %s, XID %03x (TxConfig %08x), r8169's version %d%s", chip_name, xid, txconfig, ver,
      ver == 34 ? "" : ver ? ": a generic start, not tried on one yet" : ": unknown, a generic start");
  ocp_phy = ver >= 40;
  note("Config1-5 %02x %02x %02x %02x %02x, CPlusCmd %04x, PHYstatus %02x, MCU %02x, MISC %08x",
       R8(Config1), R8(0x53), R8(Config3), R8(Config4), R8(Config5), R16(CPlusCmd), R8(PHYstatus),
       R8(MCU), ver >= 32 ? R32(MISC) : 0);

  /* memory: one page for the rings and the tally counters; the buffers */
  if ((rxd = virtio_dma(1, &ring_phys)) == NULL ||
      (rxb = virtio_dma(pages = RX_RING * BUF / 4096, &rxb_phys)) == NULL ||
      (txb = virtio_dma(TX_RING * BUF / 4096, &txb_phys)) == NULL) {
    say("no DMA memory");
    return -1;
  }
  txd = (struct desc *)((unsigned char *)rxd + RX_RING * sizeof *rxd);
  tally = (unsigned char *)rxd + 3072;
  if (ver < 18 && (((unsigned long long)ring_phys + 4096 > 1ULL << 32) ||
                   ((unsigned long long)rxb_phys + pages * 4096ULL > 1ULL << 32) ||
                   ((unsigned long long)txb_phys + TX_RING * BUF > 1ULL << 32))) {
    say("DMA memory above 4 GB, which this chip cannot reach");
    return -1;
  }

  W16(IntrMask, 0);
  W16(IntrStatus, 0xFFFF);
  W32(RxConfig, rxcfg_base());
  if (ver >= 40 && ver <= 52) {                 /* (rtl_hw_init_8168g, the MCU's link list) */
    W8(ChipCmd, R8(ChipCmd) & ~(CmdTxEnb | CmdRxEnb));
    mdelay(1);
    W8(MCU, R8(MCU) & ~NOW_IS_OOB);
    mac_ocp_write(0xE8DE, mac_ocp_read(0xE8DE) & ~(1u << 14));
    wait8(MCU, 0x02, 1, 42, 100);
    mac_ocp_write(0xE8DE, mac_ocp_read(0xE8DE) | 1u << 15);
    wait8(MCU, 0x02, 1, 42, 100);
  }
  chip_reset();

  /* the MAC address: the registers' after the reset (r8169's for the
     8168E-VL; the later ones keep it in ERI 0xe0 too) */
  for (i = 0; i < 6; i++) mac[i] = R8(MAC0 + i);
  if (!mac_valid(mac) && evl_up() && ver != 34) {
    uint32_t lo = eri_read(0xE0), hi = eri_read(0xE4);
    mac[0] = lo; mac[1] = lo >> 8; mac[2] = lo >> 16; mac[3] = lo >> 24; mac[4] = hi; mac[5] = hi >> 8;
  }
  if (!mac_valid(mac)) {
    unsigned int r = (unsigned int)now_ms() * 2654435761u;
    mac[0] = 0x02; mac[1] = 0x4D; mac[2] = r >> 24; mac[3] = r >> 16; mac[4] = r >> 8; mac[5] = r;
    say("no valid MAC address in the chip: a made-up one (locally administered), %02x:%02x:%02x:xx:xx:xx",
        mac[0], mac[1], mac[2]);
  } else
    say("MAC address %02x:%02x:%02x:xx:xx:xx", mac[0], mac[1], mac[2]);
  memcpy(the_mac, mac, 6);
  set_mac(mac);

  phy_start();
  hw_start();
  started = 1;
  note("started: ERI/EPHY/CSI timeouts %d, mdio errors %d; RxConfig %08x, TxConfig %08x, CPlusCmd %04x, "
       "Config2 %02x, Config5 %02x, MISC %08x", eri_errors, mdio_errors, R32(RxConfig), R32(TxConfig),
       R16(CPlusCmd), R8(Config2), R8(Config5), ver >= 32 ? R32(MISC) : 0);
  link_since = now_ms();
  rtl_check();
  return 0;
}

int rtl_wait_link(int ms)
{
  long long end = now_ms() + ms;
  if (!started) return 0;
  while (rtl_check() != 1 && now_ms() < end) mdelay(100);
  return link_up == 1;
}

/* the link's speed told to the chip (r8169's rtl_link_chg_patch, the
   RTL8168E-VL's) */
static void link_patch(void)
{
  if (ver != 34) return;
  eri_write(0x1BC, ERIAR_MASK_1111, link_speed == 1000 ? 0x11 : 0x1F);
  eri_write(0x1DC, ERIAR_MASK_1111, link_speed == 10 ? 0x3F : 0x05);
  eri_mod(0xDC, 1u << 0, 0);                    /* (the packet filter reset) */
  eri_mod(0xDC, 0, 1u << 0);
}

/* the chip stopped and started again (a transmission that never ended,
   a PCI error): the PHY and its link left alone */
static void restart(const char * why)
{
  st.resets++;
  say("%s: the chip started again (%lu)", why, st.resets);
  chip_reset();
  set_mac(the_mac);
  hw_start();
  if (link_up == 1) link_patch();
}

int rtl_check(void)
{
  static long long last_tally, tx_wait_since, next_summary = 60000;
  static int tx_wait_cons = -1;
  unsigned int isr, ps;
  long long t = now_ms();
  int up;
  if (!started) return 0;

  isr = R16(IntrStatus);
  if (isr == 0xFFFF) {                          /* (the card is gone, or off the bus) */
    static int said;
    if (!said++) say("the registers read ffff: the card does not answer");
    return 0;
  }
  if (isr) W16(IntrStatus, isr);
  if (isr & RxOverflow) st.isr_rdu++;
  if (isr & RxFIFOOver) st.isr_fifo++;
  if (isr & RxErr) st.isr_rxerr++;
  if (isr & TxErr) st.isr_txerr++;
  if (isr & TxDescUnavail) st.isr_desc++;
  if (isr & LinkChg) st.isr_link++;
  if (isr & SYSErr) {
    st.isr_syserr++;
    restart("a system (PCI) error");
  }

  /* the link */
  ps = R8(PHYstatus);
  up = (ps & LinkStatus) != 0;
  if (up != link_up) {
    int was = link_up;
    link_up = up;
    link_full = ps & FullDup;
    link_flow = ps & (TxFlowCtrl | RxFlowCtrl);
    link_speed = ps & _1000bpsF ? 1000 : ps & _100bps ? 100 : ps & _10bps ? 10 : 0;
    if (ps & _1000bpsF) link_full = 1;
    if (was >= 0) st.link_changes++;
    if (up) {
      link_patch();
      say("link up after %.1f s: %s", (t - link_since) / 1000.0, speed_text());
      note("PHY: BMSR %04x, partner %04x, 1000BASE-T status %04x, PHYstatus %02x", phy_read(MII_BMSR) & 0xFFFF,
           phy_read(MII_LPA) & 0xFFFF, gigabit ? phy_read(MII_STAT1000) & 0xFFFF : 0, ps);
    } else if (was >= 0)
      say("link down (it was up %.0f s)", (t - link_since) / 1000.0);
    else
      note("no link yet (PHYstatus %02x)", ps);
    link_since = t;
  }

  /* a transmission the chip does not end in 2 s, the link up */
  if (tx_cons != tx_prod && link_up == 1) {
    if (tx_cons != tx_wait_cons) { tx_wait_cons = tx_cons; tx_wait_since = t; }
    else if (t - tx_wait_since > 2000) {
      st.tx_stuck++;
      tx_wait_cons = -1;
      restart("a frame not sent in 2 s");
    }
  } else
    tx_wait_cons = -1;

  if (t - last_tally >= 5000) { tally_dump(); last_tally = t; }

  /* a line in the log after a minute, then every quarter of an hour */
  if (t - t0 >= next_summary) {
    next_summary += next_summary < 900000 ? 900000 - 60000 : 900000;
    mynos_log("netd: rtl8168: link %s; received %lu frames (%lu dropped), sent %lu; restarts %lu\n",
              speed_text(), st.rx, st.rx_dropped, st.tx, st.resets);
  }
  return link_up == 1;
}

/* the frames the chip has sent: their descriptors ours again */
static void reclaim(void)
{
  while (tx_cons != tx_prod && !(txd[tx_cons % TX_RING].opts1 & DescOwn)) tx_cons++;
}

int rtl_send(const void * frame, unsigned int len)
{
  int i, tries;
  struct desc * d;
  if (!started || len > NE2K_MAXFRAME) return -1;
  for (tries = 0; ; tries++) {
    reclaim();
    if (tx_prod - tx_cons < TX_RING) break;
    if (tries == 0) st.tx_waited++;
    if (tries == 500 || link_up != 1) { st.tx_full++; return -1; }   /* (no link: not waited for) */
    mynos_sleep(1000);
  }
  i = tx_prod % TX_RING;
  d = &txd[i];
  memcpy(txb + (unsigned long)i * BUF, frame, len);
  if (len < 60) { memset(txb + (unsigned long)i * BUF + len, 0, 60 - len); len = 60; }
  d->addr = txb_phys + (unsigned long)i * BUF;
  d->opts2 = 0;
  BARRIER();
  d->opts1 = DescOwn | FirstFrag | LastFrag | (i == TX_RING - 1 ? RingEnd : 0) | len;
  BARRIER();
  tx_prod++;
  W8(TxPoll, NPQ);
  st.tx++;
  st.tx_bytes += len;
  return 0;
}

int rtl_recv(void * buf)
{
  struct desc * d;
  uint32_t o;
  int n;
  if (!started) return 0;
  d = &rxd[rx_i];
  o = d->opts1;
  if (o & DescOwn) return 0;
  BARRIER();
  n = (int)(o & 0x3FFF) - 4;                    /* (its CRC) */
  if ((o & (FirstFrag | LastFrag)) != (FirstFrag | LastFrag)) { st.rx_split++; n = -1; }
  else if (o & RxRES) {
    if (o & RxCRC) st.rx_crc++;
    else if (o & RxRUNT) st.rx_runt++;
    else if (o & RxRWT) st.rx_long++;
    else st.rx_other++;
    n = -1;
  } else if (n <= 0 || n > NE2K_BUFSIZE) { st.rx_other++; n = -1; }
  else {
    memcpy(buf, rxb + (unsigned long)rx_i * BUF, n);
    st.rx++;
    st.rx_bytes += n;
  }
  if (n < 0) st.rx_dropped++;
  d->opts2 = 0;
  BARRIER();
  d->opts1 = DescOwn | (rx_i == RX_RING - 1 ? RingEnd : 0) | BUF;
  BARRIER();
  rx_i = (rx_i + 1) % RX_RING;
  return n;
}

int rtl_pending(void)
{
  return started && !(rxd[rx_i].opts1 & DescOwn);
}

#else   /* not a PC */

int rtl_init(unsigned char mac[6]) { (void)mac; return -1; }
int rtl_wait_link(int ms) { (void)ms; return 0; }
int rtl_check(void) { return 0; }
int rtl_send(const void * frame, unsigned int len) { (void)frame; (void)len; return -1; }
int rtl_recv(void * buf) { (void)buf; return 0; }
int rtl_pending(void) { return 0; }

#endif
