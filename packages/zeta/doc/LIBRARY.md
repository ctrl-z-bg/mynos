# Zeta, LIBRARY annex: objects, controllers, vocabulary, hardware

*Draft for SPEC v0.3 (2026-11-28; v0.2 was the first text, v0.3 closes the
gaps of the second round, `round2/`, validation notes, not in the
repository). It is the annex promised by §B5 and §B7: the APIs of the
library objects, of the controllers of §C5, of the behaviours of Part C
and of the hardware namespaces. It starts from msxdsl (GAMELIB §6, SPEC
§6–§7, `msxdsl/game/*.py`, `msxdsl/actors.py`) and from the gaps of the
reports in `validation/` (validation notes, not in the repository). The
choices the SPEC does not make, or that change msxdsl, have a number `Dn`
and are collected in §L25; L26 and L27 are new in v0.3.*

## L0. Conventions

**What zt builds** (checked form by form on 2026-12-02, mynos-3rsx.31).
This library describes the design, ahead of the compiler:
- **Not yet** marks a form zt does not build: zt refuses it with an
  error (a few, such as a `respawn:` method of one's own, are accepted
  and never called);
- **zt today:** says what zt does where it differs from the design;
- **Built so far:** says which part of a form is built.

A form without a mark is built.

### Costs

- **Unit:** Z80 T-states, `kT` = 1000 T. On MSX the M1 wait is included.
- **(m)** = measured by msxdsl in openMSX (C-BIOS MSX1 at 60 Hz, the MSX2
  objects on C-BIOS_MSX2), call and arguments included. **(s)** = an
  estimate of this annex, to be measured.
- The figures guide a design; a game's costs are measured: `zt profile`
  (T-states a frame by routine) and the scenarios' `# cost: N`.
  `zt build --report` prints the sizes and the files' order (the static
  estimate it once promised is in IDEAS.md).

| Machine | Clock | Frame | Notes |
|---|---|---|---|
| msx1, msx2 at 60 Hz | 3.58 MHz | 59.7 kT | ~15.9 kT of free VRAM after the interrupt (m) |
| msx1, msx2 at 50 Hz | 3.58 MHz | 71.6 kT | ~27.7 kT of free VRAM (m) |
| zx48 | 3.50 MHz | 69.9 kT | 50 Hz; RAM 0x4000–0x7FFF contended |
| zx128 | 3.55 MHz | 70.9 kT | 50 Hz |

### Declaring an object

```
object NAME = Type [variant](POS, name value, …) [bank N | bank auto]   # **zt today:** bank goes inside the (…)
object NAME = Type [variant](…):        # with a block: legend, `on …:`. **Not yet**
    …
world NAME = rooms SOURCE tiles T …:   # short form of World/BitmapWorld (D1); with cells IMG: **Not yet**
```

- **Arguments** by name, `name value` without `=` (§B5); a boolean is a
  word (`double`, `no double`). Build-only values: constants, assets,
  lists, a `proc`, actors.
- **Members:** `NAME.CONSTANT` (build and game), `NAME.field` (RAM,
  read-only unless *rw*), `NAME.method(…)`, `NAME.property` (build only:
  `level.spawns`). The interrupt halves (`vblank`, `split`, `present`) are
  installed by the runtime in the scenes that use the object (D2). `NAME.property`: **Not yet**.

### Assumed assets

The SPEC mentions maps (`blit x, y, MAP`, §B1) and cell sheets (§B5,
§C4), but does not declare them. Here they are used like this (D7):

```
map level = csv "level.csv" tiles sky_t [offset -1]     # or: txt "level.txt" (one character, one tile); offset: **Not yet**
image terrain = png "terrain.png" cells (16, 16)       # MSX2: a sheet of cells in bitmap
```

### Tile flags and actions

- **The library's flags** are `flags Tile: solid, ladder, hazard, pickup,
  platform`, bits 0–4. The game adds at most three flags of its own with
  `flags Tile += door, water` (D3). **Not yet:** the `flags Tile`
  declarations. **zt today:** a legend's flag the library does not know is
  the game's (bits 5..7, three at most).
- **`'.'` and `' '`** without an entry in the legend are tile 0 of the
  sheet, which is also `empty` (D60). **Not yet.**
- **The legend's actions** (pickup, key, door, exit, switch, say: §L17)
  do not use flag bits. Each tile has an action index in a separate
  256-byte table (D4). **zt today:** `key`, `door` and `exit` each take one
  of the game's flag bits. `switch` and `say`: **Not yet**.

| Flag | Who reads it | Effect |
|---|---|---|
| `solid` | controllers, `moves … walls`, `bounds` | blocks movement. **zt today:** `bounds` keeps to the arena or the screen, it does not read `solid` |
| `ladder` | `platformer` | one climbs up and down; no gravity |
| `platform` | `platformer`, `moves patrol` | solid only from above, when falling onto it |
| `hazard` | the controllers with `hurt` | calls `hurt(1)` of the actor that touches it. **Built so far:** for the world's hero only |
| `pickup` | (kept for msxdsl) | the same as the `pickup` action without effects |

### An actor's world (D5)

Controllers, `moves patrol`, `bounce walls` and `bounds` query a world
(`flags_at`), bound **at build time**: `on W` in the actor (`actor Hero
platformer on view …`), otherwise the game's only `world` or object with a
legend; with more than one it is an error that asks for `on W`. An actor
with several worlds has one copy of the controller per world (msxdsl's
`static` methods, `Hero_move__view`). **zt today:** `bounds` does not query
the world. `on W`: **Not yet** (zt has the actor option `world W`). Several
worlds: **Not yet** (one world a game).

### The frame of `run`, in detail

These are steps 4 and 5 of §A8:

| Step | Work, in this order |
|---|---|
| 4a | a pending respawn (§L21), with the screen off; upload of the pending room (`present`) or a step of the bitmap room change. **zt today:** the game calls `room_step()` itself |
| 4b | automatic step of the scrollers (`auto`) and of the road |
| 4c | `waves` on the rows that entered; squads in progress (**Not yet**); a `formation`'s march and emits (§L23, built 2026-12-03, after the scene's `update:`) |
| 4d | tile animations; `cycle`; `palette schedule`. `cycle` and `palette schedule`: **Not yet** |
| 4e | HUD: at most one changed entry (§L18), the letters of `say` |
| 4f | the rules' timers (delayed `over`, §L20) |
| 5a | for each actor, in order of declaration (§A1), for each live slot, not born in this frame, not at `OFF` and without `freeze` (which does not stop the `effect`s); for a `still` slot only state and animation: `life` count, behaviour (`update:`, or controller, `moves`, the scripts in order), `on step`, `on tile`, `emits`, `bounds`, `kill offscreen`. Right after the actor followed by `follow`, the view's step (§L4). `on tile`, `kill offscreen`: **Not yet** |
| 5a′ | `scrolls with view` conversion of all the slots; then the implicit drawing, in order of declaration (D54, D59) |
| 5b | declared collisions, in order of declaration: `harms`, `strikes`, `stomps`, `deadly` (D36); with `every n` only the slots with (slot + frame) % n = 0; then the scene's `on A hits B`. Nothing with `freeze`. `deadly`: **Not yet**; `stomps` (2026-12-04) is tested by A with its `harms` (§L21) |

- **Slots born in the frame:** a slot born in this frame starts at the
  next frame (D6).
- **The implicit drawing** (D54): every actor with a `sprite` and no
  `update:` of its own (written by hand) draws itself at step 5a′; an
  `update:` written by hand draws only with its `draw` statements (v0.6:
  an `update: pass` leaves the drawing to the scene). It draws with its `sprite`,
  the frame of the animation and the options of the `draw` line if it
  declares one. It is not drawn while it blinks (`blink`) or while it is
  out of view. With `freeze` and `still` it is drawn in its last pose.

### What of msxdsl changes form

| msxdsl | Zeta | Where |
|---|---|---|
| `Hud`, `HudLayer`, `BitmapHud`, `say/say_step` | the `hud` declaration | §L18 |
| `Body`, `TopDown` (components) | the controllers; the methods remain as building blocks in `update:` | §L11 |
| `Actor.play(Anim)`, `Anim([…], every=)` | `anim`, `anims` | §L11 |
| `SoftSprites` | `actor … soft … over page P` on top of a `Canvas` | §L9 |
| `palette.step/restart`, `PaletteFade` | `fade`, `palette schedule` (§B6, §C12) | §L23 |
| `World(pools=, hero=)`, `spawn_from_room` | automatic from the legend | §L1 |
| `actors.clear_all`, `actors.group` | `clear actors`, `clear actors of FILE`. **Not yet.** | — |
| `@proc(line=…)`, `@proc(interrupt=True)` with `view.vblank()` | implicit (D2) | — |
| `scenes.run` + `world.present()` | `run` | §A8 |
| `Aim(…)` written by hand | generated by `fire … at` | §L23 |
| `BitmapWorld(scroll="xy")`, `Scroller(axis="x", hardware=True)` | removed: they are MSX2+ (Part E) | — |

---

# Objects (§B5)

## L1. `World rooms`

Flip-screen rooms of 32 × (24 − `top` − `bottom`) 8×8 cells.

```
world level = rooms "rooms.txt" tiles rooms_t top 1:
    '#': brick solid
    'H': ladder ladder
    'o': coin pickup score 10, coins + 1, sound coin_s
    'b': spawn Bat
    '@': spawn Hero
    on room: if keys > 0: level.set_tile_at(…)   # set_tile_at: **Not yet**
```

### Sources

| Form | Contents |
|---|---|
| `rooms "f.txt"` | ASCII, one character per cell. The rooms of a row sit side by side, separated by a column of spaces; the rows are separated by an empty line |
| `rooms csv "f.csv"` | Tiled's CSV export, one large map; width and height multiples of the room. **Not yet.** |
| `rooms tiled "f.tmx"` | tile layer, object layer (type = name of the actor, properties = fields), tile properties (= flags and actions), `<animation>`. **Built so far:** the tile properties give the flags only |

### Arguments

| Argument | Type | Default | Meaning |
|---|---|---|---|
| `tiles T` | tiles | required | the sheet. The legend gives every character a name of T |
| `top N` | 0..23 | 0 | HUD rows above the room |
| `bottom N` | 0..23 | 0 | HUD rows below (D8). **Not yet.** |
| `cols N` | u8 | from the source | rooms per row of the grid. **Not yet.** |
| `start (rx, ry)` | | the room of `'@'` | the first room of `level.start`. **Not yet.** |
| `hero A` | actor | the singleton with a controller generated by `spawn` | who changes room and goes back to the entry. **Not yet** as an argument; the default **built** (2026-12-05: until then the first singleton the map spawns, the adventure kit's boss before its hero) |
| `keep A, B` | actors | none | pools that the room change does not empty (D11). **Not yet.** |
| `remember none` | | pickups, keys, doors, switches are remembered | the state of the rooms from one change to the next. **Not yet.** |
| `empty T` | tile | tile 0 (D60) | what takes the place of the pickups taken and the doors opened. **Not yet.** |
| `compress rle \| none` | | `rle` | the rooms' data in ROM. **Not yet.** |
| `animate T [t1, t2, …] every N` | | from Tiled | animation of a tile's patterns. **Not yet.** |
| `bank N \| auto` | | auto if ≥ 256 B | MegaROM: the bank of the rooms' data. **Not yet.** |

### Legend

| Line | Meaning |
|---|---|
| `'c': NAME [flag…] [action]` | the character `c` is the tile `NAME` of T, with those flags and that action (§L17) |
| `'c': [NAME [flag…]] spawn A [(field = v, …)] [once]` | a slot of A is born there at every entry into the room, on the tile NAME (`empty` without one), with those fields (constants). With `once` a slot born there and then killed (taken: an item, a boss) is not born again, remembered as a pickup's tile (`forget` brings it back). The hero is born from its `spawn` only with `start` and `enter`, never with `go_edge` (D61). **Built** (2026-12-05, msxdsl's adventure kit; tests/zeta/games/once.zt) |
| `NAME: [flag…] [action]` | with `csv` and `tiled`: by tile name. With `csv`: **Not yet** |
| a world of blocks | `tiles T = txt "f.txt" names "…" block 16`: each picture of the sheet a 16×16 block, its four tiles NAME, NAME/1, NAME/2, NAME/3 (top left, top right, bottom left, bottom right: msxdsl's World blocks, tiles 4b..4b+3). A world over such tiles has a character a block (rooms 16 wide, half as high); the legend's flags and actions belong to the block's four tiles; a pickup or a switch takes the whole block (each quarter becomes the same quarter of `empty`, or of the switch's T). **Built** (2026-12-05; tests/zeta/games/blocks.zt) |
| `on room: …` | runs at every change of room, after the decoding and the spawns and before the upload (D10). `set_tile_at` there writes only in RAM. **Not yet** for `set_tile_at` |

### Properties at build time

**Not yet** (none of this subsection is built). `level.nrooms`, `level.cols`, `level.rows`, `level.W` (32), `level.H`,
`level.spawns` (list of `(room, kind, x, y, props)`), `level.kinds`,
`level.cell(room, cx, cy)` (the tile), `level.bytes` (ROM of the rooms).

### In the game

| Member | Effect | Cost |
|---|---|---|
| `level.start` / `level.start(rx, ry)` | `forget` + `enter` of the starting room: the game begins in this world (`(rx, ry)` built 2026-12-02) | as `enter` |
| `level.enter(rx, ry)` | shows the room; the hero from the map; the pools emptied and reborn; `entry_x/y` recorded. **Not yet** (mynos-3rsx.31) | 23.9 kT (m) + `present` |
| `level.go_edge(e)` | the room beyond edge `e`; the hero at the opposite edge; the pools as in `enter`. **Not yet** (mynos-3rsx.31) | 23.9–28.3 kT (m) |
| `level.exit_edge(A) -> Edge` | `none/left/right/up/down`: the edge A is crossing. **Not yet** (mynos-3rsx.31; LANDFALL's base.zt writes its own) | 141–241 T (m) |
| `level.go(dx, dy)` | the neighbouring room, without moving the hero. **Not yet** (mynos-3rsx.31) | as `go_edge` |
| `level.leave` | pools and hero emptied, no sprites. It is implicit in a `go` towards a scene that does not use the world. **Not yet.** | ~1 kT (s) |
| `level.forget` | the remembered pickups and doors go back to their place | ~0.2 kT per 100 remembered tiles (s) |
| `level.flags_at(px, py) -> Tile` | flags of the tile under the pixel; 0 outside | 128 T (m) |
| `level.span_v(px, y0, y1)`, `span_h(x0, x1, py)` | OR of the flags of a column or of a row | 762 T (3 rows), 670 T (m) |
| `level.tile_at(px, py)` | the tile under the pixel | ~130 T (s) |
| `level.set_tile_at(px, py, t)` | room buffer + screen (RAM only if the upload is pending). **Built** (2026-12-06, Lamplighter's lanterns: zw_set_tile_at, the cell's code as `tile_at` gives it, 128 + the sheet's tile; not remembered across rooms; nothing outside the room). **Not yet:** the pending upload's case | ~300 T on MSX, ~400 T on ZX (s) |
| `level.set_block(px, py, b)` | the 16×16 block becomes tiles 4b..4b+3. **Not yet.** | ~1.2 kT (s) |
| `level.clear_column(px, flag)` | the tiles of the column with `flag` become `empty` (doors), remembered | ~3 kT (s) |
| fields | `rx`, `ry`, `cur` (u8), `entry_x`, `entry_y`, `pending` (bool), `edge` (the last one). `pending`, `edge`: **Not yet** | |
| constants | `ROOM_TOP` (= 8·top), `ROOM_BOTTOM`, `NROOMS`, `NONE LEFT RIGHT UP DOWN`. **Not yet.** | |

The hero's room change by its edges goes to the next room only when the
grid has one: beyond the grid the edge is a wall, the hero kept at x 0
or 255 − its box's width (D9; built 2026-12-06: until then a world of
one room loaded a room out of range when its hero walked off it).

`exit_edge` (msxdsl): `right` going right with the box beyond x = 256 −
w; `left` going left beyond 0 (x ≥ 248); `up` with the centre above
`ROOM_TOP + 2`; `down` with the centre below `ROOM_BOTTOM`. Beyond the
grid the edge is a wall (D9). **Not yet:** zt loads a room out of range.

### Room change in two frames (msxdsl's semantics)

| Frame | MSX1, MSX2 | ZX 128K | ZX 48K |
|---|---|---|---|
| N, step 5 (the hero's controller) | `exit_edge` → `go_edge`. The screen goes off; the RLE room is decoded into the buffer in RAM (20.3 kT, m); the remembered tiles are applied; `on room` runs; the pools are emptied and reborn (3.3 kT, m); the hero goes to the opposite edge and `entry_x/y` is recorded; the sprite list is emptied | the same | the same |
| N+1, step 4a | `present`: upload with the screen off (`outi`, 16.9 kT, m), then the screen comes back on. Collisions see the new room already from frame N | the room is drawn on the shadow screen (bank 7, ~115 kT, s); the actors stay still for two frames; then the swap (port 0x7FFD, bit 3) at the start of the frame | the attributes go to black (768 B, ~16 kT, s); then the bitmap; then the attributes: two frames of black (D12) |

No frame shows an old room. An MSX frame with a room change costs about
twice a normal frame: Castle does not drop frames (m).

### Machines

| | MSX1 | MSX2 | ZX |
|---|---|---|---|
| Screen | screen 2: patterns and colours in three banks | screen 4 (screen 2 with sprite mode 2) | bitmap cells + attributes |
| Colours of a tile | two per row | two per row | two per cell, an ink and a paper; more colours are an error that names the tile (D13) |
| RAM | buffer of 32·H bytes (736 with `top 1`) | same | same, plus a copy of the attributes to erase the sprites |

On the 128K the room change uses the second screen (bank 7, kept at
0xC000): the code must end below 0xC000. When it does not, the compiler
builds again without it, and the rooms change as on the 48K (the world's
attributes black while it is drawn); `--report` says so, and the code
may go to 0xFDFD. (A code past the memory with the second screen counts
as past 0xC000: 2026-12-05, the adventure kit on the 128K, whose
assembly failed first and was not built again.)

## L2. `BitmapWorld rooms` (MSX2 only)

**Built** (2026-11-30, for Ruins of Ixtal), with another form than the
one below: `object W = BitmapWorld(rooms "rooms.csv", cells IMG, flags
"terrain.csv", palette P, top T, bottom B, page P0, fade N, spawns
"spawns.csv", pools [A, B])`. Written in Zeta by the library
(lib.ml, as `Aim`): the rooms (16 × ROWS cells, side by side in the CSV)
in ROM, the room in RAM, `show_room(rx, ry)` (blocking: display off,
both pages), `change_room(rx, ry)` and `room_step()` once a frame (fade
out, the room drawn 12 cells a frame with the display off on both
pages, fade in; `phase` LEAVING, DRAWING, ENTERING), `load_room`,
`flags_at`, `tile_at` (255 outside), `span_v`, `span_h` (the topdown's),
`set_tile_at` (both pages), `draw_cell`, `cur`, `rx`, `ry`, `loaded`,
`front`, `back`, the cells by name (`W.chest`, from the CSV's `name`
column), `W.hero_room`, `hero_x`, `hero_y` (the spawns' hero), and the
spawns of the room into the pools at its loading. Built too (2026-12-01,
for LANDFALL's Base): msxdsl's fades (`fade N` palettes each way, the
start one left out: `fade_to`; `W.fi = W.FADE` after `change_room` for no
fade out), `fade_out F`, `fade_in F` (`fade(A, B, n)` tables),
`cells_per_frame (a, b)`, `pages` reset to 2 by `change_room` (1 draws the
front page only, 3 the `spare` too: a soft sprite's clean page, which
`set_tile_at` draws as well; nothing drawn in the `loaded` frame),
`ROOM_TOP`, `ROOM_BOTTOM`, `bank N` (the rooms' map and the world's
procs in that bank), the room copied with LDIR. Not built: the legend's
actions (pickups, exits), `on room`, `remember`, `cells_per_frame` at 50
Hz (a, the 60 Hz count, on both), `double` off, `mode 8`
(tests/zeta/games/bworld.zt).

**Built** too (2026-12-05, msxdsl's adventure kit's MSX2 game,
mynos-3rsx.51.10): the world's own form, `world W = rooms "f.txt" cells
IMG [top T] [lines L] [bottom B] [fade N] [palette P] …` with a legend
by character, as a world of tiles (the same rooms file: 16 characters a
room, ROWS lines; the image's `names "a b …"` name its cells): the flags,
`pickup`, `key C`, `door opens with C` (whole, across the rooms' edges),
`switch [becomes T]`, `exit`, `hazard`, the spawns on a cell with fields
and `once`, the cells remembered (a bit each), `on room`; `start` (the
sheet loaded at page 2 once, the hero from the map, the first room
through a fade in), the hero's edges (the topdown's exit margin) into
`change_room` (fade out: the hero's input off; the room loaded, the
taken cells patched, its spawns, the hero at the opposite edge; drawn
with the actors still; fade in); the game's screen is screen 5 from the
start. The same members as Ixtal's form. Written by lib.ml in Zeta over
the same core as Ixtal's. Only a topdown hero for now
(tests/zeta/games/broomsd.zt). One declaration for every machine: `world
W = rooms "f.txt" tiles T top N` where T is an image on the MSX2 (`when
msx2: image T = png … names …`, tiles elsewhere) is this world, its `top`
and `bottom` in rows of 8 lines, 192 lines (adventure.zt). Its `hud top:`
is drawn in the bitmap (L18).

Rooms of 16×16 cells from an `image` sheet, drawn with HMMM, with palette
fades.

```
world ruins = rooms csv "rooms.csv" cells terrain bottom 20 fade 8 spawns csv "spawns.csv":
    wall: solid
    chest: pickup gems + 1, sound gem_s
    altar: exit if gems == 7: go Ending
