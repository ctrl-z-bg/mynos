#!/bin/sh
# Boot MyNOX (systems/mynox, tools/build-mynox.sh) in QEMU: its RAM
# disk on MyNOS's kernel, BusyBox's ash at the console.
#
# Usage: tools/run-mynox.sh [-- QEMU options]
# Environment:
#   ARCH     x86_64 (the default), i386 or aarch64 (emulated here)
#   DISK     the FAT disk (default the tree's systems/mynox/disk.img,
#            made the first time as MyNOS's is; system/disk.img would be
#            MyNOS's own, not while MyNOS runs)
#   SERIAL   set: this terminal is the console, no window
#   KVM      set or not: as run-demo.sh, on where /dev/kvm can be used
#   MEM      RAM in MB (512)
#   SSHPORT  the host's port forwarded to MyNOX's sshd (2222: ssh -p 2222
#            user@localhost, once /etc/secrets/ssh has a user; empty: none)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
arch=${ARCH:-x86_64}
case $arch in i386) tree=$root ;; *) tree=$root/build/$arch/tree ;; esac
[ -f "$tree/systems/mynox/ramdisk.dsk" ] || { echo "run-mynox.sh: tools/build-mynox.sh $arch first" >&2; exit 1; }
cd "$tree"
disk=${DISK:-systems/mynox/disk.img}
if [ ! -f "$disk" ]; then
    case $disk in /*) d=$disk ;; *) d=../$disk ;; esac
    tools/in-container.sh dev make -s -C system DISK="$d" "$d"
fi
if [ "$arch" != aarch64 ] && [ -z "${KVM+set}" ] && [ -r /dev/kvm ] && [ -w /dev/kvm ]; then export KVM=1; fi
[ "${1:-}" = "--" ] && shift
if [ -n "${SERIAL:-}" ]; then
    set -- -display none -chardev stdio,id=term,signal=off,mux=on -serial null \
        -serial chardev:term -mon chardev=term,mode=readline "$@"
    echo "run-mynox.sh: this terminal is MyNOX's console (Ctrl-A X stops QEMU)" >&2
fi
ssh=${SSHPORT-2222}
[ -n "$ssh" ] && export NETDEV=user,id=n0,hostfwd=tcp:127.0.0.1:$ssh-:22
ARCH=$arch DISK="$disk" VIRTIO=1 NET=1 MEM=${MEM:-512} exec tools/run-qemu.sh \
    "$(ARCH=$arch tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd \
    systems/mynox/ramdisk.dsk -- "$@"
