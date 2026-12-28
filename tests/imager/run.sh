#!/bin/sh
# The MyNOS Imager's check (mynos-36y6.1, doc/guides/imager.md): a card
# made from a test profile, then started under QEMU; the guide's steps 1 to
# 4. Throwaway keys and a fake passphrase made here; nothing of the user's.
#   - a PC (x86-64 by UEFI, the stick on xHCI): the profile's files and
#     secrets on the image, the packages (bytecode, data, native) installed
#     at the first boot from the stick itself, sshd on from the profile and
#     reached with the test key, the profile's host key; a second boot
#     installs nothing again, the card's repository gone;
#   - a Raspberry Pi (QEMU raspi3b; its kernel8.img and mynos.mod as the
#     card has them): the first boot's packages, read on the card after.
# Each part runs if its MyNOS is built (tools/build-x86_64.sh,
# tools/build-aarch64.sh). One QEMU at a time. KVM for the PC.
#
# Usage: tests/imager/run.sh [pc] [raspi]     (both by default)
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
parts=${*:-pc raspi}
mkdir -p "$root/tmp"
T=$(mktemp -d "$root/tmp/imagertest-XXXXXX")
q=
trap '[ -n "$q" ] && kill $q 2>/dev/null; rm -rf "$T"' EXIT
chmod 700 "$T"
fails=0
ok() { echo "ok    imager: $*"; }
no() { echo "FAIL  imager: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
ssh-keygen -q -t ed25519 -N '' -f "$T/user" -C imager-test
ssh-keygen -q -t ed25519 -N '' -f "$T/host" -C imager-host
printf 'not-a-real-passphrase\n' > "$T/pass"
printf 'PROFILE=test\n' > "$T/llm.env"
profile() {   # MACHINE SIZE PACKAGES...
    m=$1 size=$2; shift 2
    cat > "$T/$m.profile" <<P
machine $m
name imagertest
keymap it
wifi-ssid TestNet
wifi-passphrase pass
llm llm.env
ssh-key user.pub
ssh-host-key host
package $*
service on sshd
ntp ntp1.inrim.it
host 10.0.2.2 thehost
size $size
P
}
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }

