# Decision: MyNOS BASIC, the language

- **Issue:** mynos-pa14 (epic), this document is phase 1, mynos-pa14.1
- **Date:** 2026-12-01
- **Status:** accepted by the owner (2026-12-01), with its five open
  points decided as proposed (the end of this document). Next: the
  machine, mynos-pa14.2, done and its choices ("The machine") confirmed
  by the owner the same day; its look (palette, font, first screen) chosen
  by the owner too, "The look" below. The choices the owner took on 2026-12-01 (the "Decided"
  section of the Claude Docs document "Un home computer del 2026 in
  MyNOS: quale strada", copied in `tmp/mynos-basic.md` of the main
  checkout) are taken as given; this document fixes what they leave
  open, with examples that are tests.

## The idea

A BASIC made only for MyNOS: it looks and feels like the home computers
(MSX, C64, Spectrum: `Ready.`, a border, our 8×8 font, the C64's screen
editor, line numbers if you want them), without their limits, and with
what MyNOS has: the language models, the network, the typed services,
the recorder. For retro fans and computer science fans.

```
MyNOS BASIC
Ready.
PRINT 2^100
1267650600228229401496703205376
Ready.
PRINT 0.1 + 0.2 = 0.3
TRUE
Ready.
```

This document fixes the language's meaning where a choice was needed:
numbers, comparisons, indices, lists and dictionaries, where variables
are seen, `GOTO`/`GOSUB` and the blocks, Esc, and how `ASK$` waits. The
machine around it (screen, editor, graphics, sound) is phase 2
(mynos-pa14.2), the things of 2026 phase 3 (mynos-pa14.3); they appear
here only where the language depends on them.

## Names

Decided by the owner (2026-12-01): the package `basic`, the command
`basic`, programs in `.bas` files.

- `basic` opens the machine in a window (`Ready.`); `basic FILE.bas`
  loads a program and runs it; `basic -e 'PRINT 2^100'` runs a line and
  prints on standard output (for the tests and for `sh`).
- Programs are UTF-8 text, as typed and as `LIST` shows them, not tokens
  as on the C64: they can be read, compared, fetched with
  `LOAD "http://…"`, written by `LISTING`.
- Nothing else in MyNOS is called `basic`; the long name, MyNOS BASIC, is
  the window's title and the first line on the screen.

## How the examples are tests

Every example in this document is run by the tests (phase 2 extracts
them: `tests/basic/`, in a lane of `tools/run-tests.sh`).

- A ```` ```basic ```` block followed by an ```` ```output ```` block: the
  program is run as `RUN` would run it, and what it prints must be the
  output block, line by line. When the program stops on an error, the
  error is the last line. The `Ready.` that follows is not written.
- In an output block, `⟨Esc⟩`: the test presses Esc once what comes
  before it has appeared; `⟨type Ada⟩`: the test types `Ada` and Enter
  (`Ada` then shows on the screen in its place).
- A ```` ```session ```` block is a dialogue at `Ready.`: the lines the
  user types start with `> ` (on the real screen there is no `>`);
  everything else is what the machine writes, `Ready.` included.
- Examples that need a language model run with the fake provider of the
  network tests (`tools/net-peer.py llm`), which answers `echo: ` and the
  question.

## Lines, numbers and labels

A program is a text, one line after another. A line may start with a
number; the numbers, when there are, increase down the program.

- At `Ready.`, a line that starts with a number goes into the program:
  it replaces the line with that number, or it is put before the first
  line with a larger number; a number alone deletes its line. A line
  without a number runs at once (the immediate mode). This is the C64's
  screen editor: move the cursor onto a line on the screen, change it,
  press Enter.
- A program without numbers is written with `EDIT` (an editor of the
  whole page, phase 2), or loaded. `RENUM` numbers every line.
- A label is a name and a colon at the start of a line: `again:`, and
  statements may follow it on the line. `GOTO` and `GOSUB` go to a line
  number or to a label. A label cannot have the name of a `SUB`: so
  `TICK : TICK` calls `TICK` twice.
- An error names the line: `in 30` when it has a number, as the old
  machines did; `at line 3` when it has none, counting from the first
  line of the text, as `EDIT` shows it. An error in a line typed at
  `Ready.` names no line.
- Several statements on a line are separated by `:`. `REM` and `'` start
  a comment. `LET` may be written, and is not needed.
- Keywords and names do not depend on case: `print`, `Print` and `PRINT`
  are the same; `LIST` writes keywords in capitals. Names are as long as
  you like, and every letter counts (the C64 kept two). A keyword inside
  a name is not a keyword: `FORT` and `TOTAL` are names.

```basic
10 PRINT "A"
20 GOTO 40
30 PRINT "B"
40 PRINT "C"
```
```output
A
C
```

```basic
n = 3
again:
PRINT n
n = n - 1
IF n > 0 THEN GOTO again
```
```output
3
2
1
```

## Numbers

There is one kind of number, exact as long as it can be: integers
without limit and fractions, as in `packages/calc`, on Num.

### Exact

