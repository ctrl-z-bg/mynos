# GCC and binutils that run in MyNOS (mynos-7wqy.49)

GCC 14.2 (C, C++) and GNU binutils 2.44, to compile inside MyNOX: the first
step of pkgsrc's own builds there (Perl, Emacs...). Not published, not on
MyNOX's RAM disk: a folder, `/usr/local/gcc`, 144 MB, for the system's disk.

    tools/build-x86_64.sh; tools/build-mynox.sh
    ports/gcc/build.sh x86_64          # build/gcc-x86_64/root/usr/local/gcc
    ports/gcc/try.sh                   # tried in MyNOX, timed

In MyNOX: `PATH=/usr/local/gcc/bin:$PATH`, then `gcc`, `g++`, `as`, `ld`,
`ar`... The triple is `x86_64-pc-linux-musl`, MyNOX's `config.site`'s.

- **How it is built.** On the PC, with musl-cross-make's GCC of the same
  version (the mynos-dosbox container) and pkgsrc's wrappers for MyNOS.
  Only the compiler is compiled: libstdc++, libgcc and their headers are
  musl-cross-make's own, which programs cross-built for MyNOS already use.
- **What it makes:** shared programs of MyNOS's (PIE, `/lib/libc.mynos.2.so`
  as loader and C library); libstdc++ and libgcc linked in. A `specs` file
  says so. The C headers are MyNOX's `/usr/include`.
- **Not there:** `-static` (no `rcrt1.o`; tcc makes static programs), LTO,
  plugins, the sanitizers. The i386 and AArch64 are in the recipe, not tried:
  MyNOX is x86-64 only (mynos-7wqy.50).
- **Licence:** GPL v3; its sources are fetched by hash, none kept here.
  Publishing it needs their sources said beside it.

`cc1` shared, not static: 40 ms a start against 55 from `/tmp` and 320 from
the disk, once pagerd keeps it (its cache was 8 MB: 550 ms; JOURNAL-next,
2026-12-29).
