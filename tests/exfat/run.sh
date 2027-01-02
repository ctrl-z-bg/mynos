#!/bin/sh
# run.sh SEED [OPERATIONS] [CLUSTER]: exfatfs (mynos-e35k.13) on the machine's
# disk: operations at random (tests/ext2/ops.ml, its init.byte), judged by
# fsck.exfat and judge.py.
# run.sh linux: linux.img.xz, a stick that Linux's own exFAT driver filled
# (linux.list: what it said it had), read by exfatfs.
# run.sh cut SEED: the machine stopped dead while it writes; then started again
# on that disk, and more written beside. Lines "exfat: ... ok" or "FAIL". In the
# mynos-test container, from the top of the tree
set -eu
cut=; [ "$1" = cut ] && { cut=1; shift; }
root=$(pwd) t=tests/ext2 out=$(mktemp -d "${TMPDIR:-/tmp}/exfat.XXXXXX")
trap 'rm -rf "$out"' EXIT
drv=ata dev=ata0; { [ "${ARCH:-i386}" = aarch64 ] || [ -n "${VIRTIO:-}" ]; } && drv=vblkd dev=vblk0
disk=$out/disk.img
if [ "$1" = linux ]; then
    python3 -c "import lzma, sys; sys.stdout.buffer.write(lzma.open('tests/exfat/linux.img.xz').read())" > "$disk"; echo "read $drv $dev exfatfs.byte" > "$out/plan"
elif [ "$1" = broken ]; then                    # run.sh broken SEED: that stick with bytes changed in its tables
    python3 -c '
import lzma, random, sys
b = bytearray(lzma.open("tests/exfat/linux.img.xz").read()); r = random.Random(int(sys.argv[1])); u = lambda o: int.from_bytes(b[o:o + 4], "little")
v = 1 << 20; fat, heap, root = v + 512 * u(v + 80), v + 512 * u(v + 88), u(v + 96)
used = [o for o in range(heap, heap + 400 * 4096, 32) if b[o] in (0x81, 0x82, 0x85, 0xC0, 0xC1)]
if sys.argv[1] == "0":                          # (0: four files with names that lead elsewhere)
    for o, n in zip([o for o in used if b[o] == 0x85 and not b[o + 4] & 16], ("\0x", "..", ".", "a/b")):
        b[o + 35] = len(n); b[o + 66:o + 66 + 2 * len(n)] = n.encode("utf-16-le")
        b[o + 1] = 2; b[o + 96:o + 96 + 32] = b[o + 96:o + 96 + 32] if b[o + 96] != 0xC1 else bytes([0x41]) + b[o + 97:o + 128]
        s = 0
        for i in range(96): s = s if i in (2, 3) else ((s & 1) << 15 | s >> 1) + b[o + i] & 65535
        b[o + 2:o + 4] = s.to_bytes(2, "little")
    sys.stdout.buffer.write(b); sys.exit()
for i in range(r.choice([1, 3, 20, 60])):
    o = r.choice([v + 64 + r.randrange(56), fat + r.randrange(2400), r.choice(used) + r.randrange(32), r.choice(used) + r.randrange(32)]) if i else r.choice(used) + r.randrange(32)
    b[o] = r.choice([0, 255, r.randrange(256)])
for o in used:                                  # (half the time the checksums are right again: deeper in)
    n = b[o + 1] + 1
    if b[o] == 0x85 and r.randrange(2) and n < 20:
        s = 0
        for i in range(32 * n): s = s if i in (2, 3) else ((s & 1) << 15 | s >> 1) + b[o + i] & 65535
        b[o + 2:o + 4] = s.to_bytes(2, "little")
if r.randrange(2): b[v + 106] |= 2
sys.stdout.buffer.write(b)' "$2" > "$disk"
    echo "read $drv $dev exfatfs.byte" > "$out/plan"
elif [ "$1" = big ]; then                       # run.sh big IMAGE: a file of 4.2 GB on it (by hand)
    disk=$2; echo "big $drv $dev exfatfs.byte" > "$out/plan"
else
    truncate -s 40M "$disk"; mkfs.exfat -q -c "${3:-4K}" "$disk" > /dev/null
    echo "write $1 ${2:-1200} $drv $dev exfatfs.byte" > "$out/plan"
fi
( cd "$out" && "$root/services/fs/memrofs/tool/createDisk" init.byte="$root/$t/ops.byte" ocamlrun="$root/$t/ocamlrun" \
    vblkd="$root/$t/vblkd" ata.byte="$root/services/ata/ata.byte" exfatfs.byte="$root/services/exfat/exfatfs.byte" \
    mountd="$root/services/mount/mountd" etc/fstab="$root/$t/fstab" tmpfs.byte="$root/services/tmpfs/tmpfs.byte" plan > /dev/null )
log=$out/log; : > "$log"
boot() {
: > "$log"
DISK=$disk MEM=256 timeout "${LIMIT:-100}" tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd "$out/ramdisk.dsk" \
    -- -display none -serial null -serial "file:$log" > "$out/qemu" 2>&1 & q=$!
if [ -n "$cut" ]; then
    while kill -0 $q 2>/dev/null && ! grep -aq 'mounted at' "$log"; do sleep 0.1; done
    sleep "$1"; pkill -9 -f "file=$disk" || true; cut=     # (QEMU, of ours only: $q is its timeout)
fi
while kill -0 $q 2>/dev/null && ! grep -aq '^ops: ended\|PANIC\|^process 1 ' "$log"; do sleep 0.3; done
kill $q 2>/dev/null || true; wait $q 2>/dev/null || true
}
how=write
if [ -n "$cut" ]; then
    boot "$(python3 -c "print(0.5 + $1 * 37 % 90 / 18)")"; how=cut
fi
boot
if [ "$1" = broken ]; then                      # it ends, whatever it says; and the service with no exception
    if grep -aq '^ops: ended' "$log" && ! grep -aqi 'exception\|PANIC' "$log"; then
        echo "exfat: broken $2: $(grep -ac '^model' "$log") files and folders; $(grep -a '^exfatfs: .*\(read only\|not mounted\|not left\)' "$log" | tail -n 1 | tr -d '\r'): ok"
    else echo "exfat: broken $2: FAIL"; tail -n 5 "$log"; fi
    exit 0
fi
[ "$1" = big ] && { grep -a '^ops: \|^exfatfs' "$log"; exit 0; }
[ -n "${OUT:-}" ] && { cp "$log" "$OUT.log"; cp "$disk" "$OUT.img"; }
tr -d '\r' < "$log" > "$out/said"
grep -a '^ops: .*[0-9] operations\|^ops: FAIL\|^exfatfs: .*read only' "$out/said" | sed 's/^ops: /exfat: /' | head -n 12
grep -aq '^ops: ended' "$log" || { echo "exfat: the boot came to its end: FAIL"; tail -n 12 "$out/said"; }
if [ "$1" = linux ]; then
    grep -a '^model: ' "$out/said" | LC_ALL=C sort > "$out/found"
    if cmp -s "$out/found" tests/exfat/linux.list; then echo "exfat: $(grep -c . "$out/found") files and folders that Linux wrote, as it wrote them: ok"
    else echo "exfat: files and folders that Linux wrote, as it wrote them: FAIL"; diff "$out/found" tests/exfat/linux.list | head -n 8; fi
    exit 0
fi
grep -a "not left clean" "$out/said" || true
python3 tests/exfat/judge.py $how "$out/said" "$disk"
