#!/usr/bin/env python3
"""Reftests' screens compared (reftest.sh's): each test's (shots/NNNN.png,
an even number) against its reference's (the next), in Ariadne's page
box, within the test's fuzzy allowance (WPT's <meta name=fuzzy>: the
largest difference of a channel, the number of pixels that differ);
"==": the same rendering, "!=": another. A screen of one colour tells
nothing (a page that did not load): BLANK.

  compare.py LIST SHOTS WPT_ROOT > results.jsonl
  compare.py --summary results.jsonl"""
import collections, json, os, re, sys
from PIL import Image, ImageChops

BOX = (125, 197, 1000, 735)     # the page's box on MyNOS's 1024 x 768 screen

def rng(v):
    a, _, b = v.partition("-")
    return (int(a or 0), int(b or a or 0))

def fuzzy(path, ref):
    """the test's allowance: (max difference range, total pixels range)"""
    try:
        text = open(path, encoding="utf-8", errors="replace").read(20000)
    except OSError:
        return ((0, 0), (0, 0))
    for m in re.finditer(r"<meta\b[^>]*name\s*=\s*[\"']?fuzzy[^>]*>", text, re.I):
        c = re.search(r"content\s*=\s*[\"']([^\"']*)", m.group(0), re.I)
        if not c:
            continue
        v = c.group(1)
        if ":" in v:
            url, v = v.split(":", 1)
            if url.strip() and not ref.endswith(url.strip().split("/")[-1]):
                continue
        parts = [p.strip() for p in v.split(";") if p.strip()]
        md, tp = (0, 0), (0, 0)
        for k, p in enumerate(parts):
            if "=" in p:
                name, val = p.split("=", 1)
                if name.strip() == "maxDifference": md = rng(val.strip())
                else: tp = rng(val.strip())
            elif k == 0: md = rng(p)
            else: tp = rng(p)
        return (md, tp)
    return ((0, 0), (0, 0))

def summary(results):
    rows = [json.loads(l) for l in open(results)]
    c = collections.Counter(r["status"] for r in rows)
    print("reftests: %d of %d pass (%.1f%%), %d fail, %d blank, %d missing" % (
        c["PASS"], len(rows), 100.0 * c["PASS"] / max(1, len(rows)), c["FAIL"], c["BLANK"], c["MISSING"]))
    by = collections.defaultdict(collections.Counter)
    for r in rows: by["/".join(r["test"].split("/")[:-1])][r["status"]] += 1
    print()
    for d in sorted(by):
        n = sum(by[d].values())
        print("%-60s %4d/%-4d" % (d, by[d]["PASS"], n))
    print()
    for r in rows:
        if r["status"] != "PASS":
            print("%-6s %s (%s, %d pixels differ, by %d at most)" % (r["status"], r["test"], r["kind"], r.get("pixels", 0), r.get("max", 0)))

if sys.argv[1] == "--summary":
    summary(sys.argv[2]); sys.exit(0)

LIST, SHOTS, ROOT = sys.argv[1], sys.argv[2], sys.argv[3]
lines = [l.rstrip("\n").split("\t") for l in open(LIST) if l.strip() and not l.startswith("#")]
for i, (test, ref, kind) in enumerate(lines):
    a = os.path.join(SHOTS, "%04d.png" % (2 * i)); b = os.path.join(SHOTS, "%04d.png" % (2 * i + 1))
    r: dict = {"test": test, "ref": ref, "kind": kind}
    if not (os.path.exists(a) and os.path.exists(b)) or not os.path.exists(os.path.join(ROOT, ref.lstrip("/"))):
        r["status"] = "MISSING"; print(json.dumps(r)); continue
    ia = Image.open(a).convert("RGB").crop(BOX); ib = Image.open(b).convert("RGB").crop(BOX)
    diff = ImageChops.difference(ia, ib)
    mx = max(int(hi) for _, hi in diff.getextrema())  # type: ignore[union-attr]
    # (pixels that differ: each pixel's largest channel difference, not 0)
    r_, g_, b_ = diff.split()
    most = ImageChops.lighter(ImageChops.lighter(r_, g_), b_)
    pixels = most.width * most.height - most.histogram()[0]
    (md0, md1), (tp0, tp1) = fuzzy(os.path.join(ROOT, test.lstrip("/")), ref)
    same = pixels == 0 or (md0 <= mx <= md1 and tp0 <= pixels <= tp1)
    blank = len(ia.getcolors(2) or []) == 1
    r.update(pixels=pixels, max=mx)
    r["status"] = "BLANK" if blank and kind == "==" else ("PASS" if same == (kind == "==") else "FAIL")
    print(json.dumps(r))
