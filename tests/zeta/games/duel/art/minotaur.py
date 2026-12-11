# The Minotaur in profile (drawn facing right, mirrored: he faces Theseus):
# black-figure, from a skeleton
import sys, math
sys.path.insert(0, '.')
from bf import Fig, mirror
W, H = 64, 96
IDLE = dict(hip=(30, 56), neck=(34, 28), head=(40, 20),
            fsh=(37, 32), fel=(44, 42), fha=(49, 35),
            nsh=(30, 32), nel=(25, 44), nha=(31, 50),
            fkn=(38, 74), fft=(43, 93), nkn=(23, 75), nft=(17, 93))
def minotaur(**over):
    p = dict(IDLE); p.update(over)
    f = Fig(W, H)
    # a bull's leg (the owner's picture): the thigh to the knee (bent
    # forward), the lower leg back to the hock (the raised heel, which
    # looks like a second knee bent backward), the cannon down to a cloven
    # hoof; the hock just past the lower leg's middle, pushed back off
    # the knee-to-hoof line
    def leg(hip, kn, ft, w):
        (kx, ky), (fx, fy) = kn, ft
        vx, vy = fx - kx, fy - ky
        n = max(1e-6, math.hypot(vx, vy))
        px, py = -vy / n, vx / n
        if px > 0: px, py = -px, -py                                     # (backward: toward -x)
        hk = (kx + vx * .5 + px * 9, ky + vy * .5 + py * 9)
        f.limb(hip, kn, w, w * .8)
        f.limb(kn, hk, w * .8, w * .55)
        f.limb(hk, (fx, fy - 3), w * .5, w * .42)
        f.poly([(fx - 3, fy - 4), (fx + 3, fy - 4), (fx + 5, fy + 2), (fx - 3, fy + 2)])   # the hoof
        f.line((fx + 2, fy - 2), (fx + 3, fy + 2))                       # its cleft
    # the far leg, the far arm (behind the body)
    leg(p['hip'], p['fkn'], p['fft'], 5.2)
    f.limb(p['fsh'], p['fel'], 4.4, 3.6); f.limb(p['fel'], p['fha'], 3.6, 3.0)
    f.ell(p['fha'], 3.6, 3.4)                                             # the fist
    # the body: a broad chest, the belly, the loincloth
    hx, hy = p['hip']; nx, ny = p['neck']
    f.poly([(nx - 9, ny + 2), (nx + 6, ny + 1), (nx + 9, ny + 8), (hx + 7, hy - 6), (hx + 8, hy + 2), (hx - 8, hy + 2), (hx - 9, hy - 10), (nx - 11, ny + 9)])
    f.line((nx - 2, ny + 8), (nx + 7, ny + 10))                          # the chest's muscles, incised
    f.poly([(hx - 9, hy - 2), (hx + 9, hy - 1), (hx + 7, hy + 9), (hx + 1, hy + 12), (hx - 7, hy + 8)])   # the loincloth
    f.line((hx - 8, hy + 1), (hx + 8, hy + 2))
    f.line((hx, hy + 2), (hx + 1, hy + 9))
    # the near leg
    leg(p['hip'], p['nkn'], p['nft'], 5.6)
    f.line((p['nkn'][0] - 3, p['nkn'][1] - 1), (p['nkn'][0] + 3, p['nkn'][1] + 1))   # the knee
    # the neck, thick; the bull's head, drawn by hand (facing right): the
    # horns rising from the poll like a lyre, the ear out behind, the
    # forehead sloping to the deep muzzle; the eye, the nostril, the mouth incised
    f.limb(p['neck'], p['head'], 6)
    cx, cy = round(p['head'][0]), round(p['head'][1])
    HEAD = ["..XX..............XX..",
            ".XX................XX.",
            ".XX................XX.",
            ".XX...............XX..",
            "..XX.............XX...",
            "...XXX.........XXX....",
            ".....XXXXXXXXXXX......",
            "......XXXXXXXXXX......",
            "XXXX.XXXXXXXXXXXX.....",
            ".XXXXXXXXXXXXXXXXX....",
            "..XXXXXXXXX--XXXXXX...",
            "...XXXXXXXXXXXXXXXXX..",
            "...XXXXXXXXXXXXXXXXXX.",
            "...XXXXXXXXXXXXXXXXXXX",
            "...XXXXXXXXXXXXXXX-XXX",
            "....XXXXXXXXXXXXXXXXXX",
            "....XXXXXXXXXXX-----XX",
            ".....XXXXXXXXXXXXXXXX.",
            "......XXXXXXXXXXXXXX..",
            ".......XXXXXXXX......."]
    for y, r in enumerate(HEAD):
        for x, c in enumerate(r):
            if c != '.': f.dot(cx - 8 + x, cy - 12 + y, c)
    # the near arm, in front
    f.limb(p['nsh'], p['nel'], 4.8, 3.9); f.limb(p['nel'], p['nha'], 3.9, 3.2)
    f.ell(p['nha'], 3.8, 3.6)
    f.line((p['nsh'][0] - 3, p['nsh'][1] + 2), (p['nsh'][0] + 3, p['nsh'][1] + 4))   # the shoulder
    return mirror(f.rows())

