# font.py: Knossos's font (mynos-4zav.11): capitals and digits in the
# manner of the letters painted on Greek vases, after the owner's model:
# thin straight strokes, leaning as a hand paints them, every curve an angle (A a lambda, C the left of O's
# diamond, E it with a stroke in its middle, J the other way, O a diamond, the
# bowls of B, D, P, R pointed, S a zigzag; the digits on diamonds, 0 one
# with a dot). Each glyph its strokes, lines between points of a 7 x 7
# grid (x right, y down), drawn a pixel wide; in an 8 x 8 cell, a pixel's
# gap right and below. The tiles of knossos/font.txt, in the order of
# CHARS (knossos.zt and dueltrial.zt: font greek chars ...). python3 art/font.py
CHARS = " 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ!'.,:-?"
S = {   # each glyph: polylines (a list of points each)
' ': [],
'A': [[(1, 6), (3, 0), (5, 6)]],
'B': [[(1, 0), (1, 6)], [(1, 0), (4, 1), (2, 3)], [(2, 3), (5, 5), (1, 6)]],
'C': [[(4, 0), (1, 3), (4, 6)]],
'D': [[(1, 0), (1, 6)], [(1, 0), (5, 3), (1, 6)]],
'E': [[(4, 0), (1, 3), (4, 6)], [(1, 3), (5, 3)]],
'F': [[(2, 0), (1, 6)], [(2, 0), (6, 1)], [(1, 4), (4, 4)]],
'G': [[(4, 0), (1, 3), (4, 6), (5, 6)], [(5, 6), (5, 3), (4, 3)]],
'H': [[(1, 0), (2, 6)], [(5, 0), (5, 6)], [(1, 3), (5, 2)]],
'I': [[(4, 0), (3, 6)]],
'J': [[(4, 0), (4, 3), (1, 6)]],
'K': [[(1, 0), (1, 6)], [(5, 0), (1, 3), (5, 6)]],
'L': [[(1, 0), (2, 6), (5, 5)]],
'M': [[(0, 6), (1, 0), (3, 4), (6, 0), (6, 6)]],
'N': [[(1, 6), (1, 0), (5, 5), (6, 0)]],
'O': [[(3, 0), (6, 3), (3, 6), (0, 3), (3, 0)]],
'P': [[(1, 0), (1, 6)], [(1, 0), (5, 2), (1, 4)]],
'Q': [[(3, 0), (6, 3), (3, 6), (0, 3), (3, 0)], [(4, 5), (6, 6)]],
'R': [[(1, 0), (1, 6)], [(1, 0), (5, 2), (1, 4)], [(2, 4), (5, 6)]],
'S': [[(5, 0), (1, 0), (5, 3), (1, 6)]],
'T': [[(0, 1), (6, 0)], [(3, 0), (2, 6)]],
'U': [[(1, 0), (2, 6), (5, 5), (5, 0)]],
'V': [[(1, 0), (3, 6), (5, 0)]],
'W': [[(0, 0), (1, 6), (3, 2), (6, 6), (6, 0)]],
'X': [[(0, 0), (6, 6)], [(6, 0), (3, 3), (2, 6)]],
'Y': [[(0, 0), (3, 3), (6, 0)], [(3, 3), (2, 6)]],
'Z': [[(0, 1), (6, 0), (0, 6), (6, 5)]],
'1': [[(1, 2), (4, 0), (3, 6)]],
'2': [[(1, 1), (3, 0), (5, 2), (1, 6), (5, 6)]],
'3': [[(1, 0), (5, 0), (2, 2), (5, 4), (1, 6)]],
'4': [[(4, 6), (4, 0), (0, 4), (6, 3)]],
'5': [[(5, 0), (1, 0), (1, 3), (5, 4), (1, 6)]],
'6': [[(5, 0), (1, 4), (3, 6), (5, 4), (3, 2)]],
'7': [[(0, 1), (6, 0), (2, 6)]],
'8': [[(3, 0), (5, 2), (1, 4), (3, 6), (5, 4), (1, 2), (3, 0)]],
'9': [[(1, 6), (5, 2), (3, 0), (1, 2), (3, 4)]],
'0': [[(3, 0), (6, 3), (3, 6), (0, 3), (3, 0)], [(3, 3), (3, 3)]],
'!': [[(3, 0), (3, 4)], [(3, 6), (3, 6)]],
"'": [[(3, 0), (3, 1)], [(2, 2), (2, 2)]],
'.': [[(3, 6), (3, 6)]],
',': [[(3, 5), (2, 6)]],
':': [[(3, 2), (3, 2)], [(3, 5), (3, 5)]],
'-': [[(1, 3), (5, 3)]],
'?': [[(1, 1), (3, 0), (5, 1), (3, 3), (3, 4)], [(3, 6), (3, 6)]],
}
def line(g, a, b):
    (x0, y0), (x1, y1) = a, b
    n = max(abs(x1 - x0), abs(y1 - y0), 1)
    for i in range(n + 1):
        g[round(y0 + (y1 - y0) * i / n)][round(x0 + (x1 - x0) * i / n)] = 'X'
def glyph(c):
    g = [['.'] * 7 for _ in range(7)]
    for pl in S[c]:
        for a, b in zip(pl, pl[1:]): line(g, a, b)
    return [''.join(r) for r in g]
G = {c: glyph(c) for c in CHARS}
def cell(c): return [r.replace('X', 'K') + '.' for r in G[c]] + ['........']
if __name__ == '__main__':
    # (one band: the tiles side by side, as tiles = txt reads them)
    print('\n'.join(' '.join(cell(c)[r] for c in CHARS) for r in range(8)))
