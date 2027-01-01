# zeta

Zeta is a language for writing games for Z80 machines: the MSX1, the
MSX2 and the ZX Spectrum 48K and 128K, from one source. A game is mostly
declarations (its actors, its world, its rules, its HUD), with built-in
behaviour behind them; procedural code is the escape hatch. The compiler
is written in OCaml and runs inside MyNOS and on a host. It is the
successor of msxdsl (`../msx/msxdsl`), a Python-hosted language for the
MSX: the same ideas, without Python, and with a vocabulary that makes
games about a third of the length (bd epic mynos-3rsx).

| Part | Where | State |
|---|---|---|
| The language | [doc/SPEC.md](doc/SPEC.md) | v0.4: the design; checked form by form against zt (0.5): **Not yet**, **zt today:**, **Built so far:** where zt differs |
| The library | [doc/LIBRARY.md](doc/LIBRARY.md) | the same marks, form by form |
| A short guide | [doc/GUIDE.md](doc/GUIDE.md) | for an agent, or a programmer in a hurry |
| Ideas | [doc/IDEAS.md](doc/IDEAS.md) | forms taken out of SPEC and LIBRARY: no game needed them (0.6) |
| The Z80 assembler | `asm/` (`zasm`) | done |
| The compiler, MSX1 | `src/` (`zt`) | Part A, sprites, actors, the default input |
| The engine, MSX1 | `src/lib.ml`, `src/mml.ml`, `src/pic.ml`, `src/tiled.ml` | scenes, worlds of rooms (text, Tiled), the platformer, scripts, rules, HUD, songs and effects, PNG (mynos-3rsx.4) |
| The runtime | `runtime/` | msxdsl's (MIT, one fix listed there), and `zeta.asm` |
| The ZX Spectrum | `runtime/zx.asm`, `src/gen.ml` | zx48 and zx128 snapshots: text, tiles, worlds, scrollers, software sprites (`sprites clash`, unchanged ones kept), the beeper (ayFX effects as beeps on the 48K); on the 128K the AY's music and effects; ULAplus palettes (`palette P`, `palette off`); the vocabulary rescaled to 50 Hz |
| MSX2 | `runtime/msx2.asm` (msxdsl's), `src/gen.ml` | screen 4 with sprite mode 2; the bitmap screens (5, 8), BitmapWorld, BitmapScroll, Scroller hardware, Canvas, palettes and fades, `vdp.cmd`; MegaROMs (`megarom N`, `bank auto`, the audio bank) |
| The vocabulary | `src/lib.ml` | controls, twinstick, pools of enemies (chase, wander, strikes, harms, hurt, die, effects, place, fire at, freeze), records from CSV, ayFX banks, MML files |

Four whole games are in the examples: The Rooms (`rooms.zt`, ~100 lines
of code) and Castle of Shadows (`castle.zt`, ~330, its art and Tiled map
in `castle/`), whose pictures and sound, given the same keys, are those
of msxdsl's ROMs; MSX Robotron (`robotron.zt`, ~440 lines, its assets
in `robotron/`), for the MSX2, the MSX1 and both Spectrums; and Boot to
Shell (`mynos/`, a game about MyNOS in several files, written to be read:
each file commented for someone learning Zeta, its README a walk through
it), for all four machines.

## In MyNOS

```
pkg install zeta msx
zt build /usr/local/pkg/zeta/examples/pool.zt -o /home/user/pool.rom --report
msx /home/user/pool.rom
```

For the Spectrum, the game line names the machines; `zt build` makes one
image for each (`rooms.rom`, `rooms.z80` for the 48K, `rooms-zx128.z80`
for the 128K), played by the zxspectrum package:

```
zt build /usr/local/pkg/zeta/examples/rooms.zt
zxspectrum /usr/local/pkg/zeta/examples/rooms.z80
zx128 /usr/local/pkg/zeta/examples/rooms-zx128.z80
```

A game may be several files: the one with the `game` line, the other
`.zt` files of its folder without one, and those of a folder that `use
"../common"` names (SPEC A1).

`zt test` runs a game's scenarios on each machine of its game line
(`msx`, `zxspectrum`, `zx128` headless; `--target T` for one); `zt run`
and `zt profile` take the first, or `--target T`.

