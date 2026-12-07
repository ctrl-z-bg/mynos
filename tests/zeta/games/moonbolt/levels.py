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
    for x0, n in pits:                                  # a pit: n columns open (3 at most: a jump), edges either side
        assert n <= 3
        for x in range(x0, x0 + n):
            m[6][x] = m[7][x] = EMPTY
        m[6][x0 - 1], m[7][x0 - 1] = G_R, G_RI
        m[6][x0 + n], m[7][x0 + n] = G_L, G_LI
    for x0, y, n in plats:
        m[y][x0], m[y][x0 + n - 1] = P_L, P_R
        for k in range(1, n - 1): m[y][x0 + k] = P_M
        spawns.append((x0 + n // 2, y - 1, 'gem'))
    ground = lambda x: m[6][x] == G_TOP and m[6][x - 1] == G_TOP and m[6][x + 1] == G_TOP
    # no spikes or crates where one lands: by a pit, under a platform or
    # just past its end
    clear = set()
    for x0, n in pits: clear |= set(range(x0 - 3, x0 + n + 4))
    for x0, y, n in plats: clear |= set(range(x0 - 1, x0 + n + 4))
    for x in range(4, W - 6):                           # scenery and obstacles on the ground
        if not ground(x) or m[5][x] != EMPTY: continue
        r = rnd.random()
        if r < 0.06 and m[4][x] == EMPTY: m[4][x], m[5][x] = TREE_T, TREE_B
        elif r < 0.14: m[5][x] = BUSH
        elif r < 0.18: m[5][x] = FLOWER
        elif r < 0.22 and x > 12 and x not in clear: m[5][x] = BOX
        elif r < 0.25 and x > 16 and x not in clear and m[5][x - 1] == EMPTY and m[5][x + 1] == EMPTY: m[5][x] = SPIKES
    m[5][1] = SIGN
    m[4][W - 3], m[5][W - 3] = DOOR_T, DOOR_B
    for x, kind in enemies:
        spawns.append((x, 5, kind))
    return m, spawns

LEVELS = [
    level(1, [(20, 2), (44, 3), (70, 2), (96, 3)],
          [(18, 3, 6), (40, 2, 4), (52, 3, 5), (66, 4, 4), (84, 2, 6), (94, 3, 6), (110, 3, 4)],
          [(26, 'crab'), (36, 'crab'), (58, 'blob'), (78, 'crab'), (90, 'blob'), (104, 'crab'), (116, 'blob')]),
    level(2, [(14, 3), (30, 2), (48, 3), (64, 3), (82, 2), (100, 3)],
          [(12, 3, 5), (28, 2, 4), (46, 3, 6), (60, 2, 5), (78, 3, 5), (98, 2, 7), (112, 4, 4)],
          [(20, 'blob'), (34, 'crab'), (42, 'bat'), (56, 'blob'), (70, 'bat'), (88, 'crab'), (108, 'bat'), (118, 'blob')]),
    level(3, [(12, 3), (28, 3), (40, 3), (58, 3), (74, 3), (92, 3), (108, 3)],
          [(10, 2, 6), (26, 3, 5), (38, 2, 7), (56, 3, 5), (72, 2, 6), (90, 3, 7), (106, 2, 5)],
          [(18, 'bat'), (24, 'crab'), (34, 'blob'), (46, 'bat'), (52, 'crab'), (66, 'bat'), (82, 'blob'),
           (86, 'bat'), (100, 'crab'), (116, 'bat')]),
]

# the title: a still scene (a fourth map, 17 tiles across): MOONBOLT in
# big letters drawn here (5 x 7 pixels each made 16 x 16: 3 x 2 pixels a
# dot, a frame of one), over Kenney's trees, a platform and the rock
FONT = {'M': ['10001', '11011', '10101', '10101', '10001', '10001', '10001'],
        'O': ['01110', '10001', '10001', '10001', '10001', '10001', '01110'],
        'N': ['10001', '11001', '10101', '10011', '10001', '10001', '10001'],
        'B': ['11110', '10001', '10001', '11110', '10001', '10001', '11110'],
        'L': ['10000', '10000', '10000', '10000', '10000', '10000', '11111'],
        'T': ['11111', '00100', '00100', '00100', '00100', '00100', '00100']}
def letter(ch):
    im = Image.new('RGBA', (16, 16), (0, 0, 0, 0))
    for r, row in enumerate(FONT[ch]):
        for c, b in enumerate(row):
            if b == '1':
                for y in range(2):
                    for x in range(3):
                        im.putpixel((1 + 3 * c + x, 1 + 2 * r + y), (255, 255, 255, 255))
    return im
LETTERS = {('L', ch): letter(ch) for ch in FONT}
T = [[EMPTY] * 17 for _ in range(H)]
for i, ch in enumerate('MOONBOLT'): T[1][4 + i] = ('L', ch)
for x in range(17): T[6][x], T[7][x] = G_TOP, G_IN
T[3][2], T[3][3], T[3][4] = P_L, P_M, P_R
T[4][13], T[5][13] = TREE_T, TREE_B
T[4][15], T[5][15] = TREE_T, TREE_B
T[5][1], T[5][7], T[5][10] = BUSH, FLOWER, BUSH
T[4][6], T[5][6] = DOOR_T, DOOR_B

# the compact sheet: the tiles used, 0 the empty one; 'dirt' made here: a
# checker of 2 pixels (the same at every 2-pixel shift: the scroll never
# draws it again)
DIRT = Image.new('RGBA', (16, 16), (0, 0, 0, 0))
for y in range(16):
    for x in range(16):
        if y % 2 == 0 and (x + y // 2) % 2 == 0: DIRT.putpixel((x, y), (255, 255, 255, 255))
used = sorted(({t for m, _ in LEVELS for r in m for t in r} | {t for r in T for t in r if isinstance(t, int)}) - {EMPTY, 'dirt'}) + ['dirt'] \
    + sorted(LETTERS)
compact = {EMPTY: 0}
for i, t in enumerate(used): compact[t] = i + 1
n = len(compact)
out = Image.new('RGBA', (256, 16 * ((n + 15) // 16)), (0, 0, 0, 0))
for t, k in compact.items():
    tile = DIRT if t == 'dirt' else LETTERS[t] if t in LETTERS else SHEET.crop(((t % 20) * 16, (t // 20) * 16, (t % 20) * 16 + 16, (t // 20) * 16 + 16))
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
with open(os.path.join(HERE, 'title.csv'), 'w') as g:
    g.write('\n'.join(','.join(str(compact[c]) for c in r) for r in T) + '\n')
print(n, 'tiles')
