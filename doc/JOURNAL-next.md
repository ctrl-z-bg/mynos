# MyNOS — Engineering Journal of the next branch

The diary of the work done on the branch `next` only (version 2: the
x86-64 and AArch64 ports, several processors, virtio, the Raspberry
Pis, the USB...), in the same form as `doc/JOURNAL.md`: symptom,
diagnosis, cause, fix, lesson; newest entries at the bottom.

Which journal: `doc/JOURNAL.md` is the one `main` and `next` share
(kernel, services, system libraries, toolchain: what is found on
`main` comes here with its merges, and is left as it is on `next`);
`doc/JOURNAL-apps.md` (from `main`) has the applications' (`packages/`
and their libraries); this file has what is found while working on
`next`. It begins where `next` left `main` (2026-11-24, the virtio
work).

---




## 2026-12-25 — An ext2 disk not clean after an orderly power-off (mynos-8byl.4)

- **Symptom:** a stick made with `EXT2=1`, started, turned off with
  `shutdown`: at the next start "it was not left clean: checked in 0.1 s,
  nothing wrong". The images of a Pi and of a PC both.
- **Cause:** ext2fs says that the disk is clean two quiet seconds after the
  last write, and a `shutdown` typed in the shell comes right after the shell
  wrote its history. Also, init asked the drives to write their caches before
  the file services' last writes, not after.
- **Fix:** init lists the root of each disk when the power is about to go:
  for ext2fs that is the end, written and clean. Then the drives' caches, 10 s
  at most.
- **Checked:** `tests/ext2/system.py` turns the machine off just after it wrote
  a file, and looks at the superblock from Linux.
- **Images tried:** the Pi's card in QEMU's Raspberry Pi 3; the PC's stick
  over USB, with a BIOS and with UEFI. Not on real machines.

## 2026-12-25 — The whole suite on an ext2 disk, and what it found (mynos-8byl.4)

- **Done:** `EXT2DISK=1` gives the suite's machines an ext2 system disk where
  they have a FAT one. The first run: 15 checks of some 575 wrong on the PCs,
  18 on AArch64.
- **The tests' own:** the name `fatfs` written in them; `ETC/Secrets/x`
  expected refused, where on ext2 it is a file that is not there; a FAT
  partition's type on an ext2 volume (the Pi 3's card); recordings that filled
  a 16 MB image, which on ext2 has 1 MB of inode tables. The last one said only
  "trace measure" wrong: the suite now keeps `trace`'s own errors, and the
  second run said "No space left on device".
- **Ours, nettools:** the disk was shared and mounted by the name `fatfs`: an
  ext2 disk could be exported, but never came at `/net/NAME/disk`. 1.15, not
  published.
- **Ours, fatfs:** a partition that the table calls FAT and that is not (never
  formatted, or something else) ended it with `Division_by_zero`, and init
  started it again, five times. It says so now, and ends without a disk.
- **Speed:** `tools/bench-disk.py`; ext2 faster in seven things of nine, slower
  in listing a folder and in an `fsync` a file (the table in
  doc/decisions/ext2-system-disk.md). FAT's `stat` in a folder of 400 files
  takes 18 ms each: it walks the folder's names every time.
- **Lesson:** a check that only looks for a good line should keep the bad one
  too.

## 2026-12-25 — An ext2 disk image without mounting it, and mtools' commands on it (mynos-8byl.4)

- **Wanted:** the suite on an ext2 disk. It makes and reads its disks with
  mtools, in some sixty places, and mtools knows FAT only.
- **Done:** `tools/ext2-disk.py`. `make IMG MB [FROM]` makes a volume labelled
  MYNOS with the folders of a MyNOS disk, from a folder (modes and links kept)
  or from a FAT image's files. Called by the name `mcopy`, `mmd`, `mtype`,
  `mdir`, `mdel`, `mdeltree` or `fsck.fat` it does the same on an ext2 image,
  and gives any other image to the program itself: with its links first in
  PATH a script written for FAT works on both. It uses `mke2fs -d` and
  `debugfs`: nothing mounted, no root.
- **Beware:** `debugfs` always ends with 0. What it says on stderr is the only
  sign of a failure: the tool ends with 1 when there is anything there.

## 2026-11-24 — dmaAlloc zeroed its own page table

**Symptom.** In the suite's virtio boot (256 MB, a disk, a network card,
a keyboard, a tablet, a GPU) `displayd` was killed when the graphical
session started: "invalid memory access at 0x42401000". The same boot
without the disk and the card, or by hand with 512 MB, worked.

**Diagnosis.** The address was one page past a 4 MB boundary, in the
3 MB frame buffer `displayd` had just asked `dmaAlloc` for. Its first
4 MB were fine; the next page table was not.

**Cause.** `__OS_allocDma` chose a run of free physical pages first,
then reserved the linear pages with `__OS_askPagesFrom`, which makes the
page tables the range needs and takes their pages from the same free
pool: one page table landed inside the run. The run was then mapped and
zeroed, and the zeroing wiped that page table. Whether it happened
depended on what the other drivers had taken before.

**Fix.** The linear pages, and their page tables, first; the physical
run after.

**Lesson.** When a function takes two resources from the same pool, the
one taken first must not be counted as free by the search for the
second: order them so that the search sees the pool as it will be.

## 2026-11-24 — A key became a mouse event

**Symptom.** After the virtio tablet was added to `displayd`, no key
reached a window of the graphical session: the Terminal, `edit`, the
keys test, all silent. The mouse worked; the text console too.

**Diagnosis.** By halves: the old `consoled` with the new `displayd`
failed, the new `consoled` with the old `displayd` worked.

**Cause.** The virtio tablet's code defined Linux's event types as
macros, `#define EV_KEY 1`, after `displayd`'s own `enum { EV_KEY,
EV_MOUSE, ... }` of the events it posts to windows. From that line on,
every key was posted as kind 1: a mouse event.

**Fix.** The virtio constants are `VEV_*`, in `displayd` and in
`consoled`.

**Lesson.** A macro defined late silently overrides a name declared
early, with no warning; constants taken from another vocabulary (Linux's
input events) get a prefix of their own.

## 2026-11-25 — x86-64: the graphical session without text

**Symptom.** On x86-64 the graphical session came up with windows,
buttons and the logo, but not a letter: every label empty. The font
file read fine from the toplevel, and `Gfx.text t 0 0 "hi" 0` answered
0 cells.

**Diagnosis.** `Gfx.text` has an optional limit of cells, `?max`, whose
default is `max_int / 2`. The stub `caml_gfx_text` read it with
`int max = Long_val(vmax)`.

**Cause.** On the i386 `max_int / 2` is 2^29, which fits an `int`. At 64
bits it is 2^61: truncated to 32 bits it is −1, and the loop
`cells < max` never ran.

**Fix.** The stub reads the limit as a `long` and clamps it to
`0x7FFFFFFF`.

**Lesson.** OCaml's `int` follows the word; C's `int` does not. A stub
that narrows `Long_val` to `int` is safe only for values bounded by
something real (a pixel, a length), not for "no limit" defaults built on
`max_int`.

## 2026-11-25 — Two test binaries in git

**Symptom.** At 64 bits the FPU test did not start ("module is not a
valid MyNOS program") and the stdio test was killed by a general
protection fault, though both had been rebuilt.

**Diagnosis.** In `build/x86_64/tree`, `tests/fpu/fpu.o` was a 64-bit
object and `tests/fpu/fpu` a 32-bit program. `git ls-files` listed
`tests/fpu/fpu` and `tests/stdio/stdio`.

**Cause.** Both binaries had been committed with the sources
(ee0aa74). The copy of the tracked files made them newer than their
objects, so make did not link them again: the i386 programs ran on the
x86-64 kernel.

**Fix.** Out of git, into `.gitignore` next to their sources.

**Lesson.** A build product in git is invisible on one architecture and
wrong on the next. Look for ELF files among the tracked ones when a
second toolchain arrives.

## 2026-11-25 — x86-64: every network request four seconds late

**Symptom.** On x86-64 `ask` took 14 s where the i386 took 2 to 8, the
network test needed 124 s against 22, and in the suite the keyboard-
driven boot fell behind the keys typed into it. Alone, the system was as
fast as the i386 at everything tried: files, the console, `spawn`, the
toplevel.

**Diagnosis.** Timing one command at a time on both architectures, with
the network on: `fetch` from the host 3.3 s on the i386, 7.5 s on
x86-64; `llm` 2.6 s against 7.2. A constant of about four seconds per
connection. `netd`'s main loop sleeps in `pthread_cond_timedwait` (at
most 100 ms) and is woken by the card's interrupt thread.

**Cause.** `_linux_syscall_futex_time64` took its fourth argument, the
pointer to the timeout, as `uint32_t`. On x86-64 a program's stack is
above 4 GB: the pointer was cut, the kernel found it outside the
program's memory and answered `-EFAULT` at once. Every timed wait
returned immediately, and `netd`'s loop spun, taking the processor from
the other threads until each tick. Without a network card `netd` ends at
boot, which is why the system looked as fast when tried alone.

**Fix.** `vaddr_t arg4` in both futex entries. The other Linux and
native calls x86-64 uses were checked for 32-bit parameters: all are
values, not addresses. After it, `fetch` and `llm` take the i386's time.

**Lesson.** A parameter typed `uint32_t` that holds an address is a
64-bit bug waiting; and a fast system "alone" may only mean that the
spinning service did not start. Measure with the same devices the slow
case had.

## 2026-11-25 — The disk under KVM: not the driver's loop

**Symptom.** With KVM, copying 1.5 MB to `/disk` and reading it twice
took 11.5 s, and `ata` used 98% of the processor; with the processor
emulated (TCG) it took 2.55 s.

**Diagnosis.** `ata` waits for each sector by reading the status port in
a loop; under KVM every port access leaves the virtual machine. The
guess: the loop. The driver was changed to wait for the controller's
interrupt (IRQ 14) instead. Nothing changed under KVM (11.6 s, `ata`
95%), and under TCG it became 15% slower (2.94 s against 2.55, twice):
waking a process at each interrupt costs more than a few status reads
when the emulated disk answers at once. The same workload on the virtio
disk (`VIRTIO=1`, `vblkd`, DMA): 0.20 s under KVM.

**Cause.** QEMU's emulation of the IDE disk in PIO mode: each sector
moves through the data port, and under KVM each transfer is an exit to
QEMU's emulation. The driver's waiting was a small part of it.

**Fix.** None to `ata`: the interrupts were taken out again. A disk that
must be fast under KVM is the virtio one (or an IDE driver with
bus-master DMA); the issue for it is in beads.

**Lesson.** Measure the alternative before the fix: the virtio disk,
tried first, would have said in one run that the cost was the device's
emulation, not the loop.

## 2026-11-25 — x86-64: the terminal shows no output (an empty auxiliary vector)

**Symptom.** On x86-64 the Terminal window showed sh's prompt and what
was typed, but nothing a program wrote: not sh's banner, not `echo`'s
line, not `cat`'s file; a stray block at the start of each such line.

**Diagnosis.** The terminal received the text (a log of each Write) and
drew the rows (`Gfx.text` returned their cells), and displayd accepted
the damage. A small program then showed it: a window filled from a
second domain (or a Thread) stayed red on x86-64, green on the i386;
the domain read back red right after its own `Gfx.fill`, while a direct
`Bigarray.set` worked. `Gfx.fill` from any thread but the first drew
nothing: `clip_on`, a `__thread` variable meant to start at 0, read
-26000, and its neighbours held a return address in musl's `__clone`
and the domain's start function: the top of the new thread's stack. The
terminal draws programs' output from its service domain, and the
prompt from its main thread: hence one seen, the other not.

**Cause.** The kernel gave every program an empty auxiliary vector (on
both architectures). Without `AT_PHDR` musl finds no `PT_TLS`, takes
the TLS block as empty, and gives each new thread a TLS area of nothing:
its `__thread` variables lie on its stack's top, where `pthread_create`
writes its start arguments and `__clone` pushes a return address. On the
i386 the offsets happened to miss what mattered.

**Fix.** The kernel builds a real auxiliary vector on both
architectures: `AT_PHDR` (the program's headers in memory, inside the
loaded segment that holds them), `AT_PHENT`, `AT_PHNUM`, `AT_PAGESZ`,
`AT_ENTRY`, and `AT_RANDOM` (16 bytes from the kernel's generator: musl's
stack canary had none). `tests/abi` checks that a new thread's TLS
starts at zero and that the vector is there.

**Lesson.** "It works" on one architecture can be luck in the layout:
a libc's startup contract (here the auxiliary vector) is part of the
ABI, and an empty one fails silently.

## 2026-11-25 — SMP: what one processor had been hiding

**Symptom.** With the other processors started and the big kernel lock
in place, the x86-64 suite at four processors failed 21 checks: programs
killed by "invalid memory access" in musl's `free`, the graphical
session gone, the abi test failing one run in three, a lost write in the
new `tests/smp`, once a kernel panic (general protection) reading the
current thread right after a semaphore wait.

**Diagnosis and causes**, one at a time, each run several times in
parallel QEMUs:
1. *A fault resolved by another processor.* Two threads of a process
   fault on the same page; the big lock serialises the handlers, and the
   second finds the page already allocated (or copied): present and
   writable. The handler knew only "not allocated, not copy-on-write":
   the process was killed. On one processor the faulting thread is the
   only one that can retry.
2. *Fresh pages zeroed after being mapped.* `__allocateOnUse` set the
   entry, then zeroed the page through the user's address: a thread on
   another processor wrote into it in between, and the zeroing erased it
   (`tests/smp`: a lost increment).
3. *`fork` flushed only its own TLB*, after marking the parent's pages
   copy-on-write: a processor running another of the parent's threads
   kept writable translations, and wrote into the page now shared with
   the child. The shootdown also missed the direct map.
4. *A thread of a dead process going on.* Processor A kills a process
   while B, running one of its threads, waits for the big lock to enter
   a call: when B gets it, it runs the call for a process that no longer
   exists. The panic was its trace. Fixed at a call's start and at the
   way back to a process (not at the entry: an interrupt's handler must
   run, for its EOI).
5. *`reapZombies` checked "busy" by a process-table slot*, which may
   already be free or reused: now by the pid of each processor's thread.
6. *A test that assumed one processor* (`abi`: the connector freed its
   channel before the listener had looked at it), and the user-space
   malloc lock's `bts` without `lock`.

**Fix.** Each as above; the page-fault handler returns when the access
is allowed now (after flushing its own TLB entry); fresh pages are
zeroed through the kernel's window before the entry is set; `fork`
shoots down the address space; `smp_leave_if_dead` schedules away. The
suite passes at four processors; `tests/smp` covers 1-3.

**Lesson.** On one processor "the kernel runs one at a time" also meant
"no user code runs while the kernel works": the big lock keeps only the
first. Anything the kernel does to a process's memory in two steps
(map, then fill) is now visible half-done; and anything decided before
waiting for the lock may be false after it.

## 2026-11-25 — AArch64: three things a PC had been hiding

**Symptom.** The first AArch64 kernel (a) panicked in the physical page
finder, "KERNEL ERROR IN __find_first_free_physical_page"; (b) received
no modules from QEMU; (c) once programs ran, hung: the big kernel lock
held for ever after `ocamlrun`'s first sleep.

**Causes.**
- (a) `char` is unsigned on AArch64, signed on x86. The bitmap's bytes
  are `byte_t` (a `char`): `~byte` of a full byte is 0 when it is -1, and
  0xFFFFFF00 when it is 255, so a full byte looked like one with room.
  The kernel's C, and MyNOS's user-space C, were written where `char` is
  signed: both are built with `-fsigned-char` on AArch64.
- (b) QEMU passes `-initrd` and `-append` to Linux images only (its
  bootloader stub writes them into the device tree's `/chosen`); an ELF
  kernel gets neither. The modules now come as one archive that QEMU puts
  at 64 MB into RAM (`-device loader`), carrying the kernel's command line
  too (`tools/mkmodules.py`, `arch/aarch64/dtb.c`).
- (c) The thread's FP and SIMD state is 528 bytes (32 Q registers, FPCR,
  FPSR), stored at the first 16-byte boundary inside a 528-byte area: up
  to 15 bytes past it, over `kdepth`, the thread's big-lock depth. The
  idle thread came back with depth 0, `kernel_exit` never released the
  lock, and the next entry spun on it. Found by recording the lock's
  taker (an `svc #0x90` of `mynos_sleep`) and printing switches whose
  depths were not 1. The area is 16 bytes larger on AArch64.

**Lesson.** A port finds assumptions, not only missing code: the sign of
`char`, a bootloader's contract, a buffer sized for one instruction set's
save format.

## 2026-11-25 — AArch64: from OCaml's hello to the shell

**Symptoms and causes**, in the order met:
- *init.byte "has not the right magic number"*: ocamlrun found no file
  system, memrofs could not register. The registry had opened its port
  before `mynos_main` called `initIPC()`, which cleared the port table:
  the processes of the boot modules are made, the timer is on, and a
  quick process runs before the kernel goes on. Under emulated AArch64
  the registry was quick enough; on the PC never so far. `initIPC()` now
  runs before the modules' processes (all architectures).
- *consoled jumped to 0*: the thread start code of libmynos is a label in
  top-level assembly, local. Debian's gcc builds position-independent
  code and takes a function's address through the GOT; a GOT relocation
  against a local label keeps the section and loses the offset: the
  thread started at the section's first function. The label is global.
- *no keys*: the virtio queues' addresses given to the device were
  MyNOS's physical ones, numbered from RAM's base (doc/decisions/
  aarch64.md, choice 3); the device needs the real ones. `allocDma`
  returns `ARCH_BUS_ADDR`, the real address on AArch64.
- *no virtio device found*: `mapPhysical` took any address below RAM's
  size for RAM and refused any above 4 GB (the i386's rules); on AArch64
  devices have real addresses, which RAM's numbering does not share:
  `ARCH_DEVICE_PHYS_OK`. And no firmware assigns PCI windows on `virt`:
  libmynos's `virtio_find` gives each slot its own 1 MB and the line of
  virt's swizzle.

**Lesson.** Moving RAM's numbering made three kinds of address: the
kernel's (from 0), the CPU's (real) and the device's (real): every place
where an address leaves the kernel says which it is.

## 2026-11-25 — OCaml domains 13 times slower on one processor (mynos-c6a)

**Symptom.** `par.byte` (tests/cpu/par.ml) building and dropping lists
in one domain: 6.93 s on one processor, 0.51 s on four, under KVM.
Computation alone ran at the same speed on both.

**Diagnosis.** A first guess, that the runtime's back-off sleeps of some
microseconds lasted a whole tick on MyNOS, was measured and was wrong
(sub-tick sleeps made a yield: no change). Counting the system calls
showed almost the same on one processor as on four: the time was not in
the kernel. The timer then sampled the user program counter at each
tick, and a snapshot of the process's threads at each time slice:
the domain's thread was in `caml_try_run_on_all_domains_with_spin_work`
and `caml_empty_minor_heaps_once`, and another thread of the process,
the main domain's backup thread, was ready, at every slice. OCaml's GC
log (`OCAMLRUNPARAM=v=0x800`) told the rest: 2220 retries of
"requesting stw empty_minor_heap" by domain 1 while domain 0 had not yet
closed the previous section.

**Cause.** At a minor collection the allocating domain leads a
stop-the-world section and wakes the main domain's backup thread (a
futex). Both do their part; the domain finishes first, allocates again,
and at the next collection finds the section still open (the last one
out closes it): it retries in a loop, without a system call. The backup
thread, woken and ready, ran only when the domain's 10 ms slice ended:
about 10 ms lost at each of some 50 collections. On Linux the woken
thread preempts its waker (CFS's wake-up preemption), and nobody waits.

**Fix.** `FUTEX_WAKE` hands the processor to the first thread it woke
(`sched_handoff`), the waker staying ready in its place, unless another
processor idles and takes it. One domain: 6.93 s to 1.05 s on one
processor (0.48 on four). With more domains than processors the leader
also waits for domains that are ready but were not woken by it: the
slice's length still decides there (a 4 ms slice halves those times;
left to the owner, doc/decisions/smp.md).

**Lesson.** A spin that is not in the kernel cannot be seen by counting
calls: sample where the processor is. And a mere "the thread I woke is
ready" means nothing to a scheduler that lets the waker keep its slice.

## 2026-11-25 — The other processors started after the first programs

**Symptom.** A new check, `tests/smp` printing `sysconf(_SC_NPROCESSORS_ONLN)`
(which musl answers with `sched_getaffinity`, added today), read 1 on
x86-64 with four processors; `nproc` typed in `sh` read 4.

**Cause.** `mynos_main` started the other processors last, in what then
becomes processor 0's idle thread: after the boot's processes had been
made, with the timer on. The idle thread runs only when nothing else is
ready, so the first program (here the test, a module) ran before the
others were up; under load the processors could come up later still.

**Fix.** `arch_smp_start` before the ports and the boot's processes, as
Linux starts its processors before init; the boot's work that follows,
on the kernel's tables, under the big lock (`arch_boot_lock`, a no-op on
the i386 and on AArch64, one processor), since the other processors may
run the scheduler from then on.

**Lesson.** "Started at boot" must mean before the first program, or
the first program sees a different machine from the others.

## 2026-11-25 — AArch64: the console on the UART, run-demo.sh

**Symptom.** `ARCH=aarch64 tools/run-demo.sh` booted the i386 system:
run-demo.sh knew only i386 and x86_64. Once it booted AArch64, nothing
could be typed: the system has no display there yet, and consoled read
COM2's keys with `inb`, which on ARM user space was a stub reading 0xFF.

**Fix.** The kernel's table of the PC ports it answers on AArch64
(`arch/aarch64/io.c`, already COM2's output for the log) gained COM2's
input from the PL011 (data, line status, scratch, receive interrupt);
drivers reach it through a native call (102) that libmynos's `inportb`
and `outportb`, and OCaml's `Mynos.inb`/`outb`, use on ARM. The rest
reads 0xFF: ata now finds no disk and ends with 0, where it raised
"no I/O ports" and init restarted it five times. The PL011's interrupt
is level-triggered: consoled registers it as a PCI line (masked at each
interrupt, unmasked after reading), on line 1. run-qemu.sh and
run-demo.sh take `ARCH=aarch64` (doc/decisions/aarch64.md, choice 9).
On the way: virtio-net-pci wanted a boot ROM the container's QEMU has
not (`romfile=`); a test of mine, `pkill -f` with a pattern in its own
command line, killed its own shell.

**Lesson.** A port I/O table in the kernel, which was there for the log,
was the shortest way to a serial console: the driver did not change.

## 2026-11-26 — AArch64 SMP: a byte skipped by copy_user, and three more

**Symptom.** With two or more processors, displayd died in musl's `free`
(called from `mynos_freeMsg` in its main loop) as soon as the graphical
session had events (keys or the mouse); a client of it (ocamlrun) too.
Never with one processor, never on x86-64 with the same virtio devices
and four processors.

**Diagnosis**, by elimination (each a few boots of a script that types or
moves the mouse in the session): not the futex handoff, not the TLS, not
`malloc` and `mmap` in parallel, not IPC with shared pages, not musl's
locks, not the TLB (a full broadcast flush changed nothing). The
registers at the crash: the pointer given to `free` was not aligned (its
low bits 4): a `mynos_msg_t` with wrong contents. Sending long messages
by copy instead of copy-on-write made it go away, and so did copying only
displayd's.

**Cause.** `copy_user` on AArch64 is a loop, `LDRB` then `STRB`, each
moving its pointer on. A fault in it was resumed at the loop's start
(for mem.c's fixup, which looks for one address, the i386's single
instruction). After a faulting `STRB` the `LDRB` had moved the source
on: starting over skipped a byte, and the rest of the copy came out
shifted. `recv` writes the message's description into the receiver's
memory; in displayd that was a page of its heap another of its threads
had just sent a reply from, copy-on-write: the kernel's write faulted,
the copy was made, and the description came out shifted by a byte.

**Fix.** The fault is handled with the loop's start as the address
mem.c knows; if it was resolved, the copy resumes at the instruction
that faulted.

**On the way**, found and fixed (each real, none the cause):
- a receiver waiting with a timeout could be woken twice, by its timer
  and by a sender that still found it waiting: its private semaphore
  left at 1, its next wait returned at once (every architecture; ipc.c,
  channel.c);
- the drivers assigned PCI's memory windows on AArch64, each for every
  device it looked at, under the owner's feet: the kernel does it once at
  boot now (arch/aarch64/pci.c), as the PC's BIOS;
- `clrex` before every return from the kernel (a reservation of another
  thread must not survive a switch).

**Lesson.** A fault in the middle of a multi-instruction copy must resume
where it stopped. And a bug seen only with many processors is not always
a race on shared data: here the processors only made two rare events
meet often.

## 2026-11-26 — AArch64 SMP: a stack seen through two page tables

**Symptom.** The other processors started ("Processor 0 started", three
times), `tests/smp` failed with two of them: `pthread_join` returned
ETIMEDOUT without a timeout, and the counters were short.

**Diagnosis.** A futex wait woke with its waiter still listed: the
thread's private semaphore had gone below zero, never V'd. A P had
returned from `sched()` without being woken: `sched` found nothing else
ready and, with no idle thread on that processor (`arch_cpu()->idle` was
0), went back to the thread that was blocking. `ap_main` did set it: it
printed `c->idle` right, and `arch_cpu()->idle` 0 just after. `c` was
`&cpus[0]`, and its number 0.

**Cause.** A processor started by PSCI turns its MMU on with the boot's
tables (`pt_l0_lo`). Its stack, a page the kernel allocated, is mapped by
the kernel's tables (`kernel_pml4`) and is elsewhere in the boot's.
`ap_main` saved its argument on the stack, switched to the kernel's
tables, and read it back from another physical page: 0. So every
processor wrote its idle thread into processor 0's `struct cpu`.

**Fix.** start.S switches to the kernel's tables (their real address,
`ap_ttbr0`) before it touches the stack.

**Lesson.** Changing the page tables under one's own stack is changing
the stack.

## 2026-11-26 — x86-64 with KVM: no graphics (PCI's two ports)

**Symptom.** `ARCH=x86_64 tools/run-demo.sh`: `gui` answered "no display
service"; displayd had found "no Bochs VGA". The suite (no KVM) passed,
and so did the demo with `KVM=`. It had worked before x86-64 had four
processors.

**Cause.** PCI's configuration space is read in two port accesses: the
address to 0xCF8, then the data from 0xCFC. displayd and libmynos (netd,
vblkd, consoled's virtio keyboard) each did both. At boot they all look
for their devices at once; with KVM four processors really run them
together, and another driver's address came in between: displayd read
someone else's register. Under emulation the window was too small to
be hit; on the i386 a timer switch between the two could do the same.

**Fix.** A native call (103) does both accesses in the kernel (interrupts
off, the big lock); libmynos's `pci_read32` and `pci_write32`, and
displayd, use it.

**Lesson.** A pair of ports holding a state between two accesses is a
lock nobody takes. On one processor it was safe by luck.

## 2026-11-26 — The kernel's heap corrupted at boot, under load

**Symptom.** The suite on AArch64 (emulated, nine lanes at once): in the
stress test's boot, "memrofs service port: -2" (BUSY: a port whose queue
of connections is full, at boot), then "kernel heap: free list corrupted"
in `newPort`, then a kernel page fault. Alone, the same boot passed every
time.

**Cause.** `mynos_main` makes the boot's processes after `tsksw()`, with
interrupts on (`init_idt` turns them on early) and the timer running. The
timer switched it out in the middle of a `kmalloc` or of `createProcess`,
to a process just made whose system calls changed the same tables. The
big lock did not help: it is the processor's, and a thread of the same
processor took it again. On the PC, fast, the window was never hit; the
`initIPC` race of 2026-11-25 was the same one, seen from another side.

**Fix.** The boot's processes are made with this processor's interrupts
masked (and, for the others, under the big lock): `arch_irq_disable`
around the work after `arch_smp_start`.

**Lesson.** Code that runs with interrupts on and no lock of its own is
preemptible kernel code: MyNOS's kernel is not written for that, and
the boot was the one place doing it.

## 2026-11-25 — AArch64: the pager's dirty bit, kept by faults

**Symptom.** `tests/abi`, ported to AArch64, failed one check: "pager:
copy: the page, its writes forgotten". After `mynos_pagerCopy` the page
still read as written.

**Cause.** ARMv8.0 (the Cortex-A72 of the Pi 4) has no dirty bit the
kernel can use, and AArch64's `pte_mark_clean` did nothing: a writable
page was "written" until given again (a limit noted in the code). The
accessed bit was the same: `pte_mark_old` cleared MyNOS's bit, but the
hardware's access flag stayed on, and nothing set the bit again.

**Fix.** Kept by faults, as on processors without them: forgetting the
use clears the access flag too, and the next access faults; writing a
page back makes it read-only for the hardware (MyNOS's writable bit
kept), and the next write faults. The page fault handler's "the access
is allowed" path (a fault resolved meanwhile by another processor) calls
`pte_fault_fixup`, which on AArch64 sets the access flag and the
accessed bit, and on a write the hardware's writable bit and the dirty
one; on x86 it does nothing (the processor keeps the bits). Only pages
the pager has looked at pay the extra fault.

**Lesson.** A test ported to a new architecture finds the shortcuts
taken there: this one was written down, and still wrong.

## 2026-11-26 — GavML flickered on several processors

**Symptom.** GavML's sprites flickered on x86-64 and AArch64, not on the
i386.

**Cause.** A window's pixels are shared by its program and displayd. To
`damage` (show this frame) displayd answered first and then copied the
frame to the screen. The program, answered, drew its next frame at once
in the same pixels (GavML copies its background, then the sprites):
on another processor displayd was still copying, and sometimes the
screen got the background without the sprites. On one processor the
program does not run until displayd has done.

**Fix.** First, displayd answered `damage` after copying: not enough,
since displayd also composes for other reasons (the pointer, the clock,
other windows) while the program draws. Then the real one: displayd
keeps a copy of each window's pixels, taken at attach, resize and
damage (the frames the program said were done), and composes from it,
never from the program's live pixels.

**Lesson.** Two processors drawing in and reading from one buffer need
a hand-over: here the copy taken at the program's word.

## 2026-11-27 — MyNOS on a Raspberry Pi 3 (QEMU raspi3b)

**Goal.** The Raspberry Pis' common base (btq.7) on QEMU `raspi3b`,
the Pi 3's and Zero 2 W's chip.

**What the machine does.** A probe of a few instructions showed it: a
raw image (`kernel8.img`, as the Pi's firmware wants) starts at 0x80000,
at EL2, x0 zero (the real firmware gives the device tree there), the
other three processors waiting in the firmware's spin tables; an ELF
image instead starts at EL3 with all four processors. The PL011 prints
only once its control register turns it on (the firmware does that on
a real Pi).

**Choices.** One kernel per platform (`MYNOS_RASPI`): RAM's base is
part of the kernel's numbering (0x40000000 on `virt`, 0 on a Pi). The
image moves itself to 2 MB, where it is linked. The RAM's maps stop at
the peripherals: a normal-memory map over device registers lets the
processor read them speculatively. The kernel keeps the GIC's
interrupt numbers, and the Pi's two controllers translate into them.

**Findings.** Every driver started at boot: those that look for PCI
(`vblkd`, `netd`, `displayd`) would have mapped QEMU `virt`'s ECAM, an
address with nothing behind it on a Pi (an external abort).
`mapPhysical` now maps only the platform's own device ranges, and the
drivers, told no, end as on a machine without the card. A Pi has no
real-time clock: the CMOS emulation's 1970 became 2070 in the kernel's
reading (two-digit years are 20xx); the time starts at the build's
commit instead. The framebuffer, mapped as device memory, would fault on
the unaligned copies of programs' `memcpy`: the VideoCore's memory is
mapped normal non-cacheable for programs.

**Lesson.** A new board is mostly "what does the firmware leave, and
where": a probe of ten instructions answered it before any code.

## 2026-11-27 — The Raspberry Pi's SD card

**What was done.** `sdhcid`, the SD card's driver through the SDHCI
controller (Arasan's on the BCM2837), and a card image for a real Pi.

**Findings.**
- The card's size came out 480 MB for a 64 MB card: the CSD's
  version-1 `C_SIZE` (bits 73:62) was taken from the wrong bits. The
  response registers hold the CSD without its CRC, each bit 8 places
  lower: the field spans RESP1's top 10 bits and RESP2's bottom 2.
- QEMU wants an SD card's image a power of 2 in size; MyNOS's disk
  images are (64 MB).
- On `raspi3b` the first `-serial` is the PL011: a manual run with
  `-serial null -serial file:...` put the output on the mini UART and
  looked like a dead kernel (run-qemu.sh keeps the caller's second).
- With `gui &` the shell and displayd's keys thread read the console
  together: after the session ends, displayd's pending read may take
  the next line. Not seen with `gui` in the foreground; the suite types
  `shutdown` again until QEMU ends.

**Real hardware, not yet tried.** The BCM2835's controller loses a
register write that follows another closer than two of the card's clock
periods (Linux's `sdhci-iproc.c`): `sdhcid` waits 10 µs after each while
the clock is 400 kHz. A real card has a partition table: fatfs now
looks for an MBR's first FAT partition.

- The suite's new lane j passed alone and failed in the whole suite:
  its log and monitor socket were `$tmp/logr` and `$tmp/mon-r`, the
  names lane c's restarts already used. Two lanes wrote one log and
  talked to one monitor. Renamed (`logpi`, `mon-pi`).
- With three suites and one more emulated machine at once, two checks
  that slept a fixed time failed on x86-64: the boot without COM2 typed
  after 5 s and looked once 3 s later; the first boot was killed at
  10 s, before `abi` ended. Both now wait for what they look for (the
  prompt, then the answer; `abi`'s last line), with a cap.

**Lesson.** A field read from a register dump needs its bit positions
written down beside the code: the arithmetic is easy to get wrong. And
lanes that share a directory need names of their own.

## 2026-11-27 — Ending the graphical session without a mouse

**Symptom.** On QEMU's Raspberry Pi (no mouse), `gui &` then `gui stop`
stayed stuck for the user: the shell and the session's keys read one
console, and the line went to the window in front.

**Fix.** A key: Ctrl-Alt-End. consoled sends it in raw mode as xterm
does (`ESC [ 1 ; 7 F`, the modifier 7: Ctrl and Alt), a serial terminal
sends the same; displayd ends the session on it.

**Two more findings on the way.** The sequence is 6 bytes: the first
try compared 7 (and consoled sent the string's NUL too), and nothing
happened. And from a serial terminal the bytes come as they come: a
read of displayd's could end inside a sequence, whose ESC then counted
as the Escape key and the rest as text. displayd now keeps an
unfinished sequence for the next read; an ESC that nothing follows
within 0.1 s is still Escape.

**Lesson.** Count an escape sequence's bytes, don't guess them; and
code that assumes "a read ends with a whole key" holds for one source
(consoled's keyboard) and not for another (a terminal's bytes).

## 2026-11-27 — The Pi 4's PCIe, first part

**What was done.** The BCM2711's PCIe bring-up in the kernel, as Linux's
`pcie-brcmstb.c` does it, from the Pi 400's device tree's own numbers
(its `ranges`: the CPU's 0x6_0000_0000 is PCI's 0xC000_0000, 1 GB; its
`dma-ranges`: PCI 0 is RAM's 0, 3 GB; its interrupt, SPI 147, not the
143 first guessed). Only when the firmware's device tree has the
controller: QEMU's `raspi4b` has nothing at 0xFD500000.

**Finding.** libmynos's PCI functions, once taught the Pi 4's bridge,
hung every PCI driver on QEMU's `raspi4b` (consoled, vblkd, netd,
displayd never answered): the bridge's registers lie inside the
BCM2711's peripherals' range, which `mapPhysical` allowed, and an
access with nothing behind it never ended. The bridge is now mapped
only once the kernel has brought the link up.

**Also.** Ctrl-Alt-End failed once in the lane on the emulated Pi 3:
the terminal's ESC and the rest of the sequence came in two pieces
more than 0.1 s apart through the emulated UART. displayd now waits
0.3 s after a lone ESC, 1 s after a begun sequence (ncurses waits 1 s).

**Lesson.** "The platform's device range" is too coarse once a device
inside it may be absent: such a device gets its own gate.

## 2026-11-27 — The USB, on QEMU first

**Goal.** The Pi 400's keyboard is USB, behind the VL805, an xHCI
controller behind PCIe. QEMU's `raspi4b` has none of it, but QEMU's
`virt` has `qemu-xhci`: the driver was written and tried there, the Pi's
differences kept small (the controller found on PCI either way; its
DMA kept out of the caches by hand, `dc cvac` and `dc civac`, which
EL0 may use).

**A design turned back.** The keys first went to consoled as a new
request of `console/1`. But consoled serves its requests on one thread,
which waits inside a `read` for the next key: a key sent to it as a
request would wait for that thread, which waits for the key. consoled
got a second service instead, `keys/1`, on a POSIX thread of its own
(its other threads share main's TLS and keep away from the C library;
this one needs `wire`'s buffers). displayd likewise got `pointer/1`.
`console/1` is unchanged.

**Findings.** QEMU aborted on QMP's `input-send-event` aimed at one
device with no display (`qemu-fixed-text-console.device not found`):
the test boots without the virtio keyboard and pointer instead, so that
the monitor's `sendkey` and `mouse_move` reach the USB ones.

**Lesson.** Before adding a request to a server, look at what its
serving thread waits for.

## 2026-11-27 — The stress test's "jump to 0xC" was the test's (mynos-4dz)

**Symptom.** On x86-64 and AArch64, with four processors, the stress
test died now and then right after its IPC check: `process 3: a jump to
0x12C` (or 0xC, 0x8). Never alone, never under a plain load: only in
the three suites at once, and more often as the suites got heavier.

**Cause.** The test. Its timers' round starts 16 threads, each on
`stacks[i]`, and waits for each one's `V(done_sem)`; the next round
starts 16 more on the same stacks. But a thread says "done" and then
returns, on its stack, to the thread start's exit: on another processor
the next round's thread i had already written its first frame there,
and the return found a word of it. `pingpong` reused its ponger's stack
the same way.

**Fix.** Each round waits for its threads to have ended, as the kernel
counts them (`mynos_procstat`'s threads), before the stacks are used
again.

**And the suites' load.** Three suites at once run about 80 emulated
processors on 16 cores. Lane j (three emulated boots more) pushed
checks that wait a fixed time over their budget: lane j now starts
100 s later (when the short lanes are done; it still ends before the
longest), the USB boot has one processor, and three checks wait for
what they look for instead: the agent's last line before the next
command is typed (its first key went to the agent, still reading the
console: `sh: gent: command not found`), the host's fetch of MyNOS's
page before the network boot is stopped.

**Lesson.** "Done" said by a thread is not "ended": its stack is still
its own until it has returned.

## 2026-11-27 — The USB's hubs, before the Pi 400 (mynos-btq.8.5)

**Why now.** Before the first try on the Pi 400: on a Pi 4 and a 400
the USB 2 devices are not on the VL805's root ports but behind its own
USB 2 hub (VIA Labs 2109:3431), the 400's keyboard (a Holtek) too. A
usbd without hubs would have found one device on the board, the hub,
and no keyboard: the try would have told nothing about the keys.

**What was done.** usbd attaches a USB 2 hub as any device, then: its
configuration, its hub descriptor (ports, power-on time, the TT's think
time), the hub's fields in its slot's context (Hub, ports, TTT, set
with its interrupt endpoint's Configure Endpoint), its ports powered,
each connected one reset (`SET_FEATURE PORT_RESET`, then `C_PORT_RESET`
waited for), its speed from `wPortStatus`, the device attached with a
route string (four bits a tier) under the same root port. A low- or
full-speed device behind a high-speed hub names that hub's slot and
port as its transaction translator. Devices are found once, when usbd
starts (none plugged in later yet). The log names devices by where
they are: `port 5.1` is port 1 of the hub on root port 5.

**Tried.** QEMU's `virt` with `usb-hub` (a full-speed hub: no TT there)
and the keyboard behind it, as on a 400; the suite's USB boot now has
it so. The TT path runs only on the board.

**Lesson.** Look at the board's USB tree (`lsusb -t` on its Linux)
before deciding what "the keyboard on a root port" means.

## 2026-11-27 — The Pi 400, first try: the PCIe up, the USB's address wrong

**Symptom.** On the Pi 400 (the image of 7df92ac) MyNOS boots to the
shell on HDMI, four processors, and the kernel says `PCIe: revision
0x304, link up, 0x34831106 at 0x600000000`: the link trained, the VIA
VL805 (0x1106:0x3483) answered on bus 1. But no key of the 400's
keyboard reached the shell, and nothing of usbd showed: services'
messages leave the screen once the shell starts.

**Diagnosis.** usbd mapped its controller at the BAR's address, as on
QEMU's `virt`. But a BAR holds an address of the PCI bus: the kernel
had put the VL805 at PCI's 0xC000_0000, which the processor reaches at
0x6_0000_0000 through the outbound window. usbd asked for 0xC000_0000,
which the kernel refuses (RAM, not the window), and ended.

**Fix.** libmynos's `pci_cpu_address`: the BAR's address as the
processor reaches it (the Pi 4's window; the same elsewhere); usbd maps
that. `make-sd-raspi.sh` takes `VERBOSE=1`: the kernel's command line
says `verbose`, and the services' messages stay on the screen, for a
board with no serial cable.

**Lesson.** On `virt` the PCI bus's addresses and the processor's are
the same: a driver tried only there never learns that they are two.

## 2026-11-27 — The Pi 400's mouse: a moment, then nothing

**Symptom.** With the VL805 mapped right (9401496), the Pi 400's own
keyboard typed into the shell and `gui` started; a USB mouse moved the
pointer for a fraction of a second, then never again.

**Diagnosis** (a guess, not confirmed: the log of the next try, where
the mouse worked, shows no failed transfer at all). On a failed
interrupt transfer (a stall, a transaction
error: likelier for a low-speed mouse reached through the hub's
transaction translator, many reports a second) the xHCI halts the
endpoint. usbd queued the next transfer as after a good one; a halted
endpoint takes it and does nothing: the mouse was never read again.
On QEMU no transfer ever fails.

**Fix.** A failed transfer is logged; if the endpoint's context says
Halted, usbd sends Reset Endpoint (keeping the data toggle, but for a
stall, which `CLEAR_FEATURE(ENDPOINT_HALT)` clears on the device too)
and Set TR Dequeue Pointer past the failed TRB, then reads again. The
ports' changes, the root's and the hubs' (their status change
endpoints now read), are logged and acknowledged. The mouse works, but
that try's log has no `a transfer failed`: the first try's stop is
still unexplained; if it comes back, the log will say what it was.

**The board's USB tree** (that log): the VL805's hub, 2109:3431, high
speed, 4 ports, on root port 1; a mouse (093a:2510) on its port 3 and
the 400's keyboard (04d9:0007) on its port 4, both **low** speed:
reached through the hub's transaction translator, the path QEMU's
full-speed `usb-hub` never takes, and it works.

**Lesson.** An error path that "goes on as before" is a path never
tried; and a fix that came with the cure is not the cure until a log
says so.

## 2026-11-27 — GENET, the Pi 400's Ethernet, at the first try (mynos-btq.8.4)

**What was done.** `services/net/genet.c`, netd's third card, from
U-Boot's and Linux's drivers' registers: the receive buffer flushed and
the UniMAC reset, the PHY (a BCM54213PE at MDIO address 1, RGMII with
the receive clock delayed by the PHY: the MAC's own delay off,
`ID_MODE_DIS`) reset and autonegotiated, the default queue's two rings.
All 256 descriptors go to that ring, as U-Boot does: a descriptor is
then the producer's or consumer's count modulo 256 whichever way the
GENET counts, the one thing about it no document settles. The MAC
address is the board's, asked of the firmware (tag 0x00010003) through
a new native call, 105 (`mynos_piFirmware`), which the Wi-Fi will want
too (its power is on the firmware's GPIO expander). The kernel lets a
driver map the GENET only if the device tree has it: on QEMU's
`raspi4b` netd finds no card and ends, as before.

**A finding before the board.** netd, without a DHCP answer in 5 s,
took QEMU's user network's address (10.0.2.15): on a real network a
wrong address for good. On a GENET DHCP goes on trying.

**Tried.** On the Pi 400, with a cable to the LAN's router: the link
up, an address from its DHCP, ping 1-2 ms (the interrupt works:
polling would be up to 100 ms), 1400-byte pings 50 of 50, MyNOS's httpd
answering a browser of the LAN. The kernel's log can now be read from
another computer: `log > /disk/web/log.txt` on the Pi.

**Lesson.** Where two drivers that work disagree on nothing, copy what
they agree on (here: every descriptor to one ring) rather than the
cleverer layout.

## 2026-11-27 — wifid broke the emulated Pi 4's SD card (one controller, two owners)

**Symptom.** With wifid added (btq.9, its first step), lane j's Pi 4 on
QEMU failed to write its SD card: `sh: /disk/r4.txt: Invalid argument`,
while wifid was still trying its SDIO card.

**Cause.** The same controller has a different owner on each machine. A
real Pi 4's Arasan SDHCI (0xFE300000) is the Wi-Fi's, its SD card on
EMMC2; QEMU's `raspi4b` puts the SD card on the Arasan controller (and
has no Wi-Fi), which sdhcid knows ("tries both"). wifid reset that
controller and sent CMD0 under sdhcid's card.

**Fix.** The firmware's device tree decides: the kernel notes `wifi@1`
(`brcm,bcm4329-fmac`) as it notes the PCIe and the GENET, and a native
call, 106 (`mynos_piDevices`), tells drivers. wifid runs only if the
device tree has a Wi-Fi; sdhcid leaves the Arasan controller alone if it
does. On QEMU (no device tree from a firmware) nothing changes for
sdhcid, and wifid ends at once.

**Also.** The Pi 400's mouse's wheel (btq.8.7): usbd set every mouse to
HID's boot protocol, whose three bytes have no wheel. A mouse now keeps
the report protocol when its report descriptor is understood (its
buttons, X, Y and wheel found, report id included); else the boot
protocol as before. QEMU's mouse reports its wheel that way.

**Lesson.** "This controller is the Wi-Fi's" is a fact of a board, not
of a chip: ask the board's description, not the address.

## 2026-11-27 — The Pi 400 joins a network, and the handshake times out

**What the log said.** The CLM loaded, the country set, the join done,
the link up; then `disconnected (event 6, reason 15)` (a deauthentication
from the AP: reason 15 is "4-way handshake timeout"), again and again.
Two commands had no answer at all (the scan, `SET_AUTH`); one failed
with -23: `sup_wpa`.

**Two causes.** -23 is the firmware's "unsupported": the Pi 400's
firmware has no supplicant of its own, the one thing the design counted
on (doc/decisions/wifi.md: corrected). The AP sent its first EAPOL-Key
frame and nobody answered. The commands without an answer: SDPCM's
credit. The firmware says in every frame's header up to which sequence
number it will take frames; wifid ignored it, and after the CLM's six
pieces sent in a row the firmware dropped what came beyond its window,
silently.

**Fix.** A frame waits for the firmware's credit (reading its frames
meanwhile). The handshakes are the host's: `services/wifi/wpa.c`
(PBKDF2-HMAC-SHA1, the 802.11i PRF, HMAC-SHA1 MICs, RFC 3394's unwrap;
SHA-1 and AES from mbedTLS), checked on the host against IEEE 802.11's
PBKDF2 vectors, RFC 2202's HMAC and RFC 3394's unwrap, and the PRF's
test vector. EAPOL frames come on SDPCM's data channel, after BDC's
header; they are queued and answered outside the frames' loop (the
replies and the keys go through the same buffer as the commands).

**Lesson.** A protocol's flow control is part of the protocol even when
the first messages get through without it; and a firmware's feature is
a fact to ask it (`cap`), not to assume from another firmware.

## 2026-11-27 — The lost answers were in superframes (glom)

**Symptom.** Commands without an answer, a different one each try (the
scan, `SET_INFRA`, `SET_AUTH`), and always the pairwise key's after the
handshake's message 4; no frame read failed.

**Diagnosis.** wifid was taught to log what came while it waited: frames
on channel 3, 16 bytes with flags 0x83 and then 1056 or 448 bytes. SDPCM's
glom: the firmware gathers several frames into a superframe, announced
by a descriptor (the subframes' lengths), and wifid dropped both. The
answers in them were lost; others came late, behind them (the scan's
answer, id 15, arrived while the next command waited). With one more
attempt for a command without an answer, both keys went in and the Pi
400 was connected, WPA2, to the LAN's network.

**Fix.** `bus:txglom` set to 0 when the firmware starts, as Plan 9's
ether4330 does: no superframes to the host.

**Then the frames (step 4).** wifid serves `wifi` (its MAC address, a
frame to send, its status) and `wifirx` (the frames received), each on a
thread of its own so that a waiting receive holds no send up; only its
main thread touches the SDIO, the frames go through two queues. netd
uses the Wi-Fi as its card when the GENET has no link (`wifinet.c`: a
thread waits on `wifirx` and wakes the main loop as an interrupt would),
and registers its service before waiting for wifid (half a minute;
programs give up after 5 s).

**And a near miss.** `mynos_piDevices` returned the kernel's error on a
PC (-3, no call 106): -3 & 4 is 4, "a Wi-Fi". netd on i386 would have
waited for a wifid. It returns 0 on an error now.

**Lesson.** Log what you drop: the superframes were there from the first
try, silent.

## 2026-11-27 — Over the Wi-Fi: HTTP works, the keys installed twice

**What the log said** (read over the Wi-Fi itself, from MyNOS's httpd at
the Pi's Wi-Fi address): the scan works (seven networks: the
superframes were the cause), DHCP, TLS, HTTP over WPA2. But a cycle:
the keys installed, then the AP's deauthentication (reason 3, then
class 3 frames, reason 7), the link up again, the handshake again.
And always the same shape: a command's answer came only while the next
command waited (SET_AUTH's, the pairwise key's, the group key's), and
the second attempt was always answered.

**Diagnosis (probable).** Two things. The second attempt installed each
key twice: a key installed again has its packet counters reset, which
an AP takes for replays; it ends the association. And the answers that
wait: since the previous try wifid read function 2 at every poll, the
chip saying a frame was there or not; brcmfmac never reads it empty,
and the answers seemed to come only after the host wrote to the chip.

**Fix.** Function 2 read only when the chip says a frame is there (the
indication read again after each batch, as brcmfmac). A command is sent
once; if its answer is late, a harmless command (WLC_GET_MAGIC) is sent
after 300 ms and every second, and the answer awaited up to 5 s.

**Lesson.** A retry is not harmless when the command has a state: a key
is not a question.

## 2026-11-27 — The Pi 400's mouse stops: it had come again, and nobody asked

**Symptom.** After a while in the graphical session the USB mouse
stopped, its light off (the first try's stop, unexplained then).

**Diagnosis** (usbd's log, read over the Wi-Fi). The hub said `port 1.3:
changed (status 0301, changes 0001)`: a connection change, the mouse now
connected, powered, low speed, but not enabled. It had gone and come
again by itself (a glitch, or the mouse resetting itself). usbd only
logged it, and went on asking the old device's endpoint: 8700 transfers
failed with code 36 (split transaction error, the hub's TT finding
nobody), the mouse never configured again, its light off.

**Fix.** A hub port's connection change is now a plug: the old device
detached (Disable Slot, its entry free, a hub's devices with it), and if
something is connected, the port reset and the device attached again.
After 20 failed transfers in a row a device is left alone until its
port changes. Tried on QEMU (a mouse behind the hub removed and added
again from the monitor: gone, then a mouse again; the keyboard types on).

**Lesson.** On real hardware "plugged at boot" is not "plugged for
ever": a device may come back as a new one without anybody touching it.

## 2026-11-27 — The Pi 400 at a twentieth of a PC: not its clock

**Symptom.** The `bench` package on the Pi 400 scored 81 (1000: MyNOS in
QEMU with KVM on the reference PC, an i7-12650H): the processor's
measures at 3 to 6 % of the PC's, memory copies 1.1 GB/s, drawing 2 %.
The emulators follow: the MSX under 10 frames a second, the Spectrum 20
(on the PC, unthrottled, 212 and 330: a twentieth of each).

**Diagnosis.** First suspect, the clock: the firmware answers
`GET_CLOCK_RATE` (clock 3, the ARM) with 600 MHz, its minimum, and Linux
raises it through the mailbox (cpufreq). The kernel asked for the
maximum at boot (`SET_CLOCK_RATE`, 1800 MHz): the answers made no sense
(500 MHz once, below the minimum; then no answer at all), and the
firmware's `GET_CLOCK_RATE_MEASURED` answered nothing. So the kernel now
measures the clock itself: the processor's cycles (`PMCCNTR_EL0`) in
10 ms of the generic timer. On the Pi 400: `ARM clock: 600 MHz (measured
1799), asked 1800: answered 0, now 1800 (measured 1800, ...)`, not
throttled. The ARM was at 1.8 GHz from the start, whatever the firmware
said.

**Not the cause either.** The caches (MAIR 0 write-back, SCTLR's C and
I, RAM's pages normal and inner shareable, MyNOS's page flags clear of
the attribute index); the bytecode interpreter's compilation (the
AArch64 runtime's `libcamlrun.a` is built `-O2`, as on x86); idle
processors (they wait with `wfi`); the drivers' polling (usbd and wifid
sleep 5 ms between rounds).

**Where it stands.** No fault found. The same bytecode, the MSX1's
bench, runs at 197 frames a second on the PC and 24 on the Pi: an
eighth, what an A72 at 1.8 GHz is to a core at 4.7 GHz; the bench's
twentieth is against its reference, MyNOS i386 under KVM. The
emulators' answer is native code (2026-11-28, below). The request for
the maximum stays, harmless, and the measured clock is logged.

**Lesson.** On a board whose firmware owns the clocks, what the
firmware says the clock is and what it is are two things: measure it.

## 2026-11-28 — OCaml's native code on AArch64: the GC's mark in the top byte

**Symptom.** The first native OCaml programs for MyNOS on AArch64 (a
cross `ocamlopt` 5.5.2 for aarch64-linux-musl, linked with libmynos:
btq.4 taken up again for the Pi) ran, until their first minor
collection: there they stopped for ever. `Gc.minor ()` alone was enough;
the bytecode runtime, the same sources, never did.

**Diagnosis.** gdb (QEMU's stub, gdb-multiarch in a container) stepping
through the GC stopped in different places; the processors were idle.
QEMU's `-d int` told: 900 000 prefetch aborts in a minute, all from EL0
at `0x1000000040003804`, ESR 0x82000004 (a translation fault) — the
return address into `camlM3.entry` with bit 60 set.

**Cause.** OCaml 5's arm64 runtime marks the stack frames its GC has
already scanned by setting bit 60 of their return addresses
(`CODE_POINTER_MARK_BIT 60`, runtime/caml/stack.h), and returns
through them: it counts on the top byte being ignored (TBI), as Linux
has it for its programs. MyNOS's TCR_EL1 had TBI0 off: the return
faulted, the kernel's handler found nothing to do, the instruction
faulted again.

**Fix.** TCR_EL1.TBI0 (bit 37) set at boot and on every processor
(start.S). Under QEMU (TCG) native code then runs 17 to 50 times as fast
as bytecode on small loops (integers, floats, allocation), the Spectrum's
Z80 391 frames a second against 20, the MSX1 245 against 9.

**Lesson.** A port's ABI is more than its system calls: the address
space's conventions (here, the top byte) are part of what a compiler
may rely on.

## 2026-11-28 — GNU ld in MyNOS: 27 000 requests to link a hello world

**Symptom.** With binutils and ocamlopt working inside MyNOS, linking a
hello world took 18 s under QEMU (25 s writing to the FAT disk) and
10–30 s on the Pi 400, slower on the board than in the emulator.

**Diagnosis.** Not computing (the bytecode and the native compiler took
the same time). Counters added for the occasion to libmynos's file
functions (not kept) showed what ld asked of the file services: 13 392
`lseek`s, 9 716 reads totalling 152 MB (its inputs are 15 MB), 3 603
writes of about 350 bytes. A C test writing 2.7 MB in 100-byte `fwrite`s
took 1.34 s to /tmp and 8.6 s to the disk.

**Causes.** In MyNOS every read, write and seek of a file is a request
to its service, an OCaml process, and on the Pi's SD card a command to a
polled controller. Three things multiplied them:
1. musl's `FILE` buffers are 1 KB, and libmynos's `__stdio_read` (made
   for terminals) read into the caller's buffer when asked for more than
   a byte: two requests per small `fread`.
2. musl's `fseek` drops the buffer and calls `lseek`, `ftell` too: a
   request each, and the next read refills from scratch.
3. ld jumps about its archives (the symbol table, the members): each
   jump was a seek and a buffer's refill.

**Fix** (libmynos, every C program):
- `fopen`'s files get 16 KB buffers (FS_IOMAX, a request's most),
  freed on close; small reads fill them at once, small writes wait in
  them. Terminals and the standard streams keep musl's way.
- A file's position is kept in libmynos (unless it appends): a seek
  sends nothing, the service is told the position only before a read or
  a write, and only if its own differs.
- A file opened read only is read in aligned 16 KB blocks, the last 256
  kept per process (LRU, 4 MB at most, under a mutex: a process's
  threads share them), dropped on close. Other files keep one block.

ld now asks for 447 blocks (7.3 MB) and 3 729 seeks; the hello world
links in 7.5 s under QEMU (13.3 s to the disk), the 2.7 MB test writes
in 0.13 s. What is left is ld's output: small writes, each after a seek.
Delaying writes in libmynos would remove them, but a `write` that
returned could then be lost if the program died: not done; the output
goes to /tmp and is copied.

**Lesson.** On a system where a file is a service, the cost is the
number of requests, not the bytes: what a Unix program's stdio assumes
about system calls (cheap, a page cache behind them) has to be given
back in the library.

## 2026-11-28 — The toolchain inside MyNOS, made reproducible: two configurations that did not take

**Context.** `tools/build-toolchain-mynos.sh` now makes what was built by
hand for the first trials: binutils with libmynos, an `ocamlopt` whose
configuration names the card's paths (`/disk/ocaml/bin/as`, `ld` with
the start files, the C libraries in `/disk/ocaml/c`), linked native for
MyNOS, and the library laid out in `/disk/ocaml/lib`. Two things did not
take at first.

**The configuration edited, the compiler unchanged.** The new
`ocamlopt` ran `aarch64-linux-gnu-as`. OCaml makes `utils/config_main.ml`
by concatenating `config.generated.ml` (configure's values) and
`config.common.ml` (the code, the standard library's lookup among it).
The script edited `config_main.ml` itself after `config.generated.ml`:
newer than its sources, it was not made again, and kept the old values.
Now the two sources are edited and the generated files removed.

**The library at "/".** Then `ocamlopt` looked for `stdlib.cmxa` in `/`:
MyNOS's sh sets `OCAMLLIB=/` for every program, the bytecode library in
the RAM disk that the system's `ocamlc` and toplevel use. The native
compiler now reads `OCAMLLIB_NATIVE`, else `/disk/ocaml/lib`.

**Result.** In MyNOS (QEMU virt), with nothing set: a hello world
compiled and linked in 6.2 s, a program with unix, Mynos and Num in
11.4 s, both run.

**Lesson.** A build's generated files are part of what must be edited
(or removed); and a variable a system sets for one program reaches all
of them.

## 2026-11-28 — pkg optimize: a package compiled to native code where it is installed

**What.** The owner's request: an installed package "optimized" on the
machine, no binaries in the packages. Every package already carries its
sources (`src/`) and their order (package.json), and pkg could already
compile them with the RAM disk's `ocamlc` (`install -s`); `pkg optimize`
does the same with `/disk/ocaml/bin/ocamlopt`. Agreed with the
applications' session (doc/decisions/packages.md): `PROG.opt` beside
`PROG.byte`, sh's lookup `NAME`, `NAME.opt`, `NAME.byte`, the commands'
scripts pointed at the `.opt`, upgrades compiled again.

**A collision avoided.** The first idea, `/disk/bin/PROG`, would have
overwritten a command's script of the same name (msx: program msx.byte,
commands msx and msx2), and that script would have named itself.

**Checked** under QEMU (AArch64, packages served from the host):
zxspectrum (22 files, threads), utils (15 files, 13 commands: `head`
through `#!/disk/bin/utils.opt`) and scheme (50 files, Num) compiled and
run; zxspectrum's bench 469 frames a second without KVM; `-u` back to
the bytecode. `Gui.spawn` now starts an ELF itself (the Packages
window's Run).

## 2026-11-28 — Sound over HDMI on the Pi 400: an access that never ends, and a clock nobody tells

**What.** btq.12: the Pi 400 has no jack, its sound is HDMI's. soundd
keeps its mixer and sends it, on a Pi 4, to the HDMI transmitter's MAI
FIFO through a DMA channel (services/sound/hdmi.c, doc/decisions/sound.md
choice 6). The owner heard it on the first card.

**Symptom, under QEMU's raspi4b.** soundd started and said nothing, ever
(before, it said "no Sound Blaster"). Logs at each step: it stopped at
the first read of an HDMI register. QEMU's raspi4b has no HDMI, and that
access never completes (as the PCIe bridge's, with nothing behind it:
pcie4.c). The first guard, the firmware's EDID (GET_EDID_BLOCK), did not
help: QEMU answers the tag, status 0. What it returns is not an EDID:
the guard now also wants the header (00 FF FF FF FF FF FF 00).

**The clock nobody tells.** The screen rebuilds the audio clock from the
TMDS clock, given N and CTS = pixel clock × N / (128 fs). The firmware
chose the mode and says nothing of the pixel clock (Circle uses the
"pixel BVB" clock, which is not it; Linux knows its mode). It is
measured: the frame's size from the HDMI block's timing registers, times
the frame rate from the HD block's frame counter against the ARM's
counter (CNTVCT: the system's clock has 1 ms, too coarse to tell 60 from
59.94 Hz), rounded to a usual rate within 0.05 %.

**Lesson.** On QEMU's Pi models, a guard on a device must not touch the
device: what QEMU lacks can hang the access, and what it answers can be
a placeholder (check the content, not only the status).

## 2026-11-28 — The Pi 400's other 3 GB, and two command lines nobody read

**What.** The owner asked why MyNOS used 1 GB of the Pi 400's 4 (btq.13).
The kernel took the device tree's first memory region only, and capped
RAM at 1 GB besides: a cap for QEMU's virt (its RAM's base in bit 30),
applied to the Pi too. A Pi 4's RAM is several regions: the first GB's
below the VideoCore's memory, then 1 GB to the peripherals at 0xFC000000.
Now all are read; the page bitmap spans up to the last region's end
(holes marked used, and a page there is a device's, so that a
framebuffer mapped in one is never freed as RAM when its process ends);
the regions past the first GB join the direct map (TTBR1: whole GBs as
blocks, the rest in 2 MB blocks); DMA memory comes from the first GB
only (the legacy DMA, HDMI's sound, and the PCIe's inbound window).

**Testing it on QEMU.** raspi4b has 2 GB but its device tree names 960
MB: a kernel option, `ram=1024+1024` (MB), adds the second GB, and
run-qemu.sh passes it for raspi4b. It did not arrive, twice:

- The kernel took its line from the device tree's bootargs when there
  was one, and on a Pi there always is: the firmware's, for Linux
  ("coherent_pool=1M 8250.nr_uarts=1 ..."). The archive's own line
  (mkmodules.py -c) was never read on a Pi: make-sd-raspi.sh's VERBOSE
  had no effect there either. On a Pi the archive's line now comes first.
- run-qemu.sh builds the archive with IFS set to "," (for its list of
  modules): `${VERBOSE:+-c verbose}` was then one word, "-c verbose",
  which mkmodules.py took for its output file; the archive came out
  empty. Now two words of their own.

**Result.** raspi4b: "RAM (MB): 0-960, 1024-2048, 1984 MB in all"; four
programs holding 400, 400, 400 and 300 MB at once (free memory from
1.97 GB to 412 MB), no fault.

**Lesson.** A limit written for one machine ("at most 1 GB", virt's)
stays in the code the next machine runs. And an option that is never
checked end to end may never have worked: the first try of a new one
found an old one broken.

## 2026-11-29 — A thread switch three times slower than 1.0.1's, and a wake-up deferred by one tick

**Symptom.** bench 1.1 compared across the architectures (QEMU with KVM,
the same `bench.byte`): "thread switch", an OCaml `Mutex` and
`Condition` ping-pong between two threads, took 3.36 µs on the i386
with one processor, against 1.01 µs on `v1.x`'s build on the same
machine (score 331 against 1095); 3.3-3.8 µs on x86-64. Everything else
in the system group matched `v1.x`'s (mynos-ofy3).

**Diagnosis.** The same kernel with `sched_handoff` turned off: 0.95 µs.
The handoff (mynos-c6a, 2026-11-25) runs the thread woken by
`FUTEX_WAKE` at once, before its waker. In a ping-pong the waker wakes
the waiter of a condition while it holds the mutex (and OCaml's runtime
lock): the woken thread runs, finds both taken, sleeps again, and the
waker runs on to release them, which wakes it again: three switches for
one. Turned off, though, it lost what it was made for: one domain
allocating (`par.byte 1 3000000 alloc`) took 1.02 s instead of 0.13 s.

**Fix.** The wake-up is deferred, not immediate (`sched_wake_soon`): the
processor notes the woken thread (`struct cpu`'s `wakee`). If the waker
blocks, `sched()` picks that thread first (it was in the round robin's
queue behind others before c6a). If the waker goes on running (OCaml's
domain, spinning on the stop-the-world section it opened), processor 0's
next tick (1 ms; the time slice is 10) schedules it, and asks another
processor with a pending one through an IPI (their own timers tick every
10 ms). Linux's wake-up preemption has the same granularity, about a
millisecond. The pointer is checked against the ready queue by
comparison only (a thread that ended may be freed).

Measured under KVM, one processor (`par.byte`, seconds, then bench's
thread switch):

| | immediate (c6a) | none | deferred |
|---|---:|---:|---:|
| i386, 1 domain | 0.13 | 1.02 | 0.09 |
| i386, 2 domains | 2.02 | 2.55 | 0.17 |
| i386, 4 domains | 1.95 | 2.49 | 0.17 |
| i386, thread switch | 3.33 µs | 0.97 µs | 0.97 µs |
| x86-64, 1/2/4 domains | 0.13/2.03/1.97 | | 0.10/0.20/0.16 |
| x86-64, thread switch | 3.35 µs | | 0.88 µs |

More domains than processors gained the most: c6a's handoff picked only
the first thread a `FUTEX_WAKE` woke, and the other domains waited for
the time slice; now a wake-up left pending runs within a millisecond.
With four processors x86-64 is unchanged (0.08/0.09/0.05 s against
0.08/0.08/0.04; thread switch 3.5 µs, the woken thread going to an idle
processor: mynos-ccl7).

**Lesson.** A fix measured on the case that showed the problem needs one
measure of its opposite: a wake-up that should preempt and one that
should not look the same to a scheduler, and only a little time tells
them apart.

## 2026-11-29 — Four processors, half the IPC: a message's receiver sent to an idle processor

**Symptom.** bench on x86-64 under KVM: an IPC round trip of 4 bytes took
7.32 µs with four processors, 3.02 µs with one; 4 KB 15.3 against 7.95;
`/tmp`, a program started, a file made: all slower with four (mynos-ccl7).

**Cause.** A message to a receiver that waits makes it ready, and
`readyQueueInsert` wakes an idle processor (an IPI) to run it. But the
sender, in a round trip, waits for the answer at once: its own processor
would have been free a microsecond later. Each message paid an IPI, an
idle processor's way out of `hlt` (under KVM, a vCPU the host must wake)
and the big lock passed between processors, twice per round trip.

**Fix.** A send that wakes a waiting receiver says so (`sync_wake` in
`struct cpu`, around its `V` in `ipc.c`): the receiver is noted as the
processor's `wakee` (the futex's mechanism, mynos-ofy3) instead of an
IPI. When the sender blocks, `sched()` runs the receiver on the same
processor; if the sender goes on running, processor 0's next tick (1 ms)
wakes an idle processor for it (`wakee_idle`). Interrupts' wake-ups
(drivers) and futexes' still wake an idle processor at once.

x86-64, KVM, four processors: IPC round trip 4 B 7.32 to 3.07 µs (one
processor: 3.02), 4 KB 15.3 to 10.3; `/tmp` written 381 to 465 MB/s
(one: 607), a file made 91 to 68 µs (45), a program started 8.4 to 7.3
ms (6.8); bench's system score 623 to 808. OCaml domains unchanged
(par.byte: 0.07/0.08/0.04 s).

**What was tried and left.** The same deferral for futexes brought the
thread switch from 3.45 to 0.91 µs, but two and four domains on four
processors went from 0.08 and 0.04 s to 0.12: a futex's waker often goes
on running (OCaml's stop-the-world leader spins), and a woken thread
then waited for the tick instead of taking an idle processor. The rest
of `/tmp`'s gap is elsewhere (mynos-23lz).

**Lesson.** On several processors "a thread became ready, wake an idle
processor" is right for parallel work and wrong for a conversation: the
call that wakes knows which it is, the scheduler does not.

## 2026-11-29 — Where four processors' time goes: counters in the kernel

**Symptom.** After mynos-ccl7, x86-64 under KVM was still slower on four
processors than on one for a futex's thread switch (3.45 µs against
0.88), `/tmp` (465 against 607 MB/s written) and a file made and
removed (68 against 45 µs) (mynos-23lz). The suspects were four: the
IPIs to idle processors and their way out of `hlt`, the big lock passed
between processors, TLB shootdowns of the kernel's half, and wake-ups by
other paths than a send.

**Measured, not guessed.** The kernel now counts (`kstat.h`, read whole
with `mynos_trace(MYNOS_TRACE_COUNTERS)`): the big lock's waits and their
cycles per processor, IPIs sent and received, shootdowns of either half
and the wait for them, thread switches, switches to idle, threads that
changed processor, and every wake-up: by which path (send, recv, futex,
port, other), whether it first ran on the processor that woke it, and
the time from ready to running. `tests/smp/kcount` prints them around a
command; `tests/smp/smpwork.byte` runs bench's system measures one at a
time, N times. Per operation, KVM, four processors against one:

| | 4 / 1 | woken on another processor, and its wait | big lock waited | shootdowns |
|---|---|---|---|---|
| thread switch (futex) | 3.64 / 0.93 µs | 0.98 (futex), 1.9 µs each | 0.80 µs | 0 |
| IPC round trip 4 B | 3.48 / 3.32 µs | 0.02 | 0.16 µs | 0 |
| IPC round trip 4 KB | 10.2 / 9.4 µs | 0.01 | 0.39 µs | 0 |
| `/tmp`, 1 MB written | 2287 / 1737 µs | 66 (port), 2.0 µs each | 258 µs | 0.08 |
| `/tmp`, 1 MB read | 2970 / 2420 µs | 70 (port) | 235 µs | 0.08 |
| a file made, removed | 75 / 46 µs | 4 (port) | 13.6 µs | 0 |
| a program started | 25.0 / 24.7 ms | 86 (port), 1.8 (recv) | 1.8 ms | 12 of the kernel's half, 15 µs each |

**Cause.** Two, and the TLB is not one of them (under one shootdown per
10 MB of `/tmp`; a program's start has twelve, 0.8% of it):
1. **A wake-up on another processor** costs about 2 µs from ready to
   running (an IPI, a vCPU out of `hlt`), and the woken processor then
   waits for the big lock that its waker still holds (most of the lock's
   waits). A futex's waiter is always woken so (another processor
   idles), and its waker blocks at once.
2. **`/tmp`'s requests are connections**: each (16 KB of a file, or a
   file made) connects to the service's port. `connectToPort` wakes the
   listening service with an IPI to an idle processor, although the
   connector blocks the next instant (`privP`), as a send's sender did
   before mynos-ccl7: half the port's wake-ups go elsewhere, and with
   them the service: 133 threads a MB change processor.

**Fix.** None yet: this was the measurement (the owner's request). The
candidates, in order: `connectToPort`'s wake-up as a send's
(`sync_wake`: the connector always blocks), a few lines; then an idle
processor that polls the ready queue a while before `hlt` (Linux's
haltpoll), which a futex's waker would find without an IPI; the
shootdowns can stay.

**Lesson.** Counters first: of four plausible causes, the one that
looked the most expensive (the kernel's shootdowns to every processor)
is noise, and the biggest (`/tmp`'s connections) was not on the list.
The counters stay in the kernel: two `rdtsc` a switch, bench unchanged
within its noise on one processor.

## 2026-11-29 — A connection's two wake-ups, on the processor that waits

**Symptom.** The counters above: `/tmp`'s connections woke the listening
service, then the connector, on another processor by an IPI, half the
time each, though the side that wakes blocks the next instant.

**Fix.** Both of `port.c`'s wake-ups as a send's (`sync_wake`, mynos-ccl7):
`connectToPort`'s (the connector blocks in `privP` at once) and
`listenPort`'s (its server most often waits next for the first message;
if it goes on, the next tick gives the connector to an idle processor).
With only the first, the remote wake-ups halved and the time did not
move: the second one brought the pair back together.

**Measured.** Wake-ups on another processor in `/tmp` from 66 a MB to
0.3; IPIs from 134 a MB to 0.3; the big lock's waits from 258 to 60 µs a
MB. bench, x86-64 under KVM, four processors, the two kernels in turns
three times each on a loaded host (another session compiling): `/tmp`
written 400 to 520 MB/s, read 305 to 379, a file made and removed 79 to
53 µs (one processor: 46), a program started 8.4 to 7.6 ms, the system
score 684 to 768; IPC and OCaml's domains unchanged. What stays is the
futex's thread switch (an idle processor's `hlt`: idle polling, if ever).

**Lesson.** A rendezvous wakes the other side and waits for it: every
such call (a send, a connection, its answer) should say so to the
scheduler, or four processors pass the work around by IPI.

## 2026-11-29 — SDL 1.2 on MyNOS: a window and keys for DOSBox

**What.** DOSBox (doc/decisions/dosbox.md, mynos-qih6) needs SDL 1.2.
SDL 1.2.15 itself, given two MyNOS drivers (`ports/dosbox/sdl`): video,
a window of displayd (display/1, pixels shared, 32 bits a pixel, as
NetSurf's surface), and events; audio, a soundd stream. A test program
(`sdltest`, built by `ports/dosbox/inside.sh`) opens a 320x200 window in
8 bits: SDL's shadow surface converts the palette, the colours are right,
the title too. Keys arrive as SDL keysyms with press and release: a
letter, Shift and a letter, arrows, Ctrl-C, Page Down, Delete, Escape.

**Found on the way.**
- SDL's `config.sub` is 2012's and does not know `*-linux-musl`:
  automake's replaces it.
- GCC 14 makes errors of what 2012's C was allowed (incompatible pointer
  types, an int as a pointer, implicit declarations): warnings again.
- display/1's keys are their text: F1-F12, Shift, Ctrl and Alt alone,
  and Alt and a key never arrive (consoled sends no sequence for them).
  DOS programs want them: a raw key event in display/1 (mynos-qih6.6).
- The C++ compiler for musl cannot be built inside an image's layer
  here: GCC's build takes gigabytes, and `/home` had 4 GB. The image
  (`tools/containers/dosbox`) builds musl-cross-make's toolchains with
  their work in a volume of the host's `/tmp`.

**Lesson.** Port the real library and give it MyNOS's drivers: SDL does
the conversions, the shadow surface and the events' queue itself; what
MyNOS has to say is a window, its pixels and its keys.

## 2026-11-29 — DOSBox runs on MyNOS x86-64

**What.** DOSBox 0.74-3, built by `ports/dosbox/build.sh` with
musl-cross-make's g++ 14.2 (static libstdc++, libmynos at 0x40000000):
one 3.7 MB program. In the graphical session, `/disk/dosbox/dosbox`
opens its window (640x400), reads its configuration, mounts `/disk/dos`
as C:, and runs DOS programs: a `.COM` that prints through int 21h, one
that draws in mode 13h (320x200, 256 colours, through SDL's shadow
surface and normal2x), one that plays 440 Hz on the PC speaker for a
second: QEMU's Sound Blaster recorded it (through DOSBox's mixer, SDL,
the `mynos` audio driver, soundd). A C++ test (iostream, an exception, a
std::thread) runs too.

**Found on the way.**
- DOSBox's `SDL_Init` asks for the CD-ROM: SDL built without it fails
  ("SDL not built with cdrom support"). SDL's dummy CD-ROM and joystick
  drivers find no device and let it go on.
- MyNOS's sh passes an empty `$1` as an argument (DOSBox mounted `""`),
  and has no `if`: no launcher script. DOSBox reads
  `$HOME/.dosbox/dosbox-0.74-3.conf` itself, and sh's HOME is `/disk`.
- DOSBox's static data is 48 MB (its dynamic core's cache): far over the
  i386's 4 MB for a program. It is for the 64-bit MyNOS (the owner's
  call, 2026-11-29).

**Lesson.** A big C++ program needed nothing new of the kernel: the
work was SDL's drivers and a C++ compiler for musl.

## 2026-11-29 — Keys as they are: scan codes to the windows that ask

**Symptom.** A window of the graphical session got a key as the text it
types (and its release): F1-F12, Alt and a key, Shift, Ctrl and Alt
alone never arrived, since consoled sends no text for them. DOSBox, and
any emulator, wants the keyboard as it is (mynos-qih6.6).

**Fix.** Every keyboard of MyNOS (the PC's, virtio's, USB's through
usbd) reaches consoled's `scancode()` as scan code set 1. There, with a
new raw-mode bit, `CONSOLE_SCANCODES` (`mynos_consoleKeyScancodes`),
each byte also goes into the input as `ESC [ > code k` (0x80 on a
release, 0xE000 + the byte for the grey keys; not the keyboard's fake
shifts), before what the key types. displayd asks for it, and passes it
on as a new event, `scan` (display/1's 8), only to a window that asked
with a new request, `raw_keys` (15): no program sees anything new
unless it asks. `Display.raw_keys` and `Display.Scan` in OCaml; SDL's
`mynos` driver asks, and makes its keysyms from the scan codes (a US
keyboard's), the text events ignored then; with an older displayd it
falls back to the text.

**Checked.** `sdltest` gets F1, F10, Shift alone, Ctrl alone, Alt and
X (with Alt's modifier), the keypad's 5, each pressed and released.

**Lesson.** Add a new kind of event as something a client asks for: the
programs built before it never see it.

---

## 2026-11-29 — ScummVM runs on MyNOS x86-64

**What was done.** ScummVM 2026.4.0 (mynos-n34g, doc/decisions/scummvm.md)
on the DOSBox port's pieces: the mynos-dosbox image's musl g++, SDL 1.2.15
with MyNOS's drivers, taken by their path from ports/dosbox/sdl. ScummVM's
own configure still takes SDL 1.2; with `--disable-all-engines` and eight
engines, zlib and Ogg Vorbis built static beside it, it compiled and
linked the first time: 10.3 MB, at 0x40000000 as every MyNOS program.

**How it was checked.** `ports/scummvm/check.sh` boots MyNOS headless on
try.sh's disk (three freeware games from ScummVM's site), opens terminal
windows in the graphical session through the QEMU monitor, runs
`scummvm --add`, the launcher, then each game; the focused window's close
box is found on the screen dump by its colour, so the steps do not depend
on where the windows cascade. The Sound Blaster is recorded: each game's
music is there (RMS per five seconds).

**What MyNOS lacked.** Two calls of libmynos, both found by ScummVM's
POSIX file code and fixed on v1.x first (doc/JOURNAL.md): `access` made a
Linux call the kernel lacks (ENOSYS: every file unreadable), and
`mkdir("/disk")` gave EBUSY instead of EEXIST, so ScummVM could not make
$HOME/.config/scummvm and kept its settings nowhere. The second one
showed only as "Default configuration file missing" at every start: the
program ran, its state was lost.

**Lesson.** A port that runs is not a port that works: look at what it
leaves on the disk after it quits.

---

## 2026-11-29 — ScummVM: a save, a restore, and a voice

**What was checked.** Beneath a Steel Sky on the headless machine, one
step at a time (a small driver of the QEMU monitor, a screen dump after
each step): F5 opens the game's panel (the raw keys, mynos-qih6.6, made
that possible the same afternoon), a game saved under a typed name,
Foster walked off, the game restored with him back where he was. After
the machine was off, `mdir` showed SKY-VM.001 and SKY-VM.SAV under
`/disk/.local/share/scummvm/saves`.

**Speech, without ears.** The CD version (bass-cd-1.2, 70 MB) was run
twice on soundd's recording: music and effects at 0, speech at 255, then
everything at 0. The first intro is loud (RMS 4300-8400 every five
seconds), the second silent: what is heard is the voice. (soundd pauses
in silence, so the recording is shorter than the session: its timeline
is the card's, not the clock's.)

**A false alarm.** The save's name, typed by tools/type-keys.py (50 ms a
key), came out "MNSne" for "MyNOS one". At 300 ms a key it was whole. The
panel's loop keeps a single key (`_keyPressed = event.kbd` in
engines/sky/control.cpp): two keys in one pass, the first is lost. The
engine's habit, on any system; MyNOS delivered every key.

**Lesson.** Before blaming the new driver, read how the program takes
its input: a slot of one is a design, not a bug.

## 2026-11-29 — "Everything freezes" with ScummVM: the window, not MyNOS

**Symptom.** The owner started `/disk/scummvm/scummvm` from try.sh and
everything stood still, the clock in the bar too; DOSBox the same.

**Diagnosis.** DOSBox's session found it (mynos-qih6.7): at the freeze
the QEMU monitor answered, its screen dump showed the machine going on,
the clock advancing, every processor idle; QEMU's main thread was at
100%. Under QEMU 10.2's GTK window the Sound Blaster's DMA, while it
runs, keeps the main loop busy and the window is not redrawn. Headless,
or in SDL's window, the same sound costs a few per cent. Here, with
ScummVM in GTK's window and `SOUND=pa`, it did not freeze for two
minutes: how much the window suffers depends on the host.

**Fix.** try.sh asks for `-display sdl` when there is sound
(`QEMU_DISPLAY=gtk` to keep GTK's), as DOSBox's try.sh, and as
run-demo.sh and run-mynos.sh have done since 2026-11-22 (8584c6d,
JOURNAL.md: "QEMU's GTK window froze with the sound card playing"):
the ports' try.sh call run-qemu.sh directly and missed it.

**Lesson.** A frozen picture is not a frozen machine: ask the monitor
first (`info status`, a screen dump) before reading the guest's code.
And search the journal for the symptom: this one was already there.

## 2026-11-30 — try.sh: a CD's read-only folders, and rm refused

**Symptom.** `GAMEDIR=../TMP_scumm/MONKEY1/ ports/scummvm/try.sh` stopped
at once: `rm -rf build/scummvm-x86_64/vm` "Permission denied" inside
`games/shadow_of_the_comet/musee`, a game of the run before.

**Cause.** That game's folder came from a CD, its folders dr-xr-xr-x;
`cp -r` keeps the modes, and rm cannot empty a folder it cannot write.

**Fix.** try.sh: `chmod -R u+w` on the work folder before removing it,
and on the games after the copy (writable on the host, and so on /disk:
a game's saves next to it). Found by the owner, diagnosed by the dosbox
session.

**Lesson.** What is copied from read-only media must be made writable at
once, or the clean-up of the next run is the one that fails.

## 2026-11-29 — Arcade Volleyball: DOSBox's `cd` refused every folder

**Symptom.** The owner's Arcade Volleyball (AV.BAT: `md AV`, `tunz
av.zip AV\`, `cd AV`, `Av.exe`) went back to the prompt at once,
"Thank you for playing". By hand: `md AV` made the folder, `dir` showed
it, `cd AV` said "Unable to change to: AV.".

**Diagnosis.** DOSBox's `localDrive::TestDir` takes a folder that
`stat` calls a directory *and* that `access(F_OK)` finds. The dosbox
branch's libmynos still had musl's access, the Linux call, which the
kernel lacks: ENOSYS, so no folder was ever enterable, and the game was
never unpacked where AV.BAT looks.

**Fix.** next's libmynos (access on stat's modes, mynos-n34g.1, found
for ScummVM) merged into dosbox. AV.BAT now unpacks, enters AV and the
game's menu comes up.

**Lesson.** The same gap showed up in two ports on the same day: a
musl call the kernel lacks fails quietly as ENOSYS. Fixes found for
one port belong on next at once, and the other ports' branches merge
next often.

## 2026-11-29 — "MyNOS freezes" with DOSBox's sound: QEMU's GTK window stops drawing

**Symptom.** The owner's try.sh, with sound: DOSBox's window black, the
Terminal stopped at its first lines, the clock still. Never headless,
never with SOUND=, and the ScummVM session's GTK run did not freeze.

**Diagnosis.** At the freeze, QEMU's monitor answered (`VM status:
running`), its screendump showed DOSBox at its prompt and the clock
going on, the four processors in HLT: MyNOS was fine. QEMU's main
thread was at 80-100% of a host CPU, in its main loop (gdb: in
`main_loop_wait`). The same measure, here, with the GTK window and
SOUND=pa: the main thread at 100% from the moment the Sound Blaster
starts until 20 s after the last sound, when soundd pauses the card
(then 2%); headless with the same sound 1%; with `-display sdl` 2-7%
while DOSBox plays all the time.

**Cause.** QEMU 10.2's GTK display with the SB16's DMA running: the main
loop spins and the GTK window is not redrawn (QEMU's own matter; the
exact source not found, it has no symbols here). DOSBox's SDL plays
continuously, its silence too, so soundd never pauses the card and the
window never comes back.

**Fix.** It was known: JOURNAL.md, 2026-11-22, "QEMU's GTK window froze
with the sound card playing" (8584c6d), where run-demo.sh and
run-mynos.sh took SDL's window with sound. The ports' try.sh call
run-qemu.sh directly and missed it: `ports/dosbox/try.sh` (and
scummvm's) now choose as run-demo.sh does, `QEMU_DISPLAY` included.

**Lesson.** "The machine froze" under QEMU: ask the monitor before
believing it. A screendump that moves while the window doesn't is the
window's problem, not the guest's. And search the journals for the
symptom first: this one was a week old.

## 2026-11-30 — consoled's description and Console.Protocol, apart

**Symptom.** The suites on the dosbox branch, all three architectures:
one check failed, `console-described` (lane f), everything else passed.

**Cause.** The raw keys (mynos-qih6.6) gave consoled's `mode` request a
new bit, 16, and its description in consoled.c said so; OCaml's
`Console.Protocol`, which the check compares with what consoled
describes, still had the old text.

**Fix.** console.ml's `mode` text as consoled's. Lane f again on i386,
x86_64 and aarch64: `console-described` ok.

**Lesson.** A protocol described twice (C service, OCaml module) is
changed twice; the suite's `*-described` checks are there to say so.

## 2026-11-30 — ports/sdl: one SDL for the ports

**Why.** SDL 1.2 with MyNOS's drivers was DOSBox's (`ports/dosbox/sdl`,
its patch, its build in DOSBox's inside.sh), and ScummVM built it again
from DOSBox's files with a copy of that build (mynos-n34g.2).

**Change.** `ports/sdl`: the two drivers, the patch that makes SDL know
them, `build.sh ARCH` (SDL's tarball in build/sdl-src, its hash fixed)
and `inside.sh` (in the mynos-dosbox container) make
`build/sdl-ARCH/inst` (libSDL.a, its headers, an sdl-config) and
`build/sdl-ARCH/stage/sdltest`, again only when a driver changed (a
second build: 2 s). `ports/dosbox/build.sh` calls it first and builds
DOSBox on that `inst`; a DOSBox tree configured on its old, own SDL is
configured again. No i386 in either: the 4 MB.

**Checked.** x86-64 and AArch64 built; DOSBox under QEMU (x86-64): its
prompt, C:, `dir`.

**Lesson.** The second user of a library is the moment to give it a
place of its own; the third would have copied the copy.

## 2026-11-30 — The RAM disk in memrofsd alone (mynos-dbrv.1)

**Why.** Since 2002 the kernel mapped the RAM disk read-only in every
process: on the i386 right after the program, at 0x40400000, which is
what held a program to 4 MB; memrofsd is the only reader
(doc/decisions/program-memory.md).

**Change.** A native call, `ramdisk` (40; drivers only): what 0 maps it
into the caller and returns its address (the same mapping when asked
again), what 1 its length. spawn maps it no more, on the three
architectures; memrofsd asks for it at start (`mynos_ramdisk`, in place
of `MYNOS_RAMDISK`). The i386 puts it at 0xB0000000 (its page tables
built once, as before); the 64-bit kernels at 256 GB, as before, now in
memrofsd's space only. The frames stay the module's: never counted,
never freed (`isRamdiskFrame`, `isRamdiskPT`, unchanged).

**A test that passed by accident.** abi's first version checked that a
program cannot have the RAM disk. The 64-bit suites failed it: abi is a
boot module, and boot modules have the io privilege, so the call gave
it the RAM disk, rightly. The i386 passed it, wrongly: abi had just
filled its 3 GB with 64 MB reservations, whose page tables stay after
`munmap`, and 0xB0000000's directory entries were taken: the mapping
failed. The check now asks for the RAM disk early, and wants its magic
and the same address twice.

**Lesson.** A check that passes on one architecture and fails on the
others may be the wrong check on all of them: here i386's pass was the
bug in the test.

## 2026-11-30 — Out of memory: the process ends, not the system (mynos-dbrv.4)

**Symptom.** None seen yet, read in the code before step 2 and 3 let
programs ask for much more (doc/decisions/program-memory.md): a page
fault with no free frame was `KPANIC("full memory!")`; and on the 64-bit
kernels the frame allocators returned 0 when there was none
(`pmem_findAFreePhysicalPage`'s "none") and nobody looked: spawn
(`new_frame()`, `new_space()`, the tables of `arch_pte_make_in`), fork
(`arch_space_fork`) and the fault paths (`arch_cow_window`) would have
mapped physical page 0 into a process. createProcess's comment said
that spawn "leaks the pages it took" when memory ran out halfway.

**Fix.** A fault with no frame for a user address ends the faulting
process (`__mem_outOfMemory`: SIGKILL, "out of memory"), the system goes
on; `arch_cow_window` returns NULL when there is no frame, its callers
end the process the same way. 64-bit spawn checks every allocation and,
on failure, frees the space it built (`freeSpace`), its kernel pages and
its linear map, and fails; `new_space` and `arch_pte_make_in` return 0
and NULL. 64-bit fork stops, frees the child's tables and references
(the parent's pages, left copy-on-write with one reference, become
writable again at their next write), and returns -ENOMEM. The i386's
spawn checks the free frames before it takes any (its loader, rewritten
in step 2, cannot give back); its fork already failed cleanly.

**Checked.** A one-off program (not in the suites: it would take the
whole machine's memory under the other tests): a child touches 1 MB
after 1 MB until it dies, twice, then `echo` in sh. x86-64 (256 MB) and
AArch64 (192 MB): "process 23 killed: out of memory", the child killed
by signal 9, twice at the same address (the first child's frames came
back), sh answers. The i386 (64 MB): the same, and sh, which faulted
at that moment, was killed too; init started it again.

**Lesson.** Whoever asks for the last page is not always the one that
took the others: Linux chooses the largest process; here that is
mynos-dbrv.5.

## 2026-11-30 — No ceiling on a program's image (mynos-dbrv.2)

**Change.** The i386's loader built the image under one page table
(4 MB), in one piece of the kernel's space as large as the program; it
now builds it a page table at a time, as many as the image needs, from
the first user entry up to the stacks' tables (each table's pages in a
piece of at most 4 MB of the kernel's space, the segments' file bytes
copied into that piece, the kernel's mappings dropped after). The
64-bit kernels drop `PROGRAM_MAX` (256 MB, a bare check): an image ends
below the RAM disk's place, 256 GB. A segment's size is checked against
the space left after its address (no wrap-around).

**Checked.** abi got 8 MB of bss (its image 8.5 MB, twice the i386's
old limit) and a check that writes at both ends of it. Suites: all
passed on the three.

**Not yet.** The bss is still allocated and zeroed at spawn: an 8.5 MB
program takes 8.5 MB of RAM at once (step 3, mynos-dbrv.3).

## 2026-11-30 — DOSBox on the 32-bit MyNOS

**Why it could not.** A 32-bit program had 4 MB; DOSBox's image is
52 MB (48 of them bss). With steps 1 and 2 of
doc/decisions/program-memory.md it has none.

**Change.** `ports/sdl` and `ports/dosbox` build for the i386 again
(musl-cross-make's i686-linux-musl, the tree the repository's own);
DOSBox's configure enables its dynamic x86 core there. `try.sh i386`
gives the machine 512 MB.

**Checked.** QEMU (KVM, 512 MB), headless: the DOS prompt, C:, `dir`,
Arcade Volleyball's menu. The console shows "Linux syscall 383 not
implemented": statx, which musl tries before stat; harmless.

## 2026-11-30 — The bss on first use (mynos-dbrv.3)

**Why.** With no ceiling on an image (dbrv.2), a program's bss was still
allocated and zeroed at spawn: DOSBox took its 48 MB of bss at once,
used or not.

**Change.** On the three architectures the loader gives frames to the
pages up to the segments' last file byte (copied in, the rest zero) and
marks the pages after it `PF_LOGICAL_PRESENT`, as the stack's: a zeroed
frame at the first touch. The i386 takes, for each 4 MB page table, only
the prefix of pages with file bytes from the kernel's space; its
free-frame check before a spawn counts those only.

**Checked.** abi (8 MB of bss, two pages touched) asks for its own
statistics (`mynos_procstat`): under 4 MB in memory (it was over 8).
Suites: all passed on the three.

## 2026-11-30 — The main thread's stack: 8 MB, a guard page (mynos-dbrv.6)

**Why.** The owner asked whether a process's stack was held to 1 MB: it
was, `USER_STACK_NPAGES` 256, on the three architectures. Past it the
process died, or, if mmap's first fit had put a region right below it,
wrote into that region unnoticed.

**Change.** 2,048 pages, 8 MB, Linux's default, still on first use (it
costs page tables, not frames); one more page below it reserved in the
process's linear map and never mapped: mmap cannot hand it out, a stack
past its end faults there (SIGSEGV). libmynos's getrlimit(RLIMIT_STACK)
says 8 MB (`MYNOS_STACK_BYTES`; it said "unlimited").

**Checked.** abi: a recursion 1.5 MB deep (it was fatal); on the 64-bit
kernels a child recursing without end dies of SIGSEGV (not on the i386:
its suite machines have 32 MB). Suites: i386 and x86_64 all passed;
aarch64 failed three virtio checks of lane c, which passed when the lane
ran alone (an emulated machine's timing under three suites).

## 2026-11-30 — Out of memory: the largest process ends (mynos-dbrv.5)

**Symptom.** After step 4, on the i386 with 64 MB, a child eating memory
was killed, and so was sh, which happened to fault at that moment.

**Change.** A page fault from user mode with no free frame: first, if
processes have ended whose memory is not freed yet, the thread yields
until it is (`zombiesPending`, `sched()`); then `oomKillLargest`
(process.c) ends the process with the most pages in memory, never init
nor a driver, and the thread yields until frames are back and retries
the access; if the largest is itself, it ends. Faults from the kernel
(copy_user in a system call, perhaps under a lock) do not yield: the
caller ends, as in step 4.

**The first version was wrong.** Without the wait for ended processes,
a hog that died left its frames to the reaper, the next fault (sh's)
found no frame, and sh, now the largest alive, killed itself.

**Checked.** By hand on the i386 (128 MB, about 45 MB free): A takes
25 MB and sleeps, B asks for 30: "process 23 (oom2) killed: out of
memory, the largest (6424 pages)", B exits 0, sh answers. The single
hog of step 4: only it ends, sh lives. httpd ended by itself (exit
code 0) in one run while memory was at zero: an allocation of its
failed, not a kill.

## 2026-11-30 — ScummVM on the 32-bit MyNOS

**What changed.** ScummVM was 64-bit only: an i386 program had 4 MB, image
and bss together, and ScummVM's common code alone takes more. Next's
memory work (mynos-dbrv) took that ceiling away (step 2) and gave the bss
on first use (step 3) and an 8 MB stack (step 6). The port needed nothing
but its architecture: i686's compiler in inside.sh, the sources' tree
(`.`) for the i386 in build.sh, try.sh and check.sh, 512 MB as DOSBox's.

**Checked.** `check.sh i386` gives the 64-bit screens: the three games
added, the launcher, Lure through its intro, Beneath a Steel Sky's first
room, Queen's title; the Sound Blaster's recording has their music.
The program is 11.4 MB, static. On the same day the 64-bit checks ran
again on next's new kernel (cea33eb): unchanged.

**Lesson.** A limit written into a decision ("64 bits only: the i386's
4 MB") should say what it waits for: when the kernel's work removed it,
the port was a three-line change.

## 2026-11-30 — Native packages (mynos-6mlv)

**Why.** DOSBox, ScummVM and the browsers' services are programs for one
processor each, of megabytes; the packages' repository is git, whose
history keeps every archive (doc/decisions/binary-packages.md).

**Change.** index-2.json (format 2) beside index.json (left at format 1:
MyNOS 1.0's pkg refuses another); native entries with an archive per
processor, by URL (a GitHub release's asset), .tar.gz. Http follows
redirects, credentials dropped across hosts. Gzip: a C inflater
(puff.c's way) as a primitive behind its own module, so that packages
linking mynos.cma still start on 1.0.1's runtime. pkg installs a native
package where it is, its commands as `#!!PROGRAM ARGS` scripts (a new
form of sh's: no script path passed), its configuration if absent, its
services in /disk/pkg/services, which init starts at boot (start lines
of /disk/pkg programs only). Tools: pkg-build-native.sh,
pkg-publish.sh's release assets. DOSBox's and ScummVM's specs.

**Found on the way.**
- With `#!PROGRAM`, sh passes the script's path to the program (the
  bytecode packages' commands tell themselves apart by it): DOSBox would
  have taken /disk/bin/dosbox for a program to run. The test program
  passed anyway (it ignored arguments): now it fails on any, and the
  commands use `#!!`.
- The x86-64 and AArch64 trees are filled from git's index
  (build-x86_64.sh): a new file not yet added is missing there, and
  their build fails while the i386's passes.
- ScummVM's datadir is compiled in (/disk/scummvm/data, try.sh's);
  rather than a copy of its data outside the package (stale after an
  upgrade), its command passes `--extrapath=/disk/pkg/scummvm/data`.

**Checked.** Lane g on the three processors: pkghello through two
redirects, gzip, command, configuration, service; init at boot (i386, by
hand), a driver line refused; DOSBox and ScummVM from their packages on
x86-64 (Lure of the Temptress). pkg-publish.sh against a fake gh.

- pkg-publish.sh's first version took the native packages from NATIVE
  alone: publishing one new package would have dropped the others from
  index-2.json (and their assets at the next publication). NATIVE's
  packages now replace those of the same name, the others stay, and only
  the archives the release lacks are uploaded (a fake gh keeping its
  assets: one package added, one archive uploaded, nothing deleted;
  published again, nothing at all).

**Lesson.** A test program must refuse what it does not expect: one
that ignored its arguments let the script-path bug through.

## 2026-11-30 — The emulators native on the Pis: a bytecode package's native build

**Why.** The owner asked whether MSX and ZX Spectrum could be published
native for AArch64 alone: what `pkg optimize` compiles on a Pi (with the
35 MB toolchain on its card, and minutes), done once on the host.

**Change.** `tools/pkg-build-ocaml-native.sh` (dev-aarch64's cross
ocamlopt) turns a built bytecode package into a native one of the same
name and version: its data, documentation and sources kept, its sources
compiled. Pkgdb lets a native entry for this processor take the place of
a bytecode one of the same name. Commands that tell themselves apart by
their script's name are `#!` scripts again (`"script": true`): the
program gets the path where the bytecode got it.

**Found on the way.** pkg-build-native.sh took a spec's first command
with `${BINARIES%% *}`: a generated spec whose BINARIES began with a
space gave "", no processor was found from its ELF, and the package was
skipped without a word. Now `set -- $BINARIES`, and an unknown processor
is an error.

**Checked.** AArch64 under QEMU, a repository of the bytecode packages
and these two: index-2.json, 33 packages; `pkg info zxspectrum`: native
code for aarch64; both installed native, `zx128` and `msx2` as `#!`
scripts; the programs start and find their files. Lanes g, d and i on
the three processors.

## 2026-12-01 — Viewers of the screen in displayd, and screenshot (mynos-c9g3.2)

**What.** display/1 has viewers (cases 16-21): a program reads the
screen as composed (`changes` waits for the rectangles composed again,
`frame` copies a rectangle) and, with input, types and points as the
keyboard and the mouse do (`inject_keys` in the console's raw format,
`inject_pointer`). The top bar says SHARED, or REMOTE, while one is
open. `screenshot` (on the RAM disk) is the first viewer; vncd, the
display over the network (mynos-c9g3), the next. tests/viewer checks it
from inside, in lane c; it passed on the three processors.

**Choices.** `changes` keeps its channel as `next_event` does, so a
viewer waiting blocks nobody. Damage is merged when rectangles touch,
16 at most per viewer, then the whole screen. Keys go through the same
function as the keyboard's (the keys thread's handling of one key, now
`deliver_key`): releases and scan codes reach games and emulators.

**Found.**
- `gui check` compares displayd's description with display.ml's shape
  by shape: an OCaml request of five ints is nested pairs and triples,
  and the C notation must say the same nesting (the bytes on the wire
  are the same either way).
- `screenshot` linked unix.cma without `-noautolink`: MyNOS's ocamlrun
  cannot load dllunix ("dynamic loading not supported"); it needed only
  a sleep, `Mynos.sleep`.
- A PNG's CRC and Adler are 32 bits: Int32, as an int is 31 bits on the
  i386 (as packages/retro/png.ml).
- The three suites at once failed the graphical session's timed clicks
  on i386 and aarch64 (another boot's ghost in the System window, Files'
  copy, the image viewer's Back): lane d alone passed on both.

**Lesson.** A protocol described in two languages is checked by
comparing the descriptions; it caught the nesting at once.

## 2026-12-01 — vncd: the screen over VNC, through SSH (mynos-c9g3.3)

**What.** `vncd` (on the RAM disk) serves RFB 3.8 to connections from
127.0.0.1: another machine comes through `ssh -L 5900:127.0.0.1:5900`
and nettools 1.1's sshd (doc/decisions/remote-display.md). The screen
from display/1's viewers, raw pixels in the client's format, updates of
what changed; the client's keysyms typed as consoled's raw mode types a
key (scan code, text, release), its pointer and wheel as the mouse's.
`-a 10.0.2.2` admits QEMU's host, for tests/vnc/rfbtest.py (an RFB client
of Python's standard library, lane c): passed on the three processors;
through `ssh -L`, by hand, the same, a direct connection refused.

**Found.**
- An int is 31 bits on the i386: a keysym's test `k land 0xFF000000`
  did not compile (`k lsr 24 = 1` does), and a 32-bit pixel of a shifted
  format is computed in Int32.
- tests/viewer's "nothing changed within 0.3 s" failed once on x86-64:
  the top bar's clock is composed again every second. The check now
  allows the top bar.
- The graphical session's timed check "another boot's service, a ghost"
  (the System window) failed again on i386 with three suites at once,
  and passed again alone.

**Lesson.** A test that says "nothing happens" must know what in the
system happens by itself: a clock ticks.

## 2026-12-01 — vncd too slow to point with: measured, then only the tiles that differ (mynos-c9g3.6)

**Symptom.** The owner's first try (TigerVNC through `ssh -L`, QEMU):
the window opened, but "the mouse does not move", and the screen's
changes came very late.

**Diagnosis.** Measured with an RFB client of a few lines (QEMU, KVM):
a whole screen (3 MB) 4.2 s direct, 7 s through SSH; a pointer moved,
until its update, 1.1 s direct, 2 s through SSH, each 206,704 pixels.
With a virtio network card: 0.1 s and 0.07 s. Through SSH with virtio:
3 s and 1.1 s.

**Cause.** Three things together. The pointer is in the frames, so it
moves only when an update comes. A window draws itself again whole on a
mouse event, so every move composed 800 KB, which vncd sent. And the
paths are slow: QEMU's NE2000 carries about 0.75 MB/s, sshd ciphers in
bytecode at about 1 MB/s.

**Fix.** vncd keeps a copy of what the client has and of a composed
rectangle sends only the 16x16 tiles that differ (runs merged): twenty
moves over a window, 174 KB in all. A client that takes RFB's Cursor
pseudo-encoding draws the pointer itself: display/1's `own_pointer`
gives its shape and leaves it out of that viewer's frames (what the
pointer covers, kept as displayd draws it). Through SSH, twenty moves:
60 KB, the pointer at once in the client. For QEMU, `VIRTIO=1`.

**Lesson.** "Damaged" is what a program redrew, not what changed: a
remote screen compares before it sends. And measure the path before
blaming the code: the NE2000 cost 40 times virtio.

## 2026-12-01 — vncd kept a client that had gone; sshd native ten times faster

**Symptom.** Measuring through SSH on AArch64, a second RFB client was
refused ("one at a time") minutes after the first had closed.

**Cause.** MyNOS's sockets have no half close (mynos-3fk9): the client's
EOF reaches sshd's forwarded channel and stops there, vncd never sees
it, and OpenSSH keeps the channel open until the server closes.

**Fix.** A new client takes the place of the one before (closed, its
serving ended first), as a remote desktop for one person wants anyway.

**Measured too** (QEMU AArch64, emulated, through `ssh -L`): nettools
built native for AArch64 (tools/pkg-build-ocaml-native.sh) against the
bytecode: a whole screen 6 s against 60, a pointer's update 0.1 s
against 0.4. Its cipher was the cost; a Pi runs the native package.

**Lesson.** A protocol's end is part of the protocol: without half close
a relay must decide what an EOF means.

## 2026-12-01 — The screen in a browser: httpd's /screen (mynos-c9g3.4)

**What.** `http://MYNOS/screen` is a page whose RFB client (JavaScript,
about 250 lines, httpd/screen.html on the RAM disk) talks over a
WebSocket, `/screen/ws`, which httpd joins to vncd: the handshake (SHA-1
and base64 in OCaml, Int32 for the i386), the browser's frames unmasked
to vncd, vncd's bytes framed back, on a domain each way. Raw pixels,
the cursor drawn by the browser, a new size; keys as keysyms (a release
sends what its press sent, by the key's code), the pointer scaled to the
canvas, the wheel. Allowed as httpd's writes (QEMU's host, `httpd -w`)
and to 127.0.0.1 (`ssh -L` to httpd); Host and Origin must name the
server.

**Choices.** Our own client, not noVNC: memrofs, the RAM disk, is one
flat folder, and noVNC is modules in folders; raw, Cursor and
DesktopSize are all vncd sends.

**Checked.** tests/vnc/rfbtest.py's `ws` mode (the handshake's accept
compared with Python's SHA-1, then the screen, the cursor, REMOTE) in
lane c before the direct run; by hand, the page in headless Chrome
(driven by its DevTools protocol: a screenshot after a real wait, as its
virtual time does not wait for a WebSocket) showed the session.

## 2026-12-01 — Finding machines by broadcast without trusting the broadcast (mynos-3vfk.1)

- **Question.** The owner wanted the machines of a local network found by
  themselves, and asked how a broadcast could be filtered.
- **Answer.** It is not filtered: the broadcast only finds. Each
  announcement carries the machine's name and the fingerprint of its
  Ed25519 key, signed with it; a machine heard is *new* and cannot be
  called until `ipc trust` shows a short code made from both keys on both
  screens and the user accepts it. The connection is SSH's, so a forged
  address or a duplicate name gains nothing. An optional group secret
  (an HMAC on the announcement) keeps a classroom from seeing the next.
- **Checked.** netd's lwIP is built without `IP_SOF_BROADCAST`, so a UDP
  socket already sends to and receives from the broadcast address.
- **Lesson.** Discovery and trust are two separate steps; mixing them is
  where such protocols go wrong.

## 2026-12-01 — Remote IPC, phase 1: a bridge that needs no new SSH server code (mynos-3vfk.2)

- **Plan.** The decision proposed a subsystem of sshd, `mynos-ipc`, as
  sftp is. Reading nettools showed two things: sshd already forwards
  channels to this machine's own ports without `-F` (direct-tcpip,
  written for vncd), and nettools' ssh client opened session channels
  only.
- **Choice.** `ipcd` listens on TCP 7419 and takes connections from
  127.0.0.1 only; the importing `ipcd` logs in to the other's sshd and
  opens a forwarded channel to that port (`Ssh_client.open_forward`, 10
  lines over a shared `open_channel`). sshd did not change, and ipcd
  always speaks its frames over a byte stream, as it will over WireGuard.
  The price: ipcd lives in nettools, the package with SSH's client.
- **The bridge.** Frames: length, kind, channel, payload. One thread per
  forwarded channel on each side waits on it, so a call that waits holds
  no other back, and nothing assumes one reply per message (display/1's
  attach sends two). Read-only is checked on the exporting side, from
  the service's own description: `safe` requests pass, describe passes,
  and fs/1's `open` with flags 0, the one rule `safe` cannot express.
- **Found while testing.** The first version connected to the exported
  service at the channel's open; a channel whose only request was then
  refused made fatfs print `fs/1: recv: broken` (a client that connected
  and left without a word). The service is now connected at the first
  request that passes.
- **The registry.** Names were 20 bytes since 2002 (`MAXNAMELEN`);
  `classroom-pi-12/fatfs` needs more: 63. The list's entry (`name[24]`)
  grew with it, so the runtime's stub keeps its 128 entries off the
  thread's stack (9 KB).
- **Tested.** One machine importing itself through its own sshd (lane b,
  32 s), and two QEMU by hand, one reaching the other through the host,
  then the other stopped: the waiting program's error names the machine.
- **Lesson.** Reuse the piece that is already proven (the forwarding,
  tested against OpenSSH) before writing a new protocol inside SSH.

## 2026-12-02 — Pairing machines without giving them a shell; a lazy value forced by two threads (mynos-3vfk.5)

- **Trust and SSH.** The obvious way to let a paired machine in was to
  add its key to `/disk/ssh/authorized_keys`. That would have given it a
  shell and the files: trusting a machine to read `fatfs` read-only
  would have given it everything. sshd got a user of its own instead,
  `ipc`, checked against `/disk/ipc/peers` only and limited to a channel
  forwarded to ipcd's port; `start` and the sftp subsystem refuse it.
- **One key per machine.** The importing side needs a key to log in, the
  exporting side a key to announce; both are sshd's host key, so the
  code compares exactly the keys that the SSH connection will check.
- **Symptom.** In the first two-machine try, both ipcds printed `udp:
  CamlinternalLazy.Undefined` and no machine was heard. **Cause.** The
  UDP socket was a `lazy` forced by the listening thread and the
  announcing thread at once; OCaml 5 raises `Undefined` when a lazy value
  is forced while another thread is forcing it. **Fix.** main opens the
  socket before starting the threads. **Lesson.** A `lazy` shared by
  threads is not a lock: force it before they start.
- **Testing a broadcast in QEMU.** Each MyNOS on QEMU's user network is
  alone; `-netdev socket,mcast` puts several on one segment, without
  DHCP. `tools/net-peer.py dhcp` answers on the segment (Ethernet frames
  in multicast datagrams: it parses the DISCOVER and REQUEST and sends
  OFFER and ACK, 10.0.9.10 onwards), and `tools/run-qemu.sh` got NETDEV
  and MAC.
- **Again: pkill -f matched its own shell** (exit 144) while stopping
  the DHCP helper; `pgrep -f '^python3 tools/net-peer.py'`, anchored at
  the command's start, does not.

## 2026-12-02 — Remote windows: the translation moved out of the bridge (mynos-3vfk.3)

- **Plan.** The decision had the importing ipcd keep the program's
  window pixels (shared with it as with displayd) and send what each
  damage names.
- **Found.** `Mynos.recv` in OCaml copies every message into a string,
  a shared one too: ipcd would hold a snapshot, not the live pixels. A
  mapping needs a new runtime primitive, and pkg-build links packages
  against MyNOS 1.0.1's primitives (`tools/primitives-1.0.txt`): nettools
  would no longer start on 1.0.1.
- **Choice.** The pixels go by value, decided where they are drawn:
  `Display` knows its display's name (`MYNOS_DISPLAY`); for one that is
  not "display" it attaches by copy (displayd keeps the pixels: its
  window copy, which it had already, is the only buffer) and `damage`
  compares the window's 16 x 16 tiles with a shadow, sending the runs
  that changed in one `put`. Bigarray's structural comparison of two row
  slices is C's, so the comparison costs little even in bytecode. ipcd
  carries `put` as any request.
- **A cost found on the way.** displayd's windows belong to the process
  that called: through the bridge, the exporting ipcd. displayd's own
  cleaning (a dead owner) never comes for them, so ipcd does it: the
  importing side remembers each create's window with the program that
  asked, and destroys it there when the program ends; the exporting side
  destroys a lost link's windows.
- **Security.** Exporting `display` full gives the screen's viewers too
  (read it, type into any window). The mode `windows` lets through only
  a program's own windows and their events.
- **Tested.** Lane h: B refused as a viewer; B's window seen on A, A's
  key received by B, a 40 x 40 change seen, the window gone with its
  program. All passed the first time.

## 2026-12-02 — Two MyNOS in QEMU for the guide: QEMU's user network resets the segment; a trusted machine lost at its new address

**Symptom.** Trying the guide's QEMU section with no helper script:
one MyNOS had QEMU's user network and the multicast segment on one
emulated hub (DHCP and the Internet for both), the other the segment
only. Both got addresses (10.0.2.15, .16) and installed nettools from
GitHub; pairing worked; then most `ipc list pi400` failed, `connection
reset`. With `-net user,restrict=on`: `connection refused`, every time.
After a restart the machines had swapped addresses, and the PC still
went to the old one.

**Diagnosis.** A hub sends every frame to every port: slirp saw the
PC's SYN to the Pi, took it for a connection to the Internet, failed to
open it from the host and answered with a reset, faster than the Pi's
own answer. `restrict=on` answers the same way. The second problem was
in ipcd: `ipc trust` writes the address a machine was heard at into
`/disk/ipc/peers`, and the connection took that one first, before the
address the machine is heard at now.

**Cause.** QEMU's user network is a router that answers for every
address it does not know; it cannot share a segment with machines that
talk to each other. And an address from DHCP is a lease, not a name:
the key is the name.

**Fix.** The guide's segment has no user network: `nettools` is
installed first with the usual network, and on the segment each MyNOS
has a fixed address, `/disk/address`, a new file of netd (manual 9.2;
no DHCP server needed, no helper script). Lane h uses it too (in place
of `tools/net-peer.py dhcp`). ipcd connects to the address a machine is
heard at now, the one in peers only when it is not heard (nettools 1.3):
the signed announcement says where, the SSH host key checks who.

**Lesson.** Try a guide the way its reader will, from GitHub's packages
and two fresh disks: the suite's own set-up (its DHCP, machines never
restarted) hid both.

## 2026-12-02 — ocamlopt inside MyNOS on x86-64: there was no native OCaml to start from, and binutils linked itself dynamically

**Symptom.** Building the AArch64 toolchain's steps for x86-64
(mynos-p47q): the x86-64 tree had no libmynosrt.a, no mynos.cmxa;
then GNU as failed to link: `undefined reference to __libc_malloc`,
`__mmap`, from libmynos.

**Diagnosis.** The `dev-x86_64` container had OCaml in bytecode only:
the native OCaml for musl that doc/decisions/ocaml-native.md planned
for x86-64 had never been built, so neither had the native libraries
(their Makefiles build them only where MYNOS_OCAMLOPT is set). And the
link of `as-new` had no `-static`: libtool drops it from LDFLAGS. On
AArch64 the musl of the container has only a static libc, so the link
was static all the same; Debian's x86-64 musl has a libc.so too, and
the internal symbols libmynos calls (`__libc_malloc`, its allocator's
wrapper; `__mmap`) are not exported by it.

**Fix.** The container builds OCaml 5.5.2 with musl, native, static,
and sets MYNOS_OCAMLOPT (only libraries change in the x86-64 build: no
service becomes native). The toolchain's `mcc` wrapper passes `-static`
itself. python3 in the container (the compiler's configuration is
edited with it). Then: hello compiled inside MyNOS in 9 s, 36 times as
fast as its bytecode; `pkg optimize bench`, cpu 73 to 497 (QEMU without
KVM).

**Lesson.** A port that "works on the other architecture" carries that
architecture's accidents: a static-only libc hid a flag libtool had
always dropped.

---

## 2026-12-07 — A semaphore's lock left with a thread that does not run

**Symptom.** None yet: found by reading, while adding Ctrl-Z
(mynos-zmy8). A process stopped keeps its threads in the queues they are
in; the scheduler passes over them.

**Diagnosis.** A V that woke a thread handed it the semaphore's lock, and
the thread freed it in its P, when it ran. Until then every other P or V
of that semaphore turned in `sched`. With a stopped process that is for
ever: the display server, at its second message to a stopped window,
and the whole session with it.

**Fix.** The V gives the thread its unit (the value is not raised) and
frees the lock itself. A thread that ends before it ran gives the unit
back (`__OS_sem_threadEnded`), where it used to free the lock: the same
defect, met once already from that side.

**Lesson.** A lock must not be held by someone who has yet to run:
"soon" is an assumption about the scheduler, and Ctrl-Z ended it.

---

## 2026-12-08 — A stopped client kept its service waiting

**Symptom.** None seen: found by reading `ipc.c` while writing pipes
(mynos-nxzl), a day after Ctrl-Z (mynos-zmy8). Then made to happen with
`tests/ipc/late.ml`: `/tmp` answered nobody.

**Diagnosis.** A send waits until its message is taken. A service answers
with a send; its client is almost always waiting in a recv by then. One
stopped between its request and its recv is not, and will not be until it
is continued: the service waits for it, and every other client waits for
the service. 300 stops of a busy client did not hit that moment; a client
that sleeps there hits it every time.

**Fix.** Stopping a process lets go whoever waits for it to take a
message, and a send to a stopped process does not wait: the message stays
in the channel, the client finds it when it goes on.

**Lesson.** The second defect of the same kind in a day (the semaphore's
lock, above). Stopping a process is a promise that nobody depends on its
running soon; each place in the kernel where one thread waits for another
to run had to be looked at, not only the one that was found first.

---

## 2026-12-08 — A closed frame's functions crashed the JavaScript service

**Symptom.** jsd ended with a fault in `private_keys` in a Web Platform
Test that calls the methods of removed frames
(`IndexedDB/idbindex-cross-realm-methods.html`); every page's scripts went
with it.

**Diagnosis.** A page may keep a function of a frame it has removed, and
call it. QuickJS keeps that function's realm alive, with the pointer to
jsd's own record of the context. jsd had freed the record: the pointer led
to an empty entry of its table (the fault), or, worse, to the page that
had taken the entry since.

**Fix.** Each runtime has one record more, `gone`: no page, no number. A
context freed leaves its functions that one to find, and what needs a page
(a new realm, sound) says that the context is gone.

**Lesson.** The engine, not jsd, decides how long a context lives: freeing
one only lets go of it. What it points to must last as long as the runtime.

---

## 2026-12-08 — A note on the board that its task never got

**Symptom.** On a Raspberry Pi the check "board: agentd takes a task that
fits, a note reaches it" failed once in seven runs: the task done, its
result without the note.

**Diagnosis.** agentd takes a task from the board, then a thread of its own
follows it, for its notes. That thread began from the board as it found it
once connected: a note written between the two was already there, and was
taken for an old one. The gap was always there; it grew when the thread got
a connection of its own (mynos-hhmr.15). With half a second added to it the
check fails every time, and passes every time with the fix.

**Fix.** The thread follows the board from the version agentd knew before
it took the task.

**Lesson.** Who follows changes must start from the state on which it
acted, not from the one it finds when it gets there.

---

## 2026-12-08 — Two programs writing to one file on /disk

**Symptom.** `sh script > /disk/o.txt` kept only the shell's own lines: what
the script's programs wrote was in neither the file nor the terminal
(mynos-jk1q). On `/tmp` all was there.

**Diagnosis.** MyNOS programs inherit no descriptors: each opens the file
named in `MYNOS_STDOUT`, to append. `fatfs` kept a file's size and first
cluster in each descriptor, as they were when it was opened. The shell's,
opened first, knew nothing of what a program had appended, and its next
line went over it.

**Worse.** With an empty file each descriptor gave it a chain of its own, and
the last to write the directory's entry won: the other's clusters were lost
(`fsck.fat`: 5 and 18 of them after the new test). A descriptor left over a
file that another had emptied went on writing in clusters given back, which
may have been another file's by then.

**Fix.** An open file is one record (its size, its chain), shared by all the
descriptors on it.

**Lesson.** Met only now because `sh` used to write what it had to say at the
end. Since yesterday it writes after each command (so that a pipe's reader
sees it at once), and the two writers alternate. Any two programs could
always have done it.

---

## 2026-12-08 — A thread woken on a channel that was no longer there

**Symptom.** Lane h: nettools' ipcd killed by a memory fault, the other
machine then waiting for ever. On `next`, a page of its own heap gone; on
the branch regions, agentd killed too, and "kernel heap: block freed twice".

**Diagnosis.** One thread waits in recv; another of its process closes that
end of the channel; the other side closes its own, which wakes the thread
and frees the channel, all in one call. The thread wakes and goes on with
the pointer it had: it looks for a message there and writes "not locked".
By then the block may be another channel: a message waiting in it would be
taken, its address one of another process's memory, and freeing it would
unmap that address here. Or, on regions, whose records had just grown to a
channel's size, a process's map of its memory, and the 0 fell on the end of
one of its regions.

**Fix.** After the wait, recv looks for the channel again by its id (an id
has a generation, so a freed one finds nothing) and answers BROKEN.
tests/abi does those steps on purpose: on regions it failed every time.

**Lesson.** What a pointer names may change in any wait, the kernel's own
too: after one, start again from the id. The fault was years old; a change
in the size of something else made it show.

---

## 2026-12-09 — The SD card on a Pi 3's SDHOST, and QEMU's way of choosing it

**Symptom.** None yet: a choice to make. A Zero 2 W's Wi-Fi is wired to GPIO
34-39, which only the Arasan SDHCI reaches, and `sdhcid` held that controller
for the SD card on every Pi 3.

**Diagnosis.** Linux puts a Pi 3's card on the other controller, Broadcom's
SDHOST, and leaves the Arasan to the Wi-Fi. The SDHOST is not an SDHCI: its
own registers, a 16-word FIFO whose fill the debug register (SDEDM) gives,
no stop of its own after a multi-block transfer, no word when a busy card is
done, and an R2 response with its CRC still in it (an SDHCI's drops it, so
the CSD's bits lie 8 lower). QEMU's raspi3b emulates both controllers and
gives the card to one by GPIO 48-53's function, but not as the board does:
ALT0 moves it to the SDHOST, and function 0 (an input) moves it back to the
SDHCI; ALT3, the SDHCI's on the board, leaves it where it was.

**Fix.** `sdhcid` split: the card's protocol (`sdcard.c`) on a `struct
sd_host` (`sd.h`), the SDHCI (`sdhci.c`, the code of before) and the SDHOST
(`sdhost.c`, as Linux's `bcm2835.c`: the reset, the FIFO's thresholds, the
divider from the firmware's core clock, CMD12 sent after a multi-block
transfer, CMD13 asked until the card no longer programs, the R2 shifted to
an SDHCI's layout, ACMD41's CRC7 error ignored). On a Pi 3 the SDHOST
always, the Arasan only if it finds no card and the device tree has no
Wi-Fi: so QEMU's raspi3b checks the SDHOST and raspi4b the SDHCI.

**Lesson.** An emulator's switch between two controllers is its author's
guess at the board: read its source before believing either. Whether the
SDHOST holds on a real card (its timings, the FIFO's thresholds) only the
Zero will say.

## 2026-12-10 — usbd apart from its xHCI, and a Pi 3's DWC2 under it

**Symptom.** None: a Zero 2 W's (and a Pi 3's) USB is a Synopsys DWC2, and
usbd was written around one xHCI: its slots, input contexts and rings ran
through the whole file, the keyboard's code and usb/1's included.

**Diagnosis.** What the common part really asks of a controller is small: a
device made reachable, a control transfer, an endpoint opened, an interrupt
IN transfer queued and its end told, a bulk transfer waited for, an
isochronous endpoint's packets, its root ports. An xHCI does much of it by
itself; a DWC2 does almost none of it: one transaction a channel, the data
toggle the driver's, an interrupt endpoint polled again after each NAK.

**Fix.** `struct usb_hc` (`services/usb/usbhc.h`): endpoints named by their
address, never an xHCI DCI; the common part's buffers ordinary memory, each
controller copying through its own DMA memory (a Pi 3's DWC2 sees memory
through the VideoCore's alias at 0xC0000000, a Pi 4's xHCI through its
PCIe); a transfer's end in xHCI's completion codes, whatever the controller.
`xhci.c` is the code of before (lane j's USB check, an x86_64 boot and a
stick through umsd unchanged); `dwc2.c` is new: the core powered by the
firmware, reset, forced into host mode, buffer DMA, channel 0 for the
transfers waited for, one channel for each interrupt endpoint. On QEMU's
raspi3b and raspi3ap it found QEMU's full-speed hub, a keyboard and a mouse
behind it, and a stick's bulk transfers (umsd's usb0, fatfs on it) the first
time; lane j now types a line on raspi3ap's USB keyboard.

**Lesson.** A split is cheaper with its second user written at once: the
DWC2 showed which of the xHCI's habits had leaked into the common part (the
slot in the TT's place, the DCI in the reports, DMA buffers handed down).
QEMU's DWC2 has no split transactions and no FIFOs; a real hub, a real
keyboard (low speed) and the board's own timing are still untried.

## 2026-12-11 — The Zero 2 W's card, on the board: a read that never ends

**Symptom.** The first boot of a Zero 2 W (mynos-b66o.2) reached the shell on
HDMI with a USB keyboard on the port, but with no /disk: fatfs ended five
times with "Block: sd0: the card failed", and init gave up. sdhcid had
identified the card (CMD0 to CMD9 and CMD7 at 400 kHz, its size read) on
the SDHOST; lane j's raspi3b and raspi3ap, the same controller in QEMU,
read and wrote it.

**Diagnosis.** sdhcid logged a controller's state only when the card's
identification failed. Logging it at a transfer's failure too (now kept:
the first three, with the command, its sectors and the registers) showed
it at once: single reads worked, CMD18 of 32 sectors failed with every
word read and the controller's state machine in READDATA (2), its FIFO
full; after the stop it was back in DATAMODE with an empty FIFO. Core
clock 250 MHz, divider 8: 25 MHz, as meant.

**Cause.** A multiple read (CMD18) has no end of its own: the card sends
sectors until it gets CMD12. `transfer` waited for the state machine to go
back to idle before sending the stop, and the controller, the FIFO drained,
went on reading the next sector instead. QEMU's SDHOST goes idle once the
words asked for are read, so the order never mattered there. Linux's
`bcm2835.c` sends the stop for an open-ended multiple transfer instead of
waiting for the data's end.

**Fix.** For a multiple read the stop first, then the state machine;
writes keep their order (the stop once the controller waits for another
block, WRITESTART1). On the board: fatfs mounts the card (FAT32, 953856
clusters), a file written in MyNOS is read back there and on the host.
Lane j unchanged (raspi3b, raspi3ap, raspi4, USB).

**Lesson.** An emulator's controller does what it is asked; a real one
keeps doing what the protocol says until told otherwise. The diagnostics
that pay for themselves are those logged where the failure happens: a
state at identification said nothing about a transfer.

## 2026-12-11 — A 29 GB card read as 1.3 GB, once

**Symptom.** On the Zero 2 W's second boot sdhcid said "SDHC card,
2688000 sectors": 1.3 GB, for a card of 61071360 sectors (29 GB). The
next boots said the right size. Wrong, it would have refused every
sector past 1.3 GB.

**Diagnosis.** C_SIZE read 0x0A40 instead of 0xE8F7. In the CSD's bytes
(`40 0E 00 32 5B 59 00 00 E8 F7 7F 80 0A 40 00 39`), 0x0A40 sits 32 bits
after C_SIZE: on that boot the SDHOST's four response words were a word
off. Logged raw on the next boots, they were in the order Linux and QEMU
use, and right.

**Cause.** Not found: a response read wrong once. The CID and the CSD
carry their own CRC7, which nothing checked.

**Fix.** sdhost.c checks the CRC7 of a long response (CMD2, CMD9) and asks
again, up to three times, logging the words when it is wrong. QEMU's
cards carry a right CRC (lane j unchanged).

**Lesson.** A value that a protocol protects with a checksum costs little
to check, and turns an intermittent wrong size into a line in the log
and a second try.

## 2026-12-11 — The Zero 2 W's Wi-Fi: a Cortex-M3, and /disk too late

**Symptom.** wifid knew only the Pi 4's and 400's chips (CYW43455/6, a
Cortex-R4). On the Zero it said nothing and ended.

**Diagnosis and fix.** The chip answered on the Arasan (BCM2837 addresses,
the BCM2835's pulls, WL_ON on GPIO 41 as the firmware left it): chip
0xA9A6 revision 2, seven cores, a Cortex-M3 and a SOCRAM. Brcmfmac's CM3
sequence: the ARM disabled, the 802.11 core and the SOCRAM reset, the
SOCRAM's bank 3 remap off (43430), the firmware at 0, the NVRAM at the
RAM's end, the ARM started with no reset vector written (the firmware's
first word is 0). The firmware's name by chip and revision, as
RPi-Distro's firmware-nonfree links them for the Zero 2 W (43436s for
revision 1, 43436 after); make-sd-raspi.sh puts the five files on the
card (Synaptics's licence, as the 43456's). The first try then said "no
firmware in /disk/wifi/": wifid waited 30 s for /disk, and on the Zero,
with all its services starting, /disk came later; netd gave up on the
Wi-Fi after 30 s as well. Both wait 90 s now. Then: the firmware runs
(version 9.88.4.121), five networks, WPA2's four messages, an address by
DHCP, the clock by NTP.

**Lesson.** The same FullMAC protocol from the chip's firmware on, so the
port was the chip's start and the board's wiring; the timing a slower
board brings was the other half, and only the board showed it.

## 2026-12-11 — Split transactions: the complete-split came 5 ms late

**Symptom.** Behind a USB 2 hub (Genesys 05e3:0608) a low-speed keyboard
was enumerated and configured, and typed nothing.

**Diagnosis.** Its control transfers went through the hub's transaction
translator (start-split, ACK, complete-splits until the answer): those
are waited for on channel 0, in a tight loop. Its interrupt endpoint was
started on its own channel and looked at by events(), every 5 ms from
usbd's loop: the complete-split must follow the start-split within the
frame (1 ms), and every late one got a NYET, retried, forever, no error.

**Fix.** An interrupt endpoint behind a hub is polled at its interval by a
start-split and its complete-splits one after the other, the channel's
halts waited for spinning (under a millisecond, as a rule): a keyboard
and a mouse behind the hub work, the graphical session with them.

**Lesson.** Polling is fine until a protocol has a deadline shorter than
the poll: the transfers that worked were the ones waited for.

## 2026-12-11 — A Zero 2 W's sound: the VideoCore plays it

**Symptom.** None: soundd drove a Pi 4's HDMI by its registers (hdmi.c),
and the Zero has no other output.

**Choice.** The BCM2837's HDMI registers differ, and its audio clock comes
from the PLL; the VideoCore's firmware already has an audio service,
AUDS, which Linux's snd-bcm2835 uses, and vchiqd already speaks VCHIQ to
the firmware (the H.264 decoder). So vchiqd opens AUDS next to MMAL and
offers it as vcaudio/1: OPEN, CONTROL (to the HDMI), CONFIG (44100 Hz,
stereo, 16 bits), START, then a WRITE and the samples in messages of
4000 bytes (AUDS version 2: no bulk transfers); the firmware's COMPLETEs
count what it played. soundd (vcout.c), on a Pi whose HDMI it does not
drive, mixes 40 ms blocks by the clock, three ahead, and sends them
there. The first try played: a tone, music, on the Zero's screen.

**Lesson.** On a board whose firmware is a computer of its own, asking it
can be shorter than driving the hardware under it.

## 2026-12-13 — The Pi 500's screen black at 32 bits a pixel

**Symptom.** A card made from next for the owner's Pi 500 showed the
bootloader's screen, then nothing: black, with VERBOSE too, from the
kernel's first line on.

**Diagnosis.** MyNOS ran: the Pi 500 joined the Wi-Fi, the services
wrote their logs on the card (/var/log/services), a `gui` typed blind
was in the shell's history, and `shutdown` turned it off. The only
change in config.txt since the owner had seen the console (2026-12-10)
was `framebuffer_depth=32` (88608c6d, 2026-12-11, to end RGB565's banding
in the session): without it the picture came back, with the banding. At
32 bits the firmware made the buffer (the kernel's "32 bits at
0x3F400000") and MyNOS drew in it; `framebuffer_ignore_alpha=1` (the
alpha byte MyNOS leaves 0) changed nothing.

**Cause.** At 32 bits the Pi 5's firmware shows an ARGB plane, and
MyNOS wrote its pixels 0x00RRGGBB: alpha 0, every pixel transparent.
`framebuffer_ignore_alpha=1` did not change that. The line had been
tried with the TV off.

**Fix.** First the cards at 16 bits again (74576cfc), then the alpha
written opaque: the kernel's console (fbcon.c's `put_px`, on a Pi 5's
32-bit buffer) and displayd's copy to a Pi's firmware buffer
(aarch64); the cards at 32 bits again, `framebuffer_ignore_alpha=1`
kept. Tried on the owner's Pi 500 over ssh, a step at a time: the
card's `/mnt/disk0/` holds kernel8.img, mynos.mod and config.txt,
copied beside them to put back. The console came back with the
kernel; the session stayed black until displayd's copy was fixed too
(its first try skipped the "fixed mode" firmware buffer, which a Pi 5's
is as well as a PC's).

**Lesson.** A display setting is checked on a display: the log said the
buffer existed, the screen said otherwise. A 32-bit pixel's top byte is
not always padding.

## 2026-12-13 — The access point dropped an idle MyNOS every 64 s

**Symptom.** On the owner's network the Pi 500's Wi-Fi went down every
64 s ("disconnected (event 6, reason 3)") and wifid joined again 3 s
later, over and over; the Zero 2 W had had it too (2026-12-11). A long
copy was never cut.

**Diagnosis.** The deauthentications came only while the link was idle:
none in 20 minutes of scp, then every 64 s again. A trace of the frames
in and out, logged at the deauthentication, showed the 20 s before it:
only the network's broadcasts in (ARP for other hosts, DHCP, a NAS's
announcements), nothing to us, and nothing out at all.

**Cause.** A MyNOS with nothing to say sent no frame, and this access
point (a repeater, it seems) drops a station silent for about a minute.
Broadcom's own driver, bcmdhd, sets a keep-alive in the firmware
(mkeep_alive: a null data frame every 55 s); wifid set none.

**Fix.** wifid sets mkeep_alive before its first join: version 1, the
fixed part 11 bytes, 20 s, no payload (a null data frame); the firmware
keeps it across associations. The trace stays: at a deauthentication,
the last 20 s of frames go to wifid's log. On the Pi 500: no deauth in
6 minutes idle (five before).

**Lesson.** A link that drops only when idle wants something sent, not
something answered: look at what goes out, not only at what comes in.

## 2026-12-22 — QEMU's guests had no DNS: a question about errors took the data

**Symptom.** In a Linux guest under QEMU on MyNOS, TCP worked and every DNS
question timed out.

**Cause.** libslirp first asks a UDP socket for its queued errors, with
`recvmsg(..., MSG_ERRQUEUE)`, then reads the datagram. libmynos ignored the
flag and gave it the datagram: libslirp looked for an error in it, found
none, and dropped it.

**Fix.** `recvfrom` with `MSG_ERRQUEUE` answers EAGAIN: no errors are kept
(`tests/net/sockets.c` checks that the data are still there after it).

**Lesson.** A flag not known is refused or answered, never ignored: ignored,
it turns one request into another.

## 2026-12-22 — QEMU's sound cards stood still on a quiet MyNOS

**Symptom.** In QEMU on MyNOS (`ports/qemu`), Linux found the AC97 but
`aplay` ended with "Input/output error"; a Sound Blaster 16's DMA never
moved. Not a sample reached soundd's card. The PC speaker had played.

**Diagnosis.** The host's own QEMU played the same guest well: the fault
was in MyNOS's part, `mynosaudio.c`. Both cards failed only on a MyNOS
where nothing had played for a while.

**Cause.** soundd rests its card after 20 s of silence, and frames put in
a shared ring do not wake it: sound/1's `wait` or `pause` (off) does, if
the ring holds frames already. The backend took the pause off first, then
wrote. The speaker's test had found the card still awake.

**Fix.** The first frames written in an empty ring are followed by the
call. The ring is no longer paused when the guest's card stops, either:
it held the sound's last sixth of a second (88 ms of 12 s were missing,
and a short effect whole).

**Lesson.** A sound client is tried on a system silent since its start,
and with sounds shorter than its buffer; the recording's length is
measured, not only its pitch.

---

## 2026-12-22 — A USB stick away for 15 s, and no stick mounted ever again

**Symptom.** Trying usbd's loans (QEMU's guest given a real stick): the
first time the stick's folder came back after the loan, the second time
never, though umsd served the drive again.

**Cause.** The system's fatfs looks every two seconds for drives to mount,
in a domain of its own. `Block.connect` on a drive that is away fails with
umsd's own error (`Ipc.Remote_error`, "the drive was removed"), and the
loop caught only `Mynos.Error`: the domain ended, silently (nobody joins
it), and with it the mounting of any stick until a restart. Any stick
pulled at the wrong moment did the same. On the way: a stick was mounted
only 30 s after it came, since the fatfs started for it by name still
waited for a volume labelled MYNOS.

**Fix.** Every exception there is "not now"; a drive asked for by name is
taken at once.

**Lesson.** A loop in a domain nobody joins must catch everything, or say
that it ends.

---

## 2026-12-22 — usbd lost packets that came as a read was given up

**Symptom.** A serial adapter lent to QEMU's guest: of 20000 lines sent
to it, some were missing, on xHCI, the more the shorter the reads' time.

**Cause.** A bulk read whose time is over is taken back: the endpoint
stopped, the read's TRB skipped. A packet that came just then has its
event before the stop command's; `wait_command` handed it to
`other_event`, which knows streams and reports only and dropped it. The
wait for it afterwards, meant for this very case, found nothing. The
wait itself slept a last millisecond without a look after it. OHCI and
EHCI did not look at all once their lists had stopped.

**Fix.** The event of the transfer being given up is kept; a last look
after the last sleep, and after the lists stop. A longer read's first
packets, whole, are returned too (xHCI's "Stopped" event says how many
bytes did not come).

**Lesson.** Drives always answer: only a device that is silent and then
speaks tries the time-out's path. A test that sends one line says little;
20000 numbered lines, with pauses, say which are missing.

---

## 2026-12-22 — A program's wild address was a kernel PANIC (64 bits)

**Symptom.** A test program with a bug, on AArch64: "process 10 killed: invalid memory
access at 0x40E86A3000000150", then at once "kernel page fault at
0x4136384530349DB8" and a PANIC.

**Diagnosis.** The kernel's own address, read as bytes, is text: `A68E04`,
hexadecimal digits. Printing had written over the kernel's stack.

**Cause.** `print_ulong` and `print_ulong_hex` (video.c) build the number
in `char s[MAX_INT_LEN]`, 11 characters: right for 32 bits, where they come
from; 64 bits need 20 digits, 16 in hexadecimal. Any address above 40 bits
overran it, by a little most times, unnoticed.

**Fix.** `MAX_INT_LEN` 24. tests/abi: a child touches two such addresses and
ends with SIGSEGV. With the kernel of before, AArch64 is a PANIC; x86-64
overran it too, with nothing to be seen in that build.

**Lesson.** A port to 64 bits looks for buffers sized for 32-bit numbers
too, not only for pointers kept in ints. An address in a crash that reads
as text says who wrote it.

## 2026-12-22 — A pipe's reader waited for ever, on the slowest machine only

**Symptom.** tests/posix: a child that writes into a pipe and calls
`_exit`; its parent reads until the end. Right on x86-64, stuck on AArch64.

**Diagnosis.** tmpfs says a pipe is over when no living process has it open
for writing, and it looks at that when a request comes. On x86-64 the child
had ended before the parent's last read came; on AArch64 (emulated) the
read was waiting already, and nothing came after it.

**Fix.** `_Exit` (libmynos) closes the program's pipes; for a program
killed, tmpfs sends itself a request ten times a second while somebody
waits at a pipe.

**Lesson.** A state that changes without a message (a process's end) needs
someone to look. The slowest architecture finds the races the others win.

## 2026-12-22 — AArch64: a context's function returned into getcontext

**Symptom.** `makecontext`'s function ran well and, at its end, went to
`getcontext` instead of the code that follows `uc_link`.

**Cause.** That code's label was `.hidden` but not `.global`. For a local
symbol the assembler names the section and an offset (`.text+0xc0`) in the
GOT relocation, and the linker's GOT entry was `.text`'s, the offset lost:
the first function of the section.

**Fix.** The label global, and hidden.

**Lesson.** In assembly used from C, a label C takes the address of is
global (and hidden if private).

## 2026-12-22 — fatfs: a hole in a file could show the disk's old bytes

**Symptom.** None seen: found reading `write_file` while writing
`truncate`.

**Cause.** A write past the end of a file put zeros in the new clusters and
in the cluster written, but not from the old end to the end of the file's
last cluster, which kept what the disk had there.

**Fix.** That piece is written with zeros first. tests/posix fills a file,
removes it, and looks at a hole made where it was.

**Lesson.** "Zeros up to here" has three pieces: the old last cluster, the
whole ones, the new last one.

## 2026-12-22 — A write on a descriptor never opened went to the screen

**Symptom.** tests/posix: a program started by `posix_spawn` writes on its
descriptor 6, which nobody gave it, and gets 1, not an error; an `x` on the
console.

**Cause.** libmynos's numbers begin at 20. For 3 to 19 `write` went on to the
kernel's own `write`, which puts on the screen whatever number it is given.

**Fix.** 3 to 19 are EBADF in `write`, unless `dup2` gave them a file.
`read` still reaches the kernel: its bytecode file is number 5.

**Lesson.** The kernel's stand-ins of the first days answer more than they
should; the library in front of them is where the numbers are known.

## 2026-12-22 — A test's wait was over before it began

**Symptom.** x86-64's whole suite, after phases 0 to 2 of `posix` came in:
five checks failed (sec_ipc's `fence-0`, "Long names work." and the refusal
of `home/user/proj/../../../etc/secrets/x`; sec_ipc_pair's two on the bench
where A's agent falls). The two lanes run again passed all five.

**Cause.** In sec_ipc_pair, `upto` looks for a line anywhere in the console's
log. The benches waited for `trace measure`'s last lines ("balance:"), which
the first bench had already left there: from the second on nothing was waited
for but 2 s, and the next command was typed into the one still running. In
the failed run the fifth bench never started, and the test waited 320 s for
it. In sec_ipc the commands and the answers to approvals were typed after
fixed sleeps: probably an answer came before its question (not proved: that
console's log was not kept).

**Fix.** `trace measure` is followed by a line of its own for each bench
(`measured-d`...); in sec_ipc each command is waited for in the same way, and
`approve N` is typed when approvalsd's log says that N is asked.

**Lesson.** A wait for a pattern needs a pattern that cannot be there yet: a
line used once, or a count taken before.

## 2026-12-23 — A selected call, and a letter on the pixel

**Symptom.** x86-64's whole suite, on a quiet machine: "gui: a session,
windows of programs..." failed. The check run again on the kept screens
(`KEEP=1`): "a call selected in the list".

**Cause.** The call was selected. The check looked at one pixel of its row,
and a letter was there: the call's text is indented by its depth, one step
more in that recording.

**Fix.** The row's blue pixels are counted. The failed run's 22 screens pass,
AArch64's too; with the screen before the click in its place, it fails.

**Lesson.** The screens a failed check looked at answer in a minute what
another run of the suite would only have hidden.

## 2026-12-23 — The first open of every program took 5 to 8 ms, and did not

**Symptom.** A dynamic program's start took 26 to 35 ms, a static one's 5 to
7. In both, the first file opened cost 5 to 8 ms and the next ones 0.3 ms: a
wait, it seemed, in every program's start.

**Diagnosis.** A stamp of the processor's clock at each step of the open
(x86-64). No step stood out: all were slow, those that do next to nothing
too (a free slot looked for: 0.5 ms). The same program with `KVM=1`: the
first open 0.11 ms whole, a dynamic start 2 to 4 ms, a static one 1 to 2.

**Cause.** The tests run in QEMU without KVM, which translates the guest's
code the first time it runs. A program's pages are its own copy, so each
process is translated again: what was measured was mostly the translator, at
work on code never run before. The second open found it done.

**Fix.** None: there was nothing to correct. loader.md has both figures.

**Lesson.** Emulation is for whether it works. How long something short
takes is measured with `KVM=1`, or on a real machine; "the first time is
slow" above all.

## 2026-12-23 — dlopen found the wrong library

**Symptom.** `dlsym`: "Symbol not found: more", in a library that has it.

**Cause.** musl knows a library already loaded by its `st_dev` and `st_ino`,
and our `stat` gave 0 for both, for every file: the second library was taken
for the first.

**Fix.** `stat` and `fstat` give a number made of the service's name and the
file's there, the same by name and by descriptor (tests/posix checks it).

**Lesson.** A field left at 0 is an answer: "the same file", here.

## 2026-12-23 — A plugin loaded, and the program killed by signal 34

**Symptom.** None: "Linux syscall 324 (membarrier) not implemented", once at
each dynamic program's start, everything working. A test written because of
it (`dlopen` of a library with thread-local data while another thread runs)
ended the program with signal 34, on the three architectures.

**Cause.** musl wants every processor to see the threads' new tables before
it hands them out. Without `membarrier` it sends each thread a signal of its
own, by Linux's `tkill`, which here ends the process.

**Fix.** `__membarrier` in libmynos, for the shared libc: a barrier of who
writes, enough where a thread reaches the table only through an address
written after it.

**Lesson.** "Not implemented", and all goes well, is worth reading in the
caller's source: what it does instead may be waiting for a second thread.

## 2026-12-23 — pagerd's next pages, in somebody else's place

**Symptom.** With a file mapped over a part of another mapping (what a
dynamic loader does with a library's segments), a page of the first file
appeared in the second's.

**Cause.** pagerd hands the page asked for and some that follow, and the
kernel put them at the following addresses without looking whose they were
by then.

**Fix.** Each page's entry has a token, its region's and its place in it;
the kernel maps only where the token is the expected one
(`mem/pager.c`, `TOKEN_OF`).

**Lesson.** Work done ahead must be checked against what is there when it
arrives, not when it was asked for.

## 2026-12-23 — QEMU did not lock its disks, and said nothing

**Symptom.** QEMU without its workarounds for missing calls (mynos-og8d),
on a libmynos whose file locks pass their tests: two guests still started
on one disk image, and qemu-img resized it under a running guest.

**Cause.** QEMU asks whether there are locks (`F_OFD_GETLK`) of a
descriptor of /dev/null. libmynos answered EINVAL, as for a pipe; QEMU
then leaves its images unlocked, silently.

**Fix.** A lock on a file of /dev is given and stands in nobody's way
(Linux gives them too). Now the second guest and qemu-img are refused, and
the lock is free after an end in order and after a kill -9.

**Also found.** memfd_create leaves its file in /tmp, in memory, when the
program ends without closing it (mynos-wqxt: QEMU's screen keeps its own
memory until then). sshd kills a program right after SIGINT (mynos-mirw).
GitLab now serves libslirp's archive packed with bzip2, the same files:
the build knows both hashes. The new QEMU makes no images on a MyNOS whose
file services do not know fs/1's lock.

**Lesson.** A program asks what the system can do in its own way: a layer
that passes its own tests is proved only by the program it is for, and by
looking at what the feature is for (is the second guest refused?), not at
whether it starts.

## 2026-12-23 — The new QEMU opened no disk on the MyNOS of the day before

**Symptom.** Before the publication of the package's revision 2, tried on
a MyNOS from before fs/1's lock (483a5d10): `qemu-img create`, and every
start with a disk or a CD, ended with "Failed to lock byte 100: Invalid
argument". The published revision 1 ran there.

**Cause.** QEMU asks `/dev/null` whether there are file locks, and that is
answered by libmynos, which is inside the program; the locks are the file
service's, which is the system's, and an older one refuses the request.
`min_mynos` does not help: pkg takes every build of generation 2.1 for 2.1.

**Fix.** In QEMU's patch: a lock refused with EINVAL (the file's service
has none) is passed over, as in revision 1.

**Lesson.** A static program brings its libmynos, not its services: what
the library says it can do is not yet what the system can. Try a package
on the oldest MyNOS its index serves, with what it is for (here a guest
from a CD), not only one command.

## 2026-12-23 — vncd closed the connection in the middle of a full screen (mynos-qyz8)

**Symptom.** On the i386, now and then, `tests/vnc/rfbtest.py` read the
connection's end in the middle of a raw full screen. Alone it passed.

**Cause.** The guest's 256 MB ended and the system closed vncd (Cesare's
session found it). A full screen, 3 MB raw, was asked of displayd whole,
then put whole in a `Buffer`, which doubles as it grows, and copied out of
it; several such strings wait for the collector at once. Measured: 56 MB
for vncd, under 4 MB free in all.

**Fix.** The screen is asked for and sent in bands of 128 rows, a raw one
under one rectangle's header, in Tight a rectangle each band; changes
leave in pieces too. 17 to 20 MB. In Tight a full screen takes 0.22 s
against 0.20 (bands of 64 rows: 0.23, 14 MB; of 256: 0.21, 27 MB).

**Lesson.** A message sent in pieces is open while it goes: what it was
begun with must hold until its end. The client may change its pixel format
halfway (now read once a message; rfbtest asks it), another thread's
message must wait (the lock held throughout), and the screen may change
size (a band it no longer has is black, not an exception).

## 2026-12-23 — Keys typed while a program ran never reached the shell

**Symptom.** In the suites, now and then, `sh: kg: command not found` for a
typed `pkg`, `ocml` for `ocaml`, a whole command gone: three runs in two days,
on loaded machines, one of them with 17 checks failed after it. The missing
letters were on the screen, in the output of the program before.

**Cause.** While a program runs the console is in line mode: consoled keeps
the line being typed in a buffer of its own and hands it on at Enter. sh's
prompt then turns raw mode on, to edit the line itself. A line ended by then
was in the input queue and reached sh; one not ended stayed in the buffer, and
the next change to line mode cleared it. The load only made it likelier that
the program was still running when the next command was typed. The Terminal
window and sshd, which serve the same protocol, had copied the same omission.

**Fix.** A change to raw mode hands the unended line on as input, as a Unix
terminal does; not one typed with the echo off. The mode is changed under the
lock the keyboard's thread holds for each key. The shell's section types a line
in two halves, the first while `sleep` runs.

**Lesson.** A key that is echoed has been taken by somebody: ask who has it.
Two modes with a buffer each need a rule for what is left in one when the other
begins.

## 2026-12-23 — A closed clock, and a label where it had been

**Symptom.** "gui: a session, windows of programs..." failed on x86-64:
"a click on it: closed", the clock's window. On the screen kept (`SHOTS`) the
clock was closed.

**Cause.** The check counted the white pixels where the clock had been. The
System window under it replays a recording made in the same run: this time the
step shown had a call with a long label, white, just there.

**Fix.** The clock's title bar is looked for, blue before and gone after. The
corrected check passes on both architectures' screens, and fails with the
screen before the click in the place of the one after.

**Lesson.** As with the letter on the pixel (above): a check of a window looks
for what only that window draws.

## 2026-12-23 — execve, and three things it could have broken

`fork` and `execve` run programs written for Unix (mynos-tlvd, first part;
`doc/decisions/exec.md`). The kernel makes the new process whole beside the
old one, with `spawn`'s code, and the two exchange threads and memory. The
descriptors are the services', by pid, and the pid stays: they are only named
to the new program. What was looked for before the code was written, because a
pid now outlives its program:

- **pagerd** remembers its pages by pid and address. Asked to take back a page
  of the old program, the kernel would have taken the new one's page at that
  address. It now refuses a page outside the regions the pager gave, and
  pagerd asks how many times a pid became another program (`mynos_execs`).
- **secretsd** knows a program by its name and its parent. The name is the
  program's to choose, the parent stayed: any child of init's could have
  become `llmd@init`. A process that did has no known parent there.
- **Another processor** may be in the old program when it goes. x86-64's page
  fault did not ask, as AArch64's does, whether the thread's process was still
  there: a fault would have ended the wrong one. It was so for `kill` too.

QuickJS-ng 0.18.0's `test_os_exec`, which asked for all this, passes. The
count of a pid's programs was at first in spare bits of `processes`; it is a
question of its own (`exec`, count) at the owner's word.

**Symptom, in the tests.** A static program's `execv` said "Function not
implemented", its `execve` worked.

**Cause.** The linker reads libmynos before the libc. `execv` was found in
the libc, after libmynos had been read, and its `execve` in the libc as well.

**Fix.** libmynos has the whole family, in one file.

**Lesson.** To replace a libc's function is to replace those that call it.

## 2026-12-23 — Pseudo-terminals, and a terminal closed that was still there

`openpty`, `forkpty` and the rest (mynos-67e9; `doc/decisions/pty.md`): a
thread of the program serves the console protocol that a Terminal window
serves, so nothing was added outside libmynos.

Looking at it found a fault of `execve`'s, and of `posix_spawn`'s from
before: a program given an environment of its own lost `MYNOS_CONSOLE`, and
wrote to the system's console from inside a window. The console is passed on
as a descriptor is, whatever the environment says.

**Symptom.** A program after `forkpty` and `execv` had no terminal, though
the same program through `posix_spawn` had it. Its 0, 1 and 2 were
`/tmp/.null`.

**Cause.** `forkpty`'s child puts the slave on 0, 1 and 2 and closes the
number it had. What a number opened is looked for by that first number
(`__mynos_dup_of`), and the function that answers "whose descriptor is it"
asked again what the number stood for: closed.

**Lesson.** A number and what it opened are two things (posix.md): a function
takes the one or the other, and its name says which
(`__mynos_source_of`, `__mynos_source_opened`).

## 2026-12-23 — A memfd's memory, kept when its program ended

**Symptom.** Each run of a program that ended with a `memfd_create`
descriptor open left its file in `/tmp`, 3 to 4 MB for QEMU's screen, until
MyNOS restarted (mynos-wqxt).

**Cause.** Three, one behind the other. Only `close` in libmynos took the name
away. tmpfs kept a dead program's descriptors, and with them the file's
bytes, until its table was nearly full: `tmpfile`'s, without a name at once,
stayed too. And pagerd left a dead program's regions, and its descriptor of
the file, until somebody next mapped something.

**Fix.** tmpfs drops such a file with its last descriptor and looks once a
second, only while there are any, for programs that are gone; pagerd the same
while files are mapped shared. A memfd that a child or a program started has
too keeps its name until the last one closes it: the parent's `close` took it
from them before.

**Not done.** QEMU's screen stays in ordinary memory: measured, a memfd's
first drawing is 18 times slower at 1920x1080 and its memory there twice.

**Lesson.** Taking a name away frees nothing while somebody holds the file:
look for who does, dead ones too.

## 2026-12-23 — SQLite's databases were corrupted: `stat` dropped the locks

**Symptom.** SQLite, ported to try the POSIX layer (mynos-sj4f), passed
everything one process at a time. With several writing in rollback mode,
sums were wrong within a second and the database soon malformed; "disk I/O
error" now and then where a lock is lowered, which cannot fail. In WAL mode
all was well.

**Cause.** By POSIX a process loses all its locks on a file when it closes
any descriptor of it. Our `stat` and `access` open the file, ask its size and
close it. SQLite asks `stat` of its database in each rollback transaction,
to see that it is still there: it lost its lock in the middle of writing.
`truncate` of a path did the same.

**Fix.** An open flag of fs/1, 128 (`o_look`): opened by the library for a
moment, its close leaves the locks. Older services take no notice.

**Lesson.** What a library does under a call's name must not be seen by the
program: an open and a close are not nothing.

## 2026-12-23 — A read gave what was in the file before

**Symptom.** With the locks right, SQLite's databases were still corrupted,
less often, by processes and by threads alike.

**Cause.** libmynos kept bytes of each open file to save requests (the ld of
2026-11-28), and forgot them only when the same descriptor wrote. "What
another process writes into the bytes kept meanwhile is not seen until they
are read again", said the comment. SQLite reads the first page again at each
transaction to learn whether the file has changed, and was told it had not.

**Fix.** Of a file open for writing nothing is kept. A file open to read
keeps its blocks, and before one is given again the service is asked for the
file's version (fs/1's `identity`): 8 us against 0.05, and against 36 for
the 16 KB. ld's 10 000 reads pay a tenth of a second.

**Lesson.** A shortcut whose comment says when it is wrong is a defect with
its report already written.

## 2026-12-23 — A file made longer while it was mapped

**Symptom.** Programs killed for a bad access in the last page of a mapping,
once SQLite's log grew past 4000 pages.

**Cause.** pagerd kept the size a file had when it was first mapped. SQLite
makes its `-shm` file longer and maps the new part: past the end, for pagerd.

**Fix.** The size is asked again when a file already mapped is mapped once
more, and when a page past the end is wanted. The old last page's bytes past
the old end are read too: they were zeros here, and would have been written
over the new ones.

## 2026-12-23 — Two threads, one descriptor

**Symptom.** Four opens in a minute failed, of many thousands, in a program
with a dozen threads.

**Cause.** The table of open files had no guard: two threads that opened at
once could be given one slot. And `close` marked the slot free, then used
it: another thread's new file could be closed in the place of the old.

**Fix.** A slot is taken with one atomic exchange and given back when the
close is whole. Also a service being looked up for the first time by one
thread was "not there" for another.

## 2026-12-23 — The eleventh in the queue got an I/O error

**Symptom.** On a slow disk, with a dozen processes, `EIO` from a lock and
from a `close`; in a test of 24 threads, from nearly all.

**Cause.** Ten requests may wait at a port. The kernel tells the next one
"busy" at once; libmynos took it for a service that has gone, looked it up,
found the same port and gave up. The browser had met it (mynos-lqqb) and
gone round it in its own code.

**Fix.** `mynos_connectToPort` waits its turn: nothing was delivered, so
asking again is safe. One place, for C and OCaml.

**Lesson.** A workaround in one program is a report about the layer below.

## 2026-12-23 — The disk was not there, for pagerd only

**Symptom.** The first `mmap` of a file on the disk failed with `EINVAL`
when a program started within two seconds of the boot.

**Cause.** A service not found was looked up again only after 2 s. pagerd
had looked for fatfs a moment before it registered.

**Fix.** 50 ms.

## 2026-12-23 — Process groups: two numbers in the kernel

**What.** `setpgid`, `setsid`, `killpg`, `tcsetpgrp` and `waitpid` of a group
(mynos-tlvd, part 3; doc/decisions/groups.md). The kernel keeps a group and
a session per process and has no policy: libmynos signals a group, the
console knows which one is in front. dash 0.5.12, not a line changed, has its
job control.

**Symptom, on the way.** On the text console a job brought in front (`fg`)
never had its line, though in a pseudo-terminal it had. **Cause.** The shell
puts it in front, then continues it; the console looked at its held reads
only when it was put in front, and it was still stopped. **Fix.** They are
looked at until it goes on.

**Lesson.** The same protocol served in four places is four things to test:
the check now runs in a pseudo-terminal and on the text console.

## 2026-12-23 — Ctrl-C at a Unix shell's prompt; an alarm that never came

**Symptom.** dash died at Ctrl-C at its own prompt (mynos-84sp). With that
mended, a program that set its timer again soon after an alarm waited
forever.

**Cause.** A handler ran in the signal thread, and dash's jumps out of it
(`longjmp`), into another thread's stack. The second is older: the timers'
thread, having delivered an alarm, went on to the timers after it, and slept
without seeing that the one just delivered was set again.

**Fix.** The main thread runs the handler itself while it waits
(signals.md, the last section). The timers' thread looks at all of them
again after each delivery.

**Lesson.** What a lock was let go for must be looked at again when it is
taken: the window was small, and a slower delivery made it plain.

## 2026-12-23 — Descriptors by the lowest number free

**Symptom.** QEmacs's shell window stayed empty (mynos-5brs): its table of
handlers has 256 entries, and libmynos's pseudo-terminal was number 340.

**Cause.** Each kind had a range of its own; POSIX gives the lowest number
free. 0 to 2 also came back as the console's once closed.

**Fix.** Numbers for the program, names from 1024 up for libmynos, `dup`'s
table between them (posix.md, 12).

**Lesson.** One of our own checks asked for the wrong thing ("its number is
not given while the file is open"): written from what the code did, not from
the standard.

## 2026-12-23 — Through pagerd, a confined program had any file

**Symptom.** None: found by asking, while designing how `write` and mappings
of a file could be one thing (mynos-pfix), who checks that a program may
have the file it asks pagerd to map. Tried: under `ns -p task`, opening
`/home/user/private.txt` is refused, and `Pager.map_file` gave its bytes and
wrote them (mynos-ih0t).

**Cause.** The file services hold a confined caller to what its namespace
shows (Fsguard). pagerd opens the file itself, by its path: the caller they
see is pagerd. Only `/etc/secrets` was safe, which fatfs gives to secretsd
alone.

**Fix.** pagerd asks Fsguard for its own caller before it opens. Fsguard kept
one answer for each namespace, enough for a service that asks about itself;
now one for each namespace and service. In a fence, a path under `/tmp` is
refused by pagerd: it is another file there.

**Lesson.** A service that opens something for others is asked with its own
rights: it must check its caller's (the confused deputy). Each new one that
takes a path is to be looked at for this.

## 2026-12-23 — The mask that siglongjmp never put back

**Symptom.** None yet: found while writing the handlers for `SIGSEGV`
(mynos-tlvd). A handler that jumped out would have left its signal blocked,
and the second fault would have ended the program.

**Cause.** musl's `siglongjmp` restores the mask with Linux's call, which
MyNOS accepts and ignores; the mask is libmynos's.

**Fix.** libmynos has `__sigsetjmp_tail`, musl's own hook for it.

**Lesson.** Telling "the handler jumped out" from the stack pointer was my
first way: a guess, wrong for a deeper fault. The mask is the standard's
answer, and looking for how it comes back showed that it did not.

## 2026-12-23 — A file written and mapped was two files

**Symptom.** With `PRAGMA mmap_size` SQLite's databases were corrupted as
soon as two processes used them (its `config01`, `config02` scripts).

**Cause.** Known and written down: `write` went to the file's service, the
mapped pages were pagerd's, and neither told the other (pager.md, "Left
out").

**Fix.** While processes share a file in their memory pagerd reads and
writes it for all; its service sends them there (pager.md, "One file,
written and mapped"). A file not mapped pays nothing.

**Found on the way.** pagerd opened files with its own rights (above): the
descriptor lent instead of a path came from that. And a file open only to
read could be mapped to write.

**Lesson.** "Left out" was right while nothing needed it. The first real
database did.

## 2026-12-23 — A new flag went to another machine

**Symptom.** With the two new open flags (128, `stat`'s look; 256, `mapped`), a
trusted machine's exported disk no longer came at `/net/NAME`, and an import
could not be read: two checks of the suite, on i386 and x86-64.

**Cause.** ipcd, exporting a file service read-only, lets pass an `open` whose
flags are 0 and refuses any other as "for writing". The new flags say
something else, but an older MyNOS at the other end could never know.

**Fix.** The two flags are between a program, the services and the pager of
one machine: libmynos does not send them to a service of another
(`NAME/service`), nor lends its files to the pager here.

**Lesson.** A protocol that crosses machines has readers of every age: what
is added to a request must be left out where it means nothing.

## 2026-12-23 — Two megabytes too many for a test

**Symptom.** On i386 the viewer's test was killed, "out of memory", and
Studio's program did not run; both passed the day before.

**Cause.** Not a leak: these boots have 256 MB, nearly all in use, and
libmynos's new code is some 9 KB in each native program, 2 MB in the whole
system. next without it fails the same with 252 MB, and this passes with
260.

**Fix.** 288 MB for the two boots.

**Lesson.** Before looking for a leak, move the limit on the version that
works: it said in a minute what the memory of each process did not.

## 2026-12-23 — `O_NONBLOCK` taken, and not done

**Symptom.** JOE, unpatched, never drew: it looks for a key typed ahead with
a non-blocking read of the terminal, and the read waited. Its port asked
`poll` instead (2026-12-09). Found again going through the ports for
workarounds of calls MyNOS has gained since (mynos-ecor).

**Cause.** `fcntl(F_SETFL)` on the console answered 0 and did nothing.

**Fix.** The console has the flag, one for 0, 1, 2 and `/dev/tty`, as they
are one terminal. Unlike on Linux it ends with the program: one that is
started, or takes its place, does not find it set.

**Lesson.** A call that succeeds without doing its work is worse than one
that fails: the port was patched and the gap stayed unseen. What libmynos
takes and ignores should be said where it does so, and on a list.

## 2026-12-24 — ext2, read only: what there was to find

A reader written from the format's documentation (mynos-8byl.1) read its
first three images whole, each of its 760 files and folders as `mke2fs -d`
had put them there, but one: a name of 255 characters. Not ext2's: libmynos
kept a path inside a service in 256 bytes, folders included. FAT had the
same limit. Now 1024.

**A build that did not see a header.** The limit raised in `mynos_fs.h`, the
name still failed: `mynos-lib/src`'s objects did not depend on the headers,
and `make` left them as they were. They do now. Whoever changed a header
there before got half of the change.

**Broken disks.** Images with bytes changed at random in the superblock, the
groups, the inodes and the directories, served to ext2fs by the test itself
(a block service is a few lines): 240 of them in all, on the three
architectures. It refused some, answered others with errors, and never
ended nor stopped. What it needed: each number from the disk looked at
before use, in one place (`read_blocks`), and an entry's length in a
directory, which could be 0 and go on for ever.

**Lesson.** A file system is a parser of what strangers wrote: a USB stick
is data from outside.

## 2026-12-23 — A USB keyboard behind OHCI stopped for good

**Symptom.** On i386 under KVM, in some boots (2 of 8, then 4 of 10) a USB
1.1 keyboard typed on without pause stopped half way through a line, and no
key came any more. The rest of the system went on (mynos-qapq).

**Diagnosis.** A usbd that logged an endpoint waiting for a transfer the
controller did not have: each boot that stopped, and none of the others,
had the endpoint's head back on its empty TD and the transfer's TD never
accessed.

**Cause.** `ohci.c` queued a transfer by writing the endpoint descriptor's
head. On a live endpoint that word is the controller's: QEMU reads it and
writes it back every frame, an idle endpoint's too. A head written between
the two was lost, and usbd waited for ever. The control and bulk transfers
were queued in the same way; there the lost one would have been taken for a
short one that ended well (from the code: not seen happen).

**Fix.** As the specification says: each endpoint has an empty TD of its own
at the end of its queue, a transfer fills it, and only the tail, which is
the driver's, is moved. The head is written only on an endpoint skipped or
halted. Twenty boots, 790 lines typed, none lost.

**Lesson.** In memory shared with a device each word has one writer. A write
that works a thousand times a minute proves little: ask who else writes
there, and when.

## 2026-12-24 — ext2, written: how to know that a cut loses nothing

**The question.** ext2 has no journal: a machine that stops in the middle of
a write leaves a disk to repair. What can be promised is that `e2fsck`
repairs it and that nothing a program had been told was written is lost. It
depends on the order of the writes, and an order wrong by one shows once in
a thousand cuts.

**The test.** Not a machine stopped now and then: every write put down, in
order, on a second disk, by the block service the test itself is
(`tests/ext2/ops.ml`), with, between them, what must be there from then on.
The host makes the disk as it was after any of them, or in the middle of one
(`tests/ext2/judge.py`), runs `e2fsck` and reads the files back. Some
thousands of cuts, a few tenths of a second each.

**What it found, and what it did not.** The writer passed from the first run;
the judge did not. With the order broken on purpose (inodes before bitmaps)
it still said "ok": `e2fsck` marks such a block in use and goes on, and to it
that is a repair as another. For us it is the one thing that must not be: a
disk used so gives the block to a second file. Now it is looked for by name,
and the broken order fails in 87 cuts of 600.

**A leak.** tests/posix's own program, run there, found blocks never given
back: a file removed while a child had it, the child ended, and at the last
close its descriptor still counted. Only those of programs that live count.

**Lesson.** A test that has never failed has not been tested: break the thing
it guards and look.

## 2026-12-24 — A symbolic link took a confined program out of its folders, through pagerd (never on next)

**Symptom.** None: found by reading, before any test, while the symbolic
links of ext2 and tmpfs were being written (mynos-8byl.3).
**Diagnosis.** A service does not follow a link: it answers what the link
says, and the caller's libmynos asks again, so that Fsguard sees the second
path as it saw the first. pagerd opens files for others: it looks at the path
it is given (`permit`, mynos-ih0t), then opens it, and *its* libmynos followed
the link. A confined program could make `l -> /home/user/secret` in its own
folder and map `l`.
**Cause.** A check on a name and an open of the same name are two walks; with
links they can end in two places.
**Fix.** In pagerd libmynos follows no link when it opens (`ELOOP`); pagerd
then asks where the path leads (`realpath`), checks that one, and opens it,
again without following. The second hole of the same day: `set` on an open
file has no path for Fsguard to look at, so a confined program could change
the dates and the mode of what it sees read only; it must now have the file
open to write (`Fsguard.may_set`).
**Lesson.** Each new way to name a file is a question to ask of every program
that opens files for others. `tests/ext2/run.sh fence` has 64 checks of a
confined program on ext2 and on tmpfs; with either defence taken out on
purpose it fails, ten checks and four.

## 2026-12-24 — With symbolic links, deleting a folder deleted another

**Symptom.** Found by a test written for it: Files, deleting a folder that
held a link to a second folder, emptied the second one. `pkg`'s `rm_rf` was
the same; `ls` and `httpd` stopped at a link that leads nowhere.
**Cause.** They walked down where `Sys.is_directory` says yes, and it says what
a link leads to. Until today no file system of MyNOS had links, so the question
"is it a folder?" had one meaning.
**Fix.** What goes through folders asks `lstat`: Files (copies a link as a
link, removes the link), `pkg`, `cp -r`, `find`, `du`, `tree`, `grep -r`,
`scp -r` (leaves it out, and says so), sshd's sftp (lists a link as one, so a
client's recursive copy does not go through it), `httpd` (404).
**Lesson.** A new kind of thing in the file system is a change to every
program that recurses: they were found by `grep readdir`, not by a failure.
`tests/clipboard` has the case, and fails five checks with the old code.

## 2026-12-24 — QEMU's guests: a USB microphone, and a speaker that went quiet

**What was missing.** A USB device lent to a guest worked if its transfers
were control, bulk or interrupt IN. Interrupt OUT (a HID that is written to)
and isochronous (sound) were refused. usbd had the streams already, for
uaudiod: QEMU uses the same requests. Interrupt OUT goes through usb/1's
`bulk`, which carried nothing that such an endpoint has not. No request was
added to the protocol.

**The device.** No machine here has a USB microphone whose samples can be
checked. `tests/usb/fakedev.py` is one: a script that QEMU's usb-redir plugs
in, whose microphone counts, whose speaker checks that what comes counts, and
whose HID sends back each report with one added to every byte. A lost
packet is a number missing, not a sound somebody has to hear.

**What it found.** In usbd, and in uaudiod's own sound, not only a guest's.
When xHCI's ring ran dry (a package being installed held the machine for
more than 24 ms), usbd took the queue for empty and filled it again. But the
event that says "dry" comes behind the last packet's, which had filled it
already. The packets thrown away were still in the controller's ring, and
their events were taken for others': half of the sound was silence from then
on. The first fix, "leave out an old dry event", passed three runs with
almost no empty packets, and was wrong: the script had received 390 packets
a second in place of 1,000, and later none. Now nothing queued is thrown
away; a dry ring gets a few packets more, and their events tell of any that
were skipped. 1,000 a second, with the machine at a load of 111.

The i386 had never run an xHCI at all: the controller's tables were laid out
with `unsigned long`, 4 bytes there, and no lane had tried. Fixed the same
day (mynos-c8rf): what the controller reads is `u64` everywhere, and the
suite's scripted device is on an xHCI there too. The compiler had warned of
it at each build (a shift by 32 in 32 bits).

**Lesson.** A count of errors falls also when less is done. Beside "how many
went wrong", ask how many there were, and how many there should have been.

## 2026-12-24 — A program that said yes to itself

**What was wrong.** approvalsd asks a person before an agent changes things,
or before a program takes a USB device. It took the answer from whoever
called: the asker could run `approve 1 y`.

**What to look at.** Not the program that answers, which is the same `approve`
in both cases, but who started it. The kernel knows the line of processes up
to init: a person's shell has only shells, a terminal and the session above
it; an agent's has the agent. "Never the asker" was not enough: for a USB
device the asker is usbd, and the program that gains is another.

**Lesson.** A confirmation is worth what the check of who confirms is worth.
And look at the ways in beside the door: any program can still type in a
window through display/1 (mynos-ljp7).

## 2026-12-24 — Ariadne's checks out of memory on x86-64, taken for slow ones

**Symptom.** Merging next into ext2, lane b on x86-64: "ariadne: all checks
passed" missing, 215 of 571 lines, the 70 s gone. It looked like a slow or
hung check: the same place each time, also alone on an idle machine.
**Diagnosis.** The same RAM disk stopped at the same line on the build of next
before ext2's step 3. The last line of the console said the rest: `process 1
killed: out of memory`. The section waits for Ariadne's own last words or a
PANIC, not for that, so it waited its whole limit.
**Cause.** Since 26a9b070 (mynos-y66b) the checks want more than 112 MB with
words of 8 bytes, where 66 were enough on 2026-12-22; the test's machine had
96. That commit adds a check of many restyles in a row and changes how the
styles' tables are kept. Measured on the host, 64-bit words, the heap's top:
46 MB before the commit, 111 after, 44 after it without that check. So it is
the check, which keeps all 60 tables and what it looked up in each, to see
at the end that they did not change. The browser keeps none: 4000 restyles
of a page of 3000 paragraphs, only the last table kept, leave 25.7 MB alive
before the commit and 26.6 after, and level off in both.
**Fix.** Of the test only: 160 MB (128 are enough), and 120 s in place of 70:
the i386 had passed at 67 under the lanes.
**Lesson.** Read the console's last line before measuring times.

## 2026-12-24 — next's whole suite: 29 failures, none of them the system's

**Symptom.** The whole suite on next with ext2's step 3: AArch64 clean, one
failure on x86-64 (`dyn` stopped after its `malloc` line, no error), 28 on
i386: ext2's 25, Ariadne's, one of the `js` providers', the graphical
session's.
**Causes.** Four, each to itself:
- ext2 on i386: `createDisk: not found`, of a file that was there. It was the
  one built on 12 December, dynamic, whose loader the test container lacks;
  it is linked statically since 4b8faa55, but the Makefile's own change was
  no reason for `make` to link again. A fresh tree never showed it.
- `dyn`: the test wrote `up = pthread_create(...) != 0` while the new thread
  sets `up = 1`. When the thread is quicker the 1 is written over with a 0,
  and the test waits for ever. Seen once.
- the other three on i386: the load. i386 and x86-64 ran at once, ten lanes
  each on 16 processors; Ariadne's checks were at 268 lines when their 120 s
  ended. Alone, all three pass.
- `vncd` out of memory in 256 MB (mynos-g4hl, seen by agent1, not in this
  run): not a leak. 32 clients one after another, half of them changing the
  pixel format, leave 36 to 45 MB free from the third to the last, and 292 to
  299 MB in a machine of 512. 256 MB had become too few for the session.
**Fix.** `createDisk` depends on its Makefile; the test sets `up` only when
the thread was not made; every boot of the whole system has 512 MB (the
owner's decision; a Pi Zero 2 has as much).
**Check.** The whole suite again, one architecture at a time: 499, 501 and
527 checks, none failed.
**Lesson.** "Not found" of a file that exists is its loader. And two suites
at once save ten minutes and cost the trust in what they say.

## 2026-12-24 — A build from scratch on another machine stopped at its last step

**Symptom.** On a PC with podman and nothing else, `build-x86_64.sh` and
`build-aarch64.sh` built everything, then: "toolchain-to-disk.sh: it did not
fit (34716 KB): a larger disk". The disk was large enough.
**Cause.** Without mtools on the PC the scripts use the dev container's, but
gave it the disk's path on the PC. The container sees the tree as `/mynos`
only: no such file. The message guessed one reason for any failure.
`grow-disk.sh` and `make-sd-raspi.sh` had the same lines, and the first also
passed its files through `/tmp`, which the container does not see. Nobody had
met it: the developers' machines have mtools.
**Fix.** `tools/mtools.sh`, used by the three: the machine's program, else the
container's with the paths as seen from the tree; a file outside the tree is
an error. `MTOOLS=container` tries it on a machine that has mtools.
**Lesson.** What is used only where something is missing is tried by
nobody who has it: give it a switch.

## 2026-12-24 — Who types for the person (mynos-ljp7)

**Symptom.** An approval is a person's since this morning (mynos-tvlq), but
any program could open a viewer of display/1 with input and press Allow.
**The first answer was not enough.** Input to vncd only, started by a
person: right, and then the owner asked "what about vnc though?". vncd takes
connections from 127.0.0.1 with no password, SSH's login standing for it,
and 127.0.0.1 is every local program's address too. httpd's `/screen/ws`
joins to vncd, with the same trust. Three doors to the same room.
**Fix.** One rule, in libmynos (`mynos_notPersons`, approvalsd's moved
there), asked by displayd, vncd and httpd. For the last two the question is
who is at the other end of a TCP connection: netd has both sockets when both
are here, and says so (`peers`). The end that has closed is an error, not
"another machine": else a program could send its clicks and close at once.
**Lesson.** "From this machine" is not "from this machine's person".

## 2026-12-24 — A Unix shell found no program in PATH

**Symptom.** BusyBox's testsuite in MyNOS (mynos-7wqy.1): every `sed`,
`grep`, `xargs` of its script said "Permission denied", though
`/tmp/bin/sed`, a link to `/bin/busybox`, ran when named whole.
**Diagnosis.** `stat` of `/bin/busybox` said `-r--r--r--`. BusyBox's ash
runs a program it finds in PATH only if its mode has an x (`test_exec`),
as dash and bash do; a path with a "/" it gives to `execve`, which does not
look. MyNOS has no execute bit: `spawn` decides (`access` says so).
**Cause.** What `stat` says of a file whose service keeps no modes:
libmynos made 0444 for the RAM disk's and 0644 for the others', and fatfs
said 0644 (ext2.md, 4). So no Unix shell found a program in `/bin` or in
`/usr/local/bin` on FAT: dash in a Terminal no more than BusyBox in MyNOX.
**Fix.** By the owner's word: the RAM disk's files 0555, FAT's 0755 (0555
when read only), said and not kept, as Linux mounts a FAT; ext2.md's table
says so.
**Check.** tests/ext2/links.c: FAT's modes, and a file of the RAM disk
0555. With it BusyBox's `sed`, a link in `/tmp/bin`, is found in PATH.
**Lesson.** A system without permissions still has to say the ones Unix
programs ask for: they decide by them.

## 2026-12-24 — A FIFO gone with its maker, and a umask its child had not

**Symptom.** BusyBox's testsuite (mynos-7wqy.1): `diff` of a folder with a
FIFO in it saw no FIFO; `uuencode` of a standard input from `/dev/null`,
after `umask 0`, wrote 644 for 666.
**Diagnosis.** Three things, each by itself in a small plan. `mkfifo f` and
then `ls`: nothing, and `ls -l f`, before, `prw-------` whatever the mode.
`umask 027; sh -c umask`: 0022.
**Cause.**
- tmpfs swept a pipe with a name away once its maker had ended and nobody
  had it open: right for a local socket's (posix.md, 9), whose server has
  gone, wrong for mkfifo's, which POSIX keeps until it is removed. `mkfifo`
  ended at once, and its FIFO with the next pipe made. tmpfs's `List` left
  out all pipes, and `mkfifo` its mode.
- `umask` was libmynos's alone, in each process: neither `posix_spawn` nor
  `execve` passed it on, so every program started had 022.
- `mknod` was musl's, a call MyNOS has not (the kernel's log: 133).
**Fix.** fs/1's open has `FS_O_KEEP` (512): with `FS_O_MKPIPE`, a pipe that
stays and is listed until it is removed; `mkfifo` asks for it and sets the
mode asked for, less the umask. `mknod` and `mknodat` make a FIFO, and say
EPERM of a device (MyNOS's are services); `mkfifoat` is libmynos's. The
umask goes to a program started in its environment, `MYNOS_UMASK`, when it
is not 022, as the descriptors do (`MYNOS_FDS`).
**Check.** tests/posix: a FIFO whose maker ended is still there, with its
mode, listed in `/tmp` and gone when removed; `mknod` of a pipe and of a
device; a program's umask by `posix_spawn` and by `execve`.
**Lesson.** A pipe's name and a FIFO looked like one thing in tmpfs; POSIX
gives them two lives.

## 2026-12-24 — strptime without %z

**Symptom.** BusyBox's `date -d '1999-1-2 3:4:5Z'`: "invalid date"; its
testsuite's `date-timezone` failed.
**Cause.** musl 1.2.5's `strptime` knows no `%z`, and BusyBox's list of
date formats asks for it (`%Y-%m-%d %T %z`). Any program that reads a date
with its zone meets the same.
**Fix.** By the owner's word, libmynos's `strptime` (`mynos-lib/src/
strptime.c`): musl's own, line for line, under its MIT notice, with `%z`:
`Z`, `+hh`, `+hhmm`, `+hh:mm`, in `tm_gmtoff`. libmynos is first on the link
line, and the shared libc leaves musl's object out (posix.md, 5), so every
program has it. musl's regex, the other limit BusyBox's tests show (`\<`
on an empty match), stays: a whole engine, for a corner.
**Check.** tests/posix: `%z` of `Z`, `+0130`, `-01:30`, `+02`, a refusal,
and a format without it. BusyBox: `Z` is 03:04:05 UTC, `+0100` 02:04:05.
**Lesson.** A file the 64-bit build should see must be in git: its tree is a
copy of what git tracks, and `strptime.c`, new, was not there.

## 2026-12-24 — One question held every secret (mynos-ru0r)

**Symptom.** An agent's question about a secret waiting for its yes, and a
new ssh login got no answer, up to two minutes.
**Cause.** secretsd answered one request at a time and asked the person
inside the request. sshd's keys are secrets as well.
**Fix.** A thread for each connection, as approvalsd has, and at most 8
questions waiting: past them a confined program is refused, so one that asks
without end does not fill the memory with threads. The test logs in by ssh
while the question waits, and looks before answering: afterwards a login that
had been held would pass too.
**Lesson.** A service that waits for a person must wait beside its work, not
in the middle of it.

## 2026-12-24 — A contract net gave three parts to one machine and one to the other

**Symptom.** Lane h, now and then: four parts called for together, two
machines alike, and "a 3, b 1" in place of two and two (mynos-0ffz, since
12 December; any architecture). All the parts were done.
**First diagnosis, wrong by half.** Read in the code: the asker adds to each
offer's load the tasks it gave that machine (`given`), and agentd says as
load the tasks running, that asker's too: counted twice. True, and mended;
measured, 11 uneven in 160 before and 8 in 160 after: no difference. So the
offers behind each choice were printed.
**Cause.** Two, one behind the other. A machine holds as many offers as it
may run tasks, three: of four calls that come together each machine declines
one ("busy: 3 of 3"), though most of the offers held are dropped a moment
later. In all 12 uneven rounds the last part had one offer only, from the
machine with two parts already. Asking the other again was not enough: 21
in 240. It answered now, with the part it was running in its load, counted by
the asker as well: two against two, and the free memory chose the wrong
one. The double count had been there all along, hidden by the refusal.
**Fix.** Both. `Agents.announce` asks a machine that declined as busy again,
twice at most, if the best offer comes from one with more of this program's
tasks; agentd leaves out of the load it says to a program the tasks that
program gave it against an offer, and every way of accepting one counts
them (`accept`, the model's `accept_offer`), not `announce` only.
**Check.** 256 rounds on 16 pairs of machines at once, none uneven (some 18
were to be expected); a round takes 6.92 s on average, 6.86 before.
**Lesson.** A cause read in the code is a guess until a count changes. And a
fix that changes nothing may still be half of the right one.

## 2026-12-24 — /etc/SECRETS: a guard by name, on a disk that ignores capitals (mynos-5nvd)

**Symptom.** None seen: found by reading `fatfs`, while weighing ext2 as the
system's disk.
**Cause.** `fatfs` gives the disk's `etc/secrets` to secretsd alone, and knew
it by its path as text. FAT finds a name however it is written, so
`cat /etc/SECRETS/wifi.env` opened the file and the guard saw another folder.
Renaming `etc` did as much: `etc2/secrets` is no guarded name. The check of
confined programs (`Fsguard.guard`) compared text too, so what a profile hides
or makes read only was neither under another case.
**Fix.** One guard, `Fsguard.secrets`, for any service that has the system's
disk: names compared as the file system compares them, `etc` never renamed, a
second name for a secret refused (ext2 has links). `Fsguard.guard` compares a
`fatfs`'s names without case, another machine's included (`self/fatfs`). The
keeper is asked of the registry at each such request, no more remembered: its
pid could become another program's.
**Checks.** Lane b types them: by capitals, confined and not, by a rename of
`etc` and of `/ETC/`. Run first on the code as it was: `cat /etc/SECRETS/x`
printed the secret, a confined program opened it, and so did `etc2/secrets/x`
after the rename.
**Lesson.** A guard by name must compare names as the one that opens them
does.

## 2026-12-24 — ext2: our own check after a power cut (mynos-8byl.4)

**Why.** A disk not left clean was read only until `e2fsck`, on a Linux
machine: a nuisance for a stick, a machine that cannot save for the system's
disk.
**What.** `ext2check.ml` puts right what ext2fs's own order of writes can
leave, and refuses the rest without touching it. It reads everything first
and keeps what it would change; then writes, in the order ext2fs has. It knows
a disk only as two functions, read and write: the same file runs in ext2fs and
on the host on image files (`checkimg`), where thousands of disks take
seconds, and no machine is started.
**Found on the way.**
- By breaking images at random: with the bit of a reserved inode clear in the
  map, the check freed that inode's blocks (the ones kept for a larger table
  of groups). Those are in use whatever the map says, now.
- By reading: ext2fs wrote its tables of block numbers in no order. One new
  table could be on the disk after the one that says where it is; a cut
  between the two leaves random numbers inside a file. No recorded cut had
  met it. The lowest go first, now.
**Checks.** Lane k: every cut also repaired by ours, and `e2fsck` then finds
nothing; the repair cut in the middle; 1,600 disks broken at random a run; a
disk with leaked blocks and wrong counts put right by MyNOS and then written
by 300 operations. A judge that never says no is no judge: given a check that
lies, it failed as it should.
**Lesson.** Code that repairs wants inputs nobody designed: the cuts, all
ours, passed at the first try; random damage found the bug in a minute.

## 2026-12-24 — The keys the tests lost never reached MyNOS (mynos-kd0d, mynos-l8wd)

**Symptom.** Now and then, on a busy host, a check typed `[run_ocaml]` and
the shell got `[run_OCAML}`, or `/home/user/th.ml` and got `/her/th.ml`. The
same check passed when run again.
**Diagnosis.** QEMU's own trace (`ps2_put_keycode`, `pckbd_kbd_read_data`)
has every byte the keyboard sent and every byte consoled read. On a quiet
host, and with 8 lanes at once, none was missing. With the VM's processors
starved (nice, and 6 busy loops on their one CPU) 1 line in 8 arrived whole,
and the missing bytes had been dropped by QEMU, before MyNOS could read them.
**Cause.** QEMU's PS/2 keyboard holds 16 bytes: a letter with Shift is 6. A
guest that does not run for 150 ms has it full, and what comes after is
dropped, a release of Shift like any other. `tools/type-keys.py` typed a key
every 50 ms whatever the machine did.
**Fix.** It asks the monitor for the controller's status (port 0x64, whose
bit 0 says that a byte waits; reading it changes nothing) and types the next
key when the last has been read. Same starvation: 8 lines in 8. AArch64's
machines have no such port and type as before.
Another cause looked the same: on the Pi (KVM) the prompt came before the
disk was mounted, and the agent, typed at once, found no settings
(`0 tokens in`). The seventh boot waits for the disk too.
**Lesson.** A test that types must wait for the machine, not for the clock.

## 2026-12-24 — The fence had no back wall: a disk's sectors (mynos-bn4n)

**Symptom.** Asked while closing `/etc/SECRETS`: what else leads to the same
bytes? Tried in a machine: under `ns -p task` a program connected to `ata0`
by name and got sector 0.
**Cause.** The file services check who calls; the disks' drivers under them
did not look. From the sectors one reads any file, the secrets too, and the
same handler writes them.
**Fix.** The five that serve block/1 (`ata`, `ahcid`, `vblkd`, `sdhcid`,
`umsd`) refuse whoever is not of the system's namespace, one system call a
request: in OCaml in `Block.serve`, so that a new driver has it; in C one
line each (`mynos_fromSystem`). Stricter than the file services, which let an
`ns new`, not confined, reach everything: nobody but them reads sectors, and
a driver starts before `mountd`, whom it cannot ask.
**Still open.** Any other service a confined program can call by name, and
that has no check: each must remember to have one. The other way round, a
profile that says which services are there, is to be proposed.
**Lesson.** A check on the front door is worth as much as the other doors:
list all that lead to the same thing.

## 2026-12-24 — "The host fetched a page" failed now and then: MyNOS answered a caller who had left

**Symptom.** Lane e on x86-64, on two machines: "the host fetched a page from
a server in MyNOS" failed, every check of the guest passed, "a server: the
host connects to port 80" among them. netd's TCP had just been changed.
**Diagnosis.** That boot alone, up to the check, 112 times before the TCP
change and 112 after, the client's attempts written down with their ports:
6 failures and 7. The change has no part in it. In all 13 the guest says
"connection from" the port of an attempt the client had given up 5 s after
making it.
**Cause.** QEMU takes the host's connection at once and hands it to the guest
when there is one, trying again meanwhile. An attempt made while MyNOS
starts may reach the server just after the client's 5 s; the guest's
test serves one connection and closes: the page went to nobody, and the later
attempts found no server.
**Fix.** Of the test's client: it waits on its attempt for as long as it has.
280 boots, none failed, each at the first attempt.
**Lesson.** The change that came last is the first suspect, not the culprit:
the same count before and after acquits it.

## 2026-12-24 — Native OCaml programs that did not start on last week's kernel (mynos-8v7f)

**Symptom.** Native Ariadne built from next, on a Pi 400 of some days before:
`Fatal error: Failed to allocate signal stack for domain 0`, exit 134.
**Cause.** The signals for a thread's own faults (mynos-tlvd) gave
`sigaltstack` a kernel call, 51, and its error to the program. OCaml 5 asks
for a stack for each domain as it starts, and a kernel without the call
refuses. Such programs run without fault signals as they always had.
**Fix.** Refused, `sigaltstack` asks for "no stack", which every kernel with
the call grants: refused too, the kernel is an older one, and the stack is
only remembered. Where the call is there, a stack that is not the program's
is still EFAULT, and now the one before is kept.
**Not reached.** 2.0.1 as released: it is of generation 2.0 and is not
offered these packages. And no OCaml package published had the fault: all
were built before the call.
**Lesson.** A library linked into the programs meets older kernels than its
own: a new call needs its answer for "not here" on the day it is added.

## 2026-12-24 — Ctrl-C over ssh gives a program its time (mynos-mirw)

**Symptom.** QEMU, which on Ctrl-C ends in order with 0 at the console,
ended with 137 in a session of sshd's.
**Cause.** sshd sent SIGINT and then killed at once whatever was still
alive: right when no program handled the signal, before mynos-uqn.
**Fix.** What consoled and the terminal window do: a program that handles
SIGINT stays in front, its read ends (EINTR), and a second Ctrl-C within a
second ends it. sshd counts that second from when the signal has been sent:
it sends it by a `sh` of its own, which takes a while on a slow machine.
tests/ssh/ctrlc.py, in the packages' test over ssh. nettools is 1.14.
**Lesson.** The first "after" was the old sshd: the package's version in the
log said so, and the index MyNOS reads is made by a later step of the build.
And a test over ssh waits for what it is shown, as one at the keyboard does.

## 2026-12-24 — nettools 1.14 published

mynos-packages af9d75b, index-2.1 only, nothing else changed, on the
owner's go: Ctrl-C over ssh (mynos-mirw), a line typed ahead (mynos-8nx6).
Built at 3ee7e25f: `pkg-build.sh` had kept the archive of the tests, whose
stamp named an uncommitted tree; moved aside, built again, and only
`package.json` differs. As utils 1.7, it names primitives newer than
2026-12-23's: an older 2.1 lacks them, and `pkg` there goes by the sources,
or says that a newer MyNOS is needed (not tried on such a system).

## 2026-12-24 — mediad encodes MP3 (mynos-103v)

The owner's: an MP3 encoder is needed, for Euterpe first. media/1 has
`encode_open`, `encode`, `encode_end`, `encode_close` (media.md, choice 14):
LAME 4.1 in `third_party/lame`, each encoding a thread of mediad's outside
its lock; `Media.encoder` writes a file, the command `encode` makes an MP3 of
a WAV.
**Measured** (15 s of sound, the best quality): in QEMU with KVM 42 times
as fast as it plays on x86-64, 43 on the i386 with the files in /tmp, 14 on
AArch64 (a Raspberry Pi's KVM). On the i386's IDE disk 6: the time was the
file's writing, not the encoding's; LAME alone takes 0.25 of the 2.7 s. A
tone played while two files were encoded: whole, no period of it out of
step, on the three. ffmpeg decodes each file to the frames it had.
**Two races**, seen reading it over: a request that comes as soon as the one
before is answered found it "not answered yet"; one that comes as the
encoding ends would have waited for ever.

## 2026-12-24 — run-tests.sh: the lanes not run are skipped, not failed (mynos-pj5q)

`LANES=g` printed 376 FAIL, those of the other lanes, and mynos-5t3c was
opened for checks that had not been run. Each check has its lane now (`of g`
before the first of a group, placed from the lanes' own logs): not found
and its lane not run, `skip ... (lane g)`, which does not count. A new check
goes under the `of` of the lane that prints it; when that is wrong the
suite says so (`note  found, but not in lane g's log`).
**Lesson.** The first version said "skip" also of a check without a lane,
and a full suite with 38 failures looked like one with 1. A check whose lane
is not said counts as failed.

## 2026-12-24 — A fence that names what is inside, not what is out (mynos-belk)

**Symptom.** After the raw disk (mynos-bn4n), the question was which other
services an agent's task reaches. Nearly all: each had to remember to look at
who calls, and `power/1`, `supervisor/1`, `clipboard/1` did not. The
recorder, a kernel's call, was open too: everybody's messages.
**Fix.** The profile names the services (`service NAME`); the registry
answers only for those, and the kernel refuses the ports of the others. A
service written tomorrow is outside until a profile names it.
**Found on the way.**
- A program that confines itself has the ports of its services in its memory
  and never asks the registry again: tests/ext2's fence got `EIO` from its
  own disk. The services that are there are granted when the fence is made.
- mountd answered "not confined" for a process that had ended. `Fsguard`
  keeps the answer by namespace: a child of a task that asked for a file and
  was killed at the right moment would have opened the file services to the
  whole task. Read, not reproduced.
- mountd started again gave its confined processes the system's table, and
  the old namespaces' numbers to new ones.
- `ns -p task` inside a fence had the whole `/tmp`, where the task had a
  folder of it: a profile's lines that mount a whole service were not held
  to what the asker had.
- A test's child reported to its parent through a port with no name, and
  the fence stopped it: right, and the test names its service now.
**Lesson.** "Whoever is not forbidden may" needs every author to remember;
"whoever is named may" needs one. And an unknown caller is a stranger, not
the system.

## 2026-12-24 — A disk the host held for ten seconds, and a broken file system (mynos-mii0)

**Symptom.** Beside other work the ext2 test "written" failed twice: on i386
the program found an empty disk that was right; on x86-64 a rename was refused
with `EINVAL`, half done, and `e2fsck` found errors. Alone, it passed.
**What it was not.** A machine starved of processor (eight on one: slow, and
right), a service's one second for a caller to speak (no such line in the log
after 800 pauses), a clock measured badly at boot. And not the new check of
ext2fs, suspected for being new.
**Cause.** `EINVAL` was ext2fs's own answer: something under it had failed.
`ata` waited for the drive by counting, 10 million reads of its status, some
8 seconds. Under QEMU the drive is a file: a host whose disk is busy holds a
write longer. Holding one for 12 s gave the x86-64 failure at the first try.
**Four faults, one under the other.**
- `ata` gave up by a count, not by the clock, and left the drive in the
  middle of a command. Now 30 s, a reset, and the same request twice more.
- `ata` did not look at the outcome of a write's last block: a write of up to
  16 sectors that the drive *refused* was taken for done. Found with a bad
  sector (QEMU's blkdebug) that nobody complained about.
- ext2fs went on writing after a write that failed, with a memory that was no
  more the disk's. Now it stops there: the disk is what a cut leaves, and the
  check of the next start is for that.
- `opendir` did not read the folder; `readdir` did, and gave its error as an
  end. OCaml's `Sys.readdir` does not look: a folder that cannot be read was
  an empty one. That was i386's.
And a disk's error had no name in fs/1, so programs were told `EINVAL`: `io`,
`EIO`.
**Checks.** Lane k: `held` (a write held 12 s by QEMU's monitor; the old
driver fails it), `refused` (a sector that cannot be written: the program is
told, nothing more is written, our check puts the disk right), `unread` (a
folder that cannot be read; the old library showed it empty). By hand, a hold
of 45 s: reset, asked again, all there.
**Who waits.** No client of block/1 gives up: typed calls and libmynos wait
for the answer, and init does not judge a driver that is silent (looked at in
the code). So a drive that is gone would cost each request minutes: after one
that failed three times the wait is 1 s, until the drive answers again; and
init waits for the disk's cache 40 s at most before the power goes.
**Not known.** Whether that host held its disk that long: the logs of the two
failures were not kept. Both symptoms come from such a hold, and their runs
took 35 and 38 s in place of 13.
**Lesson.** A limit counted in turns is a limit in seconds that nobody chose.
And an error that is dropped at one level is a wrong disk two levels up: try
each driver with a drive that says no.

## 2026-12-24 — writev into a pipe: two writers' bytes mixed

**Symptom.** None seen; found while looking at `bc`'s slow writes
(mynos-7wqy.1): libmynos's `writev` sent one write request for each piece.

**Diagnosis.** A check in `tests/posix` (two processes, 200 `writev`s each of
three 40-byte pieces into one pipe, the reader looking at every 120 bytes)
failed on /tmp and on the FAT disk with the old libmynos.

**Cause.** `writev` was a loop of `write`s. POSIX wants a write of up to
PIPE_BUF bytes into a pipe whole, with no other writer's bytes among them;
musl's stdio writes its buffer and the new bytes with one `writev`, so a
line from two processes could be split by the other's.

**Fix.** Up to PIPE_BUF bytes in all, the pieces gathered on the stack and
sent as one write (one request, not one a piece); more than that, a write a
piece, as before. The check passes.

**Lesson.** A call made of others keeps their guarantees only if it is one
of them when the standard says it is.

## 2026-12-24 — MyNOX's image: what MyNOS's init and RAM disk needed

**Context.** mynos-7wqy.2: a second image, `systems/mynox`, beside
`system/` (moving `system/` would have touched every branch): MyNOS's
kernel, init and services, BusyBox's ash at the console.

**Two things the image needed, both small and for both systems.**
- *400 names of one file.* BusyBox is one program with a name for each
  command; the RAM disk had no links, and 400 copies of 1.3 MB would not
  fit. `createDisk` now gives two names the same contents when they come
  from the same file, as hard links do: the image is 7 MB. MyNOS's list has
  no file twice, so its RAM disk is the same, byte for byte.
- *A login's environment.* ash wants PATH, HOME and its folder from who
  starts it; MyNOS's `sh.byte` sets its own. init.rc has `env NAME=VALUE`
  lines now (init.rc's alone: a package's rc file cannot set them), for
  every program init starts, and the shell starts in HOME. MyNOS's
  init.rc has none: nothing changes there.

**What showed at its console.** `cat` asks the kernel for `sendfile` and
`id` for `getgroups` (mynos-7wqy.8, logged on the console); `ps`, `df`,
`mount` and `free` want `/proc` (mynos-7wqy.9).

**Lesson.** The second system cost two small changes to the first, and
neither is MyNOX's alone: a tool that copies a file once per name, and
an init that gives no environment, were limits of MyNOS too.


## 2026-12-24 — What a small write to a pipe costs (mynos-fv2x)

**Symptom.** BusyBox's test "bc printing of numbers" (`bc | bc | md5sum`,
3.8 million writes of a few bytes, bc flushes at each) takes 8 seconds on
Linux. In MyNOS under KVM it was thought to take 14 minutes: that was the time
of bc's 69 tests together, never taken test by test. Alone it takes 87 s on
one processor, 115 on four.

**Diagnosis.** The same pipeline in a machine with only mountd and tmpfs
(x86-64, KVM): 87 s on one processor, none of it idle, and tmpfs took 70% of
it. Its requests, one byte each: 6 to 7 µs to a file, whatever they
ask.

**Cause.** Three things done at each request, needed at few. With a pipe
anywhere in the system, every request was decoded twice (once to see whether
it was a pipe's, once to answer it), a file's too. Whether a pipe still has a
reader, or a writer, was asked of all the descriptors of all the programs, up
to four times a request. And after each request all of them again, to see
whether somebody waits.

**Fix.** One decoding (`Ipc.answer_request`, for a request decoded already);
a pipe has the list of its descriptors; who waits is noted where it starts to
wait, and the ticker finds when nobody does.

**Measured** (seven times each, the median; the same output, Linux's):

| | one processor | four |
|---|---|---|
| `bc \| bc \| md5sum`, shortened | 2.26 to 1.88 s | 3.06 to 3.02 |
| `seq \| dd bs=1 \| wc` | 1.05 to 0.87 s | 1.48 to 1.18 |

The whole test on one processor: 87 to 69 s. What stays is the design's: a
write is a connection, a message and its answer, some 7 µs where Linux's call
takes about 0.3 (measured later on the same machine, Linux not in a VM: the
same BusyBox writes bc's lines to a file 24 times faster; it computes, and
compresses files, 1.1 times faster); and on four processors a pipe costs up to 1.6 times one
processor's: tmpfs answers the writer and the reader together, the second on
an idle processor that an IPI wakes from `hlt`.

**Lesson.** Time the thing complained of by itself before looking for its
cause. And two of my own measures were wrong first. The benchmark's reader
printed a line at its end, and a first word to a console that is not there
waits a second: 50 µs an operation that did not exist. And one run each on
four processors said "45% faster": the same program differs by as much from
one run to the next. Repeat, and compare a program with itself before with
another. `tools/bench-pipes.sh` has the measure.

## 2026-12-24 — What the C library calls for a program (mynos-hrgj)

**Symptom.** DOSBox's `realpath` failed: a program that names no `readlink`
itself got musl's, a Linux call nobody answers. libmynos comes before the C
library in the link and is not searched again.
**How many.** Each of musl's 1300 functions linked alone, on the three
architectures, and the objects of musl's that libmynos replaces looked for in
the map. `readlink` came right by now, by accident (libmynos's files follow
links since ext2). Left: `execve` for `wordexp`, sockets for 36 functions,
and 30 (time zones, locales, catalogs) through `__map_file`, which makes
Linux's calls itself: `TZ=:/a/file` was UTC.
**Cure**, in `linux.c`, the object every program takes: a table that names
`readlink` and `execve`, so that their objects come with it, and that
`--gc-sections` drops with what is not reached; and a `__map_file` of ours. A
`GROUP` of the two libraries would not do: the linker finishes the C library,
musl's `readlink` in it, before it turns back.
`tests/posix/alone.c` is a program that calls none of them itself.
**Not sockets.** `socket` was in the table first. Its object has a
constructor (sockets inherited), so nothing of it was dropped: 21 KB more in
every program, and the i386's RAM disk past its 64 MB, a system that did not
start. `getpwnam`, `syslog` and `if_nametoindex` have nobody to ask here
either way.
**Left as they are.** `pthread_cancel` and `setuid`'s family use musl's own
signals inside.

## 2026-12-24 — A file system in debt: what the disk refuses is owed to it (mynos-tvzi)

**Symptom.** After mynos-mii0: what does `fatfs` do when a write fails in the
middle of a change? Tried with a disk that refuses nine writes from a chosen
one on: mostly nothing bad, since its FAT is whole in memory and goes to the
disk again; at 4 points of 23 a wrong disk, once a file of 155 KB that had
become empty.
**Choice.** ext2fs, that morning, had been made to stop at the first refusal
until the next start. For the system's disk that is a machine that cannot save
because a host was busy; and FAT has no check at the start. So neither stops:
tables and folders are never refused, but *owed*, in order, and tried again
every two seconds; while something is owed no change begins, and `fsync` and
`close` say `EIO`. A file's data are refused at once, their clusters given
back. It is in `Sectors`, for both.
**Also.** Truncating, `fatfs` freed the clusters before the entry stopped
naming them: a cut between the two left them to two files. The entry goes
first now.
**Checks.** Lane k, `shaky`: random operations on ext2, FAT16, FAT32, with
nine writes refused, all from one on, or one sector for ever; what is on the
disk must be what MyNOS says is there, and `e2fsck` or `fsck.fat` agree. By
hand, some 130 points more.
**Found by the test.** OCaml's `Out_channel.with_open_*` drops the error of its
last write (`close_out_noerr`): a program that saves so does not know that the
disk was full. 99 uses in MyNOS: its own issue.
**Not solved.** FAT after a power cut in a `rename`: two names of one file,
"share clusters" for `fsck.fat`. There is no order of FAT's writes that avoids
it; a check at the start would.
**Lesson.** A failure that may pass wants patience, not a verdict; one just has
to keep what is owed, in order, and promise nothing new.

## 2026-12-24 — "saved", on a full disk (mynos-5vxi)

**Symptom.** A test that wrote on a disk that refuses was never told
(mynos-tvzi).
**Cause.** Not MyNOS's: OCaml's `Out_channel.with_open_bin` closes with
`close_out_noerr`. A channel keeps 64 KB, so a small file is written only by
that close, and its error is dropped. The editor said "saved" on a full disk,
and had emptied the file before: the old text gone, the new one too.
**Fix.** Module `Save` (mynos-lib). `with_open_*`, the same but for that error,
in 27 files of the system. `Save.file` for what a person would miss (the
editor, the text window, Settings, what starts at boot, sh's history): the new
file is written beside and takes the old one's place only when it is whole. Links,
files of two names and `/etc/secrets` are written in their place, as before.
**Left.** The packages (paint, studio, basic, nettools...) and Ariadne: 54
uses, to change with their next versions.
**Check.** Lane k, `save` and `savefat`: a disk filled to the last sector, the
old file still there, the new one not; `/tmp` too. The test also shows that
`Out_channel`'s says nothing.
**Lesson.** The most used way to write a file may be the one that cannot say
no.

## 2026-12-24 — The i386 did not start: a RAM disk of 64 MB and 90 KB

**Symptom.** The whole suite on i386 stood still for half an hour, three lanes
waiting for a shell; the other two architectures were clean. In the boots' log:
"RAM disk too large, not mapped".
**Cause.** The i386 kernel maps the RAM disk by at most 16 page tables, 64 MB.
On `next` the system's was 65.9 million bytes; a small module in every program
(`Save`) took it to 67.2, past 67.1.
**Fix.** 32 page tables, 128 MB: it is in memrofsd's address space alone, with
2 GB free above it.
**Lesson.** A limit that the tree walks towards wants a check in the build, not
a boot that says so and goes on without a disk.

## 2026-12-24 — SSH into MyNOX

**What.** mynos-7wqy.11: MyNOX's image has secretsd and nettools' sshd
(from the tree's package), its fstab the secrets line; init.rc starts
sshd, which runs the shell SHELL names (nettools 1.15, JOURNAL-apps).

**Found on the way.** Two `pkill -f` on super6k matched the ssh command
that carried them and killed it, a second time: a pattern that is in the
command line of the one who runs it finds that one too. Processes are
stopped by their pid, or by a pattern built so that it does not match
itself.

**Lesson.** The second system's first login cost one fix, in a package:
the kernel, libmynos and the services were already enough.

## 2026-12-25 — env -i, and the child started at /

**Symptom.** configure, started as `env -i PATH=... sh ./configure` in
/tmp/hello-2.12.1 on MyNOX, said "can't open ./configure: no such file".

**Diagnosis.** The same line without `env -i` worked; the program `env`
started began in /.

**Cause.** libmynos took the current folder from PWD lazily, at the first
call that needed it. BusyBox's `env -i` empties the environment first, then
execs: exec asked for the folder only then, found no PWD, and gave the new
program /.

**Fix.** The folder taken by a constructor, before main. A check in
tests/posix (a program in /tmp that empties its environment still finds
itself in /tmp) failed before and passes.

**Lesson.** What a process inherits through its environment is read at its
start, before the program can change the environment.

## 2026-12-25 — MyNOX 0 tried: half an hour, and configure

mynos-7wqy.3, in systems/mynox/README.md: half an hour of usual work in
MyNOX (what failed filed, mynos-7wqy.12 to .16), and GNU hello's configure
timed against Linux in a VM of the same size: 5.4 s against 1.2. Nearly
all of it is the 2,460 processes: a fork in ash costs 2.5 to 3 ms on MyNOS,
40 us on Linux; the files cost some 0.3 s in all. Noted on mynos-7upx.

## 2026-12-25 — vi without a file fell: open(NULL) (mynos-ma4h)

**Symptom.** In MyNOX, `vi` and `vi -c q` ended with a segmentation fault;
`vi FILE` worked. The same BusyBox on Linux is fine (Cesare's first try).

**Diagnosis.** The `next` session found it: BusyBox's vi opens its file
with `open(NULL)` when it has none (file_insert from init_text_buffer) and
expects EFAULT. libmynos's open looked at the path at once (device(): a
strncmp at address 0).

**Cause.** No call of libmynos that takes a path asked whether it had one:
Linux answers EFAULT, the kernel's own check of the address.

**Fix.** Every call that takes a path gives EFAULT for NULL: open, openat,
the stats, access, chdir, mkdir, rmdir, unlink, rename, link, symlink,
readlink, chmod, chown, truncate, utime, statfs, mkfifo, mknod, opendir,
fopen, remove, shm_open and the rest (`utimensat(fd, NULL)` stays
futimens, `freopen(NULL)` legal). tests/posix calls each with NULL;
sec_mynox opens vi by hand, without a file and with one, and types into it.

**Lesson.** A program's mistakes Linux answers with an error are part of
the interface: a program may count on them.

## 2026-12-25 — ping: an ICMP echo socket over netd's Ping

**Symptom.** `ping www.repubblica.it` resolved the name, then "can't create
raw socket: Socket type not supported".

**Cause.** BusyBox's ping wants `socket(AF_INET, SOCK_RAW, IPPROTO_ICMP)`;
libmynos has TCP and UDP only, and netd offers no raw sockets.

**Fix.** That socket is now an ICMP echo socket and nothing more: an echo
request sent is netd's Ping (the one MyNOS's own ping asks), and its reply,
when it comes, is made in libmynos (an IPv4 header, the echo reply with
the request's id, sequence and data) for recvfrom, which waits and lets a
signal through (BusyBox sends from SIGALRM's handler). Any other protocol
on SOCK_RAW is refused. sec_mynox: `ping -c 2 10.0.2.2`.

**Lesson.** One use of a general interface can be given whole without
giving the interface: the program cannot tell.

## 2026-12-25 — "I don't even know how to shut it down"

**Symptom.** In MyNOX `poweroff` and `halt` said "can't open '/proc'" and
the kernel logged Linux's sync; `poweroff -f` got "Function not
implemented" (reboot); MyNOS's `/bin/reboot` and `shutdown.byte` did
nothing there, or were not found.

**Cause.** BusyBox's halt, poweroff and reboot without -f look for init by
its name in /proc, then signal pid 1 (MyNOS's pid 1 is not init); with -f
they call sync() and reboot(), which the kernel has not.

**Fix.** libmynos's reboot() asks init's power service (any process may,
init's rule), which has the disks write what they keep and then turns the
machine off or restarts it; sync() asks each file service of /mnt
something, which makes fatfs write what its writes left, as init does.
BusyBox is configured to call telinit without -f (its own init left out),
and MyNOX's `/sbin/telinit` and `/sbin/shutdown` (-h, -r, now, +M, HH:MM)
are small scripts over poweroff -f and reboot -f. sec_mynox ends with
`poweroff`, a file written just before it, and finds QEMU ended by itself
and the file whole on the disk.

**Lesson.** Turning off is the first thing a person tries and the last
one a test does: now the test does it too.


## 2026-12-24 — A test that waited 90 seconds for a QEMU that had ended

**Symptom.** One whole round in several: on AArch64 `pkgssh`'s eleven checks
failed together ("sshd answers" the first), its section 90 s long; the same
lane passed twice on two machines at once after.

**Diagnosis.** 90 s is what the script gives the boot. 936 boots of the same
machine all reached the prompt, in 2 or 3 s: not the system. The script did
not look whether QEMU was there, and said nothing.

**Cause (likely: that round's log was not kept).** Its fixed port, 47232, is
in the range Linux gives to any connection (32768 to 60999), as all the
tests' ports are (47000 to 47999). With a connection of the container's own on
it, QEMU ends at once ("Could not set up host forwarding rule") and the
section fails in the same way, in the same 90 s.

**Fix.** The tests' container keeps those ports out of the range
(`ip_local_reserved_ports`); the script stops when QEMU has ended, with
QEMU's words, which the suite prints.

**Lesson.** A fixed port belongs below the ephemeral range, or reserved. And a
test that waits for a program looks whether it is still alive.

## 2026-12-25 — displayd's 32 windows (mynos-uh08)

The owner, on reading the X server's plan: "Only 32 windows?? That's crazy".
`displayd` had a table of 32, and one of 32 layers. A table that grows by
moving would not do, since pointers into it are kept across requests: room for
4096 windows (1024 layers) is reserved with `mmap`, memory comes with the
first touch, and the loops go to the last one in use. The top bar's tabs
shrank to nothing past some twenty: no narrower than 40 pixels now, a page
of them with the focused window in it, and "+N" last, which a click follows.

## 2026-12-25 — X.Org's server in a window, xeyes on it (mynos-1vvg.1)

The owner: "I want to see xeyes on mynos". `ports/xserver`: X.Org's
server and its libraries, static, with a display part of ours on display/1.
It started the first time; what went wrong was around it: meson looks for
static libraries only where the compiler does (`libmd` "not found", though
built), and the disk's `/local` is `/usr/local`, so that the first try
found no program. X hides its pointer over an empty root window: displayd's
arrow is left there instead. Results in doc/decisions/xserver.md.

The Pi's lane c, not run since the lanes were told apart (mynos-pj5q),
said FAIL of a USB stick that lane j puts in: three checks had the wrong tag.
It also met a boot that never reached the shell: every OCaml program started
after `jsd` silent, the C services well; not again in 76 boots (mynos-nzhr).

## 2026-12-24 — The whole system on ext2 (mynos-8byl.4, step 3)

**What.** A card of two partitions, FAT for the firmware and ext2 for MyNOS,
starts and lives: `/etc`, `/home`, `/var`, `/usr/local` on ext2, the boot files
at `/boot`. By choice: the scripts make FAT disks as before.
**How it is chosen.** One process looks for the disk, not two that agree:
`fatfs` finds an ext2 volume and becomes `ext2fs` by `execv`. init sees the
same service, with the same pid; a FAT disk has not a process more, and the
others' pids are the same.
**The name.** Six places knew the disk as `fatfs`. They ask the mount table
now, where `fstab` says `disk` until the service that has it says its name.
**Check.** Lane k, `system`: started; files of both partitions; `wifi.env`
moved; the secrets refused by name and by a rename; ext2fs killed and back;
the power cut while the shell writes, the disk checked at the start, and Linux
finds nothing wrong.
**Lesson.** execve, written for Unix's sake, was the simplest way for a service
to turn out to be another.

## 2026-12-25 — /etc, nettools' names, and a terminal that was none

Three small ones from MyNOX 0's half hour (mynos-7wqy.12, .13, .15).

**/etc.** crontab said "unknown uid 0", nslookup reached no server: MyNOS's
disk has no passwd, group or resolv.conf, and netd's DHCP answer was in
netd alone. `mynox-etc`, started by MyNOX's init.rc after netd, asks netd's
config for the name server and writes resolv.conf at each boot, and makes
passwd, group and shells where missing (one user, uid 0, `user` and
`root`). MyNOS's /etc is the same disk's; MyNOS reads none of them.

**nettools' names.** sshd's nettools.byte was on the RAM disk, its commands
nameless: a script, `nettool`, under each name runs `nettools.byte NAME`
(BusyBox's whois and nc stay theirs).

**isatty.** `ssh user@mynox "sh -s" < script` ran ash interactive: prompts,
echo. libmynos's TIOCGWINSZ answered the console's size, or 80x25 when it
had none, so every console was a terminal. sshd's console with no terminal
now answers Size with "not a terminal", and libmynos's TIOCGWINSZ gives
ENOTTY for it (other failures keep the old default). MyNOS's sh asks the
size through Console.size, which falls back as before. sec_mynox: `[ -t 1 ]`
false without a terminal, true with one.

**Lesson.** Each was a default that held while one program used it: the
second system's programs ask the questions the first never did.

## 2026-12-25 — MyNOX 1: tcc, make and git inside, in one night

**What.** mynos-7wqy.4, x86-64: TinyCC (mob b7f9029d), GNU make 4.4.1 and
git 2.47.1 (zlib 1.3.1), each a recipe in ports/ that fetches and checks
its sources and cross-builds with musl-gcc and libmynos; MyNOX's RAM disk
takes what is built (doc/decisions/mynox-toolchain.md). In MyNOX `cc -o
hello hello.c` takes 0.03 s, make builds a project, git commits.

**How tcc makes MyNOS's programs.** Its implicit switches: `-static
-Wl,-Ttext=0x40000000`. `/usr/lib/libc.a` is a linker script, `GROUP (
libmynos.a libc-musl.a )`: libmynos first, as MyNOS's links. What those
links ask with `-u` (libmynos's stdio, its Linux calls, memcpy) is in
crt1.o: musl's, linked with an object that refers to them. A first try,
a tcc built for the container linking a hello for MyNOS, ran at once.

**Found on the way.**
- tcc found no libtcc1.a: `--libpaths=/usr/lib` takes the place of tcc's
  own `{B}` (its folder); `{B}:/usr/lib`.
- GNU make names `bsd_signal`, which is in musl's signal object with
  `signal`: musl's object came in, and `signal` was defined twice. libmynos
  gives bsd_signal and __sysv_signal too.
- git's static helpers (daemon, http-backend, imap-send, git-shell,
  scalar) are 3 MB each: left out; git's hard links share one copy now
  (createDisk compares the files' inodes, not only their paths).
- A test VM of mine still held the SSH port: the next one could not bind
  it, and I tested the old image for a while. A port a VM forwards is
  checked free first, or the VM stopped by its pid.

- On an ext2 system disk (agent1's tools/ext2-disk.py) links, modes and
  names that differ in case work for make and git; git refused every
  repository ("dubious ownership"): ext2's files are uid 1000's (Cesare's
  choice, so that a card opened on Linux is its first user's), MyNOS's one
  user is uid 0 (mynos-goer, his to decide). mynox-etc's /etc/gitconfig
  trusts every repository meanwhile.
- poweroff, timed from the keys typed to QEMU's end: 1.1 s.

**Lesson.** The first program built inside is the system's test of its
own ABI: tcc's hello ran because MyNOS's programs are ordinary static
ELF, and the C library is libmynos then musl, in that order, every time.


## 2026-12-25 — Ctrl-Alt-End that did not end the session, now and then (mynos-6rmr)

**Symptom.** Twice in two days, AArch64, QEMU's Pi 3: the graphical session
went on after Ctrl-Alt-End typed from the UART, and the `shutdown` typed after
it went to the session; two checks failed together.

**Diagnosis.** Eight such machines on four processors: one in eight fails, its
screen a session that is well. With the processors free, none.

**Cause.** The key is a sequence, ESC `[1;7F`, a byte at a time through an
emulated UART. displayd holds a lone ESC for 0.3 s, then it is the key Escape.
On a machine with much else to do the rest came later. ESC sent 0.7 s before
the rest, on purpose, does the same. A real line's bytes are 0.1 ms apart:
displayd is left as it is.

**Fix.** The test types it again while the session lasts, as it did already
for `shutdown`. In 14 loaded machines it was needed twice.

## 2026-12-25 — X11 programs, a MyNOS window each (mynos-1vvg.2)

**Goal.** Phase 1 of `doc/decisions/xserver.md`: GTK's and Qt's programs in
windows of MyNOS's, their menus and dialogs in their places.

**displayd** has six requests more, for every program: `popup`,
`window_frame`, `place` (and the event `moved`), `pointer_image`, `raise`,
`drag`. tests/viewer tries them.

**The server** (`ports/xserver/src`): `windows.c`, X's windows and
displayd's; `wm.c`, the window manager and the clipboard. The decision's page
says how and what was tried; GIMP is painted in.

**Found on the way.** The titles' bold font read by the plain font's table of
characters: "—" was drawn "Ú". The keyboard's layout asked in InitInput was too
late: the server had made its first keyboard, and keeps that one's map.

## 2026-12-25 — `ssh -X`, and a program killed by seteuid (mynos-1vvg.3, mynos-seas)

**Goal.** Phase 2 of `doc/decisions/xserver.md`: a far machine's X programs in
MyNOS's windows, through nettools' ssh.

**Symptom.** The channel opened, and xterm said "Can't open display". The X
server answered nothing.

**Wrong turns.** That its input was closed at its start (it is not); that its
cookie file was removed too early (true, X reads it again for each program,
but not this). Its exit status said it: signal 34.

**Cause.** X.Org's server calls `seteuid` round its reading of the cookies. In
a program with threads musl makes every thread do it, by signal 34, which
nobody takes on MyNOS: the program ends.

**Cure.** `setuid`, `setgroups` and their kind in libmynos's `linux.c`: user 0,
the one there is, or EINVAL. tests/posix has it, with a second thread alive.

**Lesson.** A child's exit status first: two guesses cost more than asking it.

## 2026-12-25 — MyNOS's windows on a Linux desktop (mynos-1vvg.9)

**Goal.** `ssh -X mynos files` from Linux. The design is in
`doc/decisions/xserver.md`, The bridge. What went wrong on the way:

- **Each session took a new display number.** The thread that accepts was to be
  woken by a connection closed at once; MyNOS's `accept` passes over who has
  gone already (Linux's gives it). Kept open until the thread has ended.
- **White windows after a resize**, for 2 s: raw pixels through a bytecode
  cipher. Fills and bitmaps, and the old picture kept meanwhile.
- **Another layout not seen.** A client that uses XKEYBOARD (here for a held
  key's repeats) is told of layouts by its events, never by MappingNotify.
- **ssh did not end after the last window.** The bridge had the session's
  console, which ends with the shell: its next line of log waited for ever.
  Its console is sshd's now.

**Lesson.** What outlives a session must take nothing of it, its console first.

## 2026-12-25 — The bridge's clipboard, sound, accents, speed (mynos-1vvg.10)

**Goal.** What `ssh -X` to MyNOS still lacked. The design is in
`doc/decisions/xserver.md`, "The rest of it". What went wrong:

- **Patches of one window's colours in another**, with two programs drawing at
  once (in the published 1.16 too): all windows used one X graphics context, its
  colour set by one request and used by the next, each window put by a thread of
  its own. Now one step under a lock. The tests had one program at a time.
- **The last chunk of a sound lost:** counted as sent when taken from the queue,
  not when written, so "drain" could go before it.
- **A tone cut when `play` ended:** a stream is its program's; soundd's tones are
  nobody's.
- **The first paste of a session empty**, once, in the package's install test:
  the session before had just ended, its display's number was free, its bridge
  still there under the same name, and refused (1.16's windows too). A name for
  each session now. Found because the test runs sessions one after the other.
- **60 ms missing from PulseAudio's tone** were PulseAudio's: its own `pacat`
  loses the same. PipeWire plays all of it.

**Lesson.** Two of whatever is shared, at once, belong in the first test.

## 2026-12-25 — /proc, and the arguments the kernel did not keep (mynos-7wqy.9)

**Goal.** `ps`, `top`, `pidof` and `start-stop-daemon` in MyNOX: BusyBox's
read `/proc`, which MyNOS did not have. The design is in
`doc/decisions/proc.md`.

**What was found on the way.**

- **The arguments were nowhere.** The kernel keeps a process's name (15
  characters, from its first arguments), not the arguments. `pidof
  pidof.tests` needs the script's name, which is the second argument. Two
  ways were weighed: a copy kept by the kernel, or each program telling
  procfs at its start. Cesare chose the kernel's copy: it is made where the
  arguments already are, and it stays right after a fork. Measured: 300
  fork-and-execs, 1.92–2.01 s against 2.07–2.18 s before, so within the
  noise; 3 kB for 119 processes.
- **init was `ocamlrun`.** The boot module is ocamlrun, which loads
  init.byte itself, so the kernel names pid 1 after it. `pidof init` and
  BusyBox's tests read `/proc/1/comm`. init now names its main thread
  `init`, which is what ps and top show anyway.
- **`env -i` crashed every program it ran.** musl's `clearenv` sets
  `environ` to NULL, and libmynos's execve read `environ[i]` to pass on
  the sockets. This was older than /proc: next asked whether
  `/proc/self/exe` survives `env -i`, and the check found it.
- **procfs's first copy stayed in the build.** The x86-64 build copies
  into its tree only the files git knows. A new folder not yet `git add`ed
  stayed the copy made by hand, so the kernel's arguments came back as the
  name alone. They looked like a kernel bug for a while.

- **The copy out could read freed memory** (next's review, before any
  round). The first version checked the caller's buffer and then copied
  the arguments into it directly. If the buffer's page had to come from
  the pager, the copy waited, and meanwhile the process could end or
  exec, which freed its arguments. A read-only buffer would also have
  ended the caller. Now the copy goes in pieces through the kernel's
  stack, and the process is looked up again for each piece. The copy
  being made at spawn belongs to the caller until it is done. lane a
  checks the read-only buffer.

**Lesson.** A new file of a build is not part of it until git knows it.
Check that the program that ran is the one just written before blaming
the code under it.

## 2026-12-25 — git clone over https and ssh in MyNOX (mynos-7wqy.17)

**Goal.** `git clone`, fetch and push over https, with the server's
certificate checked, and over ssh with MyNOS's own client. The choices
are in `doc/decisions/mynox-toolchain.md`, item 7.

**What was found.**

- **libtool drops `-static`.** curl's own link gave a dynamic program.
  Against musl's libc.so, libmynos's `malloc` (safe_alloc.c, which calls
  `__libc_malloc`) did not link: that symbol is not exported by the
  shared library. libtool's flag for a static program is `-all-static`.
- **mbedTLS as it is.** Its default configuration builds for MyNOS
  unchanged: files and sockets through libmynos, entropy through
  getrandom, which the kernel serves. curl checks the name and the chain:
  `wrong.host`, `self-signed` and `expired.badssl.com` are refused, and
  so are the suite's two wrong certificates.
- **ssh under git.** git runs `ssh -o SendEnv=GIT_PROTOCOL host
  git-upload-pack 'path'`. Our ssh refused `-o`, and asked "Trust it
  (yes/no)?" on standard output, which under git is the protocol's
  stream. Now it takes OpenSSH's `-o` and asks only on a terminal; with
  no terminal, a new key is refused with a message saying what to do.
- **The test's server, without git or openssl in the test container.**
  tests/mynox/gitserve.py writes the repository's three objects itself
  and serves git's dumb HTTP protocol (plain files) with Python's ssl.
  The certificates are made once, valid for a hundred years, and kept in
  tests/mynox.
- **wget https** (mynos-7wqy.14) is not fixed. Every part of what its
  child process does works on its own in MyNOX, and its `ssl_client`
  works when exec'd. The bead has the details. BusyBox's TLS does not
  check certificates anyway.

**Size.** MyNOX's RAM disk goes from 21.6 to 28.2 MB: git's https
helper (one file under four hard links) and curl.

**Lesson.** The test server can be built to fit the container: git's
oldest protocol needs only files and a hash.

## 2026-12-25 — Five FAILs of the first round, and a tool linked with an old library

**Symptom.** The round of 171b7358 on super6k had five FAILs:
- htop's tree ("`- ") on x86-64 and AArch64;
- three of MyNOX's new lines: `/proc`, `git clone https` (status 139), and
  the clone and push over ssh.

**Causes.**
- **htop.** procfs is one more child of init. On the 64-bit machines
  init's children no longer fit on the screen, so its last child, which
  carries the "`- ", was below it. The test now presses End.
- **MyNOX's `/proc` line.** It was written while the next command's echo
  was already on its line. The test now waits for it.
- **https.** git-remote-https crashed in musl's `__secs_to_zone` at a
  page's edge. curl and git had been built on super6k before the round
  rebuilt the tree, so they were linked with the previous round's
  libmynos. Rebuilt against the tree's own, lane c passes: clone over
  https, both refusals, clone and push over ssh. The ssh line had failed
  only because the https clone it starts from was not there.

**Fix.** `tools/build-mynox.sh` builds a port again (tcc, make, curl,
git) when the tree's libmynos is newer than it. That covers all of MyNOX's
static tools. BusyBox was never stale: build-mynox.sh runs its recipe every
time, and the recipe relinks it with the tree's libmynos. ports/mynox-x
(X's programs) is not covered yet: it is built by hand.

**Lesson.** A static program carries the library it was linked with.
Build the tools after the library, not before.

## 2026-12-25 — X in MyNOX: startx, twm, xterm (mynos-7wqy.5)

**Goal.** One command at MyNOX's console gives an X session, on
Alessandro's server (ports/xserver, unchanged). The design is in
`doc/decisions/mynox-x.md`.

**What was found.**

- **MyNOX had no screen server.** Xmynos is displayd's client. MyNOX now
  starts displayd as MyNOS does: it stays in text mode until `displayctl
  start`, a small C program that sends display/1's request 7, as `gui`
  does.
- **xterm's configure links X without pkg-config.** The static libX11
  then wants libxcb and libXau, which xterm did not name. Its LIBS now
  take pkg-config's static list. ncurses 6.6 installs only its wide
  libraries (libtinfow, include/ncursesw).
- **libXpm's demo needs gettext**, which the dosbox image lacks. The
  recipe installs it with apt, with the other packages it lists for the
  image's next build (mynos-xfme).
- **The pointer did not move from QEMU's monitor.** vmmouse is the active
  mouse there, and `mouse_move` did nothing. twm gives the keys to the
  window under the pointer, so nothing typed arrived. The first xterm now
  covers the pointer's first place, and the suite types into it.
- **The heavy part ran on super6k:** the image copied there
  (`podman save | load`, into the working folder's store), the builds and
  the tries in containers, screenshots from a second monitor.

**Size.** MyNOX's RAM disk goes from 28.2 to 42.7 MB.

**Later the same day:** with vmmouse off (`-machine vmport=off`) the
monitor's `mouse_move` drives the PS/2 mouse, and the pointer moves. Lane
c now moves it off the xterm, checks that what it types there is lost,
moves it back, and types the command.

**Lesson.** A test harness's way in (here, the pointer) can differ from a
person's. Find out which input really arrives before blaming the program.

## 2026-12-25 — mediad's sound on another machine (mynos-b4mg)

What was built, and why: `doc/decisions/media.md`, choice 15.

- **Half a second of sound, then silence,** only through ipcd; soundd with a
  pass was right, and so was PipeWire over `ssh -X`. A call took 300 to 600 ms
  there (a write of 9 KB, 2 ms): Nagle's algorithm holding each small packet
  until the last was acknowledged, lwIP's acknowledgement put off 250 ms. The
  clock asked its position and got it after the half second sent ahead had
  played. net/1's `nodelay`, for nettools' connections; and the sender now
  writes all there is room for, not 50 ms a call. Every call of ipcd's was
  that slow since it exists. (`socket.c` takes TCP_NODELAY and does nothing:
  mynos-0gia.)
- **170 ms missing at the start on PulseAudio,** always the same: not how the
  first bytes were sent, as I thought first, but `play`'s trial stream, opened
  and closed just before to see whether the server was there. Asking for the
  pass checks that now.
- **Lost ends that were not:** three times a recording of mine was too short
  for the program's start plus the sound. Measure with room, then judge.

**Lesson.** A protocol made for the same machine shows its cost only when an
answer takes time: try each new one through ipcd, too.

## 2026-12-25 — The viewer's check of a title bar failed: a letter on its pixel (mynos-uqow)

**Symptom.** After a23b912f (antialiased titles) lane c failed on the three
architectures: `viewer: FAIL frame: a title bar`. Seen in mynox's round, with
next merged in it, by agent2's session.

**Cause.** The check read one pixel, (310, 190), and wanted the bar's blue
exactly. The window's title begins two pixels before: Terminus's "O" of
"Owner" left that pixel empty, Liberation Mono's covers it. The display was
right.

**Fix.** The pixel is now (400, 190), between the title and the zoom's button.

**Lesson.** A colour checked at a point is checked where nothing is written.
A change to how all text looks touches every lane that reads the screen, c
too.

## 2026-12-25 — Two machines' agents: two failures, two defects of the test (mynos-b4mg's speed)

**Symptom.** Lane h, once each, in whole rounds: on AArch64 (next, 3d3dd68f)
"trace measure, the tasks on both machines ..."; on i386 (mynox with next
merged) "delegation gives a fallen machine's parts to another". Alone, lane h
passed three times on i386.

**Causes.**
- **AArch64:** `trace: No space left on device`, then "a recording cut short".
  B's disk is 16 MB, and the test left on it seven recordings, up to 34000
  events each.
- **i386:** A's agent has to be killed while it works. The test typed the
  command, then counted the tasks A had begun, then waited for one more. Since
  net/1's `nodelay` a call to the other machine takes 2 ms, not 300 to 600: a
  task may have begun before the count, which then waits for one more that
  never comes. The parts all ended (4 done in 4.35 s, two on each machine)
  before A's agent was killed. This one is read from the log and the script;
  not reproduced on purpose.

**Fix.** A recording is removed once measured (KEEP=1 keeps them all); the
tasks are counted before the command is typed.

**Lesson.** "One more than now" is counted before the cause, never after. A
faster system finds the tests that leaned on its slowness.

## 2026-12-25 — Pictures and their sound over ssh -X (mynos-tuot)

What was built, and why: `doc/decisions/media.md`, choice 15.

- **"A steady 90 ms late" was the test clip's figure.** It stood still between
  its flashes. With a clip that moves everywhere the picture fell behind the
  sound by 30 ms more each second: 1 MB a picture, written into ssh faster than
  the X server had it, and nothing said so. Now about 45 ms, where a local
  ffplay is 15 by the same measure, and it stays there.
- **A flat picture cost more than a busy one:** the bridge looks for blocks of
  one or two colours pixel by pixel, and stops at the third. 17 ms for a white
  640x360; whole rows are compared first now.

**Lesson.** Test a video with a picture that moves.

## 2026-12-25 — wget https: a vfork that is a fork (mynos-7wqy.14)

**Symptom.** In MyNOX, `wget https://...` ended with "Broken pipe" (or
"Invalid argument"). A child process exited 1 without a word.

**Diagnosis.** At first it looked like BusyBox's TLS failing in a forked
child. Every piece of that worked alone: socketpair, fork, dup2, a socket
shared after fork, poll, even the child using the socket while the parent
closed its copy. The clue was a line that never came: "note: TLS
certificate validation not implemented", which wget prints before its
own TLS starts. wget was not using its own TLS at all.

**Cause.** With FEATURE_WGET_OPENSSL on, wget first runs `openssl
s_client` in a vfork'd child. If the exec fails, the child sets a
`volatile int child_failed` and exits. Under a real vfork the parent sees
that variable and falls back to BusyBox's TLS. libmynos's vfork is a fork:
the memory is copied, not lent. So the parent never saw the failure, and
talked to a child that had already gone.

**Fix.** FEATURE_WGET_OPENSSL off in ports/busybox/config: wget uses
BusyBox's TLS directly, and https works. Lane c fetches from its own
server. That TLS checks no certificate (it prints so); curl does.

**Lesson.** A message that should have come and did not tells which path
really ran. And a program that relies on vfork sharing memory breaks on
MyNOS: grep a port for `vfork` and a variable set in the child.

## 2026-12-25 — "In step, 100 ms ahead" failed at 61 ms: the check's own wait (mynos-tuot)

**Symptom.** `vtest: in step, 100 ms ahead` failed on the i386 in two whole
rounds of mynox out of two, never on next, never in lane e alone: it looked
like mynox's.

**Cause.** vtest wanted each picture noticed within 60 ms of its showing. At
play its first look at the ring comes 60 ms later or so when the whole suite
runs (`play` itself answers in 2 or 3 ms): what was measured was the check's
own wait, not the picture's lateness. Two whole i386 suites of next and two of
mynox at the same time, the times printed: next 62 and 60 ms, mynox 5 and 62.
The same on both; next had been on the other side of the limit by a
millisecond or two. Why that first look waits 60 ms was not looked for.

**Fix.** A picture's age is compared with the time since vtest's last look (20
ms more allowed), and the times are printed in the suite's log also when the
check passes.

**Lesson.** A check that fails on one branch only may still be a limit next to
the usual value: print the value on both before looking for what the branch
changed.

## 2026-12-25 — A ghost missing from one picture in a whole suite (mynos-uru0)

**Symptom.** In the whole suite of d27c0efb, on the i386 only, "gui: a session,
windows of programs" failed: "another boot's service, a ghost". The System
window, given a recording of another boot, did not show the box of a server
that is no longer there. The lane alone, four times at once: clean.

**Diagnosis.** Not finished: the picture was taken 5 fixed seconds after the
click, and was not kept. The machine was hardly loaded, so "it was slow" is a
guess, as is a key lost while the path was typed.

**Change (not a fix of a known cause).** The test waits for the ghost, up to 30
s, and says so in the log if it never comes; a failed gui check leaves its
screens in `tmp/screens-gui.tgz`, which `remote-round.sh` brings back with the
logs.

**Lesson.** A check that looks at pictures keeps them when it fails: without
them a failure seen once cannot be explained.

## 2026-12-25 — A message received before it was sent: a recording's clock off by 20% (mynos-odrx)

**Symptom.** `ipctrace: every message received after it was sent: 2 before`, on
the i386, twice in some twenty runs of lane h, since net/1's `nodelay` made a
call between two machines take 2 ms instead of 300 to 600.

**Diagnosis.** The first guess was two machines' clocks a little apart, over
seconds. The test made to print each recording's clock rate showed something
else: two QEMU machines on one processor, one clock, and 4550 MHz on one, 3545
on the other, over 60 ms (four runs: from 3.5 to 4.5 GHz).

**Cause.** The recorder said it did not know the cycle counter's rate, and the
reader computed it from the timer's ticks at the recording's start and end, in
units of 10 ms: one more or less is 20% of 50 ms. Every time in a short
recording was wrong by as much, on one machine too (`trace`, the Recordings
window); joining two only made it visible. And the kernel did know the rate:
since mynos-rver it measures it at boot (AArch64's processor says it).

**Fix.** The recorder's `INFO` gives the rate in kHz, a tenth word for who asks
for ten (programs of before still get nine); `Tracer.info` uses it, and the
ticks only where the rate is not known. Checks: the two machines' rates agree
within 0.2% (it failed four times out of four before), the tenth word in
tests/abi.

**Lesson.** When a check says how many are wrong, make it say by how much,
and print what it computes from. And a comment that says "not known" may have
been true only when it was written.

## 2026-12-25 — X as the only view in MyNOX: Xmynos -fullscreen (mynos-7wqy.5)

**Symptom.** Cesare, trying `startx`: the mouse works, but X is a window
with MyNOS's top bar over it, and its menu opens nothing (MyNOX has none
of MyNOS's programs). He expected X as the only view.

**Fix.** displayd already gives a window the whole screen, with no top
bar and no desktop (display/1's request 23). Only the window's owner may
ask for it, and displayd then resizes the window, which `-rooted` cannot
follow. So Xmynos got an option of its own, `-fullscreen`: with
`-rooted`, X's screen takes displayd's size (D_INFO) and asks for the
whole screen; if refused, it says so and stays a window. It is off by
default, in a commit of its own, for Alessandro to find. startx uses it.
The session now ends with twm's Exit too, not only with the first xterm.
Lane c checks that the screen's top rows are X's.

**Then the pointer was gone** (Cesare, the same evening). displayd draws
no pointer over a window that has the whole screen unless the window gives
one, as games do; Xmynos -rooted gave none, relying on displayd's arrow.
With -fullscreen it now sends X's current cursor as the window's pointer
picture (the code it already had for its windows one by one), so the
pointer shows, and as X's shapes: a cross on the background, an I-beam in
xterm.

**Lesson.** "In one window" and "the only view" read alike in a note.
Ask which one when the screen is the point.

## 2026-12-25 — ifconfig and route in MyNOX: netd's interfaces (mynos-7wqy.16)

**Symptom.** Cesare, in MyNOX: `ifconfig` said "/proc/net/dev: No such
file or directory", then "SIOCGIFCONF: Not a tty". The issue's text said
ifconfig worked; it never had.

**Cause.** BusyBox's ifconfig lists the interfaces from /proc/net/dev,
which procfs did not have, and falls back to the SIOCGIFCONF ioctl. Our
sockets answered ENOTTY to every interface ioctl, hence "Not a tty".
netd knew the card and wg0, but told nobody in one place, and counted no
traffic: lwIP's statistics are off.

**Fix** (the design Cesare agreed to):
- netd answers a new net/1 request, `interfaces` (26): lo, the card as
  eth0, and wg0 when up, each with its card, link, MAC, address, netmask,
  gateway, MTU and traffic. netd now counts bytes and packets per
  interface: two additions per frame, in and out.
- procfs makes /proc/net/dev and /proc/net/route of it, in Linux's
  formats.
- libmynos answers the SIOCGIF* ioctls (CONF, FLAGS, ADDR, NETMASK,
  BRDADDR, HWADDR, MTU, METRIC, INDEX, TXQLEN, MAP) on any socket, through
  the socket operations table. fileio.c does not pull socket.c into every
  program.
- Setting an address, a route or a flag gives EPERM: the configuration is
  netd's.
- `ip` speaks netlink, which MyNOS has not, so it is out of MyNOX's BusyBox
  rather than a command that always fails.
- Lane c checks ifconfig's address, the default route, eth0 in
  /proc/net/dev, and the refusal.

**Lesson.** Look at what the command reads before believing an issue that
says it works.

## 2026-12-25 — Linux's small calls musl made to the kernel (mynos-7wqy.8)

**Symptom.** In MyNOX the console showed "Linux syscall N not
implemented":
- 40 (sendfile) from `cat`;
- 115 (getgroups) from `id`, which then failed;
- 72 (fcntl) from curl and git;
- 302 (prlimit64) from `ulimit -n`, which then killed the shell with signal
  34.

`time` printed hundreds of thousands of hours.

**Causes.**
- musl makes these calls to the kernel itself, in functions libmynos had
  not replaced: sendfile, getgroups, setrlimit (whose signal 34 reaches
  every thread), and fdopen's "e" and "a" (fcntl).
- libmynos's own fopen ended in musl's fdopen.
- wait4's rusage was never written by the kernel, so the stack's bytes
  came back.

**Fix.**
- libmynos answers each in the program: sendfile reads and writes;
  getgroups gives group 0; getrusage gives the process's own ticks.
- wait4 gives a zeroed rusage.
- setrlimit and prlimit keep the limits, getrlimit gives them back, and
  nothing enforces them (posix.md, README). A hard limit above MyNOS's is
  refused.
- fopen sets close-on-exec and append itself and gives musl's fdopen the
  mode without them. Replacing fdopen instead broke the shared libc
  (libc.mynos.2.so), where musl's `__fdopen` is hidden.
- tests/posix checks each one.

**Lesson.** A kernel line that says "not implemented" names a function
libmynos has not replaced yet: find which of musl's makes the call.

## 2026-12-25 — MyNOX on an ext2 disk, and a real configure script

**Goal.** MyNOX on an ext2 system disk, by choice, tried as a person would,
on fresh images on super6k. A check goes into the suite.

**What works as it is.** fstab's `disk` finds the ext2 volume, and fatfs
hands it to ext2fs. On it: symbolic and hard links, modes, names that
differ only in case, git, make. After a stop with no warning (QEMU's quit)
e2fsck found the volume consistent, and both files were there, the one
synced and the one not.

**What did not, until fixed.** GNU hello 2.12.1's `./configure && make`:
- **"cannot guess build type".** config.guess knows no system called
  MyNOS, which is what `uname -s` says. MyNOX now has
  /usr/share/config.site (CONFIG_SITE, from init.rc), which sets the build
  to `uname -m`-pc-linux-musl. The kernel's uname is left as it is.
- **"no acceptable ld found", then `ar: not found`.** TinyCC links and
  archives itself. MyNOX now has `ld` (tcc), `ar` (tcc -ar) and `ranlib`
  as scripts.
- **The link then found no symbols in the archive.** ranlib as
  `tcc -ar s ARCHIVE` made the archive anew, and empty. Now ar always
  writes the index, and ranlib does nothing.

configure then takes about a minute and a half, and hello says
"Hello, world!".

**mynos-goer, written down, not decided.** The files ext2fs makes belong
to uid 1000, while `id -u` is 0; git needs `safe.directory = *`, which
`/etc/gitconfig` gives. Lane c prints the pair.

**Lesson.** A configure script asks for the whole classic toolchain by
name: ld, ar, ranlib, a known `uname`. A compiler that does it all must
answer to each name.

## 2026-12-25 — An ext2 disk not clean after a power-off, again: logd's last lines (mynos-8byl.4)

**Symptom.** In the whole suite of 7ece8d30, on the i386: "turned off just after
a file was written: there, and the disk clean" failed; the file was there, the
disk was not clean.

**Diagnosis.** 72 machines started and turned off at once were all clean: the
moment was the same in each. With the power-off at a random moment in the first
seconds, 44 of 200 were not, and debugfs said who wrote last: `netd.log` and
`httpd.log`, in the second of the superblock's last write.

**Cause.** init's last look makes ext2fs write what waits and say that the disk is
clean, but the services go on until the power goes, some tenths of a second
later. logd writes their lines once a second; a write says "in use" again, and
nothing says "clean" after it.

**Fix.** init says it is the end with a request of its own, fs/1's `finish` (25):
the service writes everything, and ext2fs refuses changes from there, as Linux
does (the disk read only before the power goes); for 30 s at most, so that a
machine that did not turn off goes on. A first try kept the old sign, process 1
listing the disk's root: the tests' machines have the test itself as process 1,
which lists the root and goes on writing, and three checks failed. `tests/ext2/system.py` turns the machine off with a program that
writes without a pause: six of six were not clean before.

**Lesson.** A check that passes many times at the same moment has been tried once:
move the moment.

## 2026-12-25 — next's whole suite did not check MyNOX

**Symptom.** x86-64 had 581 checks before MyNOX came into next and 581 after.
`sec_mynox` took 0 s.

**Cause.** The section runs where MyNOX's image is, and the image is made where
BusyBox is built (`ports/busybox/build.sh`, sources fetched). next's tree on
super6k had none of MyNOX's programs: the section ended at once and said
nothing. agent2's rounds in the mynox tree did check it.

**Fix.** The programs built in next's tree there; `remote-round.sh` writes "MyNOX
NOT BUILT here, not checked" in the round's summary where they are not.

**Lesson.** A section that skips itself must say so where the result is read. And
new checks should make the count grow: look at it.

## 2026-12-26 — pkgsrc for MyNOX: the trial, and a tool built as MyNOS's (mynos-7wqy.7)

**What.** pkgsrc 2026Q3 cross-building for MyNOX x86-64 on super6k: zlib,
Lua, less and git (with OpenSSL, curl, ncurses...), 15 packages of MyNOS's in
27 minutes from scratch; in MyNOX, Lua, less, git's commits and `git
ls-remote https://...` work. MyNOS's files: `ports/pkgsrc`; the results and
the choice: `doc/decisions/pkgsrc.md`.

**Symptom.** gettext-tools, a tool for the build machine that git needs, was
packaged without its shared libraries and refused (files in the PLIST not
installed). Built by hand from its folder it passed; as git's dependency it
failed, in parallel or not.

**Diagnosis.** Its PLIST had "No shared objects" comments: MyNOS's
`SHLIB_TYPE=none`, in a build for Linux. `bmake show-var VARNAME=MAKEFLAGS` in
git's folder: `OPSYS=MyNOS`.

**Cause.** pkgsrc's `bsd.prefs.mk` hands OPSYS, OS_VERSION and OPSYS_VERSION
to every make it starts, on the command line; there they win over its own
assignment (`OPSYS` is the target's or the build machine's as the build is).
From NetBSD to NetBSD both are the same, and nobody saw it. A first fix, the
native names given to tool builds in `depends.mk`, broke the cross libtool,
which is built as a tool but for the target.

**Fix.** Those three are not handed down any more: each make computes them.
(ports/pkgsrc/pkgsrc.patch, the first of its five changes.)

**Also.** A configure test linking with `-lc` put musl before libmynos, and
every link test failed on twice-defined `readlink`, `_Exit`, stdio: the
compiler's wrapper drops `-lc` (the compiler adds the C library last anyway).

**Lesson.** When a package passes alone and fails as a dependency, compare
what the two makes are given, not only what they do.

## 2026-12-26 — Half the fonts refused on the i386 (mynos-8na3)

**Symptom.** On the i386, `uifont: LiberationMono-Regular.ttf: "font: int out of
range"`: the windows' text in the bitmap font, and a page's fonts replaced by others.
Found by agent1 on the branch `users`, where the message broke a test by chance.

**Cause.** fontd numbers a font by a hash of 31 bits. An OCaml int on the i386 has 31
bits, sign included: a hash above 2^30 does not fit, and `Wire` refuses the reply. Seven
of the system's thirteen fonts, always the same ones, all four Liberation Mono. The
check of fontd loaded Liberation Sans Regular only, which is one of the other six.

**Fix.** 30 bits. The check loads every font of `/share/fonts`.

**Lesson.** A C service's numbers for OCaml stay below 2^30, as the kernel's ports do.
Where the data decide, a check with one sample says little: all of them, when they are few.

## 2026-12-26 — A shared stream refused hung its program and soundd's thread (mynos-45en)

**Symptom.** Found by agent1 on `users`: a program refused the duplex stream waited for
ever.

**Cause.** open_shared, duplex, source and sink are two messages on one connection: the
request, then the ring, shared. soundd refused a bad request at once, without taking the
ring: the program waited for it to be taken, soundd for its answer to be.

**Fix.** `refuse_ring`: the ring taken, then the answer. ringtest asks for two rings that
soundd refuses before its own.

**Lesson.** On a connection without a buffer, who refuses the first of two messages takes
the second all the same.

## 2026-12-26 — "memory comes back" failed on a busy machine (mynos-jkgy)

**Symptom.** The stress test, once in a whole suite: free pages 6022 before, 6016 after,
and 4 are allowed. Alone, 48 times out of 48, at most one page of difference.

**Diagnosis.** After is 6016 always; it is *before* that was not the usual 6017. On an
emulated machine with too few processors: from 6016 to 6047 before, 6016 after, and the
check fails 18 times in 31.

**Cause.** Before the first measure the test does everything once, so that the kernel's
heap has its working size. How large that is depends on how many clients of a batch are
there together, and on a slow machine they came one after the other: the heap grew later,
in the part measured.

**Fix.** The first rounds go on until the measure stays the same for three, 20 at most:
0 failures in 23 there. A copy of the test that loses 5 KB a round still fails (100 pages).

**Lesson.** Of two measures compared, look at which one is unusual before looking for a
leak.

## 2026-12-26 — The System window: another recording's ghost out of sight (mynos-uru0)

**Symptom.** "another boot's service, a ghost" failed in a whole suite now and then, on
the i386, 30 seconds waited or not. The second time the screens were kept.

**Diagnosis.** In the screen the recording is open, with three ghosts among the programs.
The one looked for, a service of pid 14, is not there: the row of the services begins at
pid 17, scrolled.

**Cause.** A step of a recording scrolls the rows to show its processes. The test had
stopped the recording before at its third step, a call that changes from run to run: when
it was to fontd, at the row's end, the row stayed there for the next recording too.

**Fix.** A recording opened starts with the rows at their start. The test scrolls the
services on purpose before it opens the recording, so that it tries this every time.

**Lesson.** A longer wait hid nothing here, and the screens of the failure said it at once:
a check that fails now and then keeps what it saw.

## 2026-12-26 — "A call selected in the list": 599 pixels of 600 (found on users)

**Symptom.** The gui check failed once in five whole suites, on x86-64 with an ext2 disk.

## 2026-12-26 — Several users: what the namespace did not protect (mynos-t6ra.1, branch users)

**Finding.** A home of one's own by a bind in the session's namespace is not
enough: a service that opens a file by name for a caller opens it in its own
namespace and with its own rights. pagerd did, for a file mapped by its path
(`Pager.Map`): user ale's `/home/user/x` was the first user's. sshd's sftp read
the disk as sshd.

**Fix.** pagerd takes from a user's program only a file lent (as libmynos does
since the fences); sftp is a program of the user who logged in. The checks are in
the service that has the file.

**Finding.** The registry's names of the system's namespace are seen by all. A
user's program could register "approvals" while approvalsd was starting again,
and answer yes to secretsd. A name is now of its owner's user: the system's
programs do not find a user's.

**Lesson.** For each service: with whose rights does it act, and in whose
namespace does it look the name up?

## 2026-12-26 — "One that became llmd" (mynos-t6ra.2, branch users)

**Symptom.** The whole suite after step 1: "posix: secrets: init's llmd 7, one that
became llmd 7: FAIL". A program of init's that called execve as `llmd` read the
model's key.

**Cause.** The users' login is a program of init's that becomes a shell, so the rule
"who became another program has no parent here" got an exception: once, started by
a program of the system. That is also what the thief of the test does.

**Fix.** Only where the process is a user's by then (userd made it so), and such a
one is never a service of init's, whatever its name.

**Lesson.** An exception is written for what tells its case apart (here the user),
not for what the case looks like (one execve). A test of 2026-12 caught it.

## 2026-12-26 — A shell without end on a machine without a disk (mynos-t6ra.2, branch users)

**Symptom.** The whole suite did not end: in the section of the restarts the
console's shell ended at once with "console_mode: broken", and init started it
again, 84 times and more. The tests of the users all passed.

**Cause.** consoled refuses its console to another user's program, and asked userd
who the first user is. userd's list says also who has a password, from
/etc/secrets: secretsd waits for the disk, which was not there. After five seconds
without an answer consoled refused, as it should when it does not know.

**Fix.** A request of its own, `first`, from the list alone. And consoled looks
first at what it can see by itself: what descends from the shell that init's login
became has the console, whatever userd says.

**Lesson.** A check on the way to the console must not wait for the disk. And the
new tests all had a disk: the suite's old sections, without one, found it.

## 2026-12-26 — Another user's ssh -L reached the screen (mynos-t6ra.3, branch users)

**Finding.** Read, not seen: no test had tried it. httpd's page `/screen` is for
"nettools, started by a person", which is what sshd is when it forwards a port. With
several users the person is any of them: ale, by `ssh -L 8080:127.0.0.1:80`, would
have had the first user's screen, keyboard included, while a vncd ran.

**Fix.** Another user's forwarded connection is made by a process of that user, so
that every server that looks at who connects sees who it is; httpd looks at the
user too. doors.py asks for the page as both.

**Lesson.** A check on the program (which one, started by whom) said "a person" when
there was one person. Each such check is to be read again: which person?

## 2026-12-26 — The gate's password read by another program (mynos-t6ra.4, branch users)

**Symptom.** None: the session next found it by reading. A test written for it, on
37c6b5f4: a program of the first user's, started by ssh, printed
`keys: "\027[Balepass1\r"` while ale typed her password at the gate, and then all
that she typed at her desktop.

**Cause.** displayd has the keys from consoled, in raw mode, as any program may.
consoled gave the raw mode to whoever asked last, and the keys to who has it. The
first user's programs may ask: the console is that user's. When the keys were all one
person's that was no leak. Two more ways in the same place: displayd's children
(every window's program) could take the mode back to lines by a read, and a program
could put its own group in front, which holds the others' reads.

**Fix.** A raw mode held by a program of the system is its own until it gives it back
or ends. A mode asked meanwhile is given then: the shell asks for its own as the
session ends, in the same moment, and refused it would end. switch.py tries the
three ways, at the gate and at her desktop, and that the shell has its keys after.

The microphone and the camera were the first user's while ale sat there. They are now
for who is at the screen (displayd's `sitter`); what was running stops, or in a call
is silent and dark until that user is back.

**Lesson.** The gate was safe where I looked, in displayd. A secret typed passes
through every program between the key and the check: follow it from the key.

## 2026-12-26 — A call went on with another user at the screen (mynos-t6ra.4, branch users)

**Symptom.** The first run of calls.py, a page's call with ale at the screen: the
tone still heard (0.173), 78 pictures sent in six seconds. The code that should have
stopped them was there, written the night before and marked "no test runs it".

**Cause.** rtcd asked whether its caller was at the screen. A page's caller is jsd,
which runs the scripts of every user and is the system's: always allowed. So the
refusal at the start did nothing for pages either. mediad's microphone nodes had no
check at all.

**Fix.** jsd says for which browser it calls (`call_for`), believed only from a
program of the system. mediad and rtcd keep each listener's user and look twice a
second who is at the screen: the others' get nothing, and with nobody left the
device is let go. The camera kept one program for all who showed it: the last one
decided for the others; now each its own.

**The same day, the lock.** The key that wakes the screen came as two events, its
scan code and its text: the first opened the gate, the second was typed into the
password, always wrong at the first try. Its check in the test passed at first
because the gate was already there from the failure before: a check of "it appears"
has to see that it was not there.

**And from the whole suite** (x86-64, one run of four): a recording ended so said "no
such recording" to a program that was not waiting in a read just then. soundd keeps
the last one's reason now, and the test tries both moments.

Then, on aarch64, a recording that heard nothing and never ended: the test's
microphone (tonemic) saw itself unwanted, and asked to be told of a change saying it
was still wanted; wanted again in between, there was no change to tell. uaudiod, the
real ones' driver, says what it saw. 200 recordings one right after the other hung
every time before, never after.

**Lesson.** A service that works for others hides them: ask who the work is for, not
who calls. And the untested half was the broken one.

## 2026-12-26 — An event of the recorder carried bytes of another recording (mynos-t6ra.6, branch users)

**Symptom.** None seen: found reading `trace.c`, before letting every user record.

**Cause.** An event has 56 bytes for its data and says how many are its own. The rest
of the slot was not written: it kept what the recording before had there, first bytes
of everybody's messages, or what the kernel had in that memory. `trace` never shows
them; a program that reads the events raw has them. With administrators only it was
nobody's secret.

**Fix.** The rest of the slot is cleared, for every recording. The check records messages
of 56 full bytes, then marks of one byte, and looks at what follows them; it fails on
the kernel of before.

**Lesson.** Who may read a thing decides what is a leak in it: a door opened wider is a
reason to read again everything that goes through it.

## 2026-12-26 — Three more ways to the microphone (mynos-t6ra.6, branch users)

**Symptom.** None reported. Asked to give a permission to use the microphone from
afar, I looked for every way to it, to have the permission in all of them.

**Diagnosis.** soundd looked at who sits at the screen for `record`, not for a `duplex`
stream begun before. mediad gives the microphone to a call through a ring that rtcd
lends it (`rtcring/1`), and rtcd knows whose the call is; but mediad took a ring from
anybody: a user's program that asked was answered "taken" (the test, on the build of
before). rtcd found a connection by two small numbers, whoever asked.

**Fix.** duplex ends as a recording; `rtcring/1` for the system's programs only; a
connection is of the process that made it (calls.py: another user's program that tried
the likely numbers found the call there was; now none). The look at the screen is made by a thread
of soundd's own, without its lock: before, the card's thread asked displayd.

**Then a hang, by the test.** soundd refused a duplex stream before taking the shared
ring that follows the request: the client waited for the ring to be taken, soundd for its
answer to be taken. Every early refusal of a request with a ring did so, for instance
"process N is recording". The ring is taken first now.

**Lesson.** A rule in one door is checked at that door. List the ways in from the thing
that is guarded, not from the requests one remembers.

**Cause.** The screens kept show the row selected. The check counted the selection's blue
along a line that crosses the row's letters, and wanted more than 600 of 900: the first
call was a long one there (ext2fs asking for `usb1`), and its letters left 599.

**Fix.** It looks at the row's upper edge, where there is no text.

## 2026-12-26 — Emacs from pkgsrc, and five defects of libmynos it found (mynos-7wqy.24)

**Symptom.** Emacs 30.2 cross-built by pkgsrc (Cesare: a further test
of the trial, then its graphical version). Its build stopped at once:
`make-docfile`, run by the build, crashed. Then, in MyNOX: the dump's
temacs failed on "Is a directory" (`file-attributes` of site-lisp);
`emacs -nw` drew its screen and ended with code 1 at once; C-x C-c ended
nothing ("C-x C-g is undefined"); in an xterm, Emacs showed nothing and
Ctrl-C did not stop it; and after twm's Exit, the console was full of
another shell's lines, and what was typed seemed lost.

**Diagnosis and causes.** Six, one after another:

1. Emacs's build runs what it builds (make-docfile, then temacs to load
   the Lisp and dump it), and MyNOS's programs do not run on Linux. Not
   a defect: the same Emacs built for the build machine does that part,
   MyNOS's temacs becomes the package's emacs, and the dump is made in
   MyNOX, where temacs runs (`ports/pkgsrc/emacs.sh`, `emacs-dump.sh`).
   The dump read the build tree's Lisp (`PATH_DUMPLOADSEARCH`): set to
   the installed one.
2. `O_PATH`: musl counts it in `O_ACCMODE` (`O_SEARCH` is `O_PATH`), so
   libmynos took `open(dir, O_PATH)` for a write: EISDIR, EROFS on the
   RAM disk. Now opened to read; a link itself (`O_PATH|O_NOFOLLOW`)
   gives EINVAL, on which Emacs and gnulib fall back to fstatat.
3. `FIONREAD` on the console: not answered (ENOTTY from the kernel).
   Emacs asks it before every read of the terminal and takes a failure
   for a terminal gone (`kill-emacs` 1, silently). Now 1 when the
   console says it has input (CONSOLE_READY), 0 otherwise.
4. Emacs moves the interrupt to C-g (`VINTR`), and makes Ctrl-C a key:
   C-x C-c. The console knows only Ctrl-C as the interrupt, and libmynos
   passed only ISIG: Ctrl-C stayed an interrupt (SIGINT, Emacs's quit).
   Now, with an interrupt other than Ctrl-C, the console and the pty are
   told no signals (CONSOLE_NOSIG): Ctrl-C a key, C-g a key Emacs reads
   as its quit.
5. `/dev/tty` is descriptor 0's in libmynos, and Emacs writes its screen
   there. A write to 0 went to the kernel: the text screen. At the text
   console the same screen; under X, behind it: Emacs ran in the xterm,
   unseen. Now 0, as 1 and 2, writes to the terminal (a probe in C,
   step by step, showed reads working and the writes lost).
6. A terminal of its own (MYNOS_CONSOLE: a terminal window, an ssh
   session, an xterm's pty) gone: libmynos fell back to the kernel, the
   system console's keyboard and screen. twm's Exit kills the xterm; the
   shell in it lived on, reading the console beside startx's own. Now
   EOF on read, EIO on write and ioctl, as a hang-up in Unix: it ends.

And xterm sends Alt-x as "ø" (the 8th bit, UTF-8): not Emacs's M-x.
MyNOX's xterm now has `metaSendsEscape` (`ports/mynox-x`), as the
console sends Esc x.

**Checks.** In MyNOX x86-64 under QEMU: Emacs without X and with X
(Athena: its own window, menus, tool bar), from their packages on a new
ext2 disk: batch (`(* 6 7)` 42, start 3 s without KVM); at the console
and in an xterm: typed, evaluated, saved (its `~` copy made), ended with
C-x C-c, the file read back; twm's Exit with Emacs open: a clean
console; Alt-x as Esc x. tests/posix: O_PATH on a folder and a file.

**Lesson.** A big Unix program is a good probe of the POSIX layer: five
defects in an afternoon, none seen by BusyBox's testsuite, all in what
an interactive program does with its terminal (FIONREAD, VINTR,
/dev/tty, the hang-up), which the suite drives little. And a fallback
"to the kernel" in a library is a second, hidden path: here the system
console reached from programs that were not on it.

## 2026-12-26 — A click that did not arrive, on a busy machine

**Symptom.** "Another boot's service, a ghost" failed once more, on x86-64, after
mynos-uru0's fix: the path is typed, and no recording is opened.

**Diagnosis.** The click on Open did not reach the window. I first took it for a pointer
gone elsewhere: the screen has it over the services; but the test had been there itself,
with its next click. Where the click was lost is not known (the emulated mouse of a
machine without time is the likely place: a press and its release 0.12 s apart).

**Fix.** Open is clicked again if nothing comes, three times at most.

**Lesson.** Before explaining where the pointer is, read what the test did last.

## 2026-12-26 — A caller from another MyNOS is somebody here (mynos-t6ra.8)

**Before.** The bridge made every call of another machine's as the system. With two
users on each machine, whoever sat there was here the first user, and the homes of the
others were kept out by a rule in the bridge, their owners' own too.

**Done.** Each program there says whose it is; here a program of the user of that name
makes its calls (`ipcd --as PORT`, started through `login -f`). No service was changed
for it: the kernel says ale, and what holds for ale holds. An administrator may open a
machine, which then does everything, as Cesare asked, for experiments.

**Found by the test of two machines.** The rule that kept the others' homes out was looked
at before it was known whose the call was: ale was refused her own files. The question
"whose" is now the first, once for each connection.

**Lesson.** To give a right to somebody it is simpler to be that somebody for a moment than
to teach every service to ask on whose behalf it is called.

## 2026-12-26 — Another user's video on the display controller's layers (mynos-t6ra.9)

**Before.** A video at the desktop of the user who sat down second was drawn by the
processor, pixel by pixel: that user's displayd composes in memory and has no controller.

**Done.** Who makes the pictures (mediad) already gives them to the main displayd, by a
token. So only the place was missing: a seat's displayd asks the main one for a layer of
its own window there, at the place its program's window has on the screen, and gives the
program that token. The holes are in the seat's picture, which the main displayd already
shows as it is: where a window or a menu of hers covers the video there is no hole, and
the main one need not know it. No picture goes through one more process.

**Tried without a controller.** `/home/user/testlayers`: layers that show nothing, their
holes a colour that a picture of the screen has. tests/users/video.py counts it.

**Limits.** One such video for a desktop, two layers in all. Who looks at that desktop by
VNC meanwhile sees the hole, black. Not yet seen on a Raspberry or a PC's planes.

**Lesson.** Two pieces made for something else, a token and a hole that is a pixel, fitted
across two processes with no copy: look for what the parts already say to each other.

## 2026-12-26 — An administrator could rename /home (mynos-t6ra.5)

**Symptom.** The first run of `two.py` on an ext2 disk with the modes enforced: ale's files
gone, "No such file or directory" for all that came after one of its steps.

**Cause.** The step asks the disk's service, as the first user, to rename `home` to `homes`:
it must be refused, and always had been. The new rule makes an administrator as the owner
of what is the system's, or one person alone would need `sudo` for `/etc`; `/home` and the
root are the system's. So the rename was done.

**Fix.** The rule leaves `/home` out: the names in it change by the system's hand only.

**Lesson.** A rule that gives rights by owner gives them on folders too, and who owns a
folder owns the names in it. The old tests of what is refused, run on the new code
unchanged, found it in minutes.

## 2026-12-26 — A program started by the shell had not its umask (mynos-t6ra.5)

**Symptom.** Users have umask 002 from login; `ls -l` said 644 for what their programs made.

**Cause.** The umask goes to a child in its environment, MYNOS_UMASK. `execve` and
`posix_spawn` put it there; `mynos_spawn`, which MyNOS's own shell uses, did not. `umask 077`
typed in `sh` changed the shell's own redirections only.

**Fix.** `child_env` adds it, as the other two do.

**Lesson.** Three ways to start a program are three places to hand things down.

## 2026-12-26 — A home opened with chmod closed again at the next login (mynos-t6ra.5)

**Symptom.** modes.py, a check added for something else: ale's home, which she had made 711,
was refused to the first user as if it were 700.

**Cause.** userd makes a user's home at each login, if it is not there, and gave it owner
and mode each time, there or not. On FAT, and while the modes stopped nobody, that did nothing.

**Fix.** Owner and mode only to a home just made.

**Lesson.** "Make sure that it is so" at each start undoes what a person changed since.
The check passed until a login came between the `chmod` and the look.

## 2026-12-26 — tmux, and descriptors passed between programs (mynos-7wqy.25, .19)

**Symptom.** tmux 3.6b from pkgsrc built at once, and in MyNOX refused
to start: "open terminal failed: can't use /dev/tty". With that past, it
could not have worked either: its client gives the server its terminal,
standard input and output through the local socket (`SCM_RIGHTS`), which
libmynos did not pass.

**Causes and fixes.**

1. ttyname of the system console, of a Terminal window and of an ssh
   session's said `/dev/tty`, every process's own terminal, which tmux
   refuses as a name. Now `/dev/console`, `/dev/termN`, `/dev/NAME`, and
   `/dev/console` and `/dev/termN` open that console from any process.
2. Descriptors passed (posix.md 9): fs/1's `take` with a negative secret
   offers a descriptor to whoever names the secret; sendmsg writes the
   records in a file beside the socket's pipe, recvmsg takes them with
   their first byte. Terminals go by their console's name, as a pty's
   slave already did (pts.c's sources, now for any console service).
3. A terminal so given was read by a process of another session (tmux's
   server, a daemon): the console and the pty held its reads, as for a
   program behind the one in front. Unix lets it read: not its
   controlling terminal. Now the same.
4. FIONREAD on such a terminal: answered for the console's numbers 0-2
   only (Emacs's fix of the morning); now in the console requests
   themselves, for any terminal's descriptor.

**The check found a race.** tests/posix's new checks (a pipe and a file
to a forked child, their position shared; a pipe over a connection) failed
once in lane a: the child had looked for records before it waited for the
bytes, and the sender wrote both meanwhile. Now recvmsg waits for the
bytes first: their record is there by then, written before them.

**Checks.** tests/posix (lane a, x86-64): all checks on /tmp and on the
disk. In MyNOX, at the console: `tmux new -s prova`, a second window, the
pane split, a command in each; detach, `tmux ls` ("prova: 2 windows"),
attach, the session as it was; its last shell gone, the server ends.

**Left.** The panes' border is a column of `x`: MyNOS's console has no
DEC line-drawing set (ESC ( 0), mynos-7wqy.35.

**Lesson.** posix_spawn's descriptors (a token, a take for a named pid)
were most of SCM_RIGHTS already; what was missing was a take for a pid
nobody knows yet, which a secret gives without changing the wire.

## 2026-12-26 — Three suites in MyNOX: SQLite's Tcl tests, the Open POSIX Test Suite, pjdfstest (mynos-7wqy.26-28)

**What.** Cesare asked for stress tests of the system. SQLite 3.53 and Tcl
8.6 from pkgsrc as packages (Tcl without the modules it bundles: they are
loaded at run time, MyNOS's packages are static), and SQLite's own Tcl
suite: `testfixture` built for MyNOS on pkgsrc's Tcl, `veryquick` run in
MyNOX; LTP's Open POSIX Test Suite and pjdfstest as ports
(`ports/posixtest`, `ports/pjdfstest`), run in MyNOX under KVM.

**Results** (the ports' READMEs have the tables). SQLite: 321,532 tests
in 820 s, 43 failed, then wal5 ended the run on an error it did not
catch (mynos-7wqy.33); one test skipped, attach-6.2, which takes a
file of mode 0 it can write for being root and ends everything (MyNOS
has no permissions). Open POSIX: of 1,609, 1,002 pass, 231 fail, 249
unresolved, 39 crash, 28 time out (mynos-7wqy.34). pjdfstest on ext2:
3,557 ok, 5,241 not, a third of them needing another user, most of the
rest following from mkfifo and mknod refused on ext2; four defects
(mynos-7wqy.29-32).

**Found on the way.** pjdfstest makes its names with `openssl md5`,
which MyNOX lacks: names empty, a test looping for ever (md5sum now, in
the port). Tcl's configure takes musl's strtoul for broken when it cannot
run its test, and brings its own (answers in mk.conf.mynos). Tcl's
bundled itcl's configure got the build machine's `-I/usr/include`, which
MyNOS's preprocessor wrapper now drops, as pkgsrc's own wrappers do.

**Lesson.** A suite whose tests ask "am I root?" by trying a file of
mode 0 reads MyNOS's missing permissions as root; the multi-user work
(on `users`) will change what these suites see.

## 2026-12-26 — The users' tests took an hour on AArch64

**Seen.** The whole suite of the evening: 3539 s on AArch64, 3268 of them in `sec_two`,
fourteen tests one after the other, while the machine's 96 processors did nothing.

**Done.** Three at a time, the longest first, each with ports of its own.

**Lesson.** Look at the times at the end of a round, not only at the failures: a section
that grows by a test a day becomes the round.

## 2026-12-26 — Two things that the modes refused by mistake (mynos-t6ra.5)

**Symptom.** In the collected round, on every architecture: "at its end, O_APPEND" on an ext2
stick, and "access: /home/user, a directory to write in" on FAT.

**Cause.** A file open to write only is told so to its service now, and ext2fs would not lend
such a descriptor to the pager; but a write to a file that is mapped goes by the pager. And
`access` for writing was put to the homes' rule as a change of the name itself: one's own
home may not be removed, so it was "not writable".

**Fix.** Lent, and the pager asks the service (`ready`) whether its program may read: if not,
no mapping and no bytes for it. For `access`, to write in a folder is to make something in it.

**Lesson.** My tests of the modes had neither a mapped file open to write only, nor `access`
on a folder on FAT: the old tests did. Before "ready", the old tests of what was touched,
alone: they take minutes.

## 2026-12-26 — What pjdfstest found (mynos-t6ra.5)

**The judge.** pjdfstest, run by agent2 on MyNOX with userd: 3,557 answers right on ext2
before the modes, 5,161 with them and `setegid`. Of the 3,637 wrong ones most are one thing
told many times: FIFOs and devices are not made on ext2, and the checks that follow each miss
the file. Those taken away, the true ones were few.

- **A FIFO open both ways never returned.** libmynos waits for a pipe's other end at the open;
  one open to read and write is its own. Only that program waited, in a sleep of its own: tmpfs
  went on answering the others (modes.py tries it). And such a descriptor could not then be
  read: tmpfs had pipes with one direction for each.
- **A folder renamed over an empty one** was refused, EISDIR, on ext2 and FAT: POSIX puts it there.
- **A folder without r could be opened** (not listed): the open asks now.

**Lesson.** Count causes, not failures: 646 and 360 of a kind were the echo of one missing
call. A list by call, as it came, pointed at the sticky folders, where nothing was wrong.

## 2026-12-26 — MyNOX has MyNOS's users (mynos-7wqy.36)

**Context.** Cesare decided on 2026-12-23 that MyNOX has MyNOS's model of
users, not one of its own; pjdfstest on perms showed it had none: without
userd every process was user 0, setuid failed, and the suite's
other-user checks never reached the file. Cesare's word today: MyNOX's
console becomes the first user's, no longer root's.

**What changed.** init.rc starts userd (`users userd.byte`); init then
starts the console's shell through `login -f -`, as MyNOS's, and login
runs MyNOX's native shell (SHELL). login, su, sudo and `user` are on the
RAM disk; BusyBox's login, su, passwd, adduser and their kin are left out,
and BusyBox asks the C library for users and groups (USE_BB_PWD_GRP off):
libmynos's getpwnam, which asks userd. mynox-etc made an /etc/passwd with
`user` as uid 0 where there was none: with userd its lines would come
first (libmynos reads the file before userd), and say user 0. It now
takes away the passwd, group and gitconfig it made, where they are as it
made them; a person's stays.

**Checked** (x86-64, KVM, an ext2 disk with the old files on it): the
prompt `~ $`; `user`, 1000, groups user admin shared; the old /etc files
gone; a new file is user's; git commits without safe.directory (mynos-goer
gone, as the files' owner and getuid agree); /etc root's and writable by
the administrator; ssh logs in as 1000. sudo answers "nobody can be
asked": it asks the approvals service, which MyNOX has not.

**X, as a user.** lane c's startx failed twice: the X server, not being
root, would not make /tmp/.X11-unix (Linux's boot makes it: mynox-etc now
does, 1777), and xterm ended at once, "unable to reset uid": its
setuid(getuid()) was musl's, refused by the kernel, because build-mynox
linked tcc, make, curl and git again when libmynos is newer, not
ports/mynox-x: X's programs were a week old. mynox-x is in that list now.
And the suite's git over ssh put its key in /etc/secrets, which a user may
not write: ~/.ssh/authorized_keys, as sshd reads a user's own. lane c on
x86-64: 126 checks, none failed.

**sudo.** Without a password, sudo asks a person through approvalsd, which
MyNOX has not: a new MyNOX had no way to the system's at all. userd's
refusal now says what to do ("set a password first: user password"), in
MyNOS too. With one, sudo ran its command through `/bin/sh.byte`, MyNOS's
shell, missing in MyNOX, and with a PATH without `/usr/bin` (BusyBox's
`id`): the native `/bin/sh` where there is no sh.byte, and the PATH of both
systems. sec_mynox checks both answers.

**Lesson.** "Same model as MyNOS" was decided, but nothing checked it
until a suite asked who the caller was: a decision without a check is a
wish.

## 2026-12-26 — Small fixes from the suites: signal masks, long paths, mkfifo, mlock (mynos-7wqy.29-31, .34)

**Symptom.** Open POSIX's sigaction tests: 80 FAIL and 26 CRASH, most of
them "the signal is blocked while its handler runs" (sigaction 8, 23, 25,
for each signal). pjdfstest: every long-path test (`*/03.t`) ENAMETOOLONG;
`mkfifo` of a name that is there EPERM on ext2; `mlock` UNRESOLVED.

**Diagnosis and fixes.**
- libmynos's `act()` called the handler with nothing more blocked: faults.c
  did block `sa_mask` and the signal (`__mynos_fault_action`), the ordinary
  path did not. Now it blocks them in the process's mask (unless
  `SA_NODEFER`, or `SA_RESETHAND`), puts the mask back after and lets go
  what came meanwhile. The signal tests: PASS 522 -> 603, CRASH 28 -> 1;
  81 changed, all to PASS.
- `pathconf(_PC_PATH_MAX)` was musl's 4096, but a file service takes 1,024
  bytes from its own root: pjdfstest made paths as long as it was told.
  Now it says what is left below the folder (POSIX lets it be "relative to
  the named directory"). And resolve counted a `/` after an empty root
  (tmpfs's) that it does not write: tmpfs's long paths were a byte short.
- `mkfifo` and `mknod` of a name that is there: EEXIST before anything
  else (a service that keeps no pipes said EPERM).
- ext2fs's walk looked for a name inside a file: ENOTDIR now.
- `mlock` and its kin: MyNOS keeps no page on a disk, so they do nothing
  and answer 0.

pjdfstest, against the same run before (both by sudo): ext2 3,603 -> 3,658
ok, tmpfs 1,447 -> 1,495; no test file went down.

**The race (the next session's reading, before the round).** The first
version wrote the handler's block into `blocked`, the main thread's mask,
from whatever thread ran it, and put back what it had seen. But a handler
runs mostly in the signal thread while the main thread goes on: a
`sigprocmask(SIG_BLOCK, CHLD, &old)` made meanwhile got the handler's signal
in `old`, and its later SIG_SETMASK blocked it for good (shells, make,
git); two handlers in two threads ended in either order, and one left the
other's signal blocked. Now a handler in the main thread saves and puts
back its mask (it nests, siglongjmp puts it back); one in another thread
leaves it alone and counts its signals (`during[sig]`), which hold a signal
as the mask does; that thread's own mask says them; a fork's child starts
with none. sigtimedwait, which wrote the mask too from any thread, counts
the same way. A test of ours (tests/posix: a handler that sleeps 50 ms in
the signal thread, the main thread blocking and restoring, a block made
meanwhile, a second signal meanwhile, two handlers at once) passes; Open
POSIX's 603 stay.

**Left.** sigaction 4-27..52: a handler raises SIGSTOP and the parent
should see the child stopped; the kernel stops only another process, never
oneself. That also keeps emacs's and vim's C-z from working: a kernel
change, mynos-7wqy.42.

**Lesson.** Two paths to the same handler (a fault, a signal) did two
different things; the one that a suite looked at first was right. And a
state named "the process's" that one thread writes for another is shared
data: the suite that passed did not have two threads doing it at once.

## 2026-12-26 — A process may stop itself (mynos-7wqy.42)

**Symptom.** Emacs's and vim's C-z did nothing in MyNOX; Open POSIX's
sigaction 4-27..52 (a handler raises SIGSTOP, the parent should see the
child stopped) failed, 26 of them.

**Diagnosis.** The kernel's signal call refused SIGSTOP, SIGTSTP, SIGTTIN
and SIGTTOU sent to oneself (`if (p == self) return MYNOS_ERR_INVALID`):
"only another process is stopped". A program that suspends itself (restore
the terminal, `kill(0, SIGTSTP)`) got an error and went on.

**Fix.** The mark is set as for another process (its threads on other
processors kicked, its ports told, its parent told), then the calling
thread leaves the processor in the call (process.c's `stopSelf`: `while
(p->isAlive && p->stopped) sched();`), and the call answers 0 once SIGCONT
has come. The stop is the whole process's, whichever of its threads the
signal came from or was meant for. Nothing else changes: no new call, the
same permission checks, pid 1 refused as before; in libmynos a comment of
the default action. Kept small on purpose: signals to a given thread are
being worked on elsewhere (mynos-m3mx.9).
- The thread stays in the ready queue, which sched() passes over while the
  mark is set; it goes back to user mode only after SIGCONT.
- A SIGCONT cannot come between the mark and the switch: the call holds
  the big kernel lock until another thread leaves the kernel, and by then
  the caller is in the queue; SIGCONT clears the mark, the loop ends.
- The loop and not one sched(): with no other thread ready and no idle
  thread, sched() gives the caller back; and a second thread that stops
  its stopped process waits too, as on Linux.
- SIGKILL while stopped ends it as any stopped process (its threads taken
  out of the queues). Its parent's end leaves it stopped until a SIGCONT
  or a SIGKILL (no orphaned groups' SIGHUP/SIGCONT, as before for a
  process stopped by another). WIFCONTINUED is not reported (WCONTINUED is
  not kept), as before.
- A service that stops itself stops as a service stopped by another: what
  is sent to its ports waits there (`__OS_ipc_receiverStopped`) until it
  goes on. libmynos already went this way for raise(SIGSTOP),
  raise(SIGTSTP) by default and kill(0, ...): only its comment changes.

Checked on x86-64, four processors: a test of ours in tests/posix (a child
that stops itself, SIGTSTP by default, a second thread at work that stops
too and goes on, 200 stops against a parent sending SIGCONT all the while,
SIGKILL while stopped), lanes a and c; Open POSIX's signal tests: 603 ->
629 PASS, sigaction 4-27..52 all; Emacs in tmux in MyNOX: C-z, `jobs` says
Stopped, the terminal back in icanon, `fg`, the file saved. The three
architectures build.

**Lesson.** A refusal written for safety ("not oneself") outlived the
reason for it: the big kernel lock had already made the self case simple.

## 2026-12-27 — Two people, both in /home/user (mynos-t6ra.13)

**Symptom.** Cesare, trying the demo of two users: "both are in /home/user??". The
files were each one's own; the prompt, `pwd` and `HOME` said the same path to both.

**Cause.** A choice of ours: some 180 lines of code had `/home/user` written in, so
each session had its own home bound there, and nothing had to change. It hid the
path from the programs, and from the people too: a path told to somebody else was
another folder for them. And the first user, whatever the name, was at `/home/user`:
five places knew the first user by that path (mountd, userd, sshd three times).

**Fix.** The list of users already had each one's home: login sets `HOME` from it.
The first user's folder is renamed at the disk's first start, with the name. The
bind stays, as a second name; for the first user, whose session is the system's
table, userd makes it there, at each reading of the list if it has changed, and
mountd knows the first user's session by the two names leading to one folder.
Who is first is the number, 1000.

**What to know.** A program that keeps a path (a list of recent files) may have either
name in it: both open. The rename comes before the list is written: if the power goes
between the two, the next start finds the folder with the name, and takes it. A
folder that is there already is not taken: then the name alone changes.

**Lesson.** A trick that spares a change to the programs is seen by the people who
use them: what a prompt says is part of the design.

## 2026-12-27 — A held signal's handler that jumps out, and the next ones never run (mynos-m3mx.9)

**Symptom.** None seen by a program: found by reading `signals-thread` before its round. A
check written for it (tests/posix: a thread blocks SIGUSR1, is sent one, unblocks it, its
handler jumps out; three times) made tests/posix hang.

**Cause.** `__mynos_thread_signals_run`, which runs the signals held for a thread, kept a
thread-local mark that it was running, not to be entered twice. A handler that jumps out
(`siglongjmp`, as dash's) never comes back to take the mark away: from then on the thread's
held signals were held for ever.

**Fix.** No mark. The signal and its `sa_mask` are blocked in the thread while its handler
runs, so a held one that runs within another's handler is one that this lets in, as on Linux.

**Lesson.** Whatever a function sets before it calls a handler and takes back after, a jump
leaves set. The design's checks had a jump out of a read, once: the mark needed two.

## 2026-12-27 — The shared libc had no room for its own thread-local data (mynos-7wqy.39, mynos-m3mx.2)

**Symptom.** pkgsrc's packages built with shared libraries (the trial
Cesare asked for): in MyNOX every program ended at once, "Segmentation
fault", Lua, less, git alike; small programs built the same way ran, one
with a shared library of its own too.

**Diagnosis.** Narrowed down in MyNOX: libz from its package crashed, the
same file copied beside the program did not; through a symbolic link
(`libz.so.1 -> libz.so.1.0.2`, how every Unix library is installed) it
crashed on tmpfs and on ext2 alike; then a program that only opened the
link crashed inside `open`. Static programs (BusyBox) open links fine. In
the shared libc, libmynos's link following keeps what it met in a
`__thread` variable (`met`), and musl's loader gives its own libc no TLS
module: musl's libc has no `__thread`, ours has three (fileio.c's `met`,
signals.c's `own_mask`, faults.c's `other`). Their one relocation,
`R_X86_64_DTPMOD64`, was resolved in stage 2 to module 0, and
`__tls_get_addr` read the dtv's count as an address.

**Cause.** The shared libc is musl's loader plus libmynos; libmynos was
written static, where `__init_tls` covers its TLS.

It is mynos-m3mx.2 (sigaltstack in every dynamic program, the libc's
PT_TLS), seen from another side.

**Fix.** `loader/musl-ldso-tls.c`, spliced into musl's `dynlink.c` by
`build-libc.sh` (the build container has no `patch`): the libc's PT_TLS
becomes a module of the static TLS after the program's, as a library
loaded at start is; the thread pointer is made again at once
(`builtin_tls` larger), because loading the libraries opens files, through
links too. Its own relocations of its TLS (no symbol, or a symbol it
defines: m3mx.9's global `__mynos_inside` and `__mynos_thread_held`),
which stage 2 made for module 0 at offset 0, are made again for its
module, by architecture, as `readelf -r` shows them in each build:
- x86-64: `R_X86_64_DTPMOD64` (3), its number written; the `DTPOFF64` are
  offsets in the module and right already;
- i386: `R_386_TLS_DTPMOD32` (7), the same; `TPOFF` and `TPOFF32`, none in
  the build, handled as musl handles them (the offset taken away, added);
- AArch64: `R_AARCH64_TLSDESC` (6, gcc's model there), static
  descriptors: the module's offset added to each (TLS above the thread
  pointer). Before the fix they pointed at offset 0, the program's own
  TLS: no crash there, but the libc's data and the program's in one place.

tests/dyn, on each of the three: open through a link; a handler run in the
signal thread; `sigaltstack`; the libc's TLS in a thread made before a
`dlopen` of a library with TLS of its own and in one made after (the
library's module comes after the libc's, the dtv grows); in a fork's
child; and `notls`, a dynamic program with no TLS of its own (the libc's
its one module). faults.c still leaves signals to a thread off in the
shared libc (`#ifdef MYNOS_SHARED`, m3mx.2): turning them on is the next
step, not this one.

**Lesson.** It had been there since the loader came (2026-12-23), harmless
only because no dynamic program followed a link, used `sigaltstack` or
masked signals in a thread; 126cd694 put `own_mask` in every handler run by
the signal thread, which would have ended the first dynamic program with a
handler. A loader is tried by programs not ours, with their habits
(symbolic links for libraries): one ported program found in an hour what
the loader's own tests had not.

## 2026-12-27 — pkg installs pkgsrc's packages (mynos-7wqy.37)

**What.** The first way of doc/decisions/pkgsrc.md: pkg itself, not
pkgsrc's pkg_add, so that MyNOS and MyNOX have one package tool, one index
and one Packages window. A pkgsrc package lives in the shared prefix its
programs were built for (git looks in `/usr/local/libexec/git-core`), not
in its own folder as pkg's native packages: the files go into
`/usr/local`, and what remove needs (`+CONTENTS`, `+INSTALL`) into
`/usr/local/pkg/NAME`.

**Choices.** pkg reads the tar itself, as it does its own archives, now
with what pkgsrc's have: pax headers (bsdtar's long paths), symbolic links
(a library's names: `libz.so.1 -> libz.so.1.0.2`), hard links (git's
commands, 150 names of one program), modes. FAT has no links: a copy
instead. No package's files are written over by another's, either way
(found by the next session's reading): a pkgsrc package whose file is
the command of one of MyNOS's own packages (its `#!!` script, its bytecode)
is refused, and so is one of MyNOS's packages whose command is a pkgsrc
package's file; a symbolic link in `/usr/local/bin` is taken away, never
written through. Whatever needs the archive alone (its packing list, its
prefix, those conflicts) is checked before an older version goes: an
upgrade refused leaves the package as it was.
pkgsrc's install script is not run: MyNOS's sh is not POSIX's,
and in MyNOX it would need pkgsrc's tools; what it does for files is
written in its own comments (`# FILE: etc/x.conf c share/examples/x.conf
0644`, `# DIR:`), and pkg does that. A file another installed package
lists is not written over.

**Checked.** `tests/pkgsrc/make.sh` makes two packages as pkgsrc does
(GNU tar's pax format, a long path, a symbolic and a hard link, a
configuration, a dependency); lane g installs, runs, lists and removes
them on the three architectures. By hand in MyNOX (ext2), the static
trial's real packages from a local repository: `pkg install git-base lua54
less` brought their 15 (curl, OpenSSL, ncurses...), git's 148 symbolic
links, OpenSSL's configuration from its example; Lua, less and a git commit
ran; `pkg remove` of the three took the other twelve with them (installed
for them) and left `/usr/local` as it was. Two things found on the way: pkg
judged a package without a `package.json` unreadable and kept everything
"needed", so a pkgsrc package gets a small one (its kind, its
dependencies); and the folders its install script made (`# DIR:`) go too
when empty.

**Lesson.** Reading the format pkgsrc already documents (pkg_create(1),
its install scripts' comments) was less than porting its tools, and keeps
one way in.

## 2026-12-27 — pkgsrc for the i386 and AArch64 (mynos-7wqy.38)

**What.** The same packages as the x86-64 trial (Lua, zlib, less, git and
its dependencies) for the i386 and AArch64, static, with the container's
musl-cross-make compilers; run on MyNOS itself (MyNOX is x86-64 only):
Lua, git and less on both.

**Two surprises.**
- `bmake MYNOS_SHARED=no package` built a shared cross libtool: pkgsrc
  builds a dependency in a make of its own, which reads `mk.conf` and not
  the first make's command line; `mk.conf` still had the shared trial's
  `yes`. The kind goes into `mk.conf` for the run (`arch.sh`).
- ncurses' configure on AArch64: "the build-compiler /usr/bin/gcc works...
  no": the build machine's gcc took the first `ld` it found, the cross one
  a package's tools put on PATH. x86-64's and the i386's binutils link for
  x86-64 too, so the x86-64 trial never saw it; AArch64's do not.
  `NATIVE_CC` is a gcc that looks in `/usr/bin` first (`-B/usr/bin/`).

**Lesson.** A trial on one processor proves the recipe for that one: two
of its parts worked by chance (a variable that happened to match, a linker
that happened to know x86-64).

## 2026-12-27 — The i386's shared libc lacked the names of 32-bit times (mynos-7wqy.38)

**Symptom.** pkgsrc's less, built shared for the i386, did not compile:
"implicit declaration of function 'fchmod'". Static it did, and shared on
x86-64 and AArch64.

**Diagnosis.** less's configure had found no `stat` (`HAVE_STAT` unset),
so it left out `<sys/stat.h>`. A configure test links `char stat();`: on
the 32-bit processors musl's headers name the call `__stat_time64`, and
`stat`, `time`, `mktime` and the rest are kept, for such links and older
programs, in `compat/time32`. musl's own libc has them; ours did not:
`build-libc.sh` took the objects of `obj/src` and `obj/ldso`, not
`obj/compat`. 63 objects, on the i386 only (x86-64 and AArch64 have none).

**Fix.** `obj/compat` taken too, where there is one. Lane a on the i386
(tests/dyn) passes; pkgsrc's set for the i386 built again from scratch.

**Lesson.** Making a library "musl's objects but ours" needs musl's list
of objects, not a guess of it.

## 2026-12-27 — A signal to a thread lost between the look and the sleep (mynos-m3mx.9)

**Symptom.** None seen in a program: found reading the second round of the
signals to a thread, then shown by a check. A thread that only waits, in
`sigwait` or an eventfd's read, sent one signal at a time: now and then one
was not taken, and the thread slept until another came.

**Diagnosis.** libmynos's waits look for a held signal, then sleep in a
futex. The kernel ends the futex's wait for a signal sent during it, and
refuses the wait if one is still to be handed over. One handed over in
between, in the program's own instructions, is held (the thread is inside
libmynos), the kernel has nothing left to say, and the futex's word has not
changed: the thread sleeps over it. About 1 in 400 000 on a free machine,
1 in 12 000 with four virtual machines of four processors on four of the
host's; there, every boot of the check lost some.

**Fix.** The usual one for a look and a sleep: whoever changes the state
moves the word. Holding a signal sets `__mynos_held_new` and moves the
sequence number the thread published (`__mynos_waits_on`), if it did; the
wait publishes it, then looks at the first. No loss in 19 boots with the
repair; some in 25 of 26 without. The rate on a free machine is the same.

**Lesson.** A stress test that sends without pause hides a lost wake-up:
the next signal wakes the thread. One at a time, and wait for each.

**Another, open: the stack's end.** thsig's load part dies now and then
with an invalid access in `__mynos_fault_begin` or what it calls, just
under a worker's stack (its address against the stacks' it prints): the
stack is used up. A signal handed over while another's record is being
prepared nests on the same stack, and nothing bounds how many: the thread's
mask is set only once the handler is about to run. Without KVM, as the
suite runs, 6 of 8 boots: 3 of 4 before this repair, 3 of 4 with it; the
load part alone too. With KVM, none of 28. The kernel could hold back a thread's
next signal until the program says that the last record is dealt with (the
mask set, or the registers taken back), as Linux sets the mask and the
frame in one step. Until then the suite's thsig fails at times on x86-64.

## 2026-12-27 — Python through pkgsrc (mynos-7wqy.40)

**What.** pkgsrc's Python 3.13, shared, for MyNOS: in MyNOX pkg installs
it with its 16 packages, and OpenSSL, sqlite3, ctypes, decimal, lzma,
threads, a child process and ndbm work.

**Four things in the way**, each its own cause:
- pkgsrc tells Python's configure `ac_sys_system=MyNOS`; configure knows
  no such system and fell back on what fits none: a static libpython, its
  extension modules linked by a bare `ld` (undefined references). MyNOS is
  Linux to it (`CONFIGURE_ARGS.MyNOS`, which pkgsrc adds after the
  package's own arguments, as python313's Makefile does for NetBSD).
- `--with-openssl=/usr/local`: configure tests the headers as files, on
  the build machine; when cross-building they are in the cross root.
- python313 includes gdbm_compat (ndbm) only on Linux; MyNOS's musl has
  no ndbm either. And gdbm_compat's recipe links `/usr/local/lib/libgdbm.la`
  of the build machine: a defect of pkgsrc's cross builds, the cross root
  (`${_CROSS_DESTDIR}`) in front.
- pkg's index tool read `@pkgdep gdbm-1.26{,nb[0-9]*}` as a package of
  that name, so pkg could not install python313's dependencies.

**Not explained.** Twice, in the first two boots, `import ssl` stopped the
process whole (faulthandler's watchdog did not fire either); 60 tries
since, none: mynos-7wqy.43.

**Lesson.** An unknown system name is worse than a wrong one: configure
had no error to give, only the most cautious answers.

## 2026-12-27 — The i386's numbers became nan in a thread: QEMU's emulation (mynos-tslc)

**Symptom.** next's whole round on 0b6bed1c, i386 alone: 26 FAIL. Every
request of llmd's was refused by the test's server ("Expecting value: line 1
column 37"), so the agents, the delegations and BASIC's ASK failed; two
linked BASICs parted. The round before, on a24c1622, was clean.

**Diagnosis.** Repeatable, and there from 3d11704a (signals to a thread, one
record at a time), also built from nothing. A program of ten lines: in a
domain every `Printf "%.0f"` gave `nan`, the double in memory right; in the
main thread all well. The new library with twelve bytes of thread data less:
well; the old kernel with the new library: not. So where a domain's stack
lies, not what the change does. Then the same files with KVM: well; so not
MyNOS. gdb on QEMU: musl's printf stores the number with `fstpt` 4 bytes
before a page's end; the first 4 bytes and the last 2 arrive, the 4 between
do not.

**Cause.** QEMU's TCG, target/i386/tcg/access.c, `access_ptr`:
`offset <= ac->size1 - len` is unsigned, so with fewer bytes left in the
first page than the access has it wraps, and all of it is written through
the first page's host address: the rest goes to the page that follows in
physical memory, another's. A wrong number and a stray write. In 10.0.13
(the test container's), 11.0.3 and today's master; with the test written
`offset + len <= ac->size1` it is right. The i386's compilers align a long
double to 4, x86-64's to 16, which never crosses a page.

**Fix.** None in MyNOS. The rounds run the i386 suite with KVM where the
machine has it (tools/remote-round.sh; `KVM=1 tools/run-tests-all.sh i386`),
and round.txt says which. Two checks took emulation's slowness for granted:
tests/dyn (a start of 0 ms on a clock of milliseconds) and rfbtest (a
listing that scrolls by in one picture). A report for QEMU's developers is
written, to be sent by Cesare. Who runs the i386's MyNOS in QEMU without KVM
may still meet it.

**Lesson.** A commit after which a check fails is not always its cause: here
it moved a stack by a few bytes. Emulation and KVM side by side, with the
same files, would have said so at once: the first thing to try when only
the numbers are wrong. The first test of the page boundary passed because
its pages were neighbours in physical memory too.

## 2026-12-27 — An afternoon on the owner's Pi 500: five defects of the screen (mynos-r699, 8b6b, vcrn, tk46, t6ra.14)

Cesare tried two users at one screen on a Pi 500, whose display controller
(the HVS) shows the windows itself, each an element of its list. No emulator
has one, so none of this was seen before. By ssh on the board: the log, the
lists; what the screen showed, only the owner's eyes.

- **A program's window white until another took the focus** (r699). Its
  buffer is an element, "opaque" copied from the firmware's own element
  (hvs6.c), whose alpha mask is NONE on this board (6000c007, not
  600cc007): the pixels' alpha, 0, was read, nothing shown, and the frame's
  white seen under it. Another window in front drew the frame again, with
  the content in it. The mask is now set by us.
- **A flicker as a window opens** (8b6b). The first list had it at full
  opacity, the next at 0, then the fade. appear() came after the focus, and
  after the top bar, which both compose. The first repair moved it before
  the focus only, by reading, and changed nothing for the owner; a
  controller of the test's that logs every list showed it in one run.
- **White dashes in Ariadne's bar** (vcrn). The photograph told: all 16
  pixels long, a cache line. The bar is cleared to white and drawn again to
  what it was, so its rows are "unchanged" and were not written back; a
  line that left the cache in between stayed white in memory, which the
  controller reads. The bytecode Ariadne is slow enough for it, the native
  one not. All of a shown buffer is now written back, the rows not said
  changed after the list is told. Two defects beside it, found on the way:
  the rows due were kept for the last show only, not for each buffer; and
  a frame was drawn under the scan where its content was an element.
- **Another user's video flashing in blocks at each window moved** (tk46),
  paused too. The main displayd read the seat's back buffer itself, while
  the seat's composed in it: the desktop drawn, not yet the video's hole.
  It now has a copy, written only between its reads, and the video's place
  is told with the picture that has the hole there.
- **/home/user in ale's Terminal** (t6ra.14): her displayd's own words for
  HOME; and no Switch user in her menu.

**Lesson.** On hardware nobody can emulate, measure what is sent to it
before repairing: the two repairs made by reading alone were true defects,
and not the ones seen. And a photograph with a ruler in it (16 pixels) is
worth a log.

## 2026-12-27 — Shut down in ale's menu did nothing to be seen: who is "in"? (mynos-6f9x)

**Symptom.** Two people at one screen, on the owner's Pi 500: Shut down in the menu of
the one who is no administrator, and nothing happened.

**Cause.** Nothing was broken. init asked an administrator, for two minutes, through
the approvals: the administrator's desktop was the one hidden behind hers, and
what `shutdown` says goes to a log when the menu starts it. The rule was made for
somebody far away, by ssh.

**Decision** (Cesare; doc/decisions/users.md). Nobody else in: at once, for who sits at
the machine. Somebody in: a window with who, and an administrator's password.

**What "in" had to be.** The first idea, "has a desktop started", would have made the
first rule dead: another user's seat lives inside the first user's graphical
session, so that session is always there when somebody else is at the screen,
like the console's shell. Counted instead: programs, but the few that are there with
nobody at them (the console's shell by its pid; `gui`, Welcome and the
screensaver's watch of the first user). It needs no list of sessions, and a program left
to run counts, which a list of sessions would have missed.

**Lesson.** A request that waits for a person has to say so where the one who asked is
looking. And a condition is to be tried on the case that asked for it: "nobody else
has a desktop" is never true there.

## 2026-12-27 — pkg: archives larger than a string (mynos-7wqy.44)

**Symptom.** On the i386 `pkg install python313` (46.7 MB) died: "Buffer.add: cannot
grow buffer". And a machine of 256 MB could not install one of 12 MB: out of memory.

**Cause.** The archive was a string, its tar another, each file a third. A string is
16 MB at most on 32 bits; and a buffer that grows, a string that is copied, take
several times the archive.

**Repair.** The archive goes to a file and is read by pieces of 512 KB. The gunzip was
puff.c's, from memory to memory: `inflate.c` stops where the caller's buffer is full
and goes on from there, its last 32 KB its own; only the output has to be able to stop
(the input is a file: it is read when needed), so its state is a mode and two numbers. A table
for the codes up to 9 bits, and it does 200 MB/s on the host. pkg calls the new
primitives by name (Caps): in the runtime's list, every package built after would
have named them, and not started on a MyNOS from before.

**Memory** (i386, FAT, the most pkg took, looked at ten times a second), archives
of 12 and 17 MB: 46 MB before, 8 MB now; 17 MB: not possible before, 8 MB now.

**Time.** The first version read the archive four times (written, hashed, looked through,
unpacked). The hash is now taken as the bytes come; the look before unpacking is only
for an upgrade, which has a version to lose; a first installation finds what is wrong
as it goes, and takes away what it had put. An upgrade by a package of 12 MB, all of it, on the i386's
ata disk: emulated, 6 s before and 12 now on FAT, 5 and 9 on ext2; under KVM 27 and 37 s, on both: there
writing is what costs (12 MB in 10.5 s, read in 0.7), and the archive is written once
more. In a machine of 256 MB, not at all before.

Emulated only: a piece of 64 KB read, one written, on the same FAT disk, took 11 s for
12 MB, where the reading alone took 1.6 and the writing 1.5; hence the pieces of 512 KB.

**python313** (46.7 MB, 178 MB unpacked, 15 packages before it), by pkg on MyNOS i386
under KVM, from a repository on the same disk: 408 s in all on ext2, 662 on FAT;
`python-check.py` whole on both. Removed with all it had brought, on ext2: 92 s.

**Lesson.** By pieces is not only less memory: it is as many readings and writings of the
disk as the steps written one after the other. And a measure says of what machine it is: all of these
were first taken without KVM=1, believed to be with it (the container had been given
/dev/kvm, QEMU had not been told), and gave fatfs half a second a file in a folder of
2000 names, where under KVM 900 names cost 18 ms (mynos-kn86); and the test, quick when
emulated, ran out of its time under KVM.

## 2026-12-27 — DOSBox-X's text half old: two buffers for a program that kept one (mynos-7wqy.41)

**Symptom.** pkgsrc's DOSBox-X (through sdl2-compat and SDL3) opened its window in
the graphical session, but its text came out in pieces: lines half redrawn, the
old ones showing through the new, more at each `dir`. ScummVM, on the same
SDL3, was clean.

**Diagnosis.** ScummVM draws with SDL's renderer, whole frames; DOSBox-X's
`output=surface` draws on the window's surface and shows only the rectangles it
changed. SDL3's driver for MyNOS (`ports/sdl3/SDL_mynosvideo.c`) has two
buffers: at each show it gave SDL the other one, copied over it what had
changed, and set `window->surface->pixels` to it.

**Cause.** DOSBox-X is an SDL2 program: sdl2-compat gives it a surface of SDL2's
own, which took the pixels' address once, and the program keeps it too. So it
always drew in the first buffer, while the driver showed the two in turn, and
then copied the shown one's rectangle over the first: its new lines overwritten
by older ones.

**Fix.** A program without a renderer keeps one buffer, the one shown: no swap,
no copy. Its picture may tear for a frame, never be wrong. A renderer's frames
are still double-buffered. DOSBox-X: three `dir` and `ver`, clean.

**Lesson.** A buffer handed to a program is the program's for good: whatever
layer sits between (sdl2-compat here) may have taken its address. Swap only
what the program asks for again each frame.

## 2026-12-27 — ScummVM needed libgnutls: the build machine's ldd in a cross build (mynos-bn2u.1)

**Symptom.** The first `pkg_summary` of the pkgsrc repository said that ScummVM
needs `/lib/x86_64-linux-gnu/libgnutls.so.30`, `libkrb5.so.3`, `libc.so.6` and
30 more: 94 such lines in 35 packages. None of them is in MyNOS.

**Diagnosis.** The lines come from each package's `+BUILD_INFO`, `REQUIRES=`,
which pkgsrc writes when it packs (mk/pkgformat/pkg/metadata.mk): it runs `ldd`
on the programs and libraries it built and keeps what `=>` points to.

**Cause.** In a cross build that `ldd` is the build machine's. Linux's ldd ran
MyNOS's programs through its own loader, which found its own libraries for
the names they need (curl's, by way of libcurl.so.4, brings gnutls and
Kerberos on Debian). pkgsrc's metadata.mk has no cross way for it.

**Fix.** First a `mynos-ldd` (each `NEEDED` of the dynamic section, looked for
in the package and the cross root): libpng said `/usr/local/lib/libz.so.1`, right.
Then pkgin's build stopped at libarchive: `missing required library:
/usr/local/lib/libz.so.1`. pkg_add, installing a dependency into the cross root,
looks for each `REQUIRES` file on the build machine (pkg_install's
`check_requires` reads a destdir only with `-P`, and pkgsrc installs there with
`-K` and `-p`): the wrong lines had passed because they named the build
machine's libraries. MyNOS's cross builds now record no `REQUIRES` nor
`PROVIDES` (`CHECK_SHLIBS_SUPPORTED=no` in MyNOS.mk, as pkgsrc's emulator
packages do); mynos-ldd went.

**Lesson.** In a cross build every tool that reads a program has to be asked:
whose is it?

## 2026-12-28 — The drivers' switches: whose are they? (mynos-t6ra.14)

**Symptom.** With two users, ale's Settings window wrote `igfxwindows` in her home, and
nothing changed: the driver looks in the first user's.

**Cause.** Twenty switches of displayd, jsd, athd and rt2860d were files of `/home/user`, from
when there was one person and one place that could be written.

**Repair.** They are the machine's: `/etc/drivers/NAME`, an administrator's. A disk in use
may have them in the old place, so that is looked at second, and said once in the
log. One function of libmynos, `mynos_switch`, in the place of a `stat` with a path in each
driver; three copies of the reading of a word went with it.

**Not tried.** The cards: that the file is found is checked (tests/users/switches.py), what
a Radeon or an Atheros does with it is as it was.

whose is it? And a fix to data is tried by what reads it: the right REQUIRES
broke the first package that had a dependency.

## 2026-12-28 — pkgin still listed Lua after pkg removed it: a second's time (mynos-bn2u.3)

**Symptom.** In MyNOX, pkg and pkgin on one registry: `pkg remove lua54`, then
`pkgin list` still showed lua54, and after a reboot too. And `pkgin remove less`
(a package pkg had installed) left less in `pkg list -i`.

**Diagnosis.** pkgin keeps the installed packages in its own database and reads
the registry again only when the time of `/usr/local/pkgdb` differs from the one
it saw, seconds and nanoseconds (pkgindb.c, pkg_db_mtime). pkg's change came in
the same second as pkgin's last look. The other way, pkg_delete took away the
files and pkgsrc's record, and pkg's own record in `/usr/local/pkg/less` stayed.

**Cause.** MyNOS's ext2 keeps times in whole seconds (ext2fs.ml has no nanoseconds):
two changes in one second look like none. And two records of one package, one
for each tool, part when a tool that knows only one changes it.

**Fix.** After each change to the registry pkg sets its folder's time one second
on (`pkgdb_changed`). At each start pkg reconciles: a pkgsrc package of its own
without pkgsrc's record and without its files was removed by pkg_delete, and pkg
forgets it; with its files there, it was installed before the registry, and its
record is written.

**Lesson.** A cache keyed on a time is as fine as the file system's clock; and
two registries agree only if each looks at the other.

## 2026-12-28 — The suite's PCs on virtio, and a check that failed in silence (mynos-hzeq)

**Symptom.** The suites under KVM, since the day before the rule, waited for the i386's disk:
`sec_pkgbig` ran out of its time.

**Cause.** `ata` writes with `rep outsw`, and KVM gives each word of it to QEMU: 8 MB, 4.28
million exits, 7.5 s (`info stats vcpu` on QEMU's monitor counts them, no rights needed);
virtio, 20 thousand and 1 s.

**Repair.** virtio's disk and card under KVM, but for the checks about the PC's own, and one
more of these: the whole system on IDE and an NE2000 to the shutdown. The two suites
together: 1361 s before, 1136 after (super6k, KVM; before beside AArch64's, after without).

**Found on the way.** The checks were compared by name with the round before, not by number:
one was missing on the i386 and nothing had failed. `check-homes.sh` had
refused (copies that `make test` leaves in `host/`), and the section called `bad`, a
function of the shell defined further down, after the lanes: "bad: not found" on the
error's output, and no FAIL. Now the lane keeps a result, as the others do, and the
checks at the end say it.

**Lesson.** "0 failed" says how many checks said no, not how many spoke. The list of the
names is what shows one that is gone.

## 2026-12-28 — Two users' agents, and one /tmp/task-1 (mynos-t6ra.14)

**Symptom.** agentd's tasks moved from `/home/user/agents` to the home of who asks. The new
test has two users, each with an agentd, both at their first task: the second one's
`write_file` worked, and its `run_command` left nothing, with no error to see.

**Cause.** A task's `/tmp` is `/tmp/task-N` outside its fence, and each agentd counts from 1.
In `/tmp` what a user makes is that user's: the second agentd's `mkdir` failed (ignored: the folder
may be there from before), and its commands could not open their output there.

**Repair.** The user's number in the name, `/tmp/task-1001-1`; and a name that another user took
first is left for the next one (`-2`...): tmpfs keeps each user's things from the others, so nothing
could be read there, but the task's commands would not have run (seen by session next, in review). The files' folder needed no
owner to be changed: agentd is started by hand and is its user's (the guide said that init
starts it: corrected), so `HOME` is the home of who asks.

**Found on the way.** The test's first form called the second task good: it looked for a word
that was in the command too, and the command is said back. And without KVM the fake model
refused every request, `"max_tokens":nan`: QEMU's i386 again (mynos-tslc).

**Lesson.** A name in a folder that all share needs its user in it. And a check looks for what
only the result can say.

## 2026-12-28 — The suite's longest section was waiting (mynos-dp1l)

**Symptom.** `sec_two`, the tests of the users, took 699 s of the 1133 of the suite's longest
lane (i386, KVM), and 1813 of 2442 on AArch64.

**Diagnosis.** A profiler round `time.sleep` and `subprocess.run` (a sitecustomize.py): 1949 s of
tests one after the other, of which some 1030 in the tests' own sleeps and polling, 260 of keys
typed, 240 of ssh, 115 of boots. The machine's load was under 1.

**Repair.** No wait was touched, as each one shortened may fail now and then. The tests run
8 at a time where the machine is large, the longest first (the last to start is a short one), in a
lane of their own: 287 s, and 737 on AArch64, where sixteen emulated machines ran beside
lane k. In the whole suite's load: not tried yet.

**Found on the way.** The tests worked out their second ports with formulas that met with
more of them at once (a page served at another test's ssh port), and some were past 47999, out of
the range that the container keeps for them. Now each test and disk has ten in a row.

**Lesson.** Before making a slow thing faster, look whether it works or waits: what waits can be
done side by side.

## 2026-12-28 — A check of SDL 3's single buffer that the old driver passed (mynos-7wqy.46)

**Symptom.** The first form of `sdl3test --pattern` (a pattern drawn in pieces on the window's
surface, the screen read back) found the screen right on the driver before e64b9fac too, the one
whose double buffer had DOSBox-X's text half old. Only its second check, the pixels' address,
failed there.

**Diagnosis.** The program asked SDL for the window's surface again after each show, as SDL 3's
own programs do: the old driver gave it the other buffer, with the changes copied over, and what
it drew was shown. An SDL 2 program through sdl2-compat keeps the first address and draws there
for ever: on the old driver, into the buffer not shown.

**Fix.** The pattern's last pieces (20 cells, each shown alone) are drawn on a surface made on
the pixels' first address (`SDL_CreateSurfaceFrom`). On the old driver 20 cells of 192 come out
old; on today's all are right, and the address is the same over the 63 shows.

**Lesson.** A check of a fix does what the program that broke did: first tried on the code
before the fix, to see it fail.

## 2026-12-28 — A folder decoded again for each new file (mynos-kn86)

**Symptom.** `pkg install python313` on a FAT disk took minutes: openssl alone 157 s (6204 names
in two folders), 21 on ext2.

**Cause.** After mynos-35jc fatfs kept a folder's decoded entries, but trusted them only if the
folder's bytes, read again and compared whole, were the same; and every new file changes them, up to
three times (its entry, its size, its mode). So each file cost the whole folder: read,
compared, copied, decoded.

**Repair.** The folder is kept as it is on the disk with its entries by slot, by name and by
short name, and each change goes to the disk, to the bytes and to the tables at once. The free
slots are looked for from where a run may first begin, one bound for each length. The disk is the
same as before, first fit included; a folder kept can be forgotten at any time. openssl 12 s, db4 9.

**How it is held.** The comparison thrown away was also a safety: nothing had to be right but the
bytes. In its place, `FATFS_CHECK=1` reads each folder again after each change and compares all; the
suite does it over 500 random changes, on FAT16 and FAT32, and on disks that refuse writes
(tests/ext2/shaky.py; 50 places tried by hand). Four errors put in on purpose
(a size not refreshed, free slots forgotten, a bound too far, a short name left) were all said.

**Lesson.** A cache checked by reading what it caches saves the decoding, not the reading. It
is right by construction, if all the changes pass through one door, or it is not a cache.

## 2026-12-28 — A dry run that took euterpe out (mynos-uu03)

**Symptom.** The dry run of index-2.1.json made again with the categories said `euterpe bytecode
0.5.2 -> -`: a package no one had touched, gone from the index.

**Diagnosis.** For a generation of the hierarchy without /disk (2.1), pkg-publish.sh takes the
bytecode packages from PKG_SRC's index.json alone. I had given it a copy of the clone's index.json,
1.0's list, as the script's own comment said for publishing "the bytecode ones as they were": the
bytecode packages only 2.1 has (euterpe 0.5.2) were not in it.

**Fix.** PKG_SRC's index.json made from index-2.1.json's bytecode entries; the dry run then changed
the pkgsrc entries' two category fields and the list's last category, and nothing else (108
entries, the same order, names, versions, URLs and hashes, checked entry by entry). The comment now
says what to give for 2.1.

**And a guard** (the next session's review). Every publication is a dry run first, and an index
that would lose a package of the previous one stops it, its names said, unless REMOVE names them.
By name alone it did not see euterpe, whose native entry stays: by name and kind it does (the wrong
PKG_SRC now stops on euterpe and pdf), a change between native and pkgsrc aside.

**Lesson.** A dry run is read whole before a publication: one line out of fifty-eight was the one
that mattered.

## 2026-12-28 — A request that crosses a close (mynos-r0g0.2)

**Found** writing down the bridge's protocol, with a test that speaks it by hand. A second request
on a channel had no answer and no error: only a close.

**Cause.** Half the services take one request for a channel and free it after the answer
(`Ipc.serve`), the others go on (`serve_sessions`); the description does not say which. On one machine
the kernel refuses a message to a channel whose other end is gone, and the caller knows that it was
not delivered. Between two machines it has left already, and the bridge dropped it in silence.

**Repair.** The close says how many of the channel's messages were taken; one that was not may be
sent again, the others not. The Python library opens a channel for each call, as `Ipc.call` does.

**And its own mistake**, seen by session next in review: the count was made after the message was
given. A service that acts and frees the channel at once could have it closed with the old count: done,
and said not to be taken. It never showed in 2400 tries; with a pause of 3 ms put there on
purpose, 400 times of 400, by the bridge and through a user's helper. Counted before now, and
taken back if the message could not be given: too many is safe, too few is not.

**Lesson.** "Never sent twice" needs that somebody says what was not delivered. And a protocol
written down shows what its two only programs had agreed on without a word.

## 2026-12-28 — A proof signed for whoever asked, and six digits that prove nothing (mynos-r0g0.2)

Both seen by session next, in review of the bridge's other side for Linux.

**The proof.** The connecting side signs the challenge, the challenger's key in it, so that a proof given to
one machine is worth nothing to another. That holds only if the key is looked at. With none known
(a login of a person's own; in ipcd, a peers line of phase 1) it signed for any: a machine one logs in to
could pass on another's challenge and be taken there for us. Now: no key known, no proof; in ipcd,
for a line without a key, the key that SSH's known_hosts has for that address.

**The pairing's code.** `ipc trust` shows six digits made from the two public keys. Who stands between chooses the
keys they show: some 1200 tries for each side, 2 ms with random bytes in place of keys, and the two
screens agree. It was so since phase 1b. A proposal is in doc/decisions/ipc-link.md, section 7: each side
bound by a hash before it sees the other's number. Nothing changed yet.

**Found on the way.** A test of the library failed twice in forty runs: the thread that wrote found the pipe broken
and said so, over the reason that the reading thread was about to give. Now it waits for it.

**Lesson.** A signature says who signed, not for whom, unless who signs looks. And a short code compared by
persons needs that nobody could choose their part after seeing the others'.

## 2026-12-28 — A channel kept for the next call, and a service that frees it (mynos-r0g0.1)

**Symptom.** None seen yet: found by agent1, reading Ipc while writing the Python library's
transport from Linux. The prototype of the library kept a channel for each thread and service, as
OCaml's sessions do, and sent a request again after any error.

**Diagnosis.** Ipc has two servers: `serve` answers one request on a channel and frees it (time,
clipboard, the file services, power, svclog), `serve_sessions` goes on. A description does not say
which. On a one-answer service the second call on a kept channel races with the free: mostly its
send finds the channel broken and goes again on a new one; but if it gets in before the free, the
send succeeds and nobody reads it, the receive finds the channel gone, and the caller is told Lost
(or, with the prototype's rule, the request goes twice).

**Fix.** A channel for each call, as Ipc.call: connect, send, receive, free. A request goes again
only when its send says not delivered. A call that waits holds its own channel and nobody else's.
It costs a connect: net.config 37 us a call on x86-64 under KVM, a Python service 127 (its threads
kept for the next channels; 290 when each channel had a new thread).

**Found on the way.** The trial's first disk, 512 MB of FAT, could not take python313: pkg said
"no room for it: 171.1 MB, the disk has 128.2 MB free", which the trial did not show; it shows
pkg's output now. And `import mynos` went from 300 ms (the prototype) to 24: inspect, typing,
dataclasses and traceback loaded only where needed.

**Lesson.** A client cannot keep a channel unless the service says it keeps one: what the protocol
does not say, the client must not guess.

## 2026-12-28 — No shared program for the second user (mynos-8gdj)

**Symptom.** Python from pkgsrc, and every dynamic program, started for the first user and for
nobody else: `/lib/libc.mynos.2.so: no room in memory`, exit 127. Found by agent2's check of the
Python library between two machines with several users.

**Cause.** Each user but the first runs in a namespace, where /home/user is their own home. pagerd
maps a file for a program of another namespace only if the file's service lent it (map_lent). The
RAM disk's service lends nothing, so libmynos asks for its files by path, and `permit` refused any
path from another namespace. The libc is on the RAM disk. The loader says "no room" of any mmap that
fails.

**Fix.** A file of the RAM disk is mapped to read from any namespace, by the name where it is with
every link followed: it is everybody's to read and never changes. The rest is refused as before, and
a fence's check still comes after.

**Lesson.** The tests of the users ran static programs and bytecode only. What a user can start is
part of what a user has: `two.py` now starts a shared one for each.

## 2026-12-28 — A program that does not read its answer stops a whole link (mynos-r0g0.2)

**Symptom.** The new test for services offered from Linux asks 257 times at once and reads the last answer first: nothing
moved any more, then "nothing heard for 45 s: the link has fallen".

**Cause.** In MyNOS a send waits until its message is taken. The thread of ipcd's that reads a link gave each answer to its
program itself: at the first one that did not read, it stood there, and with it every other channel of the link. So it was since phase 1,
for imports, and for exports with a service that is busy; the new pings made of a slow service a fallen link.

**Repair.** Each channel has a line and a thread that gives what is in it, there only while there is something. Lines and calls have
a limit, and who is past it is told or closed.

**A cause that was not one.** With 230 calls the machine crawls. I took it for the threads: 300 idle ones, in a program made to see,
change nothing. Not understood, and written so (mynos-q0gq).

**Lesson.** Where a send can wait, who reads for many must not send.

## 2026-12-28 — The pairing's code, bound (mynos-cog0)

**What was wrong** is above ("six digits that prove nothing"). **What it is now**: commit, reveal, a code from the two
keys and two numbers. The rules are a module without I/O on each side (`Ipc_disc.pairing`, `mynos._pair.Pairing`), so that the tests can
play the one in the middle: a commit changed, a second one, a number that does not match, commits withheld, a machine on each side.

**Found by the tests with the published version.** One of before asks to pair once, with one datagram. If its person types first,
the new side's person comes after it, and waited for ever: now who asked and never bound itself is remembered.
What is written is the key that the person was asked about, and not the last one heard: between the
question and the yes another may come.

**In QEMU's user network** a datagram sent to a forwarded port from 127.0.0.1 has that very address for MyNOS, that
answers to itself: the test uses another address of the host's.

## 2026-12-28 — Done, and said not to be: the count of a line that is full (mynos-r0g0.2)

**Symptom.** Found by the next session reading, then by a test: 200 messages to a service busy with another call. The line fills at
64, ipcd closes the channel and says "0 taken"; when the service is free, the first one is given to it all the same: done 1, said 0. Who asked
may send it again.

**Cause.** The thread that feeds the service had taken the message out of the line and was waiting in connect. "Counted before
it is given" says nothing about a message that is given after the count was said.

**Fix.** `told`, set under the link's lock where the count is read, looked at under the same lock where a message is counted: after it, the message
is dropped. Not `closed`: a caller that closes has what it sent given still. And a service connected after the channel's end is freed
(it stayed connected, without a word, for ever). With a pause of 0.3 s between taking and counting and a service that is free: before, done 1, said 0 through a
user's helper, twice out of twice (by the bridge itself the channel was freed in time); now 0 and 0, in both ways.

**Lesson.** A number told to somebody ends something: what may still change it must look whether it was told.

## 2026-12-28 — A guide that the suite reads (mynos-r0g0.6)

**What.** `doc/guides/python.md` is read by its test, block by block: files put on the disk, commands typed at the console, Python's sessions run and compared, the
pairing done on both sides, a window drawn from the PC looked for on the screen by its colour, and moved by a click. Until now a guide's steps were written twice, on the
page and in a section of the suite, and only the second was checked.

**What it found on the first day.** Not defects, but five lines of mine that MyNOS does not say so: the words of an offer that waits, a refusal's name
without the machine, the program's name in Python's prompt. Nobody would have seen them by reading.

**Lesson.** The answers on a page are to be taken from a run, not from the code that prints them.

## 2026-12-28 — A no, and again at once: taken for the one in the middle (mynos-cog0)

**Symptom.** Looked for after a failure on AArch64 (which had another cause: below): both say no, both begin again, no code on either side.

**Cause.** A datagram of a's first attempt was still on its way (a slow machine takes a second to sign one). b's second attempt took it for a's
part and revealed its number; a's good commit came after it, and a commit that comes after the number is out ends the pairing, as
it must. The same when one begins again while the other is still asked about the first. Not a matter of slow machines: of people in a hurry.

**Fix.** A commit says also the hash that it answers; the number is revealed only to one that answers ours, made for this pairing. What is left over
answers a hash that is no more. No attempt is made by itself, which would have given the one in the middle more chances.

**Tests.** The two cases without machines, on both sides (they fail on the rules of before); two MyNOS, plain and with a second of delay for each datagram.

**Lesson.** A rule that ends everything at the first oddity needs that honest people make none: play them in a hurry too, not only the one in the middle.

## 2026-12-28 — The second time, nobody is told (mynos-cog0)

**Symptom.** AArch64, emulated, in the round: the first pairing is right, the second gives no code. i386 and x86-64 pass. With the defect above
corrected it failed still, twice out of twice: that one was real, and not this.

**Cause.** The console says "b asks to pair: here, ipc trust b" only the first time. The test waits for those words before it types on the
other side: 40 seconds on a fast machine, 120 on a slow one, and a pairing lasts 120. It was over when the other began. On the fast ones the words
were missing as well, and the test went on without saying so.

**Fix.** They are said for each time that somebody types `ipc trust` there, at most every ten seconds. The test wants them.

**Lesson.** The first explanation that fits, even proved possible, is not yet the cause: the failing run has to be made to say what it saw. And a wait
in a test that ends with nothing must say so.

## 2026-12-28 — A service of ale's, not found from another machine (mynos-65bf)

ipcd looked a name up when a channel was opened, by itself; whose the call is comes just after, and only a program of ale's finds the names that ale registered.
Now, with several users, a name not found is left to the first request, made by that user's program. For exports `read-only` the
rules are the service's description, which ipcd cannot ask for: such a line for a user's own name is refused, and says why.

## 2026-12-28 — tmpfs: a folder's work cost every file of /tmp (mynos-wkfo)

**Symptom.** In Wine's prefix, a listing of a folder of /tmp took 1.4 ms, and tmpfs was the busiest
process of a wineboot. A measure of tmpfs's own (`tools/bench-files.sh`, x86-64 under KVM) found it
for every program: with 10000 files elsewhere in /tmp, a listing of a folder of 20 files went from
62 us to 3.4 ms, a folder's stat from 18 us to 0.7 ms, mkdir and rmdir 1.7 ms, a pipe() 1.5 ms,
statvfs 1 ms. A file's stat, open and create did not change.

**Cause.** tmpfs keeps its files in one table by whole path, and found a folder's entries by
looking at every name: a listing, a folder's link count (each stat of a folder), rmdir and a
folder's rename. pipe() and the close of a memfd swept every file for the dead pipes; statvfs added
up every file, and the ticker asked for it ten times a second while anybody waited at a pipe.

**Fix.** Each folder has the names of its entries and how many are folders; a name is put and
dropped through one pair of functions that keep them. The sweep looks at the pipes and nameless
files only. statvfs's total is counted again only after a change, and the ticker asks for nothing
that counts. With 10000 files the cases cost what they cost with few; a rename costs some 2 us more
(about 10%), the index's upkeep, and the rest the same or less.

**Lesson.** A measure with few files hides what grows with the files: the bench has both.

## 2026-12-29 — A signal for a thread that had ended ran on another thread (mynos-m3mx.27)

**Symptom.** Once in the x86-64 suite, posix's flood to one thread failed: "the deepest 144752
bytes", its limit 64 KB. Never seen with KVM, nor in m3mx.13's stress: only under load, the suite's
emulated machines all at once.

**Diagnosis.** The depth was not handlers nested: 144752 bytes is the distance between two
threads' stacks. With the handler told to say on which thread it ran, six loaded boots, 30 floods
each: in 10 of 300 one handler had run on another thread, with SI_USER. With the senders calling
MYNOS_FAULTS_KILL themselves: no handler elsewhere, but one or two refusals in those floods, never
more than the three senders.

**Cause.** As the flood ended its target returned, and a sender's last pthread_kill found no such
thread: the kernel said MYNOS_ERR_INVALID, as for a process without signals by thread, and
pthread_kill sent the signal to the process instead, whose signal thread ran the handler. Under
load the window between the target's end and the senders' stop is wider.

**Fix.** MYNOS_FAULTS_KILL says MYNOS_ERR_BROKEN for a thread that is not there; pthread_kill says
ESRCH then, as Linux's tgkill, and keeps the process's signal for a kernel that cannot. posix: a
pthread_kill to a thread that has ended and is not joined runs no handler (it failed on the old
code at each run), and the flood fails if any handler runs off its target.

**Checks.** Six loaded boots, 60 floods each: 0 of 360 with a handler elsewhere (10 of 300 before).
Three 300 s thsig runs with KVM, some 32 million sends each, 372-391 of them to threads gone: all
checks passed; ten posix runs: all passed. The posix boot alone without KVM: 128 s before, 128-130
after (the new check's two sleeps). In the suite it took 181 s, and the 180 s limit cut
/home/user's run short twice, alone, links and secrets with it: 300 s now (276 s taken in
the next suite, load 52 on 16 processors). That suite's other failures: posix's "goes on after
SIGCONT" (50 ms for the continued process's thread, at that load), spawn's own 200 s limit, and
pyoffer and users' calls, as before. i386 and AArch64 build.

**Lesson.** A fallback for "the kernel cannot" must not catch "the thread is gone": one error code
for two reasons let the second take the first's way.

## 2026-12-29 — Wine read through a NULL inside a system call: if_nameindex had no list (mynos-m3mx.22)

**Symptom.** In every Wine run, one thread's system call ended in an access violation (Wine's
handle_syscall_fault, at 0x41118733, a read): Wine made it the call's error, and the output went on.

**Diagnosis.** In Wine's report the address is the instruction's, info[1] (0) the address read: a
NULL read in the Unix half. dladdr in the handler (a patched ntdll.so, for this only): nsiproxy.so,
update_if_table+0x13, right after `call if_nameindex`: `mov (%rax),%ebx`, rax 0.

**Cause.** musl's if_nameindex and getifaddrs ask Linux's netlink, and libmynos's socket takes
AF_INET only: NULL. POSIX allows it (ENOBUFS), Linux never says it, and Wine does not look.

**Fix.** if_nameindex, if_freenameindex, if_nametoindex, if_indextoname, getifaddrs and freeifaddrs
in libmynos, from netd's list (the one of the SIOCGIF ioctls, mynos-7wqy.16), numbered as
SIOCGIFINDEX; getifaddrs as Linux's, each interface's AF_PACKET entry, then the AF_INET ones. No
netd (no network card): no interfaces, an empty list. musl's objects drop out of the shared libc
by themselves (build-libc.sh leaves out those that define one of ours).

**Checks.** sockets (lane e, with netd): lo and eth0 numbered from 1, if_nametoindex as
SIOCGIFINDEX, back by if_indextoname, ENODEV for an unknown name, getifaddrs with eth0's
10.0.2.15, its MAC entry and lo; posix (no netd): an empty list, getifaddrs 0. On the old libmynos
these fail (sockets 5, posix 2 of 3), with the change lanes a and e pass (89 ok); the x86-64 suite:
pyoffer, users' lock, spawn's limit and sh's job control only, as before. Wine's cmd /c echo: no
fault in a call. wineboot (KVM, 4 processors, alternating, 3 each): 33.9-36.4 s before, 31.7-34.2
after. i386 and AArch64 build.

## 2026-12-29 — Tab did not complete python3.13 (mynos-mfyx)

- **Symptom:** with python313 installed from pkgsrc, `python<Tab>` in
  MyNOS's terminal completed nothing; `python3.13` typed whole ran.
- **Cause:** sh's list of commands for completion took from PATH only
  `NAME.byte`, `NAME.opt` and names without a dot, so that the RAM disk's
  data files would not be offered. pkgsrc's programs carry their version
  in their name (python3.13, pydoc3.13, idle3.13).
- **Fix:** every file of PATH that `is_command` recognizes (ELF, OCaml
  bytecode, a script with `#!`) is offered by its whole name; data files
  are still left out by that test, not by their name.
- **Checked:** lane e, the seventh boot: hello.byte copied as
  `/home/user/dot/hello3.13`, `/home/user/dot` put in PATH, `hello3<Tab>`
  completes and runs it.
- **Lesson:** a test on a file's name stood in for a test on its content
  that already existed; when Unix programs arrive, names with dots are
  ordinary.

## 2026-12-29 — gcc in MyNOX: 0.7 s for a file of one line (mynos-7wqy.49)

- **Symptom:** GCC 14.2 built for MyNOS ran in MyNOX at once, C++ too, but
  `gcc -c` of one line took 0.7 s (Linux: some 10 ms), and GNU hello's
  configure did not end in a minute.
- **Diagnosis:** `cc1` alone 0.55 s from the ext2 disk, 0.16 from `/tmp`,
  static 0.32 and 0.06; `mapcat -s`: 137,564 pages given for 25 starts of the compiler,
  1893 in memory of 2048.
- **Cause:** pagerd's budget, 2048 pages on any machine: 8 MB. `cc1` (39 MB)
  touches more, so each start took back the pages of the one before and read
  the disk again.
- **Fix:** the budget is an eighth of the memory free when pagerd starts,
  from 8 to 256 MB. `gcc -c`: 0.05 s; `g++ -c` of iostream 1.1 to 0.25 s.
- **Lesson:** a cache's size chosen when programs were small is a limit
  nobody sees; its own counters say it at once.

## 2026-12-29 — make -j waited for ever: pselect without its mask (mynos-7wqy.49)

- **Symptom:** `make -j4` in MyNOX never ended, its first jobs done; one
  processor or four.
- **Diagnosis:** six rules of `echo` are enough. GNU make blocks SIGCHLD and
  waits for a job's token in `pselect`, whose mask lets it in.
- **Cause:** libmynos's `ppoll`, `pselect` and `epoll_pwait` ignored the mask
  ("no signals are delivered", true when it was written): SIGCHLD stayed
  blocked, and nothing else would come.
- **Fix:** they put the mask, and give the old one back; how many handlers
  have run is read before the mask is put, so a signal that was waiting ends
  the wait with EINTR too. `epoll_wait` keeps that count across its polls:
  a handler that ran between two of them was missed.
- **Checked:** tests/posix (`masked_waits`, the three calls); lane c's
  `mynox-makej-42`.
- **Lesson:** an argument ignored with a comment is right until what the
  comment says changes: grep `(void)` when a feature arrives.

## 2026-12-29 — After 100,000 files opened, a disk's files were pipes (mynos-0ikw)

- **Symptom:** pkgsrc's bootstrap in MyNOX, some minutes in: no shared
  program on the ext2 disk started any more ("gcc: cut short", ld-mynos's),
  while a copy of the same file in `/tmp` did. The files were whole.
- **Diagnosis:** a program of ten lines: on ext2 `read` worked, `pread` gave
  ESPIPE and `fstat` a size of 0; on tmpfs all was well.
- **Cause:** ext2fs and fatfs numbered the files opened without end, and from
  `Fs.pipe_fd`, 100,000, libmynos takes a number for a pipe's. tmpfs, whose
  the pipes are, goes round at 8192. A machine up for long enough met it too.
- **Fix:** the numbers go round below `pipe_fd`, those in use passed over.
  They begin 200 below the end: each boot goes round in its first minute, so
  the path is always tried. tests/posix opens a file 400 times and seeks.
- **Lesson:** a number that carries a meaning (this one a kind) has a range,
  and every service that gives such numbers must keep to it. What only a
  long day reaches should be made to happen at each start.

## 2026-12-29 — An empty path was the current directory: rmdir("") removed it (mynos-ge0l)

- **Symptom:** Perl's own tests in MyNOX stopped, a folder of theirs gone:
  `File::Path`'s `remove_tree('')` had removed the one it ran in, 11 files.
- **Diagnosis:** ten calls with `""`: on Linux ENOENT each; on MyNOS `stat`,
  `opendir`, `chdir`, `rmdir` and the others took it for the current folder.
- **Cause:** libmynos's `absolute` joined every path that does not begin with
  "/" to the current directory, an empty one too.
- **Fix:** `absolute` answers ENOENT, for every call that has a path;
  `AT_EMPTY_PATH`, the descriptor's own, is as before. tests/posix, `empty_path`.
- **Lesson:** a program's empty variable is ordinary; what the system makes
  of "nothing" must be an error, above all where it deletes.

## 2026-12-29 — A package's commands, from MyNOS's sh only (mynos-7wqy.49)

- **Symptom:** gcc as a native package: `gcc` "not found" in MyNOX's shell and
  from `make`, though `/usr/local/bin/gcc` was there.
- **Cause, two:** a native package's command is a script `#!!PROGRAM ARGS`,
  which only MyNOS's sh knew: libmynos took `!/usr/local/...` for the
  interpreter. And pkg wrote programs and commands without their x, which
  BusyBox's ash looks at where the disk has modes (ext2).
- **Fix:** `__mynos_command` (execve, posix_spawn) runs `#!!` as sh does; pkg
  gives its x to what is run. tests/posix; the suite's `x-bits`.
- **Also:** `gcc -static` apart, a `specs` file made the i386's gcc fail at
  each link ("unrecognised emulation mode"): with one, gcc skips the settings
  it makes as it starts. The loader's name is in gcc itself now.

## 2026-12-29 — 256 at most in poll, epoll, select and a process's file mappings (mynos-m3mx.20)

- **Symptom:** none broke a run yet, but Wine went past all four. wineserver
  keeps every client's pipe in one epoll and polls them; a Wine process
  filled libmynos's table of mappings through pagerd (256) three times in
  wineboot, and then read its DLLs in instead of mapping them.
- **Cause:** fixed arrays of 256 on the stack (poll's sockets part, epoll's
  wait, select's descriptors set) and in libmynos (`PAGER_MAPS`). The
  mappings also leaked: Wine gives a DLL's view back with an anonymous
  `PROT_NONE` `MAP_FIXED` mmap over it, not with munmap, and that path only
  noted the range changed; the entry stayed, and pagerd kept the region and
  its pages until the program ended. A file `MAP_FIXED` over another left
  the one under it the same way.
- **Fix:** poll and epoll on the stack up to 256, on the heap past it, up to
  `FD_MAX` (1024, as `RLIMIT_NOFILE`); select up to `FD_SETSIZE`.
  `PAGER_MAPS` 1024, looked at up to the highest entry taken (a program with
  a few mappings reads a page of the table, not all of it). A `MAP_FIXED`,
  anonymous or of a file, gives up the mappings wholly under it as munmap
  does, pagerd's regions too. Merged with Cesare's ppoll/pselect/epoll_pwait
  masks (mynos-7wqy.49): the inner functions take his `run`.
- **Checked:** tests/posix, once a boot on /tmp: poll, epoll and select of
  300 descriptors (an empty pipe's ends, each a number 149 times, and one
  pipe with a byte); a file's view given up by an anonymous `MAP_FIXED` 300
  times, one replaced by another 300 times, 300 mappings at once. With the
  old libmynos all six fail (the views refused at 256 and 255), with the
  change they pass. Wine's cmd: no fault in a call. The posix boot alone,
  alternating: 139 and 139 s with next's libmynos, 145 and 137 s with the
  change; 12 restarts each, every boot at the shell, none not asked for.
- **Its cost:** wineboot (KVM, 4 processors, alternating) 33.0 and 33.3 s
  with next's libmynos, 36.8 and 36.8 s with the change. Before, a Wine
  process's table filled at 256 and Wine read its DLLs in; now they stay
  mapped through pagerd, whose pages come one fault at a time. Taken as
  it is (the owner, 2026-12-29); pagerd taking more than a page a fault
  would be the way to win it back.
- **The checks' cost:** written first with 150 pipes and 1,600 mmaps, twice
  a boot, they added 21 to 25 s to the posix boot (152-158 s, without them
  131-133 s, no KVM), and in the suite the boot passed its 300 s. Timed
  inside: the pipes 5.7 s, the mmaps 4.2 s, poll of 300 74 ms. As they are
  now, the boot takes 133 s with them, 131 s without.
- **Seen on the way:** in suites on a host shared with others (up to 32 of
  their QEMUs, load up to 89) the posix boot runs out at 300 s with next's
  libmynos as well; dyn's 60 s, thsig's stall check, ipcagents' board after
  A's agent fell and fsdirect's typed commands failed there and passed in
  the other runs, with the old libmynos and the new. Measured against the
  old libmynos in the same conditions before blaming the change.
- **Lesson:** a check that makes many of something costs what making each
  costs on an emulated machine: time it inside before adding it to a boot
  with a limit.

## 2026-12-29 — tmpfs kept its files' doubling room after they were written

- **Symptom:** with Wine's prefix in /tmp (about 320 MB of files), tmpfs
  held 427 MB of storage and 456-462 MB resident.
- **Cause:** a file is one buffer that doubles as it grows; nothing gave
  the room back when writing stopped, so a file just past a power of two
  kept almost twice its size.
- **Fix:** when a file open for writing is closed, its buffer is cut to its
  size and an eighth (room for an append), if that frees more than a page.
- **Measured:** Wine's wineboot with the prefix in /tmp, 3 each, alternating:
  storage 427 to 353-360 MB, the heap's live data 429 to 355-361 MB, its
  peak 827-850 to 731-742 MB, resident after the bench 456-462 to 384-391
  MB; wineboot 36.3-37.3 s before, 34.6-37.0 s after. tmpfs's own
  bench-files (two each, alternating): the same within their spread. The
  peak left comes from the copies made while a file doubles; storing a file
  in pieces would take it away.

## 2026-12-29 — pkgsrc builds inside MyNOX: Perl, Python, Emacs (mynos-7wqy.51)

What stopped it, after gcc (mynos-7wqy.49), and what it took:

- pkgsrc did not know where MyNOX's tools are, nor MyNOS's name:
  `tools.MyNOS.mk`, `config.guess`, Linux's makefiles as MyNOS's too (NetBSD's
  want `tsort -q`, and gave an empty library).
- A gcc inside `/usr/local` is a package of pkgsrc's to it: it began building
  gcc 6. The same compiler by other names, from a folder outside.
- A chain of packages filled `/tmp`, which is memory, and db4 failed with "I/O
  error": the work folders are on the disk.
- SQLite's configure is autosetup's, with a `config.guess` of its own: told the
  system. (The first try, pkgsrc's CONFIG_GUESS_OVERRIDE, does nothing there.)
- Python: `ac_sys_system=Linux` was enough when cross-building; natively
  configure asks `uname` and writes over it, unless `MACHDEP` is given. Its
  modules were linked by a bare `ld`.
- Python again, 127 from the program just built: it looks for its libpython
  with `LD_LIBRARY_PATH`, which `ld-mynos` ignores. pkgsrc's wrappers drop
  `-Wl,-rpath,$ORIGIN` and `-Wl,-R$ORIGIN`, a path that is not absolute; they
  let `-Wl,--rpath=$ORIGIN` pass.
- Emacs was built and not installed: its games want a user games and a set-gid
  program. With root as that user pkg_delete proposed to remove root; so no
  games group at all on MyNOS.
- CMake looked for libraries nowhere, `/usr/local/lib` neither: it knows no
  system MyNOS. A platform of that name, which is Linux's, was not enough: its
  own sources ask the compiler (`__linux__`), its CMakeLists.txt the name
  ("Linux"), and a part was used and not compiled. Here it says Linux
  (`localpatches.sh`), as Python does.
- Emacs with X fell at its start, `--version` too: it had found libexecinfo,
  installed for CMake, and tries its `backtrace` first of all; that one follows
  frame pointers, which gcc -O2 does not keep. Told that there is none; and it
  was a library its package did not say it needs.
- **Lesson:** a cross build answers for the target, a native one asks it: what
  was told to one must be told to the other in another way.

## 2026-12-29 — A click in full screen landed at a quarter of its place

- **Symptom:** on next, tests/viewer's click in full screen and, in the users'
  tests, everything clicked in the second user's session (Switch user, Shut
  down, the video) failed; the ordinary desktop was right.
- **Cause:** the window's zoom went from whole factors to quarters
  (mynos-69ff.4), and `full_geometry` with it: 4 now means none.
  `pointer_move`'s own branch for the full screen still divided by it. The
  name (`int k`) and the type were the same, so nothing complained.
- **Fix:** `ZD(x - fox, q)`, as `mouse_tell`. The fit to the whole screen also
  takes a whole factor past 4x again, as before the quarters.
- **Lesson:** when a value changes its unit, change the name of the function
  or its type too: the compiler then finds the callers left behind. And a
  change to displayd wants lanes c and l, not only a look at the desktop.


## 2026-12-29 — A server at 127.0.0.1, reached from the network (mynos-v4my)

- **Symptom:** none seen: read in libmynos's `bind` while looking at Perl's
  socket tests, then tried: a server bound to 127.0.0.1:7777 answered a
  connection from another machine (10.0.2.2).
- **Cause:** net/1's `listen` and `udp_bind` take a port and no address;
  libmynos kept the port and dropped the address, and netd listened at all.
- **Fix:** net/1's `listen_at` and `udp_bind_at` (27, 28) take the address, one
  of the machine's; `bind` sends it, refuses one that is not ours
  (EADDRNOTAVAIL), and `getsockname` says it. netd refuses a port listened on
  already at that address or at all of them: lwIP allows both and gives the
  connections to the narrower, so a program could have taken another's.
- **Checked:** tests/net/forksock's `bound`; from outside, by hand.
- **Lesson:** an argument that cannot be passed on must be an error, not
  forgotten: this one was somebody's only door lock.

## 2026-12-29 — A library loaded, another thread's memory gone (mynos-94i8)

- **Symptom:** Perl's op/threads.t crashed now and then; ten threads that each
  `require IO` crashed 17 times in 25, at addresses of their own heap.
- **Not it:** the threads' stacks (128 KB with musl): with 2 MB the same.
- **Diagnosis:** a SIGSEGV handler that names the place: malloc's memory, in
  several threads at once, while one was in `dlopen`.
- **Cause:** `mmap` of a file with MAP_FIXED, each segment of a library,
  unmapped the range and then asked pagerd for it: between the two the kernel
  gave it to another thread's `mmap`. Also two threads mapping files at once
  took the same place in `pmaps`.
- **Fix:** the range is made reserved in one call of the kernel's, so it is
  never free, and a region of the pager's takes a range that is all reserved.
  The places in `pmaps` are taken by compare-and-swap. 0 crashes in 50.
- **Checked:** tests/dyn's `fixed_race`: four threads use their memory while a
  file is mapped 400 times in one place, four seconds at most. (400 took over
  four minutes on the i386's one processor and looked like a deadlock: each
  message to pagerd waits for the four busy threads' turns, 0.7 s a mapping.)
- **Lesson:** "unmap, then map there" is two steps for the other threads too.

## 2026-12-29 — What Perl's own tests said of libmynos (mynos-7wqy.51)

Perl 5.44 built in MyNOX by pkgsrc, its suite run there: 2934 files, 1.3
million checks, 18 minutes. Besides the two above and mynos-ge0l, fixed:

- `dirfd` was musl's, on a DIR of ours: a number out of our structure. `perl
  -i` failed ("Bad file descriptor"). Ours opens the folder when asked.
- `accept` passed over a client that had connected, written and ended: the
  server waited for ever. It is a connection, its bytes there (tmpfs keeps a
  gone program's named pipes five seconds).
- `ftruncate` of a file opened to append: EINVAL. `listen` with port 0:
  EINVAL, now a free port of 49152 to 65535. An orphan's `getppid` 0, now 1.
  Socket options taken and not said back; SO_DOMAIN, SO_PROTOCOL,
  SO_ACCEPTCONN.
- `clock_getres` was musl's, a call the kernel has not: Python's `asyncio` did
  not start (mynos-7wqy.54). A millisecond, the kernel's tick.
- An orphan's parent being 1, tests/dyn's `orphan`, which waited for 0, took
  its whole limit, ten seconds more, and passed: seen only by comparing times.
- **Lesson:** a big program's own suite is a test suite for the system: it
  asks what nobody here thought to.

## 2026-12-29 — "No such call" where a program expects "not here" (mynos-7wqy.55, .54)

- **Symptom:** pkgsrc's setuptools did not install in MyNOX: "Function not
  implemented" on a file that was there. Then, the same: Python's
  `shutil.copy2`, any copy of a file with its times, the published python313's
  too. And `asyncio` could not read what a child process writes: "Not a tty".
- **Cause:** `listxattr` was musl's, a call the kernel has not: ENOSYS. Python,
  as other programs, passes over ENOTSUP, no attributes on this file system,
  and takes the rest for a failure. `ioctl(FIONBIO)`, by which Python makes a
  descriptor not wait, was known on sockets only.
- **Fix:** the twelve calls of extended attributes in libmynos: ENOTSUP for a
  file that is there, its own error for one that is not. FIONBIO on any
  descriptor is `fcntl`'s O_NONBLOCK. tests/posix.
- **Lesson:** a call that is missing is an interface too: programs have a way
  round "not supported here", seldom round "no such call". python-check.py had
  tried a dozen modules and copied no file.

## 2026-12-29 — A close made by number closed nothing (mynos-7wqy.56)

- **Symptom:** CMake, built inside MyNOX, stopped for ever at the first program
  it started; the program had run and ended.
- **Diagnosis:** a C program that waits for a child as libuv does was well in
  every variant. libuv itself was not: its calls written down one by one, by
  functions of the same names in the program, had a `pipe2` and no `close`. It
  waits for the end of a pipe that it still holds open itself.
- **Cause:** libuv closes with `syscall(SYS_close, fd)`. The descriptors are
  libmynos's; the kernel, asked directly, knows none and says so, and libuv
  does not look.
- **Fix:** `syscall` is libmynos's: the calls about descriptors and files go to
  its own functions, the rest to the kernel. tests/posix.
- **Lesson:** where the library is the system, every door to the kernel is
  part of the library.

## 2026-12-29 — posix_fadvise and posix_fallocate answered ENOSYS (mynos-m3mx.6)

- **Symptom:** tools/posix-gaps.py, crossed with what Wine's Unix files
  import: wineserver's posix_fadvise (each file it maps) and ntdll's
  posix_fallocate (SetFileValidData) were musl's, which make Linux's calls;
  MyNOS's kernel has neither, so ENOSYS.
- **Fix:** both in libmynos (linux.c), and Linux's fallocate for mode 0 (its
  other modes EOPNOTSUPP, as a file system without them). posix_fadvise makes
  Linux's checks (EBADF, ESPIPE, EINVAL) and takes the advice as none.
  posix_fallocate is glibc's own emulation, for file systems without the call:
  inside the file one byte of each block read and a zero written over a zero
  (ext2's holes get their blocks), zeros written past its end. Both return the
  error and leave errno.
- **Checked:** tests/posix's six new checks fail with next's libmynos (/tmp and
  FAT), pass with the new one there and on ext2, whose e2fsck afterwards finds
  only the blocks and counts it always does. Wine's `cmd /c echo`: 0 faults;
  the kernel's report of calls it has not is call 203 alone now
  (sched_setaffinity), the xattr calls and clock_getres being libmynos's since
  this morning. i386 and AArch64 built.
- **Left as ENOSYS, on purpose:** sched_setaffinity (the scheduler pins no
  thread; wineserver passes over the failure at a thread's start, only
  SetThreadAffinityMask reports it), sched_getcpu, membarrier and userfaultfd
  (Wine has its ways without each), ptrace and process_vm_readv (another
  process's memory: a design of its own).
- **Lesson:** cross the gaps list with the program's imports, after a pull:
  the xattr calls and clock_getres, on .6's list, had been answered by another
  session the same day.

## 2026-12-30 — On one processor a request waited for everyone who computes (mynos-5c35)

- **Symptom:** on the i386, or on x86-64 with one processor, everything that
  asks a service slows down a great deal while other threads compute: with
  four of them a `stat` on /tmp took 98 ms, a file mapped at a fixed address
  590 ms.
- **Diagnosis:** `tests/bench/turns` (new) times a request, a mapping, a pipe
  and a fault beside 0 to 4 threads that only compute: some 12 ms more for
  each thread and each hop of a message, that is the 10 ms quantum.
- **Cause:** `readyQueueInsert` keeps a message's receiver to run next on its
  sender's processor (mynos-ccl7), but only if there were several processors.
  On one it went to the end of the ready queue, behind each busy thread, and
  the answer did the same.
- **Fix:** the condition `ncpus > 1` taken out. A request 2.9 ms, a mapping
  7.8; the busy threads keep 91% or more; the idle machine as before.
- **Left:** pipes (305 to 47 ms only: one thread can be next, and tmpfs wakes
  two) and faults (the kernel's message to pagerd is no `sync_wake`).
- **Lesson:** ccl7 was measured on an idle machine, where one processor needed
  nothing. A scheduler's change is measured beside busy threads too.

## 2026-12-30 — pkgsrc's steps, followed from an empty disk, stopped at the bootstrap (mynos-7wqy.51)

- **Symptom:** the guide's section 9 done again to the letter on a new ext2
  disk: `sudo` denied; then, 156 s into the bootstrap, "Build dependency
  gcc14>=14.2.0: NOT found" and "Circular dependency detected".
- **Cause:** a new system's user has no password, and sudo wants one. And the
  bootstrap puts `$prefix/bin` first in PATH: with `CC=gcc` it finds
  `/usr/local/bin/gcc`, pkg's command, and a compiler under `/usr/local` is
  one of pkgsrc's own packages to it, to be built with another. The first time
  `/usr/local/bin` had been emptied by the script that ran it, a step nobody
  had written down.
- **Fix:** `user password` first, and `CC=/home/user/cc/gcc`, the whole path,
  in the guide and in `native-tree.sh`.
- **Result:** the rest went through without a stop, the sources downloaded
  from inside MyNOX: Perl, `emacs30`, `emacs30-nox11`, 92 packages in 2 hours
  50. The 18 published ones have the same files, dependencies (libxcb was
  built with an older Python) and libraries. The binaries differ, all of them
  having now an `.eh_frame_hdr` that the first build's had not, and so do the
  files that hold the build's date. C++ exceptions through the published lerc
  were tried, since that section is for them: they work as in the new one, so
  nothing is published again.
- **Lesson:** a recipe is what a new disk can follow, not what was typed on
  the day: the workarounds of the first time are in one's scripts, and only
  doing it again finds them.

## 2026-12-30 — Doom, VICE and a Prolog from pkgsrc (mynos-6m7x)

- **ROMs that were not called so.** VICE's recipe without `*.bin` still had
  six ROM images in the package: `C128/kernalfi`, `kernalfr`, `kernalit`,
  `kernalno`, `PET/chargen.de`, `SCPU64/scpu64`. Found by listing the data
  files that are not text; the finished package is checked by looking for the
  contents of each of the 104 images in all its files. **Lesson:** what must
  not be in a package is looked for by its contents, not by its name.
- **A trial that proved nothing, twice.** VICE "without ROMs" started: it
  looks in the current folder too, and mine were there; then again, for
  MyNOS's `mv` takes two names, and had refused to move them.
- **The build machine's tools in the packages' scripts.** Installed by
  MyNOX's pkg, packages said `/t/pkg/bin/nawk: not found` (cross-built) or
  `/usr/local/bin/nbsed` (built inside), and OpenSSL's `openssl.cnf` was not
  put in its place. pkgsrc writes into `+INSTALL` the tools it was built with:
  `FILES_SUBST`, first in mk.conf, names MyNOX's. The packages published
  before have it still, until they are built again.
- **SWI-Prolog's program found its library while it was built and not once
  installed:** `CMAKE_EXE_LINKER_FLAGS` takes the place of `LDFLAGS`, where the
  prefix's rpath was. Both are said now. `$ORIGIN` goes through make, the
  shell, CMake and the shell again: `\\\$$ORIGIN`.
- **Two builds of one package at once** in one work folder (a script killed
  goes on with its next line when only its child is) looked like a build that
  went backwards, 70% then 23%.
- **MyNOX under X:** Doom ran and was not seen: displayd gives the whole
  screen to one window, X's. `fullscreen` runs such a program from the
  console, with no X.

## 2026-12-30 — A futex between processes (mynos-7wqy.54)

- **Symptom:** Python's `multiprocessing.Pool`: "Read-only file system" (musl's
  `sem_open` in /dev/shm); past that, workers asleep for ever.
- **Cause:** a waiter was known by (process, address), and a wake looked only
  among its own process's.
- **Fix, as the next session's review made it:** a wait without FUTEX_PRIVATE
  on a page present and shared (PF_SHARED) keeps also the word's place in the
  machine's memory, and such a wake matches either. The first draft had three
  faults, seen by reading, before a line was written:
  - the place kept for private pages too: after a fork parent and child have
    one copy, and the child's wake would take the parent's thread, its own left
    asleep;
  - the wrong call of the pager's: `evict` is for a process's own pages, a
    shared file's go by `revoke`, once for each process; whoever waits there is
    woken at each, and looks again;
  - a waiter whose process unmapped the page since: its entry is read again
    when it is found by place.
- **The tests fail when the fix is broken.** Two kernels spoiled on purpose
  (nobody woken at a revoke; the place kept for private pages): the second
  passed at first, for the third point covered it when the parent had written.
  The case where nobody has written yet was missing, and was added.
- **Measured, it was slower:** a wake with no waiter went from 170 to 355 ns,
  the 256 entries looked at one by one with a longer test. With the last used
  entry known, 75.
- **A measure that measured nothing:** "wake, shared, 50 ns" was a page never
  touched, which the kernel refused at once.

## 2026-12-30 — MyNOX on the i386 and AArch64 (mynos-7wqy.50)

- **A RAM disk of 617 MB.** The i386's image stopped at "RAM disk too large,
  not mapped"; x86-64's is 47 MB. `createDisk` gives the names of one file one
  copy of its contents, by `stat`'s inode. Built for the i386 with 32-bit
  offsets, `stat` refuses a file whose inode's number is larger (EOVERFLOW),
  and the function took a refusal for "another file": BusyBox some 400 times.
  With `_FILE_OFFSET_BITS=64`, 35 MB. **Lesson:** it depends on the disk one
  builds on: a new checkout on a large file system, not the PC's.
- **tcc could not link with libmynos.** gcc compiles a thread's variable
  through the GOT (initial exec), and tcc's linker has not those relocations
  for the i386 (R_386_TLS_IE, GOTIE) nor AArch64 (TLSIE_ADR_GOTTPREL_PAGE21,
  LD64_GOTTPREL_LO12_NC; TLSLE_ADD_TPREL_LO12_NC missed too): "Unknown
  relocation type for got". In a static program the offset is known: the load
  is made the load of a constant, as GNU ld does (`ports/tcc/patches`). And
  gcc's own functions (AArch64's atomic operations out of line, the i386's
  64-bit divisions) come from its libgcc.a, now in tcc's libc.a there.
- **Another machine's `ar` makes an archive without an index**, and the link
  fails far from there: `ports/target.sh` says TARGET_AR, TARGET_RANLIB and
  TARGET_LD.

## 2026-12-30 — What Perl's own tests found in libmynos (mynos-7wqy.52)

Perl 5.44 built inside MyNOX, its suite whole: 2934 files, 1,390,956 checks
in 12 minutes; 28 files with failures and two that never ended.

- **Each getservbyname closed a file of the program's.** *Symptom:* seven test
  files ended half way, "Bad file descriptor", all after a name of a service.
  *Diagnosis:* a program with 20 descriptors open that calls each function of
  that kind and looks which are left: 5 gone. *Cause:* musl opens
  /etc/services for itself (`__fopen_rb_ca`) with Linux's open call, which in
  this kernel opens the boot's bytecode whatever the name, and answers 5; the
  FILE is then closed with `close`, libmynos's, where 5 is another file.
  *Fix:* libmynos's own `__fopen_rb_ca`. *Lesson:* a function of musl's that
  makes a system call itself and shares a number with ours is wrong twice, and
  the second time far from it.
- **Ports nobody was told.** A datagram socket bound to port 0 said "0" when
  asked its name, and nobody could answer it; one that had connected had no
  port at all until it sent; the client's of a connection said 0. netd has a
  new request, `local`.
- **Folders:** `chdir` through a link kept the link's name (`..` went up from
  the link); `getcwd` in a folder removed answered its old name.
- **/dev/tty** was descriptor 0 even when that is no terminal: now whichever
  of 0, 1, 2 is one, else ENXIO.
- **Small ones:** `fopen` left ENOTTY in errno; a script run as `./x` had an
  absolute $0; a signal sent to oneself said user 0.
- **Left:** a signal does not interrupt `waitpid` nor a socket's wait
  (mynos-7wqy.58): Perl's `alarm` around `system` waits the whole time.
- **A mistake of mine:** the results of the files under `../` were written to
  names that begin with a dot, and I looked for a full disk.

## 2026-12-30 — waitpid and a socket's receive, ended by a handler (mynos-7wqy.58)

- **Symptom:** Perl's op/alarm.t: "waited 6 secs for 3-sec alarm", around
  `system`; two of its network files never ended.
- **Diagnosis:** a C program that sets `alarm(1)` with a handler and waits in
  each call in turn: the handler runs after one second, waitpid returns after
  three, with the child; recvfrom never.
- **Cause:** known and written in doc/decisions/signals.md: the handler is
  the signal thread's there, and the wait is the kernel's, or netd's.
- **Fix:** no kernel change, which the issue had asked for: libmynos has
  already a wait that handlers end (`pause`'s), and the kernel already says
  when a child ends (SIGCHLD). waitpid is the two together; sockets wait in
  `poll`, which had it.
- **Lesson:** before asking the kernel for a way to end a wait, look whether
  what one waits for is told some other way too.
- **And a correction that was worse than its fault** (the same day): a
  script's path as its caller wrote it was put in place afterwards, by
  looking for it among the arguments. It could find the caller's own
  argument instead, changed it, and in its second form freed it: `/bin/sh
  /bin/sh` ended the program (general protection in free). Found by the next
  session's review, twice, by reading. Now it is written where the arguments
  are made. *Lesson:* do not look for a thing by its value when the place
  that made it knows where it is.

## 2026-12-30 — Wine's windows gone: CLOCK_REALTIME_COARSE was time since boot (mynos-m3mx.30)

- **Symptom:** `ports/wine/check-x11.sh` on next: no notepad window, "no driver
  could be loaded ... The explorer process failed to start", on FAT and on
  ext2 alike.
- **Bisected** (one build and check each, aleforce2): 16f4f6d6 (where it was
  written), c2e4f6c8 (mynos-m3mx.20), 865167af: windows; 57dd5429, the merge
  of net-threads: none. That merge with b1783ad6 undone: windows; with only its
  fileio.c, or only its socket.c, undone: none.
- **Cause:** the kernel's time_now added the wall clock's offset for
  CLOCK_REALTIME only; CLOCK_REALTIME_COARSE, _ALARM and TAI fell to "any
  other id", the time since boot: 1970. Nobody asked for them until libmynos's
  clock_getres (b1783ad6, for Python's asyncio) said 1 ms for clocks 0 to 7:
  Wine's NtQuerySystemTime then takes CLOCK_REALTIME_COARSE, Windows' system
  time is 56 years behind, rpcss stops in its start (Wine's trace ends there,
  nothing on the console), explorer finds no `\\.\pipe\lrpc\irpcss` and ends.
- **Fix:** those three ids are the wall clock in time_now (kernel/time.c).
  clock_getres is right and stays.
- **Checked:** a new check in tests/posix (each of them within a second of
  CLOCK_REALTIME, MONOTONIC_COARSE not) fails with next's kernel, passes with
  the fix; posix's lane a 47 of 47; Wine on an ext2 disk, the prefix in
  /home/user/.wine: notepad's window again, no error; i386 and AArch64 built.
- **Lesson:** a call answered for the first time can wake a fault that sat in
  what it leads programs to next; Wine's window check belongs to the round
  after changes in libmynos or the kernel's clocks, not only after Wine's.

## 2026-12-30 — Wine from pkgsrc (mynos-m3mx.8)

- **What:** `ports/pkgsrc/pkgs/emulators/wine-mynos`, Wine 11.0 as a pkgsrc
  package of MyNOS's own; pkgsrc's `emulators/wine` is 9.0, builds its
  Windows half with the host's compiler and cannot cross-build. The build
  is `ports/wine`'s in pkgsrc's form (doc/decisions/wine.md, "From
  pkgsrc"). Its dependencies are pkgsrc's libX11, libXext, libXrender and
  freetype2, so `pkg install wine` brings them; the X server stays
  MyNOS's package.
- **Checked:** `PKGSRC=DIR ports/wine/check-x11.sh` (new): the build's 18
  archives a repository on an ext2 disk, `pkg install wine` at the console
  (0), then the session: `wineboot` made `/home/user/.wine`, notepad's
  window took the keys. The same 928 files as `ports/wine`'s stage.
- **Two of pkgsrc's ways met in a cross build** (doc/guides/pkgsrc.md's
  table): the tool `flex` wants flex's library for MyNOS too (it does not
  cross-build): a `TOOL_DEPENDS` instead; llvm-mingw's tools run `clang`
  and got pkgsrc's wrapper, MyNOS's gcc: the wrappers named clang removed.
- **And the check:** Wine's Mono and Gecko off (`WINEDLLOVERRIDES`): their
  dialog had taken the keys meant for notepad (mynos-m3mx.30's run);
  notepad was up within 90 s.

## 2026-12-30 — Wine's X extensions (mynos-m3mx.25)

- **What:** `emulators/wine-mynos` builds with pkgsrc's libXrandr, libXi,
  libXcursor and libXfixes (its dependencies now), the extensions Xmynos
  already answers: display modes, XInput 2's pointer events, colour
  cursors, clipboard owner changes. The build stops if configure misses
  one. Xmynos unchanged. XF86VidMode, Xinerama and Xcomposite left out:
  doc/decisions/wine.md, "X's extensions".
- **Checked:** `check-x11.sh` now prints the extensions Wine reports
  (its traces). Old package: "XRandR support not compiled in"; new:
  RandR 1.6, XInput2 2.2, xfixes, no Xcursor failure; notepad took the
  keys, same errors as before.

## 2026-12-30 — pagerd's faults in a wineboot (mynos-m3mx.29)

- **Measured, nothing changed:** a counting pagerd (not committed) on a
  fresh wineboot: 9510 faults (3141 first writes to private pages, 6369
  lends, 2140 of them one page), about 1 s of pagerd's CPU. 16 pages read
  and 64 mapped a fault: 17% fewer faults, 41% more pages kept, the same
  time in alternating runs (doc/decisions/pager.md). wineboot on a quiet
  host now takes 32.8 s, as before mynos-m3mx.20 (33.0).
- **A dead end, noted:** making Wine read its DLLs in, to compare, by
  refusing their mappings in libmynos (ENODEV, Wine's fallback) also
  refused descriptors the loader uses: FreeType did not load and wineboot
  waited 300 s. Not a comparison.

## 2026-12-30 — SDL inside X, and what it showed (mynos-7wqy.60)

- **soundd ended at 0x0, one start in two.** Seen in a trial that restarted
  the machine (`system_reset`) while Doom played: soundd died at the next
  program that played. Six machines, three restarts each: two deaths each,
  always the second and the fourth start. A trace: the output taken for a
  Sound Blaster's, `vsnd` 0, with **8** free periods of 4. QEMU's virtio
  sound does not empty its streams when the machine restarts: the periods of
  the system before came back in the new one's queue, soundd kept them as
  free ones, past its array's end, over the variable beside it. Fixed in
  `virtq_get` (libmynos), for every virtio device: a queue knows what it has
  offered, and an answer to anything else is left out; such a descriptor put
  back on the free list would also have been there twice. **Lesson:** what a
  device writes is input: an index from it is checked before it is used.
- **netd then ended at every start.** `virtq_t` had grown, and netd's and
  consoled's objects were not compiled again: their Makefiles did not name
  `mynos_virtio.h`. **Lesson:** a structure in a header that a program
  allocates is that program's too; the header is a dependency.
- **A correction that did nothing, twice.** The hidden pointer, then MIT-SHM,
  were in the X server just built, and not in the machine: the RAM disk takes
  `ports/mynox-x`'s copy, made before. `build-mynox.sh` builds the server
  again now when the library or its recipe is newer, and copies it after.
  **Lesson:** when a fix changes nothing, first look at whether it is there
  (the extension's list said "no MIT-SHM" at once).
- **Slow frames, lost keys.** VICE lost keys typed fast inside X: it reads
  them once a frame, and frames were slow. A small X program told the frame's
  43 ms (the socket) from the drawing's 0.7 (a fill). With shared memory,
  0.65 ms, and no key lost at 30 ms each.

## 2026-12-30 — X's session ended at once: /dev/tty's other half (mynos-7wqy.52)

- **Symptom:** in the round on wait-signal MyNOX's `startx`, started with its
  output to a file, ended as it began, on the three architectures: xterm
  killed its child and left. `startx` alone, at the console, worked.
- **Cause:** `/dev/tty` had just learnt to answer ENXIO where 0, 1 and 2 are
  no terminal, for Perl's tests. xterm's child is such a program for a moment:
  it begins a session, opens its pseudo-terminal, and opens `/dev/tty` to see
  that it is now its own, before it puts it on 0, 1 and 2. On Linux it is: a
  terminal opened by a session's leader that has none becomes its controlling
  one. Before, `/dev/tty` was descriptor 0 whatever that was, and xterm took
  `/dev/null` for its terminal without a word.
- **Fix:** libmynos keeps the name of the controlling terminal (pts.c): that
  opening (not with `O_NOCTTY`) and `TIOCSCTTY` give it, `setsid` takes it
  away, a fork's child has it. `/dev/tty` is that one first, then 0, 1 or 2.
  After an exec it is 0, 1 or 2 again.
- **Lesson:** an error made right needs the case where there is none made
  right too. And lane c, the X session's, was not among the lanes run for a
  change in libmynos's `open`: a change there touches every lane.

## 2026-12-30 — CMake fell before its main, on the i386 only (mynos-8724)

- **Symptom:** CMake, just built inside MyNOX i386 for SWI-Prolog, ended at
  0x4B4 even with `--version`. The same recipe worked on x86-64.
- **Diagnosis:** a small program with the same libraries printed where each is
  put (`dl_iterate_phdr`); the address was then in the libc, in libmynos's
  `met_link`, at its `__thread` data: a symbolic link, met while the loader
  opens the libraries.
- **Cause:** the libc's own thread-local data is made a module by our part of
  the loader (`loader/musl-ldso-tls.c`) before the libraries are opened, but
  only if all of it fits musl's first place, 528 pointers: 2 KB on the i386.
  CMake has 2.5 KB of its own, libstdc++ being inside it. Otherwise nothing was
  done, and nothing said so. 64 bits have the same limit at 4 KB.
- **Fix:** memory of its own then. `tests/dyn/bigtls`, 24 KB, a library that
  is a link.
- **Lesson:** a case left out on purpose needs a word where it is left out,
  and something that stops.

## 2026-12-30 — tmpfs since mynos-wkfo, measured again (mynos-m3mx.28)

- **Not reproduced, nothing changed:** tmpfs from before mynos-wkfo against
  next's (with 939128d4's doubling room given back), alternating, 3 each,
  aleforce2's load 1.7 to 5.4, Wine's bench.exe after wineboot:
  - SetEvent: old 304.5 / 319 / 509.5 us, new 317.5 / 315 / 314.5 us;
  - wineboot: old 40.1 / 40.4 / 44.2 s, new 36.9 / 37.0 / 37.1 s;
  - tmpfs's CPU over both: old 32.7 to 36.9 s, new 27.6 to 28.1 s;
  - tmpfs resident at the end: old 707 to 759 MB, new 687 to 696 MB;
  - GetFileAttributes of a missing file: old 3.5 to 3.9 ms, new 1.2 to 1.3 ms.
- **What the 2026-12-29 spikes were:** the host. This time the old tmpfs
  had the 500 us round (old3, load 4.2); the new one was within 1% in all
  three.

## 2026-12-30 — The processor's features told to programs (mynos-3709)

- **Found:** in an assessment of the Pi 4's and 5's hardware: the initial
  stack had no AT_HWCAP, so `getauxval` gave 0 and every library that
  chooses its code at run time took the plainest. A Pi 5's AES, SHA-2, LSE
  atomics and dot product were never used.
- **Done:** `arch/aarch64/hwcap.c` reads the ID registers, Linux's bits in
  AT_HWCAP and AT_HWCAP2; 0 on the x86, where programs have cpuid. SHA-256
  by instructions in mbedTLS (netd's configuration, jsd's); dav1d built with
  its dot product and i8mm code, chosen at run time.
- **Measured on the Pi 500**, the same programs, alone:
  - AES-128-GCM 91 MB/s, now 490 to 527; SHA-256 227, now 1163;
  - an atomic addition 7.8 ns, now 5.7; four threads on one word 28.4, the same;
  - AV1 1080p, one thread: 69.4 pictures a second, now 73.4 (one run each);
    four threads: 118 to 132 (12 runs), now 125 to 131 and once 167 (8
    runs); the pictures the same, by their checksum.
  Not measured: a download or a page. A Pi 4 has neither AES nor LSE.
- **Lesson:** one run of four threads (155 a second) made the new system
  look slower by a fifth; twelve runs of the old one showed it was that run.
  And abi started from ssh is no boot module: its RAM disk check fails and
  it stops at the pager's, on any kernel.

## 2026-12-30 — A Pi 4's Wi-Fi at 41.7 MHz (mynos-i1lk)

- **Done:** wifid's SDIO bus in high speed on a Pi 4 and 400 too, 41.7 MHz
  (25 before). The bead meant to set the host's high speed bit, as on a Pi
  5: a Pi 4's Wi-Fi is on the older controller, which has none (Linux's
  bcm2835-mmc.c clears it always); only the card's and the clock change.
- **Measured on the owner's Pi 400**, 20 MB with nc, each checksum right:
  - from it: 3.14 to 3.37 s and once 9.93 (5 runs); at 25 MHz 3.48 to 4.32
    (3 runs before), 3.58 to 3.96 and 5.96 and 10.13 (5 runs after);
  - to it: 10.2 to 11.2 s (4 runs); at 25 MHz 9.6 to 11.9 and 9.8 to 10.4:
    no gain, its limit is elsewhere (mynos-rcry).
  Both ways at once for 40 s: the checksums right, no way back taken (wifid
  logs no single bus error). Its own way back to 25 MHz was
  seen the same evening, 81 errors made by a probe: started again at 25,
  on the network.
- **WL_ON was set all along:** "the firmware did not set WL_ON" was our
  check: the firmware answers 0 for the line and leaves the tag's response
  bit clear. Read back, the line goes to 0 and to 1.
- **tryboot is ignored on that Pi 400:** the firmware takes the flag, and
  config.txt starts all the same. The trial went by config.txt, with a
  probation that puts the old one back: tried in QEMU with an SD card, it
  did not on the board, whose disk is a USB stick, there only later.
- **Lesson:** a way back is tried with the board's own kind of disk.

## 2026-12-30 — A Pi 400 received at 2 MB/s: its Wi-Fi had no country (mynos-rcry)

- **Measured** from a wired machine, 20 MB with nc: to the Pi 400 about 2.2
  MB/s, from it 5.7; to the Pi 500, by the same access point, 9 to 11.
- **Not the board:** no segment sent again, the processors idle, the same to
  /dev/null. A wifid with counters and switches, its bus at 41.7 MHz: 88% of
  the time asleep, 10% reading; never asleep, it finds the frames one by one,
  about 1500 a second: no faster. Nor the bus's clock (the same at 25 MHz),
  the chip's Bluetooth coexistence, its sleep (mpc) nor its power saving (off).
- **It was the country.** We gave the chip none: `COUNTRY=IT` in wifi.env and
  a restart, 9.1 s before, 3.1 to 6.3 after (13 runs, 11 of them within 4.1).
  The Pi 500's CYW43455 has none either and does not mind. (The CYW43456 was
  on a 40 MHz channel of an 80 MHz access point; its width after was not read.)
- **wifid finds it by itself now:** the country that the network to join
  announces, unless wifi.env has one. On the Pi 400, no COUNTRY=, bus at 41.7
  MHz: to it 2.3 to 2.6 s (8 to 9 MB/s, 11 runs); from it 2.8 to 3.5 (15
  runs), and one of 7.9, not
  explained; the first one after receiving, and so again (6.9) on the regular
  system of the same evening.
- **An old bug by the way:** a scan result cut short was read past its end;
  found by a test of broken ones under ASan.
- **probation went back at once** on that board: its limit was by the time of
  day, which the network set 16 minutes ahead (no clock on a Pi 4). By the
  time since boot now.

## 2026-12-30 — A Cortex-A76's TLBI may end too early (mynos-5p8k)

- **The erratum** (Arm's 4193800, CVE-2025-10263; every A76, and later cores):
  after a TLBI to all the processors and its DSB, a write of another one by
  the old translation may still be on its way; the frame freed then gets it.
  Linux's way: one more TLBI, of any page, and one more DSB.
- **Here:** arch_tlbi_done (arch.h) ends each of the kernel's four kinds of
  broadcast flush. By the processor's part number at boot: not on an A53 or
  an A72 (a Pi 3, a Pi 4).
- **On the Pi 500**, before and after, the medians: a page's protection
  changed 0.375 and 0.5 us, 4.1 to 4.9 and 8.1 to 8.4 with three threads
  writing; 200 programs started 782 and 741 ms (ssh in it); four threads that
  allocate 200 B to 40 KB without pause 3% fewer rounds (270,000, 261,000).
- **Not shown:** the erratum itself, never seen here; the emulator has it not.
- Lanes a and b on an emulated A76, a on an A72, j: passed, but b's spawn,
  still going at its limit of 400 s; by itself 400 s, 388 without the second
  TLBI.

## 2026-12-30 — A thread flooded with signals (mynos-m3mx.11)

- **Measured first:** `tests/smp/sigflood` (new), the kernel's counters
  per processor. One sender alone got 0 to 24 handlers in 2 s: an IPI to
  the target at each send (137,000 in 2 s), each waiting for the big lock,
  so the target ran almost nothing of its own. The bead's guess (the big
  lock taken by three senders) was not it.
- **Kernel (fault.c):** a signal already pending for a thread is not
  kicked or woken again, as Linux's, unless the thread holds a record: it
  may have jumped out of that handler and compute, and only processor 0 has
  a timer. Without that exception sends were 12 times cheaper (one sender
  150 to 320 handlers in 2 s), but thsig's workers waited seconds; with it a
  flood gains little (14 to 33). Flooded threads still get few: left, the
  owner's word (doc/decisions/signals.md, "A flood, measured").
- **The suite, read with care:** two runs failed 119 and 43 checks while
  another session's suite loaded aleforce2; next's own commit, run at a
  quiet moment, failed 10. Lane l alone (next, kernel only, libmynos only,
  both, the commit): all passed. thsig beside three flooding machines
  stalled over 2 s with next's kernel too. The failures were the host's.
- **libmynos, a bug it showed:** a handler of a signal sent to one thread
  ended every other thread's usleep, poll, nanosleep, select and epoll with
  EINTR (one process-wide count). Now each thread counts its own. tests/posix
  "another thread's handlers cut no usleep, poll, nanosleep here": the old
  libmynos failed it 4 times in 4, a 400 ms usleep cut after 3 ms.

## 2026-12-30 — Signals to a thread on the i386 and AArch64 (mynos-m3mx.12)

- **What:** the kernel hands a signal sent to a thread as a fault record on
  the three architectures (doc/decisions/signals.md, "The i386 and
  AArch64"): AArch64's trap_return and an SGI to the processor running the
  thread; every i386 way back to ring 3 through one `i386_return_user`. The
  program's stack pointer at a wait by `arch_user_sp()` (the i386's noted
  at its system call gates), a thread by `ARCH_THREAD_POINTER`. libmynos's
  held handlers on the alternate stack on all three. posix's thread
  signals, thdyn and thsig (not the i386: one processor) run everywhere.
- **A bug found on the way, all architectures:** the kernel's "handling a
  record" mark stayed set after a record taken without a handler
  (sigwait); a thread sleeping a little deeper then was never woken again
  for any signal. thsig hung on AArch64 one run in five; 25 in a row after
  the fix (MYNOS_FAULTS_RESUME clears it).
- **Checks:** x86-64 posix, dyn, thsig; i386 posix, dyn; AArch64 on the Pi
  4 under KVM: posix, dyn, thsig. Stress: 3 x thsig 300 s on x86-64, 1 x 300 s on AArch64, all passed.

## 2026-12-31 — Wine published (pkgsrc, x86-64)

- **What:** `emulators/wine-mynos` added to `ports/pkgsrc/set`; built again
  from nothing by build-set.sh (463 s with its libraries), the archive
  checked by `PKGSRC=… ports/wine/check-x11.sh` on next ebcb309f (pkg
  install, wineboot, notepad's window, RandR, XInput 2, XFIXES), published
  by `tools/pkg-publish.sh` with PKGSRC (a dry run first: index-2.1.json's
  one change, wine added) to pkgsrc-2.1 and index-2.1.json, mynos-packages
  9f1dce8. Its libraries were there already, the same versions.
- **build-set.sh:** a package whose ONLY_FOR_PLATFORM leaves a processor
  out is not built there ("not for this processor" in the times), so the
  i386 and AArch64 set builds do not fail on Wine.
- **sources.sh needs pkgsrc's bmake on the PATH** in the container: without
  it a package's distfiles read as none ("the folder's own files"), which
  for Wine would have left its tarballs out of SOURCES.txt.

## 2026-12-31 — Wine 11.0nb1: MyNOS's fonts, an error that says how to start X, the X server with it (mynos-m3mx.34)

- **What:** three pkgsrc patches of `emulators/wine-mynos` (fonts from
  `/share/fonts`; X11 the only display driver, its error naming Xmynos and
  DISPLAY; Liberation for Arial, Times New Roman, Courier New in
  `wine.inf`) and `ports/pkgsrc/needs`, read by `tools/pkg-build-pkgsrc.sh`:
  MyNOS's own packages in a pkgsrc package's `depends` (wine: xserver).
  doc/decisions/wine.md, "11.0nb1".
- **Checks, failing first on 11.0:** `ports/wine/check-x11.sh` with the X
  server from its package (fonts: `ports/wine/tests/fonts.c`), and its new
  `NODISPLAY=1`, at the console.
- **Traps:** with Wine's default driver list the error shown is the last
  driver's (wayland's, missing), not X11's; a replacement font reports the
  name asked for, so the test prints its full name and kind too; the test's
  package folder must not be symbolic links (pkg-build-pkgsrc.sh takes the
  link's size); pkg-build-native.sh reads a spec by a path relative to the
  tree.

## 2026-12-31 — ext2 too read the whole folder for each name (mynos-h57l)

**Symptom.** Installing ncurses on MyNOX AArch64 (emulated, ext2) took two and a half minutes, and Cesare asked whether
that had not been corrected. It had been for FAT (mynos-kn86). Measured with KVM, x86-64, ms each, at 1000, 6000 and
12000 names in the folder: a file made 1.4, 3.4, 5.5; a name not there 0.13, 1.2, 2.3; a symbolic link 1.1, 3.3, 5.2.

**Cause.** ext2fs remembered the names it had found (`names`), not those that are not there: each new name was
all the folder read twice, once to know that it is new and once to find room for it.

**Repair.** `index_of`: for a folder of two blocks or more, each name's block and inode, and for each block a bound of its
largest room. A name is looked for there; a change reads and writes its block only. The order in which room is
found is as before (the first that is enough), and so is the disk. An index is dropped by any error in the middle of a
change, by the folder's end (its inode's number is another's then), and is not made of a folder with something wrong in it, which
is read as before. All together have 40000 names at most, about 100 bytes each on 64 bits, 63 on 32 (computed: 1.2 MB and
0.7 at 12000 names), the one asked for longest ago goes first. After: a file made 1.2 to 1.4 ms, a name not
there 0.02, a link 0.8 to 0.9, at any size. A folder of one block has no index, and costs what it did (0.73 to 0.77 ms, 0.77 to 0.90 with
the old ext2fs in the same system).

**How it is held.** `EXT2FS_CHECK=1` (all of tests/ext2/ops.ml) compares the index with the folder after each change.
The new part `many`: 1500 names made, removed, renamed in the folder, out of it and over others, linked, folders made and removed in it,
one moved (its `..`), a full disk; then e2fsck, and the names as debugfs reads them. Three errors put in on purpose: a name left
after its removal and a block's room not given back were said at once. The third, the index left to a folder's successor in the same inode, was
not, twice: a new folder's index is made as soon as it has two blocks, so an old one is believed only if it was of a folder of
exactly two. The test does that now, and says it.

**Lesson.** "It does not grow" was said to Cesare from one installation, whose folders are small; the measure at
twelve sizes said otherwise ten minutes later. And a test for a hazard is tried on the hazard.

## 2026-12-31 — A flood of signals counted against a fixed number fails on a fast i386 (mynos-m3mx.12)

- **Symptom:** the round on fe63072c: "the same with SA_RESTART: no read cut
  short" FAIL on the i386, on tmpfs, FAT and ext2; its own line said 200000
  bytes of 200000, no read cut short, 94 handlers.
- **Cause:** the check also wanted more than 100 handlers run. On one
  processor the flooding thread gets in about once a millisecond, and
  super6k under KVM reads the whole stream in 96 to 106 ms: 83 to 94.
- **Fix:** more than 20: enough to say that there was a flood.
- **Lesson:** a count that grows with the time a test takes is a measure of the
  machine; ask of it only that the thing happened.

## 2026-12-31 — HEVC on the Pi 4's hardware, and its H.264 decoder reliable (mynos-gyzz.25, mynos-rjgz)

- **HEVC:** `hevcd` (services/vc), the driver of the Pi 4's and 5's HEVC
  block, for mediad through decode/1 as `decode-hevc/1`; the parser
  `services/media/hevcparse.c`; HEVC read from MP4, Matroska and MSE,
  offered only where the driver is. doc/decisions/media.md, choice 11.
- **H.264, three faults** found by feeding vchiqd at full speed:
  mediad gave the decoder up after 48 packets without a picture, a fifth
  of a second at that speed (now 1.5 s too, and the sends wait); at a
  session's end vchiqd waited for the firmware's answer without serving
  its transfers; the stream's end, an empty buffer, has an 8-byte bulk
  transfer behind it (Linux: "dummy receive"), which was never asked: the
  port was then never disabled and the decoder refused until a restart.
- **mediad** closes a stream's decoder before it opens the next one's (a
  quality change in MSE): a driver has one session, and the new one found
  it busy: software from then on.
- **Checks:** on a PC, before any board: the parser through the PC's own
  GPU (`tests/media/hevcparse-check.sh`), the command lists against the
  Linux driver's own code (`pihevc-check.py`), damaged streams
  (`hevc-fuzz.c`). It then decoded right on the Pi 400 at the first try:
  170 conformance streams (`hevcd-check.py`); the same on a Pi 500.
- **Traps:** FFmpeg leaves pictures out of four conformance streams
  (NUT_A, RPS_D): their own checksums say who is right. scp to the Pi 400
  is cut now and then (mynos-bpot): compare the sums.

## 2026-12-31 — Wine 11.0nb2: sound, winesoundd.drv on soundd (mynos-m3mx.35)

- **What:** Wine's audio driver of MyNOS's own, `winesoundd.drv`
  (`ports/pkgsrc/pkgs/emulators/wine-mynos/files`), on soundd's shared ring
  and recordings; mmdevapi tries only it. waveOut, DirectSound, WASAPI,
  waveIn. doc/decisions/wine.md, "11.0nb2". Not published.
- **Checks, failing first on 11.0nb1:** `ports/wine/check-sound.sh`
  (PKGSRC; SOUNDCARD, X=1, OUT, SCRIPT, TONES), the card recorded to a WAV
  file, `tests/sound/tonemic` as the microphone; `tests/tones.py` finds the
  tones and any dropout over 3 ms.
- **Traps:** a test that waits for the event after its last buffer came
  back waits forever (the "stall" was the test's); QEMU's virtio card takes
  ~116 ms at its first start; the position asked of soundd while holding
  the lock the timer needs couples the feed to soundd's answers; `head`
  after `uniq -c | sort -rn` hides warnings that differ by their numbers.
  Still open: Wine threads not run for up to 1.7 s now and then
  (mynos-m3mx.36).

## 2026-12-31 — gpud on Intel: the GT awake and fast while there is work (mynos-rawl.5)

- **What:** forcewake let go 25 ms after its last use, the GT's highest
  clock asked for until then, a batch waited for by its expected length.
  doc/decisions/gpu.md, Intel. TravelMate: a small job after a pause 351 us
  -> 5, 2 MB copied in 1239 us -> 410. Still behind `/etc/drivers/gpublt`.
- **Trap:** the first try measured no gain at all: the clock was up, but
  gpud slept in 1 ms ticks past the copy's end, and the probe's "after a
  pause" was the first wake-up of all.
- **A PC's trial from its disk, once:** the files in `/boot/trial`, a menu
  entry with `--id trial`, and GRUB's environment block (`load_env`,
  `save_env`) with trial=1, which GRUB sets to 0 before it starts it.

## 2026-12-31 — H.264 by Intel's media engine (mynos-rawl.6)

- **What:** gpud decodes H.264 for mediad on Intel (`gpumfx`): 1080p in
  3.9 ms a picture on the TravelMate, openh264's 20.7. doc/decisions/gpu.md,
  "The media engine".
- **First on a PC:** the code that makes the commands knows nothing of the
  system, so it ran on a PC's GPU under Linux against FFmpeg first: right
  there on 100 streams, then right on Ivy Bridge at its first try.
- **Symptom:** 343 of 360 pictures differed from openh264's. **Cause:**
  openh264's were the wrong ones (mynos-dfgr): FFmpeg's checksums say so. The
  same small differences on a Pi 400 had been taken for its rounding.
  **Lesson:** H.264 is exact: a difference is somebody's error, and two
  decoders do not say whose.
- **Symptom:** "the ring not taken", every register 0, at one `gpud again`
  in several. **Cause:** the GT asleep between the blitter's end and the
  engine's start. **Fix:** kept awake over an engine's start and stop.
- **Trap:** three test programs at once, their files in /tmp (memory, on
  that PC): it ran out and restarted.

## 2026-12-31 — 3D by Intel's GPU, Ivy Bridge (mynos-359e, mynos-qeov)

- **What:** gpud's render/1 has a second backend, and Mesa's crocus draws
  on it: glxgears on Xmynos 240 to 258 frames a second on the TravelMate.
  On by itself there. doc/decisions/gpu.md, "Intel's render engine".
- **Symptom:** Mesa's Intel driver would not build without LLVM. **Cause:**
  its own small shaders are OpenCL C, compiled at build time. **Fix:** those
  compilers run in the build container only; nothing of LLVM on MyNOS.
- **Trap:** the first jobs were all lost: the gpud running was older than
  the third word of a job. After a protocol's change, the service first.
- **A check that can fail:** that the registers are cleared is not taken
  from the clearing having run: the self-test leaves a pattern, finds it
  with a shader that looks at registers it never wrote, clears, looks again.

## 2026-12-31 — Tux Racer from pkgsrc, drawn by the TravelMate's GPU (mynos-ysxl, mynos-d743)

- **What:** pkgsrc's `games/tuxracer` 0.61, unchanged, on Xmynos: SDL 1.2
  by sdl12-compat, over MyNOS's SDL2 and SDL3 (now with OpenGL, for X),
  OpenGL from `ports/mesa`. A race at 800x600, watched through vncd: 57 to
  101 frames a second, the median 85 (VirtualGL's own count, one second at a
  time; the game's figure jumps between 100 and 500). Its music plays.
- **Symptom:** "VirtualGL extensions not found on X display". **Cause:**
  SDL loads libX11 with `dlopen`, so VirtualGL never sees the display opened.
  **Fix:** our `libGL` makes such a display ready at the first GLX call on
  it, and hears of its windows' sizes by a connection of its own.
- **Symptom:** then out of the 8 MB of stack. **Cause:** VirtualGL keeps
  its tables in the display's list under the numbers 3 and 4, sure that its
  extensions are the first there; SDL's display had others, the table was
  never found again, and making it asks for it. **Fix:** the numbers it looks
  them up by. **Lesson:** a function with a 137 KB frame jumps over the
  stack's last pages: the first words above the fault say nothing, those
  above that frame do.
- **Symptom:** no music, no window's title. **Cause:** SDL_mixer's configure
  looks for `libmikmod-config` in PATH; without libX11's
  `share/X11/locale` (left out of a copy by hand) SDL sets no title.
- **Trap:** glxgears at 105 frames a second after the change, 245 before:
  not the change, the game still running beside it. (Tux Racer does not
  listen to its window's close button; Esc, then Quit.)

## 2026-12-31 — x86-64: a process's LDT, segment registers per thread, faults in 32-bit code (mynos-m3mx.31)

- **What:** the kernel's part of Wine's 32-bit Windows programs (WoW64), by
  Wine's macOS way (the owner's choice): its 32-bit code segment and each
  thread's 32-bit TEB in the process's LDT. `arch/x86_64/ldt.c`: Linux's
  `modify_ldt` (154), 8192 entries, user code and data only, a fork's
  child a copy, exec and the end free it, each processor's LDT slot in the
  GDT; FS, DS, ES kept per thread at each switch (checked before they are
  loaded again), `arch_prctl`'s FS clearing %fs; a fault in 32-bit code
  handed to 64-bit code with the thread's TLS in FS, the 32-bit FS in the
  record's cs word (bits 32-47, Linux's sigcontext's place), a resumed
  record's cs, ss, rip checked; a fault at the `iretq` back to a program
  (its LDT changed under it) the program's, not the kernel's. libmynos's
  contexts carry cs, fs, ss both ways. i386 and AArch64 unchanged.
- **Checks:** `tests/smp/compat32` (lane f), failing first on next's kernel
  (modify_ldt -38); x3: 8 threads in 32-bit loops, 3.2 billion reads
  through %fs right, ~800 signals into them handled and resumed; a code
  segment cleared under a running 32-bit thread: that thread's fault. bench
  before/after: thread switch 7.6-7.8 us both, no slowdown. The x86-64
  suite on aleforce2's host (tree in /dev/shm): its failures not the
  branch's (users' ext2 convert fails on next too with the host's umask
  0002; ipcunimport and one thsig stall passed again in their lanes).
- **Traps:** a tree's programs keep the libmynos they were linked with: after
  a libmynos fix, a partial rebuild left posix and dyn with the old one (the
  kernel rightly refused their records); run-tests-all.sh's container has
  no KVM on aleforce2: run-tests.sh on the host there. Not tested: exec
  dropping the LDT (lane f boots no file system; Wine will).

## 2026-12-31 — Wine 11.0nb3: 32-bit Windows programs, WoW64 (mynos-m3mx.31)

- **What:** Wine's 32-bit half on the kernel's LDT (the entry above): built
  `--enable-archs=i386,x86_64`, its segments in the LDT by Wine's macOS
  path (patch `signal_x86_64.c`, `WINE_MYNOS`), WoW64 thunks in
  `winesoundd.drv`. doc/decisions/wine.md, "11.0nb3". No `min_mynos`
  (MyNOS installed nowhere yet: the owner).
- **Checks:** `check-sound.sh WOW64=1` (`tests/hello32.c`: TEB through
  %fs, 8 threads, exceptions; 32-bit waveOut and DirectSound tones on the
  card); `check-x11.sh APP=` the 32-bit notepad, and Cave Story (freeware):
  DirectDraw, its music, keys held (`HOLD`, new, with `EXTRA`, `KEYS`,
  `CLICK`).
- **Traps:** the first 32-bit processes died before their first DLL: Wine's
  Unix side found its TLS through the 32-bit TEB, recorded on Linux only
  when `fs32_sel` is set (0 on the macOS path); found with a kernel print of
  the faulting region (libc's `gettid`, `__tls_get_addr`). A game reading
  its keys once a frame misses QEMU's quick taps: keys held 300 ms.
- **Left open:** mynos-m3mx.36 (threads not run for up to 1.7 s now and
  then, a gap in the sound): measured on aleforce2 tonight.

## 2027-01-01 — Luanti from pkgsrc, on the HD 4000 and the Pi 500 (mynos-9td1)

- **What:** pkgsrc's `games/luanti` 5.17.0 with Minetest Game (put there by
  hand), on Xmynos, by `ports/mesa`. The same world, place and view at
  1024x700, the medians of 12 seconds, frames a second:

  | | HD 4000 (TravelMate) | V3D 7.1 (Pi 500) |
  |---|---|---|
  | light, 60 nodes seen | 51 | 39 |
  | light, 200 nodes | 58 | 37 |
  | bloom, exposure, reflections, volumetric light; 60 | 18.6 | 21.3 |
  | the same, and shadows of 1024 | 5.9 | 12.5 |

- **Symptom:** zstd's build stood still for hours. **Cause:** its checks give
  the compiler `-x c -`, and our wrapper's libraries came after: each was
  read as C, 13 minutes a check, and the check failed. **Fix:** `-x none`
  before them (`tooldir.sh`).
- **Symptom:** the view spun up to the sky; then turned right whichever way
  the mouse went. **Cause:** two in Xmynos, doc/decisions/xserver.md.
- **Symptom:** with shadows the game ended at a null pointer, after the
  machine had been up 15 hours. **Cause:** the GPU's memory is asked for in
  16 MB pieces, and no free piece was larger than 6 MB, of 3 GB. After a
  restart it runs. Open: mynos-9t3u.
- **Trap:** with shadows of 2048 both machines gave good figures, and both
  were wrong: the map is over the 16 MB a buffer may have, was never made,
  and the scene was all dark. Seen only by the same view with and without.
  **Lesson:** look at the picture beside the figure.
- **Symptom:** no sound. **Cause:** OpenAL had only OSS. With SDL 3 it still
  failed, with no error: the game has SDL 2 loaded, both have an
  `SDL_InitSubSystem`, and our loader knows no symbol versions, so OpenAL got
  SDL 2's, whose 0 means done. **Fix:** OpenAL through SDL 2. It opens and
  plays to soundd; nobody has listened yet.

## 2027-01-01 — Wine 11.0nb4 and mesa 26.3.3-2: OpenGL and Direct3D in Windows programs (mynos-rawl.17)

- **What:** Wine built `--with-opengl` on the mesa package's `libGL.so.1`
  (VirtualGL over Mesa); four winex11/wined3d patches (`WINE_MYNOS`, now
  on the Windows side too by `CROSSCFLAGS`) and three fixes to mesa's
  VirtualGL and libOpenGL. doc/decisions/wine.md, "11.0nb4".
- **Checks:** `tests/gl.c` by `check-x11.sh GL=1` and `GL=32`: WGL
  triangle 54-59 frames a second (64 and 32-bit), Direct3D 9 about 81,
  both read back; 11.0nb3 found no pixel format. Cave Story with music.
- **Traps:** a `-DWINE_MYNOS` in CFLAGS only reaches the Unix side; the
  PE side needs CROSSCFLAGS. A pkgsrc package rebuilt for a debug build
  was not: a stale `.packages` archive. Each `pkg-build-native.sh` call
  rewrites the test repository's index: one call for all the packages.
- **Left open:** mynos-5xe5 (thread hand-over, CSMT off till then);
  mynos-ivkf (ext2's cost per KB written).

## 2027-01-01 — A PC with two xHCIs: usbd drove the first only (mynos-gx3x.2)

- **Found:** by reading, asked whether MyNOS would run on an ASUS TUF Dash
  F15 (FX517ZM). It has two xHCIs: the Thunderbolt port's at 00:0d.0 and the
  chipset's at 00:14.0, which has the keyboard, the mouse, the sound, the
  camera and the other ports.
- **Cause:** `xhci_find` stopped at the first on PCI. Two controllers were
  driven on a Pi 5 alone (the RP1's), by a path of its own.
- **Fix:** each xHCI on PCI started in turn, four at most, the state of each
  kept as the Pi 5's two; one that does not start is said, and the next tried.
- **Checked:** lane c's machine with the script's USB device has one xHCI
  more before it, with a mouse: both found, the device's streams on the
  second (`usbd: two xHCIs, a device on each`). Not on a real PC.
- **Lesson:** "the first one found" in a driver is a guess on the machine;
  the log now says each controller's place.

## 2027-01-01 — Intel's I219 Ethernet: a driver in netd (mynos-e8c3)

- **Why:** the ASUS TUF Dash F15 has an I219-LM (8086:1a1e), and no PC's
  Intel card had a driver.
- **How it started a chip at first:** as iPXE's intel.c, which drives the I219 with
  little: the MAC reset, never the PHY. Intel's own driver resets both, and
  must then configure the PHY from the NVM; the firmware has done it
  already. From Intel's (FreeBSD's copy) what the I219 cannot do without:
  the PHY shared with the management engine by a flag, its low power mode
  left, its settings for the link's speed, the rings emptied before a reset
  (else it hangs until the power is taken off).
- **netd:** a PC's own cards are a table now (`pccard.h`): the RTL8168 and
  this one, each with the same eight entries.
- **Checked:** on QEMU's 82574L (`-device e1000e`), which has the rings and
  the MAC but no I219's PHY nor its reset: DHCP, 3 MB each way the same, the
  cable out and in (lane c).
- **The first start on the ASUS:** the link at 1000 Mb/s, and nothing either
  way: the chip's own counts 0 sent, 0 received, though the descriptors of
  the 5 frames sent came back done. Its record, `/var/hwinfo/.../e1000e.txt`,
  had it all.
- **Two causes.** A frame to send was described as type 3, which is the
  82576's and later; data is type 1 here. QEMU's 82574L takes any, an I219
  drops the frame and says done. And from the firmware's state the MAC's
  reset alone leaves the receiver deaf: Intel's whole start is now done (the
  PHY's power toggled, its reset, 22 settings from the NVM).
- **How it was found in an hour:** the real chip lent to MyNOS in QEMU by
  VFIO, on the same PC under Linux. From the state Linux leaves, the old
  driver received and did not send: the two faults apart.
- **Checked there:** the router's address by DHCP; 60 MB received, none lost;
  20 MB each way twice the same, the chip started again in the middle, once
  with 4 frames still in its ring. From the firmware's state: not yet.
- **Lesson:** an emulator more tolerant than the chip hides a wrong
  descriptor. "Done" is not "sent": the chip's own counts are in the record.

## 2027-01-01 — x86-64: all of a PC's RAM, sixteen processors (mynos-cdeq)

- **Why:** on a PC of 48 GB MyNOS took 13.6 GB and 8 processors of 16.
- **Cause:** at boot the pages' bitmap, a bit a page, is at 0x32000, below
  640 KB: 436 KB of room. The processors: a constant.
- **Fix:** for more RAM the bitmap goes where the memory map gives room,
  clear of the modules (`room_for`, which moved those already), reserved
  until the allocator copies it; 128 GB at most, for each page has 4 bytes
  more in the kernel's gigabyte.
- **With it, as on a Pi:** ordinary pages from above 4 GB first. Many
  devices reach the first 4 GB only (a Realtek's Ethernet, Atheros's Wi-Fi,
  USB 2), and programs filled just those first. DMA memory is taken from
  below, and from above when there is none left.
- **Traps:** two things want low pages and say so nowhere near the
  allocator. The direct map past 4 GB is made from pages the allocator
  gives: none from up there before it is done (`initialized`). The other
  processors' first tables are loaded in 32 bits: from `pmem_findALowPage`,
  else one processor, in silence but for a line.
- **Checked:** `tests/smp/bigpc.sh`, by hand: GRUB under UEFI, 48 GB and 16
  processors, and 2 GB and 4. The suite starts by Multiboot 1, which gives
  MyNOS less than 4 GB: this path is not in it. Not on a real PC.
- **Found by reading, before the first start on such a PC:** the console
  took a firmware's framebuffer only below 4 GB. An Alder Lake's graphics
  have their window at 256 GB (Linux, on the ASUS: BAR 2 at 0x4000000000):
  the screen would have stayed black, the kernel running. The gigabyte it is
  in is now put in the direct map at boot (fbcon.c). QEMU's displays have
  no window up there: tried with a kernel changed for it, whose console drew
  QEMU's screen through an address 256 GB higher (6 GB, UEFI, 1920x1080).
  The desktop's own mapping, and the real thing: not tried then; both seen the same day on the ASUS TUF.

## 2027-01-01 — The GPU's memory in single pages (mynos-9t3u)

- **What:** `dmaAlloc` has `MYNOS_DMA_SCATTERED` (any free pages, each one's
  address); gpud takes the programs' buffers, and all of Intel's memory, that
  way, up to 64 MB a buffer, and gives the programs' back when none draws.
  Why and how: doc/decisions/device-memory.md, its last section.
- **Checked:** `tests/smp/dmapages` on the three architectures; lanes a, b, d
  (x86-64) and j (AArch64). On the TravelMate, its memory broken up on
  purpose (nearly all taken, every other page let go): Luanti with shadows of
  1024 and of 2048 (7.5 and 6.1 frames a second, no job lost; light settings,
  memory whole: 55), films of 720 and 1080 lines equal to FFmpeg's to the
  bit. On the Pi 500: shadows of 2048 9.8, light settings 41.
- **Cost:** the kernel is held while it zeroes the pages: 3 to 4 ms for 16 MB,
  as the old call was, 12 to 14 for 64 (both machines). A buffer that large
  is rare; soundd's blocks are 46 ms.
- **Trap:** the first version still asked for the GPU's page table in one
  piece, 1 MB. With memory broken up it was refused, and Mesa drew with the
  processor: a picture, 16 frames a second, no error. Seen only because
  gpud counted no jobs. **Lesson:** make the failure's condition on the
  machine, and ask the GPU whether it worked.
- **Trap:** the shadows of 2048 stayed dark after gpud's limit was lifted:
  `ports/mesa/mynos_drm_i915.h` had the 16 MB a second time.

## 2027-01-01 — gputop: is the GPU working, and for which programs (mynos-64qu)

- **What:** the services that own an engine (gpud, vchiqd, hevcd) answer
  `usage`; `gputop` in the package utils (1.8) shows engines, programs,
  shares, jobs lost, and who was refused and why. Why so: doc/decisions/gpu.md,
  "gputop".
- **Checked on the TravelMate:** Luanti and a 1080p film at once: 3D 67 to 69%,
  about 180 jobs a second, for luanti; H.264 6%, 30 pictures a second, for
  orpheus (by mediad); a second decoder refused, listed with its reason.
- **Checked on the Pi 500:** "not used yet" before the first program; Luanti and
  a 720p HEVC film: 3D 25 to 27%, 86 jobs a second; HEVC 10%, 30 pictures a
  second, for orpheus. A Pi 4's H.264 (vchiqd) only built: not tried there.
- **Trap:** `usage.h` keeps the refusals per source file: gpud.c answered
  from its own, empty, until render.c wrote its own.
- **Trap:** the package utils' sources are listed twice, in its spec and in
  `tests/ext2/Makefile`.

## 2027-01-01 — A USB stick at 1.5 MB/s: usbd slept after every transfer (mynos-h8wh)

**Symptom.** On the ASUS TUF, started from a stick: the shell's Tab took seconds, `bench` said 735 ms for a program started and
1.5 MB/s for `/home`. Linux reads the same stick at 17 MB/s, 4 KB in half a millisecond.
**Cause.** Two. xhci.c's `wait_endpoint` looked at the event ring once, then slept 1 ms (one or two ticks) at a time; a read is three
transfers (command, data, status), so 16 KB took 10 ms. (ehci.c and dwc2.c look for a while before they sleep: xhci.c alone did not.)
And sh's Tab asked `is_command` of every file of PATH, up to three reads each, before looking at how their names begin.
**Fix.** `soon`: the event looked for during 2 ms, the processor given up between looks; an endpoint that had nothing in that time (a
network adapter's IN) is waited for asleep the next 8 times. Tab opens only the files that begin with the word.
**Measured.** QEMU, a stick on qemu-xhci: a transfer 0.40 -> 0.03 ms, 1 MB written at 5.8 -> 70 MB/s. The TUF: a program started in
8 ms, 1 MB written at 0.3 -> 1.4-2.3 MB/s (the stick's own flash: 5 ms a status).
**Not explained.** On the TUF, before, a file just written was read again at 1.5 MB/s, as if fatfs's cache did not have it; after, at
358 MB/s. Nothing in fatfs changed between the two systems, and QEMU never showed it (512 MB to 12 GB, 4 and 16 processors, the
desktop, a slow stick). If it comes back: `trace -o FILE COMMAND` says each request and how long it took.

## 2027-01-01 — Ariadne killed while a video played: an OCaml record read with the runtime released (mynos-446r)

**Symptom.** On the TUF, a page with a video: `process 224 killed: invalid memory access at 0x5C1CB65A4 (instruction at 0x40004FF5)`.
**Diagnosis.** The instruction is in `caml_gfx_video_compose`, at the white layer's pixel. The black layer, made with it and of the same
size, had just been read; the only difference: the white one's row length, `BS(wh)`, was read at each row, inside
`caml_enter_blocking_section`. A collection by another domain can move that record meanwhile: the length is then any number, and the
row was 24 GB away. Made to happen in QEMU (8 processors, a page that adds a paragraph every 30 ms under a 640x360 H.264 video): killed
at the same instruction after 122 pictures; with the fix, 1201 pictures shown in 40 s, none lost.
**Fix.** Every length read before the runtime is released; the four records registered as roots, so that their pixels stay.
**Lesson.** Between `caml_enter_blocking_section` and its end no `Field`, nor a macro that hides one.

## 2027-01-02 — bench slower on the PC itself than in QEMU on it: the turbo that idle processors used up (mynos-sx86)

**Symptom.** The ASUS TUF (i7-12650H, 16 processors): `bench cpu` 791 started from a stick, 1040-1060 in QEMU on the same PC.
**Diagnosis.** Each processor's true clock, measured as it starts (APERF, MPERF), and on which ones bench ran (the idle time in `/proc/stat`).
Two causes. Processor 0 was at 4.6 GHz as the firmware left it, the others at 2.2-3.7. And the turbo's limit falls as more cores are
awake (MSR 0x1AD there: 4.7 GHz with two, 4.4 with four, 4.1 with more): a processor idle in HLT (C1) counts as awake, so all did,
always, and one that worked had 4.07 GHz.
**Not the cause.** The slow E-cores: bench never ran there (processor 1, and 2, are the first that idle).
**Fix.** HWP turned on, on every processor, its whole range, speed preferred; a processor idle for more than a turn of its timer (10 ms)
sleeps in MWAIT's C6, processor 0 never. `nohwp` and `nodeep` on the kernel's line leave each out.
**Measured.** There, HLT and C6: 4.07 and 4.43-4.55 GHz while bench runs, `bench cpu` 922 and 1016, `system` 1080 and 1162 (an IPC round
trip 2.6 and 2.5 us: C6's 170 us to wake are not met by what runs often). One run of each. The PC was on mains power; what it draws was not measured.
**Trap.** HWP's preference in the middle (0x80, Linux's balance_performance) took processor 0 from 4.6 GHz down to 3.8, and hid in the
first trial what C6 gives: one setting at a time.
**Trap.** `/proc/stat` showed every idle processor 20% busy: the kernel's counters gave the TSC since power-on as the time passed, 20 s of
firmware and GRUB with it. Now since the kernel's start.
**To try the C6 path in QEMU:** `-cpu host,migratable=no,+monitor -overcommit cpu-pm=on` (without it the guest has no MWAIT).

## 2027-01-02 — Direct3D under Wine at 0-1 frames a second with CSMT: getrusage walked every page table under the big lock (mynos-5xe5)

**Symptom.** Wine 11.0nb4, tests/gl.c, Direct3D 9 with wined3d's command stream thread (CSMT) on: 0-1 frames a second at 4 processors, 18-20 at one; with CSMT off, 30-81 (by the machine). On a bare TravelMate too: not KVM.
**Diagnosis.** No fix to sched_yield helped (branch `yield`: a yield without the big lock, no taking another processor's woken thread), nor a ticket lock. A sampler of the timer's ticks (branch `prof`, DEBUG, not merged: which thread of a process ran, where), its addresses matched to Wine's, Mesa's and libc's symbols: 90% of the program's thread was on the return from native call 38, procstat. Wine's NtYieldExecution asks getrusage(RUSAGE_THREAD) before and after each sched_yield; libmynos answered every getrusage with procstat, whose count of the pages in memory walks all the process's page tables, under the big lock: about 2 ms in Wine's address space. wined3d's thread yields in a loop waiting for its command thread, so the lock was taken most of the time, and the command thread waited for it at each page fault and call.
**Fix.** getrusage(RUSAGE_THREAD): the thread's own time from native 41, nothing else. tests/smp/rusage (lane a): 2000 asks 14 ms, 4266 ms with 2048 page tables before, 1-2 ms now; another thread's 20000 calls beside them 66 s before, 14-19 ms now; a sleeping thread's "own" time was the process's.
**Measured.** The local PC, QEMU KVM 4 processors, CSMT on: 1 frame a second before, 24 after (the PC loaded by others' QEMUs: OpenGL 44-48 in the same run, 58 unloaded); CSMT off on the same build 30-31. CSMT stays off in the package: nothing to gain in this test (softpipe draws in one thread either way).
**Left.** procstat itself (RUSAGE_SELF, ps, sysinfo, the OOM killer) still walks the page tables under the lock: mynos-1ryo.
**Lesson.** A profile before the fixes: three sched_yield fixes went to a cause that one sample of where the thread was would have named.

## 2027-01-02 — ps and getrusage held the big lock for milliseconds: procstat read every page table (mynos-1ryo)

**Symptom.** After getrusage(RUSAGE_THREAD) stopped asking it (mynos-5xe5), procstat (native 38: ps, sysinfo, getrusage(RUSAGE_SELF), OCaml's Sys.time, the OOM killer) still took about 2 ms in Wine's address space, with the big lock held: every other processor's system call, fault or interrupt waited. Nothing specific to Wine: any large process (jsd, Ariadne) made every ps and every RUSAGE_SELF do the same.
**Cause.** The kernel kept no count of a process's pages in memory: `__OS_residentPages` read all entries of all its page tables each time, 512 (1024 on the i386) for every 2 MB (4 MB) of space with a table.
**Fix.** Each page table keeps the count of its entries that hold a user frame, in its frame's descriptor (ppagedes_t's `used`, the `flags` nothing read): `pte_set`, through which every write of a process's entry now goes, adds the difference (the table's frame from the entry's address: the direct map on x86-64 and AArch64, the current space's mapping on the i386). procstat sums one word per table. On x86-64 the loader's, fork's, IPC's page transfers' and munmap's direct writes went through it; on AArch64 they already did (mynos-xp1a), but fork's child entries; on the i386 the loader's, fork's and another process's entry writes. A permanent check: as a process's tables are freed, each table's count is compared with what it holds; a difference prints "rss: a page table of N user frames counted M", which the suite rejects. i386's procstat also maps the directory once, not at each entry.
**Measured.** tests/smp/rss (lane a, all three architectures), old kernel then new: x86-64 (KVM) 2000 procstats with 2048 page tables 4880 ms, 14-19 ms now; another thread's 20000 calls beside them 23.6 s, 122-125 ms now. AArch64 (Pi 4, KVM) 6811 ms, 30 ms now; the calls beside 77.4 s, 332 ms now. i386 (one processor, 256 tables of 4 MB) 7515 ms, 106 ms now. The count is exact across touch, munmap, PROT_NONE, fork and copy-on-write; a fault costs the same (1770 ns a page against 1800 on x86-64, median of six alternating rounds).
**Lesson.** Nothing in the count was Wine's: a fix found through one program is the kernel's, for all its architectures, in the same change.

## 2027-01-02 — The Hardware window showed a stick 10 s after it was taken out: umsd holds its answers (mynos-hb75)

**Symptom.** With the window live (usbd's devices asked every 2 s), a stick plugged in was there at once; taken out, it stayed on the list some 10 s.
**Cause.** Not usbd, which said it gone at once. Report.collect asks each block service its size and model before it gives anything back, and umsd
keeps a request for a drive just gone waiting up to 15 s, in case it comes back (a Pi 400's ports whose power dips).
**Fix.** `collect ~early`: the devices given as soon as they are known, the services' lines after; the asking in a domain of its own, so the
window never waits.
**Checked.** sec_hwsupport wants the "taken out" strip within 9 s.
**Trap.** In QEMU, `mouse_move` does not put the pointer where the suite's other windows want it when displayd takes the vmmouse: QMP's
`input-send-event` with absolute places does (tests/hwsupport/window.py).
**Trap.** QEMU's `usb-serial` on a null chardev is accepted and never plugged in: `usb-ccid` is the device nobody drives.

## 2027-01-02 — Emacs took minutes to unpack on a USB stick: 60 ms for each small file (mynos-69f2)

**Symptom.** On the ASUS TUF, started from a stick, `pkg install emacs30` and `vice` took many minutes.
**How it was looked at.** Without starting the PC again: the real stick lent to MyNOS in QEMU (`-device usb-host,vendorid=..,productid=..`, after
`setfacl` on its `/dev/bus/usb` node), small programs that time each write, and `trace` for the messages down to umsd.
**Cause.** Each write takes that stick some 10 ms, of 512 bytes as of 16 KB, when it is not where the last one was. fatfs wrote what it
owed (the FAT, twice, and the entry) before every request but reads and writes, so five writes for each file made; emacs30 has 4380
files. And clusters were taken from the first free one on, so a new file went into the holes that removed ones had left.
**Fix.** The entries of new files and of files written are held with the FAT's sectors, and go together once a second (`sync`, `flush_held`:
the FAT first, so that no entry leads to a free cluster); the first cluster is looked for in 4 MB free in one piece. What takes something
away (a removal, a rename, a truncation) and an fsync still write what is owed first, then in mynos-4qc2's order.
**What changes for programs.** A file made and closed is on the disk within 1.25 s, not at the close: who needs it there asks (fsync), as on
any Unix. `fatcuts.py` expected it at a rename over a name made less than a second before: now only once it is there, or was asked for.
**Measured,** on the stick: 150 files of 6600 bytes, 60 -> 15 ms each; 4 MB written again in place, 2.7 -> 10-11 MB/s (Linux: 12-16); a new
file of 4 MB, 0.4 -> 1.0 MB/s, 3.8 s of its 4 in one write: the stick stops by itself, under Linux too. `fatcuts.py`: FAT16 seeds 1, 2, FAT32 2, 3,
3594 disks, none wrong.
**Lesson.** The time of a write on flash is in where it goes, not in how long it is.
