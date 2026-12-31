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
    ('M_AXES', [['ALL TWELVE AXES!', 'STRONG AS A BULL!']]),
    ('M_FRESCO', [['A FRESCO: YOUTHS LEAP OVER A CHARGING BULL']]),
    ('M_NEAR', [['THE WALLS SHAKE.', 'HE IS VERY NEAR.']]),
    ('M_SHORT', [['THE CLEW GROWS SMALL']]),
    ('M_SPENT', [['THE THREAD IS SPENT:', 'NO WAY BACK FROM HERE']]),
    ('M_PIT', [['YOU FALL INTO A PIT!']]),
    ('M_SPIKES', [['OUCH! SPIKES!']]),
    ('M_STONE', [['A STONE STRIKES YOU!']]),
    ('M_SOUND', [['THIS SOUND...', 'THE BEAST?']]),
    ('M_QUIETER', [['THE SOUND IS QUIETER HERE']]),
    ('M_LOUDER', [['...IS IT GETTING LOUDER?']]),
    ('M_SCROLL', [['AN ANCIENT SEAL:', 'HOW THE BEAST FIGHTS']]),                   # (a seal, not a scroll: the owner's, 2026-12-31)
    # the owner's (2026-12-11): Ariadne's, as he sets out
    ('M_ARIADNE', [['THESEUS, MY HERO,', 'GO AND FIND YOUR WAY BACK TO ME!']]),               # (white as the rest: her magenta read poorly, the owner's 2026-12-22)
    # a room with a hero's bones
    ('M_BONES', [['MANY HAVE TRIED...', 'YET NO ONE SURVIVED.'],
                 ['WILL I END UP LIKE THIS?'],
                 ['ANOTHER ONE...', 'BUT I PROMISED ARIADNE']]),
    # a room with a seal
    ('M_KNOWLEDGE', [['KNOWLEDGE IS POWER']]),
    # now and then, exploring, nothing else said
    ('M_ROAM', [['EVERY TURN TAKES ME FURTHER FROM THE SUN.'],
                ['WHO BUILT ALL THIS?'],                          # (the owner's, 2026-12-23: not the silence, read as a sign of him; packed as many bytes as it: nothing in bank 1 moved)
                ['WHAT HORRORS LIE AHEAD?'],
                ['EVEN THE GODS SEEM FAR AWAY.'],
                ['I MUST NOT LOSE MY WAY.'],
                ['HOW LONG HAVE I BEEN DOWN HERE?'],
                ['WAS THAT AN ECHO...', 'OR SOMETHING ELSE?'],
                ['I WONDER IF ARIADNE STILL WAITS.'],
                ['COURAGE, THESEUS.', 'REMEMBER YOUR PROMISE.'],
                ['THE WALLS THEMSELVES SEEM TO MOCK ME.'],
                ['THE LABYRINTH HAS A LIFE OF ITS OWN.'],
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
    # the false one (mynos-72se): the floor opens
    ('M_TRAP', [['A TRAP!', 'CURSE YOU, DAEDALUS!']]),
    # the bones' close-up (the owner's, mynos-4zav.26; 2026-12-15, the
    # owner's: whose they are said, not Theseus's: the close-up read as his
    # death, the death screen's skeleton its twin)
    ('M_RESPECT', [['OH, UNFORTUNATE PREDECESSOR, MY RESPECTS.']]),
    # Hermes's altar, his idol, the other jars (mynos-4zav.26)
    ('M_ALTAR', [['THE ALTAR IS EMPTY.', 'IT AWAITS ITS GOD.']]),
    ('M_IDOL', [['INSIDE: A GOLDEN HERMES.', 'HE BELONGS SOMEWHERE.']]),
    ('M_EMPTY', [['EMPTY.'], ['ONLY DUST.'], ['NOTHING. GNAWED CLEAN.']]),
    ('M_HERMES', [['GUIDE OF TRAVELLERS,', 'SPEED MY WAY HOME']]),
    # the thirteen (mynos-4zav.67, the owner's): met while the thread
    # lasts, home by it, their clew left; met without, they stay; one
    # maiden with Ariadne's crown (mynos-4zav.69)
    ('M_FREE_Y', [['A YOUTH OF ATHENS!', 'HOME BY YOUR THREAD, HE LEAVES YOU HIS CLEW']]),
    ('M_FREE_M', [['A MAIDEN OF ATHENS!', 'HOME BY YOUR THREAD, SHE LEAVES YOU HER CLEW']]),
    ('M_CROWN', [["SHE GIVES YOU ARIADNE'S CROWN.", 'ITS STARS LIGHT THE DARK']]),
    ('M_LOST_Y', [['A YOUTH OF ATHENS.', 'WITHOUT A THREAD HE KNOWS NO WAY BACK']]),
    ('M_LOST_M', [['A MAIDEN OF ATHENS.', 'WITHOUT A THREAD SHE KNOWS NO WAY BACK']]),
    ('M_KEEP', [["SHE HOLDS ARIADNE'S CROWN,", 'BUT KNOWS NO WAY BACK']]),
    # Ariadne's dancing floor (mynos-4zav.68)
    ('M_FLOOR', [['A DANCING FLOOR.', 'DANCERS PAINTED ON THE WALL']]),
    ('M_DANCED', [['THE CRANE DANCE!', 'SOMEWHERE, A GATE RISES']]),
    # the pool (Minos's ring)
    ('M_POOL', [['A DEEP POOL.', 'SOMETHING GLINTS FAR BELOW']]),
    ('M_RING', [['THE RING OF MINOS!', 'THE KING CAST IT AWAY. THE WATER KEPT IT']]),
    ('M_DROWN', [['NO BREATH LEFT.', 'THE WATER CASTS HIM UP']]),
    ('M_SHRINE', [['AN ALTAR, WET WITH SEA SPRAY.', 'NOTHING LIES ON IT']]),
    ('M_STORE', [['THE STOREROOMS.', 'GREAT JARS, EACH UNDER ITS SEAL']]),
    ('M_TABLET', [["A SCRIBE'S TABLET:", 'A SEAL, AND THE SIGN FOR HONEY']]),
    ('M_HONEY', [['HONEY!', 'STILL SWEET UNDER ITS SEAL']]),
    ('M_STING', [['A SCORPION,', 'ASLEEP IN THE DARK OF THE JAR']]),
    ('M_SHELL', [['A SPIRAL SHELL.', 'MINOS ONCE ASKED WHO COULD THREAD IT']]),
    ('M_THREADED', [['AN ANT, A THREAD, HONEY:', "DAEDALUS'S ANSWER, AND HIS PLAN"]]),
    ('M_CROSS', [['THREE WAYS MEET.', 'A LAMP BURNS HERE FOR HECATE']]),
    ('M_TORCH', [['HECATE TAKES THE HONEY.', 'HER FLAME GOES WITH HIM']]),
    ('M_SWORD', [['UNDER THE BONES, A GLINT:', 'A BRONZE SWORD, STILL KEEN']]),
    ('M_DIVER', [['ANOTHER DIVER.', 'HE DID NOT COME BACK UP']]),
    # every fourth captive home, a life (the owner's)
    # the pool's first section under water: the way out (the owner's words)
    ('M_UNDER', [['EXPLORE, OR SWIM UPWARDS', 'HERE TO GET OUT']]),
    ('M_LIFE', [['ATHENA IS PLEASED.', 'FOR LIVES SPARED, SHE GRANTS YOU ONE']]),
    ('M_SEA', [['THE SEA GOD TAKES THE RING.', 'HIS MAP SHOWS WHERE THEY WAIT']]),
    ('M_ATHENA', [['ATHENA IS VERY PLEASED', 'AND WILL HELP YOU']]),
    # the owner's (2026-12-21): a captive met in the escape, always
    ('M_FOLLOW', [['FOLLOW THESEUS TO SAFETY']]),
    # the owner's (2026-12-21): a passage caved in on the way out, reached
    # from his side; with Athena's help, her thread round it
    ('M_RUBBLE', [['RUBBLES IN THE WAY!', 'MUST DETOUR!']]),
    ('M_ATHENA_WAY', [['RUBBLES!', 'ATHENA SHOWS THE WAY']]),
    # the escape: a threaded room come into by its way-out door, the
    # thread from it to her ball in the middle only (the owner's,
    # 2026-12-22: it read as a mistake)
    ('M_BACK', [['THE THREAD LEADS BACK']]),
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
    ms = []; aa = []                           # each message's letters
    for name, n, ls in L:
        for attr, lines in ls:
            tt = []
            for r, t in lines:
                assert r == 24 - len(lines) + lines.index((r, t))   # (the last on row 23: rows from it)
                # (ASCII: tile writes it as text does, in the font; a
                # line's last letter + 128, its end)
                tt += [ord(ch) for ch in t[:-1]] + [ord(t[-1]) + 128]
            ms.append(tt); aa.append(attr)
    letters = sum(len(m) for m in ms)
    # packed (byte pairs, as 8-bit games did): each letter its number in
    # MP_TERM, the numbers on from there pairs of two (MP_PAIR: each half
    # a letter or a pair), the most frequent first, while one saves bytes;
    # a pair never across two messages (each unpacked alone)
    terms = sorted(set(c for m in ms for c in m)); num = {c: i for i, c in enumerate(terms)}
    seqs = [[num[c] for c in m] for m in ms]; pairs = []
    from collections import Counter
    while len(terms) + len(pairs) < 256:
        cnt = Counter(p for q in seqs for p in zip(q, q[1:]))
        if not cnt: break
        (a, b), k = cnt.most_common(1)[0]
        if k < 3: break
        code = len(terms) + len(pairs); pairs.append((a, b))
        def sub(q):
            o = []; i = 0
            while i < len(q):
                if i + 1 < len(q) and q[i] == a and q[i + 1] == b: o.append(code); i += 2
                else: o.append(q[i]); i += 1
            return o
        seqs = [sub(q) for q in seqs]
    MAXLEN = max(len(m) for m in ms)
    assert max(len(q) for q in seqs) < 256
    o = ["# messages.zt: Knossos's messages, made by art/messages.py (their texts",
         "# there; no game line: knossos.zt's, by use \"knossos\"): their numbers",
         "# (a pool: its first, NAME_N how many); each its lines in the corner,",
         "# right-aligned, the last on row 23 (its letters ASCII, a line's last +",
         "# 128; packed in byte pairs, MP_T, unpacked into ml_buf as it is shown);",
         "# its colour msg_attr's (bright white, else); the tables in bank 1 (data 1:",
         "# bank 0 full, mynos-4zav.71, .72), a message unpacked by msg_bytes (in the",
         "# home, paging it in); the rest in bank 0,",
         "# with show_msg that writes them (dark: msg_tick reveals them a letter at",
         "# a time)", ""]
    k = 1
    for name, n, ls in L:
        o.append('const %s = %d' % (name, k))
        if n > 1: o.append('const %s_N = %d' % (name, n))
        k += n
    def table(nm, ty, vs, where='bank 0'):
        rows = [', '.join(map(str, vs[i:i + 24])) for i in range(0, len(vs), 24)]
        o.append('const %s: rom %s[] = [%s] %s' % (nm, ty, (',\n    ').join(rows), where))
    o.append('const MP_N = %d                           # MP_TERM\'s letters' % len(terms))
    table('MP_L', 'u8', [len(q) for q in seqs], 'data 1')
    table('MP_T', 'u8', [c for q in seqs for c in q], 'data 1')
    table('MP_TERM', 'u8', terms, 'data 1')
    table('MP_PAIR', 'u8', [h for pr in pairs for h in pr], 'data 1')
    o.append('var ml_buf: u8[%d]                        # the message shown, unpacked' % MAXLEN)
    o.append('')
    o.append('# a line of ml_buf from o: its length (to its last letter, + 128)')
    o.append('proc line_len(o: u8) -> u8 bank 0:')
    o.append('    let n: u8 = 1')
    o.append('    while ml_buf[o] < 128:')
    o.append('        o += 1')
    o.append('        n += 1')
    o.append('    return n')
    o.append('')
    o.append('# message msg unpacked into ml_buf: its letters (m_len), its first row')
    o.append('# (m_row: a row a line, the last 23); all in the home, the tables\' bank 1')
    o.append('# paged in meanwhile (zt_map: rv_bank kept for the interrupt), the bank')
    o.append('# it found put back (bank 0 full, mynos-4zav.72)')
    o.append('proc msg_bytes():')
    o.append('    asm:')
    for l in ['ld a,24', 'ld ({&m_row}),a', 'ld a,(rv_bank)', 'push af', 'ld a,1', 'call zt_map',
              'ld a,{msg}', 'ld b,a', 'ld hl,{&MP_T}', 'ld de,{&MP_L}',
              '.skip:', 'dec b', 'jr z,.found', 'ld a,(de)', 'inc de', 'add a,l', 'ld l,a', 'jr nc,.skip', 'inc h', 'jr .skip',
              '.found:', 'ld a,(de)', 'ld b,a', 'ld de,{&ml_buf}',
              '.next:', 'ld a,(hl)', 'inc hl', 'push hl', 'push bc', 'call .one', 'pop bc', 'pop hl', 'djnz .next',
              'ex de,hl', 'ld de,{&ml_buf}', 'or a', 'sbc hl,de', 'ld a,l', 'ld ({&m_len}),a',
              'pop af', 'jp zt_map',
              # A: a letter's number or a pair's: its letters at DE on
              '.one:', 'cp {MP_N}', 'jr nc,.pair', 'ld hl,{&MP_TERM}', 'add a,l', 'ld l,a', 'jr nc,.t', 'inc h',
              '.t:', 'ld a,(hl)', 'ld (de),a', 'inc de', 'or a', 'ret p', 'ld hl,{&m_row}', 'dec (hl)', 'ret',
              '.pair:', 'sub {MP_N}', 'ld l,a', 'ld h,0', 'add hl,hl', 'ld bc,{&MP_PAIR}', 'add hl,bc',
              'ld a,(hl)', 'inc hl', 'push hl', 'call .one', 'pop hl', 'ld a,(hl)', 'jr .one']:
        o.append('        ' + l)
    o.append('')
    o.append('proc msg_find() bank 0:')
    o.append('    msg_bytes()')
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
    # (from row m_row to 23, each line right-aligned: its letters (ml_buf,
    # a line's last + 128) as tiles, their cells black on black. In
    # assembly, B the letter, C the row, D the column: bank 0 full)
    asm = '''ld b,0
ld a,({&m_row})
ld c,a
.r:
ld a,c
cp 24
jr nc,.e
ld a,b
ld (a_line_len_o),a
push bc
call p_line_len
pop bc
neg
add a,32
ld d,a
.k:
ld a,d
cp 32
jr nc,.n
push bc
push de
ld e,b
ld d,0
ld hl,{&ml_buf}
add hl,de
ld a,(hl)
and 127
pop de
push de
push af
ld e,d
di
call rt_txt_at
pop af
call rt_txt_putc
ei
pop de
pop bc
push bc
push de
ld e,c
xor a
call zx_ula_attr
pop de
pop bc
inc b
inc d
jr .k
.n:
inc c
jr .r
.e:
ld a,({&m_shown})
ld (a_reveal_n),a
jp p_reveal'''
    o.append('    # (from row m_row to 23, each line right-aligned: its letters (ml_buf,')
    o.append('    # a line\'s last + 128) as tiles, their cells black on black, then')
    o.append('    # those shown revealed. In assembly, B the letter, C the row, D the')
    o.append('    # column: bank 0 full)')
    o.append('    asm:')
    for l in asm.split('\n'): o.append('        ' + l)
    o.append('')
    o.append('# the corner cleared')
    o.append('proc msg_clear() bank 0:')
    assert all(32 - WIDTH[r] == (60 - 2 * r if r < 21 else 18) for r in ROWS)
    o.append('    for r in %d .. %d:' % (ROWS[0], ROWS[-1] + 1))
    o.append('        for k in (60 - 2 * r if r < 21 else 18) .. 32: tile k, r, 32')
    with open(out, 'w') as f: f.write('\n'.join(o) + '\n')
    print('%d messages, %d letters, packed %d + %d pairs (%d bytes), the longest %d' % (len(aa), letters, sum(len(q) for q in seqs), len(pairs), sum(len(q) for q in seqs) + len(seqs) + len(terms) + 2 * len(pairs), MAXLEN))
    for name, n, ls in L:
        print(name)
        for attr, lines in ls:
            [print('  %2d %s%s' % (r, ' ' * (32 - len(t)), t)) for r, t in lines]

main()
