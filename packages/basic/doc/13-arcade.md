# 13. Two games from the arcades

The arcades of the early 1980s had two kinds of game that everyone
knew: a swarm coming down at your ship, and a maze where you eat dots
while something hunts you. MyNOS BASIC comes with one of each, of its
own (its own names, figures, mazes and tunes), in
`/usr/local/pkg/basic/games`: `swarm.bas` and `maze.bas`. Play them first:

```
RUN "/usr/local/pkg/basic/games/swarm"
RUN "/usr/local/pkg/basic/games/maze"
```

or, from MyNOS's shell, `basic /usr/local/pkg/basic/games/swarm.bas`. Esc
stops them, and `LIST` shows them. This chapter gives Swarm whole, to
read and to type, and Maze by its ideas: how a maze is written as text,
and how the four sparks choose their way. They use the keys held of
chapter 10, the sprites, `HIT` and `FRAME` of chapter 8, and the three
voices of chapter 9.

## Swarm

Twenty-four aliens in three rows march from side to side, and come down
a row at each edge; now and then one leaves the swarm and dives at you.
Hold ← and → to move, space to fire; a diving alien is worth double,
the ship that crosses the top now and then more. The fewer the aliens,
the faster the swarm; when it is gone, a new one comes, lower.

```basic
' Swarm: a swarm of 24 comes down, and some dive at you.
' Hold the arrows to move, space to fire. MyNOS BASIC's own game, in
' the genre of the fixed-screen shooters (packages/basic/games).
'
' The sprites: 0 the ship, 1 its shot, 2 to 4 the bombs, 5 the bonus
' ship, 6 to 29 the swarm (alien i is sprite 5 + i), 30 a blast.
FUNCTION AX(i)
  GLOBAL fx
  RETURN fx + ((i - 1) MOD 8) * 24
END FUNCTION
FUNCTION AY(i)
  GLOBAL fy
  RETURN fy + ((i - 1) \ 8) * 16
END FUNCTION
' a living alien, at random
FUNCTION ANYONE()
  GLOBAL alive
  i = RND(24)
  WHILE NOT alive[i]
    i = i MOD 24 + 1
  WEND
  RETURN i
END FUNCTION
' the living columns' ends, and the lowest living row
SUB EDGES
  GLOBAL alive, lo, hi, low
  lo = 7 : hi = 0 : low = 0
  FOR i = 1 TO 24
    IF alive[i] THEN
      c = (i - 1) MOD 8
      IF c < lo THEN lo = c
      IF c > hi THEN hi = c
      IF (i - 1) \ 8 > low THEN low = (i - 1) \ 8
    END IF
  NEXT
END SUB
SUB SHOWSCORE
  GLOBAL score, lives, wave
  LOCATE 1, 1
  COLOR 1
  PRINT "SCORE "; RIGHT$("00000" + STR$(score), 6);
  PRINT "  WAVE "; wave; "  LIVES "; lives; " ";
END SUB

SCREEN 1
BORDER 0
COLOR 1, 0
' the figures
SPRITE 0, ["...##...", "...##...", ".######.", "########", "##.##.##"]
SPRITE 1, ["#", "#", "#", "#"]
SPRITE 2, [".#", "#.", ".#", "#."]
SPRITE 3, ["#..#..#", ".#.#.#.", "..###..", "###.###", "..###..", ".#.#.#.", "#..#..#"]
SPRITE 4, ["...####...", ".########.", "##.##.##.#", ".#..##..#."]
SPRITE 10, ["..####..", ".######.", "##.##.##", "########", ".#.##.#.", "#......#"]
SPRITE 11, ["..####..", ".######.", "##.##.##", "########", "#.#..#.#", ".#....#."]
SPRITE 12, ["...##...", "..####..", ".#.##.#.", "########", "#.#..#.#", "#.#..#.#"]
SPRITE 13, ["...##...", "..####..", ".#.##.#.", "########", ".#.##.#.", "#..##..#"]
SPRITE 14, [".##..##.", "########", "##.##.##", "########", ".##..##.", "##....##"]
SPRITE 15, [".##..##.", "########", "##.##.##", "########", "##.##.##", "..#..#.."]
colours = [15, 9, 11]
points = [30, 20, 10]
march = ["E", "C", "D", "C"]
best = 0

WHILE TRUE
  ' the title, until space
  CLS
  FOR i = 1 TO 60
    PSET RND(256) - 1, 16 + RND(168), 2 + RND(2)
  NEXT
  COLOR 6
  LOCATE 13, 8 : PRINT "S W A R M"
  COLOR 3
  LOCATE 6, 12 : PRINT "Hold the arrows to move,"
  LOCATE 9, 13 : PRINT "space to fire."
  LOCATE 7, 16 : PRINT "Diving aliens: double."
  IF best > 0 THEN LOCATE 10, 18 : PRINT "Best "; best
  COLOR 1
  LOCATE 3, 21 : PRINT "Space to start, Esc to stop"
  WHILE STRIG(0) : FRAME : WEND
  WHILE NOT STRIG(0) : FRAME : WEND
  WHILE STRIG(0) : FRAME : WEND
  CLS
  FOR i = 1 TO 60
    PSET RND(256) - 1, 16 + RND(168), 2 + RND(2)
  NEXT
  LINE 0, 186, 255, 186, 8

  score = 0 : lives = 3 : wave = 0
  over = FALSE
  WHILE NOT over
    ' a new swarm
    wave = wave + 1
    DIM alive(24)
    FOR i = 1 TO 24 : alive[i] = TRUE : NEXT
    remain = 24
    EDGES
    fx = 40 : fy = 24 + 8 * ((wave - 1) MOD 5)
    way = 1 : pose = 0 : tick = 0 : beat = 0
    px = 124 : sy = -1 : d = 0 : bonus = -100 : blast = 0
    by = [-1, -1, -1] : bx = [0, 0, 0]
    FOR n = 1 TO 5 : PUT SPRITE n, OFF : NEXT
    PUT SPRITE 30, OFF
    SHOWSCORE
    FRAME
    WHILE remain > 0 AND NOT over
      ' the ship: as long as the arrows are held
      s = STICK(0)
      IF s >= 6 AND px > 0 THEN px = px - 3
      IF s >= 2 AND s <= 4 AND px < 248 THEN px = px + 3
      PUT SPRITE 0, px, 176, 0, 6
      IF sy < 0 AND STRIG(0) THEN
        sy = 170 : sx = px + 3
        PLAY "", "T255 O6 L64 V9 C < G", ""
      END IF
      IF sy >= 0 THEN
        sy = sy - 6
        IF sy < 8 THEN sy = -1 : PUT SPRITE 1, OFF ELSE PUT SPRITE 1, sx, sy, 1, 1
      END IF

      ' the swarm's beat: faster as it thins out
      tick = tick + 1
      IF tick >= 2 + remain \ 3 - (wave - 1) \ 2 THEN
        tick = 0
        IF fx + way * 4 + lo * 24 < 0 OR fx + way * 4 + hi * 24 + 8 > 256 THEN
          fy = fy + 8 : way = -way
        ELSE
          fx = fx + way * 4
        END IF
        pose = 1 - pose
        FOR i = 1 TO 24
          IF alive[i] AND i <> d THEN PUT SPRITE 5 + i, AX(i), AY(i), 10 + 2 * ((i - 1) \ 8) + pose, colours[(i - 1) \ 8 + 1]
        NEXT
        beat = beat MOD 4 + 1
        IF NOT PLAY(1) THEN PLAY "T255 O2 L32 V12 " + march[beat], "", ""
        IF fy + low * 16 + 8 >= 176 THEN over = TRUE
      END IF

      ' a diver leaves the swarm, comes down towards the ship, and goes back
      IF d = 0 AND RND(150 - 10 * ((wave - 1) MOD 8 + 1)) = 1 THEN
        d = ANYONE() : dx = AX(d) : dy = AY(d)
      END IF
      IF d > 0 THEN
        dy = dy + 2
        IF dx < px THEN dx = dx + 1 ELSE dx = dx - 1
        IF dy > 192 THEN
          d = 0
        ELSE
          PUT SPRITE 5 + d, dx, dy, 10 + 2 * ((d - 1) \ 8) + pose, colours[(d - 1) \ 8 + 1]
        END IF
      END IF

      ' the bombs
      FOR b = 1 TO 3
        IF by[b] < 0 AND RND(40) = 1 THEN
          a = ANYONE()
          bx[b] = AX(a) + 3 : by[b] = AY(a) + 8
        END IF
        IF by[b] >= 0 THEN
          by[b] = by[b] + 3
          IF by[b] > 184 THEN by[b] = -1 : PUT SPRITE 1 + b, OFF ELSE PUT SPRITE 1 + b, bx[b], by[b], 2, 5
        END IF
      NEXT

      ' the bonus ship, now and then, across the top
      IF bonus < -16 AND RND(600) = 1 THEN bonus = 256
      IF bonus >= -16 THEN
        bonus = bonus - 2
        IF bonus < -16 THEN PUT SPRITE 5, OFF ELSE PUT SPRITE 5, bonus, 10, 4, 14
      END IF

      ' what the shot struck
      IF sy >= 0 THEN
        FOR EACH n IN HIT(1)
          IF n >= 6 AND n <= 29 AND sy >= 0 THEN
            i = n - 5
            IF alive[i] THEN
              alive[i] = FALSE : remain = remain - 1
              gain = points[(i - 1) \ 8 + 1]
              IF i = d THEN gain = gain * 2 : d = 0
              score = score + gain
              PUT SPRITE n, OFF
              PUT SPRITE 30, sx - 3, sy - 4, 3, 6 : blast = 8
              sy = -1 : PUT SPRITE 1, OFF
              PLAY "", "", "X2 Y6 S0 M400 C16"
              EDGES
              SHOWSCORE
            END IF
          ELSEIF n = 5 AND sy >= 0 THEN
            gain = 50 * RND(6)
            score = score + gain
            PUT SPRITE 5, OFF : bonus = -100
            PUT SPRITE 30, sx - 3, sy - 4, 3, 14 : blast = 20
            sy = -1 : PUT SPRITE 1, OFF
            PLAY "", "", "T200 O6 L32 V12 C E G > C"
            SHOWSCORE
          ELSEIF n >= 2 AND n <= 4 AND sy >= 0 THEN
            ' a shot meets a bomb: both go
            by[n - 1] = -1 : PUT SPRITE n, OFF
            sy = -1 : PUT SPRITE 1, OFF
          END IF
        NEXT
      END IF
      IF blast > 0 THEN
        blast = blast - 1
        IF blast = 0 THEN PUT SPRITE 30, OFF
      END IF

      ' what struck the ship: a bomb, or a diver
      struck = FALSE
      FOR EACH n IN HIT(0)
        IF n >= 2 AND n <= 4 THEN struck = TRUE
        IF d > 0 AND n = 5 + d THEN struck = TRUE
      NEXT
      IF struck THEN
        lives = lives - 1
        PUT SPRITE 0, px - 1, 174, 3, 4
        PLAY "", "", "X2 Y20 S0 M3000 C2"
        FOR n = 1 TO 4 : PUT SPRITE n, OFF : NEXT
        by = [-1, -1, -1] : sy = -1
        IF d > 0 THEN PUT SPRITE 5 + d, OFF : d = 0
        SHOWSCORE
        FOR t = 1 TO 75 : FRAME : NEXT
        IF lives = 0 THEN over = TRUE
      END IF
      FRAME
    WEND
    IF remain = 0 THEN
      PLAY "T180 O5 L16 C E G > C", "T180 O4 L16 E G > C E", ""
      FOR t = 1 TO 60 : FRAME : NEXT
    END IF
  WEND

  ' the end
  FOR n = 0 TO 30 : PUT SPRITE n, OFF : NEXT
  IF score > best THEN best = score
  COLOR 4
  LOCATE 12, 10 : PRINT "GAME  OVER"
  PLAY "T120 O4 L8 G F E D C2", "T120 O3 L8 E D C < B > C2", ""
  FOR t = 1 TO 100 : FRAME : NEXT
WEND
```
```output
S W A R M
Hold the arrows to move,
space to fire.
Diving aliens: double.
Space to start, Esc to stop
⟨hold space⟩⟨release space⟩⟨hold space⟩⟨release space⟩⟨hold space⟩
SCORE 000000  WAVE 1  LIVES 3 SCORE 000020  WAVE 1  LIVES 3 SCORE 000030  WAVE 1  LIVES 3 SCORE 000040  WAVE 1  LIVES 3 ⟨Esc⟩
Break at line 9
```

