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
 * gunzip_stubs.c: a gzip file decompressed by pieces, from an open file
 * (inflate.c), for pkg's archives (pkg/archive.ml): neither the file nor
 * its contents are ever whole in memory, nor in an OCaml string, whose
 * limit is 16 MB on the i386 (mynos-7wqy.44). Called by name (Caps), so
 * that no other program names it: a package's bytecode, linked against this
 * runtime's list, still starts on a MyNOS from before.
 */

#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/fail.h>
#include <caml/custom.h>
#include "inflate.h"

#define State(v) (*(struct inflate **)Data_custom_val(v))

static void finalize(value v) { inflate_free(State(v)); }

static struct custom_operations gunzip_ops = {
  "mynos.gunzip", finalize, custom_compare_default, custom_hash_default,
  custom_serialize_default, custom_deserialize_default,
  custom_compare_ext_default, custom_fixed_length_default };

/* the gzip file that [fd] (a Unix.file_descr, which stays the caller's to
   close) reads from where it is */
CAMLprim value caml_mynos_gunzip_open(value fd)
{
  CAMLparam1(fd);
  CAMLlocal1(v);
  v = caml_alloc_custom_mem(&gunzip_ops, sizeof(struct inflate *), 600000);
  State(v) = NULL;
  State(v) = inflate_new(NULL, 0, Int_val(fd));
  if (!State(v)) caml_raise_out_of_memory();
  CAMLreturn(v);
}

/* up to [len] bytes into [buf] from [off]: how many, 0 at the end (the
   trailer's CRC-32 and length checked); Failure with what is wrong */
CAMLprim value caml_mynos_gunzip_read(value v, value buf, value off, value len)
{
  long n;
  if (Long_val(off) < 0 || Long_val(len) < 0 || (size_t)Long_val(off) + (size_t)Long_val(len) > caml_string_length(buf))
    caml_invalid_argument("gunzip");
  n = inflate_read(State(v), Bytes_val(buf) + Long_val(off), (size_t)Long_val(len));   /* (no OCaml allocation in it) */
  if (n < 0) caml_failwith(inflate_why(State(v)));
  return Val_long(n);
}
