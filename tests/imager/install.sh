#!/bin/sh
# MyNOS installed on a PC's own disk by the imager (mynos-85gq,
# packages/imager/install.ml): QEMU x86-64 q35 under UEFI (OVMF), a stick of
# tools/make-usb-pc.sh's on xHCI, a SATA disk of 8 GB on q35's AHCI (its
# serial set) holding a laptop's GPT as the Acer TravelMate P253-M's (an
# EFI system partition of 1 GB with files, a Linux partition with junk, a
# backup GPT at its end: tests/imager/gpt.py). Throwaway keys; QEMU's disks
# only, made here.
#   1. from the stick: the install refused without /etc/drivers/ahciwrite,
#      the disk as it was (its SHA-256); with it, written and read back.
#      The host reads it: a valid GPT, the backup at the end, the old
#      GUIDs nowhere, the old partitions' signatures gone, one ESP of 4 GB
#      holding FAT32 with the system, the profile's settings, ahciwrite
#      naming the disk, none of the stick's secrets, logs or homes.
#   2. the disk alone: MyNOS starts from it (no stick), its /mnt/disk0 on
#      ahci0, a file written and read back over ssh, a clean power-off;
#      a second start finds the file.
#   3. both: the stick started, its own system (the disk mounted read only
#      at /mnt/ahci0); the disk started, its own (the stick at /mnt/usb0).
#   4. the hardware round's steps (tests/hwround, "round disk"): a
#      roundinstall naming another machine: nothing; naming this one: a
#      second disk installed with the round's program, switches and ssh
#      keys, roundinstall left out; again: not installed again; the disk
#      alone started with the stick's keys; its /var/hwinfo copied back
#      into the stick's /var/hwinfo/MACHINE/fromdisk at the next stick start.
# Needs the x86-64 build with its packages (tools/build-x86_64.sh) and
# tests/hwround/hwround.byte (tools/build-all.sh), KVM, python3. One QEMU at
# a time.
#
# Usage: tests/imager/install.sh
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
pk=build/x86_64/tree/tmp/packages
[ -f build/x86_64/tree/build/x86_64/kernel.elf ] && [ -f "$pk/index.json" ] ||
    { echo "imager install: no x86-64 build with its packages (tools/build-x86_64.sh)"; exit 1; }
