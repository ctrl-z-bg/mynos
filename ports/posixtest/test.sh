#!/bin/sh
# The Open POSIX Test Suite in MyNOX (ports/posixtest/build.sh x86_64 and
# tools/build-mynox.sh first): its programs on an ext2 disk in
# /home/user/ops, run.sh typed at MyNOX's console; each test's line on the
# console ("ops: RESULT NAME"), kept from the serial line.
#
# Usage: ports/posixtest/test.sh       (x86-64 only, MyNOX's; LIMIT seconds
#        for the whole run, 14400; ONLY="sigaction mmap": those tests
#        alone; KVM where /dev/kvm can be used)
# The results: build/posixtest-test-x86_64/results.txt, and the summary.
set -eu
cd "$(dirname "$0")/../.."
root=$PWD; arch=x86_64; tree=$root/build/$arch/tree
w=build/posixtest-$arch; t=build/posixtest-test-$arch
[ -f $tree/systems/mynox/ramdisk.dsk ] || { echo "test.sh: tools/build-mynox.sh first" >&2; exit 1; }
[ -n "$(find $w -name '*.run-test' 2>/dev/null | head -1)" ] || { echo "test.sh: ports/posixtest/build.sh first" >&2; exit 1; }
rm -rf $t; mkdir -p $t/from/home/user/ops
(cd $w && find conformance -name '*.run-test' | tar -cf - -T - run.sh) | tar -xf - -C $t/from/home/user/ops
kvm=; [ -r /dev/kvm ] && [ -w /dev/kvm ] && kvm="--device /dev/kvm --group-add keep-groups"
git ls-files -z tools | rsync -a --from0 --files-from=- ./ "$tree/"
podman run --rm --platform linux/amd64 $kvm -e ARCH=$arch -e LIMIT="${LIMIT:-14400}" -e ONLY="${ONLY:-}" -e KVM=${kvm:+1} \
    -v "$tree:/mynos:Z" -v "$root/$t:/t:Z" -v "$root/ports/posixtest:/p:ro" -w /mynos \
    mynos-test sh /p/inside.sh
grep -a "^ops-summary:" $t/serial.txt | tr -d '\r'
