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

unsigned int pci_read32(int bus, int dev, int fn, int reg);   /* libmynos */

static const char * dir = "/disk/hwinfo";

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
  printf("hwinfo: writing %s\n", dir);
  cpu();
  pci();
  acpi();
  klog();                                       /* now, and */
  if (argc == 1) sleep(30);                     /* the boot's messages, all */
  klog();
  printf("hwinfo: done\n");
  return 0;
}