[ -f tests/hwround/hwround.byte ] || { echo "imager install: no tests/hwround/hwround.byte (tools/build-all.sh)"; exit 1; }
mkdir -p "$root/tmp"
T=$(mktemp -d "$root/tmp/imagerinst-XXXXXX")
q=
trap '[ -n "$q" ] && kill $q 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
chmod 700 "$T"
fails=0 passes=0
ok() { echo "ok    imager install: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  imager install: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }
gpt() { python3 tests/imager/gpt.py "$@"; }
ssh-keygen -q -t ed25519 -N '' -f "$T/user" -C imager-test
ssh-keygen -q -t ed25519 -N '' -f "$T/host" -C imager-host
ssh-keygen -q -t ed25519 -N '' -f "$T/host2" -C imager-host2
port=$(( 48000 + $$ % 900 ))
SATA1=MYNOS-TM-SATA1 SATA2=MYNOS-TM-SATA2

# the stick: the imager and nettools on it, sshd on, the test's keys,
# markers of its own; the round's program and two of its switches
EXT2= ROUND=0 PKGS="imager nettools" tools/make-usb-pc.sh "${T#"$root"/}/stick.img" 512 > "$T/make" 2>&1 ||
    { tail -5 "$T/make"; echo "imager install: the stick not made"; exit 1; }
S=$T/stick.img@@1M
printf 'on sshd\n' > "$T/services"; printf 'first\n' > "$T/name"
printf 'MARKER-SECRET\n' > "$T/m-secret"; printf 'MARKER-LOG\n' > "$T/m-log"; : > "$T/empty"
mt mmd -i "$S" ::/etc/secrets/ssh ::/etc/ipc ::/etc/drivers ::/home/user/round
mt mcopy -i "$S" "$T/user.pub" ::/etc/secrets/ssh/authorized_keys
mt mcopy -i "$S" "$T/host" ::/etc/secrets/ssh/ssh_host_ed25519_key
mt mcopy -i "$S" "$T/host.pub" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub
mt mcopy -i "$S" "$T/services" ::/etc/services
mt mcopy -i "$S" "$T/name" ::/etc/ipc/name
mt mcopy -i "$S" "$T/m-secret" ::/etc/secrets/marker-secret
mt mcopy -i "$S" "$T/m-log" ::/var/log/marker.log
mt mcopy -i "$S" tests/hwround/hwround.byte ::/home/user/round/vncd.byte
mt mcopy -i "$S" "$T/empty" ::/home/user/roundauto
mt mcopy -i "$S" "$T/empty" ::/etc/drivers/displaytimes

# a laptop's disk: a TravelMate's GPT, its ESP formatted with files; its
# FAT serial the stick's (two volumes alike: only MyNOS's is taken by it)
stick_serial=$(python3 -c 'import sys; f = open(sys.argv[1], "rb"); f.seek(2048 * 512 + 67); print(f.read(4)[::-1].hex())' "$T/stick.img")
fake() {   # DISK: its old GUIDs into DISK.guids, the Linux partition's ends into DISK.linux
    gpt fake "$1" 8192 > "$1.out" || return 1
    head -3 "$1.out" > "$1.guids"; tail -1 "$1.out" > "$1.linux"
    mt mformat -i "$1@@1M" -F -T 2097152 -v ESP -N "$stick_serial" :: &&
    mt mmd -i "$1@@1M" ::/EFI ::/EFI/BOOT ::/EFI/ubuntu &&
    printf 'OLD-LOADER\n' > "$T/old" && mt mcopy -i "$1@@1M" "$T/old" ::/EFI/BOOT/BOOTX64.EFI &&
    mt mcopy -i "$1@@1M" "$T/old" ::/EFI/ubuntu/grub.cfg
}
fake "$T/tm1.img" || { echo "imager install: the fake disk not made"; exit 1; }
sha() { sha256sum "$1" | cut -d' ' -f1; }

cat > "$T/install.profile" <<P
machine pc
name installed
ssh-key user.pub
ssh-host-key host2
service on sshd
P

boot() {   # stick|"" DISK|"" SERIAL FIRST (stick or disk: the firmware's first)
    : > "$T/s1"; : > "$T/s2"
    devs= first=$4
    if [ "$1" = stick ]; then
        devs="-drive file=$T/stick.img,format=raw,if=none,id=d1 -device usb-storage,bus=xhci.0,port=1,drive=d1"
        [ "$first" = stick ] && devs="$devs,bootindex=1" || devs="$devs,bootindex=2"
    fi
    if [ -n "$2" ]; then
        devs="$devs -drive file=$2,format=raw,if=none,id=a0 -device ide-hd,drive=a0,bus=ide.0,serial=$3"
        [ "$first" = disk ] && devs="$devs,bootindex=1" || devs="$devs,bootindex=2"
    fi
    # shellcheck disable=SC2086
    qemu-system-x86_64 -machine q35 -accel kvm -m 2048 -smp 2 -bios /usr/share/ovmf/OVMF.fd \
      -device qemu-xhci,id=xhci $devs \
      -netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial file:"$T/s1" -serial file:"$T/s2" >"$T/qemu.out" 2>&1 &
    q=$!
}
# (shutdown, then QEMU gone within S seconds: a clean power-off)
off() {
    sshin shutdown >/dev/null 2>&1
    i=0; while [ $i -lt "${1:-90}" ] && kill -0 $q 2>/dev/null; do sleep 1; i=$((i + 1)); done
    if kill -0 $q 2>/dev/null; then kill $q; wait $q 2>/dev/null; q=; return 1; fi
    wait $q 2>/dev/null; q=; return 0
}
stop() { [ -n "$q" ] && { kill $q; wait $q 2>/dev/null; q=; }; }
known=$T/known
host_is() { printf '[127.0.0.1]:%s %s\n' $port "$(cat "$1")" > "$known"; }
sshin() { timeout "${SSH_TIMEOUT:-60}" ssh -p $port -i "$T/user" -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
            -o BatchMode=yes -o LogLevel=ERROR user@127.0.0.1 "$@" 2>&1; }
scpin() { scp -q -P $port -i "$T/user" -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
            -o BatchMode=yes -o LogLevel=ERROR "$@" 2>/dev/null; }
wait_ssh() { i=0; while [ $i -lt "$1" ] && ! sshin true >/dev/null 2>&1; do sleep 2; i=$((i + 1)); done; sshin true >/dev/null 2>&1; }
kernel_log() { cat "$T/s1" "$T/s2"; }

# ---- 1. from the stick: refused, then installed
host_is "$T/host.pub"
boot stick "$T/tm1.img" "$SATA1" stick
check "the stick: ssh in" 'wait_ssh 90' || { cat "$T/qemu.out"; tail -n 40 "$T/s1" "$T/s2"; exit 1; }
scpin "$T/install.profile" "$T/user.pub" "$T/host2" "$T/host2.pub" user@127.0.0.1:/home/user/
i=0; while [ $i -lt 30 ] && [ -z "$(sshin ls /var/hwinfo)" ]; do sleep 2; i=$((i + 1)); done
# (ls colours its names, a folder's with its /)
machine=$(sshin ls /var/hwinfo | head -1 | sed 's/\x1b\[[0-9;]*m//g; s|/$||' | tr -d '\r')
echo "      this machine: $machine"
sshin imager devices > "$T/devices"; sed 's/^/      devices: /' "$T/devices"
check "imager devices: the SATA disk (8 GB) beside the stick" 'grep -q "^ahci0  *8192 MB" "$T/devices"'
before=$(sha "$T/tm1.img")
sshin imager --yes /home/user/install.profile ahci0 > "$T/refused"
sed 's/^/      refused: /' "$T/refused"
check "without /etc/drivers/ahciwrite: refused, its driver quoted, the disk as it was" \
    'grep -q "ahci0: its driver does not take writes: denied: ahci0 is read only: no /etc/drivers/ahciwrite" "$T/refused" &&
     ! grep -q writing "$T/refused" && [ "$(sha "$T/tm1.img")" = "$before" ]'
sshin "echo $SATA1 > /etc/drivers/ahciwrite"
sshin imager -n /home/user/install.profile ahci0 > "$T/plan"
sed 's/^/      plan: /' "$T/plan"
check "the plan: MyNOS installed on it, a GPT and its ESP, ahciwrite; nothing written" \
    'grep -q "ahci0: MyNOS installed on it, as a UEFI PC starts it (this machine was started by UEFI): a GPT, an EFI system partition of 4096 MB" "$T/plan" &&
     grep -q "ahciwrite naming its serial on it" "$T/plan" && ! grep -q writing "$T/plan" && [ "$(sha "$T/tm1.img")" = "$before" ]'
t0=$(date +%s)
SSH_TIMEOUT=1200 sshin imager --yes /home/user/install.profile ahci0 --from self > "$T/inst"; st=$?
sed 's/^/      install: /' "$T/inst"
echo "      (the install: $(( $(date +%s) - t0 )) s)"
check "installed: the old partitions' ends zeroed, written, read back the same, ready" \
    '[ $st = 0 ] && grep -q "its 2 old partitions. first and last MB zeroed" "$T/inst" && grep -q "MB written, read back the same; disk " "$T/inst" &&
     grep -q ": ready (in [0-9]* s)" "$T/inst"'
check "the clean-up said, ahciwrite on it naming the disk" \
    'grep -q "this machine.s own taken off it" "$T/inst" && grep -q "/etc/drivers/ahciwrite on it: $SATA1, its own disk, writable by it" "$T/inst" &&
     ! grep -q "note: its GRUB does not say" "$T/inst"'
i=0; while [ $i -lt 30 ] && ! sshin ls /mnt/ahci0/boot/mynos 2>/dev/null | grep -q kernel.elf; do sleep 2; i=$((i + 1)); done
sshin 'echo x > /mnt/ahci0/written.txt' > "$T/ro"
check "the stick sees it at /mnt/ahci0, read only" \
    'sshin ls /mnt/ahci0/boot/mynos | grep -q kernel.elf && ! mt mtype -i "$T/tm1.img@@1M" ::/written.txt >/dev/null' ||
    { sed 's/^/      ro: /' "$T/ro"; sshin imager devices; }
check "the stick powers off" 'off'

# ---- the host reads the disk
gpt check "$T/tm1.img" $(cat "$T/tm1.img.guids") > "$T/check"; st=$?
sed 's/^/      gpt: /' "$T/check"
volume=$(sed -n 's/^serial //p' "$T/check")
check "a valid GPT, its backup at the end, one ESP of FAT32 filling it, the old GUIDs nowhere ($(grep -c '^ok' "$T/check") checks)" '[ $st = 0 ]'
if command -v sgdisk >/dev/null; then
    check "sgdisk -v: no problems" 'sgdisk -v "$T/tm1.img" > "$T/sgdisk" 2>&1; grep -q "No problems found" "$T/sgdisk"' ||
        sed 's/^/      sgdisk: /' "$T/sgdisk"
fi
check "the old Linux partition's signatures gone" 'gpt zero "$T/tm1.img" $(cat "$T/tm1.img.linux") >/dev/null'
D=$T/tm1.img@@1M
check "the ESP: GRUB at the removable path, the kernel, the old ESP's files gone" \
    'mt mtype -i "$D" ::/boot/grub/grub.cfg | grep -q "disk=\$mynos_disk" && mt mdir -b -i "$D" ::/boot/mynos | grep -q kernel.elf &&
     mt mcopy -i "$D" ::/EFI/BOOT/BOOTX64.EFI "$T/efi1" && mt mcopy -i "$T/stick.img@@1M" ::/EFI/BOOT/BOOTX64.EFI "$T/efi0" &&
     cmp -s "$T/efi0" "$T/efi1" && ! mt mdir -i "$D" ::/EFI/ubuntu >/dev/null'
check "the ESP: the profile's name, keys and host key; ahciwrite the disk's serial alone" \
    '[ "$(mt mtype -i "$D" ::/etc/ipc/name)" = installed ] && [ "$(mt mtype -i "$D" ::/etc/drivers/ahciwrite)" = "$SATA1" ] &&
     [ "$(mt mtype -i "$D" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub)" = "$(cat "$T/host2.pub")" ] &&
     mt mtype -i "$D" ::/etc/secrets/ssh/authorized_keys | grep -q "$(cut -d" " -f2 "$T/user.pub")"'
check "the ESP: none of the stick's secrets, logs, switches, round" \
    '! mt mtype -i "$D" ::/etc/secrets/marker-secret >/dev/null && ! mt mtype -i "$D" ::/var/log/marker.log >/dev/null &&
     ! mt mtype -i "$D" ::/etc/drivers/displaytimes >/dev/null && ! mt mdir -i "$D" ::/home/user/round >/dev/null &&
     [ -z "$(mt mdir -b -i "$D" ::/var/hwinfo)" ]'
if command -v fsck.fat >/dev/null; then
    dd if="$T/tm1.img" of="$T/esp.img" bs=1M skip=1 count=4096 conv=sparse status=none
    # (but FSInfo's free count, which fatfs makes "unknown" at each start,
    # and the clusters of files written on the stick while it was copied:
    # taken in the FAT copied last, as for a stick's copy)
    fsck.fat -n "$T/esp.img" > "$T/fsck" 2>&1
    sed 's/^/      fsck: /' "$T/fsck"
    check "fsck.fat finds the ESP's FAT32 sound (but FSInfo's free count, a few clusters of the live copy)" \
        '[ -z "$(grep -v -E "^fsck.fat |^Reclaimed [0-9]+ unused clusters|^Free cluster summary uninitialized|^ *\$|^Leaving filesystem unchanged|files, [0-9]+/[0-9]+ clusters\$" "$T/fsck")" ] &&
         grep -q "files, [0-9]*/[0-9]* clusters" "$T/fsck"'
    rm -f "$T/esp.img"
fi

# ---- 2. the disk alone
host_is "$T/host2.pub"
boot "" "$T/tm1.img" "$SATA1" disk
check "the disk alone: MyNOS starts from it (UEFI's removable path), ssh in with the profile's keys" 'wait_ssh 120' ||
    { tail -n 40 "$T/s1" "$T/s2"; }
check "its name, its disk ahci0 at /mnt/disk0 (the boot's disk=$volume)" \
    '[ "$(sshin cat /etc/ipc/name)" = installed ] && sshin imager devices > "$T/dev2" &&
     grep -q "^ahci0 .*MyNOS started from it (/mnt/disk0)" "$T/dev2" && kernel_log | grep -aiq "init: the boot.s disk: its volume $volume"' ||
    sed 's/^/      devices: /' "$T/dev2"
sshin 'echo HELLO-FROM-THE-DISK > /home/user/hello.txt'
check "a file written, read back" '[ "$(sshin cat /home/user/hello.txt)" = HELLO-FROM-THE-DISK ]'
check "a clean power-off" 'off'
check "the host finds the file on the ESP" '[ "$(mt mtype -i "$D" ::/home/user/hello.txt)" = HELLO-FROM-THE-DISK ]'
boot "" "$T/tm1.img" "$SATA1" disk
check "a second start: the file there" 'wait_ssh 120 && [ "$(sshin cat /home/user/hello.txt)" = HELLO-FROM-THE-DISK ]'
check "a second clean power-off" 'off'

# ---- 3. both there
host_is "$T/host.pub"
boot stick "$T/tm1.img" "$SATA1" stick
check "both, the stick first: the stick's system, the disk read only at /mnt/ahci0" \
    'wait_ssh 90 && [ "$(sshin cat /etc/ipc/name)" = first ] && sshin imager devices > "$T/dev3" &&
     grep -q "^usb0 .*MyNOS started from it (/mnt/disk0)" "$T/dev3" && ! grep -q "^ahci0 .*MyNOS started" "$T/dev3"' ||
    sed 's/^/      devices: /' "$T/dev3"
off || no "the stick powers off (both there)"
host_is "$T/host2.pub"
boot stick "$T/tm1.img" "$SATA1" disk
check "both, the disk first: the disk's system, the stick at /mnt/usb0" \
    'wait_ssh 120 && [ "$(sshin cat /etc/ipc/name)" = installed ] && [ "$(sshin cat /home/user/hello.txt)" = HELLO-FROM-THE-DISK ] &&
     sshin imager devices > "$T/dev4" && grep -q "^ahci0 .*MyNOS started from it (/mnt/disk0)" "$T/dev4" &&
     i=0 && while [ $i -lt 20 ] && ! sshin ls /mnt/usb0/etc/ipc 2>/dev/null | grep -q name; do sleep 2; i=$((i + 1)); done &&
     [ "$(sshin cat /mnt/usb0/etc/ipc/name)" = first ]' ||
    sed 's/^/      devices: /' "$T/dev4"
off || no "the disk powers off (both there)"

# ---- 4. the hardware round's steps, onto a second disk
fake "$T/tm2.img" || no "the second fake disk made"
host_is "$T/host.pub"
boot stick "$T/tm2.img" "$SATA2" stick
wait_ssh 90 || no "the stick again: ssh in"
sshin "printf '%s\n%s\n' $SATA1 $SATA2 > /etc/drivers/ahciwrite; echo another-machine > /etc/drivers/roundinstall"
before=$(sha "$T/tm2.img")
round() {   # (its lines: the kernel's log, by the serial port and by log)
    SSH_TIMEOUT=${1:-120} sshin 'ocamlrun /home/user/round/vncd.byte disk' > /dev/null
    { kernel_log; sshin log; } | grep -a "round: " > "$T/round"
}
round
check "the round: a roundinstall naming another machine, nothing written" \
    'grep -q "round: install: roundinstall names another-machine, this is $machine: not installed" "$T/round" &&
     [ "$(sha "$T/tm2.img")" = "$before" ]' || sed 's/^/      round: /' "$T/round"
sshin "echo $machine > /etc/drivers/roundinstall"
round 1500
sed -n '/roundinstall names another/,$p' "$T/round" | sed 's/^/      round: /' | tail -40
check "the round: this machine named, ahci0 installed, the time said" \
    'grep -q "round: install: done in [0-9]* s (code 0)" "$T/round"'
i=0; while [ $i -lt 40 ] && ! sshin ls /mnt/ahci0/boot/mynos 2>/dev/null | grep -q kernel.elf; do sleep 2; i=$((i + 1)); done
round
check "the round again: this build there already, not installed again" \
    'grep -q "round: install: ahci0 holds this build already ($machine): not installed again" "$T/round"' ||
    tail -5 "$T/round"
off || no "the stick powers off (the round)"
D2=$T/tm2.img@@1M
gpt check "$T/tm2.img" $(cat "$T/tm2.img.guids") > "$T/check2"
check "the round's disk: a valid GPT" '! grep -q FAIL "$T/check2"' || sed 's/^/      gpt: /' "$T/check2"
check "the round's disk: the round, its switches, the stick's ssh keys kept; roundinstall not; ahciwrite its own" \
    'mt mdir -b -i "$D2" ::/home/user/round | grep -q vncd.byte && mt mdir -i "$D2" ::/home/user/roundauto >/dev/null &&
     mt mdir -i "$D2" ::/etc/drivers/displaytimes >/dev/null && ! mt mdir -i "$D2" ::/etc/drivers/roundinstall >/dev/null &&
     [ "$(mt mtype -i "$D2" ::/etc/drivers/ahciwrite)" = "$SATA2" ] && [ "$(mt mtype -i "$D2" ::/etc/firstuser)" = user ] &&
     [ "$(mt mtype -i "$D2" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub)" = "$(cat "$T/host.pub")" ] &&
     ! mt mtype -i "$D2" ::/etc/secrets/marker-secret >/dev/null'
# the disk alone: the stick's keys let in; hwinfo writes its folder
boot "" "$T/tm2.img" "$SATA2" disk
check "the round's disk alone: started, ssh in with the stick's keys" 'wait_ssh 120'
i=0; while [ $i -lt 40 ] && ! sshin ls "/var/hwinfo/$machine" 2>/dev/null | grep -q log.txt; do sleep 3; i=$((i + 1)); done
check "the round's disk: its hwinfo in its /var/hwinfo/$machine" 'sshin ls "/var/hwinfo/$machine" | grep -q log.txt'
off || no "the round's disk powers off"
boot stick "$T/tm2.img" "$SATA2" stick
wait_ssh 90 || no "the stick, a third time: ssh in"
i=0; while [ $i -lt 40 ] && ! sshin ls /mnt/ahci0/var/hwinfo 2>/dev/null | grep -q .; do sleep 2; i=$((i + 1)); done
round
check "the round: the disk's /var/hwinfo copied into the stick's /var/hwinfo/$machine/fromdisk" \
    'grep -q "round: fromdisk: ahci0.s /var/hwinfo, [0-9]* files, into /var/hwinfo/$machine/fromdisk" "$T/round" &&
     sshin ls "/var/hwinfo/$machine/fromdisk/$machine" | grep -q log.txt' || tail -5 "$T/round"
off || no "the stick powers off (a third time)"

echo "imager install: $passes ok, $fails FAIL"
[ $fails = 0 ]
