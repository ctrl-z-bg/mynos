# Decision: Wine on MyNOS

- **Issues:** mynos-m3mx (the epic), mynos-m3mx.1 (phase 0)
- **Date:** 2026-12-24
- **Status:** proposed to the owner (2026-12-24); phase 0 started on the
  owner's word (2026-12-26: "it's about time we start on porting wine! As
  a package") and done the same day: Wine builds and starts, no Windows
  program runs yet. The table below was written from reading the sources
  before anything was built; "Phase 0 results", at the end, is what a
  build and a MyNOS showed.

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

**Changed 2026-12-26, after phase 0** (the owner: "We should start using
pkgsrc for this kind of things"): Wine is to come from pkgsrc
(`emulators/wine`, doc/decisions/pkgsrc.md), not from a recipe of
MyNOS's own; `ports/wine` stays as phase 0's record and the way to try
MyNOS's fixes until then (mynos-m3mx.8). pkgsrc's package is Wine 9.0
(PKGREVISION 21), without mingw, and brings what `ports/wine` left out:
FreeType, X11 (winex11.drv on Xmynos, a display before winemynos.drv),
OpenAL, mpg123. It needs pkgsrc with MyNOS's shared libraries (Wine's
Unix half is `.so` files that `wine` loads: mynos-7wqy.39) and pkg
installing pkgsrc's archives (mynos-7wqy.37). What phase 0 found in
MyNOS (mynos-m3mx.2 to .6) is the same whichever way Wine is built.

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

**Done 2026-12-27 (mynos-m3mx.5), on the owner's word.** `gs_base` in the
x86-64 thread's record, copied for a new thread and a fork's child (as
Linux), 0 after `execve`; the switch writes `MSR_KERNEL_GS_BASE` only when
the two threads' differ, so nothing changes for programs that never set it.
An address outside a program's space is refused (EPERM), for `ARCH_SET_FS`
too, which until then wrote any value in the register: one not canonical
made `wrmsr` fault in the kernel. tests/smp/gsbase: 12 threads on 4
processors, each with its block at GS, 300,000 reads each.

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
QEMU's (done as `winesoundd.drv`, 11.0nb2, below: `winemynos.drv` stays
the name of choice 6's display driver).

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

**Decided (the owner, 2026-12-27): the kernel moves to the higher half**
on x86-64 and AArch64, as Linux has it (its image at
`0xFFFFFFFF80000000`, `-mcmodel=kernel`): the whole low half becomes the
programs', from 64 KB up. Of three ways it was the one chosen, and judged
the better design on its own, not only Wine's:

