# MyNOS BASIC: more of the language, as tests

The examples of `doc/decisions/basic.md` are the first tests; these
cover what it only lists. Run by `tests/basic/host.sh` (on the host) and
by the suite, as that document's.

## Lines at Ready.

```session
> 20 PRINT "world"
> 10 print "hello"
> LIST
10 PRINT "hello"
20 PRINT "world"
Ready.
> 15 PRINT ","
> 20
> LIST
10 PRINT "hello"
15 PRINT ","
Ready.
> RUN
hello
,
Ready.
> RENUM
Ready.
> LIST
10 PRINT "hello"
20 PRINT ","
Ready.
```

RENUM follows the jumps:

```session
> 5 GOTO 7
> 6 PRINT "no"
> 7 PRINT "yes"
> RENUM 100, 5
Ready.
> LIST
100 GOTO 110
105 PRINT "no"
110 PRINT "yes"
Ready.
> RUN
yes
Ready.
```

`CONT` after a change cannot go on; `NEW` forgets everything:

```session
> 10 i = 0
> 20 i = i + 1 : GOTO 20
> RUN
⟨Esc⟩
Break in 20
Ready.
> 30 PRINT i
> CONT
Can't continue
Ready.
> NEW
Ready.
> LIST
Ready.
> PRINT i
i has no value
Ready.
```

A line typed at `Ready.` is stopped by Esc, and nothing can go on:

```session
> FOR i = 1 TO 1E9 : NEXT
⟨Esc⟩
Break
Ready.
> CONT
Can't continue
Ready.
```

