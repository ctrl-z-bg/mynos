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
 * An SDHCI controller carrying the SD card (btq.7.3, btq.8): a Pi 3's
 * Arasan ("EMMC", at 0x3F300000), a Pi 4's EMMC2 (0xFE340000) or its
 * Arasan (0xFE300000, where QEMU's raspi4b puts the card), a Pi 5's
 * SDIO1 (0x10_00FF_F000, Broadcom's: its configuration 0x400 after it;
 * Linux's sdhci-brcmstb.c, bcm2712.dtsi; mynos-lm9z.2).
 *
 * On a Pi 3 the card's pins (GPIO 48-53) are given to it (ALT3); a Pi 4's
 * EMMC2 has the card's pins of its own. Sectors move by the CPU (PIO: the
 * data port, a word at a time), the controller polled: no DMA, no
 * interrupt. The controller is accessed a 32-bit word at a time (the
 * BCM2835's ignores narrower writes).
 */

#include <mynos.h>
#include <stddef.h>
#include "sd.h"

/* the registers, as 32-bit words */
#define ARG2       0x00
#define BLKSIZECNT 0x04
#define ARG1       0x08
#define CMDTM      0x0C
#define RESP0      0x10
#define RESP1      0x14
#define RESP2      0x18
#define RESP3      0x1C
#define DATA       0x20
#define STATUS     0x24
#define CONTROL0   0x28
#define CONTROL1   0x2C
#define INTERRUPT  0x30
#define IRPT_MASK  0x34
#define IRPT_EN    0x38
#define CONTROL2   0x3C
#define CAPS0      0x40
#define SLOTISR_VER 0xFC

#define ST_CMD_INHIBIT  (1u << 0)
#define ST_DAT_INHIBIT  (1u << 1)

#define INT_CMD_DONE    (1u << 0)
#define INT_DATA_DONE   (1u << 1)
#define INT_WRITE_RDY   (1u << 4)
#define INT_READ_RDY    (1u << 5)
#define INT_ERROR       (1u << 15)
#define INT_ERRORS      0xFFFF8000u

/* the command register's upper half: response, checks, data */
#define R_NONE   0
#define R_136    (1u << 16)
#define R_48     (2u << 16)
#define R_48B    (3u << 16)
#define C_CRC    (1u << 19)
#define C_IDX    (1u << 20)
#define C_DATA   (1u << 21)
#define CMD(N)   ((unsigned int)(N) << 24)
/* the lower half: the transfer */
#define T_BLKCNT (1u << 1)
#define T_ACMD12 (1u << 2)
#define T_READ   (1u << 4)
#define T_MULTI  (1u << 5)

static volatile unsigned int * emmc, * gpio;
static int pi4;                        /* (its GPIO's pulls are elsewhere) */
static unsigned int base_hz;
static unsigned int base_default = 250000000u;   /* (when CAPS0 says none) */
static int pi5;

#define R(OFF) emmc[(OFF) / 4]

/* the generic timer's counter (readable by programs: arch/aarch64/pit.c) */
static unsigned long counter(void)
{
  unsigned long v = 0;
#ifdef __aarch64__
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(v));
#endif
  return v;
}
void sd_udelay(unsigned int us)
{
  unsigned long f = 0, t = counter();
#ifdef __aarch64__
  __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(f));
#endif
  f = f / 1000000 * us;
  while (counter() - t < f) ;
}

/* a register written; while the card's clock is slow (identification,
   400 kHz), two of its periods after it: the BCM2835's controller loses
   a write that follows another closer than that (Linux's
   sdhci-iproc.c) */
static int slow = 1;
static void W(int off, unsigned int v)
{
  R(off) = v;
  if (slow) sd_udelay(10);
}

static void spin(int n) { while (n-- > 0) __asm__ volatile ("" ::: "memory"); }

/* the counter's ticks in us microseconds (0 without one) */
static unsigned long ticks(unsigned int us)
{
  unsigned long f = 0;
#ifdef __aarch64__
  __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(f));
#endif
  return f / 1000000 * us;
}

/* the waits below spin this long before they sleep a millisecond at a
   time: a write's end (DATA_DONE, the card busy programming) outlasted
   their 1000 reads, and each write 1 to 2 ms of sleep more, as wifid's
   frames (mynos-lm9z.10, mynos-yd80) */
#define SPIN_US 3000

/* wait until (R(off) & mask) == want, at most ms milliseconds: 0 if so */
static int wait_reg(int off, unsigned int mask, unsigned int want, int ms)
{
  unsigned long t = counter(), s = ticks(SPIN_US);
  int i;
  for (i = 0; i < 1000 || counter() - t < s; i++) if ((R(off) & mask) == want) return 0;
  for (i = 0; i < ms; i++) {
    if ((R(off) & mask) == want) return 0;
    mynos_sleep(1000);
  }
  return (R(off) & mask) == want ? 0 : -1;
}

/* the interrupt status once one of mask's bits is there (0: none
   within ms milliseconds) */
