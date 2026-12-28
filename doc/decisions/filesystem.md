# Decision: the file system's names (mounts, namespaces, the hierarchy)

- **Issues:** mynos-ewyy (epic), its children below; mynos-rvp5 (sshfs)
- **Date:** 2026-12-11
- **Status:** accepted (the owner, on the RFC written with him,
  2026-12-10/11); steps 1, 2 and 3 built on branch `fs` (mynos-ewyy.1-.3,
  2026-12-11: decisions 2-6, sticks and sshfs), the rest not yet
- **Replaces:** libmynos's fixed table (`mynos-lib/src/fileio.c`,
  `resolve`: `/tmp` tmpfs, `/disk` fatfs, the rest memrofs) and the
  configuration scattered in `/disk`

## The problem

Where a file lives is decided by a table compiled into every program:
a new file system (sshfs, another MyNOS's files, a second disk, a USB
stick beside the disk) has no path until every program is rebuilt.
Another machine's `fatfs` is a service here after `ipc import`, but no
program reaches it by a path. Nothing is mounted or unmounted while the
system runs. And `/disk`'s root holds, side by side, secrets
(`llm.env`, `wifi.env`, `telegram.env`, `wg.key`, `ssh/`),
configuration (`hosts`, `address`, `ntp`, `wg0.conf`, `ipc/`,
`init.rc`...), the user's files and the programs' state (`pkg/`,
`bin/`, `hwinfo/`, `swap`).

## What is not reinvented

