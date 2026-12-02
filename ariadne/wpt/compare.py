#!/usr/bin/env python3
"""Reftests' screens compared (reftest.sh's): each test's (shots/NNNN.png)
against its reference as a mainstream engine renders it (GOLD, gold.py's:
never Ariadne against itself), in Ariadne's page box, within the test's
fuzzy allowance (WPT's <meta name=fuzzy>: the largest difference of a
channel, the number of pixels that differ) and two engines' own (their
glyphs' antialiasing: ENGINES); "==": the same rendering, "!=": another.
A screen of one colour tells nothing (a page that did not load): BLANK.

  compare.py LIST SHOTS WPT_ROOT GOLD > results.jsonl
  compare.py --summary results.jsonl"""
import collections, json, os, re, sys
from PIL import Image, ImageChops

import hashlib

BOX = (125, 197, 1000, 735)     # the page's box on MyNOS's 1024 x 768 screen
# two engines' rendering of the same glyphs differs at their edges: a
# pixel differs if a channel does by more than ENGINE_DIFF, and up to
# ENGINE_SHARE of them may (beyond the test's own fuzzy allowance)
ENGINE_DIFF, ENGINE_SHARE = 96, 0.002

def gold_name(ref):
    return hashlib.sha1(ref.encode()).hexdigest()[:16] + ".png"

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

LIST, SHOTS, ROOT, GOLD = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
lines = [l.rstrip("\n").split("\t") for l in open(LIST) if l.strip() and not l.startswith("#")]
for i, (test, ref, kind) in enumerate(lines):
    a = os.path.join(SHOTS, "%04d.png" % i); b = os.path.join(GOLD, gold_name(ref))
    r: dict = {"test": test, "ref": ref, "kind": kind}
    if not (os.path.exists(a) and os.path.exists(b)) or not os.path.exists(os.path.join(ROOT, ref.lstrip("/"))):
        r["status"] = "MISSING"; print(json.dumps(r)); continue
    ia = Image.open(a).convert("RGB").crop(BOX); ib = Image.open(b).convert("RGB").crop((1, 1, 1 + BOX[2] - BOX[0], 1 + BOX[3] - BOX[1]))
    diff = ImageChops.difference(ia, ib)
    mx = max(int(hi) for _, hi in diff.getextrema())  # type: ignore[union-attr]
    # (pixels that differ: each pixel's largest channel difference, not 0)
    r_, g_, b_ = diff.split()
    most = ImageChops.lighter(ImageChops.lighter(r_, g_), b_)
    pixels = most.width * most.height - most.histogram()[0]
    clear = most.width * most.height - sum(most.histogram()[:ENGINE_DIFF + 1])
    (md0, md1), (tp0, tp1) = fuzzy(os.path.join(ROOT, test.lstrip("/")), ref)
    same = pixels == 0 or (md0 <= mx <= md1 and tp0 <= pixels <= tp1) \
        or clear <= max(tp1, int(ENGINE_SHARE * most.width * most.height))
    blank = len(ia.getcolors(2) or []) == 1
    r.update(pixels=pixels, max=mx)
    r["status"] = "BLANK" if blank and kind == "==" else ("PASS" if same == (kind == "==") else "FAIL")
    print(json.dumps(r))
