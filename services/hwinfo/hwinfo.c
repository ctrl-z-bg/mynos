/*
  MyNOS: hwinfo (mynos-gx3x.1), a PC's hardware written to its disk.

  Started by init at boot as a driver (init.rc: the io privilege, for the
  PCI's configuration and the firmware's tables). It waits for /home/user (a
  USB stick: mounted some seconds after boot) and, if /var/hwinfo is a
  folder there, writes in it what a port to a new PC needs to know, so
  that the stick brings it back:

    pci.txt    each PCI function: its place, vendor and device, class,
               subsystem, interrupt line and pin, first BARs
    cpu.txt    the processor (CPUID): its name, family, model, stepping
    acpi/      each ACPI table as it is (SIG.aml, DSDT.aml...): the
               devices the firmware describes (an I2C touchpad's address,
               its interrupt), for iasl -d on a PC
    hda.txt    each HD Audio controller's codecs: their widgets and pins
               (mynos-gx3x.13: the sound's driver)
    log.txt    the kernel's and the services' messages, 30 s after boot,
               then again every 10 s while the machine runs (its last
               64 KB: the kernel's)
    round.txt  hwround's lines ("round: ..."), all of them since boot

  Without /var/hwinfo it does nothing more: write the folder on a stick
  to have its machine described. Run again: hwinfo DIR (a driver's
  privilege only: from init).

  At every boot, first, the PCI functions in /tmp/hwinfo/pci.txt
  (mynos-ypwd), the same lines as pci.txt's: what hwsupport reads (which
  of this machine's hardware MyNOS supports), as a program without the io
  privilege cannot read the PCI's configuration itself.
*/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <time.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

unsigned int pci_read32(int bus, int dev, int fn, int reg);   /* libmynos */

static const char * dir = "/var/hwinfo";
static char machine_dir[256];

static FILE * out(const char * name)
{
  char path[256];
  snprintf(path, sizeof path, "%s/%s", dir, name);
  return fopen(path, "w");
}

static void pci_into(FILE * f, int quiet)
{
#if defined __x86_64__ || defined __i386__        /* (a PC's port I/O: call 103) */
  int bus, dev, fn, n = 0;
  if (!f) return;
  fprintf(f, "# bus:dev.fn vendor:device class.subclass.progif subsys irq-line pin BAR0 BAR1\n");
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0), cls, hdr, sub, irq;
        if ((id & 0xFFFF) == 0xFFFF || id == 0) { if (fn == 0) break; continue; }
        cls = pci_read32(bus, dev, fn, 8);
        hdr = (pci_read32(bus, dev, fn, 12) >> 16) & 0xFF;
        sub = (hdr & 0x7F) == 0 ? pci_read32(bus, dev, fn, 0x2C) : 0;
        irq = pci_read32(bus, dev, fn, 0x3C);
        fprintf(f, "%02x:%02x.%x %04x:%04x %02x.%02x.%02x %04x:%04x %u %u %08x %08x\n",
                bus, dev, fn, id & 0xFFFF, id >> 16, cls >> 24, (cls >> 16) & 0xFF,
                (cls >> 8) & 0xFF, sub & 0xFFFF, sub >> 16, irq & 0xFF, (irq >> 8) & 0xFF,
                pci_read32(bus, dev, fn, 0x10), pci_read32(bus, dev, fn, 0x14));
        n++;
        if (fn == 0 && !(hdr & 0x80)) break;        /* not multi-function */
      }
  fclose(f);
  if (!quiet) printf("hwinfo: %d PCI functions\n", n);
#else
  if (f) fclose(f);
  (void)quiet;
#endif
}

static void pci(void) { pci_into(out("pci.txt"), 0); }

/* this boot's PCI functions for hwsupport, in /tmp/hwinfo/pci.txt (whole
   or not there: written beside it, then renamed) */
static void pci_now(void)
{
#if defined __x86_64__ || defined __i386__
  mkdir("/tmp/hwinfo", 0755);
  pci_into(fopen("/tmp/hwinfo/pci.new", "w"), 1);
  rename("/tmp/hwinfo/pci.new", "/tmp/hwinfo/pci.txt");
#endif
}