`+ - * /`, `^` with an integer exponent, `\` (integer division) and `MOD`
are exact. A number written with a point is exact: `0.1` is one tenth.
`1E3`, `1.5E-2`, `&HFF` and `&B1010` are exact too.

```basic
PRINT 2^100
PRINT 0.1 + 0.2
PRINT 0.1 + 0.2 = 0.3
PRINT 1 / 8
PRINT 30 * 1E-1
PRINT &HFF + &B1010
```
```output
1267650600228229401496703205376
0.3
TRUE
0.125
3
265
```

### How numbers are printed

`PRINT` and `STR$` write a number in decimals:

- an integer, in full;
- a fraction whose decimals end within 10 places, exactly;
- any other fraction with its first 10 decimals, **cut, not rounded**,
  followed by `…`: what is shown is the beginning of the true expansion,
  and `…` says that the number goes on (the number itself stays exact);
- an approximate number (below) with `~` before it, and 15 significant
  digits.

`DIGITS n` changes the 10 (from 0 to 1000). `FRAC$(x)` writes an exact
number as a fraction.

```basic
PRINT 10 / 3
PRINT -2 / 3
PRINT FRAC$(10 / 3)
PRINT 1 / 1024
PRINT 1 / 2048
DIGITS 30
PRINT 1 / 7
```
```output
3.3333333333…
-0.6666666666…
10/3
0.0009765625
0.0004882812…
0.142857142857142857142857142857…
```

A fraction stays a fraction: thirds come back whole.

```basic
x = 1 / 3
PRINT x + x + x
PRINT x * 3 = 1
```
```output
1
TRUE
```

### Approximate, marked `~`

Only what cannot be exact gives an approximation (a floating-point
number, a "double"): `SQR` of a number that is not a square, `SIN`,
`COS`, `TAN`, `ATN`, `LOG`, `EXP`, `PI`, `^` with an exponent that is not
an integer, `RND` without arguments. An operation with an approximate
number gives an approximate number. `APPROX(x)` turns an exact number
into an approximate one (fast, for long computations where fractions
grow); `EXACT(x)` turns an approximate number into the fraction it
really is.

```basic
PRINT SQR(2)
PRINT SQR(16 / 9)
PRINT 2 ^ 0.5
PRINT PI
PRINT APPROX(10 / 3)
PRINT APPROX(3)
PRINT FRAC$(EXACT(APPROX(0.1)))
```
```output
~1.4142135623731
1.3333333333…
~1.4142135623731
~3.14159265358979
~3.33333333333333
~3
3602879701896397/36028797018963968
```

`SQR(16 / 9)` is exact: 16/9 is the square of 4/3.

### Comparisons, `=` and `CLOSE`

`=`, `<>`, `<`, `>`, `<=`, `>=` compare the exact values, without any
tolerance. An approximate number is compared by the fraction it really
is (`EXACT`): `APPROX(0.5)` is one half, `APPROX(0.1)` is not one tenth.
For approximate computations there is `CLOSE(a, b, tol)`: `TRUE` when a
and b differ by at most tol.

```basic
PRINT SQR(2) ^ 2
PRINT SQR(2) ^ 2 = 2
PRINT CLOSE(SQR(2) ^ 2, 2, 1E-12)
PRINT APPROX(0.5) = 0.5
PRINT APPROX(0.1) = 0.1
```
```output
~2
FALSE
TRUE
TRUE
FALSE
```

Exactness changes loops too: the loop below runs 4 times here, 3 times
on a BASIC of floating-point numbers (0.1 + 0.1 + 0.1 goes past 0.3).

```basic
n = 0
FOR x = 0 TO 0.3 STEP 0.1
  n = n + 1
NEXT
PRINT n
n = 0
FOR x = 0 TO APPROX(0.3) STEP APPROX(0.1)
  n = n + 1
NEXT
PRINT n
```
```output
4
3
```

### Integers from fractions

`INT(x)` is the largest integer not above x, as on every BASIC;
`FIX(x)` drops the decimals; `ROUND(x)` goes to the nearest integer,
halves away from zero; `ROUND(x, n)` keeps n decimals. They give exact
integers even from approximate numbers (`ROUND(x, n)` keeps x's kind).
`a \ b` is `INT(a / b)` and `a MOD b` is `a - b * INT(a / b)`: the
remainder has the sign of b.

```basic
PRINT INT(-2.5)
PRINT FIX(-2.5)
PRINT ROUND(2.5)
PRINT ROUND(-2.5)
PRINT ROUND(2 / 3, 2)
PRINT INT(SQR(2) * 1000)
PRINT -7 \ 2
PRINT -7 MOD 2
PRINT 7 / 2 MOD 1
```
```output
-3
-2
3
-3
0.67
1414
-4
1
0.5
```

### Errors and limits

Dividing by zero, and a result outside a function's domain, are errors,
exact or not: there is no infinity and no NaN.

```basic
PRINT 1 / 0
```
```output
Division by zero at line 1
```

```basic
PRINT APPROX(1) / 0
```
```output
Division by zero at line 1
```

```basic
PRINT SQR(-1)
```
```output
Out of domain in SQR at line 1
```

```basic
PRINT LOG(0)
```
```output
Out of domain in LOG at line 1
```

```basic
PRINT EXP(1000)
```
```output
Overflow in EXP at line 1
```

A number's numerator and denominator have at most 10 000 digits each, by
default: the quota keeps each operation short, so that Esc is felt at
once, and stops fractions that grow without end. The error says what to
do. Measured in phase 2 on i386 (`tests/basic/measure.bas`, in QEMU):
the longest operations at the quota, writing the 10 000 digits of a
number and a step of `x = x * x + 1 / 3` near it, take 55 and 44 ms
emulated, 12 and 4 ms with KVM, within the tenth of a second Esc
promises. On the Pi 400 it is still to be measured (`basic -p
/disk/pkg/basic/tests/measure.bas`).

```basic
PRINT 2 ^ 100000
```
```output
Number too large (use APPROX) at line 1
```

```basic
x = 1
FOR i = 1 TO 100
  x = x * x + 1 / 3
