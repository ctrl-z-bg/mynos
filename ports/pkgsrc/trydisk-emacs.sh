#!/bin/sh
# In the mynos-test container, from the mynox tree (/mynos): MyNOX's disk with
# the ncurses and emacs30-nox11 packages, as pkgsrc made them, in local/.
set -eu
W=/t/try-emacs; rm -rf $W; mkdir -p $W/from $W/local
cd /mynos
mcopy -s -n -i tests/fat/fat16.img ::/* $W/from/ 2>/dev/null || true
for p in ncurses emacs30-nox11; do
  tar -xzf /t/pkgsrc/packages.MyNOS-2.0-x86_64/All/$p-[0-9]*.tgz -C $W/local --exclude='+*' 2>/dev/null
done
rm -rf $W/local/man $W/local/info $W/local/include
mkdir -p $W/from/local; cp -a $W/local/. $W/from/local/
du -sh $W/from/local
tools/ext2-disk.py make $W/disk.img 512 $W/from | tail -2