/* hda.txt: each Intel HD Audio controller's codecs (mynos-gx3x.13): the
   controller taken out of reset if it is in it (never reset: soundd may
   be playing), the codecs that answer (STATESTS), each asked through
   the Immediate Command interface for its vendor and revision, its
   function groups and every widget of its audio one: the widget's type
   and capabilities, a pin's capabilities and configuration default (where
   it is wired: speaker, headphone jack, HDMI), amplifiers, connections.
   What soundd's HDA backend needs to drive the speaker and the jack. */
#if defined __x86_64__ || defined __i386__
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);   /* libmynos */
static volatile unsigned char * hda;
static unsigned int hr32(int o) { return *(volatile unsigned int *)(hda + o); }
static unsigned int hr16(int o) { return *(volatile unsigned short *)(hda + o); }
static void hw32(int o, unsigned int v) { *(volatile unsigned int *)(hda + o) = v; }
static void hw16(int o, unsigned int v) { *(volatile unsigned short *)(hda + o) = (unsigned short)v; }

static long hda_us(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return t.tv_sec * 1000000L + t.tv_nsec / 1000;
}

/* a verb to codec cad, node nid: its answer, or 0xFFFFFFFF (none). Each
   wait 5 ms at most, by the clock: a codec answers in microseconds, and
   1000 sleeps of 10 us were seconds where a sleep is a tick (the Y11,
   12-31: hwinfo stuck in a dump whose verbs went unanswered) */
static unsigned int verb(int cad, int nid, unsigned int v, unsigned int payload)
{
  unsigned int cmd = (unsigned int)cad << 28 | (unsigned int)nid << 20 | v << 8 | (payload & 0xFF);   /* (a 12-bit verb) */
  long t = hda_us();
  while ((hr16(0x68) & 1) && hda_us() - t < 5000) mynos_sleep(10);   /* ICIS: busy */
  hw16(0x68, 2);                                  /* (IRV cleared) */
  hw32(0x60, cmd);                                /* ICOI */
  hw16(0x68, 1);                                  /* ICB: send */
  t = hda_us();
  for (;;) {
    unsigned int st = hr16(0x68);
    if (!(st & 1) && (st & 2)) return hr32(0x64);   /* ICII */
    if (hda_us() - t >= 5000) return 0xFFFFFFFF;
    mynos_sleep(10);
  }
}
#define PARAM(cad, nid, p) verb(cad, nid, 0xF00, p)

static const char * wtype[16] = { "output", "input", "mixer", "selector", "pin", "power", "volume knob",
                                  "beep", "?8", "?9", "?a", "?b", "?c", "?d", "?e", "vendor" };
static const char * pdev[16] = { "line out", "speaker", "headphone", "CD", "S/PDIF out", "digital out",
                                 "modem line", "modem handset", "line in", "aux", "mic in", "telephony",
                                 "S/PDIF in", "digital in", "reserved", "other" };
static const char * pconn[4] = { "jack", "none", "fixed (built in)", "both" };

