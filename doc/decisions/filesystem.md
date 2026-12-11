# Decision: the file system's names (mounts, namespaces, the hierarchy)

- **Issues:** mynos-ewyy (epic), its children below; mynos-rvp5 (sshfs)
- **Date:** 2026-12-11
- **Status:** accepted (the owner, on the RFC written with him,
  2026-12-10/11); not yet built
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
   read at boot; `mount`, `umount`, `df` as on Unix. The table in
   `fileio.c` goes.
3. **A namespace per process, from the start**, as Plan 9's: a process
   has its parent's table, inherited at `spawn`, and may change it for
   itself and its children (`bind`, `ns`).
4. **The namespace covers the registry too** (the owner): a process
   sees and registers the service names of its namespace. A service an
   agent writes registers as `task17/NAME`, seen only in the agent's
   namespace, until `pkg` installs it for everyone.
5. **How libmynos asks**: one question to `mountd` at each `open`, or
   the table kept in libmynos with a generation number. Measured first
   (the cost of `open` and of `spawn`, before and after), then chosen.
6. **The hierarchy, Unix's names** (the owner: "Unix, absolutely"):

   | Path | What | Where |
   |---|---|---|
   | `/` | the system, read-only (`/usr`'s role) | memrofs, the RAM disk |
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
- Step 5's choice, after its measure.

## Plan

1. `mountd`, namespaces, libmynos (decisions 2-5): `fileio.c`'s table
   gone, `mount`/`umount`/`df`/`bind`/`ns`; the measure. Suite: a mount
   and an unmount while running, a child that inherits its parent's
   namespace and one that changes its own, a name registered in a
   namespace not seen outside it.
2. The hierarchy, in one commit (decision 6): every program that names
   `/disk` changed; `tools/build-all.sh` makes the new disk; the
   manual, the guides and the suite in the same commit. Then the day of
   the change.
3. Mounted while running: `umsd` in `/mnt/usb0`; sshfsd in `/net/NAME`
   (mynos-rvp5).
4. A, B, D; then C and E (decision 7).

Each step on `next`, with the three builds and the lanes it touches;
the whole suite on the three architectures after step 2.
