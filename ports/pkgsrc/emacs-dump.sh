#!/bin/sh
# Emacs's dump (emacs.pdmp), made in MyNOX: its temacs loads the Lisp and
# dumps it, as Emacs's build does where it runs (emacs.sh stage first). In
# the mynos-test container: /mynos MyNOS's x86-64 tree (build/x86_64/tree,
# MyNOX built), /t the pkgsrc folder; -e ARCH=x86_64.
#
#   emacs-dump.sh [PKGPATH] [OUT]      OUT: /t/emacs-target/emacs.pdmp
set -u
P=${1:-editors/emacs30-nox11}; out=${2:-/t/emacs-target/emacs.pdmp}
D=/t/pkgsrc/$P/work.MyNOS-2.0-x86_64/.destdir/usr/local
W=/t/emacs-dump; rm -rf $W; mkdir -p $W/from/local
cd /mynos
# a disk: the test FAT disk's files, ncurses and the staged Emacs in local/
mcopy -s -n -i tests/fat/fat16.img ::/* $W/from/ 2>/dev/null || true
tar -xzf /t/pkgsrc/packages.MyNOS-2.0-x86_64/All/ncurses-[0-9]*.tgz -C $W/from/local --exclude='+*' 2>/dev/null
cp -a $D/. $W/from/local/
cp /t/emacs-target/loadup.el $W/from/local/share/emacs/30.2/lisp/     # (installed gzipped only)
rm -rf $W/from/local/man $W/from/local/info $W/from/local/include
tools/ext2-disk.py make $W/disk.img 512 $W/from > /dev/null || exit 1
# MyNOX on it; the dump typed at its console
log=$W/serial.txt; mon=$W/mon
MEM=1024 VIRTIO=1 DISK=$W/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 240 ] && ! grep -aq "init: started /bin/sh" $log 2>/dev/null; do
  kill -0 $q 2>/dev/null || { echo "emacs-dump.sh: QEMU stopped" >&2; exit 1; }; sleep 1; i=$((i+1)); done
sleep 10
E=/usr/local/share/emacs/30.2
tools/type-keys.py $mon "cd $E/lisp; EMACSLOADPATH=$E/lisp EMACSDATA=$E/etc EMACSDOC=$E/etc emacs --batch -l loadup --temacs=pdump > /home/user/dump.txt 2>&1; echo dump-ended-\$?; sync\\n"
i=0; while [ $i -lt 900 ] && ! grep -aq "^dump-ended-[0-9]" $log; do sleep 1; i=$((i+1)); done
sleep 3
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "^dump-ended-0" $log > /dev/null || { echo "emacs-dump.sh: the dump failed ($log)" >&2; exit 1; }
tools/ext2-disk.py mcopy -i $W/disk.img ::/local/bin/emacs.pdmp "$out" || exit 1
ls -la "$out"
