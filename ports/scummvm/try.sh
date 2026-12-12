#!/bin/sh
# Try ScummVM (ports/scummvm) in MyNOS: a clean disk of its own (never
# system/disk.img; SIZE MB, 256 by default: games pass the 64 MB of the
# system's), build/scummvm-ARCH/stage/scummvm as /home/user/scummvm (the
# program, the engines' data in /home/user/scummvm/data), games in
# /home/user/games, MyNOS in a QEMU window. The games: GAMEDIR, a folder of
# the host's (one folder a game), or else three freeware ones that
# ScummVM's site gives (Lure of the Temptress, Beneath a Steel Sky's
# floppy version, Flight of the Amazon Queen's), fetched once into
# build/scummvm-src/games, their hashes fixed here. In MyNOS, start the
# graphical session (gui), open a Terminal, and type:
#   /home/user/scummvm/scummvm --add --recursive --path=/home/user/games
#   /home/user/scummvm/scummvm                (the launcher)
#   /home/user/scummvm/scummvm -p /home/user/games/lure lure    (a game at once)
# Saved games and scummvm.ini go under $HOME, /home/user.
# Usage: ports/scummvm/try.sh [ARCH]   (x86_64, the default; aarch64;
# i386); KVM=1 by default; MEM in MB (1024, the i386 512); SOUND as
# run-demo.sh's.
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
w=build/scummvm-$arch/vm
s=build/scummvm-$arch/stage
[ -x $s/scummvm/scummvm ] || { echo "try.sh: build it first (ports/scummvm/build.sh $arch)" >&2; exit 1; }
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    i386) tree=. ;;
    *) echo "try.sh: x86_64, aarch64 or i386" >&2; exit 2 ;;
esac
# (a GAMEDIR copied from a CD keeps its read-only folders: writable
# again, or rm cannot empty them, nor ScummVM save next to a game)
[ -d $w ] && chmod -R u+w $w
rm -rf $w; mkdir -p $w/games
if [ -n "${GAMEDIR:-}" ]; then
    cp -r "$GAMEDIR"/. $w/games/
    chmod -R u+w $w/games
else
    g=build/scummvm-src/games
    mkdir -p $g
    game() {   # folder url zip sha256 [the zip's own folder]
        [ -f $g/$3 ] || { curl -fsSL -o $g/$3.part "$2/$3" && mv $g/$3.part $g/$3; }
        echo "$4  $g/$3" | sha256sum -c --quiet
        mkdir -p $w/games/$1
        if [ -n "${5:-}" ]; then
            unzip -q -o $g/$3 "$5/*" -d $w/unz && cp -r $w/unz/$5/. $w/games/$1/ && rm -rf $w/unz
        else
            unzip -q -o $g/$3 -d $w/games/$1
        fi
    }
    x=https://downloads.scummvm.org/frs/extras
    game lure "$x/Lure%20of%20the%20Temptress" lure-1.1.zip \
        f3178245a1483da1168c3a11e70b65d33c389f1f5df63d4f3a356886c1890108 lure
    game sky "$x/Beneath%20a%20Steel%20Sky" BASS-Floppy-1.3.zip \
        d0bac1bd61747a67e885fa44b78c78887bf2b15d3dfa2790c483fad651078818
    game queen "$x/Flight%20of%20the%20Amazon%20Queen" FOTAQ_Floppy.zip \
        2e59de85f708cdb32bf85c85b394ac091c05f7647e856b71f5b3ae73fde761e0 FOTAQ_Floppy
    # the manuals and the copy protection's sheet stay on the host
    rm -f $w/games/lure/*.pdf $w/games/lure/*.PDF
fi
size=${SIZE:-256}
tools/in-container.sh dev sh -c "mkfs.fat -C -F 32 -n MYNOS $w/disk.img $((size * 1024)) >/dev/null && tools/disk-folders.sh $w/disk.img && mcopy -s -i $w/disk.img $s/scummvm ::/home/user/scummvm && mmd -i $w/disk.img ::/home/user/games && mcopy -s -i $w/disk.img $w/games/* ::/home/user/games/"
# NOBOOT=1: the disk only (ports/scummvm/check.sh boots it its own way)
[ -z "${NOBOOT:-}" ] || exit 0
# sound, as run-demo.sh chooses it: the host's audio, by a backend this
# QEMU has (SOUND= for none)
if [ -z "${SOUND+set}" ]; then
    backends=$(qemu-system-x86_64 -audiodev help 2>/dev/null)
    has() { printf '%s\n' "$backends" | grep -qx "$1"; }
    run=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
    if [ -S "$run/pipewire-0" ] && has pipewire; then SOUND=pipewire
    elif [ -S "$run/pulse/native" ] && has pa; then SOUND=pa
    elif [ -d /dev/snd ] && has alsa; then SOUND=alsa
    else SOUND=
    fi
fi
export SOUND
# The window: SDL's, with sound. Under QEMU's GTK window (10.2) the
# Sound Blaster's DMA, while it runs, keeps QEMU's main thread at 100%
# and the window is no longer redrawn: MyNOS seems frozen, its clock
# still, though it runs on (mynos-qih6.7, found with DOSBox). soundd
# pauses the card after 20 s of silence, but a game's music goes on.
# QEMU_DISPLAY=gtk to choose.
disp=${QEMU_DISPLAY-}
if [ -z "$disp" ] && [ -n "$SOUND" ] &&
   qemu-system-$arch -display help 2>/dev/null | grep -qx sdl; then disp=sdl; fi
mem=1024; [ $arch = i386 ] && mem=512       # (the i386's, as DOSBox's)
root=$(pwd)
cd $tree
ARCH=$arch KVM=${KVM-1} NET=1 DISK=$root/$w/disk.img MEM=${MEM:-$mem} tools/run-qemu.sh \
    "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk ${disp:+-- -display $disp}
