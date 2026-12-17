# water.py: the drowned hall's sides (the owner's, 2026-12-17: no walls in
# the pool, "a veil of water, so to speak": flat, seen through, thin, in
# the middle of the side's cells): planes through the middle of a block,
# all transparent but for a few small ripples on them. veil_x a plane
# along x (the north and south sides), veil_y along y (west, east); the
# corners an L of two half planes meeting in the middle (nothing past the
# outline): python3 art/water.py (in blocks.txt before the painted blocks)
W, H = 32, 28
# a block's picture: world (x, y, z) in the cell (16 x 16 x 12) at screen
# (16 + x - y, (x + y) / 2 + 12 - z)
RIP = [1, 0, 0, 1, 1, 0]                      # a ripple's rise and fall, 6 along the plane
LOW, HIGH = [(0, 3), (2, 9)], [(8, 2), (10, 8)]   # (u, v): along the plane, down from its top
def plane(g, along_x, half):
    for (u0, v0) in (LOW if half == 0 else HIGH if half == 1 else LOW + HIGH):
        for i, w in enumerate(RIP):
            u, v = u0 + i, v0 + w
            if along_x: x, y = u, 8               # (y = 8: the middle)
            else: x, y = 8, u
            px, py = 16 + x - y, (x + y) // 2 + v
            if 0 <= px < W and 0 <= py < H: g[py][px] = 'X'
BLOCKS = [('veil_x', [(True, 2)]), ('veil_y', [(False, 2)]),
          ('veil_nw', [(True, 1), (False, 1)]),     # north side's east half, west side's south half
          ('veil_ne', [(True, 0), (False, 1)]),     # north side's west half, east side's south half
          ('veil_sw', [(True, 1), (False, 0)]),     # south side's east half, west side's north half
          ('veil_se', [(True, 0), (False, 0)])]     # south side's west half, east side's north half
for name, planes in BLOCKS:
    g = [['.'] * W for _ in range(H)]
    for along_x, half in planes: plane(g, along_x, half)
    print('block %s' % name)
    for r in g: print(''.join(r))
    print()
