# starvein/caves.py: Starvein's caves, the three stages' maps (map1.txt to
# map3.txt): a ceiling and a floor wandering a row at a time, pillars, crystals
# on the floor, the start and the boss's arena wide open. Run: python3 caves.py
import random, os
OUT = os.path.dirname(os.path.abspath(__file__))
W, H = 200, 23

def cave(seed, wiggle, pillars):
    rnd = random.Random(seed)
    top, bot = 2, 20                      # the last rock row above, the first below
    m = [['.'] * W for _ in range(H)]
    for c in range(W):
        open_ = c < 28 or c >= W - 34        # the start and the boss's arena: wide
        if open_:
            ttop, tbot = 1, 21
        else:
            if rnd.random() < wiggle:
                top = max(1, min(9, top + rnd.choice([-1, 1])))
            if rnd.random() < wiggle:
                bot = max(13, min(21, bot + rnd.choice([-1, 1])))
            if bot - top < 10: bot = top + 10
            ttop, tbot = top, bot
        for r in range(H):
            if r < ttop: m[r][c] = '#'
            elif r == ttop: m[r][c] = 't'
            elif r == tbot: m[r][c] = 'b'
            elif r > tbot: m[r][c] = '#'
        if not open_ and rnd.random() < 0.04 and m[tbot - 1][c] == '.':
            m[tbot - 1][c] = '*'
    # pillars: a column of rock from the ceiling or the floor
    for p in pillars:
        c, frm, n = p
        if frm == 'top':
            r0 = next(r for r in range(H) if m[r][c] == 't')
            for r in range(r0, r0 + n): m[r][c] = '#'
            m[r0 + n][c] = 't'
        else:
            r0 = next(r for r in range(H) if m[r][c] == 'b')
            for r in range(r0 - n + 1, r0 + 1): m[r][c] = '#'
            m[r0 - n][c] = 'b'
    return m

def pairs(m):
    return sorted({(m[r][c], m[r][c + 1]) for r in range(H) for c in range(W - 1)})

stages = [
    (11, 0.35, [(60, 'top', 4), (95, 'bot', 5), (130, 'top', 5), (150, 'bot', 4)]),
    (23, 0.5, [(50, 'bot', 5), (80, 'top', 5), (110, 'bot', 6), (140, 'top', 6), (160, 'bot', 5)]),
    (37, 0.6, [(45, 'top', 5), (70, 'bot', 6), (100, 'top', 6), (120, 'bot', 6), (145, 'top', 6), (158, 'bot', 6)]),
]
for i, (seed, wig, pil) in enumerate(stages, 1):
    m = cave(seed, wig, pil)
    open(os.path.join(OUT, 'map%d.txt' % i), 'w').write('\n'.join(''.join(r) for r in m) + '\n')
    print('stage', i, 'pairs', len(pairs(m)), pairs(m))
