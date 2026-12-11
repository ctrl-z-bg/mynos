#!/bin/sh
# Try DOSBox (ports/dosbox) in MyNOS: a clean disk of its own (never
# system/disk.img) with build/dosbox-ARCH/stage's program as
# /home/user/dosbox/dosbox, its configuration (ports/dosbox/files) where it
# looks, /home/user/.dosbox/dosbox-0.74-3.conf, a C: drive in /home/user/dos (DOSDIR: a folder of the
# host's DOS programs copied there; two tests of ours otherwise), MyNOS in
# a QEMU window. In MyNOS, start the graphical session (gui), open a
# Terminal, and type:
#   /home/user/dosbox/dosbox          (or /home/user/dosbox/dosbox GAME.EXE)
# Usage: ports/dosbox/try.sh [ARCH]   (x86_64, the default; aarch64;
# i386); KVM=1 by default; MEM in MB (1024, the i386 512); SOUND as
# run-demo.sh's.
# GDB=1: QEMU under gdb, for a freeze (see below).
set -eu
cd "$(dirname "$0")/../.."
arch=${1:-x86_64}
w=build/dosbox-$arch/vm
s=build/dosbox-$arch/stage
[ -x $s/dosbox.elf ] || { echo "try.sh: build it first (ports/dosbox/build.sh $arch)" >&2; exit 1; }
case $arch in
    x86_64|aarch64) tree=build/$arch/tree ;;
    *) tree=. ;;
esac
rm -rf $w; mkdir -p $w/dos
if [ -n "${DOSDIR:-}" ]; then
    cp -r "$DOSDIR"/. $w/dos/
else
    # HELLO.COM: a line through DOS (int 21h, 09h); MODE13.COM: 320x200 in
    # 256 colours (int 10h), stripes, a key (int 16h), text mode again;
    printf '\264\011\272\010\001\315\041\303Hello from DOS on MyNOS\r\n$' > $w/dos/HELLO.COM
    printf '\270\023\000\315\020\270\000\240\216\300\061\377\271\000\372\211\370\252\342\373\264\000\315\026\270\003\000\315\020\303' > $w/dos/MODE13.COM
    # BEEP.COM: 440 Hz on the PC speaker for a second (the BIOS's ticks)
    printf '\260\266\346\103\270\230\012\346\102\210\340\346\102\344\141\014\003\346\141\270\100\000\216\300\046\213\036\154\000\203\303\022\046\071\036\154\000\162\371\344\141\044\374\346\141\303' > $w/dos/BEEP.COM
fi
tools/in-container.sh dev sh -c "make -s -C system DISK=../$w/disk.img ../$w/disk.img && mmd -i $w/disk.img ::/home/user/dosbox ::/home/user/.dosbox && mcopy -i $w/disk.img $s/dosbox.elf ::/home/user/dosbox/dosbox && mcopy -i $w/disk.img ports/dosbox/files/dosbox.conf ::/home/user/.dosbox/dosbox-0.74-3.conf && mmd -i $w/disk.img ::/home/user/dos && mcopy -s -i $w/disk.img $w/dos/* ::/home/user/dos/"
# sound, as run-demo.sh chooses it: the host's audio, by a backend this
# QEMU has (SOUND= for none)
if [ -z "${SOUND+set}" ]; then
    backends=$(qemu-system-x86_64 -audiodev help 2>/dev/null)
    has() { printf '%s\n' "$backends" | grep -qx "$1"; }
    run=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
    if [ -S "$run/pipewire-0" ] && has pipewire; then SOUND=pipewire
    elif [ -S "$run/pulse/native" ] && has pa; then SOUND=pa
    elif [ -d /dev/snd ] && has alsa; then SOUND=alsa
    else SOUND=
    fi
fi
export SOUND
cd $tree
# MyNOS's console in vm/serial.log; QEMU's monitor on vm/mon (a frozen
# machine can be asked where it is: socat - UNIX-CONNECT:vm/mon)
vm=$OLDPWD/$w
# GDB=1: QEMU under gdb (ptrace_scope 1 forbids attaching later); if the
# machine freezes, `pkill -INT -f qemu-system` writes every QEMU thread's
# stack to vm/qemu-bt.log
if [ -n "${GDB:-}" ]; then
    q=qemu-system-$arch; [ $arch = i386 ] && q=qemu-system-i386
    mkdir -p $vm/bin
    cat > $vm/bin/$q <<EOF
#!/bin/sh
exec gdb -q -batch -ex 'handle SIGUSR1 nostop noprint pass' -ex 'handle SIGUSR2 nostop noprint pass' \\
  -ex 'handle SIGPIPE nostop noprint pass' -ex run -ex 'thread apply all bt 30' -ex kill \\
  --args $(command -v $q) "\$@" > $vm/qemu-bt.log 2>&1
EOF
    chmod +x $vm/bin/$q
    PATH=$vm/bin:$PATH
fi
# The window: SDL's, with sound. Under QEMU's GTK window (10.2) the
# Sound Blaster's DMA, while it runs, keeps QEMU's main thread at 100%
# and the window is no longer redrawn: MyNOS seems frozen, its clock
# still (it runs: the monitor's screendump shows it). soundd pauses the
# card after 20 s of silence, but DOSBox's SDL plays all the time, its
# silence too (mynos-qih6.7). As run-demo.sh: QEMU_DISPLAY=gtk to choose.
disp=${QEMU_DISPLAY-}
if [ -z "$disp" ] && [ -n "$SOUND" ] &&
   qemu-system-$arch -display help 2>/dev/null | grep -qx sdl; then disp=sdl; fi
mem=1024; [ $arch = i386 ] && mem=512       # (the i386's: as tried)
ARCH=$arch KVM=${KVM-1} NET=1 DISK=$vm/disk.img MEM=${MEM:-$mem} tools/run-qemu.sh \
    "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk -- ${disp:+-display $disp} -serial null -serial "file:$vm/serial.log" \
    -monitor "unix:$vm/mon,server,nowait"
