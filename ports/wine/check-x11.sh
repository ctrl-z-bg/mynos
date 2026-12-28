#!/bin/sh
# Wine's X11 driver on Xmynos (mynos-m3mx.23): a Windows program's window
# in MyNOS's graphical session. A clean disk of its own (never
# system/disk.img) with what the packages would install: Wine
# (build/wine-ARCH/stage) in /usr/local/pkg/wine, X's client libraries
# (build/xlibs-ARCH/stage) in /usr/local/pkg/xlibs, the X server
# (build/xserver-ARCH/stage) in /usr/local/pkg/xserver, FreeType and what
# it needs (pkgsrc's, unpacked by ports/wine/build.sh in build/wine-ARCH/ft)
# in /usr/local/lib under their sonames. MyNOS headless in QEMU, driven
# through its monitor: the session started, a terminal opened, t.sh typed;
# t.sh starts Xmynos, makes Wine's prefix (wineboot: over two minutes the
# first time) and starts notepad; then keys are typed into notepad's window.
# The screens go to build/wine-ARCH/x11/shots (PNG): boot (wineboot's
# window), typed (notepad with the text), end; with wineboot's output,
# notepad's errors and X's log. Look at the screens: nothing here reads
# what is on them.
# Usage: ports/wine/check-x11.sh [ARCH]   (x86_64, the only one)
# FIRST: seconds from t.sh to the keys (default 300: wineboot, then notepad)
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
tree=build/$arch/tree
for d in build/wine-$arch/stage build/xlibs-$arch/stage build/xserver-$arch/stage build/wine-$arch/ft; do
    [ -d $d ] || { echo "check-x11.sh: no $d: ports/wine/build.sh and ports/xserver/build.sh first" >&2; exit 1; }
done
rel=build/wine-$arch/x11
w=$root/$rel
out=$w/shots
rm -rf "$w"; mkdir -p "$w/lib" "$out"
# FreeType and what it needs, each under its soname (no links on MyNOS's disks)
for f in build/wine-$arch/ft/lib/*.so*; do
    [ -f "$f" ] || continue
    so=$(readelf -d "$f" 2>/dev/null | sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p')
    [ -n "$so" ] && [ ! -f "$w/lib/$so" ] && cp -L "$f" "$w/lib/$so"
done
cat > $w/t.sh <<'X'
mkdir /tmp/w
mkdir /tmp/w/wp
export WINEPREFIX=/tmp/w/wp WINESERVER=/usr/local/pkg/wine/bin/wineserver
W=/usr/local/pkg/wine/lib/wine/x86_64-unix/wine
/usr/local/pkg/xserver/bin/Xmynos :0 -ac > /home/user/x.log 2>&1 &
sleep 4
export DISPLAY=:0
WINEDEBUG=-all $W wineboot >> /home/user/boot.txt 2>&1
echo rc $? >> /home/user/boot.txt
sleep 15
WINEDEBUG=err+all,fixme-all $W notepad > /home/user/np.txt 2> /home/user/np.err &
X
tools/in-container.sh dev sh -c "mkfs.fat -C -F 32 -n MYNOS $rel/disk.img $((768 * 1024)) >/dev/null && tools/disk-folders.sh $rel/disk.img &&
    (mmd -i $rel/disk.img ::/local/pkg || :) && (mmd -i $rel/disk.img ::/local/lib || :) &&
    mmd -i $rel/disk.img ::/local/pkg/wine ::/local/pkg/xlibs ::/local/pkg/xserver &&
    mcopy -s -i $rel/disk.img build/wine-$arch/stage/usr/local/pkg/wine/* ::/local/pkg/wine/ &&
    mcopy -s -i $rel/disk.img build/xlibs-$arch/stage/lib ::/local/pkg/xlibs/ &&
    mcopy -s -i $rel/disk.img build/xserver-$arch/stage/bin build/xserver-$arch/stage/xkb ::/local/pkg/xserver/ &&
    mcopy -i $rel/disk.img $rel/lib/* ::/local/lib/ &&
    mcopy -i $rel/disk.img $rel/t.sh ::/home/user/"
qemu=
trap '[ -n "$qemu" ] && kill $qemu 2>/dev/null; true' EXIT

cd $tree
ARCH=$arch KVM=${KVM-1} SMP=4 DISK=$w/disk.img MEM=${MEM:-2048} VIRTIO=1 POINTER=mouse \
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
keys() { python3 tools/type-keys.py "$w/mon" "$1"; }
shot() { mon "screendump $w/$1.ppm"; sleep 1
         python3 tools/ppm2png.py "$w/$1.ppm" "$out/$1.png"; rm -f "$w/$1.ppm"; echo "$out/$1.png"; }

keys 'gui\n'; sleep 12
click 20 10; sleep 1; click 40 39; sleep 4      # a terminal
keys 'sh /home/user/t.sh\n'
sleep 90; shot boot                             # wineboot's window
sleep $((${FIRST:-300} - 90))
keys 'Hello from MyNOS'; sleep 3                # into notepad, which has the keys
shot typed
sleep 20; shot end
mon quit; qemu=; sleep 2
cd "$root"
for f in boot.txt np.err x.log; do
    tools/in-container.sh dev mcopy -o -i $rel/disk.img ::/home/user/$f $rel/shots/$f >/dev/null 2>&1 || true
done
rm -f $w/disk.img
echo "---- wineboot"; cat $out/boot.txt 2>/dev/null || echo "(none)"
echo "---- notepad's errors"; grep -v menubuilder $out/np.err 2>/dev/null | head -20
echo "---- X's log (the end)"; tail -5 $out/x.log 2>/dev/null || echo "(none)"
