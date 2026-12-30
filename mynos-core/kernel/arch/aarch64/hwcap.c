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
 * What this processor has beyond ARMv8.0 (mynos-3709), for the programs'
 * auxiliary vector (AT_HWCAP, AT_HWCAP2: initstack.c). A program cannot
 * read the ID registers itself (EL0 traps), so without this every library
 * that chooses its code at run time takes the plainest: a Pi 5's AES,
 * SHA-2, dot product and LSE atomics were never used.
 *
 * The bits are Linux's (asm/hwcap.h), since the libraries test those. Only
 * what works with nothing done by the kernel is told: new instructions on
 * the registers there are. Not SVE and SME (registers to save), pointer
 * authentication and MTE (keys and tags to manage), DC CVAP, nor
 * HWCAP_CPUID (ID registers read through the kernel).
 *
 * All the processors are taken to be alike, as they are on every machine
 * MyNOS runs on; one with two kinds would need what both have.
 */

#include "global.h"

#define ISAR0 0
#define ISAR1 1
#define PFR0  2

/* reg's field at shift, of 4 bits, at least min: bit of AT_HWCAP (word 0)
   or AT_HWCAP2 (1) */
static const struct { ubyte_t reg, shift, min, word, bit; } features[] = {
  { ISAR0,  4, 1, 0,  3 },              /* AES */
  { ISAR0,  4, 2, 0,  4 },              /* PMULL */
  { ISAR0,  8, 1, 0,  5 },              /* SHA1 */
  { ISAR0, 12, 1, 0,  6 },              /* SHA2 (SHA-256) */
  { ISAR0, 12, 2, 0, 21 },              /* SHA512 */
  { ISAR0, 16, 1, 0,  7 },              /* CRC32 */
  { ISAR0, 20, 2, 0,  8 },              /* ATOMICS (LSE) */
  { ISAR0, 28, 1, 0, 12 },              /* ASIMDRDM */
  { ISAR0, 32, 1, 0, 17 },              /* SHA3 */
  { ISAR0, 44, 1, 0, 20 },              /* ASIMDDP (the dot product) */
  { ISAR0, 48, 1, 0, 23 },              /* ASIMDFHM */
  { ISAR1, 12, 1, 0, 13 },              /* JSCVT */
  { ISAR1, 16, 1, 0, 14 },              /* FCMA */
  { ISAR1, 20, 1, 0, 15 },              /* LRCPC */
  { ISAR1, 44, 1, 1, 14 },              /* BF16 */
  { ISAR1, 52, 1, 1, 13 },              /* I8MM */
};

unsigned long arch_hwcap(unsigned long * hwcap2)
{
  unsigned long id[3], cap[2] = { 0, 0 }, fp, simd;
  unsigned int i;
  __asm__ ("mrs %0, id_aa64isar0_el1" : "=r"(id[ISAR0]));
  __asm__ ("mrs %0, id_aa64isar1_el1" : "=r"(id[ISAR1]));
  __asm__ ("mrs %0, id_aa64pfr0_el1" : "=r"(id[PFR0]));
  for (i = 0; i < sizeof features / sizeof features[0]; i++)
    if (((id[features[i].reg] >> features[i].shift) & 15) >= features[i].min)
      cap[features[i].word] |= 1ul << features[i].bit;
  /* floating point and SIMD: 15 none, 0 there, 1 half precision too */
  fp = (id[PFR0] >> 16) & 15;
  simd = (id[PFR0] >> 20) & 15;
  if (fp != 15) cap[0] |= 1ul << 0;                     /* FP */
  if (simd != 15) cap[0] |= 1ul << 1;                   /* ASIMD */
  if (fp == 1) cap[0] |= 1ul << 9;                      /* FPHP */
  if (simd == 1) cap[0] |= 1ul << 10;                   /* ASIMDHP */
  *hwcap2 = cap[1];
  return cap[0];
}
