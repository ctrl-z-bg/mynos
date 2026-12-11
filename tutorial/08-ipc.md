# Step 8: messages between processes

**What you will see.** Two programs that talk: `echo`, a server, and
`client`. Then the client prints what the kernel recorded meanwhile:

```
echo: pid 1, listening on port 5
echo: pid 2 connected; my end of the channel is 0
client: pid 2, connected to port 5: my end is 1
echo: 5 bytes, copied, at 0x40017040
client: echo said "HELLO"
echo: 12288 bytes, in pages mapped for me, at 0x40018880
client: echo sent back 12288 bytes at 0x40022880: "A LONG ONE..."
echo: the client has gone, after 2 messages
client: the recording, 15 events
    1018 us  client  connects to    echo    port 5, end 0
    4928 us  client  sends to       echo    end 0, 5 bytes: "hello"
    6364 us  echo    receives from  client  end 0, 5 bytes
    6946 us  echo    sends to       client  end 0, 5 bytes: "HELLO"
    8066 us  client  receives from  echo    end 0, 5 bytes
    9523 us  client  sends to       echo    end 0, 12288 bytes: "a long onexx..."
    ...
   10797 us  client  frees, with    echo    end 0
   11398 us  echo    frees, with    end 0
   11785 us  echo    exits          status 0
```

The last lines are a timeline of the exchange, from the kernel's own
recorder. With this step the kernel is whole: the build has no stubs
left.

**The files.**
- `syscalls.c`: MyNOS's own system calls, on `int $0x90`;
- `ipc/port.c`, `ipc/channel.c`, `ipc/ipc.c`, `ipc/msg.c`: ports,
  channels, messages;
- `trace.c`: the recorder;
- `services.c`: a name table from 2002, which no program uses any more;
- `stats.c`: counters for `free`;
- in `main.c`, the blocks marked `ipc`; in `process.c`, `trace_setName`.

