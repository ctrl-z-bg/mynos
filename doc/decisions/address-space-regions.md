# Decision: address-space regions (reserve, commit, protect)

- **Issues:** mynos-85zk.2 (this decision), mynos-85zk (jsd with a JIT
  engine), mynos-85zk.6 and .7 (V8), mynos-51c (the Linux ABI's gaps:
  mmap's flags, mprotect)
- **Date:** 2026-12-06
- **Status:** proposed; implemented on the branch `regions` (the owner, 2026-12-06: "do the kernel work in a separate branch, so we can then decide about it independently of what happens with V8"), its choices those proposed below until the owner decides; revised 2026-12-07 (below: the kernel as mechanism only, mynos-85zk.2.3), done and checked; the merge into `next` is the owner's to decide

## MyNOS's principles, first

MyNOS is a microkernel, and this decision answers to that before
anything else (the owner, 2026-12-07):

- **The kernel is mechanism.** Page tables, faults, scheduling, IPC: what
  only the kernel can do. Policy and other systems' semantics live outside
  it.
- **IPC is favoured.** What a service can do over IPC (pagerd with a
  file's pages, the file systems with files) is the service's.
- **Calls are library functions** (man 3, not man 2). A call a program
  makes is answered in libmynos, over the native calls MyNOS already has,
  wherever it can be. A new kernel call is the last resort, and a native
  one, MyNOS's own, never another system's.

Steps 1 to 3 below kept the first and broke the third: Linux's memory
calls were translated in the kernel (`linux_syscalls.c`). The revision at
the end moves them out.

## The question

jsd on V8 (the owner, 2026-12-06: "on with V8", QuickJS's jsd kept) needs
the address space a modern runtime expects from its kernel, which MyNOS's
kernel does not give yet. Not V8 only: any JIT (V8's tiers later,
DOSBox's dynamic core today) and any garbage collector that reserves its
heap first. What the kernel should offer, as its own calls, and how the
Linux calls map onto them.

## What V8 asks (13.6, `src/base/platform/platform-posix.cc`)

| What | How, on Linux | Checked by V8 |
|---|---|---|
| reserve a range, no access, no memory | `mmap(hint, size, PROT_NONE, MAP_PRIVATE\|MAP_ANONYMOUS\|MAP_NORESERVE)` | the address |
| an aligned range | the same, larger, then `munmap` of the head and the tail | `CHECK_EQ(0, munmap)` |
| commit pages in it, read-write | `mprotect(RW)` | `CHECK` |
| read-only pages (its read-only heap, after the snapshot) | `mprotect(R)` | `CHECK` |
| decommit: back to reserved, memory freed | `mmap(addr, PROT_NONE, MAP_FIXED\|...)`, must return addr | `CHECK` |
| discard contents, keep the pages | `madvise(MADV_FREE)`, else `MADV_DONTNEED` | tolerated |
| not inherited by a child | `madvise(MADV_DONTFORK)` | ignored |
| later, its JIT: code pages | `mprotect(RX)` / `mprotect(RW)` in turns (W^X), or RWX | `CHECK` |

With pointer compression (and V8's sandbox, which needs it), one
reservation of 4 GB aligned to 4 GB (8 GB asked, trimmed); without, chunks
of 256 KB. The interpreter alone (jitless) never asks for execute.

## What the kernel does today

- A process's linear space map (`lmemtrack.c`, `lmemmap`): a list of the
  page ranges in use, nothing else about them.
- `mmap`/`mmap2`: anonymous memory only, first fit; the address, the
  protection, the flags and the file ignored (files are libmynos's,
  through pagerd: doc/decisions/pager.md). Every page gets its page-table
  entry at once (`PF_LOGICAL_PRESENT`, a frame at the first touch): a
  4 GB reservation would cost 8 MB of page tables and its entries,
  memory that was never asked for.
- `MAP_FIXED`: ignored, so V8's decommit would get another address back.
- `mprotect`: accepted and ignored (returns 0). `mremap`: -ENOMEM.
  `madvise`: -ENOSYS.
- No execute protection anywhere: x86-64 never sets EFER.NXE, AArch64
  leaves UXN off on user pages, and the i386's paging (no PAE) has no bit
  for it. Every readable page is executable.
- fork copies the map and the entries (copy-on-write); the pager's
  entries carry their tokens; IPC page transfer maps a message's pages
  read-write in the receiver.

## Choices proposed

### 1. Regions in the kernel, the map their authority

Each process's linear map becomes a map of **regions**: a range of pages
with its state and its protection (Linux's VMAs, Mach's and Fuchsia's
VMARs/VMOs are this idea). States:

- **reserved**: addresses taken, no access, no page-table entry, no
  memory: a fault there ends the process, as an access outside the map;
- **committed**: memory on first touch (a zeroed frame, as today), with
  its protection.

The page fault handler asks the map what an address is, instead of the
page tables holding a `PF_LOGICAL_PRESENT` entry for every page in
advance. Page-table entries then exist only for pages touched (and for
pages put there at once: the image, DMA, devices, IPC), so a reservation
of any size costs one entry of the map. The map stays a list for now
(processes have tens of regions); if V8 makes it hundreds, a balanced tree
(its own issue, measured first).

The simpler alternative, reservation as a map entry but commits still
filling entries in advance, was weighed: it keeps the fault handler as it
is, but every commit pays its entries, and the map and the tables say the
same thing twice. Proposed: the map as the authority.

### 2. Native calls, MyNOS's own (appendix B), reachable from OCaml

| Call | Does |
|---|---|
| `region_reserve(hint, size, flags)` | a range taken (the hint if free; `fixed`: there or fail); no access |
| `region_commit(addr, size, prot)` | its pages usable with `prot`, memory on first touch |
| `region_decommit(addr, size)` | their frames freed, back to reserved |
| `region_protect(addr, size, prot)` | a new protection for committed pages |
| `region_discard(addr, size)` | contents dropped, pages committed (zeros at the next touch) |
| `region_release(addr, size)` | the range given back (any part of a region) |

`prot` is none, read, read-write, read-execute (and read-write-execute:
choice 4). Ranges split and merge regions as needed. The `Mynos` module
gets them, so that OCaml programs (the OCaml 5 runtime reserves its heap
too) reach them as C does.

### 3. Linux's calls as translations onto them

- `mmap(PROT_NONE, ...)`: reserve. `mmap` with a protection: reserve and
  commit. `MAP_FIXED`: what is there released first, as Linux;
  `MAP_FIXED_NOREPLACE`: fail if taken. The hint honoured if free. Files
  stay libmynos's and pagerd's.
- `mprotect`: protect (decommitted or reserved pages: committed by it,
  as Linux makes them accessible).
- `madvise`: `MADV_DONTNEED`/`MADV_FREE`: discard; `MADV_DONTFORK`:
  the region not copied by fork; the rest accepted as hints, ignored.
- `munmap`: release, any part (closes mynos-dha's case of partial unmaps
  for good).
- `mremap`: stays -ENOMEM (musl falls back to copying); its own issue if
  a program needs it.

mynos-51c's mmap/mprotect lines are then done.

### 4. Execute protection, and W^X

- **x86-64**: EFER.NXE on, the NX bit (63) on every user page that is not
  executable, the kernel's data pages too.
- **AArch64**: UXN on every user page that is not executable; making a
  page executable cleans the data cache and invalidates the instruction
  cache for it (the kernel does it in `region_protect`, so programs need
  no cache instructions of their own).
- **i386**: no bit for it without PAE (MyNOS's i386 paging is two-level,
  4 KB entries). Proposed: execute is not enforced there (read implies
  execute), said in the doc and in `region_protect`'s description. PAE
  (64-bit entries, NX) is a larger change, its own decision if wanted.
  jsd stays on QuickJS there (mynos-85zk.3).
- The loader: a program's text read-execute, its read-only data read, its
  data and bss read-write and not executable; stacks not executable.
- **W^X**, the policy question: may a page be writable and executable at
  once? Strict (OpenBSD's way): never; V8 already works so on Linux
  (code pages flip between RW and RX). DOSBox's dynamic core
  (`core_dynrec`, 0.74-3) maps its code cache RWX and would need a patch
  to flip instead. Proposed: **strict W^X**, DOSBox's cache patched in
  its port; the owner may prefer RWX allowed (simpler, weaker).

### 5. What carries the protections

- **fork**: the child's map is the parent's (regions and protections);
  `MADV_DONTFORK` regions left out. Copy-on-write stays as it is, but a
  write fault on a page whose region is read-only ends the process
  instead of copying it.
- **The external pager**: its regions are regions (state "paged"); the
  protection is the region's, the pager supplies contents only.
- **IPC page transfer**: the receiver's pages are a new region,
  read-write, not executable.
- **No signals**: a violation ends the process, as any invalid access
  does today (doc/decisions/signals.md). V8 needs no SIGSEGV handler
  (WebAssembly's trap handler is off; WebAssembly too at first).

### 6. Order, and how it is checked

1. The map of regions and the fault handler reading it (behaviour as
   today: every region committed read-write-execute); the three suites.
2. The native calls and Linux's translations; `tests/abi` gets a case for
   each (reserve 8 GB on 64 bits and check the memory taken; fixed;
   partial release; decommit then touch; discard reads zeros).
3. Protections enforced: read-only and none; then NX on x86-64 and UXN on
   AArch64 with the loader's segments; the three suites, DOSBox, ScummVM,
   OCaml native programs.
4. V8 (mynos-85zk.6) in MyNOS on them.

Each step passes the three suites (i386, x86-64, AArch64) before the next.

## On the branch

- **Step 1** (90aca1d1): the map of regions (`mem/regions.c`, which
  replaced `lmemtrack.c`), the fault handler and `__mem_userArea` asking
  it; IPC's page transfer and the pager make a committed page's entry
  first (`__mem_userPage`). No change in behaviour: the three suites as
  `next`'s kernel's, `tests/bench` the same (a fault 0.51 µs either way).
- **Step 2**: the calls (`mem/regcalls.c`), native call 43 and
  libmynos's `mynos_region*`; `mmap` (`PROT_NONE` reserves; `MAP_FIXED`,
  `MAP_FIXED_NOREPLACE`, the hint), `mprotect`, `madvise`
  (`MADV_DONTNEED`, `MADV_FREE`, `MADV_DONTFORK`, `MADV_DOFORK`),
  `munmap` (any part, free pages let be, as Linux) and `mremap`
  (`-EFAULT` where nothing is mapped: musl's `pthread_getattr_np` looped
  for ever on the main thread) on them. Two region flags: `RG_KERNEL`
  (the kernel's pages at the top, the i386's thread stacks, the RAM disk:
  no call of the process changes them; step 1 had let a process
  `munmap` another thread's kernel stack on the i386, refused before it
  by the entries' user bit) and `RG_MAPPED` (a device's memory, the DMA
  area, the pager's regions: never decommitted or discarded). fork drops
  the child's entries of the regions marked "don't fork". The
  protections are kept in the map, every committed page read-write as
  before: enforcing them is step 3. `tests/abi` checks each call (45
  checks: 8 GB reserved without memory, V8's decommit, an aligned piece
  trimmed, partial munmap, discard, "don't fork", the native calls).
- **Step 3**: the protections enforced, by Linux's rules (question 3).
  Each page's entry follows its region's protection:
  - **Read-only:** a write ends the process.
  - **No access:** the frame is kept in an entry that is not present
    (`PF_NOACCESS`), so the contents come back with access.
  - **Not executable:** NX (EFER.NXE, on every processor) on x86-64,
    UXN on AArch64. An instruction fetch shows in the fault's error code
    on both.
  - **Changing a protection:** `mprotect` and the native calls rewrite
    the entries already there, with one TLB flush for the range.
    Execute given on AArch64 cleans and invalidates the caches for the
    frame.
  - **Copy-on-write:** a copy-on-write page is always one of a writable
    region. Write taken away drops the mark; write given back sets it
    again where the frame is shared (`fork` and IPC share read-only
    pages as they are).
  - **Programs:** the loaders make a region per segment, with its ELF
    flags: text and constants read-execute, data read-write. The pages
    between segments are none of the program's, and the stack is
    read-write.
  - **Data from the kernel:** the RAM disk, devices, DMA, the pager's
    pages and IPC's pages are not executable. A file opened read-only
    is never made writable (`RG_NOWRITE`, `-EACCES`).
  - **Writable and executable at once:** allowed when asked for. Strict
    W^X was built first and dropped before it was committed, with its
    DOSBox patch.

  A gap found on the way: IPC gave the receiver the sender's own entry
  flags, so a read-only page would have arrived read-only in a writable
  region. The receiver's flags now come from its own region.

  Checks:
  - `tests/abi` has 24 more checks (read-only, no access with contents
    kept, `fork` and protections, the program's text, writable and
    executable at once, a JIT's write-then-run cycle, data not run).
    It passes on the three architectures.
  - The three suites are as step 2's, with `abi` now passing.
  - DOSBox runs unpatched on its dynamic core.
  - ScummVM plays its three games (Lure, Beneath a Steel Sky, Flight of
    the Amazon Queen).
  - `tests/bench` is the same as step 2's, run alternately on the same
    host (a fault 0.56-0.63 µs either way).

  Not done: NX on the kernel's own data pages (mynos-c1da), and the OCaml
  bindings of the native calls.

## Revision: the kernel as mechanism only (mynos-85zk.2.3, 2026-12-07)

**What moves out.** Everything that is Linux's, not MyNOS's:
- `PROT_NONE` meaning "reserve";
- `MAP_FIXED` replacing and `MAP_FIXED_NOREPLACE` refusing;
- the hint;
- `mprotect` committing a reservation;
- `madvise`'s advice and its `ENOMEM` for unmapped pages;
- `munmap` letting free pages be;
- `mremap`'s `EFAULT`;
- the errno values.

These become libmynos's (`mynos-lib/src/linux.c`, with its `sysinfo` and
`prctl`: mynos-85zk.2.2), as `mmap`, `mmap2`, `munmap`, `mprotect`,
`madvise`, `mremap` and musl's internal `__mmap`, `__munmap`,
`__mprotect`, `__madvise` and `__mremap` (which its `malloc` and
`pthread_create` call), over native call 43. A file's mapping stays
`fileio.c`'s and pagerd's, as now. The kernel's Linux entries for these
calls are removed.

**What the kernel keeps.** The regions' mechanism:
- the map, the authority on what each page is;
- the entries, made at the first touch;
- the faults;
- the protections (NX, UXN), and copy-on-write;
- fork's copy, IPC's and the pager's pages;
- native call 43.

Native call 43 gets what libmynos needs to express Linux's calls without
races between a program's threads:
- reserve, replacing what is there (`MAP_FIXED`: one call, not a release
  and a reserve with another thread between them);
- protect accepting reserved pages, which stay reserved, with no access;
- release letting free pages be (`munmap`);
- don't-fork and do-fork (fork is the kernel's);
- a query: is all of it mapped? (`madvise`'s hints, `mremap`).

**musl's raw calls.** Two of musl's memory calls are made with the
system call instruction itself, not through a function libmynos can
replace:
- `__unmapself`: a thread that ends unmaps its own stack, then exits. It
  is assembly on x86-64 and AArch64, and C on the i386.
- `__init_tls`: the main thread's TLS, when it does not fit musl's
  built-in buffer (a C++ program with large `thread_local` data). It is
  `mmap`, at startup.

(`brk` is raw too: MyNOS answers it with "no `brk` heap", as now.) Either:

1. **libmynos replaces them too**, as `stdio.c` replaces musl's internal
   I/O functions and copies `struct _IO_FILE` from musl 1.2.5.
   `__unmapself` becomes, per architecture, the native release and the
   thread's exit. `__init_tls` becomes musl's own code with native call
   43 for its `mmap`. The kernel then has no Linux memory call at all.
   The cost: two musl internals copied, tied to musl 1.2.5 as `stdio.c`
   is, and checked by `tests/stdio` and `tests/abi`.
2. **The kernel keeps `mmap` and `munmap` for raw callers only**, plain
   translations onto the same mechanism (anonymous memory, the address
   anywhere; a range released). Simpler, but Linux's calls stay in the
   kernel.

Proposed: 1, the principles' way. **The owner chose 1 (2026-12-07).**

### Done (cdc81400)

The kernel has no Linux memory call left: libmynos answers them all over
native call 43, `__unmapself` and `__init_tls` included. Found on the way:
the i386's native reserve returned an address, which above 2 GB read as an
error (a bug since step 2); it returns a page number now.

Checked with `next` merged (its boot, clock and reboot changes,
2026-12-07):

| | Result |
|---|---|
| i386's suite | 308 ok, none failed |
| x86-64's suite | 294 ok; only the two-machine lane failed |
| AArch64's suite (a Raspberry Pi, KVM) | 320 checks ok (296 before the merge), none lost |
| Boots, one after the other | 150 of 150 on x86-64, 80 of 80 on the Pi |
| DOSBox (its dynamic core), ScummVM | run |

The two-machine lane fails by chance, on `next` too (mynos-e7dj): run
again it passed here, and failed on `next`.

Again on 2026-12-08, with `next` 25a06e2c merged (job control, native call
46; sh's scripting):

| | Result |
|---|---|
| i386's suite | 310 ok, none failed |
| x86-64's suite | 310 ok, the two-machine lane too; the sound check failed under the suite's load (mynos-m1kl) and passed 3 times of 3 with its lane alone |
| AArch64's suite (a Raspberry Pi, KVM) | 323 checks ok, none lost |

### No slower than `next` (2026-12-08, mynos-85zk.2.4)

The owner's condition for the merge. The map was a list: each first touch
of a page, each `mmap` and each message's page walked it. Programs reach
hundreds of regions (jsd 700 on Bluesky, 425 steps a search), and with
10 000 a first touch took 16 µs. Now:

- the map is a balanced tree (AVL), each subtree with its largest gap:
  first fit gives the same addresses as before;
- the region `rg_alloc` made last stays in its place when it is given
  back, for the next request of as many pages (a message's page);
- neighbours alike are joined when memory is taken, not only when its
  protection changes;
- `MYNOS_REGION_COMMITTED(prot)`: reserved and committed in one call, so
  `mmap` is one call, as it was;
- the kernel's calls are found by their number, not by looking through a
  table; the page tables' walk has no loop;
- `mynos_recv` and `mynos_freeMsg` keep four messages' records: `malloc`
  and `free` were half of a small message's instructions.

`tests/regions` checks the map on the host against a table of pages.
`tests/bench`'s measures with regions that cannot be joined, x86-64 under
KVM, four processors, medians of 5 runs, µs:

| | `next`, none / 10 000 | the list, none / 10 000 | now, none / 10 000 |
|---|---|---|---|
| a page first touched | 0.55 / 0.59 | 0.70 / 16.8 | 0.59 / 0.59 |
| `mmap` and `munmap` of a page | 0.26 / 0.26 | 0.45 / 101 | 0.25 / 0.25 |
| a round trip, 4 KB | 2.11 / 2.25 | 2.58 / 59.7 | 1.85 / 1.73 |
| a round trip, 4 bytes | 2.08 / 2.01 | 2.39 / 2.18 | 1.53 / 1.48 |

### What merging it into `next` takes

- **Programs built before it must be built again.** A static program has
  its musl inside, and an old one's makes Linux's `mmap` itself, which the
  kernel no longer answers. The tree's programs are rebuilt with it; the
  **published native packages** and the prebuilt ports are to be rebuilt
  and published again when the branch is merged (the owner, 2026-12-07).
  Bytecode packages are not touched: their runtime is the system's.
- An installed system upgrades its kernel and its native packages
  together, or the old packages stop at their first allocation.
- The suites once more if `next` has changed the kernel since.

## Questions for the owner

1. The map as the authority (choice 1), or reservations only with commits
   filling entries in advance? Built as proposed; to confirm at the merge.
2. The calls' names and their place in appendix B: as proposed? Built as
   one native call, 43, with libmynos's `mynos_region*` over it; to confirm
   at the merge.
3. W^X strict (DOSBox's cache patched), or RWX allowed? **Answered
   (2026-12-07): Linux's rules, RWX allowed when asked for.** What the
   owner needs is not to break applications: a program that runs on
   Linux must run here. Strict W^X was built first and dropped before
   it was committed, with DOSBox's patch.
4. The i386 without execute protection, said so, or PAE (its own
   decision)? **Answered (2026-12-06): without, said so.**
