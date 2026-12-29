# Decision: OCaml compiled to native code

- **Issues:** mynos-btq.4, in the version 2 line (mynos-btq)
- **Date:** 2026-11-25
- **Status:** deferred by the owner (2026-11-25), after the
  measurements below: with a real processor bytecode is not what is
  slow. Taken up again and accepted (the owner, 2026-11-28) for the
  slow processor it was kept for: the Raspberry Pi 400, where the
  emulators run in bytecode below their machines' speed. First on
  AArch64; the prototype's numbers are in "The Pi 400" below.

## The design proposed

- **64 bits only.** OCaml 5 compiles to native code for 64-bit
  processors (amd64, arm64, riscv64...), not for the i386, where
  everything stays bytecode.
- **The toolchain.** The `dev-x86_64` container gets a second OCaml
  5.5.2 built with its native compiler (`ocamlopt`) for musl; the native
  runtime (`libasmrun`) is linked statically with `libmynos` and MyNOS's
  stubs (`Mynos`, `Gfx`, unix, threads), as `ocamlrun` is today. A native
  program is a static ELF at `0x40000000`, as a C program is.
- **One source.** The same sources build as bytecode (i386) or native
  (x86-64); the 64-bit RAM disk holds native executables in place of the
  chosen `.byte` files, and `init.rc` starts them by the same logical
  name. What is compiled inside MyNOS (`ocamlc`, the toplevel, the agent,
  packages) stays bytecode: no `ocamlopt` inside MyNOS.
- **Which programs:** the busiest, chosen by measurement.

## Trade-offs and risks

- **Two kinds of OCaml program.** A native service is not run by
  `ocamlrun`: `Mynos.processes` reports it as native, and the System
  window and `ps` would call it C. They need another way to know the
  language (a note in the ELF, or a list).
- **Signals.** The native runtime detects a stack overflow with a
  SIGSEGV handler on an alternate stack; MyNOS had no signals then: a
  native program's stack overflow was a crash. Since 2026-12-23 it has
  them (doc/decisions/signals.md), and it is the exception
  `Stack_overflow`, as in bytecode.
- **Fibers' stacks.** OCaml 5's effects allocate fiber stacks with
  `mmap`, and guard pages with `mprotect`: MyNOS's `mprotect` accepts and
  does nothing, so a fiber that overflows writes into the next mapping.
- **Size.** A native program carries its runtime (about 1 MB) and its
  code is larger than bytecode: the RAM disk grows, and pages are not
  shared between processes (MyNOS has no shared libraries).
- **The debugging story.** Bytecode's backtraces and the recorder's view
  of `ocamlrun` change: a native crash is a page fault at an address,
  to be read against the ELF's symbols.
- **Two builds to keep green.** Every service in both forms, the suite
  on both: more build time, and a failure that shows on one only.
- **Linking.** Native programs link the C stubs at build time: a new
  primitive needs the program rebuilt (bytecode finds it by name).

## The measurements (2026-11-25, x86-64, all bytecode)

Workloads run as scripts by `sh` (`source`), timed by MyNOS's clock;
`tests/cpu/ticks.byte` gives each process's CPU ticks. QEMU emulating
the processor (TCG, as the suite and the browser version run) and with
KVM (the real processor):

| Workload | TCG | KVM | Where the time goes |
|---|---|---|---|
| 5 starts of `hello.byte` | 0.34 s | 0.02 s | `sh`, `memrofsd` |
| `ls -l /`, `ps`, `cat` | 0.30 s | 0.03 s | `sh` |
| 3 compilations with `ocamlc` | 1.17 s | 0.11 s | `ocamlc` |
| 1.5 MB copied to `/disk`, read twice, copied in `/tmp` | 2.55 s | 11.5 s | `ata` 42% (TCG), 98% (KVM); `fatfs` 34% (TCG) |

And in the suite, and in interactive use under TCG, the processor is
idle 75-95% of the time: its time is waiting, not computing.

## What they say

- **With a real processor, bytecode is not the bottleneck**: starting
  programs, the shell, compiling are already tens of milliseconds.
  Native code would be felt under emulation (TCG, v86 in the browser)
  and on slow processors.
- **The disk driver is**, and not for its language: `ata` waits for each
  sector by reading the status port in a loop (and `delay ()` reads it
  four times more); under KVM every port read leaves the virtual
  machine, so 1.5 MB cost millions of exits. A native `ata` would wait
  the same; waiting for the disk's interrupt would not.
- **The suite would not be faster**: its time is waits.

