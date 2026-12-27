/*
  MyNOS
  Copyright (C) 2026
  MyNOS team

  This library is free software; you can redistribute it and/or modify
  it under the terms of the GNU Lesser General Public License, version
  2.1, with the OCaml static linking exception (mynos-lib/COPYING.LIB;
  SPDX-License-Identifier: LGPL-2.1-only WITH OCaml-LGPL-linking-exception).
  A program may contain it and have the license its authors choose.
*/

/*
 * gzip_stubs.c: a gzip file (RFC 1952) decompressed, string to string, for
 * module Gzip (mynos-lib/ocaml/gzip.ml), with inflate.c. In C, not OCaml:
 * bytecode decoding megabytes a bit at a time was too slow on a Raspberry
 * Pi. A primitive of its own (caml_mynos_gunzip), linked only by the
 * system's programs, as caml_mynos_machine. An archive's size has no limit
 * with gunzip_stubs.c's, by pieces, which pkg uses (mynos-7wqy.44).
 */

#include <stdint.h>
#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/fail.h>
#include "inflate.h"

/* Gzip.decompress: the gzip file's contents, or Failure with what is
   wrong */
CAMLprim value caml_mynos_gunzip(value data)
{
  CAMLparam1(data);
  CAMLlocal1(out);
  size_t n = caml_string_length(data), size;
  const unsigned char * p = (const unsigned char *)String_val(data);
  struct inflate * s;
  const char * why = NULL;
  long got;
  unsigned char one;

  if (n < 18 || p[0] != 0x1f || p[1] != 0x8b) caml_failwith("not a gzip file");
  /* the output: the trailer's ISIZE bytes */
  size = (size_t)((uint32_t)p[n - 4] | (uint32_t)p[n - 3] << 8 | (uint32_t)p[n - 2] << 16 | (uint32_t)p[n - 1] << 24);
  if (size > Bsize_wsize(Max_wosize) - 1) caml_failwith("too long for a string");
  out = caml_alloc_string(size);
  s = inflate_new((const unsigned char *)String_val(data), n, -1);   /* (the GC may have moved it; no more from here) */
  if (!s) caml_raise_out_of_memory();
  got = inflate_read(s, Bytes_val(out), size);
  if (got < 0) why = inflate_why(s);
  else if ((size_t)got < size) why = "less data than the trailer says";
  else {
    got = inflate_read(s, &one, 1);
    if (got != 0) why = got < 0 ? inflate_why(s) : "more data than the trailer says";
  }
  inflate_free(s);
  if (why) caml_failwith(why);
  CAMLreturn(out);
}