static unsigned int wait_int(unsigned int mask, int ms)
{
  unsigned long t = counter(), s = ticks(SPIN_US);
  int i;
  for (i = 0; i < 1000 || counter() - t < s; i++) if (R(INTERRUPT) & mask) return R(INTERRUPT);
  for (i = 0; i < ms; i++) {
    if (R(INTERRUPT) & mask) return R(INTERRUPT);
    mynos_sleep(1000);
  }
  return R(INTERRUPT) & mask ? R(INTERRUPT) : 0;
}

/* after an error: the statuses cleared, the command and data lines reset */
static void recover(void)
{
  W(INTERRUPT, 0xFFFFFFFF);
  W(CONTROL1, R(CONTROL1) | 6u << 24);
  wait_reg(CONTROL1, 6u << 24, 0, 100);
}

static const unsigned int resp_bits[] = { R_NONE, R_48 | C_CRC | C_IDX,
                                          R_48B | C_CRC | C_IDX, R_136 | C_CRC };

/* a command, its response waited for (not its data): 0, or -1 */
static int command(int index, unsigned int arg, int resp, unsigned int r[4])
{
  unsigned int v, cmd = CMD(index) | resp_bits[resp];
  /* (ACMD41's R3 has no CRC nor index) */
  if (index == 41) cmd &= ~(C_CRC | C_IDX);
  if (wait_reg(STATUS, ST_CMD_INHIBIT, 0, 500) < 0) return -1;
  if (resp == SD_R48B)
    if (wait_reg(STATUS, ST_DAT_INHIBIT, 0, 500) < 0) return -1;
  W(INTERRUPT, 0xFFFFFFFF);
  W(ARG1, arg);
  W(CMDTM, cmd);
  v = wait_int(INT_CMD_DONE | INT_ERROR, 500);
  if (!(v & INT_CMD_DONE) || (v & INT_ERRORS)) { recover(); return -1; }
  W(INTERRUPT, INT_CMD_DONE);
  if (resp == SD_R48B)               /* busy: the card's data line */
    wait_int(INT_DATA_DONE, 500);
  W(INTERRUPT, INT_DATA_DONE);
  r[0] = R(RESP0); r[1] = R(RESP1); r[2] = R(RESP2); r[3] = R(RESP3);
  return 0;
}

/* the card's clock: the largest at most hz (the base clock divided by
   2 N, N up to 1023) */
static int set_clock(unsigned int hz)
{
  unsigned int n = 0, c1;
  if (hz < base_hz) {
    n = (base_hz + 2 * hz - 1) / (2 * hz);
    if (n > 1023) n = 1023;
  }
  c1 = R(CONTROL1);
  c1 &= ~0x4u;                       /* the card's clock off */
  W(CONTROL1, c1);
  c1 &= ~0xFFE0u;
  c1 |= ((n & 0xFF) << 8) | ((n >> 8) << 6) | 1u;   /* the divider, the internal clock on */
  c1 = (c1 & ~0xF0000u) | (0xEu << 16);             /* the data timeout: the longest */
  W(CONTROL1, c1);
  if (wait_reg(CONTROL1, 2u, 2u, 100) < 0) return -1;   /* stable */
  W(CONTROL1, c1 | 4u);             /* the card's clock on */
  spin(10000);
  if (hz > 400000) slow = 0;
  return 0;
}

/* the pins 48-53 to the SDHCI (ALT3), CMD and DAT0-3 pulled up */
static void pins_to_sdhci(void)
{
  unsigned int f4 = gpio[0x10 / 4], f5 = gpio[0x14 / 4];
  f4 = (f4 & ~(0x3Fu << 24)) | (7u << 24) | (7u << 27);
  f5 = (f5 & ~0xFFFu) | 7u | (7u << 3) | (7u << 6) | (7u << 9);
  gpio[0x10 / 4] = f4;
  gpio[0x14 / 4] = f5;
  if (pi4) return;                   /* (the BCM2711's pulls: not these registers) */
  gpio[0x94 / 4] = 2;                /* pull-up */
  spin(1000);
  gpio[0x9C / 4] = 0x3Eu << 17;      /* GPPUDCLK1: pins 49-53 (CMD, DAT0-3) */
  spin(1000);
  gpio[0x94 / 4] = 0;
  gpio[0x9C / 4] = 0;
}

static int init(void)
{
  slow = 1;
  if (gpio) pins_to_sdhci();
  W(CONTROL1, 1u << 24);            /* the controller reset */
  if (wait_reg(CONTROL1, 7u << 24, 0, 100) < 0) return -1;
  W(CONTROL0, 0xF00);               /* the bus's power: 3.3 V, on */
  W(CONTROL2, 0);
  W(IRPT_EN, 0);                    /* no interrupt signalled: polled */
  W(IRPT_MASK, 0xFFFFFFFF);         /* every status kept */
  base_hz = ((R(CAPS0) >> 8) & 0xFF) * 1000000u;
  if (base_hz == 0) base_hz = base_default;   /* (not said: the Pi's most) */
  if (set_clock(400000) < 0) return -1;
  spin(100000);
  return 0;
}

