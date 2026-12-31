#!/bin/sh
# Boot MyNOS in QEMU. QEMU loads multiboot kernels directly, so no GRUB image
# is needed: modules are passed with -initrd, in order (module 0, 1, ...).
# The kernel starts every ELF module as a process (a module "path args" gets
# those arguments), maps the module starting with .RAMDISK as the RAM disk,
# and serves module 1 as the OCaml bytecode when there is no RAM disk.
#
# Usage: tools/run-qemu.sh [module...] [-- extra qemu options]
#   tools/run-qemu.sh                       the standard system (run-demo.sh)
#   tools/run-qemu.sh -- -serial stdio      the same, with QEMU options
#   tools/run-qemu.sh services/registry/registry "tests/abi/abi one two"
#
# Environment:
#   KERNEL_ONLY  if set and no module is given, boot the bare kernel
#   ARCH     i386 (default), x86_64 or aarch64 (QEMU, processor, kernel);
#            x86_64 runs in build/x86_64/tree, its build
#            (tools/build-x86_64.sh), aarch64 in build/aarch64/tree
#            (tools/build-aarch64.sh) on QEMU's virt machine: the modules
#            in one archive (tools/mkmodules.py), virtio devices only
#            (disk, network card, keyboard, tablet, GPU), one
#            UART (a caller's two -serial: the second, COM2's, is kept),
#            RAM 128 MB to 1 GB; the host's qemu-system-aarch64, or the
#            dev-aarch64 container's (no window from there)
#   KVM      set: the host's processor runs the guest (-accel kvm); aarch64
#            on an AArch64 host (a Raspberry Pi 4): -cpu host
#   HVF      set: the host's processor through macOS's Hypervisor.framework
#            (-accel hvf, -cpu host); automatic on macOS when QEMU has hvf
#            and the host's processor matches the guest's (arm64/aarch64 or
#            x86_64/x86_64); HVF= emulates the processor
#   GIC      aarch64's virt: 2 or 3, the interrupt controller (GICv2, GICv3);
#            3 if QEMU has it, but under KVM the host's
#   MACHINE  aarch64: virt (the default), raspi3b, QEMU's Raspberry Pi 3,
#            raspi3ap, its Pi 3 A+ (512 MB, the nearest to a Zero 2 W:
#            mynos-b66o.1), or raspi4b, its Pi 4 (the same kernel8.img; 2 GB: its device
#            tree names only the first, so ram=1024+1024 is on the kernel's
#            line; no PCIe in QEMU's model, so no USB, no Ethernet)
#            (btq.7: build/aarch64/kernel8.img, the archive at 64 MB, its
#            1 GB, its four processors; DISK its SD card; no network,
#            keyboard or mouse yet)
#   KERNEL   kernel image (default: mynos-core/kernel/kernel.elf; for
#            x86_64 build/x86_64/kernel.elf)
#   MEM      RAM in MB (default 32)
#   CPU      QEMU's processor (default qemu32 with RDRAND and RDSEED, which
#            seed the kernel's random numbers)
#   DISK     a raw disk image, attached as the first IDE disk
#   NET      if set, an NE2000 card (I/O 0x300) on QEMU's user network:
#            MyNOS gets 10.0.2.15 by DHCP, the host is 10.0.2.2
#   HTTP     with NET, a host port forwarded to MyNOS's port 80 (httpd)
#   UDP      with NET, a UDP port of the host forwarded to the same port of
#            MyNOS, from any address (GavML's network game: UDP=7145)
#   NETDEV   with NET, QEMU's -netdev (id n0) in place of the user network:
#            socket,id=n0,mcast=230.0.0.1:47630 puts several MyNOS on one
#            segment, where a broadcast reaches (remote IPC's; their
#            addresses: /etc/address, or tools/net-peer.py dhcp)
#   MAC      with NET, the card's MAC address (each MyNOS of a segment its own)
#   BLKDEBUG if set, DISK through QEMU's blkdebug: a file that says which of
#            its requests fail, or empty: those the monitor holds (qemu-io)
#   VIRTIO   if set, DISK and NET are virtio devices (virtio-blk-pci,
#            virtio-net-pci: vblkd and netd's virtio driver) instead of
#            an IDE disk and an NE2000 (doc/decisions/virtio.md)
#   KVM      if set, the host's processor runs MyNOS's (KVM: /dev/kvm),
#            far faster than emulating it; run-demo.sh sets it if it can
#   SOUND    a sound card (soundd), heard through this audio backend
#            of QEMU's (pipewire, pa, alsa, coreaudio...), or wav:FILE to
#            record it; run-demo.sh picks one. The card: a virtio one
#            (virtio-sound-pci) on AArch64 and with VIRTIO on the x86-64,
#            else a Sound Blaster 16; SOUNDCARD=sb16, virtio or hda (a PC's Intel HD Audio) chooses
#   MIC      if set, with SOUND: the host's microphone, through the same
#            backend (record; nothing hears it unless a program records),
#            on a virtio card, which it chooses on the x86-64
#   VERBOSE  if set, kernel messages stay on screen after boot (they always
#            go to the second serial port)
#   USB      if set, an xHCI controller (qemu-xhci) with a USB keyboard
#            behind a USB hub (as a Pi 400's) and a USB mouse (usbd); on
#            aarch64's virt instead of the virtio keyboard and tablet
#   POINTER  aarch64: tablet (the default: absolute, no grab in a window)
#            or mouse (relative, as the PC's PS/2 mouse: QEMU's monitor's
#            mouse_move, which the graphical tests use)
#   SHOT     if set, run headless, save a PNG of the screen to $SHOT after
#            $WAIT seconds (default 3), then stop QEMU
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
# x86_64 is built apart, in build/x86_64/tree (tools/build-x86_64.sh), with
# its own programs, RAM disk and disk: from the sources, run there
if [ "${ARCH:-i386}" = x86_64 ] && [ -d "$root/build/x86_64/tree/tools" ]; then
    cd "$root/build/x86_64/tree" && exec tools/run-qemu.sh "$@"
