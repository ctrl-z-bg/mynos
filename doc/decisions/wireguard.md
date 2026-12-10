# WireGuard in netd (mynos-o6qh)

Status: phase 1 done (2026-12-03; against mynoshelper's kernel
WireGuard on 2026-12-10), on the branch `wireguard`. Phase 2 (the hub,
`net join`, invitations), below: built and checked against the `wg`
container (`tools/wg-join-test.sh`) on 2026-12-10; still to be put on
mynoshelper with this PC as the relay. Phase 3 is the suite's test and
the guide.

## What

A MyNOS joins a WireGuard network as any machine does: an interface,
`wg0`, with an address of the network (`10.77.0.2/24`), and peers, each
with its public key, its endpoint and the addresses it owns
(`AllowedIPs`). A packet lwIP sends to one of those addresses travels
encrypted to that peer's endpoint in a UDP datagram; a datagram that
comes to `wg0`'s port is decrypted, checked, and received as from
`wg0`. MyNOS's servers (`httpd`, `sshd`, `ipcd`) are reached at its
address in the network, and its programs reach the other machines'.

## Where: in netd, in C (not a service of its own in OCaml)

The issue first said `wgd`, a service in OCaml that would give `netd`
an interface as `wifid` does. It is in `netd` instead
(`services/net/wg.c`), for three reasons:

- every packet is a function call, not two IPC messages: `netd` already
  holds lwIP, and `wg0` is a second lwIP interface beside the card;
