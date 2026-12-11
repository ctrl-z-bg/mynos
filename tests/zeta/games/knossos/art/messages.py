# messages.py: Knossos's messages (mynos-4zav.21), bottom right, in the
# corner the rooms never draw on, and only there (not under the room):
# each its text, its words wrapped into the corner's stepped lines (rows
# 18 to 23, as wide as the corner is there: 8, 10, 12, 14, 14, 14),
# right-aligned, read as they are said (lay), the last on row 23. Written dark, revealed a letter at a time (knossos.zt's
# msg_tick). Writes knossos/messages.zt:  python3 art/messages.py
import os
here = os.path.dirname(os.path.abspath(__file__)); out = os.path.join(here, '..', 'messages.zt')
ROWS = [18, 19, 20, 21, 22, 23]
WIDTH = {18: 8, 19: 10, 20: 12, 21: 14, 22: 14, 23: 14}
FONT = set(" 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ!'.,:-?")
MSGS = [   # (its name, its parts)
    ('M_PALACE', ['HOUSE OF THE DOUBLE AXE.', 'THE BEAST WAITS WITHIN']),
    ('M_AXE', ['A DOUBLE AXE!', 'YOUR ARM GROWS STRONGER']),
    ('M_AXES', ['ALL EIGHT AXES!', 'STRONG AS A BULL!']),
    ('M_FRESCO', ['A FRESCO: YOUTHS LEAP OVER A CHARGING BULL']),
    ('M_NEAR', ['THE WALLS SHAKE.', 'HE IS VERY NEAR.']),
    ('M_SHORT', ['THE SPOOL GROWS LIGHT']),
    ('M_SPENT', ['THE THREAD IS SPENT:', 'NO WAY BACK FROM HERE']),
    ('M_PIT', ['YOU FALL INTO A PIT!']),
    ('M_SPIKES', ['OUCH! SPIKES!']),
    ('M_FALLING', ['THE PALACE IS FALLING!', 'FOLLOW THE THREAD OUT']),
    ('M_STONE', ['A STONE STRIKES YOU!']),
    ('M_SOUND', ['THIS SOUND...', 'THE BEAST?']),
    ('M_QUIETER', ['THE SOUND IS QUIETER HERE']),
    ('M_LOUDER', ['...IS IT GETTING LOUDER?']),
    ('M_SCROLL', ['AN ANCIENT SCROLL:', 'HOW THE BEAST FIGHTS']),
    ('M_GO_LEFT', ['GO LEFT']),
    ('M_GO_RIGHT', ['GO RIGHT']),
    ('M_GO_UP', ['GO UP']),
    ('M_GO_DOWN', ['GO DOWN']),
]

def lay(parts):
    """its lines (row, text), read as they are said: a sentence ending
    where a line does (never in a line's middle), each line of a sentence
    no longer than the one under it (the corner's slope; the first the
    shortest; a sentence a slope of its own), no line
    of a lone short word; then as few lines as that takes, the steps
    filled (every way of breaking its words tried)"""
    words = ' '.join(parts).split(' ')
    def splits(ws, k):
        if k == 1:
            yield [ws]; return
        for i in range(1, len(ws) - k + 2):
            for rest in splits(ws[i:], k - 1):
                yield [ws[:i]] + rest
    best = None
    for n in range(1, len(ROWS) + 1):
        rows = ROWS[-n:]
        for sp in (splits(words, n) if len(words) >= n else []):
            lines = [' '.join(w) for w in sp]
            if any(len(t) > WIDTH[r] for r, t in zip(rows, lines)): continue
            inner = sum(1 for w in sp for x in w[:-1] if x[-1] in '.!?:')
            # (the slope within a sentence: a new one may start shorter)
            rising = sum(1 for a, b in zip(lines, lines[1:]) if len(a) > len(b) and a[-1] not in '.!?:')
            lone = sum(1 for w in sp if len(w) == 1 and len(w[0]) <= 3)
            slack = sum((WIDTH[r] - len(t)) ** 2 for r, t in zip(rows, lines))
            key = 200 * inner + 60 * rising + 90 * lone + 8 * n + slack / 10
            if best is None or key < best[0]: best = (key, list(zip(rows, lines)))
    if best is None: raise SystemExit('message too long for the corner: %r' % parts)
    return best[1]

def main():
    L = []
    starts = [0]; rr = []; cc = []; ll = []
    for name, parts in MSGS:
        for p in parts: assert set(p) <= FONT, p
        lines = lay(parts)
        L.append((name, lines))
        for r, t in lines:
            rr.append(r); cc.append(32 - len(t)); ll.append(len(t))
        starts.append(len(rr))
    o = ["# messages.zt: Knossos's messages, made by art/messages.py (their texts",
         "# there; no game line: knossos.zt's, by use \"knossos\"): their numbers;",
         "# each its lines in the corner (ML_R row, ML_C column, ML_L length; a",
         "# message's lines from ML_AT[k - 1] to ML_AT[k]); show_msg writes them",
         "# (dark: msg_tick reveals them a letter at a time)", ""]
    for k, (name, _) in enumerate(L, 1):
        o.append('const %s = %d' % (name, k))
    o.append('const ML_AT: rom u8[] = [%s]' % ', '.join(map(str, starts)))
    o.append('const ML_R: rom u8[] = [%s]' % ', '.join(map(str, rr)))
    o.append('const ML_C: rom u8[] = [%s]' % ', '.join(map(str, cc)))
    o.append('const ML_L: rom u8[] = [%s]' % ', '.join(map(str, ll)))
    o.append('')
    o.append('# (in bank 0, the home\'s second half: bank 4 is full)')
    o.append('proc show_msg() bank 0:')
    o.append('    msg_clear()')
    o.append('    color black on black')
    for k, (name, lines) in enumerate(L):
        o.append('    %s msg == %s:' % ('if' if k == 0 else 'elif', name))
        for r, t in lines:
            o.append('        text %d, %d, "%s"' % (32 - len(t), r, t))
    o.append('    color white on black')
    o.append('    reveal(m_shown)')
    o.append('')
    o.append('# the corner cleared')
    o.append('proc msg_clear() bank 0:')
    for r in ROWS:
        o.append('    text %d, %d, "%s"' % (32 - WIDTH[r], r, ' ' * WIDTH[r]))
    with open(out, 'w') as f: f.write('\n'.join(o) + '\n')
    for name, lines in L:
        print(name); [print('  %2d %s%s' % (r, ' ' * (32 - len(t)), t)) for r, t in lines]

main()
