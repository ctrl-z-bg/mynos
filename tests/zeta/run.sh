#!/bin/sh
# Zeta's tests on the host, in the dev container (bd mynos-3rsx):
#   tests/zeta/run.sh [CORPUS]      (ONLY=NAME: of the games, games/NAME.zt only)
# - games/*.zt: compiled by zt and run in packages/msx's emulator (C-BIOS):
#   the lines "# expect screen: …" and "# expect log: …" must appear, and
#   no VRAM access may come too fast (msx's check: 29 T on the TMS9918)
#   unless the game says "# expect vram too fast"; "# frames: N" and
#   "# keys: FRAME:KEY …" drive the run, and each "# scenario: NAME" line
#   starts another run of the same ROM with its own frames, keys, expects;
#   "# poke: FRAME:SYMBOL:BYTE" writes the memory then (a shortcut);
#   "# on: MACHINES" keeps a scenario to those machines (msx, zx: all of
#   a family);
#   "# input: FRAME:KEY+KEY …" the keys held from that frame, exactly (a
#   play recorded by msx --record);
#   "# expect sound: yes" (or none): on the Spectrum, whether any frame
#   made a sound (run_zx's SOUND);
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
cd tests/zeta
rm -rf _t && mkdir _t
cp ../../packages/zeta/asm/zasm.mli ../../packages/zeta/asm/zasm.ml ../../packages/zeta/asm/zasm_main.ml \
   ../../packages/retro/z80.mli ../../packages/retro/z80.ml \
   ../../packages/retro/z80_disasm.mli ../../packages/retro/z80_disasm.ml roundtrip.ml _t/
cd _t
ocamlc zasm.mli zasm.ml zasm_main.ml -o zasm.byte
ocamlc zasm.mli zasm.ml z80.mli z80.ml z80_disasm.mli z80_disasm.ml roundtrip.ml -o roundtrip.byte
ocamlrun roundtrip.byte | tail -40
fail=0
# the compiler, and the games of tests/zeta/games run in packages/msx
for f in ../../../packages/zeta/src/*.ml; do cp "$f" .; done
cp ../../../packages/zeta/runtime -r .
ocamlc zasm.mli zasm.ml syntax.ml mml.ml inflate.ml pic.ml tiled.ml lib.ml controls.ml check.ml gen.ml zt.ml zt_main.ml -o zt.byte
# the MML compiler against msxdsl (tests/zeta/mml, made by its make.sh)
ocamlc mml.ml ../mml/check.ml -o mml_check.byte
if ocamlrun mml_check.byte ../mml/cases.txt | cmp -s - ../mml/cases.out; then echo "ok   mml ($(grep -vc "^#" ../mml/cases.txt) songs)"
else echo "FAIL mml: not the bytes of msxdsl (tests/zeta/mml/cases.out)"; fail=1; fi
if ocamlrun mml_check.byte --files ../games/*/music/*.mml | cmp -s - ../mml/files.out; then echo "ok   mml files ($(ls ../games/*/music/*.mml | wc -l) songs)"
else echo "FAIL mml files: not the bytes of msxdsl (tests/zeta/mml/files.out)"; fail=1; fi
if ocamlrun mml_check.byte --afb ../games/*/*.afb | cmp -s - ../mml/afb.out; then echo "ok   afb ($(wc -l <../mml/afb.out) effects)"
else echo "FAIL afb: not the effects of msxdsl (tests/zeta/mml/afb.out)"; fail=1; fi
for f in vdp_cmd vdp rtc scc cartridge msx_keys msx; do cp ../../../packages/msx/$f.mli ../../../packages/msx/$f.ml .; done
cp ../../../packages/retro/png.ml ../../../packages/retro/ay8910.mli ../../../packages/retro/ay8910.ml ../run_rom.ml .
echo "type space = Cpu | Ram | Vram | Rom" > emu_proto.mli; cp emu_proto.mli emu_proto.ml
ocamlc z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml vdp_cmd.mli vdp_cmd.ml vdp.mli vdp.ml \
  rtc.mli rtc.ml scc.mli scc.ml cartridge.mli cartridge.ml msx_keys.mli msx_keys.ml msx.mli msx.ml run_rom.ml -o run_rom.byte
# the emulator of the Spectrum, for the zx48 builds
for f in ula beeper keyboard tape snapshot spectrum; do cp ../../../packages/zxspectrum/$f.mli ../../../packages/zxspectrum/$f.ml .; done
cp ../run_zx.ml .
ocamlc z80.mli z80.ml png.ml emu_proto.mli emu_proto.ml ay8910.mli ay8910.ml ula.mli ula.ml beeper.mli beeper.ml keyboard.mli keyboard.ml \
  tape.mli tape.ml snapshot.mli snapshot.ml spectrum.mli spectrum.ml run_zx.ml -o run_zx.byte
