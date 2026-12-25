#!/bin/sh
# pkg over SSH (mynos-prqf): a MyNOS in QEMU whose sshd is the nettools
# package's, an init service on at boot (/etc/services); the host logs in
# with a throwaway key (QEMU's port 47232) and, through that session, has
# pkg install nettools again: the package of the sshd its session runs
# under. Before: pkg stopped sshd before the new files were there, the
# session ended and pkg with it, nettools half installed, sshd gone. Now:
# the files first, the services restarted at the end (sshd last), pkg
# going on into the log when its terminal is gone; sshd answers again,
# nettools whole. Then service restart sshd through a session: sshd back at
# once (netd frees a killed server's port when the new one asks for it).
# Lines "pkgssh: ok ..." or "pkgssh: FAIL ...", then "pkgssh: done N failed".
#
# Needs: tools/build-all.sh done (tmp/packages has nettools and its index),
# ssh, ssh-keygen and socat on the host.
# Usage: tools/pkg-ssh-test.sh       (KEEP=1 keeps the temporary files)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
port=${PKGSSH_PORT:-47232}
files=${PKGSSH_FILES:-47233}
for t in ssh ssh-keygen socat; do
    command -v $t >/dev/null || { echo "pkgssh: FAIL no $t on the host"; exit 1; }
