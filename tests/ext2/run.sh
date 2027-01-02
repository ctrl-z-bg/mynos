#!/bin/sh
# run.sh PART: a boot of the ext2 test and what the host says of it; the lines
# "ext2: ... ok" or "FAIL". PART:
#   1k, 2k, 4k     that image, served from the RAM disk: each file as in the
#                  folder it was made from
#   disk           the 4k image through the machine's disk driver
#   refuse         old (revision 0: read), dirty (not left clean: checked at the
#                  start, and written), wrong (nor that, and with a block of two
#                  files: read only), ext4 and journal (refused)
#   stick          the mix image on a USB stick, in the whole system
#   write[N]       operations at random on the machine's disk (blocks of 1, 2
#                  or 4 KB by N), judged by e2fsck and debugfs (judge.py). The
#                  disk is not left clean before, with blocks marked and of
#                  nobody and wrong counts: ext2fs puts it right first
#   many           a folder of 1500 names (NAMES; 500 emulated) changed in every
#                  way there is, its index in memory compared with it (mynos-h57l)
#   held           the same, and the host holds one write for 12 s: the driver
#                  waits (mynos-mii0)
#   save, savefat  module Save on a disk that fills, ext2 and FAT, and in /tmp
#   cutsfat        FAT, the disk as it was after every one of the writes (fatcuts.py)
#   shaky          ext2 and FAT on disks that refuse some writes, all from one on,
#                  or a sector (shaky.py)
#   system         the whole system on an ext2 disk, /boot beside it (system.py)
#   unread         the 4k image, a folder of it on a sector that cannot be read:
#                  an error, not an empty folder
#   names, namesfat  ext2's and FAT's entries with names that lead elsewhere
#                  (empty, "..", with / or a NUL: names.py): not shown, and a walk ends
#                  (and folders that are, again, one they are in: not entered);
#                  namesexfat: such folders on exFAT
#   posix          tests/posix on it
#   links          dates, permissions and links on it (links.c)
#   programs       ls -l, cp -r, mv, touch -d, ln, chmod, stat, find... on it and in
#                  /tmp (programs.sh), line by line as programs.out
#   fence          a confined program does not get out by links
#   cuts[N]        the disk as it was after any of its writes: a machine that
#                  stops there (judge.py)
#   broken[N]      forty images broken at random, from the N-th hundred
#   check[N]       ext2fs's own check, on the host: hundreds of images broken
#                  at random, from the N-th thousand (checkbroken.py)
# ARCH, KVM: as tools/run-qemu.sh; OUT: where the log goes (else removed)
set -eu
cd "$(dirname "$0")/../.."
case $1 in check*)
    for i in 1k 2k 4k mix; do tests/ext2/checkbroken.py tests/ext2/$i.img ${1#check}000 ${COUNT:-400} & done; wait; exit 0 ;;
system) python3 tests/ext2/system.py; exit 0 ;;
cutsfat) python3 tests/ext2/fatcuts.py fat16 1
    # (a FAT32's image is longer than a string may be on the i386)
    [ "${ARCH:-i386}" = i386 ] || python3 tests/ext2/fatcuts.py fat32 2; exit 0 ;;
shaky)
    for i in "ext2 900 9" "ext2 700 0" "ext2 bad 1" "fat16 425 9" "fat16 1301 9 6" "fat16 700 0" "fat16 bad 1" "fat32 560 9"; do echo "$i"; done |
        xargs -P 3 -I{} sh -c 'python3 tests/ext2/shaky.py {}'; exit 0 ;;
