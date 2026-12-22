# Decision: a dynamic loader, outside the kernel

- **Issues:** mynos-otuj.4 (posix.md, phase 3), mynos-otuj
- **Date:** 2026-12-22
- **Status:** proposed, nothing written; the owner decides

## The question

Every native program carries its own musl and libmynos. A fix in either
reaches a program only when it is built again, and there are no plugins
(`dlopen`). posix.md's phase 3 is musl's dynamic loader on MyNOS, its
libraries mapped through pagerd, so that their code is in memory once.

The plan had the kernel do what Linux's does: read `PT_INTERP`, load the
interpreter beside the program, load position-independent programs, on
three architectures. Read again, there is a way that asks less of it.

## Proposed

### 1. The program that starts a dynamic program is a program

`/lib/ld-mynos`, small, static, loaded by the kernel as any other:

1. libmynos's `mynos_spawn` reads the program anyway. If it has a
   `PT_INTERP`, it starts `ld-mynos PROGRAM ARGUMENTS...` instead.
2. `ld-mynos` maps the program's segments and those of `libc.mynos.2.so`
   (musl's loader is its libc) with `mmap`, through pagerd: one copy in
   memory for all.
3. It corrects the auxiliary vector on its own stack (`AT_PHDR`, `AT_PHNUM`,
   `AT_ENTRY`, `AT_BASE`) and jumps to the library's start, which finds what
   Linux's kernel would have left it, and loads the rest.

The kernel does not learn of dynamic programs: no `PT_INTERP`, no second
image, nothing on the three architectures' `space.c`. It is how `sh` starts
an OCaml program with `ocamlrun`, and how a `#!` line works.

What it costs: `ld-mynos`'s own pages in each process (some tens of KB), and
its few requests to pagerd at each start. To be measured first.

### 2. Dynamic programs are position-independent

`ld-mynos` is at 0x40000000, where the kernel wants a program: the program
goes elsewhere, so it is a PIE. Nothing is lost: they are all to be built.

### 3. What the kernel does need

The pager puts a region where it finds room. A library's segments lie at
fixed distances: the pager's `region` must take an address, in a range the
process has reserved, and a protection with execution. Some 20 lines, in one
file, the same for the three architectures.

### 4. A library in use can be replaced

fatfs refuses to remove a file that is open, or to put another in its place.
With libraries in use all the time, no package with one could be upgraded.
Three ways:

- **a. fatfs lets go of the name and keeps the file** until who has it open
  closes it, as tmpfs does, and as Unix. Programs running go on with the old
  library, new ones get the new. If the machine stops meanwhile, clusters
  are lost until `fsck`. *(proposed)*
- b. pagerd reads a library whole when it is first mapped, and closes it: no
  change to fatfs, more memory, and only for libraries.
- c. Each version of a library has its own name: the upgrade never replaces,
  somebody must remove the old ones.

### 5. Who stays static

`init`, `mountd`, `pagerd`, the file services, the disks' drivers and
`ld-mynos`: a dynamic program needs them to start. The packages already
published are static and stay as they are; each may move when it is built
again, one at a time.

### 6. Names

`libc.mynos.2.so` for the native generation 2: within a generation what it
offers only grows. A program built for a later one says so when it starts.

## If pagerd stops

No dynamic program starts, and those that run stop at the first page they
have not touched. init starts pagerd again, but its regions are gone. So
`sh`, and what is needed to put a system right, are not dynamic either
(`sh` is OCaml's, on a static `ocamlrun`).

## In what order

1. The measure: `ld-mynos` by hand on a small program, on the three
   architectures; what a start costs beside a static one's.
2. The shared libc in the build (posix.md, 5, tried on x86-64 already).
3. `dlopen`, tests, one package moved as a trial.
