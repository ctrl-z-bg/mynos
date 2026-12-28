# 14. C Programs and OCaml Programs

MyNOS runs two kinds of programs. A **C program** is a static Linux
executable for the i386, built with musl and with `libmynos`, the C
library of MyNOS. An **OCaml program** is a bytecode file, executed by
`ocamlrun`, which is itself such a C program. Both are ordinary
processes: the kernel starts them the same way, they reach files, the
console and the services through the same library, and `sh` runs either
by name. This chapter tells how to write, build, install and run each
kind. How the pieces work inside is in the appendices: the Linux
interface in appendix D, the OCaml runtime in appendix F, the build in
appendix H.

## 14.1 What a program is made of

```
   C program                         OCaml program
   ─────────                         ─────────────
   your code                         your code (bytecode)
       │                                 │  Mynos, Fs, Ipc... (mynos.cma)
       │                                 │  Stdlib, Unix, Thread
       │                                 ▼
       │                             ocamlrun: the bytecode interpreter,
       │                               a C program like the one at left
       ▼                                 ▼
   libmynos ──── IPC ────► services: files, console, registry, ...
       │   (mynos-lib: files, stdio, the native calls)
   musl  (malloc, strings, stdio, pthreads, maths)
       │
       ▼
   int 0x80: Linux calls          int 0x90: MyNOS's native calls
   (memory, threads, time)        (IPC, ports, semaphores, spawn)
                     MyNOS kernel
```

Everything in the left column is linked into one static file, loaded by
the kernel at `0x40000000`. `libmynos` is linked **before** musl, so its
`open`, `read`, `write` and the other file functions replace musl's at
link time (appendix D.4): a call to `open("/home/user/a.txt")` is an IPC
request to the file service, written by a library inside the program.
The OCaml runtime gets the same functions, so the standard library's
`open_in` reaches the same services.

## 14.2 What a C program can use

| Area | What there is | Where it comes from |
|---|---|---|
| The C library | strings, `malloc` (on `mmap`), `printf`, maths, `time`, `getenv` | musl, unchanged |
| stdio | `fopen`, `fprintf`, `fgets`, `fseek`, `fclose`, `stdin`, `stdout` | musl, with its five I/O functions and `fopen` taken from `libmynos` (`mynos-lib/src/stdio.c`) |
| Files | `open`, `read`, `write`, `lseek`, `close`, `stat`, `fstat`, `lstat`, `unlink`, `rename`, `link`, `symlink`, `readlink`, `chmod`, `chown`, `utimensat`, `mkdir`, `rmdir`, `opendir`, `readdir`, `rewinddir`, `closedir`, `chdir`, `getcwd`; `mmap`, `msync`, `munmap` of a file (read-only, `MAP_SHARED`, `MAP_PRIVATE`); `ftruncate`, `remove`, `tmpfile` | `libmynos` (`fileio.c`), over the file services (chapter 18) and the external pager (B.14) |
| Descriptors | `dup`, `dup2`, `dup3`, `pipe`, `pipe2`, `eventfd`, `poll`, `select`; locks: `fcntl` (`F_SETLK`, `F_OFD_SETLK`), `flock` | `libmynos`; pipes are tmpfs's, locks the file's service's (E.7) |
| Signals | `sigaction`, `signal`, `sigprocmask`, `kill`, `raise`, `sigwait`, `signalfd`, `pause`, `alarm`, `setitimer`, `timer_create` | `libmynos` (`signals.c`; D.8) |
| Waiting | `epoll` (over `poll`: no faster), `timerfd` | `libmynos` (`event.c`) |
| Local sockets | `socketpair`, `AF_UNIX` (`SOCK_STREAM`, `SOCK_SEQPACKET`), `mkfifo` | `libmynos` (`socket.c`), over tmpfs's pipes |
| Contexts | `getcontext`, `setcontext`, `makecontext`, `swapcontext` | `libmynos` (`ucontext.c`) |
| The terminal | `tcgetattr`, `tcsetattr`, the window size (`ioctl`) | `libmynos`'s `ioctl`, over the console service |
| The network | BSD sockets: `socket`, `connect`, `bind`, `listen`, `accept`, `send`, `recv`, `sendto`, `recvfrom`, `getaddrinfo` (IPv4, TCP and UDP) | `libmynos` (`socket.c`), over the network service (below) |
| Threads | `pthread_create`, mutexes, condition variables | musl, on the kernel's `clone` and `futex` (chapter 15) |
| Processes | `mynos_spawn`, `posix_spawn`, `popen`, `system`, `waitpid`, `mynos_kill`, `fork`, `getpid` | `mynos.h`, `libmynos` (`posix_spawn.c`) and the kernel (chapter 15) |
| IPC | ports, channels, messages, the registry, semaphores | `mynos.h`, `mynos_registry.h` (chapter 16) |
| Typed IPC | the wire format: writer, reader, replies | `mynos_wire.h` |
| Time | `mynos_sleep`, `nanosleep`, `clock_gettime`: 1 ms ticks | the kernel |
| The log | `mynos_log(fmt, ...)`: a line on the log port (COM2) | `libmynos` |

