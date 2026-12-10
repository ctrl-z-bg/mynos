# Theseus in profile, facing right (the duel): black-figure, from a skeleton
import sys, math
sys.path.insert(0, '.')
from bf import Fig
W, H = 64, 80
IDLE = dict(hip=(24, 47), neck=(26, 23), head=(28, 16),
            fsh=(28, 26), fel=(35, 33), fha=(40, 29), sword=(-50, 17),     # sword: its angle (degrees, 0 = right, - up), its length
            nsh=(23, 26), shield=(31, 37),
            fkn=(31, 61), fft=(35, 77), nkn=(17, 62), nft=(19, 77),
            crouch=3, ik=1)
# crouch: a fighter's stance, the body that many pixels lower than drawn
# (the feet stay on the ground), the knees bent; ik: the knees worked out
# from the hip and the foot, bent forward always (0: as the pose puts
# them, kneeling)
THIGH, SHIN = 15.5, 16.5
def knee(hip, foot):
    """the knee of a leg from hip to foot, bent forward (toward +x)"""
    (hx, hy), (fx, fy) = hip, foot
    dx, dy = fx - hx, fy - hy
    d = max(1e-6, math.hypot(dx, dy))
    if d >= THIGH + SHIN - 0.01: return (hx + dx * THIGH / d, hy + dy * THIGH / d)
    a = (THIGH * THIGH - SHIN * SHIN + d * d) / (2 * d)
    h = math.sqrt(max(0, THIGH * THIGH - a * a))
    mx, my = hx + dx * a / d, hy + dy * a / d
    # the two solutions either side of the hip-foot line: the one forward
    k1 = (mx + h * dy / d, my - h * dx / d)
    k2 = (mx - h * dy / d, my + h * dx / d)
    return k1 if k1[0] > k2[0] else k2
def theseus(sword_drawn=True, **over):
    p = dict(IDLE); p.update(over)
    c = p['crouch']
    for k in list(p):
        if k in ('fft', 'nft', 'sword', 'crouch', 'ik'): continue
        x, y = p[k]; p[k] = (x, y + c)
    if p['ik'] > 0.5:
        p['fkn'] = knee(p['hip'], p['fft'])
        p['nkn'] = knee(p['hip'], p['nft'])
    f = Fig(W, H)
    INK = 'X'
    # the far leg (his right), greave below the knee
    f.limb(p['hip'], p['fkn'], 3.6, 2.8)
    f.limb(p['fkn'], p['fft'], 2.8, 1.8)
    fx, fy = p['fft']; f.poly([(fx - 2, fy - 2), (fx + 5, fy - 1), (fx + 5, fy + 2), (fx - 2, fy + 2)])
    # the far arm and the sword
    f.limb(p['fsh'], p['fel'], 2.6, 2.2)
    f.limb(p['fel'], p['fha'], 2.2, 1.8)
    a, l = p['sword']; hx, hy = p['fha']
    if sword_drawn:
        tip = (hx + l * math.cos(math.radians(a)), hy + l * math.sin(math.radians(a)))
        f.limb((hx, hy), tip, 1.4, 0.5)
        gx, gy = math.cos(math.radians(a + 90)) * 3, math.sin(math.radians(a + 90)) * 3
        f.limb((hx - gx + 1.5 * math.cos(math.radians(a)), hy - gy + 1.5 * math.sin(math.radians(a))),
               (hx + gx + 1.5 * math.cos(math.radians(a)), hy + gy + 1.5 * math.sin(math.radians(a))), 0.8)
    # the body in its chiton: shoulders to mid-thigh, the hem flaring
    hx, hy = p['hip']; nx, ny = p['neck']
    f.poly([(nx - 5, ny + 1), (nx + 5, ny + 2), (hx + 6, hy - 4), (hx + 9, hy + 6), (hx - 8, hy + 6), (hx - 6, hy - 4)])
    f.line((hx - 7, hy + 3), (hx + 8, hy + 3))                       # the hem's incised border
    f.line((hx - 6, hy - 5), (hx + 6, hy - 5))                       # the belt
    # the near leg (his left), forward
    f.limb(p['hip'], p['nkn'], 3.8, 3.0)
    f.limb(p['nkn'], p['nft'], 3.0, 1.9)
    fx, fy = p['nft']; f.poly([(fx - 1, fy - 2), (fx + 6, fy - 1), (fx + 6, fy + 2), (fx - 1, fy + 2)])
    for (k, ft) in ((p['fkn'], p['fft']), (p['nkn'], p['nft'])):      # the greaves' tops
        f.line((k[0] - 3, k[1] + 3), (k[0] + 3, k[1] + 2))
    # the neck; the head drawn by hand, facing right: an Attic helmet (its
    # dome, the short brim, the neck guard behind), the cheek-piece hinged
    # at the temple and open in front (its edges incised), the face in
    # profile (brow, eye, nose, lips, chin); the crest on its stand
    f.limb(p['neck'], (p['head'][0], p['head'][1] + 4), 2.4)
    cx, cy = round(p['head'][0]), round(p['head'][1])
    HEAD = ["....XXXXXXX.....",
            "..XXXXXXXXXXX...",
            ".XXXXXXXXXXXXX..",
            ".XXXXXXXXXXXXXX.",
            "XXXXXXXXXXXXXXXX",
            "XXXX------XXXX..",
            "XXXX-XXXX-X-XX..",
            "XXXX-XXXX-XXXXX.",
            "XXX.-XXXX-XXXXXX",
            "XXX.-XXXX-XXXX..",
            "XX..-XXXX-XXXXX.",
            "....-XXXX-XXX-..",
            ".....-XXX-XXXX..",
            "......--XXXXX...",
            "........XXXX....",
            "........XXXX...."]
    CREST = [".......XXXXX....",
             "....XX-X-X-XX...",
             "...X-X-X-X-X-X..",
             "..X-X-XXXXXXX...",
             ".X-X-X..XX......",
             "X-X-X...XX......",
             "XX-X............",
             "X-X.............",
             "XX.............."]
    for (stamp, ox, oy) in ((HEAD, cx - 9, cy - 6), (CREST, cx - 11, cy - 12)):
        for y, r in enumerate(stamp):
            for x, c in enumerate(r):
                if c != '.': f.dot(ox + x, oy + y, c)
    # the round shield on his near arm, seen whole: its rim, its blazon (a labrys)
    sx, sy = p['shield']
    f.ell((sx, sy), 11.5, 11.5)
    f.ell((sx, sy), 9.5, 9.5, fill='X', edge='-')
    for dx in (-1, 0):
        f.line((sx + dx, sy - 6), (sx + dx, sy + 6))
    f.poly([(sx - 6, sy - 4), (sx - 1, sy - 1.5), (sx - 1, sy + 1.5), (sx - 6, sy + 4), (sx - 4.5, sy)], fill='-', edge='-')
    f.poly([(sx + 6, sy - 4), (sx + 1, sy - 1.5), (sx + 1, sy + 1.5), (sx + 6, sy + 4), (sx + 4.5, sy)], fill='-', edge='-')
    return f.rows()

