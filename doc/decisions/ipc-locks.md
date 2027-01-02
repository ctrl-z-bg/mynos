# Decision: the big kernel lock removed, messages first (finer locks)

- **Issue:** mynos-mg23 (P1), related mynos-1ryo, mynos-y7hr
- **Date:** 2027-01-02
- **Status:** accepted by the owner (2027-01-02); nothing built yet
- **Goal:** no big lock at all in the end. Messages leave it first (41% of
  its time, the core of a microkernel), then memory, processes and the
  rest; when it guards nothing, it is deleted
- **Follows:** doc/decisions/smp.md ("finer locks would be a second stage,
  decided by measurements")

## Why

MyNOS is a microkernel: a file read, a window drawn, a name looked up are
messages between processes. Every send, receive, connection and reply
takes the one big lock (smp.md), so two processes talking on one
processor stop two others talking on another. Measured on an EPYC 9275F,
KVM (mynos-cdeq, smp.md):

| | 4 processors | 8 | 16 |
|---|---:|---:|---:|
| 1 pair exchanging messages, thousands/s | 419 | 420 | 412 |
| 2 pairs, in all | 152 | 188 | 178 |
| 8 pairs, in all | 112 | 115 | 118 |

Two pairs do less in all than one alone. It isn't only turn-taking: the
lock's cache line, and everything the kernel touches under it (the ready
queue, the heap, the counters), move from processor to processor at every
call. More processors don't help: the kernel runs on one at a time.

The owner (2027-01-02): "We definitely need finer grain locks on IPC",
and, asked whether the big lock would go in the end: yes, that is the
goal (below, "After messages").

## What a message touches today

A request from a program to a service (libmynos's `mynos_send` then
`mynos_recv`; the service's `mynos_recv`, its answer, `mynos_freeMsg`):

1. **The channel**: `cTable` (a slot, its generation), the channel's two
   one-way ends (`unichannel_t`: a ring of 10 message pointers, the
   receiver's semaphore, `locked`, the timed waiter).
2. **The message record**: `kmalloc`ed at each send (`msg_t`), freed at
   the receive: the kernel heap, at every message.
3. **The message's bytes**: 8 bytes or fewer are copied into the record
   (`MYNOS_SHORT_MESSAGE_SIZE`); anything longer (almost every typed
   request) is *mapped*: `__OS_mapPagesTo` takes a region in the
   receiver (`rg_alloc`: its region map), writes the receiver's page
   tables (`pte_set`, maybe a new table from the frame allocator), marks
   the sender's page copy-on-write (its page tables, a TLB shootdown if
   the sender has threads on other processors), raises the frame's count
   (`pmem_set`). Then the receiver's `mynos_freeMsg` unmaps it (`munmap`:
   its region map, page tables, the frame's count, a shootdown), and the
   sender's next write into its buffer faults and copies or takes back
   the page.
4. **Waking and blocking**: the receiver's private semaphore
   (`__OS_sem_V`: the semaphore table; its queue a `list_t`, whose
   elements are `kmalloc`ed), the ready queue (global, also a `list_t`
   with `kmalloc`ed elements), `sync_wake`/`wakee` (per processor), then
   the sender's `privP` and `sched()`: the timer queue, `reapZombies`,
   the ready queue's walk, `switchTo`.
5. **Around it**: `proc(receiver)->stopped` (the process table), the
   recorder (`trace_on`), the counters (`kstat`, global and per
   processor), signals that end a receive (`ipcInterrupt`, fault.c).

A connection (`connectToPort`/`listenPort`) adds the port table, a
`kmalloc`ed request, `allocChannel` (the channel table, the two
processes' channel lists).

## Where the lock's time goes today (measured 2027-01-02)

next 9575f711 with DEBUG hold counters (branch holds, not to merge: each
hold of the lock timed from entry to exit, by what came in), x86-64 KVM,
4 processors, this PC (i5-8300H): `ports/wine/check-x11.sh GL=1` with
Wine's CSMT on (boot, `pkg install mesa wine`, wineboot, Xmynos, the
OpenGL and Direct3D 9 tests), about 9 minutes. The lock was held 116 s
of the 4 processors' ~2200 (about a fifth of the time), and processors
waited for it 51 s in all.

| came in for | calls | held, s | each, us |
|---|---:|---:|---:|
| **send** (native 3) | 6.19 M | 17.4 | 2.8 |
| **listen** (native 23) | 3.05 M | 14.4 | 4.7 |
| **receive** (native 4) | 6.22 M | 9.1 | 1.5 |
| **connect** (native 22) | 3.05 M | 5.0 | 1.6 |
| **free a channel** (native 5) | 3.04 M | 1.1 | 0.4 |
| the wake-up IPI (vector 0xF0) | 2.20 M | 18.0 | 8.2 |
| device and timer interrupts | 0.79 M | 14.1 | 17.8 |
| page faults | 7.97 M | 8.6 | 1.1 |
| a thread's own time (native 41) | 28.3 M | 7.0 | 0.2 |
| regions, mmap (native 43) | 5.27 M | 4.5 | 0.9 |
| futex | 0.46 M | 4.3 | 9.3 |

Messages, connections included, are **41%** of the lock's time (47 s of
116), more if the IPI's share is counted: a woken receiver goes on with
its receive under the IPI's hold. Connections alone are 18%: 3 million in
9 minutes, one per request or nearly (which services connect that often
is to be seen: reusing a channel would remove them, with no lock). So
step 4 below (connections) matters as much as the others.

