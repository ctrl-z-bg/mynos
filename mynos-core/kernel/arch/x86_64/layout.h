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
 * x86-64's address space (doc/decisions/x86-64.md, choice 3; the kernel's
 * gigabyte at the top since doc/decisions/higher-half.md):
 *
 *   0xFFFFFFFF80000000  the kernel's gigabyte, shared: PML4[511] of every
 *                       process points at the same PDPT, whose entry 510
 *                       is the kernel's page directory; its image at +2 MB
 *   0xFFFF800000000000  physical memory, all of it (the direct map)
 *   0x0000008000000000  the end of the process's space (512 GB: one entry
 *                       of the top table, PML4[0], per process)
 *   ...                 process information, the first thread's kernel
 *                       stack (the kernel's only), the user stack
 *   0x0000000040000000  the program, and where the kernel places a
 *                       process's memory when it does not ask
 *   0x0000000000010000  the lowest address a process may ask for
 *   0x0000000000000000  never mapped (64 KB: NULL faults)
 */

#ifndef __LAYOUT_H__
#define __LAYOUT_H__

#define PDPT_ENTRIES     512
#define LAST_PDPT_INDEX  511

#define USERMINPAGE      0x10UL                 /* 64 KB */
#define USER_DEFAULT_PAGE 0x40000UL             /* 1 GB: placement unasked */
#define KERNEL_VBASE     0xFFFFFFFF80000000UL   /* the kernel's gigabyte */
#define USERMAXPAGE      0x7FFFFFFUL            /* 512 GB - 4 KB */
#define __LAST_LINEAR_PAGE USERMAXPAGE
#define USER_SPACE_TOP   0x8000000000UL

#define USER_AREA_START  (USERMINPAGE << 12)
#define USER_AREA_END    (USER_SPACE_TOP - \
                          0x1000UL * (PROCESS_INFO_NPAGES + KERNEL_STACK_NPAGES))

#define DIRECT_MAP       0xFFFF800000000000UL

/* where threads' kernel stacks are made (threads.c): the kernel's
   gigabyte, which every space shares (a context switch changes the space
   while on the outgoing thread's stack: it must be mapped in both) */
#define ARCH_KSTACK_FLAGS 0

#endif
