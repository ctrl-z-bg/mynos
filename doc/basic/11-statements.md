# 11. Statements and commands

In alphabetical order. In the forms, `[ ]` marks what may be left out,
`…` what may be repeated; `n`, `x`, `c` are numbers (`c` a colour from 0
to 15), `a$` a text, `l` a list, `d` a dictionary, `target` a line
number or a label. Statements may be typed at `Ready.` or written in a
program; the commands marked **Ready.** only at `Ready.`.

---

### APPEND

`APPEND l, x` — adds `x` at the end of the list `l` (a variable, or an
element of one: `APPEND d.items, x`).

```basic
l = [1]
APPEND l, 2
PRINT l
```
```output
[1, 2]
```

Errors: `Type mismatch` if `l` is not a list; in a `$` list, if `x` is
not text.

### BEEP

`BEEP` — a short beep (880 Hz, a tenth of a second), after the music
already playing. Silent without a sound card.

### BORDER

`BORDER c` — the border's colour.

### CIRCLE

`CIRCLE x, y, r [, c]` — a circle of radius `r` around `x, y`.
Errors: `Out of domain in CIRCLE` if `r` is negative.

### CLEAR — Ready.

`CLEAR` — forgets every variable; the program stays.

### CLS

`CLS` — clears the screen with the background's colour, and puts the
cursor at the top left.

### COLOR

`COLOR fg [, bg]` — the colour of the text written from now on, and its
background. Errors: `Out of domain in COLOR` outside 0 to 15.

### CONT — Ready.

`CONT` — goes on with the program stopped by Esc or `STOP`, from where
it was (an `INPUT` asks again; a long operation broken off is done
again). Errors: `Can't continue` if the program ended, stopped on an
error, or was changed.

### DATA

`DATA item, item, …` — values for `READ`: numbers, texts in quotes, or
texts without quotes (to the next comma). The program does not run
them; `READ` takes them in the order they are written.

### DIGITS

`DIGITS n` — how many decimals a fraction that goes on is written with,
from 0 to 1000 (10 at the start, and after `RUN`).

```basic
DIGITS 5
PRINT 1 / 3
```
```output
0.33333…
```

### DIM

`DIM name(n) [, …]`, `DIM name(n, m)` — makes a list of `n` zeros (of
empty texts, for a `$` name), or a list of `n` lists of `m`.

```basic
DIM a(3), b$(2), t(2, 2)
PRINT a; b$; t
```
```output
[0, 0, 0]["", ""][[0, 0], [0, 0]]
```

### DIR — Ready.

`DIR` — the programs in `/disk/basic`.

### EDIT — Ready.

`EDIT` — the whole page, to write and change a program (chapter 2).
Esc back to `Ready.`, F5 or Ctrl-R runs.

### END

`END` — ends the program. Also `END IF`, `END WHILE`, `END SUB`,
`END FUNCTION`, which close blocks.

### EXIT

`EXIT FOR`, `EXIT WHILE` — leaves the innermost loop of that kind.
`EXIT SUB`, `EXIT FUNCTION` — leaves the procedure (a `FUNCTION` left so
gives no value: an error where its value is used).

### FOR … NEXT

`FOR v = first TO last [STEP s]` … `NEXT [v]` — runs the statements
with `v` from `first`, growing by `s` (1 without `STEP`), as long as it
is not past `last`. `first`, `last` and `s` are worked out once, at the
start. A loop whose start is past its end does not run. After the loop,
`v` is the first value past `last`.

```basic
FOR i = 1 TO 2 : PRINT i; : NEXT : PRINT " "; i
```
```output
12 3
```

Errors: `NEXT without FOR`, `FOR without NEXT`, `NEXT x, but the loop is
on i`.

### FOR EACH … NEXT

`FOR EACH v IN l` … `NEXT` — runs the statements once for each element
of the list `l`, in `v`; for a dictionary, its keys; for a text, its
characters. The list is the one it was at the start: changing it in the
loop does not change the loop.

### FUNCTION … END FUNCTION

`FUNCTION NAME[(p, …)]` … `RETURN value` … `END FUNCTION` — a function
of the program, used in expressions as `NAME(values)`. Its name ends in
`$` if it gives text. See chapter 7. Errors: `NAME ended without
RETURN`, `NAME takes 2 arguments`.

### GLOBAL

`GLOBAL name, …` — in a procedure: these names are the main program's
variables.

### GOSUB

`GOSUB target` — jumps, and `RETURN` comes back after the `GOSUB`.
Errors: `GOSUB too deep (1000)`; the jumps' errors of `GOTO`.

### GOTO

`GOTO target` — goes on from the line `target`. Checked before the
program starts: `No line 100`, `No label again`, `GOTO into a FOR block`
(or `WHILE`, `IF`), `GOTO into a SUB`, `GOTO out of a SUB`.

