/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This program is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.
*/

/*
 * The initial stack the Linux ABI expects, which modern libcs read at
 * startup: argc, argv[], NULL, envp[], NULL, the auxiliary vector, with the
 * strings above them. The same on every architecture but for the size of a
 * word: each one's spawnProcess (arch/ARCH/space.c) puts these pages at the
 * top of the new process's stack.
 *
 * The strings are the caller's: another of its threads, on another
 * processor, may change them while they are read. They are measured, then
 * copied with their length looked at again: what no longer fits where it
 * was measured to go is refused.
 */

#include "initstack.h"
#include "mem/mem.h"
#include "kutils.h"
#include "random.h"

#define AUX_WORDS (2 * 6)      /* PHDR PHENT PHNUM PAGESZ ENTRY RANDOM */

/* a string's length with its 0, at most max + 1 */
static uint32_t stringBytes(const char * s, uint32_t max) {
  uint32_t n = 0;
  while (n < max && s[n]) n++;
  return n + 1;
}

/* the strings of a vector and their bytes, added to *bytes: how many, or
   -1 if they are more than fits */
static int measure(char ** v, uint32_t * bytes) {
  uint32_t i;
  for (i = 0; v && v[i]; i++) {
    *bytes += stringBytes(v[i], INITIAL_STACK_BYTES) + sizeof(vaddr_t);
    if (*bytes > INITIAL_STACK_BYTES) return -1;
  }
  return i;
}

/* argc, the vectors' two NULLs, the auxiliary vector and its end */
#define FIXED_WORDS (1 + 2 + AUX_WORDS + 2)

int measureInitialStack(struct initial_stack * s, char ** argv, char ** envp) {
  uint32_t bytes = 0;
  if ((s->argc = measure(argv, &bytes)) < 0 || (s->envc = measure(envp, &bytes)) < 0)
    return 0;
  s->size = (bytes + FIXED_WORDS * sizeof(vaddr_t) + 16 + 15) & ~15u;
  s->npages = (s->size + PAGE_SIZE - 1) / PAGE_SIZE;
  return s->npages <= INITIAL_STACK_NPAGES;
}

/* bytes written at an offset from page[0]'s start, page by page */
static void put(struct initial_stack * s, uint32_t at, const char * from, uint32_t len) {
  while (len) {
    uint32_t o = at % PAGE_SIZE, n = PAGE_SIZE - o;
    if (n > len) n = len;
    kmemcpy(s->page[at / PAGE_SIZE] + o, from, n);
    at += n; from += n; len -= n;
  }
}

int fillInitialStack(struct initial_stack * s, vaddr_t topUser,
		     char ** argv, char ** envp, const struct auxinfo * aux) {
  /* offsets from page[0]'s start: the words go up from vec, the strings
     down from the end, not below low */
  const uint32_t end = s->npages * PAGE_SIZE;
  uint32_t vec = end - s->size, str = end;
  const uint32_t low = vec + (FIXED_WORDS + s->argc + s->envc) * sizeof(vaddr_t);
  vaddr_t random;
  int i, k;
#define USER(AT) (topUser - (end - (AT)))
  /* (a word never lies across two pages: the size is a multiple of 16) */
#define WORD(V) { *(vaddr_t *)(s->page[vec / PAGE_SIZE] + vec % PAGE_SIZE) = (V); \
                  vec += sizeof(vaddr_t); }

  str -= 16;                                        /* AT_RANDOM's bytes */
  random_get((ubyte_t *)s->page[s->npages - 1] + PAGE_SIZE - 16, 16);
  random = USER(str);

  WORD(s->argc);
  for (k = 0; k < 2; k++) {
    char ** v = k ? envp : argv;
    int count = k ? s->envc : s->argc;
    for (i = 0; i < count; i++) {
      const char * from = v[i];
      uint32_t len;
      if (from == NULL) return 0;
      len = stringBytes(from, INITIAL_STACK_BYTES);
      if (len > str - low) return 0;
      str -= len;
      put(s, str, from, len - 1);                   /* (its 0 is there) */
      WORD(USER(str));
    }
    WORD(0);
  }
  if (aux->phdr) {
    WORD(3);  WORD(aux->phdr);                      /* AT_PHDR */
    WORD(4);  WORD(aux->phent);                     /* AT_PHENT */
    WORD(5);  WORD(aux->phnum);                     /* AT_PHNUM */
  }
  WORD(6);  WORD(PAGE_SIZE);                        /* AT_PAGESZ */
  WORD(9);  WORD(aux->entry);                       /* AT_ENTRY */
  WORD(25); WORD(random);                           /* AT_RANDOM */
  return 1;                                         /* (AT_NULL: zeros) */
}
