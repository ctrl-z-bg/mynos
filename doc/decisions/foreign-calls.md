# Decision: foreign system calls handed to the process's own emulator

- **Issue:** mynos-n1kt.2 (Claude Code on MyNOS, mynos-n1kt)
- **Date:** 2026-12-31
- **Status:** accepted by the owner, 2026-12-31 ("Ok, go"), after: "Changing
  the kernel for something linux-specific I don't like, in terms of design.
  I could be sold if this mechanism was general." This is the general one.
  Built the same day on x86-64 (steps 1 and 2: "As built", at the end).

## The question

A program built for another system may enter the kernel its own way.
Claude Code's runtime, Bun, does: besides calling its C library (ours,
since mynos-n1kt.1), it executes Linux's `syscall` instruction itself, at
some 770 places, for about twenty calls (`openat`, `read`, `futex`,
`epoll_pwait2`, `clone3`...). On MyNOS files, sockets and most of what
those calls touch belong to services, reached through libmynos in the
program's own space: the kernel cannot answer them, and should not try.

How does such a call reach libmynos, which can?

## What does not work

- **Catching it before the kernel.** Nothing in user space stops a
  `syscall` instruction: it enters the kernel. The only way round is
  rewriting the program's instructions in memory (zpoline, lazypoline):
  it changes Anthropic's program, which its licence asks us to run as
  published; x86's instructions have no fixed length, so finding every
  `syscall` in 320 MB of code means disassembling it, and a mistake
  breaks the program; zpoline needs page 0 mapped, which
  doc/decisions/higher-half.md just made a fault everywhere.
