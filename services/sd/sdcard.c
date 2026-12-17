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
 * The SD card, whatever carries it (mynos-b66o.3): identified as the SD
 * specification says (CMD0, CMD8, ACMD41, CMD2, CMD3, CMD9 for its
 * size, CMD7), then 4 data lines at 25 MHz at most; then High Speed,
 * 50 MHz, when the card and the controller have it (CMD6), kept only
 * if sector 0 reads the same as at 25 MHz; its sectors read and written
 * by CMD17/18 and CMD24/25. A transfer that fails at 50 MHz: the card
 * identified again, at 25 MHz for good, and the transfer tried again.
 */

#include <string.h>

#include <mynos.h>
#include "sd.h"

unsigned long long sd_capacity;
int sd_sdhc;
static const struct sd_host * h;
static unsigned int rca;

/* where the card's identification stopped, said with the controller's
   state: -1 */
static int fail(const char * step)
{
  mynos_log("sdhcid: on the %s: %s\n", h->name, step);
  h->diag();
  return -1;
}

static int app_command(int index, unsigned int arg, int resp, unsigned int r[4])
{
  if (h->command(55, rca << 16, SD_R48, r) < 0) return -1;
  return h->command(index, arg, resp, r);
}

static int fast;                       /* High Speed, 50 MHz */

static int identify(const struct sd_host * host)
{
  unsigned int r[4], ocr = 0, csd[4];
  int i, v2;
  h = host;
  rca = 0;
  if (h->init() < 0) return fail("the controller does not start");
  h->command(0, 0, SD_R_NONE, r);
  v2 = h->command(8, 0x1AA, SD_R48, r) == 0 && (r[0] & 0xFFF) == 0x1AA;
  for (i = 0; i < 200; i++) {        /* up to 2 s for the card to be ready */
    if (app_command(41, (v2 ? 0x40000000u : 0) | 0x00FF8000u, SD_R48, r) < 0)
      return fail(v2 ? "no answer to ACMD41 (CMD8 answered)" : "no answer to CMD8 nor ACMD41: no card");
    ocr = r[0];
    if (ocr & 0x80000000u) break;
    mynos_sleep(10000);
  }
  if (!(ocr & 0x80000000u)) return fail("the card never ready (ACMD41)");
  sd_sdhc = (ocr >> 30) & 1;
  if (h->command(2, 0, SD_R136, r) < 0) return fail("no answer to CMD2");
  if (h->command(3, 0, SD_R48, r) < 0) return fail("no answer to CMD3");
  rca = r[0] >> 16;
  if (h->command(9, rca << 16, SD_R136, csd) < 0) return fail("no answer to CMD9");
  /* the CSD without its CRC: its bit n at bit n - 8 of csd[0..3] */
  if (((csd[3] >> 22) & 3) == 1)     /* version 2: C_SIZE (69:48), 512 KB units */
    sd_capacity = (unsigned long long)(((csd[1] >> 8) & 0x3FFFFF) + 1) * 1024;
  else {                             /* version 1 */
    unsigned int c_size = ((csd[2] & 3) << 10) | (csd[1] >> 22);   /* (73:62) */
    unsigned int mult = (csd[1] >> 7) & 7, bl_len = (csd[2] >> 8) & 15;
    sd_capacity = ((unsigned long long)(c_size + 1) << (mult + 2 + bl_len)) / SECTOR;
  }
  if (h->command(7, rca << 16, SD_R48B, r) < 0) return fail("no answer to CMD7");
  if (!sd_sdhc && h->command(16, SECTOR, SD_R48, r) < 0) return fail("no answer to CMD16");
  if (app_command(6, 2, SD_R48, r) == 0)    /* 4 data lines */
    h->wide();
  h->clock(25000000);
  return 0;
}

/* the card switched to High Speed (CMD6), the host's timing and clock
   to it: 0; 1 if not tried or the card has none (it stays as it was);
   -1 when something failed (*why), the card in a state not known */
static int high_speed(const char ** why)
{
  unsigned int st[16], s0[SECTOR / 4], s1[SECTOR / 4];
  unsigned char * b = (unsigned char *)st;
  if (!h->read_block || !h->high_speed || h->high_speed(0) < 0) return 1;
  *why = "sector 0 not read at 25 MHz";
  if (h->transfer(0, 17, 0, 1, (unsigned char *)s0) < 0) return -1;
  /* CMD6, mode 1 (switch): function group 1 (the access mode) to 1
     (High Speed), the others as they are; its status's 512 bits, the
     group's function in bits 379:376 (15: the switch refused) */
  *why = "no answer to CMD6";
  if (h->read_block(6, 0x80FFFFF1u, 64, b) < 0) return -1;
  if ((b[16] & 0xF) != 1) return 1;
  sd_udelay(10);                     /* (in effect 8 clocks after the status) */
  h->high_speed(1);
  *why = "no 50 MHz clock";
  if (h->clock(50000000) < 0) return -1;
  *why = "sector 0 not read at 50 MHz";
  if (h->transfer(0, 17, 0, 1, (unsigned char *)s1) < 0) return -1;
  *why = "sector 0 read differently at 50 MHz";
  if (memcmp(s0, s1, SECTOR)) return -1;
  return 0;
}

int sd_card_init(const struct sd_host * host)
{
  const char * why = "";
  int r;
  if (identify(host) < 0) return -1;
  r = high_speed(&why);
  if (r == 0) {
    fast = 1;
    mynos_log("sdhcid: the card at 50 MHz (High Speed)\n");
    return 0;
  }
  if (r > 0) return 0;
  mynos_log("sdhcid: High Speed failed (%s): the card again at 25 MHz\n", why);
  return identify(host);
}

int sd_card_rw(int write, unsigned long long lba, int count, unsigned char * buf)
{
  static int said = 0;
  int index = write ? (count > 1 ? 25 : 24) : (count > 1 ? 18 : 17);
  unsigned int arg = (unsigned int)(sd_sdhc ? lba : lba * SECTOR);
  if (h->transfer(write, index, arg, count, buf) == 0)
    return 0;
  if (fast) {
    fast = 0;
    mynos_log("sdhcid: CMD%d of %d sectors at %u failed at 50 MHz: the card again at 25 MHz\n",
              index, count, (unsigned int)lba);
    if (identify(h) == 0 && h->transfer(write, index, arg, count, buf) == 0)
      return 0;
  }
  if (said < 3) {                    /* the first failures, with the controller's state */
    said++;
    mynos_log("sdhcid: on the %s: CMD%d of %d sectors at %u failed\n", h->name, index, count,
              (unsigned int)lba);
    h->diag();
  }
  return -1;
}

/* the card's status (CMD13) until it is ready for data and no longer
   programming, at most ms milliseconds: 0, or -1 (sdhost.c: R1b and
   writes) */
int sd_card_ready(int ms)
{
  unsigned int r[4];
  int i;
  for (i = 0; i <= ms; i++) {
    if (h->command(13, rca << 16, SD_R48, r) == 0 &&
        (r[0] & (1u << 8)) && ((r[0] >> 9) & 0xF) != 7)
      return 0;
    if (i < 10) sd_udelay(100); else mynos_sleep(1000);
  }
  return -1;
}