NEXT
```
```output
Number too large (use APPROX) at line 3
```

The interpreter reaches numbers only through one module, with the
operations above, its quota and a check of Esc in its long loops (`^`,
`FRAC$` and printing, the functions that iterate): Num is behind it
today, and can be replaced without touching the rest.

## Text

Strings keep the `$`: a name that ends in `$` holds text, and only text.
Text has no length limit and is Unicode (UTF-8): `LEN`, `MID$`, `LEFT$`,
`RIGHT$` and `INSTR` count characters (Unicode code points), not bytes.
There is no conversion between text and numbers unless you ask for it:
`STR$(x)` and `VAL(a$)`. `+` joins two texts. A quote inside a text is
written twice.

```basic
a$ = "città"
PRINT LEN(a$)
PRINT MID$(a$, 5, 1)
PRINT "He said ""hi"""
PRINT "n = " + STR$(10 / 4)
PRINT VAL("0.1") + VAL("0.2")
```
```output
5
à
He said "hi"
n = 2.5
0.3
```

```basic
PRINT "Ada" + 1
```
```output
Type mismatch at line 1
```

```basic
n$ = 5
```
```output
Type mismatch at line 1
```

```basic
PRINT VAL("five")
```
```output
Not a number: "five" at line 1
```

Text is compared character by character, by Unicode code point: capitals
come before small letters. `UPPER$` and `LOWER$` change case.

```basic
PRINT "apple" < "banana"
PRINT "Zebra" < "apple"
PRINT LOWER$("Zebra") < "apple"
```
```output
TRUE
TRUE
FALSE
```

`PRINT a; b` writes a and b one after the other, without spaces (the old
machines put a space before positive numbers: not here); `,` moves to
the next column of 8; a final `;` keeps the cursor on the line.

```basic
x = 5
PRINT "x = "; x
PRINT "a";
PRINT "b"
```
```output
x = 5
ab
```

## Truth

`TRUE` and `FALSE` are values of their own: comparisons give them, and
`PRINT` writes them. They are not numbers (on the old machines true was
-1). `AND`, `OR` and `NOT` work on them, and stop as soon as the answer
is known: `OR` does not look at its right side when the left is true.
In a condition (`IF`, `WHILE`, and `AND`, `OR`, `NOT`) a number counts
too: zero is false, any other number true. Text, lists and
dictionaries are not conditions. Bits are worked with functions:
`BITAND`, `BITOR`, `BITXOR`.

```basic
PRINT 3 > 2
x = 7
IF x THEN PRINT "not zero"
PRINT NOT 0
l = []
IF LEN(l) > 0 AND l[1] = 5 THEN PRINT "five"
PRINT "done"
```
```output
TRUE
not zero
TRUE
done
```

```basic
PRINT TRUE + 1
```
```output
Type mismatch at line 1
```

## Indices: from one, everywhere

The first character of a text is the 1st, the first element of a list
is the 1st, `DIM A(10)` has the elements from 1 to 10, `INSTR` answers 1
when the text starts with what it looks for (and 0 when it is not
there). A text position on the screen is a column from 1 to 32 and a row
from 1 to 24.

```basic
a$ = "MyNOS"
PRINT MID$(a$, 1, 1)
PRINT LEFT$(a$, 2)
PRINT INSTR(a$, "NOS")
DIM a(10)
PRINT LEN(a)
a(10) = 7
PRINT a(10)
```
```output
M
My
3
10
7
```

```basic
DIM a(10)
a(11) = 1
```
```output
Index 11 out of 1 to 10 at line 2
```

```basic
l = [5, 6]
PRINT l[0]
```
```output
Index 0 out of 1 to 2 at line 2
```

Graphics coordinates and colours are not indices, and count from 0 as
on every home computer: x from 0 to 255, y from 0 to 191, colours from
0 to 15 (decided by the owner, 2026-12-01).

## Lists and dictionaries

Both, because the network and the language models answer with data in
structures.

- A list: `[1, 2, "three"]`, `l[i]` (or `l(i)`, the old spelling), from
  1 to `LEN(l)`. `APPEND l, x` adds at the end, `REMOVE l, i` takes the
  i-th out. `a + b` joins two lists. `DIM A(10)` makes a list of ten
  zeros, `DIM A$(10)` of ten empty texts, `DIM A(3, 4)` a list of three
  lists of four (`A(2, 3)` is `A[2][3]`).
- A dictionary: `{"title": "Elite", "year": 1984}`, keys are texts and
  keep their order. `d["title"]` and `d.title` are the same (after the
  point, the key exactly as written: keys depend on case). Assigning a
  key that is not there adds it. `HAS(d, k$)`, `KEYS(d)`, `REMOVE d, k$`.
- `FOR EACH x IN l … NEXT` goes through a list (through `KEYS(d)` for a
  dictionary).
- `PRINT` writes them as in the program, texts in quotes.

```basic
l = [10, 20, 30]
APPEND l, 40
PRINT l
PRINT LEN(l)
PRINT l[2] + l(3)
d = {"title": "Elite", "year": 1984}
PRINT d.title
d.price = 15
PRINT d
PRINT HAS(d, "author")
FOR EACH k$ IN KEYS(d)
  PRINT k$
