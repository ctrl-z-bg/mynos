# 15. Functions

In alphabetical order. `x` is a number, `a$` a text, `l` a list, `d` a
dictionary. Where the answer is a number, it is exact unless the
function says it is approximate (`~`).

| Function | Gives |
|---|---|
| `ABS(x)` | `x` without its sign |
| `APPROX(x)` | `x` as an approximate number |
| `ASC(a$)` | the code (Unicode) of the first character of `a$` |
| `ASK$(q$ [, seconds])` | the language model's answer to `q$` (60 seconds at most) |
| `ATN(x)` | the arc tangent, in radians (~) |
| `BITAND(a, b)`, `BITOR(a, b)`, `BITXOR(a, b)` | the bits of two whole numbers, not below 0, combined |
| `CALL(s$, r$ [, args])` | the answer of a request of a MyNOS service, as a value |
| `CHR$(n)` | the character of the code `n` |
| `CLOSE(a, b, t)` | `TRUE` if `a` and `b` differ by at most `t` |
| `COS(x)` | the cosine, `x` in radians (~) |
| `ERL` | the line of the error `CATCH` caught (0: none) |
| `ERR$` | the message of the error `CATCH` caught (`""`: none) |
| `EXACT(x)` | the fraction an approximate number is |
| `EXP(x)` | e to the `x` (~) |
| `FIX(x)` | `x` without its decimals |
| `FRAC$(x)` | `x` written as a fraction: `10/3` |
| `HAS(d, k$)` | `TRUE` if the dictionary has the key |
| `HIT(n)` | the list of the sprites whose dots touch sprite `n`'s, `[]` if none |
| `HTTP$(url$ [, body$ [, headers]])` | a page's text (GET; POST with a body); not 2xx: an error |
| `INKEY$` | the key typed since it was last asked, or `""` |
| `INSTR(a$, w$ [, start])` | where `w$` is in `a$` (from 1), or 0 |
| `INT(x)` | the whole number at or below `x` |
| `JSON(a$)` | the value a JSON text describes |
| `JSON$(x)` | `x` as JSON |
| `KEYS(d)` | the keys of a dictionary, a list of texts, in order |
| `LEFT$(a$, n)` | the first `n` characters |
| `LEN(x)` | the characters of a text, the elements of a list, the keys of a dictionary |
| `LINK [(address$)]` | a link with another machine's program, as a task's number: waited for (without an address), or reached |
| `LOG(x)` | the natural logarithm (~) |
| `LOWER$(a$)` | in small letters |
| `MID$(a$, start [, n])` | `n` characters from `start` (all the rest without `n`) |
| `PARENT` | the number of the task that started this one (0: the program) |
| `PI` | π (~) |
| `PLAY(n)` | `TRUE` while voice `n` (1 to 3) has music to play; `PLAY(0)`, any voice |
| `POINT(x, y)` | the colour of a dot, -1 outside the screen |
| `RECEIVE [(seconds)]` | the next message sent to this task, from anyone, waiting for it; with `seconds`, `NULL` past them (`RECEIVE(0)` only looks) |
| `RIGHT$(a$, n)` | the last `n` characters |
| `RND(n)` | a whole number from 1 to `n` |
| `RND` | a number from 0 up to 1 (~) |
| `ROUND(x [, n])` | the nearest whole number (halves away from 0), or `n` decimals |
| `SGN(x)` | -1, 0 or 1 |
| `SIN(x)` | the sine, `x` in radians (~) |
| `SQR(x)` | the square root: exact when it is a square |
| `STICK(n)` | the arrows held down now: 0 none, 1 up, 2 up and right, clockwise to 8 up and left; `STICK(1)`, `STICK(2)`: the MSX's joysticks, none (0) |
| `STR$(x)` | the number as `PRINT` writes it |
| `STRIG(n)` | `TRUE` while space is held down (`STRIG(0)`); 1 to 4, the joysticks' buttons: `FALSE` |
| `STRING$(n, a$)` | `a$` repeated `n` times |
| `TAN(x)` | the tangent, `x` in radians (~) |
| `TASK` | this task's number (0: the program) |
| `TIMER` | the seconds since MyNOS started, to the thousandth |
| `UPPER$(a$)` | in capitals |
| `VAL(a$)` | the number a text writes: `12`, `-0.5`, `1E3`, `&HFF`, `10/3` |
| `XSIZE`, `YSIZE` | the screen's size in dots: 256 and 192, or 512 and 384 in `SCREEN 2` |

A few of them at work:

```basic
PRINT ABS(-2.5); SGN(-2.5); FIX(-2.5); INT(-2.5); ROUND(-2.5)
PRINT BITAND(12, 10); " "; BITOR(12, 10); " "; BITXOR(12, 10)
PRINT VAL("10/4"); " "; VAL("&B101"); " "; STR$(1 / 4)
PRINT LEN([1, 2, 3]); " "; LEN({"a": 1}); " "; LEN("città")
PRINT EXP(0); " "; LOG(1); " "; ATN(1) * 4 = PI
```
```output
2.5-1-2-3-3
8 14 6
2.5 5 0.25
3 1 5
1 0 TRUE
```

`ATN(1) * 4 = PI` is `TRUE`: both are approximate, and the same double.

Errors common to them: `Type mismatch` for a value of the wrong kind,
`Out of domain in SQR` (and the others) outside what they accept,
`Not a number: "five"` from `VAL`, `No key "x"`, `Index 0 out of 1 to
3`.
