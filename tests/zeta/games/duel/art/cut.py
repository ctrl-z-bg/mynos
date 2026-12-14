# cut.py: the duel's figures cut from the owner's sheets (sheets/minotaur.png:
# all of the Minotaur's; sheets/theseus.png: Theseus's, with three pictures
# of his drawn apart, ohblow1.png, ohblow2.png and leap8.png: the overhead
# blow's first two, the leap's eighth; twalk.png his walk, the owner's, at
# the Spectrum's size), as they are: each picture found on
# its sheet, scaled down (each pixel the share of ink under it, half or
# more: ink), the Minotaur mirrored (he faces left). Nothing redrawn. Each
# sequence of the game's (poses.zt) gets the sheets' pictures (the same
# counts and the blows' active frames as before, the leap a picture longer:
# the game's timing unchanged); each picture placed in its frame by the foot
# he stands on (his back foot: a lunge or a punch steps forward from it; in
# the air, his middle), at the column the game's distances count from
# (T_AT, M_AT). Needs numpy, scipy and Pillow (python3 art/make.py).
import os
import numpy as np
from PIL import Image
from scipy import ndimage

here = os.path.dirname(os.path.abspath(__file__))
# each sheet's pixels to the Spectrum's: Theseus 75 high standing (theseus.png
# 127, ohblow1.png 208, ohblow2.png and leap8.png 384; leap8.png,
# drawn larger, at three quarters of that: his crest as wide as in the others), the Minotaur 86
# (minotaur.png 153)
SCALE = {'theseus': 75 / 127, 'ohblow1': 75 / 208, 'ohblow2': 75 / 384, 'leap8': 75 / 384 * .75,
         'twalk': 1, 'minotaur': 86 / 153}

def load(name):
    im = np.array(Image.open(os.path.join(here, 'sheets', name)).convert('RGB')).astype(int)
    return (im[:, :, 0] < 120) & (im[:, :, 1] < 120)

