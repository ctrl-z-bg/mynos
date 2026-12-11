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
 * the owner to bring back on the USB stick (mynos-gx3x): /disk/hwinfo, if
 * it is there (the switch), then a folder named by the processor (its
 * brand string without the maker, the trademarks and the speed:
 * Celeron-N4120, Atom-N270), so that one stick carries several machines'
 * files. hwinfo, i2chid and displayd's igfx write there.
 */

#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <mynos.h>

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
}

int mynos_hwinfoDir(char * out, int max)
{
  struct stat st;
  char name[64];
  if (stat("/disk/hwinfo", &st) != 0 || !S_ISDIR(st.st_mode)) return -1;
  machine_name(name, sizeof name);
  snprintf(out, max, "/disk/hwinfo/%s", name);
  mkdir(out, 0755);
  return stat(out, &st) == 0 && S_ISDIR(st.st_mode) ? 0 : -1;
}
