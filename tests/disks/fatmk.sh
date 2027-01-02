#!/bin/sh
# FAT16 and FAT32 volumes made by MyNOS (services/disks/fatmk.ml,
# mynos-onhm.3) judged by the host's tools: fsck.fat finds nothing wrong
# with them, new and after mtools filled them; blkid sees a FAT volume and
# its label, and nothing of what the disk held before; the layout is the
# specification's (FAT16 below 512 MB, FAT32 from there, the data region on
# a cluster's boundary); sizes and labels that cannot be are refused.
# fmk (tests/disks/fmk.ml, with fatmk.ml) is built in the dev-x86_64
# container, static; fsck.fat, blkid, sfdisk, mke2fs and python3 are the
# host's, mtools through tools/mtools.sh.
#
# Usage: tests/disks/fatmk.sh
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
for t in fsck.fat blkid sfdisk mke2fs python3; do
    command -v $t >/dev/null || { echo "fatmk: no $t on this machine"; exit 1; }
done
mkdir -p tmp
T=$(mktemp -d "$root/tmp/fatmk-XXXXXX")
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
cp services/disks/fatmk.ml tests/disks/fmk.ml "$T/"
tools/in-container.sh dev-x86_64 sh -c "cd ${T#"$root"/} && ocamlc -output-complete-exe -ccopt -static fatmk.ml fmk.ml -o fmk" > "$T/build" 2>&1 ||
    { cat "$T/build"; echo "fatmk: fmk not built"; exit 1; }
fails=0 passes=0
ok() { echo "ok    fatmk: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  fatmk: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
fmk() { "$T/fmk" "$@"; }
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }
M=2048
clean() { fsck.fat -n "$1" > "$T/fsck" 2>&1 || { sed 's/^/      /' "$T/fsck" | head -20; return 1; }; }
blk() { blkid -p -o export "$1" 2>&1; }

# the boot sector's fields, as the specification names them
fields() {   # IMAGE FIRST
    python3 - "$1" "$2" <<'PY'
import struct, sys
f = open(sys.argv[1], "rb"); f.seek(int(sys.argv[2]) * 512); b = f.read(512)
bps, spc, rsvd, nfats, root, tot16, media, fat16 = struct.unpack_from("<HBHBHHBH", b, 11)
hidden, tot32 = struct.unpack_from("<II", b, 28)
fat = fat16 or struct.unpack_from("<I", b, 36)[0]
total = tot16 or tot32
first_data = rsvd + nfats * fat + (root * 32 + 511) // 512
print(f"spc={spc} reserved={rsvd} fat={fat} hidden={hidden} total={total} aligned={first_data % spc == 0} sig={b[510:512].hex()}")
PY
}

# ---- sizes: FAT16 below 512 MB, FAT32 from there
for size in 16 64 511 512 2048 40960; do
    rm -f "$T/v.img"; truncate -s ${size}M "$T/v.img"
    out=$(fmk "$T/v.img" 0 $((size * M)) auto "VOL$size")
    want=FAT32; [ $size -lt 512 ] && want=FAT16
    check "$size MB: $out" 'echo "$out" | grep -q "^$want" && clean "$T/v.img" && blk "$T/v.img" | grep -qx TYPE=vfat &&
        blk "$T/v.img" | grep -qx "LABEL=VOL$size" && fields "$T/v.img" 0 | grep -q "aligned=True sig=55aa"'
done

# ---- filled by mtools: still whole
rm -f "$T/v.img"; truncate -s 2G "$T/v.img"
fmk "$T/v.img" 0 $((2048 * M)) fat32 FILLED > /dev/null
mkdir -p "$T/tree/many files" "$T/tree/deep/er/still"
head -c 5000000 /dev/urandom > "$T/tree/big.bin"
i=0; while [ $i -lt 300 ]; do printf 'file %d\n' $i > "$T/tree/many files/a rather long name $i.txt"; i=$((i + 1)); done
head -c 70000 /dev/urandom > "$T/tree/deep/er/still/inside.dat"
mt mcopy -s -i "$T/v.img" "$T/tree/big.bin" "$T/tree/many files" "$T/tree/deep" ::/
mkdir -p "$T/back"; mt mcopy -s -i "$T/v.img" ::/big.bin "::/many files" ::/deep "$T/back/"
check "FAT32 of 2 GB filled by mtools (5 MB, 300 long names, folders three deep): fsck.fat finds nothing, all read back" \
    'clean "$T/v.img" && cmp -s "$T/tree/big.bin" "$T/back/big.bin" && diff -r "$T/tree/many files" "$T/back/many files" >/dev/null &&
     cmp -s "$T/tree/deep/er/still/inside.dat" "$T/back/deep/er/still/inside.dat"'
rm -f "$T/v.img"; truncate -s 200M "$T/v.img"
fmk "$T/v.img" 0 $((200 * M)) fat16 SMALL > /dev/null
mt mcopy -s -i "$T/v.img" "$T/tree/big.bin" "$T/tree/many files" ::/
check "FAT16 of 200 MB filled (its root a fixed region of 512 entries): fsck.fat finds nothing" 'clean "$T/v.img"'

# ---- in a partition: its hidden sectors, what was there before gone
rm -f "$T/d.img"; truncate -s 1G "$T/d.img"
printf 'label: dos\nstart=2048, type=83\n' | sfdisk -q "$T/d.img" > /dev/null 2>&1
part=$(sfdisk --json "$T/d.img" | python3 -c 'import json,sys; p=json.load(sys.stdin)["partitiontable"]["partitions"][0]; print(p["start"], p["size"])')
set -- $part; pstart=$1 psize=$2
dd if=/dev/zero of="$T/p.img" bs=512 count=0 seek=$psize status=none
mke2fs -q -t ext4 -F "$T/p.img" > /dev/null 2>&1
dd if="$T/p.img" of="$T/d.img" bs=512 seek=$pstart conv=notrunc,sparse status=none
fmk "$T/d.img" $pstart $psize fat32 "my data" > /dev/null
dd if="$T/d.img" of="$T/p.img" bs=512 skip=$pstart count=$psize conv=sparse status=none
check "over an ext4 partition: FAT32, its hidden sectors the partition's start ($pstart), blkid sees FAT alone, label MY DATA" \
    'clean "$T/p.img" && fields "$T/d.img" $pstart | grep -q "hidden=$pstart " && [ "$(blk "$T/p.img" | grep -c ^TYPE=)" = 1 ] &&
     blk "$T/p.img" | grep -qx TYPE=vfat && blk "$T/p.img" | grep -qxF "LABEL=MY\\ DATA" && mt mdir -i "$T/d.img@@$((pstart * 512))" ::/ >/dev/null'

# ---- refused
rm -f "$T/v.img"; truncate -s 100M "$T/v.img"
check "refused: FAT32 on 30 MB (fewer than 65525 clusters even of 512 bytes)" 'fmk "$T/v.img" 0 $((30 * M)) fat32 | grep -q "^bad .*FAT16"'
check "refused: FAT16 on 3 GB" 'fmk "$T/v.img" 0 $((3072 * M)) fat16 | grep -q "^bad .*FAT32"'
check "refused: 1 MB" 'fmk "$T/v.img" 0 $M auto | grep -q "^bad "'
check "refused: a label of 12 characters" 'fmk "$T/v.img" 0 $((100 * M)) auto ABCDEFGHIJKL | grep -q "^bad "'
check "refused: a label with a slash" 'fmk "$T/v.img" 0 $((100 * M)) auto "A/B" | grep -q "^bad "'

echo "fatmk: $passes ok, $fails FAIL"
[ $fails = 0 ]
