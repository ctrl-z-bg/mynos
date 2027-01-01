#!/bin/sh
# Zeta's tests on the host, in the dev container (bd mynos-3rsx):
#   tests/zeta/run.sh [CORPUS]      (ONLY=NAME: of the games, games/NAME.zt only)
#   (SCENARIOS=N: at most N scenarios of a game at once, all by default:
#   JOBS x N emulators at most; a shared machine: JOBS=8 SCENARIOS=1)
# The games run JOBS at once (the cores by default), each in a directory
# of its own for each machine (tests/zeta/game.sh): _t/NAME@MACHINE
# (_t_NAME/… with ONLY=NAME, so that a game run alone does not delete a
# whole run's _t).
# - games/*.zt: compiled by zt and run in packages/msx's emulator (C-BIOS):
#   the lines "# expect screen: …" and "# expect log: …" must appear, and
#   no VRAM access may come too fast (msx's check: 29 T on the TMS9918)
#   unless the game says "# expect vram too fast"; "# frames: N" and
#   "# keys: FRAME:KEY …" drive the run, and each "# scenario: NAME" line
#   starts another run of the same ROM with its own frames, keys, expects;
#   "# poke: FRAME:SYMBOL:BYTE" writes the memory then (a shortcut; on
#   the Spectrum BYTE may be a symbol too: zt_scene_NAME, a scene);
#   "# on: MACHINES" keeps a scenario to those machines (msx, zx: all of
#   a family);
#   "# input: FRAME:KEY+KEY …" the keys held from that frame, exactly (a
#   play recorded by msx --record);
#   "# kempston: FRAME:UDLRF …" (the Spectrum) the Kempston joystick alone
#   held so from that frame (up, down, left, right, fire; none: let go);
#   "# expect sound: yes" (or none): on the Spectrum, whether any frame
#   made a sound (run_zx's SOUND);
#   "# msx: A B" before the first scenario: the scenarios are written in
#   the Spectrum's frames; on the MSX a frame F is A + B F / 100
#   ("# msx input: …" in a scenario: its keys at the MSX's own frames);
#   "# expect peek: SYMBOL[+N][&MASK] V": that byte (its
#   bits in MASK) was V at some frame (PEEKS), and, on the Spectrum, "# expect
#   scene: NAME" that scene was shown: a game's events read from its
#   memory, with no log in the build (the test build the game itself);
#   "# expect scc: per …": a Konami SCC cartridge's SCC registers, printed
#   by run_rom as they change (periods, volumes, channels on, samples);
#   "# expect vram: NAME MD5": on the MSX, the sum of screen 2's tables
#   when the game logs "vram NAME" (isopix.zt: a picture to the pixel);
#   "# expect bits: same": on the MSX, each screen the game dumps ("dump
#   NAME" logged) the same bitmap as its Spectrum's build makes then
#   (isopalace.zt: Knossos's world on both machines);
# - games/arith/*.zt: the arithmetic of SPEC A3 (each one written by
#   tests/zeta/arith/make.py, the expected values computed there): run as
#   the games, "arith done fails 0";
# - mml: Zeta's MML compiler against msxdsl's on mml/cases.txt (the
#   expected bytes made on the host by mml/make.sh);
# - roundtrip: every Z80 instruction through packages/retro's disassembler
#   and zasm (tests/zeta/roundtrip.ml);
# - asm/*.asm: assembled by zasm, compared with the bytes and symbols
#   sjasmplus 1.20 made of them (asm/*.bin, asm/*.sym, made on the host by
#   tests/zeta/asm/make.sh);
# - errors/*.asm: each must fail with the message its first line names
#   ("; expect: …", "rt:" standing for the file);
# - CORPUS, optional: a directory inside the repository (the container sees
#   only that) of NAME.asm with sjasmplus's NAME.rom and NAME.sym beside
#   them: msxdsl's programs, made by tests/zeta/msxdsl-corpus.sh into
#   tests/zeta/_corpus.
# - first, every file of packages/zeta/runtime, and every file in the
#   directory of a game the package has among its examples (games/NAME/
#   for games/NAME.zt), must be in the package (packages/zeta/spec's
#   EXTRA).
set -eu
root=$(cd "$(dirname "$0")/../.." && pwd)
corpus=${1:-}
# the run's directory: _t, or _t_NAME with ONLY=NAME (a game run alone
# while the whole suite runs does not delete the suite's)
work=_t${ONLY:+_$ONLY}
# zt on the host reads the runtime from the tree, zt in MyNOS from the
# package only (zeta 0.5 went without the scrollers' three files)
for f in "$root"/packages/zeta/runtime/*; do
    b=$(basename "$f")
    grep -q "packages/zeta/runtime/$b:runtime/$b" "$root/packages/zeta/spec" ||
        { echo "FAIL packages/zeta/spec: runtime/$b is not in EXTRA" >&2; exit 1; }
done
cd "$root"
for z in $(grep -o 'tests/zeta/games/[a-z_0-9]*\.zt:' packages/zeta/spec | sed 's/\.zt:$//'); do
    [ -d "$z" ] || continue
    for f in $(find "$z" -type f | sort); do
        grep -q "$f:" packages/zeta/spec ||
            { echo "FAIL packages/zeta/spec: $f (an example's) is not in EXTRA" >&2; exit 1; }
    done
done
exec "$root/tools/in-container.sh" dev sh -euc '
only="'"${ONLY:-}"'"
jobs="'"${JOBS:-}"'"; [ -n "$jobs" ] || jobs=$(nproc)
scenarios="'"${SCENARIOS:-0}"'"
work="'"$work"'"
cd tests/zeta
rm -rf $work && mkdir $work
cp ../../packages/zeta/asm/zasm.mli ../../packages/zeta/asm/zasm.ml ../../packages/zeta/asm/zasm_main.ml \
   ../../packages/retro/z80.mli ../../packages/retro/z80.ml ../../packages/zxspectrum/z80_config.ml \
   ../../packages/retro/z80_disasm.mli ../../packages/retro/z80_disasm.ml roundtrip.ml $work/
cd $work
ocamlc zasm.mli zasm.ml zasm_main.ml -o zasm.byte
ocamlc zasm.mli zasm.ml z80_config.ml z80.mli z80.ml z80_disasm.mli z80_disasm.ml roundtrip.ml -o roundtrip.byte
ocamlrun roundtrip.byte | tail -40
fail=0
# the compiler, and the games of tests/zeta/games run in packages/msx
for f in ../../../packages/zeta/src/*.ml; do cp "$f" .; done
cp ../../../packages/zeta/runtime -r .
ocamlc zasm.mli zasm.ml syntax.ml mml.ml inflate.ml pic.ml zx0.ml tiled.ml lib.ml controls.ml check.ml gen.ml zt.ml zt_main.ml -o zt.byte
# the MML compiler against msxdsl (tests/zeta/mml, made by its make.sh)
ocamlc mml.ml ../mml/check.ml -o mml_check.byte
if ocamlrun mml_check.byte ../mml/cases.txt | cmp -s - ../mml/cases.out; then echo "ok   mml ($(grep -vc "^#" ../mml/cases.txt) songs)"
else echo "FAIL mml: not the bytes of msxdsl (tests/zeta/mml/cases.out)"; fail=1; fi
if ocamlrun mml_check.byte --files ../games/*/music/*.mml | cmp -s - ../mml/files.out; then echo "ok   mml files ($(ls ../games/*/music/*.mml | wc -l) songs)"
else echo "FAIL mml files: not the bytes of msxdsl (tests/zeta/mml/files.out)"; fail=1; fi
if ocamlrun mml_check.byte --afb ../games/*/*.afb | cmp -s - ../mml/afb.out; then echo "ok   afb ($(wc -l <../mml/afb.out) effects)"
else echo "FAIL afb: not the effects of msxdsl (tests/zeta/mml/afb.out)"; fail=1; fi
for f in vdp_cmd vdp rtc scc cartridge msx_keys msx; do cp ../../../packages/msx/$f.mli ../../../packages/msx/$f.ml .; done
cp ../../../packages/msx/cas.ml .
# (the Z80 core built for each machine: for the MSX without contention, for the Spectrum with)
cp ../../../packages/msx/z80_config.ml .
cp ../../../packages/retro/png.ml ../../../packages/retro/ay8910.mli ../../../packages/retro/ay8910.ml ../run_rom.ml .
echo "type space = Cpu | Ram | Vram | Rom" > emu_proto.mli; cp emu_proto.mli emu_proto.ml
ocamlc z80_config.ml z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml vdp_cmd.mli vdp_cmd.ml vdp.mli vdp.ml \
  rtc.mli rtc.ml scc.mli scc.ml cartridge.mli cartridge.ml msx_keys.mli msx_keys.ml cas.ml msx.mli msx.ml run_rom.ml -o run_rom.byte
