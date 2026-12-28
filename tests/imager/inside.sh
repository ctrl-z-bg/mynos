#!/bin/sh
# The MyNOS Imager inside MyNOS (mynos-36y6.2, packages/imager): a PC
# (QEMU x86-64 q35, UEFI) started from a stick of tools/make-usb-pc.sh's
# (on xHCI), a second blank stick of 1 GB beside it. Throwaway keys made
# here; nothing of the user's.
#   1. the first machine, through ssh: imager devices shows both, the boot
#      one marked; the boot device refused; a profile for a Pi refused from
#      self; imager --yes PROFILE DEVICE --from self writes the other, read
#      back the same. Its /etc/secrets, /var/log and home have markers.
#   2. the second stick alone: the profile's name and host key, its
#      packages installed at its first start (from a repository served
#      here), none of the first machine's markers, secrets, logs or homes.
#   3. the first machine again, a third blank stick and a SATA disk (ahcid,
#      read only): the SATA disk refused, quoting its driver; --from release
#      (a release served here as GitHub's API serves one, 10.0.2.2 from
#      inside) writes the stick; a release whose SHA-256 is wrong refused,
#      the stick as it was.
# Needs the x86-64 build with its packages (tools/build-x86_64.sh), KVM.
# One QEMU at a time.
#
# Usage: tests/imager/inside.sh
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
pk=build/x86_64/tree/tmp/packages
[ -f build/x86_64/tree/build/x86_64/kernel.elf ] && [ -f "$pk/index.json" ] ||
    { echo "imager inside: no x86-64 build with its packages (tools/build-x86_64.sh)"; exit 1; }
