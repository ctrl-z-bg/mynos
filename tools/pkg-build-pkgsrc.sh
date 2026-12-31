#!/bin/sh
# pkgsrc's binary packages into a repository of pkg's (mynos-7wqy.37,
# doc/decisions/pkgsrc.md): each .tgz copied as
# OUTDIR/pkgsrc/NAME-VERSION-ARCH-HASH.tgz (HASH: the first 12 hexadecimal
# digits of its BLAKE2b-256; PKGSRC_SUMMARY_ARCH's, below, as
# NAME-VERSION.tgz), and an entry for each package, "kind":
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
# MACHINE_ARCH and LICENSE; ports/pkgsrc/needs: MyNOS's own packages it
# needs too, in its "depends" (pkg_summary keeps pkgsrc's @pkgdep only).
#
# And pkgsrc's own index of the repository, OUTDIR/pkgsrc/pkg_summary.gz
# (pkg_summary(5), what pkgin reads; mynos-bn2u.1): an entry for each
# archive of PKGSRC_SUMMARY_ARCH (default x86_64: pkgin is for MyNOX), the
# fields pkg_info -X gives, FILE_NAME the archive's name here (NAME-VERSION.tgz:
# pkgin reads no FILE_NAME and fetches that name). An entry of a
# package given again replaces the one before; pkg_summary beside it is the
# same, uncompressed, and is read at the next run.
set -eu
out=$1; shift
cd "$(dirname "$0")/.."           # (the tree's root: pkg/pkgdb.ml's generation)
case $out in /*) ;; *) out=$OLDPWD/$out ;; esac
. tools/pkg-generation.sh
url=${PKGSRC_URL:-pkgsrc/}
sumarch=${PKGSRC_SUMMARY_ARCH:-x86_64}
mkdir -p "$out/pkgsrc"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
json() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
jlist() { sep=; for x in $1; do printf '%s"%s"' "$sep" "$(json "$x")"; sep=', '; done; }
for a in "$@"; do
    case $a in /*) ;; *) a=$OLDPWD/$a ;; esac
    tar -xzf "$a" -C "$t" +CONTENTS +COMMENT +BUILD_INFO 2>/dev/null || { echo "pkg-build-pkgsrc.sh: $a: not one of pkgsrc's packages" >&2; exit 1; }
    tar -xzf "$a" -C "$t" +DESC +SIZE_PKG 2>/dev/null || true
    full=$(sed -n 's/^@name //p' "$t/+CONTENTS" | head -1)
    name=${full%-*} version=${full##*-}
    arch=$(sed -n 's/^MACHINE_ARCH=//p' "$t/+BUILD_INFO" | head -1)
    license=$(sed -n 's/^LICENSE=//p' "$t/+BUILD_INFO" | head -1)
    # (its category, and pkgsrc's: ports/pkgsrc/categories, mynos-uu03)
    cats=$(tools/pkgsrc-category.sh "${full%-*}" "$(sed -n 's/^PKGPATH=//p' "$t/+BUILD_INFO" | head -1)") || exit 1
    # (the oldest system it runs on, if it needs one: ports/pkgsrc/levels)
    min=$(awk -v n="$name" '$1 == n { print $2 }' ports/pkgsrc/levels)
    comment=$(head -1 "$t/+COMMENT")
    # (and MyNOS's own packages it needs: ports/pkgsrc/needs)
    deps=$( { sed -n 's/^@pkgdep //p' "$t/+CONTENTS" | sed 's/[<>=].*//; s/-\[.*//; s/-[0-9][^-]*{.*//; s/^{\([^,}]*\).*/\1/'
              awk -v n="$name" '$1 == n { for (i = 2; i <= NF; i++) print $i }' ports/pkgsrc/needs; } | sort -u | tr '\n' ' ')
    progs=$(grep '^bin/[^/]*$' "$t/+CONTENTS" | sed 's|^bin/||' | tr '\n' ' ')
    [ -n "$name" ] && [ -n "$arch" ] || { echo "pkg-build-pkgsrc.sh: $a: no @name or MACHINE_ARCH" >&2; exit 1; }
    hash=$(b2sum -l 256 "$a" | cut -d' ' -f1)
    # (the summary's processor's archives as pkgsrc names them: pkgin fetches
    # REPOSITORY/NAME-VERSION.tgz and reads no FILE_NAME, mynos-bn2u.3)
    if [ "$arch" = "$sumarch" ]; then file=$name-$version.tgz
    else file=$name-$version-$arch-$(printf %.12s "$hash").tgz; fi
    cp "$a" "$out/pkgsrc/$file"
    size=$(stat -c %s "$a")
    room=$(tools/pkg-room.sh "$a")
    if [ "$arch" = "$sumarch" ]; then
        mkdir -p "$t/sum"
        {
            printf 'PKGNAME=%s\n' "$full"
            sed -n 's/^@pkgdep /DEPENDS=/p; s/^@pkgcfl /CONFLICTS=/p' "$t/+CONTENTS"
            printf 'COMMENT=%s\n' "$comment"
            [ ! -f "$t/+SIZE_PKG" ] || printf 'SIZE_PKG=%s\n' "$(cat "$t/+SIZE_PKG")"
            grep -E '^(BUILD_DATE|CATEGORIES|HOMEPAGE|LICENSE|MACHINE_ARCH|OPSYS|OS_VERSION|PKGPATH|PKGTOOLS_VERSION|PKG_OPTIONS|PREV_PKGPATH|PROVIDES|REQUIRES|SUPERSEDES)=' "$t/+BUILD_INFO" || true
            [ ! -f "$t/+DESC" ] || sed 's/^/DESCRIPTION=/' "$t/+DESC"
            printf 'FILE_NAME=%s\nFILE_SIZE=%s\n\n' "$file" "$size"
        } > "$t/sum/$name"
    fi
    mkdir -p "$t/by/$name"
    printf '       "%s": {"url": "%s", "size": %s, %s, "blake2b-256": "%s", "compression": "gzip"}' \
        "$arch" "$(json "$url$file")" "$size" "$room" "$hash" > "$t/by/$name/$arch"
    printf '    {"name": "%s", "version": "%s", "description": "%s",\n     "license": "%s", "kind": "pkgsrc", "mynos": "", "category": "%s", "pkgsrc_category": "%s",\n     "generation": "%s", "min_mynos": "%s",\n     "depends": [%s], "programs": [%s],\n     "archives": {\n' \
        "$(json "$name")" "$(json "$version")" "$(json "$comment")" "$(json "$license")" "${cats% *}" "${cats#* }" \
        "$generation" "$min" "$(jlist "$deps")" "$(jlist "$progs")" > "$t/by/$name/.head"
    rm -f "$t/+CONTENTS" "$t/+COMMENT" "$t/+BUILD_INFO" "$t/+DESC" "$t/+SIZE_PKG"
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
if [ -d "$t/sum" ]; then
    # (the entries of before, but those of the packages given again: an
    # entry is a paragraph, its first line PKGNAME=NAME-VERSION)
    s=$out/pkgsrc/pkg_summary
    : > "$t/kept"
    [ ! -f "$s" ] || awk -v d="$t/sum" 'BEGIN { RS = ""; ORS = "\n\n" } {
        n = $0; sub(/\n.*/, "", n); sub(/^PKGNAME=/, "", n); sub(/-[^-]*$/, "", n)
        if (system("test -f \"" d "/" n "\"") != 0) print }' "$s" > "$t/kept"
    cat "$t/kept" "$t"/sum/* > "$s"
    gzip -9n < "$s" > "$s.gz"
    echo "pkg-build-pkgsrc.sh: $(grep -c '^PKGNAME=' "$s") packages of $sumarch in $s.gz"
fi
echo "pkg-build-pkgsrc.sh: $# archives, $(ls "$t/by" | wc -l) packages into $index"
