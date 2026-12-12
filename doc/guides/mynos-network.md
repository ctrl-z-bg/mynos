# A MyNOS network between houses

**What you get:** MyNOS machines in different houses (a PC in QEMU, a
Raspberry Pi) that reach each other by name, `pc.mynos`, `pi400.mynos`,
with everything between them encrypted by WireGuard: a page from one's
web server, `ssh`, `nc`, any TCP or UDP. A machine joins with a code of
twelve letters; nobody copies keys.

**What you need:**

- a Linux machine that stays on, the **hub** (here `mynoshelper`, a
  Raspberry Pi), with `wg` (`apt install wireguard-tools`) and root;
  reachable by the others: on their local network, or through Tailscale,
  or at a public address;
- MyNOS built from `next` of 2026-12-10 or later (netd with WireGuard)
  and the package `nettools`, 1.11 or later, on each MyNOS:
  `pkg install nettools`;
- for a house without the hub whose MyNOS are real machines (not QEMU):
  a Linux machine there on the hub's tailnet, for the **relay**.

**How long:** fifteen minutes for the hub, two for each machine.

The manual has the commands (9.11, `wg` and `net`); how it works, and
why this way: `doc/decisions/wireguard.md`.

## 1. The hub (once)

From a checkout of MyNOS, copy the program to the hub, then on the hub
install it as a service:

```sh
scp tools/mynos-hubd you@hub:
ssh you@hub
sudo install -m 755 mynos-hubd /usr/local/bin/mynos-hubd
sudo tee /etc/systemd/system/mynos-hubd.service >/dev/null <<'EOF'
[Unit]
Description=MyNOS network hub (mynos-hubd)
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/mynos-hubd serve
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now mynos-hubd
```

**Check:** `journalctl -u mynos-hubd -n 3` says `mynos0 up: 10.77.0.1, 0
member(s)` and `serving: join on UDP 51821`. `ip -br addr show mynos0`
has `10.77.0.1/24`.

The hub's interface is `mynos0` (Tailscale's and a `wg0` of yours are
left alone), on UDP 51820; joining is on UDP 51821. Its state is in
`/var/lib/mynos-hub`: its key, and `members.json`.

## 2. A code for each machine

On the hub (any user; or, later, on any member: `net invite`):

```sh
mynos-hubd invite
GYVS-Y6D4-Q9C9
```

A code works once, for ten minutes; five wrong tries spend it.

## 3. Name the machine, join

On the MyNOS, once:

```
mynos:/home/user$ mkdir /etc/ipc
mynos:/home/user$ echo pc > /etc/ipc/name
```

(lower-case letters, digits, `-`: the others will reach it as
`pc.mynos`). Then:

```
mynos:/home/user$ net join GYVS-Y6D4-Q9C9 100.68.75.28
net: joining through 100.68.75.28 as pc...
net: pc is 10.77.0.2/24 in the network; its members in /etc/hosts
netd: wg0 up, 10.77.0.2/24, UDP port 49154, 1 peer
netd: wg0: a session with JuaELpGO... (100.68.75.28:51820)
```

The address after the code is the hub's: its Tailscale address
(`100.x`), its local one, or a public one. A machine on the hub's local
network, or on a relay's (step 6), may leave it out: `net join CODE`
asks the network.

Or, in the graphical session, the **MyNOS network** window (Applications:
**nettools**; or `net window`): the code, the hub's address, **Join**.

![The MyNOS network window, joined](images/mynos-network-window.png)

**Check:**

```
mynos:/home/user$ net members
10.77.0.1    hub
10.77.0.2    pc
mynos:/home/user$ ping hub.mynos
reply from 10.77.0.1: time 25 ms
```

From now on netd brings `wg0` up at each boot (`netd: wg0 up at boot`),
as long as `/etc/wg0.conf` is there.

## 4. Use it

With two members, `pc` and `pi400`:

```
pi400:/$ echo "hello from the Pi" > /var/www/index.html
pc:/$ fetch http://pi400.mynos/
hello from the Pi
pc:/$ nc -l 5000                 # and on the Pi: nc pc.mynos 5000
```

Every program reaches the others by name; `httpd`, `sshd` and `ipcd` of
each are reached at its `10.77.0.N`. What goes between two members goes
through the hub (which decrypts and encrypts it again: the hub is
trusted).

The **MyNOS network** window shows the hub (its last handshake, what
went each way) and each member, pinged every 5 seconds: green and its
round trip, or red, silent. A click on a member shows what it shares,
each service with **Import** (`ipc import`), **Remove** once imported
(`ipc unimport`); **Share files** and **Share screen** share this
machine's (they start `sshd` and `ipcd`; a click on a member starts only
`ipcd`). The Services window lists an imported service as `NAME/SERVICE`
once it answers (another machine's may take a few seconds: **Refresh**).

## 5. Invite, remove, leave

| On a member | What it does |
|---|---|
| `net invite` | a code for another machine |
| `net members` | the machines, and `/etc/hosts` brought up to date |
| `net remove NAME` | takes a machine out (any member may: a network is people who trust each other) |
| `net leave` | takes this one out: `wg0` down, `/etc/wg0.conf` deleted |

On the hub: `mynos-hubd members`, `mynos-hubd remove NAME`.

## 6. A house without the hub: the relay

A MyNOS in QEMU reaches the hub through its PC: give `net join` the
hub's Tailscale address and that is all. A Raspberry Pi on the local
network of a house without the hub cannot use Tailscale itself; a Linux
machine of that house that is on the tailnet carries its packets:

```sh
tools/mynos-hubd ponte --hub 100.68.75.28
```

(no root, no keys: it forwards UDP 51820 and 51821 of its local network
to the hub's). Then on the Pi `net join CODE` finds the relay by itself.
To keep it running, a user service:
`systemd-run --user --unit=mynos-ponte tools/mynos-hubd ponte --hub ...`.

## When it fails

| What you see | Why, and what to do |
|---|---|
| `no answer from ...:51821` | The hub is not reached: is `mynos-hubd` running (`systemctl status mynos-hubd`)? Try its other address (local, Tailscale). |
| `no hub or relay answers here` | `net join CODE` alone found nothing on this network: give the hub's address. |
| `the hub does not know this code` | Mistyped, used, or older than ten minutes: a new code. |
| `the name ... is taken` | Another member has it: another name in `/etc/ipc/name`, or `mynos-hubd remove NAME`. |
| `... is there: this machine is in a network already` | `net leave` first. |
| joined, but another member is silent | Is it on (`net members`, the window)? Both need a recent handshake with the hub (`wg`). On the hub, forwarding for `mynos0` is turned on by `mynos-hubd`: `cat /proc/sys/net/ipv4/conf/mynos0/forwarding` is `1`. |
| `host not found` just after joining | netd reads `/etc/hosts` every 2 s: again. |
| a Raspberry Pi, after a reboot, no handshake | Its clock started at 1970, and the hub refuses an older timestamp: mynos-e451 (`sntp` that sets the clock). |
