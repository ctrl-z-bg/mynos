#!/bin/sh
# check-packages.sh: the i386 native packages (tmp/native-i386-NAME/, made by
# tools/pkg-build-ocaml-native.sh tmp/native-i386-NAME NAME in this image)
# installed by pkg on a MyNOS i386 in QEMU and run. A repository of
# tmp/packages and them, served from the host; sshd from nettools, as
# tools/pkg-ssh-test.sh does; then, through ssh, pkg install, pkg info, and
# each program run without a window. From the tree's root, on the host:
#   sh tools/containers/dev/ocaml-i386/check-packages.sh
# KVM=1, PKGS="a b", NC_BYTECODE="a" (its bytecode instead), REPO=FOLDER,
# ONLY="commands"
# (ONLY_SECONDS: their time limit, 300).
# Lines "nc: ok ..." / "nc: FAIL ...".
set -u
root=$(pwd)
port=${NC_PORT:-47242} files=${NC_FILES:-47243}
tmp=$(mktemp -d "$root/tmp/nativecheck.XXXXXX"); rel=${tmp#"$root"/}
qemu= server=
cleanup() {
    [ -n "$qemu" ] && { printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon" >/dev/null 2>&1 || true; wait "$qemu" 2>/dev/null || true; }
    [ -n "$server" ] && { kill "$server" 2>/dev/null || true; wait "$server" 2>/dev/null || true; }
    [ -n "${KEEP:-}" ] && echo "nc: files kept in $tmp" || rm -rf "$tmp"
}
trap cleanup EXIT
failed=0
ok() { echo "nc: ok   $1"; }
fail() { echo "nc: FAIL $1"; failed=$((failed + 1)); }
# the repository: REPO (a folder ready to serve: the live one and the new
# archives, before a publish), else tmp/packages, with the native archives
# and their entries
if [ -n "${REPO:-}" ]; then
cp -r "$REPO" "$tmp/repo"
else
cp -r tmp/packages "$tmp/repo"
mkdir -p "$tmp/repo/native"
cp tmp/native-i386-*/native/*.tar.gz "$tmp/repo/native/"
python3 - "$tmp/repo/index-2.1.json" tmp/native-i386-*/native.json <<'PY'
import json, sys
idx = json.load(open(sys.argv[1]))
import os
keep = os.environ.get("NC_BYTECODE", "").split()
for f in sys.argv[2:]:
    idx["packages"] += [e for e in json.load(open(f)) if e["name"] not in keep]
json.dump(idx, open(sys.argv[1], "w"), indent=1)
PY
fi
# the disk: the key, the repository's URL, sshd on, files to work on
ssh-keygen -q -t ed25519 -N '' -C nativecheck -f "$tmp/key"
cp tests/fat/fat32.img "$tmp/disk.img"
printf 'http://10.0.2.2:%s/\n' "$files" > "$tmp/url"
printf 'on sshd\n' > "$tmp/services"
cat > "$tmp/page.html" <<'HTML'
<html><head><title>native</title></head><body><h1>Native Ariadne</h1>
<p>A paragraph with <b>bold</b> and <a href="x">a link</a>.</p><ul><li>one</li><li>two</li></ul></body></html>
HTML
python3 - "$tmp/t.pdf" <<'PY'
import sys
objs = [b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        None,
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
stream = b"BT /F1 18 Tf 20 40 Td (Native PDF) Tj ET 0 0 1 rg 10 10 50 20 re f"
objs[3] = b"<< /Length %d >>\nstream\n" % len(stream) + stream + b"\nendstream"
out = b"%PDF-1.4\n"; offs = []
for i, o in enumerate(objs):
    offs.append(len(out)); out += b"%d 0 obj\n" % (i + 1) + o + b"\nendobj\n"
x = len(out)
out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)
for o in offs: out += b"%010d 00000 n \n" % o
out += b"trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)
open(sys.argv[1], "wb").write(out)
PY
cp tests/media/tags.flac "$tmp/tags.flac"
tools/in-container.sh dev sh -c "(mmd -i $rel/disk.img ::/etc/secrets/ssh 2>/dev/null || true) && (mmd -i $rel/disk.img ::/local/pkg 2>/dev/null || true) && mcopy -o -i $rel/disk.img $rel/key.pub ::/etc/secrets/ssh/authorized_keys && mcopy -o -i $rel/disk.img $rel/url ::/local/pkg/url && mcopy -o -i $rel/disk.img $rel/services ::/etc/services && mcopy -o -i $rel/disk.img $rel/page.html $rel/t.pdf $rel/tags.flac ::/home/user/" || { echo "nc: FAIL the disk"; exit 1; }
tools/net-peer.py files "$files" "$tmp/repo" > "$tmp/files.log" 2>&1 &
server=$!
: > "$tmp/log"
NET=1 NETDEV="user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22" DISK=$tmp/disk.img MEM=${MEM:-768} KVM=${KVM:-} \
    tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$tmp/log" -monitor "unix:$tmp/mon,server,nowait" 2> "$tmp/qemu.log" &
qemu=$!
seen() { tr -d '\r' < "$tmp/log" | grep -aqE "$1"; }
upto() { i=0; while [ $i -lt "$1" ] && ! seen "$2"; do sleep 1; i=$((i + 1)); done; }
sshc() {
    timeout "${2:-120}" ssh -F /dev/null -p "$port" -o "IdentityFile=$tmp/key" -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=10 \
        user@127.0.0.1 "$1" 2>&1 | tr -d '\r'
}
i=0
while [ $i -lt 120 ] && ! seen 'mynos:/' && kill -0 "$qemu" 2>/dev/null; do sleep 1; i=$((i + 1)); done
seen 'mynos:/' || { fail "no prompt; last lines:"; tr -d '\r' < "$tmp/log" | tail -n 8; exit 1; }
tools/type-keys.py "$tmp/mon" 'pkg install nettools\n'
upto 180 'pkg: nettools [0-9.]+ installed'
seen 'pkg: nettools [0-9.]+ installed' || { fail "nettools"; exit 1; }
i=0; while [ $i -lt 60 ] && [ "$(sshc 'echo in-$((40 + 2))' 20)" != in-42 ]; do sleep 2; i=$((i + 2)); done
[ "$(sshc 'echo in-$((40 + 2))' 20)" = in-42 ] && ok "sshd answers" || { fail "no sshd"; exit 1; }
for p in ${PKGS:-ariadne pdf msx zxspectrum camlboy orpheus euterpe}; do
    out=$(sshc "pkg install $p" 600)
    echo "$out" | grep -E "installed|FAIL|rror" | sed "s/^/nc: ($p) /" | tail -n 3
    info=$(sshc "pkg info $p" 60)
    if echo " ${NC_BYTECODE:-} " | grep -q " $p "; then ok "$p: installed (bytecode, as asked)"
    elif echo "$info" | grep -q "native code for i386"; then ok "$p: installed, native code for i386"
    else fail "$p: not native here: $(echo "$info" | tail -n 2 | tr '\n' ' ')"; fi
done
run() {   # NAME EXPECTED(regex) COMMAND [SECONDS]
    out=$(sshc "$3" "${4:-300}")
    echo "$out" | tail -n "${SHOW:-4}" | sed "s/^/nc: ($1) /"
    if echo "$out" | grep -qE "$2"; then ok "$1"; else fail "$1"; fi
}
if [ -n "${ONLY:-}" ]; then
    SHOW=${SHOW:-40} run "commands" '.' "$ONLY" "${ONLY_SECONDS:-300}"
    echo "nc: done $failed failed"; exit 0
fi
run "ariadne --version" '^Ariadne ' 'ariadne --version'
run "ariadne --layout (a page laid out)" "^height [0-9]" "ariadne --layout file:///home/user/page.html 640"
run "pdf --info" '[Pp]age' 'pdf --info /home/user/t.pdf'
run "pdf --render (a page drawn)" '.' 'pdf --render /home/user/t.pdf 1 1 /home/user/t.ppm; ls -l /home/user/t.ppm'
run "msx --bench" '[0-9]' 'msx --bench 600 --no-service' 600
run "zxspectrum --bench" '[0-9]' 'zxspectrum --bench 600 --no-service' 600
run "orpheus --check (a FLAC file through mediad)" 'ended|playing|info' 'orpheus --check /home/user/tags.flac' 200
run "camlboy (its usage, its games)" 'usage' 'camlboy --headless' 60
game=$(sshc 'camlboy --headless' 60 | sed -n 's/.*game of the package.s: \([^,)]*\).*/\1/p' | head -n 1)
[ -n "$game" ] && run "camlboy --headless $game (runs 10 s)" '[0-9] +camlboy ' "camlboy --headless $game & sleep 10; ps" 60
# (a window: the graphical session first; euterpe's 1360x840 needs a screen
# wider than QEMU's 1024: mynos-bowg)
run "euterpe --demo in the graphical session (runs 10 s)" '[0-9] +euterpe ' 'gui > /tmp/g.txt 2>&1 & sleep 20; euterpe --demo > /tmp/e.txt 2>&1 & sleep 10; cat /tmp/e.txt; ps' 90
run "ariadne, orpheus, msx in the graphical session (run 15 s)" '[0-9] +msx ' 'ariadne file:///home/user/page.html > /tmp/a.txt 2>&1 & orpheus /home/user/tags.flac > /tmp/o.txt 2>&1 & msx > /tmp/m.txt 2>&1 & sleep 15; ps' 60
echo "nc: serial log's faults: $(tr -d '\r' < "$tmp/log" | grep -acE 'fault|PANIC|exception')"
tr -d '\r' < "$tmp/log" | grep -aE 'fault|PANIC' | tail -n 5 | sed 's/^/nc: (log) /'
echo "nc: done $failed failed"
