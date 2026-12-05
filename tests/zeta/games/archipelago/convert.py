#!/usr/bin/env python3
# archipelago/convert.py: Archipelago's art from Kenney's Pixel Shmup (CC0,
# src/, see CREDITS.md) for the MSX2's screen 5: a palette of 15 colours
# (palette.pal: the pack's 22 merged where they are rarest and nearest, at
# the V9938's 3 bits a channel), the terrain's cells (cells.png, 16 x 16,
# Kenney's numbers: 16 a row), the sprites (ships.png …) in those colours.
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
while len(cl) > 15:                  # the cheapest merge: the rarer of two near colours into the other
    cost, i, j = min((min(cl[i][1], cl[j][1]) * d(cl[i][0], cl[j][0]), i, j)
                     for i in range(len(cl)) for j in range(i + 1, len(cl)))
    keep, drop = (i, j) if cl[i][1] >= cl[j][1] else (j, i)
    cl[keep][1] += cl[drop][1]
    cl.pop(drop)
cl.sort(key=lambda x: -x[1])
lev = lambda v: round(v * 7 / 255) * 255 // 7
PAL = [(0, 0, 0)] + [tuple(lev(v) for v in c) for c, _ in cl]
with open(os.path.join(HERE, 'palette.pal'), 'w') as f:
    f.write('JASC-PAL\n0100\n16\n' + ''.join('%d %d %d\n' % c for c in PAL))
def index(rgb): return min(range(1, 16), key=lambda i: d(rgb, PAL[i]))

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
to_pal(cells).save(os.path.join(HERE, 'cells.png'))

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
    return [(0, 0, 0)] + [tuple(lev(v) for v in OVER[name][c]) if c in OVER[name] else tint(c, m) for c in PAL[1:]]
save_pal('dusk.pal', lit('dusk', (1.0, 0.75, 0.6)))
save_pal('night.pal', lit('night', (0.5, 0.6, 0.95)))

# a boss's end: every colour towards white (the whole screen flashes)
save_pal('flash.pal', [(0, 0, 0)] + [tuple(lev(v + (255 - v) * 3 // 4) for v in c) for c in PAL[1:]])
