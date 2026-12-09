#!/usr/bin/env python3
# tests/vt/compare.py VTDUMP [SEED [N]]: gui/vt.ml against pyte, another
# terminal emulator (VT100/VT220/xterm): byte streams fed to both, their
# screens and cursors compared. The streams: each capability of terminfo's
# xterm-256color (from tput), on a screen of text, then N random streams of
# text, controls and sequences (SEED). Prints each difference; exits 1 if
# any. pyte's own gaps are listed below and left out.
import random, subprocess, sys
import pyte

COLS, ROWS = 80, 24
vtdump = sys.argv[1]

def ours(data):
    out = subprocess.run([vtdump, str(COLS), str(ROWS)], input=data, capture_output=True).stdout
    lines = out.decode("utf-8", "replace").split("\n")
    return lines[:ROWS], tuple(int(x) for x in lines[ROWS].split()[1:3])

# pyte puts the cursor past the last column once a character is written
# there; xterm (and gui/vt.ml) keep it on the last column, the wrap pending:
# erasing, inserting and deleting then act there. pyte taught that rule
class XtermScreen(pyte.Screen):
    def _at_edge(self, f, keep, *a, **k):
        if self.cursor.x >= self.columns:
            self.cursor.x = self.columns - 1
            f(*a, **k)
            if keep: self.cursor.x = self.columns
        else:
            f(*a, **k)
    def erase_in_line(self, *a, **k): self._at_edge(super().erase_in_line, True, *a, **k)
    def erase_characters(self, *a, **k): self._at_edge(super().erase_characters, True, *a, **k)
    def insert_characters(self, *a, **k): self._at_edge(super().insert_characters, False, *a, **k)
    def delete_characters(self, *a, **k): self._at_edge(super().delete_characters, False, *a, **k)
    # pyte's bug: a line moved from an empty one (absent from its sparse
    # buffer) stays as it was; here it becomes empty
    def delete_lines(self, count=None):
        count = count or 1
        top, bottom = self.margins or pyte.screens.Margins(0, self.lines - 1)
        if top <= self.cursor.y <= bottom:
            self.dirty.update(range(self.cursor.y, self.lines))
            for y in range(self.cursor.y, bottom + 1):
                if y + count <= bottom and y + count in self.buffer:
                    self.buffer[y] = self.buffer.pop(y + count)
                else:
                    self.buffer.pop(y, None)
            self.carriage_return()
    def insert_lines(self, count=None):
        count = count or 1
        top, bottom = self.margins or pyte.screens.Margins(0, self.lines - 1)
        if top <= self.cursor.y <= bottom:
            self.dirty.update(range(self.cursor.y, self.lines))
            for y in range(bottom, self.cursor.y - 1, -1):
                if y - count >= self.cursor.y and y - count in self.buffer:
                    self.buffer[y] = self.buffer.pop(y - count)
                else:
                    self.buffer.pop(y, None)
            self.carriage_return()
    def erase_in_display(self, how=0, *a, **k):
        if how == 0: self._at_edge(super().erase_in_display, True, how, *a, **k)
        else: super().erase_in_display(how, *a, **k)

def theirs(data):
    screen = XtermScreen(COLS, ROWS)
    stream = pyte.ByteStream(screen)
    stream.feed(data)
    return [line for line in screen.display], (screen.cursor.y, screen.cursor.x)

def tput(*args):
    r = subprocess.run(["tput", "-T", "xterm-256color"] + [str(a) for a in args], capture_output=True)
    return r.stdout if r.returncode == 0 else None

# a screen full of text, the cursor in its middle: what a capability changes shows
FILL = b"".join(bytes("%02d" % r, "ascii") + bytes(65 + (r + c) % 26 for c in range(COLS - 2)) +
                (b"\r\n" if r < ROWS - 1 else b"") for r in range(ROWS))
MID = b"\x1b[12;40H"