for part in $parts; do
case $part in
pc)
    [ -f build/x86_64/tree/build/x86_64/kernel.elf ] || { echo "imager: no x86-64 build: the PC left out"; continue; }
    profile pc 512 nettools zork1 qemacs
    # the plan: refusals first
    sed 's/^machine pc/machine pizero2w/; /^wifi-/d' "$T/pc.profile" > "$T/nowifi.profile"
    check "a Zero 2 W without Wi-Fi refused" '! tools/mynos-imager.sh -n "$T/nowifi.profile" tmp/x.img >/dev/null 2>&1'
    { cat "$T/pc.profile"; echo "package nosuchpackage"; } > "$T/bad.profile"
    check "a package not in the index refused" '! tools/mynos-imager.sh -n "$T/bad.profile" tmp/x.img >/dev/null 2>&1'
    img=$T/pc.img
    # an image without the secrets, then one with them
    tools/mynos-imager.sh "$T/pc.profile" "$img" > "$T/made0" 2>&1
    check "an image: made" '[ -f "$img" ]'
    check "an image: no secret on it unless asked" \
        '! mt mtype -i "$img@@1M" ::/etc/secrets/wifi.env >/dev/null && ! mt mtype -i "$img@@1M" ::/etc/secrets/llm.env >/dev/null && grep -q "left out of the image" "$T/made0"'
    rm -f "$img"
    tools/mynos-imager.sh --with-secrets "$T/pc.profile" "$img" > "$T/made" 2>&1 || { cat "$T/made"; no "an image with its secrets: made"; continue; }
    check "the work folder removed (the secrets with it)" '! ls -d tmp/imager-* >/dev/null 2>&1'
    check "the image readable by its owner only" '[ "$(stat -c %a "$img")" = 600 ]'
    I=$img@@1M
    check "the profile's settings on the image" \
        '[ "$(mt mtype -i "$I" ::/etc/ipc/name)" = imagertest ] && [ "$(mt mtype -i "$I" ::/etc/keymap)" = it ] &&
         [ "$(mt mtype -i "$I" ::/etc/services)" = "on sshd" ] && [ "$(mt mtype -i "$I" ::/etc/hosts)" = "10.0.2.2 thehost" ]'
    check "the Wi-Fi's wifi.env, the passphrase from its file" \
        'mt mtype -i "$I" ::/etc/secrets/wifi.env | grep -qx "PASSPHRASE=not-a-real-passphrase"'
    check "the packages on the card, a native one for each processor" \
        'mt mdir -b -i "$I" ::/local/pkg/firstboot/native | grep -q i386 && mt mdir -b -i "$I" ::/local/pkg/firstboot/native | grep -q x86_64 &&
         mt mdir -b -i "$I" ::/local/pkg/firstboot/packages | grep -q zmachine'
    # a stick made before, its partition as the desktop mounts it (a folder
    # here, unpacked from the image): the profile's files and packages
    # onto it, its system kept
    F=$T/stick; mkdir -p "$F"
    mt mcopy -s -i "$I" ::/EFI ::/boot ::/etc ::/home ::/local "$F/" 2>/dev/null
    rm -rf "${F:?}/etc/secrets" "${F:?}/local/pkg/firstboot" "${F:?}/etc/ipc/name"
    { grep -v "^name\|^verbose" "$T/pc.profile"; echo "name foldertest"; echo "verbose yes"; } > "$T/folder.profile"
    tools/mynos-imager.sh "$T/folder.profile" "$F" > "$T/folder" 2>&1 || cat "$T/folder"
    check "a stick's folder brought up to date: its name, GRUB's verbose entry, its packages, its keys" \
        '[ "$(cat "$F/etc/ipc/name")" = foldertest ] && grep -qx "set default=1" "$F/boot/grub/grub.cfg" &&
         grep -qx zork1 "$F/local/pkg/firstboot/install" && [ -f "$F/etc/secrets/ssh/authorized_keys" ] &&
         grep -q "its system as it was" "$T/folder"'
    rm -rf "${F:?}"
    # --release: a release's base image (tools/make-release.sh's NAME-pc.img.xz
    # and .sha256) served here as GitHub's API serves a release; this
    # tree's stick stands for it; a wrong sum refused
    R=$T/rel; mkdir -p "$R/files"
    # (make-usb-pc.sh: a path inside the repository, the container's)
    EXT2= ROUND=0 tools/make-usb-pc.sh "${R#"$root"/}/files/mynos-test-pc.img" > "$T/relmake" 2>&1 && xz -T0 -1 "$R/files/mynos-test-pc.img" ||
        { tail -5 "$T/relmake"; no "--release: the test's release image made"; }
    (cd "$R/files" && sha256sum mynos-test-pc.img.xz > mynos-test-pc.img.xz.sha256)
    port=47$(( $$ % 90 + 10 ))1
    mkdir -p "$R/releases/tags"
    printf '{"tag_name": "vtest", "assets": [{"name": "mynos-test-pc.img.xz", "browser_download_url": "http://127.0.0.1:%s/files/mynos-test-pc.img.xz"}, {"name": "mynos-test-pc.img.xz.sha256", "browser_download_url": "http://127.0.0.1:%s/files/mynos-test-pc.img.xz.sha256"}]}' \
        $port $port > "$R/releases/tags/vtest"
    (cd "$R" && exec python3 -m http.server -b 127.0.0.1 $port >/dev/null 2>&1) & web=$!
    sleep 1
    rimg=$T/rel.img
    rm -rf build/imager-cache/releases/mynos-test-pc.img.xz
    MYNOS_IMAGER_RELEASES=http://127.0.0.1:$port/releases/ tools/mynos-imager.sh --release vtest "$T/folder.profile" "$rimg" > "$T/relout" 2>&1 || cat "$T/relout"
    check "--release: the release's image, checked, with the profile's files" \
        'grep -q "downloading mynos-test-pc.img.xz (release vtest)" "$T/relout" && [ "$(mt mtype -i "$rimg@@1M" ::/etc/ipc/name)" = foldertest ] &&
         mt mtype -i "$rimg@@1M" ::/boot/grub/grub.cfg | grep -qx "set default=1"' ||
        { sed 's/^/      rel: /' "$T/relout"; echo "      rel: name $(mt mtype -i "$rimg@@1M" ::/etc/ipc/name); $(mt mtype -i "$rimg@@1M" ::/boot/grub/grub.cfg | grep -m1 'set default')"; }
    echo 0000 > "$R/files/mynos-test-pc.img.xz.sha256"; rm -f "$rimg" build/imager-cache/releases/mynos-test-pc.img.xz
    check "--release: an image whose SHA-256 is not the release's refused" \
        '! MYNOS_IMAGER_RELEASES=http://127.0.0.1:$port/releases/ tools/mynos-imager.sh --release vtest "$T/folder.profile" "$rimg" >/dev/null 2>&1 && [ ! -f "$rimg" ]'
    kill $web 2>/dev/null; wait $web 2>/dev/null
    rm -rf "${R:?}" "$rimg" build/imager-cache/releases/mynos-test-pc.img.xz
    printf '[127.0.0.1]:5524 %s\n' "$(cat "$T/host.pub")" > "$T/known"
    boot() {
        : > "$T/s1"; : > "$T/s2"
        qemu-system-x86_64 -machine q35 -accel kvm -m 2048 -smp 2 -bios /usr/share/ovmf/OVMF.fd \
          -device qemu-xhci -device usb-storage,drive=stick -drive file="$img",format=raw,if=none,id=stick \
          -netdev user,id=n0,hostfwd=tcp:127.0.0.1:5524-:22 -device virtio-net-pci,netdev=n0 \
          -display none -serial file:"$T/s1" -serial file:"$T/s2" >/dev/null 2>&1 &
        q=$!
    }
    sshin() { timeout 30 ssh -p 5524 -i "$T/user" -o UserKnownHostsFile="$T/known" -o StrictHostKeyChecking=yes \
                -o BatchMode=yes -o LogLevel=ERROR user@127.0.0.1 "$@" 2>/dev/null; }
    boot
    i=0; while [ $i -lt 120 ] && ! grep -aq "pkg: the first boot" "$T/s1" "$T/s2"; do sleep 2; i=$((i + 1)); done
    check "the first boot: the packages installed from the stick" \
        'grep -aq "pkg: the first boot: 3 packages from the card, installed" "$T/s1" "$T/s2"'
    check "the first boot: qemacs native, zmachine as zork1 needs it" \
        'grep -aq "qemacs 6.5.2 installed (native, x86_64)" "$T/s1" "$T/s2" && grep -aq "zmachine 1.1 installed" "$T/s1" "$T/s2"'
    i=0; while [ $i -lt 30 ] && ! sshin true; do sleep 2; i=$((i + 1)); done
    check "ssh: the profile's key let in, the profile's host key" '[ "$(sshin cat /etc/ipc/name)" = imagertest ]'
    check "ssh: pkg list -i has the four" '[ "$(sshin pkg list -i | wc -l)" -ge 4 ]'
    kill $q; wait $q 2>/dev/null; q=
    boot
    i=0; while [ $i -lt 60 ] && ! sshin true; do sleep 2; i=$((i + 1)); done
    check "the second boot: sshd at boot, nothing installed again" \
        'sshin true && ! grep -aq "pkg: the first boot" "$T/s1" "$T/s2"'
    check "the second boot: the card's repository and its index gone" \
        'sshin "ls /usr/local/pkg" | grep -q nettools && ! sshin "ls /usr/local/pkg" | grep -q firstboot && ! sshin "ls /usr/local/pkg/index.json"'
    kill $q; wait $q 2>/dev/null; q=
    rm -f "$img"
    ;;
