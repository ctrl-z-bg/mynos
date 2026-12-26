#!/bin/sh
# ports/pjdfstest/test.sh's part in the test container: /mynos MyNOS's
# x86-64 tree (MyNOX built), /t the run's folder (from/: the disk's files).
set -u
mcopy -s -n -i tests/fat/fat16.img ::/* /t/from/ 2>/dev/null || true
tools/ext2-disk.py make /t/disk.img 512 /t/from > /t/disk.log || { cat /t/disk.log; exit 1; }
log=/t/serial.txt; mon=/t/mon; : > $log; rm -f $mon
MEM=1024 VIRTIO=1 DISK=/t/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 240 ] && ! grep -aq "init: started /bin/sh" $log; do sleep 1; i=$((i+1)); done
sleep 10; t0=$(date +%s)
# as the system's (pjdfstest makes files of other users, and becomes them),
# by sudo: MyNOX's console is the first user's (a password first); on ext2
# in /var (others may go through it; /home/user is the user's alone)
tools/type-keys.py $mon 'user password\n'; sleep 3
tools/type-keys.py $mon 'pjd-pw\n'; sleep 1; tools/type-keys.py $mon 'pjd-pw\n'; sleep 5
tools/type-keys.py $mon 'sudo true\n'; sleep 3; tools/type-keys.py $mon 'pjd-pw\n'; sleep 3
tools/type-keys.py $mon 'sudo sh -c "mkdir -p /var/pjdw; sh /home/user/pjd/run.sh /var/pjdw EXT2 /var/pjd-EXT2.txt; sh /home/user/pjd/run.sh /tmp/pjdw TMPFS /var/pjd-TMPFS.txt"\n'
while [ $(( $(date +%s) - t0 )) -lt $LIMIT ] && [ $(grep -ac "^pjd-summary:" $log) -lt 2 ] && kill -0 $q 2>/dev/null; do sleep 10; done
echo "test.sh: $(( $(date +%s) - t0 )) s"
sleep 3; printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "^pjd: " $log | tr -d '\r' > /t/results.txt
for f in EXT2 TMPFS; do tools/ext2-disk.py mcopy -i /t/disk.img ::/var/pjd-$f.txt /t/fails-$f.txt 2>/dev/null || true; done
