/*
  MyNOS
  Copyright (C) 2002
  MyNOS team (http://sourceforge.net/projects/mynos/)

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

#include "../include/mynos.h"

#ifdef __aarch64__
#include "syscall.h"
/* no I/O ports on ARM: the kernel answers the few its machine has (102:
   COM2, the UART), the rest read 0xFF (the PC's drivers find nothing) */
void outportb(unsigned short port, unsigned char value)
{
  __mynos_syscall(102, 1, port, value, 0, 0);
}
unsigned char inportb(unsigned short port)
{
  return (unsigned char)__mynos_syscall(102, 0, port, 0, 0, 0);
}
#else
void outportb(unsigned short port,unsigned char value)
{
   __asm__ volatile ("outb %%al,%%dx"::"d" (port), "a" (value));
}

unsigned char inportb(unsigned short port)
{
   unsigned char ret;

   __asm__ volatile ("inb %%dx,%%al":"=a" (ret):"d" (port));
   return ret;
}
#endif

