#!/bin/sh
# pjdfstest in MyNOX (ports/pjdfstest/build.sh x86_64 and
# tools/build-mynox.sh first): on an ext2 disk in /home/user/pjd; run.sh
# typed at MyNOX's console and run as the system's by sudo (MyNOX's console is
# the first user's), on ext2 (/var/pjdw) then tmpfs (/tmp/pjdw); a line for
# each test file on the console ("pjd: FS FILE ok N not-ok M"), the failed
# ones in /var/pjd-FS.txt, copied out.
#
# Usage: ports/posixtest/test.sh       (x86-64 only, MyNOX's; LIMIT seconds
#        for the whole run, 10800; KVM where /dev/kvm can be used)
# The results: build/pjdfstest-test-x86_64/results.txt and
# fails-EXT2.txt, fails-TMPFS.txt, and the summaries.
set -eu
cd "$(dirname "$0")/../.."
root=$PWD; arch=x86_64; tree=$root/build/$arch/tree
w=build/pjdfstest-$arch; t=build/pjdfstest-test-$arch
[ -f $tree/systems/mynox/ramdisk.dsk ] || { echo "test.sh: tools/build-mynox.sh first" >&2; exit 1; }
[ -x $w/pjdfstest ] || { echo "test.sh: ports/pjdfstest/build.sh first" >&2; exit 1; }
rm -rf $t; mkdir -p $t/from/home/user/pjd
cp -a $w/pjdfstest $w/run.sh $w/tests $t/from/home/user/pjd/
kvm=; [ -r /dev/kvm ] && [ -w /dev/kvm ] && kvm="--device /dev/kvm --group-add keep-groups"
git ls-files -z tools | rsync -a --from0 --files-from=- ./ "$tree/"
podman run --rm --platform linux/amd64 $kvm -e ARCH=$arch -e LIMIT="${LIMIT:-10800}" -e KVM=${kvm:+1} \
    -v "$tree:/mynos:Z" -v "$root/$t:/t:Z" -v "$root/ports/pjdfstest:/p:ro" -w /mynos \
    mynos-test sh /p/inside.sh
grep -a "^pjd-summary:" $t/serial.txt | tr -d '\r'
