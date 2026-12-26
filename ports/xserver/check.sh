#!/bin/sh
# Xmynos -rooted's clipboard (mynos-opkq): the whole X screen in one window
# of displayd's, inside MyNOS's graphical session, and what is copied goes
# both ways between X programs and MyNOS's while that window has the keys.
# A clean disk of its own (never system/disk.img) with build/xserver-ARCH's
# stage in /usr/local/pkg/xserver and its test program (xcliptest: both
# sides, no mouse needed) in /home/user; MyNOS headless in QEMU driven
# through its monitor. In the session's terminal, t.sh:
#   1. MyNOS copies, X (its window given the keys) pastes it;
#   2. X copies, MyNOS pastes it;
#   3. MyNOS copies again while the terminal has the keys, then X's window
#      is given them back and X pastes the new one.
# Its results (/home/user/r.txt) and X's log are read back from the disk;
# the screens go to build/xserver-ARCH/shots (PNG).
# Usage: ports/xserver/check.sh [ARCH]   (x86_64, the default)
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
case $arch in i386) tree=. ;; *) tree=build/$arch/tree ;; esac
s=build/xserver-$arch/stage
t=build/xserver-$arch/test/xcliptest
w=$root/build/xserver-$arch/vm
out=$root/build/xserver-$arch/shots
[ -x $s/bin/Xmynos ] && [ -x $t ] || { echo "check.sh: build it first (ports/xserver/build.sh $arch)" >&2; exit 1; }
z() { sleep "$1"; }
rm -rf "$w" "$out"; mkdir -p "$w" "$out"
rel=$(echo $w | sed "s|^$root/||")
# (the waits in t.sh are this script's clicks: each step has its own)
cat > $w/t.sh <<'X'
P=/usr/local/pkg/xserver
T=/home/user/xcliptest
cd /home/user
$T mynos-set copied-in-MyNOS
$P/bin/Xmynos :0 -rooted -geometry 640x400 -ac > /home/user/x.log 2>&1 &
sleep 4
DISPLAY=:0 $P/bin/xeyes -geometry 200x150+40+40 &
sleep 10
echo 1-x-get >> /home/user/r.txt
DISPLAY=:0 $T x-get >> /home/user/r.txt
DISPLAY=:0 $T x-set copied-in-X 3
echo 2-mynos-get >> /home/user/r.txt
$T mynos-get >> /home/user/r.txt
sleep 10
$T mynos-set second-from-MyNOS
sleep 10
echo 3-x-get >> /home/user/r.txt
DISPLAY=:0 $T x-get >> /home/user/r.txt
echo done >> /home/user/r.txt
X
tools/in-container.sh dev sh -c "mkfs.fat -C -F 32 -n MYNOS $rel/disk.img $((128 * 1024)) >/dev/null && tools/disk-folders.sh $rel/disk.img &&
    mmd -i $rel/disk.img ::/local/pkg/xserver && mcopy -s -i $rel/disk.img $s/bin $s/xkb ::/local/pkg/xserver/ &&
    mcopy -i $rel/disk.img $t $rel/t.sh ::/home/user/"
qemu=
trap '[ -n "$qemu" ] && kill $qemu 2>/dev/null; true' EXIT

cd $tree
ARCH=$arch KVM=${KVM-1} DISK=$w/disk.img MEM=${MEM:-1024} POINTER=mouse \
tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/log" \
       -monitor "unix:$w/mon,server,nowait" >"$w/qemu.out" 2>&1 &
qemu=$!
i=0
while [ $i -lt 60 ] && ! grep -aq 'mynos:/' "$w/log" 2>/dev/null; do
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
shot() { mon "screendump $w/$1.ppm"; sleep 1
         python3 tools/ppm2png.py "$w/$1.ppm" "$out/$1.png"; echo "$out/$1.png"; }
# the focused window's close box (displayd draws it 0xD9534F)
closebox() { mon "screendump $w/c.ppm"; python3 -I "$root/ports/scummvm/closebox.py" "$w/c.ppm"; }

keys 'gui\n'; z 12
click 20 10; z 1; click 40 39; z 4      # a terminal
term=$(closebox)
keys 'sh /home/user/t.sh\n'; z 6
shot rooted
xwin=$(closebox)
echo "check.sh: the terminal's close box at ${term:-?}, X's at ${xwin:-?}"
# 1. X's window given the keys: inside it, away from xeyes
if [ -n "$xwin" ]; then set -- $xwin; click $(($1 - 100)) $(($2 + 300)); fi
z 14                                    # 1 and 2 done (t.sh: 10 s, then x-set's 3)
shot xkeys
# 3. the terminal given the keys (its title bar: X's window is over the
# rest of it), MyNOS copies, X's window given them back (its place in the
# top bar, the third: Welcome, Terminal, X :0)
if [ -n "$term" ]; then set -- $term; click $(($1 - 400)) $2; fi
z 1
echo "check.sh: after the terminal's title, the focused close box at $(closebox)"
z 7
shot termkeys
click 600 12
z 1
echo "check.sh: after X's place in the top bar, the focused close box at $(closebox)"
z 11
shot end
mon quit; qemu=; sleep 2
cd "$root"
tools/in-container.sh dev sh -c "mcopy -o -i $rel/disk.img ::/home/user/r.txt build/xserver-$arch/shots/r.txt; mcopy -o -i $rel/disk.img ::/home/user/x.log build/xserver-$arch/shots/x.log" || true
echo "---- t.sh's results"; cat "$out/r.txt" 2>/dev/null || echo "(none)"
echo "---- X's log (the end)"; tail -15 "$out/x.log" 2>/dev/null || echo "(none)"
ok=1
for want in 'copied-in-MyNOS' 'copied-in-X' 'second-from-MyNOS'; do
    grep -qx "$want" "$out/r.txt" 2>/dev/null || { echo "check.sh: not pasted: $want"; ok=0; }
done
[ $ok = 1 ] && echo "check.sh: the clipboard goes both ways" || exit 1
