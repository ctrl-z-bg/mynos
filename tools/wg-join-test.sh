#!/bin/sh
# A MyNOS network (mynos-o6qh.3, .4; doc/decisions/wireguard.md, "Phase
# 2"): tools/mynos-hubd serving in the wg container (wireguard-go), MyNOS
# in QEMU joining it with a code (net join), then its members' commands
# over the tunnel. The container's UDP 51820 and 51821 are the host's 47130
# and 47131 (the suite's ports), so MyNOS joins with 10.0.2.2:47131. In
# the suite: lane k (sec_wgnet). It needs podman, /dev/net/tun and the
# image (tools/containers/build-image.sh wg).
#
# Usage: tools/wg-join-test.sh      (after tools/build-all.sh)
#   ARCH=x86_64|aarch64 as run-qemu.sh's
set -eu
cd "$(dirname "$0")/.."
w=tmp/wg-join
ct=mynos-wg-join-test
rm -rf "$w"; mkdir -p "$w"
podman image exists mynos-wg || { echo "wg-join: no image: tools/containers/build-image.sh wg" >&2; exit 1; }
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
[ -n "$nt" ] || { echo "wg-join: no nettools package: tools/build-all.sh" >&2; exit 1; }
for p in 47130 47131; do
    ss -lun | grep -q ":$p " && { echo "wg-join: UDP $p is taken on this machine" >&2; exit 1; }
done

cleanup() {
    [ -n "${ntp_pid:-}" ] && kill "$ntp_pid" 2>/dev/null
    [ -S "$w/mon" ] && printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
    [ -S "$w/monb" ] && printf 'quit\n' | socat - "UNIX-CONNECT:$w/monb" >/dev/null 2>&1 || true
    podman rm -f "$ct" >/dev/null 2>&1 || true
}
trap cleanup EXIT

podman rm -f "$ct" >/dev/null 2>&1 || true
podman run -d --name "$ct" --device /dev/net/tun --cap-add NET_ADMIN \
    --sysctl net.ipv4.ip_forward=1 -p 47130:51820/udp -p 47131:51821/udp -v "$PWD/tools:/t:ro,Z" mynos-wg sh -c '
      python3 -I /t/mynos-hubd serve --wg wgt --create wireguard-go &
      cd /tmp && echo "hello from the hub" > index.html &&
      until ip -br addr show mynos0 2>/dev/null | grep -q 10.77.0.1; do sleep 0.2; done &&
      exec python3 -m http.server --bind 10.77.0.1 8080' >/dev/null
sleep 3
code=$(podman exec "$ct" python3 -I /t/mynos-hubd invite)

cp ${disk16:-tests/fat/fat16.img} "$w/disk.img"
tar -xf "$nt" -C "$w" ./nettools.byte
echo qemu > "$w/name"
echo "10.0.2.2:47197   # net-peer.py ntp: the right time" > "$w/ntp"
tools/in-container.sh dev sh -c "mcopy -i $w/disk.img $w/nettools.byte ::/home/user/nettools.byte && mmd -i $w/disk.img ::/etc/ipc && mcopy -i $w/disk.img $w/name ::/etc/ipc/name && mcopy -i $w/disk.img $w/ntp ::/etc/ntp"
tools/net-peer.py ntp 47197 0 > "$w/ntp.out" 2>&1 &
ntp_pid=$!
qemu_a() {    # MyNOS qemu; $1: QEMU's options more (its clock)
    NET=1 DISK=$w/disk.img MEM=512 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
        services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$w/log" \
           -monitor "unix:$w/mon,server,nowait" ${1:-} > "$w/qemu.out" 2>&1 &
}
qemu_a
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
    if "$@" >/dev/null 2>&1; then echo "wg-join: ok   $what"
    else echo "wg-join: FAIL $what"; fails=$((fails + 1)); fi
}
console() { tr -d '\r' < "$w/log" | grep -aq -- "$1"; }

