#!/bin/sh
# One game on one machine of tests/zeta/run.sh (run in the dev container
# by it, several at once): sh game.sh GAME.zt MACHINE [TOOLS]
#   GAME.zt  the game (absolute path)
#   MACHINE  msx1 or msx2 (a cartridge, run by run_rom), zx48 or zx128 (a
#            snapshot, run by run_zx: the same scenarios, without the
#            sprites: lines, which are about the MSX VDP)
#   TOOLS    (or $ZT_WORK) the run's directory: zt.byte, run_rom.byte,
#            run_zx.byte, runtime/; the game works in TOOLS/NAME@MACHINE,
#            its result lines go to TOOLS/NAME@MACHINE.res (ok, FAIL,
#            cost), printed by run.sh in order, its seconds to .time
set -u
g=$1; t=$2; T=${3:-$ZT_WORK}
n=$(basename "$g" .zt)
mkdir -p "$T/$n@$t" && cd "$T/$n@$t" || exit 1
exec >"$T/$n@$t.res" 2>&1
t0=$(date +%s)
zt() { ZETA_RUNTIME="$T/runtime" ocamlrun "$T/zt.byte" "$@"; }
case $t in
  msx1) img=$n.rom; run=run_rom.byte; sfx=; model=; ref= ;;
  msx2) img=${n}_msx2.rom; run=run_rom.byte; sfx=@$t; model=msx2; ref=
        # the MSX1's build too, when the game has one: its start, to
        # shift the scenarios' frames by the MSX2's later boot (run_rom)
        if grep -q "^game .* for .*msx1" "$g" &&
           zt build "$g" --debug --target msx1 -o "$n.rom" --sym "$n.sym" >/dev/null 2>&1; then
          ref="$n.rom $n.sym"
        fi ;;
  zx48) img=$n.z80; run=run_zx.byte; sfx=@$t; model=; ref= ;;
  zx128) img=${n}_128.z80; run=run_zx.byte; sfx=@$t; model=128; ref= ;;
esac
if ! zt build "$g" --debug --target $t -o "$img" --asm "$n$sfx.asm" --sym "$n$sfx.sym" >build.txt 2>&1; then
  echo "FAIL games/$n$sfx: $(cat build.txt)"; exit 0
fi
# the scenarios: the header up to the first "# scenario: NAME", then each
# one (its frames, keys, cost and expect lines); all at once, each into
# its own part, printed in order
ns=$(grep -c "^# scenario: " "$g" || true)
later=
case $t in msx*) later=$(sed -n "/^# scenario: /q;s/^# msx: //p" "$g") ;; esac
# "# expect bits: same" (on the MSX): the screens the game dumps ("dump
# NAME" logged: run_zx's and run_rom's DUMP) the same bitmaps as its
# Spectrum's build makes (the game line's first Spectrum), built once here
# (mynos-4zav.77.1)
zxm=
case $t in msx*)
  if grep -q "^# expect bits" "$g"; then
    zxm=$(sed -n 's/^game "[^"]*" for //p' "$g" | tr ', ' '\n\n' | grep -m1 '^zx')
    if [ -n "$zxm" ] && ! zt build "$g" --debug --target $zxm -o zxref.z80 --sym zxref.sym >zxref.txt 2>&1; then
      echo "FAIL games/$n$sfx (its Spectrum's build): $(cat zxref.txt)"; zxm=
    fi
  fi ;;
