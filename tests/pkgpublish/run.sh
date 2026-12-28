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
# - DRY_RUN=1 changes neither the clone nor the release;
# - pkgsrc's packages (PKGSRC, mynos-7wqy.47): to index-2.1.json and the
#   release pkgsrc-2.1, the archives it lacks uploaded, an older version's
#   asset deleted, others' kept, pkg_summary.gz merged with the published
#   one; again, nothing uploaded; an archive of the same name with other
#   contents refused, nothing uploaded; a publication without PKGSRC keeps
#   the pkgsrc entries; a native less in index-2.1.json gives way to
#   pkgsrc's, and a native lua54 for 2.1 does not take pkgsrc's place but
#   with NATIVE_OVER=lua54; the release's assets that cannot be listed, or its
#   pkg_summary.gz that cannot be downloaded: nothing uploaded, an error.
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
# (GH_FAIL=api or download: that call fails, as on a network's error)
case "${GH_FAIL:-}" in
    api) [ "$1" = api ] && exit 1 ;;
    download) [ "$1 $2" = "release download" ] && exit 1 ;;
esac
# pkgsrc's release (pkgsrc-*): its assets in $w/passets.d, "api" says
# their name, size and sha256, "download" copies one
case "$1 $2" in
    "release view") case "$*" in *--json*) cat "$w/assets" ;; esac ;;
    "release upload")
        for a in "$@"; do case $a in
            *.tar.gz) basename "$a" >> "$w/assets" ;;
            *.tgz|*pkg_summary.gz|*SOURCES.txt) mkdir -p "$w/passets.d"; cp "$a" "$w/passets.d/" ;;
        esac; done ;;
    "release delete-asset") grep -vxF "$4" "$w/assets" > "$w/assets.new" || true; mv "$w/assets.new" "$w/assets"
        rm -f "$w/passets.d/$4" ;;
    "release download") shift 2; d=. p=
        while [ $# -gt 0 ]; do case $1 in -p) p=$2; shift ;; -D) d=$2; shift ;; esac; shift; done
        [ -f "$w/passets.d/$p" ] || exit 1; mkdir -p "$d"; cp "$w/passets.d/$p" "$d/" ;;
    "api repos/test/repo/releases/tags/pkgsrc-2.1")
        for f in "$w"/passets.d/*; do [ -f "$f" ] || continue
            echo "$(basename "$f") $(stat -c %s "$f") sha256:$(sha256sum "$f" | cut -d' ' -f1)"; done ;;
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
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm first || true
cp "$w/clone/index.json" "$w/index.json.before"; cp "$w/clone/index-2.0.json" "$w/index-2.0.json.before"
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/run21.out" 2>&1 ||
    { cat "$w/run21.out"; echo "FAIL  pkgpublish: tools/pkg-publish.sh (2.1) failed"; exit 1; }
check "a tree of 2.1: index-2.1.json foo 1.2, qux 1.0 ($(v index-2.1.json))" '[ "$(v index-2.1.json)" = "foo=1.2 qux=1.0" ]'
check "a tree of 2.1: index.json and index-2.0.json as they were, the docs too" 'cmp -s "$w/clone/index.json" "$w/index.json.before" && cmp -s "$w/clone/index-2.0.json" "$w/index-2.0.json.before" && [ "$(cat "$w/clone/docs/foo.md")" = foo ]'
# foo 1.3 alone: qux, built anew (another hash), stays as published; foo
# 1.0's archive, which no index names since the first publication, stays
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm second || true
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
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm third || true
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=foo PRUNE=1 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/prune.out" 2>&1 || cat "$w/prune.out"
check "PRUNE=1 removes it, not what an index names" '! ls "$w/clone/packages" | grep -q "^foo-1.0-" && ls "$w/clone/packages" | grep -q "^bar-0.1-"'

# pkgsrc's packages: lua54 1.0 (x86-64 and i386), less 1.0; the release has
# lua54 0.9's archive (older), other's, and a pkg_summary.gz with other
# (index-2.1.json: a native less, which pkgsrc's less replaces)
python3 - "$w/clone/index-2.1.json" <<'PY'
import json, sys
f = sys.argv[1]; d = json.load(open(f))
d["packages"].append({"name": "less", "version": "9.0", "kind": "native", "generation": "2.1", "depends": [], "programs": ["less"],
                      "archives": {"x86_64": {"url": "https://github.com/test/repo/releases/download/native-2.1/less-9.0-x86_64-eeeeeeeeeeee.tar.gz",
                                              "size": 1, "blake2b-256": "e" * 64, "compression": "gzip"}}})
json.dump(d, open(f, "w"), indent=1)
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm fourth || true
python3 - "$w" <<'PY'
import gzip, io, os, sys, tarfile, time
w = sys.argv[1]
def pkg(d, name, version, arch, extra=b""):
    files = [("+CONTENTS", "@name %s-%s\n@cwd /usr/local\nshare/%s.txt\n" % (name, version, name)),
             ("+COMMENT", "%s, a test\n" % name), ("+DESC", "%s.\n" % name),
             ("+BUILD_INFO", "MACHINE_ARCH=%s\nOPSYS=MyNOS\nLICENSE=mit\nPKGPATH=test/%s\n" % (arch, name)),
             ("share/%s.txt" % name, "%s %s %s\n" % (name, version, arch))]
    os.makedirs(d, exist_ok=True)
    with tarfile.open(os.path.join(d, "%s-%s-%s.tgz" % (name, version, arch)), "w:gz") as t:
        for n, text in files:
            b = text.encode() + (extra if n.startswith("share/") else b"")
            i = tarfile.TarInfo(n); i.size = len(b); i.mtime = 1; t.addfile(i, io.BytesIO(b))
a = os.path.join(w, "pk")
pkg(a, "lua54", "1.0", "x86_64"); pkg(a, "lua54", "1.0", "i386"); pkg(a, "less", "1.0", "x86_64")
r = os.path.join(w, "passets.d"); os.makedirs(r, exist_ok=True)
open(os.path.join(r, "lua54-0.9.tgz"), "wb").write(b"old lua")
open(os.path.join(r, "other-0.1.tgz"), "wb").write(b"other")
open(os.path.join(r, "SOURCES.txt"), "w").write("== other-0.1 (test/other; licence: mit)\nother's sources\n\n== lua54-0.9 (test/lua54)\nold\n\n")
with gzip.open(os.path.join(r, "pkg_summary.gz"), "wt") as f:
    f.write("PKGNAME=other-0.1\nCOMMENT=other\nFILE_NAME=other-0.1.tgz\nFILE_SIZE=5\n\nPKGNAME=lua54-0.9\nCOMMENT=old\n\n")
PY
"$root/tools/pkg-build-pkgsrc.sh" "$w/psrc" "$w"/pk/*.tgz > /dev/null
# (no sources said for less: refused; then said)
printf '== lua54-1.0 (test/lua54; licence: mit)\nlua sources\n\n' > "$w/psrc/pkgsrc/SOURCES.txt"
check "PKGSRC: a package without its sources said refused" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc "$root/tools/pkg-publish.sh" "$w/clone" > "$w/psrc0.out" 2>&1 && grep -q "no sources said for less-1.0" "$w/psrc0.out"'
printf '== less-1.0 (test/less; licence: gnu-gpl-v3)\nless sources\n\n' >> "$w/psrc/pkgsrc/SOURCES.txt"
: > "$w/gh.log"
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc "$root/tools/pkg-publish.sh" "$w/clone" > "$w/psrc.out" 2>&1 ||
    { cat "$w/psrc.out"; echo "FAIL  pkgpublish: tools/pkg-publish.sh (PKGSRC) failed"; exit 1; }
pv() { python3 -c 'import json, sys
print(" ".join(sorted("%s=%s:%s" % (p["name"], p["version"], "+".join(sorted(p["archives"]))) for p in json.load(open(sys.argv[1]))["packages"] if p.get("kind") == "pkgsrc")))' "$w/clone/$1"; }
check "PKGSRC: index-2.1.json has less, lua54 (both processors) ($(pv index-2.1.json))" '[ "$(pv index-2.1.json)" = "less=1.0:x86_64 lua54=1.0:i386+x86_64" ] && [ "$(v index-2.1.json)" = "foo=1.3 less=1.0 lua54=1.0 qux=1.0" ]'
check "PKGSRC: the native less gave way to pkgsrc's, said" '! grep -q "less-9.0-x86_64" "$w/clone/index-2.1.json" && grep -q "pkgsrc.s less in place of the native one" "$w/psrc.out"'
check "PKGSRC: the archives' URLs are the release's" 'grep -q "\"https://github.com/test/repo/releases/download/pkgsrc-2.1/lua54-1.0" "$w/clone/index-2.1.json"'
check "PKGSRC: the archives uploaded, lua54 0.9's deleted, other's kept" '[ "$(ls "$w/passets.d" | grep -c "^l.*1\.0.*\.tgz$")" = 3 ] && [ ! -f "$w/passets.d/lua54-0.9.tgz" ] && [ -f "$w/passets.d/other-0.1.tgz" ]'
check "PKGSRC: pkg_summary.gz: other kept, lua54 1.0 and less (x86-64) in place of lua54 0.9" 'gzip -dc "$w/passets.d/pkg_summary.gz" | grep "^PKGNAME=" | sort | tr "\n" " " | grep -qx "PKGNAME=less-1.0 PKGNAME=lua54-1.0 PKGNAME=other-0.1 "'
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm fifth || true
: > "$w/gh.log"
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc "$root/tools/pkg-publish.sh" "$w/clone" > "$w/psrc2.out" 2>&1 || cat "$w/psrc2.out"
check "PKGSRC: SOURCES.txt: other kept, lua54 1.0 and less in place of lua54 0.9" 'grep "^== " "$w/passets.d/SOURCES.txt" | cut -d" " -f2 | sort | tr "\n" " " | grep -qx "less-1.0 lua54-1.0 other-0.1 "'
check "PKGSRC again: no archive uploaded" '! grep "release upload" "$w/gh.log" | grep -q "\.tgz"'
# less 1.0 built again, other contents, the same name: refused
python3 - "$w" <<'PY'
import io, os, sys, tarfile
w = sys.argv[1]; d = os.path.join(w, "pk2"); os.makedirs(d, exist_ok=True)
with tarfile.open(os.path.join(d, "less-1.0-x86_64.tgz"), "w:gz") as t:
    for n, text in [("+CONTENTS", "@name less-1.0\n@cwd /usr/local\nshare/less.txt\n"), ("+COMMENT", "less\n"),
                    ("+BUILD_INFO", "MACHINE_ARCH=x86_64\nOPSYS=MyNOS\n"), ("share/less.txt", "built again\n")]:
        b = text.encode(); i = tarfile.TarInfo(n); i.size = len(b); t.addfile(i, io.BytesIO(b))
PY
"$root/tools/pkg-build-pkgsrc.sh" "$w/psrc2" "$w"/pk2/*.tgz > /dev/null
printf '== less-1.0 (test/less)\nless sources\n\n' > "$w/psrc2/pkgsrc/SOURCES.txt"
: > "$w/gh.log"; cp "$w/clone/index-2.1.json" "$w/index-2.1.json.before"
check "PKGSRC: an archive of the same name with other contents refused" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc2 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/psrc3.out" 2>&1 && grep -q "asset less-1.0.tgz with other contents" "$w/psrc3.out" && ! grep -q "release upload" "$w/gh.log" && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/psrc4.out" 2>&1 || cat "$w/psrc4.out"
check "a publication without PKGSRC keeps the pkgsrc entries ($(pv index-2.1.json))" '[ "$(pv index-2.1.json)" = "less=1.0:x86_64 lua54=1.0:i386+x86_64" ]'
# gh failing: the assets not listed, pkg_summary.gz not downloaded
for f in api download; do
    : > "$w/gh.log"; cp "$w/clone/index-2.1.json" "$w/index-2.1.json.before"
    check "PKGSRC, gh's $f failing: an error, nothing uploaded, the index as it was" '! GH_FAIL=$f PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc "$root/tools/pkg-publish.sh" "$w/clone" > "$w/fail-$f.out" 2>&1 && grep -q "nothing published" "$w/fail-$f.out" && ! grep -q "release upload" "$w/gh.log" && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
done
# a native lua54 for 2.1: refused, pkgsrc's published there; with NATIVE_OVER
python3 - "$w" <<'PY'
import json, os, sys
w = sys.argv[1]; n = os.path.join(w, "native21"); os.makedirs(os.path.join(n, "native"), exist_ok=True)
open(os.path.join(n, "native", "lua54-5.0-x86_64-ffffffffffff.tar.gz"), "wb").write(b"y")
json.dump([{"name": "lua54", "version": "5.0", "kind": "native", "generation": "2.1", "min_mynos": "2.1", "depends": [], "programs": ["lua"],
            "archives": {"x86_64": {"url": "native/lua54-5.0-x86_64-ffffffffffff.tar.gz", "size": 1, "blake2b-256": "f" * 64, "compression": "gzip"}}}],
          open(os.path.join(n, "native.json"), "w"))
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm sixth || true
: > "$w/gh.log"
check "NATIVE over a pkgsrc package: refused before any upload" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" "$w/native21" > "$w/nover.out" 2>&1 && grep -q "lua54 published from pkgsrc there" "$w/nover.out" && ! grep -q "release upload" "$w/gh.log"'
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 NATIVE_OVER=lua54 "$root/tools/pkg-publish.sh" "$w/clone" "$w/native21" > "$w/over.out" 2>&1 || cat "$w/over.out"
check "NATIVE_OVER=lua54: the native lua54 in place of pkgsrc's ($(v index-2.1.json))" 'grep -q "the native lua54 in place of pkgsrc" "$w/over.out" && [ "$(pv index-2.1.json)" = "less=1.0:x86_64" ] && [ "$(v index-2.1.json)" = "foo=1.3 less=1.0 lua54=5.0n qux=1.0" ]'
# (the state before these checks, given back after them)
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm before-i21l || true
pre=$(git -C "$w/clone" rev-parse HEAD); rm -rf "$w/src21.pre"; cp -a "$w/src21" "$w/src21.pre"; cp "$w/assets" "$w/assets.pre"
# a package published: its native builds of the same version (mynos-i21l):
# index-2.1.json given a native foo 1.3 (as its bytecode) and a native qux
# 0.9 (older than its bytecode, from before); foo 1.4 published
python3 - "$w/clone/index-2.1.json" <<'PY'
import json, sys
f = sys.argv[1]; d = json.load(open(f))
for n, v in (("foo", "1.3"), ("qux", "0.9")):
    d["packages"].append({"name": n, "version": v, "kind": "native", "generation": "2.1", "min_mynos": "2.1", "depends": [], "programs": [n],
                          "archives": {"aarch64": {"url": "https://github.com/test/repo/releases/download/native-2.1/%s-%s-aarch64-%s.tar.gz" % (n, v, "1" * 12),
                                                   "size": 1, "blake2b-256": "1" * 64, "compression": "gzip"}}})
json.dump(d, open(f, "w"), indent=1)
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm seventh
python3 - "$w" <<'PY'
import hashlib, json, os, sys
w = sys.argv[1]; s = os.path.join(w, "src21"); i = json.load(open(os.path.join(s, "index.json")))
for p in i["packages"]:
    if p["name"] != "foo": continue
    d = open(os.path.join(s, p["archive"]), "rb").read() + b"\1" * 512
    p["version"] = "1.4"; h = hashlib.blake2b(d, digest_size=32).hexdigest()
    p.update({"size": len(d), "blake2b-256": h, "archive": "packages/foo-1.4-%s.tar" % h[:12]})
    open(os.path.join(s, p["archive"]), "wb").write(d)
json.dump(i, open(os.path.join(s, "index.json"), "w"), indent=1)
for v in ("1.4", "1.5"):   # NATIVE: foo 1.4, foo 1.5, for 2.1
    n = os.path.join(w, "nfoo" + v); os.makedirs(os.path.join(n, "native"), exist_ok=True)
    a = "foo-%s-aarch64-%s.tar.gz" % (v, v.replace(".", "") * 6)
    open(os.path.join(n, "native", a), "wb").write(v.encode())
    json.dump([{"name": "foo", "version": v, "kind": "native", "generation": "2.1", "min_mynos": "2.1", "depends": [], "programs": ["foo"],
                "archives": {"aarch64": {"url": "native/" + a, "size": 3, "blake2b-256": "2" * 64, "compression": "gzip"}}}],
              open(os.path.join(n, "native.json"), "w"))
PY
cp "$w/clone/index-2.1.json" "$w/index-2.1.json.before"; : > "$w/gh.log"
check "foo 1.4 published, its native 1.3: refused, nothing uploaded, the index as it was" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=foo "$root/tools/pkg-publish.sh" "$w/clone" > "$w/stale.out" 2>&1 && grep -q "index-2.1.json: foo 1.4, its native build 1.3 (aarch64)" "$w/stale.out" && grep -q "nothing published" "$w/stale.out" && ! grep -q "release upload" "$w/gh.log" && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
check "a native build ahead of its bytecode (foo 1.5, 1.4): refused" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=foo "$root/tools/pkg-publish.sh" "$w/clone" "$w/nfoo1.5" > "$w/ahead.out" 2>&1 && grep -q "index-2.1.json: foo 1.4, its native build 1.5" "$w/ahead.out" && ! grep -q "release upload" "$w/gh.log"'
git -C "$w/clone" checkout -q -- . && git -C "$w/clone" clean -qfd
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 ONLY=foo "$root/tools/pkg-publish.sh" "$w/clone" "$w/nfoo1.4" > "$w/same.out" 2>&1 || cat "$w/same.out"
check "foo 1.4 with its native 1.4: published ($(v index-2.1.json))" '[ "$(v index-2.1.json)" = "foo=1.4 foo=1.4n less=1.0 lua54=5.0n qux=0.9n qux=1.0" ] && grep -q "release upload native-2.1 .*foo-1.4-aarch64" "$w/gh.log"'
check "another package's older native (qux 0.9) said, not in the way" 'grep -q "not published now, of other versions: index-2.1.json: qux 1.0, its native build 0.9" "$w/same.out"'
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm eighth
check "qux as published, its native 0.9 from before: not in the way" 'PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/qux0.out" 2>&1 && grep -q "not published now, of other versions: index-2.1.json: qux 1.0, its native build 0.9" "$w/qux0.out"'
git -C "$w/clone" checkout -q -- . && git -C "$w/clone" clean -qfd
python3 - "$w" <<'PY'
import hashlib, json, os, sys
s = os.path.join(sys.argv[1], "src21"); i = json.load(open(os.path.join(s, "index.json")))
for p in i["packages"]:
    if p["name"] != "qux": continue
    d = open(os.path.join(s, p["archive"]), "rb").read() + b"\2" * 512
    p["version"] = "1.1"; h = hashlib.blake2b(d, digest_size=32).hexdigest()
    p.update({"size": len(d), "blake2b-256": h, "archive": "packages/qux-1.1-%s.tar" % h[:12]})
    open(os.path.join(s, p["archive"]), "wb").write(d)
json.dump(i, open(os.path.join(s, "index.json"), "w"), indent=1)
PY
check "qux 1.1 published, its native 0.9: refused" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/qux.out" 2>&1 && grep -q "index-2.1.json: qux 1.1, its native build 0.9" "$w/qux.out"'
git -C "$w/clone" checkout -q -- . && git -C "$w/clone" clean -qfd
# a clone changed by hand (tools/pkg-index-check.sh): foo's bytecode entry
# swapped for 1.5, its native left at 1.4: refused; qux's 0.9, from before, said
python3 - "$w/clone/index-2.1.json" <<'PY'
import json, sys
f = sys.argv[1]; d = json.load(open(f))
for p in d["packages"]:
    if p["name"] == "foo" and p.get("kind", "bytecode") == "bytecode": p["version"] = "1.5"
json.dump(d, open(f, "w"), indent=1)
PY
check "pkg-index-check.sh: a hand-made foo 1.5, its native 1.4: refused" '! "$root/tools/pkg-index-check.sh" "$w/clone" HEAD > "$w/hand.out" 2>&1 && grep -q "^  index-2.1.json: foo 1.5, its native build 1.4" "$w/hand.out" && ! grep -q "^  .*qux" "$w/hand.out"'
git -C "$w/clone" checkout -q -- .
check "pkg-index-check.sh: the clone as published: no error" '"$root/tools/pkg-index-check.sh" "$w/clone" HEAD > "$w/hand0.out" 2>&1 && grep -q "not published now.*qux 1.0, its native build 0.9" "$w/hand0.out"'
git -C "$w/clone" reset -q --hard "$pre"; git -C "$w/clone" clean -qfd
rm -rf "$w/src21"; mv "$w/src21.pre" "$w/src21"; mv "$w/assets.pre" "$w/assets"
# the categories (mynos-uu03): lua54 and less by their names; a package no
# one asked for (libq, test/libq), Libraries, the 2.1 index's last
# category; index.json's list as it was
python3 - "$w" <<'PY'
import io, os, sys, tarfile
w = sys.argv[1]; d = os.path.join(w, "pk3"); os.makedirs(d, exist_ok=True)
with tarfile.open(os.path.join(d, "libq-2.0-x86_64.tgz"), "w:gz") as t:
    for n, text in [("+CONTENTS", "@name libq-2.0\n@cwd /usr/local\nlib/libq.txt\n"), ("+COMMENT", "libq\n"),
                    ("+BUILD_INFO", "MACHINE_ARCH=x86_64\nOPSYS=MyNOS\nLICENSE=mit\nPKGPATH=devel/libq\n"), ("lib/libq.txt", "q\n")]:
        b = text.encode(); i = tarfile.TarInfo(n); i.size = len(b); i.mtime = 1; t.addfile(i, io.BytesIO(b))
PY
"$root/tools/pkg-build-pkgsrc.sh" "$w/psrc5" "$w"/pk3/*.tgz > /dev/null
printf '== libq-2.0 (devel/libq; licence: mit)\nlibq sources\n\n' > "$w/psrc5/pkgsrc/SOURCES.txt"
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm seventh || true
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc5 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/cat.out" 2>&1 || cat "$w/cat.out"
cats() { python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))
print(" ".join(c["name"] for c in d.get("categories", [])), "|", " ".join(sorted("%s=%s/%s" % (p["name"], p.get("category"), p.get("pkgsrc_category"))
      for p in d["packages"] if p.get("kind") == "pkgsrc")))' "$w/clone/$1"; }
check "categories: libq in libraries, less in system, devel pkgsrc's ($(cats index-2.1.json))" '[ "$(cats index-2.1.json | cut -d"|" -f2)" = " less=system/test libq=libraries/devel" ]'
check "categories: libraries the 2.1 index's last" '[ "$(cats index-2.1.json | cut -d"|" -f1 | tr " " "\n" | grep . | tail -1)" = libraries ]'
check "categories: index.json and index-2.0.json without libraries" '! cats index.json | cut -d"|" -f1 | grep -qw libraries && { [ ! -f "$w/clone/index-2.0.json" ] || ! cats index-2.0.json | cut -d"|" -f1 | grep -qw libraries; }'
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm eighth || true
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/cat2.out" 2>&1 || cat "$w/cat2.out"
check "categories: libraries kept by a publication without PKGSRC" '[ "$(cats index-2.1.json | cut -d"|" -f1 | tr " " "\n" | grep . | tail -1)" = libraries ]'
# PKGSRC_INDEX_ONLY: the index alone again, the release not touched; an
# archive not in it, or one of other contents: refused, the index as it was
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm ninth || true
python3 - "$w/clone/index-2.1.json" <<'PY'
import json, sys
f = sys.argv[1]; d = json.load(open(f))
for p in d["packages"]:
    if p["name"] == "libq": p["category"] = ""; p.pop("pkgsrc_category", None)
json.dump(d, open(f, "w"), indent=1)
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm tenth || true
: > "$w/gh.log"; ls -l "$w/passets.d" > "$w/assets.before"
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc5 PKGSRC_INDEX_ONLY=1 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/ionly.out" 2>&1 || cat "$w/ionly.out"
check "PKGSRC_INDEX_ONLY: the categories made again ($(cats index-2.1.json | cut -d"|" -f2))" '[ "$(cats index-2.1.json | cut -d"|" -f2)" = " less=system/test libq=libraries/devel" ]'
check "PKGSRC_INDEX_ONLY: nothing uploaded or deleted in the release" '! grep -q "release upload\|delete-asset\|release create" "$w/gh.log" && ls -l "$w/passets.d" | cmp -s - "$w/assets.before"'
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm eleventh || true
cp "$w/clone/index-2.1.json" "$w/index-2.1.json.before"
check "PKGSRC_INDEX_ONLY: an archive of other contents refused, the index as it was" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc2 PKGSRC_INDEX_ONLY=1 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/ionly2.out" 2>&1 && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
python3 - "$w" <<'PY'
import io, os, sys, tarfile
w = sys.argv[1]; d = os.path.join(w, "pk4"); os.makedirs(d, exist_ok=True)
with tarfile.open(os.path.join(d, "newq-1.0-x86_64.tgz"), "w:gz") as t:
    for n, text in [("+CONTENTS", "@name newq-1.0\n@cwd /usr/local\nlib/newq.txt\n"), ("+COMMENT", "newq\n"),
                    ("+BUILD_INFO", "MACHINE_ARCH=x86_64\nOPSYS=MyNOS\nPKGPATH=devel/newq\n"), ("lib/newq.txt", "n\n")]:
        b = text.encode(); i = tarfile.TarInfo(n); i.size = len(b); i.mtime = 1; t.addfile(i, io.BytesIO(b))
PY
"$root/tools/pkg-build-pkgsrc.sh" "$w/psrc6" "$w"/pk4/*.tgz > /dev/null
printf '== newq-1.0 (devel/newq)\nnewq sources\n\n' > "$w/psrc6/pkgsrc/SOURCES.txt"
: > "$w/gh.log"
check "PKGSRC_INDEX_ONLY: an archive not in the release refused, nothing uploaded" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21 PKGSRC=$w/psrc6 PKGSRC_INDEX_ONLY=1 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/ionly3.out" 2>&1 && grep -q "not in pkgsrc-2.1: newq-1.0.tgz" "$w/ionly3.out" && ! grep -q "release upload" "$w/gh.log" && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
# a package the new index would lose (the categories' dry run, a wrong
# PKG_SRC: mynos-uu03): refused before anything is uploaded, its name
# said; REMOVE names it, and it goes
python3 - "$w" <<'PY'
import json, os, shutil, sys
w = sys.argv[1]; s = os.path.join(w, "src21"); b = os.path.join(w, "src21b")
shutil.rmtree(b, ignore_errors=True); shutil.copytree(s, b)
i = json.load(open(os.path.join(b, "index.json")))
i["packages"] = [p for p in i["packages"] if p["name"] != "qux"]
json.dump(i, open(os.path.join(b, "index.json"), "w"), indent=1)
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm twelfth || true
: > "$w/gh.log"; cp "$w/clone/index-2.1.json" "$w/index-2.1.json.before"
check "a package lost from an index (qux, a wrong PKG_SRC): refused before any upload, said" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21b PKGSRC=$w/psrc5 "$root/tools/pkg-publish.sh" "$w/clone" > "$w/lose.out" 2>&1 && grep -q "index-2.1.json would lose qux; REMOVE=" "$w/lose.out" && ! grep -q "release upload\|delete-asset\|release create" "$w/gh.log" && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
# (a bytecode package lost though its native one stays, as euterpe was:
# lost too)
python3 - "$w" <<'PY'
import json, os, shutil, sys
w = sys.argv[1]; f = os.path.join(w, "clone", "index-2.1.json"); d = json.load(open(f))
d["packages"].append({"name": "foo", "version": "1.3", "kind": "native", "generation": "2.1", "min_mynos": "2.1", "depends": [], "programs": ["foo"],
                      "archives": {"x86_64": {"url": "https://github.com/test/repo/releases/download/native-2.1/foo-1.3-x86_64-dddddddddddd.tar.gz",
                                              "size": 1, "blake2b-256": "d" * 64, "compression": "gzip"}}})
json.dump(d, open(f, "w"), indent=1)
s = os.path.join(w, "src21"); b = os.path.join(w, "src21c")
shutil.rmtree(b, ignore_errors=True); shutil.copytree(s, b)
i = json.load(open(os.path.join(b, "index.json")))
i["packages"] = [p for p in i["packages"] if p["name"] != "foo"]
json.dump(i, open(os.path.join(b, "index.json"), "w"), indent=1)
PY
git -C "$w/clone" add -A; git -C "$w/clone" -c user.name=t -c user.email=t@t commit -qm thirteenth || true
: > "$w/gh.log"; cp "$w/clone/index-2.1.json" "$w/index-2.1.json.before"
check "a bytecode package lost, its native one kept (foo): refused, said" '! PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21c "$root/tools/pkg-publish.sh" "$w/clone" > "$w/lose2.out" 2>&1 && grep -q "index-2.1.json would lose foo;" "$w/lose2.out" && cmp -s "$w/clone/index-2.1.json" "$w/index-2.1.json.before"'
PATH=$w/bin:$PATH PKG_GENERATION=2.1 PKG_SRC=$w/src21b REMOVE=qux "$root/tools/pkg-publish.sh" "$w/clone" > "$w/remove.out" 2>&1 || cat "$w/remove.out"
check "REMOVE=qux: qux out of index-2.1.json, the rest as it was ($(v index-2.1.json))" '! v index-2.1.json | grep -qw "qux=1.0" && [ "$(v index-2.1.json | wc -w)" -gt 0 ]'
if [ "$fails" = 0 ]; then echo "pkgpublish: all checks passed"; else echo "pkgpublish: $fails checks FAILED"; exit 1; fi
