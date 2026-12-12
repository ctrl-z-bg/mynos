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
 * main() of the MyNOS OCaml runtime. The rest is the upstream OCaml
 * bytecode runtime, unchanged (libcamlrun.a, built with musl in the dev
 * container).
 *
 * The program to run: the first argument if there is one (the rest are
 * its arguments, Sys.argv); otherwise
 * init.byte from the RAM disk (memrofs, through the file functions of
 * libmynos: /sbin/init.byte, or at its root on a test's RAM disk);
 * otherwise the bytecode the kernel serves as "mynos_bytecode" (GRUB
 * module 1), as in the original MyNOS.
 */

#include <sys/stat.h>

extern void caml_main(char **argv);
extern void caml_do_exit(int retcode);

int main(int argc, char **argv)
{
  struct stat st;
  char *args[] = { "ocamlrun", "mynos_bytecode", 0 };
  if (argc > 1)
    caml_main(argv);   /* ocamlrun prog.byte args..., as on Unix */
  else {
    if (stat("/sbin/init.byte", &st) == 0) args[1] = "/sbin/init.byte";
    else if (stat("init.byte", &st) == 0) args[1] = "init.byte";
    caml_main(args);
  }
  caml_do_exit(0);
  return 0;
}
