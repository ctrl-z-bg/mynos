# Zeta: a language for Z80 games (MSX1, MSX2, ZX Spectrum 48K/128K)

*SPEC v0.4 (2026-11-30): the design after building it. v0.3 (2026-11-28)
was the design of phase 0, on paper; v0.4 keeps it and says, part by
part, what zt builds today (the **Built** notes), and where building it
chose differently the text now says what is built: §H, "v0.3 → v0.4",
lists those changes and why. The name and the extension (`.zt`) are
provisional. Keywords and code are in English. This file and its annex,
`LIBRARY.md`, live in `packages/zeta/doc/`; `GUIDE.md` is the short guide
for an agent; the work is tracked by the bd epic mynos-3rsx.
The validation material stays outside the repository, in the developer's
`tmp/zeta/` area: v0.1 (`SPEC-v0.1.md`), the reports of the first paper
round (`validation/`) and of the second (`round2/`), the list of changes
(`CHANGES-v0.3.md`) and the analysis of msxdsl (`msxdsl-ocaml-analisi.md`).*

*Checked form by form against zt on 2026-12-02 (mynos-3rsx.46, as
LIBRARY in mynos-3rsx.31). Where zt does not match the text:
- **Not yet** marks a form zt does not build (in an example, a `# not
  yet` comment);
- **zt today:** says what zt does where it differs;
- **Built so far:** says which part is built.

A claim without a mark is what zt does.*

**The criterion:** do a lot by writing little. A game is written by
*declaring* what it is, with a game vocabulary whose behaviours are
already there (Part C). Only what is the game's own is programmed. Under
it there is a complete procedural language (Part A), which is the escape
hatch: an `update:` written by hand always replaces the default
behaviour.

**The targets:** MSX1, MSX2, ZX Spectrum 48K and 128K, from the same
source. What a machine lacks is a compile error that gives the
alternative (§A10).

**The defaults are the tested ones.** Where Part C has a default value, it
is msxdsl's behaviour in the acceptance games: whoever rewrites an msxdsl
game declares only where it departs from it.

A complete game, The Rooms (msxdsl's acceptance program,
`examples/games/rooms.py`), the same as the original except for the
differences listed in `round2/rooms-round2.md` (validation notes, not in
the repository):

```
game "The Rooms" for msx1, zx128

tiles rooms_t = txt "tiles.txt" names "empty brick ladder spikes coin platform heart" \
    palette {'R': dark_red, 'Y': dark_yellow, 'G': gray, 'O': light_yellow, 'C': cyan, 'L': light_red}
sprite hero_s = txt "hero.txt" size 16 mirror color light_green     # 5 frames
sprite bat_s = txt "bat.txt" size 16 color magenta
sprites clash                                                       # ZX: the colour in the cells
song tune = mml "tune.mml"
sfx jump_s = tone volume [13, 12, 10, 8, 6, 3] period [200, 170, 150, 130, 120, 110]
sfx coin_s = tone volume [14, 14, 12, 10, 8, 4] period [60, 60, 45, 45, 45, 45]
sfx hurt_s = tone volume [15, 14, 13, 11, 9, 7, 5, 3] period [12, 20] * 4 noise

rules:
    score digits 6
    lives 3 out Over
    counter coins

world level = rooms "rooms.txt" tiles rooms_t top 1:   # '.' empty by default: not yet
    '#': brick solid
    'H': ladder ladder
    '^': spikes hazard
    'o': coin pickup score 10, coins + 1, sound coin_s priority 1
    '=': platform platform
    'b': spawn Bat
    '@': spawn Hero

actor Hero platformer speed 1.5 jump -4.0 hitbox (0, 0, 12, 16) sprite hero_s:
    anims stand 0, walk [1, 0, 2, 0] every 6, air 1, climb [3, 4] every 10
    jump sound jump_s
    hurt sound hurt_s priority 2

actor Bat max 3 sprite bat_s anim [0, 1] every 8 hitbox (0, 0, 16, 8):
    moves wave vx -1.0 period 64 vy -0.5 period 16 bounce walls
    harms Hero

hud top:
    score at 0
    tile rooms_t.coin at 10; coins at 11 digits 3
    lives at 26 icon rooms_t.heart

screen Title:
    text center 8, "THE ROOMS"
    text 5, 11, "COINS, LADDERS AND BATS"
    text center 16, "PRESS SPACE"
    on fire: new game; go Play

scene Play world level music tune          # not yet: world W (and zt wants the ':')

screen Over keep:
    text center 12, "GAME OVER"
    after 150: go Title
```

That is 42 lines of declarations and code, without the art (`tiles.txt`,
`hero.txt`, `bat.txt`, `rooms.txt`, `tune.mml`: in msxdsl, ASCII art in
the source), against the 156 of `rooms.py`; the second round measured 51
(§H). The procedural part is `on fire: new game; go Play` and `after 150:
go Title`. The rest comes from the defaults: no short jump, `hang` on the
first frame of `climb`, no `hurt` state after the respawn, the wave that
starts with the sign written, `'.'` empty (**Not yet**), the zeros in the HUD, the
music that stops in the scenes that have none. The x of COINS is written
because `rooms.py` does not centre it as it does the other two lines. On
the ZX 128K the same source runs with the sprites in software and the
music on the AY. With `zx48` among the targets one more line is enough
(`music none on zx48`): the effects become beeps derived from the `tone`s
(§B3).

---

# Part A — The language

## A1. Files, modules, two times

- **The game is a folder.** The file with the `game` line is the root; the
  other `.zt` files in the folder are part of the game, except those with
  a `game` line of their own (other games: a folder of examples holds
  several). All names are
  **global to the game**, so the scenes, actors and variables of one file
  are used in the others without imports. A name that starts with `_` is
  private to its file (**zt today:** it is not: another file reads it,
  with no error). `caves.Pilot` is allowed, for clarity, but not
  required.
- **A namespace per file** (built 2026-12-01): a name declared at the top
  of two of the other files (not the root, whose names are everyone's)
  is each file's own, with no error and no prefix by hand: inside its
  file it is written as it is, from another file `caves.MSG_N`. Its
  labels carry the file's name (`t_run__LEFT`). The names in a CSV that a
  file reads are looked for in that file first. A name the root also
  declares is still an error.
- **Cycles between files:** allowed. Scenes that call each other in a ring
  (`Title → … → Title`) are not a problem. Only the *build values*
  (constants, assets, objects) must form a graph without cycles; a cycle
  there is an error that names it. **zt today:** a constant may name a
  later one, and a cycle of them is "A is defined in terms of itself" (one
  name, not the cycle); an asset's options take only the constants
  declared before it.
- **Shared folders** are used with `use "../comune"`: it adds that
  folder's `.zt` files to the game.
- **Assets** are looked for in the game's folder; `assets "DIR"` (a line
  in the root) gives the asset paths another base (**Not yet**). The build reads only
  there and in the game's folder (**zt today:** a path may leave it: `../`,
  an absolute path).
- **The order of declaration**, where it matters (updating the actors, the
  sprite list, collisions), is the file's; between files, first the root,
  then the other files in alphabetical order, then the `use` folders.
  `--report` prints it. For another order, the declarations are moved
  (D51).
- **The first scene** is the first of the `flow`; without a `flow`, the
  first `scene` or `screen` declared; a `main` written by hand wins.
- **Two times:**
  - *At build time* the compiler evaluates the constants, the assets, the
    objects and the `fn` functions.
  - *In the game* the bodies of `main`, of the `proc`s, of the methods, of
    the scripts and of the `on` blocks become Z80.
  - A `proc` is never folded at build time: that is what `fn` is for.

## A2. Lexicon

- **Indentation** as in Python: a block opens with `:`. Comments with `#`.
  Inside `( )`, `[ ]`, `{ }` a line continues freely; a line that ends
  with `\` continues on the next one. `;` separates several statements on
  the same line.
- **Literals:**

| Form | Examples |
|---|---|
| integers | `42`, `0x1F`, `0b1010`, `'A'` (the character's code), `1_000` |
| fixed point (8.8; rounded to the nearest, with a warning if inexact; **zt today:** halves to even, no warning) | `1.5` |
| strings | `"…"` |
| booleans | `true`, `false` |
| ranges | `a..b` (b excluded), `a..=b` (b included) |

- **Reserved words:** they are not used as names (the error suggests a
  synonym). Among them are `wait`, `frame`, `spawn`, `kill`, `draw`,
  `hit`, `hits`, `play`, `go`, `when`, `on`, `every`, `after`, `score`,
  `lives`. **Not yet:** zt takes them as names (`var wait: u8`,
  `proc kill(…)` build, with no error).
- **The vocabulary's words** (Part C: `moves`, `hurt`, `fire`, `anims`…)
  and the controllers' building blocks (`read`, `walk`, `jet`, `look`…)
  are reserved only where they are used: at the head of a declaration
  line, and after `control`. As fields (`pilot.jet`, `look`) they remain
  names (D52).

## A3. Types

| Type | Bytes | Notes |
|---|---|---|
| `u8`, `i8`, `u16`, `i16` | 1, 1, 2, 2 | arithmetic wraps |
| `bool` | 1 | `true`/`false`; an integer in a test means "not 0" |
| `fix`, `ufix` | 2 | 8.8 signed / unsigned |
| `T[N]` | | array in RAM |
| `str` | 2 | pointer to a string in ROM. **zt today:** a `str` variable takes no initial value (`var s: str = "…"`: "is not a str") |
| `enum E: a, b, c` | 1 | also `enum E: a = 1, b = 4`, or `enum E from csv "f.csv" column kind`. **Not yet** |
| `flags F: solid, ladder, …` | 1 | named bits; `f has solid`, `f & (solid \| ladder)`. **Not yet** |
| `type R: x: u8, y: ufix` | | record; `rom R[]` is a table per field. **Built so far:** `rom R[]` tables (a record variable in RAM: **Not yet**) |

- **The type rules** are msxdsl's (SPEC v0.6 §2): literals take their type
  from the context; in arithmetic the result has the type of the left
  operand, which wraps (`x += dx` with `u8`, `i8`; **zt today:** the right
  one's type when it is 16-bit and the left 8-bit, or fixed point and the left an integer); `ufix + fix` gives
  `ufix`; comparisons use a type that contains both; `u16` against `i16`
  needs a cast; compound assignments compute in the type of the target.
- **Division and remainder, one rule:** `//` and `%` round down, both at
  build time and in the game (as in Python). On signed values, in the
  game, the compiler generates the correction; with divisors that are
  powers of two they cost a shift (**zt today:** on unsigned values only; a
  signed one calls the division routine).
- **Shifts:** `<<` wraps; `>>` of a signed value is arithmetic (it rounds
  down), by the type's width or more its sign (−1 or 0), of an unsigned
  one 0. **Fixed point:** `fix * fix` is the middle 16 bits of the
  product, rounded down (`ufix * ufix` likewise); `fix * n`, `fix // n`
  with an integer n multiply and divide the raw value (rounded down).
  Every rule of this section is checked on every machine by
  tests/zeta/games/arith/ (tests/zeta/arith/make.py: each type's
  operators and comparisons on tables of values and with constants,
  mixed types, casts; mynos-3rsx.51.4).
- **`round` at build time:** rounds half away from zero. **zt today:**
  halves to even, as Python's (below).
- **Casts:** `u8(e)`, `i16(e)`, `fix(e)`, `ufix(e)`; from `fix` to an
  integer rounds down (`i16(-2.5)` is -3). In the game there are also `min`, `max`, `abs`.
- **Enums** (**Not yet**): the members are scoped to the enum (`Kind.card`, distinct
  from the singleton `card`). The bare name is enough where the expected
  type is the enum: the lines of `waves`, a comparison or an assignment
  with a value of that enum, a CSV column. A member and a global name that
  are the same are not an error (D53).
- **`Color`** is a predefined enum with the TMS9918's numbers (`black` =
  1, … `white` = 15), for the colours in tables and CSVs; each machine
  translates it as it does the names (§B1). **zt today:** the colour names
  are constants, `Color` is not a type. `rgb(r, g, b)` (0..7) is an
  MSX2 colour, the nearest one elsewhere. **Not yet.**

## A4. Constants, `fn`, the build

```
const SPEED = 1.5
const LEFT, TOP, RIGHT, BOTTOM = 8, 16, 232, 168
const DIR_X: rom i8[] = [1, 1, 0, -1, -1, -1, 0, 1]
const SINE: rom i8[64] = [round(sin(i * PI / 32) * 40) for i in 0..64]
const WAVES: rom Wave[] = csv "waves.csv"
assert len(WAVES) <= 32, "too many waves"       # not yet

fn bonus(k: int) -> int: return 100 * (k + 1)
```

- **A typed scalar const** (`const TOP_SPEED: ufix = 200.5`) keeps its
  type where nothing asks for one (`u8(TOP_SPEED)`, a `let` without a
  type); where the context asks for one it takes that one, as a literal
  does (2026-12-04: before, it was a literal everywhere, and 200.5 out of
  any context a fix, which cannot hold it). A cast of a constant is made
  by the build, with the game's rules (wrapped; 8.8 to an integer
  rounding down): `ufix(208)` is the constant 0xD000.
- **Build types:** `int` (unbounded), `float`, `string`, `bool`, tuples,
  `list[T]`, dictionaries (`{k: v}`), records, `T?`, anonymous functions
  (`fn x: x * 2`). **Built so far:** `int` (63 bits, not unbounded),
  `float`, `string`, `bool`, tuples (as lists), lists, records (a CSV's
  rows); a `fn`'s parameter and result types are not checked, and
  `list[T]` is refused there. **Not yet:** dictionaries, `T?`, anonymous
  functions.
- **Build functions:**

| Group | Functions |
|---|---|
| numbers | `sin cos atan2 sqrt round floor ceil abs min max sum` |
| sequences | `len range zip enumerate sorted reversed any all map filter index`. **Built so far:** `len`, `sorted` (`a..b` for `range`) |
| slices | `a[i:j]`. **Not yet** |
| strings | `split join upper lower format` (`"{} pts".format(n)`). **Not yet** |
| chance | `random(seed)`. **Not yet** |
| control | `error "msg"`, `assert c, "msg"`. **zt today:** `error("msg")`; `assert`: **Not yet** |

- **Lists and dictionaries:** `[12, 20] * 4` repeats; `a + b`
  concatenates; list and dictionary comprehensions (`{r.cell: r.flags for
  r in csv "f.csv"}`). **Built so far:** list comprehensions; a dictionary
  comprehension: **Not yet**.
- **CSV:** the first line gives the names of the columns; lines that start
  with `#` are comments; a column is converted to the type of the
  record's field (an enum by member name (**Not yet**), `Color` by number or name).

**Built** (2026-11-29): `type R: f: T, g: T` on one line (numbers and
`bool`), `const W: rom R[] = csv "f.csv"` or `= [(1, 2), …]`: a table per
field, read in the game as `W[i].f`; `len(W)` at build time. The CSV's
columns are the fields, no more and no fewer, in any order; a cell is a
whole number, a fraction (for `fix`), `true`/`false` or a colour's name;
v0.5: an empty cell is 0 and a constant's name, as written or in capitals
(`weaver` for `WEAVER`), is its value (Sky Raid's waves.csv). Not built:
enums, `flags`, records in RAM (`csv` inside other build expressions: built, below).
Built (2026-12-01): `csv "f.csv"` inside build expressions, a list of
records (the first line the names; `r.name` a column: a whole number, a
fraction or a string), `csv_rows("f.csv")` (lists of cells, no names),
`sorted(l [, "column" [, reverse]])` (stable, as Python's), `append(l,
x)`, `error("msg")`; `fn` bodies with `let`, assignments, `if`, `while`,
`for`, `return`; `round` and the fixed point's raw value round halves to
even, as Python's (msxdsl computes with it). No host tool is needed for a
game's derived tables (LANDFALL's course, waves, loops).
v0.5 build functions: `codes(s)` (a string's character codes, a list),
`fade(A, B, n)` (n + 1 palettes from palette A to B, 32 bytes each, for
`vdp.palette_table`), `attr(ink, paper [, bright [, flash]])` (ZX).
- **Properties of assets and objects** are read at build time: the number
  of frames of a sprite, the names and numbers of the tiles, the spawn
  records of a world, the width, height and cells of a map (`level.w`,
  `level.h`, `level.cells`), the rows of a scroller (`view.HEIGHT`, in
  rows of the map) (§B). **Not yet:** zt reads none of them at build time
  ("this is not a value known at build time"); in the game's code `T.name`
  is a tile's number.
- **`hz`** is a build constant: the frequency of the game logic on the
  target (60 on the MSX, 50 on the Spectrum; less with `tick`, §C13,
  *not built*), to scale the numbers of code written by hand: `const
  T_DYING = 100 * hz // 60`, or the same in code (§A6: the build computes
  it).
