# Decision: licences

- **Issues:** mynos-d0ga
- **Date:** 2026-12-03
- **Status:** accepted (2026-12-03, the owner), with the consent of
  MyNOS's authors, Alessandro Tommasi and Tommaso Schiavinotto
  ("OK a tutto, MIT per Ariadne"; "d'accordo con tutto"). Implemented
  the same day.

## What was asked

All of MyNOS was under the GPL-2.0-or-later, packages included. That
licence came from 2002's MyNOS and was never chosen for the packages.
The owner: "Per il sistema operativo, va bene, come linux. Per i
pacchetti, facciamo una ragionata. Ad esempio, una roba come Zeta,
potrebbe essere MIT."

## Two problems with the GPL everywhere

1. **mynos-lib goes inside every program.** An OCaml bytecode program
   contains the bytecode of the modules it uses (Gui, Ipc, Mynos...);
   a native one links libmynos, libmynosrt.a and mynos.cmxa. With a GPL
   mynos-lib, every program for MyNOS, as distributed, was a GPL work:
   nobody could write one under another licence. On Linux the system
   calls (the note in Linux's COPYING) and the C library's LGPL keep the
   kernel's licence away from programs.
2. **Zeta copies itself into the games it makes.** The GPL of a
   compiler does not reach its output, except for the parts of the
   compiler copied into it: Zeta's runtime (`zeta.asm`, `zx.asm`) and
   the Z80 code `gen.ml` writes. A cartridge made with Zeta would have
   been GPL: the problem GCC's runtime exception and Bison's exception
   solve.

## Choices

1. **The system: GPL-2.0-or-later, as it was**, with a note in
   `COPYING`, like Linux's: a program that uses MyNOS through its system
   calls and its services' IPC messages is not a derived work. On a
   microkernel almost everything is a service's message, so the note
   names IPC, not only system calls.
2. **The libraries that go inside programs** (`mynos-lib/`,
   `mynos-runtime/`, `graphics/`, `python/mynos/`, 2026-12-28): **LGPL-2.1 with OCaml's static
   linking exception** (SPDX: `LGPL-2.1-only WITH
   OCaml-LGPL-linking-exception`), `mynos-lib/COPYING.LIB`. Plain LGPL
   asks a program linked statically to be relinkable (its clause 6),
   and OCaml programs are always linked statically. The exception lifts
   that, as OCaml's runtime and standard library do. Changes to the
   libraries themselves stay under the LGPL.
3. **The applications** (`packages/`, `ariadne/`, Zeta's examples in
   `tests/zeta/games`): **MIT** (`packages/LICENSE`). A package made
   from code of others keeps that code's licence: `gavml`, a
   translation of GAV (GPL), stays GPL-2.0-or-later. `scheme` (OCS,
   BSD), `2048` (BSD), `camlboy` (MIT) keep theirs. Ariadne: MIT, its
   author's choice.
4. **The documentation** (`doc/`, but the book): **CC BY 4.0**, its
   examples of code MIT, so that they can be copied into programs
   (`doc/LICENSE`). BASIC's manual too, though it lives in its package
   (`packages/basic/doc`, its own `LICENSE`): the owner's, 2026-12-03,
   "usiamo CC BY 4.0 [...] così uniformiamo". Zeta's documentation
   too (`packages/zeta/doc`: SPEC, LIBRARY, GUIDE, IDEAS; its own
   `LICENSE`, `doc/LICENSE` in the package): the owner's, 2026-12-03.
   `doc/book` is frozen and keeps its terms.
5. **Not retroactive.** v1.0-book, the `v1.x` branch and the archives
   published before stay GPL. The packages were all built again and
   published with their new licences.

## How it shows

- `COPYING` (the map, the note, the GPL's text); `mynos-lib/COPYING.LIB`;
  `LICENSE` in `mynos-runtime/`, `graphics/`, `packages/`, `ariadne/`,
  `doc/`, `tests/zeta/games/`.
- The libraries' source headers say LGPL with the exception (SPDX).
  The other headers are unchanged: the GPL's.
- Code ported from elsewhere keeps its notices: athd's (ath9k's) and
  brcmsd's (brcmsmac's) files their ISC license, rt2860d's OpenBSD's
  ISC one. brcmsd
  (mynos-6k1h, 2026-12-28) is the first to take GPL-2.0-only code,
  Linux's bcma (the BCM4313's backplane, services/brcms/bcma.c and
  linux/): written again it would have been a second, untried copy of
  the code the card runs under on Linux, so brcmsd as built is GPL-2.0
  (COPYING says so; accepted by the owner, 2026-12-28: "GPL v2 only is
  fine"); the rest of the system is unchanged. gpud's Radeon files
  (services/gpud: mynos-rawl.1) port Linux's radeon and Mesa's r600 code,
  both MIT, their notices kept (radeon_regs.h, radeon_shaders.c); AMD's
  microcode travels only on the stick, beside its LICENSE.radeon
  (doc/decisions/gpu.md).
- Each spec's `LICENSE`, in the index and in `pkg info`. An archive
  without a `LICENSE` file gets its licence's text (`tools/pkg-build.sh`).
- A release's `licenses/` (`tools/make-release.sh`).

## Not done

- GAV's own authors could relicense GAV, and then `gavml`: a question for
  them, not for this decision.
- SPDX headers in every file: the directories' `LICENSE` files and
  `COPYING` say which licence applies where; headers are added as files
  are touched.
