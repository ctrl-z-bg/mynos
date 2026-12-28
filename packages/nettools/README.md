# nettools

Network commands for MyNOS: an SSH client and server that work with
OpenSSH, their keys, and small tools for TCP, DNS, the time and domains.

| Command | What it does |
|---|---|
| `ssh [-X] [-p PORT] [-l USER] [-i KEY] [-t\|-T] [USER@]HOST [COMMAND...]` | logs in to an SSH server: a shell, or a command |
| `scp [-P PORT] [-i KEY] [-r] SOURCE... TARGET` | copies files to or from another machine (one side `[USER@]HOST:PATH`) |
| `xbridge [-n NAME] [-s PID] [-v]` | MyNOS's programs on an X screen (`sshd` starts it for `ssh -X`) |
| `sshd [-p PORT] [-F] [-X] [-v]` | the SSH server: others log in to MyNOS, and copy files with scp or sftp |
| `ssh-keygen [-f FILE] [-C COMMENT]` | a new Ed25519 key (`-y`: its public line, `-l`: its fingerprint) |
| `nc HOST PORT`, `nc -l PORT` | a TCP connection, typed into and printed |
| `dig NAME [TYPE] [@SERVER]` | a DNS question: A, AAAA, MX, TXT, NS, CNAME, SOA, PTR, ANY |
| `sntp [SERVER]` | an NTP server's time, and how far off MyNOS's clock is |
| `whois NAME` | who holds a domain (IANA, then the registry it names) |
| `portscan HOST [PORTS]` | which TCP ports answer (`22,80`, `1-1024`; common ones by default) |
| `ipcd [-p PORT] [-s SSHPORT] [-v]` | the bridge to other MyNOS: their services called as if local, over SSH; it finds them on the local network |
| `ipc peers\|exports\|imports`, `ipc trust MACHINE`, `ipc list MACHINE`, `ipc import MACHINE SERVICE...`, `ipc unimport MACHINE SERVICE...` | asks ipcd: the machines (trusted, heard), pairing with one, what is exported, what another machine exports, proxy names |
| `wg up [FILE]`, `wg down`, `wg [show]`, `wg genkey`, `wg pubkey` | WireGuard: MyNOS in a private network with Linux, macOS, phones; `FILE` in wg-quick's format (`/etc/wg0.conf`) |

The agent gets the tool `dns_lookup` (dig).

## SSH

Everything is in OCaml, the cryptography too, with one choice per
algorithm, the ones OpenSSH has preferred since 2014:

- key exchange **curve25519-sha256**, with OpenSSH's *strict kex* (the
  defence against the Terrapin attack);
- keys **ssh-ed25519**;
- cipher **chacha20-poly1305@openssh.com**.

Any OpenSSH from 6.5 on connects, and is connected to. The keys are
OpenSSH's files: a key made here works there and the other way round, as
long as it has no passphrase (not supported yet).

### Logging in to MyNOS

```
mkdir /etc/secrets/ssh
echo alice secret > /etc/secrets/ssh/passwd
service start sshd
```

Then, from another machine: `ssh alice@MYNOS`. sshd and ipcd are services
of `init`'s (1.13): `service start sshd` starts it now, `service on sshd`
at each boot (they are off at boot until then); `init` starts them again
if they end, and `service log sshd` shows what they wrote. On a MyNOS
before the services' management (2.1 before 2026-12-12), `sshd &`. Who may log in:

- where MyNOS has users (`user`; after 2.1): each with its password, or a key in
  its `~/.ssh/authorized_keys`; the session is that user's. What follows is then
  the first user's, under a name that is nobody else's;
- `/etc/secrets/ssh/passwd`: lines `USER PASSWORD`. The passwords are in clear:
  anyone who can read the disk can read them.
- `/etc/secrets/ssh/authorized_keys`: OpenSSH's lines of public keys
  (`ssh-ed25519 AAAA... comment`), good for any user name.

