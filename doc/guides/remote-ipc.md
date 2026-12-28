# Using one MyNOS from another

**What you get:** from a PC running MyNOS, the files of a Raspberry Pi
running MyNOS, read as if they were the PC's, and a program of the PC
with its window on the Pi's screen. Any typed service can be shared the
same way: the language model's (`llmd`), the sound's, an emulator's.

**What you need:**

- two MyNOS on the same local network (the steps call them `pi400` and
  `pc`; any names do), or two in QEMU (at the end), both built from
  `main` of 2026-12-02 or later (windows on another machine's screen,
  fixed addresses);
- the package `nettools`, 1.3 or later, on both: `pkg install nettools`.

**How long:** ten minutes.

The details of each step are in the manual: 9.9 (SSH), 9.10 (`ipcd`,
`ipc`), 10.2 (the top bar). Why it works this way:
`doc/decisions/remote-ipc.md`.

## 1. Name the machines

On each, once:

```
mynos:/home/user$ mkdir /etc/ipc
mynos:/home/user$ echo pi400 > /etc/ipc/name
```

(and `pc` on the other). Without a name, a machine calls itself
`mynos-` and four letters of its key.

## 2. On the Pi: say what it offers

One service a line, with what the other may do with it:

```
mynos:/home/user$ echo fatfs read-only > /etc/ipc/exports
mynos:/home/user$ echo display windows >> /etc/ipc/exports
mynos:/home/user$ sshd &
mynos:/home/user$ ipcd &
```

- `fatfs read-only`: the Pi's disk, to read; writing, removing, renaming
  are refused. (A card made with `EXT2=1` has `ext2` in place of `fatfs`, here
  and in the commands below.)
- `display windows`: the other machine may open its own windows on the
  Pi's screen and get their keys and clicks; it may not read the screen
  nor type into other windows.

Nothing else of the Pi can be reached. From now on, every ten seconds,
the Pi's `ipcd` tells the local network its name and its key.

## 3. On the PC: find the Pi

```
mynos:/home/user$ ipcd &
mynos:/home/user$ ipc peers
this machine: pc (SHA256:3j+19v80oNcrqFrrJ9snAKTmQBWfnEc/RVHTS+20Ps0)
pi400                192.168.1.40:22       new
```

*new*: heard, not trusted. Anybody can say they are `pi400`; what
counts is the key, and you check it in the next step. If the Pi does
not appear within twenty seconds, see *If something does not work*.

## 4. Pair them: the same code on both

You need both screens. On the PC:

```
mynos:/home/user$ ipc trust pi400
Waiting for pi400, two minutes at most. There, type: ipc trust pc
```

The Pi's console says `ipcd: pc (192.168.1.41) asks to pair: here, ipc trust pc`. On the Pi:

```
mynos:/home/user$ ipc trust pc
Waiting for pc, two minutes at most. There, type: ipc trust pi400
code: 845 438
pc must show the same code. The same (yes/no)?
```

The PC now shows a code too. **Look at the two screens**: if the digits are the same, nobody is in
the middle; answer `yes` on both. If they are not, answer `no` on both, and look for the machine that is
pretending. Each time you begin again the code is another one.

### If one of the two has an older version

An `ipcd` of before nettools 1.24 shows six digits that **prove nothing**: who stands between the two machines
can make them agree. The new one says so, and shows the two keys instead:

```
pi400 has an older version of ipcd, or somebody makes it look so. Its six digits prove
nothing: do not look at them. Compare the two keys, whole:
  pi400's:  SHA256:0E8YylUA3YuXtHt9C43WrETW9bWzidiiRjB6ryhdqXQ
    (there, ipc peers, the first line)
  this one's:  SHA256:3j+19v80oNcrqFrrJ9snAKTmQBWfnEc/RVHTS+20Ps0
    (there, ipc trust pc says it, after "key")
Both the same (yes/no)?
```

Best is to bring the old one up to date first (`pkg upgrade` there), and pair then. If you cannot, compare the two
lines whole, from the first letter to the last; then `yes` on both. Machines that you paired in the past go on as they
are: only the moment of pairing was weak, and only to somebody on the same network. If you have a
doubt about that moment, take the machine's line out of `/etc/ipc/peers` on both, and pair them again.

Each key is now in the other's `/etc/ipc/peers`. The machines log in
to each other's `sshd` as the user `ipc`, which only those keys may
use, and only to reach `ipcd`: trusting a machine gives it no shell and
no files beyond what step 2 exported.

## 5. The Pi's files on the PC

On the PC:

```
mynos:/home/user$ ipc list pi400
fatfs                read-only  Files: open, read, write, list and change the files of ...
display              windows    The display (displayd, in C): the graphical session, ...
mynos:/home/user$ ipc import pi400 fatfs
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
mynos:/home/user$ ipc import pi400 display
pi400/display
mynos:/home/user$ export MYNOS_DISPLAY=pi400/display
mynos:/home/user$ clock &
```

The clock runs on the PC; its window opens on the Pi's screen, where
the Pi's mouse moves it and closes it. `MYNOS_DISPLAY` works like X11's
`DISPLAY`: every program started from that shell opens its windows on
the Pi. A package's program does too once the package is built from
`main` of 2026-12-02 or later; one built before (the games published
in November) still opens its windows on the PC.
`unset MYNOS_DISPLAY` brings them back.