Above, a game in this manual: space pressed and let go at the title,
then held, the ship still in the middle, firing straight up; Esc after
the third alien hit. Each hit writes the score again at the top: its
`PRINT`s end with `;`, so they follow one another here, where on the
screen `LOCATE` puts each over the last.

## How Swarm works

- **The sprites.** Each thing on the screen has its sprite, by number:
  0 the ship, 1 its shot, 2 to 4 the bombs, 5 the bonus ship, 6 to 29
  the aliens (alien `i` is sprite `5 + i`), 30 a blast. The lower
  number is above: the ship over a bomb, a blast under all.
- **The swarm** is not 24 positions but one, `fx, fy`, its top left
  corner: `AX(i)` and `AY(i)` work out where alien `i` is, column
  `(i - 1) MOD 8`, row `(i - 1) \ 8`. Moving the swarm is moving one
  point; `alive` says who is still there, and `EDGES` where the living
  columns end, so that the swarm turns at the screen's edge whatever
  columns are left.
- **The pace.** The swarm steps once every `2 + remain \ 3` frames (less
  at later waves): every 10 frames with 24 aliens, every 2 with the last
  ones. At each step every alien is put again, in its other pose, and
  the march plays one note on the first voice, unless the last one is
  still playing (`PLAY(1)`).
