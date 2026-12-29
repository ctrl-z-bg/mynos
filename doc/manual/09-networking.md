# 9. Networking

MyNOS has a network: a card, a TCP/IP stack, names, and encrypted
connections. This chapter shows how to look at it (`ifconfig`), how to
reach other machines (`ping`, `host`), how to fetch a page from the web
(`fetch`), how MyNOS checks who it is talking to (certificates), and how
to visit MyNOS from your own computer through its web server, `httpd`.
How the network is built is told in chapter 19 and appendix E.

## 9.1 Before you start

In QEMU, MyNOS has a network card (virtio's; with `VIRTIO=0`, an
NE2000) on QEMU's **user network**: a
small private network that QEMU builds inside itself, with a router, a
name server and a way out to the real network of your computer.

```
   ┌──────────────────────── QEMU ─────────────────────────┐
   │                                                       │
   │   MyNOS  10.0.2.15 ──────── 10.0.2.2  the router ─────┼──► your computer,
   │   (netd: virtio,            10.0.2.3  the name server │    and the Internet
   │    lwIP, TLS)                                         │
   └───────────────────────────────────────────────────────┘
```

`tools/run-demo.sh` gives MyNOS the card unless you ask otherwise
(`NET= tools/run-demo.sh`, with an empty value, boots without one).
At boot, `netd`, the network service, asks for an address by DHCP; if no
answer comes, it takes QEMU's usual `10.0.2.15`. Seen from inside MyNOS,
**`10.0.2.2` is your computer**: a server you start on your computer
(on `127.0.0.1`) is reached from MyNOS at `10.0.2.2`.

Every command in this chapter talks to `netd`. If `netd` is not running,
they say `sh: no network (netd is not running)`.

## 9.2 Step 1: your address — `ifconfig`

Type `ifconfig` at the prompt:

```
mynos:/home/user$ ifconfig
e0: 52:54:00:12:34:56
    address 10.0.2.15 netmask 255.255.255.0
    gateway 10.0.2.2 dns 10.0.2.3
```

The first line is the card's hardware (MAC) address; then the address
MyNOS has on the network, its netmask, the router it sends everything
through, and the name server it asks for names. `ifconfig` takes no
arguments: it only shows, it does not change.

MyNOS asks for its address by DHCP, as nearly every network wants. On a
network without a DHCP server (two machines on a cable, two MyNOS on one
QEMU segment: `doc/guides/remote-ipc.md`) write it in `/etc/address`,
one line, `ADDRESS/BITS [GATEWAY [DNS]]`:

```
mynos:/home/user$ echo 10.0.9.1/24 > /etc/address
```

It takes effect within two seconds (`ifconfig` shows it), and at every
start; `rm /etc/address` goes back to DHCP. Each machine of the
network needs an address of its own (`10.0.9.2/24` on the second).

On a Raspberry Pi 4, 400, 5 or 500 without a cable, the network is the
Wi-Fi. `wifi scan` lists the networks in range, `wifi connect NAME
PASSPHRASE` joins one (WPA2; an open one with an empty passphrase), and
`wifi` alone says whether it is connected. The network joined is
remembered in `/etc/secrets/wifi.env` for the next start, and netd asks it for
an address by DHCP.

`wifi connect NAME` alone asks for the passphrase without showing it:
what is typed goes to the Wi-Fi as it is, and stays out of the shell's
history (Enter alone: an open network). Given on the command line
instead, the passphrase goes in single quotes, as below: the shell reads
the command first, and a `$`, a space, a quote, a `\`, `*`, `?`, `;`,
`&`, `|`, `<`, `>` or a parenthesis would change it before the Wi-Fi
sees it (the network then drops the Pi after the handshake's second
message, as for a wrong passphrase). A name with spaces goes in quotes
too:

```
mynos:/home/user$ wifi connect home 'my passphrase'
connecting to home...
connected to home (remembered in /etc/secrets/wifi.env); the address comes by DHCP (ifconfig)
```

In the graphical session, the top bar's network panel has a **Wi-Fi
networks...** button for the same, in a window.

netd chooses its card at the start: the cable if it has a link, else the
Wi-Fi. A cable plugged in later is taken while the Wi-Fi is not
connected: `wifi off` (or the window's **Turn off**) and, within a
second, the network goes through the cable, with an address by DHCP.
`wifi on` joins the Wi-Fi's network again; netd goes back to the Wi-Fi
at the next start without a cable.

## 9.3 Step 2: is it there? — `ping`

`ping HOST` sends a small packet (ICMP echo) to a machine and waits up to
two seconds for it to come back. It does this three times, a second
apart, or `COUNT` times if you give a number:

```
mynos:/home/user$ ping 10.0.2.2 2
reply from 10.0.2.2: time 0 ms
reply from 10.0.2.2: time 0 ms
mynos:/home/user$ ping example.com
reply from 104.20.23.154: time 10 ms
reply from 104.20.23.154: time 10 ms
reply from 104.20.23.154: time 10 ms
```

A name is first turned into an address (step 3). When a packet does not
come back, the line says why instead (`10.0.2.9: timeout`). Whether
pings reach the Internet depends on QEMU and on your computer: QEMU's
user network passes them on only where the host allows it.

## 9.4 Step 3: names — `host`

`host NAME` asks the name server for a machine's address:

```
mynos:/home/user$ host example.com
example.com has address 104.20.23.154
mynos:/home/user$ host nonexistent.invalid
sh: host not found
```

`example.com` has several addresses, which change: the name server may
give you another one than this book's.

`ifconfig`, `ping` and `host` are built into `sh`: they are typed
requests to `netd` (`Config`, `Ping`, `Resolve` of protocol `net/1`),
made by the shell itself.

## 9.5 Step 4: a page from the web — `fetch`

`fetch URL` asks a web server for a page and prints it. It speaks HTTP
and, for addresses starting with `https://`, HTTPS. It is a small
`curl`:

