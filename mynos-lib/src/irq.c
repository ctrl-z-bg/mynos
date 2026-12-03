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
#include "syscall.h"

int mynos_enableIrq(unsigned short n) {
  int ret;
  ret = __mynos_syscall(100, (long)n, 0, 0, 0, 0);
  return ret;    
}

int mynos_disableIrq(unsigned short n){
  int ret;
  ret = __mynos_syscall(101, (long)n, 0, 0, 0, 0);
  return ret;    
}

int mynos_driverRegister(char * name, unsigned int irq, 
			 unsigned int * io, unsigned int * mem) {
  int ret;
  ret = __mynos_syscall(10, (long)name, (long)irq, (long)io, (long)mem, 0);
  return ret;
}