esac
part=$1 t=tests/ext2 disk= root=$PWD PATH=$PATH:/usr/sbin:/sbin
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
case $part in
    1k|2k|4k) plan="image:$part" images=$part ;;
    disk) images=; disk=$out/disk.img; cp $t/4k.img "$disk"
          if [ "${ARCH:-i386}" = aarch64 ] || [ -n "${VIRTIO:-}" ]; then plan=disk:vblk0:vblkd; else plan=disk:ata0:ata; fi ;;
    unread) images=; disk=$out/disk.img; cp $t/4k.img "$disk"; dev=ata0 drv=ata
          { [ "${ARCH:-i386}" = aarch64 ] || [ -n "${VIRTIO:-}" ]; } && dev=vblk0 drv=vblkd
          bad=$(debugfs -R 'bmap /many 0' "$disk" 2> /dev/null); plan="disk:$dev:$drv"
          printf '[inject-error]\nevent = "read_aio"\nerrno = "5"\nonce = "off"\nsector = "%s"\n' $((bad * 8)) > "$out/bad"; export BLKDEBUG="$out/bad" ;;
    stick) plan= images=; cp $t/mix.img "$out/stick.img"; cp tests/fat/fat16.img "$out/disk.img"; disk=$out/disk.img ;;
    names|namesfat|namesexfat|posix|links|fence|programs|many|write*|cuts*|held*|savefat|save)
        n=${part#write}; n=${n#namesfat}; n=${n#namesexfat}; n=${n#names}; n=${n#held}; n=${n#savefat}; n=${n#save}; n=${n#cuts}; n=${n#posix}; n=${n#links}; n=${n#fence}; n=${n#programs}; n=${n#many}; n=${n:-1}; bs=$((1024 << (n % 3)))
        dev=ata0 drv=ata; { [ "${ARCH:-i386}" = aarch64 ] || [ -n "${VIRTIO:-}" ]; } && dev=vblk0 drv=vblkd
        first=ops.byte images=; disk=$out/disk.img
        case $part in
            held*) mke2fs -q -F -t ext2 -b $bs "$disk" 40M; plan="write $n ${OPS:-300} $drv $dev"; export BLKDEBUG=; hold=ide0-hd0; [ $dev = vblk0 ] && hold=vd ;;
            names) python3 $t/names.py ext2 "$disk" > "$out/want"; plan="read $drv $dev ext2fs.byte" ;;
            namesfat) python3 $t/names.py fat "$disk" > "$out/want"; plan="read $drv $dev fatfs.byte"; work="fatfs.byte=$root/services/fatfs/fatfs.byte" ;;
            namesexfat) python3 $t/names.py exfat "$disk" > "$out/want"; plan="read $drv $dev exfatfs.byte"; work="exfatfs.byte=$root/services/exfat/exfatfs.byte" ;;
            save) mke2fs -q -F -t ext2 -b 1024 "$disk" 4M; plan="save ext2fs.byte $drv $dev" ;;
            savefat) mkfs.fat -C -F 16 -s 1 "$disk" 4600 > /dev/null; plan="save fatfs.byte $drv $dev"; work="fatfs.byte=$root/services/fatfs/fatfs.byte" ;;
            write*) mke2fs -q -F -t ext2 -b $bs -g $((bs == 1024 ? 4096 : 8192)) "$disk" 40M
                    printf 'setb 3000 40\nsif <11> links_count 7\nset_super_value free_blocks_count 99\nset_super_value state 0\n' | debugfs -w -f - "$disk" > /dev/null 2>&1
                    e2fsck -fn "$disk" > /dev/null 2>&1 && { echo "ext2: the disk to put right is right: FAIL"; exit 0; }
                    plan="write $n ${OPS:-1200} $drv $dev" ;;
            many) mke2fs -q -F -t ext2 -b 1024 -N 12000 "$disk" 24M; plan="many 0 ${NAMES:-$([ -n "${KVM:-}" ] && echo 1500 || echo 500)} $drv $dev" ;;
            posix) mke2fs -q -F -t ext2 -b 1024 "$disk" 32M; plan="posix $drv $dev"
                   work="posix=$root/tests/posix/posix pagerd.byte=$root/services/pager/pagerd.byte bin/sh.byte=$root/sh/sh.byte" ;;
            fence) mke2fs -q -F -t ext2 -b 1024 "$disk" 32M; plan="fence $drv $dev"
                   printf 'memrofs / ro\nbind /mnt/%s/in /p\nbind /mnt/%s/ro /r ro\nbind /tmp/in /q\nbind /tmp/ro /s ro\nservice mount pager console\n' $dev $dev > "$out/profile"
                   work="etc/profiles/fence=$out/profile pagerd.byte=$root/services/pager/pagerd.byte" ;;
            programs) mke2fs -q -F -t ext2 -b 1024 "$disk" 32M; plan="programs $drv $dev"; work="bin/sh.byte=$root/sh/sh.byte programs.sh=$root/$t/programs.sh"
                   echo '#!/bin/utils.byte' > "$out/utils"; work="$work bin/utils.byte=$root/$t/utils.byte"
                   for i in ln chmod stat find du tree grep; do work="$work bin/$i=$out/utils"; done ;;
            links) mke2fs -q -F -t ext2 -b 1024 "$disk" 32M; plan="links $drv $dev"
                   work="links=$root/tests/ext2/links" ;;
            cuts*) mke2fs -q -F -t ext2 -b $bs "$out/work.img" 12M; truncate -s 400M "$disk"; plan="cuts $n ${OPS:-300} $drv $dev"
                   work="img/work=$out/work.img" ;;
        esac ;;
    refuse) plan="image:old image:dirty image:wrong image:ext4 image:journal" images="old dirty wrong ext4 journal" ;;
    broken*) plan="broken:mix:${part#broken}00:40" images=mix ;;
    *) echo "run.sh: no part $part" >&2; exit 2 ;;