fi
if [ "${ARCH:-i386}" = aarch64 ] && [ -d "$root/build/aarch64/tree/tools" ]; then
    cd "$root/build/aarch64/tree" && exec tools/run-qemu.sh "$@"
fi
# the architecture: i386 (the default) or x86_64, whose kernel
# tools/build-x86_64.sh makes in build/x86_64
case ${ARCH:-i386} in
    x86_64) qemu=qemu-system-x86_64 cpu=qemu64,+rdrand,+rdseed smp=${SMP:-4}   # four processors (mynos-btq.5)
            kernel=${KERNEL:-$root/build/x86_64/kernel.elf} ;;
    aarch64) qemu=qemu-system-aarch64 cpu=cortex-a72 smp=${SMP:-4}  # four processors, as x86-64
            kernel=${KERNEL:-$root/build/aarch64/kernel.elf}
            if case ${MACHINE:-virt} in raspi*) true ;; *) false ;; esac; then   # its own processors
                cpu= smp= kernel=${KERNEL:-$root/build/aarch64/kernel8.img}
            elif [ -n "${KVM:-}" ] && [ "$(uname -m)" = aarch64 ]; then
                cpu=host   # KVM on an AArch64 host (a Raspberry Pi 4: its GICv2, virt's too)
            fi ;;
    *)      qemu=qemu-system-i386 cpu=qemu32,+rdrand,+rdseed smp=      # one processor
            kernel=${KERNEL:-$root/mynos-core/kernel/kernel.elf} ;;
esac