```
fetch [-i] [-o FILE] [-H 'Name: value']... [-d DATA|@FILE] [-X METHOD] URL
```

| Option | What it does |
|---|---|
| `-i` | print the status line and the headers before the body |
| `-o FILE` | write the body into `FILE` instead of the screen |
| `-H 'Name: value'` | add a header to the request (may be repeated) |
| `-d DATA` | send `DATA` with the request, which becomes a `POST` |
| `-d @FILE` | send the contents of `FILE` |
| `-X METHOD` | use another method (`PUT`, `DELETE`...) |

Options come before the URL. Each request opens one connection and
closes it. An answer that is not HTTP, a name that does not resolve or a
bad certificate ends with `fetch: ` and the reason. The exit status is 0
for an answer below 400, 1 otherwise, 2 for a mistake in the command
line (it then shows its usage).

**Example 1: a file from your computer.** Start a web server on your
computer, in a directory with a file `hello.txt` (for instance `python3
-m http.server 8000 --bind 127.0.0.1`), then in MyNOS:

```
mynos:/home/user$ fetch http://10.0.2.2:8000/hello.txt
hello from the host
```

**Example 2: the headers, and the body into a file.**

```
mynos:/home/user$ fetch -i -o /tmp/ex.html https://example.com/
200 OK
date: Thu, 19 Nov 2026 10:42:54 GMT
content-type: text/html; charset=utf-8
transfer-encoding: chunked
connection: close
server: cloudflare
...
mynos:/home/user$ ls -l /tmp
-rw-r--r--  1     577 2026-12-24 09:32  ex.html
```

Header names are shown in lower case. The body is decoded from
"chunked" transfer; it is never compressed (MyNOS does not ask for it).

**Example 3: sending data.**

```
mynos:/home/user$ fetch -d "q=1" -H "X-Test: yes" https://httpbin.org/post
{
  "headers": {
    "Content-Length": "3",
    "Host": "httpbin.org",
    "User-Agent": "MyNOS",
    "X-Test": "yes"
  },
  "method": "POST",
  "data": "q=1",
  ...
}
```

`fetch` adds `Host`, `User-Agent: MyNOS`, `Content-Length` and
`Connection: close` unless you give them; it adds no `Content-Type`, so
give one with `-H` when the server needs it (`-H 'Content-Type:
application/json'`). Each wait for the server is limited to 30 seconds.

`fetch -o` is also the simplest way to bring a file into MyNOS from your
computer: `fetch -o /home/user/notes.txt http://10.0.2.2:8000/notes.txt`.

## 9.6 Certificates: who is at the other end

An `https://` address is encrypted with TLS (versions 1.2 and 1.3), and
MyNOS checks the server's **certificate** before it sends anything: it
must be signed by an authority MyNOS trusts, and it must name the host
you asked for. The authorities are read from two files:

| File | What it holds |
|---|---|
| `/share/cacert.pem` | Mozilla's list of authorities (from curl's `cacert.pem`), on the RAM disk |
| `/home/user/ca.pem` | your own, if the file exists: PEM certificates, one after the other |

