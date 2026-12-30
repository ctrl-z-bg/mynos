#!/bin/sh
# The three builds at once, then the three suites at once, in this tree: for
# a large machine (tools/remote-suite.sh starts it there). About 16 of its
# processors' worth; on a PC run one suite at a time instead
# (tools/run-tests-all.sh).
#
# Usage: tools/remote-round.sh LOGS [ARCH...]    LANES="a k" for some lanes only
# LOGS/round.txt says how it goes; its last line begins with "finished".
set -u
cd "$(dirname "$0")/.." || exit 1
L=$1; shift
[ $# -gt 0 ] || set -- i386 x86_64 aarch64
mkdir -p "$L" tmp
r=$L/round.txt
echo "$(git log -1 --format=%h) $(tools/version.sh) start $(date +%T) load $(cut -d' ' -f1-3 /proc/loadavg)" > "$r"
one() {   # NAME COMMAND...
    n=$1; shift; s=$(date +%s)
    nice -n 5 "$@" > "$L/$n.log" 2>&1
    echo "$n exit $? $(($(date +%s) - s)) s" >> "$r"
}
# (each build writes VERSION in the sources: the same)
for a in "$@"; do
    case $a in i386) b=all ;; *) b=$a ;; esac
    one "build-$a" "tools/build-$b.sh" &
done
wait
if grep -q '^build.* exit [1-9]' "$r"; then echo "finished: a build failed" >> "$r"; exit 1; fi
# MyNOX's image, where its BusyBox is built (ports/busybox/build.sh ARCH):
# x86-64's comes with its build, the other two here, one after the other (the
# ports' downloaded sources are one folder for all). Its checks run only
# where the image is: said, or they are missed in silence, as in next's
# rounds of 2026-12-25
for a in "$@"; do
    case $a in i386) t=. ;; *) t=build/$a/tree ;; esac
    [ $a = x86_64 ] || [ ! -x build/busybox-$a/busybox ] || one "mynox-$a" tools/build-mynox.sh $a
    [ -f $t/systems/mynox/ramdisk.dsk ] ||
        echo "$a: MyNOX NOT BUILT here, not checked (ports/busybox, tcc, make, curl, git, mynox-x: build.sh $a)" >> "$r"
done
if grep -q '^mynox.* exit [1-9]' "$r"; then echo "finished: MyNOX's build failed" >> "$r"; exit 1; fi
for a in "$@"; do
    case $a in i386) t=tmp ;; *) t=build/$a/tree/tmp ;; esac
    rm -f "tmp/tests-$a.log" "$t/screens-gui.tgz"
    # (a PC's with KVM where there is one: the i386's numbers need it
    # (run-tests-all.sh); x86-64's but on the ext2 disk, emulated, slower and in
    # another order: a race found there was a true one more than once, and who
    # has no KVM runs it so. Cesare, 2026-12-27)
    kvm=
    case $a${EXT2DISK:+-ext2} in
        i386*|x86_64) if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then kvm=1; echo "$a: with KVM" >> "$r"
                      else echo "$a: WITHOUT KVM, none here" >> "$r"; fi ;;
        x86_64-ext2) echo "$a: emulated, without KVM (the ext2 disk's)" >> "$r" ;;
    esac
    { one "suite-$a" env KVM="$kvm" tools/run-tests-all.sh "$a"
      cp "tmp/tests-$a.log" "$L/"
      [ ! -f "$t/screens-gui.tgz" ] || cp "$t/screens-gui.tgz" "$L/screens-gui-$a.tgz"
      echo "$a: $(grep -ac '^ok ' "tmp/tests-$a.log") ok, $(grep -ac '^FAIL' "tmp/tests-$a.log") FAIL" >> "$r"; } &
done
wait
echo "finished $(date +%T)" >> "$r"