```

`cells IMG` instead of `tiles T` chooses `BitmapWorld` (D1). A room is 16
× (lines − `top` − `bottom`) // 16 cells: 13 at 212 lines, 12 at 192 or
with `bottom 20`.

### Arguments

| Argument | Default | Meaning |
|---|---|---|
| `cells IMG` | required | sheet of 16×16 cells; the runtime loads it into `image_page` at `image_y`. **Not yet:** the game loads the sheet |
| `page P` | 0 | the first page shown |
| `double` | yes | double buffer (pages P and P+1); the software sprites need it. **Not yet.** |
| `lines 212 \| 192` | 212 | |
| `top N`, `bottom N` | 0 | HUD strips in pixels |
| `image_page P`, `image_y Y` | 2, 0 | where the sheet is. **Not yet.** |
| `fade N` | 8 | fade steps to black and back, generated from the scene's palette; `fade 0` is a hard cut |
| `fade_out F`, `fade_in F` | | explicit fades (`fade F = A -> B in n`, §B6) |
| `cells_per_frame (a, b)` | (12, 16) | cells drawn per frame at 60 / 50 Hz |
| `mode 5 \| 8` | from the scene's screen | screen 5 or screen 8 |
| `spawns csv "f.csv"` | | lines `room,kind,x,y[,fields]`, in addition to the legend's `spawn`s. **Built so far:** without the fields |
| `hero`, `keep`, `start`, `remember`, `empty`, `bank` | | as in L1. **Not yet**, except `bank` |

### Room change (non-blocking, msxdsl's `change_room` + `room_step`, called at step 4a; **zt today:** the game calls `room_step()`)

| Phase (`ruins.phase`) | What happens | Actors | Cost (m) |
|---|---|---|---|
| `LEAVING` | one step of `fade_out` per frame | they move; the hero gets no input; exits off. The hero's input off: **Not yet** | 1.25 kT per frame |
| `loaded` frame | screen off; the room in RAM; `on room` runs; the pools are reborn; the hero at the opposite edge. **Not yet** for the hero | | 5.4 kT |
| `DRAWING` | `cells_per_frame` cells per frame in the front page, then in the back one and in the `spare` | still, because the screen is off (D14) | 31.6–34.0 kT (12 cells at 60 Hz), 42.6–45.1 kT (16 at 50 Hz) |
| `ENTERING` | screen on; one step of `fade_in` per frame | they move; the input comes back | 1.25 kT per frame |

With 8-step fades, a single page: 8 + 1 + 16 + 8 = 33 frames at 60 Hz (msxdsl's count: until 2026-12-01 Zeta wrote 9 palettes a fade). Ixtal
does not drop frames (m).

### In the game

| Member | Effect |
|---|---|
| `start`, `enter`, `go_edge`, `exit_edge`, `leave`, `forget` | as in L1, with the non-blocking phase. **Not yet.** |
| `change_room(rx, ry)` | starts a change towards any room |
| `show_room(rx, ry)` | blocking: ~717 kT, 12 frames (m). Only in the `enter` of a scene |
| `flags_at`, `tile_at`, `span_v`, `span_h` | as in L1, in screen coordinates |
| `set_tile_at(px, py, t)`, `set_block` | RAM + both pages + `spare` if needed. `set_block`: **Not yet** |
| `refresh(px, py, w, h)` | redraws the cells under a rectangle. **Not yet.** |
| `vram_y(py) -> u8` | the VRAM line of a line of the screen. **Not yet.** |
| `blit`, `blit_t`, `fill`, `restore` | those of the `Canvas` (L9). **Not yet.** |
| fields | `phase`, `changing` (bool), `loaded`, `draw_pages` (rw), `spare`, `front`, `back`, `rx`, `ry`, `cur`. `changing`, `draw_pages`: **Not yet** (zt has `pages`) |
| constants | `LEAVING`, `DRAWING`, `ENTERING`, `ROOM_TOP`, `ROOM_BOTTOM`, `ROWS` |

**On MSX1 and ZX** it does not exist. The error proposes `world … tiles T`
under `when not msx2:` (D15). The error's proposal: **Not yet**.

## L3. `BitmapWorld scroll` (MSX2 only)

**Built** (2026-12-01, for LANDFALL's Descent), as `object W =
BitmapScroll(map "f.csv", cells IMG, flags "t.csv", page 1, bottom 24,
hud_y 212, hud_page 0, lines 212, bank B)`: msxdsl's
BitmapWorld(scroll="y", bottom=n) written in Zeta (lib.ml) with its
interrupt halves in runtime/bwscroll.asm (msxdsl's asm and timing): map
rows of 16 cells, row 0 the top; `scroll_to(y)`, `step(dy)` (one HMMM of
the row ahead), `flags_at`, `tile_at`, `vram_y`, `refresh(px, py, w, h)`,
`world_y`, `LASTPX`, `VIEW`, `HEIGHT`; the HUD strip under the view shown
by the line interrupt from hud_page's lines hud_y.. (R#2, R#23 in the
blanking before line VIEW). Built too (2026-12-05, Archipelago): screen
5 (`screen bitmap16`, the cells an image of a palette): the same
routines. Not built: a strip above, no strip,
the `auto` scroll, the legend's actions.

A vertically scrolling bitmap world. The page of 256 lines is a ring of
16 rows of the map, R#23 = `world_y & 255`, and nothing is ever copied.

```
object sky = BitmapWorld scroll(delta_map, cells cells_t, mode 8, bottom 24, auto -1):   # **Not yet**
    reef: solid; gun: spawn Gunboat
```

| Argument | Default | Meaning |
|---|---|---|
| POS | | a `map` of rows of 16 cells; row 0 is the top (the end of a vertical shooter). **zt today:** `map "f.csv"`, a CSV file, not a `map` |
| `cells IMG` | required | |
| `page P` | 1 | the page that scrolls. It cannot hold the sprite tables (page 0, lines 232+): with `page 0` the runtime moves them. The move: **Not yet** |
| `image_page`, `image_y` | 2 in screen 5, 0 in screen 8; 0 | **Not yet.** |
| `mode 5 \| 8` | from the scene | **Not yet.** |
| `top N`, `bottom N` | 0 | HUD strips (8..40, multiples of 8) above and below the view, with the split |
| `hud_page P`, `hud_y Y` | the sheet's page, 212 | where the lines of the strips come from. **zt today:** the default `hud_page` is 0 |
| `auto d [every n]`, `follow A …` | | §L4. `follow`: **Not yet** |
| `bank N \| auto` | | the map and the methods |

| Member | Effect | Cost (m) |
|---|---|---|
| `start` / `start(y)` | draws the view; `start` without an argument starts from `LASTPX` (the bottom of the map). **Not yet** (zt has `scroll_to(y)`) | 0.85–0.88 MT |
| `step(dy) -> u8` | dy = −1 goes up (default), +1 goes down; 1 = moved, 0 = at the end. Each pixel draws one cell of the row about to enter. **zt today:** `dy` has no default | 1.3 kT per frame, constant (HMMM: 2.2 kT of VDP, 4.2 kT in screen 8) |
| `hide` / `hide(page)` | leaves the world (title): scroll and split stopped, R#23 = 0, page shown whole. **Not yet.** | |
| `flags_at`, `tile_at`, `set_tile_at`, `refresh`, `vram_y` | in screen coordinates. `set_tile_at`: **Not yet** | |
| `screen_y(wy) -> u8` | for the `scrolls with view` actors. **Not yet.** | ~150 T (s) |
| `vblank`, `split` | implicit (D2) | 0.33 kT; 1.8–1.9 kT per split |
| fields | `world_y` (u16), `active`. `active`: **Not yet** | |
| constants | `LASTPX`, `SPLIT`, `ROOM_TOP`, `ROOM_BOTTOM`, `OFF`, `GONE`. `SPLIT`, `ROOM_TOP`, `ROOM_BOTTOM`, `OFF`, `GONE`: **Not yet** | |

## L4. Scrollers: the common part

All the scrollers (L5–L7) and `Road` (L8) have these things in common.

| What | Semantics |
|---|---|
| collision | with a legend (by tile name: only flags and `spawn`, D11) or `flags {T.rock: solid, …}`: `flags_at`, `span_v`, `span_h` in screen pixels, on the view of the **next** frame. In the frame in which `step` gives 1, the actors fixed to the ground move with the scenery and the tiles under them are already the new ones. **Built** (2026-12-04, the horizontal scrollers, msxdsl's platformer kit's spawn table): `spawn A` in the map's legend (`'w': spawn Walker`, `'c': T spawn A` on tile T, else the map's `empty`): each such cell is born, `spawn A(x, y)`, once a frame in the scenes, as its column comes into the view the next frame shows (x its screen pixel then, y its row's line; nothing if A's pool is full), the scene's start back to the first (tests/zeta/games/mapspawn.zt); on the vertical ones **not yet**. **Built** (2026-12-03) on the sheet: `tiles T = txt … names "grass tree …" flags {tree: solid \| rough, grass: rough}` (png too): the library's flags, and the game's own (bits 5, 6, 7 in the order they first appear) |
| progress | `progress() -> u16` (tiles travelled towards the end after `start`: upwards or to the right), `remaining()`, `at_end()`; a few tens of T (msxdsl-u9x) |
| course | `length` (the map's rows), `shown_top()` (the first map row of the view shown; `atop` the next frame's, a row on from a step's completion: the actors that `scrolls with` the view move with the one shown); with `waves` on it, a Road's `at()`, `row_at(y)`, `row_y(t)` (§L8, §L23). Built 2026-12-04 |
| `start` / `start(pos)` | the first view (vertical: the bottom of the map; horizontal: column 0; with `checkpoints`, that of the first one); resets `progress` and brings the `waves` cursor to the first record in the direction of the `waves` (`down`: the first with `row` ≥ the top). **zt today:** with `checkpoints` too, `start` shows the map's bottom. **Not yet:** `start(pos)` (`show(top)` instead), the `waves` cursor |
| `auto d [every n]` | `step(d)` at step 4b every n frames, until `at_end`; `view.stop`, `view.go` (D17). **Built so far:** in a game with scenes; in a game without scenes **not yet** |
| `follow A margin (m0, m1) [max n]` | the view keeps A's y (or x) between m0 and m1 pixels, at most n pixels per frame (default: one step; one row on the cell scrollers). It runs at step 5a right after A's behaviour, and moves A by the view's real step; the other actors are converted at 5a′ (D17, D59). On axis x (2026-12-04): A's x kept between m0 and m1 (msxdsl's platformer camera: `margin (0, 112)`), the view stepping right or left, A moved back by the step on the frame its scenery moves (tests/zeta/games/hfollow.zt) |
| `checkpoints TAB [kind K]` | the records of TAB (with `row`, `x`; of kind K) in row order, for `respawn checkpoint` (§L21): field `check` (u8, the last one passed). **Built so far:** CP a list of `(row, x)` on the vertical scrollers; `kind K`, axis x and the link to `respawn checkpoint` **not yet** |
| `poke(c, r, t)`, `blit(c, r, MAP)` | write into the table or ring shown, at row r of the map if it is inside; the map in ROM does not change, and when the row comes back in its own content returns. On MSX2 `Scroller hardware` goes through page 1 of VRAM. ~250 T per cell (s). **zt today:** `poke(c, y, t)` at row y of the view shown, on the MSX only, not on axis x nor `Scroller smooth`; `blit` **not yet** |
| `screen_y(wy) -> u8`, `screen_x` | actors in world coordinates: `OFF` (214) out of view, `GONE` (215) beyond one screen (§L22). **Not yet** here: `screen_y` only on `Scroller hardware` (L7), `screen_x` nowhere |
| `bank N \| auto` | map, flags and methods in bank N; `vblank`/`split` in bank 0; `auto`: only the map |

## L5. `Scroller cells` (all machines)

Character scrolling on two name tables. The one behind is filled `chunk`
bytes per frame and swapped in the VBLANK when it is complete.

```
object view = Scroller cells(level, rows 23, top 1)              # vertical
object cave = Scroller cells(cave_map, axis x, top 1, frames 8)  # horizontal
```

| Argument | Default | Meaning |
|---|---|---|
| POS | | `map`: vertical, exactly 32 wide; horizontal, `rows` high and ≥ 32 wide (≤ 64 KB) |
| `axis y \| x` | `y` | |
| `rows N` | 24 − `top` − `bottom` | rows of the view |
| `top N`, `bottom N` | 1, 0 | HUD rows, copied at every swap |
| `chunk N` | 92 (vertical) | bytes filled per frame |
| `frames N` | 8 (horizontal) | frames per step (instead of `chunk`) |
| `auto`, `follow`, legend, `bank` | | §L4 |

| Member | Effect | Cost (m, MSX1) |
|---|---|---|
| `step(d) -> u8` | d = −1/+1/0 (vertical: −1 goes up in the map). 2 = swap done (the view has moved by one row), 1 = back table complete (move the actors fixed to the ground now), 0 = otherwise | vertical ~3 kT per frame; horizontal 3.9 kT (`frames 8`), 6.8 kT (`frames 4`) |
| copy of the HUD at every swap | automatic | 2.4 kT (vertical); 3.0 kT per row (horizontal) |
| `row_tile(x, y)`, `col_tile(x, y)`, `tile_at(px, py)` | the tile under a cell or a pixel of the view shown | |
| `flags_at`, `span_v`, `span_h` | §L4 | horizontal ~230 T, 680 T, 630 T |
| fields | `top` / `left`, `atop` / `ahead_x` (the view of the next frame), `phase_x`, `shift` (the pixels by which the scenery moves in the next frame), `world_y` / `world_x`, `front`. **Not yet:** `world_y`, `shift` on axis y. Built (2026-12-04): `ahead_x`, and `phase_x` on a smooth map (ahead_x & 7: a tile's left edge on the screen is at 8k − phase_x; the platformer's walls use it) | |

**ZX (D18, corrected in v0.3: D62).** *zx128*: the screens of banks 5 and
7 act as name tables; the one behind is filled `chunk` cells per frame,
swap with port 0x7FFD. A step of 23 rows is 736 cells (~6.6 KB, ~110 kT
at ~150 T per cell, s): with the default `chunk 92` (~14 kT per frame) it
completes in 8 frames, so the view moves by one row every 8 frames, ~1 px
per frame. Faster means fewer `rows` or a larger `chunk` (a warning from
`--report` when `follow … max` asks for more: IDEAS.md).
*zx48*: a single screen; the step redraws the view behind the beam,
~115 kT for 23 rows (s), a frame that lasts two; fewer `rows`, less cost
(the "reduced window" of §B5). The sprites are drawn on the screen shown
and erased by redrawing the cells from the map.

**Built** (2026-11-29, MSX1, vertical): `map M = txt "f.txt" tiles T:`
with a legend of tiles and flags (rows of 32 characters, as many as the
map has), `object view = Scroller cells(M, rows R, top N, bottom N,
chunk C)`; `view.start` (the tiles loaded, the view at the map's
bottom), `view.show(row)`, `view.step(d)`, `tile_at(px, py)` (the view
shown), `row_tile(x, y)`, `flags_at(px, py)`, `span_v`, `span_h` (the
view of the next frame), `progress()`, `remaining()`, `at_end()`,
`top`, `atop`, `ROWS`, `TOP`, `LAST`. The two name tables are 0x1800 and
0x1C00; NAMBAS follows the one shown, so `text` and the HUD write
there, and the rows outside the view are copied across at each swap.
One scroller a game, and not with a world. On the Spectrum (zx48 and
zx128 alike, one screen): the steps count the MSX's bytes (the same
frames on every machine), and at the swap the view is redrawn on the
screen shown, only its cells that changed (the world's zw_rows), the HUD
untouched; that frame lasts two (tests/zeta/games/scroll.zt: 15.1 kT a
frame on average, the swap over 70 kT; the MSX1 6.1 kT, at most 13.7).
Built too (2026-11-30, Sky Raid): `map M = csv "f.csv" tiles T` (rows of
32 tile numbers, the legend optional: `NAME: flags`), `map_at(c, row)`
(the map's tile), and on the MSX `vaddr(c, y)`, `poke(c, y, t)`,
`put(T, c, y, n [, from])` (n bytes of a ROM table) and `refresh(y, n)`
in screen rows of the table shown (L7's API: one source for both
scrollers), `front`, `state` and `filled` (the step's progress: Sky
Raid's water ripples halfway through a fill, as msxdsl's). `axis x`
(MSX1; msxdsl's HScroller without the smooth maps, runtime/hscroll.asm):
the map as high as the view and 32 or more columns wide (`txt` or
`csv`), `frames N` or `chunk` (whole rows a frame, 8 frames a step by
default); `start`, `show(left)`, `step(dx)`, `left`, `world_x`, `shift`,
`col_tile`, `tile_at`, `flags_at`, `span_v`, `span_h`, `progress()`,
`remaining()`, `at_end()`, `WIDTH` (tests/zeta/games/hscroll.zt). `auto
d [every n]` (in a game with scenes: before the scene's update, in the scenes only, not the screens; `view.stop`,
`view.go`, `view.moved` the step's result) and `follow A, margin (m0, m1)`
(vertical: right after A's behaviour a step toward the margins, A moved
by the view's real step: a row on the cells, a pixel on the hardware;
tests/zeta/games/autoscroll.zt, follow.zt). Built too (2026-11-30):
`follow … max n` (the hardware scroller: up to n pixel steps a frame;
followmax.zt), `actor A … scrolls with VIEW` (every live A moved with the
scenery after the view's step, by `auto` or `follow`; carry.zt),
`checkpoints CP` on the vertical scrollers (CP a list, or a const's, of
`(row, x)` in the travel's order; `view.check`, `view.reach(py)`, called
after `follow`'s step with the followed actor's feet, `view.restart`,
`view.check_x`, `view.check_y`; checkp.zt), axis x on the Spectrum
(hscroll.asm's machine, the view redrawn from the map's columns at the
swap as the vertical's) and the cells on the MSX2 (both axes: the second
name table at 0x0800, in the second pattern bank, the screen in one
pattern bank while the view is shown, msxdsl's: every sprite pattern
free, bank 0's patterns and colours on the three thirds, so `ink …
third N` then shows the first third's; at a change of scene the three
banks come back, 2026-12-05,
platformer.zt; hscroll.zt and scroll.zt run on msx2), `bank N` on the MSX's
MegaROM (the map, the flags and the routines that read them in bank N,
through trampolines; hwbank.zt), the smooth maps (L6). On the Spectrum
`bank N` is the MSX's MegaROM bank and is ignored: the map stays in the
program's memory, as `megarom` is the MSX's only (2026-12-02,
scrollbank.zt: one source for the MSX2 and both Spectrums). Built
too: `bank auto` (mynos-3rsx.27). The 128K's second screen for the
vertical view (2026-12-01): bank 7 at 0xC000 (the program under 0xC000,
else one screen as before), the next view drawn on the hidden screen a
few rows each frame of the step (its cells compared with that screen's
own map), at the swap the rest, the sprites off, the rows outside the
view copied across, the maps moved over and the screen shown at the next
interrupt: tests/zeta/games/scroll.zt 26.5 kT a frame on average, the
swap's at most 65.7 kT, inside the 128K's 69.9 (one screen: 13.5 kT, the
swap's frame lasting two). Axis x too (2026-12-02): the next view, a
column on, drawn on the hidden screen a few rows each frame of the step
(the map's rows ZSX_W apart), at the swap the rest: hscroll.zt 13.8 kT a
frame, the swap's 50.4 kT (one screen: the swap's frame lasting two,
69.9 kT).

## L6. `Scroller smooth` (MSX1, MSX2)

Horizontal scrolling in steps of 8/`steps` pixels, on pairs of
pre-shifted tiles (msxdsl's `Tilemap.smooth_scroll`, Skyline).

```
object cave = Scroller smooth(cave_map, steps 4, top 1, frames 4)
```

| Argument | Default | Meaning |
|---|---|---|
| `steps N` | 4 | 2, 4 or 8: pixels per step = 8/N |
| `clash fg` | | a pair's row that needs a third colour painted with the commonest other (msxdsl's `clash="fg"`); without it an error naming the pair |
| `parallax T / d` | | the far layer: tile T (d 2, 4 or 8; `parallax T` is `/ 2`) moves at 1/d of the scroll |
| `stages (M2, …)` | | more stages: maps as large as the first, each with its own tiles; with `bank N` (stage k in bank N + k) |
| `frames`, `chunk`, `top`, `bottom`, legend | | as in L5 (x axis) |

The compiler generates the map's tile pairs (beyond 256 patterns: an
error that counts them). 8.3 kT per frame with `frames 4` (m; ~6 since
2026-12-05: the row's fill unrolled by 8, 31 T a byte for 42); `sub`
(0..steps−1) is the phase; API of L5; the flags of a pair are those of the
left tile. On ZX it does not exist: the error proposes `Scroller cells`.

**Built** (2026-11-30, MSX1 and MSX2): `object V = Scroller smooth(MAP,
steps N, top T, frames F)`, the members of axis x (L5) and `sub`,
`STEPS`; the pairs from pattern 128 (more than 128 patterns: an error
that counts them and names the steps that fit), msxdsl's colour rule for
a pair's rows (a's background kept, a third colour an error);
tests/zeta/games/smooth.zt. Built too (2026-12-04, msxdsl's shooter_x):
`clash fg`; the pairs at the **top** of the patterns (256 − steps × P to
255), the other tiles (a hud's) from 128 below them, an error if they
meet (the pairs from 128 drew the shooter's boss bar and lives over
with the cave); `auto` (L5) and the waves on it (L23,
tests/zeta/games/shooter_x.zt).

**Built** (2026-12-05, mynos-3rsx.53.1.3): `parallax T / d`, the far
layer. T beside itself is a pair of its own, whose pattern is T rolled:
at each step (and at `start`/`show`) the pair's pattern in the block of
patterns shown is written again, rolled by (world_x / d) mod 8 pixels
(its 8 rolls a table, 8 bytes in each of the three banks, one with a
single bank, ~1.1 kT a step); T beside another tile is its background, so
the far layer shows only among T's (stars, a far wall: sparse art, whose
edges then need no care). tests/zeta/games/parallax.zt.

**Built** (2026-12-05, mynos-3rsx.53.1.6): `stages (M2, …)` with `bank
N`, a game's levels on one scroller. Each stage's map is as wide and as
high as the first's and has its own tiles, flags, pairs (as many as the
stage with the most: the others repeat their first) and far tile (its
pair first in every stage); each stage's data lie the same in its bank
(N, N + 1 …: its labels renamed and asserted at the first's addresses).
The scroller's routines are in page 1, and the trampolines that call
them map the stage's bank (rv_sbank); `view.stage(k)` (0 the first)
chooses it, then `view.start` loads its tiles and shows it; `view.STAGES`.
tests/zeta/games/stages.zt. Fixed on the way: a smooth map's pairs read
their tiles as if the tiles began at pattern 128 (a map on a second
`tiles` drew the first's).

## L6b. `PixelScroll` (ZX Spectrum 128K)

Built (2026-12-06, mynos-3rsx.53.4.1; runtime/zxpix.asm,
tests/zeta/games/pixscroll.zt): a horizontal view scrolled 2 pixels at a
time on the 128K's second screen, without flicker.

```
object view = PixelScroll(maps ["l1.csv", "l2.csv"], banks [1, 3], tiles "tiles.png",
                          rows 16, top 4, colours [5, 5, …], flags "flags.csv")