- *moving the kernel*: a change of our own layout, once; Wine unpatched;
- *a relocation layer* (two page tables for a process that asks, switched
  at every entry, as Linux's 4G/4G split and KPTI): the kernel stays, the
  entry path and every access to user memory learn the other table;
- *patching Wine* (32-bit segments based at 1 GB, every pointer across
  WoW64's thunks shifted): thousands of thunks, kept up with each release.

The first count (mynos-m3mx.10): the low gigabyte is not an identity map;
the main knot is `mem/`'s kernel pages numbered from 0 in 32 bits, shared
with the i386; so both 64-bit architectures move together. Existing
programs and packages need no rebuild: they are linked at 1 GB, the
kernel's calls stay, and a program's memory stays from 1 GB unless it asks
for lower. After 64-bit programs run.

**The segments (the owner, 2026-12-31, mynos-m3mx.31): Wine's macOS way.**
Wine's Linux path wants Linux's GDT order (a 32-bit code segment at
0x23), `set_thread_area` through `int 0x80` and three TLS entries per
thread in the GDT. Its macOS path puts the 32-bit code segment and each
thread's TEB segment in the process's LDT, through one call. Chosen: the
LDT (`modify_ldt`, 154, `arch/x86_64/ldt.c`), with FS kept per thread;
MyNOS's GDT and entry path stay. Done in 11.0nb3, below.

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

## Phase 0 results (2026-12-26, mynos-m3mx.1)

**What was built.** `ports/wine` (build.sh, inside.sh, one patch to
`configure`, package, README) builds Wine 11.0 in the mynos-dosbox
container, about 10 minutes on 12 processors of aleforce2: Wine's tools
for the build host, then the Unix half with musl's gcc as dynamic programs
and libraries (`--host=x86_64-mynos-linux-musl`, MyNOS's libc named as
their interpreter), then the PE half with llvm-mingw 20261215. The patch:
for that host no preloader (a static program of raw Linux calls: ntdll
reserves its areas itself, as on macOS before the preloader) and `-pie` for
`wine` and `wineserver` (ld-mynos starts only position-independent
programs). Everything else is configure's options: no X11, Wayland,
FreeType, sound, GnuTLS, Vulkan, OpenGL, inotify, unwind.

**Size.** 203 MB installed: 187 MB of PE files (757 DLLs and programs,
already without debug information), 4.8 MB of Unix half (25 `.so`, `wine`
12 KB, `wineserver` 0.7 MB), 11 MB of `share` (NLS tables, wine.inf).
Compressed (gzip, as the packages are): 65 MB. The headers and import
libraries (`make install` puts 101 MB of them) are left out: they are for
building with winegcc.

**What the libc gives.** Every function the 27 Unix files import is in
`libc.mynos.2.so` (`nm -D`, all but the toolchain's weak
`__register_frame_info` and its kin). Of those functions, the ones whose
Linux call MyNOS answers with ENOSYS (`tools/posix-gaps.py`, crossed with
the imports): the `*xattr` family (Wine keeps DOS attributes there, and
does without), `process_vm_readv`/`writev` and `ptrace` (wineserver's
`ReadProcessMemory` of another process, the debugger), `sched_setaffinity`,
`sched_getcpu`, `mlock`, `posix_fallocate`, `posix_fadvise`,
`clock_getres` (2026-12-29: the *xattr family, `clock_getres`,
`posix_fadvise` and `posix_fallocate` are libmynos's now; the others stay
ENOSYS, mynos-m3mx.6). Raw `syscall()`s in Wine's Unix code: `futex`, `gettid`,
`tgkill`, `tkill` are in the kernel's table; `membarrier`, `userfaultfd`
(write watches) and `utimensat` are not; `arch_prctl` answers ARCH_SET_FS
only.

**What a MyNOS x86-64 did** (KVM; the stage on a FAT disk in
/usr/local/pkg/wine; `WINEPREFIX` in /tmp, where tmpfs has the symbolic
links Wine makes, `dosdevices/c:` and `z:`):

1. `wineserver --version` and `wine --version` print 11.0: ld-mynos starts
   both, `wine` loads `ntdll.so` with `dlopen` (by `argv[0]`: /proc/self/exe
   is not followed).
2. `wine wineboot` creates the prefix (`drive_c`, `dosdevices`) and starts
   wineserver.
3. **wineserver dies** in its start (`init_directories`, then
   `init_registry`): each time at the first instruction of a function on a
   page of its code not run before (`push %rbx` of `create_atom_table`
   reported as an access at 0x1), as if the page read zeros. Not Wine's:
   the same page read as data first (a print of its bytes) runs; the file
   mapped by hand reads right page by page; small programs with the same
   steps (a shared mapping of a /tmp file, code on pages run late, a fork)
   do not show it. Left for MyNOS (mynos-m3mx.3). With every page of the
   program read once at its start (a constructor, for the trial only),
   wineserver runs. **Found and fixed 2026-12-27**: pagerd's, not the
   page's. wineserver goes to the background (it forks, its first process
   ends at once); pagerd had not been told that the child has the
   regions ld-mynos made (libmynos knew only its own mappings, and a
   child's word may come after its parent ended), let them go with the
   parent, and gave their tokens to the shared memory the child mapped
   next, whose zeros the child's code then got. The parent now tells
   pagerd in its fork (pager.md, D); tests/dyn's orphan.
4. **The client dies** in `init_thread_pipe`: `sigaltstack()` of
   `libc.mynos.2.so` faults in any dynamic program, a five-line one too
   (its libmynos thread-local variable, `__tls_get_addr` gives NULL;
   static programs, where signals.md's tests use it, were not tried here)
   (mynos-m3mx.2).
5. With that call left out (trial only), **the protocol works**: the
   client passes its request and reply pipes to wineserver with
   `SCM_RIGHTS` (mynos-7wqy.19's), `init_first_thread` answers, the server
   passes back a section's descriptor. The next stop: `mmap` of that
   descriptor at its fixed address (KUSER_SHARED_DATA, 0x7FFE0000) fails:
   libmynos maps a file by its path, and a descriptor received with
   `SCM_RIGHTS` has none (EINVAL). Wine maps every section this way, the
   PE images too (mynos-m3mx.4).
6. Not reached: the first PE instruction, which reads the TEB at `%gs`.
   GS's base for each thread (choice 4) is still the first kernel need
   (mynos-m3mx.5). For the trial the Unix half was given the TEB in a
   thread-local variable; it is not in the port.

Wine's 64-bit address reservations (0x10000-0x68000000 and two higher
areas, by `MAP_FIXED_NOREPLACE`, halving what is refused) work on MyNOS:
33,857 `mmap` calls in 3 ms, the program's memory untouched, new
allocations above 0x68000000.

**What phase 1 needs, in order:** the two MyNOS defects (3, 4); `mmap` of a
received descriptor (5); GS's base (6); then `wineboot` again. The minor
calls above are for later (mynos-m3mx.6), and so is the package's check
for dynamic programs (mynos-m3mx.7).

## Windows on the screen: X11 first (2026-12-28, mynos-m3mx.23)

**Decided by the owner:** Wine's own X11 driver (`winex11.drv`) on Xmynos
first, rather than choice 6's driver of MyNOS's own. Xmynos is there
(ports/xserver: each X window a MyNOS window, the clipboard both ways),
and so are X's client libraries (ports/xlibs) and FreeType (pkgsrc's
freetype2): building Wine with them was days of work, not weeks.
`winemynos.drv` stays possible as a speedup, and may never be needed
(mynos-m3mx.24).

**What changed:** ports/wine builds with `--with-x` against ports/xlibs's
headers and libraries and with FreeType from MyNOS's pkgsrc packages; its
RPATH adds /usr/local/pkg/xlibs/lib and /usr/local/lib, where MyNOS's
loader looks for what Wine loads by name (libfreetype.so.6,
libXrender.so.1). The build machine's tools have FreeType too: with it on
MyNOS's side, Wine makes its bitmap fonts with `sfnt2fon`.

**Results** (ports/wine/check-x11.sh, x86-64 under KVM): `wineboot`'s
window ("The Wine configuration is being updated") and then `notepad` are
MyNOS windows, with their titles in the top bar; notepad's menus, status
bar and text are drawn with Wine's fonts; keys typed in MyNOS reach it
("Hello from MyNOS", Ln 1, Col 17). It took the signals of mynos-m3mx.13
and the alternate stack of mynos-m3mx.21 (a thread suspended in a wait).

**What is missing, seen there:**
- the first `wineboot` takes over two minutes (the prefix: a registry of
  thousands of keys, written through wineserver);
- 32-bit programs: `wineboot` cannot start `syswow64\rundll32.exe`
  (mynos-m3mx.10 and the segments it needs; done in 11.0nb3, below);
- the X extensions Wine loads when they are there (Xrandr, XInput, Xcursor,
  Xfixes, Xcomposite, Xinerama, Xxf86vm): ports/xlibs has none of them, so
  no mode changes, X's own cursor, no raw input;
- fontconfig: only Wine's own fonts (MyNOS's since 11.0nb1, below);
- the package: Wine's dynamic programs (mynos-m3mx.7), and how a native
  package depends on a pkgsrc one (freetype2).

## From pkgsrc (2026-12-30, mynos-m3mx.8)

**Done:** Wine is built by pkgsrc: `ports/pkgsrc/pkgs/emulators/wine-mynos`,
a package of MyNOS's own copied into pkgsrc's tree (as `devel/sdl2-compat`),
Wine 11.0, `wine-11.0.tgz`. pkgsrc's `emulators/wine` was not taken: it is
9.0, builds its Windows half with the host's compiler, and cannot
cross-build (no Wine tools for the build machine). Its Makefile is
`ports/wine`'s build in pkgsrc's form: Wine's tools for the build machine
first, with `NATIVE_CC` and pkgsrc's own FreeType (a `TOOL_DEPENDS`); the
Unix half with MyNOS's compiler; the PE half with llvm-mingw, a second
distfile; `patches/patch-configure` is `ports/wine`'s patch, keyed on
`wine_mynos=yes` (pkgsrc names the host `x86_64-pc-linux-musl`).

**What it changes:** X's libraries and FreeType are pkgsrc's (libX11,
libXext, libXrender, freetype2: already published for Emacs), and the
package depends on them (`@pkgdep`): `pkg install wine` installs them
with it. That ends two of the package's problems above: how a native
package names a pkgsrc one, and the native package's check of dynamic
programs (mynos-m3mx.7: pkgsrc's archives do not go through
`pkg-build-native.sh`). The files are `ports/wine`'s, the same 928 (192 MB
in `lib`, 12 MB in `share`), in `/usr/local`: `/usr/local/bin/wine` (a link
to the loader) and `wineserver`. The X server stays MyNOS's package
xserver, which a pkgsrc package cannot name: the README says it.

