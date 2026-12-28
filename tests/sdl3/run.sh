#!/bin/sh
# SDL 3's MyNOS driver, a program drawing on its window's surface
# (mynos-7wqy.46, after mynos-7wqy.41: the driver keeps one buffer for it):
# MyNOS boots headless in QEMU on a FAT disk of its own with sdl3test; in
# the graphical session's terminal, sdl3test --pattern draws a known
# pattern on the whole screen in pieces, each shown alone (the last ones at
# the pixels' first address, as SDL 2 programs through sdl2-compat), and says
# whether its surface's pixels kept their address from show to show; the
# screen, read back whole (screendump), must be the pattern
# (tests/sdl3/pattern.py). Lines "sdl3: ok ..." / "sdl3: FAIL ...", then
# "sdl3: done, N failed".
# Usage: tests/sdl3/run.sh SDL3TEST OUT   (run in the x86-64's tree, as the
# suite's sec_sdl3 does; KVM: empty emulates; SLOW: the waits so many
# times longer)
set -u
prog=$1 out=$2
slow=${SLOW:-1}
kvm=${KVM-1}; [ -w /dev/kvm ] || kvm=
rm -rf "$out"; mkdir -p "$out"
n=0
say() { echo "sdl3: $1"; }
ok() { say "ok    $1"; }
bad() { say "FAIL  $1"; n=$((n + 1)); }
mkfs.fat -C -F 32 -n MYNOS "$out/disk.img" $((64 * 1024)) >/dev/null &&
    tools/disk-folders.sh "$out/disk.img" && mmd -i "$out/disk.img" ::/home/user/sdl3 &&
    mcopy -i "$out/disk.img" "$prog" ::/home/user/sdl3/sdl3test ||
    { bad "the disk not made"; say "done, $n failed"; exit 1; }
log=$out/serial.txt mon=$out/mon; : > "$log"
ARCH=x86_64 KVM=$kvm MEM=512 DISK=$out/disk.img POINTER=mouse \
tools/run-qemu.sh mynos-runtime/ocamlrun services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$log" \
       -monitor "unix:$mon,server,nowait" > "$out/qemu.out" 2>&1 &
q=$!
trap 'kill $q 2>/dev/null; true' EXIT
i=0; while [ $i -lt $((120 * slow)) ] && ! grep -aq 'mynos:/' "$log"; do sleep 1; i=$((i + 1)); done
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$mon" >/dev/null; sleep 0.12; }
gx=512 gy=384                          # the pointer starts in the middle
to() {
    dx=$(($1 - gx)) dy=$(($2 - gy)); gx=$1 gy=$2
    while [ $dx -ne 0 ] || [ $dy -ne 0 ]; do
        sx=$dx sy=$dy
        [ $sx -gt 40 ] && sx=40; [ $sx -lt -40 ] && sx=-40
        [ $sy -gt 40 ] && sy=40; [ $sy -lt -40 ] && sy=-40
        mon "mouse_move $sx $sy"; dx=$((dx - sx)) dy=$((dy - sy))
    done
}
click() { to "$1" "$2"; mon "mouse_button 1"; mon "mouse_button 0"; }
tools/type-keys.py "$mon" 'gui\n'; sleep $((12 * slow))
click 20 10; sleep 1; click 40 39; sleep $((4 * slow))    # the menu, its terminal
tools/type-keys.py "$mon" '/home/user/sdl3/sdl3test --pattern --log /home/user/sdl3/pattern.txt\n'
# (the screen looked at until it is the pattern: at most 10 times)
i=0 seen=
while [ $i -lt 10 ]; do
    sleep $((3 * slow))
    mon "screendump $out/screen.ppm"; sleep 1
    if python3 tests/sdl3/pattern.py "$out/screen.ppm" > "$out/pattern.txt" 2>&1; then seen=yes; break; fi
    i=$((i + 1))
done
mon "sendkey esc"; sleep $((3 * slow))
mon quit; sleep 2; kill $q 2>/dev/null; q=
mcopy -o -i "$out/disk.img" ::/home/user/sdl3/pattern.txt "$out/log.txt" 2>/dev/null || : > "$out/log.txt"
if [ -n "$seen" ]; then ok "the screen read back whole is the pattern drawn in pieces ($(tail -1 "$out/pattern.txt" | sed 's/^pattern.py: //'))"
else bad "the screen read back whole is the pattern drawn in pieces"; sed 's/^/sdl3:   /' "$out/pattern.txt"; fi
if grep -aq "^pattern: drawn, .* the pixels kept" "$out/log.txt"; then ok "the surface's pixels kept their address from show to show ($(grep -a "^pattern: drawn" "$out/log.txt" | sed 's/^pattern: drawn, //; s/, the pixels kept//'))"
else bad "the surface's pixels kept their address from show to show ($(grep -a "^pattern:" "$out/log.txt" | head -2 | tr '\n' ' '))"; fi
if grep -aq "^pattern: the end" "$out/log.txt"; then ok "Esc ends it"; else bad "Esc ends it"; fi
say "done, $n failed"
[ $n -eq 0 ]
