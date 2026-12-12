# basic: MyNOS BASIC

A home computer of 2026 inside MyNOS: `Ready.`, a border, its own 8×8
font and sixteen colours, the C64's screen editor, line numbers if you
want them; numbers exact as long as they can be, texts in Unicode,
lists and dictionaries, graphics and sound.

```
basic                  the machine, in a window
basic FILE.bas         a program loaded and run in the window
basic -e 'PRINT 2^100' a line, run here, on standard output
basic -p FILE.bas      a program, run here, on standard output
basic --test FILE.md   the examples of a Markdown file, run as tests
```

## At Ready.

A line with a number goes into the program; a line without one runs at
once. Move the cursor onto any line on the screen with the arrows,
change it and press Enter: that is how lines are corrected.

- `RUN`, `LIST [10-50]`, `NEW`, `CLEAR`, `CONT` (after Esc or `STOP`),
  `RENUM [start, step]`.
- `SAVE "name"`, `LOAD "name"`, `RUN "name"`, `DIR`: in `/home/user/basic`.
- `EDIT`: the whole page, for programs without numbers. Esc goes back
  to Ready., F5 (or Ctrl-R) runs.
- Esc stops a program: `Break in 20`.

## Two games

`/usr/local/pkg/basic/games` has two games written in MyNOS BASIC, to play
and to read: `basic /usr/local/pkg/basic/games/swarm.bas`, a swarm that comes
down and dives at your ship (hold the arrows, space fires), and
`basic /usr/local/pkg/basic/games/maze.bas`, a robot eating the dots of a
maze while four sparks hunt it. Esc stops them; `LIST` shows them.
Chapter 13 of the manual explains them.

## A taste

```
10 FOR I = 0 TO 15 : COLOR I : PRINT "MyNOS "; : NEXT
20 COLOR 1 : PRINT : PRINT 2^100 / 3
30 CIRCLE 128, 96, 40, 4 : PAINT 128, 96, 9
40 PLAY "T180 O4 L8 CDEFGAB>C"
```

```
PRINT 0.1 + 0.2 = 0.3        TRUE
PRINT 10 / 3                 3.3333333333…
PRINT SQR(2)                 ~1.4142135623731
d = {"title": "Elite", "year": 1984} : PRINT d.title
```

The manual, a tutorial and a reference in the manner of the home
computers' (its examples are tests), is in `/usr/local/pkg/basic/manual`,
`packages/basic/doc` in MyNOS's sources (the package's own); why the language is as it is, in
`doc/decisions/basic.md` (a copy in `/usr/local/pkg/basic/tests/basic.md`). The palette and the font are the text
files `palette.txt` and `font.txt` beside the program: change them, and
the machine changes at its next start.

License: MIT (the text is LICENSE). The manual (`manual/`) and the
decision (`tests/basic.md`) are documentation, as MyNOS's: CC BY 4.0
(`manual/LICENSE`), their examples of code also MIT.