- **The build** reads only the game's files (**zt today:** a path may
  leave the game's folder). For large procedural
  generation an external program is used (OCaml or other) that writes
  PNG, CSV or PT3; the game loads them. It is deterministic: the same
  source gives the same ROM.

## A5. RAM

```
var best: u16 = 1000                    # initialised at boot
var keys: u8 per game                   # reset to its initial value (0) by `new game` (§C1)
var room_seen: bool[12] per room        # reset to 0 at each change of room; not yet
var xs: u16[8] layout(align, split)     # not yet
```

Globals and locals are at fixed addresses, with the procedures' frames
overlapped, as in msxdsl. A multi-byte variable shared with an interrupt
must be read in an `atomic:` block, and the compiler points it out (**Not yet**:
no `atomic:`, no message).

## A6. Procedures and statements

```
proc dist(a: u8, b: u8) -> u8:
    return a - b if a > b else b - a
inline proc near(a: u8, b: u8) -> bool: return dist(a, b) < 8   # zt today: inline accepted, a call
```

- As in v0.1: no recursion; arguments in registers chosen by the
  compiler (**zt today:** a call stores them in the callee's parameters,
  in RAM; a method's self in A); `budget N` (**zt today:** accepted, not
  checked); `static` parameters (one copy per constant
  value) (**Not yet**).
- **Statements:**
  - `=`, `+=` and the other compound ones (**Built so far:** `+= -= *= &=
    |= ^= <<= >>=`; `//=`, `%=`: **Not yet**);
  - `if/elif/else`, `while`, `loop`, `repeat N`;
  - `for i in a..b [step k]`, `for e in Pool`;
  - `break`, `continue`, `return`, `pass`;
  - `atomic:`, `bank t:`, `asm:` (`atomic:`, `bank t:`: **Not yet**);
  - `wait frame`;
  - `if msx2:` and the other machine names are build constants (§A10).
    **Not yet** (zt has `when T:` for declarations).
