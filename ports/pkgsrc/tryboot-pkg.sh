#!/bin/sh
# In the mynos-test container, /mynos ARCH's MyNOS tree, /src the mynox tree
# (tools/pkg-build-pkgsrc.sh): MyNOS itself (not MyNOX: any processor), its
# disk a copy of the FAT32 test image with a repository of pkgsrc's packages
# for ARCH (Lua and what it needs) in /home/user/repo; pkg installs Lua from
# it, Lua runs, pkg removes it (mynos-7wqy.37, .38, .39). PKG=python313:
# Python and its 16 instead, on a FAT disk of 1 GB made here, and
# python-check.py run (.40).
set -u
a=$ARCH; W=/t/try-pkg-$a; rm -rf $W; mkdir -p $W; log=$W/serial.txt; mon=$W/mon
A=/t/pkgsrc/packages.MyNOS-2.0-$a/All
pkg=${PKG:-lua54}
# (the package and what it needs, by its packing lists)
want=$pkg have=
while [ -n "$want" ]; do
  set -- $want; p=$1; shift; want="$*"
  case " $have " in *" $p "*) continue ;; esac
  have="$have $p"
  for d in $(tar -xOzf $A/$p-[0-9]*.tgz +CONTENTS 2>/dev/null | sed -n 's/^@pkgdep //p' | sed 's/[<>=].*//; s/-\[.*//; s/-[0-9][^-]*{.*//; s/^{\([^,}]*\).*/\1/'); do want="$want $d"; done
done
(cd /src && tools/pkg-build-pkgsrc.sh $W/repo $(for p in $have; do ls $A/$p-[0-9]*.tgz | head -1; done)) | tail -1
printf 'print("try-lua-" .. 6*7 .. "-" .. _VERSION:gsub(" ", ""))\n' > $W/t.lua
if [ $pkg = lua54 ]; then
  cp tests/fat/fat32.img $W/disk.img
else
  # (a bigger disk, the test image's files on it)
  mkdir -p $W/from; mcopy -s -n -i tests/fat/fat32.img ::/* $W/from/
  dd if=/dev/zero of=$W/disk.img bs=1M count=1024 2>/dev/null; mkfs.fat -F 32 -n MYNOS $W/disk.img >/dev/null   # (the repository, the archive pkg keeps while it installs, the 16 packages: mynos-7wqy.44)
  mcopy -s -i $W/disk.img $W/from/* ::/
  cp /src/ports/pkgsrc/python-check.py $W/t.py
fi
mmd -i $W/disk.img ::/home/user 2>/dev/null
mcopy -s -o -i $W/disk.img $W/repo ::/home/user/repo; mcopy -o -i $W/disk.img $W/t.lua ::/home/user/t.lua
[ -f $W/t.py ] && mcopy -o -i $W/disk.img $W/t.py ::/home/user/t.py
: > $log
MEM=512 DISK=$W/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun services/registry/registry services/fs/memrofs/memrofsd \
  system/ramdisk.dsk -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 600 ] && ! grep -aq "init: started" $log; do sleep 1; i=$((i+1)); done
sleep 40
say() { tools/type-keys.py $mon "$1\\n"; i=0; while [ $i -lt ${3:-300} ] && ! grep -aq "$2" $log; do sleep 1; i=$((i+1)); done; }
say "MYNOS_PKG_URL=/home/user/repo; pkg install $pkg; echo try-pkg-\$?" 'try-pkg-[0-9]' 1500
if [ $pkg = lua54 ]; then say 'lua5.4 /home/user/t.lua' 'try-lua-[0-9]'
else say 'python3.13 /home/user/t.py; echo try-run-$?' 'try-run-[0-9]' 600; fi
say "ls /usr/local/lib; pkg remove $pkg; echo try-rm-\$?" 'try-rm-[0-9]' 900
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-\|^pkg: \|libedit\|not found\|rror" $log | grep -v "echo try-" | tr -d '\r'
