#!/bin/sh
# run.sh: the machine's time zone (mynos-fskb, doc/decisions/time-zone.md) in the
# whole system, started less than two minutes before Rome's summer time begins.
# Lines "zone: ... ok" or "FAIL". In the mynos-test container, from the top of
# the tree
set -eu
out=$(mktemp -d "${TMPDIR:-/tmp}/zone.XXXXXX"); trap 'rm -rf "$out"' EXIT
log=$out/log; : > "$log"
cp tests/fat/fat16.img "$out/system.img"
mmd -i "$out/system.img" ::/etc ::/home ::/home/user > /dev/null 2>&1 || true
mcopy -o -i "$out/system.img" tests/zone/check.byte ::/home/user/check.byte
DISK=$out/system.img MEM=${MEM:-288} timeout "${LIMIT:-240}" tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$log" -monitor "unix:$out/mon,server,nowait" \
       -rtc base=2027-03-28T00:58:20 > "$out/qemu" 2>&1 & q=$!
until_() { i=0; while [ $i -lt "$2" ] && kill -0 $q 2>/dev/null && ! grep -aq "$1" "$log"; do sleep 0.5; i=$((i + 1)); done; }
until_ 'mynos:/' 300; sleep 2
say() { tools/type-keys.py "$out/mon" "$1\\n"; }
say 'date; date zone; date zone Europe/Nowhere; date zone Europe/Rome; date zone; date'
say 'cd /home/user; ./check.byte; TZ=America/New_York ./check.byte; touch -d "2027-07-01 12:30" a; ls -l a; date -u; echo first-ended'
until_ '^first-ended' 120
sleep "${NIGHT:-85}"
say 'echo night; date; touch -d "2027-03-28 02:30" b; ls -l b; cat /etc/timezone; echo zone-ended'
until_ '^zone-ended' 60
sleep 0.5; kill $q 2>/dev/null || true; wait $q 2>/dev/null || true
tr -d '\r' < "$log" > "$out/said"
[ -n "${OUT:-}" ] && cp "$out/said" "$OUT.log"
is() { grep -aq "$2" "$out/said" && echo "zone: $1: ok" || echo "zone: $1: FAIL"; }
is "UTC until one is set" '^Sun 2027-03-28 00:5[0-9]:[0-9]* UTC'
is "a zone that is not there" 'Europe/Nowhere: no such time zone'
is "Rome, in winter" '^Sun 2027-03-28 01:5[0-9]:[0-9]* CET'
is "the C library follows /etc/localtime" '^zone-check: Europe/Rome: 2921 the same, 0 other; July.s midnight is 02:00'
is "and TZ" '^zone-check: America/New_York: 2921 the same, 0 other; July.s midnight is 20:00'
is "touch and ls" ' 2027-07-01 12:30  a'
is "date -u" '^Sun 2027-03-28 00:5[0-9]:[0-9]* UTC'
is "summer time begins by itself" '^Sun 2027-03-28 03:0[0-9]:[0-9]* CEST'
is "an hour that is not there" ' 2027-03-28 0[13]:30  b'