NEXT
```
```output
[10, 20, 30, 40]
4
50
Elite
{"title": "Elite", "year": 1984, "price": 15}
FALSE
title
year
price
```

```basic
d = {"title": "Elite"}
PRINT d.author
```
```output
No key "author" at line 2
```

**Lists and dictionaries are values**, like numbers and texts: an
assignment copies, and a procedure gets a copy of what it is given
(the implementation shares them until one changes: no cost when nothing
changes). A procedure gives data back with `FUNCTION` or reaches the
program's variables with `GLOBAL`. No two names see the same list: there
are no surprises, and a later `SPAWN` (mynos-pa14.4) can pass data
around without sharing memory.

```basic
a = [1, 2, 3]
b = a
APPEND b, 4
PRINT a
PRINT b
```
```output
[1, 2, 3]
[1, 2, 3, 4]
```

A name without `$` holds anything but text: a number, `TRUE` or `FALSE`,
a list, a dictionary (whose elements may be texts). Text from a
structure goes into a `$` name.

```basic
d = {"title": "Elite"}
t$ = d.title
PRINT t$
t = d.title
```
```output
Elite
Type mismatch at line 4
```

`JSON(a$)` reads JSON, `JSON$(x)` writes it. Numbers stay exact both
ways: `0.1` in JSON is one tenth (today `Json` in `mynos-lib` reads
numbers as floats; it is adapted in phase 3). A fraction that has no
exact decimal, such as 1/3, cannot be written: `JSON$` asks for
`ROUND`.

```basic
j = JSON("{""n"": 0.1, ""items"": [1, 2]}")
PRINT j.n + 0.2 = 0.3
PRINT j.items[2]
PRINT JSON$({"a": [1, 0.5, TRUE]})
PRINT JSON$(1 / 3)
```
```output
TRUE
2
{"a":[1,0.5,true]}
1/3 has no exact decimal (use ROUND) at line 5
```

## Variables

A variable is born the first time it is assigned. Reading one that was
never assigned is an error, not zero: a typo is found, not silently
taken for 0.

```basic
total = 10
PRINT totl
```
```output
totl has no value at line 2
```

`DIM` gives its elements a value (0, or the empty text), as it always
did.

## Procedures and where variables are seen

`SUB` and `FUNCTION` have parameters and local variables, and can call
themselves. They can be written anywhere in the program: they are known
before it starts, and the program walks over them without running them.
A `SUB` is called by its name, with its arguments after it (`CALL` is
for the system's services, phase 3); a `FUNCTION` is called in an
expression, with brackets, and gives its value with `RETURN value`. A
`FUNCTION` whose name ends in `$` gives text. `EXIT SUB` and
`EXIT FUNCTION` leave early.

```basic
FUNCTION FACT(n)
  IF n <= 1 THEN RETURN 1
  RETURN n * FACT(n - 1)
END FUNCTION
FUNCTION GREET$(name$)
  RETURN "Hello, " + name$ + "!"
END FUNCTION
SUB BOX(w)
  PRINT "+" + STRING$(w, "-") + "+"
END SUB
PRINT FACT(30)
PRINT GREET$("Ada")
BOX 3
```
```output
265252859812191058636308480000000
Hello, Ada!
+---+
```

The variables of the main program are its own, global; those of a
procedure (its parameters and what it assigns) are local, and a new set
for every call. A procedure does not see the program's variables unless
it names them with `GLOBAL`.

```basic
x = 1
SUB SETX
  x = 99
  PRINT x
END SUB
SETX
PRINT x
```
```output
99
1
```

```basic
count = 0
SUB TICK
  GLOBAL count
  count = count + 1
END SUB
TICK : TICK : TICK
PRINT count
```
```output
3
```

```basic
x = 1
SUB SHOW
  PRINT x
END SUB
SHOW
```
```output
x has no value at line 3
```

(`EXPLAIN`, phase 3, says why, and that `GLOBAL x` reaches the
program's x.)

A procedure gets copies (lists included, above):

```basic
SUB ADDONE(l)
  APPEND l, 1
  PRINT LEN(l)
END SUB
a = [5]
ADDONE a
PRINT LEN(a)
```
```output
2
1
```

Calls nest at most 10 000 deep (a setting, with the digits' quota).

```basic
FUNCTION F(n)
  RETURN F(n + 1)
END FUNCTION
PRINT F(1)
```
```output
Too deep (10000 calls) at line 2
```

## Flow: blocks, GOTO and GOSUB

The blocks:

- `IF c THEN statements [ELSE statements]` on one line, as on the old
  machines; `IF c THEN 100` goes to line 100.
- `IF c THEN` with nothing after it opens a block: `ELSEIF c THEN`,
  `ELSE`, `END IF`.
- `FOR v = a TO b [STEP s] … NEXT [v]`: a, b and s are computed once.
  When a is already past b the loop does not run at all (the C64 ran it
  once). After the loop, v holds the first value past b. `FOR EACH`
  above.
- `WHILE c … END WHILE`.
- `EXIT FOR`, `EXIT WHILE` leave the innermost loop of that kind.
- `END` ends the program; `STOP` stops it as Esc does (`CONT` goes on).

```basic
FOR i = 1 TO 3
  IF i = 2 THEN
    PRINT "two"
  ELSE
    PRINT i
  END IF
NEXT
PRINT i
FOR j = 5 TO 1
  PRINT "never"
NEXT
k = 0
WHILE TRUE
  k = k + 1
  IF k = 4 THEN EXIT WHILE
END WHILE
PRINT k
```
```output
1
two
3
4
4
```

`GOTO` and `GOSUB` go to a line number or a label. `ON n GOTO a, b, c`
and `ON n GOSUB …` choose the n-th (n from 1, as everywhere). Their
targets are numbers and names written in the program, never computed,
so `RUN` checks every jump before the first statement runs:

- a jump **into** a block (into a `FOR`, `WHILE`, `IF`, from outside it)
  is an error;
- a jump **out of** a block is allowed, and leaves it (as `EXIT`);
- a jump into or out of a procedure is an error; inside a procedure,
  jumps stay inside it.

```basic
FOR i = 1 TO 10
  IF i = 3 THEN GOTO done
NEXT
done:
PRINT i
```
```output
3
```

```basic
PRINT "start"
GOTO inside
FOR i = 1 TO 3
inside:
  PRINT i
NEXT
```
```output
GOTO into a FOR block at line 2
```

(`start` is not printed: the check comes before the program runs.)

```basic
SUB S
  GOTO outside
END SUB
outside:
PRINT "here"
```
```output
GOTO out of a SUB at line 2
```

`GOSUB` jumps and remembers where to come back to; `RETURN` (without a
value) comes back. It shares the variables of where it is (the
program's, or the procedure's). At most 1000 `GOSUB`s wait for their
`RETURN`.

```basic
x = 5
GOSUB double
PRINT x
END
double:
  x = x * 2
  RETURN
