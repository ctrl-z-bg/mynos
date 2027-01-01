#!/bin/sh
# Wine's sound on soundd (mynos-m3mx.35, winesoundd.drv): Windows programs
# that play and record, the card's output heard. MyNOS headless in QEMU
# with its sound card recorded into a WAV file (SOUND=wav:), a microphone of
# the tests' (tests/sound/tonemic, 440 Hz, a package's service), and a clean
# ext2 disk of its own with a repository made of PKGSRC's archives
# (wine-11.0nbN.tgz and those it needs) and the X server's package, as
# check-x11.sh's PKGSRC mode; pkg installs wine from it at the console.
# Then, at the console (sound needs no X), ports/wine/tests/sound.c (built
# with llvm-mingw, build/wine-ARCH/llvm-mingw):
#   devices                  what winmm and mmdevapi offer
#   waveout 440 2 44100      a tone through waveOut, 16-bit stereo, 44100 Hz
#   wasapi 660 2             through IAudioClient (shared, event-driven, the
#                            mix format), its position against the clock
#   surround 880 2           5.1 float on the front left only: heard on the left
#   dsound 990 2             a DirectSound buffer, looped (most games' way)
#   wavein 2 C:\rec.wav      the microphone through waveIn, into a file
# ports/wine/tests/tones.py checks the card's recording (the four tones in
# order, each 1.8 s at least, no dropout) and the program's (440 Hz).
# The first, waveOut's, is the card's first sound since boot: a card that
# starts takes more at once (QEMU's virtio card: five periods).
# Results in build/wine-ARCH/sound: s.txt (the program's lines), card.wav,
# rec.wav, pkg.txt.
# Usage: PKGSRC=DIR ports/wine/check-sound.sh [ARCH]   (x86_64, the only one)
# SOUNDCARD=sb16|virtio|hda (default virtio), as tools/run-qemu.sh's.
# X=1: under X, in the graphical session (below).
# WOW64=1: a Wine with its 32-bit half (11.0nb3, mynos-m3mx.31): tests/hello32.c
# (its TEB through %fs, threads, exceptions), then tests/sound.c built 32-bit:
# waveOut 550 Hz and DirectSound 770 Hz after the 64-bit tones.
# LIVE=1 (no PKGSRC): pkg installs the published wine, from GitHub (NET=1).
# OUT=DIR: the results there instead (several checks at once).
# TONES='L:R:S ...': the tones the card's recording must have (default the four above).
set -eu
cd "$(dirname "$0")/../.."
root=$(pwd)
arch=${1:-x86_64}
tree=build/$arch/tree
[ -n "${PKGSRC:-}${LIVE:-}" ] || { echo "check-sound.sh: PKGSRC=DIR (wine's archive and those it needs), or LIVE=1" >&2; exit 1; }
pk=${PKGSRC:+$(cd "$PKGSRC" && pwd)}
cc=build/wine-$arch/llvm-mingw/bin/$arch-w64-mingw32-clang
for f in $cc $tree/tests/sound/tonemic $tree/tests/sound/ringtest build/xlibs-$arch/stage; do
    [ -e $f ] || { echo "check-sound.sh: no $f (ports/wine/build.sh, ports/xlibs, the tree built)" >&2; exit 1; }
