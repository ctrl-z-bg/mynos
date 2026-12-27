#!/bin/sh
# mynos-runtime/inflate.c against gzip itself, on the host (mynos-7wqy.44):
#   tests/gunzip/host.sh      (seconds; needs cc, gzip, python3)
# data of many kinds, at each level, read by pieces of many sizes; then the
# same files cut short and damaged: always refused, or the contents as they were
# (never a wrong one taken for good), and no access outside its memory (ASan).
set -eu
cd "$(dirname "$0")"
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
cc -Wall -Wextra -O2 -g -fsanitize=address,undefined -o "$w/gunzip" host.c ../../mynos-runtime/inflate.c
python3 - "$w" <<'PY'
import gzip, os, random, subprocess, sys, zlib
w = sys.argv[1]; g = w + "/gunzip"; r = random.Random(1); bad = n = 0
def run(data, piece, mem=False):
    open(w + "/f", "wb").write(data)
    p = subprocess.run([g, w + "/f", str(piece)], capture_output=True, env=dict(os.environ, **({"MEM": "1"} if mem else {})))
    if p.returncode not in (0, 1) or b"Sanitizer" in p.stderr or b"runtime error" in p.stderr: print(p.stderr.decode()[-1500:]); sys.exit("FAIL  gunzip: a crash")
    return p.stdout if p.returncode == 0 else None
def check(what, ok):
    global bad, n; n += 1
    if not ok: bad += 1; print("FAIL  gunzip: " + what)
text = open("../../doc/STATUS.md", "rb").read()
kinds = {"empty": b"", "one byte": b"x", "text": text, "zeros": bytes(3000000), "random": r.randbytes(300000),
         "long distances": (lambda a: a + a + r.randbytes(9) + a)(r.randbytes(32700)), "runs": b"".join(bytes([r.randrange(4)]) * r.randrange(400) for _ in range(3000)),
         "few symbols": bytes(r.choice(b"ab") for _ in range(100000))}
packed = {}
for k, d in kinds.items():
    for level in (0, 1, 6, 9): packed[k, level] = gzip.compress(d, level, mtime=0)
    for name, st in (("fixed", zlib.Z_FIXED), ("huffman", zlib.Z_HUFFMAN_ONLY), ("rle", zlib.Z_RLE)):
        c = zlib.compressobj(6, zlib.DEFLATED, 31, 9, st); packed[k, name] = c.compress(d) + c.flush()
for (k, level), z in packed.items():
    for piece in (65536, 1000 if len(kinds[k]) < 500000 else 100000) + ((1, 7) if len(kinds[k]) < 40000 else ()):
        check("%s, %s, by %d" % (k, level, piece), run(z, piece) == kinds[k])
    check("%s, %s, from memory" % (k, level), run(z, 65536, True) == kinds[k])
z = packed["text", 6]
check("two members", run(z + packed["runs", 9], 65536) == text + kinds["runs"])
check("a name and a comment", run(b"\x1f\x8b\x08\x1c" + bytes(6) + b"\x03\0abc" + b"name\0" + b"comment\0" + z[10:], 65536) == text)
check("something after the end", run(z + b"more", 65536) is None)
for i in list(range(0, 40)) + [r.randrange(len(z)) for _ in range(60)] + [len(z) - k for k in range(1, 12)]: check("cut at %d" % i, run(z[:i], 65536) is None)
for k in (("text", 6), ("text", "fixed"), ("runs", 9), ("random", 0), ("few symbols", 6)):
    for _ in range(80):
        b = bytearray(packed[k]); i = r.randrange(len(b)); b[i] ^= 1 << r.randrange(8); got = run(bytes(b), 65536)
        check("%s, a bit changed at %d" % (k, i), got is None or got == kinds[k[0]])
for _ in range(200): check("noise after a header", run(z[:10] + r.randbytes(400), 65536) is None)
print("gunzip: %d checks, %d failed" % (n, bad)); sys.exit(bad > 0)
PY
