#!/usr/bin/env python3
# archipelago/convert.py: Archipelago's art from Kenney's Pixel Shmup (CC0,
# src/, see CREDITS.md) for the MSX2's screen 5: a palette of 15 colours
# (palette.pal: the pack's 22 merged into 13 where they are rarest and
# nearest, at the V9938's 3 bits a channel; 14 and 15 the sea's glints,
# their colour changed by the game), the terrain's cells (cells.png,
# 16 x 16, Kenney's numbers: 16 a row; the glints' cells after them), the
# sprites (ships.png …) in those colours, the clouds (drawn here).
import os
from PIL import Image
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, 'src')

def load(n): return Image.open(os.path.join(SRC, n)).convert('RGBA')
tiles, ships = load('kenney_tiles.png'), load('kenney_ships.png')

# ---------------------------------------------------------------- the palette
def d(a, b): return sum((x - y) ** 2 for x, y in zip(a, b))
cnt = {}
for im, w in ((tiles, 1), (ships, 8)):
    for p in im.get_flattened_data():
        if p[3] > 128: cnt[p[:3]] = cnt.get(p[:3], 0) + w
cl = [[c, n] for c, n in cnt.items()]
while len(cl) > 13:                  # the cheapest merge: the rarer of two near colours into the other
    cost, i, j = min((min(cl[i][1], cl[j][1]) * d(cl[i][0], cl[j][0]), i, j)
                     for i in range(len(cl)) for j in range(i + 1, len(cl)))
    keep, drop = (i, j) if cl[i][1] >= cl[j][1] else (j, i)
    cl[keep][1] += cl[drop][1]
    cl.pop(drop)
cl.sort(key=lambda x: -x[1])
lev = lambda v: round(v * 7 / 255) * 255 // 7
# 14 and 15: the glints on the sea, two groups the game lights in turn
# (vdp.palette_color); here two blues of their own, so that the cells'
# picture names them
GLINT = [(182, 218, 255), (109, 182, 255)]
PAL = [(0, 0, 0)] + [tuple(lev(v) for v in c) for c, _ in cl] + GLINT
with open(os.path.join(HERE, 'palette.pal'), 'w') as f:
    f.write('JASC-PAL\n0100\n16\n' + ''.join('%d %d %d\n' % c for c in PAL))
def index(rgb): return min(range(1, 14), key=lambda i: d(rgb, PAL[i]))

def to_pal(im):
    """RGBA -> the palette's colours (transparent kept)"""
    out = Image.new('RGBA', im.size, (0, 0, 0, 0))
    for y in range(im.height):
        for x in range(im.width):
            p = im.getpixel((x, y))
            if p[3] > 128: out.putpixel((x, y), PAL[index(p[:3])] + (255,))
    return out

