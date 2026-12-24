#!/bin/sh
# SDL 3 (ports/sdl3) checked without a window, as ports/scummvm/check.sh
# does: a clean disk of its own (never system/disk.img) with
# build/sdl3-ARCH/stage in /home/user/sdl3, MyNOS headless in QEMU driven
# through its monitor (keys, the pointer, screen dumps), the sound card
# recorded. In the graphical session's terminal: sdl3test with a tone,
# typed at, clicked, scrolled, put on the whole screen and back, its text
# copied, the window moved, the whole screen at 640 x 480 (enlarged by the
# display) clicked in its middle, ended with Esc; sdl3test --surface (no
# renderer: only a square redrawn, the rest kept); sdl3test --stretch (a
# 320 x 200 texture enlarged, in its window and on the whole screen: the
# display's layer, SDL's log says); then SDL's testsprite.
# Their logs (/home/user/sdl3/log.txt, surface.txt, stretch.txt) are read
# back from the disk. The screens go to build/sdl3-ARCH/shots (PNG), the sound
# to build/sdl3-ARCH/shots/sound.wav.
# Usage: ports/sdl3/check.sh [ARCH]   (x86_64, the default; aarch64: QEMU's
# virt, emulated, every wait SLOW times longer, 3 by default; i386)
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
case $arch in i386) tree=. ;; *) tree=build/$arch/tree ;; esac
s=build/sdl3-$arch/stage
w=$root/build/sdl3-$arch/vm
out=$root/build/sdl3-$arch/shots
[ -x $s/sdl3test ] || { echo "check.sh: build it first (ports/sdl3/build.sh $arch)" >&2; exit 1; }
case $arch in aarch64) slow=${SLOW:-3} ;; *) slow=${SLOW:-1} ;; esac
z() { sleep $(($1 * slow)); }
mem=1024; [ $arch = i386 ] && mem=512
rm -rf "$w" "$out"; mkdir -p "$w" "$out"
rel=$(echo $w | sed "s|^$root/||")
tools/in-container.sh dev sh -c "mkfs.fat -C -F 32 -n MYNOS $rel/disk.img $((128 * 1024)) >/dev/null && tools/disk-folders.sh $rel/disk.img && mcopy -s -i $rel/disk.img $s ::/home/user/sdl3"
qemu=
trap '[ -n "$qemu" ] && kill $qemu 2>/dev/null; true' EXIT

cd $tree
ARCH=$arch KVM=${KVM-1} NET=1 DISK=$w/disk.img MEM=${MEM:-$mem} SOUND="wav:$out/sound.wav" POINTER=mouse \
tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/log" \
       -monitor "unix:$w/mon,server,nowait" >"$w/qemu.out" 2>&1 &
qemu=$!
i=0
while [ $i -lt $((60 * slow)) ] && ! grep -aq 'mynos:/' "$w/log" 2>/dev/null; do
    sleep 1; i=$((i + 1))
done
gx=512 gy=384                          # the pointer starts in the middle
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$w/mon" >/dev/null; sleep 0.12; }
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
keys() { tools/type-keys.py "$w/mon" "$1"; }
terminal() { click 20 10; z 1; click 40 39; z 4; }
shot() { mon "screendump $w/$1.ppm"; sleep 1
         python3 tools/ppm2png.py "$w/$1.ppm" "$out/$1.png"; echo "$out/$1.png"; }
# the focused window's close box (displayd draws it 0xD9534F)
closebox() { mon "screendump $w/c.ppm"; python3 -I "$root/ports/scummvm/closebox.py" "$w/c.ppm"; }
close() { xy=$(closebox); [ -n "$xy" ] && click $xy; }

keys 'gui\n'; z 12
terminal
keys '/home/user/sdl3/sdl3test --tone --log /home/user/sdl3/log.txt\n'; z 6
shot window
# into the window: below and left of its close box (480 x 300)
xy=$(closebox)
if [ -n "$xy" ]; then
    set -- $xy
    click $(($1 - 240)) $(($2 + 150)); z 1
    mon "mouse_move 0 0 1"; mon "mouse_move 0 0 -1"
    to $(($1 - 100)) $(($2 + 80)); z 1
fi
keys 'Hi!'; z 1
shot typed
mon "sendkey f"; z 3
shot fullscreen
mon "sendkey f"; z 3
shot back
mon "sendkey c"; z 1
mon "sendkey p"; z 2
shot moved
# 640 x 480 on the whole screen, enlarged by the display: a click in the
# middle of the screen is the middle of the mode
mon "sendkey m"; z 3
shot mode
click 512 384; z 1
mon "sendkey m"; z 3
mon "sendkey esc"; z 3
shot ended
# on the surface, no renderer: the bars drawn once, then only the square
keys '/home/user/sdl3/sdl3test --surface --log /home/user/sdl3/surface.txt\n'; z 5
xy=$(closebox)
if [ -n "$xy" ]; then
    set -- $xy
    to $(($1 - 300)) $(($2 + 100)); z 1
    to $(($1 - 120)) $(($2 + 200)); z 1
    click $(($1 - 240)) $(($2 + 150)); z 1
fi
shot surface
mon "sendkey esc"; z 3
# a texture enlarged: in the window, then on the whole screen
keys '/home/user/sdl3/sdl3test --stretch --log /home/user/sdl3/stretch.txt\n'; z 5
shot stretch
mon "sendkey f"; z 3
to 600 300; z 1
shot stretchfull
mon "sendkey f"; z 3
mon "sendkey esc"; z 3
# (SDL's tests find their pictures in the folder they are started from)
keys 'cd /home/user/sdl3; ./testsprite --renderer software\n'; z 8
shot testsprite
close; z 3; close; z 2
mon quit; qemu=; sleep 2
cd "$root"
tools/in-container.sh dev sh -c "mcopy -o -i $rel/disk.img ::/home/user/sdl3/log.txt build/sdl3-$arch/shots/log.txt; mcopy -o -i $rel/disk.img ::/home/user/sdl3/surface.txt build/sdl3-$arch/shots/surface.txt; mcopy -o -i $rel/disk.img ::/home/user/sdl3/stretch.txt build/sdl3-$arch/shots/stretch.txt" || true
echo "---- sdl3test's log"; cat "$out/log.txt" 2>/dev/null || echo "(none)"
echo "---- sdl3test --surface's log"; cat "$out/surface.txt" 2>/dev/null || echo "(none)"
echo "---- sdl3test --stretch's log"; cat "$out/stretch.txt" 2>/dev/null || echo "(none)"
ls -l "$out"
