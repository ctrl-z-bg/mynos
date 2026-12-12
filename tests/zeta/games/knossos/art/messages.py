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
# (its name, its texts: one, or a pool the game picks from (NAME the
# first, NAME_N how many), each its parts; its colour, bright white else)
WHITE, MAGENTA = 0x47, 0x43
MSGS = [
    ('M_PALACE', [['HOUSE OF THE DOUBLE AXE.', 'THE BEAST WAITS WITHIN']]),
    ('M_AXE', [['A DOUBLE AXE!', 'YOUR ARM GROWS STRONGER']]),
    ('M_AXES', [['ALL EIGHT AXES!', 'STRONG AS A BULL!']]),
    ('M_FRESCO', [['A FRESCO: YOUTHS LEAP OVER A CHARGING BULL']]),
    ('M_NEAR', [['THE WALLS SHAKE.', 'HE IS VERY NEAR.']]),
    ('M_SHORT', [['THE SPOOL GROWS LIGHT']]),
    ('M_SPENT', [['THE THREAD IS SPENT:', 'NO WAY BACK FROM HERE']]),
    ('M_PIT', [['YOU FALL INTO A PIT!']]),
    ('M_SPIKES', [['OUCH! SPIKES!']]),
    ('M_STONE', [['A STONE STRIKES YOU!']]),
    ('M_SOUND', [['THIS SOUND...', 'THE BEAST?']]),
    ('M_QUIETER', [['THE SOUND IS QUIETER HERE']]),
    ('M_LOUDER', [['...IS IT GETTING LOUDER?']]),
    ('M_SCROLL', [['AN ANCIENT SCROLL:', 'HOW THE BEAST FIGHTS']]),
    # the owner's (2026-12-11): Ariadne's, as he sets out
    ('M_ARIADNE', [['THESEUS, MY HERO,', 'GO AND FIND YOUR WAY BACK TO ME!']], MAGENTA),
    # a room with a hero's bones
    ('M_BONES', [['MANY HAVE TRIED...', 'YET NO ONE SURVIVED.'],
                 ['WILL I END UP LIKE THIS?'],
                 ['ANOTHER ONE...', 'BUT I PROMISED ARIADNE']]),
    # a room with a scroll
    ('M_KNOWLEDGE', [['KNOWLEDGE IS POWER']]),
    # now and then, exploring, nothing else said
    ('M_ROAM', [['EVERY TURN TAKES ME FURTHER FROM THE SUN.'],
                ['THE SILENCE IS UNNATURAL...'],
                ['WHAT HORRORS LIE AHEAD?'],
                ['EVEN THE GODS SEEM FAR AWAY.'],
                ['I MUST NOT LOSE MY WAY.'],
                ['HOW LONG HAVE I BEEN DOWN HERE?'],
                ['WAS THAT AN ECHO...', 'OR SOMETHING ELSE?'],
                ['I WONDER IF ARIADNE STILL WAITS.'],
                ['COURAGE, THESEUS.', 'REMEMBER YOUR PROMISE.'],
                ['THE WALLS THEMSELVES SEEM TO MOCK ME.'],
                ['THE LABYRINTH HAS A LIFE OF ITS OWN.'],
                ['GETTING IN WAS THE EASY PART.'],
                ['I FEAR NO MAN.', 'BUT THIS IS NO MAN.']]),
    # the escape, now and then
    ('M_RUN', [['THE WALLS ARE COMING DOWN!'],
               ['THE EARTH ITSELF IS AGAINST ME!'],
               ['I DID NOT SLAY THE BEAST TO DIE HERE!'],
               ['THE GODS DEMAND ONE FINAL TRIAL.'],
               ['FASTER, THESEUS!', 'FASTER!'],
               ['THE THREAD...', 'MY ONLY HOPE.'],
               ['THE LABYRINTH WILL NOT CLAIM ME!'],
               ['NOT NOW!', 'NOT AFTER ALL THIS!'],
               ['ASTERION SHALL NOT HAVE THE LAST LAUGH!'],
               ['EVERY SECOND COULD BE MY LAST.'],
               ['DEATH IS AT MY HEELS!'],
               ['THE BEAST IS DEAD', 'BUT ITS LAIR LIVES ON!']]),
    # the escape, the thread there
    ('M_THREAD', [['NO TIME TO THINK.', 'FOLLOW THE THREAD!'],
                  ['ARIADNE...', 'I WILL NOT FAIL YOU!'],
                  ['HER THREAD IS MY LIFELINE.'],
                  ['HOLD ON, MY LOVE.', 'I AM COMING!'],
                  ['ONE PROMISE.', 'ONE THREAD.', 'ONE CHANCE.'],
                  ['SHE GAVE ME MORE THAN A THREAD.', 'SHE GAVE ME HOPE.']]),
    # the escape, near the way out
    ('M_OUT', [['A BREATH OF FRESH AIR!'],
               ['IS THAT DAYLIGHT?'],
               ['JUST A LITTLE FURTHER...'],
               ['I CAN ALMOST HEAR HER VOICE!'],
               ["SO CLOSE NOW...", "DON'T LOOK BACK!"],
               ['ONE LAST EFFORT AND I SHALL BE FREE!']]),
    # the gates (mynos-4zav.25, the owner's): a lever's room, first seen;
    # a lever pulled
    ('M_MECHANISM', [['A MECHANISM OF SORTS...']]),
    ('M_GATE', [['SOMEWHERE, A GATE RISES']]),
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
    L = []                                     # (name, its count, [(attr, lines)])
    for m in MSGS:
        name, alts = m[0], m[1]
        attr = m[2] if len(m) > 2 else WHITE
        ls = []
        for parts in alts:
            for p in parts: assert set(p) <= FONT, p
            ls.append((attr, lay(parts)))
        L.append((name, len(alts), ls))
    starts = [0]; rr = []; cc = []; ll = []; oo = []; tt = []; aa = []
    for name, n, ls in L:
        for attr, lines in ls:
            for r, t in lines:
                rr.append(r); cc.append(32 - len(t)); ll.append(len(t)); oo.append(len(tt))
                assert r == 24 - len(lines) + lines.index((r, t))   # (the last on row 23: rows from it)
                # (ASCII: tile writes it as text does, in the font; a
                # line's last letter + 128, its end)
                tt += [ord(ch) for ch in t[:-1]] + [ord(t[-1]) + 128]
            starts.append(len(rr)); aa.append(attr)
    assert len(rr) < 256, len(rr)
    o = ["# messages.zt: Knossos's messages, made by art/messages.py (their texts",
         "# there; no game line: knossos.zt's, by use \"knossos\"): their numbers",
         "# (a pool: its first, NAME_N how many); each its lines in the corner,",
         "# right-aligned, the last on row 23 (a message's lines from ML_AT[k - 1]",
         "# to ML_AT[k]; their letters one after the other in ML_T, ASCII, a line's",
         "# last + 128); its colour msg_attr's (bright white, else); all in bank 0,",
         "# with show_msg that writes them (dark: msg_tick reveals them a letter at",
         "# a time)", ""]
    k = 1
    for name, n, ls in L:
        o.append('const %s = %d' % (name, k))
        if n > 1: o.append('const %s_N = %d' % (name, n))
        k += n
    def table(nm, ty, vs):
        rows = [', '.join(map(str, vs[i:i + 24])) for i in range(0, len(vs), 24)]
        o.append('const %s: rom %s[] = [%s] bank 0' % (nm, ty, (',\n    ').join(rows)))
    table('ML_AT', 'u8', starts); table('ML_T', 'u8', tt)
    o.append('')
    o.append('# a line of ML_T from o: its length (to its last letter, + 128)')
    o.append('proc line_len(o: u16) -> u8 bank 0:')
    o.append('    let n: u8 = 1')
    o.append('    while ML_T[o] < 128:')
    o.append('        o += 1')
    o.append('        n += 1')
    o.append('    return n')
    o.append('')
    o.append('# message msg: its first letter in ML_T (m_off: the lines before it')
    o.append('# counted), its first row (m_row), its letters (m_len)')
    o.append('proc msg_find() bank 0:')
    o.append('    let o: u16 = 0')
    o.append('    let n: u8 = ML_AT[msg - 1]')
    o.append('    while n > 0:')
    o.append('        if ML_T[o] >= 128: n -= 1')
    o.append('        o += 1')
    o.append('    m_off = o')
    o.append('    n = ML_AT[msg] - ML_AT[msg - 1]')
    o.append('    m_row = 24 - n')
    o.append('    m_len = 0')
    o.append('    while n > 0:')
    o.append('        if ML_T[o] >= 128: n -= 1')
    o.append('        o += 1')
    o.append('        m_len += 1')
    o.append('')
    # (the colour: the messages not bright white, by number)
    o.append('# its colour')
    o.append('proc msg_attr() -> u8 bank 0:')
    k = 1
    for name, n, ls in L:
        for attr, lines in ls:
            if attr != WHITE: o.append('    if msg == %d: return %d' % (k, attr))
            k += 1
    o.append('    return %d' % WHITE)
    o.append('')
    o.append('# message msg, its letters written dark (their cells black on black)')
    o.append('proc show_msg() bank 0:')
    o.append('    msg_clear()')
    o.append('    msg_find()')
    o.append('    let o: u16 = m_off')
    o.append('    for r in m_row .. 24:')
    o.append('        let l: u8 = line_len(o)')
    o.append('        for k in 32 - l .. 32:')
    o.append('            tile k, r, ML_T[o] & 127')
    o.append('            ula.attr(k, r, 0)')
    o.append('            o += 1')
    o.append('    reveal(m_shown)')
    o.append('')
    o.append('# the corner cleared')
    o.append('proc msg_clear() bank 0:')
    for r in ROWS:
        o.append('    text %d, %d, "%s"' % (32 - WIDTH[r], r, ' ' * WIDTH[r]))
    with open(out, 'w') as f: f.write('\n'.join(o) + '\n')
    print('%d messages, %d lines, %d letters' % (len(aa), len(rr), len(tt)))
    for name, n, ls in L:
        print(name)
        for attr, lines in ls:
            [print('  %2d %s%s' % (r, ' ' * (32 - len(t)), t)) for r, t in lines]

main()
