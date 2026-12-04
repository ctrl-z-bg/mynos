' Maze: a little robot eats every dot of the maze, and four sparks hunt
' it, each in its own way. The arrows send it, and it goes on that way
' until a wall; a big dot turns the sparks blue for a while, and then
' they can be caught. MyNOS BASIC's own game, in the genre of the maze
' chases (packages/basic/games).
'
' The maze is written below as its rows: # a wall, . a dot, o a big
' dot, - the sparks' door, H their home, a space a way without a dot.
' Change it: the program reads it as it is (the rows the same length,
' "end" after the last).
'
' Positions are in dots from the maze's corner; a tile is 8 dots. The
' ways are STICK's numbers: 1 up, 3 right, 5 down, 7 left.
maze = []
READ k$
WHILE k$ <> "end"
  APPEND maze, k$
  READ k$
WEND
DATA "############################"
DATA "#o....#..............#....o#"
DATA "#.##..#.#####..#####.#..##.#"
DATA "#..........................#"
DATA "#.##.#.###.######.###.#.##.#"
DATA "#....#...#........#...#....#"
DATA "####.###.#.######.#.###.####"
DATA "####.#................#.####"
DATA "    ...#####----#####...    "
DATA "####.#.#HHHHHHHHHHHH#.#.####"
DATA "####.#.##############.#.####"
DATA "####.#................#.####"
DATA "#......##.###..###.##......#"
DATA "#.##.#.##.###..###.##.#.##.#"
DATA "#o.#.#................#.#.o#"
DATA "##.#.#.#####.##.#####.#.#.##"
DATA "#....#...#........#...#....#"
DATA "#.######.#.######.#.######.#"
DATA "#..........................#"
DATA "############################"
DATA "end"
rows = LEN(maze) : cols = LEN(maze[1])
ox = (256 - 8 * cols) \ 2 : oy = 8
' a way's steps, by its number
wx = [0, 0, 1, 0, 0, 0, -1, 0]
wy = [-1, 0, 0, 0, 1, 0, 0, 0]

' what a tile is: 1 a wall, 2 a dot, 3 a big dot, 4 the door, 5 home,
' 0 free; outside, left and right, the maze goes round (the tunnel)
FUNCTION TILE(r, c)
  GLOBAL g, rows, cols
  IF r < 1 OR r > rows THEN RETURN 1
  RETURN g[r][(c - 1 + cols) MOD cols + 1]
END FUNCTION
' whether the robot (spark FALSE) or a spark may go from tile r, c the
' way w: the sparks through their door, upwards only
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
' a spark at a crossing: of the ways open, not back where it came from,
' the one nearest its target; or any, when it is blue or wanders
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
SUB DRAWTILE(r, c)
  GLOBAL g, ox, oy
  x = ox + (c - 1) * 8 : y = oy + (r - 1) * 8
  t = g[r][c]
  RECT x, y, x + 7, y + 7, 0, TRUE
  IF t = 1 THEN RECT x, y, x + 7, y + 7, 12, TRUE : RECT x + 1, y + 1, x + 6, y + 6, 13, TRUE
  IF t = 2 THEN RECT x + 3, y + 3, x + 4, y + 4, 15, TRUE
  IF t = 3 THEN CIRCLE x + 3, y + 3, 2, 6 : PAINT x + 3, y + 3, 6
  IF t = 4 THEN LINE x, y + 4, x + 7, y + 4, 15
END SUB
SUB STATUS
  GLOBAL score, lives, level, best
  COLOR 1
  LOCATE 1, 1
  PRINT "SCORE "; RIGHT$("00000" + STR$(score), 6); "   LEVEL "; level;
  LOCATE 1, 23
  PRINT "BEST "; RIGHT$("00000" + STR$(best), 6);
  ' the robots to come
  FOR i = 1 TO 2
    IF i < lives THEN PUT SPRITE 4 + i, 212 + 12 * i, 176, 0, 6 ELSE PUT SPRITE 4 + i, OFF
  NEXT
END SUB

SCREEN 1
BORDER 0
COLOR 1, 0
' the robot, two steps; a spark, two flickers; a blue one
SPRITE 0, ["...##...", "..####..", ".#.##.#.", ".######.", "##.##.##", "#.####.#", "..#..#..", ".##..##."]
SPRITE 1, ["...##...", "..####..", ".#.##.#.", ".######.", "##.##.##", "#.####.#", ".#....#.", ".##..##."]
SPRITE 2, ["#..#..#.", ".#.#.#..", "..###...", "####.###", "..###...", ".#.#.#..", "#..#..#.", "........"]
SPRITE 3, ["...#....", "#..#..#.", ".#####..", "..#.#...", ".#####..", "#..#..#.", "...#....", "........"]
SPRITE 4, ["..###...", ".#####..", "##.#.##.", "#######.", "#.#.#.#.", ".#####..", "..###...", "........"]
' the sparks: their colours, their homes, and when they leave home
hue = [4, 9, 11, 5]
homec = [14, 11, 14, 17]
homer = [8, 10, 10, 10]
corner = [[1, 28], [1, 1], [20, 28], [20, 1]]
best = 0

