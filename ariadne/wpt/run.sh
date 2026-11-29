#!/bin/sh
# web-platform-tests in Ariadne, in MyNOS (x86-64, under QEMU): the tests of
# LIST, from a WPT checkout, served from the host (serve.py, at 10.0.2.2 for
# the guest); their results in OUT/results.jsonl, summed up in OUT/summary.txt.
#   ariadne/wpt/run.sh WPT_ROOT LIST OUT     (after tools/build-x86_64.sh)
# Environment: PORT (8123), STALL (s with no new result before giving up: 300)
set -e
WPT=$(realpath "$1"); LIST=$(realpath "$2"); mkdir -p "$3"; OUT=$(realpath "$3")
HERE=$(dirname "$(realpath "$0")")
TREE=$(realpath "$HERE/../../build/x86_64/tree")
PORT=${PORT:-8123}; STALL=${STALL:-300}
rm -f "$OUT/results.jsonl"; touch "$OUT/results.jsonl"
python3 -I "$HERE/serve.py" "$WPT" "$PORT" "$LIST" "$OUT/results.jsonl" &
SERVER=$!
cp "$TREE/system/disk.img" "$OUT/disk.img"
trap 'python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" quit 2>/dev/null || true; kill $SERVER 2>/dev/null || true; rm -f "$OUT/disk.img"' EXIT
(cd "$TREE" && VIRTIO=1 KVM=1 MEM=2048 DISK="$OUT/disk.img" python3 "$HERE/drive.py" boot "$TREE" "$OUT/vm")
python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" "keys:export ARIADNE_DEBUG=1\n" "keys:ariadne http://10.0.2.2:$PORT/__runner\n"
# until all are done, or no result comes for STALL seconds
n=0; quiet=0
while :; do
  sleep 10
  if curl -s "http://127.0.0.1:$PORT/__state" | grep -q '"done": true'; then break; fi
  m=$(wc -l < "$OUT/results.jsonl")
  if [ "$m" = "$n" ]; then quiet=$((quiet + 10)); else quiet=0; n=$m; fi
  [ $quiet -ge "$STALL" ] && { echo "wpt: no result for ${STALL}s, stopped"; break; }
done
python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" shot:last >/dev/null 2>&1 || true
python3 -I "$HERE/summary.py" "$OUT/results.jsonl" "$LIST" > "$OUT/summary.txt"
head -1 "$OUT/summary.txt"
