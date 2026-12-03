# 10. Keys, time and a game

## Reading a key without waiting

`INPUT` waits for a whole line. A game needs to know which key is
pressed, now, and go on if none is: `INKEY$` gives the key typed since
it was last asked, or `""`.

```basic
PRINT "Press keys; Q to stop"
k$ = ""
WHILE k$ <> "q" AND k$ <> "Q"
  k$ = INKEY$
  IF k$ <> "" THEN PRINT ASC(k$)
END WHILE
```
```output
Press keys; Q to stop
⟨key a⟩⟨key B⟩⟨key left⟩⟨key enter⟩⟨key q⟩
97
66
29
13
113
```

Here the keys pressed were a, B (with Shift), ←, Enter and q (in this
manual, ⟨key a⟩ is a key pressed while the program runs): each code
is written as it comes.

The arrows come as the MSX gave them: `CHR$(28)` right, `CHR$(29)` left,
`CHR$(30)` up, `CHR$(31)` down; Enter is `CHR$(13)`, Backspace
`CHR$(8)`. Esc is not a key for `INKEY$`: it stops the program.

## Keys held down

`INKEY$` gives the keys *typed*: an arrow held down comes once, then,
after a pause, again and again, as the keyboard repeats it. A ship that
moves while the arrow is down asks which keys are held, now, as the
MSX's joystick: `STICK(0)` is 0 when no arrow is held, 3 for →, 7 for
←, 1 and 5 for ↑ and ↓, and 2, 4, 6, 8 for two arrows together;
`STRIG(0)` is `TRUE` while space is held.

```basic
x = 100
FOR t = 1 TO 5
  s = STICK(0)
  IF s = 3 THEN x = x + 1
  IF s = 7 THEN x = x - 1
  PRINT s; " "; x; " "; STRIG(0)
NEXT
```
```output
⟨hold right⟩3 101 FALSE
3 102 FALSE
⟨hold space⟩3 103 TRUE
⟨release right⟩0 103 TRUE
⟨release space⟩0 103 FALSE
```

Here → was held for three turns of the loop, and space from the third
(in this manual, ⟨hold right⟩ and ⟨release right⟩ are a key pressed
and let go while the program runs). A game asks once a frame, after
`FRAME`: the ship moves as long as the arrow is down, and the fire
button is space.

## Time

`TIMER` is the number of seconds since MyNOS started, exact to the
thousandth; the difference of two tells how long something took.
`WAIT s` waits `s` seconds (Esc still stops it).

```basic
t = TIMER
WAIT 0.25
PRINT TIMER - t >= 0.25
```
```output
TRUE
```

## A game: Catch

A ball falls; move the bat with the arrows and catch it. Ten balls, and
the score at the end. It is written without line numbers: type `EDIT`,
copy it in, and press F5.

```basic
' Catch: a ball falls, the bat catches it
CLS
BORDER 2
score = 0
bat = 128
FOR ball = 1 TO 10
  x = 16 + RND(224)
  FOR y = 0 TO 180 STEP 4
    ' the keys pressed since the last step
    k$ = INKEY$
    WHILE k$ <> ""
      IF k$ = CHR$(29) AND bat > 16 THEN bat = bat - 12
      IF k$ = CHR$(28) AND bat < 240 THEN bat = bat + 12
      k$ = INKEY$
    END WHILE
    CIRCLE x, y, 3, 6
    RECT bat - 16, 184, bat + 16, 188, 1, TRUE
    WAIT 0.03
    CIRCLE x, y, 3, 13
    RECT bat - 16, 184, bat + 16, 188, 13, TRUE
  NEXT
  IF ABS(x - bat) <= 18 THEN
    score = score + 1
    SOUND 880, 80
  ELSE
    SOUND 110, 200
  END IF
NEXT
LOCATE 1, 1
PRINT "Caught "; score; " of 10"
```
```output
⟨key left⟩⟨key left⟩⟨key left⟩
Caught 1 of 10
```

The balls fall at random, so a game of yours will go otherwise: this
is one where ← was pressed three times at the start, and the bat
waited there.

Ways to make it yours: a faster ball each time (`STEP 4 + ball`), a
smaller bat, a sound that changes with the score, a `PLAY` at the end.
