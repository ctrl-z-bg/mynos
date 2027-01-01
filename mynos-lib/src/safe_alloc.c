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
   times slower for every program (mynos-a0w).

   And "inside libmynos" (inside.h): a signal sent to a thread that is in
   musl's allocator, which holds its lock, waits until it is out. Here
   libmynos's calls allocate (a request's buffers), where Linux's system
   calls do not: a handler's write would wait for the lock its own thread
   holds (mynos-m3mx.9). */

#include <mynos.h>
#include <stdlib.h>
#include <string.h>
#include "inside.h"
#include "own_alloc.h"
#undef malloc
#undef calloc
#undef realloc
#undef free
#undef strdup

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

void __mynos_free(void *ptr) {
  __mynos_inside_begin();
  if (!__mynos_native_threads) __libc_free(ptr);
  else {
    initMem();
    mynos_P(sem);
    __libc_free(ptr);
    mynos_V(sem);
  }
  __mynos_inside_end();
}

void *__mynos_malloc(size_t size) {
  register void *ret;
  __mynos_inside_begin();
  if (!__mynos_native_threads) ret = __libc_malloc(size);
  else {
    initMem();
    mynos_P(sem);
    ret=__libc_malloc(size);
    mynos_V(sem);
  }
  __mynos_inside_end();
  return ret;
}

void *__mynos_realloc(void* ptr, size_t size) {
  register void *ret;
  __mynos_inside_begin();
  if (!__mynos_native_threads) ret = __libc_realloc(ptr, size);
  else {
    initMem();
    mynos_P(sem);
    ret=__libc_realloc(ptr, size);
    mynos_V(sem);
  }
  __mynos_inside_end();
  return ret;
}

void *__mynos_calloc(size_t n, size_t size) {
  void *p;
  if (size && n > (size_t)-1 / size) return NULL;
  if ((p = __mynos_malloc(n * size))) memset(p, 0, n * size);
  return p;
}

char *__mynos_strdup(const char *s) {
  size_t n = strlen(s) + 1;
  char *p = __mynos_malloc(n);
  return p ? memcpy(p, s, n) : NULL;
}

/* the program's: the same, unless it has an allocator of its own, which
   then has these names (Bun's, Claude Code's) */
void free(void *ptr) { __mynos_free(ptr); }
void *malloc(size_t size) { return __mynos_malloc(size); }
void *realloc(void *ptr, size_t size) { return __mynos_realloc(ptr, size); }
