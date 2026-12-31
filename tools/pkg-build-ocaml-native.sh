#!/bin/sh
# A bytecode package (tools/pkg-build.sh) as a native package
# (doc/decisions/binary-packages.md): its archive in tmp/packages
# unpacked, the sources it carries (src/) compiled to native code by the
# ocamlopt for MyNOS (tools/ocamlopt-mynos.sh, MYNOS_OCAMLOPT: the
# dev-aarch64 container's cross one, AArch64, the Raspberry Pis; the
# dev-x86_64 container's, x86-64), its data and documentation kept where
# they were, the same version. A source with a file for each word size
# (VARIANTS: argb.ml from argb_32.ml or argb_64.ml) gets the one of the
# compiler's word size: 64 bits, or 32 on the i386 (the dev container's
# ocamlopt, the i386 strand: tools/containers/dev/ocaml-i386). pkg on an AArch64 MyNOS installs it in place of
# the bytecode one (Pkgdb: a native package of this processor takes the
# place of the bytecode package of its name); the other processors keep
# the bytecode. What pkg optimize does on a Pi with TOOLCHAIN=1, done
# once, on the host.
#
# Usage, in the dev-aarch64 container, in build/aarch64/tree (or
# dev-x86_64's, in build/x86_64/tree):
#   tools/pkg-build-ocaml-native.sh OUTDIR NAME...
# (OUTDIR/native/*.tar.gz, OUTDIR/native.json: tools/pkg-publish.sh
# CLONE OUTDIR publishes them). NATIVE_EXTRA in its spec: files for this
# processor only, SOURCE:PATH, SOURCE in this tree (a tree is one
# processor's: Euterpe's plugin hosts, ports/clap/claphost and
# ports/lv2/lv2host, built there by ports/clap/build.sh and
# ports/lv2/build.sh). The program finds its files as its
# bytecode did (beside it, else in /usr/local/pkg/NAME): installed in
# /usr/local/pkg/NAME/bin, it finds them in /usr/local/pkg/NAME. Its commands are
# given the script's path, as the bytecode's were (SCRIPT_COMMANDS: #!).
set -eu
out=${1:?usage: tools/pkg-build-ocaml-native.sh OUTDIR NAME...}
shift
cd "$(dirname "$0")/.."
root=$(pwd)
: "${MYNOS_OCAMLOPT:?no cross ocamlopt here: run in the dev-aarch64 container}"
[ -f tmp/packages/index.json ] || { echo "pkg-build-ocaml-native: no tmp/packages (tools/build-all.sh)" >&2; exit 1; }
stage=$root/tmp/pkg-ocaml-native
wsize=$("$MYNOS_OCAMLOPT" -config-var word_size)
rm -rf "$stage"; mkdir -p "$stage"
specs=
for name in "$@"; do
    archive=$(python3 -c 'import json, sys
for p in json.load(open("tmp/packages/index.json"))["packages"]:
    if p["name"] == sys.argv[1]: print(p["archive"])' "$name")
    [ -n "$archive" ] || { echo "pkg-build-ocaml-native: no package $name in tmp/packages" >&2; exit 1; }
    st=$stage/$name
    mkdir -p "$st"
    tar -xf "tmp/packages/$archive" -C "$st"
    # what its package.json says, as shell assignments
    eval "$(python3 - "$st/package.json" <<'PY'
import json, shlex, sys
m = json.load(open(sys.argv[1]))
progs = [p["program"] + ":" + ",".join(p["sources"]) for p in m.get("programs", [])]
run = m.get("run", [])
if run and run[0].endswith(".byte"):
    run = ["bin/" + run[0][:-5]] + run[1:]
for k, v in (("VERSION", m["version"]), ("DESCRIPTION", m["description"]),
             ("LICENSE", m["license"]), ("PROGS", " ".join(progs)),
             ("LIBS", " ".join(m.get("libraries", []))),
             ("COMMANDS", " ".join(m.get("commands", []))),
             ("DEPENDS", " ".join(m.get("depends", []))),
             ("RUN", " ".join(run)), ("HASDOC", "yes" if m.get("doc") else ""),
             ("VARIANTS", " ".join(m.get("variants", [])))):
    print("%s=%s" % (k, shlex.quote(v)))
PY
)"
    [ -n "$PROGS" ] || { echo "pkg-build-ocaml-native: $name: no program" >&2; exit 1; }
    # its category: its spec's (the index's only, not in its archive)
    [ -f "packages/$name/spec" ] || { echo "pkg-build-ocaml-native: $name: no packages/$name/spec" >&2; exit 1; }
    CATEGORY=$(CATEGORY=; . "./packages/$name/spec"; printf '%s' "$CATEGORY")
    # the oldest MyNOS it runs on: its spec's, unless the generation is newer
    MIN_MYNOS=$(MIN_MYNOS=; . "./packages/$name/spec"; printf '%s' "$MIN_MYNOS")
    if [ -n "$MIN_MYNOS" ]; then
        MIN_MYNOS=$(. tools/pkg-generation.sh; printf '%s\n%s\n' "$MIN_MYNOS" "$generation" | sort -V | tail -n 1)
    fi
    # mynos-lib's modules linked into the native build only (NATIVE_LINKS:
    # their primitives the tree's, not in the bytecode's PRIMITIVES list;
    # e.g. caps and display_buffers, mynos-b9xa): compiled from the tree,
    # before the package's own sources, in its src/ (each the others'
    # interfaces from there), and taken out of it after
    NATIVE_LINKS=$(NATIVE_LINKS=; . "./packages/$name/spec"; printf '%s' "$NATIVE_LINKS")
    # ocamlopt's own flags for it (NATIVE_FLAGS: e.g. -inline 200, its
    # inner loops' helpers inlined, their floats not boxed; Euterpe's,
    # mynos-dchy.33)
    NATIVE_FLAGS=$(NATIVE_FLAGS=; . "./packages/$name/spec"; printf '%s' "$NATIVE_FLAGS")
    nlinks=
    for m in $NATIVE_LINKS; do
        [ -f "mynos-lib/ocaml/$m.ml" ] || { echo "pkg-build-ocaml-native: $name: NATIVE_LINKS: no mynos-lib/ocaml/$m.ml" >&2; exit 1; }
        [ -e "$st/src/$m.ml" ] && { echo "pkg-build-ocaml-native: $name: NATIVE_LINKS: $m.ml is one of its own sources" >&2; exit 1; }
        cp "mynos-lib/ocaml/$m.ml" "$st/src/" && nlinks="$nlinks $m.ml"
    done
    incs= cmxas=
    for l in $LIBS; do
        case $l in
            unix) incs="$incs -I +unix"; cmxas="$cmxas unix.cmxa" ;;
            threads) incs="$incs -I +unix -I +threads"; cmxas="$cmxas unix.cmxa threads.cmxa" ;;
            str) incs="$incs -I +str"; cmxas="$cmxas str.cmxa" ;;
            num|nums) cmxas="$cmxas nums.cmxa" ;;
            graphics) incs="$incs -I $root/graphics"; cmxas="$cmxas graphics.cmxa" ;;
            *) echo "pkg-build-ocaml-native: $name: unknown library $l" >&2; exit 1 ;;
        esac
    done
    # (each variant its file of the compiler's word size, as pkg optimize
    # chooses them)
    for v in $VARIANTS; do
        [ -f "$st/src/${v%.ml}_$wsize.ml" ] || { echo "pkg-build-ocaml-native: $name: no ${v%.ml}_$wsize.ml among its sources" >&2; exit 1; }
        cp "$st/src/${v%.ml}_$wsize.ml" "$st/src/$v"
    done
    bins= first=
    mkdir -p "$st/bin"
    for ps in $PROGS; do
        p=${ps%%:*} srcs=$(echo "${ps#*:}" | tr , ' ')
        prog=${p%.byte}
        (cd "$st/src" && "$root/tools/ocamlopt-mynos.sh" $NATIVE_FLAGS $incs mynos.cmxa $cmxas $nlinks $srcs -o "../bin/$prog" &&
         rm -f ./*.cm[iox] ./*.o)
        rm -f "$st/$p"
        first=${first:-$prog}
    done
    for m in $NATIVE_LINKS; do rm -f "$st/src/$m.ml"; done
    # its files for this processor (NATIVE_EXTRA): this tree's
    NATIVE_EXTRA=$(NATIVE_EXTRA=; . "./packages/$name/spec"; printf '%s' "$NATIVE_EXTRA")
    for f in $NATIVE_EXTRA; do
        src=${f%%:*} dst=${f#*:}
        [ -f "$root/$src" ] || { echo "pkg-build-ocaml-native: $name: no $src (NATIVE_EXTRA)" >&2; exit 1; }
        mkdir -p "$st/$(dirname "$dst")" && cp "$root/$src" "$st/$dst"
    done
    rm -f "$st/package.json"
    # its commands: the program, or (several commands) the program given
    # each script's path
    if [ -n "$COMMANDS" ]; then
        for c in $COMMANDS; do bins="${bins:+$bins }$c:bin/$first"; done
        script=$COMMANDS
    else
        bins="$first:bin/$first" script=
    fi
    files=$(cd "$st" && find . -type f | sed 's#^\./##' | sort | while read -r f; do printf '%s ' "$st/$f:$f"; done)
    {
        printf 'CATEGORY=%s\nMIN_MYNOS=%s\n' "$CATEGORY" "$MIN_MYNOS"
        printf 'NAME=%s\nVERSION=%s\nDESCRIPTION=%s\nLICENSE=%s\n' "$name" \
            "$(printf '%s' "$VERSION" | sed "s/'/'\\\\''/g;s/^/'/;s/\$/'/")" \
            "$(printf '%s' "$DESCRIPTION" | sed "s/'/'\\\\''/g;s/^/'/;s/\$/'/")" \
            "$(printf '%s' "$LICENSE" | sed "s/'/'\\\\''/g;s/^/'/;s/\$/'/")"
        printf "FILES='%s'\nBINARIES='%s'\nSCRIPT_COMMANDS='%s'\nRUN='%s'\nDEPENDS='%s'\n" \
            "$files" "$bins" "$script" "$RUN" "$DEPENDS"
        [ -n "$HASDOC" ] && printf "DOC='%s'\n" "$st/README.md"
        printf "SOURCE='Its OCaml sources are in src/ (packages/%s in MyNOS: https://github.com/ctrl-z-bg/mynos), compiled to native code by OCaml'\"'\"'s ocamlopt (tools/pkg-build-ocaml-native.sh)'\n" "$name"
    } > "$stage/$name.spec"
    specs="$specs $stage/$name.spec"
done
# (pkg-build-native.sh sources specs by a path from the tree's root)
rel=
for s in $specs; do rel="$rel ${s#$root/}"; done
tools/pkg-build-native.sh "$out" $rel
