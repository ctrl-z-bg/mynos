# theseus.py: Theseus's pictures for objects.txt (those facing down-left
# and up-left; the mirrored ones are objects.txt's own lines): python3
# theseus.py. Each way he faces: N pictures, the first standing, the
# others his walk (the iso walker's steps N stride S: the next picture
# every S units walked). The walk is worked out, not drawn: a planted
# foot goes back on the picture as far as he goes forward (S units a
# picture), the other swings forward lifted.
import math, sys
sys.path.insert(0, __import__('os').path.dirname(__file__)); from cel import *
SLOPE = math.atan2(1, 2)      # the isometric axes: 2 across, 1 down
N, STRIDE = 7, 3              # pictures each way (standing, a walk of 6), units each

def gait(k):
    """picture k's legs: for each (his right, his left) how far forward
    its foot is (units) and how high it is lifted; and the body's bob"""
    if k == 0: return (0, 0), (0, 0), 0
    H = STRIDE * (N - 1) / 4                 # half a step: a step is half the walk
    def leg(q):
        q %= 1
        if q < .5: return H * (1 - 4 * q), 0                     # planted: front to back
        u = (q - .5) / .5
        return -H + 2 * H * u, 2 * math.sin(math.pi * u)         # swinging forward, lifted
    q = .25 + (k - 1) / (N - 1)              # picture 1: his legs passing
    r, l = leg(q), leg(q + .5)
    return r, l, 0           # (his top half one picture: no bob)

def merge(legs, body, bob):
    """the body over the legs, raised by bob (its hips with it)"""
    for y in range(body.h):
        for x in range(body.w):
            c = body.g[y][x]
            if c != '.' and 0 <= y + bob < legs.h: legs.g[y + bob][x] = c
    return legs.rows()

def helmet(p, HELM, hx, hy, CREST):
    """the helmet (rows HELM at hx, hy) and its crest; then a black outline
    round the helmet, the crest kept: against the ground, and under the
    cheek plates (where they hang over his neck and shoulders)"""
    helm = set()
    for y, r in enumerate(HELM):
        for x, c in enumerate(r):
            if c != '.': p.dot(x + hx, y + hy, c); helm.add((x + hx, y + hy))
    crest = set()
    for y, r in enumerate(CREST):
        for x, c in enumerate(r):
            if c != '.': p.dot(x + 3, y, c); crest.add((x + 3, y))
    for (x, y) in helm:
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            q = (x + dx, y + dy)
            if q not in helm and q not in crest: p.dot(q[0], q[1], '-')

def front(k):
    """facing south-west (down-left, toward us): forward on the picture is
    (-1, +1/2) a unit"""
    (sr, lr), (sl, ll), bob = gait(k)
    L = Pic(24, 38)
    # legs (his right up-left, his left down-right, side by side when he
    # stands); greaves in ink below the knee; feet pointing down-left
    for (hx, hy), (rx, ry), s, lift in (((9, 24), (9.5, 33), sr, lr), ((13, 26), (12, 35.5), sl, ll)):
        hy += bob
        fx, fy = rx - s, ry + s / 2 - lift
        L.cap((hx, hy), (fx, fy - 1), 1.5)
        L.cap(((hx + fx) / 2 - .3, (hy + fy) / 2 + 1), (fx, fy - 1), 1.3, fill=INK)
        L.poly([(fx - 4, fy), (fx + 1.5, fy - 1.5), (fx + 1.5, fy + 1), (fx - 4, fy + 1)], fill=INK)
    p = Pic(24, 38)
    # the chiton: shoulders, belt and hem along his side (2 across, 1 down)
    p.poly([(5, 14), (9, 12.5), (16, 16), (17, 26), (13, 28.5), (6, 25), (5, 18)])
    p.poly([(5.2, 19.5), (16.8, 24.5), (16.8, 26), (5.2, 21)], fill=INK, line=False)
    # his right arm forward, the sword pointing down-left
    p.cap((6, 15), (4, 20), 1.6)
    p.cap((4, 20), (2.5, 22.5), 1.4)
    for (x, y) in ((2, 24), (2, 25), (1, 26), (1, 27), (0, 28), (0, 29)): p.dot(x, y)   # the blade
    for x in range(1, 5): p.dot(x, 23)                                                 # the guard
    # the neck; the head in a Corinthian helmet, its face to the left: the
    # crest on its crown, from the brow back to the nape
    p.cap((10, 10), (10, 14), 1.8)
    # incised (black): the eye openings and the nose guard between them;
    # the brow line from the eye back round the dome to the nape; the slit
    # between the cheek plates; the cheek plate's back edge from the eye
    # down to the jaw, the ear behind it, and the notch under the ear
    # between the cheek plate and the neck guard
    HELM = [".....XXXXXX.....",
            "...XXXXXXXXXX...",
            "..XXXXXXXXXXXX..",
            ".XXXXXXXXXXXXXX.",
            ".X---X------XXX.",
            "X--X--XXXXXX-XX.",
            "XX-XX-XXXXXXX-X.",
            ".XX-XX-X--XXXX..",
            ".XX-XXX-X-XXXX..",
            "..X-XXXX-XXXX...",
            "..XXXXXX.XXX....",
            "...XX....XXX...."]
    CREST = [".....XXXXXXXX.....",
             "...XX-X-X-X-XXX...",
             "..X-X-X-X-X-X-XX..",
             "..XX..........X-X.",
             "...............X-X",
             "...............XX.",
             "...............X-X",
             "...............XX."]
    helmet(p, HELM, 3, 3, CREST)
    # the round shield on his left arm, facing down-left: an ellipse leaning
    # with the axis (upright, and 2 across 1 down), a rim and its boss
    sx, sy = 16, 21
    p.ellipse(sx, sy, 6.5, 7.5, rot=SLOPE * .9)
    p.ellipse(sx, sy, 4.6, 5.5, rot=SLOPE * .9, fill=lambda x, y: '-')
    p.ellipse(sx, sy, 1.6, 1.8, fill=INK)
    return L, p, bob

