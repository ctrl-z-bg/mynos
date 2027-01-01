#!/bin/sh
# MyNOS installed on a PC's own disk as a BIOS starts it (mynos-hxql,
# packages/imager/install.ml's MBR): QEMU q35 with its BIOS (SeaBIOS), a
# stick of tools/make-usb-pc.sh's on xHCI, a SATA disk of 8 GB on q35's
# AHCI holding an old MBR partition with junk. Throwaway keys; QEMU's disks
# only, made here. For the x86-64 system (qemu64) and the i386 one
# (qemu32: no long mode, GRUB's fourth entry; the N270 netbooks'):
#   1. from the stick: GRUB said its platform (init's log: pc); the plan
#      says an MBR, as a BIOS starts it; installed, read back;
#   2. the host reads the disk: an MBR, one FAT32 partition from 1 MB,
#      active; the stick's boot code and GRUB's core in the gap; no GPT;
#      the old partition's junk gone; the profile's settings on it;
#   3. the disk alone, under the BIOS: MyNOS starts from it, ssh in, its
#      name; init's log says pc;
#   4. (x86-64) the same disk alone under UEFI (OVMF): started from its FAT
#      partition, as the stick is; init's log says efi.
# Needs the x86-64 build with its packages (tools/build-x86_64.sh) and the
# i386 one (tools/build-all.sh), KVM, python3. One QEMU at a time.
#
# Usage: tests/imager/bios.sh
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
pk=build/x86_64/tree/tmp/packages
[ -f build/x86_64/tree/build/x86_64/kernel.elf ] && [ -f "$pk/index.json" ] ||
    { echo "imager bios: no x86-64 build with its packages (tools/build-x86_64.sh)"; exit 1; }
