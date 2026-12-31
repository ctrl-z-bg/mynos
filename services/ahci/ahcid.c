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
 * the block service "ahci0", protocol block/1 (mynos-lib/ocaml/block.mli).
 * Most PCs' disks are SATA behind AHCI, a standard interface (the BMAX
 * Y11's SSD: PCI 00:12.0, 8086:31e3); the disk often holds another system
 * (Windows), which MyNOS reads. fatfs takes ahci0 for the system's disk
 * only when the boot names its volume (GRUB's disk=, a disk the imager
 * installed MyNOS on: mynos-85gq), and mounts it read only at /mnt/ahci0
 * where it holds MyNOS (its FAT volume labelled MYNOS); else never.
 *
 * READ ONLY UNLESS THE ADMINISTRATOR NAMES THE DISK (mynos-85gq, the
 * installer): a write is refused ("denied: ahci0 is read only: ...")
 * unless the switch file /etc/drivers/ahciwrite exists and one of its
 * lines is this disk's serial number, as IDENTIFY DEVICE gives it. So a
 * stick made to install MyNOS on one machine never writes another's disk.
 * The file is the administrator's (/etc/drivers, mynos_switch's place:
 * doc/decisions/users.md); unlike the other switches its old place in the
 * first user's home does not count, and a disk without a serial number
 * cannot be named. The file is read by a thread of its own, never by the
 * thread that answers (the disk may be the system's: the file is then on
 * it, and its file service waits on this driver's write while reading it,
 * mynos-85gq): every 5 s, and while writes come every half second; a
 * write is allowed at once by a reading that allowed, begun less than 10 s
 * ago (a new one asked, not waited for); else it asks for a new one and
 * waits for it, 1.5 s at most (the reader stuck meanwhile in a reading,
 * the file's service waiting for this very write: by the last one); at
 * start the reader reads the file as soon as it is there. A refusal is
 * not kept: the file is read again for the next write. So removing the
 * file closes the disk within the next reading: half a second while
 * writes come, 5 s at most when idle (after the writes its file service
 * is busy with, if those keep the reader waiting).
 * The model
 * and serial are in the start-up log line and in the description
 * (describe) an app shows; the first write of a boot is said in the log.
 * Until a write is allowed no command but IDENTIFY DEVICE and READ DMA
 * EXT reaches the disk (a flush with nothing written does nothing).
 *
 * Polled, one command at a time: the controller found by its class
 * (01.06.01) on any bus, asked of the firmware (BIOS/OS handoff), in
 * AHCI's mode; the first port with a SATA disk; its command list and
 * received FISes in DMA memory; IDENTIFY DEVICE (its size, its model, its
 * serial), then READ DMA EXT and WRITE DMA EXT, up to 32 sectors at a
 * time, and FLUSH CACHE EXT for block/1's flush. Without a controller or
 * a disk it ends at once, with code 0 (init does not start it again).
 */

#include <string.h>
#include <stdio.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_virtio.h>

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);

#define SERVICE  "ahci0"
#define PROTOCOL "block/1"
#define SECTOR   512
#define MAXCOUNT 32
#define SWITCH   "/etc/drivers/ahciwrite"   /* the serials of the disks it may write */
#define ALLOWED_FOR 10000   /* ms: a reading that allowed allows writes for so long */
#define IDLE_READ    5000   /* ms: the file read again at least so often */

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
static char model[41], serial[21];             /* IDENTIFY DEVICE's, trimmed */
static char summary[320];                      /* the description's, with them */
static int written;                            /* a write was done (and said) */

/* the switch's reading (the reader thread's; under lock): its verdict
   (NULL: allowed, else why not), when, and how many there were */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static const char * verdict = "no reading of " "/etc/drivers/ahciwrite" " yet";
