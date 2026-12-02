# Using one MyNOS from another

**What you get:** from a PC running MyNOS, the files of a Raspberry Pi
running MyNOS, read as if they were the PC's, and a program of the PC
with its window on the Pi's screen. Any typed service can be shared the
same way: the language model's (`llmd`), the sound's, an emulator's.

**What you need:**

- two MyNOS on the same local network (the steps call them `pi400` and
  `pc`; any names do), or two in QEMU (at the end);
- the package `nettools`, 1.2 or later, on both: `pkg install nettools`.

**How long:** ten minutes.

The details of each step are in the manual: 9.9 (SSH), 9.10 (`ipcd`,
`ipc`), 10.2 (the top bar). Why it works this way:
`doc/decisions/remote-ipc.md`.

## 1. Name the machines

On each, once:

```
mynos:/$ mkdir /disk/ipc
mynos:/$ echo pi400 > /disk/ipc/name
```

(and `pc` on the other). Without a name, a machine calls itself
`mynos-` and four letters of its key.

## 2. On the Pi: say what it offers

One service a line, with what the other may do with it:

```
mynos:/$ echo fatfs read-only > /disk/ipc/exports
mynos:/$ echo display windows >> /disk/ipc/exports
mynos:/$ sshd &
mynos:/$ ipcd &
```

- `fatfs read-only`: the Pi's disk, to read; writing, removing, renaming
  are refused.
- `display windows`: the other machine may open its own windows on the
  Pi's screen and get their keys and clicks; it may not read the screen
  nor type into other windows.

Nothing else of the Pi can be reached. From now on, every ten seconds,
the Pi's `ipcd` tells the local network its name and its key.

## 3. On the PC: find the Pi

```
mynos:/$ ipcd &
mynos:/$ ipc peers
this machine: pc (SHA256:3j+19v80oNcrqFrrJ9snAKTmQBWfnEc/RVHTS+20Ps0)
pi400                192.168.1.40:22       new
```

*new*: heard, not trusted. Anybody can say they are `pi400`; what
counts is the key, and you check it in the next step. If the Pi does
not appear within twenty seconds, see *If something does not work*.

## 4. Pair them: the same code on both

On the PC:

```
mynos:/$ ipc trust pi400
pi400: key SHA256:0E8YylUA3YuXtHt9C43WrETW9bWzidiiRjB6ryhdqXQ
code: 845 438
On pi400, ipc trust pc must show the same code.
The same (yes/no)?
```

Leave it there. The Pi's console says
`ipcd: pc (192.168.1.41) asks to pair: here, ipc trust pc`. On the Pi:

```
mynos:/$ ipc trust pc
pc: key SHA256:3j+19v80oNcrqFrrJ9snAKTmQBWfnEc/RVHTS+20Ps0
code: 845 438
On pc, ipc trust pi400 must show the same code.
The same (yes/no)? yes
pc trusted (/disk/ipc/peers)
```

The code is made from the two machines' keys: if the two screens show
the same, nobody is in the middle. Answer `yes` on both. If they differ,
answer `no` on both, and look for the machine that is pretending.

Each key is now in the other's `/disk/ipc/peers`. The machines log in
to each other's `sshd` as the user `ipc`, which only those keys may
use, and only to reach `ipcd`: trusting a machine gives it no shell and
no files beyond what step 2 exported.

## 5. The Pi's files on the PC

On the PC:

```
mynos:/$ ipc list pi400
fatfs                read-only  Files: open, read, write, list and change the files of ...
display              windows    The display (displayd, in C): the graphical session, ...
mynos:/$ ipc import pi400 fatfs
pi400/fatfs
```

`pi400/fatfs` is now a service of the PC. Any program reaches it as it
reaches its own `fatfs`. In the OCaml toplevel (`ocaml`):

```
# Fs.call (Fs.connect "pi400/fatfs") (Fs.List "");;
- : (string * int) list =
[("Makefile", 1583); ("docs", -1); ("hello.txt", 23); ("ipc", -1);
 ("photos", -1); ("nettools.byte", 619635); ("web", -1); (".sh_history", 91);
 ("ssh", -1); (".history", 4)]
```

