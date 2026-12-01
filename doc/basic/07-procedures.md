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

## Procedures or GOSUB?

`GOSUB` shares every variable and has no parameters: fine for a few
lines, as in the old programs. A procedure keeps its variables to
itself, which is what lets a large program stay readable. Use whichever
you like; `GOTO` and `GOSUB` cannot jump into or out of a procedure.
