# Step 7: system calls

**What you will see.** The two `letters` give way to an ordinary C
program, `hello`, built with musl, a C library for Linux:

```
hello: pid 1, 2 arguments, 1796985655 seconds since 1970
hello: a thread of pid 1 says hi
hello: the child, pid 2, of pid 1
hello: pid 2 has moved 64 KB 300 times
hello: the child sleeps 50 ms
hello: pid 1 has moved 64 KB 300 times
process 2 exited with code 7
hello: child 2 ended with 7
```

`printf`, the clock, a thread, `fork`, `sleep`, `waitpid`, `exit`: the
program does not know it is not on Linux. The line `process 2 exited
with code 7` is the kernel's own: it says so when a process ends with a
status other than 0.

**The files.**
- `linux_syscalls.c`: the Linux system calls, and their entry point;
- `lthreads.c`: Linux threads (`clone`) and the futexes;
- `threads.c`: the threads' common part, which `clone` uses;
- in `main.c`, the block marked `syscalls`, and in `softtaskswitch.c`,
  the call to `tls_load` that step 6 left out.

**The program.** `tutorial/programs/hello.c`, built with `musl-gcc` and
`mynos.mk`'s flags (static, at `0x40000000`). Its first comment lists
the calls each line ends in. MyNOS's own programs link `libmynos` too,
whose `printf` sends the text to the console service. `hello` does not,
so its `printf` ends in a system call, and the kernel writes the text on
the screen and the log port itself.

## The concepts

**A system call** is a program asking the kernel for something it may
not do itself. On i386 Linux the program puts the call's number in EAX
and up to six arguments in EBX, ECX, EDX, ESI, EDI and EBP, and runs
`int $0x80`. The result comes back in EAX: a negative value from -1 to
-4095 is an error, `-errno`, which the C library turns into -1 and
`errno`. Gate `0x80` has privilege 3 (step 4), so a program may use it,
and the processor goes into ring 0 on the kernel stack as for any
interrupt (step 6).

**Why Linux's calls.** MyNOS has no C library of its own. In 2002 the
team took a shortcut. A C library for Linux reaches the kernel only
through the system calls, so a kernel that answers them as Linux does
runs programs built for Linux. `getpid` was the first, in October 2002.
MyNOS also has calls of its own on `int $0x90`, for what Linux has no
call for: messages, ports, services. They come with the next step.

**Pointers from a program.** A call like `writev` gets addresses from the
program, and a program may lie. The kernel's pages are in every address
space (step 6), so a pointer into them would be a way for a program to
make the kernel read or write itself. `USER(p, n)` checks that the `n`
bytes at `p` are in the program's part of the address space, and makes
the call fail with `-EFAULT` (-14) if not. A user page that is not
there yet is no problem: touching it makes a page fault, which step 3's
handler resolves as for the program itself.

**fork** makes a copy of the calling process: the child goes on from the
same point, and `fork` returns 0 in the child and the child's pid in the
parent. Copying all the memory would be slow, and mostly useless: a
child often calls `exec` at once. So `fork` copies only the page tables,
and makes every writable page read-only in both, marked *copy-on-write*.
The first write by either process faults, and the fault handler copies
that one page for it. The child's tss is a copy of the parent's
registers, marked `justForked`. Its first switch returns from `fork`'s
own `call sched`, and the child leaves the system call with 0 (the
code below says how).

