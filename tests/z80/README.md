# The Z80's tests

`packages/retro/z80.ml` checked against (`tests/z80/run.sh`; with `zex`
the long ones too):

- `tests.in`, `tests.expected`: FUSE's tests of its Z80 core (FUSE, the
  Free Unix Spectrum Emulator, GPL 2 or later: its `z80/tests`), 1356
  tests: each instruction's registers, flags (bits 3 and 5 too), MEMPTR,
  Q, T-states and memory. `fuse.ml` runs them as FUSE's `coretest.c` does;
  with `CONTENTION=1` also every cycle's T-state and address, and a port's,
  as `tests.expected` lists them (FUSE's MC and PC events: mynos-frmu).
- `zexdoc.com`, `zexall.com`: Frank D. Cringle's Z80 instruction
  exercisers (1994, GPL 2), CP/M programs, the documented flags and all
  of them; from github.com/anotherlin/z80emu (`testfiles`). `cpm.ml`
  runs them with a trap on BDOS.
- `disasm.ml`: `Z80_disasm` on known instructions, and every opcode's
  length (all prefixes) against the bytes the core reads.

Beside them, the Spectrum without MyNOS (the modules of
packages/zxspectrum, compiled with `ocamlc` in the dev container):
`boot.ml` (the ROM's message, PRINT 2+2), `glazx.ml` (GLAZX's tape, its
screens as PNG files), `bench.ml` (frames a second: MYNOS.md's figures),
`m128.ml` (the 128K: its menu, its banks through a .z80 saved and
loaded, its AY's registers, a tape through its Tape Loader; its argument is the repository's root; run.sh
runs it), `contention.ml` (the ULA's contention: the loops of
`contention/*.asm`, counted for a frame in contended memory and not, on
the four kinds of port, on the 48K and the 128K, against the counts FUSE
1.6.0 gave for the same programs; run.sh assembles and runs them).

They run as bytecode in the dev container: no native compiler is there.
The results, and their times, are in doc/JOURNAL.md (2026-11-27).
