# 9. Sound and music

## A beep, a tone

`BEEP` makes a short beep. `SOUND hz, ms` plays a tone of `hz` cycles a
second for `ms` thousandths of a second: 440 is the A of the tuning
fork.

```basic
BEEP
SOUND 440, 500
SOUND 880, 250
PRINT "The tones play while the program goes on"
```
```output
The tones play while the program goes on
```

The sound is in the background: the `PRINT` comes at once, before the
tones have ended.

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
PRINT "Frère Jacques, while you read this"
```
```output
Frère Jacques, while you read this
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
| `N` and a number | a note by its number, from 1 (the lowest C); `N0` a rest |
| `S` and a number | an envelope: the notes after it follow its shape, from 0 to 15 (see below) |
| `M` and a number | the envelope's length, from 1 to 65535 (255 at the start) |
| `X` and a number | what the voice sounds: 0 its note (at the start), 1 its note and noise, 2 noise alone |
| `Y` and a number | the noise's pitch, from 0 (high) to 31 (low); 16 at the start |

Spaces are only for reading. A mistake in the music stops the program,
and says where it is: `Bad music: an octave from 1 to 8 at 3`.

Beethoven's Ode to Joy, its first line:

```basic
PRINT "Ode to Joy"
PLAY "T120 O4 L4 E E F G G F E D C C D E E4. D8 D2"
```
```output
Ode to Joy
```

## Three voices

The sound is the MSX's own chip, the AY-3-8910, with its three voices.
`PLAY` gives a string to each: a melody, its bass and a third part start
together.

```basic
PLAY "T150 O5 L8 E E R E R C E R G4", "T150 O3 L8 C C R C R C C R G4"
PRINT "Playing..."
WHILE PLAY(0) : WEND
PRINT "The end"
```
```output
Playing...
The end
```

Each voice keeps its own queue: a later `PLAY` adds to the voices it
gives music to, and `""` leaves a voice alone (`PLAY "", "C D E"` adds to
the second). `PLAY(n)` is `TRUE` while voice `n` (1 to 3) still has
music to play, `PLAY(0)` while any has: `WHILE PLAY(0) : WEND`, above,
waits for the music to end. A mistake in any of the strings stops the
program before anything plays:

```basic
10 PLAY "C D E", "O9 C"
```
```output
Bad music: an octave from 1 to 8 at 3 in 10
```

## Envelopes and noise

With `S`, a note no longer keeps its volume: it follows an envelope,
the chip's. `S0` dies away, `S8` dies away again and again, `S14` rises
and falls, `S12` rises again and again; `M` says how long a round
lasts (7000 is about a second, 2000 a third of one; small numbers, a
buzz). `V`
gives the notes back a fixed volume. The chip has one envelope for the
three voices, so a voice's `S` and `M` are the others' too.

```basic
PLAY "S0 M3000 O4 C2 E2 G2"
WHILE PLAY(0) : WEND
PRINT "Three notes, each dying away"
```
```output
Three notes, each dying away
```

`X` mixes in the chip's noise: `X2` is noise alone, for explosions, the
sea, the rain; `Y` is its pitch, one for the three voices.

```basic
PRINT "Boom!"
PLAY "X2 Y20 S0 M2000 C1"
WHILE PLAY(0) : WEND
PRINT "Bang! Bang! Bang!"
PLAY "X2 Y2 S0 M200 C16 C16 C16"
```
```output
Boom!
Bang! Bang! Bang!
```

The first is an explosion, the second three shots. (The MSX's `PLAY`
had no noise: its programs wrote the chip's registers with `SOUND`;
here `X` and `Y` do it.)

## Sound while drawing

Since the music plays by itself, a program can draw while it plays:

```basic
PLAY "T90 O4 L2 C E G > C"
CLS
FOR r = 4 TO 90 STEP 2
  CIRCLE 128, 96, r, r MOD 16
  WAIT 0.05
NEXT
PRINT POINT(218, 96)
```
```output
10
```

The last circle, of radius 90, has colour 90 MOD 16, 10: its right
side is at 128 + 90.

On a MyNOS without a sound card (some virtual machines), `BEEP`,
`SOUND` and `PLAY` are silent, and the program goes on.
