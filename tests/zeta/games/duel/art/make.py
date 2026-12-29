# make.py: the duel's art files: python3 art/make.py (in tests/zeta/games/duel):
# theseus.txt, minotaur.txt (frames side by side, a column of spaces
# between: sprite … figure; cut from the owner's sheets by art/cut.py),
# poses.zt, tiles.txt (the vase's ornament, the health bars: tiles … txt)
import os, sys
here = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, here)
out = os.path.dirname(here)
import numpy as np
from scipy import ndimage
import cut
def sheet(frames):
    h = max(len(f) for f in frames)
    return '\n'.join(' '.join(f[y] for f in frames) for y in range(h)) + '\n'
t_rows, m_rows = cut.frames()
# the Minotaur's idle, his feet still (the owner's, 2026-12-21: they moved
# between its two frames): the second sways 2 pixels left from the chest
# down (the head in place), so its rows go back right, 1 from row 38, 2
# from row 52 (the legs then over the first's), and its feet (rows 84 on)
# are the first's
IDLE2 = 1                                   # (M_IDLE_A + 1: the frames as cut.py gives them)
def idle_still(f0, f1):
    out = []
    for y, r in enumerate(f1):
        if y >= 84: out.append(f0[y]); continue
        k = 2 if y >= 52 else 1 if y >= 38 else 0
        out.append(('.' * k + r)[:len(r)])
    return out
m_rows[IDLE2] = idle_still(m_rows[0], m_rows[IDLE2])
# Theseus without his sword (a sword held out is not him): what is thinner
# than 3 pixels left out
def body(rows):
    g = np.array([[c == 'X' for c in r] for r in rows])
    g = ndimage.binary_opening(g, structure=np.ones((3, 3)))
    return [''.join('X' if v else '.' for v in r) for r in g]
t_body = [body(r) for r in t_rows]
# the bull's head on his shield, not the sheet's studs (the owner's,
# 2026-12-29: shield.py); only in the pictures: where blows land is
# measured on the frames as cut, as before
import shield
with open(os.path.join(out, 'theseus.txt'), 'w') as f: f.write(sheet([shield.bull(r) for r in t_rows]))
with open(os.path.join(out, 'minotaur.txt'), 'w') as f: f.write(sheet(m_rows))
# each sequence's first frame and its length; where blows land, measured
# on the pictures: each frame's body front at the head's, the chest's and
# the legs' height, and on a blow's active frames the tip of what strikes,
# at its height. Theseus faces right (his fronts the rightmost), the
# Minotaur left (the leftmost). Theseus's counted from his place u (the
# frame drawn TL left of it), the Minotaur's from his frame's left edge
# (drawn ML left of his u: fight.zt subtracts it). poses.zt.
TL, ML = cut.TL, cut.ML
# each of Theseus's frames: drawn TL left of his place, and T_FAR more (cut.py)
t_far = [cut.T_FAR if n in cut.T_FAR_SEQ else 0 for n, fs in cut.T_SEQ for f in fs]
def z(v, d): return d if v is None else v
def band_x(rows, y0, y1, pick):
    xs = [x for y in range(y0, min(y1, len(rows))) for x, c in enumerate(rows[y]) if c != '.']
    return pick(xs) if xs else None
TB = {'H': (0, 43), 'M': (43, 67), 'L': (67, 96)}          # Theseus's heights (his head and shoulders, chest, legs)
MB = {'H': (0, 39), 'M': (39, 65), 'L': (65, 96)}          # the Minotaur's
T_BLOWS = {'t_high': 'H', 't_mid': 'M', 't_low': 'L'}
M_BLOWS = {'m_fist': 'H', 'm_charge': 'M', 'm_kick': 'L'}
lines = ["# poses.zt: the duel's animations and where blows land (made by",
         "# art/make.py from the pictures; no game line: part of the game that",
         "# uses \"duel\"): each sequence's first frame (_A) and its frames (_N)", ""]
for seqs in (cut.T_SEQ, cut.M_SEQ):
    k = 0
    for n, fs in seqs:
        lines.append('const %s_A = %d' % (n.upper(), k)); lines.append('const %s_N = %d' % (n.upper(), len(fs))); k += len(fs)
lines.append('const TL = %d                         # Theseus\'s frames drawn this far left of his place (u)' % TL)
lines.append('const T_FAR = %d                      # his hurt\'s, fall\'s, win\'s and leap\'s this much more (from T_HURT_A on)' % cut.T_FAR)
lines.append('const ML = %d                         # the Minotaur\'s' % ML)
t_tip = []; m_tip = []
for n, fs in cut.T_SEQ:
    for f in fs:
        i = len(t_tip)
        # (the high blow's landing: the sheet's sword come down in front, its
        # tip at whatever height)
        if not f[2]: t_tip.append('0'); continue
        y0, y1 = (0, cut.TH) if n == 't_high' else TB[T_BLOWS[n]]
        t_tip.append(str(band_x(t_rows[i], y0, y1, max) - TL))
for n, fs in cut.M_SEQ:
    for f in fs:
        i = len(m_tip)
        # (the kick, LOW: the sheet's foot driven at the waist, its tip from there down)
        if not f[2]: m_tip.append('255'); continue
        y0, y1 = (MB['M'][0], MB['L'][1]) if n == 'm_kick' else MB[M_BLOWS[n]]
        m_tip.append(str(band_x(m_rows[i], y0, y1, min)))
for b in 'HML':
    lines.append('const TF_%s: rom u8[] = [%s]' % (b, ', '.join(str(max(0, z(band_x(r, *TB[b], max), TL + k) - TL - k)) for r, k in zip(t_body, t_far))))
