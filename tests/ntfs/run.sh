#!/bin/sh
# run.sh KIND (FS=ext4, tests/ext4/run.sh: the same of ext4fs and its disks):
# ntfsfs (mynos-e35k.14) reads KIND.img.xz, a disk filled by other
# systems' NTFS (make.py's plain, small, large, 4k; linux, by Linux's own
# ntfs3), walked by tests/ext2/ops.ml: each thing as KIND.list says, and after
# it the disk the same to the byte.
# run.sh stick: the plain one as a USB stick in the whole system, which finds
# it, mounts it and lets it go by itself.
# run.sh image DISK LIST: another disk, by hand (make.py far's, with a file of 5 GB).
# run.sh names: the plain one, with names that lead elsewhere (.., a/b): not shown.
# run.sh broken SEED [KIND]: that disk with bytes changed in its records,
# indexes and lists: the service goes on, whatever it answers.
# Lines "ntfs: ... ok" or "FAIL". In the mynos-test container, from the top of
# the tree
set -eu
root=$(pwd) t=tests/ext2 out=$(mktemp -d "${TMPDIR:-/tmp}/ntfs.XXXXXX")
trap 'rm -rf "$out"' EXIT
drv=ata dev=ata0; { [ "${ARCH:-i386}" = aarch64 ] || [ -n "${VIRTIO:-}" ]; } && drv=vblkd dev=vblk0
disk=$out/disk.img kind=$1 fs=${FS:-ntfs}; what=$fs
[ "$fs" = ext4 ] && whole=cut || whole=plain
[ "$1" = broken ] && kind=${3:-$whole}
case $1 in names|stick) kind=$whole ;; esac
if [ "$1" = image ]; then disk=$2; else
python3 - "$1" "${2:-}" "tests/$fs/$kind.img.xz" > "$disk" <<'P'
import lzma, random, sys
b = bytearray(lzma.open(sys.argv[3]).read())
if sys.argv[1] == "broken" and "ext4" in sys.argv[3]:
    # (near the heads of the journal's blocks and of the trees of extents, in the
    # first inodes, in the names of folders, and now and then in the superblock)
    r = random.Random(int(sys.argv[2])); v = next(o for o in range(0, len(b), 512) if b[o + 1080:o + 1082] == b"\x53\xef")
    find = lambda what, step: [o for o in range(v, len(b), step) if b[o:o + len(what)] == what]
    trees = find(b"\x0a\xf3", 4) or [o + 40 for o in find(b"\xa4\x81", 128)]; log = find(b"\xc0\x3b\x39\x98", 1024); names = [o for o in find(b"\x0c\0\x01\x02.\0\0\0", 4)]
    for i in range(r.choice([3, 30, 200])):
        k = r.randrange(20)
        a = v + 1024 + r.randrange(400) if k == 0 and i == 0 else r.choice(log) + r.randrange(64) if k < 5 and log else r.choice(names) + r.randrange(300) if k < 9 else r.choice(trees[:60]) - 40 + r.randrange(128)
        b[a] = r.choice([0, 1, 255, b[a] ^ 1 << r.randrange(8), r.randrange(256)])
elif sys.argv[1] == "broken":
    r = random.Random(int(sys.argv[2]))
    # (the first 100 records have the system's files and most of the others made by name)
    records = [o for o in range(0, len(b) - 1024, 512) if b[o:o + 4] == b"FILE"]; blocks = [o for o in range(0, len(b) - 4096, 512) if b[o:o + 4] == b"INDX"]
    u16 = lambda o: int.from_bytes(b[o:o + 2], "little")
    some = records[:120] + records[-60:]
    for i in range(r.choice([3, 30, 200])):
        o = r.choice(blocks) if blocks and r.randrange(4) == 0 else r.choice(some)
        # (half of them in an attribute's head or its first bytes)
        a = o + r.randrange(4, 1000)
        if b[o] == 70 and r.randrange(2):
            a = o + u16(o + 20)
            for k in range(r.randrange(5)):
                n = u16(a + 4)
                if n < 24 or a + n > o + 1000: break
                a += n
            a += r.randrange(80)
        b[a] = r.choice([0, 1, 255, b[a] ^ 1 << r.randrange(8), r.randrange(256)])
if sys.argv[1] == "names":                      # three files' names made into others that lead elsewhere
    for old, new in (("long 511", "../ng511"), ("long 512", "a/b/c/de"), ("long 1", "..")):
        u, o = old.encode("utf-16-le"), -1
        while (o := b.find(u, o + 1)) >= 0:
            if b[o - 2] == len(old): b[o - 2] = len(new); b[o:o + 2 * len(new)] = new.encode("utf-16-le")
