# cut.py: the duel's figures cut from the owner's sheets (sheets/minotaur.png:
# all of the Minotaur's; sheets/duel.png: Theseus's), as they
# are: each picture found on its sheet, its ground line and the shadows
# under its feet left out, scaled down (each pixel the share of ink under
# it, half or more: ink), the Minotaur mirrored (he faces left). Nothing
# redrawn. Each sequence of the game's (poses.zt) gets the sheets' pictures
# (the same counts and the blows' active frames as before: the game's timing
# unchanged); each picture placed in its frame by the foot he stands on (his
# back foot: a lunge or a punch steps forward from it; in the air, his
# middle), at the column the game's distances count from (TB_FOOT, MB_FOOT).
# Needs numpy, scipy and Pillow (python3 art/make.py).
import os
import numpy as np
from PIL import Image
from scipy import ndimage

here = os.path.dirname(os.path.abspath(__file__))
SCALE = 0.57                 # duel.png's pixels to the Spectrum's: Theseus about 75 high
M_SCALE = 0.6                # minotaur.png's: the Minotaur about 86 high, 34 wide

def load(name):
    im = np.array(Image.open(os.path.join(here, 'sheets', name)).convert('RGB')).astype(int)
    ink = (im[:, :, 0] < 120) & (im[:, :, 1] < 120)
    # the ground lines (ink in horizontal runs 70 long) and the shadows under
    # the feet (runs 16 long, nothing 4 pixels above or below them): off
    g = ink.copy()
    H, W = ink.shape
    for y in range(H):
        r = ink[y]; x = 0
        while x < W:
            if not r[x]: x += 1; continue
            e = x
            while e < W and r[e]: e += 1
            if e - x >= 70: g[y, x:e] = False
            elif e - x >= 16:
                up = ink[max(0, y - 4), x:e].mean(); dn = ink[min(H - 1, y + 4), x:e].mean()
                if up < .25 and dn < .25: g[y, x:e] = False
            x = e
    return g

