# 3. Numbers

## Exact numbers

The home computers kept a number in five bytes, and rounded everything
else. Ask a C64 whether 0.1 + 0.2 is 0.3, and it says no. Ask this
machine:

```basic
PRINT 0.1 + 0.2
PRINT 0.1 + 0.2 = 0.3
```
```output
0.3
TRUE
```

MyNOS BASIC keeps numbers exact for as long as it can: whole numbers as
large as you like, and fractions. A number written with a point is the
exact decimal you wrote: 0.1 is one tenth, not something near it.

```basic
PRINT 2 ^ 64
PRINT 1 / 3 + 1 / 6
PRINT (1 / 3) * 3
PRINT 1E3; " "; 2.5E-3
PRINT &HFF; " "; &B1010
```
```output
18446744073709551616
0.5
1
1000 0.0025
255 10
```

`1E3` is 1 × 10³, `&H` starts a hexadecimal number and `&B` a binary
one, as on the MSX.

## How fractions are written

A fraction whose decimals end is written in full. One whose decimals
go on for ever is written with its first ten decimals, cut, not
rounded, and `…`: the number itself stays exact.

```basic
x = 10 / 3
PRINT x
PRINT x * 3
PRINT FRAC$(x)
PRINT 1 / 8
```
```output
3.3333333333…
10
10/3
0.125
```

`FRAC$` writes a number as a fraction. `DIGITS` changes how many
decimals are shown, from 0 to 1000:

```basic
DIGITS 40
PRINT 1 / 7
DIGITS 3
PRINT 2 / 3
```
```output
0.1428571428571428571428571428571428571428…
0.666…
```

## Approximate numbers

Some answers cannot be exact: the square root of 2, π, a sine. The
machine gives them as approximate numbers, with 15 significant digits,
and marks them with `~`:

```basic
PRINT SQR(2)
PRINT SQR(9 / 4)
PRINT PI
PRINT SIN(PI / 6)
```
```output
~1.4142135623731
1.5
~3.14159265358979
~0.5
```

`SQR(9 / 4)` is exact, because 9/4 is the square of 3/2. Anything
computed from an approximate number is approximate too. `APPROX(x)`
turns an exact number into an approximate one; it is faster, when a
long computation makes fractions grow. `EXACT(x)` turns an approximate
number into the fraction it really is.

```basic
PRINT APPROX(1 / 3)
PRINT FRAC$(EXACT(APPROX(0.5)))
```
```output
~0.333333333333333
1/2
```

## Comparing

`=` compares exact values, without tolerance. So an approximate number
is rarely equal to anything; to ask whether two numbers are near,
use `CLOSE(a, b, tolerance)`:

```basic
PRINT SQR(2) ^ 2 = 2
PRINT CLOSE(SQR(2) ^ 2, 2, 1E-12)
```
```output
FALSE
TRUE
```

## Whole numbers from fractions

```basic
PRINT INT(7 / 2); " "; INT(-7 / 2)
PRINT FIX(7 / 2); " "; FIX(-7 / 2)
PRINT ROUND(7 / 2); " "; ROUND(-7 / 2)
PRINT ROUND(2 / 3, 3)
PRINT 17 \ 5; " "; 17 MOD 5; " "; -17 MOD 5
```
```output
3 -4
3 -3
4 -4
0.667
3 2 3
```

`INT` goes down to the whole number below (as on every BASIC), `FIX`
drops the decimals, `ROUND` goes to the nearest (halves away from zero)
and `ROUND(x, n)` keeps n decimals. `\` divides and keeps the whole
part, as `INT(a / b)`; `MOD` is what is left, with the sign of the
divisor.

## Random numbers

`RND(6)` is a whole number from 1 to 6, like a die; `RND` alone is an
approximate number from 0 up to 1. `RANDOMIZE 7` makes the sequence the
same each time (useful to test a game); `RANDOMIZE` alone makes it
different.

```basic
RANDOMIZE 1
a = RND(6)
RANDOMIZE 1
PRINT a = RND(6)
```
```output
TRUE
```

## When numbers go wrong

There is no infinity and no "not a number": dividing by zero, or asking
a function for something outside what it knows, stops the program.

```basic
PRINT SQR(-4)
```
```output
Out of domain in SQR at line 1
```

Exact numbers have a limit: ten thousand digits above and below the
fraction line. A computation that goes past it stops, and tells you
what to do:

```basic
x = 1
FOR i = 1 TO 100
  x = x * x + 1 / 3
NEXT
```
```output
Number too large (use APPROX) at line 3
```

With `x = APPROX(1)` in the first line, the same loop goes on with
approximate numbers, which are quick, until those too grow past what a
double can hold, and the error is `Overflow`.
