# MyNOX

A Unix system on MyNOS's microkernel (mynos-7wqy; the RFC, "MyNOX"): the
same kernel, init and services as MyNOS, fewer of them, and BusyBox for
the commands. A second image of the same project: MyNOS's (`system/`)
does not change.

## Build and run

    tools/build-x86_64.sh        # the kernel, init, the services
    ports/busybox/build.sh x86_64   # once: fetches BusyBox, checks its hash
    tools/build-mynox.sh         # the RAM disk: build/x86_64/tree/systems/mynox
    tools/run-mynox.sh           # QEMU; SERIAL=1: this terminal is the console

On the i386 and AArch64 the same, with their name (mynos-7wqy.50):
`tools/build-all.sh` or `tools/build-aarch64.sh`, `ports/busybox/build.sh
i386`, `tools/build-mynox.sh i386`, `ARCH=i386 tools/run-mynox.sh`; the
image is in `systems/mynox` for the i386, `build/aarch64/tree/systems/mynox`
for AArch64. The tools below and X take the processor's name too.

Once BusyBox is built, `tools/build-x86_64.sh` makes the x86-64's image too, and
the suite's lane c boots it (`sec_mynox`: the prompt in `/home/user`, a
pipe, awk, a file on the FAT disk, a script, `vi`, and an SSH login from
the host, with and without a terminal).

## What it holds

- `init.rc`: the first phase as MyNOS's (mountd, consoled, tmpfs, pagerd,
  the disk's drivers, fatfs, svcfs, logd), then netd, timed, and
  `respawn /bin/sh -l`: BusyBox's ash at the console. Its `env` lines
  give the programs PATH, HOME, USER, SHELL and TERM; the shell starts in
  HOME (init's, for both systems: MyNOS's init.rc has none).
- `/bin/busybox` and its 400-odd names (`/bin/ls`, `/usr/bin/awk`, ...,
  BusyBox's `busybox.links` less `init` and `linuxrc`): the names of one
  file share its contents on the RAM disk (`createDisk`).
- SSH: nettools' `sshd` (from the tree's package), started by init: users
  in `/etc/secrets/ssh/passwd` and `authorized_keys` on the disk
  (`packages/nettools/README.md`); a session runs ash, with job control.
  `tools/run-mynox.sh` forwards the host's port 2222 to it (`SSHPORT`):
  `ssh -p 2222 user@localhost`.
- The users, MyNOS's (userd, `doc/decisions/users.md`; mynos-7wqy.36, by
  Cesare's word): init starts the console's shell through `login`, as the
  first user's (`user`, 1000, in the groups `admin` and `shared`: its
  prompt is `~ $`); `login`, `su`, `sudo` and `user` are MyNOS's
  (services/users), BusyBox's own are left out, and BusyBox asks libmynos
  (`getpwnam`, from userd) who is who, not `/etc/passwd`. sshd's sessions
  go through `login`. One person alone sees no difference but the prompt:
  an administrator writes `/etc` and `/usr/local`. `sudo` asks for one's
  password, once `user password` has set it; with none it would ask a
  person through the approvals service, which MyNOX has not, and it says
  so ("set a password first: user password"). lane c checks both.
- `fstab`: MyNOS's: the FAT disk at
  `/mnt/disk0`, its `etc`, `home`, `var` and `local` at `/etc`, `/home`,
  `/var`, `/usr/local`. A MyNOS disk is a MyNOX disk.

## /etc, and nettools' commands

At each boot `mynox-etc` (`etc.c`) writes `/etc/resolv.conf` with the name
server netd got by DHCP, and makes `/etc/shells` where it is missing. The
`/etc/passwd`, `/etc/group` and `/etc/gitconfig` it made before MyNOX had
users (one user, uid 0) it takes away where they are as it made them:
their lines would come before userd's. `/etc` is the disk's.
nettools' commands have their names (`ssh`, `scp`, `sshfs`, `ssh-keygen`,
`dig`, `sntp`, `portscan`, `ipc`, `wg`, `net`): `nettool`, a script under
each name.

## Programs made inside (MyNOX 1, mynos-7wqy.4)

