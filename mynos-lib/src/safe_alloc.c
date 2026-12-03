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

/* malloc, free and realloc under a lock, for processes with native
   threads (mynos_threadCreate). musl's allocator takes its own lock once
   a thread exists, but it learns of threads from pthread_create only.
   Until a native thread is made, the calls go straight to musl: the lock
   is a kernel semaphore, two system calls a call, which made malloc 19
   times slower for every program (mynos-a0w). */

#include <mynos.h>
#include <stdlib.h>

extern void __libc_free(void *ptr);
extern void *__libc_malloc(size_t size);
extern void* __libc_realloc(void* ptr, size_t size);
extern int __mynos_native_threads;

static inline void __lock(int *m) {
  while (__atomic_exchange_n(m, 1, __ATOMIC_ACQUIRE)) ;
}

static inline void __unlock(int *m) {
  __atomic_store_n(m, 0, __ATOMIC_RELEASE);
}

static int mutex = 0;

static int sem = -1;

// init the memory semaphre for threadsafe access to memory
static void initMem() {
  __lock(&mutex);
  if (sem < 0)
    sem = mynos_initSem(1);
  __unlock(&mutex);
}

void free(void *ptr) {
  if (!__mynos_native_threads) { __libc_free(ptr); return; }
  initMem();
  mynos_P(sem);
  __libc_free(ptr);
  mynos_V(sem);
}

void *malloc(size_t size) {
  register void *ret;
  if (!__mynos_native_threads) return __libc_malloc(size);
  initMem();
  mynos_P(sem);
  ret=__libc_malloc(size);
  mynos_V(sem);
  return ret;
}

void* realloc(void* ptr, size_t size) {
  register void *ret;
  if (!__mynos_native_threads) return __libc_realloc(ptr, size);
  initMem();
  mynos_P(sem);
  ret=__libc_realloc(ptr, size);
  mynos_V(sem);
  return ret;
}
