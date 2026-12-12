# caduceus.py: the HUD's sign of Hermes's idol (mynos-4zav.26), top left
# under the labrys: his staff as on the owner's close-up (knossos/
# hermes.png), its wings white, the snakes and the staff gold, 24 x 48;
# its cells (3 across, 6 down) kept once (12: the staff's repeats, the
# blank ones none), at 244 (past the vase's): knossos/cadu.txt, and their
# layout for knossos.zt's CADU (0: blank):  python3 art/caduceus.py
import os
here = os.path.dirname(os.path.abspath(__file__))
C = [
"..........XXXX..........",
"..........XXXX..........",
".....XXX...XX...XXX.....",
"...XXXXXX..XX..XXXXXX...",
".XXX-XXXXX.XX.XXXXX-XXX.",
"XXX-XX-XXXXXXXXXX-XX-XXX",
"XX-XX-XX-XXXXXX-XX-XX-XX",
"X.XX.XX.XX.XX.XX.XX.XX.X",
"...........XX...........",
"...........XX...........",
"......XXX..XX..XXX......",
".....XX.XX.XX.XX.XX.....",
".....XX..XXXXXX..XX.....",
"......XX...XX...XX......",
"......XX...XX...XX......",
".......XX..XX..XX.......",
".........XXXXXX.........",
".......XX..XX..XX.......",
"......XX...XX...XX......",
".....XX....XX....XX.....",
".....XX....XX....XX.....",
".....XX....XX....XX.....",
"......XX...XX...XX......",
".......XX..XX..XX.......",
".........XXXXXX.........",
"...........XX...........",
] + ["...........XX..........."] * 20 + [
"..........XXXX..........",
".........XXXXXX.........",
]
assert len(C) == 48 and all(len(r) == 24 for r in C)
AT = 244
cells, layout = [], []
for cy in range(6):
    for cx in range(3):
        ink = 'W' if cy == 0 else 'Y'
        t = tuple(''.join(ink if c == 'X' else '.' for c in C[8 * cy + y][8 * cx:8 * cx + 8]) for y in range(8))
        if all(set(r) == {'.'} for r in t): layout.append(0); continue
        if t not in cells: cells.append(t)
        layout.append(AT + cells.index(t))
assert len(cells) <= 12, len(cells)
with open(os.path.join(here, '..', 'cadu.txt'), 'w') as f:
    for y in range(8): f.write(' '.join(t[y] for t in cells) + '\n')
print('%d cells; CADU = %s' % (len(cells), layout))
