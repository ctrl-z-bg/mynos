# Decision: who is calling, what it may do

- **Issues:** mynos-nn7 (permissions, safe copies from user memory),
  mynos-c9h (sockets owned by their process; UDP)
- **Date:** 2026-11-17
- **Status:** accepted (2026-11-17), with generational ids instead of a
  serial (the owner's choice); implemented the same day (steps 1-4).
  Follow-ups: mynos-37p (per-port I/O bitmap), mynos-9e1 (IPC between
  threads of one process: done, each end of a channel has its own id).
- **Replaced in part (2026-12-26, branch `users`)** by `users.md`: "MyNOS has one user",
  here and in what follows from it. There are several now: signals, ports, files, the
  recorder, the screen are held to whose a program is. The rest stands: the privilege,
  who is at the other end of a channel, ids that are not used again. The text below is
  left as it was decided.

## The problem

MyNOS trusts every process with everything:

- **Hardware.** Every process runs with IOPL 3 (`process.c`,
  `INITIAL_EFLAGS`): any program, even one typed in the toplevel, can
  reprogram the interrupt controller, the disk or the network card with
  `Mynos.outb`. Any process can take a free IRQ.
- **Kernel objects.** Any process can `P`, `V` or free any semaphore,
  including a thread's private one (on which it waits for its messages) or
  a port's.
- **Services do not know their callers.** A channel connects two
  processes, but a service cannot ask which one is at the other end. So
  netd cannot tell whose socket is whose: any process can read or close
  any socket number, and the sockets of a process that ended stay open (its
  listening port too: a restarted `httpd` cannot listen on 80 again). The
  registry cannot tell who registered a name, nor notice that it ended.
- **Pids are reused** (1-999, round robin), so "process 42" is not a
  stable name for long.
- **A user pointer** is checked at the entry of a system call, but a call
  that blocks (a `recv` waiting) writes into user memory later, when
  another thread of the process may have unmapped it: the kernel faults
  halfway, and ends the process with its state half updated.

## Choices

### 1. Ids that are never reused soon: generations

A first draft gave each process a second number, a serial never reused,
next to its pid. Two numbers for one identity: the pid would have stayed
ambiguous everywhere else (`waitpid`, the recorder, logs). Instead, the
kernel's ids carry a **generation**, as semaphore ids already did
(`id % MAXSEM` is the slot):

```
pid     = slot + 1000 * generation      (processTable has 1000 slots)
channel = 2 * (slot + 4096 * generation) + end   (end 0: listener, 1: connector)
port    = slot + 10000 * generation     (well-known ports: generation 0)
```

A slot's generation grows each time its object is freed, so an id names
one object for its whole life: the next process in the same slot has
another pid, and a stale channel id no longer reaches someone else's new
channel. Looking an id up is the slot, then a comparison with the id kept
in the object (`proc(pid)` in the kernel). Generations wrap so that pids
stay below 10^9; thread ids live between 10^9 and 2^30 (the C library
keeps a mutex's owner as `tid & 0x3fffffff`, the bits above are flags).
This is the "generational index" (slot map) pattern.

Two native calls:

- `channelPeer(channel)` (26): the pid at the other end of one of the
  caller's channels. A service calls it on the channel of a request;
- `processInfo(pid)` (27): its privileges, with `MYNOS_PROC_ALIVE` while it
  runs; an error once it is gone.

No message from the kernel when a process ends: a service that keeps
something for its clients (netd's sockets, the registry's names) checks
its owners with `processInfo` from time to time (netd: every second, in
its loop; the registry: when a name is looked up or registered again). It
is simple, it cannot lose a notification, and the cost is one system call
per owner per second. A notification (a semaphore the kernel `V`s when a
process ends) can come later if a service needs to react at once.

**Table sizes.** They were set in 2002-2004 and never reached then: 1000
processes (a pointer each: the real limit is memory, tens of KB per
process), 2000 semaphores (a static array), 100 channels for the whole
system (one per call in progress, one per request waiting in netd: the
tightest). Channels go to 4096 and semaphores to 4096.

### 2. Privileges: one, for drivers

One privilege for now, **`io`**: port I/O (IOPL 3) and IRQs
(`driverRegister`, enabling and disabling one's own lines). A process
without it runs with IOPL 0: `inb`/`outb` end it with a protection fault,
as any bad instruction does; `driverRegister` returns "denied".

Who has it:

- the processes the kernel starts at boot (the modules: the registry,
  memrofs, `ocamlrun` with init, the old drivers), as today;
- the children a privileged process spawns *asking for it*: `spawn` gets a
  flags argument (the native call has a free one), and a child gets at
  most its parent's privileges;
- init gives it to the lines marked so in `init.rc`: `driver consoled`,
  `driver ata.byte`, `driver netd`; `start` and `respawn` give nothing. So
  `sh`, and everything started from it, has none.

Finer grants (the I/O bitmap of the TSS: `ata` gets ports 0x1F0-0x1F7 and
0x3F6, nothing else) are the natural next step, and fit the same flag.

**Ending another process** (2026-11-18, `kill`, native call 34): allowed
on any process except the idle process and init, and except one that has
a privilege the caller lacks: only a driver ends a driver, so `sh` can
end a service it (or an agent) started, or `llmd`, but not `consoled` or
`netd`. MyNOS has one user, as with Unix's same-user rule; the privilege
is the line that matters. The process ends as if killed (`SIGKILL`: its
parent's `wait` sees signal 9), its IPC, semaphores and memory freed as
when it exits.

### 3. Kernel objects belong to their process

- **Semaphores** made by `initSem` can be used and freed by their process
  only (all MyNOS programs use their semaphores among their own threads
  only). The kernel's own semaphores (threads' private ones, ports') are
  not reachable from user space at all. An IRQ's semaphore belongs to the
  driver that registered the line.
- **IRQ lines**: enabled and disabled by their driver only.
- **Ports**: already checked (`listenPort`, `freePort`, `changeOwner`
  require the owner); `allocPort` took the owner's pid from the caller,
  now it is the caller. Well-known ports (0-15; the registry's is 0) are
  taken by number only, by privileged processes (`allocPortP`).

### 4. Typed IPC: the handler knows its caller

`Ipc.serve`'s handler gets the caller:

```ocaml
type caller = { pid : int; io : bool }
type handler = { handle : 'a. caller -> 'a request -> 'a }
```

(explicit, rather than a hidden "current caller": `httpd` serves from
several domains). The C side gets `mynos_channelPeer(ch, &info)`. The
existing services (`ata`, the tests) take the new argument and ignore it.

### 5. netd: sockets have an owner; UDP

- A socket belongs to the process that made it (`Connect`, `Connect_tls`,
  `Listen`, and `Accept`'s new socket to the caller of `Accept`). A
  request on someone else's socket: `"not your socket"`. Once a second,
  netd checks its owners with `processInfo` and closes the sockets of those that
  ended (listening ones too).
- **UDP** in "net/1" (cases 11-13): `Udp_bind port` (0: any) → a socket;
  `Send_to (s, address, port, data)`; `Recv_from (s, max)` → `(address,
  port, data)`, waiting like `Recv` (and `Set_timeout` applies). Up to 32
  datagrams are kept per socket, then new ones are dropped.
- The registry binds a name to its owner: another process cannot register
  it while the owner lives; it is freed when the owner ends.

### 6. Safe copies from and to user memory

`copy_from_user` and `copy_to_user` in the kernel, with an **exception
table** (as Linux's): the addresses of the instructions that touch user
memory; a page fault at one of them jumps to its fix-up, which returns
`-EFAULT` (Linux calls) or `MYNOS_ERR_INVALID` (native ones) instead of
ending the process. Used first where a call can block before touching user
memory (`recv`, `read` from the console, futexes), then everywhere the
system calls copy. The checks at entry stay: they refuse kernel addresses
early.

### 7. Limits

Running out of pids, semaphores, channels or ports returns
`MYNOS_ERR_FULL` (most calls do already) and logs it once per kind, so
that "the system hangs" becomes "the semaphore table is full".

### 8. Services that come back (2026-11-18)

A microkernel's promise: a service that fails is a process that ends, and
can be started again without the rest stopping.

- **init supervises**: a `start` or `driver` service that crashes or is
  killed (a signal, or an exit code other than 0) is started again, at
  most 5 times a minute. One that ends with 0 decided to (httpd without a
  network; netd without a card now ends with 0 too).
- **Clients find it again**: a restarted service registers its name
  again, with a new port. libmynos forgets a port it cannot connect to and
  looks the name up again; Ipc clients (`Ipc.Make`) do the same, waiting up
  to 3 s for the service to come back. A request is sent again only if it
  was never delivered (the connection failed): one already delivered is
  never repeated. What lived in the old service is gone: its open files'
  descriptors give an error.
- **The kernel's part**: a process's ports are freed at its end even if
  it died listening on one (`__OS_port_freeDead`), and the processes
  waiting to connect to it get an error (`MYNOS_ERR_BROKEN`) instead of
  waiting for ever. A process ended by `kill` has its ports and channels
  freed as their owner (the kernel acts as the dying process meanwhile).

### 9. What stays open, on purpose (2026-11-18)

The documentation's review found three services that serve any process.
The owner decided to leave them open: MyNOS has one user, and they are
tools of that user.

- **The event recorder** (mynos-kwe): any process may record, and a
  recording keeps the first 56 bytes of every message, including what
  other processes read (llmd reading `/disk/llm.env` in the Tour's model
  lesson). It is a window on the whole system, and meant as one. Fixed
  instead: two recordings no longer erase each other (one at a time;
  only the process that started it stops and reads it).
- **The disk's sectors** (`ata0`, block/1): any process may read and
  write raw sectors, beneath fatfs (mynos-dow).
- **Power** (power/1, served by init): any process may power off or
  reboot, as anyone may press a PC's button.
- **The services** (supervisor/1, served by init, 2026-12-07): any process
  may restart one, and stop a package's, as it may kill it; not the
  drivers (package-services.md).

When MyNOS has users, these are the first three to close: the caller is
already known to each service (`Ipc.caller`, section 4).

## Not now

- **Users and files.** MyNOS is single-user; file services do not check
  who reads what. Identity (1) is what they will need.
- **The recorder** stays open to every process: it shows all messages,
  but MyNOS is single-user and it is there to learn from. To revisit with
  users.
- **Capabilities** (handing a socket or a channel to another process) fit
  this model later: the owner becomes transferable.

## Order

1. Kernel: generational pids, channels and ports, larger tables;
   `channelPeer` and `processInfo`; the `io` privilege (IOPL, IRQs,
   `spawn` flags) and `driver` in `init.rc`; semaphores and IRQ lines
   owned. Tests in `tests/stress`: an unprivileged child is ended by `inb`
   and refused an IRQ and someone else's semaphore.
2. Typed IPC and `mynos_wire`: the caller; the registry's names owned.
3. netd: sockets owned and closed with their process; UDP; tests.
4. Safe copies; limits.
