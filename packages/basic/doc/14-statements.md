# 14. Statements and commands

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

### BREAK — Ready.

`BREAK line` — the program stops each time it comes to that line (a
number; its place, in a program without numbers; or a label), `Break in
50`, as at Esc. `BREAK` alone lists the lines; `BREAK OFF line` forgets
one, `BREAK OFF` all. They stay until `NEW` or `LOAD`, and are not
saved. Errors: `No line 99`, `No break point at 99`.

### CALL

`CALL service$, request$ [, arguments]` — calls a request of one of
MyNOS's services, and drops its answer (the function `CALL` gives it).
A request that changes something is asked first: `Allow the program to
call clipboard/set? (Y/N/A)`. Errors: `No service x`, `No request x/y`,
`Not allowed: x/y`, the service's own.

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

`CONT` — goes on with the program stopped by Esc, `STOP`, `BREAK` or
`STEP`, from where it was (an `INPUT` asks again; a long operation
broken off is done again). Errors: `Can't continue` if the program
ended, stopped on an error, or was changed (after an error, `STEP BACK`
can go back, and then `CONT` goes on).

### DATA

`DATA item, item, …` — values for `READ`: numbers, texts in quotes, or
texts without quotes (to the next comma). The program does not run
them; `READ` takes them in the order they are written.

### DESCRIBE

`DESCRIBE service$` — writes a service's requests: their arguments and
answers (in MyNOS's notation: `I` a number, `S` a text, `(a:I,b:S)` a
dictionary…), and `(reads)` for those that change nothing.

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

`DIR` — the programs in `/home/user/basic`. `DIR "http://10.0.9.10"` — the
programs another machine shares (`SHARE`): name, size, date,
description.

### EDIT — Ready.

`EDIT` — the whole page, to write and change a program (chapter 2).
Esc back to `Ready.`, F5 or Ctrl-R runs.

### END

`END` — ends the program (in a task, the task). Also `END IF`, `END WHILE`, `END SUB`,
`END FUNCTION`, which close blocks.

### EXIT

`EXIT FOR`, `EXIT WHILE` — leaves the innermost loop of that kind.
`EXIT SUB`, `EXIT FUNCTION` — leaves the procedure (a `FUNCTION` left so
gives no value: an error where its value is used).

### EXPLAIN — Ready.

`EXPLAIN [words$]` — asks the model why the last error happened, and
writes its answer; `words$` is added to the question. It counts as a
question of the session. Errors: `No error to explain`, `No language
model (llm.env)`.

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

### FRAME

`FRAME` — shows what was drawn since the last `FRAME`, all at once, and
waits for the machine's next frame (50 a second); until the next one,
what is drawn is not shown. `FRAME OFF` shows everything as it is drawn
again, as the program's end, an error, Esc, `INPUT` and `Ready.` do.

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

### HELP — Ready.

`HELP name` — writes what this reference says of a statement, a
command or a function (`HELP PLAY` gives both the statement and
`PLAY(n)`); `HELP` alone says how. The text is the manual's own, from
the package (`/usr/local/pkg/basic/manual`). Errors: `No help for NAME`.

### IF

`IF cond THEN statements [ELSE statements]` on one line;
`IF cond THEN target` jumps. With nothing after `THEN`, a block:
`IF cond THEN` … `[ELSEIF cond THEN …]` … `[ELSE …]` … `END IF` (or `ENDIF`).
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

### LIMIT

`LIMIT questions, tokens` — what the model may still cost in this
session: questions asked, tokens spent (100 and 200 000 at the start).

### LINE

`LINE x1, y1, x2, y2 [, c]` — a line between two dots.

### LIST — Ready.

`LIST`, `LIST 20`, `LIST 10-50`, `LIST -50`, `LIST 50-` — the program,
or a part of it.

### LISTING — Ready.