```

| Argument | Meaning |
|---|---|
| `map "f.csv"` | rows of tile numbers (0..255), 17 or more across: one level, its tables in the program |
| `maps ["f.csv", …] banks [N, …]` | a level a map, each one's tables in a RAM bank of the 128K (1, 3, 4, 6), copied out at its start; the maps as high as one another |
| `tiles "f.png"` | a sheet of 16 x 16 tiles, 1 bit: a pixel is ink when opaque and light (Kenney's 1-Bit packs) |
| `rows N` | the view's rows of 8 pixels (default: the map's, twice its rows of tiles) |
| `top N` | its first character row (even) |
| `colours [a, …]` | an attribute a row (bands: a horizontal scroll keeps them); default 7 |
| `flags "f.csv"` | columns `tile`, `flags` (solid 1, ladder 2, hazard 4, pickup 8, platform 16) |

How: at build time the map's tiles are cut into 8 x 8 cells; each
horizontal pair of neighbouring cells gets an id (at most 255; the pairs
that look the same at every phase, the sky and the solid ground, first),
each pair's image at the phases 0, 2, 4, 6 ((a << s) | (b >> 8 − s), line
by line), the images deduplicated. `start(level, x)` copies the level's
tables into bank 7 above its screen (0xDB00: a phase's two pages of
addresses; its pair map from 0xE300, its images after it, up to 0xFDFC;
bank 7 is kept at 0xC000, the program under it) and its map of tiles
into RAM, colours the view's rows on both screens and draws it on each.
Then each `flush sprites` (the scenes' loop, or `main`'s) draws the view
at `x` on the hidden screen, only the cells whose pair changed, or that
are not uniform when the view moved (a shadow a screen of the pair each
cell shows), ORs the display list's sprites on it (`zx_spr`, moved there
by `ula.draw_to`; only those wholly inside the view's rows: the HUD's rows
are never drawn again), marks their cells stale in that shadow, and posts the
screen; the frame interrupt shows it (port 0x7FFD bit 3). A flush while a
screen waits to be shown draws nothing. Text and the HUD go on both
screens (`ula.draw_to`).

| Member | Effect |
|---|---|
| `start(level, x)` | the level's tables, the colours, the view at x on both screens; the drawing on |
| `stop()` | the drawing off (a screen between levels: the runtime's flush would draw the view on it), screen 5 shown |
| `scroll_to(x)` | the view's left edge at map pixel x (made even), drawn at the next flush |
| `tile_at(px, py)`, `flags_at(px, py)`, `span_v(px, top, bottom)`, `span_h(left, right, py)` | the tiles under the screen's points (py from the screen's top): a controller's `world view`, whose bodies stop at the tiles' edges of 16 pixels (16k down, 16k − (x & 15) across; 2026-12-17, mynos-3rsx.53.4.5: they stopped at 8, landing half a tile into the ground) |
| fields | `x`, `phase_x` (x & 7: an 8 x 8 cell's edge on the screen at 8k − phase_x), `level`, `lastx` (the level's last x), `tw` (its tiles across) |
| constants | `ROWS`, `TOP`, `TH`, `LEVELS`; tables a level: `WS`, `TWS`, `LASTXS`, `PAIRS`, `IMAGES`, `NUS` |

Cost (s, pixscroll.zt): ~56 T a cell kept, ~310 T a cell drawn; a view
of 16 rows over Kenney's sky and ground 57 kT a drawing (two frames at
25 Hz: `tick every 2`). Not built: `follow`, `scrolls with`, the map's
spawns (the game moves its actors by the view's step), the 48K.
Moonbolt (tests/zeta/games/moonbolt.zt) plays three levels with it.

**The 128K's data banks** (2026-12-06, mynos-3rsx.53.4.3): `const T: rom
… = … bank N` on the zx128 (N 1, 3, 4, 6) puts the table in RAM bank N
(the snapshot's), with bank 7 kept at 0xC000 and no code banks; the code
does not read it: `zt_bank_copy` (A the bank, HL the table, DE the
destination, BC the bytes; through a buffer of 256 under 0xC000, the
interrupts off) copies it out, the asm naming it `far_t_T` (a bank's
table named by the home only to be copied). A game whose program passes
0xC000 with bank 7 kept is built again with its sprites pre-shifted in
4 positions (even x).

## L7. `Scroller hardware` (MSX2 only)

**Built** (2026-11-30, Sky Raid's MSX2): msxdsl's HWScroller as the
runtime's routines (runtime/hwscroll.asm), its timing constants as
msxdsl measured them; `object view = Scroller hardware(M, rows R, top T,
bottom B)` (`top + rows + bottom = 24`); `start`, `show(top)`, `hide`,
`step(dy)`, `sub`, `top`, `remaining()`, `progress()`, `at_end()`,
`tile_at`, `flags_at`, `map_at`, `vaddr(c, y)`, `poke(c, y, t)`, `put(T,
c, y, n [, from])`, `text(c, y, s)` (into the ring, VRAM page 1),
`refresh(y, n)`, `ROWS`, `TOP`, `LAST`; `tiles()` (a road's, L8).
Built too (2026-12-01): two Scroller hardware in one game (Caves' shaft
and Run's road): the second one's routines a renamed copy (zhb_*), each
in its bank; the frame interrupt calls each one's vblank, the line
interrupt tries both splits; at a scene's enter both stop, its `show`
starts one (msxdsl calls a scroller from its scene's vblank). The frame interrupt's half
(`vblank`) is called before the game's `on vblank`, the split is
installed on H.KEYI at `SPLIT` (R#19 = SPLIT − 2), and `wait frame`
waits for the frame counter (a line interrupt wakes `halt` too). Not
built: `ring A`.

Vertical scrolling to the pixel with R#23 (screen 4), on a ring of 32
rows of the map in a name table of its own (`ring`, VRAM page 1) and a
single pattern bank. The HUD stays still thanks to the splits.

```
object view = Scroller hardware(level, rows 22, top 1, bottom 1, auto -1)
```

| Argument | Default | Meaning |
|---|---|---|
| POS | | `map` 32 wide and at least `rows + 1` high |
| `rows N`, `top N`, `bottom N` | 23, 1, 0 | `top + rows + bottom = 24` |
| `ring A` | 0x5800 (`SCREEN4.NAMES2`) | the ring's table, aligned to 1 KB, in VRAM page 1..3 |
| `show_rows N` | 0 | `start` writes N rows per frame with a wait for the VBLANK (0 = all at once, ~35 kT, with the screen off). **zt today:** `show(top)` writes them |
| `auto`, `follow`, legend, `bank` | | §L4 |

| Member | Effect | Cost (m) |
|---|---|---|
| `step(dy) -> u8` | −8..8 pixels; 0 = still (end of the map), 1 = moved, 2 = a new row at the top. It writes the row about to enter, never a visible one | 0.7 kT per frame, 2.3 kT when a row passes |
| `start(top [, rows n])` | **Not yet**: `show(top, n)` instead | ~35 kT at once |
| `vblank` (implicit) | the HUD's table without scroll, sprites off in the HUD rows (R#8 SPD), R#19 armed for the first split | |
| `split` (implicit, `line at view.SPLIT`) | R#2 on the ring, R#23 = scroll, sprites on, in the horizontal blanking | ~1.8 kT per split |
| `screen_y(wy [, height 32]) -> u8`, `world_line(y) -> u16` | actors in world lines (msxdsl-e8g4). **Built so far:** without `height` | ~150 T (s) |
| `poke`, `blit` | §L4: they write into the ring (`vaddr`). `blit` **not yet** | |
| `vaddr(x, y)`, `refresh(y, n)`, `hide` | address in the ring; rewrites n rows; goes back to the three banks | |
| `tile_at`, `row_tile`, `flags_at`, `span_v`, `span_h` | §L4. `row_tile` **not yet** | |
| fields | `world_y` (u16), `top`, `sub`, `vs` (the value of R#23). `vs` **not yet** | |
| constants | `SPLIT`, `PX0`, `LASTPX`, `ROWS`, `HEIGHT` (rows of the map), `OFF`, `GONE`. **Not yet:** `SPLIT`, `PX0`, `LASTPX`, `HEIGHT` | |

- **Split and re-arming of R#19** (msxdsl-43g): the interrupt arrives 5
  lines early (`SPLIT` = 8·top − 5), re-arms R#19 two lines above its own
  and polls FH, so a DI region of up to ~700 T does not move it; it writes
  in the blanking before the first line of the view. With `top` and
  `bottom`: `vblank` → top split → bottom split. A late split shows row
  `top` of the HUD's table: it must be left empty.
- The scroller's scene has no `line at` of its own (R#19 is one: D2); the
  others turn off the line interrupt (§A8). The sprites stay in screen
  coordinates: the flush adds the frame's scroll.
- The example of §B5 `Scroller hardware(level, rows 23, split 168)` is to
  be read `rows 21, bottom 3`: `SPLIT` is derived (D16).
- **A screen's enter** (2026-12-04): a `screen` that is not `keep` (a
  title) hides the scroller if it is shown (`hide`: the normal table, no
  scroll, the split off; msxdsl's title calls `unscroll()`); its scene's
  `start` or `show` turns it on again. A scene and a `screen … keep` (a
  game over drawn over the play) leave it as it is: their `text` below
  the HUD's rows goes into the normal table, not shown there (the
  shooter's GAME OVER is in its HUD row; skyraid's Over writes into the
  ring with `view.text`). Before, racer.zt's and shooter.zt's titles
  stayed hidden behind the ring after a game over on the MSX2.

## L8. `Road`

**Built** (2026-12-01, for LANDFALL's Run), on the hardware scroller
(msxdsl's RoadScroller(hardware=True)): `object road = Scroller
hardware(make_row, tiles T, length N, buf B, rows R, top T, bottom B,
show_rows n, bank K)` where `proc make_row(y: u16) bank K` fills `var B:
u8[32]` with map row y; the scroller's put_row calls it, copies the row
into a ring of 32 rows in RAM (`tile_at`, `flags_at` read it) and into
VRAM. `road.tiles()` loads T's patterns and colours (one pattern bank;
`tiles T … bank K` keeps T's tables with the scroller). `fill` and
`row_tile` are the game's (run.zt writes `road_fill` in asm). Not built:
`Road(list of rows)`, a road on the cell scroller.

**Built** (2026-12-03, for msxdsl's racer kit): `object R = Road(make_row,
tiles T, length N, buf B, rows, top, bottom [, chunk C])` on every
machine: the MSX2's hardware scroller (as above; `chunk` dropped), the
cell scroller elsewhere (L5: the MSX1, the Spectrums), its rows made into
a RAM ring of 64 rows (2 KB: each row written twice, 32 apart, so that
any 32 rows from a row lie in a row and the fill copies them as a map's),
the row coming in made as a step begins, the view's rows at `start` and
`show`; `chunk C` sets the fill's frames for a row (a row in
⌈32 · rows / C⌉ frames, 8 pixels: chunk 214 for 20 rows, 8/3 pixels a
frame at most). The course, for both: **`R.push(v)`** moves the road on
by v pixels (the fractions carried; on the cells a step of the fill each
8/frames pixels, more is not carried over), its result and **`R.pushed`**
the pixels the scenery came down this frame (8 on the cells as a row's
table is complete, n on the hardware); every actor `scrolls with R` is
moved down by them; **`R.row_at(y)`** the course row under screen line y,
**`R.row_y(t)`** the screen line of course row t's top (course row t is
map row length − 1 − t: 0 the map's bottom, where the race starts);
**`R.fill(x, n, t)`** sets n cells of the row's buf from x to tile t
(an LDIR, 21 T a cell: racer.zt's make_row from 8 kT to under 1.5).
On the Spectrums a step draws at most 3 rows of the next view a frame
(the 128K on its second screen, ~9 kT a row, its ring in bank 7 above
that screen; the 48K redraws the cells that changed at once): `chunk`
is set so, the road at most 8 pixels in ⌈rows / 3⌉ frames (and the
128K's swap, a frame of its own): racer.zt's about 1 pixel a frame,
the MSX's 2.67, its frames overrun 8% of the time on the 128K (the
swaps with much traffic), 2 in each step on the 48K.
tests/zeta/games/road.zt (all four machines).

A vertical scroller whose rows are generated when they enter the view, in
a ring of 32 rows in RAM (1 KB): the Road Fighter road.

```
object road = Road(track, tiles road_t, top 1)                  # rows from the build
object road = Road(make_row, tiles road_t, length 4096)         # rows from a proc
```

| Argument | Default | Meaning |
|---|---|---|
| POS | | a build list of rows of 32 tiles, or a `proc make_row(y: u16)` that fills `road.buf` |
| `tiles T` | required | the sheet (names for the legend) |
| `patterns P`, `track K` | | msxdsl's form: ≤ 256 row types and one index per row of the map. **Not yet** |
| `length N` | len(track), or 65535 with a proc | rows of the map. **zt today:** required, as is `buf B` (a `var B: u8[32]`) |
| `rows`, `top`, `bottom`, `chunk`, `frames` | 23, 1, 0, —, 3 | as in L5. **Not yet:** `chunk`, `frames` |
| `show_rows N` | 4 with a proc, 0 with the rows | rows generated per frame in `start`. **zt today:** default 0 |
| `cells` | | on MSX2 forces the two tables instead of R#23. **Not yet** |
| legend, `auto`, `bank` | | §L4. The legend **not yet**: the flags are `tiles T`'s |

- **Rows from the build** (D19): the compiler derives the unique row types
  (≤ 256) and `track`: in ROM 32 bytes per row type and 1 per row of the
  map.
- A step generates one row (`top − 1` going up, or `top + rows`);
  `road.fill(x, n, t)` writes into `road.buf` inside `make_row`. API of L5
  (L7 on MSX2) plus `buf`, `fill`, `row_tile`. `road.buf` **not yet**: `make_row`
  fills the game's own `var B` (`buf B`).
- Costs (m): generation 2.9 kT, copy 8.3 kT (`frames 3`); showcase:
  median 17.8 kT, worst 31.7 kT.

| | MSX1 | MSX2 | ZX |
|---|---|---|---|
| Scrolling | two name tables, in rows of 8 px | R#23 to the pixel (L7) | in cells, shadow screen on the 128K (L5): at 3 px per frame the 8 px steps jerk |

## L9. `Canvas` (MSX2, ZX)

**Built** (2026-11-30, MSX2): `object canvas = Canvas(page P, lines L)`
(one a game, pages P and P + 1); `show()`, `flip()`, `present()` (the
frame interrupt shows the posted page when no command runs, before the
game's `on vblank`), `blit(IMG, i, x, y)`, `blit_t`, `fill(x, y, w, h,
c)`, `clear(c)`, `restore(x, y, w, h, page)`, `copy_page(page)`, `front`,
`back`, `posted`, `LINES`. Under it, built too: `screen bitmap16`
(screen 5), `palette P = pal "f.pal"` and the statements `palette P`,
`fade A, B, n` (blocking, a palette a frame), `image I = png "f.png" cells
(w, h) count n palette P` (RLE lines in ROM; `I.load(page, y)`,
`I.draw(i, x, y, page)`, `I.draw_t`, `W`, `H`, `LINES`, `count`, `cx[i]`,
`cy[i]`), `vdp.cmd.fill/copy/copy_t/wait/busy`, `vdp.display_page(n)`,
`vdp.palette_table(T, offset)` (tests/zeta/games/bitmap.zt, canvas.zt).
Built too (2026-12-01), the Spectrum: `object canvas = Canvas(pages 2)`
on the 128K (pages 5 and 7, bank 7 kept at 0xC000) or `pages 1` (screen
5, the 48K's); `image I = png "f.png" cells (w, h)` (w a multiple of 8:
each cell its bitmap, its mask, its attributes, an ink and a paper an
8x8 block); `blit` (the attributes too), `blit_t` (through the mask,
the attributes kept), `fill(x, y, w, h, c)` and `clear(c)` (Spectrum
colours 0..15, the pixels off, ink and paper c), `restore(x, y, w, h,
page)`, `copy_page(page)` (pages 5 and 7), `show`, `flip`, `present`
(the frame interrupt swaps the pages and shows the front one), `front`,
`back`, `posted`; x and widths in whole character columns
(tests/zeta/games/zxcanvas.zt). Not built: `fade(F)`, soft sprites,
`clean` (a copy in a RAM bank).

Drawing on pages. On MSX2 with the VDP's commands, on ZX with the CPU.

```
object canvas = Canvas(pages 2, clean 3)
actor Boss soft sprite boss_s over canvas             # §C12
```

| Argument | Default | Meaning |
|---|---|---|
| `page P` | 0 | the first page. On ZX **not yet** |
| `pages 1 \| 2` | 2 | double buffer. On MSX2 **not yet**: always two pages |
| `clean P` | none | a page with the clean background: `restore` and the `soft` sprites |
| `lines 212 \| 192` | 212 | On ZX **not yet** |
| `mode 5 \| 6 \| 7 \| 8` | from the scene's screen | screens 6 and 7 are outside v0.2 (Part E) and remain an error. **Not yet** |

| Member | Effect | Cost MSX2 (m) |
|---|---|---|
| `blit(IMG, i, x, y)` | cell i of a sheet (HMMM; x on a byte) | ~480 T of issuing; 2.2 kT of VDP per 16×16 |
| `blit_t(IMG, i, x, y)` | transparent, colour 0 (LMMM TIMP) | 5.7 kT of VDP per 16×16 |
| `fill(x, y, w, h, c)`, `clear(c)` | HMMV | 1.3 kT of VDP per 16×16 |
| `restore(x, y, w, h)` | from the `clean` page. **zt today:** `restore(x, y, w, h, page)`, from the page given | as `blit` |
| `copy_page(p)` | the whole page | 438–564 kT |
| `show` | shows the front page, draws in the back one | |
| `present` | implicit at the end of step 7 if something was drawn in the frame (D21): queues the back page for the `vblank`. Implicit **not yet**: the game calls `present()` | |
| `vblank` (implicit) | if the command engine is idle: R#2, front/back swap. Otherwise the change skips a frame, without tearing | R#2 ~1.6 kT after the interrupt |
| `fade(F)` | plays a fade, one palette per frame (blocks steps + 1 frames) | 968 T per step |
| fields | `front`, `back`, `posted` | |

- **`soft` sprites** (msxdsl's `SoftSprites`): a `soft … over canvas`
  actor has one slot per instance. At the end of step 5 the runtime first
  does all the `restore`s (from `clean`, from the place of two frames
  before with the double buffer), then all the `blit_t`s, in slot order.
  The x's are rounded to the byte. Three 16×16 cost 27.8 kT of VDP in
  screen 5 and 34.1 kT in screen 8 (m). The order of the commands is a
  budget: first the short ones, then the large LMMM.
- **ZX** (D20): `pages 2` only on zx128 (screens 5 and 7); `clean` is a
  copy of 6912 bytes in a RAM bank (1 or 3). A 16×16 `blit` costs ~1.5
  kT, a masked `blit_t` ~3.5–4 kT (s, Robotron report). `fade` goes
  through BRIGHT and black (§B6).

## L10. `Aim` (all machines)

Build-time aiming tables. Usually `fire … at` generates them (§L23); they
are declared by hand only for one's own uses.

```
object aim = Aim(dirs 32, speeds [1.25, 1.75], cell 16)
```

| Argument | Default | Meaning |
|---|---|---|
| `dirs N` | 32 | 4, 8, 16, 32, 64 |
| `speeds [v, …]` | [1.0] | pixels per frame, 0 < v < 128; N · len ≤ 256 |
| `cell C` | 16 | 4, 8, 16, 32: the quantisation of the offset |

| Member | Effect | Cost (m) |
|---|---|---|
| `aim.toward(x, y, tx, ty) -> u8` | direction from (x, y) to (tx, ty): 0 = right, N/4 = down | ~570–680 T |
| `aim.dir(dx, dy) -> u8` | from an i16 offset, limited to −256..255 × −192..191 | same |
| `aim.vx[d + k·N]`, `aim.vy[d + k·N]` | `fix` steps at speed k | one read |
| ROM | (512/C)·(384/C) bytes (768 with C = 16) + 4 bytes per direction and speed | |

---

# Controllers (§C5)

**Built** (2026-11-29): `object A = Aim(dirs N, speeds [v, …], cell C)`,
msxdsl's tables (its rounding, checked against msxdsl's values in
tests/zeta/games/tilesaim.zt), `A.toward(x, y, tx, ty)`, `A.dir(dx, dy)`,
`A.vx[d + k * N]`, `A.vy[…]`, `A.N`. Shared with `fire … at` too.

## L11. The common part

```
actor Hero platformer speed 1.5 jump -4.0 sprite hero_s:
    anims stand 0, walk [1, 0, 2, 0] every 6, air 1, climb [3, 4] every 10
    jump sound jump_s
    hurt safe 90 respawn entry sound hurt_s
