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

#include "syscall.h"

int mynos_sleep(unsigned long usec) {
  return __mynos_syscall(300, (long)usec, 0, 0, 0, 0);
}

int mynos_setTimer(unsigned long usec) {
  int ret;
  ret = __mynos_syscall(300, (long)usec, 0, 0, 0, 0);
  return ret;
}
