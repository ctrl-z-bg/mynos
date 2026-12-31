# Appendix D. Linux Compatibility

MyNOS has two system call interfaces. The first, `int 0x90`, is its own
(appendix A.8). The second, `int 0x80`, is a subset of Linux's for 32-bit
x86: the same numbers, the same registers, the same error convention.
This appendix explains why the kernel speaks a foreign interface, how a
call reaches its handler, which calls exist and what each one really does,
how a program starts (its initial stack), and how threads and their
thread-local storage are built. The code is in
`mynos-core/kernel/linux_syscalls.c` and `mynos-core/kernel/lthreads.c`,
with the user-space half in `mynos-lib/src/fileio.c`.

## D.1 Why Linux's interface

MyNOS has no C library of its own, and never had one. A C library is a
large piece of work (`printf`, `malloc`, strings, locales, `errno`,
threads, maths) that has nothing to do with what an operating system
wants to try out. In 2002 the team took a shortcut: a C library for Linux
calls the kernel only through a narrow, documented door, the system
calls. If the MyNOS kernel answers those calls as Linux would, a program
built for Linux with a static C library runs on MyNOS unchanged.

From 2002 to 2008 the C library was **dietlibc**, small and meant for
static linking: the services, `libmynos` and the OCaml 3.06 runtime were
built with `diet gcc` (the `legacy-2008` tag). In 2026 it was
replaced by **musl**, which builds the modern OCaml runtime unchanged
where dietlibc failed (appendix F, F.10). Both speak the same i386 Linux
ABI, so the kernel's design did not change; only the set of calls grew.

What "unchanged" means is precise. A program is unchanged in its
**source**; it must still be built as a static i386 executable linked at
`0x40000000`, where MyNOS loads programs, and its image must fit in 4 MB
(one page table: `spawnProcess` in `kernel/process.c` refuses anything
else; on the 64-bit kernels, 256 MB: appendix B). `mynos.mk` gives the compiler and the flags:

```
MYNOS_CC      = musl-gcc
MYNOS_LDFLAGS = -static -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code
                -Wl,--build-id=none
```

The kernel implements a call only when a real program needs it, and
reports the calls it does not know (D.5). The list of calls in D.3 is
therefore not a design: it is the record of what dietlibc, musl, the OCaml
runtime and the programs of MyNOS have asked for.

> **THE MyNOS FACTOR — A Linux program on a kernel that does not know
> what a file is.** A C program built with musl calls `open`, `read` and
> `printf` as it would on Linux, and runs. But on MyNOS `open` is not a
> system call: the library linked into the program turns it into a
> message to a file service, an ordinary process (D.4). The Linux
> interface is kept for what only a kernel can do: memory, threads,
> time, the end of a process.

**Dynamic programs.** Since December 2026 a program may also be linked to
shared libraries, and load others while it runs (`dlopen`). The kernel does
not know it: when a program asks for an interpreter (`PT_INTERP`),
libmynos's `mynos_spawn` starts `/lib/ld-mynos` in its place, a small static
program that maps it and the C library, `/lib/libc.mynos.2.so` (musl with
libmynos in it), and passes the control to musl's loader. Their code is in
memory once, however many programs run, kept by `pagerd`. Such a program is
position-independent and needs `/lib` and `pagerd` to start, so the services
that come before them, and what is needed to repair a system, stay static;
so are all of MyNOS's own programs today. `mynos-dynamic.mk` gives the flags,
`tests/dyn/Makefile` is an example, `doc/decisions/loader.md` says why.
Libraries are looked for in `/lib` and where the program says (`-rpath`,
`$ORIGIN`: its own folder); `LD_LIBRARY_PATH` and `LD_PRELOAD` are ignored.

## D.2 How a call is dispatched

A program loads the call's number into EAX and its arguments into EBX,
ECX, EDX, ESI, EDI and EBP, in that order, and executes `int 0x80`. musl
does not write the instruction inline: it calls through a pointer kept at
`%gs:0x10` in its thread descriptor, which on MyNOS leads to an
`int 0x80`.

The IDT entry for vector `0x80` is an interrupt gate callable from ring 3
(`kernel/arch/i386/idt.c`). Interrupts are off while the kernel handles the call; a
call that waits gives the processor away explicitly, through the
scheduler.