```

- A controller is a library trait with parameters (§A7). Its `update:`
  reads the controls, moves and collides on the world (L0), applies the
  tile actions, chooses state and frame, blinks if `safe`, draws.
- An `update:` of the actor replaces it; inside it, `control` runs the
  default, and the building blocks (`read`, `walk`, `move`, `act` = tile
  actions, `look` = state + drawing, …) run one step of it. The building
  blocks are names only after `control`: the fields `jet`, `look` do not
  clash (D52). **Built so far:** `walk_`, `move_`, `look_`, `hop_`,
  `ladder_`, `climb_` and `control()`; not `read`, `act`.
- **The boxes** (D57): `body (x, y, w, h)` is the one the controller and
  the `moves` move against the tiles and the `bounds`; `hitbox` the one
  for collisions between actors (`hits`, `harms`, `strikes`, `rides`).
  Each one, if missing, is the other; if both are missing, the sprite.
  **zt today:** a missing `body` is the `hitbox`, not the reverse: with
  only a `body`, the collisions use (0, 0, 16, 16).
  `width w` remains as a shorthand for `body (0, 0, w, the sprite's
  height)`. **Not yet.**
- **`still while C`:** with C true, only `look` (D75). **Not yet.**
- **`fire A every N [on B] [dirs D | dir facing | dir up] [speed v] [from
  (dx, dy)] [sound S [priority p]]`** applies to all the controllers
  (§L23): holding button B (`fire`), one shot every N frames if there is a
  free slot. With `dir facing` the direction is the facing (`flip`) and
  `dx` changes sign when the actor looks left. The `platformer` does not
  shoot on the ladder. **Built so far:** the `twinstick` (`dirs 8`, the
  aim) and the `ship` (2026-12-03: `dir up | down | left | right`, up by
  default, `on B`); on the platformer and the topdown, and `dir facing`:
  **Not yet**. **zt today:** `from` is (0, 0) by default.

### `anims`

```
anims STATE FRAME [every N] [by x|y [every N]] [facing K], …
```

| Form | Meaning |
|---|---|
| `stand 0` | one frame |
| `walk [1, 0, 2, 0] every 6` | a sequence; the frame changes every 6 frames; it starts again when the state is re-entered |
| `walk 1..=2 every 8` | ranges follow §A2: `1..2` is only `[1]`. The example of §C5 is to be read `1..=2` (D22). **Not yet.** |
| `climb 5..=6 by y` | the frame follows the position: one every 8 pixels (or `every N` pixels) of y. **Not yet.** |
| `walk [0, 1] every 8 facing 4` | (topdown, twinstick) frame + 4·f with f = down 0, up 1, side 2. Left is the mirrored side if the sprite is `mirror`, otherwise f = 3. **Built** (2026-12-05, msxdsl's adventure kit's hero: `stand 0 facing 2, walk [0, 1] every 8 facing 2`; tests/zeta/games/facing.zt) |

- **A state without an entry** takes its parent's: `run` → `walk`, `skid`
  → `walk`, `rise`/`fall` → `air`, `jet` → `air`, `hurt` → `stand`, `dead`
  → `hurt`. `hang` takes the **first frame** of `climb` (the `Anim([3])`
  of `rooms.py`). A state without a parent and without an entry uses
  frame 0. **Built** (2026-12-04, the platformer): `rise`, `fall`,
  `skid`, `run`, each chosen only when the anims name it (so a
  platformer without them costs what it did); tests/zeta/games/platrun.zt.
  **Not yet:** `jet`, and `hurt`, `dead` on a controller.
- **Without a controller** `anims` is allowed: the states are `stand`,
  `hurt` and `dead`. **Built so far:** on a pool that has `safe`, `knock`
  or `dying`.
- **Cost:** ~100–180 T per frame per slot (m: `play`).

### Common fields added

`state` (u8), `anim_t` (u8), `flip` (bool), `safe` (u8), `knock_t` (u8),
`dying` (u8), `hp` (u8, if `hp`). **Not yet:** `knock_t`, `dying`.

### Priority of the states, for all controllers

`dead` (for `dying N` frames) > `hurt` > the controller's states (tables
below) > `stand`. **Not yet:** `dead` and `hurt` on a controller.

**The `hurt` state** (D63) follows only a hit that leaves the actor alive
(with `hp` > 0 after the hit): it lasts `knock … for n` frames, or without
`knock` `safe` frames. A hit that costs a life goes through `dead` (if
`dying`) to the respawn, which resets the state: The Rooms does not show
frame 0 after a hit, the moth of Caves shows `hurt` for its 6 frames of
`safe`. **zt today:** the `hurt` state lasts `safe` frames, also with
`knock`; a controller's hurt ignores `hp`. **Not yet:** `knock` and
`dying` on a controller.

## L12. `platformer`

### Parameters

| Parameter | Unit | Default | Meaning |
|---|---|---|---|
| `speed v` | px/frame | 1.5 | walking speed (msxdsl's `walk`) |
| `jump v` | px/frame | −3.75 | vertical speed of the jump (negative = up) |
| `cut v` | px/frame | none (= `jump`) | releasing the button while rising faster than `cut`, vy = cut: the short jump. Without `cut` the jump is always full, like `hop(j, JUMP, JUMP)` in `rooms.py` (D64) |
| `gravity g` | px/frame² | 0.25 | |
| `fall v` | px/frame | 4.0 | maximum falling speed (`max_fall`) |
| `coyote n` | frames | 4 | one can still jump n frames after stepping off an edge |
| `ladders` / `no ladders` | | yes, if the world has `ladder` tiles (D24) | **Not yet** (the ladders are always on). |
| `climb v` | px/frame | 1.0 | speed on the ladders |
| `jetpack fuel n thrust a cap v` | frames, px/frame², px/frame | 90, 0.3125, −0.75 | in the air, holding `jump`: vy −= a down to `cap`; uses 1 per frame; recharges on the ground or on the ladder. **Not yet.** |
| `rides A, …` (a line) | | | the top of A's hitbox is a platform: falling onto it (the feet within 6 px below it) the platformer stands there, and the frames after it moves by A's `vx` before its own move (A declared first: its move done in the frame). **Built** (2026-12-04, the platformer kit's lifts): tests/zeta/games/rides.zt |
| `run v accel a friction f skid s` | px/frame, px/frame² | a = 0.0625, f = 0.0625, s = 0.125 | inertia (msxdsl's `Body.run`): a direction accelerates by a up to `speed` (up to v with `fire2` held), against the motion `skid`, with none (or above the top speed) `friction`, never past it; `fire2` runs, and only if there is `run`. **Built** (2026-12-04; v required): tests/zeta/games/platrun.zt |
| `rides A, …` | | | the top of the hitbox of a slot of A is a `platform`; whoever lands on it (vy ≥ 0, feet within 6 px below the top) takes A's displacement of the frame, at step 6, before gravity. A must be declared earlier (otherwise a warning: the displacement is the previous frame's). ~150 T per slot of A (s). **Not yet.** |
| `body`, `width w` | px | from the `hitbox` | §L11. **Not yet:** `width w`. |
| `jump sound S`, `jet sound S` | | | **Not yet:** `jet sound S`. |
| `edges room \| stop \| none` | | `room` if the world is made of rooms, otherwise `stop` | what it does at an edge. **Built** (2026-12-04): `stop` on a scroller (x kept in [0, 256 − the box's right], one that passed the left edge at 0; tests/zeta/games/hfollow.zt), `room` on the rooms; `none` **not yet** |

- **Buttons** (D24): `move` for the direction; `jump` if `controls`
  declares it, otherwise `fire`; `fire2` to run if there is `run`,
  otherwise it is free (Caves's shot: `fire Bolt on fire2`).
  **Built** (2026-12-04): `jump` when the controls declare it, `fire2`
  runs with `run`.

### Fields added

`x, y: ufix`, `vx, vy: fix`, `on_ground`, `on_ladder`, `blocked_left`,
`blocked_right`, `jet` (bool), `coyote`, `fuel` (u8). In addition `cx`,
`cy`, `bottom`, computed.
**Not yet:** `jet`, `fuel`, `cx`, `cy`, `bottom`.

### `control`, step by step

| # | Step | Building block | Cost (m, single slot) |
|---|---|---|---|
| 1 | input: `move`, `jump`, `fire2`; zero during `knock_t`, `dying` or a room change. **Not yet:** the zeroing | `read` | ~60 T |
| 2 | horizontal: vx = ±speed and `flip` (or `run`: accelerates up to `speed`/`run`, `skid` against the motion, `friction` without a direction). | `walk` / `run` | 105–158 T; `run` 540–840 T |
| 3 | ladders: up with a ladder at the centre, or down with a ladder under the feet, grabs (box centred on the column, vx = 0); on the ladder up/down climb at `climb`; a step sideways or the end of the ladder lets go | `ladder` | 457 T |
| 4 | jump: `jump` pressed on the ground, on the ladder or within `coyote` → vy = jump, sound; rising with the button released → vy = max(vy, cut) | `hop` | 266 T |
| 5 | jetpack: in the air, `jump` held, `fuel > 0` and (already `jet` or vy ≥ 0) → `jet`, vy −= thrust, vy ≥ cap, fuel −= 1; on the ground or on the ladder fuel = n. **Not yet.** | `jet` | ~150 T (s) |
| 6 | movement: `rides`; gravity (not on the ladder), x with the leading column against `solid`, then y with the leading row: `solid`, and `platform` if falling from above. The row under the feet is tested even when still (`on_ground`); on the ladder the box is 8 px wide. **Not yet:** `rides`. | `move` | 1.2–1.55 kT (singleton), ~2 kT (slot of a pool); 2.5–2.75 kT on a scroller |
| 7 | tiles: legend actions at the centre, `hazard` at the centre and at the feet, bumps (§L17) | `act` | ~300 T (s) |
| 8 | edge: world of rooms → `exit_edge` → `go_edge` (L1); `stop` → x limited to [0, 256 − w]. **Not yet:** `stop`. | `edge` | 141–241 T |
| 9 | state: `dead` > `hurt` > `climb` (`hang` if still) > `jet` > `rise`/`fall` (`air`) > `skid` > `run` (\|vx\| > speed) > `walk` (vx ≠ 0) > `stand`. **Not yet:** `dead`, `hurt`, `jet`. | `look` | ~100 T |
| 10 | `safe` −= 1; if `safe & blink` it does not draw; otherwise `draw` with `flip` | `look` | ~175 T plus the flush (m: 116 T per sprite on MSX1) |

Total ~2.7–3.5 kT per frame for a hero on MSX1 (s, from the measured
parts); on ZX plus the software sprite, ~3.5–4 kT for a 16×16 (s). On
worlds of rooms the collision reads the buffer (`span_v`, `span_h`); on
the scrollers the view of the next frame, with the probe points shifted by
the phase (`phase_x`, `phase_y`). A box off the screen is not tested.

## L13. `topdown`

**Built** (2026-11-30): `actor A topdown speed v [feet (x, y, w, h)]
[blocking F]` on a `World` or a `BitmapWorld` (its `span_v`/`span_h`):
`steer_(mx, my)`, `move_()` (x then y, each refused at the leading side
of the feet box, or x past 240, y past 176, msxdsl's max_x and max_y: one
slides along the walls; the room change is built, done by the
world's step), `control()`,
`facing` (down 0, up 1, right 2, left 3), `blocked`, the anims `stand` and
`walk`. Built too (2026-12-05, msxdsl's adventure kit): the room's
edges within the exit margin (2 pixels, going that way: x < 2, x > 238,
y < ROOM_TOP + 2, y > 174; it enters 2 pixels inside the next room's
margin: before, only the right and up edges worked, the move stopping
it short of the others), the bumps (step 3: the cell beyond the feet
box's side that refused the step, x first, at its middle: a door, a
solid switch), `hp N` (a hit a point; at 0 `die()`: `on die:`, then
with `rules lives` a life lost, back at the room's entry, hp full; else
gone) and `hurt safe n knock v for n` (pushed away from who hit it on
the dominant axis, n frames without input and without a change of room,
still at its end) (tests/zeta/games/blocks.zt, doors.zt, knock.zt).
Not built: `dirs 4`, `probe`, `bounds`, `edges`, `exit margin n` (2
always) (tests/zeta/games/topdown.zt).

### Parameters

| Parameter | Unit | Default | Meaning |
|---|---|---|---|
| `speed v` | px/frame | 1.0 | diagonals not slowed down (msxdsl) |
| `dirs 8 \| 4` | | 8 | with 4 the axis pressed last wins |
| `feet (x, y, w, h)` | px | (2, 6, 12, 10) | the feet box: the lower part of a 16×16 |
| `blocking F` | flags | `solid` | flags that stop. **Built so far:** `solid` or a number. |
| `probe n` | px | 8 on `World`, 16 on `BitmapWorld` | maximum distance between two tested points of a side |
| `bounds` | | the room (`ROOM_TOP..ROOM_BOTTOM`, x 0..240) or the `arena` | §L22 |
| `edges room \| stop` | | `room` on worlds of rooms | |
| `exit margin n` | px | 2 | |

### Fields added

`x, y: ufix`, `dx, dy: fix`, `facing` (`down 0, up 1, right 2, left 3`),
`blocked` (bit 0 = x, bit 1 = y). **zt today:** the fields are `vx`, `vy`,
not `dx`, `dy`.

### `control`

| # | Step | Cost (m) |
|---|---|---|
| 1 | input `move` → dx, dy = ±speed (`steer`); `facing` = side if moving sideways, otherwise up/down; unchanged when still. During `knock_t` dx, dy are those of the hit | ~150 T (s) |
| 2 | x += dx, refused if the leading side of the feet box would enter a `blocking` cell or leave the `bounds`; then y += dy with the new x: one slides along the walls | 0.33 kT still; 1.4–1.5 kT one axis; 2.5–2.7 kT diagonally (slot of a pool) |
| 3 | tile actions: at the centre of the feet; bumps on the cell that refused the step. **zt today:** the touch at the centre of the hitbox; the bumps built (2026-12-05) | ~300 T (s) |
| 4 | edge: `exit_edge` within `exit margin` → `go_edge`; a hit never changes room (Ixtal's lesson) | ~150 T |
| 5 | state `walk` (dx or dy ≠ 0) or `stand`, with `facing`; `safe`, `blink`, drawing | ~300 T |

Ixtal: the hero costs a median of 1.28 kT (m).

## L14. `ship`

```
actor Player ship speed 2 dirs x hitbox (0, 2, 7, 5) sprite cannon_s:
    fire Shot every 1 speed 4 from (0, -4) sound zap
    hurt safe 100 blink 4 sound ouch
    on hurt: clear Bomb
```

**Built** (2026-12-03, msxdsl's arcade kit): `speed v`, `dirs 8` (the
default), `dirs x` or `dirs y` (one axis: a cannon along the bottom),
clamped to the `arena` (or the screen) on its box, without inertia; `fire
A every N [on B] [dir d] [speed v] [from (dx, dy)] [sound S]` while B
(`fire`) is held, a shot every N frames if A's pool has room (a pool of 1:
one shot at a time); `hurt [safe n] [blink b] [sound S [priority p]]`
takes a life with `rules: lives`, respawn `here`; `on hurt: …` after it.
The states: `stand`, `walk` while moving (`anims`). **Not yet:** `accel`,
`fire … on fire2`, the states `left`, `right`, `up`, `down`.

**Built** (2026-12-04, msxdsl's shooter kit): **several `fire` lines**,
the guns, each with its `while C` (the power-up's second set: `fire Shot
… from (0, -10) while power == 0`, two more `while power == 1`), one
reload for all (the same `every` and button), the sound once a volley;
**`hurt dying n`**: the ship gone n frames after the hit (no input, not
drawn, not hurt; the field `dying_t`), then the respawn: `safe n`, then
**`on respawn: …`** (msxdsl's new ship at its start: `on respawn: ship.x
= ufix(120); ship.y = ufix(160)`). tests/zeta/games/guns.zt,
shooter.zt.

**Built** (2026-12-04, msxdsl's shooter_x): **`world W`** (the spec's
`on view`; W a scroller or a world): a `solid` tile under one of the
four corners of its box (`body (x, y, w, h)` if given, else the hitbox;
the cave's walls: `body (3, 4, 12, 8)` against the hitbox (5, 5, 6, 6) of
the bullets), not while `safe`, calls its `hurt` (4 × `flags_at`, ~1 kT
on the smooth scroller; nothing while safe); **`bounds (x0, y0)..(x1,
y1)`**: a box of its own instead of the arena (the horizontal shooter's
ship on the left of the screen, its shots and the enemies' bullets in
the arena). tests/zeta/games/shooter_x.zt.

| Parameter | Unit | Default | Meaning |
|---|---|---|---|
| `speed v` | px/frame | 1.5 | 8 directions, without inertia |
| `accel a` | px/frame² | 0 (no inertia) | with a > 0: dx, dy tend to ±speed by a per frame |
| `bounds [clamp] [(x0, y0)..(x1, y1)]` | | the `arena`, or the screen minus the HUD | clamp, to its own box if given |
| `world W` | | | a `solid` tile under its box hurts it |
| `fire Shot every N …` | frames | dir up, from (w/2 − Shot.w/2, −Shot.h) | §L11; `fire Bomb every N on fire2 …` for the second button |

- **Fields:** `x, y: ufix`, `dx, dy: fix`, `reload` (u8). **States:**
  `left`, `right` (dx < 0, > 0), `up`, `down`, `stand`.
- **`control`:** input → dx, dy → movement → `bounds` → fire (`reload` −=
  1; at 0 with the button, `fire` of §L23 and `reload` = N) → state,
  drawing.
- **Cost:** ~0.7 kT (s). With `on view` (the world is the scroller) a
  contact with `solid` calls `hurt`, like `hazard`.

## L15. `twinstick`

| Parameter | Default | Meaning |
|---|---|---|
| `speed v` | 1.5 | |
| `move stick S` | `move` | the movement stick |
| `aim stick S` | `aim`, if declared | the aiming stick |
| `fire Shot every N dirs D [speed v] [from …] [sound S]` | dirs 8, from (0, 0) | §L11; shoots in the aiming direction while the aim is not centred |
| `lock button B` | `fire` | holding B the direction stays the one it had when it was pressed, the actor strafes and shoots in that direction (Robotron with one joystick). With an aiming stick, an aim off the centre wins; without aim and without B it does not shoot |
| `bounds` | the `arena` | |
| `feet`, `blocking` | as `topdown` | if there is a world. **Not yet.** |

The fields of `ship` plus `aim_dir` (0..D−1) and `locked`; states `walk`,
`stand` with `facing` in 8 directions (`facing K`: frame + K·direction);
~1 kT plus the shots (s).

**Built** (2026-11-29, all machines): `actor A twinstick speed v` with
the lines `fire S every N [dirs 8] [speed v] [from (dx, dy)] [sound S
[priority p]]` (speed 4 by default), `move stick S` (`move`), `aim stick
S` (`aim` when `controls:` declares it), `lock button B` (`fire`),
`bounds clamp` (the default: the arena's, or the screen's 0..256 by
0..192). Fields: `x`, `y`, `dx`, `dy`, `reload`, `aim_dir` (0 right, 2
down, 4 left, 6 up), `locked`, `facing` (the same directions, from the
last move while the lock is not held; 0 at the spawn), `safe`; states
`stand`, `walk` (not yet `facing K`). Building blocks for an `update:`:
`control()`, `walk_(mx, my)`, `aim_() -> u8` (the direction to shoot,
255 none), `shoot_(d)`, `look_()`. `hurt` as the platformer's, the actor
staying where it is. A shot every N frames while the aim is off centre
or the lock held, when the pool has a free slot. Diagonals are not
slowed. tests/zeta/games/twin.zt: a whole frame with the hero moving
and four shots, 18.2 kT mean on the MSX1, 16.3 on the MSX2, 26.6 on the
zx48 (the sprites in software).

## L16. `racer`

```
actor Car racer top 2.0 accel 0.03125 band 1.25 brake 0.0625 drag 0.015625 steer 1.5 at 150 sprite car_s:
    anims stand 0, walk 0, hurt [1, 2, 3, 0] every 4      # hurt: the spin
    rough slow speed 0.75                                  # on the tiles with flag slow
    gas while fuel > 0
    crash dying 60 safe 90 sound wreck_s                   # a solid tile: a life, the wreck
    hurt knock 1.0 for 40 slow 0.5 sound bump_s            # harms, strikes: the bump
    on crash: spawn Boom(x = u8(car.x), y = 150)
    on respawn: car.x = ufix(mid_x(road.row_at(158)))
    on hurt: spill()
