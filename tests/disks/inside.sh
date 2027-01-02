#!/bin/sh
# The disks service and the disk command inside MyNOS (mynos-onhm.2,
# services/disks): a PC (QEMU x86-64 q35, UEFI) started from a stick of
# tools/make-usb-pc.sh's on xHCI, a second stick of 1 GB beside it and a
# SATA disk (ahcid, which /etc/drivers/ahciwrite does not name). Throwaway
# keys made here; nothing of the user's.
#   1. disk list: the three drives, the one MyNOS runs from marked; its
#      stick refused, as the SATA disk (ahciwrite), nothing written;
#   2. -n: the plan of a GPT (an EFI system partition, a FAT32 one
#      labelled), nothing written; carried out: the FAT32 volume mounted by
#      the system a few seconds later, a file written there;
#   3. a file open there: a change refused (busy), the volume still
#      mounted; closed: an MBR (one active FAT32 partition) made in one job
#      of four operations;
#   4. the whole stick formatted (no table);
#   5. the host reads the sticks at each step: sfdisk sees the tables as
#      meant, fsck.fat finds nothing wrong, blkid the labels, the file
#      written inside is there.
# Needs the x86-64 build with its packages (tools/build-x86_64.sh), KVM,
# sfdisk, fsck.fat, blkid, python3. One QEMU at a time.
#
# Usage: tests/disks/inside.sh
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
pk=build/x86_64/tree/tmp/packages
[ -f build/x86_64/tree/build/x86_64/kernel.elf ] && [ -f "$pk/index.json" ] ||
    { echo "disks inside: no x86-64 build with its packages (tools/build-x86_64.sh)"; exit 1; }
