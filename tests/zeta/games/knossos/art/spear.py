# spear.py: Athena's spear (mynos-4zav.76, the owner's 2026-12-21: hers,
# a missile, not a pointing arrow; all mine): with her help, in the escape,
# in each room where the way open round the rubble leaves by another door
# than the thread's, her spear flying high (seen over the columns) from the
# middle of the room toward that door, again and again (msg_tick's: moving,
# it is seen, as a still one is not): a long shaft, a leaf-shaped blade at its
# point, a short spike at its butt. Flat along the floor's axes, as the
# thread's objects (16 x 11; black, rimmed yellow: a dark spear on the
# walls, an outlined one on the dark), spear_sw
# along +y (down-left on the screen: the south door), spear_nw along -x
# (up-left: the west); their mirrors, spear_se (+x: east), spear_ne (-y:
# north). Spliced into objects.txt, after the others:
#   python3 art/spear.py
import os
kn = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
W, H = 16, 11                               # (small: its pictures shifted four ways in bank 1, full)

def inside(poly, x, y):
    n = len(poly); c = False
    for k in range(n):
        (x0, y0), (x1, y1) = poly[k], poly[(k + 1) % n]
        if (y0 > y) != (y1 > y) and x < x0 + (y - y0) * (x1 - x0) / (y1 - y0): c = not c
    return c

def spear(dx, dy):
    """her spear through the middle along the floor axis whose screen step
    is (dx, dy) (2 across, 1 down): filled, outlined"""
    import math
    g = [['.'] * W for _ in range(H)]
    cx, cy = 8, 5.5
    px, py = -dx, dy                        # (the floor's other axis, on the screen)
    def at(a, b): return (cx + a * dx + b * px, cy + a * dy + b * py)
    # (two pixels thick, as a line along the floor's axes is one: thin, lost
    # among the floor's and the walls' lines; into the blade, no gap at its root)
    shaft = [at(-3.6, -0.4), at(1.4, -0.4), at(1.4, 0.4), at(-3.6, 0.4)]
    # the blade: a leaf from its root to the point, widest a third along
    def w(t): return 0.9 * (math.sin(math.pi * t / 0.7) if t < 0.35 else math.sin(math.pi * (0.35 + (t - 0.35) * 0.5 / 0.65)))
    ts = [k / 12 for k in range(13)]
    blade = [at(0.6 + 3.0 * t, w(t)) for t in ts] + [at(0.6 + 3.0 * t, -w(t)) for t in reversed(ts)]
    butt = [at(-4.0, 0), at(-3.4, -0.45), at(-3.4, 0.45)]
    for y in range(H):
        for x in range(W):
            if any(inside(p, x + .5, y + .5) for p in (shaft, blade, butt)): g[y][x] = 'X'
    out = [r[:] for r in g]
    for y in range(H):
        for x in range(W):
            if g[y][x] == '.' and any(0 <= y + b < H and 0 <= x + a < W and g[y + b][x + a] == 'X' for a, b in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                out[y][x] = 'X'
            elif g[y][x] == 'X': out[y][x] = '-'
    return [''.join(r) for r in out]

def main():
    head = "; Athena's spear (art/spear.py)\n"
    sec = head
    sec += 'object spear_sw foot 5 base 1 width 16\n' + '\n'.join(spear(-2, 1)) + '\n\n'
    sec += 'object spear_nw foot 5 base 1 width 16\n' + '\n'.join(spear(-2, -1)) + '\n\n'
    sec += 'object spear_se mirror spear_sw foot 5 base 1 width 16\n\n'
    sec += 'object spear_ne mirror spear_nw foot 5 base 1 width 16\n'
    p = os.path.join(kn, 'objects.txt'); s = open(p).read()
    old = "; Athena's arrows (art/arrow.py)\n"   # (the arrows it was, before her spear)
    if old in s: s = s[:s.index(old)].rstrip('\n') + '\n'
    if head in s:
        i = s.index(head); k = s.find('\n; ', i + 1)
        s = s[:i] + (s[k + 1:] if k >= 0 else '')
    s = s.rstrip('\n') + '\n\n' + sec
    open(p, 'w').write(s)

if __name__ == '__main__':
    main()
