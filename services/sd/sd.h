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
 * sdhcid's parts (mynos-b66o.3): the card (sdcard.c: the SD
 * specification's commands, the same on every controller) and the
 * controllers that carry them (sdhci.c: an SDHCI, a Pi 3's Arasan or a
 * Pi 4's EMMC2; sdhost.c: the Broadcom SDHOST of a Pi 3 or Zero 2 W).
 * A controller is a struct sd_host; another (the BCM2712's) is one more.
 */

#ifndef SD_H
#define SD_H

#define SECTOR   512
#define MAXCOUNT 32

/* a command's response */
#define SD_R_NONE 0
#define SD_R48    1          /* R1, R3, R6, R7 */
#define SD_R48B   2          /* R1b: the card busy after it, on its data line */
#define SD_R136   3          /* R2: CID, CSD */

struct sd_host {
  const char * name;
  /* reset, the bus powered, the card's clock at 400 kHz: 0, or -1 */
  int (*init)(void);
  /* a command without data; its response in r[0..3], an R2 as an
     SDHCI gives it (without its CRC: the register's bit n at bit n - 8
     of r[0..3]); an R1b returns when the card is no longer busy: 0,
     or -1 */
  int (*command)(int index, unsigned int arg, int resp, unsigned int r[4]);
  /* the card's clock: the largest at most hz */
  int (*clock)(unsigned int hz);
  /* 4 data lines on the controller's side (the card told by ACMD6) */
  void (*wide)(void);
  /* a data command (17, 18, 24, 25) and its count sectors, read into or
     written from buf, then its stop (CMD12) when count > 1; returns
     when a write is on the card: 0, or -1 */
  int (*transfer)(int write, int index, unsigned int arg, int count, unsigned char * buf);
  /* its registers logged, after a failure (for a board's first tries) */
  void (*diag)(void);
  /* a command that reads one block of len bytes (CMD6's status: 64),
     into buf (32-bit aligned): 0, or -1. NULL: High Speed not tried */
  int (*read_block)(int index, unsigned int arg, unsigned int len, unsigned char * buf);
  /* the host's High Speed timing on or off: 0, or -1 if it has none */
  int (*high_speed)(int on);
};

extern const struct sd_host sd_sdhci, sd_sdhost;

/* sdhci.c: which SDHCI (its registers, and on a Pi 3 the GPIO, which
   gives it the card's pins); 0, or -1 if not mapped */
int sdhci_map(unsigned long phys, unsigned long gpio_phys, int pi4);
int sdhci_map5(unsigned long phys);
/* sdhost.c: the SDHOST and the GPIO; 0, or -1 */
int sdhost_map(void);

/* sdcard.c: the card identified on host (0, or -1); its size, its kind */
int sd_card_init(const struct sd_host * host);
int sd_card_rw(int write, unsigned long long lba, int count, unsigned char * buf);
extern unsigned long long sd_capacity;   /* sectors */
extern int sd_sdhc;                      /* block addresses (SDHC, SDXC) */
/* the card ready for data, no longer programming (CMD13), within ms
   milliseconds: 0, or -1 */
int sd_card_ready(int ms);

/* the generic timer: a busy wait of us microseconds (sdhci.c) */
void sd_udelay(unsigned int us);

#endif
