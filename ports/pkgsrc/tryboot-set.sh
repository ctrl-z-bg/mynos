#!/bin/sh
# MyNOS itself on ARCH (mynos-7wqy.47: before a publication): a copy of the
# tree's disk, made 2 GB, with a repository of the set's packages for ARCH
# (every .tgz of PKGDIR, tools/pkg-build-pkgsrc.sh) in /home/user/repo; pkg
# installs each package of the set, one after the other, and each says its
# version (Lua, less, git, Python, ScummVM, DOSBox-X, pkgin). A package
# PKGDIR has not got is said, not tried.
#
# Usage: ports/pkgsrc/tryboot-set.sh ARCH PKGDIR [OUT]
#   ARCH: x86_64 or i386 (KVM: run where /dev/kvm is), aarch64 (emulated)
# Build first (tools/build-x86_64.sh, build-all.sh, build-aarch64.sh). In the
# mynos-test container, or where QEMU, mtools, socat and python3 are.
set -u
here=$(cd "$(dirname "$0")/../.." && pwd)
arch=$1; P=$(cd "$2" && pwd); O=${3:-$here/tmp/tryboot-set-$arch}
case $arch in
  x86_64)  T=$here/build/x86_64/tree kvm=1 wait=1 ;;
  i386)    T=$here kvm=1 wait=1 ;;
  aarch64) T=$here/build/aarch64/tree kvm= wait=8 ;;
  *) echo "tryboot-set.sh: ARCH x86_64, i386 or aarch64" >&2; exit 1 ;;
esac
rm -rf "$O"; mkdir -p "$O/repo"; O=$(cd "$O" && pwd)
cp --sparse=always "$T/system/disk.img" "$O/disk.img"
"$here/tools/grow-disk.sh" "$O/disk.img" 2048 | tail -1; rm -f "$O/disk.img.old"
"$here/tools/pkg-build-pkgsrc.sh" "$O/repo" "$P"/*.tgz | tail -1
cp "$O/repo/index-2.1.json" "$O/repo/index.json"
mcopy -s -i "$O/disk.img" "$O/repo" ::/home/user/repo
log=$O/serial.txt; mon=$O/mon; : > "$log"
cd "$T"
ARCH=$arch KVM=$kvm VIRTIO=1 MEM=1024 DISK=$O/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk -- \
  -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" > "$O/qemu.err" 2>&1 &
q=$!
i=0; while [ $i -lt 900 ] && ! grep -aq "init: started" "$log"; do sleep 1; i=$((i+1)); done
sleep $((20 * wait))
# (each answer waited for: its marker is computed, never in what is typed)
say() { tools/type-keys.py "$mon" "$1\\n"; i=0; while [ $i -lt $(( ${3:-300} * wait )) ] && ! grep -aq "$2" "$log"; do sleep 1; i=$((i+1)); done; }
say 'export MYNOS_PKG_URL=/home/user/repo; echo set-ready-$((1 + 1))' 'set-ready-2' 60
n=0
for p in lua54:'lua5.4 -v' less:'less --version' git-base:'git --version' python313:'python3.13 -V' \
         scummvm:'scummvm --version' dosbox-x:'dosbox-x -version' pkgin:'pkgin -v'; do
  name=${p%%:*} cmd=${p#*:}; n=$((n + 1))
  if ! ls "$P/$name"-[0-9]*.tgz > /dev/null 2>&1; then echo "set: $name: not built for $arch"; continue; fi
  say "pkg install $name > /tmp/pkg-$n.txt 2>&1; echo set-pkg-$name-\$?; tail -2 /tmp/pkg-$n.txt; $cmd 2>&1 | head -2; echo set-ran-\$((40 + $n))" "set-ran-$((40 + n))" 1500
done
say 'pkg list -i; echo set-done-$((1 + 1))' 'set-done-2' 120
mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$mon" >/dev/null; }
mon quit; wait $q 2>/dev/null
tr -d '\r' < "$log" | grep -a "set-\|^pkg: .*installed\|^Lua \|^less \|^git version\|^Python \|^ScummVM \|^DOSBox-X version\|^pkgin \|rror\|not found" |
  grep -v "echo set-\|; echo" | cut -c1-160
