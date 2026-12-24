#!/bin/sh
# ScummVM (ports/scummvm) checked without a window: try.sh's disk, MyNOS
# headless in QEMU driven through its monitor as tools/screenshots.sh
# does (keys, the pointer, screen dumps), the Sound Blaster recorded.
# In the graphical session's terminal: the games added (--add), then
# Lure of the Temptress started (-p), clicked through, put on the whole
# screen (Alt+Enter: its picture enlarged by the display, a layer, which
# SDL's video log says in the terminal) and back; ScummVM's log
# (/var/cache/scummvm/logs) and scummvm.ini read back from the disk.
# The screens go to build/scummvm-ARCH/shots (PNG), the sound to
# build/scummvm-ARCH/shots/sound.wav.
# Usage: ports/scummvm/check.sh [ARCH]   (x86_64, the default; i386, in
# 512 MB; aarch64:
# QEMU's virt, emulated, so every wait is SLOW times longer, 3 by
# default, and no sound card)
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
case $arch in i386) tree=. ;; *) tree=build/$arch/tree ;; esac
w=$root/build/scummvm-$arch/vm
out=$root/build/scummvm-$arch/shots
case $arch in aarch64) slow=${SLOW:-3} ;; *) slow=${SLOW:-1} ;; esac
z() { sleep $(($1 * slow)); }
mem=1024; [ $arch = i386 ] && mem=512       # (the i386's, as try.sh's)
NOBOOT=1 SOUND= ports/scummvm/try.sh "$arch"
rm -rf "$out"; mkdir -p "$out"
qemu=
trap '[ -n "$qemu" ] && kill $qemu 2>/dev/null; true' EXIT

cd $tree
rm -f "$w/log" "$w/mon"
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
# the MyNOS menu's first item: a terminal window
terminal() { click 20 10; z 1; click 40 39; z 4; }
shot() { mon "screendump $w/$1.ppm"; sleep 1
         python3 tools/ppm2png.py "$w/$1.ppm" "$out/$1.png"; echo "$out/$1.png"; }

# the focused window's close box (displayd draws it 0xD9534F): clicked,
# which ends the program as its close does
close() {
    mon "screendump $w/c.ppm"
    xy=$(python3 -I "$root/ports/scummvm/closebox.py" "$w/c.ppm")
    [ -n "$xy" ] && click $xy
}

keys 'gui\n'; z 12
terminal
keys '/home/user/scummvm/scummvm --add --recursive --path=/home/user/games\n'; z ${ADD_WAIT:-30}
shot add
close; z 2
# the launcher: the games added, listed
terminal
keys '/home/user/scummvm/scummvm\n'; z ${GAME_WAIT:-25}
shot launcher
close; z 5; close; z 2
# Lure of the Temptress at once: its intro, a click, Esc to the game
terminal
keys 'export SDL_LOGGING=video=debug\n'; z 1
keys '/home/user/scummvm/scummvm -p /home/user/games/lure lure\n'; z ${GAME_WAIT:-25}
shot lure1
click 400 300; z 8
shot lure2
mon "sendkey esc"; z 8
shot lure3
mon "sendkey alt-ret"; z 5
shot lurefull
mon "sendkey alt-ret"; z 5
shot lureback
close; z 5
shot lurelog
close; z 2
# Beneath a Steel Sky (sky.cpt from the data folder) and Flight of the
# Amazon Queen (queen.tbl), by their targets in scummvm.ini
for g in sky queen; do
    terminal
    keys "/home/user/scummvm/scummvm $g\n"; z ${GAME_WAIT:-25}
    shot ${g}1
    mon "sendkey esc"; z 8
    shot ${g}2
    close; z 5; close; z 2
done
mon quit; qemu=; sleep 2
cd "$root"
# what ScummVM wrote on the disk
tools/in-container.sh dev sh -c "mcopy -o -i $(echo $w | sed "s|^$root/||")/disk.img ::/var/cache/scummvm/logs/scummvm.log build/scummvm-$arch/shots/scummvm.log; mcopy -o -i $(echo $w | sed "s|^$root/||")/disk.img ::/home/user/.config/scummvm/scummvm.ini build/scummvm-$arch/shots/scummvm.ini" || true
ls -l "$out"