**Results** (`PKGSRC=DIR ports/wine/check-x11.sh`, x86-64 under KVM, the
18 archives of the build as a repository on the disk): `pkg install wine`
ends 0, installing Wine with libXrender, libX11, libXext, freetype2 and
what they need; `wineboot` makes `/home/user/.wine`; notepad's window is
there 90 s after the script started (with Wine's Mono and Gecko off, its
dialog no longer in the way) and takes the keys ("Hello from MyNOS").

**Building:** `bmake package` in `emulators/wine-mynos` (doc/guides/pkgsrc.md),
4 min 19 s on 16 processors once its dependencies are there.
`ports/wine` stays as phase 0's record.

**Published** (2026-12-31, the owner's word): `emulators/wine-mynos` in
`ports/pkgsrc/set` (build-set.sh leaves it out for the i386 and AArch64,
its ONLY_FOR_PLATFORM), wine 11.0 in the release pkgsrc-2.1 and
index-2.1.json (mynos-packages 9f1dce8), alone: the X libraries it needs
were published already for SDL, VICE and Emacs, at the versions it was
built with. Its SOURCES.txt section names Wine's and llvm-mingw's
tarballs (URLs, SHA512) and MyNOS's ports/pkgsrc at ebcb309f.

**11.0nb1** (2026-12-31, mynos-m3mx.34, the owner's word): what a user
meets first.

- *Fonts.* Without fontconfig Wine 11 reads a Unix folder only on macOS and
  Android: 14 families, Tahoma for whatever was asked. Now it reads
  `/share/fonts` as Android's `/system/fonts` (WINE_MYNOS): Liberation and
  DejaVu, 72 families. Wine's own lists, which go by the font's family,
  gave Liberation Sans for Arial, Times New Roman and Courier New alike, as
  a program that asks by name only; `wine.inf` now names Liberation Sans,
  Serif and Mono for them (HKCU\Software\Wine\Fonts\Replacements: used
  only where no font of that name is there). No fontconfig, no package more.
- *No X.* Wine's error was "The graphics driver is missing. Check your
  build!": it tries mac, x11, wayland, and the last missing one's error
  stays. Only X11's driver is tried now, and its error says
  `No X server: start one (Xmynos :0 &), then export DISPLAY=:0 (package
  xserver)` (79 characters at most). Console programs run without X.
- *The X server with it.* pkg finds a package's `depends` by name over the
  whole index, of any kind; `ports/pkgsrc/needs` adds MyNOS's own packages
  to a pkgsrc package's entry: wine needs xserver.
- *Checks* (`check-x11.sh`, PKGSRC, the X server from its package): with
  11.0, Tahoma for all four faces and the wrong error; with 11.0nb1,
  `pkg install wine` installs xserver first, Liberation Sans, Serif and
  Mono (fixed pitch) and DejaVu Sans, notepad's window and text as before;
  `NODISPLAY=1`: `wine cmd` prints, `wine notepad` gives the new error
  (the first explorer of a new prefix still says "The explorer process
  failed to start.", before it has written the error).

**11.0nb2** (2026-12-31, mynos-m3mx.35): sound. Wine was silent (built
without ALSA, PulseAudio, OSS: mmdevapi found no driver; waveOut 0
devices). Now a driver of MyNOS's own, `winesoundd.drv`
(`ports/pkgsrc/pkgs/emulators/wine-mynos/files/winesoundd.drv/mynos.c`,
copied into Wine's tree by the Makefile; `patch-configure` builds it,
`patch-dlls_mmdevapi_main.c` makes it mmdevapi's only one). A Unix half
only, as winepulse's, on libc.mynos.2.so's soundd client (`mynos_sound.h`'s
ring, declared in the file: pkgsrc's tree has no MyNOS headers; the
structure is the library's ABI, as SDL's and QEMU's binaries have it). No
change to soundd or sound/1.
- *Playing:* wineoss's model (the program's buffer, a timer each 10 ms),
  the timer moving frames into soundd's ring, converted to its format
  (stereo, 16-bit, the stream's own rate: soundd resamples; 8/16/24/32-bit
  and float, up to 8 channels mixed down by their speakers, normalized; the
  program's volumes applied), keeping 100 ms there (soundd takes up to 46
  ms at a time). From an empty ring 200 ms first, then the call that wakes
  soundd's card: QEMU's virtio card, starting, takes five periods of 23 ms
  at once (with 100 ms there: 16 ms of silence, the first sound after boot
  only). The position is soundd's (the frames played), asked without the
  stream's lock, as wineserver's event is set: the timer feeds the ring
  whatever those answers wait for. Stop pauses the stream, Reset opens a
  new one. Mix format: float stereo, 48000 Hz.
- *Recording:* a recording of soundd's, begun at Start, read by a thread of
  the driver's (its signals blocked: not a Wine thread), one program at a
  time.
- *Not there:* MIDI (no synthesizer: no devices, mmdevapi's MIDI load
  refused so no thread waits on it), the aux mixer, WoW64's thunks (with
  32-bit programs, mynos-m3mx.31: 11.0nb3).
- *Checks* (`ports/wine/check-sound.sh`, PKGSRC; `tests/sound.c`,
  `tests/tones.py`): with 11.0nb1 no device, nothing on the card; with
  11.0nb2 "MyNOS sound" and "MyNOS microphone", waveOut 440 Hz, WASAPI 660
  (its position 2.000 s for 2.000 s written), 5.1 880 on the front left
  (heard left only), DirectSound 990, in order on the card's recording,
  and the test microphone's 440 Hz recorded through waveIn, on virtio, HDA
  and SB16 cards; at the console and under X (`X=1`).
- *Left open* (mynos-m3mx.36): now and then a Wine program's thread is not
  run for 0.2 to 1.7 s (a 9 ms sleep, a wineserver call, even work in
  memory), while soundd goes on: a gap in its sound. Not the driver's (its
  warnings, `WINEDEBUG=warn+soundd`, say which step waited).

**11.0nb3** (2026-12-31, mynos-m3mx.31): 32-bit programs, WoW64. The
kernel's part first, on next (df1a9256): a process's LDT (`modify_ldt`),
FS, DS, ES per thread, faults in 32-bit code handed to 64-bit code with
the 32-bit FS in the record (JOURNAL-next). Wine's:
- *Build:* `--enable-archs=i386,x86_64` (llvm-mingw's i686): 747 i386 PE
  DLLs beside x86_64's, one Unix half; 125 MB packed (66 before).
- *Patch* (`patch-dlls_ntdll_unix_signal__x86__64.c`, `WINE_MYNOS`): the
  macOS path, `cs32_sel` and each thread's `fs` in the LDT through
  `ldt_alloc_entry`, `fs32_sel` 0; `modify_ldt` as a plain syscall 154.
  And: the Unix side's own TLS kept for a WoW64 thread (`pthread_teb`,
  recorded only with `fs32_sel` on Linux): without it a 32-bit process
  died before its first DLL, libc's TLS read through the 32-bit TEB.
- *Sound:* WoW64's thunks in `winesoundd.drv` (wineoss's, the refusals
  answered in 32-bit structures).
- No `min_mynos`: MyNOS is installed nowhere yet; packages assume next's
  kernel for the coming weeks (the owner).
- *Checks:* `check-sound.sh WOW64=1`: `tests/hello32.c` (its TEB read
  through %fs, 8 threads, RaiseException and a division by zero caught by
  a vectored handler), 32-bit waveOut 550 Hz and DirectSound 770 Hz clean
  on the card, after the 64-bit tones; `check-x11.sh APP=` the 32-bit
  notepad, its window on Xmynos, typed into; Cave Story (Studio Pixel's
  freeware, 2004), its title and first scene drawn (DirectDraw, Wine's
  renderer without OpenGL), its music on the card the whole run, held keys
  (`HOLD`) starting a game.
- *Not there:* display mode changes (Xmynos's RandR has one mode: a game
  asking 640x480 stays that size in a corner), MIDI, Direct3D.

**11.0nb4** (2027-01-01, mynos-rawl.17): OpenGL and Direct3D, through
the mesa package (26.3.3-2), which the package now depends on.
- *Build:* `--with-opengl`, pkgsrc's MesaLib buildlink pointing at
  graphics/mynos-mesa; `CROSSCFLAGS="-g -O2 -DWINE_MYNOS"`, so that the
  Windows side's patches compile too (without it the CSMT default below
  compiled to nothing).
