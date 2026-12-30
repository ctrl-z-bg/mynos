# Decision: POSIX signals, over MyNOS's IPC

- **Issue:** mynos-uqn
- **Date:** 2026-11-28
- **Status:** phase 1 (asynchronous signals as messages) accepted by the
  owner on 2026-12-22 and implemented the same day on the branch `posix`
  (posix.md), with the changes at the end; phase 2 replaced by the design at
  the end ("Synchronous signals"), approved by the owner on 2026-12-23 and
  implemented the same day

## The question

MyNOS has no signals. A program cannot be interrupted, only ended; it
cannot learn that its window was resized, that a child ended, that a
timer went off, except by asking. The owner's intuition: a signal looks
like a message, and MyNOS is built on messages. Is that so, and what
would it take?

## What there is today

- `kill` (native call 34, sh's `kill`) ends a process, as SIGKILL would
  (status 137). Linux's kill(2), tkill, tgkill: a signal a process sends
  itself ends it (abort, raise); to another process, -EPERM; signal 0
  checks that it exists.
- Ctrl-C: consoled (and the terminal window) ends the foreground program
  outright (137). The OCaml toplevel dies with its session; a program
  cannot clean up (restore its terminal, remove a temporary file).
- A fault in user mode (a bad access, a stack overflow) ends the process
  (SIGSEGV's status, 139).
- rt_sigaction, rt_sigprocmask, sigaltstack: accepted and ignored (OCaml
  5's runtime refuses to start if they fail).

What that costs, concretely:

1. **Ctrl-C** cannot interrupt a computation in the OCaml toplevel, or
   any program that wants to stop gracefully (`Sys.catch_break`,
   `Sys.signal Sys.sigint`); it kills them.
2. **OCaml's native code**: a stack overflow is a SIGSEGV on the guard
   page, which OCaml's handler turns into the exception
   `Stack_overflow`. On MyNOS a deep recursion in a native program (pkg
   optimize's, ocamlopt's) kills it with 139 instead.
3. **Timers**: `Unix.alarm`, `setitimer`, SIGALRM: nothing happens.
4. **Window size**: kilo installs a SIGWINCH handler (third_party/kilo);
   it is never called.
5. **musl's threads**: `pthread_kill` and `pthread_cancel` send a signal
   to a thread: on MyNOS that ends the whole process.
6. `kill PID` between programs: only the brutal one.

## The intuition, checked

A signal has two natures, and the intuition fits one.

- **Asynchronous signals** (SIGINT, SIGTERM, SIGHUP, SIGWINCH,
  SIGCHLD, SIGALRM, SIGUSR1/2): something outside the program tells it
  something. This *is* a message. POSIX delivers it by hijacking a
  thread (a frame pushed on its stack, the handler run there, sigreturn),
  which is why handlers may only call async-signal-safe functions. A
  message to a thread dedicated to it is safer and simpler: the
  handler runs in an ordinary thread. Precedents: Go (os/signal: signals
  as values on a channel), Linux's signalfd, QNX's pulses, Plan 9's
  notes (a string message), Fuchsia (no signals at all: exceptions go
  to a handler over a channel).
- **Synchronous signals** (SIGSEGV, SIGBUS, SIGFPE, SIGILL, SIGTRAP):
  the thread itself did something. The handler must run *in that
  thread*, with its registers (ucontext), and may change them (OCaml's
  handler moves the PC to raise `Stack_overflow`). This is not a message;
  it is an exception frame. Only the kernel can do it.

OCaml fits the first nature well: its C handler only records the signal
(caml_record_signal) and asks the domain to stop at its next safe point,
where the OCaml handler runs (Sys.signal, Break for catch_break). It may
be called from any thread. So a signal thread that calls the handler
OCaml installed gives OCaml programs the semantics they expect, without
touching the runtime.

## Proposal

**Phase 1: asynchronous signals as messages (most of the value).**

- *libmynos* keeps the signal state, not the kernel: the dispositions
  (sigaction: default, ignore, a handler), the mask (sigprocmask,
  pthread_sigmask: one per process, the handler thread's), the pending
  set. At the first sigaction (not at every start: most programs never
  ask), it starts a **signal thread**, which opens a port and tells the
  kernel (a new native call, `signalPort`).
- *The kernel*: kill(pid, sig) (native and Linux's) checks permissions
  as kill does today (the same rules: not init, not a driver from a
  non-driver), then sends a small message (the signal, the sender's
  pid) to the target's signal port. A target without one gets the
  default action from the kernel: today's (end it, SIGKILL's status for
  SIGKILL, 128+sig otherwise; SIGCHLD, SIGWINCH, SIGURG ignored).
  SIGKILL and SIGSTOP never reach a handler. The kernel sends SIGCHLD to
  a parent with a port when a child ends.
- *The signal thread* receives, and per disposition ignores, runs the
  handler (siginfo_t filled: signo, pid), or applies the default
  (exit(128+sig), so that atexit and stdio flush: a gentler end than
  today's). Masked: held until unmasked.
- *Ctrl-C*: consoled and the terminal send SIGINT to the foreground
  program instead of killing it; a second Ctrl-C within a second
  still kills (a program whose handler ignores it, or that hangs, can
  always be stopped). The terminal window sends SIGWINCH on resize.
- *Timers*: alarm, setitimer(ITIMER_REAL), timer_create with
  SIGEV_SIGNAL: kept by the signal thread (a sleep in it), delivered as
  SIGALRM. ITIMER_VIRTUAL/PROF: not now.
- *Threads*: pthread_kill to a thread of its own process: the handler
  runs in the signal thread (not the target thread: documented);
  pthread_cancel stays unsupported, but no longer ends the process
  (ESRCH instead).
- *Blocking calls* are not interrupted (no EINTR): a program blocked in
  a read sees the signal's effect when the read returns. For Ctrl-C at
  a prompt this matters: consoled also ends the pending read of the
  foreground program (it returns with EINTR), which is the case people
  hit.

Cost, estimated: the kernel's part is small (a port per process, kill's
routing, SIGCHLD: a hundred lines and a native call on three
architectures); libmynos's signal thread, sigaction and friends,
timers: about 400 lines of C; consoled and the terminal: a few dozen;
tests (a C program and an OCaml one: catch_break interrupts a loop,
SIGTERM's handler runs, SIGALRM fires, SIGCHLD arrives, a second Ctrl-C
kills). Two or three days, at the pace of this project. Nothing changes
for a program that installs no handler, except Ctrl-C's exit status
(130 instead of 137).

**Phase 2: synchronous signals in the kernel (OCaml's Stack_overflow).**

On a fault in user mode, if the process has a handler for that signal
(the kernel learns of it from libmynos's sigaction, which passes it on
for these five signals only), the kernel builds Linux's signal frame on
the thread's stack, or on its sigaltstack: siginfo_t (si_addr), a
ucontext_t whose mcontext is *Linux's own layout* for the architecture
(OCaml's handler reads the faulting address and the PC from it, and
writes the PC), and a return through rt_sigreturn, which restores the
registers. Three architectures, three frame layouts (i386, x86-64,
AArch64 with its FP/SIMD record), the restorer as musl provides it.
Without a handler: today's end (139). Cost: harder, a day or two per
architecture with its tests; the benefit is mostly OCaml native code's
Stack_overflow (and debuggers, later).

**Not proposed:** asynchronous delivery into an arbitrary thread
(POSIX's frame hijack for async signals), process groups and sessions
(they came on 2026-12-23, outside the signals: groups.md; job control came without them, 2026-12-07: native call 46 does the
default actions of SIGINT, SIGTERM, SIGKILL, SIGSTOP and SIGCONT, and a
job is a process and its descendants; console.md, 4), real-time signal
queues, per-thread masks with delivery to the unmasked thread. Each
would add machinery for programs MyNOS does not run.

## Trade-offs

- A handler runs in the signal thread, concurrently with the program:
  a C handler that touches the program's data without locks races with
  it (POSIX's handler interrupts the thread instead). For OCaml programs
  there is no difference (the handler only records). For C programs:
  the ones MyNOS has (kilo, binutils, lwIP's) set flags in their
  handlers, which works the same.
- A signal thread costs a thread and a port, only in programs that ask
  for signals.
- Signals stay a library feature over IPC, as everything else in MyNOS:
  the kernel only routes. The tracer sees them as messages.

## Recommendation

Phase 1 now (it fixes 1, 3, 4, 5, 6 above, with little kernel code),
phase 2 when OCaml native programs' stack overflows matter (2). The
owner decides.

## As implemented (2026-12-22)

What differs from the proposal above:

- **A semaphore, not a port.** The kernel tells the signal thread as it
  tells a driver of its IRQ and the pager of a fault (pager.md, 3): a bit in
  the process's pending set, a V on a semaphore; the thread asks which
  (native call 48). No message to allocate while a process is ending. One
  signal of each kind waits at most, as POSIX's.
- **All 31 signals**, not five: the kernel's call 46 does each one's default
  action for a program that does not handle it.
- **No thread for a mask alone.** A program that blocks signals and
  unblocks them (the OCaml runtime does, around each thread it makes) only
  tells the kernel to keep them; whoever unblocks takes them. The thread
  comes with the first handler, or the first wait.
- **The mask is the main thread's.** Another thread's `pthread_sigmask` is
  remembered for that thread and has no effect: with one signal thread there
  is no choosing which of the program's threads a signal interrupts.
- **EINTR** also in `poll`, `select`, `epoll_wait` and `nanosleep`: they
  wait in steps of 50 ms at most (20 for nanosleep) in a program that has a
  handler, and look whether one has run.
- **The console** knows a program that handles SIGINT by a bit of
  `processInfo` (`MYNOS_PROC_SIGINT`): it stays in the foreground, its read
  answered `interrupted`. The second Ctrl-C within a second is SIGKILL.
  The same in sshd's sessions since nettools 1.14 (mynos-mirw): it killed
  the program right after the SIGINT.
- `sigwait`, `signalfd`, `timer_create` (also `SIGEV_THREAD`) came along.

The kernel's part is about 90 lines, on the three architectures.

## A handler run by who waits (2026-12-23, mynos-84sp)

dash's handler of SIGINT jumps out (`longjmp`) to its prompt. In the signal
thread there is nothing to jump from, and dash ended there; so would any
shell written like it.

- **The main thread, while it waits, runs the handler itself**: it says that
  it waits (`poll`, `select`, `epoll_wait`, `nanosleep`, `pause`,
  `sigsuspend`, a read of the console), the signal thread offers it the
  signal, and the wait ends with EINTR, or with the jump. It is what POSIX
  has in that case, all of it in libmynos.
- **The offer is taken back** after 100 ms, and the signal thread runs the
  handler as before: a read of the console is ended by Ctrl-C only, and
  another signal must not wait for a key.
- **One handler at a time** still: while the main thread runs one, the
  signal thread waits for its end (a second at most: it may have jumped out
  and never wait again).
- **Not there:** the jump out of a program that computes, or waits in
  another call (`waitpid`, a pipe): there the handler is the signal
  thread's. That would take the kernel's frame of phase 2.

## Synchronous signals: the design (2026-12-23, approved by the owner)

It takes the place of phase 2 above, where the kernel built Linux's frame,
three layouts of it. Who waits for it: jsd-v8 (V8's WebAssembly trap
handler, mynos-86ws), and OCaml native code's Stack_overflow.

**The kernel: a fault handed to the program.** Where a process ends today
for a fault of its own (an invalid access, an illegal instruction, a
division by zero), and it asked for them:

- the thread's registers go, as they are, in a record of MyNOS's own on the
  thread's stack, with what happened (the processor's reason, the address);
- the thread goes on at the address the process gave, the record's address
  in its first argument.

Native call 51: *set* the address (0: none, today's end); *stack*, another
stack for the calling thread's records (a stack that overflowed has no room
for one); *resume*, the registers of a record put back, all of them, only
what a program may set in the flags. No signal number, no handler, no
Linux in it.

- The floating point registers are not the kernel's business: the program's
  entry saves them, and puts them back before *resume*.
- A record that cannot be written ends the process, as today; so does a
  fault with no address given. The kernel's message is the same.
- An access refused within a call stays EFAULT.
- The address and the stacks are copied by fork, forgotten by exec.

**libmynos: the signals.** `sigaction` for SIGSEGV, SIGBUS, SIGILL, SIGFPE
and SIGTRAP gives the kernel its entry; the entry makes of the record
Linux's `siginfo_t` and `ucontext_t` (the architecture's `mcontext`), runs
the handler on the stack it asked for (`sigaltstack`, SA_ONSTACK), on the
thread that faulted, and carries what it changed back into the record. A
second fault of the same signal within its handler ends the process (unless
SA_NODEFER). A handler may jump out: nothing of the kernel's is held.

**Checks, on the three architectures:** a handler that gives access to the
page and goes on; one that moves the program counter; one that jumps out;
every register the same after a fault, the floating point ones too; the
stack's overflow, on another stack; two threads at once; a fault in the
handler; no handler: 139 as today.

**Then:** OCaml native's Stack_overflow; V8's trap handler, measured on a
WebAssembly-heavy page with and without.

### As implemented

- The kernel's: `kernel/fault.c`, the same for the three architectures;
  each gives in its `idt.h` where the frame has the stack pointer, how a
  thread enters the program's address and which flags a program may set. The
  i386's exceptions leave a frame now, as its page faults did.
- *resume* refuses a program counter outside the programs' addresses.
  libmynos then takes the address away and faults: the program ends.
- `int3` can be used by a program (SIGTRAP).
- libmynos's: `mynos-lib/src/faults.c`. **With a `sigaltstack` the five
  handlers run there, SA_ONSTACK or not**: the kernel has one place for a
  thread's records, and does not know which signal a fault will be.
- The signal, and `sa_mask`, are blocked in the thread while its handler
  runs, as Linux has it: that is what ends a program whose handler faults.
  `siglongjmp` puts the mask back, through libmynos (musl's made Linux's
  call, which MyNOS ignores: no mask ever came back before).
- The floating point registers: XSAVE's area on x86 (AVX's too) where the
  system has it, FXSAVE's elsewhere; on AArch64 the 32 Q registers in Linux's
  `fpsimd_context`. On the i386 `uc_mcontext.fpregs` is NULL: they are kept,
  not told.
- `kill` and `raise` of the five work as before: they are not faults.
- Still the program's end: a page its pager could not read (Linux's SIGBUS
  for a file's error).

### Who used it first (2026-12-23, x86-64)

- **OCaml native** (5.5.2): `Stack_overflow` caught, three times in a row in
  the main program, in a fiber, in a domain; a wild access still ends the
  program.
- **V8 13.6's trap handler**, unchanged, in its shell `d8` linked with this
  libmynos: accesses out of bounds are WebAssembly traps. Five rounds with it
  and five without, in turns, in one boot (QEMU with KVM, the best of 9 runs
  each): a sieve of 10 million bytes 19-20 ms against 24-25, a product of two
  400 x 400 matrices 53 against 69-71. A trap costs more, 4.5-5 us against
  2.5-3 (the kernel is in it), and is rare. These are loops made of memory
  accesses: what a page gains is to be measured in jsd-v8 (mynos-86ws).

## A signal to a given thread: the design (2026-12-27, mynos-m3mx.9, approved by the owner the same day)

**Why.** A signal from outside, or from another thread (`pthread_kill`,
`tgkill`), runs today on libmynos's signal thread, or in the main thread
while it waits ("A handler run by who waits"). No signal interrupts a
chosen thread where it is. Wine needs exactly that: `SuspendThread` and
`GetThreadContext`/`SetThreadContext` of another thread (SIGUSR1: the
target's handler reads and may change its registers, and waits there until
it is resumed), `TerminateThread` (SIGQUIT), .NET's garbage collector; and
dash's jump out of a program that computes ("Not there", above).

**The kernel: the fault record, for a signal.** The signal to a thread
comes from inside the program (`pthread_kill`) and from outside it:
wineserver, another process, sends SIGUSR1 to a thread of the Wine
program's with `tkill(pid, tid, SIGUSR1)` (server/ptrace.c,
`send_thread_signal`). So it is the kernel's `tgkill`, with `kill`'s rule
of who may signal whom, for a process that said it takes signals by
thread (libmynos says it, native call 51's *set* with a flag): for one that
did not, `tgkill` stays what it is today, the process's signal.

- the signal goes in that thread's set of signals to hand (one of each
  kind waits at most, as POSIX's);
- when the thread next goes back to its program, from wherever it is in
  the kernel (an interrupt, the timer, the end of a call), the kernel makes
  the record exactly as for a fault, with what = *signal* and its number,
  on the thread's stack or its stack for records, and the thread goes on at
  the process's address (`fault_hand`, unchanged). The registers are the
  thread's at that moment: a thread that computed is stopped where it was;
  one in a call, just after it, its result in the record;
- a thread that runs on another processor is sent an IPI (the vector there
  is: a thread to run, a TLB to flush), so that it goes into the kernel and
  out at once; one that waits for its turn gets it when it runs;
- a thread waiting in the kernel (a message, a semaphore) is **not** woken:
  nothing in the kernel is cut short, so no message is lost and no service
  sees a request abandoned. It gets the signal when its call returns. The
  waits that must end, libmynos's own, it ends itself (below);
- no address given (a process that never asked), or a record that cannot
  be written: the signal goes to the process, as `kill` does today;
- a fork's child does not inherit the set; `execve` empties it.

Some tens of lines in `fault.c` and the way out of the kernel of each
architecture (where the frame is the program's: the same test as `swapgs`
on x86-64), and the IPI. It is mechanism: which signal, which handler and
which mask stay libmynos's.

**libmynos: the thread's own signals.**

- Each thread gets what Linux gives it: its own set of signals held, and
  its mask counted as its own for those sent to it (`own_mask`, `during[]`
  stay for those sent to the process). `pthread_kill` and `tgkill` to
  another thread, of a signal with a handler: (1) if that thread waits in
  one of libmynos's waits (poll, select, epoll, nanosleep, pause,
  sigsuspend, the futex's, the console's read), it is offered there, as the
  main thread's are today, but for every thread: the wait ends with EINTR,
  or starts again with SA_RESTART; (2) otherwise the kernel's *interrupt*.
- `faults.c`'s entry, for a record whose what is *signal*: the handler runs
  on that thread, on its `sigaltstack` with SA_ONSTACK, with `siginfo_t`
  and the `ucontext_t` made of the record; what it changes in the context
  goes back with *resume* (Wine's `SetThreadContext`). The signal and
  `sa_mask` are blocked in that thread meanwhile; a handler may `longjmp`
  out (dash).
- A signal the thread blocks is held in its set, and run when it unblocks.
- Signals to the process (`kill`) stay as they are: the signal thread, or
  the main thread while it waits.

**Added after the approval: a handler never in the middle of libmynos**
(Cesare's, on the bead, 2026-12-27). On Linux read, write and poll are in
the kernel, and a handler that interrupts a thread never finds them half
done. Here they are in libmynos, under its mutexes (`rw_lock[fd]`,
`mtab_lock`, `dups_lock`, `blocks_lock` in fileio.c; event.c's, socket.c's,
pty.c's, signals.c's own), and one of its calls is several of the
kernel's: a thread "given it at the call's return" is, as a rule, still in
libmynos with a lock held. A handler that used the same descriptor, or
needed a lock its thread holds, would wait for itself for good (Wine's
SIGUSR1 handler writes to and reads from wineserver's pipes); one that
jumped out (dash) would leave the lock closed and the call half done. So:

- a count for each thread, "inside libmynos", raised where such a lock is
  taken (or at the entry of the calls that take them), lowered on the way
  out;
- the entry for a record whose what is *signal* looks at it: above 0, the
  signal goes in the thread's held set and the thread resumes at once;
  when the count goes back to 0, the thread runs the handler itself, as for
  a signal unblocked. Nothing more in the kernel;
- the context the handler sees is then the way out of the call: for Wine,
  a thread "in a call", as on Linux. A call that waits with a lock held (a
  read of a pipe) gives the signal at its end anyway;
- musl's own locks (malloc, stdio) are as on Linux: a handler must not use
  them.

**Not in this:** waking a thread that waits in a call to a service (a read
of a pipe, `waitpid`): to cut that short without losing what the service
already did takes a "cancel" in the services' protocols. Wine's threads
wait for wineserver's replies in such reads, and wineserver sends SIGUSR1
to a thread whatever it is doing (`stop_thread`, server/thread.c: only
"already suspended" stops it); the thread's handler sees it is inside a
call and only waits there until it is resumed. Here it gets it when that
read returns, which for a thread in a long wait may be late: what
`GetThreadContext` of such a thread does then (wineserver waits for the
context the handler sends) is the first thing to try once the rest runs,
before a cancel is designed.

**Checks (x86-64 first, then the three):** a thread that computes,
interrupted many times from another, its registers the same after each; a
handler that changes a register, seen by the thread; one that waits in the
handler until told (SuspendThread's way), the thread stopped meanwhile;
`longjmp` out of a computing thread; a signal blocked in the thread, run at
its unblock; a thread in poll and one in nanosleep, ended with EINTR; a
thread in a call, given it at the call's return; the target on another
processor, thousands of times, 4 processors; a thread that reads and
writes one descriptor in a loop, interrupted thousands of times by a
handler that writes to the same descriptor; a `longjmp` out of a handler
that came during a read, then another read of the same descriptor (both
Cesare's); `handler_masks` and the rest of tests/posix unchanged; a
program that never asks: today's behaviour.

### As implemented (2026-12-27, branch signals-thread, x86-64)

- **The kernel** (`fault.c`): `tgkill` of a process that said so
  (`MYNOS_FAULTS_SET` with `MYNOS_FAULTS_THREADS`, which libmynos gives as
  soon as a signal other than the five faults has a handler) puts the
  signal in the thread's set (`sigDivert` in its record) and, if the thread
  runs on another processor, sends that processor an IPI. On the way back
  to the program (`trap_return`, entry.asm) `fault_divert` hands the first
  of the set as a record whose what is `MYNOS_FAULT_SIGNAL`, its number,
  and the sender's pid in `error`. A record that cannot be written: the
  process's signal, as `kill`. `MYNOS_FAULTS_KILL` (native 51, 3) does the
  same for the caller's own thread whose thread pointer is given:
  `pthread_kill` has musl's `pthread_t`, not a tid; a thread that has
  ended is `MYNOS_ERR_BROKEN`, and pthread_kill says ESRCH, as Linux's
  tgkill: sent to the process it ran on another thread (libmynos's signal
  thread), a flood's last signal as its target ended (mynos-m3mx.27). Not copied by fork,
  emptied by exec. The i386 and AArch64 keep the process's signal for now
  (no `ARCH_FAULT_DIVERT`).
- **libmynos**: faults.c's entry gives such a record to signals.c, which
  runs the handler there (`act_in`, with the record's registers as the
  context; what the handler changes, the thread has) or holds it for the
  thread. Held while the thread blocks it, or is inside libmynos; run at
  the unblock or at the way out. The thread's mask is its own for these:
  the main thread's is `blocked`, another's `own_mask`, and `during[]`
  (the count for signals sent to the process) is not touched, so a handler
  may jump out.
- **"Inside libmynos" took more than the locks** (inside.h). The tests
  showed two more places a handler must not come in, both where Linux has
  a system call:
  - *a request to a service, from the connection to its end*: connect,
    send, receive, free. The kernel keeps a thread's state for them (its
    semaphore, its last channel), which a handler's own request in between
    takes: the worker's write ended with EIO. Each such sequence in
    libmynos is counted (fileio.c's `call`, and those of registry, users,
    passwd, power, socket, sound), from the connection to the channel's
    end;
  - *the allocator*: libmynos's calls allocate (a request's buffers), and a
    handler's write, coming while its thread was in musl's malloc, waited
    for that lock for good. libmynos's malloc, free and realloc
    (safe_alloc.c) are counted.
  The mutexes are counted by inside.h's lock and unlock in every file of
  libmynos that has them.
- **Checks**, tests/posix, `thread_signals`, on /tmp and on FAT: a
  computing thread interrupted about 120 times from another processor, its
  result right, each run on it; a register changed by the handler; a thread
  stopped in its handler and going on after; `siglongjmp` out of a
  computing thread; a signal blocked in the thread, run at its unblock; a
  thread in a read, not cut short, given it after; Cesare's two (one
  descriptor written and read 20,000 times while the handler writes to it
  about 250 times, every byte there; `siglongjmp` out of one that came
  during a read, then a read again); and from another process, `tgkill`
  as wineserver's, on the right thread with the sender's pid. Twelve runs
  in a row (six boots, two disks each) all passed.
- **Static programs only, for now.** In `libc.mynos.2.so` libmynos's
  thread-local data is not there (`__tls_get_addr` gives NULL: the
  sigaltstack fault, mynos-m3mx.2), and the count and the held signals are
  thread-local: there `MYNOS_FAULTS_THREADS` is never asked, and a dynamic
  program's signals stay the process's, as before. Nothing is counted
  either until a program takes signals by thread (its first handler of a
  signal other than the five faults): a dynamic program's loader allocates
  before its thread pointer is set, and the first suite run caught that
  (tests/dyn). Wine is dynamic: it needs mynos-m3mx.2 first.
- **A program's own requests** (a port that talks to services with
  `mynos_send` and `mynos_recv` itself, not through libmynos) are not
  counted: such a program that also takes signals sent to its threads
  must block them around those, or use libmynos's calls.

### Waits (2026-12-27, the second round)

The first round's checks sent signals to threads that computed or read.
Reading the code again, the owner having found the checks thin, showed two
kinds of wait where the signal stayed held, both confirmed by new checks
that failed on the first round's code:

- **The program's own waits on a futex** (`pthread_cond_wait`, `sem_wait`,
  a mutex waited for, `pthread_join`): the kernel hands the signal on the
  way back to the program, and a thread asleep in `futexWait` does not go
  back. Linux runs the handler during the wait. Now `fault_signal_thread`
  takes such a thread out of the futex's waiters and wakes it, its call
  returning `-EINTR` (lthreads.c, `futexInterrupt`; a timed wait whose
  timer already went off is left to it, as `futexWake` leaves it); one sent
  while the thread was on its way into `futexWait` makes that return
  `-EINTR` at once. musl waits again after the handler: to the program the
  wait goes on, as on Linux.
- **libmynos's own waits** on a condition, with one of its mutexes held,
  so counted as inside: `sigtimedwait` (so `sigwait`), `pause`,
  `sigsuspend`, an eventfd's or a source's read, `poll`'s wait for events.
  The signal was held for the whole wait, and `sigwait` never took one
  sent to its own thread (it looked at the process's only). Now:
  - libmynos's condition variables are its own (cond.c, put in place of
    musl's by inside.h): a sequence number and a futex. The same but for
    one thing: the kernel's `-EINTR` ends their wait (musl's waits on
    through it), returning as a spurious wake-up does;
  - each of those waits, woken, looks whether a signal sent to its thread
    and not blocked there is held (`__mynos_thread_due`), and ends its call
    with EINTR, as Linux's calls end; the handler runs at the unlock, out
    of the call. Never inside one half done: a handler that jumps out
    (`siglongjmp`, Wine's `pthread_exit` from its SIGQUIT) leaves nothing of
    libmynos's behind (`sigtimedwait`'s count of what it waits for, poll's
    waiting);
  - `sigtimedwait` takes signals sent to its thread first, with
    `SI_TKILL`; while it waits for some, those are held for it as blocked.
- **Still given after, not during** (as in the first round): a thread
  waiting for a service's answer (a read of a pipe, a socket, a file): its
  request is counted from connection to end, and the kernel's wait for the
  answer is not a futex. A read that never ends never gets it: that is
  Wine's case (a thread in a server call, suspended), to look at with
  Wine. `nanosleep` sleeps in steps of 20 ms at most, `poll` of 50 at most,
  in the kernel's sleep, which a signal does not cut: the handler waits for
  the step's end. An eventfd's read ends with EINTR even with `SA_RESTART`.
- **Checks**: tests/posix's `thread_signals`, a thread in `usleep`, `poll`,
  an eventfd's read, `pause` (EINTR, the handler at once), in `sigwait` (it
  takes it, no handler), in `pthread_cond_wait`, waiting for a mutex, in
  `sem_wait`, in `pthread_join` (the handler during it, then the wait as
  before); a handler that forks; a signal during another's handler, on the
  same thread; `SA_ONSTACK` on the thread's `sigaltstack`. On the first
  round's code the seven waits failed; the fork, the nesting and the
  alternate stack already passed.
- **Between the look and the sleep** (the same day, found in next's review):
  a signal handed over after a libmynos wait had looked, before its futex,
  was held while the thread slept. Holding one now moves the sequence number
  that thread is about to sleep on (`__mynos_waits_on`), and says so to a
  wait that has not published it yet (`__mynos_held_new`): the wait returns
  as from a spurious wake-up, and its caller looks again. tests/smp/thsig
  sends one signal at a time to a thread in `sigwait` and in an eventfd's
  read, 5 s each: none may be lost.
- **Under load**: tests/smp/thsig, the SMP section, on four processors: 8
  workers doing at random what programs do (computing twice and comparing,
  allocating and checking blocks, sleeping, condition waits, contended
  mutexes, eventfds, semaphores, a blocked SIGUSR1, `sigtimedwait`, a
  computation a handler may jump out of), a spawner of short threads (so
  that signals go to threads ending, or gone), three senders in bursts and
  a child process sending too, the handlers allocating, writing an eventfd
  and jumping. Checked: no thread stuck 2 s nor left, every worker's handler
  run, no computation, block or errno wrong, every handler's write there,
  `si_code`, the child's sends. 15 s in the suite.
- **Runs** (aleforce2, KVM, four processors each): three thsig of 300 s at
  once, ten posix runs meanwhile (load 3 to 12): all passed; each thsig
  sent about 31.7 million signals, 8 million handlers ran, 26,000 jumps,
  114,000 short threads, no thread stalled more than 23 ms. Then 20 posix
  runs, four at once. One poll check failed once in 30: the check's own
  race (the handler counted itself before writing its time, and the main
  thread, woken by the same timer tick, read between), found with that
  check alone 300 times a boot (18 in 600, and 0 in 600 once the handler
  writes its time first). Once in those 20 runs agent2's "and goes on after
  SIGCONT" failed: its child exits (code 10, in the log) before its second
  thread has run after SIGCONT, the test's own race, not these signals'.

### One record at a time (2026-12-27, the third round)

A flood of signals to one thread killed its program (x86-64 lane a's
thsig once, after next's merge; a scratch program with one spinning
thread and three threads sending it signals flat out, every time within a
second): libmynos's record entry found no stack. Measured, not guessed
(the two first guesses, the held signals' loop without its guard and the
moment between a handler's end and the resume, were wrong and fixed
nothing): each handler ran interrupted 384 bytes lower than the last, a
record and the red zone, without the thread running one instruction of
the record before. The kernel hands a record and returns into libmynos's
entry with the stack pointer at the record; each send kicks the target's
processor, an interrupt waits, the processor takes it before the entry's
first instruction, and on its way back the kernel, which does not know
the thread's mask, handed the next record on top. Linux's kernel knows
the mask, and blocks the signal as it builds the frame.

- **The kernel: one record at a time** (fault.c, `fault_handling`). The
  last signal record handed is being handled while the thread's stack
  pointer is at it or below it on its stack (within the alternate stack if
  it is there, else within 1 MB); meanwhile further signals wait in
  `sigDivert`. It ends by itself: the resume, or a jump out, takes the
  stack pointer back above it; no flag a jump could leave set. futexWait's
  `-EINTR` and `futexInterrupt` keep to it (the waiter's stack pointer is
  kept as its wait begins).
- **`MYNOS_FAULTS_ACCEPT`** (native 51, 4): libmynos's `act_in` says so
  as a handler starts, its mask set, so that another signal may still come
  during a long handler, as POSIX has it; blocked ones are only noted,
  under the kernel's protection.
- **libmynos, bounded nesting**: from a handler's end to its record's
  resume the thread counts as inside libmynos, so what comes then is held
  and run after, one after the other on that record, before the
  interrupted code's floating point comes back (`__mynos_thread_record_done`);
  the count is raised once the handler is done, so one that jumps out
  leaves nothing. The two loops that run held signals
  (`__mynos_thread_signals_run`, `release`) are not entered again from
  their handlers' calls: a guard that is the loop's frame address (alive
  above the caller on the same stack, gone at or below it, forgotten by
  `siglongjmp`'s landing below it), so Cesare's 218c824f (no flag that a
  jump leaves set) holds. `release` is the process's path: a dynamic
  program flooded so died in `act_in` (mynos-ao2r).
- **Checks**: tests/posix's flood to one thread (in a forked child: some
  handled, the deepest stack under 64 KB; the scratch program's deepest
  went from 130 KB and a crash to 3,664 bytes, one record), and tests/dyn's
  process flood (`thsig 8 kill`, built dynamically).
- **Not fixed: how many such a flood gets.** Three threads sending flat
  out let the target run few handlers (100 to 200 in 2 s in the scratch
  program, 4 in 3 s in posix's machine; about 65 a second before, until the
  crash). Kicking its processor once till it is back in the program, not at
  each send, made it none at all, not understood, reverted: mynos-m3mx.11.
  thsig's senders, in bursts, get 360,000 handled in 15 s.

### A flood, measured (2026-12-30, mynos-m3mx.11)

`tests/smp/sigflood` floods one computing thread and prints, for each
processor, its ways into the kernel, its waits for the big lock and its
IPIs.
- **Even one sender got 0 to 24 handlers in 2 s.** Each send kicked the
  target's processor, about 137,000 IPIs in 2 s, each waiting for the big
  lock. The thread went in and out of the kernel and ran almost none of its
  own code: a livelock, not the lock taken from it.
- **The kernel: a signal already pending is not sent again** (fault.c).
  One of each kind waits, the first sender's, as Linux's `legacy_queue`
  has it; the first send already kicked or woke the thread, and the futex's
  and the receive's own looks find it pending. But not while the thread
  holds a record: it may have jumped out of that handler (siglongjmp) and
  compute without a call, and on x86-64 only processor 0 has a timer, so
  nothing else brings it back into the kernel. That one is kicked again, as
  before. A first version without that kick made sends 12 times cheaper and
  got one sender 150 to 320 handlers in 2 s, and could leave such a thread
  without its signal. As kept, a flood mostly finds the thread holding a
  record (each one libmynos holds, blocked in the handler): one sender 14 to
  33 handlers in 2 s (the host at load 21; 2 to 24 before, at load 3).
- **libmynos: another thread's handlers ended this thread's waits.**
  `act_in` counted every handler in `__mynos_signals_run`, which poll,
  select, epoll, nanosleep, pause and the console's read compare to end
  with EINTR. A signal sent to one thread, run there, cut every other
  thread's wait short (Wine: each `SuspendThread`). Now a handler of one
  sent to a thread counts in that thread's own count, and a wait looks at
  the process's plus its own (fdhooks.h, `__mynos_runs`). tests/posix: a
  thread's usleep, poll and nanosleep while another is sent signals every
  2 ms (the old libmynos cut a 400 ms usleep after 3 ms).
- **Left as it is: three senders flat out still get few.** The kernel's
  pending bit goes when it hands the record; libmynos holds the signal (the
  thread is in that signal's handler, which blocks it), so the next send is
  new to the kernel and kicks again. Linux's kernel knows the mask. Telling
  the kernel what libmynos holds would take a set kept right on every path
  (a handler's start, sigwait, SIG_IGN, exec), and one left set would lose
  that thread's signal for good: not worth it for a flood no program sends
  (the owner, the same day).

### The i386 and AArch64 (2026-12-30, mynos-m3mx.12)

The three architectures now hand a signal sent to a thread the same way:
- **AArch64** has one way back to the program, `trap_return` (entry.S). It
  calls `fault_divert` when the frame goes back to EL0, and a thread
  running on another processor is kicked with an SGI (smp.c,
  `arch_smp_kick_thread`), as x86-64's IPI.
- **The i386** has many ways back, each its own `iret` (the two system call
  gates, the page fault, the exceptions, the timer and every interrupt).
  They all go through `i386_return_user` (entry.c): to ring 3, it makes a
  frame of every register (pushal) and calls `fault_divert`, as x86-64's
  trap_return. It runs on one processor, so a thread sent a signal is never
  running elsewhere and nothing is kicked.
- **The program's stack pointer at a wait** (futexWait, a receive a signal
  may end: `fault_handling`'s look) comes from `arch_user_sp()`: the
  frame of the call on x86-64 and AArch64; on the i386, which has no frame
  of every register at a call, its system call gates note it in the thread
  (`userSp`, from the processor's iret frame).
- **A thread by its thread pointer** (`MYNOS_FAULTS_KILL`, pthread_kill):
  `ARCH_THREAD_POINTER`, `fs_base` on the 64-bit ones, the TLS segment's
  base on the i386; libmynos reads its own from `%gs:0` there.
- **libmynos**: a held signal's handler runs on the thread's alternate stack
  on the three (`__mynos_on_stack`, in each one's assembly), with the
  frame's address and the return address in its context, as x86-64's.

Checks: tests/posix's thread signals, tests/dyn's thdyn and tests/smp's
thsig (several processors: not the i386) now run on all of them, each with
its own registers (r12, x19, esi) and Linux's tgkill (234, 131, 270).
- **A mark left set lost a waiting thread's signals for good.** thsig hung
  on AArch64 in about one run of five: its thread in sigwait stopped
  getting signals (8 lost in a row, then the two that end it), and the
  test waited in pthread_join forever. `sigRecordAt` (fault_handling's
  "handling a record") stayed set after a record taken without a handler
  (sigwait's: libmynos holds it and resumes the record, no
  MYNOS_FAULTS_ACCEPT); the thread then slept in its futex a little deeper on
  its stack than that record, seemed still in it, and futexInterrupt left it
  asleep; each later send found the signal pending and did the same.
  AArch64 has no red zone, so its records lie right under the stack pointer;
  x86-64's 128 bytes made it rarer, not impossible. Now
  MYNOS_FAULTS_RESUME of the last record handed clears the mark.
- **Runs:** x86-64 (aleforce2, KVM): posix, dyn and thsig, twice; i386:
  posix (its thread signals, 99 to 101 sent, all run there) and dyn (thdyn),
  four times; AArch64 (the Pi 4, KVM, four processors): posix and dyn
  twice, thsig 25 times in a row without a hang (one hang in 4 to 9 runs
  before the mark's fix). Stress: three thsig of 300 s at once on x86-64 beside six posix boots (all passed; posix's known SIGCONT race and once a poll's 1 s bound, under that load), one of 300 s on AArch64 (28.7 million sent, 14.6 million handled, no stall), then posix there.

## A thread waiting for a service (2026-12-28, mynos-m3mx.13)

**Why.** mynos-m3mx.9 left a thread that waits for a service's answer (a
read of a pipe) without its signal until the answer came. Wine's threads
wait so for anything (`WaitForSingleObject`, `Sleep`: a read of their wait
pipe, `wait_select_reply`), with its signals unblocked. Tried with Wine
(a Windows program, `SuspendThread`, `GetThreadContext`, `ResumeThread`): of
a computing thread, 2 ms each; of a thread in `WaitForSingleObject`,
`GetThreadContext` never returned (wineserver waits for the context the
thread's SIGUSR1 handler gives it). Waking the thread is not enough: its
request stays at tmpfs, first in the pipe's line, and the handler then reads
that same pipe (Wine's `wait_suspend`): what wineserver writes for the
handler would go to the abandoned read.

**The kernel: a receive a signal may end** (ipc.c, `MYNOS_IPC_INTR`). A
signal sent to a thread (`tgkill`, `fault_signal_thread`) that waits in
such a receive ends the wait, unless its message is there; the receive then
frees its channel itself, in the same step under the big lock, and returns
`MYNOS_ERR_INTR`. The service's answer, sent after, fails
(`MYNOS_ERR_BROKEN`), so the service keeps what it would have given; a
free by the program would come too late, since `freeChannel` releases a
sender that waits as if its message had been taken. As for futexWait, a
signal sent on the thread's way to the receive (not handed yet) ends it at
once, and so does one that libmynos held for the thread meanwhile
(`MYNOS_FAULTS_HELD`, native 51's 5: a record handed between the request and
the receive, the thread then inside libmynos). One record at a time holds
(`fault_handling`: a thread handling one is not cut short).

**libmynos.** A pipe's read asks for it (fileio.c, `pipe_read`), when
nothing else of libmynos is held (its own count only: inside.h's
`__mynos_intr_next`). Cut short, the read ends; the handler runs once the
request's buffers are freed, so one that jumps out leaves nothing; then the
read starts again with `SA_RESTART` (a handler that clears it: act_in keeps
`__mynos_restart`), or if no handler ran (the signal blocked, as Wine's
during its server calls), else it ends with EINTR. Nothing is taken from the
pipe: what the abandoned read would have had is the next read's.

**tmpfs.** An answer that fails gives the bytes back (`give_back`, already
so for a program that ended). A read whose channel is gone at its end
(`channel_peer`) is dropped when another comes to the pipe, so that a thread
interrupted again and again at a pipe nobody writes does not leave one each
time.

**A held one's handler, where it runs** (mynos-m3mx.21, found with the
above). A signal held for a thread (it was inside libmynos, or blocked it)
ran its handler on the thread's own stack, with a context whose stack
pointer was the frame of libmynos's `here`, above the handler's own frames.
Wine's SIGUSR1 handler, for a thread in a call (`is_inside_syscall`), keeps
its CONTEXT just below that stack pointer, as on Linux, where it runs on
its alternate stack and nothing of the thread's is there: here it wrote over
libmynos's live frames, and a return went to the CONTEXT's segment words
(0x230023001b, the fault seen in every Wine run since m3mx.19; the waiting
thread's call then failed, `WaitForSingleObject` WAIT_FAILED, error 998).
Now such a handler runs on the thread's alternate stack if it has one, as a
record's does (faults.c: SA_ONSTACK or not), and its context's stack pointer
is the thread's at the switch (`__mynos_on_stack`), with cs and ss.

**Not in this (sockets and `waitpid`: below, 2026-12-30):** writes to a full pipe, sockets, `waitpid` and the other
services' waits still give the signal at their end; a signal sent to the
process (`kill`, the signal thread runs it) does not cut a read short, as
mynos-m3mx.9 left it. Each is the same kernel flag and a service that keeps
what an abandoned request would have done.

## waitpid and sockets (2026-12-30, mynos-7wqy.58)

A handler without SA_RESTART ends them with EINTR, as on Linux; with it they
go on. Before, Perl's `alarm` around `system`, and any limit of time put on a
child or an answer that way, waited the whole time. All in libmynos, for the
main thread of a program that has a handler (nobody else pays for it):

- **waitpid** (signals.c; wait, wait4 and system are made of it): the
  kernel's wait ends with a child's end only, and to end it for a signal
  would be a kernel change. Not needed: the kernel posts SIGCHLD at each
  child's end or stop, so the signal thread takes that signal always, handled
  or not, and counts it. waitpid asks the kernel without waiting (WNOHANG),
  and waits where `pause` does, for the count to move or for a handler to
  have run. A child that ended meanwhile comes before EINTR. With SIGCHLD
  ignored, or in another thread, it is the kernel's wait as before.
- **A socket's receive and accept** (socket.c, `wait_cut`): the wait is
  poll's, which a handler ends already, and the request to netd is made when
  it finds what it wants: a request cut short would be netd's to undo. One
  request more for each receive, in such a program only.

Of two handlers that run during one wait, one without SA_RESTART is enough:
they are counted (`__mynos_handlers_cut`), not the last one's flag looked at.
SIGCHLD told to the kernel as ours cuts nothing where it has no handler: the
kernel only wakes the signal thread, which counts it and stops there.

Two processes that accept on one listening socket may both find it ready:
who loses waits at netd, uncut, as before.

Not in this: connect, a send that waits for room, another thread's waits.
