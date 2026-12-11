# anim.py: the duel's animations: each action a sequence of frames, the
# in-betweens interpolated from the key poses' skeletons (theseus.py,
# minotaur.py), the motion inside the frames: a fighter stands only on
# byte edges (x a multiple of 8: drawn the fastest way, one copy kept),
# and a step's frames carry him 2, 4, 6 pixels on inside his frame; the
# game then moves him 8 and starts again. The frames are 80 wide: his
# figure's 64 and 8 either side.
import math
import theseus as T, minotaur as M

def lerp(a, b, t):
    if isinstance(a, tuple): return tuple(x + (y - x) * t for x, y in zip(a, b))
    return a + (b - a) * t
def mix(idle, pa, pb, t):
    A = dict(idle); A.update(pa); B = dict(idle); B.update(pb)
    return {k: lerp(A[k], B.get(k, A[k]), t) for k in A}
# a picture turned by quarters, clockwise (the leap's somersault): its 80 x
# 80 square about its middle
def turned(rows, q):
    for _ in range(q % 4):
        n = len(rows)
        rows = [''.join(rows[n - 1 - x][y] for x in range(n)) for y in range(n)]
    return rows
# the leap's in-betweens, turned by an eighth: scaled up 8 times by
# scale2x (EPX: the edges kept, no blur), turned, each pixel the sample at
# its centre (as RotSprite does)
def up2(rows):
    h, w = len(rows), len(rows[0]); o = [[None] * (2 * w) for _ in range(2 * h)]
    g = lambda y, x: rows[y][x] if 0 <= y < h and 0 <= x < w else '.'
    for y in range(h):
        for x in range(w):
            P, A, B, C, D = g(y, x), g(y - 1, x), g(y, x + 1), g(y, x - 1), g(y + 1, x)
            o[2 * y][2 * x] = C if C == A and C != D and A != B else P
            o[2 * y][2 * x + 1] = A if A == B and A != C and B != D else P
            o[2 * y + 1][2 * x] = C if D == C and D != B and C != A else P
            o[2 * y + 1][2 * x + 1] = B if B == D and B != A and D != C else P
    return [''.join(r) for r in o]
def rotated(rows, q):
    if q == int(q): return turned(rows, int(q))
    big = up2(up2(up2(rows))); n = len(rows); c = n / 2
    a = math.radians(q * 90); ca, sa = math.cos(a), math.sin(a)
    out = []
    for y in range(n):
        r = ''
        for x in range(n):
            dx, dy = x + .5 - c, y + .5 - c
            bx, by = int((ca * dx + sa * dy + c) * 8), int((-sa * dx + ca * dy + c) * 8)
            r += big[by][bx] if 0 <= bx < n * 8 and 0 <= by < n * 8 else '.'
        out.append(r)
    return out

# key poses beyond theseus.py's and minotaur.py's
TK = dict(T.POSES)
TK['t_breath'] = dict(neck=(26, 24), head=(28, 17), shield=(31, 38), fha=(40, 30))
TK['t_stance2'] = dict(fkn=(24, 62), fft=(18, 77), nkn=(25, 62), nft=(31, 77))      # the legs the other way
TK['t_draw'] = dict(fel=(30, 32), fha=(34, 32), sword=(0, 17), shield=(30, 37))      # the thrust drawn back
TK['t_lowdraw'] = dict(hip=(23, 51), neck=(28, 29), head=(30, 22), fsh=(29, 32), fel=(27, 41), fha=(22, 45), sword=(175, 16),
                       shield=(30, 42), fkn=(30, 63), fft=(36, 77), nkn=(15, 64), nft=(9, 77))
MK = dict(M.POSES)
MK['m_breath'] = dict(neck=(34, 29), head=(40, 21), fha=(49, 36), nha=(31, 51))
MK['m_stance2'] = dict(fkn=(28, 75), fft=(22, 93), nkn=(33, 75), nft=(38, 93))
MK['m_fist1'] = dict(fel=(41, 36), fha=(41, 25), nel=(26, 44), nha=(32, 49))          # the fist drawn back
MK['m_rear'] = dict(neck=(31, 26), head=(35, 12), fel=(43, 40), fha=(45, 32), nel=(27, 42), nha=(30, 50))   # the head reared
MK['m_knee1'] = dict(nkn=(31, 68), nft=(33, 85), fel=(43, 38), fha=(47, 30))         # the knee rising
MK['m_stag2'] = dict(neck=(36, 30), head=(43, 23), hip=(29, 57), fel=(46, 40), fha=(51, 44), nel=(24, 46), nha=(27, 54))