## Next

Deferred (the owner, 2026-11-25); the disk driver's waiting fixed
instead (mynos-9rw: the interrupt, not a loop on the status port). A
table of bytecode against native times needs the prototype: the
toolchain above and the services built with it.

## The Pi 400 (2026-11-28, AArch64)

On the Pi 400 (Cortex-A72, 1.8 GHz, measured) the MSX ran below 10
frames a second in its window, the Spectrum at 20: bytecode, at about
an eighth of the reference PC's speed (the PC's own bytecode, not
KVM's: the MSX1's bench 197 frames a second on the PC, 24 on the Pi).

**The prototype.** A cross `ocamlopt` 5.5.2 for aarch64-linux-musl
(built in a container from the dev-aarch64 one: the build host's OCaml
must have its native compiler; `STRIP`, `AS` and `ASPP` given to
`configure` as the cross binutils', or the build strips a target
binary with the host's strip and looks for `aarch64-linux-musl-as`).
Programs are linked as MyNOS's C ones (static, at 0x40000000) with
`-cclib "-lasmrun -L.../mynos-lib/lib -lmynos"`. The emulators' modules
(the Z80, the Spectrum's ULA, the MSX's VDP, PSG and cartridges) built
unchanged, without MyNOS's libraries (`tests/z80/bench.ml`, an MSX
bench of the same shape).

**The kernel had to change once.** OCaml 5's arm64 runtime marks the
frames its GC has scanned with bit 60 of their return addresses, which
works because Linux ignores the top byte of user addresses (TBI): MyNOS
now does too (TCR_EL1.TBI0; doc/JOURNAL-next.md, 2026-11-28).

| on the Pi 400 | native | bytecode | |
|---|---|---|---|
| the Spectrum's bench (GLAZX), frames a second (50 needed) | 724 | 40 | 18x |
| the MSX1's (Westen House), frames a second (60 needed) | 410 | 24 | 17x |
| 35 M integer additions | 0.028 s | 0.600 s | 21x |
| 1 M float array updates | 0.006 s | 0.112 s | 19x |
| 1 M square roots | 0.016 s | 0.118 s | 7x |
| 1 M three-element lists | 0.085 s | 0.288 s | 3.4x |
| exceptions, system calls, large allocations | about the same | | |

**What it says.** The emulators gain what a language change can give,
and their machines' speed with room to spare; what the system does
(calls, pages) gains nothing. The steps from here: the toolchain in the
dev-aarch64 container, the native `Mynos` and `Gfx` libraries with
MyNOS's stubs, then the emulators built native (packages: per
architecture, bytecode where there is no native build; agreed with the
applications' session).

## ocamlopt inside MyNOS (2026-11-28, btq.4.1)

The owner asked whether the compiler itself could run in MyNOS (to
optimise on the fly), and to drop it if it were a bloodbath. It is not:
**it works, end to end**, on QEMU and on the Pi 400: `ocamlopt` compiles
`hello.ml` inside MyNOS, runs the assembler and the linker, and the
program it makes runs.

**The pieces.**
- **The assembler and the linker**: GNU binutils 2.44 (`as`, `ld`),
  cross-built for aarch64-linux-musl and linked with libmynos (through a
  `musl-gcc` wrapper: binutils' configure empties `LIBS`, and without
  libmynos their file functions were musl's raw system calls, which MyNOS
  does not serve). They built at once (with `-D_LARGEFILE64_SOURCE`) and
  run unchanged: a C program and an OCaml one assembled and linked in
  MyNOS. A few calls answer ENOSYS harmlessly (getrlimit, prlimit64,
  fcntl, umask, fchmodat).
- **Starting them**: `system(3)` in libmynos (MyNOS had no `execve` then):
  `sh -c`, spawned and waited for; OCaml's `Sys.command` goes through it.
