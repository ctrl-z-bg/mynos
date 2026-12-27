#!/bin/sh
# tools/pkg-publish.sh's rules (mynos-g9m1), on a made-up packages'
# repository, gh stubbed (nothing reaches GitHub): on the host,
#   tests/pkgpublish/run.sh
# - a generation's index keeps its own entry of a package that does not
#   run on it: bar 0.2 names a primitive only tools/primitives-2.0.txt
#   has, so index-1.0.json keeps bar 0.1, and its archive stays; baz 1.0
#   (min_mynos 2.0.2) is not in index-1.0.json; foo 1.1 is in both;
# - with NATIVE (foo 1.1 for 2.0), of the release's assets only foo's
#   older ones go (foo 0.9's; foo 1.0's, the previous index's, stay);
#   other packages' never (other 0.1, foobar 1.0, not named by any index);
# - generation 2.1, the hierarchy without /disk (mynos-ewyy.10): only qux
#   1.0 (min_mynos 2.1) is in index-2.1.json, and it is in no other;
# - then a publication from a tree of 2.1 (foo 1.2, qux 1.0, both 2.1):
#   index-2.1.json gets them, index.json (1.0's pkg reads it) and
#   index-2.0.json stay as they were;
# - ONLY=foo: foo 1.3 alone, qux as published though built anew;
# - an archive that no index names any more stays; PRUNE=1 removes it
#   (mynos-5kxj);
# - DRY_RUN=1 changes neither the clone nor the release.
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
w=$root/tmp/pkgpublish-test
rm -rf "$w"; mkdir -p "$w/bin"
fails=0
check() { if eval "$2"; then echo "ok    pkgpublish: $1"; else echo "FAIL  pkgpublish: $1"; fails=$((fails + 1)); fi; }

# gh: "release view" answers from $w/assets, uploads and deletions logged
cat > "$w/bin/gh" <<'EOF'
#!/bin/sh
w=$(dirname "$0")/..
echo "gh $*" >> "$w/gh.log"
case "$1 $2" in
    "release view") case "$*" in *--json*) cat "$w/assets" ;; esac ;;
    "release upload") for a in "$@"; do case $a in *.tar.gz) basename "$a" >> "$w/assets" ;; esac; done ;;
    "release delete-asset") grep -vxF "$4" "$w/assets" > "$w/assets.new" || true; mv "$w/assets.new" "$w/assets" ;;
esac
EOF
chmod +x "$w/bin/gh"

python3 - "$w" "$root" <<'PY'
import hashlib, io, json, os, struct, subprocess, sys, tarfile
w, root = sys.argv[1:3]
p10 = set(open(os.path.join(root, "tools/primitives-1.0.txt")).read().split())
p20 = set(open(os.path.join(root, "tools/primitives-2.0.txt")).read().split())
only20 = sorted(p20 - p10)[0]
def byte(prims):   # a bytecode executable's sections: CODE (empty), PRIM
    prim = b"".join(x.encode() + b"\0" for x in prims)
    return prim + struct.pack(">4sI4sI", b"CODE", 0, b"PRIM", len(prim)) + struct.pack(">I", 2) + b"Caml1999X037"
def archive(d, name, version, prims, extra={}):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as t:
        b = byte(prims); i = tarfile.TarInfo("./%s.byte" % name); i.size = len(b); t.addfile(i, io.BytesIO(b))
    data = buf.getvalue(); h = hashlib.blake2b(data, digest_size=32).hexdigest()
    a = "packages/%s-%s-%s.tar" % (name, version, h[:12])
    os.makedirs(os.path.join(d, "packages"), exist_ok=True)
    open(os.path.join(d, a), "wb").write(data)
    e = {"name": name, "version": version, "description": name, "license": "MIT", "archive": a,
         "size": len(data), "blake2b-256": h, "mynos": "2.0.1", "category": "games", "depends": [], "programs": [name]}
    e.update(extra); return e
