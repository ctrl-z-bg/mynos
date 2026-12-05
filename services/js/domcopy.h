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
 * jsd's copy of a browser's tree (mynos-3a9g.89.1): the state of the
 * nodes the browser gave its pages' scripts (Dom_api.copy_record: links,
 * attributes, node document, type and name), told again each time one
 * changes (dom/1's callChanges and copy), and which nodes each page was
 * given (a page's session: its first argument). The DOM calls that read
 * one node (parent, next, children, getAttr...) are answered from it,
 * as the browser would, when every node of the answer is known and was
 * given to the page.
 */

#ifndef JSD_DOMCOPY_H
#define JSD_DOMCOPY_H

#include <stddef.h>
#include <mynos_wire.h>

struct domcopy;

struct domcopy * domcopy_new(void);
void domcopy_free(struct domcopy * d);
/* the states forgotten (the browser said "all"; the pages' nodes kept) */
void domcopy_reset(struct domcopy * d);
/* [op] reads one node (its first argument) only */
int domcopy_node_op(const char * op, size_t n);
/* a node's state, as the browser tells it after "n" (the reader there):
   the strings read, or -1 if malformed */
int domcopy_record(struct domcopy * d, wire_reader * r);
/* the node [node] given to the page [page] */
void domcopy_given(struct domcopy * d, long page, long node);
/* the answer to [op] of the page [page], its arguments [args] (after the
   page's), written to [w] as the browser's reply (its status, its
   strings): 1, or 0 if the copy cannot tell */
int domcopy_answer(struct domcopy * d, long page, const char * op, size_t opn,
                   int argc, const char * const * args, const size_t * argl, wire_writer * w);
/* the states kept, the nodes given (for the log) */
int domcopy_size(const struct domcopy * d);
int domcopy_given_count(const struct domcopy * d);

#endif