The answers are fifty years old: a mount table (Unix), a namespace per
process (Plan 9; Fuchsia's components), the FHS's hierarchy,
`fstab` as text, `mount`, `umount`, `df`, the names `/net` and `/mnt`.
MyNOS already has half of Plan 9's model: file systems are message
services that all speak one protocol, fs/1.

## Decisions

1. **No compatibility.** Today's disks are development disks: they are
   thrown away. On one agreed day everybody (the owner, Alessandro, the
   sessions) builds new disks and the packages are published again with
   the new `min_mynos`. No fallback table, no migration inside MyNOS.
   v1.x is not touched.
2. **The mount table is a service, `mountd`** (the owner: "maybe
   slower, but in a service"), protocol `mount/1`: `mount PATH SERVICE
   [ro]`, `umount PATH`, `list`, `resolve PATH` (the service and the
   rest of the path). Any service that speaks fs/1 can be mounted. init
   starts it right after the registry; a path whose service has not
   registered yet waits for it, within a limit. `/etc/fstab`, text, is
   read at boot (`SERVICE PATH [ro]`, Unix's order; `bind FROM TO
   [ro]`); `mount`, `umount`, `df` as on Unix. The table in
   `fileio.c` goes.
3. **A namespace per process, from the start**, as Plan 9's: a process
   has its parent's table, inherited at `spawn`, and may change it for
   itself and its children (`bind`, `ns`).

   **Which namespace a process is in, the kernel keeps** (the owner,
   2026-12-11, on step 1's way of doing it): a number in each process's
   descriptor, its parent's at `spawn` and `fork`, which only a process
   with a new privilege, the namespace privilege (`MYNOS_PRIV_NS`: the
   boot modules, and `mountd`, which `init` gives it), may change; and a
   generation for each namespace (decision 5). Native call 47,
   `mynos_namespace`. The tables stay in `mountd`: the kernel knows "process
   42 is in namespace 3", nothing of what is mounted there. Why, rather
   than `mountd` keeping which process is in which namespace:
   - *inheritance without a race*: a child has its namespace the moment
     it exists; `mountd` would meet a new process only at its first
     path, and have to take its parent's namespace then, which the parent
     may have changed since;
   - *an agent cannot leave its namespace* (proposal A): it has not the
     privilege to change the number;
   - *the registry knows a caller's namespace* with a system call, not a
     question to `mountd` at each lookup;
   - *the generation is a system call* (0.1 us), not a question.
   The cost in the kernel: a field per process, one call, one privilege.
4. **The namespace covers the registry too** (the owner): a process
   sees and registers the service names of its namespace. A service an
   agent writes registers as `task17/NAME`, seen only in the agent's
   namespace, until `pkg` installs it for everyone.
5. **How libmynos asks**: one question to `mountd` at each `open`, or
   the table kept in libmynos with a generation number. Measured first
   (the cost of `open` and of `spawn`, before and after), then chosen:
   **the table kept in libmynos, with a generation per namespace in the
   kernel**.

   *The measure* (`tests/bench/bench /bench`, x86-64 under KVM, the
   median of five runs of 500 opens, 500 stats, 20 spawns; a boot of
   the registry, memrofs, mountd and bench alone):

   | | open and close | stat | spawn and wait | IPC round trip |
   |---|---|---|---|---|
   | the fixed table (before) | 15.1 us | 23.6 us | 455 us | 2.5 us |
   | the table kept, a generation | 10.9 us | 16.2 us | 318 us | 1.7 us |
   | a question to mountd at each path | 16.3 us | 28.7 us | 313 us | 1.7 us |
   | no mountd (/ the RAM disk only) | 17.6 us | 30.7 us | 314 us | 1.6 us |

   The two builds differ where libmynos's files play no part (the IPC
   round trip; a system call: 0.13 us before, 0.08 us after), so the
   two ways are compared within one build: a question to `mountd` costs
   5.4 us an open (a connection, a request and its reply) and 12.5 us a
   stat (two paths); the table kept costs what the fixed table cost,
   about 6.3 IPC round trips an open in both. Spawn is the same either
   way: its program is read in a few large reads, and a new process
   asks `mountd` for its table once, at its first path. (The last line
   was measured with an early version that looked `mountd` up in the
   registry at each path; now nothing is asked before `mountd` starts.)

   *The mechanism.* A process's namespace is a number the kernel keeps
   in its descriptor, its parent's at `spawn` and `fork`. The kernel
   also keeps a generation for each namespace: 64 counters, a
   namespace's the one of its number modulo 64 (native call 47,
   `mynos_namespace`: `MYNOS_NS_OF` and `MYNOS_NS_GENERATION` for any
   process; `MYNOS_NS_SET` and `MYNOS_NS_CHANGED` for a process with the
   namespace privilege, `mountd`). libmynos (`fileio.c`) keeps its
   process's table, as `mountd`'s `list` gave it, with the generation
   and the namespace it was read at. At every path it reads both again,
   two system calls (0.1 us each under KVM), and asks `mountd` for the
   table again only when one changed: a mount, an unmount or a bind in
   its namespace (`mountd` tells the kernel after each), or a namespace
   of its own (`unshare`). A change in another namespace whose number
   shares the counter makes a process read its table again for nothing,
   never keep an old one; a bind in an agent's namespace makes no
   process of the system's read anything. Before `mountd` has
   registered (the system's generation is still 0: `init`'s first
   moments, the suite's boots without it), `/` is the RAM disk and
   nothing is asked.
6. **The hierarchy, Unix's names** (the owner: "Unix, absolutely"):

   | Path | What | Where |
   |---|---|---|
   | `/` | the system, read-only (`/usr`'s role) | memrofs, the RAM disk |
   | `/bin`, `/sbin` | the commands; `init`, the services and drivers (mynos-ewyy.9) | the RAM disk's |
   | `/lib/ocaml` | the OCaml interfaces and libraries (`OCAMLLIB`) | the RAM disk's |
   | `/share` | fonts (`/share/fonts`), pictures, texts, the CA certificates | the RAM disk's |
   | `/etc` | configuration | the disk's `etc` |
   | `/etc/secrets` | keys and passwords | the disk's `etc/secrets` |
   | `/home/user` | the user's files (`/home` for more users later) | the disk's `home/user` |
   | `/var` | the programs' state: `log`, `trace`, `hwinfo`, `swap`, `cache` | the disk's `var` |
   | `/usr/local` | what `pkg` installs (`bin/`, `pkg/`), the native compiler (`ocaml/`) | the disk's `local` |
   | `/tmp` | temporary | tmpfs |
   | `/mnt`, `/net` | mounted while running: the whole disk (`/mnt/disk0`), sticks (`/mnt/usb0`), other machines (`/net/NAME`) | their services |

   `/etc`, `/home`, `/var`, `/usr/local` are binds of the disk's
   folders. **`/disk` goes**: no program knows its name any more.
7. **The five proposals with what only MyNOS has, all in the first
   version** (the owner):
   - **A. An agent's namespace, widened on approval.** agentd starts a
     task with only what it needs (its project's folder read-write, `/`
     and `/usr/local/ocaml` read-only, a `/tmp` of its own; a named
     profile: `game`, `service`). More is a `bind` asked of `mountd`
     and shown by approvalsd (Telegram too); `ns` says what a task
     sees. `/etc/secrets` does not exist for it. Making a service of
     its real is a separate step: `pkg`, outside its namespace, after
     an approval that shows what goes in.
   - **B. The MyNOS network as folders.** The members' exports appear
     in `/net/NAME` by themselves (`ls /net/ale/disk`), with the
     read-only rule ipcd's bridge already applies to fs/1; `ipc import`
     is a mount too.
   - **C. Every typed service a folder too.** `svcfs` mounts any
     service in `/svc/NAME`: `describe` as `schema.json`, a request as a
     file (`cat /svc/pistat/temperature`). One bridge for all, since
     every service describes itself.
   - **D. Secrets with a keeper.** `secretsd` serves `/etc/secrets`
     and knows who calls (the channels' identity): `llmd` reads
     `llm.env`, another program is refused, an agent's read asks
     approvalsd. `/etc/secrets` is never exported.
   - **E. Mounts in the tracer.** Each `resolve` and `mount` is an
     event: `trace calls` shows `cat /net/ale/disk/x` as cat → mountd →
     ipcd → (network) → ale's fatfs.

## Still open

- The day of the change (to agree with Alessandro and the sessions,
  with the work stopped).

## Plan

1. `mountd`, namespaces, libmynos (decisions 2-5): `fileio.c`'s table
   gone, `mount`/`umount`/`df`/`bind`/`ns`; the measure. Suite: a mount
   and an unmount while running, a child that inherits its parent's
   namespace and one that changes its own, a name registered in a
   namespace not seen outside it. **Built** (mynos-ewyy.1): see the
   last section.
2. The hierarchy, in one commit (decision 6): every program that names
   `/disk` changed; `tools/build-all.sh` makes the new disk; the
   manual, the guides and the suite in the same commit. Then the day of
   the change.
3. Mounted while running: `umsd` in `/mnt/usb0`; sshfsd in `/net/NAME`
   (mynos-rvp5).
4. A, B, D; then C and E (decision 7).

Each step on `next`, with the three builds and the lanes it touches;
the whole suite on the three architectures after step 2.

## Step 1 as built (mynos-ewyy.1)

- **mountd** (`services/mount/mountd.c`, C, like the registry): mount/1
  (`mynos_mount.h`; `Mount` in OCaml): `mount`, `umount`, `bind`,
  `list`, `resolve`, `unshare`. It is `init.rc`'s first line,
  `namespaces mountd`: started with the namespace privilege
  (`MYNOS_PRIV_NS`, which the boot modules have too), and `init` waits
  for its name before the next line. It reads `/etc/fstab` before it
  registers, through the bootstrap's `/`. A package's service cannot
  have the privilege.
- **The kernel** keeps the namespaces and the generations (decision 5);
  that is all it knows of mounts. A namespace no live process is in is
  given back when `mountd` needs room (32 at once).
- **The registry** records each name's namespace: a system's name (0)
  is seen from every namespace, any other only from its own, where it
  hides a system's name like it.
- **The RAM disk has folders**, so that `/etc/fstab` is there: a file's
  name may have them (`createDisk etc/fstab=FILE`), and memrofs lists
  and opens them. `/etc` is the RAM disk's until step 2.
- **libmynos**: the table and its generation, `EROFS` on a read-only
  mount, a folder's mount points listed after its entries (and the
  folders above a deeper one: `/mnt` for `/mnt/usb0`). The kernel's own
  file (the bytecode `ocamlrun` runs when there is no RAM disk) is
  served for its name only, `mynos_bytecode`: the kernel gives it for
  any path, and before `mountd` `/disk` became it (consoled read its
  history from it).
- **The commands** `mount`, `umount`, `bind`, `df`, `ns` (`ns new`):
  one program (`mounts/mount_main.ml`); `df` left the utils package.
- **The suite**: `tests/mounts` (lane a): a mount and an unmount while
  running, a bind, a child in a namespace of its own that mounts and
  registers a name its child sees and its parent does not.
- **Known limits**: a file mapped with `mmap` is opened again by
  `pagerd` by its path, in `pagerd`'s namespace (the system's): mapped in
  a namespace of its own, it is the system's file of that path. A
  restarted `mountd` has only the system's table. The read-only rule is
  libmynos's, not the service's.


## Step 2: where each file goes (mynos-ewyy.2)

The disk (FAT, fatfs) is mounted whole at `/mnt/disk0`; its folders are
bound to the hierarchy (`/etc/fstab`):

```
memrofs  /           ro
tmpfs    /tmp
fatfs    /mnt/disk0
bind /mnt/disk0/etc    /etc
bind /mnt/disk0/home   /home
bind /mnt/disk0/var    /var
bind /mnt/disk0/local  /usr/local
```

`/etc` on the disk hides the RAM disk's `/etc` (its `fstab` is read at
boot, before). The files that were in `/disk` (decided in step 2, on
decision 6's table):

| Before | Now | |
|---|---|---|
| `/disk` (`HOME`, the user's files: notes, `media`, `Music`, `Downloads`, `projects`, `basic`, `roms`, games' saves, `fonts`) | `/home/user` | the user's |
| `.history`, `.sh_history`, `.display`, `.screensaver`, `.dosbox`, `tour.txt`, Ariadne's history and cookies | `/home/user/...` | a user's settings stay in its home, as on Unix |
| `bin/`, `pkg/` | `/usr/local/bin`, `/usr/local/pkg` | what `pkg` installs |
| `ocaml/` | `/usr/local/ocaml` | the native compiler |
| `wifi/` (firmware) | `/usr/local/firmware/wifi` | put there by the card's or stick's maker |
| `hosts`, `address`, `ntp`, `wg0.conf`, `ipc/`, `i2chid.conf`, `agent.env`, `autostart` | `/etc/...` | configuration |
| `.keymap` | `/etc/keymap` | the console's layout: the machine's |
| `llm.env`, `wifi.env`, `telegram.env`, `wg.key`, `approvals.key`, `ssh/` | `/etc/secrets/...` | keys and passwords (`ssh/` whole: its private keys, `passwd`, `known_hosts`) |
| `hwinfo/`, `swap` | `/var/hwinfo`, `/var/swap` | the programs' state |
| `web/` | `/var/www` | httpd's files, as on Unix |
| `bench/`, `.cache`, traces written by default | `/var/bench`, `/var/cache`, `/var/trace` | |

The paths are the programs' own: no program names `/disk` or
`/mnt/disk0` except `fstab` and what looks at the whole disk (`df`).

Known limit of step 2: once the disk's `etc` is bound to `/etc`, the RAM
disk's `/etc/fstab` is hidden (`mount -r memrofs /system` shows it); a
disk's own `/etc/fstab` is not read.


## Step 4 as built (mynos-ewyy.4-.8)

Decided with the owner on 2026-12-11: a namespace that only hid paths in
libmynos would be a convenience, not a fence (a program can speak fs/1
to fatfs by name); the services check their callers.

- **A. An agent's namespace** (mynos-ewyy.4). mountd's *confined*
  namespaces, made from a profile (`/etc/profiles/NAME` on the RAM disk,
  fstab's words and `hide PATH`, `$NAME` variables): request `confine`.
  `task`, agentd's: `/` and `/usr/local` read-only, `/etc` read-only,
  `/etc/secrets` read-only through secretsd (D), `$PROJECT` read-write,
  `/tmp/$TASK` at `/tmp` (its own; without `TASK`, the whole `/tmp`:
  a line with a variable not given is left out; mynos-k633). In a confined
  namespace a `mount` or a `bind` is asked of a person (approvalsd, in a
  thread of mountd's), a hide is never unmounted, `unshare` and `confine`
  only narrow. The file services check: tmpfs, fatfs and sshfs call
  `Fsguard.guard` at each request that names a file: the caller's
  namespace from the kernel, what it sees of the service from mountd
  (`view`), cached by that namespace's generation; names are cleaned
  first (`a/../etc` is `etc`; on FAT capitals do not count, mynos-5nvd).
  Under them, the disks' drivers (block/1: `Block.serve`, and in C
  `mynos_fromSystem`) answer only the system's namespace: a disk's
  sectors are all its files (mynos-bn4n, 2026-12-24; till then a confined
  program could read them). `ns -p PROFILE NAME=VALUE... [COMMAND]`
  runs a command confined. agentd's tasks are confined, each in
  `agents/task-N` in the home of who asks: what their tools run goes through `ns -p`,
  and the files the agent's own tools read and write are checked against
  the profile's table (`profile`). The interactive `agent` stays the
  user's, unconfined.
- **B. The network as folders** (mynos-ewyy.5). `ipc import` of a file
  service mounts it: `/net/MACHINE/disk` (fatfs), `tmp`, `system`; `ipc
  unimport` unmounts it. The imports listed in `/etc/ipc/imports` come
  back at each start of ipcd. A trusted member's exported file services
  come by themselves: ipcd's announcements carry them, and ipcd imports
  (and so mounts) each it hears (mynos-5igf; the announcement's format
  changed: a nettools before 1.12 does not read it). A confined
  program reaches an imported file service only if its table shows some
  folder of it, and then ipcd reads each fs/1 request it carries for it
  and holds it to those folders, as fatfs does (mynos-ma7e).
- **C. svcfs** (mynos-ewyy.6): `/svc/NAME/schema.json` (the description,
  JSON Schemas) and a file for each request that changes nothing and
  takes no argument, made at its first read (module Tools; not by a
  stat: `find /` stats every file, and found svcfs asking itself, stuck
  for good; 10 s at most for an answer). Read-only.
- **D. secretsd** (mynos-ewyy.7): the disk's `etc/secrets` is given by
  fatfs to secretsd alone (so ipcd's bridge never exports it); secretsd
  serves it at `/etc/secrets` to the programs its rules name
  (`/etc/secrets/rules`, else its own: `llm.env` to `llmd@init`, `ssh/`
  to `nettools`, every one to the shells of init, terminals and sshd,
  and to the shells those start).
  Identity is the kernel's name of the caller and, with `@init`, its
  parent being init: a program that only names itself llmd is not
  llmd@init. A confined caller asks a person, each time; the others do
  not wait for that answer (mynos-ru0r, 2026-12-24: a thread for each
  connection; at most 8 questions at once, past them refused).
- **E. The recorder** (mynos-ewyy.8): libmynos marks each open's
  resolution ("resolve PATH: SERVICE NAME", a system call that does
  nothing unless recording), mountd each change of a table; `trace
  calls` shows them before the requests they lead to. A mark is at most
  56 bytes (the kernel's event, `TRACE_DATA`): a long path's is cut.

## The cost of the check (mynos-ewyy.4, measured 2026-12-12)

The owner asked what the file services' check of their callers
(Fsguard, proposal A) costs. `tools/bench-fsguard.sh`: `tests/bench`
on a tmpfs file and a fatfs file, x86-64 under KVM, the whole system
booted, the median of five runs of 500 opens and 500 stats:

| | open and close, tmpfs | stat, tmpfs | open and close, fatfs | stat, fatfs |
|---|---|---|---|---|
| the system's namespace | 15.1 us | 23.4 us | 74.2 us | 97.9 us |
| a namespace of its own (`ns new`) | 15.4 us | 24.4 us | 74.0 us | 85.4 us |
| confined (`ns -p task`) | 20.5 us | 29.7 us | 78.0 us | 90.2 us |

A program of the system's namespace (nearly all of them) pays one
system call (`ns_of`, 0.08 us) a request: within the noise. A namespace
of its own, not confined, pays a second (the generation) and a lookup:
within the noise too (fatfs's stats vary by 10% between runs). A
confined program pays about 5 us an open or a stat on tmpfs (a third
more) and 4 us on fatfs (5%): the name cleaned and compared with its
folders in the service, and its own longer table in libmynos (these
runs do not tell the two apart). Only an agent's tasks are confined.
ipcd reads a proxy's messages only for a confined caller
(`Fsguard.confined`): the others pass as they are. Spawn (814-917 us)
does not move. (The whole system's opens cost more than the minimal
boot's of decision 5, 10.9 us: compare within one table.)

## The RAM disk in folders (mynos-ewyy.9)

The owner, trying the branch (2026-12-12): `ls /` listed the RAM disk
flat, some 250 files (125 OCaml interfaces, 58 programs, some 30
services and drivers, 14 fonts) among the mounted folders. Chosen:
Unix's folders, in the RAM disk itself (memrofs has folders since step
1; `system/Makefile` names each file `FOLDER/NAME=FILE`):

| Folder | What |
|---|---|
| `/sbin` | `init.byte`, `init.rc`, the services and drivers `init.rc` starts |
| `/bin` | the commands: `sh`, `ocamlrun`, `ocamlc.byte`, `mount`, the windows… |
| `/lib/ocaml` | the `.cmi`, `.cma`, `primitives`, `runtime-launch-info` (`OCAMLLIB`) |
| `/share` | `tour.txt`, the logos, `screen.html`, `cacert.pem`; `/share/fonts` |

A bare program name is looked for in `/sbin`, then `/bin`, then the
root (a test's RAM disk keeps its few files there): libmynos's `spawn`,
`init` (a `.byte` of `init.rc`), the OCaml shell's `run`. `ocamlrun`
starts `/sbin/init.byte`, else `init.byte`. `sh`'s `PATH` is
`/usr/local/bin:/bin:/sbin`, `OCAMLLIB` is `/lib/ocaml`. Every name a
program wrote as `/NAME` is now its folder's (`/bin/sh.byte`,
`/lib/ocaml/primitives`, `/share/cacert.pem`…).

## The day of the change (mynos-ewyy.10)

The owner (2026-12-12): the branch goes into `next`, then `main`: the
whole MyNOS moves to the new hierarchy.

- **The disks.** `tools/disk-convert.sh IMG|DIR` moves an old disk's
  files by the step 2 table, rewrites the `/disk` paths of the installed
  packages' commands (`/usr/local/bin`), services
  (`/usr/local/pkg/services`) and `/etc`'s text files, leaves a Pi's
  boot files at the card's root (its one FAT partition is the firmware's
  too), and does nothing on a disk converted already. An image (mtools)
  or a mounted card (a folder). Guide: `doc/guides/new-hierarchy.md`;
  `tests/diskconvert/run.sh`.
- **Generation 2.1.** The packages built before name `/disk` (24 of 36
  on `main`), and a native program carries the libmynos it was linked
  with, whose fixed table had `/disk`: neither runs on the new
  hierarchy. So 2.1 is a native generation (`pkg/pkgdb.ml`, the marker
  in `mynos-lib/src/linux.c`): its own index, `index-2.1.json`, and
  release, `native-2.1`. `pkg-build.sh` raises a package's `min_mynos`
  to 2.1 when it builds for 2.1; `pkg-publish.sh` keeps a bytecode
  package without it out of 2.1's index (a publication from a tree of
  2.0 does not reach 2.1), and, as before, one with it out of 2.0's.
  A MyNOS 2.0 goes on reading `index-2.0.json`, untouched.
- **The order.** On `fs`: the converter, generation 2.1, the suite;
  the native packages built again for 2.1 and everything published
  (the owner's go). Then Alessandro is told (a bead: the guide's steps),
  `fs` goes into `next` and is pushed, `next`'s disks are converted,
  and `next` goes into `main` after the whole suite on the three.

