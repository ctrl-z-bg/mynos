# Decision: POSIX, a compatibility layer over the services

- **Issues:** mynos-otuj (the epic), mynos-otuj.1-.4 (its phases);
  mynos-uqn (signals)
- **Date:** 2026-12-22
- **Status:** the plan accepted by the owner (2026-12-22: "if this solves
  everything, and the kernel needs few changes, let's do it"); work on the
  branch `posix`; phases 0 to 2 merged into `next` on 2026-12-22, phase 3
  on 2026-12-23, by the owner's word. The choices below are proposed where they say so.

## The question

Programs of other systems (QEMU, NetSurf, DOSBox, ScummVM, jsd's V8) are
ported to MyNOS through musl and libmynos. Each port finds what POSIX
lacks and works around it. How much of POSIX should MyNOS have, where,
and how should a fix reach programs already built?

## Choices

### 1. POSIX is libmynos's, over the services

A POSIX function is a library function that asks a service over IPC, as
address-space-regions.md already has it for memory. The kernel adds only
what a library cannot do. **MyNOS's own programs use the services**, not
this layer: a typed request says more than a file descriptor, and it is
what the tracer, the agents and `describe` see.

### 2. What the ports need, not all of POSIX

Users and permissions (identity-and-permissions.md), `ptrace`, System V's
IPC and a full `/proc` are out (pseudo-terminals were, until 2026-12-23:
pty.md). The measure is a list
of programs: QEMU, NetSurf, DOSBox, ScummVM, joe, qemacs and V8 with fewer
patches than today; then (proposed) busybox or coreutils, git, Python.

### 3. Measured, not guessed: `tools/posix-gaps.py`

The kernel says each missing call once in its log, but that finds only
what a test happens to call: a whole suite on x86-64 (2026-12-13) shows
one real gap, `fcntl`, since closed. The tool reads musl's `libc.a`
instead and lists the functions whose Linux calls neither the kernel nor
libmynos answers. It showed gaps nobody had listed: `remove` and
`tmpfile` call `unlink` themselves, so they fail though libmynos has
`unlink`.

### 4. A section for each function, not a file for each function

`fileio.c` is one object, and came whole into every C program. Splitting
it was the plan; compiling libmynos with `-ffunction-sections
-fdata-sections` and linking with `--gc-sections` (mynos.mk) does the same
without moving code. The code of an empty `main`, in bytes:

| | before | after |
|---|---|---|
| x86-64 | 90,662 | 61,942 |
| AArch64 | 95,038 | 68,382 |

What a program does not reach costs it nothing, so the layer can grow.
`__mynos_linux_calls`, the generation's mark, stays: the link names it.

### 5. One libc, musl's objects with libmynos's in their place

Today musl is unchanged, and libmynos, first on the link's line, takes the
place of its functions. In a shared `libc.so` that no longer works: its
calls to itself are bound when it is built. So MyNOS's libc is built from
musl's sources (1.2.5, the release's tarball, its checksum checked), and
the objects that define what libmynos defines are left out for
libmynos's: an overlay, not a fork.

Tried on x86-64 (2026-12-22), the link only, not yet run: 84 of musl's
1347 objects left out, no public symbol of musl's lost, 737 KB of code
(musl's own: 655). Two things found:

- `__init_tls` must be musl's loader's in the shared library (an empty
  one there: the loader sets the TLS up itself), libmynos's in a static
  program;
- where musl's name is a weak alias (`malloc`, `fstat`), its object can
  stay, or its inner name (`__fstat`) needs an alias to libmynos's.

### 6. Static programs keep working

The packages published are static and carry their own libmynos: nothing
here changes the native calls or the protocols they use. `init`,
`mountd`, `pagerd`, the file services and the disks' drivers stay static
always, since the loader reads libraries through them.

### 7. A fork's descriptors, without the kernel

A descriptor belongs to the process that opened it, so a forked child
could use none of its parent's. fs/1 gains `share` and `take`: before a
fork libmynos asks the service for another descriptor of each open file,
and the child, and only a child, takes it. The position is then the
service's, one for both, as POSIX has it: libmynos stops keeping it (and
the file's bytes) for those files, which are a little slower from then
on; the others are as before. A pipe never lacks its writer in between. Sockets go the same way (net/1's
`take`): one may belong to several processes, and is closed when each has
closed it. The parent's `fork` returns once the child has all of them: a
daemon's parent, which ends at once, would leave descriptors nobody can
take. Two things follow:

- a program that ends closes its pipes itself (`_Exit`): tmpfs cannot see
  a process end, and a reader waited for ever. For one that is killed,
  tmpfs looks again ten times a second while somebody waits at a pipe;
- a fork that fails is told from one that did not by looking for a new
  child; what was made for it is closed.

### 8. Locks are the file service's, and never wait there

`lock` answers at once, done or what is in the way; libmynos asks again
for `F_SETLKW`, up to every 50 ms. Simple, and a service never holds a
request for long; in exchange there is no order among those who wait and
no `EDEADLK`. Offsets are floats on the wire, whole up to 2^53: an `int`
of the i386 has 31 bits, and SQLite locks bytes from 2^30.

### 9. Local sockets are pipes

An `AF_UNIX` socket is two of tmpfs's pipes; one that listens is a pipe
with its name, in which who connects writes the name of its own two.
`poll`, a fork and a program's end are then the pipes'. Not there:
datagram sockets with a name, the name seen as a file.

**Descriptors passed (`SCM_RIGHTS`, 2026-12-26, mynos-7wqy.19; tmux).**
The sender does not know who will read them (a `socketpair` then a
`fork`: tmux's client and server). So fs/1's `take` gains an offer, with
no change to its wire: `take (fd, -secret)`, secret above 1, from the
descriptor's owner offers it and leaves it the owner's; from another
process with the same secret, it becomes that one's, once (Fsguard's
`heir`, tmpfs, fatfs, ext2fs). sendmsg makes another descriptor of each
file (`share`, the same position, as a fork's), offers it, and writes
its record in a file of `/tmp` beside that way's pipe: from which byte of
the stream, and for each descriptor its service, number, flags and
secret; a terminal by its console's name, one of `/dev`'s by its number.
The record is written before the bytes. recvmsg, once there are bytes,
reads the records, stops a read where the next record's bytes start, and
gives that record's descriptors with its first byte (`take` with the
secret; `MSG_CTRUNC` when they do not fit). A program that passes none
never has the file; the wire of the pipes is as before, for programs
built before. Not passed: sockets and eventfds (`EOPNOTSUPP`). A
descriptor offered and never taken (read with `read`, not `recvmsg`)
stays the sender's, and keeps a pipe open while the sender lives; its
entry in Fsguard's offers stays until the number is used again (to forget
at Close and at the owner's end, when that code is next touched). Between
users the records are not found: `/tmp` shows each user only its own
files (users.md). A system daemon taking a user's descriptor is rare here,
where services speak IPC: left until something needs it.

A terminal given to a process of another session (tmux's server) is not
that process's controlling terminal: the console and the pty let it read
whoever is in front, as Unix does; before, its reads waited for ever.

### 10. A program started is given its descriptors

`posix_spawn` (`popen`, `system`) stands for `fork` and `execve` in most
programs. 0, 1, 2 and those its actions name are shared for the child, and
given to it as soon as its pid is known; it has them before `main`. 0, 1
and 2 go by name too, as `sh` does it: a program built before this, or one
the child starts, opens them. No other descriptor goes to the child, as if
all were `O_CLOEXEC` (`execve` keeps those that are not: exec.md).

### 11. epoll is poll

`epoll_wait` gives its list to `poll`: for programs that have nothing else,
not for speed. `EPOLLET` tells a descriptor again once a read or a write of
it has gone short, which programs written for it go on until.

### 12. A program's numbers are not libmynos's

libmynos gave each kind its own range (files from 20, sockets from 276,
eventfds and terminals from 340). POSIX asks for the lowest number free,
and programs count on it: a table of 256 (QEmacs), `close(0)` and then an
`open` that is 0. Since 2026-12-23 (mynos-5brs) there are two things:

- **numbers**, the program's: 0 to 1023 (`FD_SETSIZE`), the lowest one free
  each time, whatever is opened; closed, one is free at once, 0 to 2 too;
- **names**, libmynos's: from 1024 up, by kind, never told to a program. A
  table, `dup`'s of before, says what each number stands for.

The calls take a name as itself, so libmynos may use them on its own: a
local socket's two pipes, and the files 0 to 2 are redirected to, have a
name and no number. A program that closes all it does not know (`closefrom`)
no longer closes them. `execve` names them to the next program
(`MYNOS_FDS`) before the numbers. `RLIMIT_NOFILE` still says 253, the files
open at once.

### Linux's small calls (2026-12-25, mynos-7wqy.8)

musl makes some Linux calls to the kernel itself, which MyNOS's does not
have; libmynos answers them in the program:

- **fopen's "e" and "a":** musl's fdopen sets close-on-exec and appending
  with the kernel's fcntl. libmynos's fopen sets them with its own and
  gives musl's fdopen the mode without them.
- **sendfile:** read and written in the program.
- **getgroups:** the user's group alone, 0.
- **getrusage:** the process's own processor time, from the kernel's
  ticks, all of it counted as user time. Its children's is 0.
- **wait4:** gives a zeroed rusage. The kernel keeps no child's use.
- **setrlimit, prlimit, ulimit:** the limits are kept and getrlimit gives
  them back, but **nothing enforces them**. A limit lowered is only said.
  A hard limit raised above what MyNOS has (`RLIMIT_NOFILE`'s 253, the
  stack's 8 MB) is refused with EPERM.

## The phases

0. This decision, the measure, the sizes, the libc's overlay.
1. In libmynos alone: `pipe`, `dup2`, file locks, `ftruncate` that
   shortens, `/dev/null` and the like, `posix_spawn`, `ucontext`,
   `AF_UNIX` and `socketpair`, `epoll`, `timerfd`; `remove`, `tmpfile`
   and the `*at` functions, which the measure added. Signals' first phase
   (signals.md), accepted by the owner on 2026-12-22: about a hundred
   lines in the kernel.
2. Memory shared between processes, through `pagerd`: a supply that shares
   a frame, a cache of files' pages, a coherent `MAP_SHARED`, `shm_open`,
   `memfd_create`. Little in the kernel.
3. The dynamic loader, musl's, started by a small program and not by the
   kernel (loader.md, accepted 2026-12-22); `dlopen`; a soname for each
   native generation.

**Not decided here:** `execve`, synchronous signals, process groups. That
is where the kernel's part stops being small. By the owner's decision
(2026-12-23) it is Alessandro's: mynos-tlvd. A real program asked for
`execve` (loader.md, "A program not ours"), done since: exec.md; process
groups too: groups.md; for synchronous signals, signals.md's last part.