# the emulator of the Spectrum, for the zx48 builds
# (its interfaces too: the Interface 1, the DivIDE, the Spectranet and
# its W5100, Net there a stand-in on the host: no network)
for f in ula beeper keyboard tape snapshot rzx spectrum; do cp ../../../packages/zxspectrum/$f.mli ../../../packages/zxspectrum/$f.ml .; done
cp ../../../packages/zxspectrum/if1.ml ../../../packages/zxspectrum/divide.ml ../../../packages/zxspectrum/spectranet.ml \
  ../../../packages/retro/w5100.ml .
cp ../net_host.ml net.ml
cp ../run_zx.ml ../../../packages/zxspectrum/z80_config.ml .
ocamlc -I +unix -I +threads unix.cma threads.cma z80_config.ml z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml ula.mli ula.ml beeper.mli beeper.ml keyboard.mli keyboard.ml \
  if1.ml divide.ml net.ml w5100.ml spectranet.ml \
  tape.mli tape.ml inflate.ml snapshot.mli snapshot.ml rzx.mli rzx.ml spectrum.mli spectrum.ml run_zx.ml -o run_zx.byte
# the games: a game in a folder of its own (games/two: several files)
# too; a file without a game line is part of another game, not one. Each
# game on each machine of its game line runs in a directory of its own
# (game.sh), JOBS at once (the cores by default); their lines printed in
# this order once all are done
T=$(pwd)
: >units.txt
for g in ../games/*.zt ../games/*/*.zt; do
  grep -q "^game " "$g" || continue
  n=$(basename "$g" .zt)
  [ -z "$only" ] || [ "$n" = "$only" ] || continue
  for t in msx1 msx2 zx48 zx128; do
    grep -q "^game .* for .*$t" "$g" && echo "$(cd "$(dirname "$g")" && pwd)/$(basename "$g") $t" >>units.txt
  done