Without either file, `sshd` does not start, and says so. To log in with
your key, put your public line (`~/.ssh/id_ed25519.pub`) into
`authorized_keys`. The easiest way is from the host, before MyNOS
starts, with mtools:

```
mmd -i system/disk.img ::/etc/secrets/ssh                  (once)
mcopy -i system/disk.img ~/.ssh/id_ed25519.pub ::/etc/secrets/ssh/authorized_keys
```

`sshd` makes its key, `/etc/secrets/ssh/ssh_host_ed25519_key`, the first time,
and prints its fingerprint; `sshd -v` also prints each connection,
login and session. A session runs `sh` (or `sh -c COMMAND`) with a
console of its own, as a terminal window does. With a terminal (what
`ssh` asks for when given no command), the line is edited as in the
window, Ctrl-C ends the program `sh` waits for and Ctrl-Z stops it (`fg`
goes on with it; since 1.10, on a MyNOS after 1.0.1). A program that
handles Ctrl-C (`SIGINT`) does what it does with it, and a second Ctrl-C
within a second ends it (since 1.14; before, it was killed at the first).
You get two minutes to log in, and six tries.

The shell is `sh`, MyNOS's, unless `sshd`'s environment names another in
`SHELL` (since 1.15): MyNOX's init gives `/bin/sh`, BusyBox's ash, and a
session runs it (`-sh`, a login shell, or `sh -c COMMAND`) with the `PATH`
`sshd` was given. Its job control works through the session's console: the
foreground group it sets is who gets Ctrl-C and Ctrl-Z.

### Forwarding a port through SSH

`sshd` forwards local ports, OpenSSH's `ssh -L` and `ssh -W`: a server
of MyNOS's that listens on its own address (a VNC server, `httpd`) is
reached from the other machine through the SSH connection, encrypted.
From the other machine:

`ssh -R PATH:PATH` too (since 1.17), for local sockets only: a socket here
that leads to one of the machine that logs in.

```
ssh -L 8080:127.0.0.1:80 alice@MYNOS      then http://127.0.0.1:8080
ssh -W 127.0.0.1:80 alice@MYNOS           stdin and stdout to MyNOS's port 80
```

The forwarding goes to MyNOS itself only (`127.0.0.1`, `localhost`);
`sshd -F` lets it go anywhere MyNOS reaches. When the other side ends
its input (`ssh -W` at the end of a file), the server gets the end and
may still answer (a half close; on a MyNOS older than 2026-12-02 the
connection stays open until one of the two closes it). The other
direction (`ssh -R`) is not there yet.

### From the host, with QEMU

MyNOS is behind QEMU's network: the host reaches its port 22 through a
forwarding, made in QEMU's monitor. To open the monitor, press
Ctrl-Alt-2 in QEMU's window (Ctrl-Alt-1 goes back), or, with
`SERIAL=1 tools/run-demo.sh`, Ctrl-A then C in the terminal. Type:

```
hostfwd_add n0 tcp:127.0.0.1:2222-:22
```

(`n0` is the network `tools/run-qemu.sh` gives MyNOS.) Then, on the host:

```
ssh -p 2222 alice@127.0.0.1
```

The forwarding lasts as long as QEMU. The first time, OpenSSH asks
whether to trust MyNOS's key and remembers it. If MyNOS's disk is made
again, its key changes and OpenSSH refuses it: `ssh-keygen -R
'[127.0.0.1]:2222'` on the host forgets the old one.

### Logging in from MyNOS

```
ssh-keygen                         makes /etc/secrets/ssh/id_ed25519 and .pub
ssh alice@example.org
ssh -p 2222 alice@10.0.2.2 ls      a command
```

