#!/bin/sh
# The installer's window (mynos-85gq.1, packages/imager/wizard.ml), driven
# as a person would: QEMU x86-64 q35 under UEFI (OVMF), a stick of
# tools/make-usb-pc.sh's on xHCI (the imager and nettools, sshd, throwaway
# keys), a blank SATA disk of 8 GB on q35's AHCI. The desktop through vncd
# (tools/vncdrive.py, over an ssh tunnel): the window found on the screen
# by its banner, its buttons clicked, its fields typed.
#   1. without /etc/drivers/ahciwrite: the summary says why the disk is not
#      written, and the disk is as it was;
#   2. with it: the steps answered (the name, the user and its password,
#      sshd), the install to its end in the window;
#   3. the host reads the disk: a GPT, the answers in its /etc (the first
#      user's bcrypt hash, no password in clear), the installed marker;
#   4. the disk alone: MyNOS starts from it, its first user is the one
#      typed, who logs in by ssh with the password typed.
# Needs the x86-64 build with its packages (tools/build-x86_64.sh), KVM,
# python3 with Pillow, OpenSSH 8.4 or later (SSH_ASKPASS_REQUIRE). One QEMU
# at a time.
#
# Usage: tests/imager/wizard.sh
#   SHOTS=DIR: each page of the window saved there as a picture (NN-page.png),
#   the welcome window's screen too
set -u
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
pk=build/x86_64/tree/tmp/packages
[ -f build/x86_64/tree/build/x86_64/kernel.elf ] && [ -f "$pk/index.json" ] ||
    { echo "imager wizard: no x86-64 build with its packages (tools/build-x86_64.sh)"; exit 1; }
