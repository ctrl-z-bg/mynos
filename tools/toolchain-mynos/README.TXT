OCaml's native compiler for MyNOS on AArch64 (a Raspberry Pi 3, 4, 400)

  /usr/local/ocaml/bin/ocamlopt prog.ml -o prog         a native program
  /usr/local/ocaml/bin/ocamlopt -I +unix unix.cmxa mynos.cmxa prog.ml -o prog
  /usr/local/ocaml/bin/tm COMMAND...                    the command, timed

bin/ocamlopt   OCaml 5.5.2's native compiler, built for MyNOS: it runs
               bin/as and bin/ld itself. Its library: lib (OCAMLLIB_NATIVE
               moves it).
bin/as, bin/ld GNU binutils 2.44, built for MyNOS.
lib/           the standard library's native parts; unix, threads, str;
               MyNOS's Mynos (mynos.cmxa), Graphics (graphics.cmxa) and
               Num (nums.cmxa).
c/             musl's start files and C library, GCC's libgcc, MyNOS's
               libmynos and the OCaml libraries' stubs (libmynosrt).

Linking to /tmp and copying the program is quicker than linking to
/home/user.

Licences and sources
  GNU binutils 2.44: GPL version 3 or later. Its source, unmodified:
    https://ftp.gnu.org/gnu/binutils/binutils-2.44.tar.xz
    sha256 ce2017e059d63e67ddb9240e9d4ec49c2893605035cd60e92ad53177f4377237
    built by MyNOS's tools/build-toolchain-mynos.sh (its configuration).
  OCaml 5.5.2 (the compiler, its library): LGPL 2.1 with OCaml's linking
    exception. https://caml.inria.fr/pub/distrib/ocaml-5.5/ocaml-5.5.2.tar.gz
    (the compiler's configuration edited for MyNOS's paths: the script).
  musl 1.2.5: MIT. GCC's libgcc: GPL 3 with the GCC runtime library
    exception. MyNOS's libraries: GPL 2 or later.
