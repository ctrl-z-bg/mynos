# Appendix E. Services and their protocols

Appendix A ends where the kernel hands the machine over to its first
programs. This appendix is about what those programs build: the
services. It explains the idea, the common language the services speak
(typed IPC), how `init` starts and supervises them, then each service,
with its requests as the code defines them; it ends with what is left of
2002, and the known limits.

## E.1 A service is a process

The file systems, the disk driver, the console, the network and the
display are ordinary processes. Each registers a **name** with the
registry; a client looks the name up, gets a **port**, connects to it,
sends a request and waits for the reply on the **channel** the
connection opened (appendix C). Nothing else ties a client to a service:
a service that ends and comes back, or another program that answers
under the same name with the same protocol, is the same service to its
clients. Three rules follow:

- **The kernel says who calls.** A service learns the pid at the other
  end of a channel from the kernel (`channelPeer`, call 26), never from
  the request. Descriptors, sockets, windows and names belong to the
  process that made them; a request naming someone else's is refused.
- **A service must survive any client.** A malformed message or a
  request of another protocol gets an error reply, and the service goes
  on.
- **One connection per call.** Connect, send one request, receive one
  reply, free the channel. A request that has to wait (a key, a packet, a
  window event) keeps its channel open until the service can answer. A
  client that calls often may keep its channel instead, as a **session**
  (since December 2026: `Ipc`'s `open_session`, `session_call`; the
  service's `serve_sessions` serves each in a thread of its own, the
  caller asked once): the same messages, without a channel made and
  freed per call (jsd's calls to a page's DOM, `dom/1`, on the
  `browser` branch;
  `doc/decisions/typed-ipc.md`, "Sessions").

## E.2 The common language: typed IPC

Until November 2026 each service had its own protocol: C structs of
32-bit fields, a status code, the data in a second message. Typed IPC
(`doc/decisions/typed-ipc.md`) replaced them all. A protocol is an OCaml
module: a GADT of requests indexed by the type of their reply, the
codecs, an identifier with a version (`"fs/1"`), a summary and the list
of its requests. `Ipc.Make (P)` (`mynos-lib/ocaml/ipc.ml`) turns it into
a client (`connect`, `call`) and a server loop (`serve`), and the type
checker ties each request to its reply on both sides:

```ocaml
let c = Fs.connect "fatfs" in
let entries : (string * int) list = Fs.call c (Fs.List "docs")
```

**The wire format** (`Wire`, `mynos-lib/ocaml/wire.mli`) is written by
hand rather than taken from `Marshal`, whose reader trusts its input:

| Value | Bytes |
|---|---|
| `int` | zigzag, then LEB128: 7 bits a byte, low bits first, the high bit set on all bytes but the last. A value beyond the reader's `int` (31 bits in OCaml on i386) is an error. |
| `bool` / `unit` | one byte, 0 or 1 / nothing |
| `string` | its length as an `int`, then its bytes |
| `float` | IEEE 754 double, 8 bytes, little endian |
| `option` | a `bool`, then the value if present |
| `list`, `array` | the count as an `int`, then the elements |
| tuples, records | the components in order |
| variants | the case number as an `int`, then the case's value |

A count or a length is never accepted beyond the bytes left in the
message, so a malformed message cannot make a service allocate much.

**A request** is the protocol's identifier (a `string`), the request's
case number and its arguments. **A reply** is a `result`: case 0 and the
value, or case 1 and an error message. `Fs.Read (3, 16384)` and two
possible replies:

```
  request   08 66 73 2F 31   04       06      80 80 02
            └── "fs/1" ───┘  case 2   fd 3    max 16384
            (length 4 → zigzag 8)             (zigzag 32768: three bytes)

  reply     00   04 68 69                 Ok "hi"
  reply     02   12 6E 6F 74 5F ...       Error "not_found..."
            (case 1 → zigzag 2; length 9 → zigzag 18)
```

**Errors** travel as text that starts with a name and a colon
(`not_found: ...`, `exists: ...`). On the OCaml side an exception raised
by a handler becomes the error reply, and the client raises
`Ipc.Remote_error (service, message)`.

**Every service describes itself.** A message whose identifier is
`"describe"`, with nothing after it, is answered with the protocol's
description: identifier, summary, and for each request its case, name,
documentation, the **shapes** of its arguments and reply (their
structure, as data), and whether it is **safe** (it only reads).
`Ipc.describe "net"` returns it. The service explorer window builds a
form for any request from it; module `Tools` turns it into tools a
language model can call. The tests compare the descriptions the C
services send with the OCaml modules', so a protocol written twice
cannot drift.

**The C side** is `mynos-lib/include/mynos_wire.h`: a writer, a reader
that sets `r->error` on a malformed message instead of failing, and
`wire_reply_description`, which takes shapes in the notation used in the
tables below: `U B I F S` for the basic types, `O<x>`, `L<x>`, `(x,y)`
for tuples, `name:x` for a named argument, `V(0:a=x,1:b=y)` for variants.

**The server loop** of `Ipc.Make` takes one request at a time: it waits
at most a second for it (a client that sends nothing must not stop the
service), asks the kernel for the caller's pid and `io` privilege,
answers and frees the channel. A service that keeps requests waiting
uses `decode` and `reply` instead. **The client** looks the name up
once; if connecting fails, it looks it up again for up to three seconds
while `init` restarts the service. A request is never sent twice.

> **THE MyNOS FACTOR — A service is a value you can call.**
> In the OCaml toplevel (`ocaml`, from `sh`),
> `Block.call (Block.connect ()) (Block.Read (0, 1))` returns the disk's
> first sector as a `string`, checked by the type checker. A program
> that has never seen a protocol can ask any service for its description
> and call it from JSON. Unix offers a byte stream and an `ioctl`
> number; MyNOS offers a typed function.

## E.3 How the system starts its services

The kernel starts three boot modules (A.2): the **registry**,
**memrofs**, and **`ocamlrun`**, which runs `init.byte` from the RAM
disk. `init` (`init/init.ml`) reads `system/init.rc` and starts its
lines in order:

```
namespaces mountd
driver consoled          start tmpfs.byte         start clipboard.byte
driver ata.byte          driver vblkd             start fatfs.byte
driver pagerd.byte
driver netd              driver displayd          driver soundd
start llmd.byte          start httpd.byte         start pkg.byte boot
respawn sh.byte
```

| Keyword | Meaning |
|---|---|
| `start PROGRAM ARGS` | start it and leave it running: a service |
| `driver PROGRAM ARGS` | the same, with the `io` privilege (port I/O, IRQs, physical memory: A.7) |
| `namespaces PROGRAM ARGS` | the same, with the namespace privilege: `mountd` (E.19), first; `init` waits for its name before the next line |
| `respawn PROGRAM ARGS` | start it, and again whenever it ends: the login shell |

A program whose name ends in `.byte` runs as `ocamlrun PROGRAM ...`.
`#` starts a comment; a line `init` cannot read is logged and skipped.

**Supervision.** `init` then waits for its children:

- a `respawn` program is started again whenever it ends, after a second
  if it lived less than a second, so that one failing at once cannot take
  the processor;
- a `start` or `driver` service that ends with exit code 0 decided to
  (httpd without a network, netd without a card, ata and fatfs without a
  disk, displayd without the Bochs VGA) and is left alone;
- one that ends otherwise (crashed, killed, a non-zero code) is started
  again after 0.3 s, unless it was already restarted five times in the
  last sixty seconds; then `init` logs that it gives up, for good.

**The packages' services.** Once `/home/user` is there (fatfs comes a
moment after `init.rc` started it; without a disk, `init` waits 15 s and
no more), `init` reads `/usr/local/pkg/services/*.rc`, which `pkg` writes for
the packages that have services (doc/decisions/package-services.md),
and starts their lines as `init.rc`'s, supervised alike, from a domain
of its own. Only `start` lines of a program in `/usr/local/pkg` are taken: a
`driver` line (the io privilege) or another program is refused and
logged; a package cannot give itself privileges.

The registry and memrofs are not `init`'s children: nobody restarts
them.

**Clients find a restarted service again.** When a service ends, the
kernel frees its ports and wakes clients waiting to connect with
`MYNOS_ERR_BROKEN` (appendix C); the new instance registers the same
name and gets a new port. `Ipc` clients look the name up again (E.2),
and so does libmynos: when a connection fails it forgets that port in
all its caches and sends the undelivered request to the port the
registry now gives (`fs_request`, `mynos-lib/src/fileio.c`). `init` is
a service too: two of its domains serve **power/1** and **supervisor/1**
(E.17).

## E.4 The running system