def boxes(ink):
    lab, n = ndimage.label(ndimage.binary_dilation(ink, iterations=3))
    out = []
    for s in ndimage.find_objects(lab):
        h = s[0].stop - s[0].start; w = s[1].stop - s[1].start
        if h >= 40 and w < 600: out.append((s[0].start, s[0].stop, s[1].start, s[1].stop))
    return sorted(out, key=lambda b: (b[0] // 60, b[2]))

INK = {k: load(k + '.png') for k in ('minotaur', 'duel')}
BOX = {k: boxes(INK[k]) for k in INK}

def piece(k, i, x0=None, x1=None):
    y0, y1, a, b = BOX[k][i]
    if x0 is not None: a = x0
    if x1 is not None: b = x1
    m = INK[k][y0:y1, a:b]
    # (only the picture's own blobs: a neighbour's bits inside its box left out)
    lab, n = ndimage.label(ndimage.binary_dilation(m, iterations=3))
    if n > 1:
        sz = ndimage.sum(np.ones_like(lab), lab, range(1, n + 1))
        m = m & np.isin(lab, [j + 1 for j in range(n) if sz[j] > .15 * sz.max()])
    return m

def scaled(m, k=SCALE):
    h, w = m.shape
    a = np.array(Image.fromarray((m * 255).astype(np.uint8)).resize(
        (max(1, round(w * k)), max(1, round(h * k))), Image.BOX)) / 255
    g = a >= .5
    ys = np.where(g.any(1))[0]; xs = np.where(g.any(0))[0]
    return g[ys[0]:ys[-1] + 1, xs[0]:xs[-1] + 1]

# the sheets' pictures by name (their boxes' order on the sheet: rows, then
# left to right; minotaur.png's 8 is Theseus for scale, 9 and 19 (the
# punch's and the kick's first, standing: the owner's, idle0 in their
# place, stored once with it), the speed lines
# behind the charge apart from him and left out); three of duel.png's touch
# their neighbours: cut apart where they meet (Theseus's gripping the horns:
# the Minotaur's head left out)
def pictures():
    m = {}
    for n, i in (('idle0', 2), ('idle1', 3), ('w0', 4), ('w1', 5), ('w2', 6), ('w3', 7),
                 ('p1', 10), ('p2', 11), ('p3', 12), ('p4', 13),
                 ('c0', 15), ('c1', 16), ('c2', 17), ('c3', 18), ('k1', 20), ('k2', 21),
                 ('h0', 23), ('h1', 24), ('s0', 25), ('s1', 26),
                 ('d0', 27), ('d1', 29), ('d2', 30), ('d3', 32), ('gh', 28), ('gl', 31)):
        m[n] = piece('minotaur', i)
    t = {}
    for n, i in (('i0', 10), ('i1', 11), ('w0', 12), ('w3', 14), ('w4', 15), ('b0', 16), ('b1', 17), ('b2', 18), ('b3', 19),
                 ('o0', 21), ('o1', 22), ('o2', 23), ('o3', 24), ('o4', 25), ('t1', 28), ('t4', 30),
                 ('l0', 31), ('l1', 32), ('l2', 33), ('l3', 34), ('ph', 35), ('pl', 36), ('x0', 37), ('x2', 38),
                 ('down', 42), ('win', 39), ('hand', 40), ('tuck', 41), ('dive', 44), ('land', 45)):
        t[n] = piece('duel', i)
    y0, y1, a, b = BOX['duel'][13]; t['w1'] = piece('duel', 13, a, 402)
    y0, y1, a, b = BOX['duel'][29]; t['t2'] = piece('duel', 29, 281, b); t['t3'] = piece('duel', 29, a, 281)
    y0, y1, a, b = BOX['duel'][43]; t['grab'] = piece('duel', 43, a, 627)
    M = {k: [''.join('X' if v else '.' for v in row)[::-1] for row in scaled(v, M_SCALE)] for k, v in m.items()}
    T = {k: [''.join('X' if v else '.' for v in row) for row in scaled(v)] for k, v in t.items()}
    return M, T

# each sequence: its pictures, and how far each carries him inside his
# frame (dx: toward the other, as the drawn in-betweens did: a step's
# frames 0 and 4 into it, the game moving him 8 after the second and the
# fourth; struck, thrown back 2, 4, 6, 8); a blow's active frame (act)
# where it was; Theseus's high blow a step into it (the sheet's picture
# shorter there: each of his blows lands about 20 past the Minotaur's
# front, his own about 6 to 26 past Theseus's: the Minotaur's punch drawn
# back, the sheet's arm longer; his charge from 18 behind, the sheet's
# lunge stretched: his frame's last column). Pictures named
# twice are stored once: none of those a
# turning shows before it is turned (fight.zt's t_turn_some, m_turn_some)
def F(n, dx=0, act=False): return (n, dx, act)
T_SEQ = [
    ('t_idle',  [F('i0'), F('i1')]),
    ('t_walkf', [F('w0'), F('w1', 4), F('w3'), F('w4', 4)]),
    ('t_walkb', [F('b0'), F('b1', -4), F('b2'), F('b3', -4)]),
    ('t_high',  [F('i0'), F('o0'), F('o1'), F('o2', 9), F('o3', 18, act=True), F('o4', 9), F('i0')]),
    ('t_mid',   [F('t1'), F('t2'), F('t4', act=True), F('t3')]),
    ('t_low',   [F('l0'), F('l1'), F('l2'), F('l3', act=True), F('l2'), F('l0')]),
    ('t_phigh', [F('ph'), F('ph')]),
    ('t_plow',  [F('pl'), F('pl')]),
    ('t_hurt',  [F('x0', -2), F('x0', -4), F('x2', -6), F('x2', -8)]),
    ('t_down',  [F('x0'), F('down'), F('down')]),
    ('t_win',   [F('win'), F('win')]),
    ('t_leap',  [F('grab'), F('dive'), F('dive'), F('dive'), F('hand'), F('hand'), F('tuck'), F('tuck'), F('land')]),
]
M_SEQ = [
    ('m_idle',   [F('idle0'), F('idle1')]),
    ('m_walkf',  [F('w0'), F('w1', 2), F('w2', 4), F('w3', 6)]),
    ('m_fist',   [F('idle0'), F('p1'), F('p1'), F('p2'), F('p3', -11, act=True), F('p4')]),
    ('m_charge', [F('c0', -18), F('c1', -18), F('c2', -18), F('c3', -18, act=True), F('c2', -18)]),
    ('m_kick',   [F('idle0'), F('k1'), F('k1'), F('k2', act=True), F('k1')]),
    ('m_stag',   [F('s0'), F('s1')]),
    ('m_hurt',   [F('h0', -2), F('h1', -4), F('h1', -6), F('h0', -8)]),
    ('m_down',   [F('d0'), F('d1'), F('d2'), F('d3')]),
    ('m_guardh', [F('gh')]),
    ('m_guardl', [F('gl')]),
]
AIR = {'dive', 'hand', 'tuck'}
# the frames: Theseus's 112 x 96, the Minotaur's 128 x 96; the column of
# the foot he stands on (the game's distances, as the old 80-wide frames':
# his back foot at TB_FOOT - TL, the Minotaur's at MB_FOOT - ML of the old)
TW, TH, T_FOOT = 112, 96, 40
MW, MH, M_FOOT = 128, 96, 109

def foot(r, name, facing_left):
    if name in AIR:
        xs = [x for row in r for x, c in enumerate(row) if c == 'X']
        return round(sum(xs) / len(xs))
    xs = [x for row in r[-3:] for x, c in enumerate(row) if c == 'X']
    return max(xs) if facing_left else min(xs)

def place(r, name, W, H, at, facing_left, dx):
    # the picture with its foot at column at (+ dx toward the other), kept
    # inside the frame, on its bottom line (in the air too: the game lifts him)
    w = len(r[0])
    x0 = at + (-dx if facing_left else dx) - foot(r, name, facing_left)
    x0 = max(0, min(W - w, x0))
    rows = ['.' * x0 + row + '.' * (W - w - x0) for row in r]
    return ['.' * W] * (H - len(rows)) + rows

def frames():
    M, T = pictures()
    t = [place(T[n], n, TW, TH, T_FOOT, False, dx) for s, fs in T_SEQ for n, dx, a in fs]
    m = [place(M[n], n, MW, MH, M_FOOT, True, dx) for s, fs in M_SEQ for n, dx, a in fs]
    return t, m
