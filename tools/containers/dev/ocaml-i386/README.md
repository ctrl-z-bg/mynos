# OCaml 5.5.2 native code for the i386 (a spike, mynos-k6st)

OCaml 5 has no 32-bit native backend: 5.0 dropped them, and with them the
middle end's 32-bit paths. This directory brings OCaml 4.14's i386 backend
into OCaml 5.5.2 as a **separate strand**: the official sources stay as
released, and these files are added to a copy of them, or applied to it as
patches. Nothing in MyNOS's toolchains uses it yet.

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
| `apply.sh`, `build.sh`, `tests.sh`, `full.sh` | a work tree from the released sources; build; the testsuite (an i386 Debian container: `Containerfile`) |
| `musl.sh` | the strand built as the dev containers build `MYNOS_OCAMLOPT` (musl-gcc, static), in the i386 dev image |
| `bench/` | the benchmark, and the programs run on MyNOS |

The scripts expect this directory as `strand/` beside `src-5.5.2/` (the
release, untouched) and `src-4.14.2/`; on aleforce2 that is
`~/claude-remote/mynos-jsd/oc386`.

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

## Not done

* MyNOS integration: an i386 `MYNOS_OCAMLOPT` in the dev image, libmynosrt.a
  and mynos.cmxa for it, native packages for the i386.
* Native dynlink (local-exec TLS cannot go in shared objects), PIC.
* CFI for the inline C calls is approximate (debuggers only).
* doc/decisions/ocaml-native.md still says "64 bits only".