Put in `/home/user/ca.pem` the authority of a server of your own (a test
server with a self-made certificate, a company's proxy). Both files are
read at the first `https://` connection after boot, which takes about a
second and a half; later connections take a few tenths of a second.
`netd` reads them again when `/home/user/ca.pem` changes (its size or date),
at the next `https://` connection.

When the check fails, the request fails, with the reason:

```
fetch: TLS: bad certificate: The certificate is not correctly signed by the trusted CA
```

(The wording after `bad certificate:` is mbedTLS's.) There is no way to
skip the check. MyNOS is a TLS client only: `httpd` (9.7) speaks plain
HTTP, and certificates are not checked for revocation.

## 9.7 MyNOS as a web server — `httpd`

`init` starts `httpd` at boot. It serves the files of `/var/www` over
HTTP on port 80: a directory is shown as a list of links, a file is sent
as it is. `httpd` makes `/var/www` at its first start, empty: what you
put there is on the web, the rest of `/home/user` is not.

**From your computer.** `tools/run-demo.sh` forwards your computer's port
8080 to MyNOS's port 80, if 8080 is free, and says so:

```
run-demo.sh: http://localhost:8080/ is MyNOS's httpd
```

Open `http://localhost:8080/` in your browser, or:

```
$ curl -i http://localhost:8080/
HTTP/1.0 200 OK
Content-Type: text/html; charset=utf-8
Content-Length: 345
Server: MyNOS httpd
Connection: close

<!doctype html>
<html><head><meta charset="utf-8"><title>MyNOS /</title></head>
<body><h1>MyNOS: /</h1>
<ul>
<li><a href="Makefile">Makefile</a></li>
<li><a href="docs/">docs/</a></li>
<li><a href="hello.txt">hello.txt</a></li>
...
```

To use another port, set `HTTP` (`HTTP=9090 tools/run-demo.sh`); with
`HTTP=` (empty) nothing is forwarded. The forwarding listens on
`127.0.0.1` only: other computers cannot reach it.

What `httpd` does, exactly:

- it answers `GET`, and `PUT` and `POST` to receive files (below), with
  HTTP/1.0, and closes the connection after each answer;
- a path containing `..` gets `403 Forbidden`; a missing file `404 Not
  Found`; names starting with `.` are left out of listings;
- the type is guessed from the extension: `.html` and `.htm` are HTML;
  `.txt`, `.ml`, `.mli`, `.c`, `.h`, `.md`, `.rc`, `.bat` and names
  without an extension are text; `.png`, `.jpg`, `.css` have their types;
  the rest is sent as binary data;
- it serves eight connections at once; one that sends nothing for ten
  seconds is closed;
- each request is written to the kernel log (`httpd: 10.0.2.2 GET /
  HTTP/1.1`), not on the screen.

**Files from your computer into MyNOS.** `httpd` also receives files:

```
$ curl -T notes.txt http://localhost:8080/           (/var/www/notes.txt)
$ curl -T photo.png http://localhost:8080/img/a.png  (/var/www/img/a.png)
```

Missing directories are made, and a file of the same name is replaced
once the new one has arrived whole. In the browser, each directory's
listing ends with an **Upload** form, which sends one or more files into
it. Writing is allowed only to the computer QEMU runs on (in QEMU,
connections forwarded from it come from 10.0.2.2), and only to requests
that name MyNOS in `Host` and, if they carry one, in `Origin`, so that
a page of another site, open in your browser, cannot write to
`/var/www`. `httpd -w` allows writing to anyone who can reach it: for a real
network, think first. `.env` files are never written.

Downloading through `httpd` is the way out of MyNOS: a recording
converted for Perfetto (chapter 11) is written to `/var/www` and opened
from your browser.

`httpd` can serve another directory or port: `httpd [-w] [DIR [PORT]]`, for
instance `httpd /tmp 8081 &`, or the whole disk with `httpd /home/user 8081 &`. A program inside MyNOS can reach MyNOS's
own address too: `fetch http://10.0.2.15/`, or `fetch http://127.0.0.1/`,
asks `httpd` (the packets go back in through lwIP's loopback, without the
card). Whatever its
directory, `httpd` serves neither hidden files nor `.env` files, which
hold configuration and keys: they are not sent, nor listed.

`/screen` is not a file: it is the graphical session's screen, in a page
whose client reaches `vncd` through a WebSocket of `httpd`'s (chapter
10.16), for whoever may write here, and for MyNOS itself.

`/approvals` is not a file either: the questions agents ask before they
change things, answered from a browser, once `/etc/secrets/approvals.key` holds
a key (chapter 12, 12.6).

> **THE MyNOS FACTOR — The network is a program you can watch.**
> In MyNOS the TCP/IP stack and the card's driver are one ordinary
> process, `netd`. Type `trace ping 10.0.2.2 1` and the recording shows
> `sh` asking `netd` for a `Ping`, and the card's interrupt (IRQ 9)
> waking `netd`'s thread before the answer goes back. The fourth lesson
> of the Tour (chapter 11) replays exactly this, with words at each step.

## 9.8 Packages — `pkg`

New demos and programs come as packages, from a repository on the web:
`ctrl-z-bg/mynos-packages` on GitHub. `pkg` lists them, installs them on
`/home/user` and removes them:

```
mynos:/home/user$ pkg list
pkg: 27 packages in the index (https://raw.githubusercontent.com/ctrl-z-bg/
mynos-packages/main/index.json)
2048       1.0                   2048, the sliding tile game, in a window ...
...
windtree   1.0                   A tree in the wind: a fractal tree under ...
...
mynos:/home/user$ pkg install 2048
pkg: 2048 1.0: downloading 440320 bytes
  [==============================] 100%  430 KB of 430 KB
pkg: 2048 1.0 installed (its bytecode): 2048
```

While the archive comes, the bar below the first line fills, redrawn in
place, with how much has arrived; when `pkg`'s output goes to a file
(`pkg install 2048 > /tmp/out`) there is no bar, only the lines.

The program goes to `/usr/local/bin`, which is on `sh`'s `PATH`: from a
Terminal window of the graphical session, `2048` starts the game. The
package's files stay in `/usr/local/pkg/2048`. Some packages are commands for
the terminal (`utils` brings `grep`, `sort`, `head` and others), some
need another package, which `pkg` installs first (a story needs the
interpreter that plays it). This manual is a package too: after `pkg
install manual`, `man pkg` prints this command's entry of chapter 13.

The list grows after this book: the packages, with their documentation
up to date, are described on the repository's page,
https://github.com/ctrl-z-bg/mynos-packages.

| Command | What it does |
|---|---|
| `pkg list` | the packages of the index; `installed` beside those on `/home/user` |
| `pkg list -i` | only the installed packages, with their version and how they were installed; it reads `/home/user` alone, without the network |
| `pkg info NAME` | description, version, licence, size, the MyNOS it was built on, whether installed |
| `pkg install NAME...` | download, check, install (again, if it is installed) |
| `pkg install -s NAME...` | the same, compiled from its sources |
| `pkg remove NAME...` | remove the program and its files, and the packages installed only because it needed them; not a package that others need |
| `pkg optimize NAME...` | compile an installed package to native code, here (a Raspberry Pi with the compiler on its card, a 64-bit MyNOS with it on the disk its build made: chapter 13, PKG), unless it is already; `-f` compiles it again all the same; `-u` back to its bytecode |
| `pkg categories` | the categories (productivity, internet, multimedia, games, emulators, programming, system, documentation, demos), each with its packages |
| `pkg list -c CATEGORY` | the packages of one category |
| `pkg search WORD` | the packages whose name, description or category has the word |
| `pkg update` | read the index again |
| `pkg upgrade` | read it, and install the newer versions of the installed packages |
| `pkg check` | every installed package: bytecode, optimized or native, and whether its native programs are there and this MyNOS's; `-o` also tries compiling each one as `pkg optimize` would, nothing installed |

The first command reads the index (`index.json`) and keeps a copy in
`/usr/local/pkg/index.json`; `pkg update` reads it again, to see new
packages and versions. A package is a `tar` archive with its program as
OCaml bytecode, its sources and its licence. `pkg install` checks the
archive's size and its BLAKE2b hash against the index's before it opens
it. Then it looks at the bytecode: if this MyNOS can run it (the same
format of bytecode, and every primitive it calls in the runtime), the
bytecode is installed; if not, `pkg` compiles the sources with `ocamlc`,
which takes some seconds more and gives the same program, made for this
MyNOS. The last word of the line says which happened.

The index can come from elsewhere: `MYNOS_PKG_URL` names another
repository with the same files, for instance one served from your
computer (`MYNOS_PKG_URL=http://10.0.2.2:8000/ pkg list`); the file
`/usr/local/pkg/url`, one line, does the same for every program, the
graphical session's Packages window too (chapter 10, 10.14); `run-demo.sh`
removes a `10.0.2.2` address from it at the next start, unless
`PKG=local` (H.9). Appendix H.9
tells how packages are built and published.

## 9.9 Logging in from afar — `ssh`, `scp`, `sshd` (package nettools)

The package `nettools` (`pkg install nettools`) brings SSH, written for
MyNOS in OCaml, the cryptography too, and a few small tools. Its SSH
speaks with OpenSSH, the SSH of Linux, macOS and Windows, with the
algorithms OpenSSH prefers (curve25519, Ed25519, ChaCha20-Poly1305). It
uses OpenSSH's files for its keys.

**Into MyNOS.** Say who may log in, then start the server:

```
mynos:/home/user$ mkdir /etc/secrets/ssh
mynos:/home/user$ echo alice secret > /etc/secrets/ssh/passwd
mynos:/home/user$ sshd &
sshd: made the host key /etc/secrets/ssh/ssh_host_ed25519_key
sshd: listening on port 22, host key SHA256:bfT8pBMN...
```

`sshd &` runs it from this shell; `service start sshd` has `init` run it
(started again if it ends, its output kept: `service log sshd`), and
`service on sshd` at each boot (chapter 13, SERVICE). The same for `ipcd`.

**The users** (6.14) enter with their passwords, or with a key in their
`~/.ssh/authorized_keys`, each in a session of their own. For the first user
`user password` is enough, and the file above is not needed. That file is the way
from before the users: a line `USER PASSWORD`, in clear, lets in, as the first
user, a name that is nobody's.
`/etc/secrets/ssh/authorized_keys` takes OpenSSH's public lines (`ssh-ed25519
AAAA... name`) instead, for the first user's logins without a password. Each
session gets `sh`, with a console of its own as a terminal window gives.
In QEMU, your computer reaches MyNOS's port 22 once QEMU's monitor
(Ctrl-Alt-2 in its window; with `SERIAL=1`, Ctrl-A then C in the terminal) is told `hostfwd_add n0 tcp:127.0.0.1:2222-:22`:

```
you@computer:~$ ssh -p 2222 alice@127.0.0.1
alice@127.0.0.1's password:
MyNOS sh. help lists the commands, ocaml starts the OCaml toplevel;
mynos:/home/user$
```

**Out of MyNOS.** `ssh-keygen` makes a key, `/etc/secrets/ssh/id_ed25519`, and
prints its public line, for the other machine's `~/.ssh/authorized_keys`.
`ssh USER@HOST` logs in; `ssh USER@HOST COMMAND` runs one command. The
first time, `ssh` shows the server's key and asks whether to trust it.
If you answer yes, it remembers the key in `/etc/secrets/ssh/known_hosts`, and
refuses the server if its key ever changes. Your computer is `10.0.2.2`,
as in 9.1. In a session, `~.` at the start of a line closes it.

**Copying files.** `sshd` also serves SFTP, so your computer's `scp`
and `sftp` reach MyNOS's files: `scp -P 2222 notes.txt alice@127.0.0.1:`
puts the file in `/home/user`, and on Linux `sshfs -p 2222
alice@127.0.0.1:/home/user ~/mynos` makes `/home/user` a folder of your computer. From MyNOS, `scp` copies to and from any SSH
server, `-r` whole folders:

```
mynos:/home/user$ scp alice@10.0.2.2:report.pdf /home/user/
alice@10.0.2.2's password:
/home/user/report.pdf                              120731 bytes      118 KB/s
mynos:/home/user$ scp -r /var/www alice@10.0.2.2:backup/
```

**Reaching MyNOS's servers through SSH.** `sshd` forwards ports: from
your computer, `ssh -p 2222 -L 8000:127.0.0.1:80 alice@127.0.0.1` makes
your port 8000 reach MyNOS's web server through the SSH connection,
encrypted; `ssh -W 127.0.0.1:80 ...` does the same over its standard
input and output. The forwarding goes to MyNOS itself only; `sshd -F`
lets it go anywhere MyNOS reaches.

**The small tools.**

| Command | |
|---|---|
| `nc HOST PORT`, `nc -l PORT` | a TCP connection: what you type goes, what comes is printed |
| `dig NAME [TYPE] [@SERVER]` | a question to the DNS: `dig gmail.com MX`, `dig 10.0.2.2 PTR` |
| `sntp [SERVER]` | the time of an NTP server (`pool.ntp.org`), and how far MyNOS's clock is |
| `whois NAME` | who holds a domain |
| `portscan HOST [PORTS]` | which TCP ports answer: `portscan 10.0.2.2 1-1024` |

### Windows of another machine — `ssh -X`

With the package `xserver` too, X11 programs of a Linux machine show their
windows in MyNOS:

```
ssh -X alice@example.org gimp
```

Each is a window as the others, with its menus, and what is copied goes both
ways. nettools' own page (`man nettools`) says what the other machine needs.

The other way too: allow it on MyNOS, and from Linux MyNOS's own programs open
their windows there, one each, as if they were Linux's:

```
(on MyNOS)   echo "X11Forwarding yes" >> /etc/ssh/sshd_config
(on Linux)   ssh -X alice@mynos files
```

MyNOS's screen has no part in it: a machine without one will do. `sshd` starts
`xbridge`, a service that programs talk to as they do to `displayd`
(`MYNOS_DISPLAY`, as for another MyNOS's screen: 9.10), and that talks X to
the other machine. What is copied goes both ways, and with `ssh -R` the sound
too (`man nettools`). For the whole screen, instead, there is `vncd` (10.16).

## 9.10 Services of another machine — `ipcd`, `ipc` (package nettools)

Every MyNOS service speaks a typed protocol (chapter 16). (A guide, step
by step: `doc/guides/remote-ipc.md`.) `ipcd` carries
those messages to another MyNOS, so that a program here calls a service
there as if it were local: `pi400/fatfs` is the files of the Pi 400, read
from the PC. The connection is SSH's (9.9): its keys say who may come in,
and its cipher protects what goes.

**On the machine that offers.** Say what others may call, one service a
line, `full` or `read-only`, and give the machine a name; then start
`sshd` and `ipcd`:

```
mynos:/home/user$ mkdir /etc/ipc
mynos:/home/user$ echo fatfs read-only > /etc/ipc/exports
mynos:/home/user$ echo pi400 > /etc/ipc/name
mynos:/home/user$ sshd &
mynos:/home/user$ ipcd &
```

(On a machine whose disk is ext2 the service is `ext2`, not `fatfs`:
`echo ext2 read-only`, and `ipc import NAME ext2`.)

Nothing else is reachable (the modes: `full`, `read-only`, and
`windows` for `display`, below). A `read-only` service lets through only the
requests its description marks safe (they change nothing): from `fatfs`,
reading files and directories; opening for writing, removing, renaming
are refused with `read_only`. While it exports something, `ipcd`
announces the machine on the local network every ten seconds: its name
and its key (sshd's, `/etc/secrets/ssh/ssh_host_ed25519_key`), signed.

A line may end with machines' names: `approvals full pc` exports
approvals to the machine `pc` only; another gets `not_allowed`. Each
machine proves its key to the other's `ipcd` when it connects, so the
services there know who calls: the machine, and the program on it (a
service sees it in `Ipc.caller`; `llmd` counts each machine's use and can
limit it, `LLM_<NAME>_REMOTE_DAY_COST`; `approvalsd` names it). A
request that comes before the proof waits for it, 5 seconds at most.

**Finding it, and trusting it.** On the other machine, start `ipcd` and
look:

```
mynos:/home/user$ echo pc > /etc/ipc/name
mynos:/home/user$ ipcd &
mynos:/home/user$ ipc peers
this machine: pc (SHA256:3j+19v80...)
pi400                192.168.1.40:22       new
```

A machine heard is *new*: nothing of it can be called yet. Anybody can
announce a name; what counts is the key. `ipc trust` pairs the two
machines, as Bluetooth does, with a code on both screens. It is typed on both,
each with the other's name:

```
mynos:/home/user$ ipc trust pi400
Waiting for pi400, two minutes at most. There, type: ipc trust pc
code: 845 438
pi400 must show the same code. The same (yes/no)? yes
pi400 trusted (/etc/ipc/peers)
```

`ipcd` on the Pi says `pc (192.168.1.41) asks to pair: here, ipc trust
pc`. The code comes on both once it is typed there too; answer yes on
both if it is the same. If the codes differ, answer no: another machine
is in the middle. (Each side binds itself to a number before it sees the
other's: nobody can make the two codes agree. Before nettools 1.24 they could: with a
machine of an older version `ipc trust` shows no digits, but the two whole keys, to be
compared with what that machine says; or bring it up to date first.) Until
the Pi trusts the PC, the PC's calls are refused (`pi400 does not trust
this machine yet`). Each machine's key is now in the other's
`/etc/ipc/peers`, with the address it was heard at; when it is heard
at another one (DHCP gave it a new address), that one is used: the key
says which machine it is. The machines log in to each other's `sshd` as
the user `ipc`, which that file's keys only may use, and only to reach
`ipcd`: no shell, no files.

Then:

```
mynos:/home/user$ ipc list pi400
fatfs                read-only  Files: open, read, write, list and change ...
mynos:/home/user$ ipc import pi400 fatfs
pi400/fatfs
```

`pi400/fatfs` is now a name of this machine's registry. A program that
connects to it is served by the Pi's `fatfs`: in the toplevel,
`Fs.call (Fs.connect "pi400/fatfs") (Fs.List "")` lists the Pi's disk;
the service explorer and the agent see it as any service.
`/etc/ipc/imports`, lines `MACHINE SERVICE`, imports at `ipcd`'s start.
`ipc unimport pi400 fatfs` takes an import back: the name is given back
to the registry (programs already connected go on until they end) and
its line leaves `/etc/ipc/imports`. `ipc peers`, `ipc exports` and
`ipc imports` show the rest.

**Whose the calls are.** Where the other machine has several users (6.14), a
program of ale's here is ale's there: the same name is the same person, and it
reaches what ale may reach there, within the exports. The first users of the two
machines are the same person too while one of them is still called `user`. A name
the other machine does not have is refused, and the message says so. A service
that a user other than the first serves there is reached by that same user's
programs from here; its line in the other machine's `/etc/ipc/exports` must say
`full`.

To let a machine of yours do everything, open it, on the machine that is called:

```
mynos:/home/user$ ipc open pi400
pi400 is open: any program of it may do here what this system's own can, to every user's files too
(ipc close pi400: no more)
```

The Pi's programs may then call every service here, in full, exported or not,
whoever starts them. Only `/etc/secrets` stays closed. `ipc peers` shows which
machines are open; `ipc close pi400` goes back.

**Windows on another machine's screen.** A program can open its
windows on another MyNOS: that machine exports its display for windows,
and the program is started with the display's proxy name in
`MYNOS_DISPLAY`, as X11's DISPLAY:

```
(on the Pi, which shows)       echo display windows >> /etc/ipc/exports
(on the PC, which runs)        ipc import pi400 display
                               export MYNOS_DISPLAY=pi400/display
                               clock &
```

The clock's window opens on the Pi's screen; the Pi's keys and mouse
reach the program on the PC. A program reads `MYNOS_DISPLAY` through
module `Display`, as it was when it was built: a package built before
2026-12-02 ignores it. The pixels cannot be shared across machines
as they are on one: they go by value, only the 16 x 16 squares that
changed since the last `damage`, so a window that changes little is
quick and a film is not. `windows` lets the other machine open and
drive its own windows, nothing else: it cannot read the screen nor type
into other windows (`full` lets it read the screen; to type and point
there, use `vncd`, 10.16). When the
program ends, or its machine goes, its windows close.

While another machine calls this one's services, the top bar says
**IPC**, as it says SHARED or REMOTE when the screen is watched (10.16).
If the connection drops, a program waiting for an answer gets an error
that names the machine (`pi400: disconnected: ...`): its request may or
may not have been done, and is never sent twice.

**A group.** On a network of many machines (a classroom),
`/etc/ipc/group`, `NAME SECRET` (`aula-3 tre-gatti-blu`), keeps to the
machines with the same line: the others' announcements are ignored, and
nobody without the secret is heard.

**By hand.** The broadcast reaches the local network only. A machine
elsewhere goes into `/etc/ipc/peers` by hand, as `NAME ADDRESS [SSHPORT
[USER]]`: `ipcd` then logs in as that user with `/etc/secrets/ssh/id_ed25519`
(`ssh-keygen`; its public line in the other's `authorized_keys`), and
checks the other's key in `/etc/secrets/ssh/known_hosts` (log in once with
`ssh` first).

In QEMU, each MyNOS is alone on its user network, where no broadcast
reaches another: `doc/guides/remote-ipc.md` puts two on one segment, and
goes through all of this step by step. Or, by hand, through your
computer: on the one that offers, QEMU's monitor `hostfwd_add n0
tcp:127.0.0.1:2222-:22`; on the other, `/etc/ipc/peers` says `a
10.0.2.2 2222`.

## 9.11 A private network — `wg` (package nettools)

WireGuard joins machines in a private network of their own over the
Internet: each one has an address there (`10.77.0.2`), and what is sent
to another one's address travels encrypted, in UDP datagrams, to where
that machine really is. MyNOS speaks it with Linux, macOS, Windows,
phones and routers: the same protocol, the same configuration files.
`netd` does the work (an interface, `wg0`, beside the card); the command
`wg` of `nettools` sets it up.

**The keys.** Each machine has a pair: the private key stays on it, the
public one goes to the others.

```
mynos:/home/user$ wg genkey > /etc/secrets/wg.key
mynos:/home/user$ cat /etc/secrets/wg.key | wg pubkey
yMscA07NF3sLpC7xdZ5BbzjdnJ1FL2JdpA24KJebtxM=
```

**The configuration**, `/etc/wg0.conf`, in the format of Linux's
`wg-quick`: this machine, then each machine it talks to (here one, the
network's hub, whose own configuration names this machine's public key
and `AllowedIPs = 10.77.0.2/32`):

```
[Interface]
PrivateKey = (the line of /etc/secrets/wg.key)
Address = 10.77.0.2/24

[Peer]
PublicKey = +po4G/JsyNyynNR7+NnaMpjkhnoc2n3h1vTG1SiuEFo=
Endpoint = hub.example.org:51820
AllowedIPs = 10.77.0.0/24
PersistentKeepalive = 25
```

`AllowedIPs` are the addresses that go to that peer, and the only ones
it may send from. `Endpoint` is where it is (a name or an address, and
the port); a peer without one is learned when it first comes.
`PersistentKeepalive` sends a word every 25 seconds, so that a home
router keeps the way open; `ListenPort` fixes this machine's port (by
default any). `PresharedKey` adds a key both sides share. wg-quick's
`DNS`, `Table`, `PostUp` and the like are read and ignored.

**Up, and looking at it:**

```
mynos:/home/user$ wg up
netd: wg0 up, 10.77.0.2/24, UDP port 49153, 1 peer
interface: wg0
  public key: yMscA07NF3sLpC7xdZ5BbzjdnJ1FL2JdpA24KJebtxM=
  ...
mynos:/home/user$ ping 10.77.0.1
reply from 10.77.0.1: time 2 ms
mynos:/home/user$ wg
...
peer: +po4G/JsyNyynNR7+NnaMpjkhnoc2n3h1vTG1SiuEFo=
  endpoint: 192.0.2.10:51820
  allowed ips: 10.77.0.0/24
  latest handshake: 12 seconds ago
  transfer: 6.07 MiB received, 224.93 KiB sent
  persistent keepalive: every 25 seconds
```

`wg up FILE` reads another file; `wg down` takes the network away. Every
program reaches the other machines by their addresses, as any other:
`fetch http://10.77.0.1:8080/`, `ssh 10.77.0.1`; and they reach MyNOS's
servers (`httpd`, `sshd`) at `10.77.0.2`.

The private key is the machine's identity in the network: who has the
file can pretend to be it. In MyNOS every program can read every file.

### A MyNOS network: `net` (nettools 1.11)

Writing `wg0.conf` by hand means copying keys between machines. If your
network has a hub (`tools/mynos-hubd` on a Linux machine, as in
`doc/decisions/wireguard.md`), a code is enough. On the hub, or on a
machine already in the network:

```
mynos:/home/user$ net invite
7KQM-2XRF-9TBD
(for 10 minutes, once: on the other machine, net join 7KQM-2XRF-9TBD)
```

On the new machine:

```
mynos:/home/user$ net join 7KQM-2XRF-9TBD
net: joining through 192.168.1.20 as pi400...
net: pi400 is 10.77.0.3/24 in the network; its members in /etc/hosts
netd: wg0 up, 10.77.0.3/24, UDP port 49153, 1 peer
mynos:/home/user$ ping hub.mynos
reply from 10.77.0.1: time 3 ms
```

`net join` finds the hub, or the relay of your house, by asking on the
local network; in QEMU, or when nothing answers, give its address: `net
join CODE 100.68.75.28`. It makes the machine's key (only its public half
leaves the machine), gets an address from the hub, writes
`/etc/wg0.conf`, and puts the members' names in `/etc/hosts`
(`pc.mynos`, or just `pc`). From then on netd brings `wg0` up at each
boot, as long as `/etc/wg0.conf` is there.