```
```output
10
```

```basic
again:
GOSUB again
```
```output
GOSUB too deep (1000) at line 2
```

```basic
RETURN
```
```output
RETURN without GOSUB at line 1
```

### RUN, CONT and the state

`RUN` starts from a clean state: no variables, no `GOSUB`s waiting, the
`DATA` from the start, the screen cleared. When a program ends, stops on
an error, or is stopped, its variables stay, to be looked at from
`Ready.`. `CONT` continues a program that was stopped (Esc, `STOP`), if
it was not changed since. `CLEAR` forgets the variables; `NEW` the
program too.

```session
> x = 41
Ready.
> PRINT x + 1
42
Ready.
> RUN
Ready.
> PRINT x
x has no value
Ready.
```

## Esc

Esc stops, always, within a tenth of a second (the interpreter looks
every thousand instructions, a few milliseconds even emulated): a loop
without end, a long computation, an `INPUT`, a `PLAY` that
waits, an `ASK$` or `HTTP$` that waits for an answer. The program stops
with `Break` and the line, the sound stops, and `Ready.` comes back.

| Where Esc is pressed | What happens | `CONT` |
|---|---|---|
| between statements | `Break at line N` | goes on from the next statement |
| inside a long operation (a power, printing a long number) | the operation is dropped, `Break` at its line | runs that statement again |
| inside a procedure | `Break` at the procedure's line; the calls are kept | goes on inside it |
| `INPUT` | `Break` | asks again |
| `ASK$`, `HTTP$` | the request is cancelled (and recorded as cancelled), `Break` | asks again: a new request |
| a line at `Ready.` | the line stops | — |

```basic
PRINT "looping"
again: GOTO again
```
```output
looping
⟨Esc⟩
Break at line 2
```

The variables stay, and `CONT` goes on:

```session
> 10 i = 0
> 20 i = i + 1 : GOTO 20
> RUN
⟨Esc⟩
Break in 20
Ready.
> PRINT i > 0
TRUE
Ready.
> CONT
⟨Esc⟩
Break in 20
Ready.
```

`INPUT` waits for a line; Esc stops it too:

```basic
INPUT "Name"; n$
PRINT "Hello, "; n$
```
```output
Name? ⟨type Ada⟩
Hello, Ada
```

```basic
INPUT "Name"; n$
```
```output
Name? ⟨Esc⟩
Break at line 1
```

## ASK$: what waits, and what does not

`a$ = ASK$(question$)` asks the language model of `llm.env` (through
`llmd`, `doc/decisions/llm.md`) and gives its answer as text. It is
phase 3; its meaning is fixed now, because it is the first statement
that waits for something outside the machine.

- **Only the program waits.** The statement after `ASK$` runs when the
  answer has come. Meanwhile the machine goes on: the window is drawn,
  the cursor blinks, a sign shows that it is waiting, the music started
  with `PLAY` goes on (`PLAY` plays in the background, as on the MSX),
  and Esc is heard. When `SPAWN` comes (mynos-pa14.4), the other tasks
  go on too: "only the procedure that calls it waits".
- **Timeout:** 60 seconds, or `ASK$(question$, seconds)`. Past it, an
  error: `No answer from the model (60 s) at line N`.
- **Esc** cancels the request: the table above.
- **Recorded:** every question and its answer (or its error: a
  timeout, a refusal) go into the run's record, and `REPLAY` runs the
  program again with the same answers, without asking (phase 3, below).
  A question cancelled with Esc is asked again by `CONT`, and only that
  answer is kept. With `TRACE ON`, MyNOS's recorder
  (`doc/decisions/tracer.md`) sees the call to `llmd` too.
- **Costs:** the session has a limit of requests and of tokens (100
  and 200 000, `LIMIT`); past it, an error, never retries without end.
- **Without `llm.env`:** a clear error, at once.
- It sends the question as it is, with no system prompt: `ASK$` is the
  model's own answer, nothing added.

With the fake provider of the tests:

```basic
a$ = ASK$("What is MyNOS?")
PRINT a$
PRINT LEN(a$) > 0
```
```output
echo: What is MyNOS?
TRUE
```

Without `llm.env`:

<!-- test: no model -->
```basic
a$ = ASK$("What is MyNOS?")
```
```output
No language model (llm.env) at line 1
```

`HTTP$` (phase 3) waits in the same way, with the same timeout, Esc and
record.

## What the language has (to be completed in phase 2)

Not all fixed here, only listed so that the parts above fit:

- **Statements:** `PRINT`, `INPUT`, `LET`, `IF`, `FOR`/`FOR EACH`/`NEXT`,
  `WHILE`/`END WHILE`, `EXIT`, `GOTO`, `GOSUB`/`RETURN`, `ON … GOTO`/
  `GOSUB`, `SUB`, `FUNCTION`, `GLOBAL`, `DIM`, `APPEND`, `REMOVE`,
  `DATA`/`READ`/`RESTORE`, `END`, `STOP`, `REM`, `DIGITS`, `RANDOMIZE`.
- **The machine:** `RUN`, `CONT`, `LIST`, `NEW`, `CLEAR`, `EDIT`,
  `RENUM`, `SAVE`, `LOAD`, `DIR` (on `/disk`), `CLS`, `LOCATE`, `COLOR`,
  `BORDER`, graphics and sound (phase 2).
- **Functions of numbers:** `ABS`, `SGN`, `INT`, `FIX`, `ROUND`, `SQR`,
  `SIN`, `COS`, `TAN`, `ATN`, `LOG`, `EXP`, `PI`, `RND` (`RND(n)`: an
  exact integer from 1 to n; `RND`: an approximate number from 0 to 1),
  `APPROX`, `EXACT`, `CLOSE`, `BITAND`, `BITOR`, `BITXOR`.
- **Of text:** `LEN`, `MID$`, `LEFT$`, `RIGHT$`, `INSTR`, `UPPER$`,
  `LOWER$`, `STR$`, `VAL`, `FRAC$`, `CHR$`, `ASC` (Unicode code points),
  `STRING$`.
- **Of structures:** `LEN`, `HAS`, `KEYS`, `JSON`, `JSON$`.
- **Of 2026 (phase 3):** `ASK$`, `LISTING`, `EXPLAIN`, `HTTP$`,
  `LOAD "http://…"`, `SERVICES`, `DESCRIBE`, `CALL`, `TRACE ON`.

Operators, from the tightest: `^` (from the right, and tighter than a
minus before it: `-3^2` is -9, as in `calc`); a minus; `*`, `/`, `\`,
`MOD`; `+`, `-`; the comparisons; `NOT`; `AND`; `OR`.

## The look (the owner's choice, 2026-12-01)

Chosen by the owner on a page of three palettes, the screens drawn
with each and a first font
(https://claude.ai/artifact/SYAbGPyD9fQ7KDBcbunNe4):

- **The palette:** "Balanced" (spaced hues, slightly muted, greys drawn
  towards blue), in `packages/basic/palette.txt`: sixteen lines of
  number, `#rrggbb` and name, then the colours at power on.
