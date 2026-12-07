#!/usr/bin/env python3
# starvein/convert.py: Starvein's art from free asset packs (src/, see
# CREDITS.md) to pictures the MSX1 can show, which starvein.zt reads:
#   ship.png, foes.png, boom.png, bullet.png, item.png   sprites, 16 x 16
#   cave1.png .. cave3.png   the caves' tiles (star rock top bot gem), each
#                            stage's colours
#   warden.png, maw.png, queen.png   the bosses, 48 x 48 (6 x 6 tiles)
# Every colour is the TMS9918's nearest; a tile's row of 8 pixels keeps
# two colours (the others joined to the nearer of them), as screen 2 needs.
# Run: python3 tests/zeta/games/starvein/convert.py (Pillow).
import os
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'src')

# the TMS9918's colours (Zeta's pic.ml), 0 transparent
TMS = [(0, 0, 0), (0, 0, 0), (33, 200, 66), (94, 220, 120), (84, 85, 237), (125, 118, 252), (212, 82, 77),
       (66, 235, 245), (252, 85, 84), (255, 121, 120), (212, 193, 84), (230, 206, 128), (33, 176, 59),
       (201, 91, 186), (204, 204, 204), (255, 255, 255)]
BLACK, MGREEN, LGREEN, DBLUE, LBLUE, DRED, CYAN, MRED, LRED, DYELLOW, LYELLOW, DGREEN, MAGENTA, GRAY, WHITE = range(1, 16)

def dist(a, b):
    return 2 * (a[0] - b[0]) ** 2 + 4 * (a[1] - b[1]) ** 2 + 3 * (a[2] - b[2]) ** 2

def nearest(rgb, allowed=range(1, 16)):
    return min(allowed, key=lambda i: dist(rgb, TMS[i]))

def lum(rgb):
    return 0.3 * rgb[0] + 0.59 * rgb[1] + 0.11 * rgb[2]

def load(name):
    return Image.open(os.path.join(SRC, name)).convert('RGBA')

def save(name, grid):
    """grid: rows of TMS colour numbers (0 transparent) -> an RGBA png"""
    h, w = len(grid), len(grid[0])
    im = Image.new('RGBA', (w, h), (0, 0, 0, 0))
    for y in range(h):
        for x in range(w):
            c = grid[y][x]
            if c: im.putpixel((x, y), TMS[c] + (255,))
    im.save(os.path.join(HERE, name))

def two_a_row(grid):
    """screen 2: at most two colours in each row of 8 pixels of a tile"""
    for y in range(len(grid)):
        for x0 in range(0, len(grid[0]), 8):
            seg = grid[y][x0:x0 + 8]
            count = {}
            for c in seg: count[c] = count.get(c, 0) + 1
            if len(count) <= 2: continue
            keep = sorted(count, key=lambda c: (-count[c], c))[:2]
            for k in range(8):
                c = seg[k]
                if c not in keep:
                    # transparent joins black's side: the darker kept colour
                    rgb = TMS[c] if c else (0, 0, 0)
                    grid[y][x0 + k] = min(keep, key=lambda q: dist(rgb, TMS[q] if q else (0, 0, 0)))
    return grid

# ---------------------------------------------------------------- sprites
ships = load('master484_ships.png')

def ship_cell(row, col, group=0):
    """Master484's 16 x 16 ship (row, col) of colour group (0 blue, 1 green, 2 red, 3 yellow, 4 magenta)"""
    x = 27 + 110 * group + 20 * col + 1
    y = 41 + 20 * row + 1
    return ships.crop((x, y, x + 16, y + 16))

def fx_cell(col, row=0, x0=200, y0=467):
    x = x0 + 20 * col + 1
    y = y0 + 20 * row + 1
    return ships.crop((x, y, x + 16, y + 16))

def mono(im, colour, flip=False, threshold=60):
    """one colour: the pixels brighter than the threshold"""
    if flip: im = im.transpose(Image.FLIP_LEFT_RIGHT)
    return [[colour if lum(im.getpixel((x, y))[:3]) > threshold else 0 for x in range(16)] for y in range(16)]

def two_colour_ship(im):
    """the player: its blues in light blue, the rest of the hull in gray"""
    g = []
    for y in range(16):
        row = []
        for x in range(16):
            r, gr, b, _ = im.getpixel((x, y))
            if lum((r, gr, b)) < 50: row.append(0)
            elif b > r + 40: row.append(LBLUE)
            else: row.append(GRAY if lum((r, gr, b)) < 200 else WHITE)
        g.append(row)
    # two colours: white joins gray (the plane of the hull)
    return [[GRAY if c == WHITE else c for c in row] for row in g]

