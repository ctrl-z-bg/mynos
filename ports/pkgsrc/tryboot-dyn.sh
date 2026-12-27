#!/bin/sh
# tryboot.sh on the shared run's disk (trydisk-dyn.sh), and a start timed:
# 200 of Lua and of git, dynamic and static. In the mynos-test container, from the x86-64 tree (/mynos): MyNOX on the
# trial's disk (/t/try-dyn/disk.img); the packages tried at its console.
set -u
log=/t/try-dyn/serial.txt; mon=/t/try-dyn/mon; : > $log; rm -f $mon
MEM=512 VIRTIO=1 NET=1 DISK=/t/try-dyn/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 240 ] && ! grep -aq "init: started /bin/sh" $log; do kill -0 $q 2>/dev/null || { echo "QEMU stopped"; exit 1; }; sleep 1; i=$((i+1)); done
echo "booted after $i s"; sleep 20
say() {  # COMMAND AWAITED [SECONDS]
  tools/type-keys.py $mon "$1\\n"
  i=0; while [ $i -lt ${3:-120} ] && ! grep -aq "$2" $log; do sleep 1; i=$((i+1)); done
}
say 'lua5.4 -e "print(\"try-lua-\" .. 6*7 .. \"-\" .. _VERSION:gsub(\" \",\"\"))"' 'try-lua-[0-9]'
say 'echo try-less-$(less --version | head -1 | tr " " -)' 'try-less-[^$]'
say 'echo try-git-$(git --version | tr " " -)' 'try-git-[^$]'
say 'cd /home/user; git init -q r; cd r; echo one > f; git add f; git -c user.name=M -c user.email=m@l commit -qm one; seq 1 300 > g; git add g; git -c user.name=M -c user.email=m@l commit -qm two; echo try-commit-$(git rev-list --count HEAD)-$(git cat-file -p HEAD:g | wc -l)-$(git fsck 2>&1 | wc -l)' 'try-commit-[0-9-]' 300
say 'cd /home/user; GIT_SSL_CAINFO=/share/cacert.pem git ls-remote https://github.com/git/git HEAD > ls.txt 2> lserr.txt; echo try-https-$?-$(wc -c < ls.txt); head -c 300 lserr.txt' 'try-https-[0-9]' 300
for p in lua5.4 lua-static; do
  say "cd /home/user; time sh -c 'i=0; while [ \$i -lt 200 ]; do $p -e \"\" ; i=\$((i+1)); done' 2> t-$p.txt; echo try-time-$p \$(cat t-$p.txt)" "try-time-$p [^$]" 300
done
for p in git gitstatic; do
  say "cd /home/user; time sh -c 'i=0; while [ \$i -lt 200 ]; do $p --version > /dev/null; i=\$((i+1)); done' 2> t-$p.txt; echo try-time-$p \$(cat t-$p.txt)" "try-time-$p [^$]" 300
done
say 'echo try-free-$(free | tr -s " " - | head -c 200)' 'try-free-[^$]'
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-" $log | grep -v "echo try-\|print(" | tr -d '\r'