sys.stdout.buffer.write(b)
P
fi
list=tests/$fs/$kind.list
[ "$1" = names ] && { grep -v ' F long \(1\|511\|512\) ' $list > "$out/list"; list=$out/list; }
[ "$1" = image ] && list=$3
log=$out/log; : > "$log"
same() { [ "$(md5sum < "$disk")" = "$before" ] && echo "$what: $1: the disk not written: ok" || echo "$what: $1: the disk not written: FAIL"; }
before=$(md5sum < "$disk")
if [ "$1" = stick ]; then
    cp tests/fat/fat16.img "$out/system.img"
    if [ "${ARCH:-i386}" = aarch64 ]; then export USB=1; usb='-device usb-storage,bus=xhci.0,port=3,drive=st'; else usb='-device pci-ohci,id=oh -device usb-storage,bus=oh.0,drive=st'; fi
    DISK=$out/system.img MEM=${MEM:-288} timeout "${LIMIT:-240}" tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
        services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$log" -monitor "unix:$out/mon,server,nowait" \
           -drive "if=none,id=st,file=$disk,format=raw" $usb > "$out/qemu" 2>&1 & q=$!
    i=0; while [ $i -lt 200 ] && kill -0 $q 2>/dev/null &&
          ! { grep -aq "$fs-usb0 mounted at /mnt/usb0" "$log" && grep -aq 'mynos:/' "$log"; }; do sleep 1; i=$((i + 1)); done
    sleep 2
    tools/type-keys.py "$out/mon" 'cat /mnt/usb0/link; cp "/mnt/usb0/long 65536" /tmp/copy; ls -l /tmp/copy; echo x > /mnt/usb0/new; eject usb0; echo ntfs: ended\n'
    i=0; while [ $i -lt 60 ] && ! grep -aq '^ntfs: ended' "$log"; do sleep 1; i=$((i + 1)); done
    sleep 1; kill $q 2>/dev/null || true; wait $q 2>/dev/null || true
    tr -d '\r' < "$log" > "$out/said"
    [ -n "${OUT:-}" ] && cp "$out/said" "$OUT.log"
    is() { grep -aq "$2" "$out/said" && echo "$what: stick: $1: ok" || echo "$what: stick: $1: FAIL"; }
    is "at /mnt/usb0 by itself, a file read" '^hello$'
    is "a file copied off it" ' 64K .* /tmp/copy$'
    is "nothing made on it" 'new.*[Rr]ead.only'
    is "ejected" 'usb0 ejected: /mnt/usb0 unmounted'
    same stick; exit 0
fi
echo "read $drv $dev ${fs}fs.byte" > "$out/plan"
( cd "$out" && "$root/services/fs/memrofs/tool/createDisk" init.byte="$root/$t/ops.byte" ocamlrun="$root/$t/ocamlrun" \
    vblkd="$root/$t/vblkd" ata.byte="$root/services/ata/ata.byte" ${fs}fs.byte="$root/services/$fs/${fs}fs.byte" \
    mountd="$root/services/mount/mountd" etc/fstab="$root/$t/fstab" tmpfs.byte="$root/services/tmpfs/tmpfs.byte" plan > /dev/null )
DISK=$disk MEM=256 timeout "${LIMIT:-100}" tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd "$out/ramdisk.dsk" \
    -- -display none -serial null -serial "file:$log" > "$out/qemu" 2>&1 & q=$!
while kill -0 $q 2>/dev/null && ! grep -aq '^ops: ended\|PANIC\|^process 1 ' "$log"; do sleep 0.3; done
kill $q 2>/dev/null || true; wait $q 2>/dev/null || true
tr -d '\r' < "$log" > "$out/said"
[ -n "${OUT:-}" ] && cp "$out/said" "$OUT.log"
if [ "$1" = broken ]; then
    if grep -aq '^ops: ended' "$out/said" && ! grep -aqi 'exception\|PANIC\|Fatal' "$out/said"; then
        echo "$what: broken $2: $(grep -ac '^model' "$out/said") files and folders, $(grep -ac "^${fs}fs: " "$out/said") lines of the service's: ok"
    else echo "$what: broken $2: FAIL"; tail -n 5 "$out/said"; fi
    same "broken $2"; exit 0
fi
grep -a '^ops: FAIL' "$out/said" | sed "s/^ops: /$what: /" | head -n 12
grep -aq '^ops: ended' "$out/said" || { echo "$what: $1: the boot came to its end: FAIL"; tail -n 12 "$out/said"; }
grep -a '^model: ' "$out/said" | LC_ALL=C sort > "$out/found"
if cmp -s "$out/found" "$list"; then echo "$what: $1: $(grep -c . "$out/found") files and folders, as they were written; $(sed -n 's/^ops: \([0-9]* reads\) .*/\1/p' "$out/said") here and there: ok"
else echo "$what: $1: files and folders as they were written: FAIL"; diff "$out/found" "$list" | head -n 20; fi
same "$1"
