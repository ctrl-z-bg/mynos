#!/bin/sh
# A large PC as a real one starts (mynos-cdeq): a stick's image
# (tools/make-usb-pc.sh, FIRSTUSER=user) started by GRUB under UEFI in
# QEMU with KVM, with much memory and many processors, the stick on the
# second of two xHCIs. By hand, in the repository, where there are
# qemu-system-x86_64, socat and OVMF; QEMU takes from the host only the
# memory MyNOS touches.
#   tests/smp/bigpc.sh IMAGE [MEM_MB [PROCESSORS [COMMAND]]]   (49152, 16)
# It says what the kernel found and what COMMAND wrote.
set -eu
img=$1 mem=${2:-49152} n=${3:-16} cmd=${4:-free}
w=$(mktemp -d "${TMPDIR:-tmp}/bigpc-XXXXXX")
trap 'rm -f "$w/stick.img" "$w/mon"' EXIT
cp "$img" "$w/stick.img"
bios=; for f in ${OVMF:-} /usr/share/ovmf/OVMF.fd /usr/share/qemu/OVMF.fd; do [ -n "$bios" ] || [ ! -f "$f" ] || bios=$f; done
qemu-system-x86_64 -machine q35 -accel kvm -cpu host -m "$mem" -smp "$n" -bios "$bios" \
    -device qemu-xhci,id=x0 -device usb-mouse,bus=x0.0 -device qemu-xhci,id=x1 \
    -drive "file=$w/stick.img,format=raw,if=none,id=stick" -device usb-storage,bus=x1.0,drive=stick \
    -device usb-kbd,bus=x1.0 -netdev user,id=e1 -device e1000e,netdev=e1 \
    -display none -serial null -serial "file:$w/log" -monitor "unix:$w/mon,server,nowait" &
q=$!
i=0; while [ $i -lt 60 ] && ! grep -aq 'mynos:/' "$w/log" 2>/dev/null; do sleep 1; i=$((i + 1)); done
sleep 4
tools/type-keys.py "$w/mon" "$cmd; echo bigpc-end\n"
i=0; while [ $i -lt "${WAIT:-60}" ] && ! grep -aq '^bigpc-end' "$w/log"; do sleep 1; i=$((i + 1)); done
echo quit | socat - "UNIX-CONNECT:$w/mon" > /dev/null || true
wait $q || true
tr -d '\r' < "$w/log" | grep -aE '^(Physical Memory|Processors:|Memory map:|usbd: an xHCI|netd: address|smp:|PANIC)|e1000e: link' || true
tr -d '\r' < "$w/log" | sed -n '/; echo bigpc-end$/,/^bigpc-end/p' | tail -n +2
