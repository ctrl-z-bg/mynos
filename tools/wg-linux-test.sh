#!/bin/sh
# WireGuard (mynos-o6qh) against Linux's own: wireguard-go and wg in a
# rootless container (tools/containers/wg: build it first), MyNOS in QEMU.
# The container is 10.77.0.1, with a web server on port 8080; MyNOS is
# 10.77.0.2 and reaches it at 10.0.2.2:47120 (the host's port, forwarded
# to the container's 51820). Checks: MyNOS's handshake (it initiates),
# ping and a 3 MB file both ways (its SHA-256 compared afterwards), MyNOS's
# web server from Linux, then Linux as the initiator. Not in the suite
# (tools/run-tests.sh's sec_wg uses tools/wg-peer.py): it needs podman,
# /dev/net/tun and the image.
#
# Usage: tools/wg-linux-test.sh      (after tools/build-all.sh)
#   ARCH=x86_64|aarch64 as run-qemu.sh's
set -eu
cd "$(dirname "$0")/.."
w=tmp/wg-linux
ct=mynos-wg-linux-test
rm -rf "$w"; mkdir -p "$w"
podman image exists mynos-wg || { echo "wg-linux: no image: tools/containers/build-image.sh wg" >&2; exit 1; }
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
[ -n "$nt" ] || { echo "wg-linux: no nettools package: tools/build-all.sh" >&2; exit 1; }
set -- $(python3 tools/wg-peer.py genkey) $(python3 tools/wg-peer.py genkey)
mynos_priv=$1 mynos_pub=$2 linux_priv=$3 linux_pub=$4
(umask 077; echo "$linux_priv" > "$w/linux.key")
printf '[Interface]\nPrivateKey = %s\nAddress = 10.77.0.2/24\n\n[Peer]\nPublicKey = %s\nEndpoint = 10.0.2.2:47120\nAllowedIPs = 10.77.0.0/24\nPersistentKeepalive = 25\n' \
    "$mynos_priv" "$linux_pub" > "$w/wg0.conf"

cleanup() {
    [ -S "$w/mon" ] && printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
    podman rm -f "$ct" >/dev/null 2>&1 || true
}
trap cleanup EXIT

podman rm -f "$ct" >/dev/null 2>&1 || true
podman run -d --name "$ct" --device /dev/net/tun --cap-add NET_ADMIN \
    -p 47120:51820/udp -v "$PWD/$w:/w:Z" mynos-wg sh -c "
      umask 077; wireguard-go wg0 &&
      wgt set wg0 private-key /w/linux.key listen-port 51820 peer $mynos_pub allowed-ips 10.77.0.2/32 &&
      ip addr add 10.77.0.1/24 dev wg0 && ip link set wg0 up &&
      cd /tmp && echo 'hello over WireGuard' > index.html &&
      head -c 3000000 /dev/urandom > big.bin && sha256sum big.bin > big.sum &&
      exec python3 -m http.server --bind 10.77.0.1 8080" >/dev/null
sleep 2

cp tests/fat/fat16.img "$w/disk.img"
tar -xf "$nt" -C "$w" ./nettools.byte
tools/in-container.sh dev sh -c "mcopy -i $w/disk.img $w/nettools.byte ::/home/user/nettools.byte && mcopy -i $w/disk.img $w/wg0.conf ::/etc/wg0.conf"
NET=1 DISK=$w/disk.img MEM=256 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/log" \
       -monitor "unix:$w/mon,server,nowait" > "$w/qemu.out" 2>&1 &
type_() { tools/type-keys.py "$w/mon" "$1"; }
upto() {      # $1 s at most until the console has $2
    i=0
    while [ $i -lt "$1" ] && ! tr -d '\r' < "$w/log" 2>/dev/null | grep -aq -- "$2"; do
        sleep 1; i=$((i + 1))
    done
}
fails=0
check() {     # $1 what, then the command that must succeed
    what=$1; shift
    if "$@" >/dev/null 2>&1; then echo "wg-linux: ok   $what"
    else echo "wg-linux: FAIL $what"; fails=$((fails + 1)); fi
}
console() { tr -d '\r' < "$w/log" | grep -aq -- "$1"; }

upto 60 'mynos:/'
type_ '/home/user/nettools.byte wg up\n'
upto 20 'wg0: a session with'
check "a handshake, MyNOS the initiator" console 'wg0: a session with'
type_ 'ping 10.77.0.1 2\n'; upto 20 'reply from 10.77.0.1'; sleep 3
check "MyNOS pings Linux" console 'reply from 10.77.0.1'
type_ 'fetch http://10.77.0.1:8080/\n'; upto 20 'hello over WireGuard'
check "MyNOS fetches a page from Linux (TCP)" console 'hello over WireGuard'
type_ 'fetch -o /home/user/big.bin http://10.77.0.1:8080/big.bin\n'; sleep 30
check "Linux pings MyNOS" podman exec "$ct" ping -c 2 -W 3 10.77.0.2
check "Linux fetches MyNOS's web page (httpd)" podman exec "$ct" curl -sf -m 10 -o /dev/null http://10.77.0.2/
ep=$(podman exec "$ct" wgt show wg0 endpoints | awk '{print $2}')
podman exec "$ct" wgt set wg0 peer "$mynos_pub" remove
podman exec "$ct" wgt set wg0 peer "$mynos_pub" allowed-ips 10.77.0.2/32 endpoint "$ep"
check "a handshake, Linux the initiator" podman exec "$ct" ping -c 2 -W 3 10.77.0.2
type_ '/home/user/nettools.byte wg\n'; sleep 3
printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
sleep 2
tools/in-container.sh dev sh -c "mcopy -o -i $w/disk.img ::/home/user/big.bin $w/big.bin" || true
want=$(podman exec "$ct" cut -d' ' -f1 /tmp/big.sum)
got=$(sha256sum "$w/big.bin" 2>/dev/null | cut -d' ' -f1)
check "a 3 MB file from Linux, intact" test "$want" = "$got"
tr -d '\r' < "$w/log" | grep -a 'latest handshake\|transfer:' | sed 's/^/wg-linux: MyNOS:/'
echo "wg-linux: done $fails failed"
[ "$fails" -eq 0 ]
