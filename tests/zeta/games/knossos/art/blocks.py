# blocks.py: Knossos's blocks.txt: python3 art/blocks.py > blocks.txt
# The Knossos blocks, 32 x 28, from the isometric geometry: every line
# follows a face (2 across, 1 down), every upright stays upright.
def half(x): return (15 - x) // 2 if x < 16 else (x - 16) // 2
def ytop(x): return half(x)            # a solid block's top face: ytop..ymid
def ymid(x): return 15 - half(x)       # its sides: ymid..ybot
def ybot(x): return 27 - half(x)
def ftop(x): return 12 + half(x)       # a flat block (the floor): ftop..ybot

def grid(): return [['.'] * 32 for _ in range(28)]
def out(name, g, flat=False):
    return 'block %s%s\n' % (name, ' flat' if flat else '') + '\n'.join(''.join(r) for r in g) + '\n'

def solid(top, left, right):
    """top(x, y), left(x, h), right(x, h): 'X' or '-' inside each face; h:
    rows below the face's upper edge (1..11)"""
    g = grid()
    for x in range(32):
        for y in range(ytop(x), ybot(x) + 1):
            if y in (ytop(x), ymid(x), ybot(x)) or x in (0, 31): c = 'X'
            elif y < ymid(x): c = top(x, y)
            elif x < 16: c = left(x, y - ymid(x))
            else: c = right(x, y - ymid(x))
            g[y][x] = c
    return g

# ashlar: dressed gypsum blocks, dry-laid (no mortar): two courses a
# layer, fine joints; the lit face (left) ink, the other hatched along its
# own slope (every other line), the joints dark on both
def joint_l(x, h): return h == 6 or (h < 6 and x == 8) or (h > 6 and x in (3, 12))
def joint_r(x, h): return h == 6 or (h < 6 and x == 23) or (h > 6 and x in (19, 28))
def hatch(x, h): return 'X' if h % 2 == 1 else '-'
ashlar = solid(lambda x, y: '-', lambda x, h: '-' if joint_l(x, h) else 'X',
               lambda x, h: '-' if joint_r(x, h) else hatch(x, h))

# the floor: gypsum slabs, their joints along the axes (each tile draws its
# two far edges: the near ones are its neighbours')
def floor():
    g = grid()
    for x in range(32):
        for y in range(ftop(x), ybot(x) + 1):
            g[y][x] = 'X' if y == ftop(x) else '-'
    return g

# a larnax: a Minoan clay chest; its lid (a rim round the top), a painted
# panel on each side (a dark frame along the face, a wave inside)
def panel(x, h, x0, x1):
    if not (x0 <= x <= x1 and 2 <= h <= 9): return None
    if h in (2, 9) or x in (x0, x1): return '-'
    # a running wave: up 2, along, down 2, along (a sloping band, h 4..7)
    k = (x - x0) % 6
    w = {0: 6, 1: 5, 2: 4, 3: 4, 4: 5, 5: 6}[k]
    return '-' if h == w else 'X'
def lx_left(x, h):
    p = panel(x, h, 2, 13)
    return p if p else 'X'
def lx_right(x, h):
    p = panel(x, h, 18, 29)
    if p: return '-' if p == '-' else hatch(x, h)
    return hatch(x, h)
def lx_top(x, y):
    d = y - ytop(x); e = ymid(x) - y
    return 'X' if d == 2 or e == 2 else '-'
larnax = solid(lx_top, lx_left, lx_right)

# a Minoan column: a shaft (a cylinder, its lit side ink, its other
# hatched), and its capital, a wide cushion with a dark band; the cell's
# own box (solid), the picture narrower, the rest seen through
def column(capital=False):
    g = grid()
    cx = 15.5
    for x in range(32):
        for y in range(28):
            dx = x - cx
            if capital:                    # resting on the shaft below (its layer's foot)
                rx, top, bot = 11, 13, 20
                ry = 4
            else:                          # a layer's height: from its top to its foot
                rx, top, bot = 6, 8, 20
                ry = 2.5
            if abs(dx) > rx: continue
            # the ellipse of its top, the sides down to its foot's ellipse
            e = ry * (1 - (dx / rx) ** 2) ** 0.5
            ytop, ybot = top - e, bot + e
            if ytop <= y <= ybot:
                on_edge = abs(abs(dx) - rx) < 1 or y < ytop + 1 or y > ybot - 1 or abs(y - (top + e)) < 0.6
                if on_edge: c = 'X'
                elif y < top + e: c = '-'                           # its top face
                elif capital and top + e + 2 <= y <= top + e + 4: c = 'X'   # the capital's band
                elif dx < 0: c = 'X'                                # the lit side
                else: c = 'X' if (y % 2 == 1) else '-'              # the other, hatched
                g[y][x] = c
    return g

