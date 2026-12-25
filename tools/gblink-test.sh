#!/bin/sh
# gblink-test.sh: the Game Boy's link cable between two MyNOS machines
# (mynos-wsnk). Two VMs on the emulators' test disk (tests/emu/emu.img):
# A waits on its port 7174 (the host's 127.0.0.1:PORT forwarded to it), B
# connects through the host (10.0.2.2:PORT), each a camlboy on linktest.gb;
# B's emutest_gblink answer first (its side waits on the other's clock),
# then A's emutest_gblink clock: A gets B's 0x99, B gets A's 0x42.
# Lines "gblink2: ...". Run by run-tests.sh (sec_gblink2, lane k).
set -u
cd "$(dirname "$0")/.." || exit 1
ocamlrun=$(tools/ocamlrun-path.sh)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
port=$((27000 + $$ % 1000))             # (runs side by side: each its own)
cp ${diskemu:-tests/emu/emu.img} "$tmp/a.img"; cp ${diskemu:-tests/emu/emu.img} "$tmp/b.img"
: > "$tmp/loga"; : > "$tmp/logb"
DISK=$tmp/a.img MEM=512 NET=1 NETDEV="user,id=n0,hostfwd=tcp:127.0.0.1:$port-:7174" tools/run-qemu.sh "$ocamlrun" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$tmp/loga" -monitor "unix:$tmp/mona,server,nowait" &
qa=$!
DISK=$tmp/b.img MEM=512 NET=1 tools/run-qemu.sh "$ocamlrun" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$tmp/logb" -monitor "unix:$tmp/monb,server,nowait" &
qb=$!
for v in a b; do
    i=0; while [ $i -lt 90 ] && ! grep -aq 'mynos:/' "$tmp/log$v"; do sleep 1; i=$((i + 1)); done
done
sleep 8                                 # (their services up: netd's address by DHCP)
tools/type-keys.py "$tmp/mona" '/home/user/gb/camlboy.byte --headless --link-listen 7174 linktest &\n'
i=0; while [ $i -lt 60 ] && ! grep -aq 'camlboy: camlboy' "$tmp/loga"; do sleep 1; i=$((i + 1)); done
sleep 2
tools/type-keys.py "$tmp/monb" "/home/user/gb/camlboy.byte --headless --link-connect 10.0.2.2:$port linktest &\\n"
i=0; while [ $i -lt 60 ] && ! grep -aq 'camlboy: camlboy' "$tmp/logb"; do sleep 1; i=$((i + 1)); done
sleep 2
tools/type-keys.py "$tmp/monb" '/home/user/gb/emutest_gblink.byte answer\n'
sleep 8
tools/type-keys.py "$tmp/mona" '/home/user/gb/emutest_gblink.byte clock\n'
for v in a b; do
    i=0
    while [ $i -lt 120 ] && ! grep -aq 'emu-gblink-[a-z]*: all checks passed\|emu-gblink-[a-z]*: some checks FAILED\|PANIC' "$tmp/log$v"; do
        sleep 1; i=$((i + 1))
    done
done
for v in a b; do printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon$v" >/dev/null 2>&1 || true; done
wait $qa $qb 2>/dev/null
grep -a '^emu-gblink-' "$tmp/loga" "$tmp/logb" | sed 's/^[^:]*://; s/^emu-gblink-/gblink2: /'
