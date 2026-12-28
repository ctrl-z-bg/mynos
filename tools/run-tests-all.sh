#!/bin/sh
# The test suite of every architecture at once: i386 in the sources,
# x86_64 in build/x86_64/tree (tools/build-x86_64.sh), aarch64 (asked for:
# emulated, it is slow and loads the machine) in build/aarch64/tree
# (tools/build-aarch64.sh), each in a test
# container (tools/containers/test) with a network of its own, so that
# their host ports do not meet. Build both first (tools/build-all.sh,
# tools/build-x86_64.sh). Each suite's output goes to tmp/tests-ARCH.log;
# a summary is printed at the end; exit status 0 if all passed.
#
# Two at once load a machine of 16 processors enough for checks with a time
# limit to fail (2026-12-24): before a merge into main, one ARCH a call.
#
# Usage: tools/run-tests-all.sh [ARCH...]     (default: i386 x86_64;
#                                             also aarch64)
# Environment: KVM=1, i386 and x86_64 on the host's processor (it needs /dev/kvm);
#   LANES, WAIT, SMP, KEEP, EXT2DISK, USERS_AT_ONCE as for tools/run-tests.sh; SHOTS=DIR
# keeps the screens, DIR relative to the tree the suite runs in (the
# worktree for i386, build/ARCH/tree for the others)
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mkdir -p tmp
[ $# -gt 0 ] || set -- i386 x86_64

# the 64-bit tree gets the scripts as they are now (the tracked files of
# tools/), not a new VERSION: its build keeps the one it was built with
for a in x86_64 aarch64; do
    case " $* " in *" $a "*)
        git ls-files -z tools | rsync -a --from0 --files-from=- ./ build/$a/tree/ ;;
    esac
done

suite() {   # ARCH
    case $1 in
        i386) dir=$root ;;
        x86_64|aarch64) dir=$root/build/$1/tree ;;
        *) echo "run-tests-all.sh: no architecture $1" >&2; return 2 ;;
    esac
    # (KVM=1: a PC's machines on the host's own processor, /dev/kvm given to
    # the container. QEMU's emulation writes part of an 80-bit number that
    # crosses a page into another page, mynos-tslc: an i386 program's numbers
    # there become nan)
    kvm=
    if [ "$1" != aarch64 ] && [ -n "${KVM:-}" ]; then
        kvm="--device /dev/kvm --group-add keep-groups -e KVM=1"
    fi
    # (the tests' ports, 47000 to 47999, are in the range that Linux gives to
    # any connection: one of theirs held one, and a QEMU that wanted it ended
    # at once. Kept for the tests)
    podman run --rm --platform linux/amd64 -v "$dir:/mynos:Z" -w /mynos \
        --sysctl net.ipv4.ip_local_reserved_ports=47000-47999 \
        -e ARCH="$1" ${LANES:+-e LANES="$LANES"} ${USERS_AT_ONCE:+-e USERS_AT_ONCE="$USERS_AT_ONCE"} ${EXT2DISK:+-e EXT2DISK="$EXT2DISK"} ${WAIT:+-e WAIT="$WAIT"} ${SMP:+-e SMP="$SMP"} ${DEVICES:+-e DEVICES="$DEVICES"} \
        ${SHOTS:+-e SHOTS="$SHOTS"} ${KEEP:+-e KEEP="$KEEP"} \
        $kvm \
        mynos-test tools/run-tests.sh > "tmp/tests-$1.log" 2>&1
}

start=$(date +%s)
pids=
for a in "$@"; do suite "$a" & pids="$pids $a:$!"; done
fail=0
for p in $pids; do
    a=${p%%:*}
    if wait "${p#*:}"; then status=passed; else status=FAILED; fail=1; fi
    log=tmp/tests-$a.log
    printf '%-7s %s: %s checks ok, %s failed; the longest lane %s s (%s)\n' "$a" "$status" \
        "$(grep -ac '^ok' "$log")" "$(grep -ac '^FAIL' "$log")" \
        "$(sed -n 's/^time  [a-z] (lane) *\([0-9]*\) s$/\1/p' "$log" | sort -n | tail -1)" "$log"
    grep -a '^FAIL' "$log" | head -20 | sed "s/^/  $a: /"
done
echo "run-tests-all.sh: $(($(date +%s) - start)) s in all"
exit $fail