upto 60 'mynos:/'
type_ '/home/user/nettools.byte net join K7QM-2X 10.0.2.2:47131\n'; upto 20 'net: a code is'
check "a malformed code refused" console 'net: a code is 12 letters'
bad=$(echo "$code" | cut -c1-2)ZZ-ZZZZ-ZZZZ
type_ "/home/user/nettools.byte net join $bad 10.0.2.2:47131\n"; upto 40 'does not know this code'
check "a wrong code refused (SPAKE2's cB)" console 'the hub does not know this code'
type_ "/home/user/nettools.byte net join $code 10.0.2.2:47131\n"; upto 60 'wg0: a session with'
check "net join: an address" console 'net: qemu is 10.77.0.2/24 in the network'
check "net join: wg0 up, a handshake with the hub" console 'wg0: a session with'
sleep 3      # netd reads /etc/hosts every 2 s
type_ 'ping hub.mynos 2\n'; upto 20 'reply from 10.77.0.1'; sleep 3
check "the hub by its name (/etc/hosts)" console 'reply from 10.77.0.1'
type_ 'fetch http://hub.mynos:8080/\n'; upto 20 'hello from the hub'
check "a page from the hub (TCP over the tunnel)" console 'hello from the hub'
type_ '/home/user/nettools.byte net members\n'; upto 20 '10.77.0.2 *qemu'
check "net members" console '10.77.0.2 *qemu'
type_ '/home/user/nettools.byte net invite\n'; upto 20 'for 10 minutes, once'
check "net invite: a code from a member" console 'for 10 minutes, once'
check "the hub has the member" sh -c "podman exec $ct python3 -I /t/mynos-hubd members | grep -q 'qemu'"
# a second MyNOS, b, joins with the code qemu gave; the two talk through the hub
code_b=$(tr -d '\r' < "$w/log" | sed -n 's/.*on the other machine, net join \([0-9A-Z-]*\).*/\1/p' | tail -1)
cp ${disk16:-tests/fat/fat16.img} "$w/diskb.img"
echo b > "$w/nameb"
tools/in-container.sh dev sh -c "mcopy -i $w/diskb.img $w/nettools.byte ::/home/user/nettools.byte && mmd -i $w/diskb.img ::/etc/ipc && mcopy -i $w/diskb.img $w/nameb ::/etc/ipc/name"
NET=1 DISK=$w/diskb.img MEM=512 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -machine vmport=off -display none -serial null -serial "file:$w/logb" \
       -monitor "unix:$w/monb,server,nowait" > "$w/qemub.out" 2>&1 &
