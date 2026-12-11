#!/bin/sh
# parbench.byte in MyNOS (x86-64, KVM): the saved pages on a disk of their
# own, the program typed at the text console, its output from the serial
# log (the console's mirror). mynos-3a9g.70, step 0.
#   ariadne/tests/parbench.sh OUT PAGES-DIR [parbench's options]
#   (after tools/build-x86_64.sh "make -C ariadne tests/parbench.byte";
#   PAGES-DIR holds a directory per page: page.html, NN.css)
# Environment: SMP (processors: 4), MEM (MB: 2048), PARAMS (OCAMLRUNPARAM
# in MyNOS), TIMEOUT (s: 900)
set -eu
HERE=$(dirname "$(realpath "$0")")
TREE=${TREE:-$(realpath "$HERE/../../build/x86_64/tree")}
mkdir -p "$1"; OUT=$(realpath "$1"); PAGES=$(realpath "$2"); shift 2
cp "$TREE/system/disk.img" "$OUT/disk.img"
mcopy -o -i "$OUT/disk.img" "$TREE/ariadne/tests/parbench.byte" ::/home/user/parbench.byte
mmd -i "$OUT/disk.img" ::/home/user/pb 2>/dev/null || true
dirs=
for d in "$PAGES"/*/; do
  n=$(basename "$d")
  mmd -i "$OUT/disk.img" "::/home/user/pb/$n" 2>/dev/null || true
  mcopy -o -i "$OUT/disk.img" "$d"* "::/home/user/pb/$n/"
  dirs="$dirs /home/user/pb/$n"
done
log=$OUT/log mon=$TREE/tmp-bench/mon-pb-$$
mkdir -p "$TREE/tmp-bench"; : > "$log"
cd "$TREE"
ARCH=x86_64 SMP=${SMP:-4} MEM=${MEM:-2048} DISK="$OUT/disk.img" setsid tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
  services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk -- \
  -machine vmport=off -accel kvm -display none -serial null -serial "file:$log" \
  -monitor "unix:$mon,server,nowait" </dev/null >/dev/null 2>&1 &
qemu=$!
# (its process group: run-qemu.sh and QEMU, its child)
trap 'kill -- -$qemu 2>/dev/null || true; rm -f "$mon"' EXIT
i=0
until grep -aq 'mynos:/' "$log"; do
  sleep 1; i=$((i + 1)); [ $i -lt 90 ] || { echo "parbench.sh: MyNOS did not boot" >&2; exit 1; }
done
sleep 8   # (the services' start)
env=
[ -n "${PARAMS:-}" ] && env="export OCAMLRUNPARAM=$PARAMS; "
tools/type-keys.py "$mon" "${env}ocamlrun /home/user/parbench.byte $* $dirs; echo parbench-done\n"
i=0
until grep -aq '^parbench-done' "$log"; do
  sleep 2; i=$((i + 2)); [ $i -lt "${TIMEOUT:-900}" ] || { echo "parbench.sh: no end" >&2; break; }
done
grep -a -E '^(parbench|  |[a-z-]+: [0-9]+ bytes)|rror|xception' "$log" | grep -av '^mynos:/' || true
rm -f "$OUT/disk.img"
