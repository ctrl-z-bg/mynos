/*
  MyNOS: acpid, a PC's ACPI through ACPICA (mynos-gx3x.14)

  Copyright (C) 2026 MyNOS's authors.
  SPDX-License-Identifier: GPL-2.0-or-later

  The firmware's tables loaded and its AML run by ACPICA (third_party/
  acpica, its OS layer in osmynos.c). First step (mynos-gx3x.14.1): the
  namespace built and its objects initialized (_INI, _STA), the machine
  left as the firmware gave it (not switched to ACPI's mode, no events:
  mynos-gx3x.14.3), what was found in the log: the tables, the devices,
  \_S5's values (power-off, mynos-gx3x.14.4), the batteries and the AC
  adapter (mynos-gx3x.14.2). Without ACPI (a Raspberry Pi, a PC whose
  tables the kernel does not give), it ends at once.
*/

#include <stdio.h>
#include <string.h>
#include <mynos.h>

#include "acpi.h"

static int devices, shown;

/* a device of the namespace: counted; its path and _HID logged, the
   first 40 */
static ACPI_STATUS one_device(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  ACPI_DEVICE_INFO * info;
  char path[128];
  ACPI_BUFFER b = { sizeof path, path };
  (void)level; (void)ctx; (void)ret;
  devices++;
  if (AcpiGetName(h, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "?");
  if (AcpiGetObjectInfo(h, &info) != AE_OK) return AE_OK;
  if ((info->Valid & ACPI_VALID_HID) && shown < 40) {
    ACPI_OBJECT sta;
    ACPI_BUFFER sb = { sizeof sta, &sta };
    int absent = AcpiEvaluateObjectTyped(h, "_STA", NULL, &sb, ACPI_TYPE_INTEGER) == AE_OK &&
                 !(sta.Integer.Value & ACPI_STA_DEVICE_PRESENT);
    shown++;
    mynos_log("acpid:   %s %s%s\n", path, info->HardwareId.String, absent ? " (not present)" : "");
  }
  ACPI_FREE(info);
  return AE_OK;
}

static ACPI_STATUS one_battery(ACPI_HANDLE h, UINT32 level, void * ctx, void ** ret)
{
  char path[128];
  ACPI_BUFFER b = { sizeof path, path };
  (void)level; (void)ret;
  if (AcpiGetName(h, ACPI_FULL_PATHNAME, &b) != AE_OK) strcpy(path, "?");
  mynos_log("acpid: %s at %s\n", (const char *)ctx, path);
  return AE_OK;
}

int main(void)
{
  ACPI_STATUS s;
  ACPI_BUFFER b = { ACPI_ALLOCATE_BUFFER, NULL };
  UINT32 i;
#if !defined __x86_64__ && !defined __i386__
  return 0;                                     /* (no ACPI here) */
#endif
  if ((s = AcpiInitializeSubsystem()) != AE_OK) {
    mynos_log("acpid: ACPICA not started (%s)\n", AcpiFormatException(s));
    return 1;
  }
  if ((s = AcpiInitializeTables(NULL, 32, FALSE)) != AE_OK) {
    mynos_log("acpid: no ACPI tables (%s)\n", AcpiFormatException(s));
    return 0;
  }
  for (i = 0;; i++) {
    ACPI_TABLE_HEADER * t;
    if (AcpiGetTableByIndex(i, &t) != AE_OK) break;
    mynos_log("acpid: table %.4s, %u bytes, revision %u, %.6s %.8s\n", t->Signature, t->Length, t->Revision,
              t->OemId, t->OemTableId);
  }
  if ((s = AcpiLoadTables()) != AE_OK) {
    mynos_log("acpid: the tables not loaded (%s)\n", AcpiFormatException(s));
    return 1;
  }
  /* the machine as the firmware left it: not into ACPI's mode, no SCI,
     no events yet (mynos-gx3x.14.3) */
  if ((s = AcpiEnableSubsystem(ACPI_NO_ACPI_ENABLE | ACPI_NO_EVENT_INIT | ACPI_NO_HANDLER_INIT)) != AE_OK)
    mynos_log("acpid: AcpiEnableSubsystem: %s\n", AcpiFormatException(s));
  if ((s = AcpiInitializeObjects(ACPI_FULL_INITIALIZATION)) != AE_OK)
    mynos_log("acpid: AcpiInitializeObjects: %s\n", AcpiFormatException(s));
  AcpiWalkNamespace(ACPI_TYPE_DEVICE, ACPI_ROOT_OBJECT, ACPI_UINT32_MAX, one_device, NULL, NULL, NULL);
  mynos_log("acpid: %d devices in the namespace (%d with a _HID shown)\n", devices, shown);
  if ((s = AcpiEvaluateObject(NULL, "\\_S5", NULL, &b)) == AE_OK) {
    ACPI_OBJECT * o = b.Pointer;
    if (o->Type == ACPI_TYPE_PACKAGE && o->Package.Count >= 2 && o->Package.Elements[0].Type == ACPI_TYPE_INTEGER &&
        o->Package.Elements[1].Type == ACPI_TYPE_INTEGER)
      mynos_log("acpid: \\_S5: SLP_TYPa %llu, SLP_TYPb %llu\n",
                (unsigned long long)o->Package.Elements[0].Integer.Value,
                (unsigned long long)o->Package.Elements[1].Integer.Value);
    ACPI_FREE(b.Pointer);
  } else
    mynos_log("acpid: \\_S5: %s\n", AcpiFormatException(s));
  AcpiGetDevices("PNP0C0A", one_battery, "a battery", NULL);
  AcpiGetDevices("ACPI0003", one_battery, "an AC adapter", NULL);
  return 0;
}
