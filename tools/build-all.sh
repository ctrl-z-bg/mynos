#!/bin/sh
# Build the whole system and the test files in a build container.
#
# Usage: tools/build-all.sh
#
# Produces:
#   mynos-core/kernel/kernel.elf     the kernel
#   mynos-lib/lib/libmynos.a         user-space library
#   services/...                     registry, keyboardd, seriald, memrofsd
#   mynos-runtime/ocamlrun           the OCaml 5.5 runtime (with unix, threads,
#                                    str and Num's C stubs)
#   third_party/num/nums.cma         the Num library
#   graphics/graphics.cma            OCaml's Graphics, on Display and Gfx
#   pkg/pkg.byte                     the package manager
#   tmp/packages                     the packages (packages/*/spec), as the
#                                    packages' repository holds them
#   tests/hello/hello.byte           OCaml test program
#   tests/effects/effects.byte       effect handlers test
#   tests/domains/domains.byte       domains test: threads, futexes
#   mynos-lib/ocaml/mynos.cma        the Mynos OCaml library
#   tests/mynos-ocaml/mynos_test.byte  test of the Mynos library
#   tests/console/echo.byte          reads lines from the console
#   tests/keys/keys.byte             a window that logs keys and releases
#   tests/viewer/viewer.byte         display/1's viewers, checked from inside
#   tests/hwround/hwround.byte       a hardware round on a stick, by itself (ROUND=1)
#   tests/vnc/cliptest.byte          the clipboard, for rfbtest.py (vncd)
#   tests/clipboard/clipfiles.byte   the clipboard, Files' copies, checked from inside
#   tests/ipc/ipctest.byte           typed IPC between machines, the importing side
#   tests/ipc/wintest.byte           a window on another machine's screen
#   tests/ipc/whotest.byte           the remote caller's identity
#   tests/ipc/deed.byte              a service that acts and does not answer
#   tests/ipc/ask.byte               one request with a string, to any service
#   tests/ipc/tracetest.byte         two machines recorded together
#   tests/ipc/fakellm.byte           a fake model provider inside MyNOS (lane h)
#   tests/cpu/ticks.byte             each process's CPU ticks (measurements)
#   tests/cpu/par.byte               the same work in N domains (SMP measurements)
#   tests/smp/kcount, smpwork.byte   the kernel's counters around bench's measures
#   tests/files/ramdisk.dsk          RAM disk with init.byte, a file I/O test
#   tests/spawn/ramdisk.dsk          RAM disk with the runtime and a spawn test
#   tests/storage/ramdisk.dsk        RAM disk with the ATA driver and a disk test
#   tests/fat/ramdisk.dsk, fat*.img  fatfs test: RAM disk, FAT16 and FAT32 images
#   system/ramdisk.dsk               the system RAM disk: init, consoled, the shell
#                                    (the OCaml toplevel), programs
#   tests/abi/abi                    system call checks
#   tests/mounts/mounts              mount tables, namespaces (mountd)
#   tests/users/identity             whose a process is (native 52)
#   tests/bench/bench                page faults, system calls, IPC: their costs
#   tests/fpu/fpu                    the FPU state of each thread
#   tests/smp/smp                    threads on several processors at once
#   tests/stdio/stdio                C stdio over libmynos
#   tests/posix/posix                POSIX in libmynos (dup2, pipes...)
#   loader/ld-mynos, out/libc.mynos.2.so  the dynamic loader, the shared libc
#   tests/dyn/ramdisk.dsk            dynamic programs, dlopen, their start's cost
#   tests/vlayer/vlayer              a video layer's path (display/1, mynos-lm9z.11)
#   tests/sound/ringtest             a stream through a ring shared with soundd
#   tests/camera/testcam             a test camera (camera/1), a package's service
#   tests/camera/camwatch            the camera shown through mediad a while (its logs count)
#   tests/usb/usbdev                 a device of a script (fakedev.py), borrowed (usb/1)
#   tests/stress/stress, ramdisk.dsk kernel stress test
#   tests/pkgnative/pkghello         the native package of pkg's tests
#                                    (tmp/packages: index-1.0.json, its
#                                    generation's, native/;
#                                    its URL through two of net-peer.py's
#                                    redirects, as GitHub's assets answer)
#   tests/libs/ramdisk.dsk           Str, Num and the calls they need, on tmpfs
#   tests/ariadne/ramdisk.dsk        Ariadne's core: the test pages, URLs, a deep tree
#   tests/ramdisk/ramdisk.dsk        RAM disk image for memrofs
#   fetch/fetch.byte                 HTTP and HTTPS from the command line
#   ariadne/ariadne.byte             Ariadne, the browser (doc/decisions/browser.md): the package ariadne
#   orpheus/orpheus.byte             Orpheus, the media player (doc/decisions/media.md): the package orpheus
#   log/log.byte                     the kernel's log
#   play/play.byte                   sound: media files, tones (mediad, soundd)
#   record/record.byte               the microphone into a WAV file (soundd)
#   encode/encode.byte               a WAV file into an MP3 file (mediad)
#   usb/usb.byte                     the USB devices connected (usbd)
#   mounts/mount.byte                mount, umount, bind, ns, df: the mount tables
#   services/media/mediad            media: MP3, Vorbis, Opus, FLAC, AAC, WAV
#   services/rtc/rtcd                calls (WebRTC): ICE, DTLS-SRTP, Opus
#   screenshot/screenshot.byte       the graphical session's screen into a PNG
#   displayinfo/displayinfo.byte     how the display shows things: hardware or displayd, and why
#   hwsupport/hwsupport.byte         which of this machine's hardware MyNOS supports (and hardware.byte, its window)
#   vncd/vncd.byte                   the screen over VNC (RFB), for ssh -L
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)