- **The keys held.** `STICK(0)` is read once a frame: 6, 7 or 8 have ←
  in them, 2, 3 or 4 have →; `STRIG(0)` fires while space is down, when
  the last shot is gone.
- **The hits.** `HIT(1)` lists what the shot touches: an alien, the
  bonus ship or a bomb (shot and bomb both go). `HIT(0)` lists what
  touches the ship: a bomb, or the diving alien.
- **The sound.** The march on the first voice, the shots on the second,
  the explosions on the third, with noise (`X2`): none cuts the others.
- **`FRAME`**, once at the end of each turn of the loop, shows the
  frame and waits for the next: the game goes at 50 frames a second on
  any machine fast enough, and nothing flickers.

## Make it yours

- Four rows instead of three: `alive` of 32, and the sprites are
  enough only without the bombs (or with two).
- Shields: blocks drawn with `RECT` in the picture, which a shot or a
  bomb wears away with `PRESET` where `POINT` says they hit.
- Bombs that aim at the ship: `bx[b]` moving towards `px` as they fall.
- A tune at the start of a wave, on the three voices.

## Maze: a maze written as text

In Maze, a little robot eats every dot of a maze while four sparks hunt
it; a big dot turns the sparks blue for a while, and then the robot can
catch them. The arrows send the robot, and it goes on that way until a
wall: a turn can be asked for before the crossing, and it is taken
there.

