#!/usr/bin/env python3
"""ext2-disk.py: an ext2 disk for MyNOS, and mtools' commands on it
(doc/decisions/ext2-system-disk.md, step 4). mtools knows FAT only.

  tools/ext2-disk.py make IMG MB [FROM]    a new ext2 volume labelled MYNOS,
        with the folders of a MyNOS disk; FROM: a folder, or a FAT disk image,
        whose files it starts with (FROM is only read)
  tools/ext2-disk.py mcopy|mmd|mtype|mdir|mdel|mdeltree|fsck.fat ARGUMENTS
        as the program of that name, on an image that is ext2; on any other
        the program itself. -i IMG, IMG@@1M too
  tools/ext2-disk.py shims DIR             links with those names in DIR, to
        be put first in PATH: scripts written for FAT images work on both

Written with e2fsprogs' mke2fs and debugfs; nothing is mounted, no root."""
import os, re, shutil, struct, subprocess, sys, tempfile
NAMES = ("mcopy", "mmd", "mtype", "mdir", "mdel", "mdeltree", "fsck.fat")
FOLDERS = "etc etc/secrets home home/user var var/log var/trace var/cache local local/bin local/pkg".split()
me = os.path.realpath(__file__)
os.environ["PATH"] += ":/usr/sbin:/sbin"

def die(s): sys.stderr.write("ext2-disk.py: %s\n" % s); sys.exit(1)

def place(spec):                                    # IMG or IMG@@OFFSET
    img, _, at = spec.partition("@@")
    m = re.fullmatch(r"(\d*)([KMGS]?)", at, re.I)
    if not m: die("not an offset: " + at)
    return img, int(m[1] or 0) * {"": 1, "S": 512, "K": 1 << 10, "M": 1 << 20, "G": 1 << 30}[m[2].upper()]

def is_ext2(spec):
    img, at = place(spec)
    try:
        with open(img, "rb") as f: f.seek(at + 1024 + 56); return f.read(2) == b"\x53\xef"
    except OSError: return False

def real(name, args):                               # the program itself, not our link to it
    for d in os.environ["PATH"].split(":"):
        p = os.path.join(d or ".", name)
        if os.access(p, os.X_OK) and os.path.realpath(p) != me: os.execv(p, [name] + args)
    die("no %s here" % name)

