/*
  MyNOS: ACPICA's OS layer (mynos-gx3x.14), what the interpreter asks of
  the system it runs on: memory, the physical pages of the tables and of
  AML's regions, I/O ports, PCI's configuration, locks, semaphores,
  threads, time, its messages.

  Copyright (C) 2026 MyNOS's authors.
  SPDX-License-Identifier: GPL-2.0-or-later

  acpid is a driver (the io privilege): its ports are its own (IOPL 3),
  physical pages come through mapPhysical (any page the firmware's memory
  map does not give as RAM: the tables, the BIOS's area, a device's
  registers), PCI's configuration through the kernel's call (103).
  mapPhysical has no undo: a mapping is kept and used again for the same
  pages (the tables and AML's regions are a few).
*/

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <time.h>
#include <pthread.h>
#include <mynos.h>

#include "acpi.h"

unsigned int pci_read32(int bus, int dev, int fn, int reg);            /* libmynos */
void pci_write32(int bus, int dev, int fn, int reg, unsigned int v);
void pci_write16(int bus, int dev, int fn, int reg, unsigned int v);
void pci_write8(int bus, int dev, int fn, int reg, unsigned int v);

/* ---- the root pointer: the kernel's copy (Multiboot2's, under UEFI
   the only one), at an address no table has; else ACPICA's search of the
   BIOS's areas ---- */

#define RSDP_HERE 0xFFFF0000u
static unsigned char rsdp[36];
static int rsdp_got;

ACPI_STATUS AcpiOsInitialize(void) { return AE_OK; }
ACPI_STATUS AcpiOsTerminate(void) { return AE_OK; }

ACPI_PHYSICAL_ADDRESS AcpiOsGetRootPointer(void)
{
  ACPI_PHYSICAL_ADDRESS a = 0;
  if (mynos_acpiTable(-2, rsdp, sizeof rsdp) >= 20 && !memcmp(rsdp, "RSD PTR ", 8)) {
    rsdp_got = 1;
    return RSDP_HERE;
  }
  if (AcpiFindRootPointer(&a) == AE_OK) return a;
  return 0;
}

ACPI_STATUS AcpiOsPredefinedOverride(const ACPI_PREDEFINED_NAMES * init, ACPI_STRING * value)
{
  (void)init;
  *value = NULL;
  return AE_OK;
}

ACPI_STATUS AcpiOsTableOverride(ACPI_TABLE_HEADER * existing, ACPI_TABLE_HEADER ** table)
{
  (void)existing;
  *table = NULL;
  return AE_OK;
}

ACPI_STATUS AcpiOsPhysicalTableOverride(ACPI_TABLE_HEADER * existing, ACPI_PHYSICAL_ADDRESS * address,
                                        UINT32 * length)
{
  (void)existing;
  *address = 0;
  *length = 0;
  return AE_OK;
}

/* ---- physical pages ---- */

#define MAXMAP 256
static struct map { unsigned long long base; unsigned long pages; unsigned char * va; } maps[MAXMAP];
static int nmaps;
static pthread_mutex_t map_mx = PTHREAD_MUTEX_INITIALIZER;

void * AcpiOsMapMemory(ACPI_PHYSICAL_ADDRESS where, ACPI_SIZE length)
{
  unsigned long long base = (unsigned long long)where & ~0xFFFULL, end;
  unsigned long pages;
  unsigned char * va = NULL;
  int i;
  if (rsdp_got && where >= RSDP_HERE && where + length <= RSDP_HERE + sizeof rsdp)
    return rsdp + (where - RSDP_HERE);
  if (!length) length = 1;
  end = ((unsigned long long)where + length + 0xFFF) & ~0xFFFULL;
  pages = (unsigned long)((end - base) >> 12);
  pthread_mutex_lock(&map_mx);
  for (i = 0; i < nmaps; i++)
    if (maps[i].base <= base && maps[i].base + ((unsigned long long)maps[i].pages << 12) >= end) {
      va = maps[i].va + (where - maps[i].base);
      break;
    }
  if (!va && nmaps < MAXMAP && base == (unsigned long)base) {
    unsigned char * m = mynos_mapPhysical((unsigned long)base, (int)pages);
    if (m) {
      maps[nmaps].base = base;
      maps[nmaps].pages = pages;
      maps[nmaps].va = m;
      nmaps++;
      va = m + (where - base);
    }
  }
  pthread_mutex_unlock(&map_mx);
  if (!va) mynos_log("acpid: physical %llx (%lu bytes) not mapped\n", (unsigned long long)where, (unsigned long)length);
  return va;
}

