# The kernel in the higher half (x86-64, AArch64)

- **Issue:** mynos-m3mx.10 (under the Wine epic, mynos-m3mx)
- **Date:** 2026-12-30
- **Status:** the move decided by the owner on 2026-12-27 (wine.md: "the
  kernel moves to the higher half", option A of three); brought forward on
  2026-12-30 ("Do m3mx.10", for Claude Code as well as Wine). This note is
  the design, **proposed**: for the owner and the Wine session to read
  before code lands.

## Why

On both 64-bit architectures the first gigabyte of every process is the
kernel's: its image at 2 MB, its pages, its threads' stacks (layout.h).
Programs start at 1 GB. Two kinds of program need that gigabyte:

- 32-bit Windows programs, linked at 0x00400000 with no relocations, and
  their DLLs from 0x10000000 (Wine's WoW64: wine.md, phase 3);
- Linux programs linked at fixed addresses: Claude Code (a Bun program,
  ET_EXEC, from 2 MB to about 377 MB), and most non-PIE Linux binaries,
  whose default base is 0x400000.

Linux puts the kernel at the top of the address space; so will MyNOS.

**Not the i386** (the owner, 2026-12-30: "let's skip that for now"). Its
layout has the same knot (the kernel's gigabyte first, programs from
1 GB), but nothing would use the room there: Claude Code has no i386
build, and Win32 programs would need a second Wine port (classic 32-bit
Wine; the Wine port is 64-bit only, wine.md choice 8). The design
extends to it if that changes (kernel pages from 0xC0000, a 3 GB/1 GB
split as Linux's), at the cost of its own parts: the page tables'
mirror at the top, threads' kernel stacks in each process.

## The idea: kernel page numbers at the top of the 32-bit range

mem/ (shared with the i386) names every page of an address space by a
32-bit *linear page number*, the address shifted right by 12: the kernel's
pages are 0 to ARCH_KERNEL_LAST_PAGE (1 GB less 2 MB), the programs' from
USERMINPAGE (1 GB). `page << 12` is the address; `addr >> 12` the page.

The kernel's gigabyte moves to **0xFFFFFFFF80000000**, the bottom of the
top 2 GB, where `-mcmodel=kernel` wants code and data (as Linux's image).
Shifted right by 12 that is 0xFFFFFFFF80000, whose low 32 bits are
**0xFFF80000**. So:

- the kernel's pages become **0xFFF80000 to 0xFFFBFDFF** (the same
  gigabyte, the same 2 MB window at its end); the numbers stay 32 bits;
- an address to a page stays `(uint32_t)(addr >> 12)`;
- a page to an address becomes `LP_ADDR(p)`: the number **sign-extended**
  from 32 bits, then shifted: `(vaddr_t)(int64_t)(int32_t)p << 12`. A
  kernel page (top bit set) lands in the top 2 GB, a program's page
  (below 0x80000000, i.e. below 8 TB) where it was;
- the i386 keeps its numbers (kernel from 0): its LP_ADDR is the plain
  shift, `vaddr_t` being 32 bits there; ARCH_KERNEL_FIRST_PAGE is 0.

Kernel and program pages no longer overlap in numbers, so the programs'
pages may start at **64 KB** (page 0x10), as Linux's mmap_min_addr: pages 0
to 15 are never mapped, in any process, so NULL and small offsets from it
fault, in programs and in the kernel alike.

What changes in mem/: every `(vaddr_t)page << 12` becomes LP_ADDR(page)
(about 100 expressions, mem.c 53), every kernel loop from 0 starts at
ARCH_KERNEL_FIRST_PAGE, and the kernel/program line by address
(USER_AREA_START, `laddr < USER_AREA_START` as "the kernel's": 42 uses in
16 files) is read again for what each one means.

## Where things go (both architectures)

    0xFFFFFFFFC0000000  (top gigabyte: unused for now)
    0xFFFFFFFF80000000  the kernel's gigabyte: its image at +2 MB, its
                        pages, threads' kernel stacks, the 2 MB window
                        at its end; one table shared by every process
    0xFFFF800000000000  physical memory, all of it (the direct map: as now)
    0x0000008000000000  the end of a process's space (512 GB: as now)
    ...                 process information, the first thread's kernel
                        stack, the user stack (as now)
    0x0000000040000000  where the kernel places a program and its memory
                        when it does not ask (as now)
    0x0000000000010000  the lowest address a program may ask for
                        (MAP_FIXED or a hint; a fixed-address ELF)
    0x0000000000000000  never mapped (64 KB)

- **x86-64:** the kernel's gigabyte under PML4[511], PDPT[510]: one
  PDPT shared by every process (as the direct map's PML4[256] is today);
  a process's PML4[0] is all its own, the low gigabyte included. The
  image is linked at 0xFFFFFFFF80200000 and loaded at physical 2 MB
  (the linker's AT()); `-mcmodel=kernel` replaces `-mcmodel=small`.
  start.asm and ap.asm run their first instructions at the physical
  address, map the high gigabyte, jump up, then drop the identity map
  of the boot pages (which today leaves physical page 0 readable at
  virtual 0: the bead's note; gone with this).
- **AArch64:** the kernel's gigabyte in TTBR1, beside the direct map,
  at the same 0xFFFFFFFF80000000; TTBR0 is then the program's alone.
  start.S builds TTBR1's tables before the MMU is on and branches up;
  the vector base and the stacks follow. kernel.ld links high.
- **Programs:** none rebuilt. They are linked at 1 GB (mynos.mk); the
  kernel's calls do not change; a program's memory is still placed from
  1 GB unless the program asks lower. Only a program that asks (Wine's
  32-bit reservations from 0x10000, a fixed-address ELF) sees the room.
  The default placement keeps its own constant (USER_DEFAULT_PAGE, 1 GB)
  beside the bound (USERMINPAGE, 64 KB); unasked memory never goes below
  it, even into room between regions a program placed low.

## What the x86-64 move needed (2026-12-30, as built)

- **The boot's pages** (the image, the pages' bitmap at 0x32000, the text
  screen at 0xB8000 and its font at 0xA0000, Multiboot's information, the
  modules) are mapped in the kernel's gigabyte at physical + the base:
  `BOOT_VA(phys)`, and back, `BOOT_PA(va)` (global.h; the identity on the
  i386 and, until it moves, AArch64). Every pointer that was a physical
  address used as is goes through them.
- **Multiboot's fields stay physical.** boot.c kept its own arrays'
  addresses (the modules, the memory map, the modules' lines) in those
  32-bit fields: harmless while the image was below 4 GB, truncated
  kernel pointers after. It gives their physical addresses now, and
  main.c reads every field through BOOT_VA. The audit by warnings could
  not see these (explicit casts): the boot found them.
- **The RAM disk's frames** were taken from the module's pointer
  (`(paddr_t)ramdisk`): BOOT_PA now. The symptom: every process faulting
  at the RAM disk's first page with a reserved bit set.
- **The link.** A linker script (arch/x86_64/kernel.ld): virtual
  addresses at the top, physical ones by AT(), two segments, no header
  segment. The 32-bit copy that QEMU's -kernel and GRUB load is made
  with `objcopy --change-section-vma '*-base' --change-start -base`, so
  its segments carry the physical addresses only. (`--change-addresses`
  on a default link left the headers' own segment at a truncated
  0x801FF000, and `-z noseparate-code` gave the code segment a load
  address 0xF00 off its virtual one.)
- **start.asm** names its data by P(x) = x - base until it reaches the
  top; its tables map the first gigabyte at both addresses (the same
  page directory) until mm.c's switch.
- **The other processors** start through a small table of their own
  (the first 2 MB at their address, where the trampoline runs, and the
  kernel's half); ap_main switches to the kernel's at once.
- **Unasked placement never goes low.** rg_alloc's first fit considers
  only room at or above USER_DEFAULT_PAGE, even between regions a program
  placed low: as Linux's top-down placement, which keeps unasked mappings
  high. (First built otherwise, filling low gaps: the posix check
  "unasked memory still from 1 GB" failed, rightly: Wine reserves its low
  areas as it goes, and a malloc there first would take one.)

## Risks, and how each is checked

1. **Kernel pointers kept in 32 bits.** Today a kernel address is below
   1 GB and fits in 32 bits; anything that stores one in a uint32_t
   (IPC records, a message's fields, the i386-shaped structures) would
   lose it. First: build x86-64 and AArch64 with -Wpointer-to-int-cast
   and -Wint-to-pointer-cast as errors and read every hit; then the
   checks below find what casts hide.
2. **Boot and the processors' start.** start.asm, ap.asm, start.S: a
   mistake stops the machine before the console. QEMU first, all
   processor counts; a Pi only through the Pi 500's trial boot
   (pistatd tryboot: back to the previous system unless confirmed); the
   Pi 400 (no trial boot) last, with the owner's word.
3. **The line between kernel and program.** Every check of the form
   "below USER_AREA_START is the kernel's" (fault.c's resume, which
   refuses a PC below USER_AREA_START: Wine's resumes into 32-bit code at
   0x400000 would fail; smp.c's
   shootdown, the pager's bounds, __mem_userArea) is wrong once programs
   live below 1 GB. Each is read and rewritten for what it means: "the
   kernel's" becomes "at or above the kernel base".
4. **Hints below 1 GB start to count.** Today the kernel ignores an
   mmap hint below 1 GB and places from 1 GB; once the bound is 64 KB it
   honours it, as Linux does. 64-bit Wine passes such hints (ntdll's
   virtual.c reserves the low 2 GB for zero_bits allocations), so it will
   start living low; V8 (jsd-v8), OCaml's runtime and any other caller
   with a non-NULL address and no MAP_FIXED likewise. Probably better,
   but a change: every such call in the tree and in the ports is listed
   (grep), and Wine's check (ports/wine/check-x11.sh: wineboot and
   Notepad's window, run by the Wine session), jsd-v8's tests and the
   OCaml programs' suite run after x86-64 moves.
5. **mem/ shared with the i386.** The i386 keeps its layout, and the
   macros are the identity there. The i386 suite runs to prove it.

Checks written first (they fail before, pass after):

- a program maps MAP_FIXED at 0x10000 and at 0x400000, writes and reads
  them, and fork copies them;
- a program's read of NULL and of 0xFFF0 faults; mapping below 64 KB is
  refused;
- 1 GB-placed programs unchanged: the whole suite on x86-64 and AArch64
  (QEMU), the i386 suite, an SMP stress (4 processors, the IPC and
  signal floods), then the Pi 500 by trial boot.

## In steps (each one merged only whole and tested)

0. **mem/ learns a kernel base, nothing moves.** LP_ADDR and
   ARCH_KERNEL_FIRST_PAGE everywhere, still 0 on every architecture; the
   32-bit pointer audit. The three suites unchanged.
1. **x86-64 moves.** Linker, start.asm, ap.asm, mm.c, space.c, the PML4
   entry, the line checks; programs from 64 KB. The new checks; the
   suites; the stress.
2. **AArch64 moves.** TTBR1, start.S, kernel.ld, the same; QEMU, then the
   Pi 500's trial boot.
3. **Not in this bead:** ld-mynos loading fixed-address ELF programs
   (Claude Code's next step), and Wine's 32-bit segments (modify_ldt),
   which build on it.

The Wine session's work in flight (m3mx.11, .12: signals at the way back
to user mode on i386 and AArch64) touches the entry paths; this work does
not change their logic, only the addresses start.S and start.asm set up,
and is rebased on theirs.