`LISTING what$` — asks the model for a program that does `what$`; it is
written into `/home/user/basic/listing1.bas` (`listing2`… if that is taken)
and shown, never run, and the program in the machine is not touched.

### LOAD — Ready.

`LOAD "name"` — reads a program from `/home/user/basic` (`.bas` is added
when the name has none; a name from `/` is a path). The variables stay.
`LOAD "http://…"` reads it from the network (the host asked first) and
lists it. Errors: `No file /home/user/basic/name.bas`.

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

### PALETTE

`PALETTE n, r, g, b` — colour `n` (0 to 255) becomes red `r`, green
`g`, blue `b` (0 to 255), at once on the whole screen. `PALETTE` alone,
and `RUN`, give the machine's colours back. Errors: `Out of domain in
PALETTE`.

### PLAY

`PLAY a$ [, b$ [, c$]]` — plays music in the MSX's language (chapter
9), in the background, on the sound chip's three voices: each string
its voice's, started together; `""` adds nothing to its voice. `S`, `M`
(envelopes), `X`, `Y` (noise) as well as the MSX's letters. Errors:
`Bad music: … at n`, `PLAY takes 1 to 3 arguments`.

### PRESET

`PRESET x, y` — the dot back to the background's colour.

### PRINT

`PRINT [item] [; item] [, item] …`, `? …` — writes. `;` adds nothing
between items, `,` goes to the next column of 8; a `;` or `,` at the
end keeps the cursor on the row. Numbers as chapter 3 says, texts as
they are, lists and dictionaries as in a program.

### PSET

`PSET x, y [, c]` — a dot.

### PUT SPRITE

`PUT SPRITE n, x, y, p [, colour]` — sprite `n` (0 to 31) shows pattern
`p` with its top left corner at `x, y`, its `#` in `colour` (15 without
one); off the screen, partly or wholly, is allowed. `PUT SPRITE n, OFF`
takes it away. The lower number is above. See chapter 8. Errors: `No
sprite 7 (SPRITE 7, ...)`, `Out of domain in PUT SPRITE`.

### RAISE

`RAISE message$` — an error of the program's own, with that message:
`TRY` catches it as the others.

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

### REPLAY — Ready.

`REPLAY` — runs the program again, as `RUN`, with each `ASK$` and
`HTTP$` answered from the last run's record, without asking. Errors:
`Not in the record: "…"` when the program asks something else.

### RESTORE

`RESTORE [target]` — the next `READ` takes the first `DATA` again, or
the first one from the line `target`.

### RETURN

`RETURN` — back after the last `GOSUB`; `RETURN value` — in a
`FUNCTION`, its value. Errors: `RETURN without GOSUB`.

### RUN — Ready.

`RUN` — runs the program from its start, from a clean state: no
variables, no `GOSUB` waiting, `DATA` from the start, `DIGITS 10`, the
screen cleared, no host or service allowed yet, a new record. `RUN
"name"` loads it first; `RUN "http://…"` lists it and asks before
running it.

### SAVE — Ready.

`SAVE "name"` — writes the program into `/home/user/basic`.

### SCREEN

`SCREEN n` — 1: 256×192 dots, 16 colours, 32×24 characters (the start);
2: 512×384, 256 colours, 64×48 characters. Clears the screen and takes
the sprites away; the program goes on. `RUN` and `NEW` keep it.

### SEND

`SEND t, value` — a copy of the value to task `t`'s mailbox (`PARENT`,
`0` the program, or a number `SPAWN` gave). At most 1000 messages wait
in a mailbox: past them `SEND` waits. To a task that has ended, the
message is dropped. To a `LINK`, the value goes to the other machine.
Errors: `No task 9`, `Link lost`.

### SERVICES

`SERVICES` — writes the services running in MyNOS, with their
protocols.

### SHARE — Ready.