The maze is in the program as its rows of text, in `DATA`: `#` a wall,
`.` a dot, `o` a big dot, `-` the sparks' door, `H` their home, a space
a way without a dot. Change a row, and the maze changes. At the start
of each level the program reads the rows into a list of lists of
numbers, one for each tile, as this smaller maze shows:

```basic
maze = []
READ k$
WHILE k$ <> "end"
  APPEND maze, k$
  READ k$
WEND
DATA "#######"
DATA "#o...o#"
DATA "#.#.#.#"
DATA "#.....#"
DATA "#######"
DATA "end"
g = []
dots = 0
FOR r = 1 TO LEN(maze)
  row = []
  FOR c = 1 TO LEN(maze[r])
    t = INSTR("#.o", MID$(maze[r], c, 1))
    APPEND row, t
    IF t >= 2 THEN dots = dots + 1
  NEXT
  APPEND g, row
NEXT
PRINT g[2]
PRINT dots; " dots"
```
```output
[1, 3, 2, 2, 2, 3, 1]
13 dots
```

`INSTR` turns a character into a number (1 a wall, 2 a dot, 3 a big
dot, 0 anything else), and `g[r][c]` is the tile at row `r`, column
`c`. When the robot eats a dot, `g[r][c] = 0`, and `DRAWTILE` draws the
tile again, empty.