static void hda_codec(FILE * f, int cad)
{
  unsigned int vid = PARAM(cad, 0, 0x00), rev = PARAM(cad, 0, 0x02), sub = PARAM(cad, 0, 0x04);
  unsigned int fg, n;
  fprintf(f, "codec %d: vendor %04x device %04x, revision %08x, subsystem %08x\n", cad, vid >> 16, vid & 0xFFFF,
          rev, verb(cad, 1, 0xF20, 0));
  if (vid == 0xFFFFFFFF) return;
  for (fg = (sub >> 16) & 0xFF, n = 0; n < (sub & 0xFF); n++, fg++) {
    unsigned int type = PARAM(cad, fg, 0x05), wsub = PARAM(cad, fg, 0x04), w, k;
    fprintf(f, "  function group %u: type %02x (%s), widgets %u-%u\n", fg, type & 0xFF,
            (type & 0xFF) == 1 ? "audio" : (type & 0xFF) == 2 ? "modem" : "other",
            (wsub >> 16) & 0xFF, ((wsub >> 16) & 0xFF) + (wsub & 0xFF) - 1);
    if ((type & 0xFF) != 1) continue;
    fprintf(f, "    its formats: PCM %08x, streams %08x; amps: out %08x, in %08x; GPIOs %08x\n",
            PARAM(cad, fg, 0x0A), PARAM(cad, fg, 0x0B), PARAM(cad, fg, 0x12), PARAM(cad, fg, 0x0D), PARAM(cad, fg, 0x11));
    for (w = (wsub >> 16) & 0xFF, k = 0; k < (wsub & 0xFF); k++, w++) {
      unsigned int caps = PARAM(cad, w, 0x09), t = (caps >> 20) & 0xF, cl = PARAM(cad, w, 0x0E), c;
      fprintf(f, "    node %02x: %s, caps %08x", w, wtype[t], caps);
      if (t == 4) {
        unsigned int pc = PARAM(cad, w, 0x0C), cfg = verb(cad, w, 0xF1C, 0);
        fprintf(f, ", pin caps %08x, config %08x (%s, %s, location %02x, association %u.%u)", pc, cfg,
                pdev[(cfg >> 20) & 0xF], pconn[cfg >> 30], (cfg >> 24) & 0x3F, (cfg >> 4) & 0xF, cfg & 0xF);
      }
      if (caps & 4) fprintf(f, ", out amp %08x", (caps & 8) ? PARAM(cad, w, 0x12) : 0);   /* (0: the group's) */
      if (caps & 2) fprintf(f, ", in amp %08x", (caps & 8) ? PARAM(cad, w, 0x0D) : 0);
      if ((caps & 0x100) && (cl & 0x7F)) {        /* its connections */
        unsigned int len = cl & 0x7F, i, e;
        fprintf(f, ", from");
        for (i = 0; i < len; i += (cl & 0x80) ? 2 : 4) {
          e = verb(cad, w, 0xF02, i);
          for (c = 0; c < ((cl & 0x80) ? 2u : 4u) && i + c < len; c++)
            fprintf(f, " %02x", (cl & 0x80) ? (e >> (16 * c)) & 0x7FFF : (e >> (8 * c)) & 0xFF);
        }
      }
      fprintf(f, "\n");
    }
  }
}

static void hda_probe(void)
{
  FILE * f = NULL;
  int bus, dev, fn, n = 0;
  /* soundd sets its controller up meanwhile (its codec's verbs, a dump of
     its widgets at start): both on the one immediate command interface
     garbled each other's (the Y11, 12-31: half the answers 0xFFFFFFFF,
     hwinfo stuck, no log.txt, soundd's recording held up seconds). While
     soundd is there, waited for until it serves, 15 s at most: then its
     stream runs, and its controller is not asked (below) */
  {
    mynos_process_t ps[128];
    int np = mynos_processes(ps, 128), k, sd = 0;
    for (k = 0; k < np; k++) if (!strcmp(ps[k].name, "soundd")) sd = 1;
    for (k = 0; sd && k < 150 && mynos_registryLookUp("sound") < 0; k++) mynos_sleep(100000);
  }
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0), cls, hdr, cmd, i;
        unsigned long long bar;
        if ((id & 0xFFFF) == 0xFFFF || id == 0) { if (fn == 0) break; continue; }
        cls = pci_read32(bus, dev, fn, 8);
        hdr = (pci_read32(bus, dev, fn, 12) >> 16) & 0xFF;
        if ((cls >> 16) == 0x0403) {
          if (!f && !(f = out("hda.txt"))) return;
          cmd = pci_read32(bus, dev, fn, 4);
          pci_write32(bus, dev, fn, 4, (cmd & 0xFFFF) | 0x6);      /* memory, bus master */
          bar = pci_read32(bus, dev, fn, 0x10);
          if ((bar & 6) == 4) bar |= (unsigned long long)pci_read32(bus, dev, fn, 0x14) << 32;
          bar &= ~0xFULL;
          fprintf(f, "%02x:%02x.%x %04x:%04x class %08x, BAR0 %llx, power %08x\n", bus, dev, fn, id & 0xFFFF,
                  id >> 16, cls, bar, pci_read32(bus, dev, fn, 0x50));
          hda = bar == (unsigned long)bar ? mynos_mapPhysical((unsigned long)bar, 4) : NULL;
          if (!hda) { fprintf(f, "  its registers not mapped\n"); continue; }
          fprintf(f, "  GCAP %04x, version %u.%u, GCTL %08x, STATESTS %04x\n", hr16(0), hda[3], hda[2], hr32(8), hr16(0x0E));
          /* out of reset already (soundd's, or the firmware's): only
             asked, never reset (a reset took soundd's stream and the
             codec's paths away: the Y11 silent, 12-16) */
          if (!(hr32(8) & 1)) {
            hw32(8, hr32(8) | 1);                         /* CRST 1 */
            for (i = 0; i < 100 && !(hr32(8) & 1); i++) mynos_sleep(1000);
            mynos_sleep(10000);                           /* (the codecs say they are there: 521 us) */
            fprintf(f, "  out of reset: GCTL %08x, STATESTS %04x\n", hr32(8), hr16(0x0E));
          }
          /* soundd driving it (a stream running): its codecs not asked
             here, their verbs and soundd's on the one immediate command
             interface garbled each other (the Y11, 12-17: a DAC's stream
             and format wrong); soundd's log has its codec's widgets */
          {
            int s, nss = ((hr16(0) >> 8) & 0xF) + ((hr16(0) >> 12) & 0xF), running = 0;
            for (s = 0; s < nss; s++) if (hda[0x80 + 0x20 * s] & 2) running = 1;
            if (running) { fprintf(f, "  a stream running (soundd's): its codecs in soundd's log\n"); n++; continue; }
          }
          for (i = 0; i < 15; i++)
            if (hr16(0x0E) & (1u << i)) hda_codec(f, (int)i);
          n++;
        }
        if (fn == 0 && !(hdr & 0x80)) break;
      }
  if (f) { fclose(f); printf("hwinfo: %d HD Audio controllers\n", n); }
}

