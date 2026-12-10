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
