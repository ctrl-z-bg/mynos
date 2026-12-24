#!/bin/sh
# What a configure script costs (mynos-7wqy.3): GNU hello 2.12.1's
# configure (25,000 lines of autoconf and gnulib, some 270 checks), with a
# compiler that compiles nothing (tests/configure/cc: configure's own
# processes and files, no compiler's), timed RUNS times on MyNOX and on
# Linux. Each in QEMU with KVM, four processors (qemu64), 512 MB, the same
# BusyBox (ports/busybox/build.sh x86_64, and linux), in /tmp (tmpfs on
# both), with the same command line and environment.
#
# Usage: tools/configure-time.sh mynox|linux
#   mynox: tools/build-x86_64.sh (and BusyBox: MyNOX's image) first; the
#          commands go in through SSH (host port 47624)
#   linux: Debian's cloud kernel (fetched by apt in a debian container) and
#          an initramfs of BusyBox's
# Environment: KERNEL MyNOX's kernel (else the tree's); TASKSET the host's
#   processors for QEMU (e.g. 0-3); RUNS (3)
# Output: lines "cfg: run N: real ... exit S", then "cfg: checks N".
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
what=${1:?usage: tools/configure-time.sh mynox|linux}
tree=build/x86_64/tree
W=$tree/tmp/configure-time            # (in the tree: QEMU's container sees it)
mkdir -p $W
runs=${RUNS:-3}
v=2.12.1
[ -f build/hello-$v.tar.gz ] || {
    curl -fsSL -o build/hello-$v.tar.gz.part https://ftp.gnu.org/gnu/hello/hello-$v.tar.gz
    mv build/hello-$v.tar.gz.part build/hello-$v.tar.gz; }
echo "8d99142afd92576f30b0cd7cb42a8dc6809998bc5d607d88761f512e26c7db20  build/hello-$v.tar.gz" | sha256sum -c --quiet
cp build/hello-$v.tar.gz $W/

# the work, the same on both: in /tmp, the environment emptied
work="cd /tmp && rm -rf hello-$v && tar xzf /home/user/hello-$v.tar.gz && cd hello-$v &&
for i in \$(seq $runs); do
  rm -f config.status config.log config.cache
  /usr/bin/env -i PATH=/usr/bin:/usr/sbin:/bin:/sbin HOME=/tmp /usr/bin/time -p sh ./configure \
    --build=x86_64-pc-linux-musl --host=x86_64-pc-linux-gnu --disable-dependency-tracking \
    CC=/home/user/cc LD=/home/user/ld > /tmp/cfg.out 2> /tmp/cfg.time; s=\$?
  echo \"cfg: run \$i: \$(grep '^real' /tmp/cfg.time) s, exit \$s\"
done
echo \"cfg: checks \$(grep -c '^checking' /tmp/cfg.out)\"
[ \$s = 0 ] || tail -5 /tmp/cfg.out /tmp/cfg.time | sed 's/^/cfg: out: /'
sh /home/user/micro.sh"

pin=; [ -n "${TASKSET:-}" ] && pin="taskset -c $TASKSET"
log=$W/$what.log; : > $log

