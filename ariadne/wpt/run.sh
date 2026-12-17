#!/bin/sh
# web-platform-tests in Ariadne, in MyNOS (x86-64, under QEMU): the tests of
# LIST, from a WPT checkout, served from the host (serve.py, at 10.0.2.2 for
# the guest); their results in OUT/results.jsonl, summed up in OUT/summary.txt.
#   ariadne/wpt/run.sh WPT_ROOT LIST OUT     (after tools/build-x86_64.sh;
#   ARIADNE_BYTE: another build's ariadne.byte, to compare; ARIADNE_OPT,
#   a native one, run in its place)
# Environment: TREE (the build tree: build/x86_64/tree), BASE_DISK (the disk
# copied for the guest: TREE's system/disk.img), PORT (8123), TEST_TIMEOUT (s a
# test may take: 120), STALL (s with no new result before giving up: 300)
set -e
WPT=$(realpath "$1"); LIST=$(realpath "$2"); mkdir -p "$3"; OUT=$(realpath "$3")
HERE=$(dirname "$(realpath "$0")")
TREE=$(realpath "${TREE:-$HERE/../../build/x86_64/tree}")
PORT=${PORT:-8123}; STALL=${STALL:-300}; TEST_TIMEOUT=${TEST_TIMEOUT:-120}
rm -f "$OUT/results.jsonl"; touch "$OUT/results.jsonl"
python3 -I "$HERE/serve.py" "$WPT" "$PORT" "$LIST" "$OUT/results.jsonl" &
SERVER=$!
cp "${BASE_DISK:-$TREE/system/disk.img}" "$OUT/disk.img"
# WPT's hosts, for the guest (its /etc/hosts: netd answers them, 10.0.2.2
# being the host): its tests' origins, cross-origin ones too
HOST=10.0.2.2
if command -v mcopy >/dev/null 2>&1; then
  names=""
  for d in web-platform.test not-web-platform.test; do
    for s in "" www. www1. www2. xn--n8j6ds53lwwkrqhv28a. xn--lve-6lad.; do names="$names $s$d"; done
  done
  echo "10.0.2.2$names" > "$OUT/hosts"
  mcopy -o -i "$OUT/disk.img" "$OUT/hosts" ::/etc/hosts && HOST=web-platform.test
fi
# WPT's Ahem, installed as its setup asks of a test machine (a user's font,
# /home/user/fonts: Ariadne uses those): the layout tests' text
if command -v mcopy >/dev/null 2>&1 && [ -f "$WPT/fonts/Ahem.ttf" ]; then
  mmd -i "$OUT/disk.img" ::/home/user/fonts 2>/dev/null || true
  mcopy -o -i "$OUT/disk.img" "$WPT/fonts/Ahem.ttf" ::/home/user/fonts/Ahem.ttf
fi
# (the server and its children, wptserve's stash manager, at once: the
# manager's end can end this script too, so it comes last)
trap 'python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" quit 2>/dev/null || true; [ -n "${KEEP_DISK:-}" ] || rm -f "$OUT/disk.img"; kill $SERVER $(pgrep -P $SERVER) 2>/dev/null || true' EXIT
trap 'exit 130' INT TERM   # (a stopped run cleans up too)
# Ariadne, a package (packages/ariadne): this build's, where pkg install
# ariadne would put it
mmd -i "$OUT/disk.img" ::/local/bin 2>/dev/null || true
mcopy -o -i "$OUT/disk.img" "${ARIADNE_BYTE:-$TREE/ariadne/ariadne.byte}" ::/local/bin/ariadne.byte
# (ARIADNE_OPT: a native build, ariadne.opt, which sh runs first)
[ -z "${ARIADNE_OPT:-}" ] || mcopy -o -i "$OUT/disk.img" "$ARIADNE_OPT" ::/local/bin/ariadne.opt
(cd "$TREE" && VIRTIO=1 KVM=1 MEM=2048 DISK="$OUT/disk.img" python3 "$HERE/drive.py" boot "$TREE" "$OUT/vm")
# GUEST_ENV: more variables for Ariadne in MyNOS (ARIADNE_LAYOUT_CHECK=1...)
[ -n "${GUEST_ENV:-}" ] && python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" "keys:export $GUEST_ENV\n"
# (the server's origin potentially trustworthy, as WPT's own https is:
# the [SecureContext] interfaces' tests)
python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" "keys:export ARIADNE_DEBUG=1 ARIADNE_TESTDRIVER=1 ARIADNE_TRUSTWORTHY=http://$HOST:$PORT\n" "keys:ariadne http://$HOST:$PORT/__next\n"
# until all are done; a test with no result for TEST_TIMEOUT seconds is
# moved past (the address field: /__next), and STALL seconds with none at
# all end the run
n=0; quiet=0; still=0
while :; do
  sleep 5
  st=$(curl -s "http://127.0.0.1:$PORT/__state")
  echo "$st" | grep -q '"done": true' && break
  m=$(wc -l < "$OUT/results.jsonl")
  if [ "$m" = "$n" ]; then quiet=$((quiet + 5)); still=$((still + 5)); else quiet=0; still=0; n=$m; fi
  # (a test left fullscreen: Escape first, which gives the address bar back)
  if [ $still -ge "$TEST_TIMEOUT" ]; then
    python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" send:esc sleep:1 click:600,171 "keys:http://$HOST:$PORT/__next\n" >/dev/null
    still=0
  fi
  [ $quiet -ge "$STALL" ] && { echo "wpt: no result for ${STALL}s, stopped"; break; }
done
python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" shot:last >/dev/null 2>&1 || true
python3 -I "$HERE/summary.py" "$OUT/results.jsonl" "$LIST" > "$OUT/summary.txt"
head -1 "$OUT/summary.txt"
