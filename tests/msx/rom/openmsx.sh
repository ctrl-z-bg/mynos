#!/bin/sh
# The test ROMs (tests/msx/rom/*.asm, mynos-ccb.5) assembled by sjasmplus
# and run on openMSX (on the host: neither is in the dev container), each
# until it marks its results done (0xA5 at 0xC0FE); its 128 bytes at
# 0xC000 written to NAME.expect, which tests/msx/msxtest.ml compares
# msx's MSX2 with (each ROM's "; check:" line says how).
#   tests/msx/rom/openmsx.sh [NAME...]     (all by default)
# The .rom and the .expect are kept in the repository: run this again
# after changing a ROM.
set -eu
cd "$(dirname "$0")"
command -v sjasmplus >/dev/null || { echo "openmsx.sh: no sjasmplus" >&2; exit 1; }
command -v openmsx >/dev/null || { echo "openmsx.sh: no openmsx" >&2; exit 1; }
names=${*:-$(ls *.asm | sed 's/\.asm$//')}
tcl=$(mktemp --suffix=.tcl -p "$PWD" .openmsx.XXXXXX)
trap 'rm -f "$tcl"' EXIT
cat >"$tcl" <<'TCL'
set renderer none
set throttle off
proc check {} {
  if {[peek 0xC0FE] == 0xA5} {
    set out {}
    for {set i 0} {$i < 128} {incr i} { lappend out [format %02X [peek [expr {0xC000 + $i}]]] }
    puts stderr "RESULTS $out"
    exit
  }
  after time 0.5 check
}
after time 1 check
after time 120 { puts stderr "TIMEOUT"; exit }
TCL
version=$(openmsx -v 2>/dev/null | head -1)
for n in $names; do
    sjasmplus --nologo "$n.asm" >/dev/null
    out=$(timeout 300 openmsx -machine C-BIOS_MSX2 -carta "$n.rom" -script "$tcl" 2>&1 | grep -a '^RESULTS\|^TIMEOUT' | tail -1)
    case $out in
      RESULTS*) printf '%s, C-BIOS_MSX2\n%s\n' "$version" "${out#RESULTS }" >"$n.expect"
                echo "openmsx.sh: $n.expect" ;;
      *) echo "openmsx.sh: $n: no results ($out)" >&2; exit 1 ;;
    esac
done
