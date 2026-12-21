/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* native call 107 on the i386 (drivers, the io privilege): ACPI's root
   pointer (i = -2), copied into buf, as x86-64's (arch/x86_64/calls.c).
   A BIOS keeps it in its own areas: the 1 KB of the EBDA (its segment
   in the BIOS data area, at 0x40E), or 0xE0000-0xFFFFF. They are in the
   first 4 MB, mapped at linear == physical for the kernel (start.asm),
   where mapPhysical gives no driver RAM's pages: so the kernel looks.
   The tables themselves lie past the RAM the kernel counts (the
   firmware's reserved pages after it): libmynos maps them with
   mapPhysical (mynos_acpiTable, spawn.c). mynos-gx3x.14.5: the N510 and
   the Aspire One, 32-bit Atoms on a BIOS, had no ACPI at all. */

#include "global.h"
#include "kutils.h"
#include "process.h"
#include "mynos.h"
#include "mem/mem.h"

static int checksum(const uint8_t * p, uint32_t n)
{
  uint8_t s = 0;
  while (n--) s += *p++;
  return s == 0;
}

static const uint8_t * rsdp_in(uint32_t from, uint32_t to)
{
  uint32_t a;
  for (a = from; a + 20 <= to; a += 16) {
    const uint8_t * p = (const uint8_t *)a;
    if (!kmemcmp(p, "RSD PTR ", 8) && checksum(p, 20)) return p;
  }
  return NULL;
}

static const uint8_t * acpi_rsdp(void)
{
  uint32_t ebda = (uint32_t)*(const uint16_t *)0x40E << 4;
  const uint8_t * rsdp = NULL;
  if (ebda >= 0x80000 && ebda < 0xA0000) rsdp = rsdp_in(ebda, ebda + 1024);
  if (!rsdp) rsdp = rsdp_in(0xE0000, 0x100000);
  return rsdp;
}

long i386_acpi_call(long i, void * buf, long max)
{
  const uint8_t * t;
  uint32_t len;
  if (!(processTable[currProcess]->privileges & MYNOS_PRIV_IO)) return MYNOS_ERR_DENY;
  if (max < 0 || (max && !__mem_userArea(buf, (uint32_t)max))) return MYNOS_ERR_INVALID;
  if (i != -2 || !(t = acpi_rsdp())) return MYNOS_ERR_INVALID;
  len = t[15] >= 2 ? 36 : 20;
  kmemcpy(buf, t, len < (uint32_t)max ? len : (uint32_t)max);
  return len;
}