static void wide(void)
{
  W(CONTROL0, R(CONTROL0) | 2u);
}

/* count blocks of size bytes from arg, read into buf or written from
   it: 0, or -1 */
static int data(int write, int index, unsigned int arg, int count, unsigned int size,
                unsigned char * buf)
{
  unsigned int cmd, mode, v, *p = (unsigned int *)buf;
  int b, i;
  mode = T_BLKCNT | (write ? 0 : T_READ);
  if (count > 1) mode |= T_MULTI | T_ACMD12;
  cmd = CMD(index) | R_48 | C_CRC | C_IDX | C_DATA;
  if (wait_reg(STATUS, ST_CMD_INHIBIT | ST_DAT_INHIBIT, 0, 1000) < 0) return -1;
  W(BLKSIZECNT, ((unsigned int)count << 16) | size);
  W(INTERRUPT, 0xFFFFFFFF);
  W(ARG1, arg);
  W(CMDTM, cmd | mode);
  v = wait_int(INT_CMD_DONE | INT_ERROR, 1000);
  if (!(v & INT_CMD_DONE) || (v & INT_ERRORS)) goto fail;
  W(INTERRUPT, INT_CMD_DONE);
  for (b = 0; b < count; b++) {
    unsigned int ready = write ? INT_WRITE_RDY : INT_READ_RDY;
    v = wait_int(ready | INT_ERROR, 1000);
    if (!(v & ready) || (v & INT_ERRORS)) goto fail;
    W(INTERRUPT, ready);
    if (write) for (i = 0; i < (int)size / 4; i++) R(DATA) = *p++;
    else for (i = 0; i < (int)size / 4; i++) *p++ = R(DATA);
  }
  v = wait_int(INT_DATA_DONE | INT_ERROR, 2000);
  if (!(v & INT_DATA_DONE) || (v & INT_ERRORS)) goto fail;
  W(INTERRUPT, INT_DATA_DONE);
  return 0;
fail:
  recover();
  return -1;
}

static int transfer(int write, int index, unsigned int arg, int count, unsigned char * buf)
{
  return data(write, index, arg, count, SECTOR, buf);
}

static int read_block(int index, unsigned int arg, unsigned int len, unsigned char * buf)
{
  return data(0, index, arg, 1, len, buf);
}

/* the host's High Speed timing (CONTROL0's bit 2), except on a Pi 3's
   Arasan, which has none (Linux's SDHCI_QUIRK_NO_HISPD_BIT for the
   BCM2835) */
static int high_speed(int on)
{
  if (!pi4 && !pi5) return -1;
  W(CONTROL0, on ? R(CONTROL0) | 4u : R(CONTROL0) & ~4u);
  return 0;
}

int sdhci_map(unsigned long phys, unsigned long gpio_phys, int is_pi4)
{
  emmc = mynos_mapPhysical(phys, 1);
  gpio = gpio_phys ? mynos_mapPhysical(gpio_phys, 1) : NULL;
  pi4 = is_pi4;
  pi5 = 0;
  base_default = 250000000u;
  return emmc && (!gpio_phys || gpio) ? 0 : -1;
}

/* a Pi 5's SDIO1: the card's pins its own (SDIO_CFG_SD_PIN_SEL: the SD's,
   not the eMMC's, as Linux's sdhci_bcm2712_set_clock at an SD card's
   speeds); its clock 200 MHz (bcm2712.dtsi's clk_emmc2), CAPS0 first */
#define SDIO_CFG_CTRL       0x400        /* (the configuration's 0) */
#define SDIO_CFG_SD_PIN_SEL 0x444        /* (the configuration's 0x44) */
int sdhci_map5(unsigned long phys)
{
  if (sdhci_map(phys, 0, 1) < 0) return -1;
  pi5 = 1;
  base_default = 200000000u;
  R(SDIO_CFG_SD_PIN_SEL) = (R(SDIO_CFG_SD_PIN_SEL) & ~3u) | 2u;
  /* the card there (the Pi started from it): its presence forced, as
     Linux's cfginit_2712 does for a card it polls (SDIO_CFG_CTRL: the
     test level low, the test on), whatever the detect pin's routing */
  R(SDIO_CFG_CTRL) = (R(SDIO_CFG_CTRL) & ~(1u << 30)) | (1u << 31);
  return 0;
}

static void diag(void)
{
  mynos_log("sdhcid: SDHCI STATUS %x CONTROL0 %x CONTROL1 %x INTERRUPT %x\n",
            R(STATUS), R(CONTROL0), R(CONTROL1), R(INTERRUPT));
  if (pi5)
    mynos_log("sdhcid: CAPS0 %x (base %u Hz) CONTROL2 %x pins %x cfg %x\n",
              R(CAPS0), base_hz, R(CONTROL2), R(SDIO_CFG_SD_PIN_SEL), R(SDIO_CFG_CTRL));
}

const struct sd_host sd_sdhci = { "SDHCI", init, command, set_clock, wide, transfer, diag,
                                   read_block, high_speed };