def cases():
    caps = [("clear",), ("home",), ("cup", 5, 10), ("cuu", 3), ("cud", 3), ("cuf", 7), ("cub", 7),
            ("cuu1",), ("cud1",), ("cuf1",), ("cub1",), ("hpa", 20), ("vpa", 7), ("ed",), ("el",), ("el1",),
            ("ech", 5), ("dch", 4), ("dch1",), ("ich", 4), ("il", 3), ("il1",), ("dl", 3), ("dl1",),
            ("indn", 3), ("rin", 3), ("ind",), ("ri",), ("nel",), ("cr",), ("ht",), ("cbt",), ("hts",),
            ("tbc",), ("sc",), ("rc",), ("rep", ord("x"), 5), ("csr", 5, 15), ("smir",), ("rmir",),
            ("smam",), ("rmam",), ("smcup",), ("rmcup",), ("smacs",), ("rmacs",), ("bold",), ("rev",),
            ("smul",), ("sgr0",), ("setaf", 1), ("setab", 4), ("setaf", 200), ("op",), ("civis",),
            ("cnorm",), ("flash",), ("bel",), ("smkx",), ("rmkx",), ("is2",), ("rs2",)]
    for cap in caps:
        s = tput(*cap)
        if s is None:
            print("tput has no", cap); continue
        name = " ".join(map(str, cap))
        yield name, FILL + MID + s + b"<1>"
        yield name + " then text", FILL + MID + s + b"abc\r\ndef" + s + b"<2>"
    # the scrolling region, used
    yield "csr scrolling", FILL + tput("csr", 5, 10) + tput("cup", 10, 0) + b"one\ntwo\nthree" + \
        tput("cup", 5, 3) + tput("ri") + tput("ri") + b"top" + tput("il", 2) + b"in"
    yield "origin mode", FILL + tput("csr", 5, 10) + b"\x1b[?6h\x1b[1;1Hfirst\x1b[20;5Hclamped\x1b[?6l"
    yield "wrap", FILL + b"\x1b[3;75H" + b"0123456789abcdef" + b"\x1b[?7l\x1b[5;75H" + b"0123456789\x1b[?7h"
    yield "insert", FILL + b"\x1b[4;10H\x1b[4hINSERTED\x1b[4l over"
    yield "tabs", b"\x1b[3g\x1b[1;5H\x1bH\x1b[1;30H\x1bH\r\ta\tb\tc\x1b[2;1H\x1b[2Ix\x1b[Zy"
    yield "line drawing", b"\x1b(0lqqk\r\nx  x\r\nmqqj\x1b(Bok\x0e\x1b)0lqk\x0fend"
    yield "decaln", b"\x1b#8\x1b[3;3Hhere"
    yield "dsr", FILL + b"\x1b[5;7H\x1b[6nafter"
    yield "save restore", FILL + b"\x1b[4;4H\x1b7\x1b[10;10Hmoved\x1b8back\x1b[?1048h\x1b[1;1H\x1b[?1048lagain"
    yield "alternate", FILL + b"\x1b[?1049hALT\x1b[5;5Hthere\x1b[?1049lmain"
    yield "utf8", "caffè ünïcödé €½ ─│┌".encode()
    yield "cancel", b"ab\x1b[3\x18cd\x1b[2\x1aef\x1b]0;title\x07gh\x1b]2;t\x1b\\ij"
    yield "c0 in csi", FILL + b"\x1b[5;\r10Hx\x1b[2\bCy"
    yield "lnm", b"a\nb\x1b[20hc\nd\x1b[20l"
    yield "region clamped", FILL + b"\x1b[20;30r\x1b[24;1Hlast\n" + b"\x1b[r\x1b[1;1Hhome"
    yield "region empty", FILL + b"\x1b[12;40H\x1b[10;5rstay"

def random_stream(rng):
    parts = []
    seqs = [b"\x1b[%dA", b"\x1b[%dB", b"\x1b[%dC", b"\x1b[%dD", b"\x1b[%d;%dH", b"\x1b[%dJ", b"\x1b[%dK",
            b"\x1b[%dL", b"\x1b[%dM", b"\x1b[%dP", b"\x1b[%d@", b"\x1b[%dX", b"\x1b[%dG",
            b"\x1b[%dd", b"\x1bD", b"\x1bM",
            b"\x1b[%dm", b"\x1b[4h", b"\x1b[4l"]
    # (not here, where pyte is not a VT100: ESC 7 and 8 with nothing saved,
    # origin mode in a region, the wrap mode, a scrolling region's odd
    # parameters (xterm clamps the bottom; pyte ignores it); the cases above)
    for _ in range(rng.randint(5, 60)):
        k = rng.random()
        if k < 0.5:
            parts.append(bytes(rng.choice(b"abcdefghijklmnopqrstuvwxyz0123456789 ") for _ in range(rng.randint(1, 30))))
        elif k < 0.65:
            parts.append(rng.choice([b"\r", b"\n", b"\b", b"\t", b"\r\n"]))
        else:
            s = rng.choice(seqs)
            n = s.count(b"%d")
            # (J and K: their defined values; pyte fails on others)
            vals = [0, 1, 2] if s in (b"\x1b[%dJ", b"\x1b[%dK") else [0, 1, 2, 3, 5, 10, 24, 30, 80, 100]
            args = tuple(rng.choice(vals) for _ in range(n))
            parts.append(s % args if n else s)
    return b"".join(parts)

