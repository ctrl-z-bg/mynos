# Decision: a program's memory without fixed ceilings

- **Issues:** mynos-dbrv (the epic), mynos-dbrv.1-.4 (the steps)
- **Date:** 2026-11-30
- **Status:** accepted by the owner (2026-11-30); work on `next`, then
  `main`. Not `v1.x`: it changes what the book's kernel does, it fixes no
  bug of it.

## The question

A program's image (its code, data and bss: what the ELF loads) has a
ceiling: 4 MB on the i386, 256 MB on x86-64 and AArch64. NetSurf was
built for size to fit the 4 MB (3.92 MB of them); DOSBox (a 48 MB bss)
and ScummVM are 64-bit only because of it. The owner asked whether the
ceilings have a reason, and whether the design that leads to them is a
good one.

## What there is (2026-11-30)

- **i386** (`mynos-core/kernel/arch/i386/space.c`, `spawnProcess`): the
  image lives in one page table, from 0x40000000: 4 MB, checked
  (`lastaddr - baseaddr > 0x400000`). Right after it, at 0x40400000, the
  RAM disk is mapped read-only in **every** process (shared page tables,
  up to 64 MB), so the image could not grow even with more page tables.
  Its pages are allocated in one piece of the kernel's space and zeroed
  at spawn, the bss's too.
- **x86-64 and AArch64** (`arch/*/space.c`): the image from 1 GB,
  `PROGRAM_MAX` 256 MB, a bare check: nothing else depends on it. The
  RAM disk is mapped in every process at 256 GB (`MYNOS_RAMDISK`), out
  of the way. Every page of the image is allocated and zeroed at spawn;
  `new_frame()` returns 0 when no page is free, and spawn maps that,
  physical page 0, into the program.
- **Who reads the RAM disk**: memrofsd alone (and `tests/abi`, which
  checks it cannot be unmapped). The mapping in every process is a
  shortcut of 2002: memrofsd was a process like the others, and the
  kernel gave everyone what one needed.
- **The heap and mmap** are not under the ceiling: first fit in the
  process's linear space, after the image (and, on the i386, after the
  RAM disk).
- **Pages on first use** exist on all three: `PF_LOGICAL_PRESENT`, a
  zeroed frame at the first touch (the user stack's, mmap's).

## The choices

1. **The RAM disk only in memrofsd.** A native call, `ramdisk` (40):
   the RAM disk mapped read-only into the caller, its address (and its
   length); drivers only (`MYNOS_PRIV_IO`: the boot modules, memrofsd
   among them); asked again, the same mapping. spawn no longer maps it;
   `MYNOS_RAMDISK` goes from `mynos.h`. All three architectures, so that
   they keep one model.
2. **No ceiling on the image.** It starts where it starts (0x40000000,
   1 GB) and may go as far as the user space lets it, below the stacks:
   about 3 GB on the i386, hundreds of GB on 64 bits. The i386's loader
   maps it over as many page tables as it needs, a page at a time (no
   piece of the kernel's space as large as the program). What is
   checked is coherence: within the user space, not over the stacks.
3. **The bss on first use.** Pages of a segment beyond its file's bytes
   (whole pages: the one shared with the last file byte is real) are
   mapped `PF_LOGICAL_PRESENT`, as the stack's: a 48 MB bss costs
   nothing until it is touched, and a program cannot take the machine's
   memory just by starting. fork's copy-on-write and the external pager
   already know such pages (the stack); checked for the image.
4. **Out of memory, a clean failure.** Every allocation of spawn
   checked on the three architectures: what was built is freed and
   spawn returns `MYNOS_ERR_FULL`, never a mapping of page 0.

The order is that of the issues: 1 first (small, and it frees the
i386's addresses), then 4 (spawn's allocations are what 2 and 3 change),
2, 3. Each passes the three suites before the next.

## What the limits become

The address space and the free memory, as on Linux: a program larger
than memory starts (its bss is not there yet) and fails when it touches
pages there are none for, as a Linux process meets its OOM killer
(what MyNOS's page fault does then, step 4 checks: the process must
end, the system go on). DOSBox fits the i386's address space;
whether it runs there (`MEM` of at least 128 MB for QEMU, its i686 build,
its dynamic core, x86's) is its port's question (doc/decisions/dosbox.md).

## Where it stands

Done, 2026-11-30, on `next` and `main`, each step through the three
suites: 1 (70afbc9), 4 (0ed947e), 2 (33545b3), 3 (9e7938f); and two
that came of them, the main thread's stack at 8 MB with a guard page
(mynos-dbrv.6, cea33eb), and out of memory ending the largest process,
not whoever asks (mynos-dbrv.5). DOSBox and ScummVM build and run on
the i386.
