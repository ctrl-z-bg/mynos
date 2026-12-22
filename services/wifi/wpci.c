/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* wpci.c: a PC's Wi-Fi card on PCI (wpci.h), from ath5kd's PCI setup
   (../ath5k/ath5kd.c: pcim_enable_device's and pci_enable_bridge's
   steps), which was athd's */

#include <stdio.h>
#include <string.h>
#include <mynos.h>
#include <mynos_virtio.h>
#include "wpci.h"
#include "sta.h"

#define say sta_say

int wpci_find(struct wpci * p, uint16_t vendor, const uint16_t * ids, int n)
{
  int bus, dev, fn, k;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0), v;
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if ((id & 0xFFFF) == vendor)
          for (k = 0; k < n; k++)
            if ((id >> 16) == ids[k]) {
              memset(p, 0, sizeof *p);
              p->bus = bus; p->dev = dev; p->fn = fn;
              p->vendor = vendor;
              p->device = (uint16_t)(id >> 16);
              v = pci_read32(bus, dev, fn, 0x2C);
              p->subvendor = (uint16_t)(v & 0xFFFF);
              p->subdevice = (uint16_t)(v >> 16);
              p->revision = (uint8_t)(pci_read32(bus, dev, fn, 8) & 0xFF);
              p->irq = (uint8_t)(pci_read32(bus, dev, fn, 0x3C) & 0xFF);
              return 0;
            }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;   /* (one function) */
      }
  return -1;
}

static int cap_of(int b, int d, int f, int id)
{
  int at, n = 0;
  if (!(pci_read32(b, d, f, 4) & (1u << 20))) return 0;   /* (no capabilities) */
  at = pci_read32(b, d, f, 0x34) & 0xFC;
  while (at && n++ < 48) {
    unsigned int v = pci_read32(b, d, f, at);
    if ((int)(v & 0xFF) == id) return at;
    at = (v >> 8) & 0xFC;
  }
  return 0;
}

int wpci_cap(const struct wpci * p, int id)
{
  return cap_of(p->bus, p->dev, p->fn, id);
}

/* the bridge whose secondary bus is sec, or -1 */
static int bridge_of(int sec, int * bb, int * bd, int * bf)
{
  int bus, dev, fn;
  for (bus = 0; bus < 256; bus++)
    for (dev = 0; dev < 32; dev++)
      for (fn = 0; fn < 8; fn++) {
        unsigned int id = pci_read32(bus, dev, fn, 0);
        if (id == 0xFFFFFFFF || id == 0) { if (fn == 0) break; continue; }
        if (((pci_read32(bus, dev, fn, 12) >> 16) & 0x7F) == 1 &&
            (int)((pci_read32(bus, dev, fn, 0x18) >> 8) & 0xFF) == sec) {
          *bb = bus; *bd = dev; *bf = fn;
          return 0;
        }
        if (fn == 0 && !((pci_read32(bus, dev, 0, 12) >> 16) & 0x80)) break;
      }
  return -1;
}

void wpci_diag(const struct wpci * p, const char * when)
{
  int e = wpci_cap(p, 0x10), bb, bd, bf, be = 0, br = bridge_of(p->bus, &bb, &bd, &bf) == 0;
  if (br) be = cap_of(bb, bd, bf, 0x10);
  say("PCI %s: card command %04x status %04x, PCIe device status %04x; bridge command %04x status %04x, secondary status %04x, PCIe device status %04x",
      when, pci_read32(p->bus, p->dev, p->fn, 4) & 0xFFFF, pci_read32(p->bus, p->dev, p->fn, 4) >> 16,
      e ? pci_read32(p->bus, p->dev, p->fn, e + 8) >> 16 : 0, br ? pci_read32(bb, bd, bf, 4) & 0xFFFF : 0,
      br ? pci_read32(bb, bd, bf, 4) >> 16 : 0, br ? pci_read32(bb, bd, bf, 0x1C) >> 16 : 0,
      be ? pci_read32(bb, bd, bf, be + 8) >> 16 : 0);
}