# the walk: a step a cycle, the back foot swung past the planted one to
# the front (in black figure his legs are one silhouette: the cycle's
# first picture serves whichever leg is in front). The body goes 16 a
# step: the frames 0 and 4 into the picture, the game moving him 8 after
# the second and the fourth. A planted foot keeps its place on the
# ground (its x in the picture less the frame's dx), the moving one is
# lifted. Feet in the stance: front 35, back 19
# Forward he advances like a hero closing in: the body leaning in and
# leading, the back leg driven through, the knee high, the foot reaching
# far out to land (lean: the body that many pixels forward, the head more)
def lean(d, **k):
    p = {}
    for n in ('hip', 'neck', 'head', 'fsh', 'fel', 'fha', 'nsh', 'shield'):
        x, y = T.IDLE[n]
        p[n] = (x + (d * 0.4 if n == 'hip' else d + 2 if n == 'head' else d), y)
    p.update(k); return p
TK['t_wf0'] = lean(3)
TK['t_wf1'] = lean(5, fft=(31, 77), nft=(22, 75))
TK['t_wf2'] = lean(6, fft=(27, 77), nft=(31, 74))
TK['t_wf3'] = lean(5, fft=(23, 77), nft=(38, 76))
TK['t_wb1'] = dict(fft=(19, 73), nft=(23, 77), crouch=2)
TK['t_wb2'] = dict(fft=(13, 74), nft=(27, 77), crouch=2)
TK['t_wb3'] = dict(fft=(15, 77), nft=(31, 77))
# the leap over the charging bull, after the Knossos bull-leaping fresco:
# the horns gripped (the first acrobat), a dive over them, the handspring
# upside down on his back (the second), the legs tucked coming down, the
# landing behind him, arms flung out (the third); drawn upright, the
# middle three turned a quarter, a half, three quarters (rot); between
# each two, their mix turned an eighth more (seven pictures in the air)
TK['t_grab'] = dict(rot=0, crouch=6, hip=(26, 47), neck=(31, 25), head=(34, 18), fsh=(32, 27), fel=(40, 25), fha=(48, 22),
                    sword=(-35, 17), nsh=(28, 27), shield=(39, 33))
TK['t_dive'] = dict(rot=1, crouch=0, hip=(27, 47), neck=(28, 23), head=(29, 16), fsh=(30, 26), fel=(33, 15), fha=(35, 5),
                    sword=(-85, 17), nsh=(25, 26), shield=(22, 36), fft=(30, 78), nft=(25, 78))
TK['t_hand'] = dict(rot=2, crouch=0, ik=0, hip=(27, 47), neck=(28, 23), head=(29, 16), fsh=(30, 26), fel=(32, 15), fha=(33, 5),
                    sword=(-100, 15), nsh=(25, 26), shield=(21, 34), fkn=(33, 60), fft=(26, 72), nkn=(31, 61), nft=(23, 73))
TK['t_tuck'] = dict(rot=3, crouch=0, ik=0, hip=(26, 50), neck=(28, 26), head=(30, 19), fsh=(30, 29), fel=(37, 36), fha=(43, 40),
                    sword=(20, 16), nsh=(25, 29), shield=(30, 40), fkn=(38, 50), fft=(35, 66), nkn=(36, 53), nft=(32, 69))
TK['t_land'] = dict(rot=4, crouch=6, fsh=(30, 27), fel=(39, 24), fha=(47, 20), sword=(-40, 17), nsh=(23, 27), shield=(12, 31),
                    fft=(39, 77), nft=(13, 77))