python3 -c 'import PIL' 2>/dev/null || { echo "imager wizard: python3 has no Pillow"; exit 1; }
mkdir -p "$root/tmp"
T=$(mktemp -d "$root/tmp/imagerwiz-XXXXXX")
q= bg=
trap '[ -n "$bg" ] && kill $bg 2>/dev/null; [ -n "$q" ] && kill $q 2>/dev/null; [ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT
chmod 700 "$T"
fails=0 passes=0
ok() { echo "ok    imager wizard: $*"; passes=$((passes + 1)); }
no() { echo "FAIL  imager wizard: $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else no "$1"; return 1; fi; }
mt() { tools/mtools.sh "$@" </dev/null 2>/dev/null; }
sha() { sha256sum "$1" | cut -d' ' -f1; }
ssh-keygen -q -t ed25519 -N '' -f "$T/user" -C wizard-test
ssh-keygen -q -t ed25519 -N '' -f "$T/host" -C wizard-host
port=$(( 48000 + $$ % 900 )) vport=$(( 49000 + $$ % 900 ))
SATA=MYNOS-WIZ-SATA
NAME=studio USER_=anna PASS=wizard-pass-12

EXT2= ROUND=0 FIRSTUSER=user PKGS="imager nettools" tools/make-usb-pc.sh "${T#"$root"/}/stick.img" 512 > "$T/make" 2>&1 ||
    { tail -5 "$T/make"; echo "imager wizard: the stick not made"; exit 1; }
S=$T/stick.img@@1M
printf 'on sshd\n' > "$T/services"
mt mmd -i "$S" ::/etc/secrets/ssh ::/etc/drivers
mt mcopy -i "$S" "$T/user.pub" ::/etc/secrets/ssh/authorized_keys
mt mcopy -i "$S" "$T/host" ::/etc/secrets/ssh/ssh_host_ed25519_key
mt mcopy -i "$S" "$T/host.pub" ::/etc/secrets/ssh/ssh_host_ed25519_key.pub
mt mcopy -i "$S" "$T/services" ::/etc/services
truncate -s 8G "$T/disk.img"
printf 'old contents\n' | dd of="$T/disk.img" bs=1M seek=100 conv=notrunc status=none

boot() {   # stick|"" (the stick and the disk, or the disk alone)
    devs=
    [ "$1" = stick ] && devs="-device qemu-xhci,id=xhci -drive file=$T/stick.img,format=raw,if=none,id=d1 -device usb-storage,bus=xhci.0,port=1,drive=d1,bootindex=1"
    : > "$T/s1"; : > "$T/s2"
    # shellcheck disable=SC2086
    qemu-system-x86_64 -machine q35 -accel kvm -m 2048 -smp 2 -bios /usr/share/ovmf/OVMF.fd $devs \
      -drive file="$T/disk.img",format=raw,if=none,id=a0 -device ide-hd,drive=a0,bus=ide.0,serial=$SATA,bootindex=2 \
      -netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 -device virtio-net-pci,netdev=n0 \
      -vga std -display none -serial file:"$T/s1" -serial file:"$T/s2" >"$T/qemu.out" 2>&1 &
    q=$!
}
stop() { [ -n "$bg" ] && { kill $bg 2>/dev/null; bg=; }; [ -n "$q" ] && { kill $q; wait $q 2>/dev/null; q=; }; }
known=$T/known
printf '[127.0.0.1]:%s %s\n' $port "$(cat "$T/host.pub")" > "$known"
sshopts="-p $port -i $T/user -o UserKnownHostsFile=$known -o StrictHostKeyChecking=yes -o BatchMode=yes -o LogLevel=ERROR"
# shellcheck disable=SC2086
sshin() { timeout "${SSH_TIMEOUT:-60}" ssh $sshopts user@127.0.0.1 "$@" 2>&1; }
# shellcheck disable=SC2086
sshbg() { ssh $sshopts user@127.0.0.1 "$@" > "$T/bg.$$.$(date +%s%N)" 2>&1 < /dev/null & bg="$bg $!"; }
wait_ssh() { i=0; while [ $i -lt "$1" ] && ! sshin true >/dev/null 2>&1; do sleep 2; i=$((i + 1)); done; sshin true >/dev/null 2>&1; }
vnc() { python3 tools/vncdrive.py $vport "$@"; }

# the window on the screen: the top left of its banner (dark blue, 600
# wide: the welcome window's is 520), in $ox $oy
find_window() {
    vnc shot "$T/shot.png" >/dev/null 2>&1 || return 1
    set -- $(python3 - "$T/shot.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); w, h = im.size; px = im.load()
def blue(x, y):
    r, g, b = px[x, y]; return abs(r - 0x1B) < 6 and abs(g - 0x3A) < 6 and abs(b - 0x57) < 6
for y in range(h):
    x = 0
    while x < w:
        if blue(x, y):
            x0 = x
            while x < w and blue(x, y): x += 1
            if 596 <= x - x0 <= 604 and all(blue(x0, y + k) for k in range(40)):
                print(x0, y); sys.exit(0)
        x += 1
PY
)
    [ $# = 2 ] && ox=$1 oy=$2
}
# how many of the window's pixels below y are of a colour (RGB hex)
count() {   # Y COLOUR
    vnc shot "$T/shot.png" >/dev/null 2>&1
    python3 - "$T/shot.png" "$ox" "$oy" "$1" "$2" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); px = im.load()
ox, oy, y0 = int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]); c = int(sys.argv[5], 16)
want = (c >> 16, (c >> 8) & 255, c & 255)
print(sum(1 for x in range(ox, ox + 600) for y in range(oy + y0, oy + 470)
          if all(abs(a - b) < 8 for a, b in zip(px[x, y], want))))
PY
}
# the window's picture in $SHOTS, if asked: its title bar to its bottom
snap() {   # NAME
    [ -n "${SHOTS:-}" ] || return 0
    mkdir -p "$SHOTS"; vnc shot "$T/snap.png" >/dev/null 2>&1 || return 0
    python3 - "$T/snap.png" "$ox" "$oy" "$SHOTS/$1.png" <<'PY'
import sys
from PIL import Image
ox, oy = int(sys.argv[2]), int(sys.argv[3])
Image.open(sys.argv[1]).crop((ox - 1, oy - 23, ox + 601, oy + 471)).save(sys.argv[4])
PY
}
at() { echo "$((ox + $1)) $((oy + $2))"; }   # a point of the window
next() { vnc click $(at 534 441) sleep "${1:-2}" >/dev/null; }

