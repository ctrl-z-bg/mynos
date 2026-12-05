#!/usr/bin/env python3
# archipelago/waves.py: the waves (waves.csv) from the map: squads of planes
# every few rows of each stage, tanks and turrets on the islands' inner
# cells. row: the map row whose arrival at the top starts the wave.
import csv, os, random
HERE = os.path.dirname(os.path.abspath(__file__))
m = [[int(v) for v in r] for r in csv.reader(open(os.path.join(HERE, 'level.csv')))]
rows = len(m)
STAGE = 128
INNER = {50, 56, 36, 48, 60, 72, 84, 96, 54, 66, 78, 90, 102}
out = []
for st in range(3):
    rnd = random.Random(100 + st)
    top = rows - (st + 1) * STAGE
    first, last = top + STAGE - 12, top + 18        # from near the start to before the arena
    r = first
    kinds = ['weave', 'dive', 'loop']
    while r > last:
        k = kinds[rnd.randrange(3)] if st > 0 else kinds[rnd.randrange(2)]
        n = {'weave': 5, 'dive': 3, 'loop': 4}[k]
        out.append((r, k, rnd.randint(10, 90), n, {'weave': 14, 'dive': 24, 'loop': 18}[k]))
        r -= rnd.randint(6, 10) - st
    # the ground: on inner cells, at most one in 5 rows
    last_g = 10 ** 9
    for r in range(first, last, -1):
        cells = [c for c in range(1, 15) if m[r][c] in INNER]
        if cells and last_g - r >= 5 and rnd.random() < 0.6:
            out.append((r, 'turret' if rnd.random() < 0.35 else 'tank', cells[rnd.randrange(len(cells))] * 16, 1, 1))
            last_g = r
out.sort(key=lambda w: -w[0])
with open(os.path.join(HERE, 'waves.csv'), 'w') as f:
    f.write('# Archipelago: the waves, by map row (the row at the top of the view starts it):\n')
    f.write('# x a plane squad\'s % across (of 16..200) or a ground unit\'s pixel column\n')
    f.write('row,kind,x,n,gap\n')
    for w in out: f.write('%d,%s,%d,%d,%d\n' % w)
print(len(out), 'waves')
