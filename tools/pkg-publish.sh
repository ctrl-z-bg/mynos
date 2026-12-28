#!/bin/sh
# Publish the packages built in tmp/packages (tools/pkg-build.sh) into a
# clone of the packages' repository (ctrl-z-bg/mynos-packages): the new
# index.json, its archives and the packages' documentation. The archives
# published before stay, those that no index names any more too: they are
# counted, and go only with PRUNE=1, which leaves those the clone's indexes
# named until now (GitHub's raw files are cached for 5 minutes, and a cached
# index must still find the archives it names; a new archive has a new name:
# pkg-build.sh puts its hash in it). Then commit and push the clone.
#
# ONLY="NAME ...": those packages of tmp/packages alone; the others stay
# as published, though a build of today gives them another hash.
#
# Native packages (doc/decisions/binary-packages.md): NATIVE, a directory
# tools/pkg-build-native.sh made (tmp/packages-native: native.json and
# native/*.tar.gz), with the native packages to publish, new ones or new
# versions: only those (the others published stay as they are, in the
# index and in the release). They are of one native generation, which
# their entries say, and each generation has an index and a release of its
# own (tools/pkg-generation.sh): 1.0's are index-1.0.json and "native",
# 2.0's index-2.0.json and "native-2.0". Publishing a generation's packages
# leaves the others' as they are: a MyNOS 1.0 goes on finding those that
# run on it. Their archives go to the release as assets, those it has not
# got yet only (uploaded here, at once, before the index that names them is
# pushed); of the packages published, the assets the generation's
# previous index named stay, one generation of archives (a cached index
# finds them), older ones are deleted; other packages' assets are never
# touched (mynos-g9m1: a publication of msx deleted ariadne's and
# qemacs's). tmp/packages's own index (the tests' native packages) is
# never published.
#
# A generation's index: its native packages (NATIVE's in place of those of
# the same name), and the bytecode packages of index.json that run on that
# generation; for one that does not, the entry the generation's index had
# (an older version, its archive kept), else none (mynos-g9m1: ariadne
# 0.11, linked with 2.0.1's primitives, had replaced 0.10 in
# index-1.0.json, and 0.10's archive, which 1.0 still named, was
# deleted). A bytecode package runs on generation G if its "min_mynos"
# (when it has one) is not of a newer generation, and the primitives its
# programs name (their bytecode's PRIM section) are all in
# tools/primitives-G.txt, when there is one: that MyNOS's runtime's list.
#
# pkgsrc's packages (doc/decisions/pkgsrc.md, mynos-7wqy.47): PKGSRC=DIR,
# a directory tools/pkg-build-pkgsrc.sh made (pkgsrc.json, pkgsrc/*.tgz,
# pkgsrc/pkg_summary.gz), the packages to publish. They go to their
# generation's index (their entries in place of those of the same name;
# a package's archives for other processors, published before, kept) and
# to the release pkgsrc-GENERATION: the archives it has not got yet are
# uploaded; one of the same name with other contents stops the publication,
# before anything is uploaded (the x86-64's are named NAME-VERSION.tgz, as
# pkgin fetches them: a package built again takes a new version, nbN);
# pkg_summary.gz (pkgin's index, the x86-64's) is the published one with
# these packages' entries in place of theirs; SOURCES.txt, where their
# sources are (ports/pkgsrc/sources.sh: what the licences ask; without it,
# nothing is published), the same with their sections. Of the packages published,
# the assets the new and the previous index name stay, older ones go;
# pkgsrc entries a publication does not bring stay as they were. A
# package of one name is one kind in an index: a pkgsrc one published takes
# the place of a native one of that name, and a native one of a pkgsrc one
# (Cesare, 2026-12-28: pkgsrc's scummvm in place of the native); the other
# kind's assets stay in their release. A native one in place of a pkgsrc
# one only if NATIVE_OVER names it ("scummvm"): else an error, before
# anything is uploaded, so that a choice is not undone by a NATIVE folder.
# A package of an index that the new one lacks (by name and kind: a
# bytecode package whose native one stays is lost too) stops the
# publication before anything is uploaded, its name said, unless REMOVE
# names it (REMOVE="dosbox": Cesare's word, mynos-sn31): a wrong PKG_SRC,
# or NATIVE, does not take packages out unseen. A name that only changes
# between native and pkgsrc (pkgsrc's scummvm in place of the native) is
# not lost.
# PKGSRC_INDEX_ONLY=1 (with PKGSRC): the index alone made again, its
# entries PKGSRC's (their categories, mynos-uu03), the release not touched:
# every archive must be in it already with the same contents, and nothing
# is uploaded or deleted (pkg_summary.gz and SOURCES.txt as they are).
# From generation 2.1 the index's categories end with libraries (pkgsrc's
# packages there because another needs them: ports/pkgsrc/categories),
# kept by a publication without PKGSRC.
# A package published: its native builds of the same version (the owner's,
# 2026-12-28, mynos-i21l: a Pi was given zxspectrum 1.8, its native, when
# its bytecode was 1.14). The new indexes are checked against the clone's
# (tools/pkg-index-check.py): in one where a package published (an entry
# changed, or NATIVE's) has a native entry and a bytecode one of other
# versions, older or newer, nothing is published (the dry run fails first,
# before any upload): give its native builds as NATIVE. Other packages'
# such entries, from before, are said.
#
# Usage: tools/pkg-publish.sh CLONE [NATIVE]
#   (NATIVE uploads to GitHub with gh, logged in: only on the owner's go)
# PKG_SRC: where the bytecode packages come from (tmp/packages); a copy of
# the clone's own (its index.json, packages/, docs/) publishes the native
# packages alone, the bytecode ones as they were. For generation 2.1 or
# later its index.json is that generation's bytecode list: a copy of the
# clone's index.json (1.0's) would take out of index-2.1.json the bytecode
# packages only it has (euterpe, in the categories' dry run, mynos-uu03);
# its bytecode entries are the copy to give.
# DRY_RUN=1: nothing published, nothing changed in CLONE: the publication
# done in a copy of it (tmp/pkg-publish-dry), gh only asked (the uploads
# and deletions it would make printed), then what changed in each index,
# the archives added and removed. tests/pkgpublish/run.sh checks the rules
# above on a made-up repository, gh stubbed.
set -eu
clone=${1:?usage: tools/pkg-publish.sh CLONE [NATIVE]}
native=${2:-}
cd "$(dirname "$0")/.."
src=${PKG_SRC:-tmp/packages}
[ -f "$src/index.json" ] || { echo "pkg-publish.sh: no $src/index.json: build first" >&2; exit 1; }
[ -d "$clone/.git" ] || { echo "pkg-publish.sh: $clone is not a clone" >&2; exit 1; }
if [ -n "$native" ]; then
    [ -f "$native/native.json" ] ||
        { echo "pkg-publish.sh: no $native/native.json (tools/pkg-build-native.sh $native ports/*/package)" >&2; exit 1; }
