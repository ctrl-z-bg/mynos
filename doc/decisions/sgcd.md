# Decision: sgcd, services started when used and stopped when not

- **Issues:** mynos-p44u
- **Date:** 2026-12-03
- **Status:** proposed. Open questions at the end, for the owner.

## Why

Every service is started at boot by init (`system/init.rc`), and the
packages' too (`/disk/pkg/services/*.rc`), and stays up for ever: jsd,
mediad, fontd, compd, imaged, llmd take their memory whether a program
uses them or not. Linux does the same thing better for its modules:
loaded when a device or a feature asks for one, unloaded when unused.
MyNOS's services are like modules, and could be treated as such: started
on demand, stopped when no one is using them. A garbage collector of
services, hence the name: **sgcd**. The roots are the running programs,
the references their channels to a service, the collection a stop.

## Where to start a service: on its first connect, not on its lookup

Every client finds a service by name (`mynos_registryLookUp`, C and
OCaml alike), so the registry's lookup is one place to start a service:
a name not registered, and known as a service that can be started, would
start it. Two reasons against it:

- A lookup is not a use. Some programs look a name up only to know
  whether the service is there (`init.ml`'s `display` at shutdown,
  `ipcd.ml`, `basic_main.ml`): they would start what they meant to ask
  about.
- A client keeps the port it looked up (`Ipc.Make`'s client record). A
  service stopped and started again behind a lookup gets a new port; the
  client finds it only through the "service that comes back" path
  (`identity-and-permissions.md`, 8): a failed connect, a lookup again.

The use is the connect. A program that talks to a service connects to its
port; that is the moment to start it, and the port the client already
holds should keep working.

## The choices

### 1. The port outlives the service: sgcd keeps it

Today a port is freed when its owner ends (`__OS_port_freeDead`,
`mynos-core/kernel/ipc/port.c`): the processes waiting to connect are told
`MYNOS_ERR_BROKEN`, and the port's slot gets a new generation. So "start S
and ask it to use port P" is not possible as such: P is gone when the
client knocks. Instead, sgcd holds P while S is down:

1. **At its start**, sgcd reads its list of services (below) and
   registers each one's names itself, through the registry as any
   service does: `js` is a port P, owned by sgcd. The registry and the
   lookup do not change.
2. **A client connects to P** while S is not running: the kernel queues
   the connect on P as it does for any port (`__OS_port_connectToPort`),
   and the client waits in its `connect`. It is never refused.
3. **sgcd sees a connect waiting on P**, starts S, and gives P to S
   (`changePortOwner`, which exists). S listens on P and finds the
   waiting connects there. The client saw a slow connect.
4. **To stop S**, sgcd asks it to (section 4). S agrees, stops
   listening, gives P back to sgcd (`changePortOwner` again), and ends
   with 0. A connect that comes meanwhile waits in P's queue; sgcd sees
   it and starts S again. Nothing is lost between "idle" and the end.

This is a deliberate exception to `identity-and-permissions.md`, 1: a
port's id was made generational so that an old id could never reach a
different process. P outlives S, but on purpose, and P is always served
by the same program: sgcd sees to it.

### 2. What the kernel needs

All in `mynos-core/kernel/ipc/port.c`, small:

- **Waiting for a connect without taking it.** A connect is seen today
  only by `listenPort`, which accepts it: the channel would be sgcd's,
  not S's. A new system call, `waitPorts`: block until one of the
  caller's ports has a connect queued, and say which, without dequeuing
  it.
- **A port's activity:** in `port_t`, the connections accepted and the
  time of the last. And, for each channel, the port it was made from
  (`channel_t` does not record it today), so that the channels open on
  a port can be counted: a long session makes one connect and then talks
  for minutes, and is not idle. A system call reads them: `portActivity
  port -> (connects, last_connect, open_channels)`.
- **Optional: a port that goes back to its keeper when its owner dies.**
  sgcd hands P to S with itself as P's keeper; if S crashes, P is not
  freed but returned to sgcd, its waiting connects still queued. A crash
  is then as transparent as a stop: a request already delivered is lost
  (as today), the next connect waits for the restart. Without it, a
  crash falls back on today's way: `MYNOS_ERR_BROKEN`, a lookup again,
  and sgcd registers a new port for the name.

### 3. How S gets P

Today a service registers its name and gets a new port (`Ipc.serve`,
`Mynos.register`; in C, the registry's `register`). A service sgcd
started asks sgcd instead: "I am S, my port?"; sgcd checks that the
caller (`channelPeer`) is the process it started, and hands it P. This is
in the libraries, `Ipc` (OCaml) and libmynos (C: jsd is in C), behind
`register`: the services' code does not change. A service started by
init, not sgcd, registers as today.

### 4. When to stop: idle ports, and the service's consent

sgcd looks at its services' ports, periodically and when memory runs low
(`mynos_stats`' free pages under a threshold, or a service about to be
started), and finds the idle ones: no channel open on any of S's ports
(the kernel keeps a process's ports, `portList`) and no connect for T
seconds. The least recently used first, when it is memory that is
needed.

An idle port does not mean that S holds nothing: jsd keeps a page's
contexts between calls, with no channel open. The kernel cannot see that,
nor can sgcd. So a stop is **proposed by sgcd and agreed by S**: a
standard request, answered like `describe` by `Ipc.Make` (and the C
library), "may you stop?", answered "yes" (and then step 4 of section 1)
or "no" (jsd: "3 contexts"). A service says yes by default; one that keeps
state for its clients overrides it.

### 5. Who supervises

sgcd starts the services it keeps, so it is their parent: it waits for
them and restarts one that crashes (as init does, 5 times a minute at
most). init keeps the services that are always up: drivers, file
systems, the display, the console, httpd (it listens to the outside),
the shell. init starts sgcd early, before the programs that use its
services.

### 6. The list of services

| | |
|---|---|
| Always up (init) | consoled, tmpfs and clipboard (they hold data), ata, vblkd, fatfs, sdhcid, pagerd, netd, displayd, soundd, httpd, usbd, wifid |
| On demand (sgcd) | jsd, compd, fontd, mediad, imaged, llmd |
| On demand, the largest gain | the packages' services (`/disk/pkg/services/*.rc`) |

A service may register several names: the list maps names to a program,
and one program's names are all handed to it at its start.

## Weak points

- **The first connect waits** for S's start (jsd's QuickJS and its cache:
  to be measured), and `connect` has no timeout.
- **A port queues 10 connects** (`MAXREQ`): an eleventh, while S starts,
  is told `MYNOS_ERR_BUSY`. Clients retry on busy, or a kept port queues
  more.
- **Pids change**: init.rc starts its last programs last "so that the
  other programs keep their pids". Services started on demand get the pid
  that is free at the time; what relies on fixed pids (tests?) must be
  found first.

## Not now

- Dependencies between services: a service sgcd started that connects to
  another simply makes it start, by the same path.
- Restarting a service with a newer version (a package updated) through
  the same hand-over of its ports.

## Order

1. Kernel: `waitPorts`, a port's activity, a channel's port.
2. sgcd: the list, the kept ports, starting on a connect, handing the
   ports; `Ipc` and libmynos asking sgcd for their port. One service
   (compd: stateless, small) on demand.
3. Stopping: the "may you stop?" request, the periodic and the memory
   checks.
4. jsd, mediad, fontd, imaged, llmd; then the packages' services.
5. (If chosen) the port returned to its keeper on a crash.

## Open questions

1. **A port returned to sgcd when its service crashes**: now (one more
   kernel change, crashes become transparent) or later?
2. **The service's consent to a stop**: needed, as jsd's contexts
   suggest, or the port's activity alone?
3. **When to collect**: periodically and under memory pressure, or under
   memory pressure only (nothing stopped while memory is plentiful)?
4. **The list of services**: lines in init.rc (`demand jsd js`), or a
   file per service, as the packages' `.rc` files?
