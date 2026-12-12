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
 * The Broadcom SDHOST carrying the SD card (mynos-b66o.3): a Pi 3's or
 * Zero 2 W's, at 0x3F202000, as Linux drives it (bcm2835.c), so that the
 * Arasan SDHCI is left to the Wi-Fi (its pins 34-39 reach only that).
 * The card's pins (GPIO 48-53) given to it (ALT0, CMD and DAT0-3 pulled
 * up; QEMU's raspi3b moves its card to the SDHOST then). Polled, no
 * interrupt, no DMA: the words through its FIFO by the CPU, as many at
 * a time as its debug register (SDEDM) says it has, or has room for.
 * Unlike an SDHCI it does not stop a multi-block transfer (CMD12) nor
 * say when a busy card is done: the stop is sent here, and the card asked
 * its status (CMD13) until it no longer programs.
 */

#include <mynos.h>
#include "sd.h"

#define SDHOST_PHYS 0x3F202000UL
#define GPIO_PHYS   0x3F200000UL

#define SDCMD  0x00
#define SDARG  0x04
#define SDTOUT 0x08
#define SDCDIV 0x0c
#define SDRSP0 0x10
#define SDRSP1 0x14
#define SDRSP2 0x18
#define SDRSP3 0x1c
#define SDHSTS 0x20
#define SDVDD  0x30
#define SDEDM  0x34
#define SDHCFG 0x38
#define SDHBCT 0x3c
#define SDDATA 0x40
#define SDHBLC 0x50

#define SDCMD_NEW_FLAG       0x8000
#define SDCMD_FAIL_FLAG      0x4000
#define SDCMD_BUSYWAIT       0x800
#define SDCMD_NO_RESPONSE    0x400
#define SDCMD_LONG_RESPONSE  0x200
#define SDCMD_WRITE_CMD      0x80
#define SDCMD_READ_CMD       0x40

#define SDHSTS_ERRORS        0xF8     /* rew and cmd time out, CRC16, CRC7, FIFO */
#define SDHSTS_CLEAR         0x7F8

#define SDHCFG_SLOW_CARD     (1u << 3)
#define SDHCFG_WIDE_EXT_BUS  (1u << 2)
#define SDHCFG_WIDE_INT_BUS  (1u << 1)

#define SDEDM_FORCE_DATA_MODE (1u << 19)
#define FSM_IDENTMODE   0x0
#define FSM_DATAMODE    0x1
#define FSM_READWAIT    0x4
#define FSM_WRITESTART1 0xa
#define FIFO_WORDS      16

static volatile unsigned int * h, * gpio;
static unsigned int core_hz, hcfg;
static unsigned int last_cmd, last_sts;  /* a failed command's, for diag */
static int said;                         /* transfers' failures logged */

#define R(OFF) h[(OFF) / 4]

static void spin(int n) { while (n-- > 0) __asm__ volatile ("" ::: "memory"); }

/* the VPU's clock, the SDHOST's (the firmware's CORE clock, id 4) */
static unsigned int core_clock(void)
{
  unsigned int b[8] __attribute__((aligned(16)));
  b[0] = sizeof b; b[1] = 0;
  b[2] = 0x00030002; b[3] = 8; b[4] = 0;
  b[5] = 4; b[6] = 0;
  b[7] = 0;
  if (mynos_piFirmware(b, sizeof b) != 0 || !(b[4] & 0x80000000u) || b[6] < 1000000)
    return 250000000u;               /* (not said: a Pi 3's usual) */
  return b[6];
}

/* the pins 48-53 to the SDHOST (ALT0), CMD and DAT0-3 pulled up */
static void pins_to_sdhost(void)
{
  unsigned int f4 = gpio[0x10 / 4], f5 = gpio[0x14 / 4];
  f4 = (f4 & ~(0x3Fu << 24)) | (4u << 24) | (4u << 27);
  f5 = (f5 & ~0xFFFu) | 4u | (4u << 3) | (4u << 6) | (4u << 9);
  gpio[0x10 / 4] = f4;
  gpio[0x14 / 4] = f5;
  gpio[0x94 / 4] = 2;                /* pull-up */
  spin(1000);
  gpio[0x9C / 4] = 0x3Eu << 17;      /* GPPUDCLK1: pins 49-53 (CMD, DAT0-3) */
  spin(1000);
  gpio[0x94 / 4] = 0;
  gpio[0x9C / 4] = 0;
}