esac
echo "$plan" > "$out/plan"
( cd "$out" && "$root/services/fs/memrofs/tool/createDisk" init.byte="$root/$t/${first:-init.byte}" ocamlrun="$root/$t/ocamlrun" \
    vblkd="$root/$t/vblkd" ata.byte="$root/services/ata/ata.byte" ext2fs.byte="$root/services/ext2/ext2fs.byte" \
    mountd="$root/services/mount/mountd" etc/fstab="$root/$t/fstab" tmpfs.byte="$root/services/tmpfs/tmpfs.byte" plan ${work:-} \
    $(for i in $images; do echo "img/$i=$root/$t/$i.img"; done) > /dev/null )
log=$out/log; : > "$log"
[ -n "$disk" ] && export DISK="$disk"
if [ $part = stick ]; then
    # the system's fatfs sees the stick, and starts ext2fs on it (the PC's
    # keyboard is its own; AArch64's virt has a USB one)
    if [ "${ARCH:-i386}" = aarch64 ]; then export USB=1; usb='-device usb-storage,bus=xhci.0,port=3,drive=st'; else usb='-device pci-ohci,id=oh -device usb-storage,bus=oh.0,drive=st'; fi
    MEM=${MEM:-288} timeout "${LIMIT:-240}" tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
        services/registry/registry services/fs/memrofs/memrofsd system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$log" -monitor "unix:$out/mon,server,nowait" \
           -drive "if=none,id=st,file=$out/stick.img,format=raw" $usb > "$out/qemu" 2>&1 & q=$!
    i=0
    while [ $i -lt 200 ] && kill -0 $q 2>/dev/null &&
          ! { grep -aq 'ext2-usb0 mounted at /mnt/usb0' "$log" && grep -aq 'mynos:/' "$log"; }; do sleep 1; i=$((i + 1)); done
    sleep 2
    tools/type-keys.py "$out/mon" 'cat /mnt/usb0/sub/deeper/h9; echo from MyNOS > /mnt/usb0/y; mv /mnt/usb0/y /mnt/usb0/sub/z; echo ext2: ended\n'
    i=0
    while [ $i -lt 60 ] && ! grep -aq '^ext2: ended' "$log"; do sleep 1; i=$((i + 1)); done
    sleep 6                                 # (two quiet seconds: it says that it is clean)
else
MEM=${MEM:-256} timeout "${LIMIT:-240}" tools/run-qemu.sh "$(tools/ocamlrun-path.sh)" \
    services/registry/registry services/fs/memrofs/memrofsd "$out/ramdisk.dsk" \
    -- -display none -serial null -serial "file:$log" ${hold:+-monitor "unix:$out/mon,server,nowait"} > "$out/qemu" 2>&1 & q=$!
if [ -n "${hold:-}" ]; then
    i=0; while [ $i -lt 600 ] && kill -0 $q 2>/dev/null && ! grep -aq 'mounted at' "$log"; do sleep 0.1; i=$((i + 1)); done
    sleep 2
    tell() { printf 'qemu-io %s "%s"\n' $hold "$1" | socat -t 1 - "UNIX-CONNECT:$out/mon" >> "$out/told" 2>&1 || true; }
    tell "break write_aio A"; sleep 12; tell "resume A"
