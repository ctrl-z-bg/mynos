# 7. Procedures

## SUB

A `SUB` is a piece of program with a name, written once and used where
you like. Its parameters are names that take the values you give it:

```basic
SUB LINE_OF(n, c$)
  PRINT STRING$(n, c$)
END SUB
LINE_OF 5, "*"
LINE_OF 3, "-"
```
```output
*****
---
```

You call a `SUB` by its name, its values after it, separated by commas.
The program walks over the `SUB` without running it: you may write it
anywhere, first or last. `EXIT SUB` leaves it early.

## FUNCTION

A `FUNCTION` gives back a value, with `RETURN`, and is used in an
expression, its values between brackets. One whose name ends in `$`
gives text.

```basic
FUNCTION AREA(w, h)
  RETURN w * h
END FUNCTION
FUNCTION SHOUT$(a$)
  RETURN UPPER$(a$) + "!"
END FUNCTION
PRINT AREA(3, 4) + AREA(1, 2)
PRINT SHOUT$("hello")
```
```output
14
HELLO!
```

A `FUNCTION` may call itself:

```basic
FUNCTION FACT(n)
  IF n <= 1 THEN RETURN 1
  RETURN n * FACT(n - 1)
END FUNCTION
PRINT FACT(25)
```
```output
15511210043330985984000000
```

Calls nest at most 10 000 deep: past that, `Too deep`.

## Each call has its own variables

The variables of a procedure, its parameters and what it gives values
to, are its own, and new at each call: they do not touch the program's,
even with the same names.

```basic
x = 1
SUB CHANGE_X
  x = 99
  PRINT "inside: "; x
END SUB
CHANGE_X
PRINT "outside: "; x
```
```output
inside: 99
outside: 1
```

To reach a variable of the main program, a procedure names it with
`GLOBAL`:

```basic
score = 0
SUB POINT_WON
  GLOBAL score
  score = score + 10
END SUB
POINT_WON : POINT_WON
PRINT score
```
```output
20
```

A procedure gets copies of what it is given, lists included: to give
something back, it is a `FUNCTION`, or it uses `GLOBAL`.

```basic
FUNCTION WITH_ZERO(l)
  APPEND l, 0
  RETURN l
END FUNCTION
a = [1, 2]
b = WITH_ZERO(a)
PRINT a; " "; b
```
```output
[1, 2] [1, 2, 0]
```

## Procedures at the same time: SPAWN

`SPAWN` starts a procedure as a **task**: it runs at the same time as
the program, which goes on at once. `SPAWN` gives the task's number.
A task has its own variables only, and it talks with the program with
messages: `SEND t, value` sends a copy of a value to task `t`,
`RECEIVE` waits for the next message and gives it. `PARENT` is the
task that started this one; the program is task 0.

```basic
SUB SQUARES(n)
  FOR i = 1 TO n
    SEND PARENT, i * i
  NEXT
  SEND PARENT, NULL
END SUB
t = SPAWN SQUARES(4)
x = RECEIVE
WHILE x <> NULL
  PRINT x
  x = RECEIVE
END WHILE
PRINT "task "; t; " is done"
```
```output
1
4
9
16
task 1 is done
```

On a machine with several cores the tasks really run together: four
tasks add up a thousand numbers, a quarter each, and the program adds
their four answers, in whatever order they come.

```basic
SUB PART(first, last)
  s = 0
  FOR i = first TO last : s = s + i : NEXT
  SEND PARENT, s
END SUB
FOR k = 0 TO 3
  t = SPAWN PART(k * 250 + 1, k * 250 + 250)
NEXT
total = 0
FOR k = 1 TO 4 : total = total + RECEIVE : NEXT
PRINT total
```
```output
500500
```

`RECEIVE(seconds)` waits at most that long, and gives `NULL` if nothing
came. Every task may `PRINT` and draw, on the one screen; only the
program reads the keys. When the program ends, its tasks end with it;
Esc stops all of them, and `CONT` goes on with all of them. At most 16
tasks run at once.

## Procedures or GOSUB?

`GOSUB` shares every variable and has no parameters: fine for a few
lines, as in the old programs. A procedure keeps its variables to
itself, which is what lets a large program stay readable. Use whichever
you like; `GOTO` and `GOSUB` cannot jump into or out of a procedure.