`ssh` tries `/etc/secrets/ssh/id_ed25519` and the keys given with `-i`, then asks
for the password. It takes OpenSSH's `-o NAME=VALUE` for the programs that run
it (git's `SendEnv`): `Port`, `User`, `IdentityFile`, `BatchMode` and
`StrictHostKeyChecking` (`accept-new`: a new server's key taken without
asking) are used, the others ignored. It asks only on a terminal: run by a
program (git over ssh), a new server is refused unless `accept-new` says
otherwise, and there is no password. The first time it meets a server, it shows the server's
key and asks whether to trust it. If you answer yes, the key goes into
`/etc/secrets/ssh/known_hosts`. A server whose key has changed is refused. In a
shell, `~.` at the start of a line closes the connection.

### Windows of another machine: ssh -X

```
ssh -X alice@example.org gimp      its windows are MyNOS's
```

The X11 programs started there show their windows here. The package
`xserver` is needed (`pkg install xserver`), and on the other machine an
`sshd` with `X11Forwarding yes` and `xauth`. Each `ssh -X` has an X server of
its own, started at the first program and ended with it; if `DISPLAY` is set
(`:0`), the server it names. `-X` is never on by itself: the programs of that
machine can read each other's windows and keys. After `exit`, `ssh` waits for
the windows still open; Ctrl-C closes them.

Programs that send many pictures go about seven times faster with nettools
compiled for the processor: `pkg optimize nettools` (64-bit machines).

### MyNOS's windows on another machine: ssh -X to MyNOS

From a Linux machine (or any with an X server):

```
ssh -X alice@MYNOS                 then: files &, text notes.txt &
ssh -X alice@MYNOS terminal
```

MyNOS's programs open their windows there, one X window each. It is off
until you allow it, as in OpenSSH: a line `X11Forwarding yes` in
`/etc/ssh/sshd_config` (looked at for each login), or `sshd -X`. MyNOS needs
no graphical session, nor the package `xserver`.

How: `sshd` gives the session an X display (`DISPLAY`, `:10` and up), and
starts `xbridge`, a service that takes windows as MyNOS's display does and
makes them X windows; `MYNOS_DISPLAY` names it. Only that session's programs
may use it. After `exit`, ssh waits for the windows still open.

- The programs are those that `MYNOS_DISPLAY` works for: written in OCaml, as
  MyNOS's own. Those in C (DOSBox, ScummVM, NetSurf) open on MyNOS's screen.
- Copy and paste go both ways: texts (1 MB at most), and PNG pictures (4).
  The programs know by `MYNOS_CLIPBOARD`.
- The sound: X has none, so it needs a way of its own, to the PulseAudio or
  PipeWire of the Linux machine:

  ```
  ssh -X -R /tmp/pulse:$XDG_RUNTIME_DIR/pulse/native alice@MYNOS
  ```

  or, once for all, in `~/.ssh/config` there (OpenSSH 8.4 or later):

  ```
  Host mynos
      ForwardX11 yes
      RemoteForward /tmp/pulse ${XDG_RUNTIME_DIR}/pulse/native
  ```

  Without it, programs play on MyNOS. With it, what they play goes there
  (`MYNOS_SOUND`): tones, the emulators, Euterpe, and what `mediad` decodes
  for them (`play` of an MP3, Orpheus, Ariadne's videos: with a MyNOS from
  mediad's `play_on` on); not a page's Web Audio, nor a microphone.
- Clipboard and sound are for programs built with a MyNOS from 2026-12-25 on;
  an older one uses MyNOS's own.
- Flat colours and plain text are sent small, pictures as they are: a window
  of 1000 x 700 in 0.14 s on a PC.

With an X server of this machine: `xbridge &`, with `DISPLAY` set, then
the `export` lines it prints (`MYNOS_DISPLAY=x0/display` for display `:0`).

### Copying files: scp

OpenSSH's `scp` has spoken SFTP since version 9.0, and so does MyNOS's,
both ways: `sshd` serves SFTP (from `/home/user`), and `scp` speaks it to any
OpenSSH server. From the host, with the forwarding above:

```
scp -P 2222 notes.txt alice@127.0.0.1:          into /home/user
scp -P 2222 -r alice@127.0.0.1:/var/www .      a folder out
sftp -P 2222 alice@127.0.0.1                    a session of commands
sshfs -p 2222 alice@127.0.0.1:/home/user ~/mynos     /home/user as a folder of the host
```

With `sshfs` (Linux, FUSE) MyNOS's `/home/user` is a folder of the host:
files read, written, cut short (`truncate`), renamed (over another too,
as editors save), folders made and removed; `fusermount -u ~/mynos`
lets it go. `tools/sshfs-test.sh` checks it (the suite's lane k).

From MyNOS:

```
scp alice@example.org:report.pdf /home/user/         from a server
scp -r /var/www alice@example.org:backup/      a folder to it
scp -P 2222 /home/user/a.txt /home/user/b.txt alice@10.0.2.2:/tmp/
```

A remote path is from the user's home folder unless it starts with `/`.
SFTP's times and modes are not kept on MyNOS, and files stop at 1 GB.
Until 1.9, a file copied into MyNOS over a longer one kept that one's end,
and a disk that filled up could go unsaid: copy such files again.

### Another machine's files in MyNOS: sshfs

`sshfs` (1.12; mynos-ewyy.3) mounts a folder of another machine, over
SFTP, at `/net/NAME`: every program reads and writes it as its own
files, while `sshfs` runs (in the background, with `&`):

```
sshfs alice@example.org:projects work &      its projects at /net/work
ls /net/work; edit /net/work/notes.txt
sshfs -u work                                 unmounted, sshfs ended
```

Login as `ssh`'s: keys (`-i`), then the password; `-P` another port. The
folder is the user's home if none is named. Each request goes over the
connection as SFTP's (open, read and write at a position, a folder's
names and sizes, remove, mkdir, rmdir, rename); the space free is not
known (`df` says 0). When the connection ends, `/net/NAME` goes with it.

## Services of another MyNOS: ipcd

Every MyNOS service speaks a typed protocol; `ipcd` carries its messages
to another MyNOS, so that `pi400/fatfs`, here, is the Pi 400's files
(doc/decisions/remote-ipc.md in MyNOS's sources; the manual's 9.10).

On the machine that offers: `/etc/ipc/exports`, one service a line,
`full` or `read-only` (only the requests that change nothing, and fs/1's
open for reading); `service start sshd; service start ipcd` (`service on`
for each boot: the network window's Share does both). Nothing else is
reachable.

Finding and trusting: an ipcd that exports announces its machine on the
local network (a UDP broadcast, port 7419: its name, `/etc/ipc/name`,
and its key, sshd's host key, signed). On the other machine, `ipcd &`
and `ipc peers` list it as new; `ipc trust NAME`, typed on both machines,
shows a code on both screens: if it is the same, each key goes into the
other's `/etc/ipc/peers`. (Since 1.24 nobody who stands between can make the
two codes agree; before, they could: with a machine of an older version the
two whole keys are shown, to be compared.) sshd lets those keys log in as the
user `ipc`, only to reach ipcd (no shell, no files). `/etc/ipc/group`
(`NAME SECRET`) keeps to one group's machines (an HMAC on each
announcement).

Where the machine that offers has several users, a program of ale's there is
ale's here: the same name is the same person (since 1.22). `ipc open NAME`, an
administrator's, lets that machine call every service in full, as the system's
own programs; `ipc close NAME` ends it.

(A machine whose disk is ext2 has `ext2` where the others have `fatfs`, in
`exports` and `import`; since 1.18. Its place is `/net/NAME/disk` all the same.)
Then `ipc list NAME`, `ipc import NAME fatfs`: the name `NAME/fatfs` is
now in this machine's registry, and a program connecting to it is served
by the other's fatfs. `/etc/ipc/imports` (lines `MACHINE SERVICE`)
imports at ipcd's start. A machine the broadcast does not reach goes
into `/etc/ipc/peers` by hand, `NAME ADDRESS [SSHPORT [USER]]`, logged
in to with `/etc/secrets/ssh/id_ed25519` as an SSH user, its key in
`/etc/secrets/ssh/known_hosts`.

How: the importing ipcd logs in to the other's sshd (with
`/etc/secrets/ssh/id_ed25519`, the other's key checked in
`/etc/secrets/ssh/known_hosts`) and opens a forwarded channel (ssh -L's) to
the other's ipcd, on 127.0.0.1:7419, which takes links from 127.0.0.1
only. One connection per machine carries numbered channels: open, a
message, close, refused. Calls are at most once: if the connection
drops, a waiting caller gets an error naming the machine, and the
request is not sent again. While another machine calls, the top bar
says IPC.

Each machine proves its key to the other's ipcd when the connection
opens (a signature of a challenge, by the key of `/etc/ipc/peers`), and
an exports line may end with machines' names (`board full pc`): only
those may call. A request that comes before the proof waits for it, 5 s
at most (since 1.8: before, the first request of a new connection was
refused).

Windows on another machine's screen: that machine exports `display
windows` (its own windows and their events only: no viewer of the
screen, no session started or stopped); here, `ipc import NAME display`
and a program started with `MYNOS_DISPLAY=NAME/display`. Its window's
pixels go by value (`Display` sends the 16 x 16 tiles that changed at
each damage; displayd keeps them: display/1's attach_copy and put).
ipcd closes the windows of a program that ended, or of a machine whose
connection went.

Recorded: while the machine's recorder is on, ipcd marks every message
it carries (`bridge >pc q12.3 412`: the 3rd message sent on channel 12
to pc, a frame of 412 bytes; `<` received), counted the same on both
machines, so that `trace -m` joins two machines' recordings, a message
an arrow from one to the other (the manual's 22.8; since 1.5; the bytes
since 1.7, for `trace measure`).

## WireGuard: wg

`wg` (since 1.11) sets up `wg0`, the WireGuard interface of `netd` (a
MyNOS whose netd has it: next, from 2026-12-10), from a file in the
format of Linux's `wg-quick`:

```
mynos:/home/user$ wg genkey > /etc/secrets/wg.key
mynos:/home/user$ wg pubkey < /etc/secrets/wg.key       # for the other machines' files
mynos:/home/user$ wg up                          # /etc/wg0.conf
mynos:/home/user$ wg                             # the peers, their handshakes
mynos:/home/user$ wg down
```

The manual's 9.11 has a whole file and what each line means;
`doc/decisions/wireguard.md` how it works.

## A MyNOS network: net

`net` (since 1.11) joins this machine to a network whose hub runs
`tools/mynos-hubd`, with a code instead of keys: `net join CODE [HUB]`,
then `net invite`, `net members`, `net remove NAME`, `net leave`, and
`net window` (its window, **MyNOS network**; Applications: **nettools**). It
writes `/etc/wg0.conf` (which netd brings up at each boot) and the
members' names in `/etc/hosts`. Joining is SPAKE2 (RFC 9382) on the
code. The manual's 9.11 shows a session; `doc/guides/mynos-network.md`
the whole way; `doc/decisions/wireguard.md` ("Phase 2") the protocol.

## Speed

In QEMU with KVM on a PC, a key exchange takes a few milliseconds and a
whole `ssh` command 0.1 s (0.3 on a Raspberry Pi 4). Files go at about
20 MB/s on the PC, both ways, where MyNOS's runtime has the cipher in C
(from 2026-12-25; since 1.17). On an older one, with the cipher in OCaml's
bytecode, 0.9 MB/s, and 0.15 on the Pi 4; `pkg optimize nettools`, where
there is the native compiler, makes those 6.5 and 1.2 (start `sshd` again
after it). Over a slow network (a Pi 400's Wi-Fi), less.
