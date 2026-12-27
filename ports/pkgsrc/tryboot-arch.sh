#!/bin/sh
# in the mynos-test container, /mynos ARCH's MyNOS tree: MyNOS itself, its disk a copy of the FAT32
# test image with pkgsrc's Lua, less and git for ARCH (static) on it, run at the console
set -u
a=$ARCH; W=/t/try-arch-$a; rm -rf $W; mkdir -p $W/l; log=$W/serial.txt; mon=$W/mon
for p in lua54 less git-base; do tar -xzf /t/pkgsrc/packages.MyNOS-2.0-$a/All/$p-[0-9]*.tgz -C $W/l 2>/dev/null; done
cp tests/fat/fat32.img $W/disk.img
printf 'print("try-lua-" .. 6*7 .. "-" .. _VERSION:gsub(" ", ""))\nlocal t = {} for i = 1, 100000 do t[i] = i * i end print("try-sum-" .. #t)\n' > $W/t.lua
mmd -i $W/disk.img ::/home/user 2>/dev/null; mcopy -o -i $W/disk.img $W/l/bin/lua5.4 ::/home/user/lua5.4; mcopy -o -i $W/disk.img $W/t.lua ::/home/user/t.lua
[ -f $W/l/bin/git ] && mcopy -o -i $W/disk.img $W/l/bin/git ::/home/user/git && mcopy -o -i $W/disk.img $W/l/bin/less ::/home/user/less
: > $log
MEM=512 DISK=$W/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun services/registry/registry services/fs/memrofs/memrofsd \
  system/ramdisk.dsk -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 600 ] && ! grep -aq "sh: \|init: started" $log; do sleep 1; i=$((i+1)); done
echo "booted after $i s"; sleep 40
tools/type-keys.py $mon '/home/user/lua5.4 /home/user/t.lua\n'
i=0; while [ $i -lt 300 ] && ! grep -aq "try-sum-" $log; do sleep 1; i=$((i+1)); done
tools/type-keys.py $mon '/home/user/git --version; /home/user/less --version\n'
i=0; while [ $i -lt 300 ] && ! grep -aq "^less [0-9]" $log; do sleep 1; i=$((i+1)); done
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-\|^git version\|^less [0-9]\|not found" $log | tr -d '\r'
