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
  (`Ada` then shows on the screen in its place); `⟨key q⟩`, `⟨key
  left⟩`: a key pressed for `INKEY$`, once what comes before it has
  appeared (phase 4's manual: the games are tests); `⟨hold left⟩`,
  `⟨release left⟩` (the arrows, `space`): a key held down and let go,
  for `STICK` and `STRIG`, one at each time they ask.
- `RND` draws the same numbers in every run of the tests (a seed of the
  tests'); `RANDOMIZE` alone draws its own. A game's output in the manual
  is one game's, and says so.
- The examples have a screen of their own, with the machine's font and
  palette: the drawing statements run on it, and an example that draws
  ends by asking it (`POINT`, `HIT`). The network is the tests' own:
  `example.test` serves pages and what `SHARE` shared, `echo.test` is a
  machine `LINK` reaches that sends back what it gets.
- A ```` ```session ```` block is a dialogue at `Ready.`: the lines the
  user types start with `> ` (on the real screen there is no `>`);
  everything else is what the machine writes, `Ready.` included.
- Examples that need a language model run with the fake provider of the
  network tests (`tools/net-peer.py llm`), which answers `echo: ` and the
  question.
- `<!-- test: not yet -->` on the line before a block: the example of a
  statement still to be made (phase 4); the tests count it (`N not yet
  made`) and do not run it. The mark goes when the statement is made.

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
  slashed; `packages/basic/font.txt`, draft 2, 125 characters (ASCII,
  the Italian keyboard's letters and signs, `à è é ì ò ù À È É Ì Ò Ù
  ç ° £ § €`, added on 2026-12-02 at the owner's request: they were
  drawn as `?`; `…`, the blocks, the four quarters of the waiting
  sign). The capitals with an accent keep it in their top row, the
  letter in the six below.
- **The cursor:** a full block, blinking; its lower half in insert
  mode. While `ASK$` waits, the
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
  `STICK(0)` and `STRIG(0)` (the owner's, 2026-12-03, for the games:
  mynos-pa14.10), the keys *held down*, as the MSX's joystick: the
  arrows' direction, 0 none, 1 up, clockwise to 8 up and left (two
  opposite arrows cancel), and space. `INKEY$` gives keys typed, and an
  arrow held comes once, then after a pause as the keyboard repeats it:
  a ship cannot move with it. From the window's key presses and
  releases (`Key`, `Key_up`); nothing held while it is not in front.
  `STICK(1)`, `(2)` and `STRIG(1)` to `(4)`, the MSX's joystick ports,
  are there with nothing plugged in. Only the program reads them, as
  `INKEY$`. The keys typed while a program reads `STICK` or `STRIG` are
  forgotten at the next line typed (`Ready.`, `INPUT`): typed ahead,
  as they are after any program, a game's arrows would move the cursor
  at `Ready.` and its spaces blank what is under it.
- **The screen editor:** the arrows move over the whole screen; a
  character is written over the one under the cursor (as on the C64);
  Backspace deletes the one before it and Delete the one under it, the
  rest of the line moving left; Insert turns the insert mode on and off,
  as on the MSX (the owner's request, 2026-12-02; it used to open a
  space, as on the C64): what is typed pushes the rest of the line
  right, into a new row if it does not fit, and Enter or an arrow ends
  it; Home goes to the top left; Ctrl-L clears the screen; Enter gives the logical line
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

## Phase 4: the debugger, tasks, two machines, shared programs

After the first public version (mynos-pa14.4). The owner decided on
2026-12-02, as proposed: one way for two things to talk, **messages**,
between the tasks of a program (`SPAWN`) and between two machines
(`LINK`), with the same `SEND` and `RECEIVE`, and never shared memory
(lists and dictionaries are already values: a message is a copy); the
tasks on the processor's cores (OCaml's domains: in parallel on x86-64
and AArch64, in turn on the i386); `SHARE` publishes a program for
others to load over the network, as the BBSes did, and `LINK` is for
playing in two, on any two MyNOS machines. The order: the debugger (mynos-pa14.4.1),
the tasks (.4.2), `LINK` (.4.3), `SHARE` (.4.4), then the MSX's sound,
three voices, envelopes and noise (mynos-pa14.7), and the screen,
`SCREEN 2`, sprites and `FRAME` (mynos-pa14.8): both added by the owner
the same day. Out of this phase, with its own bead: an 8-bit mode
(mynos-pa14.9).

The examples below were marked `<!-- test: not yet -->` (counted, not
run) until their part was made. All of it was made on 2026-12-02: the
marks are gone, and they run as the others; each part's "Made" notes
say what was settled while making it. The manual (`packages/basic/doc`) teaches
each part with examples that are tests too: the tasks in chapter 7,
the screen in chapter 8, the sound in chapter 9, `LINK` and `SHARE` in
chapter 11 (where `echo.test`, a machine of the examples' own, sends
back what it gets, and `example.test` serves what `SHARE` shared).

### The debugger: BREAK, STEP, STEP BACK

The debugger is the machine's own `Ready.`: a program stopped (Esc,
`STOP`, a break point) waits there, its variables can be looked at and
changed, and `CONT` goes on, as in phase 2. Phase 4 adds:

- `BREAK 120` (or `BREAK name`, a label): the program stops before that
  line, `Break in 120`, as if Esc had been pressed there. In a program
  without numbers, the line is its place, as the messages count it.
  `BREAK` alone lists the break points; `BREAK OFF 120` removes one,
  `BREAK OFF` all. They stay with the program until `NEW` or `LOAD`, and
  are not saved with it.
- `STEP` runs one statement and stops before the next, writing it:
  `In 40: PRINT x` (`At line 4: …` without numbers). Into procedures
  too: the next statement may be the first of a `SUB`. `STEP n` runs n.
  With no program stopped, `STEP` starts it, as `RUN`, and stops before
  its first statement.
- `STEP BACK` undoes the last statement run, and writes the statement
  where the program now stands; `STEP BACK n` undoes n. Undone: the
  variables, the loops and the calls waiting, the `GOSUB`s, the `DATA`
  read, `ERR$` and `ERL`, the screen (text, pixels, colours, border),
  the random numbers (`RND` gives the same ones again).

```session
> 10 x = 1
> 20 x = x * 2
> 30 x = x * 3
> 40 PRINT x
> BREAK 30
Ready.
> RUN
Break in 30
Ready.
> PRINT x
2
Ready.
> STEP
In 40: PRINT x
Ready.
> PRINT x
6
Ready.
> STEP BACK
In 30: x = x * 3
Ready.
> PRINT x
2
Ready.
> CONT
6
Ready.
```

**After an error.** `CONT` cannot go on (`Can't continue`, as now), but
`STEP BACK` can: it goes back from the statement that failed, and the
program is then stopped as after Esc: look, change a variable, `STEP`
or `CONT`.

```session
> 10 s = 0 : l = [1, 2, 3]
> 20 FOR i = 1 TO 4
> 30   s = s + l[i]
> 40 NEXT
> RUN
Index 4 out of 1 to 3 in 30
Ready.
> STEP BACK
In 40: NEXT
Ready.
> PRINT i; " "; s
3 6
Ready.
```

**What cannot be undone**, and is said: what has left the machine. A
question to the model, a page fetched, a `CALL` to a service (and the
sound already heard). `STEP BACK` over such a statement goes back all
the same, and writes what stays done before where it now stands:

```
Not undone: the HTTP$ of 10
In 10: a$ = HTTP$("https://example.com/")
```

Going forward again, `ASK$` and `HTTP$` take their answer from the run's
record when the question is the same (as `REPLAY`, phase 3): no new
request, the same answer. `CALL` and `INPUT` are made again; `TIMER`
keeps the real time.

**How it goes back** (decided while making it, 2026-12-02: the first
idea, keeping what each statement changes to undo it, cannot go back
into a `FUNCTION` already returned, whose state was the interpreter's
own stack). The machine runs the program again from its start, to the
statement wanted, as fast as it can and without being seen: no waiting
(`WAIT`), no sound. What came from outside the first time comes from the
run's journal, in its order: the lines typed for `INPUT`, the keys of
`INKEY$`, `STICK` and `STRIG`, `TIMER`, the answers of `ASK$`, `HTTP$` and `CALL` (and their
errors), the permissions given, the seeds of `RANDOMIZE`; and every stop
at `Ready.` on the way, with what was typed there (`x = 5`) done again
and the screen put back as it was left. So the variables, the
procedures being called, the loops, the screen, are what they were.

- **How far back:** to the program's start. The journal costs nothing
  while the program runs, but going back takes the time the program
  took to get there (less its waiting); Esc stops it where it has got
  to, as a `Break`.
- **What forgets it:** changing the program (a line typed, `LOAD`,
  `NEW`), as for `CONT`: `Can't go back: the program was changed`.
- **When it cannot:** a program that would go another way the second
  time (it read something the journal does not have):
  `Cannot go back: the program went another way`.

### Tasks: SPAWN, SEND, RECEIVE

`t = SPAWN NAME(arguments)` starts the procedure `NAME` as a task of
its own, which runs at the same time as the program, and gives its
number. A task has its own variables only: it gets copies of its
arguments, and its `GLOBAL`s are its own (empty at its start), not the
program's. Tasks talk only with messages:

- `SEND t, value`: a copy of the value goes to task t's mailbox (at
  most 1000 messages waiting: past them `SEND` waits). `PARENT` is the
  task that started this one (the program is task 0), `TASK` this
  task's number.
- `RECEIVE` waits for the next message, from anyone, and gives it;
  `RECEIVE(seconds)` waits at most that long and gives `NULL` if none
  came (`RECEIVE(0)` only looks). Esc stops the wait. Whoever must know
  the sender writes it in the message: `SEND PARENT, {"from": TASK, …}`.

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

A message is a copy: what a task does to it is not seen by the sender.

```basic
SUB MORE(l)
  APPEND l, 4
  SEND PARENT, l
END SUB
a = [1, 2, 3]
t = SPAWN MORE(a)
PRINT RECEIVE
PRINT a
PRINT RECEIVE(0)
```
```output
[1, 2, 3, 4]
[1, 2, 3]
NULL
```

- **The machine is one:** every task may `PRINT`, draw and `PLAY` on
  the one screen and sound, a statement at a time (a `PRINT` is never
  cut by another task's). The keys are the program's: `INPUT` and
  `INKEY$` only in task 0 (`Only the program reads the keys`).
- **The things of 2026** work in tasks: `ASK$`, `HTTP$`, `CALL`; the
  permissions are asked once for the whole program, and the model's
  limits count for the session, whoever asks.
- **An error** in a task that its `TRY` does not catch stops the whole
  program: `Index 5 out of 1 to 2 in 30 (task 2)`.
- **The end:** a task ends with its procedure. The program ends when
  task 0 ends; the tasks still running stop with it. Esc stops all of
  them, `CONT` goes on with all of them.
- **At most 16 tasks** at once (`Too many tasks (16)`).
- **Made (2026-12-02), and settled while making it:** `SPAWN NAME(…)`
  alone, without `t =`, starts it all the same; a `FUNCTION` may be a
  task (its value is dropped); `END` in a task ends that task; a `SEND`
  to a task that has ended is dropped, to one that never was is the
  error `No task 9`; a program may `SEND TASK, …` to itself; `WAIT` in a
  task sleeps without looking at the keys (they are the program's);
  `PARENT` of the program is 0.
- **The debugger:** `BREAK` stops every task; `STEP` acts on task 0.
  `STEP BACK` does not go back in a run that started a task (or a
  `LINK`): the order their messages came in cannot be had again.

How: each task is an OCaml domain with a machine of its own, and the
program compiled again for it (the compiled code holds its variables:
compiled once, a task's `GLOBAL` would have been the program's; a
program is compiled in a few milliseconds). A message is copied whole
(deep), since the values' sharing until a change is not made for two
domains. The machine's host (the screen, the window, the keys, the
sound) is called one task at a time, under one lock, which the window
lets go while it waits (for a key, the network, the time); a `PRINT`'s
values are worked out first, then written at once. A task looks at the
program's state every 1000 instructions and in its waits: when task 0
stops at `Ready.` the others wait, when it ends they end. A task's
Break or error goes to task 0, which shows it (`Break in 20 (task 1)`).
On the i386 the domains run in turn on its one processor; on x86-64 and
AArch64 on the cores, under MyNOS's one kernel lock
(`doc/decisions/smp.md`): the computation in parallel, the system calls
one at a time.

### LINK: two machines

`other = LINK` waits for another machine to link to this one, writing
its address (`Waiting for a link on 192.168.1.20 (Esc stops)`);
`other = LINK("192.168.1.20")` links to it. Then `other` is like a task:
`SEND other, value` and `RECEIVE` carry messages between the two
programs, with the same rules (copies, `NULL` on a timeout). Any two
machines running MyNOS (two PCs, two Raspberry Pis, a PC and a Pi, two
QEMUs on one host); the same program on each, a game for two:

```basic
INPUT "Address of the other (empty: wait)"; a$
IF a$ = "" THEN other = LINK ELSE other = LINK(a$)
x = 0
WHILE TRUE
  k$ = INKEY$
  IF k$ = "a" THEN x = x - 1
  IF k$ = "d" THEN x = x + 1
  SEND other, x
  m = RECEIVE(0)
  IF m <> NULL THEN PRINT "the other is at "; m
  WAIT 0.05
END WHILE
```

- **The permission** as for `HTTP$`: `Allow the program to link with
  192.168.1.20? (Y/N/A)`; waiting asks `Allow another machine to link
  with this one? (Y/N)`, and says who linked: `Linked with 192.168.1.21`.
- **The wire:** TCP, port 6502; each message one line, the value's text
  with its numbers exact (a fraction stays a fraction). Only MyNOS BASIC
  speaks it.
- **A link lost** (the other ended, the network went): `SEND` and
  `RECEIVE` to it give the error `Link lost`, which `TRY` catches.
- **The tests:** first two QEMUs on one host (the owner's choice: the
  easiest), each a MyNOS of its own; real machines last. The examples'
  tests link two tasks of one program through a network of the tests'
  own (as `HTTP$`'s `.test` hosts), where the machine waiting is
  127.0.0.1.
- **Made (2026-12-02):** `other` is a number, as a task's; the link's
  lines are read by a domain of its own into the mailbox of the task
  that made it, and a link ends with that task (the other side's
  `RECEIVE` then gives `Link lost`). The wire is JSON with the numbers
  as they are: an exact one as a fraction (`10/3`), an approximate one
  after `~`. `basic -p` has `--allow links` (waiting) and `--allow
  ADDRESS`. Errors: `Cannot link with 10.0.9.10` (no one waits there),
  `Cannot wait for a link: …` (port 6502 taken), `Not allowed: a link`.
  `STEP BACK` does not go back in a run that made a link.

### SHARE: programs for others, as on a BBS

`SHARE "invaders"` publishes the program in memory on the network: it is
saved as `/disk/web/basic/invaders.bas`, which MyNOS's web server
(`httpd`, started at boot) serves, and its line goes into
`/disk/web/basic/index.json` (the name, the first `REM` as its
description, the size, the date). It asks first: `Share invaders on the
network? Anyone who reaches this machine can load it (Y/N)`.
`SHARE` alone lists what this machine shares; `SHARE OFF "invaders"`
takes one back.

From another machine, `DIR "http://192.168.1.20"` lists the programs it
shares, as a BBS's file list, and `LOAD` takes one (phase 3: the
program is shown, not run, and `RUN` with an address asks first):

```
DIR "http://192.168.1.20"
invaders    2 KB  2026-12-12  Space invaders, in 200 lines
maze        1 KB  2026-12-10  A maze drawn with RND
LOAD "http://192.168.1.20/basic/invaders.bas"
```

Only the program's text goes on the network, never the rest of the
disk (httpd serves `/disk/web` only).

Made (2026-12-02): `SHARE` says where it is, `Shared as
http://10.0.9.10/basic/invaders.bas`; a name is of small letters,
digits, `-` and `_`; `index.json` is a JSON list of `{"name",
"description", "size", "date"}`; the date is MyNOS's clock's. In the
examples' tests the `.test` hosts serve the shared programs, so that
`SHARE`, `DIR "http://example.test"` and `LOAD` meet in one session.

### Sound: the MSX's three voices, envelopes and noise

The sound of phase 2 is one voice of square waves. The MSX had three,
from its sound chip, the AY-3-8910, with envelopes and noise; phase 4
gives them to `PLAY` (mynos-pa14.7), with the chip MyNOS already
emulates for its MSX and Spectrum (`packages/retro/ay8910.ml`): the
music written as the MSX's sounds as on the MSX.

- `PLAY a$, b$, c$`: three voices, the chip's channels A, B and C,
  started together; each string its own octave, length, tempo and
  volume. Each voice has its own queue: a later `PLAY` adds to the
  voices it gives a string to (`PLAY "", b$` to the second alone).
  `PLAY a$` is phase 2's, on the first voice.
- `PLAY(n)`: `TRUE` while voice n (1 to 3) still has music to play,
  `PLAY(0)` while any has. A program waits for its music with
  `WHILE PLAY(0) : WEND`.
- **Envelopes, as the MSX's `PLAY`:** `S` and a number, the shape (0 to
  15, the chip's: 0 a note that dies away, 8 one that repeats dying
  away, 14 one that rises and falls...), and `M` and a number, its
  length (1 to 65535, the chip's period). After `S`, the voice's notes
  follow the envelope; `V` gives them back a fixed volume. One envelope
  for the three voices, as the chip has one.
- **Noise, ours** (the MSX's `PLAY` had none: its programs wrote the
  chip's registers with `SOUND`): `X` and a number, what the voice
  sounds, 0 its note (at the start), 1 its note and the noise, 2 the
  noise alone; `Y` and a number, the noise's pitch, 0 to 31 (one for
  the chip, as its noise generator is one).
- `SOUND hz, ms` and `BEEP` as in phase 2, on the first voice.

```basic
PLAY "T150 O5 L8 E E R E R C E R G4", "T150 O3 L8 C C R C R C C R G4"
WHILE PLAY(0) : WEND
PLAY "X2 Y20 S0 M2000 C1"
```

The first `PLAY` is a melody and its bass; the last an explosion: the
noise alone, dying away.

### The screen: SCREEN 2, sprites, FRAME

Added by the owner on 2026-12-02, as proposed (mynos-pa14.8): a second
mode, sprites and frames, the last two in both modes. The look of
phase 2 stays the machine's own: it starts in `SCREEN 1`.

**`SCREEN 2`: 512×384, 64×48 characters, 256 colours.** Twice `SCREEN
1` each way, so the picture keeps an integer scale everywhere (the
window as it is, the whole screen of a Pi 400 at ×2 in 1080p), its
border twice as wide. The same font: twice as much text.

- `SCREEN n` (1 or 2) clears the screen, takes the sprites away and
  changes the mode; the program goes on. `RUN` and `NEW` do not change
  it; `SCREEN 1` at `Ready.` is the way back.
- The same statements, the coordinates from 0 as in phase 2; `LOCATE`
  up to 64 columns and 48 rows; `COLOR` and the drawing colours up to
  255 (`SCREEN 1`: up to 15, as now).
- `XSIZE` and `YSIZE`: the screen's size in pixels (256 and 192, or 512
  and 384), so that a program can draw for both.
- **The 256 colours:** 0 to 15 are phase 2's (a program for `SCREEN 1`
  has its colours in `SCREEN 2`), 16 to 231 a cube of 6 × 6 × 6 (red,
  green, blue in six steps each: 16 + 36 r + 6 g + b), 232 to 255 24
  greys, as the terminals with 256 colours.