done
# the longest first (the seconds of the last whole run, in _times/; a
# unit not seen yet first of all)
mkdir -p ../_times; touch ../_times/units.txt
while read -r g t; do
  s=$(awk -v u="$(basename "$g" .zt)@$t" "\$2 == u { print \$1 }" ../_times/units.txt)
  echo "${s:-99999} $g $t"
done <units.txt | sort -s -k1,1nr | cut -d" " -f2- >order.txt
ZT_WORK=$T ZT_SCENARIOS=$scenarios xargs -P "$jobs" -L1 sh ../game.sh <order.txt
if [ -z "$only" ]; then
  for f in *.time; do echo "$(cat "$f") ${f%.time}"; done >../_times/units.txt
fi
while read -r g t; do
  r="$(basename "$g" .zt)@$t.res"
  cat "$r"
  if grep -q "^FAIL" "$r"; then fail=1; fi
done <units.txt
# tapes (zt build --tap): loaded by the ROM (LOAD "", the 128K menu), the
# game as from its snapshot; banks.zt fills banks 1, 3, 4 of the 128K;
# the loading screen of knossos.zt loads first, its start keeps it, and
# SPACE on its title starts the game (its RAM zeroed, as in a snapshot:
# mynos-4zav.54, the title stuck on what the loader left there)
if [ -z "$only" ]; then
  for c in "hello zx48 - screen: HELLO MSX" "banks zx128 - log: done" "knossos zx128 400:SPACE scene: Play"; do
    set -- $c; g=$1; t=$2; in=$3; shift 3
    if ZETA_RUNTIME=runtime ocamlrun zt.byte build "../games/$g.zt" --debug --tap --target $t -o "$g.tap" --sym "$g.tap.sym" >build.txt 2>&1 &&
       if [ "$in" = - ]; then MODEL=$([ $t = zx128 ] && echo 128) ocamlrun run_zx.byte /mynos "$g.tap" 900
       else MODEL=$([ $t = zx128 ] && echo 128) SYM="$g.tap.sym" PEEKS=g_zt_scene INPUT="$in $((${in%%:*} + 6)):" ocamlrun run_zx.byte /mynos "$g.tap" 900; fi >"$g.tap.out" 2>&1 &&
       grep -qF -- "$*" "$g.tap.out"; then
      echo "ok   tape/$g@$t"
    else echo "FAIL tape/$g@$t: no \"$*\": $(cat build.txt "$g.tap.out" | head -5 | tr "\n" " ")"; fail=1; fi
  done
