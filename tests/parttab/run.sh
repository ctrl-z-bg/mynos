#!/bin/sh
# mynos-lib's Parttab (mynos-onhm.1, doc/decisions/disks.md 1) against
# util-linux's sfdisk (and gdisk's sgdisk where there is one), on disk image
# files: tables sfdisk made read as sfdisk reads them; tables Parttab made or
# changed read by sfdisk as Parttab meant them, with no complaint; a table
# read and written back unchanged the same to the byte; a damaged primary
# GPT, a disk grown after its GPT; changes that cannot be made refused.
# ptcheck (tests/parttab/ptcheck.ml, with parttab.ml) is built in the
# dev-x86_64 container, static; sfdisk and python3 are the host's.
#
# Usage: tests/parttab/run.sh
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
command -v sfdisk >/dev/null || { echo "parttab: no sfdisk (util-linux)"; exit 1; }
mkdir -p tmp
T=$(mktemp -d "$root/tmp/parttab-XXXXXX")
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
cp mynos-lib/ocaml/parttab.mli mynos-lib/ocaml/parttab.ml tests/parttab/ptcheck.ml "$T/"
tools/in-container.sh dev-x86_64 sh -c "cd ${T#"$root"/} && ocamlc -output-complete-exe -ccopt -static parttab.mli parttab.ml ptcheck.ml -o ptcheck" > "$T/build" 2>&1 ||
    { cat "$T/build"; echo "parttab: ptcheck not built"; exit 1; }
