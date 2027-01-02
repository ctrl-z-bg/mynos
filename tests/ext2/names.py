#!/usr/bin/env python3
"""names.py ext2|fat|exfat DISK: a disk made here with files whose names are then
changed, in its folders' bytes, to what no program may see (mynos-jdu2): empty
or cut by C at a NUL they are the folder itself, and a walk never ends; "..",
or with a /, they lead elsewhere. And two folders that are, again, the one they
are in and the top one (mynos-9rep): seen, and not entered. Said: what must still be there, as ops.ml's
"read" says it."""
import hashlib, lzma, os, subprocess, sys, tempfile
kind, disk = sys.argv[1:3]
def run(*a): subprocess.run(a, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
os.environ["PATH"] += ":/usr/sbin:/sbin"
if kind == "exfat":                             # (the stick that Linux filled: a folder in a folder made this one, another the top)
    here = os.path.dirname(os.path.abspath(__file__)) + "/../exfat/"
    b = bytearray(lzma.open(here + "linux.img.xz").read()); v = 1 << 20
    u = lambda o, n=4: int.from_bytes(b[o:o + n], "little")
    heap, root, size = v + 512 * u(v + 88), u(v + 96), 512 << b[v + 109]
    def folders(c, rel):                        # (of their first cluster)
        for o in range(heap + (c - 2) * size, heap + (c - 1) * size, 32):
            if b[o] == 0x85 and b[o + 4] & 16 and u(o + 52):
                n = b[o + 1] + 1; p = rel + b"".join(b[o + 32 * k + 2:o + 32 * k + 32] for k in range(2, n))[:2 * b[o + 35]].decode("utf-16-le")
                yield p, o, u(o + 52); yield from folders(u(o + 52), p + "/")
    there = list(folders(root, "")); into = []
    deep = [x for x in there if "/" in x[0]]
    above = {p: o for p, o, c in there}
    def lead(path, o, stream):
        b[o + 33] = stream[1]; b[o + 40:o + 64] = stream[8:]; s = 0
        for i in range(32 * (b[o + 1] + 1)): s = s if i in (2, 3) else ((s & 1) << 15 | s >> 1) + b[o + i] & 65535
        b[o + 2:o + 4] = s.to_bytes(2, "little"); into.append(path)
    p, o, c = deep[0]; q = above[p.rsplit("/", 1)[0]]; lead(p, o, bytes(b[q + 32:q + 64]))
    p, o, c = next(x for x in there if x[0] not in p and not any(y[0].startswith(x[0] + "/") for y in there))
    lead(p, o, b"\xc0\1" + bytes(6) + size.to_bytes(8, "little") + bytes(4) + root.to_bytes(4, "little") + size.to_bytes(8, "little"))
    open(disk, "wb").write(b)
    out = [l.rstrip("\n").split(" ", 1)[1] for l in open(here + "linux.list", encoding="utf-8")]
    print("\n".join(sorted((l for l in out if not any(l[2:].startswith(p + "/") for p in into)), key=lambda s: s.encode()))); sys.exit()
with tempfile.TemporaryDirectory() as top:
    for d in "", "/G1", "/G2": os.makedirs(top + "/sub/deeper" + d)
    os.makedirs(top + "/sub/G3")
    files = ["sub/F%d" % i for i in range(1, 8)] + ["sub/deeper/last"] + (["sub/a long name.txt", "sub/another long name.txt"] if kind == "fat" else [])
    for f in files: open(top + "/" + f, "w").write("in " + f + "\n")
    if kind == "ext2": run("mke2fs", "-q", "-F", "-t", "ext2", "-b", "1024", "-d", top, disk, "8M")
    else:
        run("mkfs.fat", "-C", "-F", "16", "-s", "1", disk, "8192")
        run("mcopy", "-i", disk, "-s", top + "/sub", "::/")
b = bytearray(open(disk, "rb").read())
def put(old, new):
    assert b.count(old) == 1, (old, b.count(old))
    i = b.index(old); b[i:i + len(new)] = new
seen = {f: f for f in files}
if kind == "ext2":                              # (an entry: inode 4, length 2, the name's length, its type 1, the name)
    for n, new in (1, b"\2\1.."), (2, b"\2\1a/"), (3, b"\2\1\0x"), (4, b"\0\1F4"), (5, b"\1\1/5"): put(b"\2\1F%d" % n, new); del seen["sub/F%d" % n]
    sub = b.index(b"\3\2sub") - 6
    for n, to in (1, b[sub:sub + 4]), (2, b"\2\0\0\0"), (3, b[sub:sub + 4]): i = b.index(b"\2\2G%d" % n) - 6; b[i:i + 4] = to
    b[1024 + 58:1024 + 60] = b"\1\0"            # (left clean: no check of ours before)
else:                                           # (an entry: 8 + 3 letters, its attributes)
    for n, new in (1, b"           "), (2, b"A/B        "), (3, b"A\0B        "), (4, b"..         "): put(b"F%d         " % n, new); del seen["sub/F%d" % n]
    sub = b.index(b"SUB        \x10")
    for n, to in (1, b[sub + 26:sub + 28]), (2, b"\0\0"), (3, b[sub + 26:sub + 28]): i = b.index(b"G%d         \x10" % n); b[i + 26:i + 28] = to
    # a long name that leads elsewhere: the file by its short one
    u = lambda s: s.encode("utf-16-le")
    put(u(" long") , u("/long")) if b.count(u(" long")) == 1 else put(u("a lon"), u("a/lon"))
    seen["sub/a long name.txt"] = "sub/ALONGN~1.TXT"
open(disk, "wb").write(b)
out = (["D lost+found"] if kind == "ext2" else []) + ["D sub", "D sub/G3", "D sub/deeper", "D sub/deeper/G1", "D sub/deeper/G2"] + ["F %s %d %s" % (new, len(f) + 4, hashlib.md5(("in " + f + "\n").encode()).hexdigest()) for f, new in seen.items()]
print("\n".join(sorted(out, key=lambda s: s.encode())))