# the version (tools/version.sh), rewritten only when it changes: the
# kernel is compiled again when it does
version=$("$root/tools/version.sh")
[ "$(cat "$root/VERSION" 2>/dev/null)" = "$version" ] || echo "$version" > "$root/VERSION"

exec "$root/tools/in-container.sh" dev sh -euc '
mkdir -p mynos-lib/lib
make -C mynos-core/kernel
make -C mynos-lib
make -C loader
make -C services
make -C mynos-runtime
make -C third_party/num
make -C tests/abi
make -C tests/bench
make -C tests/fpu
make -C tests/smp
make -C tests/stdio
make -C tests/vlayer
make -C tests/sound
make -C tests/camera
make -C tests/usb
make -C tests/stress
make -C mynos-lib/ocaml
make -C tests/mounts
make -C tests/users
make -C tests/pkgnative           # (pkg98.byte needs mynos.cma)
(cd tests/mynos-ocaml && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o mynos_test.byte mynos_test.ml)
(cd tests/console && ocamlc -o echo.byte echo.ml)
(cd tests/files && ocamlc -o init.byte files.ml && cp ../ramdisk/AUTOEXEC.BAT . &&
   ../../services/fs/memrofs/tool/createDisk init.byte AUTOEXEC.BAT >/dev/null)
make -C tests/spawn
(cd tests/hello && ocamlc -o hello.byte hello.ml)
(cd tests/greeter && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o greeter.byte greeter.ml)
(cd tests/keys && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o keys.byte keys.ml)
(cd tests/viewer && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma caps.cmo display_buffers.cmo -o viewer.byte viewer.ml)
(cd tests/viewer && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o press.byte press.ml)
(cd tests/hwround && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma caps.cmo display_buffers.cmo -o hwround.byte hwround.ml)
(cd tests/clipboard && cp ../../services/clipboard/store.ml ../../gui/fileops.ml . &&
   ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml -I +unix -noautolink mynos.cma unix.cma -o clipfiles.byte store.ml fileops.ml cliptest.ml &&
   rm -f store.ml fileops.ml)
(cd tests/vnc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o cliptest.byte cliptest.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o ipctest.byte ipctest.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o late.byte late.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o wintest.byte wintest.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o whotest.byte whotest.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o deed.byte deed.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o ask.byte ask.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o tracetest.byte tracetest.ml)
(cd tests/ipc && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml -I +unix -I +threads -noautolink \
   mynos.cma unix.cma threads.cma -o fakellm.byte fakellm.ml)
(cd tests/cpu && ocamlc -use-prims ../../mynos-runtime/primitives \
   -I ../../mynos-lib/ocaml mynos.cma -o ticks.byte ticks.ml)
