#!/bin/sh
# In the mynos-test container, /mynos the x86-64 tree: MyNOX on
# trydisk-python.sh's disk; pkg installs python313 and its 16 packages,
# python-check.py runs (OpenSSL, sqlite3, ctypes, decimal, lzma, threads, a
# child, ndbm), import ssl 40 times (mynos-7wqy.43: it hung twice)
set -u
W=/t/try-py; log=$W/serial.txt; mon=$W/mon; : > $log; rm -f $mon
MEM=1024 VIRTIO=1 DISK=$W/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 240 ] && ! grep -aq "init: started /bin/sh" $log; do sleep 1; i=$((i+1)); done; sleep 15
say() { tools/type-keys.py $mon "$1\\n"; i=0; while [ $i -lt ${3:-120} ] && ! grep -aq "$2" $log; do sleep 1; i=$((i+1)); done; }
say 'export MYNOS_PKG_URL=/usr/local/repo; ocamlrun /usr/local/repo/pkg.byte install python313 > /tmp/pkg.txt 2>&1; echo try-pkg-$?; tail -3 /tmp/pkg.txt' 'try-pkg-[0-9]' 900
say 't0=$(date +%s); python3.13 -c pass; echo try-start-$(( $(date +%s) - t0 ))' 'try-start-[0-9]' 120
say 'python3.13 -u /usr/local/repo/t.py 2>&1; echo try-run-$?' 'try-run-[0-9]' 150
say 'h=0; for i in $(seq 40); do timeout 20 python3.13 -c "import ssl" || h=$((h+1)); done; echo try-ssl40-hung-$h' 'try-ssl40-hung-[0-9]' 900
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-\|Error\|rror:" $log | grep -v "echo try-\|print(" | tr -d '\r' | cut -c1-250
