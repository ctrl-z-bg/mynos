# 12. A game for two

The old manuals ended with a game that used everything they had taught.
This one is for two players on two machines: a ship each, at the bottom
of its own screen, and the other's ship at the top. ← and → move, the
space bar fires; three hits win. It uses the sprites and `FRAME` of
chapter 8, `PLAY` of chapter 9, and `LINK` of chapter 11.

## The ships

Two patterns, one ship the right way up and the same ship upside down,
and one for the shots: a line three dots high. `HIT` says when a shot
touches a ship.

```basic
SPRITE 0, ["...#...", "..###..", "#######", "##.#.##"]
SPRITE 1, ["##.#.##", "#######", "..###..", "...#..."]
SPRITE 2, ["#", "#", "#"]
PUT SPRITE 0, 124, 180, 0, 11
PUT SPRITE 1, 125, 8, 1, 4
PUT SPRITE 2, 127, 10, 2, 15
PRINT HIT(2); HIT(0)
```
```output
[1][]
```

## Two screens, one game

Each machine draws its player at the bottom. What one machine sees at
the bottom, the other sees at the top, upside down: an object at `x, y`,
`w` dots wide and `h` high, is at `256 - w - x, 192 - h - y` on the
other screen. A ship is 7 wide and 4 high: at the bottom (y 180) on one
screen, at the top (y 8) on the other; a shot leaving a ship at y 170
appears on the other screen at y 19, and flies down.

The two machines go together, a frame at a time. In each frame, each
one:

1. reads its key, and moves its ship or fires;
2. sends the other where its ship is and whether it fired, with `SEND`;
3. waits for the other's, with `RECEIVE`, and puts the other's ship
   (and its shot, when it fired) where they are on this screen;
4. moves the shots, puts the sprites, and asks `HIT` who is hit;
5. shows the frame with `FRAME`.

Since both work out the same frame from the same two messages, they
agree on every hit without telling each other: each sees the game as
the other's mirror.

## The program

Type it with `EDIT` (no numbers needed) and save it. On one machine
`RUN` it and press Enter: it waits, and writes its address; on the
other, `RUN` it and type that address. Both ask before linking.

In this manual's examples `echo.test` is a machine that sends back what
it gets: against it, the other ship does whatever yours does, so every
shot of yours meets one of its, and the game ends even. Below the
program, a game against it: the space bar pressed three times, each
after the last hits.

```basic
' Duel: a ship each, on two machines; three hits win
FUNCTION TOUCHES(a, b)
  FOR EACH n IN HIT(a)
    IF n = b THEN RETURN TRUE
  NEXT
  RETURN FALSE
END FUNCTION
INPUT "Address of the other (empty: wait)"; a$
IF a$ = "" THEN other = LINK ELSE other = LINK(a$)
SPRITE 0, ["...#...", "..###..", "#######", "##.#.##"]
SPRITE 1, ["##.#.##", "#######", "..###..", "...#..."]
SPRITE 2, ["#", "#", "#"]
CLS
me = 0 : you = 0
x = 124
sy = -1 : oy = -1
WHILE me < 3 AND you < 3
  ' my move
  k$ = INKEY$
  IF k$ = CHR$(29) AND x > 0 THEN x = x - 4
  IF k$ = CHR$(28) AND x < 248 THEN x = x + 4
  fire = k$ = " " AND sy < 0
  IF fire THEN
    sy = 170 : sx = x + 3
    PLAY "", "O6 L32 C", ""
  END IF
  ' the other's, as it sent it: upside down on this screen
  SEND other, {"x": x, "fire": fire}
  m = RECEIVE
  ox = 249 - m.x
  IF m.fire AND oy < 0 THEN oy = 19 : osx = 252 - m.x
  ' the shots fly
  IF sy >= 0 THEN sy = sy - 4
  IF oy >= 0 THEN oy = oy + 4
  PUT SPRITE 0, x, 180, 0, 11
  PUT SPRITE 1, ox, 8, 1, 4
  IF sy >= 0 THEN PUT SPRITE 2, sx, sy, 2, 15 ELSE PUT SPRITE 2, OFF
  IF oy >= 0 AND oy < 192 THEN PUT SPRITE 3, osx, oy, 2, 6 ELSE PUT SPRITE 3, OFF : oy = -1
  ' who is hit
  hit_you = sy >= 0 AND TOUCHES(2, 1)
  hit_me = oy >= 0 AND TOUCHES(3, 0)
  IF hit_you THEN me = me + 1 : sy = -1 : PUT SPRITE 2, OFF
  IF hit_me THEN you = you + 1 : oy = -1 : PUT SPRITE 3, OFF
  IF hit_you OR hit_me THEN
    PLAY "X2 Y10 S0 M800 C8"
    LOCATE 1, 12
    IF hit_you AND hit_me THEN
      PRINT "Both hit: ";
    ELSEIF hit_you THEN
      PRINT "A hit!    ";
    ELSE
      PRINT "Hit...    ";
    END IF
    PRINT me; " - "; you
  END IF
  FRAME
WEND
FRAME OFF
IF me > you THEN PRINT "You win"
IF me < you THEN PRINT "You lose"
IF me = you THEN PRINT "Even"
```
```output
Address of the other (empty: wait)? ⟨type echo.test⟩
Allow the program to link with echo.test? (Y/N/A) ⟨type Y⟩
⟨key space⟩
Both hit: 1 - 1
⟨key space⟩
Both hit: 2 - 2
⟨key space⟩
Both hit: 3 - 3
Even
```

## How it works

- `TOUCHES(a, b)` looks for sprite `b` in `HIT(a)`'s list: a shot may
  touch the other shot too, and that is not a hit.
- `fire = k$ = " " AND sy < 0`: a comparison is a value, `TRUE` or
  `FALSE`, and goes into a variable as any value. A ship fires only when
  its last shot is gone.
- The message is a dictionary, `{"x": x, "fire": fire}`: `m.x` and
  `m.fire` read it on the other side.
- `RECEIVE` waits for the other machine: the two go at the pace of the
  slower, and `FRAME` gives both 50 frames a second.
- `PLAY "", "O6 L32 C", ""` fires on the second voice, and the hits
  explode on the first, with noise (`X2`): the two do not cut each
  other.
- When the other program ends, `RECEIVE` gives `Link lost`, and the
  game stops there with that error.

## Make it yours

- Shots that go faster (`sy - 6`), or two at once.
- A score at the top of the screen (`LOCATE`), in colours.
- A third voice playing a tune while the game goes on (`PLAY "", "", …`
  at the start, and again when it ends: `PLAY(3)` says when).
- Stars behind: `PSET`s in the picture, which the sprites fly over
  without touching.
- `TRY … CATCH` around `RECEIVE`, to say `The other left` and end
  kindly.
