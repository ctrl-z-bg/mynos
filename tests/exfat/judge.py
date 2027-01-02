#!/usr/bin/env python3
"""judge.py write LOG DISK   after the test's operations (tests/ext2/ops.ml, on
                          exfatfs): fsck.exfat finds nothing to say, and a
                          reader of its own (below) finds on the disk what
                          MyNOS's model of it had
judge.py cut LOG DISK     the same of a disk that was cut off while it was
                          written, and then used again: only what was written
                          since must all be there, and clusters may be lost,
                          never of two files nor free while somebody's
judge.py list DISK        what is on a disk, a line each: as the model's lines
Lines "exfat: ... ok" or "FAIL"."""
import hashlib, os, re, struct, subprocess, sys
os.environ["PATH"] += ":/usr/sbin:/sbin"

class Disk:
    """exFAT read as the specification says it, and no more forgiving"""
    def __init__(s, path):
        s.f = open(path, "rb"); b = s.f.read(512); s.at = 0
        if b[3:11] != b"EXFAT   ":                          # a partition
            s.at = struct.unpack_from("<I", b, 446 + 8)[0] * 512; s.f.seek(s.at); b = s.f.read(512)
        assert b[3:11] == b"EXFAT   ", "no exFAT volume"
        s.fat, _, s.heap, s.n, s.root = struct.unpack_from("<5I", b, 80)
        s.flags, = struct.unpack_from("<H", b, 106); s.sec = 1 << b[108]; s.clu = s.sec << b[109]
        s.used = {}; s.up = None
        d = s.chain(s.root, "/")
        for o in range(0, len(d), 32):
            if d[o] == 0: break
            if d[o] in (0x81, 0x82):
                c, l = struct.unpack_from("<IQ", d, o + 20); data = s.data(c, l, False, "%x" % d[o])
                if d[o] == 0x81: s.map = data
                else: s.up = s.capitals(data)
        s.rootdata = d
    def read(s, at, n): s.f.seek(s.at + at); return s.f.read(n)
    def cluster(s, c, who):
        assert 2 <= c <= s.n + 1, "%s: cluster %d" % (who, c)
        assert c not in s.used, "%s: cluster %d is %s's too" % (who, c, s.used.get(c))
        s.used[c] = who; return s.read(s.heap * s.sec + (c - 2) * s.clu, s.clu)
    def next(s, c): return struct.unpack("<I", s.read(s.fat * s.sec + 4 * c, 4))[0]
    def chain(s, c, who):
        out = []
        while c != 0xFFFFFFFF: out.append(s.cluster(c, who)); c = s.next(c)
        return b"".join(out)
    def data(s, c, l, whole, who):
        if l == 0: assert c == 0, who + ": a cluster for nothing"; return b""
        k = (l + s.clu - 1) // s.clu
        if whole: d = b"".join(s.cluster(c + i, who) for i in range(k))
        else: d = s.chain(c, who); assert len(d) == k * s.clu, "%s: %d bytes of clusters for %d" % (who, len(d), l)
        return d[:l]
    def capitals(s, d):
        t = list(range(65536)); u = struct.unpack("<%dH" % (len(d) // 2), d); i = at = 0
        while i < len(u):
            if u[i] == 0xFFFF and i + 1 < len(u): at += u[i + 1]; i += 2
            else: t[at] = u[i]; at += 1; i += 1
        return t
    def sum(s, d, skip=()):
        v = 0
        for i, x in enumerate(d):
            if i not in skip: v = (((v & 1) << 15) | (v >> 1)) + x & 0xFFFF
        return v
    def walk(s, d, path, out):
        names = set(); o = 0
        while o < len(d) and d[o]:
            if d[o] != 0x85: assert d[o] < 0x80 or d[o] in (0x81, 0x82, 0x83), "%s: an entry %x" % (path, d[o]); o += 32; continue
            n = d[o + 1] + 1; e = d[o:o + 32 * n]
            assert s.sum(e, (2, 3)) == struct.unpack_from("<H", e, 2)[0], path + ": a checksum"
            attr, = struct.unpack_from("<H", e, 4); fl, ln = e[33], e[35]; h, = struct.unpack_from("<H", e, 36)
            valid, c, l = struct.unpack_from("<Q4xIQ", e, 40)
            assert e[32] == 0xC0 and n == 2 + (ln + 14) // 15 and all(e[32 * k] == 0xC1 for k in range(2, n)), path + ": a set"
            raw = b"".join(e[32 * k + 2:32 * k + 32] for k in range(2, n))[:2 * ln]
            cap = struct.pack("<%dH" % ln, *(s.up[x] for x in struct.unpack("<%dH" % ln, raw)))
            name = path + raw.decode("utf-16-le")
            assert s.sum(cap) == h, name + ": its name's hash"
            assert cap not in names, name + ": twice"; names.add(cap)
            assert fl & 1 and valid <= l, name + ": its flags or its length"
            x = s.data(c, l, bool(fl & 2), name); o += 32 * n
            if attr & 16: assert valid == l and l % s.clu == 0; out[name] = ("D",); s.walk(x, name + "/", out)
            else: x = x[:valid] + bytes(l - valid); out[name] = ("F", l, hashlib.md5(x).hexdigest())
        return out
    def all(s, cut=False):
        out = s.walk(s.rootdata, "", {})
        marked = {i + 2 for i in range(s.n) if s.map[i >> 3] >> (i & 7) & 1}
        assert set(s.used) <= marked and (cut or marked == set(s.used)), "the bitmap: %d marked and nobody's, %d somebody's and free" % (len(marked - set(s.used)), len(set(s.used) - marked))
        assert cut or not s.flags & 2, "left dirty"
        if cut: print("exfat: cut off: %d clusters lost of %d" % (len(marked - set(s.used)), s.n))
        return out

def say(what, ok, more=""): print("exfat: %s %s" % (what, "ok" if ok else "FAIL " + more)); return ok

if sys.argv[1] == "list":
    for p, t in sorted(Disk(sys.argv[2]).all().items()): print("model:", t[0], p, *t[1:])
    sys.exit()
log, disk = sys.argv[2:4]; cut = sys.argv[1] == "cut"
model = {}
for line in open(log, "rb"):
    line = line.decode("utf-8", "replace").rstrip("\r\n")
    m = re.match(r"model: D (.*)$", line)
    if m: model[m[1]] = ("D",)
    m = re.match(r"model: F (.*) (\d+) ([0-9a-f]{32})$", line)
    if m: model[m[1]] = ("F", int(m[2]), m[3])
p = subprocess.run(["fsck.exfat", "-n", disk], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
text = p.stdout.decode("utf-8", "replace")
cut or say("written, fsck.exfat finds nothing wrong:", p.returncode == 0 and "clean" in text, "\n" + text[:1500])
try:
    there = Disk(disk).all(cut)
    if cut: there = {p[6:]: t for p, t in there.items() if p.startswith("again/")}
except AssertionError as e: say("written, the disk is as the specification says:", False, str(e)); sys.exit()
differ = [p for p in sorted(set(model) | set(there)) if model.get(p) != there.get(p)]
say(("cut off, " if cut else "written, ") + "%d things read back as they should be:" % len(model), len(model) > 20 and not differ,
    "%d differ: %s" % (len(differ), "; ".join("%s: %s, not %s" % (p, there.get(p), model.get(p)) for p in differ[:4])))