- **At power on:** white text (1) on night blue (13), the border night
  blue too (13), so the border is there but does not show until
  `BORDER` changes it; errors in orange (5), their own colour, not the
  text's.
- **The font:** thin strokes of one pixel (nearer the MSX than the
  C64), letters in 5×7 with a row below for descenders, the zero
  slashed; `packages/basic/font.txt`, draft 2, 109 characters (ASCII,
  `à`, `…`, the blocks, the four quarters of the waiting sign). The
  rest of the characters MyNOS writes come with phase 2.
- **The cursor:** a full block, blinking. While `ASK$` waits, the
  waiting sign turns in its place.
- **The first screen**, then nothing else before `Ready.`:

```
MyNOS BASIC 1.0
▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀▀   (the sixteen colours, two cells each)

512 MB free, numbers exact
Model: ready   Network: up

Ready.
█
```

  The memory is the memory free at that moment; model and network say
  what MyNOS has (`none` and `down` when they are missing). On the
  whole screen (`basic --full`), where there is no close box, a line
  more before `Ready.` (the owner's, 2026-12-01): `SYSTEM returns to
  MyNOS's shell`.

None of this is written into the code: the BASIC reads the palette and
the font from their files when it starts, so that the owner can change
a colour, a character or the colours at power on by editing a text
file, and a new `SCREEN` can bring its own.

## The machine (phase 2, confirmed by the owner, 2026-12-01)

What phase 2 had to choose and the semantics above did not fix. Taken
from the MSX where it had an answer, kept small; confirmed by the owner
as written here, each point can still change before the first public
version.

- **The screen:** text and graphics are one picture, as on the
  Spectrum: `PRINT` draws its characters into the 256×192 pixels, and a
  scroll moves the drawings too. A row that goes on from the one above
  (a line longer than 32) is one logical line.
- **Text:** `CLS`; `LOCATE col, row` (from 1, as text positions);
  `COLOR fg [, bg]` and `BORDER c` (from 0).
- **Graphics:** `PSET x, y [, c]`, `PRESET x, y` (the background's
  colour), `LINE x1, y1, x2, y2 [, c]`, `RECT x1, y1, x2, y2 [, c [,
  filled]]` (`filled` `TRUE` or `FALSE`), `CIRCLE x, y, r [, c]`, `PAINT
  x, y [, c]` (the region of the colour at x, y), `POINT(x, y)` (the
  colour there, -1 outside). Coordinates may be approximate (`SIN`,
  `COS`): they are rounded. Without a colour, the text's.
- **Sound:** `PLAY mml$` plays in the background, the MSX's music
  language (notes `C`–`B` with `#`, `+`, `-`, lengths and dots, `R`, `O`,
  `<`, `>`, `L`, `T`, `V`); a second `PLAY` is queued after the first,
  and the program goes on.
  `SOUND hz, ms` and `BEEP` go after it, in the same queue. Esc stops
  the sound. Without a sound card they are silent.
- **Time and keys:** `WAIT seconds` (Esc stops it); `TIMER`, the
  seconds since MyNOS started, exact to the millisecond; `INKEY$`, the key
  typed or `""`, with the arrows as the MSX gave them (`CHR$(28)` right,
  29 left, 30 up, 31 down), Enter `CHR$(13)`, Backspace `CHR$(8)`.
- **The screen editor:** the arrows move over the whole screen; a
  character is written over the one under the cursor (as on the C64);
  Backspace deletes the one before it and Delete the one under it, the
  rest of the line moving left; Insert opens a space; Home goes to the
  top left; Ctrl-L clears the screen; Enter gives the logical line
  under the cursor to BASIC. `INPUT` reads its line the same way, from
  the end of its prompt; Esc there is a Break.
- **EDIT:** the whole page for programs without numbers: the file and
  the line on the first row, `Esc Ready.  F5 RUN` on the last. Typing
  inserts; Enter splits a line (keeping its indentation), Backspace at
  the start of a line joins it to the one above, Page Up and Page Down
  move by a page; Esc goes back to Ready. with the program changed, F5
  (or Ctrl-R) runs it.
- **Files:** `SAVE`, `LOAD`, `DIR` and `RUN "name"` work in
  `/disk/basic` (made at the first start), `.bas` added when the name
  has no extension; a path from `/` is taken as it is.
- **The whole screen** (mynos-pa14.6): `basic --full` gives the
  machine the whole screen, through a request added to displayd,
  `fullscreen` (display/1, case 23: no desktop, top bar or frame; keys
  and mouse to the window); it starts the graphical session if it is
  not on and ends it at `SYSTEM`, which leaves BASIC. `basic --boot on`
  makes it MyNOS's start: not another `init.rc` (that is the RAM disk's,
  the same for everyone), but `/disk/autostart`, a line the first shell
  of a boot runs as if typed, so that BASIC has the keys; `--boot off`
  removes it. (A service of the package, the first way, shared the keys
  with the shell reading at its prompt, and BASIC got none: found by the
  owner.)
