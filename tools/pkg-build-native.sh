#!/bin/sh
# Build native packages (doc/decisions/binary-packages.md, mynos-6mlv):
# programs for one processor each (ELF), from a spec, into
# OUTDIR/native/NAME-VERSION-ARCH-HASH.tar.gz (HASH: the first 12
# hexadecimal digits of the archive's BLAKE2b-256), then the index of this
# tree's native generation (tools/pkg-generation.sh: OUTDIR/index-1.0.json
# for 1.0, index-2.0.json for 2.0; format 2): OUTDIR/index.json's packages
# (tools/pkg-build.sh, format 1, which MyNOS 1.0's pkg reads and which
# stays as it is), and these.
#
# Usage: tools/pkg-build-native.sh OUTDIR SPEC...
#   (tools/build-all.sh: tests/pkgnative/package, a test of pkg, into
#   tmp/packages; the ports' packages, ports/*/package, into
#   tmp/packages-native, for tools/pkg-publish.sh)
# NATIVE_URL: what an archive's "url" starts with (default "native/":
# relative to the repository, as the tests' server serves it; publishing
# gives the release's URL).
#
# A spec (shell assignments) names: NAME, VERSION (a port's: the version
# it was ported from, as its authors number it), DESCRIPTION, LICENSE;
# REVISION, a port's: MyNOS's changes to it, 1, 2... (none: 0), for the
# same VERSION (pkg upgrades to it: another archive);
# CATEGORY, one of packages/categories's (in the index only); ARCHS, the processors to build for (i386 x86_64 aarch64; without it, the
# one of the first binary, from its ELF header); FILES, the package's
# files, SOURCE:PATH ($ARCH in SOURCE stands for the processor:
# build/dosbox-$ARCH/stage/dosbox.elf:bin/dosbox); TREES, folders copied
# whole, SOURCE:PATH the same way (build/toolchain-$ARCH/stage/ocaml:. , a
# toolchain of 320 files: mynos-gbwv); BINARIES, its commands,
# COMMAND:PATH, or COMMAND:PATH:ARG,ARG... (a script /usr/local/bin/COMMAND
# runs the package's PATH, those arguments first, then the command's);
# SCRIPT_COMMANDS, those of them whose program is given the script's path
# too, before the command's arguments (#!: a program that tells its
# commands apart by their names, as a bytecode package's); RUN,
# the window the Packages window starts (PATH ARGS); CONFIG, files copied
# where its programs look if not there yet, PATH:PLACE (PLACE in /etc, or
# /home/user/X, which is X in the home of who installs: the other users'
# the program makes when they first start it);
# SERVICES, one per line, "PATH ARGS", started by init at each boot (never
# as drivers); PROVIDES, one per line, "NAME PROGRAM ARGS": a service of the
# system's that the package provides in its place, if init.rc lets it (js:
# doc/decisions/service-providers.md); ON_INSTALL and ON_REMOVE, scripts of sh's (files) that pkg
# runs when it is installed and removed (doc/decisions/package-services.md);
# DEPENDS; DOC, its documentation (kept as README.md); MIN_MYNOS, the
# oldest MyNOS it runs on, if it needs one newer than the first of its
# generation (2.0.2: pkg refuses it on an older one); GENERATION, for
# pkg's tests only, a generation that is not this tree's;
# SOURCE, where its sources are (text, kept as SOURCES.txt: what the
# licence asks of a binary).
#
# The archives are made the same way each time (tar: names sorted, owner
# 0, date 0; gzip -n: no name, no date), so a package that did not change
# keeps its hash.
set -eu
out=${1:?usage: tools/pkg-build-native.sh OUTDIR SPEC...}
shift
cd "$(dirname "$0")/.."
root=$(pwd)
mkdir -p "$out/native"
out=$(cd "$out" && pwd)
url=${NATIVE_URL-native/}
mynos=$(cat VERSION 2>/dev/null || echo unknown)
. tools/pkg-generation.sh
stage=$root/tmp/pkg-native-stage

json() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
jlist() {
    sep=
    for x in $1; do printf '%s"%s"' "$sep" "$(json "$x")"; sep=', '; done
}
# the processor of an ELF file, from its header's e_machine
elf_arch() {
    case $(od -An -tu2 -j18 -N2 "$1" | tr -d ' ') in
        3) echo i386 ;; 62) echo x86_64 ;; 183) echo aarch64 ;; *) echo unknown ;;
    esac
}

rm -f "$out"/native/*.tar.gz
categories=$(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' packages/categories)
cjson=$(printf '%s\n' "$categories" | while read -r n t; do
    printf '    {"name": "%s", "title": "%s"},\n' "$(json "$n")" "$(json "$t")"; done | sed '$ s/,$//')
entries=
for spec in "$@"; do
    NAME= VERSION= DESCRIPTION= LICENSE= ARCHS= FILES= TREES= BINARIES= RUN= CONFIG=
    SERVICES= MANUAL_SERVICES= PROVIDES= DEPENDS= DOC= SOURCE= SCRIPT_COMMANDS= CATEGORY= ON_INSTALL= ON_REMOVE=
    MIN_MYNOS= GENERATION= REVISION=
    . "./$spec"
    printf '%s\n' "$categories" | cut -d' ' -f1 | grep -qxF "$CATEGORY" ||
        { echo "pkg-build-native: $NAME: CATEGORY '$CATEGORY' is not in packages/categories" >&2; exit 1; }
    # what its programs must hold: a program left from a build of another
    # generation would be published as this one's, and not run
    marker=
    [ -n "$GENERATION" ] || marker=$(marker_of "$generation")
    GENERATION=${GENERATION:-$generation}
    MIN_MYNOS=${MIN_MYNOS:-$GENERATION}
    is_version "$MIN_MYNOS" ||
        { echo "pkg-build-native: $NAME: MIN_MYNOS '$MIN_MYNOS' is not a version (2.0.2)" >&2; exit 1; }
    if [ -z "$ARCHS" ]; then
        set -- $BINARIES; first=${1:-}; first=${first#*:}; first=${first%%:*}
        for f in $FILES; do
            [ "${f#*:}" = "$first" ] && ARCHS=$(elf_arch "$(ARCH=x eval echo "${f%%:*}")")
        done
    fi
    [ -n "$ARCHS" ] ||
        { echo "pkg-build-native: $NAME: its processor unknown (ARCHS, or its first binary's ELF)" >&2; exit 1; }
    archives=
    for ARCH in $ARCHS; do
        d=$stage/$NAME-$ARCH
        rm -rf "$d"; mkdir -p "$d"
        missing=
        for f in $FILES; do
            src=$(eval echo "${f%%:*}")
            [ -f "$src" ] || { missing=$src; break; }
            mkdir -p "$d/$(dirname "${f#*:}")"
            cp "$src" "$d/${f#*:}"
        done
        for t in $TREES; do
            [ -n "$missing" ] && break
            src=$(eval echo "${t%%:*}")
            [ -d "$src" ] || { missing=$src; break; }
            mkdir -p "$d/${t#*:}"
            cp -R "$src/." "$d/${t#*:}/"
        done
        if [ -n "$missing" ]; then
            echo "pkg-build-native: $NAME for $ARCH: no $missing (not built?): left out" >&2
            continue
        fi
        bins= commands=
        for b in $BINARIES; do
            c=${b%%:*} rest=${b#*:}
            p=${rest%%:*} a=
            [ "$p" != "$rest" ] && a=$(echo "${rest#*:}" | tr , ' ')
            [ "$(elf_arch "$d/$p")" = "$ARCH" ] ||
                { echo "pkg-build-native: $NAME: $p is not an ELF for $ARCH" >&2; exit 1; }
            # (a shared program takes libmynos, and with it the generation's
            # ways, from the system's libc.mynos.2.so at each start: the
            # mark is there, not in it; gcc, Wine)
            [ -z "$marker" ] || grep -qaF "$marker" "$d/$p" || grep -qaF /lib/libc.mynos.2.so "$d/$p" ||
                { echo "pkg-build-native: $NAME: $p ($ARCH) was not built for MyNOS $generation (no \"$marker\" in it): build it again" >&2; exit 1; }
            sc=false
            case " $SCRIPT_COMMANDS " in *" $c "*) sc=true ;; esac
            bins=${bins:+$bins, }"{\"command\": \"$(json "$c")\", \"file\": \"$(json "$p")\", \"args\": [$(jlist "$a")], \"script\": $sc}"
            commands="$commands $c"
        done
        conf=
        for c in $CONFIG; do
            conf=${conf:+$conf, }"{\"file\": \"$(json "${c%%:*}")\", \"to\": \"$(json "${c#*:}")\"}"
        done
        . tools/pkg-services.sh
        [ -n "$DOC" ] && cp "$DOC" "$d/README.md"
        [ -n "$SOURCE" ] && printf '%s\n' "$SOURCE" > "$d/SOURCES.txt"
        cat > "$d/package.json" <<JSON
{
  "name": "$(json "$NAME")",
  "version": "$(json "$VERSION")",$( [ -n "$REVISION" ] && printf '\n  "revision": %d,' "$REVISION" )
  "description": "$(json "$DESCRIPTION")",
  "license": "$(json "$LICENSE")",
  "kind": "native",
  "machine": "$ARCH",
  "generation": "$GENERATION",
  "min_mynos": "$MIN_MYNOS",
  "binaries": [$bins],
  "run": [$(jlist "$RUN")],
  "config": [$conf],
  "services": [$svcs],$provides$scripts
  "depends": [$(jlist "$DEPENDS")],$( [ -n "$DOC" ] && printf '\n  "doc": "README.md",' )
  "mynos": "$(json "$mynos")"
}
JSON
        tmpa=$out/native/.building.tar.gz
        tar --format=ustar --sort=name --owner=0 --group=0 --numeric-owner \
            --mtime=@0 -cf - -C "$d" . | gzip -9 -n > "$tmpa"
        size=$(wc -c < "$tmpa" | tr -d ' ')
        hash=$(b2sum -l 256 "$tmpa" | cut -d' ' -f1)
        file=$NAME-$VERSION-$ARCH-$(printf '%s' "$hash" | cut -c1-12).tar.gz
        mv "$tmpa" "$out/native/$file"
        room=$(tools/pkg-room.sh "$out/native/$file")
        archives=${archives:+$archives,
}"       \"$ARCH\": {\"url\": \"$(json "$url$file")\", \"size\": $size, $room, \"blake2b-256\": \"$hash\", \"compression\": \"gzip\"}"
        echo "pkg-build-native: native/$file, $size bytes"
        rm -rf "$d"
    done
    [ -z "$archives" ] && continue
    entry=$(printf '    {"name": "%s", "version": "%s",%s "description": "%s",\n     "license": "%s", "kind": "native", "mynos": "%s", "category": "%s",\n     "generation": "%s", "min_mynos": "%s",\n     "depends": [%s], "programs": [%s],\n     "archives": {\n%s\n     }}' \
        "$(json "$NAME")" "$(json "$VERSION")" "$( [ -n "$REVISION" ] && printf ' "revision": %d,' "$REVISION" )" "$(json "$DESCRIPTION")" "$(json "$LICENSE")" \
        "$(json "$mynos")" "$(json "$CATEGORY")" "$GENERATION" "$MIN_MYNOS" "$(jlist "$DEPENDS")" "$(jlist "$commands")" "$archives")
    entries=${entries:+$entries,
}$entry
done
rm -rf "$stage"
# the native packages' entries alone (tools/pkg-publish.sh merges them), and
# the generation's index: index.json's packages, then these (another
# generation's, from before in OUTDIR, would name archives gone)
rm -f "$out"/index-*.json
printf '[\n%s\n]\n' "$entries" > "$out/native.json"
bytecode=
[ -f "$out/index.json" ] &&
    bytecode=$(sed -n '/"packages": \[/,/^  \]/p' "$out/index.json" | sed '1d;$d')
sep=
[ -n "$bytecode" ] && [ -n "$entries" ] && sep=,
printf '{\n  "format": 2,\n  "generation": "%s",\n  "categories": [\n%s\n  ],\n  "packages": [\n%s%s\n%s\n  ]\n}\n' \
    "$generation" "$cjson" "$bytecode" "$sep" "$entries" > "$out/$(index_of "$generation")"
