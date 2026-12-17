# icons.py: Knossos's HUD icons (mynos-4zav.18), 16 x 16 (block 16: four
# tiles each), cut from the game's own pictures (objects.txt): the
# labrys as it is (the axes found), Theseus's helmet and its crest, the
# top of his picture (his lives); the spool (Ariadne's thread left) drawn
# here, there being no picture of it. Ink: the pictures' ink; their
# paper inside, and what is clear, the tiles' paper; each icon its colour.
# knossos/icons.txt (tiles icons = txt ... block 16): python3 art/icons.py
import os
here = os.path.dirname(os.path.abspath(__file__))
def picture(name):
    rows, on = [], False
    for l in open(os.path.join(here, '..', 'objects.txt')):
        t = l.rstrip('\n')
        if t.startswith('object '): on = t.split()[1] == name; continue
        if on:
            if t.strip() == '' or t.startswith(';'):
                if rows: break
                continue
            rows.append(t)
    return rows
def cut(rows, x0, y0, h=99):
    """16 x 16 from (x0, y0) of a picture, K its ink; its lines from y0
    on, h of them (the rest clear)"""
    out = []
    for y in range(y0, y0 + 16):
        r = rows[y] if 0 <= y < len(rows) and y < y0 + h else ''
        out.append(''.join('K' if 0 <= x < len(r) and r[x] == 'X' else '.' for x in range(x0, x0 + 16)))
    return out
# the spool: two flanges, the thread wound between them (symmetric about
# the middle), its end leaving on the right and hanging down
SPOOL = ["................",
         "..KKKKKKKKKKKK..",
         "...KKKKKKKKKK...",
         "....KKKKKKKK....",
         "....K......K....",
         "....KKKKKKKKKKKK",
         "....K......K...K",
         "....KKKKKKKK...K",
         "....K......K...K",
         "....KKKKKKKK...K",
         "...KKKKKKKKKK..K",
         "..KKKKKKKKKKKK.K",
         "...............K",
         "...............K",
         "..............K.",
         ".............K.."]
ICONS = {'axe': cut(picture('labrys'), -2, -1),
         'spool': SPOOL,
         'head': cut(picture('theseus'), 4, -1, 15)}       # (the helmet and its crest, not the shoulders)
NAMES = ['axe', 'spool', 'head']
# each icon its own ink (the HUD's colours: knossos.zt's palette): the
# labrys gold (Y), the spool red (R: Ariadne's thread), the helmet cyan (C)
INK = {'axe': 'Y', 'spool': 'R', 'head': 'C'}
if __name__ == '__main__':
    print('\n'.join(' '.join(ICONS[n][r].replace('K', INK[n]) for n in NAMES) for r in range(16)))