```

**Built** (2026-12-03, msxdsl's racer kit) on a `Road` (L8; `road R`,
by default the game's only one): the car stays at screen line `at y`
and pushes the road (`R.push(v)`) at its speed v; LEFT and RIGHT steer
(`steer`), within the arena on its box; up or fire the gas (`gas while
C`: only with C true), `accel` below `band` and `accel_hi` (a/2) above,
down the brake, `drag` without, `ease` above the ground's top (`top`, or
`rough F speed v` on the tiles with flag F); the flags at the box's four
corners (the road's sheet's `flags {…}`). **`crash`**: a solid tile under
the box, not while `safe`: a life (with `rules: lives`), v = 0, `sound`,
then `on crash:`; with `dying n` the wreck: n frames gone (not drawn, no
input, the road still, no crash nor bump; the field `dying_t` counts
them down: a can's `hits Car` tests it), then the respawn: v = 0, `safe
n` (rules' by default), `on respawn:` (msxdsl's wreck and new_car;
without `dying` the respawn comes at once). **`hurt`** (a `harms`
or `strikes` that touches it): the bump, not a life: `knock v for n`
spins it round n frames (no steering, drifting away from who hit it at
v, the state `hurt` for its `anims`), `slow s` caps v, then `on hurt:`.
Fields `v` (fix), `dx`, `vx`, `knock_t`, `safe` (and `dying_t`). **Not
yet:** `ground from TABLE`, the states `left`, `right`, `stop`, `dist`.

The car stays at a fixed y of the screen and pushes the road.

| Parameter | Unit | Default | Meaning |
|---|---|---|---|
| `top v` | px/frame | 3.0 | top speed |
| `accel a` | px/frame² | 0.03125 | holding up or `fire` |
| `accel_hi a band b` | | a/2 above b = 1.25 | slower acceleration at high speed |
| `brake a` | | 0.0625 | holding down |
| `drag a` | | 0.015625 | without pedals |
| `ease a` | | 0.0625 | above the ground's maximum, how much is lost per frame |
| `steer v` | px/frame | 1.5 | left and right |
| `ground from TABLE` | | | a build table, one record `(top, brake)` per row of the map: the ground under the car (uphill, downhill) |
| `rough F speed v` | | | on the tiles with flag F the maximum is v |
| `road R` | the only `Road` | | the road it pushes |
| `at y` | px | 150 | the screen row of the car |
| `crash [dying n] [safe n] [sound S]` | frames | | what a `solid` tile does: a life; `dying`, the wreck's frames before the respawn |

- **Fields:** `v: fix` (speed), `dist: u16` (pixels travelled), `sub`.
- **`control`:** (1) input, no steering during `knock_t` (the skid); (2)
  x ± steer within the road; (3) flags at the four corners (4 ×
  `flags_at`, ~230 T each, s); (4) the ground's maximum from `ground`,
  then `rough`; (5) v: accel / brake / drag, then `ease` above the
  maximum, never < 0; (6) `solid` → `crash`; (7) the road advances by v
  (`road.step` when the accumulator passes a step); (8) state (`left`,
  `right`, `drive`, `stop` with v = 0, `hurt`) and drawing. ~1.5 kT (s).

---

# The vocabulary of Part C

## L17. Tiles that act (legend of a `world`)

### When a tile acts

| Mode | When | For |
|---|---|---|
| **touch** | the cell under the centre of the feet (`topdown`) or under the centre of the box (`platformer`) **changes** and is a tile with an action: an edge-triggered event, not a per-frame one. **zt today:** every frame, as long as one stays (an `exit` runs every frame) | pickup, key, exit, say, non-solid switch |
| **bump** | the movement was refused by a solid tile with an action, towards it. **Built so far:** `door` and `switch`; the platformer's sideways, the topdown's every way (2026-12-05) | door, solid switch, say on a terminal |
| **contact** | every frame, at the centre and at the feet (`platformer`) or at the centre of the feet (`topdown`), as long as one stays | `hazard` (with `safe` it does not repeat) |

The actions are run by the hero's controller, at step 7 of the
`platformer` or at step 3 of the `topdown` (D25). An actor without a
controller does not trigger them. **zt today:** the world's hero triggers
them, controller or not. Cost: ~300 T per frame (s), plus the
action.

### The actions

| Form | Semantics |
|---|---|
| `pickup A, B, …` | the tile becomes `empty`, remembered per room; then the entries in order. `score N` means `score + N`, `sound S [priority P]` means `play S`, `COUNTER + N`, `say "…" [for N]`, or any statement. **Not yet:** `say`. |
| `key COUNTER [, …]` | a pickup that also does `COUNTER + 1` |
| `door [opens with COUNTER] [sound S]` | solid. At the bump, if COUNTER > 0: COUNTER − 1 and it opens whole: the tiles with the door flag joined to the one bumped, in the room and across its edges into the next rooms (msxdsl's adventure kit's doors, a half in each room), become `empty`, remembered in every room (2026-12-05: until then the vertical run of the column, in the room; ~0.6 kT a cell, 25.6 kT for the adventure kit's door of 24 cells, m). With one kind of door, any tile with the door flag is bumped (Castle's door of two tiles, the action on one). Without `with` only the switches open it |
| `exit [if C]: STMT` | at the touch, if C is true, runs STMT (`go Victory`, `done`) |
| `hazard` | flag; at contact calls the hero's `hurt(1)`, with the tile as the origin of the hit (for the `knock`) |
| `switch [opens doors [from "doors.csv"]] [becomes T] [sound S]` | at the touch or at the bump: becomes T (remembered) and opens the doors. Without `from` it opens those of the room; the CSV has lines `room,x,y,door_room,door_x,door_y`. **Built** (2026-12-05, msxdsl's adventure kit's chest: `'c': chest solid switch becomes chest_open, keys + 1, score 100`): `switch [becomes T] [, effects]`, at the bump if solid, else at the touch; a taken tile then comes back as T (a table of 256, zw_after, only in the games that need it; doors.zt). **Not yet:** `opens doors` |
| `say "text" [for N]`, `say lines "f.txt" [for N]` | at the touch or at the bump: `say` in the HUD (L18). With `lines`, the k-th tile of that type in the map (in reading order of the rooms) says line k (D26). **Not yet.** |
| `on touch: STMT`, `on bump: STMT` | the escape hatch: free statements, with the tile's `cell_x`, `cell_y`. **Not yet.** |
| `on room: STMT` | §L1 |

**Memory:** one bit per rememberable tile per room, like msxdsl's
`remember=`. At most 255 per room.

## L18. `hud`

It replaces msxdsl's `Hud`, `HudLayer` and `BitmapHud`.

**Built (2026-12-01): msxdsl's two classes as objects**, their methods
as msxdsl's (LANDFALL's Run and Descent use them):

```
object hud = HudLayer(rows 0, bottom 2, digit0 G_0, blank G_SPACE,
    letters G_A, texts ["READY", "GAME OVER"], bank auto)
    # hud.reset(), hud.put(x, y, t), hud.score(x, y, v [, digits 1..5]),
    # hud.lives(x, y, n, tile [, max]), hud.bar(x, y, v, max, tile0, levels),
    # hud.say_text(k, x, y [, per_frame]), hud.say_step(), hud.saying
object hud = BitmapHud(page 0, y 212, lines 24, dy 6, mode 8,
    digits d_digits, digits_y 192, ink HUD_INK,
    paper [grb(2, 5, 3)] + [grb(0, 3, 2)] * 23,      # a colour, or one a line
    labels [[4, "SC"], [88, "HI"]],
    numbers [HI(106, 6), LIVES(192, 5), SCORE(22, 6)],
    bars [ENERGY(32, 18, 192, 3, grb(1, 7, 0), grb(0, 2, 1))],
    max_cells_per_frame 1, bank auto)
    # hud.draw(), hud.flush(), hud.update() (once a frame),
    # hud.num(hud.SCORE, v [, zeros]), hud.add(hud.SCORE, points [, place]),
    # hud.icons(hud.LIVES, n, icon, blank), hud.cell(F, k, c),
    # hud.bar(hud.ENERGY, v, max), hud.bar_hide(hud.ENERGY)
```

HudLayer keeps each cell's tile (a shadow) and writes only what changes;
a text's letters are `letters + 0..25`, its digits `digit0 + 0..9`, the
rest `blank`, made into tiles at build time. BitmapHud keeps, for each
digit cell, the sheet cell it should show and the one it shows: `num`,
`add` (decimal digits, no division), `icons` and `cell` change the first,
`update` copies the changed cells (HMMM), `max_cells_per_frame` a frame;
a bar fills (HMMV) only the part that changed, at once; a paper of a
colour a line is filled a run of equal lines at a time (the runs made at
build time). The digit sheet: 8-pixel cells in one row from
`(0, digits_y)` of `digits_page`, loaded by the program. Options may name
constants. Not yet: the declarative `hud top:` below for the bitmap
screens.

```
hud top:                                   # or: top 2, bottom, bottom 2, at (x, y), pages 2
    "SC" at 0; score at 3
    "HI" at 12; best at 15
    lives at 26 icon T.heart max 5
    fuel at 21 bar 8 of FUEL_MAX
    boss.hp at 8 bar 16 of 64 while boss.alive
    say at 11 per_frame 4
