# Decision: several processors (SMP)

- **Issues:** mynos-btq.5, in the version 2 line (mynos-btq)
- **Date:** 2026-11-25
- **Status:** accepted by the owner (2026-11-25); built on branch `smp`
  (four processors by default on x86-64).

## Why

OCaml 5 is multicore: its domains would run in parallel without a change
to the runtime, and so would MyNOS's processes: `httpd`'s eight domains,
`llmd`, the agent in its domain, the windows of the graphical session,
any program's `Domain.spawn`. musl and its threads are ready. The kernel
is not: it is written for one processor, whose critical section is
"interrupts off", with the current thread and process global.

## Choices (the owner's, 2026-11-25)

- **x86-64 only.** The i386 stays on one processor: doing it twice would
  write the same parts twice, and the 64-bit kernel has the pieces SMP
  needs (no hardware task switch, the TLS in FS's base).
- **A big kernel lock, first.** One spinlock taken at every entry into
  the kernel (system calls, interrupts, exceptions) and left at the exit:
  the kernel stays "one at a time" as it is today, so concurrency bugs
  stay few, but programs run in parallel. Finer locks would be a second
  stage, decided by measurements.
- **The other processors**: found in the ACPI MADT, started with
  INIT-SIPI-SIPI from a trampoline below 1 MB; each has its LAPIC, whose
  timer gives it its time slices. They are started before the first
  process (until 2026-11-25 after, in processor 0's idle thread: the
  first programs saw one processor); programs learn how many there are
  from `sched_getaffinity` (`nproc`, `sysconf`, OCaml's
  `Domain.recommended_domain_count`). AArch64 has the same design since
  2026-11-26 (doc/decisions/aarch64.md, choice 7).
- **Devices' interrupts stay on the 8259, delivered to processor 0
  only.** The IOAPIC would spread them, which no device needs today.
  Processors talk with inter-processor interrupts (IPIs): to wake a
  thread, and for TLB shootdowns.
- **Per processor**: the current thread and process, a TSS, a kernel
  stack, an idle thread, the FPU's owner, FS's base. One GDT, with one
  TSS slot per processor.
- **One ready queue** under the big lock; a thread made ready while a
  processor idles wakes it with an IPI.
- **TLB shootdown**: when a process's page tables change while it runs
  on other processors too (`munmap`, copy-on-write, `fork`, the pager),
  they are told with an IPI.
- **Four processors by default** on x86-64 (`run-demo.sh`, the release);
  the i386 stays at one.

## Trade-offs and risks

- **Concurrency bugs are intermittent**, as the direction flag's was
  (once in four runs). The big lock keeps the kernel serial; the risk is
  in what crosses it: the scheduler's choice, wake-ups, page tables seen
  by two processors.
- **The big lock limits** what runs in parallel: two programs that call
  the kernel often (IPC-heavy services) still take turns. The measured
  gain may be small for IPC-bound work; computation in domains gains
  most.
- **TLB shootdowns** cost an IPI round trip on every change to a
  multi-threaded process's mappings; missing one corrupts memory
  silently (a stale translation), the hardest bug of all to find.
- **Interrupts on processor 0 only**: drivers' latency depends on that
  processor; a busy processor 0 delays them.
- **Tests**: the suite runs at one and at four processors on x86-64,
  under TCG multi-threaded and KVM; a stress test (many threads, IPC
  across processors, `fork` and `munmap` together) is added.

## What was built (2026-11-25)

- `arch/x86_64/smp.c`: the MADT read, the trampoline (`ap.asm`) copied to
  0x7000, INIT and two STARTUPs; each processor's `ap_main` (GS, its TSS,
  the IDT, syscall's MSRs, the FPU, its local APIC with the 8259's lines
  masked, its idle thread, its LAPIC timer at 10 ms, calibrated against
  the PIT).
