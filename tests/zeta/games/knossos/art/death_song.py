# death_song.py: "The Thread Falls Silent", the owner's death cue (2026-12-11;
# its package: a compact AY player and its score, 30 s, three voices) as a
# Zeta song: its score decoded (each byte: the upper 3 bits its length in
# eighth-note rows, the lower 5 a pitch of its table, 0 a rest), played by
# the game's own player (runtime/music.asm) at its tempo (72 rows of 20.8
# frames: a quarter note 72 a minute). Its voices' volumes steady, a step
# under its peaks (14, 11, 12: its decay to a floor is not the player's).
# Writes knossos/sound/death.mml:  python3 art/death_song.py
import os
here = os.path.dirname(os.path.abspath(__file__))
VOICES = [
    [0x53,0x57,0x35,0x33,0x54,0x33,0x32,0x51,0x52,0x54,0x33,0x32,
     0x50,0x32,0x34,0x56,0x77,0x35,0x53,0x52,0x50,0x32,0x35,0x74,
     0x33,0x51,0x50,0x31,0x30,0x4d,0x51,0x33,0x37,0x58,0x57,0x34,
     0x33,0x52,0x54,0x33,0x32,0x30,0x2d,0xae,0x20],
    [0x71,0x6e,0x4e,0x51,0x4e,0x6f,0x6b,0x4d,0x50,0x52,0x51,0x4a,
     0x4e,0x50,0x49,0x4c,0x6e,0x31,0x4e,0x4a,0x4d,0x49,0x4e,0x51,
     0x4a,0x4b,0x4e,0x49,0x4d,0x50,0x49,0x68,0x4a,0x20],
    [0x85,0x42,0x83,0x48,0x86,0x43,0x82,0x47,0x85,0x42,0x84,0x41,
     0x83,0x48,0x82,0x47,0x85,0x42,0x81,0x45,0x82,0x47,0xa5,0x20]]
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

lines = ['; KNOSSOS, a death: "The Thread Falls Silent", the owner\'s cue (30 s,',
         '; three voices; art/death_song.py from its score). 72 a minute, once.',
         'loop: no', '']
for ch, bs in zip('ABC', VOICES):
    notes, rows = voice(bs, VOL['ABC'.index(ch)])
    assert rows == 72, (ch, rows)
    lines.append('%s: T72 V%d L8' % (ch, VOL['ABC'.index(ch)]))
    for i in range(0, len(notes), 8):
        lines.append('%s: %s' % (ch, ' '.join(notes[i:i + 8])))
    lines.append('')
open(os.path.join(here, '..', 'sound', 'death.mml'), 'w').write('\n'.join(lines))
for k, (ch, bs) in enumerate(zip('ABC', VOICES)): print(ch, voice(bs, VOL[k])[1], 'rows')
