# OCaml 5.5.2 native code for the i386 (a spike, mynos-k6st)

OCaml 5 has no 32-bit native backend: 5.0 dropped them, and with them the
middle end's 32-bit paths. This directory brings OCaml 4.14's i386 backend
into OCaml 5.5.2 as a **separate strand**: the official sources stay as
released, and these files are added to a copy of them, or applied to it as
patches (`apply.sh DIR`).

The dev image (`../Containerfile`) builds OCaml 5.5.2 with it, musl,
static, in `/opt/ocaml-musl-native`, and sets `MYNOS_OCAMLOPT`, as
dev-x86_64 does for the x86-64: the i386 tree then gets the native
libraries (libmynosrt.a, mynos.cmxa, nums.cmxa, graphics.cmxa), and
`tools/pkg-build-ocaml-native.sh` makes native packages for the i386.

## What is here

| | |
|---|---|
| `asmcomp-i386/` | the backend, becoming `asmcomp/i386/`: 4.14's, brought to 5.5 (see its NOTES.md) |
| `runtime-i386.S` | becoming `runtime/i386.S`: rewritten after 5.5's amd64.S (fibers, effects, C stack) |
| `testsuite-tools/asmgen_i386.S` | the testsuite's helper, which 5.x dropped |
| `patches/01` | configure: native backend for i386-linux, the x86 printer modules, no PIE, no natdynlink |
| `patches/02` | runtime: the i386 frame layout (stack.h) and cache line size (config.h) |
| `patches/03` | middle end: 4.14's 32-bit paths (int64 in two words or C calls, 32-bit data layouts) and the `caml_int64_*_native` C functions; x86_64 output verified identical |
| `patches/04` | x87: `Proc.regs_are_volatile` back in CSE, deadcode and liveness (every other backend answers false) |
| `patches/05` | the i386 block of `.depend`, as the Makefile's `asmcomp.depend` rule makes it |
| `apply.sh DIR` | OCaml 5.5.2's sources in DIR made the strand's (the dev image's build uses it) |
| `spike/` | the spike's scripts: a Linux (glibc) build and the compiler's testsuite in an i386 Debian container (`spike/Containerfile`); they expect this directory as `strand/` beside `src-5.5.2/`, and an older `apply.sh` (`sh strand/apply.sh` is now `rm -rf work; cp -a src-5.5.2 work; sh strand/apply.sh work`) |
| `bench/` | the benchmark, and the programs run on MyNOS |

## Design

* OCaml code runs on its own stacks; every C call switches to the system
  stack, copying its arguments there from the outgoing slots: inline for
  calls without allocation, through `caml_c_call` (eax: function, ecx:
  bytes of arguments) for the others.
* The domain state is the thread-local `caml_state`, read by a single
  `%gs`-relative load (local-exec TLS: executables link the runtime
  statically). MyNOS i386 gives threads `%gs` TLS (GDT_TLS_INDEX, CLONE_SETTLS).
* Arguments beyond the six registers go to `caml_extra_params`, a
  thread-local array (4.14's global would be shared between domains).
* young_ptr stays in memory, as in 4.14; floats on the x87 stack.
* Prologue stack checks use %ebp, which never holds an argument.

## Results (2026-12-27)

* Linux i386 (Debian trixie container on aleforce2): ocamlopt, the native
  stdlib and otherlibs, then ocamlopt.opt and ocamlc.opt built by the new
  backend itself. **The compiler's testsuite: 1467 passed, 0 failed,
  93 skipped** (native dynlink, which is off; other platforms' tests).
* MyNOS i386 (QEMU, kernel 2.0.1+1197): `bench/hello-mynos.ml` and
  `bench/bench-mynos.ml`, linked as `tools/ocamlopt-mynos.sh` links (static,
  0x40000000, libmynos), run with the right results: GC, exceptions,
  floats, effects.
* Native against bytecode, same Linux i386 container, same machine:

  | | native | bytecode | |
  |---|---|---|---|
  | trees (allocation) | 0.052 s | 0.226 s | 4.3× |
  | nbody (floats) | 0.234 s | 2.437 s | 10.4× |
  | hashing (strings) | 0.075 s | 0.135 s | 1.8× |
  | effects | 0.007 s | 0.025 s | 3.6× |

  n-body's result differs after many steps: the x87 keeps intermediate
  values in 80 bits (4.14's i386 did the same); 10 and 1000 steps agree to
  15 digits.

* In the dev image (2026-12-28): the i386 tree with the native libraries,
  and the OCaml packages built native for the i386 (ariadne, pdf, orpheus,
  euterpe, msx, zxspectrum, camlboy). `check-packages.sh` installs them
  with pkg on a MyNOS i386 in QEMU and runs them: each "native code for
  i386"; ariadne lays out a page, pdf reads and draws one, orpheus plays a
  FLAC through mediad, the emulators run their benchmarks, camlboy a game;
  in the graphical session ariadne, orpheus and msx open their windows.
  The emulators' benchmarks in the same VM (KVM), native against the
  bytecode packages: msx 2400 against 148 frames a second, zxspectrum 2586
  against 158 (16x).
  euterpe asks a 1360x840 window, which a 1024x768 screen refuses (in
  bytecode too: mynos-bowg).

* ocamlopt inside MyNOS, so pkg optimize (2026-12-28):
  `ARCH=i386 tools/build-toolchain-mynos.sh` (IMAGE: the dev image) builds
  the toolchain (ocamlopt, GNU as and ld for i686-linux-musl, the
  libraries: 31 MB), the package ocamlopt takes it (ARCHS has the i386). In
  QEMU (KVM), with the package ocamlopt and msx's bytecode: `pkg optimize
  msx` compiles its 31 files in MyNOS, msx --bench from 145 to 2429 frames
  a second; a program compiled there with ocamlopt runs.

## Not done

* The native i386 packages are not published (pkg-publish.sh, on the
  owner's word); the RAM disk's services stay bytecode.
* Native dynlink (local-exec TLS cannot go in shared objects), PIC.
* CFI for the inline C calls is approximate (debuggers only).
