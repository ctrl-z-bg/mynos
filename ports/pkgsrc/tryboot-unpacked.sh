#!/bin/sh
# In the mynos-test container, /mynos ARCH's MyNOS tree, /src the mynox tree:
# MyNOS itself, every package of ARCH's pkgsrc run unpacked by hand into a
# FAT disk's local/ (pkg cannot install archives over 16 MB on the i386:
# mynos-7wqy.44), python-check.py run (mynos-7wqy.40)
set -u
a=$ARCH; W=/t/try-pyhand-$a; rm -rf $W; mkdir -p $W/u $W/from; log=$W/serial.txt; mon=$W/mon
A=/t/pkgsrc/packages.MyNOS-2.0-$a/All
for f in $A/*.tgz; do tar -xzf $f -C $W/u --exclude='+*' 2>/dev/null; done
rm -rf $W/u/man $W/u/share/doc $W/u/include $W/u/lib/python3.13/test
mcopy -s -n -i tests/fat/fat32.img ::/* $W/from/
mkdir -p $W/from/local; cp -rL $W/u/. $W/from/local/ 2>/dev/null; cp /src/ports/pkgsrc/python-check.py $W/from/home/user/t.py 2>/dev/null || { mkdir -p $W/from/home/user; cp /src/ports/pkgsrc/python-check.py $W/from/home/user/t.py; }
du -sh $W/from/local
dd if=/dev/zero of=$W/disk.img bs=1M count=2048 2>/dev/null; mkfs.fat -F 32 -n MYNOS $W/disk.img >/dev/null
mcopy -s -i $W/disk.img $W/from/* ::/
: > $log
MEM=1024 DISK=$W/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun services/registry/registry services/fs/memrofs/memrofsd \
  system/ramdisk.dsk -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 600 ] && ! grep -aq "init: started" $log; do sleep 1; i=$((i+1)); done; sleep 40
tools/type-keys.py $mon 'python3.13 /home/user/t.py; echo try-run-$?\n'
i=0; while [ $i -lt 2400 ] && ! grep -aq "try-run-[0-9]" $log; do sleep 1; i=$((i+1)); done
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-\|rror\|Timeout\|File \"" $log | grep -v "echo try" | tr -d '\r' | tail -20
