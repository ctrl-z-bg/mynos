/* libmynos's own memory (mynos-n1kt.5): what it allocates and frees itself
   (a file's path, a DIR, a request's buffers, a socket's state) comes from
   its allocator by these names, never from what the program calls malloc.
   A program may have an allocator of its own under malloc's names (Bun's
   mimalloc, so Claude Code's): libmynos's calls went to it, also from
   within a call the program made to Linux's kernel through the emulator
   (foreign.c), which Linux never does. Claude Code's allocator, starting
   up, opened a file; libmynos's open called that allocator, which, not
   started yet, opened it again, and waited for itself.

   Memory given to the program to free (getcwd's with no buffer) is the
   program's: (malloc)(n), the parentheses keep these out. Memory from
   musl's allocating functions (asprintf) likewise goes back with (free).
   Included after the system's headers. */
#ifndef MYNOS_OWN_ALLOC_H
#define MYNOS_OWN_ALLOC_H
#include <stddef.h>
#define OWN_ALLOC_HIDDEN __attribute__((visibility("hidden")))
void * __mynos_malloc(size_t n) OWN_ALLOC_HIDDEN;
void * __mynos_calloc(size_t n, size_t size) OWN_ALLOC_HIDDEN;
void * __mynos_realloc(void * p, size_t n) OWN_ALLOC_HIDDEN;
void __mynos_free(void * p) OWN_ALLOC_HIDDEN;
char * __mynos_strdup(const char * s) OWN_ALLOC_HIDDEN;
#define malloc(n) __mynos_malloc(n)
#define calloc(n, s) __mynos_calloc(n, s)
#define realloc(p, n) __mynos_realloc(p, n)
#define free(p) __mynos_free(p)
#define strdup(s) __mynos_strdup(s)
#endif
