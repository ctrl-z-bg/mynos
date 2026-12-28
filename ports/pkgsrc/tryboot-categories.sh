#!/bin/sh
# pkgsrc's packages in the index's categories (mynos-uu03), tried in MyNOS
# (x86-64, under KVM if it can): a FAT disk with a local repository,
# /home/user/repo, holding INDEX as index-2.1.json (/usr/local/pkg/url
# names it), and OLDPKG, a pkg.byte of before (main's): it and this tree's
# pkg read it (update, categories, list -c libraries, info, search archivers:
# pkgsrc's category of bzip2 and others, which no description says),
# then the Packages window (Libraries closed; python313's sheet, its
# pkgsrc line). The console in OUT/serial.txt, the screens in OUT.
# Usage: ports/pkgsrc/tryboot-categories.sh INDEX OLDPKG OUT   (in the
# x86-64's tree, in the test container: mtools, socat, QEMU)
set -u
index=$1 old=$2 out=$3
slow=${SLOW:-1}
kvm=${KVM-1}; [ -w /dev/kvm ] || kvm=
rm -rf "$out"; mkdir -p "$out"
d=$out/disk.img
mkfs.fat -C -F 32 -n MYNOS "$d" $((64 * 1024)) >/dev/null && tools/disk-folders.sh "$d" &&
    mmd -i "$d" ::/home/user/repo && mcopy -i "$d" "$index" ::/home/user/repo/index-2.1.json &&
    mcopy -i "$d" "$old" ::/home/user/oldpkg.byte &&
    printf '/home/user/repo\n' > "$out/url" && mcopy -i "$d" "$out/url" ::/local/pkg/url || exit 1
log=$out/serial.txt mon=$out/mon; : > "$log"
ARCH=x86_64 KVM=$kvm MEM=512 DISK=$d POINTER=mouse \
tools/run-qemu.sh mynos-runtime/ocamlrun services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$log" \
       -monitor "unix:$mon,server,nowait" > "$out/qemu.out" 2>&1 &
q=$!
trap 'kill $q 2>/dev/null; true' EXIT
i=0; while [ $i -lt $((120 * slow)) ] && ! grep -aq 'mynos:/' "$log"; do sleep 1; i=$((i + 1)); done
say() { tools/type-keys.py "$mon" "$1\\n"; i=0; while [ $i -lt $(( ${3:-60} * slow )) ] && ! grep -aq "$2" "$log"; do sleep 1; i=$((i + 1)); done; }
# (the markers: X's value, not the command typed, which is said back)
say 'X=ok; /home/user/oldpkg.byte update; /home/user/oldpkg.byte categories; echo try-old-cats-$X' 'try-old-cats-ok'
say '/home/user/oldpkg.byte list -c libraries; /home/user/oldpkg.byte info python313; echo try-old-info-$X' 'try-old-info-ok'
say '/home/user/oldpkg.byte search archivers; echo try-old-search-$X' 'try-old-search-ok'
say 'pkg update; pkg categories; echo try-new-cats-$X' 'try-new-cats-ok'
say 'pkg list -c libraries; pkg info python313; echo try-new-info-$X' 'try-new-info-ok'
say 'pkg search archivers; echo try-new-search-$X' 'try-new-search-ok'
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$mon" >/dev/null; sleep 0.12; }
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
tools/type-keys.py "$mon" 'gui\n'; sleep $((12 * slow))
click 20 10; sleep 1; click 40 259; sleep $((10 * slow))    # the menu, Packages
mon "screendump $out/packages.ppm"; sleep 1
to 210 400; for i in $(seq 60); do mon "mouse_move 0 0 -1"; done; sleep 1   # (the list's end)
mon "screendump $out/packages-end.ppm"; sleep 1
tools/type-keys.py "$mon" 'python313\n'; sleep $((3 * slow))
mon "screendump $out/python313.ppm"; sleep 1
mon quit; sleep 1
