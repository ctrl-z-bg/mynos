#!/bin/sh
# pkgsrc's binary packages into a repository of pkg's (mynos-7wqy.37,
# doc/decisions/pkgsrc.md): each .tgz copied as
# OUTDIR/pkgsrc/NAME-VERSION-ARCH-HASH.tgz (HASH: the first 12 hexadecimal
# digits of its BLAKE2b-256), and an entry for each package, "kind":
# "pkgsrc", added to the generation's index, OUTDIR/index-GEN.json
# (tools/pkg-build-native.sh writes it first; made here if it is not
# there), and alone to OUTDIR/pkgsrc.json. A package's archives for
# several processors make one entry.
#
# Usage: tools/pkg-build-pkgsrc.sh OUTDIR ARCHIVE.tgz...
# PKGSRC_URL: what an archive's "url" starts with (default "pkgsrc/":
# relative to the repository; publishing gives the release's).
#
# From each archive: +CONTENTS's @name (NAME-VERSION) and @pkgdep (the
# packages it needs, by their names: "zlib>=1.2", "zlib-[0-9]*" and
# "zlib-1.3{,nb[0-9]*}" are zlib), its files in
# bin/ (its commands), +COMMENT (its description), +BUILD_INFO's
# MACHINE_ARCH and LICENSE.
set -eu
out=$1; shift
cd "$(dirname "$0")/.."           # (the tree's root: pkg/pkgdb.ml's generation)
case $out in /*) ;; *) out=$OLDPWD/$out ;; esac
. tools/pkg-generation.sh
url=${PKGSRC_URL:-pkgsrc/}
mkdir -p "$out/pkgsrc"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
json() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
jlist() { sep=; for x in $1; do printf '%s"%s"' "$sep" "$(json "$x")"; sep=', '; done; }
for a in "$@"; do
    case $a in /*) ;; *) a=$OLDPWD/$a ;; esac
    tar -xzf "$a" -C "$t" +CONTENTS +COMMENT +BUILD_INFO 2>/dev/null || { echo "pkg-build-pkgsrc.sh: $a: not one of pkgsrc's packages" >&2; exit 1; }
    full=$(sed -n 's/^@name //p' "$t/+CONTENTS" | head -1)
    name=${full%-*} version=${full##*-}
    arch=$(sed -n 's/^MACHINE_ARCH=//p' "$t/+BUILD_INFO" | head -1)
    license=$(sed -n 's/^LICENSE=//p' "$t/+BUILD_INFO" | head -1)
    comment=$(head -1 "$t/+COMMENT")
    deps=$(sed -n 's/^@pkgdep //p' "$t/+CONTENTS" | sed 's/[<>=].*//; s/-\[.*//; s/-[0-9][^-]*{.*//; s/^{\([^,}]*\).*/\1/' | sort -u | tr '\n' ' ')
    progs=$(grep '^bin/[^/]*$' "$t/+CONTENTS" | sed 's|^bin/||' | tr '\n' ' ')
    [ -n "$name" ] && [ -n "$arch" ] || { echo "pkg-build-pkgsrc.sh: $a: no @name or MACHINE_ARCH" >&2; exit 1; }
    hash=$(b2sum -l 256 "$a" | cut -d' ' -f1)
    file=$name-$version-$arch-$(printf %.12s "$hash").tgz
    cp "$a" "$out/pkgsrc/$file"
    size=$(stat -c %s "$a")
    mkdir -p "$t/by/$name"
    printf '       "%s": {"url": "%s", "size": %s, "blake2b-256": "%s", "compression": "gzip"}' \
        "$arch" "$(json "$url$file")" "$size" "$hash" > "$t/by/$name/$arch"
    printf '    {"name": "%s", "version": "%s", "description": "%s",\n     "license": "%s", "kind": "pkgsrc", "mynos": "", "category": "",\n     "generation": "%s", "min_mynos": "",\n     "depends": [%s], "programs": [%s],\n     "archives": {\n' \
        "$(json "$name")" "$(json "$version")" "$(json "$comment")" "$(json "$license")" \
        "$generation" "$(jlist "$deps")" "$(jlist "$progs")" > "$t/by/$name/.head"
    rm -f "$t/+CONTENTS" "$t/+COMMENT" "$t/+BUILD_INFO"
done
entries=
for d in "$t"/by/*/; do
    e=$(cat "$d/.head"; sep=; for f in "$d"*; do printf '%s' "$sep"; cat "$f"; sep=',
'; done; printf '\n     }}')
    entries=${entries:+$entries,
}$e
done
printf '[\n%s\n]\n' "$entries" > "$out/pkgsrc.json"
index=$out/index-$generation.json
if [ ! -f "$index" ]; then
    printf '{\n  "format": 2,\n  "generation": "%s",\n  "categories": [\n  ],\n  "packages": [\n%s\n  ]\n}\n' "$generation" "$entries" > "$index"
else
    # (before the packages' closing bracket, a comma after the last one if
    # there is one)
    printf '%s\n' "$entries" > "$t/entries"
    awk -v f="$t/entries" '{ l[NR] = $0 } END {
        for (i = NR; i > 0 && l[i] != "  ]"; i--) ; last = i
        for (j = 1; j < last - 1; j++) print l[j]
        if (last > 1) print (l[last - 1] ~ /\[$/ ? l[last - 1] : l[last - 1] ",")
        while ((getline e < f) > 0) print e
        for (j = last; j <= NR; j++) print l[j] }' "$index" > "$t/index" && cp "$t/index" "$index"
fi
echo "pkg-build-pkgsrc.sh: $# archives, $(ls "$t/by" | wc -l) packages into $index"