/* ---- Intel's GPIO pads (gpio.txt): each community's pads as they are,
   DW0 and DW1 (a pin's mode, direction, level; its pull, its
   interrupt), to set beside another system's (the Y11's speaker,
   silent here and not under Linux: an amplifier's enable on a pad?) ---- */

static FILE * gf;
#define say(...) (gf ? (fprintf(gf, __VA_ARGS__), fputc('\n', gf)) : 0)

static unsigned char dsdt[1 << 18];

/* AML's PkgLength at p: its value, its bytes in *n */
static unsigned int pkglen(const unsigned char * p, int * n)
{
  int extra = p[0] >> 6, i;
  unsigned int v;
  if (!extra) { *n = 1; return p[0] & 0x3F; }
  v = p[0] & 0x0F;
  for (i = 0; i < extra; i++) v |= (unsigned int)p[1 + i] << (4 + 8 * i);
  *n = 1 + extra;
  return v;
}

/* the 32-bit value of GNVS's field name (as i2chid's: Intel's reference
   code keeps the GPIO communities' bases there): 0 if not found */
static unsigned int gnvs_field(const char * name)
{
  long len = mynos_acpiTable(-1, dsdt, sizeof dsdt), i;
  unsigned long base = 0;
  if (len <= 36) { say("no DSDT"); return 0; }
  if (len > (long)sizeof dsdt) len = sizeof dsdt;
  /* OperationRegion (GNVS, SystemMemory, DWordConst, ...) */
  for (i = 36; i + 12 < len && !base; i++)
    if (dsdt[i] == 0x5B && dsdt[i + 1] == 0x80 && !memcmp(dsdt + i + 2, "GNVS", 4) && dsdt[i + 6] == 0) {
      if (dsdt[i + 7] == 0x0C) base = dsdt[i + 8] | dsdt[i + 9] << 8 | dsdt[i + 10] << 16 | (unsigned long)dsdt[i + 11] << 24;
    }
  if (!base) { say("no GNVS region in the DSDT"); return 0; }
  /* Field (GNVS, ...) { NAME, bits, ... }: the field's bit offset */
  for (i = 36; i + 8 < len; i++)
    if (dsdt[i] == 0x5B && dsdt[i + 1] == 0x81) {
      int n, k;
      unsigned int plen = pkglen(dsdt + i + 2, &n), bit = 0;
      long p = i + 2 + n, end = i + 2 + plen;
      if (memcmp(dsdt + p, "GNVS", 4)) continue;
      p += 5;                                   /* the name, the flags */
      while (p < end && p < len) {
        if (dsdt[p] == 0x00) { p++; bit += pkglen(dsdt + p, &k); p += k; }          /* reserved */
        else if (dsdt[p] == 0x01) p += 3;                                             /* access */
        else if (dsdt[p] == 0x03) p += 4;                                             /* extended access */
        else if (dsdt[p] == 0x02) { say("GNVS: a connection field: not read"); return 0; }
        else {
          unsigned int size;
          char nm[5];
          memcpy(nm, dsdt + p, 4); nm[4] = 0;
          size = pkglen(dsdt + p + 4, &k);
          if (!strcmp(nm, name)) {
            unsigned long a = base + bit / 8;
            unsigned char * m = mynos_mapPhysical(a & ~0xFFFUL, 2);
            unsigned int v;
            if (!m || (bit & 7) || size != 32) { say("GNVS %s: not readable", name); return 0; }
            memcpy(&v, m + (a & 0xFFF), 4);
            say("GNVS at %lx, %s = %08x", base, name, v);
            return v;
          }
          bit += size;
          p += 4 + k;
        }
      }
    }
  say("no field %s in GNVS", name);
  return 0;
}