raspi)
    [ -f build/aarch64/tree/build/aarch64/kernel8.img ] || { echo "imager: no AArch64 build: the Pi left out"; continue; }
    profile pi3plus 2048 zork1
    img=$T/pi.img
    tools/mynos-imager.sh --with-secrets "$T/pi3plus.profile" "$img" > "$T/made" 2>&1 || { cat "$T/made"; no "a Pi's card: made"; continue; }
    I=$img@@1M
    check "a Pi's card: its name, the Wi-Fi's wifi.env" \
        '[ "$(mt mtype -i "$I" ::/etc/ipc/name)" = imagertest ] && mt mtype -i "$I" ::/etc/secrets/wifi.env | grep -q "^SSID=TestNet$"'
    mt mcopy -n -i "$I" ::/kernel8.img "$T/kernel8.img"; mt mcopy -n -i "$I" ::/mynos.mod "$T/mynos.mod"
    : > "$T/sp"; : > "$T/sp0"
    qemu-system-aarch64 -M raspi3b -m 1G -kernel "$T/kernel8.img" \
        -device "loader,file=$T/mynos.mod,addr=0x04000000,force-raw=on" \
        -drive file="$img",format=raw,if=sd -display none -monitor "unix:$T/mon,server,nowait" \
        -serial file:"$T/sp0" -serial file:"$T/sp" >/dev/null 2>&1 &
    q=$!
    i=0; while [ $i -lt 150 ] && ! grep -aq "pkg: the first boot" "$T/sp" "$T/sp0"; do sleep 2; i=$((i + 1)); done
    sleep 5
    printf 'quit\n' | socat - "UNIX-CONNECT:$T/mon" >/dev/null 2>&1; wait $q 2>/dev/null; q=
    check "a Pi's first boot: zork1 and zmachine installed from the card" \
        'grep -aq "pkg: the first boot: 1 package from the card, installed" "$T/sp" "$T/sp0" ||
         for f in $(mt mdir -b -i "$I" ::/var/log/services); do mt mtype -i "$I" "$f"; done |
           grep -aq "pkg: the first boot: 1 package from the card, installed"'
    check "a Pi's card after: the packages there, its repository gone" \
        'mt mdir -b -i "$I" ::/local/pkg | grep -q zmachine && ! mt mdir -b -i "$I" ::/local/pkg | grep -q firstboot'
    rm -f "$img"
    ;;
*) echo "usage: tests/imager/run.sh [pc] [raspi]" >&2; exit 2 ;;
esac
done
[ $fails = 0 ] && echo "imager: all ok" || echo "imager: $fails FAIL"
[ $fails = 0 ]