POSES = {
    'm_idle': {},
    'm_walk': dict(fkn=(35, 75), fft=(36, 93), nkn=(27, 75), nft=(26, 93)),
    # the high fist: raised back, then thrown forward at the head
    'm_wind': dict(neck=(31, 27), head=(36, 18), fel=(34, 15), fha=(31, 4), nel=(27, 42), nha=(34, 44)),   # (reared back, the fist high over his head: unmistakable)
    'm_swing': dict(hip=(32, 56), neck=(38, 29), head=(45, 21), fsh=(40, 33), fel=(50, 30), fha=(59, 27),
                    fkn=(41, 74), fft=(48, 93), nkn=(22, 75), nft=(15, 93)),
    # the charge: head down, the horns forward at the chest
    'm_charge': dict(hip=(26, 58), neck=(38, 40), head=(47, 44), fsh=(39, 43), fel=(36, 54), fha=(30, 60), nsh=(33, 43), nel=(27, 52), nha=(22, 58),
                     fkn=(36, 74), fft=(44, 93), nkn=(17, 76), nft=(9, 93)),
    # the low kick: the near knee raised, then the foot driven at the legs
    'm_raise': dict(neck=(31, 29), head=(36, 21), nkn=(40, 56), nft=(42, 72), fkn=(29, 75), fft=(28, 93), nel=(22, 44), nha=(20, 52), fel=(40, 44), fha=(46, 50)),   # (on one leg, the knee up to his chest, the arms low: unmistakable)
    'm_kick': dict(hip=(28, 56), neck=(28, 28), head=(33, 20), nkn=(42, 70), nft=(58, 82), fkn=(28, 75), fft=(24, 93),
                   nel=(22, 44), nha=(26, 36), fel=(40, 42), fha=(44, 34)),
    # the guards: the forearms before his face; lowered before his thighs
    'm_guardh': dict(fel=(43, 32), fha=(46, 18), nel=(38, 34), nha=(43, 20)),
    'm_guardl': dict(hip=(30, 60), neck=(35, 32), head=(41, 24), fel=(42, 52), fha=(46, 62), nel=(36, 54), nha=(43, 66),
                     fkn=(38, 77), fft=(42, 93), nkn=(22, 78), nft=(16, 93)),
    'm_hurt': dict(neck=(28, 28), head=(33, 20), hip=(30, 57), fel=(42, 40), fha=(48, 40), nel=(22, 42), nha=(24, 52),
                   fkn=(36, 75), fft=(40, 93), nkn=(22, 75), nft=(14, 93)),
    # fallen to his knees
    'm_down': dict(hip=(28, 72), neck=(40, 46), head=(48, 42), fsh=(41, 50), fel=(46, 62), fha=(48, 74), nsh=(35, 50), nel=(33, 64), nha=(36, 76),
                   fkn=(42, 86), fft=(30, 93), nkn=(36, 90), nft=(22, 93)),
}
if __name__ == '__main__':
    for n, o in POSES.items():
        print('object %s' % n); print('\n'.join(minotaur(**o))); print()
