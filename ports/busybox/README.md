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

Two parts, each a machine: `bc`, and the rest. On x86-64 with KVM,
2026-12-24: **978 passed, 37 failed, 13 not run** (the rest, 909 of them,
in 3 to 5 minutes; `bc`, 69, in 15). The 13 not run are big-endian
`od` and `hexdump`, NUL in `grep`'s files, two of `cpio` and `unzip` that
want a feature left out. The same 37 fail on i386 and AArch64; i386 does
not run three more of `od`'s (64-bit `long`s), and its `bc` takes 7
minutes. On an emulated processor (AArch64) the rest takes about an hour,
`bc` 2 hours and 20 minutes (all 69 passed). The 37, by cause:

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

Two of `bc`'s tests are all of those 15 minutes: "parsing of numbers"
(667 s, 15 s on Linux with the same musl) and "printing of numbers" (254 s,
4 s), measured each by itself with KVM and four processors. Each pipes
some millions of short lines (`bc | bc | md5sum`): BusyBox's `bc` flushes
after each statement, and each write goes into a pipe whose reader waits
on tmpfs. The printing test alone, in a machine of its own, takes 86 s on
one processor and 115 s on four: inside runtest, after the tests before
it, twice that. The other 67 tests take under 10 s together. The `next`
session found two defects of tmpfs in this (66e7275e, 2026-12-24).
On an emulated processor `bc` wants hours: a limit of its own.

The test machine has no console service: a program's first write to the
console through stdio waits for it for a second (libmynos's lookup). Lines
that go to a file or a pipe do not.

Part of MyNOX 0 (mynos-7wqy.1).