static void gpio(void)
{
  static const char * names[] = { "GP0A", "GP1A", "GP2A", "GP3A", "GP4A" };
  int c, k;
  if (!(gf = out("gpio.txt"))) return;
  for (c = 0; c < 5; c++) {
    unsigned int base = gnvs_field(names[c]), padbar, npads;
    volatile unsigned char * m;
    if (!base) continue;
    m = mynos_mapPhysical(base & ~0xFFFu, 4);
    if (!m) { say("%s %08x: not mapped", names[c], base); continue; }
    m += base & 0xFFF;
    padbar = *(volatile unsigned int *)(m + 0x0C);
    if (padbar < 0x10 || padbar >= 0x4000) { say("%s %08x: PADBAR %x, not usable", names[c], base, padbar); continue; }
    npads = (0x4000 - padbar) / 16 < 128 ? (0x4000 - padbar) / 16 : 128;
    say("%s %08x: PADBAR %x; from PADBAR, 4 words a line (a pad's DW0 DW1 [DW2 DW3])", names[c], base, padbar);
    for (k = 0; k < (int)npads; k++) {
      volatile unsigned int * p = (volatile unsigned int *)(m + padbar + 16 * k);
      say("  +%03x %08x %08x %08x %08x", 16 * k, p[0], p[1], p[2], p[3]);
    }
  }
  fclose(gf);
  gf = NULL;
  printf("hwinfo: GPIO pads written\n");
}
#undef say
#endif

static void cpu(void)
{
#if defined __x86_64__ || defined __i386__
  FILE * f = out("cpu.txt");
  unsigned int r[12], a, b, c, d, i;
  if (!f) return;
  for (i = 0; i < 3; i++)
    __asm__ volatile ("cpuid" : "=a"(r[4 * i]), "=b"(r[4 * i + 1]), "=c"(r[4 * i + 2]), "=d"(r[4 * i + 3])
                      : "0"(0x80000002 + i), "2"(0));
  __asm__ volatile ("cpuid" : "=a"(a), "=b"(b), "=c"(c), "=d"(d) : "0"(1), "2"(0));
  fprintf(f, "%.48s\nfamily %u model 0x%x stepping %u\n", (char *)r,
          ((a >> 8) & 0xF) + ((a >> 20) & 0xFF), ((a >> 4) & 0xF) | ((a >> 12) & 0xF0), a & 0xF);
  fclose(f);
#endif
}

static void acpi(void)
{
  char path[256], sig[5];
  static unsigned char buf[1 << 20];
  long i, n = 0, len;
  snprintf(path, sizeof path, "%s/acpi", dir);
  mkdir(path, 0755);
  for (i = -1; i < 256; i++) {
    FILE * f;
    len = mynos_acpiTable((int)i, buf, sizeof buf);
    if (len < 0) { if (i >= 0) break; continue; }
    if (len > (long)sizeof buf) len = sizeof buf;
    memcpy(sig, buf, 4);
    sig[4] = 0;
    if (!strcmp(sig, "SSDT")) snprintf(path, sizeof path, "%s/acpi/SSDT%ld.aml", dir, n++);
    else snprintf(path, sizeof path, "%s/acpi/%s.aml", dir, sig);
    if ((f = fopen(path, "w"))) {
      fwrite(buf, 1, len, f);
      fclose(f);
    }
  }
  printf("hwinfo: ACPI's tables written\n");
}

/* ---- the disks: each block service's size and partitions ---- */

static int blk_port;

/* a block/1 request (kind 0: info; 1: read count sectors from lba): the
   reply's reader in r (its message in *m, freed by the caller); 0, or -1 */