def native(name, version, gen, h):
    return {"name": name, "version": version, "kind": "native", "generation": gen, "min_mynos": gen, "depends": [],
            "programs": [name], "archives": {"aarch64": {"url": "https://github.com/test/repo/releases/download/native-2.0/%s-%s-aarch64-%s.tar.gz" % (name, version, h),
                                                      "size": 1, "blake2b-256": h * 5, "compression": "gzip"}}}
# the published repository: foo 1.0, bar 0.1; foo 1.0 native for 2.0
c = os.path.join(w, "clone"); os.makedirs(os.path.join(c, "docs"))
foo10 = archive(c, "foo", "1.0", ["caml_abs_float"]); bar01 = archive(c, "bar", "0.1", ["caml_abs_float"])
idx = {"format": 1, "packages": [foo10, bar01]}
json.dump(idx, open(os.path.join(c, "index.json"), "w"), indent=1)
for g, nat in (("1.0", []), ("2.0", [native("foo", "1.0", "2.0", "aaaaaaaaaaaa")])):
    json.dump({"format": 2, "generation": g, "categories": [], "packages": [foo10, bar01] + nat},
              open(os.path.join(c, "index-%s.json" % g), "w"), indent=1)
json.dump({"format": 2, "generation": "2.1", "categories": [], "packages": []},
          open(os.path.join(c, "index-2.1.json"), "w"), indent=1)
