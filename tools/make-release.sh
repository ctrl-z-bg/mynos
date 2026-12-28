#!/bin/sh
# A release of MyNOS (mynos-sc9): tmp/release/mynos-VERSION.tar.gz, for
# people who have only QEMU. It holds the bootable ISO (tools/make-iso.sh),
# a clean disk (never the developer's system/disk.img), run-mynos.sh, a
# README, llm.env.example, and the licences. Build first
# (tools/build-all.sh): the version is the build's (VERSION).
#
# Beside it, the MyNOS Imager's base images (mynos-36y6.2; the owner's,
# 2026-12-28): $name-raspi.img.xz, a Raspberry Pi's card
# (tools/make-sd-raspi.sh, from the AArch64 build), and $name-pc.img.xz, a
# PC's stick (tools/make-usb-pc.sh, from the x86-64 and i386 builds), each
# with its .sha256: tools/mynos-imager.sh --release TAG starts from them
# where there is no build. Never a secret on them: refused if their
# /etc/secrets holds anything. NOIMAGES=1 leaves them out.
#
# Usage: [NOIMAGES=1] tools/make-release.sh   (then upload the files to GitHub:
#        the owner's word only)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
[ -f VERSION ] || { echo "make-release.sh: no VERSION: build first (tools/build-all.sh)" >&2; exit 1; }
version=$(cat VERSION)
name=mynos-$version
out=tmp/release
dir=$out/$name
commit=$(git rev-parse HEAD)
[ "$version" = "$(tools/version.sh)" ] ||
    { echo "make-release.sh: VERSION ($version) is not this tree's ($(tools/version.sh)): build again" >&2; exit 1; }
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
    echo "make-release.sh: warning: uncommitted changes; the release says commit $commit" >&2
fi
url=$(git remote get-url origin 2>/dev/null |
      sed -e 's|^git@github.com:|https://github.com/|' -e 's|\.git$||')

rm -rf "$dir" "$out/$name.tar.gz"
mkdir -p "$dir/licenses"
# the system and the clean disk
tools/make-iso.sh "$dir/mynos.iso" >/dev/null
mv "$dir/mynos-disk.img" "$dir/disk-clean.img"
cp tools/release/run-mynos.sh llm.env.example "$dir/"
sed -e "s|@VERSION@|$version|g" -e "s|@COMMIT@|$commit|g" -e "s|@URL@|${url:-the MyNOS repository}|g" \
    tools/release/README.txt > "$dir/README.txt"
# the licences: MyNOS's (COPYING: the system's GPL 2 and what has which
# licence; the libraries' LGPL 2.1 with OCaml's exception; the
# applications' MIT; the documentation's CC BY 4.0), and those of the
# software it contains
cp COPYING "$dir/licenses/MyNOS-COPYING.txt"
cp mynos-lib/COPYING.LIB "$dir/licenses/MyNOS-libraries-LGPL-2.1.txt"
cp packages/LICENSE "$dir/licenses/MyNOS-applications-MIT.txt"
cp doc/LICENSE "$dir/licenses/MyNOS-documentation-CC-BY-4.0.txt"
cp third_party/lwip/COPYING "$dir/licenses/lwIP.txt"
cp third_party/mbedtls/LICENSE "$dir/licenses/MbedTLS.txt"
cp third_party/notty/LICENSE.md "$dir/licenses/Notty.txt"
cp third_party/uutf/LICENSE.md "$dir/licenses/uutf.txt"
cp third_party/kilo/LICENSE "$dir/licenses/kilo.txt"
cat third_party/fonts/README third_party/fonts/OFL.TXT > "$dir/licenses/Terminus-font.txt"
cat third_party/ca-certificates/README.md third_party/ca-certificates/MPL-2.0.txt \
    > "$dir/licenses/ca-certificates.txt"
tools/in-container.sh dev sh -c "cp /opt/ocaml-*/share/doc/ocaml/LICENSE $dir/licenses/OCaml.txt"
chmod +x "$dir/run-mynos.sh"
tar -C "$out" -czf "$out/$name.tar.gz" "$name"
( cd "$out" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256" )
echo "make-release.sh: $out/$name.tar.gz ($(du -h "$out/$name.tar.gz" | cut -f1)), and its .sha256"

# the Imager's base images: each from its build, of this version
[ -n "${NOIMAGES:-}" ] && exit 0
tree_version() { cat "build/$1/tree/VERSION" 2>/dev/null || echo "(no build)"; }
for a in aarch64 x86_64; do
    [ "$(tree_version $a)" = "$version" ] ||
        { echo "make-release.sh: build/$a/tree is $(tree_version $a), not $version: tools/build-$a.sh (or NOIMAGES=1)" >&2; exit 1; }
done
nosecret() {      # $1 an image: its /etc/secrets empty (but its folders)
    left=$(MTOOLS_SKIP_CHECK=1 tools/mtools.sh mdir -/ -b -i "$1@@1M" ::/etc/secrets 2>/dev/null </dev/null | grep -v '/$' || true)
    [ -z "$left" ] || { echo "make-release.sh: REFUSED: $1 has secrets: $left" >&2; rm -f "$1"; exit 1; }
}
rm -f "$out/$name-raspi.img" "$out/$name-pc.img" "$out/$name-raspi.img.xz" "$out/$name-pc.img.xz"
EXT2= PKGS= FIRSTUSER= VERBOSE= tools/make-sd-raspi.sh "$out/$name-raspi.img" >/dev/null
EXT2= ROUND=0 tools/make-usb-pc.sh "$out/$name-pc.img" >/dev/null
for k in raspi pc; do
    nosecret "$out/$name-$k.img"
    xz -T0 -9 "$out/$name-$k.img"
    ( cd "$out" && sha256sum "$name-$k.img.xz" > "$name-$k.img.xz.sha256" )
    echo "make-release.sh: $out/$name-$k.img.xz ($(du -h "$out/$name-$k.img.xz" | cut -f1)), and its .sha256"
done
