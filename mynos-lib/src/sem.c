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

int mynos_P(int sem) {
  int ret;
  ret = __mynos_syscall(6, (long)sem, 0, 0, 0, 0);
  return ret;    
}

int mynos_tryP(int sem) {
  int ret;
  ret = __mynos_syscall(7, (long)sem, 0, 0, 0, 0);
  return ret;    
}

int mynos_V(int sem) {
  int ret;
  ret = __mynos_syscall(8, (long)sem, 0, 0, 0, 0);
  return ret;    
}


int mynos_initSem(unsigned int n) {
  int ret;
  ret = __mynos_syscall(9, (long)n, 0, 0, 0, 0);
  return ret;    
}

int mynos_freeSem(int sem) {
  int ret;
  ret = __mynos_syscall(13, (long)sem, 0, 0, 0, 0);
  return ret;    
}