# rubble: stones fallen from the ceiling, a heap filling the cell's foot
# (a layer high: jumped over)
def rubble():
    g = grid()
    import random
    rr = random.Random(7)
    stones = [(9, 21, 5, 3), (16, 23, 6, 3), (23, 21, 5, 3), (12, 17, 5, 3), (20, 17, 5, 3), (16, 13, 5, 3), (6, 18, 3, 2), (26, 18, 3, 2)]
    for (cx, cy, rx, ry) in stones:
        for y in range(28):
            for x in range(32):
                d = ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2
                if d <= 1:
                    edge = d > 0.6
                    g[y][x] = 'X' if edge or (x < cx and y < cy) else ('X' if (x + y) % 2 == 0 else '-')
    return g

# Ariadne's thread on the floor (the escape: the way back): a slab with a
# bold thread across its top along one axis (x: up-left to down-right, y:
# up-right to down-left), meeting at the room's middle in her ball of
# thread. The top face: T (16, 12), L (0, 19.5), B (16, 27), R (31, 19.5)
def thread(axis):
    g = floor()
    if axis == 'x': (ax, ay), (bx, by) = (7.5, 15.75), (23.5, 23.25)
    else: (ax, ay), (bx, by) = (23.5, 15.75), (7.5, 23.25)
    import math
    for i in range(0, 161):
        t = i / 160
        x = ax + (bx - ax) * t
        y = ay + (by - ay) * t + 0.6 * math.sin(t * 2 * math.pi * 2)   # a slack thread
        for dy in (-1, 0, 1):
            xi, yi = int(round(x)), int(round(y + dy))
            if g[yi][xi] != '.': g[yi][xi] = 'X'
    return g

def ball():
    g = floor()
    cx, cy, rx, ry = 15.5, 19.5, 7, 5
    for y in range(28):
        for x in range(32):
            d = ((x - cx) / rx) ** 2 + ((y - cy) / ry) ** 2
            if d <= 1:
                # wound thread: a rim, and its turns across (every other line, slanting)
                g[y][x] = 'X' if d > 0.55 or (x + 2 * y) % 4 < 2 else '-'
    return g

# the spikes: Lore's, drawn by hand (cones on a slab)
SPIKES = '''block spikes flat
................................
................................
................................
................................
................................
................................
................................
................................
................................
................X...............
................X...............
...............XXX..............
..........X...XXXX....X.........
..........X.X-XXXXXX..X.........
.........XXX---------XXX........
....X...XXXX----X----XXX....X...
....X.X-XXXXX---X---XXXXXX..X...
...XXX---------XXX---------XXX..
..XXXX----X----XXX----X----XXX..
X-XXXXX---X---XXXXX---X---XXXXXX
X--------XXX---------XXX-------X
..X------XXX----X----XXX-----X..
....X---XXXXX---X---XXXXX--X....
......X--------XXX-------X......
........X------XXX-----X........
..........X---XXXXX--X..........
............X------X............
..............X--X..............
'''

print('; Knossos\'s blocks (SPEC C14): 32 x 28 each; X ink, - paper, . nothing.')
print('; Made by art/blocks.py: every line follows its face (2 across, 1 down).\n')
print(out('ashlar', ashlar))
print(out('slab', floor(), True))
print(SPIKES)
print(out('larnax', larnax))
print(out('column', column()))
print(out('capital', column(True)))
print(out('rubble', rubble()))
print(out('thread_x', thread('x'), True))
print(out('thread_y', thread('y'), True))
print(out('ball', ball(), True))
