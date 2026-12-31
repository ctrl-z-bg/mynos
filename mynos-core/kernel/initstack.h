/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/* A new process's initial stack (initstack.c) */

#ifndef __INITSTACK_H__
#define __INITSTACK_H__

#include "global.h"

/* the most it takes, the arguments' and the variables' strings and a
   pointer to each: 256 KB of the stack's 8 MB (mynos-h71q; one page until
   2026-12-08). sh knows it (program_room) */
#define INITIAL_STACK_NPAGES 64
#define INITIAL_STACK_BYTES (INITIAL_STACK_NPAGES * PAGE_SIZE)

/* what the auxiliary vector tells the C library: where the program's
   headers are (musl finds PT_TLS there: without it a thread's TLS block
   was taken as empty, and new threads' TLS lay on their stacks' tops),
   each one's size, how many, and the entry. phdr 0: not in memory. And
   what the processor has that a program cannot ask it, in Linux's bits
   (0 on the x86, whose programs have cpuid) */
struct auxinfo { vaddr_t phdr, phent, phnum, entry, hwcap, hwcap2; };

/* measured first (measureInitialStack: its size, how many pages), then
   written (fillInitialStack) straight into the process's own pages, page[0]
   the lowest, where the kernel sees them: the loader gets them, all zeros,
   as its architecture does. The last byte of the last goes just below
   topUser; the stack pointer is topUser - size. (Through a buffer of the
   kernel's, mapped and unmapped for each program started, a small one took
   12% longer on four processors.) */
struct initial_stack {
  uint32_t size, npages;
  struct strings { char ** v; int user, count; } from[2];   /* argv, envp */
  char * page[INITIAL_STACK_NPAGES];
};

/* the string v[i], and in *bytes its length with its 0; NULL at the
   vector's end, or with *bytes 0 if it is not the caller's. user: v comes
   from a process, whose other threads may change it: the pointer is read
   once and looked at then, and must be used as it was returned. (What is
   mapped does not change meanwhile: that takes the big lock.) */
const char * vectorString(char ** v, uint32_t i, int user, uint32_t * bytes);

/* argv NULL: "mynos" alone. 1, or 0 if it does not fit, or is not the
   caller's */
int measureInitialStack(struct initial_stack * s, char ** argv, char ** envp, int user);
/* 1, or 0 if the strings have changed since: they no longer fit, or are no
   longer the caller's */
int fillInitialStack(struct initial_stack * s, vaddr_t topUser, const struct auxinfo * aux);

#endif
