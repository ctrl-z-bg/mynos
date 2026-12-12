# Appendix C. The palette

Sixteen colours, "Balanced": spaced hues, a little muted, the greys
drawn towards blue.

| | Colour | `#rrggbb` |
|---|---|---|
| 0 | black | `#101018` |
| 1 | white | `#f4f1e8` |
| 2 | dark grey | `#4a4e5a` |
| 3 | light grey | `#a3a7b3` |
| 4 | red | `#d8434b` |
| 5 | orange | `#ee8a3a` |
| 6 | yellow | `#f2d45c` |
| 7 | brown | `#8a5a3c` |
| 8 | dark green | `#2f8a4e` |
| 9 | light green | `#8cd45a` |
| 10 | teal | `#2fb3a6` |
| 11 | light blue | `#6fb8f0` |
| 12 | blue | `#2f5bd0` |
| 13 | night blue | `#1d2a6b` |
| 14 | violet | `#8a4fc8` |
| 15 | pink | `#e87db8` |

At power on: text white (1) on night blue (13), the border night blue
(13), errors orange (5).

The palette is the text file `palette.txt`, beside the program
(`/usr/local/pkg/basic`): a line per colour, then the colours at power on.
Change a value, and the machine has it at its next start:

```
5   #ee8a3a  orange
…
text        1
background  13
border      13
errors      5
```

This table of every colour on every other shows which pairs read well:

```basic
CLS
FOR bg = 0 TO 15
  FOR fg = 0 TO 15
    COLOR fg, bg
    PRINT "A";
  NEXT
  COLOR 1, 13
  PRINT
NEXT
```
```output
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAA
```

(Here the letters only; on the screen, each in its colours.)

In `SCREEN 2` there are 256 colours: these sixteen are 0 to 15; 16 to
231 are a cube of red, green and blue in six steps each (0, 95, 135,
175, 215, 255: colour 16 + 36 r + 6 g + b), and 232 to 255 are 24 greys
(8, 18, … 238), as on the terminals with 256 colours. `PALETTE` changes
any of them, in both modes.
