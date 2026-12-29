# shield.py: the bull's head on Theseus's shield in the duel (the owner's,
# 2026-12-29: his shield bears a bull's head, as on the welcome and the
# endings, not the sheet's three studs). Each frame's shield: the hole its
# rim encloses, the studs in it; the studs cleared and a small bull drawn
# on it (horns, then the muzzle tapering), upright whatever the shield's
# tilt (a head turned with it breaks up at this size), at the face's
# middle or the nearest place with room for it and a pixel round it; on a
# narrow face, tilted, a smaller one. Nothing else in a frame changes.
import numpy as np
from scipy import ndimage
from scipy.spatial import ConvexHull
BULL = ["X...X",
        "X...X",
        "XX.XX",
        ".XXX.",
        ".XXX.",
        "..X..",
        "..X.."]
SMALL = ["X.X",
         "XXX",
         ".X.",
         ".X."]
def inside(g):
    """the shield's face (its hole and the studs in it) and the studs, or None"""
    lab, k = ndimage.label(~g)
    edge = set(lab[0, :]) | set(lab[-1, :]) | set(lab[:, 0]) | set(lab[:, -1])
    best = None
    for j in range(1, k + 1):
        if j in edge: continue
        hole = lab == j
        if hole.sum() < 30: continue                  # (gaps in the body, not a shield)
        face = ndimage.binary_fill_holes(hole)
        studs = face & g
        key = (studs.sum(), hole.sum())               # the hole with the studs in it
        if best is None or key > best[0]: best = (key, face, studs)
    if best is None: return None
    # a face is an oval: within its outline, the studs that touch the rim
    # are the face too (what reaches a pixel or more in from the outline;
    # the rim's own notches reach less)
    face = best[1]
    ys, xs = np.nonzero(face)
    eq = ConvexHull(np.c_[xs, ys].astype(float)).equations
    Y, X = np.mgrid[0:g.shape[0], 0:g.shape[1]]
    depth = (-(np.c_[X.ravel(), Y.ravel()] @ eq[:, :2].T + eq[:, 2])).min(axis=1).reshape(g.shape)
    touching = (depth > -1e-9) & g & ~face
    lab, k = ndimage.label(touching, structure=np.ones((3, 3)))
    for j in range(1, k + 1):
        if depth[lab == j].max() >= 1: face = face | (lab == j)
    return face, face & g
def place(face, head):
    """where head (its top left) lies on face with a pixel of face round it, nearest the middle; or None"""
    h, w = len(head), len(head[0])
    ink = [(i, j) for i in range(h) for j in range(w) if head[i][j] == 'X']
    room = {(i + a, j + b) for i, j in ink for a in (-1, 0, 1) for b in (-1, 0, 1)}
    ys, xs = np.nonzero(face)
    cx, cy = xs.mean() - (w - 1) / 2, ys.mean() - (h - 1) / 2
    H, W = face.shape
    spots = sorted(((x0 - cx) ** 2 + (y0 - cy) ** 2, x0, y0)
                   for x0 in range(int(cx) - 4, int(cx) + 6) for y0 in range(int(cy) - 4, int(cy) + 6))
    for _, x0, y0 in spots:
        if all(0 <= y0 + i < H and 0 <= x0 + j < W and face[y0 + i, x0 + j] for i, j in room):
            return x0, y0
    return None
def bull(rows):
    g = np.array([[c == 'X' for c in r] for r in rows])
    found = inside(g)
    if found is None: return rows                     # (no shield's face seen: the tuck)
    face, studs = found
    g = g & ~face                                     # the studs gone
    for head in (BULL, SMALL):
        at = place(face, head)
        if at: break
    else:
        raise SystemExit('shield.py: no room for the bull on a shield')
    x0, y0 = at
    for i, r in enumerate(head):
        for j, c in enumerate(r):
            if c == 'X': g[y0 + i, x0 + j] = True
    return [''.join('X' if v else '.' for v in r) for r in g]
