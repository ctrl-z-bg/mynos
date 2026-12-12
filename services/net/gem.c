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
 * The Ethernet of a Raspberry Pi 5 and 500 (mynos-lm9z.4): the RP1's
 * Cadence GEM, behind PCIe (the RP1's 0xC0_4010_0000, its peripherals'
 * 0x100000: 0x1C_0010_0000 as the firmware leaves pcie2's window, as
 * usbd finds the RP1's USB), and a Broadcom BCM54213PE PHY at MDIO
 * address 1 by RGMII, both of its clock delays the PHY's ("rgmii-id").
 * The same calls as GENET's (genet.h): genet.c hands them here on a Pi 5,
 * netd takes either as "the Pi's Ethernet".
 *
 * As Linux's macb_main.c does it for "raspberrypi,rp1-gem" (its register
 * names kept, macb.h's): the MDIO clock from the RP1's 200 MHz system
 * clock (divided by 96), the data bus's width from DCFG1, RGMII in
 * USRIO, the PHY's delays as broadcom.c's bcm54xx_config_clock_delay
 * sets them, its autonegotiation; one receive ring and one transmit ring
 * of RING descriptors of 16 bytes (64-bit addresses: the RP1 reaches RAM
 * at PCIe 0x10_0000_0000 + its address, raspi.c's pcie5_setup), the
 * descriptors in uncached memory (the GEM writes them as we do: a cache
 * line's write-back would undo its writes to a neighbour), the buffers
 * kept out of the caches by hand. A received frame: its descriptor's
 * USED bit set by the GEM, cleared by us when taken; a frame sent: its
 * descriptor's USED bit cleared by us, set by the GEM once sent.
 *
 * No interrupt (the RP1's are MSI-X, through the BCM2712's MIP: not yet):
 * netd polls, gem_pending() telling it a frame came.
 */

#include <string.h>
#include <mynos.h>
#include "genet.h"
#include "ne2k.h"

#ifdef __aarch64__

#define GEM_BASE    0x1C00100000UL
#define GEM_PAGES   4
#define DMA_OFF     0x1000000000UL          /* RAM as the RP1 sees it */

static volatile unsigned char * regs;
#define R(OFF)      (*(volatile unsigned int *)(regs + (OFF)))

#define NCR         0x0000
#define  NCR_RE     (1u << 2)
#define  NCR_TE     (1u << 3)
#define  NCR_MPE    (1u << 4)
#define  NCR_CLRSTAT (1u << 5)
#define  NCR_TSTART (1u << 9)
#define NCFGR       0x0004
#define  NCFGR_SPD  (1u << 0)
#define  NCFGR_FD   (1u << 1)
#define  NCFGR_BIG  (1u << 8)
#define  NCFGR_GBE  (1u << 10)
#define  NCFGR_RBOF(N) ((unsigned int)(N) << 14)
#define  NCFGR_DRFCS (1u << 17)
#define  NCFGR_CLK(N) ((unsigned int)(N) << 18)  /* the MDIO clock's divider */
#define  CLK_DIV96  5
#define  NCFGR_DBW(N) ((unsigned int)(N) << 21)
#define NSR         0x0008
#define  NSR_IDLE   (1u << 2)
#define USRIO       0x000C
#define  USRIO_RGMII 1u
#define DMACFG      0x0010
#define  DMACFG_FBLDO(N) ((unsigned int)(N) << 0)
#define  DMACFG_RXBMS (3u << 8)
#define  DMACFG_TXPBMS (1u << 10)
#define  DMACFG_RXBS(N) ((unsigned int)(N) << 16)  /* 64-byte units */
#define  DMACFG_ADDR64 (1u << 30)
#define TSR         0x0014
#define RBQP        0x0018
#define TBQP        0x001C
#define RSR         0x0020
#define ISR         0x0024
#define IDR         0x002C
#define MAN         0x0034
#define AMP         0x0054
#define SA1B        0x0088
#define SA1T        0x008C
#define MID         0x00FC
#define DCFG1       0x0280
#define DCFG6       0x0294
#define TBQPQ(Q)    (0x0440 + ((Q) - 1) * 4)   /* the other queues' (from 1) */
#define RBQPQ(Q)    (0x0480 + ((Q) - 1) * 4)
#define TBQPH       0x04C8
#define RBQPH       0x04D4

/* a descriptor (64-bit addresses): the address's low word with the
   receive ring's flags, the control and status, the address's high word */
struct desc { volatile unsigned int addr, ctrl, addrh, unused; };
#define RX_USED     (1u << 0)
#define RX_WRAP     (1u << 1)
#define RX_LEN(C)   ((C) & 0x1FFF)
#define RX_SOF      (1u << 14)
#define RX_EOF      (1u << 15)
#define TX_LAST     (1u << 15)
#define TX_WRAP     (1u << 30)
#define TX_USED     (1u << 31)

#define RING   64
#define BUF    2048                         /* a buffer (RXBS 32) */
#define ALIGN  2                            /* RBOF: two bytes before a frame */

static struct desc * rxd, * txd, * idle;    /* uncached */
static unsigned long rxd_bus, txd_bus, idle_bus;
static unsigned char * rxb, * txb;
static unsigned long rxb_bus, txb_bus;
static int rx_i, tx_i, has_link;

static void cache_clean(const void * p, unsigned long len)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  for (; a < end; a += 64) __asm__ volatile ("dc cvac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
}

static void cache_drop(const void * p, unsigned long len)
{
  unsigned long a = (unsigned long)p & ~63UL, end = (unsigned long)p + len;
  __asm__ volatile ("dsb sy" : : : "memory");
  for (; a < end; a += 64) __asm__ volatile ("dc civac, %0" : : "r"(a) : "memory");
  __asm__ volatile ("dsb sy" : : : "memory");
}

/* ---- the PHY's reset and the MAC's clocks, the RP1's ----
   The board's device tree: phy-reset-gpios = <&rp1_gpio 32
   GPIO_ACTIVE_LOW>, phy-reset-duration = <5>: as Linux's macb_mdio_reset,
   the line low (reset) 5 ms, then high; until then the PHY does not
   answer on MDIO (ffff). GPIO 32 by pinctrl-rp1.c: bank 1's fifth pin,
   its control at 0xd4024 (FUNCSEL 5, the GPIO; OUTOVER and OEOVER 0,
   the peripheral's), its pad at 0xf4014 (input on: 0x40; output not
   disabled: 0x80 clear), its level and direction in bank 1's RIO at
   0xe4000 (OUT, OE: bit 4; SET aliases + 0x2000, CLR + 0x3000). The
   MAC's clocks by clk-rp1.c: clk_eth (its transmit clock, 125 MHz) and
   clk_eth_tsu (50 MHz), CTRL at 0x18064 and 0x18134, bit 11 on; the
   firmware's rates kept, not marked always on by Linux. pclk and hclk,
   MDIO's, are clk_sys: always on. */

#define RP1_PERI    0x1C00000000UL          /* the RP1's 0x4000_0000 */

static volatile unsigned int * rp1_page(unsigned long off)
{
  return mynos_mapPhysical(RP1_PERI + off, 1);
}

static void phy_reset_line(void)
{
  volatile unsigned int * ctrl = rp1_page(0xd4000), * pad = rp1_page(0xf4000),
                        * rio = rp1_page(0xe4000), * rio_set = rp1_page(0xe6000),
                        * rio_clr = rp1_page(0xe7000), * clk = rp1_page(0x18000);
  const unsigned int bit = 1u << 4;
  unsigned int c;
  if (!ctrl || !pad || !rio || !rio_set || !rio_clr || !clk) {
    mynos_log("netd: the RP1's Ethernet: its GPIOs or clocks not mapped\n");
    return;
  }
  mynos_log("netd: the RP1's Ethernet: PHY reset line (GPIO 32) ctrl %08x pad %08x out %d oe %d in %d;"
            " clk_eth ctrl %08x div %08x sel %08x, clk_eth_tsu ctrl %08x div %08x\n",
            ctrl[0x24 / 4], pad[0x14 / 4], !!(rio[0] & bit), !!(rio[1] & bit), !!(rio[2] & bit),
            clk[0x64 / 4], clk[0x68 / 4], clk[0x70 / 4], clk[0x134 / 4], clk[0x138 / 4]);
  /* the MAC's clocks on (as the firmware set their rates) */
  if (!(clk[0x64 / 4] & 0x800)) clk[0x64 / 4] |= 0x800;
  if (!(clk[0x134 / 4] & 0x800)) clk[0x134 / 4] |= 0x800;
  /* the line low (the reset), an output, the GPIO's; 5 ms; high */
  rio_clr[0] = bit;
  rio_set[1] = bit;
  pad[0x14 / 4] = (pad[0x14 / 4] | 0x40) & ~0x80u;
  c = ctrl[0x24 / 4];
  c &= ~(0x3000u | 0xC000u | 0x1Fu);
  ctrl[0x24 / 4] = c | 5;
  mynos_sleep(5000);
  rio_set[0] = bit;
  mynos_sleep(50000);                        /* (the PHY's own start) */
  mynos_log("netd: the RP1's Ethernet: PHY out of reset (out %d in %d), clk_eth ctrl %08x\n",
            !!(rio[0] & bit), !!(rio[2] & bit), clk[0x64 / 4]);
}

/* ---- the PHY, through MDIO (clause 22) ---- */

#define PHY 1

static int mdio_wait(void)
{
  int i;
  for (i = 0; i < 1000; i++) {
    if (R(NSR) & NSR_IDLE) return 0;
    if (i >= 100) mynos_sleep(1000);
  }
  return -1;
}

static int mdio_read(int reg)
{
  if (mdio_wait() < 0) return -1;
  R(MAN) = 1u << 30 | 2u << 28 | (unsigned int)PHY << 23 | (unsigned int)reg << 18 | 2u << 16;
  if (mdio_wait() < 0) return -1;
  return (int)(R(MAN) & 0xFFFF);
}

static int mdio_write(int reg, int val)
{
  if (mdio_wait() < 0) return -1;
  R(MAN) = 1u << 30 | 1u << 28 | (unsigned int)PHY << 23 | (unsigned int)reg << 18 | 2u << 16 |
           (unsigned int)(val & 0xFFFF);
  return mdio_wait();
}

/* RGMII's clock delays, both the PHY's (Linux's broadcom.c,
   bcm54xx_config_clock_delay, brcmphy.h's registers): the RXC-RXD skew
   (the auxiliary control's "misc" shadow, 7: bit 8, written with bit 15),
   the GTXCLK delay (the 0x1C shadow 3, clock control: bit 9) */
static void phy_delays(void)
{
  int v;
  mdio_write(0x18, 7 << 12 | 7);                     /* read the misc shadow */
  v = mdio_read(0x18);
  if (v >= 0) mdio_write(0x18, ((v | 0x8000 | 0x0100) & ~7) | 7);
  mdio_write(0x1C, 3 << 10);                         /* read shadow 3 */
  v = mdio_read(0x1C);
  if (v >= 0) mdio_write(0x1C, 0x8000 | 3 << 10 | ((v | 0x0200) & 0x3FF));
}

static int phy_speed(int * full);

/* reset, the delays, autonegotiation (10 to 1000, both duplexes); the
   speed (0 10, 1 100, 2 1000) and duplex agreed, -1 with no link after 5 s */
static int phy_start(int * full)
{
  int i, bmsr = 0;
  if (mdio_write(0, 0x8000) < 0) return -1;              /* BMCR: reset */
  for (i = 0; i < 50 && (mdio_read(0) & 0x8000); i++) mynos_sleep(10000);
  phy_delays();
  mdio_write(4, 0x01E1);                                  /* 10 and 100, both, 802.3 */
  mdio_write(9, 0x0300);                                  /* 1000, both */
  mdio_write(0, 0x1200);                                  /* autonegotiation, restarted */
  for (i = 0; i < 50; i++) {
    mynos_sleep(100000);
    mdio_read(1);                                         /* (the link bit latches low) */
    bmsr = mdio_read(1);
    if (bmsr >= 0 && (bmsr & 0x24) == 0x24) break;        /* negotiated, link */
  }
  if (bmsr < 0 || (bmsr & 0x24) != 0x24) return -1;
  return phy_speed(full);
}

static int phy_speed(int * full)
{
  int lpa, adv, stat1000;
  stat1000 = mdio_read(10);
  if (stat1000 >= 0 && (stat1000 & 0x0800)) { *full = 1; return 2; }
  if (stat1000 >= 0 && (stat1000 & 0x0400)) { *full = 0; return 2; }
  adv = mdio_read(4);
  lpa = mdio_read(5);
  lpa &= adv;
  if (lpa & 0x0100) { *full = 1; return 1; }
  if (lpa & 0x0080) { *full = 0; return 1; }
  *full = (lpa & 0x0040) != 0;
  return 0;
}

/* the GEM told the speed and duplex agreed */
static void set_speed(int speed, int full)
{
  unsigned int c = R(NCFGR) & ~(NCFGR_SPD | NCFGR_FD | NCFGR_GBE);
  if (speed == 2) c |= NCFGR_GBE;
  else if (speed == 1) c |= NCFGR_SPD;
  if (full) c |= NCFGR_FD;
  R(NCFGR) = c;
}

static void say_link(int speed, int full)
{
  mynos_log("netd: Ethernet (the RP1's GEM): link up, %d Mb/s, %s duplex\n",
            speed == 2 ? 1000 : speed == 1 ? 100 : 10, full ? "full" : "half");
}

/* ---- the MAC address: the board's, from the firmware ---- */

static int board_mac(unsigned char mac[6])
{
  unsigned int b[8] __attribute__((aligned(16)));
  int i;
  b[0] = sizeof b; b[1] = 0;
  b[2] = 0x00010003;                        /* get board MAC address */
  b[3] = 8; b[4] = 0; b[5] = 0; b[6] = 0;
  b[7] = 0;
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u)) return -1;
  for (i = 0; i < 6; i++) mac[i] = ((unsigned char *)&b[5])[i];
  return (mac[0] | mac[1] | mac[2] | mac[3] | mac[4] | mac[5]) ? 0 : -1;
}

/* ---- the rings ---- */

static void rings_init(void)
{
  int i, q;
  unsigned int queues;
  for (i = 0; i < RING; i++) {
    unsigned long a = rxb_bus + (unsigned long)i * BUF;
    rxd[i].addrh = (unsigned int)(a >> 32);
    rxd[i].ctrl = 0;
    rxd[i].addr = ((unsigned int)a & ~3u) | (i == RING - 1 ? RX_WRAP : 0);
    a = txb_bus + (unsigned long)i * BUF;
    txd[i].addrh = (unsigned int)(a >> 32);
    txd[i].addr = (unsigned int)a;
    txd[i].ctrl = TX_USED | (i == RING - 1 ? TX_WRAP : 0);
  }
  /* the other queues (DCFG6's mask): a descriptor of their own, used and
     the ring's last, so that they stay idle */
  idle[0].addr = RX_USED | RX_WRAP; idle[0].ctrl = TX_USED | TX_WRAP;
  idle[0].addrh = (unsigned int)(DMA_OFF >> 32);
  queues = R(DCFG6) & 0xFFFE;
  for (q = 1; q < 16; q++)
    if (queues & (1u << q)) {
      R(TBQPQ(q)) = (unsigned int)idle_bus;
      R(RBQPQ(q)) = (unsigned int)idle_bus;
    }
  __asm__ volatile ("dsb sy" : : : "memory");
  R(RBQPH) = (unsigned int)(rxd_bus >> 32);
  R(TBQPH) = (unsigned int)(txd_bus >> 32);
  R(RBQP) = (unsigned int)rxd_bus;
  R(TBQP) = (unsigned int)txd_bus;
  rx_i = tx_i = 0;
}

/* ---- the calls ---- */

int gem_init(unsigned char mac[6], int * irq)
{
  unsigned int mid, dbw;
  unsigned long b;
  int speed, full = 1, id1, id2;
  unsigned char * d;
  regs = mynos_mapPhysical(GEM_BASE, GEM_PAGES);
  if (!regs) return -1;
  mid = R(MID);
  if (((mid >> 16) & 0xFFF) < 2 || mid == 0xFFFFFFFFu || mid == 0xDEADDEADu) {
    mynos_log("netd: the RP1's Ethernet: no GEM at %lx (MID %08x)\n", GEM_BASE, mid);
    return -1;
  }
  d = mynos_dmaAlloc(1 | MYNOS_DMA_UNCACHED, &b);
  rxb = mynos_dmaAlloc(RING * BUF / 4096, &rxb_bus);
  txb = mynos_dmaAlloc(RING * BUF / 4096, &txb_bus);
  if (!d || !rxb || !txb) return -1;
  rxd = (struct desc *)d;                   /* 1 KB each, then one more */
  txd = (struct desc *)(d + RING * sizeof *rxd);
  idle = (struct desc *)(d + 2 * RING * sizeof *rxd);
  rxd_bus = b + DMA_OFF;
  txd_bus = rxd_bus + RING * sizeof *rxd;
  idle_bus = txd_bus + RING * sizeof *txd;
  rxb_bus += DMA_OFF;
  txb_bus += DMA_OFF;
  cache_drop(rxb, RING * BUF);
  /* stopped, quiet, its statuses and counters cleared */
  R(NCR) = 0;
  R(IDR) = 0xFFFFFFFF;
  (void)R(ISR);
  R(TSR) = 0xFFFFFFFF;
  R(RSR) = 0xFFFFFFFF;
  R(NCR) = NCR_CLRSTAT;
  /* the MDIO clock, the bus's width; RGMII; MDIO on */
  dbw = (R(DCFG1) >> 25) & 7;
  dbw = dbw == 4 ? 2 : dbw == 2 ? 1 : 0;
  R(NCFGR) = NCFGR_CLK(CLK_DIV96) | NCFGR_DBW(dbw) | NCFGR_RBOF(ALIGN) | NCFGR_DRFCS |
             NCFGR_BIG | NCFGR_FD | NCFGR_GBE;
  R(USRIO) = USRIO_RGMII;
  R(NCR) = NCR_MPE;
  phy_reset_line();
  id1 = mdio_read(2);
  id2 = mdio_read(3);
  if (id1 < 0 || id1 == 0xFFFF || id1 == 0) {
    mynos_log("netd: the RP1's Ethernet: no PHY answers at %d (%04x %04x)\n", PHY,
              id1 & 0xFFFF, id2 & 0xFFFF);
    return -1;
  }
  /* the AXI's pipelines (rp1.dtsi: 8 reads, 8 writes, aw2b fill) */
  R(AMP) = (R(AMP) & ~0x1FFFFu) | 8u | 8u << 8 | 1u << 16;
  /* the DMA: bursts of 16, the whole packet buffers, 64-bit addresses */
  R(DMACFG) = DMACFG_FBLDO(16) | DMACFG_RXBMS | DMACFG_TXPBMS | DMACFG_RXBS(BUF / 64) |
              DMACFG_ADDR64;
  /* the MAC address */
  if (board_mac(mac) < 0) {
    static const unsigned char fallback[6] = { 0x02, 0x4D, 0x79, 0x4E, 0x4F, 0x53 };
    memcpy(mac, fallback, 6);
    mynos_log("netd: the RP1's Ethernet: no MAC address from the firmware\n");
  }
  R(SA1B) = (unsigned int)mac[0] | mac[1] << 8 | mac[2] << 16 | (unsigned int)mac[3] << 24;
  R(SA1T) = (unsigned int)mac[4] | mac[5] << 8;
  rings_init();
  /* the PHY: the link, its speed; the GEM told, then on */
  speed = phy_start(&full);
  has_link = speed >= 0;
  if (speed < 0) {
    mynos_log("netd: the RP1's Ethernet: no link (a cable?), PHY %04x:%04x\n", id1, id2);
    speed = 2;
  } else
    say_link(speed, full);
  set_speed(speed, full);
  R(NCR) = NCR_MPE | NCR_RE | NCR_TE;
  *irq = -1;                                /* (polled: gem_pending) */
  return 0;
}

int gem_send(const void * frame, unsigned int len)
{
  unsigned char * b;
  int tries;
  if (len > NE2K_MAXFRAME) return -1;
  for (tries = 0; !(txd[tx_i].ctrl & TX_USED); tries++) {   /* still the GEM's */
    if (tries == 1000) return -1;
    mynos_sleep(1000);
  }
  b = txb + (unsigned long)tx_i * BUF;
  memcpy(b, frame, len);
  if (len < 60) { memset(b + len, 0, 60 - len); len = 60; }
  cache_clean(b, len);
  txd[tx_i].ctrl = len | TX_LAST | (tx_i == RING - 1 ? TX_WRAP : 0);
  if (++tx_i == RING) tx_i = 0;
  __asm__ volatile ("dsb sy" : : : "memory");
  R(NCR) |= NCR_TSTART;
  return 0;
}

/* whether a frame waits (netd's poller) */
int gem_pending(void)
{
  return rxd && (rxd[rx_i].addr & RX_USED) != 0;
}

int gem_recv(void * buf)
{
  unsigned int a, c;
  unsigned char * b;
  int n;
  a = rxd[rx_i].addr;
  if (!(a & RX_USED)) return 0;
  __asm__ volatile ("dsb sy" : : : "memory");
  c = rxd[rx_i].ctrl;
  b = rxb + (unsigned long)rx_i * BUF;
  n = (int)RX_LEN(c);
  if (!(c & RX_SOF) || !(c & RX_EOF) || n <= 0) n = -1;
  else {
    if (n > NE2K_BUFSIZE) n = NE2K_BUFSIZE;
    cache_drop(b, (unsigned long)n + ALIGN);
    memcpy(buf, b + ALIGN, n);
  }
  rxd[rx_i].ctrl = 0;
  __asm__ volatile ("dsb sy" : : : "memory");
  rxd[rx_i].addr = a & ~RX_USED;           /* the GEM's again */
  if (++rx_i == RING) rx_i = 0;
  return n;
}

int gem_link(void)
{
  return has_link;
}

int gem_check_link(void)
{
  int bmsr, speed, full = 1;
  if (!regs) return 0;
  mdio_read(1);                             /* (the link bit latches low) */
  bmsr = mdio_read(1);
  if (bmsr < 0 || (bmsr & 0x24) != 0x24) {
    if (has_link) mynos_log("netd: Ethernet (the RP1's GEM): link down\n");
    has_link = 0;
    return 0;
  }
  if (has_link) return 1;
  speed = phy_speed(&full);
  set_speed(speed, full);
  has_link = 1;
  say_link(speed, full);
  return 1;
}

#else

int gem_init(unsigned char mac[6], int * irq) { (void)mac; (void)irq; return -1; }
int gem_pending(void) { return 0; }
int gem_send(const void * frame, unsigned int len) { (void)frame; (void)len; return -1; }
int gem_recv(void * buf) { (void)buf; return 0; }
int gem_link(void) { return 0; }
int gem_check_link(void) { return 0; }

#endif
