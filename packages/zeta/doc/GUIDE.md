# Zeta: a short guide (for an agent, or a programmer in a hurry)

Zeta is a language for Z80 games: one source, built for the MSX1, the
MSX2 and the ZX Spectrum 48K and 128K. This page is what to know before
writing or changing a game; the rest is in this folder:

- `SPEC.md`: the language (v0.4: the design; §H, what building it
  changed). **Not all of it is built**: checked form by form against zt
  (2026-12-02), what zt does not build is marked **Not yet**, what it
  does otherwise **zt today:**; a claim without a mark is built.
- `LIBRARY.md`: the objects, controllers and vocabulary, with the same
  marks, form by form.
- `../examples/*.zt`: games that build and pass their tests. When the SPEC
  and an example disagree, the example is right. `rooms.zt` (a world of
  rooms, a platformer hero, bats, a HUD, songs; for msx1, zx48, zx128) and
  `castle.zt` (PNG art, a Tiled map) and `robotron.zt` (all four machines: twinstick,
  waves from a CSV, ayFX sounds, MML files, tile sheets, Aim) and
  `arcade.zt` (an invaders game: a formation of aliens drawn with tiles,
  a ship that fires, bombs emitted, the HUD of a game without a world)
  and `racer.zt` (a road race: a Road made row by row, the racer
  controller, the traffic from a CSV with `waves`, the HUD's fuel bar
  and messages) are whole games; `twin.zt` (a
  twinstick hero, `controls:`, an arena), `hello.zt`,
  `counter.zt`, `pool.zt`, `scenes.zt`, `scripts.zt`, `tables.zt` show one
  thing each.

Read the SPEC's section for what you are about to write (the headings:
A3 types, A6 statements, A7 actors, A8 scenes, A10 machines, B1 screen,
B2 sprites, B3 sound, C3 HUD...) rather than guessing: the syntax is
Python-like but it is not Python.

## A game

The file with the `game` line, and the other `.zt` files of its folder
that have none (a file with its own `game` line is another game);
`use "../common"` adds the files of another folder. Names are global to
the game: a file uses what another declares, in any order. A name
declared in two files other than the root is each file's own (from
another file `caves.N`, SPEC A1); one the root also declares is an
error that says both places. The scenarios are
read from the game line's file. Its assets (`txt`, `png`, `tmx`, `csv`)
are in its folder.

```
game "Balls" for msx1, zx48         # the machines, the first is the default

sprite ball color light_yellow:     # ASCII art; . is transparent
    .XXXX.
    XXXXXX
    .XXXX.

actor Ball max 16:                  # a pool of 16 (without max: one, a singleton)
    y: ufix                         # x, y are an actor's own; types: u8 i8 u16 i16 bool fix ufix
    vy: fix                         # fix: 8.8 fixed point (1.5, -0.125)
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

- Blocks by indentation, after `:`; `#` comments; `;` joins statements.
- `const` (evaluated at build time, with `fn`, lists, `round`, `sin`...),
  `var` (RAM; `per game`: reset by `new game`), `proc NAME(a: u8) -> u8:`.
- Statements: `= += -=...`, `if/elif/else`, `while`, `loop`, `repeat N`,
  `for i in a..b`, `for e in Pool`, `break`, `continue`, `return`,
  `wait frame`, `asm:`.
- Instead of `main:`, scenes: `screen Title:` (text, `on fire: go Play`),
  `scene Play music tune:` (`enter:`, `update:`), `screen Over keep:`
  (`after 150: go Title`). The first one declared runs first.
- A vertical scroller (every machine; on the MSX2 also `Scroller
  hardware`, LIBRARY L7): `map cave = txt "cave.txt" tiles T:` with
  its legend, `object view = Scroller cells(cave, rows 23, top 1)`,
  `view.start`, then `view.step(-1)` each frame (LIBRARY L5, "Built").
- Assets and tables: `song S = mml "f.mml" [packed]` (in its file `@lyre`
  tones, Vortex Tracker samples, `echo: 12 4`: SPEC §B3), `sfx fx = afb "f.afb"` (then
  `sound fx.shoot priority 2`), `tiles T = png "f.png" bg black [at N]
  [dedupe]` with `T.load()`, `T.base`, `T.map`; `type R: a: u8, b: u8` and
  `const W: rom R[] = csv "f.csv"` (`W[i].a`, `len(W)`); `seed(n)`,
  `rand(n)`; `object aim = Aim(dirs 16, speeds [0.75, 1.75])`.
- Controls (SPEC B4): without a `controls:` block, `move.x`, `move.y`
  (-1, 0, 1), `held fire`, `pressed fire`, `released fire2`; with one, your
  own sticks and buttons:

```
controls:
    stick move = cursors, joy 1
    stick aim = keys "WSAD", joy 2 on msx     # aim.x, aim.y
    button lock = key space, joy 1 a          # held lock, pressed lock
```

- Pools of enemies without a world (LIBRARY L21-L23, "Built"): `effect
  Boom sprite boom_s anim [0, 1, 2] every 4`, in an actor `moves chase
  Hero speed 4 every 8`, `moves wander … turn every 30..93`, `bounds
  bounce sprite`, `strikes Grunt once`, `harms Hero`, `hp 2`, `score
  10`, `die effect Boom sound fx.explode`, `life 120`, `on step: …`;
  statements `fire Spark from (x, y) at Hero speed 1.75 dirs 16`,
  `place Grunt count n random in arena away (x, y, r) (mt 1)`, `clear A,
  B`, `freeze`, `thaw`. An `update:` of your own calls `act_()`.
  `robotron.zt` and `vocab.zt`, `vocab2.zt` use them.
