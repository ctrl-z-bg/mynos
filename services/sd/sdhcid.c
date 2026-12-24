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
 * sdhcid: the SD card of a Raspberry Pi (btq.7.3, btq.8, mynos-b66o.3,
 * doc/decisions/aarch64.md, choice 11), served as the block service
 * "sd0", protocol block/1, the same as ata's and vblkd's: fatfs uses
 * any. As "sd1" when the Pi started from a USB drive (/home/user is that
 * drive's).
 *
 * The card (sdcard.c) on one of its controllers (sd.h):
 * - a Pi 5's or 500's SDIO1 (0x10_00FF_F000; the RP1's bit tells a Pi 5);
 * - a Pi 4's or 400's EMMC2 (0xFE340000, the card's own pins); else its
 *   Arasan SDHCI, where QEMU's raspi4b puts the card, unless the device
 *   tree says the Wi-Fi is there;
 * - a Pi 3's or Zero 2 W's Broadcom SDHOST (0x3F202000), as on Linux, so
 *   that the Arasan SDHCI is free for the Wi-Fi (wifid); else that
 *   Arasan (0x3F300000), unless the Wi-Fi is there.
 * The kernel maps only its own Pi's devices: the others are refused.
 *
 * Elsewhere (no such controller, or not AArch64) it ends at once, with
 * code 0, as ata does without a disk.
 */

#include <string.h>
#include <mynos.h>
#include <mynos_wire.h>
#include "sd.h"

/* sd0: fatfs's /home/user when there is no other disk; sd1 when the Pi
   started from a USB drive, whose medium /home/user is then (umsd's usb0; the
   owner's choice, mynos-sf5h) */
static const char * service = "sd0";
#define PROTOCOL "block/1"

#define GPIO_PHYS 0x3F200000UL           /* a Pi 3's */
#define EMMC_PHYS 0x3F300000UL           /* a Pi 3's Arasan SDHCI */
#define GPIO4_PHYS 0xFE200000UL          /* a Pi 4's */
#define EMMC4_PHYS 0xFE300000UL          /* a Pi 4's Arasan SDHCI (the Wi-Fi's) */
#define EMMC2_PHYS 0xFE340000UL          /* a Pi 4's EMMC2 (its card's own pins) */
#define SDIO1_PHYS 0x1000FFF000UL        /* a Pi 5's SDIO1 (its card's own pins) */

static unsigned char data[MAXCOUNT * SECTOR];
static int controller;                   /* one found, card or not */

/* the card on the first controller of this Pi that has one: its host,
   or NULL */
static const struct sd_host * find_card(void)
{
#ifdef __aarch64__
  int wifi = (mynos_piDevices() & MYNOS_PI_WIFI) != 0;
  if (mynos_piDevices() & MYNOS_PI_RP1) {                  /* a Pi 5 */
    if (sdhci_map5(SDIO1_PHYS) < 0) return NULL;
    controller = 1;
    return sd_card_init(&sd_sdhci) == 0 ? &sd_sdhci : NULL;
  }
  if (sdhci_map(EMMC2_PHYS, 0, 1) == 0) {                  /* a Pi 4 */
    controller = 1;
    if (sd_card_init(&sd_sdhci) == 0) return &sd_sdhci;
    if (!wifi && sdhci_map(EMMC4_PHYS, GPIO4_PHYS, 1) == 0 && sd_card_init(&sd_sdhci) == 0)
      return &sd_sdhci;
  } else if (sdhost_map() == 0) {                          /* a Pi 3 */
    controller = 1;
    if (sd_card_init(&sd_sdhost) == 0) return &sd_sdhost;
    if (!wifi && sdhci_map(EMMC_PHYS, GPIO_PHYS, 0) == 0 && sd_card_init(&sd_sdhci) == 0)
      return &sd_sdhci;
  }
#endif
  return NULL;
}

static const wire_request_doc docs[] = {
  { 1, "info", "U", "I", "The number of sectors of the card." },
  { 1, "read", "(lba:I,count:I)", "S",
    "Read count sectors (1 to 32) from sector lba: their bytes." },
  { 0, "write", "(lba:I,bytes:S)", "U",
    "Write bytes (a whole number of sectors, up to 32) from sector lba." },
  { 0, "flush", "U", "U",
    "Nothing to do: each write is on the card when it is answered." },
};

static void serve(wire_reader * r, wire_writer * w)
{
  long long kind = wire_get_int(r), lba = 0, count = 0;
  const char * bytes = NULL;
  unsigned int blen = 0;
  if (kind == 1) { lba = wire_get_int(r); count = wire_get_int(r); }
  else if (kind == 2) { lba = wire_get_int(r); bytes = wire_get_string(r, &blen); }
  if (r->error || !wire_at_end(r) || kind < 0 || kind > 3) {
    wire_reply_error(w, "invalid: an SD card speaks " PROTOCOL);
    return;
  }
  if (kind == 0) {
    wire_reply_ok(w);
    wire_put_int(w, (long long)sd_capacity);
    return;
  }
  if (kind == 3) { wire_reply_ok(w); return; }
  if (kind == 2) {
    if (blen == 0 || blen % SECTOR) {
      wire_reply_error(w, "invalid: not a whole number of sectors");
      return;
    }
    count = blen / SECTOR;
  }
  if (count < 1 || count > MAXCOUNT || lba < 0 ||
      (unsigned long long)(lba + count) > sd_capacity) {
    wire_reply_error(w, "invalid: sectors out of range");
    return;
  }
  if (kind == 2) memcpy(data, bytes, blen);
  if (sd_card_rw(kind == 2, (unsigned long long)lba, (int)count, data) < 0) {
    wire_reply_error(w, "the card failed");
    return;
  }
  wire_reply_ok(w);
  if (kind == 1) wire_put_string(w, (const char *)data, count * SECTOR);
}

int main(void)
{
  int port;
  const struct sd_host * host;
  if (!(host = find_card())) {
    mynos_log(controller ? "sdhcid: no SD card\n"
                         : "sdhcid: no SD card controller (a Raspberry Pi's)\n");
    return MYNOS_EXIT_NO_DEVICE;
  }
  if (mynos_piDevices() & MYNOS_PI_USB_BOOT) service = "sd1";
  port = mynos_registryRegister((char *)service);
  if (port < 0) {
    mynos_log("sdhcid: cannot register (%d)\n", port);
    return 1;
  }
  mynos_log("sdhcid: SD%s card, %u sectors, as %s, on the %s%s\n",
            sd_sdhc ? "HC" : "SC", (unsigned int)sd_capacity, service, host->name,
            service[2] == '1' ? " (the Pi started from USB: /home/user is there)" : "");

  for (;;) {
    int channel = mynos_listenPort(port);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    if (channel < 0) continue;
    if (mynos_recv(channel, &msg, 0, 1000) < 0) {
      mynos_freeChannel(channel);
      continue;
    }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen)
        && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL,
                             "A block device (an SD card): sectors of 512 bytes, numbered from 0 (LBA).",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!mynos_fromSystem(channel))       /* (under the files: mynos-bn4n) */
      wire_reply_error(&w, "denied: a disk's sectors are not for a confined program");
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen))
      serve(&r, &w);
    else
      wire_reply_error(&w, "invalid: an SD card speaks " PROTOCOL);
    if (!w.error) mynos_send(channel, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(channel);
  }
  return 0;
}