- **Figures (v0.5):** `sprite S = png "f.png" size 16 figure (32, 32) …`
  (msxdsl's figure=): frames of 32 x 32, each cut into its 16 x 16
  quarters (their shared colours a quarter's over the frames); a single
  actor with `slot N` draws quarter q of layer k on sprite N + q + k · Q.
  Built too (2026-12-05, Archipelago): a figure on any actor without
  `slot` (a pool's): its pieces through the display list, piece (frame ·
  Q · L + q · L + k) at (x + 16 (q mod nx), y + 16 (q / nx)); figures of
  any size in 16 x 16 pieces (32 x 16: two across);
  tests/zeta/games/figpool.zt. In sprite mode 2 the display list keeps
  its order (a rotation, as `draw first`'s, rewrites the colour tables
  of the slots every frame: 13 kT for Archipelago's planes).
  `palette sprite8`: screen 8's 16 fixed sprite colours (msxdsl's
  SPRITE8).
- **Fixed sprites (v0.5):** `actor A … slot N` (msxdsl's `sprite_base`):
  layer k of A's slot i is hardware sprite N + k · max + i; `draw` writes
  its shadow SAT entry (y − 1, 208 written 209), the frame interrupt
  flushes the shadow after the game's `on vblank` (msxdsl's on_vblank:
  scenes.vblank, then sprites.flush; on the MSX2 only the slots up to the
  highest a draw writes, SPR_TOP); `sprites.hide(n)` (its y 213,
  SPR_HIDE); `draw … ox d, oy d` offsets the place (**zt today:** `ox d oy d`, no comma); `kill` and
  `A[i].kill()` hide the slot's layers (msxdsl's kill), `clear A`
  every slot's. A game's sprites
  are all fixed or all in the display list.
- **Screen 8 (v0.5):** `screen bitmap256` (MSX2: 212 lines of a byte a
  pixel, GRB332, two 64 KB pages; the runtime's SC78/SC678 variants);
  `image I = png "f.png" mode 8 [opaque] [raw] [cells (w, h)]` (each pixel the
  nearest GRB332 byte as msxdsl's `grb332`, black 1 unless `opaque`; the
  lines in RLE, a line two runs of 128 bytes, loaded in chunks; `raw` (v0.8), in
  screen 5 too, as msxdsl's `compress=None`: the lines unpacked, a little
  more ROM, faster to load); the
  `vdp.cmd` copies take pixels as in screen 5. `vdp.putc(x, y, c, ink, paper, page)` (one opaque glyph, the
  character c a value), `vdp.print(x, y, "TEXT",
  ink [, page])`: the BIOS font's glyphs at a pixel of a bitmap page, their
  foreground only (msxdsl's text.color(ink, None) and text.at_px; TBX);
  `vdp.line_irq(on|off)`.
- **Game values:** `rand()` / `rand(n)` (msxdsl's xorshift; `rand(n)` is
  `rand() & (n - 1)` for a power of two (**zt today:** a constant one), `rand() * n >> 8` otherwise, as
  msxdsl's `sys.rand(n)`); `seed(e)` (0 counts as 1); `ticks` (`u16`, the
  frames since start-up).
- **A constant expression in code** (`100 * hz // 60` as an argument,
  `hz` and `const`s included) is computed by the build with whole
  numbers, as a `const` is, then must fit the type its context wants (an
  error if not): `100 * hz // 60` is 100 on the MSX, 83 on the Spectrum
  (v0.6; before, with `hz` it was computed in the game in the context's
  type and wrapped: 1 in a `u8`). v0.5: in a 16-bit context an 8-bit operand of `+ - * <<` is
  widened first, so `vdp.PATTERNS + T.water * 8` (a tile number, u8, in
  an address) does not wrap at 256: it did, and Sky Raid's water rippled
  in the wrong place.

## A7. Actors

```
actor Grunt max 14 hitbox (3, 1, 10, 13) sprite grunt_s:
    x: u8
    y: u8
    pause: u8 = 1
    const STRIDE = 4

    update:
        pause -= 1
        if pause == 0:
            stride()
            if hits Electrode: die     # zt today: die(), with brackets, and only with a hp, score or die line (or a pool's hurt)
        draw frame look

    proc stride:
        pause = grunt_delay
        x += STRIDE if x + STRIDE < hero.x else -STRIDE if x > hero.x + STRIDE else 0     # zt today: -STRIDE does not fit a u8
        look ^= 1
```

- **Pools and singletons.** `actor X max N` is a pool, in structures of
  arrays. `actor X` without `max` is a **singleton**: it is used as a
  lower-case `x` (`hero.x`). A singleton counts as a pool of 1: `spawn
  Hero(…)`, `kill`, `hero.alive`, `clear Hero`.
- **Implicit fields** of every actor: `x`, `y` (`u8`, or declared
  `ufix`), `look` (`u8`, the frame to draw), `alive`.
- **Of the pool:** `Grunt.count` (the live slots; v0.5: counted when
  read, one loop over the pool; v0.6: the runtime's zt_count, ~40 T a
  slot, it was ~90; `Grunt.count == 0` stops at the first live one) and
  `Grunt.MAX`.
- **In the methods** the fields are written without a prefix; `self` is
  the slot.
- **`for g in Grunt`** gives a reference to a slot: `g.x`, `g.kill()`,
  `g.slot` (the number of the slot). `g.slot`: **Not yet** (**zt today:**
  `g` is the number of the slot).
- **`kill`** frees the slot **and ends the method**.
- **Collisions:** `hits X` (bool) and `hit X` (the slot, or −1) are
  written in the methods; from outside, `a hits b`. `a hits b`: **Not yet**.
- **Sprites** (v0.5): `sprite S = png "f.png" … row r` (that row of the
  sheet's frames only), `palette P` (MSX2: the colours of a game palette
  instead of the TMS9918's).
- **`draw [SHEET] [frame F] [flip] [color C] [at (dx, dy)] [first]`.**
  Without a sheet it uses the actor's `sprite`; `first` puts it at the
  head of the list (the multiplexer does not make it flicker). v0.5:
  `first` is for the first actor declared (its sprites lead the list:
  msxdsl's `sprites.flush(multiplex=True, keep=n)`). `at (dx, dy)`:
  **Not yet** (**zt today:** `ox dx oy dy`).
- **The implicit drawing.** An actor draws itself at the end of step 5a
  (§A8), after its behaviour, with the `sprite`, the frame of the
  animation and the `draw [options]` line if it declares one (`draw frame
  kind * 2 + step`, evaluated at each frame). An `update:` that contains a
  `draw` statement draws by itself; one written by hand draws only with
  its own `draw` statements (D54, v0.6: an `update: pass` is the scene's
  to draw, as in LANDFALL). The implicit drawing is for an actor without
  `update:`: the vocabulary's update draws it with `look_()` (after its
  steps and scripts), one with scripts after them, a plain actor with a
  `sprite` and nothing else at its update. The `draw [options]` line:
  built (2026-12-03); on an actor drawn with `cells` it is `draw frame F`
  (LIBRARY L22).
- **Who updates:** `run` (§A8) updates all live actors by itself, in
  order of declaration (§A1). `update all X` is needed only in a `main`
  written by hand.
- **`still while C`:** while C is true the actor has neither behaviour
  nor collisions, but it is drawn (a controller keeps only the state and
  the animation). The scene's code can move it. *Not built.*
- **The methods the vocabulary adds** (v0.4), which an actor's own
  replace: `act_()` (the declared steps: life, moves, bounds, strikes,
  harms; an `update:` written by hand calls it), `look_()` (the state's
  frame, then the drawing), `still` (what a frozen actor does: by default
  it draws its last pose), `hurt`, `die` (the score, then `die_quiet`),
  `die_quiet` (the effect, the sound, `kill`); the controllers' building
  blocks are in LIBRARY.
- **`bank N`** on an actor puts its methods in that bank (§B9).

### Traits

**Not yet** (zt has no `trait` and no `super`).

```
trait Hurtable(grace = 90, blink = 4):
    hp: u8 = 3
    proc hurt(n: u8):
        if hp <= n: die
        hp -= n
        safe = grace
```

- A trait has parameters with default values, used as constants.
- A trait can use another one (`trait Boss with Hurtable(grace = 30)`).
- An actor redefines the trait's methods; `super.hurt(n)` calls the
  trait's.

### Scripts

As in v0.1:
- `script NAME:` with `wait N`, `next frame`, `until c`, `move to (x, y)
  speed s [max n]`;
- `step NAME` advances the script by one step; `restart NAME` sends it
  back to the start; `X[i].restart NAME` restarts the script of another
  slot.

In addition:
- **A script stops at the end** and stays there (`done`).
- **An actor whose `update:` is `pass`** is not called by the frame's
  update (the scene calls its methods itself, in its own order).
- **An actor without `update:`** runs `step` of each of its scripts at
  every frame, in order of declaration, after the `moves` (with the
  vocabulary's lines: after its steps, before its drawing).
- **`move to`** evaluates the target once.

## A8. Scenes

```
scene Caves world view palette CAVE_PAL music caves_song fade 8 every 2:   # not yet: world, palette, fade
    var fuel: u8 = 90
    enter: border black
    update: ...
    every 150 while boss.alive: play roar_s     # scene timer; play: not yet (zt: sound S)
    on over: banner "GAME OVER"                 # at zero lives, before the `after` of rules (banner: not yet)
    script intro:                               # a scene script: sequences without an enum; not yet
        banner "READY" for 90                   # not yet
        wait 30
        play go_s                               # not yet (zt: sound S)
```

- **The scene's header** declares the screen (`screen tiles` if it is
  missing), world, palette, music and fade. **Built so far:** `music`
  (and `bank N`); `screen`, `world`, `palette`, `fade`: **Not yet** (`run`
  sets `screen tiles` once, unless the code chose a screen before it).
  `enter` starts with the
  screen off and those things already done. At the end of `enter` the
  screen comes on by itself, with the fade if one is declared (`show` is
  needed only to turn it on earlier). **zt today:** the screen stays on
  during `enter` (LANDFALL calls `vdp.hide()` and `vdp.show()` itself);
  `show`: **Not yet**. A scene without a body (`scene Play
  world level music tune`) is allowed. **zt today:** with its `:`
  (`scene Play music tune:`).
- **`world W`** binds the scene to a world or a scroller: before `enter`,
  `W.start` runs, which makes the hero appear (from the `'@'` of a
  `World`, from the first checkpoint of a scroller, §C6). Its interrupt
  halves are installed (L0, D2). **Not yet** (**zt today:** the scene's
  `enter` calls `W.start` itself).
- **`proc entering()`**, if the game has one (without parameters): called
  as each scene or screen begins, before anything of it, the scene's
  number in `zt_scene` (`zt_scene_NAME` in assembly): what all the scenes
  share at their start, such as each one's palette (Knossos: ULAplus's
  sandstone for the labyrinth's scenes, the Spectrum's colours for the
  others; mynos-4zav.10).
- **`music M`** starts it (it repeats, §B3); **`music keep`** leaves the
  one that is playing; **without `music`** the scene stops it.
- **`fade N [every k]`:** N steps, one every k frames (1). **Not yet.**
- **The loop of `run Scene`**, at every frame (v0.4: as built; v0.3 had
  the scene's `update` last):
  1. `wait frame`, which takes the input (on the MSX read first thing in
     the frame interrupt, msxdsl's rt_input_latch: a key reaches the same
     update however long the interrupt's work); **zt today:** with a
     `controls:` block, read by `wait frame` itself;
  2. the sprite list drawn (the one built in the frame before);
  3. a world's room change, if one is pending; **zt today:** before step
     2 (a `World`'s pending room uploaded); a BitmapWorld's change is the
     game's `room_step()`;
  4. the scene's `update` (at the first frame, its `enter`);
  5. the live actors, in order of declaration (frozen: each one's `still`,
     the `effect`s and the actors without a sprite as usual);
  6. a world's step (pickups, hazards, room changes); **zt today:** the
     hero's part (edges, pickups, doors, hazards) right after the hero's
     behaviour, in step 5; here the tile animation and the HUD;
  7. the scene timers (v0.5); the scripts run in their actors' step 5.
- **`freeze` / `thaw`.** After `freeze` the actors stay still and drawn,
  without collisions: from the same frame, since the scene's `update`
  runs before them (v0.4; v0.3 said the next frame). The `effect`s and
  the `update` go on. `thaw` sets them moving again; `go` thaws. `frozen`
  (to read it) is *not built*.
- **Timers** (lines of the scene, beside `enter:` and `update:`):
  `every N [while C]: STMT` counts the frames in which C is true and
  there is no `freeze`; at N it runs and starts again. `after N: STMT`
  runs once, when N frames without `freeze` have gone by since `enter`.
  All restart at every `enter`; `thaw` restarts the `every`s (v0.5: not
  the `after`s, which would run twice). A constant N is a time of the
  vocabulary: rescaled to 50 Hz on the ZX (§C13), so it is written in
  frames at 60 Hz, without `hz`. Robotron: `every ENFORCER_EVERY while
  enforcers_due > 0 and Enforcer.count < 2: enforcer_arrives()`.
- **`banner S [, E [digits n]] [at r | at (c, r)] [for N]`** writes in the
  playfield, in the scene's font (§B1), centred (§C4) at row r (default:
  halfway down the playfield); after N frames the cells under it go back
  to the world's, without `for` they stay until the exit. It writes where
  the scene shows: the world's buffer, the scroller's ring, the bitmap.
  **Not yet.**
- **`go X [fade N]`** changes scene: X's `enter` runs at every entry, the
  scene scripts restart. **`go` empties all the pools** (their fixed
  sprites hidden, as `kill` does), except towards a
  `screen … keep actors` (§C4) (D55). `fade N`, the scene scripts and
  `keep actors`: **Not yet**.
- **`line at E:`** is the scene's line interrupt (MSX2). The runtime arms
  R#19 for the scene shown; scenes without `line` turn it off. **Not yet.**
- **The hold-off** of the key that changed scene stays as in msxdsl.
  **zt today:** no hold-off: `pressed` waits for a new press, `held` sees
  a key still down.

## A9. Interrupts

- **`on vblank:`** runs after the runtime's work: counter, player, input,
  the scene's `vblank`. **`on vblank first:`** runs before everything,
  for the page changes that must fall in the vblank. **zt today:** `first`
  is accepted and ignored: it runs as `on vblank:`.
- **The two worlds** (main code and interrupt), the `di`/`ei` guards and
  `atomic` stay as in v0.1. `atomic`: **Not yet**.
- **Where the sprite list is flushed:** on MSX in the vblank; on ZX in the
  main loop, right after `wait frame` (there is no VRAM to synchronise).
  **zt today:** on the MSX too, in the main loop after `wait frame`; only
  the fixed sprites' table (`slot N`) in the vblank.

## A10. Machines and `when`

```
game "Sky Raid" for msx1, msx2           # one ROM per machine
game "Castle" for msx1 megarom 128
```

- **Targets:** `msx1`, `msx2`, `zx48`, `zx128`. `zt build` produces one
  output per target; `--target` chooses one.
- **Formats:**
  - MSX: 16 or 32 KB ROM, or ASCII16 MegaROM with `megarom N`, or
    Konami SCC MegaROM with `megarom N scc` (§B9).
  - ZX: `.tap` and `.z80`. A ZX game larger than the memory is split into
    `part`s, loaded from the tape one at a time (§B9). `.tap` and `part`s:
    **Not yet** (zt writes a `.z80`).
- **Strings in bank 0** (the Spectrum 128's; 2026-12-17): `game … for
  zx128 strings 0` keeps the strings the home's code never names in bank
  0, not in page 1 (banked code prints them through its `tr_0_`
  trampolines, bank 0 mapped as the text routines run): Knossos's home
  521 bytes larger. A game without it keeps its bytes.
- **The Spectrum's cells on the MSX** (`game … cells`, 2026-12-30,
  mynos-4zav.77; runtime/msxcell.asm; the Escape Trial on the MSX1): a
  game for the Spectrum first keeps its screen as the Spectrum's there:
  screen 2 a bitmap of 8 x 8 cells, its text, numbers, tiles, `cls`,
  `color` and `border` drawn in it as zx.asm draws them, the colours
  Spectrum's attributes (zx_amap, the tiles' ZX_AT, the glyph pages
  ZX_GL at the top of the RAM: the program's under 0xE900), each turned
  into the TMS9918's nearest as it is written (FLASH none). zx_amap is
  the screen's attributes there, every writer keeping it (a game's
  assembly reads and writes them in it, then `zc_attrs_show`; a cell's
  pixels `zc_or8`); `zx_ula_attr`, `zt_border` and `zt_map` are there
  under their Spectrum names for a game's assembly, `rt_txt_*` called in
  it are the cells'. A screen's picture (below) is drawn by zc_pic,
  uncompressed in a MegaROM's bank (no room in the RAM to decompress a
  screen), `dark N`, `tint T` as the Spectrum's; `data N` (the 128K's
  data banks) puts tables in the home. The Spectrum's build ignores it.
- **A whole Spectrum game with `cells` on a MegaROM** (2026-12-30,
  Knossos): a procedure's or a scene's `bank 0` (the 128K's code bank of
  the home's second half) is the MegaROM's last bank, a table's `bank 0`
  the home (read from every bank); `NAME@N` (the 128K's data bank N
  mapped) a call as any, data N's tables in the home; zc_lines (a table
  of lines of text, Knossos's txt_lines) in page 1 and called straight
  from a bank, its table in its caller's bank, as are the names a game's
  assembly gives it (`NAME equ zc_lines`); the painted blocks `face_at`
  reaches (its constants, else all) in RAM, the game paints them; with
  large sprites, `backdrop tiles` copies the bitmap into their backdrop
  (zc_backdrop), the text drawn there while it is the screen, `cls` and a
  room drawn ending it, and an isometric world's compositor's buffers
  (zi_buf, zi_cbuf) in their backdrop (zf_area), never on the screen
  together.
- **An assembly block's data in RAM on the MSX** (2026-12-30): the MSX's
  code is in ROM, so a block's data the code writes (`.x: db 0` with `ld
  (.x),a`, or its address taken where the block writes through a
  pointer) is moved to RAM, its first values copied there at the boot,
  and an instruction whose operand the block writes (`.x: sub 99` with
  `ld (.x+1),a`: `ld r,n` and the operations on A with n) reads it from
  RAM instead, its registers and flags as they were (gen.ml's
  asm_data_to_ram, asm_smc_to_ram); a `db` line's strings too, labelled
  runs one after another moved together (a text read on from its first);
  a block's own global label moves only when stored to (`ld (NAME),…`),
  keeping its name; a label marked `;@rom` on its line stays in the ROM
  (read only, the RAM short). The Spectrum's code is in RAM: its bytes as
  they were.
- **A loading screen** (the Spectrum's): `game "Knossos" for zx128 loading
  "f.png"`, a picture 256 pixels wide and 8 to 192 high (a multiple of 8),
  in the Spectrum's colours (0xD7, or 0xFF for BRIGHT, a component), two
  a cell of 8 x 8 (an error names a cell with more). It is in the screen
  of the `.z80`, and on the tape the first block, loaded into the screen
  as the rest loads; the start keeps it (only the maps cleared), so the
  first screen, a `keep` one, draws over it (the instructions under the
  picture). It costs no memory: the next screen that clears it, it is
  gone. Other machines ignore it. **Built** (2026-12-11). With `title
  "t.png"` after it (2026-12-16, Knossos: its palace while it loads, its
  title picture to start on): the tape shows the loading picture as it
  loads and ends on the title's (its last block, over it); the snapshot
  holds the title's; the start keeps it as before. `zt build --tzx`
  (2026-12-16): a turbo tape, its loader Zeta's (runtime/tzxload.asm),
  about twice the ROM's speed, the loading picture's top half first,
  then a labyrinth drawn under it (a new one each load) and Ariadne's
  thread through it as the game loads, the Minotaur at its heart when
  the last block is in, then the title picture.
- **A screen's picture** (the Spectrum's): `screen Over picture "f.png"
  [data N] bank M:`, a picture as the loading screen's, up to 256 x 192
  (narrower: centred), drawn at the screen's top as it begins (after its
  clearing, before its lines). It is kept ZX0-compressed (src/zx0.ml,
  Einar Saukas's, BSD: doc/ZX0-LICENSE) in the screen's bank, or in bank
  N (`data N`: mapped while it is decompressed; the 128K's), and
  decompressed straight into the screen (zx_dzx0, 68 bytes). Knossos's:
  3,456 bytes a half screen, 2.1 to 2.8 KB kept. A table `const T: rom …
  = … bank 0` is the 128K's own bank 0, as a proc's. **Built**
  (2026-12-11).
- **Build constants for the machines:** `msx1`, `msx2`, `msx` (`msx1 or
  msx2`), `zx48`, `zx128`, `zx`, `megarom`. They are used everywhere: `if
  msx2:` in the code, `X if zx else Y` in expressions, and in
  declarations and assets (**Built so far:** the machines' names in
  `when`; `if msx2:` and `X if zx else Y`: **Not yet**; **zt today:**
  `when megarom:` is accepted and always false):

```
when msx2:
    scene Caves … line at 160: …       # line at: not yet
when zx48, zx128: const MAX_SPRITES = 6     # on one line: built (2026-12-30)
when not zx: const MAX_SPRITES = 12         # not yet (not)
```

A procedure, an actor, a scene or a constant of one machine can be
written on the `when` line itself, its body indented under it as usual
(**Built** 2026-12-30, mynos-4zav.77: Knossos's duel, the Spectrum's
procedures with their text as it was): `when zx: proc vase_lift(c0: u8,
…):`, `when zx: const VASE_ATTR = 0x10`.

`when … else:` is a pair; there are no chains. **zt today:** `else when
…:` is accepted and read as `else:`.

- **Capabilities.** Every construct has the machines on which it exists
  (the tables of Part B and Part C say so). A construct missing on a
  target is an error that gives the alternative (**zt today:** the error
  comes from the build for that machine and names it: `Scroller
  hardware: the MSX2's (R#23; this build is for zx128): Scroller cells
  under when`):

```
caves.zt:42: `scroll hardware` needs msx2; this game is also for zx128.
  Put it under `when msx2:` or use `scroll cells`.
```

## A11. Inline assembly

As in v0.1 (§12): `asm:` and `asm(a = e) out a:`; `{name}`, `{&name}`,
`{name.lo}`, `{EXPR}`. **zt today:** the inputs are `a` and `hl`; `out a`
is accepted and ignored (the block is a statement, not a value).

---

# Part B — Screen, sound, input, objects

## B1. Screen and tiles

| Form | MSX1 | MSX2 | ZX |
|---|---|---|---|
| `screen tiles` | screen 2 | screen 4 | bitmap + attributes, in 8×8 cells |
| `screen tiles nofont` (v0.5) | the same, without the BIOS font in the patterns | same | as `screen tiles` |
| `screen text` | screen 0/1. **zt today:** screen 1 | same | bitmap, the ROM's font |
| `screen bitmap16`, `screen bitmap256` | — | screen 5, screen 8 | — |
| `tile x, y, t`, `tile_at(x, y)`. `tile_at`: **Not yet** (a world's and a scroller's `tile_at` are) | | | |
| `fill x, y, w, h, t`; `box x, y, w, h, T` (the 8 tiles of T: `tl top tr left right bl bottom br`). `box`: **Not yet** | | | |
| `blit x, y, MAP` **Not yet** (zt has `vdp.blit(T.map, …)`, MSX) | | | |
| `text [color C [on P]] x, y, s`; `text center y, s`. `color C [on P]`: **Not yet**. **Built so far:** `center` with a constant string | | | |
| `number x, y, v digits n [spaces]`. **zt today:** `digits n` pads with zeros; `spaces` (and any other word after the value) is accepted and ignored | | | |
| `blink x, y, s every n`. **Built so far:** in a `screen`'s lines only (every 32 without `every`) | | | |
| `border c` | | | |
| `cls` | | | |
| `recolor TILES ink c [on p]` **Not yet** | colour table | same | the attributes of the cells of those tiles |
| `cycle TILES ink [c, …] every n` **Not yet** | the colour table | a reserved palette entry | the attributes of the cells |

- **Default colours:** white on black, black border, on all machines.
- **`center`** is the column (32 − len) // 2, rounded down; on bitmaps the
  centre in pixels. On bitmaps: **Not yet** (**zt today:** `center` is
  the column; `vdp.print` draws text on a bitmap). **Built** (2026-12-05):
  in a program that uses screen 5 (`screen bitmap16`, a world of rooms
  in screen 5) `text`, `tile`, `number` and `cls` draw the BIOS font's
  glyphs in screen 5 (8x8 cells; `cls` the draw page by HMMV) and in the
  other modes go on to the name table (until then they wrote the codes
  into the bitmap as into a name table).
- **`cycle`** runs at step 4d in all the scenes that show those tiles.
  **Not yet.**

**Maps and cell images:** `map M = csv "f.csv" | txt "f.txt"` (a grid of
characters or numbers, with `legend`), `image I = png "f.png" cells (w,
h) [names "a b …"]` (a sheet of cells for the bitmap worlds, MSX2; with
`names`, `I.name` is a cell's number and a world's legend names its
cells; 2026-12-05).

**Tiles** are values, not numbers. The compiler assigns the patterns;
`T.name` is the number of a tile by name (`T["glyph 0"]` for a name with
spaces: **Not yet**), `T.count` how many there are.

```
tiles T = png "f.png" [at N] [names "a b c" | names csv "f.csv"] [dedupe] [reduce]   # zt today: reduce on the ZX only
tiles T = txt "f.txt" names "…" palette {'R': dark_red, …}       # art in text
font T [from "glyph space"] [chars " 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ"]
```

- **`txt`:** one character per pixel; the tiles sit side by side,
  separated by a column of spaces, the rows of tiles by an empty line.
  `.` is the paper (black), the other characters the inks of the
  `palette`. The colour limits are the machine's (two per row of 8 on
  MSX, per cell on ZX).
- **`dedupe`:** the image is cut into cells, equal ones are merged and
  `T.map` is the image as a map, for `blit` (a logo).
- **`reduce`:** where a cell (ZX) or a row of 8 (MSX) has more colours
  than allowed it keeps the two most frequent, with a warning; without
  it, it is an error that names the tile (D13). **zt today:** on the ZX
  only, without a warning; on every machine a row of 8 with three
  colours stays an error (it names the picture and the cell).
- **Built** (2026-11-29): `tiles T = png "f.png" [bg C] [names "…"]
  [count n] [at N] [dedupe]`; each sheet's first tile is `at N`, or
  follows the sheets declared before it (128 the first; a world's or a
  map's sheet must start at 128). `T.base` (its first number, a u16),
  `T.count`, `T.width`, `T.height` (the picture's cells), `T.map[i]`
  (each cell's tile number: with `dedupe` equal cells are one tile, as
  msxdsl's `Tiles.from_png(dedupe=True)`), `vdp.blit(T.map, …)`, and the
  statement `T.load()`: the patterns and colours into the three thirds
  on the MSX; on the Spectrum into the glyph pages and the attributes'
  page (2026-11-30), an ink and a paper a cell, `reduce` keeping the two
  most frequent colours of a cell and drawing the others as the ink (the
  logo of robotron.zt).
- **Built** (2026-12-22): `tiles T = … data N` on the Spectrum 128K
  (N one of the data banks 1, 3, 6): T's tables (its patterns and
  attributes) kept in bank N, not the home, and `T.load()` through a
  trampoline that maps that bank (`zt_tiles_load@N` in the assembly:
  `tr_N_zt_tiles_load`, 19 bytes of the home once for each bank so
  used). A game with banked procedures only, for now (the trampolines
  are theirs). Knossos's HUD tablet and slot use it (its home full).
- **`font`:** the tiles of T, starting from the one named, in the order
  of `chars`, act as the font for `text`, `banner`, HUD and `say` of the
  game, or of the scene if the `font` is in its body. Without `font` the
  machine's is used. A glyph is its tile's pixels not of the paper `.`
  (colour 1); `from` names a tile (the first by default), `chars` are
  characters 32 to 127 (default the line above's). **Built**
  (2026-12-10, mynos-4zav.11): the game's font as `main` begins and after
  each `screen`, a scene's (or the game's, or the machine's) at its
  `enter` (the machine's characters put back, then the font's): on the
  Spectrum into the glyph pages, on the MSX into the patterns of screens
  0 to 4. **zt today:** screens 5 to 8 (bitmap) draw the machine's.

The tiles and sprites of a scene are loaded at the `enter` of the scene
that uses them. **zt today:** a world loads its tiles at its `start`;
otherwise the game loads them (`T.load()`, a scroller's `tiles()`, a
sprite group's `sprites.load(G)`); the sprites without a group are
loaded by `screen`. The compiler checks the limits of each machine: 256
patterns per third of the screen, 64 16×16 sprite patterns on MSX1.

**Colours** are called by name: `black`, `blue`, `red`, `magenta`,
`green`, `cyan`, `yellow`, `white`, `dark_red`, `light_yellow`, `gray`…
Each machine translates them into its nearest colour, with a fixed,
published table. On the Spectrum `light_*` becomes BRIGHT. The numbers
are those of `Color` (§A3); a PNG is read in the colours of the palette
of the scene that uses it (MSX2), otherwise in the nearest ones. **zt
today:** in those of the asset's own `palette P` option (tiles, sprite,
image), not the scene's.

## B2. Sprites

```
sprite hero_s = png "hero.png" size 16 mirror          # frames from left to right
sprite hero_s = txt "hero.txt" size 16 mirror color light_green   # art in text
sprite car_s = txt "car.txt" palette {'R': medium_red, 'K': black} layers 2   # colours in text
sprite boss_s = png "boss.png" figure (32, 32) layers 2 # MSX2
sprite ship_s = txt "ship.txt" palette {'W': white} turn     # drawn pointing up, shown pointing right
sprite (slime, archer, bat) = png "sprites/{}.png" size 16        # by position; not yet
sprites spr = png "sprites/*.png" size 16               # a bank: spr.hero, spr.grunt; not yet
sprites keep Hero, Boss                                 # never flickering (MSX1: 4 per line); not yet (zt has draw … first)
sprites clash                                           # ZX: the sprite's colour goes into the cell
sprites masked                                          # ZX: masked, timed against the beam (no flicker)
```

- **`txt`:** as for the tiles; `.` is transparent, every other character
  is the `color C`; or, with `palette {'c': colour, …}` (no `color`), each
  character its colour, the art then taken as a png's: `layers 2`
  (2026-12-03, racer.zt's car: red, then the windows and wheels). A frame smaller than `size` is completed with `.` on
  the right and at the bottom.
- **`turn [N]`** (a txt's, 2026-12-04): each frame N quarter turns
  clockwise (1 without N): what was drawn pointing up points right
  (msxdsl's `art.turn`; shooter_x.zt shows shooter.zt's art turned). A
  figure drawn as its quarters turns each quarter: the game draws them in
  their new places (the top left one is the bottom left turned). A png
  turned: **Not yet**.
- **A bank** (a single name for many files, or for the entries of an
  `.afb`, §B3) is a namespace like a tile sheet: `spr.hero` does not
  clash with the singleton `hero`. **Built so far:** the `.afb` banks.
- **Large sprites on the Spectrum 128K** (2026-12-10, mynos-4zav.9,
  runtime/zxfig.asm, tests/zeta/games/figtest.zt): `sprite S = txt "F"
  figure (w, h) [mirror] [shifts N [nomask] [clip N] [runs]]` (or the art below the line): one
  sprite drawn whole, w up to 128 (a multiple of 8), h up to 128; `X`
  ink, `-` paper inside the figure, `.` nothing; frames side by side.
  `draw S [frame F] [flip]` in an actor, `flush sprites` (the scenes'
  loop flushes them too), and `backdrop`: the screen as it is now, the
  background they move over (its copy in a bank). Each flush, a figure
  that changed is drawn again with what it covers: the rectangle of its
  old and new places (overlapping ones merged) composed in a buffer
  (the backdrop's bytes, then every figure through its mask, in their
  actors' order) and copied to the screen: no flicker. Their frames
  live in the banks the program does not name (1, 3, 4, 6, from the
  last), stored once and shifted to the pixel as drawn (tables at the
  top of each bank), or, with `shifts N` (1, 2, 4, 8), in N copies made
  by zt (x in steps of 8 / N; drawn as they are, faster). With `shifts`:
  `nomask`, no mask kept, the ink alone ORed over what is there (the
  paper inside the figure shows it); with `shifts 1`, `clip N` (N 0 to 8,
  the same for all the program's), the figures clipped to the screen's
  columns less N each side (a border there left alone), their x biased
  by 64 (0 to 255 for -64 to 191). With `shifts 1 nomask`, `runs`
  (2026-12-17, the owner's, for Knossos's duel): each frame's lines kept
  in runs, a run the lines with the same first byte and count, said
  once (a byte, first and count; a byte, its lines) rather than a line
  (2 bytes); what a run's lines draw is worked out once a run. Knossos's
  duel frames 22,204 bytes, not 29,538; their drawing some 23% quicker
  (8.5 kT a frame, not 11); a sheet without it as before. The program
  must end under 0xC000 (their banks are mapped there). `S.turn()`
  (2026-12-11, mynos-4zav.17; a sheet with `shifts 1`, without
  `mirror`): its frames mirrored in place, drawn the other way from then
  on at no cost (`S.turn()` again: back; a fighter who changes sides);
  (A game with an isometric world too: the figures' 2 KB buffer is the
  world's, zi_buf, the two never drawn at once: 2 KB of RAM.)
  each line's bytes taken backwards and their bits reversed, through a
  table built in a page of the figures' buffer: about 35 T a byte (9 KB of
  frames, a sixth of a second), the figures showing them drawn again at
  the next flush. Cost, two 48 x
  64 figures both moving every frame: about 3 frames a step with
  `shifts`, 4 shifted as drawn. 8 figures at most, 255 frames.
  **On the MSX, a trial** (2026-12-29, mynos-3rsx.55; `figduel.zt`, Knossos's
  two fighters on the MSX1 and the MSX2): `figure (w, h) shifts 1 nomask
  [clip N]` (`runs` taken, of no use), `draw`, `flush sprites`, `backdrop`,
  `S.turn()`, the same pixels (`figpix.zt`), drawn in software on screen 2
  (`runtime/figmsx.asm`), which the game sets as a bitmap (names 0 to 255
  three times), its cells' first colour the ink. The frames by columns in a
  MegaROM's banks (`megarom N`, ASCII16), with `S.turn()` the mirrored ones
  too (the ROM is not turned in place); `backdrop` a copy of the patterns in
  RAM (7 KB in all). Only the cells with ink, before or now, are written.
  The duel's fighters (112 and 128 x 96), a new frame each time: one 52,000
  T (15 ms), both 114,000 (32 ms); the Spectrum 128K's 27 ms and 61. Without
  `shifts`, a figure on the MSX is of hardware sprites, as before. Not there:
  masks, other `shifts`; `mirror` not tried.
  **`backdrop tiles` on the MSX** (2026-12-30, mynos-3rsx.56; Knossos's whole
  duel, `dueltrial.zt`, `duel/vase_msx.zt`): the first one after `screen tiles`
  makes the screen a bitmap: its tiles and texts drawn in the RAM's copy (a
  tile's line whose first colour is `color`'s paper turned over: the ink is the
  figures'), the cells black on black, the program's to colour; the glyphs are
  kept in the sprites' patterns, so a game with it has no hardware sprites. From
  then on `text` and `number` write there and the next flush shows them, under
  the figures; `cls` blacks the cells, a `screen` statement ends it, a further
  `backdrop tiles` sends the whole copy, no figure on it. `bank 0` on a proc, an
  actor or a scene is the home, as on the 128K.
- **`sprites clash`** and **`sprites mono`** act only on the ZX; on the
  other machines they do nothing. With `clash` a sheet of several colours
  gives the cell the frame's most frequent ink.
- **`sprites masked`** (the ZX, a single screen; 2026-12-06,
  mynos-3rsx.53.3.2, runtime/zxbeam.asm): each frame drawn through a mask
  (the image with its holes filled, grown by a pixel: a dark outline),
  so sprites overlap the scenery and each other cleanly; the cells' ink,
  as with `mono`. The flush is timed against the beam: the old and new
  sprites, sorted by their top lines, go in clusters of overlapping
  lines; a cluster is erased (its bytes redrawn from the map) and drawn
  either before the beam reaches it or after the beam has passed it,
  by a clock the flush keeps from the frame interrupt (the flush waits
  for the step's last frame itself, the loop one frame fewer, so that it
  starts at the interrupt even after a step that ran long; the costs are
  estimated, measured in the emulator: tmp/zx's calls.ml, beamcal.ml);
  a cluster the beam would catch is put off to the start of the next
  flush (its sprites a frame late, never torn). 4 shifts (x by 2
  pixels); 16 sprites at most; a sprite past the right edge clipped. Cost:
  ~7 kT a 16 x 16 sprite (its erase, drawing and bookkeeping): 4 or 5
  at 50 frames a second beside a game's logic, about twice as many with
  `tick every 2`. tests/zeta/games/masked.zt (run_zx's `beam:` check: no
  cluster drawn while the beam was on its lines). On a real 48K the
  contended memory makes the screen's writes slower than the clock
  counts: the margin (ZBM_MARGIN, and a 16th of the time gone) is the
  emulator's.

| | MSX1 | MSX2 | ZX |
|---|---|---|---|
| What they are | hardware, 4 per line | hardware, mode 2, 8 per line | software |
| Colours | one per sprite; more colours with layers | one per line | from the cell's attribute (`sprites mono` or `clash`) |
| Beyond the per-line limit | rotating multiplexer | same. **zt today:** the list's order, no rotation (below) | — |

**Built** (2026-11-30): on the Spectrum, without a world or a scroller,
an entry of the display list that is the same as the frame before's at
its index (y, x, pattern, colour) is neither erased nor drawn again,
unless a cell under it was drawn again (another sprite's erase, a text,
a tile, a fill, cls: a bit a group of 4 columns a row): the actors'
order of declaration is the list's, so the long-lived and still ones
first (Robotron: 56 → 46 kT a frame of play on the zx128, 34 while the
grunts wait).

**Built** (2026-11-30): on the Spectrum the sprites are pre-shifted in 8
positions (384 bytes a frame), or in 4 when 8 do not fit in the memory:
zt builds again and `--report` says so; an odd x is then drawn a pixel
to the left (Robotron on the zx128: 30 frames, 11.5 KB in 8 positions).

**Built** (2026-11-29): the MSX2 (sprite mode 2) flushes the display
list in its order, without the rotation (msxdsl's scenes, `rt_dl_auto`):
with 8 sprites a line a rotation is rarely needed, and it rewrote the
colour slots of every sprite each frame (Robotron: 4.8 kT a frame).
The order of the actors' declarations is the order of the list: the
hero first is never the one dropped on a crowded line.

The software sprite on the ZX works like this (L27):
- it is masked and pre-shifted (4 or 8 positions);
- it is erased by redrawing the cells underneath from the map, not by
  saving the background;
- if an entry is the same as in the frame before and nothing covers it,
  it is not redrawn; **Built so far:** without a world or a scroller
  (above);
- **without flicker:** after the interrupt, when the beam is in the top
  border, the sprites are erased and redrawn in order of y, from the top,
  chasing the beam; before drawing one, the old cells of the rows it
  covers are restored. A sprite finished before the beam reaches it does
  not flicker; after that, at worst it tears for one frame; **zt today:**
  after the interrupt all the old rectangles are erased first, then the
  entries are drawn in the list's order (the actors' declaration order),
  not sorted by y;
- `--report` estimates the cost per frame of the maximum number of
  sprites. **Not yet** (it prints the sizes).

## B3. Sound and music

```
song theme = mml "theme.mml" [once]          # or mml a: "…" b: "…"
music boss = pt3 "boss.pt3"                  # not yet (song boss = pt3 "…" is, below)
sfx (slash, hit_s, boom) = afb "fx.afb"      # by position; not yet
sfx fx = afb "sfx.afb" [names "shoot die …"] # a bank: fx.shoot, fx.die
sfx jump_s = tone volume [...] period [...] [noise] [beep [hz, …] [ms m]]   # the beep clause: not yet
sfx zap = beep [2000, 1500, 1000] ms 3       # beeper only
sfx crash = beep noise frames 8 [ms 3]
```

- **Statements:** `play S [priority N]` (music or effect), `stop music`,
  `music tempo d`, `music volume n [channel c]`. Every `sound S` of the vocabulary
  accepts `priority N` and `volume n`.
  `play`, `stop music`: **Not yet** (**zt today:** `music
  S`, `music stop`, `sound S [priority p] [channel c] [volume n]`).
  **Volume** (built 2026-12-10, mynos-4zav.19): `music volume n
  [channel c]` (0-15, 15 as written) the AY's or PSG's songs (MML, PT3)
  that loud from then on, till a song begins (each song, MML or PT3,
  begins at full volume on its three channels: 2026-12-15, the owner's),
  on every channel or on channel c (0-2: a part
  of the song alone, its bass swelling under its tune), each volume less
  15 - n as the player writes it, at once and while an effect plays; `sound S … volume n` one play of an effect
  that loud (the same effect at any volume: n an expression). An
  envelope's volume is left as it is. **zt today:** not the SCC's songs;
  the beeper (the 48K) has one loudness. `music tempo d`
  (built 2026-12-03): d (signed, a value of the game) added to the MML
  song's tempo, msxdsl's `music.tempo` (the arcade march speeding up);
  nothing for a PT3 song or without music. **zt today:** a
  pool's `hurt … sound S priority p` drops the priority.
- **Built** (v0.5): `song S = pt3 "f.pt3" [once]` (written `song`, not
  `music`): the module in ROM as it is, msxdsl's PT3 player in the frame
  interrupt, the tone and volume tables of the module's version and table
  (msxdsl's, ported); `music S` stops the MML player (or the PT3 one for
  an MML song). On the MSX and the 128K (its AY); the 48K has none.
- **A song repeats**; `once` stops it at the end.
- **Built** (2026-11-29): `song S = mml "f.mml" [once] [volume n]`,
  msxdsl's `Song.from_file` (`A:`, `B:`, `C:` lines, `;` comments, the
  header `loop: yes|no`, which `once` overrides); `sfx B = afb "f.afb"
  [names "a b …"]`, the effects as `B.name` (their names in the bank,
  or those given), `sound B.name [priority p] [channel c]` (without a
  channel, the quietest music channel) played by msxdsl's ayFX player,
  on the MSX and the ZX 128K; on the 48K each effect is the beep
  derived from it (2026-11-30: a frame with the tone on sounds its
  period, one with the noise only a noise step). The bytes are
  msxdsl's (tests/zeta/mml: files.out, afb.out). Not built: `sfx (a, b)
  = afb` by position, `.afx` files (`pt3` is built since: above).
- **Built** (2026-12-13, mynos-4zav.28): an AY song's **tones**, its
  **echo**, songs **packed**:

  ```
  ; in the song's file: a Vortex Tracker II sample (a line a frame: T/t
  ; tone, N/n noise, E/e envelope, the tone and noise offsets, the
  ; amplitude F..0 and its slide _ + -; L the loop's first line)
  [Sample swell]
  release 2 at 2                    ; Zeta's: the note's last 2 ticks at 2
  Tne +000_ +00_ A_
  Tne +000_ +00_ F_ L *64           ; Zeta's: *N, the line N frames
  Tne +000_ +00_ E_ *64
  echo: 12 4                        ; channel A again on C, 12 frames later, 4 steps down
  A: T60 V8 O4 L8 @lyre             ; @name: the sample (the file's, or runtime/tones.vt2's)
  B: T60 V8 O1 L1 @swell
  ```

  `@name` plays the notes after it with the sample (`@0` none): its
  amplitude scales the note's volume as PT3's table, frame by frame;
  the compiler works out each sample at the volumes the song plays it
  at, into a few bytes in the song (a volume and its frames a byte),
  only the samples it plays; the player (music.asm's rt_mus_tones) reads
  a byte a step, about 230 T-states a frame with two channels toned.
  `release R at V`: the last R ticks of a note not tied at volume V
  (default none: the note to its end). The tone's volume only for now:
  a sample with its tone off, noise, the envelope or a tone offset, and
  ornaments, are refused (not yet). `echo: D K`: what channel A plays,
  again on C D frames later (1 to 32) and K steps down (0 to 15), while
  C is free (no note of its own, no effect: the heartbeat and the
  effects keep it); written to the AY only as it changes (rt_mus_echo,
  a 64-byte ring). A song with either may go down to octave 0 (the AY's
  B0; msxdsl's PLAY, 1). `song S = mml "f.mml" packed` (the 128K's):
  kept ZX0-packed, unpacked into a RAM buffer (the largest song's size)
  as it begins, within a frame, the music off meanwhile; every song of
  the program packed, or none. The tones, the echo and the unpacking are
  their own parts of the player, assembled only for the songs that
  have them (other games' images as they were).
- **Built** (2026-12-05, mynos-3rsx.53.1.2): the SCC's music, on a
  Konami SCC MegaROM (`game … megarom N scc`, §B9):

  ```
  wave lead = saw decay 3          # saw, square, pulse, narrow, triangle, sine, organ
  wave bell = [0, 24, …]           # or its 32 samples, -128..127
  song stage1 = scc a: "@0 T150 O5 …" b: "@1 …" c: "…" d: "…" e: "…" [once] [volume n]
  song stage2 = scc "stage2.mml"   # A: to E: lines, as an MML file's
  ```

  Five channels, a to e, in MSX BASIC's MML as the AY's songs, with `@k`:
  the k-th `wave` declared (from 0; every channel starts on wave 0); a
  wave's `decay N` lowers the volume a step every N frames from each
  note's start (0, the default: held). The periods are the SCC's (its
  clock over 32 (p + 1)); channels d and e share one wave (the SCC's
  fifth plays the fourth's: the last `@` of either wins). `music S`,
  `music stop`, `music tempo d` as for the AY's songs (one song plays at
  a time: an SCC song stops the AY's, and the other way round); the
  effects stay on the PSG (`sound`). runtime/scc.asm: the player writes a
  shadow of the registers, and rt_scc_flush, in page 1, maps the SCC
  (bank 0x3F at 0x9000) to write the waves and the periods that changed,
  the volumes and the channels on, then page 2's bank back. `bank auto` on an
  SCC song (2026-12-05): the songs, the waves and the effects in the
  audio bank, as the AY's (the player, in page 1, called through the
  audio bank's trampolines; the flush maps that bank back).
  tests/zeta/games/scc.zt (the
  emulator's SCC registers, `# expect scc: …`).
- **`noise [ … ]`** on a `tone` effect (built, 2026-12-15, mynos-4zav.53):
  tone and noise mixed, a step at a time: `period` the tone's (0: none
  that step), the list after `noise` the noise's (0 to 31, 0: none). Its
  bytes as a tone effect's, 3 a step (the noise period / 2 in the high
  byte's top four bits, the flags byte's bit 1); the player sets the
  channel's mixer each step (runtime/sfx.asm's SFXMIX, assembled only for
  a program with one). On the 128K for now; not the start of an
  `sfx … from K`. Knossos's ratchet: rusty clicks of noise, each with an
  iron ring.
- **`repeat N`** on a `tone` effect (built, 2026-12-15, mynos-4zav.53):
  it plays N times (1 to 4), its steps stored once: the count is in its
  flags byte (bits 6-7, the times it plays again), so its bytes are the
  same; the player starts it over at its end (runtime/sfx.asm's SFXREP,
  assembled only for a program with one). On the 128K for now. Knossos's
  ratchet: `… noise bank auto repeat 3`.
- **`sfx N = S from K`** (built, 2026-12-15, mynos-4zav.53): the effect S
  from its step K to its end, in S's own bytes (none of N's own: its
  label K steps into S's table). The byte before step K is read as N's
  flags byte, so not every step can start one: the compiler names those
  that can. A `tone` or `beep` effect declared before it; not an ayFX
  bank's. Knossos's cry is its roar from step 28.
- **`period`** is in units of the MSX's AY (1.7897725 MHz): on the 128K
  the compiler rescales it for its clock (1.7734 MHz), so the pitch stays.
  With `noise`, `period` is the noise period (R6, 0..31).
- **Mixer:** the effects take the channel where the music is quietest and
  give it back. **zt today:** an `afb` effect does; a `tone` effect takes
  channel 2 unless `channel c`.
- **The beeper** (ZX 48K, and anywhere with `beep`): one step per frame,
  which sounds for `ms` milliseconds within the frame (default 3, ~10
  kT): it does not block the game. `beep noise frames n` is noise for n
  frames. **zt today:** a `beep` on the Spectrums only (on the MSX an
  error).
- **The derived beep:** on the zx48 a `tone` without a `beep` clause
  becomes a beep by itself: one step per frame, the frequency clock / (16
  · period), a step at volume 0 silent; `noise` becomes `beep noise`.
- **ZX 48K:** an MML song plays on the beeper, two voices (channels a
  and b; c is not played; V ignored), each note cut 1/8 short unless
  tied (2026-12-06, mynos-3rsx.53.3.3: Mml.beeper_song, zx.asm's
  zbs_halt). The CPU makes the sound, so the song plays only while the
  loop waits for the frame interrupt: in a screen that waits (a title,
  Game Over) it sounds whole; in a busy scene it would sound in bursts,
  so a game's play scene has none. Its pitch is a few per cent flat when
  the frame's work takes that share of the frame; the border black while
  it plays. A PT3 song or an SCC one is an error on the 48K. With `music
  none on zx48` the songs and their `music S` are dropped, as before.
- **Music in the audio bank** (built 2026-12-02): `bank auto` at the end
  of a `song` or an `sfx` line puts its data in the audio bank, one bank
  for all of them (every song and effect has it, or none: the players
  read one bank). On the MSX a MegaROM's bank (the first with room); on
  the 128K a bank at 0xC000 (the first the program does not name). The
  players stay out of the banks (page 1; under 0xC000) and a wrapper
  (`za_…`) maps the bank around each call, the frame interrupt's too. On
  the 48K, and on the 128K when bank 7 stays at 0xC000 (a world's or a
  scroller's second screen, `ula.draw_to`), the data stays in the
  program. An `mml` is compiled for the target's frequency; a `pt3` is
  at 50 Hz, and on MSX at 60 Hz the player skips one frame in six.
  **zt today:** the MML player counts its tempo at the machine's rate (50
  or 60 Hz, read at run time on the MSX); the PT3 player (MSX and 128K)
  runs at every frame interrupt: the skip is **Not yet**.

## B4. Input

```
controls:
    stick move = cursors, joy 1, keys "QAOP" on zx
    stick aim = keys "WSAD", joy 2
    button fire = key space, joy 1 a, key m on zx
    button jump = key space, joy 1 a
```

- **Reading:** `move.x` and `move.y` are −1, 0 or +1; `held fire`,
  `pressed fire`, `released fire`; `pressed key f5` (**Not yet**).
- **`keys "…"`** gives the keys in the order up, down, left, right
  (`"QAOP"`, `"WSAD"`). `on M` limits a source to those machines.
- **The sources on the ZX:** `cursors` are 7, 6, 5, 8 (up, down, left,
  right; fire 0); `joy 1` is the Kempston (`a` the fire, `b` the second
  button where there is one); `joy 2` is the Sinclair, keys 6–0. A game
  does not write lines only for the ZX.
- **Default value**, if `controls` is missing: `stick move` (cursors and
  joystick 1, on ZX also QAOP), `button fire` (space and A), `button
  fire2` (M and B). **zt today:** on the MSX `fire2` is B only (no M); on
  the ZX no joystick: `move` the cursors and QAOP, `fire` space and 0,
  `fire2` M.

**Built** (2026-11-29, MSX1, MSX2, ZX): `controls:` with `stick NAME =`
and `button NAME =` lines; the sources `cursors`, `joy N` (a stick),
`joy N a`, `joy N b` (a button), `keys "UDLR"`, `key K` (the letters, the
digits, `space`, `enter`, `up`, `down`, `left`, `right`), each with `on M`
(`msx`, `msx1`, `msx2`, `zx`, `zx48`, `zx128`). `S.x`, `S.y` of each
stick, `held`, `pressed`, `released` of each button. `move`, `fire`,
`fire2` not declared keep their defaults (on the ZX: `move` the cursors
and QAOP, `fire` space and 0, `fire2` M). On the ZX `joy 1` is the
Kempston (ignored when the port reads 0xFF bits 5-7, no interface) and
`joy 2` the Sinclair, the keys 6 7 8 9 0: they are also the cursors, so
a second stick on `joy 2` needs `on msx` (tests/zeta/games/controls.zt).
A source may feed two controls (`key space` for `fire` and `lock`).
**Choices at run time** (2026-12-22, Knossos's Sinclair joystick): a
source followed by `if NAME` is read only while the variable `NAME` is
set, by `unless NAME` only while it is clear (`stick move = cursors
unless sinclair, joy 2 if sinclair`: on the ZX the Sinclair joystick's
keys are the cursors' too); a line `latch NAME = key K, …` sets `NAME`
(to true) when one of its keys is pressed, read with the controls, never
cleared by them: the game clears it (a choice by a press, in play too;
Knossos sets its `sinclair` from its title's menu instead, 1-4, the
Spectrum's usual way). `button fire2 = none` (or any
control): read from nowhere, no code (tests/zeta/games/controls2.zt). Not
built: `pressed key f5`, the keys outside that list. The reading, once
a frame, costs (from the instructions' times, not measured) about 55 T
for each keyboard row or port read and 20 T for each bit tested, 40 when
it is pressed. **zt today** (counted the same way): 55 T is an MSX
keyboard row; a Spectrum half-row about 30 T, the Kempston about 40, an
MSX joystick port about 160.

## B5. Library objects

```
object view = Scroller hardware(level, rows 21, bottom 3)     # SPLIT derived; zt today: an error without top 0 (1 + 21 + 3 is not 24), view.SPLIT not yet
object road = Road(track, tiles road_t)                       # not yet (zt: Scroller hardware(make_row, tiles T, …))
object canvas = Canvas(pages 2, clean 3)                      # zt today: clean not yet; on the MSX2 page P, not pages
```

Worlds are declared with `world`: `world W = rooms … tiles T` is a
`World`, `world W = rooms … cells IMG` a `BitmapWorld` (MSX2: **Not
yet**; `object W = BitmapWorld(rooms …, cells IMG, …)` is); the other
objects with `object`. An object is declared with named arguments; its
methods are called in the bodies (`view.step`); its constants and
properties are read at build time and in the game (`view.SPLIT`,
`level.spawns`: **Not yet**). The APIs are in the annex `LIBRARY.md`. The
declarations:

| Object | What | MSX1 | MSX2 | ZX |
|---|---|---|---|---|
| `World rooms` | flip-screen rooms (ASCII, CSV, Tiled) | yes | yes | yes |
| `BitmapWorld rooms` | rooms in bitmap, with fades | — | yes | — |
| `Scroller cells` | character scroll, vertical or horizontal | yes | yes | yes (shadow screen on the 128K; at most ~1 px per frame, L5) |
| `PixelScroll` | horizontal, 2 pixels a step, the second screen | — | — | 128K (LIBRARY L6b, built 2026-12-06) |
| `Scroller smooth` | to the pixel, pre-shifted tiles | yes | yes | — |
| `Scroller hardware` | R#23 + line interrupt | — | yes | — |
| `BitmapWorld scroll` | scrolling bitmap world. **zt today:** written `BitmapScroll(…)` | — | yes | — |
| `Road` | Road Fighter-style road. **Not yet** (zt: `Scroller hardware(make_row, …)`, MSX2) | yes | yes (hardware) | yes (in cells) |
| `Canvas` | blits, pages | — | yes | yes (CPU) |
| `Aim` | aiming tables | yes | yes | yes |

Objects accept the game's functions as arguments: `row = make_row` (a
`proc`), `pools = [Sentry, Turret]` (actors), `on_loaded = patch`.
**zt today:** `name value`, without `=` (`pools [Sentry, Turret]`); a row
proc is the first argument (`Scroller hardware(make_row, …)`);
`on_loaded`: **Not yet**.

The scrollers also have (L4): `follow A margin (m0, m1) [max n]`,
`checkpoints TABLE [kind K]` (§C6), and the writes into the ring
`view.poke(c, row, t)`, `view.blit(c, row, MAP)` (rows of the map; the map
in ROM does not change). **Built so far:** `follow A, margin (m0, m1),
max n` as the object's arguments; `checkpoints` a list of `(row, x)` on
the vertical scrollers (`kind K`: **Not yet**). **zt today:** `poke(c, y,
t)` at row y of the view shown, on the MSX only, not on axis x nor
`Scroller smooth`; `view.blit`: **Not yet**.

## B6. Palettes (MSX2, and the Spectrum's ULAplus)

```
palette dusk = png "dusk.png"             # 16 of 512; not yet (pal is)
palette night = pal "night.pal"
fade dusk -> night in 16                  # not yet (zt: the statement fade dusk, night, 16)
```

- **Statements:** `palette p`; `fade in 8`; `fade out 8`; `fade to p in n`.
  `fade in`, `fade out`, `fade to`: **Not yet** (**zt today:** `fade A,
  B, n`, from palette A to B in n + 1 frames, the game waiting).
- **The Spectrum** (mynos-4zav.10): ULAplus's 64 colours, four tables of
  8 inks and 8 papers that an attribute's FLASH and BRIGHT choose.
  `palette P = pal "F.pal"`: a JASC palette of 64 colours (ULAplus's
  order: entries FLASH * 32 + BRIGHT * 16 + ink, + 8 + paper), or of 16
  (the Spectrum's colours in its order, 0-7 plain and 8-15 BRIGHT: each
  table's inks and papers alike); each colour kept as ULAplus's G3 R3 B2.
  `palette P` writes its 64 entries to ports 0xBF3B and 0xFF3B and turns
  the palette on; `palette off` turns it off, the Spectrum's colours
  again. With the palette on FLASH no longer flashes (it chooses a table)
  and the border is table 0's paper. A Spectrum without ULAplus ignores
  the ports: its own colours stay (a game looks right on both if its
  palette keeps their roles: tests/zeta/games/ulaplus.zt).
- **On the other machines:** a palette is an error; `fade in/out` is
  allowed. On MSX1 and ZX it becomes a screen that turns on and off; on
  the Spectrum the attributes pass through BRIGHT and then through black.
  **zt today:** on the MSX1 a palette, `palette p` and `fade A, B, n` are
  accepted and change nothing on the screen; on the ZX, ULAplus's (above).
  `fade` on the ZX: an error. `fade in/out`: **Not yet** (as above).

## B7. Direct hardware

| Namespace | Machines | Contents |
|---|---|---|
| `vdp` | MSX | `vdp.reg(n, v)`, `vdp.scroll_y` (R#23, MSX2), `vdp.cmd.copy/fill/line/pset` (MSX2), `vdp.page`. `scroll_y`, `line`, `pset`, `vdp.page`: **Not yet** |
| `ay` | MSX, ZX 128K | registers. **Not yet** |
| `ula` | ZX | `ula.border`, `ula.attr(x, y, a)`, `ula.shadow on/off` (128K). **zt today:** the call forms `ula.border(c)`, `ula.shadow(on \| off)` |
| `bios` | MSX | **Not yet** |

The full signatures are in the annex.

## B8. Debugging

- **`log "x={}", x`** writes to the emulator's debug port (§E).
- **`mark NAME`** puts a mark for the profiler. **Not yet.**
- **In the final ROM** both disappear, except with `--debug`. **Not
  yet:** zt keeps `log` in every build and has no `--debug`.
- **`cheat "what it does": VAR = VALUE, …`** (built 2026-12-13,
  mynos-4zav.31): a cheat for the player's emulator, the game's own
  variables (`var`, a number's: u8, i8, u16, i16, bool) set to values
  of the build (checked as an assignment's); `VAR = ask`, a byte's: the
  player types it. `zt build` writes them beside the image, `GAME.pok`
  (the .POK of Fuse and other Spectrum emulators: bank 8, each variable's
  address in that build); MyNOS's emulators (zxspectrum, zx128, msx) read
  it with the game and list them on their poke screen (F2), each held
  (poked again after every frame) while it is on. Names 40 letters at
  most. Nothing goes into the game itself.

  ```
  cheat "Lives without end": lives = 255
  cheat "Start in room ... (at the title)": start_room = ask
  ```

## B9. Memory and banks

| Machine | Memory |
|---|---|
| MSX | ROM from 0x4000; RAM from 0xC000; ASCII16 MegaROM (bank 0 fixed, banks at 0x8000), or Konami SCC (`scc`: the same banks of 16 KB, each two of the cartridge's 8 KB) |
| ZX 48K | code from 0x8000; large buffers in 0x5B00–0x7FFF |
| ZX 128K | in addition, banks at 0xC000; shadow screen in bank 7 |

**Where things go:**
- **`bank N` at the start of a file** puts in that bank everything the
  file contains: actors, scenes, procedures, tables. The interrupt parts
  (`vblank`, `line`, `on vblank`) stay out of it, and are in bank 0.
  **Not yet** (`bank does not start a declaration`).
- **An image over 16 KB** (its RLE lines) is split into parts of whole
  lines, a bank each; `I.load` loads each part from its bank. The images
  and the sprite groups go to banks the program does not name; a sprite
  group's patterns are loaded from their bank by a loader in page 1.
- **An actor's generated procedures** (spawn, hits) are in its bank.
- **`bank N` at the end of a declaration** (`proc`, `actor`, `scene`,
  `const`, an asset) applies to that one only and wins over the file's.
  Built (v0.5): on a `proc`, an `actor`, a `scene` (its `vblank:` stays
  in the home: the interrupt runs it), a `const T: rom …` table and
  `tiles T` (only that bank's Zeta code reads them: a runtime routine,
  palette_table, vdp.copy, runs from another bank and does not see
  them). An `object … = Aim(…, bank N)` too.
- **`bank auto`** (built 2026-12-01, the MSX's MegaROM) on a `proc`, an
  `actor`, a `scene` or a `const T: rom …` table: the compiler picks the
  bank. A first build measures each in a bank of its own and notes what
  its code names; then a table and the code that reads it share a bank,
  a table the home reads (or two fixed banks) goes in page 1, code the
  interrupt calls stays in the home, a scroller's row proc goes in the
  scroller's bank, code that reads a table of bank N goes in bank N; the
  rest joined by its calls (the two that call each other most, while
  they fit a bank, a bank with fixed code taking what calls into it; a
  call from the code the updates reach, run every frame, weighs 16) and
  each block put where the room is most. A bank with a 256-byte
  alignment (a scroller's data) keeps 255 bytes spare. `ZETA_AUTO=1`
  prints the placement. A call into a scroller's runtime counts as a call
  into its bank. Built 2026-12-02 (mynos-3rsx.27): `bank auto` on the
  library's objects (Aim, BitmapWorld, BitmapScroll, BitmapHud, HudLayer:
  the procs and tables they make; a Scroller: its map, flags and routines
  as one block) and on `tiles` (their tables with the code that loads
  them). LANDFALL names no bank at all (75 trampolines). On the 128K the
  code's blocks go in banks 1, 3, 4, 6, 7 at 0xC000 (up to 0xFDFD), its
  tables and tiles stay in the program; on the 48K `bank auto` is the
  program's memory (tests/zeta/games/bankauto.zt on the MSX2 and both
  Spectrums). The audio bank: `bank auto` on the songs and effects
  (§B3, built 2026-12-02; LANDFALL's are there).
- **A table of bank N read from elsewhere** is an error (built
  2026-12-01): `P (f.zt:12) reads the table T of bank 4 from bank 6`.
- **The tables read by the interrupt** go in bank 0 or in the audio bank;
  the compiler puts them there.
- **On the 128K** globals and stack are never in the bank window. The
  pre-shifted sprites go in 0x8000–0xBFFF, or in a bank with a copy per
  frame (`--report` says which). **zt today:** they are in the program,
  with the code; the bank: **Not yet** (`--report` says only when they
  are in 4 positions). When the code of a 128K game with a world or a
  scroller does not fit under 0xC000 beside the second screen (bank 7),
  zt builds it again with the sprites in 4 positions, then, if that is
  not enough, without the second screen and in 8 again (2026-12-03:
  the smooth scroll before the odd x).

**Built** (v0.5, 2026-11-30): `game "…" for msx2 megarom N` (64, 128,
256, 512 KB, ASCII16): the first 32 KB are the home (banks 0 and 1, at
0x4000–0xBFFF, bank 1 mapped at boot), the banks from 2 on hold the image
sheets' lines (the first bank with room each); `I.load` maps the bank in
page 2 with the interrupts off, then bank 1 again (its routines in page
1). `proc NAME(…) bank N` puts the procedure's code in bank N: a call
across banks (from a bank to the home too: the home's second half is
bank 1) goes through a trampoline in page 1 that maps the callee's bank
and the caller's back (A kept through AF'); with code in banks the ROM's
tables and strings go in page 1 (every bank reads them), the frame and
line interrupts map bank 1 while they run, and a procedure the interrupt
calls cannot be banked. `actor A … bank N` puts the actor's methods and
scripts there, `scene S … bank N` its enter, update and timers (Ixtal:
the slimes, the archers, the Guardian, the title and the end in banks 3
and 4). On the 128K the same (v0.5): `proc … bank N`
with N among 1, 3, 4, 6, 7, the banks at 0xC000 (port 0x7FFD), the home's
bank 0, the snapshot holding each bank; not with a world (it keeps bank
7 there). `bank 0` too (2026-12-11, Knossos) when the program ends under
0xC000 (large sprites, an isometric world's pictures in banks): bank 0,
the home's second half, then holds only the interrupt's table, and its
16 KB take code as the others (inside zt it is bank 8, 0 being the
home). A home past 0xC000 is told with its largest parts. The audio bank: §B3. (The emulator takes a 64 KB file for a plain ROM: a MegaROM
is 128 KB at least to be recognised.)

**Built** (2026-12-05, mynos-3rsx.53.1.1): `game "…" for msx1 megarom N
scc`, Konami's SCC MegaROM (the cartridge with the sound chip, §B3): Zeta's
banks are the same 16 KB banks, bank b the cartridge's 8 KB banks 2b at
0x8000 (written at 0x9000) and 2b + 1 at 0xA000 (written at 0xB000); a map
is two writes where ASCII16's is one (34 T for 13, A lost); every map of
page 2 (the boot's, the interrupts', the trampolines', `I.load`'s,
`sprites.load`'s) the same way; the boot writes bank 1 too, so that a
mapper told by its writes (openMSX, fMSX, packages/msx) finds Konami SCC
(tests/zeta/games/sccbank.zt: banks 3, 4 and the last, 15).

`part NAME:` (ZX) splits the game into parts loaded from the tape one at a
time. Each part has its own scenes; `load part NAME` loads it and enters
it. The `per game` variables and the globals declared in the root are
kept from one part to the next. **Not yet** (`part` and `load part`).

---

# Part C — The game vocabulary

Every construct of this part is a declaration with a default behaviour
and a documented cost. Every actor can redefine `update:` or a method
(`hurt`, `die`) to replace it.

## C1. Rules of the game

```
rules:
    score digits 6 extra life every 25000 best best
    lives 3 max 6 out GameOver
    counter coins, keys
    safe 90 blink 4                          # after a hit
```

- **What it declares:** `score` (packed BCD of `digits` digits: it is
  added and shown without divisions; it is compared with constants),
  `lives`, the counters. All are `per game`. **zt today:** `score` is a
  u16 (0..65535); `digits` is the HUD's.
- **Statements that come from it:**
  - `score + n` (**zt today:** written `score += n`);
  - `lose life`, which at zero does `over`: the scene's `on over:`, then
    the `out` scene;
  - `new game`, which resets everything that is `per game`.
- **`best`** is the record. It is updated when leaving the `out` scene
  (which can still compare `score > best`) and at a victory (D30).

## C2. Sequence

**Not yet:** `skip key` and `fade N` (`flow`, `done`, `over`, `on over`
are built).

```
flow Title -> Descent -> Caves -> Base -> Run -> Ending -> Title
skip key f5                                   # debug: moves on to the next phase
```

- **`done [fade N]`** in a scene goes to the next one in the `flow`.
- **`over [fade N]`** goes to the `out` scene of `rules`.
- **`on over:`** in a scene runs when the lives reach zero, before the
  `after k` wait of `lives … out`.

## C3. HUD

```
hud top:                                      # or: bottom, at (x, y), pages 2 (bitmap); at, pages: not yet
    "SC" at 0; score at 3                      # "SC" at 0: not yet
    "HI" at 12; best at 15                     # not yet
    lives at 26 icon life max 5                # zt today: icon T.name (a sheet's tile)
    fuel at 21 bar 8 of FUEL_MAX tiles [fuel_empty, fuel_full]   # not yet
    boss.hp at 8 bar 16 of 64 while boss.alive   # not yet
    say at 11                                  # messages: `say "KEY CARD!" for 120`; not yet
```

- **On all screens:** the HUD is drawn on cells or in bitmap, in the font
  of the game or of the scene (§B1). **Built so far:** on cells, in a game
  with a `world` (without one the `hud` draws nothing).
- **Where:** a `hud` at the game level belongs to all the `scene`s that do
  not declare one of their own, and stays visible in the `screen … keep`s;
  a `hud` in the body of a scene is its own only (**Not yet**). `screen`s without
  `keep` have no HUD (D56).
- **Update:** every entry bound to a variable is redrawn when it changes,
  at most one entry per frame (with a budget). **zt today:** every changed
  entry is redrawn in the same frame.
- **Change of room or scene:** the HUD redraws itself; when a `say` is
  over, the entries it covered are redrawn. **zt today:** the HUD is drawn
  whole only at the world's `start`; `say`: **Not yet**.
- **Defaults:** numbers have leading zeros (`spaces` to remove them, as
  msxdsl's `Hud.score`); `icon` has `max 5`. **Not yet:** `spaces`.

## C4. Screens

```
screen Title picture "title.png" music theme:        # picture: MSX2 bitmap, or tiles; not yet
    text center 8, "THE ROOMS"
    number 20, 2, best digits 6                      # best: not yet; zt today: digits 1 to 5
    blink center 20, "PRESS SPACE" every 32
    on fire: new game; go Play
    after 900: demo                                  # §C12; not yet
screen Over keep:                                    # over the last room
    text center 12, "GAME OVER"
    after 150 or fire after 60: go Title
screen GameOver keep actors music over_song:         # over the stopped arena; keep actors: not yet
    enter: if score > best: text center 13, "NEW HIGH SCORE"   # best: not yet
    text center 11, "GAME OVER"
```

A `screen` is a scene without logic: text, picture, music, waits and
keys. Statements are written on `on`/`after`/`every` and in `enter:`.

- **The screen:** a `screen` starts clean. **`keep`** keeps the screen of
  the scene before, with its HUD, and turns off the sprites; **`keep
  actors`** also keeps the actors, still as with `freeze` and drawn, with
  the `effect`s going on (**Not yet**). On leaving, the pools are emptied as at every
  `go` (D55).

## C5. Controllers

| Trait | Main parameters |
|---|---|
| `platformer` | `speed jump cut gravity`, `ladders`, `jetpack fuel thrust cap`, `run accel friction skid`, `rides A`. **Not yet:** `ladders`, `jetpack`, `run`, `rides` |
| `topdown` | `speed dirs 8`, `bounds`. **Not yet:** `bounds` |
| `ship` | `speed`, `bounds`. **Not yet** |
| `twinstick` | `speed`, `move stick`, `aim stick`, `lock button` |
| `racer` | `top accel brake`, `ground from MAP`, `rough T speed`. **Not yet** |
| all | `fire A every N [on BUTTON] [dirs D \| dir facing] [speed v] [from (dx, dy)] [sound S]`. **Built so far:** on the `twinstick`, with `dirs 8`; not `on`, `dir facing` |

```
actor Pilot platformer speed 1.25 jump -3.5 cut -1.0 jetpack sprite pilot_s hitbox (3, 2, 10, 14) body (2, 0, 12, 16):   # jetpack: not yet
    anims stand 0, walk 1..=2 every 8, air 3, jet 4, climb 5..=6 by y, hurt 7   # not yet: ranges, jet, by y, hurt
    rides Slab                                   # its lifts; not yet
    fire Bolt on fire2 dir facing speed 3 from (12, 1) sound blast_s   # not yet on a platformer
    still while opening                          # not yet
```

- **What they do:** they read the controls, move (with collision on the
  tiles of the world or of the scroller), choose the animation from the
  state and draw.
- **Two boxes:** `body` is the one the movement moves against the tiles
  and the `bounds`; `hitbox` the one for collisions between actors. Each
  one, if missing, is the other; if both are missing, the sprite (D57).
  **zt today:** a missing `body` is the `hitbox`; a missing `hitbox` is
  (0, 0, 16, 16), whatever the `body` or the sprite.
  `hit`/`hits` compare the boxes modulo 256 on an axis whose positions
  are bytes, as msxdsl's aabb: a box across the screen's edge (y 254, 12
  high) also covers 0..9 (2026-12-02; wide positions: modulo 2^16).
- **`anims`** maps the controller's states to frames; also allowed
  without a controller (`stand`, `hurt`, `dead`). **Built so far:** `hurt`
  and `dead` on a pool whose `hurt` line has `safe`, `knock` or `dying`.
- **Defaults of the `platformer`** (those of `rooms.py`): no short jump
  (`cut v` turns it on), `hang` on the first frame of `climb`, `fire2`
  runs only with `run`. **Not yet:** `run`.
- **`rides A`:** the top of A's hitbox acts as a `platform` and carries
  whoever stands on it by A's displacement in the frame. **Not yet.**
- **`fire`** shoots while the button is held (`fire` if `on` is missing);
  `dir facing` is the actor's facing, and `from` is mirrored with it.
  **Built so far:** the `twinstick`'s (while the aim is off centre or the
  lock held); not `on`, `dir facing`.
- **Variants are written:** an `update:` of the actor replaces the
  controller. Inside it, `control` runs the default behaviour, so things
  can be added before or after. **zt today:** `control()`.

## C6. Combat

```
actor Bat max 6 sprite bat_s:
    hp 2 score 100 die effect Puff sound boom_s   # zt today: hp, score, die a line each
    harms Hero                                 # touching it calls hero.hurt
actor Sword sprite sword_s life 14:              # zt today: life n a line of its own
    strikes Bat, Skeleton, Ghost               # hitting them calls their hurt
actor Shot max 4 sprite shot_s:
    strikes Grunt, Hulk once every 2           # on alternate frames
actor Hero …:
    hurt safe 90 blink 4 knock 2.5 for 10 respawn entry sound hurt_s   # blink, knock: not yet on a controller
```

- **`hp`** gives the enemy its hit points. `hurt` takes them away; at zero
  the actor dies. Dying, it gives `score` and leaves `effect`;
  **`die_quiet()`** (v0.4: a method; v0.3's `die quiet`) leaves the
  effect and the sound without points.
- **`harms X`** and **`strikes X`** are the declared collisions; both pass
  who hits. v0.4, as built: before calling `X.hurt()` they set the
  globals `hit_x`, `hit_y` to the hitter's position, which `knock` uses;
  `n` and `src` in `hurt:` are *not built*.
- **`deadly`** marks an actor as deadly to the touch; it is used with
  `hits deadly` or with `harms`. **Not yet.**
- **`every n`** on a declared collision tests it for each slot one frame
  in n. **Built so far:** on `strikes` (n a power of 2); not on `harms`.
- **The declared collisions** are all tested after the actors (L0, step
  5b), `deadly` included. **zt today:** each actor tests its own in its
  step (`act_()`), not after all the actors.
- **`on Shot hits Air: …`**, at the scene level, is a collision written
  by hand, evaluated by the runtime once per frame. **Not yet.**
- **The `hurt` state** follows only a non-fatal hit and lasts `knock … for
  n`, or otherwise `safe` frames. The respawn clears it, together with
  the velocity and the ladder. **zt today:** a pool's `hurt` state lasts
  `safe` frames, also with `knock`; a controller has none.
- **`respawn entry|here|start|checkpoint`**, or a `respawn:` method, runs
  at step 4a of the frame after the death, with the screen off. Built:
  the hero's only, `entry` (the platformer: the room's entry) and `here`
  (the twinstick: where it is), at once in `hurt`. **Not yet:** `start`,
  `checkpoint`, a `respawn:` method.
  `checkpoint` uses the scroller's `checkpoints`: the next one is passed
  when the hero is on the ground beyond its row, and play restarts with
  the view centred there; the first is the start. **Built so far:** a
  vertical scroller's `checkpoints`, passed by the followed actor's feet
  without the ground test; `view.restart`, called by the game. `safe` is
  re-armed at the respawn.

## C7. Effects and short lives

```
effect Puff sprite puff_s anim [0, 1, 2, 3] every 4      # animates and dies
effect Blast sprite boom_s anim [0, 1, 2, 1] every 4 loop # until someone removes it
effect Bonus sprite bonus_s life 60 rise every 4
actor Shot max 4 sprite shot_s life 40 kill offscreen   # zt today: life n a line; kill offscreen: not yet
actor Bat max 3 sprite bat_s anim [0, 1] every 8         # `anim` on actors too
actor Electrode max 8 cells electrode_t                  # drawn with tiles, without sprites
```

`cells T [size (w, h)]` (built 2026-12-03): redrawn when its cell or its
frame changes, erased at `kill` and `clear` (LIBRARY L22).

## C8. Movements

| Form | Movement |
|---|---|
| `moves straight vx vy` | in a straight line. **Built so far:** `moves straight`, with the spawn's vx, vy |
| `moves patrol speed s turn walls ledges` | back and forth, turns at walls and ledges. **Built so far:** `moves patrol speed s` (it always turns at both) |
| `moves wave vx a period p vy b period q [bounce walls [xy]]` | square wave; the first half-wave has the sign written. **Not yet:** `xy` |
| `moves chase Hero speed s every E` | chases the hero, in steps; E a number or a variable (a field), the spawn's `mt` its phase |
| `moves wander speed s [every E] [dirs 4\|8] turn every a..b [toward A [odds n]]` | turns at random, sometimes towards A; `every E` (v0.4): a step every E frames. **zt today:** E a power of 2 |
| `moves shuttle vx\|vy v for E` | back and forth, E frames each way. **Not yet** |
| `moves fall [gravity g] [max v]` | falls. **Not yet** |
| `moves path PATH speed s` | a declared path. **Not yet** |

Alongside the movement:
- **`bounds clamp|bounce|kill|turn [sprite]`**, on the `body` (or on the
  sprite's rectangle with `sprite`), with respect to the arena or the
  screen. **Not yet:** `turn`; `bounds` on a `platformer` or a `topdown`;
- **`arena (x0, y0)..(x1, y1)`**, at the game or scene level. **Built so
  far:** at the game level;
- **`on step: STMT`** (at each step of `chase`), **`on tile F, …: STMT`**
  (when the centre of the `body`, or with `fall` its bottom, enters a tile
  with one of those flags: `on tile solid: kill`; **Not yet**);
- **`scrolls with view [keep]`**: an actor in world coordinates,
  converted by the scroller; out of view it is not drawn and does not
  act, beyond the view it dies, unless `keep`. **Built so far:**
  `scrolls with VIEW` moves the actor's `y` with the scenery; out of view,
  beyond it, `keep`: **Not yet**.

## C9. Firing and aiming

```
fire Bullet from (x, y) at hero speed 1.25 dirs 32
fire Shot from (x, y + 4) dir move speed 3      # not yet
emits Drop every p * 8                        # an actor line: a dripper; not yet
```

The aiming tables (`Aim`) are generated by the compiler, one per number
of directions and speed, shared also with an `Aim` declared the same.
With `dirs D` the projectile also receives `dir` (0..D−1). **zt today:**
only from a `twinstick`'s `fire … every`; `fire … at` (in an actor's
methods only) does not set it. `emits A every
E [while C]` makes A appear on the actor every E frames. **Not yet.**

## C10. Spawns and waves

```
waves WAVES on view rows [up|down]:         # while the view advances; not yet
    weaver -> spawn Enemy(kind WEAVER) every 16 count 4
    turret on tile pad -> spawn Turret
    boss -> go Boss
place Grunt count w.grunts random in arena away (CENTER_X, CENTER_Y, 41) (mt 1 + rand(32))
place each Grunt random in (16, 24)..(240, 176) away (CENTER_X, CENTER_Y, 41)   # repositions the live ones
spawns from level                            # the map's 'b's (World); not yet
formation Invaders of Alien grid (6, 4) step (24, 16):   # a grid that marches together
    march 8 down 8 within 16..=232 every 26..2
emits Bomb(vy = 2.0) chance 1 in 20 from (6, 8)           # an actor's or a formation's line
```

- **`formation`** (built 2026-12-03, LIBRARY L23): a grid of a pool's
  slots that marches together, sideways and down at its band's edges,
  faster as it thins; `F.start(x, y)`, `on step:`, `on empty:`,
  `F.count`, `F.bottom`. **`emits`** (built): every E frames or with a
  chance a frame, from the actor (from a random member of a formation).

- **Named arguments** without `=` everywhere: `spawn A(x, y, kind
  WEAVER)`. **zt today:** `spawn A(x = …, y = …, kind = …)`, each field
  named, with `=`.
- **`place`** makes `count` actors appear, or with `each P` (or a slot: **Not yet**)
  moves the live ones; the rectangle is `arena` or a written one, the
  sprite's 16 × 16 inside it; `away (x, y, r)`: at a distance of r at
  least, by the larger of the differences (8 attempts, then the last);
  the fields in parentheses are evaluated for each spawn (**zt today:**
  only after an `away (x, y, r)`). `clear A, B`
  empties pools.
- **`'@': spawn Hero`** makes the hero appear only with `start` and
  `enter`, never at a change of room. **zt today:** with `start`
  (`level.enter` is not built).

## C11. Tiles that act (worlds)

In the legend of a `world`:

| Form | Effect |
|---|---|
| `pickup score 10, coins + 1, sound coin_s` | the tile disappears and stays remembered |
| `key keys`, `door opens with keys sound door_s` | keys and doors |
| `exit if keys > 0: go Victory` | conditional exit |
| `hazard` | calls the hero's `hurt` |
| `switch opens doors from "doors.csv" becomes switch_on` | switches. **Not yet** |
| `say lines "terminal.txt" for 360` | messages in the HUD. **Not yet** |
| `on room: …` | the change of room (exit and entry are already handled) |

`'.'` and `' '` without an entry are the empty tile (the first of the
sheet). **Not yet.**

## C12. Demo, transitions, palettes over time

**Not yet** (zt has no `demo`, `palette schedule`, `go … fade`, `soft …
over page`).

```
demo keys "demo.keys"                        # or: demo random seed 4 frames 1500
palette schedule DUSK -> TWILIGHT -> NIGHT over 7200 steps 16      # MSX2
```

- **Transitions:** `go Play fade 8`.
- **Software sprites on MSX2:** `actor Boss soft sprite boss_s over page
  3`. The restore from the clean background, the blit and the double
  buffer are done by the runtime.

## C13. Portability of the vocabulary

All the vocabulary of this part exists on all machines, with four
exceptions:
- `palette schedule` (**Not yet**) is MSX2 only;
- `soft over page` (**Not yet**) is MSX2 only (the ZX has software sprites of its own);
- `picture` (**Not yet**) on ZX needs a convertible image (a `.scr`, or a PNG that
  respects the cells);
- songs on the 48K: on its beeper, while the loop waits (§B3).

The cost changes from machine to machine: it is measured on each
(`zt profile`, a scenario's `# cost: N`; a static estimate by `--report`
is in IDEAS.md).
`tick every 2 on zx128` halves the frequency of the game logic
without rewriting the timings. **Not yet.** **Built so far**
(2026-12-06): `tick every N` with `rate native` (the scenes' loop waits
N frames a step; the times are the game's steps; LIBRARY §C13).

**50 and 60 Hz.** The timings and speeds of the vocabulary are written
per frame at 60 Hz (`rate 60`, the default: the msxdsl games). On the ZX,
which runs at 50 Hz, the compiler rescales them as `tick` does (timings ×
5/6, speeds × 6/5, accelerations × 36/25), so the game runs at the speed
of the MSX; the two factors compose. MSXs at 50 Hz are not rescaled (as
in msxdsl). `rate native` removes the rescaling; code written by hand
uses `hz` (§A4) (D58).

**Built** (2026-11-30): on the Spectrum, unless `rate native`, zt
rescales the vocabulary's times (`every`, `life`, `safe`, `dying`, `for`,
`turn every`, `coyote`, a wave's `period`, an effect's `every` and
`life`, `fire … every`) by 5/6, its speeds (`speed`, `jump`, `cut`,
`fall`, `climb`, `patrol`, a wave's `vx`/`vy`, `knock`, the shots', the
`Aim`s') by 6/5, `gravity` by 36/25; a wave's period that is no longer a
power of 2 counts with a comparison, `wander … every E` steps 3 times in
5 frames for E = 2 (an accumulator). `chase … every NAME` (a variable)
is not rescaled: the game writes it with `hz`. `hz` is 60 on the MSX,
50 on the Spectrum. Not built: `tick every 2`, `rate` for an MSX at 50
Hz. Note: `90 * hz // 60` inside code is computed in the type of its
context (a u8 wraps). v0.6: no longer; the build computes it with
whole numbers, as a `const` (§A6).

**Scroller cells on the ZX** moves the view by one row every 8 frames,
about 1 px per frame (L5): a game that asks for more (`follow … max 4`)
falls behind (a warning from `--report`: IDEAS.md). LANDFALL Caves on the ZX is not a `when`
block, but another version of the phase (a shaft of rooms). **Not yet**
(LANDFALL is built for the MSX2 only).

---

# Part D — Tools

Built (v0.4): `zt build GAME.zt [--target T] [--report] [--asm] [--sym]`
(**zt today:** `--asm FILE`, `--sym FILE`, and `-o OUT`),
`zt run`, `zt test`, `zt profile` (the T-states of a frame by routine);
`run`, `test` and `profile` use MyNOS's emulators through emu/1, headless
for `test` and `profile`. v0.6: `--debug` (`log` is built only with it:
`run`, `test`, `profile` and tests/zeta build with it; without it a
`log` is checked and leaves nothing); `--tap`, a tape for the 48K or the
128K instead of a snapshot (a BASIC loader, a loader of the blocks at
0x6000, the program, the 128K's banks), loaded by the ROM as by a real
machine, its memory then as a snapshot's (the banks, the RAM past the
program and under it, from 0x5C00, cleared: 2026-12-16, mynos-4zav.54);
`--report` prints the files in their order of declaration.
Not built: `zt assets`.

**Testing a game:** its first comment lines are scenarios (**zt today:**
such a `# ` line anywhere in the file counts), each run on
every machine of the game line (or on those its `on` line names):

```
# frames: 900                     frames to run (default 200)
# keys: 250:SPACE 300:RIGHT:500   typed at a frame (KEY:N held N frames)
# input: 100:RIGHT+SPACE 160:     held from a frame on (empty: released)
# poke: 120:g_lives:1             a byte into a symbol at a frame
# expect screen: GAME OVER        text on the screen at the end (a line's start)
# expect log: score 420           a line printed by `log`
# expect sprites: 3               the sprites in the MSX's sprite table
# expect sound: yes               the Spectrum made a sound (or none) (tests/zeta)
# cost: 60                        the last 60 frames' cost (tests/zeta)   # zt today: 60 frames more after the run, each measured
# scenario: second                another scenario starts here
# on: zx                          this scenario on those machines only (msx, zx: a family)
```

On the Spectrum the screen's text is read from the bitmap: a sprite over
a letter hides it. On the MSX2 the scenarios' frames are shifted by its
later start (C-BIOS). Not built: assertions on RAM and VRAM, budgets per
frame, the log of the scene joins.

---

## C14. Isometric worlds (Filmation)

**Built so far** (mynos-ovtn.1, branch `iso`; the Spectrum's;
`isoroom.zt`): `world W = iso` with its blocks (`flat` ones: the floor,
drawn first) and rooms, `objects "FILE"` (pictures, `object NAME [foot
N] [base N] [width N]`, pre-shifted 8 ways; `base`: its bottom line that many lines
above its footprint's front corner, a figure standing in the middle of
its footprint; `width`: as wide as that (it is centred on its width:
pictures that make one figure placed together, Knossos's Theseus's top
half and his legs, the same width); `object NAME mirror OTHER`: OTHER's picture the other way
round, facing the other way); `W.draw(room)` (the room, back to front,
through the blocks' masks), `W.place(k, picture, x, y, z)` (up to 8
objects), `W.hide(k)`, `W.update()` (what moved drawn again in a buffer,
in depth order, then copied: a step in about 3 frames on the 48K);
`W.free(x, y, z, w, d, h)` (1 if the box is in the room and in no solid
block) and `W.floor(x, y, z, w, d)` (the highest block top under the
footprint at or below z, else 0): walking, falling, jumping onto blocks,
written in the game (`isoroom.zt`); and the same by the vocabulary,
`actor Hero iso walker picture P [height h] [foot f] [x X y Y z Z]
[speed n] [jump j] [slot k] [turns] [steps n] [stride s] [slide n] [stand n]:` (a singleton: its place `wx`, `wy`, `wz`;
`speed`: units a frame, a number or a variable's name, the game's to change;
`turns`: P is the first of four pictures, the way it faces, +y, +x, -x,
-y (down-left, down-right, up-left, up-right on the screen); `steps n`:
each the first of n, in turn as it walks, a frame every 6; `stride s`:
the first of the n standing, the others the walk, the next every s units
walked (the feet keep to the ground, and stay still against a wall); `slide n`:
walking straight into a block that overlaps its side by n units or less
(a doorway's jamb, a column's corner), it sidesteps toward the opening, a
unit a frame, until it walks on, as Filmation's hero is sidestepped into
a doorway (Knight Lore; 2026-12-12): the overlap a sum on its place and
the square that blocked it (`W.blocked`), the box tested only when it is
n or less; `stand n` (1 to f; 2026-12-30): what it stands on is looked
for under its feet only, a square n units wide in the middle of its
foot, the foot still its box against the walls: once its feet are off a
block's edge it is stepped off, a unit a frame (the block `W.blocked`
gives the way), till its foot clears the block, then falls (Knossos's
Theseus stood on a larnax with his feet beside its lid); `place`'s
picture may be an expression with pictures' names in it, `P + look * 2
+ step`;
`act_()`, its default update: the stick, `free`, fire jumps, it falls,
it is placed in the world when it moved; the game calls `W.update()`
once a frame, after its actors: `isowalk.zt`); `W.cell(cx, cy, cz)`,
the block in a cell (by its number in blocks.txt; 0 empty); `block NAME
inset N` (1 to 7; 2026-12-12): the block solid only in the square N
units inside its cell each side, a column's shaft, a jar, so the walkers
come as near as it is drawn (as Knight Lore's objects have each their
size); `W.blocked(k)`: the square the last `free` found in the way (its
x from, x to, y from, y to, both ends in it); `W.face_at(b)`: where painted
block b's face is, 24 bytes (line k / 2's two, the leftmost pixel the top
bit), drawn so the next time the block is (a sign the game paints from its
state). `world W = iso … shifts 4 once` (2026-12-11, mynos-4zav.22,
after Gunfright's Filmation II): each object's picture stored once (its
lines, each byte a mask, 1 opaque, and a picture), shifted 2 pixels a
step and flipped as drawn (`mirror` pictures a flag, not a copy; zi_srow,
through tables in the bank of those pictures); a figure in two parts
(`top`) and its mirrors keep their shifted copies, placed at every step
(composed as now: no slower). Knossos: its seven others in 616 bytes, not
3.3 KB. With `flip` too (2026-12-17, the owner's; ZIFLIP; a branch,
isoflip): the two-part figure's mirrors not kept either, Knight Lore's
way: each picture they mirror keeps a state byte before its data (0 as
drawn, 1 flipped) and, composed facing the other way, its four copies
are flipped in place first (through the shift tables' bit-reversal
page, 8 lines at a time) and the state toggled; a mirror at shift t its
picture's copy 8 - t flipped (t = 0: copy 0, drawn from its second
pair). Knossos: Theseus's 16 mirrors, 8,640 bytes; walking straight as
fast, each way (its pixels the same, every loop); a turn between a way
and its mirror (up and left, down and right) some 8 frames, the
pictures of the way turned to flipped back. `dark` (2026-12-17, the
owner's; ZI_DARK, ZIDARK; Knossos's dark rooms): `zi_draw` fills the
room's colours with `zi_attr`'s, a byte the game sets, not ZI_ATTR (0:
the room drawn as ever, black on black; the game lights it, a disc of
cells about the hero, its ring chequered, saving the bits the chequer
takes: knossos.zt's `light`); other worlds keep ZI_ATTR, their bytes
the same. Painted blocks (2026-12-11, mynos-4zav.21): in
blocks.txt, after the others, `block NAME face BASE left|right` and 12
lines of 16 (X ink, - paper): BASE with that picture painted on its left
or right face (its lines 1 to 12, along the face's slope), the engine
painting it over BASE as it draws it (zi_fpaint): 24 bytes a block, not
224 (Knossos's bull-leaping fresco: six of them, a 48 x 24 picture on a
wall). On the 128K the blocks' pictures are in a bank (ZI_BLKB), mapped
as they are drawn: the home's room kept. `W.refresh(cx, cy, cz, k)`: a cell set in the room shown
(after `W.draw(255)` a `W.set` writes it) drawn again at the next
`W.update()`, marked on object k's record, not the whole room (a stone
landing as rubble: Knossos). **Knossos**
(`knossos.zt`, once Lore; mynos-4zav): the demonstration, Theseus in the
labyrinth: six rooms in a map of 2 x 3 (doorways by the game, from a
table), a labrys in each, larnakes, spikes; Theseus facing the way he
walks, two steps each way; the blocks drawn along the isometric faces
(`knossos/art/*.py` make the pictures). To come: the Minotaur, the
fight, Ariadne's thread, the escape, music (128K).
**On the MSX, a trial** (2026-12-29, mynos-3rsx.54; `isoroom.zt` on the
MSX1 and the MSX2): screen 2, whose bitmap is 256 x 192 with two colours
as the Spectrum's. The room and the objects are composed in RAM by a
compositor of the MSX's own (`runtime/isomsx.asm`: `zi_rect`, in place of
`iso.asm`'s); `zi_vout` writes the rectangle to the VDP, 30 T a byte;
`zi_draw` draws a room through `zi_rect` too, in three bands. The same
pixels as `iso.asm`'s compositor (`isopix.zt`); a step 52,000 T (14.5 ms:
within a frame), a room 1.17 million T (0.33 s). With `iso.asm`'s, as at
first: 172,000 T and 2.6 million. The interrupts wait for a picture at a
time, 10,000 T at most (14,000 as a whole room is cleared).
`ink`, `paper`, `bright`: the TMS9918's nearest colours. **Knossos's
world on the MSX** (2026-12-30, mynos-4zav.77.1; `isopalace.zt`, the 128K's
bitmaps to the pixel at every tenth step, `# expect bits: same`): on a
MegaROM the objects' pictures in its banks (each whole in one, mapped in
page 2 as it is drawn or composed: zi_robjs and zi_comp in page 1);
`once` and `flip`, which save the 128K's RAM by shifting and mirroring
the pictures as they are drawn, in place, are there the compiler's
copies, the same pixels (a cartridge's ROM has the room, and cannot be
flipped in place); figures in two parts (`top`) composed in RAM
(zi_cbuf); painted blocks painted in the compositor's buffer (zi_fpaint);
`dark`: the room's colours `zi_attr`'s, a byte in the MSX's colours.

**Not yet:** `pushable`,
`carryable`, `moves patrol`, objects standing on objects, exits, the
MSX2. The worlds of
Ultimate's Filmation (Knight Lore, Alien 8, 1984) and Filmation II (Head
over Heels, 1987): rooms of blocks in three dimensions, seen from a
fixed corner, objects that walk, fall, are stood on, pushed and carried.
The Spectrum first: it draws everything in software, and so do these
worlds; the MSX in screen 2, the same way (above); the MSX2's bitmap
screens later, through its VDP's commands.

```
game "Lore" for zx48, zx128

world castle = iso "lore/rooms.txt" blocks "lore/blocks.txt" cols 7 rows 7 layers 5 ink 6 paper 0:
    '#': stone                             # the legend: a character, a block of blocks.txt
    '^': spikes hazard
    'D': door exit
    'b': spawn Box
actor Hero iso walker speed 1 jump 12 sprite hero_s size (12, 12, 18)
actor Box max 6 iso pushable carryable falls sprite box_s size (14, 14, 14)
actor Guard max 4 iso moves patrol harms Hero sprite guard_s size (12, 12, 16)
```

- **Blocks.** `blocks.txt`: `block NAME`, then its picture, 28 lines of
  32 characters (`X` or `#` ink, `-` paper, `.` or a space nothing: the
  mask comes from it): its top, a diamond 32 × 16, and its sides, 12
  lines. At most 255 blocks.
- **Space.** A room is a box of cells, `cols X rows Y layers Z` (X + Y at
  most 16, the screen's width): X to the right
  and down the screen, Y to the left and down, Z up. A cell is 16 × 16
  units across and 12 high; an object's position is in units (`x`, `y`,
  `z`, `ufix`), its box `size (w, d, h)` from its lowest, nearest corner.
- **The picture.** Isometric: a point (x, y, z) is shown at column
  `ox + x − y`, line `oy + (x + y) / 2 − z`; a block is 32 pixels wide,
  its top a diamond 32 × 16 and its sides 12 high, so its columns fall on
  whole bytes. A room is drawn once, on entry, back to front, each block
  through its mask; then each frame redraws only where objects moved: the
  rectangle around an object's old and new places, every block and object
  in it again in depth order, clipped to it, in a buffer, then copied to
  the screen (no flicker, no tearing). An object's depth: x + y of its
  box's centre, then its z; blocks the same by their cell.
- **Colour.** A room has one ink and one paper (the Spectrum's
  attributes are 8 × 8 cells: as Filmation, the room's colours, not each
  object's); its HUD has its own.
- **`rooms.txt`.** Rooms one after the other, each its layers from the
  floor up, a layer Y lines of X characters (`.` empty), a blank line
  between layers, `room N exits n: 3, e: 4` before them (the rooms on
  its four sides; a door's cell, in a wall, is the way through).
- **Movement.** Boxes against boxes: a block's cell, an object's box. An
  object `falls` until something is under it; it stands on blocks and on
  objects (one carried on a moving one moves with it). `walker`: the
  stick moves along X and Y (the screen's diagonals), `jump` height in
  units; `pushable` is moved by a walker that walks into it, if nothing
  is behind; `carryable` is picked up (`fire2`) and put down where the
  carrier stands. `moves patrol` turns at a wall; `harms`, `hazard`,
  `hp` as for flat worlds (C6, C11).
- **Leaving a room.** Walking out through an exit enters the next room
  at the opposite side; the room is drawn again (on the 128K on the
  second screen, then shown).
- **What it costs.** On entry the room's drawing (`--report` says how
  long); each frame, the rectangles of what moved: Knight Lore's speed,
  a few objects at 12-25 frames a second on the Spectrum.


# Part E — Outside v0.4

- MSX2+.
- Screens 6 and 7.
- Recursion, pointers.
- Konami and ASCII8 mappers.
- Interlace.
- +2A/+3.

---

# §H — What changed, and why

## v0.1 → v0.2: the first round

Five paper rewrites, in `validation/` (validation notes, not in the
repository): Robotron (`robotron/REPORT.md`), The Rooms and Castle of
Shadows (`rooms-castle-REPORT.md`), the six scenes of LANDFALL
(`landfall-A-`, `landfall-B-REPORT.md`), Ruins of Ixtal and Sky Raid
(`ixtal-skyraid-REPORT.md`).

**Result of v0.1:** the games can be written, but only with 10–20 missing
constructs per game, and they are barely shorter than in msxdsl (lines of
code, msxdsl → v0.1): Robotron 851 → 747 (−12%), The Rooms 177 → 171
(−3%), Castle 441 → 450 (+2%), LANDFALL A 966 → 837 (−13%) and B 2,108 →
1,852 (−12%), Ixtal 709 → 657 (−7%), Sky Raid, two files in one, 1,291 →
666 (−48%).

A single source for several machines works, and it is where Zeta goes
beyond msxdsl: Sky Raid, Castle MegaROM, The Rooms on ZX with 18 more
lines. For the rest, v0.1 was a transliteration at msxdsl's level.

**What v0.2 adds:**

| Area | New |
|---|---|
| Gaps common to all the reports | input (§B4); sound and music (§B3); declarable library objects (§B5); asset properties at build time and a richer build library (§A4); tile sheets by name (§B1); palettes (§B6) |
| Modules and banks | cycles between files, global names (§A1); `bank` per file and per actor (§A7, §B9) |
| Interrupts | `line at` per scene (§A8); `on vblank first` (§A9) |
| Ambiguities closed | `true`/`false`; reserved words (`frame`, `wait`); singletons; `kill` that ends; `for` over pools; `%` and `//`; `round`; `when` with sets and negation; one ROM per target |
| Declarative vocabulary (Part C) | the new level, taken from the proposals of the five reports |

**The vocabulary, by estimate, reduces the games like this** (on the v0.1
code): Robotron −44%, The Rooms −23% (measured), Castle ~−34%, LANDFALL A
~−55% and B ~−30%, Ixtal and Sky Raid ~−28%.

## v0.2 → v0.3: the second round

Three complete rewrites with v0.2, by new agents (in `round2/`, validation
notes, not in the repository):

| Game | Targets | msxdsl | Zeta v0.2 + proposals | v0.2 only | Report |
|---|---|---|---|---|---|
| The Rooms (without the art) | msx1, zx48, zx128 | 156 | 51 (−67%) | — | `rooms-round2.md` |
| MSX Robotron | msx2, zx128 | 851 | 236 (−72%) | ~320 (−62%) | `robotron-round2.md` |
| LANDFALL Caves + `common` | msx2 | 823 | 231 (−72%) | ~290 (−65%) | `caves-round2.md` |

The ZX-only lines: 7 in The Rooms (2 with the derived beep), 5 in
Robotron. The library removes the machine work; three weaknesses were
left: half of the code still procedural, in the two models Part C did not
have (the fixed-screen arcade game, the platformer on a scroller); about
ten defaults different from msxdsl, which show when playing (this SPEC's
example was wrong in nine places); on the ZX, Robotron at its peak is 1.3×
over the frame and Caves is not credible.

**What v0.3 changes** (one line per proposal in `CHANGES-v0.3.md`,
validation notes, not in the repository):

| Area | New |
|---|---|
| Fixed-screen arcade | `freeze`/`thaw` and the scene timers (§A8); `screen … keep [actors]` (§C4); `P.count` (§A7); `moves wander`, `chase … every E` with `on step` (§C8); `die quiet`, `src` in `hurt`, `every n` on collisions (§C6); `cycle` (§B1); `place each` (§C10) |
| Platformer on a scroller | `body` and `hitbox` (§C5); `scrolls with view keep`; `checkpoints`, `respawn:`, `on over` (§C6, §C2); `font` and the HUD after `say` (§B1, §C3); `follow … max`; `rides`, `fire` for all controllers, `still while`; `moves shuttle`, `moves fall`, `on tile`; `emits` (§C9); `view.poke`/`blit` (§B5) |
| Assets and sound | art in `txt`; banks as namespaces; `dedupe`, `reduce`; beep derived from `tone`, `beep noise`, non-blocking beep; songs that repeat, `music keep` (§B1–§B3) |
| Tested defaults | no `cut`; `hang`; the `hurt` state; `bounce walls` on the x axis; the sign of the wave; `center` rounded down; zeros in the HUD; where the HUD is; `go` empties the pools |
| ZX | software sprites without flicker (§B2); 50/60 Hz (§C13); the controls (§B4); the step of `Scroller cells` (L5) |
| Ambiguities | order between files and first scene (§A1); vocabulary words and fields (§A2); enums, casts, `Color` (§A3); CSV (§A4); `deadly` at step 5b; `banner` (§A8); `waves … up\|down` (§C10); `bank` per declaration (§B9) |

The new decisions are D51–D80 in LIBRARY §L25. With v0.3 The Rooms is the
example at the top (42 lines); Robotron and Caves would go down, by
estimate, to ~190 and ~165 lines, almost only declarations and the code
that really belongs to the game (the grunts' stride, the moth's flight,
the airlock).

**Next steps of phase 0:**

1. A third round: Robotron and Caves with v0.3 by new agents, plus a game
   not yet seen (Castle or Ixtal).
2. The open questions of `CHANGES-v0.3.md` (Robotron and Caves on the ZX,
   timed waves).

## v0.3 → v0.4: building it

Phases 1 to 5 (bd mynos-3rsx.1 – .6) built zt: the compiler (OCaml, in
MyNOS's `zeta` package), the runtime (msxdsl's Z80 routines, and Zeta's
own for the Spectrum), the tests (tests/zeta: more than 90 checks, the
games' scenarios on four machines, the MML and ayFX bytes against
msxdsl's, the assembler against sjasmplus). The acceptance games:

| Game | Machines | msxdsl | Zeta | Notes |
|---|---|---|---|---|
| The Rooms | msx1, msx2, zx48, zx128 | 156 | 126 (with its scenarios and comments) | the same screens as msxdsl's ROM with the same keys |
| Castle of Shadows | msx1, msx2 | 441 | 365 | idem |
| MSX Robotron | msx2, msx1, zx128, zx48 | 937 (non-blank lines, five files) | 436 (606 written by hand like msxdsl's) | the title and the HUD to the letter; 40.9 kT a frame on the MSX2 (msxdsl 32.9) |

**Where the text changes, and why** (each one met building a game):

| Section | v0.4 | Why |
|---|---|---|
| §A8 the loop | the scene's `update` before the actors | it is what the scenes run; the `freeze` it writes applies at once |
| §A8 `freeze` | at once; `still` methods; `go` thaws | Robotron's phases: the arena stops in the frame the hero dies |
| §A6 constants in code | computed in the context's type; `const` for arithmetic on `hz` | `100 * hz // 60` wrapped in a u8 and broke Robotron on the ZX |
| §A7 methods | `act_()`, `look_()`, `still`, `hurt`, `die`, `die_quiet` | an `update:` by hand must be able to keep the vocabulary's steps (the hulk's own frame) |
| §C6 | `hit_x`, `hit_y` for the hitter; `die_quiet()` | the simplest `src` that `knock` needs |
| §C8 | `wander … every E`; `chase … every NAME` | msxdsl's hulks step on odd frames; grunts at a variable pace |
| §C10 | `place … away (x, y, r) (fields)`, `clear A, B` | Robotron's waves |
| §C13 | the rescaling built; small times by an accumulator, not rounded | `every 2` × 5/6 rounds back to 2 |
| §B1 | sheets' `at` and `T.base`, `T.load()` on every machine, `reduce` on the Spectrum | Robotron's three sheets without a world |
| §B2 | the MSX2 without rotation; the Spectrum keeps unchanged sprites; 4 pre-shifts when 8 do not fit | the cost of a frame, the memory of the 48K |
| §B3 | `.mml` files, ayFX banks, their derived beeps on the 48K | Robotron's assets |
| §B4 | `controls:` built; undeclared defaults kept | Robotron's second stick |
| Part D | the scenario lines, `# on:` | the Spectrum's frames are not the MSX's |

The decisions taken while building are in `doc/JOURNAL-apps.md` (the
entries of 2026-11-27 to 2026-11-30); the bugs found on the way (a loop
counter in a register read from the RAM, the Spectrum's `fill`) are
there too.

**Not built** (the rest of the design stays as v0.3 wrote it): traits,
enums and flags, MegaROM and banks, `part`s, the bitmap worlds and the
MSX2 scrollers, `Road`, `Canvas`, palettes over time, `topdown`, `ship`,
`racer`, the HUD without a world, `rules` extras (`extra life`, `best`),
`flow`, `waves`, `demo`, `tick`, `say`, `banner`, switches; the LIBRARY's
"Built" notes and its last table say exactly what is. **zt today:** built
since: MegaROM and banks, the bitmap worlds, the MSX2 scrollers, `Canvas`,
`topdown`, `extra life`, a road (as `Scroller hardware(make_row, …)`), the
HUD objects `HudLayer` and `BitmapHud`.

