# MyNOX

A Unix system on MyNOS's microkernel (mynos-7wqy; the RFC, "MyNOX"): the
same kernel, init and services as MyNOS, fewer of them, and BusyBox for
the commands. A second image of the same project: MyNOS's (`system/`)
does not change.

## Build and run (x86-64)

    tools/build-x86_64.sh        # the kernel, init, the services
    ports/busybox/build.sh x86_64   # once: fetches BusyBox, checks its hash
    tools/build-mynox.sh         # the RAM disk: build/x86_64/tree/systems/mynox
    tools/run-mynox.sh           # QEMU; SERIAL=1: this terminal is the console

Once BusyBox is built, `tools/build-x86_64.sh` makes MyNOX's image too, and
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
- `fstab`: MyNOS's: the FAT disk at
  `/mnt/disk0`, its `etc`, `home`, `var` and `local` at `/etc`, `/home`,
  `/var`, `/usr/local`. A MyNOS disk is a MyNOX disk.

## Not yet

- `/proc` (mynos-7wqy.9): `ps`, `df`, `mount`, `free` and `top` have
  nothing to read.
- `sendfile` and `getgroups` (mynos-7wqy.8): `cat` and `id` ask the kernel,
  which logs the call to the console.
- The kernel's and init's messages ("process N exited with code 1") go
  to the console, as in MyNOS.
