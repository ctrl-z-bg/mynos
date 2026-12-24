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

#include <unistd.h>

int mynos_allocPort() {
  return __mynos_syscall(20, 0, 0, 0, 0, 0);
}

/* a well-known port (below MYNOS_FIRST_FREE_PORT), privileged processes
   only */
int mynos_allocPortP(int port) {
  return __mynos_syscall(21, (long)port, 0, 0, 0, 0);
}

/* the pid at the other end of one of our channels */
int mynos_channelPeer(int channel) {
  return __mynos_syscall(26, channel, 0, 0, 0, 0);
}

/* Ten requests may wait at a port (MAXREQ); the kernel answers one more with
   MYNOS_ERR_BUSY at once. That is no error of the service's, nor was
   anything asked of it: here it waits its turn, as the ten do. (Given to the
   program it became an I/O error of a disk that had none, when many
   processes used a slow one) */
int mynos_connectToPort(int port) {
  int ret, nap = 1;
  while ((ret = __mynos_syscall(22, (long)port, 0, 0, 0, 0)) == MYNOS_ERR_BUSY) {
    mynos_sleep(nap * 1000);
    if (nap < 16) nap *= 2;
  }
  return ret;
}

int mynos_listenPort(int port) {
  int ret;
  ret = __mynos_syscall(23, (long)port, 0, 0, 0, 0);
  return ret;    
}

int mynos_freePort(int port) {
  int ret;
  ret = __mynos_syscall(24, (long)port, 0, 0, 0, 0);
  return ret;    
}

int mynos_changePortOwner(int port, int newpid) {
  int ret;
  ret = __mynos_syscall(25, (long)port, (long)newpid, 0, 0, 0);
  return ret;
}