# ---------------------------------------------------------------- the cells
n = (tiles.width // 16) * (tiles.height // 16)
cells = Image.new('RGBA', (256, 16 * ((n + 15) // 16)), (0, 0, 0, 0))
for k in range(n):
    sx, sy = (k % (tiles.width // 16)) * 16, (k // (tiles.width // 16)) * 16
    cells.paste(tiles.crop((sx, sy, sx + 16, sy + 16)), ((k % 16) * 16, (k // 16) * 16))
cells = to_pal(cells)
# the glints: cells of sea (Kenney's 42) with a ripple, a long ripple, a
# sparkle or two dashes in the glints' colours, slots 120..123 the first
# group, 124..127 the second (the same marks elsewhere in the cell)
SEA_CELL = cells.crop(((42 % 16) * 16, (42 // 16) * 16, (42 % 16) * 16 + 16, (42 // 16) * 16 + 16))
MARKS = [["#....#", ".####."], ["#......#", ".######."], [".#.", "###", ".#."], ["###....", "....###"]]
for g in range(2):
    for m, mark in enumerate(MARKS):
        c = SEA_CELL.copy()
        ox, oy = ((3, 5), (4, 9), (10, 3), (6, 12))[m] if g == 0 else ((8, 11), (2, 4), (4, 10), (2, 2))[m]
        for y, row in enumerate(mark):
            for x, ch in enumerate(row):
                if ch == '#': c.putpixel((ox + x, oy + y), PAL[14 + g] + (255,))
        k = 120 + g * 4 + m
        cells.paste(c, ((k % 16) * 16, (k // 16) * 16))
cells.save(os.path.join(HERE, 'cells.png'))

# ---------------------------------------------------------------- the ships
def ship(k):
    return ships.crop(((k % 4) * 32, (k // 4) * 32, (k % 4) * 32 + 32, (k // 4) * 32 + 32))
def strip(frames, w, h, box):
    out = Image.new('RGBA', (w * len(frames), h), (0, 0, 0, 0))
    for i, f in enumerate(frames): out.paste(f.crop(box), (i * w, 0))
    return to_pal(out)
# the small planes: 32 x 16 (rows 8..24 of their cell), two sprites wide
strip([ship(4)], 32, 16, (0, 8, 32, 24)).save(os.path.join(HERE, 'player.png'))
# the enemies fly down: turned upside down (rows 8..24 of the flipped cell)
flip = lambda im: im.transpose(Image.FLIP_TOP_BOTTOM)
strip([flip(ship(5)), flip(ship(6)), flip(ship(7))], 32, 16, (0, 7, 32, 23)).save(os.path.join(HERE, 'planes.png'))

# the bosses: the big planes (red, green, yellow) twice their size, upside
# down, on a margin of sea (4 pixels across, 2 down: the VDP draws one over
# the place it was, moved by up to that much, with no trail); 72 x 52 each,
# then the same white (a hit's flash)
SEA = PAL[index((223, 246, 245))]
def boss_img(k, white=False):
    big = flip(ship(k)).crop((0, 4, 32, 28)).resize((64, 48), Image.NEAREST)
    out = Image.new('RGBA', (72, 52), SEA + (255,))
    if white:
        big = Image.eval(big, lambda v: v)
        px = big.load()
        for y in range(48):
            for x in range(64):
                if px[x, y][3] > 128: px[x, y] = (255, 255, 255, 255)
    out.alpha_composite(big, (4, 2))
    return to_pal(out)
bosses = Image.new('RGBA', (216, 104), (0, 0, 0, 0))
for i, k in enumerate((1, 2, 3)):
    bosses.paste(boss_img(k), (72 * i, 0))
    bosses.paste(boss_img(k, True), (72 * i, 52))
bosses.save(os.path.join(HERE, 'bosses.png'))

# ---------------------------------------------------------------- the small things (16 x 16 tiles of the pack)
def tile(k):
    return tiles.crop(((k % 12) * 16, (k // 12) * 16, (k % 12) * 16 + 16, (k // 12) * 16 + 16))
def tstrip(ks):
    out = Image.new('RGBA', (16 * len(ks), 16), (0, 0, 0, 0))
    for i, k in enumerate(ks): out.paste(tile(k), (16 * i, 0))
    return to_pal(out)
tstrip([1]).save(os.path.join(HERE, 'shot.png'))           # the player's double shot
tstrip([12, 13]).save(os.path.join(HERE, 'bullet.png'))    # the enemies' bullets
tstrip([4, 5, 6, 7, 8]).save(os.path.join(HERE, 'boom.png'))
tstrip([25, 26, 24]).save(os.path.join(HERE, 'items.png')) # power, shield, health
tstrip([28, 29, 17, 16]).save(os.path.join(HERE, 'ground.png'))   # tanks, a turret, a target
tstrip([19, 20, 21, 22, 23, 31, 32, 33, 34, 35]).save(os.path.join(HERE, 'digits.png'))

# ---------------------------------------------------------------- the clouds
# two clouds of 32 x 16 (a big one, a small one), drawn here: round puffs
# about the middle, a colour a line (sprite mode 2): white, the lowest
# lines in the shade. Every quarter of both has the same colours line by
# line (lines 2..15 drawn, 0 and 1 empty): one colour block for all four,
# so a cloud moved on to another sprite by the display list (a shot gone
# before it) leaves its colour table as it was
WHITE, SHADE = PAL[index((255, 255, 255))], PAL[index((145, 145, 182))]
def cloud(puffs, x0, x1):
    out = Image.new('RGBA', (32, 16), (0, 0, 0, 0))
    for y in range(2, 16):
        for x in range(32):
            inside = any((x + 0.5 - cx) ** 2 + (y + 0.5 - cy) ** 2 <= r * r for cx, cy, r in puffs)
            cut = max(0, y - 13)                    # the base's ends rounded
            if inside or (y >= 11 and x0 + cut <= x <= x1 - cut):
                out.putpixel((x, y), (WHITE if y < 13 else SHADE) + (255,))
    for q in (0, 16):
        assert all(any(out.getpixel((q + x, y))[3] for x in range(16)) for y in range(2, 16)), 'a cloud line empty'
    for y in range(13, 16):                         # the shade's lines: puffs cut off below the base
        for x in range(32):
            if out.getpixel((x, y))[3] and not (x0 + max(0, y - 13) <= x <= x1 - max(0, y - 13)): out.putpixel((x, y), (0, 0, 0, 0))
    return out
clouds = Image.new('RGBA', (64, 16), (0, 0, 0, 0))
clouds.paste(cloud([(7, 11, 4), (11, 9, 4.5), (16.5, 7.5, 5.6), (23, 9.5, 4.8), (27, 11.5, 3)], 3, 29), (0, 0))
clouds.paste(cloud([(11, 11.5, 3.6), (16, 8.5, 6.2), (21, 11.5, 3.6)], 8, 24), (32, 0))
clouds.save(os.path.join(HERE, 'clouds.png'))

# ---------------------------------------------------------------- the stages' light
# the same 15 colours by day, at dusk (warmer, darker), at night (blue,
# dark): the MSX2's palette changes the whole picture at once
def tint(c, m):
    return tuple(lev(min(255, max(0, round(v * k)))) for v, k in zip(c, m))
def save_pal(name, cols):
    with open(os.path.join(HERE, name), 'w') as f:
        f.write('JASC-PAL\n0100\n16\n' + ''.join('%d %d %d\n' % c for c in cols))
# the sea, the foam and the land each their own colour at dusk and at night
# (a uniform tint made the sea as warm as the sand); the rest tinted
def role(rgb): return PAL[index(rgb)]
OVER = {
    'dusk': {role((223, 246, 245)): (219, 146, 182), role((255, 255, 255)): (255, 219, 182),
             role((182, 213, 60)): (146, 146, 36), role((203, 129, 94)): (182, 73, 73),
             role((244, 172, 102)): (219, 109, 73)},
    'night': {role((223, 246, 245)): (36, 73, 146), role((255, 255, 255)): (146, 182, 219),
              role((182, 213, 60)): (36, 109, 73), role((203, 129, 94)): (109, 73, 109),
              role((244, 172, 102)): (146, 109, 146), role((67, 74, 95)): (0, 0, 36)}}
def lit(name, m):
    sea = tuple(lev(v) for v in OVER[name][role((223, 246, 245))])
    return [(0, 0, 0)] + [tuple(lev(v) for v in OVER[name][c]) if c in OVER[name] else tint(c, m) for c in PAL[1:14]] + [sea, sea]
save_pal('dusk.pal', lit('dusk', (1.0, 0.75, 0.6)))
save_pal('night.pal', lit('night', (0.5, 0.6, 0.95)))

# a boss's end: every colour towards white (the whole screen flashes)
FL = [(0, 0, 0)] + [tuple(lev(v + (255 - v) * 3 // 4) for v in c) for c in PAL[1:14]]
save_pal('flash.pal', FL + [FL[index((223, 246, 245))]] * 2)
print('the sea', index((223, 246, 245)), 'the hud', index((67, 74, 95)), 'white', index((255, 255, 255)))
