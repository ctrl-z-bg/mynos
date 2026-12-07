#!/usr/bin/env python3
# pixscroll/make.py: pixscroll.zt's map (map.csv): 8 rows of 64 of the
# tiles of Kenney's 1-Bit Platformer Pack (CC0, tiles.png): the ground,
# platforms, boxes, trees.
import os
HERE = os.path.dirname(os.path.abspath(__file__))
W, H = 64, 8
m = [[0] * W for _ in range(H)]
for x in range(W):
    m[6][x], m[7][x] = 111, 131                 # the ground: its top edge, under it
for x in (10, 11, 12, 30, 31, 32, 33, 50, 51):  # gaps in the ground
    m[6][x] = m[7][x] = 0
for x0, y, n in ((4, 3, 4), (14, 2, 3), (22, 4, 5), (36, 3, 6), (46, 2, 3), (55, 4, 4)):
    m[y][x0] = 64
    for k in range(1, n - 1): m[y][x0 + k] = 65
    m[y][x0 + n - 1] = 66
for x in (8, 26, 42, 60): m[5][x] = 7                 # boxes on the ground
for x in (2, 19, 44, 58): m[4][x], m[5][x] = 14, 34   # trees
with open(os.path.join(HERE, 'map.csv'), 'w') as f:
    f.write('\n'.join(','.join(str(c) for c in r) for r in m) + '\n')
