#!/usr/bin/env python3
"""mktree.py DIR BLOCK_SIZE: a folder for mke2fs -d, with what an ext2 reader
can get wrong; DIR.list says what MyNOS must find in it, a line for each file
(tests/ext2/walk.ml prints the same): F path size md5, D path, L path (a
symbolic link). Files over 1 MB: the md5 of 4 KB at each of 64 places."""
import hashlib, os, random, shutil, sys

top, bs = sys.argv[1], int(sys.argv[2])
rnd = random.Random(bs)
shutil.rmtree(top, ignore_errors=True)
os.makedirs(top)

def write(path, size, islands=None):
    path = os.path.join(top, path)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        if islands is None:
            f.write(rnd.randbytes(size))
        else:                                   # holes but for these places
            for at in islands:
                f.seek(at)
                f.write(rnd.randbytes(min(5000, size - at)))
            f.truncate(size)

n = bs // 4                                     # numbers in a block
write("empty", 0)
write("one", 1)
write("hello.txt", 30)
for k in (1, 12, 13, 12 + n, 13 + n):           # where the direct, the single, the double begin
    for d in (-1, 0, 1):
        size = k * bs + d                       # (the large ones: their ends only)
        write("edges/%d%+d" % (k, d), size, [size - 5000] if k > 13 else None)
double, triple = (12 + n) * bs, (12 + n + n * n) * bs
write("holes/start", 300000, [200000])
write("holes/all", 50000, [])
write("holes/some", double + 40 * bs, [0, 13 * bs + 7, double - 100, double + 20 * bs])
write("holes/double", double + (n + 5) * bs, [double + n * bs - 2000])
if triple < 1 << 30:
    write("holes/triple", triple + (n + 3) * bs + 17, [100, triple - 3000, triple + n * bs - 100])
write("big.bin", 700000)
for i in range(700):
    write("many/file %d of a large directory" % i, i % 90)
write("names/" + "x" * 255, 10)
write("names/perch\u00e9 \u00e8 cos\u00ec.txt", 20)
write("names/.hidden", 5)
write("/".join(["deep"] * 24).lstrip("/") + "/end", 100)
os.makedirs(os.path.join(top, "nothing in here"))
os.symlink("hello.txt", os.path.join(top, "link"))
os.symlink("/a/target/longer/than/the/sixty/bytes/that/fit/in/the/inode/itself/so/in/a/block", os.path.join(top, "long link"))

def digest(path, size):
    h = hashlib.md5()
    with open(path, "rb") as f:
        if size <= 1 << 20:
            h.update(f.read())
        else:
            for i in range(64):
                f.seek((size - 4096) // 63 * i if i < 63 else size - 4096)
                h.update(f.read(4096))
    return h.hexdigest()

with open(top + ".list", "w") as out:
    lines = ["D lost+found"]
    for d, dirs, files in os.walk(top):
        for x in dirs + files:
            path = os.path.join(d, x)
            rel = os.path.relpath(path, top)
            if os.path.islink(path): lines.append("L %s -> %s" % (rel, os.readlink(path)))
            elif os.path.isdir(path): lines.append("D " + rel)
            else:
                size = os.path.getsize(path)
                lines.append("F %s %d %s" % (rel, size, digest(path, size)))
    out.write("\n".join(sorted(lines, key=lambda s: s.encode())) + "\n")