done
rel=${OUT:-build/wine-$arch/sound}
w=$root/$rel
rm -rf "$w"; mkdir -p "$w"
cat > $w/s.sh <<'X'
export WINESERVER=/usr/local/bin/wineserver WINEDLLOVERRIDES='mscoree,mshtml='
W=/usr/local/bin/wine o=/home/user/s.txt
$W cmd /c echo prefix-made > $o 2>&1
# (a native program beside them, tests/smp/lateness: its late wake-ups)
[ ! -x /home/user/lateness ] || /home/user/lateness 10 30 300 2 > /home/user/late.txt &
# (the driver's warnings too: a late timer, a slow answer of soundd's;
# with the time since boot, as lateness's)
export WINEDEBUG=+timestamp,warn+soundd
$W /home/user/sound.exe devices >> $o 2>&1
echo sound-tones; sleep 2
$W /home/user/sound.exe waveout 440 2 44100 >> $o 2>&1; sleep 1
$W /home/user/sound.exe wasapi 660 2 >> $o 2>&1; sleep 1
$W /home/user/sound.exe surround 880 2 >> $o 2>&1; sleep 1
$W /home/user/sound.exe dsound 990 2 >> $o 2>&1; sleep 1
[ ! -f /home/user/hello32.exe ] || $W /home/user/hello32.exe >> $o 2>&1
[ ! -f /home/user/sound32.exe ] || { $W /home/user/sound32.exe waveout 550 2 44100 >> $o 2>&1; sleep 1; }
[ ! -f /home/user/sound32.exe ] || { $W /home/user/sound32.exe dsound 770 2 >> $o 2>&1; sleep 1; }
$W /home/user/sound.exe wavein 2 'C:\rec.wav' >> $o 2>&1
cp /home/user/.wine/drive_c/rec.wav /home/user/rec.wav
/usr/local/bin/wineserver -k
echo s-ended; echo s-ended >> $o
X
# (SCRIPT=FILE: another script in its place, for a look at one case; it
# ends with "echo s-ended" too, and into $o)
[ -z "${SCRIPT:-}" ] || cp "$SCRIPT" $w/s.sh
# X=1: in the graphical session's terminal instead, Xmynos started first
# and DISPLAY set, as Wine is used (its explorer then starts once and
# stays; at the console each program tries it, and fails). The terminal's
# output is not on the serial line: XWAIT seconds (default 480), then the end.
if [ -n "${X:-}" ]; then
    { echo '/usr/local/pkg/xserver/bin/Xmynos :0 -ac > /home/user/x.log 2>&1 &'
      echo 'sleep 4; export DISPLAY=:0'; cat $w/s.sh; } > $w/s.sh.x
    mv $w/s.sh.x $w/s.sh