```

### Where and with which font (D56)

A game `hud` belongs to every `scene` without a `hud` in its body, and
stays (updated) in the `screen … keep`s. The texts use the `font` of the
scene or of the game (§L26), otherwise the machine's.
**Built so far:** with a `world` its start draws it and its late step
updates it (a world of rooms in screen 5 too: 2026-12-05, its cells an
image's by name, drawn with HMMM into page 0, its numbers and texts
with the screen 5 glyphs, a blank cell filled black; the image loaded at
page 2, line 240); without one (2026-12-03) it is drawn after the `enter:` of
every `scene` (not of a `screen`) and updated each frame, after the
scene's `update:`, in the scenes and in the `screen … keep`s (the
GAME OVER over the last frame shows the lives at 0).

### Position

`top [n]` is the first n rows (1), `bottom [n]` the last ones, `at (x, y)`
the cell (or the pixel, x even, on bitmaps) at the top left. The rows
must be those that the world or the scroller leaves to the HUD, or it is
an error that names them. In the entries `at c` is the column in the
first row, `at (c, r)` row r. **Not yet:** `top n`, `bottom n` (with n),
`at (x, y)`, the overlap error. **Built** (2026-12-03): `at (c, r)` on
the entries (r rows under the hud's row: a second row of the HUD).

### Entries

| Entry | Draws | Options |
|---|---|---|
| `"TEXT" at c` | once, on entering the scene or the room. **Built** (2026-12-03), without `color C` | `color C` |
| `EXPR at c` | a number | `digits n` (`score`/`best`: those of `rules`; u8: 3; u16: 5); `zeros` / `spaces` (default `zeros` for all, as msxdsl's `Hud.score`; D27, revised); `suffix "0"`, drawn once (score in tens). **Built** (2026-12-04): EXPR any expression (`boss.hp`). **zt today:** the default is 5 digits. **Not yet:** `spaces`, `suffix`. |
| `tile T.n at c` | a tile, once | |
| `EXPR at c icon T [max n] [empty T2]` | min(v, n) icons, then `empty` (default: blank) up to n (n = 5, as `Hud.lives`) | `lives at 26 icon T.heart max 5`; `lives - 1` allowed. **Built:** EXPR any expression (`hero.hp`, the adventure kit's hearts). **Not yet:** `empty`. |
| `EXPR at c bar n of MAX [tiles A..=B \| tiles [t0, …, tk]]` | n cells filled in proportion; with `tiles` a cell has k levels (`[empty, full]`: 1) | default: 5 levels (0, 2, 4, 6, 8 px) added by the compiler to the HUD's font. **Built** (2026-12-03): `tiles [t0, …, tk]`; not the default levels, not `tiles A..=B` |
| `… while COND` | the entry is drawn only with COND true; when it becomes false it is erased once | **Built** (2026-12-04): on the numbers, the icons and the bars; drawn again when COND turns true (tests/zeta/games/hudwhile.zt) |
| `say at c [per_frame n]` | the place of the messages | n = 4. **Built** (2026-12-03): `say at c [width w]` (w: to the row's end), the text written at once (not `per_frame`) |

### Semantics in a frame (step 4e)

- **One entry at a time:** the HUD compares in turn the entries bound to
  an expression with the cached value and redraws **the first changed
  one**, one per frame (`budget n` entries per frame, default 1; D28). An
  unchanged entry costs ~105 T (m, `Hud.score`). **zt today:** every changed
  entry is redrawn in the same frame. **Not yet:** `budget n`.
- **`say "…" [for N]`** (statement) starts writing `per_frame` letters per
  frame, only those that differ from the cache. After N frames (360 if
  missing) it writes spaces. A new `say` replaces the one in progress.
  Cost: 1.08 kT for 4 letters, 72 T at rest (m). The text is cut at the
  end of the row. **Built** (2026-12-03): a constant text, centred in the
  entry's width and written at once (wider: an error); N a vocabulary
  time (rescaled at 50 Hz).
- **End of a `say`:** the entries the message covered are redrawn (one
  per frame, like the others). **Not yet.**
- **Full redraw:** at every entry into the scene and every change of room
  the whole HUD is redrawn. In bitmap it is redrawn with the screen off.
  **zt today:** only at the start.

### Costs of a redraw

| Entry | MSX1, MSX2 on cells | MSX2 bitmap | ZX |
|---|---|---|---|
| number of 6 digits | ~1 kT (s, in BCD, D29) | 1.3 kT of CPU per digit with a sheet of digits (m: `BitmapHud`), 2.9 kT with the BIOS font | ~250 T per digit (s) |
| icons (4) | 344 T (m) | ~1.3 kT per cell | ~1 kT (s) |
| bar | 213 T (m) | ~350 T unchanged, ~3.3 kT changed (m) | ~1 kT (s) |

### Bitmap (MSX2)

Without a sheet the HUD uses the BIOS font (`text`); with `hud … glyphs
IMG` (digits 0–9 and icons) it uses HMMM, at most `cells_per_frame` cells
per frame (2). `pages 2` draws on the two pages of a double-buffered
`Canvas` or `BitmapWorld`; under `BitmapWorld scroll` with a strip
(`bottom 24`) the HUD is in `hud_page` at `hud_y`. **Not yet:** `pages 2`.

## L19. `screen`

A scene without logic (§C4).

| Header | Default | Effect |
|---|---|---|
| `picture "f.png"` | none | MSX2: bitmap16, or bitmap256 if the image has more than 16 colours. MSX1: screen 2 tiles (≤ 256 patterns per third). ZX: `.scr` or a PNG that respects the cells. **Not yet.** |
| `music M`, `palette P`, `fade N` | | as for the scenes (§A8). `palette P`, `fade N`: **Not yet.** |

| Line | Semantics |
|---|---|
| `text [color C [on P]] x, y, s`; `text center y, s` | drawn in `enter`. `center` = (32 − len) // 2 on cells, rounded down (D65); the centre in pixels on bitmaps. Over a `picture` the background is transparent (m: 3.5–4.2 kT per letter). `color C [on P]`: **Not yet.** **zt today:** `center` counts cells on bitmaps too |
| `number x, y, V digits n` | redrawn when V changes, like an entry of the HUD |
| `blink x, y, s [every n]`; `blink center y, s [every n]` | n = 32: visible for n frames, hidden for n frames |
| `tile`, `fill`, `blit` | drawn in `enter`. **zt today:** `blit` is not a screen line (`vdp.blit` is) |
| `on BUTTON: STMT` | at the first `pressed` (after the hold-off of §A8) |
| `on key K: STMT` | **Not yet.** |
| `after N: STMT`, `every N [while C]: STMT` | the timers of §A8 (also in the `scene`s); `every` counts the frames with C true |
| `enter: STMT` | after the lines drawn (built 2026-12-01: Boot to Shell's logo), with the screen off (the MSX's display; the Spectrum has none to turn off) |
| `after N or BUTTON after M: STMT` | after N frames, or at the button if at least M frames have passed (built 2026-12-02: Boot to Shell's Panic) |
| `demo` (as a statement) | §L23. **Not yet.** |

- **Every frame:** blink → numbers → `on` in order → `after` in order.
  The first that runs a `go` closes the frame.
- **The screen:** without a `picture` it is `screen tiles` with the font,
  clean, white on black with a black border (D65).
- **`keep`** (D55): no `cls`, sprites off, the screen and HUD of before
  stay (The Rooms's GAME OVER). **`keep actors`**: the actors too, still
  as with `freeze`, with the `effect`s alive (Robotron). `keep actors`:
  **Not yet.**

## L20. `rules`, `flow`

### `rules`

| Line | Semantics | Cost |
|---|---|---|
| `score digits n` | `score` is a **packed BCD** of n digits (⌈n/2⌉ bytes; D29). `score + k` with k constant is an addition with DAA; with k variable (u8/u16) it goes through a conversion first. **Built so far:** `score` is a u16 (0..65535), `score += k`, shown with n digits by the HUD; the packed BCD is not yet | ~100 T (k constant); ~1 kT (k variable) (s) |
| `… extra life every N [max M] [sound S [priority p]]` | at every `score +` that passes a multiple of N: `lives + 1`, at most M (default 9). Built 2026-12-02 (mynos-3rsx.29): after each `score += k` the score is compared with the next threshold (one life a `score +=`) | +~60 T per `score +` |
| `… best NAME [= V]` | the record, `per boot`, initial value V (0). It is updated when leaving the `out` scene (which can still test `score > best`) and when the `flow` goes back to the first scene after a victory (D30, revised). Built 2026-12-03: a `u16`, per boot | |
| `lives n [max m] out SCENE [after k]` | `lives` u8 `per game`. `lose life` takes 1 away; at 0, after k frames (default 0) it does `go SCENE` (D31). Built 2026-12-03: a controller's `hurt` is a `lose life`; at 0 `over` (the scene's `on over:`, then SCENE after k frames, rescaled at 50 Hz) | |
| `counter a, b [max m]` | u8 counters `per game`, saturated at m (255): `c += k` is summed in 16 bits (k is evaluated twice). Built 2026-12-03 | |
| `safe n blink b` | the values of `hurt` when the actor does not give them (90, 4) | |

`new game` resets `score`, `lives`, counters, `var … per game` and worlds
(`forget`); it does not touch `best`. `over [fade N]` runs the scene's
`on over:`, then goes to the `out` scene (after k frames). `on over:` in
a scene runs when the lives reach 0, at once, before the `after k` wait
(the GAME OVER written into Caves's ring). `fade N`: **Not yet.** In
comparisons (`if score > 10000`) the constant becomes BCD (**Not yet**,
with the BCD score).

### `flow`

`done [fade N]` in X goes to the scene after X (a repeated scene is an
error, except for the closing of the ring: D32); in the last one before
the closing it is a victory (`best` is updated). `skip key f5`: in every
scene of the `flow` the key does `done`, in every build; `skip key f5
debug` only with `--debug` (D33). Built 2026-12-03: `flow`, `done` (the
first scene is the flow's); **Not yet:** `skip key`, `done fade N`.

## L21. Combat (§C6)

### Declarations

| Line | Effect | Fields |
|---|---|---|
| `hp N` | hit points | `hp: u8 = N` (reset to N at every `spawn`) |
| `score N` | points given when dying by `hurt` (not by `kill`, `life`, `offscreen`); N may be an expression of the slot's fields, `score POINTS[kind]` (2026-12-03) | |
| `die [effect E] [sound S [priority P]]` | dying by `hurt`: `score + N`, `spawn E` centred on the actor, `play S`, `kill`. The statement `die quiet` does the same without `score` (the grunt on the electrode). **zt today:** E is spawned at the actor's x, y; `die quiet` is the method `die_quiet()` | |
| `hurt [options]` | how it reacts to a hit (below) | `safe`, `knock_t`, `dying` |
| `harms A, B [every n]` | touching A calls `A.hurt(1, self)`. `every n`: **Not yet.** | |
| `strikes A, B [damage n] [once] [every n]` | touching A calls `A.hurt(n, self)` (n = 1); with `once` the shot dies at the first hit (D34). `every n`: the slot tests one frame in n, (slot + frame) % n = 0: Robotron's shot that covers a target for two steps, with half the tests. `damage n`: **Not yet** (the damage is 1) | |
| `stomps A [bounce v] [margin m]` | the Mario-style jump (msxdsl's `hits_from_above`: overlapping, vy > 0, depth ≤ m + vy, m 4): `A.hurt(1)`, vy = v (jump/2), and A does not hurt in that frame (D35). **Built** (2026-12-04) on a single actor: A tests it where it tests `harms` (the stomp first, else the harm), whatever their order; tests/zeta/games/stomp.zt | |
| `deadly` | the actor enters the `deadly` set: `hits deadly` in the methods; at step 5b every actor with a controller and `hurt` tests the set (D36, revised) | |

### `hurt`: the options

```
hurt [safe n] [blink b] [knock v for n] [respawn entry|here|start|checkpoint] [dying n] [sound S [priority p]] [out SCENE]
```

| Option | Default | Semantics |
|---|---|---|
| `safe n` | from `rules`; 90 for the hero, 8 for an actor with `hp` > 1, 0 otherwise | after a hit, n frames without damage |
| `blink b` | from `rules`, 4 | while `safe`, not drawn when `safe & b` ≠ 0. On a hero with a controller: the `hurt` line's (2026-12-03), or the header's |
| `knock v for n` | none | away from the origin of the hit: platformer vx = ±v, vy = −v/2; topdown dx/dy = ±v on the dominant axis; for n frames no input and no change of room (D37) |
| `respawn` | `entry` for the hero of a world, `here` for the others | where it goes back when it loses a life: the entry of the room (`entry_x/y`), where it is, the `spawn` of the room, or the last checkpoint (below). In all cases vx, vy = 0, `on_ladder` false, state `stand`, `safe` re-armed |
| `dying n` | 0 | `dead` state for n frames, still and without collisions, before respawn or `kill` |
| `sound S` | | at every hit taken |
| `out SCENE` | that of `rules` | **Not yet.** |

**`on die: S; S …`** (an actor line, built 2026-12-04): the statements
run in the library's `die`, after the `score`, before the `effect` and
the `kill`, where the actor is (msxdsl's power-up dropped by a squad's
last: `on die: if drop: spawn Item(x = x, y = y)`); not on a `die quiet`.

**`on hurt: S; S …`** (an actor line, built 2026-12-03): the statements
run after the library's `hurt` has taken the hit (not while `safe`), the
life already lost: `on hurt: clear Bomb` (the arcade cannon: the bombs
gone with the hit).

### Semantics of `hurt(n, src)`, run at once

`src` is who hits: a reference to a slot of any pool, with `x`, `y`,
`vx`, `vy`, the box and `src.kind` (the pool); for `hazard` it is the
tile's cell, without velocity; `none` for a call without an origin. In a
`hurt:` written by hand `n` and `src` are implicit (D66). **zt today:**
`hurt()` takes no arguments, the damage is 1, `src` is `hit_x`, `hit_y`.

1. If `safe > 0`, `dying > 0`, `still` or the actor is dead: nothing.
2. `play S`; `safe = n`; the `knock` is armed with the origin `src`.
3. With `hp`: hp −= n (min 0), at 0 → `die`. Without `hp` → `die`.
4. `die`: the hero with `rules lives` does `dying`, then `lose life`, hp
   full again and respawn; the others give `score`, `effect`, sound,
   `kill`.

Castle's "life as hearts" is `hp 3` on the hero (D38). `hp` on a hero:
**Built** on the topdown (2026-12-05, L13); the other controllers not yet. Redefining `hurt:`,
`die:` or `respawn:` in the actor replaces these steps; `super.hurt(n,
src)` calls the library's. `super.hurt` and a redefined `respawn:`:
**Not yet.**

### Respawn and checkpoints (D67)

- **When:** once `dying` is over, `lose life`; if lives remain, the
  respawn (or the actor's `respawn:`) runs at step 4a of the next frame,
  before any actor, with the screen off if it redraws. **zt today:** the
  respawn runs at the hit.
- **`respawn checkpoint`** uses the `checkpoints` of the hero's scroller
  (§L4). The field `view.check` moves on to the next when the hero is on
  the ground, alive and not `still`, with the bottom of the `body` beyond
  the row of the next checkpoint (in the direction of the `waves`).
  **zt today:** it follows the actor's position only, without the ground
  and `still` tests. The
  respawn: empties the non-`keep` pools (`scrolls with view keep` and the
  `effect`s stay), `view.start(t)` with t = row − `rows` // 2, limited to
  the map (for the first checkpoint, the start of the view); the hero at
  (x, 8 · (row − t)), with the `waves` cursor at t. ~35 kT plus
  `show_rows`.

### Collisions at step 5b

| Form | Test | Cost (s, from msxdsl's measurements) |
|---|---|---|
| `harms A` (pool of N against a singleton) | N box tests, skipped if A is `safe` | ~100–175 T per missed test (m: 175 T for `hits_from_above`) |
| `strikes A` (pool against pool) | N × M tests | same; to be limited with `max` |
| `deadly` | every actor with a controller and `hurt` tests every `deadly` slot | same |
| `… every n` | a slot's test in one frame in n | half with n = 2 |
| `on A hits B: …` (scene) | for each overlapping pair, `a` and `b` are the slots. **Not yet.** | same |

An actor killed at step 5b still shows this frame's sprite (D6).

**Built** (2026-12-04): `hp CONST` (a constant's name: `hp BOSS_HP`);
`on hurt:` on an actor with `hp`, at every hit taken (hp already down,
before the `die` at 0: a boss's flash and its point a hit); `safe`
counts down on a single actor without a controller too (a boss stayed
safe for ever after its first hit: only a pool's counted).

**Built** (2026-11-30, without a world, all machines): `hp N` (a field
reset at the spawn), `score N` (added to the game's `score` variable),
`die [effect E] [sound S [priority p]]`, `harms A` (A a singleton: its
`hurt()`), `strikes A, B [once] [every n]` (n a power of 2: the slot
tests when (frame + slot) % n = 0; with `once` the striker dies at its
first hit). The library's methods: `hurt` (hp − 1, at 0 `die`), `die`
(score, then `die_quiet`), `die_quiet` (the effect at the actor's x, y,
the sound, `kill`: LIBRARY's `die quiet`, the grunt on an electrode);
an actor's own `hurt:`, `die:` or `proc die_quiet():` replaces the
library's. **Built** (2026-11-30) for a pool: `hurt [safe n] [blink b]
[knock v for n] [dying n] [sound S]` (safe: by default 8 with `hp` > 1,
0 otherwise; knock: vx or vy = ±v on the dominant axis away from the
one that hit, for n frames instead of its moves; dying: n frames still
and without collisions, then `die`), the anims' states `hurt` (while
`safe`) and `dead` (while dying); `src` is the global `hit_x`, `hit_y`,
which `strikes` and `harms` set before calling `hurt()`. `respawn`: a
hero's only (the platformer's `entry`, the twinstick's `here`). Not
built: `knock` and `dying` on the controllers, `respawn start |
checkpoint`, `deadly`. Built (2026-12-04): `stomps`; a pool's hurt
options (`dying n` …) on an actor without a controller that moves on a
world too (the kit's walkers).

## L22. Effects, short lives, movements (§C7, §C8)

### `effect`

```
effect Puff sprite puff_s anim [0, 1, 2, 3] every 4      # animates and dies
effect Blast max 1 sprite boom_s anim [0, 1, 2, 1] every 4 loop
effect Bonus sprite bonus_s life 60 rise every 4
```

A pool (`max 4` by default) without collisions or input. With `anim …
every n` and without `life` it dies after the last frame (len · n); with
`loop` it starts again and lives until a `clear` or a `go` removes it;
with `life n` it dies after n frames; `rise every n` (or `fall`): y ∓= 1
every n frames. A `spawn` into a full pool is discarded (D39); `die
effect E` centres it on whoever dies (`x + (w − E.w)/2`, `y + (h −
E.h)/2`). **zt today:** at its x, y. ~250 T per frame per slot (s). `freeze` does not stop the
effects.

### Actors: `anim`, `cells`

- **`anim [f, …] every n`** in the header of an actor means `anims stand
  [f, …] every n`; it starts again at every `spawn`.
- **`cells T [size (w, h)]`** instead of `sprite` (D68): the actor is
  drawn with the tiles of T, w × h cells (2 × 2 by default), where x, y
  fall (x >> 3, y >> 3); frame F (the `draw frame F` line, or `look`) is
  the tiles F · w · h on, row by row. Its drawing writes them when the
  cell or the frame changes and erases the cells it left; `kill`, `A[k].kill()`
  and `clear` erase it. It does not blink and uses no sprite: a row of
  six aliens does not break the MSX1's four sprites a line, and on the ZX
  it costs no software sprite. T is loaded at the start. ~200 T a frame
  when nothing changed, ~1 kT (s) a redraw. **Built** (2026-12-03); the
  erase writes the blank (32), not the world's tiles underneath (**Not
  yet**, as `recolor T`).
- **`cells T size (w, h) smooth s`** (s 1, 2, 4 or 8; **Built**
  2026-12-05, mynos-3rsx.53.1.4): a big actor of tiles (up to 32 × 23
  cells: a boss) that moves down s pixels at a time. The compiler makes a
  sheet of T's frames shifted down 0, s, 2s … pixels, each w × (h + 1)
  tiles, the same tile once (`tiles N = shift "T" size (w, h) step s`,
  at T's own numbers: T itself is not loaded, and the sheet must not meet
  the tiles declared after T); x stays a cell's. The drawing
  (zt_cells_rect) writes a row at a time (one address set-up, 32 T a
  byte) when the cell, the frame or the shift changes, and blanks only
  the cells the actor leaves; the name table shown (a scroller's too).
  The shift's rows keep their colours (a pixel row moves with its
  colours): no clash. tests/zeta/games/bigcells.zt. `cells_blank(c, r)`
  (2026-12-05): what such an actor leaves behind is the name at column
  c, row r now, not the blank (a stopped scroller's far field:
  Starvein's bosses leave the stars).

### `life n`, `kill offscreen`

| Line | Semantics | Cost (s) |
|---|---|---|
| `life n` | field `life_t = n` at the `spawn`; −1 at the start of the slot's step 5a; at 0 `kill`, not `die` (D40) | ~30 T |
| `kill offscreen` | after the movement: if the sum of x or of y had a carry (beyond 0 or 255), or if y ≥ `ROOM_BOTTOM` / the bottom of the view, `kill` (D41). With `scrolls with view` it means `GONE` | ~40 T |

### `moves`

Fields `vx, vy: fix`. The `spawn` can overwrite them: `spawn Shot(x, y,
vx 3)`. The `moves` move the `body` (§L11); `E` is an expression evaluated
per slot (a field, `grunt_delay`), where the table allows it.

| Form | Semantics, every frame | Cost (s) |
|---|---|---|
| `moves straight vx a vy b` | x += vx; y += vy | ~150 T |
| `moves patrol speed s [turn walls] [turn ledges] [fly] [axis y]` | a platform body without input: vx = ±s, gravity (unless `fly`), `move` on the world; `turn walls`: turn round if blocked; `turn ledges`: turn round if the floor ahead is missing (`at_ledge`); `flip` follows the direction. On a scroller it works in world rows and tests the tiles of the view where the actor is shown. **Built so far:** `moves patrol speed s`, which without `turn` turns at walls, ledges and the screen's edge; `turn walls` (a solid tile, or the screen's right edge, ahead: it walks off a ledge and falls, the platformer kit's walkers) and `turn ledges` (2026-12-04, tests/zeta/games/patrol.zt); `fly`, `axis y`: **Not yet.** | ~2 kT per slot (m: `Body.move` of a pool) + ~300 T |
| `moves wave vx a period p vy b period q [sine] [bounce walls [xy]]` | square wave (msxdsl's bat). A counter t starts from 0 at the spawn and grows by 1 before the test: vx = a if t & p = 0, otherwise −a; the same for vy with q. The first half-wave therefore has the sign written and lasts p − 1 frames, as in `rooms.py` (D42, revised). p and q powers of two (one bit), otherwise a comparison (+~50 T). `sine`: a·sin(2πt/2p) from a table. `bounce walls`: the `platformer`'s `move` (`solid`, and `platform` falling from above) without gravity; blocked in x, t ^= p; with `xy` also in y, t ^= q. `sine`, `bounce walls xy` and periods that are not powers of two: **Not yet.** | ~300 T; with `walls` ~2 kT |
| `moves chase A speed s [every E] [phase E0] [dirs D]` | every E frames (1 = always) one step towards A on each axis: s, but only if the distance on that axis exceeds s (no jitter). The first step after E0 frames from the spawn (default E). With `dirs D` along the `Aim` direction. After each step `on step:`. `phase E0`: **Not yet.** | ~200 T in step frames, ~60 T in the others |
| `moves wander speed s [dirs 4 \| 8] turn every a..b [toward A [odds n]]` | every a..b frames (at random, each slot on its own) a new direction: at random among the `dirs` (8), or, once in n (2), towards A along the longer axis. With `bounds bounce` it bounces (Robotron's hulk and humans) | ~150 T; ~400 T at a turn |
| `moves shuttle vx\|vy v for E` | v for E frames, then −v for E frames, and so on; E per slot, any value (Caves's lift) | ~150 T |
| `moves fall [gravity g] [max v]` | vy += g (0.25) up to v (4.0), y += vy, without collisions of its own: `on tile` gives them | ~150 T |
| `moves path P speed s [loop \| then kill \| then stop]` | P = `path P = [(x, y), …]` of the build, **relative to the spawn** (`absolute` for the screen; D43); one `move to` per point; at the end it stops (`stop`, default), starts again or dies | ~770 T (m: `move_to`) |

**Order** (D69): `moves`, then the scripts in order of declaration, then
`on step`, `on tile`, `emits`, `bounds`.

### `on tile`, `on step`

- **`on tile F, … : STMT`:** after the movement, if the probe point is on
  a tile with one of the flags F and was not the frame before
  (edge-triggered, as in D25). The point is the centre of the `body`; with
  `moves fall` the centre of its bottom, and before STMT the actor is
  set down on the top of the tile, with vy = 0. `on tile solid: kill` is
  the shot that dies on the wall; Caves's drop is `on tile solid,
  platform, hazard: die`. ~150 T (s).
- **`on step: STMT`:** after each step of `moves chase` (the stride of
  Robotron's grunts: `look ^= 1` and the electrode test).

### `bounds`, `arena`

- **`arena (x0, y0)..(x1, y1)`** at the game or scene level (the scene
  wins). It gives `arena.x0 … arena.y1` and `arena.center`. Without an
  arena the reference is the room or the view (`ROOM_TOP..ROOM_BOTTOM`, x
  0..255).
- **`bounds MODE [sprite]`** applies after the movement, on the `body`;
  with `sprite` on the sprite's rectangle (Robotron, which limits the
  sprite's corner; **Not yet** on a `platformer` or a `topdown`):

| Mode | Effect |
|---|---|
| `clamp` | x, y limited to [x0, x1 − w] × [y0, y1 − h] |
| `bounce` | clamp, and the velocity component of that axis changes sign (vx/vy or dx/dy) |
| `turn` | clamp; vx changes sign and `flip` is inverted (patrol). **Not yet.** |
| `kill` | `kill` when the box leaves |

Cost: ~150 T (s).

**Built** (2026-11-29): `arena (x0, y0)..(x1, y1)` at the game level
only (not a scene's), whole numbers inside 0..256 by 0..192, with
`arena.x0`, `arena.y0`, `arena.x1`, `arena.y1` (not `arena.center`);
`bounds kill` on an actor without a controller (its `hitbox` against
the arena, or the screen; a step past 0 or 255 wraps beyond the far
side, so it dies there too), `bounds clamp` on a twinstick. Of the
`moves`: `moves straight` (x += vx, y += vy, the spawn's values; no
options yet), implied on an actor that a `fire … every` spawns and that
has no `moves`.

**Built** (2026-11-30, without a world): `effect E [max N] sprite S
[anim [f, …] every n [loop]] [life n] [rise | fall every n]` (x, y:
ufix; without `anim` the frame is the spawn's `look`); `life n`;
`moves chase A speed s [every E]` (E a number, a variable or a field:
`every grunt_delay`; the field `mt` counts down to the next step, the
spawn's value is the phase) with `on step: STATEMENT; …`; `moves wander
speed s [every E] [dirs 4 | 8] turn every a..b [toward A [odds n]]`
(`every E` is ours: a step every E frames, E a power of 2, the same
frames for all, msxdsl's `sys.frame & 1`; the turn every a..b steps);
`bounds kill | clamp | bounce [sprite]` (`bounce` reverses `dir` for
wander, the velocity otherwise). An actor of the vocabulary has the
method `act_()` (life, moves, bounds, strikes, harms in that order), so
that an `update:` written by hand runs them and then draws its own
frame; without `anims` the frame is the game's `look`. Not built: `on
tile`, `moves shuttle`, `fall`, `path`, `chase … dirs`, `wander …
sine`, `kill offscreen`, the `wy`, `OFF`, `GONE` and `keep` of `scrolls
with view` (`scrolls with VIEW` is built).

**Built** (2026-12-04, msxdsl's shooter_x): **`bounds kill on W`**: a
`solid` tile of W (a scroller, a world) under the box's centre kills it
too, one `flags_at` a frame (the shots against the cave's rock); an actor
with a world (`world W`, the game's) reads its own without `on`. `on W`
names the world without making the actor a body, as `world W` does.
tests/zeta/games/shooter_x.zt. **`world none`** (2026-12-05): an actor of a game with a world that
is not on it (the game's world is every actor's by default): a plane
over a BitmapScroll, its shots (Archipelago).

### `scrolls with view [keep]`

The actor has `wy: u16` (`wx` horizontally), its world row; `y`, the
screen row, is computed at step 5a′ with `view.screen_y(wy)`. `moves` and
`vy` act on `wy`: when still, it stays on the ground (D44). `OFF`: not
drawn, no collisions and no behaviour (neither `moves`, nor scripts, nor
`emits`), as in `caves.py` (D59). `GONE`: `kill`, unless `keep` (Caves's
lifts and card, which at GONE stay at `OFF`). It is born with `spawn A(x,
wy …)` or from `waves … on tile`. ~150 T (s). **Built so far:** `scrolls
with VIEW`: the live actors' `y` moves with the scenery at each step of
the view. `wy`, `OFF`, `GONE` and `keep`: **Not yet.** On axis x (2026-12-04,
msxdsl's shift_world): the live actors' `x` moves with the scenery, one
that would pass the screen's edge killed (tests/zeta/games/hfollow.zt).

## L23. Firing, spawns, demo and the rest (§C9–§C13)

### `fire`

```
fire Bullet from (x, y) at hero speed 1.25 dirs 32
fire Shot from (x, y + 4) dir move speed 3
```

| Form | Semantics | Cost |
|---|---|---|
| `fire A from (x, y) at B speed v [dirs D]` | `spawn A` at (x, y) with vx, vy = `Aim(D, v)` towards the centre of B (D = 32) | ~570–680 T (m) + spawn ~300 T (s) |
| `fire A from (x, y) dir S speed v` | direction of stick S; with S centred, the last direction (`facing`) | ~300 T (s) |
| `fire A from (x, y) dir d speed v [dirs D]` | d is a number 0..D−1 or `up`, `down`, `left`, `right`. **Not yet.** | ~300 T |
| `… sound S [priority p]`, `… if free` | `if free`: **Not yet.** | |

One `Aim` for each pair (D, set of speeds), shared by all the `fire`s and
by an `Aim` declared with the same `dirs` and speeds that contain them (a
single table). The actor fired takes `vx, vy: fix`, with `dirs D` also
`dir: u8` (0..D−1, the frame of Robotron's shot) and, without `moves`,
`moves straight` (D45). With a full pool the `fire` does nothing. The
controllers' `fire … every N` clause is in §L11.

**Built** (2026-11-29): the controllers' clause `fire A every N dirs 8`
(§L11), on the `twinstick` only: the actor fired gets `vx`, `vy` (fix)
and `dir` (u8) if it does not declare them; the speeds come from a table
of 8 directions at v. Not built: the statement `fire A from … at B`,
`dir S`, `dirs` other than 8, `Aim`.

**Built** (2026-11-30): the statement `fire A from (x, y) at B speed v
[dirs D] [sound S [priority p]]` in an actor's methods: it aims with a
declared `Aim` that has D directions and the speed v, or one made for
it, from (x, y) to B's position (corner to corner: the centres, for
figures of one size), and spawns A there with that step. `place A count
n random in arena | (x0, y0)..(x1, y1) [away (x, y, r)] [(field e,
…)]`, `place each A random in …`: the sprite's 16 × 16 inside the
region, at a distance of r at least (the larger difference), 8 attempts.
`clear A, B`: the pools emptied.

### `emits`

`emits A[(field = v, …)] (every E [phase E0] | chance 1 in N) [from (dx,
dy)] [while C]`: an actor line. Every E frames (per slot; the first after
E0, default E) `spawn A` at the actor's position plus (dx, dy), with the
fields given; `chance 1 in N`: each frame, with that chance (N a power of
2 costs no multiplication); with `scrolls with view` A is born at the
same `wy`. At `OFF` it does not emit; with C false the count stops.
Caves's dripper: `emits Drop every p * 8`. ~60 T per frame (s). **Built**
(2026-12-03; E and N constants, rescaled to 50 Hz like the other times),
after the moves and before `bounds`; not `scrolls with view`, not `OFF`.

### `formation`

```
formation Invaders of Alien grid (6, 4) step (24, 16):
    each kind = row * 3 // 4                  # the members' fields at the start
    march 8 down 8 within 16..=232 every 26..2
    emits Bomb(vy = 2.0) chance 1 in 20 from (6, 8) while player.safe == 0
    on step:
        music tempo (24 - Invaders.count) * 4
        if Invaders.bottom >= 168: over
    on empty:
        wave += 1
        Invaders.start(16, 32)
