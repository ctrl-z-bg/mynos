# MyNOX: a Unix-like system on MyNOS

**What you get:** a Unix-like system that you start in QEMU and use as
you would a small Linux: BusyBox's ash and its 400 commands, `vi`, an SSH
login from your PC, a C program compiled inside, `git clone` over https,
an X session with twm and xterm. It is an experiment, and a stress test:
can MyNOS keep its minimal architecture, and its POSIX layer, and still
offer a Unix system on top?

**What stays the same, and what is a choice.** MyNOX is not a second
operating system. The kernel, init, the services (the file systems, the
network, the display, the console) and libmynos are MyNOS's, unchanged.
MyNOX is a second image of the same repository (`systems/mynox`, beside
MyNOS's `system/`), and its only difference is which programs run on that
layer: BusyBox's shell instead of MyNOS's `sh`, Unix's tools instead of
MyNOS's windows. Everything a Unix program needs has to come from
libmynos and the services, and what was missing was added there, for
both systems. Some of what it asked, and what MyNOS got back:

- BusyBox's own testsuite (991 of its tests passed the first time) found
  four defects of the POSIX layer: a Unix shell found no program in PATH
  (files said no execute bit), a FIFO vanished with its maker, `mknod` of
  a FIFO, a umask not passed to the programs a shell starts. Fixed in
  libmynos and tmpfs, for MyNOS too.
- `ps`, `top` and `pidof` wanted `/proc`: it became a service (procfs),
  and the kernel now keeps each process's arguments.
- TinyCC, GNU make and git, built for MyNOS, made the RAM disk give one
  file's contents to its many names (BusyBox's 400, git's links), and
  init give an environment to the programs it starts.
- BusyBox's bc test, 3.8 million writes of a few bytes to a pipe, showed
  what each request to tmpfs cost: three things done at every request
  and needed at few, now done once.
- Emacs and tmux, from pkgsrc (`doc/guides/pkgsrc.md`), found five
  defects in how libmynos handled a terminal, and the lack of descriptors
  passed between programs (`SCM_RIGHTS`), now there.

The diaries tell each case (`doc/JOURNAL-next.md`); the design is in
`systems/mynox/README.md` and in `doc/decisions/` (`mynox-toolchain.md`,
`mynox-x.md`, `proc.md`, `posix.md`, `pkgsrc.md`).

**What you need:**

- Linux with podman and QEMU, MyNOS's build containers
  (`tools/containers/build-image.sh dev`, and `dev-x86_64`);
- the network, once, to fetch BusyBox's and the tools' sources (their
  hashes are checked; none is kept in the repository);
- x86-64 here; the i386 and AArch64 at the end of step 1.

**How long:** about ten minutes to build the first time, a few seconds to
start.

## 1. Build it

```
$ tools/build-x86_64.sh            # MyNOS for x86-64: the kernel, init, the services
$ ports/busybox/build.sh x86_64    # BusyBox, once
$ ports/tcc/build.sh x86_64        # optional, once each: the C compiler,
$ ports/make/build.sh x86_64       #   make,
$ ports/curl/build.sh x86_64       #   curl (before git: git's https),
$ ports/git/build.sh x86_64        #   git,
$ ports/mynox-x/build.sh x86_64    #   X (it builds ports/xserver too)
$ tools/build-mynox.sh             # MyNOX's image: build/x86_64/tree/systems/mynox
```

`tools/build-mynox.sh` links the ports again whenever MyNOS's library
is newer than they are, so a later `tools/build-x86_64.sh` and this one
are enough to bring everything up to date.

For the i386 or AArch64 put its name in place of x86_64 (`ports/tcc/build.sh
aarch64`...), after `tools/build-all.sh` (i386) or `tools/build-aarch64.sh`;
then `tools/build-mynox.sh aarch64`, and `ARCH=aarch64` before
`tools/run-mynox.sh` in step 2. Everything of this guide is there on the
three; on a PC AArch64 is emulated, and slow (a minute to X's first window).

## 2. Start it

```
$ tools/run-mynox.sh
```

A QEMU window, MyNOS's kernel starting, then BusyBox's prompt in
`/home/user`. `SERIAL=1 tools/run-mynox.sh` makes your terminal the
console instead.

**Check:**

```
~ $ uname -s; whoami; id -Gn; pwd
MyNOS
user
user admin shared
/home/user
```

You are the first user, as in MyNOS (`doc/guides/two-people.md`): an
administrator, who writes `/etc` and `/usr/local` without asking; `user`
makes more of them. For `sudo`, set a password first (`user password`):
without one it would ask a person through MyNOS's approvals, which MyNOX
has not.

The disk is `build/x86_64/tree/systems/mynox/disk.img`, made the first
time, as MyNOS's is: a MyNOS disk is a MyNOX disk (its `etc`, `home`,
`var`, `local` are `/etc`, `/home`, `/var`, `/usr/local`). `DISK=FILE`
uses another.

## 3. Log in from your PC

sshd is started by init, and `run-mynox.sh` forwards your port 2222 to
it. The users are in `/etc/secrets/ssh/passwd`, which only the system
may write: MyNOX's shell is refused there (`secretsd: refused`). Write
it on the disk from the PC, with MyNOX stopped (`poweroff`):

```
$ tools/in-container.sh dev sh -c 'D=build/x86_64/tree/systems/mynox/disk.img;
    printf "user a-password\n" > /tmp/passwd;
    mmd -i $D ::/etc/secrets ::/etc/secrets/ssh 2>/dev/null;
    mcopy -o -i $D /tmp/passwd ::/etc/secrets/ssh/passwd'
$ tools/run-mynox.sh
$ ssh -p 2222 user@localhost
```

A public key in `/etc/secrets/ssh/authorized_keys` works too
(`packages/nettools/README.md`). sshd makes its host key at its first
start: the first login may wait a few seconds.

**Check:** `ssh -p 2222 user@localhost uname -s` prints `MyNOS`.

## 4. Edit, compile, clone

```
~ $ vi hello.c
~ $ cc -o hello hello.c && ./hello
~ $ git clone https://github.com/octocat/Hello-World.git
```

`cc` is TinyCC: what it makes is a MyNOS program like any other. The
certificate of an https server is checked against Mozilla's authorities
(`/share/cacert.pem`). git over ssh, curl, make and a `./configure` script
are in `systems/mynox/README.md`.

For C++, and the C TinyCC does not know, there is GCC, MyNOS's package `gcc`:

```
~ $ pkg install gcc
~ $ g++ -std=c++20 -o hello hello.cc && ./hello
~ $ make CC=gcc
```

**Check:** `./hello` prints its line; `ls Hello-World` shows `README`.

## 5. X

```
~ $ startx
```

The whole screen is X's: twm, an xclock, an xterm (no MyNOS top bar).
`WINDOW=1 startx` puts it in a window of MyNOS's instead. To leave,
`exit` in the first xterm, twm's menu (left button on the background)
and Exit, or Ctrl-Alt-End: the console comes back.

Programs of pkgsrc's that use SDL (`pkg install chocolate-doom freedoom`,
`vice`, `dosbox-x`, `scummvm`) open a window here, with `SDL3` 3.4.16nb1 or
later (`pkg list`). In X start Doom with `-window`: else it takes itself for
a full-screen game, though twm keeps it in a window, and never lets the
mouse go; with it, Esc (its menu) gives the mouse back. With the whole screen, from the console and without X:
`fullscreen chocolate-doom`, `fullscreen x64sc -VICIIfull`, `fullscreen
scummvm -f`, `fullscreen dosbox-x -fullscreen` (`fullscreen` starts MyNOS's
display for the program; the last three open a window unless told).
`dosbox-x` does it from 0.84.3nb17: F12+F goes to the full screen and back,
`-set "render aspect=true"` gives the old monitors' 4:3, which fills a 4:3
screen.

