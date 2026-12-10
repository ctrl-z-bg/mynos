# Decision: the event recorder and the trace player

- **Issue:** mynos-cub (the owner's idea, 2026-11-17)
- **Date:** 2026-11-17
- **Status:** accepted (2026-11-17) and implemented: `mynos-core/kernel/trace.c`,
  module `Tracer` (`mynos-lib/ocaml/tracer.mli`; `Trace` is taken by the
  toplevel's compiler libraries), the `trace` program (`trace/`). Messages
  keep their first 56 bytes (events are 96 bytes). Next: mynos-6yr.
  Across machines (`Tracing`, `traced`, `trace -m`): mynos-hhmr.13;
  measures from such a recording (`trace measure`): mynos-hhmr.14.

## Goal

Record every interaction between the parts of the system while something
runs (the kernel, the services, the programs), then look at it: what
called what, with which request, how long it took. For learning how
MyNOS works first, for debugging second. A microkernel suits this:
the parts interact only through the kernel, which can see all of it
without changing any service.

```
mynos:/$ trace cat /disk/hello.txt
hello
   ms  from            to             what
0.000  sh(14)        → fatfs(7)     fs OPEN "hello.txt"
0.390  fatfs(7)      → ata0(6)      block/1 Read (2061, 1)
1.104  ata0(6)       → fatfs(7)     Ok (512 bytes)                0.71 ms
1.250  fatfs(7)      → sh(14)       OK 3                          1.04 ms
...
```

## Choices

### What is recorded, where

In the kernel, at the points every interaction passes through:

| Event | When | Fields |
|---|---|---|
| `Process` | at the start of a recording, one per live process | pid, name |
| `Spawn` | `spawn`/`fork` | parent, child, child's name |
| `Exit` | a process ends | pid, status |
| `Connect` | a client's connection is accepted | client, server, port, channel |
| `Send` | a message is sent | sender, receiver, channel, size, its first 56 bytes |
| `Recv` | a message is received | receiver, sender, channel, size |
| `Free` | a channel end is freed | pid, channel |

Each event has a sequence number, the time (the processor's time-stamp
counter, calibrated against the 100 Hz timer), the pid and the thread.
Events are 96 bytes; they go to a ring buffer in the kernel (8192 events,
768 KB, allocated when a recording starts). When it is full, new events
are dropped and counted, not old ones overwritten: a recording keeps its
beginning. When nothing is recorded, the cost is one test of a flag.

Processes get a **name** (the program's base name; for `ocamlrun X.byte`,
`X`), which the kernel did not keep so far.

Not in this first version: semaphores, futexes and the Linux
system calls (`write` to the screen...). They can be added as event
classes later. (Interrupts were added: `TRACE_IRQ`, `irq.c`.)

### Meaning: the first bytes are enough

Typed IPC messages start with the protocol id and the request's case
number, in the `Wire` format: 56 bytes are enough for the player to show
`block/1 Read (2061, 1)` or `net/1 Connect ("10.0.2.2", 80)`, and a reply
as `Ok …` or `Error "…"`. The C protocols are decoded too: the file
services' requests (`mynos_fs.h`) start with their type and descriptor,
the registry's with its command and name. Other messages are shown as
bytes.

A **call** is reconstructed from the channel, as in distributed tracing
(OpenTelemetry's spans): with one connection per call, the client's
`Send` and the `Recv` of the reply on the same channel are its start and
end; calls made by the server meanwhile are nested in it.

### Control, recording, playing

- A native system call (`trace`, 32): start, stop, read the events (into
  the caller's memory, checked), status. Module `Trace` in OCaml.
- The program `trace`:
  - `trace COMMAND...` runs the command under `sh -c`, records everything
    meanwhile, saves the recording to `/tmp/last.trace` and prints it;
  - `trace -o FILE COMMAND...` saves it there;
  - `trace -s SECONDS` records the whole system for a while;
  - `trace show FILE` and `trace calls FILE` print a recording (the events;
    the calls with their durations, nested);
  - `trace json FILE OUT.json` exports it in the Chrome trace event format,
    which [Perfetto](https://ui.perfetto.dev) shows graphically: one track
    per process, calls as boxes, arrows between them. `httpd` serves
    `/disk`, so the file can be opened from the host's browser at once.
- The recorder keeps the events in memory while the command runs and
  writes the file at the end, so that its own writes to the disk are not
  in the recording.

Alternatives: recording in each service (an `Ipc` wrapper) would need no
kernel work but would miss the C services and the non-typed traffic, and
could not be trusted to be complete; overwriting the oldest events
(Linux's ftrace default) suits "what happened just before the crash",
which can be an option later.

## Marks, and the system as it is (2026-11-18, mynos-bm9)

- **Marks**: a program labels a moment of a recording (`Tracer.mark
  "model call 2"`; operation 5 of native call 32): an event `Mark` with
  its pid and the label's first 56 bytes, if a recording is on. `trace
  calls` prints marks among the calls (`# agent(14): run_ocaml: ...`).
  The agent marks each model call and each tool it runs, so a recording
  shows what each of its decisions made the system do.
- **The live processes** (native call 33, `Mynos.processes`): pid,
  parent, privileges, threads, name, for each one. The **registry lists
  its names** (request 4, `Mynos.registered`): name, port, owner. `ps` in
  `sh` shows both: which process serves which name. With these, a window
  can draw the system as it is now (mynos-81t).

## Across machines (2026-12-07, mynos-hhmr.13)

To see what every machine did for one task of the agents, the
recordings of several machines are taken at once and joined into one
(module `Tracing`, `trace/traced.ml`):

- **Each machine records itself.** `traced` serves this machine's
  recorder as protocol `trace/1` (`start` for at most N seconds, which
  answers with the machine's name; `stop`, which answers with the size,
  the clock's rate and the events lost; `chunk`, the events from an
  offset, 256 KB at most). It drains the kernel's buffer every 50 ms and
  keeps at most 16 MB. Another machine calls it through the IPC bridge,
  once exported (`trace full b`). Every message's first bytes are in a
  recording, so a caller that proved no key may not start one.
- **`trace -m pc,pi400`** starts recording here, then on each machine,
  runs the command (or waits `-s` seconds), stops them, fetches their
  events, and saves one file (magic `MYNOSTRM`: the parts, where each
  was put, the raw events). `show`, `calls` and `json` take it like a
  single recording's.
- **Joined in causes: the bridge marks its messages.** `ipcd` numbers
  every message on each of its channels, both ways, and marks it if the
  machine is being recorded: `bridge >pc q12.3` (the 3rd message sent
  to pc on channel 12, from the side that imported: `q`; from the
  exporting side: `r`), `bridge <pi400 q12.3` where it arrives. The
  channel's number and the message's count are the same on both
  machines, so the two marks of a message are found and joined. This is
  the id the bridge carries: no field was added to its frames, the
  counting is done the same way on both sides (one link, in order).
  OpenTelemetry carries a trace id in every request instead; MyNOS's
  messages are typed bytes that the bridge does not change, and the
  recorder already sees every message, so counting suffices.
- **Joined in time.** Each recording counts from its own start, on its
  own clock. A machine's recording began while the first machine waited
  for its `start`: between the marks `trace: start pc` and `trace:
  started pc`, a bound. Every joined message is another, as in NTP: one
  sent from p to q says that q's clock is at least (sent on p) −
  (received on q) ahead; one from q to p, at most. Each machine is put
  in the middle of all its bounds, the first machine's clock being the
  reference, machines with messages to one already placed first. `trace
  calls` says where each was put, give or take how much. In QEMU, with
  SSH in bytecode, a round trip is half a second, and the uncertainty
  about a quarter of a second; on the Pi and a PC it is the network's
  and the cipher's time.
- **Perfetto.** Each machine's processes are named `pc: fatfs(7)` and
  sorted together (pids moved by 100,000 per machine); the bridge's
  marks are short boxes on ipcd's threads, and each message is an arrow
  from one machine's box to the other's. The agent marks its model
  calls and tools whoever records (no longer only its own recordings),
  and `agentd` marks where each task starts (`task 3 for pi400: ...`)
  and ends.

Measures (2026-12-08, mynos-hhmr.14): `trace measure` reads the
agents' marks back (doc/decisions/agents.md, *The measures*): for that
`agentd`'s end mark carries the tokens and money a task used (`task 3
done, 36 tokens, 0.00046`) and `ipcd`'s a frame's bytes (`bridge >pc
q12.3 412`, nettools 1.7; an older ipcd's marks still join, without
bytes). Marks are the measure's whole source: nothing new in the
kernel.

Not done: a recording that follows one task only (a filter by the
arrows reachable from its first call), the clocks' rates corrected
between machines (each one's rate is measured against its own 100 Hz
timer: an error of a tick over the recording).

## Later

Filters (a program and what it talks to), more event classes, a graphical
player in MyNOS (done: the recordings window, `doc/decisions/gui.md`),
deterministic replay of a
service from its recorded inputs.