fi
# the turbo tape (zt build --tzx): Knossos read edge by edge by its own
# loader (the palace, the labyrinth, the thread, the title), some 18,500
# frames; SPACE on its title starts the game
if [ -z "$only" ]; then
  if ZETA_RUNTIME=runtime ocamlrun zt.byte build ../games/knossos.zt --tzx --target zx128 -o knossos.tzx --sym knossos.tzx.sym >build.txt 2>&1 &&
     MODEL=128 SYM=knossos.tzx.sym PEEKS=g_zt_scene INPUT="19500:SPACE 19506:" ocamlrun run_zx.byte /mynos knossos.tzx 20000 >knossos.tzx.out 2>&1 &&
     grep -q "^scene: Play" knossos.tzx.out; then
    echo "ok   tzx/knossos@zx128"
  else echo "FAIL tzx/knossos@zx128: no scene Play: $(cat build.txt knossos.tzx.out | head -5 | tr "\n" " ")"; fail=1; fi
fi
check() {   # NAME SOURCE BIN SYM
  if ! ocamlrun zasm.byte --raw=out.bin --sym=out.sym "$2" >out.txt 2>err.txt; then
    echo "FAIL $1: $(cat err.txt)"; fail=1; return
  fi
  if ! cmp -s out.bin "$3"; then echo "FAIL $1: bytes differ from sjasmplus ($(cmp out.bin "$3" | head -1))"; fail=1; return; fi
  if [ -n "$4" ]; then
    sort out.sym >a.sym; sort "$4" >b.sym
    if ! cmp -s a.sym b.sym; then echo "FAIL $1: symbols differ: $(diff a.sym b.sym | head -3 | tr "\n" " ")"; fail=1; return; fi
  fi
  echo "ok   $1"
}
for s in ../asm/*.asm; do
  [ -f "$s" ] || continue
  b=${s%.asm}; check "asm/$(basename "$b")" "$s" "$b.bin" "$b.sym"
done
for s in ../errors/*.asm; do
  want=$(sed -n "1s/^; expect: //p" "$s")
  if ocamlrun zasm.byte --raw=out.bin "$s" >out.txt 2>err.txt; then
    echo "FAIL errors/$(basename "$s"): no error"; fail=1
  elif grep -qF "$want" err.txt || grep -qF "$(echo "$want" | sed "s/^rt:/$(basename "$s" | sed "s|/|\\/|g"):/")" err.txt; then
    echo "ok   errors/$(basename "$s")"
  else
    echo "FAIL errors/$(basename "$s"): $(cat err.txt)"; fail=1
  fi
done
corpus="'"$corpus"'"
if [ -n "$corpus" ]; then
  n=0; total=0
  for s in /mynos/$corpus/*.asm; do
    b=${s%.asm}; total=$((total + 1))
    out=$(check "$(basename "$b")" "$s" "$b.rom" "$b.sym")
    case $out in FAIL*) echo "$out"; fail=1;; *) n=$((n + 1));; esac
  done
  echo "corpus: $n of $total programs the same as sjasmplus"
fi
exit $fail
'
