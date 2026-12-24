/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A PC's Wi-Fi card on PCI (wpci.c): found by its IDs, brought to D0,
   its bridges' and its own memory decoding and bus mastering on (INTx
   off: the drivers poll), BAR0 mapped; each step said (sta_say). What
   athd's and ath5kd's ath_pci_setup do, written once for the drivers
   after them (rt2860d first). */

#ifndef __WPCI_H__
#define __WPCI_H__

#include <stdint.h>

struct wpci {
  int bus, dev, fn;
  uint16_t vendor, device, subvendor, subdevice;
  uint8_t revision, irq;
  volatile uint8_t * regs;             /* BAR0, mapped */
  unsigned int size;                   /* (bytes mapped) */
  int pcie;                            /* a PCI Express capability */
};

/* the first function of vendor whose device is one of ids[0..n-1]: 0,
   or -1 (none) */
int wpci_find(struct wpci * p, uint16_t vendor, const uint16_t * ids, int n);
/* the offset of capability id in the card's configuration space, or 0 */
int wpci_cap(const struct wpci * p, int id);
/* the card made ready (D0, bridges, command, BAR0 mapped, size bytes at
   most, at least what it says it has if less): 0, or -1 */
int wpci_setup(struct wpci * p, unsigned int size);
/* the card's and its bridge's error bits, said at a step */
void wpci_diag(const struct wpci * p, const char * when);

#endif