`SAVE` and `LOAD` (in a directory of the tests' own, here):

```session
> 10 PRINT "saved and loaded"
> SAVE "basic-test-1"
Ready.
> NEW
Ready.
> LOAD "basic-test-1"
Ready.
> RUN
saved and loaded
Ready.
> LOAD "no-such-program"
No file /tmp/no-such-program.bas
Ready.
```

## DATA, READ, RESTORE

```basic
READ a, b$, c
PRINT a + c; b$
RESTORE
READ x
PRINT x
RESTORE more
READ y$
PRINT y$
DATA 1, "two", 1/2
more:
DATA hello world
```
```output
1.5two
1
hello world
```

```basic
READ a
```
```output
Out of DATA at line 1
```

## ON GOTO, ON GOSUB

```basic
FOR i = 1 TO 3
  ON i GOSUB one, two, three
NEXT
END
one: PRINT "one" : RETURN
two: PRINT "two" : RETURN
three: PRINT "three" : RETURN
```
```output
one
two
three
```

## Blocks

```basic
FOR i = 1 TO 3
  FOR j = 1 TO 3
    IF j = 2 THEN EXIT FOR
    PRINT i; j
  NEXT j
NEXT i
x = 5
IF x < 3 THEN
  PRINT "small"
ELSEIF x < 10 THEN
  PRINT "medium"
ELSE
  PRINT "large"
END IF
IF x = 5 THEN PRINT "five" ELSE PRINT "not five"
FOR k = 10 TO 1 STEP -3 : PRINT k; " "; : NEXT : PRINT
```
```output
11
21
31
medium
five
10 7 4 1
```

```basic
GOTO inside
WHILE TRUE
inside:
END WHILE
```
```output
GOTO into a WHILE block at line 1
```

```basic
FOR i = 1 TO 3
PRINT i
```
```output
FOR without NEXT at line 2
```

```basic
GOTO 100
```
```output
No line 100 at line 1
```

## Text

```basic
a$ = "Hello, world"
PRINT LEFT$(a$, 5); "|"; RIGHT$(a$, 5); "|"; MID$(a$, 8)
PRINT UPPER$("città"); LOWER$(" ÀB")
PRINT ASC("A"); " "; CHR$(9731); " "; LEN(CHR$(9731))
PRINT INSTR(a$, "o"); INSTR(a$, "o", 6); INSTR(a$, "z")
PRINT STRING$(3, "ab")
PRINT STR$(1 / 3) + "!"
PRINT VAL(" 10/4 "); VAL("&HFF")
```
```output
Hello|world|world
CITTÀ àb
65 ☃ 1
590
ababab
0.3333333333…!
2.5255
```

## Lists and dictionaries

```basic
DIM m(2, 3)
m(2, 3) = 7
PRINT m
l = [3, 1, 2]
REMOVE l, 2
PRINT l + [9]
d = {"a": 1}
d["b"] = [1, {"c": 2}]
d.b[2].c = 3
PRINT d
REMOVE d, "a"
PRINT KEYS(d); LEN(d)
FOR EACH c$ IN "abc" : PRINT c$; : NEXT : PRINT
e = d
e.b[1] = 100
PRINT d.b[1]; " "; e.b[1]
PRINT [1, [2]] = [1, [2]]
```
```output
[[0, 0, 0], [0, 0, 7]]
[3, 2, 9]
{"a": 1, "b": [1, {"c": 3}]}
["b"]1
abc
1 100
TRUE
```

## Numbers

```basic
PRINT 2 ^ -2; " "; (-2) ^ 3; " "; -2 ^ 2
PRINT 0 ^ 0; " "; ABS(-3/4); " "; SGN(-0.5)
PRINT ROUND(1234.5, -2); " "; ROUND(APPROX(2.675), 2)
PRINT BITAND(12, 10); BITOR(12, 10); BITXOR(12, 10)
PRINT 1E3 / 8; " "; 1.5E-2
PRINT COS(0); SIN(0); EXP(0); LOG(1)
DIGITS 3
PRINT 2 / 3
PRINT FIX(7 / 2); FIX(-7 / 2)
```
```output
0.25 -8 -4
1 0.75 -1
1200 ~2.68
8146
125 0.015
1010
0.666…
3-3
```

## Procedures

```basic
FUNCTION FIB(n)
  IF n < 2 THEN RETURN n
  RETURN FIB(n - 1) + FIB(n - 2)
END FUNCTION
SUB COUNT(n)
  IF n = 0 THEN EXIT SUB
  PRINT n;
  COUNT n - 1
END SUB
PRINT FIB(20)
COUNT 5
PRINT
```
```output
6765
54321
```

```basic
FUNCTION F(x)
  y = x
END FUNCTION
PRINT F(1)
```
```output
F ended without RETURN at line 3
```

```basic
SUB S(a)
END SUB
S 1, 2
```
```output
S takes 1 argument at line 3
```

## The debugger

`STEP` with no program stopped starts it, and stops before its first
statement.

```session
> 10 PRINT "a"
> 20 PRINT "b"
> STEP
In 10: PRINT "a"
Ready.
> STEP
a
In 20: PRINT "b"
Ready.
> CONT
b
Ready.
```

`STEP` goes into a `FUNCTION`; `STEP BACK` goes back into it after it
has returned (the program is run again to there).

```session
> 10 FUNCTION SQ(n)
> 20   RETURN n * n
> 30 END FUNCTION
> 40 x = SQ(3) + 1
> 50 PRINT x
> STEP
In 40: x = SQ(3) + 1
Ready.
> STEP
In 20: RETURN n * n
Ready.
> STEP
In 50: PRINT x
Ready.
> PRINT x
10
Ready.
> STEP BACK
In 20: RETURN n * n
Ready.
> PRINT n
3
Ready.
> CONT
10
Ready.
```

Statements on one line are stepped one by one; `STEP n` runs n.

```session
> 10 a = 1 : b = 2 : c = 3
> 20 PRINT a + b + c
> STEP
In 10: a = 1
Ready.
> STEP 2
In 10: c = 3
Ready.
> PRINT b
2
Ready.
> STEP BACK
In 10: b = 2
Ready.
> PRINT a
1
Ready.
> STEP BACK
In 10: a = 1
Ready.
> PRINT a
a has no value
Ready.
> CONT
6
Ready.
```

Going back, `INPUT` takes the line typed the first time (and `RND`
gives the same numbers: the generator is set as the run found it, and
`RANDOMIZE`'s seed is in the journal). What was typed at a stop after
the statement gone back to is gone with it.

```session
> 10 RANDOMIZE
> 20 INPUT "Name"; n$
> 30 r = RND(1000000)
> 40 PRINT "Hello "; n$
> 50 PRINT "end"
> BREAK 50
Ready.
> RUN
Name? ⟨type Ada⟩
Hello Ada
Break in 50
Ready.
> keep = r
Ready.
> STEP BACK
In 40: PRINT "Hello "; n$
Ready.
> PRINT n$; " "; r > 0
Ada TRUE
Ready.
> PRINT keep
keep has no value
Ready.
```

What a stop at `Ready.` changed is changed again when going back over
it.

```session
> 10 x = 1
> 20 x = x + 1
> 30 x = x + 1
> 40 PRINT x
> BREAK 20
Ready.
> RUN
Break in 20
Ready.
> x = 100
Ready.
> CONT
102
Ready.
> STEP BACK
In 40: PRINT x
Ready.
> PRINT x
102
Ready.
```

`ASK$` gone back over is said, not undone; going forward, the same
question has the same answer, and is not asked again.

```session
> 10 a$ = ASK$("Hello")
> 20 PRINT a$
> 30 PRINT "end"
> BREAK 30
Ready.
> RUN
echo: Hello
Break in 30
Ready.
> STEP BACK 2
Not undone: the ASK$ of 10
In 10: a$ = ASK$("Hello")
Ready.
> CONT
echo: Hello
Break in 30
Ready.
```

After an error: `CONT` cannot, `STEP BACK` can, and the program then goes
on as after a `Break`.

```session
> 10 d = 0
> 20 PRINT 10 / d
> 30 PRINT "after"
> RUN
Division by zero in 20
Ready.
> CONT
Can't continue
Ready.
> STEP BACK
In 10: d = 0
Ready.
> STEP
In 20: PRINT 10 / d
Ready.
> d = 5
Ready.
> CONT
2
after
Ready.
```

`BREAK` lists, `BREAK OFF` removes; a line that is not there is said.

```session
> 10 PRINT 1
> 20 PRINT 2
> BREAK 20
Ready.
> BREAK 10
Ready.
> BREAK
Break points: 20, 10
Ready.
> BREAK OFF 20
Ready.
> BREAK 99
No line 99
Ready.
> BREAK OFF
Ready.
> BREAK
No break points
Ready.
```

Nothing to go back in, and not before the start.

```session
> NEW
Ready.
> STEP BACK
No program to go back in
Ready.
> 10 PRINT 1
> STEP
In 10: PRINT 1
Ready.
> STEP BACK
No more steps back
Ready.
```

A changed program cannot be gone back in.

```session
> 10 PRINT 1
> 20 PRINT 2
> BREAK 20
Ready.
> RUN
1
Break in 20
Ready.
> 30 PRINT 3
> STEP BACK
Can't go back: the program was changed
Ready.
```

At a stop inside a procedure, a line typed sees its locals; a name that
is not one of them is the program's. Going back over the stop does the
lines again, in the procedure.

```session
> 10 SUB COUNT(n)
> 20   t = n * 2
> 30   PRINT t
> 40 END SUB
> 50 COUNT 4
> 60 PRINT "done"
> BREAK 30
Ready.
> RUN
Break in 30
Ready.
> PRINT n; " "; t
4 8
Ready.
> t = 100
Ready.
> g = 7
Ready.
> CONT
100
done
Ready.
> PRINT g
7
Ready.
> STEP BACK 2
In 30: PRINT t
Ready.
> PRINT t; " "; g
100 7
Ready.
```

## Tasks

A task's variables are its own, its `GLOBAL`s too; `TASK` is its
number, `PARENT` the one that started it.

```basic
SUB WHO
  GLOBAL g$
  g$ = "the task's"
  SEND PARENT, {"me": TASK, "parent": PARENT, "g": g$}
END SUB
g$ = "the program's"
t = SPAWN WHO()
m = RECEIVE
PRINT m.me = t
PRINT m.parent
PRINT m.g
PRINT g$
```
```output
TRUE
0
the task's
the program's
```

`RECEIVE(seconds)` gives `NULL` when nothing came; a program may send to
itself.

```basic
PRINT RECEIVE(0)
PRINT RECEIVE(0.05)
SEND TASK, "to myself"
PRINT RECEIVE(0)
```
```output
NULL
NULL
to myself
```

The messages of one sender come in the order sent; past 1000 waiting,
`SEND` waits. A `FUNCTION` may be a task (its value is dropped).

```basic
FUNCTION COUNT(n)
  FOR i = 1 TO n : SEND PARENT, i : NEXT
  RETURN 0
END FUNCTION
t = SPAWN COUNT(1500)
s = 0
ok = TRUE
FOR k = 1 TO 1500
  x = RECEIVE
  IF x <> k THEN ok = FALSE
  s = s + x
NEXT
PRINT ok, s
```
```output
TRUE    1125750
```

A task catches its own errors with `TRY`, starts tasks of its own, and
ends with `END`:

```basic
SUB INNER
  SEND 0, "from the inner task"
END SUB
SUB OUTER
  TRY
    RAISE "oops"
  CATCH
    SEND PARENT, "caught " + ERR$
  END TRY
  t = SPAWN INNER()
  END
  SEND PARENT, "never"
END SUB
t = SPAWN OUTER()
PRINT RECEIVE
PRINT RECEIVE
PRINT RECEIVE(0.1)
```
```output
caught oops
from the inner task
NULL
```

An error a task does not catch stops the program, with the task's
number:

```basic
SUB BAD(l)
  PRINT l[5]
END SUB
t = SPAWN BAD([1, 2])
x = RECEIVE
```
```output
Index 5 out of 1 to 2 at line 2 (task 1)
```

The keys are the program's:

```basic
SUB READKEY
  k$ = INKEY$
END SUB
t = SPAWN READKEY()
x = RECEIVE
```
```output
Only the program reads the keys at line 2 (task 1)
```

At most 16 tasks at once; a message to a task that never was is an
error:

```basic
SUB IDLE
  x = RECEIVE
END SUB
FOR i = 1 TO 17
  t = SPAWN IDLE()
NEXT
```
```output
Too many tasks (16) at line 5
```

```basic
SEND 9, "hello"
```
```output
No task 9 at line 1
```

The program's end is its tasks' end:

```basic
SUB SPIN
  WHILE TRUE
  END WHILE
END SUB
t = SPAWN SPIN()
PRINT "done"
```
```output
done
```

Esc stops all of them, `CONT` goes on with all of them; `BREAK` on a
task's line stops the program there; `STEP BACK` does not go back over
a run that started a task.

```session
> 10 SUB SPIN
> 20   WHILE TRUE
> 30   END WHILE
> 40 END SUB
> 50 t = SPAWN SPIN()
> 60 x = RECEIVE
> RUN
⟨Esc⟩
Break in 60
Ready.
> CONT
⟨Esc⟩
Break in 60
Ready.
```

```session
> 10 SUB WORK
> 20   SEND PARENT, 42
> 30 END SUB
> 40 t = SPAWN WORK()
> 50 PRINT RECEIVE
> BREAK 20
Ready.
> RUN
Break in 20 (task 1)
Ready.
> CONT
42
Ready.
> STEP BACK
Can't go back: the program started a task
Ready.
```

## LINK

Two machines, here two tasks of one program, through the tests' own
network (the machine waiting is 127.0.0.1). The first `LINK` finds no
one waiting; the task tries again until the program waits. Numbers go
as they are: a fraction stays a fraction.

```basic
SUB FRIEND
  c = -1
  WHILE c < 0
    TRY
      c = LINK("127.0.0.1")
    CATCH
      WAIT 0.01
    END TRY
  END WHILE
  x = RECEIVE
  SEND c, {"twice": x * 2, "back": x, "approx": APPROX(1/10)}
END SUB
TRY
  c = LINK("127.0.0.1")
CATCH
  PRINT ERR$
END TRY
t = SPAWN FRIEND()
other = LINK
SEND other, 10/3
m = RECEIVE
PRINT FRAC$(m.twice); " "; m.back = 10/3; " "; m.approx = APPROX(1/10)
TRY
  x = RECEIVE
CATCH
  PRINT ERR$
END TRY
TRY
  SEND other, 1
CATCH
  PRINT ERR$
END TRY
```
```output
Allow the program to link with 127.0.0.1? (Y/N/A) ⟨type Y⟩
Cannot link with 127.0.0.1
Allow another machine to link with this one? (Y/N) ⟨type Y⟩
Waiting for a link on 127.0.0.1 (Esc stops)
Linked with 127.0.0.1
20/3 TRUE TRUE
Link lost
Link lost
```

Esc stops the wait; N refuses it.

```session
> 10 other = LINK
> 20 PRINT "linked"
> RUN
Allow another machine to link with this one? (Y/N) ⟨type Y⟩
Waiting for a link on 127.0.0.1 (Esc stops)
⟨Esc⟩
Break in 10
Ready.
```

```basic
other = LINK
```
```output
Allow another machine to link with this one? (Y/N) ⟨type N⟩
Not allowed: a link at line 1
```

## SHARE

`SHARE` publishes the program in memory, as on a BBS; another machine
lists what this one shares with `DIR "http://…"`, and loads it (here,
the tests' `example.test` is this machine).

```session
> 10 REM A greeting, in one line
> 20 PRINT "hello"
> SHARE "hello"
Share hello on the network? Anyone who reaches this machine can load it (Y/N) ⟨type Y⟩
Shared as http://example.test/basic/hello.bas
Ready.
> SHARE
hello       1 KB  2026-12-02  A greeting, in one line
Ready.
> DIR "http://example.test"
Allow the program to reach example.test? (Y/N/A) ⟨type Y⟩
hello       1 KB  2026-12-02  A greeting, in one line
Ready.
> NEW
Ready.
> LOAD "http://example.test/basic/hello.bas"
Allow the program to reach example.test? (Y/N/A) ⟨type Y⟩
10 REM A greeting, in one line
20 PRINT "hello"
Ready.
> SHARE OFF "hello"
Ready.
> SHARE
No programs shared
Ready.
> SHARE OFF "hello"
Not shared: hello
Ready.
> SHARE "hello"
Share hello on the network? Anyone who reaches this machine can load it (Y/N) ⟨type N⟩
Not shared
Ready.
```

## Sound: three voices, envelopes, noise

The music is checked wherever the program runs (here there is no sound:
`PLAY(n)` is `FALSE`).

```basic
PLAY "T150 O5 L8 E E R E R C E R G4", "T150 O3 L8 C C R C R C C R G4", "S8 M500 C1"
PLAY "", "X1 Y10 C", ""
PRINT PLAY(0), PLAY(3)
FOR k = 1 TO 6
  READ m$
  TRY
    PLAY m$
  CATCH
    PRINT ERR$
  END TRY
NEXT
TRY
  PLAY "C", "D", "E", "F"
CATCH
  PRINT ERR$
END TRY
TRY
  PRINT PLAY(4)
CATCH
  PRINT ERR$
END TRY
DATA "S16 C", "M0 C", "X3 C", "Y32 C", "N97", "O9"
```
```output
FALSE   FALSE
Bad music: a shape from 0 to 15 at 4
Bad music: a period from 1 to 65535 at 3
Bad music: X from 0 to 2 at 3
Bad music: a noise from 0 to 31 at 4
Bad music: N and a number from 0 to 96 at 4
Bad music: an octave from 1 to 8 at 3
PLAY takes 1 to 3 arguments
Out of domain in PLAY
```

## The screen: SCREEN 2, PALETTE, sprites

`SCREEN 2` has 256 colours and 64×48 characters; `SCREEN 1`, 16 and
32×24.

```basic
SCREEN 2
COLOR 200
LOCATE 64, 48
PSET 511, 383, 255
PRINT POINT(511, 383); POINT(512, 0)
SCREEN 1
PRINT POINT(511, 383); XSIZE; YSIZE
TRY
  COLOR 200
CATCH
  PRINT ERR$
END TRY
TRY
  LOCATE 64, 48
CATCH
  PRINT ERR$
END TRY
PALETTE 5, 255, 128, 0
PALETTE
TRY
  PALETTE 256, 0, 0, 0
CATCH
  PRINT ERR$
END TRY
TRY
  SCREEN 3
CATCH
  PRINT ERR$
END TRY
```
```output
255-1
-1256192
Out of domain in COLOR
Out of domain in LOCATE
Out of domain in PALETTE
Out of domain in SCREEN
```

`POINT` sees the picture under the sprites; `CLS` leaves the sprites,
`SCREEN` takes them away; a pattern of several colours.

```basic
PSET 10, 10, 4
SPRITE 1, ["12", "#3"]
PUT SPRITE 0, 10, 10, 1, 7
PUT SPRITE 5, 11, 11, 1
PRINT POINT(10, 10); HIT(0); HIT(5)
CLS
PRINT HIT(0)
PUT SPRITE 5, OFF
PRINT HIT(0)
PUT SPRITE 5, 11, 11, 1
SCREEN 1
PRINT HIT(0); HIT(5)
TRY
  PUT SPRITE 0, 0, 0, 7
CATCH
  PRINT ERR$
END TRY
TRY
  SPRITE 2, ["#x"]
CATCH
  PRINT ERR$
END TRY
TRY
  PUT SPRITE 32, 0, 0, 1
CATCH
  PRINT ERR$
END TRY
```
```output
4[5][0]
[5]
[]
[][]
No sprite 7 (SPRITE 7, ...)
A sprite: up to 16 rows of up to 16 of . # 0-9 A-F
Out of domain in PUT SPRITE
```

`FRAME` and `FRAME OFF` are the window's: here they do nothing.

```basic
FRAME
FRAME OFF
PRINT "ok"
```
```output
ok
```

## STICK and STRIG: the keys held down

The eight directions (up and left, then right too: left and right cancel,
up is left; then up let go: nothing), the joysticks'
ports empty, the domain, and only the program reads them.

```basic
FOR t = 1 TO 10
  PRINT STICK(0);
NEXT
PRINT
PRINT STICK(1); STICK(2); STRIG(1); STRIG(4)
TRY
  PRINT STICK(3)
CATCH
  PRINT ERR$
END TRY
TRY
  PRINT STRIG(5)
CATCH
  PRINT ERR$
END TRY
SUB PEEK
  s = STICK(0)
END SUB
t = SPAWN PEEK()
x = RECEIVE
```
```output
⟨hold up⟩⟨hold right⟩⟨release up⟩⟨hold down⟩⟨release right⟩⟨hold left⟩⟨release down⟩⟨hold up⟩⟨hold right⟩⟨release up⟩1234567810
00FALSEFALSE
Out of domain in STICK
Out of domain in STRIG
Only the program reads the keys at line 17 (task 1)
```

