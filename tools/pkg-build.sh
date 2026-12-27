#!/bin/sh
# Build the packages of packages/*/spec into OUTDIR (mynos-vcd,
# doc/decisions/packages.md): OUTDIR/index.json and
# OUTDIR/packages/NAME-VERSION-HASH.tar (HASH: the first 12 hexadecimal
# digits of its BLAKE2b-256: a new archive is a new name, which no cache
# of raw.githubusercontent.com has served before; tools/pkg-publish.sh
# keeps the previous index's archives, so that a cached index finds its
# own), the layout of the packages'
# repository (ctrl-z-bg/mynos-packages), which pkg reads.
#
# Usage: tools/pkg-build.sh OUTDIR     (in the dev container:
#        tools/build-all.sh builds them into tmp/packages)
#
# A spec (shell assignments) names: NAME, VERSION, DESCRIPTION, LICENSE;
# CATEGORY, one of packages/categories's (mynos-944j: in the index only,
# never in package.json, so that the archives stay as they were); LIBRARIES (graphics unix threads str num); LAYERS=1,
# displayd's buffers and layers linked where the primitives built against
# have the runtime's capabilities (mynos-zkyj: not in package.json); SRC, the directory of the
# sources, and SOURCES, in the order to compile them: its program,
# NAME.byte (without SOURCES: a package of data); COMMANDS, if the
# program is several commands: pkg makes each a script that runs the
# program, which tells them apart by the script's name (package utils);
# DEPENDS, the packages it needs; DEPENDS_i386 (_x86_64, _aarch64),
# those it needs on that processor only ("machine_depends"; mynos-dchy.34);
# SERVICES, one per line, "NAME.byte ARGS",
# started by init at each boot and supervised; MANUAL_SERVICES, one per
# line, "NAME NAME.byte ARGS", the same but off at boot unless turned on
# (service on NAME; doc/decisions/service-management.md); ON_INSTALL and ON_REMOVE,
# scripts of sh's (files) that pkg runs when it is installed and removed,
# in the package as install.sh and remove.sh
# (doc/decisions/package-services.md); RUN,
# the window the Packages window starts, and its arguments; DOC, its
# documentation (a file, kept as README.md); EXTRA, other files (its
# licence, data), each at the package's top, or where SOURCE:PATH says
# (third_party/glazx/glazx48.tap:games/glazx.tap); GENERATE, a script
# (sh, from the tree's top) run first that makes files EXTRA names (zeta's
# games built: packages/zeta/games.sh); without a LICENSE
# among them, the text of LICENSE's (MIT: packages/LICENSE; GPL:
# COPYING; CC-BY: doc/LICENSE) goes in as LICENSE; PRIMITIVES=tree, a
# package that needs this tree's runtime primitives (linked against them,
# not 1.0.1's: it starts only on a MyNOS as new); PRIMITIVES=2.0, one that
# needs MyNOS 2.0.1's (tools/primitives-2.0.txt: its runtime's list; a
# bytecode file names every primitive of the list it was linked with, and
# this tree's has some 2.0.1 lacks, Cpus's and init's ACPI table: Ariadne
# 0.11 linked with it would not start there); WORD_SIZE=64,
# a package whose code needs 63-bit integers (Ariadne's 32-bit colours
# and hashes): not built where OCaml's int has 31 bits (the i386), and
# marked so ("word_size": 64) in its package.json and the index, where a
# pkg on a 32-bit MyNOS leaves it out. VARIANTS (argb.ml sha1.ml):
# sources with a file for each word size, SRC/argb_32.ml and
# SRC/argb_64.ml, both in src/ beside the one compiled here (argb.ml, the
# build's); "variants" and "word_size" (its bytecode's, this OCaml's) in
# its package.json and the index: a pkg of another word size compiles the
# sources, each variant its own word size's (mynos-nqm5), an older one on
# the i386 leaves it out (Ariadne's). MIN_MYNOS=2.0.2: the oldest MyNOS it
# runs on (in the index only, as CATEGORY), where an older one's pkg refuses
# it, if it is dbdc045c's or later (those before do not know the field).
#
# OUTDIR/docs/NAME.md is a package's DOC, for the repository's page; a
# package with pictures (SRC/images, made by tools/pkg-shots.sh) has a
# folder instead, OUTDIR/docs/NAME/README.md and its images/, which the
# README names as images/FILE.png. The archive has the text only (MyNOS's
# Markdown viewer leaves pictures out).
#
# A package's archive holds package.json (name, version, programs, the
# sources of each in the order to compile them, libraries, depends, run,
# doc), the programs as bytecode, built against this tree's runtime and
# libraries, their sources in src/, the documentation, the extra files.
# "program" and "sources" repeat the first program's, for the pkg of
# 2026-11-20, which knew no other fields. The archives are made the same way each time
# (names sorted, owner 0, date 0), so a package that did not change keeps
# its hash.
set -eu
out=${1:?usage: tools/pkg-build.sh OUTDIR}
cd "$(dirname "$0")/.."
root=$(pwd)
# OUTDIR/packages holds only the archives of the specs: a package removed
# or renamed leaves no archive behind
mkdir -p "$out/packages" "$out/docs"
# the previous archives, aside: a package built again the same, but on
# another MyNOS (its "mynos" field, the commit), keeps its old archive, so
# that its hash does not change and pkg upgrade (PKG=local) leaves it
stage=$root/tmp/pkg-stage
prev=$root/tmp/pkg-prev
rm -rf "$prev"; mkdir -p "$prev"
for f in "$out"/packages/*.tar; do [ -f "$f" ] && mv "$f" "$prev/"; done
rm -rf "$out"/docs/*
out=$(cd "$out" && pwd)
mynos=$(cat VERSION 2>/dev/null || echo unknown)
. tools/pkg-generation.sh
# the generation of the hierarchy without /disk (mynos-ewyy.10), and
# whether version A is B or later
layout=2.1
version_ge() { [ "$(printf '%s\n%s\n' "$2" "$1" | sort -V | head -n 1)" = "$2" ]; }

json() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
jlist() {
    sep=
    for x in $1; do printf '%s"%s"' "$sep" "$(json "$x")"; sep=', '; done
}
# the categories (packages/categories): the index's "categories", and
# each spec's CATEGORY one of them
categories=$(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' packages/categories)
cjson=$(printf '%s\n' "$categories" | while read -r n t; do
    printf '    {"name": "%s", "title": "%s"},\n' "$(json "$n")" "$(json "$t")"; done | sed '$ s/,$//')

entries=
for spec in packages/*/spec; do
    NAME= VERSION= DESCRIPTION= LICENSE= LIBRARIES= SRC= SOURCES= EXTRA= LAYERS=
    COMMANDS= DEPENDS= DEPENDS_i386= DEPENDS_x86_64= DEPENDS_aarch64= RUN= DOC= PRIMITIVES= WORD_SIZE= VARIANTS= CATEGORY=
    SERVICES= MANUAL_SERVICES= PROVIDES= ON_INSTALL= ON_REMOVE= MIN_MYNOS= GENERATE=
    . "./$spec"
    [ -z "$MIN_MYNOS" ] || is_version "$MIN_MYNOS" ||
        { echo "pkg-build: $NAME: MIN_MYNOS '$MIN_MYNOS' is not a version (2.0.2)" >&2; exit 1; }
    # from generation 2.1 on (the hierarchy of mynos-ewyy.2: no /disk) a
    # package built here is for 2.1 or later: MIN_MYNOS raised to it (its
    # paths are the new ones; pkg-publish.sh keeps it out of 2.0's index,
    # and a package without it out of 2.1's; mynos-ewyy.10)
    if version_ge "$generation" "$layout" &&
       ! { [ -n "$MIN_MYNOS" ] && version_ge "$MIN_MYNOS" "$layout"; }; then
        MIN_MYNOS=$layout
    fi
    printf '%s\n' "$categories" | cut -d' ' -f1 | grep -qxF "$CATEGORY" ||
        { echo "pkg-build: $NAME: CATEGORY '$CATEGORY' is not in packages/categories" >&2; exit 1; }
    if [ -n "$WORD_SIZE" ] && [ "$(ocamlc -config-var word_size)" -lt "$WORD_SIZE" ]; then
        echo "pkg-build: $NAME: needs a $WORD_SIZE-bit OCaml, not built here"
        continue
    fi
    d=$stage/$NAME
    rm -rf "$d"; mkdir -p "$d/src"
    # a source may be another package's (../view/png.ml): kept by its name
    # (a variant not generated in SRC: this OCaml's word size's file)
    for f in $SOURCES; do
        case " $VARIANTS " in
            *" $f "*) [ -e "$SRC/$f" ] || { cp "$SRC/${f%.ml}_$(ocamlc -config-var word_size).ml" "$d/src/$f"; continue; } ;;
        esac
        cp "$SRC/$f" "$d/src/"
    done
    for v in $VARIANTS; do cp "$SRC/${v%.ml}_32.ml" "$SRC/${v%.ml}_64.ml" "$d/src/"; done
    # (a processor's own dependencies, DEPENDS_i386 and so on: "machine_depends")
    mdeps=
    for m in i386 x86_64 aarch64; do
        eval "md=\$DEPENDS_$m"
        [ -n "$md" ] && mdeps="${mdeps:+$mdeps, }\"$m\": [$(jlist "$md")]"
    done
    [ -n "$mdeps" ] && mdeps=" \"machine_depends\": {$mdeps},"
    mdeps=${mdeps%,}
    # (the word size: its bytecode's, with variants; the least it needs, else)
    ws=$WORD_SIZE
    [ -n "$VARIANTS" ] && ws=$(ocamlc -config-var word_size)
    names_only=$(for f in $SOURCES; do basename "$f"; done | tr '\n' ' ')
    if [ -n "$GENERATE" ]; then
        sh "$GENERATE" || { echo "pkg-build: $NAME: $GENERATE failed" >&2; exit 1; }
    fi
    for f in $EXTRA; do
        case $f in
            *:*) mkdir -p "$d/$(dirname "${f#*:}")"; cp "${f%%:*}" "$d/${f#*:}" ;;
            *) cp -r "$f" "$d/" ;;
        esac
    done
    # its licence's text, unless EXTRA brought one (a third party's):
    # COPYING says what has which licence
    if [ ! -e "$d/LICENSE" ]; then
        case $LICENSE in
            MIT*) cp packages/LICENSE "$d/LICENSE" ;;
            GPL*) cp COPYING "$d/LICENSE" ;;
            CC-BY*) cp doc/LICENSE "$d/LICENSE" ;;
        esac
    fi
    # its documentation: in the archive, and beside the index (the
    # repository's page links it)
    if [ -n "$DOC" ]; then
        cp "$DOC" "$d/README.md"
        if [ -d "$SRC/images" ]; then
            mkdir -p "$out/docs/$NAME/images"
            cp "$DOC" "$out/docs/$NAME/README.md"
            cp "$SRC"/images/*.png "$out/docs/$NAME/images/"
        else
            cp "$DOC" "$out/docs/$NAME.md"
        fi
    fi
    [ -z "$SOURCES" ] && rmdir "$d/src"
    # its services and scripts: in package.json only if it has some (the
    # others' archives stay as they were)
    . tools/pkg-services.sh
    # the programs: NAME:SOURCES... (one, today)
    progs=
    [ -n "$SOURCES" ] && progs="$NAME:$(echo $names_only | tr ' ' ,)"
    incs= cmas=
    for l in $LIBRARIES; do
        case $l in
            graphics) incs="$incs -I $root/graphics"; cmas="$cmas graphics.cma" ;;
            unix) incs="$incs -I +unix"; cmas="$cmas unix.cma" ;;
            threads) incs="$incs -I +unix -I +threads"; cmas="$cmas unix.cma threads.cma" ;;
            str) incs="$incs -I +str"; cmas="$cmas str.cma" ;;
            num|nums) incs="$incs -I $root/third_party/num"; cmas="$cmas nums.cma" ;;
            *) echo "pkg-build: $NAME: unknown library $l" >&2; exit 1 ;;
        esac
    done
    # in src, as pkg compiles them: the package's modules come first.
    # Linked against MyNOS 1.0.1's primitives (tools/primitives-1.0.txt,
    # its runtime's list, the same on v1.x), not this tree's: a bytecode
    # file names every primitive of the modules it links, and the runtime
    # refuses to start it without one, so a package built here must not
    # need a primitive 1.0.1 lacks (2026-11-28: Mynos.machine's did, and
    # bench 1.1, manual 1.4, msx 2.2 would not start there). ocamlc
    # stops, naming it.
    pjson= names=
    for ps in $progs; do
        p=${ps%%:*} srcs=$(echo "${ps#*:}" | tr , ' ')
        prims=$root/tools/primitives-1.0.txt
        [ "$PRIMITIVES" = 2.0 ] && prims=$root/tools/primitives-2.0.txt
        [ "$PRIMITIVES" = tree ] && prims=$root/mynos-runtime/primitives
        # LAYERS=1 (a spec's, mynos-zkyj): displayd's buffers and layers
        # (Display_buffers, through Caps: the runtime's capabilities),
        # linked where the primitives built against have the capabilities
        # (a release after 2.0, the tree's own); else as before, the
        # program drawing its window itself. Not in package.json: a
        # device's pkg optimize links what it knows
        layers=
        [ -n "$LAYERS" ] && grep -q caml_mynos_has_primitive "$prims" 2>/dev/null && layers="caps.cmo display_buffers.cmo"
        (cd "$d/src" &&
         ocamlc -use-prims "$prims" -I "$root/mynos-lib/ocaml" \
             $incs -noautolink mynos.cma $cmas $layers -o "../$p.byte" $srcs &&
         rm -f ./*.cm[io])
        pjson=${pjson:+$pjson,
}"    {\"program\": \"$(json "$p").byte\", \"sources\": [$(jlist "$srcs")]}"
        names="$names $p"
    done
    run=
    [ -n "$RUN" ] && run=$(set -- $RUN; first=$1; shift; jlist "$first.byte $*")
    cat > "$d/package.json" <<JSON
{
  "name": "$(json "$NAME")",
  "version": "$(json "$VERSION")",
  "description": "$(json "$DESCRIPTION")",
  "license": "$(json "$LICENSE")",
  "programs": [
$pjson
  ],$( [ -n "$SOURCES" ] && printf '\n  "program": "%s.byte",\n  "sources": [%s],' "$(json "$NAME")" "$(jlist "$names_only")" )
  "libraries": [$(jlist "$LIBRARIES")],
  "commands": [$(jlist "$COMMANDS")],
  "depends": [$(jlist "$DEPENDS")],$( [ -n "$mdeps" ] && printf '\n %s,' "$mdeps" )
  "run": [$run],$( [ -n "$DOC" ] && printf '\n  "doc": "README.md",' )$( [ -n "$ws" ] && printf '\n  "word_size": %s,' "$ws" )$( [ -n "$VARIANTS" ] && printf '\n  "variants": [%s],' "$(jlist "$VARIANTS")" )$( [ -n "$svcs" ] && printf '\n  "services": [%s],' "$svcs" )$provides$scripts
  "mynos": "$(json "$mynos")"
}
JSON
    tar --format=ustar --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime=@0 -cf "$out/packages/.building.tar" -C "$d" .
    # the same as the previous archive of this version but for its
    # "mynos": that archive, and its "mynos"
    pkg_mynos=$mynos
    for old in "$prev/$NAME-$VERSION"-*.tar; do
        [ -f "$old" ] || continue
        o=$stage/.old
        rm -rf "$o"; mkdir -p "$o"; tar -xf "$old" -C "$o"
        same=yes
        [ "$(cd "$o" && find . -type f | sort)" = "$(cd "$d" && find . -type f | sort)" ] || same=
        if [ -n "$same" ]; then
            for f in $(cd "$d" && find . -type f ! -name package.json); do
                cmp -s "$o/$f" "$d/$f" || { same=; break; }
            done
        fi
        [ -n "$same" ] &&
            [ "$(sed '/"mynos":/d' "$o/package.json")" != "$(sed '/"mynos":/d' "$d/package.json")" ] && same=
        if [ -n "$same" ]; then
            cp "$old" "$out/packages/.building.tar"
            pkg_mynos=$(sed -n 's/^ *"mynos": "\(.*\)"$/\1/p' "$o/package.json")
        fi
        rm -rf "$o"
    done
    size=$(wc -c < "$out/packages/.building.tar" | tr -d ' ')
    hash=$(b2sum -l 256 "$out/packages/.building.tar" | cut -d' ' -f1)
    tar=packages/$NAME-$VERSION-$(printf '%s' "$hash" | cut -c1-12).tar
    mv "$out/packages/.building.tar" "$out/$tar"
    entry=$(printf '    {"name": "%s", "version": "%s", "description": "%s",\n     "license": "%s", "archive": "%s", "size": %s,\n     "blake2b-256": "%s", "mynos": "%s", "category": "%s",\n     "depends": [%s], "programs": [%s]%s}' \
        "$(json "$NAME")" "$(json "$VERSION")" "$(json "$DESCRIPTION")" \
        "$(json "$LICENSE")" "$tar" "$size" "$hash" "$(json "$pkg_mynos")" "$(json "$CATEGORY")" \
        "$(jlist "$DEPENDS")" "$(jlist "${COMMANDS:-$names}")" \
        "$( [ -n "$mdeps" ] && printf ',%s' "$mdeps" )$( [ -n "$ws" ] && printf ', "word_size": %s' "$ws" )$( [ -n "$VARIANTS" ] && printf ', "variants": [%s]' "$(jlist "$VARIANTS")" )$( [ -n "$MIN_MYNOS" ] && printf ', "min_mynos": "%s"' "$MIN_MYNOS" )")
    entries=${entries:+$entries,
}$entry
    echo "pkg-build: $tar, $size bytes"
done
rm -rf "$stage" "$prev"
# (the categories before the packages: tools/pkg-build-native.sh takes
# the packages' lines from "packages": [ to the next "  ]")
printf '{\n  "format": 1,\n  "categories": [\n%s\n  ],\n  "packages": [\n%s\n  ]\n}\n' \
    "$cjson" "$entries" > "$out/index.json"