- *Patches* (`WINE_MYNOS`): winex11's `use_egl` FALSE (Wine would try
  EGL on X first; mesa's EGL has no X platform); GLX asked through
  VirtualGL's own `XQueryExtension`, found by `dlsym` on Wine's libGL
  handle (Wine's call is libX11's, and Xmynos has no GLX: VirtualGL says
  it is there), which also gives the GLX opcode; the GL extension string
  copied (`strdup`): Wine kept a pointer into a context it destroyed, and
  `ChoosePixelFormat` then found no format (found with a debug build);
  wined3d's command thread (CSMT) off by default: a frame's hand-over
  between two threads takes so long on MyNOS that Direct3D 9 drew 0-1
  frames a second with it, 42 without (mynos-5xe5 for the hand-over).
- *mesa 26.3.3-2* (`ports/mesa`): VirtualGL finds `dlopen` by
  `RTLD_DEFAULT` when `RTLD_NEXT` finds nothing (a libGL that was itself
  `dlopen`ed); `libOpenGL`'s functions asked of libEGL by its handle
  (Wine's win32u loads libEGL before libGL); VirtualGL's own
  `glXCreateContextAttribsARB` under EGL (its optional one was a bad
  pointer, and wined3d hung).
- *Checks* (`tests/gl.c`, `check-x11.sh GL=1`, `GL=32`): a WGL triangle
  and a Direct3D 9 one, each read back, in QEMU with KVM on the processor:
  WGL 54-59 frames a second, 64-bit and 32-bit; Direct3D 9 about 81 (the
  CSMT default and libmynos's stdio buffers both in). With 11.0nb3 no
  pixel format, and `Direct3DCreate9` failed. Cave Story again, with its
  music (DirectDraw, now through OpenGL).
- *The pauses of mynos-m3mx.36:* two causes. Whole-VM pauses are the
  host's (seen only while aleforce2 was busy, at the same second its own
  vmstat skipped). Wine's own: wineserver's first registry save writes
  `system.reg`, 3.1 MB, through musl's stdio with fdopen's 1 KB buffer,
  3100 writes on ext2, 730 ms in which no program's call was answered.
  libmynos now gives any stdio FILE on a regular file a 16 KB buffer
  (next 73721866): 86 ms (`tests/wsstall.c`, `tests/writecost.c`).
- *Not there:* Vulkan, CSMT, display mode changes, MIDI.

**11.0nb5** (2027-01-02, mynos-5xe5): wined3d's command thread (CSMT) on,
as Wine has it: `patch-dlls_wined3d_wined3d__main.c` gone. Its 0-1 frames
a second were not the hand-over between the threads but libmynos's
`getrusage`: Wine's `NtYieldExecution` asks for `RUSAGE_THREAD` before and
after each `sched_yield`, and the answer came from procstat, which counts
the pages in memory through every page table of the process, under the
kernel's lock (about 2 ms in Wine's space); wined3d's thread yields in a
loop waiting for its command thread, and every other one waited for the
lock. `RUSAGE_THREAD` is now the thread's own time alone (next c62490e7,
`tests/smp/rusage`). Measured with the registry's `csmt` at 1 on 11.0nb4,
the value that is now the default: Direct3D 9, 1 frame a second before,
24-32 after, 30-31 with CSMT off, on a PC in QEMU with KVM (softpipe,
`tests/gl.c`: a triangle, nothing for the program's own thread to do
meanwhile, so nothing for CSMT to win either).

