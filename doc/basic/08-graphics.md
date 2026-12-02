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
PRINT "MyNOS"
COLOR 1, 13
```
```output
colour 0
colour 1
colour 2
colour 3
colour 4
colour 5
colour 6
colour 7
colour 8
colour 9
colour 10
colour 11
colour 12
colour 13
colour 14
colour 15
MyNOS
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
PRINT POINT(128, 96), POINT(20, 20), POINT(0, 0), POINT(188, 96)
```
```output
5       9       4       1
```

The last line asks the screen what it has: the middle is the filled
rectangle's, the corner of the frame its colour, the line's start and
the circle's right side theirs.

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
PRINT POINT(10, 10); " "; POINT(11, 10); " "; POINT(300, 10)
PRESET 10, 10
PRINT POINT(10, 10)
```
```output
6 13 -1
13
```

13 is the background's colour, the dark blue the machine starts with.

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
PRINT "The dot stopped at "; x; ", "; y
```
```output
The dot stopped at 138, 76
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
PRINT POINT(218, 96); " "; POINT(128, 96)
```
```output
1 4
```

The first dot of the circle has the first line's colour, 1; the
middle, the colour of the last line that crossed it.

## A finer screen: SCREEN 2

The machine starts in `SCREEN 1`: 256×192 dots, 16 colours, 32×24
characters. `SCREEN 2` doubles it each way: 512×384 dots, 64×48
characters, and 256 colours. It clears the screen; `SCREEN 1` goes
back. `XSIZE` and `YSIZE` say how big the screen is, so that a program
can draw for both:

```basic
SCREEN 2
PRINT XSIZE; " x "; YSIZE
SCREEN 1
```
```output
512 x 384
```

The 256 colours: 0 to 15 are the sixteen of `SCREEN 1`; 16 to 231 mix
red, green and blue in six steps each (colour 16 + 36 × red + 6 × green
+ blue, each from 0 to 5); 232 to 255 are 24 greys, from black to white.

```basic
SCREEN 2
FOR r = 0 TO 5 : FOR g = 0 TO 5 : FOR b = 0 TO 5
  RECT 40 + 70 * r + 10 * b, 40 + 10 * g, 48 + 70 * r + 10 * b, 48 + 10 * g, 16 + 36 * r + 6 * g + b, TRUE
NEXT : NEXT : NEXT
FOR i = 0 TO 23 : RECT 40 + 16 * i, 120, 54 + 16 * i, 140, 232 + i, TRUE : NEXT
PRINT POINT(44, 44); " "; POINT(444, 94); " "; POINT(44, 130); " "; POINT(412, 130)
SCREEN 1
```
```output
16 231 232 255
```

Six squares of 6 × 6: in each, red is the same, green grows downwards
and blue to the right; below them, the greys. `POINT` gives the
colours' numbers: the cube's first (black) and last (white), the
greys' first and last.

`PALETTE n, r, g, b` changes colour `n` (red, green and blue from 0 to
255), and everything on the screen in that colour changes at once: the
old trick of the colours that run. `PALETTE` alone, or `RUN`, gives the
machine's colours back.

```basic
CLS
FOR i = 0 TO 5 : CIRCLE 128, 96, 10 + 12 * i, 10 + i : NEXT
FOR t = 1 TO 60
  FOR i = 0 TO 5
    PALETTE 10 + i, INT(128 + 127 * SIN(t / 5 + i)), 64, INT(128 + 127 * COS(t / 5 + i))
  NEXT
  WAIT 0.05
NEXT
PALETTE
PRINT POINT(138, 96)
```
```output
10
```

The circles' dots never change: the first is still colour 10, as
`POINT` says. What changes is what colour 10 looks like.

## Sprites

Sprites are small figures that move over the picture without touching
it, as on the MSX: the thing a game is made of. `SPRITE p, rows` draws
pattern `p` (0 to 63) with a list of up to 16 texts of up to 16
characters: `.` is clear, `#` the sprite's colour, `0` to `9` and `A` to
`F` the colours 0 to 15. `PUT SPRITE n, x, y, p, colour` shows sprite
`n` (0 to 31) with that pattern at `x, y`; `PUT SPRITE n, OFF` takes it
away.

```basic
SPRITE 0, ["..##..", ".####.", "######", ".####.", "..##.."]
PUT SPRITE 1, 100, 100, 0, 6
PUT SPRITE 2, 102, 101, 0, 9
PUT SPRITE 3, 200, 50, 0
PRINT HIT(1); HIT(3)
```
```output
[2][]
```

`HIT(n)` lists the sprites that touch sprite `n` (their dots, not the
clear ones): the crash of a game. A sprite with a lower number is
above one with a higher. Sprites are not in the picture: `POINT` sees
what is under them, and `CLS` leaves them; `SCREEN` takes them away.

## Without flicker: FRAME

A drawing that moves flickers when the eye sees it half drawn. After
`FRAME`, what the program draws is shown only at the next `FRAME`, all
at once, and `FRAME` waits for the machine's next frame (50 a second):
a game's loop gets its pace for free.

```basic
SPRITE 0, ["#####", "#####", "#####"]
FOR x = 0 TO XSIZE - 5
  PUT SPRITE 0, x, 90, 0, 10
  FRAME
NEXT
PRINT "frames: "; x; ", "; x / 50; " seconds"
```
```output
frames: 252, 5.04 seconds
```

252 frames at 50 a second: the bar crosses the screen in five seconds,
whatever the machine's speed.

`FRAME OFF` shows everything as it is drawn again, and so do the end of
the program, an error, Esc, `INPUT` and `Ready.`.