modules=
while [ $# -gt 0 ] && [ "$1" != "--" ]; do
    modules=${modules:+$modules,}$1
    shift
done
[ "${1:-}" = "--" ] && shift

# no modules: the kernel alone runs nothing; boot the standard system
if [ -z "$modules" ] && [ -z "${KERNEL_ONLY:-}" ]; then
    echo "run-qemu.sh: no modules given, booting the standard system" \
         "(tools/run-demo.sh; KERNEL_ONLY=1 for the bare kernel)" >&2
    exec "$root/tools/run-demo.sh" -- "$@"
fi

# the sound card (SOUNDCARD: sb16, virtio or hda): a virtio one on AArch64
# and, with VIRTIO, on the x86-64 (media.md, choice 5); the i386 keeps
# the Sound Blaster 16 of its PC
card=${SOUNDCARD:-}
if [ -z "$card" ]; then
    case ${ARCH:-i386} in
        aarch64) card=virtio ;;
        x86_64) card=sb16; [ -n "${VIRTIO:-}${MIC:-}" ] && card=virtio ;;
        *) card=sb16 ;;
    esac
fi
case $card in
    # (its input, the host's own microphone, only when asked: MIC)
    virtio) snddev="-device virtio-sound-pci,audiodev=snd,streams=$([ -n "${MIC:-}" ] && echo 2 || echo 1)" ;;
    # a PC's Intel HD Audio and a codec with a line out (soundd's hda.c:
    # the Y11's kind, mynos-gx3x.13); with MIC, one with a speaker and a
    # microphone (hda-micro: a laptop's kind, mynos-y4eq), its transfers
    # by the audio backend's calls, not QEMU's timer (use-timer=off): with
    # the timer, every millisecond, an emulated processor (no KVM) was
    # held up, the guest seconds behind, a 3 s recording taking 14
    hda) snddev="-device ich9-intel-hda -device $([ -n "${MIC:-}" ] && echo hda-micro,use-timer=off || echo hda-output),audiodev=snd" ;;
    *) snddev="-device sb16,audiodev=snd"
       [ -z "${MIC:-}" ] || echo "run-qemu.sh: MIC needs a virtio or HD Audio sound card (the x86-64 or AArch64, or SOUNDCARD=virtio, hda): no microphone" >&2 ;;
esac
audio=
case ${SOUND:-} in
    "") ;;
    wav:*) audio="-audiodev wav,id=snd,path=${SOUND#wav:} $snddev" ;;
    *) audio="-audiodev $SOUND,id=snd $snddev" ;;
esac

# AArch64 (QEMU virt, doc/decisions/aarch64.md): virtio devices only (the
# sound card too), no KVM on a PC (on an AArch64 host, KVM=1: its own processor);
# one UART, COM2's part: of a
# caller's two -serial (COM1's, COM2's) the second is kept. A caller's
# PC options go (-machine, -vga: the machine is virt), and the devices
# virt always has here (keyboard, tablet, GPU) are not added twice
if [ "${ARCH:-i386}" = aarch64 ]; then
    VIRTIO=1 rom=,romfile=     # (no network boot ROM: no firmware)
    if [ "$(uname -m)" != aarch64 ] && [ -n "${KVM:-}" ]; then KVM=; fi
    case ${MACHINE:-virt} in raspi*) NET= audio= ;; esac   # (a Pi's network, its sound: not yet)
    # (QEMU's Pis are emulated only: no KVM, on an AArch64 host either;
    # with it lane j failed there, whatever the kernel)
    case ${MACHINE:-virt} in raspi*) KVM=; HVF= ;; esac
    n=0
    for a; do [ "$a" = -serial ] && n=$((n + 1)); done
    drop=$((n >= 2)) skip= prev=
    for a; do
        shift
        if [ -n "$skip" ]; then skip= prev=; continue; fi
        case $prev$a in
            -serial) if [ "$drop" = 1 ]; then drop=0 skip=1; continue; fi ;;
            -machine|-vga) skip=1; continue ;;
            -device) prev=-device; continue ;;
            -devicevirtio-keyboard-pci|-devicevirtio-gpu-pci|-devicevirtio-${POINTER:-tablet}-pci)
                prev=; continue ;;
            -device*) set -- "$@" -device ;;
        esac
        prev=
        set -- "$@" "$a"
    done
fi

# acceleration: KVM (Linux), HVF (macOS), or QEMU's TCG. On macOS, HVF is
# automatic when QEMU has it and the guest's architecture is the host's.
accel=
if [ -n "${KVM:-}" ]; then
    accel=kvm
