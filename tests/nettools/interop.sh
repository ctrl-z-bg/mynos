#!/bin/sh
# nettools' SSH server (on the host: hostsshd.byte, built by run.sh) for
# the host's OpenSSH client, on 127.0.0.1:$PORT. Nothing of ~/.ssh is
# read or written: no config, no known_hosts, the throwaway key of
# run.sh (tests/nettools/_k).
#   tests/nettools/run.sh && tests/nettools/interop.sh
set -eu
d=$(cd "$(dirname "$0")" && pwd)
PORT=${PORT:-47130}
rm -rf "$d/_k/home" "$d/_k/back"; mkdir -p "$d/_k/home" "$d/_k/back"
"$d/_t/hostsshd.byte" "$PORT" "$d/_k/id.pub" "$d/_k/home" > "$d/_k/server.log" 2>&1 &
srv=$!
trap 'kill $srv 2>/dev/null || true' EXIT
sleep 1
o="-F /dev/null -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null
   -o StrictHostKeyChecking=no -o LogLevel=ERROR -o IdentitiesOnly=yes -o IdentityAgent=none -p $PORT"
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; fails=$((fails+1)); fi; }
out=$(ssh $o -i "$d/_k/id" -o BatchMode=yes test@127.0.0.1 'echo hi' 2>&1) && rc=0 || rc=$?
check "OpenSSH, key, exec" "$out" "ran: echo hi"
check "exit status" "$rc" 7
out=$(printf 'abc' | ssh $o -i "$d/_k/id" -o BatchMode=yes test@127.0.0.1 2>&1 | tr -d '\r') || true
check "OpenSSH, shell without a terminal" "$out" "no pty
ABC"
out=$(ssh $o -o BatchMode=yes -o PubkeyAuthentication=no test@127.0.0.1 x 2>&1) && rc=0 || rc=$?
check "no key, no password: refused" "$rc" 255
# key exchanges again and again: OpenSSH rekeys every 16 KB, here
out=$(ssh $o -i "$d/_k/id" -o BatchMode=yes -o RekeyLimit=16K test@127.0.0.1 big 2>&1 | md5sum | cut -c1-32)
want=$(python3 -c 'import sys; sys.stdout.write("".join("%1023d\n" % i for i in range(1024)))' | md5sum | cut -c1-32)
check "OpenSSH rekeying every 16 KB, 1 MB out" "$out" "$want"
out=$(head -c 300000 /dev/zero | ssh $o -i "$d/_k/id" -o BatchMode=yes -o RekeyLimit=16K test@127.0.0.1 2>&1 | tr -d '\r' | head -1)
check "OpenSSH rekeying every 16 KB, 300 KB in" "$out" "no pty"
# the password, through SSH_ASKPASS
printf '#!/bin/sh\necho secret\n' > "$d/_k/askpass"; chmod +x "$d/_k/askpass"
out=$(SSH_ASKPASS="$d/_k/askpass" SSH_ASKPASS_REQUIRE=force ssh $o -o PubkeyAuthentication=no \
      -o NumberOfPasswordPrompts=1 test@127.0.0.1 'pw' 2>&1 </dev/null) || true
check "OpenSSH, password" "$out" "ran: pw"
# a key file of ours, read by OpenSSH's ssh-keygen
out=$(ssh-keygen -y -f "$d/_k/ours" 2>&1 | cut -d' ' -f1-2)
check "ssh-keygen reads our key file" "$out" "$(cut -d' ' -f1-2 "$d/_k/ours.pub")"
# scp and sftp (OpenSSH's scp speaks SFTP): files both ways, a folder
head -c 300000 /dev/urandom > "$d/_k/f1.bin"
mkdir -p "$d/_k/tree/inner"; echo one > "$d/_k/tree/a.txt"; echo two > "$d/_k/tree/inner/b.txt"
so="-F /dev/null -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null
   -o StrictHostKeyChecking=no -o LogLevel=ERROR -o IdentitiesOnly=yes -o IdentityAgent=none -o BatchMode=yes -P $PORT -i $d/_k/id"
scp $so "$d/_k/f1.bin" test@127.0.0.1: && rc=0 || rc=$?
check "OpenSSH scp up" "$rc:$(cmp -s "$d/_k/f1.bin" "$d/_k/home/f1.bin" && echo same)" "0:same"
# over a longer file (mynos-plmg): OpenSSH's scp opens it without emptying
# it, and sets its size at the end; nothing of the old one left, no
# temporary file either
head -c 100001 /dev/urandom > "$d/_k/f2.bin"
cp "$d/_k/f1.bin" "$d/_k/home/over.bin"
scp $so "$d/_k/f2.bin" test@127.0.0.1:over.bin && rc=0 || rc=$?
check "OpenSSH scp up, over a longer file" "$rc:$(cmp "$d/_k/f2.bin" "$d/_k/home/over.bin" 2>&1 && echo same)" "0:same"
scp $so "$d/_k/f1.bin" test@127.0.0.1:over.bin && rc=0 || rc=$?
check "OpenSSH scp up, over a shorter one" "$rc:$(cmp "$d/_k/f1.bin" "$d/_k/home/over.bin" 2>&1 && echo same)" "0:same"
: > "$d/_k/empty"
scp $so "$d/_k/empty" test@127.0.0.1:over.bin && rc=0 || rc=$?
check "OpenSSH scp up, an empty file over another" "$rc:$(wc -c < "$d/_k/home/over.bin" | tr -d ' ')" "0:0"
rm -f "$d/_k/home/over.bin"
check "no temporary file left" "$(ls -A "$d/_k/home" | tr '\n' ' ')" "f1.bin "
# the disk full: an error, not a file cut short and an "ok" (/dev/full)
if [ -c /dev/full ]; then
    scp $so "$d/_k/f2.bin" test@127.0.0.1:/dev/full 2>/dev/null && rc=0 || rc=1
    check "OpenSSH scp up, a write that fails is said" "$rc" 1
    echo short > "$d/_k/short"
    scp $so "$d/_k/short" test@127.0.0.1:/dev/full 2>/dev/null && rc=0 || rc=1
    check "... a small file's too, written only at the close" "$rc" 1