def strip(frames):
    return [sum((f[y] for f in frames), []) for y in range(16)]

save('ship.png', two_colour_ship(ship_cell(1, 1)))
foes = [mono(ship_cell(8, 1, 1), LGREEN, flip=True), mono(ship_cell(8, 3, 1), LGREEN, flip=True),
        mono(ship_cell(11, 0, 4), MAGENTA, flip=True), mono(ship_cell(11, 2, 4), MAGENTA, flip=True),
        mono(ship_cell(12, 2, 2), LRED, flip=True), mono(ship_cell(12, 3, 2), LRED, flip=True)]
save('foes.png', strip(foes))
save('boom.png', strip([mono(fx_cell(k), LYELLOW if k < 2 else DYELLOW, threshold=40) for k in (4, 3, 2, 0)]))
save('item.png', mono(fx_cell(1, 1, 435, 467), DYELLOW, threshold=40))
bullet = [[0] * 16 for _ in range(16)]
for y, x0, x1 in [(6, 6, 9), (7, 5, 10), (8, 5, 10), (9, 6, 9)]:
    for x in range(x0, x1 + 1): bullet[y][x] = WHITE
save('bullet.png', bullet)

# ---------------------------------------------------------------- the caves
caves = Image.new('RGBA', load('ansimuz_warped_caves.png').size, (0, 0, 0, 255))
caves.alpha_composite(load('ansimuz_warped_caves.png'))
# the pieces (8 x 8, at these pixels of the tileset): the rock's edge
# above (stalactites), below (a ledge), the rock, crystals on the floor
PIECES = {'rock': (168, 160), 'top': (264, 64), 'bot': (120, 144), 'gem': (104, 104)}
# each stage's colours: the rock's three shades, dark to light, the crystals'
STAGES = [(DBLUE, LBLUE, CYAN, WHITE), (DRED, MRED, LRED, LYELLOW), (DGREEN, MGREEN, LGREEN, MAGENTA)]
STAR = [[0] * 8 for _ in range(8)]
STAR[1][2] = WHITE
STAR[5][6] = GRAY

def recolour(piece, stage):
    """the piece's shades in thirds of its own range: dark, mid, light"""
    x0, y0 = PIECES[piece]
    dark, mid, light, crystal = STAGES[stage]
    px = [[caves.getpixel((x0 + x, y0 + y))[:3] for x in range(8)] for y in range(8)]
    ls = [lum(p) for row in px for p in row if lum(p) >= 30]
    lo, hi = min(ls), max(ls)
    t1, t2 = lo + (hi - lo) / 3, lo + 2 * (hi - lo) / 3
    g = []
    for row in px:
        out = []
        for (r, gr, b) in row:
            l = lum((r, gr, b))
            if l < 30: out.append(0)
            elif gr > r + 40 and gr > 120: out.append(crystal)     # the cyan crystals
            elif l < t1: out.append(dark)
            elif l < t2: out.append(mid)
            else: out.append(light)
        g.append(out)
    return g

for s in range(3):
    tiles = [STAR] + [recolour(p, s) for p in ('rock', 'top', 'bot', 'gem')]
    save('cave%d.png' % (s + 1), two_a_row([sum((t[y] for t in tiles), []) for y in range(8)]))

# ---------------------------------------------------------------- the bosses
def boss(name, out, size=None, flip=False):
    im = load(name)
    if size: im = im.resize(size, Image.NEAREST if im.width == 2 * size[0] else Image.BOX)
    if flip: im = im.transpose(Image.FLIP_LEFT_RIGHT)
    w, h = im.size
    pad = Image.new('RGBA', (48, 48), (0, 0, 0, 0))
    pad.alpha_composite(im, ((48 - w) // 2, (48 - h) // 2))
    g = [[nearest(pad.getpixel((x, y))[:3]) if pad.getpixel((x, y))[3] >= 128 and lum(pad.getpixel((x, y))[:3]) > 24 else 0
          for x in range(48)] for y in range(48)]
    save(out, two_a_row(g))

boss('mieki256_enemy03_48x48.png', 'warden.png')
boss('mieki256_enemy_large_canon.png', 'maw.png', size=(48, 48))
boss('mieki256_enemy01.png', 'queen.png', size=(48, 48))