### IF

`IF cond THEN statements [ELSE statements]` on one line;
`IF cond THEN target` jumps. With nothing after `THEN`, a block:
`IF cond THEN` … `[ELSEIF cond THEN …]` … `[ELSE …]` … `END IF`.
Errors: `Type mismatch` if the condition is a text or a structure;
`IF without END IF`.

### INPUT

`INPUT ["question";] v [, v …]` — writes the question and `? `, and
waits for a line; the values go into the variables (several separated
by commas). A variable without `$` takes a number: `Not a number,
again` asks again. Esc stops the program; `CONT` asks again.

### LET

`[LET] v = x` — gives `v` the value `x`; `LET` may be left out. `v` may
be an element: `l[2] = 5`, `d.key = "x"`, `t(1, 2) = 0`. Errors: `Type
mismatch` (text into a name without `$`, or the other way round),
`Index 5 out of 1 to 3`.

### LINE

`LINE x1, y1, x2, y2 [, c]` — a line between two dots.

### LIST — Ready.

`LIST`, `LIST 20`, `LIST 10-50`, `LIST -50`, `LIST 50-` — the program,
or a part of it.

### LOAD — Ready.

`LOAD "name"` — reads a program from `/disk/basic` (`.bas` is added
when the name has none; a name from `/` is a path). The variables stay.
Errors: `No file /disk/basic/name.bas`.

### LOCATE

`LOCATE col, row` — the cursor at a column (1 to 32) and a row (1 to
24). Errors: `Out of domain in LOCATE`.

### NEW — Ready.

`NEW` — forgets the program and the variables.

### ON

`ON n GOTO target, …`, `ON n GOSUB target, …` — goes to the n-th target
(from 1); with n outside them, on to the next statement.

### PAINT

`PAINT x, y [, c]` — fills the region of the colour of `x, y`.

### PLAY

`PLAY music$` — plays music in the MSX's language (chapter 9), in the
background. Errors: `Bad music: … at n`.

### PRESET

`PRESET x, y` — the dot back to the background's colour.

### PRINT

`PRINT [item] [; item] [, item] …`, `? …` — writes. `;` adds nothing
between items, `,` goes to the next column of 8; a `;` or `,` at the
end keeps the cursor on the row. Numbers as chapter 3 says, texts as
they are, lists and dictionaries as in a program.

### PSET

`PSET x, y [, c]` — a dot.

### RANDOMIZE

`RANDOMIZE [n]` — `RND`'s sequence from the seed `n` (the same each
time), or from the clock without it.

### READ

`READ v [, v …]` — the next values of `DATA` into the variables.
Errors: `Out of DATA`, `Not a number: "x"`.

### RECT

`RECT x1, y1, x2, y2 [, c [, filled]]` — a rectangle with these
corners; `filled` `TRUE` fills it.

### REM, '

`REM text`, `' text` — a comment, to the end of the line.

### REMOVE

`REMOVE l, i` — takes the i-th element out of a list; `REMOVE d, k$` the
key out of a dictionary. Errors: `Index 4 out of 1 to 3`, `No key "x"`.

### RENUM — Ready.

`RENUM [start [, step]]` — numbers every line again (10, 20… without
arguments), and the jumps to numbers with them.

### RESTORE

`RESTORE [target]` — the next `READ` takes the first `DATA` again, or
the first one from the line `target`.

### RETURN

`RETURN` — back after the last `GOSUB`; `RETURN value` — in a
`FUNCTION`, its value. Errors: `RETURN without GOSUB`.

### RUN — Ready.

`RUN` — runs the program from its start, from a clean state: no
variables, no `GOSUB` waiting, `DATA` from the start, `DIGITS 10`, the
screen cleared. `RUN "name"` loads it first.

### SAVE — Ready.

`SAVE "name"` — writes the program into `/disk/basic`.

### SOUND

`SOUND hz, ms` — a tone, after the music already playing.

### STOP

`STOP` — stops the program as Esc does: `Break in 30`, and `CONT` goes
on.

### SYSTEM — Ready.

`SYSTEM` — leaves MyNOS BASIC: the window closes; on the whole screen
(`basic --full`), the graphical session ends too, if BASIC started it.

### SUB … END SUB

`SUB NAME[(p, …)]` … `END SUB` — a procedure, called as a statement:
`NAME values`. See chapter 7. Errors: `NAME takes 1 argument`, `No SUB
name`.

### WAIT

`WAIT s` — waits `s` seconds; Esc stops it.

### WHILE … END WHILE

`WHILE cond` … `END WHILE` — repeats while `cond` holds, asking before
each round. `WEND` is the same as `END WHILE`.
