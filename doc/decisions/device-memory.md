# Decision: memory devices reach kept in large pieces

- **Issues:** mynos-9tjt (displayd composing everything on a Pi 400 hours
  on), mynos-glat (displayd's arenas); mynos-9t3u (scattered pages: the
  last section)
- **Date:** 2026-12-20
- **Status:** done on `pi5`, the owner's word (2026-12-20)

## The question

A Pi's display controller (the HVS) and its other devices read memory by
themselves, in one physical piece, and only in the first GB
(`ARCH_DMA_LIMIT_PAGE`): `__OS_allocDma` finds such pieces there. The
kernel's ordinary pages came from anywhere, the first GB included, a
cursor going round all of memory. On a Pi 400 (4 GB) hours on, displayd
found no 16 MB piece for a window's buffers: free memory was plenty, but
not in one piece where the devices reach. displayd then composed every
window and layer itself for the rest of the session.

The answer first tried was displayd's: four arenas of 16 MB taken at a
session's start. The owner did not like 64 MB held up front for every
session, for a problem only long sessions have.

## What was decided

- **The kernel places ordinary pages past what devices reach first**
  (`pmem_findAFreePhysicalPage`): on a board with memory past
  `ARCH_DMA_LIMIT_PAGE` (a Pi 4 or 5 of 2 GB or more), from past it, with
  their own cursor; the first GB only when the rest is full. Page tables
  and the kernel's own pages too: on AArch64 the kernel reaches all of
  memory through its direct map. Nothing changes on a board of 1 GB or
  less, nor on the PCs (no limit). Mechanism, the kernel's: where a page
  is put; no new call.
- **displayd takes two arenas at a session's start**, as before
  mynos-9tjt, more on demand; a refusal of elements is tried again
  (5 s, doubling to a minute, at once when a window goes).
- **Said when it fails:** `__OS_allocDma` logs the largest free piece the
  devices reach (its first eight failures), displayd the arena it could
  not have: whether memory is broken up, or only used.

## Not done

- A region for devices only, set aside at boot (Linux's CMA): memory held
  idle, or pages that must be movable; MyNOS moves no pages.
- displayd's arenas given back when empty: once given back, a piece may
  not be had again.

## Checks

The lanes on the three architectures (the kernel's pages placed
differently on AArch64 only where memory passes 1 GB: QEMU's raspi4b and
virt lanes have less, or none below the limit); the Pi 500 (8 GB):
booted, displayd's layers and the viewer's checks; the Pi 400: Browser
standards' A/B with layers, the log without "composed by displayd" after
hours of use.

## Scattered pages, for devices with page tables (2027-01-01, mynos-9t3u)

A game drawn by the TravelMate's GPU ended at a null pointer: gpud takes
the GPU's memory in pieces of 16 MB, and after 15 hours up the largest free
piece was 6 MB, of 3 GB free. The section above does not help there: a PC's
devices reach all of memory, so its ordinary pages come from all of it.

But that GPU needs no pieces. It has page tables of its own, as a Pi's V3D
has: any page will do, in any order. Only the call asked for more than the
device did.

- **One option to the call there is** (`MYNOS_DMA_SCATTERED`, in
  `dmaAlloc`'s count as `MYNOS_DMA_UNCACHED` is): any free pages, taken as
  an ordinary program's are, and each one's physical address in the
  caller's array. All of them or none. They also leave a Pi's first GB to
  the devices that reach nothing else. Mechanism: which pages, and where
  they are; what a page table looks like stays the driver's.
- **Up to 64 MB a call**, where a piece is 16 at most: a buffer must be in
  one run of its program's addresses, and nothing joins two calls' pages.
- **A refusal gives its addresses back**, of both kinds: each refused piece
  of 16 MB used to keep 16 MB of the driver's addresses.
- **gpud gives the memory back** when no program draws, once the engine is
  off: the GPU's caches may write late, and the pages may be anybody's next.
- **What still needs a piece:** the V3D's page table, 4 MB read as one, in a
  Pi's first GB, which the section above keeps whole; gpud keeps it for the
  next program. Nothing of Intel's does: the directory names each page of
  Ivy Bridge's tables, and the engines' rings, contexts and pictures are
  seen through the GTT. (The table first stayed one piece of 1 MB: on the
  TravelMate, its memory broken up on purpose, that was refused, and Mesa
  drew with the processor, saying nothing.)

Not done: making the pages a program already has known to its devices
(Linux's pinned user pages): the kernel would have to keep such pages from
copy-on-write, discards and the pager. Nothing needs it.

Checked by `tests/smp/dmapages` (nearly all memory taken, every other page
let go: a piece refused, as many scattered pages given), on the three
architectures.
