# Decision: managing the services (start, stop, at boot, logs)

- **Issues:** mynos-td2l (follow-up: mynos-q03m, services of one's own at
  boot: sshfs mounts, Studio's)
- **Date:** 2026-12-12
- **Status:** asked by the owner (2026-12-11); the choices below agreed
  with him on 2026-12-12 (the window: a tab of Services; optional drivers
  may be off at boot; the boot in two phases, the boot's pids changed
  once).
- Extends `package-services.md` (supervisor/1) and
  `service-providers.md`.

## The question

init starts what `init.rc` and the packages' `.rc` files name, and
supervisor/1 starts, stops and restarts it. Missing: choosing what starts
at boot (the system's optional services and drivers too: httpd, llmd,
wifid, uvcd...), a service's state at a glance (since when, how many
restarts, its memory), its output, and one place for all of it, a command
and a window.

## MyNOS's principles here

- **The kernel does not change.** All of it is init's policy, and a
  service's (logd's).
- **By IPC, typed.** supervisor/1 grows requests at its end: what was
  there answers as before, a pkg or a package that asks the old ones is
  not touched.
- **The user's choices are a text file in /etc.** The system's defaults
  stay in the RAM disk (`/sbin/init.rc`); going back to them is taking a
  line out.

## The choices

1. **The boot in two phases.** `/etc` is on the disk, and the disk comes
   once its driver and fatfs are up. `init.rc` gets a line `await disk`:
   what is before it (mountd, consoled, tmpfs, clipboard, the disks'
   drivers: ata, vblkd, sdhcid, usbd, umsd; fatfs, secretsd, svcfs,
   pagerd, logd) starts at once, as before; then init waits for the disk
   (fatfs serves, or fatfs ended: no disk), 3 s at most, and reads
   `/etc/services`; then the rest, in order, but what is off. A disk later
   than 3 s (a slow USB stick): the rest starts as the defaults say, and
   the choices are applied when the disk comes (what is off is stopped),
   said in the log. A boot without a disk waits the 3 s. The boot's pids changed once
   (2026-12-12); they are the same on every machine again.
2. **Essential: what is before `await disk`, and the shell** (`respawn
   sh.byte`; not fontd, respawned too).
   It can be restarted, never stopped nor turned off. Everything after
   may be turned off at boot, drivers too (wifid, iwmd, uvcd,
   hidpadd...); the system's services may be stopped now (until the next
   boot, or `start`), the drivers not (kill's line): off at boot only.
3. **`/etc/services`**, the user's, one line each:
   - `off NAME`: not started at boot (a system's service, a driver, a
     package's);
   - `on NAME`: started at boot (a package's service declared `manual`).
   A line taken out (`service default NAME`): the default again. A name
   that is not a service: kept, and said in the log. The file is read at
   boot and at each request that changes it; supervisor/1 writes it.
4. **A package's service may be declared off at boot**: a spec's
   `MANUAL_SERVICES`, lines `NAME PROG.byte ARGS` (NAME: a program with
   many commands has a service for each: nettools's `sshd`, `ipcd`), in
   package.json as `manual_services`, a field the pkgs before it do not
   read: they install the package without those services, as they were
   (agent2's advice: a MIN_MYNOS cannot tell a 2.1 before this from one
   after). In a `.rc`: `manual -n NAME PROGRAM ARGS`, and `start -n NAME`
   for a named one at boot; old `.rc` files read as they did.
5. **Dependencies, said, not enforced.** `init.rc` says what needs what
   (`needs NAME NAME...` lines: uvcd needs usbd, mediad soundd...);
   turning off or stopping a service that others need answers with their
   names, and `service` and the window ask before doing it (`-f`: at
   once).
6. **logd: each service's output.** Most services write their messages
   to the kernel's log (`Mynos.log`, "httpd: serving ..."): logd follows
   it, and a line is a service's by its first word (its name or its
   program's, from `init.rc` and the packages' `.rc`), `init`'s lines by
   the pid they name. What the services of the second phase and the
   packages' write on their output goes to logd too: `init` starts them
   with `MYNOS_CONSOLE=svcout`, logd's console service (console/1, as a
   terminal window's), which writes it on as before (the screen, the
   serial log: the suite reads it there); `init` tells logd which service
   a pid is (svclog/1's `name`, accepted from the process's parent only).
   logd keeps the last 300 lines of each service and appends them to
   `/var/log/services/NAME.log` (256 KB, then `NAME.log.1`). Its protocol
   svclog/1, as `svclog`: `lines NAME N`, `names`. Essential, in the
   first phase.
7. **supervisor/1's new requests**: `details` (each service: name,
   command, package, pid, state, essential, driver, at boot and its
   default, since when, restarts, what it needs and what needs it), `on
   NAME`, `off NAME`, `default NAME` (the at-boot choice; the reply:
   the details, and the services that need it), and `stop` allowed on
   the system's services that are not essential.
8. **The command**: sh's `service`:
   `service` or `service list` (a table: name, state, at boot, pid,
   since, restarts, package), `service status NAME`, `service
   start|stop|restart NAME...`, `service on|off|default NAME...` (`-f`:
   no question about what needs it), `service log NAME [N]`.
9. **The window**: Services gets a tab, "Manage": the list (state as a
   colour, at boot, pid, since, restarts, memory from the process table),
   Start, Stop, Restart, an "At boot" switch and "Default"; below, the
   selected one's log, live. The first tab stays what it was (the typed
   services and their requests).
10. **nettools' sshd and ipcd** are declared (`manual -n sshd`, `manual
    -n ipcd`): off at boot unless turned on; the network window starts
    them through supervisor/1, so init restarts them and logd keeps their
    output.

## Found on the way

- `service restart httpd` left it ended: the new httpd found port 80
  still taken (netd lets a dead listener's port go a moment later) and
  ended with 0. httpd now waits for the port, 5 s, at start.
- Processes are named after the program, not the command (`nettools`,
  not `sshd`): mynos-32ji.

## What it does not do

- Start a service when it is first used (sgcd, not pursued).
- Order by dependencies: `init.rc`'s order is the order, as before.
- Users: MyNOS has one; any process may ask, as for kill (the drivers
  and the essential ones excepted).
- The first phase's services' logs (their output reaches the screen and
  the serial log as before).
