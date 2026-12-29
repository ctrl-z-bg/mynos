# Decision: typed IPC between machines

- **Issues:** mynos-3vfk (the epic); .1 this document, .2 the bridge
  (phase 1), .3 remote windows (phase 2), .4 the remote caller's identity
  (phase 3). Transport, later: mynos-o6qh (WireGuard in MyNOS),
  mynos-ihkx (MyNOS in a tailnet).
- **Date:** 2026-12-01
- **Status:** decided. The direction was chosen by the owner on
  2026-12-01 ("mi piace molto"; on a Tailscale-like connection, "sarebbe
  fantastico"; "procedi come proponi per ipc remoto"), and the four open
  points answered the same day (Decided, at the end).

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
  needs a rule of its own: `open` let through with the read flag only.
  Such rules are built into the bridge, per protocol (fs/1 first), the
  bridge reading the request's arguments as its description shapes them;
  `/disk/ipc/exports` says only `full` or `read-only`.
- **Who may import**: the machines whose keys the exporting machine
  knows (Transport), as SSH's `authorized_keys`.
- **The top bar says it** when a service of this machine is being called
  from elsewhere (`IPC`), as it says SHARED/REMOTE for the screen: `ipcd`
  tells displayd when its first remote channel opens and its last one
  closes.

## Transport: replaceable

The bridges need an encrypted, authenticated connection. It is a separate
choice, so that it can change without the rest:

1. **SSH, first.** The importing `ipcd` logs in to the other machine's
   sshd and opens a forwarded channel (ssh -L's direct-tcpip) to the
   other's `ipcd`, which listens on TCP 7419 and takes links from
   127.0.0.1 only: the login and the cipher are SSH's (Ed25519 keys,
   ChaCha20-Poly1305). Phase 1 chose this over a subsystem of sshd
   (`mynos-ipc`, as `sftp` is), first proposed: sshd did not change (its
   forwarding to this machine is allowed without `-F`), and `ipcd` always
   speaks its frames over a TCP stream, as it will over WireGuard. So
   `ipcd` is part of the package nettools, which has SSH's client.
   Measured on 2026-12-01:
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

The machines of the local network are **found by broadcast**; which of
them are **trusted** is decided by their keys, never by the broadcast.

1. **The announcement.** Every `ipcd` that exports something sends, now
   and then, a UDP datagram to the local network's broadcast address: the
   machine's name, its port, the fingerprint of its Ed25519 key (sshd's
   host key), signed with that key. An announcement with someone else's
   fingerprint fails the signature. A machine that only imports stays
   silent: it listens. Announcements are few (one every some seconds, and
   one at start) and never answered in bursts. netd's UDP already sends
   and receives broadcasts (lwIP's `IP_SOF_BROADCAST` is off): to be
   checked by the tests.
2. **The list.** `ipc peers` shows the machines heard, as **known** (their
   key is in `/disk/ipc/peers`) or **new** (heard, never accepted). A new
   machine cannot be called.
3. **The pairing.** `ipc trust NAME` shows a short code made from the two
   keys, as Bluetooth's pairing does; the other machine shows the same
   code. If they match, the key goes into `/disk/ipc/peers`, which from
   then on works as `known_hosts`. Nothing is called without this step.
4. **The connection** stays SSH's, authenticated by the keys: a forged
   address or a duplicate name is not enough. Two machines announcing
   themselves as `pi400` are both listed, and the one whose key is not
   known stays new.
5. **A group, optional.** A name and a shared secret (`aula-3`): the
   announcement carries an HMAC made with the secret, machines outside the
   group ignore it, and nobody without the secret joins. A classroom does
   not see the next one's machines.

`/disk/ipc/peers` holds lines `NAME ADDRESS [SSHPORT [USER]]` in phase
1, the key being in SSH's `known_hosts`; phase 1b makes them `NAME KEY
[ADDRESS [PORT]]`: an address written by hand reaches a machine the
broadcast does not (another network, QEMU's user network); the key is
checked as `known_hosts` does.

The registry's names are 20 characters at most (`MAXNAMELEN`):
`mynoshelper/display` fits, `classroom-pi-12/fatfs` does not. Phase 1
raises it (63, as memrofs's), a small change in the registry and its
clients.

## The command

`ipc`: `ipc peers` (known and new), `ipc trust NAME`, `ipc list MACHINE`
(what it exports, from its registry and descriptions), `ipc import
MACHINE SERVICE...` (proxy names), `ipc exports`. `ipcd` is started by
hand, for now: not by init.rc.

## Phases and tests

| Phase | What | Estimate |
|---|---|---|
| 0 | this document | half a day |
| 1 | the bridge for request and reply services: exports, imports, waiting calls, `describe`, failures, the registry's longer names, `ipc`; over SSH; fs/1's read-only rule; the top bar's `IPC` | 2-3 days |
| 1b | finding machines: the signed broadcast, `ipc trust` and its code, the optional group | 1 day |
| 2 | remote windows: display/1 translated by the bridge | 2 days |
| 3 | the remote caller's identity, and what services do with it | 2+ days |

Tests: two MyNOS in QEMU on the user network, B reaching A through a
forwarding of the host's (`10.0.2.2:PORT` to A's 22), A written by hand
in B's `/disk/ipc/peers`. Phase 1b needs the two on one segment, where a
broadcast reaches (QEMU's `-netdev socket,mcast=...`, addresses given by
hand): B hears A, lists it as new, is refused a call, trusts it with the
code, calls; a third machine with A's name and another key stays new. A exports `fatfs`
read-only and `llmd` (the suites' fake provider); B lists, reads a file,
is refused a write, asks the model, and sees an error when A stops.
Phase 2: a window of B's program on A's screen, checked with a viewer.

## Impact

- Phase 1 touches no service and not the kernel: `ipcd`, the `ipc`
  command, a subsystem in nettools, the registry's name length.
- Phase 2 adds display/1's translation to the bridge only.
- Phase 3 needed neither the registry nor the kernel: the bridge proves
  machines' keys itself, and services ask it (Phase 3, as built).

## Decided (the owner, 2026-12-01)

1. **Finding machines: by broadcast**, as Names of machines describes it
   (the announcement signed, `ipc trust` with a code, the key deciding,
   the optional group), in phase 1b; addresses by hand remain for what
   the broadcast does not reach.
2. **The top bar says** when this machine's services are called from
   elsewhere (`IPC`).
3. **`ipcd` is started by hand**, for now.
4. **Rules beyond `safe` are built into the bridge**, for the protocols
   that need them (fs/1 first: `open` with the read flag only);
   `/disk/ipc/exports` says only `full` or `read-only`, for now.

The frames, the proof and what lets two versions talk are written down in
`ipc-link.md` (2026-12-28), for programs that are not `ipcd`.

## Phase 1, as built (2026-12-01, mynos-3vfk.2)

- `ipcd` and `ipc` in the package nettools (1.2): `packages/nettools/ipcd.ml`,
  `ipc_main.ml`; `Ssh_client.open_forward`, the client side of a
  forwarded channel. The registry's names: 63 bytes.
- Files: `/disk/ipc/exports` (`SERVICE full|read-only`), `/disk/ipc/peers`
  (`NAME ADDRESS [SSHPORT [USER]]`: phase 1b adds the key), and
  `/disk/ipc/imports` (`MACHINE SERVICE`, imported at the start). The
  login: `/disk/ssh/id_ed25519`; the other's key must already be in
  `/disk/ssh/known_hosts` (ipcd asks nobody: an `ssh` once does it).
- The frames: a length, a kind (hello, open, message, close, refused,
  list, listed), a channel, the payload. The importing side opens a
  channel at a program's first message, one per program's channel; the
  exporting side checks each request (read-only, display/1's attach and
  resize) and connects to the service at the first one that passes.
  Each channel has a thread on each side that waits on it, so calls that
  wait (`next_event`, `Recv`) do not hold the others back, and nothing
  assumes a reply follows each message.
- The top bar's IPC: display/1's `remote_calls` (case 25); ipcd says on
  while another machine has a channel open here or called in the last
  5 s, and again every 10 s (a session started later); displayd forgets
  an ipcd that ended.
- Tests: `tools/run-tests.sh`'s lane b, `sec_ipc`: one MyNOS importing
  its own fatfs and tmpfs as `self/...` through its sshd (the keys made
  in MyNOS as the manual's 9.10 says: ssh-keygen, authorized_keys, one
  ssh answered yes); `tests/ipc/ipctest.ml` describes, lists,
  reads (12 bytes, then 100 000 in pieces), is refused an open for
  writing and a remove (`read_only`) and a service not exported
  (`not_found`). By hand, two QEMU (B reaching A through the host's
  forwarding): the same checks, `ipc list a`, and A stopped: B's next
  call fails with `a: ...` (`ipctest.byte a down`). Not tested yet: a
  call that waits (display/1's `next_event`) across the bridge, and llmd
  exported.

## Phase 1b, as built (2026-12-02, mynos-3vfk.5)

- `packages/nettools/ipc_disc.ml`: the datagrams (UDP 7419: magic, kind
  here or pair, name, SSH port, key, group; the Ed25519 signature; the
  group's HMAC-SHA-256), the code (six digits of SHA-256 of the two keys
  in order), the lines of `/disk/ipc/peers`. No I/O but files, so that
  the host runs it: `tests/nettools/disctest.ml` (19 checks: forged
  signature, changed name, groups, the code both ways, peers' lines).
- **The machine's identity is sshd's host key**, for both roles: it is
  announced, and the importing ipcd logs in with it. ipcd makes it if
  sshd has not.
- **Trust does not give a shell.** A key trusted for IPC is not put into
  `authorized_keys`: sshd has a user `ipc`, whom only the keys of
  `/disk/ipc/peers` may log in as, which has no shell, no command, no
  sftp, and may forward a channel only to 127.0.0.1:7419. sshd starts
  for a machine that only exports (`/disk/ipc/exports`), with nobody in
  `passwd` or `authorized_keys`.
- **Pairing is two halves on each side.** (Changed on 2026-12-28, mynos-cog0: the
  code came from the two keys alone, and proved nothing against who chose them;
  `ipc-link.md`, 7.) `ipc trust NAME` asks the
  other machine to pair (a datagram to it: so a machine that exports
  nothing, and is never announced, is heard by the one it pairs with),
  shows the code, and, on yes, writes the other's key and address into
  peers. The other machine prints `NAME (ADDRESS) asks to pair`; until it
  trusts this one too, this one's calls are refused, with that said.
  Peers' lines: `NAME ssh-ed25519 KEY [ADDRESS [SSHPORT]]`; phase 1's
  `NAME ADDRESS [SSHPORT [USER]]` still work, by hand.
- `ipc peers`: the trusted machines (address, connected) and those heard
  in the last minute, new or asking to pair. A name heard from two keys
  is refused by `ipc trust` until one is renamed.
- Tests: lane h's `sec_ipc_pair`, two MyNOS on one segment (QEMU's
  `-netdev socket,mcast`, `tools/run-qemu.sh`'s NETDEV and MAC; their
  addresses from `tools/net-peer.py dhcp`, a DHCP server on the segment):
  A heard, B refused until A trusts it, the same code on both, tests/ipc
  through the user `ipc`. Not tested in MyNOS: a group (the host's tests
  check its HMAC), two machines of one name.

## Phase 2, as built (2026-12-02, mynos-3vfk.3)

- **Not in the bridge, as first written.** The importing ipcd was to
  map the program's shared pixels and send what a damage names. OCaml's
  `Mynos.recv` copies a message, shared ones too: a mapping needs a new
  runtime primitive, and a package built with one does not start on
  MyNOS 1.0.1 (packages link against `tools/primitives-1.0.txt`).
  nettools would have needed a new system. So the translation is in
  `Display` and displayd, and the bridge carries it unchanged:
  - display/1 got `attach_copy` (26: the window's pixels kept by
    displayd, white), `put` (27: rectangles of 32-bit pixels), and
    `resize_copy` (28);
  - `Display.connect` takes the display's name from `MYNOS_DISPLAY`
    (X11's DISPLAY); a window of a display other than "display" is
    attached by copy, and `damage` compares the window's 16 x 16 tiles
    with a shadow of what it sent, and puts the runs of tiles that
    changed (one call: a list of rectangles).
  Any program that draws through `Display` works remotely, unchanged.
- **The mode `windows`** for `display` (decision 4: rules in the bridge):
  info, create, damage, next_event, destroy, set_title, move, resizable,
  sizes, raw_keys, fullscreen, pointer, attach_copy, put, resize_copy;
  not the viewers (screen_open, frame, inject_*: the screen read and
  driven), not the session (start, stop). `full` allows them, but not a
  viewer with input: since mynos-ljp7 that is vncd's, on its own machine.
  To drive another machine's screen: ssh -L and its vncd.
- **Windows closed when their program ends.** displayd's windows are the
  exporting ipcd's (its process calls), so displayd's own cleaning (a
  dead owner) never comes. The importing ipcd remembers the window of
  each display/1 create it carries, with the program (the channel's
  peer), and destroys it on the other machine when that program has
  ended (every 2 s); the exporting ipcd destroys the windows of a link
  that ended (the other machine gone).
- Tests: lane h's `sec_ipc_pair` goes on with `tests/ipc/wintest.ml`: B
  refused A's screen as a viewer, B's red window seen on A, A's key
  reaching B's program, B's green square (a damage of 40 x 40) seen, the
  window gone when B's program ended.
- Not done: the pointer's shape, the clipboard, and speed: a full
  640 x 480 change is 1.2 MB, about a second over SSH in bytecode.

## Phase 3, as built (2026-12-05, mynos-3vfk.4)

**Who calls.** A service saw every call through the bridge as the
exporting ipcd's. Now it can ask who is behind it: the machine, by the
key it proved, and the program there.

- **The machine proves its key to ipcd itself**, not through sshd: the
  exporting ipcd, which receives sshd's forwarded channels from
  127.0.0.1, could not know which key had logged in. After its hello it
  sends a challenge: 32 random bytes and its own key (frame 7). The
  importing ipcd signs `"mynos-ipc-who/1" ^ nonce ^ the exporter's key`
  with its machine's key (frame 8), and only if that key is the one its
  peers file has for that machine: a proof given to one machine is worth
  nothing to another. The exporter accepts a key of its peers file whose
  signature holds, and names the link by that peer's name. It does not
  depend on SSH: it will hold over WireGuard too.
- **The program**: after each open the importer says the pid and the
  program's name there (frame 9). The machine is proved; the program is
  that machine's word.
- **Older ipcd** ignore frames 7 to 9 either way: their links work, and
  have no identity.
- **A service asks the bridge**, under the name `ipc-caller` (protocol
  caller/1, `Ipc.Caller_protocol`): `Who ch`, `ch` the service's end of
  the caller's channel; the bridge's end is `ch + 1` (the kernel's ids,
  doc/decisions/identity-and-permissions.md). `Ipc.caller` has a field
  `remote`, lazy: asked only when a service looks (`Ipc.remote`), so
  that the others pay nothing; `Ipc.bridged` says a call came through
  the bridge, proved or not. Who `ipc-caller` is, the registry says (its
  owner, asked at most every 2 s). The proof may come after a program's
  first request: the bridge waits for it a few seconds before it answers
  that it has none.
  - It waits in another thread than the link's reader (mynos-yk1a,
    nettools 1.8): the proof comes on the same link, behind the request,
    so a reader that waited held back the proof it waited for, and
    refused the first request of every new link after 3 s. Now the
    reader holds that request, and every frame after it, in order, until
    the proof settles: it holds, it fails, or 5 s after the challenge it
    has not come; then it handles them.
- **What services do with it**, first:
  - exports per machine: `/disk/ipc/exports` lines `SERVICE MODE
    [MACHINE...]`; with machines, only those (as their keys proved) may
    call it; others get `not_allowed`;
  - llmd counts another machine's use apart (`PROFILE@MACHINE` in
    `Usage` and `llm -u`) and holds it to `LLM_<NAME>_REMOTE_DAY_COST`
    a day each, within the profile's own limits;
  - approvalsd writes beside an asker the machine as its key proved it,
    or that none was proved.
- **Tests**: lane h's `sec_ipc_pair`: `tests/ipc/whotest.ml`, A's service
  `whoami` sees B, B's key, B's pid and program; A's approvalsd names B;
  A's `clipboard`, exported to a machine c, refused to B. The network
  test plays a bridge on one machine (`tests/net/fakebridge.ml`): llmd's
  limit for pi400, its use apart, approvalsd naming it.
- **Not yet**: permissions by machine in other services (fatfs's files),
  and a remote caller's own identity beyond its machine (users: done on
  2026-12-26, `remote-users.md`).