(cd tests/cpu && ocamlc -use-prims ../../mynos-runtime/primitives -I +unix \
   unix.cma -noautolink -o par.byte par.ml)
make -C tests/smp smpwork.byte
(cd tests/effects && ocamlc -o effects.byte effects.ml)
(cd tests/domains && ocamlc -o domains.byte domains.ml)
make -C tests/threads
(cd tests/ramdisk && ../../services/fs/memrofs/tool/createDisk AUTOEXEC.BAT)
make -C third_party/kilo
make -C third_party/notty
make -C editor
make -C sh
make -C init
make -C services/tmpfs
make -C services/clipboard
make -C services/pager
make -C tests/libs
make -C services/ata
make -C services/fatfs
make -C services/ext2
make -C services/exfat
make -C services/ntfs
make -C services/ext4
make -C services/secrets
make -C services/disks
make -C services/users
make -C services/svcfs
make -C services/procfs
make -C services/logd
make -C services/virtio
make -C tests/storage
make -C tests/fat
make -C tests/ext2
make -C tests/zone
make -C tests/emu
make -C services/net
make -C httpd
make -C trace
make -C fetch
make -C log
make -C play
make -C record
make -C encode
make -C usb
make -C mounts
make -C screenshot
make -C displayinfo
make -C hwsupport
make -C tests/hwsupport
make -C vncd
make -C services/llm
make -C services/approvals
make -C services/smb
make -C services/telegram
make -C services/time
make -C services/dev
make -C services/agentd
make -C services/board
make -C llm
make -C agent
make -C services/display
make -C services/gpud
make -C services/sound
make -C services/image
make -C services/media
make -C services/rtc
make -C services/comp
make -C services/font
make -C services/js
make -C services/sd
make -C services/usb
make -C services/uaudio
make -C services/uvc
make -C services/umsd
make -C services/hidpad
make -C services/pistat
make -C services/hwinfo
make -C services/i2chid
make -C services/acpi
make -C services/ahci
make -C services/ucdc
make -C services/iwm
make -C services/ath
make -C services/ath5k
make -C services/rt2860
make -C services/brcms
make -C services/wifi
make -C services/vc
make -C gui
make -C graphics
make -C tests/net
make -C tests/posix
make -C tests/dyn
make -C shell
# (Ariadne on every processor: its 32-bit colours and words in the
# representation of the word size of the compiler, ariadne/argb.mli;
# mynos-67if)
make -C ariadne
make -C tests/ariadne
# (our change of lwIP, checked here on the host: mynos-19oz)
make -C tests/lwip check
make -C orpheus
make -C pkg
make -C system
tools/build-examples.sh
tools/pkg-build.sh tmp/packages
NATIVE_URL=redirect2/native/ tools/pkg-build-native.sh tmp/packages tests/pkgnative/package tests/pkgnative/service tests/pkgnative/user tests/pkgnative/newer tests/pkgnative/older tests/pkgnative/js tests/pkgnative/js-ends tests/pkgnative/js-other tests/pkgnative/net tests/pkgnative/twoclash tests/pkgnative/stale
mkdir -p tmp/packages/98
PKG_GENERATION=98.0 tools/pkg-build-native.sh tmp/packages/98 tests/pkgnative/upgraded
cp tests/pkgnative/pkg98.byte tests/pkgnative/jshold.byte tmp/packages/98/
# two of pkgsrc'"'"'s packages, made as it makes them, for pkg'"'"'s test of them
# (mynos-7wqy.37): the processor pkghello'"'"'s (its ELF header'"'"'s e_machine)
case $(od -An -tu2 -j18 -N2 tests/pkgnative/pkghello | tr -d " ") in
    3) parch=i386 ;; 62) parch=x86_64 ;; *) parch=aarch64 ;; esac
rm -rf tmp/pkgsrc-test
tests/pkgsrc/make.sh tmp/pkgsrc-test tests/pkgnative/pkghello $parch
tools/pkg-build-pkgsrc.sh tmp/packages tmp/pkgsrc-test/pkgone-1.0.tgz tmp/pkgsrc-test/pkgtwo-1.0.tgz tmp/pkgsrc-test/pkgclash-1.0.tgz
'