- `PALETTE n, r, g, b` (0 to 255 each) changes colour n, in both modes,
  at once on the whole screen (the MSX2's `COLOR=`): the old trick of
  colours that run. `PALETTE` alone gives the machine's colours back;
  `RUN` does too.

```basic
SCREEN 2
PRINT XSIZE; " x "; YSIZE
SCREEN 1
PRINT XSIZE; " x "; YSIZE
```
```output
512 x 384
256 x 192
```

**Sprites, as the MSX's.** Figures that move over the picture without
touching it, for games:

- `SPRITE p, rows`: pattern p (0 to 63) from a list of up to 16 texts
  of up to 16 characters: `.` or a space is clear, `#` the sprite's
  colour, `0` to `9` and `A` to `F` the colours 0 to 15 (a figure of
  several colours).
- `PUT SPRITE n, x, y, p [, colour]`: sprite n (0 to 31) shows pattern
  p with its top left corner at x, y (in pixels; partly or wholly off
  the screen is allowed), `#` in that colour (15 if none). `PUT SPRITE
  n, OFF` takes it away.
- Sprites are above the picture and the text, the lower number above
  the higher (as on the MSX); `POINT` sees the picture under them, and
  `CLS` does not take them away (`SCREEN` does).
- `HIT(n)`: the list of the sprites whose pixels (not the clear ones)
  touch sprite n's, `[]` if none.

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

**`FRAME`: pictures drawn without being seen.** After a `FRAME`, what
the program draws (text, graphics, sprites) is shown only at the next
`FRAME`, all at once, and `FRAME` waits for the next frame of the
machine (50 a second), so that a game's loop has its pace and nothing
flickers. `FRAME OFF` shows everything as it is drawn again, and so do
the program's end, an error, a `Break`, `INPUT` and `Ready.`.

```basic
SPRITE 0, ["#####", "#####", "#####"]
FOR x = 0 TO XSIZE - 5
  PUT SPRITE 0, x, 90, 0, 10
  FRAME
NEXT
```

How: the screen's size becomes a value of the screen (`screen.ml`),
as phase 1 meant; the pixels stay a byte each (a colour's number, up to
255); the sprites and the palette are drawn when the window is, on the
picture's copy at its scale, never in the picture's pixels.

Made (2026-12-02), and settled while making it: `RUN` takes the sprites
away too (with the colours, as `PALETTE` said), so that a run does not
start with the last one's figures; `SCREEN` keeps the patterns, and
takes away only the sprites shown. The machine's drawing statements
moved from the window into `screen.ml` (`Screen.command`, `query`), so
that the examples' tests have a screen of their own: `POINT`, `HIT`,
`XSIZE` are tested as the window runs them. The cube's six steps are
the terminals' (0, 95, 135, 175, 215, 255), the greys 8 to 238 by 10.
`FRAME` paces with the window's own clock (50 a second), and the
window draws nothing between two `FRAME`s; `INPUT`, `Ready.` and a
question (Y/N) end it.

## The manual

The owner's request of 2026-12-01 (mynos-pa14.5): a complete manual, as
the home computers' BASIC manuals were. It is `packages/basic/doc`,
installed as `/disk/pkg/basic/manual`: a tutorial, from the first `PRINT`
to a small game; a reference of every statement, command and function
(its form, meaning, examples and errors); appendices (the error
messages, the keys and the characters, the palette, the differences
from the old machines, the command). Its examples are tests too, as in
this document, and lane g runs them in MyNOS. Phase 3 adds its
chapters when its statements work.

Where its text lives, the owner's (2026-12-03): in the package, as
Zeta's (`packages/zeta/doc`); `doc/` is the project's and the system's
(the book, the decisions, the guides, MyNOS's manual, the journals).
Until then it was `doc/basic`. Its licence is the documentation's,
CC BY 4.0, its examples also MIT (`packages/basic/doc/LICENSE`; the
owner's, 2026-12-03), while BASIC is MIT as the other packages.

Phase 4's, by the owner (2026-12-02): every example with its output
where it can have one; chapter 12, "A game for two", the game that
ends the tutorial as the old manuals' did (two ships over `LINK`, with
sprites, `FRAME` and `PLAY`), so the reference became chapters 13 to
15; an index (appendix F); and `HELP` at `Ready.`, which writes the
reference's entry for a statement or a function from the manual in the
package, so that the machine's help and its manual are one text.

The games, by the owner (2026-12-03, mynos-pa14.11): two games of its
own in the package (`/disk/pkg/basic/games`), Swarm (a swarm shooter)
and Maze (a maze with four chasers), to put BASIC to the test, then in
the manual: chapter 13, "Two games from the arcades", Swarm's listing
whole and Maze's ideas (the maze as text, how a spark chooses), so the
reference became chapters 14 to 16. `tests/basic/host.sh` checks that
the chapter's listing is the package's `swarm.bas`, and its functions
`maze.bas`'s.

## Not now

- `SELECT CASE`, `DO … LOOP UNTIL`, `PRINT USING`, slices of lists.
- A list or dictionary shared between two names (references): values
  only, above.
- Another `SCREEN` (a higher resolution): the screen is described by its
  size, palette and font, never written into the code, so that one can
  be added. Phase 4 adds `SCREEN 2` (mynos-pa14.8, above).
- The C64's timbres (other waves, ADSR, a filter) and sounds from WAV
  files: not now (the sound of phase 4 is the MSX's).
- An 8-bit mode, an emulated Z80 ("MyNOS 8bit", mynos-pa14.9): not in
  phase 4.

## Decided by the owner (2026-12-01)

The five points this proposal left open, all as proposed:

1. The names: the package and the command `basic`, files `.bas`.
2. Graphics coordinates and colours from 0, text positions and every
   other index from 1.
3. Lists and dictionaries as values (copied on assignment and to
   procedures), not references.
4. A name without `$` holds anything but text.
5. Numbers printed with 10 decimals, cut, and `…`.
