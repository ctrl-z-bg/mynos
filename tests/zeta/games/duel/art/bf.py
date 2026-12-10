# bf.py: black-figure pictures from parts (back to front): each part filled
# with ink, its edges incised (paper) where it meets another part; the
# figure's outer edge ink. X ink, - paper, . nothing.
import math
class Fig:
    def __init__(s, w, h):
        s.w, s.h = w, h
        s.g = [['.'] * w for _ in range(h)]
    def part(s, inside, fill='X', edge='-'):
        pts = {(x, y) for y in range(s.h) for x in range(s.w) if inside(x + .5, y + .5)}
        for (x, y) in pts:
            e = any((x + dx, y + dy) not in pts for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)))
            s.g[y][x] = edge if e else (fill(x, y) if callable(fill) else fill)
        return s
    def limb(s, a, b, r1, r2=None, **k):
        r2 = r1 if r2 is None else r2
        (ax, ay), (bx, by) = a, b
        def f(x, y):
            dx, dy = bx - ax, by - ay
            t = max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy or 1)))
            return math.hypot(x - ax - t * dx, y - ay - t * dy) <= r1 + (r2 - r1) * t
        return s.part(f, **k)
    def ell(s, c, rx, ry, rot=0, **k):
        cs, sn = math.cos(rot), math.sin(rot)
        def f(x, y):
            dx, dy = x - c[0], y - c[1]
            u, v = dx * cs + dy * sn, -dx * sn + dy * cs
            return (u / rx) ** 2 + (v / ry) ** 2 <= 1
        return s.part(f, **k)
    def poly(s, pts, **k):
        def f(px, py):
            ins = False
            for i in range(len(pts)):
                (x1, y1), (x2, y2) = pts[i], pts[(i + 1) % len(pts)]
                if (y1 > py) != (y2 > py) and px < x1 + (py - y1) * (x2 - x1) / (y2 - y1): ins = not ins
            return ins
        return s.part(f, **k)
    def line(s, a, b, c='-'):
        (ax, ay), (bx, by) = a, b
        n = int(max(abs(bx - ax), abs(by - ay))) + 1
        for i in range(n + 1):
            x = round(ax + (bx - ax) * i / n); y = round(ay + (by - ay) * i / n)
            if 0 <= x < s.w and 0 <= y < s.h and s.g[y][x] != '.': s.g[y][x] = c
        return s
    def dot(s, x, y, c):
        if 0 <= x < s.w and 0 <= y < s.h: s.g[y][x] = c
        return s
    def rows(s):
        # the outer edge ink: an incision against nothing is no incision
        g = [r[:] for r in s.g]
        for y in range(s.h):
            for x in range(s.w):
                if s.g[y][x] == '-' and any(not (0 <= x + dx < s.w and 0 <= y + dy < s.h) or s.g[y + dy][x + dx] == '.'
                                            for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                    g[y][x] = 'X'
        return [''.join(r) for r in g]
def mirror(rows): return [r[::-1] for r in rows]
