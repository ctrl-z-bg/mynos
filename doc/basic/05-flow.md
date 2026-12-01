# 5. Deciding and repeating

## IF

`IF condition THEN statements` runs the statements only when the
condition holds; `ELSE` gives what to do otherwise. On one line:

```basic
x = 7
IF x > 5 THEN PRINT "big" ELSE PRINT "small"
IF x MOD 2 = 0 THEN PRINT "even" ELSE PRINT "odd"
```
```output
big
odd
```

A condition is a comparison (`=`, `<>`, `<`, `>`, `<=`, `>=`), and
conditions combine with `AND`, `OR` and `NOT`. Their answers are the
values `TRUE` and `FALSE`, which `PRINT` writes and variables keep. A
number counts as a condition too: zero is false, anything else true.

```basic
a = 3
PRINT a > 1 AND a < 5
ok = a = 3
PRINT ok
PRINT NOT ok
IF a THEN PRINT "not zero"
```
```output
TRUE
TRUE
FALSE
not zero
```

`AND` and `OR` stop as soon as they know: in `IF LEN(l) > 0 AND l[1] =
5`, an empty list is not looked into.

When there is more to do, end the line after `THEN`: the statements
that follow, up to `END IF`, are the block. `ELSEIF` asks again, `ELSE`
takes the rest:

```basic
FOR t = 5 TO 35 STEP 15
  IF t < 10 THEN
    PRINT t; " cold"
  ELSEIF t < 25 THEN
    PRINT t; " mild"
  ELSE
    PRINT t; " hot"
  END IF
NEXT
```
```output
5 cold
20 mild
35 hot
```

## FOR … NEXT

`FOR` counts: the variable starts at the first value, the statements
up to `NEXT` run, the variable grows by the `STEP` (1 if there is none),
and again, as long as it has not gone past the last value.

```basic
FOR i = 1 TO 5
  PRINT i;
NEXT
PRINT
FOR i = 10 TO 0 STEP -2.5
  PRINT i; " ";
NEXT
PRINT
PRINT i
```
```output
12345
10 7.5 5 2.5 0 
-2.5
```

After the loop the variable holds the first value past the end. A loop
whose start is already past its end does not run at all (the C64 ran
it once). Steps can be fractions, and stay exact: `FOR x = 0 TO 1 STEP
0.1` runs eleven times, not ten as on a machine that rounds.

## WHILE … END WHILE

`WHILE` repeats as long as its condition holds, looking at it before
each round:

```basic
n = 1
WHILE n < 100
  n = n * 2
END WHILE
PRINT n
```
```output
128
```

`EXIT FOR` and `EXIT WHILE` leave the loop they are in:

```basic
FOR i = 1 TO 100
  IF i * i > 50 THEN EXIT FOR
NEXT
PRINT i
```
```output
8
```

## GOTO and labels

`GOTO` jumps to a line: by its number, or by a label, a name and a
colon at the start of a line.

```basic
n = 3
again:
PRINT n; "...";
n = n - 1
IF n > 0 THEN GOTO again
PRINT "go!"
```
```output
3...2...1...go!
```

`IF c THEN 100` is the old way to write `IF c THEN GOTO 100`.

The machine checks every jump before the program starts: a jump into
the middle of a loop or of an `IF` block, from outside it, is an error
(where would the loop's end take you?), and so is a jump into or out of
a procedure (chapter 7). A jump out of a loop is allowed: it leaves the
loop.

```basic
GOTO middle
FOR i = 1 TO 3
middle:
  PRINT i
NEXT
```
```output
GOTO into a FOR block at line 1
```

## GOSUB and RETURN

`GOSUB` jumps to a line and remembers where it came from; `RETURN` goes
back there. It is the old way to reuse a piece of a program (chapter 7
has the new one):

```basic
x = 3 : GOSUB show
x = 5 : GOSUB show
END
show:
  PRINT "x is "; x
  RETURN
```
```output
x is 3
x is 5
```

`END` stops the program before it walks into the subroutine. At most
1000 `GOSUB`s can wait for their `RETURN`.

## ON … GOTO and ON … GOSUB

`ON n GOTO a, b, c` goes to the n-th of the targets (to `a` when n is
1); when n is none of them, the program goes on with the next
statement.

```basic
FOR day = 1 TO 3
  ON day GOSUB mon, tue, wed
NEXT
END
mon: PRINT "Monday" : RETURN
tue: PRINT "Tuesday" : RETURN
wed: PRINT "Wednesday" : RETURN
```
```output
Monday
Tuesday
Wednesday
```

## DATA and READ

`DATA` keeps values in the program; `READ` takes them, one after the
other; `RESTORE` starts again from the first (or from a line, `RESTORE
more`).

```basic
FOR i = 1 TO 3
  READ name$, year
  PRINT name$; " "; year
NEXT
DATA "ZX Spectrum", 1982
DATA "Commodore 64", 1982
DATA MSX, 1983
```
```output
ZX Spectrum 1982
Commodore 64 1982
MSX 1983
```

Texts in `DATA` may go without quotes, unless they have commas or
colons in them.
