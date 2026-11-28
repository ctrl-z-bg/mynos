# zeta

Zeta is a language for writing games for Z80 machines: the MSX1, the
MSX2 and the ZX Spectrum 48K and 128K, from one source. A game is mostly
declarations (its actors, its world, its rules, its HUD), with built-in
behaviour behind them; procedural code is the escape hatch. The compiler
is written in OCaml and runs inside MyNOS and on a host. It is the
successor of msxdsl (`../msx/msxdsl`), a Python-hosted language for the
MSX: the same ideas, without Python, and with a vocabulary that makes
games about a third of the length (bd epic mynos-3rsx).

The language is designed but not built yet:

| Part | Where | State |
|---|---|---|
| The language | [doc/SPEC.md](doc/SPEC.md) | v0.3, checked by rewriting msxdsl games on paper |
| The library | [doc/LIBRARY.md](doc/LIBRARY.md) | v0.3 |
| The Z80 assembler | `asm/` (`zasm`) | done |
| The compiler | | next (mynos-3rsx.3) |

## zasm

```
zasm [--raw=OUT] [--sym=SYM] SOURCE
```

The assembler the compiler will use, also a command of its own. It takes
Zilog mnemonics (the whole Z80, the undocumented forms too) and the part
of sjasmplus's syntax that msxdsl's runtime and generated code use:
labels with local `.names`, `equ org db dw ds`, `dup`/`rept`, `if`/`else`,
`assert`, `display`, and C expressions with `low`, `high` and `$`. A
source assembles to the same bytes as `sjasmplus --raw`, and the same
symbols as its `--sym` file. It needs only OCaml's standard library.

Its tests, `tests/zeta/run.sh`, in the dev container:

- every Z80 instruction through `packages/retro`'s disassembler and back
  (1602 instructions, 0 differences);
- small sources against sjasmplus's output, and sources that must fail
  with a given message;
- with `tests/zeta/msxdsl-corpus.sh` first (on the host, where msxdsl and
  sjasmplus are), the 42 programs of msxdsl's examples: the same bytes and
  symbols as sjasmplus, every one. The largest, 15,000 lines, assembles
  in 0.4 s in bytecode.