mkdir -p "$root/tmp"
T=$(mktemp -d "$root/tmp/imagerbios-XXXXXX")
q=
trap '[ -n "$q" ] && kill $q 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
chmod 700 "$T"
fails=0 passes=0
ok() { echo "ok    imager bios: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  imager bios: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }
ssh-keygen -q -t ed25519 -N '' -f "$T/user" -C imager-test
ssh-keygen -q -t ed25519 -N '' -f "$T/host" -C imager-host
ssh-keygen -q -t ed25519 -N '' -f "$T/host2" -C imager-host2
port=$(( 48000 + $$ % 900 ))
SATA=MYNOS-BIOS-SATA

EXT2= ROUND=0 FIRSTUSER=user PKGS="imager nettools" tools/make-usb-pc.sh "${T#"$root"/}/stick.img" 512 > "$T/make" 2>&1 ||
    { tail -5 "$T/make"; echo "imager bios: the stick not made"; exit 1; }
S=$T/stick.img@@1M
printf 'on sshd\n' > "$T/services"; printf '%s\n' "$SATA" > "$T/ahciwrite"
mt mmd -i "$S" ::/etc/secrets/ssh ::/etc/drivers
mt mcopy -i "$S" "$T/user.pub" ::/etc/secrets/ssh/authorized_keys
mt mcopy -i "$S" "$T/host" ::/etc/secrets/ssh/ssh_host_ed25519_key
mt mcopy -i "$S" "$T/host.pub" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub
mt mcopy -i "$S" "$T/services" ::/etc/services
mt mcopy -i "$S" "$T/ahciwrite" ::/etc/drivers/ahciwrite

cat > "$T/install.profile" <<P
machine pc
name biosdisk
ssh-key user.pub
ssh-host-key host2
service on sshd
P

# a disk that held something: an MBR partition at 100 MB with junk at its start
olddisk() {
    truncate -s 8G "$1"
    python3 - "$1" <<'PY'
import struct, sys
with open(sys.argv[1], 'r+b') as f:
    f.seek(446); f.write(struct.pack('<B3sB3sII', 0x80, b'\xfe\xff\xff', 0x83, b'\xfe\xff\xff', 204800, 409600))
    f.seek(510); f.write(b'\x55\xaa')
    f.seek(204800 * 512); f.write(b'OLD-LINUX-JUNK' * 100)
PY
}

boot() {   # CPU FIRMWARE(bios|uefi) stick|"" (the stick first, or the disk alone)
    : > "$T/s1"; : > "$T/s2"
    fw=; [ "$2" = uefi ] && fw="-bios /usr/share/ovmf/OVMF.fd"
    devs=
    [ "$3" = stick ] && devs="-device qemu-xhci,id=xhci -drive file=$T/stick.img,format=raw,if=none,id=d1 -device usb-storage,bus=xhci.0,port=1,drive=d1,bootindex=1"
    # shellcheck disable=SC2086
    qemu-system-x86_64 -machine q35 -accel kvm -cpu "$1" -m 2048 -smp 2 $fw $devs \
      -drive file="$disk",format=raw,if=none,id=a0 -device ide-hd,drive=a0,bus=ide.0,serial=$SATA,bootindex=2 \
      -netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial file:"$T/s1" -serial file:"$T/s2" >"$T/qemu.out" 2>&1 &
    q=$!
}
off() {
    sshin shutdown >/dev/null 2>&1
    i=0; while [ $i -lt 90 ] && kill -0 $q 2>/dev/null; do sleep 1; i=$((i + 1)); done
    if kill -0 $q 2>/dev/null; then kill $q; wait $q 2>/dev/null; q=; return 1; fi
    wait $q 2>/dev/null; q=; return 0
}
known=$T/known
host_is() { printf '[127.0.0.1]:%s %s\n' $port "$(cat "$1")" > "$known"; }
sshin() { timeout "${SSH_TIMEOUT:-60}" ssh -p $port -i "$T/user" -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
            -o BatchMode=yes -o LogLevel=ERROR user@127.0.0.1 "$@" 2>&1; }
scpin() { scp -q -P $port -i "$T/user" -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
            -o BatchMode=yes -o LogLevel=ERROR "$@" 2>/dev/null; }
wait_ssh() { i=0; while [ $i -lt "$1" ] && ! sshin true >/dev/null 2>&1; do sleep 2; i=$((i + 1)); done; sshin true >/dev/null 2>&1; }
serial() { cat "$T/s1" "$T/s2"; }

for cpu in qemu64 qemu32; do
    disk=$T/disk-$cpu.img
    olddisk "$disk"
    # ---- 1. from the stick, under the BIOS
    host_is "$T/host.pub"
    boot $cpu bios stick
    check "$cpu: the stick under the BIOS: ssh in" 'wait_ssh 120' || { cat "$T/qemu.out"; tail -n 30 "$T/s1" "$T/s2"; continue; }
    check "$cpu: init says GRUB's platform: pc" 'serial | grep -a -q "the boot.s firmware (GRUB.s platform): pc"'
    scpin "$T/install.profile" "$T/user.pub" "$T/host2" "$T/host2.pub" user@127.0.0.1:/home/user/
    sshin imager -n /home/user/install.profile ahci0 > "$T/plan-$cpu"
    sed 's/^/      plan: /' "$T/plan-$cpu"
    check "$cpu: the plan: an MBR, as a BIOS starts it, since a BIOS started this machine" \
        'grep -q "ahci0: MyNOS installed on it, as a BIOS starts it (this machine was started by a BIOS): an MBR with GRUB.s boot code" "$T/plan-$cpu"'
    t0=$(date +%s)
    SSH_TIMEOUT=1800 sshin imager --yes /home/user/install.profile ahci0 --from self > "$T/inst-$cpu"; st=$?
    sed 's/^/      install: /' "$T/inst-$cpu"
    echo "      (the install: $(( $(date +%s) - t0 )) s)"
    check "$cpu: installed: an MBR, written, read back the same" \
        '[ $st = 0 ] && grep -q "ahci0: an MBR with GRUB.s boot code, a partition of 4096 MB, active" "$T/inst-$cpu" &&
         grep -q "MB written, read back the same; disk signature" "$T/inst-$cpu" && grep -q ": ready (in [0-9]* s)" "$T/inst-$cpu"'
    off || no "$cpu: the stick powers off"

    # ---- 2. the host reads the disk
    check "$cpu: an MBR: one partition, FAT32, active, from 1 MB, 4 GB; the stick's boot code and GRUB's core; no GPT; the junk gone" \
        'python3 - "$disk" "$T/stick.img" <<'"'"'PY'"'"'
import struct, sys
d = open(sys.argv[1], "rb"); s = open(sys.argv[2], "rb")
m = d.read(512); sm = s.read(512)
e = struct.unpack("<B3sB3sII", m[446:462])
assert m[510:512] == b"\x55\xaa", "no signature"
assert e[0] == 0x80 and e[2] == 0x0C and e[4] == 2048 and e[5] == 4096 * 2048, e
assert m[462:510] == bytes(48), "other partitions"
assert m[:440] == sm[:440], "boot code"
assert d.read(2047 * 512) == s.read(2047 * 512), "the gap"
d.seek(512); assert d.read(8) != b"EFI PART"
d.seek(8 * 2**30 - 512); assert d.read(8) != b"EFI PART"
d.seek(204800 * 512); assert b"OLD-LINUX-JUNK" not in d.read(1 << 20)
PY'
    D=$disk@@1M
    check "$cpu: the volume: the profile's name, ahciwrite the disk's, the installed marker" \
        '[ "$(mt mtype -i "$D" ::/etc/ipc/name)" = biosdisk ] && [ "$(mt mtype -i "$D" ::/etc/drivers/ahciwrite)" = "$SATA" ] &&
         [ "$(mt mtype -i "$D" ::/etc/installed)" = ahci0 ]'

    # ---- 3. the disk alone, under the BIOS
    host_is "$T/host2.pub"
    boot $cpu bios ""
    check "$cpu: the disk alone under the BIOS: started, ssh in, its name" \
        'wait_ssh 120 && [ "$(sshin cat /etc/ipc/name | tr -d "\r")" = biosdisk ]' || tail -n 30 "$T/s1" "$T/s2"
    check "$cpu: init says pc" 'serial | grep -a -q "the boot.s firmware (GRUB.s platform): pc"'
    off || no "$cpu: the disk powers off"

    # ---- 4. the same disk under UEFI (x86-64: OVMF's is 64-bit)
    if [ $cpu = qemu64 ]; then
        boot $cpu uefi ""
        check "$cpu: the disk alone under UEFI: started from its FAT partition, ssh in, init says efi" \
            'wait_ssh 120 && [ "$(sshin cat /etc/ipc/name | tr -d "\r")" = biosdisk ] &&
             serial | grep -a -q "the boot.s firmware (GRUB.s platform): efi"' || tail -n 30 "$T/s1" "$T/s2"
        off || no "$cpu: the disk powers off (UEFI)"
    fi
done

echo "imager bios: $passes ok, $fails FAIL"
[ $fails = 0 ]
