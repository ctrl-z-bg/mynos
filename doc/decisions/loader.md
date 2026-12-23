# Decision: a dynamic loader, outside the kernel

- **Issues:** mynos-otuj.4 (posix.md, phase 3), mynos-otuj; mynos-ga6n (who
  a process is: open, not decided here)
- **Date:** 2026-12-22
- **Status:** accepted by the owner on 2026-12-22 (the loader outside the
  kernel, 1 to 3; a file in use replaced in fatfs, 4a); written on branch `posix`,
  into `next` on 2026-12-23 by the owner's decision ("As implemented", at
  the end); no program of the system uses it yet

## The question

Every native program carries its own musl and libmynos. A fix in either
reaches a program only when it is built again, and there are no plugins
(`dlopen`). posix.md's phase 3 is musl's dynamic loader on MyNOS, its
libraries mapped through pagerd, so that their code is in memory once.

The plan had the kernel do what Linux's does: read `PT_INTERP`, load the
interpreter beside the program, load position-independent programs, on
three architectures. Read again, there is a way that asks less of it.

## Choices

### 1. The program that starts a dynamic program is a program

`/lib/ld-mynos`, small, static, loaded by the kernel as any other:

1. libmynos's `mynos_spawn` reads the program anyway. If it has a
   `PT_INTERP`, it gives the kernel `ld-mynos`'s image instead, with the
   program's own arguments as they are; which file to load goes in a
   variable of the environment, which `ld-mynos` takes away.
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
  library, new ones get the new. *(chosen)* As written, nothing is lost if
  the machine stops meanwhile, which with a library always in use would
  have been at every upgrade: the clusters are marked free on the disk as
  soon as the name goes, and only in fatfs's memory are still the file's.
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

## Who a dynamic program is, to the system

secretsd gives out secrets by a process's name (and its parent's), which is
what its spawner declares. mynos-ga6n is open: what that identity should be
is the owner's to decide, and not decided here. This is what the loader
changes in it, and what it asks of any solution.

**The name.** The kernel takes it from `argv[0]` (`trace_setName`), whatever
the image. With the arguments passed as they are (1, above), a dynamic
program is called what it would be if it were static: `ps`, the recorder and
secretsd's rules see the program. This is a requirement, not a detail:
`mynos_spawn` must never let `ld-mynos` be the name. Today, then, nothing is
better or worse than before.

**The image.** For the kernel all dynamic programs are one image,
`ld-mynos`'s, as all OCaml's are `ocamlrun`'s. A static native program is
the one kind whose image says what it is, and a program loses that when it
becomes dynamic. So if the kernel comes to vouch for an image by its hash
(ga6n's solution B), it will see `ld-mynos`, and will need the program's
path besides, as for `ocamlrun`: given at the spawn, kept by the kernel,
fixed for the process's life. A variable of the environment is not that: the
kernel does not see it.

**Which file is read, and by whom.** A static program is read by its
spawner. `ld-mynos` opens the program itself, in the new process's
namespace, as `ocamlrun` does: a path stands for what that namespace says it
is (the fifth hole of ga6n's analysis), and the file may have changed since
the spawner looked.

**The libraries are the program's code too.** Whoever vouches for a program
vouches for them:

- where they are looked for. musl's loader obeys `LD_PRELOAD` and
  `LD_LIBRARY_PATH`, which come from the spawner: with them, the right
  program at the right path runs somebody else's code. `ld-mynos` takes both
  out of the environment: libraries come from `/lib` (the RAM disk,
  read-only) and from the program's own package. A developer's need for
  them, if it comes, is a question for then;
- who can write them. `libc.mynos.2.so` is on the RAM disk, where nobody
  can. A package's libraries are as exposed as its programs are today (the
  fourth hole), and 4 above, a library replaced while in use, is no more
  than what may be done to a program's file now.

**Until ga6n is decided**, the native programs that secretsd's rules name
(`netd`, `wifid`) stay static, besides those of 5: the loader takes nothing
away from what a solution could rely on.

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

## As implemented

- `loader/ld-mynos.c`: maps the program and `libc.mynos.2.so`, builds the
  stack again with the auxiliary vector musl wants (`AT_UID` and its kin
  too: without them it takes the program for a set-uid one and ignores
  `$ORIGIN`), takes `MYNOS_EXEC`, `LD_PRELOAD` and `LD_LIBRARY_PATH` out of
  the environment, and jumps.
- `loader/build-libc.sh`: the shared libc is musl's own objects, but those
  that define what libmynos defines (some 150 of 1350), with libmynos
  built position-independent. musl's sources are `third_party/musl`; two
  lines of them are changed (`dynlink.c` calls `mprotect`, not the system
  call; `__getauxval` is not hidden: AArch64's libgcc wants it from any
  library that has an atomic operation).
- a library with thread-local data, loaded while other threads run: musl
  asks for Linux's `membarrier`, or signals each thread, which ended the
  program. libmynos gives the loader a barrier of its own (`linux.c`).
- `mynos-dynamic.mk`: the flags for a dynamic program and for a library.
- Both files are in the RAM disk's `/lib` (0.9 MB).
- pager/1's request 8, `map_at`: a mapping at an address, writable,
  executable or neither.
- `stat` gives each file a number (`st_dev`, `st_ino`), made of the
  service's name and the file's there: musl knows by it a library it has
  already loaded, and with 0 for all it took the second one for the first.
- `tests/dyn` (lane a, `sec_dyn`): a program with a library of its own,
  `dlopen`, `dlsym`, constructors, thread-local data, what a start costs.

**What a start costs**, spawn to end, the same program static and dynamic:

| | static | dynamic |
|---|---|---|
| x86-64, i386, the PC's processor (KVM) | 1 to 2 ms | 2 to 4 ms |
| the three architectures, emulated | 5 to 12 ms | 26 to 68 ms |

(KVM's in whole milliseconds, on a machine that was doing something else
too.) Not measured on a Raspberry Pi. The emulated figures are QEMU's more
than MyNOS's: it translates code the first time it runs, page by page, and
each process has its own copy (JOURNAL-next, 2026-12-23).

**A program not ours** (2026-12-23): QuickJS-ng 0.18.0's own `qjs`, its
sources as released, built static and dynamic (`qjs` 55 KB on a
`libqjs.so.0` of 1.2 MB, for 1.4 MB static), on the three architectures.
It runs its examples, two of which are modules in C that it loads with
`dlopen` (`fib.so`, `point.so`), and five of its test files. Static and
dynamic behave alike. Of `test_std.js`'s twelve parts ten pass; the others:

- `test_os_exec`: `fork` then `execve`, which MyNOS had not then (it has
  since: exec.md). `popen` and `posix_spawn` work.
- `test_os`: `readdir` without `.` and `..` (POSIX allows it); it would then
  ask for a file's time set with `utimes`, and for symbolic links.

It found what tests/dyn had not: `__getauxval`, without which no library
with an atomic operation links on AArch64, and, looking at a message it
printed, the threads above. Both are in tests/dyn now.