/* until (R(off) & mask) == want, at most ms milliseconds: 0 if so */
static int wait_reg(int off, unsigned int mask, unsigned int want, int ms)
{
  int i;
  for (i = 0; i < 1000; i++) if ((R(off) & mask) == want) return 0;
  for (i = 0; i < ms; i++) {
    if ((R(off) & mask) == want) return 0;
    mynos_sleep(1000);
  }
  return (R(off) & mask) == want ? 0 : -1;
}

static int set_clock(unsigned int hz)
{
  unsigned int div = core_hz / hz;    /* the card's clock: core / (div + 2) */
  if (div < 2) div = 2;
  if (core_hz / div > hz) div++;
  div -= 2;
  if (div > 0x7FF) div = 0x7FF;
  R(SDCDIV) = div;
  R(SDTOUT) = core_hz / (div + 2) / 2;   /* half a second of the card's clock */
  return 0;
}

static int init(void)
{
  unsigned int edm;
  pins_to_sdhost();
  core_hz = core_clock();
  R(SDVDD) = 0;                      /* as Linux's reset */
  R(SDCMD) = 0;
  R(SDARG) = 0;
  R(SDTOUT) = 0xF00000;
  R(SDCDIV) = 0;
  R(SDHSTS) = SDHSTS_CLEAR;
  R(SDHCFG) = 0;
  R(SDHBCT) = 0;
  R(SDHBLC) = 0;
  edm = R(SDEDM) & ~((0x1Fu << 14) | (0x1Fu << 9));
  R(SDEDM) = edm | (4u << 14) | (4u << 9);   /* the FIFO's thresholds */
  mynos_sleep(20000);
  R(SDVDD) = 1;                      /* the card powered */
  mynos_sleep(20000);
  hcfg = SDHCFG_WIDE_INT_BUS | SDHCFG_SLOW_CARD;
  R(SDHCFG) = hcfg;
  set_clock(400000);
  mynos_sleep(1000);
  return 0;
}

static void wide(void)
{
  hcfg |= SDHCFG_WIDE_EXT_BUS;
  R(SDHCFG) = hcfg;
}

/* a command sent, its end waited for: 0, or -1 (the status cleared).
   no_crc: a response without a CRC (ACMD41's R3), whose CRC7 error is
   not one */
static int send(unsigned int cmd, unsigned int arg, int no_crc)
{
  unsigned int st;
  if (wait_reg(SDCMD, SDCMD_NEW_FLAG, 0, 500) < 0) return -1;
  st = R(SDHSTS);
  if (st & SDHSTS_ERRORS) R(SDHSTS) = st;
  R(SDARG) = arg;
  R(SDCMD) = cmd | SDCMD_NEW_FLAG;
  if (wait_reg(SDCMD, SDCMD_NEW_FLAG, 0, 500) < 0) return -1;
  if (R(SDCMD) & SDCMD_FAIL_FLAG) {
    st = R(SDHSTS);
    last_cmd = cmd; last_sts = st;
    R(SDHSTS) = st;
    return no_crc && (st & SDHSTS_ERRORS) == 0x10 ? 0 : -1;
  }
  return 0;
}

/* a long response's own CRC7 (x^7 + x^3 + 1) over its first 15 bytes,
   the CID's or the CSD's, the 16th holding it: 0 if it matches. On the
   board a CSD was once read wrong (its words a word off: a 1.3 GB card
   for a 29 GB one), the next boot right: checked, and asked again */
static int r2_bad(const unsigned int w[4])
{
  unsigned int crc = 0;
  int i, bit;
  for (i = 0; i < 15; i++) {
    unsigned int b = w[3 - i / 4] >> (24 - 8 * (i % 4)) & 0xFF;
    for (bit = 7; bit >= 0; bit--) {
      unsigned int top = crc >> 6 & 1;
      crc = crc << 1 & 0x7F;
      if (((b >> bit) & 1) ^ top) crc ^= 0x09;
    }
  }
  return crc != (w[0] >> 1 & 0x7F);
}

static int command(int index, unsigned int arg, int resp, unsigned int r[4])
{
  unsigned int cmd = (unsigned int)index, w[4];
  int tries = 0;
  if (resp == SD_R_NONE) cmd |= SDCMD_NO_RESPONSE;
  else if (resp == SD_R136) cmd |= SDCMD_LONG_RESPONSE;
  else if (resp == SD_R48B) cmd |= SDCMD_BUSYWAIT;
  for (;;) {
    if (send(cmd, arg, index == 41) < 0) return -1;
    w[0] = R(SDRSP0); w[1] = R(SDRSP1); w[2] = R(SDRSP2); w[3] = R(SDRSP3);
    if (resp != SD_R136 || !r2_bad(w)) break;
    mynos_log("sdhcid: SDHOST: CMD%d's response %08x %08x %08x %08x: its CRC wrong%s\n",
              index, w[0], w[1], w[2], w[3], tries < 2 ? ", asked again" : "");
    if (++tries == 3) return -1;
  }
  if (resp == SD_R136) {             /* as an SDHCI's: its CRC dropped */
    r[0] = (w[0] >> 8) | (w[1] << 24);
    r[1] = (w[1] >> 8) | (w[2] << 24);
    r[2] = (w[2] >> 8) | (w[3] << 24);
    r[3] = w[3] >> 8;
  } else {
    r[0] = w[0]; r[1] = r[2] = r[3] = 0;
  }
  if (resp == SD_R48B && sd_card_ready(500) < 0) return -1;
  return 0;
}