The service explorer (the menu's Services) lists `pi400/fatfs` among
the PC's services, and describes it as it describes `fatfs`.

## 6. A window of the PC on the Pi's screen

The Pi's graphical session must be on (`gui` there). On the PC:

```
mynos:/$ ipc import pi400 display
pi400/display
mynos:/$ export MYNOS_DISPLAY=pi400/display
mynos:/$ mines
```

The game runs on the PC; its window opens on the Pi's screen, and the
Pi's mouse plays it. Here, three clicks on the Pi: `MYNOS_DISPLAY` works like X11's `DISPLAY`: every
program started from that shell opens its windows on the Pi.
`unset MYNOS_DISPLAY` brings them back.

![The PC's mines on the Pi's screen; IPC in the top bar](images/remote-ipc-window.png)

Only what changes travels: the squares of 16 x 16 pixels that differ
from the last time. A game or a clock is quick; a film is not (a whole
640 x 480 window is about a second).

## 7. Check

- The Pi's top bar says **IPC**, in green, while the PC calls its
  services, and for a few seconds after.
- `ipc peers` on the PC says `pi400 ... trusted, connected`.
- End `mines` on the PC: its window goes from the Pi's screen.

![IPC in the top bar](images/remote-ipc-badge.png)

## Trying it in QEMU

Two MyNOS in QEMU are each alone on their own network: no broadcast
reaches the other. Put them on one segment, with a small DHCP server
that gives them addresses, from MyNOS's sources on your computer:

First two disks of their own (FAT32, 64 MB; `mkfs.vfat` is in
dosfstools), each with `nettools` installed: start MyNOS once on each
with the usual network, `NET=1 DISK=a.img tools/run-qemu.sh`, and
`pkg install nettools` there.

```
you@computer:~/mynos$ for d in a b; do
>   dd if=/dev/zero of=$d.img bs=1M count=64 && mkfs.vfat -F 32 $d.img; done
```

Then the segment and the two machines:

```
you@computer:~/mynos$ python3 tools/net-peer.py dhcp 230.0.0.1 47630 &
you@computer:~/mynos$ NET=1 NETDEV=socket,id=n0,mcast=230.0.0.1:47630,localaddr=127.0.0.1 \
    MAC=52:54:00:00:00:a1 DISK=a.img tools/run-qemu.sh
```

and, in another terminal, the same with `MAC=52:54:00:00:00:a2
DISK=b.img`. They get 10.0.9.10 and 10.0.9.11, and no Internet. Follow
the steps, one QEMU as the Pi and one as the PC.

This is what `tools/run-tests.sh` does in lane h (`sec_ipc_pair`): if
this guide stops working, the suite says so.

## If something does not work

| You see | What to do |
|---|---|
| `ipc: ipcd is not running` | `ipcd &` on that machine |
| the Pi is not in `ipc peers` | its `ipcd` must run and export something (step 2); both on the same network (a broadcast does not cross a router); the same group, if one has `/disk/ipc/group` |
| `ipc: not_found: no machine called pi400 heard` | as above: `ipc trust` needs the machine heard |
| `pi400: pi400 does not trust this machine yet` | `ipc trust pc` on the Pi (step 4) |
| `pi400: the machine at ... is not the pi400 this one trusts` | another key answers there: the Pi was installed again, or it is another machine. Take its line out of `/disk/ipc/peers` and pair again |
| `read_only: fatfs is exported read-only; ...` | the Pi lets its files be read only (step 2) |
| `denied: display is exported for windows only; ...` | the program tried to read the Pi's screen: `windows` does not allow it |
| `sshd: nobody may log in` | write `/disk/ipc/exports` before starting `sshd` (step 2) |

More in the manual, 9.11.

## Machines on other networks

The broadcast reaches the local network only. A machine elsewhere is
written into `/disk/ipc/peers` by hand, `NAME ADDRESS [SSHPORT [USER]]`,
and reached with an SSH key (manual 9.10, *By hand*). WireGuard and a
tailnet, for reaching your machines from anywhere, are planned
(mynos-o6qh, mynos-ihkx).
