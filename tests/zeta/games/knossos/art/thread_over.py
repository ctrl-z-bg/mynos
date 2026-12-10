# thread_over.py: the thread across a pit or through spikes (objects.txt;
# mynos-4zav.15): no slab there to lay it on, so an object over the cell,
# its picture the thread's line of blocks.py (cut to 24 x 16: the cell's
# floor from its line 12, columns 4 to 27), outlined black. Placed at the
# cell's middle (16 cx + 8, 16 cy + 8), foot 8, base 1, it lies where the
# block's would. python3 art/thread_over.py
import os, sys
sys.path.insert(0, os.path.dirname(__file__))
import io, contextlib
with contextlib.redirect_stdout(io.StringIO()):
    import blocks
def over(axis):
    g = blocks.thread(axis)
    line = blocks.floor()
    rows = []
    for y in range(12, 28):
        rows.append(''.join('X' if g[y][x] == 'X' and line[y][x] != 'X' else '.' for x in range(4, 28)))
    out = [list(r) for r in rows]
    for y in range(16):
        for x in range(24):
            if rows[y][x] == '.' and any(0 <= y + b < 16 and 0 <= x + a < 24 and rows[y + b][x + a] == 'X' for a, b in ((1, 0), (-1, 0), (0, 1), (0, -1))):
                out[y][x] = '-'
    return [''.join(r) for r in out]
print('; the thread across a pit or through spikes (art/thread_over.py)')
for n, a in (('thread_ox', 'x'), ('thread_oy', 'y')):
    print('object %s foot 8 base 1 width 24' % n); print('\n'.join(over(a))); print()