def back(k):
    """facing north-west (up-left, away from us): his left side down-left
    (the shield on that arm, held in front of him), his right up-right;
    forward on the picture is (-1, -1/2) a unit"""
    (sr, lr), (sl, ll), bob = gait(k)
    p = Pic(24, 38)
    # the shield first: in front of him, its rim showing at his left side
    sx, sy = 6, 20
    p.ellipse(sx, sy, 5.5, 7.5, rot=-SLOPE * .9)
    p.ellipse(sx, sy, 3.6, 5.5, rot=-SLOPE * .9, fill=lambda x, y: 'X' if (x + y) % 2 == 0 else '-', line=False)
    # legs: his left (down-left, near) lower, his right (up-right) higher;
    # heels toward us, the feet going away up-left
    L = Pic(24, 38)
    for (hx, hy), (rx, ry), s, lift in (((14, 24), (14, 32.5), sr, lr), ((10, 26), (11.5, 35.5), sl, ll)):
        hy += bob
        fx, fy = rx - s, ry - s / 2 - lift
        L.cap((hx, hy), (fx, fy - 1), 1.5)
        L.cap(((hx + fx) / 2 + .3, (hy + fy) / 2 + 1), (fx, fy - 1), 1.3, fill=INK)
        L.poly([(fx - 3, fy - 1.5), (fx + 1.5, fy - .5), (fx + 1.5, fy + 1), (fx - 2, fy)], fill=INK)
    # the chiton from behind: shoulders, belt and hem falling to the left
    p.poly([(18, 14), (14, 12.5), (7, 16), (6, 26), (10, 28.5), (17, 25), (18, 18)])
    p.poly([(17.8, 19.5), (6.2, 24.5), (6.2, 26), (17.8, 21)], fill=INK, line=False)
    # his right arm (up-right), bent forward: the sword's hilt past his side
    p.cap((17, 15), (19, 20), 1.6)
    p.cap((19, 20), (18, 23), 1.4)
    for x in range(16, 21): p.dot(x, 23)
    # the neck; the helmet from behind (no face), the crest over its crown
    # from his brow (up-left) to the nape (down-right)
    p.cap((12, 10), (12, 14), 1.8)
    # incised (black): the dome's rim round the back of his head, lowest
    # at the nape, the neck guard flaring under it; on his left (toward
    # us) the cheek plate's back edge going down from it
    HELM = [".....XXXXXX.....",
            "...XXXXXXXXXX...",
            "..XXXXXXXXXXXX..",
            ".XXXXXXXXXXXXXX.",
            ".XXXXXXXXXXXXXX.",
            ".--XXXXXXXXXX--.",
            ".XX--XXXXXX--XX.",
            "..XXX------XXX..",
            "..XX-XXXXXXXXX..",
            "...X-XXXXXXXX...",
            "....XXXXXXXX....",
            "......XXXX......"]
    CREST = [".....XXXXXXXX.....",
             "...XX-X-X-X-XXX...",
             "..X-X-X-X-X-X-XX..",
             "..XX..........X-X.",
             "...............X-X",
             "...............XX.",
             "...............X-X",
             "...............XX."]
    helmet(p, HELM, 4, 3, CREST)
    return L, p, bob

# Two pictures make him, composed as he is placed (the Spectrum's memory:
# his top half does not change as he walks): his top half, one each way
# he faces; his legs, N each way, the walker's picture (legs + look * N +
# step), each naming its top half (top T LINE: drawn over it, the legs
# from that line of the whole). Both 24 across (width 24: centred alike),
# cut where they meet: the top half's lines 0 to TOP - 1, the legs' from
# LEGS on.
def name(base, d, k=None):
    if k is None: return base if d == 'sw' else '%s_%s' % (base, d)
    return base if (d, k) == ('sw', 0) else '%s_%s%d' % (base, d, k)
views = {'sw': front, 'nw': back}
drawn = {d: [f(k) for k in range(N)] for d, f in views.items()}
rows = lambda pic: [''.join(r) for r in pic.g]
TOP = max(y for d in drawn for (L, p, bob) in drawn[d] for y in range(38) if any(c != '.' for c in p.g[y])) + 1
LEGS = min(y for d in drawn for (L, p, bob) in drawn[d] for y in range(38) if any(c != '.' for c in L.g[y]))
print('; Theseus (art/theseus.py): his top half lines 0-%d, his legs from line %d' % (TOP - 1, LEGS))
for d, m in (('sw', None), ('se', 'sw'), ('nw', None), ('ne', 'nw')):
    if m: print('object %s mirror %s foot 14 base 6 width 24' % (name('theseus', d), name('theseus', m))); print()
    else: print('object %s foot 14 base 6 width 24' % name('theseus', d)); print('\n'.join(rows(drawn[d][0][1])[:TOP])); print()
for d, m in (('sw', None), ('se', 'sw'), ('nw', None), ('ne', 'nw')):
    top = 'top %s %d' % (name('theseus', d), LEGS)
    for k in range(N):
        if m: print('object %s mirror %s foot 14 base 6 width 24 %s' % (name('legs', d, k), name('legs', m, k), top)); print()
        else: print('object %s foot 14 base 6 width 24 %s' % (name('legs', d, k), top)); print('\n'.join(rows(drawn[d][k][0])[LEGS:])); print()
