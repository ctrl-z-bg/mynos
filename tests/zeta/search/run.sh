#!/bin/sh
# A recorded run of a game of tests/zeta/games found again (README):
#   tests/zeta/search/run.sh adventure      (scenario run2, the MSX2)
#   tests/zeta/search/run.sh archipelago    (scenario run)
#   tests/zeta/search/run.sh moonbolt       (scenario run, the 128K)
# The ROMs (the snapshot) built as tests/zeta/game.sh builds them (zt, in
# the dev container), run_rom's offset for the MSX2; the search compiled
# to native code (the dev-x86_64 container's ocamlopt) and run. It prints
# the frames and the input for the scenario's lines.
set -eu
game=${1:?usage: $0 adventure|archipelago|moonbolt}
root=$(cd "$(dirname "$0")/../../.." && pwd)
zt="$root/tests/zeta/games/$game.zt"
# a scenario's # input ("": the header's, before the first # scenario)
scenario_input() { awk -v s="$1" 'BEGIN{c = (s == "")} /^# scenario: /{c = ($3 == s)} c && /^# input: /{sub(/^# input: /, ""); print; exit}' "$zt"; }
case $game in
  adventure) prefix="300:SPACE 304:"; start=314; guide=$(scenario_input "") ;;
  archipelago) prefix="219:SPACE 229:"; start=320; guide= ;;
  moonbolt) prefix="60:SPACE 64:"; start=101; guide= ;;
  *) echo "no search for $game" >&2; exit 1 ;;
esac
"$root/tools/in-container.sh" dev sh -euc '
game='"$game"'
cd tests/zeta/search && rm -rf _b && mkdir -p _b/tools && cd _b/tools
for f in ../../../../../packages/zeta/src/*.ml ../../../../../packages/zeta/asm/zasm.mli ../../../../../packages/zeta/asm/zasm.ml; do cp "$f" .; done
cp -r ../../../../../packages/zeta/runtime .
ocamlc zasm.mli zasm.ml syntax.ml mml.ml inflate.ml pic.ml zx0.ml tiled.ml lib.ml controls.ml check.ml gen.ml zt.ml zt_main.ml -o zt.byte
for f in retro/z80 msx/vdp_cmd msx/vdp msx/rtc msx/scc msx/cartridge msx/msx_keys msx/msx retro/ay8910; do
  cp ../../../../../packages/$f.mli ../../../../../packages/$f.ml .; done
cp ../../../../../packages/retro/png.ml ../../../run_rom.ml .
echo "type space = Cpu | Ram | Vram | Rom" > emu_proto.mli; cp emu_proto.mli emu_proto.ml
ocamlc z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml vdp_cmd.mli vdp_cmd.ml vdp.mli vdp.ml \
  rtc.mli rtc.ml scc.mli scc.ml cartridge.mli cartridge.ml msx_keys.mli msx_keys.ml msx.mli msx.ml run_rom.ml -o run_rom.byte
for f in ula beeper keyboard tape snapshot rzx spectrum; do cp ../../../../../packages/zxspectrum/$f.mli ../../../../../packages/zxspectrum/$f.ml .; done
cd ..
g=/mynos/tests/zeta/games/$game.zt
zt() { ZETA_RUNTIME=tools/runtime ocamlrun tools/zt.byte "$@"; }
if [ $game = moonbolt ]; then
  zt build "$g" --debug --target zx128 -o $game.z80 --sym $game.sym >/dev/null
  echo 0 >offset.txt
  exit 0
fi
zt build "$g" --debug --target msx2 -o ${game}_msx2.rom --sym $game@msx2.sym >/dev/null
ref=
if grep -q "^game .* for .*msx1" "$g"; then
  zt build "$g" --debug --target msx1 -o $game.rom --sym $game.sym >/dev/null
  ref="$game.rom $game.sym"
fi
MODEL=msx2 REF="$ref" SYM=$game@msx2.sym OFFSET=1 ocamlrun tools/run_rom.byte /mynos ${game}_msx2.rom 0 | sed -n "s/^offset //p" >offset.txt
echo "offset $(cat offset.txt)"
'
offset=$(cat "$root/tests/zeta/search/_b/offset.txt")
"$root/tools/in-container.sh" dev-x86_64 sh -euc '
game='"$game"'
cd tests/zeta/search/_b && mkdir -p native && cd native
for f in z80 ay8910 vdp_cmd vdp rtc scc cartridge msx_keys msx emu_proto ula beeper keyboard tape snapshot rzx spectrum; do
  cp ../tools/$f.mli .; cp ../tools/$f.ml .; done
cp ../tools/png.ml ../tools/inflate.ml ../../beam.ml ../../common.ml ../../zx.ml ../../$game.ml .
if [ $game = moonbolt ]; then
  zx="z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml ula.mli ula.ml beeper.mli beeper.ml keyboard.mli keyboard.ml
    tape.mli tape.ml inflate.ml snapshot.mli snapshot.ml rzx.mli rzx.ml spectrum.mli spectrum.ml beam.ml zx.ml $game.ml"
  /opt/ocaml-musl-native/bin/ocamlopt.opt -O3 $zx -o search 2>/dev/null || /opt/ocaml-musl-native/bin/ocamlopt.opt $zx -o search
  cd .. && rm -rf states && mkdir states
  PREFIX="'"$prefix"'" START='"$start"' BEAM='"${BEAM:-8}"' DIR=states ./native/search /mynos $game.z80 $game.sym
  exit 0
fi
/opt/ocaml-musl-native/bin/ocamlopt.opt -O3 z80.mli z80.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml vdp_cmd.mli vdp_cmd.ml \
  vdp.mli vdp.ml rtc.mli rtc.ml scc.mli scc.ml cartridge.mli cartridge.ml msx_keys.mli msx_keys.ml msx.mli msx.ml \
  beam.ml common.ml $game.ml -o search 2>/dev/null ||
/opt/ocaml-musl-native/bin/ocamlopt.opt z80.mli z80.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml vdp_cmd.mli vdp_cmd.ml \
  vdp.mli vdp.ml rtc.mli rtc.ml scc.mli scc.ml cartridge.mli cartridge.ml msx_keys.mli msx_keys.ml msx.mli msx.ml \
  beam.ml common.ml $game.ml -o search
cd ..
if [ $game = adventure ]; then
  OFFSET='"$offset"' PREFIX="'"$prefix"'" START='"$start"' GUIDE="'"$guide"'" BEAM='"${BEAM:-8}"' \
    ./native/search /mynos ${game}_msx2.rom $game@msx2.sym $game.rom $game.sym
else
  OFFSET='"$offset"' PREFIX="'"$prefix"'" START='"$start"' BEAM='"${BEAM:-8}"' \
    ./native/search /mynos ${game}_msx2.rom $game@msx2.sym
fi
'
