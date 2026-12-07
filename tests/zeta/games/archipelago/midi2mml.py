#!/usr/bin/env python3
# midi2mml.py (Starvein's, archipelago's copy): a MIDI song (src/music/*.mid, see CREDITS.md) to an
# SCC song of Zeta (A: to E: MML, waves @0..@4 as starvein.zt declares).
#   python3 midi2mml.py IN.mid OUT.mml [--once] [--quarters N] [--transpose K]
# The parts: the MIDI's channels, the doubled ones (the same notes on two
# channels, a chorus) taken once; the lead (the part that plays most),
# a second part, the bass (the lowest) on a, b, c; the drums (channel 10)
# on d (kick and snare) and e (the hats), which share the noise wave as
# the SCC's fourth and fifth channels share one. Each part one voice (a
# chord's top note, the bass's lowest), on a grid of 1/32 notes; the song
# padded to whole bars, all five channels as long; bars repeated in a
# row written once, as MML's [ … ]n.
import os, struct, sys

def read_midi(path):
    d = open(path, 'rb').read()
    if d[:4] != b'MThd': raise SystemExit('%s: not a MIDI file' % path)
    _, ntr, ppq = struct.unpack('>HHH', d[8:14])
    pos = 8 + struct.unpack('>I', d[4:8])[0]
    notes, tempos, programs = [], [], {}
    for _ in range(ntr):
        ln = struct.unpack('>I', d[pos + 4:pos + 8])[0]
        p, end = pos + 8, pos + 8 + ln
        pos = end
        t, run, on = 0, None, {}
        def var():
            nonlocal p
            v = 0
            while True:
                b = d[p]; p += 1
                v = (v << 7) | (b & 0x7F)
                if b < 0x80: return v
        while p < end:
            t += var()
            b = d[p]
            if b == 0xFF:
                typ = d[p + 1]; p += 2; l = var()
                if typ == 0x51: tempos.append((t, int.from_bytes(d[p:p + 3], 'big')))
                p += l; continue
            if b in (0xF0, 0xF7):
                p += 1; l = var(); p += l; continue
            if b & 0x80: run = b; p += 1
            st, ch = run & 0xF0, run & 0x0F
            if st in (0xC0, 0xD0):
                a = d[p]; p += 1
                if st == 0xC0: programs.setdefault(ch, a)
                continue
            a, v = d[p], d[p + 1]; p += 2
            if st == 0x90 and v > 0:
                on.setdefault((ch, a), []).append((t, v))
            elif st == 0x80 or (st == 0x90 and v == 0):
                if on.get((ch, a)):
                    s, vel = on[(ch, a)].pop(0)
                    if t > s: notes.append((s, t, ch, a, vel))
    return ppq, sorted(notes), tempos, programs

NAMES = ['C', 'C#', 'D', 'D#', 'E', 'F', 'F#', 'G', 'G#', 'A', 'A#', 'B']