def boxes(ink):
    lab, n = ndimage.label(ndimage.binary_dilation(ink, iterations=3))
    out = []
    for s in ndimage.find_objects(lab):
        h = s[0].stop - s[0].start; w = s[1].stop - s[1].start
        if h >= 40 and w < 600: out.append((s[0].start, s[0].stop, s[1].start, s[1].stop))
    return sorted(out, key=lambda b: (b[0] // 60, b[2]))

INK = {k: load(k + '.png') for k in SCALE}
BOX = {k: boxes(INK[k]) for k in INK}

def piece(k, i=0, y0=None):
    a0, y1, a, b = BOX[k][i]
    m = INK[k][a0 if y0 is None else y0:y1, a:b]
    # (only the picture's own blobs: a neighbour's bits inside its box left out)
    lab, n = ndimage.label(ndimage.binary_dilation(m, iterations=3))
    if n > 1:
        sz = ndimage.sum(np.ones_like(lab), lab, range(1, n + 1))
        m = m & np.isin(lab, [j + 1 for j in range(n) if sz[j] > .15 * sz.max()])
    return m

def scaled(m, k):
    h, w = m.shape
    a = np.array(Image.fromarray((m * 255).astype(np.uint8)).resize(
        (max(1, round(w * k)), max(1, round(h * k))), Image.BOX)) / 255
    g = a >= .5
    ys = np.where(g.any(1))[0]; xs = np.where(g.any(0))[0]
    return g[ys[0]:ys[-1] + 1, xs[0]:xs[-1] + 1]

# the sheets' pictures by name (their boxes' order on the sheet: rows, then
# left to right; minotaur.png's 0 and 1 its title; the charge's last, lowest,
# after the row's others; theseus.png's victory under its title: from its
# row 511). Left out, for Knossos's banks (the owner's choice, 2026-12-14):
# the kick's first and last, standing, and the stagger's second
# (minotaur.png's 13, 17 and 25: idle0 in their place, stored once with
# it), Theseus's step back (theseus.png's 6 to 9: his walk backwards,
# stored once with it)
def pictures():
    m = {}
    for n, i in (('idle0', 2), ('idle1', 3), ('w0', 4), ('w1', 5), ('w2', 6), ('w3', 7),
                 ('p0', 8), ('p1', 9), ('p2', 10), ('p3', 11), ('p4', 12),
                 ('k1', 14), ('k2', 15), ('k3', 16),
                 ('c0', 18), ('c1', 19), ('c2', 20), ('c3', 26),
                 ('h0', 21), ('h1', 22), ('h2', 23), ('s0', 24),
                 ('d0', 27), ('d1', 28), ('d2', 31), ('d3', 32), ('gh', 29), ('gl', 30)):
        m[n] = piece('minotaur', i)
    t = {}
    for n, i in (('i0', 0), ('i1', 1),
                 ('o2', 12), ('o3', 13), ('o4', 14),
                 ('t0', 15), ('t1', 16), ('t2', 17), ('t3', 18), ('l0', 19), ('l1', 20), ('l2', 21), ('l3', 22),
                 ('ph', 23), ('pl', 24), ('x0', 25), ('x1', 26), ('x2', 27), ('x3', 29), ('down', 30),
                 ('grip', 31), ('pull', 32), ('dive', 33), ('flight', 34), ('over', 35), ('hand', 36),
                 ('walk', 37), ('unfold', 39), ('land', 40)):
        t[n] = (piece('theseus', i), SCALE['theseus'])
    t['win'] = (piece('theseus', 28, 511), SCALE['theseus'])
    for n, k in (('o0', 'ohblow1'), ('o1', 'ohblow2'), ('tuck', 'leap8')):
        t[n] = (piece(k), SCALE[k])
    for i in range(4):
        t['w%d' % i] = (piece('twalk', i), SCALE['twalk'])
    M = {k: [''.join('X' if v else '.' for v in row)[::-1] for row in scaled(v, SCALE['minotaur'])] for k, v in m.items()}
    T = {k: [''.join('X' if v else '.' for v in row) for row in scaled(*v)] for k, v in t.items()}
    return M, T

# each sequence: its pictures, and how far each carries him inside his
# frame (dx: toward the other: a step's second and fourth 4 into it, the
# game moving him 8 after them; the Minotaur's walk 0, 0, 1, 4, the game
# moving him 16 at each picture, 24 into his first: his planted foot where
# it was, within a pixel (by 8s: the frames are drawn at a byte)); struck, thrown back 2, 4, 6, 8); a blow's
# active frame (act) where it was, its tip where it was (make.py's T_TIP,
# M_TIP: 79, 81, 85 past Theseus's place; 51 and 59 into the Minotaur's
# frame): the pictures carried there (Theseus's overhead blow 12 on, its
# sword come down in front; his thrust 3, his lunge 14; the Minotaur's
# punch 1 back, his kick 9), a blow's frames about it half that; his
# charge's lowest picture 101 wide, at his frame's last column: its tip 27,
# not 35. Pictures named twice are stored once: none of those a turning
# shows before it is turned (fight.zt's t_turn_some, m_turn_some)
def F(n, dx=0, act=False): return (n, dx, act)
T_SEQ = [
    ('t_idle',  [F('i0'), F('i1')]),
    ('t_walkf', [F('w0'), F('w1', 4), F('w2'), F('w3', 4)]),
    ('t_walkb', [F('w3', 4), F('w2'), F('w1', 4), F('w0')]),
    ('t_high',  [F('o0'), F('o1'), F('o2'), F('o3', 6), F('o4', 12, act=True), F('o0', 6), F('i0')]),
    ('t_mid',   [F('t0'), F('t1'), F('t3', 3, act=True), F('t2')]),
    ('t_low',   [F('l0'), F('l1', 7), F('l1', 7), F('l2', 14, act=True), F('l3', 7), F('l0')]),
    ('t_phigh', [F('ph'), F('ph')]),
    ('t_plow',  [F('pl'), F('pl')]),
    ('t_hurt',  [F('x0', -2), F('x1', -4), F('x2', -6), F('x3', -8)]),
    ('t_down',  [F('x0'), F('down'), F('down')]),
    ('t_win',   [F('win'), F('win')]),
    ('t_leap',  [F('grip'), F('pull'), F('dive'), F('flight'), F('over'), F('hand'), F('walk'), F('tuck'), F('unfold'), F('land')]),
]
M_SEQ = [
    ('m_idle',   [F('idle0'), F('idle1')]),
    ('m_walkf',  [F('w0'), F('w1'), F('w2', 1), F('w3', 4)]),
    ('m_fist',   [F('p0'), F('p1'), F('p1'), F('p2'), F('p3', -1, act=True), F('p4')]),
    ('m_charge', [F('c0'), F('c1'), F('c2'), F('c3', act=True), F('c2')]),
    ('m_kick',   [F('idle0'), F('k1'), F('k2', -4), F('k3', -9, act=True), F('idle0')]),
    ('m_stag',   [F('s0'), F('idle0')]),
    ('m_hurt',   [F('h0', -2), F('h1', -4), F('h2', -6), F('h2', -8)]),
    ('m_down',   [F('d0'), F('d1'), F('d2'), F('d3')]),
    ('m_guardh', [F('gh')]),
    ('m_guardl', [F('gl')]),
]
# the frames: Theseus's 112 x 96, the Minotaur's 128 x 96; each picture
# placed by its body's middle (its mass, what is thinner than 5 pixels left
# out: the sword, an arm, the tail), at one column (T_AT, M_AT): a pose
# shown after another steady, its legs and arms moving about it (by a foot,
# a passing step's planted one stood where the stride's back one was: the
# body 15 pixels on and back). Theseus's near his frame's left (26: the
# frame at the screen's edge, his back at 7, the dither's 4: his wall); the
# hurt's, the fall's, the win's and the leap's T_FAR further in (they reach
# up to 46 behind him), drawn T_FAR further left (fight.zt; at a wall, not
# past the screen's edge). TL, ML: their frames drawn this far left of
# their places u (u + 10, u + 9 their middles on the screen)
TW, TH, T_AT, TL, T_FAR = 112, 96, 26, 16, 20
MW, MH, M_AT, ML = 128, 96, 96, 87
T_FAR_SEQ = ('t_hurt', 't_down', 't_win', 't_leap')

def middle(r):
    g = np.array([[c == 'X' for c in row] for row in r])
    b = ndimage.binary_opening(g, structure=np.ones((5, 5)))
    return round(np.nonzero(b if b.any() else g)[1].mean())

def place(r, W, H, at, facing_left, dx):
    # the picture with its middle at column at (+ dx toward the other), kept
    # inside the frame, on its bottom line (in the air too: the game lifts him)
    w = len(r[0])
    x0 = at + (-dx if facing_left else dx) - middle(r)
    x0 = max(0, min(W - w, x0))
    rows = ['.' * x0 + row + '.' * (W - w - x0) for row in r]
    return ['.' * W] * (H - len(rows)) + rows

def frames():
    M, T = pictures()
    t = [place(T[n], TW, TH, T_AT + (T_FAR if s in T_FAR_SEQ else 0), False, dx) for s, fs in T_SEQ for n, dx, a in fs]
    m = [place(M[n], MW, MH, M_AT, True, dx) for s, fs in M_SEQ for n, dx, a in fs]
    return t, m
