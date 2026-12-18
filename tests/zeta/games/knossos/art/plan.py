# plan.py: the glyphs of a gate's map close-up (mynos-4zav.25, knossos.zt's
# draw_plan): 16 x 16 blocks (block 16: four glyphs each; the plaster and
# the red sides are only their cells' colours), the owner's
# design (2026-12-12): a painted panel, regular Greek waves, the rooms
# black painted stones. Writes knossos/plan_a.txt (on red: the bands'
# wave) and knossos/plan_b.txt (on cyan: three stones, the waves between rooms across and down, the gate, the lever's
# horn in its slot, the crane):  python3 art/plan.py
import math, os, random
here = os.path.dirname(os.path.abspath(__file__)); kn = os.path.dirname(here)

def wave(amp, thick, across=True):
    # a period of the wave over 16 pixels, its middle on the block's
    g = [['.'] * 16 for _ in range(16)]
    for t in range(16):
        c = 7.5 + amp * math.sin(2 * math.pi * (t + .5) / 16)
        for u in range(16):
            if abs(u + .5 - c) < thick:
                if across: g[u][t] = 'X'
                else: g[t][u] = 'X'
    return g

def stone(k):
    # a rounded square, painted: its edge wobbling a little round it, a
    # spot of the plaster showing through
    rr = random.Random(k * 977 + 5)
    ph = [rr.random() * 6.3 for _ in range(2)]; am = [rr.uniform(0.25, 0.5), rr.uniform(0.15, 0.35)]
    hx, hy = rr.uniform(-2.5, 2.5), rr.uniform(-2.5, 2.5)
    g = [['.'] * 16 for _ in range(16)]
    for y in range(16):
        for x in range(16):
            X, Y = x - 7.5, y - 7.5
            a = math.atan2(Y, X)
            d = (abs(X) ** 3 + abs(Y) ** 3) ** (1 / 3)
            if d <= 7.0 + am[0] * math.sin(2 * a + ph[0]) + am[1] * math.sin(3 * a + ph[1]) and math.hypot(X - hx, Y - hy) >= 1.3:
                g[y][x] = 'X'
    return g

GATE = ["................",
        "..XXXXXXXXXXXX..",
        "..X.X.X.X.X.XX..",
        "..XX.X.X.X.X.X..",
        "..X.X.X.X.X.XX..",
        "..XXXXXXXXXXXX..",
        "..X.X.X.X.X.XX..",
        "..XX.X.X.X.X.X..",
        "..X.X.X.X.X.XX..",
        "..XX.X.X.X.X.X..",
        "..XXXXXXXXXXXX..",
        "..X.X.X.X.X.XX..",
        "..XX.X.X.X.X.X..",
        "..X.X.X.X.X.XX..",
        "..XXXXXXXXXXXX..",
        "................"]
HORN = ["................",
        "...XXXX......XX.",
        "...X..X......XX.",
        "...X..X.....XXX.",
        "...X..X....XXXX.",
        "...X..XX..XXXX..",
        "...X..XXXXXXXX..",
        "...X..XXXXXXX...",
        "...X..XXXXXX....",
        "...X..XXXXX.....",
        "...X..X.........",
        "...X..X.........",
        "...X..X.........",
        "...X..X.........",
        "...XXXX.........",
        "................"]

# the crane (the owner's: the dancing floor's room, the crane dance's,
# a crane, not a lever): on one long thin leg, the other drawn up
CRANE = ["................",
         "...XXX..........",
         ".XXXXX..........",
         "...XXX..........",
         "....XX..........",
         "....XX..........",
         ".....XX.........",
         ".....XXXXXX.....",
         "......XXXXXXXX..",
         ".......XXXXXXXX.",
         "........XXX..XX.",
         ".........X.X....",
         ".........X..X...",
         ".........X.X....",
         ".........X......",
         "........XX......"]

def write(name, blocks, ink):
    rows = []
    for y in range(16):
        rows.append(' '.join(''.join(ink if c == 'X' else '.' for c in (b[y] if isinstance(b[y], str) else ''.join(b[y]))) for b in blocks))
    open(os.path.join(kn, name), 'w').write('\n'.join(rows) + '\n')

blank = [['.'] * 16 for _ in range(16)]
write('plan_a.txt', [wave(3.5, 1.6)], 'C')
write('plan_b.txt', [stone(0), stone(1), stone(2)], 'K')
# (the red ones on cyan: their own file? no: one file, two inks)
b = open(os.path.join(kn, 'plan_b.txt')).read().split('\n')[:16]
r = []
for y in range(16):
    r.append(' '.join(''.join('R' if c == 'X' else '.' for c in (blk[y] if isinstance(blk[y], str) else ''.join(blk[y]))) for blk in (wave(3.0, 1.2), wave(3.0, 1.2, False), GATE, HORN, CRANE)))
open(os.path.join(kn, 'plan_b.txt'), 'w').write('\n'.join(b[y] + ' ' + r[y] for y in range(16)) + '\n')
