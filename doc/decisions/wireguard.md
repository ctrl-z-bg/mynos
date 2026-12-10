# WireGuard in netd (mynos-o6qh)

Status: phase 1 done (2026-12-03), on the branch `wireguard`. Phases 2
and 3 (the hub, `net join`, invitations) are in the issue's design, with
the architecture page linked there.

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

## Open

- **The clock**: the initiation carries a TAI64N timestamp, and a
  responder refuses one older than the last it saw from that peer. A
  MyNOS whose clock starts again at 1970 (a Raspberry Pi has no
  real-time clock) is refused by a peer that saw it before, until that
  peer restarts: on a Pi the clock must be set (`sntp` that sets it) before
  `wg up`. In QEMU and on a PC the RTC gives the time.
- Who may call `Wg_up`/`Wg_down`: any program, as any request of
  `netd`'s (doc/decisions/identity-and-permissions.md).
- `wg up` at boot, and the hub and its invitations (phases 2 and 3).