- **Teaching the kernel Linux.** A table of Linux's calls in the kernel,
  each forwarded somewhere: the kernel would learn another system's
  meaning, against "the kernel is mechanism" (and the owner's word).

## The choice: a process may have its foreign calls handed back to it

The kernel knows one way in: its own gate (`int $0x90` on x86-64,
`svc #0x90` on AArch64). Every other way into the kernel by an unprivileged
instruction (`syscall`, `sysenter`, `int $0x80` on x86; `svc` with another
number on AArch64) is a **foreign call**.

1. **A process asks, once:** a new operation of the faults call (native
   51), `MYNOS_FAULTS_FOREIGN`, with a range of its own addresses: the code
   allowed to make foreign calls itself (libmynos's two `syscall`s, for the
   few calls the kernel answers natively, below). `fork` keeps it; a new
   program (`exec`, `spawn`) starts without.
2. **A foreign call from outside the range is not run.** The kernel hands
   it to the thread as a **fault record** of a new kind,
   `MYNOS_FAULT_FOREIGN_CALL`: the registers as they were, the address of
   the instruction, what kind of entry it was. The record travels the way
   SIGSEGV's and the signals' records do (fault.c's `fault_hand`: below the
   red zone, or on the thread's own fault stack), and the thread goes on in
   the process's handler.
3. **The process answers it** in its handler, as it likes, and resumes
   (`MYNOS_FAULTS_RESUME`) with the registers it wants: the result in the
   return register, after the instruction.

The kernel never reads the call: not its number, not its arguments, not
whose convention it follows. "This entry was not mine; here are your
registers" is all it says. What it means is the emulator's: libmynos's
faults.c, for Linux; Wine's own, for Windows programs that make system
calls themselves (some installers and games do); anything else someone
writes. It is Mach's task emulation, the microkernel's answer, and
Linux's own Syscall User Dispatch (made for Wine) has the same shape.

A process that has not asked sees nothing new, today's paths
(`linux_calls` included) as they are: every MyNOS program, every dynamic
program built for MyNOS, Wine (built for MyNOS, its interpreter ours; its
ntdll enters through `__wine_syscall_dispatcher` by a call, not by a
`syscall`; and WoW64's planned `int $0x80` entry for `set_thread_area` and
`modify_ldt`, mynos-m3mx.31, stays the kernel's own for a process without a
range). Only `ld-mynos` asks, for a program whose interpreter is another
system's (`ld-musl-*`: a Linux program).

Where the instruction was: `rip - 2` for `syscall`, `sysenter` and
`int $0x80` (two bytes each); on AArch64 `ELR - 4` (`svc` is four bytes,
ELR already after it).

## What changes

**Kernel** (x86-64 first, AArch64 with mynos-m3mx.32; the i386 when it is
wanted):

- the process descriptor: the range (two addresses), inherited by fork;
- `arch/x86_64/calls.c`'s `x86_syscall`, the `syscall` instruction's entry:
  if the process has a range and the instruction (`rip - 2`) is outside it,
  `fault_hand(f, MYNOS_FAULT_FOREIGN_CALL, ...)` instead of the call. The
  same at the other foreign entries, if any is wired (an `int $0x80` gate,
  AArch64's `svc` dispatch);
- `fault.c`: the new operation and the new kind; the resume takes it as
  it takes the others.

Some tens of lines, in two files and a header; no change to the entry
paths' assembly, the scheduler, memory, IPC or the native calls.

**libmynos:** the Linux emulator: a handler for `MYNOS_FAULT_FOREIGN_CALL`
that reads the call number and arguments by Linux's convention and calls
the C library's own function (`openat`, `read`, `pread64`, `newfstatat`,
`epoll_pwait2`, `clone3`, `pidfd_open`...), the result in the return
register.

**ld-mynos:** for a Linux program, `MYNOS_FAULTS_FOREIGN` with libmynos's
code before it jumps to the program.

## What it costs, what it risks

- **Speed.** A handed call is two entries into the kernel and a handler:
  about a signal's round trip, against one entry for a call the kernel
  answers. To be measured with Bun (mynos-n1kt.3) before anything is made
  faster, and then in the emulator (fewer calls, answers without a round
  trip where it can), not by teaching the kernel which calls are which.
- **Signals while a call is being answered** (the Wine session's review,
  2026-12-31). A record handed holds the thread's next signal only until
  the handler takes it (fault.c: while the record is being handled and not
  accepted). The emulator must not answer a call in that state: a call
  that blocks (`futex`, `epoll_pwait2`, `read` on a pipe, `nanosleep`,
  `ppoll`) would never see a signal, `pthread_kill` would never land, and
  Bun's runtime, whose collector stops threads with signals, would hang;
  the kernel's futex waits test the same state and would not be woken
  either. So the handler **accepts the record first**
  (`MYNOS_FAULTS_ACCEPT`, as libmynos's signal handlers do as they start),
  then answers the call as an ordinary call of the C library, under
  libmynos's ordinary rules: inside it a signal is held and its waits are
  cut with EINTR, the program's handler runs at the unlock, nested on the
  foreign record; then the resume with `-EINTR` in the return register,
  Linux's order.
- **Restarting.** Code that makes its own calls expects the kernel's
  `SA_RESTART` (a `read` begun again; `futex`, `nanosleep` with their
  remaining time): musl's wrappers are not there to do it, so the
  emulator does, running the call again for a handler with `SA_RESTART`
  instead of answering `-EINTR`.
- **Not a signal's record.** A foreign call's record does not mark the
  thread as handling a signal (`sigRecordAt` is the signals' own): if it
  did, every signal would wait for as long as the emulated call runs.
- **Inside a signal handler.** Bun's own handlers make calls themselves,
  on the alternate stack too: a foreign record on top of a signal's, there,
  must not be taken for that signal being handled (the checks below).
- **The kernel's own Linux calls.** Today `x86_syscall` answers some forty
  of Linux's calls itself (`linux_calls`): Linux in the kernel already.
  This mechanism lets them move out to libmynos, one by one, so the
  kernel ends up with less of Linux, not more. Not part of this step.

## In steps

1. The kernel's part, x86-64, with checks that fail first: a program asks,
   makes a `syscall` from outside its range and gets a record with its
   registers; resumes with a result; one that did not ask is unchanged; a
   fork keeps the range, a spawn does not; thread A in a foreign
   `futex` wait or `epoll_pwait2`, thread B's `pthread_kill`: A's handler
   runs and A's call returns `-EINTR` (or is restarted, with `SA_RESTART`);
   a foreign call inside a signal handler on `sigaltstack` returns and the
   handler goes on.
2. libmynos's Linux emulator, for the calls Bun makes; ld-mynos asks for
   Linux programs. Checked with a program built on Alpine that makes raw
   `syscall`s (files, a thread, a timer).
3. Bun's official binary (mynos-n1kt.3).

## As built (2026-12-31, x86-64)

- **Kernel:** the range in the process descriptor (`foreignLo`,
  `foreignHi`: kept by fork, none for a new program); `MYNOS_FAULTS_FOREIGN`
  (native 51, operation 6) checks **addresses only**, in the program's part
  of the space: a library's code mapped through pagerd is not there yet
  when the library asks (the first build used `__mem_userArea`, which wants
  the pages present, and refused our libc's range); `x86_syscall` hands a
  `syscall` from outside the range as `MYNOS_FAULT_FOREIGN_CALL`
  (`MYNOS_FOREIGN_SYSCALL`, the instruction's address), or answers
  `-ENOSYS` if the process has no handler.
- **No `MYNOS_FAULTS_ACCEPT`.** fault.c's `fault_hand` never sets
  `sigRecordAt`, the signals' mark: a foreign call's record holds no
  signal at all, so there is nothing to accept; the emulator's calls wait
  and are cut by signals as the library's always are (checked below).
- **libmynos:** foreign.c, the emulator (Linux's x86-64 numbers to the
  library's functions, `-errno`; `clone3` and `pidfd_open` `-ENOSYS` for
  now; the rest to the kernel from inside the range); faults.c hands it the
  record and keeps its entry set whatever the program's handlers; a
  constructor of the library turns it on, its own code found by
  `dl_iterate_phdr`, when ld-mynos says (`MYNOS_FOREIGN=linux`, for a
  program whose interpreter is `ld-musl-*`), and says why on stderr if it
  cannot.
- **Restarting** (`SA_RESTART`) is the library's own functions', as for
  every program; not yet checked for a foreign call (Bun will show).

Checks: tests/posix's foreign calls (a record with the call's number and
registers, answered; from inside the range run as before; one that did not
ask unchanged; kept by fork, none for a spawned program; a bad range
refused): failing on the kernel before, passing. A program built on Alpine
Linux making its own `syscall`s (openat, read, pread64, newfstatat, close,
EBADF, ENOENT, getpid, epoll_pwait2 woken by another thread's eventfd, a
futex wait cut by `pthread_kill` with -EINTR and its handler run, a raw
write in a handler on sigaltstack): the same lines on MyNOS as on Alpine.
The x86-64 suite: 704 ok, only mynos-3kc0 (known). i386 and AArch64 built.
