#!/bin/sh
# Fsguard's cost (the file services' check of their callers): tests/bench
# on a tmpfs file and a fatfs file, from the system's namespace, from
# `ns new` (a namespace of its own, not confined) and from `ns -p task`
# (confined); x86-64 under KVM, a whole system booted. Run with
# nothing else running, after tools/build-x86_64.sh:
#   tools/bench-fsguard.sh   (doc/decisions/filesystem.md, "The cost of
#   the check"; mynos-ewyy.4)
set -e
W=$(cd "$(dirname "$0")/.." && pwd)
T=$W/build/x86_64/tree
cd "$T"
B=tmp/bench-fs
rm -rf "$B"; mkdir -p "$B"
cp tests/fat/fat16.img "$B/disk.img"
tools/in-container.sh dev sh -c "tools/disk-folders.sh $B/disk.img >/dev/null && mmd -i $B/disk.img ::/home/user/proj && mcopy -i $B/disk.img tests/bench/bench ::/home/user/proj/bench && echo x > $B/f.txt && mcopy -i $B/disk.img $B/f.txt ::/home/user/proj/f.txt"
: > "$B/log"
ARCH=x86_64 KVM=1 DISK=$B/disk.img MEM=512 tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$B/log" -monitor "unix:$B/mon,server,nowait" &
q=$!
i=0; while [ $i -lt 90 ] && ! grep -aq 'mynos:/' "$B/log" 2>/dev/null; do sleep 1; i=$((i + 1)); done
sleep 5
tk() { tools/type-keys.py "$B/mon" "$1"; }
upto() { i=0; while [ $i -lt 300 ] && ! tr -d '\r' < "$B/log" | grep -aq "^$1\$"; do sleep 1; i=$((i + 1)); done; }
tk 'cd /home/user/proj; mkdir /tmp/t1; echo x > /tmp/f.txt; echo x > /tmp/t1/f.txt; echo ready-0\n'; upto ready-0
n=0
for f in /tmp/f.txt /home/user/proj/f.txt; do
  for mode in sys new fence; do
    n=$((n + 1))
    case $mode in
      sys)   cmd="/home/user/proj/bench $f" ;;
      new)   cmd="ns new /home/user/proj/bench $f" ;;
      fence) cmd="ns -p task PROJECT=/home/user/proj TASK=t1 -- /home/user/proj/bench $f" ;;
    esac
    tk "echo == $mode $f; $cmd; echo done-$n\\n"; upto "done-$n"
  done
done
printf 'quit\n' | socat - "UNIX-CONNECT:$B/mon" >/dev/null 2>&1 || true
wait $q || true
tr -d "\r" < "$B/log" | grep -a "^== \|^bench: \(open\|stat\|spawn\|a system call\|an IPC\)\|denied\|cannot"