`SHARE "name"` — publishes the program in memory on the network, as on
a BBS, after asking (`Share name on the network? Anyone who reaches
this machine can load it (Y/N)`): it is saved as
`/var/www/basic/name.bas`, which MyNOS's web server serves, with its
first `REM` as its description, and the machine says where:
`Shared as http://10.0.9.10/basic/name.bas`. `SHARE` alone lists what
this machine shares; `SHARE OFF "name"` takes one back. From another
machine, `DIR "http://10.0.9.10"` lists them, `LOAD
"http://10.0.9.10/basic/name.bas"` loads one. Errors: `Not shared`, `Not
shared: name`, `No program to share`.

### SOUND

`SOUND hz, ms` — a tone, after the music already playing.

### SPAWN

`t = SPAWN NAME(values)` — starts the `SUB` (or `FUNCTION`) `NAME` as a
task, which runs at the same time as the program, and gives its
number; `SPAWN NAME(values)` alone starts it too. The task gets copies
of the values; its variables, its `GLOBAL`s too, are its own. Tasks
talk with `SEND` and `RECEIVE`; only the program (task 0) reads the
keys. An error a task does not catch stops the program; the program's
end ends its tasks; Esc stops all of them, `CONT` goes on with all of
them. See chapter 7. Errors: `Too many tasks (16)`, `No SUB or FUNCTION
name`, `Only the program reads the keys`.

### SPRITE

`SPRITE p, rows` — pattern `p` (0 to 63) from a list of up to 16 texts
of up to 16 characters: `.` or a space clear, `#` the sprite's colour,
`0` to `9` and `A` to `F` the colours 0 to 15. Errors: `A sprite: up to
16 rows of up to 16 of . # 0-9 A-F`.

### STEP — Ready.

`STEP` — runs one statement of the stopped program, and stops before
the next, writing it: `In 40: PRINT x` (`At line 4: …` without
numbers). Into procedures too. `STEP n` runs n. With no program
stopped, `STEP` starts it (as `RUN`) and stops before its first
statement.

`STEP BACK` — undoes the last statement run: the variables, the loops
and the procedures being called, the `DATA` read, the screen, are as
they were before it; `STEP BACK n` undoes n. It works after the program
ended, or stopped on an error. The machine runs the program again from
its start to there, with what came from outside the first time (the
lines typed, the keys, the time, the answers of the model, the network
and the services); what has left the machine is not undone, and said:
`Not undone: the ASK$ of 10`. Errors: `No more steps back`, `No program
to go back in`, `Can't go back: the program was changed`, `Cannot go
back: the program went another way`, `Can't go back: the program
started a task` (the order the tasks' messages came in cannot be had
again).

### STOP

`STOP` — stops the program as Esc does: `Break in 30`, and `CONT` goes
on.

### SUB … END SUB

`SUB NAME[(p, …)]` … `END SUB` — a procedure, called as a statement:
`NAME values`. See chapter 7. Errors: `NAME takes 1 argument`, `No SUB
name`.

### SYSTEM — Ready.

`SYSTEM` — leaves MyNOS BASIC: the window closes; on the whole screen
(`basic --full`), the graphical session ends too, if BASIC started it.

### TRACE

`TRACE ON` — starts MyNOS's recorder. `TRACE OFF` — stops it, writes the
calls the program made (and those made for them, indented), and keeps
the recording in `/home/user/basic/trace.trc`. A program that ends with it
on stops it the same way. Errors: `The recorder is busy`.

### TRY … CATCH … END TRY

`TRY` … `CATCH` … `END TRY` — an error in the statements before `CATCH`
(or in what they call) goes on after `CATCH`, with `ERR$` and `ERL`
telling what and where. Esc is not caught. Errors: `TRY without CATCH`,
`TRY without END TRY`.

### WAIT

`WAIT s` — waits `s` seconds; Esc stops it. In a task, it sleeps
without looking at the keys.

### WHILE … END WHILE

`WHILE cond` … `END WHILE` — repeats while `cond` holds, asking before
each round. `WEND` is the same as `END WHILE`.
