# blocks.py: Knossos's blocks.txt: python3 art/blocks.py > blocks.txt
# The Knossos blocks, 32 x 28, from the isometric geometry: every line
# follows a face (2 across, 1 down), every upright stays upright.
import os, sys
def half(x): return (15 - x) // 2 if x < 16 else (x - 16) // 2
def ytop(x): return half(x)            # a solid block's top face: ytop..ymid
def ymid(x): return 15 - half(x)       # its sides: ymid..ybot
def ybot(x): return 27 - half(x)
def ftop(x): return 12 + half(x)       # a flat block (the floor): ftop..ybot

def grid(): return [['.'] * 32 for _ in range(28)]
# inset N: solid only in the square N units inside its cell each side (the
# walkers come as near as it is drawn): a round one's half-width r pixels
# is r sqrt 2 units across (16 the cell's), a square one's r
def out(name, g, flat=False, inset=0):
    return 'block %s%s%s\n' % (name, ' flat' if flat else '', ' inset %d' % inset if inset else '') + '\n'.join(''.join(r) for r in g) + '\n'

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
# two far edges: the near ones are its neighbours'); a light stipple on
# them, in rows along the axes, so a pit (no slab: black) shows at once
def floor(stipple=True):
    g = grid()
    for x in range(32):
        for y in range(ftop(x), ybot(x) + 1):
            g[y][x] = 'X' if y == ftop(x) else '-'
            u, v = x - 2 * y, x + 2 * y        # along the two axes
            if stipple and y > ftop(x) + 1 and y < ybot(x) and u % 8 == 4 and v % 8 == 0: g[y][x] = 'X'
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