fi
# the disk: the repository, X's libraries (as check-x11.sh), the test
# program, the microphone as a package's service
r=$w/root
mkdir -p $r/local/pkg/xlibs $r/local/pkg/tonemic $r/local/pkg/services $r/home/user
if [ -n "$pk" ]; then
    sed "s/^ARCHS=.*/ARCHS=$arch/" ports/xserver/package > $rel/xserver.package
    # (mesa, which wine needs from 11.0nb4, and its xlibs, as check-x11.sh's)
    specs=$rel/xserver.package
    if [ -d build/mesa-$arch/stage ]; then
        sed "s/^ARCHS=.*/ARCHS=$arch/" ports/xlibs/package > $rel/xlibs.package
        sed "s/^ARCHS=.*/ARCHS=$arch/" ports/mesa/package > $rel/mesa.package
        specs="$specs $rel/xlibs.package $rel/mesa.package"
    fi
    tools/pkg-build-native.sh $r/local/repo $specs | tail -3
    tools/pkg-build-pkgsrc.sh $r/local/repo "$pk"/*.tgz | tail -1
    cp $r/local/repo/index-*.json $r/local/repo/index.json
fi
[ -n "$pk" ] && [ -d build/mesa-$arch/stage ] || cp -R build/xlibs-$arch/stage/lib $r/local/pkg/xlibs/
cp $tree/tests/sound/tonemic $r/local/pkg/tonemic/
cp $tree/tests/sound/ringtest $r/home/user/       # (a native stream, for comparison)
[ ! -x $tree/tests/smp/lateness ] || cp $tree/tests/smp/lateness $r/home/user/
echo 'start /usr/local/pkg/tonemic/tonemic' > $r/local/pkg/services/tonemic.rc
$cc -O2 -o $r/home/user/sound.exe ports/wine/tests/sound.c -lole32 -lwinmm -ldsound
$cc -O2 -o $r/home/user/wsstall.exe ports/wine/tests/wsstall.c -ladvapi32   # (SCRIPT=ports/wine/tests/wsstall.sh)
$cc -O2 -o $r/home/user/writecost.exe ports/wine/tests/writecost.c      # (SCRIPT=ports/wine/tests/writecost.sh)
if [ -n "${WOW64:-}" ]; then
    c32=build/wine-$arch/llvm-mingw/bin/i686-w64-mingw32-clang
    $c32 -O2 -o $r/home/user/hello32.exe ports/wine/tests/hello32.c
    $c32 -O2 -o $r/home/user/sound32.exe ports/wine/tests/sound.c -lole32 -lwinmm -ldsound
fi
cp $w/s.sh $r/home/user/
tools/in-container.sh test tools/ext2-disk.py make $rel/disk.img 1536 $rel/root
rm -rf "$r"
qemu=
trap '[ -n "$qemu" ] && kill $qemu 2>/dev/null; true' EXIT

cd $tree
ARCH=$arch KVM=${KVM-1} SMP=4 DISK=$w/disk.img MEM=${MEM:-2048} VIRTIO=1 \
SOUND=wav:$w/card.wav SOUNDCARD=${SOUNDCARD:-virtio} POINTER=mouse NET=${LIVE:+1} \
tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/log" \
       -monitor "unix:$w/mon,server,nowait" >"$w/qemu.out" 2>&1 &
qemu=$!
i=0
while [ $i -lt 60 ] && ! grep -aq 'mynos:/' "$w/log" 2>/dev/null; do
    sleep 1; i=$((i + 1))
done
keys() { python3 tools/type-keys.py "$w/mon" "$1"; }
gx=512 gy=384                          # (check-x11.sh's: the pointer starts in the middle)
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
[ -n "$pk" ] && { keys 'export MYNOS_PKG_URL=/usr/local/repo\n'; sleep 1; }
# (mesa too when the repository has it: its xlibs is then the package's)
what=wine; [ -z "$pk" ] || [ ! -d $root/build/mesa-$arch/stage ] || what='mesa wine'
keys "pkg install $what > /tmp/pkg.txt 2>&1; echo pkg-ended-\$?; tail -3 /tmp/pkg.txt\n"
i=0; while [ $i -lt 600 ] && ! grep -aq 'pkg-ended-[0-9]' "$w/log"; do sleep 1; i=$((i + 1)); done
grep -a -A3 'pkg-ended-[0-9]' "$w/log" | tr -d '\r' > $w/pkg.txt || echo "(pkg did not end)" > $w/pkg.txt
if [ -n "${X:-}" ]; then
    keys 'gui\n'; sleep 12
    click 20 10; sleep 1; click 40 39; sleep 4      # a terminal
    keys 'sh /home/user/s.sh\n'
    sleep ${XWAIT:-480}
else
    keys 'sh /home/user/s.sh\n'
    i=0; while [ $i -lt 900 ] && ! grep -aq '^s-ended' "$w/log"; do sleep 1; i=$((i + 1)); done
    [ $i -lt 900 ] || echo "check-sound.sh: s.sh did not end in 900 s"
fi
printf '%s\n' quit | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true; qemu=; sleep 2
cd "$root"
for f in s.txt rec.wav late.txt; do
    tools/in-container.sh test tools/ext2-disk.py mcopy -o -i $rel/disk.img ::/home/user/$f $rel/$f >/dev/null 2>&1 || true
done
rm -f $w/disk.img
echo "---- pkg install wine"; cat $w/pkg.txt
grep -aq '^s-ended' $w/s.txt 2>/dev/null || echo "check-sound.sh: FAIL s.sh did not end (X: XWAIT too short?)"
echo "---- the program (ports/wine/tests/sound.c)"
grep -a '^sound:\|^hello32:' $w/s.txt 2>/dev/null || echo "(none)"
echo "---- Wine's errors"
grep -avE '^sound:|^hello32:|^prefix-made|:(trace|warn):|menubuilder' $w/s.txt 2>/dev/null | sort | uniq -c | sort -rn | head -12
echo "---- the driver's warnings (winesoundd.drv: none when all went in time)"
grep -a ':warn:soundd:' $w/s.txt 2>/dev/null | grep -v 'ms late$' |
    sed -E 's/^([0-9.]+:)?[0-9a-f]+:warn:soundd:[a-z_]+ /\1 /' | head -12
n=$(grep -ac ':warn:soundd:' $w/s.txt 2>/dev/null) || true; [ "${n:-0}" -le 12 ] || echo "($n in all)"
if [ -f $w/late.txt ]; then
    echo "---- a native program's late wake-ups beside them (tests/smp/lateness, ms since boot)"
    grep -v 'slept' $w/late.txt; grep 'slept' $w/late.txt | head -12
fi
echo "---- the card's output (card.wav): waveOut 440, IAudioClient 660, 5.1's front left 880, DirectSound 990"
t32=; [ -z "${WOW64:-}" ] || t32="550:550:1.8 770:770:1.8"
python3 ports/wine/tests/tones.py $w/card.wav ${TONES:-440:440:1.8 660:660:1.8 880:0:1.8 990:990:1.8 $t32} || true
echo "---- the recording (rec.wav): the test microphone's 440"
python3 ports/wine/tests/tones.py $w/rec.wav 440:440:1.5 2>/dev/null || echo "tones: FAIL no rec.wav"
