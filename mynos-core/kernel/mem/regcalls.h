/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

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

/* The calls on the current process's regions (regcalls.c), for the
   native call 43 and for Linux's mmap, mprotect, madvise, munmap. They
   answer Linux's errors, negative; protections are RG_READ, RG_WRITE,
   RG_EXEC (Linux's PROT_* and MyNOS's MYNOS_PROT_* alike). */

#ifndef __REGCALLS_H__
#define __REGCALLS_H__

#include "global.h"

#define RC_ENOMEM (-12)
#define RC_EACCES (-13)
#define RC_EFAULT (-14)
#define RC_EEXIST (-17)
#define RC_EINVAL (-22)

/* region_reserve's how */
#define RC_ANYWHERE 0     /* the hint if it is free, else anywhere */
#define RC_FIXED    1     /* at the hint, or -EEXIST (MAP_FIXED_NOREPLACE) */
#define RC_REPLACE  2     /* at the hint, what is there released (MAP_FIXED) */

/* region_change's op */
#define RC_COMMIT   1     /* usable with prot (reserved or committed) */
#define RC_DECOMMIT 2     /* back to reserved, contents and frames gone */
#define RC_PROTECT  3     /* committed pages only: a protection */
#define RC_MPROTECT 4     /* Linux's: a protection, committed if not none */
#define RC_DISCARD  5     /* contents dropped, zeros at the next touch */
#define RC_DONTFORK 6     /* not in a child */
#define RC_DOFORK   7     /* in a child again */
#define RC_CHECK    8     /* nothing: whether all of it is mapped */

/* a range of size bytes, reserved (state RG_RESERVED) or committed with
   prot: its first page's number, or an error (a page number, not an
   address: on the i386 an address above 2 GB is a negative long, which
   was taken for an error) */
long region_reserve(vaddr_t hint, vaddr_t size, int how, int state, int prot);
/* op on [addr, addr + size), all of it in regions: 0, or an error */
long region_change(int op, vaddr_t addr, vaddr_t size, int prot);
/* [addr, addr + size) given back: 0, or an error. strict: every page in
   a region, else the free ones let be */
long region_release(vaddr_t addr, vaddr_t size, int strict);
/* fork: the child's entries of the regions it did not get dropped */
void region_forkDrop(pid_t child);

#endif