for f in ("foo", "bar"): open(os.path.join(c, "docs", f + ".md"), "w").write(f)
run = lambda *a: subprocess.run(["git", "-C", c] + list(a), check=True, capture_output=True)
run("init", "-q"); run("add", "-A"); run("-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "published")
run("remote", "add", "origin", "git@github.com:test/repo.git")
# what is published now: foo 1.1, bar 0.2 (2.0's primitives), baz 1.0 (min_mynos 2.0.2)
s = os.path.join(w, "src"); os.makedirs(os.path.join(s, "docs"))
idx = {"format": 1, "packages": [archive(s, "foo", "1.1", ["caml_abs_float"]),
                                 archive(s, "bar", "0.2", ["caml_abs_float", only20]),
                                 archive(s, "baz", "1.0", ["caml_abs_float"], {"min_mynos": "2.0.2"}),
                                 archive(s, "qux", "1.0", ["caml_abs_float"], {"min_mynos": "2.1"})]}
json.dump(idx, open(os.path.join(s, "index.json"), "w"), indent=1)
for f in ("foo", "bar", "baz", "qux"): open(os.path.join(s, "docs", f + ".md"), "w").write(f)
# NATIVE: foo 1.1 for 2.0
n = os.path.join(w, "native"); os.makedirs(os.path.join(n, "native"))
open(os.path.join(n, "native", "foo-1.1-aarch64-bbbbbbbbbbbb.tar.gz"), "wb").write(b"x")
e = native("foo", "1.1", "2.0", "bbbbbbbbbbbb"); e["archives"]["aarch64"]["url"] = "native/foo-1.1-aarch64-bbbbbbbbbbbb.tar.gz"
json.dump([e], open(os.path.join(n, "native.json"), "w"))
# the release: foo 1.0's (the previous index's), foo 0.9's (older), others'
open(os.path.join(w, "assets"), "w").write("foo-1.0-aarch64-aaaaaaaaaaaa.tar.gz\nfoo-0.9-aarch64-999999999999.tar.gz\n"
                                           "other-0.1-aarch64-cccccccccccc.tar.gz\nfoobar-1.0-aarch64-dddddddddddd.tar.gz\n")
PY
cp "$w/assets" "$w/assets.before"
head=$(git -C "$w/clone" rev-parse HEAD)

# a dry run first: nothing changes
PATH=$w/bin:$PATH PKG_GENERATION=2.0 DRY_RUN=1 DRY_DIR=$w/dry PKG_SRC=$w/src "$root/tools/pkg-publish.sh" "$w/clone" "$w/native" > "$w/dry.out" 2>&1
check "DRY_RUN: the clone untouched" '[ -z "$(git -C "$w/clone" status --short)" ] && [ "$(git -C "$w/clone" rev-parse HEAD)" = "$head" ]'
check "DRY_RUN: no upload, no deletion" '! grep -q "upload\|delete-asset" "$w/gh.log" && cmp -s "$w/assets" "$w/assets.before"'
check "DRY_RUN: the deletion it would make printed" 'grep -q "would run: gh release delete-asset native-2.0 foo-0.9-aarch64" "$w/dry.out"'
: > "$w/gh.log"

PATH=$w/bin:$PATH PKG_GENERATION=2.0 PKG_SRC=$w/src "$root/tools/pkg-publish.sh" "$w/clone" "$w/native" > "$w/run.out" 2>&1 ||
    { cat "$w/run.out"; echo "FAIL  pkgpublish: tools/pkg-publish.sh failed"; exit 1; }
v() { python3 -c 'import json, sys
print(" ".join(sorted("%s=%s%s" % (p["name"], p["version"], "n" if p.get("kind") == "native" else "") for p in json.load(open(sys.argv[1]))["packages"])))' "$w/clone/$1"; }
check "index.json: bar 0.2, baz 1.0, foo 1.1, qux 1.0 ($(v index.json))" '[ "$(v index.json)" = "bar=0.2 baz=1.0 foo=1.1 qux=1.0" ]'
check "index-1.0.json: bar 0.1 kept, no baz, foo 1.1 ($(v index-1.0.json))" '[ "$(v index-1.0.json)" = "bar=0.1 foo=1.1" ]'
check "index-2.0.json: bar 0.2, baz 1.0, foo 1.1 and its native ($(v index-2.0.json))" '[ "$(v index-2.0.json)" = "bar=0.2 baz=1.0 foo=1.1 foo=1.1n" ]'
check "index-2.1.json: qux 1.0 alone, the others of /disk's hierarchy ($(v index-2.1.json))" '[ "$(v index-2.1.json)" = "qux=1.0" ] && grep -q "foo 1.1 is of the hierarchy with /disk" "$w/run.out"'
check "bar 0.1's archive kept (index-1.0.json names it)" 'ls "$w/clone/packages" | grep -q "^bar-0.1-"'
check "the reason printed" 'grep -q "bar 0.2 needs primitives MyNOS 1.0 lacks" "$w/run.out" && grep -q "baz 1.0 is for MyNOS 2.0.2 or later" "$w/run.out"'
check "foo 1.1's native uploaded" 'grep -q "release upload native-2.0 .*foo-1.1-aarch64-bbbbbbbbbbbb.tar.gz" "$w/gh.log"'
check "foo 0.9's asset deleted, foo 1.0's kept" '! grep -qx "foo-0.9-aarch64-999999999999.tar.gz" "$w/assets" && grep -qx "foo-1.0-aarch64-aaaaaaaaaaaa.tar.gz" "$w/assets"'
check "other packages' assets untouched (other, foobar)" 'grep -qx "other-0.1-aarch64-cccccccccccc.tar.gz" "$w/assets" && grep -qx "foobar-1.0-aarch64-dddddddddddd.tar.gz" "$w/assets" && [ "$(grep -c delete-asset "$w/gh.log")" = 1 ]'
# a publication from a tree of 2.1: its own packages to index-2.1.json only
python3 - "$w" <<'PY'
import hashlib, io, json, os, struct, tarfile, sys
w = sys.argv[1]
s = os.path.join(w, "src21"); os.makedirs(os.path.join(s, "docs"), exist_ok=True); os.makedirs(os.path.join(s, "packages"), exist_ok=True)
def byte():
    prim = b"caml_abs_float\0"
    return prim + struct.pack(">4sI4sI", b"CODE", 0, b"PRIM", len(prim)) + struct.pack(">I", 2) + b"Caml1999X037"
def archive(name, version):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as t:
        b = byte(); i = tarfile.TarInfo("./%s.byte" % name); i.size = len(b); t.addfile(i, io.BytesIO(b + version.encode()))
    data = buf.getvalue(); h = hashlib.blake2b(data, digest_size=32).hexdigest()
    a = "packages/%s-%s-%s.tar" % (name, version, h[:12])
    open(os.path.join(s, a), "wb").write(data)
    return {"name": name, "version": version, "description": name, "license": "MIT", "archive": a, "size": len(data),
            "blake2b-256": h, "mynos": "2.1", "category": "games", "depends": [], "programs": [name], "min_mynos": "2.1"}
json.dump({"format": 1, "packages": [archive("foo", "1.2"), archive("qux", "1.0")]}, open(os.path.join(s, "index.json"), "w"), indent=1)
open(os.path.join(s, "docs", "foo.md"), "w").write("foo of 2.1")
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm first
cp "$w/clone/index.json" "$w/index.json.before"; cp "$w/clone/index-2.0.json" "$w/index-2.0.json.before"
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/run21.out" 2>&1 ||
    { cat "$w/run21.out"; echo "FAIL  pkgpublish: tools/pkg-publish.sh (2.1) failed"; exit 1; }
check "a tree of 2.1: index-2.1.json foo 1.2, qux 1.0 ($(v index-2.1.json))" '[ "$(v index-2.1.json)" = "foo=1.2 qux=1.0" ]'
check "a tree of 2.1: index.json and index-2.0.json as they were, the docs too" 'cmp -s "$w/clone/index.json" "$w/index.json.before" && cmp -s "$w/clone/index-2.0.json" "$w/index-2.0.json.before" && [ "$(cat "$w/clone/docs/foo.md")" = foo ]'
# foo 1.3 alone: qux, built anew (another hash), stays as published; foo
# 1.0's archive, which no index names since the first publication, stays
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm second
python3 - "$w" <<'PY'
import hashlib, json, os, sys
s = os.path.join(sys.argv[1], "src21"); i = json.load(open(os.path.join(s, "index.json")))
for p in i["packages"]:
    d = open(os.path.join(s, p["archive"]), "rb").read() + b"\0" * 512
    if p["name"] == "foo": p["version"] = "1.3"
    h = hashlib.blake2b(d, digest_size=32).hexdigest()
    p.update({"size": len(d), "blake2b-256": h, "archive": "packages/%s-%s-%s.tar" % (p["name"], p["version"], h[:12])})
    open(os.path.join(s, p["archive"]), "wb").write(d)
json.dump(i, open(os.path.join(s, "index.json"), "w"), indent=1)
PY
qux=$(grep -o "packages/qux-[^\"]*" "$w/clone/index-2.1.json")
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=foo "$root/tools/pkg-publish.sh" "$w/clone" > "$w/only.out" 2>&1 || cat "$w/only.out"
check "ONLY=foo: foo 1.3, qux as published ($(v index-2.1.json))" '[ "$(v index-2.1.json)" = "foo=1.3 qux=1.0" ] && grep -q "$qux" "$w/clone/index-2.1.json" && [ "$(ls "$w/clone/packages" | grep -c "^qux-")" = 1 ]'
check "an archive no index names stays, and is counted" 'ls "$w/clone/packages" | grep -q "^foo-1.0-" && grep -q " [1-9][0-9]* that no index names kept" "$w/only.out" && ! git -C "$w/clone" status --short | grep -q "^ *D"'
check "ONLY: a name that was not built is an error" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=nofoo "$root/tools/pkg-publish.sh" "$w/clone" > "$w/nofoo.out" 2>&1 && grep -q "not in .*nofoo" "$w/nofoo.out"'
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm third
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=foo PRUNE=1 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/prune.out" 2>&1 || cat "$w/prune.out"
check "PRUNE=1 removes it, not what an index names" '! ls "$w/clone/packages" | grep -q "^foo-1.0-" && ls "$w/clone/packages" | grep -q "^bar-0.1-"'
if [ "$fails" = 0 ]; then echo "pkgpublish: all checks passed"; else echo "pkgpublish: $fails checks FAILED"; exit 1; fi
