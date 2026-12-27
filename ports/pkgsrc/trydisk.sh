#!/bin/sh
# In the mynos-test container, from the mynox tree (/mynos): a 256 MB ext2
# system disk for MyNOX, the test FAT disk's files plus the pkgsrc trial's
# packages unpacked in local/ (/usr/local).
set -eu
W=/t/try; rm -rf $W; mkdir -p $W/from $W/local
cd /mynos
mcopy -s -n -i tests/fat/fat16.img ::/* $W/from/ 2>/dev/null || true
for p in zlib less lua54 git-base curl openssl; do
  f=$(ls /t/pkgsrc/packages.MyNOS-2.0-x86_64/All/$p-[0-9]*.tgz)
  tar -xzf $f -C $W/local --exclude='+*'
done
# (git's builtins, links to git: git runs them itself)
gi=$(stat -c %i $W/local/bin/git)
for f in $W/local/libexec/git-core/*; do [ "$(stat -c %i "$f")" = "$gi" ] && rm -f "$f"; done
rm -rf $W/local/man $W/local/share/doc $W/local/include
# (what pkgsrc's install script would do, CONF_FILES: the examples into
# place; and git told safe.directory, as MyNOX's /etc/gitconfig: mynos-goer)
mkdir -p $W/local/share/git-core $W/local/etc/git
cp -a $W/local/share/examples/git/templates $W/local/share/git-core/
printf '[safe]\n\tdirectory = *\n' > $W/local/etc/git/gitconfig
mkdir -p $W/from/local; cp -a $W/local/. $W/from/local/
du -sh $W/from/local
tools/ext2-disk.py make $W/disk.img 256 $W/from | tail -2
ls -la $W/disk.img
