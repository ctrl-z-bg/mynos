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

#include <stdlib.h>
#include <sys/mman.h>

int mynos_send(int channel, void * buf, unsigned int size,
	       unsigned int flags) {
  int ret;
  ret = __mynos_syscall(3, (long)channel, (long)buf, (long)size, (long)flags, 0);
  return ret;
}

static int  __mynos_recv(int channel, mynos_msg_t * msg,
			 void * shortmsg, unsigned int flags,
			 unsigned int timeout) {
  int ret;
  ret = __mynos_syscall(4, (long)channel, (long)msg, (long)shortmsg, (long)flags, (long)timeout);
  if (ret < 0) {
    if (shortmsg != NULL) free(shortmsg);
    if (msg != NULL) free(msg);
  } else 
    if (msg && (msg->start != shortmsg))  // if it wasn't a short message...
      if (shortmsg != NULL) free(shortmsg);
  return ret;
}

int mynos_recv(int channel, mynos_msg_t **pmsg, 
		   unsigned int flags, unsigned int timeout) {
  void * shortmsg = malloc(MYNOS_SHORT_MESSAGE_SIZE);
  int ret;
  (*pmsg) = (mynos_msg_t*)malloc(sizeof(mynos_msg_t));
  ret = __mynos_recv(channel, *pmsg, shortmsg, flags, timeout);
  /* on an error __mynos_recv freed both: no dangling pointer */
  if (ret < 0) *pmsg = NULL;
  return ret;
}

void mynos_signalSync(int channel) {
  mynos_send(channel, NULL, 0, 0);
}

void mynos_waitSync(int channel) {
  __mynos_recv(channel, NULL, NULL, 0, 0);
}

int mynos_freeChannel(int c) {
  int ret;
  ret = __mynos_syscall(5, (long)c, 0, 0, 0, 0);
  return ret;    
}

int mynos_freeMsg(mynos_msg_t ** pmsg) {
  mynos_msg_t * msg = *pmsg;
  void * start;
  unsigned int len;
  if (msg == NULL) return 0;
  *pmsg = NULL;
  if (msg->isShort)
    free(msg->start);
  else {
    start = (void *)((unsigned long)(msg->start) & ~0xFFFUL);
    len = ((unsigned long)(msg->start) & 0xFFF) + msg->size;
    munmap(start, len);
  }
  free(msg);
  return 0;
}