| Name | Program | Lang. | Priv. | Started by | Protocol |
|----------|--------------------------------|-----|----|---------|-----------------------------|
| `registry` | `services/registry/registry.c` | C | io | boot module | registry/1 |
| `memrofs` | `services/fs/memrofs/memrofsd.c` | C | io | boot module | fs/1 |
| `power` | `init/init.ml` | OCaml | io | boot module (`ocamlrun`) | power/1 |
| `supervisor` | `init/init.ml` | OCaml | io | boot module (`ocamlrun`) | supervisor/1 |
| `console` | `services/console/consoled.c` | C | io | `driver` | console/1 |
| `tmpfs` | `services/tmpfs/tmpfs.ml` | OCaml | — | `start` | fs/1 |
| `clipboard` | `services/clipboard/clipboard_service.ml` | OCaml | — | `start` | clipboard/1: `get`, `set` (a text), `get_item`, `set_item` (a text, files or a PNG picture), `history`, `choose`, `forget` (what was copied before: 20 things, 8 MB) |
| `ata0` | `services/ata/ata.ml` | OCaml | io | `driver` | block/1 (read only unless `/etc/drivers/ahciwrite` names the disk; QEMU's disks writable) |
| `vblk0` | `services/virtio/vblkd.c` | C | io | `driver` | block/1 (a virtio disk, E.8) |
| `ahci0` | `services/ahci/ahcid.c` | C | io | `driver` | block/1 (a PC's SATA disk, read only unless `/etc/drivers/ahciwrite` names it, E.8) |
| `fatfs` | `services/fatfs/fatfs.ml` | OCaml | — | `start` | fs/1 |
| `ext2-DEVICE` | `services/ext2/ext2fs.ml` | OCaml | — | fatfs, when an ext2 drive comes | fs/1 |
| `exfat-DEVICE` | `services/exfat/exfatfs.ml` | OCaml | — | fatfs, when an exFAT drive comes | fs/1 |
| `ntfs-DEVICE` | `services/ntfs/ntfsfs.ml` | OCaml | — | fatfs, when an NTFS drive comes | fs/1, read only |
| `ext4-DEVICE` | `services/ext4/ext4fs.ml` | OCaml | — | fatfs, when an ext4 drive comes | fs/1, read only |
| `pager` | `services/pager/pagerd.ml` | OCaml | io | `driver` | pager/1: files mapped and memory that may go to the swap, the external pager (E.16) |
| `net` | `services/net/netd.c` | C | io | `driver` | net/1 |
| `display` | `services/display/displayd.c` | C | io | `driver` | display/1 |
| `sound` | `services/sound/soundd.c` | C | io | `driver` | sound/1 |
| `llm` | `services/llm/llmd.ml` | OCaml | — | `start` | llm/1 |
| `agent` | `services/agentd/agentd.ml` | OCaml | — | by hand | agent/1: tasks handed to this machine's agent (card, delegate, events, status, tasks, cancel); a contract net (call, accept, reject); stop everything (stop, passed on); tell |
| `board` | `services/board/boardd.ml` | OCaml | — | by hand | board/1: the agents' board, tasks, results and notes; whoever fits takes a task, held by a lease (post, changes, item, take, renew, finish, release, stop) |
| `trace` | `trace/traced.ml` | OCaml | — | by hand | trace/1: this machine's recorder for another (`trace -m`): start, stop, chunk (the events, in pieces) |
| `telegram` | `services/telegram/telegramd.ml` | OCaml | — | `start` | telegram/1: a message to the paired phone; the approvals' questions sent there (ends at once without `/etc/secrets/telegram.env`) |
| `time` | `services/time/timed_main.ml` | OCaml | io | `driver` | time/1: the clock set by NTP servers (`/etc/ntp`) when the network is up, then each hour; the machine's time zone (`/etc/localtime`), told and set |
| `approvals` | `services/approvals/approvalsd.ml` | OCaml | — | `start` | approvals/1: an agent's questions, answered by a person (`approve`, the Approvals window, httpd's `/approvals`) |
| — | `httpd/httpd.ml` | OCaml | — | `start` | a client of net/1 |
| — | `pkg/pkg.ml` (`pkg boot`) | OCaml | — | `start` | runs once: upgrades packages if asked (H.9) |
| — | `sh/sh.ml` | OCaml | — | `respawn` | a client |
| `term<pid>` | `gui/terminal.ml` | OCaml | — | the GUI | console/1 |
| `mynos` | `gui/agent_window.ml` (as `ask.byte`) | OCaml | — | the GUI | mynos/1: `ask` (MyNOS's voice, 21.7) |

The first column is the name in the registry. Who talks to whom:

```
  every process ──registry/1──► registry  (well-known port 0)

  sh ──console/1──► consoled ──► keyboard (IRQ 1), COM2 (IRQ 3)
   │                   └──fs/1──► fatfs          (/home/user/.history, /etc/keymap)
   ├──fs/1──► memrofs ──► the RAM disk, mapped read-only
   ├──fs/1──► tmpfs   ──► its own memory
   └──fs/1──► fatfs ──block/1──► ata ("ata0") ──► the disk (ports 0x1F0-0x1F7)

  httpd ──net/1──► netd ──► NE2000 (port 0x300, IRQ 9) ──► the network
    └──fs/1──► fatfs   └──fs/1──► memrofs, fatfs  (/share/cacert.pem, /home/user/ca.pem)
  llmd ──net/1──► netd                            (HTTPS to the model's API)
    └──fs/1──► fatfs                              (/etc/secrets/llm.env)

  gui programs ──display/1──► displayd ──► frame buffer, mouse (IRQ 12)
                                 ├──console/1──► consoled  (keys, raw mode)
                                 └──fs/1──► memrofs        (fonts, logo)
  sh in a window ──console/1──► its terminal ("term<pid>") ──display/1──► displayd

  init ──spawn, wait──► every service above; serves power/1, supervisor/1
```

Services are clients of each other through the same library as any
program: netd opens `/share/cacert.pem` with `open`, consoled appends to
`/home/user/.history` with `write`.

## E.5 registry: names

The name server (`services/registry/registry.c`, C, from 2002), a boot
module: it has the `io` privilege it needs to take the **well-known port
0** (ports below 16 are taken by number, by privileged processes only,
with `allocPortP`). Protocol **registry/1**
(`mynos-lib/ocaml/registry.mli`, `mynos-lib/include/mynos_registry.h`):

| Case | Request | Arguments | Reply | Safe |
|---|---|---|---|---|
| 0 | `register` | `name:S` | `I`: a new port, now the caller's | |
| 1 | `lookup` | `name:S`, or `NAME@NUMBER` | `I`: the name's port | yes |
| 2 | `list` | `U` | `L<(name:S,port:I,owner:I)>` | yes |
| 3 | `keep` | `name:S` | `U`: only the caller's children register it from now on | |
| 4 | `unregister` | `name:S` | `U`: the caller's name given back | |
| 5 | `allow` | `(ns:I,names:L<S>)` | `U`: the services a confined namespace may look up (`mountd`'s, with `MYNOS_PRIV_NS`) | |
| 6 | `opened` | `U` | `L<(name:S,user:I,owner:I)>`: what users' programs opened to the others | yes |

`keep` is for a process with the `io` privilege: `init` keeps the names of
the services that a package may provide (`js`), so that no other program
takes one while a provider gives way to the next.

Errors start with `not_found`, `exists`, `denied` or `invalid`; names are at most
63 bytes (`MAXNAMELEN`: 20 from 2002 to 2026, then 63 for the proxy names
of remote IPC, `classroom-pi-12/fatfs`).

- *The registry makes the port.* On `register` it allocates a port,
  gives it to the caller (`changePortOwner`) and records the caller, as
  the kernel names it, as the owner.
- *A name lives as long as its owner.* Every `lookup`, `register` and
  `list` drops the entries whose owner has ended (`processInfo`), so a
  restarted service can register its name again.
- *One request at a time*, with a one-second timeout for the request.
  The 2004 version started a thread per request, whose stacks leaked.
- *It is in its own table*, as `registry`, to be described like any
  service.

*Fences* (mynos-belk, `doc/decisions/fence-services.md`). A confined
process finds and lists only the names `allow` gave its namespace, and
those of its own; for the others the answer is `not_found`, and a line in
the log. With the answer the registry *grants* the service
(`MYNOS_NS_GRANT`): the kernel lets a confined process connect only to
the ports granted to its namespace, to those without a name of the same
processes (a stream of soundd's), to the processes of its namespace and to
the registry; any other port, looked up or guessed, is `invalid`.

*Names per namespace* (mynos-ewyy.1, E.19). The registry records the
namespace of the process that registers a name (the kernel says it:
`mynos_namespace`). A name of namespace 0, the system's, is seen from
every namespace; a name of another namespace only from that one, where it
hides a system's name like it (`list` too shows a caller what it sees).
An agent's service registered in the agent's namespace is the agent's
alone, until `pkg` installs it for everyone.

*Names per user* (mynos-t6ra, `doc/decisions/users.md`). A name registered by a user's
program is found by that user's programs, whatever another user has by the same name.
If the program opened its port (`mynos_openPort`, `Identity.open_port`), the others
find it as `NAME@NUMBER`, the user's number (libmynos takes `NAME@USER` too and asks
userd for the number). Never by the plain name: who asks for its `clipboard` while it
is not running must not get another user's. A name that is closed and one that is not
there have the same answer; no name has an `@` in it; an agent's profile that needs one
names it with the number.

Programs use it through libmynos (`mynos_registryRegister`,
`mynos_registryLookUp`, `mynos_registryList`; in OCaml `Mynos.register`,
`Mynos.lookup`, `Mynos.registered`), which waits up to two seconds for
the registry to start.

## E.6 memrofs: the RAM disk

The read-only file system of the RAM disk, at `/`
(`services/fs/memrofs/memrofsd.c`, C, from 2002), a boot module.
Protocol **fs/1** (E.7). The RAM disk is a GRUB module made on the host
by `services/fs/memrofs/tool/createDisk`: the magic `.RAMDISK`, a table
of 1,000 entries (a name of up to 63 characters, the offset of the
contents, the size), then the contents. memrofs asks the kernel for it
at start (`mynos_ramdisk`, native call 40, drivers only), and the kernel
maps it read-only into memrofs alone, at `0xB0000000` (on the 64-bit
kernels at `0x4000000000`), up to 64 MB on the i386 (`RAMDISK_MAXPTS`,
`arch/i386/space.c`); memrofs reads the table and the files there. No
other process has it mapped (until November 2026 every process had).

A file's name may have folders: `etc/fstab` (`createDisk
etc/fstab=FILE`; mynos-ewyy.1). A folder is there when a file's name
starts with it: `list` of a folder gives its files and, once each, its
folders (size -1), and an `open` of a folder answers `is_dir`. Every request
that would change something (`write`, `remove`, `mkdir`, `rmdir`,
`rename`, an `open` with any flag) answers `read_only`. Descriptors run
from 3 to 999. A `read` copies the bytes into the reply: sending them
straight from the RAM disk's pages would map those frames into the
client, which could free them. At start memrofs forks a child that reads
`AUTOEXEC.BAT` through libmynos and logs it, a self-test kept from 2002.

## E.7 fs/1, and tmpfs

**fs/1** (`mynos-lib/ocaml/fs.ml`, `mynos-lib/include/mynos_fs.h`) is
spoken by memrofs, tmpfs and fatfs. Paths are inside the service,
without a leading slash; `""` is its root.

| Case | Request | Arguments | Reply | Safe |
|---|---|---|---|---|
| 0 | `open` | `(path:S,flags:I)` | `I`: a descriptor | |
| 1 | `close` | `fd:I` | `U` | yes |
| 2 | `read` | `(fd:I,max:I)` | `S`: up to 16,384 bytes; `""` at the end | yes |
| 3 | `write` | `(fd:I,data:S)` | `I`: bytes written | |
| 4 | `seek` | `(fd:I,offset:I,whence:I)` | `I`: the new position | yes |
| 5 | `list` | `path:S` | `L<(name:S,size:I)>`, size −1: a directory. Never a name that is empty, `.`, `..`, or has a `/` or a NUL, whatever the disk or the other machine has (`Fs`, mynos-jdu2) | yes |
| 6 | `remove` | `path:S` | `U` | |
| 7 | `mkdir` | `path:S` | `U` | |
| 8 | `rmdir` | `path:S` (empty) | `U` | |
| 9 | `rename` | `(from:S,to:S)`; a file of the new name is replaced | `U` | |
| 10 | `space` | `U` | `(size_kb:I,free_kb:I)`: what `df` shows | yes |
| 11 | `truncate` | `(fd:I,size:I)`: the file that long, cut or longer (zeros) | `U` | |
| 12 | `ready` | `fd:I` | `I`: 1 a read, 2 a write would be answered at once; 4: nobody at a pipe's other end | yes |
| 13 | `share` | `(fd:I,own:B)` | `I`: another descriptor of the same open file, its position the same, or its own | |
| 14 | `take` | `(fd:I,pid:I)`: a descriptor of the caller's parent (pid 0), or the caller's | `U`: it is the caller's, or its child's (pid) | |
| 15 | `lock` | `(fd:I,how:I,bytes:(first:F,last:F))` | `(pid:I,how:I,bytes:(first:F,last:F))`: pid 0, done; else what is in the way | |
| 16 | `identity` | `fd:I` | `(file:I,version:I)`: which file, and a number that is another after each write; neither used again while the service runs | yes |
| 17 | `lend` | `fd:I` | `I`: another descriptor of the open file, the pager's (E.16) | |
| 18 | `lent` | `(fd:I,hold:B)` | the pager's only: `(pid:I,writable:B)`, who lent it; with `hold` the file is mapped while it is open | |
| 19 | `stat` | `(path:S,follow:B)` | `((mode:I,uid:I,gid:I),(size:F,links:I,inode:I),(atime:F,mtime:F,ctime:F))`: `mode` with the kind, as Unix's; the dates in seconds since 1970, 0 where none is kept; `follow`: a symbolic link at the end is an error `link` too | yes |
| 20 | `fstat` | `fd:I` | the same, of an open file | yes |
| 21 | `set` | `((fd:I,path:S,follow:B),((mode:I,uid:I,gid:I),(atime:F,mtime:F)))` | `U`: of an open file, or with fd -1 of a path; -1 as it is, a date -2 now | |
| 22 | `link` | `(from:S,to:S)` | `U`: another name of a file | |
| 23 | `symlink` | `(text:S,path:S)` | `U` | |
| 24 | `readlink` | `path:S` | `S`: what the link says | yes |
| 25 | `finish` | nothing | nothing. From init, before the power goes: all is on the disk, and (ext2) no change is taken for 30 s at most. From a program of this machine's, to the service of a drive that is not the system's: all written, the drive unmounted and let go, the service ended | `busy`: files are open there, and by which programs; `denied`: the system's disk |
| 26 | `access` | `(path:S,what:I,pid:I)` | `U`: the caller may (what: 1 run or pass, 2 write, 4 read; 0: it is there), or `denied`, as an open would say. For the system's programs, whether process `pid` may | yes |
| 27 | `wait` | `(fds:L<(fd:I,want:I)>,block:B)` | `L<I>`: `ready` of each descriptor, in one request (`poll`); with `block`, answered only once one of them has some of its `want` (`ready`'s bits), the caller giving up by freeing the channel. tmpfs's pipes; the others answer `invalid` | yes |

Open flags: 1 write, 2 create, 4 truncate, 8 append (0: read), 128 a look
(its close leaves the process's locks: `stat`'s), 256 the caller
understands `mapped`: processes share the file in their memory, and the
pager reads and writes it (E.16). `whence`:
0 from the start, 1 from the position, 2 from the end. A descriptor of
another process gets `denied`. The error names, and the `errno`
libmynos makes of them (`status_errno`, `mynos-lib/src/fileio.c`):

| Name | errno | | Name | errno |
|---|---|---|---|---|
| `not_found` | `ENOENT` | | `no_space` | `ENOSPC` |
| `too_many` | `EMFILE` | | `is_dir` | `EISDIR` |
| `denied` | `EACCES` | | `not_empty` | `ENOTEMPTY` |
| `not_open` | `EBADF` | | `exists` | `EEXIST` |
| `invalid` | `EINVAL` | | `not_dir` | `ENOTDIR` |
| `read_only` | `EROFS` | | `link` | (followed) |
| | | | anything else | `EINVAL` |

**Symbolic links** (`doc/decisions/ext2.md`). A service that meets one on the
way of a path, in any request, does not follow it: it answers the error
`link: N TEXT`, the first N bytes of the path are a link that says TEXT.
`libmynos` puts the text in the path and asks again, of whatever service that
leads to, at most 40 times (`ELOOP`): so a confined program's second path is
checked as its first. `pagerd`, which opens files for others, follows none: it
asks where the path leads, checks that for its caller, and opens it. Who has a
service without requests 19 to 24 (FAT has 19 to 21) gets `invalid`; `libmynos`
then does as before (open, seek, close).

**tmpfs** (`services/tmpfs/tmpfs.ml`, OCaml, no privilege) serves `/tmp`:
files and directories in memory, lost when the machine stops, with their
dates, permissions, second names and symbolic links. The
first service written in OCaml: a hash table of
files by their whole path, each a growing `Bytes` buffer, a table of descriptors (3 to 1,000,
reused in turn), and one polymorphic handler given to `Fs.serve`. A
removed file stays readable through the descriptors still open on it.

**Pipes.** `tmpfs` also makes *pipes* (`Open` with `o_creat` and
`o_mkpipe`), for `sh`'s `a | b`. A `Read` of one waits until something is
written, and answers `""` once no living process has it open for writing;
a `Write` waits while it holds 64 KB, and fails (`broken_pipe`) once none
has it open for reading. `tmpfs` keeps the channel of a request that
waits, and answers the others meanwhile. A caller that says it knows pipes
(`o_pipe`: `libmynos` does) gets a descriptor from 100000 on, and reads
what there is; a program built before pipes takes one for a file, and its
reads wait for all they ask, or the end. The shell holds both ends open
while its programs start, and closes each when the program that uses it
has ended: that, and not inherited descriptors, is how the end of a pipe
is known. The name `.null` is `sh`'s `/dev/null`.

**After a fork.** A descriptor is its process's: a child's request on its
parent's would get `denied`. Before a `fork`, `libmynos` asks for another
descriptor of each open file (`share`), and the child takes it (`take`,
which only a child may). The two have one position, as on Linux: what one
writes, the other goes on after. A service without them (secrets, an ssh
server's files) answers `invalid`, and the child opens the file again by
its name.

**Locks.** `lock` puts a lock on some of a file's bytes, shared or
exclusive (`mynos-lib/ocaml/fslock.ml`, in tmpfs and fatfs): a process's
(`F_SETLK`), an open file's (`F_OFD_SETLK`), or `flock`'s, which the others
do not see. A lock stops other locks, not reads and writes. The service
answers at once: a program that waits (`F_SETLKW`) asks again, up to every
50 ms. A process's locks go when it ends or closes the file.

## E.8 ata: the disk driver

The driver of the first ATA disk (`services/ata/ata.ml`, OCaml, a
`driver`), registered as `ata0`. Protocol **block/1**
(`mynos-lib/ocaml/block.ml`; `vblkd`, below, speaks it in C):

| Case | Request | Arguments | Reply | Safe |
|---|---|---|---|---|
| 0 | `info` | `U` | `I`: the number of 512-byte sectors | yes |
| 1 | `read` | `(lba:I,count:I)`, 1 to 32 sectors | `S`: their bytes | yes |
| 2 | `write` | `(lba:I,bytes:S)`, whole sectors, up to 32 | `U` | |
| 3 | `flush` | `U`: the drive's cache to the disk | `U` | |
| 4 | `model` | `U` | `S`: what the device says it is | yes |
| 5 | `eject` | `U`: the drive let go, to be taken out (umsd; the others refuse) | `U` | |

Whoever serves block/1 answers only programs of the system's namespace: the
sectors are all the files, also those that the file services do not show to a
confined program (7.10), which is answered `denied`. In OCaml `Block.serve`
sees to it, in C `mynos_fromSystem(channel)`.

A request that the drive refuses, or does not finish in 30 seconds, is asked
again twice, after a reset of the drive; then it fails (`I/O error`, and a
line in the log). The wait is by the clock: under QEMU the drive is a file of
the host's, and a busy host keeps a write for many seconds.

The disk is the master of the primary channel (ports `0x1F0`–`0x1F7`,
`0x3F6`), addressed with 28-bit LBA, in PIO mode. The driver turns the
controller's interrupts off and polls the status register: in PIO it
copies every word itself anyway. The size comes from `IDENTIFY` (words
60–61); writes go 16 sectors to a data block (`WRITE MULTIPLE`) when the
disk can. The drive's cache is flushed (`0xE7`) half a second after the
last write, by a domain of the driver, and when `flush` asks: `init`
does before the power goes. Requests
outside the disk or of a wrong size are refused before any port is
touched; a controller error becomes `I/O error: ...` and a line in the
log. Without a disk, `ata` logs it and ends with code 0. Module `Block`
also offers `read` and `write` of any length, split into requests of 32
sectors.

**vblkd** (`services/virtio/vblkd.c`, C, a `driver`) is the same service
for a virtio disk, the disk of QEMU's `-device virtio-blk-pci` and of
the virtual machines of a cloud, registered as `vblk0`. It finds the
device on the PCI bus and talks to it through `libmynos`'s virtio
transport (`mynos-lib/src/virtio.c`, virtio 1.x over PCI): one queue in
DMA memory (B.9), one request at a time, a header, the data and a status
byte; the device's interrupt, on a shared PCI line (A.7), wakes it.
Without a virtio disk it logs it and ends with code 0, as `ata` does.

**ahcid** (`services/ahci/ahcid.c`, C, a `driver`) serves a PC's own SATA
disk, behind its AHCI controller (most laptops and mini PCs), as `ahci0`:
the controller found by its PCI class (01.06.01), the first port with a
disk, one command at a time, polled; `READ DMA EXT` and `WRITE DMA EXT`
of up to 32 sectors, `FLUSH CACHE EXT` for `flush`. That disk often holds
another system (Windows), so **it is read only unless the administrator
names it**: a `write` is refused, `denied: ahci0 is read only: no
/etc/drivers/ahciwrite` (or `... this disk's serial is not in
/etc/drivers/ahciwrite`), unless the file `/etc/drivers/ahciwrite` exists
and one of its lines is the disk's serial number, as the disk itself gives
it (`IDENTIFY DEVICE`; blanks around it are ignored). A stick made to install
MyNOS on one machine never writes another machine's disk. The file is
read at each write (an allowance is kept one second), so removing it closes
the disk again; only `/etc/drivers` counts, not the old place of the
switches (7.4). The start-up line in the log and the description
(`describe`, `/svc/ahci0/schema.json`) say the disk's model and serial,
for the administrator to copy and an app to show; the first write of a
start is said in the log (`ahcid: writing to MODEL SERIAL, as
/etc/drivers/ahciwrite allows`). Until a write is allowed only `IDENTIFY`
and reads reach the disk: a `flush` with nothing written does nothing.
`fatfs` does not look for `ahci0`. Without a controller or a disk it ends
with code 0.

## E.9 fatfs: the disk's file system

The FAT file system of the disk (`services/fatfs/fatfs.ml`, OCaml, no
privilege), mounted at `/mnt/disk0`, its folders at `/etc`, `/home`,
`/var` and `/usr/local` (`/etc/fstab`). Protocol **fs/1**; it reads and writes
sectors through `ata0`, or `vblk0` when there is no ATA disk, which it
waits for at start (100 attempts, 0.1 s apart). If none comes there is no disk: fatfs logs it and ends with
code 0, and there is no `/home/user`.

- *Other drives* (mynos-ewyy.3): `fatfs.byte DEVICE` serves that block
  service only, as `fatfs-DEVICE`, and mounts it at `/mnt/DEVICE`. The
  disk's `fatfs` looks every two seconds for `usb0`-`usb7` and `sd1`
  (not its own): each with a FAT volume gets a `fatfs` of its own. That
  one reads the drive's first sector every two seconds; three failures
  in a row (umsd: "the drive was removed"), it unmounts and ends. Asked
  `finish` by a program of this machine's (`eject`, Files) it refuses while
  files are open there, else writes everything, unmounts, and asks the
  drive's service to let it go (block/1's `eject`): mynos-e35k.12.
- *FAT16 and FAT32* as `mkfs.fat` makes them, 512-byte sectors only;
  directories, 8.3 names with Windows NT's lower-case flags, VFAT long
  names; names compared without regard to case.
- *The whole FAT is in memory*; after each change its changed sectors
  are written to every copy. On FAT32 the FSInfo free-cluster hints are
  set to "unknown" at start, since fatfs does not keep them.
- *A sector cache* of 4,096 sectors (2 MB), oldest out first,
  write-through; missing sectors are read in runs of up to 64.
- *A file that is open can be removed*, or another put in its place: its
  name goes at once, and who has it open goes on with it, as on Unix. Its
  clusters are free on the disk from then on, and taken in memory until the
  last who has it closes it: a machine that stops meanwhile loses nothing.
  `rename` moves between directories, and rewrites a moved directory's
  `..`. Descriptors start at 3 and only grow.

> **THE MyNOS FACTOR — The disk stack is two OCaml programs.**
> A `cat /home/user/notes.txt` is three processes and two protocols: libmynos
> in `cat` sends fs/1 to fatfs, which sends block/1 to ata, which talks
> to the controller's ports. Both are ordinary bytecode programs: a bug
> in either ends a process, which `init` starts again, not the system.
> Replace either with another program that speaks the same protocol, and
> nothing above it changes.

### ext2 as the system's disk

By choice (FAT is what the scripts make). `fatfs`, looking for the system's
disk, takes the first drive with a volume labelled `MYNOS`, FAT or ext2; for an
ext2 one the process becomes `ext2fs`, the service `ext2`, with all that the
system's disk has: `/etc/secrets` for `secretsd` only, the other drives
started as they come. A FAT partition on the same drive (the boot files of a
Raspberry Pi or a PC) is at `/boot`, the service `fatfs-boot`. In `/etc/fstab`
the word `disk` stands for whichever service has it: it mounts itself at
`/mnt/disk0`, and `mountd` puts its name in the folders bound from there. Owners
and modes are enforced on it (`doc/decisions/users.md`, step 5), once it has the mark
`/etc/permissions`: a disk of before is put in order at its first start. The system's
folders belong to user 0, so on a Linux machine who has the card changes them with
`sudo`; a home belongs to its user, 1000 the first. `wifi.env` found in `/boot` goes to
`/etc/secrets` at the start (`doc/decisions/ext2-system-disk.md`).

### exFAT drives

`exfatfs.byte DEVICE` (`services/exfat/exfatfs.ml`, OCaml) serves the exFAT
volume of a block service as `exfat-DEVICE` and mounts it at `/mnt/DEVICE`;
the disk's `fatfs` starts one for a drive with such a volume (the whole drive,
or a partition of an MBR or a GPT), before a FAT one of the same drive. Files of
any length (1 GB on an i386, as elsewhere), names in any letters, up to 255
units of UTF-16; `" * : < > ? \ |` are refused in them (`invalid`). Links are not
there (`invalid`).

Before the first change the volume is marked "dirty", and no longer after two
quiet seconds: one pulled out in that time is looked at when it comes back (`it was
not left clean`), and is mounted read only if two files have the same
clusters. What the disk does not take is owed to it, as for ext2, below. The design:
`doc/decisions/exfat.md`.

### NTFS drives

`ntfsfs.byte DEVICE` (`services/ntfs/ntfsfs.ml`, OCaml) serves the NTFS volume
of a block service as `ntfs-DEVICE` and mounts it at `/mnt/DEVICE`, read only;
the disk's `fatfs` starts one as it does for exFAT. Nothing is ever written to
the drive: what would change it is refused (`read_only`). NTFS's own
compression is read; files encrypted by Windows (`denied`) or kept by it in
another way (`io`) are not, and the log says why. Symbolic links and junctions are
links. The design: `doc/decisions/ntfs.md`.

### ext4 drives

`ext4fs.byte DEVICE` (`services/ext4/ext4fs.ml`, OCaml) serves the ext4 volume
of a block service as `ext4-DEVICE` and mounts it at `/mnt/DEVICE`, read only.
An ext3 that was not left clean is its work too; what `ext2fs` can have is
`ext2fs`'s. The last changes of a drive pulled out of a Linux machine are read from
its journal, and the drive is not written. Modes and owners are shown; encrypted files
are refused (`denied`). The design: `doc/decisions/ext4.md`.

### ext2 drives

`ext2fs.byte DEVICE` (`services/ext2/ext2fs.ml`, OCaml) serves the ext2
file system of a block service as `ext2-DEVICE` and mounts it at
`/mnt/DEVICE`. The disk's `fatfs` starts one for a USB drive or a second
card with such a volume (the whole drive, or its first Linux partition), as
it does for FAT.

It reads and writes disks of revision 0 and 1, blocks of 1, 2 and 4 KB,
files with holes. A disk with a feature it does not know, of those a reader
must know (ext4's extents, a journal to replay), is refused, and the log
says which. It is mounted read only if the feature matters to a writer
only. A number on the disk that makes no sense fails the request that met it
(`invalid`, and a line in the log), not the service.

The names of a folder larger than a block are kept in memory while it is
used, with the room in each of its blocks: a file made in a folder of
thousands costs what it does in a small one. All the folders together: 40000
names at most, about 100 bytes each (63 on the i386); one larger than that
is read for each name. An index that ext4 or Linux left in a folder
(`dir_index`) is not used, and is taken away at the first change.

**A disk that refuses a write** (`fatfs` does the same). A file's data: who
writes is told (`io`, `EIO`), and the file is as long as it was. The file
system's own tables and folders: they are kept, in order, and tried again
every two seconds; meanwhile files are read, and whoever changes something, or
asks with `fsync` that it is on the disk, has `EIO`. The log says when it
begins (`the disk does not take what is written`) and when all of it is there.
If the machine stops first, the disk is as after a power cut. (`Sectors`:
`write_owing`, `settle`.) A read that fails in the middle of a change stops
`ext2fs` from writing until the next start, and its check.

**A disk that was not left clean** (the power went while it was written) is
checked by `ext2fs` before it is mounted, and put right if what is wrong is
what a cut leaves: the log says how long it took and what it did (`it was not
left clean: checked in 0.6 s: 40 blocks of nobody freed, 2 counts put
right`). It reads the bitmaps, the inodes in use and the folders, not the
files, so the time follows how many files there are. A file with something in
it and no name goes to `lost+found`, as `#NUMBER`. If anything else is wrong
(a block of two files, a number out of the disk) the check changes nothing:
the disk is read only, the log says why, and `e2fsck` on a Linux machine is
for it.

**When what is written is on the disk.** A file's data at once; names and new
files at once; a file's new size and blocks within a second, and before any
request but a read, a write or a seek (`fsync` too). The writes are in such
an order that a machine that stops between any two of them leaves blocks
marked in use and nobody's, and wrong counts, which the check puts right:
never one block in two files. Two seconds after the last write the disk says
that it is clean; a stick pulled out before that is checked when it is back.

Dates, owners, permissions, second names and symbolic links are told and
changed (`stat`, `set`, `link`, `symlink`, `readlink`); permissions stop
nobody, and the date of the last reading changes only when a program sets it.
New files belong to root. The index of a large directory
(`dir_index`) is dropped when the directory changes. On i386 a file has less
than 1 GB: an OCaml integer has 31 bits there.

It shares `fatfs`'s cache of sectors (`mynos-lib/ocaml/sectors.ml`), one
each. Beside `fatfs` (KVM, the ATA driver, 2026-12-24): a large file as fast
as the disk in both; a small file of a directory of 700 opened and read in
0.9 ms the first time and 0.2 after, against 8; a small file made in 17 ms
against 18, renamed in 6 against 81, removed in 9 against 29.

## E.10 How a program reaches files

C programs and the OCaml runtime call `open`, `read`, `lseek`, `stat`,
`opendir`... as on Linux. libmynos (`mynos-lib/src/fileio.c`) replaces
these functions at link time and turns them into fs/1 requests:

```
  open("/home/user/src/a.ml", O_RDONLY)
      │  made absolute against the current directory (PWD) and cleaned
      ▼  ("." and ".." resolved, "//" removed)
  "disk/src/a.ml"
      │  the first component chooses the service:
      ▼     "tmp/..." → tmpfs, "disk/..." → fatfs, anything else → memrofs
  fatfs: Open ("src/a.ml", 0)  ──►  a descriptor of fatfs
      │
      ▼
  fd 20 in the program (libmynos's descriptors run from 20 to 83)
```

- A path inside a service is at most 1023 characters (`FS_NAMEMAX`, 1024
  with the final 0; 255 until 24 December 2026). The RAM disk's names keep
  their 63 (`FILENAMEMAXLEN`, the format of its entries).
- `read` and `write` go by requests of at most 16,384 bytes; `read`
  loops until it has all it asked for or the file ends, as on Linux.
- An Error reply becomes −1 and the `errno` of its name (E.7); `rename`
  across two services fails with `EXDEV`.
- Listing `/` gives memrofs's files, then `tmp` and `disk` if their
  services are registered.
- fd 0 is read from the console service (consoled, or the one
  `MYNOS_CONSOLE` names); fds 1 and 2 go to the kernel's screen, or to
  the console `MYNOS_CONSOLE` names (E.11).

## E.11 consoled and the terminal windows

`consoled` (`services/console/consoled.c`, C, 2026, a `driver`),
registered as `console`, owns the keyboard and is the standard input of
programs. A terminal window (`gui/terminal.ml`, OCaml) is a console of
its own, and so is Studio's runner (`studiorun<pid>`). All serve
**console/1** (`mynos-lib/ocaml/console.ml`,
`mynos-lib/include/mynos_console.h`):

| Case | Request | Arguments | Reply |
|---|---|---|---|
| 0 | `read` | `max:I` | `S`: a line (line mode) or keys (raw); `""` at the end of input or when VTIME passes |
| 1 | `mode` | `(mode:I,vmin:I,vtime:I)`; bits: 1 line editing, 2 echo, 4 Ctrl-C is a key, 8 key releases (raw mode) | `U` |
| 2 | `keymap` | `layout:I`: 0 us, 1 it, −1 unchanged | `I`: the layout in use |
| 3 | `write` | `data:S` | `U` |
| 4 | `foreground` | `pid:I`: the program the caller waits for, 0 none | `U` |
| 5 | `size` (safe) | `U` | `(cols:I,rows:I)`: 80 × 25, or a terminal window's as it is now |
| 6 | `ready` (safe) | `U` | `B`: a `read` would answer at once (for `poll`) |

libmynos translates termios: `ICANON` and `ECHO` are bits 1 and 2, the
absence of `ISIG` sets bit 4, VMIN and VTIME pass through.

- *Three threads.* The keyboard thread (IRQ 1) and, when there is a
  COM2, a serial thread (IRQ 3, so that the host's terminal is a whole
  console) translate keys and edit the line; a fourth for a virtio
  keyboard, whose Linux key codes become the PC's scan codes, so that
  the same layouts and editing serve both (a machine without the PC's
  keyboard controller, QEMU's `virt`, has only this one); the main thread serves
  requests, one at a time, but never waits for input: a `read` joins a
  queue that a reader thread (a pthread) serves in order, so a program
  reading in one thread can still change the mode, or end, from another.
  A read whose program has ended takes nothing. The input threads are
  native threads, which share their creator's TLS (A.4): they call no C
  library function.
- *Echo off in line mode* (termios's ICANON without ECHO, a password):
  the line is edited unseen, and stays out of the history.
- *Line editing in the service*: UTF-8, Left, Right, Home and End,
  Backspace and Delete, Ctrl-D for end of file, the last 64 lines
  recalled with Up and Down (kept in
  `/home/user/.history`), the layout kept in `/etc/keymap`. In raw mode the
  arrows are VT100 sequences.
- *A raw mode belongs to its caller.* When another process reads while
  the console is raw, consoled returns to line mode: the program that
  set it has ended, or did not restore it.
- *Ctrl-C without signals.* `sh` names the program it waits for with
  `foreground` (consoled accepts only a child of the caller, or 0);
  Ctrl-C kills it (`kill`, call 34) and drops what was typed for it.
- *Output does not go through consoled*: programs write to the kernel's
  screen directly, and consoled answers a `write` by writing there too.

**Terminal windows.** Each registers `term<pid>` and starts `sh` with
`MYNOS_CONSOLE=term<pid>`; libmynos then sends that shell's reads, modes
and output, and those of every program it starts, to the window. The
output goes through a VT100 emulator onto a grid of 80 × 25 at first,
the window's size after (control strings, OSC's `ESC ] ... BEL` among
them, are skipped, as on the screen). Two domains:
one serves requests and never waits for input (a `read` with nothing to
give is kept, with its channel, until a key comes: `decode` and `reply`
of E.2), the other handles the display's events. `keymap` answers 0 and
changes nothing: the keys reach displayd already translated by consoled.
Its line mode edits as consoled does, and Up and Down bring back the
same lines, `/home/user/.history`. Closing the window kills `sh` and what it started.

**keys/1.** consoled serves a second service, `keys`, on a thread of its
own: request 0 `keys` (codes:S), a keyboard's keys pressed and released
as a PC keyboard sends them (scan codes, set 1, E0 before the grey
keys), which go where the PS/2 keyboard's go. It is for a keyboard whose
driver is not consoled's own: the USB's (`usbd`, whose controller has
the mouse too). The io privilege only. Its own thread, because the main
one may be waiting in a read for these very keys.

## E.12 netd: the network

`netd` (`services/net/netd.c`, C, 2026, a `driver`), registered as
`net`: the lwIP 2.2.1 TCP/IP stack, the card's driver and mbedTLS 3.6,
in one process, so that a frame is a function call rather than a
message. The card is a virtio one if there is one (`vnet.c`, over
`libmynos`'s virtio transport: a receive queue with 32 buffers always
offered, a transmit queue of 16, a shared PCI line), else a Raspberry
Pi 4's or 400's GENET (`genet.c`: the UniMAC, its PHY by MDIO, a
receive and a transmit ring of 256 frames, the board's MAC address from
the firmware), else a PC's Realtek RTL8111/8168 (`rtl8168.c`: PCI
`10ec:8168`, `8161`, `8136`, polled, a receive ring of 128 frames and a
transmit ring of 64; the chip's version from its XID, the RTL8168E-VL's
own settings as Linux's r8169 makes them; what one boot saw in
`/var/hwinfo/<processor>/rtl8168.txt`) or Intel I219 and 82574L
(`e1000e.c`: polled too, 128 frames each way; only the card's MAC is
reset, its PHY as the firmware left it, shared with the chipset's
management engine; its record `e1000e.txt`), else an NE2000 (`ne2k.c`, port
`0x300`, IRQ 9). On a PC with a Wi-Fi such a card is taken if its link
comes in 4 s, else later when a cable is plugged in while the Wi-Fi is
not connected. Protocol **net/1**
(`mynos-lib/ocaml/net.ml`), whose case numbers netd follows:

| Case | Request | Arguments | Reply | Safe |
|---|---|---|---|---|
| 0 | `config` | `U` | `(mac:S,address:S,(netmask:S,gateway:S,dns:S))` | yes |
| 1 | `ping` | `(address:S,timeout_ms:I)` | `I`: round trip, ms | yes |
| 2 | `resolve` | `name:S` | `S`: an IPv4 address | yes |
| 3 | `connect` | `(address:S,port:I)` | `I`: a TCP socket | |
| 4 | `listen` | `port:I` | `I`: a listening socket | |
| 5 | `accept` | `socket:I` | `(socket:I,address:S,port:I)` | |
| 6 | `send` | `(socket:I,data:S)` | `I`: bytes sent | |
| 7 | `recv` | `(socket:I,max:I)`, up to 16,384 | `S`; `""` at the end | |
| 8 | `close` | `socket:I` | `U` | |
| 9 | `set_timeout` | `(socket:I,ms:I)` | `U` | |
| 10 | `connect_tls` | `(host:S,port:I)` | `I`: a TLS socket | |
| 11 | `udp_bind` | `port:I`, 0 any | `I`: a UDP socket | |
| 12 | `send_to` | `((socket:I,address:S),(port:I,data:S))` | `I`: its size | |
| 13 | `recv_from` | `(socket:I,max:I)` | `(address:S,port:I,data:S)` | |
| 14 | `poll` | `(sockets:L<(socket:I,events:I)>,timeout_ms:I)` | `L<I>`: each one's flags, once one is ready | |
| 15 | `interface` | `U` | `(card:S,link:I)`: `ne2k`, `virtio`, `genet`, `rtl8168`, `e1000e`, `wifi` or `usb`; 1 if its link is up | yes |
| 16 | `shutdown` | `socket:I` | `U`: no more sends; the peer gets the end after the data sent, `recv` goes on until its end (not on TLS) | |
| 24 | `peers` | `socket:I` | `L<pid:I>`: the processes at a connection's other end, if it is on this machine; empty: another machine's; an error once that end has closed (`vncd` and `httpd`'s `/screen` ask it) | yes |
| 25 | `nodelay` | `(socket:I,on:I)` | `U`: a TCP socket's small sends go at once (1), or wait for the acknowledgement of those before, to go together (0, as sockets begin). SSH and `ipcd` ask it: a call through `ipcd` took 300 ms without | |
| 26 | `interfaces` | `U` | `L<((name:S,card:S,up:B),(mac:S,address:S,netmask:S),(gateway:S,mtu:I,(rx_bytes:F,rx_packets:F,(tx_bytes:F,tx_packets:F))))>`: the interfaces, `lo`, the card as `eth0`, `wg0` when up; each one's card, whether it is up, MAC, address, netmask, gateway, MTU, and the bytes and packets in and out since netd started (`lo`'s 0). libmynos's `SIOCGIF*` ioctls and procfs's `/proc/net/dev` and `route` are made of it (`ifconfig`, `route`: mynos-7wqy.16) | safe |
| 27 | `listen_at` | `(address:S,port:I)` | `I`: `listen`, reached at one of this machine's addresses only (127.0.0.1: from this machine): C's `bind` with an address. A port is one listener's at an address: 0.0.0.0 is all of them | |
| 28 | `udp_bind_at` | `(address:S,port:I)`, 0 any | `I`: `udp_bind`, the same | |
| 29 | `local` | `socket:I` | `(address:S,port:I)`: this end of a TCP connection, or a UDP socket's (0.0.0.0: any address of ours) | |

- *One thread runs lwIP* (its raw API, `NO_SYS`): the main loop, which
  wakes on a request, an interrupt or every 100 ms. A listener thread
  queues the requests with their channels; a third waits for the card's
  interrupt (both are pthreads).
- *Requests that wait keep their channel*: `recv`, `accept`, `connect`,
  `ping`, `resolve`, `recv_from`, `poll` are answered by the lwIP callback that
  ends the wait, or fail with `timeout` after `set_timeout`; `connect`
  and `connect_tls` (its handshake included) after 20 s.
- *An address first.* DHCP; after 5 s without an answer, QEMU's user
  network (10.0.2.15/24, gateway 10.0.2.2, DNS 10.0.2.3), but on a
  Pi's GENET or a PC's RTL8168, a real network, DHCP goes on trying. Requests wait
  in the queue until there is an address.
- *Sockets have owners*: at most 64 (32 TCP or TLS connections);
  another process's gets `not your
  socket`. Once a second the sockets of processes that have ended are
  closed, so a restarted server can listen on its port again.
- *TLS for clients*: the server's certificate is checked against
  Mozilla's authorities (`/share/cacert.pem`, on the RAM disk) and the user's
  (`/home/user/ca.pem`), read at the first `connect_tls` and again when it
  changes; `send` and `recv`
  then carry the clear bytes.
- Without a card netd logs it and ends with code 0.

**httpd** (`httpd/httpd.ml`, OCaml, no privilege) registers no name: it
is a client of net/1 and of the file services. `httpd [-w] [DIR [PORT]]`
serves `/var/www` on port 80 by default (made at its first start),
HTTP/1.0: files and directory
listings, not hidden or `.env` files (a path with `..` gets `403`);
`PUT` and a form's `POST` write files, from the host only unless `-w`. Its main domain `accept`s; 8 worker domains serve the
connections, each with a 10 s `set_timeout`, so that an idle browser
connection does not hold the others. Without a network service it ends
with code 0. When `netd` ends and `init` starts it again, the listening
socket is gone: after three failed `accept`s in a row `httpd` listens
again, on the new `netd`.

## E.13 llmd: language models

`llmd` (`services/llm/llmd.ml`, OCaml, no privilege), registered as
`llm`. Protocol **llm/1** (`mynos-lib/ocaml/llm.ml`):

| Case | Request | Arguments | Reply | Safe |
|---|---|---|---|---|
| 0 | `profiles` | `U` | `L<(name:S,api:S,model:S)>`, the default first | yes |
| 1 | `chat` | profile, system prompt, `max_tokens`, messages, tools | content, stop reason, model, input and output tokens | |
| 2 | `models` | `U` | each profile with what its model can do: name, API, model, images, tools, context, `max_tokens`, prices in and out | yes |
| 3 | `usage` | `U` | today's use (UTC) of all the profiles, then of each: tokens in and out, cost, daily limits | yes |
| 4 | `chat_for` | machine, chat | as `chat`, counted as that machine's use; this machine's programs only | |
| 5 | `billed_chat` | as `chat` | as `chat`, and its bill: of the tokens in, those read from the cache and written to it, and the cost at each kind's price | |
| 6 | `billed_chat_for` | machine, chat | as `chat_for`, billed | |

A message is a role and a list of blocks: `text`, `tool_call`,
`tool_result`, `opaque`, a provider's own block (Claude's thinking)
carried back unchanged, or `image`, a picture (its type and bytes: PNG,
JPEG, GIF or WebP; after a `tool_result`, that result's), refused for a
profile whose model does not take pictures. The stop reason is `end`, `tool_use`,
`max_tokens`, `refusal` or `other`. The configuration, `/etc/secrets/llm.env`, is a `.env` file of profiles
(`LLM_<NAME>_API`, `_MODEL`, `_KEY`, `_URL`, `_MAX_TOKENS`, `_EFFORT`,
`_FALLBACKS`, `_IMAGES`, `_TOOLS`, `_CONTEXT`, `_PRICE_IN`, `_PRICE_OUT`,
`_PRICE_CACHE_READ`, `_PRICE_CACHE_WRITE`, `_DAY_TOKENS`, `_DAY_COST`, `_REMOTE_DAY_COST`, and `LLM_DEFAULT`, `LLM_DAY_COST`); a request
past a daily limit is refused, the day's use kept in `/home/user/llm.usage`), read again at every request, so it can
be edited while the system runs; without it, `chat` fails with `no model
configured`. A profile speaks one of two HTTP APIs: `anthropic` (the
Messages API) or `openai` (Chat Completions, also spoken by vLLM, Ollama,
llama.cpp). Requests go out through module `Http`, over net/1, with TLS
for `https://`; keys stay in llmd. An answer takes seconds, so llmd does
not use `Ipc.Make`'s loop: its main domain accepts connections, and 4
worker domains answer them with `Llm.answer`.

## E.14 displayd: the display

`displayd` (`services/display/displayd.c`, C, 2026, a `driver`),
registered as `display`. It waits in text mode until a client starts the
graphical session, then sets QEMU's VGA to 1024 × 768 × 32 (or the size
`start_at` asks) through the
Bochs extension (BGA), maps its frame buffer (`mapPhysical`, call 28),
and composes the desktop, the windows and the pointer. Without the Bochs
extension it looks for a virtio GPU (`-vga none -device virtio-gpu-pci`,
and the screen of QEMU's `virt` machines): the frame buffer is then DMA
memory (`dmaAlloc`), the backing of one 2D resource of the GPU, and
each composed rectangle goes to the host with two commands,
`TRANSFER_TO_HOST_2D` and `RESOURCE_FLUSH`. A machine with neither has
no graphical session: displayd logs it at boot and ends with code 0. Protocol **display/1**
(`mynos-lib/ocaml/display.ml`):

| Case | Request | Arguments | Reply |
|---|---|---|---|
| 0 | `info` (safe) | `U` | `(width:I,height:I)` |
| 1 | `create` | `(title:S,width:I,height:I)` | `I`: a window |
| 2 | `attach` | `window:I`, then a shared message of pixels | `U` |
| 3 | `damage` | `((window:I,x:I,y:I),(width:I,height:I))` | `U` |
| 4 | `next_event` | `(window:I,timeout_ms:I)` | `V(0:key=S,1:mouse=(x:I,y:I,buttons:I),2:close=U,3:tick=U,4:focus=B,5:wheel=I,6:key_up=S,7:resize=(width:I,height:I))` |
| 5 | `destroy` | `window:I` | `U` |
| 6 | `set_title` | `(window:I,title:S)` | `U` |
| 7 | `start` | `U` | `U`: the session begins |
| 8 | `wait_session` | `U` | `U`, when the session ends |
| 9 | `stop` | `U` | `U`: windows get `close`, text mode is back |
| 10 | `move` | `(window:I,x:I,y:I)` | `U` |
| 11 | `resize` | `(window:I,width:I,height:I)`, then a shared message of pixels | `U` |
| 12 | `resizable` | `(window:I,min_width:I,min_height:I)`; 0: not | `U` |
| 13 | `start_at` | `(width:I,height:I)` | `U`: the session begins at that size |
| 14 | `sizes` (safe) | `U` | `L<(width:I,height:I)>`: the sizes it can start at |
| 15 | `raw_keys` | `(window:I,on:B)` | `U`: `scan` events too |
| 16 | `screen_open` | `input:B` | `I`: a viewer of the screen |
| 17 | `changes` | `(viewer:I,timeout_ms:I)` | `((active:B,width:I,height:I),rects:L<((x:I,y:I),(width:I,height:I))>)` |
| 18 | `frame` | `(viewer:I,((x:I,y:I),(width:I,height:I)))` | `S`: the rectangle's pixels |
| 19 | `inject_keys` | `(viewer:I,keys:S)` | `U` |
| 20 | `inject_pointer` | `((viewer:I,x:I,y:I),(buttons:I,wheel:I))` | `U` |
| 21 | `screen_close` | `viewer:I` | `U` |
| 22 | `own_pointer` | `viewer:I` | `((width:I,height:I),rows:L<S>)`: the pointer's shape; the viewer's frames leave it out |
| 23 | `fullscreen` | `(window:I,on:B)` | `U`: the window has the whole screen (no desktop, top bar or frame; keys and mouse to it), then a `resize` event; one at a time. A window zoomed (10.4) keeps its size instead: no `resize`, shown by the largest whole factor that fits, in the middle |
| 24 | `pointer` | `(window:I,shape:I)` | `U`: the pointer's shape over the window's content: 0 an arrow, 1 a hand (a link), 2 a text I-beam, 3 none (the window shows one of its own) |
| 25 | `remote_calls` | `on:B` | `U`: this machine's services are called from another (ipcd): IPC in the top bar while on and the caller runs |
| 26 | `attach_copy` | `window:I` | `U`: pixels displayd keeps (white), not shared: a program of another machine |
| 27 | `put` | `(window:I,tiles:L<((x:I,y:I),(width:I,height:I),pixels:S)>)` | `U`: an `attach_copy` window's rectangles, 32-bit pixels; shown at once |
| 28 | `resize_copy` | `(window:I,width:I,height:I)` | `U`: an `attach_copy` window's new size, white again |
| 29 | `wait_idle` | `seconds:I` | `B`: true once no key was pressed and the pointer did not move for so long (a full-screen window counts as somebody there); false if the session ended, or another program waits instead |
| 30 | `screen_off` | `U` | `U`: the screen off, until a key, the pointer or the wheel |
| 57 | `popup` | `((window:I,x:I,y:I),(width:I,height:I))` | `I`: a window for a menu, a tooltip, a list that drops down: no frame, not in the bar, never the focus. It belongs to the window given: above it, at x, y from its content's corner, moving with it, gone with it; window 0: to none, at x, y on the screen |
| 58 | `window_frame` | `(window:I,on:B)` | `U`: its title bar and border, or none |
| 59 | `place` | `(window:I,on:B)` | `(x:I,y:I)`: where its content is on the screen; on: `moved` events from now on (`10:moved=(x:I,y:I)`), the pointer told whenever it is over the window, focused or not, and wherever it goes while a button pressed in it is held |
| 60 | `pointer_image` | `((window:I,x:I,y:I),((width:I,height:I),pixels:S))` | `U`: the pointer over its content is this picture, x, y its hot spot (64 × 64 at most, 0xAARRGGBB, premultiplied) |
| 61 | `raise` | `(window:I,focus:B)` | `U`: above the others, and the keys to it if the caller's own window has them, or nobody; else its tab in the bar is lit |
| 62 | `drag` | `(window:I,resize:B)` | `U`: the user drags it from where the pointer is, as by its title (resize: its grip) |
| 63 | `seat` | `(port:I,width:I,height:I)` | `U`: a session in memory (`displayd -m`) shown by the displayd at that port, as a window that has the whole screen (10.19) |
| 64 | `sitter` (safe) | `U` | `I`: who is at the screen, a user's number; 0 without a graphical session, -1 while the names are shown |
| 65 | `lock` | `U` | `U`: the next key, or the pointer moved, asks the first user's password, if there is one: the screensaver's |

The service's own description (`describe`) has the rest, 31 to 56.

- *Pixels are shared, not sent.* After `attach` the same connection
  carries one more message, sent with `MYNOS_IPC_SHARED`: the window's
  32-bit pixels, mapped in both processes. The program draws and sends
  `damage`; displayd copies the rectangle to the screen.
- *Viewers* (16-21): a program reads the screen as composed
  (`screenshot`; a VNC server, mynos-c9g3): `changes` waits, as
  `next_event` does, for the rectangles composed again since its last
  call (the first: the whole screen; 16 at most, else the whole screen),
  `frame` gives a rectangle's 32-bit pixels (0xRRGGBB, little-endian). A
  viewer opened with `input` (`vncd` only, started by a person; else
  `denied`) may also `inject_keys` (as the console gives
  them in raw mode: releases and scan codes included) and
  `inject_pointer` (absolute). Four viewers at most, each its opener's;
  while one is open the top bar says SHARED (REMOTE with input); a
  viewer of a program that ended is closed within a second.
- *Events wait in a queue* per window (64 at most); `next_event` on an
  empty queue keeps its channel until an event comes, or answers `tick`
  after `timeout_ms`; with a negative `timeout_ms`, at once.
- *Input*: the PS/2 mouse (IRQ 12), with QEMU's vmmouse when present,
  and a virtio tablet (absolute coordinates, `virtio-tablet-pci`) or
  mouse; keys from the console service, read in raw mode during the
  session.
- *The text console survives*: the picture starts 256 KB into the card's
  memory, after VGA's text-mode memory, and the VGA registers are put
  back after the session.
- At most 4096 windows (memory for those there are), each its creator's (`not your window`); a timer
  thread removes those of programs that have ended.
- *Resizing*: a window made `resizable` gets a grip; displayd draws an
  outline while it is dragged, and on release sends the program `resize`
  with the size asked (a double click on the title asks for the whole
  screen, or the size before). The program answers with the request
  `resize` and new pixels; until then the old ones show.
- **pointer/1**: displayd's second service, `pointer`, on a thread of
  its own: request 0 `move` (dx, dy, buttons, wheel), a mouse's report
  from its driver (`usbd`, a USB mouse): dy positive is down, the
  buttons 1 left, 2 right, 4 middle, the wheel positive up. The io
  privilege only.

**usbd** (the USB) drives an xHCI controller: QEMU's `qemu-xhci`
(`USB=1` for `tools/run-qemu.sh`), a Raspberry Pi 4's or 400's VL805.
It finds its devices when it starts, on the root ports and behind USB 2
hubs (a Pi 4's and 400's devices all sit behind the VL805's own hub);
its log names each by where it is (`port 5.1`: port 1 of the hub on
root port 5). Those that
speak HID's boot protocol, keyboards and mice, become keys for `keys`
(a mouse in its report protocol when its report descriptor is
understood: its wheel too)
(a held key repeated: 500 ms, then 30 a second) and reports for
`pointer`. Without an xHCI it ends at once. Other devices are left to
drivers of their own kind, ordinary processes without privilege, which
ask usbd for them through its service `usb` (protocol usb/1:
`doc/decisions/usb.md`); the command `usb` lists the devices and who
drives each.
A program that is no driver may borrow a whole device (QEMU, for its
guest): usbd asks the user each time, through approvals/1; to the rest of
the system the device is then unplugged, and plugged in again when the
program ends.

**devd** (the USB devices' drivers) starts each of those drivers when a
device it drives is plugged in, and stops it 30 s after the last one
went: none runs for a kind of device that is not there. Its rules are
`/sbin/devices.rc`, a line each, `usb CLASS[/SUBCLASS[/PROTOCOL]]...
DRIVER` (`usb 8/6/0x50 umsd`): an interface of that class nobody holds,
in the device's configuration or another it may be set to. The drivers
are init.rc's, declared `manual`; devd asks init for them (supervisor/1,
as `service start` does), and its log says which it started for which
device. Without USB it ends at once.

**umsd** (USB drives: sticks, card readers, disks) serves each medium
it finds as a block service, `usb0`, `usb1`..., protocol block/1 as
`ata0`'s. fatfs takes `usb0` for `/home/user` when there is no other disk:
a Raspberry Pi started from a USB drive, whose SD card, if any, is then
`sd1`. devd starts it when a drive is plugged in. A drive that goes for a
moment and comes back (the same one) is served again under its old name.

**hidpadd** (game controllers: USB joysticks and pads that speak HID)
serves `gamepad` (protocol gamepad/1, module `Gamepad`): request 0 `pads`
(each controller's number, name, axes, whether it has a D-pad, buttons),
1 `state` (its version, buttons as bits, its D-pad 0 up to 7 clockwise or
-1, its axes from -32767 to 32767), 2 `changed` (the same once it differs
from a version, or after a time). `hidpadd watch` prints the state at
each change. devd starts it for a HID interface usbd leaves; it ends when
it drives no controller (a keyboard's media keys are not one).

**wifid** (the Wi-Fi, `services/wifi/`, being written: btq.9,
`doc/decisions/wifi.md`) drives a Raspberry Pi 4's or 400's Cypress
chip on SDIO (the Arasan SDHCI, GPIO 34-39): it powers it through the
firmware, loads its firmware and NVRAM from `/usr/local/firmware/wifi` (put there by
`tools/make-sd-raspi.sh`), starts it and logs its version and MAC
address. Elsewhere, or when the device tree has no Wi-Fi, it ends at
once. Its service `wifi` (protocol wifi/1, for netd): 0 its MAC address,
1 a frame sent, 2 the status (connected, the network's name), 4 the
signal (the access point's RSSI in dBm, read from the chip every 10 s;
0 unknown: the top bar's network icon); `wifirx`: 3 the frames
received. `wifictl`, for the `wifi` command and the Wi-Fi window (module
`Wifi`; mynos-xfq8), the requests that take seconds, apart from netd's
frames: 5 scan (the networks in range, the strongest first, each name
once: name, channel, signal in dBm, security 0 open, 1 other, 2 WPA2),
6 join (a name and a passphrase, empty for an open network: the current
network left first; up to 15 s, an error saying why it failed; joined,
it is written in `/etc/secrets/wifi.env`), 7 disconnect, 8 on (1: the network
remembered joined again) or off (0: left, nothing joined, scans refused;
`ENABLED=0` in `/etc/secrets/wifi.env`), its state back; 2, 4 and 8 with -1
(asked) as on `wifi`. Its main thread does them, one at a time. netd
asks `wifi`'s status every second: it follows the link, and asks DHCP
again when the Wi-Fi connects to a network; while the Wi-Fi is not
connected it asks the GENET's PHY for a link every second, and a cable
plugged in becomes its card (its MAC address, its interrupt, DHCP).

## E.15 soundd: sound

`soundd` (`services/sound/soundd.c`, C, 2026, a `driver`), registered as
`sound`. It drives a Sound Blaster 16 at `0x220` (QEMU's `-device sb16`,
which `run-demo.sh` adds; v86 has one), IRQ 5, 16-bit DMA on channel 5;
without a card it logs it at boot and ends with code 0, unless the
machine has USB: then it stays for a USB speaker (below). The card reads
its samples from the kernel's **DMA area**: 64 KB of RAM below 16 MB on a
64 KB boundary, as ISA DMA requires, chosen at boot where the bootloader
put nothing and mapped for a driver by call 29 (appendices A and B).
Two halves of 8 KB (46 ms) play in turn; at the card's interrupt for one,
`soundd` fills it again with the mix of what programs play. The output is
44100 Hz, 16-bit, stereo. Each stream has its own rate (22050 Hz from
`open`, 8000 to 96000 from `open_at`), which the mix resamples to the
card's by linear interpolation; after 20 s of silence the card pauses.

On a **Raspberry Pi 4 or 400** the sound goes out over **HDMI**, to the
screen's loudspeakers (`services/sound/hdmi.c`): the same mix, at
44100 Hz, IEC 958 subframes that a DMA channel feeds to the HDMI
transmitter from two buffers of 43.5 ms; the screen is told the rate and
how to rebuild the audio clock from the pixel clock, which `soundd`
measures at boot (its line in the log gives the mode, the pixel clock, N
and CTS). It needs a screen that takes sound, on HDMI 0 or 1: otherwise
`soundd: no screen on HDMI that takes sound` (a screen the firmware
drives as DVI: `hdmi_drive=2` in the card's `config.txt` forces HDMI).
Protocol **sound/1** (`mynos-lib/ocaml/sound.ml`):

| Case | Request | Arguments | Reply |
|---|---|---|---|
| 0 | `info` (safe) | `U` | `(rate:I,channels:I)`: a stream's from `open` (22050, 2) |
| 1 | `open` | `U` | `I`: a stream at 22050 Hz |
| 2 | `write` | `(stream:I,samples:S)` | `U`; waits while the stream holds more than a second |
| 3 | `close` | `stream:I` | `U`, once what it holds has played |
| 4 | `stop` | `stream:I` | `U`: it ends at once; for a duplex stream that ended by itself, an error that says why |
| 5 | `tone` | `(hz:I,ms:I)` | `U`: a square wave, mixed in |
| 6 | `volume` | `level:I` (0–100, -1 asks) | `I` |
| 7 | `open_at` | `rate:I` (8000–96000) | `I`: a stream at that rate |
| 8 | `stream_volume` | `(stream:I,level:I)` (0–100, -1 asks) | `I`: its own volume, before the mix's |
| 9 | `position` | `stream:I` | `(played:I,queued:I)`: its frames the card has played (the clock a player follows), and those it holds |
| 10 | `output` (safe) | `U` | `(rate:I,channels:I)`: the card's (44100, 2) |
| 11 | `open_shared` | `(rate:I,frames:I)`, then a shared message: a 64-byte header and the ring's frames | `I`: a stream whose samples come through that ring |
| 12 | `wait` | `(stream:I,frames:I)` | `U`, once a shared stream's ring holds that many frames or fewer |
| 13 | `pause` | `(stream:I,paused:I)` | `U`: paused (1), it is not mixed and its position stays; 0 plays it again |
| 14 | `input` (safe) | `U` | `(rate:I,channels:I,recorder:I)`: the microphone's (0 and 0: none), and the process that records (0: none) |
| 15 | `record` | `rate:I` (8000–96000) | `I`: a recording, one program at a time; `stop` ends it |
| 16 | `read` | `(stream:I,frames:I)` | `(samples:S,lost:I)`: its next frames, waited for (a second's at most), and how many were lost before them |
| 17 | `source` | `(rate:I,channels:I,frames:I)`, then a ring | `I`: a microphone another service drives (`uaudiod`), filled while its header's `wanted` is 1 |
| 18 | `wanted` | `(source:I,known:I)` | `I`: waits until whether its frames are wanted is no longer as known |
| 19 | `withdraw` | `source:I` | `U`: a source or sink unplugged |
| 20 | `input_volume` | `level:I` (0–100, -1 asks) | `I`: the microphone's level |
| 21 | `sink` | `frames:I`, then a ring | `I`: an output another service drives (`uaudiod`: a USB speaker), which soundd fills with the mix |
| 22 | `pass` | `U` | `S`: a pass, for a service that plays on the caller's behalf (`mediad`): bound to who first shows it, over with the caller |
| 23 | `open_pass` | `(pass:S,rate:I)` | `I`: `open_at`'s, for who has another program's pass; the stream opened with it before ends |
| 24 | `pass_over` | `pass:S` | `U`: the pass and its stream are no more |

A stream is its creator's, and goes when that process ends. A C program
can give a stream its samples through a ring it shares with `soundd`
(`open_shared`; `mynos-lib/include/mynos_sound.h`, `mynos_sound_ring_*`
in libmynos): it writes frames and moves its counter on, `soundd`'s mix
takes them and moves its own; no request and no copy per write. The pace of
the music is the card's: a program writes a second at a time and waits.
`play` (chapter 13) plays tones with module `Sound`, and media files
through `mediad`.

A virtio card's **microphone** (QEMU's, `MIC`) is recorded by one
program at a time, which `input` names to anyone who asks; the card's
input runs only meanwhile. `soundd` keeps the last two seconds not read
yet (`record`, chapter 13).

A **USB speaker or headset** (`uaudiod`, started by `devd` when one is
plugged in; `doc/decisions/usb.md`, choice 5) offers `soundd` an output,
a `sink`: a ring that `soundd` keeps 40 ms of the mix ahead in, at
44100 Hz, which `uaudiod` takes at the device's pace, resamples to its
rate and sends a packet a millisecond. The last one plugged in plays;
the card plays silence meanwhile, and the mix again once it is
unplugged. A microphone is offered the other way, as a `source`. On a
machine with USB but no card of its own, `soundd` stays and mixes at
the clock's pace, for nobody, until a USB speaker comes.

**mediad** (`services/media/mediad.c`, C, 2026), registered as `media`,
plays media (`doc/decisions/media.md`). A program opens a **session** for
one media, feeds it the media's bytes in order (a file's, or a
download's, as they arrive) and plays it; `mediad` finds the format, by
the MIME Sniffing Standard's rules for audio and video, or from the MIME
type the program gives, decodes it and writes the sound to a `soundd`
stream of its own, through a shared ring. The program sends only the
controls. The decoders are the reference libraries, unchanged, in plain
C (`third_party/*/README.mynos`): minimp3 (MP3), libvorbis (Vorbis),
libopus (Opus), dr_flac (FLAC), FAAD2 (AAC, left out by a build with
`MEDIA_PATENTED=0`), and `mediad`'s own for WAV; the containers are
libogg's Ogg and `mediad`'s own readers of WebM (Matroska) and MP4,
plain and fragmented. The encoders' gaps are not played: MP3's LAME
header, MP4's edit list, Ogg's last granule position and WebM's
`DiscardPadding` say where the sound starts and ends. A player thread
tops up each playing session's ring every 20 ms; a ring starts once it
holds a quarter of a second. The time is the card's: `soundd`'s
`position`. Without a card (no `soundd`, or one that refuses a stream)
a session plays silently on a clock, its time and its end as with one,
as browsers play without a sound device. A session is its creator's and goes when that process ends;
a media that is not one, or a damaged one, fails its session and nothing
else. `services/media/mediatool` is the same decoding as a host command,
for tests and fuzzing. Protocol **media/1** (`mynos-lib/ocaml/media.ml`):

| Case | Request | Arguments | Reply |
|---|---|---|---|
| 0 | `can_play` (safe) | `type:S` | `S`: `"probably"`, `"maybe"` or `""` (canPlayType's answer, from the type's `codecs` parameter) |
| 1 | `open` | `hint:S` (a MIME type, `""` to sniff) | `I`: a session |
| 2 | `feed` | `(session:I,bytes:S)` | `U`; 64 MB a media at most |
| 3 | `end` | `session:I` | `U`: all the bytes are in |
| 4 | `info` | `session:I` | `((ready:I,container:S,codec:S),(rate:I,channels:I,duration:I))`, once the headers are read; the duration in ms, -1 unknown |
| 5 | `play` | `session:I` | `U` |
| 6 | `pause` | `session:I` | `U` |
| 7 | `volume` | `(session:I,level:I)` (0–100, -1 asks) | `I` |
| 8 | `status` | `session:I` | `(state:I,time:I,error:S)`: 0 not played yet, 1 playing, 2 paused, 3 ended, 4 failed, 5 seeking (its bytes awaited); the time played in ms |
| 9 | `wait` | `session:I` | the same, once ended or failed |
| 10 | `close` | `session:I` | `U`: it ends, its sound at once |
| 11 | `seek` | `(session:I,time:I)` (ms) | `I`: the byte offset to feed from next |
| 24 | `encode_open` | `(((format:S,sample:S),(rate:I,channels:I)),((bitrate:I,quality:I),tags:L<(name:S,value:S)>))` | `(encoding:I,bytes:S)`: an encoding, the file's first bytes |
| 25 | `encode` | `(encoding:I,samples:S)`, 1 MB at most | `S`: the file's next bytes |
| 26 | `encode_end` | `encoding:I` | `(bytes:S,(offset:I,again:S))`: the last bytes, and those to write again at an offset |
| 27 | `encode_close` | `encoding:I` | `U`: given up |
| 28 | `play_on` | `(session:I,(service:S,pass:S))` | `U`: the session's sound on another sound service than this machine's (`MYNOS_SOUND`'s), with a pass its program had from it; before it plays |
| 29 | `hw_video` | `U` | `L<(codec:S,((max_width:I,max_height:I),(profiles:I,rate:I)))>`: the videos decoded in hardware here (`h264`, `hevc`), the largest picture, H.264's profiles (1 baseline, 2 main, 4 high), the pixels a second; none: software only |

(12 to 23 are Ariadne's and Orpheus's: `Ipc.describe "media"` says them.)

`encode_open` to `encode_close` encode sound for a program that writes a
file, in MP3, by LAME: samples `s16` or `f32`, 1 or 2 channels, a rate of
MP3's, a constant `bitrate` in kbit/s, or 0 and a `quality` from 0 (the
best) to 9. `Media.encoder` does the whole of it onto an `out_channel`;
the command is `encode` (chapter 13). Each encoding has a thread of its
own: what plays does not wait for it.

A seek drops the sound queued and keeps the session playing or paused
(an ended one paused). Its reply is the end of the bytes fed so far, or,
when the place is past or before them, that place: the bytes held are
dropped and the client fetches from there (a `Range` request). The place
is exact in WAV, MP3, AAC (ADTS), FLAC, Ogg and MP4 files, to the
millisecond in WebM, whose timestamps are milliseconds. In an MP3 file a
place past the bytes fed is estimated from its Xing or Info header, or
from its bitrate. A FLAC file seeks once all its bytes have come, a
fragmented MP4 by decoding from its start.

At the end of each media, `mediad` logs its decoding time against the
time it plays. In QEMU without KVM, an i386 decodes MP3 at about 1.3
times the speed it plays, AAC at about 1.1 and FLAC at 10; an x86-64
decodes them at 5 to 20 times.

## E.16 pagerd: memory from the pager

`pagerd` (`services/pager/pagerd.ml`, OCaml) is the external pager of
appendix B.14: `init` starts it as a driver, since becoming the pager
needs the `io` privilege, and it registers as `pager`, protocol
**pager/1** (`mynos-lib/ocaml/pager.ml`; libmynos speaks it too, for
C's `mmap` of a file):

| Case | Name | Request | Reply | Safe |
|---|---|---|---|---|
| 0 | `map` | `((path:S,offset:I,length:I),mode:I)` | `(page:I,length:I)` | no |
| 1 | `unmap` | `page:I` | `U` | no |
| 2 | `stats` | `U` | eight counts (below) | yes |
| 3 | `alloc` | `pages:I` | `I` (the first page) | no |
| 4 | `sync` | `page:I` | `U` | no |
| 5 | `budget` | `pages:I` | `U` | no |

`map`'s mode is 0 read-only, 1 shared (changes to the file), 2 private.
A region's place is a page number (OCaml's integers have 31 bits, an
address 32). `stats` gives the regions open, the pages given and
refused, those in memory and the budget, the pages swapped out and in,
and those written back to their files.

**A file that processes share in their memory** is read and written by
`pagerd` for all, so that `write`, `read` and the mappings show one thing:
its service answers `mapped`, and `libmynos` asks `pagerd` instead
(requests 9 to 13: `map_lent`, `read_at`, `write_at`, `cut`, `give_back`), of
a descriptor the service has lent it, with the program's rights and no
more. Programs linked before December 2026 do not take part
(`doc/decisions/pager.md`, "One file, written and mapped").

Two threads: one serves pager/1; the other waits for faults
(`Pager.wait`), makes room if the budget is reached (the clock of B.14:
`query`, `evict`), reads the page (from the swap, the file, or zeros)
and gives it (`Pager.supply`), or refuses it if the file cannot be
read. A region lasts until its owner unmaps it or ends.

```
  a program touches m.{i} ──fault──► kernel ──V──► pagerd (its pages thread)
                                         ◄──evict── │ the budget reached: the clock
                                                    │ reads the page:
                                                    └──fs/1──► /var/swap, or its file
  the program goes on ◄──the page, moved── kernel ◄──supply── pagerd
```

`mapcat` (chapter 13) tries all of it from the shell.

## E.17 power: init as a service

**power/1** (`mynos-lib/ocaml/power.ml`) is served by `init` itself, as
`power`: case 0 `shutdown` and case 1 `reboot`, both `U` → `U`. `init`
replies first, then acts from another domain 0.2 s later: it stops the
graphical session (display/1 `stop`), then writes ACPI's sleep state 5
to the power-management ports of QEMU, Bochs and VirtualBox, or pulses
the keyboard controller's reset line. Any process may ask; for a user
who is no administrator, `init` does it at once if that user sits at the
machine and nobody else is in, else asks an administrator (6.14). Case 2
`people` (`U` → `(at_once:B,others:[(name:S,what:S)],admins:[S])`) says
which, and who is in; case 3 `allowed`
(`(restart:B,name:S,password:S)` → `U`) takes an administrator's name and
password.

> **THE MyNOS FACTOR — Turning the machine off is a request.**
> `shutdown` is not a system call but a typed message to a service that
> happens to be `init`. The service explorer or a language model's tool
> can send it the same way, and it describes itself like any other.

**supervisor/1** (`mynos-lib/ocaml/supervisor.ml`) is `init`'s too, as
`supervisor`: the services it supervises. Case 0 `list`, case 1 `start`,
case 2 `stop`, case 3 `restart`, the last three with a service's name;
each answers with the services' names, command lines, packages, pids and
states. `start` and `restart` answer when the service has registered a
name, so that the next program finds it. Case 4 `details` adds to each
whether it is essential or a driver, whether it starts at boot and by
default, since when it runs, its restarts, what it needs and what needs
it; cases 5 `on`, 6 `off` and 7 `default` choose what starts at boot
(`/etc/services`). `pkg` asks when a package with services is installed,
upgraded or removed, `sh`'s `service` for the user and the packages'
scripts, the Services window's Manage tab. Any process may ask; a driver
is only turned on or off at boot, and an essential service (`init.rc`'s
first phase, before `await disk`, and the shell) is restarted, never
stopped (`doc/decisions/service-management.md`).

**svclog/1** (`mynos-lib/ocaml/svclog.ml`) is `logd`'s, as `svclog`: what
each service wrote. Case 0 `lines` (a service's last lines), case 1
`name` (`init`'s: a process is that service), case 2 `names`. `logd`
follows the kernel's log, where most services write (a line is a
service's by its first word, `httpd: ...`), and is the console, `svcout`
(console/1), of the services of the second phase and the packages': it
writes on what they write, as before, and keeps it.

A line `provide NAME PROGRAM` of `init.rc` is a service that a package may
provide in the system's place (`js`: `jsd`, or a package's;
`doc/decisions/service-providers.md`). `init` starts the one chosen with `pkg
use`, else a package's, else the system's, and goes on to the next if one
fails or does not answer the requests this MyNOS makes. The providers are in
`list` under the service's name; a request on one is answered with all.

## E.18 emu/1: the emulators

**emu/1** (`packages/retro/emu_proto.mli`) is served by each emulator a
package brings, under `<machine><pid>`: `zxspectrum` as `zx<pid>` (`zx128`: `zx128<pid>`),
`camlboy` as `camlboy<pid>`, `msx` as `msx<pid>` (`msx2`: `msx2<pid>`). They are programs a user starts, not
services `init` keeps, and their names change with their pids:
`Emu_proto.find "zx"` lists those running. Twenty requests: `info`,
`regs`, `peek`, `disasm`, `screen_text`, `screenshot` (safe), `pause`,
`resume`, `step`, `frames`, `break`, `unbreak`, `breaks`, `wait`,
`keys`, `poke`, `load`, `save_state`, `load_state`, `reset`. A request
a machine cannot serve answers an error that says why (a Game Boy has
no text screen). The requests are done by the emulation loop between
frames, answered at once or later (`wait`, `keys`), from a queue a
thread fills (`packages/retro/emu_service.ml`). Chapter 25 shows them
at work.

## E.19 mountd: the mount tables

Where a path lives (mynos-ewyy.1, doc/decisions/filesystem.md):
`services/mount/mountd.c`, C, the first line of `init.rc`. Protocol
**mount/1** (`mynos-lib/ocaml/mount.mli`, `mynos-lib/include/mynos_mount.h`):

| Case | Request | Arguments | Reply | Safe |
|---|---|---|---|---|
| 0 | `mount` | `(path:S,service:S,ro:B)` | `U` | |
| 1 | `umount` | `path:S` | `U` | |
| 2 | `bind` | `(from:S,to:S,ro:B)` | `U`: `to` is what `from` is | |
| 3 | `list` | `U` | `L<((path:S,service:S),(root:S,ro:B))>`: the caller's table | yes |
| 4 | `resolve` | `path:S` | `(service:S,name:S,ro:B)` | yes |
| 5 | `unshare` | `U` | `I`: a namespace of the caller's own, its number | |

- *A table per namespace.* A process's namespace is a number the kernel
  keeps, its parent's at `spawn` and `fork` (native call 47,
  `mynos_namespace`); only a process with the namespace privilege
  (`MYNOS_PRIV_NS`: the boot modules, and `mountd`, which `init` gives it)
  sets another one. `mountd` keeps a table for each; 0, the system's, is
  read from `/etc/fstab` at start, before `mountd` registers its name
  (until then libmynos takes `/` for the RAM disk). `unshare` copies the
  caller's table into a new namespace and puts the caller there; its
  children from then on are there too.
- *A generation per namespace.* After a change `mountd` tells the kernel
  (`MYNOS_NS_CHANGED`): each namespace has a counter (64 of them, by its
  number modulo 64). libmynos reads its namespace's counter and its
  namespace at every path, two system calls, and asks `mountd` for its
  table (`list`) only when one changed. A `bind` in an agent's namespace
  makes no other process read its table again.
- *Any service that speaks fs/1 can be mounted*, at any path; the
  folders above a mount point that do not exist are shown (`/mnt` for
  `/mnt/usb0`). A mount read-only is enforced by libmynos (`EROFS`).
- *One request at a time*, as the registry's. If `mountd` ends, `init`
  starts it again and it reads `/etc/fstab` again: the namespaces of
  their own are lost (their processes get the system's table; the
  confined ones, nothing).

| 6 | `confine` | `(profile:S,vars:L<(name:S,value:S)>)` | `I`: the caller confined | |
| 7 | `view` | `(pid:I,service:S)` | `(confined:B,L<(root:S,ro:B,hidden:B)>)` | yes |
| 8 | `profile` | `(profile:S,vars)` | the table `confine` would give | yes |

- *Confined namespaces* (mynos-ewyy.4): made from `/etc/profiles/NAME`
  (fstab's words, `hide PATH`, `$NAME`s from the request); a `mount` or a
  `bind` in one is asked of a person (approvalsd: `ask`, in a thread), a
  hide stays. tmpfs, fatfs and sshfs check each request that names a
  file against `view` (module `Fsguard`), cached by the namespace's
  generation (`MYNOS_NS_GENERATION ns 1`).
- *Their services* (mynos-belk): `service NAME...` in the profile, besides
  those mounted; `mountd` tells the registry (`allow`, E.5) and
  puts the process in the fence (`MYNOS_NS_CONFINE`), which is for good and
  its children's too: the kernel refuses the other ports, a signal to who is
  outside, and the recorder. `$CONSOLE` is the console of who makes the
  fence, `$SERVICES` what `/etc/fences` adds. A fence made inside a fence
  has nothing the first has not. If `mountd` ends, the confined processes
  have no table and no file, not the system's.

The commands `mount`, `umount`, `bind`, `ns` (`ns -p`) and `df` speak it
(7.10, `mounts/mount_main.ml`). Each change of a table is a mark of the
recorder; libmynos marks each open's resolution (mynos-ewyy.8), cut at
the kernel's 56 bytes of an event.

**userd** (`services/users/userd.ml`, mynos-t6ra) serves `users/1`: who the users
are, and who a program is. A program asks to become a user's (`login`, with the
password; `become`, without, for the system's programs), and userd, alone with the
privilege, has the kernel change it (native 52, `user`). The list is `/etc/users`,
the passwords (bcrypt) `/etc/secrets/users`. It also sends the signals that the
kernel refuses and an administrator, or a terminal, may send; it makes a command
the system's (`sudo`), asks an administrator for a package, removes a user. The
services look at their callers themselves (`Identity`, `mynos_user`).

**secretsd** (`services/secrets/secretsd.ml`, mynos-ewyy.7) serves fs/1
as `secrets`, at `/etc/secrets`: the disk's `etc/secrets`, which fatfs
gives to it alone. Its rules (`/etc/secrets/rules`, else its own) name
who reads and writes each secret: `PROGRAM`, `PROGRAM@PARENT`,
`@init` (init's own children). A confined caller asks a person.

**svcfs** (`services/svcfs/svcfs.ml`, mynos-ewyy.6) serves fs/1 as
`svcfs`, at `/svc`, read-only: a folder for each service registered,
with `schema.json` (its description as JSON Schemas, module `Tools`) and
a file for each request that is safe and takes no argument, made at its
first read (a stat does not make it; its size is 0 until then; an answer
waited for 10 s at most). svcfs itself is not among them: describing
itself while it answers would wait on itself.

**procfs** (`services/procfs/procfs.ml`, mynos-7wqy.9) serves fs/1 as
`procfs`, at `/proc`, read-only: a folder for each process, with `stat`,
`status`, `comm` and `cmdline` as Linux's, `self` a symbolic link to the
caller's, and `uptime`, `meminfo`, `stat`, `loadavg`, `mounts`. Over the
kernel's process list and statistics, and the arguments the kernel keeps
of each process (MYNOS_EXEC_ARGS, 4 KB at most); no environment and no
open files. The load average is the processors' busy share, damped as
Linux's. `doc/decisions/proc.md`.

## E.20 2002 and 2026

The last commit of the original project (tag `legacy-2008`) had four
services, all in C, each with its own struct protocol: the
**registry**, **memrofs**, and two drivers, **keyboardd** and
**seriald**.

- **The registry** kept its C, its linked list and its 20-byte names. It
  lost its thread per request (2026-11-16), gained owners (2026-11-17)
  and a list of its names (2026-11-18), and the same day its struct
  protocol (`REGISTER`, `LOOKUP`, `DELETE` in 2002, the client's pid
  inside the request) became registry/1.
- **memrofs** kept its 2002 structures and RAM disk format. Its protocol
  was replaced twice: by a new C protocol (2026-11-16; the old one tied
  open files to the client's channel number and had an empty `LSEEK`),
  then by fs/1 (2026-11-18).
- **keyboardd** and **seriald** are still built and booted by one of the
  tests (`tools/run-tests.sh`), but the system does not start them:
  consoled took the keyboard, with keyboardd's scan code tables
  (`services/keyboard/keymap.h`), and reads the second serial port
  itself.

Everything else is from 2026: consoled, tmpfs, ata and fatfs
(2026-11-16); netd, httpd, llmd and displayd (2026-11-17); power/1 in
init (2026-11-18); soundd and clipboard (2026-11-22); pagerd
(2026-11-23). Typed IPC arrived on 2026-11-17 with block/1, then
net/1; fs/1, registry/1 and console/1 replaced the last C struct
protocols on 2026-11-18. The drivers are mixed: consoled, netd,
displayd and soundd are C, living with C libraries (lwIP, mbedTLS) and
interrupt threads; ata and pagerd show that a driver can be an ordinary
OCaml bytecode program with the `io` privilege.

## E.21 Known limits

- fatfs and ata answer one request at a time: two programs reading
  `/home/user` wait for each other (mynos-cui). So does consoled, whose main
  loop is held by a `read` until a line comes; it also waits without a
  timeout for the request of a client that has connected (mynos-f2d).
- TLS is for clients only, without revocation checks; C programs'
  sockets (14.2) have no TLS: they use `net/1` for it.
- The `io` privilege is all or nothing (mynos-37p): every driver can
  touch every port.
- Whose a caller is, each service looks at by itself (module `Identity`,
  `mynos_user`; `doc/decisions/users.md` has the list: the disks' sectors for
  the system, power and the network's settings for administrators): a new one
  that forgets to ask serves every user. The kernel closes only the ports of
  the users' own programs.
- The file services do not close the descriptors of a client that has
  ended, unlike netd's sockets and displayd's windows (mynos-f2d).
- memrofs is flat; paths inside a service are at most 255
  characters (the RAM disk's names, 63); `rename` works within one service.
- The registry and memrofs are boot modules: if either ends, nobody
  starts it again.
- No request is sent twice: a service that dies while handling one
  leaves its client with an error, not a retry.