- the cryptography is there: mbedTLS, linked for TLS, has X25519 (PSA)
  and ChaCha20-Poly1305; only BLAKE2s is new (`blake2s.c`, after RFC
  7693, checked against Python's `hashlib`), and HChaCha20 for the
  cookies (checked against draft-irtf-cfrg-xchacha's vector);
- the protocol's timers run in `netd`'s loop, which wakes at least
  every 100 ms already.

## How

- **The protocol**: the WireGuard paper (Donenfeld, revision of
  2020-06-01) and wireguard.com's protocol page: Noise IKpsk2, the
  three messages of the handshake, transport messages with a 64-bit
  counter, a replay window of 2048 bits (RFC 6479, as Linux's), the
  timers of the paper's section 6 (rekey after 120 s or 2^60 messages,
  refuse after 180 s, retry every 5 s for 90 s, a keepalive 10 s after
  data with nothing sent back, a new handshake 15 s after data with
  nothing back, keys dropped after 540 s, `PersistentKeepalive`).
- **Routing**: lwIP's hook `LWIP_HOOK_IP4_ROUTE_SRC` (`wg_hook.h`): an
  address in a peer's `AllowedIPs` goes to `wg0`, unless it is in the
  card's own network or is a peer's endpoint (so that
  `AllowedIPs = 0.0.0.0/0` does not swallow the tunnel's own datagrams
  or the local network). `wg0`'s own network is lwIP's usual route.
- **Received packets** are queued and given to lwIP by `wg_poll`, from
  `netd`'s loop, not from inside the UDP callback: `ip4_input` would
  otherwise run inside `ip4_input` (the card's packet), and lwIP keeps
  the packet being received in globals (`ip_data`).
- **The configuration** is wg-quick's file (`/disk/wg0.conf`), sent
  whole to `netd` (`Net.Wg_up`, request 19), which parses it and
  answers with the line of a mistake. The command `wg` (nettools)
  resolves the `Endpoint` names first: `netd` resolves nothing in it.
  `wg show` (`Net.Wg_show`, 20) is `wg show`'s text; `wg down` (21).
  A configuration that fails leaves the one that runs as it was.
- **Limits**: 16 peers, 8 `AllowedIPs` each, IPv4 only (IPv6 entries
  are skipped), an MTU of 1420. `netd` never sends cookies (it is
  never under the load that asks for them); it answers them.

## Tests

- `tools/run-tests.sh`, `sec_wg` (lane c): against `tools/wg-peer.py`,
  a peer in Python written apart from `wg.c` (its X25519 and
  ChaCha20-Poly1305 checked against the `cryptography` library, its
  HChaCha20 against the draft's vector). A bad configuration; the
  handshake with MyNOS initiating, after a cookie reply (so the mac2
  path); pings both ways; a DNS question over UDP; a second handshake
  with the peer initiating; `wg show`; `wg down`; `wg pubkey` equal to
  Python's.
- `tools/wg-linux-test.sh`, by hand: against Linux's own `wg` and
  wireguard-go in a rootless container (`tools/containers/wg`): both
  handshakes, ping both ways, TCP both ways (a page from Linux's web
  server, `httpd` from Linux's curl), a 3 MB file intact. On
  2026-12-03: 7 of 7. The 120 s rekey was seen by hand (a ping at 130 s
  started a new handshake). Linux's kernel module could not be used in
  a rootless container (it is not loaded, and loading it needs root);
  wireguard-go is WireGuard's own implementation, and the next step
  (phase 1's end) is mynoshelper's kernel WireGuard. On 2026-12-10
  (after next merged in): 7 of 7 again.
- `tools/wg-hub-test.sh`, by hand: against a real machine's kernel
  WireGuard (mynoshelper, a Raspberry Pi with Linux, reached over
  Tailscale: QEMU's user network goes out through the PC's sockets, so
  a Tailscale address needs nothing more). On the hub, an interface of
  its own (`ip link add ... type wireguard`, 10.77.0.1/24, port 51820,
  gone at its next boot) and a web server; `tools/wg-hub-test.sh key`
  gives MyNOS's public key for it, `run HUB:PORT KEY SHA256` the rest.
  On 2026-12-10, all passed: MyNOS's handshake, its ping (~18 ms), the
  hub's page, a 3 MB file intact (SHA-256), a ping after 130 s with a
  new handshake (the rekey); from the hub, while MyNOS stayed up
  (`HOLD`): its ping, curl of MyNOS's httpd, and a handshake of its own
  (the peer removed and added again with its endpoint). Phase 1 is
  done.
- On an Ubuntu host, the AppArmor profile of `/usr/bin/wg`
  (`/etc/apparmor.d/wg`) applies inside containers too, and keeps `wg`
  from wireguard-go's socket and from key files outside
  `/etc/wireguard`: the image has `wg` as `/usr/local/bin/wgt` as well.

## Phase 2: the hub, invitations, `net` (mynos-o6qh.2)

The architecture is the issue's (a hub, relays, members; the page linked
there). Phase 2 is the part that lets a machine join without anyone
copying keys: a code of the hub's, `net join CODE` on MyNOS.

**The pieces.**

- `tools/mynos-hubd` (Python 3, nothing but the standard library and
  `wg`), on the hub (mynoshelper), as root (a systemd unit): `serve`
  keeps the interface (`mynos0`, `10.77.0.1/24`, port 51820; another
  name than Tailscale's and than a `wg0` someone may have) and its peers
  as its members file says, and answers the join and control protocol;
  `invite`, `members`, `remove NAME` are its commands, which ask the
  running `serve` (TCP, 127.0.0.1:51821). Its state is
  `/var/lib/mynos-hub/`: `key` (the private key, 0600) and
  `members.json` (name, public key, address, who invited it, since when).
  It turns on forwarding for `mynos0` alone
  (`/proc/sys/net/ipv4/conf/mynos0/forwarding`): a packet from one
  member to another comes in on `mynos0` and goes out on it again, and
  the hub is not made a router for its other networks.
- `mynos-hubd ponte --hub ADDRESS`: the relay, in a house without the
  hub, on a Linux machine of the tailnet (this PC first, then "kindle"),
  as a user service, without keys or root. It listens on UDP 51820 (WireGuard) and
  51821 (join, discovery) on its LAN and forwards each datagram to the
  hub's same port over Tailscale, from a socket of its own for each LAN
  source (so the hub sees each member at its own endpoint), and the
  answers back; a source unheard for 3 minutes is forgotten.
- On MyNOS, the command `net` (nettools): `join CODE [HUB]`, `invite`,
  `members`, `remove NAME`, `leave`.

**Addresses and names.** The hub is `10.77.0.1`; it gives each new
member the lowest free `10.77.0.N` (2-254). A member's name is its
MyNOS name (`/disk/ipc/name`, ipcd's), unique on the hub (a join with a
name taken is refused). Each member keeps the list: `net` writes it in
`/disk/hosts` between two marker lines (`# net members: begin`/`end`),
`NAME.mynos` and `NAME`, so that `ping pc.mynos` and ipcd's names work.

**Joining.** `net join CODE` finds where to send: the hub given, or a
broadcast `{"t":"where"}` to UDP 51821 answered by a hub or a relay on
the LAN, or, in QEMU (where a broadcast stays in QEMU), `10.0.2.2`,
the PC, if it runs a relay. The address that answered is also the
WireGuard endpoint. Then four datagrams (JSON, binary fields in
base64), with retries:

1. MyNOS → hub: `join1`: the invitation's id (the code's first two
   characters), MyNOS's name, `pA`.
2. hub → MyNOS: `join2`: `pB`, `cB`.
3. MyNOS → hub: `join3`: `cA`, and in a box (ChaCha20-Poly1305) MyNOS's
   WireGuard public key.
4. hub → MyNOS: `join4`, in a box: its address, the hub's public key,
   the members. The hub adds the peer (`wg set`) and its member before it
   answers; the invitation is spent.

MyNOS then writes `/disk/wg0.conf` (its key, made there and never sent;
the hub as its one peer, `AllowedIPs = 10.77.0.0/24`,
`PersistentKeepalive = 25`) and brings `wg0` up.

**The code and SPAKE2.** An invitation is a code of 12 characters
(Crockford's base32, `K7QM-2XRF-9TBD`: 2 the id, 10 the secret, 50
bits), one use, 10 minutes. It is a password for SPAKE2 (RFC 9382) on
edwards25519 (its M and N, compressed; cofactor 8; SHA-256, HKDF,
HMAC): A is the joining machine (its identity its name), B the hub
(`mynos-hub`); `w` = SHA-512("mynos-net-join/1" || code) mod p (the
RFC's MHF is a SHOULD: an online guess is the only attack SPAKE2
leaves, one per session, since the hub's `cB` answers it; five sessions
spend the invitation). The box's
key is HKDF(Ke, "mynos-net-join box"), 32 bytes; nonce 0 from MyNOS, 1
from the hub. So a code read off a screen is enough, and someone who
sees the datagrams learns nothing that lets them guess it offline.
Both sides already have what this needs: Python's integers and
`hashlib`; nettools's `curve25519.ml` (Ed25519's points), `sha2.ml`,
`chacha20.ml`, `poly1305.ml`.

**The members' commands.** Over the tunnel: TCP to `10.77.0.1:51821`,
one JSON line each way. A member is who its source address says
(WireGuard's `AllowedIPs` make it so). `invite` gives a new code (each
member may invite); `members` the list; `remove NAME` takes a member
away (any member may: being a member is being trusted by all); `leave`
removes oneself, then MyNOS deletes `/disk/wg0.conf` and its block in
`/disk/hosts`.

**Remote IPC across the network (mynos-o6qh.7).** ipcd finds machines by
a broadcast on the local network, which does not cross `wg0`, and pairs
them with `ipc trust` and a code compared on both screens. Between
members neither is needed: a member is trusted by all (that is what
joining means). At `net join` a MyNOS gives the hub, in the box, its
ipc key too (sshd's host key, the one ipcd logs in with); `net members`
gives it as well (members of before). The hub hands the keys out with
the members, and `net` writes them in `/disk/ipc/peers` between two
lines of its own (`NAME ssh-ed25519 KEY 10.77.0.N`), taking them out at
`net leave`; a line of the user's for the same name is kept, and wins.
ipcd announces itself to each trusted machine with an address too, not
only by a broadcast, so that `ipc peers` sees the members. What a member
may use is still what the other exports (`/disk/ipc/exports`). The
window shows a member's exports with **Import**, and **Share files**,
**Share screen** (`fatfs read-only`, `display windows`), which start
`sshd` and `ipcd` if ipcd is not running.

**At boot.** `netd` brings `wg0` up itself, once it has an address, if
`/disk/wg0.conf` exists (as `wg up` would). On a Pi, the clock first
(mynos-e451).

**Tests.** `mynos-hubd selftest` (RFC 8032's first key, RFC 9382's M
and N, SPAKE2 on both sides, the box). `tools/wg-join-test.sh`: the hub
in the `wg` container (wireguard-go), MyNOS in QEMU: a malformed code and
a wrong one refused, `net join` (an address, the handshake), the hub by
its name, a page over the tunnel, `net members`, `net invite` from a
member, a reboot that brings `wg0` up from `/disk/wg0.conf`, a second
join refused, `net leave` (on the hub too); 15 of 15 on 2026-12-10. The
relay was tried between two containers (join through it). Then on
mynoshelper with this PC as the relay; the suite's test (hub and relay
in two containers) is phase 3.

## Open

- **The clock**: the initiation carries a TAI64N timestamp, and a
  responder refuses one older than the last it saw from that peer. A
  MyNOS whose clock starts again at 1970 (a Raspberry Pi has no
  real-time clock) is refused by a peer that saw it before, until that
  peer restarts: on a Pi the clock must be set (`sntp` that sets it) before
  `wg up`. In QEMU and on a PC the RTC gives the time.
- Who may call `Wg_up`/`Wg_down`: any program, as any request of
  `netd`'s (doc/decisions/identity-and-permissions.md).
- The hub and its invitations: phase 2, above (mynos-o6qh.2-.4); the
  suite's test and the guide: phase 3.
