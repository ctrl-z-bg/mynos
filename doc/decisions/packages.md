# Decision: packages (`pkg`)

- **Issues:** mynos-vcd
- **Date:** 2026-11-20
- **Status:** accepted (2026-11-20), implemented the same day. Native
  packages (programs for one processor, by URL, compressed, with
  services): doc/decisions/binary-packages.md (2026-11-30).

## What was asked

A way to distribute new demos and programs as they are written, without
putting each on the RAM disk: "niente di ambizioso", an index with
versions and packages as archives, on GitHub.

## Choices

1. **A separate repository**, `ctrl-z-bg/mynos-packages`, public, holding
   only what `pkg` downloads: `index.json` and `packages/NAME-VERSION-HASH.tar`
   (since 2026-11-22: HASH, the start of its BLAKE2b-256, so that a
   cached index and a new archive never meet under one name;
   `tools/pkg-publish.sh` keeps the previous indexes' archives, and those
   a generation's index still names: mynos-g9m1).
   Binary archives in the main repository would weigh on every clone
   forever. The packages are *described* in the main repository
   (`packages/NAME/spec`), next to the code they are built from, and
   built by `tools/pkg-build.sh`.
2. **Served as plain files** from `raw.githubusercontent.com`: `Http`
   does not follow redirects, and GitHub's release assets are redirects.
   HTTPS gives the origin; the index's BLAKE2b-256 hash and size check
   each archive. No signatures for now.
3. **Hybrid packages**: the program as bytecode *and* its sources.
   A bytecode program depends on the runtime's format (OCaml's magic
   number), on the primitives it calls (resolved by name: adding some
   breaks nothing, removing one does) and on the copy of `mynos.cma`
   linked into it (whose protocols are versioned by name, `display/1`).
   `pkg` installs the bytecode when its magic number is `/bin/ocamlc.byte`'s
   and every primitive of its `PRIM` section is in `/lib/ocaml/primitives`;
   otherwise, or with `-s`, it compiles the sources with the `ocamlc`
   of the RAM disk. A package thus outlives a change of the runtime, and
   its installation shows what the system can do.
4. **Archives in ustar, not compressed.** A tar reader is a few dozen lines
   of OCaml; gzip would need an inflater. The archives are made the same
   way each time (sorted names, owner and date 0), so an unchanged
   package keeps its hash. Compression can come later, as a new
   `"format"` of the index.
5. **Installed on `/disk`**: the files in `/disk/pkg/NAME`, the program
   in `/disk/bin`, which is first on `sh`'s `PATH`. The index is cached
   in `/disk/pkg/index.json`; `pkg update` reads it again.
6. **The libraries are named** in the spec (`graphics`, `unix`, `threads`,
   `str`, `num`), not guessed from the sources as `compile` does: the
   build on the host and the one inside MyNOS must be the same.
7. **Compiled in the sources' directory**: 2048-ml has a module `Gui`,
   as `mynos.cma` does; `ocamlc` finds an interface in the current
   directory before the `-I` directories.

8. **A window for the graphical session** (`packages.byte`, in the
   MyNOS menu): it reads the index and the installed packages itself
   (module `Pkgdb`, shared with `pkg`) and runs `pkg` as a process for
   every change, its output in a file of `/tmp` that it shows as it
   grows. One implementation of installing, and a window that keeps
   answering while a package downloads or compiles. The repository can
   also be named in `/disk/pkg/url`, since a program started from the
   menu has no shell to set `MYNOS_PKG_URL` in.

