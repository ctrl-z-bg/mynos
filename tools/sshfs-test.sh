#!/bin/sh
# Linux mounts MyNOS's /home/user with sshfs (mynos-rvp5, part 1): a MyNOS in
# QEMU runs nettools' sshd with a throwaway key in /etc/secrets/ssh/authorized_keys,
# the host mounts it (sshfs, SFTP over SSH, through QEMU's port 47230) and
# does what a user does with a folder: list, read, write, append, cut a
# file short, make and remove folders, rename (over a file too), remove,
# copy a megabyte and read it back; then unmounts, mounts again and
# checks it all stayed on MyNOS's disk. Lines "sshfs: ok ..." or
# "sshfs: FAIL ...", then "sshfs: done N failed".
#
# Needs: tools/build-all.sh done (tmp/packages has nettools), sshfs and
# fusermount on the host, /dev/fuse.
# Usage: tools/sshfs-test.sh       (KEEP=1 keeps the temporary files)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
port=${SSHFS_PORT:-47230}
for t in sshfs fusermount ssh-keygen socat; do
    command -v $t >/dev/null || { echo "sshfs: FAIL no $t on the host"; exit 1; }
done
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
[ -n "$nt" ] || { echo "sshfs: FAIL no nettools package: tools/build-all.sh first"; exit 1; }
ocamlrun=$(tools/ocamlrun-path.sh)
# in the tree: the dev container (mtools) sees it
mkdir -p tmp
tmp=$(mktemp -d "$root/tmp/sshfs-test.XXXXXX")
rel=${tmp#"$root"/}
mnt=$tmp/mnt
qemu=
cleanup() {
    fusermount -u "$mnt" 2>/dev/null || true
    [ -n "$qemu" ] && { printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon" >/dev/null 2>&1 || true; wait "$qemu" 2>/dev/null || true; }
    if [ -n "${KEEP:-}" ]; then echo "sshfs: files kept in $tmp"; else rm -rf "$tmp"; fi
}
trap cleanup EXIT
failed=0
ok() { echo "sshfs: ok   $1"; }
fail() { echo "sshfs: FAIL $1"; failed=$((failed + 1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; fi; }

# the disk: the key, nettools, a file to read
ssh-keygen -q -t ed25519 -N '' -C sshfs-test -f "$tmp/key"
cp tests/fat/fat32.img "$tmp/disk.img"
printf 'hello from MyNOS\n' > "$tmp/hello.txt"
mkdir "$tmp/pkg" && tar -xf "$nt" -C "$tmp/pkg" ./nettools.byte
tools/in-container.sh dev sh -c "(mmd -i $rel/disk.img ::/etc/secrets/ssh 2>/dev/null || true) && mcopy -o -i $rel/disk.img $rel/key.pub ::/etc/secrets/ssh/authorized_keys && mcopy -o -i $rel/disk.img $rel/pkg/nettools.byte ::/home/user/nettools.byte && mcopy -o -i $rel/disk.img $rel/hello.txt ::/home/user/hello.txt"

: > "$tmp/log"
NET=1 NETDEV="user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22" DISK=$tmp/disk.img MEM=256 \
    tools/run-qemu.sh "$ocamlrun" services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$tmp/log" -monitor "unix:$tmp/mon,server,nowait" &
qemu=$!
seen() { tr -d '\r' < "$tmp/log" | grep -aqE "$1"; }
upto() { i=0; while [ $i -lt "$1" ] && ! seen "$2"; do sleep 1; i=$((i + 1)); done; }
upto 60 'mynos:/'
tools/type-keys.py "$tmp/mon" '/home/user/nettools.byte sshd &\n'
upto 60 'sshd: listening'
check "sshd listening in MyNOS" "seen 'sshd: listening'"

mount_it() {
    mkdir -p "$mnt"
    sshfs -p "$port" -o "IdentityFile=$tmp/key,StrictHostKeyChecking=no,UserKnownHostsFile=/dev/null,BatchMode=yes,LogLevel=ERROR" \
        user@127.0.0.1:/home/user "$mnt"
}
if ! mount_it; then fail "sshfs mounts /home/user"; echo "sshfs: done $failed failed"; exit 1; fi
ok "sshfs mounts /home/user"
check "ls: hello.txt" "ls '$mnt' | grep -qx hello.txt"
check "read: hello.txt's line" "[ \"\$(cat '$mnt/hello.txt')\" = 'hello from MyNOS' ]"
printf 'one\n' > "$mnt/new.txt"
printf 'two\n' >> "$mnt/new.txt"
check "write, then append" "[ \"\$(cat '$mnt/new.txt')\" = \"\$(printf 'one\ntwo')\" ]"
printf 'a much longer line than the next one\n' > "$mnt/cut.txt"
printf 'short\n' > "$mnt/cut.txt"
check "written over by a shorter text: cut short" "[ \"\$(cat '$mnt/cut.txt')\" = short ]"
truncate -s 3 "$mnt/cut.txt"
check "truncate -s 3" "[ \"\$(stat -c %s '$mnt/cut.txt')\" = 3 ] && [ \"\$(cat '$mnt/cut.txt')\" = sho ]"
mkdir "$mnt/dir" && printf 'inside\n' > "$mnt/dir/in.txt"
check "mkdir, a file in it" "[ \"\$(cat '$mnt/dir/in.txt')\" = inside ] && [ -d '$mnt/dir' ]"
mv "$mnt/new.txt" "$mnt/moved.txt"
check "rename" "[ ! -e '$mnt/new.txt' ] && [ -f '$mnt/moved.txt' ]"
printf 'old\n' > "$mnt/target.txt"
mv "$mnt/moved.txt" "$mnt/target.txt" 2>"$tmp/mv.err" || true
check "rename over a file (an editor's save)" "[ \"\$(cat '$mnt/target.txt')\" = \"\$(printf 'one\ntwo')\" ]"
head -c 1048576 /dev/urandom > "$tmp/big.bin"
cp "$tmp/big.bin" "$mnt/big.bin"
check "a megabyte copied and read back" "cmp -s '$tmp/big.bin' '$mnt/big.bin'"
printf 'gone\n' > "$mnt/rm.txt"; rm "$mnt/rm.txt"
check "rm" "[ ! -e '$mnt/rm.txt' ]"
mkdir "$mnt/empty"; rmdir "$mnt/empty"
check "rmdir" "[ ! -e '$mnt/empty' ]"
check "a folder shows as a folder" "[ -d '$mnt/ssh' ]"

# again, from scratch: what is on MyNOS's disk, not in sshfs's cache
fusermount -u "$mnt"
if mount_it; then
    check "mounted again: target.txt kept" "[ \"\$(cat '$mnt/target.txt')\" = \"\$(printf 'one\ntwo')\" ]"
    check "mounted again: cut.txt 3 bytes" "[ \"\$(stat -c %s '$mnt/cut.txt')\" = 3 ]"
    check "mounted again: big.bin the same" "cmp -s '$tmp/big.bin' '$mnt/big.bin'"
    check "mounted again: dir/in.txt" "[ \"\$(cat '$mnt/dir/in.txt')\" = inside ]"
    fusermount -u "$mnt"
else
    fail "mounted again"
fi
[ -s "$tmp/mv.err" ] && sed 's/^/sshfs: (mv said) /' "$tmp/mv.err"
echo "sshfs: done $failed failed"
[ $failed -eq 0 ]
