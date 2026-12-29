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
 * radeon_core.h: gpud's core for an AMD Radeon (mynos-rawl.1;
 * doc/decisions/gpu.md), what gpud's modules are written against: the
 * engines' own files, and the video decoder's (UVD), another session's.
 *
 * gpud is the one process that owns the GPU's shared parts: its
 * registers (but the display controller's, which are displayd's), the
 * memory controller as the firmware left it, the GART (VM context 0), the
 * video memory after displayd's, the engines. A module never maps the
 * registers itself, never programs the memory controller or the GART, and
 * takes its memory from here.
 *
 * Every function may be called from any of gpud's threads. No interrupts:
 * an engine's progress is polled, every wait bounded (rc_wait_reg,
 * rc_wait_mem). MyNOS's clock has 1 ms ticks: for shorter delays
 * rc_udelay (a cycle counter calibrated against it), never usleep.
 *
 * Kept small and stable: what is added later is added at the end.
 */

#ifndef RADEON_CORE_H
#define RADEON_CORE_H

/* ---- the GPU ---- */

struct rc_info {
  unsigned short device;               /* PCI 1002:device */
  unsigned char revision;
  int bus, dev, fn;                    /* where on PCI */
  const char * family;                 /* "PALM" (Wrestler: DCE 4.1, Evergreen's 3D, UVD 2.2) */
  unsigned long long vram_start;       /* the video memory, in the GPU's addresses (the memory controller's) */
  unsigned long long vram_size;
  unsigned long long gtt_start;        /* the GART's window, in the GPU's addresses */
  unsigned long long gtt_size;
  unsigned long aperture;              /* the video memory as the processor sees it (BAR0's physical address) */
  unsigned long aperture_size;
};
const struct rc_info * rc_info(void);

/* ---- registers (byte offsets in the registers' BAR) ---- */

unsigned int rc_rreg(unsigned int reg);
/* a register written, logged with its old value and what it reads after.
   Its value before gpud's first write is kept, and given back at gpud's
   end (the last written first), so that the GPU is left as the firmware
   left it */
void rc_wreg(unsigned int reg, unsigned int v);
/* the same, not logged (ring pointers, a doorbell, a busy loop's): still
   given back at the end */
void rc_wreg_hot(unsigned int reg, unsigned int v);
/* a register given back now as it was before gpud's first write */
void rc_wreg_restore(unsigned int reg);
/* a register written and never given back: a trigger (a flush, a
   request), a data port or a FIFO (microcode streamed into an engine) */
void rc_wreg_pulse(unsigned int reg, unsigned int v);

/* around a sequence of registers the core touches too (SRBM_SOFT_RESET,
   clocks, the memory controller's): no other thread's in between */
void rc_lock(void);
void rc_unlock(void);

/* ---- memory ---- */

struct rc_mem {
  unsigned long long gpu;              /* its address for the GPU */
  volatile void * cpu;                 /* mapped here: the video memory's write-combining, RAM's cached
                                          (x86's DMA is coherent with the caches: the GART's entries are
                                          snooped) */
  unsigned long phys;                  /* the processor's physical address (the aperture's, or RAM's) */
  unsigned long bytes;
};

/* video memory (gpud's part, after displayd's) of bytes, aligned to
   align (a power of two, 4096 at least), for who (logged): 0, or -1 */
int rc_vram_alloc(unsigned long bytes, unsigned long align, const char * who, struct rc_mem * m);
void rc_vram_free(struct rc_mem * m);

/* system memory in one physical piece, zeroed, mapped in the GART: 0, or
   -1. Given back to gpud's pool by rc_sys_free (the process's DMA memory
   is never freed) */
int rc_sys_alloc(unsigned long bytes, const char * who, struct rc_mem * m);
void rc_sys_free(struct rc_mem * m);

/* another process's memory (its physical pages, one piece, phys and bytes
   on pages) mapped in the GART: 0 and its GPU address, or -1 */
int rc_gart_map(unsigned long phys, unsigned long bytes, unsigned long long * gpu);
void rc_gart_unmap(unsigned long long gpu, unsigned long bytes);

/* the host data path flushed: what the processor wrote through the
   aperture seen by the GPU (before an engine reads it) */
void rc_hdp_flush(void);

/* ---- time and waits ---- */

long long rc_now_us(void);
/* a delay of us microseconds, a calibrated spin */
void rc_udelay(unsigned int us);
/* until (register & mask) == value, us at most: 0, or -1 */
int rc_wait_reg(unsigned int reg, unsigned int mask, unsigned int value, unsigned int us);
/* until the sequence number at p reaches seq ((int)(*p - seq) >= 0), us
   at most: 0, or -1 (an engine's fence in memory) */
int rc_wait_mem(const volatile unsigned int * p, unsigned int seq, unsigned int us);

/* ---- firmware ---- */

/* /usr/local/firmware/radeon/name (linux-firmware's radeon/, as the
   stick has them) read into memory of malloc's: its length, or -1 */
long rc_firmware(const char * name, void ** data);
/* the video BIOS (ACPI's VFCT table's image, else the legacy ROM at
   0xC0000): its length and *data (gpud's, kept), or -1 */
long rc_vbios(const void ** data);

/* ---- the log: gpud.txt in this machine's hwinfo folder, and the
   kernel's log ---- */
void rc_say(const char * fmt, ...) __attribute__((format(printf, 1, 2)));

/* ---- a module of gpud ----
   Listed in gpud.c's table (a weak symbol: a module's file linked in is
   a module; services/gpud/Makefile links every radeon_*.c). up comes after
   the core and the engines gpud's switches asked for are up; down before
   the core gives the GPU back. A module that serves a protocol registers
   its own service from up, in a thread of its own; its requests then go
   to it, not through gpud's gpu/1 */
struct rc_module {
  const char * name;
  const char * sw;                     /* its switch in /etc/drivers, NULL: always up */
  int (*up)(void);                     /* 0, or -1 (left out, said in gpud.txt) */
  void (*down)(void);
};
/* the modules gpud.c knows (weak: absent until a file defines it) */
extern const struct rc_module rc_module_uvd __attribute__((weak));   /* the video decoder's (UVD 2.2) */

#endif
