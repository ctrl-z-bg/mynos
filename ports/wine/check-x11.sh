#!/bin/sh
# Wine's X11 driver on Xmynos (mynos-m3mx.23): a Windows program's window
# in MyNOS's graphical session. A clean disk of its own (never
# system/disk.img), ext2 as the README advises (Wine's prefix, ~/.wine, has
# symbolic links: FAT has none), with what the packages would install: Wine
# (build/wine-ARCH/stage) in /usr/local/pkg/wine, X's client libraries
# (build/xlibs-ARCH/stage) in /usr/local/pkg/xlibs, the X server
# (build/xserver-ARCH/stage) in /usr/local/pkg/xserver, FreeType and what
# it needs (pkgsrc's, unpacked by ports/wine/build.sh in build/wine-ARCH/ft)
# in /usr/local/lib under their sonames. MyNOS headless in QEMU, driven
# through its monitor: the session started, a terminal opened, t.sh typed;
# t.sh starts Xmynos, makes Wine's prefix in /home/user/.wine (wineboot:
# over two minutes the first time; mscoree and mshtml off: no dialog
# offering Wine's Mono and Gecko, which took the keys, mynos-m3mx.30) and
# starts notepad; then keys are typed into notepad's window.
# The screens go to build/wine-ARCH/x11/shots (PNG): boot (wineboot's
# window), typed (notepad with the text), end; with wineboot's output,
# notepad's errors, the X extensions Wine found (its traces) and X's log.
# Look at the screens: nothing here reads what is on them.
# PKGSRC=DIR: Wine as pkgsrc builds it instead (mynos-m3mx.8,
# ports/pkgsrc/pkgs/emulators/wine-mynos): DIR's archives (wine-11.0.tgz
# and the packages it needs: libX11, libXext, libXrender, freetype2...) made
# a repository in /usr/local/repo (tools/pkg-build-pkgsrc.sh), and pkg
# installs wine from it at the console before the session starts; its
# output in shots/pkg.txt. X's libraries stay as above; the X server is its
# package (ports/xserver/package, this processor's only) in the same
# repository, which pkg installs as wine needs it (ports/pkgsrc/needs,
# mynos-m3mx.34).
# Fonts (mynos-m3mx.34): ports/wine/tests/fonts.c, built with llvm-mingw
# (build/wine-ARCH/llvm-mingw, ports/wine/build.sh's) if it is there, runs
# after wineboot: the families a Windows program finds, the font it gets
# for Arial, Times New Roman, Courier New, DejaVu Sans (shots/fonts.txt).
# NODISPLAY=1 (with PKGSRC): no graphical session, no X: at the console,
# after pkg, `wine cmd /c echo` (the prefix made there: minutes), then
# `wine notepad`, which must say how to start X (shots/nd.txt).
# APP=PROGRAM: another program in notepad's place, typed into the same way
# (APP='C:\\windows\\syswow64\\notepad.exe': the 32-bit one, WoW64, with
# a Wine that has its 32-bit half, 11.0nb3; mynos-m3mx.31).
# EXTRA=DIR: DIR's files on the disk too, in /home/user/extra (a program and
# its data for APP: Z:\\home\\user\\extra\\...). KEYS: what is typed into
# the window instead of "Hello from MyNOS"; CLICK="X Y": a click there first
# (a window that has not the keys by itself: a game's, borderless). HOLD="K
# ...": QEMU key names pressed 300 ms each, one after the other (a game that
# reads its keys once a frame misses a press and release between two). SOUND=wav:FILE (tools/run-qemu.sh's):
# the sound card recorded.
# GL=1 (with PKGSRC, a Wine with OpenGL: 11.0nb4, mynos-rawl.17): APP is
# tests/gl.c (OpenGL, then Direct3D 9, each picture read back), for three minutes
# (GL_LOOP); GL=32 its 32-bit build. MyNOS's mesa package (ports/mesa/package,
# build/mesa-ARCH/stage) goes into the repository: wine needs it. Its lines
# in shots/np.txt; screens gl1-gl4 while it runs; VirtualGL's own words
# (VGL_VERBOSE) in np.err. XDEBUG=CHANNELS: Wine's debug channels for APP too
# (+wgl: its pixel formats). VGLTRACE=1: VirtualGL's calls traced (VGL_TRACE).
# PRE='LINE': a line of t.sh's before the program ($W is wine: $W reg add ...).
# Usage: ports/wine/check-x11.sh [ARCH]   (x86_64, the only one)
# FIRST: seconds from t.sh to the keys (default 300: wineboot, then notepad)
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
tree=build/$arch/tree
pk=${PKGSRC:+$(cd "$PKGSRC" && pwd)}
need="build/xlibs-$arch/stage build/xserver-$arch/stage"
[ -n "$pk" ] || need="build/wine-$arch/stage build/wine-$arch/ft $need"
for d in $need; do
    [ -d $d ] || { echo "check-x11.sh: no $d: ports/wine/build.sh and ports/xserver/build.sh first" >&2; exit 1; }
