# Theseus in profile, facing right (the duel): black-figure, from a skeleton
import sys, math
sys.path.insert(0, '.')
from bf import Fig
W, H = 56, 80
IDLE = dict(hip=(24, 47), neck=(26, 23), head=(28, 16),
            fsh=(28, 26), fel=(35, 33), fha=(40, 29), sword=(-50, 17),     # sword: its angle (degrees, 0 = right, - up), its length
            nsh=(23, 26), shield=(31, 37),
            fkn=(31, 61), fft=(36, 77), nkn=(17, 62), nft=(11, 77))
def theseus(**over):
    p = dict(IDLE); p.update(over)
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
    cx, cy = p['head']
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
    # the slash: the sword raised back over his head, then brought down forward
    't_wind': dict(fel=(31, 18), fha=(27, 11), sword=(-150, 17), shield=(30, 38)),
    't_slash': dict(hip=(26, 47), neck=(30, 24), head=(32, 17), fsh=(31, 27), fel=(38, 28), fha=(45, 30), sword=(12, 18), shield=(29, 38),
                    fkn=(33, 61), fft=(39, 77), nkn=(18, 62), nft=(12, 77)),
    # the low thrust: a deep lunge, the sword straight forward at the knees
    't_thrust': dict(hip=(23, 53), neck=(29, 31), head=(32, 24), fsh=(30, 34), fel=(37, 42), fha=(44, 46), sword=(4, 18), shield=(27, 44),
                     fkn=(31, 64), fft=(38, 77), nkn=(13, 66), nft=(7, 77)),
    # the shield raised high
    't_block': dict(shield=(33, 27), fel=(30, 35), fha=(34, 38), sword=(-30, 16)),
    # ducked behind the shield
    't_duck': dict(hip=(23, 62), neck=(27, 42), head=(30, 35), fsh=(29, 45), fel=(35, 52), fha=(40, 50), sword=(-25, 15), shield=(32, 52),
                   fkn=(33, 67), fft=(37, 77), nkn=(15, 70), nft=(10, 77)),
    # struck: thrown back
    't_hurt': dict(hip=(23, 48), neck=(20, 25), head=(18, 18), fsh=(22, 28), fel=(29, 34), fha=(34, 33), sword=(-60, 16), shield=(26, 38),
                   fkn=(28, 62), fft=(33, 77), nkn=(15, 62), nft=(9, 77)),
    # fallen to one knee
    't_down': dict(hip=(22, 63), neck=(28, 41), head=(31, 35), fsh=(29, 44), fel=(35, 54), fha=(41, 60), sword=(20, 14), shield=(24, 56),
                   fkn=(33, 66), fft=(34, 77), nkn=(14, 76), nft=(4, 77)),
    # the victory: the sword raised high
    't_win': dict(fel=(32, 17), fha=(34, 9), sword=(-80, 17), shield=(30, 38), fkn=(28, 62), fft=(31, 77), nkn=(19, 62), nft=(16, 77)),
}
if __name__ == '__main__':
    for n, o in POSES.items():
        print('object %s' % n); print('\n'.join(theseus(**o))); print()