uptob() { i=0; while [ $i -lt "$1" ] && ! tr -d '\r' < "$w/logb" 2>/dev/null | grep -aq -- "$2"; do sleep 1; i=$((i + 1)); done; }
uptob 60 'mynos:/'
tools/type-keys.py "$w/monb" "/home/user/nettools.byte net join $code_b 10.0.2.2:47131\n"; uptob 60 'wg0: a session with'
check "b joins with a code a member gave" sh -c "tr -d '\r' < $w/logb | grep -aq 'net: b is 10.77.0.3/24 in the network'"
sleep 3
tools/type-keys.py "$w/monb" 'ping qemu.mynos 2\n'; uptob 20 'reply from 10.77.0.2'; sleep 3
check "b pings qemu by its name, through the hub" sh -c "tr -d '\r' < $w/logb | grep -aq 'reply from 10.77.0.2'"
type_ '/home/user/nettools.byte net members\n'; upto 20 '10.77.0.3 *b'; sleep 3
type_ 'fetch http://b.mynos/\n'; sleep 6
check "qemu fetches b's httpd page by its name" sh -c "tr -d '\r' < $w/log | grep -aq '<h1>MyNOS: /</h1>'"
# remote IPC across the tunnel (mynos-o6qh.7): the members in each other's
# /etc/ipc/peers by net (no ipc trust), b shares its files, qemu imports them
tools/type-keys.py "$w/monb" '/home/user/nettools.byte net members\n'; sleep 4
tools/type-keys.py "$w/monb" 'echo fatfs read-only > /etc/ipc/exports\n'; sleep 1
tools/type-keys.py "$w/monb" '/home/user/nettools.byte sshd &\n'; sleep 3
tools/type-keys.py "$w/monb" '/home/user/nettools.byte ipcd &\n'; sleep 5
type_ 'cat /etc/ipc/peers\n'; sleep 2
check "qemu's /etc/ipc/peers has b (net members, no ipc trust)" sh -c "tr -d '\r' < $w/log | grep -aq '^b ssh-ed25519 [A-Za-z0-9+/]* 10.77.0.3'"
type_ '/home/user/nettools.byte ipcd &\n'; sleep 15
type_ '/home/user/nettools.byte ipc peers\n'; sleep 4
check "ipc peers on qemu: b trusted, through the tunnel" sh -c "tr -d '\r' < $w/log | grep -aq '^b  *10.77.0.3:22 *trusted'"
type_ '/home/user/nettools.byte ipc list b\n'; upto 30 'fatfs  *read-only'
check "ipc list b: its fatfs, read-only" sh -c "tr -d '\r' < $w/log | grep -aq '^fatfs  *read-only'"
type_ '/home/user/nettools.byte ipc import b fatfs\n'; upto 30 'b/fatfs'
check "ipc import b fatfs: b/fatfs here" sh -c "tr -d '\r' < $w/log | grep -aq '^b/fatfs'"
printf 'quit\n' | socat - "UNIX-CONNECT:$w/monb" >/dev/null 2>&1 || true
# a reboot: netd brings wg0 up from /etc/wg0.conf
type_ 'shutdown -r\n'; upto 90 'wg0 up at boot'
check "after a reboot, wg0 up from /etc/wg0.conf" console 'netd: wg0 up at boot'
upto 60 'mynos:/\$ $'; sleep 5
type_ 'ping 10.77.0.1 2\n'; sleep 8
check "after a reboot, the hub answers" test "$(tr -d '\r' < "$w/log" | grep -ac 'reply from 10.77.0.1')" -ge 3
# a Raspberry Pi's case (mynos-e451): no real-time clock, so after a
# restart MyNOS's clock is behind (here a week). The hub refuses
# initiations older than the last it saw, until timed sets the clock from
# NTP (on a PC a minute after the boot), and the next initiation gets in
printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
sleep 3
: > "$w/log"
qemu_a "-rtc base=$(date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%S)"
upto 60 'mynos:/'
upto 150 'timed: the clock set'
check "a week behind: timed sets the clock from NTP" console 'timed: the clock set by 10.0.2.2:47197'
upto 60 'wg0: a session with'
check "a week behind: the hub takes the handshake once the clock is right" console 'wg0: a session with'
type_ 'ping 10.77.0.1 2\n'; sleep 6
check "a week behind: the hub answers" console 'reply from 10.77.0.1'
type_ "/home/user/nettools.byte net join $code 10.0.2.2:47131\n"; upto 20 'is there: this machine'
check "a second join refused (/etc/wg0.conf there)" console 'is there: this machine is in a network'
type_ '/home/user/nettools.byte net leave\n'; upto 20 'out of the network'
check "net leave" console 'net: out of the network'
check "net leave: the hub answered first (no timeout)" sh -c "! tr -d '\r' < $w/log | grep -aq 'left here only'"
check "wg0 brought up once by join (not again by the boot reader)" \
    test "$(tr -d '\r' < "$w/log" | awk '/Welcome to MyNOS/{n++} n==1' | grep -ac 'netd: wg0 up, ')" -eq 1
check "the hub without the member" sh -c "! podman exec $ct python3 -I /t/mynos-hubd members | grep -q qemu"
type_ 'cat /etc/hosts\n'; sleep 2
check "/etc/hosts without the members" sh -c "! tr -d '\r' < $w/log | grep -aq '^10.77.0.1 hub.mynos'"
printf 'quit\n' | socat - "UNIX-CONNECT:$w/mon" >/dev/null 2>&1 || true
podman logs "$ct" 2>&1 | grep '^mynos-hubd' | sed 's/^/wg-join: hub: /'
echo "wg-join: done $fails failed"
[ "$fails" -eq 0 ]
