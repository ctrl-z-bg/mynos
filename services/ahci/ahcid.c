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
 * ahcid (mynos-gx3x.4): a PC's SATA disk through its AHCI controller, as
 * the block service "ahci0", protocol block/1 (mynos-lib/ocaml/block.mli),
 * read-only: writes are refused. Most PCs' disks are SATA behind AHCI, a
 * standard interface (the BMAX Y11's SSD: PCI 00:12.0, 8086:31e3); its
 * disk holds another system (Windows), which MyNOS reads and never
 * writes. fatfs does not look for ahci0: the SSD is never /home/user.
 *
 * Polled, one command at a time: the controller found by its class
 * (01.06.01) on any bus, asked of the firmware (BIOS/OS handoff), in
 * AHCI's mode; the first port with a SATA disk; its command list and
 * received FISes in DMA memory; IDENTIFY DEVICE (its size, its model),
 * then READ DMA EXT, up to 32 sectors at a time. Without a controller or
 * a disk it ends at once, with code 0 (init does not start it again).
 */

#include <string.h>
#include <stdio.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_virtio.h>

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

#define SERVICE  "ahci0"
#define PROTOCOL "block/1"
#define SECTOR   512
#define MAXCOUNT 32

/* the HBA's registers, and a port's (0x100 + 0x80 n) */
#define CAP      0x00
#define GHC      0x04
#define PI       0x0C
#define CAP2     0x24
#define BOHC     0x28
#define P_CLB    0x00
#define P_CLBU   0x04
#define P_FB     0x08
#define P_FBU    0x0C
#define P_IS     0x10
#define P_IE     0x14
#define P_CMD    0x18
#define P_TFD    0x20
#define P_SIG    0x24
#define P_SSTS   0x28
#define P_SERR   0x30
#define P_CI     0x38

static volatile unsigned char * abar;
static volatile unsigned char * port;          /* the disk's port's registers */
static unsigned char * mem;                    /* DMA: the command list, the FISes, the table, the data */
static unsigned long mem_bus;
static unsigned long long capacity;

#define R(b, o) (*(volatile unsigned int *)((b) + (o)))

/* in mem: the command list (1 KB), the received FISes (256 B), one
   command table (the FIS, then one PRD at 0x80), the data (16 KB) */
#define CL_OFF   0x0000
#define FB_OFF   0x0400
#define CT_OFF   0x0800
#define DATA_OFF 0x1000

static void wait_clear(volatile unsigned char * b, int reg, unsigned int bits, int ms)
{
  int i;
  for (i = 0; i < ms * 10 && (R(b, reg) & bits); i++) mynos_sleep(100);
}

static int find(int * bus, int * dev, int * fn)
{
  int b, d, f;
  for (b = 0; b < 256; b++)
    for (d = 0; d < 32; d++)
      for (f = 0; f < 8; f++) {
        unsigned int id = pci_read32(b, d, f, 0);
        if ((id & 0xFFFF) == 0xFFFF || id == 0) { if (f == 0) break; continue; }
        if ((pci_read32(b, d, f, 8) >> 8) == 0x010601) { *bus = b; *dev = d; *fn = f; return 0; }
        if (f == 0 && !((pci_read32(b, d, 0, 12) >> 16) & 0x80)) break;
      }
  return -1;
}

/* one command: the FIS's command, its LBA and count, the data's bytes
   (into mem's data): 0, or -1 */
static int command(int cmd, unsigned long long lba, int count, int bytes)
{
  unsigned int * hdr = (unsigned int *)(mem + CL_OFF);
  unsigned char * fis = mem + CT_OFF;
  unsigned int * prd = (unsigned int *)(mem + CT_OFF + 0x80);
  unsigned long ct = mem_bus + CT_OFF, data = mem_bus + DATA_OFF;
  int i;
  memset(fis, 0, 0x80 + 16);
  fis[0] = 0x27;                                /* host to device, */
  fis[1] = 0x80;                                /* a command */
  fis[2] = (unsigned char)cmd;
  fis[4] = (unsigned char)lba; fis[5] = (unsigned char)(lba >> 8); fis[6] = (unsigned char)(lba >> 16);
  fis[7] = 0x40;                                /* LBA */
  fis[8] = (unsigned char)(lba >> 24); fis[9] = (unsigned char)(lba >> 32); fis[10] = (unsigned char)(lba >> 40);
  fis[12] = (unsigned char)count; fis[13] = (unsigned char)(count >> 8);
  prd[0] = (unsigned int)data; prd[1] = (unsigned int)((unsigned long long)data >> 32);
  prd[2] = 0; prd[3] = (unsigned int)(bytes - 1);
  hdr[0] = 5 | (1u << 16);                      /* the FIS's 5 dwords, one PRD; a read */
  hdr[1] = 0;
  hdr[2] = (unsigned int)ct; hdr[3] = (unsigned int)((unsigned long long)ct >> 32);
  R(port, P_IS) = 0xFFFFFFFF;
  wait_clear(port, P_TFD, 0x88, 1000);          /* not busy */
  R(port, P_CI) = 1;
  for (i = 0; i < 50000; i++) {                 /* 5 s at most */
    if (!(R(port, P_CI) & 1)) break;
    if (R(port, P_IS) & (1u << 30)) break;      /* a task file error */
    mynos_sleep(100);
  }
  if ((R(port, P_CI) & 1) || (R(port, P_TFD) & 1) || (R(port, P_IS) & (1u << 30))) {
    mynos_log("ahcid: command %02x at %llu failed (TFD %08x, IS %08x)\n", cmd, lba,
              R(port, P_TFD), R(port, P_IS));
    return -1;
  }
  return 0;
}

static int start(void)
{
  int bus, dev, fn, n;
  unsigned int pi, i;
  unsigned long bar;
  if (find(&bus, &dev, &fn) < 0) { mynos_log("ahcid: no AHCI controller\n"); return -2; }
  pci_write32(bus, dev, fn, 4, pci_read32(bus, dev, fn, 4) | 0x6);   /* memory, bus master */
  bar = pci_read32(bus, dev, fn, 0x24) & ~0xFu;                        /* ABAR, BAR5 */
  abar = mynos_mapPhysical(bar, 2);
  if (!abar) { mynos_log("ahcid: the controller at %lx: not mapped\n", bar); return -1; }
  /* the firmware gives it up (BIOS/OS handoff), AHCI's mode */
  if (R(abar, CAP2) & 1) {
    R(abar, BOHC) |= 2;
    wait_clear(abar, BOHC, 1, 2000);
  }
  R(abar, GHC) |= 1u << 31;
  pi = R(abar, PI);
  for (i = 0, n = -1; i < 32 && n < 0; i++) {
    volatile unsigned char * p = abar + 0x100 + 0x80 * i;
    if (!(pi & (1u << i))) continue;
    if ((R(p, P_SSTS) & 0xF) == 3 && R(p, P_SIG) == 0x00000101) { n = (int)i; port = p; }
  }
  if (n < 0) { mynos_log("ahcid: AHCI %02x:%02x.%x, no SATA disk\n", bus, dev, fn); return -1; }
  mem = mynos_dmaAlloc(5, &mem_bus);
  if (!mem) { mynos_log("ahcid: no DMA memory\n"); return -1; }
  memset(mem, 0, 5 * 4096);
  /* the port stopped, its lists ours, started */
  R(port, P_CMD) &= ~1u;                         /* ST */
  wait_clear(port, P_CMD, 1u << 15, 500);        /* CR */
  R(port, P_CMD) &= ~(1u << 4);                  /* FRE */
  wait_clear(port, P_CMD, 1u << 14, 500);        /* FR */
  R(port, P_CLB) = (unsigned int)(mem_bus + CL_OFF); R(port, P_CLBU) = (unsigned int)((unsigned long long)(mem_bus + CL_OFF) >> 32);
  R(port, P_FB) = (unsigned int)(mem_bus + FB_OFF); R(port, P_FBU) = (unsigned int)((unsigned long long)(mem_bus + FB_OFF) >> 32);
  R(port, P_SERR) = 0xFFFFFFFF;
  R(port, P_IS) = 0xFFFFFFFF;
  R(port, P_IE) = 0;                             /* (polled) */
  R(port, P_CMD) |= 1u << 4;                     /* FRE */
  wait_clear(port, P_TFD, 0x88, 1000);
  R(port, P_CMD) |= 1u;                          /* ST */
  if (command(0xEC, 0, 0, 512) < 0) return -1;   /* IDENTIFY DEVICE */
  {
    unsigned short * id = (unsigned short *)(mem + DATA_OFF);
    char model[41];
    for (i = 0; i < 20; i++) { model[2 * i] = (char)(id[27 + i] >> 8); model[2 * i + 1] = (char)id[27 + i]; }
    model[40] = 0;
    for (i = 40; i > 0 && model[i - 1] == ' '; i--) model[i - 1] = 0;
    capacity = (id[83] & (1 << 10))
      ? (unsigned long long)id[100] | (unsigned long long)id[101] << 16 | (unsigned long long)id[102] << 32
        | (unsigned long long)id[103] << 48
      : (unsigned long long)id[60] | (unsigned long long)id[61] << 16;
    mynos_log("ahcid: AHCI %02x:%02x.%x, port %d: %s, %llu sectors (%llu MB), read-only, as " SERVICE "\n",
              bus, dev, fn, n, model, capacity, capacity / 2048);
  }
  return 0;
}

static const wire_request_doc docs[] = {
  { 1, "info", "U", "I", "The number of sectors of the device." },
  { 1, "read", "(lba:I,count:I)", "S",
    "Read count sectors (1 to 32) from sector lba: their bytes." },
  { 0, "write", "(lba:I,bytes:S)", "U", "Refused: the disk is read only." },
  { 0, "flush", "U", "U", "Nothing to do (nothing written)." },
};

static void serve(wire_reader * r, wire_writer * w)
{
  long long kind = wire_get_int(r), lba = 0, count = 0;
  unsigned int blen = 0;
  if (kind == 1) { lba = wire_get_int(r); count = wire_get_int(r); }
  else if (kind == 2) { lba = wire_get_int(r); (void)wire_get_string(r, &blen); }
  if (r->error || !wire_at_end(r) || kind < 0 || kind > 3) {
    wire_reply_error(w, "invalid: " SERVICE " speaks " PROTOCOL);
    return;
  }
  if (kind == 0) { wire_reply_ok(w); wire_put_int(w, (long long)capacity); return; }
  if (kind == 3) { wire_reply_ok(w); return; }
  if (kind == 2) { wire_reply_error(w, "denied: " SERVICE " is read only"); return; }
  if (count < 1 || count > MAXCOUNT || lba < 0 || (unsigned long long)(lba + count) > capacity) {
    wire_reply_error(w, "invalid: sectors out of range");
    return;
  }
  if (command(0x25, (unsigned long long)lba, (int)count, (int)count * SECTOR) < 0) {   /* READ DMA EXT */
    wire_reply_error(w, "the device failed");
    return;
  }
  wire_reply_ok(w);
  wire_put_string(w, (const char *)(mem + DATA_OFF), (unsigned int)count * SECTOR);
}

int main(void)
{
  int sport;
#if !defined __x86_64__ && !defined __i386__
  return MYNOS_EXIT_NO_DEVICE;                   /* (a PC's: PCI by port I/O) */
#endif
  {
    int r = start();
    if (r == -2) return MYNOS_EXIT_NO_DEVICE;         /* (no AHCI controller) */
    if (r < 0) return 0;
  }
  sport = mynos_registryRegister(SERVICE);
  if (sport < 0) { mynos_log("ahcid: cannot register (%d)\n", sport); return 1; }
  for (;;) {
    int channel = mynos_listenPort(sport);
    mynos_msg_t * msg;
    wire_reader r;
    wire_writer w;
    const char * id;
    unsigned int idlen;
    if (channel < 0) continue;
    if (mynos_recv(channel, &msg, 0, 1000) < 0) { mynos_freeChannel(channel); continue; }
    wire_writer_init(&w);
    wire_reader_init(&r, msg->start, msg->size);
    id = wire_get_string(&r, &idlen);
    if (!r.error && idlen == strlen(WIRE_DESCRIBE) && !memcmp(id, WIRE_DESCRIBE, idlen) && wire_at_end(&r))
      wire_reply_description(&w, PROTOCOL,
                             "A SATA disk through AHCI, read only: sectors of 512 bytes, numbered from 0 (LBA).",
                             docs, sizeof docs / sizeof docs[0]);
    else if (!mynos_fromSystem(channel))       /* (under the files: mynos-bn4n) */
      wire_reply_error(&w, "denied: a disk's sectors are not for a confined program");
    else if (!r.error && idlen == strlen(PROTOCOL) && !memcmp(id, PROTOCOL, idlen))
      serve(&r, &w);
    else
      wire_reply_error(&w, "invalid: " SERVICE " speaks " PROTOCOL);
    if (!w.error) mynos_send(channel, w.buf, w.len, 0);
    wire_writer_free(&w);
    mynos_freeMsg(&msg);
    mynos_freeChannel(channel);
  }
  return 0;
}