```

A grid of A's slots that moves together (the invaders, a centipede's
rows, a Galaxian convoy), **built** 2026-12-03 from msxdsl's arcade kit:

- **`F.start(x, y)`** empties A, spawns the grid with its corner at (x,
  y), slot `row · cols + col` at (x + col · dx, y + row · dy) with the
  `each` fields (`row`, `col` are the loop's), and starts it; a scene's
  start stops it, as `F.stop()`. A needs `max` cols · rows at least.
- **The march:** every `period[count]` frames (from `slow` with the whole
  grid to `fast` with one left, in proportion, rescaled to 50 Hz) a step:
  d pixels sideways, or e down (then the other way) when a member's x
  would leave a..b (Zeta's range: `..=` includes b). A step moves one row
  a frame, from the bottom one, each member's `phase` (a field it is
  given, 0 or 1) flipping as it moves: `draw frame kind * 2 + phase`.
- **Its members drawn with `cells`** are drawn by the formation, a row a
  frame as they appear, then as they move: with nothing else to do (no
  `moves`, `anims`, scripts) they have no update of their own (the 24
  aliens cost nothing in the frames they stand).
- **`on step:`** runs as a step starts, **`on empty:`** once when none is
  left (the formation stops before it: `F.start` again for a new wave).
- **`emits B … chance 1 in N | every E`**: from a member chosen at random
  in the grid, none if that one is dead (fewer bombs as it thins).
- **`F.count`, `F.left`, `F.right`, `F.top`, `F.bottom`** (the live
  members' x and y extremes): as the last step began (and at the start).
- **Cost** (MSX1, arcade.zt, 6 × 4, measured over 300 frames of play):
  ~2.2 kT a frame on average, its members' cells included (the march
  0.4, a row's move 0.6, the scan 0.4, the cells 0.9); the whole game
  16.6 kT on average, 33.9 kT at worst (msxdsl's kit: 13 and 41).

### `waves`

**Built** (2026-12-03, on a `Road`, L8): `waves T on R [at Y]:` with
lines `KIND -> STATEMENT`. T is a build-time table of records with `row`
(a course row: 0 the road's start, where its map ends) and `kind` (a
name): a `const` of them, or `csv "f.csv"`. The records sorted by row;
each one's line runs (one record a frame) when its row comes in at the
top of R's view, or with `at Y` when it reaches screen line Y (the
checkpoints under the car); in the line `.f` is the record's field f
(the numbers, as u16) and `.y` its row's screen line (the top). Kinds
without a line are left out; a scene's start sets the cursor back to the
first record, and it moves on once R is pushed (`R.push`). racer.zt:
the traffic, the cans, the checkpoints and the finish.

**Built** (2026-12-04, for msxdsl's shooter kit) on any vertical
scroller too (`waves T on view`, its map's rows the course: `view.at()`,
`view.row_at(y)`, `view.row_y(t)` as a Road's, `view.length` the map's
rows; the cursor runs from the scene's start, as the view moves by
`auto`, `follow` or the game's steps). **The key:** a record's `row`
(the course row, 0 the map's bottom: when it comes in at the top), or,
when the table has `at` and no `row`, `at` (the tiles the view has
travelled, `view.progress()`: msxdsl's shooter waves; `.y` then the
view's top line). **Squads:** `KIND -> STATEMENT every G count N` (G
and N may read the record: `.gap`, `.n`) runs the statement N times, G
frames apart, the first at once; in it `.i` is the spawn's index (0 the
first) and `.last` true for the last (msxdsl's power-up on a squad's
last); `waves … squads S` (1 to 8, 4 by default): at most S squads at
once, a record whose line is a squad's waits for a free one (msxdsl's
shooter: `squads 1`, a wave after the previous one), the others go on.
tests/zeta/games/waves.zt (MSX1, ZX 48K). Built too (2026-12-04,
msxdsl's shooter_x): on a scroller of axis x (cells, smooth) keyed by
`at` (`view.progress()`, the columns travelled; `.y` there is not, a
line that reads it an error of row_y); the waves run in the **scenes**
only, not in the screens (a title, a game over kept over the play: the
shooter's squads came on its title), as `auto` (L5).
tests/zeta/games/shooter_x.zt. **Not yet:** `rows down` (Caves's
shaft), records keyed by a map column on axis x (`row` there), `on tile
T`.

```
waves WAVES on view rows [up | down]:     # or: on view cols, on road rows
    weaver -> spawn Enemy(kind WEAVER) every 16 count 4
    squad -> spawn Air(kind .kind) every .gap count .count
    turret on tile pad -> spawn Turret
    boss -> go Boss
