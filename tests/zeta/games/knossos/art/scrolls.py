# scrolls.py: the four scrolls' pieces (mynos-4zav.23): together, in the
# bottom left corner (64 x 48, two by two), the Minotaur's lesson, carved on
# sealstones (the owner's, 2026-12-31: seals, not scrolls, in Minoan Crete;
# a cushion seal, a rounded square, its rim lit, a groove within it, broken
# where a figure reaches it; the same figures as on the scrolls, pixel for
# pixel), dark figures on the stone's face, bold, at its own size (23 x 17),
# each the one thing to see:
#   1 his fist raised high: the shield up      2 then strike low
#   3 his knee raised: the shield down         4 then strike high
# Theseus left, facing right (a round shield); the Minotaur right, facing
# left (horns, bulkier); a burst where a blow lands.
#   python3 art/scrolls.py  (prints them)
W, H = 32, 24
DARK = '-'

def _seal():
    # the stone: a superellipse (|x/a|^4 + |y/b|^4 <= 1, a cushion seal's
    # outline) over columns 0-30 and lines 0-22, its rim the pixels with a
    # neighbour outside, lit; the groove the next ring in (4-neighbours of
    # the rim), dark; the face lit; the last column and line dark (apart
    # from the next piece). Every figure pixel within the face
    cx, cy, a, b = 15, 11, 15.45, 11.45
    O = {(x, y) for y in range(23) for x in range(31)
         if abs((x - cx) / a) ** 4 + abs((y - cy) / b) ** 4 <= 1}
    n8 = [(i, j) for i in (-1, 0, 1) for j in (-1, 0, 1) if (i, j) != (0, 0)]
    rim = {p for p in O if any((p[0] + i, p[1] + j) not in O for i, j in n8)}
    groove = {p for p in O - rim
              if any((p[0] + i, p[1] + j) in rim for i, j in ((1, 0), (-1, 0), (0, 1), (0, -1)))}
    return [''.join('-' if (x, y) in groove else 'X' if (x, y) in O else '.' for x in range(32))
            for y in range(24)]
SCROLL = _seal()

OX, OY = 4, 3                                # the drawing's corner on the sheet (23 x 17)
def canvas():
    return [list(r) for r in SCROLL]

def tools(g):
    def put(x, y):
        x, y = x + OX, y + OY
        if 4 <= x <= 26 and 3 <= y <= 19: g[y][x] = DARK
    def line(a, b, thick=False):
        (x0, y0), (x1, y1) = a, b
        n = max(abs(x1 - x0), abs(y1 - y0), 1)
        for i in range(n + 1):
            x, y = round(x0 + (x1 - x0) * i / n), round(y0 + (y1 - y0) * i / n)
            put(x, y)
            if thick: put(x + 1, y)
    def box(x0, y0, x1, y1):
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1): put(x, y)
    def shield(cx, cy):                       # a round shield, its boss lit
        for y in range(-2, 3):
            for x in range(-2, 3):
                if x * x + y * y <= 5 and (x, y) != (0, 0): put(cx + x, cy + y)
    def burst(cx, cy):                        # where the blow lands
        for d in (-2, 2):
            put(cx + d, cy); put(cx, cy + d); put(cx + d // 2, cy + d // 2); put(cx + d // 2, cy - d // 2)
    return put, line, box, shield, burst

def theseus(g, x, lean=0, legs='stand'):
    put, line, box, shield, burst = tools(g)
    hx = x + lean
    box(hx - 1, 1, hx + 1, 3)                 # the helmet
    line((hx - 1, 0), (hx + 1, 0))            # its crest
    line((hx, 4), (x, 10), True)              # the body
    if legs == 'stand':
        line((x, 11), (x - 2, 16)); line((x + 1, 11), (x + 3, 16))
    else:                                     # a lunge
        line((x, 11), (x - 4, 16)); line((x + 1, 11), (x + 5, 16))

def minotaur(g, x, lean=0):
    put, line, box, shield, burst = tools(g)
    hx = x - lean
    line((hx - 3, 0), (hx - 1, 2)); line((hx + 3, 0), (hx + 1, 2))   # the horns, wide
    box(hx - 1, 2, hx + 1, 4)                 # the head
    put(hx - 2, 4)                            # the muzzle (facing left)
    box(x - 1, 5, x + 1, 10)                  # the body, bulky

def piece1():   # his fist raised high: the shield up
    g = canvas(); put, line, box, shield, burst = tools(g)
    theseus(g, 4)
    shield(10, 3)                             # the shield, high
    line((5, 5), (8, 4))
    line((4, 6), (1, 9))                      # the sword, down behind
    minotaur(g, 19)
    line((18, 11), (16, 16), True); line((20, 11), (22, 16), True)
    line((18, 7), (15, 4), True); box(13, 3, 14, 4)            # the fist, at his head
    line((20, 6), (22, 9))
    return g

def piece2():   # then strike low
    g = canvas(); put, line, box, shield, burst = tools(g)
    theseus(g, 5, lean=2, legs='lunge')
    shield(2, 7)                              # the shield, aside
    line((7, 6), (10, 10)); line((10, 10), (16, 14), True)   # the sword, at his legs
    burst(17, 14)
    minotaur(g, 19, lean=-2)                  # staggering back
    line((18, 11), (17, 16), True); line((20, 11), (22, 16), True)
    line((19, 6), (17, 2)); line((20, 6), (22, 3))             # arms flung up
    return g

def piece3():   # his knee raised: the shield down
    g = canvas(); put, line, box, shield, burst = tools(g)
    theseus(g, 4)
    shield(10, 12)                            # the shield, low
    line((5, 6), (8, 10))
    line((4, 5), (2, 1))                      # the sword, up
    minotaur(g, 19)
    line((20, 11), (21, 16), True)            # on one leg
    line((18, 10), (15, 10), True); line((15, 11), (15, 15), True)   # the knee raised
    line((20, 6), (22, 9)); line((18, 6), (16, 8))
    return g

def piece4():   # then strike high
    g = canvas(); put, line, box, shield, burst = tools(g)
    theseus(g, 5, lean=1, legs='lunge')
    shield(2, 7)
    line((7, 5), (10, 3)); line((10, 3), (15, 2), True)       # the sword, at his head
    burst(16, 2)
    minotaur(g, 19, lean=-2)
    line((18, 11), (17, 16), True); line((20, 11), (22, 16), True)
    line((19, 6), (22, 9)); line((18, 6), (16, 9))
    return g

def gap(g):
    # the groove left out beside a figure (a lit pixel between them)
    fig = [(x, y) for y in range(3, 20) for x in range(4, 27) if g[y][x] == DARK]
    for x, y in fig:
        for i in (-1, 0, 1):
            for j in (-1, 0, 1):
                if (x + i, y + j) not in fig and SCROLL[y + j][x + i] == '-':
                    g[y + j][x + i] = 'X'
    return g

PIECES = [gap(piece1()), gap(piece2()), gap(piece3()), gap(piece4())]

# the game's tiles (knossos/scrolls.txt: python3 art/scrolls.py > scrolls.txt):
# the four pictures (block high, strike low, block low, strike high), each
# 12 tiles of 8 x 8, by rows (Y lit, . dark): the game pairs them as this
# Minotaur fights (knossos.zt's draw_scrolls)
if __name__ == '__main__':
    frames = []
    for g in PIECES:
        for j in range(3):
            for i in range(4):
                frames.append([''.join('Y' if g[8 * j + y][8 * i + x] == 'X' else '.' for x in range(8)) for y in range(8)])
    for y in range(8):
        print(' '.join(f[y] for f in frames))