## Measurements before the design (to do first, step 0)

The pairs figures above are from a test not in the tree. Step 0 adds
`tests/smp/pairs.c`: N pairs of processes, each pair exchanging, on its
own channel, (a) empty messages (sync), (b) 8-byte messages, (c) 100-byte
messages (mapped: a typed request's size), (d) a real request to a real
service (a `stat` of a `/tmp` file); thousands of round trips a second in
all, for N = 1, 2, 4, 8, at 4 and 16 processors. With the DEBUG hold
counters (branch holds, not to merge), where each hop's time goes: under
the lock, waiting for it, outside it. That says how much each step below
can give, before it is built: no promises from the table above.

First figures (2027-01-02, next e8ea13df, this PC: i5-8300H, 4 cores and
8 threads, KVM, 4 processors, other sessions' QEMUs running; two runs,
thousands of round trips a second in all, the second run's):

| way | 1 pair | 2 | 4 | 8 | big-lock waits per round trip, 4 pairs |
|---|---:|---:|---:|---:|---|
| sync | 237 | 248 | 235 | 239 | 4.6 of 5 entries, 11 us |
| short | 242 | 248 | 242 | 220 | 4.3 of 5, 11 us |
| mapped | 95 | 89 | 126 | 129 | 5.4 of 7, 20 us |
| conn | 60 | 81 | 95 | 94 | 7.3 of 9, 28 us |

Four pairs on four processors do what one does: at 4 pairs nearly every
entry into the kernel finds the lock taken, and of each round trip's
~17 us of processor time about 11 are spent waiting for it (sync). The
first run gave the same shape (sync 215, 224, 201, 189) but mapped and
conn at one pair 158 and 117: this PC's other load moves those. Eight
processors on this 4-core PC are not a measure (a vCPU holding the lock
descheduled by the host: one pair at 97). Clean figures at 4, 8 and 16
processors on aleforce2 when it is back.

## The design

### Principles

- **The big lock stays**, for everything not listed here: spawn, fork,
  exec, signals' delivery, the process table's changes, drivers,
  interrupts, the pager, the recorder. Only the message path leaves it,
  step by step, each step measured and kept only if it gains.
- **A path without the big lock falls back to it** whenever it meets
  anything unusual (a broken channel, a stopped or dying receiver, the
  recorder on, a signal's receive, a timeout, an error): it lets go of
  its fine locks, takes the big lock and does the call as today. The fast
  path handles the common case; the rare ones keep today's tested code.
- **No allocation on the message path**: the heap stays under the big
  lock; records and queue links become parts of the structures they
  belong to.
- **Programs see no change**: the same calls, the same numbers, the same
  meaning. libmynos and every service are untouched.
- **The same on AArch64**, which has the same big lock (aarch64.md); on
  the i386 (one processor) the fine locks compile to nothing.

### The locks, and their order

Taken only in this order (a lock never waits for one above it):

1. **the big lock** (as today);
2. **a channel's lock**: one spinlock for the channel (both ends): its
   rings, its waiters, `locked`, `receiver`;
3. **a process's memory lock** (step 3 only): its region map and page
   tables, for a mapped message and for `munmap`;
4. **a semaphore's lock**: the existing `semaphores.list[i].mutex`,
   which today yields when busy (it never is, under the big lock), made
   a true spinlock;
5. **the scheduler's lock**: the ready queue, the timer queue, the
   `wakee`s.

Spinlocks are held for a few hundred instructions at most, with
interrupts off (as the kernel runs now). A DEBUG build checks the order
at each acquisition (a per-processor mask of held levels) and panics on
a wrong one: order mistakes are found by the suite, not by a deadlock
months later.

### The big lock follows the thread

Today the big lock belongs to the processor and a thread switch hands it
from one thread to the next (`switchTo` swaps `kdepth`). With a path
outside it, a thread can block holding no big lock and the next thread
may be one that blocked holding it (or the reverse). `switchTo` then:
takes the big lock before resuming a thread whose `kdepth` is not 0,
when the processor does not hold it; lets it go when switching from a
holder to a thread that does not need it. Linux's old big kernel lock did
the same at `schedule()`. This is the riskiest piece (every switch goes
through it) and it comes first, alone, with its own tests (step 1).

### Step by step

Each step on a kernel branch, with checks that fail on the old code where
a bug can show (races: two processors on one channel, a channel freed
while a send waits, a receiver killed mid-send, a timeout racing a send),
a stress run (the pairs beside fork/munmap/kill, an hour), the suite's
lanes, and the pairs' figures before and after. The owner's word before
each goes to next.

0. **Measure** (above): `tests/smp/pairs.c`, the figures at 4 and 16
   processors, where the time goes. Also Cesare's way (mynos-mg23,
   2027-01-02): the virtual processors pinned with `taskset` to host
   cores that share an L3, that don't, and on both of super6k's chips;
   `tests/smp/rusage` and `rss` beside `pairs`. The lock's cost grows
   with the distance between cores (20000 calls beside another thread's:
   4 ms sharing an L3, 12-14 on one chip, up to 87 on both).
0a. **Calls that read only the caller's own state, without the big
   lock**: `getpid`, `gettid`, a thread's own time (native 41: 28.3
   million calls in the Wine run, the kernel's most frequent entry, more
   than sends and receives together). The entry dispatches them before
   `kernel_enter`; what they read is written only by their own thread or
   at its switches. `sched_yield` (14 million) after step 1, with the
   scheduler's lock. Later, if wanted: the thread's time read from a page
   of the program's, no kernel entry (Linux's vDSO).
