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
 * render.h: render/1, a GPU's 3D engine for programs (render.c), and what
 * a GPU's backend gives it (doc/decisions/gpu.md, "render/1"; mynos-rawl.8).
 *
 * A connection is a session: an address space of the GPU's of its own,
 * buffers in it, jobs, fences. Its end gives everything back. What a job
 * is made of is the GPU's own (Mesa's driver for it writes them); the rest
 * is the same for any GPU.
 */
#ifndef RENDER_H
#define RENDER_H

#include <mynos_wire.h>

#define RENDER_WORDS 16                 /* a job's own words, at most */

struct render_backend {
  const char * device;                  /* the name Mesa's driver is chosen by */
  int engines;                          /* a job names one, from 0 */
  unsigned long table_bytes;            /* an address space's table (zeroed; one piece, but loose) */
  unsigned long long space;             /* addresses: from 1 MB to this */
  /* The engine up, with power: 0, or -1. Down. What Mesa's driver asks of
     the GPU's identity: its numbers, how many */
  int (*up)(void);
  void (*down)(void);
  int (*identity)(unsigned int * out, int max);
  /* n pages at the GPU's address gpu, each one's physical address in phys,
     or none there (phys NULL) */
  void (*map)(volatile void * table, unsigned long long gpu, const unsigned long * phys, unsigned int n);
  /* a job run to its end, in the address space of table (dirty: changed
     since its last job): 0, or -1, the engine reset. more: another piece
     of memory for it, the k-th, the size in *bytes: its address, or 0 */
  int (*run)(unsigned long table, int dirty, int engine, const unsigned int * words, int n,
             unsigned int (*more)(void * session, int k, unsigned int * bytes), void * session);
  /* (either may be NULL) a session begins, its table made (zeroed, at the
     processor's address table, its pages' physical ones in phys): 0, or
     -1, no session; it ends, its jobs all done. The first page's names it,
     here and in run */
  int (*made)(volatile void * table, const unsigned long * phys);
  void (*gone)(unsigned long phys);
  int loose;                            /* the table may be in any pages, not in one piece */
};

/* render/1 served, by threads of its own; again: nothing. 0, or -1 */
int render_serve(const struct render_backend * b);
/* the engine for the caller alone (its self-tests), and back: down */
void render_hold(void);
void render_free(void);
void render_status(char * out, int n);
/* for gpu/1's usage (usage.h): the engine's time at work so far, in
   microseconds; its users, as engine number k: their number and extra
   (those the caller adds after), then each */
long long render_busy(void);
void render_users(wire_writer * w, int k, int extra);
void render_refusals(wire_writer * w);

#endif
