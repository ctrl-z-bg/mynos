#!/bin/sh
# SQLite's tests in MyNOS (ports/sqlite/build.sh ARCH first): each part's
# plan (ports/sqlite/test/PART.plan) in a virtual machine of its own, on
# /tmp and on a FAT disk, whose fsck is asked at the end.
#
# Usage: ports/sqlite/test.sh ARCH [PART...]     (all the parts, 7 at once:
#        JOBS=; KVM=1 on the x86s; LIMIT seconds for each, 300; MEM, 1536: /tmp
#        is memory, and some logs grow long there; ATA=1: the PC's old disk,
#        some fifteen times slower, for which SQLite's own tests, with their
#        waits of 10 s, are too hasty)
# The logs: build/sqlite-test-ARCH/PART.log
set -eu
cd "$(dirname "$0")/../.."
root=$PWD
arch=$1; shift
case $arch in i386) tree=$root; image=dev ;; *) tree=$root/build/$arch/tree; image=dev-$arch ;; esac
[ $# -gt 0 ] || set -- $(cd ports/sqlite/test && ls *.plan | sed 's/\.plan$//')
w=build/sqlite-$arch
t=build/sqlite-test-$arch
mkdir -p $t
[ $arch = aarch64 ] && strip=aarch64-linux-gnu-strip || strip=strip
rel=${tree#$root}; rel=.$rel
tools/in-container.sh $image sh -euc "
  T=/mynos/$rel
  cp ports/sqlite/test/init.ml $t/init.ml
  ocamlc -use-prims \$T/mynos-runtime/primitives -I \$T/mynos-lib/ocaml -I +unix -I +threads -noautolink mynos.cma unix.cma threads.cma -o $t/init.byte $t/init.ml
  $strip -o $t/ocamlrun \$T/mynos-runtime/ocamlrun
  $strip -o $t/vblkd \$T/services/virtio/vblkd" > $t/make.log 2>&1 || { cat $t/make.log; exit 1; }
S=build/sqlite-src/sqlite-src-3550000
part() {   # PART: its RAM disk, its disk, its machine
    d=$root/$t; log=$d/$1.log; : > "$log"
    disk=$d/$1.img; cp "tests/fat/${IMG:-fat32}.img" "$disk"
    mkdir -p "$d/$1.dir"
    ( cd "$d/$1.dir"
      "$tree/services/fs/memrofs/tool/createDisk" init.byte=../init.byte ocamlrun=../ocamlrun vblkd=../vblkd \
        plan="$root/ports/sqlite/test/$1.plan" bin/sh.byte="$tree/sh/sh.byte" \
        $(for f in ata/ata fatfs/fatfs tmpfs/tmpfs pager/pagerd; do echo "${f#*/}.byte=$tree/services/$f.byte"; done) \
        mountd="$tree/services/mount/mountd" etc/fstab="$tree/system/fstab" \
        $(cd "$root/$w" && for f in $(sed -n 's/^# needs: //p' "$root/ports/sqlite/test/$1.plan"); do
            case $f in
            sources/*) echo "t/$(basename $f)=$root/$S/${f#sources/}" ;;
            lib) echo "lib/ld-mynos=$tree/loader/ld-mynos lib/libc.mynos.2.so=$tree/loader/out/libc.mynos.2.so" ;;
            own/*) echo "t/${f#own/}=$root/ports/sqlite/test/${f#own/}" ;;
            *) echo "sq/$f=$root/$w/$f" ;;
            esac; done) > createDisk.log 2>&1 ) || { echo "$1: no RAM disk: $(tail -1 "$d/$1.dir/createDisk.log")"; return 1; }
    ( cd "$tree"
      DISK=$disk VIRTIO=$([ -n "${ATA:-}" ] || echo 1) ARCH=$arch MEM=${MEM:-1536} timeout "${LIMIT:-300}" tools/run-qemu.sh "$(ARCH=$arch tools/ocamlrun-path.sh)" \
        services/registry/registry services/fs/memrofs/memrofsd "$d/$1.dir/ramdisk.dsk" \
        -- -display none -serial null -serial "file:$log" > "$log.qemu" 2>&1 & q=$!
      while kill -0 $q 2>/dev/null && ! grep -aq '^plan: ended\|PANIC\|^process 1 killed' "$log"; do sleep 0.5; done
      kill $q 2>/dev/null || true; wait $q 2>/dev/null || true )
    bad=$(grep -ac '^plan: .*: FAIL\|PANIC\|killtest: FAIL' "$log" || true)
    grep -aq '^plan: ended' "$log" || { bad=$((bad + 1)); echo "$arch $1: did not end"; }
    if ! fsck.fat -n "$disk" > "$log.fsck" 2>&1; then bad=$((bad + 1)); echo "$arch $1: the disk: $(sed -n 2,3p "$log.fsck")"; fi
    grep -a '^plan: .*[,]\|PANIC\|FAIL' "$log" | sed "s/^/$arch $1: /"
    [ "$bad" = 0 ]
}
fail=0; pids=; n=0
for p in "$@"; do
    part "$p" & pids="$pids $!"; n=$((n + 1))
    if [ $n -ge "${JOBS:-7}" ]; then for q in $pids; do wait $q || fail=1; done; pids=; n=0; fi
done
for q in $pids; do wait $q || fail=1; done
[ $fail = 0 ] && echo "$arch: all passed" || echo "$arch: FAILED"
exit $fail
