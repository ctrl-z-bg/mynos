# view.py FILE OUT.png [names...]: objects/blocks (X ink, - paper, . clear) at 6x, side by side;
# "object A mirror B" handled
import sys
from PIL import Image
f, out = sys.argv[1], sys.argv[2]; want = sys.argv[3:]
items = []; cur = None
for l in open(f).read().split('\n'):
    t = l.strip()
    if t.startswith('object ') or t.startswith('block '):
        w = t.split(); cur = [w[1], [], w]; items.append(cur)
    elif t == '' or t.startswith(';'): continue
    elif cur: cur[1].append(l.rstrip())
byname = {n: r for n, r, _ in items}
for it in items:
    if 'mirror' in it[2]:
        src = byname[it[2][it[2].index('mirror') + 1]]; w = max(len(r) for r in src)
        it[1] = [r.ljust(w, '.')[::-1] for r in src]
if want: items = [i for i in items if i[0] in want]
S = int(__import__("os").environ.get("S", 6)); W = sum(max(len(r) for r in rs) + 4 for _, rs, _ in items) + 4; H = max(len(rs) for _, rs, _ in items) + 4
img = Image.new('RGB', (W * S, H * S), tuple(int(v) for v in __import__("os").environ.get("BG", "60,60,60").split(","))); x0 = 2
for n, rs, _ in items:
    for y, r in enumerate(rs):
        for x, c in enumerate(r):
            col = {'X': (215, 215, 0), '#': (215, 215, 0), '-': (0, 0, 0)}.get(c)
            if col:
                for dy in range(S):
                    for dx in range(S): img.putpixel(((x0 + x) * S + dx, (2 + y) * S + dy), col)
    x0 += max(len(r) for r in rs) + 4
img.save(out)
