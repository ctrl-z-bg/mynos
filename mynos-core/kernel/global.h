/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program; if not, write to the Free Software
  Foundation, Inc., 675 Mass Ave, Cambridge, MA 02139, USA.
*/

#ifndef __GLOBAL_H__
#define __GLOBAL_H__

#include "arch.h"

#define NULL (0x0)

//#define ARCH386
//#define TRY_VGA
//#define DEBUG
#define RAMDISK

/* the pages' bitmap until the heap holds it (mem.c, physicalmem.c):
   200 KB here (6.25 GB of pages), unless the architecture puts it
   elsewhere */
#ifdef ARCH_MEMORY_BITMAP_PHY_ADDRESS
#define __MEMORY_BITMAP_PHY_ADDRESS ARCH_MEMORY_BITMAP_PHY_ADDRESS
#else
#define __MEMORY_BITMAP_PHY_ADDRESS (0x32000)    /* 200KB */
#endif

/* the address space's shape: the architecture's (arch/ARCH/layout.h) */
#include "layout.h"

/* The boot's pages (the image, the boot's data, the pages' bitmap, the
   text screen, the modules) are mapped in the kernel's gigabyte at their
   physical address plus ARCH_KERNEL_IMAGE_BASE: 0 where the kernel's
   gigabyte is the bottom of the address space, the kernel's base where it
   lives at the top (doc/decisions/higher-half.md). BOOT_VA: such a page's
   kernel address. */
#ifndef ARCH_KERNEL_IMAGE_BASE
#define ARCH_KERNEL_IMAGE_BASE 0UL
#endif
#define BOOT_VA(P) ((vaddr_t)(P) + ARCH_KERNEL_IMAGE_BASE)
/* the other way: the physical address of a boot page's kernel address
   (the image's own data: what Multiboot's fields, physical, name) */
#define BOOT_PA(V) ((vaddr_t)(V) - ARCH_KERNEL_IMAGE_BASE)

/* kernel messages go to the screen too (see video.c); a panic always does */
extern int kernel_on_screen;
/* a kernel error it cannot go on from: print it and stop the machine
   (with interrupts off: other processes must not run on a broken kernel) */
#define KPANIC(MSG) { arch_irq_disable(); kernel_on_screen = 1; \
                      printk("\nKERNEL PANIC: "); printk(MSG); \
                      arch_halt_forever(); }

typedef char           byte_t;
typedef unsigned char  ubyte_t;
typedef unsigned int   uint32_t;
typedef unsigned long long uint64_t;
typedef unsigned short uint16_t;
typedef unsigned char  uint8_t;
typedef long long      int64_t;
typedef int            int32_t;
typedef unsigned long  ulong32_t;
typedef long           long32_t;
typedef unsigned short ushort16_t;
typedef short          short16_t;

/* addresses (doc/decisions/x86-64.md): as wide as a pointer, 32 bits on
   the i386, 64 on x86-64 */
typedef unsigned long vaddr_t;         /* linear (virtual) */
typedef unsigned long paddr_t;         /* physical */

typedef int pid_t;
typedef unsigned long  __kernel_size_t;
typedef __kernel_size_t size_t;
typedef size_t ssize_t;
typedef long int off_t;               /* Type of file sizes and offsets.  */

// ticks of timer elapsed from the beginning...
extern uint32_t timerTicks;
extern uint32_t timer_now(void);   /* up to this moment (pit.c) */
extern uint32_t timer_cycles(void); /* the cycle counter's in a tick; 0: not known */

extern int _asm_global_mem_size;
extern int _asm_last_kernel_page_dir_entry_used;
extern int _asm_first_free_physical_page_address;

/* PROCESS INFORMATION AND STACKs MEMORY SIZE */
#define PROCESS_INFO_NPAGES  2
#define KERNEL_STACK_NPAGES  4
/* the main thread's user stack: 8 MB, as Linux's default, its pages on
   first use (it was 1 MB until 2026-11-30); a guard page below it is
   never mapped nor handed out by mmap (doc/decisions/program-memory.md;
   libmynos's getrlimit says the same: MYNOS_STACK_BYTES) */
#define USER_STACK_NPAGES  2048

#define MAXMODULES 10
typedef struct {
  uint32_t * start;
  uint32_t len;
} modinfo_t;

#endif