/* the controller's state machine back to data mode after a transfer
   (Linux's bcm2835_wait_transfer_complete) */
static int transfer_done(int write)
{
  unsigned int idle = write ? FSM_WRITESTART1 : FSM_READWAIT;
  int i;
  for (i = 0; i < 1000; i++) {
    unsigned int edm = R(SDEDM), fsm = edm & 0xF;
    if (fsm == FSM_IDENTMODE || fsm == FSM_DATAMODE) return 0;
    if (fsm == idle) {
      R(SDEDM) = edm | SDEDM_FORCE_DATA_MODE;
      return 0;
    }
    if (i < 100) spin(1000); else mynos_sleep(1000);
  }
  return -1;
}

static int transfer(int write, int index, unsigned int arg, int count, unsigned char * buf)
{
  unsigned int * p = (unsigned int *)buf, r[4];
  int words = count * SECTOR / 4, idle = 0, ok = 0;
  R(SDHBCT) = SECTOR;
  R(SDHBLC) = (unsigned int)count;
  if (send((unsigned int)index | (write ? SDCMD_WRITE_CMD : SDCMD_READ_CMD), arg, 0) < 0)
    return -1;
  while (words > 0) {
    unsigned int edm = R(SDEDM), have = (edm >> 4) & 0x1F, st;
    int n = write ? FIFO_WORDS - (int)have : (int)have;
    if (n > words) n = words;
    if (n <= 0) {
      st = R(SDHSTS);
      if ((st & SDHSTS_ERRORS) || ++idle > 2000) { R(SDHSTS) = st; break; }
      if (idle > 100) mynos_sleep(1000);
      continue;
    }
    idle = 0;
    words -= n;
    if (write) while (n-- > 0) R(SDDATA) = *p++;
    else while (n-- > 0) *p++ = R(SDDATA);
  }
  if (words && said < 3) {
    said++;
    mynos_log("sdhcid: SDHOST: %d of %d words not moved, EDM %x HSTS %x\n", words,
              count * SECTOR / 4, R(SDEDM), R(SDHSTS));
  }
  ok = words == 0;
  /* a read of several sectors (CMD18) has no end of its own: the card
     sends the next sectors until the stop, and the controller reads them
     (its state READDATA, its FIFO full) instead of going back to idle.
     So the stop first, as Linux's bcm2835.c does, then the state machine
     (on the board, 2026-12-11: QEMU's controller went idle anyway) */
  if (count > 1 && !write)
    if (command(12, 0, SD_R48B, r) < 0) ok = 0;
  if (transfer_done(write) < 0) {
    ok = 0;
    if (said < 3) {
      said++;
      mynos_log("sdhcid: SDHOST: the state machine not back to idle, EDM %x\n", R(SDEDM));
    }
  }
  /* a write's stop once the last block has gone (WRITESTART1, the
     controller waiting for another) */
  if (count > 1 && write)
    if (command(12, 0, SD_R48B, r) < 0) ok = 0;
  if (write && sd_card_ready(1000) < 0) ok = 0;
  return ok ? 0 : -1;
}

int sdhost_map(void)
{
  h = mynos_mapPhysical(SDHOST_PHYS, 1);
  gpio = mynos_mapPhysical(GPIO_PHYS, 1);
  return h && gpio ? 0 : -1;
}

static void diag(void)
{
  mynos_log("sdhcid: SDHOST core clock %u Hz, divider %u; last failed SDCMD %x SDHSTS %x;"
            " now SDCMD %x SDHSTS %x SDEDM %x SDHCFG %x SDVDD %x\n",
            core_hz, R(SDCDIV), last_cmd, last_sts, R(SDCMD), R(SDHSTS), R(SDEDM),
            R(SDHCFG), R(SDVDD));
}

const struct sd_host sd_sdhost = { "SDHOST", init, command, set_clock, wide, transfer, diag,
                                    0, 0 };
