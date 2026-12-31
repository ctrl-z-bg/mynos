#!/usr/bin/env python3
# hevcd-check: the pictures of a Raspberry Pi's HEVC decoder (services/vc/
# hevcd.c, `hevcd --test FILE`) against FFmpeg's, checksum by checksum:
#
#   hevcd-check.py refs DIR FILE.bit ...    FFmpeg's checksums, DIR/NAME.ref
#   hevcd-check.py compare DIR LOG          a log of the board's: for each
#                                           stream "== NAME", then hevcd's
#
# On the board: for each FILE: echo "== NAME"; hevcd --test FILE. A picture's
# checksum: FNV-1a (64 bits) over its I420 bytes, 10-bit samples without
# their two low bits. Exit 1 if any stream differs.
import os, re, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

C = r'''
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
int main(int c, char ** v) { int w = atoi(v[1]), h = atoi(v[2]), d = atoi(v[3]), k = 0; size_t i, n = (size_t)w * h + 2 * (size_t)((w + 1) / 2) * ((h + 1) / 2);
  uint8_t * b = malloc(n * 2); for (;;) { uint64_t f = 0xcbf29ce484222325ull; if (fread(b, d > 8 ? 2 : 1, n, stdin) != n) return 0;
  for (i = 0; i < n; i++) f = (f ^ (d > 8 ? (uint8_t)(((uint16_t *)b)[i] >> 2) : b[i])) * 0x100000001b3ull; printf("%d %dx%d %016llx\n", k++, w, h, (unsigned long long)f); } }
'''
name = lambda p: os.path.splitext(os.path.basename(p))[0]

def refs(out, files):
    os.makedirs(out, exist_ok=True)
    t = tempfile.mkdtemp(prefix="hevcd"); exe = os.path.join(t, "sum")
    open(exe + ".c", "w").write(C)
    subprocess.run(["cc", "-O2", "-o", exe, exe + ".c"], check=True)
    def one(p):
        i = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height,pix_fmt", "-of", "csv=p=0", p],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout.strip().split("\n")[0].split(",")
        if len(i) < 3 or i[2] not in ("yuv420p", "yuvj420p", "yuv420p10le"): return name(p) + ": left out (%s)" % ",".join(i)
        ten = i[2].endswith("10le")
        f = subprocess.Popen(["ffmpeg", "-v", "quiet", "-threads", "1", "-i", p, "-fps_mode", "passthrough", "-f", "rawvideo", "-pix_fmt",
                              "yuv420p10le" if ten else i[2], "-"], stdout=subprocess.PIPE)
        with open(os.path.join(out, name(p) + ".ref"), "w") as o:
            subprocess.run([exe, i[0], i[1], "10" if ten else "8"], stdin=f.stdout, stdout=o)
        f.wait()
    with ThreadPoolExecutor(6) as ex:
        for r in ex.map(one, files):
            if r: print(r)
    return 0

def compare(d, log):
    got, cur, bad = {}, None, 0
    for l in open(log, errors="replace"):
        l = l.strip()
        if l.startswith("== "): cur = l[3:]; got[cur] = ([], [])
        elif cur: got[cur][0 if re.match(r"\d+ \d+x\d+ [0-9a-f]{16}$", l) else 1].append(l)
    for n, (pics, words) in got.items():
        p = os.path.join(d, n + ".ref")
        ref = open(p).read().split("\n")[:-1] if os.path.exists(p) else None
        if ref is None: print("--  ", n, "no reference", "; ".join(words)); continue
        first = next((i for i, (a, b) in enumerate(zip(ref, pics)) if a != b), None)
        same = first is None and len(ref) == len(pics)
        bad += not same
        print("ok  " if same else "DIFF", n, "%d pictures of %d" % (len(pics), len(ref)), "" if first is None else "the first that differs: %d" % first, "; ".join(words))
    print("%d streams, %d differ" % (len(got), bad))
    return bad != 0

if len(sys.argv) < 4: sys.exit(__doc__ or "usage: see the file")
sys.exit(refs(sys.argv[2], sys.argv[3:]) if sys.argv[1] == "refs" else compare(sys.argv[2], sys.argv[3]))