- **The command:** `basic -p FILE.bas` runs a program on standard
  output, as `basic -e` runs a line; `basic --test FILE.md` runs the
  examples of a Markdown file as tests (the suite uses it in MyNOS).
- **Smaller points:** a `$` name holds text, or the list of texts `DIM
  A$(10)` makes; `RUN` puts `DIGITS` back to 10; `INPUT` given a word
  for a number asks again (`Not a number, again`); JSON's `null` is an
  error for now (`JSON null is not a value of BASIC`): phase 3 decides,
  with the network's data in hand.

## Phase 3: the model, the network, the services, the recorder

The first public version (mynos-pa14.3). The owner decided four points
on 2026-12-01: errors caught with `TRY … CATCH`; JSON's `null` as a
value of its own, `NULL`; the network allowed host by host, asked at
the first use; 100 questions and 200 000 tokens a session for the
model. The rest is proposed here, with examples that are tests.

How the examples are tested: the model is the fake provider (it answers
`echo: ` and the question), unless `<!-- test: no model -->` stands
before the example; the network is a fake server for the hosts of the
reserved domain `.test` (RFC 2606), whose pages the tests define
(`/hello.txt` is `Hello, BASIC!`, `/data.json` a small object, any
other a 404); the services and the recorder only inside MyNOS (examples
marked `<!-- test: mynos -->`, run by lane g).

### Errors a program catches: TRY … CATCH

`TRY` … `CATCH` … `END TRY`: an error in the statements between `TRY`
and `CATCH`, or in the procedures and `GOSUB`s they call, does not stop
the program: it goes on after `CATCH`, where `ERR$` is the error's
message and `ERL` its line (as the messages count it: its number, or its
place in the text; 0 for a line typed at `Ready.`). After `END TRY` the
program goes on. An error after `CATCH` is not caught by its own `TRY`
(an outer one may catch it).

```basic
TRY
  PRINT 1 / 0
  PRINT "not here"
CATCH
  PRINT "caught: "; ERR$
END TRY
PRINT "and on"
```
```output
caught: Division by zero
and on
```

```basic
SUB FETCH(i)
  l = [1, 2]
  PRINT l[i]
END SUB
TRY
  FETCH 5
CATCH
  PRINT ERR$; " at line "; ERL
END TRY
```
```output
Index 5 out of 1 to 2 at line 3
```

Esc is not an error: `TRY` does not catch a `Break`. The errors found
before the program starts (a `GOTO` into a block) are not caught either.
A jump out of a `TRY` leaves it; a jump into one is an error, as into any
block. `RAISE msg$` makes an error of the program's own, which `TRY`
catches as the others:

```basic
TRY
  RAISE "No more coins"
CATCH
  PRINT ERR$
END TRY
RAISE "Game over"
```
```output
No more coins
Game over at line 6
```

### NULL

JSON's `null`, and the values MyNOS's services leave out (an option
without its value), are `NULL`, a value of its own, as `TRUE` and
`FALSE`. `PRINT` writes it `NULL`; `=` and `<>` compare it with anything
(it equals only itself); anywhere else (a sum, a condition, a `$` name)
it is a `Type mismatch`.

```basic
j = JSON("{""title"": ""Elite"", ""sequel"": null}")
PRINT j
PRINT j.sequel = NULL; " "; j.title = NULL
PRINT JSON$([1, NULL])
x = NULL
PRINT x
```
```output
{"title": "Elite", "sequel": NULL}
TRUE FALSE
[1,null]
NULL
```

### ASK$, and what the model costs

