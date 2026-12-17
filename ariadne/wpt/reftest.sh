#!/bin/sh
# WPT's reftests in Ariadne, in MyNOS (x86-64, under QEMU), against gold
# standards: each test shown in turn (serve.py's reftest mode, LIST from
# reflist.py), the screen taken when the page says it is ready (or after
# READY_TIMEOUT seconds), OUT/shots/NNNN.png; then compare.py against the
# references as a mainstream engine renders them (GOLD: gold.py's
# directory): OUT/results.jsonl, OUT/summary.txt. Hours for a directory:
# overnight only.
#   ariadne/wpt/gold.py WPT_ROOT LIST GOLD      (once; again when references change)
#   ariadne/wpt/reftest.sh WPT_ROOT LIST GOLD OUT     (after tools/build-x86_64.sh)
# Environment: PORT (8124), READY_TIMEOUT (20), SETTLE (s the window gets to
# draw a ready page: 1.5)
set -e
WPT=$(realpath "$1"); LIST=$(realpath "$2"); GOLD=$(realpath "$3"); mkdir -p "$4/shots"; OUT=$(realpath "$4")
HERE=$(dirname "$(realpath "$0")")
TREE=$(realpath "$HERE/../../build/x86_64/tree")
PORT=${PORT:-8124}; READY_TIMEOUT=${READY_TIMEOUT:-20}; SETTLE=${SETTLE:-1.5}
rm -f "$OUT"/shots/*.png
python3 -I "$HERE/serve.py" "$WPT" "$PORT" "$LIST" "$OUT/unused.jsonl" &
SERVER=$!
cp "$TREE/system/disk.img" "$OUT/disk.img"
trap 'python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" quit 2>/dev/null || true; pkill -P $SERVER 2>/dev/null; kill $SERVER 2>/dev/null || true; rm -f "$OUT/disk.img"' EXIT
# WPT's hosts and Ahem, as run.sh installs them
HOST=10.0.2.2
if command -v mcopy >/dev/null 2>&1; then
  names=""
  for d in web-platform.test not-web-platform.test; do
    for s in "" www. www1. www2. xn--n8j6ds53lwwkrqhv28a. xn--lve-6lad.; do names="$names $s$d"; done
  done
  echo "10.0.2.2$names" > "$OUT/hosts"
  mcopy -o -i "$OUT/disk.img" "$OUT/hosts" ::/etc/hosts && HOST=web-platform.test
  if [ -f "$WPT/fonts/Ahem.ttf" ]; then
    mmd -i "$OUT/disk.img" ::/home/user/fonts 2>/dev/null || true
    mcopy -o -i "$OUT/disk.img" "$WPT/fonts/Ahem.ttf" ::/home/user/fonts/Ahem.ttf
  fi
fi
# Ariadne, a package (packages/ariadne): this build's, where pkg install
# ariadne would put it
mmd -i "$OUT/disk.img" ::/local/bin 2>/dev/null || true
mcopy -o -i "$OUT/disk.img" "$TREE/ariadne/ariadne.byte" ::/local/bin/ariadne.byte
(cd "$TREE" && VIRTIO=1 KVM=1 MEM=2048 DISK="$OUT/disk.img" python3 "$HERE/drive.py" boot "$TREE" "$OUT/vm")
python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" "keys:ariadne http://$HOST:$PORT/__next\n" >/dev/null
state() { curl -s "http://127.0.0.1:$PORT/__state"; }
field() { python3 -c "import json,sys; v=json.load(sys.stdin).get('$1'); print('' if v is None else v)"; }
while :; do
  st=$(state)
  [ "$(echo "$st" | field done)" = "True" ] && break
  i=$(echo "$st" | field index)
  t=0
  while [ "$(state | field ready)" = "" ] && [ "$t" -lt "$((READY_TIMEOUT * 4))" ]; do sleep 0.25; t=$((t + 1)); done
  ready=$(state | field ready)
  sleep "$SETTLE"
  python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" "shot:shot" >/dev/null
  mv "$OUT/vm/shot.png" "$OUT/shots/$(printf %04d "$i").png"
  curl -s "http://127.0.0.1:$PORT/__shot" >/dev/null
  # a page that never said it was ready does not go on by itself
  if [ -z "$ready" ]; then
    python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" click:600,171 "keys:http://$HOST:$PORT/__next\n" >/dev/null
  fi
done
python3 -I "$HERE/compare.py" "$LIST" "$OUT/shots" "$WPT" "$GOLD" > "$OUT/results.jsonl"
python3 -I "$HERE/compare.py" --summary "$OUT/results.jsonl" > "$OUT/summary.txt"
head -1 "$OUT/summary.txt"
