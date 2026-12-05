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
 * jsd's copy of a browser's tree (mynos-3a9g.89.1): the answers of the
 * DOM calls that read one node's links, attributes and node document
 * (parent, next, children, getAttr...), kept across writes and runs, each
 * until the browser says its node changed (dom/1's callChanges and copy:
 * the nodes changed since the last time, or all). An answer is the
 * reply's bytes, its key the request's.
 */

#ifndef JSD_DOMCOPY_H
#define JSD_DOMCOPY_H

#include <stddef.h>

struct domcopy;

struct domcopy * domcopy_new(void);
void domcopy_free(struct domcopy * d);
/* everything forgotten */
void domcopy_reset(struct domcopy * d);
/* [op] reads one node (its first argument) only */
int domcopy_node_op(const char * op, size_t n);
/* the answer kept for the request [key] about node [node], if its node
   has not changed since (its bytes in *val, *vlen): 1, else 0 */
int domcopy_find(struct domcopy * d, const char * key, unsigned int klen, long node,
                 const char ** val, unsigned int * vlen);
/* the answer to the request [key] about node [node] (as it is now) */
void domcopy_add(struct domcopy * d, const char * key, unsigned int klen, long node,
                 const char * val, unsigned int vlen);
/* the node [node] changed: its answers forgotten */
void domcopy_changed(struct domcopy * d, long node);
/* the answers kept (for the log) */
int domcopy_size(const struct domcopy * d);

#endif
