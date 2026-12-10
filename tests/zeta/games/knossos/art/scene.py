# scene.py: a room composed from blocks.txt and objects.txt as the game
# draws it (cells back to front by x + y, then z; flat blocks first; an
# object after the cells of its diagonal), to look at the art without the
# emulator: python3 scene.py OUT.png courtyard|room
import sys, os
from PIL import Image
here = os.path.dirname(os.path.abspath(__file__)); kn = os.path.dirname(here)

def load(f):
    items = {}; cur = None
    for l in open(f).read().split('\n'):
        t = l.strip()
        if t.startswith('object ') or t.startswith('block '):
            w = t.split(); cur = w[1]; items[cur] = {'rows': [], 'flat': 'flat' in w, 'w': w}
        elif t == '' or t.startswith(';'): cur = cur if t.startswith(';') else None
        elif cur: items[cur]['rows'].append(l.rstrip())
    for n, it in items.items():
        if 'mirror' in it['w']:
            src = items[it['w'][it['w'].index('mirror') + 1]]['rows']; w = max(len(r) for r in src)
            it['rows'] = [r.ljust(w, '.')[::-1] for r in src]
    return items

B = load(os.path.join(kn, 'blocks.txt')); O = load(os.path.join(kn, 'objects.txt'))
names = list(B)                       # block k: names[k - 1]

def courtyard():
    c = {}
    for y in range(7):
        for x in range(7): c[x, y, 0] = 'grass'
    for i in range(7):
        c[0, i, 0] = c[6, i, 0] = c[i, 6, 0] = 'hedge'
        for z in range(3): c[i, 0, z] = 'ashlar'
    c[3, 0, 0] = 'slab'; c.pop((3, 0, 1)); c.pop((3, 0, 2))
    c[1, 0, 1] = c[5, 0, 1] = 'maze'
    for x in (0, 2, 4, 6): c[x, 0, 3] = 'horns'
    for x in (2, 4): c[x, 1, 0], c[x, 1, 1], c[x, 1, 2] = 'column', 'shaft', 'capital'
    for y in range(4): c[3, y, 0] = 'thread_y'
    c[3, 4, 0] = c[3, 5, 0] = 'slab'
    c[4, 3, 0] = 'rock'
    objs = [('ariadne', 65, 49, 12), ('theseus_nw0', 50, 82, 0)]
    return c, objs

def render(cells, objs, out):
    W, H = 256, 192
    img = Image.new('RGB', (W, H), (0, 0, 0))
    OXB, OY = 16 - (7 - 7), (192 - (8 * 14 + 12 * 4)) // 2 + 12 * 4
    def blit(rows, sx, sy):
        for y, r in enumerate(rows):
            for x, ch in enumerate(r):
                if ch == '.': continue
                px, py = sx + x, sy + y
                if 0 <= px < W and 0 <= py < H:
                    img.putpixel((px, py), (215, 215, 0) if ch in 'X#' else (0, 0, 0))
    def cell_xy(cx, cy, cz): return OXB * 8 + (cx - cy) * 16 - 16, OY + (cx + cy) * 8 - cz * 12 - 16
    for flatpass in (True, False):
        for s in range(13):
            for cx in range(7):
                cy = s - cx
                if not 0 <= cy < 7: continue
                for cz in range(4):
                    b = cells.get((cx, cy, cz))
                    if b and B[b]['flat'] == flatpass:
                        blit(B[b]['rows'], *cell_xy(cx, cy, cz))
            if not flatpass:
                for (n, x, y, z) in objs:
                    if (x + 7) // 16 + (y + 7) // 16 == s:
                        rows = O[n]['rows']
                        sx = OXB * 8 + (x - y) - len(rows[0]) // 2
                        sy = OY + (x + y) // 2 - z - len(rows) + 6
                        blit(rows, sx, sy)
    img.resize((W * 3, H * 3), Image.NEAREST).save(out)

if __name__ == '__main__':
    c, o = courtyard()
    render(c, o, sys.argv[1])