| Command | What it does |
|---|---|
| `net join CODE [HUB]` | joins with a code; the machine's name is its ipc name (`/etc/ipc/name`) |
| `net invite` | a code for another machine: one use, 10 minutes |
| `net members` | the machines of the network (and `/etc/hosts` brought up to date) |
| `net remove NAME` | takes a machine out of the network |
| `net leave` | takes this one out: `wg0` down, `/etc/wg0.conf` deleted |
| `net window` | all of it in a window, **MyNOS network** (also from Applications: **nettools**) |

The window shows this machine (its address, the hub's last handshake,
what went each way) and the members, each pinged every 5 seconds: green
and its round trip, or red, silent. Outside a network it asks for a code
and the hub's address; inside, Invite, Refresh, Turn off (`wg0` down,
still a member) and Leave. The guide `doc/guides/mynos-network.md` goes
from the hub's setup to two houses talking.

The code is never sent: the two ends prove to each other that they know
it (SPAKE2), so someone watching the network cannot try codes at leisure.
A wrong code says "the hub does not know this code"; five tries spend it.
Every member may invite and remove: a network is people who trust each
other.

## 9.12 When something does not work

| You see | What it means |
|---|---|
| `sh: no network (netd is not running)` | MyNOS was started without a card (`NET=`), or `netd` did not start: see the log |
| `sh: the network service is not answering` | `netd` ended while you used it |
| `sh: host not found`, `fetch: host not found` | the name server does not know the name, or the computer has no Internet |
| `10.0.2.2: timeout` | no answer to a ping within two seconds |
| `fetch: timeout` | the server did not answer within 30 seconds |
| `fetch: TLS: bad certificate: ...` | the server's certificate is not signed by a trusted authority, or names another host (9.6) |
| `run-demo.sh: port 8080 is busy, no web server forwarding` | another program on your computer uses 8080: choose another with `HTTP=PORT` |
| `pkg: NAME: no such package` | the index does not have it: `pkg list` shows what it has, `pkg update` reads it again |
| `pkg: ...: its BLAKE2b hash is not the index's` | the archive is not the one the index describes: nothing was installed; try again later, or `pkg update` |
| `sshd: nobody may log in` | neither `/etc/secrets/ssh/passwd` nor `/etc/secrets/ssh/authorized_keys` has a line (9.9) |
| `WARNING: THE HOST KEY HAS CHANGED` | the server is not the one `ssh` met before: someone may be in the middle; if the server was installed again, take its line out of `/etc/secrets/ssh/known_hosts` |
| `ssh: permission denied (publickey,password)` | the server took neither the key nor the password |
| `ipc: ipcd is not running` | start it: `ipcd &` (9.10) |
| `ipc: pi400's key is not known: ssh to ... once first` | `ipcd` does not ask whether to trust a machine: `ssh` to it once, and answer yes |
| `ipc: not_found: no machine called pi400 heard` | its `ipcd` does not run, exports nothing, is on another network or in another group (9.10) |
| `pi400: pi400 does not trust this machine yet` | on pi400, `ipc trust` this machine's name (9.10) |
| `pi400: the machine at ... is not the pi400 this one trusts` | another key answers at that address: another machine, or the Pi was installed again (take its line out of `/etc/ipc/peers` and pair again) |
| `ipc: no key: make one with ssh-keygen` | a machine written by hand: `ipcd` logs in with `/etc/secrets/ssh/id_ed25519` |
| `not_found: fatfs is not exported` | the other machine's `/etc/ipc/exports` does not name the service |
| `wg: line 4: [Interface] has no ...` | a name the configuration may not have, at that line (9.11) |
| `wg: this netd has no WireGuard` | MyNOS is older than 2026-12-03 |
| `wg up` works, `latest handshake` never comes | the other machine does not know this one's public key, or its `AllowedIPs`, or `Endpoint` is wrong, or a firewall blocks its UDP port |
| `read_only: fatfs is exported read-only; ...` | the other machine lets the service be read only |
| `not_allowed: approvals is not exported to this machine` | the other machine's exports line names other machines (9.10) |