9. **Grown with the applications** (2026-11-21, mynos-vws): a package
   may name the packages it **needs** (`depends`, in the index and in
   `package.json`: installed first, in the index's version), may have no
   program (**data**, as a game's story file), and may be **several
   commands** of one program: `pkg` writes each command in `/disk/bin` as
   a script of one line, `#!/disk/bin/PROGRAM.byte`, which `sh` runs
   (each program carries OCaml's library: ten programs would weigh ten
   times). `run` names the window the Packages window starts (none for
   commands of the terminal); `doc`, a file of the package, its
   documentation. `pkg search` and `pkg upgrade`. The index keeps
   `"format": 1`: the new fields are optional, and an older `pkg`
   ignores them. Needs of one processor only (2026-12-27,
   mynos-dchy.34): `"machine_depends": {"i386": [...]}` beside
   `depends` (a spec's `DEPENDS_i386`, `_x86_64`, `_aarch64`), added to
   them on that machine. Euterpe's bytecode needs `euterpe-hosts` on the
   i386, where it is compiled on install and carries no plugin hosts; on
   x86_64 and aarch64 its native package has them. An older `pkg` reads
   `depends` alone: there the hosts are installed by name.

10. **Tools for the agent** (2026-11-21): a package may hold `tool.json`,
    a tool for MyNOS's agent: its name, description and parameters, and
    a command whose words take the arguments (`{title}`), run as a line
    of `sh` with each word quoted. The agent reads the installed ones
    when its session starts; a tool marked `safe` (it changes nothing)
    runs without asking. `wiki` gives `wikipedia`, `calc` gives
    `calculate`. No new protocol: a tool is a command.

## Rejected

- *Packages in the main repository*: the history would keep every
  binary.
- *Bytecode only*: every change of the runtime or of OCaml would break
  the packages already published.
- *Sources only*: a large program would take long to install in QEMU,
  and a package would need the compiler to be installed at all.
- *Commands as copies of one program*: 3.4 MB on the disk for `utils`.
- *A version range of MyNOS in the index*: the version changes at every
  commit; what decides is the bytecode's format and primitives, checked
  on the program itself.

## The first packages

`2048` (2048-ml, `third_party/2048-ml`, BSD; it left the RAM disk) and
`windtree` (the agent's tree in the wind, the manual's example of 20.6,
GPL; first called `tree`, renamed the same day: `tree` is Unix's
command for directory trees).

## Native code, on the machine (2026-11-28)

The owner asked to "optimize" an installed package, without binaries in
the packages for now: `pkg optimize NAME` compiles its programs from the
sources every package already carries (`src/`, the order in
package.json) with MyNOS's own native compiler, `/disk/ocaml/bin/ocamlopt`
(on a Raspberry Pi's card by default since 2026-11-29, `TOOLCHAIN=0`
leaves it out:
doc/decisions/ocaml-native.md). Agreed with the applications' session:
- **Names.** `/disk/bin/PROG.opt` beside `PROG.byte` (OCaml's
  convention): `PROG` may be a command's script (msx's). sh looks for
  `NAME`, `NAME.opt`, `NAME.byte`; the commands' scripts become
  `#!/disk/bin/PROG.opt`. A program has the same arguments and directory
  as its bytecode had (`argv` [PROG.opt; SCRIPT; args], `/disk/bin`).
- **The format** does not change: the installed file gets a fourth line,
  `native`, which an older pkg ignores. `-u` (`--undo`) goes back.
- **Upgrades** compile a native package again; if that fails its
  bytecode runs, and pkg says so.
- **Libraries**: unix, threads, str, num and graphics, as `.cmxa`; Mynos
  always. A program that starts itself again through ocamlrun (bench)
  checks `Sys.backend_type`.
- The Packages window: Optimize, or Bytecode to go back; Run starts the
  `.opt` when there is one (`Gui.spawn` runs an ELF itself).

## Categories (2026-12-04, mynos-944j)

Asked: categories for the packages, at least one for productivity,
which had no package then. Chosen:

- **One category per package**, from a declared list,
  `packages/categories` (name and title, in the order shown):
  productivity, internet, multimedia, games, emulators, programming,
  system, documentation, demos. The list is declared rather than taken
  from the packages, so that a category can be there before its first
  package (productivity, at first, only for calc).
- **In the index only**: a spec's `CATEGORY` becomes the entry's
  `"category"`, and the list the index's `"categories"`, before its
  `"packages"`. Never in `package.json`: the archive would change, its
  hash with it, and `pkg upgrade` would install every package again.
  The formats stay 1 and 2: the pkgs already out (MyNOS 1.0's on
  `v1.x`, and the newer) read the fields they know by name and pass the
  others by. A new category needs no new MyNOS, only the index
  published again; a package whose category the list lacks shows it
  titled after its name; one without a category is in Other.
- `tools/pkg-build.sh` and `pkg-build-native.sh` refuse a spec without
  a category of the list; `tools/pkg-publish.sh` gives a native package
  kept from the previous `index-2.json` its spec's category.
- `pkg categories` lists them, with their packages (an empty one too);
  `pkg list -c CATEGORY`, one category's (its name or title, in any
  case); `pkg info` says it; `pkg search` matches it. `pkg list` is as
  it was (tests and the manual quote it).
- The Packages window: the list under the categories' headings, each
  closed or opened by a click, an empty one greyed ("none yet"); the
  category beside the package's name and version. The Applications
  window: the installed applications under their categories' titles
  (those that have some), from the copy of the index on `/disk`.
- Rejected: **tags** (several per package): a list under headings, and a
  filter for `pkg`, want one place for each package; **a fixed list in
  Pkgdb**: a new category would have waited for a new MyNOS.