fi
psrc=${PKGSRC:-}
ionly=${PKGSRC_INDEX_ONLY:-}
[ -z "$ionly" ] || [ -n "$psrc" ] || { echo "pkg-publish.sh: PKGSRC_INDEX_ONLY needs PKGSRC" >&2; exit 1; }
if [ -n "$psrc" ]; then
    [ -f "$psrc/pkgsrc.json" ] ||
        { echo "pkg-publish.sh: no $psrc/pkgsrc.json (tools/pkg-build-pkgsrc.sh $psrc ARCHIVE.tgz...)" >&2; exit 1; }
    # (each package's section in SOURCES.txt: its sources, what the licence asks)
    python3 - "$psrc" <<'PY' || exit 1
import json, os, sys
d = sys.argv[1]; f = os.path.join(d, "pkgsrc", "SOURCES.txt")
have = set()
if os.path.exists(f):
    for l in open(f):
        if l.startswith("== "): have.add(l[3:].split()[0])
lost = sorted("%s-%s" % (p["name"], p["version"]) for p in json.load(open(os.path.join(d, "pkgsrc.json")))
              if "%s-%s" % (p["name"], p["version"]) not in have)
if lost: sys.exit("pkg-publish.sh: %s: no sources said for %s (ports/pkgsrc/sources.sh)" % (f, " ".join(lost)))
PY
fi
dry=${DRY_RUN:-}
# (a publication is a dry run first, in a copy of the clone: whatever
# would stop it there, an index that loses a package above all, stops it
# before anything is uploaded)
if [ -z "$dry" ]; then
    mkdir -p tmp
    DRY_RUN=1 DRY_DIR=tmp/pkg-publish-check tools/pkg-publish.sh "$@" > tmp/pkg-publish-check.out 2>&1 ||
        { grep -v 'DRY_RUN: would run' tmp/pkg-publish-check.out >&2
          echo "pkg-publish.sh: its dry run failed (tmp/pkg-publish-check.out): nothing published" >&2; exit 1; }
    rm -rf tmp/pkg-publish-check
