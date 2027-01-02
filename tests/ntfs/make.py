#!/usr/bin/env python3
"""make.py KIND IMAGE: a disk with an NTFS volume, filled by ntfs-3g (so on a
Linux machine with it, FUSE and mkntfs, by hand: the disks made are kept,
KIND.img.xz), and on the standard output what ntfsfs has to find there, made
from what was written, not from what ntfs-3g reads back. KIND:
  plain   the whole disk, clusters of 4 KB: names, links, folders of many names,
          compressed files, holes, streams, what Windows keeps its own way
  small   an MBR's partition, clusters of 512 bytes, the table of files and a
          file in some hundreds of pieces (lists of attributes)
  large   a GPT's partition, clusters of 64 KB
  4k      sectors, clusters and records of 4 KB
  far     a file of 5 GB, most of it a hole (not kept: run.sh image)"""
import hashlib, os, random, struct, subprocess, sys, tempfile, uuid, zlib

kind, image = sys.argv[1:3]
MB = 1048576
size, at, options = {"plain": (48, 0, ["-c", "4096"]), "small": (14, 1, ["-c", "512"]),
                     "large": (64, 1, ["-c", "65536"]), "far": (6000, 0, ["-c", "4096"]), "4k": (40, 0, ["-s", "4096", "-c", "4096"])}[kind]