**exit and wait.** A process that ends (`exit_group`, or its last thread
exiting) is no longer alive, but its descriptor stays: it holds the
exit status. Its memory is freed by `reapZombies` (step 6's `sched`),
from another process, after the next switch. A process cannot free the
pages it runs on. The parent's `wait4` finds the dead child, copies
its status and frees the descriptor. A parent that comes too early
waits on its private semaphore, which the child's end raises.

**Threads, Linux's way.** musl's `pthread_create` gives the new thread a
stack (`mmap`, and `mprotect` for a guard page) and calls `clone` with
`CLONE_VM | CLONE_THREAD`: a new thread in the same process. The kernel
makes a tss (`threadAlloc`), writes on its new kernel stack a frame
that returns from `clone` with EAX 0 on the given stack
(`startClonedThread`), and puts it in the ready queue (`threadStart`).

**Thread-local storage.** Each thread has a block of its own (`errno`
lives there), reached through GS. `set_thread_area` asks for a segment
whose base is the block. MyNOS keeps a single GDT entry for it, number
5, and `tls_load` rewrites it at every switch with the next thread's
base.

**Futexes.** `pthread_join` and every mutex of musl are built on one
call, `futex`: "wait while the word at this address is still V", and
"wake N threads waiting on this address". The waiting is the kernel's
part; the word is in the program's memory, and the fast path, a mutex
that is free, never calls the kernel. MyNOS keeps the waiters in a
table, and each waits on its private semaphore (step 6).

**No signals.** MyNOS delivers no signals. musl asks to block or unblock
them around `pthread_create` and `fork`; the kernel says yes and does
nothing (`_linux_syscall_nosignals`).

## The code

**`linux_syscalls.c`:**
1. The entry point, `_linux_syscalls_trap_TRAP`:
   - `cld` (see the bug hunt);
   - it pushes the six argument registers: they are saved, and in this
     order they are also the C function's arguments, EBX first;
   - a chain of `cmpl` on EAX picks the function;
   - `call`, then `.exit_linux_syscall` pops the registers back and
     `iret`s. EAX, the C function's return value, is the result.
2. Then the calls, in no particular order. Read `writev` and `write`,
   `getpid`, the clocks (step 5's `time_now`), `exit` and `wait4`, the
   `nosignals` calls, `tls_load` and `set_thread_area`.
3. `fork` at the end, with `copy_page_table`. Its last lines are the
   trick: the child's EIP is label `1:`, right after `call sched`, and
   its ESP the parent's at that point. The parent returns the child's
   pid. The child, the first time it runs, comes out of the same `call
   sched` with `justForked` set, reloads GS and EBP, and returns too.
   Where does its 0 come from? `ret` starts at 0. The kernel stack is a
   supervisor page in the process's space, and `copy_page_table` copies
   such pages at once instead of sharing them, so the child's kernel
   stack holds `ret` as it was then. The parent sets `ret = new_pid`
   later, on its own stack only.
4. `_linux_syscall_NOTIMPLEMENTED`: a call the kernel does not know gets
   `-ENOSYS`, as on Linux, and is reported once on the log.

**`lthreads.c`.** Its first comment lists the calls. `clone`, against the
"Threads" paragraph above; then the futex table: `futexWait`,
`futexWake`, `futexRequeue`.

**`threads.c`.** `threadAlloc` and `threadStart`. The rest
(`__OS_threadCreate`...) is MyNOS's own threads, called through
`int $0x90`.

**`main.c`.** The block marked `syscalls` turns on CR0's WP bit. Without
it, ring 0 ignores the read-only bit of the pages. A system call that
writes into a program's copy-on-write page would then write the frame
that both processes share, and the other one would see the change. With
it, the kernel's write faults and the page is copied first.

## Build, boot, check

```sh
tutorial/check-step.sh 7
```

5 stubs: the native calls' trap, IPC, the trace. CR0 now reads
`80010011`: WP is bit 16.

## The tour

```sh
tutorial/tour.sh 7
```

It stops three times:
1. **At `hello`'s first system call,** on the trap's first instruction.
   Gate `0x80` has access `0xee00`. On the kernel stack, what `int $0x80`
   pushed, and before that EIP, in musl's `__set_thread_area`, the
   `int $0x80` itself. EAX is 243: `set_thread_area`.
2. **Every system call, to `hello`'s end,** as `strace` would show them:
   the thread, the kernel function, its arguments. It is a breakpoint on
   every `_linux_syscall_*` function, counting only those called from the
   trap. Look for:
   - musl's start (`set_thread_area`, `set_tid_address`);
   - the `ioctl` by which `printf` asks if stdout is a terminal;
   - the thread's `mmap`, `mprotect` and `clone`, and its own calls with
     tid 1000000000;
   - `futex` for `pthread_join`;
   - `fork`, then pid 2 starting again with `set_tid_address`;
   - `nanosleep`, `wait4`, and the two `exit`s.

   The order of the last lines changes from one run to the next: the
   two processes compute at the same time.
3. **At `hello`'s `exit`:** how many pages pid 1 got copied on write
   after the `fork`, and pid 2's descriptor, which `wait4` freed.

## In the book

*The MyNOS Reference Manual*:
- appendix A (`doc/manual/appendix-a-microkernel.md`), A.8 "System
  calls" and A.9 "Birth and death of a process";
- appendix D (`appendix-d-linux.md`): why Linux's interface (D.1), how a
  call is dispatched (D.2), the calls (D.3), the initial stack (D.6),
  threads and TLS (D.7), signals (D.8);
- appendix B (`appendix-b-memory.md`): B.7 for copy-on-write, B.10 for
  pointers from processes.

## Then: the bug hunt

[A backward copy over the GDT](bugs/direction-flag.md): a program, a
string instruction, and a flag that belonged to someone else (November
2026).
