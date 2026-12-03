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