## X's extensions (2026-12-30, mynos-m3mx.25)

Wine's X11 driver loads an extension's library by name when configure
found it, and goes without otherwise. Xmynos already answers four that
Wine uses: RandR (one mode, its window's size), XInput 2 (the server's
own), XFIXES and Render's ARGB cursors (handed to displayd as the
window's pointer). What was missing were the client libraries, so the
package now builds with pkgsrc's libXrandr, libXi, libXcursor and
libXfixes, which become its dependencies too:
- display modes and the monitor's size from RandR;
- raw and relative pointer events (XInput 2; XInput 1 for tablets);
- Windows' colour cursors (Xcursor);
- clipboard owner changes (XFIXES).

The Makefile stops the build if configure misses any of them, since
configure only notes a missing one.

Left out, each with its reason:
- **XF86VidMode:** only Xorg's own server answers it, and it is Wine's
  fallback when RandR is missing.
- **Xinerama:** Xmynos is one screen, and the server's Xinerama is off
  unless it is started with `+xinerama`.
- **Xcomposite:** Wine uses it for OpenGL's child windows, which this
  build has not.

No change to Xmynos. Its RandR has only one mode, so a program asking for
another (a game at 640x480) is refused; that would be Xmynos's work, with
displayd's scaling.

**Checked** (`PKGSRC=DIR ports/wine/check-x11.sh`, with Wine's traces
for these extensions in notepad's log; the old package and the new one
on the same MyNOS):
- **Old package:** "XRandR support not compiled in".
- **New package:** "Found XRandR 1.6", "XInput2 2.2 available", "xfixes
  succesully initialized", and no "Xcursor failed to load"; notepad's
  window took the keys as before, and its errors were the same four.