POSES = {
    't_idle': {},
    't_walk': dict(fkn=(28, 62), fft=(29, 77), nkn=(21, 62), nft=(19, 77)),
    # the high blow: the sword raised back over his head, then brought down
    # forward at the head's height
    't_wind': dict(fel=(31, 18), fha=(27, 11), sword=(-150, 17), shield=(30, 38)),
    't_high': dict(hip=(26, 47), neck=(30, 24), head=(32, 17), fsh=(31, 26), fel=(37, 19), fha=(44, 17), sword=(8, 18), shield=(29, 38),
                   fkn=(33, 61), fft=(39, 77), nkn=(18, 62), nft=(12, 77)),
    # the thrust at the chest: the arm straight, the sword level
    't_mid': dict(hip=(26, 47), neck=(30, 24), head=(32, 17), fsh=(31, 27), fel=(38, 31), fha=(45, 32), sword=(0, 18), shield=(28, 38),
                  fkn=(34, 61), fft=(40, 77), nkn=(18, 62), nft=(12, 77)),
    # the low blow: a deep lunge, the sword at the knees
    't_low': dict(hip=(23, 53), neck=(29, 31), head=(32, 24), fsh=(30, 34), fel=(36, 46), fha=(43, 53), sword=(8, 18), shield=(27, 44),
                  fkn=(31, 64), fft=(38, 77), nkn=(13, 66), nft=(7, 77)),
    # the parries: the shield high, the shield low (the knees bent behind it)
    't_phigh': dict(shield=(33, 27), fel=(30, 35), fha=(34, 38), sword=(-30, 16)),
    't_plow': dict(hip=(23, 54), neck=(27, 32), head=(29, 25), fsh=(28, 35), fel=(33, 43), fha=(37, 42), sword=(-35, 15), shield=(32, 52),
                   fkn=(32, 66), fft=(36, 77), nkn=(15, 67), nft=(10, 77)),
    # struck: thrown back
    't_hurt': dict(hip=(23, 48), neck=(20, 25), head=(18, 18), fsh=(22, 28), fel=(29, 34), fha=(34, 33), sword=(-60, 16), shield=(26, 38),
                   fkn=(28, 62), fft=(33, 77), nkn=(15, 62), nft=(9, 77)),
    # fallen to one knee
    't_down': dict(crouch=0, ik=0, hip=(22, 63), neck=(28, 41), head=(31, 35), fsh=(29, 44), fel=(35, 54), fha=(41, 60), sword=(20, 14), shield=(24, 56),
                   fkn=(33, 66), fft=(34, 77), nkn=(14, 76), nft=(4, 77)),
    # the victory: the sword raised high
    't_win': dict(fel=(32, 17), fha=(34, 9), sword=(-80, 17), shield=(30, 38), fkn=(28, 62), fft=(31, 77), nkn=(19, 62), nft=(16, 77)),
}
if __name__ == '__main__':
    for n, o in POSES.items():
        print('object %s' % n); print('\n'.join(theseus(**o))); print()
