#!/bin/sh
# mkimage.sh: the images of the ext2 test (e2fsprogs: mke2fs -d makes one from
# a folder; e2fsck judges it): 1k, 2k, 4k (their folders by mktree.py), old
# (revision 0), dirty (not left clean), wrong (nor
# that, and a block of two files), and two to refuse: ext4 (extents), journal (one to replay)
set -eu
cd "$(dirname "$0")"
PATH=$PATH:/usr/sbin:/sbin
make_() {   # NAME FOLDER SIZE_KB OPTIONS...
    name=$1 dir=$2 kb=$3; shift 3
    rm -f $name.img
    mke2fs -q -F -d $dir "$@" $name.img ${kb}k
    e2fsck -fn $name.img > $name.fsck 2>&1 || { cat $name.fsck; exit 1; }
    rm $name.fsck
}
for k in 1 2 4; do
    python3 mktree.py tree-${k}k $((k * 1024))
    make_ ${k}k tree-${k}k 12288 -t ext2 -b $((k * 1024)) -N 1200 -L MYNOS$k
done
mkdir -p tree-small; printf 'small\n' > tree-small/a.txt
mkdir -p tree-mix/sub/deeper; for i in 1 2 3 4 5 6 7 8 9; do head -c ${i}0000 tree-1k/big.bin > tree-mix/sub/f$i; echo 'words on a stick' > tree-mix/sub/deeper/h$i; done
make_ mix tree-mix 1500 -t ext2 -b 1024 -N 64
make_ old tree-small 1024 -E revision=0 -t ext2 -b 1024
make_ dirty tree-small 1024 -t ext2 -b 1024
debugfs -w -R "set_super_value state 0" dirty.img > /dev/null 2>&1
# not left clean, and with a block of two files: not for our check
make_ wrong tree-mix 1500 -t ext2 -b 1024 -N 64
b=$(debugfs -R "bmap /sub/f2 0" wrong.img 2> /dev/null)
printf 'sif /sub/f1 block[0] %s\nset_super_value state 0\n' "$b" | debugfs -w -f - wrong.img > /dev/null 2>&1
make_ ext4 tree-small 4096 -t ext4 -b 1024
make_ journal tree-small 4096 -t ext3 -b 1024
# (the bit that says that the journal is to be replayed: incompat, 0x4)
python3 - journal.img <<'END'
import sys
with open(sys.argv[1], "r+b") as f:
    f.seek(1024 + 96); b = f.read(1); f.seek(1024 + 96); f.write(bytes([b[0] | 4]))
END
