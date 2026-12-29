# Decision: native packages (programs for one processor)

- **Issues:** mynos-6mlv (the epic), mynos-6mlv.1-.5
- **Date:** 2026-11-30
- **Status:** accepted by the owner (2026-11-30: "implementa il formato
  pacchetti così come lo hai proposto. Correggi il redirect nel client
  http"); implemented on `next`. Publishing DOSBox and ScummVM: on the
  owner's go.

## The question

`pkg` (doc/decisions/packages.md) installs packages of bytecode and
sources, which run on every processor MyNOS runs on. The ports do not:
DOSBox and ScummVM are C and C++ programs, an ELF for each processor, of
several megabytes (DOSBox 3.7 MB, ScummVM 10 MB and 2.5 MB of data), and
a browser brings services with it (Ariadne's jsd). The packages'
repository is a git repository on GitHub: every archive pushed there
stays in its history for ever.

## The choices

1. **A second index, `index-2.json`, beside `index.json`** (since
   2026-12-08 `index-1.0.json`: "Generations", below). The pkgs
   already out (MyNOS 1.0, the `v1.x` line, the cards made so far)
   refuse an index whose `"format"` is not 1: `index.json` stays as it
   is, the bytecode packages only. `index-2.json` (format 2) has the
   same entries and the native ones; the newer pkg reads it first (a 404:
   `index.json`). `tools/pkg-publish.sh` writes it again at every
   publication, so that it never lists older bytecode packages than
   `index.json`.
2. **A native package has an archive per processor**, by URL:
   `"kind": "native"`, `"archives": {"i386": {...}, "x86_64": {...},
   "aarch64": {...}}`, each `{"url", "size", "blake2b-256",
   "compression"}`. pkg takes the one of `Machine.name ()`; a package
   with none for this processor is not listed.
3. **The archives as assets of a GitHub release** of the packages'
   repository (`native`), not as files of its git tree: no history to
   carry, each file under 2 GiB, no limit on their total or on the
   downloads (GitHub's documentation). An asset's URL answers with a
   redirect to another host: **Http now follows redirects** (301, 302,
   303, 307, 308; five at most; a 303 or a POST's 301/302 becomes a GET),
   and drops the headers that carry credentials (`Authorization`,
   `Cookie`, `x-api-key`) when the host changes.
4. **Compressed: `.tar.gz`**, the tar made the same way each time (names
   sorted, owner and date 0) and gzip without name or date (`-n`), so an
   unchanged package keeps its hash: DOSBox 1.3 MB, ScummVM 5.3 MB. The
   inflater is C (`mynos-runtime/inflate.c`), and pkg calls its primitives
   by name (`Caps`), so that no published package's bytecode names them.
   **By pieces, of any size** (2026-12-27, mynos-7wqy.44): the archive
   comes to a file, `/usr/local/pkg/.part/PID.archive` (`/tmp` is memory);
   its hash is taken as it comes; then it is gunzipped as it is read
   (`pkg/archive.ml`), each file written as it comes. For an upgrade it is
   first read to its end, its paths and its CRC-32 checked, before the older
   version goes. The tar is never whole, not even on the disk: python313's is
   four times its archive, and reading that twice costs less than writing it
   on a card. A file in `.part` left by a pkg that was killed, or by a
   power cut, goes at the next `pkg install` or the next boot: a pkg that
   installs holds a lock on `.part/lock`, so another's is not taken away.
   What stops an installation midway (a full disk, Ctrl-C) takes away what
   it had put.
5. **Installed where they are.** The files in `/disk/pkg/NAME`; each
   command a script in `/disk/bin`, `#!!PROGRAM ARGS`, a new form of sh's
   (the program runs with ARGS and the command's arguments, not the
   script's path as with `#!`), so no copy of a 10 MB program. `"run"`,
   the window the Packages and Applications windows start, a path of the
   package.
6. **Configuration** (`"config"`): files of the package copied where the
   program looks (DOSBox's `/disk/.dosbox/dosbox-0.74-3.conf`), only on
   `/disk`, only if not there yet (the user's own stays), and left when
   the package is removed. A program's own data stays in the package,
   found by an argument (`scummvm --extrapath=/disk/pkg/scummvm/data`,
   in its command's `#!!` line): no stale copy after an upgrade.
   (Since there are several users: in `/etc`, or `/home/user/X`, which is X in
   the home of who installs; the others' the program makes at their first
   start. users.md, *A home is /home/NAME*; mynos-t6ra.16.)
7. **Services** (`"services"`): `PROGRAM ARGS` lines, PROGRAM in the
   package. pkg writes `/disk/pkg/services/NAME.rc` (`start` lines) and
   starts them at once; `init` reads that directory at each boot, once
   `/disk` is there, and supervises them as `init.rc`'s. A package never
   gets the io privilege: `init` takes only `start` lines of programs in
   `/disk/pkg`. (Since 2026-12-07 `init` starts them at the install too,
   and stops them, at pkg's request: package-services.md.)
8. **Their sources.** The licences (GPL) ask that a binary come with its
   sources, or where to get them: each package has `SOURCES.txt` (the
   upstream archives, their SHA-256, and MyNOS's `ports/` that build
   them); its README says what it is.

## The tools

- `tools/pkg-build-native.sh OUTDIR SPEC...` builds the archives of
  specs (`ports/dosbox/package`, `ports/scummvm/package`; the files each
  port's build leaves in `build/*-ARCH/stage`), checks that each command
  is an ELF for its processor, and writes `OUTDIR/native.json` and
  `OUTDIR/index-2.json`.
- `tools/pkg-publish.sh CLONE [NATIVE]`: NATIVE holds only the native
  packages to publish, new ones or new versions (each with all its
  processors); those already published stay as they are. Their archives
  that the release lacks are uploaded as assets (gh), once, into their
  generation's release; of those packages, the previous index's assets
  stay one generation (a cached index finds them), older ones are
  deleted, and other packages' assets are never touched; the
  generation's index gets NATIVE's packages in place of those of the
  same name. Each generation's index lists the bytecode packages of
  `index.json` that run on it (their `min_mynos` not of a newer
  generation, the primitives their bytecode names all in
  `tools/primitives-GENERATION.txt` when there is one); for one that
  does not, it keeps its own entry, an older version, whose archive stays
  (mynos-g9m1, 2026-12-11: ariadne 0.11, linked with 2.0.1's primitives,
  had replaced 0.10 in `index-1.0.json` and 0.10's archive was deleted;
  a publication of msx had deleted ariadne's and qemacs's old assets).
  `DRY_RUN=1` publishes into a copy of the clone, gh only asked, and
  prints what each index and the release would get; `tests/pkgpublish/run.sh`
  checks these rules on a made-up repository, gh stubbed.
- `tools/build-all.sh` builds a native package of the tests,
  `tests/pkgnative` (a program, its configuration, its service), into
  `tmp/packages`, its URL through two redirects of `tools/net-peer.py
  files` (as GitHub's assets answer); the suites install it on the three
  processors (lane g). It is never published: `pkg-publish.sh` takes the
  native packages from NATIVE only.

## A port's version and its revision (mynos-pjz1)

A port keeps the version it was ported from, as its authors number it
(QEmacs 6.5.2, JOE 4.8, DOSBox 0.74-3: that "-3" is DOSBox's own). What
MyNOS changes in it (Zeta's mode in QEmacs, a patch, a fix to the build)
is its *revision*: the spec's `REVISION=1`, `2`... (none: 0), the
index's and `package.json`'s `"revision"`. pkg shows it after the
version, never in it ("qemacs 6.5.2, MyNOS revision 1": `pkg info`, the
Packages window, which also offers a later revision of the version
installed). It upgrades to it as to any rebuild of the same version
(another archive: its hash). Decided by the owner, 2026-12-10, after
qemacs had been published as 6.5.2-1 (and joe as 4.8-1).

## A bytecode package's native build (the emulators on the Pis)

An OCaml package can have, besides its bytecode for every processor, a
native build for some (MSX and ZX Spectrum for the Pis: what
`pkg optimize` compiles on a Pi with the toolchain on its card, done once
on the host, 2026-11-30):

- `tools/pkg-build-ocaml-native.sh OUTDIR NAME...`, in the dev-aarch64
  container (its cross ocamlopt, `tools/ocamlopt-mynos.sh`), takes the
  package's archive in `tmp/packages`, compiles the sources it carries,
  and makes a native package of the same name and version: the same
  data, documentation and sources, `bin/PROGRAM` instead of the bytecode.
  The program finds its files as before (beside it, else in
  `/disk/pkg/NAME`).
- On a processor that has it, the native entry takes the place of the
  bytecode one of the same name (Pkgdb); the others keep the bytecode.
- **A package published: its native builds of the same version** (the
  owner's, 2026-12-28, mynos-i21l). zxspectrum, msx and camlboy had
  their bytecode published six times over without their aarch64 builds:
  a Pi was given zxspectrum 1.8 when 1.14 was out. `tools/pkg-publish.sh`
  makes every index first and, before uploading anything, refuses a
  publication in which a package it publishes (an entry changed, or
  NATIVE's) has a native entry of another version than its bytecode one
  (older or newer): the native builds go with it, as NATIVE. Other
  packages' such entries, from before, are only said. A clone of the
  packages' repository changed by hand (entries swapped into
  index-2.1.json) is checked the same way before it is pushed:
  `tools/pkg-index-check.sh CLONE` (both run `tools/pkg-index-check.py`). And should one reach an index all the same, pkg
  never takes a native entry older than the bytecode one (Pkgdb.entries):
  the newer bytecode is installed.
- Commands that tell themselves apart by their script's name (`zx128`,
  `msx2`) are `#!` scripts (`"script": true`, a spec's
  `SCRIPT_COMMANDS`): the program gets the script's path as the
  bytecode did, in the same place of its arguments.

## Generations: which MyNOS a native package runs on (mynos-dlno)

The owner, 2026-12-08, before the branch `regions` is merged: a native
package is to have a minimum MyNOS version, so that a new one cannot be
installed on an old system it does not run on; and, if possible, the old
native packages are kept for the old version, MyNOS 1.0 seeing those valid
for it and 2.0 its own.

`regions` (address-space-regions.md) breaks native programs both ways: a
program built before it makes Linux's `mmap`, which the new kernel does not
answer; one built after it makes native call 43, which the old kernel does
not have. A minimum alone would let a 2.0 install 1.0's packages. And the
pkgs already out read `index-2.json` and check no version: a package for 2.0
must never be in it.

1. **The system has a native generation**: the first MyNOS whose native
   programs run on it (`generation` in `pkg/pkgdb.ml`, the one place it is
   written; the tools read it from there, `tools/pkg-generation.sh`). 1.0
   until `regions`, 2.0 with it. It changes in the commit that breaks the
   programs built before, not at each release: 2.1 is of generation 2.0 if it
   runs 2.0's programs. It is not taken from the git tag, so a build of 2.0
   before its tag is of generation 2.0 already. (For a few hours on
   2026-12-08 this version was 1.1.0, its generation 1.1: renamed, Cesare's
   and the owner's choice.)
2. **Each generation has its index and its release**: 1.0's are
   `index-1.0.json` and `native`; 2.0's are `index-2.0.json` and
   `native-2.0`. `index-2.json`, the name 1.0's list had before there were
   generations (a format's number, read as a version: the owner, 2026-12-08),
   is deleted: the few systems built before dbdc045c that ask for it find
   `index.json`. pkg reads its own generation's, else `index.json`
   (bytecode), never another's. Publishing for one leaves the others' native
   packages as they are; their bytecode packages are `index.json`'s, the same
   for all. A package for 1.0 can still be published, from a tree of that
   generation (dbdc045c, the last one).
3. **A package says both**: `"generation"`, and `"min_mynos"`, the oldest
   MyNOS it runs on (a spec's `MIN_MYNOS`; without it, the generation's
   first). pkg refuses a native package of another generation, and any
   package whose minimum is newer than the system, before it downloads or
   removes anything, the packages it needs neither. `"min_mynos"` may be a
   bytecode package's too; the pkgs before dbdc045c do not know it.
4. **A system upgraded under its packages**: the copy of the index on
   `/disk` is another generation's, so pkg reads its own. `pkg list -i` and
   the Packages window say which installed packages do not run any more;
   `pkg upgrade` installs the same version built for this generation. The
   programs `pkg optimize` made go back to their bytecode, and are compiled
   again if the compiler on the disk runs. A native package the index does not
   have for this generation stays, said.
5. **A program left from an older build is not published as a new one**:
   from 2.0 on, libmynos puts a text in every native program (`MyNOS native
   generation 2.0`), and `tools/pkg-build-native.sh` refuses a program
   without its generation's.

6. **A new kernel call is not a new generation** (mynos-8v7f): a program
   built now must still start on the older kernels of its generation. So
   libmynos, where it makes a call that not all of them have, takes the
   refusal (`MYNOS_ERR_INVALID`) for "not here" and does what it did before
   the call; what only the call can give fails when a program asks for it,
   not at its start. (`sigaltstack` did not: native call 51, 2026-12-23,
   and every native OCaml program ended at once on the kernels before it.)

What it does not do: keep an older version of a *bytecode* package for the
older systems (`index.json` has one version of each).

## What it will not do

- Signatures: none yet, as for the bytecode packages (HTTPS from GitHub,
  and the index's BLAKE2b).
- Packages that install drivers: a package's service is a plain process.
- `pkg optimize` of a native package: it is native already.

## Where it stands

Implemented on `next` (2026-11-30): Http's redirects, Gzip, pkg and
Pkgdb (format 2), init's services, sh's `#!!`, the tools. Checked: the
suites' lane g on the three processors (pkghello: through two redirects,
gzip, its command, configuration and service); init starting a package's
service at boot, and refusing a `driver` line (by hand, i386); DOSBox and
ScummVM installed from their native packages (x86-64, by hand: DOSBox's
C: is `/disk/dos`, ScummVM runs Lure of the Temptress with its engine's
data found through `--extrapath`). Their publication waits for the
owner's go.

## A system's level (2026-12-26, mynos-5kxj)

A generation is of the native programs. Bytecode may stop starting on an older system
of the same generation, when it names a primitive that system has not: nettools 1.22,
which knows the users, on a 2.1 of before them. The version does not tell the two apart
(2.0.1 and a number of commits, below 2.1). So a system also says its level,
`Pkgdb.level`, raised when bytecode built there no longer starts on the level before,
or when a native package cannot do without what is new there; the package's `MIN_MYNOS`
is that. The `pkg` of a system without it compares, say, 2.1.1 with its own 2.1, refuses
the package, and keeps the one it has. A `MIN_MYNOS` of "2.0.1+N", a number of commits,
stops no system of generation 2.1: that is later than any 2.0.1 (found when gcc was
published, 2026-12-29).

- 2.1.1: the users (nettools 1.22).
- 2.1.2 (2026-12-29): what gcc, make and Perl need: `ppoll`'s and `pselect`'s masks
  (`make -j`), an empty path an error, packages' commands from any program, `dirfd`
  (`perl -i`), a library loaded beside other threads.

A pkgsrc package has a `min_mynos` too, where it needs one: `ports/pkgsrc/levels`
(Perl: 2.1.2). pkg reads it; pkgin does not.

## The room, said before (mynos-k760, 2026-12-28)

`pkg install python313` on a disk of 256 MB stopped at the twelfth of its sixteen
packages, after minutes: *No space left on device*. Now the index says of each archive, beside
`size`, two numbers in KB (`tools/pkg-room.sh`):

- `installed`: its files, each in whole sectors of 512 bytes;
- `links`: what its links would take as copies of the files they lead to, which is what pkg makes
  of them on FAT. openssl: 32 MB of files, 94 of links; measured on a FAT disk, 127 in all.

pkg adds up what is to be installed, the last archive (there until its files are) and, on FAT, the
links; takes away the older versions that go; and refuses before the first download if the disk
has less. The sum is never more than what they do take, so nothing that fits is refused: on a disk of
larger blocks it is less (db4's 4600 files, blocks of 4 KB: 83 said, 110 taken), and what does not
fit by so little is still found midway, as before. An archive without the two numbers counts
for nine tenths of its size: pkg refuses if not even that fits, and otherwise says how
much there is to download and nothing of the room.

For what is published already, `tools/pkg-room-index.py INDEX DIR...` puts the numbers in the
index from the archives themselves, none uploaded again. python313 with its sixteen: 83 MB to
download, 300 on the disk, 433 on FAT.

Left to decide: what stays installed when one of the packages needed fails (today, those put in
before it), and manual pages that are links, on FAT (a line `.so` in place of a copy).
