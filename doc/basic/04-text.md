# 4. Text

## Texts and their names

Text is written between quotes, and kept in variables whose names end
in `$`. A quote inside a text is written twice. Texts can be as long as
you like, and hold any character: accents, other alphabets, symbols.

```basic
city$ = "Città di Castello"
PRINT city$
PRINT "She said ""hello"""
PRINT LEN(city$)
```
```output
Città di Castello
She said "hello"
17
```

`LEN` counts characters, not bytes: `à` is one.

A `$` name keeps only text, and a name without `$` never keeps text. A
number does not turn into text by itself, nor text into a number: you
ask for it, with `STR$` and `VAL`.

```basic
n = 42
PRINT "The answer is " + STR$(n)
PRINT VAL("40") + 2
```
```output
The answer is 42
42
```

```basic
PRINT "The answer is " + 42
```
```output
Type mismatch at line 1
```

## Joining and cutting

`+` joins texts. `LEFT$`, `RIGHT$` and `MID$` cut them; positions count
from 1, the first character:

```basic
a$ = "MyNOS BASIC"
PRINT LEFT$(a$, 5)
PRINT RIGHT$(a$, 5)
PRINT MID$(a$, 3, 3)
PRINT MID$(a$, 7)
PRINT INSTR(a$, "BASIC")
PRINT INSTR(a$, "C64")
```
```output
MyNOS
BASIC
NOS
BASIC
7
0
```

`MID$(a$, start, count)` takes `count` characters from `start`, or all
the rest without `count`. `INSTR` finds a text in another: the position
where it starts, or 0. `INSTR(a$, w$, start)` looks from `start` on.

## Letters and codes

```basic
PRINT UPPER$("Città"); " "; LOWER$("HELLO")
PRINT ASC("A"); " "; CHR$(66)
PRINT STRING$(10, "=")
```
```output
CITTÀ hello
65 B
==========
```

`ASC` gives the number of a character (its Unicode code point), `CHR$`
the character of a number. `STRING$(n, a$)` repeats a text.

## Comparing texts

Texts compare letter by letter, by their codes: capitals come before
small letters, as in a telephone directory of computers.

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

## Printing

`PRINT` writes its items one after the other. `;` between them adds
nothing (no space, unlike the old machines before a number); `,` moves
to the next column of 8; a `;` or `,` at the end keeps the cursor on the
row.

```basic
PRINT "a"; "b"; 1; 2
PRINT "a", "b", "c"
PRINT "no new line";
PRINT " here"
```
```output
ab12
a       b       c
no new line here
```

## Asking

`INPUT` writes a question, a `?`, and waits for a line:

```basic
INPUT "Your name"; n$
INPUT "Your age"; age
PRINT n$; " will be "; age + 1; " next year."
```
```output
Your name? ⟨type Ada⟩
Your age? ⟨type 36⟩
Ada will be 37 next year.
```

For a variable without `$`, the line must be a number; if it is not,
the machine says `Not a number, again` and asks again. Several
variables take several values, separated by commas: `INPUT "x, y"; x,
y`. Esc, while the machine waits, stops the program.