```
  user mode                     kernel mode (_linux_syscalls_trap_TRAP)
  ─────────                     ───────────────────────────────────────
  eax = number                  push ebp, edi, esi, edx, ecx, ebx
  ebx..ebp = arguments ──int──► compare eax with each known number
  int $0x80          0x80       call the handler: the six pushed words
                                  are its C arguments (ebx first)
  eax = result  ◄────iret────── pop ebx, ecx, edx, esi, edi, ebp
  (other registers unchanged)   (eax holds the handler's result)
```

Three details matter:

- **Every register but EAX is preserved**, as Linux guarantees. The
  entry code saves the six argument registers and restores them on the
  way out. This was not so before 2026: musl's `__set_thread_area` keeps
  a pointer in ECX across the call, which dietlibc never did, and the
  first musl program faulted writing to address `0x28`
  (`doc/JOURNAL.md`, 2026-11-16).
- **The pushes are the arguments.** Pushed in that order, the six
  registers are exactly the cdecl argument list of a C function
  `handler(ebx, ecx, edx, esi, edi, ebp)`, so each handler is an ordinary
  C function. For `mmap2` (192) the entry code also pushes ESP: the six
  words are then read as a `struct mmap_args` in place.
- **Errors are negative numbers**, `-errno`: `-22` for `EINVAL`, `-38`
  for `ENOSYS`. The C library turns any result between -4095 and -1 into
  `-1` and sets `errno`.

The dispatch is a chain of comparisons, one per known number (`exit`,
`clone` and `futex` first), not a table: the numbers are sparse, from 1
to 422, and few.

## D.3 The calls

The kernel answers the 49 call numbers below. Every other number gets
`-ENOSYS` (D.5).

**Processes.**