elif [ -n "${HVF:-}" ]; then
    accel=hvf
elif [ -z "${KVM+set}" ] && [ -z "${HVF+set}" ] && [ "$(uname -s)" = Darwin ]; then
    case "$(uname -m):${ARCH:-i386}" in
        arm64:aarch64|aarch64:aarch64|x86_64:x86_64)
            if command -v "$qemu" >/dev/null 2>&1 &&
               "$qemu" -accel help 2>/dev/null | grep -qx hvf; then
                accel=hvf
            fi ;;
    esac
fi
if [ "$accel" = hvf ] && [ -z "${CPU:-}" ]; then
    case ${ARCH:-i386} in aarch64|x86_64) cpu=host ;; esac
fi

# the disk and the network card: virtio devices, or the PC's IDE and NE2000;
# a Raspberry Pi's disk is its SD card (sdhcid; QEMU wants its size a
# power of 2)
if [ "${ARCH:-i386}" = aarch64 ] && case ${MACHINE:-virt} in raspi*) true ;; *) false ;; esac; then
    disk_if=sd disk_dev=
elif [ -n "${VIRTIO:-}" ]; then
    disk_if=none,id=vd disk_dev="-device virtio-blk-pci,drive=vd"
    net_dev=virtio-net-pci,netdev=n0${rom:-}
else
    disk_if=ide,index=0 disk_dev=
    net_dev=ne2k_isa,netdev=n0,iobase=0x300,irq=9
fi

# how the kernel and its modules are loaded: multiboot (-kernel, -initrd,
# -append), or on AArch64 the kernel's ELF image and one archive of the
# modules that QEMU puts at 64 MB into RAM (tools/mkmodules.py: the
# kernel's command line in it); RAM from 128 MB (the archive's place) to
# 1 GB (the kernel's physical numbering, choice 3)
# shellcheck disable=SC2086
set -- ${cpu:+-cpu "${CPU:-$cpu}"} \
    ${accel:+-accel $accel} ${smp:+-smp $smp} \
    ${DISK:+-drive file=${BLKDEBUG+blkdebug:$BLKDEBUG:}$DISK,format=raw,if=$disk_if} ${DISK:+$disk_dev} \
    ${NET:+-netdev ${NETDEV:-user,id=n0${HTTP:+,hostfwd=tcp:127.0.0.1:$HTTP-:80}${UDP:+,hostfwd=udp::$UDP-:$UDP}}} \
    ${NET:+-device $net_dev${MAC:+,mac=$MAC}} $audio \
    ${USB:+-device qemu-xhci,id=xhci -device usb-hub,bus=xhci.0,port=1} \
    ${USB:+-device usb-kbd,bus=xhci.0,port=1.1 -device usb-mouse,bus=xhci.0,port=2} "$@"