# ---- 1. without ahciwrite: refused at the summary
before=$(sha "$T/disk.img")
boot stick
check "the stick: ssh in" 'wait_ssh 90' || { cat "$T/qemu.out"; tail -n 40 "$T/s1" "$T/s2"; exit 1; }
sshbg gui; sleep 25
sshbg vncd -a 127.0.0.1; sleep 4
# shellcheck disable=SC2086
ssh -N -L $vport:127.0.0.1:5900 $sshopts user@127.0.0.1 < /dev/null > "$T/tunnel" 2>&1 & bg="$bg $!"; sleep 4
[ -n "${SHOTS:-}" ] && { mkdir -p "$SHOTS"; vnc shot "$SHOTS/00-welcome.png" >/dev/null 2>&1; }
sshbg imager install; sleep 6
check "the window opens" 'find_window' || { vnc shot "$T/fail.png"; exit 1; }
snap 01-start
next 1                                                # Start
vnc key bs key bs key bs key bs key bs type "$NAME" >/dev/null
snap 02-keyboard-name
next                                                  # the network
snap 03-network
next 1                                                # the user
vnc type "$USER_" key tab type "$PASS" key tab type "$PASS" sleep 1 >/dev/null
snap 04-user
next 4                                                # packages and services
vnc click $(at 260 113) sleep 1 >/dev/null            # sshd
snap 05-services-packages
next 8                                                # the disk (one: chosen)
snap 06-disk
next 40                                               # the summary, its plan
snap 07-summary-refused
reds=$(count 300 B03020)
check "the summary without ahciwrite: why it is not written ($reds red pixels), the disk as it was" \
    '[ "$reds" -gt 100 ] && [ "$(sha "$T/disk.img")" = "$before" ]' || cp "$T/shot.png" "$T/refused.png"

# ---- 2. with it: installed
check "ahciwrite written on the stick" 'sshin "echo $SATA > /etc/drivers/ahciwrite" && [ "$(sshin cat /etc/drivers/ahciwrite)" = "$SATA" ]'
vnc click $(at 50 441) sleep 2 >/dev/null              # Back
next 40                                               # the summary again, its plan
vnc click $(at 240 369) sleep 1 >/dev/null            # Erase everything...
snap 08-summary
vnc click $(at 509 441) sleep 5 >/dev/null            # Erase and install
t0=$(date +%s) greens=0 snapped=
while [ $(( $(date +%s) - t0 )) -lt 1200 ]; do
    greens=$(count 300 2E7D32); [ "$greens" -gt 100 ] && break
    [ -z "$snapped" ] && [ $(( $(date +%s) - t0 )) -gt 40 ] && { snap 09-installing; snapped=1; }
    sleep 10
done
snap 10-installed
echo "      (the install: $(( $(date +%s) - t0 )) s)"
check "the window says it is installed ($greens green pixels)" '[ "$greens" -gt 100 ]' || cp "$T/shot.png" "$T/install.png"
sshin shutdown >/dev/null 2>&1; sleep 15; stop

# ---- 3. the host reads the disk
D=$T/disk.img@@1M
check "a GPT on the disk" 'dd if="$T/disk.img" bs=512 skip=1 count=1 status=none | head -c 8 | grep -q "EFI PART"'
check "its /etc: the name, the first user, sshd, the installed marker, ahciwrite" \
    '[ "$(mt mtype -i "$D" ::/etc/ipc/name)" = "$NAME" ] && [ "$(mt mtype -i "$D" ::/etc/firstuser)" = "$USER_" ] &&
     [ "$(mt mtype -i "$D" ::/etc/services)" = "on sshd" ] && [ "$(mt mtype -i "$D" ::/etc/installed)" = ahci0 ] &&
     [ "$(mt mtype -i "$D" ::/etc/drivers/ahciwrite)" = "$SATA" ]'
check "the password: bcrypt's hash in /etc/secrets/users" 'mt mtype -i "$D" ::/etc/secrets/users | grep -q "^$USER_ [$]2b[$]10[$]"'
check "the password: nowhere on the disk in clear" '! head -c 700M "$T/disk.img" | grep -q -a "$PASS"'

# ---- 4. the disk alone, its user in with the password typed
boot ""
printf '#!/bin/sh\necho %s\n' "$PASS" > "$T/askpass"; chmod 700 "$T/askpass"
pw() { SSH_ASKPASS="$T/askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=: timeout 30 setsid ssh -p $port \
         -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PubkeyAuthentication=no -o LogLevel=ERROR \
         "$USER_@127.0.0.1" "$@" < /dev/null 2>&1; }
i=0; while [ $i -lt 60 ] && ! pw true >/dev/null 2>&1; do sleep 3; i=$((i + 1)); done
out=$(pw 'cat /etc/ipc/name; ls /home')
echo "$out" | sed 's/^/      disk: /'
check "the disk alone: $USER_ in by ssh with the password typed, the name $NAME" \
    'echo "$out" | grep -q "^$NAME" && echo "$out" | grep -q "$USER_" && grep -a -q "the first user is $USER_" "$T/s1" "$T/s2"'
stop

echo "imager wizard: $passes ok, $fails FAIL"
[ $fails = 0 ]