for b in 'HML':
    # (less ML, modulo 256: u + it his front, as u - ML + the column)
    lines.append('const MF_%s: rom u8[] = [%s]' % (b, ', '.join(str((z(band_x(r, *MB[b], min), 255) - ML) % 256) for r in m_rows)))
# the Minotaur's back, floundering with his back turned (S_BACK: his fall's
# first and second pictures; over on it, the third, it reaches further): the leap's landing changes the sides (u to
# MIRROR - u, fight.zt), his frames not yet turned (drawn where he was:
# MIRROR - ML - u, BACKX), so Theseus's tip (turned) at 255 - u - T_TIP on
# the screen, his back at MIRROR - ML - u + the column: it lands when
# u + T_TIP reaches the Minotaur's u less M_BACKN
MIRROR = 240
k = 0
for n, fs in cut.M_SEQ:
    if n == 'm_down':
        back = max(band_x(m_rows[k + i], 0, cut.MH, max) for i in range(2))
    k += len(fs)
m_backn = back - ML - (255 - MIRROR)
assert 0 <= m_backn < 64
lines.append('const M_BACKN = %d                   # his back, turned (struck from behind): his u less this' % m_backn)
lines.append('const T_TIP: rom u8[] = [%s]          # his blow\'s tip (0: none)' % ', '.join(t_tip))
lines.append('const M_TIP: rom u8[] = [%s]          # the Minotaur\'s (255: none)' % ', '.join(m_tip))
with open(os.path.join(out, 'poses.zt'), 'w') as f:
    f.write('\n'.join(lines) + '\n')
# the tiles: K ink (black), . paper (the vase's ground)
T = {}
T['blank'] = ['........'] * 8
# the Greek key, 16 x 16 (2 x 2 tiles): its border above, a key spiralling
# in from the baseline, the baseline and a border below
KEY = ["KKKKKKKKKKKKKKKK",
       "................",
       "KKKKKKKKKKKKK...",
       "K...........K...",
       "K.KKKKKKKKK.K...",
       "K.K.......K.K...",
       "K.K.KKKKK.K.K...",
       "K.K.K...K.K.K...",
       "K.K.K.KKK.K.K...",
       "K.K.K.....K.K...",
       "K.K.KKKKKKK.K...",
       "K.K.........K...",
       "K.KKKKKKKKKKK...",
       "K...............",
       "KKKKKKKKKKKKKKKK",
       "................"]
T['key_tl'] = [r[:8] for r in KEY[:8]]; T['key_tr'] = [r[8:] for r in KEY[:8]]
T['key_bl'] = [r[:8] for r in KEY[8:]]; T['key_br'] = [r[8:] for r in KEY[8:]]
T['ground'] = ['........'] * 6 + ['KKKKKKKK'] * 2
T['line'] = ['........'] * 3 + ['KKKKKKKK'] + ['........'] * 4
# a ray: a black triangle 7 wide at its foot, 16 tall
ray = []
for y in range(16):
    half = (y * 4) // 16
    ray.append(''.join('K' if abs(x - 3) <= half else '.' for x in range(8)))
T['ray_t'] = ray[:8]; T['ray_b'] = ray[8:]
T['bottom'] = ['KKKKKKKK', '........', 'KKKKKKKK', 'KKKKKKKK'] + ['........'] * 4
# Asterion's strength: horns of consecration (the owner's, mynos-4zav.30),
# 12 pixels in their two cells, a deep U on a thin base no wider than them, a line of
# clay above (under the names); each one gone, clay (blank)
HORNS = ["................",
         "..K..........K..",
         "..KK........KK..",
         "..KK........KK..",
         "..KKK......KKK..",
         "..KKKK....KKKK..",
         "..KKKKK..KKKKK..",
         "..KKKKKKKKKKKK.."]
T['horns_l'] = [r[:8] for r in HORNS]; T['horns_r'] = [r[8:] for r in HORNS]
# Theseus's: the labrys, the double axe he gathers in the labyrinth (the
# owner's choice), two wedge blades on its shaft, as wide as the horns
LABRYS = ["................",
          "...KK..KK..KK...",
          "...KKK.KK.KKK...",
          "...KKKKKKKKKK...",
          "...KKKKKKKKKK...",
          "...KKK.KK.KKK...",
          "...KK..KK..KK...",
          ".......KK......."]
T['labrys_l'] = [r[:8] for r in LABRYS]; T['labrys_r'] = [r[8:] for r in LABRYS]
# the Minotaur's snort (the owner's, mynos-4zav.33): a puff at his
# nostril, then a cloud there (the puff drifting a cell on), white ('W':
# not BRIGHT, the clay as it is), each about as wide either way (drawn
# so as he faces either side)
T['puff_a'] = ["........",
               "........",
               "....W...",
               "..WW.W..",
               ".WWWWW..",
               "..WWW.W.",
               "...W....",
               "........"]
T['puff_b'] = ["...W.W..",
               "..WWWWW.",
               ".WWWWWWW",
               "WWWWWWW.",
               ".WWWWWWW",
               "WWWWWWW.",
               ".W.WWW..",
               "....W..."]
names = list(T)
with open(os.path.join(out, 'tiles.txt'), 'w') as f:
    f.write(' '.join(T[n][0] for n in names) + '\n')
    for y in range(1, 8): f.write(' '.join(T[n][y] for n in names) + '\n')
with open(os.path.join(out, 'tiles.names'), 'w') as f:
    f.write(' '.join(names) + '\n')
print(' '.join(names))