part = image + ".part"
with open(part, "wb") as f: f.truncate(size * MB)
subprocess.run(["mkntfs", "-F", "-q", "-L", "Viaggi", *options, part], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
top = tempfile.mkdtemp()                       # (in /tmp: Ubuntu lets FUSE mount there, in the home, and not in /var/tmp)
subprocess.run(["ntfs-3g", os.path.abspath(part), top, "-o", "compression,streams_interface=xattr"], check=True)
model, r = {}, random.Random(7)
real = lambda p: os.path.join(top, p)
def folder(p): os.mkdir(real(p)); model[p] = "D " + p
def says(p, b): model[p] = "F %s %d %s" % (p, len(b), hashlib.md5(b).hexdigest())
def put(p, b):
    with open(real(p), "wb") as f: f.write(b)
    says(p, b)
def lines(what, n): return b"".join(b"%s %d\n" % (what, i) for i in range(n // (len(what) + 2) + 1))[:n]
def compressed(p): os.setxattr(real(p), "system.ntfs_attrib", struct.pack("<I", 0x800 | (0x10 if os.path.isdir(real(p)) else 0)))
def reparse(p, tag, data, folder=False):
    os.mkdir(real(p)) if folder else open(real(p), "wb").close()
    os.setxattr(real(p), "system.ntfs_reparse_data", struct.pack("<IHH", tag, len(data), 0) + data)
def wide(target, extra):                       # a link's two names, as Windows has them
    u = target.encode("utf-16-le")
    return struct.pack("<HHHH", 0, len(u), len(u), len(u)) + extra + u + u

try:
    for p in ("a", "a/b", "a/b/c", "Été 日本"): folder(p)
    put("a/b/c/deep.txt", b"hello\n"); put("Été 日本/🐧 penguin.txt", b"ciao\n"); put("empty", b"")
    os.utime(real("empty"), (1000000000, 1000000000))
    for n in (1, 511, 512, 513, 700, 4095, 4096, 4097, 65536, 200001): put("long %d" % n, lines(b"len", n))
    if kind == "small":
        # full of small files, then every other one emptied: what comes after
        # goes in the holes, the table of files too
        folder("holes"); folder("more"); n = 0
        try:
            while True: put("holes/%d" % n, lines(b"%d" % n, 900)); n += 1
        except OSError: os.path.exists(real("holes/%d" % n)) and os.unlink(real("holes/%d" % n)); model.pop("holes/%d" % n, None)
        for i in range(0, n, 2): os.truncate(real("holes/%d" % i), 0); says("holes/%d" % i, b"")
        for i in range(900): put("more/a file with a name %d" % i, b"%d" % i)
        b, f = b"", os.open(real("pieces"), os.O_WRONLY | os.O_CREAT)
        try:
            while len(b) < 3000000: c = lines(b"pieces %d" % len(b), 8000); b += c[:os.write(f, c)]
        except OSError: pass
        os.ftruncate(f, len(b)); os.close(f); says("pieces", b)
        for i in range(1, 400, 2): os.unlink(real("holes/%d" % i)); del model["holes/%d" % i]      # (room for what comes)
    else:
        folder("many")
        for i in range(1200): put("many/a file with a longish name, number %d.txt" % i, b"%d\n" % i)
        for i in range(0, 1200, 3): os.unlink(real("many/a file with a longish name, number %d.txt" % i)); del model["many/a file with a longish name, number %d.txt" % i]
        # two that grow in turn: in pieces
        b = [b"", b""]
        with open(real("turn 1"), "wb", 0) as f, open(real("turn 2"), "wb", 0) as g:
            for i in range(40):
                for k, h in enumerate((f, g)): c = lines(b"%d %d" % (k, i), 9000 - 2000 * k); h.write(c); b[k] += c
        says("turn 1", b[0]); says("turn 2", b[1])
        # holes, and a length that the data does not reach
        b = bytearray(3000000); b[1000000:1000009] = b"an island"; b[2500000:2600000] = lines(b"island", 100000)
        with open(real("sparse"), "wb") as f:
            f.seek(1000000); f.write(b[1000000:1000009]); f.seek(2500000); f.write(b[2500000:2600000]); f.truncate(3000000)
        says("sparse", bytes(b))
    if kind == "far":
        end, mid = lines(b"the end", 1000), lines(b"the middle", 1000)
        with open(real("far"), "wb") as f: f.seek((5 * 2**30 + 1077) // 2); f.write(mid); f.seek(5 * 2**30 + 77); f.write(end)
        model["far"] = "B far %d %s" % (5 * 2**30 + 1077, hashlib.md5(end + mid).hexdigest())
    # names
    put("Case", b"capital\n"); put("case", b"small\n")
    os.link(real("long 700"), real("a/second name")); model["a/second name"] = model["long 700"].replace("long 700", "a/second name")
    put("LongNameForDos.text", b"dos\n"); os.setxattr(real("LongNameForDos.text"), "system.ntfs_dos_name", b"LONGNA~1.TEX")
    put("streams", b"the file\n"); os.setxattr(real("streams"), "user.other", lines(b"not the file", 5000))
    # links: ntfs-3g's own, then Windows'
    os.symlink("a/b/c/deep.txt", real("link")); model["link"] = "L link a/b/c/deep.txt"
    os.symlink("nowhere/è", real("a/broken link")); model["a/broken link"] = "L a/broken link nowhere/è"
    reparse("windows link", 0xA000000C, wide("a\\b", struct.pack("<I", 1)), True); model["windows link"] = "L windows link a/b"
    reparse("windows file link", 0xA000000C, wide("a\\b\\c\\deep.txt", struct.pack("<I", 1))); model["windows file link"] = "L windows file link a/b/c/deep.txt"
    reparse("junction", 0xA0000003, wide("\\??\\C:\\Users", b""), True); model["junction"] = "L junction C:/Users"
    reparse("wsl", 0xA000001D, struct.pack("<I", 2) + "a/b/c".encode()); model["wsl"] = "L wsl a/b/c"
    reparse("wof", 0x80000017, struct.pack("<IIII", 1, 2, 1, 0)); model["wof"] = "N wof"           # (its data cannot be had)
    if kind in ("plain",):                     # (NTFS compresses with clusters of up to 4 KB)
        folder("packed"); compressed("packed")
        rnd = r.randbytes(150000)
        for name, b in (("text", lines(b"packed", 400000)), ("zeros", bytes(200000)), ("random", rnd), ("short", b"short\n"),
                        ("mixed", lines(b"x", 70000) + rnd[:70000] + bytes(130000) + lines(b"y", 12345)), ("runs", b"a" * 99999 + b"ab" * 30000),
                        ("source", open(__file__, "rb").read() * 20)):
            put("packed/" + name, b)
        b = bytearray(lines(b"packed", 400000)); b[123456:123466] = b"0123456789"
        put("packed/changed", lines(b"packed", 400000))
        with open(real("packed/changed"), "r+b") as f: f.seek(123456); f.write(b"0123456789")
        says("packed/changed", bytes(b))
finally:
    subprocess.run(["fusermount", "-u", top], check=True); os.rmdir(top)
import time
for i in range(50):                            # (let go by ntfs-3g a moment later)
    if subprocess.run(["fuser", "-s", part], stderr=subprocess.DEVNULL).returncode: break
    time.sleep(0.1)

# (the files of a folder of more than 100 names are one line, as ops.ml says them)
for d in [p for p, l in model.items() if l[0] == "D"]:
    inside = [p for p in model if os.path.dirname(p) == d]
    if len(inside) > 100:
        lot = sorted(model.pop(p).encode() for p in inside if model[p][0] == "F")
        model[d + "/"] = "M %s %d %s" % (d, len(lot), hashlib.md5(b"\n".join(lot)).hexdigest())
print("\n".join(sorted("model: " + l for l in model.values())))
if kind == "far": os.rename(part, image); sys.exit()
volume = open(part, "rb").read(); os.unlink(part)
first, total = 2048, 2048 + len(volume) // 512 + 2048
with open(image, "wb") as f:
    if at:
        f.truncate(total * 512)
        entry = lambda t: struct.pack("<B3sB3sII", 0, b"\0\2\0", t, b"\xff\xff\xff", *((1, total - 1) if t == 0xEE else (first, len(volume) // 512)))
        f.seek(446); f.write(entry(0xEE if kind == "large" else 7)); f.seek(510); f.write(b"\x55\xaa")
        if kind == "large":
            e = uuid.UUID("ebd0a0a2-b9e5-4433-87c0-68b6b72699c7").bytes_le + uuid.UUID(int=5).bytes_le + struct.pack("<QQQ", first, first + len(volume) // 512 - 1, 0) + "Viaggi".encode("utf-16-le").ljust(72, b"\0")
            table = e.ljust(128 * 128, b"\0")
            head = lambda c: struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, c, 0, 1, total - 1, 34, total - 34, uuid.UUID(int=6).bytes_le, 2, 128, 128, zlib.crc32(table))
            f.seek(512); f.write(head(zlib.crc32(head(0)))); f.seek(1024); f.write(table)
        f.seek(first * 512)
    f.write(volume)
