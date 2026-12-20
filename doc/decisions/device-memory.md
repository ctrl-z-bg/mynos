# Decision: memory devices reach kept in large pieces

- **Issues:** mynos-9tjt (displayd composing everything on a Pi 400 hours
  on), mynos-glat (displayd's arenas)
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