`execve` and its kin are there (15.1), though `posix_spawn` costs less.
So are handlers for `SIGSEGV` and the other
signals of the processor, with `sigaltstack` (D.8). What is not there: a directory as a descriptor
(`openat` and its kin know `AT_FDCWD` and whole paths). Links, owners,
permissions and dates are kept where the file system has them (E.7, E.9: ext2 and
tmpfs all, FAT the date and whether a file may be written): elsewhere
`chmod`, `chown` and `utime` do nothing and `link` and `symlink` fail
(`EPERM`). Permissions and owners are enforced on an ext2 system disk; `access`
answers as `open` does, and `getpwnam`, `getgrgid` and their kin ask userd. A symbolic link is followed by
`libmynos`, not by the service; `..` after one is taken by the text
(`a/link/..` is `a`), unlike on Unix. `/dev` has `null`, `zero`, `full`, `random`,
`urandom`, `tty`, `stdin`, `stdout`, `stderr` and `fd/N`, for programs
that open them: no directory shows them. `tools/posix-gaps.py` lists
musl's functions whose Linux calls MyNOS does not have
(`doc/decisions/posix.md`).
Appendix D.3 lists every Linux call the kernel answers.

**Sockets** are `libmynos`'s too (`mynos-lib/src/socket.c`): each call
becomes the `net/1` request of chapter 19 (`connect` is `Connect`,
`recv` is `Recv`, `SO_RCVTIMEO` is `Set_timeout`, `getaddrinfo` is
`Resolve`), on a channel of its own, so one thread may wait in `recv`
while another sends; netd's errors become `errno` values. IPv4, TCP and
UDP; OCaml's `Unix` sockets reach the same code. `poll` and `select`
wait on sockets (`net/1`'s `Poll`, which netd answers when one is
ready), the console (console/1's `Ready`) and files (always ready);
`O_NONBLOCK` makes a call that would wait fail with `EAGAIN`, but
`connect` still waits. On the console it is one flag for descriptors 0, 1
and 2 and `/dev/tty`, and a program started does not get it.
`shutdown(SHUT_WR)` is a half close: the peer
gets the end after the data sent, and reads go on until its own end. No
TLS (`Connect_tls` is not a socket call). After `fork` the child has its
parent's sockets too (net/1's `Take`): one is closed when each has closed
it. A connection still being made stays the parent's.

The headers are in `mynos-lib/include`:

| Header | What it declares |
|---|---|
| `mynos.h` | the native calls: IPC, ports, semaphores, threads, sleeping, processes, the console mode, the log; the error codes `MYNOS_ERR_*` |
| `mynos_registry.h` | registry/1, and `mynos_registryRegister`, `mynos_registryLookUp`, `mynos_registryList` (included by `mynos.h`) |
| `mynos_wire.h` | the wire format of typed IPC, for C services and clients |
| `mynos_fs.h` | fs/1: the file services' requests and errors |
| `mynos_console.h` | console/1: the console's requests and mode bits |

Native calls return a non-negative result, or a negative error:

| Code | Name | Usually means |
|---|---|---|
| −1 | `MYNOS_ERR_FULL` | a table or a queue is full; no memory |
| −2 | `MYNOS_ERR_BUSY` | someone else holds it (a port being listened on) |
| −3 | `MYNOS_ERR_INVALID` | no such object, a bad argument, a name not found |
| −4 | `MYNOS_ERR_DENY` | not yours, or a privilege you lack |
| −5 | `MYNOS_ERR_BROKEN` | the other end has gone |
| −6 | `MYNOS_ERR_EXPIRED` | a timeout passed |
| −7 | `MYNOS_ERR_INTR` | a signal ended a receive that allowed it (its channel freed) |

## 14.3 Building a C program

A C program is built in the `dev` container (appendix H.1), with the
compiler and flags of `mynos.mk`. A Makefile for a program kept outside
the tree, with the repository at `/mynos` as the container mounts it:

```make
# a C program for MyNOS, outside the tree
MYNOS = /mynos
include $(MYNOS)/mynos.mk

CC      = $(MYNOS_CC)
CFLAGS  = -Wall -O2 -I$(MYNOS)/mynos-lib/include
LDFLAGS = -L$(MYNOS)/mynos-lib/lib -lmynos $(MYNOS_LDFLAGS)

hello: hello.o
	$(CC) hello.o -o hello $(LDFLAGS)

clean:
	rm -f hello hello.o
```

and a program that uses both the C library and a native call:

```c
/* hello.c: a C program for MyNOS */
#include <stdio.h>
#include <unistd.h>
#include <mynos.h>

int main(int argc, char ** argv)
{
  mynos_stats_t st;
  int i;

  mynos_stats(&st);
  printf("hello from pid %d, parent %d\n", getpid(), getppid());
  printf("%u processes, %u threads, %u KB free\n",
         st.numProcesses, st.numThreads, st.freeppages * 4);
  for (i = 1; i < argc; i++)
    printf("argument %d: %s\n", i, argv[i]);
  mynos_log("hello: %d arguments", argc - 1);
  return 0;
}
```

```
$ tools/in-container.sh dev make -C path/to/hello
musl-gcc -Wall -O2 -I/mynos/mynos-lib/include   -c -o hello.o hello.c
musl-gcc hello.o -o hello -L/mynos/mynos-lib/lib -lmynos -static
  -Wl,-Ttext-segment=0x40000000 -Wl,-z,noseparate-code -Wl,--build-id=none
  -Wl,-u,__stdio_read -Wl,-u,__stdio_write -Wl,-u,__stdout_write
  -Wl,-u,__stdio_seek -Wl,-u,__stdio_close
```

(`tools/in-container.sh` mounts only the repository: a program kept
elsewhere is built with `podman run` and a second `-v`, or copied under
the tree.) Each part of the link line has a reason:

- `-lmynos` before the C library, which `musl-gcc` adds last: the linker
  takes `open`, `read`, `write`... from the first archive that has them.
- `-static` and `-Ttext-segment=0x40000000`: one image, where the kernel
  loads every program (appendix H.3).
- The five `-u` options make the linker take musl's internal stdio
  functions from `libmynos` (appendix D.4). Without them a program links
  and runs, but its `printf` writes with musl's own system call: the
  output reaches the text screen even in a terminal window, and is not
  redirected by `sh`. The container's environment sets `MYNOS_LDFLAGS`
  too, **without** these options; `mynos.mk` appends them. Link through
  `mynos.mk`, not with the environment's value alone.

