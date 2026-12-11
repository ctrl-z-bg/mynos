#!/bin/sh
# Real sites in Ariadne, in MyNOS (x86-64, under QEMU): each URL loaded in
# turn in one window, a screenshot of it after WAIT seconds; Ariadne's
# trace (ARIADNE_DEBUG: the pages' stages, the scripts' errors, slow
# layouts) in OUT/vm/log, the screenshots OUT/vm/s1.png, s2.png...
#   ariadne/wpt/sites.sh OUT URL...     (after tools/build-x86_64.sh)
# Environment: ARIADNE_BYTE (another build's ariadne.byte), WAIT (s a page
# is given: 55), EXPORTS (more variables for Ariadne: ARIADNE_LAYOUT_CHECK=1,
# ARIADNE_DUMP=/home/user/d.txt:40), KEEP_DISK (the disk kept: OUT/disk.img),
# AFTER (drive.py's actions after each screenshot, and another one), COPY
# ("LOCAL:NAME ...": files on the disk, file:///home/user/NAME)
set -e
HERE=$(dirname "$(realpath "$0")")
TREE=$(realpath "$HERE/../../build/x86_64/tree")
mkdir -p "$1"; OUT=$(realpath "$1"); shift
WAIT=${WAIT:-55}
cp "$TREE/system/disk.img" "$OUT/disk.img"
mmd -i "$OUT/disk.img" ::/local/bin 2>/dev/null || true
mcopy -o -i "$OUT/disk.img" "${ARIADNE_BYTE:-$TREE/ariadne/ariadne.byte}" ::/local/bin/ariadne.byte
# COPY: "LOCAL:NAME ..." files put on the disk (file:///home/user/NAME)
for c in ${COPY:-}; do mcopy -o -i "$OUT/disk.img" "${c%%:*}" "::/home/user/${c#*:}"; done
trap 'python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" quit >/dev/null 2>&1 || true; [ -n "${KEEP_DISK:-}" ] || rm -f "$OUT/disk.img"' EXIT
# (virtio's network card and disk, as run-demo.sh's x86-64 default and
# run.sh's: the NE2000 takes about a second a connection, virtio 0.1 s)
(cd "$TREE" && VIRTIO=${VIRTIO-1} KVM=1 MEM=2048 DISK="$OUT/disk.img" python3 "$HERE/drive.py" boot "$TREE" "$OUT/vm") >/dev/null
d() { python3 "$HERE/drive.py" do "$TREE" "$OUT/vm" "$@" >/dev/null; }
d "keys:export ARIADNE_DEBUG=1 ${EXPORTS:-}\n"
i=0
for u in "$@"; do
  i=$((i + 1))
  if [ $i = 1 ]; then d "keys:ocamlrun /usr/local/bin/ariadne.byte $u\n"
  else
    # the address field: focused, emptied (Ctrl-U), then the URL typed
    d click:600,171 sleep:1 send:ctrl-u sleep:0.5 "keys:$u\n"
  fi
  sleep "$WAIT"
  d "shot:s$i"
  # AFTER: drive.py's actions then (keys, clicks: "send:right send:right"),
  # a second screenshot, s1b.png...
  if [ -n "${AFTER:-}" ]; then d $AFTER sleep:3 "shot:s${i}b"; fi
  echo "$i $u"
done
