#!/bin/sh
# Boot the whole system headless in QEMU, capture the kernel console (mirrored
# to COM2) and check the expected output. Build first with tools/build-all.sh.
#
# Usage: tools/run-tests.sh            exit status 0 if all checks pass
# The boots run in lanes at once (about 10 minutes in all):
#   a  the first boots: bytecode, effects, the ATA disk, FAT, domains
#   b  the library, files, the kernel stress test, spawning, the console,
#      Ariadne's core, typed IPC between machines (nettools' ipcd)
#   c  without COM2, and restarting again and again; MyNOX, where built
#   d  the graphical session: its windows, the recorder, Files, the Tour
#   e  the network, then the whole system driven by the keyboard, in four
#      parts that boot at once: e the shell, the toplevel and the editors;
#   f  the agent, services, httpd, stdio, the bridge's protocol from the host;
#      g packages, sound and media;
#      h Ctrl-C, fatfs coming back, the disk's reads, the serial terminal,
#      then two machines finding and pairing each other (ipcd)
#   i  the graphical session again: Graphics, keys, resizing, Packages,
#      Text, Studio
#   k  ext2 disks, archives of any size, WireGuard, pkg over SSH, two Game
#      Boys
#   l  two users on one system (tests/users), several tests at a time
#   j  (AArch64) a Raspberry Pi 3: its UART, SD card, screen, power off;
#      a Pi 4: its GIC-400, SD card, power off; the USB (xHCI) on virt
# Environment: WAIT seconds to let the system run (default 10); SHOTS a
# directory where the graphical session's screens are kept; LANES the
# lanes to run (default "a b c d e f g h i k l", and j on AArch64): the checks
# of the others that find nothing say "skip", and do not count;
# USERS_AT_ONCE how many of lane l's tests run at a time (3 to 8, by the
# machine);
# KEEP keeps the temporary files (logs, screens) and says where;
# EXT2DISK=1 the system's disk an ext2 one wherever it is a FAT one (the
# sticks, and lane a's FAT checks, as they are;
# doc/decisions/ext2-system-disk.md): in the test container, which has
# e2fsprogs
set -eu
umask 022        # (the tests' disks take their files' modes from the host: mynos-3kc0)

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
# ARCH=x86_64 or aarch64 from the sources: the suite runs in that
# architecture's tree (its programs, its ocamlrun, its test disks), with
# the scripts as they are now, as tools/run-tests-all.sh does; here it
# took the i386's ocamlrun, which the 64-bit kernel refused, init never
# started and the lane waited without end
case ${ARCH:-i386} in
    x86_64|aarch64)
        if [ -d "build/$ARCH/tree/tools" ]; then
            git ls-files -z tools | rsync -a --from0 --files-from=- ./ "build/$ARCH/tree/"
            cd "build/$ARCH/tree" && exec tools/run-tests.sh "$@"
        fi ;;
esac

# AArch64's archives of modules (run-qemu.sh, 80 MB each) that machines killed
# with their container left behind: 96 GB in four days on a build machine
find tmp -maxdepth 1 -type f -name 'modules-??????' -mmin +60 -delete 2>/dev/null || true

ocamlrun=$(tools/ocamlrun-path.sh)
tomorrow=$(LC_ALL=C date -u -d '+1 day' '+%a %Y-%m-%d')
# the machine: the PC's devices (PS/2 keyboard, COM1, IDE and ata, the
# Sound Blaster, VGA's text screen), or AArch64's virt (virtio only, one
# UART, vblkd): the checks of what the other has not are left out
case ${ARCH:-i386} in
    aarch64) pc= disk_drv=vblkd slow=2 ;;    # (emulated: some waits doubled)
    *)       pc=yes disk_drv=ata slow=1 ;;
esac
# a PC's disk and network card (mynos-hzeq; doc/decisions/virtio.md): virtio's
# with KVM, where each 16-bit word written to an IDE disk is an exit to the host
# (1.2 MB/s), IDE and an NE2000 without; DEVICES=pc or virtio chooses. The checks
# about ata and the NE2000 have them always ("VIRTIO= " before the section, in
# the lanes below): sec_storage, sec_fat, sec_pcdevices, sec_net, some of sec_ext2's.
# The sound card stays a Sound Blaster, as without VIRTIO.
if [ -n "$pc" ] && [ -z "${VIRTIO:-}" ]; then
    case ${DEVICES:-$([ -n "${KVM:-}" ] && echo virtio || echo pc)} in
        virtio) export VIRTIO=1 SOUNDCARD="${SOUNDCARD:-sb16}" ;;
        pc) ;;
        *) echo "run-tests.sh: DEVICES is pc or virtio" >&2; exit 2 ;;
    esac
fi
[ -n "$pc" ] && [ -n "${VIRTIO:-}" ] && disk_drv=vblkd
# the sound card (run-qemu.sh's choice): virtio on AArch64, and on the
# x86-64 with VIRTIO; the Sound Blaster 16 else
vsound=
case ${ARCH:-i386} in
    aarch64) vsound=yes ;;
    x86_64) [ -n "${VIRTIO:-}" ] && vsound=yes ;;
esac
[ -n "${SOUNDCARD:-}" ] && { vsound=; [ "$SOUNDCARD" = virtio ] && vsound=yes; }
# AArch64: a Raspberry Pi 3 too (lane j), if its kernel is built
raspi=
[ "${ARCH:-i386}" = aarch64 ] && [ -f build/aarch64/kernel8.img ] && raspi=yes
lanes_all="a b c d e f g h i k l${raspi:+ j}"
# the host's ports the suite's servers take (net-peer.py's, QEMU's
# forwards: 47000-47999 on 127.0.0.1) free, else no check can be trusted:
# another suite runs here, or a stopped one's servers were left behind and
# answer in place of this one's, which cannot take their ports
# (mynos-8qj0: a files server of a deleted tree, 404 for everything, the
# Packages window's check failed on the i386 only, the 64-bit suites ran
# in containers). A listener only: ports in TIME_WAIT are free (the
# probe's SO_REUSEADDR). PORTS_BUSY_OK=1 runs all the same
if [ -z "${PORTS_BUSY_OK:-}" ]; then
    busy=$(python3 -c '
import socket
busy = []
for p in range(47000, 48000):
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        s.bind(("127.0.0.1", p))
    except OSError:
        busy.append(str(p))
    finally:
        s.close()
print(" ".join(busy))')
    if [ -n "$busy" ]; then
        echo "run-tests.sh: the host's ports $busy are taken: another suite runs here, or a stopped one's servers were left behind (ss -ltnp | grep ':47' says whose); in a container (tools/run-tests-all.sh) a suite has ports of its own. PORTS_BUSY_OK=1 runs all the same" >&2
        exit 2
    fi
fi
tmp=$(mktemp -d)
# (a package's version, its spec's: written here, a check fails at the
# next version of the package)
pkg_version() { sed -n "s/^VERSION=['\"]*\([^'\"]*\).*/\1/p" "packages/$1/spec" 2>/dev/null; }
ariadne_version=$(pkg_version ariadne)
if [ -n "${KEEP:-}" ]; then echo "run-tests.sh: files kept in $tmp" >&2
else trap 'rm -rf "$tmp"' EXIT; fi

# the system's disk in the checks: the images, the service that has it, its
# process; with an ext2 one, mtools' names do the same on it
# (tools/ext2-disk.py), here and in the scripts called
disk16=tests/fat/fat16.img disk32=tests/fat/fat32.img diskemu=tests/emu/emu.img diskpair=tests/fat/fat16.img fs=fatfs fsp=fatfs
if [ -n "${EXT2DISK:-}" ]; then
    [ -n "${MYNOS_TEST_CONTAINER:-}" ] || { echo "run-tests.sh: EXT2DISK=1 only in the test container (tools/run-tests-all.sh)" >&2; exit 2; }
    # (the packages' disk 16 MB larger: an ext2 one has some 4 MB less for
    # files than the FAT one, and Ariadne, the last installed there, needs
    # 24 MB: its archive, its files and its program in /usr/local/bin)
    for i in 16 32 emu; do
        eval "from=\$disk$i"; more=0; [ $i != 32 ] || more=16
        [ ! -f "$from" ] || { tools/ext2-disk.py make "$tmp/ext2-$i.img" $(($(stat -c %s "$from") / 1048576 + more)) "$from"; eval "disk$i=$tmp/ext2-$i.img"; }
    done
    # (the two machines' of lane h 4 MB larger: a 16 MB ext2 has 1 MB of
    # inodes, and their recordings filled the rest)
    [ ! -f tests/fat/fat16.img ] || { diskpair=$tmp/ext2-pair.img; tools/ext2-disk.py make "$diskpair" 20 tests/fat/fat16.img; }
    fs=ext2 fsp=ext2fs
    tools/ext2-disk.py shims "$tmp/shims"; PATH=$tmp/shims:$PATH
fi
export disk16 disk32 diskemu fsp
log=$tmp/log1 log2=$tmp/log2 log3=$tmp/log3 log4=$tmp/log4 log5=$tmp/log5
log6=$tmp/log6 log7=$tmp/log7 log8=$tmp/log8 log9=$tmp/log9 logf=$tmp/logf
logs=$tmp/logs logn=$tmp/logn

# A boot of the whole system has 512 MB (the owner, 2026-12-24), what the
# smallest real machine has, a Pi Zero 2; the bare checks less (MEM=...).
# The boots run in five lanes at once (they share nothing: each its own
# files, monitor sockets and host ports); within a lane, one after the
# other. Each lane appends its logs to its own part of the log, and writes
# the results the checks need to a file; the checks run once all are done.
results="homes_ok pc_disk pc_net pc_off e1k_same e1k_cable virtio_disk virtio_net virtio_gui sound_restart raspi_disk raspi_fb raspi_gui raspi_text raspi_off raspi3ap_disk raspi3ap_fb raspi3ap_gui raspi3ap_text raspi3ap_off raspi4_disk raspi4_off usb_gui usb_spoke disk_reads files_ok net_fetched disk_written fat_checks nocom2 rebooted reboots_ok jobs_ok script_ok saver_ok bgsession_ok filewin_ok gui_ok powered_off gui_hangup pkgwin_ok pkgsearch_ok history_saved kilo_saved edit_saved sh_saved trace_calls trace_json agent_marks serial_same_sh httpd_private httpd_upload httpd_approvals sound_ok edit_utf8 log_shown ws_keys_ok"
save_results() {
    for v in $results; do
        eval "x=\${$v:-}"            # only what the lane found: an empty
        [ -z "$x" ] || printf "%s='%s'\n" "$v" "$x"   # one would hide another's
    done > "$tmp/results-$1"
}

sec_first() {
# (until abi has said its last word, at most 3 x WAIT: a fixed WAIT ended
# it midway on a machine loaded by three suites at once)
: > "$log"
timeout $((3 * ${WAIT:-10})) tools/run-qemu.sh \
    "$ocamlrun" \
    tests/hello/hello.byte \
    services/registry/registry \
    services/fs/memrofs/memrofsd \
    services/keyboard/keyboardd \
    services/serial/seriald \
    "tests/abi/abi one two" \
    tests/ramdisk/ramdisk.dsk \
    -- -display none -serial null -serial "file:$log" &
qemu=$!
i=0
while [ $i -lt $((3 * ${WAIT:-10})) ] &&
      ! grep -aq 'abi: all checks passed\|abi: SOME CHECKS FAILED\|PANIC' "$log" 2>/dev/null; do
    sleep 1; i=$((i + 1))
done
sleep 2                     # (the other modules' last lines)
kill $qemu 2>/dev/null || true
wait $qemu 2>/dev/null || true
}

sec_effects() {
# second boot: effect handlers (OCaml 5 only)
if [ -f tests/effects/effects.byte ]; then
    timeout "${WAIT:-10}" tools/run-qemu.sh "$ocamlrun" tests/effects/effects.byte \
        -- -display none -serial null -serial "file:$log2" || true
    cat "$log2" >> "$part"
fi
}

sec_users() {
# whose a process is (native 52, mynos-t6ra): tests/users/identity makes
# copies of itself two users', and each tries what is the other's
if [ -f tests/users/ramdisk.dsk ]; then
    : > "$tmp/logu"
    timeout $((40 * slow)) tools/run-qemu.sh \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/users/identity tests/users/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logu" &
    qemu=$!
    while kill -0 $qemu 2>/dev/null &&
          ! grep -aqE '^identity: (all checks passed|SOME CHECKS FAILED)' "$tmp/logu" 2>/dev/null; do
        sleep 0.5
    done
    kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$tmp/logu" >> "$part"
fi
}

# the tests of the users (tests/users/NAME.py), the longest first: they are
# taken in this order, several at a time; the lane lasts the first one at least.
# The seconds beside them (i386 with KVM, 2026-12-28; mostly waits: the
# processors are idle) say where a new one goes
users_tests="switch:294 calls:245 window:225 power:212 lock:174 doors:144
    openings:116 video:102 modes:88 two:85 desks:73 first:54 pkghome:45 nodisk:40
    machines:27 convert:25 tasks:24 switches:21"
# (ahciwrite: a SATA disk written only when /etc/drivers/ahciwrite names it,
# mynos-85gq; ahcid is the PC's)
# (atawrite: the same for an IDE disk, ata, mynos-gqdz)
if [ -n "$pc" ]; then users_tests="$users_tests ahciwrite:30 atawrite:30"; fi
# how many at a time: 3, more on a large machine, 8 at most. One is two
# machines (FAT, ext2) of 512 MB or 1 GB each: 12 processors and 4 GB
# free for each. USERS_AT_ONCE=N says it by hand (8 at most: the ports)
users_at_once() {
    n=${USERS_AT_ONCE:-}
    if [ -z "$n" ]; then
        n=$(($(nproc) / 12))
        m=$(($(sed -n 's/^MemAvailable: *\([0-9]*\) kB$/\1/p' /proc/meminfo) / 4194304))
        [ "$m" -ge "$n" ] || n=$m
        [ "$n" -ge 3 ] || n=3
    fi
    [ "$n" -le 8 ] || n=8
    echo "$n"
}

sec_two() {
# two users on one system, through its ssh, each trying what is the other's
# (mynos-t6ra, tests/users/two.py), and what is the system's (doors.py), and
# the users of two machines that trust each other (machines.py): each on a
# FAT disk and on an ext2 one, side by side, users_at_once of them at a time
homes_ok=
if homes=$(tools/check-homes.sh); then homes_ok=yes; else echo "check-homes.sh: $homes" >> "$part"; fi
if [ -d tmp/packages/packages ] && command -v ssh >/dev/null; then
    two_done="$tmp/two-taken"; mkdir -p "$two_done"
    two_worker() {   # PORT: the next test nobody has taken, till there is none
        for t in $users_tests; do
            t=${t%:*}
            mkdir "$two_done/$t" 2>/dev/null || continue
            USERS_PORT=$1 EXT2= timeout $((420 * slow)) python3 tests/users/$t.py > "$tmp/$t-fat" 2>&1 & t1=$!
            USERS_PORT=$(($1 + 10)) EXT2=1 timeout $((420 * slow)) python3 tests/users/$t.py > "$tmp/$t-ext2" 2>&1 & t2=$!
            wait $t1 $t2 || true
        done
    }
    # (ten ports each test: 47260 to 47419, and sec_pkgbig's after them)
    two_n=$(users_at_once); two_pids=; i=0
    while [ $i -lt "$two_n" ]; do two_worker $((47260 + i * 20)) & two_pids="$two_pids $!"; i=$((i + 1)); done
    for p in $two_pids; do wait "$p" || true; done
    echo "users: $two_n tests at a time" >> "$part"
    for t in $users_tests; do cat "$tmp/${t%:*}-fat" "$tmp/${t%:*}-ext2" >> "$part"; done
else echo "users: NOT RUN: no packages built, or no ssh" >> "$part"; fi
}

sec_ipclink() {
# the bridge's protocol spoken from the host, through its own ssh, with none of
# MyNOS's code (mynos-r0g0.2, tests/ipc/link.py, doc/decisions/ipc-link.md)
if [ -d tmp/packages/packages ] && command -v ssh >/dev/null; then
    USERS_PORT=47450 timeout $((280 * slow)) python3 tests/ipc/link.py > "$tmp/ipclink" 2>&1 & t1=$!
    # (and by the Python library, from Linux: python/mynos/_ssh.py)
    USERS_PORT=47460 timeout $((280 * slow)) python3 tests/ipc/pylink.py > "$tmp/pylink" 2>&1 & t2=$!
    # (and Linux's services offered to MyNOS)
    USERS_PORT=47470 timeout $((400 * slow)) python3 tests/ipc/pyoffer.py > "$tmp/pyoffer" 2>&1 & t3=$!
    # (two MyNOS that pair, as two persons do)
    USERS_PORT=47480 timeout $((300 * slow)) python3 tests/ipc/pairing.py > "$tmp/pairing" 2>&1 & t4=$!
    wait $t1 $t2 $t3 $t4 || true
    cat "$tmp/ipclink" "$tmp/pylink" "$tmp/pyoffer" "$tmp/pairing" >> "$part"
    for t in link core pair; do                    # (their rules, with no MyNOS)
        if python3 python/tests/test_$t.py > "$tmp/test$t" 2>&1; then echo "pylink: test_$t: ok" >> "$part"
        else { echo "pylink: test_$t: FAIL"; tail -20 "$tmp/test$t"; } >> "$part"; fi
    done
else echo "ipclink: NOT RUN: no packages built, or no ssh" >> "$part"; fi
}

sec_pkgbig() {
# pkg and archives over 16 MB, damaged, cut short, interrupted (mynos-7wqy.44,
# tests/pkgbig/run.py), on a FAT disk and on an ext2 one, side by side
USERS_PORT=47420 EXT2= timeout $((900 * slow)) python3 tests/pkgbig/run.py > "$tmp/pkgbig-fat" 2>&1 & t1=$!
USERS_PORT=47430 EXT2=1 timeout $((900 * slow)) python3 tests/pkgbig/run.py > "$tmp/pkgbig-ext2" 2>&1 & t2=$!
wait $t1 $t2 || true
cat "$tmp/pkgbig-fat" "$tmp/pkgbig-ext2" >> "$part"
}

sec_pymynos() {
# the Python library (python/mynos, mynos-r0g0.1): its own tests on the
# host (python/tests, a transport in memory), then on MyNOS
# (tests/pymynos/run.py): pkgsrc's python313 from the release pkgsrc-2.1
# (fetched once, kept by its hash, its disk with it installed too), every
# service's description read and each request's shapes written and read
# back (a new service unusable from Python is seen), real calls, a class
# served and called from another process, the times. x86-64; without the
# release's archives, skipped, said
echo >> "$part"
if cmp -s mynos-lib/COPYING.LIB python/LICENSE; then
    echo "pymynos: ok    python/LICENSE is mynos-lib/COPYING.LIB, the same bytes" >> "$part"
else
    echo "pymynos: FAIL  python/LICENSE is mynos-lib/COPYING.LIB, the same bytes (cp mynos-lib/COPYING.LIB python/LICENSE)" >> "$part"
fi
if (cd python && timeout 300 python3 -m unittest -q tests.test_core > "$tmp/pyunit" 2>&1); then
    echo "pymynos: ok    the library's own tests ($(grep -a '^Ran' "$tmp/pyunit"))" >> "$part"
else
    echo "pymynos: FAIL  the library's own tests: $(grep -a -m3 '^FAIL:\|^ERROR:' "$tmp/pyunit" | tr '\n' ' ')" >> "$part"
fi
# (on MyNOS with KVM only: the x86-64's round on the ext2 disk is emulated on purpose)
if [ -w /dev/kvm ]; then
    USERS_PORT=47470 SLOW=$slow timeout $((1800 * slow)) python3 tests/pymynos/run.py > "$tmp/pymynos.out" 2>&1 || true
else echo "pymynos: skipped: on MyNOS, no KVM here" > "$tmp/pymynos.out"; fi
grep -a "^pymynos: \|^  " "$tmp/pymynos.out" >> "$part" || true
grep -aq "^pymynos: done\|^pymynos: skipped" "$tmp/pymynos.out" || echo "pymynos: done, 1 failed (cut off: $(tail -1 "$tmp/pymynos.out"))" >> "$part"
# (a caller from another machine, through a user's child of ipcd: two machines)
if ! grep -aq "^pymynos: skipped" "$tmp/pymynos.out"; then
    # (and the guide, doc/guides/python.md: its blocks run as they are on the page; beside it, a machine of its own)
    USERS_PORT=47474 SLOW=$slow timeout $((600 * slow)) python3 tests/guides/python.py > "$tmp/pyguide.out" 2>&1 &
    pyguide=$!
    USERS_PORT=47472 SLOW=$slow timeout $((900 * slow)) python3 tests/pymynos/bridge.py > "$tmp/pybridge.out" 2>&1 || true
    wait $pyguide || true
    grep -a "^guide: " "$tmp/pyguide.out" >> "$part" || true
    grep -aq "^guide: python.md: done" "$tmp/pyguide.out" || echo "guide: python.md: done, 1 failed (cut off: $(tail -1 "$tmp/pyguide.out"))" >> "$part"
    grep -a "^pymynos: bridge: " "$tmp/pybridge.out" >> "$part" || true
    grep -aq "^pymynos: bridge: done" "$tmp/pybridge.out" || echo "pymynos: bridge: done, 1 failed (cut off: $(tail -1 "$tmp/pybridge.out"))" >> "$part"
fi
}

sec_sdl3() {
# SDL 3's MyNOS driver, a program on its window's surface (mynos-7wqy.46):
# where SDL 3 is built (ports/sdl3/build.sh x86_64; tools/build-x86_64.sh
# then puts sdl3test in the tree), tests/sdl3/run.sh: sdl3test --pattern
# draws a known pattern in pieces on the whole screen, its surface's pixels
# where they were from show to show, the screen read back whole the
# pattern; without sdl3test, skipped, said
echo >> "$part"      # (the console's last line, before, may have no end: a prompt)
if [ ! -x build/sdl3-x86_64/stage/sdl3test ]; then
    echo "sdl3: skipped: SDL 3 not built here (ports/sdl3/build.sh x86_64)" >> "$part"; return 0
fi
SLOW=$slow timeout $((600 * slow)) sh tests/sdl3/run.sh build/sdl3-x86_64/stage/sdl3test "$tmp/sdl3" > "$tmp/sdl3.out" 2>&1 || true
grep -a "^sdl3: " "$tmp/sdl3.out" >> "$part" || echo "sdl3: FAIL  tests/sdl3/run.sh said nothing" >> "$part"
grep -aq "^sdl3: done" "$tmp/sdl3.out" || echo "sdl3: done, 1 failed (cut off)" >> "$part"
}

sec_pkgin() {
# pkg and pkgin on one registry, in MyNOX (mynos-bn2u.4, the pkgin RFC's
# step 4: doc/decisions/pkgsrc.md), where MyNOX is built (the x86-64's
# tree): the release pkgsrc-2.1's archives of pkgin, Lua, less and what
# they need, fetched at the host into tmp/pkgsrc-cache (once: kept by their
# hash; without the network the section is skipped, and says so), then
# ports/pkgsrc/tryboot-pkgin.sh: pkg installs pkgin, each tool installs a
# package the other lists, pkgin upgrades one of pkg's, each removes the
# other's, pkgsrc's install scripts run (four stages; one failing), and
# /usr/local is as before
[ -f systems/mynox/ramdisk.dsk ] || return 0
echo >> "$part"      # (a line of its own, as sec_sdl3)
if [ "${ARCH:-i386}" != x86_64 ]; then
    echo "pkgin: skipped: on x86-64 only (ports/pkgsrc/tryboot-pkgin.sh)" >> "$part"; return 0
fi
c=tmp/pkgsrc-cache/pkgsrc-2.1
if ! python3 tests/pkgin/fetch.py "$c" pkgin lua54 less > "$tmp/pkgin-fetch" 2>&1; then
    echo "pkgin: skipped: the release's archives could not be had ($(tail -1 "$tmp/pkgin-fetch"))" >> "$part"; return 0
fi
grep -a "^fetch.py: the published index did not answer" "$tmp/pkgin-fetch" >> "$part" || true
TREE=$PWD SLOW=$slow timeout $((2400 * slow)) sh ports/pkgsrc/tryboot-pkgin.sh "$c" "$tmp/pkgin" > "$tmp/pkgin.out" 2>&1 || true
# (the versions: those fetched, and the later less the trial made)
re() { printf '%s' "$1" | sed 's/[.]/\\./g'; }
lua=$(re "$(sed -n 's/^lua54=//p' "$c/versions.txt")")
later=$(re "$(cat "$tmp/pkgin/less-later.txt" 2>/dev/null)")
f=$tmp/pkgin/serial.txt; [ -f "$f" ] || : > "$f"
tr -d '\r' < "$f" > "$tmp/pkgin.txt"
n=0
pk() {   # NAME PATTERN (grep -E on the console, a line alone where ^...$)
    if grep -aqE -- "$2" "$tmp/pkgin.txt"; then echo "pkgin: ok    $1"; else echo "pkgin: FAIL  $1"; n=$((n + 1)); fi >> "$part"
}
pk "pkg installs pkgin" "try-pkg-0"
pk "pkgin reads the repository's pkg_summary.gz" "try-update-0"
pk "pkgin installs Lua, which runs" "try-lua-42"
pk "pkg lists it, by pkg_add" "^lua54 +${lua:-?} +pkgsrc, by pkg_add"
pk "pkg installs less, pkgin lists it" "try-pkgin-sees-less-1"
pk "pkgin removes it, pkg no longer lists it" "try-pkg-sees-less-0"
pk "pkgin upgrades pkg's less, pkg lists the new version" "^less +${later:-?} +pkgsrc, by pkg_add"
pk "pkg removes the new version with its files" "try-pkgrm-less-0"
pk "pkg removes Lua, pkgin no longer lists it" "try-pkgin-sees-lua-0"
pk "the install scripts' four stages" "^pkgok-1\.0 POST-DEINSTALL\$"
pk "a PRE-INSTALL failing leaves nothing" "^pkgfail-1\.0 PRE-INSTALL\$"
pk "a DEINSTALL failing stops a removal" "try-dein-1"
pk "pkg remove -f goes on" "try-dein-left-0"
pk "a POST-DEINSTALL failing ends it, pkg says 1" "try-post-1"
pk "/usr/local as before but pkgin's own" "try-diff-2"
if grep -aq "^pkgfail-1\.0 DEINSTALL" "$tmp/pkgin.txt" || grep -aqE "^[<>] /usr/local" "$tmp/pkgin.txt"; then
    echo "pkgin: FAIL  nothing left of pkgfail, nothing else in /usr/local" >> "$part"; n=$((n + 1))
fi
echo "pkgin: done, $n failed" >> "$part"
}

sec_mounts() {
# the mount tables and namespaces (mynos-ewyy.1): mountd as a module,
# tests/mounts mounts and unmounts memrofs, binds /etc, and a child of its
# in a namespace of its own mounts and registers a name its own child
# sees and it does not
if [ -f tests/mounts/ramdisk.dsk ]; then
    : > "$tmp/logm"
    timeout $((30 * slow)) tools/run-qemu.sh \
        services/registry/registry services/fs/memrofs/memrofsd \
        services/mount/mountd tests/mounts/mounts tests/mounts/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logm" &
    qemu=$!
    while kill -0 $qemu 2>/dev/null &&
          ! grep -aqE '^mounts: (all checks passed|SOME CHECKS FAILED)' "$tmp/logm" 2>/dev/null; do
        sleep 0.5
    done
    kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$tmp/logm" >> "$part"
fi
}

sec_storage() {
# ninth boot: the ATA driver (OCaml) on a QEMU disk: 2048 sectors, each
# starting with "MYNOS SECTOR n"; the test writes sector 1000
disk_written=
if [ -f tests/storage/ramdisk.dsk ]; then
    python3 -c '
import sys
with open(sys.argv[1], "wb") as f:
    for n in range(2048):
        s = ("MYNOS SECTOR %d\n" % n).encode()
        f.write(s + bytes(512 - len(s)))' "$tmp/disk.img"
    DISK=$tmp/disk.img MEM=64 timeout "${WAIT:-10}" tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/storage/ramdisk.dsk \
        -- -display none -serial null -serial "file:$log9" || true
    cat "$log9" >> "$part"
    disk_written=$(python3 -c '
import sys
d = open(sys.argv[1], "rb").read()
print(d[1000 * 512:1000 * 512 + 16].decode("latin-1"))' "$tmp/disk.img")
    # and on a disk whose sector 1000 cannot be written: the program is told
    # (ata took a refused write for done, mynos-mii0; AArch64: vblkd)
    printf '[inject-error]\nevent = "write_aio"\nerrno = "5"\nonce = "off"\nsector = "1000"\n' > "$tmp/bad-sector"
    BLKDEBUG=$tmp/bad-sector DISK=$tmp/disk.img MEM=64 timeout "${WAIT:-10}" tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/storage/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/log9b" || true
    if grep -aq 'exception.*Block: [a-z0-9]*: ' "$tmp/log9b"; then echo "storage: a write refused: told" >> "$part"; fi
fi
}

sec_fat() {
# tenth and eleventh boots: fatfs (OCaml) on FAT16 and FAT32 images made by
# mkfs.fat and mtools; afterwards fsck.fat must find them consistent, and
# mtools must read what MyNOS wrote
fat_checks=
if [ -f tests/fat/ramdisk.dsk ]; then
    for img in fat16 fat32; do
        cp tests/fat/$img.img tests/fat/run-$img.img
        : > "$logf"
        DISK=tests/fat/run-$img.img MEM=64 timeout $((90 * slow)) tools/run-qemu.sh "$ocamlrun" \
            services/registry/registry services/fs/memrofs/memrofsd \
            tests/fat/ramdisk.dsk \
            -- -display none -serial null -serial "file:$logf" &
        qemu=$!
        while kill -0 $qemu 2>/dev/null && ! grep -aqE '^fat: (all checks passed|FAIL)' "$logf"; do sleep 0.5; done
        sleep $((4 * slow))                       # (fatfs's ticker writes what was left open)
        kill $qemu 2>/dev/null || true
        wait $qemu 2>/dev/null || true
        sed "s/^fat: /fat ($img): /" "$logf" >> "$part"
        if fsck.fat -n tests/fat/run-$img.img >/dev/null 2>&1; then
            fat_checks="$fat_checks $img:fsck-ok"
        fi
        if [ "$(tools/in-container.sh dev mtype -i tests/fat/run-$img.img ::/home/user/new.ml 2>/dev/null)" = \
             "$(printf 'let answer = 42\nlet more = 1')" ] &&
           tools/in-container.sh dev mdir -i tests/fat/run-$img.img ::/home/user/projects 2>/dev/null |
             grep -q "A Longer Name Than Eight.txt"; then
            fat_checks="$fat_checks $img:mtools-ok"
        fi
        # a file left open, never closed: fatfs's ticker wrote its entry
        if [ "$(tools/in-container.sh dev mtype -i tests/fat/run-$img.img ::/home/user/open.txt 2>/dev/null)" = \
             "written, never closed" ]; then
            fat_checks="$fat_checks $img:open-ok"
        fi
        # the file's date: this century, from the clock (not 1980)
        if tools/in-container.sh dev mdir -i tests/fat/run-$img.img ::/home/user/new.ml 2>/dev/null |
             grep -q " 20[2-9][0-9]-"; then
            fat_checks="$fat_checks $img:date-ok"
        fi
        rm -f tests/fat/run-$img.img
    done
fi
}

sec_exfat() {
# exfatfs (mynos-e35k.13): operations at random on clusters of several sizes,
# judged by fsck.exfat and a reader of the test's; a stick that Linux filled;
# the machine stopped dead while it writes. Each a boot, two at once
if [ -f services/exfat/exfatfs.byte ] && [ -f tests/ext2/ops.byte ]; then
    ( LIMIT=$((120 * slow)) tests/exfat/run.sh 1 600 4K; LIMIT=$((120 * slow)) tests/exfat/run.sh linux
      for i in 0 13 15; do LIMIT=$((60 * slow)) tests/exfat/run.sh broken $i; done ) > "$tmp/exfat1" 2>&1 &
    ( LIMIT=$((120 * slow)) tests/exfat/run.sh 2 600 64K; LIMIT=$((120 * slow)) tests/exfat/run.sh cut 3 1000
      LIMIT=$((120 * slow)) python3 tests/ext2/fatcuts.py exfat 1 ) > "$tmp/exfat2" 2>&1 &
    wait
    cat "$tmp/exfat1" "$tmp/exfat2" >> "$part"
fi
}

sec_ntfs() {
# ntfsfs (mynos-e35k.14): disks that ntfs-3g and Linux's ntfs3 filled, read whole;
# names that lead elsewhere; damaged ones; a stick in the whole system. Each a
# boot, three at once
if [ -f services/ntfs/ntfsfs.byte ] && [ -f tests/ext2/ops.byte ]; then
    export LIMIT=$((100 * slow))
    ( for i in plain small names; do tests/ntfs/run.sh $i; done ) > "$tmp/ntfs1" 2>&1 &
    ( for i in linux large 4k; do tests/ntfs/run.sh $i; done; tests/ntfs/run.sh broken 5 small ) > "$tmp/ntfs2" 2>&1 &
    ( for i in 7 19; do tests/ntfs/run.sh broken $i; done
      [ ! -f system/ramdisk.dsk ] || LIMIT=$((240 * slow)) tests/ntfs/run.sh stick ) > "$tmp/ntfs3" 2>&1 &
    wait
    unset LIMIT
    cat "$tmp/ntfs1" "$tmp/ntfs2" "$tmp/ntfs3" >> "$part"
fi
}

sec_ext4() {
# ext4fs (mynos-e35k.14): disks that Linux filled, three of them pulled out (the
# journal), read whole; damaged ones; a stick in the whole system, its ext4 beside
# an EFI partition. Each a boot, three at once
if [ -f services/ext4/ext4fs.byte ] && [ -f tests/ext2/ops.byte ]; then
    export LIMIT=$((100 * slow))
    ( for i in plain small cut; do tests/ext4/run.sh $i; done ) > "$tmp/ext41" 2>&1 &
    ( for i in odd old data; do tests/ext4/run.sh $i; done ) > "$tmp/ext42" 2>&1 &
    ( tests/ext4/run.sh broken 19 small; tests/ext4/run.sh broken 26 plain; tests/ext4/run.sh broken 5 cut; tests/ext4/run.sh broken 7 old
      [ ! -f system/ramdisk.dsk ] || LIMIT=$((240 * slow)) tests/ext4/run.sh stick ) > "$tmp/ext43" 2>&1 &
    wait
    unset LIMIT
    cat "$tmp/ext41" "$tmp/ext42" "$tmp/ext43" >> "$part"
fi
}

sec_zone() {
# the machine's time zone (mynos-fskb), in a whole system started just before summer time
if [ -f tests/zone/check.byte ] && [ -f system/ramdisk.dsk ]; then
    LIMIT=$((240 * slow)) tests/zone/run.sh >> "$part" 2>&1 || true
fi
}

sec_ext2() {
# ext2fs (mynos-8byl): images made here from folders by mke2fs, read whole by
# MyNOS and compared with the folder; disks to refuse, a USB stick, images
# broken at random; written, judged by e2fsck and debugfs, and as they were
# after any of the writes (a machine that stops). Each a boot (tests/ext2/run.sh), three at once
if [ -f tests/ext2/init.byte ]; then
    if ! tests/ext2/mkimage.sh > "$tmp/ext2-images" 2>&1; then
        echo "ext2: the images: FAIL ($(tail -n 1 "$tmp/ext2-images"))" >> "$part"
    else
        for p in "1k disk posix fence held1 system names" "2k refuse stick cuts2 links check0 unread namesfat namesexfat cutsfat" "4k broken0 write1 many programs save savefat shaky"; do
            ( for i in $p; do
                  v=${VIRTIO:-}; case $i in disk|unread|shaky|held*) v= ;; esac    # (about the driver: ata on a PC)
                  VIRTIO=$v OPS=300 LIMIT=$((240 * slow)) tests/ext2/run.sh $i > "$tmp/ext2-$i" 2>&1 || true
              done ) &
        done
        wait
        for i in 1k 2k 4k disk refuse stick broken0 posix write1 cuts2 many links fence programs check0 held1 unread shaky save savefat system names namesfat namesexfat cutsfat; do cat "$tmp/ext2-$i" >> "$part"; done
    fi
fi
}

sec_fpu() {
# each thread its own floating-point state (mynos-t6p): x87 and SSE
# registers, the control word, kept across preemptions
if [ -f tests/fpu/fpu ]; then
    timeout "${WAIT:-20}" tools/run-qemu.sh tests/fpu/fpu \
        -- -display none -serial null -serial "file:$tmp/logf" || true
    cat "$tmp/logf" >> "$part"
fi
}

sec_smp() {
# several processors at once (mynos-btq.5): counters, faults on the same
# pages, munmap and fork while threads run elsewhere
if [ -f tests/smp/smp ]; then
    timeout "${WAIT:-40}" tools/run-qemu.sh tests/smp/smp \
        -- -display none -serial null -serial "file:$tmp/logp" || true
    cat "$tmp/logp" >> "$part"
    # AArch64's virt has a GICv3 here (run-qemu.sh), KVM on a Pi 4 a GICv2:
    # the same with that one (mynos-6qe2)
    if [ "${ARCH:-i386}" = aarch64 ]; then
        GIC=2 timeout "${WAIT:-40}" tools/run-qemu.sh tests/smp/smp \
            -- -display none -serial null -serial "file:$tmp/logp2" || true
        if grep -aq "Initializing the GICv3" "$tmp/logp" && grep -aq "Initializing the GICv2" "$tmp/logp2" &&
           grep -aq "smp: all checks passed" "$tmp/logp2"
        then echo "gic: a GICv3, and the same with a GICv2" >> "$part"
        else { echo "== smp with a GICv2"; grep -a "Initializing the GIC\|smp:" "$tmp/logp" "$tmp/logp2"; } >> "$part"; fi
    fi
fi
# malloc and IPC at once (mynos-m1hr): threads allocating, checking and
# freeing blocks while others send long messages from heap buffers (their
# pages lent copy-on-write), 15 s
if [ -f tests/smp/heap ]; then
    timeout "${WAIT:-40}" tools/run-qemu.sh "tests/smp/heap 15" \
        -- -display none -serial null -serial "file:$tmp/logh" || true
    cat "$tmp/logh" >> "$part"
fi
# the clock while the kernel is busy (mynos-rver): no time lost against the
# processor's counter, no sleep shorter than asked, 5 s
if [ -f tests/smp/clock ]; then
    MEM=256 timeout "${WAIT:-40}" tools/run-qemu.sh "tests/smp/clock 5" \
        -- -display none -serial null -serial "file:$tmp/logk" || true
    cat "$tmp/logk" >> "$part"
fi
# a program's arguments changed by another thread while spawn reads them: the
# child never gets the kernel's memory, 8 s
if [ -f tests/smp/argrace ]; then
    MEM=256 timeout "${WAIT:-40}" tools/run-qemu.sh "tests/smp/argrace 8" \
        -- -display none -serial null -serial "file:$tmp/loga" || true
    cat "$tmp/loga" >> "$part"
fi
# messages sent from memory above 4 GB (mynos-85zk.13)
if [ -f tests/smp/ipchigh ]; then
    MEM=256 timeout "${WAIT:-12}" tools/run-qemu.sh tests/smp/ipchigh \
        -- -display none -serial null -serial "file:$tmp/loghi" || true
    cat "$tmp/loghi" >> "$part"
fi
# GS's base for each thread, switched on all the processors (x86-64: Wine's,
# mynos-m3mx.5)
if [ -f tests/smp/gsbase ] && [ "${ARCH:-i386}" = x86_64 ]; then
    MEM=256 timeout "${WAIT:-30}" tools/run-qemu.sh tests/smp/gsbase \
        -- -display none -serial null -serial "file:$tmp/loggs" || true
    cat "$tmp/loggs" >> "$part"
fi
# 32-bit code in a 64-bit program: the process's LDT, %fs kept per thread, a
# fault in 32-bit code (x86-64: Wine's 32-bit Windows programs, mynos-m3mx.31)
if [ -f tests/smp/compat32 ] && [ "${ARCH:-i386}" = x86_64 ]; then
    MEM=256 timeout "${WAIT:-60}" tools/run-qemu.sh tests/smp/compat32 \
        -- -display none -serial null -serial "file:$tmp/logc32" || true
    cat "$tmp/logc32" >> "$part"
fi
# devices' memory where no large piece is left (mynos-9t3u)
if [ -f tests/smp/dmapages ]; then
    MEM=256 timeout "${WAIT:-40}" tools/run-qemu.sh tests/smp/dmapages \
        -- -display none -serial null -serial "file:$tmp/logdp" || true
    cat "$tmp/logdp" >> "$part"
fi
# signals sent to threads on four processors, under load: workers, short
# threads, three senders and a child process, 15 s (x86-64, mynos-m3mx.9;
# AArch64, mynos-m3mx.12)
if [ -f tests/smp/thsig ] && [ "${ARCH:-i386}" != i386 ]; then
    MEM=256 timeout "${WAIT:-60}" tools/run-qemu.sh "tests/smp/thsig 15" \
        -- -display none -serial null -serial "file:$tmp/logts" || true
    cat "$tmp/logts" >> "$part"
fi
# getrusage(RUSAGE_THREAD) in a large address space: its cost, what it
# costs the others' calls, the thread's own time (mynos-5xe5: Wine asks
# at each sched_yield). It and rss, x86-64's, judge times of microseconds
# between processors: with KVM only, not in the emulated round (the ext2 disk's)
if [ -f tests/smp/rusage ] && [ "${ARCH:-i386}" = x86_64 ] && [ -n "${KVM:-}" ]; then
    MEM=256 timeout "${WAIT:-40}" tools/run-qemu.sh tests/smp/rusage \
        -- -display none -serial null -serial "file:$tmp/logru" || true
    cat "$tmp/logru" >> "$part"
fi
# a process's pages in memory as procstat says them: its cost with many
# page tables, what it costs the others' calls, the count as pages come
# and go and across fork (the count kept per page table, mynos-1ryo)
if [ -f tests/smp/rss ] && { [ "${ARCH:-i386}" != x86_64 ] || [ -n "${KVM:-}" ]; }; then
    MEM=256 timeout "${WAIT:-40}" tools/run-qemu.sh tests/smp/rss \
        -- -display none -serial null -serial "file:$tmp/logrs" || true
    cat "$tmp/logrs" >> "$part"
fi
}

sec_threads() {
# OCaml's threads (systhreads): Mutex, Condition, Event, and MyNOS calls
# that wait without stopping the other threads
if [ -f tests/threads/threads_test.byte ]; then
    MEM=128 timeout "${WAIT:-20}" tools/run-qemu.sh "$ocamlrun" \
        tests/threads/threads_test.byte services/registry/registry \
        -- -display none -serial null -serial "file:$tmp/logt" || true
    cat "$tmp/logt" >> "$part"
fi
}

sec_domains() {
# eighth boot: domains, i.e. Linux threads (clone, futex)
if [ -f tests/domains/domains.byte ]; then
    MEM=128 timeout "${WAIT:-15}" tools/run-qemu.sh "$ocamlrun" \
        tests/domains/domains.byte \
        -- -display none -serial null -serial "file:$log8" || true
    cat "$log8" >> "$part"
fi
}

sec_mlib() {
# third boot: the Mynos OCaml library, reading a file through memrofs
if [ -f tests/mynos-ocaml/mynos_test.byte ]; then
    timeout "${WAIT:-10}" tools/run-qemu.sh "$ocamlrun" \
        tests/mynos-ocaml/mynos_test.byte services/registry/registry \
        services/fs/memrofs/memrofsd tests/ramdisk/ramdisk.dsk \
        -- -display none -serial null -serial "file:$log3" || true
    cat "$log3" >> "$part"
fi
}

sec_posix() {
# POSIX in libmynos (mynos-otuj.2): init.byte from the RAM disk starts
# mountd, tmpfs and fatfs, then runs tests/posix/posix on /tmp and on a
# FAT disk, which fsck.fat must then find consistent. 300 s: the boot takes
# 128 s alone without KVM, 181 s in the whole suite (load 53 on 16
# processors, 2026-12-29), where 180 s cut /home/user's run short; the loop
# below ends at "ended with", so a boot that passes waits no longer
if [ -f tests/posix/ramdisk.dsk ]; then
    : > "$tmp/logpx"
    cp tests/fat/fat16.img tests/posix/run-disk.img
    DISK=tests/posix/run-disk.img MEM=128 timeout $((300 * slow)) tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/posix/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logpx" &
    qemu=$!
    while kill -0 $qemu 2>/dev/null &&
          ! grep -aq '^posix: ended with' "$tmp/logpx" 2>/dev/null; do
        sleep 0.5
    done
    kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$tmp/logpx" >> "$part"
    fsck.fat -n tests/posix/run-disk.img >/dev/null 2>&1 && echo "posix: fsck ok" >> "$part"
    rm -f tests/posix/run-disk.img
fi
}

sec_dyn() {
# dynamic programs (doc/decisions/loader.md, mynos-otuj.4): init.byte from
# the RAM disk starts mountd, tmpfs and pagerd, then tests/dyn/dyn
if [ -f tests/dyn/ramdisk.dsk ]; then
    : > "$tmp/logdyn"
    MEM=128 timeout $((60 * slow)) tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/dyn/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logdyn" &
    qemu=$!
    while kill -0 $qemu 2>/dev/null &&
          ! grep -aq '^dyn: ended with' "$tmp/logdyn" 2>/dev/null; do
        sleep 0.5
    done
    kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$tmp/logdyn" >> "$part"
fi
}

sec_files() {
# fifth boot: no bytecode module; ocamlrun loads init.byte from the RAM disk
# and it reads files through the standard library
if [ -f tests/files/ramdisk.dsk ]; then
    timeout "${WAIT:-10}" tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/files/ramdisk.dsk \
        -- -display none -serial null -serial "file:$log5" || true
    cat "$log5" >> "$part"
fi
}

sec_libs() {
# Str and Num, the CPU time, the user id, O_EXCL on tmpfs: init.byte from
# the RAM disk starts tmpfs and checks them
if [ -f tests/libs/ramdisk.dsk ]; then
    MEM=64 timeout "${WAIT:-15}" tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/libs/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logl" || true
    cat "$tmp/logl" >> "$part"
fi
}

sec_ariadne() {
# Ariadne's core (ariadne/, doc/decisions/browser.md): init.byte from the
# RAM disk is the program make -C ariadne test runs on the host. Its own
# limit, 40 s, waited for until its last line: on x86_64 its checks took
# 13.9 s on an idle machine (2026-12-10), more under the lanes, past
# WAIT's 15; the i386's 67 s of 70 under the lanes (2026-12-24), so 120 now.
# 160 MB: with 64 the x86-64's ended out of memory or not, one boot from
# the next (2026-12-22, 66 were enough); since 26a9b070 (mynos-y66b) more
# than 112 there, 128 are enough (2026-12-24). It is that commit's check
# of 60 restyles, which keeps every table of styles and its lookups to
# compare them at the end; Ariadne itself keeps no more than before
if [ -f tests/ariadne/ramdisk.dsk ]; then
    MEM=160 timeout "${WAIT_ARIADNE:-120}" tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/ariadne/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logar" &
    qemu=$!
    i=0
    while [ $i -lt "${WAIT_ARIADNE:-120}" ] &&
          ! grep -aq 'ariadne: all checks passed\|ariadne: FAIL\|PANIC' "$tmp/logar" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$tmp/logar" >> "$part"
fi
}

sec_stress() {
# the kernel stress test (C): processes, IPC, timers,
# semaphores, invalid arguments and pointers, memory coming back
if [ -f tests/stress/ramdisk.dsk ]; then
    timeout "${WAIT_STRESS:-120}" tools/run-qemu.sh \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/stress/stress tests/stress/ramdisk.dsk \
        -- -display none -serial null -serial "file:$logs" &
    qemu=$!
    i=0
    while [ $i -lt "${WAIT_STRESS:-120}" ] &&
          ! grep -aq 'stress: all checks passed\|checks failed\|PANIC' "$logs" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    kill $qemu 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$logs" >> "$part"
fi
}

sec_spawn() {
# sixth boot: init.byte starts other programs from the RAM disk (about a
# hundred and thirty, one after the other; some with thousands of arguments,
# mynos-h71q), until it says how it went
# (x86-64: 102 s by itself, 2026-12-22; 120 were not enough beside the
# other lanes)
if [ -f tests/spawn/ramdisk.dsk ]; then
    timeout $((200 * slow)) tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/spawn/ramdisk.dsk \
        -- -display none -serial null -serial "file:$log6" \
           -monitor "unix:$tmp/mon-sp,server,nowait" &
    qemu=$!
    while kill -0 $qemu 2>/dev/null &&
          ! grep -aqE '^spawn: (all checks passed|FAIL)' "$log6" 2>/dev/null; do sleep 0.5; done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-sp" >/dev/null 2>&1 || true
    wait $qemu || true
    cat "$log6" >> "$part"
fi
}

sec_console() {
# fourth boot: typing on the keyboard, read by OCaml through consoled
if [ -f tests/console/echo.byte ] && [ -f services/console/consoled ]; then
    # COM2 is a terminal too (doc/decisions/console.md): tools/serial-peer.py
    # logs it, and types what is appended to $tmp/com2.in
    : > "$tmp/com2.in"
    tools/run-qemu.sh "$ocamlrun" tests/console/echo.byte \
        services/registry/registry services/console/consoled \
        -- -display none -serial null \
           -chardev "socket,id=com2,path=$tmp/com2,server=on,wait=on" \
           -serial chardev:com2 \
           -monitor "unix:$tmp/mon,server,nowait" &
    qemu=$!
    tools/serial-peer.py "$tmp/com2" "$log4" "$tmp/com2.in" & peer=$!
    sleep 4
    keys() {
        typed=; for k in "$@"; do typed="$typed{$k}"; done
        tools/type-keys.py "$tmp/mon" "$typed"; sleep 0.5
    }
    keys h i ret
    keys shift-o shift-k x backspace ret
    # from the serial port: UTF-8, a Backspace (DEL) erasing a whole
    # character, Enter as \r
    printf 'from serial \303\250\177\303\251\r' >> "$tmp/com2.in"
    sleep 2
    # the cursor moved in the line: Left, Home, End (keyboard), then
    # Left, Delete, Home from the serial port's escape sequences
    keys a c left b home x end y ret
    printf '12\033[D\033[3~3\033[H0\r' >> "$tmp/com2.in"
    sleep 2
    keys ctrl-d
    sleep 2
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon" >/dev/null || true
    wait $qemu || true
    kill $peer 2>/dev/null || true
    cat "$log4" >> "$part"
fi
# a Unix shell's job control there (tests/posix/posix --x-shell): each key
# typed when it asks, from the serial port
if [ -f tests/posix/jobs.dsk ] && [ -f services/console/consoled ]; then
    : > "$tmp/com2j.in"; : > "$tmp/logjobs"
    tools/run-qemu.sh "$ocamlrun" services/registry/registry services/console/consoled \
        services/fs/memrofs/memrofsd tests/posix/jobs.dsk \
        -- -display none -serial null \
           -chardev "socket,id=com2,path=$tmp/com2j,server=on,wait=on" \
           -serial chardev:com2 \
           -monitor "unix:$tmp/mon-jobs,server,nowait" &
    qemu=$!
    tools/serial-peer.py "$tmp/com2j" "$tmp/logjobs" "$tmp/com2j.in" & peer=$!
    said_jobs() {
        i=0
        while [ $i -lt $((60 * slow)) ] && ! grep -aq -- "$1" "$tmp/logjobs"; do
            sleep 0.25; i=$((i + 1))
        done
    }
    n=1
    for k in 'hello\r' '\032' '\003' '\003' '\003' 'ab\003' '\003'; do
        said_jobs "key $n?"; sleep 0.5
        printf "$k" >> "$tmp/com2j.in"; n=$((n + 1))
    done
    said_jobs "console jobs: ended"
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-jobs" >/dev/null || true
    wait $qemu || true
    kill $peer 2>/dev/null || true
    cat "$tmp/logjobs" >> "$part"
fi
}

sec_nocom2() {
# the system as QEMU's window starts it: no second serial port (COM1 only).
# consoled must not wait for a port that is not there: the shell answers
# within seconds (read from the screen, through QEMU's monitor)
nocom2= rebooted=
if [ -f system/ramdisk.dsk ]; then
    MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -no-reboot -display none -serial null -monitor "unix:$tmp/mon-nc,server,nowait" &
    qemu=$!
    # the text screen (VGA's memory, through the monitor): does it show $1
    # (waited for, not slept: a loaded machine, three suites at once,
    # took longer than the 5 s once given)
    screen_has() {
        printf 'xp /2000hx 0xb8000\n' | socat - "UNIX-CONNECT:$tmp/mon-nc" |
            grep -o ' 0x[0-9a-f]\{4\}' | python3 -c '
import sys
s = bytes(int(x, 16) & 0xFF for x in sys.stdin.read().split())
sys.exit(0 if sys.argv[1].encode() in s else 1)' "$1"
    }
    i=0
    while [ $i -lt 30 ] && ! screen_has 'mynos:/home/user$'; do sleep 1; i=$((i + 1)); done
    tools/type-keys.py "$tmp/mon-nc" 'X=ok; echo nocom2-$X\n'
    i=0
    while [ $i -lt 10 ]; do
        sleep 1
        screen_has nocom2-ok && { nocom2=yes; break; }
        i=$((i + 1))
    done
    # restarting: init resets the machine (QEMU, with -no-reboot, ends)
    tools/type-keys.py "$tmp/mon-nc" 'shutdown -r\n'
    i=0
    while [ $i -lt 20 ] && kill -0 $qemu 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
    if kill -0 $qemu 2>/dev/null; then
        printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-nc" >/dev/null || true
    else
        rebooted=yes
    fi
    wait $qemu || true
fi
}

sec_mynox() {
# MyNOX (systems/mynox, mynos-7wqy.2), where it is built (after
# tools/build-mynox.sh ARCH): it boots to BusyBox's ash in
# /home/user, and commands typed at its console run: a pipe, awk, a file
# on the FAT disk, a script, vi; and the host logs in through SSH
# (nettools' sshd, a password in /etc/secrets/ssh/passwd; host port 47622),
# its command run by ash (mynos-7wqy.11)
if [ -f systems/mynox/ramdisk.dsk ] && [ -f tests/fat/fat16.img ]; then
    cp tests/fat/fat16.img tests/fat/run-mynox.img
    printf 'user mynox-pw\n' > "$tmp/mx-passwd"
    tools/in-container.sh dev sh -c "mmd -i tests/fat/run-mynox.img ::/etc/secrets ::/etc/secrets/ssh 2>/dev/null; mcopy -o -i tests/fat/run-mynox.img $tmp/mx-passwd ::/etc/secrets/ssh/passwd"
    # git over the network (mynos-7wqy.17), where git has https: a server of
    # our own on the host, no internet (tests/mynox/gitserve.py: one commit,
    # git's dumb HTTP; 47643 a certificate for 10.0.2.2 from tests/mynox's
    # CA, which MyNOX is given in /home/user/ca.pem; 47644 one for another
    # name)
    gs=
    if [ -x build/mynox-tools/usr/libexec/git-core/git-remote-https ]; then
        tools/in-container.sh dev sh -c "mmd -i tests/fat/run-mynox.img ::/home ::/home/user 2>/dev/null; mcopy -o -i tests/fat/run-mynox.img tests/mynox/ca.pem ::/home/user/ca.pem"
        mkdir -p "$tmp/gitserve"
        python3 tests/mynox/gitserve.py "$tmp/gitserve" 47643 tests/mynox/server.pem tests/mynox/server.key \
            47644 tests/mynox/wrong.pem tests/mynox/wrong.key > "$tmp/gitserve.log" 2>&1 &
        gs=$!
    fi
    : > "$tmp/logmx"
    # (POINTER: the AArch64's is a tablet, which the monitor's mouse_move does
    # not move; the others have a PS/2 mouse)
    POINTER=mouse MEM=512 VIRTIO=1 NET=1 NETDEV=user,id=n0,hostfwd=tcp:127.0.0.1:47622-:22 \
        DISK=tests/fat/run-mynox.img tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        systems/mynox/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logmx" \
        -monitor "unix:$tmp/mon-mx,server,nowait" -machine vmport=off &
    qemu=$!
    i=0
    while [ $i -lt $((60 * slow)) ] && ! grep -aq '^~ [#$] ' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # (the values only in the output: "mynox-$X" is typed, mynox-ok shown)
    tools/type-keys.py "$tmp/mon-mx" 'X=ok; echo mynox-$X-$(pwd)\n'
    tools/type-keys.py "$tmp/mon-mx" 'seq 1 100 | awk "{s+=\$1} END {print \"mynox-sum-\" s}"\n'
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-disk > /home/user/mx.txt; tr a-z A-Z < /home/user/mx.txt\n'
    tools/type-keys.py "$tmp/mon-mx" 'echo "for i in 1 2 3; do printf \$i; done" > /tmp/s.sh; echo mynox-script-$(sh /tmp/s.sh)\n'
    tools/type-keys.py "$tmp/mon-mx" 'echo abc > /tmp/v.txt; vi -c "s/b/Y/" -c wq /tmp/v.txt; echo mynox-vi-$(cat /tmp/v.txt)\n'
    i=0
    while [ $i -lt $((20 * slow)) ] && ! grep -aq 'mynox-vi-aYc' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # vi by hand: without a file (it opened NULL, and fell), then a file
    # typed into and written; ping (an ICMP echo through netd: QEMU's
    # network answers its own address)
    tools/type-keys.py "$tmp/mon-mx" 'vi\n'; sleep $((2 * slow))
    tools/type-keys.py "$tmp/mon-mx" ':q!\n'; sleep 1
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-vi-none-$?\n'; sleep 1
    tools/type-keys.py "$tmp/mon-mx" 'vi /tmp/k.txt\n'; sleep $((2 * slow))
    tools/type-keys.py "$tmp/mon-mx" 'imynox-kb{esc}'; sleep 1
    tools/type-keys.py "$tmp/mon-mx" ':wq\n'; sleep 1
    tools/type-keys.py "$tmp/mon-mx" 'tr a-z A-Z < /tmp/k.txt\n'; sleep 1
    tools/type-keys.py "$tmp/mon-mx" 'ping -c 2 10.0.2.2 > /tmp/p.txt; echo mynox-ping-$? $(grep -c "bytes from" /tmp/p.txt)\n'
    i=0
    while [ $i -lt $((20 * slow)) ] && ! grep -aq 'mynox-ping-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # /etc's files (mynos-etc: who I am, DHCP's name server), nettools'
    # commands by name (ssh-keygen)
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-etc-$(whoami)-$(grep -c ^nameserver /etc/resolv.conf)\n'
    tools/type-keys.py "$tmp/mon-mx" 'ssh-keygen > /tmp/kg.txt 2>&1; echo mynox-keygen-$?\n'
    i=0
    while [ $i -lt $((30 * slow)) ] && ! grep -aq 'mynox-keygen-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # /proc (procfs, mynos-7wqy.9): pidof finds init and the shell, ps shows
    # the arguments, a static program its own file (env -i too); typed once
    # ssh-keygen is done (typed while it ran, its echo fell into its line)
    tools/type-keys.py "$tmp/mon-mx" 'sleep 30 & echo mynox-proc-$(pidof -s init)-$(pidof sleep | grep -cw $!)-$(ps -o args | grep -c "^sleep 30")-$(env -i /usr/bin/readlink /proc/self/exe)\n'
    # (/proc's line written, before anything else is typed: its echo is
    # not to fall inside the line)
    i=0
    while [ $i -lt $((30 * slow)) ] && ! grep -aq 'mynox-proc-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # the network as ifconfig and route see it (netd's interfaces,
    # mynos-7wqy.16): eth0's address the one netd got, the default route
    # its gateway, setting refused (typed once ssh-keygen and /proc's line
    # are done: what is typed while a program runs is its own)
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-if-$(ifconfig eth0 | grep -o "inet addr:[0-9.]*" | cut -d: -f2)-$(route -n | grep -c "^0.0.0.0 *10.0.2.2 ")-$(grep -c "eth0:" /proc/net/dev)-$(ifconfig eth0 10.9.9.9 2>&1 | grep -c "not permitted")\n'
    i=0
    while [ $i -lt $((30 * slow)) ] && ! grep -aq 'mynox-if-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # sudo (MyNOX's users, mynos-7wqy.36): with no password and no
    # approvals service it says how; with one (user password), it runs as
    # the system's
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-nosudo-$(sudo id -u 2>&1 | grep -c "user password")\n'
    i=0
    while [ $i -lt $((20 * slow)) ] && ! grep -aq 'mynox-nosudo-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    tools/type-keys.py "$tmp/mon-mx" 'user password\n'; sleep $((2 * slow))
    tools/type-keys.py "$tmp/mon-mx" 'mx-sudo-pw\n'; sleep 1
    tools/type-keys.py "$tmp/mon-mx" 'mx-sudo-pw\n'
    i=0
    while [ $i -lt $((20 * slow)) ] && ! grep -aq '^Done' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    tools/type-keys.py "$tmp/mon-mx" 'sudo true\n'; sleep $((2 * slow))
    tools/type-keys.py "$tmp/mon-mx" 'mx-sudo-pw\n'; sleep $((2 * slow))
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-sudo-$(sudo id -u)\n'
    i=0
    while [ $i -lt $((20 * slow)) ] && ! grep -aq 'mynox-sudo-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    # git clone over https, the certificate checked: by tests/mynox's CA,
    # yes; by Mozilla's (/share/cacert.pem, curl's own), no; for another
    # name, no. Then over ssh (nettools' ssh, -o as OpenSSH's), to MyNOX's
    # own sshd with the key just made, and a push back (mynos-7wqy.17)
    if [ -n "$gs" ]; then
        tools/type-keys.py "$tmp/mon-mx" 'cd /tmp; GIT_SSL_CAINFO=/home/user/ca.pem git clone -q https://10.0.2.2:47643/r.git hr; echo mynox-https-$?-$(cat hr/README); git clone -q https://10.0.2.2:47643/r.git h2 2>/dev/null; echo mynox-untrusted-$?; GIT_SSL_CAINFO=/home/user/ca.pem git clone -q https://10.0.2.2:47644/r.git h3 2>/dev/null; echo mynox-wrongname-$?; wget -q -O /tmp/wr https://10.0.2.2:47643/r.git/HEAD 2>/dev/null; echo mynox-wget-$?-$(cut -c1-9 /tmp/wr); cd\n'
        i=0
        while [ $i -lt $((60 * slow)) ] && ! grep -aq 'mynox-wget-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
        tools/type-keys.py "$tmp/mon-mx" 'mkdir -p ~/.ssh; ssh-keygen -y >> ~/.ssh/authorized_keys; cd /tmp; GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new" git clone -q user@localhost:/tmp/hr sr && cd sr && echo three > c && git add c && git -c user.name=M -c user.email=m@l commit -qm three && git push -q origin HEAD:refs/heads/pushed; echo mynox-gitssh-$?-$(git -C /tmp/hr branch | grep -c pushed); cd\n'
        i=0
        while [ $i -lt $((60 * slow)) ] && ! grep -aq 'mynox-gitssh-[0-9]' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    fi
    # SSH: the password given by SSH_ASKPASS, no terminal (sshd makes its
    # host key at its first start: tried again until it answers)
    printf '#!/bin/sh\necho mynox-pw\n' > "$tmp/mx-askpass"; chmod +x "$tmp/mx-askpass"
    i=0
    while [ $i -lt $((30 * slow)) ] && ! grep -aq 'mynox-ssh-ok' "$tmp/logmx-ssh" 2>/dev/null; do
        SSH_ASKPASS="$tmp/mx-askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w \
            ssh -p 47622 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                -o PubkeyAuthentication=no -o ConnectTimeout=10 user@127.0.0.1 \
                'X=ok; echo mynox-ssh-$X $0 $(echo a b | wc -w); [ -t 1 ] || echo mynox-no-$X-tty' < /dev/null >> "$tmp/logmx-ssh" 2>&1 || sleep 2
        i=$((i + 3))
    done
    # and a session with a terminal: ash's prompt, Ctrl-C to its job (the
    # foreground group, through sshd's console)
    if grep -aq 'mynox-ssh-ok' "$tmp/logmx-ssh" 2>/dev/null; then
        (sleep 3; printf 'X=a; [ -t 1 ] && echo mynox-is-$X-tty\r'; sleep 1
         printf 'sleep 30\r'; sleep 2; printf '\003'; sleep 2
         printf 'echo mynox-int-$?\r'; sleep 2; printf 'exit\r'; sleep 1) |
            SSH_ASKPASS="$tmp/mx-askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w \
                ssh -tt -p 47622 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                    -o PubkeyAuthentication=no -o ConnectTimeout=10 user@127.0.0.1 2>&1 |
            tr -d '\r' >> "$tmp/logmx-ssh" || true
        # what a client still sends when its command has ended is not the
        # next session's input (mynos-2sfy): a client that never stops, then
        # a session with no input, which must find none
        mxssh() {
            SSH_ASKPASS="$tmp/mx-askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w \
                ssh -p 47622 -o LogLevel=ERROR -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                    -o PubkeyAuthentication=no -o ConnectTimeout=10 user@127.0.0.1 "$@"
        }
        yes late 2>/dev/null | mxssh true || true
        echo "mynox-late-$(mxssh 'cat; echo end' < /dev/null 2>&1 | head -c 20)" >> "$tmp/logmx-ssh"
    fi
    # MyNOX 1's tools, where built (build/mynox-tools): a C program
    # compiled and run, a project made (mynos-7wqy.4)
    if [ -x build/mynox-tools/usr/bin/tcc ] && grep -aq 'mynox-ssh-ok' "$tmp/logmx-ssh" 2>/dev/null; then
        SSH_ASKPASS="$tmp/mx-askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w \
            ssh -p 47622 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                -o PubkeyAuthentication=no -o ConnectTimeout=10 user@127.0.0.1 \
                'mkdir -p /tmp/p && cd /tmp/p &&
                 printf "#include <stdio.h>\nint main(int c, char ** v) { printf(\"mynox-cc-%%s-%%d\\\\n\", v[1], c); return 0; }\n" > h.c &&
                 cc -o h h.c && ./h ok
                 printf "int twice(int x) { return 2 * x; }\n" > u.c
                 printf "#include <stdio.h>\nint twice(int);\nint main(void) { printf(\"mynox-make-%%d\\\\n\", twice(21)); return 0; }\n" > m.c
                 printf "p: m.o u.o\n\t\$(CC) -o \$@ m.o u.o\n%%.o: %%.c\n\t\$(CC) -c \$<\n" > Makefile
                 make CC=cc > /dev/null && ./p
                 pkg list -i > /dev/null && echo mynox-pkg-0
                 rm -f p *.o; timeout -s KILL 20 make -j4 CC=cc > /dev/null; ./p | sed s/make/makej/' < /dev/null >> "$tmp/logmx-ssh" 2>&1 || true
    fi
    if [ -x build/mynox-tools/usr/bin/git ] && grep -aq 'mynox-ssh-ok' "$tmp/logmx-ssh" 2>/dev/null; then
        SSH_ASKPASS="$tmp/mx-askpass" SSH_ASKPASS_REQUIRE=force DISPLAY=none setsid -w \
            ssh -p 47622 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
                -o PubkeyAuthentication=no -o ConnectTimeout=10 user@127.0.0.1 \
                'mkdir -p /home/user/g && cd /home/user/g && git init -q &&
                 git config user.name MyNOX && git config user.email mynox@localhost &&
                 echo one > a.txt && git add a.txt && git commit -q -m first &&
                 echo two >> a.txt && git commit -q -am second &&
                 echo "mynox-git-$(git log --oneline | wc -l)-$(git diff HEAD~1 | grep -c "^+two")"' \
            < /dev/null >> "$tmp/logmx-ssh" 2>&1 || true
    fi
    sed 's/^/mynox: ssh: /' "$tmp/logmx-ssh" >> "$part" 2>/dev/null || true
    # X, where built (ports/mynox-x, mynos-7wqy.5): startx (displayd's
    # session, Xmynos -rooted, twm, xclock, an xterm under the pointer); a
    # command typed in the xterm writes a file; exit ends the session; the
    # console, back, reads the file
    if [ -x build/mynox-tools/usr/bin/Xmynos ]; then
        tools/type-keys.py "$tmp/mon-mx" '(startx > /tmp/sx.log 2>&1 &)\n'
        sleep $((15 * slow))
        [ -z "${SHOTS:-}" ] || printf 'screendump %s/mynox-x.ppm\n' "$SHOTS" | socat - "UNIX-CONNECT:$tmp/mon-mx" >/dev/null 2>&1 || true
        # X as the only view (Xmynos -rooted -fullscreen): no top bar of
        # displayd's, the screen's top rows X's own (its root, black)
        printf 'screendump %s/mx-x.ppm\n' "$tmp" | socat - "UNIX-CONNECT:$tmp/mon-mx" >/dev/null 2>&1; sleep 1
        python3 - "$tmp/mx-x.ppm" >> "$part" 2>/dev/null <<'PY' || true
import sys
d = open(sys.argv[1], 'rb').read()
f = d.split(b'\n', 3)                       # P6, size, max, pixels
w, h = map(int, f[1].split())
px = f[3]
row = [px[(4 * w + x) * 3:(4 * w + x) * 3 + 3] for x in range(300, 700)]
print('mynox: x: the top rows X\'s, no top bar' if all(p == b'\0\0\0' for p in row) else 'mynox: x: a top bar at the top')
PY
        # the pointer (the PS/2 mouse: QEMU's vmmouse off, -machine
        # vmport=off, which the monitor's mouse_move does not move) off the
        # xterm: what is typed is not its (twm's focus follows the pointer);
        # back on it, it is
        printf 'mouse_move 400 300\n' | socat - "UNIX-CONNECT:$tmp/mon-mx" >/dev/null 2>&1; sleep 1
        tools/type-keys.py "$tmp/mon-mx" 'echo mynox-nofocus > /home/user/nf.txt\n'; sleep 1
        printf 'mouse_move -500 -200\n' | socat - "UNIX-CONNECT:$tmp/mon-mx" >/dev/null 2>&1; sleep 1
        tools/type-keys.py "$tmp/mon-mx" 'echo mynox-x-$((6 * 7)) > /home/user/x.txt; exit\n'
        sleep $((6 * slow))
        tools/type-keys.py "$tmp/mon-mx" 'echo mynox-after-x-$(cat /home/user/x.txt)-$(ls /home/user/nf.txt 2>/dev/null | wc -l)\n'
        i=0
        while [ $i -lt $((20 * slow)) ] && ! grep -aq 'mynox-after-x-' "$tmp/logmx"; do sleep 1; i=$((i + 1)); done
    fi
    # off, as a person does: poweroff (init's power service, the disk
    # written first), a file written just before; QEMU ends by itself
    tools/type-keys.py "$tmp/mon-mx" 'echo mynox-off > /home/user/off.txt; poweroff\n'
    i=0
    while [ $i -lt $((40 * slow)) ] && kill -0 $qemu 2>/dev/null; do sleep 1; i=$((i + 1)); done
    if kill -0 $qemu 2>/dev/null; then
        printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-mx" >/dev/null 2>&1 || true
    else
        echo "mynox: poweroff: QEMU ended by itself" >> "$part"
    fi
    wait $qemu 2>/dev/null || true
    [ -z "$gs" ] || kill $gs 2>/dev/null || true
    tools/in-container.sh dev mtype -i tests/fat/run-mynox.img ::/home/user/off.txt 2>&1 |
        sed 's/^/mynox: poweroff: on the disk: /' >> "$part"
    # (the disk as the host reads it: the file written there; on a line of
    # its own, the log ends with the prompt)
    echo >> "$tmp/logmx"
    tools/in-container.sh dev mtype -i tests/fat/run-mynox.img ::/home/user/mx.txt 2>&1 |
        sed 's/^/mynox: on the disk: /' >> "$tmp/logmx"
    sed 's/^/mynox-log: /' "$tmp/logmx" >> "$part"
    rm -f tests/fat/run-mynox.img
fi
}

sec_mynox_ext2() {
# MyNOX on an ext2 system disk, by choice (FAT stays the default; fstab's
# disk: fatfs hands an ext2 volume to ext2fs): what a person does there,
# as on FAT and more: a symbolic and a hard link, a script's mode,
# names that differ in case, git, make; then the machine stopped with no
# warning (QEMU's quit) after one file written and synced and one not:
# e2fsck must find the volume consistent, and both files there at the
# next start; an orderly poweroff after, e2fsck again. The files' owner
# (uid 1000 against getuid's 0, mynos-goer) is written down, not judged
if [ -f systems/mynox/ramdisk.dsk ] && [ -f tests/fat/fat16.img ] && [ -x build/mynox-tools/usr/bin/git ] &&
   command -v mke2fs >/dev/null 2>&1 && command -v e2fsck >/dev/null 2>&1; then
    mx2=$tmp/mx-ext2.img
    tools/ext2-disk.py make "$mx2" 64 tests/fat/fat16.img > "$tmp/mx2-make.txt" 2>&1
    # (a log for each start: QEMU's serial file begins anew at each)
    mx2_boot() {
        mx2log=$tmp/logmx2-$1
        : > "$mx2log"
        MEM=512 VIRTIO=1 NET=1 DISK=$mx2 tools/run-qemu.sh "$ocamlrun" \
            services/registry/registry services/fs/memrofs/memrofsd systems/mynox/ramdisk.dsk \
            -- -display none -serial null -serial "file:$mx2log" \
            -monitor "unix:$tmp/mon-mx2,server,nowait" &
        qemu=$!
        i=0
        while [ $i -lt $((60 * slow)) ] && ! grep -aq '# $' "$mx2log"; do sleep 1; i=$((i + 1)); done
        sleep 3
    }
    # COMMAND WAITED-FOR: typed at the console, its line awaited
    mx2_say() {
        tools/type-keys.py "$tmp/mon-mx2" "$1\\n"
        i=0
        while [ $i -lt $((60 * slow)) ] && ! grep -aq "$2" "$mx2log"; do sleep 1; i=$((i + 1)); done
    }
    mx2_boot 1
    mx2_say 'cd /home/user; ln -s /etc/passwd pw; echo x > a; ln a b; echo "#!/bin/sh" > s.sh; echo "echo hi" >> s.sh; chmod 755 s.sh; touch Ab ab; echo mx2-fs-$(readlink pw)-$(stat -c %h a)-$(./s.sh)-$(stat -c %a s.sh)-$(ls | grep -ic "^ab$")' 'mx2-fs-[^$]'
    mx2_say 'mkdir g; cd g; git init -q; echo one > f; git add f; git -c user.name=M -c user.email=m@l commit -qm one; echo mx2-git-$(git rev-list --count HEAD)-$(git status --short | wc -l); cd /home/user' 'mx2-git-[0-9]'
    mx2_say 'mkdir p; cd p; echo "int main(void) { return 42; }" > m.c; echo "m: m.c" > Makefile; printf "\tcc -o m m.c" >> Makefile; echo >> Makefile; make > /dev/null; ./m; echo mx2-make-$?; cd /home/user' 'mx2-make-[0-9]'
    mx2_say 'echo mx2-uid-$(stat -c %u /home/user/a)-$(id -u)' 'mx2-uid-[0-9]'
    mx2_say 'echo kept > before.txt; sync; echo also > after.txt; echo mx2-writ$((0))ten' 'mx2-writ0ten'
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-mx2" >/dev/null 2>&1
    wait $qemu 2>/dev/null || true
    e2fsck -fn "$mx2" > "$tmp/mx2-fsck1.txt" 2>&1; echo "mynox-ext2: e2fsck after a stop with no warning: $?" >> "$part"
    mx2_boot 2
    mx2_say 'echo mx2-back-$(cat /home/user/before.txt)-$(cat /home/user/after.txt)-$(cat /home/user/g/f)' 'mx2-back-[a-z]'
    tools/type-keys.py "$tmp/mon-mx2" 'poweroff\n'
    i=0
    while [ $i -lt $((40 * slow)) ] && kill -0 $qemu 2>/dev/null; do sleep 1; i=$((i + 1)); done
    kill -0 $qemu 2>/dev/null && printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-mx2" >/dev/null 2>&1
    wait $qemu 2>/dev/null || true
    e2fsck -fn "$mx2" > "$tmp/mx2-fsck2.txt" 2>&1; echo "mynox-ext2: e2fsck after poweroff: $?" >> "$part"
    # (and the superblock marked clean: s_state, byte 1082, bit 0; init's
    # fs/1 finish before the power goes)
    python3 -c 'import sys; d = open(sys.argv[1], "rb").read(1084); print("mynox-ext2: the superblock clean after poweroff: " + ("yes" if d[1082] & 1 else "no"))' "$mx2" >> "$part" 2>/dev/null || true
    cat "$tmp/logmx2-1" "$tmp/logmx2-2" | tr -d '\r' | grep -aoE 'mx2-(fs|git|make|uid|back)-[^ ]*' | sed 's/^/mynox-ext2: /' >> "$part"
    rm -f "$mx2"
fi
}

sec_pcdevices() {
# the PC's own devices under the whole system, whatever the others have
# (mynos-hzeq): the IDE disk (ata), the NE2000. The host fetches a page
# through the card; a file written just before the shutdown is on the image
# the host reads, whose file system is whole
pc_disk= pc_net= pc_off=
if [ -n "$pc" ] && [ -f system/ramdisk.dsk ] && [ -f tests/fat/fat16.img ]; then
    cp $disk16 tests/fat/run-pc.img
    : > "$tmp/logpc"
    MEM=512 NET=1 HTTP=47186 DISK=tests/fat/run-pc.img tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logpc" \
           -monitor "unix:$tmp/mon-pc,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'mynos:/' "$tmp/logpc" 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
    i=0
    while [ $i -lt 40 ] && ! grep -aq 'netd: address' "$tmp/logpc"; do sleep 0.5; i=$((i + 1)); done
    i=0
    while [ $i -lt 10 ] && [ -z "$pc_net" ]; do
        curl -s -m 5 -i http://127.0.0.1:47186/ | grep -q 'Server: MyNOS httpd' && pc_net=yes
        i=$((i + 1)); [ -n "$pc_net" ] || sleep 1
    done
    tools/type-keys.py "$tmp/mon-pc" 'X=ok; echo pc-$X > /home/user/pc.txt; cat /home/user/pc.txt; shutdown\n'
    i=0
    while [ $i -lt 80 ] && kill -0 $qemu 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
    if kill -0 $qemu 2>/dev/null; then printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-pc" >/dev/null || true
    else pc_off=yes; fi
    wait $qemu || true
    [ "$(tools/in-container.sh dev mtype -i tests/fat/run-pc.img ::/home/user/pc.txt 2>/dev/null)" = pc-ok ] &&
        fsck.fat -n tests/fat/run-pc.img >/dev/null 2>&1 && pc_disk=yes
    cat "$tmp/logpc" >> "$part"
    rm -f tests/fat/run-pc.img
fi
}

# the machine restarted while its virtio sound card plays (mynos-2hd3): QEMU
# gives the new system's soundd the periods the old one had offered, which it
# must leave out; it ended at the first sound of the second start (with the
# sound into a file: QEMU's "none" gives nothing back)
sec_sound_restart() {
sound_restart=
[ "${ARCH:-i386}" != aarch64 ] && [ -f system/ramdisk.dsk ] || return 0
: > "$tmp/logsr"
MEM=512 SOUND="wav:$tmp/sr.wav" SOUNDCARD=virtio tools/run-qemu.sh "$ocamlrun" \
    services/registry/registry services/fs/memrofs/memrofsd \
    system/ramdisk.dsk \
    -- -display none -serial null -serial "file:$tmp/logsr" \
       -monitor "unix:$tmp/mon-sr,server,nowait" &
qemu=$!
for n in 1 2 3; do
    # (the prompt of this start: the console writes it again at each key)
    i=0
    while [ $i -lt 120 ] && ! awk -v n=$n '/Welcome to MyNOS/ { k++; s = p = 0 }
            /soundd: virtio sound/ { s = 1 } /mynos:\// { p = 1 }
            END { exit !(k == n && s && p) }' "$tmp/logsr"; do
        sleep 0.5; i=$((i + 1))
    done
    sleep 2
    tools/type-keys.py "$tmp/mon-sr" 'play -t 440 6000\n'; sleep 3
    [ $n = 3 ] || printf 'system_reset\n' | socat - "UNIX-CONNECT:$tmp/mon-sr" >/dev/null || true
done
printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-sr" >/dev/null || true
wait $qemu || true
[ "$(grep -ac 'soundd: virtio sound' "$tmp/logsr")" = 3 ] && ! grep -aq 'soundd (pid [0-9]*) ended' "$tmp/logsr" &&
    python3 -c 'import array, sys
b = open(sys.argv[1], "rb").read()[44:]; a = array.array("h", b[:len(b) // 2 * 2])
sys.exit(max(a[-88200:], default=0) < 1000)' "$tmp/sr.wav" &&
    sound_restart=yes
}

sec_virtio() {
# virtio devices only (mynos-btq.2): a keyboard (the PC's controller is
# off: every key typed here comes through consoled's virtio driver), a
# disk, which vblkd serves as vblk0
# and fatfs mounts as /home/user (a file written there is on the image the
# host reads), and a network card, which netd takes instead of the
# NE2000 (httpd answers the host through it); a GPU and a tablet, for
# the graphical session (no VGA: a click on the welcome window's Clock
# button, through QMP, opens the clock)
virtio_disk= virtio_net= virtio_gui=
if [ -f system/ramdisk.dsk ] && [ -f system/vblkd ] && [ -f tests/fat/fat16.img ]; then
    cp $disk16 tests/fat/run-virtio.img
    : > "$tmp/logv"
    MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logv" \
           -machine pc,i8042=off -vga none -device virtio-gpu-pci \
           -device virtio-keyboard-pci -device virtio-tablet-pci \
           -qmp "unix:$tmp/qmp-v,server,nowait" \
           -drive "file=tests/fat/run-virtio.img,format=raw,if=none,id=vd" \
           -device virtio-blk-pci,drive=vd \
           -netdev user,id=vn,hostfwd=tcp:127.0.0.1:47181-:80 \
           -device virtio-net-pci,netdev=vn \
           -monitor "unix:$tmp/mon-v,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'mynos:/' "$tmp/logv" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-v" 'X=ok; echo virtio-$X > /home/user/v.txt; cat /home/user/v.txt\n'; sleep 3
    i=0
    while [ $i -lt 20 ] && ! grep -aq 'netd: address' "$tmp/logv"; do sleep 0.5; i=$((i + 1)); done
    curl -s -m 5 -i http://127.0.0.1:47181/ | grep -q 'Server: MyNOS httpd' && virtio_net=yes
    qmp() { printf '{"execute":"qmp_capabilities"}\n%s\n' "$1" |
                socat -t1 - "UNIX-CONNECT:$tmp/qmp-v" >/dev/null; sleep 0.3; }
    tools/type-keys.py "$tmp/mon-v" 'gui\n'; sleep 8
    # the welcome window's Clock button, clicked again while no Clock shows
    # (a loaded machine draws the welcome window late), then the screen
    # looked at until the Clock is drawn: at most 8 tries
    click_clock=yes i=0
    while [ $i -lt 8 ]; do
        if [ -n "$click_clock" ]; then
            qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"abs","data":{"axis":"x","value":7454}},{"type":"abs","data":{"axis":"y","value":18271}}]}}'
            qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"btn","data":{"down":true,"button":"left"}}]}}'
            qmp '{"execute":"input-send-event","arguments":{"events":[{"type":"btn","data":{"down":false,"button":"left"}}]}}'
        fi
        sleep 3
        printf 'screendump %s\n' "$tmp/gv.ppm" | socat - "UNIX-CONNECT:$tmp/mon-v" >/dev/null; sleep 1
        # 0: the Clock, focused, a hand on its dial; 2: no Clock yet
        rc=0
        python3 - "$tmp/gv.ppm" <<'PY' || rc=$?
import sys
d = open(sys.argv[1], "rb").read()
parts = d.split(b"\n", 3)
w, h = map(int, parts[1].split())
pix = parts[3]
def px(x, y):
    i = (y * w + x) * 3
    return (pix[i] << 16) | (pix[i + 1] << 8) | pix[i + 2]
if (w, h) != (1024, 768): sys.exit(1)
if px(150, 114) != 0x2D6CA2: sys.exit(2)          # the Clock's title bar, focused
sys.exit(0 if px(214, 236) != px(214, 300) else 1)  # a hand, on the dial
PY
        case $rc in 0) virtio_gui=yes; break ;; 2) click_clock=yes ;; *) click_clock= ;; esac
        i=$((i + 1))
    done
    # (the session holds the keys: QEMU is stopped from its monitor, which
    # closes the disk's image with what was written)
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-v" >/dev/null || true
    wait $qemu || true
    [ "$(tools/in-container.sh dev mtype -i tests/fat/run-virtio.img ::/home/user/v.txt 2>/dev/null)" = virtio-ok ] &&
        virtio_disk=yes
    cat "$tmp/logv" >> "$part"
    rm -f tests/fat/run-virtio.img
fi
}

sec_raspi() {
pi3_run raspi3b raspi
raspi_disk=$p_disk raspi_fb=$p_fb raspi_gui=$p_gui raspi_text=$p_text raspi_off=$p_off
}
sec_raspi3ap() {
# the same on QEMU's Pi 3 A+, 512 MB: the nearest to a Zero 2 W (mynos-b66o.1),
# with a USB keyboard and mouse on its DWC2 (mynos-b66o.5: QEMU puts them
# behind a full-speed hub of its own), a line typed on the keyboard
pi3_run raspi3ap raspi3ap
raspi3ap_disk=$p_disk raspi3ap_fb=$p_fb raspi3ap_gui=$p_gui raspi3ap_text=$p_text raspi3ap_off=$p_off
}
pi3_run() {   # MACHINE TAG: p_disk p_fb p_gui p_text p_off
# a Raspberry Pi 3 (QEMU raspi3b, mynos-btq.7; AArch64 only): kernel8.img,
# the UART the terminal (no keyboard: the keys come through it), an SD
# card on the SDHOST (mynos-b66o.3) with a partition table (fatfs's /home/user on its first partition: a
# file written there is on the image the host reads), the console drawn
# on the framebuffer, the graphical session on it and back (Ctrl-Alt-End
# from the terminal: no mouse), then the
# watchdog's power off ending QEMU
p_disk= p_fb= p_gui= p_text= p_off= usbdev=
[ "$1" = raspi3ap ] && usbdev="-device usb-kbd -device usb-mouse"
if [ "${ARCH:-i386}" = aarch64 ] && [ -f build/aarch64/kernel8.img ] &&
   [ -f system/sdhcid ] && [ -f tests/fat/fat16.img ]; then
    python3 - $disk16 tests/fat/run-raspi.img ${EXT2DISK:+ext2} <<'PY'
import struct, sys
data = open(sys.argv[1], 'rb').read()
mbr = bytearray(512)
mbr[446:462] = struct.pack('<B3sB3sII', 0, b'\xfe\xff\xff', 0x83 if sys.argv[3:] else 0x06, b'\xfe\xff\xff', 2048, len(data) // 512)
mbr[510:512] = b'\x55\xaa'
img = bytes(mbr) + bytes(2048 * 512 - 512) + data
open(sys.argv[2], 'wb').write(img + bytes(32 * 1024 * 1024 - len(img)))
PY
    : > "$tmp/logpi"
    echo "== $1" >> "$part"
    MACHINE=$1 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -monitor "unix:$tmp/mon-pi,server,nowait" \
           -chardev "socket,id=ru,host=127.0.0.1,port=47190,server=on,wait=off,logfile=$tmp/logpi" \
           -serial null -serial chardev:ru $usbdev \
           -drive "file=tests/fat/run-raspi.img,format=raw,if=sd" &
    qemu=$!
    # the terminal: a line typed a key at a time (the UART has no FIFO's
    # patience for a burst while the shell starts)
    rtype() { python3 - "$1" <<'PY'
import socket, sys, time
s = socket.create_connection(("127.0.0.1", 47190))
t = sys.argv[1].replace("\\n", "\r").replace("\\e", "\x1b")
# (an escape sequence in one piece, as a terminal sends it)
for ch in ([t] if "\x1b" in t else t):
    s.send(ch.encode()); time.sleep(0.05)
s.close()
PY
    }
    # the screen: its size, and whether it shows what is asked
    rshot() {
        printf 'screendump %s\n' "$tmp/pi.ppm" | socat - "UNIX-CONNECT:$tmp/mon-pi" >/dev/null; sleep 1
        python3 - "$tmp/pi.ppm" "$1" <<'PY'
import sys
d = open(sys.argv[1], "rb").read()
parts = d.split(b"\n", 3)
w, h = map(int, parts[1].split())
pix = parts[3]
def px(x, y):
    i = (y * w + x) * 3
    return (pix[i] << 16) | (pix[i + 1] << 8) | pix[i + 2]
if sys.argv[2] == "text":       # 80 x 25 cells: some light grey (programs' text)
    ok = (w, h) == (640, 400) and any(px(x, y) == 0xAAAAAA for y in range(0, 400, 2) for x in range(0, 640, 2))
else:                           # the session: its top bar
    ok = (w, h) == (1024, 768) and px(500, 5) != 0 and px(500, 5) == px(600, 5)
sys.exit(0 if ok else 1)
PY
    }
    i=0
    while [ $i -lt 90 ] && ! grep -aq 'mynos:/' "$tmp/logpi" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    rtype "X=ok; echo $2-\$X > /home/user/r.txt; cat /home/user/r.txt; free\\n"; sleep 5
    [ -n "$usbdev" ] && { tools/type-keys.py "$tmp/mon-pi" 'X=ok; echo dwc2keys-$X\n'; sleep 4; }
    rshot text && p_fb=yes
    rtype 'gui\n'
    i=0
    while [ $i -lt 30 ]; do sleep 3; rshot gui && { p_gui=yes; break; }; i=$((i + 1)); done
    sleep 3
    # Ctrl-Alt-End, a terminal's: the session ends. Typed again if it goes on
    # after 20 s or so: on processors with much else to do the sequence's bytes
    # reach displayd more than 0.3 s apart, an Escape and some text (one in
    # eight, eight machines on four processors: mynos-6rmr)
    i=0
    while [ $i -lt 20 ]; do
        [ $((i % 5)) -eq 0 ] && { rtype '\e[1;7F'; [ $i -gt 0 ] && echo "note: Ctrl-Alt-End typed again" >> "$part"; }
        sleep 3; rshot text && { p_text=yes; break; }; i=$((i + 1))
    done
    # (typed again until QEMU ends: a line typed as the session ends may
    # still go to displayd's keys)
    i=0
    while [ $i -lt 60 ] && kill -0 $qemu 2>/dev/null; do
        [ $((i % 20)) -eq 0 ] && rtype 'shutdown\n'
        sleep 1; i=$((i + 1))
    done
    if kill -0 $qemu 2>/dev/null; then
        printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-pi" >/dev/null || true
    else p_off=yes; fi
    wait $qemu || true
    [ "$(tools/in-container.sh dev mtype -i tests/fat/run-raspi.img@@1M ::/home/user/r.txt 2>/dev/null)" = "$2-ok" ] &&
        p_disk=yes
    cat "$tmp/logpi" >> "$part"
    rm -f tests/fat/run-raspi.img
fi
}

sec_raspi4() {
# a Raspberry Pi 4 (QEMU raspi4b, mynos-btq.8; AArch64 only): the same
# kernel8.img finds the GIC-400; the SD card (QEMU's model puts it on the
# Arasan controller, a real Pi 4 on its EMMC2: sdhcid tries both), a
# file written there, the power off
raspi4_disk= raspi4_off=
if [ "${ARCH:-i386}" = aarch64 ] && [ -f build/aarch64/kernel8.img ] &&
   [ -f system/sdhcid ] && [ -f tests/fat/fat16.img ]; then
    cp $disk16 tests/fat/run-raspi4.img
    : > "$tmp/logpi4"
    MACHINE=raspi4b tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -monitor "unix:$tmp/mon-pi4,server,nowait" \
           -chardev "socket,id=ru4,host=127.0.0.1,port=47191,server=on,wait=off,logfile=$tmp/logpi4" \
           -serial null -serial chardev:ru4 \
           -drive "file=tests/fat/run-raspi4.img,format=raw,if=sd" &
    qemu=$!
    r4type() { python3 - "$1" <<'PY'
import socket, sys, time
s = socket.create_connection(("127.0.0.1", 47191))
for ch in sys.argv[1].replace("\\n", "\r"):
    s.send(ch.encode()); time.sleep(0.05)
s.close()
PY
    }
    i=0
    while [ $i -lt 90 ] && ! grep -aq 'mynos:/' "$tmp/logpi4" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    sleep 5
    r4type 'X=ok; echo raspi4-$X > /home/user/r4.txt; cat /home/user/r4.txt\n'; sleep 5
    i=0
    while [ $i -lt 60 ] && kill -0 $qemu 2>/dev/null; do
        [ $((i % 20)) -eq 0 ] && r4type 'shutdown\n'
        sleep 1; i=$((i + 1))
    done
    if kill -0 $qemu 2>/dev/null; then
        printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-pi4" >/dev/null || true
    else raspi4_off=yes; fi
    wait $qemu || true
    [ "$(tools/in-container.sh dev mtype -i tests/fat/run-raspi4.img ::/home/user/r4.txt 2>/dev/null)" = raspi4-ok ] &&
        raspi4_disk=yes
    cat "$tmp/logpi4" >> "$part"
    rm -f tests/fat/run-raspi4.img
fi
}

sec_ohci() {
# OHCI (mynos-gnfg): EHCI's companion on AMD's chipsets and older PCs (the
# ASUS X501U's). QEMU's ICH9 EHCI with a pci-ohci as its companion: a USB
# 1.1 keyboard and mouse on EHCI's ports, handed by EHCI to OHCI, which
# drives them (a line typed on that keyboard); a USB stick on another OHCI
# of its own (bulk transfers): mounted at /mnt/usb0, a file read
if [ "${ARCH:-i386}" != aarch64 ] && [ -f system/usbd ]; then
    : > "$tmp/logohci"
    cp $disk16 "$tmp/ohcidisk.img"
    cp tests/fat/fat16.img "$tmp/ohcistick.img"
    DISK=$tmp/ohcidisk.img MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logohci" \
           -monitor "unix:$tmp/mon-ohci,server,nowait" \
           -device ich9-usb-ehci1,id=ehci \
           -device pci-ohci,id=ohci,masterbus=ehci.0,firstport=0,num-ports=6 \
           -device usb-kbd,usb_version=1,bus=ehci.0,port=1 \
           -device usb-mouse,usb_version=1,bus=ehci.0,port=2 \
           -device pci-ohci,id=ohci2 \
           -drive "if=none,id=ostick,file=$tmp/ohcistick.img,format=raw" \
           -device usb-storage,bus=ohci2.0,port=1,drive=ostick &
    qemu=$!
    i=0
    while [ $i -lt 90 ] && ! { grep -aq 'fatfs: fatfs-usb0 mounted' "$tmp/logohci" &&
                               grep -aq 'mynos:/' "$tmp/logohci"; } 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    sleep 3
    tools/type-keys.py "$tmp/mon-ohci" 'X=ok; echo ohcikeys-$X\n'; sleep 3
    tools/type-keys.py "$tmp/mon-ohci" 'cat /mnt/usb0/home/user/hello.txt; echo ohci-stick-read-$?\n'
    # (typed key by key: on a loaded machine 4 s were not enough)
    i=0
    while [ $i -lt 30 ] && ! grep -aq '^ohci-stick-read-' "$tmp/logohci"; do sleep 1; i=$((i + 1)); done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-ohci" >/dev/null || true
    wait $qemu || true
    cat "$tmp/logohci" >> "$part"
fi
}

sec_uhci() {
# UHCI (mynos-r9g1): EHCI's companion on Intel's chipsets. The same with an
# ICH9's EHCI and two of its UHCIs: a USB 1.1 keyboard, a hub behind it with
# a mouse, a low-speed keyboard made of a script (tests/usb/fakedev.py); a USB
# stick on a UHCI of its own
if [ "${ARCH:-i386}" != aarch64 ] && [ -f system/usbd ]; then
    : > "$tmp/loguhci"
    cp $disk16 "$tmp/uhcidisk.img"
    cp tests/fat/fat16.img "$tmp/uhcistick.img"
    rm -f "$tmp/ulow" "$tmp/ulow.go"
    python3 tests/usb/fakedev.py "$tmp/ulow" 200 lowkbd > "$tmp/ulow.out" 2>&1 & ulow=$!
    i=0; while [ $i -lt 20 ] && [ ! -S "$tmp/ulow" ]; do sleep 0.5; i=$((i + 1)); done
    DISK=$tmp/uhcidisk.img MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/loguhci" \
           -monitor "unix:$tmp/mon-uhci,server,nowait" \
           -device ich9-usb-ehci1,id=ehci \
           -device ich9-usb-uhci1,id=uhci,masterbus=ehci.0,firstport=0,multifunction=on \
           -device ich9-usb-uhci2,masterbus=ehci.0,firstport=2 \
           -device usb-kbd,usb_version=1,bus=ehci.0,port=1 \
           -device usb-hub,bus=ehci.0,port=3 -device usb-mouse,usb_version=1,bus=ehci.0,port=3.2 \
           -chardev "socket,id=ulow,path=$tmp/ulow" -device usb-redir,bus=ehci.0,port=2,chardev=ulow \
           -device piix3-usb-uhci,id=uhci2 \
           -drive "if=none,id=ustick,file=$tmp/uhcistick.img,format=raw" \
           -device usb-storage,bus=uhci2.0,port=1,drive=ustick &
    qemu=$!
    i=0
    while [ $i -lt 90 ] && ! { grep -aq 'fatfs: fatfs-usb0 mounted' "$tmp/loguhci" &&
                               grep -aq 'mynos:/' "$tmp/loguhci"; } 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    sleep 3
    tools/type-keys.py "$tmp/mon-uhci" 'X=ok; echo uhcikeys-$X\n'; sleep 3
    tools/type-keys.py "$tmp/mon-uhci" 'cat /mnt/usb0/home/user/hello.txt; echo uhci-stick-read-$?\n'
    # (typed key by key: on a loaded machine 4 s were not enough)
    i=0
    while [ $i -lt 30 ] && ! grep -aq '^uhci-stick-read-' "$tmp/loguhci"; do sleep 1; i=$((i + 1)); done
    : > "$tmp/ulow.go"
    i=0; while [ $i -lt 20 ] && ! grep -aq '^lowkeys' "$tmp/loguhci"; do sleep 1; i=$((i + 1)); done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-uhci" >/dev/null || true
    wait $qemu || true
    kill $ulow 2>/dev/null || true; wait $ulow 2>/dev/null || true
    cat "$tmp/loguhci" >> "$part"
fi
}

sec_hwsupport() {
# hwsupport (mynos-ypwd): its table on the host (tests/hwsupport, run at
# the build: made-up and QEMU devices classified, the repository's table
# without faults),
# then in a PC with virtio's disk and network card, an e1000 (no driver),
# QEMU's xHCI with a keyboard and a mouse behind a hub, an HD Audio card,
# its standard VGA and a pci-testdev (not in the table): each classified,
# its driver running or not; and a table of the test's own, whose drivers
# are not there or found nothing; then the Hardware window (mynos-hb75,
# tests/hwsupport/window.py): devices plugged in and taken out, said
if [ -n "$pc" ] && [ -f system/ramdisk.dsk ] && [ -f system/usbd ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/loghw"
    # (the host's result into the lane's log itself: QEMU's serial file
    # begins empty)
    cat tests/hwsupport/result.txt >> "$part" 2>/dev/null || echo "hwsupport-host: no result (make -C tests/hwsupport)" >> "$part"
    cp $disk16 "$tmp/hwdisk.img"
    tools/in-container.sh dev mcopy -i "$tmp/hwdisk.img" tests/hwsupport/qemu-table.txt ::/home/user/hwt.txt
    VIRTIO=1 USB=1 NET=1 SOUNDCARD=hda SOUND="wav:$tmp/hw.wav" DISK=$tmp/hwdisk.img MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/loghw" \
           -monitor "unix:$tmp/mon-hw,server,nowait" \
           -qmp "unix:$tmp/qmp-hw,server,nowait" \
           -netdev user,id=e1 -device e1000,netdev=e1 -device pci-testdev &
    qemu=$!
    i=0
    while [ $i -lt 90 ] && ! { grep -aq 'mynos:/' "$tmp/loghw" && grep -aq 'netd: address' "$tmp/loghw"; } 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    sleep $((5 * slow))
    tools/type-keys.py "$tmp/mon-hw" 'hwsupport --check; hwsupport; echo hw-end-1\n'
    i=0; while [ $i -lt 60 ] && ! grep -aq '^hw-end-1' "$tmp/loghw"; do sleep 1; i=$((i + 1)); done
    tools/type-keys.py "$tmp/mon-hw" 'hwsupport --all; echo hw-end-2\n'
    i=0; while [ $i -lt 60 ] && ! grep -aq '^hw-end-2' "$tmp/loghw"; do sleep 1; i=$((i + 1)); done
    tools/type-keys.py "$tmp/mon-hw" 'hwsupport --table /home/user/hwt.txt; echo hw-end-3\n'
    i=0; while [ $i -lt 60 ] && ! grep -aq '^hw-end-3' "$tmp/loghw"; do sleep 1; i=$((i + 1)); done
    cp tests/fat/fat16.img "$tmp/hwstick.img"
    tools/type-keys.py "$tmp/mon-hw" 'gui\n'
    SLOW=$slow python3 tests/hwsupport/window.py "$tmp/mon-hw" "$tmp/qmp-hw" "$tmp" "$tmp/hwstick.img" >> "$part" 2>&1 || true
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-hw" >/dev/null || true
    wait $qemu || true
    cat "$tmp/loghw" >> "$part"
fi
}

sec_e1000e() {
# a PC's Intel Ethernet (e1000e.c, mynos-e8c3) on QEMU's 82574L: an
# address by DHCP, 3 MB fetched from the host and given back, their sum
# the same; then the cable taken out and put in again. An I219's own part
# (its PHY, its reset) is seen on a real PC only
e1k_same= e1k_cable=
if [ -n "$pc" ] && [ -f system/ramdisk.dsk ]; then
    : > "$tmp/loge1k"; mkdir -p "$tmp/e1k"
    python3 -c 'import random, sys
random.seed(1); sys.stdout.buffer.write(random.randbytes(3000000))' > "$tmp/e1k/big"
    python3 tests/net/putget.py "$tmp/e1k" 47188 > "$tmp/e1k.out" 2>&1 & e1kh=$!
    MEM=512 tools/run-qemu.sh "$ocamlrun" services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/loge1k" -monitor "unix:$tmp/mon-e1k,server,nowait" \
           -netdev user,id=e1 -device e1000e,netdev=e1,id=e1k &
    qemu=$!
    i=0; while [ $i -lt 90 ] && ! { grep -aq 'mynos:/' "$tmp/loge1k" && grep -aq 'netd: address' "$tmp/loge1k"; }; do sleep 1; i=$((i + 1)); done
    tools/type-keys.py "$tmp/mon-e1k" 'fetch -o /tmp/big http://10.0.2.2:47188/big; fetch -X PUT -d @/tmp/big http://10.0.2.2:47188/back; echo e1k-end-$?\n'
    i=0; while [ $i -lt 90 ] && ! grep -aq '^e1k-end-' "$tmp/loge1k"; do sleep 1; i=$((i + 1)); done
    cmp -s "$tmp/e1k/big" "$tmp/e1k/back" && e1k_same=yes
    printf 'set_link e1k off\n' | socat - "UNIX-CONNECT:$tmp/mon-e1k" >/dev/null || true
    i=0; while [ $i -lt 20 ] && ! grep -aq 'e1000e: link down' "$tmp/loge1k"; do sleep 1; i=$((i + 1)); done
    printf 'set_link e1k on\n' | socat - "UNIX-CONNECT:$tmp/mon-e1k" >/dev/null || true
    i=0; while [ $i -lt 30 ] && [ "$(grep -ac 'e1000e: link up' "$tmp/loge1k")" -lt 2 ]; do sleep 1; i=$((i + 1)); done
    sleep 2
    tools/type-keys.py "$tmp/mon-e1k" 'fetch -o /tmp/b2 http://10.0.2.2:47188/big; fetch -X PUT -d @/tmp/b2 http://10.0.2.2:47188/back2; echo e1k-again-$?\n'
    i=0; while [ $i -lt 40 ] && ! grep -aq '^e1k-again-' "$tmp/loge1k"; do sleep 1; i=$((i + 1)); done
    cmp -s "$tmp/e1k/big" "$tmp/e1k/back2" && e1k_cable=yes
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-e1k" >/dev/null || true
    wait $qemu || true
    kill $e1kh 2>/dev/null || true; wait $e1kh 2>/dev/null || true
    cat "$tmp/loge1k" >> "$part"
fi
}

sec_usbdev() {
# A USB device made of a script (tests/usb/fakedev.py, QEMU's usb-redir),
# borrowed from usbd by tests/usb/usbdev after a person's yes (mynos-z9hq):
# interrupt OUT, and its reports back; on xHCI its microphone's and its
# speaker's streams, sample by sample. The PCs: another on OHCI, and a
# high-speed one on EHCI (its streams in iTDs, mynos-3a9g.116.3.1.1), and
# one on UHCI (mynos-r9g1).
# The xHCI's is on the machine's second one, the first has a mouse: a
# laptop with Thunderbolt is such (mynos-gx3x.2)
if [ -f system/usbd ] && [ -x tests/usb/usbdev ]; then
    : > "$tmp/logudev"; uds= udn=
    uhc="-device qemu-xhci,id=uhc0 -device usb-mouse,bus=uhc0.0"
    case ${ARCH:-i386} in aarch64) uhcs=qemu-xhci ;; *) uhcs="qemu-xhci pci-ohci usb-ehci piix3-usb-uhci" ;; esac
    cp $disk16 tests/fat/run-usbdev.img
    tools/in-container.sh dev mcopy -i tests/fat/run-usbdev.img tests/usb/usbdev ::/home/user/usbdev
    n=0
    for c in $uhcs; do
        n=$((n + 1)); rm -f "$tmp/udev$n"
        ufast=; [ "$c" = usb-ehci ] && ufast=high
        python3 tests/usb/fakedev.py "$tmp/udev$n" 200 $ufast > "$tmp/udev$n.out" 2>&1 & uds="$uds $!"
        udn="$udn $n"
        uhc="$uhc -device $c,id=uhc$n -chardev socket,id=ur$n,path=$tmp/udev$n -device usb-redir,bus=uhc$n.0,chardev=ur$n"
        i=0; while [ $i -lt 20 ] && [ ! -S "$tmp/udev$n" ]; do sleep 0.5; i=$((i + 1)); done
    done
    DISK=tests/fat/run-usbdev.img MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logudev" \
           -monitor "unix:$tmp/mon-udev,server,nowait" \
           $uhc &
    qemu=$!
    i=0
    while [ $i -lt 90 ] && ! grep -aq 'mynos:/' "$tmp/logudev"; do sleep 1; i=$((i + 1)); done
    sleep 3
    for n in $udn; do
        uprod=; [ $n = 3 ] && uprod=" 2"                 # (EHCI's: fakedev.py's high-speed one)
        [ $n = 4 ] && uprod=" 1 3"                       # (UHCI's: the third of the full-speed ones)
        tools/type-keys.py "$tmp/mon-udev" "/home/user/usbdev $n$uprod &\n"; sleep 3
        tools/type-keys.py "$tmp/mon-udev" "approve $n y\n"
        i=0; while [ $i -lt 40 ] && ! grep -aq "usbdev $n: done" "$tmp/logudev"; do sleep 1; i=$((i + 1)); done
    done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-udev" >/dev/null || true
    wait $qemu || true
    kill $uds 2>/dev/null || true
    wait $uds 2>/dev/null || true
    grep -a '^usbd: ' "$tmp/logudev" | sed 's/^/usbdev-machine /' > "$tmp/udevm.out" || true
    cat "$tmp/udevm.out" >> "$tmp/logudev"
    sed 's/^/fakedev /' "$tmp/udev1.out" >> "$tmp/logudev"
    [ -f "$tmp/udev3.out" ] && sed 's/^/fakedev3 /' "$tmp/udev3.out" >> "$tmp/logudev"
    cat "$tmp/logudev" >> "$part"
fi
}

sec_usbhub() {
# A hub made of a script (tests/usb/fakedev.py hub, on xHCI): its port 2
# with an over-current for 2.5 s, its port 3 for good, each cutting its
# port's power; usbd powers port 2 again once it is over, port 3 tried
# later and later, then every 30 s (mynos-cp8r: a mixer on a Pi 400 cut
# its internal hub's ports, the keyboard's too, until a restart)
if [ -f system/usbd ]; then
    : > "$tmp/loguhub"; rm -f "$tmp/uhub"
    python3 tests/usb/fakedev.py "$tmp/uhub" 120 hub > "$tmp/uhub.out" 2>&1 & uhd=$!
    i=0; while [ $i -lt 20 ] && [ ! -S "$tmp/uhub" ]; do sleep 0.5; i=$((i + 1)); done
    MEM=512 tools/run-qemu.sh "$ocamlrun" services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/loguhub" -monitor "unix:$tmp/mon-uhub,server,nowait" \
           -device qemu-xhci,id=uhh -chardev socket,id=urh,path=$tmp/uhub -device usb-redir,bus=uhh.0,chardev=urh &
    qemu=$!
    i=0; while [ $i -lt 90 ] && ! grep -aq 'over-current again and again' "$tmp/loguhub"; do sleep 1; i=$((i + 1)); done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-uhub" >/dev/null || true
    wait $qemu || true
    kill $uhd 2>/dev/null || true; wait $uhd 2>/dev/null || true
    sed 's/^/fakehub /' "$tmp/uhub.out" >> "$tmp/loguhub"
    cat "$tmp/loguhub" >> "$part"
fi
}

sec_eject() {
# A USB stick taken out safely (mynos-e35k.12): refused while a program has
# a file open there; then written, unmounted and let go (the image read on
# the host at once, still plugged in); not mounted again by itself; taken
# out and put in again, mounted again, the file there
if [ -f system/umsd ] || [ -f services/umsd/umsd ]; then
    : > "$tmp/logeject"; cp $disk16 "$tmp/ejdisk.img"; cp tests/fat/fat16.img "$tmp/ejstick.img"
    DISK=$tmp/ejdisk.img MEM=512 tools/run-qemu.sh "$ocamlrun" services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logeject" -monitor "unix:$tmp/mon-eject,server,nowait" \
           -device qemu-xhci,id=ejx &
    qemu=$!
    emon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$tmp/mon-eject" >/dev/null; }
    etype() { tools/type-keys.py "$tmp/mon-eject" "$1\\n"; }
    ewait() { i=0; while [ $i -lt $1 ] && [ "$(grep -acE "$2" "$tmp/logeject")" -lt "${3:-1}" ]; do sleep 0.5; i=$((i + 1)); done; }
    ewait 180 'mynos:/'; sleep 1
    emon "drive_add 0 if=none,id=ejs,file=$tmp/ejstick.img,format=raw"
    emon "device_add usb-storage,bus=ejx.0,port=1,drive=ejs,id=ejdev"
    ewait 120 'fatfs-usb0 mounted at /mnt/usb0'; sleep 1
    etype 'sleep 12 < /mnt/usb0/home/user/hello.txt &'; sleep 1
    etype 'eject usb0; echo eject-busy-$?'; ewait 20 '^eject-busy-'
    sleep 13
    etype 'echo kept > /mnt/usb0/kept.txt; eject usb0; echo eject-done-$?'; ewait 40 '^eject-done-'
    mcopy -n -o -i "$tmp/ejstick.img" ::/kept.txt "$tmp/ejkept" 2>/dev/null &&
        echo "eject-host: $(tr -d '\r\n' < "$tmp/ejkept")" > "$tmp/ejhost"
    sleep 5; etype 'eject; echo eject-list-$?'; ewait 20 '^eject-list-'
    emon "device_del ejdev"; sleep 3
    emon "drive_add 0 if=none,id=ejs2,file=$tmp/ejstick.img,format=raw"
    emon "device_add usb-storage,bus=ejx.0,port=1,drive=ejs2,id=ejdev2"
    ewait 120 'fatfs-usb[0-9] mounted at /mnt/usb' 2; sleep 1
    etype 'cat /mnt/usb*/kept.txt; echo eject-again-$?'; ewait 20 '^eject-again-'
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-eject" >/dev/null || true
    wait $qemu || true
    cat "$tmp/logeject" "$tmp/ejhost" >> "$part" 2>/dev/null
fi
}

sec_usbhub3() {
# A USB 3 hub made of a script (fakedev.py hub3, on xHCI; mynos-e35k.2):
# told its depth, a port's device enabled by a reset, an inactive link by
# a warm one; then an over-current's port powered again, and a device
# that comes later. (The devices themselves are not there: each gets as
# far as its address, asked through the hub)
if [ -f system/usbd ]; then
    : > "$tmp/loguhub3"; rm -f "$tmp/uhub3"
    python3 tests/usb/fakedev.py "$tmp/uhub3" 120 hub3 > "$tmp/uhub3.out" 2>&1 & uhd=$!
    i=0; while [ $i -lt 20 ] && [ ! -S "$tmp/uhub3" ]; do sleep 0.5; i=$((i + 1)); done
    MEM=512 tools/run-qemu.sh "$ocamlrun" services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/loguhub3" -monitor "unix:$tmp/mon-uhub3,server,nowait" \
           -device qemu-xhci,id=uh3 -chardev socket,id=ur3,path=$tmp/uhub3 -device usb-redir,bus=uh3.0,chardev=ur3 &
    qemu=$!
    i=0; while [ $i -lt 60 ] && ! grep -aqE 'usbd: port [0-9]+\.3: powered again' "$tmp/loguhub3"; do sleep 1; i=$((i + 1)); done
    sleep 2
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-uhub3" >/dev/null || true
    wait $qemu || true
    kill $uhd 2>/dev/null || true; wait $uhd 2>/dev/null || true
    # (from its last reset on: before it, what a PC's BIOS asked)
    awk '/hub3: reset/ { n = 0; next } { l[n++] = $0 } END { for (i = 0; i < n; i++) print "fakehub3 " l[i] }' \
        "$tmp/uhub3.out" >> "$tmp/loguhub3"
    cat "$tmp/loguhub3" >> "$part"
fi
}

sec_usb() {
# the USB (usbd, mynos-btq.8.2-3; AArch64's virt, as a Pi 4's VL805 is
# one more xHCI): QEMU's qemu-xhci with a USB keyboard behind a USB hub
# (a Pi 400's keyboard is behind the VL805's hub) and a USB mouse
# only (no virtio ones), one processor (the suites run side by side: the
# load), a line typed on the keyboard; in the graphical
# session the mouse moved onto the welcome window's Clock button and
# clicked: the Clock opens. Before the session, a USB stick put in and
# taken out (mynos-ewyy.3)
usb_gui= usb_spoke=
if [ "${ARCH:-i386}" = aarch64 ] && [ -f system/usbd ]; then
    : > "$tmp/logusb"
    # (a disk of its own, the system's fatfs's: the stick put in later is
    # another drive, mounted at /mnt/usb0; without one, the stick would be
    # the disk, as a Pi started from USB has it)
    cp $disk16 "$tmp/usbdisk.img"
    # (and a USB speaker, QEMU's usb-audio, heard through a WAV file: the
    # machine has no sound card of its own; mynos-7xhb)
    rm -f "$tmp/usbsnd.wav"
    DISK=$tmp/usbdisk.img USB=1 SMP=1 MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logusb" \
           -audiodev "wav,id=usbsnd,path=$tmp/usbsnd.wav" \
           -device usb-audio,audiodev=usbsnd,bus=xhci.0,port=4,id=usbaudio \
           -monitor "unix:$tmp/mon-usb,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 90 ] && ! { grep -aq 'usbd: port .*: a mouse' "$tmp/logusb" &&
                               grep -aq 'mynos:/' "$tmp/logusb"; } 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    sleep 2
    tools/type-keys.py "$tmp/mon-usb" 'X=ok; echo usbkeys-$X\n'; sleep 4
    umon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$tmp/mon-usb" >/dev/null; }
    # the USB speaker: a tone played (soundd's mix through uaudiod and
    # usbd's isochronous OUT), heard in the WAV file; then unplugged: the
    # sound goes nowhere again, uaudiod stopped 30 s later (below)
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'soundd: the sound goes to process' "$tmp/logusb"; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-usb" 'play -t 880 1500\n'; sleep 5
    umon "device_del usbaudio"
    python3 -c 'import sys; sys.path.insert(0, "tests/sound"); import recorded as R
s, r = R.samples(sys.argv[1]); sys.exit(0 if R.missing(R.pitches(s, r), [(880, 1.0)]) is None else 1)' \
        "$tmp/usbsnd.wav" 2>/dev/null && usb_spoke=yes
    # a USB stick put in while MyNOS runs (mynos-ewyy.3): umsd's usb0, a
    # fatfs of its own mounted at /mnt/usb0 (the system's fatfs starts
    # it); a file read there; taken out: unmounted, that fatfs ended
    cp tests/fat/fat16.img "$tmp/stick.img"
    umon "drive_add 0 if=none,id=stick,file=$tmp/stick.img,format=raw"
    umon "device_add usb-storage,bus=xhci.0,port=3,drive=stick,id=stickdev"
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'fatfs-usb0 mounted at /mnt/usb0' "$tmp/logusb"; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-usb" 'cat /mnt/usb0/home/user/hello.txt; echo stick-read-$?\n'; sleep 4
    umon "device_del stickdev"
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'usb0 gone: /mnt/usb0 unmounted' "$tmp/logusb"; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-usb" 'gui\n'
    # the welcome window drawn, then the pointer (at 512,384) moved left
    # and down onto Clock (235,428), a click; the Clock's title, focused
    i=0
    while [ $i -lt 20 ]; do
        sleep 3
        umon "screendump $tmp/usb.ppm"; sleep 1
        python3 - "$tmp/usb.ppm" <<'PY' && break
import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w, h = map(int, d[1].split())
p = d[3]
px = lambda x, y: (p[(y * w + x) * 3] << 16) | (p[(y * w + x) * 3 + 1] << 8) | p[(y * w + x) * 3 + 2]
sys.exit(0 if (w, h) == (1024, 768) and px(140, 428) == px(330, 428) != 0 else 1)
PY
        i=$((i + 1))
    done
    k=0
    while [ $k -lt 3 ] && [ -z "$usb_gui" ]; do
        j=0
        while [ $j -lt 14 ]; do umon "mouse_move -20 0"; j=$((j + 1)); done
        umon "mouse_move 0 18"; umon "mouse_move 0 18"
        sleep 1; umon "mouse_button 1"; sleep 0.3; umon "mouse_button 0"
        i=0
        while [ $i -lt 6 ]; do
            sleep 2
            umon "screendump $tmp/usb.ppm"; sleep 1
            python3 - "$tmp/usb.ppm" <<'PY' && { usb_gui=yes; break; }
import sys
d = open(sys.argv[1], "rb").read().split(b"\n", 3)
w, h = map(int, d[1].split())
p = d[3]
px = lambda x, y: (p[(y * w + x) * 3] << 16) | (p[(y * w + x) * 3 + 1] << 8) | p[(y * w + x) * 3 + 2]
sys.exit(0 if (w, h) == (1024, 768) and px(150, 114) == 0x2D6CA2 else 1)
PY
            i=$((i + 1))
        done
        k=$((k + 1))
    done
    # umsd, started by devd when the stick came, stopped 30 s after it
    # went (doc/decisions/usb.md, choice 9)
    i=0
    while [ $i -lt 40 ] && ! { grep -aq 'devd: umsd stopped' "$tmp/logusb" &&
                               grep -aq 'devd: uaudiod stopped' "$tmp/logusb"; }; do
        sleep 1; i=$((i + 1))
    done
    umon quit
    wait $qemu || true
    cat "$tmp/logusb" >> "$part"
fi
}

sec_emu() {
# an emulator as a service (doc/decisions/retro-emulators.md): the package
# zxspectrum's program without a window (tests/emu: built from its
# sources, on a disk with the ROM), then emutest.byte, which finds zx<pid>
# and drives it through emu/1: the ROM's message read from the screen,
# PRINT 2+2 typed and its 4 read back, registers, memory, a disassembly,
# a screenshot, breakpoints, watchpoints, waits, a state saved and loaded;
# then camlboy (emutest_gb.byte) and the MSX (emutest_msx.byte) the same
# way, and the MSX2 (emutest_msx.byte msx2: a test ROM against openMSX)
if [ -f tests/emu/emu.img ] && [ -f system/ramdisk.dsk ]; then
    cp $diskemu "$tmp/emu.img"
    # firmware MyNOS does not ship, the owner's for its tests (never in the
    # repository or a package): in tmp/firmware, if there. ESXDOS (its
    # zip unpacked in tmp/firmware/esxdos): the DivIDE's ESXIDE.BIN, and a
    # disk of 16 MB, an MBR and a FAT16 partition from sector 2048 with
    # ESXDOS's BIN, SYS, TMP and a tape, for emutest's ESXDOS checks
    esx=tmp/firmware/esxdos
    if [ -f "$esx/ESXIDE.BIN" ]; then
        mkfs.fat -C -F 16 -n ESXDOS "$tmp/esxpart.img" 16384 >/dev/null
        mcopy -s -i "$tmp/esxpart.img" "$esx/BIN" "$esx/SYS" "$esx/TMP" ::/
        mcopy -i "$tmp/esxpart.img" third_party/glazx/glazx48.tap ::/glazx.tap
        dd if=/dev/zero of="$tmp/esxdisk.img" bs=512 count=2048 2>/dev/null
        cat "$tmp/esxpart.img" >> "$tmp/esxdisk.img"
        printf '\000\000\000\000\006\000\000\000\000\010\000\000\000\200\000\000' |
            dd of="$tmp/esxdisk.img" bs=1 seek=446 conv=notrunc 2>/dev/null
        printf '\125\252' | dd of="$tmp/esxdisk.img" bs=1 seek=510 conv=notrunc 2>/dev/null
        mmd -i "$tmp/emu.img" ::/home/user/zx/fw
        mcopy -i "$tmp/emu.img" "$esx/ESXIDE.BIN" "$tmp/esxdisk.img" ::/home/user/zx/fw/
        rm -f "$tmp/esxpart.img" "$tmp/esxdisk.img"
        : > "$tmp/esx-tested"           # (its checks expected below)
    fi
    # the Spectranet's installer (mynos-rpxa; built from
    # github.com/spectrumero/spectranet, its installer/installer.tap, in
    # tmp/firmware/spectranet): emutest_snet.byte's
    snet=tmp/firmware/spectranet/installer.tap
    if [ -f "$snet" ]; then
        mmd -i "$tmp/emu.img" ::/home/user/zx/fw 2>/dev/null || true
        mcopy -i "$tmp/emu.img" "$snet" ::/home/user/zx/fw/
        : > "$tmp/snet-tested"
    fi
    : > "$tmp/logemu"
    # (NET: netd and its card, for the Game Boy's link cable over TCP)
    DISK=$tmp/emu.img MEM=512 NET=1 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logemu" \
           -monitor "unix:$tmp/mon-emu,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'mynos:/' "$tmp/logemu" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-emu" '/home/user/zx/zxspectrum.byte --headless &\n'
    # (its line, then the next command: typed sooner, on a loaded machine,
    # the shell lost its first keys)
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'zxspectrum: zx' "$tmp/logemu"; do sleep 1; i=$((i + 1)); done
    sleep 1
    tools/type-keys.py "$tmp/mon-emu" '/home/user/zx/emutest.byte\n'
    i=0
    while [ $i -lt 900 ] && ! grep -aq 'emu: all checks passed\|emu: some checks FAILED\|PANIC' "$tmp/logemu"; do
        sleep 1; i=$((i + 1))
    done
    sleep 1        # (the prompt back: typed sooner, the next line lost its first keys)
    # camlboy too: the Game Boy through the same protocol, its game named
    # as a user names it (found in games/, beside the program)
    tools/type-keys.py "$tmp/mon-emu" '/home/user/gb/camlboy.byte --headless tobutobugirl &\n'
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'camlboy: camlboy' "$tmp/logemu"; do sleep 1; i=$((i + 1)); done
    sleep 1
    tools/type-keys.py "$tmp/mon-emu" '/home/user/gb/emutest_gb.byte\n'
    i=0
    while [ $i -lt 120 ] && ! grep -aq 'emu-gb: all checks passed\|emu-gb: some checks FAILED\|PANIC' "$tmp/logemu"; do
        sleep 1; i=$((i + 1))
    done
    sleep 1        # (the prompt back: typed sooner, the next line lost its first keys)
    # the Game Boy's link cable (mynos-wsnk): two camlboys on linktest.gb
    # linked over MyNOS's TCP (127.0.0.1, port 7174), one alone on its copy
    # (emutest_gblink.byte: the bytes each got)
    n0=$(grep -ac 'camlboy: camlboy' "$tmp/logemu")
    for c in '--link-listen 7174 linktest' '--link-connect 127.0.0.1:7174 linktest' 'linkalone'; do
        tools/type-keys.py "$tmp/mon-emu" "/home/user/gb/camlboy.byte --headless $c &\n"
        n0=$((n0 + 1)); i=0
        while [ $i -lt 60 ] && [ "$(grep -ac 'camlboy: camlboy' "$tmp/logemu")" -lt $n0 ]; do sleep 1; i=$((i + 1)); done
        sleep 1
    done
    tools/type-keys.py "$tmp/mon-emu" '/home/user/gb/emutest_gblink.byte\n'
    i=0
    while [ $i -lt 120 ] && ! grep -aq 'emu-gblink: all checks passed\|emu-gblink: some checks FAILED\|PANIC' "$tmp/logemu"; do
        sleep 1; i=$((i + 1))
    done
    sleep 1        # (the prompt back)
    # the Spectranet (mynos-rpxa), its installer given: a Spectrum with it
    # (the newest zx<pid>), the installer run, the firmware booted, a TCP
    # round trip from BASIC
    if [ -f "$tmp/snet-tested" ]; then
        n0=$(grep -ac 'zxspectrum: zx' "$tmp/logemu")
        tools/type-keys.py "$tmp/mon-emu" '/home/user/zx/zxspectrum.byte --headless --spectranet &\n'
        i=0
        while [ $i -lt 60 ] && [ "$(grep -ac 'zxspectrum: zx' "$tmp/logemu")" -le $n0 ]; do sleep 1; i=$((i + 1)); done
        sleep 1
        tools/type-keys.py "$tmp/mon-emu" '/home/user/zx/emutest_snet.byte\n'
        i=0
        while [ $i -lt 900 ] && ! grep -aq 'emu-snet: all checks passed\|emu-snet: some checks FAILED\|PANIC' "$tmp/logemu"; do
            sleep 1; i=$((i + 1))
        done
        sleep 1    # (the prompt back)
    fi
    # the MSX: C-BIOS and the package's game, named as a user names it
    tools/type-keys.py "$tmp/mon-emu" '/home/user/msx/msx.byte --headless westen &\n'
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'msx: msx' "$tmp/logemu"; do sleep 1; i=$((i + 1)); done
    sleep 1
    tools/type-keys.py "$tmp/mon-emu" '/home/user/msx/emutest_msx.byte\n'
    # (without KVM the MSX runs at some 7 frames a second: the test takes
    # a minute alone, more on a loaded machine, mynos-at59)
    i=0
    while [ $i -lt 300 ] && ! grep -aq 'emu-msx: all checks passed\|emu-msx: some checks FAILED\|PANIC' "$tmp/logemu"; do
        sleep 1; i=$((i + 1))
    done
    sleep 1        # (the prompt back)
    # the MSX2: C-BIOS's and a test ROM of tests/msx/rom, its results
    # compared with openMSX's (mynos-ccb.4); the MSX1 paused meanwhile
    tools/type-keys.py "$tmp/mon-emu" '/home/user/msx/msx.byte --msx2 --headless vdp.rom &\n'
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'msx: msx2' "$tmp/logemu"; do sleep 1; i=$((i + 1)); done
    sleep 1
    tools/type-keys.py "$tmp/mon-emu" '/home/user/msx/emutest_msx.byte msx2\n'
    i=0
    while [ $i -lt 300 ] && ! grep -aq 'emu-msx2: all checks passed\|emu-msx2: some checks FAILED\|PANIC' "$tmp/logemu"; do
        sleep 1; i=$((i + 1))
    done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-emu" >/dev/null || true
    wait $qemu || true
    cat "$tmp/logemu" >> "$part"
fi
}

sec_reboots() {
# restarting again and again (shutdown -r): after a reset memory holds the
# previous run's data, which the kernel once read as its own (a page given
# twice at the third boot); four boots, each must reach the shell (a minute
# each: without a disk login waits 10 s for one, mynos-zhrm)
reboots_ok=
if [ -f system/ramdisk.dsk ] && [ -f init/shutdown.byte ]; then
    : > "$tmp/logr"
    MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logr" \
           -monitor "unix:$tmp/mon-r,server,nowait" &
    qemu=$!
    k=1
    while [ $k -le 4 ]; do
        i=0
        while [ $i -lt 120 ] && [ "$(grep -ac 'MyNOS sh. help' "$tmp/logr")" -lt $k ] &&
              ! grep -aq PANIC "$tmp/logr"; do
            sleep 0.5; i=$((i + 1))
        done
        [ "$(grep -ac 'MyNOS sh. help' "$tmp/logr")" -lt $k ] && break
        # the third time by its other name, reboot
        c='shutdown -r'; [ $k = 3 ] && c=reboot
        [ $k -lt 4 ] && { sleep 1; tools/type-keys.py "$tmp/mon-r" "$c\\n"; }
        k=$((k + 1))
    done
    [ $k -gt 4 ] && reboots_ok=yes
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-r" >/dev/null || true
    wait $qemu || true
    cat "$tmp/logr" >> "$part"
fi
}

sec_jobs() {
# Ctrl-Z, fg, bg, Ctrl-C (mynos-zmy8, mynos-wahb): a program that counts,
# compiled there, stopped (no number while a command is typed), continued,
# in the background, ended; the toplevel stopped while it reads (its read
# does not take sh's keys); a script stopped and ended whole
jobs_ok=
if [ -f system/ramdisk.dsk ]; then
    : > "$tmp/logj"
    MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logj" \
           -monitor "unix:$tmp/mon-j,server,nowait" &
    qemu=$!
    jk() { tools/type-keys.py "$tmp/mon-j" "$1"; }
    upto_j() {
        i=0
        while [ $i -lt $((120 * slow)) ] && ! grep -aq -- "$1" "$tmp/logj"; do
            sleep 0.5; i=$((i + 1))
        done
    }
    # (at a prompt: what is typed while a program ends may lose its start)
    mark() { sleep $slow; jk "echo mark-$1\\n"; upto_j "^mark-$1"; }
    upto_j 'MyNOS sh. help'; sleep 2
    jk 'cat > /tmp/t.ml\n'; sleep $((2 * slow))
    jk 'let () = for i = 1 to 900 do print_endline ("tick " ^ string_of_int i); Mynos.sleep 0.3 done\n'
    jk '^D'; sleep $slow
    jk 'ocamlc -use-prims /lib/ocaml/primitives mynos.cma -o /tmp/t /tmp/t.ml; echo mark-compiled\n'; upto_j '^mark-compiled'
    jk '/tmp/t\n'; upto_j '^tick 3'; jk '{ctrl-z}'; mark stopped; sleep 2; mark still
    jk 'fg\n'; sleep $((2 * slow)); jk '{ctrl-z}'; mark again
    jk 'bg\n'; sleep $((2 * slow)); mark behind
    jk 'fg\n'; sleep $slow; jk '{ctrl-c}'; sleep $slow; jk 'echo st-$?\n'; mark ended
    jk 'ocaml\n'; upto_j 'Enter #help'; sleep $((2 * slow)); jk '{ctrl-z}'; mark top
    jk 'fg\n'; sleep $slow; jk '6 * 7;;\n'; upto_j 'int = 42'
    # Ctrl-C there: the phrase that runs ends, the toplevel stays (SIGINT,
    # which it handles, mynos-uqn)
    jk 'while true do () done;;\n'; sleep $((2 * slow)); jk '{ctrl-c}'; upto_j '^Interrupted'
    jk '7 * 8;;\n'; upto_j 'int = 56'; jk '#quit;;\n'; mark quit
    jk 'echo /tmp/t > /tmp/s\n'; jk 'echo echo script-went-on >> /tmp/s\n'
    jk 'sh /tmp/s\n'; sleep $((3 * slow)); jk '{ctrl-z}'; mark script; sleep 1; mark script2
    jk 'fg\n'; sleep $((2 * slow)); jk '{ctrl-c}'; mark end
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-j" >/dev/null || true
    wait $qemu || true
    python3 - "$tmp/logj" <<'PY' && jobs_ok=yes
import re, sys
s = open(sys.argv[1], "rb").read().decode("utf-8", "replace").replace("\r", "\n")
def between(a, b):
    i = s.index("\nmark-%s\n" % a); return s[i:s.index("\nmark-%s\n" % b, i)]
def ticks(t): return [int(x) for x in re.findall(r"tick (\d+)", t)]
first = ticks(between("compiled", "stopped"))
assert first[0] == 1 and "stopped  /tmp/t" in between("compiled", "stopped"), "Ctrl-Z"
assert ticks(between("stopped", "still")) == [], "it went on while stopped"
assert ticks(between("still", "again"))[:1] == [first[-1] + 1], "fg"
assert ticks(between("again", "behind")), "bg"
assert "\nst-130\n" in between("behind", "ended"), "Ctrl-C's status"
assert ticks(between("ended", "top")) == [], "Ctrl-C"
assert "int = 42" in between("top", "quit"), "the toplevel, continued"
assert "\nInterrupted." in between("top", "quit") and "int = 56" in between("top", "quit"), "Ctrl-C in the toplevel"
assert ticks(between("quit", "script")) and ticks(between("script", "script2")) == [], "a script stopped"
assert ticks(between("script2", "end")) and "\nscript-went-on" not in s, "a script ended"
PY
    cat "$tmp/logj" >> "$part"
fi
}

sec_saver() {
# the screensaver (mynos-o31g): nobody there for 6 s, the Labyrinth; after
# 21 s the screen off; the mouse brings the desktop back, and a key, which
# does not reach the program below (cat gets the second line only); off:
# nothing comes
saver_ok= bgsession_ok=
if [ -f gui/screensaver.byte ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logsv"
    cp $disk16 tests/fat/run-saver.img
    DISK=tests/fat/run-saver.img MEM=512 POINTER=mouse tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logsv" \
           -monitor "unix:$tmp/mon-sv,server,nowait" &
    qemu=$!
    svk() { tools/type-keys.py "$tmp/mon-sv" "$1"; }
    svm() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$tmp/mon-sv" >/dev/null; sleep 0.12; }
    upto_sv() {
        i=0
        while [ $i -lt $((120 * slow)) ] && ! grep -aq -- "$1" "$tmp/logsv"; do
            sleep 0.5; i=$((i + 1))
        done
    }
    # the screen, until it is what $1 says (at most $2 seconds): desktop,
    # labyrinth (its ground nearly everywhere, some thousands of other
    # pixels), dark
    saw=
    see() {
        i=0
        while [ $i -lt $(($2 * slow)) ]; do
            svm "screendump $tmp/sv.ppm"; sleep 0.3
            if python3 - "$tmp/sv.ppm" "$1" 2>/dev/null <<'PY'
import sys
from collections import Counter
d = open(sys.argv[1], "rb").read()
parts = d.split(b"\n", 3)
if parts[1] != b"1024 768": sys.exit(1)
pix = parts[3]
c = Counter(pix[i:i + 3] for i in range(0, len(pix), 21))
n = sum(c.values())
ground, black = c[bytes((4, 7, 11))] / n, c[bytes(3)] / n
now = "dark" if black == 1 else "labyrinth" if 0.5 < ground < 0.99 else "desktop" if ground + black < 0.5 else "?"
sys.exit(0 if now == sys.argv[2] else 1)
PY
            then saw="$saw $1"; return 0; fi
            sleep 0.5; i=$((i + 1))
        done
        saw="$saw no-$1"
    }
    upto_sv 'MyNOS sh. help'; sleep 2
    svk 'screensaver 3 2; echo sv-$?\n'; upto_sv '^sv-2'
    svk 'screensaver 0.1 0.35\n'; upto_sv 'the screen off after 0.35'; sleep 1
    svk 'gui\n'
    see desktop 20; see labyrinth 20; see dark 40
    svm 'mouse_move 5 5'; see desktop 5
    # a terminal (the menu's first item), cat in it
    svm 'mouse_move -300 -300'; svm 'mouse_move -300 -300'; svm 'mouse_move 20 10'
    svm 'mouse_button 1'; svm 'mouse_button 0'; sleep 1
    svm 'mouse_move 20 29'; svm 'mouse_button 1'; svm 'mouse_button 0'
    # (while it opens, the pointer moves: after 6 s still, the Labyrinth
    # took the first letters typed)
    i=0; while [ $i -lt $((3 * slow)) ]; do sleep 1; svm 'mouse_move 1 0'; i=$((i + 1)); done
    svk 'cat > /tmp/sv.txt\n'
    see labyrinth 20; sleep 1; svk 'x'; see desktop 5
    svk 'typed\n'; sleep 1; svk '^D'; sleep 1
    svk 'screensaver off\n'; sleep $((10 * slow)); see desktop 1
    svm 'sendkey ctrl-alt-end'; upto_sv 'the graphical session ended'; sleep 1
    svk 'echo sv-[$(cat /tmp/sv.txt)]\n'; upto_sv '^sv-\['
    # a session sh does not wait for (gui &, as through ssh: mynos-tp8e):
    # sh's own read of the keys is there before displayd's. Keys typed
    # meanwhile are the session's, not sh's; it ends when asked, displayd
    # answers after it, and sh reads again
    svk 'for s in 1; do sleep 9; gui stop; echo bg-stopped-$((6 * 7)); gui sizes > /dev/null; echo bg-answers-$((6 * 7)); done &\n'
    svk 'gui &\n'; see desktop 20; svk 'zzz'
    upto_bg() {
        i=0
        while [ $i -lt $((50 * slow)) ] && ! grep -aq -- "^$1" "$tmp/logsv"; do sleep 0.5; i=$((i + 1)); done
    }
    upto_bg bg-answers-42; sleep 1
    svk 'echo bg-prompt-$((6 * 7))\n'; upto_bg bg-prompt-42
    if [ "$(tr -d '\r' < "$tmp/logsv" | grep -acE '^bg-(stopped|answers|prompt)-42')" = 3 ]; then bgsession_ok=yes; fi
    svm quit || true
    wait $qemu || true
    rm -f tests/fat/run-saver.img
    if [ "$saw" = " desktop labyrinth dark desktop labyrinth desktop desktop desktop" ] &&
       tr -d '\r' < "$tmp/logsv" | grep -aq '^sv-\[typed\]'; then saver_ok=yes
    else echo "screensaver: saw$saw" >> "$part"; fi
    cat "$tmp/logsv" >> "$part"
fi
}

sec_files_window() {
# Files and the clipboard (mynos-0bvw): tests/clipboard from inside, on /tmp
# and on /home/user (what the clipboard keeps, folders copied, moved, stopped,
# deleted); then with the mouse: two folders chosen in a Files window (a
# click, the box of the other), copied, pasted in another window in /tmp;
# one of them deleted, with what is in it
filewin_ok=
if [ -f tests/clipboard/clipfiles.byte ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logfw"
    cp $disk16 tests/fat/run-files.img
    tools/in-container.sh dev sh -c "mcopy -i tests/fat/run-files.img tests/clipboard/clipfiles.byte ::/home/user/"
    DISK=tests/fat/run-files.img MEM=512 POINTER=mouse tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logfw" \
           -monitor "unix:$tmp/mon-fw,server,nowait" &
    qemu=$!
    fwk() { tools/type-keys.py "$tmp/mon-fw" "$1"; }
    fwm() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$tmp/mon-fw" >/dev/null; sleep 0.12; }
    upto_fw() {
        i=0
        while [ $i -lt $((120 * slow)) ] && ! grep -aq -- "$1" "$tmp/logfw"; do
            sleep 0.5; i=$((i + 1))
        done
    }
    fx=512 fy=384
    fwc() {
        while [ $fx -ne $1 ] || [ $fy -ne $2 ]; do
            dx=$(($1 - fx)) dy=$(($2 - fy))
            [ $dx -gt 60 ] && dx=60; [ $dx -lt -60 ] && dx=-60
            [ $dy -gt 60 ] && dy=60; [ $dy -lt -60 ] && dy=-60
            fwm "mouse_move $dx $dy"; fx=$((fx + dx)) fy=$((fy + dy))
        done
        fwm 'mouse_button 1'; fwm 'mouse_button 0'; sleep $slow
    }
    upto_fw 'MyNOS sh. help'; sleep 2
    fwk '/home/user/clipfiles.byte /tmp service; echo fw-tmp-$?\n'; upto_fw '^fw-tmp-'
    fwk '/home/user/clipfiles.byte /home/user service; echo fw-disk-$?\n'; upto_fw '^fw-disk-'
    fwk 'mkdir /home/user/aa; mkdir /home/user/aa/bb; echo inside > /home/user/aa/bb/f.txt; mkdir /home/user/ab; echo fw-made\n'
    upto_fw '^fw-made'; sleep 1
    fwk 'gui\n'; sleep $((6 * slow))
    fwc 579 87                                     # Welcome, closed
    fwc 20 10; fwc 40 193; sleep $((3 * slow))     # Files, its content at 104,126
    fwc 164 207; sleep $slow                       # Home, the first place: aa, ab, docs...
    fwc 488 235; fwc 302 257; fwc 706 181          # aa; ab's box; Copy
    fwc 20 10; fwc 40 193; sleep $((3 * slow))     # another, at 136,154
    fwc 196 283; sleep $slow                       # /tmp, the third place
    fwc 858 209; sleep $((2 * slow))               # Paste
    fwc 108 426; fwc 488 235                       # the first, in front; aa alone
    fwc 636 181; fwc 728 637; sleep $((2 * slow))  # Delete; its answer
    fwm 'sendkey ctrl-alt-end'; upto_fw 'the graphical session ended'; sleep 2
    fwk '\n'; sleep 1
    fwk 'ls /home/user /tmp; cat /tmp/aa/bb/f.txt; echo fw-end\n'; upto_fw '^fw-end'
    fwm quit || true
    wait $qemu || true
    rm -f tests/fat/run-files.img
    python3 - "$tmp/logfw" <<'PY' >> "$part" 2>&1 && filewin_ok=yes
import re, sys
s = open(sys.argv[1], "rb").read().decode("utf-8", "replace").replace("\r", "")
s = re.sub("\x1b\\[[0-9;]*m", "", s)   # ls's colours (directories blue)
assert "\nfw-tmp-0\n" in s and "\nfw-disk-0\n" in s, "tests/clipboard"
assert s.count("cliptest: the service asked") == 2, "the clipboard service"
disk, tmp = s[s.rindex("\n/home/user:\n"):s.rindex("\nfw-end")].split("\n/tmp:\n")
assert "aa/" not in disk.split() and "ab/" in disk.split(), "aa deleted, ab not: " + disk
assert "aa/" in tmp.split() and "ab/" in tmp.split() and "\ninside" in tmp, "both pasted: " + tmp
PY
    cat "$tmp/logfw" >> "$part"
fi
}

sec_script() {
# sh's language (mynos-luje): the scripts of tests/sh run inside MyNOS, what
# they write next to dash's (tests/sh/run.sh does it on the host, with
# programs MyNOS has not); then at the prompt: an if over several lines, a
# function in a pipe, Ctrl-C in a loop that runs no program; pipes whose
# commands run at the same time (mynos-nxzl): what comes as it comes, one
# that has read enough ends those before it, 300 KB through three; and a
# program stopped before it takes tmpfs's answer, /tmp read by others;
# mkdir -p, -m, -v; rmdir -p, -v, --ignore-fail-on-non-empty
script_ok=
if [ -f system/ramdisk.dsk ] && [ -f tests/fat/fat16.img ] && command -v dash >/dev/null; then
    : > "$tmp/logs"
    w=$tmp/script sdisk=tests/fat/run-script.img
    mkdir -p "$w"; cp tests/fat/fat16.img $sdisk
    for n in control words subst functions status; do
        cp "tests/sh/scripts/$n.sh" "$w/"
        (cd "$w" && HOME=/home/user dash "$n.sh" A "B C" > "$n.want" 2>/dev/null; echo "status $?" >> "$n.want")
        tools/in-container.sh dev mcopy -i $sdisk "tests/sh/scripts/$n.sh" "::/home/user/$n.sh"
    done
    tools/in-container.sh dev mcopy -i $sdisk tests/sh/pipes.sh tests/ipc/late.byte ::/home/user/
    MEM=512 DISK=$sdisk tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null -serial "file:$tmp/logs" \
           -monitor "unix:$tmp/mon-s,server,nowait" &
    qemu=$!
    sk() { tools/type-keys.py "$tmp/mon-s" "$1"; sleep $slow; }
    upto_s() {
        i=0
        while [ $i -lt $((120 * slow)) ] && ! grep -aq -- "$1" "$tmp/logs"; do
            sleep 0.5; i=$((i + 1))
        done
    }
    upto_s 'MyNOS sh. help'
    sk 'while [ ! -f /home/user/words.sh ]; do sleep 1; done; cd /tmp\n'
    sk 'for f in /home/user/*.sh; do cat $f > /tmp/${f##*/}; done; echo copied-$?\n'; upto_s '^copied-'
    for n in control words subst functions status; do
        sk "echo begin-$n; sh $n.sh A \"B C\" 2> /tmp/e; echo status \$?; echo end-$n\\n"; upto_s "^end-$n"
    done
    sk 'if true\n'; sk 'then echo multi-$((6 * 7))\n'; sk 'fi\n'
    sk 'f() { echo "f-got-$1"; return 3; }\n'; sk 'f x | cat; f y; echo "st-$?"\n'; upto_s '^st-'
    sk 'while true; do N=1; done\n'; sleep $((2 * slow)); sk '{ctrl-c}'; sk 'echo loop-$?\n'; upto_s '^loop-'
    sk 'sh /home/user/pipes.sh\n'; upto_s '^pipes-end'
    sk 'log -f | while read l; do echo "seen-$l"; done\n'; upto_s '^seen-.*tmpfs'; sk '{ctrl-c}'
    sk 'echo follow-$?\n'; upto_s '^follow-'
    # mkdir and rmdir with GNU's options (sh/mkdir.ml, sh/rmdir.ml; tests/sh/coreutils.sh
    # compares them with GNU's)
    sk 'cd /tmp; mkdir -pv mk/a/b; mkdir -m 700 mk/c; mkdir -m u=rwx,g=rx,o= mk/d; mkdir -p mk/a; echo mkdir-$?; mkdir mk/c; echo mkdir2-$?; ls -l mk | cat; echo mkdir-end\n'
    upto_s '^mkdir-end'
    sk 'rmdir -pv mk/a/b; echo rmdir-$?; rmdir mk/c mk; echo rmdir2-$?; rmdir --ignore-fail-on-non-empty mk; echo rmdir3-$?; ls mk | cat; echo rmdir-end\n'
    upto_s '^rmdir-end'
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-s" >/dev/null || true
    wait $qemu || true
    python3 - "$tmp/logs" "$w" <<'PY' && script_ok=yes
import difflib, re, sys
s = open(sys.argv[1], "rb").read().decode("utf-8", "replace").replace("\r\n", "\n").replace("\r", "\n")
bad = 0
for n in ("control", "words", "subst", "functions", "status"):
    i = s.index("\nbegin-%s\n" % n) + len(n) + 8
    got = [l for l in s[i:s.index("\nend-%s" % n, i)].split("\n")
           if not re.match(r"process \d+ |\w+d: ", l)]
    want = open("%s/%s.want" % (sys.argv[2], n)).read().rstrip("\n").split("\n")
    for l in difflib.unified_diff(want, got, "dash", "MyNOS: " + n, lineterm="", n=0): bad = 1; print(l)
assert not bad
for l in ("multi-42", "f-got-x", "f-got-y", "st-3", "loop-130", "follow-130",
          "pipe: two lines, the first before the second was written", "pipe: enough read: 141 or so",
          "pipe: 300000 bytes", "pipe: first a, then b c", "pipe: status 0 1 127 0", "pipe: long 300000 2 it's two", "pipe: after it 0", "pipe: 4000 arguments",
          "tmp-answers",
          "late: answered", "left: 0",
          "mkdir: created directory 'mk/a/b'", "mkdir-0",
          "sh: mkdir: cannot create directory 'mk/c': File exists", "mkdir2-1",
          "rmdir: removing directory, 'mk/a/b'", "rmdir: removing directory, 'mk/a'",
          "rmdir: removing directory, 'mk'",
          "sh: rmdir: failed to remove directory 'mk': Directory not empty", "rmdir-1",
          "sh: rmdir: failed to remove 'mk': Directory not empty", "rmdir2-1", "rmdir3-0",
          "d/\nrmdir-end"): assert "\n%s\n" % l in s, l
# (a/: a=rwx less the umask, login's 002 for a user)
assert re.search(r"\ndrwxr[w-]xr-x .* a/\n", s) and re.search(r"\ndrwx------ .* c/\n", s) \
    and re.search(r"\ndrwxr-x--- .* d/\n", s), "mkdir: the modes"
PY
    cat "$tmp/logs" >> "$part"
    rm -f $sdisk
fi
}

sec_gui() {
# the graphical session (doc/decisions/gui.md): displayd, windows of
# programs, the mouse, back to text mode. QEMU's monitor moves the mouse
# relatively: vmmouse (absolute) is off, the PS/2 mouse is used
gui_ok= powered_off= gui_hangup= files_ok=
if [ -f system/ramdisk.dsk ] && [ -f gui/gui.byte ]; then
    : > "$tmp/logg"
    # the agent window's model: the fake provider, as in the seventh boot,
    gdisk=
    if [ -f tests/fat/fat16.img ]; then
        gdisk=tests/fat/run-gui.img
        cp $disk16 "$gdisk"
        # its own port (the seventh boot, at the same time, has 47090)
        sed 's/:47090/:47091/' tests/net/llm-test.env > tests/fat/run-gui.env
        # the packages' repository: the host's copy (tools/pkg-build.sh)
        printf 'http://10.0.2.2:47102/\n' > tests/fat/run-gui.url
        # (one workspace: no numbers in the bar, the tabs where the clicks
        # below expect them; the workspaces are the viewer's, mynos-3ko8)
        printf '1\n' > tests/fat/run-gui.ws
        tools/in-container.sh dev sh -c "mcopy -i $gdisk tests/fat/run-gui.env ::/etc/secrets/llm.env && mcopy -i $gdisk tests/greeter/old-boot.trc ::/home/user/old-boot.trc && mcopy -i $gdisk tests/greeter/greeter.byte ::/home/user/greeter.byte && mcopy -i $gdisk graphics/gtest.byte ::/home/user/gtest.byte && mcopy -i $gdisk tests/keys/keys.byte ::/home/user/keys.byte && { mmd -i $gdisk ::/local/pkg 2>/dev/null || true; } && mcopy -i $gdisk tests/fat/run-gui.url ::/local/pkg/url && mcopy -o -i $gdisk tests/fat/run-gui.ws ::/home/user/.workspaces"
        rm -f tests/fat/run-gui.env tests/fat/run-gui.url tests/fat/run-gui.ws
    fi
    tools/net-peer.py llm 47091 & llmg_pid=$!
    tools/net-peer.py files 47102 tmp/packages & filesg_pid=$!
    # (POINTER: on AArch64 a relative mouse, as the PC's PS/2 one: the
    # monitor's mouse_move moves it)
    # (with 256 MB the i386's session came down to 4 MB free, and now and
    # then the kernel ended the largest program, 2026-12-22)
    NET=1 DISK=$gdisk MEM=512 POINTER=mouse tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logg" \
           -monitor "unix:$tmp/mon-g,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'mynos:/' "$tmp/logg" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$tmp/mon-g" >/dev/null; sleep 0.12; }
    gx=512 gy=384                        # the pointer starts in the middle
    to() {
        dx=$(($1 - gx)) dy=$(($2 - gy)); gx=$1 gy=$2
        while [ $dx -ne 0 ] || [ $dy -ne 0 ]; do
            sx=$dx sy=$dy
            [ $sx -gt 40 ] && sx=40; [ $sx -lt -40 ] && sx=-40
            [ $sy -gt 40 ] && sy=40; [ $sy -lt -40 ] && sy=-40
            mon "mouse_move $sx $sy"; dx=$((dx - sx)) dy=$((dy - sy))
        done
    }
    click() { to "$1" "$2"; mon "mouse_button 1"; mon "mouse_button 0"; }
    # the screen looked at every half second until a condition on its
    # pixels holds (px, count: as in the checks below), at most $1 seconds:
    # not a fixed time
    waitpx() {
        n=$(($1 * 2)) cond=$2
        while [ $n -gt 0 ]; do
            mon "screendump $tmp/w.ppm"
            python3 - "$tmp/w.ppm" "$cond" 2>/dev/null <<'PY' && return 0
import sys
d = open(sys.argv[1], "rb").read()
parts = d.split(b"\n", 3)
w, h = map(int, parts[1].split())
pix = parts[3]
def px(x, y):
    i = (y * w + x) * 3
    return (pix[i] << 16) | (pix[i + 1] << 8) | pix[i + 2]
def count(c, x0, y0, x1, y1, step=4):
    return sum(1 for x in range(x0, x1, step) for y in range(y0, y1, step) if px(x, y) == c)
sys.exit(0 if (w, h) == (1024, 768) and eval(sys.argv[2]) else 1)
PY
            sleep 0.4; n=$((n - 1))
        done
        # not seen in time: said, and the screen kept (SHOTS) to look at
        waits=$((${waits:-0} + 1))
        echo "waitpx: not within $1 s: $cond" >> "$part"
        [ -n "${SHOTS:-}" ] && cp "$tmp/w.ppm" "$SHOTS/waitpx-$waits.ppm"
        return 0
    }
    tools/type-keys.py "$tmp/mon-g" 'gui check\n'; sleep 3
    tools/type-keys.py "$tmp/mon-g" 'gui\n'
    waitpx 20 'px(300, 86) == 0x2D6CA2'; sleep 1   # the welcome window, focused
    mon "screendump $tmp/gui1.ppm"
    click 233 428                        # the welcome window's Clock button
    waitpx 15 'px(150, 114) == 0x2D6CA2'; sleep 1
    mon "screendump $tmp/gui2.ppm"
    # a terminal window (the menu's first item): sh runs in it, its console
    # is the window (MYNOS_CONSOLE); what it writes is checked from text mode
    click 20 10; sleep 1; click 40 39
    waitpx 15 'px(500, 140) == 0x2D6CA2'; sleep 2
    tools/type-keys.py "$tmp/mon-g" 'X=ok; echo term-$X > /tmp/term.txt\n'; sleep 4
    mon "screendump $tmp/gui4.ppm"
    # its scrollback: a long listing, then the wheel up over the window
    tools/type-keys.py "$tmp/mon-g" 'ls /lib/ocaml\n'; sleep 5
    to 400 300
    for k in 1 2 3; do mon "mouse_move 0 0 3"; sleep 0.5; done; sleep 2
    mon "screendump $tmp/gui5.ppm"
    mon "sendkey backspace"; sleep 1                # a key: back to the bottom
    # Ctrl-C in the terminal window ends the program its sh waits for
    tools/type-keys.py "$tmp/mon-g" '/home/user/greeter.byte\n'; sleep 5
    mon "sendkey ctrl-c"; sleep 2
    tools/type-keys.py "$tmp/mon-g" 'echo ctrlc-$? > /tmp/ctrlc.txt\n'; sleep 3
    # a line begun while a program runs, ended at sh's next prompt (mynos-8nx6)
    tools/type-keys.py "$tmp/mon-g" 'sleep 4\n'; sleep 1
    tools/type-keys.py "$tmp/mon-g" 'echo ahead-$X >> /tmp/term.txt'; sleep 5
    tools/type-keys.py "$tmp/mon-g" '\n'; sleep 1
    # selecting with the mouse (mynos-b3k): a double click on a word of
    # the cleared screen's first row copies it, a right click pastes it
    tools/type-keys.py "$tmp/mon-g" 'clear; echo pick-ok\n'; sleep 3
    to 160 166; mon "mouse_button 1"; mon "mouse_button 0"; mon "mouse_button 1"; mon "mouse_button 0"; sleep 1
    tools/type-keys.py "$tmp/mon-g" 'echo sel-'; mon "mouse_button 2"; mon "mouse_button 0"; sleep 1
    tools/type-keys.py "$tmp/mon-g" ' > /tmp/sel.txt\n'; sleep 3
    # line mode in the terminal window: Up brings the last line back;
    # Home, Delete and a letter edit it, Left and End move in it
    tools/type-keys.py "$tmp/mon-g" 'cat > /tmp/hist.txt\n'; sleep 2
    tools/type-keys.py "$tmp/mon-g" 'hist-up\n'; sleep 1
    mon "sendkey up"; mon "sendkey ret"; sleep 1
    # (keys apart: a slow machine must not see one held, repeated; a
    # double click is two clicks close together, so not every pause grows)
    for k in up home delete shift-h left end ret; do
        mon "sendkey $k"; if [ "$slow" -gt 1 ]; then sleep 0.3; fi
    done
    sleep 1; mon "sendkey ctrl-d"; sleep 2
    # the agent window (the menu's fifth item, at 168,182): a task, the
    # confirmation it waits for, Allow (at the bottom of the window)
    click 20 10; sleep 1; click 40 127
    waitpx 15 'px(500, 172) == 0x2D6CA2'; sleep 2
    tools/type-keys.py "$tmp/mon-g" 'X=ok; echo agentwin-$X > /tmp/aw.txt\n'
    waitpx 30 'sum(1 for x in range(176, 920, 4) for y in range(222, 672, 4) if px(x, y) == 0xFFF4E0) > 100'; sleep 1   # it asks
    mon "screendump $tmp/gui6.ppm"
    click 230 695
    waitpx 20 'sum(1 for x in range(176, 920, 4) for y in range(222, 672, 4) if px(x, y) == 0xFFF4E0) == 0'; sleep 2    # allowed
    mon "screendump $tmp/gui7.ppm"
    # the task's recording (the agent window's Recording button), in the
    # recordings window (at 80,124): its timeline, then its calls, one
    # selected
    click 736 693
    waitpx 25 'px(500, 114) == 0x2D6CA2 and sum(1 for x in range(220, 1004) if px(x, 230) == 0xF29B38) >= 2'; sleep 1
    mon "screendump $tmp/gui8.ppm"
    # the first mark: its step (then the pointer away: its tip hid half of a
    # mark drawn where it was clicked)
    click 262 230; sleep 2; to 736 693; sleep 1
    mon "screendump $tmp/gui10.ppm"
    # (the first call: rows of marks, which are not chosen, may come before
    # it, netd's among them if it looks a name up just then)
    click 219 177; sleep 3; mon "screendump $tmp/gui9.ppm"; sleep 0.5
    row=$(python3 - "$tmp/gui9.ppm" <<'PY' || echo 233
import sys
d = open(sys.argv[1], "rb").read()
parts = d.split(b"\n", 3)
w, h = map(int, parts[1].split())
print(next(y for y in range(233, 520, 22)
           if parts[3][(y * w + 985) * 3:(y * w + 985) * 3 + 3] != bytes((0xFF, 0xF4, 0xE0))))
PY
)
    click 400 "$row"; sleep 3
    mon "screendump $tmp/gui9.ppm"
    # the System window (the menu's seventh item, at 20,64): the system
    # live; the agent's recording replayed on it, three steps; then a new
    # process (a clock, from the menu) appears outlined
    click 20 10; sleep 1; click 40 171
    waitpx 20 'px(500, 54) == 0x2D6CA2 and count(0x24313C, 132, 412, 1010, 512) > 2000'; sleep 1
    mon "screendump $tmp/gui11.ppm"
    click 100 119; sleep 1
    tools/type-keys.py "$tmp/mon-g" '/tmp/agent.trc'; sleep 1
    click 364 117; sleep 8
    for k in 1 2 3; do click 580 117; sleep 1; done; sleep 1
    # (the recording's first steps may be interrupts, not calls: on AArch64
    # the virtio card's. Next again until a call's arrow shows, at most 12)
    k=0
    while :; do
        mon "screendump $tmp/gui12.ppm"
        [ $k -ge 12 ] && break
        python3 - "$tmp/gui12.ppm" <<'PY' && break
import sys
d = open(sys.argv[1], "rb").read()
parts = d.split(b"\n", 3)
w, h = map(int, parts[1].split())
pix = parts[3]
red = bytes((0xD9, 0x53, 0x4F))
n = sum(1 for y in range(140, 520) for x in range(132, 1010)
        if pix[(y * w + x) * 3:(y * w + x) * 3 + 3] == red)
sys.exit(0 if n > 60 else 1)
PY
        click 580 117; sleep 1; k=$((k + 1))
    done
    click 20 10; sleep 1; click 40 83; sleep 4
    mon "screendump $tmp/gui13.ppm"
    # the clock's close box (at 474,255): pressed, slipped off, released:
    # not closed; then a click: closed. The agent window's tab (the fourth
    # of six, at 516-652 in the top bar) brings it back from under the others
    to 474 255; mon "mouse_button 1"; to 474 330; mon "mouse_button 0"; sleep 2
    mon "screendump $tmp/gui14.ppm"
    click 474 255; sleep 3
    mon "screendump $tmp/gui15.ppm"
    click 580 12; sleep 3
    mon "screendump $tmp/gui16.ppm"
    # a recording of another boot (tests/greeter/old-boot.trc: greeter was
    # pid 14, which is gui here) in the System window (its tab, the sixth):
    # greeter, which served a call, a ghost among the services
    # (a click places the field's cursor: End first, then erase). Live, and
    # the services scrolled by their arrow first: the new recording shows them
    # from their start (mynos-uru0: a replayed call to fontd left them there)
    click 850 12; sleep 2; click 813 117; sleep 1; click 1003 296; sleep 1; click 100 119; sleep 1
    tools/type-keys.py "$tmp/mon-g" '{end}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}{backspace}/home/user/old-boot.trc'
    # (the ghost waited for, not 5 s; Open clicked again if it does not come: on
    # a loaded machine a click did not arrive once)
    for try in 1 2 3; do
        click 364 117
        waitpx 10 'count(0xF1F2F3, 132, 270, 1010, 322, 2) > 300' && break
    done; sleep 1
    mon "screendump $tmp/gui17.ppm"
    # Files (the menu's eighth item, at 40,70): /tmp (the third place),
    # aw.txt (the agent's), Copy; Home (the first: /home/user), Paste, Open
    # (viewed); Back, New folder "newdir". The copy and the folder are
    # checked from text mode
    click 20 10; sleep 1; click 40 193
    # (its content drawn too, "/ RAM disk", the second place, chosen: on a
    # machine loaded by every lane, or aarch64's, the window was white for
    # seconds; the System window under it has a header where Files has its)
    waitpx 30 'px(500, 59) == 0x2D6CA2 and sum(1 for x in range(52, 212, 4) if px(x, 174) == 0x2D6CA2) > 20'; sleep 1
    mon "screendump $tmp/gui18.ppm"
    # (on a PC /tmp has hwinfo's folder too, before the files: hwinfo.c)
    aw_row=201; [ -n "$pc" ] && aw_row=223
    click 100 199; sleep $((2 * slow)); click 324 $aw_row; sleep $slow; click 642 125; sleep $slow
    click 100 151; sleep $((2 * slow)); click 762 125; sleep $((2 * slow)); click 310 125; sleep $((2 * slow))
    mon "screendump $tmp/gui19.ppm"
    click 848 161; sleep $slow; click 400 125; sleep $slow
    tools/type-keys.py "$tmp/mon-g" 'newdir\n'; sleep $((2 * slow))
    # the tour (the menu's ninth item, at 72,98): a lesson run and replayed
    # in a System window (at 20,64), at its first note
    click 20 10; sleep 1; click 40 215
    waitpx 15 'px(400, 108) == 0x1B3A57'; sleep 1
    mon "screendump $tmp/gui20.ppm"
    click 197 203; sleep 1                  # the third lesson: a program is born
    click 402 469
    # the lesson recorded, its System window opens, in front
    waitpx 60 'px(500, 54) == 0x2D6CA2'; sleep 3
    click 732 117; sleep 1                   # its first note: sh looks at hello.byte;
    click 732 117; sleep 2                   # the second: the birth of hello
    mon "screendump $tmp/gui21.ppm"
    # the Agents window (the menu's sixteenth item, mynos-hhmr.13): no
    # agentd in this session, it says so, its measures and buttons drawn
    click 20 10; sleep 1; click 40 369
    # (its button too: the lesson's System window, under it, has a title and
    # a header at the same places, and was taken for it, mynos-otuj.2)
    waitpx 30 'px(500, 52) == 0x2D6CA2 and px(500, 80) == 0x1B3A57 and px(850, 104) == 0x2D6CA2'; sleep 2
    mon "screendump $tmp/gui22.ppm"
    click 20 10; sleep 1; click 30 457; sleep 4    # the MyNOS menu, Exit
    tools/type-keys.py "$tmp/mon-g" 'X=ok; echo text-$X; cat /tmp/term.txt /tmp/aw.txt /home/user/aw.txt /tmp/ctrlc.txt /tmp/sel.txt /tmp/hist.txt; ls /home/user\n'; sleep 3
    mon "screendump $tmp/gui3.ppm"; sleep 1
    # the terminal closed with its sh running: a hang-up, sh ended too
    tools/type-keys.py "$tmp/mon-g" 'ps\n'; sleep 3
    # turning the machine off: init does it, QEMU ends by itself
    tools/type-keys.py "$tmp/mon-g" 'shutdown\n'
    i=0
    while [ $i -lt 20 ] && kill -0 $qemu 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
    if kill -0 $qemu 2>/dev/null; then
        printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-g" >/dev/null || true
    else
        powered_off=yes
    fi
    wait $qemu || true
    kill $llmg_pid $filesg_pid 2>/dev/null; wait $llmg_pid $filesg_pid 2>/dev/null || true
    [ -n "${SHOTS:-}" ] && cp "$tmp"/gui*.ppm "$SHOTS"/   # SHOTS=DIR keeps the screens
    python3 - "$tmp/logg" <<'PY' && gui_hangup=yes
import re, sys
s = open(sys.argv[1], "rb").read().decode("latin-1")
table = s[s.rfind("  pid  ppid thr"):].splitlines()[1:]
rows = [l.split() for l in table if re.match(r"\s+\d+\s+\d+\s+\d+\s", l)]
names = [r[4] if r[3] == "io" else r[3] for r in rows]
assert names.count("sh") == 1 and "terminal" not in names, names
PY
    python3 - "$tmp/logg" <<'PY' && files_ok=yes
import re, sys
s = open(sys.argv[1], "rb").read().decode("latin-1")
assert s.count("agentwin-ok") >= 2, "aw.txt copied to /home/user by Files"
assert "newdir" in s, "a folder made by Files"
assert "ctrlc-130" in s, "Ctrl-C in the terminal window"
assert re.search(r"hist-up\s+hist-up\s+Hist-up", s), "Up, Home, Delete in the terminal window's line mode"
PY
    cat "$tmp/logg" >> "$part"
    pc=$pc python3 - "$tmp"/gui1.ppm "$tmp"/gui2.ppm "$tmp"/gui3.ppm "$tmp"/gui4.ppm "$tmp"/gui5.ppm \
              "$tmp"/gui6.ppm "$tmp"/gui7.ppm "$tmp"/gui8.ppm "$tmp"/gui9.ppm \
              "$tmp"/gui10.ppm "$tmp"/gui11.ppm "$tmp"/gui12.ppm "$tmp"/gui13.ppm \
              "$tmp"/gui14.ppm "$tmp"/gui15.ppm "$tmp"/gui16.ppm "$tmp"/gui17.ppm \
              "$tmp"/gui18.ppm "$tmp"/gui19.ppm "$tmp"/gui20.ppm "$tmp"/gui21.ppm \
              "$tmp"/gui22.ppm <<'PY' && gui_ok=yes
import sys
def load(path):
    d = open(path, "rb").read()
    parts = d.split(b"\n", 3)
    w, h = map(int, parts[1].split())
    return w, h, parts[3]
def px(img, x, y):
    w, h, d = img
    i = 3 * (y * w + x)
    return (d[i] << 16) | (d[i + 1] << 8) | d[i + 2]
(g1, g2, g3, g4, g5, g6, g7, g8, g9, g10, g11, g12, g13, g14, g15, g16, g17, g18, g19,
 g20, g21, g22) = (load(p) for p in sys.argv[1:23])
assert g1[:2] == (1024, 768), "graphics mode"
assert px(g1, 500, 10) == 0x111820, "the top bar"
assert px(g1, 300, 86) == 0x2D6CA2, "the welcome window, focused"
# the logo, light on the welcome window's banner (86-235, 106-218)
assert sum(1 for x in range(86, 235) for y in range(106, 218)
           if px(g1, x, y) != 0x1B3A57) > 300, "the logo in the welcome window"
# and faint on the desktop (702-1000, 508-732): lighter than the gradient
# left of it, at the same height
def light(c): return (c >> 16) + ((c >> 8) & 255) + (c & 255)
assert sum(1 for x in range(702, 1000, 2) for y in range(508, 732, 2)
           if light(px(g1, x, y)) > light(px(g1, 690, y)) + 6) > 300, "the desktop's watermark"
assert px(g2, 150, 114) == 0x2D6CA2, "the clock's window, focused"
assert px(g2, 400, 86) == 0x4A5560, "the welcome window, behind"
# (VGA's text mode: the PC's; AArch64's virt has none, its screen stays
# the GPU's)
import os
assert g3[:2] == (720, 400) or not os.environ.get("pc"), "text mode again"
assert px(g4, 500, 140) == 0x2D6CA2, "the terminal's window, focused"
assert px(g4, 600, 520) == 0x0F1419, "the terminal's background"
# the scrollbar (x 784-796): its thumb has left the bottom after the wheel
bar = [px(g5, 790, y) for y in range(154, 562)]
assert 0x5A6670 in bar, "the scrollbar's thumb"
assert bar[-6] == 0x1A2026, "scrolled back: the thumb is not at the bottom"
# the agent window (content at 168,182): focused, its header, a
# confirmation in the conversation; after Allow, no more
assert px(g6, 500, 172) == 0x2D6CA2, "the agent's window, focused"
assert px(g6, 400, 190) == 0x1B3A57, "the agent window's header"
def asking(img): return sum(1 for x in range(176, 920, 4) for y in range(222, 672, 4)
                            if px(img, x, y) == 0xFFF4E0)
assert asking(g6) > 100, "the agent asks: the confirmation"
assert asking(g7) == 0, "allowed: no confirmation left"
# the recordings window (content at 80,124): focused, a timeline with the
# agent's marks (orange) and calls in its lanes; then a call selected in
# the list of calls, and its details
assert px(g8, 500, 114) == 0x2D6CA2, "the recordings window, focused"
assert px(g8, 400, 134) == 0x1B3A57, "the recordings window's header"
assert sum(1 for x in range(220, 1004) if px(g8, x, 230) == 0xF29B38) >= 2, "the marks"
servers = {0x2D6CA2, 0x3E8E5E, 0xB5651D, 0x7B4FA0, 0xA23B5A, 0x2A8A8A, 0x8A7A2A, 0x5A6670}
def boxes(img): return [px(img, x, y) for x in range(250, 1004, 2) for y in range(244, 584, 4)
                        if px(img, x, y) in servers]
assert len(set(boxes(g8))) >= 2, "servers' boxes in the lanes"
# the step clicked, from its mark to the next, fills the timeline: both
# marks read on their row, each a line 2 pixels wide (1, if a label's
# letter is on the other). Not compared with
# the step's width before the click: a model call of 10 ms in a recording
# of 4 s has its two marks on the same pixels there, a thicker line, and
# the gap to the third was taken for it (mynos-jrso; before, the servers'
# boxes stood for the step: JOURNAL 2026-12-05)
def marks(img):      # (first pixel, width) of each orange line
    out = []
    for x in range(220, 1004):
        if px(img, x, 230) == 0xF29B38:
            if out and x == out[-1][0] + out[-1][1]: out[-1][1] += 1
            else: out.append([x, 1])
    return out
m8, m10 = marks(g8), marks(g10)
assert m10 != m8, "a mark clicked: the timeline as it was"
assert len(m10) >= 2 and m10[0][1] <= 2 and m10[1][0] - m10[0][0] > 600, \
    "a mark clicked: its step fills the timeline: %s, before %s" % (m10, m8)
# (the row's blue, not one pixel of it: a letter may be there, the call's
# text is indented by its depth)
# (at the row's upper edge: across its letters a long call left 599 of blue)
assert any(sum(1 for x in range(90, 990) if px(g9, x, y) == 0x2D6CA2) > 800 for y in range(226, 520, 22)), "a call selected in the list"
# (the second line, the reply, is dark there; grey in the help shown with no call
# selected. Not the title's row: a call of few letters left under 20 of it)
def dark(img): return sum(1 for x in range(98, 900) for y in range(619, 636) if px(img, x, y) >> 16 < 0x48)
assert dark(g9) > 20 and dark(g8) == 0, "its details"
# the System window (content at 20,64): its layers, live
def count(img, colour, x0, y0, x1, y1, step=2):
    return sum(1 for x in range(x0, x1, step) for y in range(y0, y1, step) if px(img, x, y) == colour)
assert px(g11, 500, 54) == 0x2D6CA2, "the System window, focused"
assert count(g11, 0xDCEAF7, 132, 270, 1010, 322) > 500, "services' boxes"
assert count(g11, 0xFBE3D0, 132, 332, 1010, 384) > 500, "drivers' boxes"
assert count(g11, 0x24313C, 132, 412, 1010, 512) > 2000, "the kernel"
assert count(g11, 0xE9ECEF, 132, 534, 1010, 578) > 1000, "the hardware"
assert count(g11, 0xE8762C, 132, 270, 1010, 322, 1) > 100, "OCaml tags (services)"
assert count(g11, 0x5A6670, 132, 332, 1010, 384, 1) > 100, "C tags (drivers)"
# replaying: a call's arrow (red), IPC lit in the kernel, an ended
# process of the recording as a ghost
assert count(g12, 0xD9534F, 132, 140, 1010, 520, 1) > 60, "a call's arrow"
assert count(g12, 0xF29B38, 300, 470, 500, 500) > 100, "IPC lit"
assert count(g12, 0xF1F2F3, 132, 140, 1010, 400) > 300, "a process that ended, as a ghost"
# a new process: outlined
assert count(g13, 0xF29B38, 128, 136, 1014, 240, 1) > 100, "a new process, outlined"
# the close box acts on release, on it
assert count(g14, 0xFFFFFF, 274, 276, 474, 506) > 4000, "a slip off the close box: still open"
# (its title bar gone; not its white, which the label of the replayed call
# may have there)
assert count(g14, 0x2D6CA2, 270, 246, 470, 263) > 300, "the clock's title bar"
assert count(g15, 0x2D6CA2, 270, 246, 470, 263) == 0, "a click on it: closed"
# the top bar's tabs: the agent window's, focused, and its window in front
assert px(g16, 518, 19) == 0x2D6CA2, "the agent window's tab, focused"
assert px(g16, 500, 172) == 0x2D6CA2, "the agent window, in front again"
# another boot's recording: its server, a ghost among the services
assert count(g17, 0xF1F2F3, 132, 270, 1010, 322) > 300, "another boot's service, a ghost"
# Files (content at 40,70): focused, its places and listing; then a text
# viewed (its words, and the Back button)
assert px(g18, 500, 59) == 0x2D6CA2, "the Files window, focused"
assert px(g18, 340, 80) == 0x1B3A57, "the Files window's header"
# (its ink: dark pixels, not one colour: text is antialiased, mynos-uqow)
assert sum(1 for x in range(230, 900) for y in range(180, 220)
           if sum((px(g19, x, y) >> s) & 255 for s in (0, 8, 16)) < 0x120) > 40, "a text viewed"
assert px(g19, 820, 161) == 0x2D6CA2, "the viewer's Back button"
# the tour: its window, then a lesson in the System window, at the birth
# of hello: the green arrow, the processes taking no part faint
assert px(g20, 400, 108) == 0x1B3A57, "the tour's window"
assert count(g21, 0x2E8B57, 132, 140, 1010, 520, 1) > 100, "a lesson: hello is born"
assert count(g21, 0xF8F9FA, 132, 140, 1010, 400) > 300, "a lesson: the others faint"
# the Agents window (at 20,64, focused): its bar, Stop everything, the
# board's and the log's boxes
assert px(g22, 500, 52) == 0x2D6CA2 and px(g22, 500, 80) == 0x1B3A57, "the Agents window"
assert px(g22, 850, 104) == 0x2D6CA2, "the Agents window: Stop everything"
assert count(g22, 0xFFFFFF, 30, 472, 510, 725) > 20000 and count(g22, 0xFFFFFF, 526, 472, 1004, 725) > 20000, \
    "the Agents window: the board, what changed"
PY
    # (failed: the screens left in tmp/, remote-round.sh takes them along)
    [ -n "$gui_ok" ] || { mkdir -p tmp; tar -C "$tmp" -czf tmp/screens-gui.tgz $(cd "$tmp" && ls gui*.ppm w.ppm) || true; }
fi
}

sec_viewer() {
# display/1's viewers (mynos-c9g3.2), a boot of its own (lane c):
# tests/viewer opens the session and a window, reads the screen as vncd
# does (changes, frame), injects keys and the pointer, runs screenshot;
# its lines go to the log ("viewer: done 0 failed"). It is named vncd
# there: displayd gives the keys and the pointer to that one only
if [ -f system/ramdisk.dsk ] && [ -f tests/viewer/viewer.byte ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logv"
    vdisk=tests/fat/run-viewer.img
    cp $disk16 "$vdisk"
    tools/in-container.sh dev sh -c "mcopy -i $vdisk tests/viewer/viewer.byte ::/home/user/vncd.byte"
    # (the viewer holds 52 MB itself: at 256 a system 2 MB larger than the
    # day before was too much for it, on the i386, mynos-pfix)
    DISK=$vdisk MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logv" \
           -monitor "unix:$tmp/mon-v2,server,nowait" &
    qemu=$!
    # (the prompt: up to 60 s; i386's one processor, emulated, with
    # mountd, secretsd and svcfs at boot, took more than 30)
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'mynos:/' "$tmp/logv" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    # (an argument: a mouse that says how far it goes is there, moved below;
    # the AArch64's is a tablet, which the monitor's mouse_move does not move)
    real=mouse; [ "${ARCH:-i386}" = aarch64 ] && real=
    tools/type-keys.py "$tmp/mon-v2" "/home/user/vncd.byte $real\\n"
    [ -n "$real" ] && (
        i=0
        while [ $i -lt $((120 * slow)) ] && ! grep -aq 'viewer: mouse\|viewer: done' "$tmp/logv"; do
            sleep 1; i=$((i + 1))
        done
        # 3000 right and 600 up, past any edge of its screen; then the key
        i=0
        while [ $i -lt 30 ]; do printf 'mouse_move 100 -20\n'; sleep 0.05; i=$((i + 1)); done |
            socat - "UNIX-CONNECT:$tmp/mon-v2" >/dev/null
        sleep 1
        printf 'sendkey ctrl-alt-esc\n' | socat - "UNIX-CONNECT:$tmp/mon-v2" >/dev/null
    ) &
    # (120 s: its checks of the display's animations, kernels and present
    # wait for what the display does in time; 60 was passed at 64 on a
    # loaded test machine, mynos-ss2l)
    i=0
    while [ $i -lt $((120 * slow)) ] && ! grep -aq 'viewer: done' "$tmp/logv"; do
        sleep 1; i=$((i + 1))
    done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-v2" >/dev/null || true
    wait $qemu || true
    grep -a 'viewer: ' "$tmp/logv" >> "$part"
    rm -f "$vdisk"
fi
}

sec_ipc() {
# typed IPC between machines (mynos-3vfk.2), a boot of its own (lane b):
# the package nettools' sshd and ipcd; the keys made in MyNOS as the
# manual's 9.10 says (ssh-keygen, its line in authorized_keys, one ssh to
# trust the host's key); the machine imports its own fatfs (exported
# read-only) and tmpfs (not exported) as self/fatfs and self/tmpfs,
# through SSH (a channel forwarded to ipcd), and tests/ipc checks them
# from inside ("ipctest: done 0 failed"). Two
# machines, and one of them stopping, were tried by hand
# (doc/decisions/remote-ipc.md, Tests).
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
if [ -f system/ramdisk.dsk ] && [ -n "$nt" ] && [ -f tests/ipc/ipctest.byte ] \
       && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logipc"
    w=tests/fat/run-ipc
    idisk=$w.img
    rm -rf "$w"; mkdir -p "$w/ipc" "$w/pkg"
    tar -xf "$nt" -C "$w/pkg" ./nettools.byte
    echo "$fs read-only" > "$w/ipc/exports"
    printf 'self 127.0.0.1\n' > "$w/ipc/peers"
    printf 'hello, ipc!\n' > "$w/ipc/hello.txt"
    python3 -c "import sys; open(sys.argv[1], 'wb').write(bytes(i % 251 for i in range(100000)))" \
        "$w/ipc/big.bin"
    cp $disk16 "$idisk"
    tools/in-container.sh dev sh -c "mmd -i $idisk ::/etc/ipc && mcopy -i $idisk $w/ipc/* ::/etc/ipc/ && mcopy -i $idisk $w/pkg/nettools.byte ::/home/user/nettools.byte && mcopy -i $idisk tests/ipc/ipctest.byte ::/home/user/ipctest.byte && mmd -i $idisk ::/home/user/proj && mcopy -i $idisk tests/mounts/fsdirect.byte tests/mounts/fsmap.byte tests/mounts/fencetry tests/mounts/fence.sh tests/mounts/fence-net.sh ::/home/user/proj/"
    NET=1 DISK=$idisk MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logipc" \
           -monitor "unix:$tmp/mon-ipc,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'mynos:/' "$tmp/logipc" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    # (ssh-keygen waited for, not slept: on a loaded i386 4 s were too
    # few, and ssh, sshfs and ipcd had no key)
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte ssh-keygen; echo keygen-$((40 + 2))\n'
    i=0
    while [ $i -lt $((60 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'keygen-42'; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-ipc" 'cp /etc/secrets/ssh/id_ed25519.pub /etc/secrets/ssh/authorized_keys\n'
    sleep 1
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte sshd &\n'; sleep $((4 * slow))
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte ssh 127.0.0.1 echo logged-in\n'
    i=0
    while [ $i -lt $((60 * slow)) ] && ! grep -aq 'Trust it' "$tmp/logipc"; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-ipc" 'yes\n'
    i=0
    while [ $i -lt $((60 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'logged-in'; do
        sleep 1; i=$((i + 1))
    done
    # (when ssh did not log in: the boot's last lines, to see why)
    tr -d '\r' < "$tmp/logipc" | grep -aqx 'logged-in' ||
        tr -d '\r' < "$tmp/logipc" | grep -av "$(printf '\033')\\[K" | tail -30 | sed 's/^/ipclog: /' >> "$part"
    # (ssh, ending, may still read a key or two: what is typed next waits)
    sleep $((3 * slow))
    # sshfs (mynos-ewyy.3): this machine's /home/user through its own sshd,
    # mounted at /net/self: a file written there, read here and there;
    # then unmounted and its sshfs ended
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte sshfs 127.0.0.1:/home/user self &\n'
    i=0
    while [ $i -lt $((30 * slow)) ] && ! grep -aq 'at /net/self' "$tmp/logipc"; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-ipc" 'echo sftp-$((40 + 2)) > /net/self/sf.txt; cat /home/user/sf.txt; cat /net/self/sf.txt; echo sshfs-done\n'
    i=0
    while [ $i -lt $((30 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'sshfs-done'; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte sshfs -u self; [ -d /net/self ] || echo unmounted-$((6 * 7))\n'
    sleep $((3 * slow))
    # a confined command (mynos-ewyy.4: ns -p task, an agent's task's
    # profile): its project read and written, /etc/secrets not there; and
    # fs/1 spoken to fatfs directly, past the mount table (fsdirect):
    # fatfs's own check refuses the same (Fsguard); unconfined, allowed
    # (each command waited for, by a line of its own after it, and each
    # approval typed once approvalsd says that it is asked: with fixed
    # sleeps a loaded machine lost lines, x86-64's whole suite, 2026-12-22)
    ipcsays() { i=0; while [ $i -lt $(($1 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqE "$2"; do sleep 1; i=$((i + 1)); done; }
    ckn=0
    ck() { ckn=$((ckn + 1)); tools/type-keys.py "$tmp/mon-ipc" "$1; echo ck-$ckn\\n"; ipcsays 30 "(^|[$] )ck-$ckn\$"; }
    # N YES|NO DONE COMMAND: the command in the background, its request N
    # answered, then DONE waited for
    asked() {
        tools/type-keys.py "$tmp/mon-ipc" "{ $4; } &\\n"
        ipcsays 30 "approvalsd: $1: .* asks: "
        tools/type-keys.py "$tmp/mon-ipc" "approve $1 $2\\n"
        ipcsays 30 "(^|[$] )$3\$"; sleep $((2 * slow))
    }
    ck 'echo s3cret-$((6 * 7)) > /etc/secrets/x; echo here > /home/user/proj/in.txt'
    # a confined read of a secret asks a person (secretsd, mynos-ewyy.7):
    # yes; and while the question waits the others have theirs: a login
    # by ssh, whose keys are secrets on both sides (mynos-ru0r)
    tools/type-keys.py "$tmp/mon-ipc" '{ ns -p task PROJECT=/home/user/proj cat /etc/secrets/x; echo sec-$?; } &\n'
    ipcsays 30 'approvalsd: 1: .* asks: '
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte ssh 127.0.0.1 echo meanwhile\n'
    ipcsays 40 '^meanwhile$'
    # (looked at before the answer, which would let a login held go on)
    if tr -d '\r' < "$tmp/logipc" | grep -aqx 'meanwhile' &&
       ! tr -d '\r' < "$tmp/logipc" | grep -aqE '(^|[$] )sec-0$'; then
        echo "secretsd: a login while a question waits: ok" >> "$part"
    fi
    sleep $((3 * slow))    # (ssh, ending, may still read a key)
    tools/type-keys.py "$tmp/mon-ipc" 'approve 1 y\n'
    ipcsays 30 '(^|[$] )sec-0$'; sleep $((2 * slow))
    # then no
    asked 2 n sec-1 'ns -p task PROJECT=/home/user/proj cat /etc/secrets/x; echo sec-$?'
    # a folder asked for from the fence, given on a yes (the guide
    # agent-fence.md, step 2)
    asked 3 y 'fence-[0-9]+' 'ns -p task PROJECT=/home/user/proj sh /home/user/proj/fence.sh'
    # an answer that is no person's (mynos-tvlq): from the fence, where the
    # agent that asks may run approve too, refused; the question still waits
    # for the person's, a no
    tools/type-keys.py "$tmp/mon-ipc" '{ ns -p task PROJECT=/home/user/proj cat /etc/secrets/x; echo own-$?; } &\n'
    ipcsays 30 'approvalsd: 4: .* asks: '
    ck 'ns -p task PROJECT=/home/user/proj approve 4 y; echo self-$?'
    tools/type-keys.py "$tmp/mon-ipc" 'approve 4 n\n'; ipcsays 30 '(^|[$] )own-1$'
    ck 'ns -p task PROJECT=/home/user/proj cat /home/user/proj/in.txt; echo prj-$?'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' etc/secrets/x'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' home/user/proj/../../../etc/secrets/x'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' home/user/proj/in.txt'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' home/user/proj/new.txt w'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' etc/new.conf w'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' home/user/ipctest.byte'
    # the arguments of a process (/proc's cmdline, mynos-7wqy.9): of its own,
    # yes; of one outside its namespace (init), not to a confined program
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte args self'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte args 1'
    # the same files asked of pagerd, which opens them itself (mynos-ih0t);
    # pagerd has one of them mapped already, and its pages, for another
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/proj/fsmap.byte -hold 60 /home/user/ipctest.byte &\n'
    ipcsays 30 '(^|[$] )fsmap: held$'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsmap.byte /home/user/proj/in.txt /home/user/ipctest.byte /home/user/proj/../ipctest.byte'
    ck '/home/user/proj/fsmap.byte /home/user/nettools.byte'
    ck '/home/user/proj/fsdirect.byte '$fs' etc/secrets/x; echo confined-done'
    # FAT does not tell capitals: another way to write the same names is no
    # way round (mynos-5nvd); nor is the folder above under another name
    # nor is what is under the files: the disk's sectors (mynos-bn4n)
    # (not there at all; and named in /etc/fences, its driver still refuses)
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte sectors'
    ck 'echo "task ata0 vblk0" > /etc/fences; ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte sectors; rm /etc/fences'
    ck '/home/user/proj/fsdirect.byte sectors'
    # which services are there, by their names and by their ports' numbers
    # (fence-services.md, mynos-belk)
    ck '/home/user/proj/fencetry list /home/user/proj/services'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fencetry try /home/user/proj/services'
    ck 'ns -p task-offline PROJECT=/home/user/proj /home/user/proj/fencetry offline /home/user/proj/services'
    # one more, that the owner adds
    ck 'echo "task-offline clipboard # mine" > /etc/fences'
    ck 'ns -p task-offline PROJECT=/home/user/proj /home/user/proj/fencetry added /home/user/proj/services; rm /etc/fences'
    # and a fence in a fence is no wider: the whole /tmp, the network
    ck 'echo out > /tmp/outside; mkdir /tmp/t1; ns -p task-offline PROJECT=/home/user/proj TASK=t1 ns -p task PROJECT=/home/user/proj cat /tmp/outside; echo wider-$?'
    ck 'ns -p task-offline PROJECT=/home/user/proj ns -p task PROJECT=/home/user/proj /home/user/proj/fencetry nested /home/user/proj/services'
    ck 'log | grep "clipboard: not for namespace" | head -n 1'
    ck 'cat /etc/SECRETS/x; echo upper-$?'
    ck '/home/user/proj/fsdirect.byte '$fs' ETC/Secrets/x'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' etc/SECRETS/x'
    ck 'ns -p task PROJECT=/home/user/proj /home/user/proj/fsdirect.byte '$fs' Home/User/PROJ/in.txt'
    ck '/home/user/proj/fsdirect.byte '$fs' etc mv etc2'
    ck '/home/user/proj/fsdirect.byte '$fs' etc2/secrets/x'
    ck '/home/user/proj/fsdirect.byte '$fs' etc2 mv etc'
    ck '/home/user/proj/fsdirect.byte '$fs' /ETC/ mv etc3'
    ck '/home/user/proj/fsdirect.byte '$fs' etc3 mv etc'
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte ipcd &\n'; sleep $((3 * slow))
    # (ipcd may not be ready yet on a loaded machine, or its line lost:
    # ipc says so, and both are typed again; a second ipcd ends at once)
    n=0
    while [ $n -lt 4 ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'self/tmpfs'; do
        [ $n -gt 0 ] && { tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte ipcd &\n'; sleep $((3 * slow)); }
        tools/type-keys.py "$tmp/mon-ipc" '/home/user/nettools.byte ipc import self '$fs' tmpfs\n'
        i=0
        while [ $i -lt $((15 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'self/tmpfs'; do
            sleep 1; i=$((i + 1))
        done
        n=$((n + 1))
    done
    tools/type-keys.py "$tmp/mon-ipc" '/home/user/ipctest.byte self\n'
    i=0
    while [ $i -lt $((120 * slow)) ] && ! grep -aq 'ipctest: done' "$tmp/logipc"; do
        sleep 1; i=$((i + 1))
    done
    # the imports are mounts too (mynos-ewyy.5): self's fatfs at
    # /net/self/disk, its tmpfs at /net/self/tmp
    tools/type-keys.py "$tmp/mon-ipc" 'cat /net/self/disk/etc/ipc/hello.txt; ls /net/self > /tmp/net.txt; echo net-ls-$?; cat /tmp/net.txt; echo netmounts-done\n'
    i=0
    while [ $i -lt $((30 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'netmounts-done'; do
        sleep 1; i=$((i + 1))
    done
    # a fence and the imported disk (mynos-ma7e): a folder of it bound on
    # a yes, then fs/1 to the proxy directly: that folder only
    asked 5 y fencenet-done 'ns -p task PROJECT=/home/user/proj sh /home/user/proj/fence-net.sh '$fs
    # every typed service a folder (svcfs, mynos-ewyy.6): mountd's; and a
    # path's resolution in a recording (mynos-ewyy.8)
    tools/type-keys.py "$tmp/mon-ipc" 'ls /svc/mount > /tmp/svc.txt; n=0; while read l; do n=$((n + 1)); done < /tmp/svc.txt; echo svc-entries-$n; cat /svc/mount/schema.json; ls -l /svc/mount; [ -d /svc/svcfs ] || echo svc-self-$((6 * 7)); echo svc-done\n'
    i=0
    while [ $i -lt $((30 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'svc-done'; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-ipc" 'trace -o /tmp/r.trc cat /net/self/disk/etc/ipc/hello.txt > /tmp/o.txt; trace calls /tmp/r.trc > /tmp/c.txt; cat /tmp/c.txt; echo trace-done\n'
    i=0
    while [ $i -lt $((60 * slow)) ] && ! tr -d '\r' < "$tmp/logipc" | grep -aqx 'trace-done'; do
        sleep 1; i=$((i + 1))
    done
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-ipc" >/dev/null || true
    wait $qemu || true
    tr -d '\r' < "$tmp/logipc" | grep -ao 'ipctest: .*' >> "$part"
    tr -d '\r' < "$tmp/logipc" | grep -aoE 'sshfs: .*|sftp-42|unmounted-42|sec-[0-9]+|upper-[0-9]+|wider-[0-9]+|fence: .*|registry: .*|approvalsd: 4: an answer refused.*|self-[0-9]+$|own-[0-9]+|prj-[0-9]+|fsdirect: .*|fsmap: .*|hello, ipc!|net-ls-[0-9]+|s3cret-42|fence-[0-9]+|Long names work.|svc-entries-[0-9]+|svc-self-42| +0 +-  list|"mount/1"|resolve /net/self[^ ]* [^ ]*' >> "$part"
    # (when it did not finish: the console's last lines, to see why)
    grep -aq 'ipctest: done' "$tmp/logipc" ||
        tr -d '\r' < "$tmp/logipc" | grep -av "$(printf '\033')\\[K" | tail -30 | sed 's/^/ipc-log: /' >> "$part"
    rm -rf "$w" "$idisk"
fi
}

sec_wg() {
# WireGuard (mynos-o6qh): netd's wg0 against tools/wg-peer.py, a peer in
# Python on the host (10.0.2.2:47120 from the guest), a boot of its own
# (lane c). A configuration with an unknown name is refused (its line
# named); wg up /etc/wg-test.conf (not /etc/wg0.conf, which netd
# would bring up at boot), whose PersistentKeepalive starts the
# handshake at once; the peer answers the first initiation with a cookie
# (as a responder under load), so the second carries its mac2; MyNOS
# pings 10.77.0.1 and asks it a DNS question (UDP); the peer pings MyNOS,
# then starts a handshake of its own and pings again with its keys (MyNOS
# the responder); wg show; wg down, and the tunnel is gone. Against
# Linux's wg: tools/wg-linux-test.sh (doc/decisions/wireguard.md).
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
if [ -f system/ramdisk.dsk ] && [ -n "$nt" ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logwg"
    w=tests/fat/run-wg
    rm -rf "$w"; mkdir -p "$w"
    tar -xf "$nt" -C "$w" ./nettools.byte
    set -- $(python3 tools/wg-peer.py genkey) $(python3 tools/wg-peer.py genkey)
    printf '[Interface]\nPrivateKey = %s\nAddress = 10.77.0.2/24\n\n[Peer]\nPublicKey = %s\nEndpoint = 10.0.2.2:47120\nAllowedIPs = 10.77.0.0/24\nPersistentKeepalive = 25\n' \
        "$1" "$4" > "$w/wg0.conf"
    printf '[Interface]\nPrivateKey = %s\nAddress = 10.77.0.2/24\nListenPorts = 1\n' "$1" > "$w/bad.conf"
    echo "$1" > "$w/wg.key"
    python3 tools/wg-peer.py run 47120 "$3" "$2" --cookie > "$tmp/logwgpeer" 2>&1 &
    peer=$!
    cp $disk16 "$w.img"
    tools/in-container.sh dev sh -c "mcopy -i $w.img $w/nettools.byte ::/home/user/nettools.byte && mcopy -i $w.img $w/wg0.conf ::/etc/wg-test.conf && mcopy -i $w.img $w/bad.conf ::/home/user/bad.conf && mcopy -i $w.img $w/wg.key ::/etc/secrets/wg.key"
    NET=1 DISK=$w.img MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logwg" \
           -monitor "unix:$tmp/mon-wg,server,nowait" &
    qemu=$!
    upto_wg() {   # $1 s at most until the console has $2 (a regexp)
        i=0
        while [ $i -lt $(($1 * slow)) ] && ! tr -d '\r' < "$tmp/logwg" | grep -aq -- "$2"; do
            sleep 1; i=$((i + 1))
        done
    }
    upto_wg 30 'mynos:/'
    # (wg pubkey: the public key Python computed; wg genkey: a key)
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte wg pubkey < /etc/secrets/wg.key\n'
    upto_wg 20 "^$2"
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte wg genkey | /home/user/nettools.byte wg pubkey\n'
    sleep $((3 * slow))
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte wg up /home/user/bad.conf\n'
    upto_wg 30 'has no ListenPorts'
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte wg up /etc/wg-test.conf\n'
    # (the cookie costs the handshake a retry: 5 s)
    upto_wg 30 'wg0: a session with'
    tools/type-keys.py "$tmp/mon-wg" 'ping 10.77.0.1 2\n'
    upto_wg 30 'reply from 10.77.0.1'
    sleep $((3 * slow))   # (its second ping: what is typed next waits)
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte dig mynos.test A @10.77.0.1\n'
    upto_wg 30 'IN A *10.77.0.1'
    # (the peer pings 4 s after MyNOS's first ping, then its handshake)
    i=0
    while [ $i -lt $((30 * slow)) ] && ! grep -aq 'echo reply 2' "$tmp/logwgpeer"; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte wg\n'
    upto_wg 20 'latest handshake'
    tools/type-keys.py "$tmp/mon-wg" '/home/user/nettools.byte wg down\n'; sleep $((2 * slow))
    tools/type-keys.py "$tmp/mon-wg" 'ping 10.77.0.1 1\n'
    upto_wg 20 '10.77.0.1: timeout'
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-wg" >/dev/null || true
    wait $qemu || true
    kill $peer 2>/dev/null; wait $peer 2>/dev/null || true
    grep -a '^wg-peer: ' "$tmp/logwgpeer" | sed 's/^/wg: /' >> "$part"
    tr -d '\r' < "$tmp/logwg" | grep -aqx -- "$2" && echo "wg: wg pubkey: Python's public key" >> "$part"
    [ "$(tr -d '\r' < "$tmp/logwg" | grep -av "$(printf '\033')" | grep -axE '[A-Za-z0-9+/]{43}=' | grep -cvx -- "$2")" -ge 1 ] &&
        echo "wg: wg genkey | wg pubkey: a key" >> "$part"
    tr -d '\r' < "$tmp/logwg" | grep -av "$(printf '\033')\\[K" |
        grep -a 'has no ListenPorts\|netd: wg0\|reply from 10.77\|IN A *10.77\|latest handshake\|transfer: \|10.77.0.1: ' |
        sed 's/^/wg: /' >> "$part"
    rm -rf "$w" "$w.img"
fi
}

# the MyNOS network (mynos-o6qh.8; doc/guides/mynos-network.md):
# tools/wg-join-test.sh, mynos-hubd in the wg container (wireguard-go),
# two MyNOS joining with codes, names, a page and remote IPC through the
# hub, a reboot, a clock a week behind (timed), leaving. Where podman,
# its image mynos-wg and /dev/net/tun are (not inside run-tests-all's
# containers); lane k, alone: two boots and a container for some 10 min
wgnet_ok() {
    command -v podman >/dev/null 2>&1 && podman image exists mynos-wg 2>/dev/null &&
        [ -c /dev/net/tun ]
}
sec_wgnet() {
if [ -f system/ramdisk.dsk ] && [ -f tests/fat/fat16.img ] && wgnet_ok; then
    timeout 1200 tools/wg-join-test.sh > "$tmp/wgnet.log" 2>&1 || true
    grep -a '^wg-join: ' "$tmp/wgnet.log" >> "$part"
fi
}

# the Game Boy's link cable between two MyNOS machines (mynos-wsnk):
# tools/gblink-test.sh, two VMs on the emulators' disk, a camlboy in each,
# linked through the host; lane k, two boots
sec_gblink2() {
if [ -f system/ramdisk.dsk ] && [ -f tests/emu/emu.img ]; then
    timeout 400 tools/gblink-test.sh > "$tmp/gblink2.log" 2>&1 || true
    grep -a '^gblink2: ' "$tmp/gblink2.log" >> "$part"
fi
}

# Linux mounts MyNOS's /home/user with sshfs (mynos-rvp5): tools/sshfs-test.sh,
# nettools' sshd and its SFTP, the host's sshfs; where sshfs and /dev/fuse
# are (not inside run-tests-all's containers); lane k, a boot of a minute
sshfs_ok() {
    command -v sshfs >/dev/null 2>&1 && command -v fusermount >/dev/null 2>&1 && [ -c /dev/fuse ]
}
sec_sshfs() {
if [ -f system/ramdisk.dsk ] && [ -f tests/fat/fat32.img ] && sshfs_ok; then
    timeout 400 tools/sshfs-test.sh > "$tmp/sshfs.log" 2>&1 || true
    grep -a '^sshfs: ' "$tmp/sshfs.log" >> "$part"
fi
}

# pkg over SSH (mynos-prqf): tools/pkg-ssh-test.sh, nettools upgraded
# through a session of its own sshd, then service restart sshd; where the
# host has an ssh client (the test container since openssh-client); lane k
pkgssh_ok() { command -v ssh >/dev/null 2>&1 && command -v ssh-keygen >/dev/null 2>&1; }
sec_pkgssh() {
if [ -f system/ramdisk.dsk ] && [ -f tests/fat/fat32.img ] && pkgssh_ok; then
    timeout 600 tools/pkg-ssh-test.sh > "$tmp/pkgssh.log" 2>&1 || true
    grep -a '^pkgssh: ' "$tmp/pkgssh.log" >> "$part"
fi
}

sec_record() {
# recording (mynos-o7p): the virtio sound card's microphone, a tone of a
# PulseAudio server's own (the test container has it; not on a host
# without one, nor the i386, whose card is a Sound Blaster)
if [ -f record/record.byte ] && command -v pulseaudio >/dev/null 2>&1 && [ "${ARCH:-i386}" != i386 ]; then
    tests/sound/record-check.sh >> "$part" 2>&1 || true
    # the same through a PC's HD Audio, its codec's microphone (mynos-y4eq)
    [ "${ARCH:-i386}" != x86_64 ] || RECORD_CARD=hda tests/sound/record-check.sh >> "$part" 2>&1 || true
fi
}

sec_ipc_pair() {
# typed IPC between machines: finding and pairing them (mynos-3vfk.5), two
# boots at once (lane h) on one segment (QEMU's -netdev socket,mcast;
# fixed addresses, /etc/address, as doc/guides/remote-ipc.md has them:
# no DHCP there), where a broadcast
# reaches. A exports fatfs read-only and runs sshd; both run ipcd. B hears
# A's announcement (ipc peers: new), pairs with it (ipc trust a, its
# code), is refused while A does not trust it, then A pairs with B (the
# same code) and tests/ipc's checks pass through sshd's user ipc. Lines
# "ipcpair: ...". Then a window of B's program on A's screen (phase 2,
# mynos-3vfk.3): A exports display for windows only and starts its
# graphical session; B is refused A's screen as a viewer, opens a red
# window there (MYNOS_DISPLAY=a/display), which A sees, types into, sees
# turn partly green, and sees go when B's program ends. Lines
# "ipcwin: ..." (tests/ipc/wintest.ml). Then the agents of both machines
# given the same task in three ways, recorded together and measured
# (mynos-hhmr.14): lines "ipcagents: ..."; before them, the first call on
# A's new link to B, before its key proof (mynos-yk1a): "ipcproof: ..."
nt=$(ls -t tmp/packages/packages/nettools-*.tar 2>/dev/null | head -1)
if [ -f system/ramdisk.dsk ] && [ -n "$nt" ] && [ -f tests/ipc/ipctest.byte ] \
       && [ -f tests/fat/fat16.img ]; then
    w=tests/fat/run-ipcpair
    rm -rf "$w"; mkdir -p "$w/a" "$w/b" "$w/pkg"
    tar -xf "$nt" -C "$w/pkg" ./nettools.byte
    # phase 3 (mynos-3vfk.4): whoami and approvals for b only, clipboard
    # for a machine c, which b is not
    # mynos-hhmr.13: A's recorder (traced) for b
    # mynos-hhmr.14: A's agent for b, B's board for a
    printf "$fs"' read-only\ndisplay windows\nwhoami full b\napprovals full b\nclipboard full c\ntrace full b\nagent full b\n' \
        > "$w/a/exports"
    printf 'board full a\n' > "$w/b/exports"
    # the agents' model: a fake one on each machine (tests/ipc/fakellm.ml;
    # the segment has no way out to the host's), 2 s an answer; their rules
    # without the board, and with it (A takes from B's)
    printf 'LLM_DEFAULT=fake\nLLM_FAKE_API=anthropic\nLLM_FAKE_MODEL=fake-claude\nLLM_FAKE_KEY=k\nLLM_FAKE_URL=http://127.0.0.1:8090/v1\nLLM_FAKE_PRICE_IN=5\nLLM_FAKE_PRICE_OUT=25\nLLM_FAKE_PRICE_CACHE_READ=0.5\nLLM_FAKE_PRICE_CACHE_WRITE=6.25\n' \
        > "$w/llm.env"
    printf 'AGENT_TASKS=3\nAGENT_LEND=all\n' > "$w/agent.env"
    cp "$w/agent.env" "$w/plain.env"
    # a model that coordinates (mynos-hhmr.15): the fake one's steps, four
    # parts handed on in one answer without waiting, then their results
    p='{"machine": "%s", "task": "[read_file] /etc/ipc/name", "budget": "5000", "wait": "no"}'
    printf "[delegate] $p && [delegate] $p && [delegate] $p && [delegate] $p ;; [results] {}\n" \
        here a here a > "$w/plan.txt"
    printf 'AGENT_TASKS=3\nAGENT_LEND=all\nAGENT_BOARD=b/board\n' > "$w/a-board.env"
    printf 'AGENT_TASKS=3\nAGENT_LEND=all\nAGENT_BOARD=board\n' > "$w/b-board.env"
    printf '%s\n' '/home/user/wintest.byte look c03020 10000 300' '/home/user/vncd.byte key' \
        '/home/user/wintest.byte look 20c030 1000 120' '/home/user/wintest.byte look c03020 0 120' \
        > "$w/wincheck.sh"
    printf 'a\n' > "$w/a/name"
    printf 'hello, ipc!\n' > "$w/a/hello.txt"
    python3 -c "import sys; open(sys.argv[1], 'wb').write(bytes(i % 251 for i in range(100000)))" \
        "$w/a/big.bin"
    printf 'b\n' > "$w/b/name"
    printf '10.0.9.1/24\n' > "$w/a.address"; printf '10.0.9.2/24\n' > "$w/b.address"
    for m in a b; do
        cp $diskpair "$w/$m.img"
        tools/in-container.sh dev sh -c "mmd -i $w/$m.img ::/etc/ipc && mcopy -i $w/$m.img $w/$m/* ::/etc/ipc/ && mcopy -i $w/$m.img $w/pkg/nettools.byte ::/home/user/nettools.byte && mcopy -i $w/$m.img tests/ipc/ipctest.byte ::/home/user/ipctest.byte && mcopy -i $w/$m.img tests/ipc/wintest.byte ::/home/user/wintest.byte && mcopy -i $w/$m.img tests/ipc/wintest.byte ::/home/user/vncd.byte && mcopy -i $w/$m.img tests/ipc/whotest.byte ::/home/user/whotest.byte && mcopy -i $w/$m.img tests/ipc/tracetest.byte ::/home/user/tracetest.byte && mcopy -i $w/$m.img $w/wincheck.sh ::/home/user/wincheck.sh && mcopy -i $w/$m.img $w/$m.address ::/etc/address && mcopy -i $w/$m.img tests/ipc/fakellm.byte ::/home/user/fakellm.byte && mcopy -i $w/$m.img $w/llm.env ::/etc/secrets/ && mcopy -i $w/$m.img $w/agent.env ::/etc/ && mcopy -i $w/$m.img $w/plain.env $w/plan.txt ::/home/user/ && mcopy -i $w/$m.img $w/$m-board.env ::/etc/board.env"
    done
    seg=230.0.0.1:47631
    # (512 MB on AArch64: with A's agents and recordings, 256 left the
    # virtio GPU no room for the screen once, "refused 1024x768")
    pair_mem=512
    qpids=
    for m in a b; do
        : > "$tmp/logipc-$m"
        NET=1 NETDEV="socket,id=n0,mcast=$seg,localaddr=127.0.0.1" MAC=52:54:00:00:00:$m$m \
            DISK=$w/$m.img MEM=$pair_mem tools/run-qemu.sh "$ocamlrun" \
            services/registry/registry services/fs/memrofs/memrofsd \
            system/ramdisk.dsk \
            -- -machine vmport=off -display none -serial null -serial "file:$tmp/logipc-$m" \
               -monitor "unix:$tmp/mon-ipc-$m,server,nowait" &
        qpids="$qpids $!"
    done
    # PATTERN in machine M's console (lines, without "\r"), within S seconds
    seen() { tr -d '\r' < "$tmp/logipc-$1" | grep -aqE "$2"; }
    upto() { i=0; while [ $i -lt $(($2 * slow)) ] && ! seen "$1" "$3"; do sleep 1; i=$((i + 1)); done; }
    tk() { tools/type-keys.py "$tmp/mon-ipc-$1" "$2"; }
    upto a 40 'mynos:/'; upto b 40 'mynos:/'
    upto a 30 'netd: address 10\.0\.9\.1/24 \(fixed'; upto b 30 'netd: address 10\.0\.9\.2/24 \(fixed'
    seen a 'netd: address 10\.0\.9\.1/24 \(fixed' && seen b 'netd: address 10\.0\.9\.2/24 \(fixed' &&
        echo "ipcpair: ok fixed addresses (/etc/address)" >> "$part"
    tk a '/home/user/nettools.byte sshd &\n'; upto a 60 'sshd: listening'
    tk a '/home/user/nettools.byte ipcd &\n'; tk b '/home/user/nettools.byte ipcd &\n'
    # B hears A (an announcement every 10 s)
    n=0
    while [ $n -lt 8 ] && ! seen b '^a +10\.0\.9\.1:22 +new$'; do
        sleep $((5 * slow)); tk b '/home/user/nettools.byte ipc peers\n'; sleep 2; n=$((n + 1))
    done
    seen b '^a +10\.0\.9\.1:22 +new$' && echo "ipcpair: ok heard" >> "$part"
    # M OTHER: M pairs with OTHER; the command typed again once if its
    # question does not come (keys typed while a loaded machine's console
    # is busy may be lost: "ipc trust" without its " a" only listed the
    # machines, B never trusted A, and every later step waited out its
    # limit, 40 minutes and more, mynos-bi6o)
    # Both ask before either sees the code (mynos-cog0); B says yes, A only later
    ask_on() {
        for try in 1 2; do
            tk "$1" "/home/user/nettools.byte ipc trust $2\\n"; upto "$1" 30 "^Waiting for $2,"
            seen "$1" "^Waiting for $2," && break
        done
    }
    ask_on b a; upto a 30 'b .*asks to pair'; ask_on a b
    for m in a b; do upto $m 60 'The same \(yes/no\)'; done
    tk b 'yes\n'; upto b 20 '^a trusted'
    tk b '/home/user/nettools.byte ipc import a '$fs' tmpfs\n'; upto b 30 '^a/tmpfs$'
    tk b '/home/user/ipctest.byte a untrusted\n'; upto b 120 'ipctest: (ok|FAIL) refused'
    tk a 'yes\n'; upto a 20 '^b trusted'
    ca=$(tr -d '\r' < "$tmp/logipc-a" | grep -ao 'code: [0-9]* [0-9]*' | tail -1)
    cb=$(tr -d '\r' < "$tmp/logipc-b" | grep -ao 'code: [0-9]* [0-9]*' | tail -1)
    [ -n "$ca" ] && [ "$ca" = "$cb" ] && echo "ipcpair: ok the same code on both" >> "$part"
    # a trusted member's exported disk comes at /net/NAME by itself
    # (mynos-5igf): A exports its fatfs; B, which trusts A, hears it in
    # A's announcements (every 10 s) and mounts it
    n=0
    while [ $n -lt 6 ] && ! seen b '^autonet-0$'; do
        tk b '[ -d /net/a/disk/etc/ipc ] && echo autonet-$((1 - 1))\n'; sleep $((10 * slow)); n=$((n + 1))
    done
    seen b '^autonet-0$' && echo "ipcpair: ok a's disk at /net/a/disk by itself" >> "$part"
    # not paired: the rest cannot pass; a FAIL, and the machines stopped
    # at once rather than every step waiting out its limit (mynos-bi6o)
    if ! seen b '^a trusted' || ! seen a '^b trusted'; then
        echo "ipcpair: FAIL not paired (a trusts b: $(seen a '^b trusted' && echo yes || echo no), b trusts a: $(seen b '^a trusted' && echo yes || echo no)): the rest skipped" >> "$part"
    else
    tk b '/home/user/ipctest.byte a\n'; upto b 180 'ipctest: done'
    # the two machines recorded together (mynos-hhmr.13, module Tracing):
    # A's traced, imported by B; tests/ipc/tracetest.ml's checks, then
    # trace -m a around a call to A, and its JSON for Perfetto. Lines
    # "ipctrace: ..."
    tk a 'traced &\n'; sleep 2
    tk b '/home/user/nettools.byte ipc import a trace\n'; upto b 30 '^a/trace$'
    tk b '/home/user/tracetest.byte a\n'; upto b 180 'tracetest: done'
    # on B's disk: KEEP=1 keeps them (the recording, its JSON for Perfetto)
    tk b 'trace -m a -o /home/user/m.trace /home/user/tracetest.byte a list\n'
    upto b 120 '^recording: /home/user/m.trace'
    tk b 'trace json /home/user/m.trace /home/user/m.json\n'; upto b 60 'm.json: open it'
    # lines of M's console matching PATTERN
    count_on() { tr -d '\r' < "$tmp/logipc-$1" | grep -acE "$2"; }
    # (trace calls, waited for to its end: keys typed while a machine's
    # console is busy printing may be lost, on a loaded host)
    n0=$(count_on b '^== 2 machines')
    tk b 'trace calls /home/user/m.trace\n'; i=0
    while [ $i -lt $((60 * slow)) ] && [ "$(count_on b '^== 2 machines')" -le "$n0" ]; do
        sleep 1; i=$((i + 1))
    done
    # the same task in three ways (mynos-hhmr.14): 4 parts, each a file
    # read by a machine's agent (its model 2 s an answer, twice), given by
    # B's agentbench to here (B) and A in turn, by a contract net, and on
    # B's board; each recorded with A (trace -m a) and measured. Then a
    # machine's agent falls (A's, killed once it runs a part): the board
    # gives its part to B when its lease runs out; delegation loses it
    # M COMMAND READY: the command typed on M, then one more line READY
    # waited for; typed again once if it does not come
    start_on() {
        s0=$(count_on "$1" "$3")
        for try in 1 2; do
            tk "$1" "$2"; i=0
            while [ $i -lt $((30 * slow)) ] && [ "$(count_on "$1" "$3")" -le "$s0" ]; do
                sleep 1; i=$((i + 1))
            done
            [ "$(count_on "$1" "$3")" -gt "$s0" ] && return 0
        done
        return 0
    }
    for m in a b; do start_on $m '/home/user/fakellm.byte 8090 2 &\n' 'fakellm: listening'; done
    for m in a b; do start_on $m 'agentd.byte &\n' 'agentd: service agent'; done
    start_on b 'boardd.byte &\n' 'boardd: service board'
    tk b '/home/user/nettools.byte ipc import a agent\n'; upto b 30 '^a/agent$'
    # (A's link to B is its own: to B's sshd)
    start_on b '/home/user/nettools.byte sshd &\n' 'sshd: listening'
    tk a '/home/user/nettools.byte ipc import b board\n'; upto a 30 '^b/board$'
    # the first call on a new link (A's to B, opened by this call) passes,
    # though A's key proof comes after it: B's board is for A only
    # (mynos-yk1a). Lines "ipcproof: ..."
    tk a 'board.byte -s b/board; echo board-once\n'; upto a 60 '^board-once'
    # B refuses A all the same: the same, the rest skipped
    if seen a 'does not trust this machine yet'; then
        echo "ipcpair: FAIL b refuses a's link (does not trust this machine yet): the rest skipped" >> "$part"
    else
    # a recording measured is no longer needed: together they filled B's
    # disk (the last one "cut short", 2026-12-25). KEEP=1: all kept
    measured() { [ -n "${KEEP:-}" ] || tk b "rm /home/user/$1.trace\\n"; }
    bench() {   # FILE WAY [TASK]: B gives the task, recorded with A, measured
        tk b "trace -m a -o /home/user/$1.trace agentbench.byte -m here,a $2 ${3:-[read_file] /etc/ipc/name}\\n"
        upto b 240 "^recording: /home/user/$1\\.trace"
        # (its end by a line of its own: an earlier bench's "balance:"
        # was enough for upto, and the next command was typed into this one)
        tk b "trace measure /home/user/$1.trace; echo measured-$1\\n"; upto b 60 "^measured-$1\$"
        measured "$1"
        sleep $((2 * slow))
    }
    bench d delegate; bench c contract; bench n model @/home/user/plan.txt
    for m in a b; do start_on $m 'cp /etc/board.env /etc/agent.env; echo rules-board\n' 'rules-board$'; done
    bench o board
    # A's agent falls while it runs a part from the board (once its log
    # has one more task than before)
    tasks_on_a() { tr -d '\r' < "$tmp/logipc-a" | grep -acE "$1"; }
    # PATTERN N: within 60 s, a's agentd has started more than N tasks. N is
    # counted before the command that gives them: counted after it, a quick
    # task was among them already, and A's agent was killed too late
    new_task() {
        n0=$2; i=0
        while [ $i -lt $((60 * slow)) ] && [ "$(tasks_on_a "$1")" -le "$n0" ]; do
            sleep 1; i=$((i + 1))
        done
    }
    n=$(tasks_on_a 'agentd: task [0-9]+, for board #')
    tk b "trace -m a -o /home/user/f.trace agentbench.byte board [read_file] /etc/ipc/name\\n"
    new_task 'agentd: task [0-9]+, for board #' "$n"; tk a 'kill agent\n'
    upto b 240 '^recording: /home/user/f\.trace'
    tk b 'trace measure /home/user/f.trace; echo measured-f\n'; upto b 60 '^measured-f$'; measured f; sleep $((2 * slow))
    # and while it runs a part delegated
    # (b's disk, 16 MB, is too small for all the recordings: two measured go)
    tk b 'rm /home/user/d.trace; rm /home/user/c.trace; echo room-made\n'; upto b 30 '^room-made$'
    for m in a b; do start_on $m 'cp /home/user/plain.env /etc/agent.env; echo rules-plain\n' 'rules-plain$'; done
    start_on a 'agentd.byte &\n' 'agentd: service agent'
    n=$(tasks_on_a 'agentd: task [0-9]+, for b ')
    tk b "trace -m a -o /home/user/g.trace agentbench.byte -m here,a delegate [read_file] /etc/ipc/name\\n"
    new_task 'agentd: task [0-9]+, for b ' "$n"; tk a 'kill agent\n'
    upto b 240 '^recording: /home/user/g\.trace'
    tk b 'trace measure /home/user/g.trace; echo measured-g\n'; upto b 60 '^measured-g$'; sleep $((2 * slow))
    # phase 3: who calls, as A's services see B (whoami, approvalsd), and
    # an export for another machine refused
    tk a '/home/user/whotest.byte serve &\n'; sleep 2
    tk b '/home/user/nettools.byte ipc import a whoami approvals clipboard\n'; upto b 30 '^a/clipboard$'
    tk b '/home/user/whotest.byte ask a\n'; upto b 120 'whotest: done'
    # phase 2: B's window on A's screen
    tk a 'sh /home/user/wincheck.sh &\n'; sleep 2; tk a 'gui\n'
    tk b '/home/user/nettools.byte ipc import a display\n'; upto b 30 '^a/display$'
    tk b 'export MYNOS_DISPLAY=a/display\n'; sleep 1
    tk b '/home/user/wintest.byte peek\n'; upto b 60 'wintest: (ok|FAIL) peek'
    # (A's session up first: on aarch64, emulated, with secretsd and svcfs
    # among the services at boot, 20 s were too few: "no graphical
    # session", mynos-ewyy.7)
    sleep $((25 * slow))
    tk b '/home/user/wintest.byte draw\n'; upto b 300 'wintest: (ok|FAIL) (drew|key)|FAIL window'
    upto a 150 'wintest: (ok|FAIL) gone'
    # (when B's window did not come: A's last lines but the viewer's, to
    # see why)
    seen b 'wintest: ok window' ||
        tr -d '\r' < "$tmp/logipc-a" | grep -av "$(printf '\033')\\[K\|a viewer of the screen" | tail -40 | sed 's/^/ipcwin-a: /' >> "$part"
    # an import taken back (mynos-txii): a/whoami unregistered here, the
    # name free for an import again. Lines "ipcunimport: ..."
    tk b '/home/user/nettools.byte ipc unimport a whoami; /home/user/nettools.byte ipc imports; echo unimp-listed\n'
    upto b 60 '^unimp-listed'
    tk b '/home/user/nettools.byte ipc import a whoami; echo reimp-done\n'; upto b 60 '^reimp-done'
    fi   # B refused A's link
    fi   # not paired
    for m in a b; do
        printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-ipc-$m" >/dev/null || true
    done
    for p in $qpids; do wait "$p" || true; done
    tr -d '\r' < "$tmp/logipc-b" | grep -ao 'ipctest: .*' | sed 's/^ipctest:/ipcpair:/' >> "$part"
    tr -d '\r' < "$tmp/logipc-b" | grep -ao 'whotest: .*' | sed 's/^whotest:/ipcwho:/' >> "$part"
    tr -d '\r' < "$tmp/logipc-b" | python3 -c '
import sys
s = sys.stdin.read()
if "a/whoami: not imported any more" not in s or "unimp-listed" not in s:
    print("ipcunimport: FAIL ipc unimport a whoami"); sys.exit()
listed = s[s.index("a/whoami: not imported any more"):s.index("\nunimp-listed")]
print("ipcunimport: " + ("FAIL a/whoami still imported" if "\na/whoami" in listed else "ok a/whoami taken back"))
after = s[s.index("\nunimp-listed"):]
print("ipcunimport: " + ("ok imported again" if "\na/whoami\n" in after else "FAIL not imported again"))
' >> "$part"
    if [ -n "${KEEP:-}" ]; then
        tools/in-container.sh dev sh -c "mcopy -n -i $w/b.img ::/home/user/m.trace ::/home/user/m.json ::/home/user/o.trace ::/home/user/f.trace ::/home/user/g.trace ::/home/user/n.trace $w/" ;
            cp "$w"/*.trace "$w/m.json" "$tmp/" 2>/dev/null || true
    fi
    tr -d '\r' < "$tmp/logipc-b" | grep -ao 'tracetest: .*' | sed 's/^tracetest:/ipctrace:/' >> "$part"
    tr -d '\r' < "$tmp/logipc-b" | grep -aoE '^(recording: /home/user/m\.trace|/home/user/m\.json: |== [ab0-9]).*' |
        sed 's/^/ipctrace: /' >> "$part"
    tr -d '\r' < "$tmp/logipc-b" |
        grep -aoE '^(agentbench: |== measures|tasks: |between the machines: |balance: |[ab]: [0-9]+ task|task [0-9]+ on |recording: /home/user/[dcnofg]\.trace|trace: ).*' |
        sed 's/^/ipcagents: /' >> "$part"
    tr -d '\r' < "$tmp/logipc-a" | grep -aoE '^(board: .*|the board is empty)' | head -1 |
        sed 's/^/ipcproof: /' >> "$part"
    tr -d '\r' < "$tmp/logipc-a" | grep -aoE 'agentd: task [0-9]+: context .*' | head -1 |
        sed 's/^/ipcagents: /' >> "$part"
    cat "$tmp/logipc-b" "$tmp/logipc-a" | tr -d '\r' | grep -ao 'wintest: .*' |
        sed 's/^wintest:/ipcwin:/' >> "$part"
    { grep -aq 'ipcpair: done' "$part" && grep -aq 'ipcwin: ok gone' "$part"; } ||
        for m in a b; do
            tr -d '\r' < "$tmp/logipc-$m" | grep -av "$(printf '\033')\\[K" | tail -20 |
                sed "s/^/ipcpair-log-$m: /" >> "$part"
        done
    rm -rf "$w"
fi
}

sec_vnc() {
# vncd (mynos-c9g3.3), a boot of its own (lane c): the graphical session,
# vncd -a 10.0.2.2 (QEMU's host, through a forwarding), and
# tests/vnc/rfbtest.py, an RFB client on the host: the handshake, the
# screen, a Terminal opened with the pointer, keys typed into tests/keys'
# window (its lines in the log), the clipboard both ways (tests/vnc/
# cliptest), a 16-bit pixel format
if [ -f system/ramdisk.dsk ] && [ -f vncd/vncd.byte ] && [ -f tests/keys/keys.byte ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logvnc"
    ndisk=tests/fat/run-vnc.img
    cp $disk16 "$ndisk"
    tools/in-container.sh dev sh -c "mcopy -i $ndisk tests/keys/keys.byte ::/home/user/keys.byte && mcopy -i $ndisk tests/vnc/cliptest.byte ::/home/user/cliptest.byte && mcopy -i $ndisk tests/viewer/press.byte ::/home/user/press.byte && mmd -i $ndisk ::/home/user/as && mcopy -i $ndisk tests/viewer/press.byte ::/home/user/as/vncd.byte"
    NET=1 HTTP=47595 DISK=$ndisk MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logvnc" \
           -monitor "unix:$tmp/mon-vnc,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'mynos:/' "$tmp/logvnc" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$tmp/mon-vnc" 'vncd -a 10.0.2.2 &\n'; sleep $((3 * slow))
    # a program that would type and click as the person: refused (mynos-ljp7)
    tools/type-keys.py "$tmp/mon-vnc" '/home/user/press.byte\n'
    i=0
    while [ $i -lt $((40 * slow)) ] && ! grep -aq 'press: done' "$tmp/logvnc"; do
        sleep 1; i=$((i + 1))
    done
    grep -a 'press: ' "$tmp/logvnc" >> "$part" || true
    tools/type-keys.py "$tmp/mon-vnc" 'gui\n'; sleep $((10 * slow))
    printf 'hostfwd_add n0 tcp:127.0.0.1:47593-:5900\n' | socat - "UNIX-CONNECT:$tmp/mon-vnc" >/dev/null
    sleep 1
    # first through httpd's WebSocket (the browser's page, mynos-c9g3.4),
    # then straight to vncd: the whole test
    timeout $((120 * slow)) python3 tests/vnc/rfbtest.py 47595 "$tmp/logvnc" "$slow" ws 2>&1 |
        sed 's/^rfbtest:/rfbtest-ws:/' >> "$part" || true
    sleep $((2 * slow))
    timeout $((240 * slow)) python3 tests/vnc/rfbtest.py 47593 "$tmp/logvnc" "$slow" >> "$part" 2>&1 || true
    printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-vnc" >/dev/null || true
    wait $qemu || true
    rm -f "$ndisk"
fi
}

sec_gui2() {
# the graphical session's second part, a boot of its own (lane i): OCaml's
# Graphics, key releases, a resizable window, the Packages window, Text,
# MyNOS Studio. Its windows are made in the same order as when this part
# followed the first in one session (the welcome window, the Clock, then
# a terminal: displayd places a window by its number, modulo 8), so they
# are where the clicks expect them
pkgwin_ok= pkgsearch_ok= ws_keys_ok=
if [ -f system/ramdisk.dsk ] && [ -f gui/gui.byte ] && [ -f tests/fat/fat16.img ]; then
    : > "$tmp/logg2"
    gdisk=tests/fat/run-gui2.img
    cp $disk16 "$gdisk"
    # the packages' repository: the host's copy (tools/pkg-build.sh)
    printf 'http://10.0.2.2:47106/\n' > tests/fat/run-gui2.url
    tools/in-container.sh dev sh -c "mcopy -i $gdisk graphics/gtest.byte ::/home/user/gtest.byte && mcopy -i $gdisk tests/keys/keys.byte ::/home/user/keys.byte && mcopy -i $gdisk tests/vlayer/vlayer ::/home/user/vlayer && { mmd -i $gdisk ::/local/pkg 2>/dev/null || true; } && mcopy -i $gdisk tests/fat/run-gui2.url ::/local/pkg/url"
    rm -f tests/fat/run-gui2.url
    tools/net-peer.py files 47106 tmp/packages & filesg_pid=$!
    # (POINTER: on AArch64 a relative mouse, as the PC's PS/2 one: the
    # monitor's mouse_move moves it)
    NET=1 DISK=$gdisk MEM=512 POINTER=mouse tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -machine vmport=off -display none -serial null -serial "file:$tmp/logg2" \
           -monitor "unix:$tmp/mon-g2,server,nowait" &
    qemu=$!
    i=0
    while [ $i -lt 30 ] && ! grep -aq 'mynos:/' "$tmp/logg2" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    mon() { printf '%s\n' "$1" | socat - "UNIX-CONNECT:$tmp/mon-g2" >/dev/null; sleep 0.12; }
    gx=512 gy=384                        # the pointer starts in the middle
    to() {
        dx=$(($1 - gx)) dy=$(($2 - gy)); gx=$1 gy=$2
        while [ $dx -ne 0 ] || [ $dy -ne 0 ]; do
            sx=$dx sy=$dy
            [ $sx -gt 40 ] && sx=40; [ $sx -lt -40 ] && sx=-40
            [ $sy -gt 40 ] && sy=40; [ $sy -lt -40 ] && sy=-40
            mon "mouse_move $sx $sy"; dx=$((dx - sx)) dy=$((dy - sy))
        done
    }
    click() { to "$1" "$2"; mon "mouse_button 1"; mon "mouse_button 0"; }
    tools/type-keys.py "$tmp/mon-g2" 'gui check\n'; sleep 3
    tools/type-keys.py "$tmp/mon-g2" 'gui\n'; sleep 8
    # workspaces by the keys (mynos-3ko8): Ctrl+Alt+Right, the second
    # (empty); Left, the first again; Shift+Ctrl+Alt+Right, the welcome
    # window taken to the second; Shift+Ctrl+Alt+Left, back with it. The
    # bar says it: the current number lit, the welcome window's tab there
    mon "screendump $tmp/ws0.ppm"
    mon "sendkey ctrl-alt-right"; sleep $slow; mon "screendump $tmp/ws1.ppm"
    mon "sendkey ctrl-alt-left"; sleep $slow; mon "screendump $tmp/ws2.ppm"
    mon "sendkey shift-ctrl-alt-right"; sleep $slow; mon "screendump $tmp/ws3.ppm"
    mon "sendkey shift-ctrl-alt-left"; sleep $slow; mon "screendump $tmp/ws4.ppm"
    python3 - "$tmp"/ws0.ppm "$tmp"/ws1.ppm "$tmp"/ws2.ppm "$tmp"/ws3.ppm "$tmp"/ws4.ppm <<'PY' && ws_keys_ok=yes
import sys
def load(path):
    d = open(path, "rb").read()
    parts, i = [], 0
    while len(parts) < 4:
        while d[i:i + 1].isspace(): i += 1
        j = i
        while not d[j:j + 1].isspace(): j += 1
        parts.append(d[i:j]); i = j
    w = int(parts[1])
    return d[i + 1:], w
def px(im, x, y):
    d, w = im; o = (y * w + x) * 3
    return d[o] << 16 | d[o + 1] << 8 | d[o + 2]
lit = 0x2D6CA2
desk = lambda im, k: px(im, 96 + 18 * k + 1, 5) == lit
tab = lambda im: px(im, 96 + 4 * 18 + 8 + 2, 5) == lit
s = [load(p) for p in sys.argv[1:]]
assert desk(s[0], 0) and tab(s[0]), "the first workspace, the welcome window's tab"
assert desk(s[1], 1) and not tab(s[1]), "Ctrl+Alt+Right: the second, empty"
assert desk(s[2], 0) and tab(s[2]), "Ctrl+Alt+Left: the first again"
assert desk(s[3], 1) and tab(s[3]), "Shift+Ctrl+Alt+Right: the window taken along"
assert desk(s[4], 0) and tab(s[4]), "Shift+Ctrl+Alt+Left: back with it"
PY
    click 233 428; sleep 4               # the welcome window's Clock button
    # OCaml's Graphics (graphics/), from a new terminal window: its test
    # draws, reads the pixels back, writes the result to the log and
    # closes its window
    click 20 10; sleep 1; click 40 39; sleep 10
    tools/type-keys.py "$tmp/mon-g2" '/home/user/gtest.byte\n'; sleep 12
    # a video layer (mynos-lm9z.11): QEMU has no display controller for
    # them, displayd says so, the program would draw its video itself
    tools/type-keys.py "$tmp/mon-g2" '/home/user/vlayer 1\n'; sleep 4
    # key releases (mynos-ap3): a window (tests/keys) gets Right and X held
    # at once, then their releases, then q, which ends it
    tools/type-keys.py "$tmp/mon-g2" '/home/user/keys.byte\n'; sleep 6
    # resizable windows (mynos-1e9): the same window (at 200,300, 240 x 60)
    # by its grip to 340 x 110, then maximized by a double click on its title
    to 437 357; mon "mouse_button 1"; to 537 407; mon "mouse_button 0"; sleep 2
    to 300 289; mon "mouse_button 1"; mon "mouse_button 0"; mon "mouse_button 1"; mon "mouse_button 0"; sleep 2
    mon "sendkey right-x 400"; sleep 1
    mon "sendkey q"; sleep 2
    # the Packages window (pkg/packages_window.ml), the menu's eleventh
    # item: with no index on the disk it reads one, through pkg, from the
    # repository /usr/local/pkg/url names (the host's copy)
    click 20 10; sleep 1; click 40 259; sleep 15
    mon "screendump $tmp/gui22.ppm"
    # its search field (mynos-c332): typed into without a click, Enter
    # chooses the first package found (windtree), its Install button
    # installs it (pkg list -i says so at the end)
    tools/type-keys.py "$tmp/mon-g2" 'windtree\n'; sleep 2
    mon "screendump $tmp/gui22s.ppm"
    # (Install: under "Runs on MyNOS 2.1 or later", which every package
    # of generation 2.1 has, min_mynos)
    click 515 504; sleep 12
    [ -n "${SHOTS:-}" ] && { cp "$tmp"/gui22.ppm "$tmp"/gui22s.ppm "$SHOTS"/; mon "screendump $SHOTS/gui22i.ppm"; }
    # Text, the session's text editor (the menu's thirteenth item, mynos-y87):
    # a line typed, Ctrl-S, the name it offers (/home/user/untitled.txt) taken;
    # the file is read back from text mode
    click 20 10; sleep 1; click 40 303; sleep 6
    tools/type-keys.py "$tmp/mon-g2" 'typed-in-text'; sleep 1
    mon "sendkey ctrl-s"; sleep 1
    tools/type-keys.py "$tmp/mon-g2" '\n'; sleep 3
    # MyNOS Studio (the package studio, mynos-y87): installed from a
    # Terminal, started; Run builds its first program (/home/user/studio/hello.ml)
    # with the ocamlc inside MyNOS and runs it (hello.byte, seen from text mode)
    click 20 10; sleep 1; click 40 39; sleep 8
    tools/type-keys.py "$tmp/mon-g2" 'pkg install studio; studio &\n'; sleep 25
    [ -n "${SHOTS:-}" ] && mon "screendump $SHOTS/studio1.ppm"   # SHOTS=DIR keeps them
    click 265 91; sleep 20
    [ -n "${SHOTS:-}" ] && mon "screendump $SHOTS/studio2.ppm"
    click 20 10; sleep 1; click 30 457; sleep 4    # the MyNOS menu, Exit
    tools/type-keys.py "$tmp/mon-g2" 'X=ok; echo text2-$X; cat /home/user/untitled.txt; ls /home/user/studio\n'; sleep 3
    # (one line: keys typed while the index is printed may be lost)
    tools/type-keys.py "$tmp/mon-g2" 'pkg list -i; cat /usr/local/pkg/index.json\n'; sleep 4
    tools/type-keys.py "$tmp/mon-g2" 'shutdown\n'
    i=0
    while [ $i -lt 20 ] && kill -0 $qemu 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
    kill -0 $qemu 2>/dev/null && { printf 'quit\n' | socat - "UNIX-CONNECT:$tmp/mon-g2" >/dev/null || true; }
    wait $qemu || true
    kill $filesg_pid 2>/dev/null; wait $filesg_pid 2>/dev/null || true
    grep -aq '"name": "windtree"' "$tmp/logg2" && pkgwin_ok=yes
    tr -d '\r' < "$tmp/logg2" | grep -aqE '^windtree +1\.0 ' && pkgsearch_ok=yes
    cat "$tmp/logg2" >> "$part"
    rm -f "$gdisk"
fi
}

sec_net() {
# the network: netd (lwIP and the NE2000 driver) with QEMU's user network;
# on the host, a TCP server (47001), a UDP one (47053), a client of MyNOS's port 80
# (forwarded from 47080), HTTPS servers (47443-47445, tests/net/tls) and a
# fake language model provider (47090, for llmd)
net_fetched=
if [ -f tests/net/ramdisk.dsk ]; then
    tools/net-peer.py echo 47001 & echo_pid=$!
    tools/net-peer.py udpecho 47053 & udp_pid=$!
    tools/net-peer.py fetch 47080 "$tmp/fetched" & fetch_pid=$!
    tls=tests/net/tls
    tools/net-peer.py https 47443 $tls/good.pem $tls/good.key & https_pid=$!
    tools/net-peer.py https 47444 $tls/untrusted.pem $tls/untrusted.key & https2_pid=$!
    tools/net-peer.py https 47445 $tls/wrongname.pem $tls/wrongname.key & https3_pid=$!
    tools/net-peer.py llm 47090 & llm_pid=$!
    tools/net-peer.py telegram 47096 & tg_pid=$!
    # 48 MB, not run-qemu.sh's 32: llmd's pictures and the agent's (next's
    # HTTP/2 and Wi-Fi in the library too) took llmd out of 32 (mynos-hhmr)
    # 240 s at most (waited for only as long as it runs): its checks grew
    # with llmd's pictures, the agent's, approvals, Telegram and a fake
    # bridge, and x86-64's run passed 40 (mynos-3vfk.4)
    # (240: x86-64's took 155 s under KVM on 2026-12-07, why not known)
    # 64 MB at 64 bits: native programs, read whole by spawn before they
    # start, left agentd's fifth task 6 MB, too few to start a command
    # (mynos-hhmr.9)
    # 64 MB on the i386 too: the contract net's checks (mynos-hhmr.10) took
    # llmd out of 48 on next, whose library carries HTTP/2 and Wi-Fi
    # 96 since 2026-12-26: at the board's task 11.9 MB were free on next and
    # 11.5 with the users (mynos-t6ra: 0.4 MB, some 50 KB in each OCaml
    # service), and llmd was killed once in five runs; net_test says how much
    # is free
    net_mem=96
    MEM=$net_mem NET=1 HTTP=47080 timeout $((${WAIT_NET:-240} + 20)) tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        tests/net/ramdisk.dsk \
        -- -display none -serial null -serial "file:$logn" &
    qemu=$!
    i=0
    while [ $i -lt "${WAIT_NET:-240}" ] &&
          ! grep -aq 'net: all checks passed\|net: FAIL\|PANIC' "$logn" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    # (the host's fetch of MyNOS's page, if not yet: it came after the
    # guest's last check on a loaded machine, and QEMU was already gone)
    i=0
    while [ $i -lt 15 ] && [ ! -s "$tmp/fetched" ] && kill -0 $fetch_pid 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    kill $qemu $echo_pid $udp_pid $fetch_pid $https_pid $https2_pid $https3_pid $llm_pid $tg_pid 2>/dev/null || true
    wait $qemu 2>/dev/null || true
    cat "$logn" >> "$part"
    grep -q "hello from a server in MyNOS" "$tmp/fetched" 2>/dev/null && net_fetched=yes
fi
}

# the seventh boot: the system RAM disk, init starts the services and sh,
# driven through the keyboard, in four parts that boot at once (lanes e, f,
# g, h), each with its own disk, log, sockets and host ports:
#   seventh_boot PART LLM_PORT HTTP_PORT FILES_PORT BODY
seventh_boot() {
p7=$1 llm_port=$2 http_port=$3 files_port=$4 body=$5
log7=$tmp/log7$p7 mon7=$tmp/mon7$p7 com2=$tmp/com2-7$p7 com2in=$tmp/com2-7$p7.in
img=tests/fat/run-shell$p7.img wav=$tmp/sound7$p7.wav
history_saved= kilo_saved= edit_saved= edit_utf8= log_shown= sh_saved= trace_calls= trace_json= agent_marks= sound_ok=
disk_reads=
serial_same_sh=
if [ -f system/ramdisk.dsk ]; then
    # a disk, for /home/user and the shell's history: a copy of the FAT32 test
    # image (64 MB: the packages installed there, Ariadne's 5 MB among them,
    # did not fit the FAT16 one's 16)
    [ -f tests/fat/fat32.img ] && cp $disk32 $img
    # the agent's model: the fake provider (tests/net/llm-test.env); a file
    # of characters the screen's font lacks (doc/decisions/console.md)
    if [ -f $img ]; then
        printf '\303\210 cos\303\254: \342\202\2545\n' > tests/fat/run-utf8$p7.txt
        # the fake provider on this part's port
        sed "s/:47090/:$llm_port/" tests/net/llm-test.env > tests/fat/run-llm$p7.env
        # a WAV file for play (mynos-7jn): half a second of 440 Hz, 8-bit mono 11025 Hz
        python3 -c 'import sys, wave, math
w = wave.open(sys.argv[1], "wb"); w.setnchannels(1); w.setsampwidth(1); w.setframerate(11025)
w.writeframes(bytes(int(128 + 100 * math.sin(2 * math.pi * 440 * i / 11025)) for i in range(5512))); w.close()' \
            "tests/fat/run-a440$p7.wav"
        # and one at the card's rate, played as it is (media.md, choice 5):
        # 0.4 s of 880 Hz, 16-bit stereo 44100 Hz
        python3 -c 'import sys, wave, math, struct
w = wave.open(sys.argv[1], "wb"); w.setnchannels(2); w.setsampwidth(2); w.setframerate(44100)
w.writeframes(b"".join(struct.pack("<hh", v, v) for v in (int(12000 * math.sin(2 * math.pi * 880 * i / 44100)) for i in range(17640)))); w.close()' \
            "tests/fat/run-a880$p7.wav"
        # the approvals page's key (mynos-hhmr.7), checked from the host
        printf 'the-approvals-key-of-the-tests\n' > "tests/fat/run-approvals$p7.key"
        # the time (timed): from the host's server, a day ahead, in lane h;
        # in the others nobody is asked
        if [ "$p7" = d ]; then echo "10.0.2.2:47196   # net-peer.py ntp"; else echo off; fi > "tests/fat/run-ntp$p7"
        # what starts at boot (doc/decisions/service-management.md): iwmd
        # off, the last of init.rc's
        printf 'off iwmd\n' > "tests/fat/run-services$p7"
        tools/in-container.sh dev sh -c "mcopy -i $img tests/fat/run-llm$p7.env ::/etc/secrets/llm.env && mcopy -i $img tests/fat/run-utf8$p7.txt ::/home/user/utf8.txt && mcopy -i $img tests/greeter/greeter.byte ::/home/user/greeter.byte && mmd -i $img ::/home/user/dot && mcopy -i $img tests/hello/hello.byte ::/home/user/dot/hello3.13 && mcopy -i $img tests/stdio/stdio ::/home/user/stdio-test && mcopy -i $img tests/sound/ringtest ::/home/user/ringtest && mcopy -i $img tests/zmachine/czech.z5 ::/home/user/czech.z5 && mcopy -i $img tests/fat/run-a440$p7.wav ::/home/user/a440.wav && mcopy -i $img tests/fat/run-a880$p7.wav ::/home/user/a880.wav && mmd -i $img ::/home/user/media && mcopy -i $img tests/media/tone-* tests/media/video-* tests/media/mse-* tests/media/tags.* ::/home/user/media/ && mcopy -i $img services/media/obj/mediatool ::/home/user/mediatool && mcopy -i $img services/media/obj/watest ::/home/user/watest && mcopy -i $img services/media/obj/vtest ::/home/user/vtest && mcopy -i $img services/media/obj/vdectest ::/home/user/vdectest && mmd -i $img ::/var/www && mcopy -i $img tests/greeter/greeter.byte ::/var/www/greeter.byte && mcopy -i $img tests/fat/run-llm$p7.env ::/var/www/llm.env && mcopy -i $img tests/fat/run-approvals$p7.key ::/etc/secrets/approvals.key && mcopy -i $img tests/fat/run-ntp$p7 ::/etc/ntp && mcopy -i $img tests/fat/run-services$p7 ::/etc/services"
        rm -f tests/fat/run-services$p7 tests/fat/run-ntp$p7 tests/fat/run-utf8$p7.txt tests/fat/run-a440$p7.wav tests/fat/run-a880$p7.wav tests/fat/run-llm$p7.env tests/fat/run-approvals$p7.key
    fi
    tools/net-peer.py llm $llm_port & llm7_pid=$!
    # the packages' repository (tools/pkg-build.sh), served by the host
    tools/net-peer.py files $files_port tmp/packages & files7_pid=$!
    ntp7_pid=
    [ "$p7" = d ] && { tools/net-peer.py ntp 47196 86400 & ntp7_pid=$!; }
    # the sound card (a Sound Blaster 16, or virtio's), recorded into a WAV
    # file (mynos-7jn)
    NET=1 HTTP=$http_port DISK=$([ -f $img ] && echo $img) \
    SOUND="wav:$wav" MEM=512 tools/run-qemu.sh "$ocamlrun" \
        services/registry/registry services/fs/memrofs/memrofsd \
        system/ramdisk.dsk \
        -- -display none -serial null \
           -chardev "socket,id=com2,path=$com2,server=on,wait=on" \
           -serial chardev:com2 \
           -monitor "unix:$mon7,server,nowait" &
    qemu=$!
    # COM2: the log, and a terminal (tools/serial-peer.py)
    : > "$com2in"
    tools/serial-peer.py "$com2" "$log7" "$com2in" & peer7=$!
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'mynos:/' "$log7" 2>/dev/null; do
        sleep 1; i=$((i + 1))
    done
    # and the disk: a fast machine's prompt can come before it is mounted,
    # and the agent's settings are there (mynos-kd0d)
    while [ -f $img ] && [ $i -lt 60 ] && ! grep -aq "service fs/1 as $fs" "$log7"; do
        sleep 1; i=$((i + 1))
    done
    # the toplevel's prompts: each phrase waits for the next one (a new
    # line with "# "; at most 20 seconds), not a fixed time, so a slow start
    # does not let the keys run ahead of it
    prompts() { grep -ac -- '# ' "$log7"; }
    # the console (doc/decisions/console.md). The screen's characters, read
    # from VGA's memory through QEMU's monitor
    screen() {
        printf 'xp /2000hx 0xb8000\n' | socat - "UNIX-CONNECT:$mon7" | python3 -c '
import re, sys
cells = []
for line in sys.stdin:
    m = re.match(r"^[0-9a-f]+:((?: 0x[0-9a-f]{4})+)", line.strip())
    if m:
        cells += [int(x, 16) & 0xFF for x in m.group(1).split()]
sys.stdout.buffer.write(bytes(cells))' > "$1"
    }
    waitfor() {   # a text in the log, within $2 seconds
        i=0
        while [ $i -lt "$2" ] && ! grep -aqF -- "$1" "$log7"; do sleep 1; i=$((i + 1)); done
    }
    # a command of sh's, then a mark it echoes when the command is done,
    # waited for (at most $2 seconds): not a fixed time. The mark typed is
    # "mark-$M:", the one echoed "mark-<n>:", so the line's echo is not it
    marks=0
    shcmd() {
        marks=$((marks + 1))
        tools/type-keys.py "$mon7" "$1; M=$marks; echo mark-\$M:\\n"
        i=0
        while [ $i -lt "$(($2 * 4))" ] && ! grep -aqF -- "mark-$marks:" "$log7"; do
            sleep 0.25; i=$((i + 1))
        done
    }
    "$body"
    step "7$p7-end"
    printf 'quit\n' | socat - "UNIX-CONNECT:$mon7" >/dev/null || true
    wait $qemu || true
    kill $llm7_pid $files7_pid $ntp7_pid $peer7 2>/dev/null || true
    cat "$log7" >> "$part"
    # what the sound card played, if this is the part that plays (lane g):
    # each tone in its turn (tests/sound/recorded.py): play's WAV files, a
    # shared ring, soundd's tone, the media files through mediad, a video's
    # sound, a page's Web Audio (not on the i386, which has no Ariadne)
    if [ "$p7" = c ]; then
        python3 tests/sound/recorded.py "$wav" "${ARCH:-i386}" && sound_ok=yes
    fi
    if [ -f $img ]; then
        tools/in-container.sh dev mtype -i $img ::/home/user/.history \
            2>/dev/null | grep -qx '6 \* 7;;' && history_saved=yes
        [ "$(tools/in-container.sh dev mtype -i $img ::/home/user/k.txt 2>/dev/null)" = \
          "typed in kilo" ] && kilo_saved=yes
        [ "$(tools/in-container.sh dev mtype -i $img ::/home/user/e.txt 2>/dev/null)" = \
          "$(printf 'first second\nfirst second\n')" ] && edit_saved=yes
        [ "$(tools/in-container.sh dev mcopy -i $img ::/home/user/u.txt - 2>/dev/null)" = \
          "$(printf 'perch\303\251 \303\250 cos\303\254\n')" ] && edit_utf8=yes
        [ "$(tools/in-container.sh dev mtype -i $img ::/home/user/s.txt 2>/dev/null)" = \
          "$(printf 'from sh\nv4\n')" ] && sh_saved=yes
        tools/in-container.sh dev mtype -i $img ::/home/user/calls.txt \
            2>/dev/null > "$tmp/7$p7-calls.txt" || true
        grep -q "sh(.*-> $fsp(.*fs/1 Open (\"home/user/Makefile\", 256)" "$tmp/7$p7-calls.txt" &&
            grep -q "^ .*  $fsp(.*-> $disk_drv(.*block/1 Read" "$tmp/7$p7-calls.txt" && trace_calls=yes
        for r in r1 r2; do
            tools/in-container.sh dev mtype -i $img ::/home/user/$r.txt \
                2>/dev/null > "$tmp/7$p7-$r.txt" || true
        done
        [ -s "$tmp/7$p7-r1.txt" ] && disk_drv=$disk_drv python3 - "$tmp/7$p7-r1.txt" "$tmp/7$p7-r2.txt" <<'PY' && disk_reads="$(cat "$tmp/7$p7-r-counts")"
import os, re, sys
def counts(path):
    s = open(path, encoding="latin-1").read()
    reads = len(re.findall(r"-> " + os.environ["fsp"] + r"\(\d+\)\s+fs/1 Read", s))
    disk = len(re.findall(os.environ["fsp"] + r"\(\d+\) -> " + os.environ["disk_drv"] + r"\(\d+\)\s+block/1 Read", s))
    return reads, disk
(r1, d1), (r2, d2) = counts(sys.argv[1]), counts(sys.argv[2])
open(sys.argv[1].replace("r1.txt", "r-counts"), "w").write("%d %d %d %d" % (r1, d1, r2, d2))
assert r1 >= 7 and r2 >= 7, (r1, r2)            # the file was read, in 16 KB requests
assert 0 < d1 <= 2 * r1, (r1, d1)                # runs, not a request per cluster (49)
assert d2 <= 2, (r2, d2)                         # read again: from the cache
PY
        tools/in-container.sh dev mtype -i $img ::/home/user/agent-calls.txt \
            2>/dev/null > "$tmp/7$p7-agent-calls.txt" || true
        grep -q '# agent([0-9]*): model call 1' "$tmp/7$p7-agent-calls.txt" &&
            grep -q '# agent([0-9]*): run_ocaml: let () = print_endline 42' "$tmp/7$p7-agent-calls.txt" &&
            grep -q 'agent(.*-> llmd(.*llm/1 Billed_chat' "$tmp/7$p7-agent-calls.txt" && agent_marks=yes
        tools/in-container.sh dev mtype -i $img ::/home/user/t.json \
            2>/dev/null > "$tmp/7$p7-t.json" || true
        python3 -c 'import json, sys
d = json.load(open(sys.argv[1]))["traceEvents"]
assert any(e["ph"] == "X" and e["name"].startswith("block/1 Read") for e in d)
assert any(e["ph"] == "f" for e in d)' "$tmp/7$p7-t.json" 2>/dev/null && trace_json=yes
        rm -f $img
    fi
fi
}

# the parts: the toplevel, the editors and sh; the agent, services, httpd
# and stdio; the packages; Ctrl-C, fatfs coming back, the disk's reads and
# the serial terminal
s7_shell() {
    step 7.1-toplevel-editors
    tools/type-keys.py "$mon7" 'ec{tab}completed by tab\n'; sleep 2
    # a program of PATH with a dot in its name completes too (pkgsrc's
    # python3.13)
    tools/type-keys.py "$mon7" 'PATH=/home/user/dot:/usr/local/bin:/bin:/sbin\n'; sleep 1
    tools/type-keys.py "$mon7" 'hello3{tab}\n'; sleep 3
    tools/type-keys.py "$mon7" 'PATH=/usr/local/bin:/bin:/sbin\n'; sleep 1
    tools/type-keys.py "$mon7" 'ocaml\n'
    i=0
    while [ $i -lt 60 ] && ! grep -aq 'Enter #help;; for help.' "$log7"; do
        sleep 0.5; i=$((i + 1))
    done
    for phrase in '1 + 2;;\n' 'List.map (fun x -> x * x) [1; 2; 3];;\n' \
                  'cat "/share/AUTOEXEC.BAT";;\n' 'ls ~dir:"/lib/ocaml" ();;\n' \
                  'run "child.byte" ["4"];;\n' '1 + "one";;\n' \
                  '6 * 7;;\n' '{up}\n' '1 + 1;;\n' 'x{up}{up}{down}\n' \
                  'write "/tmp/t.ml" "let t = 6 * 9;;";;\n' \
                  '#use "/tmp/t.ml";;\n' 'ls ~dir:"/tmp" ();;\n' \
                  'write "/tmp/big" (String.make 40000 (Char.chr 97));;\n' \
                  'String.length (In_channel.with_open_bin "/tmp/big" In_channel.input_all);;\n' \
                  'write "/share/AUTOEXEC.BAT" "";;\n' \
                  'write "/home/user/aaa.ml" "let () = print_endline (String.make 3 (Char.chr 65))";;\n' \
                  'compile "/home/user/aaa.ml";;\n' 'run "/home/user/aaa.byte" [];;\n' \
                  'Sys.mkdir "/home/user/src" 0o755; cd "/home/user/src";;\n' \
                  'write "w.ml" "let () = print_endline (Sys.getcwd ())";;\n' \
                  'ignore (compile "w.ml"); run "w.byte" [];;\n' \
                  'write "sz.ml" "let () = print_endline (Str.global_replace (Str.regexp (String.make 1 (Char.chr 97))) (String.make 1 (Char.chr 122)) (String.make 5 (Char.chr 97)))";;\n' \
                  'ignore (compile "sz.ml"); run "sz.byte" [];;\n'; do
        n=$(prompts)
        tools/type-keys.py "$mon7" "$phrase"
        i=0
        while [ $i -lt 80 ] && [ "$(prompts)" -le "$n" ]; do sleep 0.25; i=$((i + 1)); done
    done
    for phrase in 'run "kilo" ["/home/user/k.txt"];;\n' 'typed in kilo' '{ctrl-s}' '{ctrl-q}' \
                  'edit "/home/user/e.txt";;\n' '' 'second\n{up}first {ctrl-k}{ctrl-u}{ctrl-u}' '{ctrl-s}' '{ctrl-q}' \
                  'sh ();;\n' 'cd /home/user; echo from sh > s.txt; X=4; echo "v$X" >> s.txt; cat s.txt | cat\n' \
                  'trace -o /home/user/t.trc cat Makefile > /tmp/tout.txt\n' '' \
                  'trace calls /home/user/t.trc > calls.txt; trace json /home/user/t.trc t.json\n' '' \
                  'exit\n' \
                  '#quit;;\n' 'exit\n'; do
        tools/type-keys.py "$mon7" "$phrase"
        sleep 2
    done
    # init starts a new sh (the third banner: the first sh, the one started
    # from the toplevel, this one)
    i=0
    while [ $i -lt 30 ] && [ "$(grep -ac 'MyNOS sh. help' "$log7")" -lt 3 ]; do
        sleep 1; i=$((i + 1))
    done
    tools/type-keys.py "$mon7" 'echo restarted\n'
    sleep 2
    step 7.2-console-keys
    # a line begun while a program runs, ended at the next prompt: the
    # shell has it whole (mynos-8nx6)
    tools/type-keys.py "$mon7" 'sleep 4\n'; sleep 1
    tools/type-keys.py "$mon7" 'echo typed ahead'; sleep 5
    tools/type-keys.py "$mon7" '\n'; sleep 1
    # the Italian layout (and AltGr), typed characters as UTF-8
    tools/type-keys.py "$mon7" 'keymap it\n'; sleep 1
    tools/type-keys.py "$mon7" 'echo caff{bracket_left} perch{shift-bracket_left} a{alt_r-semicolon}b{ctrl-alt-semicolon}\n'
    sleep 2
    tools/type-keys.py "$mon7" 'keymap us\n'; sleep 1
    shcmd 'cat /home/user/utf8.txt' 10
    screen "$tmp/screen1"
    # the scrollback: Shift+PgUp shows older lines, marked top right
    printf 'sendkey shift-pgup\n' | socat - "UNIX-CONNECT:$mon7" >/dev/null; sleep 1
    screen "$tmp/screen2"
    printf 'sendkey shift-pgdn\n' | socat - "UNIX-CONNECT:$mon7" >/dev/null; sleep 1
}
s7_agent() {
    step 7.3-agent-services
    # the agent writes OCaml: run once it type-checks, refused when not
    # (the fake model calls the tool named in brackets)
    n_agent=$(grep -ac 'tokens in, ' "$log7")
    tools/type-keys.py "$mon7" "agent -y '[run_ocaml] let () = print_endline (string_of_int (6 * 7) ^ {shift-apostrophe}-from-ocaml{shift-apostrophe})'\n"
    waitfor "42-from-ocaml" 90
    # (the agent done, its last line: the next command typed sooner lost
    # its first key to it, still reading the console)
    i=0
    while [ $i -lt 60 ] && [ "$(grep -ac 'tokens in, ' "$log7")" -le "$n_agent" ]; do
        sleep 1; i=$((i + 1))
    done
    sleep 1
    tools/type-keys.py "$mon7" "agent -y '[run_ocaml] let () = print_endline 42'\n"
    waitfor "It does not compile" 90
    sleep 2
    # its recording: the steps it marked, among the calls
    shcmd 'trace calls /tmp/agent.trc > /home/user/agent-calls.txt' 20
    # a program built into a file (build_ocaml: the fake model takes a JSON
    # object as the tool's input), then run from sh
    tools/type-keys.py "$mon7" "agent -y '[build_ocaml] {\"output\": \"/tmp/b.byte\", \"code\": \"let () = print_int (6 * 7 * 1000 + 1); print_newline ()\"}'\n"
    waitfor "Built /tmp/b.byte" 90; sleep 2
    shcmd '/tmp/b.byte' 15
    # a service started by the agent, left running (sh's &): ps shows it
    # with its name, and a client gets its answer
    tools/type-keys.py "$mon7" "agent -y '[run_command] /home/user/greeter.byte &'\n"
    sleep 20
    shcmd 'ps' 10
    shcmd '/home/user/greeter.byte agent' 15
    # kill: the agent's service, by its name; one of ours, by $!; not init
    tools/type-keys.py "$mon7" 'kill greeter\n'; sleep 2
    shcmd '/home/user/greeter.byte again' 15
    tools/type-keys.py "$mon7" '/home/user/greeter.byte & kill $!\n'; sleep 3
    shcmd 'kill 1' 10
    # a window outside the graphical session: said, and ended; Ctrl-C ends
    # the program sh waits for
    shcmd '/bin/clock.byte' 20
    tools/type-keys.py "$mon7" '/home/user/greeter.byte\n'; sleep 4
    printf 'sendkey ctrl-c\n' | socat - "UNIX-CONNECT:$mon7" >/dev/null; sleep 2
    shcmd 'echo st-$?' 10
    # services come back: fatfs killed, restarted by init, found again by
    # sh (libmynos); a client of greeter (OCaml, Ipc) that finds it again
    # after it was killed and started anew
    # a program with a thread, compiled inside MyNOS (unix.cma, threads.cma
    # on the RAM disk; -noautolink: the runtime has their primitives)
    # ... which also asks consoled (C) to describe console/1, as console.ml does
    shcmd "echo 'let () = let t = Thread.create (fun () -> print_endline (\"from-a-\" ^ \"thread\")) () in Thread.join t' > /home/user/th.ml" 10
    tools/type-keys.py "$mon7" "echo 'let () = let d = Ipc.describe \"console\" in if d.Ipc.summary = Console.Protocol.summary && d.requests = Console.Protocol.requests then print_endline (\"console-\" ^ \"described\")' >> /home/user/th.ml\n"; sleep 2
    shcmd 'ocamlc -use-prims /lib/ocaml/primitives mynos.cma unix.cma threads.cma -noautolink -o /home/user/th.byte /home/user/th.ml && /home/user/th.byte' 90
    step 7.4-httpd-log-stdio
    # httpd serves /var/www (made before this boot: kept as it is), not
    # the rest of /home/user, and not its .env files (mynos-n16), neither by
    # name nor in the listing
    httpd_private=
    if curl -s -m 5 http://127.0.0.1:$http_port/ | grep -q 'greeter.byte' &&
       ! curl -s -m 5 http://127.0.0.1:$http_port/ | grep -qi 'llm.env' &&
       [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:$http_port/llm.env)" = 404 ] &&
       [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:$http_port/LLM.ENV)" = 404 ] &&
       [ "$(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:$http_port/utf8.txt)" = 404 ]; then
        httpd_private=yes
    fi
    # httpd receives files from the host (QEMU's 10.0.2.2): PUT, into a
    # new directory too, and a form of two; not llm.env, not with another
    # site's Origin; MyNOS reads what came (cat, below)
    httpd_upload=
    u=http://127.0.0.1:$http_port
    printf 'put-by-the-host\n' > "$tmp/up1.txt"; head -c 200000 /dev/urandom > "$tmp/up2.bin"
    if curl -s -m 20 -f -T "$tmp/up1.txt" $u/up/a/up1.txt >/dev/null &&
       [ "$(curl -s -m 20 -o /dev/null -w '%{http_code}' -F file=@"$tmp/up1.txt" -F file=@"$tmp/up2.bin" \
             -H "Origin: $u" $u/up/)" = 303 ] &&
       curl -s -m 20 $u/up/up2.bin | cmp -s - "$tmp/up2.bin" &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -T "$tmp/up1.txt" $u/llm.env)" = 404 ] &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -T "$tmp/up1.txt" -H 'Origin: http://example.com' $u/x.txt)" = 403 ] &&
       curl -s -m 10 $u/up/ | grep -q 'multipart/form-data'; then
        httpd_upload=yes
    fi
    shcmd 'cat /var/www/up/a/up1.txt /var/www/up/up1.txt' 10
    # the agents' questions in a browser (mynos-hhmr.7): the key asked
    # first, a wrong one refused, the right one kept in a cookie; then the
    # list (approvalsd, started by init, has none), an answer to a question
    # that is not there refused, and a form from another site refused
    httpd_approvals=
    jar=$tmp/approvals-cookies$p7
    if curl -s -m 10 $u/approvals | grep -q 'name="key"' &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -H "Origin: $u" -d key=wrong $u/approvals)" = 403 ] &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -c "$jar" -H "Origin: $u" \
             -d key=the-approvals-key-of-the-tests $u/approvals)" = 303 ] &&
       curl -s -m 10 -b "$jar" $u/approvals | grep -q 'Nothing waits for an answer' &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -b "$jar" -H "Origin: $u" \
             -d 'id=99&answer=yes&note=fine' $u/approvals)" = 409 ] &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -b "$jar" -H 'Origin: http://example.com' \
             -d 'id=99&answer=yes' $u/approvals)" = 403 ] &&
       [ "$(curl -s -m 10 -o /dev/null -w '%{http_code}' -H "Origin: $u" \
             -d 'id=99&answer=yes' $u/approvals)" = 403 ]; then
        httpd_approvals=yes
    fi
    # the kernel's log, read inside MyNOS (mynos-lfv): its boot messages
    # come back on the console, so the log port sees them twice
    shcmd 'log' 20
    # the version: the boot's banner, and sh's version (uname, mynos-nec)
    shcmd 'version' 10
    [ "$(grep -ac 'Calibrating delay loop' "$log7")" -ge 2 ] && log_shown=yes
    # C's stdio (mynos-d6k): files through fopen, a typed line, a piped one
    tools/type-keys.py "$mon7" '/home/user/stdio-test\n'; sleep 4
    tools/type-keys.py "$mon7" 'typed-line\n'; sleep 3
    shcmd 'echo piped-line | /home/user/stdio-test' 20
    shcmd 'echo into-a-file | /home/user/stdio-test > /tmp/so.txt; cat /tmp/so.txt' 20
    # MyNOS reaches its own address (lwIP's loopback), and httpd refuses
    # the .env files from inside too
    shcmd 'fetch -i http://10.0.2.15/llm.env' 20
    # the wifi command (mynos-xfq8): no Wi-Fi here, said so; the status
    # after it is 1 (no Wi-Fi), and its usage is given (2)
    shcmd 'wifi scan; echo wifi-$?; wifi frob; echo wifi-$?' 10
}
s7_packages() {
    step 7.5-packages
    # packages (mynos-vcd), from the host's copy of their repository: 2048
    # installed as its bytecode, windtree compiled from its sources (-s);
    # both found on PATH (windtree has no session to open its window in),
    # 2048 removed
    # (the list's end waited for, not one of its lines: typed while it was
    # still printing, pkg install lost its first letter)
    # the index read from /stale/ (net-peer.py: 2048's archive under a name
    # the repository no longer has, as a Pi's after a republish): pkg
    # install reads the index again on the 404 and installs from it
    shcmd "MYNOS_PKG_URL=http://10.0.2.2:$files_port/stale; pkg update" 30
    shcmd "MYNOS_PKG_URL=http://10.0.2.2:$files_port; pkg list" 30
    tools/type-keys.py "$mon7" 'pkg install 2048\n'
    waitfor "pkg: 2048 1.0 installed" 60
    tools/type-keys.py "$mon7" 'pkg install -s windtree\n'
    waitfor "pkg: windtree 1.0 installed" 180
    shcmd 'which windtree; windtree; echo windtree-$?; pkg list -i' 30
    shcmd 'pkg remove 2048; ls /usr/local/bin' 20
    # a native package (doc/decisions/binary-packages.md): from its
    # generation's index (index-1.0.json),
    # its archive for this processor fetched through two redirects (as
    # GitHub's release assets answer), gzip, its command, its configuration
    # copied where it looks, its service started
    tools/type-keys.py "$mon7" 'pkg install pkghello; pkghello; pkg info pkghello\n'
    # (pkg info's last line waited for: typed while it still printed, the
    # next command lost its first letter)
    waitfor "services: pkghello" 60
    shcmd 'cat /tmp/pkghello.svc /usr/local/pkg/services/pkghello.rc' 20
    # pkgsrc's packages (mynos-7wqy.37, tests/pkgsrc/make.sh): pkgtwo needs
    # pkgone; their files in /usr/local, a library's name (a symbolic link,
    # or on FAT a copy), a hard link (or a copy), the configuration's example
    # put in place; removed, all gone but the configuration changed meanwhile
    tools/type-keys.py "$mon7" 'pkg install pkgtwo; pkgtwo; pkgtwo-too; cat /usr/local/etc/pkgtwo.conf /usr/local/lib/libone.so.1\n'
    waitfor "not a real library" 60
    # neither way over another package's files: a pkgsrc package's file that
    # is pkghello's command, a command of MyNOS's package that is pkgtwo's
    # file; both refused, before anything changed
    shcmd 'pkg install pkgclash; echo clash-$?; pkg install pkgtwoclash; echo clash2-$?; cat /usr/local/bin/pkghello' 30
    # what pkg installs to be run has its x, where the disk has modes (ext2,
    # EXT2DISK=1: MyNOX's shell looks at it), its other files not; FAT has
    # none, and shows all as before (mynos-7wqy.49)
    shcmd 'echo x-bits; ls -l /usr/local/pkg/pkghello/bin; ls -l /usr/local/bin/pkghello; ls -l /usr/local/pkg/pkghello/pkghello.conf; echo x-bits-end' 20
    # pkgsrc's registry (mynos-bn2u.2): a record of each in /usr/local/pkgdb,
    # pkgone's saying that pkgtwo needs it and that it was installed for it
    shcmd 'cat /usr/local/pkgdb/pkgone-1.0/+REQUIRED_BY /usr/local/pkgdb/pkgone-1.0/+INSTALLED_INFO /usr/local/pkgdb/pkgtwo-1.0/+COMMENT' 20
    # pkgone's mark of installed for another taken away as pkgin would, in
    # its record: pkgtwo removed, pkgone stays (pkg reads the record's mark)
    shcmd 'pkg list -i; echo pkgtwo-$((40 + 2)) >> /usr/local/etc/pkgtwo.conf; echo > /usr/local/pkgdb/pkgone-1.0/+INSTALLED_INFO; pkg remove pkgtwo; cat /usr/local/pkgdb/pkgone-1.0/+COMMENT; pkg remove pkgone; ls /usr/local/lib /usr/local/share/pkgtwo /usr/local/bin/pkgtwo; cat /usr/local/etc/pkgtwo.conf; echo pkgsrc-done' 30
    # the records gone with them; one of pkg_add's (a record alone, made here)
    # listed by pkg and removed with its file
    shcmd 'cat /usr/local/pkgdb/pkgtwo-1.0/+COMMENT; echo pkgdb-gone-$?; mkdir /usr/local/pkgdb/pkgadd-2.0; echo @name pkgadd-2.0 > /usr/local/pkgdb/pkgadd-2.0/+CONTENTS; echo @cwd /usr/local >> /usr/local/pkgdb/pkgadd-2.0/+CONTENTS; echo pkgadd.txt >> /usr/local/pkgdb/pkgadd-2.0/+CONTENTS; echo by-pkg-add > /usr/local/pkgadd.txt; cat /usr/local/pkgadd.txt' 20
    shcmd 'pkg list -i; pkg remove pkgadd; cat /usr/local/pkgadd.txt; echo pkgadd-gone-$?; ls /usr/local/pkgdb' 30
    # packages this MyNOS cannot run (mynos-dlno): one for a newer MyNOS,
    # one of native programs of an older one: refused, nothing downloaded
    shcmd 'pkg install pkgnewer; echo newer-$?; pkg install pkgolder; echo older-$?' 20
    # a system upgraded to one that does not run the native programs
    # installed (pkg98.byte: pkg as that MyNOS's, its repository in 98/):
    # pkg says so, and upgrade installs pkghello's same version, built for
    # it; windtree, as if pkg optimize had made it native before, goes back
    # to its bytecode (no native compiler here)
    shcmd "fetch -o /tmp/pkg98.byte http://10.0.2.2:$files_port/98/pkg98.byte; echo native >> /usr/local/pkg/windtree/installed" 20
    shcmd "MYNOS_PKG_URL=http://10.0.2.2:$files_port/98; /tmp/pkg98.byte list -i" 20
    tools/type-keys.py "$mon7" '/tmp/pkg98.byte upgrade; echo upgraded-$?\n'
    waitfor "upgraded-0" 60
    shcmd '/tmp/pkg98.byte upgrade; which windtree; pkg list -i' 30
    # ... and back: this pkg finds the other generation's index on /home/user,
    # reads its own, and installs its own pkghello again
    shcmd "MYNOS_PKG_URL=http://10.0.2.2:$files_port; pkg install pkghello; pkg list -i; pkghello" 30
    # an installed version later than the index's (mynos-g7ft): pkg upgrade
    # leaves it, and says so; pkg install, asked by name, puts the index's
    shcmd 'F=/usr/local/pkg/pkghello/installed; echo 1.10 > $F; echo native >> $F; echo x >> $F; pkg upgrade; pkg list -i' 30
    # a record of pkg_add's named as a package of pkg's (pkghello, native):
    # pkg's commands are pkg's package's, pkg_add's files stay
    shcmd 'mkdir /usr/local/pkgdb/pkghello-0.1; echo @name pkghello-0.1 > /usr/local/pkgdb/pkghello-0.1/+CONTENTS; echo @cwd /usr/local >> /usr/local/pkgdb/pkghello-0.1/+CONTENTS; echo hello-pkgadd.txt >> /usr/local/pkgdb/pkghello-0.1/+CONTENTS; echo pkgadd-hello-$((6 * 7)) > /usr/local/hello-pkgadd.txt' 20
    shcmd 'pkg install pkghello; pkg list -i' 30
    shcmd 'cat /usr/local/hello-pkgadd.txt; rm /usr/local/hello-pkgadd.txt /usr/local/pkgdb/pkghello-0.1/+CONTENTS; rmdir /usr/local/pkgdb/pkghello-0.1' 20
    # a package that needs a service's (doc/decisions/package-services.md):
    # the service installed first and started, by init; the install script
    # restarts it; killed, it comes back; needed, it is not removed; the
    # last that needs it removed, it goes too, its process with it
    tools/type-keys.py "$mon7" 'pkg install pkguser\n'
    waitfor "pkg: pkguser 1.0 installed" 60
    shcmd 'pkg info pkgsvc; pkg remove pkgsvc; kill pkgsvc' 30
    sleep 2
    shcmd 'service; service stop pkgsvc; service start pkgsvc; service stop fatfs; service stop netd; service stop nosuch' 30
    # managing the services (doc/decisions/service-management.md): iwmd
    # off at boot by the disk's /etc/services (the last of init.rc: the
    # other pids stay); at boot on, off, back to the default; a system's
    # service stopped and started (httpd, its port waited for); its
    # output kept by logd
    shcmd 'service status iwmd; service off rtcd; service default rtcd; service on fatfs; cat /etc/services' 30
    shcmd 'service stop httpd; service start httpd; service status logd' 30
    shcmd 'service log httpd > /tmp/hl.txt; while read l; do echo "svclog| $l"; done < /tmp/hl.txt' 20
    shcmd 'pkg remove pkguser; kill pkgsvc; ls /usr/local/pkg/services' 30
    # a service with more than one provider (doc/decisions/
    # service-providers.md): js, the system's jsd; a package's takes its
    # place when it is installed; with a page open (jshold) a change waits,
    # until service restart; one that keeps ending (killed 6 times) gives
    # way to the system's, and so does one that ends at once or does not
    # speak js/1; display is not a name a package may provide; and no
    # program but init's services may have the name js
    shcmd "fetch -o /tmp/jshold.byte http://10.0.2.2:$files_port/98/jshold.byte; pkg use js" 20
    tools/type-keys.py "$mon7" 'pkg install pkgjs; echo pkgjs-$?\n'
    waitfor "pkgjs-0" 60
    shcmd 'pkg use js; /tmp/jshold.byte 0' 20
    shcmd '/tmp/jshold.byte 25 & echo holding' 10; sleep 1
    shcmd 'pkg use js jsd; pkg use js; pkg info pkgjs' 30
    shcmd 'service restart js; pkg use js' 30
    sleep 20
    shcmd 'pkg use js pkgjs' 30
    k=0
    while [ $k -lt 6 ]; do shcmd 'kill js' 10; sleep 1.5; k=$((k + 1)); done
    shcmd 'service; /tmp/jshold.byte 0' 20
    shcmd 'pkg remove pkgjs; echo removed-js-$?' 30
    tools/type-keys.py "$mon7" 'pkg install pkgjsends pkgjsother pkgnet; echo bad-$?\n'
    waitfor "bad-0" 90
    shcmd '/usr/local/pkg/pkgnet/bin/pkgnet --serve js; echo kept-$?; /tmp/jshold.byte 0' 20
    tools/type-keys.py "$mon7" 'pkg remove pkgjsends pkgjsother pkgnet; pkg use js; echo gone-$?\n'
    waitfor "gone-0" 60
    # a package of several commands, scripts that run its program (utils:
    # "#!/usr/local/bin/utils.byte"), and one on Num (calc); a script of sh's
    # run by its name
    tools/type-keys.py "$mon7" 'pkg install utils calc\n'
    waitfor "pkg: calc 1.0 installed" 90
    shcmd "echo zeta > /tmp/s; echo alpha >> /tmp/s; sort /tmp/s | head -n 1 | grep -n alpha; calc '2^100' '1/3 + 1/6'" 30
    # the categories (mynos-944j): one named by its title, its packages
    shcmd 'pkg list -c Productivity' 20
    # MyNOS BASIC (mynos-pa14.2): a line on standard output, and the
    # examples of its decision and of tests/basic run as tests in MyNOS
    tools/type-keys.py "$mon7" 'pkg install basic\n'
    waitfor "pkg: basic 1.0 installed" 90
    shcmd "basic -e 'PRINT 2^100 / 3'; basic --test /usr/local/pkg/basic/tests /usr/local/pkg/basic/manual" 240
    # its phase 3 for real: the model (llmd, on the fake provider), the
    # network (this lane's files server) only where --allow lets it
    shcmd "basic -e 'PRINT ASK\$(\"from basic\")'; basic -e 'PRINT \"fetched \"; LEN(HTTP\$(\"http://10.0.2.2:$files_port/index.json\")) > 100' --allow 10.0.2.2; basic -e 'PRINT HTTP\$(\"http://10.0.2.2:$files_port/index.json\")'" 60
    shcmd "echo '#!/bin/sh.byte' > /usr/local/bin/hi; echo 'echo script-\$1' >> /usr/local/bin/hi; hi ran" 15
    # df: the file systems' space, each asked (fs/1 space); clip: the
    # clipboard service, set and read back
    shcmd 'df; X=ok; clip clip-$X; clip; ps -f' 20
    # each processor's load (mynos-vva4): one kept busy by a loop of sh's
    # in the background, top's line of the processors over 3 s
    shcmd 'while :; do :; done & S=$!; top -b -n 1 -d 3; kill $S' 30
    # htop (mynos-4gj0): its screen sorted by pid, the tree of who started
    # whom, its help, then q twice (out of the help, out of htop)
    tools/type-keys.py "$mon7" 'htop -s pid\n'; sleep 5
    tools/type-keys.py "$mon7" 't'; sleep 3
    # (its end: the last child's "`- ", which a long list of init's children
    # puts below the screen)
    tools/type-keys.py "$mon7" '{end}'; sleep 2
    tools/type-keys.py "$mon7" 'h'; sleep 2
    tools/type-keys.py "$mon7" 'qq'; sleep 2
    shcmd 'echo htop-$?' 15
    # the external pager (mynos-vzp): files mapped, each page read by pagerd
    # at its first touch, compared with the files read as usual
    # memory of the pager past its budget (16 pages: through /var/swap), a
    # shared mapping written to its file, a private one that must not be
    tools/type-keys.py "$mon7" 'mapcat -c /home/user/czech.z5 /share/AUTOEXEC.BAT; mapcat -a 64 16; echo 12345 file to map > /home/user/mw.txt; mapcat -w /home/user/mw.txt HOWDY; mapcat -p /home/user/mw.txt; cat /home/user/mw.txt; mapcat -s; X=done; echo mapcat-$X\n'
    waitfor "mapcat-done" 90
    # GAV (mynos-0ns): installed with its pictures, which it reads before
    # it asks for a window (none in text mode)
    tools/type-keys.py "$mon7" 'pkg install gavml; gavml\n'
    waitfor "gavml.byte: no graphical session" 60
    # the Z-machine interpreter, in the terminal (no session), against
    # Czech's tests (tests/zmachine)
    tools/type-keys.py "$mon7" 'pkg install zmachine; echo | zmachine /home/user/czech.z5 > /tmp/cz.txt; grep Failed /tmp/cz.txt\n'
    waitfor "Passed: 406, Failed: 0" 120
    # Scheme (OCS, third_party/ocs) runs a file; man prints chapter 13's
    # entry of a command, from the package manual
    tools/type-keys.py "$mon7" 'pkg install scheme manual; echo "(display (expt 3 50))" > /tmp/a.scm; scheme /tmp/a.scm; echo; man pkg | head -n 3\n'
    waitfor "Installs packages: demos" 120
    tools/type-keys.py "$mon7" 'pkg install minotaur; echo help | minotaur\n'
    # sound (mynos-7jn): soundd's protocol as module Sound has it, a WAV
    # file converted and played, a tone; the recording is checked below
    waitfor "Directions: north" 90; sleep 2
    # Ariadne, a package since 2026-11-29 (packages/ariadne): installed,
    # then its checks of imaged, compd, fontd, jsd and mediad, on every
    # architecture (the i386's since mynos-67if). Orpheus, the
    # media player (packages/orpheus), on every architecture: its --check
    # plays a video and a FLAC file through mediad, without a window
    tools/type-keys.py "$mon7" 'pkg install orpheus\n'
    waitfor "pkg: orpheus $(pkg_version orpheus) installed" 120
    tools/type-keys.py "$mon7" 'pkg install ariadne\n'
    # (WAIT_ARIADNE: longer, for a package of another word size, which
    # pkg compiles here: mynos-nqm5)
    waitfor "pkg: ariadne $ariadne_version installed" "${WAIT_ARIADNE:-120}"
    ariadne_checks='ariadne --check-images; ariadne --check-js; ARIADNE_AUTOPLAY=1 ariadne --check-media; '

    # mediad's decoding, by mediatool, the same code (services/media): on
    # every architecture, AArch64's virt too, which has no sound card
    # (waited for up to 240 s: on the emulated i386 Ariadne's checks and
    # these took more than 90, and the boot ended before ringtest's and
    # the sound's)
    shcmd "$ariadne_checks"'orpheus --check /home/user/media/video-vp9.webm; orpheus --check /home/user/media/tone-740.flac; orpheus --check /home/user/media/tags.mp3; /home/user/mediatool /home/user/media/tags.mp3; /home/user/mediatool /home/user/media/tags.ogg; /home/user/mediatool /home/user/media/tags.opus; /home/user/mediatool /home/user/media/tags.flac; /home/user/mediatool /home/user/media/tags.m4a; /home/user/mediatool /home/user/media/tags.webm; /home/user/mediatool /home/user/media/tags.wav; /home/user/mediatool /home/user/media/tone-500.mp3; /home/user/mediatool /home/user/media/tone-560.ogg; /home/user/mediatool /home/user/media/tone-620.opus; /home/user/mediatool /home/user/media/tone-740.flac; /home/user/mediatool /home/user/media/tone-800.m4a; /home/user/mediatool /home/user/media/tone-1000.webm; MEDIATOOL_LIVE=1 /home/user/mediatool /home/user/media/tone-chain.ogg; /home/user/mediatool /home/user/media/video-vp9.webm; /home/user/mediatool /home/user/media/video-vp8.webm; /home/user/mediatool /home/user/media/video-av1.webm; /home/user/mediatool /home/user/media/video-h264.mp4; /home/user/mediatool /home/user/media/mse-h264.mp4; /home/user/mediatool --mse video/webm /home/user/media/mse-vp9.webm audio/webm /home/user/media/mse-opus.webm; /home/user/mediatool --mse video/mp4 /home/user/media/mse-h264.mp4 audio/mp4 /home/user/media/mse-aac.mp4; /home/user/mediatool --mse video/mp4 /home/user/media/mse-av1.mp4 audio/mp4 /home/user/media/mse-opus.mp4; /home/user/watest; /home/user/vtest /home/user/media/video-vp9.webm; /home/user/vtest /home/user/media/video-vp9.webm 100; play check; encode -t "title=$(cat /home/user/utf8.txt)" -t artist=Euterpe -t album=Prove /home/user/a880.wav /tmp/vbr.mp3; encode -b 320 /home/user/a880.wav /tmp/cbr.mp3; /home/user/mediatool /tmp/vbr.mp3; /home/user/mediatool /tmp/cbr.mp3; encode -b 100 /home/user/a880.wav /tmp/no.mp3; ls /tmp/no.mp3; play /home/user/a440.wav; play /home/user/a880.wav; /home/user/ringtest; play -t 1320 300; play /home/user/media/tone-500.mp3; play /home/user/media/tone-560.ogg; play /home/user/media/tone-620.opus; play /home/user/media/tone-740.flac; play /home/user/media/tone-800.m4a; play /home/user/media/tone-1000.webm' 240
    # decode/1 (mynos-rawl): a hardware decoder's protocol, served by
    # vdectest (mediad's openh264 behind it) as no QEMU has one: mediatool's
    # H.264 through it in I420, each picture compared with openh264's in
    # NV12 (MEDIATOOL_CHECK), then its failure mid-stream taken over by
    # openh264 with the packets since the key frame: an error, then no
    # answer (2 s); each vdectest ends with its session (or in 5 s): 0.3 s
    # after it, and the next waits a second, or finds the name decode/1 taken
    shcmd '/home/user/vtest --hw; gputop -b -d 0.2; /home/user/vdectest --once --for 30 & sleep 1; /home/user/vtest --hw; gputop -b -d 0.2; /home/user/mediatool /home/user/media/video-h264.mp4; sleep 1; /home/user/vdectest --once --for 30 --nv12 & sleep 1; MEDIATOOL_CHECK=1 /home/user/mediatool /home/user/media/video-h264.mp4; sleep 1; /home/user/vdectest --once --for 30 --fail-after 3 & sleep 1; /home/user/mediatool /home/user/media/video-h264.mp4; sleep 1; /home/user/vdectest --once --for 30 --hang-after 3 & sleep 1; /home/user/mediatool /home/user/media/video-h264.mp4; sleep 6' 120
    sleep 1        # (the card's last samples into the WAV before QEMU quits:
                   # under load the tone's end was cut, mynos-cea)
    waitfor "Directions: north, south" 60
}
s7_misc() {
    step 7.6-ctrlc-fatfs-serial
    # the time from the network (timed): the clock set a day ahead by the
    # host's NTP server, its forged answers not taken; at boot on AArch64 (a
    # Pi has no clock), elsewhere now, as asked
    # (init starts it late: on AArch64, all the lanes at once, sh was asked
    # before it was there)
    waitfor "init: started timed.byte" 60; sleep 1
    shcmd 'date; date sync; date; date status' 30
    # Ctrl-C on a program waiting for a line: the next line is sh's, not
    # swallowed by the program it ended (mynos-5dd)
    # (Ctrl-C once it waits, by its own line: a Pi took longer than 4 s)
    tools/type-keys.py "$mon7" '/home/user/stdio-test\n'
    waitfor "stdio: type a line" 60; sleep 1
    printf 'sendkey ctrl-c\n' | socat - "UNIX-CONNECT:$mon7" >/dev/null; sleep 2
    shcmd 'X=ctrlc; echo after-$X' 10
    # Tab completes a name with a space, in quotes (mynos-f7k)
    shcmd 'X=content; echo spaced-$X > "/home/user/my file.txt"' 10
    tools/type-keys.py "$mon7" 'cat /home/user/my{tab}\n'; sleep 3
    # a rename that changes only the case keeps the file (mynos-qaw)
    shcmd 'echo case-kept > /home/user/case.txt; mv /home/user/case.txt /home/user/CASE.txt; cat /home/user/CASE.txt' 10
    tools/type-keys.py "$mon7" 'kill '$fs'\n'; sleep 4
    shcmd 'X=back; echo fatfs-$X > /home/user/back.txt; cat /home/user/back.txt' 20
    tools/type-keys.py "$mon7" '/home/user/greeter.byte &\n'; sleep 3
    tools/type-keys.py "$mon7" '/home/user/greeter.byte reborn 9 &\n'; sleep 3
    tools/type-keys.py "$mon7" 'kill greeter\n'; sleep 1
    tools/type-keys.py "$mon7" '/home/user/greeter.byte &\n'; sleep 10
    # fatfs reads: a file of 100 KB not read yet in this boot (docs/big.bin,
    # 2 KB clusters), read twice, recorded: the disk is asked for runs of
    # sectors (not a request per cluster), then not at all (the cache)
    shcmd 'trace -o /home/user/r1.trc cat /home/user/docs/big.bin > /tmp/r1' 40
    shcmd 'trace -o /home/user/r2.trc cat /home/user/docs/big.bin > /tmp/r2' 40
    shcmd 'trace calls /home/user/r1.trc > /home/user/r1.txt; trace calls /home/user/r2.trc > /home/user/r2.txt' 60
    # the host's terminal on COM2: a line typed, then two pasted at once
    # (a burst: the shell must not read an end of file), then the keyboard
    banners=$(grep -ac 'MyNOS sh. help' "$log7")
    printf 'X=seriale; echo dal-$X\r' >> "$com2in"
    waitfor "dal-seriale" 15
    printf 'echo incollata-1\recho incollata-2\r' >> "$com2in"
    waitfor "incollata-2" 15
    tools/type-keys.py "$mon7" 'echo still-$X\n'
    waitfor "still-seriale" 15
    [ "$(grep -ac 'MyNOS sh. help' "$log7")" = "$banners" ] && serial_same_sh=yes
    # edit takes UTF-8 (mynos-wv4): accented letters typed on the serial
    # terminal, a backspace over one of them, then Ctrl-S and Ctrl-Q
    printf 'edit /home/user/u.txt\r' >> "$com2in"; sleep 4
    printf 'perch\303\251 \303\250 cos\303\254\303\254\177' >> "$com2in"; sleep 2
    printf '\023' >> "$com2in"; sleep 2
    printf '\021' >> "$com2in"; sleep 2
}
sec_seventh_a() { seventh_boot "" 47090 47180 47101 s7_shell; }
sec_seventh_b() { seventh_boot b 47093 47183 47103 s7_agent; }
sec_seventh_c() { seventh_boot c 47094 47184 47104 s7_packages; }
sec_seventh_d() { seventh_boot d 47095 47185 47105 s7_misc; }

# a section, timed: the seconds it took, by lane, in $tmp/times (printed
# at the end, to see where the suite's time goes)
# a part of a long section begins: its time, printed at the end with the
# sections' (to see where a section's time goes)
step() { echo "$lane $1 $(date +%s)" >> "$tmp/steps"; }

timed() {
    t0=$(date +%s)
    "$1" || true
    echo "$lane $1 $(($(date +%s) - t0))" >> "$tmp/times"
}

for v in $results; do eval "$v="; done   # a lane not run finds nothing
pids=
for lane in ${LANES:-$lanes_all}; do
    (
        trap - EXIT
        part=$tmp/part-$lane
        : > "$part"
        case $lane in
            a) timed sec_first; timed sec_users; timed sec_mounts; timed sec_posix; timed sec_dyn; timed sec_effects; VIRTIO= timed sec_storage; VIRTIO= timed sec_fat; timed sec_domains; timed sec_threads; timed sec_fpu; timed sec_smp ;;
            b) timed sec_mlib; timed sec_files; timed sec_libs; timed sec_ariadne; timed sec_stress; timed sec_spawn; timed sec_console; timed sec_ipc ;;
            c) timed sec_nocom2; timed sec_reboots; timed sec_jobs; timed sec_script; VIRTIO= timed sec_pcdevices; timed sec_e1000e; timed sec_virtio; timed sec_sound_restart; timed sec_mynox; timed sec_mynox_ext2; timed sec_emu; timed sec_viewer; timed sec_vnc; timed sec_wg; timed sec_ohci; timed sec_uhci; timed sec_usbdev; timed sec_usbhub; timed sec_usbhub3; timed sec_eject; timed sec_hwsupport ;;
            d) timed sec_gui ;;
            i) timed sec_gui2; timed sec_saver; timed sec_files_window ;;
            e) VIRTIO= timed sec_net; timed sec_seventh_a ;;
            f) timed sec_seventh_b; timed sec_ipclink; [ "${ARCH:-i386}" != x86_64 ] || { timed sec_sdl3; timed sec_pymynos; } ;;
            g) timed sec_seventh_c ;;
            h) timed sec_seventh_d; timed sec_ipc_pair; timed sec_record ;;
            k) timed sec_pkgbig; timed sec_pkgin; timed sec_ext2; timed sec_exfat; timed sec_ntfs; timed sec_ext4; timed sec_zone; timed sec_wgnet; timed sec_sshfs; timed sec_pkgssh; timed sec_gblink2 ;;
            l) timed sec_two ;;
            # (j, three emulated boots more, starts once the short lanes
            # are done: at the start, with all of them, the machine was so
            # loaded that other lanes' timed checks failed; it still ends
            # before the longest lane)
            j) sleep "${LANE_J_DELAY:-100}"; timed sec_raspi; timed sec_raspi3ap; timed sec_raspi4; timed sec_usb ;;
        esac
        save_results "$lane"
    ) &
    pids="$pids $!"
done
lanes_ok=yes
for p in $pids; do wait "$p" || lanes_ok=; done
for f in "$tmp"/results-*; do [ -f "$f" ] && . "$f"; done
# (lane a's first boot writes to $log itself)
[ ! -f "$log" ] || { cat "$log" >> "$tmp/part-a"; rm -f "$log"; }
cat "$tmp"/part-* > "$log"

fail=0
# of LANE: the checks from here to the next `of` are that lane's. When
# LANES leaves it out, what is not found was not looked for: "skip", with
# the lane to run, and not a failure (mynos-pj5q)
of() { of=$1; }
of=
bad() {
    # (without its lane said, it counts: a failure is never hidden)
    case "$of: ${LANES:-$lanes_all} " in
        [a-l]:*" $of "*|:*) printf 'FAIL  %s\n' "$1"; fail=1 ;;
        [a-l]:*) printf 'skip  %s (lane %s)\n' "$1" "$of" ;;
        *) printf 'FAIL  %s (of %s: no such lane)\n' "$1" "$of"; fail=1 ;;
    esac
}
expect() {
    if grep -aqF -- "$1" "$log"; then
        printf 'ok    %s\n' "$1"
        # (said by another lane, and its own ran)
        if [ -f "$tmp/part-$of" ] && ! grep -aqF -- "$1" "$tmp/part-$of"; then
            echo "note  found, but not in lane $of's log: that lane broke off, or its \`of\` is wrong"
        fi
    else
        bad "$1"
    fi
}
# a line of mediatool's: $1, then a tone within 1% of $2 Hz (its zero
# crossings: their count in half a second is one short, or not, and the
# float decoders round apart on each architecture)
expect_media() {
    t=$(grep -aF -- "$1, tone " "$log" | head -n 1 | sed 's/.*, tone \([0-9]*\) Hz.*/\1/')
    if [ -n "$t" ] && [ $(( (t - $2) * (t - $2) * 10000 )) -le $(( $2 * $2 )) ]; then
        printf 'ok    %s, tone %s Hz\n' "$1" "$2"
    else
        bad "$1, tone $2 Hz (${t:-no line})"
    fi
}
if [ -z "$lanes_ok" ]; then
    echo "FAIL  a lane of boots stopped early (a command failed in it)"; fail=1
fi
reject() {
    if grep -aqF -- "$1" "$log"; then
        echo "FAIL  unexpected: $1"; fail=1
    fi
}

of a
expect "Hello from OCaml on MyNOS!"
# MyNOX, where it is built (sec_mynox; x86-64, tools/build-mynox.sh): lane
# c's (until 2026-12-25 it stood under lane a's mark, and in a lane c alone
# its failures were reported as skipped)
of c
if [ -f systems/mynox/ramdisk.dsk ]; then
    # (an answer may have the next line's first keys before it, echoed as they
    # are typed: anywhere in a line, but not as the command itself, which has
    # a $ or a quote there: mynos-lp2c)
    answered() { if grep -a "^mynox-log: " "$log" | grep -aqF -- "$1"; then echo "ok    mynox-log: $1"; else bad "mynox-log: $1"; fi; }
    expect "mynox-log: init: started /bin/sh -l"
    answered "mynox-ok-/home/user"
    answered "mynox-sum-5050"
    answered "MYNOX-DISK"
    answered "mynox-script-123"
    # (vi's screen may end where the next line's output begins: anywhere in the line)
    if grep -aq "mynox-vi-aYc" "$log"; then echo "ok    mynox-log: mynox-vi-aYc"; else bad "mynox-log: mynox-vi-aYc"; fi
    answered "mynox-vi-none-0"
    answered "MYNOX-KB"
    answered "mynox-ping-0 2"
    answered "mynox-etc-user-1"
    answered "mynox-keygen-0"
    answered "mynox-proc-1-1-1-/usr/bin/readlink"    # /proc: pidof, ps's args, exe (mynos-7wqy.9)
    answered "mynox-if-10.0.2.15-1-1-1"              # ifconfig, route -n, /proc/net/dev, setting refused (mynos-7wqy.16)
    if [ -x build/mynox-tools/usr/bin/git ] && command -v mke2fs >/dev/null 2>&1; then
        expect "mynox-ext2: mx2-fs-/etc/passwd-2-hi-755-2"        # ext2: links, a mode, names by case
        expect "mynox-ext2: mx2-git-1-0"                         # git there
        expect "mynox-ext2: mx2-make-42"                         # make and cc there
        expect "mynox-ext2: e2fsck after a stop with no warning: 0"
        expect "mynox-ext2: mx2-back-kept-also-one"              # both files at the next start
        expect "mynox-ext2: e2fsck after poweroff: 0"
        expect "mynox-ext2: the superblock clean after poweroff: yes"
    fi
    expect "mynox: poweroff: QEMU ended by itself"
    expect "mynox: poweroff: on the disk: mynox-off"
    expect "mynox-log: mynox: on the disk: mynox-disk"
    expect "mynox: ssh: mynox-ssh-ok /bin/sh 2"
    expect "mynox: ssh: mynox-int-130"
    expect "mynox: ssh: mynox-no-ok-tty"
    expect "mynox: ssh: mynox-is-a-tty"
    expect "mynox: ssh: mynox-late-end"                  # nothing of the session before
    if [ -x build/mynox-tools/usr/bin/tcc ]; then
        expect "mynox: ssh: mynox-cc-ok-2"
        expect "mynox: ssh: mynox-make-42"
        expect "mynox: ssh: mynox-pkg-0"                     # pkg, MyNOS's (Cesare, 2026-12-29)
        expect "mynox: ssh: mynox-makej-42"                  # make -j: pselect's mask (mynos-7wqy.49)
    fi
    [ -x build/mynox-tools/usr/bin/git ] && expect "mynox: ssh: mynox-git-2-1"
    if [ -x build/mynox-tools/usr/bin/Xmynos ]; then
        expect "mynox-log: mynox-nosudo-1"       # sudo with no password: how (mynos-7wqy.36)
        expect "mynox-log: mynox-sudo-0"         # with one (user password): the system's
        expect "mynox-log: mynox-after-x-mynox-x-42-0"       # X: startx, the pointer moved off and on the xterm, exit (mynos-7wqy.5)
        expect "mynox: x: the top rows X's, no top bar"     # X as the only view (Xmynos -fullscreen)
    fi
    if [ -x build/mynox-tools/usr/libexec/git-core/git-remote-https ]; then
        expect "mynox-log: mynox-https-0-mynox-https-42"      # git clone https, our CA (mynos-7wqy.17)
        expect "mynox-log: mynox-untrusted-128"               # not a CA of Mozilla's: refused
        expect "mynox-log: mynox-wrongname-128"               # a certificate for another name: refused
        expect "mynox-log: mynox-wget-0-ref: refs"            # BusyBox's wget over https (mynos-7wqy.14; it checks no certificate)
        expect "mynox-log: mynox-gitssh-0-1"                  # clone and push over ssh
    fi
fi
of a
expect "5 * 5 = 25"
if [ -n "$pc" ]; then
    expect "keyboardd: sem = "                      # the drivers got their IRQs
    expect "seriald: sem = "
else                                                # no PS/2, no COM1: they end
    expect "keyboardd: no PC keyboard controller"
    expect "seriald: no serial port at COM1"
fi
expect "Hello from memrofs!"
expect "fpu: all checks passed"
expect "Welcome to MyNOS $(cat VERSION 2>/dev/null) (${ARCH:-i386})"  # the boot's banner
expect "MyNOS $(cat VERSION 2>/dev/null)"                    # sh's version (uname)
expect "threads: all checks passed"
if [ -f tests/smp/smp ]; then
    expect "smp: all checks passed"
    case ${ARCH:-i386} in x86_64|aarch64) n=${SMP:-4} ;; *) n=1 ;; esac
    expect "smp: $n processors"                 # sched_getaffinity
    [ "${ARCH:-i386}" != aarch64 ] || expect "gic: a GICv3, and the same with a GICv2"
fi
if [ -f tests/smp/heap ]; then
    expect "argrace: ok"                        # spawn: arguments that change meanwhile
    case ${ARCH:-i386} in i386) n=20 ;; *) n=80 ;; esac
    expect "ipchigh: ok, $n messages"           # sent from above 4 GB too (mynos-85zk.13)
    expect "dmapages: all checks passed"        # devices' memory, in one piece and scattered (mynos-9t3u)
    expect "clock: all checks passed"           # no time lost on a busy machine (mynos-rver)
    expect "heap: all checks passed"            # copy-on-write: break before make (mynos-m1hr)
    [ "${ARCH:-i386}" != x86_64 ] || expect "gsbase: all checks passed"   # GS's base for each thread (mynos-m3mx.5)
    [ "${ARCH:-i386}" != x86_64 ] || [ -z "${KVM:-}" ] || expect "rusage: all checks passed"   # getrusage(RUSAGE_THREAD) in a large space (mynos-5xe5)
    [ "${ARCH:-i386}" = x86_64 ] && [ -z "${KVM:-}" ] || expect "rss: all checks passed"      # procstat's pages in memory, counted per page table (mynos-1ryo)
    [ "${ARCH:-i386}" != x86_64 ] || expect "compat32: all checks passed" # 32-bit code, the LDT (mynos-m3mx.31)
    [ "${ARCH:-i386}" = i386 ] || expect "thsig: all checks passed"       # signals to threads under load (mynos-m3mx.9, .12)
fi
expect "abi: all checks passed"
if [ -f tests/posix/ramdisk.dsk ]; then
    expect "posix: all checks passed (/tmp)"         # dup2, pipe, fork, locks,
    expect "posix: all checks passed (/home/user)"   # ucontext... (mynos-otuj.2)
    expect "alone: all checks passed"                # musl's own calls reach libmynos (mynos-hrgj)
    expect "links: /tmp: all checks passed"          # dates, permissions, links (tests/ext2/links.c)
    expect "links: FAT: all checks passed"
    expect "posix: fsck ok"
    expect "posix: secrets: init's llmd 7, one that became llmd 8: ok"   # exec.md, 4
fi
if [ -f tests/posix/jobs.dsk ] && [ -f services/console/consoled ]; then
    of b
    expect "console jobs: ended with 0"    # a Unix shell's, on the text console (groups.md)
fi
if [ -f tests/dyn/ramdisk.dsk ]; then
    of a
    expect "dyn: all checks passed"        # ld-mynos, shared libraries, dlopen
fi
if [ -f tests/users/ramdisk.dsk ]; then
    of a
    expect "identity: all checks passed"   # whose a process is (mynos-t6ra.1)
fi
of k
if [ -f systems/mynox/ramdisk.dsk ]; then # pkg and pkgin, one registry (mynos-bn2u.4)
    if grep -aq "^pkgin: skipped" "$log"; then grep -a "^pkgin: skipped" "$log" | sed 's/^pkgin: skipped: /skip  pkgin: /'
    else expect "pkgin: done, 0 failed"; grep -a "^pkgin: FAIL" "$log" | head -5 || true; fi
fi
for d in FAT ext2; do                     # archives of any size (mynos-7wqy.44)
    expect "pkgbig: $d: done, 0 failed"
    grep -a "^pkgbig: $d: .*FAIL" "$log" 2>/dev/null | head -5 || true
done
of f
expect "ipclink: done, 0 failed"           # the bridge from outside (mynos-r0g0.2)
expect "pylink: done, 0 failed"            # the Python library from Linux
expect "pyoffer: done, 0 failed"           # Linux's services offered to MyNOS
expect "pairing: done, 0 failed"           # two MyNOS pair (mynos-cog0)
expect "pylink: test_pair: ok"
expect "pylink: test_link: ok"
expect "pylink: test_core: ok"
grep -aE "^(ipclink|pylink|pyoffer|pairing): .*FAIL" "$log" 2>/dev/null | head -5 || true
of l
if [ -n "$homes_ok" ]; then echo "ok    no new /home/user in the code (tools/check-homes.sh)"
else bad "no new /home/user in the code (tools/check-homes.sh)"; grep -a -A9 '^check-homes.sh: ' "$log" | head -10 || true; fi
for d in FAT ext2; do                     # two users on one system (mynos-t6ra)
    for t in $users_tests; do expect "users: $d: ${t%:*}: done, 0 failed"; done
    grep -a "^users: $d: .*FAIL" "$log" 2>/dev/null | head -5 || true
done
if [ -f tests/mounts/ramdisk.dsk ]; then
    of a
    expect "mounts: all checks passed"     # mountd, namespaces (mynos-ewyy.1)
fi
if [ -f tests/stress/ramdisk.dsk ]; then
    of b
    expect "stress: all checks passed"
fi
if [ -f tests/net/ramdisk.dsk ]; then
    of e
    expect "net: all checks passed"
    expect "asked-ok"           # ask in sh: the proposed command ran
    expect "agent-ran"          # agent: the command it was allowed to run ran
    expect "agent-local"
    expect "The user did not allow this command."
    if [ -n "$net_fetched" ]; then
        echo "ok    the host fetched a page from a server in MyNOS"
    else
        bad "the host fetched a page from a server in MyNOS"
    fi
fi
if [ -f tests/effects/effects.byte ]; then
    of a
    expect "effects ok"
fi
if [ -f tests/domains/domains.byte ]; then
    of a
    expect "domains: all checks passed"
fi
if [ -f services/exfat/exfatfs.byte ]; then                       # (mynos-e35k.13)
    of k
    for i in 'exfat: 600 operations, .* ok' 'exfat: written, fsck.exfat finds nothing wrong: ok' \
             'exfat: written, .* things read back as they should be: ok'; do
        if [ "$(grep -ac "^$i" "$log")" = 2 ]; then echo "ok    $i, twice"; else bad "$i, twice"; fi
    done
    expect "exfat: broken 0: 274 files and folders"                 # (the four others lead out of their folder)
    for i in 13 15; do
        if grep -aq "^exfat: broken $i: .*: ok" "$log"; then echo "ok    exfat: a damaged stick, $i"; else bad "exfat: a damaged stick, $i"; fi
    done
    expect "exfat: 278 files and folders that Linux wrote, as it wrote them: ok"
    expect "ext2: fatcuts: exfat: after every write, each cluster in one file, and nothing lost: ok"     # (mynos-9hl9)
    expect "ext2: fatcuts: exfat: 12 of them used again: ok"
    if grep -aq '^exfat: cut off, .* things read back as they should be: ok' "$log"; then echo "ok    exfat: cut off while written, then used again"
    else bad "exfat: cut off while written, then used again"; fi
fi
if [ -f services/ntfs/ntfsfs.byte ]; then                         # (mynos-e35k.14)
    of k
    for i in plain small names linux large 4k; do
        if grep -aq "^ntfs: $i: .* as they were written; .*: ok" "$log"; then echo "ok    ntfs: $i, read as it was written"; else bad "ntfs: $i, read as it was written"; fi
        expect "ntfs: $i: the disk not written: ok"
    done
    for i in 5 7 19; do
        if grep -aq "^ntfs: broken $i: .*: ok" "$log"; then echo "ok    ntfs: a damaged disk, $i"; else bad "ntfs: a damaged disk, $i"; fi
    done
    for i in "at /mnt/usb0 by itself, a file read" "a file copied off it" "nothing made on it" ejected "the disk not written"; do
        expect "ntfs: stick: $i: ok"
    done
fi
if [ -f tests/zone/check.byte ]; then                              # (mynos-fskb)
    of k
    for i in "UTC until one is set" "a zone that is not there" "Rome, in winter" "the C library follows /etc/localtime" "and TZ" \
             "touch and ls" "date -u" "summer time begins by itself" "an hour that is not there"; do
        expect "zone: $i: ok"
    done
fi
if [ -f services/ext4/ext4fs.byte ]; then                         # (mynos-e35k.14)
    of k
    for i in plain small cut odd old data; do
        if grep -aq "^ext4: $i: .* as they were written; .*: ok" "$log"; then echo "ok    ext4: $i, read as it was written"; else bad "ext4: $i, read as it was written"; fi
        expect "ext4: $i: the disk not written: ok"
    done
    for i in 5 7 19 26; do
        if grep -aq "^ext4: broken $i: .*: ok" "$log"; then echo "ok    ext4: a damaged disk, $i"; else bad "ext4: a damaged disk, $i"; fi
    done
    for i in "at /mnt/usb0 by itself, a file read" "a file copied off it" "nothing made on it" ejected "the disk not written"; do
        expect "ext4: stick: $i: ok"
    done
fi
if [ -f tests/fat/ramdisk.dsk ]; then
    of k
    expect "ext2: 1k: 760 files and folders as they were made, ok"   # (mynos-8byl)
    expect "ext2: 2k: 760 files and folders as they were made, ok"
    expect "ext2: 4k: 759 files and folders as they were made, ok"
    expect "ext2: disk: 759 files and folders as they were made, ok"   # by ata, or vblkd
    expect "ext2: a disk of revision 0 read: ok"
    expect "ext2: ext4 refused: ok"
    expect "ext2: journal refused: ok"
    expect "ext2: a USB stick at /mnt/usb0 by itself, a file read: ok"
    expect "ext2: the stick written, and left clean: ok"
    expect "ext2: a disk not left clean checked, and written: ok"      # ext2fs's own check (mynos-8byl.4)
    expect "ext2: one with a block of two files read, and not written: ok"
    expect "ext2: written on a disk put right at the start: ok"
    # a host slow to write, a sector that cannot be written (mynos-mii0)
    expect "ext2: held: a write was: ok"
    expect "ext2: held, e2fsck finds nothing wrong: ok"
    if grep -a '^ext2: held: .* operations, .*: ok' "$log" > /dev/null; then echo "ok    ext2: held: the driver waited"; else bad "ext2: held: the driver waited"; fi
    for i in "started, /boot beside it" "files of both" "wifi.env from /boot to the secrets" "the secrets are secretsd's" \
             "ext2fs ended, started again" "the power cut while it wrote: checked, and it goes on" "e2fsck finds nothing wrong" "its files are of user 1000" "turned off just after a file was written: there, and the disk clean"; do
        expect "ext2: system: $i: ok"                                  # the system's own disk (mynos-8byl.4)
    done
    expect "ext2: save: 15 checks: ok"                               # (mynos-5vxi)
    expect "ext2: savefat: 12 checks: ok"
    expect "ext2: a folder that cannot be read is an error, not empty: ok"
    for i in "ext2, 9 writes refused from the 900-th" "ext2, all writes refused from the 700-th" "ext2, a sector never written" \
             "fat16, 9 writes refused from the 425-th" "fat16, 9 writes refused from the 1301-th" "fat16, all writes refused from the 700-th" \
             "fat16, a sector never written" "fat32, 9 writes refused from the 560-th"; do
        expect "ext2: shaky: $i: ok"                                   # (mynos-tvzi)
    done
    for i in "names: names that lead elsewhere not shown, the 9" "namesfat: names that lead elsewhere not shown, the 11" \
             "namesexfat: names that lead elsewhere not shown, the 274"; do                     # (mynos-jdu2, mynos-9rep)
        expect "ext2: $i others there: ok"
    done
    for i in "fat16 12" "fat32 4"; do                                  # a FAT disk, cut after any write (mynos-4qc2)
        [ "${ARCH:-i386} ${i% *}" = "i386 fat32" ] && continue
        expect "ext2: fatcuts: ${i% *}: after every write, each cluster in one file, and nothing lost: ok"
        expect "ext2: fatcuts: $(echo $i | sed 's/ /: /') of them used again: ok"
    done
    expect "ext2: cuts: every disk repaired by ext2fs's own check, nothing lost: ok"
    if [ "$(grep -ac '^ext2: check: 400 disks broken at random: .*: ok' "$log")" = 4 ]; then echo "ok    ext2: check: 1600 disks broken at random refused untouched, or repaired"
    else bad "ext2: check: 1600 disks broken at random refused untouched, or repaired"; fi
    expect "ext2: posix: all checks passed"
    expect "ext2: posix: only blocks and counts to repair: ok"
    expect "ext2: written, e2fsck finds nothing wrong: ok"
    expect "things read back by Linux's tools as they should be: ok"
    # a folder of many names, and ext2fs's index of it (mynos-h57l)
    if grep -a '^ext2: many: .* operations, .*: ok' "$log" > /dev/null; then echo "ok    ext2: many: every name where it should be"; else bad "ext2: many: every name where it should be"; fi
    expect "ext2: many, e2fsck finds nothing wrong: ok"
    if grep -a "^ext2: many, .* things read back by Linux's tools as they should be: ok" "$log" > /dev/null; then echo "ok    ext2: many: read back by Linux's tools"; else bad "ext2: many: read back by Linux's tools"; fi
    reject "ext2fs: CHECK"                 # an index is its folder
    expect "ext2: cuts: every disk repaired by e2fsck: ok"
    expect "ext2: cuts: nothing lost of what was written: ok"
    expect "ext2: cuts: only blocks and counts to repair: ok"
    expect "ext2: links: all checks passed"                            # dates, permissions, links (mynos-8byl.3)
    expect "ext2: links: mode, owner, dates as debugfs reads them: ok"
    expect "ext2: links: e2fsck finds nothing wrong: ok"
    expect "ext2: fence: 64 checks: ok"                                # a confined program does not get out by a link
    expect "ext2: programs: ls -l, cp -r, ln and the others, in /mnt/: ok"
    expect "ext2: programs: ls -l, cp -r, ln and the others, in /tmp: ok"
    expect "ext2: programs: e2fsck finds nothing wrong: ok"
    expect "0 ended, 0 without an answer: ok"                        # images broken at random
    of a
    expect "fat (fat16): all checks passed"
    expect "fat (fat32): all checks passed"
    reject "fatfs: CHECK"                  # a directory kept is the disk's (mynos-kn86)
    for c in fat16:fsck-ok fat32:fsck-ok fat16:mtools-ok fat32:mtools-ok \
             fat16:date-ok fat32:date-ok fat16:open-ok fat32:open-ok; do
        case " $fat_checks " in
            *" $c "*) echo "ok    host check $c" ;;
            *) bad "host check $c" ;;
        esac
    done
fi
if [ -f tests/storage/ramdisk.dsk ]; then
    if [ -n "$pc" ]; then expect "ata: disk of 2048 sectors"
    else of a; expect "vblkd: virtio disk, 2048 sectors"; fi
    of a
    expect "storage: all checks passed"
    expect "storage: a write refused: told"               # a sector that cannot be written (mynos-mii0)
    if [ "$disk_written" = "WRITTEN BY MYNOS" ]; then
        echo "ok    the disk image holds what MyNOS wrote"
    else
        bad "the disk image holds what MyNOS wrote"
    fi
fi
if [ -f tests/mynos-ocaml/mynos_test.byte ]; then
    of b
    expect "mynos-ocaml: all checks passed"
fi
if [ -f tests/libs/ramdisk.dsk ]; then
    of b
    expect "libs: all checks passed"
fi
if [ -f tests/ariadne/ramdisk.dsk ]; then
    of b
    expect "ariadne: all checks passed"
fi
if [ -f tests/files/ramdisk.dsk ]; then
    of b
    expect "files: all checks passed"
fi
if [ -f tests/spawn/ramdisk.dsk ]; then
    of b
    expect "spawn child"
    expect "args [hello world]"
    expect "spawn: all checks passed"
fi
if [ -f system/ramdisk.dsk ]; then
    of e
    expect "init: started consoled"
    expect "init: started sh.byte"
    expect "MyNOS shell. Type help ();; for help."
    expect "- : int = 3"
    expect "- : int list = [1; 4; 9]"
    expect "This file lives in the MyNOS RAM disk."
    expect "stdlib__List.cmi"
    expect "args [4]"
    expect "- : Mynos.status = Mynos.Exited 4"
    expect "Error: "
    # history: Up recalls "6 * 7;;"; Up, Up, Down recalls "1 + 1;;"
    if [ "$(grep -acx -- '- : int = 42' "$log7")" -ge 2 ] &&
       [ "$(grep -acx -- '- : int = 2' "$log7")" -ge 2 ]; then
        echo "ok    shell history (Up, Down)"
    else
        bad "shell history (Up, Down)"
    fi
    expect "init: started tmpfs.byte"
    expect "val t : int = 54"
    expect "t.ml"
    expect "- : int = 40000"
    expect "AUTOEXEC.BAT: Read-only file system"
    of e
    expect "init: sh.byte -l (pid"                   # the console's login shell (sh -l)
    of h
    if [ -n "$disk_reads" ]; then
        echo "ok    fatfs: reads in runs, then from the cache (READs, disk requests: $disk_reads)"
    else
        bad "fatfs: reads in runs, then from the cache"
    fi
    of f
    if [ -n "$agent_marks" ]; then
        echo "ok    trace: the agent's steps marked in its recording"
    else
        bad "trace: the agent's steps marked in its recording"
    fi
    expect "io  consoled        console"     # ps: a driver, its service
    expect "greeter         greeter"         # ps: the service the agent started
    expect "Hello, agent, from MyNOS!"
    expect "42001"                                   # built by the agent, run by sh
    expect "(greeter) killed by"                     # kill greeter
    expect "done, status 137"                        # & then kill $!
    expect "kill: 1: not allowed (init, or a driver)"
    expect "no graphical session: start it with gui"  # a window, from text mode
    expect "st-130"                                    # Ctrl-C ended greeter
    of h
    expect "init: restarting fatfs.byte"               # a killed service, back
    expect "fatfs-back"                                # and found again by sh
    of f
    expect "from-a-thread"                             # threads, compiled in MyNOS
    expect "console-described"                         # consoled speaks console/1
    expect "stdio: all checks passed"                  # C stdio: fopen...
    expect "stdio: an empty path: the folder it ran in is there still ok"  # rmdir("") is ENOENT (mynos-ge0l)
    expect "stdio: read [typed-line]"                  # ... stdin, typed
    expect "stdio: poll on stdin, at once: 0"          # poll: nothing typed yet...
    expect "stdio: poll on stdin, waiting: 1"          # ... then the line
    expect "stdio: poll on stdin, at once: 1"          # ... a pipe's file: ready
    expect "stdio: read [piped-line]"                  # ... and redirected
    expect "stdio: isatty(1) 1"                        # a terminal...
    expect "stdio: the console's answers [^[[5;7R] [^[[?1;2c]"  # ESC [ 6n, ESC [ c answered; ESC ( B not printed
    expect "stdio: isatty(1) 0"                        # ... or a file
    expect "stdio: read [into-a-file]"                 # all of stdout in the file
    expect "sh: wifi: no Wi-Fi on this machine"         # no wifid on a PC, nor on virt
    expect "wifi-1"                                    # ... its status
    expect "sh: usage: wifi [scan"                     # a wrong subcommand...
    expect "wifi-2"                                    # ... its status
    of h
    expect "timed: the clock set by 10.0.2.2:47196: it was 8640"   # the network's time...
    expect "by 10.0.2.2:47196, "                       # date status
    # ... a day ahead (of when the suite began, if midnight came meanwhile)
    if grep -aqF -- "$tomorrow " "$log"; then echo "ok    $tomorrow"
    else expect "$(LC_ALL=C date -u -d '+1 day' '+%a %Y-%m-%d') "; fi
    expect "case-kept"                                 # mv to other letters
    expect "spaced-content"                            # Tab quoted a name
    expect "after-ctrlc"                               # Ctrl-C swallows nothing
    of f
    expect "server: MyNOS httpd"                       # our own address...
    expect "404 Not Found"                             # ... and no llm.env
    of g
    expect "pkg: packages/2048-1.0-000000000000.tar: not on the server, the index is older: reading it again"
    expect "pkg: 2048 1.0 installed (its bytecode): 2048"   # packages
    expect "pkg: windtree 1.0 installed (compiled from its sources): windtree"
    expect "/usr/local/bin/windtree.byte"
    expect "windtree-2"                                # ran: no session
    expect "windtree   1.0      compiled from its sources"   # pkg list -i
    expect "pkg: 2048 removed"
    expect "pkg: pkghello 1.0 installed (native, "    # a native package...
    expect "configuration: greetings from the package" # its configuration
    expect "pkghello: its service ran"                 # its service
    expect "pkghello 1.0, MyNOS revision 1"            # pkg info: a port's revision
    expect "bytes, gzip"                               # pkg info
    expect "category: System"                          # ... its category
    expect "start /usr/local/pkg/pkghello/bin/pkghello --service"
    reject "pkghello: unexpected argument"             # #!!: no script path
    expect "pkg: pkgtwo needs pkgone"                   # pkgsrc's packages...
    expect "pkg: pkgone 1.0 installed (pkgsrc, "
    expect "pkg: pkgtwo 1.0 installed (pkgsrc, "
    expect "pkgtwo's configuration"                    # the example put in place
    expect "not a real library"                        # the library's name
    expect "pkg: pkgclash: /usr/local/bin/pkghello is pkghello's"   # neither way...
    expect "clash-1"
    expect "pkg: pkgtwoclash: /usr/local/bin/pkgtwo is pkgtwo's"
    expect "clash2-1"
    expect "#!!/usr/local/pkg/pkghello/bin/pkghello"   # ... pkghello's command as it was
    xbits=$(sed -n '/^x-bits$/,/^x-bits-end$/p' "$log" | tr -d "\r" | sed 's/\x1b\[[0-9;]*m//g')     # (ls's colours)
    if [ "$(printf '%s\n' "$xbits" | grep -c 'rwxr-xr-x.*pkghello$')" = 2 ] &&
       { [ -z "${EXT2DISK:-}" ] || printf '%s\n' "$xbits" | grep -q 'rw-r.*pkghello\.conf$'; }; then
        echo "ok    pkg: a program and its command have their x${EXT2DISK:+, a configuration not (ext2)}"
    else
        bad "pkg: a program and its command have their x${EXT2DISK:+, a configuration not (ext2)}"
    fi
    reject "pkgclash   1.0      pkgsrc"
    reject "pkgtwoclash 1.0      native"
    expect "pkgtwo     1.0      pkgsrc, "              # pkg list -i
    expect "automatic=yes"                             # pkgsrc's registry: pkgone's record
    expect "A test of pkgsrc's packages: a program, its links, its configuration"   # (pkgtwo's +COMMENT)
    # (its +REQUIRED_BY, a line alone: the command typed names the file too)
    if grep -aq '^pkgtwo-1\.0'"$(printf '\r')"'\{0,1\}$' "$log"; then
        echo "ok    pkgsrc's registry: pkgone's +REQUIRED_BY names pkgtwo-1.0"
    else
        bad "pkgsrc's registry: pkgone's +REQUIRED_BY names pkgtwo-1.0"
    fi
    reject "pkgdb-gone-0"                              # the records gone with them
    expect "pkgadd     2.0      pkgsrc, by pkg_add"    # pkg_add's, listed
    expect "pkg: pkgadd removed"                       # and removed
    expect "by-pkg-add"                                # (its file, there before)
    # (pkgone kept when pkgtwo went: its record's mark taken away)
    if grep -aq "^A test of pkgsrc's packages: a library"'\('"$(printf '\r')"'\)\{0,1\}$' "$log"; then
        echo "ok    pkgsrc's registry: pkgone not removed with pkgtwo, its automatic=yes taken away"
    else
        bad "pkgsrc's registry: pkgone not removed with pkgtwo, its automatic=yes taken away"
    fi
    expect "pkgadd-hello-42"                           # pkg_add's pkghello's file, after pkg's
    reject "pkghello   0.1"                            # ... pkghello reinstalled: not listed
    reject "pkgadd-gone-0"
    expect "pkg: pkgtwo removed"
    expect "pkg: pkgone removed"
    expect "pkgtwo-42"                                 # changed: it stays
    reject "a-file-whose-path"                         # its folder gone with it
    reject "libone.so.1.0"
    expect "pkg: pkgnewer 1.0 needs MyNOS 99.1.2 or later (this is "   # a newer MyNOS's
    expect "newer-1"
    reject "pkg: pkgnewer needs pkgsvc"                # nothing installed for it
    expect "pkg: pkgolder 1.0 is native code for MyNOS 0.9, which MyNOS"   # an older one's
    expect "older-1"
    expect "; for MyNOS 98.0, does not run here: pkg upgrade"   # list -i, back here
    expect ", does not run here: pkg upgrade"
    expect "/98/index-98.0.json)"   # the generation's index
    expect "pkg: windtree: its bytecode again"         # optimized before the upgrade
    expect "pkg: windtree: not native this time (no native compiler here"
    expect "pkg: every installed package is the index's"   # upgraded: nothing left to do
    expect "pkg: pkghello: 1.10 stays: the index has 1.0, an older one"
    expect "pkghello   1.10     native (the index has 1.0)"
    expect "pkg: pkguser needs pkgsvc"                 # a service, needed...
    expect "pkg: pkgsvc: service pkgsvc started (and at each boot)"
    expect "pkguser: installing pkguser 1.0 in /usr/local/pkg/pkguser (before: )"
    expect "pkgsvc: running (pid "                     # ... its script's restart
    expect "needed by: pkguser (installed for that"
    expect "pkg: pkgsvc is needed by pkguser: not removed"
    expect "init: restarting /usr/local/pkg/pkgsvc/bin/pkgsvc --serve pkgsvc"
    expect "pkgsvc       running  on "                    # service
    expect "pkgsvc: stopped"
    expect "fatfs: an essential service of the system: it can be restarted, not stopped"
    expect "netd: a driver: turned on or off at boot only (service on|off)"
    expect "init: iwmd: off at boot (/etc/services)"      # managing the services
    expect "at boot    off (by default on)"
    expect "rtcd: at boot off"
    expect "rtcd: at boot on (its default)"
    expect "fatfs: at boot on (its default)"              # (essential: always)
    expect "httpd: stopped"
    expect "httpd: running (pid "                         # its port waited for
    expect "kind       a service, essential"              # logd
    expect "svclog| httpd: serving /var/www on port 80"   # its output, by logd
    expect "nosuch: no such service"
    expect "pkguser: removing pkguser 1.0"
    expect "pkg: pkgsvc: no package needs it now"
    expect "pkg: pkgsvc removed"
    expect "kill: pkgsvc: not a pid, nor a service's name"   # its process gone
    expect "pkg: js is provided by pkgjs now"          # a provider installed
    expect "pkgjs      in use               a package"
    expect "jsd        not in use           the system's"
    expect "jshold: first 42"
    expect "pkg: js is in use (open pages would lose their scripts): provided by jsd from the next boot"
    expect "jsd        from the next boot   the system's, chosen by hand"
    expect "provides: js (in use)"
    expect "jsd        in use               the system's, chosen by hand"   # service restart
    expect "init: js: pkgjs passed over: it keeps ending"
    expect "init: js: provided by jsd"
    expect "removed-js-0"
    expect "init: js: pkgjsends passed over: it ended at once: exit code 3"
    expect "init: js: pkgjsother passed over: it does not say what it speaks (js/1)"
    expect "pkg: js: pkgjsother does not work here (log says why): still provided by jsd"
    expect "pkg: pkgnet does not provide display: display: not a service that a package may provide"
    expect "registry: name js is kept"                 # not for any program
    expect "kept-1"
    expect "pkg: utils $(pkg_version utils) installed (its bytecode): grep wc head tail sort uniq find du hexdump tree clip stat ln chmod top htop"
    expect "1:alpha"                                  # sort | head | grep
    expect "1267650600228229401496703205376"          # calc
    expect "1/2 = 0.5"
    expect "calc       1.0      installed    A calculator"   # pkg list -c
    expect "422550200076076467165567735125.3333333333…"   # basic -e
    expect "echo: from basic"                          # ASK$, through llmd
    expect "fetched TRUE"                              # HTTP$, --allow
    expect "Not allowed: 10.0.2.2"                     # HTTP$, not allowed
    expect "basic examples: "                          # basic --test...
    reject "FAIL doc/decisions/basic.md"               # ...each example
    reject "FAIL /usr/local/pkg/basic/tests"
    reject "FAIL /usr/local/pkg/basic/manual"
    expect ", 0 failed, "
    # the manual's index (appendix F) as the manual makes it (on the
    # host, where python3 is: not in the containers)
    if command -v python3 >/dev/null 2>&1; then
        if python3 tools/basic-index.py --check >/dev/null; then
            echo "ok    basic: the manual's index is the manual's (tools/basic-index.py)"
        else
            echo "FAIL  basic: the manual's index is not the manual's: run tools/basic-index.py"; fail=1
        fi
    fi
    expect "script-ran"                               # #!/bin/sh.byte
    expect "Passed: 406, Failed: 0"                   # zmachine, Czech
    expect "717897987691852588770249"                 # scheme
    expect "Purpose Installs packages: demos"         # man
    expect "Directions: north, south"                 # minotaur
    expect "%  /mnt/disk0"                                 # df: the disk, whole
    expect "clip-ok"                                  # clip, the clipboard service
    # top's processors (mynos-vva4), with one kept busy: one processor's
    # worth in all, on one or two of them (the kernel has one ready queue:
    # a loop preempted may go on on another processor within top's 3 s:
    # 34% and 67% once on AArch64, 83% and 17% on x86-64): the four
    # together 85-115%, two of them below 10% (where there are several:
    # x86-64, AArch64)
    case ${ARCH:-i386} in
    x86_64|aarch64)
        cpus=$(grep -aoE '^CPU0 [0-9]+%(  CPU[0-9]+ [0-9]+%)+' "$log" | tail -n 1)
        echo "      top: $cpus"
        if [ -n "$cpus" ] && echo "$cpus" | tr -s ' ' '\n' | grep -E '^[0-9]+%$' | tr -d % |
               awk '{ sum += $1 } $1 < 10 { low++ } END { exit !(NR == 4 && low >= 2 && sum >= 85 && sum <= 115) }'; then
            echo "ok    top: one processor's worth busy (on one or two), the others low"
        else
            bad "top: one processor's worth busy (on one or two), the others low"
        fi ;;
    esac
    expect "  PID  PPID  %CPU    MEM  THR  FLT/s  NAME"  # htop's table
    expect "Processes:"                               # its header
    expect "\`- "                                     # its tree
    expect "htop: the processes at work, as top"      # its help
    expect "htop-0"                                   # q, and its status
    expect "      since boot "                        # ps -f: page faults counted
    expect "mapcat: /home/user/czech.z5: the same (13312 bytes, 4 pages)"  # the external pager
    expect "mapcat: /share/AUTOEXEC.BAT: the same (59 bytes, 1 pages)"
    expect "mapcat: 64 pages of memory: the same (swap:"  # past the budget, through the swap
    expect "mapcat: /home/user/mw.txt: written through the mapping"
    expect "mapcat: /home/user/mw.txt: changed in memory, not in the file"
    expect "HOWDY file to map"                          # the file, changed by the shared one
    expect "0 mappings, "                                # mapcat -s: all unmapped
    of f
    expect "stdio: mmap MAP_SHARED: the change written to the file ok"  # C's mmap of a file
    of g
    expect "pkg: gavml $(pkg_version gavml) installed"                 # GavML (GAV)...
    expect "gavml.byte: no graphical session"         # ... its pictures read first
    expect "pkg: ariadne $ariadne_version installed"                # Ariadne, a package
    expect "ariadne: imaged: all checks passed"        # pictures: imaged, from Ariadne
    expect "ariadne: compd: all checks passed"         # compression: compd, from Ariadne
    expect "ariadne: fontd: all checks passed"         # fonts: fontd, from Ariadne
    expect "ariadne: jsd: all checks passed"           # JavaScript: jsd, from Ariadne
    expect "ariadne: media: all checks passed"         # <audio>: mediad, from Ariadne
    # Orpheus, the media player (mynos-gyzz.9): a package, its --check
    # through mediad: a video's format, its first picture in the ring, its end
    expect "pkg: orpheus $(pkg_version orpheus) installed"
    expect "orpheus: video-vp9.webm: opus 48000 Hz, 2 channels, 1.01 s"
    expect "orpheus: video vp9 160x120"
    expect "orpheus: a picture shown (160x120)"
    expect "orpheus: ended at 1.0 s"
    expect "orpheus: tone-740.flac: flac 44100 Hz, 2 channels, 0.50 s"
    # Orpheus 4: the spectrum heard (media/1 spectrum): 740 Hz in band 15
    expect "orpheus: spectrum: the loudest band 15 of 32"
    expect "orpheus: ended at 0.5 s"
    # tags (Orpheus 2): each format's title, artist, album (UTF-16 in
    # ID3v2.3, UTF-8 elsewhere), and Orpheus's, through media/1's tags
    expect "orpheus: Orfeo ed Euridice by Gluck à Vienne, from Opere"
    for f in mp3 ogg flac mp4 webm wav; do
    expect "tags: $f: Orfeo ed Euridice / Gluck à Vienne / Opere"
    done
    # media (mynos-gyzz.2): mediad answers, and decodes each file to its
    # length and its tone, sound card or not (mediatool, the same code)
    expect "play: mediad describes media/1 as media.ml does"
    expect "play: mediad answers canPlayType"
    expect "play: mediad seeks"
    expect_media "mp3 mp3 44100 Hz 2 ch, duration 22050, decoded 22050" 500
    expect_media "ogg vorbis 44100 Hz 2 ch, duration 22050, decoded 22050" 560
    expect_media "ogg opus 48000 Hz 2 ch, duration 24000, decoded 24000" 620
    expect_media "flac flac 44100 Hz 2 ch, duration 22050, decoded 22050" 740
    expect_media "mp4 aac 44100 Hz 2 ch, duration 22050, decoded 22050" 800
    expect_media "webm opus 48000 Hz 2 ch, duration 24384, decoded 24000" 1000
    # encode (mynos-103v): MP3 made by mediad, a variable and a constant bit
    # rate, of the length and the tone they had; its tags; a rate refused
    expect_media "mp3 mp3 44100 Hz 2 ch, duration 17640, decoded 17640" 880
    expect "tags: mp3: È così: €5 / Euterpe / Prove"
    expect "encode: /tmp/cbr.mp3: 0.4 s, "
    expect "encode: not one of MP3's bit rates at this rate"
    # a live stream (A3): an Ogg chain played through its three links
    expect_media "ogg vorbis 44100 Hz 2 ch, duration -1, decoded 66240" 550
    # Web Audio's engine (A4): its graphs checked in MyNOS (watest)
    expect "watest: all 8 checks passed"
    # video (V1): VP9, VP8, AV1 and H.264 (MP4, reordered) decoded, each run of colour at its time
    # (mediatool); mediad shows a video's pictures in step with its sound
    # (vtest: through a ring, as Ariadne's)
    expect "video: vp9 160x120: red@0ms green@250ms blue@500ms white@750ms"
    expect "video: vp8 160x120: red@0ms green@250ms blue@500ms white@750ms"
    expect "video: av1 160x120: red@0ms green@250ms blue@500ms white@750ms"
    expect "video: h264 160x120: red@0ms green@250ms blue@500ms white@750ms"
    # decode/1 (mynos-rawl), through vdectest: a session in I420, one in
    # NV12 whose pictures are openh264's; an error mid-stream, then a
    # silence, each taken over by openh264 with the packets since the key
    # frame; the video's colours at their times each time (its line 4 times:
    # mediatool's own, then through vdectest, after its error, after its
    # silence)
    # mediad's hw_video (mynos-gyzz.30): none before vdectest, then its
    # caps (Ariadne's mediaCapabilities: powerEfficient, smooth)
    expect "vtest: hw none"
    expect "vtest: hw h264 4096x2304 profiles 7 rate 0"
    # gputop (mynos-64qu): no GPU, then vdectest's engine, which nobody uses
    expect "No GPU that MyNOS drives here"
    expect "H.264 video  ready             -  vdectest"
    expect "No program is using it now."
    expect "mediad: H.264 160x120 on vdectest (I420 pictures, 4 slots)"
    expect "mediad: H.264 160x120 on vdectest (NV12 pictures, 4 slots)"
    expect "pictures the same as openh264's"
    expect "mediad: vdectest failed (vdectest: a failure, as asked (--fail-after)): H.264 in software from here, the packets since the key frame again"
    expect "mediad: vdectest failed (vdectest: no answer in 2000 ms): H.264 in software from here, the packets since the key frame again"
    n=$(grep -acF "video: h264 160x120: red@0ms green@250ms blue@500ms white@750ms" "$log" || true)
    if [ "$n" -ge 4 ]; then echo "ok    the H.264 video's colours at their times through decode/1, its failures too ($n times)"
    else bad "the H.264 video's colours at their times through decode/1, its failures too ($n times of 4)"; fi
    grep -aE '^check: ' "$log" | tr -d '\r' | sed 's/^/note  /'
    # a fragmented MP4 file (MSE's kind) played as a file: through mse.c
    expect "mp4 - 1000 Hz 2 ch, duration 1166, decoded 0, tone 0 Hz"
    # Media Source Extensions (V2): each stream appended to a SourceBuffer
    # (mse.c), its ranges, then played from the track buffers
    expect "mse: mse-vp9.webm: tracks v,1,und,160,120; buffered 0.000-1.000; v 12 frames (2 key)"
    expect "mse: mse-opus.webm: tracks a,1,und,0,0; buffered 0.000-1.008; a 51 frames (51 key)"
    expect "mse: mse-h264.mp4: tracks v,1,und,160,120; buffered 0.167-1.167; v 12 frames (3 key)"
    expect "mse: mse-aac.mp4: tracks a,1,und,0,0; buffered 0.000-1.021; a 48 frames (48 key)"
    expect "mse: mse-av1.mp4: tracks v,1,und,160,120; buffered 0.000-1.000; v 12 frames (3 key)"
    expect "mse: sound: opus 48000 Hz, 1020 ms"
    expect "mse: sound: aac 48000 Hz, 1002 ms"
    expect "video: h264 160x120: red@166ms green@416ms blue@666ms white@916ms"
    expect "mse: SourceBuffer 2, removed from 0.5 s on: 0.000-0.512"
    expect "mse: SourceBuffers removed while played: sound ended, video ended"
    expect "vtest: a picture before play"             # (paused, its first picture shown)
    expect "vtest: the picture kept in a new ring"    # (paused, a ring of a resized box)
    expect "vtest: in step"
    expect "vtest: in step, 100 ms ahead"             # (a display far away)
    # (its times, to compare when it fails one day)
    grep -aE '^vtest: (play answered|[0-9]+ shown)' "$log" | tr -d '\r' | sed 's/^/note  /'
    if command -v pulseaudio >/dev/null 2>&1 && [ "${ARCH:-i386}" != i386 ]; then
        of h
        expect "record-check: ok (virtio)"
        [ "${ARCH:-i386}" != x86_64 ] || expect "record-check: ok (hda)"   # (HD Audio's microphone, mynos-y4eq)
    fi
    if wgnet_ok; then                                 # the MyNOS network (lane k)
        of k
        expect "wg-join: ok   net join: an address"
        expect "wg-join: ok   b pings qemu by its name, through the hub"
        expect "wg-join: ok   ipc import b fatfs: b/fatfs here"
        expect "wg-join: ok   a week behind: the hub takes the handshake once the clock is right"
        expect "wg-join: ok   net leave"
        expect "wg-join: done 0 failed"
    fi
    if sshfs_ok; then                                 # sshfs from the host (lane k)
        of k
        expect "sshfs: ok   sshfs mounts /home/user"
        expect "sshfs: ok   truncate -s 3"
        expect "sshfs: ok   rename over a file (an editor's save)"
        expect "sshfs: ok   a megabyte copied and read back"
        expect "sshfs: ok   mounted again: big.bin the same"
        expect "sshfs: done 0 failed"
    fi
    if [ -f tests/emu/emu.img ]; then                 # the Game Boy's link cable, two machines (lane k)
        of k
        expect "gblink2: clock: got 0x99 from the other machine (0x99)  ok"
        expect "gblink2: answer: got 0x42 from the other machine (0x42)  ok"
    fi
    if pkgssh_ok; then                                # pkg over SSH (lane k)
        of k
        grep -aE '^pkgssh: (FAIL|\(boot\))' "$log" | sed 's/^/note  /' || true     # (why, if it says)
        expect "pkgssh: ok   sshd answers"
        expect "pkgssh: ok   a line begun while a program runs reaches sh"
        expect "pkgssh: ok   Ctrl-C through ssh: a handler of SIGINT ends its work"      # mynos-mirw
        expect "pkgssh: ok   Ctrl-C through ssh: one that ignores it goes on, a second at once ends it"
        expect "pkgssh: ok   Ctrl-C through ssh: the toplevel's phrase ends, then its read, and it stays"
        expect "pkgssh: ok   Ctrl-C through ssh: a program without a handler ends"
        expect "pkgssh: ok   pkg install nettools through ssh: its files written before the restarts"
        expect "pkgssh: ok   sshd answers after it (restarted at the end)"
        expect "pkgssh: ok   nettools whole: installed, its program and sshd's .rc"
        expect "pkgssh: ok   sshd answers after service restart sshd"
        expect "pkgssh: done 0 failed"
    fi
    if [ -n "$pc" ] || [ -n "$vsound" ]; then        # (a Pi's: none yet)
    if [ -n "$vsound" ]; then
        of h
        expect "soundd: virtio sound (stream 0 of"
    else
        of g
        expect "soundd: Sound Blaster 16 (DSP 4.05)"
    fi
    of g
    expect "play: soundd describes sound/1 as sound.ml does"
    expect "play: a stream's position follows the card"
    expect "play: mediad plays on the service of a pass"
    expect "ringtest: 19200 frames through a shared ring, played"
    played="WAV files (11025 and 44100 Hz), a shared ring (48000 Hz), a tone, MP3, Vorbis, Opus, FLAC, AAC and WebM files (mediad), a video's sound"
    [ "${ARCH:-i386}" = i386 ] || played="$played, and a page's Web Audio"
    if [ -n "$sound_ok" ]; then
        echo "ok    sound: $played, as the card played them"
    else
        bad "sound: $played, as the card played them"
    fi
    else of f; expect "soundd: no Sound Blaster at 0x220: no sound"; fi
    of f
    if [ -n "$httpd_private" ]; then
        echo "ok    httpd: serves /var/www, not its .env files"
    else
        bad "httpd: serves /var/www, not its .env files"
    fi
    if [ -n "$httpd_upload" ] && [ "$(grep -ac 'put-by-the-host' "$tmp/log7b")" -ge 2 ]; then
        echo "ok    httpd: receives files from the host (PUT, a form)"
    else
        bad "httpd: receives files from the host (PUT, a form)"
    fi
    if [ -n "$httpd_approvals" ]; then
        echo "ok    httpd: the agents' questions (/approvals): a key, a cookie, forms from here only"
    else
        bad "httpd: the agents' questions (/approvals): a key, a cookie, forms from here only"
    fi
    of h
    expect "Hello, reborn again, from MyNOS!"          # by an OCaml client too
    of e
    if [ -n "$trace_calls" ]; then
        echo "ok    trace: sh -> fatfs -> $disk_drv, nested calls"
    else
        bad "trace: sh -> fatfs -> $disk_drv, nested calls"
    fi
    if [ -n "$trace_json" ]; then
        echo "ok    trace: a Perfetto file"
    else
        bad "trace: a Perfetto file"
    fi
    if grep -aqx 'completed by tab' "$log7"; then
        echo "ok    sh: Tab completes a command"
    else
        bad "sh: Tab completes a command"
    fi
    if grep -aqx 'Hello from OCaml on MyNOS!' "$log7"; then
        echo "ok    sh: Tab completes a command with a dot (python3.13)"
    else
        bad "sh: Tab completes a command with a dot (python3.13)"
    fi
    if [ -n "$sh_saved" ] || [ ! -f tests/fat/fat16.img ]; then
        echo "ok    sh: variables, redirections, a pipe, on /home/user"
    else
        bad "sh: variables, redirections, a pipe, on /home/user"
    fi
    of f
    if [ -n "$log_shown" ]; then
        echo "ok    log: the kernel's log read inside MyNOS"
    else
        bad "log: the kernel's log read inside MyNOS"
    fi
    of h
    if [ -n "$edit_utf8" ] || [ ! -f tests/fat/fat16.img ]; then
        echo "ok    edit: accented letters typed, erased, saved (UTF-8)"
    else
        bad "edit: accented letters typed, erased, saved (UTF-8)"
    fi
    of e
    if [ -n "$edit_saved" ] || [ ! -f tests/fat/fat16.img ]; then
        echo "ok    edit (OCaml, Notty) saves a file on /home/user"
    else
        bad "edit (OCaml, Notty) saves a file on /home/user"
    fi
    if [ -n "$kilo_saved" ] || [ ! -f tests/fat/fat16.img ]; then
        echo "ok    kilo (terminal: VT100, raw mode) saves a file on /home/user"
    else
        bad "kilo (terminal: VT100, raw mode) saves a file on /home/user"
    fi
    if grep -aqx '/home/user/src' "$log7"; then
        echo "ok    cd: a program compiled and run in /home/user/src"
    else
        bad "cd: a program compiled and run in /home/user/src"
    fi
    if grep -aqx 'zzzzz' "$log7"; then
        echo "ok    compile links Str when the program names it"
    else
        bad "compile links Str when the program names it"
    fi
    if grep -aqx 'AAA' "$log7"; then
        echo "ok    a program compiled by ocamlc inside MyNOS runs"
    else
        bad "a program compiled by ocamlc inside MyNOS runs"
    fi
    if [ -n "$history_saved" ] || [ ! -f tests/fat/fat16.img ]; then
        echo "ok    the shell history is saved on /home/user"
    else
        bad "the shell history is saved on /home/user"
    fi
    expect "caffè perché a@b@"
    # VGA's text screen (the PC's): code page 437, the scrollback
    if [ -n "$pc" ]; then
    python3 - "$tmp/screen1" "$tmp/screen2" <<'PY' && echo "ok    console: UTF-8 shown in code page 437 (È, €: redrawn glyphs)" || { bad "console: UTF-8 shown in code page 437 (È, €: redrawn glyphs)"; }
import sys
s = open(sys.argv[1], "rb").read()
assert b"caff\x8a perch\x82 a@b@" in s, "è é"
assert b"\x9f cos\x8d: \xf95" in s, "È ì €"
PY
    python3 - "$tmp/screen2" <<'PY' && echo "ok    console: Shift+PgUp shows the scrollback" || { bad "console: Shift+PgUp shows the scrollback"; }
import re, sys
s = open(sys.argv[1], "rb").read()
assert re.search(rb"\[-\d+\]$", s[:80]), s[:80]
PY
    of c
    if [ -n "$nocom2" ]; then
        echo "ok    without COM2 (QEMU's window), the shell answers within seconds"
    else
        bad "without COM2 (QEMU's window), the shell answers within seconds"
    fi
    fi
    of d
    if [ -n "$gui_ok" ]; then
        echo "ok    gui: a session, windows of programs, a click, back to text"
    else
        bad "gui: a session, windows of programs, a click, back to text"
    fi
    expect "gui: displayd describes display/1 as display.ml does"
    of c
    expect "viewer: done 0 failed"                     # display/1's viewers, screenshot
    of b
    expect "ipctest: done 0 failed"                    # typed IPC between machines (ipcd)
    expect "sshfs: /home/user at /net/self"            # sshfs over its own sshd (mynos-ewyy.3)
    expect "sftp-42"                                  # written there, read here
    expect "unmounted-42"                             # sshfs -u: /net/self gone
    # confined (ns -p task: an agent's task's namespace; mynos-ewyy.4)
    expect "s3cret-42"                                 # a person said yes (secretsd)
    expect "sec-0"
    expect "secretsd: a login while a question waits: ok"
    expect "sec-1"                                     # then no
    expect "fence-0"                                   # a folder bound on a yes (agent-fence.md)
    expect "approvalsd: 4: an answer refused, from approve, started by "   # only a person's (mynos-tvlq)
    expect "self-1"
    expect "own-1"                                     # the person's no, after it
    expect "Long names work."
    expect "fsdirect: home/user/docs/A long file name.txt: ok"   # the proxy: that folder (mynos-ma7e)
    expect "fsdirect: etc/ipc/hello.txt: denied"                 # and nothing else of it
    expect "prj-0"                                     # its project
    expect "fsdirect: etc/secrets/x: denied"           # the disk's etc/secrets: secretsd's
    expect "fsdirect: home/user/proj/../../../etc/secrets/x: denied"
    expect "fsdirect: home/user/proj/in.txt: ok"
    expect "fsdirect: home/user/proj/new.txt: ok"      # written there
    expect "fsdirect: etc/new.conf: read_only"         # /etc read-only for it
    expect "fsdirect: home/user/ipctest.byte: denied"  # outside its project
    if grep -aqE "fsdirect: args of self: [1-9][0-9]* bytes" "$log"; then echo "ok    fsdirect: a confined program's own arguments (mynos-7wqy.9)"
    else bad "fsdirect: a confined program's own arguments (mynos-7wqy.9)"; fi
    expect "fsdirect: args of 1: denied"               # not init's, outside its namespace
    expect "fsmap: /home/user/proj/in.txt: read ok ok, write ok ok"    # through pagerd: the same
    expect "fsmap: /home/user/ipctest.byte: read ok ok, write ok ok"   # (not confined, held mapped)
    expect "fsmap: /home/user/ipctest.byte: read denied denied, write denied denied"
    expect "fsmap: /home/user/proj/../ipctest.byte: read denied denied, write denied denied"
    expect "fsmap: /home/user/nettools.byte: read ok ok, write ok ok"  # not confined
    expect "hello, ipc!"                               # an import mounted (mynos-ewyy.5)
    expect "net-ls-0"                                  # /net/self: disk and tmp
    expect "svc-entries-2"                             # /svc/mount: schema.json, list (svcfs, mynos-ewyy.6)
    expect "0                -  list"                             # a stat does not run a request (find / stuck once)
    expect "svc-self-42"                               # svcfs not among its folders (it asked itself)
    expect '"mount/1"'                                 # its description, JSON
    expect "resolve /net/self/disk/etc/ipc/hello.txt: self/$fs"   # in a recording (mynos-ewyy.8; a mark is cut at the kernel's event size)
    expect_count() { [ "$(grep -acF -- "$1" "$log")" -ge "$2" ]; }
    if expect_count "fsdirect: etc/secrets/x: denied" 2; then echo "ok    fsdirect: unconfined too, etc/secrets refused by the disk's service (secretsd's)"
    else bad "fsdirect: unconfined too, etc/secrets refused by the disk's service (secretsd's)"; fi
    expect "fsdirect: no disk"                         # confined (mynos-belk)
    expect "fsdirect: the disk's sectors: denied"      # and by the driver (mynos-bn4n)
    # nor to a user's program that is not confined, an administrator's neither
    # (mynos-t6ra.2); with sudo they are read: tests/users/doors.py (lane l)
    if expect_count "fsdirect: the disk's sectors: denied" 2; then echo "ok    fsdirect: the disk's sectors: refused to all but the system"
    else bad "fsdirect: the disk's sectors: refused to all but the system"; fi
    # what a fence has, and what it has not (mynos-belk)
    for i in mount pager net tmpfs $fs console approvals; do expect "fence: try: $i: name yes, port yes"; done
    for i in power supervisor clipboard display keys; do expect "fence: try: $i: name no, port no"; done
    expect "fence: try: a signal outside: no"
    expect "fence: try: a signal to itself: yes"
    expect "fence: try: the kernel's recorder: no"
    expect "fence: offline: net: name no, port no"
    expect "fence: offline: tmpfs: name yes, port yes"
    expect "fence: added: clipboard: name yes, port yes"        # /etc/fences
    expect "fence: added: supervisor: name no, port no"
    expect "fence: nested: net: name no, port no"
    expect "wider-1"
    expect "registry: clipboard: not for namespace "        # said in the log
    expect "upper-1"                                   # /etc/SECRETS: the same folder (mynos-5nvd)
    # (names in capitals: the same files on FAT; on ext2 others, not there,
    # and the project's folder is not theirs)
    capitals=denied other=ok; [ -z "${EXT2DISK:-}" ] || { capitals=not_found other=denied; }
    expect "fsdirect: ETC/Secrets/x: $capitals"
    expect "fsdirect: etc/SECRETS/x: $capitals"        # confined
    expect "fsdirect: Home/User/PROJ/in.txt: $other"   # confined: its project, in capitals
    expect "fsdirect: etc -> etc2: denied"             # the folder above keeps its name
    expect "fsdirect: etc2/secrets/x: not_found"
    expect "fsdirect: /ETC/ -> etc3: $capitals"
    # WireGuard (sec_wg): netd's wg0 and tools/wg-peer.py
    of c
    expect "wg: wg pubkey: Python's public key"         # X25519 in nettools
    expect "wg: wg genkey | wg pubkey: a key"
    expect "wg: wg: line 4: [Interface] has no ListenPorts"   # a bad configuration, its line
    expect "wg: netd: wg0 up, 10.77.0.2/24"
    expect "wg: wg-peer: cookie reply sent"            # a responder under load
    expect "wg: wg-peer: initiation with the cookie (mac2 ok)"
    expect "wg: wg-peer: handshake 1: MyNOS initiated, responded"
    expect "wg: reply from 10.77.0.1: time"            # MyNOS's ping, through wg0
    expect "wg: wg-peer: DNS question from 10.77.0.2 answered"   # UDP through wg0
    expect "wg: wg-peer: echo reply 1 from 10.77.0.2"  # the peer's ping, MyNOS's keys
    expect "wg: wg-peer: handshake 2: we initiated, MyNOS responded"
    expect "wg: wg-peer: echo reply 2 from 10.77.0.2"  # the new keys, MyNOS the responder
    expect "wg:   latest handshake: "                  # wg show
    expect "wg: 10.77.0.1: timeout"                    # wg down: no tunnel
    reject "wg: wg-peer: data: refused"
    reject "wg: wg-peer: initiation: bad"
    of h
    expect "ipcpair: ok fixed addresses (/etc/address)" # netd without DHCP
    expect "ipcpair: ok heard"                         # ipcd's announcement heard
    expect "ipcpair: ok refused until trusted"         # before the other trusts this one
    expect "ipcpair: ok the same code on both"         # ipc trust's code
    expect "ipcpair: ok a's disk at /net/a/disk by itself"   # announced exports (mynos-5igf)
    expect "ipcpair: done 0 failed"                    # the calls, through sshd's user ipc
    expect "ipcwho: done 0 failed"                     # who calls, through the bridge (phase 3)
    expect "ipctrace: done 0 failed"                   # two machines recorded together (Tracing)
    if grep -aqE 'ipctrace: recording: /home/user/m\.trace \(b [0-9]+ events, a [0-9]+ events; [1-9][0-9]* messages' "$log"; then
        echo "ok    ipctrace: trace -m a, the machines joined by their messages"
    else
        bad "ipctrace: trace -m a, the machines joined by their messages"
    fi
    expect "ipctrace: /home/user/m.json: open it in ui.perfetto.dev" # for Perfetto
    expect "ipctrace: == a: "                          # trace calls: A's part, placed
    expect "ipcproof: the board is empty"              # a new link's first call, before its proof
    expect "ipcunimport: ok a/whoami taken back"       # ipc unimport (mynos-txii)
    expect "ipcunimport: ok imported again"
    # the same task in three ways, measured (mynos-hhmr.14), and a model
    # that coordinates (mynos-hhmr.15)
    expect "ipcagents: agentbench: delegate, 4 parts"
    expect "ipcagents: agentbench: contract, 4 parts"
    expect "ipcagents: agentbench: board, 4 parts"
    expect "ipcagents: agentbench: model, 1 parts"
    # the first line matching PATTERN after the Nth "agentbench: WAY," one
    bench_line() {
        awk -v way="ipcagents: agentbench: $1," -v n="$2" -v pat="$3" \
            'index($0, way) == 1 { k++ } k == n && $0 ~ pat { print; exit }' "$log"
    }
    okif() { if [ -n "$1" ]; then echo "ok    $2"; else bad "$2"; fi; }
    of h
    okif "$([ "$(grep -ac 'ipcagents: agentbench: 4 done, 0 failed' "$log")" -ge 5 ] && echo y)" \
        "ipcagents: every part done in each way, and when A's agent fell"
    okif "$(bench_line delegate 1 '4 done, 0 failed, in [0-9.]+ s; a 2, b 2')" \
        "ipcagents: delegation, two parts on each machine"
    okif "$(bench_line contract 1 '4 done, 0 failed, in [0-9.]+ s; a 2, b 2')" \
        "ipcagents: the contract net spreads parts called for together"
    okif "$([ "$(grep -ac 'ipcagents: == measures: ' "$log")" -ge 6 ] &&
            grep -aqE 'ipcagents: between the machines: [1-9][0-9]* messages, [1-9][0-9]* bytes' "$log" &&
            grep -aqE 'ipcagents: a: [1-9][0-9]* task\(s\) \([1-9]' "$log" && echo y)" \
        "ipcagents: trace measure, the tasks on both machines and the messages between them"
    # the cached tokens counted and priced apart (mynos-xz8z): a part's two
    # model calls, 38 tokens each, 20 of them cached (written by the first,
    # read by the second); 4 x (355 + 240) millionths
    okif "$(bench_line delegate 1 '^ipcagents: tasks: 4 \(4 done\).* 304 tokens \(of them in the cache: 80 read, 80 written\), cost 0\.00238$')" \
        "ipcagents: the cached tokens counted and priced apart, from the model to trace measure"
    # what a task's every model call carries before the conversation:
    # 15395 bytes with net's tools, about 7700 without (mynos-xz8z)
    okif "$(grep -aE 'ipcagents: agentd: task [0-9]+: context [0-9]{1,4} bytes' "$log")" \
        "ipcagents: a task's context without the typed services' tools (under 10000 bytes)"
    okif "$(bench_line delegate 2 'handed to here instead')" \
        "ipcagents: delegation gives a fallen machine's parts to another"
    okif "$(bench_line model 1 '1 done, 0 failed')" \
        "ipcagents: a model hands parts on without waiting, then has their results"
    # (at once: on each machine its two parts overlap, busy for less than
    # 3/4 of their sum; not the whole time, which the suite's load stretches)
    okif "$(bench_line model 1 '^ipcagents: a: 2 task' |
            sed -E 's/.* ([0-9.]+) s of tasks.* busy ([0-9.]+) s.*/\1 \2/' |
            awk '{ if ($2 + 0 < 0.75 * $1) print "y" }')" \
        "ipcagents: the model's parts ran at once, two on each machine"
    expect "ipcwin: ok peek refused"                   # display exported for windows only
    expect "ipcwin: ok window"                         # B's window, on A's screen
    expect "ipcwin: ok seen c03020"                    #   seen there, red
    expect "ipcwin: ok key"                            #   A's key reached B's program
    expect "ipcwin: ok seen 20c030"                    #   B's green square, only what changed sent
    expect "ipcwin: ok gone"                           #   closed when B's program ended
    of c
    expect "press: done 0 failed"                      # no program types as the person
    expect "rfbtest: done 0 failed"                    # vncd, an RFB client on the host
    expect "rfbtest-ws: done 0 failed"                 # the same through httpd's WebSocket
    of i
    expect "graphics: all checks passed"
    expect "vlayer: no layer: no video layers here"     # (QEMU: no display controller for them)
    expect "typed-in-text"                             # Text saved a file
    expect "hello.byte"                                # Studio built and ran hello.ml
    expect "keys: size 340x110"                        # a grip dragged
    expect "keys: size 1022x720"                       # maximized
    expect "keys: down x, held ESC[C x"                # two keys held at once
    expect "keys: up x, held ESC[C"
    expect "keys: up ESC[C, held"
    expect "keys: up q, held"
    of c
    if [ -n "$pc" ]; then
        expect "ata: disk of 32768 sectors"            # the PC's own devices
        expect "netd: NE2000 at 0x300"
        for v in "$pc_net:netd on an NE2000, httpd reached by the host" \
                 "$e1k_same:netd on an Intel 82574L: 3 MB fetched and given back, the same" \
                 "$e1k_cable:the 82574L's cable out and in again: 3 MB more, the same" "$pc_off:shutdown turns the machine off" \
                 "$pc_disk:a file written just before the shutdown, read by the host; the file system whole"; do
            if [ "${v%%:*}" = yes ]; then echo "ok    PC devices: ${v#*:}"; else bad "PC devices: ${v#*:}"; fi
        done
    fi
    expect "vblkd: virtio disk, 32768 sectors"
    expect "netd: virtio card, IRQ"
    expect "consoled: virtio keyboard, IRQ"
    expect "virtio GPU, no PS/2 mouse, virtio tablet"
    if [ -n "$virtio_gui" ]; then
        echo "ok    virtio: the graphical session on a virtio GPU, a click of a virtio tablet"
    else
        bad "virtio: the graphical session on a virtio GPU, a click of a virtio tablet"
    fi
    if [ -n "$virtio_net" ]; then
        echo "ok    virtio: netd on a virtio card, httpd reached by the host"
    else
        bad "virtio: netd on a virtio card, httpd reached by the host"
    fi
    if [ -n "$virtio_disk" ]; then
        echo "ok    virtio: a file written on a virtio disk, read by the host"
    else
        bad "virtio: a file written on a virtio disk, read by the host"
    fi
    if [ "${ARCH:-i386}" != aarch64 ]; then
        if [ -n "$sound_restart" ]; then
            echo "ok    virtio: the machine restarted twice while it played: soundd plays on"
        else
            bad "virtio: the machine restarted twice while it played: soundd plays on"
        fi
    fi
    of d
    if [ -n "$files_ok" ]; then
        echo "ok    files: a file copied between services, a folder made; Ctrl-C and line editing in a terminal"
    else
        bad "files: a file copied between services, a folder made; Ctrl-C and line editing in a terminal"
    fi
    of i
    if [ -n "$pkgsearch_ok" ]; then
        echo "ok    gui: the Packages window's search found windtree, Install installed it"
    else
        bad "gui: the Packages window's search found windtree, Install installed it"
    fi
    if [ -n "$ws_keys_ok" ]; then
        echo "ok    gui: workspaces by the keys, Ctrl+Alt+arrows, with Shift the window along"
    else
        bad "gui: workspaces by the keys, Ctrl+Alt+arrows, with Shift the window along"
    fi
    if [ -n "$pkgwin_ok" ]; then
        echo "ok    gui: the Packages window read the index through pkg"
    else
        bad "gui: the Packages window read the index through pkg"
    fi
    of d
    if [ -n "$gui_hangup" ]; then
        echo "ok    gui: a terminal closed ends its sh (a hang-up)"
    else
        bad "gui: a terminal closed ends its sh (a hang-up)"
    fi
    expect "init: shutdown asked by pid"
    if [ -n "$powered_off" ]; then
        echo "ok    shutdown: init turned the machine off (ACPI)"
    else
        bad "shutdown: init turned the machine off (ACPI)"
    fi
    of c
    if [ -n "$reboots_ok" ]; then
        echo "ok    shutdown -r twice, reboot: four boots reach the shell"
    else
        bad "shutdown -r twice, reboot: four boots reach the shell"
    fi
    of i
    if [ -n "$saver_ok" ]; then
        echo "ok    screensaver: the Labyrinth, the screen off, back with the mouse or a key"
    else
        bad "screensaver: the Labyrinth, the screen off, back with the mouse or a key"
    fi
    if [ -n "$bgsession_ok" ]; then
        echo "ok    a session sh does not wait for (gui &): it ends when asked, displayd and sh answer after it"
    else
        bad "a session sh does not wait for (gui &): it ends when asked, displayd and sh answer after it"
    fi
    if [ -n "$filewin_ok" ]; then
        echo "ok    Files: folders copied from a window to another, deleted; what the clipboard keeps"
    else
        bad "Files: folders copied from a window to another, deleted; what the clipboard keeps"
    fi
    of c
    if [ -n "$jobs_ok" ]; then
        echo "ok    sh: Ctrl-Z, fg, bg, Ctrl-C: a program, the toplevel, a script"
    else
        bad "sh: Ctrl-Z, fg, bg, Ctrl-C: a program, the toplevel, a script"
    fi
    if [ -n "$script_ok" ]; then
        echo "ok    sh: scripts, as dash runs them; constructs at the prompt"
    else
        bad "sh: scripts, as dash runs them; constructs at the prompt"
    fi
    if [ -n "$rebooted" ]; then
        echo "ok    shutdown -r: init restarted the machine"
    else
        bad "shutdown -r: init restarted the machine"
    fi
    of d
    expect "gui: the graphical session ended"
    expect "text-ok"
    expect "term-ok"
    expect "ahead-ok"           # typed in the Terminal window while a program ran
    expect "sel-pick-ok"                              # a word selected, pasted
    expect "agentwin-ok"        # the agent window: the command allowed by its button ran
    of h
    expect "dal-seriale"
    expect "incollata-2"
    expect "still-seriale"
    if [ -n "$serial_same_sh" ]; then
        echo "ok    console: input from COM2 (a paste), the same shell goes on"
    else
        bad "console: input from COM2 (a paste), the same shell goes on"
    fi
    of f
    if [ "${ARCH:-i386}" = x86_64 ]; then    # the Python library (mynos-r0g0.1)
        expect "pymynos: ok    the library's own tests"
        expect "pymynos: ok    python/LICENSE is mynos-lib/COPYING.LIB, the same bytes"
        if grep -aq "^pymynos: skipped" "$log"; then grep -a "^pymynos: skipped" "$log" | sed 's/^pymynos: skipped: /skip  pymynos: /'
        else expect "pymynos: done, 0 failed"; grep -a "^pymynos: FAIL" "$log" | head -5 || true
             expect "pymynos: bridge: done, 0 failed"; grep -a "^pymynos: bridge: FAIL" "$log" | head -5 || true
             expect "guide: python.md: done, 0 failed"; grep -a "^guide: python.md: .*FAIL" "$log" | head -5 || true; fi
    fi
    if [ "${ARCH:-i386}" = x86_64 ]; then    # SDL 3 on the surface (mynos-7wqy.46)
        if grep -aq "^sdl3: skipped" "$log"; then grep -a "^sdl3: skipped" "$log" | sed 's/^sdl3: skipped: /skip  sdl3: /'
        else expect "sdl3: done, 0 failed"; grep -a "^sdl3: FAIL" "$log" | head -5 || true; fi
    fi
    expect "42-from-ocaml"
    expect "It does not compile"
    of e
    expect "but an expression was expected of type"
    if [ "$(grep -ac 'MyNOS sh. help' "$log7")" -ge 3 ] &&
       grep -aqx -- 'restarted' "$log7"; then
        echo "ok    init restarts sh after exit"
    else
        bad "init restarts sh after exit"
    fi
    if grep -aqx -- 'typed ahead' "$log7"; then
        echo "ok    console: a line begun while a program runs reaches sh"
    else
        bad "console: a line begun while a program runs reaches sh"
    fi
fi
if [ -f tests/console/echo.byte ] && [ -f services/console/consoled ]; then
    of b
    expect 'console: line 1: "hi"'
    expect 'console: line 2: "OK"'
    expect 'console: line 3: "from serial \195\169"'
    expect 'console: line 4: "xabcy"'
    expect 'console: line 5: "013"'
    expect "console: end of input after 5 lines"
fi
if [ -n "$raspi" ]; then
    of j
    expect "Initializing a Raspberry Pi's interrupt controllers... (BCM2836 and BCM2835) done."
    expect "sdhcid: SDSC card, 65536 sectors, as sd0, on the SDHOST"   # (a Pi 3's: mynos-b66o.3)
    expect "raspi-ok"
    if [ -n "$raspi_fb" ]; then echo "ok    raspi: the console drawn on a Raspberry Pi's framebuffer"
    else bad "raspi: the console drawn on a Raspberry Pi's framebuffer"; fi
    if [ -n "$raspi_gui" ]; then echo "ok    raspi: the graphical session on a Raspberry Pi's framebuffer"
    else bad "raspi: the graphical session on a Raspberry Pi's framebuffer"; fi
    if [ -n "$raspi_text" ]; then echo "ok    raspi: the console drawn again after the session"
    else bad "raspi: the console drawn again after the session"; fi
    if [ -n "$raspi_disk" ]; then echo "ok    raspi: a file written on an SD card's partition, read by the host"
    else bad "raspi: a file written on an SD card's partition, read by the host"; fi
    if [ -n "$raspi_off" ]; then echo "ok    raspi: turned off by the watchdog (QEMU ended)"
    else bad "raspi: turned off by the watchdog (QEMU ended)"; fi
    expect "RAM (MB): 0-448, 448 MB in all"   # (QEMU's VideoCore keeps 64 MB, as gpu_mem=64)
    expect "raspi3ap-ok"
    expect "usbd: port 1.1: a keyboard"        # (raspi3ap's DWC2, behind QEMU's hub)
    expect "dwc2keys-ok"
    for c in "fb:the console drawn on its framebuffer" "gui:the graphical session" \
             "text:the console drawn again after the session" \
             "disk:a file written on its SD card, read by the host" \
             "off:turned off by the watchdog (QEMU ended)"; do
        if [ -n "$(eval echo "\$raspi3ap_${c%%:*}")" ]; then echo "ok    raspi3ap (512 MB): ${c#*:}"
        else bad "raspi3ap (512 MB): ${c#*:}"; fi
    done
    expect "Initializing a Raspberry Pi's interrupt controllers... (GIC-400) done."
    expect "raspi4-ok"
    expect "sdhcid: SDSC card, 32768 sectors, as sd0, on the SDHCI"    # (QEMU's Pi 4: its Arasan)
    if [ -n "$raspi4_disk" ]; then echo "ok    raspi4: a file written on a Pi 4's SD card, read by the host"
    else bad "raspi4: a file written on a Pi 4's SD card, read by the host"; fi
    if [ -n "$raspi4_off" ]; then echo "ok    raspi4: turned off by the watchdog (QEMU ended)"
    else bad "raspi4: turned off by the watchdog (QEMU ended)"; fi
    expect "usbd: port 5: a hub, 8 ports"
    expect "usbd: port 5.1: a keyboard"
    expect "usbd: port 6: a mouse"
    expect "usbkeys-ok"
    of c
    expect "devd: uaudiod started for"                  # a USB speaker (mynos-7xhb)
    expect ": a speaker, 48000 Hz, 16 bits, 2 channels"
    expect "soundd: the sound goes to process"
    of j
    if [ -n "$usb_spoke" ]; then echo "ok    usb: a tone played through a USB speaker"
    else bad "usb: a tone played through a USB speaker"; fi
    of c
    expect "soundd: the sound goes to nowhere (no card) again"   # unplugged
    of j
    expect "devd: uaudiod stopped: its devices are gone"
    expect "devd: umsd started for 46f4:0001 at 3"     # a stick put in: its driver started
    expect "fatfs: fatfs-usb0 mounted at /mnt/usb0"   # a stick put in (mynos-ewyy.3)
    expect "stick-read-0"
    expect "fatfs: usb0 gone: /mnt/usb0 unmounted"     # and taken out
    expect "devd: umsd stopped: its devices are gone" # its driver too, 30 s after
    if [ -n "$usb_gui" ]; then echo "ok    usb: a USB mouse clicked the welcome window's Clock"
    else bad "usb: a USB mouse clicked the welcome window's Clock"; fi
fi
if [ "${ARCH:-i386}" != aarch64 ] && [ -f system/usbd ]; then     # OHCI (mynos-gnfg)
    of c
    expect "usbd: port 1.1: a full-speed device, handed to the companion"
    expect "usbd: port 2-1: a keyboard"
    expect "usbd: port 2-2: a mouse"
    expect "ohcikeys-ok"
    expect "fatfs: fatfs-usb0 mounted at /mnt/usb0"
    expect "ohci-stick-read-0"
fi
if [ "${ARCH:-i386}" != aarch64 ] && [ -f system/usbd ]; then     # UHCI (mynos-r9g1)
    of c
    for i in "usbd: port 2-1: a keyboard" "usbd: port 3-1: a hub" "usbd: port 3-1.2: a mouse" "usbd: port 2-2: low speed" "usbd: port 2-2: a keyboard" "usbd: port 4-1: full speed"; do
        if sed -n '/^usbd: UHCI/,/^uhci-stick-read/p' "$log" | grep -aqF "$i"; then echo "ok    UHCI: $i"; else bad "UHCI: $i"; fi
    done
    expect "uhcikeys-ok"
    expect "uhci-stick-read-0"
    expect "lowkeys"
fi
if [ -n "$pc" ] && [ -f system/usbd ]; then                       # hwsupport (mynos-ypwd)
    of c
    expect "hwsupport-host: "
    if grep -aq '^hwsupport-host: [0-9]* lines, 0 failed' "$log"; then echo "ok    hwsupport: the table on the host"
    else bad "hwsupport: the table on the host (tests/hwsupport: make test)"; fi
    expect "/share/hwsupport.txt: "
    expect "lines, no faults"
    if grep -aEq '^hwsupport: [0-9]+ supported, [0-9]+ partial, [0-9]+ unsupported \(1 not in the table\); [0-9]+ internal not shown' "$log"
    then echo "ok    hwsupport: the summary line (one device not in the table)"
    else bad "hwsupport: the summary line (one device not in the table)"; fi
    expect "1af4:1000  supported: Virtio network card"
    expect "1af4:1001  supported: Virtio block device"
    expect "driver: netd running"
    expect "driver: vblkd running"
    expect "1234:1111  supported: QEMU's standard VGA"
    expect "driver: displayd running"
    expect "8086:100e  unsupported: Intel 82540EM Gigabit (e1000)"
    expect "1b36:000d  supported: QEMU's xHCI controller"
    expect "driver: usbd running"
    expect "1b36:0005  unsupported (not in the table): Device of no class"
    expect "not in the table: report it, with its ids"
    expect "0627:0001  supported: "
    expect "partial: HD Audio controller"
    expect "supported: QEMU's HD Audio codec"
    expect "soundd drives it"
    expect "* displayd: "
    expect "* eth0: the card virtio, up"
    expect "* vblk0 (vblkd)"
    expect "8086:1237  internal: QEMU's i440FX host bridge"
    expect "hardware-window: the window: ok"                  # mynos-hb75
    expect "hardware-window: plugged in, no driver: ok"
    expect "hardware-window: plugged in, driven: ok"
    expect "hardware-window: taken out: ok"
    expect "hardware-window: the drivers: ok"
    [ "${ARCH:-i386}" = x86_64 ] && expect "supported: Power button (ACPI's fixed one)"
    expect "but: nosuchd: not a service of this system"
    expect "but: athd found nothing it drives: see service log athd"
fi
if [ -f system/usbd ] && grep -aq '^fakehub ' "$log"; then        # a hub's over-current (mynos-cp8r)
    of c
    if grep -aqE "^usbd: port [0-9.]+\.2: powered again" "$log" && grep -aq "^fakehub .* hub: port 2 powered again" "$log"
    then echo "ok    usbhub: a port's over-current over: powered again"
    else bad "usbhub: a port's over-current over: powered again"; fi
    if grep -aqE "^usbd: port [0-9.]+\.3: over-current again and again" "$log"
    then echo "ok    usbhub: a lasting over-current: the port off, tried every 30 s"
    else bad "usbhub: a lasting over-current: the port off, tried every 30 s"; fi
fi
if grep -aq '^eject-busy-' "$log"; then                           # a stick taken out safely (mynos-e35k.12)
    of c
    expect "usb0: busy: files are open there, by sh (pid "
    expect "eject-busy-1"
    expect "usb0 can be taken out"
    expect "eject-done-0"
    expect "eject-host: kept"                                     # all of it on the stick, still plugged in
    expect "no drives to take out"                                # nor mounted again by itself
    expect "eject-again-0"                                        # plugged in again
fi
if [ -f system/usbd ] && grep -aq '^fakehub3 ' "$log"; then       # a USB 3 hub (mynos-e35k.2)
    of c
    h3() { if grep -aqE "$2" "$log" && grep -aqE "$3" "$log"; then echo "ok    usbhub3: $1"; else bad "usbhub3: $1"; fi; }
    h3 "a USB 3 hub, told its depth" "^usbd: port [0-9]+: a USB 3 hub, 4 ports" "^fakehub3 .* hub3: depth 0"
    h3 "a device enabled by a reset, asked for its address" "^usbd: port [0-9]+\.1: no address" "^fakehub3 .* port 1: hot reset, enabled"
    h3 "an inactive link brought back by a warm reset" "^usbd: port [0-9]+\.2: no address" "^fakehub3 .* port 2: warm reset, enabled"
    h3 "a port's over-current over: powered again" "^usbd: port [0-9]+\.3: powered again" "^fakehub3 .* port 3 powered again"
    h3 "a device plugged in later" "^usbd: port [0-9]+\.4: no address" "^fakehub3 .* port 4: hot reset, enabled"
    if grep -aqE "^fakehub3 .*(refused|before the depth)" "$log"
    then bad "usbhub3: nothing asked that a USB 3 hub refuses"; else echo "ok    usbhub3: nothing asked that a USB 3 hub refuses"; fi
fi
if [ -f system/usbd ] && [ -x tests/usb/usbdev ]; then           # a script's device, borrowed (mynos-z9hq)
    for n in 1 ${pc:+2 3 4}; do
        of c
        expect "usbdev $n: interrupt OUT and back: 40 of 40 ok"
        expect "usbdev $n: done"
    done
    # the PC's or virt's two xHCIs both driven: the mouse on the first, the
    # script's device on the second, its place with the controller's number
    if grep -aqE "^usbdev-machine usbd: port [0-9]+: a mouse" "$log" &&
       grep -aqE "^usbdev-machine usbd: port 2-[0-9]+: full speed" "$log"
    then echo "ok    usbd: two xHCIs, a device on each"
    else bad "usbd: two xHCIs, a device on each"; fi
    if [ -n "$pc" ]; then
        expect "usbdev 2: no streams: not yet on OHCI"
        expect "usbdev 4: no streams: not yet on UHCI"
        # EHCI's isochronous IN and OUT (iTDs), at high speed
        expect "usbdev 3: speaker: feedback 48.000 frames a ms ok"
        if grep -aq "^usbdev 3: microphone: .* ok" "$log"; then echo "ok    usbdev 3: EHCI: the microphone's samples in a row"
        else bad "usbdev 3: EHCI: the microphone's samples in a row"; fi
        if grep -aqE "^fakedev3 .* speaker: 48000 samples, [0-2] jumps" "$log"; then echo "ok    usbdev 3: EHCI: the speaker's samples in a row"
        else bad "usbdev 3: EHCI: the speaker's samples in a row"; fi
    fi
    expect "usbdev 1: speaker: feedback 48.000 frames a ms ok"
    if grep -aq "^usbdev 1: microphone: .* ok" "$log"; then echo "ok    usbdev 1: the microphone's samples in a row"
    else bad "usbdev 1: the microphone's samples in a row"; fi
    if grep -aqE "^fakedev .* speaker: 48000 samples, [0-2] jumps" "$log"; then echo "ok    usbdev 1: the speaker's samples in a row"
    else bad "usbdev 1: the speaker's samples in a row"; fi
fi
if [ -f tests/emu/emu.img ]; then
    of c
    expect "zxspectrum: zx"
    expect "emu: screen_text: the ROM's message                             ok"
    expect "emu: keys: P 2 SS+K 2 ENTER, then 4 on the screen               ok"
    expect "emu: break 02BF, frames 5: hit there                            ok"
    expect "emu: watch write 5C78, wait: hit                                ok"
    expect "emu: load a blank .mdr: Microdrive 1: emutest.mdr               ok"
    expect "emu: FORMAT \"m\";1;\"t\": 0 OK                                     ok"
    expect "emu: SAVE *, NEW, LOAD *, RUN: the program back                 ok"
    expect "emu: the cartridge written back to its file                     ok"
    expect "emu: load a raw disk: DivIDE: emutest.img                       ok"
    expect "emu: conmem: a byte through its RAM at 0x2000                   ok"
    expect "emu: READ SECTORS: DRQ, the sector's 512 bytes                  ok"
    expect "emu: WRITE SECTORS: done, the ROM back at 0                     ok"
    expect "emu: the disk's sector 2 written to its file                    ok"
    if [ -f "$tmp/esx-tested" ]; then
        expect "emu: ESXDOS: booted from the DivIDE, .ls: its folders           ok"
        expect "emu: ESXDOS: .tapein, LOAD \"\": the tape's program               ok"
    fi
    expect "emu: all checks passed"
    expect "emu-gb: break 0040, frames 10: the VBlank interrupt        ok"
    expect "emu-gb: all checks passed"
    expect "emu-gblink: all checks passed"
    if [ -f "$tmp/snet-tested" ]; then
        expect "emu-snet: installer: back to BASIC, 0 OK"
        expect "emu-snet: reset: the Spectranet's firmware, then BASIC"
        expect "emu-snet: NMI, its menu: DHCP on, saved in the flash"
        expect "w5100: DHCP: "
        expect "emu-snet: all checks passed"
    fi
    expect "emu-msx: break 0038, frames 3: the interrupt               ok"
    expect "emu-msx: watch write FC9E (JIFFY), frames 3                ok"
    expect "emu-msx: state saved, 30 frames, loaded: JIFFY back        ok"
    expect "emu-msx: a .cas: its binary run, TAPION and TAPIN read     ok"
    expect "emu-msx: all checks passed"
    expect "emu-msx2: vdp.rom: its results there                       ok"
    expect "emu-msx2: vdp.rom: S#2's EO, TR, BD, CE as openMSX's       ok"
    expect "emu-msx2: vdp.rom: Graphics 7's VRAM interleaved, as openMSX's ok"
    expect "emu-msx2: all checks passed"
fi
reject "PANIC"
# (a page table whose count of user frames, pte_set's, is not what it holds:
# a write of an entry that bypassed it, x86-64: mynos-1ryo)
reject "rss: a page table"
reject "page fault (?)"
reject "Problems releasing pages"
reject "kernel heap:"
reject "FAIL"

# the parts of long sections (step), each until the next
if [ -f "$tmp/steps" ]; then
    sort -k1,1 -s "$tmp/steps" | awk '$1 == l { printf "time  %s   %-22s %4d s\n", l, n, $3 - t }
                                     { l = $1; n = $2; t = $3 }'
fi
# the time of each section, and of each lane (the suite's is the longest)
if [ -f "$tmp/times" ]; then
    awk '{ printf "time  %s %-14s %4d s\n", $1, $2, $3; t[$1] += $3 }
         END { for (l in t) printf "time  %s (lane)         %4d s\n", l, t[l] }' \
        "$tmp/times" | sort
fi

if [ $fail -ne 0 ]; then
    echo "--- console log ---"
    cat "$log"
    exit 1
fi
echo "all tests passed"
