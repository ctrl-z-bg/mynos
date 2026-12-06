#!/usr/bin/env python3
# moonbolt/levels.py: Moonbolt's levels from Kenney's 1-Bit Platformer
# Pack (CC0, src/): level1.csv .. level3.csv (8 rows of tiles, row 0 the
# top; the numbers the compact sheet's, tiles.png), flags.csv, tiles.png
# (the tiles the levels use, 16 a row, 0 the empty one) and spawns.csv
# (the enemies and the gems: level, column, row, kind).
import os, random
from PIL import Image
HERE = os.path.dirname(os.path.abspath(__file__))
SHEET = Image.open(os.path.join(HERE, 'src', 'kenney_1bit_platformer.png')).convert('RGBA')

# Kenney's tiles (the sheet's numbers, 20 a row) and their roles
EMPTY = 0
G_TOP, G_IN = 108, 'dirt'                # the ground: the rock's top edge, its inside
G_L, G_R = 107, 109                   # a pit's edges (the rock's left and right top corners)
G_LI, G_RI = 127, 129               # under them
P_L, P_M, P_R = 64, 65, 66            # a floating platform
BOX = 7                               # a crate (solid)
SPIKES = 122                          # spikes on the ground (hazard)
TREE_T, TREE_B = 14, 34               # a tree (two tiles, scenery)
BUSH = 18                             # grass
FLOWER = 17
SIGN = 206                            # an arrow sign at the start
DOOR_T, DOOR_B = 59, 79               # the exit
FLAGS = {G_TOP: 1, G_IN: 1, G_L: 1, G_R: 1, G_LI: 1, G_RI: 1, P_L: 16, P_M: 16, P_R: 16, BOX: 1, SPIKES: 4,
         DOOR_T: 8, DOOR_B: 8}

W, H = 128, 8

def level(seed, pits, plats, enemies):
    rnd = random.Random(seed)
    m = [[EMPTY] * W for _ in range(H)]
    for x in range(W):
        m[6][x], m[7][x] = G_TOP, G_IN
    spawns = []
    for x0, n in pits:                                  # a pit: n columns open, edges either side
        for x in range(x0, x0 + n):
            m[6][x] = m[7][x] = EMPTY
        m[6][x0 - 1], m[7][x0 - 1] = G_R, G_RI
        m[6][x0 + n], m[7][x0 + n] = G_L, G_LI
    for x0, y, n in plats:
        m[y][x0], m[y][x0 + n - 1] = P_L, P_R
        for k in range(1, n - 1): m[y][x0 + k] = P_M
        spawns.append((x0 + n // 2, y - 1, 'gem'))
    ground = lambda x: m[6][x] == G_TOP and m[6][x - 1] == G_TOP and m[6][x + 1] == G_TOP
    for x in range(4, W - 6):                           # scenery and obstacles on the ground
        if not ground(x) or m[5][x] != EMPTY: continue
        r = rnd.random()
        if r < 0.06 and m[4][x] == EMPTY: m[4][x], m[5][x] = TREE_T, TREE_B
        elif r < 0.14: m[5][x] = BUSH
        elif r < 0.18: m[5][x] = FLOWER
        elif r < 0.22 and x > 12: m[5][x] = BOX
        elif r < 0.25 and x > 16 and m[5][x - 1] == EMPTY and m[5][x + 1] == EMPTY: m[5][x] = SPIKES
    m[5][1] = SIGN
    m[4][W - 3], m[5][W - 3] = DOOR_T, DOOR_B
    for x, kind in enemies:
        spawns.append((x, 5, kind))
    return m, spawns

LEVELS = [
    level(1, [(20, 2), (44, 3), (70, 2), (96, 4)],
          [(18, 3, 6), (40, 2, 4), (52, 3, 5), (66, 4, 4), (84, 2, 6), (94, 3, 6), (110, 3, 4)],
          [(26, 'crab'), (36, 'crab'), (58, 'blob'), (78, 'crab'), (90, 'blob'), (104, 'crab'), (116, 'blob')]),
    level(2, [(14, 3), (30, 2), (48, 4), (64, 3), (82, 2), (100, 5)],
          [(12, 3, 5), (28, 2, 4), (46, 3, 6), (60, 2, 5), (78, 3, 5), (98, 2, 7), (112, 4, 4)],
          [(20, 'blob'), (34, 'crab'), (42, 'bat'), (56, 'blob'), (70, 'bat'), (88, 'crab'), (108, 'bat'), (118, 'blob')]),
    level(3, [(12, 4), (28, 3), (40, 5), (58, 3), (74, 4), (92, 5), (108, 3)],
          [(10, 2, 6), (26, 3, 5), (38, 2, 7), (56, 3, 5), (72, 2, 6), (90, 3, 7), (106, 2, 5)],
          [(18, 'bat'), (24, 'crab'), (34, 'blob'), (46, 'bat'), (52, 'crab'), (66, 'bat'), (82, 'blob'),
           (86, 'bat'), (100, 'crab'), (116, 'bat')]),
]

# the compact sheet: the tiles used, 0 the empty one; 'dirt' made here: a
# checker of 2 pixels (the same at every 2-pixel shift: the scroll never
# draws it again)
DIRT = Image.new('RGBA', (16, 16), (0, 0, 0, 0))
for y in range(16):
    for x in range(16):
        if y % 2 == 0 and (x + y // 2) % 2 == 0: DIRT.putpixel((x, y), (255, 255, 255, 255))
used = sorted({t for m, _ in LEVELS for r in m for t in r} - {EMPTY, 'dirt'}) + ['dirt']
compact = {EMPTY: 0}
for i, t in enumerate(used): compact[t] = i + 1
n = len(compact)
out = Image.new('RGBA', (256, 16 * ((n + 15) // 16)), (0, 0, 0, 0))
for t, k in compact.items():
    tile = DIRT if t == 'dirt' else SHEET.crop(((t % 20) * 16, (t // 20) * 16, (t % 20) * 16 + 16, (t // 20) * 16 + 16))
    out.paste(tile, ((k % 16) * 16, (k // 16) * 16))
out.save(os.path.join(HERE, 'tiles.png'))
with open(os.path.join(HERE, 'flags.csv'), 'w') as f:
    f.write('tile,flags\n' + ''.join('%d,%d\n' % (compact[t], v) for t, v in FLAGS.items() if t in compact))
with open(os.path.join(HERE, 'spawns.csv'), 'w') as f:
    f.write('level,col,row,kind\n')
    for i, (m, sp) in enumerate(LEVELS):
        with open(os.path.join(HERE, 'level%d.csv' % (i + 1)), 'w') as g:
            g.write('\n'.join(','.join(str(compact[c]) for c in r) for r in m) + '\n')
        for col, row, kind in sorted(sp):
            f.write('%d,%d,%d,%s\n' % (i, col, row, kind))
print(n, 'tiles')
