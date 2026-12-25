#!/bin/sh
# Try the X server (ports/xserver) in MyNOS: a clean disk of its own
# (never system/disk.img) with build/xserver-ARCH/stage as the package
# would install it (the disk's /local is /usr/local), MyNOS in a QEMU window. In MyNOS, start the graphical
# session (gui), open a Terminal, and type:
#   sh x.sh
# (x.sh: Xmynos on display :0, and xeyes on it)
# Usage: ports/xserver/try.sh [ARCH] [run-qemu.sh's arguments after --]
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}; [ $# -gt 0 ] && shift
case $arch in i386) tree=. ;; *) tree=build/$arch/tree ;; esac
w=build/xserver-$arch/vm s=build/xserver-$arch/stage
[ -x $s/bin/Xmynos ] || { echo "try.sh: build it first (ports/xserver/build.sh $arch)" >&2; exit 1; }
mkdir -p $w; rm -f $w/disk.img
cat > $w/x.sh <<'X'
P=/usr/local/pkg/xserver
$P/bin/Xmynos :0 -ac $XARGS -geometry 800x560 > /home/user/x.log 2>&1 &
sleep 3
DISPLAY=:0 $P/bin/xeyes -geometry 300x200+60+60 > /home/user/xeyes.log 2>&1
X
tools/in-container.sh dev sh -c "make -s -C system DISK=../$w/disk.img ../$w/disk.img &&
    for d in /local /local/pkg /local/pkg/xserver; do mmd -D s -i $w/disk.img ::\$d 2>/dev/null || :; done
    mcopy -s -i $w/disk.img $s/bin $s/xkb ::/local/pkg/xserver/ && mcopy -i $w/disk.img $w/x.sh ::/home/user/ && mdir -i $w/disk.img ::/local/pkg/xserver"
export ARCH=$arch KVM=${KVM-1} VIRTIO=1 MEM=${MEM:-512} DISK=$PWD/$w/disk.img
cd $tree
exec tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk "$@"