fi
while kill -0 $q 2>/dev/null && ! grep -aq '^ext2: ended\|^ops: ended\|PANIC\|^process 1 ' "$log"; do sleep 0.3; done
fi
quiet=$(($(date +%s) - $(stat -c %Y "$log")))
kill $q 2>/dev/null || true; wait $q 2>/dev/null || true
[ -n "${OUT:-}" ] && cp "$log" "$OUT"
say() { echo "ext2: $1 $2"; }
# (cut off at the limit: where it was, and how long it had said nothing: still at work, or stopped)
grep -aq '^ext2: ended\|^ops: ended' "$log" ||
    say "$part: the boot came to its end" "FAIL (${LIMIT:-240} s at most; the last line, $quiet s before: $(tr -d '\r' < "$log" | tail -n 1))"
# (EXT2FS_CHECK, ops.ml: an index that is not what the directory is)
grep -aq '^ext2fs: CHECK' "$log" && say "$part: $(grep -a '^ext2fs: CHECK' "$log" | tr -d '\r' | head -n 1)" FAIL
case $part in
    1k|2k|4k|disk)
        name=$part k=$part; [ $part = disk ] && { name=$(echo $plan | cut -d: -f2); k=4k; }
        tr -d '\r' < "$log" | sed -n "s/^ext2 $name: //p" | LC_ALL=C sort > "$out/found"
        if cmp -s "$out/found" $t/tree-$k.list; then say "$part: $(grep -c . "$out/found") files and folders as they were made," ok
        else say "$part: files and folders as they were made" FAIL; diff "$out/found" $t/tree-$k.list | head -8; fi
        grep -a "^ext2: $name: read in" "$log" || true ;;
    unread) grep -a '^ext2: .*: FAIL .*I/O error' "$log" > /dev/null && say "a folder that cannot be read is an error, not empty:" ok ||
            { say "a folder that cannot be read is an error, not empty:" FAIL; grep -a '^ext2: ' "$log" | tail -n 3; } ;;
    stick)
        tr -d '\r' < "$log" > "$out/said"
        grep -aqx 'words on a stick' "$out/said" && say "a USB stick at /mnt/usb0 by itself, a file read:" ok || say "a USB stick at /mnt/usb0 by itself, a file read:" FAIL
        [ "$(debugfs -R 'cat /sub/z' "$out/stick.img" 2>/dev/null)" = "from MyNOS" ] && e2fsck -fn "$out/stick.img" > "$out/fsck" 2>&1 &&
            ! grep -q 'not cleanly' "$out/fsck" && say "the stick written, and left clean:" ok || say "the stick written, and left clean:" FAIL ;;
    names*) tr -d '\r' < "$log" | sed -n 's/^model: //p' | LC_ALL=C sort > "$out/found"
        if cmp -s "$out/found" "$out/want"; then say "$part: names that lead elsewhere not shown, the $(grep -c . "$out/want") others there:" ok
        else say "$part: names that lead elsewhere not shown:" FAIL; grep -a '^ops: FAIL' "$log" || true; diff "$out/found" "$out/want" | head -n 12; fi ;;
    posix) tr -d '\r' < "$log" | grep -a '^posix: .*FAIL\|^posix: .*checks passed' | sed 's/^posix: /ext2: posix: /'
        $t/judge.py left "$disk" ;;
    programs)
        for i in "/mnt/" /tmp; do
            tr -d '\r' < "$log" | sed -n "\\|^programs: in $i|,/^programs: ended/p" | sed "1d;/^process [0-9]* exited/d;/^ata: /d" > "$out/said"
            if cmp -s "$out/said" $t/programs.out; then say "programs: ls -l, cp -r, ln and the others, in $i:" ok
            else say "programs: ls -l, cp -r, ln and the others, in $i:" FAIL; diff "$out/said" $t/programs.out | head -n 20; fi
        done
        e2fsck -fn "$disk" > "$out/fsck" 2>&1 && say "programs: e2fsck finds nothing wrong:" ok || say "programs: e2fsck finds nothing wrong:" FAIL ;;
    fence) tr -d '\r' < "$log" | grep -a '^ops: fence: .*FAIL' | sed 's/^ops: /ext2: /' || true
        n=$(tr -d '\r' < "$log" | grep -ac '^ops: fence: .*: ok$'); [ "$n" = 64 ] && ! grep -aq '^ops: fence: .*FAIL' "$log" && say "fence: $n checks:" ok || say "fence: $n checks:" FAIL ;;
    links) debugfs -R 'stat /last' "$disk" 2>/dev/null > "$out/last"
        grep -q 'Mode:  0751' "$out/last" && grep -q 'User:  1234   Group: 70000' "$out/last" && grep -q 'atime: 0x4190ab00' "$out/last" &&
            grep -q 'mtime: 0x47868c00' "$out/last" && say "links: mode, owner, dates as debugfs reads them:" ok ||
            { say "links: mode, owner, dates as debugfs reads them:" FAIL; cat "$out/last"; }
        tr -d '\r' < "$log" | grep -a '^links: .*FAIL\|^links: .*checks passed' | sed 's/^links: /ext2: links: /; s|links: /mnt/[a-z0-9]*: all|links: all|'
        e2fsck -fn "$disk" > "$out/fsck" 2>&1 && ! grep -q 'not cleanly' "$out/fsck" && say "links: e2fsck finds nothing wrong:" ok ||
            { say "links: e2fsck finds nothing wrong:" FAIL; head -n 20 "$out/fsck"; } ;;
    write*) tr -d '\r' < "$log" | grep -a '^ops: .*[0-9] operations\|^ops: FAIL' | sed 's/^ops: /ext2: written: /' | head -n 12
        grep -a '^ext2fs: .*: it was not left clean: checked in .*40 blocks of nobody freed' "$log" && say "written on a disk put right at the start:" ok || say "written on a disk put right at the start:" FAIL
        tr -d '\r' < "$log" > "$out/said"; $t/judge.py write "$out/said" "$disk" ;;
    many) tr -d '\r' < "$log" | grep -a '^ops: many: \|^ops: .*[0-9] operations\|^ops: FAIL' | sed 's/^ops: many: /ext2: many: /; s/^ops: /ext2: many: /' | head -n 20
        tr -d '\r' < "$log" > "$out/said"; $t/judge.py write "$out/said" "$disk" | sed 's/^ext2: written/ext2: many/' ;;
    held*) tr -d '\r' < "$log" | grep -a '^ops: .*[0-9] operations\|^ops: FAIL' | sed 's/^ops: /ext2: held: /' | head -n 12
        grep -q 'Could not resume' "$out/told" && say "held: a write was:" FAIL || say "held: a write was:" ok
        tr -d '\r' < "$log" > "$out/said"; $t/judge.py write "$out/said" "$disk" | sed 's/^ext2: written/ext2: held/' ;;
    save*) tr -d '\r' < "$log" | grep -a '^ops: .*FAIL' | sed 's/^ops: /ext2: /' || true
        n=$(tr -d '\r' < "$log" | grep -ac '^ops: save: .*: ok$'); want=15; [ $part = savefat ] && want=12
        [ "$n" = $want ] && say "$part: $n checks:" ok || say "$part: $n checks, not $want:" FAIL ;;
    cuts*) tr -d '\r' < "$log" | grep -a '^ops: .*[0-9] operations\|^ops: FAIL' | sed 's/^ops: /ext2: cuts: /' | head -n 12
        $t/judge.py cuts "$out/work.img" "$disk" ${POINTS:-200} ;;
    refuse)
        grep -aq '^ext2 old: F a.txt 6 ' "$log" && say "a disk of revision 0 read:" ok || say "a disk of revision 0 read:" FAIL
        grep -aq '^ext2 dirty: F a.txt 6 ' "$log" && grep -aq '^ext2fs: dirty: it was not left clean: checked in ' "$log" && grep -aq '^ext2: dirty: written' "$log" &&
            say "a disk not left clean checked, and written:" ok || say "a disk not left clean checked, and written:" FAIL
        grep -aq '^ext2 wrong: F sub/f3 30000 ' "$log" && grep -a "^ext2fs: wrong: .*is somebody else's too" "$log" && grep -aq '^ext2: wrong: not written: .*ead-only' "$log" &&
            say "one with a block of two files read, and not written:" ok || say "one with a block of two files read, and not written:" FAIL
        for i in ext4 journal; do
            grep -aq "^ext2: $i: not mounted" "$log" && grep -a "^ext2fs: $i: it has what" "$log" && say "$i refused:" ok || say "$i refused:" FAIL
        done ;;
    broken*) grep -a '^ext2: broken\|FAIL' "$log" ;;
esac
