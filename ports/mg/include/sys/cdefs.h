/* The BSD <sys/cdefs.h> macros mg's built-in curses uses: musl has no such
   header. Written for MyNOS's port of mg (ports/mg). */

#ifndef MYNOS_SYS_CDEFS_H
#define MYNOS_SYS_CDEFS_H

#ifdef __cplusplus
#define __BEGIN_DECLS extern "C" {
#define __END_DECLS }
#else
#define __BEGIN_DECLS
#define __END_DECLS
#endif

/* a const pointer made writable, as NetBSD's */
#define __UNCONST(a) ((void *)(unsigned long)(const void *)(a))

#endif
