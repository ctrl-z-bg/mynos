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
 * The SDIO of a Raspberry Pi 4's or 400's Wi-Fi (btq.9, doc/decisions/
 * wifi.md): the BCM2711's first SDHCI, Arasan's ("mmcnr", 0xFE300000;
 * the SD card is on the other, EMMC2: sdhcid), wired to the Wi-Fi chip by
 * GPIO 34-39 (their function ALT3, CMD and DAT0-3 pulled up). The chip's
 * power is the firmware's GPIO expander's line 1, WL_ON (the mailbox).
 *
 * A Pi 5's or 500's (mynos-lm9z.5): the BCM2712's SDIO2 (0x10_0110_0000,
 * Broadcom's SDHCI as the SD card's SDIO1, its configuration 0x400 after
 * it), wired by GPIO 30-35 (function sd2; CMD and DAT0-3 pulled up),
 * whose multiplexer is laid out otherwise on the C0 and the D0 (Linux's
 * pinctrl-bcm2712.c); WL_ON the BCM2712's GPIO 28 (its "gio" block,
 * gpio-brcmstb.c's registers), as bcm2712-rpi-5-b.dts says.
 *
 * A Zero 2 W's (mynos-b66o.4) is the same Arasan in a BCM2837 (0x3F300000:
 * the SD card on the SDHOST, sdhcid), on the same pins, whose pulls are the
 * BCM2835's (GPPUD and GPPUDCLK); WL_ON is the processor's GPIO 41 (the
 * device tree's line names: WL_ON, BT_ON, WIFI_CLK on 41-43), the chip's
 * 32 kHz clock GPCLK2 on GPIO 43 (ALT0), both set by the firmware at boot:
 * the chip is turned off and on again, as Linux's mmc-pwrseq-simple does.
 *
 * The controller is driven as sdhcid drives the same one on a Pi 3: a
 * 32-bit word at a time, polled, the data through its port (PIO), a write
 * followed by two of the card's clock periods while that clock is slow.
 * The card is an SDIO one: CMD5 for its conditions, CMD3, CMD7, then
 * CMD52 (a byte of a function's space) and CMD53 (bytes or blocks) only;
 * its common registers (function 0's CCCR) set 4 data lines, its
 * functions enabled and their block sizes set (1: 64 bytes, the
 * backplane; 2: 512, the frames).
 *
 * The backplane (the chip's cores' registers and RAM, 32-bit addresses)
 * is reached through function 1: a window of 32 KB whose base is set in
 * three of its registers, its offset in the access's address, with the
 * flag for 4-byte accesses.
 */

#include <string.h>
#include <mynos.h>
#include "sdio.h"

/* the board, set before sdio_init: a BCM2837 (a Zero 2 W) */
int sdio_bcm2837;
#define GPIO_PHYS (sdio_bcm2837 ? 0x3F200000UL : 0xFE200000UL)
#define MMC_PHYS  (sdio_bcm2837 ? 0x3F300000UL : 0xFE300000UL)
/* a Pi 5's */
#define SDIO2_PHYS   0x1001100000UL
#define PINCTRL_PAGE 0x107D504000UL       /* its pin multiplexer at 0x100 */
#define GIO_PAGE     0x107D508000UL       /* its GPIO at 0x500 */

/* the controller's registers, as 32-bit words (sdhcid's names) */
#define BLKSIZECNT 0x04
#define ARG1       0x08
#define CMDTM      0x0C
#define RESP0      0x10
#define DATA       0x20
#define STATUS     0x24
#define CONTROL0   0x28
#define CONTROL1   0x2C
#define INTERRUPT  0x30
#define IRPT_MASK  0x34
#define IRPT_EN    0x38
#define CONTROL2   0x3C
#define CAPS0      0x40

#define ST_CMD_INHIBIT  (1u << 0)
#define ST_DAT_INHIBIT  (1u << 1)
#define INT_CMD_DONE    (1u << 0)
#define INT_DATA_DONE   (1u << 1)
#define INT_WRITE_RDY   (1u << 4)
#define INT_READ_RDY    (1u << 5)
#define INT_ERROR       (1u << 15)
#define INT_ERRORS      0xFFFF8000u

#define R_NONE   0
#define R_48     (2u << 16)
#define R_48B    (3u << 16)
#define C_CRC    (1u << 19)
#define C_IDX    (1u << 20)
#define C_DATA   (1u << 21)
#define CMD(N)   ((unsigned int)(N) << 24)
#define T_BLKCNT (1u << 1)
#define T_READ   (1u << 4)
#define T_MULTI  (1u << 5)

static volatile unsigned int * mmc, * gpio;
static volatile unsigned int * gio;       /* a Pi 5's GPIO (bank 0) */
static int pi5;
static unsigned int base_hz, bus_hz, rca;
static int blksz[3] = { 64, 64, 512 };

#define R(OFF) mmc[(OFF) / 4]

/* ---- time ---- */

static unsigned long counter(void)
{
  unsigned long v = 0;
#ifdef __aarch64__
  __asm__ volatile ("isb; mrs %0, cntvct_el0" : "=r"(v));
#endif
  return v;
}

static void udelay(unsigned int us)
{
  unsigned long f = 0, t = counter();
#ifdef __aarch64__
  __asm__ volatile ("mrs %0, cntfrq_el0" : "=r"(f));
#endif
  f = f / 1000000 * us;
  while (counter() - t < f) ;
}

/* ---- the board's firmware ---- */

int pi_property(unsigned int tag, const unsigned int * in, int nin, unsigned int * out, int nout)
{
  unsigned int b[32] __attribute__((aligned(16)));
  int n = nin > nout ? nin : nout, i;
  if (n > 24) return -1;
  memset(b, 0, sizeof b);
  b[0] = (unsigned int)(6 + n) * 4;
  b[2] = tag;
  b[3] = (unsigned int)n * 4;
  b[4] = (unsigned int)nin * 4;
  for (i = 0; i < nin; i++) b[5 + i] = in[i];
  if (mynos_piFirmware(b, (int)b[0]) != 0 || !(b[4] & 0x80000000u)) return -1;
  for (i = 0; i < nout; i++) out[i] = b[5 + i];
  return 0;
}

/* ---- the controller ---- */

static int slow = 1;
static void W(int off, unsigned int v)
{
  R(off) = v;
  if (slow) udelay(10);
}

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
   time: a frame's write (1536 bytes at 25 MHz, the chip then busy) took
   longer than their 1000 reads, and each one 1 to 2 ms of sleep: the
   Pi 500 sent 0.45 MB/s, 1.85 ms in each full frame's write
   (mynos-lm9z.10) */
#define SPIN_US 3000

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

unsigned long sdio_errors;

static void recover(void)
{
  sdio_errors++;
  W(INTERRUPT, 0xFFFFFFFF);
  W(CONTROL1, R(CONTROL1) | 6u << 24);
  wait_reg(CONTROL1, 6u << 24, 0, 100);
}

static int command(unsigned int cmd, unsigned int arg)
{
  unsigned int v;
  if (wait_reg(STATUS, ST_CMD_INHIBIT, 0, 500) < 0) return -1;
  if ((cmd & R_48B) == R_48B || (cmd & C_DATA))
    if (wait_reg(STATUS, ST_DAT_INHIBIT, 0, 500) < 0) return -1;
  W(INTERRUPT, 0xFFFFFFFF);
  W(ARG1, arg);
  W(CMDTM, cmd);
  v = wait_int(INT_CMD_DONE | INT_ERROR, 500);
  if (!(v & INT_CMD_DONE) || (v & INT_ERRORS)) { recover(); return -1; }
  W(INTERRUPT, INT_CMD_DONE);
  if ((cmd & R_48B) == R_48B) wait_int(INT_DATA_DONE, 500);
  W(INTERRUPT, INT_DATA_DONE);
  return 0;
}

static int set_clock(unsigned int hz)
{
  unsigned int n = 0, c1;
  if (hz < base_hz) {
    n = (base_hz + 2 * hz - 1) / (2 * hz);
    if (n > 1023) n = 1023;
  }
  c1 = R(CONTROL1);
  c1 &= ~0x4u;
  W(CONTROL1, c1);
  c1 &= ~0xFFE0u;
  c1 |= ((n & 0xFF) << 8) | ((n >> 8) << 6) | 1u;
  c1 = (c1 & ~0xF0000u) | (0xEu << 16);
  W(CONTROL1, c1);
  if (wait_reg(CONTROL1, 2u, 2u, 100) < 0) return -1;
  W(CONTROL1, c1 | 4u);
  udelay(100);
  bus_hz = n ? base_hz / (2 * n) : base_hz;
  return 0;
}

/* a BCM2835's pulls (GPPUD 0x94, GPPUDCLK1 0x9C: pins 32-53): mode 0
   none, 2 up, for the pins of mask (bit 0: pin 32) */
static void pull_2835(unsigned int mode, unsigned int mask)
{
  gpio[0x94 / 4] = mode;
  udelay(5);
  gpio[0x9C / 4] = mask;
  udelay(5);
  gpio[0x94 / 4] = 0;
  gpio[0x9C / 4] = 0;
}

/* GPIO 34-39 to the SDHCI (ALT3); 35-39 (CMD, DAT0-3) pulled up, 34 (the
   clock) not (the BCM2711's pull registers: two bits a pin, 1 up) */
static void pins(void)
{
  unsigned int f3 = gpio[0x0C / 4], pull;
  int p;
  for (p = 34; p <= 39; p++) f3 = (f3 & ~(7u << ((p - 30) * 3))) | 7u << ((p - 30) * 3);
  gpio[0x0C / 4] = f3;
  if (sdio_bcm2837) {
    pull_2835(0, 1u << (34 - 32));
    pull_2835(2, 0x1Fu << (35 - 32));
    return;
  }
  pull = gpio[0xEC / 4];
  for (p = 34; p <= 39; p++) {
    pull &= ~(3u << ((p - 32) * 2));
    if (p != 34) pull |= 1u << ((p - 32) * 2);
  }
  gpio[0xEC / 4] = pull;
}

/* a Pi 5's: GPIO 30-35 to SDIO2 (function sd2), 31-35 (CMD, DAT0-3)
   pulled up, 30 (the clock) not. Each pin's multiplexer's register (4
   bits a pin) and pad's (2 bits: 0 none, 2 up), the function's number,
   as pinctrl-bcm2712.c's tables say for the C0 and the D0 */
static void pins5(void)
{
  static const unsigned char c0[6][5] = {     /* mux reg, bit; pad reg, bit; fsel */
    { 3, 24, 9, 14, 4 }, { 3, 28, 9, 16, 4 }, { 4, 0, 9, 18, 4 },
    { 4, 4, 9, 20, 3 }, { 4, 8, 9, 22, 4 }, { 4, 12, 9, 24, 3 } };
  static const unsigned char d0[6][5] = {
    { 2, 24, 5, 24, 1 }, { 2, 28, 5, 26, 1 }, { 3, 0, 5, 28, 1 },
    { 3, 4, 6, 0, 1 }, { 3, 8, 6, 2, 1 }, { 3, 12, 6, 4, 1 } };
  const unsigned char (*t)[5] = (mynos_piDevices() & MYNOS_PI_BCM2712D0) ? d0 : c0;
  volatile unsigned int * pc = gpio + 0x100 / 4;
  int p;
  for (p = 0; p < 6; p++) {
    pc[t[p][0]] = (pc[t[p][0]] & ~(0xFu << t[p][1])) | (unsigned int)t[p][4] << t[p][1];
    pc[t[p][2]] = (pc[t[p][2]] & ~(3u << t[p][3])) | (p ? 2u : 0u) << t[p][3];
  }
}

/* WL_ON: a Pi 4's the expander's line 1, the firmware's GPIO 129; a Pi
   5's its GPIO 28 (gio's bank 0: DATA 0x04, IODIR 0x08, 0 an output); on
   a BCM2837 the processor's GPIO 41 (an output: GPFSEL4's bits 3-5;
   GPSET1, GPCLR1), and the chip's 32 kHz clock on GPIO 43 (GPCLK2, ALT0:
   GPFSEL4's bits 9-11) */
static int wl_on(int on)
{
  unsigned int b[8] __attribute__((aligned(16))) =
    { sizeof b, 0, 0x00038041, 8, 8, 128 + 1, on ? 1u : 0u, 0 };
  if (pi5) {
    volatile unsigned int * g = gio + 0x500 / 4;
    g[1] = on ? g[1] | 1u << 28 : g[1] & ~(1u << 28);
    g[2] &= ~(1u << 28);
    return 0;
  }
  if (sdio_bcm2837) {
    unsigned int f4 = gpio[0x10 / 4];
    static int said;
    if (!said++)
      mynos_log("wifid: GPIO 41 (WL_ON) %s, function %u; GPIO 43 (WIFI_CLK) function %u\n",
                (gpio[0x38 / 4] >> 9) & 1 ? "high" : "low", (f4 >> 3) & 7, (f4 >> 9) & 7);
    f4 = (f4 & ~(7u << 3)) | (1u << 3);
    f4 = (f4 & ~(7u << 9)) | (4u << 9);
    gpio[0x10 / 4] = f4;
    gpio[(on ? 0x20 : 0x2C) / 4] = 1u << (41 - 32);
    return 0;
  }
  /* (the firmware answers 0 in the line's place, and leaves the tag's
     response bit, which pi_property wants, clear: seen on a Pi 400) */
  return mynos_piFirmware(b, sizeof b) == 0 && b[5] == 0 ? 0 : -1;
}

/* ---- the card's commands ---- */

int sdio_byte(int fn, unsigned int addr, int value)
{
  unsigned int arg = (unsigned int)fn << 28 | (addr & 0x1FFFF) << 9, r;
  if (value >= 0) arg |= 1u << 31 | (unsigned int)(value & 0xFF);
  if (command(CMD(52) | R_48 | C_CRC | C_IDX, arg) < 0) return -1;
  r = R(RESP0);
  if (r & 0xCB00) return -1;          /* CRC, illegal, error, function, range */
  return value >= 0 ? 0 : (int)(r & 0xFF);
}

int sdio_ext(int write, int fn, unsigned int addr, void * buf, int len)
{
  unsigned int * p = buf, cmd, arg, v;
  int block = len > blksz[fn], size = block ? blksz[fn] : len, n = block ? len / size : 1, b, i;
  if (len <= 0 || (len & 3) || (block && len % size) || n > 511) return -1;
  arg = (write ? 1u << 31 : 0) | (unsigned int)fn << 28 | (block ? 1u << 27 : 0) | 1u << 26 |
        (addr & 0x1FFFF) << 9 | (unsigned int)(block ? n : (len == 512 ? 0 : len));
  cmd = CMD(53) | R_48 | C_CRC | C_IDX | C_DATA | T_BLKCNT | (write ? 0 : T_READ) |
        (n > 1 ? T_MULTI : 0);
  if (wait_reg(STATUS, ST_CMD_INHIBIT | ST_DAT_INHIBIT, 0, 1000) < 0) return -1;
  W(BLKSIZECNT, (unsigned int)n << 16 | (unsigned int)size);
  W(INTERRUPT, 0xFFFFFFFF);
  W(ARG1, arg);
  W(CMDTM, cmd);
  v = wait_int(INT_CMD_DONE | INT_ERROR, 1000);
  if (!(v & INT_CMD_DONE) || (v & INT_ERRORS) || (R(RESP0) & 0xCB00)) goto fail;
  W(INTERRUPT, INT_CMD_DONE);
  for (b = 0; b < n; b++) {
    unsigned int ready = write ? INT_WRITE_RDY : INT_READ_RDY;
    v = wait_int(ready | INT_ERROR, 1000);
    if (!(v & ready) || (v & INT_ERRORS)) goto fail;
    W(INTERRUPT, ready);
    if (write) for (i = 0; i < size / 4; i++) R(DATA) = *p++;
    else for (i = 0; i < size / 4; i++) *p++ = R(DATA);
  }
  v = wait_int(INT_DATA_DONE | INT_ERROR, 1000);
  if (!(v & INT_DATA_DONE) || (v & INT_ERRORS)) goto fail;
  W(INTERRUPT, INT_DATA_DONE);
  return 0;
fail:
  recover();
  return -1;
}

int sdio_enable(int fn, int ms)
{
  int e = sdio_byte(0, 0x02, -1), i, r;
  if (e < 0 || sdio_byte(0, 0x02, e | 1 << fn) < 0) return -1;
  for (i = 0; i < ms; i++) {
    r = sdio_byte(0, 0x03, -1);
    if (r >= 0 && (r & 1 << fn)) return 0;
    mynos_sleep(1000);
  }
  return -1;
}

int sdio_init(void)
{
  unsigned int ocr = 0, clk_in[2] = { 1, 0 }, clk[2];
  int i, f, v;
  pi5 = (mynos_piDevices() & MYNOS_PI_RP1) != 0;
  gpio = mynos_mapPhysical(pi5 ? PINCTRL_PAGE : GPIO_PHYS, 1);
  mmc = mynos_mapPhysical(pi5 ? SDIO2_PHYS : MMC_PHYS, 1);
  if (pi5) gio = mynos_mapPhysical(GIO_PAGE, 1);
  if (!gpio || !mmc || (pi5 && !gio)) { mynos_log("wifid: cannot map the SDHCI\n"); return -1; }
  if (pi5) {
    /* SDIO_CFG: the SD's pins (SD_PIN_SEL), the card there (it is
       soldered: SDCD_N_TEST_EN, its level low), as sdhcid's SDIO1 */
    R(0x444) = (R(0x444) & ~3u) | 2u;
    R(0x400) = (R(0x400) & ~(1u << 30)) | (1u << 31);
  }
  /* the chip off, the pins, the chip on (as Linux's mmc-pwrseq-simple) */
  {
    int off = wl_on(0), on;
    if (pi5) pins5(); else pins();
    mynos_sleep(20000);
    on = wl_on(1);
    mynos_sleep(150000);
    if (off < 0 || on < 0)
      mynos_log("wifid: the firmware did not set WL_ON (off: %s, on: %s)\n",
                off < 0 ? "refused" : "done", on < 0 ? "refused" : "done");
  }
  /* the controller: reset, powered (3.3 V), the card detected whatever
     its pin says (it is soldered), polled, 400 kHz */
  W(CONTROL1, 1u << 24);
  if (wait_reg(CONTROL1, 7u << 24, 0, 100) < 0) { mynos_log("wifid: SDHCI reset failed\n"); return -1; }
  W(CONTROL0, 0xF00 | 0xC0);
  W(CONTROL2, 0);
  W(IRPT_EN, 0);
  W(IRPT_MASK, 0xFFFFFFFF);
  base_hz = 0;
  if (!pi5 && pi_property(0x00030002, clk_in, 2, clk, 2) == 0 && clk[0] == 1) base_hz = clk[1];
  if (base_hz == 0) base_hz = ((R(CAPS0) >> 8) & 0xFF) * 1000000u;
  if (base_hz == 0) base_hz = pi5 ? 200000000u : 250000000u;   /* (a Pi 5's: clk_emmc2) */
  if (set_clock(400000) < 0) { mynos_log("wifid: SDHCI clock not stable\n"); return -1; }
  mynos_sleep(10000);
  /* the card: CMD0, CMD5 until ready, CMD3, CMD7 */
  command(CMD(0) | R_NONE, 0);
  if (command(CMD(5) | R_48, 0) < 0) {
    mynos_log("wifid: no SDIO card answers CMD5 (base clock %u Hz)\n", base_hz);
    return -1;
  }
  ocr = R(RESP0);
  for (i = 0; i < 100; i++) {
    if (command(CMD(5) | R_48, ocr & 0x00FFFF00u) < 0) return -1;
    if (R(RESP0) & 0x80000000u) break;
    mynos_sleep(10000);
  }
  if (!(R(RESP0) & 0x80000000u)) { mynos_log("wifid: the card never ready (%08x)\n", R(RESP0)); return -1; }
  f = (int)(R(RESP0) >> 28) & 7;
  if (command(CMD(3) | R_48 | C_CRC | C_IDX, 0) < 0) return -1;
  rca = R(RESP0) >> 16;
  if (command(CMD(7) | R_48B | C_CRC | C_IDX, rca << 16) < 0) return -1;
  /* 4 data lines, 25 MHz */
  v = sdio_byte(0, 0x07, -1);
  if (v < 0 || sdio_byte(0, 0x07, (v & ~3) | 2) < 0) return -1;
  W(CONTROL0, R(CONTROL0) | 2u);
  set_clock(25000000);
  slow = 0;
  /* the block sizes: function 1's 64, function 2's 512 (their FBRs) */
  if (sdio_byte(0, 0x110, 64) < 0 || sdio_byte(0, 0x111, 0) < 0 ||
      sdio_byte(0, 0x210, 0) < 0 || sdio_byte(0, 0x211, 2) < 0) {
    mynos_log("wifid: cannot set the block sizes\n");
    return -1;
  }
  if (sdio_enable(1, 1000) < 0) { mynos_log("wifid: function 1 never ready\n"); return -1; }
  mynos_log("wifid: SDIO card, %d functions, RCA %04x, base clock %u Hz\n", f, rca, base_hz);
  return 0;
}

/* high speed: 50 MHz at most, the card told by its CCCR's bus speed select
   (0x13: SHS it can, EHS on), as Linux's mmc core does for a card that can.
   A Pi 5's controller has a high speed bit (CONTROL0's bit 2: the SD
   card's, the same controller, runs so: mynos-yd80); a Pi 4's here is the
   older one, not its SD card's, and has none: Linux's bcm2835-mmc.c leaves
   the bit 0 (NO_HISPD_BIT), only the clock faster, 250 MHz / 6 = 41.7
   (mynos-i1lk). The BCM2837's is the same one, not tried. on 0: back to
   25 MHz. 1 done, 0 not for this card or controller, -1 refused */
int sdio_high_speed(int on)
{
  int v;
  if (sdio_bcm2837) return 0;
  v = sdio_byte(0, 0x13, -1);
  if (v < 0 || !(v & 1)) return 0;
  if (on) {
    if (sdio_byte(0, 0x13, v | 2) < 0) return -1;
    if (pi5) W(CONTROL0, R(CONTROL0) | 4u);
    if (set_clock(50000000) < 0) return -1;
  } else {
    set_clock(25000000);
    if (pi5) W(CONTROL0, R(CONTROL0) & ~4u);
    sdio_byte(0, 0x13, v & ~2);
  }
  return 1;
}

unsigned int sdio_clock(void)
{
  return bus_hz;
}

/* ---- the backplane ---- */

static unsigned int window = 0xFFFFFFFF;

static int set_window(unsigned int addr)
{
  unsigned int w = addr & ~0x7FFFu;
  if (w == window) return 0;
  if (sdio_byte(1, SB_ADDRLOW, (int)(w >> 8) & 0x80) < 0 ||
      sdio_byte(1, SB_ADDRMID, (int)(w >> 16) & 0xFF) < 0 ||
      sdio_byte(1, SB_ADDRHIGH, (int)(w >> 24) & 0xFF) < 0) {
    window = 0xFFFFFFFF;
    return -1;
  }
  window = w;
  return 0;
}

int bp_read32(unsigned int addr, unsigned int * v)
{
  if (set_window(addr) < 0) return -1;
  return sdio_ext(0, 1, (addr & 0x7FFF) | 0x8000, v, 4);
}

int bp_write32(unsigned int addr, unsigned int v)
{
  if (set_window(addr) < 0) return -1;
  return sdio_ext(1, 1, (addr & 0x7FFF) | 0x8000, &v, 4);
}

/* bytes to or from the backplane: within a window each piece, in blocks
   of 64 then the rest in one byte-mode access */
static int bp_rw(int write, unsigned int addr, unsigned char * buf, int len)
{
  while (len > 0) {
    int n = 0x8000 - (int)(addr & 0x7FFF);
    if (n > len) n = len;
    if (n > 64 * 32) n = 64 * 32;
    if (n >= 64) n &= ~63;
    if (set_window(addr) < 0 || sdio_ext(write, 1, (addr & 0x7FFF) | 0x8000, buf, n) < 0)
      return -1;
    addr += (unsigned int)n;
    buf += n;
    len -= n;
  }
  return 0;
}

int bp_write(unsigned int addr, const void * buf, int len)
{
  return bp_rw(1, addr, (unsigned char *)buf, len);
}

int bp_read(unsigned int addr, void * buf, int len)
{
  return bp_rw(0, addr, buf, len);
}