case $what in
mynox)
    [ -f $tree/systems/mynox/ramdisk.dsk ] || { echo "configure-time.sh: MyNOX's image first (tools/build-mynox.sh)" >&2; exit 1; }
    d=$W/mynox.img
    cp $tree/tests/fat/fat16.img $d
    cp tests/configure/cc tests/configure/micro.sh $W/
    printf 'user configure\n' > $W/passwd
    tools/in-container.sh dev sh -c "cd $tree && mmd -i tmp/configure-time/mynox.img ::/etc/secrets ::/etc/secrets/ssh 2>/dev/null;
        mcopy -o -i tmp/configure-time/mynox.img tmp/configure-time/passwd ::/etc/secrets/ssh/passwd &&
        mcopy -o -i tmp/configure-time/mynox.img tmp/configure-time/hello-$v.tar.gz tmp/configure-time/cc tmp/configure-time/micro.sh ::/home/user/ &&
        mcopy -o -i tmp/configure-time/mynox.img tmp/configure-time/cc ::/home/user/ld"
    (cd $tree && ARCH=x86_64 KVM=1 SMP=4 MEM=512 VIRTIO=1 NET=1 DISK=tmp/configure-time/mynox.img \
        NETDEV=user,id=n0,hostfwd=tcp:127.0.0.1:47624-:22 $pin tools/run-qemu.sh \
        "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd \
        systems/mynox/ramdisk.dsk -- -display none -serial null -serial file:tmp/configure-time/mynox.serial \
        -monitor unix:$root/$W/mon,server,nowait) > $W/mynox.qemu 2>&1 &
    qemu=$!
    printf '#!/bin/sh\necho configure\n' > $W/askpass; chmod +x $W/askpass
    i=0
    until SSH_ASKPASS=$root/$W/askpass SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w \
            ssh -p 47624 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                -o PubkeyAuthentication=no -o ConnectTimeout=10 -o LogLevel=ERROR user@127.0.0.1 "$work" \
            < /dev/null >> $log 2>&1; do
        i=$((i + 1)); [ $i -lt 30 ] || { echo "configure-time.sh: no SSH into MyNOX" >&2; break; }
        sleep 2
    done
    printf 'quit\n' | socat - UNIX-CONNECT:$W/mon > /dev/null 2>&1 || kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true ;;
linux)
    [ -x build/busybox-linux/busybox ] || ports/busybox/build.sh linux
    k=$(ls $W/vmlinuz-* 2>/dev/null | head -1)
    if [ -z "$k" ]; then
        # (Debian's cloud kernel, apt's signatures checked: virtio, the
        # serial port and tmpfs built in)
        podman run --rm -v "$root/$W:/out:Z" docker.io/library/debian:trixie sh -euc '
            apt-get update -qq > /dev/null
            p=$(apt-cache depends linux-image-cloud-amd64 | sed -n "s/.*Depends: \(linux-image-[0-9].*\)/\1/p" | head -1)
            cd /tmp && apt-get download -qq $p > /dev/null && dpkg-deb -x *.deb x && cp x/boot/vmlinuz-* /out/'
        k=$(ls $W/vmlinuz-* | head -1)
    fi
    r=$W/initramfs; rm -rf $r; mkdir -p $r/home/user $r/proc $r/sys $r/dev $r/tmp $r/bin
    cp build/busybox-linux/busybox $r/bin/busybox
    for a in $(grep -v '^/linuxrc$' build/busybox-linux/busybox.links); do
        mkdir -p "$r$(dirname "$a")"; ln -sf /bin/busybox "$r$a"
    done
    cp build/hello-$v.tar.gz tests/configure/cc tests/configure/micro.sh $r/home/user/; cp tests/configure/cc $r/home/user/ld
    { printf '#!/bin/sh\nmount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev; mount -t tmpfs tmp /tmp\n'
      printf 'exec > /dev/ttyS1 2>&1\n%s\npoweroff -f\n' "$work"; } > $r/init
    chmod +x $r/init
    (cd $r && find . | $root/build/busybox-linux/busybox cpio -o -H newc 2>/dev/null | gzip -1) > $W/initramfs.gz
    (cd $tree && ARCH=x86_64 KVM=1 SMP=4 MEM=512 KERNEL=$root/$k $pin tools/run-qemu.sh $root/$W/initramfs.gz \
        -- -display none -no-reboot -serial null -serial file:$root/$log -append "console=ttyS1 quiet") \
        > $W/linux.qemu 2>&1 ;;
esac
grep '^cfg: ' $log || { echo "configure-time.sh: no result; $log:" >&2; tail -20 $log >&2; exit 1; }