def mml_note(midi):
    p = midi - 12                      # Zeta's MML: O4 A (57) is the MIDI's 69
    while p < 12: p += 12
    while p > 107: p -= 12
    return 'O%d%s' % (p // 12, NAMES[p % 12])

def lengths(ticks):
    """ticks (a multiple of 3, 24 a quarter) as MML lengths, longest first"""
    out = []
    for n, t in ((1, 96), (2, 48), (4, 24), (8, 12), (16, 6), (32, 3)):
        while ticks >= t:
            out.append(n); ticks -= t
    return out

def voice(events, total):
    """events: (start, end, text) on the grid, one at a time -> MML, a
    bar (96 ticks) at a time; bars repeated in a row (1, 2, 4 or 8 of
    them, with no note held into or out of the group) as [ … ]n"""
    nbars = total // 96
    bars = [[] for _ in range(nbars)]               # pieces (s, e, text, tied on)
    for s, e, txt in events:
        while s < e and s < total:
            b = s // 96
            cut = min(e, (b + 1) * 96)
            bars[b].append((s - b * 96, cut - b * 96, txt, cut < e))
            s = cut
    def bar_text(b):
        out, t = [], 0
        for s, e, txt, tied in bars[b]:
            if s > t: out.append(''.join('R%d' % n for n in lengths(s - t)))
            out.append('&'.join('%s%d' % (txt, n) for n in lengths(e - s)) + ('&' if tied else ''))
            t = e
        if t < 96: out.append(''.join('R%d' % n for n in lengths(96 - t)))
        return ' '.join(out)
    texts = [bar_text(b) for b in range(nbars)]
    tied_in = [b > 0 and bool(bars[b - 1]) and bars[b - 1][-1][3] for b in range(nbars)]
    tied_out = [bool(bars[b]) and bars[b][-1][3] for b in range(nbars)]
    out, i = [], 0
    while i < nbars:
        done = False
        for k in (8, 4, 2, 1):
            if i + 2 * k > nbars or tied_in[i] or tied_out[i + k - 1]: continue
            m = 1
            while i + (m + 1) * k <= nbars and texts[i + m * k:i + (m + 1) * k] == texts[i:i + k]: m += 1
            if m >= 2:
                # (the octave back to 4 at the body's end: the MML compiler
                # loops a body that ends in the octave it began in)
                out.append('O4[' + ' '.join(texts[i:i + k]) + ' O4]%d' % m)
                i += m * k; done = True; break
        if not done:
            out.append(texts[i]); i += 1
    return ' '.join(out)

def mono(notes, grid, low=False):
    """a part's notes -> one voice on the grid: at each start the top
    note (the bottom for the bass), cut by the next"""
    by_start = {}
    for s, e, _, p, _ in notes:
        s, e = round(s / grid), max(round(e / grid), round(s / grid) + 1)
        k = by_start.get(s)
        if k is None or (p < k[1] if low else p > k[1]): by_start[s] = (e, p)
    starts = sorted(by_start)
    out = []
    for i, s in enumerate(starts):
        e, p = by_start[s]
        if i + 1 < len(starts): e = min(e, starts[i + 1])
        out.append((s * 3, e * 3, mml_note(p)))
    return out

def main():
    args = sys.argv[1:]
    src, dst = args[0], args[1]
    once = '--once' in args
    quarters = int(args[args.index('--quarters') + 1]) if '--quarters' in args else None
    ppq, notes, tempos, _ = read_midi(src)
    grid = ppq / 8                                     # a 1/32 note
    if quarters: notes = [n for n in notes if n[0] < quarters * ppq]
    tempo = round(60e6 / tempos[0][1]) if tempos else 120
    tempo = max(32, min(255, tempo))
    chans = {}
    for n in notes: chans.setdefault(n[2], []).append(n)
    drums = chans.pop(9, [])
    # the doubled channels once
    sig = {c: {(round(n[0] / grid), n[3]) for n in l} for c, l in chans.items()}
    parts = []
    for c in sorted(chans, key=lambda c: -len(chans[c])):
        if any(len(sig[c] & sig[k]) >= 0.8 * min(len(sig[c]), len(sig[k])) for k in parts): continue
        parts.append(c)
    mean = {c: sum(n[3] for n in chans[c]) / len(chans[c]) for c in parts}
    bass = min(parts, key=lambda c: mean[c]) if parts and min(mean.values()) < 50 else None
    rest = [c for c in parts if c != bass and len(chans[c]) >= 8]
    lead = max(rest, key=lambda c: (len(chans[c]), mean[c])) if rest else None
    second = [c for c in rest if c != lead]
    end_t = max(n[1] for n in notes) if notes else ppq
    total = -(-round(end_t / grid) * 3 // 96) * 96      # whole bars of 96 ticks
    if quarters: total = quarters * 24
    def part(c, low=False):
        return voice([e for e in mono(chans[c], grid, low) if e[0] < total], total) if c is not None else 'R1' * (total // 96)
    a = part(lead)
    b = part(second[0]) if second else 'R1' * (total // 96)
    c = part(bass, low=True)
    kick = [n for n in drums if n[3] in (35, 36, 38, 40, 37, 39)]
    hats = [n for n in drums if n[3] in (42, 44, 46, 49, 51, 57)]
    def drum(l, pitch_of):
        ev, last = [], -1
        for s, _, _, p, _ in sorted(l):
            g = round(s / grid) * 3
            if g <= last or g >= total: continue
            ev.append((g, g + 3, pitch_of(p)))
            last = g
        return voice(ev, total)
    d = drum(kick, lambda p: 'O2C' if p in (35, 36) else 'O5C') if kick else 'R1' * (total // 96)
    e = drum(hats, lambda p: 'O7C') if hats else 'R1' * (total // 96)
    name = os.path.basename(src)
    with open(dst, 'w') as f:
        f.write('; %s, converted by midi2mml.py (see CREDITS.md): a lead, b a second part, c bass, d and e drums\n' % name)
        if once: f.write('loop: no\n')
        f.write('A: T%d @0 V13 %s\n' % (tempo, a))
        f.write('B: @3 V10 %s\n' % b)
        f.write('C: @1 V12 %s\n' % c)
        f.write('D: @4 V12 %s\n' % d)
        f.write('E: @4 V8 %s\n' % e)

main()