- Twin-stick shooters (LIBRARY L15, "Built"): `arena (8, 16)..(248, 184)`,
  `actor Hero twinstick speed 1.5 sprite hero_s:` with the line
  `fire Shot every 6 dirs 8 speed 4 from (6, 6)`, and
  `actor Shot max 4 sprite shot_s hitbox (0, 0, 4, 4):` with `bounds kill`:
  see `twin.zt`.
- Fixed-screen shooters (LIBRARY L14, L22, L23): `actor Player ship
  speed 2 dirs x sprite cannon_s:` with `fire Shot every 1 speed 4`;
  `actor Alien max 24 cells alien_t size (2, 1):` (tiles, not sprites)
  with `draw frame kind * 2 + phase`; `formation Invaders of Alien grid
  (6, 4) step (24, 16):` with `march …`, `emits Bomb(vy = 2.0) chance 1 in
  20`, `on step:`, `on empty:`: see `arcade.zt`.
- The vocabulary (`world ... = rooms "f.txt"`, `actor Hero platformer ...`,
  `rules:`, `hud top:`, `moves wave ...`, `harms Hero`, `sfx`, `song = mml`)
  does most of the work: see `rooms.zt`, then LIBRARY.

## Machines

`when zx: ...`, `when zx48: ... else: ...`; the names are `msx1`,
`msx2`, `msx`, `zx48`, `zx128`, `zx`. The MSX2 builds what the MSX1 does,
in screen 4, its sprites in mode 2: a PNG sheet gets a colour a line
(`layers 2`: up to three a line); and its own: the bitmap screens (5, 8),
`BitmapWorld`, `BitmapScroll`, `Scroller hardware`, `Canvas`, palettes and
`fade`, the VDP's commands (`vdp.cmd`, LIBRARY L2, L3, L7, L9, L24a). What
differs:

| | MSX1 (and MSX2) | ZX 48K | ZX 128K |
|---|---|---|---|
| Image | `GAME.rom` (cartridge; the MSX2 `GAME-msx2.rom` after an msx1) | `GAME.z80` | `GAME-zx128.z80` (or `.z80` if first) |
| Frame | 60 Hz, 59,736 T | 50 Hz, 69,888 T | 50 Hz, 70,908 T |
| Sprites | hardware, 4 on a line (MSX2: screen 4, sprite mode 2, 8 on a line) | software; `when zx: sprites clash` colours their cells; `sprites masked`: masked, drawn ahead of the beam or behind it, never torn | same (`sprites masked` tried on the 48K only) |
| Music, `tone` sfx | AY | the beeper: an MML song in two voices, played while the game waits for the frame (a PT3 song: `music none on zx48`); a `tone` sfx as its beep, or `beep [...] ms n` | AY |
| Memory | 16/32 KB ROM, or a MegaROM (`megarom N`: banks, `bank auto`, SPEC B9), RAM from 0xC000 | code 0x8000-0xFDFD, variables 0x5C00-0x7700 | same (a world's code past 0xC000: the 48K's room change); banks at 0xC000 for code and the audio bank (`bank auto`, SPEC B9) |

A song or an AY `sfx` on zx48 without its zx48 form is a build error that
says so. On the Spectrum, `ula.border(c)`, `ula.attr(x, y, a)`,
`ula.attr_at(x, y)`, `ula.addr(x, py)`, `ula.beep(hz, ms)`,
`ula.keys(row)`, `ula.kempston()` reach the hardware (LIBRARY L24c), under
`when zx:` in a game also for the MSX; on the MSX, `vdp.write(a, v)`,
`vdp.read(a)`, `vdp.fill`, `vdp.copy(T, a)`, `vdp.blit(T, a, w, h)`,
`vdp.reg(n, v)`, `vdp.show()`, `vdp.hide()`, and on the MSX2
`vdp.palette_color(i, r, g, b)` (LIBRARY L24a). The vocabulary's numbers
are per frame at 60 Hz: on the Spectrum zt rescales them (times x 5/6,
speeds x 6/5; `rate native` to keep them as written, SPEC C13). Numbers
in code written by hand are not: write them as `const T = 90 * hz //
60` (`hz` is 60 or 50; as a `const`, computed with whole numbers).

## Build, test, look

- `zt build GAME.zt [--target T]`: the images; errors as `FILE:LINE: message`.
  `--report`: the files in their order, the code's and RAM's sizes,
  procedure by procedure. `--debug`: `log` built (`zt test` and `zt run`
  build with it). `--tap`: a tape for the Spectrum, instead of a
  snapshot.
- `zt test GAME.zt [--target T]`: the scenarios in the game line's file's
  comment lines, on each machine of the game line (headless):

```
# frames: 900                   frames to run (default 200)
# keys: 250:SPACE 300:RIGHT:500 typed at a frame (KEY:N: held N frames)
# input: 100:RIGHT+SPACE 160:   held from a frame on (empty: released)
# poke: 120:g_lives:1           a byte into a symbol at a frame (g_NAME: a var)
# expect screen: GAME OVER      text that must be on the screen at the end
# expect log: score 420         a line `log "score {}", score` printed
# scenario: second              another scenario starts here
# on: zx128                     this scenario for those machines only (msx, zx: a family)
```

  Key names: the letters and digits, SPACE, ENTER, UP, DOWN, LEFT, RIGHT
  (on the Spectrum the cursor keys 7 6 5 8). `log "x {} y {}", x, y` in
  the game is the way to see values: `zt test` shows the log (and the
  screen's text) of a failing scenario.
- `zt profile GAME.zt [--target T] [--from F] [--frames N]`: T-states a
  frame by routine: if it is over the frame (above), the game slows down.
- `zt run GAME.zt [--target T]`: played in a window, for the user.

Change a little, build, test. A scenario that shows the change (an
`expect log:` line) is the proof that it works on every machine.