Build 5 min 33 s, with the four libraries; the package is 23 kB larger.

## Speed: the first wineboot (2026-12-28, mynos-m3mx.26)

The first `wineboot` took 113 s (console, x86-64 under KVM, 4
processors), the processors 26% busy: fatfs and tmpfs about 50 s of CPU
each, wineserver 11 s. Measured, not guessed (pagerd's budget was a first
suspect: 256 MB, no swap, the same time): a Windows benchmark of Wine's
calls, the recorder (appendix G) in the middle of wineboot, `/proc`'s
times.

- **One wineserver round trip took 920 us** (Linux: about 10). wineserver
  waits with epoll on a pipe of each of its clients' threads, and
  libmynos's `poll` asked tmpfs `ready` of each pipe in turn (about 50
  each time it served a request), napping 1 to 8 ms between looks. Now
  fs/1's `wait` (27): all of a poll's pipes in one request, which also
  waits in tmpfs until one is ready (the receive's timeout gives up), one
  request a wake-up; tmpfs asks each process's liveness once a request,
  and looks at the waits only after something changed a pipe.
- **fatfs scanned its whole FAT at each `space`** (16 ms on a 768 MB
  disk), which Wine asks at many files it opens. Now the free clusters are
  counted once and kept.

After: wineboot 45 s; a round trip 200-350 us; registry open, query and
close 3.8 to 0.8 ms; free space on Z: 23 to 2 ms; `CreateFile` on Z: 14.5
to 2.1 ms. What is left: tmpfs is the bottleneck now (28 s of CPU in 45 s):
`list` looks at every file of the prefix (1.4 ms; Wine's case-insensitive
search for a name not found), `stat` about 70 us, and a server call is
still about ten tmpfs requests in OCaml bytecode.