## How a spark chooses

Everything moves a dot at a time, and a tile is 8 dots: a robot or a
spark decides only when it is on a tile exactly, at a crossing or not.
There a spark looks at the ways open, all but the one back where it came
from, and takes the one that brings it nearest its *target*, a tile:
straight line, measured as the squares of the rows and the columns
apart. Here are Maze's own functions, on the small maze, with a spark
at row 4, column 2, going right, and its target at row 2, column 6:

```basic
FUNCTION TILE(r, c)
  GLOBAL g, rows, cols
  IF r < 1 OR r > rows THEN RETURN 1
  RETURN g[r][(c - 1 + cols) MOD cols + 1]
END FUNCTION
FUNCTION OPEN(r, c, w, spark)
  GLOBAL wx, wy
  IF w = 0 THEN RETURN FALSE
  t = TILE(r + wy[w], c + wx[w])
  IF t = 1 THEN RETURN FALSE
  IF t = 4 OR t = 5 THEN RETURN spark AND (w = 1 OR t = 5)
  RETURN TRUE
END FUNCTION
FUNCTION MAX(a, b)
  IF a > b THEN RETURN a
  RETURN b
END FUNCTION
FUNCTION BACK(w)
  IF w = 0 THEN RETURN 0
  RETURN (w + 3) MOD 8 + 1
END FUNCTION
FUNCTION CHOOSE(r, c, w, tr, tc, wander)
  GLOBAL wx, wy
  best = 0 : bestd = 0
  FOR EACH v IN [1, 7, 5, 3]
    IF v <> BACK(w) AND OPEN(r, c, v, TRUE) THEN
      IF wander THEN
        dist = RND(100)
      ELSE
        dist = (r + wy[v] - tr) ^ 2 + (c + wx[v] - tc) ^ 2
      END IF
      IF best = 0 OR dist < bestd THEN best = v : bestd = dist
    END IF
  NEXT
  IF best = 0 THEN best = BACK(w)
  RETURN best
END FUNCTION
DIM g(5)
g[1] = [1, 1, 1, 1, 1, 1, 1]
g[2] = [1, 3, 2, 2, 2, 3, 1]
g[3] = [1, 2, 1, 2, 1, 2, 1]
g[4] = [1, 2, 2, 2, 2, 2, 1]
g[5] = [1, 1, 1, 1, 1, 1, 1]
rows = 5 : cols = 7
wx = [0, 0, 1, 0, 0, 0, -1, 0]
wy = [-1, 0, 0, 0, 1, 0, 0, 0]
r = 4 : c = 2 : w = 3
FOR stepno = 1 TO 6
  w = CHOOSE(r, c, w, 2, 6, FALSE)
  r = r + wy[w] : c = c + wx[w]
  PRINT w; " to "; r; ","; c
NEXT
```
```output
3 to 4,3
3 to 4,4
1 to 3,4
1 to 2,4
3 to 2,5
3 to 2,6
```

The ways are `STICK`'s numbers: 1 up, 3 right, 5 down, 7 left. The
spark goes right along row 4, up at column 4, then right on row 2 to
the target. In the game it goes on from there: a spark never stops, and
turns back only where its way ends. The four sparks differ only in
their targets:

- the red one's is the robot's tile: it follows;
- the green one's is four tiles ahead of the robot, the way it goes: it
  cuts it off;
- the blue one wanders: at each crossing a way at random (`CHOOSE`'s
  last argument, `TRUE`, which blue sparks use too);
- the orange one comes straight at the robot from afar, but near it
  goes back to its corner;

and now and then, for a few seconds, each goes to its own corner, which
gives the robot time to breathe. At home, their target is the tile above
the door, and `OPEN` lets them through the door upwards only.

## Make it yours

- A maze of your own: change the `DATA` rows, keeping them the same
  length (28 fit the screen) and `"end"` after them.
- A fifth spark, with a target of its own: a sprite is free (7), and
  its colour, home and corner go in `hue`, `homec`, `homer` and
  `corner`.
- A bonus that appears in the middle for a while, worth more at each
  level.
- The sparks faster at each level: the `7 - level` in `moves`.
