#!/usr/bin/env python3
"""The release pkgsrc-2.1's x86-64 archives of some packages and of what
they need, for the suite's check of pkg and pkgin (mynos-bn2u.4): the
published index-2.1.json says each archive's URL, size and BLAKE2b-256, and
the packages each needs ("depends"); an archive already in CACHE with that
hash is not fetched again. The index is kept beside them (index-2.1.json):
when the published one does not answer, the kept one is used, and that is
said. CACHE/versions.txt: NAME=VERSION of each package fetched, for the
checks. Exit 1 if anything cannot be had (the suite then skips the
section, and says so).

Usage: tests/pkgin/fetch.py CACHE NAME...
INDEX_URL: the index (default the published one).
"""
import hashlib, json, os, ssl, sys, urllib.request
ARCH = os.environ.get("FETCH_ARCH", "x86_64")   # (the processor whose archives: x86_64 by default)

INDEX = os.environ.get("INDEX_URL",
    "https://raw.githubusercontent.com/ctrl-z-bg/mynos-packages/main/index-2.1.json")
cache, names = sys.argv[1], sys.argv[2:]
os.makedirs(cache, exist_ok=True)
# (the certificates: the tree's own bundle, which MyNOS uses too; the test
# container has none)
here = os.path.dirname(os.path.abspath(__file__))
bundle = os.path.join(here, "..", "..", "third_party", "ca-certificates", "cacert.pem")
context = ssl.create_default_context(cafile=bundle if os.path.exists(bundle) else None)

def get(url):
    with urllib.request.urlopen(url, timeout=120, context=context) as r:
        return r.read()

kept = os.path.join(cache, "index-2.1.json")
try:
    text = get(INDEX); index = json.loads(text)
    open(kept + ".part", "wb").write(text); os.replace(kept + ".part", kept)
except Exception as e:
    if not os.path.exists(kept): sys.exit("fetch.py: %s: %s" % (INDEX, e))
    import time
    print("fetch.py: the published index did not answer (%s): the one kept, of %s"
          % (e, time.strftime("%Y-%m-%d %H:%M", time.localtime(os.path.getmtime(kept)))))
    index = json.load(open(kept))
pkgsrc = {p["name"]: p for p in index["packages"] if p.get("kind") == "pkgsrc"}
want, have = list(names), []
while want:
    n = want.pop()
    if n in have: continue
    if n not in pkgsrc: sys.exit("fetch.py: %s: not one of pkgsrc's packages in the index" % n)
    have.append(n); want += pkgsrc[n].get("depends", [])
for n in sorted(have):
    a = pkgsrc[n]["archives"].get(ARCH)
    if not a: sys.exit("fetch.py: %s: no archive for %s" % (n, ARCH))
    f = os.path.join(cache, os.path.basename(a["url"]))
    ok = lambda b: len(b) == a["size"] and hashlib.blake2b(b, digest_size=32).hexdigest() == a["blake2b-256"]
    if os.path.exists(f) and ok(open(f, "rb").read()): continue
    try:
        b = get(a["url"])
    except Exception as e:
        sys.exit("fetch.py: %s: %s" % (a["url"], e))
    if not ok(b): sys.exit("fetch.py: %s: not the index's size and hash" % a["url"])
    open(f + ".part", "wb").write(b); os.replace(f + ".part", f)
# (only the packages asked for and theirs: an archive of an earlier run goes)
keep = {os.path.basename(pkgsrc[n]["archives"][ARCH]["url"]) for n in have}
for f in os.listdir(cache):
    if f.endswith(".tgz") and f not in keep: os.remove(os.path.join(cache, f))
open(os.path.join(cache, "versions.txt"), "w").write("".join("%s=%s\n" % (n, pkgsrc[n]["version"]) for n in sorted(have)))
print("fetch.py: %d archives in %s: %s" % (len(have), cache, " ".join(sorted(have))))