class Disk:
    def __init__(self, spec):
        img, at = place(spec)
        self.name = img + ("?offset=%d" % at if at else "")
    def ask(self, *commands, write=False):
        """debugfs's answers; it says what went wrong on stderr, and always ends with 0"""
        with tempfile.NamedTemporaryFile("w") as f:
            f.write("".join(c + "\n" for c in commands)); f.flush()
            p = subprocess.run(["debugfs"] + (["-w"] if write else []) + ["-f", f.name, self.name], stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        said = [l for l in p.stderr.decode("utf-8", "replace").splitlines() if l and not l.startswith("debugfs 1.")]
        return p.stdout, said
    def do(self, *commands):
        said = self.ask(*commands, write=True)[1]
        if said: die("; ".join(said))
    def kind(self, path):                           # "d", "f", or None
        out = self.ask("stat " + q(path))[0].decode("utf-8", "replace")
        m = re.search(r"Type: (\w+)", out)
        return None if not m else "d" if m[1] == "directory" else "f"
    def entries(self, path):                        # (name, kind, size)
        out = self.ask("ls -p " + q(path))[0].decode("utf-8", "surrogateescape")
        l = [x.split("/") for x in out.splitlines() if x.startswith("/")]
        return [(x[5], "d" if x[2].startswith("04") else "f", int(x[6] or 0)) for x in l if x[1] != "0" and x[5] not in (".", "..")]
    def read(self, path, to):
        said = self.ask("dump %s %s" % (q(path), q(to)))[1]
        if said: die("; ".join(said))

def q(s):
    if '"' in s or "\n" in s: die("a name debugfs cannot be given: " + s)
    return '"%s"' % s
def inside(a): return "/" + a[2:].strip("/")        # ::/a/b
def join(d, n): return d.rstrip("/") + "/" + n

def mine(path, mode=None):                          # of user 1000 (choice 4), as ext2fs makes them
    return ["sif %s uid 1000" % q(path), "sif %s gid 1000" % q(path)] + (["sif %s mode 0%o" % (q(path), mode)] if mode else [])

def put(disk, src, dst):                            # the commands that write SRC as DST
    if os.path.isdir(src):
        there = disk.kind(dst)
        c = [] if there == "d" else ["mkdir " + q(dst)] + mine(dst)
        for n in sorted(os.listdir(src)): c += put(disk, os.path.join(src, n), join(dst, n))
        return c
    if disk.kind(dst) == "d": die(dst + " is a folder")
    rm = ["rm " + q(dst)] if disk.kind(dst) else []
    return rm + ["write %s %s" % (q(os.path.abspath(src)), q(dst))] + mine(dst, 0o100755 if os.access(src, os.X_OK) else 0o100644)

def get(disk, src, dst):
    if disk.kind(src) == "d":
        os.makedirs(dst, exist_ok=True)
        for n, _, _ in disk.entries(src): get(disk, join(src, n), os.path.join(dst, n))
    else: disk.read(src, dst)

def options(args, known):                           # single letters; -i takes a value
    img, flags, rest = None, set(), []
    args = list(args)
    while args:
        a = args.pop(0)
        if a == "-i": img = args.pop(0)
        elif len(a) > 1 and a[0] == "-" and not rest:
            for c in a[1:]:
                if c not in known: die("the option -%s is not known here" % c)
                flags.add(c)
        else: rest.append(a)
    return img, flags, rest

def mtools(name, args):
    if name == "fsck.fat":
        img = next((a for a in reversed(args) if not a.startswith("-")), "")
        if not is_ext2(img): real(name, args)
        os.execvp("e2fsck", ["e2fsck", "-fn", Disk(img).name])
    if "-i" not in args or not is_ext2(args[args.index("-i") + 1]): real(name, args)
    img, flags, a = options(args, "snomQbpv/")
    disk = Disk(img)
    if name == "mmd":
        for d in map(inside, a):
            if disk.kind(d): die("%s is there" % d)
            disk.do("mkdir " + q(d), *mine(d))
    elif name == "mtype":
        for f in map(inside, a):
            if disk.kind(f) != "f": die("no file " + f)
            with tempfile.TemporaryDirectory() as t:
                disk.read(f, t + "/f"); sys.stdout.buffer.write(open(t + "/f", "rb").read())
    elif name == "mdir":
        for d in map(inside, a or ["::/"]):
            k = disk.kind(d)
            if not k: die("no " + d)
            l = disk.entries(d) if k == "d" else [x for x in disk.entries(os.path.dirname(d)) if x[0] == os.path.basename(d)]
            up = d if k == "d" else os.path.dirname(d)
            for n, k, size in l:
                if "b" in flags: print("::" + join(up, n) + ("/" if k == "d" else ""))
                else: print("%-9s %s  %s" % (n, "<DIR>" if k == "d" else "%9d" % size, n))
    elif name in ("mdel", "mdeltree"):
        def gone(p):
            if disk.kind(p) == "d":
                return [c for n, _, _ in disk.entries(p) for c in gone(join(p, n))] + ["rmdir " + q(p)]
            return ["rm " + q(p)]
        for p in map(inside, a):
            k = disk.kind(p)
            if not k or (k == "d" and name == "mdel"): die("no file " + p)
            disk.do(*gone(p))
    elif name == "mcopy":
        if a[-1].startswith("::"):                  # to the disk
            dst, src = inside(a[-1]), a[:-1]
            folder = disk.kind(dst) == "d"
            if a[-1].endswith("/") and not folder: die("no folder " + dst)
            for s in src:
                if not os.path.exists(s): die("no file " + s)
                if os.path.isdir(s) and "s" not in flags: die(s + " is a folder (-s)")
                disk.do(*put(disk, s, join(dst, os.path.basename(s.rstrip("/"))) if folder else dst))
        else:                                       # from it
            src = [a[0]] if len(a) == 1 else a[:-1]; dst = "." if len(a) == 1 else a[-1]
            for s in map(inside, src):
                k = disk.kind(s)
                if not k: die("no file " + s)
                if dst == "-":
                    with tempfile.TemporaryDirectory() as t:
                        disk.read(s, t + "/f"); sys.stdout.buffer.write(open(t + "/f", "rb").read())
                else: get(disk, s, os.path.join(dst, os.path.basename(s)) if os.path.isdir(dst) else dst)

def make(img, mb, source=None):
    if os.path.exists(img): die("%s is there: not written over" % img)
    with tempfile.TemporaryDirectory(dir=os.path.dirname(os.path.abspath(img))) as t:
        r = t + "/r"; os.mkdir(r)
        if source and os.path.isdir(source): shutil.copytree(source, r, dirs_exist_ok=True, symlinks=True)
        elif source:                                # (a FAT image: mtools', bytes and times as they are)
            subprocess.run(["mcopy", "-s", "-n", "-m", "-i", source, "::/*", r + "/"], check=True, stdin=subprocess.DEVNULL)
        for d in FOLDERS: os.makedirs(os.path.join(r, d), exist_ok=True)
        part = t + "/img"
        p = subprocess.run(["mke2fs", "-q", "-F", "-t", "ext2", "-b", "4096", "-m", "0", "-L", "MYNOS", "-E", "root_owner=1000:1000", "-d", r,
                            part, "%dk" % (mb * 1024)], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if p.returncode: die("mke2fs: " + p.stdout.decode("utf-8", "replace"))
        owners = [c for top, ds, fs in os.walk(r) for n in ds + fs for c in mine("/" + os.path.relpath(os.path.join(top, n), r))]
        Disk(part).do(*owners)
        os.rename(part, img)

if __name__ == "__main__":
    name, args = os.path.basename(sys.argv[0]), sys.argv[1:]
    if name not in NAMES:
        if not args: die(__doc__)
        name, args = args[0], args[1:]
    if name in NAMES: mtools(name, args)
    elif name == "make" and len(args) in (2, 3): make(args[0], int(args[1]), *args[2:])
    elif name == "shims" and len(args) == 1:
        os.makedirs(args[0], exist_ok=True)
        for n in NAMES: os.symlink(me, os.path.join(args[0], n))
    else: die(__doc__)
