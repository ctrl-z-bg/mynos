#!/bin/sh
# games.sh: the games the package zeta carries built (its spec's GENERATE,
# run by tools/pkg-build.sh from the tree's top, in the dev container):
# Knossos for the 128K as a snapshot, a tape and a turbo tape (the
# owner's, 2026-12-21: .z80, .tap and .tzx), each with its cheats (.pok,
# the emulators' poke screen), and for the MSX1 as a cartridge (.rom, an
# ASCII16 MegaROM: the owner's, 2026-12-31), into tmp/zeta-games, which the spec's EXTRA
# puts in games/. The compiler built for this machine as
# tests/zeta/run.sh builds it; made again only when a source is newer
# than the last made (build-all.sh runs every spec's)
set -eu
out=tmp/zeta-games
last=$out/knossos.rom                       # (the last made)
if [ -e "$last" ] && [ -z "$(find packages/zeta/src packages/zeta/asm packages/zeta/runtime \
        tests/zeta/games/knossos.zt tests/zeta/games/knossos tests/zeta/games/duel \
        -newer "$last" -type f | head -1)" ]; then
    exit 0
fi
w=$(mktemp -d)
trap 'rm -rf "$w"' EXIT
cp packages/zeta/asm/zasm.mli packages/zeta/asm/zasm.ml packages/zeta/src/*.ml "$w/"
(cd "$w" && ocamlc zasm.mli zasm.ml syntax.ml mml.ml inflate.ml pic.ml zx0.ml tiled.ml lib.ml \
    controls.ml check.ml gen.ml zt.ml zt_main.ml -o zt.byte >/dev/null)
mkdir -p "$out"
rm -f "$out"/knossos.*
for t in "" --tap --tzx; do
    case $t in --tap) e=tap ;; --tzx) e=tzx ;; *) e=z80 ;; esac
    ZETA_RUNTIME=packages/zeta/runtime ocamlrun "$w/zt.byte" build tests/zeta/games/knossos.zt \
        --target zx128 $t -o "$out/knossos.$e" >/dev/null
done
# (the cheats: knossos.pok, each build's, the same)
# the MSX1's cartridge, built apart (its .pok, the MSX's addresses, not
# over the Spectrum's)
mkdir "$w/msx"
ZETA_RUNTIME=packages/zeta/runtime ocamlrun "$w/zt.byte" build tests/zeta/games/knossos.zt \
    --target msx1 -o "$w/msx/knossos.rom" >/dev/null
cp "$w/msx/knossos.rom" "$out/knossos.rom"
ls "$out"/knossos.z80 "$out"/knossos.tap "$out"/knossos.tzx "$out"/knossos.pok "$out"/knossos.rom >/dev/null