static int blk(int kind, long long lba, int count, mynos_msg_t ** m, wire_reader * r)
{
  wire_writer w;
  int ch, ok = -1;
  wire_writer_init(&w);
  wire_put_cstring(&w, "block/1");
  wire_put_int(&w, kind);
  if (kind == 1) { wire_put_int(&w, lba); wire_put_int(&w, count); }
  ch = w.error ? -1 : mynos_connectToPort(blk_port);
  if (ch >= 0) {
    if (mynos_send(ch, w.buf, w.len, 0) >= 0 && mynos_recv(ch, m, 0, 10000) >= 0) {
      wire_reader_init(r, (*m)->start, (*m)->size);
      if (wire_get_int(r) == 0 && !r->error) ok = 0;
      else mynos_freeMsg(m);
    }
    mynos_freeChannel(ch);
  }
  wire_writer_free(&w);
  return ok;
}

/* count sectors from lba into buf: 0, or -1 */
static int blk_read(long long lba, int count, unsigned char * buf)
{
  mynos_msg_t * m;
  wire_reader r;
  const char * b;
  unsigned int len;
  if (blk(1, lba, count, &m, &r) < 0) return -1;
  b = wire_get_string(&r, &len);
  if (!r.error && len == (unsigned int)count * 512) memcpy(buf, b, len);
  mynos_freeMsg(&m);
  return r.error || len != (unsigned int)count * 512 ? -1 : 0;
}

static unsigned int le32(const unsigned char * p) { return p[0] | p[1] << 8 | p[2] << 16 | (unsigned int)p[3] << 24; }
static unsigned long long le64(const unsigned char * p) { return le32(p) | (unsigned long long)le32(p + 4) << 32; }

static const char * gpt_type(const unsigned char * g)
{
  static const struct { unsigned int a; const char * name; } t[] = {
    { 0xC12A7328, "EFI system" }, { 0xEBD0A0A2, "Microsoft data" }, { 0xE3C9E316, "Microsoft reserved" },
    { 0xDE94BBA4, "Windows recovery" }, { 0x0FC63DAF, "Linux" }, { 0x0657FD6D, "Linux swap" } };
  unsigned int i, a = le32(g);
  for (i = 0; i < sizeof t / sizeof t[0]; i++) if (t[i].a == a) return t[i].name;
  return "?";
}

static void disks(void)
{
  static const char * names[] = { "ata0", "vblk0", "sd0", "usb0", "ahci0" };
  static unsigned char s[8 * 512];
  FILE * f = out("disks.txt");
  unsigned int i, k;
  if (!f) return;
  for (i = 0; i < sizeof names / sizeof names[0]; i++) {
    mynos_msg_t * m;
    wire_reader r;
    long long size;
    if ((blk_port = mynos_registryLookUp((char *)names[i])) < 0) continue;
    if (blk(0, 0, 0, &m, &r) < 0) { fprintf(f, "%s: no answer\n", names[i]); continue; }
    size = wire_get_int(&r);
    mynos_freeMsg(&m);
    fprintf(f, "%s: %lld sectors (%lld MB)\n", names[i], size, size / 2048);
    if (blk_read(0, 1, s) < 0 || s[510] != 0x55 || s[511] != 0xAA) { fprintf(f, "  no partition table\n"); continue; }
    for (k = 0; k < 4; k++) {
      unsigned char * e = s + 446 + 16 * k;
      if (e[4]) fprintf(f, "  MBR %u: type %02x, from %u, %u sectors\n", k + 1, e[4], le32(e + 8), le32(e + 12));
    }
    if (s[446 + 4] == 0xEE && blk_read(1, 1, s) == 0 && !memcmp(s, "EFI PART", 8)) {
      unsigned long long at = le64(s + 72);
      unsigned int n = le32(s + 80), esz = le32(s + 84), j;
      fprintf(f, "  GPT: %u entries of %u bytes at %llu\n", n, esz, at);
      if (esz != 128 || n > 128) continue;
      for (j = 0; j < n; j += 32) {                    /* 32 entries a read */
        unsigned int q;
        if (blk_read((long long)(at + j / 4), 8, s) < 0) break;
        for (q = 0; q < 32 && j + q < n; q++) {
          unsigned char * e = s + 128 * q, name[37];
          int c;
          if (!le64(e) && !le64(e + 8)) continue;
          for (c = 0; c < 36; c++) name[c] = e[56 + 2 * c] && e[57 + 2 * c] == 0 ? e[56 + 2 * c] : (e[56 + 2 * c] ? '?' : 0);
          name[36] = 0;
          fprintf(f, "  GPT %u: %s, from %llu, %llu MB, \"%s\"\n", j + q + 1, gpt_type(e), le64(e + 32),
                  (le64(e + 40) - le64(e + 32) + 1) / 2048, name);
        }
      }
    }
  }
  fclose(f);
}

