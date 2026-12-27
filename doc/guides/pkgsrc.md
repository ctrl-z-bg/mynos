# Building a program for MyNOS with pkgsrc

**What you get:** a program of pkgsrc's collection (more than 20,000:
NetBSD's, used by many systems) built for MyNOS x86-64 as a pkgsrc
package (`.tgz`), and tried in MyNOX. zlib, Lua, less, git (with https),
Emacs, tmux, SQLite and Tcl have been built this way.

**What you need:**

- a Linux machine with podman and about 10 GB free, and the network
  (pkgsrc fetches each program's sources);
- MyNOS's tree built for x86-64, MyNOX included (`tools/build-x86_64.sh`,
  `tools/build-mynox.sh`), on `next` of 2026-12-26 or later;
- the containers `dosbox` (musl's cross compilers, C and C++) and `test`
  (QEMU, for MyNOX): `tools/containers/build-image.sh dosbox`, and the
  same for `test`, once.

**How long:** about half an hour the first time (pkgsrc's bootstrap, the
tools it builds for this machine), then minutes for most programs; git
with its libraries took 23 minutes, built one package at a time.

**What it is not yet:** `pkg` does not install pkgsrc's packages, and
only x86-64 has been tried. Why pkgsrc, what was tried and what is left
to decide: `doc/decisions/pkgsrc.md`. MyNOS's files for pkgsrc, one by
one: `ports/pkgsrc/README.md`.

## 1. pkgsrc's folder

Any folder, outside MyNOS's tree (the containers see it as `/t`):

```
$ mkdir ~/pkgsrc-mynos && cd ~/pkgsrc-mynos
$ curl -O https://cdn.netbsd.org/pub/pkgsrc/pkgsrc-2026Q3/pkgsrc.tar.xz
$ tar -xJf pkgsrc.tar.xz
$ M=~/mynos                        # MyNOS's tree
$ cp -r $M/ports/pkgsrc/mk pkgsrc/
$ cp $M/ports/pkgsrc/*.sh $M/ports/pkgsrc/*.awk $M/ports/pkgsrc/mk.conf.mynos .
$ (cd pkgsrc && patch -p1 < $M/ports/pkgsrc/pkgsrc.patch)
```

`pkgsrc.patch` is five small changes to pkgsrc's own files: pkgsrc, as
it is, cross-builds well only for NetBSD.

## 2. The container

One that stays up, with pkgsrc's folder and MyNOS's tree (the compilers
take libmynos and its headers from `build/x86_64/tree`):

```
$ podman run -d --name pkgsrc -v ~/pkgsrc-mynos:/t -v $M:/mynos:ro -w /t \
    mynos-dosbox sleep infinity
$ podman exec -it pkgsrc bash
```

Every later command runs in it.

## 3. The bootstrap

pkgsrc's own tools for this machine (`bmake`, `pkg_add`...) in `/t/pkg`,
MyNOS's settings appended to its `mk.conf`, then the compilers for MyNOS
(`/t/tooldir`) and the cross root:

```
# cd /t/pkgsrc/bootstrap
# ./bootstrap --unprivileged --prefix /t/pkg --workdir /t/bootwork --make-jobs 16
# cd /t; { echo; cat mk.conf.mynos; } >> pkg/etc/mk.conf
# sh tooldir.sh /t/tooldir /t/cross-destdir
# export PATH=/t/pkg/bin:/t/pkg/sbin:$PATH TAR_OPTIONS=--no-same-owner
```

(`TAR_OPTIONS`: a rootless container cannot give files their owners.
`full.sh` does this section and builds zlib, Lua, less and git, timed.)

## 4. A package

```
# cd /t/pkgsrc/misc/less
# bmake package
```

pkgsrc builds what the program needs first: tools for this machine
(packages in `/t/pkgsrc/packages/All`), libraries for MyNOS (installed
in `/t/cross-destdir/usr/local`). The program's package:
`/t/pkgsrc/packages.MyNOS-2.0-x86_64/All/less-704.tgz`. Programs are
dynamic, on shared libraries (`/usr/local/lib`, started by MyNOS's loader:
the default, Cesare's choice, mynos-7wqy.39), and go in `/usr/local`;
`MYNOS_SHARED=no` in `mk.conf` builds them static.

## 5. Trying it in MyNOX

A package is a tar archive: its files, plus pkgsrc's own (`+CONTENTS`,
`+COMMENT`...). Unpacked in the folder `local` of a MyNOX disk they are
in `/usr/local`. Not your own disk: a new one, ext2 (packages have
links), with a MyNOS disk's files (the test disk's) and the package's.
In MyNOS's tree (`tmp` is not committed):

```
$ cd $M; mkdir -p tmp/try/local
$ cp ~/pkgsrc-mynos/pkgsrc/packages.MyNOS-2.0-x86_64/All/less-704.tgz tmp/
$ tools/in-container.sh dev sh -c 'mcopy -s -n -i tests/fat/fat16.img ::/* tmp/try/;
    tar -xzf tmp/less-704.tgz -C tmp/try/local --exclude="+*";
    tools/ext2-disk.py make tmp/try.img 256 tmp/try'
$ DISK=$M/tmp/try.img tools/run-mynox.sh
```

A program that uses the terminal (less, Emacs) needs the terminal
descriptions too: the package `ncurses`, unpacked the same way.

`trydisk.sh` and `tryboot.sh` do this for the trial's packages and type
the checks at MyNOX's console (the `test` container, `/mynos` the
x86-64 tree, `-e ARCH=x86_64`).

## 6. A package that does not build

The log is in the package's folder, `work.MyNOS-2.0-x86_64/.work.log`,
and in the output of `bmake`. What was met, and what did it:

| What it says | Why | What to do |
|---|---|---|
| `TOOL:run not supported in cross` | the package runs `TOOL` in MyNOS once installed (sh, install-info) and pkgsrc cannot check that it is there | if MyNOX has it, add it to `_OPSYS_CROSS_RUN_TOOLS` in `mk/platform/MyNOS.mk`; or turn off the option that wants it (`PKG_OPTIONS.curl=-idn`) |
| `cannot run test program while cross compiling` | configure wants to run a test | give configure the answer: `CONFIGURE_ENV+= ac_cv_...=yes` |
| a library's functions missing at the link (`-lcurl`) | static libraries do not bring the ones they need | name them: git's `CURL_LDFLAGS` in `mk.conf.mynos` |
| `multiple definition of` getopt and the like | the same function in two static libraries | `LDFLAGS+= -Wl,--allow-multiple-definition` for that package |
| shared libraries built, or asked for | MyNOS has none | GNU configure is told `--disable-shared` (MyNOS.mk); others have their own switch (OpenSSL's `no-shared no-module`) |
| a library's functions missing although it is named (`xcb_*` from libX11, `Xmu*` from libXaw), or configure finding no X | a static library needs others, which a shared one would bring, and the order counts | name them all, as a group: Emacs's `LIBS` and `LIBS_SYSTEM` in `mk.conf.mynos` |
| `files in ... but not in the PLIST: lib/libfoo.a` | a CMake package with only its shared library listed | `MyNOS.mk` makes `lib/libfoo.so` into `.a`; a switch of its own (libjpeg-turbo's `ENABLE_SHARED`) |
| `missing required library` at `pkg_add` | a name listed twice in the PLIST | look at the package's `+BUILD_INFO`, `REQUIRES=` |
| a dependency you do not want (glib2, Python for MyNOS) | an option, or the package's Makefile | turn off the option; or a change in `pkgsrc.patch` for MyNOS alone (emacs30's) |
| `cannot find -lmynos` | MyNOS's tree is not at `/mynos`, or not built | section 2 |
| `Segmentation fault` while it builds | the build runs a program it has just made, MyNOS's | section 7 |

The settings of one package go in `mk.conf.mynos`, in a block of its
own (`.if ${PKGPATH} == devel/git-base`); a change to pkgsrc's files in
`pkgsrc.patch`; MyNOS's, in `mk/platform/MyNOS.mk`. All three are in
MyNOS's tree, `ports/pkgsrc`.

A program that builds but fails in MyNOX: a line like `Linux syscall 72
not implemented` at the console names a call libmynos does not have; a
call that fails is often libmynos's too (Emacs found three). Open a bead
with the program, the call and what it was doing.

## 7. A package that runs what it builds: Emacs

Emacs's build runs its own programs: `make-docfile`, then `temacs`, to
load its Lisp and save it in a dump (`emacs.pdmp`) that `emacs` loads
when it starts. Built for MyNOS, they do not run in the container. So:
this machine's Emacs, from the same source, does that part of the build;
MyNOS's `temacs` becomes the package's `emacs`; and the dump is made in
MyNOX, where it runs:

```
# bash /t/emacs.sh stage                                (in the dosbox container)
$ podman run --rm -e ARCH=x86_64 -v ~/pkgsrc-mynos:/t \
    -v $M/build/x86_64/tree:/mynos -w /mynos mynos-test sh /t/emacs-dump.sh
# bash /t/emacs.sh package editors/emacs30-nox11 /t/emacs-target/emacs.pdmp
```

The package: `emacs30-nox11-30.2nb1.tgz`, 58 MB. With X (Athena):
`editors/emacs30` given to the three commands (`emacs.sh stage
editors/emacs30`, `emacs-dump.sh editors/emacs30`, `emacs.sh package
editors/emacs30 ...`); the first time, pkgsrc builds the X libraries
before (about ten minutes). In MyNOX's `startx`, in the xterm:
`emacs -geometry 80x24+260+140 &` (twm places a window without a
position by the mouse). The same three steps
for another program of this kind: what its build runs, done by this
machine's build of it; what it makes for MyNOS to read (a dump, a
table), made in MyNOX.

## 8. Another processor: i386, AArch64

The container has musl-cross-make's compilers for the three. The build
machine's tools (`/t/pkg`) serve them all; MyNOS's side has its own tool
folder, cross root and packages for each (`/t/tooldir-ARCH`,
`/t/cross-destdir-ARCH`, `packages.MyNOS-2.0-ARCH`). `arch.sh` makes the
tool folder (`tooldir.sh` with `MYNOS_ARCH`), writes the settings (shared,
or static with `SHARED=no`) and builds:

```
# bash /mynos/ports/pkgsrc/arch.sh i386 lang/lua54
# bash /mynos/ports/pkgsrc/arch.sh aarch64 lang/lua54
```

which is `bmake CROSS_MACHINE_ARCH=ARCH package` in each package's folder.
MyNOX is x86-64 only: a program for the others is tried on MyNOS
itself, copied to its disk (`tryboot-arch.sh`: Lua on the FAT32 test disk,
`-e ARCH=i386` with `/mynos` the sources' tree, `-e ARCH=aarch64` with
`build/aarch64/tree`).

## How to check

In MyNOX, with the package and `ncurses` unpacked in `local`:

```
~ # emacs --batch --eval '(princ (format "%d\n" (* 6 7)))'
42
~ # emacs -nw /home/user/note.txt
```

Type, `C-x C-s` saves, `C-x C-c` ends. `tryboot-emacs.sh` does it at
the console and checks the file.
