# Decision: Wine on MyNOS

- **Issues:** mynos-m3mx (the epic), mynos-m3mx.1 (phase 0)
- **Date:** 2026-12-24
- **Status:** proposed to the owner (2026-12-24), not accepted. Nothing
  built yet: the figures below come from reading MyNOS's sources and what
  Wine is known to ask of Linux. Phase 0 checks them before any weeks of
  work go in.

## The question

The owner wants Windows programs on MyNOS, after QEMU and QEmacs. Wine is
not an emulator. It runs Windows code on the real processor and turns
Windows's calls into the host's. So it asks more of its host than any
port so far: specific addresses, faults with their registers, a server
process that is given file descriptors, threads stopped from outside, and
a display driver. What does MyNOS already have, what is missing, and in
what order should the gaps be closed?

## What Wine asks, and what MyNOS has (read 2026-12-24)

| Wine needs | MyNOS | Where |
|---|---|---|
| Unix part as shared libraries (`ntdll.so`, `win32u.so`, a `.so` for each driver), `dlopen`, `dladdr` | musl's loader started by `ld-mynos`; `dlopen` | loader.md, posix.md phase 3 |
| musl as its libc | Alpine packages Wine on musl | — |
| Faults (`SIGSEGV`, `SIGILL`, `SIGFPE`, `SIGTRAP`, `SIGBUS`) handled on the faulting thread with a `ucontext` it may change (Windows exceptions, SEH, write watches, guard pages) | yes, since 2026-12-23, XSAVE included | signals.md, "Synchronous signals" |
| `sigaltstack` | yes (the five run there) | signals.md |
| Threads with their own stacks, futexes | musl's pthreads, `clone`, `futex` | x86_64/calls.c |
| **GS's base for each thread** (64-bit Windows code finds its TEB at `%gs`), `ARCH_SET_GS` | **no**: only `ARCH_SET_FS`; a process's GS base is 0, the kernel's `swapgs` | x86_64/calls.c, percpu.h |
| `mmap` at fixed addresses, large `PROT_NONE` reservations, `mprotect` | regions in the kernel, Linux's calls translated by libmynos (V8 uses them) | address-space-regions.md |
| `KUSER_SHARED_DATA` at 0x7FFE0000 | above 1 GB: free | x86-64.md |
| **The low gigabyte** (32-bit programs' image at 0x00400000, DLLs at 0x10000000 and up, often with no relocations) | **the kernel's**: processes start at 1 GB | x86-64.md, paging.h |
| `MAP_SHARED` across processes, `memfd` (wineserver's shared session memory) | pagerd, coherent | posix.md phase 2 |
| `fork`, `execve`, `posix_spawn` (wineserver, `start.exe`, child processes) | yes | exec.md, posix.md 10 |
| `AF_UNIX` stream sockets (the server's socket) | pipes with a name | posix.md 9 |
| **Descriptors passed by `sendmsg`/`recvmsg` (`SCM_RIGHTS`)**: each thread's request and reply pipes go to wineserver this way, and every handle that is a file comes back this way | **no** (socket.c says so) | posix.md 9 |
| **A signal to a given thread, run on that thread with its context** (`SIGUSR1`: `SuspendThread`, `GetThreadContext` of another thread, .NET's garbage collector; `SIGQUIT`: `TerminateThread`) | **no**: asynchronous signals run on libmynos's signal thread | signals.md, "As implemented" |
| Sockets, `poll`/`epoll`, `eventfd`, `timerfd` | yes | posix.md 11, qemu.md 3 |
| A display: `winex11.drv` (X11), `winewayland.drv`, `winemac.drv` | **none of them**: no X server, no Wayland | — |
| FreeType, dlopened by `win32u` for TrueType text | **not ported** (Ariadne has its own) | third_party |
| Sound: `winealsa`/`winepulse`/`wineoss` | none of them; soundd's ring (QEMU's backend is the model) | sound.md |
| `/proc/self/exe` (to find itself), `/proc/cpuinfo` | `readlink` gives ENOENT | x86_64/calls.c |
| A 32-bit code segment and an LDT entry for `%fs` (32-bit programs in WoW64 mode, Wine 11's default) | **no** | gdt.c |
| x86 instructions | x86-64 and i386 only. AArch64 would need an x86 emulator inside Wine (FEX): left out | — |

There are four real gaps for 64-bit programs: GS, `SCM_RIGHTS`, signals to
a given thread, and a display. 32-bit programs add two kernel ones: the
low gigabyte and 32-bit segments.

## Choices proposed

### 1. Wine 11.0, x86-64 only, 64-bit Windows programs first

Wine 11.0 has been the stable release since 2026-01-13: phase 0 takes its
latest 11.0.x. Its new WoW64 is complete there: one 64-bit Unix side runs
32-bit programs too, with no 32-bit Unix libraries, which suits a
64-bit-only port. The i386 and AArch64 MyNOS are left out (choice 8).

### 2. Built as QEMU is: a native package, in a container on aleforce2

Wine's Windows half (its PE DLLs) needs a cross compiler for Windows,
llvm-mingw or mingw-w64, on the build host. Its Unix half uses MyNOS's
dynamic toolchain. `ports/wine` gets `build.sh`, `inside.sh` and
`patches` like `ports/qemu`. The package is large: the stripped PE DLLs
alone are well over 100 MB. Phase 0 measures it. If it is too big, a
smaller set of DLLs goes first.

### 3. What is missing goes into libmynos and the services, not into Wine's patch

As with QEMU, the patch to Wine leaves out only what MyNOS will never have
(inotify, `/proc` reads, the X11 and Wayland drivers in the build).
Whatever other programs could use is built into MyNOS itself:

- **`SCM_RIGHTS`** over fs/1's and net/1's `share`/`take` (posix.md 7).
  Today only a child can take what its parent shared. Here the token goes
  in the message, and whoever reads it from the socket takes it. The
  service then has to be told which process may take it, not "the
  child". Work in libmynos and in each file service. The kernel is not
  involved.
- **`/proc/self/exe`**: the path the program was started from, which
  `execve` already knows. Or a patch, if that is all it is for.

### 4. In the kernel: GS's base for each thread (x86-64)

`ARCH_SET_GS` and `ARCH_GET_GS`, a `gs_base` beside `fs_base` in the
thread's record. The user's value is the one `swapgs` hides in
`MSR_KERNEL_GS_BASE`, so the switch between threads saves it and loads
the next thread's. Some tens of lines in one architecture. It is
mechanism, which is what the kernel is for.

### 5. A signal to a given thread: the kernel's frame of signals.md phase 2

`SuspendThread` from another thread needs the target interrupted *where it
is*, with its registers. libmynos's signal thread cannot do that. The
fault record of call 51 already does it for a thread's own faults. The
proposal: a native call that makes another thread of the same process
enter the program's address with such a record, as if it had faulted, and
`tgkill` of the signals that program handles goes through it. That is the
"jump out of a program that computes" signals.md left undone, so dash
gains too. Proposed for phase 2, after 64-bit console programs run
without it. Many programs never suspend a thread.

### 6. A display driver of MyNOS's own: `winemynos.drv`

On display/1, as QEMU's display is, so no X server is ported. Two steps:

- **A virtual desktop first.** Wine's `explorer /desktop` puts every
  Windows window inside one MyNOS window. The driver then only gives
  `win32u` a surface (its own DIB engine draws), shows what changed, and
  passes keys and the pointer in. Hundreds of lines, not thousands.
- **Then a MyNOS window for each Windows window**, if the owner wants it:
  moving, resizing, focus and the clipboard go through compd/gui. That
  is `winemac.drv`'s or `winewayland.drv`'s size.

No OpenGL and no Vulkan: MyNOS has neither. Direct3D programs are out
until it does.

### 7. FreeType ported, then sound on soundd

FreeType goes in `third_party` (plain C), so that `win32u` can draw
TrueType text. Liberation and DejaVu are already there for Wine's font
substitutes. Then a `winemynos` audio driver on soundd's ring, after
QEMU's.

### 8. 32-bit Windows programs: a question for the owner

Most old Windows software is 32-bit, and much of it is linked at
0x00400000 with no relocations. On MyNOS that address is the kernel's
gigabyte. Running those programs takes two kernel changes on x86-64:

- the kernel out of the low gigabyte (to the top half, where Linux puts
  it), which moves every architecture's idea of where a program starts;
- a 32-bit code segment in the GDT and an LDT entry (`modify_ldt`) for
  the 32-bit TEB at `%fs`.

The first is the largest change in this document, and it is not Wine's
alone to decide. Proposed: not now. Phase 3 brings the measure (how many
of the programs the owner wants are 32-bit and not relocatable) and the
plan. 32-bit programs that *are* relocatable might run above 1 GB with
the segment change alone; phase 3 tries that first.

## The phases

0. **Prototype, measure (days, not weeks).** Build Wine 11.0.x for MyNOS
   x86-64 with the null display driver, patching only what is needed to
   link. List the Linux calls its `.so` files reach that MyNOS does not
   answer (`tools/posix-gaps.py`, extended to shared objects). Run
   `wine64 wineboot` and `wine64 cmd /c echo hello` with GS stubbed by a
   patch, and write down where they stop. Measure the package's size.
   Report before going further.
1. **64-bit console programs.** GS in the kernel (4), `SCM_RIGHTS` (3),
   `/proc/self/exe`. Goal: `cmd`, `reg`, a 64-bit `hello.exe` built with
   mingw, `wineboot` making a prefix. Checks in the test suite.
2. **Windows on the screen.** FreeType, `winemynos.drv` as a virtual
   desktop, keyboard and pointer: `notepad`, `winemine`, a small Win32
   program of our own. Signals to a given thread (5).
3. **What next is decided then:** 32-bit programs (8), a window for each
   Windows window (6), sound (7), the network through ws2_32.

## Left out

- AArch64 and the i386 MyNOS. On AArch64 Wine can run ARM64 Windows
  programs natively, and x86 ones only through FEX: a separate decision.
- OpenGL, Vulkan, Direct3D.
- `ntsync` (Linux's driver for Windows synchronization): wineserver does
  the same without it, just more slowly.
- Programs that make system calls directly or load kernel drivers (some
  DRM and anti-cheat software).