fi
scp $so test@127.0.0.1:f1.bin "$d/_k/back/f1.bin" && rc=0 || rc=$?
check "OpenSSH scp down" "$rc:$(cmp -s "$d/_k/f1.bin" "$d/_k/back/f1.bin" && echo same)" "0:same"
scp $so -r "$d/_k/tree" test@127.0.0.1: && rc=0 || rc=$?
check "OpenSSH scp -r up" "$rc:$(cat "$d/_k/home/tree/inner/b.txt" 2>&1)" "0:two"
scp $so -r test@127.0.0.1:tree "$d/_k/back/" && rc=0 || rc=$?
check "OpenSSH scp -r down" "$rc:$(cat "$d/_k/back/tree/a.txt" 2>&1)" "0:one"
printf 'cd tree\nls\nget a.txt %s/_k/back/via-sftp.txt\nrename a.txt c.txt\nrm c.txt\n' "$d" > "$d/_k/batch"
out=$(sftp $so -b "$d/_k/batch" test@127.0.0.1 2>&1 | command grep -v '^sftp>' | command grep -c 'inner') || true
check "OpenSSH sftp: cd, ls, get, rename, rm" "$out:$(cat "$d/_k/back/via-sftp.txt"):$(ls "$d/_k/home/tree")" "1:one:inner"
# a shell with a terminal: script(1) gives ssh one
if command -v script >/dev/null; then
    out=$( (sleep 2; printf 'xy'; sleep 1; printf 'q') | script -qec "ssh $(echo $o) -tt -i $d/_k/id test@127.0.0.1" /dev/null 2>&1 | tr -d '\r') || true
    case $out in *"pty "*"XY"*bye*) check "OpenSSH, shell with a terminal" ok ok ;;
                 *) check "OpenSSH, shell with a terminal" "$out" "pty ...XY...bye" ;; esac
fi
# local port forwarding (direct-tcpip): an echo server on the host, reached
# through the SSH server with ssh -W (stdin and stdout) and ssh -L (a port)
EPORT=$((PORT + 1)); LPORT=$((PORT + 2))
python3 -c '
import socket, sys, threading
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(4)
def echo(c):
    while True:
        b = c.recv(65536)
        if not b: break
        c.sendall(b)
    c.close()
while True:
    c, _ = s.accept(); threading.Thread(target=echo, args=(c,), daemon=True).start()
' "$EPORT" &
echo_srv=$!
trap 'kill $srv $echo_srv 2>/dev/null || true' EXIT
sleep 0.5
out=$(printf 'hello' | ssh $o -i "$d/_k/id" -o BatchMode=yes -W 127.0.0.1:$EPORT test@127.0.0.1 2>&1) || true
check "OpenSSH ssh -W, to an echo server" "$out" "hello"
out=$(head -c 1000000 /dev/urandom | tee "$d/_k/fw.bin" |
      ssh $o -i "$d/_k/id" -o BatchMode=yes -W localhost:$EPORT test@127.0.0.1 2>/dev/null | md5sum | cut -c1-32)
check "OpenSSH ssh -W, 1 MB both ways" "$out" "$(md5sum < "$d/_k/fw.bin" | cut -c1-32)"
out=$(printf 'x' | ssh $o -i "$d/_k/id" -o BatchMode=yes -W 10.9.9.9:80 test@127.0.0.1 2>&1) && rc=0 || rc=$?
refused=$(command grep -c 'forwarding to 10.9.9.9:80 refused' "$d/_k/server.log") || true
check "forwarding elsewhere refused" "$rc:$refused" "255:1"
ssh $o -i "$d/_k/id" -o BatchMode=yes -o ExitOnForwardFailure=yes -N -L $LPORT:127.0.0.1:$EPORT test@127.0.0.1 &
fwd=$!
trap 'kill $srv $echo_srv $fwd 2>/dev/null || true' EXIT
sleep 1
out=$(python3 -c '
import socket, sys
c = socket.create_connection(("127.0.0.1", int(sys.argv[1])))
c.sendall(b"through -L"); print(c.recv(100).decode())' "$LPORT" 2>&1) || true
check "OpenSSH ssh -L, to an echo server" "$out" "through -L"
kill $fwd 2>/dev/null || true
echo "--- server"; cat "$d/_k/server.log"
[ $fails = 0 ]