# a game in a folder of its own (games/two: several files) too; a file
# without a game line is part of another game, not one
for g in ../games/*.zt ../games/*/*.zt; do
  grep -q "^game " "$g" || continue
  n=$(basename "$g" .zt)
  [ -z "$only" ] || [ "$n" = "$only" ] || continue
  # each machine of its game line that zt builds: msx1 (a cartridge, run by
  # run_rom), zx48 and zx128 (a snapshot, run by run_zx: the same scenarios,
  # without the sprites: lines, which are about the MSX VDP)
  for t in msx1 msx2 zx48 zx128; do
  grep -q "^game .* for .*$t" "$g" || continue
  case $t in
    msx1) img=$n.rom; run=run_rom.byte; sfx=; model=; ref= ;;
    msx2) img=${n}_msx2.rom; run=run_rom.byte; sfx=@$t; model=msx2; ref="$n.rom $n.sym"
          [ -f "$n.rom" ] || ref= ;;
    zx48) img=$n.z80; run=run_zx.byte; sfx=@$t; model=; ref= ;;
    zx128) img=${n}_128.z80; run=run_zx.byte; sfx=@$t; model=128; ref= ;;
  esac
  if ! ZETA_RUNTIME=runtime ocamlrun zt.byte build "$g" --debug --target $t -o "$img" --asm "$n$sfx.asm" --sym "$n$sfx.sym" >build.txt 2>&1; then
    echo "FAIL games/$n$sfx: $(cat build.txt)"; fail=1; continue
  fi
  # the scenarios: the header up to the first "# scenario: NAME", then each
  # one (its frames, keys, cost and expect lines)
  ns=$(grep -c "^# scenario: " "$g" || true)
  k=0
  while [ $k -le $ns ]; do
    awk -v k=$k "/^# scenario: /{c++} c==k" "$g" >hdr.txt
    if [ $k = 0 ]; then r=$n$sfx; else r="$n:$(sed -n "s/^# scenario: //p" hdr.txt)$sfx"; fi
    o=$(echo "$r" | tr ":@" "__")
    k=$((k + 1))
    # "# on: MACHINES": the scenario only for those (msx, zx: both of each)
    on=$(sed -n "s/^# on: //p" hdr.txt)
    if [ -n "$on" ]; then
      want=0
      for w in $on; do case "$w" in "$t") want=1;; msx) case $t in msx*) want=1;; esac;; zx) case $t in zx*) want=1;; esac;; esac; done
      [ $want = 1 ] || continue
    fi
    frames=$(sed -n "s/^# frames: //p" hdr.txt); frames=${frames:-200}
    cost=$(sed -n "s/^# cost: //p" hdr.txt)
    keys=$(sed -n "s/^# keys: //p" hdr.txt)
    pokes=$(sed -n "s/^# poke: //p" hdr.txt | tr "\n" " ")
    input=$(sed -n "s/^# input: //p" hdr.txt | tr "\n" " ")
    # "# expect sound: yes" (on the Spectrum): the run counts the frames that sound
    sound=; grep -q "^# expect sound" hdr.txt && sound=1
    SOUND="$sound" MODEL="$model" REF="$ref" INPUT="$input" KEYS="$keys" POKES="$pokes" SYM="$n$sfx.sym" PNG="$o.png" ocamlrun $run /mynos "$img" "$frames" $cost >"$o.out" 2>&1 || echo "the run stopped" >>"$o.out"
    grep "^cost:" "$o.out" | sed "s/^/     $r /"
    ok=1
    if grep -q "^vram too fast" "$o.out" && ! grep -q "^# expect vram too fast" "$g"; then
      echo "FAIL games/$r: $(grep "^vram too fast" "$o.out")"; fail=1; continue
    fi
    sed -n "s/^# expect //p" hdr.txt >"$o.want"
    [ $t = msx1 ] || { grep -v "^sprites:" "$o.want" >"$o.w2" || true; mv "$o.w2" "$o.want"; }
    while IFS= read -r w; do
      grep -qF -- "$w" "$o.out" || { echo "FAIL games/$r: no \"$w\" in what it showed:"; sed "s/^/    /" "$o.out"; ok=0; fail=1; break; }
    done <"$o.want"
    [ $ok = 1 ] && echo "ok   games/$r"
  done
  done
done
# tapes (zt build --tap): loaded by the ROM (LOAD "", the 128K menu), the
# game as from its snapshot; banks.zt fills banks 1, 3, 4 of the 128K
if [ -z "$only" ]; then
  for c in "hello zx48 screen: HELLO MSX" "banks zx128 log: done"; do
    set -- $c; g=$1; t=$2; shift 2
    if ZETA_RUNTIME=runtime ocamlrun zt.byte build "../games/$g.zt" --debug --tap --target $t -o "$g.tap" >build.txt 2>&1 &&
       MODEL=$([ $t = zx128 ] && echo 128) ocamlrun run_zx.byte /mynos "$g.tap" 900 >"$g.tap.out" 2>&1 && grep -qF -- "$*" "$g.tap.out"; then
      echo "ok   tape/$g@$t"
    else echo "FAIL tape/$g@$t: no \"$*\": $(cat build.txt "$g.tap.out" | head -5 | tr "\n" " ")"; fail=1; fi
  done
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