- **The compiler**: the cross tree's `utils/config.generated.ml` edited
  for MyNOS (`asm` /disk/bu/as; `mkexe` `ld` itself with the start files;
  `native_c_libraries` libmynosrt, libmynos, libgcc, libc and the end
  files), the standard library found through `OCAMLLIB`. As bytecode
  (`ocamlrun ocamlopt.byte`, 4.6 MB) or native (`ocamlopt.opt`, linked
  from the target's compiler-libs, 11 MB).
- **The kernel**: a program could be 4 MB at most (the RAM disk was
  mapped right after it, at 0x40400000); the 64-bit kernels now take
  256 MB and map the RAM disk at 256 GB.
- **On the card**: the native standard library without its debugging
  sections, 10 MB; binutils and the C libraries, 13 MB.

**The time, for a hello world** (compiled, assembled, linked):

| | QEMU (TCG) | Pi 400 |
|---|---|---|
| all, the program written to /disk | 23 s | 29.6 s |
| all, the program written to /tmp | 17.9 s | 10.3 s |
| compiling and assembling only (`-S -c`) | 2.3 s | 3.1 s |
| `as` alone | 0.5 s | |

The Pi being slower than an emulator says where the time goes: not in
computing (the bytecode and the native compiler take the same time) but
in **input and output in small pieces**. musl's `FILE`s have 1 KB
buffers, and in MyNOS each read or write of a file is an IPC request to
its service (and, on the SD card, a command to a polled controller): a
C test writing 2.7 MB in 100-byte `fwrite`s takes 1.34 s to /tmp and
8.6 s to /disk with musl's buffer, 0.12 s and 0.61 s with a 1 MB one.
GNU ld reads archives in pieces with seeks between them, and writes its
output so. Each `system()` also starts `ocamlrun` and the shell.

**What would make it fast**, none of it done yet:
1. Bigger stdio buffers in libmynos (it already replaces musl's
   `__stdio_read` and `__stdio_write`: a larger buffer for files, freed
   in its `__stdio_close`): every C program gains, ld most.
2. `system()` starting simple commands directly (their words parsed,
   quotes honoured) instead of through the shell.
3. A cache in fatfs, or the toolchain's libraries in the RAM disk.

The expected result is a few seconds for a small program, which makes
compiling a hot module in MyNOS usable. **Verdict:** feasible; what is
slow is MyNOS's file I/O granularity, which C programs in general
suffer from as well.

**The MSX, compiled in MyNOS** (2026-11-28, the Pi 400, after libmynos's
I/O changes): the emulator's 26 sources (packages/msx and packages/retro,
the package's own list), with unix, threads and Mynos, compiled by
`ocamlopt.opt`, assembled by `as` and linked by `ld` on the Pi itself,
in 31.7 s (the program linked in /tmp, copied to /disk in 1.7 s). The
MSX1 (Westen House) and the MSX2 run at their 60 frames a second, where
the package's bytecode ran under 10.

**Num, native** (2026-11-28): `third_party/num` builds `nums.cmxa` where
there is a cross ocamlopt, and its C stubs (`nat_stubs.c`, `bng.c`, the
portable digits on arm64, as for ocamlrun) are in `libmynosrt.a`;
`tools/ocamlopt-mynos.sh` finds both. 1000! and rationals checked in
MyNOS on AArch64. (nettools, ssh over Num, can then be built native.)

## On the card by default (2026-11-29)

The owner: the native compiler goes on every Raspberry Pi's card.
`tools/make-sd-raspi.sh` runs `tools/build-toolchain-mynos.sh` (seconds
once built) and copies `/disk/ocaml`, about 35 MB, only the files that
changed when it updates a card; `TOOLCHAIN=0` makes a card without it.
`build-aarch64.sh` does not build it (QEMU's virt machine and the suites
do not need it). The i386 cannot have it (OCaml 5 has no 32-bit native
code); x86-64 could (amd64 is OCaml's own), left until a program needs
it: under KVM bytecode is fast enough (cpu 967 in bench against the
Pi's 148).


## x86-64 too (2026-12-02, mynos-p47q)

The owner asked for it (option A: the compiler inside MyNOS, as on the
Pi; with a disk of 256 MB for room). What was missing: x86-64 had no
native OCaml at all, the "second OCaml" of the toolchain section above
never made: the `dev-x86_64` container now builds OCaml 5.5.2 with musl,
native and static (`/opt/ocaml-musl-native`, `MYNOS_OCAMLOPT`), and the
x86-64 tree gets the native libraries (libmynosrt.a, mynos.cmxa,
nums.cmxa, graphics.cmxa). `tools/build-toolchain-mynos.sh` takes
`ARCH=x86_64`: binutils for x86_64-linux-musl with libmynos, and
ocamlopt from a native tree (not a cross one) with the disk's paths;
32 MB. `tools/toolchain-to-disk.sh` puts it on a disk image.

Measured in QEMU without KVM (a disk of its own): a hello world (a loop
of 10^8) compiled, assembled and linked inside MyNOS in 9.1 s; it runs
in 0.43 s, its bytecode in 15.4 s. `pkg optimize bench` in 18 s: bench's
cpu score from 73 to 497 (the sieve 22 to 619 runs a second, Mandelbrot
10 to 281). Under KVM the bytecode is faster and the gain smaller.

## On the 64-bit builds' disks by default (2026-12-10)

The owner: the compiler goes on the x86-64 disk by default, as on a
Pi's card. A whole `tools/build-x86_64.sh` ends by building it
(`tools/build-toolchain-mynos.sh`: 15 minutes and the downloads the
first time, about a minute after) and putting it on the tree's disk;
`tools/build-aarch64.sh` the same, for QEMU's virt machine, so that the
two 64-bit builds behave alike (this replaces "`build-aarch64.sh` does
not build it" above). `tools/toolchain-to-disk.sh` keeps the copied
compiler's sum in `/disk/ocaml/.sum` and copies it only when it
changed; a disk smaller than 256 MB is made larger first
(`tools/grow-disk.sh`, its files kept); a disk QEMU is using is left
as it is, said, without failing the build. `TOOLCHAIN=0` builds
without it. The suites make disks of their own: they do not see it.

## The i386 (2026-12-28, mynos-k6st)

The owner has netbooks with Atom N270s, which are 32-bit only, and asked
what native code there would take. OCaml 5 has no i386 backend; OCaml
4.14's was brought to 5.5.2 as a separate strand,
`tools/containers/dev/ocaml-i386` (its README): the release's sources
untouched, the backend and the runtime's assembly added, five patches (the
middle end's 32-bit paths, x86-64's output verified identical). On Linux
i386 the compiler builds itself with it and its testsuite passes (1467
passed, 0 failed, 93 skipped: native dynlink, off, and other platforms').

The dev image now builds it as dev-x86_64 builds its compiler (musl,
static, `/opt/ocaml-musl-native`, `MYNOS_OCAMLOPT`): the i386 tree gets the
native libraries, and `tools/pkg-build-ocaml-native.sh` (each VARIANT of
the compiler's word size) the native packages of the i386: ariadne, pdf,
orpheus, euterpe (with euterpe-hosts' plugin hosts), msx, zxspectrum,
camlboy. In QEMU (KVM) pkg installs each as "native code for i386", and
they run (`check-packages.sh` there); euterpe needs a screen wider than
1361 pixels, in bytecode too (mynos-bowg). Native against bytecode on the
same processor (Linux i386): allocation 4.3x, floats 10.4x, strings 1.8x,
effects 3.6x. The emulators in MyNOS (QEMU with KVM), native
against their bytecode packages: 16x (msx 2400 frames a second against 148). "64 bits only" above no longer holds for the toolchain; the
packages are not published, and the RAM disk's services stay bytecode.
ocamlopt inside MyNOS too: `ARCH=i386 tools/build-toolchain-mynos.sh`, the
package ocamlopt for the i386; in QEMU `pkg optimize msx` compiles it there
(msx's benchmark from 145 to 2429 frames a second).

## The Mynos library comes with the system (2026-12-29, mynos-m6di)

`pkg optimize` failed three times in four days the same way: a package
built on a newer tree used a Mynos module the published ocamlopt package
did not have (Keysym, Users, then nettools 1.24's `Fs.Wait`). The package
carried the native Mynos library of the day it was built, and its version
moves on its own; the system and the packages move with the tree. Each time
the answer was a new ocamlopt, and until it came the device lost the
optimized program at its next `pkg upgrade` (the owner: "That must *NOT*
happen").

Now the system carries its own native library: the RAM disk's
`/lib/ocaml-native` holds the Mynos, Num and Graphics libraries' `.cmxa`,
`.a`, `.cmx` and `.cmi`, and `libmynosrt.a` and `libmynos.a`, from the same
build as the system (system/Makefile, where the build has MYNOS_OCAMLOPT),
about 3 MB. `pkg optimize` (and `pkg upgrade`, `pkg check -o`) passes
`-I /lib/ocaml-native` first: ocamlopt finds those `.cmi` and `.cmx` before
its own, and links those C libraries (its `-L` comes before the compiler's
`c/`). The ocamlopt package is then only the compiler, as, ld, OCaml's
standard library and the C start files, which change with OCaml, binutils
and musl, not with MyNOS. Its own copy of the Mynos library is used only on a
system older than this one, which has no `/lib/ocaml-native`.

What remains tied to the package: OCaml's standard library. The system's
`.cmx` were compiled against the dev image's OCaml 5.5.2; a different OCaml
in the package would give "inconsistent assumptions" errors. That changes
only with OCaml's version, when both move together.
