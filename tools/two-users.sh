#!/bin/sh
# A MyNOS with two users, to try (mynos-t6ra; doc/decisions/users.md, "To try
# it"): in a QEMU window, on a disk of its own, tmp/two-users.img, made the
# first time (NEW=1: made again). Its accounts are for this disk only:
#   cesare  password cesare-demo   the first user, an administrator
#   ale     password ale-demo      no administrator
# ssh is on this machine's port 2222 (SSHPORT), for this machine only.
#
# Usage: [NEW=1] [SSHPORT=2222] [ARCH=x86_64] tools/two-users.sh [QEMU args]
#   Build first: tools/build-all.sh (ARCH=x86_64: tools/build-x86_64.sh)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
if [ "${ARCH:-i386}" = x86_64 ] && [ -d "$root/build/x86_64/tree/tools" ]; then
    cd "$root/build/x86_64/tree" && exec tools/two-users.sh "$@"
fi
cd "$root"
port=${SSHPORT:-2222} img=tmp/two-users.img
pkg=$(ls tmp/packages/packages/nettools-*.tar 2>/dev/null | tail -1)
[ -n "$pkg" ] && [ -f system/ramdisk.dsk ] || { echo "two-users.sh: not built: tools/build-all.sh first" >&2; exit 1; }
if [ -n "${NEW:-}" ] || [ ! -f "$img" ]; then
    w=$(mktemp -d "$root/tmp/two-users.XXXXXX"); trap 'rm -rf "$w"' EXIT
    d=$w/disk
    mkdir -p "$d/etc/secrets" "$d/home/cesare" "$d/home/ale" "$d/home/shared" "$d/var/log" "$d/local/bin" "$d/local/pkg/services" "$d/local/pkg/nettools"
    tar xf "$pkg" -C "$d/local/pkg/nettools" ./nettools.byte
    printf 'manual -n sshd /usr/local/pkg/nettools/nettools.byte sshd\n' > "$d/local/pkg/services/nettools.rc"
    echo 'on sshd' > "$d/etc/services"
    cp "$d/local/pkg/nettools/nettools.byte" "$d/local/bin/nettools.byte"
    for c in ssh scp ssh-keygen; do printf '#!/usr/local/bin/nettools.byte\n' > "$d/local/bin/$c"; done
    printf 'cesare 1000 /home/cesare admin,shared\nale 1001 /home/ale shared\nnext 1002\n' > "$d/etc/users"
    cat > "$d/etc/secrets/users" <<'HASHES'
cesare $2b$10$TndZ3xxqRUPjLN6CxC78t.pyNbb2t3m3684ZKrWQyizZ9GUyYjRJy
ale $2b$10$E7xDs96WRU4XmNb1QY0aj.blfl74Xz2F8tATruV4WiGzDjSk.mq9.
HASHES
    echo "a file of cesare's" > "$d/home/cesare/cesare.txt"
    echo "a file of ale's" > "$d/home/ale/ale.txt"
    rel=${w#"$root"/}
    tools/in-container.sh dev sh -euc "rm -f $rel/img; mkfs.fat -C -F 16 -n TWOUSERS $rel/img 131072 >/dev/null; cd $rel/disk; mcopy -s -i ../img etc home var local ::"
    mv "$w/img" "$img"
    echo "two-users.sh: $img made"
fi
cat <<TEXT
MyNOS with two users. The window is cesare's, already in. From a terminal here:
  ssh -p $port cesare@127.0.0.1     password cesare-demo   (an administrator)
  ssh -p $port ale@127.0.0.1        password ale-demo
(a new disk has a new host key: ssh-keygen -R '[127.0.0.1]:$port' if ssh complains)
TEXT
NET=1 NETDEV="user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22" DISK=$img MEM=${MEM:-1024} \
    exec tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk -- "$@"