0b. **Turns for the big lock, an experiment**: today a waiter takes the
   lock by exchange, no queue, and a near core wins first; the 87-166 ms
   runs on super6k look like a far one left behind (not proved). A
   ticket lock (branch handoff 6201eaec, rebased) measured against
   today's on super6k pinned far, and with the host loaded: under a
   hypervisor the processor whose turn it is may be descheduled, and all
   behind it wait. Kept only if the worst wait falls with no loss on a
   loaded host; else a middle way (a waiter that waited too long goes
   first). A queue bounds the wait, not the line's travel: steps 1-4 are
   what reduce that.
1. **No allocation, a scheduler lock, the lock following the thread.**
   Queues whose link is in the thread (`tss_t`: a thread waits in at most
   one queue, `t->queue` says which already), no `kmalloc` for the ready,
   timer and semaphores' queues; the message record a slot of the
   channel's ring, not a `kmalloc`; the scheduler's lock; semaphores'
   true spinlocks; `kstat`'s global counters made per processor or
   atomic; `switchTo`'s rule above. Still everything under the big lock:
   this step must change nothing measurable but the heap's work, and
   proves the pieces.
2. **Send and receive of short and empty messages without the big
   lock.** The channel's lock; channel blocks kept as channels once made
   (a freed slot's block is reused by the next channel there, never
   given back to the heap: a send that looked the channel up while it was
   freed finds a block still a channel's, whose generation says it is
   gone); `receiver stopped` a flag on the end, set under the big lock
   and the channel's lock, instead of a read of the process table. The
   system call's entry goes straight to the fast path for calls 3 and 4
   when nothing needs the big lock, else as today. Measured: pairs (a)
   and (b).
