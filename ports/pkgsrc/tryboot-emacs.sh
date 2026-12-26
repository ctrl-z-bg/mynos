#!/bin/sh
# In the mynos-test container, from the x86-64 tree (/mynos): MyNOX on the
# Emacs disk; Emacs from its package tried at the console.
set -u
log=/t/try-emacs/serial.txt; mon=/t/try-emacs/mon; : > $log; rm -f $mon
MEM=1024 VIRTIO=1 DISK=/t/try-emacs/disk.img tools/run-qemu.sh mynos-runtime/ocamlrun \
  services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
  -- -display none -serial null -serial "file:$log" -monitor "unix:$mon,server,nowait" &
q=$!
i=0; while [ $i -lt 240 ] && ! grep -aq "init: started /bin/sh" $log; do kill -0 $q 2>/dev/null || { echo "QEMU stopped"; exit 1; }; sleep 1; i=$((i+1)); done
echo "booted after $i s"; sleep 20
say() {  # COMMAND AWAITED [SECONDS]
  tools/type-keys.py $mon "$1"
  i=0; while [ $i -lt ${3:-120} ] && ! grep -aq "$2" $log; do sleep 1; i=$((i+1)); done
  echo "($i s) $2"
}
L=/usr/local/libexec/emacs/30.2/x86_64-pc-linux-musl
say "t0=\$(date +%s); emacs --batch --eval '(princ (format \"try-emacs-%s-%d-\" emacs-version (* 6 7)))' 2>&1 | head -c 300; echo \$((\$(date +%s)-t0))s\\n" 'try-emacs-[0-9]' 300
say "emacs -nw /home/user/nota.txt\\n" 'xxxxxx-never' 15
printf 'screendump /t/try-emacs/emacs1.ppm\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
say "ciao da Emacs su MyNOX{ret}(+ 6 7){ctrl-x}{ctrl-e}" 'xxxxxx-never' 5
printf 'screendump /t/try-emacs/emacs2.ppm\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
say "{ctrl-x}{ctrl-s}" 'xxxxxx-never' 4
say "{ctrl-x}{ctrl-c}" 'xxxxxx-never' 4
say "echo try-file-\$(head -1 nota.txt | tr ' ' -)\\n" 'try-file-[^$]' 30
printf 'quit\n' | socat - UNIX-CONNECT:$mon >/dev/null 2>&1
wait $q 2>/dev/null
grep -a "try-" $log | grep -v "echo try-\|princ (format" | tr -d '\r' | cut -c1-300
