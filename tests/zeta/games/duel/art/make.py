# make.py: the duel's art files from art/*.py: python3 art/make.py (in
# tests/zeta/games/duel): theseus.txt, minotaur.txt (frames side by side,
# a column of spaces between: sprite … figure), tiles.txt (the vase's
# ornament, the health bars: tiles … txt)
import os, sys
here = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, here)
from theseus import theseus, POSES as TP
from minotaur import minotaur, POSES as MP
out = os.path.dirname(here)
def sheet(frames):
    h = max(len(f) for f in frames)
    return '\n'.join(' '.join(f[y] for f in frames) for y in range(h)) + '\n'
with open(os.path.join(out, 'theseus.txt'), 'w') as f:
    f.write(sheet([theseus(**o) for o in TP.values()]))
with open(os.path.join(out, 'minotaur.txt'), 'w') as f:
    f.write(sheet([minotaur(**o) for o in MP.values()]))
# the poses' numbers and where blows land, measured on the drawings: for
# each frame the body's front at the head's, the chest's and the legs'
# height (Theseus without his sword: a sword held out is not him), and for
# a blow the tip of what strikes, at its height. Theseus faces right (his
# fronts the rightmost), the Minotaur left (the leftmost). poses.zt.
def z(v, d): return d if v is None else v
def band_x(rows, y0, y1, pick):
    xs = [x for y in range(y0, min(y1, len(rows))) for x, c in enumerate(rows[y]) if c != '.']
    return pick(xs) if xs else None
TB = {'H': (0, 26), 'M': (26, 50), 'L': (50, 80)}          # Theseus's heights
MB = {'H': (0, 34), 'M': (34, 62), 'L': (62, 96)}          # the Minotaur's
T_BLOWS = {'t_high': 'H', 't_mid': 'M', 't_low': 'L'}
M_BLOWS = {'m_swing': 'H', 'm_charge': 'M', 'm_kick': 'L'}
lines = ["# poses.zt: the duel's frames and where blows land (made by art/make.py",
         "# from the drawings; no game line: part of the game that uses \"duel\")", ""]
tf = {}; mf = {}
for k, n in enumerate(TP): tf[n] = k; lines.append('const %s = %d' % (n.upper(), k))
for k, n in enumerate(MP): mf[n] = k; lines.append('const %s = %d' % (n.upper(), k))
for b in 'HML':
    lines.append('const TF_%s: rom u8[] = [%s]          # Theseus\'s front, %s' % (b, ', '.join(
        str(z(band_x(theseus(sword_drawn=False, **o), *TB[b], max), 0)) for o in TP.values()), b))
for b in 'HML':
    lines.append('const MF_%s: rom u8[] = [%s]          # the Minotaur\'s, %s' % (b, ', '.join(
        str(z(band_x(minotaur(**o), *MB[b], min), 255)) for o in MP.values()), b))
lines.append('const T_TIP: rom u8[] = [%s]          # his blow\'s tip (0: none)' % ', '.join(
    str(band_x(theseus(**o), *TB[T_BLOWS[n]], max)) if n in T_BLOWS else '0' for n, o in TP.items()))
lines.append('const M_TIP: rom u8[] = [%s]          # the Minotaur\'s (255: none)' % ', '.join(
    str(band_x(minotaur(**o), *MB[M_BLOWS[n]], min)) if n in M_BLOWS else '255' for n, o in MP.items()))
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
# the health bars: full, empty (its outline), the ends
T['bar_full'] = ['........', 'KKKKKKKK', 'KKKKKKKK', 'KKKKKKKK', 'KKKKKKKK', 'KKKKKKKK', 'KKKKKKKK', '........']
T['bar_empty'] = ['........', 'KKKKKKKK', '........', '........', '........', '........', 'KKKKKKKK', '........']
names = list(T)
with open(os.path.join(out, 'tiles.txt'), 'w') as f:
    f.write(' '.join(T[n][0] for n in names) + '\n')
    for y in range(1, 8): f.write(' '.join(T[n][y] for n in names) + '\n')
with open(os.path.join(out, 'tiles.names'), 'w') as f:
    f.write(' '.join(names) + '\n')
print(' '.join(names))
