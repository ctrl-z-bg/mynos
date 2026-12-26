#!/bin/sh
# ports/posixtest/test.sh's part in the test container: /mynos MyNOS's
# x86-64 tree (MyNOX built), /t the run's folder (from/: the disk's files).
set -u
mcopy -s -n -i tests/fat/fat16.img ::/* /t/from/ 2>/dev/null || true
tools/ext2-disk.py make /t/disk.img 1024 /t/from > /t/disk.log || { cat /t/disk.log; exit 1; }
log=/t/serial.txt; mon=/t/mon; : > $log; rm -f $mon
MEM=2048 VIRTIO=1 DISK=/t/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 240 ] && ! grep -aq "init: started /bin/sh" $log; do sleep 1; i=$((i+1)); done
sleep 10; t0=$(date +%s)
tools/type-keys.py $mon "ONLY='$ONLY' sh /home/user/ops/run.sh\\n"
while [ $(( $(date +%s) - t0 )) -lt $LIMIT ] && ! grep -aq "^ops-summary:" $log && kill -0 $q 2>/dev/null; do sleep 10; done
echo "test.sh: $(( $(date +%s) - t0 )) s"
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "^ops: " $log | tr -d '\r' > /t/results.txt
