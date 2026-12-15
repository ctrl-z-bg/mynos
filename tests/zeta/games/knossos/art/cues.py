# cues.py: the owner's two cues (2026-12-11; their packages: a compact AY
# player shared by both and their scores, 30 s each, three voices), as
# Zeta songs: a death's, "The Thread Falls Silent"; the victory's, "A Hero
# Returns". Each score decoded (each byte: the upper 3 bits its length in
# eighth-note rows, the lower 5 a pitch of their shared table, 0 a rest),
# played by the game's own player (runtime/music.asm) at their tempo (72
# rows of 20.8 frames: a quarter note 72 a minute). Their voices' volumes
# steady, a step under their peaks (14, 11, 12: their decay to a floor is
# not the player's), the last chord dying away as theirs does.
# Writes knossos/sound/death.mml and victory.mml:  python3 art/cues.py
import os
here = os.path.dirname(os.path.abspath(__file__))
DEATH = [
    [0x53,0x57,0x35,0x33,0x54,0x33,0x32,0x51,0x52,0x54,0x33,0x32,
     0x50,0x32,0x34,0x56,0x77,0x35,0x53,0x52,0x50,0x32,0x35,0x74,
     0x33,0x51,0x50,0x31,0x30,0x4d,0x51,0x33,0x37,0x58,0x57,0x34,
     0x33,0x52,0x54,0x33,0x32,0x30,0x2d,0xae,0x20],
    [0x71,0x6e,0x4e,0x51,0x4e,0x6f,0x6b,0x4d,0x50,0x52,0x51,0x4a,
     0x4e,0x50,0x49,0x4c,0x6e,0x31,0x4e,0x4a,0x4d,0x49,0x4e,0x51,
     0x4a,0x4b,0x4e,0x49,0x4d,0x50,0x49,0x68,0x4a,0x20],
    [0x85,0x42,0x83,0x48,0x86,0x43,0x82,0x47,0x85,0x42,0x84,0x41,
     0x83,0x48,0x82,0x47,0x85,0x42,0x81,0x45,0x82,0x47,0xa5,0x20]]
VICTORY = [
    [0x31,0x33,0x55,0x58,0x57,0x35,0x34,0x51,0x35,0x33,0x51,0x53,
     0x52,0x75,0x20,0x33,0x37,0x58,0x57,0x54,0x57,0x58,0x57,0x34,
     0x32,0x54,0x55,0x32,0x33,0x35,0x20,0x31,0x33,0x35,0x78,0x57,
     0x58,0x57,0x35,0x35,0x32,0x33,0x55,0xb8,0x20],
    [0x4a,0x51,0x53,0x4b,0x4e,0x4e,0x51,0x4c,0x51,0x50,0x72,0x20,
     0x51,0x53,0x51,0x4e,0x51,0x54,0x4b,0x4e,0x52,0x50,0x4c,0x30,
     0x20,0x4a,0x31,0x73,0x51,0x54,0x51,0x50,0x50,0x52,0xb3,0x20],
    [0x88,0x44,0x83,0x48,0x82,0x44,0x84,0x21,0x20,0x85,0x42,0x83,
     0x48,0x81,0x45,0x84,0x21,0x20,0x88,0x44,0x83,0x48,0x84,0x41,
     0xa8,0x20]]
# the owner's (2026-12-15): the victory's bass held through its two
# rests (a G2 eighth, then an eighth where all three voices rested: a
# gap): a G2 quarter each
def held(bs):
    out = []
    for b in bs:
        if b == 0x20 and out and out[-1] == 0x21: out[-1] = 0x41
        else: out.append(b)
    return out
VICTORY[2] = held(VICTORY[2])
# its pitch table, as named there (index 1 on)
PITCH = ['G2','A2','Bb2','C3','D3','Eb3','E3','F3','G3','A3','Bb3','C4',
         'C#4','D4','Eb4','E4','F4','G4','A4','Bb4','C5','C#5','D5','F5']
LEN = {1: '8', 2: '4', 3: '4.', 4: '2', 5: '2&8', 6: '2.'}   # rows: an MML length
VOL = [13, 10, 11]

def mml_note(name, rows):
    n, o = name[:-1], name[-1]
    n = n[0] + {'b': '-', '#': '#'}.get(n[1:], '')
    ls = LEN[rows].split('&')
    return '&'.join('O%s%s%s' % (o, n, l) for l in ls)

# the last chord dying away, as the cue's own player has it (no abrupt
# cut, no buzz held to the end): its notes tied an eighth at a time, the
# volume stepping down to nothing
def fade(name, rows, v):
    n, o = name[:-1], name[-1]
    n = n[0] + {'b': '-', '#': '#'}.get(n[1:], '')
    steps = [max(1, v - round(i * v / rows)) for i in range(rows)]
    return ' & '.join('V%d O%s%s8' % (st, o, n) for st in steps) + ' V%d' % v

def voice(bs, v):
    out = []
    rows = 0
    last = max(i for i, b in enumerate(bs) if b & 31)
    for i, b in enumerate(bs):
        r, p = b >> 5, b & 31
        if p == 0: out.append(' '.join('R' + l for l in LEN[r].split('&')))
        elif i == last: out.append(fade(PITCH[p - 1], r, v))
        else: out.append(mml_note(PITCH[p - 1], r))
        rows += r
    return out, rows

def write(name, title, voices):
    lines = ['; KNOSSOS, %s: "%s", the owner\'s cue (30 s,' % (name, title),
             '; three voices; art/cues.py from its score). 72 a minute, once.',
             'loop: no', '']
    for k, (ch, bs) in enumerate(zip('ABC', voices)):
        notes, rows = voice(bs, VOL[k])
        assert rows == 72, (title, ch, rows)
        lines.append('%s: T72 V%d L8' % (ch, VOL[k]))
        for i in range(0, len(notes), 8):
            lines.append('%s: %s' % (ch, ' '.join(notes[i:i + 8])))
        lines.append('')
    open(os.path.join(here, '..', 'sound', name + '.mml'), 'w').write('\n'.join(lines))

write('death', 'The Thread Falls Silent', DEATH)
write('victory', 'A Hero Returns', VICTORY)
