#!/bin/sh
# BusyBox's own testsuite in MyNOS (ports/busybox/build.sh ARCH first): each
# part's plan (ports/busybox/test/PART.plan) in a virtual machine of its
# own, run by the init of SQLite's tests (ports/sqlite/test/init.ml). The
# RAM disk has busybox as /bin/busybox and /bin/sh (the testsuite's
# scripts start with #!/bin/sh); the FAT disk has the testsuite, busybox
# and its .config in /home/user/bb, which the plan copies to /tmp.
#
# Usage: ports/busybox/test.sh ARCH [PART...]   (all the parts; KVM=1 on the
#        x86s; LIMIT seconds for each, 1800; MEM, 1024; the parts run one
#        after another: on a machine without KVM, one call for each part)
# The logs: build/busybox-test-ARCH/PART.log; each test's line starts "bb: "
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
arch=$1; shift
case $arch in i386) tree=$root; image=dev ;; *) tree=$root/build/$arch/tree; image=dev-$arch ;; esac
[ $# -gt 0 ] || set -- $(cd ports/busybox/test && ls *.plan | sed 's/\.plan$//')
v=1.38.0
w=build/busybox-$arch
t=build/busybox-test-$arch
[ -x $w/busybox ] || { echo "test.sh: ports/busybox/build.sh $arch first" >&2; exit 1; }
mkdir -p $t
# (the 64-bit tree gets the scripts as they are now, as run-tests-all.sh does)
[ $arch = i386 ] || git ls-files -z tools | rsync -a --from0 --files-from=- ./ "$tree/"
[ $arch = aarch64 ] && strip=aarch64-linux-gnu-strip || strip=strip
rel=${tree#$root}; rel=.$rel
# (the init, the runtime, the disk's driver; the disk: a FAT of 256 MB with
# the testsuite)
tools/in-container.sh $image sh -euc "
  T=/mynos/$rel
  cp ports/sqlite/test/init.ml $t/init.ml
  ocamlc -use-prims \$T/mynos-runtime/primitives -I \$T/mynos-lib/ocaml -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o $t/init.byte $t/init.ml
  $strip -o $t/ocamlrun \$T/mynos-runtime/ocamlrun
  $strip -o $t/vblkd \$T/services/virtio/vblkd
  rm -f $t/disk.img; mkfs.fat -C -F 32 -n MYNOS $t/disk.img 262144 > /dev/null
  export MTOOLS_SKIP_CHECK=1
  mmd -i $t/disk.img ::/home ::/home/user ::/home/user/bb ::/etc ::/var ::/local ::/tmp
  mcopy -i $t/disk.img $w/busybox $w/.config ::/home/user/bb/
  mcopy -s -i $t/disk.img build/busybox-src/busybox-$v/testsuite ::/home/user/bb/" > $t/make.log 2>&1 || { cat $t/make.log; exit 1; }
part() {   # PART: its RAM disk, its disk, its machine
    d=$root/$t; log=$d/$1.log; : > "$log"
    disk=$d/$1.img; cp "$d/disk.img" "$disk"
    mkdir -p "$d/$1.dir"
    ( cd "$d/$1.dir"
      "$tree/services/fs/memrofs/tool/createDisk" init.byte=../init.byte ocamlrun=../ocamlrun vblkd=../vblkd \
        plan="$root/ports/busybox/test/$1.plan" bin/busybox="$root/$w/busybox" bin/sh="$root/$w/busybox" \
        $(for f in ata/ata fatfs/fatfs tmpfs/tmpfs pager/pagerd; do echo "${f#*/}.byte=$tree/services/$f.byte"; done) \
        mountd="$tree/services/mount/mountd" etc/fstab="$tree/system/fstab" > createDisk.log 2>&1 ) ||
        { echo "$1: no RAM disk: $(tail -1 "$d/$1.dir/createDisk.log")"; return 1; }
    ( cd "$tree"
      DISK=$disk VIRTIO=1 ARCH=$arch MEM=${MEM:-1024} timeout "${LIMIT:-1800}" tools/run-qemu.sh "$(ARCH=$arch tools/ocamlrun-path.sh)" \
        services/registry/registry services/fs/memrofs/memrofsd "$d/$1.dir/ramdisk.dsk" \
        -- -display none -serial null -serial "file:$log" > "$log.qemu" 2>&1 & q=$!
      while kill -0 $q 2>/dev/null && ! grep -aq '^plan: ended\|PANIC\|^process 1 killed' "$log"; do sleep 1; done
      kill $q 2>/dev/null || true; wait $q 2>/dev/null || true )
    grep -aq '^plan: ended' "$log" || echo "$arch $1: did not end"
    echo "$arch $1: $(grep -ac '^bb: PASS' "$log") passed, $(grep -ac '^bb: FAIL' "$log") failed, $(grep -ac '^bb: \(UNTESTED\|SKIPPED\)' "$log") not run"
    grep -a '^plan: .*FAIL\|PANIC' "$log" | sed "s/^/$arch $1: /" || true
}
for p in "$@"; do part "$p"; done