done
[ -f tmp/packages/index.json ] || { echo "pkgssh: FAIL no tmp/packages: tools/build-all.sh first"; exit 1; }
ocamlrun=$(tools/ocamlrun-path.sh)
mkdir -p tmp
tmp=$(mktemp -d "$root/tmp/pkg-ssh-test.XXXXXX")
rel=${tmp#"$root"/}
qemu= server=
cleanup() {
    [ -n "$qemu" ] && { printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon" >/dev/null 2>&1 || true; wait "$qemu" 2>/dev/null || true; }
    [ -n "$server" ] && { kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; }
    if [ -n "${KEEP:-}" ]; then echo "pkgssh: files kept in $tmp"; else rm -rf "$tmp"; fi
}
trap cleanup EXIT
failed=0
ok() { echo "pkgssh: ok   $1"; }
fail() { echo "pkgssh: FAIL $1"; failed=$((failed + 1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; fi; }

# the disk: the key, the packages' server (the host's), sshd on at boot
ssh-keygen -q -t ed25519 -N '' -C pkg-ssh-test -f "$tmp/key"
cp ${disk32:-tests/fat/fat32.img} "$tmp/disk.img"
printf 'http://10.0.2.2:%s/\n' "$files" > "$tmp/url"
printf 'on sshd\n' > "$tmp/services"
# two programs for Ctrl-C: one whose handler of SIGINT takes a while, one that
# ignores it
cat > "$tmp/own.ml" <<'ML'
let () =
  Sys.set_signal Sys.sigint (Sys.Signal_handle (fun _ ->
      print_endline "handler-began";
      let t = Sys.time () in
      while Sys.time () -. t < 0.5 do () done;
      print_endline "handler-ended"; exit 7));
  print_endline "own-runs";
  while true do () done
ML
cat > "$tmp/deaf.ml" <<'ML'
let () =
  Sys.set_signal Sys.sigint Sys.Signal_ignore;
  print_endline "deaf-runs";
  while true do () done
ML
tools/in-container.sh dev sh -c "(mmd -i $rel/disk.img ::/etc/secrets/ssh 2>/dev/null || true) && (mmd -i $rel/disk.img ::/local/pkg 2>/dev/null || true) && mcopy -o -i $rel/disk.img $rel/key.pub ::/etc/secrets/ssh/authorized_keys && mcopy -o -i $rel/disk.img $rel/url ::/local/pkg/url && mcopy -o -i $rel/disk.img $rel/services ::/etc/services && mcopy -o -i $rel/disk.img $rel/own.ml $rel/deaf.ml ::/home/user/"

tools/net-peer.py files "$files" tmp/packages > "$tmp/files.log" 2>&1 &
server=$!
: > "$tmp/log"
NET=1 NETDEV="user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22" DISK=$tmp/disk.img MEM=512 \
    tools/run-qemu.sh "$ocamlrun" services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$tmp/log" -monitor "unix:$tmp/mon,server,nowait" 2> "$tmp/qemu.log" &
qemu=$!
seen() { tr -d '\r' < "$tmp/log" | grep -aqE "$1"; }
count() { tr -d '\r' < "$tmp/log" | grep -acE "$1" || true; }
upto() { i=0; while [ $i -lt "$1" ] && ! seen "$2"; do sleep 1; i=$((i + 1)); done; }
sshc() {
    timeout "${2:-60}" ssh -F /dev/null -p "$port" -o "IdentityFile=$tmp/key" -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=10 \
        user@127.0.0.1 "$1"
}
answers() {   # sshd lets us in and runs a command, within $1 seconds
    i=0
    while [ $i -lt "$1" ]; do
        [ "$(sshc 'echo in-$((40 + 2))' 20 2>/dev/null | tr -d '\r')" = in-42 ] && return 0
        sleep 2; i=$((i + 2))
    done
    return 1
}
i=0
while [ $i -lt 90 ] && ! seen 'mynos:/' && kill -0 "$qemu" 2>/dev/null; do sleep 1; i=$((i + 1)); done
if ! seen 'mynos:/'; then
    # (it waited 90 s for a QEMU that had ended, and ended without a word)
    if kill -0 "$qemu" 2>/dev/null; then fail "no prompt in 90 s; its last lines:"
    else fail "QEMU ended: $(tail -n 1 "$tmp/qemu.log" | cut -c1-200)"; fi
    tr -d '\r' < "$tmp/log" | tail -n 8 | sed 's/^/pkgssh: (boot) /'
    exit 1
fi
# nettools installed from the console, its sshd started (on at boot)
tools/type-keys.py "$tmp/mon" 'pkg install nettools\n'
upto 120 'pkg: nettools [0-9.]+ installed'
check "pkg install nettools (the console)" "seen 'pkg: nettools [0-9.]+ installed'"
check "sshd answers" "answers 60"

# typing ahead (mynos-8nx6): in a session with a terminal, a line begun while
# a program runs and ended at the next prompt reaches sh whole
{ sleep 8; printf 'sleep 5\r'; sleep 2; printf 'echo typed-$((40 + 2))'; sleep 8
  printf '\r'; sleep 3; printf 'exit\r'; sleep 2; } |
    timeout 60 ssh -F /dev/null -tt -p "$port" -o "IdentityFile=$tmp/key" -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=10 \
        user@127.0.0.1 > "$tmp/ahead.txt" 2>&1 || true
check "a line begun while a program runs reaches sh (ssh with a terminal)" \
    "tr -d '\r' < '$tmp/ahead.txt' | grep -aqx 'typed-42'"

# Ctrl-C (mynos-mirw), in a session with a terminal: a program that handles
# SIGINT has the time to end by itself; one that ignores it is ended by a
# second Ctrl-C at once, not by the first (tests/ssh/ctrlc.py)
timeout 300 python3 tests/ssh/ctrlc.py ssh -F /dev/null -tt -p "$port" -o "IdentityFile=$tmp/key" \
    -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR \
    -o ConnectTimeout=10 user@127.0.0.1 > "$tmp/ctrlc.txt" 2>&1 || true
grep -av '^ok ' "$tmp/ctrlc.txt" | sed 's/^/pkgssh: (ctrl-c) /' || true
for what in 'a handler of SIGINT ends its work' 'one that ignores it goes on, a second at once ends it' \
    "the toplevel's phrase ends, then its read, and it stays" 'a program without a handler ends'; do
    if grep -aqxF "ok $what" "$tmp/ctrlc.txt"; then ok "Ctrl-C through ssh: $what"
    else fail "Ctrl-C through ssh: $what"; fi
done

# the same package again, through a session of its sshd
sshc 'pkg install nettools; echo pkg-done-$((1 + 1))' 180 > "$tmp/session.txt" 2>&1 || true
tr -d '\r' < "$tmp/session.txt" | sed 's/^/pkgssh: (session) /'
check "pkg install nettools through ssh: its files written before the restarts" \
    "grep -aqE 'pkg: nettools [0-9.]+ installed' '$tmp/session.txt'"
check "sshd answers after it (restarted at the end)" "answers 60"
check "nettools whole: installed, its program and sshd's .rc" \
    "sshc 'cat /usr/local/pkg/nettools/installed; ls /usr/local/pkg/nettools/nettools.byte /usr/local/pkg/services/nettools.rc' 30 | tr -d '\r' | grep -q 'nettools.rc'"
check "pkg went on to the end (sshd started again, said)" \
    "[ \$(count 'service sshd started') -ge 1 ] || grep -aq 'service sshd started' '$tmp/session.txt'"
check "sshd was stopped once, by the restart at the end" "[ \$(count 'sshd.*ended: signal 9') -eq 1 ]"

# service restart sshd through a session: back at once, its port freed
sshc 'service restart sshd' 30 > /dev/null 2>&1 || true
check "sshd answers after service restart sshd" "answers 20"
check "no 'address in use' for sshd's port" "! seen 'port 22: address in use'"

echo "pkgssh: done $failed failed"
[ $failed -eq 0 ]