mem=${MEM:-32} archive=
if [ "${ARCH:-i386}" = aarch64 ]; then
    [ "$mem" -lt 128 ] && mem=128
    [ "$mem" -gt 1024 ] && mem=1024
    mkdir -p "$root/tmp"
    archive=$(mktemp "$root/tmp/modules-XXXXXX")
    old_ifs=$IFS; IFS=,
    # shellcheck disable=SC2086
    # the kernel's command line: verbose; on raspi4b ram=1024+1024 (MB),
    # its second GB, which QEMU's device tree does not name (btq.13)
    kcmd=${VERBOSE:+verbose}
    [ "${MACHINE:-virt}" = raspi4b ] && kcmd="${kcmd:+$kcmd }ram=1024+1024"
    # (IFS is "," here, for $modules: "-c LINE" must be two words of its own)
    if [ -n "$kcmd" ]; then
        python3 "$root/tools/mkmodules.py" -c "$kcmd" "$archive" $modules
    else
        python3 "$root/tools/mkmodules.py" "$archive" $modules
    fi
    IFS=$old_ifs
    # (virt's own network card, without NET, would want a boot ROM)
    nonic=; [ -z "${NET:-}" ] && nonic="-nic none"
    if case ${MACHINE:-virt} in raspi*) true ;; *) false ;; esac; then
        # (its RAM at 0: the archive at 64 MB, where kernel8.img looks)
        case $MACHINE in raspi4b) pimem=2G ;; raspi3ap) pimem=512M ;; *) pimem=1G ;; esac
        set -- -M "$MACHINE" -kernel "$kernel" -m $pimem \
            -device "loader,file=$archive,addr=0x04000000,force-raw=on" "$@"
    else
    # shellcheck disable=SC2086
    input="-device virtio-keyboard-pci -device virtio-${POINTER:-tablet}-pci"
    [ -n "${USB:-}" ] && input=
    # GICv3 where QEMU provides it (HVF on Apple Silicon needs it, and TCG
    # runs it too); the kernel detects GICv2 or GICv3 from the device tree.
    # KVM uses its host's GIC (a Pi 4's is a GICv2).
    virt_machine=virt
    if [ -n "${GIC:-}" ]; then
        virt_machine=virt,gic-version=$GIC
    elif [ "$accel" != kvm ] && command -v "$qemu" >/dev/null 2>&1 &&
       "$qemu" -M virt,help 2>/dev/null | grep -q 'gic-version'; then
        virt_machine=virt,gic-version=3
    fi
    # shellcheck disable=SC2086
    set -- -M "$virt_machine" -kernel "$kernel" -m "$mem" $nonic \
        -device "loader,file=$archive,addr=0x44000000,force-raw=on" \
        $input -device virtio-gpu-pci "$@"
    fi
else
    set -- -kernel "$kernel" ${modules:+-initrd "$modules"} -m "$mem" \
        ${VERBOSE:+-append verbose} "$@"
fi

# QEMU: the host's, or (qemu-system-aarch64, which a PC may not have; any,
# on a machine without QEMU) a container's, dev-aarch64's or the test
# one's, with this tree, /tmp and the disk's folder at their own paths, the
# host's network (HTTP's forwarding), KVM when KVM is set (then podman's
# runtime must pass the user's groups on: crun's keep-groups), no window
run=$qemu
if ! command -v "$qemu" >/dev/null 2>&1; then
    image=mynos-dev-aarch64; [ "${ARCH:-i386}" = aarch64 ] || image=mynos-test
    tty=; [ -t 0 ] && tty=-it
    disk_dir=; [ -n "${DISK:-}" ] && disk_dir=$(cd "$(dirname "$DISK")" && pwd)
    case $disk_dir in "$root"|"$root"/*|/tmp|/tmp/*) disk_dir= ;; esac
    kvm=
    if [ -n "${KVM:-}" ] && [ -e /dev/kvm ]; then
        kvm="--device /dev/kvm"
        [ "$(podman info --format '{{.Host.OCIRuntime.Name}}' 2>/dev/null)" = crun ] && kvm="$kvm --group-add keep-groups"
    fi
    run="podman run --rm $tty $kvm --platform linux/amd64 --network host -v $root:$root:Z -v /tmp:/tmp ${disk_dir:+-v $disk_dir:$disk_dir} -w $root $image $qemu"
    case " $* " in *" -display "*|*" -nographic "*) ;; *) [ -n "${SHOT:-}" ] || set -- "$@" -display none ;; esac
fi

if [ -z "${SHOT:-}" ]; then
    if [ -z "$archive" ]; then exec $run "$@"; fi
    trap 'rm -f "$archive"' EXIT
    trap 'exit 143' TERM INT
    status=0
    $run "$@" || status=$?
    exit $status
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp" ${archive:+"$archive"}' EXIT
$run "$@" -display none \
    -monitor "unix:$tmp/mon,server,nowait" &
pid=$!
sleep "${WAIT:-3}"
printf 'screendump %s/screen.ppm\nquit\n' "$tmp" | socat - "UNIX-CONNECT:$tmp/mon" >/dev/null
wait "$pid" || true
convert "$tmp/screen.ppm" "$SHOT"
echo "screenshot: $SHOT"
