# pkgsrc for MyNOX: the trial

Status: trial done by agent2 on 2026-12-26 (Emacs added the same day); **pkgsrc chosen by Cesare the same day** ("The choice", below); the trial on Cesare's word ("vai con la
prova pkgsrc"). mynos-7wqy.7. The files MyNOS
adds to pkgsrc: `ports/pkgsrc` (its README says how to run it again).

## The question

Before many recipes are written: does pkgsrc cross-build MyNOX's
programs well enough, or do we write recipes of our own (`ports/`) until
MyNOX compiles by itself? The trial, two days at most: pkgsrc 2026Q3
cross-building for x86-64, four packages of different kinds: zlib (a
library), Lua (an interpreter, readline), less (a curses program), git
(many dependencies: OpenSSL, curl, pcre2, expat, gettext).

## What came out

**All four build, and run in MyNOX.** On super6k, in the mynos-dosbox
container, from the pkgsrc tarball, with no change to MyNOS (libmynos,
the kernel, the services: none). In MyNOX x86-64, on an ext2 disk with
the packages unpacked in `/usr/local` (`ports/pkgsrc/tryboot.sh`):

- `lua5.4 -e 'print(6*7, _VERSION)'`: 42, Lua 5.4;
- `less --version`: less 704;
- git 2.55.0: `init`, two commits, the second file read back from the
  object store (300 lines), `git fsck` clean (zlib's work);
- `git ls-remote https://github.com/git/git HEAD`: exit 0, the hash
  (curl 8.23 over OpenSSL 3.6.5, the CA bundle of MyNOX's
  `/share/cacert.pem` given in `GIT_SSL_CAINFO`).

For those four, pkgsrc built 15 packages for MyNOS (zlib, Lua, less,
git-base; ncurses, editline, OpenSSL, curl, nghttp2, pcre2, expat,
libxml2, libiconv, bzip2, xmlcatmgr) and 29 for the build machine (its
tools: Python 3.13, Perl, OpenSSL, gettext-tools, mandoc, xz, the cross
libtool...). The numbers below are of a last run from scratch with the
final files; the four checks above passed again with its packages.

**Time and space** (super6k, a shared machine at load 20 to 35 of 96
threads; the sources already downloaded; one package at a time, `make`
not in parallel):

| Step | Time |
|---|---|
| pkgsrc's bootstrap (bmake, pkg_install) | 62 s |
| zlib | 8 s |
| Lua (with ncurses, editline, cross libtool) | 2 min 29 s |
| less | 5 s |
| git (its dependencies, and the build machine's tools: most of it, Python, Perl and two OpenSSLs) | 23 min 15 s |
| **all** | 27 min |

pkgsrc's tree is 1.3 GB unpacked (62 MB compressed). The sources
fetched for the four: 214 MB; the bootstrap and the build machine's
tools: 457 MB; the work folders: 5.5 GB (`make clean` takes them
away). MyNOS's packages themselves: 61 MB compressed, git-base's
archive alone 38 MB: its programs are static (git 5 MB, git-remote-http
11 MB with curl and OpenSSL in it; Lua 0.8 MB, less 0.5 MB).

## Emacs, the second round

Asked by Cesare the same day: Emacs 30.2, first without X
(`editors/emacs30-nox11`), then with X and the Athena toolkit
(`editors/emacs30`). **Both build and run in MyNOX**: in the console,
in an xterm, and as an X window of its own (menus, tool bar), files
edited, saved (with their `~` copies), Lisp evaluated; a package of
58 MB without X, 60 MB with it, whose `emacs` starts in 3 s under QEMU
without KVM.

Emacs's build runs what it builds: `make-docfile`, then `temacs`, which
loads the Lisp and saves it in a dump (`emacs.pdmp`) that `emacs` reads
at start. Built for MyNOS, they do not run on Linux. So
(`ports/pkgsrc/emacs.sh`, `emacs-dump.sh`; `doc/guides/pkgsrc.md`, 7):
the same Emacs built for the build machine does that part of the build
(its tools, its temacs for the Lisp); MyNOS's temacs becomes the
package's `emacs`; the dump is made in MyNOX, where it runs (14 s), and
put in the package. Not pkgsrc's way of doing it, three steps of ours
around it; the other programs whose build runs what it builds would go
the same way.

**Emacs found five defects in libmynos** (fixed, with the build, the
same day: `doc/JOURNAL-next.md`): `O_PATH` taken for a write (Emacs's
`file-attributes`: EISDIR on a folder); no `FIONREAD` on the console
(Emacs took the failure for a terminal gone and ended); Ctrl-C an
interrupt whatever the interrupt key (Emacs's is C-g, and C-x C-c
ended nothing); a write to descriptor 0, which `/dev/tty` is, put on
the kernel's screen (under X, behind it: Emacs ran, unseen); and a
terminal gone (an xterm closed by twm's Exit) left its programs reading
the system console beside its own shell. MyNOS, not only MyNOX: the
terminal windows and ssh sessions have the same code.

With X, pkgsrc wanted cairo, harfbuzz and desktop-file-utils, which
bring glib2 and Python built for MyNOS: left out for MyNOS (change 6
below), Athena needs none of them. The X libraries (libX11, xcb, Xt,
Xaw...) and the image ones (jpeg, png, gif, tiff) came from pkgsrc as
they are, once CMake's and meson's packages were told to make static
libraries too (`MyNOS.mk`); Emacs's link was given the libraries those
static ones need (`mk.conf.mynos`), which shared ones would have
brought themselves.

## What had to change, and where

**In MyNOS: nothing for the first four; the five defects of libmynos
for Emacs (above).** In MyNOS's files for pkgsrc (`ports/pkgsrc`):

1. **The platform, `mk/platform/MyNOS.mk`.** pkgsrc sees an operating
   system called MyNOS (`OPSYS=MyNOS`, as MyNOX's `uname -s`); configure
   scripts see `x86_64-pc-linux-musl` (`config.sub` does not know
   `mynos`: as `systems/mynox/config.site`). Static programs only:
   `_OPSYS_SHLIB_TYPE=none`, what pkgsrc already does for FreeMiNT (the
   PLISTs' shared libraries become comments), `--disable-shared` for
   libtool's packages, `BUILD_SHARED_LIBS=OFF` for CMake's,
   `default_library=static` and `prefer_static` for meson's (the
   libraries a static one needs, found through pkg-config), no rpath,
   no SSP, RELRO or FORTIFY.
2. **The compilers, `mk/tools/cross.MyNOS.mk` and `tooldir.sh`.**
   musl-cross-make's gcc and g++ (the mynos-dosbox container's: a C++
   compiler is needed, ncurses has C++ bindings), with MyNOS's flags from
   `ports/target.sh`. The wrapper drops a `-lc` it is given: it put
   musl before libmynos, and every link test of git's configure failed
   on twice-defined `readlink`, `_Exit`, stdio.
3. **`mk.conf`**: the cross settings, the native compiler (pkgsrc knows
   it on NetBSD, Minix, QNX, not on Linux), and four packages':
   OpenSSL's target (`linux-x86_64 no-shared no-module`); git's answers
   to the tests its configure would run on MyNOS (iconv's BOM, `fread` of
   a folder, `snprintf`, `REG_STARTEND`) and curl's libraries for a
   static link (`-lcurl` alone is not enough without shared libraries).
   Three more were needed before pkgsrc's change 1 and are probably not
   now (pkg_install-info's getopt twice, editline for readline, curl
   without IDN: readline and libidn2 have info files): kept, untried
   without.

**In pkgsrc itself: six small changes** (`ports/pkgsrc/pkgsrc.patch`),
all about a cross build to a system other than the build machine's,
which pkgsrc says it does not do yet ("This currently works only for
NetBSD"):

1. `mk/bsd.prefs.mk`: a tool built for the build machine during a cross
   build was told `OPSYS=MyNOS`: pkgsrc handed OPSYS, OS_VERSION and
   OPSYS_VERSION to every make it starts, on the command line, where
   they win over its own setting (native, or the target's for the cross
   libtool). gettext-tools for Linux was packaged as MyNOS's, without
   its shared libraries, and failed (and Python and Perl for the build
   machine were built as MyNOS's, by luck without harm). Now they are
   not handed down: each make computes them, as it already did for a
   first one. Unseen from NetBSD to NetBSD, where both are the same.
2. `mk/tools/replace.mk`: a run-time tool (`USE_TOOLS+=sh:run`) refused
   any cross build to another system; a platform can now name the tools
   it has where the build machine has them (`sh`: BusyBox's ash in
   MyNOX).
3. `mk/plist/shlib-none.awk`: on a system without shared objects, also
   the modules (OpenSSL's `engines-3/*.so`) are left out, not only
   `lib*.so`; and `lib/libfoo.so` is `lib/libfoo.a`, the library such a
   system has (CMake's packages list only the shared one), listed once.
4. `devel/editline/builtin.mk`: readline's names mapped to editline lost
   ncurses when no termcap is the system's (an empty library name).
5. `www/curl/Makefile`: OpenSSL looked for in the cross root, not on the
   build machine.
6. `editors/emacs30/Makefile`: on MyNOS, without cairo, harfbuzz and
   desktop-file-utils (glib2, and Python for MyNOS, otherwise).

Each could go upstream (pkgsrc-users), with a MyNOS platform, if pkgsrc
is chosen. Smaller things met: a rootless container's tar (owners it
cannot give: `TAR_OPTIONS=--no-same-owner`); packages with info files
ask for `install-info` at run time (change 2 lets it through).

## Cross-building or building on MyNOX?

**Cross-building is good enough.** 15 of MyNOS's packages built with
five small fixes to pkgsrc, and what failed was cross-building to
another system, not MyNOS: each fix was found once and serves all
packages after it. What cross-building cannot do, it said clearly: the
tests configure runs (git's, answered in mk.conf), static links of
libraries that need others (curl's). Building on MyNOX itself would
avoid the answers but needs gcc there (tcc does not compile ncurses'
C++, nor much of pkgsrc's C reliably), Perl and Python as MyNOX's own
programs, and MyNOX's speed (GNU hello's configure: about 1.5 minutes
there): later, when MyNOX compiles by itself.

## How its packages would reach pkg

pkgsrc makes binary packages (`.tgz`, with `+CONTENTS`: files, the
dependencies, `@pkgdep`). Its paths are fixed when it builds (git looks
for `/usr/local/libexec/git-core`, `/usr/local/etc/git/gitconfig`), so a
pkgsrc package lives in one shared prefix, not in its own folder as
pkg's native packages (binary-packages.md, choice 5). Two ways:

1. **pkg installs pkgsrc's archives** (the proposal): the index points
   at the `.tgz` of a GitHub release, as for native packages, for the
   generation it was built for; pkg unpacks it in the prefix, keeps
   `+CONTENTS` to remove it, installs the `@pkgdep`s first, and does
   what pkgsrc's install script would (copying `share/examples` into
   place: `CONF_FILES`; the trial did it by hand, git's templates). The
   index can be made from the packages' `+CONTENTS` and `+COMMENT`
   (pkgsrc's `pkg_summary`).
2. **pkgsrc's own pkg_add in MyNOX**: pkg_install cross-built for MyNOS;
   pkgsrc's tools as they are, beside pkg. More to port, two package
   tools.

The prefix: `/usr/local` in the trial (MyNOX's disk keeps it, ext2-
system-disk.md); pkgsrc's custom is `/usr/pkg`.

**Done (mynos-7wqy.37, the first way)**: an index entry `"kind": "pkgsrc"`,
an archive for each processor as a native package's;
`tools/pkg-build-pkgsrc.sh OUTDIR ARCHIVE.tgz...` makes them from pkgsrc's
`.tgz` (`@name`, `@pkgdep` by name, `+COMMENT`, `MACHINE_ARCH`, the
commands in `bin/`) and adds them to the generation's index. pkg reads the
archive's tar itself (pax headers: bsdtar's long names), refuses files
outside `+CONTENTS` or another package's, writes the files in `/usr/local`
with their modes (nor a command of MyNOS's own packages, nor do those
write over a pkgsrc file: both refused, with the owner's name, before an
older version goes), keeps `+CONTENTS` and the rest in `/usr/local/pkg/NAME`;
symbolic and hard links, or copies on FAT; from `+INSTALL`, without
running it (MyNOS's sh is not POSIX's), its `# DIR:` (made) and `# FILE:
... c EXAMPLE` lines (CONF_FILES: copied if not there; removed with the
package only if unchanged); `@exec` not run, said. Removed: its files, the
folders they leave empty. The suite's lane g installs and removes two
packages made as pkgsrc makes them (`tests/pkgsrc/make.sh`); by hand in
MyNOX, the trial's git, Lua and less with their 15 packages, installed,
run and removed. Not done:
where pkgsrc's packages are published (a release beside the native
ones', `pkgsrc-GEN`?), and building the index from a real pkgsrc run:
the publisher's, Cesare's.

**Looked at again (2026-12-29, mynos-7wqy.49):** gcc and g++ 14.2 run in
MyNOX (`ports/gcc`), and GNU hello's configure takes 19 s with gcc, 13 with
tcc (Linux: 4.6 on the same machine). Building there is worth trying: next,
pkgsrc's bootstrap in MyNOX, zlib and less; then Perl, Emacs and git. The
packages published stay cross-built: MyNOX is x86-64 only.

## What was not tried

The i386 and AArch64 (the same files, another `CROSS_MACHINE_ARCH` and
`tooldir.sh`'s compiler: musl-cross-make's are in the container);
MyNOS proper instead of MyNOX (git's scripts need a POSIX `/bin/sh`;
MyNOS's sh is not; Emacs with X through Xmynos on MyNOS proper is next);
C++ programs of their own (a C++ library, Lerc, linked into Emacs);
Perl or Python as MyNOS's packages; pkg's side (above).

## Shared libraries, the trial (mynos-7wqy.39)

Asked by Cesare (2026-12-27: "in theory dynamic is better, list the pros
and cons", then "go"). The same four packages (zlib, Lua, less, git and
their dependencies: curl, OpenSSL, nghttp2, ncurses, editline, libiconv,
libxml2, pcre2, expat, bzip2) built again with `MYNOS_SHARED=yes`
(`ports/pkgsrc/full-dyn.sh`): position-independent programs and shared
libraries, linked to `libc.mynos.2.so`, started by `/lib/ld-mynos`
(loader.md); the libraries in `/usr/local/lib`, which musl's loader looks
in by default (no `LD_LIBRARY_PATH`: ld-mynos takes it away).

**What it took.**
- `tooldir.sh`, the compilers: `-fPIC` always, a program `-pie` with
  `/lib/libc.mynos.2.so` for interpreter; the start files and the C
  library named on the command line (the compiler's own, musl's, came
  before the cross root's: the first program named `libc.so`, musl's);
  with `-nostdlib` given (libtool's C++ libraries, which name the start
  files themselves as they saw them) nothing added but the link's flags.
- `MyNOS.mk`: `_OPSYS_SHLIB_TYPE=ELF`, `-Wl,-E` for programs that load
  modules, none of the static settings (`--disable-shared`, CMake's,
  meson's); `mk.conf.mynos`: OpenSSL shared, without its AF_ALG engine
  (Linux's kernel crypto sockets; pkgsrc lists it on Linux only).
- The cross libtool, a tool of the build machine's made for MyNOS, made
  again: made by the static run, it kept every library static.
- MyNOX's RAM disk: `/lib/ld-mynos` and `/lib/libc.mynos.2.so`, which only
  MyNOS's had.
- **A defect of the loader, found by it** (JOURNAL-next): `libc.mynos.2.so`
  has thread-local data of its own (libmynos's `__thread`: a link met on a
  path, a thread's signal mask, its alternate stack), which musl's libc
  never has, and musl's loader gave it no TLS module. Every dynamic program
  that opened a file through a symbolic link ended (`libz.so.1 ->
  libz.so.1.0.2`: all of them), and since 126cd694 so would one whose
  signal handler runs in the signal thread. `loader/musl-ldso-tls.c`: a
  module of the static TLS, after the program's; tests/dyn checks the
  three.

**What came out** (MyNOX x86-64, KVM; the static packages beside):

| | static | shared |
|---|---|---|
| the 15 packages, compressed | 63.5 MB | 42.4 MB |
| git-base | 38.7 MB | 22.7 MB |
| curl | 4.0 MB | 1.8 MB |
| OpenSSL | 9.0 MB | 9.4 MB |
| 200 starts of Lua (`lua -e ""`) | 0.66 s | 0.89 s |
| 200 starts of git (`git --version`) | 11.9 s | 1.2 s |

The checks of the static trial pass the same: Lua, less, git's commit,
git over https (curl and OpenSSL shared). A small program starts some 1 ms
later (Lua: 3.3 ms, 4.5 ms); a big one much sooner (git: 60 ms, 6 ms): the
kernel reads a static program whole at each start, pagerd maps a shared
library's pages once for all and only those touched. The libraries of
ncurses, editline and OpenSSL are smaller than the static programs that
each carried them; a package with one library and no programs (zlib) is a
little bigger (the `.so` beside the `.a`).

**Decided (Cesare, 2026-12-27): shared** is the default for pkgsrc's
packages for MyNOS (`MYNOS_SHARED=no` still builds static); MyNOS's own
programs of the system, and those secretsd knows by name, stay static
(loader.md). **Published** in a release `pkgsrc-2.1` of mynos-packages,
beside `native-2.1`, their entries in `index-2.1.json` (`"kind":
"pkgsrc"`, which the pkgs before mynos-7wqy.37 leave out); each
publication still asked of Cesare.

The trial's set built shared for the three (git-base 22.7, 24.9 and 22.3
MB on x86-64, the i386 and AArch64; 41, 44 and 41 MB the 15 packages), and
installed by pkg on MyNOS itself (its FAT disk: the libraries' symbolic
links as copies) from a local repository: Lua and its two libraries,
installed, run, removed, on each (`ports/pkgsrc/tryboot-pkg.sh`). On the
way, the i386's shared libc lacked musl's names of 32-bit times (`stat`,
`time`...: JOURNAL-next), which configure tests link.

Not yet tried shared: Emacs (its build runs what it builds), C++ programs
(libstdc++ shared would be MyNOS's to carry), i386 and AArch64 (.38).

## The other processors (mynos-7wqy.38)

The container's musl-cross-make compilers for the i386 and AArch64,
`tooldir.sh` told which (`MYNOS_ARCH`: compilers named as pkgsrc names
the processor, `i486-pc-linux-musl` for the i386; the processor's MyNOS
tree for libmynos), `mk.conf.mynos` with `CROSS_MACHINE_ARCH` (a tool
folder and a cross root for each; OpenSSL's names, `linux-elf`,
`linux-aarch64`), `ports/pkgsrc/arch.sh ARCH PKGPATH...`. The build
machine's tools are the x86-64 run's. Static (the default until
decided); Lua first, on each, then the rest.

| | i386 | AArch64 |
|---|---|---|
| Lua (with ncurses, editline, the cross libtool) | 57 s | 57 s |
| zlib, less | 2 s, 7 s | 2 s, 8 s |
| git and its 11 (curl, OpenSSL...) | 6 min 42 s | 7 min 23 s |
| git-base's package | 41.4 MB | 40.8 MB |

Run on MyNOS itself (MyNOX is x86-64 only), from its FAT32 disk: Lua (a
script with a table of 100,000), `git --version`, `less --version`, on
the i386 (KVM) and AArch64 (emulated).

Two things the x86-64 run did not show:
- what pkgsrc builds as a dependency (the cross libtool too) does not get
  bmake's command line: `MYNOS_SHARED=no` given there, the cross libtool
  read `yes` from `mk.conf` and every library was to be shared. `arch.sh`
  writes the kind into `mk.conf` for its run.
- a package's configure builds a program for the build machine (ncurses'
  `BUILD_CC`): the build machine's gcc found the cross `ld` on PATH, which
  for x86-64 and the i386 can link for x86-64 too, by chance, and for
  AArch64 cannot. `NATIVE_CC` is `/t/native/gcc`, gcc with `-B/usr/bin/`.

## Python (mynos-7wqy.40)

pkgsrc's `lang/python313` (3.13.15, the default), shared: a package of
46.7 MB (its tests and their bytecode in it), 16 packages under it
(OpenSSL, sqlite3, libffi, mpdecimal, xz, bzip2, gdbm and gdbm_compat,
readline, ncurses...). Its build machine's Python was there already (git's
tools). What it took:
- configure is told `ac_sys_system=MyNOS` by pkgsrc, a system it does
  not know: no shared libpython, its modules linked by a bare `ld`, OpenSSL
  looked for as files on the build machine. `mk.conf.mynos`, through
  `CONFIGURE_ARGS.MyNOS` (added after the package's own):
  `ac_sys_system=Linux`, whose ways are MyNOS's; `--with-openssl` in the
  cross root; `/dev/ptmx` yes (libmynos's), `/dev/ptc` no.
- `pkgsrc.patch`: python313 takes gdbm_compat's ndbm on MyNOS as on Linux
  (musl has none); gdbm_compat linked the cross root's libgdbm, not
  `/usr/local`'s of the build machine (a defect of pkgsrc's cross builds,
  `${_CROSS_DESTDIR}`).
- `tools/pkg-build-pkgsrc.sh` read `@pkgdep gdbm-1.26{,nb[0-9]*}` as a
  package named so: pkgsrc's forms of a dependency read explicitly.

In MyNOX (`trydisk-python.sh`, `tryboot-python.sh`): pkg installs it and
its 16 from a local repository; `python3.13 -c pass` under a second;
`python-check.py`: OpenSSL (a SHA-256, its version), sqlite3, ctypes
(libffi: `CDLL(None).strlen`), decimal, lzma, bz2, zlib, four threads, a
child process, ndbm; 0.4 s. `sys.platform` is `linux` since 3.13.15nb1
(mynos-7wqy.53): pkgsrc's `platname.mk` gives the name alone to Linux, and
the name and the version, `linux2`, to a system it does not know, where
programs compare with `== "linux"`. Twice, in the first two boots, `import ssl` hung the process
whole; never again in 60 tries: mynos-7wqy.43.
For the i386 and AArch64 the same recipe builds it (4 min 27 s, 4 min
44 s). On MyNOS itself: the i386's, installed by pkg (its archive by pieces
since mynos-7wqy.44; with its 15 packages, under KVM, 408 s
on ext2, 662 on FAT), runs python-check.py whole, in 2.3 s; AArch64's the same, emulated, in
29 s (pkg installing it there, emulated, on FAT, took too long to wait
for: by hand too).

**Perl does not cross-build**: its `Configure` compiles and runs test
programs (`./try`), which a MyNOS program cannot be on the build machine,
and pkgsrc has no cross way for `lang/perl5`. The ways left: perl-cross (a
configure written for cross builds, outside pkgsrc), or Perl built in
MyNOX by its own compiler. Deferred by Cesare (2026-12-27): mynos-7wqy.45.

## ScummVM and DOSBox-X (mynos-7wqy.41)

pkgsrc's `games/scummvm` (2026.3.0) and `emulators/dosbox-x` (0.84.3),
shared, for the x86-64: ScummVM's package 125 MB (every engine), DOSBox-X's
7.9 MB, 33 packages under them (SDL3, sdl2-compat, SDL2_net, fluidsynth,
FLAC, Vorbis, Theora, libmad, FreeType, fribidi, curl and OpenSSL...). On
MyNOS itself, under KVM, pkg installs them from a local repository, both
print their versions at the console and open their windows in the graphical
session (`tryboot-sdl.sh`): ScummVM's launcher, DOSBox-X's `Z:\>` with
`dir` and `ver`. Cesare tried DOSBox-X there (it works).
What it took:
- **SDL with MyNOS's drivers.** `devel/SDL3` with `ports/sdl3`'s patches and
  its two drivers, as pkgsrc's local patches (`localpatches.sh`,
  `LOCALPATCHES` in `mk.conf.mynos`), its other drivers off. SDL2 programs
  take sdl2-compat (a package of MyNOS's, `pkgs/devel/sdl2-compat`: SDL2's
  interface on SDL3), through `BUILDLINK_PKGSRCDIR.SDL2`; pkgsrc's
  `devel/SDL2` would bring X11's and ALSA's drivers. SDL3's driver had a
  defect for programs drawing on the window's surface, which DOSBox-X
  showed (JOURNAL-next).
- **Fewer dependencies.** No OpenGL (ScummVM `--opengl-mode=none`, its
  shaders out of its PLIST; DOSBox-X's option off), no X11, ALSA or ffmpeg
  (DOSBox-X); no liba52 for ScummVM (its configure of 2002 hung in pkgsrc's
  environment), no libpcap (it needs flex, which pkgsrc does not
  cross-build) nor libslirp (glib2) for DOSBox-X: no network for its DOS.
  fluidsynth without OpenMP: MyNOS has no libgomp, and both programs stopped
  at load. libsamplerate (Fortran's libtool) left out of SDL2's
  buildlink3. Changes in `pkgsrc.patch`, settings in `mk.conf.mynos`.
- **musl.** DOSBox-X counted on glibc's headers bringing others
  (`mode_t`, `open`: `-include` of `sys/types.h` and `fcntl.h`), on
  `fopen64` without `_LARGEFILE64_SOURCE`, on C++'s `NULL` not being
  `nullptr` (compared with an enum: a local patch), and on `sys/perm.h`
  (musl's `sys/io.h`); its speexdsp on gcc before 14. ScummVM's configure
  runs what it compiles unless `--host` is given.
- **Shared, all the way.** libjpeg-turbo was still told to build static
  only (Emacs's static days); fixed for the shared build.
- **The other processors.** On the i386, `-fstack-protector` calls
  `__stack_chk_fail_local`, which musl keeps hidden in its static libc:
  `libssp_nonshared.a` is now in every shared link (`tooldir.sh`). CMake is
  not told the target's processor by pkgsrc, so libjpeg-turbo built the
  build machine's SIMD for the AArch64: off outside the x86-64. DOSBox-X's
  x86 dynamic core left a text relocation, which MyNOS's loader does not
  allow (the code is mapped read-only: the program was killed at its first
  instruction); pkgsrc already turns it off for NetBSD's i386, and now for
  MyNOS's. DOSBox-X asks for `-latomic` on the AArch64: MyNOS has no
  libatomic.so, so it is linked in, as libstdc++ (`tooldir.sh`). On the
  i386 (KVM, unpacked by hand: pkg's 16 MB limit, mynos-7wqy.44) both print
  their versions and open their windows, as on the x86-64; on the AArch64
  (emulated, unpacked) both print their versions at the console. Each takes
  some 35 minutes to build for each processor (`arch.sh` sets no
  `MAKE_JOBS`: ScummVM's thousands of files one or two at a time).
- **fatfs.** Installing OpenSSL (5000 man pages in one folder) took more
  than 20 minutes on FAT: each new file wrote, decoded and searched its
  whole directory. Fixed on v1.x and next (mynos-35jc): with it, MyNOS
  boots, pkg installs the 35 packages (155 MB) and both print their
  versions in under 5 minutes.

## Doom, a Prolog and VICE (mynos-6m7x)

Cesare, 2026-12-30: a Doom, a Prolog and VICE from pkgsrc. On x86-64.

- **Doom: `games/chocolate-doom` 3.1.0** (GPL 2) with `games/freedoom` 0.13.0
  (modified BSD). Of pkgsrc's Dooms it is the one that asks for SDL2 and
  nothing of OpenGL, and it makes the music itself (OPL); Freedoom's levels
  keep to the original engine's limits and are tested with it. Started as
  `chocolate-doom -iwad /usr/local/share/doom/freedoom1.wad`. Without
  libsamplerate (fftw is Fortran), an option that is off by default.
- **VICE: `emulators/vice` 3.10** (GPL 2) with its SDL2 interface, for GTK 3
  is pkgsrc's default; no raw network (libpcap), no OpenMP. **Without the ROM
  images**, whose copyright pkgsrc itself calls questionable (RESTRICTED: no
  binary package on its servers): the recipe takes them out, those not
  called `.bin` too (C128's `kernalfi`..., `chargen.de`, `scpu64`), and an
  emulator that misses one says which file, and the folder for it
  (`~/.local/share/vice/C64`, `share/doc/vice/README.roms`). To check a
  package: the images of VICE's sources looked for by their contents in
  every file of it.
- **`vice-roms`** (Cesare, the same day: "uno script che scarica quelle rom e
  le mette nel posto giusto"; mynos-7wqy.62, `vice` 3.10nb7): the user's
  machine fetches VICE's sources, 14 MB, from its authors' place, and writes
  the 110 images alone in `~/.local/share/vice` (`-s`: for every user). A C
  program, not a script: MyNOS has no `tar` nor `sha512sum`, and libcurl,
  zlib and OpenSSL come with VICE's package anyway; the same on MyNOX. It
  says whose they are and asks first; it writes nothing unless the archive
  has the SHA-512 of pkgsrc's `distinfo`. We distribute none of them.
- **Prolog: `lang/swi-prolog-lite` 8.0.2** (LGPL 2.1), built inside MyNOX: the
  build runs the Prolog it has made. gprolog compiles to machine code of its
  own, for few processors. pkgsrc marks SWI-Prolog BROKEN with today's
  OpenSSL: left out are its `ssl` package, which its `http` named too (https
  only is lost), and the manual's pages.
- **In MyNOX** a program that draws on MyNOS's display has no place under
  `startx`, where X has the whole screen (displayd: "another window has the
  whole screen"). `fullscreen PROGRAM`, from the text console, turns the
  display's session on for it and off at its end; or `WINDOW=1 startx`.
  Since SDL3 3.4.16nb1, of the same day, SDL has X11's driver too, and such a
  program is a window of X's session (sdl3.md, mynos-7wqy.60).

## pkgin (mynos-bn2u)

Cesare's decision, 2026-12-27, on an RFC ("RFC: pkgin su MyNOS",
https://claude.ai/artifact/MBqxaqojGdLkMP4dFi3ECD): **pkg stays MyNOS's
only package manager, for every kind of package; pkgin and pkg_install come
to MyNOX only**, on the same registry of the installed packages, pkgsrc's
`pkgdb` in `/usr/local/pkgdb` (pkgsrc's default with the prefix
`/usr/local`, on the packages' disk, the cross root's already). In three
steps: the repository in pkgsrc's format; pkg on the `pkgdb`; pkgin and
pkg_install cross-built for MyNOX. Not now: pkgin on MyNOS proper (it needs
a POSIX shell, and pkg does it all there), packages' signatures (the
archives come from a GitHub release over HTTPS and pkg checks the index's
BLAKE2b), `pkg_admin audit` (MyNOS is not an exposed server, and the list
of vulnerabilities would have to be fetched and kept). Wine through pkgsrc
(mynos-m3mx.8) is not affected.

**Step 1, the repository** (mynos-bn2u.1). `tools/pkg-build-pkgsrc.sh`
writes, beside the index, `pkgsrc/pkg_summary.gz` (pkg_summary(5), what
pkgin reads): the x86-64's packages only, MyNOX's processor, with the fields
of `pkg_info -X` and `FILE_NAME` the archive's name in the repository
(`NAME-VERSION-ARCH-HASH.tgz`), so that the other processors' archives sit
in the same release. A package given again replaces its entry.
Doing it showed that the packages' `REQUIRES` were the build machine's:
pkgsrc runs `ldd` on what it built, and Linux's ldd took MyNOS's programs
for its own (`/lib/x86_64-linux-gnu/libc.so.6`...). A `mynos-ldd` reading
the programs' `NEEDED` gave the right ones (`/usr/local/lib/libz.so.1`), and
then pkgin's build stopped: pkg_add, installing a dependency into the cross
root, looks for each `REQUIRES` library on the build machine (a destdir only
with `-P`, which pkgsrc does not give it). So MyNOS's cross builds record
none, nor `PROVIDES` (`CHECK_SHLIBS_SUPPORTED=no` in `MyNOS.mk`, as pkgsrc's
emulator packages); pkgin goes by `DEPENDS`. Packages built before keep
the wrong lines: they are built again before they are published.

**Step 2, one registry** (mynos-bn2u.2). For each of pkgsrc's packages it
installs, pkg writes its record in `/usr/local/pkgdb/NAME-VERSION`, as
pkg_add would: the package's own files (`+CONTENTS`, `+COMMENT`, `+DESC`,
`+BUILD_INFO`, `+SIZE_PKG`...), `+INSTALLED_INFO` (`automatic=yes`) for one
installed for another, `+REQUIRED_BY` (the records whose packing lists need
it), and its name in the `+REQUIRED_BY` of those it needs; removing it
takes all that away (Pkgdb.record_write, record_forget). pkg's own record
in `/usr/local/pkg/NAME` stays, with what pkgsrc's has not (the index's
hash, the dependencies as pkg names them). A record without one of pkg's,
pkg_add's, is an installed package for pkg: `pkg list -i` shows it ("by
pkg_add"), its files are its (no other package may put them), it satisfies
a dependency, `pkg remove` takes it away with its files, and the packages
its `+REQUIRED_BY` names keep it. A name both have (MyNOS's "lua" by pkg,
pkgsrc's "lua" by pkg_add): pkg's commands are its own package's, and
pkg_add's files are "lua (pkg_add)"'s, so that neither goes over the other.
Installed for another is said once: for one of pkgsrc's, by its record's
`+INSTALLED_INFO`, which pkgin and `pkg_admin` read and change (pkg's
`auto` file is for its own kinds); a record's `+REQUIRED_BY` is kept across
an upgrade (pkg removes the old version first: a dot file beside the
records). Not written: `pkgdb.byfile.db`, pkg_add's
index of the files, which `pkg_admin rebuild` makes (step 3). Lane g: the
records of two packages, one needing the other; the mark taken away as
pkgin would, and the package kept; one of pkg_add's, listed and removed;
one of pkg_add's named as a package of pkg's, its files kept.

**Step 3, pkgin and pkg_install in MyNOX** (mynos-bn2u.3). pkgsrc's
`pkgtools/pkgin` (26.4.0) and `pkgtools/pkg_install` (20260227) build for
the x86-64, with libarchive, sqlite3 and libfetch; pkg_install keeps its
records in `/usr/local/pkgdb`, pkgin its database in `/var/db/pkgin` and its
repositories in `/usr/local/etc/pkgin/repositories.conf`. What it took:
libnbcompat's run-tests answered (`mk.conf.mynos`); pkg_install's own
libarchive and netpgp configured with `--host` (`pkgsrc.patch`: they ran what
they compiled); pkgin told `--with-pkg-install=/usr/local/sbin` (it took the
build machine's); no `REQUIRES` in cross builds (step 1). pkgin fetches
`REPOSITORY/NAME-VERSION.tgz` and reads no `FILE_NAME`: the x86-64's
archives are named so in the repository (`pkg-build-pkgsrc.sh`), the other
processors' keep `-ARCH-HASH`. pkg installs pkgin's `# DIR: /var/db/pkgin`:
`/var` is now a place for a package's folders and configurations, beside
the prefix and `/etc`.
The two tools on one registry, in MyNOX (`tryboot-pkgin.sh`): pkg installs
pkgin; pkgin installs Lua from the same repository, and `pkg list -i` shows
it ("by pkg_add"); pkg installs less, and `pkgin list` shows it; pkgin
removes less, and pkg no longer lists it; pkgin upgrades a less pkg
installed (704 to 704nb1), and pkg lists the new version and removes it
with its files; pkg removes Lua, and pkgin no longer lists it; `/usr/local`
is then as before but pkgin's own. For that, pkg at each start forgets a
pkgsrc package of its own whose record pkg_delete took away, with its files
(or writes the record of one a pkg without the registry installed, files
there), or whose record is of another version (pkg_add -U upgraded it: the
package is pkg_add's from then on), and sets the registry's folder a second
on after each change: pkgin reads the installed packages again when its time
changes, to the nanosecond, and ext2's are seconds.
**Step 4, the suite** (mynos-bn2u.4). `sec_pkgin`, lane k, where MyNOX is
built (the x86-64's tree): `tests/pkgin/fetch.py` fetches the release
pkgsrc-2.1's x86-64 archives of pkgin, Lua, less and what they need (the
published index-2.1.json says them, with their BLAKE2b: an archive kept in
`tmp/pkgsrc-cache` with that hash is not fetched again; the tree's
`third_party/ca-certificates` for TLS, the test container having none),
then `tryboot-pkgin.sh` runs in MyNOX and each of its checks is a line.
The index is kept beside the archives: when the published one does not
answer, the kept one is used, and the output says so; without it, or the
release, the section is skipped, and says why. The versions checked are
those fetched (`versions.txt`) and the later less the trial makes (one `nb`
on): a newer Lua or less in the release changes nothing. The cache is in
the x86-64 tree's `tmp`, which a build keeps (it copies only tracked
files), and the only place the suite's container sees. 176 s under KVM.

**Step 5, the scripts.** In MyNOX, where `/bin/sh` is a POSIX one
(BusyBox's: pkg looks for `/bin/busybox`), pkg runs a pkgsrc package's
`+INSTALL` and `+DEINSTALL` as pkg_add does: `sh SCRIPT NAME-VERSION STAGE`
in its folder, with `PKG_PREFIX`, `PKG_METADATA_DIR` and
`PKG_REFCOUNT_DBDIR`; PRE-INSTALL before the first of its files (once its
own are in place), POST-INSTALL after its links and modes, DEINSTALL before
its files go and POST-DEINSTALL after. As pkg_delete: an install script
that fails stops it, and what was put is taken away without running the
removal scripts; DEINSTALL failing stops a removal, nothing gone yet, but
`pkg remove -f` goes on; POST-DEINSTALL failing comes after the files went:
the removal ends, and pkg with 1. On MyNOS
itself, whose sh is not POSIX's, their `# FILE:` and `# DIR:` lines are read
instead, as before. `tryboot-pkgin.sh`: a package's four stages run in
order; one whose PRE-INSTALL fails leaves nothing, its DEINSTALL not run;
one whose DEINSTALL fails stays, and goes with -f; one whose POST-DEINSTALL
fails goes, pkg ending with 1.

## Publishing them (mynos-7wqy.47, .48)

`tools/pkg-publish.sh CLONE` with `PKGSRC=DIR` (a directory of
`tools/pkg-build-pkgsrc.sh`) publishes pkgsrc's packages to their
generation's index and to the release `pkgsrc-GENERATION` (Cesare,
2026-12-27: `pkgsrc-2.1`), each publication asked of Cesare. The archives
the release lacks are uploaded; one of the same name with other contents
stops the publication before anything is uploaded: the x86-64's are named
`NAME-VERSION.tgz` (pkgin's names), so a package built again takes a new
version (`nbN`, PKGREVISION), and an index read before still finds what it
names. `pkg_summary.gz` and `SOURCES.txt` are the published ones with these
packages' entries in place of theirs; of the packages published, the
assets the new and the previous index name stay, older ones go; pkgsrc
entries a publication does not bring stay. The two merged files go with
`--clobber`: a release's assets that cannot be listed (but for one this run
has just made), or one of the two that cannot be downloaded, stops it
before any upload. A name is one kind in an index: a pkgsrc package
published takes the place of a native one of its name, and the other way
(Cesare, 2026-12-28: pkgsrc's scummvm 2026.3.0 in place of the native
2026.4.0; who has the native one keeps it, pkg goes back to no older
version, and a later pkgsrc version replaces it at an upgrade); the other
kind's assets stay in their release. A native package over a pkgsrc one
only if asked by name (`NATIVE_OVER="scummvm"`): else it is refused before
anything is uploaded, so that a NATIVE folder does not undo a choice by
chance. `tests/pkgpublish/run.sh` checks it, gh stubbed.
The sources (binary-packages.md, choice 8): `ports/pkgsrc/sources.sh`, in
the build's container, writes `SOURCES.txt`, a section for each package:
pkgsrc's branch and the package's folder (its Makefile, distinfo, patches),
each distfile with where pkgsrc fetches it and its SHA512, MyNOS's changes
(`ports/pkgsrc` at a commit of MyNOS on GitHub: `MYNOS_COMMIT`, one pushed
before the publication). Without a package's section nothing is published.

## Audio plugins (mynos-dchy.42)

Euterpe's LV2 plugins from pkgsrc, cross-built like the rest: lv2, serd,
sord, sratom, zix, lilv 0.28.0 and zam-plugins 3.14 (15 LV2 plugins, with
fftw and libsamplerate) for x86-64. Three changes in `ports/pkgsrc`:
- DPF, zam-plugins' framework, writes its plugins' `.ttl` files at build
  time by running a program it has just built: a MyNOS program, on the
  Linux build machine. It runs there under musl's loader (`MYNOS_RUN`,
  mk.conf.mynos), with `libc.mynos.2.so` a link to musl's `libc.so` in the
  tool directory (tooldir.sh): MyNOS's libc is musl's interface, and what
  the generator calls (files, memory) is the same on both.
- zix builds glib only for its benchmarks: they are left out
  (pkgsrc.patch), and glib with them.
- zam-plugins without JACK, fftw without Fortran, lv2 without its
  documentation and GTK2 (PKG_OPTIONS).
On MyNOS x86-64 (QEMU, a test repository): `pkg install zam-plugins` puts
the bundles in `/usr/local/lib/lv2`, where Euterpe looks (mynos-dchy.40),
and a project's ZaMaximX2 insert loads from there. fftw, gdbm, libffi and
readline name `pkg_install-info` as a dependency, which pkg did not find in
the test index; the test dropped it from the entries (to look into before
a publication). Euterpe keeps its own lilv: its native package is whole
by itself, while pkgsrc's lilv would make it depend on five packages for
the same code. i386 can run the generator the same way (i686 musl's
loader); AArch64 needs qemu-user. Not published: pkgsrc packages go out on
Cesare's word.

## Categories (mynos-uu03)

Cesare, 2026-12-28: pkgsrc's packages go into the index's categories, not
all under Other. `ports/pkgsrc/categories`, the one table: a package's own
line by name (python313, lua54, git-base, sqlite3: Programming; curl:
Internet; lame, flac, mpg123: Multimedia; less, pkgin, pkg_install:
System; zlib: Libraries, though the set has it); else, if it was asked for by name (its PKGPATH in
`ports/pkgsrc/set`, which `build-set.sh` builds), its pkgsrc category's
line, which each of pkgsrc's 47 categories has; else it is there because
another needs it: Libraries, a new category, the last of index-2.1.json's
list. `tools/pkg-build-pkgsrc.sh` gives each entry its `category` and
`pkgsrc_category`, pkgsrc's own (the first part of its PKGPATH), so a
package published later gets its place by itself. In the first
publication's 57: 44 Libraries, 4 Programming, 3 System, 3 Multimedia, one
each Internet, Emulators, Games. A package to publish later (Euterpe's LV2
plugins) needs its line in `set`, or it goes to Libraries.
`tools/pkg-publish.sh` keeps Libraries in 2.1's list when a publication
brings no pkgsrc package; index.json, 1.0 and 2.0 do not get it.
`PKGSRC_INDEX_ONLY=1` makes the index alone again from PKGSRC's entries:
every archive must be in the release already with the same contents, and
nothing is uploaded or deleted.

A publication is a dry run first, in a copy of the clone: whatever stops
that stops it before anything is uploaded. And an index that would lose a
package of the previous one, by name and kind, stops it, the names said,
unless `REMOVE` names them (Cesare's word: `REMOVE="dosbox"`, mynos-sn31);
a name that changes between native and pkgsrc is not lost, a bytecode one
gone while its native one stays is. The categories' first dry run, with a
wrong PKG_SRC, would have stopped on euterpe and pdf.

pkg: `pkgsrc_category` is read (`pkg search` and the Packages window's
search find it; the window's sheet has a line "pkgsrc", and Libraries is
closed at first). An older pkg ignores the field and shows Libraries as
any category; the index alone brings the categories, with Update index,
and the rest comes with the system.

## Inside MyNOX (mynos-7wqy.51, 2026-12-29)

With gcc as a package (`ports/gcc`), pkgsrc bootstraps in MyNOX on x86-64 (5
min 17 s, four processors, KVM) and builds there what runs its own programs
while it is built: Perl 5.44 (4 min), Python 3.13, Emacs 30.2. The steps:
doc/guides/pkgsrc.md, 9. gcc stays out of pkgsrc, as the system's compiler.

- The packages are as those cross-built: same prefix, same names, same triplet
  (`x86_64-pc-linux-musl`), and pkg installs them. Both ways are kept: the
  cross build for the three processors and for what does not run itself, this
  one for the rest.
- `LD_LIBRARY_PATH` stays ignored (loader.md). A program that runs before it is
  installed finds its library by `$ORIGIN`, after `/usr/local/lib`, or has it
  inside.
- Emacs's scores: no user games, no set-gid program.

## The choice

**Decided (Cesare, 2026-12-26): pkgsrc**, the way Unix programs reach
MyNOS, with this plan, in order (mynos-7wqy, beads below):

1. pkg installs pkgsrc's packages (`/usr/local`, their file lists and
   dependencies kept), and where they are published.
2. The other architectures: i386 and AArch64, the same files with
   another compiler and machine.
3. Static only, or MyNOS's shared libraries (its loader, `ld-mynos`):
   Tcl's bundled modules, Python's. **Shared** (below).
4. Python (and Perl).
5. What is ported by hand built through pkgsrc instead: SDL with MyNOS's
   video and sound drivers (ports/sdl, sdl2), then DOSBox (and DOSBox-X)
   and ScummVM, against today's ports.

What follows was the question before the decision.

- **pkgsrc** (agent2's suggestion): its more than 20,000 packages, its fixes for
  each program already written, its own updates; the cost is MyNOS's
  platform files, a few changes to pkgsrc to keep or send upstream, and
  pkg learning its archives.
- **Recipes of our own** (the RFC's plan if this went badly): `ports/`
  as BusyBox, curl, git are now, each written and kept by us; pkgsrc
  again when MyNOX compiles by itself.
