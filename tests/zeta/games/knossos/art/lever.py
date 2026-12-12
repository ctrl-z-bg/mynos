# lever.py: the levers that raise the gates (mynos-4zav.25): objects
# standing out of a west wall, appended to objects.txt (python3
# art/lever.py >> objects.txt, after removing the old ones): an upright
# slot cut in the stones (its face rising to the right, as the wall's), and
# out of it toward the room a bull's horn, thick at the slot, two ridges,
# curving to its point: up at the slot's top curving up; pulled, at its
# foot curving down. A black halo round it (as Theseus's), so it stands
# off the stones. 24 x 28 (X ink, - paper, . nothing)
W, H = 24, 28

def horn(P0, P1, P2, r0=2.0, ridges=(0.16, 0.30)):
    pts = []
    for k in range(240):
        s = k / 239
        x = (1 - s) ** 2 * P0[0] + 2 * (1 - s) * s * P1[0] + s * s * P2[0]
        y = (1 - s) ** 2 * P0[1] + 2 * (1 - s) * s * P1[1] + s * s * P2[1]
        pts.append((x, y, r0 * (1 - s) ** 0.85 + 0.45, s))
    out = {}
    for yy in range(H):
        for xx in range(W):
            cx, cy = xx + .5, yy + .5
            best = None
            for (x, y, r, s) in pts:
                d = ((cx - x) ** 2 + (cy - y) ** 2) ** .5
                if d <= r and (best is None or r - d > best[0]): best = (r - d, s)
            if best:
                ridge = any(abs(best[1] - q) < 0.025 for q in ridges)
                out[xx, yy] = '-' if best[0] > 0.9 and not ridge else 'X'
    return out

def lever(up):
    g = [['.'] * W for _ in range(H)]
    x0, x1, n = 3, 7, 21
    for x in range(x0, x1 + 1):
        top = 4 - (x - x0) // 2
        for y in range(top, top + n):
            g[y][x] = 'X' if x in (x0, x1) or y in (top, top + n - 1) else '-'
    P = ((6.0, 8.0), (15.0, 9.0), (16.5, 1.0)) if up else ((6.0, 19.0), (15.0, 18.0), (16.5, 26.5))
    for (x, y), c in horn(*P).items(): g[y][x] = c
    out = [r[:] for r in g]
    for y in range(H):
        for x in range(W):
            if g[y][x] == '.' and any(0 <= y + b < H and 0 <= x + a < W and g[y + b][x + a] == 'X' for a in (-1, 0, 1) for b in (-1, 0, 1)):
                out[y][x] = '-'
    return [''.join(r) for r in out]

print('; the levers (art/lever.py): up, and pulled')
for name, up in (('lever_up', True), ('lever_down', False)):
    print('object %s foot 8 base 0 width 24' % name)
    print('\n'.join(lever(up)) + '\n')