VICE's package has no ROM images of the Commodore machines, whose copyright
is not settled: `vice-roms` takes them from VICE's own sources on
SourceForge, after a question, and puts them in `~/.local/share/vice`
(`vice` 3.10nb7 or later). Then `x64sc game.prg` or `x64sc disk.d64`.

![MyNOX's X session: an xterm, and Emacs from pkgsrc in a window of its own](images/mynox-x.png)

**Check:** `exit` in the xterm brings back the console's prompt.

## 6. Turn it off

```
~ $ poweroff
```

(`reboot`, `halt`, `shutdown -h now`, `shutdown -r +5` too, at the
console or over SSH.) The disks are written first.

## What the suite checks

`tools/run-tests.sh`'s lane c boots MyNOX (`sec_mynox`) and runs most of
these steps: the prompt in `/home/user`, a pipe, `awk`, a file on the
disk, a script, `vi`, `ping`, `/etc`, `ssh-keygen`, `/proc`, `ifconfig`,
`git clone` over https and over ssh from a server of its own (no
internet), an SSH login from the host with and without a terminal, `cc`
and `make`, and `startx` with the pointer and `exit`. `sec_mynox_ext2`
does the same on an ext2 disk, then stops the machine without warning and
checks the disk. The pkgsrc packages are not checked by the suite.

## When it fails

| What you see | Why | What to do |
|---|---|---|
| `run-mynox.sh: tools/build-mynox.sh first` | no image | step 1 |
| `ssh: connect ... refused` | MyNOX still starting, or the port taken | wait a few seconds; `SSHPORT=2223 tools/run-mynox.sh` |
| `Permission denied` at the login | no user in `/etc/secrets/ssh/passwd` | step 3, with MyNOX stopped |
| `secretsd: refused` | that file written from MyNOX's shell | from the PC, step 3 |
| `cc: not found`, `git: not found` | the ports not built | step 1's optional lines, then `tools/build-mynox.sh` |
| `git clone https://...`: a certificate error | a server with an authority of its own | `GIT_SSL_CAINFO=FILE` |
| lines like `process 27 exited with code 1` | the kernel's and init's messages go to the console | nothing: MyNOS does the same |

## What is not there yet

- The Raspberry Pi: never tried.
- `man`, `file`, `strace`.
- Python, Perl, Emacs and others come with `pkg install` (`doc/guides/pkgsrc.md`);
  Perl, Emacs and SWI-Prolog for x86-64 and the i386, not yet for AArch64.
- Several users: on `next` (not `main`), never tried on a real machine.
- A fork costs some 3 ms (Linux: 0.04), and a `./configure` takes about
  4.5 times Linux's time (`systems/mynox/README.md`).
