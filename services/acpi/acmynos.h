/*
  MyNOS: what ACPICA takes from its host before its own headers (the
  build's -include), mynos-gx3x.14.3.

  Copyright (C) 2026 MyNOS's authors.
  SPDX-License-Identifier: GPL-2.0-or-later

  The global lock (the FACS's word the firmware's SMM and the OS share,
  ACPI's 5.2.10.1): taken and given back with a compare-and-swap, as
  Linux's __acpi_acquire_global_lock. ACPICA's default for a program
  outside a kernel takes it without asking: wrong once acpid serves
  events and the EC beside the firmware.
*/

#ifndef ACMYNOS_H
#define ACMYNOS_H

int acpi_mynos_acquire_global_lock(volatile unsigned int * lock);   /* non-zero: ours */
int acpi_mynos_release_global_lock(volatile unsigned int * lock);   /* non-zero: one waits */

#define ACPI_ACQUIRE_GLOBAL_LOCK(FacsPtr, Acquired) \
  ((Acquired) = acpi_mynos_acquire_global_lock((volatile unsigned int *)&(FacsPtr)->GlobalLock))
#define ACPI_RELEASE_GLOBAL_LOCK(FacsPtr, Pending) \
  ((Pending) = acpi_mynos_release_global_lock((volatile unsigned int *)&(FacsPtr)->GlobalLock))

#endif