# what pyte does not do as a VT100 or xterm does: these cases are checked
# against what the terminal must show instead (EXPECT), not against pyte
PYTE_GAPS = {"cbt", "cbt then text", "rep 120 5", "rep 120 5 then text", "smcup", "smcup then text",
             "rmcup", "rmcup then text", "smacs then text", "is2", "is2 then text", "rs2",
             "rs2 then text", "origin mode", "wrap", "tabs", "line drawing", "save restore",
             "alternate", "region clamped", "region empty", "indn 3", "indn 3 then text", "rin 3", "rin 3 then text", "nel",
             "nel then text"}

# (row, what it starts with) and the cursor, by the VT100's and xterm's rules
EXPECT = {
    "cbt then text": [(11, "11LMNOPQRSTUVWXYZABCDEFGHIJKLMNOabc")],
    "rep 120 5": [(11, "11LMNOPQRSTUVWXYZABCDEFGHIJKLMNOPQRSTUVxxxxx<1>")],
    "smcup": [(0, " " * 80), (11, " " * 39 + "<1>")],
    "indn 3": [(0, "03DEF"), (11, "14OPQ"), (20, "23XYZ"), (21, " " * 80)],
    "rin 3": [(0, " " * 80), (2, " " * 80), (3, "00ABC"), (11, "08IJK")],
    "nel": [(12, "<1>NOP")],
    "region clamped": [(0, "home"), (18, "18STU"), (19, "20UVW"), (22, "last"), (23, " " * 80)],
    "region empty": [(11, "11LMNOPQRSTUVWXYZABCDEFGHIJKLMNOPQRSTUVstay")],
    "smacs then text": [(11, "11LMNOPQRSTUVWXYZABCDEFGHIJKLMNOPQRSTUV\u2592\u2409\u240c")],
    "is2": [(0, "00ABCDEF"), (11, "11LMNOPQRSTUVWXYZABCDEFGHIJKLMNOPQRSTUV<1>")],
    "origin mode": [(5, "first"), (10, "10" + "".join(chr(65 + (10 + c) % 26) for c in range(2)) + "clamped")],
    "wrap": [(2, "02" + "".join(chr(65 + (2 + c) % 26) for c in range(72)) + "012345"),
             (3, "6789abcdef"), (4, "04" + "".join(chr(65 + (4 + c) % 26) for c in range(72)) + "012349")],
    "tabs": [(0, "    a" + " " * 24 + "b" + " " * 49 + "c"), (1, " " * 29 + "y")],
    "line drawing": [(0, "\u250c\u2500\u2500\u2510"), (1, "\u2502  \u2502"),
                     (2, "\u2514\u2500\u2500\u2518ok\u250c\u2500\u2510end")],
    "save restore": [(3, "03Dbackagain"), (9, "09JKLMNOPmoved")],
    "alternate": [(23, "main")],
}

def expected(name, a):
    for r, start in EXPECT.get(name, []):
        if not a[r].startswith(start.encode().decode("unicode_escape") if "\\u" in start else start):
            return "row %d is %r, not %r..." % (r, a[r][:len(start) + 5], start)
    return None

def main():
    seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    n = int(sys.argv[3]) if len(sys.argv) > 3 else 300
    rng = random.Random(seed)
    tests = list(cases()) + [("random %d" % i, random_stream(rng)) for i in range(n)]
    bad = 0
    for name, data in tests:
        a, ca = ours(data)
        if name in PYTE_GAPS:
            why = expected(name, a)
            if why:
                bad += 1; print("WRONG:", name, why)
            continue
        try:
            b, cb = theirs(data)
        except Exception as e:
            print("pyte failed on", name, "(%s): checked by EXPECT only" % type(e).__name__)
            continue
        if a != b or ca != cb:
            bad += 1
            if bad <= 25:
                print("DIFFERS:", name, repr(data[-120:]))
                if ca != cb: print("   cursor ours %s pyte %s" % (ca, cb))
                for r in range(ROWS):
                    if a[r] != b[r]:
                        print("   row %d ours: %r" % (r, a[r]))
                        print("   row %d pyte: %r" % (r, b[r]))
                        break
    print("%d of %d differ" % (bad, len(tests)))
    sys.exit(1 if bad else 0)

main()