# a Minoan column (as at Knossos: its shaft wider at the top than at its
# foot, a cushion capital between two mouldings, a square abacus on it):
# a solid of revolution drawn as discs from its foot up, its lit side ink,
# its other hatched, its outline ink; the cell's own box (solid), the
# picture narrower, the rest seen through. r(y): its radius on line y
def turned(r, y0, y1, rings=(), top=False):
    g = grid(); cx = 15.5
    for y in range(y1, y0 - 1, -1):
        rx = r(y)
        if rx <= 0: continue
        ry = max(1.0, rx * 0.45)
        for py in range(28):
            for px in range(32):
                dx, dy = px + .5 - cx, py + .5 - y
                if (dx / rx) ** 2 + (dy / ry) ** 2 <= 1:
                    g[py][px] = 'X' if dx < -1 else ('X' if py % 2 == 1 else '-')
    def arc(y, rx, front=True, fill=None):
        ry = max(1.0, rx * 0.45)
        for py in range(28):
            for px in range(32):
                dx, dy = px + .5 - cx, py + .5 - y
                d = (dx / rx) ** 2 + (dy / ry) ** 2
                if fill and d <= 0.55: g[py][px] = fill
                elif 0.55 < d <= 1.25 and (dy > 0 or not front): g[py][px] = 'X'
    for y in rings: arc(y, r(y))
    if top: arc(y0, r(y0), front=False, fill='-')
    # the outline: ink where the picture meets the clear
    out = [row[:] for row in g]
    for py in range(28):
        for px in range(32):
            if g[py][px] != '.' and any(not (0 <= px + a < 32 and 0 <= py + b < 28) or g[py + b][px + a] == '.' for a, b in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                out[py][px] = 'X'
    return out

# a black outline on a column's left (the owner's, 2026-12-22: against the
# lit wall behind, its left edge was lost): a pixel of paper before each
# line's first ink, the wall behind hidden there
def left_outline(g):
    for row in g:
        for px in range(1, 32):
            if row[px] != '.':
                if row[px - 1] == '.': row[px - 1] = '-'
                break
    return g

# the shaft in two layers, wider as it rises: its foot (4.5 to 5.5), its
# upper part (5.5 to 6.5); a layer is 12 lines, its axis from 20 up to 8
def shaft(rbot, rtop): return turned(lambda y: rbot + (rtop - rbot) * (20 - y) / 12, 8, 20)
# (the owner's, 2026-12-21: three quarters as wide as they were: they hid
# too much; the Minoan taper kept, wider as it rises)
SLIM = 0.75
def capital():
    # (from its foot up) the shaft's top, the lower moulding, the cushion
    # (bulging), the upper moulding; then the abacus, a square slab
    import math
    def r(y):
        if y >= 18: return 6.5 * SLIM
        if y >= 16: return 7.8 * SLIM
        if y >= 11: return (7.8 + 3.2 * math.sin(math.pi * (16 - y) / 5)) * SLIM
        if y >= 9: return 8.2 * SLIM
        return 0
    g = turned(r, 9, 20, rings=(16, 11))
    # the abacus: a square slab along the axes (a rhombus 2 across, 1 down),
    # its top face paper, its two sides ink and hatched, 3 lines thick
    cx, cyt, hw = 15.5, 5.5, round(11 * SLIM)
    for py in range(28):
        for px in range(32):
            dx = abs(px + .5 - cx)
            if dx > hw: continue
            up, dn = cyt - (hw - dx) / 2, cyt + (hw - dx) / 2
            if up <= py + .5 <= dn:
                g[py][px] = 'X' if abs(py + .5 - up) < 1 or abs(py + .5 - dn) < 1 or dx > hw - 1 else '-'
            elif dn < py + .5 <= dn + 3:
                g[py][px] = 'X' if (px < cx or py % 2 == 1 or py + .5 > dn + 2) else '-'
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

# the thread turning in the middle of a cell, from one side to another
# (the middle of its edge: west -x upper left, east +x lower right, north
# -y upper right, south +y lower left), a curve round the middle
EDGE = {'w': (7.5, 15.75), 'e': (23.5, 23.25), 'n': (23.5, 15.75), 's': (7.5, 23.25)}
BEND = {'nw': (15.5, 21.5), 'ne': (11.5, 19.5), 'sw': (19.5, 19.5), 'se': (15.5, 17.5)}
def thread_turn(t):
    g = floor()
    (ax, ay), (cx, cy), (bx, by) = EDGE[t[0]], BEND[t], EDGE[t[1]]
    for i in range(0, 161):
        t = i / 160
        x = (1 - t) ** 2 * ax + 2 * (1 - t) * t * cx + t * t * bx
        y = (1 - t) ** 2 * ay + 2 * (1 - t) * t * cy + t * t * by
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

# outside the palace (mynos-4zav.15): grass, a lawn without the slabs'
# joints, a light stipple of blades (one in a few, in a regular scatter,
# two lines tall)
def grass():
    g = floor()
    for x in range(32):
        for y in range(ftop(x), ybot(x) + 1):
            g[y][x] = '-'
    for x in range(32):
        for y in range(ftop(x) + 1, ybot(x)):
            if (x * 5 + y * 3) % 13 == 0 and g[y - 1][x] == '-': g[y][x] = g[y - 1][x] = 'X'
    return g

# a hedge, the courtyard's edge, clipped: its top a regular leafy stipple,
# its sides rows of leaves (small dark marks, staggered), the lit side ink,
# the other hatched
def hedge_top(x, y): return 'X' if (x + 2 * y) % 4 == 0 and y % 2 == 0 else '-'
def hedge_l(x, h): return '-' if h % 3 == 1 and (x + h // 3 * 2) % 4 == 0 else 'X'
def hedge_r(x, h): return '-' if h % 3 == 1 and (x + h // 3 * 2) % 4 == 0 else hatch(x, h)
def hedge(): return solid(hedge_top, hedge_l, hedge_r)

# the labyrinth of Knossos's coins (a square maze), carved on an ashlar's
# faces: the city's own sign, at its entrance and in some of its rooms
MAZE = ['XXXXXXXXXXX',
        'X.........X',
        'X.XXXXXXX.X',
        'X.X.....X.X',
        'X.X.XXX.X.X',
        'X.X.X.X.X.X',
        'X.X.X...X.X',
        'X.X.XXXXX.X',
        'X.X.......X',
        'X.XXXXXXXXX',
        'X..........']
def maze_l(x, h):
    if 2 <= x <= 12 and 1 <= h <= 11 and MAZE[h - 1][x - 2] == 'X': return '-'
    return 'X'
def maze_r(x, h):
    if 19 <= x <= 29 and 1 <= h <= 11 and MAZE[h - 1][x - 19] == 'X': return '-'
    return hatch(x, h)
maze = solid(lambda x, y: '-', maze_l, maze_r)

# the horns of consecration on the palace's top (a bull's horns in stone):
# a plinth along the wall (its x axis), a horn rising at each end, curving
# out
def horns():
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from cel import Pic, INK
    p = Pic(32, 28)
    # the plinth: a low block along the wall, its top paper, its face ink
    p.poly([(4, 15), (16, 9), (28, 15), (16, 21)], fill=lambda x, y: '-')
    p.poly([(4, 15), (16, 21), (16, 25), (4, 19)], fill=INK)
    p.poly([(16, 21), (28, 15), (28, 19), (16, 25)], fill=lambda x, y: 'X' if y % 2 else '-')
    # the horns, at the plinth's two ends along the wall (up-left,
    # down-right), thick at the root, curving out to their tips
    for (bx, by), (mx, my), (tx, ty) in (((9, 15), (7, 8), (3, 2)), ((23, 19), (24, 12), (28, 6))):
        p.cap((bx, by), (mx, my), 2.6, fill=INK)
        p.cap((mx, my), (tx, ty), 1.6, fill=INK)
    return p.g

# a rock to sit on (Ariadne's): a boulder, lit above and to the left
def rock():
    g = grid()
    import random
    rr = random.Random(3)
    cx, cy, rx, ry = 15.5, 18.5, 13, 8.5
    for y in range(28):
        for x in range(32):
            dx, dy = (x + .5 - cx) / rx, (y + .5 - cy) / ry
            wob = 1 + 0.08 * ((x * 7 + y * 3) % 5 - 2) / 2
            d = dx * dx + dy * dy
            if d <= wob:
                edge = d > wob * 0.8
                lit = dx + dy < -0.2
                g[y][x] = 'X' if edge or lit else ('X' if (x + y) % 3 == 0 else '-')
    for (x, y) in ((12, 16), (13, 17), (13, 18), (14, 19), (20, 20), (21, 21)): g[y][x] = '-'   # cracks
    return g

# decorations (mynos-4zav.23): what the labyrinth keeps. A skeleton on the
# floor: a hero before Theseus, on his back, head at the slab's far point
# (the owner's: human, not a fish's bones): the skull and its eyes and
# teeth, the neck, a ribcage (its ribs across), the spine, the pelvis, an
# arm raised by the head, the other flung out, a leg straight, one bent;
# its bones lit on the dark slab. Drawn by hand on the slab's lines 12 to
# 27; the second as in a mirror
SKELETON = [
"................................",  # 12
"..............XXXX..............",  # 13 skull
".............XXXXXX.............",  # 14
"........X....X-XX-X.............",  # 15 eyes; a hand raised
"........X.....X--X..............",  # 16 jaw, teeth
".........X.....XX...............",  # 17 neck
"..........XXXXXXXXXXXXX.........",  # 18 shoulders; the other arm out
"............XX-X-XX....XX.......",  # 19 ribs
"............X-X-X-X......XX.....",  # 20
".............XX-XX..............",  # 21
"...............X................",  # 22 spine
".............XXXXX..............",  # 23 pelvis
"............X.....XX............",  # 24 thighs: one straight, one bent
"............X.......X...........",  # 25 shins
".............X....X.............",  # 26 feet
"................................"]  # 27
def skeleton(turn=False):
    g = floor(stipple=False)
    for k, row in enumerate(SKELETON):
        for x, c in enumerate(row):
            if c == '.': continue
            px = 31 - x if turn else x
            assert g[12 + k][px] != '.', (px, 12 + k)    # all of him on the slab
            g[12 + k][px] = c
    return g

# a pithos: one of the palace's great storage jars, standing on the floor:
# its narrow foot, its wide belly, its shoulder, its neck and rim (dark
# inside), two rope bands round it
def pithos():
    def r(y):
        if y < 5 or y > 21: return 0
        if y <= 6: return 5.0                            # the rim
        if y <= 8: return 3.8                            # the neck
        if y <= 10: return 3.8 + (y - 8) * 1.8           # the shoulder
        if y <= 15: return 7.6                           # the belly
        return 7.6 - (y - 15) * 0.75                     # to the foot
    return turned(r, 5, 21, rings=(11, 16), top=True)

# a stone lamp on its pedestal (as found in the palace): a foot, a stem, a
# wide bowl, its flame burning above
def lamp():
    def r(y):
        if 19 <= y <= 21: return 5.0                     # the foot
        if 13 <= y < 19: return 1.6                      # the stem
        if 10 <= y < 13: return 5.5 - (y - 10) * 1.0     # the bowl
        return 0
    g = turned(r, 10, 21, top=True)
    # the flame: a teardrop above the bowl's middle, lit, its heart dark
    cx = 15.5
    for y in range(1, 10):
        w = {1: 0.5, 2: 0.8, 3: 1.2, 4: 1.7, 5: 2.1, 6: 2.4, 7: 2.5, 8: 2.2, 9: 1.6}[y]
        for x in range(32):
            if abs(x + .5 - cx) <= w: g[y][x] = 'X'
    for (x, y) in ((15, 6), (16, 6), (15, 7), (16, 5)): g[y][x] = '-'
    return g

# Hermes's altar (mynos-4zav.26, the owner's: a solid block, as altars
# are, wings standing out from its sides): a block narrower than the cell
# (x 9..22), its top dark and rimmed, its lit face ink with a moulding,
# the other hatched; a wing from each upper side, rising out to the
# cell's edges, its feathers notched (solid: the block, inset 1)
ALTAR_WING = [
    "XX..........",
    "XXX.........",
    ".XXX........",
    "X-XXX.......",
    "XX-XXX......",
    ".XX-XXX.....",
    "X.XX-XXX....",
    "XX.XX-XXX...",
    ".XX.XX-XXX..",
    "X.XX.XX-XXX.",
    "XX.XX.XX-XXX",
    ".XX.XX.XXXXX",
    "..XX.XX.XXXX",
    "....XX.XXXXX",
    "......XXXXX.",
]
def altar():
    g = grid()
    cx, hw, ty, body = 15.5, 7, 15, 8
    hh = hw / 2
    for x in range(9, 23):
        d = abs(x + .5 - cx) / hw
        yt = int(round(ty - hh * (1 - d))); yn = int(round(ty + hh * (1 - d)))
        for y in range(yt, yn + 1):
            g[y][x] = 'X' if y in (yt, yn) or x in (9, 22) else '-'
        for y in range(yn + 1, yn + body + 1):
            k = y - yn
            edge = (y == yn + body) or x in (9, 22)
            if x < 16: g[y][x] = '-' if k == 2 and not edge else 'X'
            else: g[y][x] = 'X' if edge or k == 2 or y % 2 else '-'
    for j, row in enumerate(ALTAR_WING):
        for i, c in enumerate(row):
            if c != '.': g[j][i] = c; g[j][31 - i] = c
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
print(out('column', left_outline(shaft(4.5 * SLIM, 5.5 * SLIM)), inset=5))   # 5.8 across
print(out('capital', left_outline(capital()), inset=4))              # its abacus 8 square
print(out('rubble', rubble()))
print(out('thread_x', thread('x'), True))
print(out('thread_y', thread('y'), True))
print(out('thread_ne', thread_turn('ne'), True))    # 10: the ball's (gone: the thread turns in the middle)
print(out('shaft', left_outline(shaft(5.5 * SLIM, 6.5 * SLIM)), inset=5))   # 6.9
print(out('grass', grass(), True))
print(out('thread_nw', thread_turn('nw'), True))    # 13: the hedge's, gone with the courtyard's edges
print(out('maze', maze))
print(out('horns', horns()))
print(out('thread_sw', thread_turn('sw'), True))
print(out('thread_se', thread_turn('se'), True))
# decorations (mynos-4zav.23): 18 to 22 (labyrinth.zt's SKELETON, PITHOS,
# LAMP, ALTAR), before the painted ones (the engine wants those last)
print(out('skeleton', skeleton(), True))
print(out('skeleton_r', skeleton(True), True))
print(out('pithos', pithos(), inset=3))                # 10.7
print(out('lamp', lamp(), inset=4))                    # 7.8 (its foot, its bowl)
print(out('altar', altar(), inset=1))                  # 22: Hermes's (14 across, its wings not solid)
# the bull-leaping fresco (art/fresco.py): painted on six ashlars' left
# faces (the north wall's, as seen), three across, two courses: 16 x 12
# each, the engine painting them over the ashlar as it draws them
import fresco
FR = fresco.picture()
for row, course in ((0, 't'), (12, 'b')):
    for k, part in enumerate('lmr'):
        print('block fresco_%s%s face ashlar left' % (course, part))
        print('\n'.join(r[16 * k:16 * k + 16] for r in FR[row:row + 12]) + '\n')

# the gates (mynos-4zav.25): a bronze portcullis shut in a doorway, painted
# on the two ashlars that close it (z 1 and 2: the upper course first),
# the dark beyond between its bars: on the north wall's left faces, on the
# west wall's right ones (and a front wall's low doorway, its lower course
# on the face seen); its bars, two crossbars, their spiked feet
def gate():
    g = [['-'] * 16 for _ in range(24)]
    for x in range(16): g[0][x] = 'X'
    for y in range(1, 24):
        for x in (1, 2, 5, 6, 9, 10, 13, 14):
            g[y][x] = 'X' if x in (1, 5, 9, 13) else ('X' if y % 4 == 0 else '-')
    for by in (5, 15):
        for x in range(16):
            g[by][x] = 'X'
            g[by + 1][x] = 'X' if x % 2 == 0 else '-'
    for x in (1, 5, 9, 13):
        g[22][x] = 'X'; g[23][x] = 'X'; g[23][x + 1] = '-'
    return [''.join(r) for r in g]
GT = gate()
for side in ('left', 'right'):
    for half, rows in (('hi', GT[:12]), ('lo', GT[12:])):
        print('block gate_%s%s face ashlar %s' % (half, side[0], side))
        print('\n'.join(rows) + '\n')
# the signs beside a shut gate: painted by the game (knossos.zt's sign():
# palace.face), a map of the rooms round it; blank here
for side in ('left', 'right'):
    print('block sign_%s face ashlar %s' % (side[0], side))
    print('\n'.join(['-' * 16] * 12) + '\n')

