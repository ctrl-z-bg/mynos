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

int mynos_serviceRegister(char * name) {
  int ret;
  ret = __mynos_syscall(11, (long)name, 0, 0, 0, 0);
  return ret;    
}

int mynos_clientRegister(char * name) {
  int ret;
  ret = __mynos_syscall(12, (long)name, 0, 0, 0, 0);
  return ret;    
}