void AcpiOsUnmapMemory(void * where, ACPI_SIZE length)
{
  (void)where;
  (void)length;                         /* (kept: mapped again for the same pages) */
}

ACPI_STATUS AcpiOsGetPhysicalAddress(void * logical, ACPI_PHYSICAL_ADDRESS * physical)
{
  int i;
  for (i = 0; i < nmaps; i++)
    if ((unsigned char *)logical >= maps[i].va && (unsigned char *)logical < maps[i].va + (maps[i].pages << 12)) {
      *physical = maps[i].base + ((unsigned char *)logical - maps[i].va);
      return AE_OK;
    }
  return AE_ERROR;
}

BOOLEAN AcpiOsReadable(void * p, ACPI_SIZE n) { (void)p; (void)n; return TRUE; }
BOOLEAN AcpiOsWritable(void * p, ACPI_SIZE n) { (void)p; (void)n; return TRUE; }

ACPI_STATUS AcpiOsReadMemory(ACPI_PHYSICAL_ADDRESS address, UINT64 * value, UINT32 width)
{
  void * p = AcpiOsMapMemory(address, width / 8);
  if (!p) return AE_NOT_EXIST;
  switch (width) {
  case 8: *value = *(volatile UINT8 *)p; break;
  case 16: *value = *(volatile UINT16 *)p; break;
  case 32: *value = *(volatile UINT32 *)p; break;
  case 64: *value = *(volatile UINT64 *)p; break;
  default: return AE_BAD_PARAMETER;
  }
  return AE_OK;
}

ACPI_STATUS AcpiOsWriteMemory(ACPI_PHYSICAL_ADDRESS address, UINT64 value, UINT32 width)
{
  void * p = AcpiOsMapMemory(address, width / 8);
  if (!p) return AE_NOT_EXIST;
  switch (width) {
  case 8: *(volatile UINT8 *)p = (UINT8)value; break;
  case 16: *(volatile UINT16 *)p = (UINT16)value; break;
  case 32: *(volatile UINT32 *)p = (UINT32)value; break;
  case 64: *(volatile UINT64 *)p = value; break;
  default: return AE_BAD_PARAMETER;
  }
  return AE_OK;
}

/* ---- memory ---- */

void * AcpiOsAllocate(ACPI_SIZE size) { return malloc(size); }
void AcpiOsFree(void * p) { free(p); }

/* ---- I/O ports (a PC's; elsewhere none) ---- */

ACPI_STATUS AcpiOsReadPort(ACPI_IO_ADDRESS address, UINT32 * value, UINT32 width)
{
#if defined __x86_64__ || defined __i386__
  unsigned short port = (unsigned short)address;
  switch (width) {
  case 8: { UINT8 v; __asm__ volatile ("inb %w1, %0" : "=a"(v) : "Nd"(port)); *value = v; break; }
  case 16: { UINT16 v; __asm__ volatile ("inw %w1, %0" : "=a"(v) : "Nd"(port)); *value = v; break; }
  case 32: { UINT32 v; __asm__ volatile ("inl %w1, %0" : "=a"(v) : "Nd"(port)); *value = v; break; }
  default: return AE_BAD_PARAMETER;
  }
  return AE_OK;
#else
  (void)address; (void)width;
  *value = 0xFFFFFFFF;
  return AE_SUPPORT;
#endif
}