A program in the tree is built the same way: `tests/stdio/Makefile`
and `tests/abi/Makefile` are short examples, with `../../` for `/mynos`.

## 14.4 Building an OCaml program

An OCaml program is compiled to bytecode with the build machine's
`ocamlc` (OCaml 5.5.2, in the container). A program that uses only the
standard library needs nothing more:

```
$ ocamlc -o domains.byte domains.ml
```

A program that uses the MyNOS library (`Mynos`, `Fs`, `Ipc`, `Console`,
and the other modules of appendix F.8) names the library, where its
interfaces are, and MyNOS's list of primitives:

```
$ ocamlc -use-prims /mynos/mynos-runtime/primitives -I /mynos/mynos-lib/ocaml \
         mynos.cma -o hello.byte hello.ml
```

```ocaml
(* hello.ml: an OCaml program for MyNOS *)
let () =
  let st = Mynos.stats () in
  Printf.printf "hello from pid %d, parent %d\n" (Mynos.getpid ()) st.Mynos.ppid;
  Printf.printf "%d processes, up for %.2f s\n" st.Mynos.processes (Mynos.uptime ());
  Array.iteri (fun i a -> if i > 0 then Printf.printf "argument %d: %s\n" i a) Sys.argv
```

Without `-use-prims` the link fails: `ocamlc` checks the program's
primitives against the standard runtime's list, which has no
`caml_mynos_getpid` (appendix F.3). A program and the runtime that runs
it must agree on that list; after a primitive is added to the runtime,
rebuild both.

A program with threads adds the compiler's `unix.cma` and `threads.cma`,
and `-noautolink`, since the static runtime cannot load the shared
libraries those archives would ask for (appendix F.6):

```
$ ocamlc -use-prims /mynos/mynos-runtime/primitives -I /mynos/mynos-lib/ocaml \
         -I +unix -I +threads -noautolink \
         mynos.cma unix.cma threads.cma -o prog.byte prog.ml
```

`Unix` alone (for `Unix.read` on a descriptor, `Unix.sleepf`,
`Unix.gettimeofday`) takes `-I +unix -noautolink unix.cma`. Domains,
`Mutex`, `Condition`, `Atomic` and effects are in the standard library.
Two other libraries have their C parts in the runtime too (appendix
F.6):

- `Str`, regular expressions: `-I +str -noautolink str.cma`;
- `Num`, numbers of any size: `-I /mynos/third_party/num nums.cma`.

## 14.5 Compiling inside MyNOS

The compiler is on the RAM disk, with the standard library, `unix.cma`,
`threads.cma`, `str.cma`, `nums.cma`, `graphics.cma` (section 20.6),
`mynos.cma` and its interfaces, and `primitives`, all at
the root (appendix F.9). At `sh`:

```
mynos:/home/user$ ocamlc -use-prims /lib/ocaml/primitives mynos.cma -o /home/user/hi.byte /home/user/hello.ml
mynos:/home/user$ /home/user/hi.byte x y
hello from pid 21, parent 13
11 processes, up for 106.02 s
argument 1: x
argument 2: y
```

No `-I` is needed: `sh` starts programs with `OCAMLLIB=/lib/ocaml`, and the
library's interfaces are in the same flat directory. Threads compile
the same way, without `-I +unix` (`unix.cma` is at the root too):

```
mynos:/home/user$ ocamlc -use-prims /lib/ocaml/primitives mynos.cma unix.cma threads.cma \
           -noautolink -o /home/user/th.byte /home/user/othreads.ml && /home/user/th.byte
```

In the toplevel (`ocaml`), `compile "/home/user/hello.ml";;` does the first
command and writes `/home/user/hello.byte`. The compiler is slow on an
emulated processor: count tens of seconds. There is no C compiler inside
MyNOS; C programs are built outside, in the container.

## 14.6 Putting a program on the disk