fi
if [ -n "$dry" ]; then
    # a copy, its origin the clone's (gh reads the release from it)
    real=$clone clone=${DRY_DIR:-tmp/pkg-publish-dry}
    rm -rf "$clone"; mkdir -p "$(dirname "$clone")"
    git clone -q --no-hardlinks "$real" "$clone"
    git -C "$clone" remote set-url origin "$(git -C "$real" remote get-url origin)"
    echo "pkg-publish.sh: DRY_RUN: in $clone, a copy of $real at $(git -C "$real" rev-parse --short HEAD)" >&2
fi
gh_change() {   # gh's uploads and deletions: printed only in a dry run
    if [ -n "$dry" ]; then echo "pkg-publish.sh: DRY_RUN: would run: gh $*"; else gh "$@"; fi
}
only=
if [ -n "${ONLY:-}" ]; then
    # what is published, with those packages in place of the published ones
    . tools/pkg-generation.sh
    only=$(mktemp -d "${TMPDIR:-/tmp}/pkg-publish.XXXXXX")
    trap 'rm -rf "$only"' EXIT
    python3 - "$clone" "$src" "$only" "$generation" "$(index_of "$generation")" $ONLY <<'PY'
import json, os, shutil, sys
c, s, o, generation, index = sys.argv[1:6]
names = sys.argv[6:]
new = json.load(open(os.path.join(s, "index.json")))
# (as below: from 2.1 a tree's packages are its generation's index's only)
base = index if [int(x) for x in generation.split(".")[:2]] >= [2, 1] else "index.json"
base = os.path.join(c, base)
# (the bytecode ones: native and pkgsrc entries have no archive here)
old = [p for p in json.load(open(base))["packages"] if p.get("kind", "bytecode") == "bytecode"] if os.path.exists(base) else []
ours = {p["name"]: p for p in new["packages"] if p["name"] in names}
lost = [n for n in names if n not in ours]
if lost: sys.exit("pkg-publish.sh: ONLY: not in %s/index.json: %s" % (s, " ".join(lost)))
new["packages"] = [ours.pop(p["name"], p) for p in old] + list(ours.values())
os.makedirs(os.path.join(o, "packages")); os.makedirs(os.path.join(o, "docs"))
if os.path.isdir(os.path.join(c, "docs")): shutil.copytree(os.path.join(c, "docs"), os.path.join(o, "docs"), dirs_exist_ok=True)
for p in new["packages"]:
    if p["name"] not in names: continue
    shutil.copy(os.path.join(s, p["archive"]), os.path.join(o, "packages"))
    for d in (p["name"], p["name"] + ".md"):
        f = os.path.join(s, "docs", d)
        if os.path.isdir(f): shutil.copytree(f, os.path.join(o, "docs", d), dirs_exist_ok=True)
        elif os.path.exists(f): shutil.copy(f, os.path.join(o, "docs"))
json.dump(new, open(os.path.join(o, "index.json"), "w"), indent=1)
PY
    src=$only
