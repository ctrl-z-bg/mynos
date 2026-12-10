# cel.py: pictures from parts painted back to front, each with its own
# outline (like animation cels); X ink, - paper, . nothing
import math
class Pic:
    def __init__(s, w, h): s.w, s.h = w, h; s.g = [['.'] * w for _ in range(h)]
    def paint(s, inside, fill=lambda x, y: '-', line=True):
        pts = {(x, y) for y in range(s.h) for x in range(s.w) if inside(x + .5, y + .5)}
        for (x, y) in pts:
            edge = any((x + dx, y + dy) not in pts for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)))
            s.g[y][x] = 'X' if (edge and line) else fill(x, y)
        return s
    def ellipse(s, cx, cy, rx, ry, rot=0, **k):
        c, sn = math.cos(rot), math.sin(rot)
        def f(x, y):
            dx, dy = x - cx, y - cy; u, v = dx * c + dy * sn, -dx * sn + dy * c
            return (u / rx) ** 2 + (v / ry) ** 2 <= 1
        return s.paint(f, **k)
    def cap(s, a, b, r, **k):
        (ax, ay), (bx, by) = a, b
        def f(x, y):
            dx, dy = bx - ax, by - ay
            t = max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / (dx * dx + dy * dy or 1)))
            return math.hypot(x - ax - t * dx, y - ay - t * dy) <= r
        return s.paint(f, **k)
    def poly(s, pts, **k):
        def f(px, py):
            inside = False; n = len(pts)
            for i in range(n):
                (x1, y1), (x2, y2) = pts[i], pts[(i + 1) % n]
                if (y1 > py) != (y2 > py) and px < x1 + (py - y1) * (x2 - x1) / (y2 - y1): inside = not inside
            return inside
        return s.paint(f, **k)
    def dot(s, x, y, c='X'):
        if 0 <= x < s.w and 0 <= y < s.h: s.g[y][x] = c
        return s
    def rows(s): return [''.join(r) for r in s.g]
INK = lambda x, y: 'X'