int wpci_setup(struct wpci * p, unsigned int max)
{
  unsigned int cmd, bar, sz, size, v;
  uint64_t addr;
  int pm, d, sec = p->bus, bb, bd, bf, n = 0;

  pm = wpci_cap(p, 0x01);                       /* (power management) */
  if (pm) {
    v = pci_read32(p->bus, p->dev, p->fn, pm + 4);
    d = (int)(v & 3);
    if (d) {                                    /* (D3hot after the firmware: to D0, 10 ms to wake) */
      pci_write32(p->bus, p->dev, p->fn, pm + 4, v & ~3u);
      mynos_sleep(10000);
      say("PCI: power state D%d -> D%u", d, pci_read32(p->bus, p->dev, p->fn, pm + 4) & 3);
    }
  }
  p->pcie = wpci_cap(p, 0x10) != 0;
  /* pci_enable_bridge: memory and bus mastering on each bridge up to the
     root (without a bridge's bus mastering the card's DMA does not
     reach memory) */
  while (sec != 0 && n++ < 8 && bridge_of(sec, &bb, &bd, &bf) == 0) {
    unsigned int c = pci_read32(bb, bd, bf, 4);
    if ((c & 0x6) != 0x6) pci_write16(bb, bd, bf, 4, (c & 0xFFFF) | 0x6);
    say("PCI: bridge %02x:%02x.%x above bus %02x: command %04x -> %04x, status %04x",
        bb, bd, bf, sec, c & 0xFFFF, pci_read32(bb, bd, bf, 4) & 0xFFFF, c >> 16);
    sec = bb;
  }

  cmd = pci_read32(p->bus, p->dev, p->fn, 4) & 0xFFFF;
  pci_write32(p->bus, p->dev, p->fn, 4, cmd & ~0x7u);     /* (decoding off while BAR0 is sized) */
  bar = pci_read32(p->bus, p->dev, p->fn, 0x10);
  pci_write32(p->bus, p->dev, p->fn, 0x10, 0xFFFFFFFF);
  sz = pci_read32(p->bus, p->dev, p->fn, 0x10);
  pci_write32(p->bus, p->dev, p->fn, 0x10, bar);
  size = ~(sz & ~0xFu) + 1;
  addr = bar & ~(uint64_t)0xF;
  if ((bar & 6) == 4) addr |= (uint64_t)pci_read32(p->bus, p->dev, p->fn, 0x14) << 32;

  v = pci_read32(p->bus, p->dev, p->fn, 0x0C);
  if ((v & 0xFF) == 0)                          /* (the cache line size: 64 bytes, in words) */
    pci_write8(p->bus, p->dev, p->fn, 0x0C, 64 / 4);
  if (((v >> 8) & 0xFF) == 0)                   /* (the latency timer, if the firmware left none) */
    pci_write8(p->bus, p->dev, p->fn, 0x0D, 0x40);
  pci_write32(p->bus, p->dev, p->fn, 4, (cmd & ~0x1u) | 0x6 | 0x400);   /* memory, bus master; INTx off */

  say("PCI: command %04x -> %04x, power state D%d, cache line %u, latency timer %02x, BAR0 %08x%s (%u KB), %s",
      cmd, pci_read32(p->bus, p->dev, p->fn, 4) & 0xFFFF, pm ? (int)(pci_read32(p->bus, p->dev, p->fn, pm + 4) & 3) : -1,
      pci_read32(p->bus, p->dev, p->fn, 0x0C) & 0xFF, (pci_read32(p->bus, p->dev, p->fn, 0x0C) >> 8) & 0xFF,
      bar, (bar & 6) == 4 ? " (64-bit)" : "", size >> 10, p->pcie ? "PCI Express" : "PCI");
  if (bar & 1) { say("BAR0 is an I/O port, not memory"); return -1; }
  if (addr == 0) { say("BAR0 not assigned by the firmware"); return -1; }
  if (size < 0x1000 || (size & (size - 1))) {
    say("BAR0's size read as %08x: %u KB mapped", sz, max >> 10);
    size = max;
  }
  if (size > max) size = max;
  addr = pci_cpu_address((unsigned long)addr);
  if (addr != (unsigned long)addr) { say("its registers at %llx: out of reach", (unsigned long long)addr); return -1; }
  p->regs = mynos_mapPhysical((unsigned long)addr, (int)(size / 4096));
  if (!p->regs) { say("cannot map its registers at %llx", (unsigned long long)addr); return -1; }
  p->size = size;
  say("registers at %llx, %u KB mapped", (unsigned long long)addr, size >> 10);
  return 0;
}