esac
scenario() {   # K: the scenario's lines into part$K.txt
  k=$1
  h=hdr$k.txt
  awk -v k=$k "/^# scenario: /{c++} c==k" "$g" >$h
  if [ $k = 0 ]; then r=$n$sfx; else r="$n:$(sed -n "s/^# scenario: //p" $h)$sfx"; fi
  o=$(echo "$r" | tr ":@" "__")
  # "# on: MACHINES": the scenario only for those (msx, zx: both of each)
  on=$(sed -n "s/^# on: //p" $h)
  if [ -n "$on" ]; then
    want=0
    for w in $on; do case "$w" in "$t") want=1;; msx) case $t in msx*) want=1;; esac;; zx) case $t in zx*) want=1;; esac;; esac; done
    [ $want = 1 ] || return 0
  fi
  frames=$(sed -n "s/^# frames: //p" $h); frames=${frames:-200}
  cost=$(sed -n "s/^# cost: //p" $h)
  keys=$(sed -n "s/^# keys: //p" $h)
  pokes=$(sed -n "s/^# poke: //p" $h | tr "\n" " ")
  input=$(sed -n "s/^# input: //p" $h | tr "\n" " ")
  frames0=$frames; pokes0=$pokes; input0=$input
  # "# msx: A B" (before the first scenario): a scenario written for the
  # Spectrum, on the MSX: its frame F at A + B F / 100 (the BIOS's start, a
  # step's frames at 60 Hz); not one kept to the MSX by its "# on:"
  if [ -n "$later" ] && [ -z "$on" ]; then
    late() { echo "$1" | awk -v a="${later% *}" -v b="${later#* }" '{ for (i = 1; i <= NF; i++) if (match($i, /^[0-9]+/))
      $i = int(a + b * substr($i, 1, RLENGTH) / 100 + 0.5) substr($i, RLENGTH + 1); print }'; }
    frames=$(late "$frames"); keys=$(late "$keys"); pokes=$(late "$pokes"); input=$(late "$input")
    # ("# msx input: …", "# msx poke: …", "# msx frames: N": its keys, its
    # pokes, its length in the MSX's own frames, where they matter)
    mi=$(sed -n "s/^# msx input: //p" $h | tr "\n" " "); [ -z "$mi" ] || input=$mi
    mp=$(sed -n "s/^# msx poke: //p" $h | tr "\n" " "); [ -z "$mp" ] || pokes=$mp
    mf=$(sed -n "s/^# msx frames: //p" $h); [ -z "$mf" ] || frames=$mf
  fi
  kempston=$(sed -n "s/^# kempston: //p" $h | tr "\n" " ")
  # "# expect sound: yes": the run counts the frames that sound
  sound=; grep -q "^# expect sound" $h && sound=1
  # "# expect torn: 0 cells" (on the Spectrum): the cells the beam caught
  # being drawn; "# expect beam: 0 clusters": sprites masked's clusters
  # drawn while the beam was on their lines
  torn=; grep -q "^# expect \(torn\|beam\)" $h && torn=1
  # "# expect peek: SYMBOL[+N][&MASK] V": that byte V at
  # some frame of the run ("# expect no peek: …": at none); "# expect
  # scene: NAME": that scene shown
  peeks=$(sed -n "s/^# expect \(no \)\{0,1\}peek: \([^ ]*\) .*/\2/p" $h | sort -u | tr "\n" " ")
  grep -q "^# expect scene: " $h && peeks="$peeks g_zt_scene"
  dump=; [ -n "$zxm" ] && grep -q "^# expect bits" $h && { dump=$PWD/$o.msxd; rm -rf "$dump"; mkdir -p "$dump"; }
  DUMP="$dump" PEEKS="$peeks" TORN="$torn" SOUND="$sound" MODEL="$model" REF="$ref" INPUT="$input" KEMPSTON="$kempston" KEYS="$keys" POKES="$pokes" SYM="$n$sfx.sym" PNG="$o.png" \
    ocamlrun "$T/$run" /mynos "$img" "$frames" $cost >"$o.out" 2>&1 || echo "the run stopped" >>"$o.out"
  if [ -n "$dump" ]; then
    zd=$PWD/$o.zxd; rm -rf "$zd"; mkdir -p "$zd"
    DUMP="$zd" SYM=zxref.sym MODEL=$([ $zxm = zx128 ] && echo 128) INPUT="$input0" POKES="$pokes0" \
      ocamlrun "$T/run_zx.byte" /mynos zxref.z80 "$frames0" >"$o.zxout" 2>&1
    nz=0; bad=
    for f in "$zd"/*.bits; do [ -e "$f" ] || continue; nz=$((nz + 1)); b=$(basename "$f"); cmp -s "$f" "$dump/$b" || bad="$bad ${b%.bits}"; done
    nm=$(ls "$dump" | wc -l)
    if [ -z "$bad" ] && [ $nz -gt 0 ] && [ $nz = $nm ]; then echo "bits: same" >>"$o.out"
    else echo "bits: differ$bad ($nz on the Spectrum, $nm on the MSX)" >>"$o.out"; fi
  fi
  grep "^cost:" "$o.out" | sed "s/^/     $r /"
  if grep -q "^vram too fast" "$o.out" && ! grep -q "^# expect vram too fast" "$g"; then
    echo "FAIL games/$r: $(grep "^vram too fast" "$o.out")"; return 0
  fi
  # (a write into the cartridge: a program in ROM writing its own code or
  # data, on a MegaROM perhaps a bank switched under it; run_rom's)
  if grep -q "^music muted" "$o.out" && ! grep -q "^# expect music muted" "$g"; then
    echo "FAIL games/$r: $(grep "^music muted" "$o.out")"; return 0
  fi
  if grep -q "^rom write" "$o.out"; then
    echo "FAIL games/$r: $(grep "^rom write" "$o.out")"; return 0
  fi
  sed -n "s/^# expect //p" $h >"$o.want"
  [ $t = msx1 ] || { grep -v "^sprites:" "$o.want" >"$o.w2" || true; mv "$o.w2" "$o.want"; }
  case $t in zx*) { grep -v "^bits:" "$o.want" >"$o.w2" || true; mv "$o.w2" "$o.want"; } ;; esac
  while IFS= read -r w; do
    # (a peek's value, a scene's name: whole, before " at FRAME")
    case "$w" in
      "no peek:"*) w="${w#no } at "
        if grep -qF -- "$w" "$o.out"; then echo "FAIL games/$r: \"$w\" in what it showed:"; sed "s/^/    /" "$o.out"; return 0; fi
        continue ;;
      peek:*|scene:*) w="$w at ";;
    esac
    grep -qF -- "$w" "$o.out" || { echo "FAIL games/$r: no \"$w\" in what it showed:"; sed "s/^/    /" "$o.out"; return 0; }
  done <"$o.want"
  echo "ok   games/$r"
}
# ZT_SCENARIOS (run.sh's SCENARIOS): at most so many at once (0: all)
cap=${ZT_SCENARIOS:-0}
k=0
while [ $k -le $ns ]; do
  scenario $k >part$k.txt 2>&1 &
  k=$((k + 1))
  if [ "$cap" -gt 0 ] && [ $((k % cap)) -eq 0 ]; then wait; fi
done
wait
k=0
while [ $k -le $ns ]; do cat part$k.txt; k=$((k + 1)); done
# its seconds, for run.sh's order next time (the longest first)
echo $(( $(date +%s) - t0 )) >"$T/$n@$t.time"
exit 0
