JOE 4.8 (Joe's Own Editor) for MyNOS: jmacs (Emacs's keys), jstar
(WordStar's), jpico (pico's), joe; syntax highlighting for some 70
languages (OCaml, C, sh, Python, Makefiles, ...), in the Terminal window.

  ports/joe/build.sh [i386|x86_64|aarch64]

builds it with MyNOS's own compilers (musl-gcc in the dev containers),
linked with libmynos, into build/joe-ARCH/stage/usr/local/pkg/joe: bin/joe and
its links, etc/joe (the rc files), share/joe (syntax, colours, charmaps).

patches/mynos.patch, two things, neither MyNOS-specific in spirit:
- main.c: stdin is a constant in musl: freopen, not stdin = fopen;
- tty.c: without /dev/tty the terminal is stdin and stdout; typeahead
  is checked with poll(0), not with a non-blocking read. Both only for
  the MyNOS releases the package runs on (2.0.0 and later): since
  2026-12-23 libmynos has /dev/tty and the console's O_NONBLOCK, and
  tty.c's part can go when the package asks for a release with them
  (mynos-ecor);
- main.c: --as=NAME first, the name it goes by (jmacs, jstar, jpico):
  a package's commands all run bin/joe, not links to it.

files/zeta.jsf: MyNOS's own syntax file, for Zeta (packages/zeta), the
language of MyNOS's games for Z80 machines: build.sh adds it to JOE's
syntax files and *.zt to its ftyperc (declarations, types, commands,
strings, numbers, comments).

The package (ports/joe/package; tools/pkg-build-native.sh): pkg install
joe, then jmacs FILE (Ctrl-X Ctrl-S saves, Ctrl-X Ctrl-C quits), jstar,
jpico, joe. It runs on MyNOS 2.0.0 and later: it uses only the ANSI
sequences 2.0.0's Terminal knew (JOE's own terminal entry, no terminfo).
Checked 2026-12-09: x86_64 from the build, i386 installed by pkg from a
local index (OCaml and C highlighted, typing, saving, jstar's keys).
