#!/usr/bin/env python3
# moonbolt/convert.py: Moonbolt's sprites from Kenney's 1-Bit Platformer
# Pack (CC0, src/): white on transparent, 16 x 16 frames side by side.
# (levels.py makes the levels and the tile sheet.)
import os
from PIL import Image
HERE = os.path.dirname(os.path.abspath(__file__))
SHEET = Image.open(os.path.join(HERE, 'src', 'kenney_1bit_platformer.png')).convert('RGBA')

def tile(t): return SHEET.crop(((t % 20) * 16, (t // 20) * 16, (t % 20) * 16 + 16, (t // 20) * 16 + 16))
def strip(name, frames):
    out = Image.new('RGBA', (16 * len(frames), 16), (0, 0, 0, 0))
    for i, f in enumerate(frames): out.alpha_composite(f if isinstance(f, Image.Image) else tile(f), (16 * i, 0))
    out.save(os.path.join(HERE, name))

strip('hero.png', [241, 242, 243, 244])        # stand, walk, walk, jump (facing right)
strip('crab.png', [340, 341])                  # the walkers
strip('blob.png', [320, 321])                  # the hoppers
strip('bat.png', [380, 381])                   # the fliers
strip('gem.png', [21, 22])                     # a gem, glinting
# the moonbolt: a short bar with a bright head, drawn here
bolt = Image.new('RGBA', (16, 16), (0, 0, 0, 0))
for x in range(4, 12): bolt.putpixel((x, 8), (255, 255, 255, 255))
for x in range(8, 13): bolt.putpixel((x, 7), (255, 255, 255, 255)); bolt.putpixel((x, 9), (255, 255, 255, 255))
strip('bolt.png', [bolt])
# a puff when something is hit: Kenney's small rings, growing
strip('puff.png', [1, 2])
