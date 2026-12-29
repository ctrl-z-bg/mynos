# GCC and binutils that run in MyNOS (mynos-7wqy.49)

GCC 14.2 (C, C++) and GNU binutils 2.44, to compile inside MyNOS, on x86-64, the
i386 and AArch64.

    pkg install gcc
    gcc -O2 hello.c -o hello
    g++ -std=c++20 hello.cc -o hello

`gcc`, `g++`, `cpp`, `as`, `ld`, `ar`, `nm`, `ranlib`, `strip`, `objdump`,
`objcopy`, `readelf`, `size`, `strings`, `addr2line`, `c++filt`, `gcov`. There
is no `cc`: in MyNOX that is TinyCC, which stays (`make CC=gcc` for a Makefile
that says `cc`). The programs start sooner without the commands' scripts,
from `/usr/local/pkg/gcc/bin`, for a long build put first in PATH.

**On a MyNOS of before 2.0.1+2331** (29 December 2026; `version` says it) it
works from `sh`, but `make -j` stops for ever, `make` and MyNOX do not find
the commands, and each compilation takes most of a second: update MyNOS.
`pkg` installs it from the system's level 2.1.2 on (the index says so; the
package's first index entry said 2.1.1).

Built from MyNOS's sources (the folder; `ports/gcc/package` makes the
package):

    tools/build-x86_64.sh; tools/build-mynox.sh
    ports/gcc/build.sh x86_64          # build/gcc-x86_64/root/usr/local/gcc
    ports/gcc/try.sh                   # tried in MyNOX, timed

The triple is `x86_64-pc-linux-musl`, MyNOX's `config.site`'s.

- **How it is built.** On the PC, with musl-cross-make's GCC of the same
  version (the mynos-dosbox container) and pkgsrc's wrappers for MyNOS.
  Only the compiler is compiled: libstdc++, libgcc and their headers are
  musl-cross-make's own, which programs cross-built for MyNOS already use.
- **What it makes:** shared programs of MyNOS's (PIE, `/lib/libc.mynos.2.so`
  as loader and C library); libstdc++ and libgcc linked in: so gcc is
  configured (`inside.sh`). The C headers are in the folder too: musl's, Linux's, libmynos's.
- **Not there:** `-static` (no `rcrt1.o`; tcc makes static programs), LTO,
  plugins, the sanitizers.
- **Licences:** the programs GPL v3 (`licenses/`); what is compiled is not
  under it (GCC's runtime exception, for libgcc and libstdc++). The sources,
  in one archive, are beside the package in its release (`sources.sh`,
  `SOURCES.txt`).

`cc1` shared, not static: 40 ms a start against 55 from `/tmp` and 320 from
the disk, once pagerd keeps it (its cache was 8 MB: 550 ms; JOURNAL-next,
2026-12-29).
