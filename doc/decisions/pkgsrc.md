# pkgsrc for MyNOX: the trial

Status: trial done by agent2 on 2026-12-26, on Cesare's word ("vai con la
prova pkgsrc"); **the choice is Cesare's**. mynos-7wqy.7. The files MyNOS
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

## What had to change, and where

**In MyNOS: nothing.** In MyNOS's files for pkgsrc (`ports/pkgsrc`):

1. **The platform, `mk/platform/MyNOS.mk`.** pkgsrc sees an operating
   system called MyNOS (`OPSYS=MyNOS`, as MyNOX's `uname -s`); configure
   scripts see `x86_64-pc-linux-musl` (`config.sub` does not know
   `mynos`: as `systems/mynox/config.site`). Static programs only:
   `_OPSYS_SHLIB_TYPE=none`, what pkgsrc already does for FreeMiNT (the
   PLISTs' shared libraries become comments), `--disable-shared` for
   libtool's packages, no rpath, no SSP, RELRO or FORTIFY.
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

**In pkgsrc itself: five small changes** (`ports/pkgsrc/pkgsrc.patch`),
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
   `lib*.so`.
4. `devel/editline/builtin.mk`: readline's names mapped to editline lost
   ncurses when no termcap is the system's (an empty library name).
5. `www/curl/Makefile`: OpenSSL looked for in the cross root, not on the
   build machine.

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

## What was not tried

The i386 and AArch64 (the same files, another `CROSS_MACHINE_ARCH` and
`tooldir.sh`'s compiler: musl-cross-make's are in the container);
MyNOS proper instead of MyNOX (git's scripts need a POSIX `/bin/sh`;
MyNOS's sh is not); C++ programs; Perl or Python as MyNOS's packages;
pkg's side (above).

## The choice

- **pkgsrc** (agent2's suggestion): its more than 20,000 packages, its fixes for
  each program already written, its own updates; the cost is MyNOS's
  platform files, a few changes to pkgsrc to keep or send upstream, and
  pkg learning its archives.
- **Recipes of our own** (the RFC's plan if this went badly): `ports/`
  as BusyBox, curl, git are now, each written and kept by us; pkgsrc
  again when MyNOX compiles by itself.
