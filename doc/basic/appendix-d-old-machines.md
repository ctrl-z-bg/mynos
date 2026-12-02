# Appendix D. For those who knew the old machines

MyNOS BASIC looks like the BASICs of the C64, the MSX and the Spectrum,
and most of what you remember works. What does not, and why:

| On the old machines | Here | Why |
|---|---|---|
| numbers in five bytes, rounded: `0.1 + 0.2 = 0.3` false | exact numbers, fractions; approximate only where they must be, marked `~` | the answers are right |
| a space before positive numbers in `PRINT` | no space | what you print is what you get |
| true is -1 | `TRUE` and `FALSE` are values of their own | conditions are not numbers |
| a variable never set is 0 | an error: `x has no value` | a typing slip is found |
| two letters of a name count | every letter | |
| arrays from 0 (`DIM A(10)` has 11) | from 1, everywhere: lists, texts, `DIM` | one rule |
| `FOR` runs once even when the start is past the end | does not run | |
| `GOTO` anywhere | not into a block or a procedure, checked before `RUN` | a jump that cannot work is found at once |
| tokens in memory, keywords crunched | the program is text | it can be read, sent, compared |
| `VPOKE`, `POKE`, `PEEK`, `VARPTR` | not there | no memory map to poke; the screen and the sound have their own statements |
| MSX: `SCREEN 2` was 256×192 in 16 colours | `SCREEN 1` is that; `SCREEN 2` is 512×384 in 256 colours | twice as fine, the same programs |
| MSX: `SPRITE$(0) = CHR$(…)+…`, eight bytes | `SPRITE 0, ["..##..", …]`, a picture in text, up to 16×16 and several colours | a sprite can be read |
| MSX: `PUT SPRITE 1, (x, y), c, p` | `PUT SPRITE 1, x, y, p, c` | as the drawing statements |
| MSX: `ON SPRITE GOSUB` | `HIT(n)`, asked when the program wants | no jumps from nowhere |
| MSX: `COLOR = (n, r, g, b)`, 0 to 7 | `PALETTE n, r, g, b`, 0 to 255 | |
| MSX: `SOUND reg, value` wrote the chip | `SOUND hz, ms`; the chip through `PLAY`'s letters (`S`, `M`, `X`, `Y`) | the music says what it means |
| MSX: `PLAY` on three voices | the same, and `X`, `Y` for the noise the MSX's `PLAY` lacked | |
| `TRON`, `TROFF` | `BREAK`, `STEP`, `STEP BACK` | a program can be gone back in |
| `MID$(A$, 1, 1)` on bytes | on characters, Unicode | `è` is one character |
| `RUN` keeps the screen | `RUN` clears it | a clean start |
| a quote cannot be in a text | written twice: `""` | |

What is new: lists and dictionaries (and JSON), `SUB` and `FUNCTION`
with variables of their own, `WHILE` and block `IF`, `TRY … CATCH`,
labels, `EDIT` for programs without numbers, `FOR EACH`, `CLOSE`, exact
`TIMER`; a debugger that goes back (`STEP BACK`); procedures that run at
the same time on the machine's cores (`SPAWN`, `SEND`, `RECEIVE`);
`FRAME`, for drawings without flicker; `HELP`, the manual at `Ready.`;
and what no home computer had around it: a language model (`ASK$`,
`LISTING`, `EXPLAIN`), the network (`HTTP$`), two machines playing
together (`LINK`), programs shared as on a BBS (`SHARE`), the system's
services (`CALL`), and a recorder of everything (`TRACE`).

An MSX program's sprites, written for here:

```basic
SPRITE 0, ["..####..", ".######.", "##.##.##", "########", ".#.##.#.", "#......#"]
FOR x = 0 TO 240 STEP 8
  PUT SPRITE 0, x, 80, 0, 9
  FRAME
NEXT
PRINT "the last at "; x - 8
```
```output
the last at 240
```

```basic
PRINT 0.1 + 0.2 = 0.3; " "; 1 / 3 * 3 = 1
```
```output
TRUE TRUE
```
