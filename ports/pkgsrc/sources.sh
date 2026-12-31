#!/bin/sh
# Where the sources of pkgsrc's packages are, what their licences ask of a
# binary (mynos-7wqy.48; doc/decisions/binary-packages.md, choice 8, as a
# native package's SOURCES.txt): for each archive, pkgsrc's branch and the
# package's folder in it (its Makefile, distinfo and patches), its distfiles
# with their SHA512 and where pkgsrc fetches them, and MyNOS's changes
# (ports/pkgsrc at the commit of the tree in /mynos). A package of MyNOS's
# own (ports/pkgsrc/pkgs: devel/sdl2-compat) says so.
#
# Usage, in the container of the trial (/t: pkgsrc in /t/pkgsrc; /mynos:
# MyNOS's tree), beside tools/pkg-build-pkgsrc.sh's OUTDIR:
#   MYNOS_COMMIT=$(git rev-parse HEAD) sh /mynos/ports/pkgsrc/sources.sh OUTDIR ARCHIVE.tgz...
# (MYNOS_COMMIT: the container has no git)
# OUTDIR/pkgsrc/SOURCES.txt: a section for each package, "== NAME-VERSION"
# its first line; a package given again replaces its section.
# tools/pkg-publish.sh (PKGSRC) publishes it beside pkg_summary.gz.
set -eu
out=$1; shift
P=${PKGSRCDIR:-/t/pkgsrc}
M=${MYNOSDIR:-/mynos}
mkdir -p "$out/pkgsrc"
S=$out/pkgsrc/SOURCES.txt
branch=$(sed -n 's/^T//p' "$P/CVS/Tag" 2>/dev/null | head -1); branch=${branch:-pkgsrc-current}
commit=${MYNOS_COMMIT:-$(git -C "$M" rev-parse HEAD 2>/dev/null || echo unknown)}
mynos="ports/pkgsrc (pkgsrc.patch, localpatches.sh, mk.conf.mynos or, built inside MyNOX, mk.conf.native, mk/, pkgs/) of MyNOS, https://github.com/ctrl-z-bg/mynos, commit $commit"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir "$t/sec"
for a; do
    tar -xzf "$a" -C "$t" +CONTENTS +BUILD_INFO 2>/dev/null ||
        { echo "sources.sh: $a: not one of pkgsrc's packages" >&2; exit 1; }
    full=$(sed -n 's/^@name //p' "$t/+CONTENTS" | head -1); name=${full%-*}
    path=$(sed -n 's/^PKGPATH=//p' "$t/+BUILD_INFO" | head -1)
    licence=$(sed -n 's/^LICENSE=//p' "$t/+BUILD_INFO" | head -1)
    d=$P/$path
    [ -n "$licence" ] || licence=$( (cd "$d" && bmake show-var VARNAME=LICENSE) 2>/dev/null || true)
    # (where pkgsrc says none: read from the package's own sources)
    if [ -z "$licence" ]; then
        case $path in
            x11/libICE|x11/libSM|x11/libXaw|x11/libXdmcp|x11/libXext|x11/libXmu|x11/libXpm)
                licence="X11's, as MIT's (from its COPYING: pkgsrc says none)" ;;
            multimedia/libmpeg2) licence="gnu-gpl-v2 or later (from its COPYING and its files' headers: pkgsrc says none)" ;;
        esac
    fi
    {
        echo "== $full ($path; licence: ${licence:-not said})"
        if [ -d "$M/ports/pkgsrc/pkgs/$path" ]; then
            echo "a package of MyNOS's own: ports/pkgsrc/pkgs/$path, copied into pkgsrc's tree"
        else
            echo "pkgsrc $branch, $path: its Makefile, distinfo and patches (https://cdn.netbsd.org/pub/pkgsrc/$branch/pkgsrc.tar.xz, or anoncvs: checkout -r $branch pkgsrc/$path)"
        fi
        # (each distfile: where pkgsrc fetches it, its SHA512; none: the
        # sources are the folder's own files)
        v() { (cd "$d" && bmake show-var VARNAME="$1" 2>/dev/null) || true; }
        files=$(v DISTFILES) info=$(v DISTINFO_FILE) master=$(v MASTER_SITES) sub=$(v DIST_SUBDIR)
        [ -n "$files" ] || echo "  its sources: the folder's own files (files/)"
        # (and the upstream patches pkgsrc applies, PATCHFILES: bash's
        # bash53-001...; a file's sites: the first one said)
        patches=$(v PATCHFILES) psites=$(v PATCH_SITES)
        for f in $files $patches; do
            site=$(v "SITES.$f")
            case " $patches " in *" $f "*) def=$psites what=" (a patch)" ;; *) def=$master what= ;; esac
            [ -n "$site" ] || site=$def
            site=${site%% *}
            # (a site "-URL": the whole URL, the file renamed so; distinfo
            # names it in its DIST_SUBDIR)
            case $site in -*) url=${site#-} ;; *) url=$site$f ;; esac
            sum=$(awk -v f="(${sub:+$sub/}$f)" '$1 == "SHA512" && $2 == f { print $4 }' "$info" 2>/dev/null)
            echo "  $f$what: $url (sha512 ${sum:-not in distinfo})"
        done
        echo "MyNOS's changes: $mynos"
        echo
    } > "$t/sec/$name"
    rm -f "$t/+CONTENTS" "$t/+BUILD_INFO"
done
# (the sections of before, but those of the packages given again)
: > "$t/kept"
[ ! -f "$S" ] || awk -v d="$t/sec" 'BEGIN { RS = ""; ORS = "\n\n" } {
    n = $0; sub(/\n.*/, "", n); sub(/^== /, "", n); sub(/ .*/, "", n); sub(/-[^-]*$/, "", n)
    if (system("test -f \"" d "/" n "\"") != 0) print }' "$S" > "$t/kept"
cat "$t/kept" "$t"/sec/* > "$S"
echo "sources.sh: $(grep -c '^== ' "$S") packages in $S"