fails=0 passes=0
ok() { echo "ok    parttab: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  parttab: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
pt() { "$T/ptcheck" "$@"; }
sg() { command -v sgdisk >/dev/null || return 0; sgdisk -v "$1" 2>&1 | grep -q "No problems found"; }

# the same table as Parttab and sfdisk read it: (number, first, last, type,
# uuid, name, bootable), logical partitions too
same() {   # IMAGE
    pt "$1" dump > "$T/dump" 2>&1 || return 1
    sfdisk --json "$1" > "$T/json" 2>"$T/sferr" || return 1
    python3 - "$T/dump" "$T/json" <<'PY'
import json, re, sys
ours = {}
for l in open(sys.argv[1]):
    f = l.split()
    if f[0] == "part":
        n, first, last, ty, guid, name, active = int(f[1]), int(f[2]), int(f[3]), f[4].upper(), f[5], f[6], f[7] == "true"
        ours[n] = (first, last, ty, None if guid == "-" else guid.upper(), None if name == "-" else name.replace("_", " "), active)
t = json.load(open(sys.argv[2]))["partitiontable"]
theirs = {}
for p in t.get("partitions", []):
    n = int(re.search(r"(\d+)$", p["node"]).group(1))
    ty = p["type"].upper()
    theirs[n] = (p["start"], p["start"] + p["size"] - 1, ty, p.get("uuid", "").upper() or None, p.get("name") or None, bool(p.get("bootable", False)))
if ours != theirs:
    print("      parttab:", ours); print("      sfdisk: ", theirs); sys.exit(1)
PY
}
quiet() { ! grep -qiE "corrupt|mismatch|invalid|error|does not|overlap" "$T/sferr"; }
verify() { sfdisk --verify "$1" > "$T/verify" 2>&1 && ! grep -qiE "corrupt|mismatch|overlap|error" "$T/verify"; }
M=$((1024 * 1024 / 512))   # sectors in a MB

# ---- tables sfdisk made, read
truncate -s 1G "$T/mbr.img"
sfdisk -q "$T/mbr.img" > /dev/null 2>&1 <<EOF
label: dos
label-id: 0x1a2b3c4d
size=64MiB, type=c, bootable
size=100MiB, type=83
size=300MiB, type=5
size=50MiB, type=83
size=60MiB, type=82
EOF
check "an MBR of sfdisk's (three primary, an extended one, two logical): as sfdisk reads it" 'same "$T/mbr.img"'
check "  its signature" 'grep -q "^scheme mbr 1a2b3c4d " "$T/dump"'

truncate -s 2G "$T/gpt.img"
sfdisk -q "$T/gpt.img" > /dev/null 2>&1 <<EOF
label: gpt
size=64MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system"
size=400MiB, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="root fs"
size=300MiB, type=EBD0A0A2-B9E5-4433-87C0-68B6B72699C7, name="data"
size=100MiB, type=0657FD6D-A4AB-43C4-84E5-0933C84B4F4F, name="swap"
EOF
check "a GPT of sfdisk's (four partitions, their names): as sfdisk reads it" 'same "$T/gpt.img"'
check "  its disk GUID" 'grep -q "^scheme gpt $(sfdisk --json "$T/gpt.img" | python3 -c "import json,sys; print(json.load(sys.stdin)[\"partitiontable\"][\"id\"].upper())") " "$T/dump"'

# ---- read and written back unchanged: the same bytes
for f in mbr gpt; do
    cp "$T/$f.img" "$T/$f-copy.img"
    pt "$T/$f-copy.img" rewrite
    check "$f: read and written back, the same to the byte" 'cmp -s "$T/$f.img" "$T/$f-copy.img"' ||
        cmp -l "$T/$f.img" "$T/$f-copy.img" | head -5 | sed 's/^/      /'
done

# ---- a GPT made by Parttab
truncate -s 1G "$T/new.img"
pt "$T/new.img" new gpt
pt "$T/new.img" add 2048 $((2048 + 128 * M - 1)) esp MyNOS > /dev/null
pt "$T/new.img" add $((2048 + 128 * M)) $((2048 + 512 * M - 1)) linux "home" > /dev/null
pt "$T/new.img" add $((2048 + 512 * M)) $((2048 + 640 * M - 1)) data > /dev/null
check "a GPT of Parttab's (EFI system, Linux, basic data): as Parttab meant it, for sfdisk" 'same "$T/new.img" && quiet'
check "  sfdisk --verify finds nothing" 'verify "$T/new.img"'
check "  sgdisk -v finds nothing (where there is one)" 'sg "$T/new.img"'
check "  the gaps: the rest of the disk" '[ "$(pt "$T/new.img" gaps)" = "$((2048 + 640 * M)) $((1024 * M - 34))" ]'
pt "$T/new.img" describe | sed 's/^/      /'

# ---- sfdisk's GPT changed by Parttab
before=$(pt "$T/gpt.img" dump | grep "^part [34] ")
pt "$T/gpt.img" remove 2
pt "$T/gpt.img" resize 1 $((2048 + 128 * M - 1))
added=$(pt "$T/gpt.img" add $((2048 + 128 * M)) $((2048 + 300 * M - 1)) linux "new one")
check "sfdisk's GPT changed (one taken out, one grown, one added in the gap): for sfdisk too" 'same "$T/gpt.img" && quiet && verify "$T/gpt.img" && sg "$T/gpt.img"'
check "  the new one in the first free entry (2), the others' GUIDs as they were" \
    '[ "$added" = "added 2" ] && [ "$(pt "$T/gpt.img" dump | grep "^part [34] ")" = "$before" ]'

# ---- an MBR made by Parttab
truncate -s 512M "$T/newmbr.img"
pt "$T/newmbr.img" new mbr
pt "$T/newmbr.img" add 2048 $((2048 + 100 * M - 1)) 0x0C active > /dev/null
pt "$T/newmbr.img" add $((2048 + 100 * M)) $((2048 + 300 * M - 1)) 0x83 > /dev/null
pt "$T/newmbr.img" active 2
check "an MBR of Parttab's (FAT32, Linux; the second made active): for sfdisk, the second alone bootable" \
    'same "$T/newmbr.img" && quiet && verify "$T/newmbr.img" && grep -q "^part 2 .* true false$" "$T/dump" && grep -q "^part 1 .* false false$" "$T/dump"'
check "  its CHS for the first, as 255 heads and 63 sectors give it (0/32/33 to 12/223/19)" \
    '[ "$(dd if="$T/newmbr.img" bs=1 skip=446 count=16 status=none | od -An -tx1 | tr -s " ")" = " 80 20 21 00 0c df 13 0c 00 08 00 00 00 20 03 00" ]' ||
    dd if="$T/newmbr.img" bs=1 skip=446 count=16 status=none | od -An -tx1 | sed 's/^/      /'

# ---- the primary GPT damaged: the backup's read, both written at the next change
cp "$T/new.img" "$T/damaged.img"
dd if=/dev/zero of="$T/damaged.img" bs=512 seek=1 count=1 conv=notrunc status=none
check "the primary GPT damaged: the backup's read, and said" \
    'pt "$T/damaged.img" dump | grep -q "^note its primary GPT is damaged" && [ "$(pt "$T/damaged.img" dump | grep ^part)" = "$(pt "$T/new.img" dump | grep ^part)" ]'
pt "$T/damaged.img" name 3 mended
check "  a change written: both whole again, for sfdisk" 'same "$T/damaged.img" && quiet && verify "$T/damaged.img" && ! pt "$T/damaged.img" dump | grep -q ^note'

# ---- the disk grown after its GPT
cp "$T/new.img" "$T/grown.img"
truncate -s 1536M "$T/grown.img"
check "a disk grown after its GPT: said, the room after it offered" \
    'pt "$T/grown.img" dump | grep -q "^note the disk is larger" && pt "$T/grown.img" gaps | grep -q " $((1536 * M - 34))$"'
pt "$T/grown.img" add $((1100 * M)) $((1500 * M - 1)) data > /dev/null
check "  a partition added there: the backup moved to the end, for sfdisk" 'same "$T/grown.img" && quiet && verify "$T/grown.img" && ! pt "$T/grown.img" dump | grep -q ^note'

# ---- refused
check "refused: a partition on another" '[ "$(pt "$T/new.img" add 4096 8191 data | cut -c1-4)" = "bad " ]'
check "refused: past the usable sectors" '[ "$(pt "$T/new.img" add $((1024 * M - 100)) $((1024 * M - 1)) data | cut -c1-4)" = "bad " ]'
check "refused: a logical partition changed" '[ "$(pt "$T/mbr.img" remove 5 | cut -c1-4)" = "bad " ]'
check "refused: a name for an MBR's partition" '[ "$(pt "$T/mbr.img" name 1 x | cut -c1-4)" = "bad " ]'
check "the refusals wrote nothing" 'same "$T/new.img" && cmp -s "$T/mbr.img" "$T/mbr-copy.img"'

echo "parttab: $passes ok, $fails FAIL"
[ $fails = 0 ]