| No. | Call | On MyNOS |
|---|---|---|
| 1 | `exit` | ends the calling thread; with the process's last thread, the process (D.7) |
| 252 | `exit_group` | ends the process, with the status for its parent; a non-zero status is written to the log |
| 2 | `fork` | a copy of the process, its memory shared copy-on-write; the child has one thread, a copy of the caller (as POSIX says); `-ENOMEM`, with what it took freed, when memory runs out |
| 114 | `wait4` | waits for a child (`pid` > 0: that one; -1: any; 0: any of the caller's process group; -N: any of group N) and collects its status; options `WNOHANG` and `WUNTRACED` only; the resource usage is not filled; `-ECHILD` without children |
| 7 | `waitpid` | the same as `wait4` |
| 20 | `getpid` | the pid (appendix A.4) |
| 122 | `uname` | `MyNOS`, `mynos`, the version (`1.0`, appendix A.2), `#1`, `i386` |
| 64 | `getppid` | the parent's pid |
| 29 | `pause` | waits forever: no signal can end the wait (`-EINTR` if it ever returns) |
| 43 | `times` | the process's CPU time in ticks of 10 ms (Linux's `USER_HZ`, whatever the timer's rate), all of it as user time; the children's is not kept (0); returns the ticks since boot |
| 77 | `getrusage` | the same CPU time, as user time; `RUSAGE_CHILDREN` and the other fields (memory, faults, switches) get 0 |
| 24, 47, 49, 50, 199-202 | `getuid`, `getgid`, `geteuid`, `getegid` and their 32-bit forms | the process's user, 0 the system (native 52); the group has the same number (`doc/decisions/users.md`) |

There is no `execve` among them: `libmynos`'s is made on the native `exec`
(call 49, `doc/decisions/exec.md`), as the file must be read through the
services. A program starts another with the native `spawn`
(call 30, appendix A.9), which `libmynos` wraps as `mynos_spawn`.
`libmynos` also has `system(3)`, without a `fork`: the command is
run by MyNOS's shell, `sh -c`, and waited for; OCaml's `Sys.command`
goes through it.

**Memory.** None: `mmap`, `munmap`, `mprotect`, `madvise` and `mremap`
are libmynos's functions over native call 43, the kernel's regions (D.4,
B.5); MyNOS is a microkernel, and Linux's memory semantics are policy,
not the kernel's.

There is no `brk` (45): it fails with `-ENOSYS`, and musl's `malloc`
falls back to `mmap`. Zeroed pages are a requirement, not a courtesy:
musl's allocator checks that memory fresh from `mmap` is zero, and the
OCaml 4.14 runtime stopped on a `hlt` inside it until the kernel cleared
pages allocated on first use (`doc/JOURNAL.md`, 2026-11-16).

**Files and descriptors.** These calls exist, but they are not how
programs use files (D.4). They serve the console's output, and one
read-only file, GRUB's module 1, for a system booted without file
services.

| No. | Call | On MyNOS |
|---|---|---|
| 4 | `write` | whatever the descriptor, the bytes go to the screen, through the kernel's VT100 terminal, and to the log port |
| 146 | `writev` | `write` for each buffer (at most 1,024); musl's stdio writes through it |
| 3 | `read` | descriptors 0-2: end of file at once; any other: the module-1 file |
| 5 | `open` | whatever the path: the module-1 file, as descriptor 5, from its start |
| 6 | `close` | accepted |
| 19 | `lseek` | the module-1 file's position: `SEEK_SET`, `SEEK_CUR`, `SEEK_END` |
| 140 | `_llseek` | the same with a 64-bit offset, the result written back |
| 195 | `stat64` | whatever the path: the module-1 file (a regular file, `rwxr-xr-x`, its size) |
| 197 | `fstat64` | the same, for the descriptor `open` returned; `-EBADF` for any other |
| 54 | `ioctl` | `TIOCGWINSZ` on descriptors 0-2: 25 rows, 80 columns (musl's `isatty` asks it); anything else `-ENOTTY` |

**Time.** The clocks come from `kernel/time.c`: timer ticks at 1000 Hz,
plus, for `CLOCK_REALTIME`, the CMOS clock read once at boot, or the
network's time once `timed` has set it (native call 45, `setTime`). Their
resolution is therefore 1 ms. The ticks are time, not the timer's
interrupts, which a busy kernel takes late: they are counted by the
processor's own counter (AArch64's `CNTVCT`; the TSC on a PC, where it
runs at one speed, measured at boot; on an older PC each interrupt is a
tick). The CPU-time clocks
(`CLOCK_PROCESS_CPUTIME_ID`, `CLOCK_THREAD_CPUTIME_ID`) give the
process's CPU time, the timer ticks that found it running, kept in its
descriptor (`cpuTicks`), and the calling thread's, counted the same way
in its `tss_t` (since December 2026; before, a thread's was its
process's: appendix A.4). Any other clock counts from the boot.

| No. | Call | On MyNOS |
|---|---|---|
| 13 | `time` | seconds since 1970 |
| 78 | `gettimeofday` | the same, in seconds and microseconds; the time zone is ignored |
| 265, 403 | `clock_gettime`, `clock_gettime64` | the clock's time (32-bit or 64-bit `timespec`) |
| 162 | `nanosleep` | sleeps at least that long, rounded up to whole ticks; the remaining time is always 0 |
| 267, 407 | `clock_nanosleep`, `clock_nanosleep_time64` | the same, with `TIMER_ABSTIME` for an absolute time |

**Threads** (D.7).

| No. | Call | On MyNOS |
|---|---|---|
| 120 | `clone` | a new thread in the calling process; only with `CLONE_VM` and `CLONE_THREAD`, otherwise `-ENOSYS` |
| 240, 422 | `futex`, `futex_time64` | wait, wake, requeue |
| 243 | `set_thread_area` | the calling thread's TLS segment |
| 258 | `set_tid_address` | the word to clear and wake when the thread ends |
| 224 | `gettid` | the thread id |
| 158 | `sched_yield` | gives the processor to the next ready thread |
| 242 | `sched_getaffinity` | every processor: what `nproc`, musl's `sysconf(_SC_NPROCESSORS_ONLN)` and OCaml's `Domain.recommended_domain_count` count |

**Signals** (D.8).

| No. | Call | On MyNOS |
|---|---|---|
| 37 | `kill` | only to oneself: ends the process as the signal's default action would; signal 0 only checks; `-EPERM` for another process |
| 238, 270 | `tkill`, `tgkill` | the same, to one of one's own threads (the whole process ends) |
| 174, 175, 186 | `rt_sigaction`, `rt_sigprocmask`, `sigaltstack` | accepted and ignored |

**Randomness.**

| No. | Call | On MyNOS |
|---|---|---|
| 355 | `getrandom` | bytes from the kernel's pool (`kernel/random.c`: timing of interrupts mixed with the SHA-256 compression function); at most 256 per call, the flags ignored |

Pointers a call receives are checked before the kernel uses them
(`__mem_userArea`: the caller's own user pages), and a bad one gives
`-EFAULT`: otherwise the kernel could be made to write into itself.

## D.4 Files are not kernel calls

The table above is not where files live. A program opens
`/home/user/notes.txt` through `libmynos`, the MyNOS C library linked into
every program, whose `mynos-lib/src/fileio.c` **replaces** the C
library's file functions at link time:

```
  open, read, write, lseek, close, stat, lstat, fstat, unlink, rename,
  mkdir, rmdir, opendir, readdir, rewinddir, closedir, getcwd, chdir, ioctl,
  poll, select, fcntl, mmap, munmap, msync      (sockets: socket.c, 14.2)
```

The replacement is done by the static linker, not by any trick at run
time. Each program's Makefile links `-lmynos`, and `musl-gcc` adds musl's
`-lc` after everything else; the linker takes each symbol from the first
archive that defines it, so `open` comes from `libmynos.a` and musl's
`open` is never pulled in. This works because musl keeps one function per
object file: nothing else drags its `open` along. (The link order is in
each Makefile, `LDFLAGS = -L…/mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)`,
and in `mynos-runtime/Makefile` for `ocamlrun`; `mynos.mk` itself only
names the compiler and the flags.)

The replaced functions turn I/O into IPC (appendix C) and pass the rest
to the kernel:

```
  open("/home/user/a.txt")            libmynos (fileio.c)                services
  ───────────────────            ───────────────────                ────────
  path made absolute    ──►  /tmp/NAME   → "tmpfs"  ── fs/1 ──►  tmpfs (OCaml)
  (against PWD)              /home/user/PATH  → "fatfs"  ── fs/1 ──►  fatfs (OCaml)
                             anything else → "memrofs" ─ fs/1 ─►  memrofs (C)
                             no memrofs   → int 0x80, open (5): module 1
  name 1024 + slot      ◄──  the service's own descriptor kept in a table
```

- **Descriptors** are the lowest numbers free, up to 1023, whatever is
  opened; a table says what each stands for. **Files** have names of
  libmynos's own from 1024 up (`FD_BASE`), 1021 at most
  (`FD_MAX`, as Linux's default; wineserver keeps one for each file its
  clients map): the first 256 names, then the sockets', the eventfds', and
  the other files'. A program run is told of them by those names, which
  stay where an older libmynos has them. A number not open gives `EBADF`.
  `libmynos` keeps, for each, the service and the service's
  own descriptor. A `read` loops until it has everything asked for, as a
  regular file on Linux does: the OCaml runtime reads whole bytecode
  sections in one call and calls a short read a truncated file. A file
  open only to read is read in blocks of 16 KB, which are kept; before one
  is given again the service is asked whether the file has changed, so a
  read sees every write that was finished before it, whoever made it.
- **Directories** are opened to read only (`O_DIRECTORY` or not): the
  descriptor stands for a path, for `fsync`, `fstat`, `fchdir`,
  `fdopendir` and the calls that start from a directory (`openat`,
  `fstatat`, `renameat`, `unlinkat` and their kin). It is not passed to a
  program started by this one.
- **Standard input** (descriptor 0) is read from the console service
  (`console`, or the one named by `MYNOS_CONSOLE` in a terminal window).
- **Standard output and error** go to the kernel's `write` (D.3), which
  puts them on the screen, unless `MYNOS_CONSOLE` names a terminal
  window's console service: then they go to it.
- **Redirections** (`MYNOS_STDIN`, `MYNOS_STDOUT`, `MYNOS_STDERR` in the
  environment, set by `sh`) make descriptors 0, 1 and 2 stand for files.
- **Terminal settings**: `ioctl` answers `TCGETS`, `TCSETS*` and
  `TIOCGWINSZ` on descriptors 0-2 itself, by talking to the console
  service; anything else goes to the kernel.

Services are found by name in the registry and the port is cached; a
service that ends (init restarts it, with a new port) is looked up again
at the next request, one that is not there every 50 ms. A request to a
service with ten waiting already waits its turn (C.2).

**stdio** needs one more step. musl's `FILE` functions do their I/O
through five internal functions that call the kernel directly, not
through `read` and `write`: `__stdio_read` (with `readv`, 145),
`__stdio_write` (`writev`, 146), `__stdout_write` (`ioctl`, to choose
line buffering), `__stdio_seek` and `__stdio_close`; and `fopen` opens
with a raw `open` (5). `libmynos` replaces those five and `fopen`
(`mynos-lib/src/stdio.c`), on its own `read`, `write`, `ioctl`, `lseek`,
`close` and `open`. Nothing in a program calls them by name, so the
linker would not look for them in `libmynos`: `mynos.mk` names them with
`-u`, which makes them wanted before any archive is searched. They work
on musl's `struct _IO_FILE`, whose layout `stdio.c` copies from musl
1.2.5, the version the container builds with. So `fopen("/home/user/a.txt")`
reaches fatfs, `fgets(stdin)` reads a line from the console or from a
shell's redirection (`tests/stdio` checks both, on the console), and
`printf` in a terminal window reaches the window, by the path `write`
takes. Until November 2026 none of this worked (mynos-d6k):
`fopen` opened the module-1 file, `fgets(stdin)` failed, `printf` went to
the text screen.

**Calls the library answers itself.** MyNOS is a microkernel: what a
Linux program asks of a Linux kernel and MyNOS can answer with what it
already offers is answered in the program, by a library function (man 3,
not man 2), never by a new kernel call. `mynos-lib/src/linux.c` replaces
musl's `sysinfo` (and `__lsysinfo`, which `sysconf` calls for
`_SC_PHYS_PAGES` and `_SC_AVPHYS_PAGES`: the RAM from the kernel's
statistics, native 38, less every process's pages), `prctl`'s
`PR_SET_NAME` and `PR_GET_NAME` (the thread's name, native calls 42 and
41), `setpriority` and `getpriority` (no nice levels: accepted, nice 0),
`sched_getscheduler`, `sched_getparam` and `pthread_getschedparam`
(`SCHED_OTHER`, priority 0). `mynos.mk` names the object with
`-u __mynos_linux_calls`, as stdio's (mynos-85zk.2.2).

**Memory is the library's too** (mynos-85zk.2.3). `linux.c` gives
`mmap` (mmap2), `munmap`, `mprotect`, `madvise`, `posix_madvise` and
`mremap`, and musl's internal `__mmap`, `__munmap`, `__mprotect`,
`__madvise` and `__mremap`, which its `malloc` and `pthread_create`
call. They work over the kernel's regions, native call 43 (B.5), which
is the mechanism; Linux's meanings are these functions':
- `PROT_NONE` reserves (addresses, no access, no memory), and a
  protection commits (zeroed pages at their first touch).
- The address is a hint; `MAP_FIXED` replaces what is there, in one
  native call; `MAP_FIXED_NOREPLACE` refuses taken pages (`EEXIST`).
- `mprotect` gives a reservation access; `PROT_NONE` keeps committed
  pages' contents. Read-only, no access and never executed are enforced
  by the kernel (B.5); a file opened read-only made writable is
  `EACCES`.
- `madvise`'s `MADV_DONTNEED` and `MADV_FREE` drop the contents,
  `MADV_DONTFORK` and `MADV_DOFORK` choose what a child gets, and the
  other advice is a hint for mapped pages (`ENOMEM` if not).
- `munmap` gives any part of any mappings back, free pages let be.
- `mremap` shrinks in place, but never grows or moves (`ENOMEM`: musl's
  `realloc` copies), and answers `EFAULT` where nothing is mapped.

A file's mapping stays `fileio.c`'s (through pagerd, B.14), which calls
these for anonymous memory.

musl makes two memory calls with the system call instruction itself,
which no function could replace; `linux.c` replaces the functions they
are in:
- `__unmapself`, by which a detached thread that ends gives its stack
  back: the native release, then the thread's exit, in assembly for each
  architecture.
- `__init_tls`, which lays out the main thread's TLS: musl 1.2.5's, its
  one `mmap` made native call 43 (a static buffer when the TLS is small).
  It calls musl's own `__copy_tls` and `__init_tp`. The size of musl's
  private `struct pthread` has a bound there, never smaller.

The kernel has no Linux memory call.

System V's shared memory (`shmget`, `shmat`, `shmdt`, `shmctl`; since
2026-12-30, mynos-7wqy.60) is made of files too, `/tmp/.shm-sysv-ID`, mapped
shared, as `shm_open`'s are: X's MIT-SHM uses it. `IPC_RMID` leaves a segment
to who has it attached; from then on nobody else attaches it (Linux lets one
in until the last has gone). `shm_nattch` counts `shmat` and `shmdt`, not a
fork nor a process that ends with one attached. System V's semaphores and
message queues are not there.

## D.5 Unknown calls

A call whose number is not in D.3 returns `-ENOSYS` (-38), as Linux does
for a call it does not have. C libraries and runtimes expect it, and fall
back: musl to `mmap` when `brk` fails, the OCaml runtime to doing without
`readlink` when it looks for its own executable.

The kernel also writes a line to the log, once for each number (numbers
up to 511 are remembered; larger ones are reported every time):

```
Linux syscall 45 not implemented (process 3): -ENOSYS
```

The log is the second serial port; the line reaches the screen only
while kernel messages are shown there (appendix A.2). In 2008 the same
event was a kernel panic, `syscall 243 is not yet implemented!`: one
program asking for something new stopped the machine. Made harmless and
visible, the message became a measuring instrument. When the modern OCaml
runtimes were first run on MyNOS, the list of reported numbers was the
list of work to do (`doc/decisions/ocaml-runtime.md`). `tests/abi`
checks the behaviour with call 400.

## D.6 The initial process stack

A Linux program does not start at `main`. It starts at `_start`, which
expects the stack to hold what the kernel prepared: the argument count,
the arguments, the environment and the auxiliary vector. musl reads all
of it before `main`. `fillInitialStack` (`kernel/initstack.c`, the same
for every architecture) writes it, and the loader puts it at the top of
the new process's stack:

```
  top of the user stack  ┌──────────────────────────────────┐
                         │ "argv[0]" "argv[1]" … "envp[0]" … │ 16 random bytes, the strings,
                         │                                  │ copied from the top down
                         │ (free: the size is rounded to 16)│
                         │ auxv, ended by 0 0 (AT_NULL)     │
                         │ 0                                │
                         │ &envp[n-1] … &envp[0]            │
                         │ 0                                │
                         │ &argv[argc-1] … &argv[0]         │
  ESP at _start  ──────► │ argc                             │
                         └──────────────────────────────────┘
```

- **Where the arguments come from.** For a GRUB module, its command line
  (`module /registry args` in GRUB, `-initrd "path args"` in QEMU), and
  no environment. For a process started with `spawn`, the vectors its
  parent gave; `libmynos` passes the parent's environment by default,
  with `PWD` set to the parent's current directory. Without arguments the
  kernel uses `argv = { "mynos" }`.
- **It takes 256 KB at most**, strings and pointers together
  (`INITIAL_STACK_BYTES`; one page until December 2026); a `spawn` that
  asks for more fails, before anything is taken for the process. The
  strings are the parent's memory, which another of its threads may change
  meanwhile, as it may the pointers to them: they are measured, then
  copied with each pointer and length looked at again, and refused if they
  no longer fit or are not the parent's.
- **The auxiliary vector** has the program's headers (`AT_PHDR`,
  `AT_PHENT`, `AT_PHNUM`: musl finds the TLS there), `AT_PAGESZ`,
  `AT_ENTRY` and `AT_RANDOM`, 16 random bytes for the stack protector.
  On AArch64 `AT_HWCAP` and `AT_HWCAP2` too, what the processor has beyond
  ARMv8.0 (AES, LSE atomics...), with Linux's bits: a program cannot ask it.
  Without `AT_SYSINFO`, musl makes its calls on the i386 with `int 0x80`.
- **The user stack** is 2,048 pages (8 MB), below the kernel stack and the
  process information at the top of the address space. Only the pages that
  hold this structure are allocated at once; the others are allocated when
  first touched.

The first thread starts at the ELF entry point with ESP (and EBP)
pointing at `argc`, in user mode, with the plain data segment in every
segment register. Its first calls are musl's: `set_thread_area`, then
`set_tid_address`.

Before 2026 every process started with an empty stack: `argc = 0`,
`argv[0] = NULL`. dietlibc 0.34 read `argv[0]` for the program's name and
faulted at address 0, which is how the initial stack came to be written.

## D.7 Threads and thread-local storage

A C library's threads (`pthread_create`, mutexes, condition variables)
are built on three Linux calls: `clone` makes a thread, `futex` lets it
wait, `set_thread_area` gives it its own thread-local storage. OCaml's
domains and threads are built on the C library's (appendix F, F.7). All
three are in `kernel/lthreads.c` (2026); they make **Linux threads**,
which use the same `tss_t` as MyNOS's native threads (appendix A.4).

**clone** (120) accepts only a new thread in the same address space:
`CLONE_VM` and `CLONE_THREAD` must both be set (a new process is
`fork`'s job). It honours `CLONE_SETTLS`, `CLONE_PARENT_SETTID`,
`CLONE_CHILD_SETTID` and `CLONE_CHILD_CLEARTID`, and ignores the rest.
The new thread must come back from the system call as if it had made it:
EAX = 0, the stack it was given, every other register as the caller's.
musl's `__clone` relies on it, keeping the function to call in EBP. So
the kernel builds the new thread's kernel stack the way
`startClonedThread` will unwind it:

```
  the new thread's kernel stack            startClonedThread
  ┌─────────────────────────────────┐ high
  │ ss, esp = the new stack         │  iret: to user mode, at the
  │ eflags, cs, eip                 │  instruction after the caller's int
  ├─────────────────────────────────┤
  │ eax = 0, ecx, edx, ebx, (esp),  │  popal: the caller's registers,
  │ ebp, esi, edi                   │  except eax
  ├─────────────────────────────────┤
  │ ds, es, fs, gs (gs: its TLS)    │  four popw
  └─────────────────────────────────┘ low  ◄── where the thread starts
```

The caller's return address and flags are read from its own system call
frame, just above the six registers the entry code pushed. The parent
gets the new thread's id.

**Thread ids.** A process's first thread has the process's pid as its
thread id. The others get ids from 1,000,000,000 up, so that a thread id
is never a pid, and below 2^30 (`0x3fffffff`), because the C library
keeps a mutex's owner as `tid & 0x3fffffff`, using the higher bits as
flags; the counter wraps there.

**Thread-local storage.** On i386, musl finds the current thread's data
(its `errno`, its stack canary at `%gs:0x14`, its system call pointer at
`%gs:0x10`) through the GS segment register. MyNOS keeps **one GDT slot,
entry 5**, for it:

- `set_thread_area` (243) accepts entry -1 ("choose one") or 5, stores
  the base, the limit and the page granularity in the calling thread's
  `tss_t`, answers 5, and loads the slot at once. The program then loads
  GS with selector `0x2B` (entry 5, ring 3).
- At every context switch the kernel rewrites entry 5 from the incoming
  thread's values (`tls_load`), before its segment registers are
  reloaded. A thread without TLS of its own gets a flat 4 GB data
  segment there.
- `clone` with `CLONE_SETTLS` gives the new thread its own values from
  the `user_desc` passed; without it, a new thread inherits its creator's.

One slot rewritten at every switch is enough because only one thread runs
at a time. A forked
child taught the kernel a lesson about it: it resumes inside
`_linux_syscall_fork`, not through the context switch's pops, so its GS
still held the previous thread's descriptor, and musl's first system call
in the child jumped through `%gs:0x10` to address 0. The child now
reloads GS itself.

**futex** (240, and 422 with a 64-bit time) is the waiting room behind
every lock and condition variable: "sleep if this word still holds this
value", and "wake N sleepers on this word".

| Operation | What MyNOS does |
|---|---|
| `FUTEX_WAIT` | if the word still holds the value, wait, with an optional relative timeout; `-EAGAIN` if it changed, `-ETIMEDOUT` |
| `FUTEX_WAIT_BITSET` | the same, with an absolute time (`CLOCK_MONOTONIC`, or `CLOCK_REALTIME` with that flag); the bit set is ignored |
| `FUTEX_WAKE`, `FUTEX_WAKE_BITSET` | wake up to N waiters on the word; the number woken. The first one woken runs at once, before the caller, unless another processor idles and takes it |
| `FUTEX_REQUEUE` | wake N, move up to M others to a second word |
| `FUTEX_CMP_REQUEUE` | the same, if the word still holds a given value (the two requeues serve musl's condition variables) |
| anything else | `-ENOSYS` |

Waiters are kept in a table of 256 entries, keyed by process and address.
Without `FUTEX_PRIVATE_FLAG`, a word in memory shared between processes
(`MAP_SHARED`) is known by its place in the machine's memory too: a wake in
one process finds who waits in another, which is how `sem_open`'s
semaphores, `PTHREAD_PROCESS_SHARED` locks and Python's `multiprocessing`
work (since 2026-12-30, mynos-7wqy.54). Private memory never has that
second key: after a fork, parent and child have one copy of a page until
one of them writes. When pagerd takes a shared file's page back, whoever
waits on it is woken, and looks again: the page may come back elsewhere. A
waiter sleeps on its private semaphore (appendix A.6),
with a timer if it has a timeout, which is rounded up to whole
milliseconds. One subtlety took a bug to find: a waiter whose timer has
already woken it must not be woken again by a `FUTEX_WAKE` before it
runs, or its private semaphore is left at 1 and its next blocking call
returns at once. A wake therefore signals a timed waiter only if it can
still take it off the timer queue.

A woken thread runs **before the thread that woke it** (when no other
processor idles to take it): the waker stays ready, in its place in the
round. Until 2026-11-25 the waker went on to the end of its time slice,
up to 10 ms; Linux's scheduler instead lets a thread that has slept
preempt the one that woke it. OCaml 5's domains showed the difference:
at each minor collection, the domain that needs it wakes the others
(or, for a domain blocked in `Domain.join`, its backup thread), and
later spins waiting for the one it woke to finish. On one processor a
program whose second domain allocated was 6.6 times slower than now
(mynos-c6a).

**The end of a thread.** `exit` (1) ends the calling thread. If its
`clear_child_tid` word is set (by `CLONE_CHILD_CLEARTID` or
`set_tid_address`), the kernel writes 0 there and wakes every futex
waiter on it: that is how `pthread_join` learns that the thread ended.
If it was the last thread, the whole process ends. `exit_group` (252)
ends the process at once; musl's `exit` uses it.

**Processors.** On the i386, threads take turns on the single CPU,
under the round robin of appendix A.5. On x86-64 they run in parallel on
up to four processors (appendix A.4); the kernel stays one call at a
time (a big lock).

## D.8 Signals

The kernel has no signals for Linux's calls: `rt_sigaction`,
`rt_sigprocmask` and `sigaltstack` succeed and change nothing (runtimes
make them as they start), and `kill` and `tkill` work only on oneself: the
process ends as the signal's default action would.

Signals are `libmynos`'s (`mynos-lib/src/signals.c`, since December 2026),
over two native calls. `signal` (46) sends one, 1 to 31. `signals` (48) is
for who handles them: a process says which it handles and which it ignores,
gets a semaphore, and a thread of its own waits there, as a driver waits
for its IRQ; the kernel sets a bit and does a `V`, and the thread asks which
signal came and from whom. For the others the kernel does what the signal
does by default (15.3).

A handler set with `sigaction` or `signal` runs in that thread, while the
program's others go on: not in the middle of one of them, as on Linux. It
may call any function, shares data with the program as threads do, and must
not `longjmp` out. But while the main thread waits (in `poll`, `select`,
`epoll_wait`, `nanosleep`, `pause`, or in a read of the console that Ctrl-C
ends) it runs the handler itself, and there the handler may jump out, as a
shell's does at its prompt. `raise`, and `kill` of oneself, run it in the caller.
What waits in `poll`, `select`, `epoll_wait` or `nanosleep` gets `EINTR`
once a handler has run, and so does a read of the console that Ctrl-C ends;
other calls go on. The process's mask is its main thread's. `sigwait`,
`sigtimedwait` and `signalfd` take the signals that are blocked; `alarm`,
`setitimer(ITIMER_REAL)` and `timer_create` send theirs from a thread.

What a thread does wrong (`SIGSEGV`, `SIGBUS`, `SIGILL`, `SIGFPE`,
`SIGTRAP`) runs its handler there and then, in that thread, with Linux's
`siginfo_t` and `ucontext_t`: it may change the registers, or `siglongjmp`
out (`mynos-lib/src/faults.c`, over native call 51, which hands the program
a record of the registers). After a `sigaltstack` these handlers run on that
stack, SA_ONSTACK or not. A fault within the handler ends the program.

Not there: `pthread_cancel`.
A program linked with an older `libmynos` handles none, as before.

## D.9 Known limits

- The calls are a subset, and some are partial: `mmap` gives anonymous
  memory only (libmynos maps a file through the external pager, B.14;
  a static binary of another libc cannot), the i386 runs any readable page. The CPU time is
  sampled at each tick, not measured, and is all user time.
  The gaps are collected in mynos-51c.
- `execve`, pipes, `dup2`,
  sockets, `select`, `poll`, `epoll`, file locks and signals between
  programs are `libmynos`'s (14.2), before the kernel is asked: the kernel
  itself answers `-ENOSYS` to a program of another libc.
- Links, dates and permissions on ext2 and in `/tmp` only (E.9; of FAT, the
  date); `..` after a symbolic link is taken by the text; `readdir` does not give `.` and `..`.
- `pthread_cancel` fails (`ESRCH`).
- The kernel's own file calls ignore their path: on a system without
  file services every `open` and `stat` finds module 1.
- The arguments and the environment take 256 KB at most, together.
- Futexes: 256 waiters in all; no priority inheritance or robust lists.
- The clocks tick at 1000 Hz: no time is finer than 1 ms, and a sleep
  lasts what it asked plus up to a tick. The tick counter has 32 bits:
  the clocks since boot wrap after 49.7 days.
- On the i386, threads share one processor; on x86-64 the kernel is one
  call at a time (a big lock): two threads that call the kernel often
  take turns.
