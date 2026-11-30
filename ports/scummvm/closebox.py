#!/usr/bin/env python3
"""The focused window's close box in a screen dump (P6 PPM): displayd
draws it 0xD9534F. Prints its centre, "X Y", or nothing if there is none.
Used by ports/scummvm/check.sh.

Usage: closebox.py SCREEN.ppm
"""
import sys

data = open(sys.argv[1], "rb").read()
parts = data.split(b"\n", 3)
w, h = map(int, parts[1].split())
pix = parts[3]
hits = [(x, y) for y in range(0, h, 2) for x in range(0, w, 2)
        if pix[(y * w + x) * 3:(y * w + x) * 3 + 3] == b"\xd9\x53\x4f"]
if hits:
    print(sum(x for x, _ in hits) // len(hits), sum(y for _, y in hits) // len(hits))
