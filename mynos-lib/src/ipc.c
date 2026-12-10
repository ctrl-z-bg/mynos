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

/* a message received: what mynos_recv gives, and a short one's bytes. A
   few given back (mynos_freeMsg) are kept for the next: malloc and free,
   twice each, were half of a small message's time. Each slot is taken and
   filled by one atomic exchange: any thread may, without a lock */
struct record {
  mynos_msg_t msg;                 /* (first: the program has its address) */
  char bytes[MYNOS_SHORT_MESSAGE_SIZE] __attribute__((aligned(8)));
};
#define RECORDS 4
static struct record * records[RECORDS];

static struct record * takeRecord(void) {
  int i;
  for (i = 0; i < RECORDS; i++)
    if (__atomic_load_n(&records[i], __ATOMIC_RELAXED)) {
      struct record * r = __atomic_exchange_n(&records[i], NULL, __ATOMIC_ACQUIRE);
      if (r) return r;
    }
  return malloc(sizeof(struct record));
}

static void giveRecord(struct record * r) {
  int i;
  for (i = 0; i < RECORDS; i++) {
    struct record * none = NULL;
    if (!__atomic_load_n(&records[i], __ATOMIC_RELAXED) &&
        __atomic_compare_exchange_n(&records[i], &none, r, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED))
      return;
  }
  free(r);
}

int mynos_recv(int channel, mynos_msg_t **pmsg, 
		   unsigned int flags, unsigned int timeout) {
  struct record * r = takeRecord();
  int ret;
  *pmsg = NULL;
  if (r == NULL) return MYNOS_ERR_FULL;
  ret = __mynos_syscall(4, (long)channel, (long)&r->msg, (long)r->bytes, (long)flags, (long)timeout);
  if (ret < 0) giveRecord(r);      /* (no dangling pointer) */
  else *pmsg = &r->msg;
  return ret;
}

void mynos_signalSync(int channel) {
  mynos_send(channel, NULL, 0, 0);
}

void mynos_waitSync(int channel) {
  __mynos_syscall(4, (long)channel, 0, 0, 0, 0);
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
  if (!msg->isShort && msg->start) {
    start = (void *)((unsigned long)(msg->start) & ~0xFFFUL);
    len = ((unsigned long)(msg->start) & 0xFFF) + msg->size;
    munmap(start, len);
  }
  giveRecord((struct record *)msg);
  return 0;
}

