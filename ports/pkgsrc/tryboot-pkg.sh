#!/bin/sh
# In the mynos-test container, /mynos ARCH's MyNOS tree, /src the mynox tree
# (tools/pkg-build-pkgsrc.sh): MyNOS itself (not MyNOX: any processor), its
# disk a copy of the FAT32 test image with a repository of pkgsrc's packages
# for ARCH (Lua and what it needs) in /home/user/repo; pkg installs Lua from
# it, Lua runs, pkg removes it (mynos-7wqy.37, .38, .39).
set -u
a=$ARCH; W=/t/try-pkg-$a; rm -rf $W; mkdir -p $W; log=$W/serial.txt; mon=$W/mon
A=/t/pkgsrc/packages.MyNOS-2.0-$a/All
(cd /src && tools/pkg-build-pkgsrc.sh $W/repo $A/lua54-*.tgz $A/editline-*.tgz $A/ncurses-*.tgz) | tail -1
printf 'print("try-lua-" .. 6*7 .. "-" .. _VERSION:gsub(" ", ""))\n' > $W/t.lua
cp tests/fat/fat32.img $W/disk.img
mmd -i $W/disk.img ::/home/user 2>/dev/null
mcopy -s -o -i $W/disk.img $W/repo ::/home/user/repo; mcopy -o -i $W/disk.img $W/t.lua ::/home/user/t.lua
: > $log
MEM=512 DISK=$W/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun services/registry/registry services/fs/memrofs/memrofsd \
  system/ramdisk.dsk -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 600 ] && ! grep -aq "init: started" $log; do sleep 1; i=$((i+1)); done
sleep 40
say() { tools/type-keys.py $mon "$1\\n"; i=0; while [ $i -lt ${3:-300} ] && ! grep -aq "$2" $log; do sleep 1; i=$((i+1)); done; }
say 'MYNOS_PKG_URL=/home/user/repo; pkg install lua54; echo try-pkg-$?' 'try-pkg-[0-9]'
say 'lua5.4 /home/user/t.lua' 'try-lua-[0-9]'
say 'ls /usr/local/lib; pkg remove lua54; echo try-rm-$?' 'try-rm-[0-9]'
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-\|^pkg: \|libedit\|not found\|rror" $log | grep -v "echo try-" | tr -d '\r'