Where they are built (`ports/tcc/build.sh x86_64`, `ports/make/build.sh
x86_64`, `ports/git/build.sh x86_64`, then `tools/build-mynox.sh`), the
RAM disk has TinyCC as `cc` and `tcc`, GNU make, git, the C library and
its headers (`doc/decisions/mynox-toolchain.md`):

    vi hello.c; cc -o hello hello.c && ./hello
    make
    git init; git add .; git commit -m first; git log

A program `cc` makes is a MyNOS program like any other (static, libmynos's).
`ar`, `ranlib` and `ld` are TinyCC's too, and `/usr/share/config.site`
(CONFIG_SITE) tells configure scripts the build, which config.guess
cannot guess from `uname -s` (MyNOS): GNU hello 2.12.1's `./configure &&
make` works, in some 13 s and 4 s (x86-64, KVM). GCC, for C++ and what
TinyCC does not know: `pkg install gcc` (`ports/gcc`).

## Packages

`pkg`, MyNOS's (Cesare, 2026-12-29), installs the native packages (gcc) and
pkgsrc's, in `/usr/local`, on the same registry as `pkgin`, itself a package
(`pkg install pkgin`). MyNOS's own programs, in OCaml, are compiled where
they are installed: pkg says to install those in MyNOS.

## ext2 as MyNOX's disk (by choice)

FAT stays the default. An ext2 disk, made on the PC with
`tools/ext2-disk.py make DISK.img MB [FROM]`, works as the system's disk
as it is: fstab's `disk` finds it, and fatfs hands it to ext2fs. On it
there are symbolic and hard links, modes (a script with `chmod 755`
runs), and names that differ only in case; git, make, cc and GNU hello's
configure and build work. Stopped with no warning, the volume was found
consistent by e2fsck, and the files were there at the next start (lane c
checks it). The files belong to who made them, and `id -u` agrees since
MyNOX has users (mynos-goer): git needs no `safe.directory`.

## git over the network, curl (mynos-7wqy.17)

Where `ports/curl/build.sh x86_64` was built before git, git clones,
fetches and pushes over https and over ssh, and `curl` is there too:

    git clone https://github.com/octocat/Hello-World.git
    git clone user@host:/path/repo.git        (nettools' ssh)
    curl -O https://example.com/file

The server's certificate is checked against Mozilla's authorities
(`/share/cacert.pem`); another one with `GIT_SSL_CAINFO=FILE` (git) or
`--cacert FILE` (curl). Over ssh, a server not met before is asked about
on a terminal only: in a script, `ssh` to it once by hand, or set
`GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new"`. BusyBox's
`wget` fetches over https too, but checks no certificate (it says so):
for anything that matters, use curl.

## X (MyNOX 2, mynos-7wqy.5)

Where `ports/mynox-x/build.sh x86_64` was built (it builds ports/xserver
first), `startx` at the console gives an X session, X as the only view:
the whole screen is X's (Xmynos `-rooted -fullscreen`), with twm, an
xclock and an xterm; no MyNOS top bar or menu. `~/.xinitrc`, if there, is
run instead of the three. `XARGS="-layout it"` sets the keyboard;
`WINDOW=1 startx` puts X in a window of displayd's instead, with its top
bar (`GEOMETRY=WxH` its size).

pkgsrc's SDL programs (`chocolate-doom`, `vice`, `dosbox-x`, `scummvm`) open
a window in it like X's own, with SDL3 3.4.16nb1 or later. With all the
screen for one of them: `fullscreen chocolate-doom`, from the text console,
without X.

**To leave:** `exit` in the first xterm, or twm's menu (the left button on
the background) and Exit, or Ctrl-Alt-End. The text console comes back;
it does too if X or twm ends by itself.
X's bitmap fonts (`fixed`, `6x13`, `9x15`, `10x20`...) are there, nothing
of FreeType. `doc/decisions/mynox-x.md`.

## The processes: /proc (mynos-7wqy.9)

`ps`, `top`, `pidof`, `free`, `start-stop-daemon` and `mount` read
`/proc` (procfs, `doc/decisions/proc.md`). Any program may read any
other's arguments (`/proc/PID/cmdline`), as on Unix: give no password as
an argument.

## The network: ifconfig, route

