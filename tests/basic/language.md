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
