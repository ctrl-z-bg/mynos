#!/bin/sh
# Publish the packages built in tmp/packages (tools/pkg-build.sh) into a
# clone of the packages' repository (ctrl-z-bg/mynos-packages): the new
# index.json, its archives and the packages' documentation. The archives
# the clone's index named until now stay, one generation: GitHub's raw
# files are cached for 5 minutes, and a cached index must still find the
# archives it names (a new archive has a new name: pkg-build.sh puts its
# hash in it). Older ones go. Then commit and push the clone.
#
# Native packages (doc/decisions/binary-packages.md): NATIVE, a directory
# tools/pkg-build-native.sh made (tmp/packages-native: native.json and
# native/*.tar.gz), with the native packages to publish, new ones or new
# versions: only those (the others published stay as they are, in the
# index and in the release). Their archives go to the repository's
# release "native" as assets, those it has not got yet only (uploaded
# here, at once, before the index that names them is pushed); the assets
# the previous index named stay, one generation (a cached index finds
# them), older ones are deleted. index-2.json (format 2, which MyNOS's
# newer pkg reads before index.json): index.json's packages, the native
# packages of the clone's index-2.json, NATIVE's in place of those of the
# same name. Without NATIVE it is written again too: it always lists
# index.json's packages as they are now. tmp/packages's own index-2.json
# (the tests' native package) is never published.
#
# Usage: tools/pkg-publish.sh CLONE [NATIVE]
#   (NATIVE uploads to GitHub with gh, logged in: only on the owner's go)
# PKG_SRC: where the bytecode packages come from (tmp/packages); a copy of
# the clone's own (its index.json, packages/, docs/) publishes the native
# packages alone, the bytecode ones as they were.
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
archives() {   # the archives an index names, one per line
    python3 -c 'import json, sys
for p in json.load(open(sys.argv[1]))["packages"]: print(p["archive"])' "$1"
}
previous=$( [ -f "$clone/index.json" ] && archives "$clone/index.json" || true)
current=$(archives "$src/index.json")
mkdir -p "$clone/packages" "$clone/docs"
cp "$src"/packages/*.tar "$clone/packages/"
kept=0 removed=0
for f in "$clone"/packages/*.tar; do
    a=packages/$(basename "$f")
    if printf '%s\n' "$current" | grep -qxF "$a"; then :
    elif printf '%s\n' "$previous" | grep -qxF "$a"; then kept=$((kept + 1))
    else rm -f "$f"; removed=$((removed + 1))
    fi
done
rm -rf "$clone"/docs/*
cp -r "$src"/docs/. "$clone/docs/"
cp "$src/index.json" "$clone/index.json"
# every archive the new index names: there, of its size and hash
python3 - "$clone" <<'PY'
import hashlib, json, os, sys
c = sys.argv[1]
for p in json.load(open(os.path.join(c, "index.json")))["packages"]:
    b = open(os.path.join(c, p["archive"]), "rb").read()
    assert len(b) == p["size"], p["name"]
    assert hashlib.blake2b(b, digest_size=32).hexdigest() == p["blake2b-256"], p["name"]
PY

# the native packages: their assets uploaded (with NATIVE), index-2.json
repo=$(git -C "$clone" remote get-url origin | sed -E 's#^(git@github.com:|https://github.com/)##; s#\.git$##')
release=native
assets=https://github.com/$repo/releases/download/$release/
if [ -n "$native" ]; then
    gh release view "$release" -R "$repo" >/dev/null 2>&1 ||
        gh release create "$release" -R "$repo" --title "Native packages" \
           --notes "The archives of MyNOS's native packages (index-2.json names them; doc/decisions/binary-packages.md)."
    have=$(gh release view "$release" -R "$repo" --json assets -q '.assets[].name')
    up=
    for f in "$native"/native/*.tar.gz; do
        printf '%s\n' "$have" | grep -qxF "$(basename "$f")" || up="$up $f"
    done
    [ -n "$up" ] && gh release upload "$release" -R "$repo" $up
fi
python3 - "$clone" "$src/index.json" "$native" "$assets" <<'PY' > "$clone/.index-2.json"
import json, os, sys
clone, index1, native, assets = sys.argv[1:5]
packages = json.load(open(index1))["packages"]
categories = json.load(open(index1)).get("categories", [])
old = os.path.join(clone, "index-2.json")
natives = ([p for p in json.load(open(old))["packages"] if p.get("kind") == "native"]
           if os.path.exists(old) else [])
if native:
    new = json.load(open(os.path.join(native, "native.json")))
    for p in new:
        for a in p["archives"].values():
            a["url"] = assets + os.path.basename(a["url"])
    names = {p["name"] for p in new}
    natives = [p for p in natives if p["name"] not in names] + new
# a native package kept from the previous index-2.json, made before the
# categories (mynos-944j): its spec's (ports/NAME/package) CATEGORY
for p in natives:
    if "category" not in p:
        spec = os.path.join("ports", p["name"], "package")
        for l in open(spec) if os.path.exists(spec) else []:
            if l.startswith("CATEGORY="):
                p["category"] = l.split("=", 1)[1].strip().strip("'\"")
json.dump({"format": 2, "categories": categories, "packages": packages + natives},
          sys.stdout, indent=1)
print()
PY
nat=$(python3 -c 'import json, sys
print(sum(1 for p in json.load(open(sys.argv[1]))["packages"] if p.get("kind") == "native"))' "$clone/.index-2.json")
if [ -n "$native" ]; then
    # the release's assets: the new index's and the previous one's stay
    names() { [ -f "$1" ] && python3 -c 'import json, os, sys
for p in json.load(open(sys.argv[1]))["packages"]:
    for a in p.get("archives", {}).values(): print(os.path.basename(a["url"]))' "$1" || true; }
    keep=$( (names "$clone/.index-2.json"; names "$clone/index-2.json") | sort -u)
    for a in $(gh release view "$release" -R "$repo" --json assets -q '.assets[].name'); do
        printf '%s\n' "$keep" | grep -qxF "$a" || gh release delete-asset "$release" "$a" -R "$repo" -y
    done
fi
if [ "$nat" -gt 0 ]; then mv "$clone/.index-2.json" "$clone/index-2.json"
else rm -f "$clone/.index-2.json" "$clone/index-2.json"
fi
echo "pkg-publish.sh: $(printf '%s\n' "$current" | wc -l) packages, $nat native; $kept archives of the previous index kept, $removed older ones removed; now commit and push $clone"
