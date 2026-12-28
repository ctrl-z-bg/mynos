#!/usr/bin/env python3
# The screen read back after sdl3test --pattern (tests/sdl3/run.sh,
# mynos-7wqy.46): a PPM screendump of the whole screen, each of its 12 x 16
# cells looked at in a 7 x 7 square around its middle, which must all be
# the cell's colour (ports/sdl3/sdl3test.c's pattern_colour: the same).
# One line per kind of fault, "pattern.py: N cells of 192 right" at the end;
# exit 1 if any is wrong.
# Usage: pattern.py SCREEN.ppm
import sys

ROWS, COLS = 12, 16

def colour(r, c, changed):
    x = (c * 16 + 8, r * 20 + 10, ((r * COLS + c) * 37) & 255)
    return tuple(v ^ 255 for v in x) if changed else x

data = open(sys.argv[1], "rb").read()
head = data.split(b"\n", 3)
w, h = map(int, head[1].split())
pix = head[3]

def px(x, y):
    i = (y * w + x) * 3
    return tuple(pix[i:i + 3])

right, wrong = 0, []
for r in range(ROWS):
    for c in range(COLS):
        x0, x1 = c * w // COLS, (c + 1) * w // COLS
        y0, y1 = r * h // ROWS, (r + 1) * h // ROWS
        mx, my = (x0 + x1) // 2, (y0 + y1) // 2
        want = colour(r, c, (r + c) % 5 == 0)
        seen = {px(x, y) for x in range(mx - 3, mx + 4) for y in range(my - 3, my + 4)}
        if seen == {want}:
            right += 1
        else:
            wrong.append((r, c, want, sorted(seen)[:2]))
for r, c, want, seen in wrong[:5]:
    print("pattern.py: cell %d,%d: %s wanted, %s seen" % (r, c, want, seen))
print("pattern.py: %d cells of %d right (%dx%d)" % (right, ROWS * COLS, w, h))
sys.exit(1 if wrong else 0)