`ifconfig` and `route -n` show netd's interfaces (net/1's `interfaces`):
`lo`, the card as `eth0`, `wg0` when WireGuard is up, with their
addresses, MAC, MTU and the bytes and packets netd counted since it
started (`lo`'s are not counted: 0; errors, drops and collisions: 0).
They come from `/proc/net/dev`, `/proc/net/route` and the `SIOCGIF*`
ioctls. Setting an address or a route is refused ("Operation not
permitted"): the configuration is netd's, by DHCP. `ip` is left out:
it speaks netlink, which MyNOS has not.

## Limits

`ulimit` and setrlimit are taken and told back by getrlimit, but not
enforced: a limit lowered is not kept to. More descriptors than MyNOS has
(253) are refused (`doc/decisions/posix.md`).

## Turning it off

`poweroff`, `halt`, `reboot`, `shutdown -h now` (or `-r`, `+M`, `HH:MM`),
from the console or an SSH session: init's power service writes the disks,
then turns the machine off or restarts it.

## Not yet

- The kernel's and init's messages ("process N exited with code 1") go
  to the console, as in MyNOS.

## MyNOX 0, tried (mynos-7wqy.3, 2026-12-25)

**Half an hour of usual work**, scripted and run over SSH: files and
folders, `find`, `grep -r`, `sed -i`, `awk`, `sort | uniq -c`, `diff` and
`patch`, `tar` with `gzip`, checksums, `xargs`, `tee`, jobs and `kill`,
`trap`, `timeout`, `vi -c`, `less`, `wget` over http, `nc`, `top`, `dmesg`,
`mktemp`: they work. What did not:

| | why | |
|---|---|---|
| `ps`, `df`, `free`, `mount`, `route` | no `/proc` | mynos-7wqy.9 |
| `ln -s` | the FAT disk has no links | ext2 (mynos-8byl) |
| `wget https://` | "Broken pipe" (works since, BusyBox's own TLS) | mynos-7wqy.14 |
| `ip`, `route` | netlink, `/proc/net` (since: `ping`, an ICMP echo socket; `ifconfig` and `route -n`, netd's interfaces; `ip` left out) | mynos-7wqy.16 |
| `python3`, `perl`, `file`, `strace`, `man`, `zip`, `xz -z`; git over http | not there | later |

**What a configure script costs.** GNU hello 2.12.1's configure (25,000
lines, 276 checks), with a compiler that compiles nothing
(`tests/configure/cc`), so that what is measured is configure's own work:
some 2,460 processes, 1,740 programs started, 3,900 opens, 3,900 stats,
11,000 writes (strace on Linux). `tools/configure-time.sh`, on super6k,
QEMU with KVM, four processors, 512 MB, the same BusyBox, in `/tmp`:

| | configure (three runs) |
|---|---|
| Linux 6.12 (Debian's cloud kernel) | 1.17, 1.24, 1.21 s |
| MyNOX, `next`'s kernel | 5.35, 5.44, 5.39 s |
| MyNOX, the idlepoll prototype (mynos-er6r) | 4.84, 5.16, 5.15 s |

Some 4.5 times Linux's. Where the time goes (`tests/configure/micro.sh`,
each operation 500 times in ash; Linux's file operations are under its
clock's 20 us step):

| | Linux | MyNOX | idlepoll |
|---|---|---|---|
| a fork (a subshell) | 40 us | 2,980 us | 2,440 us |
| fork and exec of `true` | 60 us | 3,200 us | 2,700 us |
| a pipe of two programs | 100 us | 4,000 us | 5,000 us |
| `sh -c :` | 40 us | 2,680 us | 2,080 us |
| create, write, close | < 20 us | 40 us | 60 us |
| stat | < 20 us | 20 us | 20 us |
| open, read, close | < 20 us | 40 us | 80 us |

The processes are nearly all of it: 2,460 of them at 2 to 3 ms are some 5
s, the files some 0.3 s. In MyNOS `vfork` is `fork`, and a fork is not a
program's start (0.4 ms, 0.2 with idlepoll): what a fork costs beyond
that, and whether vfork could be lighter, is where configure would gain
(mynos-7upx, its third point). Nothing decided.