ACPI_STATUS AcpiOsWritePort(ACPI_IO_ADDRESS address, UINT32 value, UINT32 width)
{
#if defined __x86_64__ || defined __i386__
  unsigned short port = (unsigned short)address;
  switch (width) {
  case 8: __asm__ volatile ("outb %b0, %w1" : : "a"((UINT8)value), "Nd"(port)); break;
  case 16: __asm__ volatile ("outw %w0, %w1" : : "a"((UINT16)value), "Nd"(port)); break;
  case 32: __asm__ volatile ("outl %0, %w1" : : "a"(value), "Nd"(port)); break;
  default: return AE_BAD_PARAMETER;
  }
  return AE_OK;
#else
  (void)address; (void)value; (void)width;
  return AE_SUPPORT;
#endif
}

/* ---- PCI's configuration: read a whole register, the part asked for
   taken out; written at its own width (a byte written alone: the others
   of its register are not written again, mynos-gx3x.13's lesson) ---- */

ACPI_STATUS AcpiOsReadPciConfiguration(ACPI_PCI_ID * id, UINT32 reg, UINT64 * value, UINT32 width)
{
  unsigned int v;
  if (id->Segment != 0) return AE_SUPPORT;
  v = pci_read32(id->Bus, id->Device, id->Function, (int)(reg & ~3u));
  switch (width) {
  case 8: *value = (v >> (8 * (reg & 3))) & 0xFF; break;
  case 16: *value = (v >> (8 * (reg & 2))) & 0xFFFF; break;
  case 32: *value = v; break;
  case 64: *value = v | (UINT64)pci_read32(id->Bus, id->Device, id->Function, (int)(reg & ~3u) + 4) << 32; break;
  default: return AE_BAD_PARAMETER;
  }
  return AE_OK;
}

ACPI_STATUS AcpiOsWritePciConfiguration(ACPI_PCI_ID * id, UINT32 reg, UINT64 value, UINT32 width)
{
  if (id->Segment != 0) return AE_SUPPORT;
  switch (width) {
  case 8: pci_write8(id->Bus, id->Device, id->Function, (int)reg, (unsigned int)value & 0xFF); break;
  case 16: pci_write16(id->Bus, id->Device, id->Function, (int)reg, (unsigned int)value & 0xFFFF); break;
  case 32: pci_write32(id->Bus, id->Device, id->Function, (int)reg, (unsigned int)value); break;
  case 64:
    pci_write32(id->Bus, id->Device, id->Function, (int)reg, (unsigned int)value);
    pci_write32(id->Bus, id->Device, id->Function, (int)reg + 4, (unsigned int)(value >> 32));
    break;
  default: return AE_BAD_PARAMETER;
  }
  return AE_OK;
}

/* ---- locks (short: spun), semaphores (MyNOS's, a timeout by tries) ---- */

ACPI_STATUS AcpiOsCreateLock(ACPI_SPINLOCK * out)
{
  pthread_mutex_t * m = malloc(sizeof *m);
  if (!m) return AE_NO_MEMORY;
  pthread_mutex_init(m, NULL);
  *out = m;
  return AE_OK;
}

void AcpiOsDeleteLock(ACPI_SPINLOCK l)
{
  if (l) { pthread_mutex_destroy((pthread_mutex_t *)l); free(l); }
}

ACPI_CPU_FLAGS AcpiOsAcquireLock(ACPI_SPINLOCK l)
{
  pthread_mutex_lock((pthread_mutex_t *)l);
  return 0;
}

void AcpiOsReleaseLock(ACPI_SPINLOCK l, ACPI_CPU_FLAGS flags)
{
  (void)flags;
  pthread_mutex_unlock((pthread_mutex_t *)l);
}