for t in sfdisk fsck.fat blkid python3; do command -v $t >/dev/null || { echo "disks inside: no $t"; exit 1; }; done
mkdir -p "$root/tmp"
T=$(mktemp -d "$root/tmp/disksin-XXXXXX")
q= bg=
trap '[ -n "$bg" ] && kill $bg 2>/dev/null; [ -n "$q" ] && kill $q 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
chmod 700 "$T"
fails=0 passes=0
ok() { echo "ok    disks inside: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  disks inside: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
ssh-keygen -q -t ed25519 -N '' -f "$T/user" -C disks-test
ssh-keygen -q -t ed25519 -N '' -f "$T/host" -C disks-host
port=$(( 46000 + $$ % 900 ))

EXT2= ROUND=0 PKGS="nettools" tools/make-usb-pc.sh "${T#"$root"/}/stick.img" 512 > "$T/make" 2>&1 ||
    { tail -5 "$T/make"; echo "disks inside: the stick not made"; exit 1; }
S=$T/stick.img@@1M
printf 'on sshd\n' > "$T/services"
mt mmd -i "$S" ::/etc/secrets/ssh
mt mcopy -i "$S" "$T/user.pub" ::/etc/secrets/ssh/authorized_keys
mt mcopy -i "$S" "$T/host" ::/etc/secrets/ssh/ssh_host_ed25519_key
mt mcopy -i "$S" "$T/host.pub" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub
mt mcopy -i "$S" "$T/services" ::/etc/services
truncate -s 1G "$T/two.img"
truncate -s 2G "$T/sata.img"

boot() {
    : > "$T/s1"; : > "$T/s2"
    qemu-system-x86_64 -machine q35 -accel kvm -m 2048 -smp 2 -bios /usr/share/ovmf/OVMF.fd \
      -device qemu-xhci,id=xhci \
      -drive file="$T/stick.img",format=raw,if=none,id=d1 -device usb-storage,bus=xhci.0,port=1,drive=d1,bootindex=1 \
      -drive file="$T/two.img",format=raw,if=none,id=d2 -device usb-storage,bus=xhci.0,port=2,drive=d2 \
      -drive file="$T/sata.img",format=raw,if=none,id=a0 -device ide-hd,drive=a0,bus=ide.0,serial=MYNOS-DISKS-SATA \
      -netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial file:"$T/s1" -serial file:"$T/s2" >/dev/null 2>&1 &
    q=$!
}
stop() { [ -n "$bg" ] && { kill $bg 2>/dev/null; bg=; }; [ -n "$q" ] && { kill $q; wait $q 2>/dev/null; q=; }; }
known=$T/known
printf '[127.0.0.1]:%s %s\n' $port "$(cat "$T/host.pub")" > "$known"
sshopts="-p $port -i $T/user -o UserKnownHostsFile=$known -o StrictHostKeyChecking=yes -o BatchMode=yes -o LogLevel=ERROR"
# shellcheck disable=SC2086
sshin() { timeout "${SSH_TIMEOUT:-120}" ssh $sshopts user@127.0.0.1 "$@" 2>&1; }
# shellcheck disable=SC2086
sshbg() { ssh $sshopts user@127.0.0.1 "$@" > "$T/bg.$(date +%s%N)" 2>&1 < /dev/null & bg="$bg $!"; }
wait_ssh() { i=0; while [ $i -lt "$1" ] && ! sshin true >/dev/null 2>&1; do sleep 2; i=$((i + 1)); done; sshin true >/dev/null 2>&1; }
# mounted at /mnt/DEV within N seconds
mounted() { i=0; while [ $i -lt "$2" ]; do sshin "ls /mnt/$1" >/dev/null 2>&1 && sshin mount | grep -q "/mnt/$1 " && return 0; sleep 2; i=$((i + 2)); done; return 1; }
# the host: sfdisk's view of an image: label, then "start size type bootable name" a line
table() {
    sfdisk --json "$1" 2>/dev/null | python3 -c '
import json, sys
try: t = json.load(sys.stdin)["partitiontable"]
except Exception: print("none"); sys.exit(0)
print(t["label"])
for p in t.get("partitions", []):
    print(p["start"], p["size"], p["type"].upper(), p.get("bootable", False), p.get("name", "-"))'
}
part_fsck() {   # IMAGE START SIZE
    dd if="$1" of="$T/part.img" bs=512 skip="$2" count="$3" conv=sparse status=none
    fsck.fat -n "$T/part.img" > "$T/fsck" 2>&1 || { sed 's/^/      /' "$T/fsck" | head; return 1; }
}

# ---- 1. the drives; refusals
boot
check "ssh in" 'wait_ssh 90' || { tail -30 "$T/s1" "$T/s2"; exit 1; }
sshin disk list > "$T/list"
sed 's/^/      list: /' "$T/list"
me=$(awk '/MyNOS runs from it/ {print $1; exit}' "$T/list")
two=$(awk '/, 1.0 GB/ {print $1; exit}' "$T/list")
check "disk list: the stick MyNOS runs from ($me) marked, the other stick ($two), the SATA disk (ahci0)" \
    '[ -n "$me" ] && [ -n "$two" ] && [ "$me" != "$two" ] && grep -q "^ahci0 " "$T/list"'
stick_before=$(sha "$T/stick.img") sata_before=$(sha "$T/sata.img")
sshin disk --yes part "$me" new gpt > "$T/r1"
sshin disk --yes part ahci0 new gpt > "$T/r2"
check "refused: the stick MyNOS runs from; the SATA disk ahciwrite does not name" \
    'grep -q "MyNOS runs from it: never written" "$T/r1" && grep -q "ahciwrite does not name" "$T/r2"' ||
    sed 's/^/      refused: /' "$T/r1" "$T/r2"

# ---- 2. a GPT planned, then made
two_before=$(sha "$T/two.img")
sshin disk -n part "$two" new gpt + add 256M esp + add rest fat32 Data + format 2 fat32 DATA > "$T/plan"
sed 's/^/      plan: /' "$T/plan"
check "-n: the plan (a new GPT, partitions 1 and 2, FAT32 made on 2), nothing written" \
    'grep -q "a new GPT" "$T/plan" && grep -q "partition 1 added: EFI system" "$T/plan" && grep -q "partition 2 added: Microsoft basic data" "$T/plan" &&
     grep -q "FAT32 made on partition 2" "$T/plan" && grep -q "planned: nothing written" "$T/plan" && [ "$(sha "$T/two.img")" = "$two_before" ]'
SSH_TIMEOUT=300 sshin disk --yes part "$two" new gpt + add 256M esp + add rest fat32 Data + format 2 fat32 DATA > "$T/gpt"
sed 's/^/      gpt: /' "$T/gpt"
check "carried out: the table written and read back, FAT32 made" \
    'grep -q "the partition table written, read back the same" "$T/gpt" && grep -q "partition 2: FAT32" "$T/gpt" && grep -q ": done$" "$T/gpt"'
check "the new volume mounted by the system at /mnt/$two" 'mounted "$two" 40'
sshin "echo made-inside > /mnt/$two/inside.txt && cat /mnt/$two/inside.txt" > "$T/w"
check "a file written there" 'grep -q made-inside "$T/w"'

# ---- 3. busy while a file is open; then an MBR in one job
sshbg "sleep 25 < /mnt/$two/inside.txt"
sleep 3
sshin disk --yes part "$two" new mbr + add rest fat32 + active 1 + format 1 fat32 STICK > "$T/busy"
check "a file open there: refused (busy), still mounted" 'grep -q "busy" "$T/busy" && sshin "cat /mnt/$two/inside.txt" | grep -q made-inside' ||
    sed 's/^/      busy: /' "$T/busy"
sshin sync >/dev/null; sleep 25
sshin shutdown >/dev/null 2>&1; sleep 15; stop
table "$T/two.img" > "$T/t-gpt"
sed 's/^/      host: /' "$T/t-gpt"
set -- $(sed -n 3p "$T/t-gpt")
check "the host: a GPT (EFI system of 256 MB, basic data named Data), FAT32 clean, labelled DATA, the file written inside there" \
    'sed -n 1p "$T/t-gpt" | grep -qx gpt && sed -n 2p "$T/t-gpt" | grep -q "^2048 524288 C12A7328-F81F-11D2-BA4B-00A0C93EC93B " &&
     [ "$5" = Data ] && part_fsck "$T/two.img" "$1" "$2" && blkid -p -o export "$T/part.img" | grep -qx LABEL=DATA &&
     [ "$(mt mtype -i "$T/part.img" ::/inside.txt)" = made-inside ]'

boot
check "ssh in again" 'wait_ssh 90' || { tail -30 "$T/s1" "$T/s2"; exit 1; }
mounted "$two" 40 >/dev/null
SSH_TIMEOUT=300 sshin disk --yes part "$two" new mbr + add rest fat32 + active 1 + format 1 fat32 STICK > "$T/mbr"
sed 's/^/      mbr: /' "$T/mbr"
sshin disk list "$two" > "$T/l-mbr"
check "closed: an MBR in one job (new, add, active, format), as disk list shows it" \
    'grep -q ": done$" "$T/mbr" && mounted "$two" 40 && grep -q "MBR, signature" "$T/l-mbr" &&
     grep -q "  1 *2048 .*FAT32 (LBA), active$" "$T/l-mbr"' || sed 's/^/      list: /' "$T/l-mbr"

# ---- 4. the whole stick formatted
SSH_TIMEOUT=300 sshin disk --yes format "$two" fat32 WHOLE > "$T/whole"
check "the whole stick formatted (no table)" 'grep -q ": done$" "$T/whole" && mounted "$two" 40' || sed 's/^/      whole: /' "$T/whole"
sshin shutdown >/dev/null 2>&1; sleep 15; stop
check "the host: no table on it, FAT32 clean, labelled WHOLE" \
    '[ "$(table "$T/two.img")" = none ] && fsck.fat -n "$T/two.img" >/dev/null 2>&1 && blkid -p -o export "$T/two.img" | grep -qx LABEL=WHOLE'
check "the stick MyNOS ran from and the SATA disk as they were" \
    '[ "$(sha "$T/sata.img")" = "$sata_before" ] && table "$T/stick.img" | sed -n 1p | grep -qx dos'

echo "disks inside: $passes ok, $fails FAIL"
[ $fails = 0 ]
