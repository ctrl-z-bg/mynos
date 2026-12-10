/*
  MyNOS: hwinfo (mynos-gx3x.1), a PC's hardware written to its disk.

  Started by init at boot as a driver (init.rc: the io privilege, for the
  PCI's configuration and the firmware's tables). It waits for /disk (a
  USB stick: mounted some seconds after boot) and, if /disk/hwinfo is a
  folder there, writes in it what a port to a new PC needs to know, so
  that the stick brings it back:

    pci.txt    each PCI function: its place, vendor and device, class,
               subsystem, interrupt line and pin, first BARs
    cpu.txt    the processor (CPUID): its name, family, model, stepping
    acpi/      each ACPI table as it is (SIG.aml, DSDT.aml...): the
               devices the firmware describes (an I2C touchpad's address,
               its interrupt), for iasl -d on a PC
    log.txt    the kernel's and the services' messages, 30 s after boot

  Without /disk/hwinfo it does nothing: write the folder on a stick to
  have its machine described. Run again: hwinfo DIR (a driver's
  privilege only: from init).
*/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>
#include <mynos.h>
#include <mynos_wire.h>
#include <mynos_registry.h>

unsigned int pci_read32(int bus, int dev, int fn, int reg);   /* libmynos */

static const char * dir = "/disk/hwinfo";
static char machine_dir[256];

/* the machine's folder in /disk/hwinfo: its processor's name, without
   the maker, the trademarks and the speed (Celeron-N4120, Atom-N270), so
   that one stick brings back several machines' (the owner, 12-10: the Y11
   and the N510 in one trip) */
static void machine_name(char * out, int max)
{
  unsigned int r[13] = { 0 };
  char words[64], * w, * save = NULL;
  int k = 0;
#if defined __x86_64__ || defined __i386__
  int i;
  for (i = 0; i < 3; i++)
    __asm__ volatile ("cpuid" : "=a"(r[4 * i]), "=b"(r[4 * i + 1]), "=c"(r[4 * i + 2]), "=d"(r[4 * i + 3])
                      : "0"(0x80000002 + i), "2"(0));
#endif
  snprintf(words, sizeof words, "%.48s", (char *)r);
  out[0] = 0;
  for (w = strtok_r(words, " ", &save); w; w = strtok_r(NULL, " ", &save)) {
    char * t;
    if (!strcmp(w, "@")) break;                                /* the speed */
    while ((t = strstr(w, "(R)")) || (t = strstr(w, "(TM)")) || (t = strstr(w, "(tm)")))
      memmove(t, strchr(t, ')') + 1, strlen(strchr(t, ')') + 1) + 1);
    if (!*w || !strcmp(w, "Intel") || !strcmp(w, "CPU") || !strcmp(w, "Processor")) continue;
    for (t = w; *t && k < max - 2; t++)
      if ((*t >= 'A' && *t <= 'Z') || (*t >= 'a' && *t <= 'z') || (*t >= '0' && *t <= '9') || *t == '-')
        out[k++] = *t;
    if (k < max - 2) out[k++] = '-';
  }
  while (k > 0 && out[k - 1] == '-') k--;
  out[k] = 0;
  if (!k) snprintf(out, max, "pc");
}

static FILE * out(const char * name)
{
  char path[256];
  snprintf(path, sizeof path, "%s/%s", dir, name);
  return fopen(path, "w");
}

static void pci(void)
{
#if defined __x86_64__ || defined __i386__        /* (a PC's port I/O: call 103) */
  FILE * f = out("pci.txt");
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
  printf("hwinfo: %d PCI functions\n", n);
#endif
}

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

static void klog(void)
{
  FILE * f = out("log.txt");
  static char buf[65536];
  int n, total = mynos_klog(0, NULL, 0);
  unsigned int from = total > (int)sizeof buf ? total - sizeof buf : 0;
  if (!f) return;
  while ((n = mynos_klog(from, buf, sizeof buf)) > 0) {
    fwrite(buf, 1, n, f);
    from += n;
  }
  fclose(f);
}

int main(int argc, char ** argv)
{
  struct stat st;
  int i;
  if (argc > 1) dir = argv[1];
  /* /disk comes some seconds after boot (a USB stick): waited for, a
     minute at most; there without the folder, nothing asked */
  for (i = 0; i < 60 && argc == 1 && (stat(dir, &st) != 0 || !S_ISDIR(st.st_mode)); i++) {
    if (stat("/disk/README.TXT", &st) == 0 || stat("/disk/bin", &st) == 0) break;
    sleep(1);
  }
  if (stat(dir, &st) != 0 || !S_ISDIR(st.st_mode)) return 0;     /* not asked */
  if (argc == 1) {                              /* this machine's own folder in it */
    char name[64];
    machine_name(name, sizeof name);
    snprintf(machine_dir, sizeof machine_dir, "%s/%s", dir, name);
    mkdir(machine_dir, 0755);
    dir = machine_dir;
  }
  printf("hwinfo: writing %s\n", dir);
  cpu();
  pci();
  acpi();
  disks();
  klog();                                       /* now, and */
  if (argc == 1) sleep(30);                     /* the boot's messages, all */
  klog();
  printf("hwinfo: done\n");
  return 0;
}