fi
archives() {   # the bytecode archives indexes name, one per line
    python3 -c 'import json, os, sys
for f in sys.argv[1:]:
    if os.path.exists(f):
        for p in json.load(open(f))["packages"]:
            if "archive" in p: print(p["archive"])' "$@"
}
previous=$(archives "$clone"/index.json "$clone"/index-*.json | sort -u)
. tools/pkg-generation.sh
# a tree of generation 2.1 or later (the hierarchy without /disk,
# mynos-ewyy.10): its bytecode packages go to its generation's index
# only; index.json and the docs stay as they are, for the MyNOS that read
# them (1.0's and v1.x's pkg reads index.json, knowing neither min_mynos
# nor generations, and must not get packages of /home/user)
layout=
[ "$(printf '%s\n%s\n' 2.1 "$generation" | sort -V | head -n 1)" = 2.1 ] && layout=$generation
mkdir -p "$clone/packages" "$clone/docs"
cp "$src"/packages/*.tar "$clone/packages/"
if [ -z "$layout" ]; then
    rm -rf "$clone"/docs/*
    cp -r "$src"/docs/. "$clone/docs/"
    cp "$src/index.json" "$clone/index.json"
fi
# every archive the new index names: there, of its size and hash
python3 - "$clone" "$src" <<'PY'
import hashlib, json, os, sys
c, s = sys.argv[1:3]
for p in json.load(open(os.path.join(s, "index.json")))["packages"]:
    b = open(os.path.join(c, p["archive"]), "rb").read()
    assert len(b) == p["size"], p["name"]
    assert hashlib.blake2b(b, digest_size=32).hexdigest() == p["blake2b-256"], p["name"]
PY

# the native packages: their assets uploaded (with NATIVE), the indexes
repo=$(git -C "$clone" remote get-url origin | sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##')
ngen=
if [ -n "$native" ]; then
    ngen=$(python3 -c 'import json, sys
print(" ".join(sorted({p.get("generation", "1.0") for p in json.load(open(sys.argv[1]))})))' "$native/native.json")
    case $ngen in
        ""|*" "*) echo "pkg-publish.sh: $native/native.json: packages of one generation, not '$ngen'" >&2; exit 1 ;;
    esac
    # (a native package in place of a pkgsrc one: asked by name, NATIVE_OVER)
    python3 - "$clone/$(index_of "$ngen")" "$native/native.json" "${NATIVE_OVER:-}" <<'PY' || exit 1
import json, os, sys
idx, nat, over = sys.argv[1], sys.argv[2], sys.argv[3].split()
ps = {p["name"] for p in json.load(open(idx))["packages"] if p.get("kind") == "pkgsrc"} if os.path.exists(idx) else set()
clash = sorted(p["name"] for p in json.load(open(nat)) if p["name"] in ps and p["name"] not in over)
if clash:
    sys.exit("pkg-publish.sh: %s: %s published from pkgsrc there; a native one in its place only with NATIVE_OVER=\"%s\""
             % (os.path.basename(idx), " ".join(clash), " ".join(clash)))
PY
    release=$(release_of "$ngen")
    assets=https://github.com/$repo/releases/download/$release/
    gh release view "$release" -R "$repo" >/dev/null 2>&1 ||
        gh_change release create "$release" -R "$repo" --latest=false --title "Native packages (MyNOS $ngen)" \
           --notes "The archives of the native packages for MyNOS $ngen ($(index_of "$ngen") names them; doc/decisions/binary-packages.md)."
    have=$(gh release view "$release" -R "$repo" --json assets -q '.assets[].name' 2>/dev/null || true)
    up=
    for f in "$native"/native/*.tar.gz; do
        printf '%s\n' "$have" | grep -qxF "$(basename "$f")" || up="$up $f"
    done
    [ -n "$up" ] && gh_change release upload "$release" -R "$repo" $up
fi
# pkgsrc's packages: their assets checked and uploaded, pkg_summary.gz merged
pgen=
if [ -n "$psrc" ]; then
    pgen=$(python3 -c 'import json, sys
print(" ".join(sorted({p.get("generation", "") for p in json.load(open(sys.argv[1]))})))' "$psrc/pkgsrc.json")
    case $pgen in
        ""|*" "*) echo "pkg-publish.sh: $psrc/pkgsrc.json: packages of one generation, not '$pgen'" >&2; exit 1 ;;
    esac
    prelease=$(pkgsrc_release_of "$pgen")
    passets=https://github.com/$repo/releases/download/$prelease/
    pnewrel=
    if [ -n "$ionly" ] && ! gh release view "$prelease" -R "$repo" >/dev/null 2>&1; then
        echo "pkg-publish.sh: PKGSRC_INDEX_ONLY: no release $prelease: nothing published" >&2; exit 1
    fi
    gh release view "$prelease" -R "$repo" >/dev/null 2>&1 || { pnewrel=1
        gh_change release create "$prelease" -R "$repo" --latest=false --title "pkgsrc's packages (MyNOS $pgen)" \
           --notes "pkgsrc's binary packages for MyNOS $pgen: $(index_of "$pgen") names them for pkg, pkg_summary.gz (the x86-64's) for pkgin (doc/decisions/pkgsrc.md)."; }
    # (the release's assets: name, size, sha256; one already there with
    # other contents stops everything, before any upload)
    pwork=$(mktemp -d "${TMPDIR:-/tmp}/pkg-publish-pkgsrc.XXXXXX")
    # (the list of assets: empty only for a release this run has just made;
    # a list that cannot be had stops it, else the merged pkg_summary.gz and
    # SOURCES.txt, sent with --clobber, would lose the others' entries)
    if ! gh api "repos/$repo/releases/tags/$prelease" --jq '.assets[] | "\(.name) \(.size) \(.digest // "")"' \
         > "$pwork/have" 2>/dev/null; then
        [ -n "$pnewrel" ] || { echo "pkg-publish.sh: $prelease: its assets cannot be listed: nothing published" >&2; exit 1; }
        : > "$pwork/have"
    fi
    # (a published one of the two merged files that cannot be downloaded: the same)
    pget() {
        awk -v a="$1" '$1 == a' "$pwork/have" | grep -q . || return 1
        gh release download "$prelease" -R "$repo" -p "$1" -D "$pwork/dl" >/dev/null 2>&1 && [ -f "$pwork/dl/$1" ] ||
            { echo "pkg-publish.sh: $prelease: its $1 cannot be downloaded: nothing published" >&2; exit 1; }
    }
    pup=
    for f in "$psrc"/pkgsrc/*.tgz; do
        a=$(basename "$f")
        line=$(awk -v a="$a" '$1 == a' "$pwork/have")
        if [ -z "$line" ]; then pup="$pup $f"; continue; fi
        size=$(stat -c %s "$f") sum=sha256:$(sha256sum "$f" | cut -d' ' -f1)
        hsize=$(echo "$line" | cut -d' ' -f2) hsum=$(echo "$line" | cut -d' ' -f3)
        if [ "$hsize" = "$size" ] && { [ "$hsum" = "$sum" ] || { [ -z "$hsum" ] &&
               gh release download "$prelease" -R "$repo" -p "$a" -D "$pwork" >/dev/null 2>&1 &&
               cmp -s "$pwork/$a" "$f"; }; }; then
            continue    # (the same archive: published already)
        fi
        echo "pkg-publish.sh: $prelease has an asset $a with other contents: not replaced (a package built again takes a new version, nbN)" >&2
        exit 1
    done
    # (pkgin's index: the published one, these packages' entries in its place)
    : > "$pwork/old"
    if pget pkg_summary.gz; then gzip -dc "$pwork/dl/pkg_summary.gz" > "$pwork/old"; fi
    if [ -f "$psrc/pkgsrc/pkg_summary" ]; then
        awk -v new="$psrc/pkgsrc/pkg_summary" 'BEGIN { RS = ""; ORS = "\n\n"
            while ((getline e < new) > 0) if (e ~ /^PKGNAME=/) { n = e; sub(/\n.*/, "", n); sub(/^PKGNAME=/, "", n); sub(/-[^-]*$/, "", n); seen[n] = 1 } }
            { n = $0; sub(/\n.*/, "", n); sub(/^PKGNAME=/, "", n); sub(/-[^-]*$/, "", n); if (!(n in seen)) print }' \
            "$pwork/old" > "$pwork/pkg_summary"
        cat "$psrc/pkgsrc/pkg_summary" >> "$pwork/pkg_summary"
        gzip -9n < "$pwork/pkg_summary" > "$pwork/pkg_summary.gz"
    fi
    # (SOURCES.txt: the published one, these packages' sections in its place)
    : > "$pwork/oldsrc"
    if pget SOURCES.txt; then cp "$pwork/dl/SOURCES.txt" "$pwork/oldsrc"; fi
    awk -v new="$psrc/pkgsrc/SOURCES.txt" 'function base(s) { sub(/\n.*/, "", s); sub(/^== /, "", s); sub(/ .*/, "", s); sub(/-[^-]*$/, "", s); return s }
        BEGIN { RS = ""; ORS = "\n\n"; while ((getline e < new) > 0) if (e ~ /^== /) seen[base(e)] = 1 }
        { if (!(base($0) in seen)) print }' "$pwork/oldsrc" > "$pwork/SOURCES.txt"
    cat "$psrc/pkgsrc/SOURCES.txt" >> "$pwork/SOURCES.txt"
    if [ -n "$ionly" ]; then
        [ -z "$pup" ] || { echo "pkg-publish.sh: PKGSRC_INDEX_ONLY: not in $prelease:$(for f in $pup; do printf ' %s' "$(basename "$f")"; done): nothing published" >&2; exit 1; }
        echo "pkg-publish.sh: PKGSRC_INDEX_ONLY: every archive in $prelease already, the same; the release not touched" >&2
    else
    [ -n "$pup" ] && gh_change release upload "$prelease" -R "$repo" $pup
    [ -f "$pwork/pkg_summary.gz" ] && gh_change release upload "$prelease" -R "$repo" --clobber "$pwork/pkg_summary.gz"
    gh_change release upload "$prelease" -R "$repo" --clobber "$pwork/SOURCES.txt"
    fi
