/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
*/

/*
 * The folder where a program writes what it found about this machine, for
 * the owner to bring back on the USB stick (mynos-gx3x): /var/hwinfo, if
 * it is there (the switch), then a folder named by the processor (its
 * brand string without the maker, the trademarks and the speed:
 * Celeron-N4120, Atom-N270) and, on a PC, the board's maker and model as
 * PCI gives them (Atom-N270-Samsung-c056, Atom-N270-Acer-...: the Samsung
 * N510 and the Acer Aspire One share their processor, and the second
 * machine's files replaced the first's on 2026-12-28), so that one stick
 * carries several machines' files. hwinfo, i2chid and displayd's igfx
 * write there.
 */

#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <mynos.h>

#if defined __x86_64__ || defined __i386__
unsigned int pci_read32(int bus, int dev, int fn, int reg);

static const char * maker(unsigned int v)
{
  static const struct { unsigned int id; const char * name; } t[] = {
    { 0x1025, "Acer" }, { 0x144d, "Samsung" }, { 0x1043, "ASUS" }, { 0x103c, "HP" }, { 0x17aa, "Lenovo" },
    { 0x1028, "Dell" }, { 0x1179, "Toshiba" }, { 0x104d, "Sony" }, { 0x1462, "MSI" }, { 0x1458, "Gigabyte" },
    { 0x1849, "ASRock" }, { 0x152d, "Quanta" }, { 0x1d05, "Tongfang" }, { 0x1558, "Clevo" }, { 0x8086, "Intel" },
    { 0x1022, "AMD" }, { 0x10de, "NVIDIA" }, { 0x1734, "Fujitsu" }, { 0x1071, "Mitac" }, { 0x1631, "Packard-Bell" } };
  unsigned int i;
  for (i = 0; i < sizeof t / sizeof t[0]; i++) if (t[i].id == v) return t[i].name;
  return NULL;
}

/* the board: the first device on bus 0 whose subsystem is another maker's
   than its chip's (the laptop's maker, its model), else the host bridge's
   subsystem (a board that gives only the chips' makers: the BMAX Y11's) */
static void board(char * out, int max)
{
  unsigned int dev, fn, id, sub, pick = 0;
  out[0] = 0;
  for (dev = 0; dev < 32 && !pick; dev++)
    for (fn = 0; fn < 8; fn++) {
      id = pci_read32(0, (int)dev, (int)fn, 0);
      if (id == (unsigned int)MYNOS_ERR_DENY) return;  /* (no io privilege: the call refused; the processor's name alone) */
      if (id == 0xFFFFFFFFu || id == 0 || (id & 0xFFFF) == 0xFFFF) { if (fn == 0) break; continue; }
      sub = pci_read32(0, (int)dev, (int)fn, 0x2C);
      if (sub && sub != 0xFFFFFFFFu && (sub & 0xFFFF) != (id & 0xFFFF)) { pick = sub; break; }
      if (fn == 0 && !((pci_read32(0, (int)dev, 0, 12) >> 16) & 0x80)) break;
    }
  if (!pick) {
    sub = pci_read32(0, 0, 0, 0x2C);
    if (sub && sub != 0xFFFFFFFFu) pick = sub;
  }
  if (!pick) return;
  if (maker(pick & 0xFFFF)) snprintf(out, max, "%s-%04x", maker(pick & 0xFFFF), pick >> 16);
  else snprintf(out, max, "%04x-%04x", pick & 0xFFFF, pick >> 16);
}
#endif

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
#if defined __x86_64__ || defined __i386__
  {
    char b[32];
    board(b, sizeof b);
    if (b[0] && (int)(strlen(out) + 1 + strlen(b)) < max) { strcat(out, "-"); strcat(out, b); }
  }
#endif
}

int mynos_hwinfoDir(char * out, int max)
{
  struct stat st;
  char name[64];
  if (stat("/var/hwinfo", &st) != 0 || !S_ISDIR(st.st_mode)) return -1;
  machine_name(name, sizeof name);
  snprintf(out, max, "/var/hwinfo/%s", name);
  mkdir(out, 0755);
  return stat(out, &st) == 0 && S_ISDIR(st.st_mode) ? 0 : -1;
}