mkdir -p "$root/tmp"
T=$(mktemp -d "$root/tmp/imagerin-XXXXXX")
q= web=
trap '[ -n "$q" ] && kill $q 2>/dev/null; [ -n "$web" ] && kill $web 2>/dev/null; rm -rf "$T"' EXIT
chmod 700 "$T"
fails=0 passes=0
ok() { echo "ok    imager inside: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  imager inside: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }
ssh-keygen -q -t ed25519 -N '' -f "$T/user" -C imager-test
ssh-keygen -q -t ed25519 -N '' -f "$T/host" -C imager-host
ssh-keygen -q -t ed25519 -N '' -f "$T/host2" -C imager-host2
port=$(( 47000 + $$ % 900 ))
web_port=$((port + 1000))

# the first machine's stick: the imager and nettools on it already
# (PKGS), sshd on, the test's keys; markers of its own
EXT2= ROUND=0 PKGS="imager nettools" tools/make-usb-pc.sh "${T#"$root"/}/stick1.img" 512 > "$T/make1" 2>&1 ||
    { tail -5 "$T/make1"; echo "imager inside: the first stick not made"; exit 1; }
I1=$T/stick1.img@@1M
printf 'on sshd\n' > "$T/services"; printf 'first\n' > "$T/name"
printf 'MARKER-SECRET\n' > "$T/m-secret"; printf 'MARKER-LOG\n' > "$T/m-log"; printf 'MARKER-HOME\n' > "$T/m-home"
printf 'peer1 ssh-ed25519 AAAA\n' > "$T/peers"
mt mmd -i "$I1" ::/etc/secrets/ssh ::/etc/ipc ::/home/user/notes
mt mcopy -i "$I1" "$T/user.pub" ::/etc/secrets/ssh/authorized_keys
mt mcopy -i "$I1" "$T/host" ::/etc/secrets/ssh/ssh_host_ed25519_key
mt mcopy -i "$I1" "$T/host.pub" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub
mt mcopy -i "$I1" "$T/services" ::/etc/services
mt mcopy -i "$I1" "$T/name" ::/etc/ipc/name
mt mcopy -i "$I1" "$T/peers" ::/etc/ipc/peers
mt mcopy -i "$I1" "$T/m-secret" ::/etc/secrets/marker-secret
mt mcopy -i "$I1" "$T/m-log" ::/var/log/marker.log
mt mcopy -i "$I1" "$T/m-home" ::/home/user/notes/marker-home.txt
truncate -s 1G "$T/disk2.img"

# the second machine's profile, and its files, for the first machine's home
cat > "$T/second.profile" <<P
machine pc
name second
keymap it
ssh-key user.pub
ssh-host-key host2
llm llm.env
package zork1
packages-from http://10.0.2.2:$web_port/
service on sshd
host 10.0.2.2 thehost
P
printf 'PROFILE=imagertest\n' > "$T/llm.env"
sed 's/^machine pc/machine pi4/' "$T/second.profile" > "$T/pi.profile"
printf 'machine pc\nname third\nssh-key user.pub\n' > "$T/third.profile"

# a repository served here (this build's packages); later a release
mkdir -p "$T/web/releases/tags" "$T/web/files"
ln -s "$root/$pk"/* "$T/web/" 2>/dev/null
(cd "$T/web" && exec python3 -m http.server -b 127.0.0.1 $web_port >/dev/null 2>&1) & web=$!

boot() {   # STICK... (the first on xHCI's port 1, the boot device); AHCI=FILE
    : > "$T/s1"; : > "$T/s2"
    set -- "$@"
    devs= n=1
    for f in "$@"; do
        devs="$devs -drive file=$f,format=raw,if=none,id=d$n -device usb-storage,bus=xhci.0,port=$n,drive=d$n"
        [ $n = 1 ] && devs="$devs,bootindex=1"
        n=$((n + 1))
    done
    [ -n "${AHCI:-}" ] && devs="$devs -drive file=$AHCI,format=raw,if=none,id=a0 -device ide-hd,drive=a0,bus=ide.0"
    # shellcheck disable=SC2086
    qemu-system-x86_64 -machine q35 -accel kvm -m 2048 -smp 2 -bios /usr/share/ovmf/OVMF.fd \
      -device qemu-xhci,id=xhci $devs \
      -netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 -device virtio-net-pci,netdev=n0 \
      -display none -serial file:"$T/s1" -serial file:"$T/s2" >/dev/null 2>&1 &
    q=$!
}
stop() { [ -n "$q" ] && { kill $q; wait $q 2>/dev/null; q=; }; }
known=$T/known
sshin() { timeout "${SSH_TIMEOUT:-60}" ssh -p $port -i "$T/user" -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
            -o BatchMode=yes -o LogLevel=ERROR user@127.0.0.1 "$@" 2>&1; }
scpin() { scp -q -P $port -i "$T/user" -o UserKnownHostsFile="$known" -o StrictHostKeyChecking=yes \
            -o BatchMode=yes -o LogLevel=ERROR "$@" 2>/dev/null; }
wait_ssh() { i=0; while [ $i -lt "$1" ] && ! sshin true >/dev/null 2>&1; do sleep 2; i=$((i + 1)); done; sshin true >/dev/null 2>&1; }
# the devices' names from imager devices: the boot one, the other (by size)
names() {
    boot_dev=$(awk '/MyNOS started from it/ {print $1}' "$T/devices" | head -1)
    other_dev=$(awk -v s="$1" '!/MyNOS started from it/ && $2 == s {print $1}' "$T/devices" | head -1)
}

# ---- 1. the first machine writes the second stick from itself
printf '[127.0.0.1]:%s %s\n' $port "$(cat "$T/host.pub")" > "$known"
boot "$T/stick1.img" "$T/disk2.img"
check "the first machine: ssh in" 'wait_ssh 90' || { tail -20 "$T/s1" "$T/s2"; exit 1; }
sshin 'ls /etc /etc/secrets /var/log' > "$T/etc-before"
scpin "$T/second.profile" "$T/pi.profile" "$T/third.profile" "$T/user.pub" "$T/host2" "$T/host2.pub" "$T/llm.env" user@127.0.0.1:/home/user/
sshin 'echo MARKER-RUNTIME > /home/user/marker-runtime.txt' >/dev/null
sshin imager devices > "$T/devices"
sed 's/^/      devices: /' "$T/devices"
names 1024
check "imager devices: both sticks, the boot one (512 MB) marked" \
    '[ -n "$boot_dev" ] && [ -n "$other_dev" ] && grep -q "^$boot_dev  *512 MB" "$T/devices" && grep -q "QEMU" "$T/devices"'
sshin imager --yes /home/user/second.profile "$boot_dev" > "$T/refused"
check "the boot device refused" 'grep -q "MyNOS started from it" "$T/refused" && ! grep -q "writing" "$T/refused"' ||
    sed 's/^/      refused: /' "$T/refused"
sshin imager -n /home/user/pi.profile "$other_dev" > "$T/pi"
check "a Pi's profile refused from a PC's MyNOS (self)" 'grep -q "refused (--from release TAG" "$T/pi"' ||
    sed 's/^/      pi: /' "$T/pi"
sshin imager -n /home/user/second.profile "$other_dev" > "$T/plan"
check "the plan: the packages with what they need, nothing written" \
    'grep -q "packages: zork1 (with what they need: zmachine zork1)" "$T/plan" && ! grep -q "writing" "$T/plan"' ||
    sed 's/^/      plan: /' "$T/plan"
SSH_TIMEOUT=900 sshin imager --yes /home/user/second.profile "$other_dev" --from self > "$T/self"; st=$?
sed 's/^/      self: /' "$T/self"
check "--from self: written, read back the same" \
    '[ $st = 0 ] && grep -q "MB written, read back the same" "$T/self" && grep -q ": ready (in [0-9]* s); it can be taken out" "$T/self"'
check "--from self: the clean-up said, the packages put on it" \
    'grep -q "this machine.s own taken off it" "$T/self" && grep -q "packages on it, installed at its first start: zork1" "$T/self"'
sshin 'ls /etc /etc/secrets /var/log' > "$T/etc-after"
stop
I2=$T/disk2.img@@1M
check "the second stick: its name, the profile's secret, its packages' repository" \
    '[ "$(mt mtype -i "$I2" ::/etc/ipc/name)" = second ] && mt mtype -i "$I2" ::/etc/secrets/llm.env | grep -qx PROFILE=imagertest &&
     mt mtype -i "$I2" ::/local/pkg/firstboot/install | grep -qx zork1 && mt mdir -b -i "$I2" ::/local/pkg/firstboot/packages | grep -q zmachine'
check "the second stick: none of the first machine's markers, peers, nor its host key" \
    '! mt mtype -i "$I2" ::/etc/secrets/marker-secret >/dev/null && ! mt mtype -i "$I2" ::/var/log/marker.log >/dev/null &&
     ! mt mtype -i "$I2" ::/home/user/notes/marker-home.txt >/dev/null && ! mt mtype -i "$I2" ::/home/user/marker-runtime.txt >/dev/null &&
     ! mt mtype -i "$I2" ::/etc/ipc/peers >/dev/null && [ "$(mt mtype -i "$I2" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub)" = "$(cat "$T/host2.pub")" ]'
check "the second stick: /var/log and /home/user empty, /etc/firstuser asks for the first user" \
    '[ -z "$(mt mdir -b -i "$I2" ::/var/log)" ] && [ -z "$(mt mdir -b -i "$I2" ::/home/user)" ] &&
     [ "$(mt mtype -i "$I2" ::/etc/firstuser)" = ask ]' ||
    { echo "      var/log: $(mt mdir -b -i "$I2" ::/var/log | tr '\n' ' ')"; echo "      home/user: $(mt mdir -b -i "$I2" ::/home/user | tr '\n' ' ')"; }
check "the second stick: the system as the first's (its kernel, GRUB, the imager installed)" \
    'mt mtype -i "$I2" ::/boot/grub/grub.cfg | grep -q multiboot2 && mt mdir -b -i "$I2" ::/local/pkg | grep -q imager &&
     cmp -s -n 1048576 "$T/stick1.img" "$T/disk2.img"'

# ---- 2. the second stick alone: its first start
printf '[127.0.0.1]:%s %s\n' $port "$(cat "$T/host2.pub")" > "$known"
boot "$T/disk2.img"
i=0; while [ $i -lt 150 ] && ! grep -aq "pkg: the first boot" "$T/s1" "$T/s2"; do sleep 2; i=$((i + 1)); done
check "the second machine's first start: its packages installed from the stick" \
    'grep -aq "pkg: the first boot: 1 package from the card, installed" "$T/s1" "$T/s2"'
check "the second machine: ssh in with the profile's key and host key, its name" \
    'wait_ssh 60 && [ "$(sshin cat /etc/ipc/name)" = second ]'
check "the second machine: zork1 and zmachine installed, the imager there" \
    'sshin pkg list -i > "$T/list2"; grep -q zork1 "$T/list2" && grep -q zmachine "$T/list2" && grep -q imager "$T/list2"' ||
    sed 's/^/      list: /' "$T/list2"
check "the second machine: no marker of the first in its secrets, logs, home" \
    '! sshin "ls /etc/secrets /var/log /home/user /home/user/notes" | grep -q "marker"'
stop

# ---- 3. --from release, a SATA disk refused
xz_img=$T/web/files/mynos-test-pc.img
EXT2= ROUND=0 PKGS= tools/make-usb-pc.sh "${xz_img#"$root"/}" 512 > "$T/relmake" 2>&1 || { tail -5 "$T/relmake"; no "the test's release image made"; }
printf 'vtest\n' > "$T/release.txt"; mt mcopy -i "$xz_img@@1M" "$T/release.txt" ::/RELEASE.TXT
xz -T0 -6 "$xz_img"
(cd "$T/web/files" && sha256sum mynos-test-pc.img.xz > mynos-test-pc.img.xz.sha256)
printf '{"tag_name": "vtest", "assets": [{"name": "mynos-test-pc.img.xz", "browser_download_url": "http://10.0.2.2:%s/files/mynos-test-pc.img.xz"}, {"name": "mynos-test-pc.img.xz.sha256", "browser_download_url": "http://10.0.2.2:%s/files/mynos-test-pc.img.xz.sha256"}]}' \
    $web_port $web_port > "$T/web/releases/tags/vtest"
truncate -s 1G "$T/disk3.img"; truncate -s 64M "$T/sata.img"
printf '[127.0.0.1]:%s %s\n' $port "$(cat "$T/host.pub")" > "$known"
AHCI=$T/sata.img boot "$T/stick1.img" "$T/disk3.img"
wait_ssh 90 || no "the first machine again: ssh in"
sshin imager devices > "$T/devices"
names 1024
sshin imager --yes /home/user/third.profile ahci0 > "$T/sata"
sed 's/^/      sata: /' "$T/sata"
check "a SATA disk whose driver refuses writes: refused, its driver quoted" \
    'grep -q "ahci0: its driver does not take writes: " "$T/sata" && ! grep -q "writing" "$T/sata"'
R="MYNOS_IMAGER_RELEASES=http://10.0.2.2:$web_port/releases/"
SSH_TIMEOUT=900 sshin "$R imager --yes /home/user/third.profile $other_dev --from release vtest" > "$T/rel"; st=$?
sed 's/^/      release: /' "$T/rel"
check "--from release: downloaded, checked, decompressed, read back the same" \
    '[ $st = 0 ] && grep -q "downloading mynos-test-pc.img.xz (release vtest)" "$T/rel" && grep -q "read back the same" "$T/rel"'
# again, the stick mounted meanwhile (the system's fatfs mounts a FAT drive
# it sees): its fatfs stopped first; the release from the cache, checked again
i=0; while [ $i -lt 30 ] && ! sshin imager devices | grep -q "^$other_dev .*mounted at /mnt/$other_dev"; do sleep 2; i=$((i + 1)); done
SSH_TIMEOUT=900 sshin "$R imager --yes /home/user/third.profile $other_dev --from release vtest" > "$T/rel2"; st=$?
check "--from release onto a mounted stick: unmounted first, its cached image checked, written" \
    '[ $st = 0 ] && grep -q "^imager: $other_dev: /mnt/$other_dev unmounted" "$T/rel2" && grep -q "in the cache, its SHA-256 checked" "$T/rel2" &&
     ! grep -q "downloading mynos-test-pc" "$T/rel2" && grep -q "read back the same" "$T/rel2"' || sed 's/^/      release 2: /' "$T/rel2"
echo 0000000000000000000000000000000000000000000000000000000000000000 > "$T/web/files/mynos-test-pc.img.xz.sha256"
SSH_TIMEOUT=300 sshin "$R imager --yes /home/user/second.profile $other_dev --from release vtest" > "$T/bad"; st=$?
check "--from release: a SHA-256 not the release's refused, nothing written" \
    '[ $st != 0 ] && grep -q "its SHA-256 is not the release.s: not used" "$T/bad" && ! grep -q "writing" "$T/bad"' ||
    sed 's/^/      bad sum: /' "$T/bad"
stop
I3=$T/disk3.img@@1M
check "the release's stick: the release's files, the profile's name" \
    '[ "$(mt mtype -i "$I3" ::/RELEASE.TXT)" = vtest ] && [ "$(mt mtype -i "$I3" ::/etc/ipc/name)" = third ]'
# what /etc held before and after on the first machine (for the clean-up's list)
sed 's/^/      first machine: /' "$T/etc-after"
echo "imager inside: $passes ok, $fails FAIL"
[ $fails = 0 ]