static long long verdict_at, verdict_from, reading_since, last_write, started_at;
static unsigned long readings;
static int asked;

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
   (in mem's data; 0: none), from the device or to it (write), at most ms
   milliseconds: 0, or -1 */
static int command(int cmd, unsigned long long lba, int count, int bytes, int write, int ms)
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
  prd[2] = 0; prd[3] = bytes > 0 ? (unsigned int)(bytes - 1) : 0;
  /* the FIS's 5 dwords; one PRD, or none; W: to the device */
  hdr[0] = 5 | (write ? 1u << 6 : 0) | (bytes > 0 ? 1u << 16 : 0);
  hdr[1] = 0;
  hdr[2] = (unsigned int)ct; hdr[3] = (unsigned int)((unsigned long long)ct >> 32);
  R(port, P_IS) = 0xFFFFFFFF;
  wait_clear(port, P_TFD, 0x88, 1000);          /* not busy */
  R(port, P_CI) = 1;
  for (i = 0; i < ms * 10; i++) {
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

/* IDENTIFY DEVICE's string of n words from word w: its bytes swapped,
   spaces trimmed at both ends, what is not printable as '?' */
static void ident(const unsigned short * id, int w, int n, char * out)
{
  int i, a = 0, b;
  for (i = 0; i < n; i++) { out[2 * i] = (char)(id[w + i] >> 8); out[2 * i + 1] = (char)id[w + i]; }
  out[2 * n] = 0;
  for (b = 2 * n; b > 0 && (out[b - 1] == ' ' || out[b - 1] == 0); b--) ;
  while (a < b && out[a] == ' ') a++;
  memmove(out, out + a, b - a);
  out[b - a] = 0;
  for (i = 0; out[i]; i++) if (out[i] < 0x20 || out[i] > 0x7E) out[i] = '?';
}

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

static void pause_ms(long ms)
{
  struct timespec t = { ms / 1000, (ms % 1000) * 1000000L };
  nanosleep(&t, NULL);
}

/* the file read: NULL if it names this disk, else why not.
   /etc/drivers/ahciwrite: a serial a line, blanks around it ignored; a
   line longer than any serial, or with a NUL, names none */
static const char * read_switch(void)
{
  FILE * f;
  char line[64];
  int c, n = 0, over = 0, found = 0;
  f = fopen(SWITCH, "r");
  if (!f) return "no " SWITCH;
  do {
    c = fgetc(f);
    if (c == '\n' || c == EOF) {
      while (n > 0 && (line[n - 1] == ' ' || line[n - 1] == '\t' || line[n - 1] == '\r')) n--;
      line[n] = 0;
      if (!over && n > 0 && !strcmp(line, serial)) found = 1;
      n = 0; over = 0;
    } else if (n == 0 && (c == ' ' || c == '\t')) ;
    else if (c == 0) over = 1;                  /* (no name has a NUL) */
    else if (n < (int)sizeof line - 1) line[n++] = (char)c;
    else over = 1;
  } while (c != EOF);
  fclose(f);
  return found ? NULL : "this disk's serial is not in " SWITCH;
}

/* the reader: when asked, every 5 s, every half second for 5 s after a
   write, and at start every 0.2 s for a minute till the file allows (the system's
   disk: the file there as soon as its file service is, before the first
   write comes) */
static void * reader(void * unused)
{
  (void)unused;
  for (;;) {
    long long now;
    int go;
    const char * v;
    pthread_mutex_lock(&lock);
    now = now_ms();                   /* (under the lock: after an asking's time) */
    go = asked || (last_write && now - last_write < 5000 && now - verdict_at >= 500)
      || (verdict && now - started_at < 60000 && now - verdict_at >= 200)
      || now - verdict_at >= IDLE_READ;
    asked = 0;
    if (go) reading_since = now;
    pthread_mutex_unlock(&lock);
    if (!go) { pause_ms(50); continue; }
    v = read_switch();
    pthread_mutex_lock(&lock);
    verdict = v; verdict_at = now_ms(); verdict_from = now; reading_since = 0; readings++;
    pthread_mutex_unlock(&lock);
  }
  return NULL;
}

/* may this disk be written? NULL, or why not: by a reading begun less
   than a second ago, else by one begun after this asked (1.5 s at most);
   the reader stuck meanwhile in a reading (its file service waiting for
   this very write: the system's disk), by the last one */
static const char * why_not(void)
{
  const char * v;
  long long now = now_ms(), until;
  if (!serial[0]) return "this disk has no serial number, which " SWITCH " would name";
  pthread_mutex_lock(&lock);
  last_write = now;
  /* allowed by a reading begun less than ALLOWED_FOR ago: a new one
     asked, never waited for (the system's disk: the reading goes
     through its file service, which waits on this very thread's reads
     and writes, so a write that waited for it always waited the whole
     1.5 s; the log's writes one after another so, the TravelMate's disk
     froze for minutes, 12-30, mynos-0dz4); a reading under way and the
     last one allowed: allowed too (the file service busy with these very
     writes, the reading waits for them) */
  if (!verdict && (now - verdict_from < ALLOWED_FOR || reading_since)) {
    if (now - verdict_from >= 500) asked = 1;
    pthread_mutex_unlock(&lock);
    return NULL;
  }
  asked = 1;
  until = now + 1500;
  while (!(readings && verdict_from >= now) && now_ms() < until) {
    pthread_mutex_unlock(&lock);
    pause_ms(10);
    pthread_mutex_lock(&lock);
  }
  if (readings && verdict_from >= now) v = verdict;
  else if (!verdict && reading_since) v = NULL;   /* (a reading 1.5 s long: stuck) */
  else v = "its reading did not come in time (the file's service busy)";
  pthread_mutex_unlock(&lock);
  return v;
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
  if (command(0xEC, 0, 0, 512, 0, 5000) < 0) return -1;   /* IDENTIFY DEVICE */
  {
    unsigned short * id = (unsigned short *)(mem + DATA_OFF);
    ident(id, 27, 20, model);
    ident(id, 10, 10, serial);
    capacity = (id[83] & (1 << 10))
      ? (unsigned long long)id[100] | (unsigned long long)id[101] << 16 | (unsigned long long)id[102] << 32
        | (unsigned long long)id[103] << 48
      : (unsigned long long)id[60] | (unsigned long long)id[61] << 16;
    mynos_log("ahcid: AHCI %02x:%02x.%x, port %d: %s, serial %s, %llu sectors (%llu MB), "
              "read only unless " SWITCH " names it, as " SERVICE "\n",
              bus, dev, fn, n, model[0] ? model : "(no model)", serial[0] ? serial : "(none)",
              capacity, capacity / 2048);
    /* the drive's own security (ATA's, IDENTIFY word 128), only said:
       MyNOS sends it no security command (the TravelMate's firmware asked
       for a SATA password at each start, 2026-12-29: a password set in its
       setup, or none) */
    {
      unsigned int sec = id[128];
      if (sec & 1)
        mynos_log("ahcid: the drive's security: %s%s%s%s\n",
                  sec & 2 ? "a password set (enabled)" : "no password set",
                  sec & 4 ? ", LOCKED (reads refused until the firmware unlocks it)" : "",
                  sec & 8 ? ", frozen (no security command taken until a power cycle)" : ", not frozen",
                  sec & 16 ? ", its tries used up" : "");
      else mynos_log("ahcid: the drive's security: not supported\n");
    }
    snprintf(summary, sizeof summary,
             "A SATA disk through AHCI: %s, serial %s; sectors of 512 bytes, numbered from 0 (LBA). "
             "Read only unless " SWITCH " names this serial.",
             model[0] ? model : "(no model)", serial[0] ? serial : "(none)");
  }
  return 0;
}

static const wire_request_doc docs[] = {
  { 1, "info", "U", "I", "The number of sectors of the device." },
  { 1, "read", "(lba:I,count:I)", "S",
    "Read count sectors (1 to 32) from sector lba: their bytes." },
  { 0, "write", "(lba:I,bytes:S)", "U",
    "Write bytes (a whole number of sectors, up to 32) from sector lba: refused (read only) "
    "unless " SWITCH " names this disk's serial." },
  { 0, "flush", "U", "U",
    "Write what the disk's cache holds to its medium (FLUSH CACHE EXT); nothing to do if "
    "nothing was written." },
};

static void serve(wire_reader * r, wire_writer * w)
{
  long long kind = wire_get_int(r), lba = 0, count = 0;
  const char * bytes = NULL;
  unsigned int blen = 0;
  if (kind == 1) { lba = wire_get_int(r); count = wire_get_int(r); }
  else if (kind == 2) { lba = wire_get_int(r); bytes = wire_get_string(r, &blen); }
  if (r->error || !wire_at_end(r) || kind < 0 || kind > 3) {
    wire_reply_error(w, "invalid: " SERVICE " speaks " PROTOCOL);
    return;
  }
  if (kind == 0) { wire_reply_ok(w); wire_put_int(w, (long long)capacity); return; }
  if (kind == 3) {
    /* (only what a write of ours left: else the disk is not touched) */
    if (written && command(0xEA, 0, 0, 0, 0, 30000) < 0)      /* FLUSH CACHE EXT */
      wire_reply_error(w, "the device failed to flush");
    else
      wire_reply_ok(w);
    return;
  }
  if (kind == 2) {
    const char * why = why_not();
    if (why) {
      static int said;
      char e[160];
      if (!said) { said = 1; mynos_log("ahcid: a write refused: %s\n", why); }
      snprintf(e, sizeof e, "denied: " SERVICE " is read only: %s", why);
      wire_reply_error(w, e);
      return;
    }
    if (blen == 0 || blen % SECTOR) {
      wire_reply_error(w, "invalid: not a whole number of sectors");
      return;
    }
    count = blen / SECTOR;
  }
  if (count < 1 || count > MAXCOUNT || lba < 0 || (unsigned long long)(lba + count) > capacity) {
    wire_reply_error(w, "invalid: sectors out of range");
    return;
  }
  if (kind == 2) {
    if (!written) {
      written = 1;
      mynos_log("ahcid: writing to %s %s, as " SWITCH " allows\n", model[0] ? model : "(no model)", serial);
    }
    memcpy(mem + DATA_OFF, bytes, blen);
    if (command(0x35, (unsigned long long)lba, (int)count, (int)blen, 1, 5000) < 0) {   /* WRITE DMA EXT */
      wire_reply_error(w, "the device failed");
      return;
    }
    wire_reply_ok(w);
    return;
  }
  if (command(0x25, (unsigned long long)lba, (int)count, (int)count * SECTOR, 0, 5000) < 0) {   /* READ DMA EXT */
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
  {
    pthread_t t;
    started_at = now_ms();
    if (pthread_create(&t, NULL, reader, NULL) != 0) { mynos_log("ahcid: no reader thread: read only\n"); serial[0] = 0; }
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
      wire_reply_description(&w, PROTOCOL, summary, docs, sizeof docs / sizeof docs[0]);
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