done
rel=build/wine-$arch/x11
w=$root/$rel
out=$w/shots
rm -rf "$w"; mkdir -p "$w/lib" "$out"
# FreeType and what it needs, each under its soname (no links on MyNOS's disks)
for f in $( [ -n "$pk" ] || echo build/wine-$arch/ft/lib/*.so* ); do
    [ -f "$f" ] || continue
    so=$(readelf -d "$f" 2>/dev/null | sed -n 's/.*(SONAME).*\[\(.*\)\]/\1/p')
    [ -n "$so" ] && [ ! -f "$w/lib/$so" ] && cp -L "$f" "$w/lib/$so"
done
if [ -n "$pk" ]; then
    echo 'export WINESERVER=/usr/local/bin/wineserver; W=/usr/local/bin/wine' > $w/t.sh
    cat > $w/nd.sh <<'X'
export WINESERVER=/usr/local/bin/wineserver WINEPREFIX=/home/user/.wine-nd
export WINEDLLOVERRIDES='mscoree,mshtml='
/usr/local/bin/wine cmd /c echo console-ok > /home/user/nd.txt 2>&1
echo cmd-rc $? >> /home/user/nd.txt
/usr/local/bin/wine notepad >> /home/user/nd.txt 2>&1 &
sleep 40
/usr/local/bin/wineserver -k
echo nd-ended
X
else
    echo 'export WINESERVER=/usr/local/pkg/wine/bin/wineserver; W=/usr/local/pkg/wine/lib/wine/x86_64-unix/wine' > $w/t.sh
fi
case ${GL:-} in
    1) APP=${APP:-'Z:\home\user\gl.exe'}; echo 'export GL_LOOP=180' >> $w/t.sh ;;
    32) APP=${APP:-'Z:\home\user\gl32.exe'}; echo 'export GL_LOOP=180' >> $w/t.sh ;;
esac
printf "APP='%s'\n" "${APP:-notepad}" >> $w/t.sh
printf "XD='%s'\n" "${XDEBUG:-}" >> $w/t.sh
[ -z "${GL:-}" ] || echo 'export VGL_VERBOSE=1' >> $w/t.sh
[ -z "${VGLTRACE:-}" ] || echo 'export VGL_TRACE=1' >> $w/t.sh
cat >> $w/t.sh <<'X'
/usr/local/pkg/xserver/bin/Xmynos :0 -ac > /home/user/x.log 2>&1 &
sleep 4
export DISPLAY=:0
export WINEDLLOVERRIDES='mscoree,mshtml='
WINEDEBUG=-all $W wineboot >> /home/user/boot.txt 2>&1
echo rc $? >> /home/user/boot.txt
[ ! -f /home/user/fonts.exe ] || $W /home/user/fonts.exe > /home/user/fonts.txt 2>&1
sleep 15
X
# (PRE: a line run before the program, as Wine's user: a registry setting)
[ -z "${PRE:-}" ] || printf '%s\n' "$PRE" >> $w/t.sh
echo 'WINEDEBUG=err+all,fixme-all,warn+cursor,trace+cursor,trace+xrandr,trace+clipboard${XD:+,$XD} $W "$APP" > /home/user/np.txt 2> /home/user/np.err &' >> $w/t.sh
# the disk's files in a folder, then an ext2 volume made of it (1.5 GB:
# 203 MB of Wine, the prefix's 350 MB and room)
r=$w/root
mkdir -p $r/local/pkg/xlibs $r/local/pkg/xserver $r/local/lib $r/home/user
if [ -n "$pk" ]; then
    # (the X server's package first: its index, which pkgsrc's entries join)
    # (a spec's path relative to the tree: pkg-build-native.sh reads ./SPEC)
    sed "s/^ARCHS=.*/ARCHS=$arch/" ports/xserver/package > $rel/xserver.package
    # (OpenGL's, which wine needs from 11.0nb4: and its xlibs, the package;
    # in one call: each call writes the index anew)
    specs=$rel/xserver.package
    if [ -d build/mesa-$arch/stage ]; then
        sed "s/^ARCHS=.*/ARCHS=$arch/" ports/xlibs/package > $rel/xlibs.package
        sed "s/^ARCHS=.*/ARCHS=$arch/" ports/mesa/package > $rel/mesa.package
        specs="$specs $rel/xlibs.package $rel/mesa.package"
    fi
    tools/pkg-build-native.sh $r/local/repo $specs | tail -3
    tools/pkg-build-pkgsrc.sh $r/local/repo "$pk"/*.tgz | tail -1
    cp $r/local/repo/index-*.json $r/local/repo/index.json
else
    mkdir -p $r/local/pkg/wine
    cp -R build/wine-$arch/stage/usr/local/pkg/wine/. $r/local/pkg/wine/
fi
# (xlibs by hand, unless pkg installs its package: with mesa's, above)
[ -n "$pk" ] && [ -d build/mesa-$arch/stage ] || cp -R build/xlibs-$arch/stage/lib $r/local/pkg/xlibs/
[ -n "$pk" ] || cp -R build/xserver-$arch/stage/bin build/xserver-$arch/stage/xkb $r/local/pkg/xserver/
cc=build/wine-$arch/llvm-mingw/bin/$arch-w64-mingw32-clang
[ ! -x $cc ] || $cc -O2 -o $r/home/user/fonts.exe ports/wine/tests/fonts.c -lgdi32
if [ -n "${GL:-}" ]; then
    $cc -O2 -o $r/home/user/gl.exe ports/wine/tests/gl.c -lopengl32 -lgdi32 -ld3d9
    build/wine-$arch/llvm-mingw/bin/i686-w64-mingw32-clang -O2 -o $r/home/user/gl32.exe ports/wine/tests/gl.c -lopengl32 -lgdi32 -ld3d9
fi
[ ! -f $w/nd.sh ] || cp $w/nd.sh $r/home/user/
cp $w/lib/* $r/local/lib/ 2>/dev/null || true
cp $w/t.sh $r/home/user/
[ -z "${EXTRA:-}" ] || { mkdir -p $r/home/user/extra; cp -R "$EXTRA"/. $r/home/user/extra/; }
tools/in-container.sh test tools/ext2-disk.py make $rel/disk.img 1536 $rel/root
rm -rf "$r"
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

if [ -n "$pk" ]; then                  # pkg installs Wine, as the administrator
    keys 'export MYNOS_PKG_URL=/usr/local/repo\n'; sleep 1
    # (mesa too when the repository has it: its xlibs is then the package's)
    what=wine; [ -z "$pk" ] || [ ! -d $root/build/mesa-$arch/stage ] || what='mesa wine'
    keys "pkg install $what > /tmp/pkg.txt 2>&1; echo pkg-ended-\$?; tail -3 /tmp/pkg.txt\n"
    i=0; while [ $i -lt 600 ] && ! grep -aq 'pkg-ended-[0-9]' "$w/log"; do sleep 1; i=$((i + 1)); done
    grep -a -A3 'pkg-ended-[0-9]' "$w/log" | tr -d '\r' > $out/pkg.txt || echo "(pkg did not end)" > $out/pkg.txt
fi
if [ -n "${NODISPLAY:-}" ]; then               # no X: at the console
    keys 'sh /home/user/nd.sh\n'
    i=0; while [ $i -lt 900 ] && ! grep -aq '^nd-ended' "$w/log"; do sleep 1; i=$((i + 1)); done
    [ $i -lt 900 ] || echo "(nd.sh did not end in 900 s)" > $out/nd-timeout.txt
    shot nodisplay
else
keys 'gui\n'; sleep 12
click 20 10; sleep 1; click 40 39; sleep 4      # a terminal
keys 'sh /home/user/t.sh\n'
sleep 90; shot boot                             # wineboot's window
sleep $((${FIRST:-300} - 90))
[ -z "${CLICK:-}" ] || { click $CLICK; sleep 2; }
if [ -n "${HOLD:-}" ]; then for k in $HOLD; do mon "sendkey $k 300"; sleep 1; done
else keys "${KEYS:-Hello from MyNOS}"; fi; sleep 3       # into notepad (APP), which has the keys
shot typed
sleep 20; shot end
# (GL: the program comes after wineboot, minutes in: its windows then)
[ -z "${GL:-}" ] || { sleep 40; shot gl1; sleep 3; shot gl2; sleep 60; shot gl3; sleep 60; shot gl4; }
fi
mon quit; qemu=; sleep 2
cd "$root"
for f in boot.txt np.txt np.err x.log fonts.txt nd.txt ${FILES:-}; do
    tools/in-container.sh test tools/ext2-disk.py mcopy -o -i $rel/disk.img ::/home/user/$f $rel/shots/$f >/dev/null 2>&1 || true
done
rm -f $w/disk.img
[ -z "$pk" ] || { echo "---- pkg install wine"; cat $out/pkg.txt; }
if [ -n "${NODISPLAY:-}" ]; then
    echo "---- without X (nd.sh)"; [ ! -f $out/nd-timeout.txt ] || cat $out/nd-timeout.txt
    grep -avE ':(trace|warn|fixme):' $out/nd.txt 2>/dev/null | head -40 || echo "(none)"
    exit 0
fi
echo "---- wineboot"; cat $out/boot.txt 2>/dev/null || echo "(none)"
echo "---- fonts (ports/wine/tests/fonts.c)"
{ grep -a '^families\|^asked' $out/fonts.txt; grep -ac '^family' $out/fonts.txt | sed 's/^/families listed: /'
  grep -a '^family' $out/fonts.txt | grep -ai 'liberation\|dejavu' | head -12; } 2>/dev/null || echo "(none)"
[ -z "${GL:-}" ] || { echo "---- OpenGL and Direct3D (ports/wine/tests/gl.c)"; grep -a '^[0-9]*-bit\|^gl\|^d3d9\|^done' $out/np.txt 2>/dev/null | head -24 || echo "(none)"; }
echo "---- notepad's errors"; grep -avE 'menubuilder|:(trace|warn):' $out/np.err 2>/dev/null | head -20
echo "---- X extensions Wine uses (mynos-m3mx.25)"
grep -aoE 'Found XRandR [0-9.]+|XRandR support not compiled in|XInput2 [0-9.]+ available|XInput 2.0 not available|XInput2 was not available at compile time|xfixes (succesully initialized|not supported)|Xcursor failed to load' \
    $out/np.err 2>/dev/null | sort -u || echo "(none)"
echo "---- X's log (the end)"; tail -5 $out/x.log 2>/dev/null || echo "(none)"
