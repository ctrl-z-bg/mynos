# cracked.py: the escape's cracked slab (mynos-4zav.76; all mine): the
# floor's slab of art/blocks.py, its geometry the same, with a crack across
# its top from its left point toward its right one, jagged, a short branch
# Stood on in the escape it gives way (a pit). In blocks.txt the last of
# the unpainted blocks, before the painted ones (35: labyrinth.zt's
# CRACKED; the painted ones after it, art/stores.py keeping it there):
#   python3 art/cracked.py
import os
kn = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
src = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'blocks.py')).read()
g = {}
exec(src.split('\nprint(')[0], g)           # (blocks.py's geometry, without its output)
ftop, ybot, floor = g['ftop'], g['ybot'], g['floor']

def cracked():
    s = floor()
    path = [(6, 18), (8, 19), (9, 21), (11, 21), (13, 22), (15, 22), (16, 24),
            (18, 24), (19, 25)]
    fork = [(13, 22), (14, 20), (16, 19), (18, 19), (20, 18), (23, 19)]
    twig = [(18, 19), (19, 17), (21, 16)]
    for pts in (path, fork, twig):
        for (x0, y0), (x1, y1) in zip(pts, pts[1:]):
            n = max(abs(x1 - x0), abs(y1 - y0))
            for k in range(n + 1):
                x = x0 + (x1 - x0) * k // n
                y = y0 + (y1 - y0) * k // n
                if ftop(x) < y < ybot(x): s[y][x] = 'X'
    return s

def main():
    head = "; the escape's cracked slab (art/cracked.py)\n"
    p = os.path.join(kn, 'blocks.txt'); s = open(p).read()
    if head in s:
        i = s.index(head); k = s.find('\n; ', i + 1)
        s = s[:i] + (s[k + 1:] if k >= 0 else '')
    j = s.index('block fresco_tl face ashlar left')
    s = s[:j] + head + g['out']('cracked', cracked(), True) + '\n' + s[j:]
    open(p, 'w').write(s)

if __name__ == '__main__':
    main()
