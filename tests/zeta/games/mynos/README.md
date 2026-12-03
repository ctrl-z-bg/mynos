# Boot to Shell

A platform game about MyNOS, written in Zeta, to learn Zeta from. The
same source builds the MSX1 and MSX2 cartridges and the ZX Spectrum
48K and 128K snapshots.

The machine has booted, but its shell did not start. You are a camel
(MyNOS is written in OCaml, and OCaml's mascot is a camel). Carry the
boot up from the bootloader, through the kernel, the IPC bus, the
packages and the services, to the shell's prompt. On the way:

- gather the packages;
- take root's key, which opens the shell's door;
- keep away from the kernel panics on the floor, the bugs, the
  segfaults and the garbage collector.

Controls: the cursors or a joystick move, SPACE jumps, UP and DOWN
climb a ladder.

## Building and playing it

```
zt build mynos.zt --target msx1 -o boot.rom      # also msx2
zt build mynos.zt --target zx48 -o boot.z80      # also zx128
```

Run the `.rom` in an MSX emulator (in MyNOS, the `msx` package) and the
`.z80` in a Spectrum one (`zxspectrum`). `--report` says how much ROM,
code and RAM the game takes on each machine.

## The files

A Zeta game is a folder. The file with the `game` line is the root, and
the other `.zt` files beside it are part of the game.

| File | What it holds | Read it for |
|---|---|---|
| `mynos.zt` | the game line, `rules`, the `hud`, the screens and the scene | how a game is put together |
| `art.zt` | tiles, sprites, the title's logo | text art; a build-time `fn` |
| `sound.zt` | the music (MML) and the sound effects | sound on the AY and the beeper |
| `level.zt` | the world of six rooms and the actors | the game's vocabulary: worlds, actors, movements |
| `tiles.txt`, `camel.txt`, `bug.txt`, `segfault.txt`, `gc.txt` | the pictures, one character a pixel | |
| `level.txt` | the six rooms, one character a cell | |

Every name is the whole game's: `level.zt` uses `pick_s` from
`sound.zt`, and `mynos.zt` uses `draw_logo` from `art.zt`, without
imports. (Had two of these files declared the same name, each would
have kept its own; from elsewhere, `art.NAME` reaches art.zt's.)

## A walk through the game

Read the files in this order. Their comments say what each construct
does; the sections of Zeta's documents are in brackets: SPEC and
LIBRARY in `packages/zeta/doc`.

1. **`mynos.zt`, top.** The `game` line names the four machines. Then
   come two declarations:
   - `rules` makes the score, the lives and two counters (LIBRARY
     L20);
   - `hud top` shows them on row 0, each redrawn only when it changes
     (L18).

2. **`art.zt`.**
   - Tiles and sprites drawn as text (SPEC B1, B2). The machines'
     colour limits decide the drawing: the MSX allows two colours in a
     row of 8 pixels, the Spectrum two in a cell. So every tile is one
     colour on black.
   - `when zx: sprites clash` (SPEC A10) is the one line that differs
     between the machines.
   - The logo is computed while the game is built: `logo_cells` is a
     `fn`, and only its result reaches the ROM (SPEC A4).

3. **`sound.zt`.**
   - Three songs in MML and five effects (SPEC B3).
   - The 48K has no sound chip, only a beeper. `music none on zx48`
     says so, and its effects become beeps by themselves.

4. **`level.zt`.** This is where Zeta's vocabulary does the work:
   - A `world` of rooms (LIBRARY L1). Its legend turns each character
     of level.txt into a tile with flags (`solid`, `platform`, `ladder`,
     `hazard`) and actions (`pickup`, `key`, `door`, `exit`, `spawn`,
     L17).
   - The camel is an `actor … platformer` (L12): walking, jumping,
     ladders, collisions, the tiles' actions and the room changes, in
     one line and no code.
   - The three enemies are a `moves` line and a `harms` line each (L22).

5. **`mynos.zt`, bottom.** The scenes run the game (LIBRARY L19):
   - `screen Title` shows the logo and the boot's log, one line at a
     time with `after N:`;
   - `scene Play` starts the world;
   - `screen Panic keep` writes the game over on top of the last room;
   - `screen Shell` is the end.

## Things to try

- Make the camel jump higher: `jump -4.5` in level.zt. Then make a
  platform of level.txt one row higher.
- Add a column of rooms. Widen every line of level.txt by a column of
  spaces and 32 characters (the rooms make a grid), then open a wall
  towards the new rooms.
- Give the bootloader a bug: put a `b` on its floor.
- Make the garbage collector faster: `every 2` instead of `every 3`.
- Change a tile in tiles.txt and see it on every machine.

## How it is tested

The comment lines at the top of mynos.zt (`# frames:`, `# keys:`,
`# expect screen:`…) are its scenarios. `zt test mynos.zt` builds the
game for each machine, plays the scenarios in an emulator and checks
what the screen shows: the title's log, the first rooms, the game over
(in the repository, the test suite `tests/zeta/run.sh` does the same).
