#!/bin/sh
# WireGuard (mynos-o6qh, phase 1's end): MyNOS in QEMU against a real
# Linux machine's kernel WireGuard (the hub, mynoshelper, over Tailscale:
# QEMU's user network goes out through this PC's sockets, so a Tailscale
# address is reached as any other). Not in the suite: it needs the hub.
#
# On the hub (once; doc/decisions/wireguard.md): an interface with
# 10.77.0.1/24, MyNOS's public key as a peer with 10.77.0.2/32, and a
# web server on 10.77.0.1:8080 serving index.html ("hello over
# WireGuard") and big.bin (3 MB) with big.sum (its sha256sum).
#
# Usage:
#   tools/wg-hub-test.sh key
#       MyNOS's key (tmp/wg-hub/mynos.key, kept between runs): prints its
#       public key, for the hub's `wg set IF peer KEY allowed-ips
#       10.77.0.2/32`
#   tools/wg-hub-test.sh run HUB_ADDRESS:PORT HUB_PUBLIC_KEY [SHA256]
#       MyNOS (10.77.0.2) up against the hub: the handshake (MyNOS the
#       initiator), ping, the page, big.bin (compared with SHA256, the
#       hub's big.sum, if given), the 120 s rekey (a ping after 130 s,
#       and wg's latest handshake recent). The hub's own checks (its ping and curl
#       to 10.77.0.2, and it as the initiator) while it runs: HOLD=SECONDS
#       keeps MyNOS up that long at the end (default 0).
#   ARCH=x86_64|aarch64 as run-qemu.sh's (after that architecture's build)
set -eu
cd "$(dirname "$0")/.."
w=tmp/wg-hub
mkdir -p "$w"
case ${1:-} in
key)
    if [ ! -f "$w/mynos.key" ]; then
        set -- $(python3 tools/wg-peer.py genkey)
        (umask 077; echo "$1" > "$w/mynos.key"; echo "$2" > "$w/mynos.pub")
    fi
    cat "$w/mynos.pub"
    exit 0 ;;
run) [ $# -ge 3 ] || { sed -n '12,24p' "$0" >&2; exit 2; } ;;
*) sed -n '12,24p' "$0" >&2; exit 2 ;;
esac
endpoint=$2 hub_pub=$3 want=${4:-}
[ -f "$w/mynos.key" ] || { echo "wg-hub: no key: tools/wg-hub-test.sh key first" >&2; exit 1; }
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
[ -n "$nt" ] || { echo "wg-hub: no nettools package: tools/build-all.sh" >&2; exit 1; }
rm -f "$w/log" "$w/qemu.out" "$w/big.bin" "$w/disk.img" "$w/nettools.byte"
(umask 077; printf '[Interface]\nPrivateKey = %s\nAddress = 10.77.0.2/24\n\n[Peer]\nPublicKey = %s\nEndpoint = %s\nAllowedIPs = 10.77.0.0/24\nPersistentKeepalive = 25\n' \
    "$(cat "$w/mynos.key")" "$hub_pub" "$endpoint" > "$w/wg0.conf")

cleanup() {
    [ -S "$w/mon" ] && printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
    rm -f "$w/wg0.conf"
}
trap cleanup EXIT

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
    if "$@" >/dev/null 2>&1; then echo "wg-hub: ok   $what"
    else echo "wg-hub: FAIL $what"; fails=$((fails + 1)); fi
}
console() { tr -d '\r' < "$w/log" | grep -aq -- "$1"; }
count() { tr -d '\r' < "$w/log" | grep -ac -- "$1" || true; }

upto 60 'mynos:/'
start=$(date +%s)
type_ '/home/user/nettools.byte wg up\n'
upto 30 'wg0: a session with'
check "a handshake, MyNOS the initiator" console 'wg0: a session with'
type_ 'ping 10.77.0.1 2\n'; upto 20 'reply from 10.77.0.1'; sleep 3
check "MyNOS pings the hub" console 'reply from 10.77.0.1'
type_ 'fetch http://10.77.0.1:8080/\n'; upto 20 'hello over WireGuard'
check "MyNOS fetches the hub's page (TCP)" console 'hello over WireGuard'
type_ 'fetch -o /home/user/big.bin http://10.77.0.1:8080/big.bin\n'; sleep 40
# the rekey: a new handshake 120 s after the first, at the next packet
now=$(date +%s); [ $((now - start)) -lt 135 ] && sleep $((135 - (now - start)))
type_ 'ping 10.77.0.1 2\n'; sleep 8
check "a ping after 130 s" test "$(count 'reply from 10.77.0.1')" -ge 3
type_ '/home/user/nettools.byte wg\n'; sleep 3
ago=$(tr -d '\r' < "$w/log" | sed -n 's/.*latest handshake: \([0-9]*\) second.*/\1/p' | tail -1)
check "the 120 s rekey: the latest handshake ${ago:-?} s ago" test "${ago:-999}" -lt 60
if [ "${HOLD:-0}" -gt 0 ]; then
    echo "wg-hub: MyNOS (10.77.0.2) up for ${HOLD} s: the hub's checks now"
    sleep "$HOLD"
fi
type_ '/home/user/nettools.byte wg\n'; sleep 3
printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
sleep 2
tools/in-container.sh dev sh -c "mcopy -o -i $w/disk.img ::/home/user/big.bin $w/big.bin" || true
got=$(sha256sum "$w/big.bin" 2>/dev/null | cut -d' ' -f1)
if [ -n "$want" ]; then check "a 3 MB file from the hub, intact" test "$want" = "$got"
else echo "wg-hub: big.bin's sha256: ${got:-none} (no SHA256 given)"; fi
tr -d '\r' < "$w/log" | grep -a 'wg0: \|latest handshake\|transfer:' | sed 's/^/wg-hub: MyNOS: /'
echo "wg-hub: done $fails failed"
[ "$fails" -eq 0 ]