/* log.txt written whole or not at all: into log.new, then renamed over
   it (fatfs: the old one goes). Written in place, a power button pressed
   while it was (every 10 s) left it cut at 16 KB: the TravelMate's and
   the Aspire One's round of 2026-12-21 (mynos-eblt) */
static void klog(void)
{
  FILE * f = out("log.new");
  static char buf[65536];
  char from_path[256], to_path[256];
  int n, total = mynos_klog(0, NULL, 0), ok = 1;
  unsigned int from = total > (int)sizeof buf ? total - sizeof buf : 0;
  if (!f) return;
  while ((n = mynos_klog(from, buf, sizeof buf)) > 0) {
    if (fwrite(buf, 1, n, f) != (size_t)n) ok = 0;
    from += n;
  }
  if (fclose(f) != 0) ok = 0;
  snprintf(from_path, sizeof from_path, "%s/log.new", dir);
  snprintf(to_path, sizeof to_path, "%s/log.txt", dir);
  if (ok) rename(from_path, to_path);
}

/* round.txt: the round's own lines ("round: ..."), every one since boot.
   The kernel keeps its last 64 KB only, and athd's link lines every 10 s
   filled them: the TravelMate's round 9 (2026-12-22) lost its speeds
   from log.txt. Read every 10 s from where the last read stopped, they
   are all there; a new boot writes it anew. */
static void round_lines(void)
{
  static unsigned int from;
  static int written;
  static char buf[65536];
  unsigned int total = (unsigned int)mynos_klog(0, NULL, 0);
  unsigned int oldest = total > sizeof buf ? total - sizeof buf : 0;
  FILE * f = NULL;
  int n, lost = 0;
  if (from < oldest) { from = oldest; lost = written; }
  while ((n = mynos_klog(from, buf, sizeof buf)) > 0) {
    int i = 0, end = n, last;
    while (end > 0 && buf[end - 1] != '\n') end--;
    if (end == 0) break;                        /* a line not ended yet */
    for (last = 0; i < end; i++) {
      if (buf[i] != '\n') continue;
      if (i - last >= 7 && !memcmp(buf + last, "round: ", 7)) {
        if (!f) {
          char path[256];
          snprintf(path, sizeof path, "%s/round.txt", dir);
          if (!(f = fopen(path, written ? "a" : "w"))) return;
          if (lost) fputs("round: (lines lost here: the kernel's log went round)\n", f);
          written = 1;
        }
        fwrite(buf + last, 1, i + 1 - last, f);
      }
      last = i + 1;
    }
    from += end;
  }
  if (f) fclose(f);
}

int main(int argc, char ** argv)
{
  struct stat st;
  int i;
  if (argc > 1) dir = argv[1];
  if (argc == 1) pci_now();
  /* /home/user comes some seconds after boot (a USB stick): waited for, a
     minute at most; there without the folder, nothing asked */
  for (i = 0; i < 60 && argc == 1 && (stat(dir, &st) != 0 || !S_ISDIR(st.st_mode)); i++) {
    if (stat("/home/user/README.TXT", &st) == 0 || stat("/usr/local/bin", &st) == 0) break;
    sleep(1);
  }
  if (stat(dir, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;     /* not asked */
  if (argc == 1 && mynos_hwinfoDir(machine_dir, sizeof machine_dir) == 0)
    dir = machine_dir;                          /* this machine's own folder in it */
  printf("hwinfo: writing %s\n", dir);
  cpu();
  pci();
#if defined __x86_64__ || defined __i386__
  hda_probe();
  gpio();
#endif
  acpi();
  disks();
  klog();                                       /* now, and */
  round_lines();
  if (argc == 1) sleep(30);                     /* the boot's messages, all */
  klog();
  round_lines();
  printf("hwinfo: done\n");
  /* then every 10 s while the machine runs: the last messages before a
     freeze on the disk (the Y11 froze, 12-15: its log stopped at 30 s) */
  while (argc == 1) {
    sleep(10);
    klog();
    round_lines();
  }
  return 0;
}
