#!/bin/bash
# ports/mesa checked in MyNOS x86-64 under QEMU, drawn by the processor
# (no emulator has the Pis' V3D: README.md says how it is checked there):
#   1. at the console, no X and no desktop: tests/render's triangle and more
#   2. in the desktop: window (an OpenGL ES program's own window), then
#      Mesa's glxgears on Xmynos, its gears turning
# A disk of its own (never system/disk.img). About a minute.
# Usage: ports/mesa/check.sh   (after ports/mesa/build.sh x86_64,
# ports/xserver/build.sh and ports/xlibs/build.sh; XSERVER, XLIBSTAGE: other
# places of their stages). Screens: build/mesa-x86_64/shots.
set -eu
cd "$(dirname "$0")/../.."
root=$PWD b=build/mesa-x86_64; tree=build/x86_64/tree
xs=${XSERVER:-build/xserver-x86_64/stage} xl=${XLIBSTAGE:-build/xlibs-x86_64/stage/lib}
rel=$b/vm w=$root/$b/vm; rm -rf $w $b/shots; mkdir -p $w/m $w/l $b/shots
cp -r $b/stage/lib $b/stage/bin $b/tests $w/m/; cp $xl/lib{X11,Xext,Xau,xcb,Xrender}.so.* $w/l/; cp -r $xs $w/xs
cat > $w/a.sh <<'X'
cd /home/user
/usr/local/pkg/mesa/tests/triangle t.ppm 256 1 > a.log 2>&1
/usr/local/pkg/mesa/tests/more >> a.log 2>&1
echo ended >> a.log
X
cat > $w/x.sh <<'X'
cd /home/user
/usr/local/pkg/mesa/tests/window 3 > w.log 2>&1
/usr/local/pkg/xserver/bin/Xmynos :0 -ac > x.log 2>&1 &
sleep 3
DISPLAY=:0 /usr/local/pkg/mesa/bin/glxgears -info > g.log 2>&1
X
tools/in-container.sh dev sh -c "mkfs.fat -C -F 32 -n MYNOS $rel/disk.img $((256 * 1024)) >/dev/null && tools/disk-folders.sh $rel/disk.img &&
    mmd -i $rel/disk.img ::/local/pkg/xserver ::/local/pkg/mesa ::/local/pkg/xlibs ::/local/pkg/xlibs/lib &&
    mcopy -s -i $rel/disk.img $rel/xs/bin $rel/xs/xkb ::/local/pkg/xserver/ && mcopy -s -i $rel/disk.img $rel/m/lib $rel/m/bin $rel/m/tests ::/local/pkg/mesa/ &&
    mcopy -i $rel/disk.img $rel/l/* ::/local/pkg/xlibs/lib/ && mcopy -i $rel/disk.img $rel/a.sh $rel/x.sh ::/home/user/"
cd $tree
ARCH=x86_64 KVM=${KVM-1} DISK=$w/disk.img MEM=1024 POINTER=mouse tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/log" -monitor "unix:$w/mon,server,nowait" > $w/qemu.out 2>&1 &
q=$!
trap 'kill $q 2>/dev/null || true' EXIT
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$w/mon" >/dev/null; sleep 0.12; }
keys() { tools/type-keys.py $w/mon "$1"; }
i=0; while [ $i -lt 60 ] && ! grep -aq 'mynos:/' $w/log 2>/dev/null; do sleep 1; i=$((i + 1)); done
keys 'sh /home/user/a.sh\n'; sleep ${WAIT_A:-14}
keys 'gui\n'; sleep 8
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do mon "mouse_move -40 -40"; done     # the corner, then the menu's Terminal
mon "mouse_move 20 10"; mon "mouse_button 1"; mon "mouse_button 0"; sleep 1
mon "mouse_move 20 29"; mon "mouse_button 1"; mon "mouse_button 0"; sleep 3
keys 'sh /home/user/x.sh\n'; sleep 2; mon "screendump $w/window.ppm"
sleep 14; mon "screendump $w/gears1.ppm"; sleep 1; mon "screendump $w/gears2.ppm"; sleep 1
mon quit; sleep 1
cd "$root"
tools/in-container.sh dev sh -c "for f in a.log w.log x.log g.log t.ppm; do mcopy -o -i $rel/disk.img ::/home/user/\$f $rel/ || true; done"
for f in a w g; do echo "---- $f.log"; grep -v GL_EXTENSIONS $w/$f.log || true; done
for f in window gears1 gears2; do python3 tools/ppm2png.py $w/$f.ppm $b/shots/$f.png; done
python3 -I - "$w" <<'P'
import sys, re
w = sys.argv[1]
bad = 0
def is_(what, ok):
    global bad
    print(("ok   " if ok else "FAIL ") + what); bad += not ok
def ppm(f):
    d = open(w + "/" + f, "rb").read(); m = re.match(rb"P6\s+(\d+)\s+(\d+)\s+255\s", d)
    return int(m[1]), int(m[2]), d[m.end():]
def text(f):
    try: return open(w + "/" + f, errors="replace").read()
    except OSError: return ""
try:
    W, H, p = ppm("t.ppm"); at = lambda x, y: p[3 * (y * W + x):3 * (y * W + x) + 3]
    top, left, right, out = at(128, 40), at(40, 208), at(216, 208), at(5, 5)
    is_("triangle without X: red, green, blue corners", top[0] > 200 and left[1] > 200 and right[2] > 200 and max(out) < 60)
except Exception as e: is_("triangle without X (%s)" % e, False)
# (more's third, a scene of 2 million triangles, is wrong with softpipe on
# Linux too, at the same pixels: Mesa's, not judged here)
is_("textures, compute", len(re.findall(r"^texture, level \d: 0 pixels wrong", text("a.log"), re.M)) == 2 and "compute: 0 of 65536 wrong" in text("a.log"))
is_("a window without X, resized", re.search(r"[1-9]\d* frames", text("w.log")) is not None and "resized: right" in text("w.log") and "error" not in text("w.log"))
is_("glxgears counts its frames", re.search(r"[1-9]\d* frames in 5", text("g.log")) is not None)
a, b = ppm("gears1.ppm"), ppm("gears2.ppm")
n = sum(1 for i in range(0, len(a[2]), 3) if a[2][i:i + 3] != b[2][i:i + 3])
red = sum(1 for i in range(0, len(a[2]), 3) if a[2][i] > 150 and a[2][i + 1] < 60 and a[2][i + 2] < 60)
is_("its gears seen (%d red pixels) and turning (%d changed in a second)" % (red, n), red > 5000 and n > 2000)
sys.exit(bad != 0)
P