```

- `WAVES` is a `rom` of records with `row` (row of the map, or `at` =
  `progress()` in tiles) and `kind` (enum); the other fields are
  `.field`; the compiler sorts it. At step 4c, when a row enters the
  view, the entries with that `row` run the line of their `kind` (a
  cursor, ~100 T per frame, s). The action is any statement (`go Boss`).
- **The direction:** `up` (the default, the shooters: the view goes up)
  or `down` (Caves's shaft): only the row that enters from that side
  counts, and the cursor goes in that direction; going back does not
  respawn.
- **The `kind`s without a line** are ignored (they serve others:
  `checkpoints`).
- `every g count n`: a squad of n `spawn`s at g frames; at most 4 squads
  at once (`squads 4`), the fifth waits.
- `on tile T` does not read the table: in the row that entered, one A per
  tile T, at x = 8·column and wy = 8·row (~0.5 kT per row, s; with
  `scrolls with view`, D46).

### `place`, `spawns from`

| Form | Semantics | Cost (s) |
|---|---|---|
| `place A count n random in R [away (x, y, r) \| away B r] [(field e, …)]` | n `spawn`s at random positions inside R, `arena` or a rectangle `(x0, y0)..(x1, y1)` (whole box), at a distance ≥ r by the maximum of the differences (\|dx\| ≥ r or \|dy\| ≥ r); 8 attempts per actor, then it is accepted. The fields are evaluated for each spawn (D47). `away B r`: **Not yet.** **zt today:** the fields work only after an `away (x, y, r)` | ~200 T per attempt |
| `place each A random in R …`, `place s random in R …` | the same, but it moves the live slots of A (or slot s) instead of making new ones: Robotron's `scatter` after a death. `place s random in R`: **Not yet.** | same |
| `spawns from W` | the spawns of W's current room. It is automatic at the entry; the statement is for a `main` written by hand. **Not yet.** | ~3.3 kT (m: `populate`) |

### `demo`

**Not yet:** zt does not build `demo`.

| Form | Semantics |
|---|---|
| `demo keys "f.keys"` | a recorded stream (`zt run --record f.keys`): pairs (input byte, frames), RLE |
| `demo random seed s frames n` | random input: a new direction every 8–32 frames, `fire` at random; it stops after n frames |
| `demo` (statement in a `screen`) | `new game`, `seed`, then `go` to the scene after this one in the `flow`, with the input taken from the stream |

The demo ends at the first real key press, at the end of the stream or at
`over`, and goes back to the `screen` that launched it. It does not update
`best` and does `new game` on exit (D48).

### Palettes over time, `tick`

- **`palette schedule A -> B -> C over N steps s` (MSX2):** at step 4d,
  one fade step every N / (s · (k − 1)) frames, where k is the number of
  palettes. 968 T per step (m). `palette.at_end` tells when it has
  finished. **Not yet.**
- **`tick every 2 [on M]`:** steps 2–7 run one frame in two. The compiler
  halves the time constants (`wait`, `every`, `life`, `safe`, `after`),
  doubles the speeds (`speed`, `jump`, `vx`…) and quadruples the
  accelerations (`gravity`, `accel`, `thrust`…), so jumps and timings
  stay the same (D49). **Not yet.** **Built so far** (2026-12-06,
  mynos-3rsx.53.4.2): `tick every N` (1 to 4) with `rate native`: the
  main loop of the scenes waits N frames a step, the times and speeds
  are the game's own (in steps); with `rate 60` an error (the rescaling
  by N: not yet). The music and the effects stay in the frame interrupt.
- **`rate 60` / `rate native`:** §L27.

### `freeze`, scene timers, `banner`

- **Built** (2026-11-30): `freeze` and `thaw` (a scene's loop, `go`
  thaws): a frozen actor runs its `still` (by default: drawn in its last
  pose; an actor's own `still:` replaces it), the `effect`s and the
  actors without a sprite run on. At once, not from the next frame.
- **`freeze`** (a scene or actor statement) arms a bit read by step 5:
  from the next frame, actors still (last pose, no `life`, no collisions
  at 5b), `effect`s alive; HUD, objects, scene scripts and `update` go
  on. `thaw` removes it; `go` always removes it. ~20 T per frame (s).
- **Scene timers:** one u16 counter each, at step 6 before the scripts;
  stopped with `freeze`, at 0 at `enter` and `thaw` (D72). ~40 T (s).
  **Built** (2026-11-30): after the actors and the world's step; `thaw`
  restarts the `every`s, not the `after`s; a constant N rescaled like
  the other times (L27). Robotron's grunt speed-ups and enforcer
  arrivals are two `every` lines (bd mynos-3rsx.11).
- **`banner`** (§A8): the text is written with the scene's font into the
  world's buffer and onto the screen (`World`), into the ring
  (`view.poke`) or with `text` on bitmaps; with `for N` a timer restores
  the cells from the world or from the map. HUD rows excluded. ~1 kT for
  10 letters (s). **Not yet.**

---

# Direct hardware (§B7)

Each operation is an intrinsic: inline code or a runtime routine. Using
one on a machine that does not have it is an error that gives the
alternative (§A10).

## L24a. `vdp` (MSX)

| Operation | Effect (costs m) |
|---|---|
| `vdp.reg(n, v)` | writes R#n (and the BIOS's copy) |
| `vdp.status(n) -> u8` | S#n (MSX1: only 0) |
| `vdp.write(a, v)`, `vdp.read(a) -> u8` | one byte of VRAM (MSX2: the first 64 KB, R#14 set for the address and back to 0; 2026-12-05) |
| `vdp.fill(a, v, n)` | 31 T per byte (MSX2: 19 T) |
| `vdp.copy(src, a [, offset o] [, n k] [, page p])` | ROM/RAM → VRAM, 29 T per byte (MSX2: 18 T). **zt today:** `vdp.copy(T, a [, n [, from]])`, positional, from a ROM table. |
| `vdp.copy3(src, a, …)` | the same in the three banks of screen 2. **Not yet.** |
| `vdp.blit(src, a, w, h [, stride s])` | a rectangle in a name or colour table, 37 T per byte. **zt today:** into a name table, rows of 32 (no `stride`). |
| `vdp.stream(a): put v; …` | one address, then one `out` per `put`; spacing ≥ 29 T (MSX2: 20 T) guaranteed |
| `vdp.names(a)` | R#2; `text`, `tile`, HUD and world follow it |
| `vdp.display on \| off` | R#1 BL (`hide`/`show`) |
| `vdp.border(c)`, `vdp.color(fg, bg)` | |
| `vdp.scroll_y = v`, `vdp.scroll_y` | R#23 (MSX2): acts from the pixel at which it arrives; R#19 moves with it |
| `vdp.line_irq(n)`, `vdp.line_irq off` | R#19 + IE1 (MSX2). **zt today:** `vdp.line_irq(on \| off)` only (IE1), no line number. |
| `vdp.page = p`, `vdp.draw_page = p` | page shown (R#2) and the commands' page (MSX2, bitmap). **Not yet.** |
| `vdp.display_page(n)` | page shown (R#2) (MSX2) (built) |
| `vdp.vram_page(n)` | R#14 (MSX2) |
| `vdp.sprite_tables(p)` | moves the sprite tables into page p (MSX2) |
| `vdp.sprites on \| off` | R#8 SPD (MSX2). **Not yet.** |
| `vdp.hz(50 \| 60)` | R#9 (MSX2) |
| `vdp.palette(P)`, `vdp.palette_color(i, r, g, b)` | 790 T; 72–100 T (MSX2) |
| `vdp.palette_table(T, off)` | the 32 bytes of ROM table T from offset off as the palette (MSX2) (built) |
| `vdp.cmd.fill(x, y, w, h, c [, page p])` | HMMV, ~410 T of issuing. **zt today:** `vdp.cmd.fill(x, y, w, h, c, page)`, the page positional. |
| `vdp.cmd.copy(sx, sy, dx, dy, w, h [, from p] [, to q])`, `copy_t(…)` | HMMM / LMMM TIMP, ~480 T. **zt today:** `vdp.cmd.copy(sx, sy, dx, dy, w, h, from, to)` and `copy_t(…)`, the pages positional. |
| `vdp.cmd.line(x0, y0, x1, y1, c [, page p])` | ~915 T. **Not yet.** |
| `vdp.cmd.pset(x, y, c)`, `vdp.cmd.point(x, y) -> u8` | ~410 T, ~700 T. **Not yet.** |
| `vdp.cmd.move_y(sy, dy, h)`, `vdp.cmd.copy_page(src, dst [, lines n])` | YMMM, HMMM. **Not yet.** |
| `vdp.cmd.put(t, x, y, w, h)`, `put_t(…)`, `get(arr, x, y, w, h)` | CPU ↔ VRAM, LMMC, LMCM. **Not yet.** |
| `vdp.cmd.busy() -> bool`, `vdp.cmd.wait()` | ~150 T; S#2 CE |
| `vdp.putc(x, y, c, ink, paper, page)` | a glyph of the BIOS font at a pixel of a bitmap page, opaque (MSX2) (built) |
| `vdp.print(x, y, "TEXT", ink [, page])` | the BIOS font's glyphs at a pixel of a bitmap page, the ink only (MSX2) (built) |
| constants | `vdp.NAMES`, `NAMES2`, `PATTERNS`, `COLORS`, `SPRITE_ATTRS`, `SPRITE_PATTERNS` of the scene's screen. **zt today:** fixed values (screen 2's), no `NAMES2`. |

**Built** (2026-11-29): `vdp.reg(n, v)`, `vdp.write(a, v)`, `vdp.read(a)`,
`vdp.fill(a, v, n)`, `vdp.copy(T, a [, n])` and `vdp.blit(T, a, w, h)`
(T a ROM table: `const T: rom u8[] = […]`; blit into a name table, rows
of 32), `vdp.show()`, `vdp.hide()` (for `vdp.display on | off`),
`vdp.palette_color(i, r, g, b)` (MSX2), the constants `NAMES`,
`PATTERNS`, `COLORS`, `SPRITE_ATTRS` (0x1E00 on the MSX2's screen 4),
`SPRITE_PATTERNS`; msxdsl's routines, the interrupts off around them. On
the Spectrum each is an error. Not built: `status`, `stream`, `names`,
`border` and `color` (Zeta's `border`, `color` are), `scroll_y`,
`line_irq(n)` (`line_irq(on|off)` is), the pages (`display_page(n)` is),
`sprite_tables`, `hz`, `palette(P)`, `vdp.cmd.line`, `pset`, `point`,
`move_y`, `copy_page`, `put`, `put_t`, `get` (`vdp.cmd.fill`, `copy`,
`copy_t`, `wait`, `busy` are, on the MSX2, their pages positional).

## L24b. `ay` (MSX, ZX 128K)

**Not yet** (none of `ay` is built).

| Operation | Effect |
|---|---|
| `ay.reg(r, v)`, `ay.read(r) -> u8` | a register (MSX: ports 0xA0/0xA1; ZX: 0xFFFD/0xBFFD) |
| `ay.tone(ch, period: u16)`, `ay.volume(ch, v)`, `ay.noise(p)` | |
| `ay.mixer(mask)` | on MSX it keeps bits 6–7 of R7 (the joystick ports) |
| `ay.envelope(shape, period: u16)` | R11–R13 |
| `ay.mute()` | all volumes to 0 |
| `ay.level(ch) -> u8` | the volume the music is giving that channel (the effects' mixer uses it) |
| `ay.CLOCK` | 1.7897725 MHz (MSX), 1.7734 MHz (ZX) |

On zx48 the error proposes `beep`. R14 and R15 on MSX belong to the input.

## L24c. `ula` (ZX)

| Operation | Effect |
|---|---|
| `ula.border(c)` | port 0xFE, bits 0–2; the beeper's bit stays as it is. **zt today:** the beeper and MIC bits written 0. |
| `ula.attr(x, y, a)`, `ula.attr_at(x, y) -> u8` | an attribute (0x5800 + 32y + x) |
| `ula.addr(x, py) -> u16` | bitmap address of column x and pixel line py |
| `ula.cell(x, y, pat, a)` | 8 bytes + attribute, ~250 T (s) |
| `ula.shadow on \| off` | 128K: shows the screen of bank 7 or of bank 5 (port 0x7FFD, bit 3). **zt today:** the call form `ula.shadow(on \| off)`. |
| `ula.draw_to 5 \| 7` | 128K: the screen that `tile`, `text` and the sprites write to. **zt today:** the call form `ula.draw_to(5 \| 7)`. |
| `ula.bank(n)` | 128K: bank n at 0xC000. It belongs to the compiler: an error inside code in a bank |
| `ula.beep(hz, ms)` | beeper, blocking |
| `ula.keys(row) -> u8` | a half-row of the keyboard (port 0xFE) |
| `ula.kempston() -> u8` | port 0x1F |
| constants, build functions | `ula.SCREEN` (0x4000), `ula.ATTRS` (0x5800); `attr(ink, paper [, bright] [, flash])` |

**Built** (2026-11-29): `ula.border(c)` (0–7), `ula.attr(x, y, a)`,
`ula.attr_at(x, y)`, `ula.addr(x, py)`, `ula.beep(hz, ms)` (both
constants; the clock of the machine built), `ula.keys(row)` (the port's
high byte: 0xFE … 0x7F), `ula.kempston()`, `ula.SCREEN`, `ula.ATTRS`. On
another machine each is an error that says to put it under `when zx:`.
`ula.cell(x, y, T, a [, from])` and the build function `attr(ink,
paper [, bright [, flash]])` built too (2026-11-30), and on the 128K
`ula.shadow(on|off)` and `ula.bank(n)` (in a game without a world or a
scroller, which use bank 7 and the second screen themselves; with
`ula.bank` the program must end under 0xC000; not with code banks, which
write the same port; tests/zeta/games/ula128.zt), and `ula.draw_to(5|7)`
(2026-12-01): bank 7 kept at 0xC000 from the boot (the program under
0xC000; not with code banks, `ula.bank`, a world or a scroller), the
runtime's drawing routines moved to the screen chosen by zx_flip (their
instructions marked `;@scr`, the code being in RAM); text, tiles, cls
and the sprites follow it. The tile map that erases the sprites is one
for both screens (tests/zeta/games/drawto.zt). `attr(…)` is `ink + 8 * paper + 64 *
bright + 128 * flash`. Of the other namespaces `vdp` is built (L24a,
and `vdp.cmd` for the bitmap screens, L9); `ay` and `bios` are not.

## L24d. `bios` (MSX)

**Not yet** (none of `bios` is built).

| Operation | Effect |
|---|---|
| `bios.call(addr)` | calls an entry with the registers set in `asm` |
| `bios.chgmod(n)`, `bios.chgclr()` | mode and colours (used by `screen`) |
| `bios.snsmat(row) -> u8` | a row of the keyboard matrix |
| `bios.gtstck(n) -> u8`, `bios.gttrig(n) -> bool` | joysticks and buttons |
| `bios.beep()`, `bios.kilbuf()` | |
| `bios.pal -> bool`, `bios.version -> u8` | 50 Hz (bit 7 of MSXID1); MSXVER (0x002D) |
| `bios.NAME` | system variables by name: `JIFFY`, `FORCLR`, `BAKCLR`, `RG1SAV`… (read and write) |

A call that can re-enable interrupts closes the DI region in progress, as
in msxdsl ("VRAM timing").

## L25. Decisions taken here

To be reviewed. Each one says where the SPEC is silent or where it
departs from msxdsl. D1–D50 are from v0.2 (accepted; those revised in
v0.3 say so), D51–D80 from v0.3, from the second round (`round2/`,
`CHANGES-v0.3.md`; validation notes, not in the repository).

| # | Decision | Why |
|---|---|---|
| D1 | `world W = rooms … tiles T` is `World`, `… cells IMG` is `BitmapWorld rooms`: a single keyword, the argument chooses the type. The scrollers remain `object`s. **Not yet:** `… cells IMG`. | §B5 and §C11 use two forms; a single line for the common case |
| D2 | `vblank`, `split`, `present` and `step` (with `auto`) of the objects are installed by the runtime in the scenes that use the object. `vblank:`/`line at` written by hand remain allowed and remove the implicit ones. A `line at` in a scene with a scroller that owns R#19 is an error. **Not yet:** `line at` written by hand. | the example of §A8 writes them by hand; they are always the same two lines |
| D3 | `flags Tile` belongs to the library (bits 0–4); the game adds 3 bits with `flags Tile += …`. **Not yet:** `flags Tile += …`. | msxdsl's flags (bits 5–7 free), G11 |
| D4 | the legend's actions are in a 256-byte table of action indices, not in the flag bits | six actions do not fit in three bits |
| D5 | an actor's world is bound at build time (`on W`, or the only one); if there is more than one it is an error | no pointers in the game; it is like `static` in msxdsl |
| D6 | a slot born in the frame starts at the next frame (one bit per slot); the declared collisions are at step 5b, after all the actors; whoever dies there still shows this frame's sprite | final positions and a deterministic order; it costs little |
| D7 | the assets `map … = csv/txt` and `image … = png … cells (w, h)` are assumed | the SPEC uses them without declaring them |
| D8 | `World` also has `bottom`. **Not yet.** | the cost is nil; a HUD at the bottom with the rooms |
| D9 | beyond the grid the edge of a room is a wall | msxdsl does not say |
| D10 | `on room:` merges msxdsl's `on_loaded` and the room-change hook: it runs after the decoding and the spawns, before the upload | two hooks that are almost the same |
| D11 | the world's pools are the actors named by `spawn` (no `pools=`); at a change of room all the pools are emptied except the hero and `keep` (shots and effects too). A scroller's legend gives only flags and `spawn` | msxdsl emptied only the pools listed; a shot that stays in the new room is a bug |
| D12 | on the ZX a change of room stops the game for two frames: the 128K draws on the shadow screen and then swaps, the 48K goes through black attributes | report rooms-castle §5; sprites erased from the new map would dirty the old one |
| D13 | on the ZX a tile has two colours per cell; more is an error | the ZX cells |
| D14 | `BitmapWorld`: actors still during `DRAWING`; the hero's input ignored in `LEAVING`; exits off during the change | the screen is off; it is Ixtal's lesson |
| D15 | `BitmapWorld` MSX2 only; the MSX2+ variants removed (`scroll "xy"`, horizontal hardware scroller) | Part E |
| D16 | `split` is not an argument of `Scroller hardware`: `SPLIT` is derived from `top`/`bottom`. The example of §B5 (`rows 23, split 168`) is to be read `rows 21, bottom 3` | 23 + 3 rows do not fit in 24 |
| D17 | the scrollers have `auto d [every n]` and `follow A margin (…)` | the shooter and Caves's camera, without `update` |
| D18 | `Scroller cells` on zx128 uses screens 5 and 7 as the two name tables; on zx48 a step is drawn behind the beam and lasts two frames | §B5 "reduced window" did not say how (v0.3: the step at 92 cells per frame, D62) |
| D19 | `Road(list of rows)`: the compiler derives row types and `track`; on MSX2 the road uses R#23 by itself (`cells` forces it onto two tables) | the example `Road(track, tiles road_t)` of §B5; less to write |
| D20 | `Canvas` on ZX: `pages 2` only zx128, `clean` in a RAM bank | |
| D21 | the Canvas's `present` is implicit at the end of step 7 if something was drawn in the frame | like the world's `present` |
| D22 | ranges in `anims` follow §A2: the example of §C5 `walk 1..2 every 8` is to be written `1..=2` | a single rule for ranges |
| D23 | the controller's box is the `hitbox`, or else the sprite; `width` changes the width | msxdsl had `w`/`h` separate from the hitbox (ambiguity of the rooms-castle report) (v0.3: `body` and `hitbox`, D57) |
| D24 | `ladders` on by itself if the world has `ladder` tiles; the jump is `jump` if declared in `controls`, otherwise `fire`; running is `fire2` | §B4 gives `fire`/`fire2` by default |
| D25 | the tile actions are edge-triggered (touch: the cell changes; bump: movement refused towards a solid tile); `hazard` is by contact, at the centre and at the feet | msxdsl tested the centre at every frame; a pickup must not repeat |
| D26 | `say lines F`: the k-th tile of that type in the map says line k. **Not yet.** | LANDFALL Base's terminal |
| D27 | in the HUD the leading zeros are there for `score`/`best`; for the rest spaces | (v0.3: zeros for all, D78) |
| D28 | the HUD redraws at most one changed entry per frame (in turn), `budget n` to raise it. **zt today:** an entry is redrawn when its value changes; no `budget`. | §C3 "at most one entry per frame" |
| D29 | `score` is a packed BCD of `digits` digits, not `u16`/`u32` as in §C1; it is compared with converted constants | a digit is added and shown without divisions (msxdsl: 4.5–5.5 kT to show a u16) |
| D30 | `best NAME [= V]`; it is updated at `over` and at a victory (`done` of the last scene of the `flow`) | §C1 "at the end of the game" (v0.3: when leaving the `out` scene, D74) |
| D31 | `lives … out SCENE after k`: at zero lives one goes to the scene after k frames (0 by default) | the time to see the death |
| D32 | in `flow` a repeated scene is an error, except for the closing of the ring. **Not yet** (no `flow`). | `done` must know where to go |
| D33 | `skip key` is there in every build; `debug` limits it to `--debug`. **Not yet.** | §C2 says "debug", §B8 removes only `log`/`mark` |
| D34 | `strikes A` leaves whoever hits alive (sword); `once` kills it at the first hit (shot). Repeated hits are stopped by the target's `safe` (8 frames by default with `hp` > 1) | §C6 does not say what happens to the shot |
| D35 | `stomps A [bounce v]`, new | msxdsl's `hits_from_above`, asked for by the platform kit |
| D36 | every actor with a controller and `hurt` tests `deadly` by itself | Robotron: declaring `deadly` on the robots is enough (v0.3: at step 5b) |
| D37 | `knock`: platformer vx = ±v, vy = −v/2; topdown on the dominant axis; no input and no change of room for n frames | Castle, LANDFALL, Ixtal |
| D38 | a hero with `hp` uses hearts: at 0 it loses a life and the hp go back to full; without `hp` every hit costs a life; `dying n` | Castle (hearts), The Rooms (a life at every hit) |
| D39 | the `spawn` of an effect into a full pool is discarded; `max 4` by default | an effect is only there to be seen |
| D40 | at the end of `life` there is `kill`, not `die` (no points, no effect) | a shot that goes out gives no points |
| D41 | `kill offscreen` uses the carry of the sum of the coordinates | it costs a conditional jump |
| D42 | `moves wave` is a square wave (the `t & 64` of msxdsl's bat), `sine` on request; `bounce walls` flips the phase. **Not yet:** `sine`. | the tested behaviour of The Rooms (v0.3: counter and axes, D79) |
| D43 | the `path`s are relative to the spawn (`absolute` for the screen) | the same path from several places |
| D44 | with `scrolls with view` the movement acts on `wy` | an actor that is still stays on the ground |
| D45 | the actor fired by `fire` takes `vx, vy` and `moves straight` if it has no `moves` | `actor Shot max 4 sprite shot_s life 40 kill offscreen` (§C7) works as it is |
| D46 | `waves`: table sorted by row, 4 squads at once, `on tile` scans the row that enters. **Not yet.** | Sky Raid, LANDFALL |
| D47 | `place … away`: distance as the maximum of the differences, 8 attempts, then it is accepted | cheap on the Z80; Robotron |
| D48 | `demo`: `new game` + `seed` + the next scene in the `flow` with fake input; it ends at the first key, at the end of the stream or at `over`; it does not touch `best`. **Not yet.** | §C12 does not say what |
| D49 | `tick every 2` halves the timings, doubles the speeds and quadruples the accelerations. **Not yet.** | §C13 "without rewriting the timings": the jumps stay the same too (v0.3: also 50/60 Hz, D58) |
| D50 | signatures of `vdp`/`ay`/`ula`/`bios` as in L24a–d; `vdp.scroll_y`, `vdp.page`, `ula.shadow on/off` in the form of a property or a statement, as in §B7. **Not yet:** the property and statement forms. | §B7 gives only the names |
| D51 | the order of declaration between files: the root, then the others in alphabetical order, then the `use` folders; no `order` keyword | Robotron A1; one rule is enough, `--report` shows it |
| D52 | the vocabulary's words are reserved only at the head of a declaration; the building blocks only after `control` | Caves: the fields `jet`, `look` |
| D53 | enum members scoped to the enum, bare where the expected type is the enum | Caves: `Kind.card` and the singleton `card` |
| D54 | the implicit drawing is for an actor without an `update:` written by hand (v0.6: before, it stayed if `update:` did not contain `draw`, which drew LANDFALL's scene-drawn actors twice); the `draw [options]` line gives its options (built 2026-12-03); drawing is at 5a′ | Robotron G9, Caves (the Slab) |
| D55 | `go` empties all the pools; `screen … keep` keeps the screen, `keep actors` the still actors too. **Not yet:** `keep actors`. | Rooms G4 and Robotron G6 are a single construct |
| D56 | a game `hud` belongs to all the `scene`s without a `hud` of their own and stays in the `screen … keep`s; no `hud … in S` | Rooms and Robotron: the rule covers both |
| D57 | `body` (movement) and `hitbox` (collisions), each by default the other, then the sprite; `width` is a shorthand | Caves (12×16 against 10×14) |
| D58 | `rate 60` by default: on the ZX timings × 5/6, speeds × 6/5, accelerations × 36/25; MSX at 50 Hz not rescaled; `hz` for code written by hand | Rooms: the ZX ran at 5/6 |
| D59 | at `OFF` no behaviour; `follow` right after the actor followed; conversion and implicit drawing at 5a′ | Caves: camera without lag, crawlers still out of view |
| D60 | `'.'` and `' '` without an entry are tile 0, `empty` | Rooms: `'.': empty` in every world |
| D61 | the hero's `spawn` applies only to `start` and `enter` | `rooms.py`: coming back into (0, 0) the hero does not go back to `@` |
| D62 | `Scroller cells` on the zx128: `chunk 92`, one row every 8 frames | D18 added up 24 cells × 8 frames = 192, not 736 |
| D63 | the `hurt` state only after a non-fatal hit, for `knock … for n` or `safe` frames; the respawn clears it | Rooms (frame 0 after the respawn), Caves (the moth: 6 frames) |
| D64 | `cut` absent by default: the jump is always full | `rooms.py` (`hop(j, JUMP, JUMP)`); msxdsl's `hop` has no default |
| D65 | `center` = (32 − len) // 2; white on black, black border | `rooms.py` (THE ROOMS at 11, PRESS SPACE at 10) |
| D66 | `harms` and `strikes` pass `src`; in `hurt:` `n` and `src` are implicit | Robotron G10 (the hulk pushed back), Caves |
| D67 | the respawn runs at 4a of the next frame, replaceable with `respawn:`; `respawn checkpoint` with the scroller's `checkpoints`; `safe` is re-armed | Caves (the screen off halfway through 5a) |
| D68 | `cells T [size (w, h)]`: an actor made of tiles, without sprites, redrawn when its cell or frame changes (built 2026-12-03; it moves: msxdsl's aliens) | Robotron (the electrodes), ZX without software sprites, the arcade kit |
| D69 | in an actor: `moves`, scripts in order, `on step`, `on tile`, `emits`, `bounds`; all scripts advance by themselves. **zt today:** `emits` right after the moves, before the scripts | Robotron A14 |
| D70 | the beep derived from `tone`: one step per frame, f = clock / (16 · period), `ms 3`, volume 0 silent, `noise` → `beep noise`; `period` in MSX units, rescaled on the 128K | Rooms G2: five `when zx48` lines fewer |
| D71 | ZX sprites in order of y behind the beam, with the rows restored before drawing (§L27). **zt today:** all erased, then all drawn ORed (no sort, no mask). | Rooms: the LIBRARY did not say how to avoid the flicker |
| D72 | `freeze`: actors still and without collisions, effects, scene scripts and `update` alive, timers stopped; the timers restart at `enter` and `thaw` | Robotron G5, G15 (the `round` script) |
| D73 | a single hook, `on tile F`, for the shot that dies on the wall and the drop that lands; with `moves fall` it sets the actor down | Caves: `kill on solid`, `on land` |
| D74 | `best` is updated when leaving the `out` scene | Robotron: "NEW HIGH SCORE" |
| D75 | `still while C`: no behaviour and no collisions, only `look`. **Not yet.** | Caves: the airlock, without a rewritten `hurt:` |
| D76 | `scene X world W`: `W.start` before `enter`, the hero is born from the world or from the first checkpoint. **Not yet.** | Rooms: `enter: level.start` in every game |
| D77 | `sprites clash`, `reduce` allowed on all targets, without effect where they are not needed | Rooms, Robotron: fewer `when zx` lines |
| D78 | in the HUD leading zeros for all numbers; `spaces` to remove them. **Not yet:** `spaces`. | msxdsl's `Hud.score` |
| D79 | `moves wave`: t from 0, +1 before the test, first half-wave with the sign written; `bounce walls` = the platformer's `move`, phase only in x; `xy` for both. **Not yet:** `xy`. | `rooms.py` (`t & 64`, `t ^= 64`) |
| D80 | `moves wander … toward A odds n`, `moves chase … every E phase E0` with `on step`. **Not yet:** `phase E0`. | Robotron: hulk, humans and grunts without `update` |

## L26. Text assets, banks, colours, fonts (§B1–§B3)

| Form | Semantics |
|---|---|
| `txt "f.txt"` (tiles, sprites) | one character per pixel; frames side by side, separated by a column of spaces, rows separated by an empty line (the rule of `rooms "f.txt"`, §L1). A frame smaller than the cell is completed with `.` |
| `palette {c: colour, …}` (tiles) | the inks; `.` is the paper (black, or `paper C`). **Not yet:** `paper C`. |
| `color C` (sprites) | the only colour; `.` transparent |
| `dedupe` | equal cells merged; `T.map` (`w`, `h`, cells) for `blit`; with `mirror` also the mirrored cells (not MSX2). **Not yet:** `dedupe` on `txt` tiles; `mirror` on tiles. |
| `reduce` | the two most frequent colours per unit (row of 8 on MSX, cell on ZX); a warning with the number of cells changed. **zt today:** on the ZX only, without the warning. |
| `cycle T ink [c, …] every n` | at 4d: MSX1 rewrites T's colour table (~0.3 kT per tile), MSX2 a palette entry reserved for T (~100 T), ZX the attributes of the cells with T (a list built at the upload, ~30 T per cell). **Not yet.** |
| a bank (`sprites spr = png "d/*.png"`, `sfx fx = afb "f.afb"`) | the names of the files, or of the entries of the `afb` (or of `names "…"`), under the bank's name; the order is alphabetical, or the file's. **Not yet:** `sprites spr = png "d/*.png"`. |
| `font T [from N] [chars S]` | the glyphs are the tiles of T from N, in the order of S (default: space, 0–9, A–Z); a missing character is a build error that names it. **Not yet.** |

**The derived beep** (D70): for each step (volume v, period p) of a
`tone`, on the zx48 a square wave at 1,789,772.5 / (16 · p) Hz for `ms` ms
(3) within the frame, silent with v = 0; `noise` gives random bits. A
`beep […]` clause written out replaces it. On the 128K the period is p ·
1.7734 / 1.7898.

## L27. ZX: sprites, controls, 50 Hz

**Software sprites without flicker** (D71). At step 3, on the ZX, the
list is sorted by y (insertion sort, ~30 T per sprite when nearly
sorted). After the interrupt the beam is in the top border (~14 kT before
the first line): the runtime goes from top to bottom; for each sprite it
restores from the map the old cells, not yet restored, of the rows of
cells the new one covers, then draws it masked; the old rows below are
restored when a sprite reaches them, or at the end. Each pixel line the
beam advances by 224 T (228 on the 128K): a sprite finished before the
beam reaches it never flickers, a late one tears for one frame.
**zt today:** all the sprites erased, then all drawn ORed (no sort, no
mask). (An estimate by `--report` of the sprites ahead of the beam: IDEAS.md.)

**Controls** (§B4): `cursors` = 5–8 (fire 0); `joy 1` = Kempston (port
0x1F: bits 0–3, 4 `a`, 5 `b`); `joy 2` = Sinclair (6–0). Default: `move`
= cursors, QAOP, Kempston; `fire` = space, `a`; `fire2` = M, `b`.
**zt today:** `move` = cursors, QAOP; `fire` = space, 0; `fire2` = M; no
Kempston.

**50 and 60 Hz** (D58). With `rate 60` (default) on the ZX targets the
compiler multiplies by 5/6 the vocabulary's time constants (those of
D49), by 6/5 the speeds and by 36/25 the accelerations, rounding to the
frame (≥ 1) and to 8.8; the `period`s of the waves become comparisons.
With `tick every 2` the factors multiply. Code written by hand does not
change: it uses `hz` (§A4). The `mml`s are compiled for the target's
frequency.

**A phase of its own on a machine** (bd mynos-3rsx.13). Some phases do
not translate: LANDFALL's Caves is a shaft the camera follows at 4
pixels a frame while the pilot falls, and `Scroller cells` on the
Spectrum moves a row every 8 frames (L5, D62), about 1 pixel a frame. A
`when zx:` around a few lines cannot make that up; the phase is written
again for that machine, as a scene of its own under `when`: on the
Spectrum a flip-screen shaft (a `World rooms` of rooms stacked one under
the other, the room changing when the pilot leaves the bottom edge, L1),
on the MSX the scroller. The rest of the game (the HUD, the rules, the
other scenes, the actors) is shared; the `flow` names the scene, and the
two versions keep its name. The cost of the decision is a second level
design for that phase, made once: the map is the same shaft cut into
rooms of 22 rows. Build both and test both: the scenarios of the phase
carry `# on:` (Part D).

# What the compiler does today (MSX1, MSX2, zx48, zx128)

Phase 3 (bd mynos-3rsx.4) built the part of this annex that The Rooms and
Castle of Shadows use. Where the compiler departs from the text above, or
adds to it, it says so here.

| Part | Built | Notes |
|---|---|---|
| Scenes and screens (§A8, §C4, §L19) | `scene`, `screen [keep]`, `on fire:`, `after N:`, `blink … every N`, a scene's `every N [while C]:` and `after N:`, `Pool.count`, `Pool.MAX`, `run`, `go`, `new game`, `music S` / `music keep` | a scene's `var`s are its own and are set (to their value, or 0) each time it begins |
| `World rooms` (§L1) | `rooms "f.txt"`, `rooms tiled "f.tmx"`; `top`; the hero; `start` (forget and enter; the tiles too unless the game loads them with `load_tiles`), `step`, `hero_step`, `animate`, `load_tiles`, `flags_at`, `tile_at`, `span_v`, `span_h`, `clear_column`, `entry_x/y`, `rx`, `ry`, `cur`, a flag's bit by name (`level.door`) | rooms are in ROM as fills (a count, a tile) and literals (128 + a count, the cells); a room change turns the display off, decodes in its frame and uploads at the next; the step's hero part (edges, pickups, doors, hazards) runs right after the hero's behaviour, or where the game calls `W.hero_step` (msxdsl's Hero.update: before its draw), the tile animation (skipped while a room waits for its upload) and the hud after the actors; `on room: STATEMENT` in the legend; a born actor with `home_x`/`home_y` gets its birthplace |
| Tile actions (§L17) | `pickup …`, `key C, …`, `door opens with C …`, `exit if C: STATEMENT`, `hazard` | a game's own flags take bits 5..7 in order; the hero's `hazard:` method, if it has one, runs instead of `hurt` (Castle: spikes send it back to the room's entry) |
| `platformer` (§L12) | speed, jump, cut, gravity, fall, climb, coyote; `anims`; `jump sound`, `hurt sound … safe N` | the building blocks are the methods `walk_(mx)`, `ladder_(my) -> bool`, `hop_() -> bool`, `move_()`, `pose_()` (state and frame), `look_()` (pose and draw), `at_ledge_()`; an `update:` of the actor uses them |
| Movements (§L22) | `moves wave … bounce walls`, `moves patrol speed v`; `body` gives an actor without a controller the same physics | |
| `harms A` | the actor's update calls `a.hurt()` on contact | |
| Scripts (§A7) | `wait N`, `next frame`, `until C`, `move to (x, y) speed s [max n]`, `step`, `restart`, `X[i].restart` | msxdsl's ScriptRunner's frames; a script's `let` needs a type (it lives in the actor) |
| `rules` (§L20) | `score [digits n]`, `lives N [out Scene]`, `counter NAME` | |
| `hud` (§L18) | `NAME at x [digits n] [zeros]`, `tile T.name at x`, `NAME at x icon T.name max n`; `top`, `bottom` | redrawn only when the value changes |
| Sound (§B3) | `song = mml a: … b: … c: … [once] [volume n]`, `sfx = tone volume […] period […] [noise]`, `sound S [priority p] [channel c]`, `music S`, `music stop` | the MML compiler is msxdsl's, byte for byte |
| Art (§B1, §B2) | `tiles = txt` (a palette), `tiles = png [bg C]`, `sprite = txt / png` with `layers 2`, `mirror [width W]`, `count` | msxdsl's conversions, byte for byte |
| Screen | `fill x, y, w, h, t`, `tile x, y, t`, `ink FG on BG [third N]`, `text center y, "…"` | |
| `when T: … else: …` | the declarations of the machine built (msx1) | |
| `twinstick` (§L15), `arena`, `fire … every` | see their "Built" notes | Robotron's controls; `topdown` built; `ship`, `racer` not yet |
| Robotron (msxrobotron) | tests/zeta/games/robotron.zt, the whole game for the MSX2 and the MSX1 | with the vocabulary (twinstick, effect, chase, wander, bounds, strikes, harms, score, die, fire at, place, freeze): 513 lines, 746 written by hand like the original; its title and its HUD are the original's to the letter |
| Controls (SPEC §B4) | `controls:` with `stick` and `button` lines: `cursors`, `joy N [a \| b]`, `keys "UDLR"`, `key K`, `on M` | the game's own reading routine (Controls.asm); without the block, the runtime's defaults |

Not built yet: the other controllers, `say`, switches (`fire … every`,
the combat words `strikes`, `hp`, `knock`, the scrollers, MSX2 and ZX
are built).
