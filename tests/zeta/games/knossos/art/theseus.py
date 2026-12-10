# theseus.py: Theseus's pictures for objects.txt (its first four; the
# mirrored ones are objects.txt's own lines): python3 theseus.py
import math, sys
sys.path.insert(0, __import__('os').path.dirname(__file__)); from cel import *
SLOPE = math.atan2(1, 2)      # the isometric axes: 2 across, 1 down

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

def front(step):
    """facing south-west (down-left, toward us)"""
    p = Pic(24, 38)
    # legs (his right behind: up-left; his left in front: down-right);
    # greaves in ink below the knee; feet pointing down-left
    rf, lf = ((8, 33), (13, 35)) if step == 0 else ((11, 32), (10, 36))
    for (hx, hy), (fx, fy) in (((9, 24), rf), ((13, 26), lf)):
        p.cap((hx, hy), (fx, fy - 1), 1.5)
        p.cap(((hx + fx) / 2 - .3, (hy + fy) / 2 + 1), (fx, fy - 1), 1.3, fill=INK)
        p.poly([(fx - 4, fy), (fx + 1.5, fy - 1.5), (fx + 1.5, fy + 1), (fx - 4, fy + 1)], fill=INK)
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
    return p.rows()

def back(step):
    """facing north-west (up-left, away from us): his left side down-left
    (the shield on that arm, held in front of him), his right up-right"""
    p = Pic(24, 38)
    # the shield first: in front of him, its rim showing at his left side
    sx, sy = 6, 20
    p.ellipse(sx, sy, 5.5, 7.5, rot=-SLOPE * .9)
    p.ellipse(sx, sy, 3.6, 5.5, rot=-SLOPE * .9, fill=lambda x, y: 'X' if (x + y) % 2 == 0 else '-', line=False)
    # legs: his left (down-left, near) lower, his right (up-right) higher;
    # heels toward us, the feet going away up-left
    rf, lf = ((15, 33), (10, 35)) if step == 0 else ((13, 32), (13, 36))
    for (hx, hy), (fx, fy) in (((14, 24), rf), ((10, 26), lf)):
        p.cap((hx, hy), (fx, fy - 1), 1.5)
        p.cap(((hx + fx) / 2 + .3, (hy + fy) / 2 + 1), (fx, fy - 1), 1.3, fill=INK)
        p.poly([(fx - 3, fy - 1.5), (fx + 1.5, fy - .5), (fx + 1.5, fy + 1), (fx - 2, fy)], fill=INK)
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
    return p.rows()

for n, f, s in (('theseus', front, 0), ('theseus_sw1', front, 1), ('theseus_nw0', back, 0), ('theseus_nw1', back, 1)):
    print('object %s foot 14 base 6' % n); print('\n'.join(f(s))); print()
