#!/usr/bin/env python3
"""names.py ext2|fat DISK: a disk made here with files whose names are then
changed, in its folders' bytes, to what no program may see (mynos-jdu2): empty
or cut by C at a NUL they are the folder itself, and a walk never ends; "..",
or with a /, they lead elsewhere. Said: what must still be there, as ops.ml's
"read" says it."""
import hashlib, os, subprocess, sys, tempfile
kind, disk = sys.argv[1:3]
def run(*a): subprocess.run(a, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
os.environ["PATH"] += ":/usr/sbin:/sbin"
with tempfile.TemporaryDirectory() as top:
    os.makedirs(top + "/sub/deeper")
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
    b[1024 + 58:1024 + 60] = b"\1\0"            # (left clean: no check of ours before)
else:                                           # (an entry: 8 + 3 letters, its attributes)
    for n, new in (1, b"           "), (2, b"A/B        "), (3, b"A\0B        "), (4, b"..         "): put(b"F%d         " % n, new); del seen["sub/F%d" % n]
    # a long name that leads elsewhere: the file by its short one
    u = lambda s: s.encode("utf-16-le")
    put(u(" long") , u("/long")) if b.count(u(" long")) == 1 else put(u("a lon"), u("a/lon"))
    seen["sub/a long name.txt"] = "sub/ALONGN~1.TXT"
open(disk, "wb").write(b)
out = (["D lost+found"] if kind == "ext2" else []) + ["D sub", "D sub/deeper"] + ["F %s %d %s" % (new, len(f) + 4, hashlib.md5(("in " + f + "\n").encode()).hexdigest()) for f, new in seen.items()]
print("\n".join(sorted(out, key=lambda s: s.encode())))
