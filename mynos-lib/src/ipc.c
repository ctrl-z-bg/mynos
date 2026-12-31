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

#include <pthread.h>
#include <stdlib.h>
#include <stddef.h>
#include <sys/mman.h>

/* A message from pages pagerd has not brought in yet (a program's file
   mapped by ld-mynos: Bun's version string, written from its read-only
   data, mynos-n1kt.3) is refused by the kernel, which does not wait in a
   call for them (mem.c's userPageToCome). Refused, its pages are read once
   here, where a fault brings them as any other, and it is sent again: no
   cost when they are there, as nearly always */
int __mynos_pager_backed(const void * p, size_t n);   /* fileio.c */
int mynos_send(int channel, void * buf, unsigned int size,
	       unsigned int flags) {
  int ret;
  ret = __mynos_syscall(3, (long)channel, (long)buf, (long)size, (long)flags, 0);
  if (ret == MYNOS_ERR_INVALID && size && __mynos_pager_backed(buf, size)) {
    volatile const char * p = buf, * end = (const char *)buf + size;
    unsigned long page;
    for (page = (unsigned long)p & ~4095UL; page < (unsigned long)end; page += 4096)
      (void)*(page < (unsigned long)p ? p : (volatile const char *)page);
    ret = __mynos_syscall(3, (long)channel, (long)buf, (long)size, (long)flags, 0);
  }
  return ret;
}

/* a message received: what mynos_recv gives, and a short one's bytes. A
   few given back (mynos_freeMsg) are kept for the next: malloc and free,
   twice each, were half of a small message's time. Each slot is taken and
   filled by one atomic exchange: any thread may, without a lock */
struct record {
  mynos_msg_t msg;                 /* (first: the program has its address) */
  char bytes[MYNOS_SHORT_MESSAGE_SIZE] __attribute__((aligned(8)));
  struct record * next;            /* (on the list of those not in use) */
};
#define RECORDS 4
static struct record * records[RECORDS];

/* The kernel writes a record after the wait (recv), and a copy into a
   page of the external pager's fails there: the kernel does not wait in
   a call (mem.c). A record from malloc may be one: musl gives malloc the
   rest of the last page of each object the dynamic loader maps, and
   ld-mynos maps them through pagerd. A process that had forked, its page
   not copied yet: the recv failed (MYNOS_ERR_INVALID), the read waiting
   on it gave EIO (Wine's first process, waiting for wineboot: it ended,
   mynos-m3mx.18). So records come from memory of their own, anonymous,
   which the kernel's copy takes as a program's write does (the page made
   at the first touch, copied after a fork); one not used goes on a list,
   for the next */
#define ARENA (16 * 4096)
static struct record * spare, * arena, * arena_end;
static int arena_lock;

/* (never waited for: a handler of a signal that came while its thread had
   it may receive too; then a page of its own, and one not given back is
   left. A fork's child has no other thread: it starts unlocked) */
static int lock(void)
{
  int tries;
  for (tries = 0; tries < 1000; tries++)
    if (!__atomic_exchange_n(&arena_lock, 1, __ATOMIC_ACQUIRE)) return 1;
  return 0;
}
static void unlock(void) { __atomic_store_n(&arena_lock, 0, __ATOMIC_RELEASE); }
static void forked(void) { arena_lock = 0; }
__attribute__((constructor)) static void records_init(void) { pthread_atfork(NULL, NULL, forked); }

static struct record * newRecord(void) {
  struct record * r;
  void * p;
  if (!lock()) {
    p = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    return p == MAP_FAILED ? NULL : p;
  }
  if ((r = spare) != NULL) spare = r->next;
  else {
    if (arena == NULL || arena == arena_end) {
      p = mmap(NULL, ARENA, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
      if (p == MAP_FAILED) { unlock(); return NULL; }
      arena = p;
      arena_end = arena + ARENA / sizeof *arena;
    }
    r = arena++;
  }
  unlock();
  return r;
}

static struct record * takeRecord(void) {
  int i;
  for (i = 0; i < RECORDS; i++)
    if (__atomic_load_n(&records[i], __ATOMIC_RELAXED)) {
      struct record * r = __atomic_exchange_n(&records[i], NULL, __ATOMIC_ACQUIRE);
      if (r) return r;
    }
  return newRecord();
}

static void giveRecord(struct record * r) {
  int i;
  for (i = 0; i < RECORDS; i++) {
    struct record * none = NULL;
    if (!__atomic_load_n(&records[i], __ATOMIC_RELAXED) &&
        __atomic_compare_exchange_n(&records[i], &none, r, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED))
      return;
  }
  if (!lock()) return;
  r->next = spare;
  spare = r;
  unlock();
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