# a frame: (key a, key b, t, dx, active); a sequence: its name and frames
def F(a, b=None, t=1.0, dx=0, act=False): return (a, b or a, t if b else 1.0, dx, act)
T_SEQ = [
    ('t_idle',  [F('t_idle'), F('t_breath')]),
    ('t_walkf', [F('t_wf0'), F('t_wf1', dx=4), F('t_wf2'), F('t_wf3', dx=4)]),
    ('t_walkb', [F('t_idle'), F('t_wb1', dx=-4), F('t_wb2'), F('t_wb3', dx=-4)]),
    ('t_high',  [F('t_idle', 't_wind', .34), F('t_idle', 't_wind', .67), F('t_wind'),
                 F('t_wind', 't_high', .5), F('t_high', act=True), F('t_high', 't_idle', .5), F('t_high', 't_idle', .8)]),
    ('t_mid',   [F('t_draw'), F('t_draw', 't_mid', .5), F('t_mid', act=True), F('t_mid', 't_idle', .5)]),
    ('t_low',   [F('t_idle', 't_lowdraw', .5), F('t_lowdraw'), F('t_lowdraw', 't_low', .5), F('t_low', act=True),
                 F('t_low', 't_idle', .5), F('t_low', 't_idle', .8)]),
    ('t_phigh', [F('t_idle', 't_phigh', .5), F('t_phigh')]),
    ('t_plow',  [F('t_idle', 't_plow', .5), F('t_plow')]),
    ('t_hurt',  [F('t_idle', 't_hurt', .5, -2), F('t_hurt', dx=-4), F('t_hurt', 't_idle', .5, -6), F('t_hurt', 't_idle', .8, -8)]),
    ('t_down',  [F('t_hurt'), F('t_hurt', 't_down', .5), F('t_down')]),
    ('t_win',   [F('t_idle', 't_win', .5), F('t_win')]),
    ('t_leap',  [F('t_grab'), F('t_grab', 't_dive', .5), F('t_dive'), F('t_dive', 't_hand', .5), F('t_hand'),
                 F('t_hand', 't_tuck', .5), F('t_tuck'), F('t_tuck', 't_land', .5), F('t_land')]),
]
M_SEQ = [
    ('m_idle',   [F('m_idle'), F('m_breath')]),
    ('m_walkf',  [F('m_idle'), F('m_idle', 'm_walk', 1, 2), F('m_stance2', dx=4), F('m_idle', 'm_walk', 1, 6)]),
    # the fist: drawn back behind his head, then thrown at the head
    ('m_fist',   [F('m_fist1'), F('m_fist1', 'm_wind', .5), F('m_wind'), F('m_wind', 'm_swing', .5), F('m_swing', act=True),
                  F('m_swing', 'm_idle', .5)]),
    # the charge: the head reared up and back, then lowered, the horns forward
    ('m_charge', [F('m_idle', 'm_rear', .5), F('m_rear'), F('m_rear', 'm_charge', .5), F('m_charge', act=True),
                  F('m_charge', 'm_idle', .5)]),
    # the kick: the knee raised high, the foot driven at the legs
    ('m_kick',   [F('m_knee1'), F('m_raise'), F('m_raise', 'm_kick', .5), F('m_kick', act=True), F('m_kick', 'm_idle', .5)]),
    ('m_stag',   [F('m_hurt'), F('m_stag2')]),
    ('m_hurt',   [F('m_idle', 'm_hurt', .5, -2), F('m_hurt', dx=-4), F('m_hurt', 'm_idle', .5, -6), F('m_hurt', 'm_idle', .8, -8)]),
    ('m_down',   [F('m_hurt'), F('m_hurt', 'm_down', .34), F('m_hurt', 'm_down', .67), F('m_down')]),
    ('m_guardh', [F('m_guardh')]),
    ('m_guardl', [F('m_guardl')]),
]

def pad(rows, left, right): return ['.' * left + r + '.' * right for r in rows]
def t_frame(f, sword=True):
    a, b, t, dx, act = f
    p = mix(T.IDLE, TK[a], TK[b], t)
    q = round(p.pop('rot', 0) * 2) / 2
    return rotated(pad(T.theseus(sword_drawn=sword, **p), 8 + dx, 8 - dx), q)
def m_frame(f):
    a, b, t, dx, act = f
    p = mix(M.IDLE, MK[a], MK[b], t)
    # (drawn facing right, mirrored: his dx toward Theseus, to the left)
    return pad(M.minotaur(**p), 8 - dx, 8 + dx)
