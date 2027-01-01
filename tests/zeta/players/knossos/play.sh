#!/bin/sh
# Knossos played through by a player of its own reading its memory
# (player.py), recorded, then the recording replayed: the game must be
# won (the labyrinth's levers, the duel, the escape to Ariadne) and the
# replay keep to it frame by frame, to the victory. On aleforce2 (the
# Zeta tests' machine: python3 outside the container, the emulator in it).
#   tests/zeta/players/knossos/play.sh [SEED] [tour|review|review2|die-spikes|die-drown|die-duel|die-collapse]   (1782 by default: the
#   scenarios'; tour: the close-ups on the way, the maps, frescoes, bones,
#   levers, the false lever: about 8 minutes of play, not 6)
set -eu
root=$(cd "$(dirname "$0")/../../../.." && pwd)
seed=${1:-1782}
mode=${2:-}
here=$root/tests/zeta/players/knossos
"$root/tools/in-container.sh" dev sh -euc '
cd tests/zeta
rm -rf _t_player && mkdir _t_player && cd _t_player
P=../../../packages
cp $P/zeta/asm/zasm.mli $P/zeta/asm/zasm.ml $P/retro/z80.mli $P/retro/z80.ml $P/zxspectrum/z80_config.ml $P/retro/png.ml \
   $P/retro/ay8910.mli $P/retro/ay8910.ml .
for f in $P/zeta/src/*.ml; do cp "$f" .; done
cp -r $P/zeta/runtime .
ocamlc zasm.mli zasm.ml syntax.ml mml.ml inflate.ml pic.ml zx0.ml tiled.ml lib.ml controls.ml check.ml gen.ml zt.ml zt_main.ml -o zt.byte
for f in ula beeper keyboard tape snapshot rzx spectrum; do cp $P/zxspectrum/$f.mli $P/zxspectrum/$f.ml .; done
cp ../run_zx.ml .
echo "type space = Cpu | Ram | Vram | Rom" > emu_proto.mli; cp emu_proto.mli emu_proto.ml
ocamlc z80_config.ml z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml ula.mli ula.ml beeper.mli beeper.ml \
  keyboard.mli keyboard.ml tape.mli tape.ml inflate.ml snapshot.mli snapshot.ml rzx.mli rzx.ml spectrum.mli spectrum.ml \
  run_zx.ml -o run_zx.byte
ZETA_RUNTIME=runtime ocamlrun zt.byte build ../games/knossos.zt --target zx128 -o knossos.z80 --sym knossos.sym >build.txt'
cd "$here"
# (a death's recording, die-*: its ending the aim, the replay in step to it)
end=Escaped; did=won
case "$mode" in die-*) end=$(sed -n 's/^ok [0-9]* frames scene \(.*\)$/\1/p' "$root/tests/zeta/_t_player/play.log" 2>/dev/null); did=died ;; esac
if python3 play.py "$root" "$seed" knossos-play.rzx $mode > "$root/tests/zeta/_t_player/play.log" 2>&1; then
    case "$mode" in die-*) end=$(sed -n 's/^ok [0-9]* frames scene \(.*\)$/\1/p' "$root/tests/zeta/_t_player/play.log") ;; esac
    echo "ok   player/knossos: seed $seed $did${mode:+ ($mode)}, $end ($(grep -c '^room' "$root/tests/zeta/_t_player/play.log") rooms crossed)"
else
    echo "FAIL player/knossos: seed $seed not $did: $(tail -3 "$root/tests/zeta/_t_player/play.log" | tr '\n' ' ')"; exit 1
fi
# the recording replayed, no player: in step to the victory
frames=$(sed -n 's/^ok \([0-9]*\) frames.*/\1/p' "$root/tests/zeta/_t_player/play.log")
"$root/tools/in-container.sh" dev sh -c "cd tests/zeta/_t_player && MODEL=128 SYM=knossos.sym PEEKS=g_zt_scene \
  ocamlrun run_zx.byte /mynos knossos-play.rzx $frames" > "$root/tests/zeta/_t_player/replay.txt" 2>&1
if grep -q "^rzx: $frames of $frames frames played.*, 0 port reads past a frame's values, 0 frames with values unread" \
     "$root/tests/zeta/_t_player/replay.txt" && grep -q "^scene: $end" "$root/tests/zeta/_t_player/replay.txt"; then
    echo "ok   player/knossos: its recording ($frames frames) replayed in step to the end, $end"
else
    echo "FAIL player/knossos: the replay: $(grep -a '^rzx\|^scene' "$root/tests/zeta/_t_player/replay.txt" | tail -3 | tr '\n' ' ')"; exit 1
fi
