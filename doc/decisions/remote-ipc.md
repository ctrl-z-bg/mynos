# Decision: typed IPC between machines

- **Issues:** mynos-3vfk (the epic); .1 this document, .2 the bridge
  (phase 1), .3 remote windows (phase 2), .4 the remote caller's identity
  (phase 3). Transport, later: mynos-o6qh (WireGuard in MyNOS),
  mynos-ihkx (MyNOS in a tailnet).
- **Date:** 2026-12-01
- **Status:** proposed. The direction was chosen by the owner on
  2026-12-01 ("mi piace molto"; on a Tailscale-like connection, "sarebbe
  fantastico"; "procedi come proponi per ipc remoto"). This document is
  for the owner to read before phase 1 is written.

## What it is for

A typed service of one MyNOS called from another as if it were local:
`pi400/fatfs` opened from a PC, the `llmd` of another machine asked, a
sound played on another machine's speakers, an emulator on a Pi driven by
Studio on a PC, a window opened on a Pi's screen in a classroom, the
agent working across machines ("copy the photos from the Pi"). The
recorder shows the calls from one machine to the other: a lesson on
distributed systems with MyNOS as the specimen.

MyNOS is close to it already. Every service speaks a typed protocol
(`Wire`, `Ipc.Make`, the C services through `mynos_wire.h`), a request
and its reply are self-contained bytes, and every service describes
itself (`describe`). Crossing the network is mostly a matter of carrying
bytes.

## The choice: a bridge in user space

Not in the kernel (QNX's Qnet, Amoeba's way): a kernel that sends
messages to other machines needs a network stack, retries and failures in
the kernel, and MyNOS's network is a process (netd). Instead a bridge,
`ipcd`, an ordinary OCaml service without the io privilege, on each
machine:

- **Exports.** `/disk/ipc/exports` names the local services other
  machines may call, each `full` or `read-only` (below). Nothing is
  exported by default.
- **Imports.** For a service of another machine, `ipcd` registers a proxy
  name in the local registry, `MACHINE/SERVICE` (`pi400/fatfs`). A
  program connects to that name as to any service; `ipcd` carries each
  message to the other machine's `ipcd`, which calls the real service and
  carries the reply back.
- **Programs do not change.** `Ipc.Make`'s `connect "pi400/fatfs"`, the C
  services' clients, `describe`: the bytes are the same. The service
  explorer and the agent's `Tools` see remote services by themselves,
  their descriptions crossing the bridge too.
- **The two bridges speak one connection** per pair of machines, with
  every forwarded channel numbered: open (a service's name), a message, a
  reply, close, an error. Calls that wait (`next_event`, `changes`,
  `Recv`, `Accept`) keep their number open until their reply; many go at
  once. A session (`Ipc.open_session`, mynos-85zk.4) is one numbered
  channel with several requests on it.

## What does not cross, and what is done about it

1. **Shared memory.** A message sent with `MYNOS_IPC_SHARED` (a window's
   pixels: display/1's `attach` and `resize`) is a mapping, not bytes.
   Phase 1 refuses such requests across the bridge, with an error that
   says so. Phase 2 translates display/1: the importing `ipcd` keeps the
   window's pixels and sends the rectangles a `damage` names, as vncd does
   (only the tiles that differ); the exporting side keeps a buffer of its
   own that it attaches to its displayd.
2. **The caller's identity.** A service asks `channelPeer` who calls; a
   call through the bridge comes from the exporting machine's `ipcd`.
   Phase 1 opens a separate local channel per remote program, so that
   what a service gives to its caller (a window, a socket, a viewer) is
   held apart, but all of them belong to `ipcd`. Phase 3 gives the remote
   caller an identity (the machine's key, and the process on it) that a
   service can ask for, and decides what services do with it.
3. **Failures.** If the connection drops in the middle of a call, the
   caller gets an `Ipc.Remote_error` that names the machine. The request
   may or may not have been carried out: calls through the bridge are at
   most once, never repeated by the bridge, and a caller that must know
   asks again (as with a network file system).
4. **Order and time.** One connection keeps each channel's messages in
   order; across channels nothing is promised, as locally. A remote call
   costs the network's round trip and the cipher's time (see Transport).

## Who may do what

- **Exports are explicit**, per service, and `read-only` lets through
  only the requests a service's description marks `safe` ("it only reads:
  it changes nothing", already in every typed protocol), and `describe`;
  the others get an error. `safe` alone is not enough for every protocol:
  fs/1's `read`, `seek`, `list` are safe, but `open` is not (it may create
  or truncate a file), and nothing is read without it. A read-only `fatfs`
  needs a rule of its own: `open` let through with the read flag only. So
  an export may carry rules per request, the bridge reading the request's
  arguments as its description shapes them.
- **Who may import**: the machines whose keys the exporting machine
  knows (Transport), as SSH's `authorized_keys`.
- The top bar could say that a service of this machine is being called
  from elsewhere, as it says SHARED/REMOTE for the screen: an open point.

## Transport: replaceable

The bridges need an encrypted, authenticated connection. It is a separate
choice, so that it can change without the rest:

1. **SSH, first.** A subsystem of nettools' sshd, `mynos-ipc` (as `sftp`
   is): the login and the cipher are SSH's (Ed25519 keys, ChaCha20-
   Poly1305), the client side is nettools' ssh. Measured on 2026-12-01:
   sshd ciphers at about 1 MB/s in bytecode, ten times that native on
   AArch64: enough for calls, not for moving large files (scp is there
   for those).
2. **WireGuard, later** (mynos-o6qh): `wgd` gives netd an interface, the
   bridges speak plain TCP over it, and the machine's WireGuard key is
   its identity in phase 3.
3. **A tailnet, the dream** (mynos-ihkx): over WireGuard, Tailscale's or
   Headscale's control protocol and DERP's relays: a MyNOS in the owner's
   tailnet, reachable from anywhere.

## Names of machines

`/disk/ipc/peers`: lines `NAME ADDRESS [PORT]` (the key checked as
`known_hosts` does). An open point: finding the machines of the local
network by themselves (a UDP broadcast, or mDNS) rather than by hand.

The registry's names are 20 characters at most (`MAXNAMELEN`):
`mynoshelper/display` fits, `classroom-pi-12/fatfs` does not. Phase 1
raises it (63, as memrofs's), a small change in the registry and its
clients.

## The command

`ipc`: `ipc peers`, `ipc list MACHINE` (what it exports, from its
registry and descriptions), `ipc import MACHINE SERVICE...` (proxy
names), `ipc exports`. `ipcd` started by hand, or by init.rc's `start`
line when `/disk/ipc` exists.

## Phases and tests

| Phase | What | Estimate |
|---|---|---|
| 0 | this document | half a day |
| 1 | the bridge for request and reply services: exports, imports, waiting calls, `describe`, failures, the registry's longer names, `ipc`; over SSH | 2-3 days |
| 2 | remote windows: display/1 translated by the bridge | 2 days |
| 3 | the remote caller's identity, and what services do with it | 2+ days |

Tests: two MyNOS in QEMU on the user network, B reaching A through a
forwarding of the host's (`10.0.2.2:PORT` to A's 22). A exports `fatfs`
read-only and `llmd` (the suites' fake provider); B lists, reads a file,
is refused a write, asks the model, and sees an error when A stops.
Phase 2: a window of B's program on A's screen, checked with a viewer.

## Impact

- Phase 1 touches no service and not the kernel: `ipcd`, the `ipc`
  command, a subsystem in nettools, the registry's name length.
- Phase 2 adds display/1's translation to the bridge only.
- Phase 3 may need the registry's or the kernel's help to name a remote
  caller (an open point).

## Open points, for the owner

1. The machines found by hand (`/disk/ipc/peers`) or by themselves on the
   local network?
2. Should the top bar say when this machine's services are called from
   elsewhere?
3. `ipcd` started at boot when `/disk/ipc` exists, or only by hand?
4. Rules per export beyond `safe` (as fs/1's `open` for reading needs):
   written in `/disk/ipc/exports`, or built into the bridge for the
   protocols that need them (fs/1 first)?