A program runs from any file service. Where to put it:

| Where | Seen as | How it gets there |
|---|---|---|
| the disk image `system/disk.img` (FAT32) | `/home/user/...`; it stays | from the host, with QEMU stopped: `mcopy` |
| `/usr/local/bin` | a command, by name | the same; `sh`'s `PATH` is `/usr/local/bin:/bin:/sbin` |
| the RAM disk | `/NAME`, read-only | in the tree: add it to `FILES` in `system/Makefile` |
| `/tmp` | `/tmp/NAME`, until shutdown | from inside: `cp`, the compiler, `fetch -o` |

From the host, with the mtools of the container:

```
$ tools/in-container.sh dev mcopy -i system/disk.img hello ::/local/bin/hello
$ tools/in-container.sh dev mcopy -i system/disk.img hello.byte ::/local/bin/
```

The image must not be in use: QEMU and mtools would each write the FAT
without knowing of the other. From inside a running system, `fetch -o
/usr/local/bin/hello http://10.0.2.2:8000/hello` copies a file from a web
server on the host (QEMU's user network makes the host `10.0.2.2`;
chapter 19).

## 14.7 Running a program

At `sh`, a program is named by its path, or by its name if it is in
`PATH`; `NAME` also finds `NAME.byte`. `sh` reads the first four bytes
of the file: an ELF image is started as it is, anything else is taken
for bytecode and started as `ocamlrun FILE ARGS...` (`sh/sh.ml`,
`run_program`):

```
mynos:/home/user$ /home/user/hello a b
hello from pid 19, parent 13
11 processes, 27 threads, 194444 KB free
argument 1: a
argument 2: b
mynos:/home/user$ echo $?
0
```

`$?` is the exit code, or 128 plus the signal for a program that was
ended from outside (130 after Ctrl-C, 137 after `kill`). An OCaml program that ends with an uncaught
exception prints it and exits with code 2. In the toplevel,
`run "/home/user/hello.byte" ["a"; "b"];;` starts a program and returns its
`Mynos.status`.

**As a boot module.** For a test, or a program that needs no file
system, the program can be given to the kernel directly: every ELF
module is started as a process at boot, with the arguments written after
its name (appendix H.6). Bytecode is the module after `ocamlrun`:

```
$ tools/run-qemu.sh mynos-runtime/ocamlrun hello.byte services/registry/registry \
      "hello one two" -- -display none -serial null -serial file:hello.log
```

The kernel keeps at most 255 characters of a module's command line,
path included, and says so at boot when it cuts one
(`mynos-core/kernel/main.c`, `MODULE_CMDLINE`): give modules short
paths. The output of every process, and `mynos_log`'s lines, are in
`hello.log`, the second serial port.

**A program's first output.** The first time a C program writes to
standard output, `libmynos` asks the registry for the console service
(to choose line buffering, with `ioctl`). In the full system it is
there. In a boot without `consoled` the library waits up to about a
second for it to register, then goes on: a minimal test program pays
that second once.

> **THE MyNOS FACTOR — The C library is the client.**
> On Unix, `open` is a system call and the file system is in the kernel.
> In MyNOS, `open` is a function of `libmynos`, inside the program, that
> writes an fs/1 request and sends it to a service it found by name.
> The C program, `ocamlrun`, `sh` and the toplevel reach files, the
> console and the services in exactly the same way, and the kernel knows
> nothing of any of them. To give C programs a new kind of file, nothing
> in the kernel changes: a library function and a service do.

## 14.8 Known limits

- No C compiler inside MyNOS; no shared libraries; every C program is
  static and carries its own copy of musl and `libmynos`.
- A C program built without `mynos.mk`'s `-u` options gets musl's own
  stdio output (14.3).
- Bytecode linked against one `primitives` list needs a runtime with all
  of its names (appendix F.11).
- A boot module's command line is cut at 255 characters (14.7).