**The programs.** `tutorial/programs/echo.c` and `client.c` link
`libmynos`, MyNOS's library (`mynos-lib`). Its `mynos_*` functions
put their arguments in registers and run `int $0x90`
(`mynos-lib/src/syscall.h`). One line in the output is not theirs:
`Linux syscall 45 not implemented (process 1): -ENOSYS`. musl's
`malloc` (libmynos's `mynos_recv` calls it) first tries `brk` (45),
which MyNOS does not have; the kernel says so once, and musl takes
its memory with `mmap` instead.

## The concepts

**A microkernel's main job.** MyNOS's files, network, console and
windows are services: ordinary processes. A program that writes a file
sends a message to the file service and waits for its answer. The
kernel's part is to carry messages between processes, safely and fast.
The rest of what it does, memory and scheduling, serves that.

**Three objects.**
- A **port** is a number to connect to, with one owner, the process
  that listens on it.
- A **channel** is a connection between two processes, made when the
  owner of a port accepts a process that connects. It has two ends,
  each with its own id and its own queue of incoming messages.
- A **message** is a buffer sent on one end, received at the other.

```
   client ── connectToPort(5) ──►  port 5  ◄── listenPort(5) ── echo
                                      │
                                      ▼ a channel
   client  end 1  ──── messages to echo ────►   end 0  echo
                  ◄─── messages to the client ──
```

What the kernel does not have is names: a port is a number. Finding
which port the file service listens on is the job of a process, the
registry, which owns port 0 (step 9).

**Ids.** Every id carries a *generation*. A port's id is `slot + 10000 ×
generation`, and a slot's generation grows when its port is freed. An
id kept by mistake can never name a later port. Channels do the same,
and their ids name an end: `2 × (slot + 4096 × generation)` for the end
of the process that listened, plus 1 for the one that connected. The
kernel checks that the caller reads the end it names.

**Well-known ports.** Ports 0 to 15 are never handed out by `allocPort`.
A process with the `io` privilege takes one by number, `allocPortP(n)`.
Modules have it, so `echo` takes 5, and `client` knows where to find it.

**Short and long messages.** A message of at most 8 bytes is copied
into the kernel, and from there into the receiver. A longer one is not
copied: its pages are mapped into the receiver's address space, at an
address of the receiver's, copy-on-write in both (step 7's `fork`
trick). 12 KB cost a few page table entries; a page is copied only if
one side writes it. With `MYNOS_IPC_SHARED` the pages are shared for
real, and each side sees the other's writes: that is how a window's
pixels reach the display server.

**Waiting.** `recv` sleeps until a message comes, or until a timeout.
`send` returns when the message is in the receiver's hands: at once if
the receiver was waiting in `recv`, otherwise when it takes it. A
blocking send and receive make calls simple: a request, then the
answer, on one channel. `MYNOS_IPC_NONBLOCK` leaves the message in the
queue (10 at most) and returns.

**Who is calling.** `channelPeer(c)` gives the pid at the other end of a
channel. It comes from the kernel, not from the message, so a program
cannot claim to be another. Services decide what a caller may do with
it.

**The end of a channel.** Each side frees its own end. The first to
free breaks the channel: the other side's `send` fails with
`MYNOS_ERR_BROKEN`, and its `recv` gets the messages already queued,
then `MYNOS_ERR_BROKEN`. A process that ends frees all its ends. This
is how `echo` learns that its client left, and how a service learns that
a client died.

**The recorder.** Debugging a system of processes that talk is reading
who said what to whom, and when. The kernel can record it.
`trace(START)` begins a recording, in a ring of 8192 events of 96 bytes,
until `trace(STOP)`; `trace(READ)` copies the events out. An event says:
- when, as the time stamp counter;
- who, and to whom;
- on which channel, and how many bytes;
- for a message, its first 56 bytes.

The kernel records the processes alive at the start, spawns and ends,
connections, sends, receives, frees and interrupts. `client` prints its
own recording, roughly. MyNOS's `trace` command and its player do the
same with names of requests, calls rebuilt from the channels, and
Perfetto's timelines.

**The native calls.** `int $0x90` works as `int $0x80`: the number in
EAX, the arguments in EBX, ECX, EDX, ESI, EDI, the result in EAX. A
negative result is a `MYNOS_ERR_*` code (`mynos.h`). The trap saves
ECX and EDX, and pushes for each call the registers its C function takes
as arguments.

## The code

**`syscalls.c`.** The trap, `_mynos_syscalls_trap_TRAP`: the `cmpl`
chain, then a block per call. Read the blocks of `send` and `recv`, and
the list of calls in the manual (A.8).

**`ipc/port.c`.** The table of ports (`pTable`), their generations,
`allocPort`/`allocPortP`, and the pair at the heart of IPC:
`connectToPort` queues a request and sleeps on its private semaphore;
`listenPort` waits on the port's semaphore, takes the oldest request,
makes a channel (`allocChannel`), writes the client's end, and wakes it.

**`ipc/channel.c`.** The table of channels, ends and generations
(`SLOT`), `getMyReadChannel`/`getMyWriteChannel`, the queues of
messages, and `__OS_ipc_freeChannel`.

**`ipc/ipc.c`:**
- `__OS_ipc_send`: the checks first (the channel, the buffer is the
  sender's, the end is the sender's, the channel is not broken). Then the
  pages, with `__OS_mapPagesTo` for a long message, or a copy for a
  short one. Then the queue, waking the receiver or sleeping until it
  takes the message.
- `__OS_ipc_recv`, its mirror, with the timeout on the timer queue
  (step 5);
- `initIPC`.

**`trace.c`.** `trace_event` writes one event into the ring;
`_mynos_syscall_trace` is the call. The other calls at its end (`faults`,
`procstat`, `processes`) give `ps` and `sysmonitor` their figures.

**`main.c`.** `__OS_service_initServicesRegistry()`, the table from
2002; `initIPC()`.

## Build, boot, check

```sh
tutorial/check-step.sh 8
```

No stubs: `kernel.elf (0 stubs)` in the build's output.

## The tour

```sh
tutorial/tour.sh 8
```

It stops four times:
1. **The first native call:** `echo`'s `allocPortP(5)`. Gate `0x90` has
   access `0xee00`, like `0x80`; EAX is 21, EBX 5.
2. **The client's first `send`:** the port and the channel in the
   kernel's tables. Port 5 is owned by pid 1. Channel slot 0 has ends 0
   and 1: end 0 is read by pid 1 (`echo`), end 1 by pid 2. The client
   sends "hello" from end 1, so into the queue that `echo` reads.
3. **The long message,** after `__OS_mapPagesTo`. For each of its pages,
   the physical frame in the client's address space and in `echo`'s.
   They are the same frames, read-only in both. The tour reads the
   other process's page tables with QEMU's `xp`, which reads physical
   memory: the kernel sees only the running process's tables.
4. **`echo`'s reply:** `echo` wrote capitals over the message, so its
   pages are new frames, copied on write, and the client's are the old
   ones.

## In the book

*The MyNOS Reference Manual*:
- appendix C (`doc/manual/appendix-c-ipc.md`): the three objects (C.1),
  ports (C.2), channels (C.3), messages (C.4), one exchange step by step
  (C.5), a process's end (C.6);
- appendix G (`appendix-g-recorder.md`): the recorder, its events and
  its system call (G.2–G.5), and what the `trace` command makes of them;
- appendix A, A.8: the native calls.
