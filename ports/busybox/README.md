BusyBox 1.38.0 for MyNOS, its sources as released: no patch.

    ports/busybox/build.sh [x86_64|i386|aarch64]
    KVM=1 ports/busybox/test.sh ARCH [PART...]

**Licence:** GPL version 2. The sources are not in this repository:
`build.sh` fetches them from busybox.net and checks their SHA-256. The
release's signature (`busybox-1.38.0.tar.bz2.sig`, key
C9E9 416F 76E6 10DB D09D 040F 47B7 0C55 ACC9 965B, Denys Vlasenko) was
checked once, by hand, on 2026-12-24. A package of it names its licence
and where its sources are. The build also fetches bzip2 1.0.8's sources
(sourceware.org, hash checked), for a `bzip2` of the build's own: BusyBox's
build asks for one, and the containers have none.

**What it builds:** `build/busybox-ARCH/busybox`, static, linked with
libmynos, and `busybox.links`, its applets. The configuration is BusyBox's
`defconfig` with ours over it (`config`, by `configure.sh`); each line of
`config` says why.

**What is MyNOS's and what is BusyBox's:** the compiler, its flags,
libmynos and Linux's headers are `ports/target.sh`'s, shared by every port
(and what pkgsrc's files for MyNOS would say: mynos-7wqy.7). Here only what
is BusyBox's: its sources, its configuration, how its build is called.

**What it checks:** BusyBox's own testsuite (`testsuite/runtest`), in a
virtual machine: the plan copies the testsuite from the FAT disk to `/tmp`,
where links can be made, and runs it with BusyBox's `sh`, with
`SKIP_KNOWN_BUGS=1` (the tests BusyBox itself says fail: three of `sed`, one
of `cpio`).

On x86-64, 2026-12-24: **991 passed, 38 failed, 13 not run** (big-endian
`od` and `hexdump`, NUL in `grep`'s files, two of `cpio` and `unzip` that
want a feature left out). The 38, by cause:

| cause | tests |
|---|---|
| musl's | `awk gsub erroneous word start match` (its regex's `\<` on an empty match: left to musl) |
| the test machine's | `date-works-1` (it compares with `/bin/date`), `cpio -p with absolute paths` (`/usr/bin`), `which-uses-default-path` (no `ls` in `/bin`), `unzip (subdir only)` (it makes its archive with `zip`), `hostname-d-works` (no name for the machine), `wget` 4 (the Internet) |
| Linux's, not MyNOS's | `mdev` 13, `makedevs`, `mount` 3, `taskset` |
| no `/proc` in MyNOS | `pidof` 2, `start-stop-daemon` 7 |

`date-timezone` failed too until libmynos had its own `strptime` with `%z`,
which musl's has not (mynos-7wqy.10).

It found four defects of MyNOS's, fixed for MyNOS and MyNOX alike
(doc/JOURNAL-next.md, 2026-12-24): files on FAT and on the RAM disk had no
x, so no Unix shell found a program in PATH; a FIFO went with its maker and
was not listed; `mknod` was missing; a program started did not have its
starter's umask.

Calls of Linux's the kernel was asked for and has not (its log, once each):
`sendfile` (40: `cp`, which then reads and writes), `fcntl` (72, musl's own
in some function), and those of administration: `setgroups`, `chroot`,
`mount`, `umount2`, `sched_setaffinity`.

The test machine has no console service: a program's first write to the
console through stdio waits for it for a second (libmynos's lookup). Lines
that go to a file or a pipe do not.

Part of MyNOX 0 (mynos-7wqy.1).
