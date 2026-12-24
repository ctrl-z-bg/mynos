#!/bin/sh
# SDL 3's two ways of showing frames, measured (ports/sdl3,
# doc/decisions/sdl3.md): sdl3test on the whole screen, without waits or
# vsync, FRAMES frames (600), drawing with SDL's renderer; displayd's
# buffers (shown where they are) against attach and damage (copied by
# displayd), in turns, ROUNDS times each (3), in one boot of MyNOS headless
# in QEMU (check.sh's disk). The frames a second of each run, from their
# logs.
# Usage: ports/sdl3/bench.sh [ARCH]   (x86_64, the default; i386; aarch64)
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
case $arch in i386) tree=. ;; *) tree=build/$arch/tree ;; esac
s=build/sdl3-$arch/stage
w=$root/build/sdl3-$arch/bench
frames=${FRAMES:-600} rounds=${ROUNDS:-3}
[ -x $s/sdl3test ] || { echo "bench.sh: build it first (ports/sdl3/build.sh $arch)" >&2; exit 1; }
case $arch in aarch64) slow=${SLOW:-3} ;; *) slow=${SLOW:-1} ;; esac
z() { sleep $(($1 * slow)); }
mem=1024; [ $arch = i386 ] && mem=512
rm -rf "$w"; mkdir -p "$w"
rel=$(echo $w | sed "s|^$root/||")
tools/in-container.sh dev sh -c "mkfs.fat -C -F 32 -n MYNOS $rel/disk.img $((128 * 1024)) >/dev/null && tools/disk-folders.sh $rel/disk.img && mcopy -s -i $rel/disk.img $s ::/home/user/sdl3"
qemu=
trap '[ -n "$qemu" ] && kill $qemu 2>/dev/null; true' EXIT
cd $tree
ARCH=$arch KVM=${KVM-1} DISK=$w/disk.img MEM=${MEM:-$mem} SOUND= POINTER=mouse \
tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/log" \
       -monitor "unix:$w/mon,server,nowait" >"$w/qemu.out" 2>&1 &
qemu=$!
i=0
while [ $i -lt $((60 * slow)) ] && ! grep -aq 'mynos:/' "$w/log" 2>/dev/null; do
    sleep 1; i=$((i + 1))
done
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$w/mon" >/dev/null; sleep 0.12; }
keys() { cd "$root"; tools/type-keys.py "$w/mon" "$1"; cd - >/dev/null; }
gx=512 gy=384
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
keys 'gui\n'; z 12
click 20 10; z 1; click 40 39; z 4                  # a terminal
# each run ends by itself after its frames (RUN_WAIT seconds are enough)
r=1
while [ $r -le $rounds ]; do
    for way in buffers copy; do
        opt=; [ $way = copy ] && opt=--no-buffers
        keys "/home/user/sdl3/sdl3test --fast --full --frames $frames $opt --log /home/user/sdl3/$way$r.txt\n"
        z ${RUN_WAIT:-20}
    done
    r=$((r + 1))
done
mon quit; qemu=; sleep 2
cd "$root"
r=1
while [ $r -le $rounds ]; do
    for way in buffers copy; do
        tools/in-container.sh dev sh -c "mcopy -o -i $rel/disk.img ::/home/user/sdl3/$way$r.txt $rel/$way$r.txt" || true
    done
    r=$((r + 1))
done
for way in buffers copy; do
    printf '%-8s' $way
    for f in "$w"/$way*.txt; do
        sed -n 's/.*: \([0-9.]*\) a second/ \1/p' "$f" | tr -d '\n'
    done
    echo "  frames a second"
done
grep -h "output" "$w"/buffers1.txt | head -1
