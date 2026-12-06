#!/usr/bin/env python3
# archipelago/islands.py: a stage's map (level.csv: rows of 16 of Kenney's
# cells, row 0 the top, the end): islands of grass and of sand on the sea,
# each a frame of edge cells round an inside of grass (or sand) with trees,
# houses and flags; glints on the sea (the cells 120..127, two groups the
# game lights in turn), none where a boss or the title's bosses are drawn
# (their pictures' sea covers the cells under them).
import os, random
HERE = os.path.dirname(os.path.abspath(__file__))
SEA = 42
GRASS = dict(tl=37, t=38, tr=39, l=49, c=50, r=51, bl=61, b=62, br=63, deco=[36, 48, 60, 72, 84, 96])
SAND = dict(tl=43, t=44, tr=45, l=55, c=56, r=57, bl=67, b=68, br=69, deco=[54, 66, 78, 90, 102])

def island(m, x, y, w, h, kind, rnd):
    for j in range(h):
        for i in range(w):
            k = ('t' if j == 0 else 'b' if j == h - 1 else '') + ('l' if i == 0 else 'r' if i == w - 1 else '')
            if k == '': k = 'c'
            if k in ('tb', 'bt'): k = 't'
            c = kind[k]
            if k == 'c' and rnd.random() < 0.35: c = rnd.choice(kind['deco'])
            m[y + j][x + i] = c

STAGE = 128          # a stage's rows; its last 16 (the top) the boss's sea
def game(name):
    """three stages, the first at the bottom (the start), each topped by an
    arena of sea; row 0 the top: the end. Prints the stages' gate rows"""
    rows = 3 * STAGE + 12
    m = [[SEA] * 16 for _ in range(rows)]
    for st, (seed, grass) in enumerate(((5, 0.8), (11, 0.3), (23, 0.55))):
        rnd = random.Random(seed)
        top = rows - (st + 1) * STAGE          # the stage's first (top) row
        y = top + 18                           # the arena: rows top .. top + 15 sea
        while y < top + STAGE - 8:
            w, h = rnd.randint(3, 7), rnd.randint(3, 6)
            x = rnd.randint(0, 16 - w)
            if y + h < top + STAGE - 4 and all(m[yy][xx] == SEA for yy in range(max(0, y - 1), min(rows, y + h + 1))
                                               for xx in range(max(0, x - 1), min(16, x + w + 1))):
                island(m, x, y, w, h, GRASS if rnd.random() < grass else SAND, rnd)
            y += rnd.randint(2, 5)
        print('stage', st, 'gate row', top, 'start row', top + STAGE - 1)
    rnd = random.Random(77)
    tops = [rows - (st + 1) * STAGE for st in range(3)]
    for y in range(rows):
        boss = any(t - 1 <= y <= t + 6 for t in tops) or 279 <= y <= 285   # the bosses' rows; the title's
        for x in range(16):
            if m[y][x] == SEA and rnd.random() < 0.14 and not boss:
                m[y][x] = 120 + rnd.randrange(8)
    with open(os.path.join(HERE, name), 'w') as f:
        f.write('\n'.join(','.join(str(c) for c in r) for r in m) + '\n')

game('level.csv')