WHILE TRUE
  ' the title
  CLS
  FOR n = 0 TO 6 : PUT SPRITE n, OFF : NEXT
  COLOR 6 : LOCATE 13, 6 : PRINT "M A Z E"
  COLOR 3
  LOCATE 4, 9 : PRINT "Eat every dot. The arrows"
  LOCATE 4, 10 : PRINT "send the robot; it goes on"
  LOCATE 4, 11 : PRINT "that way until a wall."
  LOCATE 4, 13 : PRINT "A big dot turns the sparks"
  LOCATE 4, 14 : PRINT "blue: then catch them."
  PUT SPRITE 1, 92, 128, 2, 4 : PUT SPRITE 2, 112, 128, 2, 9
  PUT SPRITE 3, 132, 128, 2, 11 : PUT SPRITE 4, 152, 128, 2, 5
  IF best > 0 THEN COLOR 1 : LOCATE 12, 19 : PRINT "Best "; best
  COLOR 1 : LOCATE 6, 21 : PRINT "Space to start, Esc to stop"
  WHILE STRIG(0) : FRAME : WEND
  WHILE NOT STRIG(0) : FRAME : WEND
  WHILE STRIG(0) : FRAME : WEND
  FOR n = 1 TO 4 : PUT SPRITE n, OFF : NEXT

  score = 0 : lives = 3 : level = 0
  WHILE lives > 0
    ' a new maze, full of dots
    level = level + 1
    CLS
    g = []
    dots = 0
    FOR r = 1 TO rows
      row = []
      FOR c = 1 TO cols
        k$ = MID$(maze[r], c, 1)
        t = INSTR("#.o-H", k$)
        APPEND row, t
        IF t = 2 OR t = 3 THEN dots = dots + 1
      NEXT
      APPEND g, row
    NEXT
    FOR r = 1 TO rows
      FOR c = 1 TO cols
        IF g[r][c] > 0 THEN DRAWTILE r, c
      NEXT
    NEXT
    STATUS
    PLAY "T160 O5 L16 C E G E C E G > C8", "T160 O3 L8 C G C G C4", ""
    WHILE dots > 0 AND lives > 0
      ' the robot and the sparks, at their starts
      px = 13 * 8 : py = 14 * 8 : pw = 7 : want = 7
      sx = [] : sy = [] : sw = [] : out = [] : blue = [FALSE, FALSE, FALSE, FALSE]
      FOR n = 1 TO 4
        APPEND sx, (homec[n] - 1) * 8 : APPEND sy, (homer[n] - 1) * 8
        APPEND sw, 1 : APPEND out, 50 * 4 * (n - 1)
      NEXT
      fright = 0 : caught = 0 : frames = 0
      FOR t = 1 TO 100
        PUT SPRITE 0, ox + px, oy + py, 0, 6
        FOR n = 1 TO 4 : PUT SPRITE n, ox + sx[n], oy + sy[n], 2, hue[n] : NEXT
        FRAME
      NEXT
      alive = TRUE
      WHILE alive AND dots > 0
        frames = frames + 1
        ' the robot: where the arrows send it
        s = STICK(0)
        IF s = 1 OR s = 3 OR s = 5 OR s = 7 THEN want = s
        IF want = BACK(pw) THEN pw = want
        IF px MOD 8 = 0 AND py MOD 8 = 0 THEN
          r = py \ 8 + 1 : c = px \ 8 + 1
          ' what it finds on its tile
          t = TILE(r, c)
          IF t = 2 OR t = 3 THEN
            g[r][(c - 1 + cols) MOD cols + 1] = 0
            DRAWTILE r, (c - 1 + cols) MOD cols + 1
            dots = dots - 1
            IF t = 2 THEN
              score = score + 10
              IF NOT PLAY(1) THEN PLAY "T255 O5 L64 V10 E G", "", ""
            ELSE
              score = score + 50
              fright = 50 * MAX(2, 8 - level) : caught = 0
              FOR n = 1 TO 4
                IF out[n] <= 0 THEN blue[n] = TRUE : sw[n] = BACK(sw[n])
              NEXT
              PLAY "", "T255 O4 L32 V12 C G C G > C", ""
            END IF
            STATUS
          END IF
          IF OPEN(r, c, want, FALSE) THEN pw = want
          IF NOT OPEN(r, c, pw, FALSE) THEN pw = 0
        END IF
        IF pw > 0 THEN
          px = px + wx[pw] : py = py + wy[pw]
          IF px < -4 THEN px = px + 8 * cols
          IF px > 8 * cols - 4 THEN px = px - 8 * cols
        END IF
        PUT SPRITE 0, ox + px, oy + py, (frames \ 6) MOD 2, 6

        ' the sparks
        IF fright > 0 THEN
          fright = fright - 1
          IF fright = 0 THEN blue = [FALSE, FALSE, FALSE, FALSE]
        END IF
        pr = py \ 8 + 1 : pc = px \ 8 + 1
        FOR n = 1 TO 4
          IF out[n] > 0 THEN
            ' still at home
            out[n] = out[n] - 1
            PUT SPRITE n, ox + sx[n], oy + sy[n], 2 + (frames \ 8) MOD 2, hue[n]
          ELSE
            ' slower than the robot, and slower still when blue
            moves = frames MOD MAX(3, 7 - level) <> 0
            IF blue[n] THEN moves = frames MOD 2 = 0
            IF moves THEN
              IF sx[n] MOD 8 = 0 AND sy[n] MOD 8 = 0 THEN
                r = sy[n] \ 8 + 1 : c = sx[n] \ 8 + 1
                ' each its own way: straight at the robot; where it is
                ' going; anywhere; at it from afar, home when near
                IF TILE(r, c) >= 4 THEN
                  tr = 8 : tc = 14
                ELSEIF n = 1 THEN
                  tr = pr : tc = pc
                ELSEIF n = 2 THEN
                  tr = pr + 4 * wy[MAX(pw, 1)] : tc = pc + 4 * wx[MAX(pw, 1)]
                ELSEIF n = 4 AND (r - pr) ^ 2 + (c - pc) ^ 2 < 64 THEN
                  tr = corner[4][1] : tc = corner[4][2]
                ELSE
                  tr = pr : tc = pc
                END IF
                ' and now and then each goes back to its corner a while
                IF (frames \ 50) MOD 25 >= 20 AND TILE(r, c) < 4 THEN tr = corner[n][1] : tc = corner[n][2]
                sw[n] = CHOOSE(r, c, sw[n], tr, tc, blue[n] OR (n = 3 AND TILE(r, c) < 4))
              END IF
              sx[n] = sx[n] + wx[sw[n]] : sy[n] = sy[n] + wy[sw[n]]
              IF sx[n] < -4 THEN sx[n] = sx[n] + 8 * cols
              IF sx[n] > 8 * cols - 4 THEN sx[n] = sx[n] - 8 * cols
            END IF
            IF blue[n] THEN
              IF fright < 100 AND (frames \ 8) MOD 2 = 0 THEN colour = 1 ELSE colour = 12
              PUT SPRITE n, ox + sx[n], oy + sy[n], 4, colour
            ELSE
              PUT SPRITE n, ox + sx[n], oy + sy[n], 2 + (frames \ 4) MOD 2, hue[n]
            END IF
          END IF
        NEXT

        ' who meets whom
        FOR EACH n IN HIT(0)
          IF n >= 1 AND n <= 4 AND alive THEN
            IF blue[n] THEN
              ' caught: back home, a while
              caught = caught + 1
              score = score + 100 * 2 ^ caught
              blue[n] = FALSE
              sx[n] = (homec[n] - 1) * 8 : sy[n] = (homer[n] - 1) * 8 : sw[n] = 1 : out[n] = 150
              PLAY "", "", "T255 O5 L64 V12 C E G > C E G"
              STATUS
            ELSEIF out[n] <= 0 THEN
              alive = FALSE
            END IF
          END IF
        NEXT
        FRAME
      WEND
      IF NOT alive THEN
        ' caught by a spark
        lives = lives - 1
        PLAY "T200 O5 L16 B A G F E D C", "", "X2 Y24 S0 M6000 C4"
        FOR t = 1 TO 40
          PUT SPRITE 0, ox + px, oy + py, 0, 4 + (t \ 4) MOD 2
          FRAME
        NEXT
        PUT SPRITE 0, OFF
        FOR t = 1 TO 40 : FRAME : NEXT
        STATUS
      END IF
    WEND
    IF score > best THEN best = score
    IF dots = 0 THEN
      ' the maze is clean: the next, faster
      PLAY "T200 O5 L16 C E G > C < G > C E G", "T200 O4 L8 C E G > C", ""
      FOR t = 1 TO 75 : FRAME : NEXT
    END IF
  WEND
  FOR n = 0 TO 6 : PUT SPRITE n, OFF : NEXT
  IF score > best THEN best = score
  COLOR 4 : LOCATE 12, 12 : PRINT "GAME  OVER"
  FOR t = 1 TO 100 : FRAME : NEXT
WEND