![The PC's clock on the Pi's screen; IPC in the top bar](images/remote-ipc-window.png)

Only what changes travels: the squares of 16 x 16 pixels that differ
from the last time. A game or a clock is quick; a film is not (a whole
640 x 480 window is about a second).

## 7. Check

- The Pi's top bar says **IPC**, in green, while the PC calls its
  services, and for a few seconds after.
- `ipc peers` on the PC says `pi400 ... trusted, connected`.
- End the clock on the PC (`kill` and its number): its window goes from
  the Pi's screen.

![IPC in the top bar](images/remote-ipc-badge.png)

## Trying it in QEMU

Two MyNOS in QEMU, from MyNOS's sources (`tools/build-all.sh` done),
each with a disk of its own. QEMU's usual network gives each MyNOS a
private network of its own, where the other's broadcast never arrives:
so each installs `nettools` there first, then both start on one network
of their own, a QEMU segment, where nobody gives addresses by DHCP: each
has a fixed one, in `/etc/address` (manual 9.2).

1. Two disks (FAT32, 64 MB; `mkfs.vfat` is in dosfstools):

   ```
   you@computer:~/mynos$ for d in a b; do
   >   dd if=/dev/zero of=$d.img bs=1M count=64 && mkfs.vfat -F 32 $d.img; done
   ```

2. Each MyNOS once with the usual network, one after the other:
   `nettools`, the name (step 1) and the address of the segment.

   ```
   you@computer:~/mynos$ DISK=a.img tools/run-demo.sh
   mynos:/home/user$ pkg install nettools
   mynos:/home/user$ mkdir /etc/ipc
   mynos:/home/user$ echo pi400 > /etc/ipc/name
   mynos:/home/user$ echo 10.0.9.1/24 > /etc/address
   mynos:/home/user$ shutdown
   ```

   Then the same with `DISK=b.img`, `pc` and `10.0.9.2/24`.

3. Both on one segment, each in a terminal of its own:

   ```
   you@computer:~/mynos$ NET=1 NETDEV=socket,id=n0,mcast=230.0.0.1:47630,localaddr=127.0.0.1 \
       MAC=52:54:00:00:00:a1 DISK=a.img tools/run-demo.sh
   ```

   and, in the other terminal, the same with `MAC=52:54:00:00:00:a2
   DISK=b.img` (each card its own MAC). `ifconfig` says 10.0.9.1 on the
   first, 10.0.9.2 on the second; there is no Internet on the segment.

Then follow the steps from 2, `a.img` as the Pi and `b.img` as the PC;
`ipc peers` shows `pi400` at `10.0.9.1:22`.

Do not add QEMU's usual network (`-net user`) to the segment: it sees
the packets between the two machines and answers them as if they went
to the Internet, with a reset, and the connections fail.

`tools/run-tests.sh` does the same in lane h (`sec_ipc_pair`: the
addresses in `/etc/address`, steps 2 to 7): if this guide stops
working, the suite says so.

## If something does not work

| You see | What to do |
|---|---|
| `ipc: ipcd is not running` | `ipcd &` on that machine |
| the Pi is not in `ipc peers` | its `ipcd` must run and export something (step 2); both on the same network (a broadcast does not cross a router; in QEMU, the same segment and addresses of one network, `10.0.9.x/24`); the same group, if one has `/etc/ipc/group` |
| `connection reset` or `connection refused` in QEMU | QEMU's usual network is on the segment (`-net user`): take it away |
| the Pi imports from the PC and gets `pc: connection refused` | the importer opens the link, to the exporter's `sshd`: the PC needs step 2 too (its `/etc/ipc/exports` and `sshd &`), not only the Pi |
| `ipc: not_found: no machine called pi400 heard` | as above: `ipc trust` needs the machine heard |
| `pi400: pi400 does not trust this machine yet` | `ipc trust pc` on the Pi (step 4) |
| `pi400: the machine at ... is not the pi400 this one trusts` | another key answers there: the Pi was installed again, or it is another machine. Take its line out of `/etc/ipc/peers` and pair again |
| `read_only: fatfs is exported read-only; ...` | the Pi lets its files be read only (step 2) |
| with `MYNOS_DISPLAY` set, `no graphical session: start it with gui` | the program comes from a package built before 2026-12-02: it does not know `MYNOS_DISPLAY` and asks the PC's own display. Use the system's programs (`clock`, `terminal`) until its package is published again |
| `denied: display is exported for windows only; ...` | the program tried to read the Pi's screen: `windows` does not allow it |
| `sshd: nobody may log in` | write `/etc/ipc/exports` before starting `sshd` (step 2) |

More in the manual, 9.12.

## Machines on other networks

The broadcast reaches the local network only. A machine elsewhere is
written into `/etc/ipc/peers` by hand, `NAME ADDRESS [SSHPORT [USER]]`,
and reached with an SSH key (manual 9.10, *By hand*). WireGuard and a
tailnet, for reaching your machines from anywhere, are planned
(mynos-o6qh, mynos-ihkx).
