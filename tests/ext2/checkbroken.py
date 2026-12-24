#!/usr/bin/env python3
"""checkbroken.py IMAGE FROM N: ext2fs's own check (checkimg) on N copies of
an image, each broken at random (numbers FROM, FROM + 1...) and said not left
clean. It must either refuse, and change nothing; or repair, and then e2fsck
finds nothing wrong of what the check looks at. "ext2: ... ok" or "FAIL"."""
import collections, concurrent.futures, os, random, re, struct, subprocess, sys, tempfile
E2FSCK = next(p for p in ("/usr/sbin/e2fsck", "/sbin/e2fsck") if os.path.exists(p))
CHECK = os.path.join(os.path.dirname(os.path.abspath(__file__)), "checkimg")
image, first, count = open(sys.argv[1], "rb").read(), int(sys.argv[2]), int(sys.argv[3])
u32 = lambda at: struct.unpack_from("<I", image, at)[0]
size = 1024 << u32(1024 + 24)
table, inodes, isize = (u32(1024 + 20) + 1) * size, u32(1024 + 40), struct.unpack_from("<H", image, 1024 + 88)[0] or 128
groups = -(-(u32(1024 + 4) - u32(1024 + 20)) // u32(1024 + 32))
places = []                             # (what, from, how many bytes)
for g in range(groups):
    b, i, t = struct.unpack_from("<III", image, table + 32 * g)
    places += [("blocks' map", b * size, size), ("inodes' map", i * size, inodes // 8), ("counts", table + 32 * g + 12, 6)]
    used = [n for n in range(inodes) if image[t * size + n * isize] or image[t * size + n * isize + 1]]
    for n in used:
        at = t * size + n * isize
        places.append(("inode", at, 128))
        mode = struct.unpack_from("<H", image, at)[0]
        if mode >> 12 == 4: places.append(("directory", u32(at + 40) * size, size))
        elif mode >> 12 == 8 and u32(at + 88): places.append(("numbers", u32(at + 88) * size, 64))
kinds = sorted({p[0] for p in places})

# what e2fsck says and the check does not look at: dates, names twice in a
# folder, an index, the fields of other systems
OTHERS = r"(?i)duplicate entry|HTREE|dtime|fragment|i_faddr|i_dir_acl|i_file_acl_hi|symlink .* is invalid|special .* has|immutable|encrypted|reserved inode|bad blocks|resize inode|journal|orphan|in the future|entry '.*' in .* has (?:a )?(?:non-unique|an? invalid char)|i_size_high|unused inode|imagic|compression|not NULL terminated|Inode 7, i_size|LARGE_FILE"

def one(n):
    r = random.Random(n)
    b, what = bytearray(image), []
    b[1024 + 58:1024 + 60] = b"\0\0"
    for _ in range(r.choice((1, 1, 2, 4))):
        kind = r.choice(kinds)
        _, at, len_ = r.choice([p for p in places if p[0] == kind])
        if kind == "directory": at += r.randrange(0, 64) & ~3 if r.random() < 0.7 else r.randrange(len_) & ~3; at += r.randrange(8)
        else: at += r.randrange(len_)
        how = r.randrange(3)
        b[at] = b[at] ^ (1 << r.randrange(8)) if how == 0 else r.randrange(256) if how == 1 else 0
        what.append("%s@%d" % (kind, at))
    with tempfile.NamedTemporaryFile() as f:
        f.write(b); f.flush()
        try: p = subprocess.run([CHECK, f.name], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        except subprocess.TimeoutExpired: return n, "FAIL", "%s: no end" % what
        said = p.stdout.decode("utf-8", "replace").replace(f.name, "it").strip()
        after = open(f.name, "rb").read()
        if said.startswith("it: left: ") and p.returncode == 0:
            return (n, "left", said) if after == bytes(b) else (n, "FAIL", "%s: %s, and changed" % (what, said))
        if not said.startswith("it: repaired:") or p.returncode: return n, "FAIL", "%s: %s" % (what, said)
        e = subprocess.run([E2FSCK, "-fn", f.name], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        text = e.stdout.decode("utf-8", "replace")
        if e.returncode == 0: return n, "repaired", said
        return n, ("other" if re.search(OTHERS, text) else "FAIL"), "%s: %s\n%s" % (what, said, text[:700])

results = list(concurrent.futures.ThreadPoolExecutor(max(2, min(8, os.cpu_count() or 2))).map(one, range(first, first + count)))
of = collections.Counter(r[1] for r in results)
bad = [r for r in results if r[1] == "FAIL"]
if os.environ.get("ALL"):
    for r in bad[:int(os.environ["ALL"])]: print(r[0], r[2])
    for r in [r for r in results if r[1] == "other"][:4]: print("OTHER", r[0], r[2][:500])
    print(collections.Counter(re.sub(r"\d+|0x\w+|\".*\"", "N", r[2]) for r in results if r[1] == "left").most_common(40))
print("ext2: check: %d disks broken at random: %d refused and not touched, %d repaired, %d with what it does not look at: %s" %
      (count, of["left"], of["repaired"], of["other"], "ok" if not bad else "FAIL %d; the %d-th: %s" % (len(bad), bad[0][0], bad[0][2][:900])))