- The big lock: `kernel_enter` at every entry (entry.asm, the IRQ
  wrappers, the PIT's), `kernel_exit` in `trap_return`; a depth per
  processor, saved per thread at a switch (`kdepth`: a new thread's is 1,
  which its first `trap_return` ends). A processor waiting for the lock
  flushes its TLB when asked.
- The scheduler skips threads running on another processor and the idle
  threads; a thread made ready wakes an idle processor (IPI 0xF0).
- TLB shootdown in `arch_flush_page` (the kernel's half: every
  processor; a process's: those running its address space), and after
  `fork` marks the parent's pages copy-on-write.
- `tests/smp` (C): counters (atomic, under a semaphore), faults on the
  same fresh pages from four threads, `mmap`/`munmap` from three, `fork`
  while a thread writes. In the suite (lane a), on both architectures.
- `run-qemu.sh`: `SMP=N`, default 4 on x86-64; the i386 stays at 1.

Bugs found on the way (JOURNAL, 2026-11-25): a fault resolved by another
processor taken as invalid; fresh pages zeroed after being mapped; a
thread of a process killed meanwhile going on into its call; `reapZombies`
recognising a busy processor by a slot that may be reused; a test that
assumed one processor (`abi`); the user-space malloc lock's `bts` without
`lock`.

## Measurements (2026-11-25, KVM, host CPU)

`tests/cpu/par.ml`: N domains, each the same work.

Computation (primes below 2,000,000 by trial division), seconds:

| domains | 1 CPU | 2 CPUs | 4 CPUs |
|--------:|------:|-------:|-------:|
| 1       | 2.19  | 2.16   | 2.16   |
| 2       | 4.37  | 2.17   | 2.17   |
| 4       | 8.64  | 4.58   | 2.40   |
| 8       | 17.35 | 8.88   | 4.93   |

The speed-up is the number of processors (3.6x with four domains on
four): computation does not touch the kernel, the big lock does not
matter.

Allocation (lists built and dropped: minor collections, which stop every
domain together), seconds:

| domains | 1 CPU | 4 CPUs |
|--------:|------:|-------:|
| 1       | 6.91  | 0.51   |
| 2       | 18.29 | 0.55   |
| 4       | 58.89 | 3.87   |

Not a parallel speed-up but a uniprocessor problem shown up: with one
domain the four processors are 13 times faster. The runtime's
stop-the-world barrier waits, spinning, for domains that are not running
(the main one, blocked in `join`): on one processor each wait lasts until
the next preemption. The same with more domains than processors (four
domains and the main one on four). mynos-c6a.

What it was (measured with the timer sampling the user program counter):
at each minor collection the allocating domain leads a stop-the-world
section, wakes the main domain's backup thread through a futex, finishes
its own part first, goes back to allocating, and at the next collection
finds the section not yet closed: it retries in a loop
(`caml_empty_minor_heaps_once`), without a system call, while the backup
thread, woken and ready, waits for the end of the time slice. Linux lets
a woken thread preempt its waker; MyNOS now runs a thread woken by
`FUTEX_WAKE` at once, before the waker, unless another processor idles
(`sched_handoff`). Seconds, KVM, after:

| domains | 1 CPU before | 1 CPU after | 4 CPUs after |
|--------:|-------------:|------------:|-------------:|
| 1       | 6.93         | 1.05        | 0.48         |
| 2       | 18.20        | 13.79       | 0.53         |
| 4       | 59.36        | 42.55       | 3.45         |

With more domains than processors the leader also waits for domains
that are ready but not woken by it (running OCaml, they answer the
interrupt at their next poll): that wait lasts the time slice. With a
4 ms slice instead of 10 ms, on one processor: 0.68, 6.44 and 19.06 s,
and the computation of the first table unchanged (3.50 s for one
domain, 7.01 for two). Not adopted: the time slice is every program's,
the owner's decision (asked on 2026-11-25).

2026-11-29 (mynos-ofy3): the handoff made a thread switch three times
slower (bench's Mutex and Condition ping-pong: 3.33 µs against 1.0.1's
1.01; the woken waiter finds the mutex still held and sleeps again). It
is now deferred (`sched_wake_soon`): the woken thread runs next when its
waker blocks, or at processor 0's next tick (1 ms) if the waker goes on
running. `par.byte N 3000000 alloc` (1,000,000 for four), one
processor, i386: 0.13, 2.02, 1.95 s with the immediate handoff, 0.09,
0.17, 0.17 s deferred, and the thread switch 0.97 µs; more domains than
processors no longer wait for the time slice. Four processors unchanged.

2026-11-29 (mynos-ccl7): a message's receiver, woken by a send, runs on
its sender's processor when the sender blocks (most often at once, for
the answer), instead of on an idle processor woken by an IPI; on an idle
one at the next tick if the sender goes on. x86-64, KVM, four
processors: IPC round trip 7.32 to 3.07 µs (one processor: 3.02).
Futexes keep the IPI: deferred, two OCaml domains on four processors
took 0.12 s instead of 0.08.

2026-11-29 (mynos-23lz, measured): the kernel's counters (`kstat.h`,
`tests/smp/kcount`) say where four processors lose time on x86-64 under
KVM. A thread woken on another processor waits about 2 µs to run (the
IPI, `hlt`), then for the big lock its waker holds: every futex wake-up
(thread switch 3.64 µs against 0.93), and half of `connectToPort`'s,
which wakes the listening service with an IPI though the connector
blocks at once: `/tmp` makes a connection every 16 KB and every file,
hence its gap (2287 against 1737 µs a MB written). TLB shootdowns are
noise (0.08 a MB; 12 at a program's start). Next, if wanted: the
connection's wake-up as a send's (`sync_wake`), then idle polling
before `hlt` (doc/JOURNAL-next.md).

2026-11-29 (mynos-23lz): a connection's two wake-ups (`connectToPort`'s
of the service, `listenPort`'s of the connector) are now a send's
(`sync_wake`): four processors, KVM, `/tmp` written 400 to 520 MB/s, a
file made 79 to 53 µs (one processor: 46), a program started 8.4 to 7.6
ms. Left: the futex's thread switch, a wake-up on an idle processor.

The suite (TCG, multi-threaded) takes the same 230 s at four processors:
its time is set by fixed waits, not by the processor.

2026-12-30 (mynos-5c35, the owner's yes): the same on one processor, the
i386's case, where ccl7's handoff was left out (`ncpus > 1`) and the
receiver went to the queue's end: beside threads that only compute, each
hop of a message cost 10 ms for each of them. i386, KVM, four such
threads, before and after: a request 98 and 2.9 ms, a file mapped 590
and 7.8 ms, a pipe's byte there and back 305 and 47 ms, a fault on a
mapped file 6.7 and 3.5 ms; the four keep 91% or more of what they
computed (one alone, at worst, 75 to 83%). With nobody computing, as
before; x86-64 with `SMP=1` the same as the i386; several processors run
the code they ran. `tools/bench-turns.sh` measures it. Left: a pipe's
reader (`/tmp` wakes it and answers the writer, and only one thread can
be next), and a fault's message to pagerd, which is not a send's.

2027-01-01 (mynos-cdeq, Cesare's yes): **sixteen processors** on x86-64,
eight before (`MAXCPUS`, `KSTAT_CPUS`; AArch64 stays at eight, what QEMU's
virt has with a GICv2). Measured on an EPYC 9275F, KVM, the same work in N
threads or domains:

| | 4 processors | 8 | 16 |
|---|---:|---:|---:|
| primes in 16 domains, s | 13.2 | 6.2 | 3.5 |
| 16 threads, 20 us of computing then a call, thousands/s | 129 | 255 | 487 |
| 16 threads calling the kernel without pause, millions/s | 2.4 | 1.8 | 1.7 |
| 1 pair exchanging messages, thousands/s | 419 | 420 | 412 |
| 2 pairs, in all | 152 | 188 | 178 |
| 8 pairs, in all | 112 | 115 | 118 |

Computing grows with the processors; the kernel does not. One thread alone
makes 17 million calls a second, two together 3.5: the lock, and what it
guards, go from one processor's cache to the other's. Two pairs exchange in
all less than half of what one does, with four processors as with sixteen:
that is today's, and a finer lock's work (not begun).

The processors are taken in the order of ACPI's table. A PC whose first
eight are four cores counted twice had the others idle; with sixteen an
i7-12650H's ten cores all work. Fast and slow cores are not told apart.

2027-01-02 (mynos-mg23, the owner's yes): the second stage, decided by
measurements: the big lock removed part by part, messages first (41% of
its held time in a Wine run on four processors), then memory, processes
and the rest; doc/decisions/ipc-locks.md.
