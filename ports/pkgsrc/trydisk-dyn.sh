#!/bin/sh
# In the mynos-test container, from the mynox tree (/mynos): trydisk.sh's
# disk for the shared run (full-dyn.sh, mynos-7wqy.39): every package it
# made unpacked in local/ (the programs need their libraries' packages),
# and the static run's Lua and git beside them as lua-static and
# gitstatic, to time a start of each.
set -eu
W=/t/try-dyn; rm -rf $W; mkdir -p $W/from $W/local $W/static
cd /mynos
mcopy -s -n -i tests/fat/fat16.img ::/* $W/from/ 2>/dev/null || true
for f in /t/pkgsrc/packages.MyNOS-2.0-x86_64/All/*.tgz; do tar -xzf $f -C $W/local --exclude='+*' 2>/dev/null; done
for p in lua54 git-base; do tar -xzf /t/static/packages.MyNOS-2.0-x86_64/All/$p-[0-9]*.tgz -C $W/static --exclude='+*' 2>/dev/null; done
cp $W/static/bin/lua5.4 $W/local/bin/lua-static; cp $W/static/bin/git $W/local/bin/gitstatic
gi=$(stat -c %i $W/local/bin/git)
for f in $W/local/libexec/git-core/*; do [ "$(stat -c %i "$f")" = "$gi" ] && rm -f "$f"; done
rm -rf $W/local/man $W/local/share/doc $W/local/include $W/local/lib/*.a $W/local/lib/*.la
mkdir -p $W/local/share/git-core $W/local/etc/git
cp -a $W/local/share/examples/git/templates $W/local/share/git-core/
printf '[safe]\n\tdirectory = *\n' > $W/local/etc/git/gitconfig
mkdir -p $W/from/local; cp -a $W/local/. $W/from/local/
du -sh $W/from/local $W/from/local/lib $W/from/local/bin
tools/ext2-disk.py make $W/disk.img 256 $W/from | tail -1
