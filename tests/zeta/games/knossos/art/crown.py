# crown.py: the HUD's sign of Ariadne's crown (mynos-4zav.69), top right
# under the lives: the Corona Borealis's seven stars white over the gold
# crown, 24 x 16 (the owner's choice, 2026-12-17); its six cells at 232
# (the duel's vase's, unused in the labyrinth): knossos/crown.txt, and
# their layout for knossos.zt's CROWN (0: blank):  python3 art/crown.py
import os
here = os.path.dirname(os.path.abspath(__file__))
C = [
"............S...........",
"........S..SSS.S........",
".......SSS..S.SSS.......",
".....S..S......S..S.....",
"....SSS..........SSS....",
".S...S............S...S.",
"SSS..................SSS",
".S....................S.",
"..Y....Y...YY...Y....Y..",
".YYY..YYY..YY..YYY..YYY.",
".YYY..YYY.YYYY.YYY..YYY.",
".YYYYYYYYYYYYYYYYYYYYYY.",
".YYYYYYYYYYYYYYYYYYYYYY.",
".YY.YYYY.YY..YY.YYYY.YY.",
".YYYYYYYYYYYYYYYYYYYYYY.",
"..YYYYYYYYYYYYYYYYYYYY..",
]
assert len(C) == 16 and all(len(r) == 24 for r in C)
AT = 232
cells, layout = [], []
for cy in range(2):
    for cx in range(3):
        ink = 'W' if cy == 0 else 'Y'
        t = tuple(''.join(ink if c != '.' else '.' for c in C[8 * cy + y][8 * cx:8 * cx + 8]) for y in range(8))
        if all(set(r) == {'.'} for r in t): layout.append(0); continue
        if t not in cells: cells.append(t)
        layout.append(AT + cells.index(t))
with open(os.path.join(here, '..', 'crown.txt'), 'w') as f:
    for y in range(8): f.write(' '.join(t[y] for t in cells) + '\n')
print('%d cells; CROWN = %s' % (len(cells), layout))
