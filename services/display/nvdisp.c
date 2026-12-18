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
 * nvdisp (mynos-8l8z): an NVIDIA GPU's display engine, first step: what
 * the BIOS left, logged, nothing changed (the Samsung N510's ION, the
 * GeForce 9400M: the NV50 family, whose video overlay is one of its
 * display engine's EVO channels). No NVIDIA documentation: the register
 * map from nouveau's sources and envytools' notes (PMC at 0, PDISPLAY at
 * 0x610000: its channels' control from 0x610200, a head's state from
 * 0x616000, 0x800 apart; DACs at 0x61a000, SORs at 0x61c000). Words read
 * only, the nonzero ones logged.
 */
#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include "nvdisp.h"

#if defined __x86_64__ || defined __i386__
unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */

/* the nonzero words of [off, off + bytes) of BAR0, eight a line */
static void dump(unsigned long bar0, unsigned int off, unsigned int bytes, const char * what)
{
  volatile unsigned int * m = mynos_mapPhysical(bar0 + (off & ~4095u), (bytes + (off & 4095u) + 4095) / 4096);
  char line[256];
  int n = 0, len = 0;
  unsigned int a;
  if (!m) { mynos_log("nvdisp: %s (%06x): not mapped\n", what, off); return; }
  mynos_log("nvdisp: %s, %06x-%06x (nonzero words):\n", what, off, off + bytes - 1);
  for (a = off; a < off + bytes; a += 4) {
    unsigned int v = m[(a - (off & ~4095u)) / 4];
    if (!v) continue;
    len += snprintf(line + len, sizeof line - (size_t)len, " %06x=%08x", a, v);
    if (++n == 6) { mynos_log("nvdisp: %s\n", line); n = 0; len = 0; }
  }
  if (n) mynos_log("nvdisp: %s\n", line);
}

void nv_probe(void)
{
  int bus, dev;
  for (bus = 0; bus < 8; bus++)
    for (dev = 0; dev < 32; dev++) {
      unsigned int id = pci_read32(bus, dev, 0, 0), cls, b[6], i;
      unsigned long bar0;
      volatile unsigned int * pmc;
      if ((id & 0xFFFF) != 0x10DE) continue;
      cls = pci_read32(bus, dev, 0, 8) >> 16;
      if ((cls >> 8) != 0x03) continue;                   /* (a display controller) */
      for (i = 0; i < 6; i++) b[i] = pci_read32(bus, dev, 0, 0x10 + 4 * (int)i);
      mynos_log("nvdisp: NVIDIA %04x at %02x:%02x.0 (class %04x, command %04x), BARs %08x %08x %08x %08x %08x %08x\n",
                id >> 16, bus, dev, cls, pci_read32(bus, dev, 0, 4) & 0xFFFF, b[0], b[1], b[2], b[3], b[4], b[5]);
      bar0 = b[0] & ~0xFul;
      if ((b[0] & 6) == 4) bar0 |= (unsigned long)b[1] << 16 << 16;   /* (64-bit) */
      if (!bar0 || !(pmc = mynos_mapPhysical(bar0, 1))) { mynos_log("nvdisp: its registers not mapped\n"); return; }
      mynos_log("nvdisp: PMC_BOOT_0 %08x (chipset %02x), PMC_ENABLE %08x\n", pmc[0], (pmc[0] >> 20) & 0xFF, pmc[0x200 / 4]);
      dump(bar0, 0x610000, 0x100, "PDISPLAY, its interrupts and ownership");
      dump(bar0, 0x610200, 0x100, "PDISPLAY, its EVO channels' control");
      dump(bar0, 0x610300, 0x100, "PDISPLAY, more channel state");
      dump(bar0, 0x616000, 0x100, "head 0");
      dump(bar0, 0x616800, 0x100, "head 1");
      dump(bar0, 0x619f00, 0x40, "PDISPLAY, VGA and more");
      dump(bar0, 0x61a000, 0x40, "DAC 0");
      dump(bar0, 0x61c000, 0x40, "SOR 0");
      dump(bar0, 0x61c800, 0x40, "SOR 1");
      return;
    }
  mynos_log("nvdisp: no NVIDIA display controller on buses 0-7\n");
}
#else
void nv_probe(void) { }
#endif