fi
# the generations: those the clone has an index of, and NATIVE's
gens=$( { [ -z "$ngen" ] || echo "$ngen"
          [ -z "$pgen" ] || echo "$pgen"
          [ -z "$layout" ] || echo "$layout"
          for f in "$clone"/index-*.json; do
              [ -f "$f" ] || continue
              g=${f##*/index-}; g=${g%.json}
              echo "$g"
          done; } | sort -uV)
# (the indexes as they were, for tools/pkg-index-check.py below)
was=$(mktemp -d "${TMPDIR:-/tmp}/pkg-publish-was.XXXXXX")
for f in "$clone"/index-*.json; do [ -f "$f" ] && cp "$f" "$was/"; done
counts=
for g in $gens; do
    index=$clone/$(index_of "$g") new=
    [ "$g" = "$ngen" ] && new=$native
    # (the bytecode packages: the clone's index.json; this tree's, for its
    # own generation of the new hierarchy)
    bc=$clone/index.json
    [ -n "$layout" ] && [ "$g" = "$layout" ] && bc=$src/index.json
    pnew=
    [ "$g" = "$pgen" ] && pnew=$psrc
    python3 - "$index" "$clone" "$new" "${assets:-}" "$g" "$(echo $gens)" "$bc" "$pnew" "${passets:-}" <<'PY' > "$index.new" || exit 1
import json, os, struct, sys, tarfile
old, clone, native, assets, generation, gens, bc, psrc, passets = sys.argv[1:10]
index1 = json.load(open(bc))
categories = index1.get("categories", [])
before = json.load(open(old))["packages"] if os.path.exists(old) else []
natives = [p for p in before if p.get("kind") == "native"]
pkgsrcs = [p for p in before if p.get("kind") == "pkgsrc"]

def key(v):   # 2.0, 2.0.2, 1.0.1+977, compared
    base, _, build = v.partition("+")
    n = [int(x) for x in base.split(".")] + [0, 0]
    return n[:3] + [int(build or 0)]
gens = sorted(gens.split(), key=key)
def gen_of(v):   # the generation a MyNOS version is of
    g = [x for x in gens if key(x) <= key(v)]
    return g[-1] if g else gens[0]

def prims(b):   # the primitives a bytecode executable names (its PRIM section)
    if len(b) < 16 or not b[-12:].startswith(b"Caml1999X"): return None
    n = struct.unpack(">I", b[-16:-12])[0]
    tab = b[-16 - 8 * n:-16]
    secs = [(tab[i * 8:i * 8 + 4], struct.unpack(">I", tab[i * 8 + 4:i * 8 + 8])[0]) for i in range(n)]
    pos = len(b) - 16 - 8 * n - sum(l for _, l in secs)
    for name, l in secs:
        if name == b"PRIM": return {x.decode() for x in b[pos:pos + l].split(b"\0") if x}
        pos += l
    return set()

listf = os.path.join("tools", "primitives-%s.txt" % generation)
known = set(open(listf).read().split()) if os.path.exists(listf) else None

# the hierarchy without /disk (mynos-ewyy.2) from generation 2.1: a
# bytecode package built before it (its min_mynos older, or none) names
# /disk, and stays out of 2.1's index and later ones (a publication from a
# tree of 2.0 does not reach them; mynos-ewyy.10)
LAYOUT = "2.1"

def runs_here(p):
    m = p.get("min_mynos")
    if key(generation) >= key(LAYOUT) and not (m and key(m) >= key(LAYOUT)):
        print("pkg-publish.sh: %s %s is of the hierarchy with /disk (min_mynos %s): %s keeps its entry"
              % (p["name"], p["version"], m or "none", os.path.basename(old)), file=sys.stderr)
        return False
    if m and key(gen_of(m)) > key(generation):
        print("pkg-publish.sh: %s %s is for MyNOS %s or later: %s keeps its entry"
              % (p["name"], p["version"], m, os.path.basename(old)), file=sys.stderr)
        return False
    if known is None: return True
    with tarfile.open(os.path.join(clone, p["archive"])) as t:
        for member in t.getmembers():
            if member.isfile():
                ps = prims(t.extractfile(member).read())
                if ps is not None and not ps <= known:
                    print("pkg-publish.sh: %s %s needs primitives MyNOS %s lacks (%s...): %s keeps its entry"
                          % (p["name"], p["version"], generation, ", ".join(sorted(ps - known)[:3]),
                             os.path.basename(old)), file=sys.stderr)
                    return False
    return True

was = {p["name"]: p for p in before if p.get("kind") not in ("native", "pkgsrc")}
packages = []
for p in index1["packages"]:
    if was.get(p["name"]) == p or runs_here(p): packages.append(p)
    elif p["name"] in was: packages.append(was[p["name"]])
if native:
    new = json.load(open(os.path.join(native, "native.json")))
    for p in new:
        for a in p["archives"].values():
            a["url"] = assets + os.path.basename(a["url"])
    names = {p["name"] for p in new}
    natives = [p for p in natives if p["name"] not in names] + new
    for p in pkgsrcs:
        if p["name"] in names:
            print("pkg-publish.sh: %s: the native %s in place of pkgsrc's (NATIVE_OVER)" % (os.path.basename(old), p["name"]), file=sys.stderr)
    pkgsrcs = [p for p in pkgsrcs if p["name"] not in names]
for p in natives:
    assert p.get("generation", "1.0") == generation, p["name"]
# a native package kept from the previous index, made before the
# categories (mynos-944j): its spec's (ports/NAME/package) CATEGORY
for p in natives:
    if "category" not in p:
        spec = os.path.join("ports", p["name"], "package")
        for l in open(spec) if os.path.exists(spec) else []:
            if l.startswith("CATEGORY="):
                p["category"] = l.split("=", 1)[1].strip().strip("'\"")
# pkgsrc's: PKGSRC's in place of those of the same name, a processor's
# archive published before kept if PKGSRC has none for it
if psrc:
    have = {p["name"]: p for p in pkgsrcs}
    for p in json.load(open(os.path.join(psrc, "pkgsrc.json"))):
        for a in p["archives"].values():
            a["url"] = passets + os.path.basename(a["url"])
        if p["name"] in have and have[p["name"]].get("version") == p["version"]:
            p["archives"] = dict(have[p["name"]]["archives"], **p["archives"])
        have[p["name"]] = p
    pkgsrcs = list(have.values())
    gone = [p["name"] for p in natives if p["name"] in have]
    for n in gone:
        print("pkg-publish.sh: %s: pkgsrc's %s in place of the native one" % (os.path.basename(old), n), file=sys.stderr)
    natives = [p for p in natives if p["name"] not in have]
for p in pkgsrcs:
    assert p.get("generation") == generation, p["name"]
# (libraries, the last category, from 2.1: pkgsrc's packages there for
# another's sake, mynos-uu03; kept when this publication brings none)
had = json.load(open(old)).get("categories", []) if os.path.exists(old) else []
if key(generation) >= key("2.1") and not any(c.get("name") == "libraries" for c in categories) and (
        any(c.get("name") == "libraries" for c in had) or any(p.get("category") == "libraries" for p in pkgsrcs)):
    categories = categories + [{"name": "libraries", "title": "Libraries"}]
# (a package of the old index the new one lacks, by name and kind: only
# if REMOVE names it; a native one in place of pkgsrc's or the other way is
# not lost, a bytecode one is, though its native one stays: euterpe)
def kind(p): return p.get("kind") or "bytecode"
now = {(p["name"], kind(p)) for p in packages + natives + pkgsrcs}
swap = {"native": "pkgsrc", "pkgsrc": "native"}
gone = sorted({p["name"] for p in before if (p["name"], kind(p)) not in now
               and (p["name"], swap.get(kind(p))) not in now}
              - set(os.environ.get("REMOVE", "").split()))
if gone:
    sys.exit("pkg-publish.sh: %s would lose %s; REMOVE=\"%s\" if that is meant: nothing published"
             % (os.path.basename(old), " ".join(gone), " ".join(gone)))
json.dump({"format": 2, "generation": generation, "categories": categories,
           "packages": packages + natives + pkgsrcs}, sys.stdout, indent=1)
print()
PY
    if [ -n "$new" ]; then
        # the release's assets of the packages published: the new index's
        # and the previous one's stay, older ones go; others' are not ours
        names() { [ -f "$1" ] && python3 -c 'import json, os, sys
for p in json.load(open(sys.argv[1]))["packages"]:
    for a in p.get("archives", {}).values(): print(os.path.basename(a["url"]))' "$1" || true; }
        keep=$( (names "$index.new"; names "$index") | sort -u)
        ours=$(python3 -c 'import json, sys
for p in json.load(open(sys.argv[1])): print(p["name"])' "$new/native.json")
        for a in $(gh release view "$release" -R "$repo" --json assets -q '.assets[].name' 2>/dev/null || true); do
            printf '%s\n' "$keep" | grep -qxF "$a" && continue
            # NAME-VERSION-ARCH-HASH.tar.gz: one of the packages published?
            for n in $ours; do
                case $a in
                    "$n"-[0-9]*) gh_change release delete-asset "$release" "$a" -R "$repo" -y; break ;;
                esac
            done
        done
    fi
    if [ -n "$pnew" ] && [ -z "$ionly" ]; then
        # the release's assets of the pkgsrc packages published: the new
        # index's and the previous one's stay, older ones go; pkg_summary.gz
        # and others' are not touched
        purls() { [ -f "$1" ] && python3 -c 'import json, os, sys
for p in json.load(open(sys.argv[1]))["packages"]:
    if p.get("kind") == "pkgsrc":
        for a in p.get("archives", {}).values(): print(os.path.basename(a["url"]))' "$1" || true; }
        pkeep=$( (purls "$index.new"; purls "$index") | sort -u)
        pours=$(python3 -c 'import json, sys
for p in json.load(open(sys.argv[1])): print(p["name"])' "$psrc/pkgsrc.json")
        for a in $(cut -d' ' -f1 "$pwork/have"); do
            case $a in pkg_summary.gz|SOURCES.txt) continue ;; esac
            printf '%s\n' "$pkeep" | grep -qxF "$a" && continue
            for n in $pours; do
                case $a in
                    "$n"-[0-9]*) gh_change release delete-asset "$prelease" "$a" -R "$repo" -y; break ;;
                esac
            done
        done
    fi
    mv "$index.new" "$index"
    counts="$counts, $(python3 -c 'import json, sys
print(sum(1 for p in json.load(open(sys.argv[1]))["packages"] if p.get("kind") == "native"))' "$index") native for MyNOS $g"
done
[ -z "$pgen" ] || rm -rf "$pwork"
# a package published: its native builds of the same version (mynos-i21l)
python3 tools/pkg-index-check.py "$clone" "$was" ${native:+$(python3 -c 'import json, sys
print(" ".join(p["name"] for p in json.load(open(sys.argv[1]))))' "$native/native.json")} || { rm -rf "$was"; exit 1; }
rm -rf "$was"
# the archives: those the indexes name now, those they named before; the
# others go if this publication brought them (a package that no index took),
# or with PRUNE=1
current=$(archives "$clone"/index.json "$clone"/index-*.json | sort -u)
python3 - "$clone" $current <<'PY'
import os, sys
c = sys.argv[1]
for a in sys.argv[2:]:
    assert os.path.exists(os.path.join(c, a)), "an index names %s, not in %s" % (a, c)
PY
kept=0 removed=0 stale=0
for f in "$clone"/packages/*.tar; do
    a=packages/$(basename "$f")
    if printf '%s\n' "$current" | grep -qxF "$a"; then :
    elif printf '%s\n' "$previous" | grep -qxF "$a"; then kept=$((kept + 1))
    elif [ -z "${PRUNE:-}" ] && git -C "$clone" ls-files --error-unmatch "$a" >/dev/null 2>&1; then stale=$((stale + 1))
    else rm -f "$f"; removed=$((removed + 1))
    fi
done
echo "pkg-publish.sh: $(archives "$clone/index.json" | wc -l) packages$counts; $kept archives of the previous indexes kept, $stale that no index names kept (PRUNE=1 removes them), $removed removed"
if [ -z "$dry" ]; then
    echo "pkg-publish.sh: now commit and push $clone"
    exit 0
fi
# a dry run: what changed, index by index, against the clone's HEAD
python3 - "$clone" <<'PY'
import json, os, subprocess, sys
c = sys.argv[1]
for f in sorted(x for x in os.listdir(c) if x.startswith("index") and x.endswith(".json")):
    head = subprocess.run(["git", "-C", c, "show", "HEAD:" + f], capture_output=True, text=True)
    old = json.loads(head.stdout)["packages"] if head.returncode == 0 else []
    new = json.load(open(os.path.join(c, f)))["packages"]
    k = lambda p: (p["name"], p.get("kind", "bytecode"))
    o, n = {k(p): p for p in old}, {k(p): p for p in new}
    changed = sorted(x for x in set(o) | set(n) if o.get(x) != n.get(x))
    print("%s: %s" % (f, "unchanged" if not changed else ""))
    for x in changed:
        a, b = o.get(x, {}).get("version", "-"), n.get(x, {}).get("version", "-")
        print("  %-14s %-8s %s -> %s%s" % (x[0], x[1], a, b, "" if a != b else " (rebuilt)"))
st = subprocess.run(["git", "-C", c, "status", "--short", "--", "packages"], capture_output=True, text=True).stdout
for l in st.splitlines():
    what = "added" if l.startswith("??") else "removed" if "D" in l[:2] else "changed"
    print("  archive %s: %s" % (what, l[3:]))
PY
echo "pkg-publish.sh: DRY_RUN: nothing published; the result is in $clone"