3. **Mapped messages without the big lock.** A process's memory lock
   (its regions and page tables), the frame counts atomic, the frame
   allocator's own lock, the TLB shootdown without the big lock (today it
   relies on it: a processor waiting for the lock flushes). `munmap` of a
   message's pages on the same path, which also shortens mynos-y7hr's
   holds. Measured: pairs (c) and (d).
4. **Connections** (`connectToPort`, `listenPort`, `freeChannel`): 18% of
   the lock's time in the Wine run above. The port's lock (its request
   ring, `locked`), the request a slot of the ring, the channel table's
   allocation under its own lock. First, separately and with no lock
   work, why there are so many: a client that connects for every request
   pays three calls more each time.

Step 1 is the smallest; step 3 the hardest (page tables seen by several
processors: a missed shootdown corrupts memory silently). No time is
promised before step 0's figures.

## After messages: the big lock removed

The kernel is small: drivers, file systems and services are processes
already, and x86-64's kernel is about 14,000 lines (6,000 shared, 2,700
memory, 900 IPC, 4,200 the architecture's). Linux took fifteen years to
remove its big lock because of millions of lines of drivers and file
systems inside it; MyNOS has none there. So each part of the kernel
leaves the lock in turn, under locks of its own, and the lock is deleted
when nothing is left under it:

| part | when |
|---|---|
| the scheduler, its queues, semaphores | step 1 |
| messages, connections | steps 2 and 4 |
| page tables, regions, frames, TLB shootdowns | step 3 for messages and `munmap`, then every page fault |
| futexes, timers, sleeps | after step 3 (the scheduler's lock and the memory lock are there) |
| the console, the kernel log | with mynos-1ryo's fixes (output buffered, written outside) |
| the Linux calls' layer (`linux_syscalls.c`, `calls.c`) | call by call, each on the locks of what it touches |
| processes and threads: spawn, fork, exec, exit, the process table, reaping | last but one |
| signals, a process stopped or killed while its threads run elsewhere | last: where smp.md's bugs were |
| interrupts' entry | when no handler needs the big lock any more |

The last rows are the hardest and get the most tests. No date is given
before step 0's figures, and none for the whole.

**A rule from now on**, so the end does not move away: new kernel code
says, where its data is declared, which lock guards it (the big lock
included, said as such). Code that touches data of a part already out of
the big lock takes that part's lock, in the order above.

## What was considered and left

- **One IPC lock instead of the big lock for messages**: simpler, but two
  pairs would still take turns on it, and its cache line would move as
  the big lock's does: the measured loss stays.
- **Lock-free rings**: a channel's lock is held for nanoseconds and is
  touched by the pair's two processes only; lock-free code is harder to
  get right for no measured gain.
- **A ready queue per processor**: needed later if the scheduler's lock
  becomes the next limit (step 0 and step 2's figures will say); it
  changes where threads run, the scheduler's decision, not IPC's.

## Trade-offs and risks

- **Concurrency bugs come back**: the big lock made them few
  (smp.md). Each step adds paths where two processors touch the same
  structure; each gets tests aimed at its races before the suite, and
  DEBUG order checks.
- **The fallback doubles paths**: the fast path and today's. The fast
  path is small on purpose; anything unusual goes to the tested one.
- **Memory**: channel blocks are kept once made, their records in them
  (at most 4096 channels, under 1 KB each with two rings of ten records:
  under 4 MB if all were ever open at once; a few hundred KB as MyNOS
  runs today).
- **Gains unknown until measured**: step 0 gives the ceiling; a step that
  does not gain is not merged.