ACPI_STATUS AcpiOsCreateSemaphore(UINT32 max, UINT32 initial, ACPI_SEMAPHORE * out)
{
  int s;
  (void)max;
  if (!out) return AE_BAD_PARAMETER;
  s = mynos_initSem(initial);
  if (s < 0) return AE_NO_MEMORY;
  *out = (ACPI_SEMAPHORE)(long)(s + 1);           /* (never NULL: ACPICA's "none") */
  return AE_OK;
}

ACPI_STATUS AcpiOsDeleteSemaphore(ACPI_SEMAPHORE h)
{
  if (!h) return AE_BAD_PARAMETER;
  mynos_freeSem((int)(long)h - 1);
  return AE_OK;
}

static long long now_ms(void)
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (long long)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

ACPI_STATUS AcpiOsWaitSemaphore(ACPI_SEMAPHORE h, UINT32 units, UINT16 timeout)
{
  int s = (int)(long)h - 1;
  UINT32 got = 0;
  long long until = now_ms() + timeout;
  if (!h) return AE_BAD_PARAMETER;
  while (got < units) {
    if (timeout == ACPI_WAIT_FOREVER) { mynos_P(s); got++; continue; }
    if (mynos_tryP(s) == 0) { got++; continue; }
    if (now_ms() >= until) {
      while (got--) mynos_V(s);                  /* (all or none) */
      return AE_TIME;
    }
    mynos_sleep(1000);
  }
  return AE_OK;
}

ACPI_STATUS AcpiOsSignalSemaphore(ACPI_SEMAPHORE h, UINT32 units)
{
  int s = (int)(long)h - 1;
  if (!h) return AE_BAD_PARAMETER;
  while (units--) mynos_V(s);
  return AE_OK;
}

/* ---- threads, time ---- */

ACPI_THREAD_ID AcpiOsGetThreadId(void)
{
  ACPI_THREAD_ID t = (ACPI_THREAD_ID)(unsigned long)pthread_self();
  return t ? t : 1;                             /* (0: ACPICA's "no thread") */
}

struct job { ACPI_OSD_EXEC_CALLBACK f; void * ctx; };
static int jobs_running;

static void * job_run(void * arg)
{
  struct job j = *(struct job *)arg;
  free(arg);
  j.f(j.ctx);
  __sync_fetch_and_sub(&jobs_running, 1);
  return NULL;
}

ACPI_STATUS AcpiOsExecute(ACPI_EXECUTE_TYPE type, ACPI_OSD_EXEC_CALLBACK f, void * ctx)
{
  pthread_t t;
  struct job * j = malloc(sizeof *j);
  (void)type;
  if (!j) return AE_NO_MEMORY;
  j->f = f;
  j->ctx = ctx;
  __sync_fetch_and_add(&jobs_running, 1);
  if (pthread_create(&t, NULL, job_run, j)) {
    __sync_fetch_and_sub(&jobs_running, 1);
    free(j);
    return AE_ERROR;
  }
  pthread_detach(t);
  return AE_OK;
}

void AcpiOsWaitEventsComplete(void)
{
  while (jobs_running > 0) mynos_sleep(1000);
}

void AcpiOsSleep(UINT64 ms) { mynos_sleep((unsigned long)ms * 1000); }

void AcpiOsStall(UINT32 us)
{
  struct timespec a, b;
  clock_gettime(CLOCK_MONOTONIC, &a);
  do clock_gettime(CLOCK_MONOTONIC, &b);
  while ((b.tv_sec - a.tv_sec) * 1000000L + (b.tv_nsec - a.tv_nsec) / 1000 < (long)us);
}

UINT64 AcpiOsGetTimer(void)                     /* (100 ns units) */
{
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (UINT64)t.tv_sec * 10000000ULL + (UINT64)t.tv_nsec / 100;
}

/* ---- the SCI (mynos-gx3x.14.3): ACPICA's handler run every 100 ms by a
   thread of ours, not on the interrupt. It reads the fixed events' and
   the GPEs' status registers and dispatches what is set: a lid, a button,
   the EC's queries wait 100 ms at most. (The SCI's line, level-triggered
   and shared, through the 8259 MyNOS still drives on a PC: later, with
   the IOAPIC, mynos-gx3x.5) ---- */