`ASK$` is as above. A session (from `basic`'s start to its end) may ask
100 questions and spend 200 000 tokens (the question's and the answer's,
as the provider counts them); past either, `ASK$` is an error, `Model
limit reached (100 questions)`. `LIMIT questions, tokens` changes them
for the rest of the session.

```basic
LIMIT 2, 100000
FOR i = 1 TO 3
  PRINT ASK$("Question " + STR$(i))
NEXT
```
```output
echo: Question 1
echo: Question 2
Model limit reached (2 questions) at line 3
```

While `ASK$` waits, the cursor's place shows the turning sign
(`◐ ◓ ◑ ◒`). Esc cancels it: `Break`, and `CONT` asks again.

**The record.** Every `ASK$` and `HTTP$` of a run, its question and its
answer (or its error), is kept in the session's record. `REPLAY` runs the
program again as `RUN` does, but gives each `ASK$` and `HTTP$` the
answer the record has, in order, without asking: a run that went
somewhere can be seen again, the same, for free and offline. A question
that is not the one recorded at that place is an error (`Not in the
record: "…"`). `RUN` makes a new record; `NEW` forgets it.

```session
> 10 PRINT ASK$("Hello")
> RUN
echo: Hello
Ready.
> REPLAY
echo: Hello
Ready.
> 10 PRINT ASK$("Goodbye")
> REPLAY
Not in the record: "Goodbye" in 10
Ready.
```

### LISTING and EXPLAIN

`LISTING "what the program does"` (at `Ready.`) asks the model for a
program of MyNOS BASIC: it gets, as its system prompt, a summary of the
language and of this manual's rules, and answers with the program's
text. The program is written into a new file of `/disk/basic`
(`listing1.bas`, `listing2.bas`…) and shown on the screen; the program
in the machine is not touched, and nothing runs: `LOAD "listing1"` to
change it, `RUN "listing1"` to run it. Code from a model is shown before
it runs, always.

`EXPLAIN` (at `Ready.`) asks the model why the last error happened: it
gets the message, the line, and the program, and its answer is printed.
`EXPLAIN "in Italian, please"` adds words of yours to the question.
Without an error since the last `RUN`: `No error to explain`. Both count
as questions of the session, and both are errors without `llm.env`.

### The network: HTTP$, and programs from the network

`HTTP$(url$)` gets a page (`http://` or `https://`) and gives its body as
text; `HTTP$(url$, body$)` sends `body$` with a POST;
`HTTP$(url$, body$, headers)` adds the headers of a dictionary
(`{"content-type": "application/json"}`). An answer that is not a
success (not 2xx) is an error, `HTTP 404 Not Found`, which `TRY`
catches. It waits as `ASK$` does: 60 seconds at most, Esc cancels, the
record keeps it.

The first time a run reaches a host, the machine asks:
`Allow the program to reach example.test? (Y/N/A)`: Y for this host, N
refuses (an error, `Not allowed: example.test`), A for every host of this
run. The answers last until the next `RUN`. `basic -e` and `basic -p`,
which have no one to ask, reach only the hosts given with `--allow
HOST,...` (`--allow '*'`: all).

```basic
a$ = HTTP$("http://example.test/hello.txt")
PRINT a$
j = JSON(HTTP$("http://example.test/data.json"))
PRINT j.name; " "; j.year
TRY
  PRINT HTTP$("http://example.test/nowhere")
CATCH
  PRINT ERR$
END TRY
```
```output
Allow the program to reach example.test? (Y/N/A) ⟨type Y⟩
Hello, BASIC!
MyNOS BASIC 2026
HTTP 404 Not Found
```

`LOAD "http://…"` (and `https://`) loads a program from the network, as
`LOAD` from the disk, and lists it: it is shown, never run. `RUN
"http://…"` lists it too, then asks `Run it? (Y/N)`.

### MyNOS's services: SERVICES, DESCRIBE, CALL

MyNOS's services describe their own protocols (`doc/decisions/llm.md`,
"Protocols that describe themselves"); BASIC calls them from those
descriptions, with nothing written for each:

- `SERVICES` lists the services running, with their protocols;
- `DESCRIBE "net"` lists a service's requests: their arguments, their
  answers, and whether they only read;
- `CALL(service$, request$ [, arguments])` calls one: the arguments a
  dictionary (or a single value), the answer a BASIC value (numbers,
  texts, lists, dictionaries, `NULL`), converted by the request's
  description. `CALL service$, request$ [, arguments]` as a statement
  drops the answer.

A request that only reads runs at once. One that changes something is
asked first, as the network is: `Allow the program to call
display/stop? (Y/N/A)`. `CALL` reaches only what the program could reach
itself: the service knows it as the `basic` process, with no privilege.

<!-- test: mynos -->
```basic
c = CALL("net", "config")
PRINT c.address
```
```output
10.0.2.15
```

### TRACE: what MyNOS did

`TRACE ON` starts MyNOS's recorder (`doc/decisions/tracer.md`): from
then on every call between processes is recorded. `TRACE OFF` stops it,
writes the calls the program made, nested (the services' own calls under
theirs), each with its time, and keeps the recording in
`/disk/basic/trace.trc`, for the Recordings window. A program that ends
with the recorder on stops it the same way. Only one program records at
a time: `The recorder is busy`.

This is the first public version's program: a question to the model,
and what MyNOS did to answer it.

```basic
TRACE ON
a$ = ASK$("Name a home computer of the 1980s, in two words.")
PRINT a$
TRACE OFF
```

```
Commodore 64
basic(31) → llmd(15)   llm/1 Chat                      1203.4 ms
  llmd(15) → netd(12)    net/1 Connect_tls ("api.anthropic.com", 443)
  llmd(15) → netd(12)    net/1 Send (…)
  llmd(15) → netd(12)    net/1 Recv (…)
TRACE: 4 calls, kept in /disk/basic/trace.trc
```

### Limits

What a program may take is bounded, so that a mistake costs little and
Esc always works:

- numbers: 10 000 digits (phase 1); calls 10 000 deep, `GOSUB` 1000;
- texts: 16 000 000 characters; lists and dictionaries: 1 000 000
  elements (`Too large (1000000 elements)`);
- the model: 100 questions and 200 000 tokens a session (`LIMIT`);
- waiting: 60 seconds for `ASK$`, `HTTP$` and `CALL`, and Esc at any
  moment.

## The manual

The owner's request of 2026-12-01 (mynos-pa14.5): a complete manual, as
the home computers' BASIC manuals were. It is `doc/basic` (in the
package, `/disk/pkg/basic/manual`): a tutorial, from the first `PRINT`
to a small game; a reference of every statement, command and function
(its form, meaning, examples and errors); appendices (the error
messages, the keys and the characters, the palette, the differences
from the old machines, the command). Its examples are tests too, as in
this document, and lane g runs them in MyNOS. Phase 3 adds its
chapters when its statements work.

## Not now

- `SELECT CASE`, `DO … LOOP UNTIL`, `PRINT USING`, slices of lists.
- A list or dictionary shared between two names (references): values
  only, above.
- Another `SCREEN` (a higher resolution): the screen is described by its
  size, palette and font, never written into the code, so that one can
  be added; not now.

## Decided by the owner (2026-12-01)

The five points this proposal left open, all as proposed:

1. The names: the package and the command `basic`, files `.bas`.
2. Graphics coordinates and colours from 0, text positions and every
   other index from 1.
3. Lists and dictionaries as values (copied on assignment and to
   procedures), not references.
4. A name without `$` holds anything but text.
5. Numbers printed with 10 decimals, cut, and `…`.