Knossos, Theseus and the Minotaur on the 128K and the MSX1, comes built,
in `/usr/local/pkg/zeta/games`: `knossos.z80`, a snapshot
(`zx128 /usr/local/pkg/zeta/games/knossos.z80`), and its tapes for an
emulator or a real Spectrum 128: `knossos.tap`, loaded by the ROM (some 12
minutes), and `knossos.tzx`, its own turbo loader drawing a labyrinth and
Ariadne's thread as it loads (some 6 minutes); `knossos.pok` holds its
cheats (the emulators' poke screen); `knossos.rom` is the MSX1's
cartridge, a 256 KB ASCII16 MegaROM (`msx /usr/local/pkg/zeta/games/knossos.rom`,
or openMSX, or a flash cartridge on a real MSX); and `knossos-manual.pdf` is
its manual, the story to read before going in (the pdf package shows it).

The examples are the tests' games (`/usr/local/pkg/zeta/examples`); the
language is `/usr/local/pkg/zeta/doc/SPEC.md`, and
[doc/GUIDE.md](doc/GUIDE.md) is the short guide to it (what is built,
the machines' differences, the scenarios), the page MyNOS's agent reads
first. The package gives the agent a tool, `zeta` (`tool.json`): `zt
build`, `test` or `profile` of a game, for one machine or all of them.
MyNOS Studio (the studio package) builds, runs and tests a game for the
machine chosen in its bar. A cartridge made in MyNOS is the
same, byte for byte, as one made on a host from the same source.

## Run, test, profile (MyNOS)

```
zt run GAME.zt              built, then played: its machine's emulator already
                            running (msx<pid>, zx<pid>, zx128<pid>) loads it,
                            else one opens in a window
zt test GAME.zt             the scenarios of its first lines (# frames, # keys,
                            # poke, # expect, # scenario: as tests/zeta/run.sh)
                            on each machine of its game line, headless: ok or
                            FAIL each (GAME@zx48, GAME@zx128)
zt profile GAME.zt [--from F] [--frames N]
                            T-states a frame by routine, from frame F
                            (with the first scenario's keys), over N frames
```

A play can be recorded and kept as a test: `msx --record play.txt
game.rom` writes, on quitting, `# frames:` and `# input: FRAME:KEY+KEY …`
lines (the keys held from each frame on), to paste among a game's first
lines as a scenario.

They drive the msx package's emulator through its service emu/1
(`debug_text`, `queue_keys`, `profile`: doc/decisions/retro-emulators.md),
so they need msx 2.3 or later.

## zt

```
zt build GAME.zt [-o OUT.rom] [--asm OUT.asm] [--sym OUT.sym] [--report] [--debug] [--tap]
zt asm SOURCE [--raw=OUT] [--sym=SYM]          (also: zasm)
```

A game for the MSX1 in a 16 or 32 KB cartridge. What it compiles today:
SPEC Part A (constants and `fn` evaluated at build time, ROM tables, RAM
variables, procedures, the statements, `asm` blocks, `on vblank`), the
screen and text commands (`screen tiles`, `text`, `number`, `border`,
`color`, `cls`, `log` on openMSX's debugdevice), sprites from ASCII art,
actors (pools, singletons, `spawn`, `kill`, `update all`, `hits`, `draw`,
`flush sprites`) and the default controls (`move.x`, `held fire`). Its
tests are `tests/zeta/games/*.zt`, run in `packages/msx`'s emulator by
`tests/zeta/run.sh`; [doc/SPEC.md](doc/SPEC.md) is the language.

The code is close to msxdsl's. Its techniques: actors' fields in
page-aligned columns (a 16-bit field's high bytes on the next page),
a method's slot in C and a loop's counter in B, E or D when the code
allows it (generated, checked, generated again without), a method's slot
passed in A, fields changed in place, jumps made short. The README's
sixteen balls, the same program in both, measured in the same harness:
14.8 kT a frame (msxdsl 13.7; both without the MSX's M1 wait states,
which the emulator counts since msx 2.4: Zeta's is 16.7 kT with them),
886 bytes of ROM (msxdsl 695; Zeta's
`screen tiles` loads the font, about 150 of them).

```
game "Balls" for msx1

sprite ball color light_yellow:
    .XXXX.
    XXXXXX
    XXXXXX
    .XXXX.

actor Ball max 16:
    y: ufix
    vy: fix
    update:
        vy += 0.125
        y += vy
        if y > 180: vy = -3.5
        draw ball

main:
    screen tiles
    loop:
        wait frame
        flush sprites
        spawn Ball(x = rand(), y = rand(128))
        update all Ball
```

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

License: MIT (the text is LICENSE), the runtime's part from msxdsl MIT
too (`runtime/LICENSE.msxdsl`), the examples MIT (`examples/LICENSE`).
The documentation (`doc/`) is CC BY 4.0, as MyNOS's (`doc/LICENSE`),
its examples of code also MIT.
