# Appendix B. Keys and characters

## At Ready. and in INPUT

| Key | |
|---|---|
| arrows | move the cursor over the whole screen |
| a character | written over the one under the cursor; in insert mode, inserted there, the rest of the line moving right |
| Backspace | deletes the character before the cursor; the rest of the line moves left |
| Delete | deletes the character under the cursor |
| Insert | insert mode on or off, as on the MSX: the cursor the lower half of its square; Enter and the arrows turn it off |
| Home | the top left corner |
| End | after the last character of the line |
| Ctrl-L | clears the screen |
| Ctrl-V | types MyNOS's clipboard (what another window copied, or the computer through VNC): each line, then Enter, so a listing pasted goes in line by line |
| Enter | the line under the cursor (all its rows) to BASIC |
| Esc | stops a program, or an `INPUT` |

## In EDIT

| Key | |
|---|---|
| a character | inserted at the cursor |
| arrows, Home, End | move; Home and End within the line |
| Page Up, Page Down | a page up or down |
| Enter | splits the line, keeping its indentation |
| Backspace | deletes before the cursor; at the start of a line, joins it to the one above |
| Delete | deletes under the cursor; at the end of a line, joins the next to it |
| Tab | two spaces |
| Ctrl-V | inserts MyNOS's clipboard, its lines as they are (their own indentation) |
| Esc | back to `Ready.`, with the program changed |
| F5, Ctrl-R | runs the program |

## What INKEY$ gives

| Key | `INKEY$` |
|---|---|
| a character | that character |
| → ← ↑ ↓ | `CHR$(28)`, `CHR$(29)`, `CHR$(30)`, `CHR$(31)` |
| Enter | `CHR$(13)` |
| Backspace | `CHR$(8)` |
| other keys | `""` |

## What STICK and STRIG see

The keys held down, not typed: `STICK(0)` the arrows, as the MSX's
joystick (8 1 2 above, 7 0 3 in the middle, 6 5 4 below; two opposite
arrows cancel), `STRIG(0)` space. They read the keyboard of the
machine's window; while it is not in front, nothing is held. The keys
typed while a program reads them are forgotten when it stops: a game's
arrows and spaces do not end up at `Ready.`.

## The characters

The font is MyNOS BASIC's own, 8 × 8 dots, its letters in 5 × 7 with a
row below for the tails of g, j, p, q and y; the zero is slashed, so as
not to be taken for an O. It has the ASCII characters (space to `~`),
the letters and signs of the Italian keyboard (`à è é ì ò ù`,
`À È É Ì Ò Ù`, `ç ° £ § €`), `…`, the blocks `▀ ▄ █ ▌ ▐ ░ ▒ ▓`, and the four quarters `◐ ◓ ◑ ◒`
that turn while the machine waits. A character it does not have is
drawn as `?`.

The font is the text file `font.txt`, beside the program
(`/usr/local/pkg/basic`): each character is its code, then eight rows of
eight, `#` for ink and `.` for paper. A letter can be drawn again with
any editor, or a character added, and the machine uses it at its next
start:

```
U+0041 A
..###...
.#...#..
.#...#..
.#####..
.#...#..
.#...#..
.#...#..
........
```

```basic
FOR c = 9600 TO 9619
  PRINT CHR$(c);
NEXT
PRINT
```
```output
▀▁▂▃▄▅▆▇█▉▊▋▌▍▎▏▐░▒▓
```
