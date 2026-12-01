# 8. Colours and graphics

## The screen

The screen is a picture of 256 × 192 dots, in sixteen colours, with a
border around it. Text and drawings are on the same picture, as on the
ZX Spectrum: `PRINT` draws its characters into it, and when the text
scrolls up, the drawings go up with it.

Dots are counted from 0, as on every home computer: `x` from 0 (left)
to 255 (right), `y` from 0 (top) to 191 (bottom). Colours are numbered
from 0 to 15 (appendix C has them all):

| | | | |
|---|---|---|---|
| 0 black | 4 red | 8 dark green | 12 blue |
| 1 white | 5 orange | 9 light green | 13 night blue |
| 2 dark grey | 6 yellow | 10 teal | 14 violet |
| 3 light grey | 7 brown | 11 light blue | 15 pink |

## Text in colour

`COLOR fg` sets the colour of what `PRINT` writes from now on, `COLOR
fg, bg` its background too; `BORDER c` colours the border; `CLS` clears
the screen with the background's colour. `LOCATE col, row` puts the
cursor at a column (1 to 32) and a row (1 to 24).

```basic
CLS
BORDER 4
FOR c = 0 TO 15
  COLOR c
  PRINT "colour "; c
NEXT
COLOR 6, 0
LOCATE 12, 20
PRINT " MyNOS "
COLOR 1, 13
```

## Dots and lines

```basic
CLS
PSET 128, 96, 6
LINE 0, 0, 255, 191, 4
LINE 0, 191, 255, 0, 11
RECT 20, 20, 235, 171, 9
RECT 100, 70, 156, 122, 5, TRUE
CIRCLE 128, 96, 60, 1
```

- `PSET x, y, c` sets a dot; `PRESET x, y` clears it (to the
  background's colour).
- `LINE x1, y1, x2, y2, c` draws a line.
- `RECT x1, y1, x2, y2, c` draws a rectangle; with `TRUE` after the
  colour, a filled one.
- `CIRCLE x, y, r, c` draws a circle of radius `r` around `x, y`.
- `PAINT x, y, c` fills the region around `x, y` that has the colour of
  that dot, up to where the colour changes.

Without the colour, they use the text's. Coordinates can be fractions,
or approximate numbers from `SIN` and `COS`: they are rounded to the
nearest dot. Dots outside the screen are simply not drawn.

`POINT(x, y)` tells the colour of a dot (-1 outside the screen):

```basic
CLS
PSET 10, 10, 6
PRINT POINT(10, 10)
```

## A drawing that moves

The screen shows what changed about twenty-five times a second, while
the program runs. A dot drawn and then cleared makes a thing that
moves; `WAIT` gives the eye time to see it:

```basic
CLS
x = 0 : dx = 3
y = 96 : dy = 2
FOR t = 1 TO 300
  PSET x, y, 6
  WAIT 0.02
  PRESET x, y
  x = x + dx : y = y + dy
  IF x < 0 OR x > 255 THEN dx = -dx
  IF y < 0 OR y > 191 THEN dy = -dy
NEXT
```

## A picture from mathematics

Approximate numbers are fast, and good for drawings: this one goes
round a circle with `SIN` and `COS`, and joins dots that are far apart
on it.

```basic
CLS
n = 36 : k = 7
FOR i = 0 TO n - 1
  a = 2 * PI * i / n
  b = 2 * PI * ((i * k) MOD n) / n
  LINE 128 + 90 * COS(a), 96 + 90 * SIN(a), 128 + 90 * COS(b), 96 + 90 * SIN(b), 1 + i MOD 15
NEXT
```
