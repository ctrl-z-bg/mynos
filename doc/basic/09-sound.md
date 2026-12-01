# 9. Sound and music

## A beep, a tone

`BEEP` makes a short beep. `SOUND hz, ms` plays a tone of `hz` cycles a
second for `ms` thousandths of a second: 440 is the A of the tuning
fork.

```basic
BEEP
SOUND 440, 500
SOUND 880, 250
```

## Music: PLAY

`PLAY` plays music written in the language of the MSX's `PLAY`: notes
as letters, and a few letters that change how they sound. The music
plays while the program goes on, as on the MSX: a second `PLAY` waits
its turn after the first, and Esc stops them all.

```basic
PLAY "T120 O4 L4 C D E C"
PLAY "C D E C"
PLAY "E F G2"
PLAY "E F G2"
```

| Letters | Meaning |
|---|---|
| `C D E F G A B` | a note; `#` or `+` after it raises it a semitone, `-` lowers it |
| a number after a note | its length: 1 a whole note, 2 a half, 4 a quarter, 8 an eighth… up to 64 |
| `.` after a length | half as long again (`C4.`); two dots, three quarters more |
| `R` | a rest, with a length as the notes |
| `O` and a number | the octave, from 1 to 8 (4 at the start: its A is 440 Hz) |
| `<` and `>` | an octave down, an octave up |
| `L` and a number | the length of the notes without one (4 at the start) |
| `T` and a number | the tempo, quarter notes a minute, from 32 to 255 (120 at the start) |
| `V` and a number | the volume, from 0 to 15 (8 at the start) |
| `N` and a number | a note by its number, from 1 (the lowest C) |

Spaces are only for reading. A mistake in the music stops the program,
and says where it is: `Bad music: an octave from 1 to 8 at 3`.

Beethoven's Ode to Joy, its first line:

```basic
PLAY "T120 O4 L4 E E F G G F E D C C D E E4. D8 D2"
```

## Sound while drawing

Since the music plays by itself, a program can draw while it plays:

```basic
PLAY "T90 O4 L2 C E G > C"
CLS
FOR r = 4 TO 90 STEP 2
  CIRCLE 128, 96, r, r MOD 16
  WAIT 0.05
NEXT
```

On a MyNOS without a sound card (some virtual machines), `BEEP`,
`SOUND` and `PLAY` are silent, and the program goes on.