static ACPI_OSD_HANDLER sci_handler;
static void * sci_ctx;
static int sci_started;

static void * sci_thread(void * arg)
{
  (void)arg;
  for (;;) {
    ACPI_OSD_HANDLER h = sci_handler;
    if (h) h(sci_ctx);
    mynos_sleep(100000);
  }
  return NULL;
}

ACPI_STATUS AcpiOsInstallInterruptHandler(UINT32 irq, ACPI_OSD_HANDLER h, void * ctx)
{
  pthread_t t;
  if (!h) return AE_BAD_PARAMETER;
  if (sci_handler) return AE_ALREADY_EXISTS;
  sci_ctx = ctx;
  sci_handler = h;
  if (!sci_started) {
    sci_started = 1;
    if (pthread_create(&t, NULL, sci_thread, NULL)) return AE_ERROR;
    pthread_detach(t);
  }
  mynos_log("acpid: the SCI (IRQ %u) served every 100 ms\n", irq);
  return AE_OK;
}

ACPI_STATUS AcpiOsRemoveInterruptHandler(UINT32 irq, ACPI_OSD_HANDLER h)
{
  (void)irq;
  if (h != sci_handler) return AE_NOT_EXIST;
  sci_handler = NULL;
  return AE_OK;
}

/* ---- the global lock (acmynos.h): bit 0 pending, bit 1 owned ---- */

int acpi_mynos_acquire_global_lock(volatile unsigned int * lock)
{
  unsigned int old, new;
  do {
    old = *lock;
    new = ((old & ~3u) + 2) + ((old >> 1) & 1);   /* owned; pending if it was owned */
  } while (!__sync_bool_compare_and_swap(lock, old, new));
  return (new & 3) < 3;                         /* ours, unless now only pending */
}

int acpi_mynos_release_global_lock(volatile unsigned int * lock)
{
  unsigned int old, new;
  do {
    old = *lock;
    new = old & ~3u;
  } while (!__sync_bool_compare_and_swap(lock, old, new));
  return old & 1;                               /* somebody waits: tell them */
}

/* ---- the firmware's signals, sleep ---- */

ACPI_STATUS AcpiOsSignal(UINT32 function, void * info)
{
  if (function == ACPI_SIGNAL_FATAL) {
    ACPI_SIGNAL_FATAL_INFO * f = info;
    mynos_log("acpid: the firmware's Fatal: type %x, code %x, argument %x\n", f->Type, f->Code, f->Argument);
  }
  return AE_OK;
}

ACPI_STATUS AcpiOsEnterSleep(UINT8 state, UINT32 a, UINT32 b)
{
  (void)state; (void)a; (void)b;
  return AE_OK;
}

/* ---- messages: ACPICA's pieces gathered into lines, each one logged ---- */

static char line[512];
static int line_len;
static pthread_mutex_t line_mx = PTHREAD_MUTEX_INITIALIZER;

void AcpiOsVprintf(const char * fmt, va_list args)
{
  char buf[512];
  int i;
  vsnprintf(buf, sizeof buf, fmt, args);
  pthread_mutex_lock(&line_mx);
  for (i = 0; buf[i]; i++) {
    if (buf[i] == '\n' || line_len == (int)sizeof line - 1) {
      line[line_len] = 0;
      if (line_len) mynos_log("acpid: %s\n", line);
      line_len = 0;
      if (buf[i] == '\n') continue;
    }
    line[line_len++] = buf[i];
  }
  pthread_mutex_unlock(&line_mx);
}

void ACPI_INTERNAL_VAR_XFACE AcpiOsPrintf(const char * fmt, ...)
{
  va_list a;
  va_start(a, fmt);
  AcpiOsVprintf(fmt, a);
  va_end(a);
}

void AcpiOsRedirectOutput(void * destination) { (void)destination; }
